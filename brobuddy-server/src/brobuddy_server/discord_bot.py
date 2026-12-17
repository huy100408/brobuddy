"""Discord voice + text bot. Token lives in Keychain; IDs in ~/.brobuddy/discord.json."""
from __future__ import annotations

import asyncio
import base64
import concurrent.futures
import json
import logging
import os
import re
import select
import subprocess
import tempfile
import threading
import time
from pathlib import Path
from typing import Any, Optional
from brobuddy_core.branding import data_dir, env

logger = logging.getLogger("brobuddy.server.discord_bot")

CONFIG_PATH = (data_dir() / "discord.json").resolve()
KEYCHAIN_SERVICE = "com.jarvis.discord"
KEYCHAIN_ACCOUNT = "bot-token"
DEFAULTS = {
    "guild_id": 1341262571201757215,
    "text_channel_id": 1568678113011966143,
    "voice_channel_id": 1341262571201757220,
}


def _owner_ids(value: Any) -> list[int]:
    """Discord user ids allowed to command the bot (snowflakes, as numbers or strings)."""
    if not isinstance(value, list):
        return []
    ids: list[int] = []
    for item in value:
        if isinstance(item, bool):
            continue
        try:
            uid = int(str(item).strip())
        except ValueError:
            continue
        if uid > 0 and uid not in ids:
            ids.append(uid)
    return ids


def load_config() -> dict:
    """discord.json: guild/channel ids plus owner_user_ids, the only people the bot obeys."""
    data = dict(DEFAULTS)
    data["owner_user_ids"] = []
    try:
        if CONFIG_PATH.exists():
            saved = json.loads(CONFIG_PATH.read_text("utf-8"))
            if isinstance(saved, dict):
                data.update({k: int(saved[k]) for k in DEFAULTS if k in saved})
                data["owner_user_ids"] = _owner_ids(saved.get("owner_user_ids"))
    except Exception as e:
        logger.warning(f"discord.json unreadable: {e}")
    return data


_config_lock = threading.Lock()
MAX_OWNERS = 20
_SNOWFLAKE = re.compile(r"[0-9]{17,20}")


def parse_owner_ids(value: Any) -> list[str]:
    """Validate an API list of Discord user ids: 17-20 digit snowflakes, deduped, at most 20."""
    if not isinstance(value, list):
        raise ValueError("owner_user_ids must be a list of Discord user id strings.")
    if len(value) > MAX_OWNERS:
        raise ValueError(f"At most {MAX_OWNERS} owner ids are allowed.")
    ids: list[str] = []
    for item in value:
        text = item.strip() if isinstance(item, str) else ""
        if not _SNOWFLAKE.fullmatch(text) or not 0 < int(text) < 2 ** 64:
            raise ValueError("Each owner id must be a Discord user id (17 to 20 digits).")
        text = str(int(text))
        if text not in ids:
            ids.append(text)
    return ids


def save_config(data: dict) -> None:
    """Atomically write discord.json (0600), keeping any keys already in the file that ``data`` omits."""
    with _config_lock:
        path = Path(CONFIG_PATH)
        merged: dict = {}
        try:
            saved = json.loads(path.read_text("utf-8")) if path.exists() else {}
            if isinstance(saved, dict):
                merged.update(saved)
        except Exception as e:
            logger.warning(f"discord.json unreadable: {e}")
        merged.update(data)
        path.parent.mkdir(parents=True, exist_ok=True)
        fd, tmp = tempfile.mkstemp(dir=path.parent, prefix=".discord-", suffix=".tmp")  # created 0600
        try:
            with os.fdopen(fd, "w", encoding="utf-8") as f:
                f.write(json.dumps(merged, indent=2) + "\n")
                f.flush()
                os.fsync(f.fileno())
            os.chmod(tmp, 0o600)
            os.replace(tmp, path)
        except BaseException:
            try:
                os.unlink(tmp)
            except OSError:
                pass
            raise


def load_token() -> str:
    try:
        from keyring.backends.macOS import Keyring
        return (Keyring().get_password(KEYCHAIN_SERVICE, KEYCHAIN_ACCOUNT) or "").strip()
    except Exception as e:
        logger.warning(f"Discord token Keychain read failed: {e}")
        return ""


def store_token(token: str) -> bool:
    token = (token or "").strip()
    if not token:
        return False
    from keyring.backends.macOS import Keyring
    k = Keyring()
    k.set_password(KEYCHAIN_SERVICE, KEYCHAIN_ACCOUNT, token)
    return k.get_password(KEYCHAIN_SERVICE, KEYCHAIN_ACCOUNT) == token


