"""
Automated unit tests for ToolRegistry and OS automation tools.
"""

import tempfile
import unittest
from unittest.mock import Mock, patch
from pathlib import Path
from brobuddy_core.tools import create_default_registry
from brobuddy_core.tools.filesystem import (
    edit_file,
    grep_files,
    list_directory,
    read_file,
    search_files,
    write_file,
)
from brobuddy_core.tools.inhud import (
    _haversine_km,
    _youtube_id,
    _youtube_search_url,
    earth_route,
    preview_website,
    show_chart,
)
from brobuddy_core.tools.shell import execute_shell


class TestTools(unittest.IsolatedAsyncioTestCase):

    def setUp(self) -> None:
        self.temp_dir = tempfile.TemporaryDirectory()
        self.base_path = Path(self.temp_dir.name)

    def tearDown(self) -> None:
        self.temp_dir.cleanup()

    async def test_screenshot_permission_failure_is_not_a_fake_image(self):
        from brobuddy_core.tools.screen_tool import take_screenshot
        pipeline = Mock()
        pipeline.check_permissions.return_value = False
        with patch("brobuddy_core.screen.ScreenVisionPipeline", return_value=pipeline):
            result = await take_screenshot()
        self.assertFalse(result["ok"])
        self.assertNotIn("image_base64", result)
        pipeline.capture_full_screen.assert_not_called()
        pipeline._sct.close.assert_called_once()

    async def test_screenshot_capture_failure_is_explicit(self):
        from brobuddy_core.tools.screen_tool import take_screenshot
        pipeline = Mock()
        pipeline.check_permissions.return_value = True
        pipeline.capture_full_screen.return_value.available = False
        with patch("brobuddy_core.screen.ScreenVisionPipeline", return_value=pipeline):
            result = await take_screenshot()
        self.assertFalse(result["ok"])
        pipeline.encode_for_vision.assert_not_called()

    def test_tool_registry_schemas(self) -> None:
        registry = create_default_registry()
        openai_schemas = registry.get_openai_schemas()
        anthropic_schemas = registry.get_anthropic_schemas()

        self.assertGreater(len(openai_schemas), 10)
        self.assertEqual(len(openai_schemas), len(anthropic_schemas))

        tool_names = [s["function"]["name"] for s in openai_schemas]
        self.assertIn("mouse_click", tool_names)
        self.assertIn("type_text", tool_names)
        self.assertIn("read_file", tool_names)
        self.assertIn("execute_shell", tool_names)
        self.assertIn("show_chart", tool_names)
        self.assertIn("preview_website", tool_names)
        self.assertIn("find_files", tool_names)
        self.assertIn("preview_youtube", tool_names)
        self.assertIn("earth_route", tool_names)
        self.assertIn("launch_omniroute", tool_names)
        self.assertIn("dispatch_subagent", tool_names)
        self.assertIn("list_mcp_tools", tool_names)

    def test_youtube_id_from_url(self) -> None:
        self.assertEqual(_youtube_id("dQw4w9WgXcQ"), "dQw4w9WgXcQ")
        self.assertEqual(_youtube_id("https://www.youtube.com/watch?v=dQw4w9WgXcQ"), "dQw4w9WgXcQ")
        self.assertEqual(_youtube_id("https://youtu.be/dQw4w9WgXcQ"), "dQw4w9WgXcQ")
        self.assertEqual(_youtube_id("https://www.youtube.com/embed/dQw4w9WgXcQ"), "dQw4w9WgXcQ")
        self.assertEqual(_youtube_id("not a video"), "")
        self.assertIn("sp=CAI%3D", _youtube_search_url("latest mr beast video"))
        self.assertIn("sp=EgIQAQ%3D%3D", _youtube_search_url("random youtube video"))

    def test_haversine_nyc_london(self) -> None:
        km = _haversine_km(40.7128, -74.0060, 51.5074, -0.1278)
        self.assertTrue(5400 < km < 5800)

    async def test_earth_route_needs_destination(self) -> None:
        bad = await earth_route(destination="")
        self.assertFalse(bad.get("ok"))

    async def test_show_chart_and_website(self) -> None:
        bad = await show_chart("Votes", ["A"], [1])
        self.assertFalse(bad.get("ok"))
        good = await show_chart("Votes", ["A", "B"], [10, 20], kind="bar")
        self.assertTrue(good["ok"])
        self.assertEqual(good["hud"]["type"], "chart")
        self.assertEqual(len(good["hud"]["values"]), 2)
        site = await preview_website("example.com")
        self.assertTrue(site["ok"])
        self.assertEqual(site["hud"]["type"], "website")
        self.assertTrue(site["hud"]["url"].startswith("https://"))
        blocked = await preview_website("file:///etc/passwd")
        self.assertFalse(blocked.get("ok"))

    async def test_filesystem_tools(self) -> None:
        test_file = self.base_path / "greeting.txt"

        # 1. Write file
        write_res = await write_file(str(test_file), "Hello World\nLine 2\nLine 3")
        self.assertEqual(write_res["status"], "written")
        self.assertTrue(test_file.exists())

        # 2. Read file
        read_res = await read_file(str(test_file), offset=1, limit=10)
        self.assertEqual(read_res["total_lines"], 3)
        self.assertIn("Hello World", read_res["content"])

        # 3. Edit file
        edit_res = await edit_file(str(test_file), "Line 2", "Second Line Updated")
        self.assertEqual(edit_res["status"], "edited")

        read_res2 = await read_file(str(test_file))
        self.assertIn("Second Line Updated", read_res2["content"])

        # 4. List directory
        list_res = await list_directory(str(self.base_path))
        self.assertEqual(len(list_res), 1)
        self.assertEqual(list_res[0]["name"], "greeting.txt")

        # 5. Search files
        search_res = await search_files(str(self.base_path), pattern="*.txt")
        self.assertEqual(len(search_res), 1)

        # 6. Grep files
        grep_res = await grep_files(str(self.base_path), regex=r"Updated")
        self.assertEqual(len(grep_res), 1)
        self.assertIn("Second Line Updated", grep_res[0]["line"])

    async def test_shell_execution(self) -> None:
        res = await execute_shell("echo 'BroBuddy test'", timeout_seconds=5)
        self.assertEqual(res["status"], "completed")
        self.assertEqual(res["exit_code"], 0)
        self.assertIn("BroBuddy test", res["stdout"])


if __name__ == "__main__":
    unittest.main()
