"""End-to-end tests for the plugin, without the real app.

A fake app writes status.json and answers requests the way the Swift app does. The hook and the
MCP server run as subprocesses against a temporary RASAT_HOME.

Run: python3 -m unittest discover -s tests -v
"""
import json
import os
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from pathlib import Path

SCRIPTS = Path(__file__).resolve().parent.parent / "plugin" / "scripts"
# The smallest thing sips and browsers accept is not worth building here: the tests only need
# files with the right names and times.
JPEG = b"\xff\xd8\xff\xd9"


class FakeApp:
    """Heartbeat plus the request protocol of the real app."""

    def __init__(self, home, capture=True, camera_ok=True):
        self.home = Path(home)
        self.capture = capture
        self.camera_ok = camera_ok
        self.shown = []
        for d in ("frames/look", "requests", "archive"):
            (self.home / d).mkdir(parents=True, exist_ok=True)
        self.stop = threading.Event()
        self.thread = threading.Thread(target=self.run, daemon=True)
        self.write_status()
        self.thread.start()

    def write_status(self):
        status = {"pid": os.getpid(), "heartbeat": int(time.time()), "version": "test", "camera": "Test Cam",
                  "camera_ok": self.camera_ok, "resolution": "1920x1080", "dictating": False,
                  "capture": self.capture, "first_delay": 2.0, "interval": 3.0, "attach": 2}
        tmp = self.home / "status.json.tmp"
        tmp.write_text(json.dumps(status))
        tmp.replace(self.home / "status.json")

    def run(self):
        n = 0
        while not self.stop.is_set():
            for ask in (self.home / "requests").glob("*.json"):
                req = json.loads(ask.read_text())
                ask.unlink()
                if req["action"] == "look":
                    n += 1
                    shot = self.home / "frames" / "look" / f"look_{n}.jpg"
                    shot.write_bytes(JPEG)
                    reply = {"ok": True, "file": str(shot), "camera": "Test Cam", "resolution": "1920x1080"}
                elif req["action"] == "show":
                    n += 1
                    self.shown.append(req)
                    shot = self.home / "shown" / f"shown_{n}.jpg"
                    shot.parent.mkdir(exist_ok=True)
                    shot.write_bytes(JPEG)
                    shot.with_suffix(".json").write_text(json.dumps({k: req.get(k) for k in ("photo", "title", "caption", "marks", "points", "warning", "guide", "step", "steps")}))
                    reply = {"ok": True, "file": str(shot)}
                elif req["action"] == "grid":
                    n += 1
                    shot = self.home / "check" / f"grid_{n}.jpg"
                    shot.parent.mkdir(exist_ok=True)
                    shot.write_bytes(JPEG)
                    reply = {"ok": True, "file": str(shot)}
                elif req["action"] == "set":
                    self.capture = req["capture"]
                    self.write_status()
                    reply = {"ok": True, "capture": self.capture}
                else:
                    reply = {"ok": False, "error": "unknown_action"}
                tmp = ask.with_suffix(".tmp")
                tmp.write_text(json.dumps(reply))
                tmp.replace(ask.with_suffix(".done"))
            time.sleep(0.02)

    def photo(self, name, age):
        """A dictation photo taken `age` seconds ago."""
        p = self.home / "frames" / name
        p.write_bytes(JPEG)
        t = time.time() - age
        os.utime(p, (t, t))
        return p

    def close(self):
        self.stop.set()
        self.thread.join()


