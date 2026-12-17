"""Validated, visual-only annotations. Coordinates are global Quartz screen points."""
from __future__ import annotations

import asyncio
import math
import time
import uuid
from collections import deque

from brobuddy_core.events import DrawClearEvent, DrawStrokesEvent

POINT = {'type': 'object', 'additionalProperties': False, 'required': ['x', 'y'],
         'properties': {'x': {'type': 'number'}, 'y': {'type': 'number'}}}
RECT = {'type': 'object', 'additionalProperties': False, 'required': ['x', 'y', 'width', 'height'],
        'properties': {'x': {'type': 'number'}, 'y': {'type': 'number'},
                       'width': {'type': 'number', 'exclusiveMinimum': 0},
                       'height': {'type': 'number', 'exclusiveMinimum': 0}}}
GEOMETRY = {'arrow': ('from', 'to'), 'underline': ('from', 'to'), 'circle': ('rect',),
            'box': ('rect',), 'numbered_pin': ('point',), 'lasso': ('points',), 'freehand': ('points',)}
STROKE = {'oneOf': [
    {'type': 'object', 'additionalProperties': False, 'required': ['type', *keys], 'properties': {
        'type': {'const': kind}, 'label': {'type': 'string', 'maxLength': 80},
        'text': {'type': 'string', 'maxLength': 80}, 'step': {'type': 'integer', 'minimum': 1, 'maximum': 50},
        **{key: RECT if key == 'rect' else {'type': 'array', 'items': POINT, 'minItems': 3 if kind == 'lasso' else 2,
                                          'maxItems': 500} if key == 'points' else POINT for key in keys}}}
    for kind, keys in GEOMETRY.items()]}
DRAW_SCHEMA = {'type': 'object', 'additionalProperties': False, 'required': ['strokes'], 'properties': {
    'strokes': {'type': 'array', 'minItems': 1, 'maxItems': 50, 'items': STROKE},
    'auto_fade_seconds': {'type': 'number', 'minimum': .5, 'maximum': 15, 'default': 3},
    'mode': {'type': 'string', 'enum': ['coach', 'background', 'full_hands'], 'default': 'coach'},
    'space': {'type': 'string', 'enum': ['screen_points', 'screenshot'], 'default': 'screen_points'}}}
SCREENSHOT_MAX_AGE = 120  # seconds, same freshness rule as point_at


def screenshot_to_points(strokes, geometry):
    """Map strokes given in the last take_screenshot image pixels to global screen points.
    The model sees a downscaled image (e.g. 1280 px of a 1440 pt screen); drawing those
    pixels as points lands ~11% short, so the server converts instead of the model."""
    sx = geometry['screen_width'] / geometry['image_width']
    sy = geometry['screen_height'] / geometry['image_height']
    ox, oy = geometry['origin_x'], geometry['origin_y']
    def point(p):
        return {'x': ox + p['x'] * sx, 'y': oy + p['y'] * sy}
    out = []
    for stroke in strokes:
        s = dict(stroke)
        for key in GEOMETRY[s['type']]:
            if key == 'rect':
                r = s[key]
                s[key] = {**point(r), 'width': r['width'] * sx, 'height': r['height'] * sy}
            elif key == 'points':
                s[key] = [point(p) for p in s[key]]
            else:
                s[key] = point(s[key])
        out.append(s)
    return out


def desktop_bounds():
    # Keep global Quartz coordinates: clamping to the primary screen destroys
    # negative offsets before the companion can choose the target display.
    import Quartz
    from brobuddy_core.tools.pointer import _display_bounds
    error, ids, count = Quartz.CGGetActiveDisplayList(64, None, None)
    if error or not count:
        raise RuntimeError('Screen geometry unavailable')
    frames = [_display_bounds(display) for display in ids[:count]]
    if not frames or not all(frames):
        raise RuntimeError('Screen geometry unavailable')
    left = min(x for x, _, _, _ in frames)
    top = min(y for _, y, _, _ in frames)
    return (left, top, max(x+w for x, _, w, _ in frames)-left,
            max(y+h for _, y, _, h in frames)-top)


def _number(value):
    if type(value) not in (int, float) or not math.isfinite(value) or abs(value) > 10_000_000:
        raise ValueError('Coordinates must be finite screen-point numbers within +/-10000000')
    return value


