import time
from unittest.mock import AsyncMock

import pytest

from brobuddy_core.events import PointerEvent
from brobuddy_core.tools.pointer import jpeg_size, validate_pointer
from brobuddy_core.tools import pointer
from brobuddy_core.tools.registry import ToolRegistry


def geometry():
    return dict(display_id=1, image_width=1280, image_height=832, origin_x=0, origin_y=0,
                screen_width=1512, screen_height=982, captured_at=time.monotonic())


def test_encoded_jpeg_dimensions():
    # SOF with 3 components; independent of full-resolution capture metadata.
    assert jpeg_size(b'\xff\xd8\xff\xc0\x00\x11\x08\x03\x40\x05\x00' + b'\x00' * 10) == (1280, 832)


@pytest.mark.parametrize('x,y,duration', [(-1, 1, 3), (1280, 1, 3), (1, 832, 3),
                                        (float('nan'), 1, 3), (1, 1, float('inf')), (True, 1, 3), (1, 1, 11)])
def test_invalid_pointer(x, y, duration):
    with pytest.raises(ValueError):
        validate_pointer(x, y, '', duration, geometry())


def test_stale_and_missing_screenshot():
    for source in [None, geometry() | {'captured_at': time.monotonic() - 121}]:
        with pytest.raises(ValueError):
            validate_pointer(1, 1, '', 3, source)


def test_pointer_never_exposes_private_fields():
    payload = validate_pointer(640, 416, 'Wi-Fi', 3, geometry())
    assert 'captured_at' not in payload
    assert 'api_key' not in PointerEvent.from_payload(payload | {'api_key': 'dummy'}).payload


@pytest.mark.parametrize('label', ['x' * 161, 'line\nbreak'])
def test_pointer_label_bounds(label):
    with pytest.raises(ValueError):
        validate_pointer(1, 1, label, 3, geometry())

@pytest.mark.asyncio
async def test_screenshot_provenance_and_fallback_invalidate_old_pointer(monkeypatch):
    registry = ToolRegistry()
    original = AsyncMock(return_value={'status': 'captured'})
    registry.register('take_screenshot', '', {})(original)
    pointer.register_pointer_tools(registry)
    source = geometry()
    monkeypatch.setattr(pointer, '_capture_identified', lambda *args: ({'status': 'captured'}, source))
    await registry.execute('take_screenshot', {})
    result = await registry.execute('point_at', {'x': 1, 'y': 1})
    assert result['pointer']['display_id'] == 1
    original.assert_not_called()
    monkeypatch.setattr(pointer, '_capture_identified', lambda *args: (None, None))
    await registry.execute('take_screenshot', {})
    original.assert_awaited_once()
    with pytest.raises(ValueError):
        await registry.execute('point_at', {'x': 1, 'y': 1})


def node(role, title=None, x=100, y=100, width=40, height=20, **kw):
    return dict(role=role, title=title, x=x, y=y, width=width, height=height, **kw)


def test_rank_exact_beats_prefix_beats_substring():
    nodes = [node('AXButton', 'Reload page now', value=None), node('AXButton', 'Refresh all'),
             node('AXButton', 'Refresh')]
    assert pointer.rank_elements('refresh', nodes)['title'] == 'Refresh'
    assert pointer.rank_elements('refresh', nodes[:2])['title'] == 'Refresh all'
    assert pointer.rank_elements('page', nodes[:1])['title'] == 'Reload page now'


def test_rank_prefers_actionable_role_for_same_match():
    nodes = [node('AXImage', 'Refresh'), node('AXButton', 'Refresh', x=300)]
    assert pointer.rank_elements('REFRESH', nodes)['role'] == 'AXButton'


def test_rank_skips_secure_fields_offscreen_and_unmatched():
    nodes = [node('AXSecureTextField', 'Password', value='hunter2'), node('AXButton', 'Password', width=0)]
    assert pointer.rank_elements('password', nodes) is None
    assert pointer.rank_elements('', [node('AXButton', 'x')]) is None


