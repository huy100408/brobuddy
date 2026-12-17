"""TCC permission helpers and the actionable errors input/screen tools return."""

from __future__ import annotations

import unittest
from unittest.mock import MagicMock, patch

from brobuddy_core import macos_permissions as mp


class TestDisplayName(unittest.TestCase):
    def test_app_bundle(self) -> None:
        self.assertEqual(mp.display_name("/Applications/BroBuddy.app/Contents/MacOS/BroBuddyApp"), "BroBuddy.app")

    def test_bare_binary(self) -> None:
        self.assertEqual(mp.display_name("/opt/homebrew/Cellar/python/bin/python3.12"), "python3.12")

    def test_homebrew_framework_python(self) -> None:
        # What launchd's venv python3 actually re-execs into; the app shows process_path too.
        path = ("/opt/homebrew/Cellar/python@3.12/3.12.16/Frameworks/Python.framework/Versions/3.12/"
                "Resources/Python.app/Contents/MacOS/Python")
        self.assertEqual(mp.display_name(path), "Python.app")

    def test_status_shape(self) -> None:
        data = mp.status()
        for key in ("platform", "accessibility", "screen_recording", "process", "process_path", "panes"):
            self.assertIn(key, data)


class TestInputPermissionErrors(unittest.IsolatedAsyncioTestCase):
    async def test_type_text_reports_missing_accessibility(self) -> None:
        import brobuddy_core.tools.input as input_mod

        with patch.object(input_mod.sys, "platform", "darwin"), \
             patch("brobuddy_core.macos_permissions.accessibility_trusted", return_value=False), \
             patch("brobuddy_core.macos_permissions.responsible_process_path",
                   return_value="/Applications/BroBuddy.app/Contents/MacOS/BroBuddyApp"):
            result = await input_mod.type_text("hi")
        self.assertFalse(result["ok"])
        self.assertIn("Accessibility permission is off for BroBuddy.app", result["error"])
        self.assertIn("Privacy_Accessibility", result["settings_url"])

    async def test_unknown_status_does_not_block(self) -> None:
        import brobuddy_core.tools.input as input_mod

        with patch("brobuddy_core.macos_permissions.accessibility_trusted", return_value=None):
            self.assertTrue(input_mod.check_accessibility_permissions())


class TestScreenshotPermissionError(unittest.IsolatedAsyncioTestCase):
    async def test_names_process_and_pane(self) -> None:
        from brobuddy_core.tools.screen_tool import take_screenshot

        pipeline = MagicMock()
        pipeline.check_permissions.return_value = False
        pipeline._sct = None
        with patch("brobuddy_core.screen.ScreenVisionPipeline", return_value=pipeline), \
             patch("brobuddy_core.macos_permissions.responsible_process_path",
                   return_value="/usr/local/bin/python3.12"):
            result = await take_screenshot()
        self.assertFalse(result["ok"])
        self.assertIn("Screen Recording permission is off for python3.12", result["error"])
        self.assertIn("Privacy_ScreenCapture", result["settings_url"])


if __name__ == "__main__":
    unittest.main()
