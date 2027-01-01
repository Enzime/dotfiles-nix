"""Runs the plugin with stand-ins for Hermes and for agents whose omp is already open"""

import asyncio
import importlib.abc
import importlib.machinery
import importlib.util
import json
import logging
import os
import sys
import tempfile
import time
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import MagicMock, Mock, patch

HERE = Path(__file__).parent
HOME = Path(tempfile.mkdtemp())
os.environ["HOME"] = str(HOME)
AGENTS = HOME / ".local/state/omp-agents"
OURS, OTHER, APP = "agent:main:matrix:dm:!room:$ours", "agent:main:matrix:dm:!room:$other", "agent:main:local:dm:app"


class Hermes(importlib.abc.MetaPathFinder, importlib.abc.Loader):
    """Stands in for every module that isn't there, which is all of Hermes's"""

    def find_spec(self, name, path, target=None):
        if not name.startswith("_"):
            return importlib.machinery.ModuleSpec(name, self, is_package=True)

    def create_module(self, spec):
        return MagicMock(__spec__=spec, __path__=[])

    def exec_module(self, module):
        pass


logging.disable()
sys.meta_path.append(Hermes())
import gateway.session_detached as detached  # noqa: E402
import hermes_cli.plugin_session as plugin_session  # noqa: E402
import hermes_constants  # noqa: E402

hermes_constants.get_hermes_home.return_value = HOME
detached.detached_session_id.return_value = None
spec = importlib.util.spec_from_file_location("omp_agents", HERE / "__init__.py", submodule_search_locations=[str(HERE)])
plugin = sys.modules["omp_agents"] = importlib.util.module_from_spec(spec)
spec.loader.exec_module(plugin)
plugin.TERN = "false"


