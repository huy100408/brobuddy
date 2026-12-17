import sqlite3
import pytest
from brobuddy_core.security import shield


def test_metadata_graph_same_run_and_no_contents(tmp_path):
    from brobuddy_core.knowledge import KnowledgeStore
    store = KnowledgeStore(tmp_path/'data.db')
    a, b, c = [tmp_path/name for name in ('a.txt', 'b.py', 'c.md')]
    a.write_text('NEVER STORE THESE CONTENTS')
    store.record_file(str(a), run_id='one')
    store.record_file(str(b), run_id='one')
    store.record_file(str(a), run_id='one')
    store.record_file(str(c), run_id='two')
    graph = store.graph(200)
    assert len(graph['nodes']) == 3
    assert len(graph['edges']) == 1
    assert graph['edges'][0]['weight'] == 1
    assert set(graph['nodes'][0]) == {'id', 'label', 'kind', 'weight', 'last_seen'}
    assert len(store.graph(1)['nodes']) == 1
    assert store.graph(1)['edges'] == []
    with sqlite3.connect(store.path) as db:
        dump = '\n'.join(db.iterdump())
        assert 'NEVER STORE' not in dump
        assert all(name in dump for name in ('files', 'notes', 'tasks', 'links'))
    assert store.record_file(str(tmp_path/'.env'), run_id='one') is None
    assert store.record_file(str(tmp_path/('sk-'+'a'*30)), run_id='one') is None


@pytest.mark.asyncio
async def test_registry_records_successful_reads_only_and_taints(tmp_path, monkeypatch):
    from brobuddy_core import knowledge
    from brobuddy_core.tools.registry import ToolRegistry
    store = knowledge.KnowledgeStore(tmp_path/'data.db')
    monkeypatch.setattr(knowledge, 'default_store', lambda: store)
    registry = ToolRegistry()
    @registry.register('read_file', '', {})
    async def read_file(path):
        return {'content': 'sensitive content should not reach DB'}
    token = shield.begin_run('read-run')
    try:
        await registry.execute('read_file', {'path': str(tmp_path/'x.txt')})
        assert shield.current_run().tainted
        assert len(store.graph()['nodes']) == 1
    finally:
        shield.end_run(token)


def test_shared_database_keeps_shield_behavior(tmp_path, monkeypatch):
    from brobuddy_core.knowledge import KnowledgeStore
    monkeypatch.setattr(shield, 'db_path', lambda: tmp_path/'shared.db')
    shield.record_event('run', 'execute_shell', 'test event', 'DANGEROUS')
    KnowledgeStore().record_file(str(tmp_path/'a.txt'), run_id='run')
    assert shield.stats()['blocked_injections'] >= 1
    assert len(KnowledgeStore().graph()['nodes']) == 1
