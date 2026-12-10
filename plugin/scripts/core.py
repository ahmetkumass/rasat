"""Shared by the hook and the MCP server: where the files are and how to talk to the app.

The Rasat app and this plugin meet in one folder,
~/Library/Application Support/Rasat (RASAT_HOME overrides it):

  status.json     the app's heartbeat and settings, rewritten every second
  events.jsonl    the app's log: dictation start/stop, each photo, setting changes
  frames/         photos taken while dictating or with Take Photo
  frames/look/    photos Claude asked for with the look tool
  requests/       <id>.json from the plugin, <id>.done from the app
  archive/        the question archive, written by the hook

Python 3.9, standard library only.
"""
import json
import os
import time
import traceback
import uuid
from datetime import datetime
from pathlib import Path

HOME = Path(os.environ.get("RASAT_HOME") or Path.home() / "Library" / "Application Support" / "Rasat")
STATUS = HOME / "status.json"
EVENTS = HOME / "events.jsonl"
FRAMES = HOME / "frames"
LOOKS = FRAMES / "look"
SHOWN = HOME / "shown"          # pictures Claude showed the user: <time>.jpg and its <time>.json
REQUESTS = HOME / "requests"
ARCHIVE = HOME / "archive"
RECORDS = ARCHIVE / "records"
OPEN = ARCHIVE / ".open"        # one file per session: the record waiting for its answer
CLIENTS = HOME / "clients"      # one <pid>.json per running MCP server: an open Claude Code session
SEEN = HOME / ".plugin_seen"    # exists once the plugin has run: the app's "installed" sign
MARK = HOME / ".last_prompt"    # its modification time is when the previous message was sent

NOT_RUNNING = ("The Rasat app is not running. Ask the user to open Rasat "
               "(it needs a camera pointed at the workbench).")


class AppError(Exception):
    """The app is closed, did not answer, or could not do what was asked."""


def local_iso(t):
    return datetime.fromtimestamp(t).astimezone().isoformat(timespec="seconds")


def log_error():
    ARCHIVE.mkdir(parents=True, exist_ok=True)
    with open(ARCHIVE / "errors.log", "a") as f:
        f.write(f"--- {local_iso(time.time())}\n{traceback.format_exc()}\n")


def write_json(path, obj):
    tmp = path.with_name(path.name + ".tmp")
    tmp.write_text(json.dumps(obj, ensure_ascii=False, indent=2) + "\n")
    tmp.replace(path)


def read_status():
    try:
        st = json.loads(STATUS.read_text())
        return st if isinstance(st, dict) else {}
    except (OSError, ValueError):
        return {}


def app_running(st):
    """The app's process exists and it wrote its heartbeat in the last 5 seconds."""
    try:
        os.kill(int(st["pid"]), 0)
        return time.time() - int(st["heartbeat"]) <= 5
    except (KeyError, ValueError, TypeError, OSError):
        return False


def settings(st):
    def num(key, default):
        try:
            return float(st[key])
        except (KeyError, ValueError, TypeError):
            return default
    return {"capture": bool(st.get("capture", True)), "first_delay": num("first_delay", 2.0),
            "interval": num("interval", 3.0), "attach": max(1, int(num("attach", 3)))}


def request(action, timeout=5.0, **fields):
    """Ask the app to do something and wait for its answer. Raises AppError."""
    if not app_running(read_status()):
        raise AppError(NOT_RUNNING)
    REQUESTS.mkdir(parents=True, exist_ok=True)
    rid = uuid.uuid4().hex
    ask, done = REQUESTS / f"{rid}.json", REQUESTS / f"{rid}.done"
    tmp = REQUESTS / f"{rid}.tmp"
    tmp.write_text(json.dumps(dict(fields, action=action)))
    tmp.replace(ask)
    deadline = time.time() + timeout
    while time.time() < deadline:
        if done.exists():
            try:
                reply = json.loads(done.read_text())
            except (OSError, ValueError):
                time.sleep(0.05)
                continue
            done.unlink()
            return reply
        time.sleep(0.05)
    try:
        ask.unlink()
    except OSError:
        pass
    raise AppError("The Rasat app did not answer in time.")
