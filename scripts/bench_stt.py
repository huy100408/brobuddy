#!/usr/bin/env python3
"""Benchmark local Whisper models on BroBuddy-style commands (EN + VI).

Renders fixed phrases with macOS `say` to 16 kHz WAV (+ a noisy copy), transcribes them
with whisper.cpp through pywhispercpp (the server's engine) and prints WER/CER and the
real-time factor per model and decoding variant. Nothing is downloaded or sent anywhere.

    python scripts/bench_stt.py --models DIR_OR_FILES... [--variants] [--out DIR]
"""
from __future__ import annotations

import argparse
import json
import re
import subprocess
import sys
import time
import unicodedata
import wave
from pathlib import Path

import numpy as np

EN = [
    "Open Safari and search cats",
    "Remind me to drink water in 20 minutes",
    "Hey BroBuddy, what time is it",
    "Open Finder and show my Downloads folder",
    "Open TextEdit and write a note",
    "What is 25 times 4",
    "Open Calculator",
    "Play lofi music on YouTube",
    "Send a message to Mom on Messenger",
    "Open Zalo",
    "Go to github.com",
    "Set a timer for 5 minutes",
    "Take a screenshot of my screen",
    "Open Notes and make a shopping list",
    "Turn the volume down",
    "What's the weather like tomorrow",
    "Close all the windows",
    "Search Google for the best pizza near me",
    "Open System Settings",
    "Translate hello into Vietnamese",
    "Read my last email",
    "Make the screen brighter",
    "Show me how to draw a cat",
    "Open apple.com in Safari",
    "Remind me at 7 30 tomorrow morning",
]
VI = [
    "Nhắc tôi uống nước sau 20 phút",
    "Mở Safari và tìm mèo",
    "BroBuddy ơi, mấy giờ rồi",
    "Mở Finder",
    "Mở máy tính",
    "Mở YouTube và phát nhạc",
    "Gửi tin nhắn cho mẹ trên Zalo",
    "Đặt hẹn giờ 5 phút",
    "Chụp màn hình",
    "Mở ghi chú",
    "Tăng âm lượng lên",
    "Ngày mai thời tiết thế nào",
    "Đóng tất cả cửa sổ",
    "Tìm quán phở gần đây",
    "Mở cài đặt hệ thống",
    "Dịch câu này sang tiếng Anh",
    "Đọc email mới nhất của tôi",
    "Làm màn hình sáng hơn",
    "Chỉ tôi cách vẽ con mèo",
    "Hai mươi lăm nhân bốn bằng bao nhiêu",
    "Mở Messenger",
    "Tắt máy tính lúc mười giờ tối",
    "Hôm nay là thứ mấy",
    "Bật nhạc thư giãn",
    "Nhắc tôi làm bài tập lúc bảy giờ",
]
VOICES = {"en": ["Samantha", "Daniel", "Karen"], "vi": ["Linh"]}
PROMPTS = {
    "en": "BroBuddy, Safari, Finder, TextEdit, Calculator, Notes, YouTube, Zalo, Messenger.",
    "vi": "BroBuddy, Safari, Finder, YouTube, Zalo, Messenger. Mở, nhắc tôi, ghi chú, máy tính.",
}
_NUM_EN = {"twenty": "20", "five": "5", "four": "4", "seven": "7", "thirty": "30", "twenty-five": "25"}


def norm(text: str, lang: str) -> list[str]:
    """Lowercase, NFC, strip punctuation; spoken numbers and digits compare equal."""
    t = unicodedata.normalize("NFC", text).lower()
    t = t.replace("bro buddy", "brobuddy").replace("7:30", "7 30")
    t = re.sub(r"(?<=\w)\.(?=com\b)", " dot ", t)
    t = re.sub(r"[^\w\s]", " ", t)
    words = t.split()
    return [_NUM_EN.get(w, w) if lang == "en" else w for w in words]


def edit_distance(a: list, b: list) -> int:
    row = list(range(len(b) + 1))
    for i, x in enumerate(a, 1):
        prev, row[0] = row[0], i
        for j, y in enumerate(b, 1):
            prev, row[j] = row[j], min(row[j] + 1, row[j - 1] + 1, prev + (x != y))
    return row[-1]


def render(out: Path) -> list[dict]:
    """say -> 16 kHz mono WAV, plus a noisy copy (white noise at ~20 dB SNR + 0.4 s silence pads)."""
    out.mkdir(parents=True, exist_ok=True)
    rng = np.random.default_rng(7)
    items = []
    for lang, phrases in (("en", EN), ("vi", VI)):
        for i, text in enumerate(phrases):
            voice = VOICES[lang][i % len(VOICES[lang])]
            wav = out / f"{lang}{i:02d}.wav"
            if not wav.exists():
                aiff = out / "tmp.aiff"
                subprocess.run(["say", "-v", voice, "-o", str(aiff), text], check=True)
                subprocess.run(["afconvert", "-f", "WAVE", "-d", "LEI16@16000", "-c", "1", str(aiff), str(wav)], check=True)
            noisy = out / f"{lang}{i:02d}-noisy.wav"
            if not noisy.exists():
                clean = load(wav)
                pad = np.zeros(6400, np.float32)
                x = np.concatenate([pad, clean * 0.5, pad])  # quieter speaker, silence around
                noise = rng.normal(0, 1, len(x)).astype(np.float32)
                noise *= np.sqrt(np.mean(clean**2) * 0.25 / 100)  # ~20 dB SNR
                save(noisy, x + noise)
            items.append({"lang": lang, "text": text, "voice": voice, "clean": wav, "noisy": noisy})
    return items