class Test(unittest.TestCase):
    def setUp(self):
        self.authority = plugin_session._turn_authority.return_value
        self.authority.persistence.sessions.get_title = Mock(return_value="Fix the bug")

        self.tools, self.hooks, self.handlers, self.reports = {}, [], {}, []
        ctx = MagicMock()
        ctx.register_tool.side_effect = lambda name, handler, **_: self.tools.update({name: handler})
        ctx.register_hook.side_effect = lambda _, hook: self.hooks.append(hook)
        ctx.register_platform_handler.side_effect = lambda name, handler: self.handlers.update({name: handler})
        ctx.spawn_task.side_effect = lambda task: self.tasks.append(task)
        ctx.inject_message.side_effect = lambda text, session_key: self.reports.append((session_key, text)) or True
        plugin.register(ctx)

        self.agent = AGENTS / f"agent-{time.time_ns()}"
        for box in ("inbox", "outbox"):
            (self.agent / box).mkdir(parents=True)
        info = {"thread": OURS, "workspace": "/", "window": "", "block": 0}
        (self.agent / "agent.json").write_text(json.dumps(info))
        self.status(os.getpid())
        self.addCleanup(lambda: [file.unlink() for file in AGENTS.glob("*/agent.json")])

    def status(self, pid):
        (self.agent / "status.json").write_text(json.dumps({"pid": pid, "state": "idle"}))

    def closed(self):
        """As once it has closed itself"""
        (self.agent / "session").write_text("/session.jsonl")
        (self.agent / "status.json").unlink()
        still_open = patch.object(plugin, "still_open", return_value=False)
        still_open.start()
        self.addCleanup(still_open.stop)

    def call(self, tool, chat, **arguments):
        plugin.bound_session_key.return_value = chat
        return json.loads(self.tools[tool]({"name": self.agent.name} | arguments))

    def pass_on(self):
        """Runs what the plugin does while Matrix is connected, and returns what it posts there"""
        posted, self.tasks = [], []

        async def send(room, text, metadata):
            posted.append((metadata["thread_id"], text))
            return SimpleNamespace(success=True)

        async def run():
            matrix = MagicMock(is_connected=True, max_message_length=1, truncate_message=lambda text, *_, **__: [text])
            matrix.send = send
            self.handlers["matrix"](None, matrix)
            await asyncio.wait([asyncio.ensure_future(task) for task in self.tasks], timeout=0.3)

        sleep = asyncio.sleep
        with patch("asyncio.sleep", lambda _: sleep(0.01)):
            asyncio.run(run())
        return posted

    def thread(self):
        return json.loads((self.agent / "agent.json").read_text())["thread"]

    def messages(self, box):
        return [file.read_text() for file in sorted((self.agent / box).iterdir())]

    def test_an_agents_own_thread_can_message_it(self):
        self.assertEqual(self.call("omp_send", OURS, message="hi"), {"sent": self.agent.name})
        self.assertEqual((self.messages("inbox"), self.pass_on()), (["hi"], []))

    @unittest.expectedFailure
    def test_an_agent_refuses_messages_from_other_threads(self):
        error = self.call("omp_send", OTHER, message="hi")["error"]
        self.assertIn('titled "Fix the bug", https://matrix.to/#/%21room/%24ours', error)
        self.assertEqual((self.messages("inbox"), self.thread()), ([], OURS))

    @unittest.expectedFailure
    def test_an_old_session_of_a_thread_counts_as_the_thread(self):
        self.authority.runner._session_key_for_source.return_value = OURS
        with patch.object(plugin, "detached_session_id", return_value="old"):
            self.assertEqual(self.call("omp_send", "agent:main:detached:old", message="hi"), {"sent": self.agent.name})

    @unittest.expectedFailure
    def test_tools_refuse_to_run_without_a_session(self):
        # As in a scheduled job, and in `/bg` in the apps
        for chat in ("", "bg_1a2b3c"):
            for tool, arguments in {"omp_send": {"message": "hi"}, "omp_move": {}}.items():
                self.assertIn("isn't running in a thread", self.call(tool, chat, **arguments)["error"])
        self.assertEqual((self.messages("inbox"), self.thread()), ([], OURS))

    @unittest.expectedFailure
    def test_titles_stay_on_one_line_in_quotes(self):
        self.authority.persistence.sessions.get_title.return_value = 'a", b\nc'
        self.assertIn('titled "a\\", b\\nc", https', self.call("omp_send", OTHER, message="hi")["error"])

    @unittest.expectedFailure
    def test_an_agent_moves_only_if_its_old_thread_can_be_named(self):
        self.authority.persistence.sessions.get_title.side_effect = RuntimeError("database is locked")
        self.assertIn("locked", self.call("omp_move", OTHER)["error"])
        self.assertEqual(self.thread(), OURS)

    @unittest.expectedFailure
    def test_moving_an_agent(self):
        self.call("omp_move", OTHER)
        self.assertEqual(self.thread(), OTHER)
        self.assertEqual(self.call("omp_send", OTHER, message="hi"), {"sent": self.agent.name})

    @unittest.expectedFailure
    def test_a_refused_message_doesnt_open_a_closed_agent(self):
        self.closed()
        with patch.object(plugin, "run") as run:
            self.assertIn("Nothing was sent", self.call("omp_send", OTHER, message="hi")["error"])
            self.pass_on()
        run.assert_not_called()

    @unittest.expectedFailure
    def test_an_agent_can_be_moved_while_its_tab_opens(self):
        self.closed()
        (self.agent / "inbox/1").write_text("hi")

        def run(*command):
            if "new" in command:
                self.call("omp_move", OTHER)
                self.status(os.getpid())
            return json.dumps({"clients": [], "sessions": [], "block": 1})

        with patch.object(plugin, "run", run):
            self.pass_on()
        self.assertEqual((self.thread(), plugin.find(self.agent.name)[1]["block"]), (OTHER, 1))

    @unittest.expectedFailure
    def test_messages_written_at_the_same_moment_are_both_kept(self):
        write_text = Path.write_text

        def meanwhile(file, text):
            write_text(file, text)
            if text == "one":
                plugin.post(self.agent, "inbox", "two")

        with patch.object(plugin.time, "time_ns", return_value=1), patch.object(Path, "write_text", meanwhile):
            plugin.post(self.agent, "inbox", "one")
        self.assertCountEqual(self.messages("inbox"), ["one", "two"])

    @unittest.expectedFailure
    def test_messages_typed_in_an_agents_tab_are_posted_in_its_thread(self):
        (HOME / "omp-threads").mkdir(exist_ok=True)
        (HOME / "omp-threads/index.json").write_text(json.dumps({"$other": {"agent": self.agent.name}}))
        self.addCleanup((HOME / "omp-threads/index.json").unlink)
        (self.agent / "outbox/1.typed").write_text("hi")
        self.assertEqual(self.pass_on(), [("$ours", "**You, in Tern:** hi")])

    @unittest.expectedFailure
    def test_messages_from_elsewhere_are_posted_in_the_agents_thread(self):
        name = self.agent.name
        for chat, how in ((APP, {}), (OTHER, {"from_another_thread": True})):
            with self.subTest(chat):
                self.assertIn("https://matrix.to/#/%21room/%24ours", str(self.call("omp_send", chat, message="hi", **how)))
                self.assertEqual((self.messages("inbox").pop(), self.thread()), ("hi", OURS))
                self.assertEqual(self.pass_on(), [("$ours", f"**Hermes, to {name}, from another chat:** hi")])
                # Hermes only gets it with its next turn there
                self.assertEqual(self.reports, [])
                plugin.bound_session_key.return_value = OTHER
                self.assertIsNone(self.hooks[0]())
                plugin.bound_session_key.return_value = OURS
                self.assertIn(f"Sent to {name} by you in another chat:\n> hi", self.hooks[0]()["context"])

    @unittest.expectedFailure
    def test_nothing_is_sent_if_the_agents_thread_cant_be_named(self):
        self.authority.persistence.sessions.get_title.side_effect = RuntimeError("database is locked")
        self.assertIn("locked", self.call("omp_send", APP, message="hi")["error"])
        self.assertEqual((self.messages("inbox"), self.messages("outbox")), ([], []))

    @unittest.expectedFailure
    def test_a_message_is_posted_even_if_its_agent_cant_be_opened(self):
        self.closed()
        with patch.object(plugin, "run", side_effect=RuntimeError("no window")):
            self.assertIn("no window. The message is kept", self.call("omp_send", APP, message="hi")["error"])
            self.assertEqual(self.pass_on(), [("$ours", f"**Hermes, to {self.agent.name}, from another chat:** hi")])
        self.assertEqual(self.messages("inbox"), ["hi"])

    @unittest.expectedFailure
    def test_what_an_agent_held_back_is_passed_on_if_omp_stops(self):
        for kind in ("", ".reply"):
            with self.subTest(kind), patch.object(plugin, "GRACE", -1):
                self.reports.clear()
                (self.agent / f"held{kind}").write_text("half")
                self.status(99999999)
                posted = self.pass_on()
                # What it told me in its tab doesn't wake Hermes
                self.assertEqual(posted, [("$ours", f"**{self.agent.name}:** half")] if kind else [])
                self.assertEqual([thread for thread, text in self.reports if "> half" in text], [] if kind else [OURS])