STT_POOL = concurrent.futures.ThreadPoolExecutor(max_workers=1, thread_name_prefix="brobuddy-stt")
# The installed Mac app doubles as the offline Whisper transcriber (--stt-daemon).
HUD_STT_BIN = Path(env("HUD_STT_BIN") or "/Applications/BroBuddy.app/Contents/MacOS/BroBuddyApp")


def pcm48_stereo_to_mono(pcm: bytes) -> bytes:
    if not pcm:
        return b""
    try:
        import audioop
        return audioop.tomono(pcm, 2, 0.5, 0.5)
    except ImportError:
        pass
    # Pure-Python fallback (audioop removed in Python 3.13+):
    # average left/right 16-bit little-endian samples.
    import struct
    n = (len(pcm) // 4) * 4
    out = bytearray(n // 2)
    for i in range(0, n, 4):
        left, right = struct.unpack_from("<hh", pcm, i)
        struct.pack_into("<h", out, i // 2, (left + right) // 2)
    return bytes(out)


def _clean_transcript(text: str) -> str:
    t = " ".join((text or "").strip().split())
    if not t or not any(ch.isalnum() for ch in t):
        return ""
    return t


class _AppleSTT:
    """One warm BroBuddyApp --stt-daemon process. Same Speech engine as the HUD."""

    def __init__(self) -> None:
        self._proc: Optional[subprocess.Popen[str]] = None
        self._lock = threading.Lock()

    def close(self) -> None:
        proc = self._proc
        self._proc = None
        if proc is None:
            return
        try:
            proc.stdin.close()  # type: ignore[union-attr]
        except Exception:
            pass
        try:
            proc.kill()
        except Exception:
            pass

    def _readline(self, timeout: float) -> str:
        proc = self._proc
        if proc is None or proc.stdout is None:
            return ""
        ready, _, _ = select.select([proc.stdout], [], [], timeout)
        if not ready:
            return ""
        return (proc.stdout.readline() or "").strip()

    def start(self) -> bool:
        self.close()
        if not HUD_STT_BIN.is_file():
            logger.warning("Discord STT HUD binary missing")
            return False
        self._proc = subprocess.Popen(
            [str(HUD_STT_BIN), "--stt-daemon"],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            text=True,
            bufsize=1,
        )
        line = self._readline(8)
        if line != "READY":
            logger.warning(f"Discord STT daemon not ready: {line!r}")
            self.close()
            return False
        logger.info("Discord STT daemon ready (HUD Apple Speech)")
        return True

    def _write(self, line: str) -> bool:
        with self._lock:
            proc = self._proc
            if proc is None or proc.poll() is not None or proc.stdin is None:
                return False
            try:
                proc.stdin.write(line)
                proc.stdin.flush()
                return True
            except Exception as e:
                logger.info(f"STT daemon write failed: {e}")
                return False

    def begin(self) -> bool:
        return self._write("START\n")

    def feed(self, pcm: bytes) -> None:
        if not pcm:
            return
        self._write("PCM " + base64.b64encode(pcm).decode("ascii") + "\n")

    def finish(self) -> str:
        if not self._write("END\n"):
            return ""
        line = self._readline(2.0)
        if line.startswith("FINAL "):
            return _clean_transcript(line[6:])
        logger.info(f"STT live {line!r}")
        return ""


_APPLE_STT = _AppleSTT()


def prewarm_stt() -> None:
    _APPLE_STT.start()


def _patch_packet_router() -> None:
    """A single OpusError used to kill the whole listen loop. Swallow per-packet."""
    try:
        from discord.ext.voice_recv.router import PacketRouter
    except Exception:
        return
    if getattr(PacketRouter, "_brobuddy_patched", False):
        return

    def _do_run(self) -> None:  # type: ignore[no-untyped-def]
        while not self._end_thread.is_set():
            self.waiter.wait()
            with self._lock:
                for decoder in list(self.waiter.items):
                    try:
                        data = decoder.pop_data()
                    except Exception:
                        continue
                    if data is None:
                        continue
                    try:
                        self.sink.write(data.source, data)
                    except Exception:
                        continue

    PacketRouter._do_run = _do_run  # type: ignore[method-assign]
    PacketRouter._brobuddy_patched = True  # type: ignore[attr-defined]


class _UserBuf:
    def __init__(self) -> None:
        self.last_loud = time.monotonic()
        self.speaking = False


class DiscordVoiceBot:
    """Slash /call joins the one allowed voice channel; text in the one allowed channel runs the agent."""

    def __init__(self, server_state: Any) -> None:
        self.state = server_state
        self.cfg = load_config()
        save_config(self.cfg)
        self._task: Optional[asyncio.Task] = None
        self._bot: Any = None
        self._busy = False
        self._bufs: dict[int, _UserBuf] = {}
        self._loop: Optional[asyncio.AbstractEventLoop] = None
        self._reason_q: asyncio.Queue[str] = asyncio.Queue()
        self._reason_task: Optional[asyncio.Task] = None
        self._told_no: set[int] = set()
        if not self.cfg["owner_user_ids"]:
            logger.info("Discord bot: no owner_user_ids in discord.json; it will not take commands.")
        bus = getattr(server_state, "event_bus", None)
        if bus is not None:
            bus.subscribe("agent_thought", self._on_agent_thought)
            bus.subscribe("tool_call", self._on_tool_call)
            bus.subscribe("tool_result", self._on_tool_result)
            bus.subscribe("agent_status", self._on_agent_status)

    def is_owner(self, user_id: Any) -> bool:
        """Only the configured owners may run tasks; nobody when none are configured."""
        try:
            return int(user_id) in self.cfg["owner_user_ids"]
        except (TypeError, ValueError):
            return False

    def set_owner_ids(self, ids: list[int]) -> None:
        """Take a new owner list effective immediately (no restart)."""
        self.cfg["owner_user_ids"] = [int(i) for i in ids]
        self._told_no.clear()

    async def _deny(self, channel: Any, user_id: int) -> None:
        # One polite reply per person, so a chatty channel is not flooded.
        if channel is None or user_id in self._told_no:
            return
        self._told_no.add(user_id)
        await channel.send("Sorry, I only take requests from this computer's owner.")

    async def on_text_message(self, message: Any) -> None:
        """A message in the guild: only owners in the configured channel reach the agent."""
        if message.author.bot:
            return
        if message.guild is None or message.guild.id != int(self.cfg["guild_id"]):
            return
        if message.channel.id != int(self.cfg["text_channel_id"]):
            return
        text = (message.content or "").strip()
        if not text:
            return
        if not self.is_owner(message.author.id):
            await self._deny(message.channel, int(message.author.id))
            return
        await self._handle_utterance(text, message.channel, source="text")

    async def start(self) -> None:
        if (env("DISCORD") or "1").strip().lower() in ("0", "false", "off", "no"):
            logger.info("Discord bot disabled (BROBUDDY_DISCORD=0)")
            return
        token = load_token()
        if not token:
            logger.info("Discord bot token missing; skipping.")
            return
        if self._task and not self._task.done():
            return
        _patch_packet_router()
        self._loop = asyncio.get_running_loop()
        self._loop.run_in_executor(STT_POOL, prewarm_stt)
        self._reason_task = asyncio.create_task(self._drain_reason(), name="discord-reason")
        self._task = asyncio.create_task(self._run(token), name="discord-bot")

    async def stop(self) -> None:
        bot = self._bot
        if bot is not None:
            try:
                await bot.close()
            except Exception:
                pass
        for t in (self._reason_task, self._task):
            if t:
                t.cancel()
                try:
                    await t
                except asyncio.CancelledError:
                    pass
        self._reason_task = None
        self._task = None
        self._bot = None
        _APPLE_STT.close()

    def _post_reason(self, line: str) -> None:
        line = (line or "").strip()
        if not line or self._loop is None:
            return
        try:
            self._reason_q.put_nowait(line[:350])
        except asyncio.QueueFull:
            pass

    async def _on_agent_thought(self, event: Any) -> None:
        thought = str(getattr(event, "thought", "") or "").strip()
        if thought:
            self._post_reason(f"**Thinking:** {thought}")

    async def _on_tool_call(self, event: Any) -> None:
        name = getattr(event, "tool_name", "tool")
        args = getattr(event, "args", {}) or {}
        brief = ", ".join(f"{k}={v}" for k, v in list(args.items())[:4])
        self._post_reason(f"**Tool:** `{name}` {brief}"[:350])

    async def _on_tool_result(self, event: Any) -> None:
        name = getattr(event, "tool_name", "tool")
        err = bool(getattr(event, "is_error", False))
        self._post_reason(f"**{'ERR' if err else 'OK'}:** `{name}`")

    async def _on_agent_status(self, event: Any) -> None:
        status = str(getattr(event, "status", "") or "")
        if status in ("thinking", "acting", "perceiving"):
            detail = str(getattr(event, "detail", "") or "")
            if detail:
                self._post_reason(f"*{status}:* {detail}")

    async def _drain_reason(self) -> None:
        last = 0.0
        try:
            while True:
                line = await self._reason_q.get()
                wait = 0.7 - (time.monotonic() - last)
                if wait > 0:
                    await asyncio.sleep(wait)
                ch = self._text_channel()
                if ch is not None:
                    try:
                        await ch.send(line[:1900])
                    except Exception as e:
                        logger.debug(f"reason post failed: {e}")
                last = time.monotonic()
        except asyncio.CancelledError:
            return

    async def _run(self, token: str) -> None:
        import discord
        from discord.ext import commands, voice_recv

        intents = discord.Intents.default()
        intents.guilds = True
        intents.voice_states = True
        bot = commands.Bot(command_prefix="!", intents=intents)
        self._bot = bot
        guild_id = int(self.cfg["guild_id"])
        voice_id = int(self.cfg["voice_channel_id"])

        @bot.event
        async def on_ready() -> None:
            logger.info(f"Discord bot online as {bot.user} (guild {guild_id})")
            try:
                bot.tree.copy_global_to(guild=discord.Object(id=guild_id))
                await bot.tree.sync(guild=discord.Object(id=guild_id))
            except Exception as e:
                logger.warning(f"Slash sync failed: {e}")

        @bot.tree.command(name="call", description="BroBuddy joins the voice channel")
        async def call_cmd(interaction: discord.Interaction) -> None:
            if interaction.guild_id != guild_id:
                await interaction.response.send_message("Wrong server.", ephemeral=True)
                return
            if not self.is_owner(getattr(interaction.user, "id", None)):
                await interaction.response.send_message(
                    "Sorry, only this computer's owner can call BroBuddy.", ephemeral=True)
                return
            guild = interaction.guild
            if guild is None:
                await interaction.response.send_message("No guild.", ephemeral=True)
                return
            channel = guild.get_channel(voice_id)
            if channel is None or not isinstance(channel, discord.VoiceChannel):
                await interaction.response.send_message("Voice channel missing.", ephemeral=True)
                return
            vc = guild.voice_client
            if vc and vc.is_connected() and getattr(vc.channel, "id", None) == voice_id:
                if not getattr(vc, "is_listening", lambda: False)():
                    self._start_listen(vc)
                await interaction.response.send_message("Already on the line. Speak.")
                return
            if vc and vc.is_connected():
                await vc.disconnect()
            recv = await channel.connect(cls=voice_recv.VoiceRecvClient)
            self._start_listen(recv)
            await interaction.response.send_message("BroBuddy on the line. Speak — I'll transcribe you here.")

        @bot.event
        async def on_message(message: discord.Message) -> None:
            await self.on_text_message(message)

        try:
            await bot.start(token)
        except asyncio.CancelledError:
            raise
        except Exception as e:
            logger.error(f"Discord bot crashed: {e}", exc_info=True)

    def _start_listen(self, vc: Any) -> None:
        from discord.ext import voice_recv
        try:
            if getattr(vc, "is_listening", lambda: False)():
                vc.stop_listening()
        except Exception:
            pass
        try:
            vc.listen(voice_recv.BasicSink(self._on_voice))
            logger.info("Discord voice listen started")
        except Exception as e:
            logger.error(f"Discord listen failed: {e}", exc_info=True)

    def _guess_speaker(self) -> Any:
        bot = self._bot
        if bot is None:
            return None
        guild = bot.get_guild(int(self.cfg["guild_id"]))
        if guild is None or guild.voice_client is None:
            return None
        ch = getattr(guild.voice_client, "channel", None)
        if ch is None:
            return None
        me = getattr(guild, "me", None)
        humans = [m for m in getattr(ch, "members", []) or []
                  if not getattr(m, "bot", False) and (me is None or m.id != me.id)]
        # Only a lone listener can be attributed safely; otherwise the speaker is unknown.
        return humans[0] if len(humans) == 1 else None

    def _on_voice(self, user: Any, data: Any) -> None:
        pcm = getattr(data, "pcm", b"") or b""
        if not pcm or self._loop is None:
            return
        if user is None or getattr(user, "bot", False):
            user = self._guess_speaker()
        if user is None:
            uid = 0
        else:
            uid = int(getattr(user, "id", 0) or 0)
        if not self.is_owner(uid):
            return  # audio from anyone but the owner never reaches transcription
        ssrc = getattr(getattr(data, "packet", None), "ssrc", None)
        if ssrc and uid:
            vc = getattr(getattr(self._bot, "get_guild", lambda *_: None)(int(self.cfg["guild_id"])), "voice_client", None)
            if vc is not None and hasattr(vc, "_add_ssrc"):
                try:
                    vc._add_ssrc(uid, int(ssrc))
                except Exception:
                    pass
        self._loop.call_soon_threadsafe(self._ingest, uid, pcm)

    def _ingest(self, uid: int, pcm: bytes) -> None:
        buf = self._bufs.setdefault(uid, _UserBuf())
        try:
            import audioop
            rms = audioop.rms(pcm, 2)
        except ImportError:
            import struct
            n = (len(pcm) // 2) * 2
            total = 0
            count = 0
            for i in range(0, n, 2):
                (s,) = struct.unpack_from("<h", pcm, i)
                total += s * s
                count += 1
            rms = int((total / count) ** 0.5) if count else 0
        now = time.monotonic()
        mono = pcm48_stereo_to_mono(pcm)
        if rms > 180:
            if not buf.speaking:
                if not _APPLE_STT.begin():
                    return
                buf.speaking = True
            buf.last_loud = now
            _APPLE_STT.feed(mono)
        elif buf.speaking:
            _APPLE_STT.feed(mono)
            if now - buf.last_loud >= 0.35:
                buf.speaking = False
                asyncio.create_task(self._from_voice_live())

    async def _from_voice_live(self) -> None:
        text = await asyncio.get_running_loop().run_in_executor(STT_POOL, _APPLE_STT.finish)
        logger.info(f"STT live text={text[:80]!r}")
        if not text or self._busy:
            return
        await self._handle_utterance(text, self._text_channel(), source="voice")

    async def send_text(self, text: str) -> bool:
        """Post to the configured text channel; False when the bot is not connected."""
        ch = self._text_channel()
        if ch is None:
            return False
        try:
            await ch.send(text[:1900])
            return True
        except Exception as e:
            logger.debug(f"alert post failed: {e}")
            return False

    def _text_channel(self) -> Any:
        bot = self._bot
        if bot is None:
            return None
        return bot.get_channel(int(self.cfg["text_channel_id"]))

    async def _handle_utterance(self, text: str, channel: Any, source: str) -> None:
        if self._busy:
            if channel is not None:
                await channel.send("Still working on the last order, sir.")
            return
        agent = getattr(self.state, "agent", None)
        if agent is None:
            if channel is not None:
                await channel.send("Agent core is offline.")
            return
        self._busy = True
        try:
            if channel is not None:
                await channel.send(f"**You:** {text}")
            result = await agent.execute_task(text)
            reply = (result or "").strip() or "Done."
            if channel is not None:
                await channel.send(f"**BroBuddy:** {reply[:1800]}")
            await self._speak_in_voice(reply)
        except Exception as e:
            logger.error(f"Discord utterance failed: {e}", exc_info=True)
            if channel is not None:
                await channel.send(f"Failed: {e}")
        finally:
            self._busy = False

    async def _speak_in_voice(self, text: str) -> None:
        bot = self._bot
        if bot is None:
            return
        guild = bot.get_guild(int(self.cfg["guild_id"]))
        vc = getattr(guild, "voice_client", None) if guild else None
        if vc is None or not vc.is_connected():
            return
        speech = getattr(self.state, "speech", None)
        wav = b""
        if speech is not None:
            try:
                wav = await speech.synthesize_to_bytes(text)
            except Exception:
                wav = b""
        if not wav:
            return
        import discord
        tmp = tempfile.NamedTemporaryFile(suffix=".wav", delete=False)
        tmp.write(wav)
        tmp.close()
        try:
            if vc.is_playing():
                vc.stop()
            vc.play(discord.FFmpegPCMAudio(tmp.name))
            while vc.is_playing():
                await asyncio.sleep(0.2)
        except Exception as e:
            logger.warning(f"Discord TTS play failed: {e}")
        finally:
            Path(tmp.name).unlink(missing_ok=True)