def validate_strokes(strokes, bounds):
    if not isinstance(strokes, list) or not 1 <= len(strokes) <= 50:
        raise ValueError('Expected 1..50 strokes')
    ox, oy, width, height = bounds
    def point(value):
        if not isinstance(value, dict) or set(value) != {'x', 'y'}:
            raise ValueError('Point requires exactly x and y')
        return {'x': max(ox, min(ox + width, _number(value['x']))),
                'y': max(oy, min(oy + height, _number(value['y'])))}
    total = 0
    clean = []
    for stroke in strokes:
        if not isinstance(stroke, dict) or not isinstance(stroke.get('type'), str) or stroke['type'] not in GEOMETRY:
            raise ValueError('Unknown stroke type')
        kind = stroke['type']
        keys = GEOMETRY[kind]
        if set(stroke) - {'type', 'label', 'step', 'text', *keys} or not set(keys) <= stroke.keys():
            raise ValueError('Unknown or missing stroke keys')
        out = {'type': kind}
        for key in ('label', 'text'):
            if key in stroke:
                value = stroke[key]
                if not isinstance(value, str) or len(value) > 80 or any(ord(c) < 32 for c in value):
                    raise ValueError('Labels/text must be plain text, at most 80 characters')
                out[key] = value
        if 'step' in stroke:
            if type(stroke['step']) is not int or not 1 <= stroke['step'] <= 50:
                raise ValueError('step must be an integer in 1..50')
            out['step'] = stroke['step']
        for key in keys:
            value = stroke[key]
            if key == 'rect':
                if not isinstance(value, dict) or set(value) != {'x', 'y', 'width', 'height'}:
                    raise ValueError('Rect requires x, y, width, height')
                x, y, w, h = (_number(value[k]) for k in ('x', 'y', 'width', 'height'))
                if w <= 0 or h <= 0:
                    raise ValueError('Rect dimensions must be positive')
                p, q = point({'x': x, 'y': y}), point({'x': x+w, 'y': y+h})
                out[key] = {**p, 'width': q['x']-p['x'], 'height': q['y']-p['y']}
                total += 2
            elif key == 'points':
                if not isinstance(value, list) or not (3 if kind == 'lasso' else 2) <= len(value) <= 500:
                    raise ValueError('Expected 2..500 points (3 minimum for lasso)')
                total += len(value)
                out[key] = [point(p) for p in value]
            else:
                out[key] = point(value)
                total += 1
        if total > 500:
            raise ValueError('At most 500 total points')
        clean.append(out)
    return clean


def element_stroke(element, *, kind='circle', label=''):
    """Accept an existing AX node, or point_at_element result, without clicking."""
    if 'pointer' in element:
        from brobuddy_core.tools.pointer import _global_point
        x, y = _global_point(element['pointer'])
        element = {'x': x-20, 'y': y-20, 'width': 40, 'height': 40}
    x, y, w, h = (element[k] for k in ('x', 'y', 'width', 'height'))
    if kind == 'circle':
        return {'type': kind, 'rect': {'x': x, 'y': y, 'width': w, 'height': h}, 'label': label}
    if kind == 'arrow':
        return {'type': kind, 'from': {'x': x-40, 'y': y-40}, 'to': {'x': x+w/2, 'y': y+h/2}, 'label': label}
    raise ValueError('AX highlights support circle or arrow')


