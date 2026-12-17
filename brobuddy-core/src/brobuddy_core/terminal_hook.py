"""Opt-in shell reporter: fixed loopback peer, redacted payload, no logging or redirects."""
from __future__ import annotations

import argparse
import http.client
import json
import os
import stat
import sys
from pathlib import Path

from brobuddy_core.ambient import sanitize_command
from brobuddy_core.security.secrets import redact_text


def report(exit_code, command, cwd, *, token_path=None, port=20129):
    if type(exit_code) is not int or not 1 <= exit_code <= 255 or not 1 <= port <= 65535:
        return False
    if not isinstance(command, str) or len(command) > 65536 or not isinstance(cwd, str):
        return False
    connection = None
    try:
        path = Path(token_path) if token_path else Path.home()/'.brobuddy'/'server_token'
        # Reject symlinks, world/group-readable tokens and other users' files.
        fd = os.open(path, os.O_RDONLY | getattr(os, 'O_NOFOLLOW', 0))
        with os.fdopen(fd, 'r') as handle:
            info = os.fstat(handle.fileno())
            if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o077:
                return False
            token = handle.read(4097).strip()
        if not token or len(token) > 4096 or any(ord(c) < 33 or ord(c) > 126 for c in token):
            return False
        payload = json.dumps({'exit_code': exit_code, 'command': sanitize_command(command),
                              'cwd': redact_text(cwd)[:512]}, ensure_ascii=True).encode()
        if len(payload) > 4096:
            return False
        connection = http.client.HTTPConnection('127.0.0.1', port, timeout=1)
        connection.request('POST', '/api/ambient/terminal', body=payload,
                           headers={'Authorization': 'Bearer '+token, 'Content-Type': 'application/json'})
        response = connection.getresponse()
        response.read(4096)
        return response.status == 200
    except (OSError, ValueError, http.client.HTTPException):
        return False
    finally:
        if connection is not None:
            connection.close()


def main():
    parser = argparse.ArgumentParser(description='Report an opted-in failed shell command (command on stdin)')
    parser.add_argument('--exit-code', required=True, type=int)
    parser.add_argument('--cwd', required=True)
    parser.add_argument('--port', type=int, default=20129)
    args = parser.parse_args()
    report(args.exit_code, sys.stdin.read(65537), args.cwd, port=args.port)
    # Notification failure must never interfere with the user's prompt/status.
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
