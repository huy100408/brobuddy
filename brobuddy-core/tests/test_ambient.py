import asyncio
import pytest
from brobuddy_core.events import EventBus


@pytest.mark.parametrize('backend', ['poll', 'auto'])
@pytest.mark.asyncio
async def test_directory_watcher_new_files_not_existing(tmp_path, backend):
    from brobuddy_core.ambient import DirectoryWatcher
    (tmp_path/'old.txt').write_text('existing')
    watcher = DirectoryWatcher(tmp_path, backend=backend)
    try:
        assert watcher.scan() == []
        fresh = tmp_path/'new.txt'
        fresh.write_text('new')
        assert watcher.scan(force=True) == [fresh]
        assert watcher.scan(force=True) == []
        (tmp_path/'skip.part').write_text('still downloading')
        assert watcher.scan(force=True) == []
        (tmp_path/'linked.txt').symlink_to(fresh)
        assert watcher.scan(force=True) == []
    finally:
        watcher.close()
    assert watcher.fd is None


@pytest.mark.asyncio
async def test_ambient_opt_in_debounce_localization_and_click(tmp_path):
    from brobuddy_core.ambient import AmbientService
    bus = EventBus()
    events, runs = [], []
    bus.subscribe_all(events.append)
    now = [0.0]
    async def run(action, suggestion):
        runs.append(action)
        return {'status': 'accepted'}
    service = AmbientService(bus, path=tmp_path/'ambient.json', clock=lambda: now[0], runner=run, language=lambda: 'vi')
    assert service.settings()['enabled'] is False
    assert await service.suggest('screenshot', source_path=str(tmp_path/'screen.png')) is None
    await service.configure({'enabled': True, 'screenshot': True, 'downloads': True, 'terminal': True})
    first = await service.suggest('screenshot', source_path=str(tmp_path/'screen.png'))
    assert events[0].event_type == 'ambient_suggestion'
    assert first.title == 'Ảnh chụp màn hình mới'
    assert first.actions[0]['tool'] == 'extract_text'
    assert first.actions[0]['args']['tier'] == 'light'
    assert not runs
    assert await service.suggest('download', source_path=str(tmp_path/'file.txt')) is None
    assert await service.action(first.id, first.actions[0]['id']) == {'status': 'accepted'}
    assert len(runs) == 1
    with pytest.raises(KeyError):
        await service.action(first.id, first.actions[0]['id'])
    now[0] = 10.0
    term = await service.terminal(exit_code=2, command='TOKEN=superprivate echo failed', cwd=str(tmp_path))
    assert 'superprivate' not in str(term.to_dict())
    assert term.actions[0]['tool'] == 'fix_error'
    assert term.actions[0]['args']['tier'] == 'hard'
    await service.configure({'enabled': False})
    with pytest.raises(PermissionError):
        await service.action(term.id, term.actions[0]['id'])
    await service.stop()


def test_settings_persist_and_secret_redaction_before_truncation(tmp_path):
    from brobuddy_core.ambient import AmbientService, sanitize_command
    raw = 'echo ' + 'x'*170 + ' sk-'+'z'*50 + ' PASSWORD="tiny secret"'
    safe = sanitize_command(raw)
    assert len(safe) <= 200
    assert 'sk-' not in safe and 'tiny secret' not in safe
    assert 'tinysecret' not in sanitize_command("curl -H 'Authorization: Bearer tinysecret' /api")
    assert 'smallpassword' not in sanitize_command('curl -u user:smallpassword /api')
    service = AmbientService(EventBus(), path=tmp_path/'ambient.json')
    with pytest.raises(ValueError):
        service.validate_settings({'enabled': 1})
    with pytest.raises(ValueError):
        service.validate_settings({'surprise': True})


@pytest.mark.asyncio
async def test_image_read_taints_and_returns_vision_payload(tmp_path):
    from brobuddy_core.tools.ambient_tools import read_image
    from brobuddy_core.security import shield
    from PIL import Image
    p = tmp_path/'screen.png'
    Image.new('RGB', (30, 20)).save(p)
    token = shield.begin_run('ambient-read')
    try:
        result = await read_image(str(p))
        assert result['image_base64'] and result['mime_type'] == 'image/jpeg'
        assert shield.current_run().tainted
    finally:
        shield.end_run(token)


@pytest.mark.asyncio
async def test_watch_service_detects_actual_vnode_events_and_closes(tmp_path):
    from brobuddy_core.ambient import AmbientService
    folder = tmp_path/'screens'
    folder.mkdir()
    bus, received = EventBus(), []
    bus.subscribe_all(received.append)
    service = AmbientService(bus, path=tmp_path/'settings.json', folders={'screenshot':folder})
    await service.start()
    assert service._watchers == {}
    await service.configure({'enabled':True})
    watcher = service._watchers['screenshot']
    (folder/'new.png').write_bytes(b'not read by watcher')
    try:
        for _ in range(30):
            if received:
                break
            await asyncio.sleep(.1)
        assert len(received) == 1
        assert received[0].source_path == str(folder/'new.png')
        assert AmbientService(bus, path=service.path).ambient_enabled
        await service.configure({'enabled':False})
        assert watcher.fd is None
        assert service._watchers == {}
    finally:
        await service.stop()


@pytest.mark.asyncio
async def test_disabling_serializes_with_inflight_click(tmp_path):
    from brobuddy_core.ambient import AmbientService
    started, release = asyncio.Event(), asyncio.Event()
    async def runner(*args):
        started.set()
        await release.wait()
        return {'status':'accepted'}
    service = AmbientService(EventBus(), path=tmp_path/'settings.json', runner=runner)
    await service.configure({'enabled':True})
    bubble = await service.terminal(exit_code=1, command='false', cwd='/')
    task = asyncio.create_task(service.action(bubble.id, bubble.actions[0]['id']))
    await started.wait()
    disable = asyncio.create_task(service.configure({'enabled':False}))
    await asyncio.sleep(0)
    release.set()
    results = await asyncio.gather(task, disable, return_exceptions=True)
    assert not any(isinstance(r, BaseException) for r in results)
    assert not service.ambient_enabled

