import pytest
from brobuddy_core.events import EventBus


@pytest.mark.asyncio
async def test_default_drawing_bounds_preserve_secondary_display(monkeypatch):
    import sys
    from types import SimpleNamespace
    from brobuddy_core.tools import pointer
    from brobuddy_core.tools.draw import DrawingService

    quartz = SimpleNamespace(CGMainDisplayID=lambda: 1, CGGetActiveDisplayList=lambda *_: (0, [1, 2], 2))
    monkeypatch.setitem(sys.modules, 'Quartz', quartz)
    monkeypatch.setattr(pointer, '_display_bounds', {1: (0, 0, 1440, 900), 2: (-1280, -200, 1280, 960)}.get)
    bus = EventBus()
    events = []
    bus.subscribe_all(events.append)
    await DrawingService(bus.publish).draw(strokes=[
        {'type': 'arrow', 'from': {'x': -240, 'y': -90}, 'to': {'x': 1800, 'y': 1000}}])
    assert events[0].strokes[0]['from'] == {'x': -240, 'y': -90}
    assert events[0].strokes[0]['to'] == {'x': 1440, 'y': 900}


@pytest.mark.asyncio
async def test_draw_validates_clamps_and_publishes():
    from brobuddy_core.tools.draw import DrawingService
    bus = EventBus()
    events = []
    bus.subscribe_all(events.append)
    draw = DrawingService(bus.publish, bounds=lambda: (0, 0, 100, 80))
    result = await draw.draw(strokes=[{'type': 'arrow', 'from': {'x': -20, 'y': 10}, 'to': {'x': 300, 'y': 200}}])
    assert events[0].event_type == 'draw_strokes'
    assert events[0].strokes[0]['to'] == {'x': 100, 'y': 80}
    assert events[0].strokes[0]['from']['x'] == 0
    assert events[0].auto_fade_seconds == 3
    await draw.clear(id=result['id'])
    assert events[1].event_type == 'draw_clear'
    assert events[1].id == result['id']


@pytest.mark.asyncio
@pytest.mark.parametrize('payload', [
    {'strokes': []}, {'strokes': [{'type': 'bad'}]},
    {'strokes': [{'type': 'numbered_pin', 'point': {'x': True, 'y': 0}}]},
    {'strokes': [{'type': 'circle', 'rect': {'x': 0, 'y': 0, 'width': -1, 'height': 2}}]},
    {'strokes': [{'type': 'arrow', 'from': {'x': 0, 'y': 0}, 'to': {'x': float('nan'), 'y': 0}}]},
    {'strokes': [{'type': 'numbered_pin', 'point': {'x': 0, 'y': 0}, 'label': 'a'*81}]},
    {'strokes': [{'type': 'numbered_pin', 'point': {'x': 0, 'y': 0}, 'surprise': 1}]},
    {'strokes': [{'type': 'numbered_pin', 'point': {'x': 0, 'y': 0, 'z': 1}}]},
    {'strokes': [{'type': 'box', 'rect': {'x': 0, 'y': 0, 'width': 1, 'height': 2}}], 'extra': 1},
    {'strokes': [{'type': 'numbered_pin', 'point': {'x': 0, 'y': 0}}], 'auto_fade_seconds': 0.1},
    {'strokes': [{'type': 'numbered_pin', 'point': {'x': 0, 'y': 0}}], 'mode': 'click'},
    {'strokes': [{'type': 'numbered_pin', 'point': {'x': 0, 'y': 0}}]*51},
    {'strokes': [{'type': 'freehand', 'points': [{'x': 0, 'y': 0}]*501}]},
])
async def test_draw_rejects_invalid_payload(payload):
    from brobuddy_core.tools.draw import DrawingService
    async def emit(event):
        pytest.fail('Invalid input must not publish')
    draw = DrawingService(emit, bounds=lambda: (0, 0, 100, 80))
    with pytest.raises(ValueError):
        await draw.draw(**payload)


@pytest.mark.asyncio
async def test_draw_rate_limit_and_ax_helper():
    from brobuddy_core.tools.draw import DrawingService, element_stroke
    events = []
    async def emit(event):
        events.append(event)
    now = [0.0]
    draw = DrawingService(emit, bounds=lambda: (0, 0, 100, 80), clock=lambda: now[0])
    stroke = element_stroke({'x': 20, 'y': 30, 'width': 40, 'height': 10}, label='Export')
    assert stroke['rect'] == {'x': 20, 'y': 30, 'width': 40, 'height': 10}
    for _ in range(10):
        await draw.draw(strokes=[stroke])
    with pytest.raises(ValueError, match='rate'):
        await draw.draw(strokes=[stroke])
    now[0] = 1.01
    await draw.draw(strokes=[stroke])


@pytest.mark.asyncio
async def test_registry_draw_unknown_keys_not_silently_filtered():
    from brobuddy_core.tools.draw import register_draw_tools
    from brobuddy_core.tools.registry import ToolRegistry
    from brobuddy_core.security.policy import SecurityPolicy, ActionSeverity
    registry = ToolRegistry()
    register_draw_tools(registry)
    assert SecurityPolicy().evaluate('draw_on_screen', {}).severity == ActionSeverity.SAFE
    with pytest.raises(ValueError):
        await registry.execute('draw_on_screen', {'strokes': [], 'bogus': 1})

@pytest.mark.asyncio
async def test_draw_in_screenshot_space_maps_to_points_on_the_captured_display():
    import time
    from brobuddy_core.tools.draw import DrawingService
    bus = EventBus()
    events = []
    bus.subscribe_all(events.append)
    # 1280 px image of a 1440x900 pt display sitting left of the main one.
    geometry = dict(image_width=1280, image_height=800, origin_x=-1440, origin_y=0,
                    screen_width=1440, screen_height=900, captured_at=time.monotonic())
    draw = DrawingService(bus.publish, bounds=lambda: (-1440, 0, 2880, 900), geometry=lambda: geometry)
    await draw.draw(space='screenshot', strokes=[
        {'type': 'circle', 'rect': {'x': 640, 'y': 400, 'width': 128, 'height': 32}},
        {'type': 'arrow', 'from': {'x': 0, 'y': 0}, 'to': {'x': 1280, 'y': 800}}])
    circle, arrow = events[0].strokes
    assert circle['rect'] == {'x': -720.0, 'y': 450.0, 'width': 144.0, 'height': 36.0}
    assert arrow['from'] == {'x': -1440.0, 'y': 0.0} and arrow['to'] == {'x': 0.0, 'y': 900.0}
    # Default stays global points.
    await draw.draw(strokes=[{'type': 'numbered_pin', 'point': {'x': 10, 'y': 20}}])
    assert events[1].strokes[0]['point'] == {'x': 10, 'y': 20}


@pytest.mark.asyncio
async def test_draw_in_screenshot_space_requires_a_fresh_screenshot():
    from brobuddy_core.tools.draw import DrawingService
    stale = dict(image_width=1280, image_height=800, origin_x=0, origin_y=0,
                 screen_width=1440, screen_height=900, captured_at=-1e9)
    stroke = [{'type': 'numbered_pin', 'point': {'x': 1, 'y': 1}}]
    for geometry in (None, stale):
        draw = DrawingService(lambda e: None, bounds=lambda: (0, 0, 1440, 900), geometry=lambda: geometry)
        with pytest.raises(ValueError, match='fresh screenshot'):
            await draw.draw(space='screenshot', strokes=stroke)
    with pytest.raises(ValueError, match='space'):
        await DrawingService(lambda e: None, bounds=lambda: (0, 0, 9, 9)).draw(space='pixels', strokes=stroke)
