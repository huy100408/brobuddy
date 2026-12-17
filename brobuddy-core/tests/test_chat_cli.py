import unittest
from unittest.mock import AsyncMock, MagicMock

from brobuddy_core.__main__ import _chat_loop


class TestChatLoop(unittest.IsolatedAsyncioTestCase):
    async def test_stable_conversation_id_and_eof(self):
        daemon = MagicMock()
        daemon.agent.execute_task = AsyncMock(return_value="ok")
        lines = iter(["hi", "", "again"])

        def read(_):
            try:
                return next(lines)
            except StopIteration:
                raise EOFError

        await _chat_loop(daemon, read_line=read)
        calls = daemon.agent.execute_task.await_args_list
        self.assertEqual([c.args[0] for c in calls], ["hi", "again"])
        ids = {c.kwargs["conversation_id"] for c in calls}
        self.assertEqual(len(ids), 1)
        self.assertTrue(ids.pop())

    async def test_ctrl_c_and_exit(self):
        daemon = MagicMock()
        daemon.agent.execute_task = AsyncMock()

        def read(_):
            raise KeyboardInterrupt

        await _chat_loop(daemon, read_line=read)
        await _chat_loop(daemon, read_line=lambda _: "quit")
        daemon.agent.execute_task.assert_not_awaited()