def load(path: Path) -> np.ndarray:
    with wave.open(str(path)) as wf:
        return np.frombuffer(wf.readframes(wf.getnframes()), np.int16).astype(np.float32) / 32768


def save(path: Path, x: np.ndarray) -> None:
    with wave.open(str(path), "wb") as wf:
        wf.setnchannels(1), wf.setsampwidth(2), wf.setframerate(16000)
        wf.writeframes((np.clip(x, -1, 1) * 32767).astype(np.int16).tobytes())


def preprocess(x: np.ndarray, trim: bool, gain: bool) -> np.ndarray:
    """Mirror of the app's prep: trim silence (20 ms frames under 0.1x peak RMS) and normalise peak."""
    if trim and len(x) > 640:
        frames = x[: len(x) // 320 * 320].reshape(-1, 320)
        rms = np.sqrt((frames**2).mean(axis=1))
        loud = np.nonzero(rms > max(0.003, rms.max() * 0.1))[0]
        if len(loud):
            a, b = max(0, loud[0] - 10) * 320, min(len(frames), loud[-1] + 11) * 320
            x = x[a:b]
    if gain:
        peak = np.abs(x).max()
        if 0.003 < peak < 0.7:
            x = x * min(0.7 / peak, 10.0)
    return x.astype(np.float32)


VARIANTS = {
    "greedy": {},
    "beam5": {"beam": 5},
    "prompt": {"prompt": True},
    "beam5+prompt": {"beam": 5, "prompt": True},
    "no-fallback": {"no_fallback": True},
    "trim+gain": {"trim": True, "gain": True},
    "beam5+prompt+trim+gain": {"beam": 5, "prompt": True, "trim": True, "gain": True},
    "prompt+actx": {"prompt": True, "actx": True},
}


def run_model(model_path: Path, items: list[dict], variants: list[str], langs: set[str]) -> list[dict]:
    from pywhispercpp.model import Model

    rows = []
    for name in variants:
        v = VARIANTS[name]
        kw = {"params_sampling_strategy": 1, "beam_search": {"beam_size": v["beam"], "patience": -1.0}} if v.get("beam") else {}
        model = Model(str(model_path), print_progress=False, print_realtime=False, no_context=True, **kw)
        for cond in ("clean", "noisy"):
            for lang in sorted(langs):
                err = n = cerr = cn = 0
                audio_s = wall = 0.0
                misses = []
                for it in (i for i in items if i["lang"] == lang):
                    x = preprocess(load(it[cond]), v.get("trim", False), v.get("gain", False))
                    params = {"language": lang, "initial_prompt": PROMPTS[lang] if v.get("prompt") else ""}
                    if v.get("actx"):  # encode only the clip (+2.5 s), not a padded 30 s window
                        params["audio_ctx"] = min(1500, len(x) // 320 + 128)
                    if v.get("no_fallback"):
                        params["temperature_inc"] = 0.0
                    t0 = time.perf_counter()
                    hyp = " ".join(s.text.strip() for s in model.transcribe(x, **params)).strip()
                    wall += time.perf_counter() - t0
                    audio_s += len(x) / 16000
                    ref_w, hyp_w = norm(it["text"], lang), norm(hyp, lang)
                    e = edit_distance(ref_w, hyp_w)
                    err, n = err + e, n + len(ref_w)
                    cerr += edit_distance(list(" ".join(ref_w)), list(" ".join(hyp_w)))
                    cn += len(" ".join(ref_w))
                    if e:
                        misses.append([it["text"], hyp])
                rows.append({"model": model_path.name, "variant": name, "cond": cond, "lang": lang,
                             "wer": err / n, "cer": cerr / cn, "rtf": wall / audio_s, "misses": misses})
                r = rows[-1]
                print(f"{r['model']:42} {name:24} {cond:5} {lang} WER {r['wer']:.3f} CER {r['cer']:.3f} RTF {r['rtf']:.3f}", flush=True)
        del model
    return rows


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--models", nargs="+", required=True, type=Path)
    ap.add_argument("--variants", nargs="*", default=["greedy"], choices=list(VARIANTS))
    ap.add_argument("--langs", default="en,vi")
    ap.add_argument("--out", type=Path, default=Path.home() / ".hermes/cache/scratch/stt")
    args = ap.parse_args()
    items = render(args.out / "audio")
    rows = []
    for m in args.models:
        rows += run_model(m, items, args.variants, set(args.langs.split(",")))
    stamp = time.strftime("%Y%m%d-%H%M%S")
    (args.out / f"bench-{stamp}.json").write_text(json.dumps(rows, ensure_ascii=False, indent=1))
    return 0


if __name__ == "__main__":
    sys.exit(main())