def test_value_only_read_for_static_text_and_buttons():
    assert pointer.rank_elements('secret', [node('AXTextField', None, value='secret')]) is None
    button = node('AXButton', None, x=500)
    assert pointer.rank_elements('hello', [node('AXStaticText', None, value='hello', control=button)]) is button


def test_text_label_points_at_its_control_never_at_the_word():
    button = node('AXButton', None, description=None, x=40, y=60, width=24, height=24)
    label = node('AXStaticText', 'Refresh', x=70, y=64, width=60, height=16, control=button)
    assert pointer.rank_elements('refresh', [button, label]) is button
    # A bare word with no control behind it is not a target.
    assert pointer.rank_elements('refresh', [node('AXStaticText', 'Refresh')]) is None
    assert pointer.rank_elements('refresh', [node('AXHeading', 'Refresh')]) is None


def test_alternative_names_and_containers():
    reload = node('AXButton', None, description='Reload')
    window = node('AXWindow', 'Refresh tips', width=1000, height=800)
    assert pointer.rank_elements('Refresh|Reload', [window, reload]) is reload
    assert pointer.rank_elements('refresh', [window]) is None
    assert pointer.rank_elements(' | ', [reload]) is None


def test_offscreen_control_is_skipped_even_when_its_label_matches(monkeypatch):
    hidden = node('AXButton', None, x=-500)
    visible = node('AXButton', 'Refresh', x=300)
    nodes = [hidden, node('AXStaticText', 'Refresh', control=hidden), visible]
    monkeypatch.setattr(pointer, '_collect_frontmost_nodes', lambda: (nodes, None, []))
    monkeypatch.setattr(pointer, '_display_for_point', lambda x, y: None if x < 0 else (1, 0, 0, 1920, 1080))
    found = pointer._locate_element('refresh', 'Refresh', 3)
    assert found['pointer']['x'] == 320


def test_targets_under_brobuddy_or_outside_the_window_are_skipped(monkeypatch):
    under_hud = node('AXButton', 'Refresh', x=100, y=100)
    behind = node('AXButton', 'Refresh', x=1500, y=100)      # another window of the same app
    visible = node('AXButton', 'Refresh', x=400, y=300)
    window, hud = (0, 0, 1000, 800), (50, 50, 200, 200)
    monkeypatch.setattr(pointer, '_collect_frontmost_nodes', lambda: ([under_hud, behind, visible], window, [hud]))
    monkeypatch.setattr(pointer, '_display_for_point', lambda x, y: (1, 0, 0, 1920, 1080))
    assert pointer._locate_element('refresh', 'Refresh', 3)['pointer']['x'] == 420
    monkeypatch.setattr(pointer, '_collect_frontmost_nodes', lambda: ([under_hud], window, [hud]))
    assert pointer._locate_element('refresh', 'Refresh', 3) is None


def test_password_subrole_panes_and_role_names_never_match():
    password = node('AXTextField', 'Password', subrole='AXSecureTextField')
    assert pointer.rank_elements('password', [password]) is None
    assert pointer.rank_elements('refresh', [node('AXLink', 'Refresh', width=900, height=400)]) is None
    assert pointer.rank_elements('button', [node('AXButton', None, role_description='button')]) is None
    assert pointer.rank_elements('tips', [node('AXTabGroup', 'Tips')]) is None


@pytest.mark.asyncio
async def test_locator_errors_degrade_to_the_fallback_message(monkeypatch):
    registry = ToolRegistry()
    registry.register('take_screenshot', '', {})(AsyncMock())
    pointer.register_pointer_tools(registry)
    def boom(*a):
        raise KeyError('AXChildren')
    monkeypatch.setattr(pointer, '_locate_element', boom)
    result = await registry.execute('point_at_element', {'query': 'Refresh\x07' * 30})
    assert result['status'] == 'error' and 'take_screenshot' in result['error']
    assert '\x07' not in result['error'] and len(result['error']) < 260


