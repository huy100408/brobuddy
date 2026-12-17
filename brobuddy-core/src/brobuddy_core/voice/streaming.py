"""Speak a model reply sentence by sentence while the model is still writing it."""
from __future__ import annotations

import asyncio
import re
from typing import Awaitable, Callable, List, Optional

from brobuddy_core.voice.speech import GoogleSpeechSynthesizer

# A sentence ends at terminal punctuation followed by whitespace, or at a line break.
# "3.5" never ends one (no whitespace after the dot), and neither does a "1." / "12." list
# marker at the start of a line; "The battery is at 82." still does.
_BOUNDARY = re.compile(r"(?m)(?<!^\d)(?<!^\s\d)(?<!^\d\d)(?<!^\s\d\d)[.!?…。！？]+[\"'”’)\]]*(?=\s)|\n+")


class SentenceSegmenter:
    """Cuts streamed text into speakable sentences as soon as each one is complete."""

    MIN_CHARS = 12   # shorter pieces ("Sure.") ride along with the next sentence
    MAX_CHARS = 280  # same cap as GoogleSpeechSynthesizer.split_sentences

    def __init__(self) -> None:
        self._buffer = ""

    @staticmethod
    def _clean(text: str) -> str:
        return GoogleSpeechSynthesizer.strip_speech_markup(text).strip()

    def feed(self, delta: str) -> List[str]:
        self._buffer += delta
        out: List[str] = []
        start = 0
        for match in _BOUNDARY.finditer(self._buffer):
            piece = self._clean(self._buffer[start:match.end()])
            if len(piece) < self.MIN_CHARS:
                continue
            out.append(piece)
            start = match.end()
        self._buffer = self._buffer[start:]
        while len(self._buffer) > self.MAX_CHARS:
            cut = self._buffer.rfind(" ", 0, self.MAX_CHARS)
            cut = cut if cut > 0 else self.MAX_CHARS
            piece = self._clean(self._buffer[:cut])
            if piece:
                out.append(piece)
            self._buffer = self._buffer[cut:]
        return out

    def flush(self) -> List[str]:
        rest, self._buffer = self._clean(self._buffer), ""
        return [rest] if rest else []


class SpeechStream:
    """Ordered sentence-by-sentence speech for one streamed model reply.

    feed() takes text deltas; each finished sentence is synthesized and published in
    order by one worker, so sentence N+1 renders while clients play sentence N. The
    first sentence is held until a second one completes, HOLD_SECONDS pass with no tool
    call starting, or the reply ends with no tool call. A one-line preamble directly
    followed by a tool call is therefore not spoken, matching the non-streaming path
    where only tool narration is spoken on tool turns, while a short final answer
    (whose last sentence never "completes" mid-stream) still starts speaking early.
    """

    HOLD_SECONDS = 0.4

    def __init__(self, synthesize: Callable[[str], Awaitable[bytes]],
                 publish: Callable[[str, bytes], Awaitable[None]],
                 muted: Callable[[], bool]) -> None:
        self._synthesize = synthesize
        self._publish = publish
        self._muted = muted
        self._segmenter = SentenceSegmenter()
        self._queue: asyncio.Queue = asyncio.Queue()
        self._held: List[str] = []
        self._released = 0
        self._stopped = False
        self._worker: Optional[asyncio.Task] = None
        self._hold_timer: Optional[asyncio.TimerHandle] = None
        self.received = False  # any reply text arrived through the stream
        self.spoken: List[str] = []

    @property
    def active(self) -> bool:
        """Reply text is being spoken or is on its way to being spoken."""
        if self._worker is not None and not self._worker.done():
            return True
        return self.received and not self._stopped

    def feed(self, delta: str) -> None:
        if self._stopped or not delta:
            return
        if delta.strip():
            self.received = True
        for sentence in self._segmenter.feed(delta):
            if self._released == 0 and not self._held:
                self._held.append(sentence)
                self._hold_timer = asyncio.get_running_loop().call_later(self.HOLD_SECONDS, self._hold_expired)
                continue
            self._release_held()
            self._release(sentence)

    def tool_started(self) -> None:
        """The reply is a tool call: speak nothing more from it."""
        self._stopped = True
        self._drop_held()

    def _hold_expired(self) -> None:
        self._hold_timer = None
        if not self._stopped:
            self._release_held()

    def _drop_held(self) -> None:
        self._held.clear()
        if self._hold_timer is not None:
            self._hold_timer.cancel()
            self._hold_timer = None

    async def finish(self, speak_rest: bool) -> None:
        """End of the reply. speak_rest=True speaks what is left (a final answer)."""
        if speak_rest and not self._stopped:
            self._release_held()
            for sentence in self._segmenter.flush():
                self._release(sentence)
        self._stopped = True
        self._drop_held()
        if self._worker is not None:
            self._queue.put_nowait(None)
            await asyncio.gather(self._worker, return_exceptions=True)

    def cancel(self) -> None:
        """Stop now: drop queued sentences and any synthesis in flight."""
        self._stopped = True
        self._drop_held()
        if self._worker is not None and not self._worker.done():
            self._worker.cancel()

    def _release_held(self) -> None:
        if self._hold_timer is not None:
            self._hold_timer.cancel()
            self._hold_timer = None
        while self._held:
            self._release(self._held.pop(0))

    def _release(self, sentence: str) -> None:
        self._released += 1
        if self._worker is None:
            self._worker = asyncio.create_task(self._run())
        self._queue.put_nowait(sentence)

    async def _run(self) -> None:
        while True:
            sentence = await self._queue.get()
            if sentence is None:
                return
            if self._muted():
                continue
            audio = await self._synthesize(sentence)
            if self._muted():
                continue
            await self._publish(sentence, audio)
            self.spoken.append(sentence)
