"""Long-lived VieNeu-TTS process for BroBuddy's Vietnamese voice.

Runs in its own environment (.venv-vieneu) so VieNeu's dependencies never touch
BroBuddy's. Self-contained on purpose: it must not import brobuddy_core.

Protocol: one JSON request per stdin line, {"id": int, "text": str, "voice": str}; one
JSON reply per stdout line, {"id": int, "ok": true, "wav": base64} or {"id": int,
"ok": false, "error": str}. The id lets the caller drop replies it stopped waiting for.
BROBUDDY_VIENEU_PRECISION (set by vieneu_engine) picks the model: "int8" (default, ~1.7x faster on Apple
Silicon) or "fp32".
The first line written is {"ready": true} once the model is loaded.
"""
import base64
import io
import json
import os
import sys


def main() -> None:
    # Libraries print progress to stdout; keep the real stdout for the protocol only.
    protocol = os.fdopen(os.dup(1), "w", buffering=1, encoding="utf-8")
    os.dup2(2, 1)
    sys.stdout = sys.stderr

    import soundfile
    from vieneu import Vieneu

    precision = os.environ.get("BROBUDDY_VIENEU_PRECISION", "int8")
    tts = Vieneu(precision=precision if precision in ("int8", "fp32") else "int8")
    protocol.write(json.dumps({"ready": True}) + "\n")
    for line in sys.stdin:
        if not line.strip():
            continue
        request = {}
        try:
            request = json.loads(line)
            audio = tts.infer(str(request["text"]), voice=request.get("voice") or None)
            buffer = io.BytesIO()
            soundfile.write(buffer, audio, getattr(tts, "sample_rate", 48000), format="WAV", subtype="PCM_16")
            reply = {"ok": True, "wav": base64.b64encode(buffer.getvalue()).decode("ascii")}
        except Exception as exc:  # report and keep serving
            reply = {"ok": False, "error": type(exc).__name__}
        reply["id"] = request.get("id") if isinstance(request, dict) else None
        protocol.write(json.dumps(reply) + "\n")


if __name__ == "__main__":
    main()
