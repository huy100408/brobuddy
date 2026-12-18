"""
CLI entry point for BroBuddy Communication Server.
"""

from __future__ import annotations

import argparse
import logging
import sys
from pathlib import Path
import uvicorn

from brobuddy_server.app import create_app
from brobuddy_server.config import ConfigError, ServerConfig, check_explicit_token, effective_bind_host
from brobuddy_server.settings import ProviderSettings
from brobuddy_core.branding import data_dir, legacy_data_dir, migrate_legacy_data

# Account sign-in was removed. Older versions saved cloud session tokens here; nothing reads them now.
RETIRED_SESSION_FILES = ("sessions.json", "oauth_pending.json", "accounts.db")


def remove_retired_session_files(home: Path | None = None) -> None:
    for folder in (data_dir(home), legacy_data_dir(home)):
        for name in RETIRED_SESSION_FILES:
            try:
                (folder / name).unlink(missing_ok=True)
            except OSError:
                pass


def main() -> None:
    parser = argparse.ArgumentParser(
        prog="brobuddy-server",
        description="BroBuddy Real-Time Communication Server (FastAPI + WebSockets)",
    )
    subparsers = parser.add_subparsers(dest="subcommand", help="Subcommand to execute")

    # 1. serve command
    serve_parser = subparsers.add_parser("serve", help="Start the BroBuddy Communication Server")
    serve_parser.add_argument("--host", type=str, default=None, help="Host to bind (default 127.0.0.1; all interfaces only when remote access is on)")
    serve_parser.add_argument("--port", type=int, default=None, help="Port to bind (default: 20129)")
    serve_parser.add_argument("--token", type=str, default=None, help="Pre-shared authentication token")
    serve_parser.add_argument("--fps", type=int, default=None, help="Target screen streaming FPS (10-30)")
    serve_parser.add_argument("--scale", type=float, default=None, help="Screen scale down factor (0.1-1.0)")
    serve_parser.add_argument("--quality", type=int, default=None, help="JPEG compression quality (10-100)")
    serve_parser.add_argument("--config", type=str, default=None, help="Path to server_config.toml")
    serve_parser.add_argument("--log-level", type=str, default="info", help="Log level (debug, info, warning)")

    # 2. token command
    token_parser = subparsers.add_parser("token", help="Check authentication token configuration")
    token_parser.add_argument("--config", type=str, default=None, help="Path to server_config.toml")

    args = parser.parse_args()
    # First run after the rename: copy the pre-rename data folders once (see branding.py).
    migrate_legacy_data()
    remove_retired_session_files()

    # Default to "serve" if no subcommand specified
    subcommand = args.subcommand or "serve"

    try:
        cfg = ServerConfig.load(getattr(args, "config", None))
        if getattr(args, "token", None):
            check_explicit_token(args.token)
            cfg.server.auth_token = args.token.strip()
    except ConfigError as exc:
        sys.stderr.write(f"BroBuddy server: {exc}\n")
        sys.exit(2)

    if subcommand == "token":
        print("BroBuddy server authentication is configured. Use the desktop app to pair a device.")
        sys.exit(0)

    elif subcommand == "serve":
        if getattr(args, "host", None):
            cfg.server.host = args.host
        if getattr(args, "port", None):
            cfg.server.port = args.port
        remote = ProviderSettings.stored_remote_access()
        requested = cfg.server.host
        cfg.server.host = effective_bind_host(requested, remote)
        if cfg.server.host != requested:
            print(f" Remote access is off: binding {cfg.server.host} instead of {requested}.")
        if getattr(args, "fps", None):
            cfg.screen.fps = args.fps
        if getattr(args, "scale", None):
            cfg.screen.scale = args.scale
        if getattr(args, "quality", None):
            cfg.screen.quality = args.quality

        # Setup logging
        log_level_name = getattr(args, "log_level", "info").upper()
        logging.basicConfig(
            level=getattr(logging, log_level_name, logging.INFO),
            format="%(asctime)s [%(levelname)s] %(name)s: %(message)s",
        )

        app = create_app(config=cfg)

        print("\n" + "=" * 65)
        print("         BROBUDDY REAL-TIME COMMUNICATION SERVER         ")
        print("=" * 65)
        print(f" Binding Address:      http://{cfg.server.host}:{cfg.server.port}")
        print(f" Screen Stream WS:     ws://{cfg.server.host}:{cfg.server.port}/ws/screen")
        print(f" Agent Channel WS:     ws://{cfg.server.host}:{cfg.server.port}/ws/agent")
        print(f" Target Frame Rate:    {cfg.screen.fps} FPS (Scale: {cfg.screen.scale}, Quality: {cfg.screen.quality}%)")
        print(f" Remote Access:        {'on (paired devices only)' if remote else 'off (this computer only)'}")
        print(" Server Token:         [configured; see ~/.brobuddy/server_token]")
        print("=" * 65 + "\n")

        from brobuddy_core import macos_symbols
        macos_symbols.warm()  # before any worker thread touches PyObjC (lazy lookups race)

        uvicorn.run(
            app,
            host=cfg.server.host,
            port=cfg.server.port,
            log_level=getattr(args, "log_level", "info").lower(),
            access_log=False,
        )


if __name__ == "__main__":
    main()
