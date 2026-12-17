import json
import pytest
from pathlib import Path


def test_terminal_hook_sends_only_redacted_command_and_header_token(tmp_path, monkeypatch):
    from brobuddy_core import terminal_hook
    token = tmp_path/'server_token'
    token.write_text('local-master-test-token')
    token.chmod(0o600)
    requests = []
    class Connection:
        def __init__(self, host, port, timeout):
            assert host == '127.0.0.1'
            self.port = port
        def request(self, method, path, body, headers):
            requests.append((method, path, json.loads(body), headers))
        def getresponse(self):
            return type('Response', (), {'status':200, 'read': lambda self, *args: b'{}'})()
        def close(self):
            pass
    monkeypatch.setattr(terminal_hook.http.client, 'HTTPConnection', Connection)
    assert terminal_hook.report(1, 'TOKEN=super-secret echo failure', '/project', token_path=token)
    method, path, body, headers = requests[0]
    assert path == '/api/ambient/terminal' and method == 'POST'
    assert headers['Authorization'] == 'Bearer local-master-test-token'
    assert 'super-secret' not in str(body)
    assert len(body['command']) <= 200
    assert not terminal_hook.report(0, 'true', '/', token_path=token)
    token.chmod(0o644)
    assert not terminal_hook.report(1, 'false', '/', token_path=token)


def test_hook_missing_token_and_bad_code_are_silent(tmp_path):
    from brobuddy_core.terminal_hook import report
    assert not report(1, 'false', '/', token_path=tmp_path/'missing')
    assert not report(-1, 'false', '/', token_path=tmp_path/'missing')


@pytest.mark.parametrize('shell,snippet', [('/bin/zsh','ambient-hooks.zsh'),('/bin/bash','ambient-hooks.bash')])
def test_shipped_shell_snippets_preserve_exit_status_and_send_stdin(tmp_path, shell, snippet):
    import os
    import subprocess
    import sys
    import time
    import shlex
    root = Path(__file__).resolve().parents[2]
    capture = tmp_path/'reported.txt'
    reporter = tmp_path/'reporter'
    reporter.write_text('#!'+sys.executable+'\nimport sys\nfrom pathlib import Path\nPath('+repr(str(capture))+').write_text(sys.stdin.read())\n')
    reporter.chmod(0o700)
    source = f'export BROBUDDY_PYTHON={shlex.quote(str(reporter))}; source {shlex.quote(str(root/"scripts"/snippet))}; '
    if shell.endswith('zsh'):
        args = [shell, '-f', '-i', '-c', source+"_brobuddy_preexec 'false sample'; false; _brobuddy_precmd; result=$?; print STATUS=$result"]
    else:
        args = [shell, '--noprofile', '--norc', '-i', '-c', source+"history -s 'false sample'; _brobuddy_last_histcmd=-1; false; _brobuddy_precmd; result=$?; wait; printf 'STATUS=%s\\n' \"$result\""]
    result = subprocess.run(args, text=True, capture_output=True, timeout=5, cwd=tmp_path,
                            env={**os.environ, 'HOME':str(tmp_path)})
    assert 'STATUS=1' in result.stdout
    for _ in range(30):
        if capture.exists():
            break
        time.sleep(.05)
    assert capture.read_text().strip() == 'false sample'

