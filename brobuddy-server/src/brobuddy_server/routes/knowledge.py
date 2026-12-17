"""Local metadata-only constellation API."""
import hashlib
import hmac
import os
from fastapi import APIRouter, Depends, Query, Request
from brobuddy_server.auth import MASTER, verify_http_token

router = APIRouter(prefix='/api/knowledge', tags=['knowledge'])


def _for_device(graph, secret):
    """Paired phones see labels and kinds, never absolute paths: ids become keyed hashes."""
    def opaque(node_id):
        return 'file:' + hmac.new(secret.encode(), str(node_id).encode(), hashlib.sha256).hexdigest()[:16]
    nodes = [{**n, 'id': opaque(n['id']), 'label': os.path.basename(str(n.get('label') or ''))}
             for n in graph['nodes']]
    edges = [{**e, 'source': opaque(e['source']), 'target': opaque(e['target'])} for e in graph['edges']]
    return {'nodes': nodes, 'edges': edges}


@router.get('/graph')
def graph(request: Request, limit: int = Query(default=200, ge=1, le=1000),
          _token: str = Depends(verify_http_token)):
    # Resolve lazily so isolated test stores and profile changes are respected.
    from brobuddy_core import knowledge
    result = knowledge.default_store().graph(limit)
    if request.state.auth_kind == MASTER:
        return result
    return _for_device(result, request.app.state.server_state.config.server.auth_token)