def test_target_app_is_never_brobuddy(monkeypatch):
    import sys, types
    fake = types.SimpleNamespace(kCGWindowListOptionOnScreenOnly=1, kCGWindowListExcludeDesktopElements=16, kCGNullWindowID=0,
        CGWindowListCopyWindowInfo=lambda opts, wid: [
            {'kCGWindowOwnerPID': 11, 'kCGWindowLayer': 25, 'kCGWindowOwnerName': 'BroBuddy'},   # island panel
            {'kCGWindowOwnerPID': 11, 'kCGWindowLayer': 0, 'kCGWindowOwnerName': 'BroBuddy'},    # HUD window in front
            {'kCGWindowOwnerPID': 33, 'kCGWindowLayer': 0, 'kCGWindowOwnerName': 'Helper',
             'kCGWindowBounds': {'X': 0, 'Y': 0, 'Width': 1, 'Height': 1}},                    # 1x1 helper
            {'kCGWindowOwnerPID': 22, 'kCGWindowLayer': 0, 'kCGWindowOwnerName': 'Google Chrome', 'kCGWindowAlpha': 1.0,
             'kCGWindowBounds': {'X': 0, 'Y': 25, 'Width': 1200, 'Height': 800}},
        ])
    monkeypatch.setitem(sys.modules, 'Quartz', fake)
    assert pointer._target_pid({11}) == 22
    assert pointer._target_pid({11, 22}) is None


def test_element_pointer_uses_display_relative_coordinates():
    display = (7, 1512, 0, 1920, 1080)
    payload = pointer.build_element_pointer(node('AXButton', 'Go', x=1600, y=100, width=40, height=20),
                                            display, 'Go', 4)
    assert (payload['x'], payload['y'], payload['display_id']) == (108, 110, 7)
    assert payload['image_width'] == payload['screen_width'] == 1920 and payload['origin_x'] == 1512
    assert 'captured_at' not in payload
    assert PointerEvent.from_payload(payload).payload['label'] == 'Go'
    with pytest.raises(ValueError):
        pointer.build_element_pointer(node('AXButton', 'Go', x=5000), display, 'Go', 4)


@pytest.mark.asyncio
async def test_point_at_element_tool_found_and_not_found(monkeypatch):
    registry = ToolRegistry()
    registry.register('take_screenshot', '', {})(AsyncMock())
    pointer.register_pointer_tools(registry)
    monkeypatch.setattr(pointer, '_locate_element', lambda q, l, d: {'status': 'pointed', 'pointer': {'x': 1}})
    assert (await registry.execute('point_at_element', {'query': 'Refresh'}))['status'] == 'pointed'
    monkeypatch.setattr(pointer, '_locate_element', lambda q, l, d: None)
    result = await registry.execute('point_at_element', {'query': 'Nope'})
    assert result['status'] == 'error' and 'take_screenshot' in result['error']

    def untrusted(*args):
        raise PermissionError('Accessibility permission is not granted to BroBuddy')
    monkeypatch.setattr(pointer, '_locate_element', untrusted)
    assert 'Accessibility' in (await registry.execute('point_at_element', {'query': 'x'}))['error']


# --- click tools ------------------------------------------------------------

def _click_registry(monkeypatch, brobuddy_rects=(), moved=False):
    order, clicks, published = [], [], []
    registry = ToolRegistry()
    registry.register('take_screenshot', '', {})(AsyncMock())
    pointer.register_pointer_tools(registry)
    monkeypatch.setattr(pointer, 'GLIDE_WAIT', 0)
    positions = iter([(10, 10), (500, 500) if moved else (12, 11)])
    monkeypatch.setattr(pointer, '_mouse_location', lambda: next(positions, (12, 11)))

    async def publisher(payload):
        order.append('publish')
        published.append(payload)
    pointer.set_pointer_publisher(publisher)

    async def fake_click(gx, gy, button, double):
        order.append('click')
        clicks.append((gx, gy, button, double))
        return {'status': 'success'}
    monkeypatch.setattr(pointer, '_click_at', fake_click)
    monkeypatch.setattr(pointer, '_brobuddy_on_top_at', lambda x, y, skip: any(pointer._contains(r, x, y) for r in brobuddy_rects))
    monkeypatch.setattr(pointer, '_brobuddy_pids', lambda: set())
    monkeypatch.setattr(pointer, '_locate_element', lambda q, l, d: None)  # no live AX in tests
    return registry, order, clicks, published


