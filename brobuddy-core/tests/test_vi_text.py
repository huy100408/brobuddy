"""Vietnamese spoken-text normalization: numbers, years, dates, times and units."""
import json
import unittest
from pathlib import Path

from brobuddy_core.voice.vi_text import normalize_vietnamese_speech

CASES = json.loads((Path(__file__).parent / "fixtures" / "vi_speech_cases.json").read_text(encoding="utf-8"))


class VietnameseSpeechTextTests(unittest.TestCase):
    def test_shared_cases(self):
        for raw, spoken in CASES:
            with self.subTest(raw=raw):
                self.assertEqual(normalize_vietnamese_speech(raw), spoken)

    def test_plain_vietnamese_is_untouched(self):
        text = "Chào anh Huy, hôm nay trời đẹp."
        self.assertEqual(normalize_vietnamese_speech(text), text)

    def test_no_digits_remain_in_a_typical_reply(self):
        reply = "Hôm nay 6/12/2026, Hà Nội 22°C, độ ẩm 75%. Giá vàng 85.500.000đ, tăng 1,2%."
        spoken = normalize_vietnamese_speech(reply)
        self.assertFalse(any(ch.isdigit() for ch in spoken), spoken)


if __name__ == "__main__":
    unittest.main()