class Case(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.home = Path(self.tmp.name) / "home"
        self.home.mkdir()
        self.env = dict(os.environ, RASAT_HOME=str(self.home))
        self.transcript = Path(self.tmp.name) / "session.jsonl"
        self.transcript.write_text("")
        self.app = None

    def tearDown(self):
        if self.app:
            self.app.close()
        self.tmp.cleanup()

    def hook(self, event, **fields):
        payload = dict(fields, hook_event_name=event, session_id="s1", transcript_path=str(self.transcript), cwd="/project")
        r = subprocess.run([sys.executable, str(SCRIPTS / "hook.py")], input=json.dumps(payload), text=True,
                           capture_output=True, env=self.env, timeout=20)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(r.stderr, "")
        return json.loads(r.stdout) if r.stdout.strip() else None

    def say(self, role, content):
        with open(self.transcript, "a") as f:
            f.write(json.dumps({"type": role, "message": {"id": f"m{time.time()}", "model": "test-model", "content": content}}) + "\n")

    def records(self):
        return [json.loads(p.read_text()) for p in sorted((self.home / "archive" / "records").glob("*/record.json"))]

    def errors(self):
        log = self.home / "archive" / "errors.log"
        return log.read_text() if log.exists() else ""


class HookTests(Case):
    def test_app_closed_does_nothing(self):
        self.assertIsNone(self.hook("UserPromptSubmit", prompt="hello"))
        self.assertIsNone(self.hook("Stop"))
        self.assertFalse((self.home / "archive").exists())

    def test_photos_attached_and_answer_archived(self):
        self.app = FakeApp(self.home)
        shots = [self.app.photo(f"2026-01-01_10-00-0{i}.jpg", age=30 - i * 10) for i in range(3)]

        out = self.hook("UserPromptSubmit", prompt="is this resistor right?")
        context = out["hookSpecificOutput"]["additionalContext"]
        self.assertIn("3 photos", context)
        self.assertNotIn(str(shots[0]), context)          # attach is 2: only the newest two are listed
        self.assertLess(context.index(str(shots[1])), context.index(str(shots[2])))
        self.assertEqual(out["systemMessage"], "Rasat: 3 photos")

        # Claude opens the oldest photo, takes a look of its own, and answers.
        self.say("user", "is this resistor right?")
        self.say("assistant", [{"type": "tool_use", "name": "Read", "input": {"file_path": str(shots[0])}}])
        (self.home / "frames" / "look" / "mid_turn.jpg").write_bytes(JPEG)
        self.say("assistant", [{"type": "text", "text": "Yes, 10k."}])
        self.assertIsNone(self.hook("Stop", last_assistant_message="Yes, 10k."))

        (rec,) = self.records()
        self.assertEqual(rec["status"], "answered")
        self.assertEqual(rec["answer"], "Yes, 10k.")
        self.assertEqual(rec["model"], "test-model")
        self.assertEqual(rec["tools"], ["Read"])
        captured = [p for p in rec["photos"] if p["source"] == "capture"]
        self.assertEqual([p["attached"] for p in captured], [False, True, True])
        self.assertEqual([p["opened"] for p in captured], [True, False, False])
        self.assertEqual([p["source"] for p in rec["photos"]].count("look"), 1)
        for p in rec["photos"]:
            self.assertTrue((self.home / "archive" / "records" / rec["id"] / p["file"]).exists())

        (line,) = (self.home / "archive" / "dataset.jsonl").read_text().splitlines()
        row = json.loads(line)
        self.assertEqual(len(row["photos"]), 4)
        self.assertEqual(len(row["attached"]), 3)
        self.assertEqual(len(row["looks"]), 1)
        self.assertIn("is this resistor right?", (self.home / "archive" / "index.html").read_text())
        self.assertEqual(self.errors(), "")

    def test_photos_go_with_one_message_only(self):
        self.app = FakeApp(self.home)
        self.app.photo("a.jpg", age=5)
        self.assertIsNotNone(self.hook("UserPromptSubmit", prompt="first"))
        self.assertIsNone(self.hook("UserPromptSubmit", prompt="second"))
        first, second = self.records()
        self.assertEqual(first["status"], "interrupted")   # no Stop came before the next message
        self.assertEqual(len(first["photos"]), 1)
        self.assertEqual(second["photos"], [])

    def test_capture_off_sends_nothing_but_archives(self):
        self.app = FakeApp(self.home, capture=False)
        self.app.photo("a.jpg", age=5)
        self.assertIsNone(self.hook("UserPromptSubmit", prompt="no picture needed"))
        (rec,) = self.records()
        self.assertEqual(rec["photos"], [])

    def test_old_photos_are_ignored(self):
        self.app = FakeApp(self.home)
        self.app.photo("old.jpg", age=3600)
        self.assertIsNone(self.hook("UserPromptSubmit", prompt="later"))

    def test_camera_without_picture_is_reported(self):
        self.app = FakeApp(self.home, camera_ok=False)
        out = self.hook("UserPromptSubmit", prompt="look at this")
        self.assertIn("not delivering a picture", out["hookSpecificOutput"]["additionalContext"])


class McpTests(Case):
    def rpc(self, *calls):
        lines = [json.dumps({"jsonrpc": "2.0", "id": 0, "method": "initialize",
                             "params": {"protocolVersion": "2025-06-18", "capabilities": {}}}),
                 json.dumps({"jsonrpc": "2.0", "method": "notifications/initialized"})]
        for i, (method, params) in enumerate(calls, 1):
            lines.append(json.dumps({"jsonrpc": "2.0", "id": i, "method": method, "params": params}))
        r = subprocess.run([sys.executable, str(SCRIPTS / "mcp_server.py")], input="\n".join(lines) + "\n", text=True,
                           capture_output=True, env=self.env, timeout=30)
        self.assertEqual(r.stderr, "")
        replies = [json.loads(line) for line in r.stdout.splitlines()]
        self.assertEqual([m["id"] for m in replies], list(range(len(calls) + 1)))   # nothing for the notification
        self.assertEqual(replies[0]["result"]["protocolVersion"], "2025-06-18")
        return [m.get("result", m.get("error")) for m in replies[1:]]

    def tool(self, name, **arguments):
        (result,) = self.rpc(("tools/call", {"name": name, "arguments": arguments}))
        return result

    def test_lists_tools(self):
        (result,) = self.rpc(("tools/list", {}))
        self.assertEqual([t["name"] for t in result["tools"]],
                         ["look", "grid", "show", "recent_frames", "status", "set_capture", "open_archive"])

    def test_registers_session_while_running(self):
        home = Path(self.env["RASAT_HOME"])
        server = subprocess.Popen([sys.executable, str(SCRIPTS / "mcp_server.py")], stdin=subprocess.PIPE,
                                  stdout=subprocess.PIPE, text=True, env=self.env)
        try:
            server.stdin.write(json.dumps({"jsonrpc": "2.0", "id": 0, "method": "tools/list"}) + "\n")
            server.stdin.flush()
            server.stdout.readline()   # it has started
            self.assertTrue((home / "clients" / f"{server.pid}.json").exists())
            self.assertTrue((home / ".plugin_seen").exists())
        finally:
            server.stdin.close()
            server.wait(timeout=10)
            server.stdout.close()
        self.assertEqual(list((home / "clients").glob("*.json")), [])

    def test_unknown_method(self):
        (error,) = self.rpc(("resources/list", {}))
        self.assertEqual(error["code"], -32601)

    def test_app_closed(self):
        result = self.tool("look")
        self.assertTrue(result["isError"])
        self.assertIn("not running", result["content"][0]["text"])
        self.assertIn("not running", self.tool("status")["content"][0]["text"])

    def test_look_takes_a_photo(self):
        self.app = FakeApp(self.home)
        result = self.tool("look")
        self.assertNotIn("isError", result)
        self.assertIn(str(self.home / "frames" / "look" / "look_1.jpg"), result["content"][0]["text"])
        self.assertEqual(list((self.home / "requests").iterdir()), [])   # request and reply both cleaned up

    def test_show_sends_marks_to_the_app(self):
        self.app = FakeApp(self.home)
        photo = self.app.photo("2026-01-01_10-00-00.jpg", age=5)
        result = self.tool("show", caption="Move the red wire here.", title="Step 1", marks=[
            {"type": "circle", "x": 0.4, "y": 1.7, "text": "here", "color": "red", "junk": 1},
            {"type": "scribble", "x": 0.1, "y": 0.1}])
        self.assertNotIn("isError", result)
        self.assertIn("with 1 mark on the photo.", result["content"][0]["text"])
        (req,) = self.app.shown
        self.assertEqual(req["photo"], str(photo))                # default: the newest photo
        self.assertEqual(req["marks"], [{"type": "circle", "x": 0.4, "y": 1.0, "text": "here", "color": "red"}])
        self.assertEqual(req["caption"], "Move the red wire here.")

    def test_show_sends_a_step_with_numbered_points(self):
        self.app = FakeApp(self.home)
        self.app.photo("2026-01-01_10-00-00.jpg", age=5)
        result = self.tool("show", title="Set the output voltage", guide="Buck converter setup", step=2, steps=5,
                           warning="Do not touch the current screw.", points=[
                               {"text": "Hold the probes here", "x": 0.3, "y": -2, "x2": 0.5, "junk": 1},
                               {"text": "  "},
                               {"text": "Turn slowly, no place on the photo", "color": "pink"}])
        self.assertNotIn("isError", result)
        self.assertIn('step 2 of 5 of "Buck converter setup", with 1 mark ', result["content"][0]["text"])
        (req,) = self.app.shown
        self.assertEqual(req["points"], [{"text": "Hold the probes here", "x": 0.3, "y": 0.0, "x2": 0.5},
                                         {"text": "Turn slowly, no place on the photo"}])
        self.assertEqual((req["guide"], req["step"], req["steps"]), ("Buck converter setup", 2, 5))
        self.assertEqual(req["warning"], "Do not touch the current screw.")

    def test_show_without_a_guide_is_a_single_card(self):
        self.app = FakeApp(self.home)
        self.app.photo("2026-01-01_10-00-00.jpg", age=5)
        result = self.tool("show", title="Buck converter", step=3, steps=4)
        self.assertIn("as a single card", result["content"][0]["text"])
        (req,) = self.app.shown
        self.assertEqual((req["guide"], req["step"], req["steps"]), ("", 0, 0))

    def test_show_sends_back_a_card_with_too_much_text(self):
        self.app = FakeApp(self.home)
        self.app.photo("2026-01-01_10-00-00.jpg", age=5)
        result = self.tool("show", title="Three boards", points=[{"text": "x" * 91, "x": 0.5, "y": 0.5}, {"text": "fine"}])
        self.assertTrue(result["isError"])
        self.assertIn("point 1 (91 characters, at most 90)", result["content"][0]["text"])
        self.assertEqual(self.app.shown, [])

    def test_grid_returns_the_photo_with_lines(self):
        self.app = FakeApp(self.home)
        photo = self.app.photo("2026-01-01_10-00-00.jpg", age=5)
        result = self.tool("grid")
        self.assertNotIn("isError", result)
        self.assertIn(f"{photo} with a grid", result["content"][0]["text"])

    def test_show_needs_a_photo(self):
        self.app = FakeApp(self.home)
        result = self.tool("show", title="x")
        self.assertTrue(result["isError"])
        self.assertIn("Call look first", result["content"][0]["text"])

    def test_set_capture_and_status(self):
        self.app = FakeApp(self.home)
        off, status = self.rpc(("tools/call", {"name": "set_capture", "arguments": {"enabled": False}}),
                               ("tools/call", {"name": "status", "arguments": {}}))
        self.assertIn("now off", off["content"][0]["text"])
        self.assertIn("Capture while dictating: off", status["content"][0]["text"])
        self.assertIn("Test Cam (1920x1080)", status["content"][0]["text"])

    def test_recent_frames_newest_first(self):
        self.app = FakeApp(self.home)
        self.app.photo("older.jpg", age=60)
        self.app.photo("newer.jpg", age=10)
        text = self.tool("recent_frames", limit=5)["content"][0]["text"]
        self.assertLess(text.index("newer.jpg"), text.index("older.jpg"))


if __name__ == "__main__":
    unittest.main()