@pytest.mark.asyncio
async def test_click_element_publishes_before_clicking(monkeypatch):
    registry, order, clicks, published = _click_registry(monkeypatch)
    display = (1, 100, 50, 1000, 800)
    payload = pointer.build_element_pointer(node('AXButton', 'Go', x=300, y=200, width=40, height=20), display, 'Go', 1.5)
    monkeypatch.setattr(pointer, '_locate_element', lambda q, l, d: {
        'status': 'pointed', 'pointer': payload, 'element': {'role': 'AXButton', 'title': 'Go'}})
    result = await registry.execute('click_element', {'query': 'Go|Start', 'double': True})
    assert order == ['publish', 'click']
    assert published[0]['click'] is True
    assert clicks == [(320, 210, 'left', True)]
    assert result['status'] == 'clicked' and 'pointer' not in result
    assert result['element'] == {'role': 'AXButton', 'title': 'Go'}
    pointer.set_pointer_publisher(None)


@pytest.mark.asyncio
async def test_click_without_publisher_still_clicks(monkeypatch):
    registry, order, clicks, _ = _click_registry(monkeypatch)
    pointer.set_pointer_publisher(None)
    payload = pointer.build_element_pointer(node('AXButton', 'Go'), (1, 0, 0, 1000, 800), 'Go', 1.5)
    monkeypatch.setattr(pointer, '_locate_element', lambda q, l, d: {'pointer': payload, 'element': {}})
    assert (await registry.execute('click_element', {'query': 'Go'}))['status'] == 'clicked'
    assert order == ['click']


@pytest.mark.asyncio
async def test_mouse_moved_cancels_click(monkeypatch):
    registry, order, clicks, _ = _click_registry(monkeypatch, moved=True)
    payload = pointer.build_element_pointer(node('AXButton', 'Go'), (1, 0, 0, 1000, 800), 'Go', 1.5)
    monkeypatch.setattr(pointer, '_locate_element', lambda q, l, d: {'pointer': payload, 'element': {}})
    result = await registry.execute('click_element', {'query': 'Go'})
    assert result['status'] == 'cancelled' and 'moved the mouse' in result['error']
    assert clicks == []
    pointer.set_pointer_publisher(None)


@pytest.mark.asyncio
async def test_click_element_not_found_points_to_click_point(monkeypatch):
    registry, order, clicks, _ = _click_registry(monkeypatch)
    monkeypatch.setattr(pointer, '_locate_element', lambda q, l, d: None)
    result = await registry.execute('click_element', {'query': 'Nope'})
    assert result['status'] == 'error' and 'take_screenshot' in result['error'] and 'click_point' in result['error']
    assert clicks == [] and order == []
    pointer.set_pointer_publisher(None)


@pytest.mark.asyncio
async def test_click_point_converts_coordinates(monkeypatch):
    registry, order, clicks, published = _click_registry(monkeypatch)
    source = geometry() | {'origin_x': 100, 'origin_y': 50}
    monkeypatch.setattr(pointer, '_capture_identified', lambda *a: ({'status': 'captured'}, source))
    await registry.execute('take_screenshot', {})
    result = await registry.execute('click_point', {'x': 640, 'y': 416, 'label': 'OK', 'button': 'right'})
    assert clicks == [(100 + 640 / 1280 * 1512, 50 + 416 / 832 * 982, 'right', False)]
    assert result['status'] == 'clicked' and 'pointer' not in result
    assert order == ['publish', 'click'] and published[0]['click'] is True
    with pytest.raises(ValueError):
        await registry.execute('click_point', {'x': 5000, 'y': 1})
    pointer.set_pointer_publisher(None)


