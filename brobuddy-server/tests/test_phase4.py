import asyncio
from types import SimpleNamespace
from unittest.mock import AsyncMock
import pytest
from fastapi import FastAPI
from fastapi.testclient import TestClient
from brobuddy_core.events import EventBus, DrawStrokesEvent, DrawClearEvent, MascotPoseEvent, SecurityShieldEvent


@pytest.fixture
def phase4_client(tmp_path, monkeypatch):
    from brobuddy_core.ambient import AmbientService
    from brobuddy_core.knowledge import KnowledgeStore
    from brobuddy_server.routes.ambient import router as ambient_router
    from brobuddy_server.routes.knowledge import router as knowledge_router
    from brobuddy_server.routes.security import router as security_router
    from brobuddy_core import knowledge
    monkeypatch.setattr(knowledge, 'default_store', lambda: KnowledgeStore(tmp_path/'knowledge.db'))
    bus = EventBus()
    events = []
    bus.subscribe_all(events.append)
    ambient = AmbientService(bus, path=tmp_path/'ambient.json', runner=AsyncMock(return_value={'status':'accepted'}))
    app = FastAPI()
    app.state.server_state = SimpleNamespace(config=SimpleNamespace(server=SimpleNamespace(auth_token='phase4-token')),
                                             ambient=ambient)
    app.include_router(ambient_router)
    app.include_router(knowledge_router)
    app.include_router(security_router)
    return TestClient(app), ambient, events


@pytest.mark.parametrize('method,path', [('get','/api/settings/ambient'), ('put','/api/settings/ambient'),
    ('post','/api/ambient/terminal'), ('post','/api/ambient/no/action/no'),
    ('get','/api/knowledge/graph'), ('get','/api/security/shield')])
def test_phase4_routes_require_auth(phase4_client, method, path):
    client, _, _ = phase4_client
    assert getattr(client, method)(path).status_code == 401


def test_ambient_routes_size_cap_redaction_and_click(phase4_client):
    client, ambient, events = phase4_client
    headers = {'Authorization':'Bearer phase4-token'}
    assert client.get('/api/settings/ambient', headers=headers).json()['enabled'] is False
    assert client.put('/api/settings/ambient', headers=headers, json={'enabled': True}).status_code == 200
    assert client.put('/api/settings/ambient', headers=headers, json={'enabled': 1}).status_code == 422
    assert client.post('/api/ambient/terminal', headers=headers, content=b'x'*4097).status_code == 413
    response = client.post('/api/ambient/terminal', headers=headers, json={'exit_code':1,'command':'TOKEN=topsecret curl failed','cwd':'/project'})
    assert response.status_code == 200
    assert 'topsecret' not in str(events)
    event = events[0]
    assert response.json()['id'] == event.id
    assert client.post(f'/api/ambient/{event.id}/action/{event.actions[0]["id"]}', headers=headers).status_code == 202
    assert client.post(f'/api/ambient/{event.id}/action/{event.actions[0]["id"]}', headers=headers).status_code == 404
    assert client.post('/api/ambient/terminal', headers=headers, json={'exit_code':0,'command':'x','cwd':'/'}).status_code == 422
    assert client.post('/api/ambient/terminal', headers=headers, json={'exit_code':1,'command':'x','cwd':'/','extra':1}).status_code == 422
    assert client.get('/api/knowledge/graph', headers=headers).json() == {'nodes': [], 'edges': []}
    assert client.get('/api/knowledge/graph?limit=1001', headers=headers).status_code == 422
    assert 'blocked_injections' in client.get('/api/security/shield', headers=headers).json()


def test_master_auth_remote_and_device_read_only(phase4_client):
    client, _, _ = phase4_client
    app = client.app
    app.state.server_state.pairing = SimpleNamespace(verify_device_token=lambda t:t=='paired')
    assert client.get('/api/knowledge/graph', headers={'Authorization':'Bearer paired'}).status_code == 200
    assert client.get('/api/security/shield', headers={'Authorization':'Bearer paired'}).status_code == 200
    assert client.get('/api/settings/ambient', headers={'Authorization':'Bearer paired'}).status_code == 403
    remote = TestClient(app, client=('192.168.1.2',1234))
    assert remote.post('/api/ambient/terminal', headers={'Authorization':'Bearer phase4-token'}, json={}).status_code == 401


@pytest.mark.asyncio
async def test_phase4_events_forward_exact_payloads():
    from brobuddy_core.events import AmbientSuggestionEvent
    from brobuddy_server.agent_channel.bridge import AgentEventBridge
    manager = SimpleNamespace(broadcast_json=AsyncMock())
    bus = EventBus()
    bridge = AgentEventBridge(bus, manager)
    bridge.attach()
    examples = [DrawStrokesEvent(id='d', strokes=[{'type':'numbered_pin','point':{'x':1,'y':2}}]),
                DrawClearEvent(id='d'), AmbientSuggestionEvent(id='a', title='New screenshot'),
                MascotPoseEvent(pose='artist',reason='drawing_active'), SecurityShieldEvent(tool='execute_shell',reason='untrusted',blocked_injections=2)]
    for event in examples:
        await bus.publish(event)
    packets = [call.args[0] for call in manager.broadcast_json.await_args_list]
    assert [packet['type'] for packet in packets] == [e.event_type for e in examples]
    assert packets[0] == {'type':'draw_strokes','id':'d','strokes':examples[0].strokes,'auto_fade_seconds':3,'mode':'coach'}
    assert packets[4] == {'type':'security_shield','tool':'execute_shell','reason':'untrusted','blocked_injections':2}


@pytest.mark.asyncio
async def test_runtime_dispatch_is_explicit_and_contextual(tmp_path):
    from brobuddy_server.phase4 import Phase4Runtime
    from brobuddy_core.ambient import action_context
    captured = []
    async def run(*args):
        captured.append((args, action_context.get()))
    manager = SimpleNamespace(_dispatch_lock=asyncio.Lock(), _current_task=None, _run_agent_task=run)
    state = SimpleNamespace(event_bus=EventBus(), tools=SimpleNamespace(),
        agent=SimpleNamespace(config=SimpleNamespace(computer_use_enabled=True, safe_mode=False)),
        speech=SimpleNamespace(language='en'), agent_ws_manager=manager)
    runtime = Phase4Runtime(state, settings_path=tmp_path/'ambient.json')
    await state.ambient.configure({'enabled':True})
    suggestion = await state.ambient.suggest('terminal_error', exit_code=1, command='false', cwd='/project')
    assert captured == []
    result = await state.ambient.action(suggestion.id, suggestion.actions[0]['id'])
    await manager._current_task
    assert result['status'] == 'accepted'
    assert captured[0][1] == {'source':'terminal_error','tier':'hard'}
    assert 'false' in captured[0][0][0]
    await runtime.stop()
