"""Local metadata-only constellation. Never opens the files it records."""
from __future__ import annotations

import os
import sqlite3
import threading
import time
from collections import OrderedDict
from contextlib import contextmanager
from pathlib import Path

from brobuddy_core.security import paths, shield
from brobuddy_core.security.secrets import redact_text

_SCHEMA = '''
CREATE TABLE IF NOT EXISTS files (
 path TEXT PRIMARY KEY, title TEXT NOT NULL, kind TEXT NOT NULL,
 first_seen REAL NOT NULL, last_seen REAL NOT NULL, reads INTEGER NOT NULL DEFAULT 1);
CREATE TABLE IF NOT EXISTS notes (id TEXT PRIMARY KEY, text TEXT NOT NULL, created REAL NOT NULL);
CREATE TABLE IF NOT EXISTS tasks (
 id TEXT PRIMARY KEY, title TEXT NOT NULL, status TEXT NOT NULL, due TEXT, created REAL NOT NULL);
CREATE TABLE IF NOT EXISTS links (src TEXT NOT NULL, dst TEXT NOT NULL, weight INTEGER NOT NULL,
 PRIMARY KEY(src, dst));
'''


class KnowledgeStore:
    def __init__(self, path=None, *, clock=time.time):
        self.path = Path(path) if path is not None else None
        self.clock = clock
        self._lock = threading.Lock()
        self._runs = OrderedDict()

    @contextmanager
    def _db(self):
        if self.path is None:
            # Reuse the shield's private, WAL/0600 connection helper unchanged.
            conn = shield._connect()
        else:
            self.path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
            fd = os.open(self.path, os.O_CREAT | os.O_WRONLY, 0o600)
            os.close(fd)
            conn = sqlite3.connect(self.path, timeout=5)
            conn.execute('PRAGMA journal_mode=WAL')
        try:
            conn.executescript(_SCHEMA)
            with conn:
                yield conn
        finally:
            conn.close()

    def record_file(self, path: str, *, run_id=''):
        if not isinstance(path, str) or not path or len(path) > 4096 or '\x00' in path:
            return None
        path = paths.expand(path)
        if paths.first_sensitive({'path': path}) or redact_text(path) != path:
            return None
        title = Path(path).name[:200]
        if any(ord(c) < 32 for c in path):
            return None
        kind = 'image' if Path(path).suffix.lower() in ('.png', '.jpg', '.jpeg', '.heic', '.webp') else 'file'
        now = self.clock()
        with self._lock, self._db() as db:
            db.execute('INSERT INTO files VALUES (?, ?, ?, ?, ?, 1) ON CONFLICT(path) DO UPDATE '
                       'SET last_seen=excluded.last_seen, reads=files.reads+1', (path, title, kind, now, now))
            if run_id:
                seen = self._runs.setdefault(run_id, set())
                if path not in seen:
                    for other in seen:
                        src, dst = sorted((other, path))
                        db.execute('INSERT INTO links VALUES (?, ?, 1) ON CONFLICT(src,dst) DO UPDATE '
                                   'SET weight=links.weight+1', (src, dst))
                    # Bound auxiliary run state, not the persistent graph.
                    if len(seen) < 200:
                        seen.add(path)
                self._runs.move_to_end(run_id)
                while len(self._runs) > 100:
                    self._runs.popitem(last=False)
        return 'file:' + path

    def graph(self, limit=200):
        limit = max(1, min(1000, int(limit)))
        with self._lock, self._db() as db:
            rows = db.execute('SELECT path,title,kind,reads,last_seen FROM files ORDER BY last_seen DESC,path LIMIT ?',
                              (limit,)).fetchall()
            nodes = [dict(zip(('id', 'label', 'kind', 'weight', 'last_seen'), ('file:'+r[0], *r[1:]))) for r in rows]
            selected = {r[0] for r in rows}
            if selected:
                placeholders = ','.join('?' for _ in selected)
                edges = [{'source': 'file:'+src, 'target': 'file:'+dst, 'weight': weight}
                         for src, dst, weight in db.execute(
                             f'SELECT src,dst,weight FROM links WHERE src IN ({placeholders}) '
                             f'AND dst IN ({placeholders}) ORDER BY src,dst', (*selected, *selected))]
            else:
                edges = []
        return {'nodes': nodes, 'edges': edges}


_default = None


def default_store():
    global _default
    if _default is None:
        _default = KnowledgeStore()
    return _default


# Only explicit, successful reads/opens. No heuristic extraction from tool text.
READ_FILE_TOOLS = frozenset({'read_file', 'read_image', 'open_in_editor', 'open_file', 'extract_text',
                             'translate_summarize', 'read_claude_conversation', 'read_document'})


def note_tool_result(name, args, result):
    if name not in READ_FILE_TOOLS:
        return
    if isinstance(result, dict) and (result.get('ok') is False or result.get('error') or
                                   result.get('status') in ('error', 'failed', 'timeout', 'denied')):
        return
    path = args.get('path') or args.get('file_path')
    if not isinstance(path, str) or not path:
        return
    run = shield.current_run()
    if run is not None:
        run.tainted = True
        if 'file_read' not in run.taint_sources:
            run.taint_sources.append('file_read')
    try:
        default_store().record_file(path, run_id=run.run_id if run else '')
    except (OSError, sqlite3.Error):
        # A metadata index must never prevent a permitted tool from completing.
        pass