@pytest.mark.asyncio
async def test_click_point_refuses_inside_brobuddy_window(monkeypatch):
    registry, order, clicks, _ = _click_registry(monkeypatch, brobuddy_rects=[(700, 400, 200, 200)])
    monkeypatch.setattr(pointer, '_capture_identified', lambda *a: ({'status': 'captured'}, geometry()))
    await registry.execute('take_screenshot', {})
    result = await registry.execute('click_point', {'x': 640, 'y': 416})  # lands at (756, 491)
    assert result['status'] == 'error' and 'BroBuddy' in result['error']
    assert clicks == [] and order == []
    pointer.set_pointer_publisher(None)


def test_pointer_event_keeps_click_and_drops_unknown_fields():
    payload = validate_pointer(1, 1, 'x', 3, geometry())
    kept = PointerEvent.from_payload(payload | {'click': 1, 'token': 'secret'}).payload
    assert kept['click'] is True and 'token' not in kept
    assert 'click' not in PointerEvent.from_payload(payload).payload


def test_fullscreen_pointer_overlay_is_not_a_brobuddy_rect(monkeypatch):
    import sys, types
    fake = types.SimpleNamespace(kCGWindowListOptionOnScreenOnly=1, kCGWindowListExcludeDesktopElements=16, kCGNullWindowID=0,
        CGWindowListCopyWindowInfo=lambda opts, wid: [
            {'kCGWindowOwnerPID': 11, 'kCGWindowLayer': 1000, 'kCGWindowOwnerName': 'BroBuddy',      # pointer overlay
             'kCGWindowBounds': {'X': 0, 'Y': 0, 'Width': 1512, 'Height': 982}},
            {'kCGWindowOwnerPID': 11, 'kCGWindowLayer': 3, 'kCGWindowOwnerName': 'BroBuddy',         # approval card
             'kCGWindowBounds': {'X': 600, 'Y': 300, 'Width': 300, 'Height': 200}},
        ])
    monkeypatch.setitem(sys.modules, 'Quartz', fake)
    assert pointer._scan_windows({11})[2] == [(600.0, 300.0, 300.0, 200.0)]


@pytest.mark.asyncio
async def test_brobuddy_window_appearing_during_glide_blocks_click(monkeypatch):
    registry, order, clicks, _ = _click_registry(monkeypatch)
    payload = pointer.build_element_pointer(node('AXButton', 'Go', x=300, y=200), (1, 0, 0, 1000, 800), 'Go', 1.5)
    monkeypatch.setattr(pointer, '_locate_element', lambda q, l, d: {'pointer': payload, 'element': {}})
    monkeypatch.setattr(pointer, '_brobuddy_on_top_at', lambda x, y, skip: True)  # approval card popped up mid-glide
    result = await registry.execute('click_element', {'query': 'Go'})
    assert result['status'] == 'error' and 'BroBuddy' in result['error']
    assert clicks == [] and order == ['publish']
    pointer.set_pointer_publisher(None)


def _fake_ax(monkeypatch):
    attrs = {"AXRole": "role", "AXSubrole": "subrole", "AXTitle": "title", "AXDescription": "desc",
             "AXValue": "value", "AXChildren": "kids", "AXHelp": "help", "AXIdentifier": "ident"}
    monkeypatch.setattr(pointer, "_ax_value", lambda el, a: el.get(attrs.get(a, a)) if isinstance(el, dict) else None)
    monkeypatch.setattr(pointer, "_ax_point_size", lambda el: el.get("geo"))


