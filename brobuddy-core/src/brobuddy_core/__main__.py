"""
CLI Entrypoint for BroBuddy Core.
"""

from __future__ import annotations

import argparse
import asyncio
import os
import signal
import sys
import uuid
from brobuddy_core.config import load_config
from brobuddy_core.daemon import BroBuddyDaemon
from brobuddy_core.screen import ScreenVisionPipeline
from brobuddy_core.tools.input import check_accessibility_permissions
from brobuddy_core.voice.speech import GoogleSpeechSynthesizer
from brobuddy_core.branding import migrate_legacy_data


async def _chat_loop(daemon: BroBuddyDaemon, read_line=input, conversation_id: str = "") -> None:
    """Interactive chat REPL. Ends on EOF, Ctrl-C, or exit/quit."""
    conversation_id = conversation_id or f"cli-{uuid.uuid4().hex[:8]}"
    print("BroBuddy chat. Type 'exit' or press Ctrl-D to quit.")
    while True:
        try:
            line = await asyncio.to_thread(read_line, "you> ")
        except (EOFError, KeyboardInterrupt):
            print()
            return
        line = line.strip()
        if not line:
            continue
        if line.lower() in ("exit", "quit"):
            return
        try:
            reply = await daemon.agent.execute_task(line, conversation_id=conversation_id)
        except KeyboardInterrupt:
            print()
            return
        except Exception as exc:  # keep the session alive on a failed turn
            print(f"error: {exc}")
            continue
        print(f"brobuddy> {reply}")


def main() -> None:
    parser = argparse.ArgumentParser(
        prog="brobuddy-core",
        description="BroBuddy Core: macOS Autonomous Agent & HITL Security Gatekeeper",
    )
    subparsers = parser.add_subparsers(dest="command", help="Available subcommands")

    # Command: run
    run_parser = subparsers.add_parser("run", help="Run the BroBuddy Core background daemon")
    run_parser.add_argument("--config", "-c", type=str, help="Path to config.toml")

    # Command: exec
    exec_parser = subparsers.add_parser("exec", help="Execute a single task directly via agent")
    exec_parser.add_argument("task", type=str, help="Task description or command for BroBuddy")
    exec_parser.add_argument("--config", "-c", type=str, help="Path to config.toml")

    # Command: chat
    chat_parser = subparsers.add_parser("chat", help="Interactive chat with BroBuddy")
    chat_parser.add_argument("--config", "-c", type=str, help="Path to config.toml")
    chat_parser.add_argument("--conversation-id", type=str, default="", help="Stable conversation id")

    # Command: verify-permissions
    subparsers.add_parser("verify-permissions", help="Check macOS TCC Screen Recording & Accessibility permissions")

    # Command: test-voice
    voice_parser = subparsers.add_parser("test-voice", help="Test free Google TTS speech output on macOS")
    voice_parser.add_argument("--text", "-t", type=str, default="BroBuddy voice synthesis online and operational.")

    # Command: status
    subparsers.add_parser("status", help="Display core system status and configuration")

    # Local memory management
    memory_parser = subparsers.add_parser("memory", help="List or delete BroBuddy's long-term memories")
    memory_parser.add_argument("action", choices=["list", "forget", "clear"])
    memory_parser.add_argument("target", nargs="?", default="", help="Memory id (or words) for forget")

    args = parser.parse_args()
    # First run after the rename: copy the pre-rename data folders once (see branding.py).
    migrate_legacy_data()

    if not args.command or args.command == "run":
        config = load_config(getattr(args, "config", None))
        daemon = BroBuddyDaemon(config=config)

        loop = asyncio.new_event_loop()
        asyncio.set_event_loop(loop)

        def _handle_signal(*_: object) -> None:
            daemon.stop()
            loop.stop()

        for sig in (signal.SIGINT, signal.SIGTERM):
            try:
                loop.add_signal_handler(sig, _handle_signal)
            except NotImplementedError:
                signal.signal(sig, lambda *_: _handle_signal())

        try:
            loop.run_until_complete(daemon.start())
        except (KeyboardInterrupt, SystemExit):
            pass
        finally:
            daemon.stop()

    elif args.command == "exec":
        config = load_config(getattr(args, "config", None))
        daemon = BroBuddyDaemon(config=config)

        async def _run_task() -> None:
            print(f"BroBuddy executing: '{args.task}'")
            res = await daemon.agent.execute_task(args.task)
            print(f"BroBuddy response: {res}")

        asyncio.run(_run_task())

    elif args.command == "chat":
        daemon = BroBuddyDaemon(config=load_config(getattr(args, "config", None)))
        try:
            asyncio.run(_chat_loop(daemon, conversation_id=args.conversation_id))
        except KeyboardInterrupt:
            print()

    elif args.command == "verify-permissions":
        print("Checking macOS TCC Permissions...")
        screen = ScreenVisionPipeline()
        screen_ok = screen.check_permissions()
        ax_ok = check_accessibility_permissions()

        print(f"  [Screen Recording]: {'✅ GRANTED' if screen_ok else '❌ MISSING (Required for vision)'}")
        print(f"  [Accessibility]:    {'✅ GRANTED' if ax_ok else '❌ MISSING (Required for mouse/keyboard)'}")

        if not (screen_ok and ax_ok):
            print("\nTo grant permissions, open macOS System Settings -> Privacy & Security:")
            if not screen_ok:
                print("  • Add Terminal/Python to 'Screen Recording'")
            if not ax_ok:
                print("  • Add Terminal/Python to 'Accessibility'")
        else:
            print("\nAll required macOS automation permissions are active!")

    elif args.command == "test-voice":
        print(f"Synthesizing Google TTS: '{args.text}'...")
        speech = GoogleSpeechSynthesizer()

        async def _speak() -> None:
            audio_bytes = await speech.speak(args.text)
            print(f"Played audio ({len(audio_bytes)} bytes MP3).")
            # Wait briefly for audio playback to finish
            await asyncio.sleep(2.0)

        asyncio.run(_speak())

    elif args.command == "status":
        config = load_config()
        print("BroBuddy Core Status & Configuration:")
        print(f"  Provider URL:    {config.bridge.base_url}")
        print(f"  Provider model:  {config.bridge.model}")
        print(f"  Provider format: {config.bridge.format}")
        print(f"  Audit Log:     {config.resolved_audit_path()}")
        print(f"  Strict Mode:   {config.security.strict_mode}")
        print(f"  Wake Words:    {', '.join(config.voice.wake_words)}")

    elif args.command == "memory":
        from brobuddy_core.memory import MemoryAmbiguous, MemoryStore
        store = MemoryStore()
        if args.action == "list":
            for fact in store.list():
                print(f"{fact['id']}  [{fact['category']}]  {fact['text']}")
        elif args.action == "forget":
            try:
                gone = store.forget(args.target)
            except MemoryAmbiguous as exc:
                print("Several memories match; nothing deleted. Use an id:")
                for fact in exc.candidates:
                    print(f"  {fact['id']}  {fact['text']}")
            else:
                print(f"Forgot {len(gone)} memory." if gone else "No matching memory.")
        else:
            print(f"Cleared {store.clear()} memories.")


if __name__ == "__main__":
    main()
