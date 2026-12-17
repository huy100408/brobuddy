from brobuddy_core.events import AgentStatusEvent, ToolCallEvent, ToolResultEvent, RunFinishedEvent, SecurityShieldEvent, DrawStrokesEvent


def test_mascot_state_and_fake_clock():
    from brobuddy_core.mascot import MascotMapper
    now = [0.0]
    m = MascotMapper(clock=lambda: now[0])
    assert m.tick() == {'pose': 'normal', 'reason': 'idle'}
    assert m.tick() is None
    assert m.handle(AgentStatusEvent(status='thinking'))['pose'] == 'coffee'
    assert m.handle(ToolCallEvent(tool_name='execute_shell'))['pose'] == 'typing'
    assert m.handle(ToolCallEvent(tool_name='read_file'))['pose'] == 'working'
    assert m.handle(ToolResultEvent(is_error=True))['pose'] == 'angry'
    assert m.handle(RunFinishedEvent(reason='failed'))['pose'] == 'sad'
    assert m.handle(RunFinishedEvent(reason='completed'))['pose'] == 'success'
    m.handle(AgentStatusEvent(status='idle'))
    now[0] = 4
    assert m.tick()['pose'] == 'normal'
    now[0] = 305
    assert m.tick()['pose'] == 'sleeping'


def test_mascot_priority_holds_draw_and_tired():
    from brobuddy_core.mascot import MascotMapper
    now = [0.0]
    m = MascotMapper(clock=lambda: now[0])
    m.handle(AgentStatusEvent(status='thinking'))
    now[0] = 121
    assert m.tick()['pose'] == 'tired'
    assert m.handle(DrawStrokesEvent(id='d', auto_fade_seconds=3))['pose'] == 'artist'
    assert m.handle(SecurityShieldEvent())['pose'] == 'shield'
    now[0] = 124.5
    assert m.tick() is None
    now[0] = 125
    assert m.tick()['pose'] == 'tired'
    assert m.handle({'event_type': 'security_approval_resolved', 'decision': 'DENY'})['pose'] == 'sad'
    assert m.handle({'event_type': 'rate_limited'})['pose'] == 'tired'


def test_rate_limited_status_and_tool_result():
    from brobuddy_core.mascot import MascotMapper
    m = MascotMapper()
    assert m.handle(AgentStatusEvent(status='rate_limited'))['pose'] == 'tired'
    m.handle(AgentStatusEvent(status='thinking'))
    assert m.handle(ToolResultEvent(is_error=True, result={'status': 'rate_limited'}))['pose'] == 'tired'