def test_sidebar_row_stands_in_for_a_label_without_a_button(monkeypatch):
    _fake_ax(monkeypatch)
    text = {"role": "AXStaticText", "value": "Downloads", "geo": (800, 389, 80, 20)}
    row = {"role": "AXRow", "geo": (770, 385, 150, 28),
           "kids": [{"role": "AXCell", "geo": (770, 385, 150, 28), "kids": [text]}]}
    window = {"role": "AXWindow", "geo": (755, 139, 920, 436),
              "kids": [{"role": "AXOutline", "geo": (755, 180, 160, 380), "kids": [row]}]}
    nodes = pointer._walk({}, window)
    target = pointer.rank_elements("Downloads", nodes)
    assert target is not None and target["role"] == "AXRow" and target["x"] == 770


def test_button_inside_a_row_still_wins_over_the_row(monkeypatch):
    _fake_ax(monkeypatch)
    label = {"role": "AXStaticText", "value": "Reload", "geo": (110, 105, 30, 12)}
    button = {"role": "AXButton", "geo": (100, 100, 50, 24), "kids": [label]}
    row = {"role": "AXRow", "geo": (0, 95, 400, 34), "kids": [button]}
    nodes = pointer._walk({}, {"role": "AXWindow", "geo": (0, 0, 800, 600), "kids": [row]})
    assert pointer.rank_elements("Reload", nodes)["role"] == "AXButton"


def test_wide_list_row_is_not_used_as_a_target(monkeypatch):
    _fake_ax(monkeypatch)
    text = {"role": "AXStaticText", "value": "Downloads", "geo": (300, 200, 80, 18)}
    row = {"role": "AXRow", "geo": (200, 196, 900, 24), "kids": [text]}  # full-width file-list row
    nodes = pointer._walk({}, {"role": "AXWindow", "geo": (0, 0, 1200, 800), "kids": [row]})
    assert pointer.rank_elements("Downloads", nodes) is None


def _fake_windows(monkeypatch, windows):
    import sys, types
    monkeypatch.setitem(sys.modules, 'Quartz', types.SimpleNamespace(
        kCGWindowListOptionOnScreenOnly=1, kCGWindowListExcludeDesktopElements=16, kCGNullWindowID=0,
        CGWindowListCopyWindowInfo=lambda opts, wid: windows))
    monkeypatch.setattr(pointer, '_display_under_mouse', lambda: None)


FINDER = {'kCGWindowOwnerPID': 22, 'kCGWindowLayer': 0, 'kCGWindowOwnerName': 'Finder',
          'kCGWindowBounds': {'X': 755, 'Y': 139, 'Width': 920, 'Height': 436}}
BROBUDDY_MAIN = {'kCGWindowOwnerPID': 11, 'kCGWindowLayer': 0, 'kCGWindowOwnerName': 'BroBuddy',
               'kCGWindowBounds': {'X': 437, 'Y': 189, 'Width': 1020, 'Height': 728}}


def test_brobuddy_window_behind_the_target_app_hides_nothing(monkeypatch):
    _fake_windows(monkeypatch, [FINDER, BROBUDDY_MAIN])
    pid, bounds, rects = pointer._scan_windows({11})
    assert pid == 22 and rects == []
    assert pointer._brobuddy_on_top_at(800, 389, {11}) is False   # Finder sidebar is on top
    assert pointer._brobuddy_on_top_at(600, 800, {11}) is True    # only BroBuddy there


def test_brobuddy_window_in_front_of_the_target_app_still_hides_it(monkeypatch):
    _fake_windows(monkeypatch, [BROBUDDY_MAIN, FINDER])
    pid, bounds, rects = pointer._scan_windows({11})
    assert pid == 22 and rects == [(437.0, 189.0, 1020.0, 728.0)]
    assert pointer._brobuddy_on_top_at(800, 389, {11}) is True


def test_click_through_overlay_never_counts_as_on_top(monkeypatch):
    overlay = {'kCGWindowOwnerPID': 11, 'kCGWindowLayer': 1000, 'kCGWindowOwnerName': 'BroBuddy',
               'kCGWindowBounds': {'X': 0, 'Y': 0, 'Width': 1512, 'Height': 982}}
    _fake_windows(monkeypatch, [overlay, FINDER, BROBUDDY_MAIN])
    assert pointer._brobuddy_on_top_at(800, 389, {11}) is False
    assert pointer._scan_windows({11})[2] == []