def anchor_points(strokes, limit=6):
    """A few global points that say where strokes land: rect centres, pins, arrow heads, path ends."""
    points = []
    for stroke in strokes:
        if 'rect' in stroke:
            r = stroke['rect']
            points.append((r['x'] + r['width'] / 2, r['y'] + r['height'] / 2))
        elif 'to' in stroke:
            points.append((stroke['to']['x'], stroke['to']['y']))
        elif 'point' in stroke:
            points.append((stroke['point']['x'], stroke['point']['y']))
        elif stroke.get('points'):
            pts = stroke['points']
            points += [(p['x'], p['y']) for p in (pts[0], pts[len(pts) // 2], pts[-1])]
    return points[:limit]


async def private_field_guard(strokes):
    """Refusal text when any stroke lands on a password / card / OTP field, else None.
    Lookup failures never block a purely visual annotation."""
    from brobuddy_core.tools import pointer
    hits = await asyncio.wait_for(asyncio.gather(
        *(pointer._hit_test(x, y, 1.2) for x, y in anchor_points(strokes))), 2.5)
    return pointer.SENSITIVE_REFUSAL if any(h and h['sensitive'] for h in hits) else None


class DrawingService:
    def __init__(self, publish, *, bounds=desktop_bounds, clock=time.monotonic, geometry=lambda: None, guard=None):
        self.publish, self.bounds, self.clock, self.geometry = publish, bounds, clock, geometry
        self.guard = guard  # async (clean strokes) -> refusal text | None
        self._calls = deque()

    def _rate(self):
        now = self.clock()
        while self._calls and now-self._calls[0] >= 1:
            self._calls.popleft()
        if len(self._calls) >= 10:
            raise ValueError('Drawing rate limit: 10 calls per second')
        self._calls.append(now)

    async def draw(self, strokes=None, auto_fade_seconds=3, mode='coach', space='screen_points', **unknown):
        if unknown:
            raise ValueError('Unknown drawing keys')
        if type(auto_fade_seconds) not in (int, float) or not .5 <= auto_fade_seconds <= 15:
            raise ValueError('auto_fade_seconds must be .5..15')
        if mode not in ('coach', 'background', 'full_hands'):
            raise ValueError('Unknown drawing mode')
        if space not in ('screen_points', 'screenshot'):
            raise ValueError('space must be screen_points or screenshot')
        # Validate before invoking any OS APIs, including on unsupported systems.
        strokes = validate_strokes(strokes, (-10_000_000, -10_000_000, 20_000_000, 20_000_000))
        if space == 'screenshot':
            geometry = self.geometry()
            if not geometry or time.monotonic() - geometry['captured_at'] > SCREENSHOT_MAX_AGE:
                raise ValueError('Take a fresh screenshot before drawing in screenshot space')
            strokes = screenshot_to_points(strokes, geometry)
        clean = validate_strokes(strokes, self.bounds())
        if self.guard is not None:
            try:
                refusal = await self.guard(clean)
            except Exception:
                refusal = None  # an AX hiccup must not block a visual annotation
            if refusal:
                return {'status': 'error', 'error': refusal}
        self._rate()
        event = DrawStrokesEvent(id=str(uuid.uuid4()), strokes=clean, auto_fade_seconds=auto_fade_seconds, mode=mode)
        await self.publish(event)
        return {'status': 'drawn', 'id': event.id}

    async def clear(self, id='', **unknown):
        if unknown or not isinstance(id, str) or len(id) > 64 or any(ord(c) < 32 for c in id):
            raise ValueError('Invalid drawing id')
        self._rate()
        await self.publish(DrawClearEvent(id=id))
        return {'status': 'cleared', 'id': id}


def register_draw_tools(registry):
    async def publish(event):
        bus = getattr(registry, 'event_bus', None)
        if bus is None:
            raise RuntimeError('Drawing event bus is not attached')
        await bus.publish(event)
    service = DrawingService(publish, geometry=lambda: getattr(registry, 'screenshot_geometry', None),
                             guard=private_field_guard)
    registry.register('draw_on_screen', 'Draw temporary visual guidance only; never clicks. After take_screenshot, pass '
                      "space='screenshot' and coordinates in that image's pixels (the server converts them); "
                      'otherwise coordinates are global screen points.', DRAW_SCHEMA)(service.draw)
    registry.register('clear_drawing', 'Clear a drawing by id, or all drawings with empty id.', {
        'type': 'object', 'additionalProperties': False, 'properties': {'id': {'type': 'string', 'maxLength': 64}}})(service.clear)

    async def highlight_element(query, kind='circle', label='', auto_fade_seconds=3, **unknown):
        if unknown or not isinstance(query, str) or not 1 <= len(query) <= 160:
            raise ValueError('Expected a UI element query of 1..160 characters')
        from brobuddy_core.tools.pointer import SENSITIVE_REFUSAL, SensitiveFieldError, _locate_element
        try:
            found = await asyncio.wait_for(asyncio.to_thread(_locate_element, query, '', 3), 4)
        except SensitiveFieldError:
            return {'status': 'error', 'error': SENSITIVE_REFUSAL}
        if not found:
            return {'status': 'error', 'error': 'No visible matching element'}
        return await service.draw(strokes=[element_stroke(found, kind=kind, label=label or query[:80])], auto_fade_seconds=auto_fade_seconds)
    registry.register('highlight_element', 'Highlight a visible AX element such as the Export button, without clicking.', {
        'type': 'object', 'additionalProperties': False, 'required': ['query'], 'properties': {
            'query': {'type': 'string', 'maxLength': 160}, 'kind': {'enum': ['circle', 'arrow']},
            'label': {'type': 'string', 'maxLength': 80}, 'auto_fade_seconds': {'type': 'number', 'minimum': .5, 'maximum': 15}}})(highlight_element)