def test_item_in_a_second_window_of_the_app_is_found_when_visible(monkeypatch):
    front = (755, 139, 920, 436)
    back = (10, 160, 720, 420)
    def label_in_row(x, y, w, h, occluded):
        row = node('AXRow', None, x=x, y=y, width=w, height=h) | {'frame': back, 'occluded': occluded}
        text = node('AXStaticText', None, x=x + 30, y=y + 5, width=70, height=18, value='Downloads', control=row)
        return [row, text | {'frame': back, 'occluded': occluded}]
    covered = label_in_row(800, 383, 142, 32, True)
    visible = label_in_row(20, 330, 140, 28, False)
    monkeypatch.setattr(pointer, '_display_for_point', lambda x, y: (1, 0, 0, 1440, 900))
    monkeypatch.setattr(pointer, '_collect_frontmost_nodes', lambda: (covered + visible, front, []))
    found = pointer._locate_element('Downloads', 'Downloads', 2)
    assert found and (found['pointer']['x'], found['pointer']['y']) == (90, 344)
    monkeypatch.setattr(pointer, '_collect_frontmost_nodes', lambda: (covered, front, []))
    assert pointer._locate_element('Downloads', 'Downloads', 2) is None


def _snap_registry(monkeypatch, element_at):
    registry, order, clicks, published = _click_registry(monkeypatch)
    monkeypatch.setattr(pointer, '_capture_identified', lambda *a: ({'status': 'captured'}, geometry()))
    seen = []
    def locate(q, l, d):
        seen.append(q)
        if element_at is None:
            return None
        return {'pointer': pointer.build_element_pointer(node('AXRow', None, x=element_at[0] - 70, y=element_at[1] - 14,
                width=140, height=28), (1, 0, 0, 1512, 982), l, d), 'element': {'role': 'AXRow', 'title': ''}}
    monkeypatch.setattr(pointer, '_locate_element', locate)
    return registry, clicks, seen


@pytest.mark.asyncio
async def test_point_at_snaps_a_near_miss_onto_the_real_element(monkeypatch):
    registry, _, seen = _snap_registry(monkeypatch, element_at=(90, 344))
    await registry.execute('take_screenshot', {})
    # guess (68, 396) image px = (80.3, 467.5) pt: ~125 pt from the real row, within the snap radius
    result = await registry.execute('point_at', {'x': 68, 'y': 396, 'label': 'Downloads'})
    assert seen == ['Downloads'] and (result['pointer']['x'], result['pointer']['y']) == (90, 344)
    pointer.set_pointer_publisher(None)


@pytest.mark.asyncio
async def test_point_at_keeps_the_guess_when_the_match_is_far_or_unlabelled(monkeypatch):
    registry, _, seen = _snap_registry(monkeypatch, element_at=(1400, 900))
    await registry.execute('take_screenshot', {})
    far = await registry.execute('point_at', {'x': 68, 'y': 396, 'label': 'Downloads'})
    assert (far['pointer']['x'], far['pointer']['y']) == (68, 396)
    plain = await registry.execute('point_at', {'x': 68, 'y': 396})
    assert seen == ['Downloads'] and (plain['pointer']['x'], plain['pointer']['y']) == (68, 396)
    pointer.set_pointer_publisher(None)


@pytest.mark.asyncio
async def test_click_point_clicks_the_snapped_element(monkeypatch):
    registry, clicks, _ = _snap_registry(monkeypatch, element_at=(90, 344))
    await registry.execute('take_screenshot', {})
    result = await registry.execute('click_point', {'x': 68, 'y': 396, 'label': 'Downloads'})
    assert result['status'] == 'clicked' and clicks == [(90, 344, 'left', False)]
    pointer.set_pointer_publisher(None)
