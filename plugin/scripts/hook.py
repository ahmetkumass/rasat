"""Rasat hook for Claude Code: UserPromptSubmit and Stop.

UserPromptSubmit, while the app is running:
  - tells Claude about the photos taken since the previous message (the newest N, N set in the
    app window; none when capture is off);
  - opens an archive record for the message.
Stop: writes Claude's answer for that message into the record.

Never blocks a message: archive errors go to archive/errors.log and the photos are still sent.
With the app closed the hook does nothing at all.
"""
import json
import os
import sys
import time
from datetime import datetime

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import archive                                                    # noqa: E402
from core import MARK, app_running, local_iso, log_error, read_status, settings   # noqa: E402


def on_prompt(payload):
    session = payload.get("session_id", "session")
    now = time.time()
    try:
        archive.close_open(session)
    except Exception:
        log_error()

    st = read_status()
    if not app_running(st):
        return None

    since = MARK.stat().st_mtime if MARK.exists() else None
    s = settings(st)
    # Capture off: none go with this message, not even ones taken before it was switched off.
    photos = archive.photos_since(since, now) if s["capture"] else []
    MARK.touch()
    os.utime(MARK, (now, now))
    attached = photos[-s["attach"]:] if photos else []

    try:
        archive.open_record(payload, session, now, since, photos, attached, s, st)
    except Exception:
        log_error()

    context, notice = [], []
    if photos:
        listing = "\n".join(f"  {datetime.fromtimestamp(p.stat().st_mtime):%H:%M:%S}  {p}" for p in attached)
        total = len(photos)
        context.append(
            f"Rasat: {total} photo{'' if total == 1 else 's'} of the user's workbench "
            f"{'was' if total == 1 else 'were'} taken while they wrote this message. "
            f"The newest {len(attached)}, oldest first:\n{listing}\n"
            "Open the newest one with Read before answering: the message most likely refers to what it shows. "
            "If the user points at something (\"this part\", \"here\") and the newest photo does not show it, "
            "open the earlier ones too, or call the recent_frames tool for all of them. "
            "For a fresh view after the user has changed something, call the look tool.")
        notice.append(f"Rasat: {total} photo{'' if total == 1 else 's'}")
    if s["capture"] and st.get("camera") and not st.get("camera_ok"):
        context.append(f"Rasat is open, but {st['camera']} is not delivering a picture. "
                       "If the question needs a look at the bench, tell the user to check the camera.")
        notice.append("camera has no picture")
    if not context:
        return None
    return {"systemMessage": " · ".join(notice),
            "hookSpecificOutput": {"hookEventName": "UserPromptSubmit", "additionalContext": "\n".join(context)}}


def on_stop(payload):
    rec = archive.load_open(payload.get("session_id", "session"))
    if not rec:
        return False
    # The transcript can lag the end of the turn by a moment.
    for _ in range(6):
        if archive.fill_answer(rec, payload.get("last_assistant_message")):
            break
        time.sleep(0.5)
    now = time.time()
    archive.add_looks(rec, now)
    archive.add_shown(rec, now)
    rec["status"] = "answered"
    rec["answered_at"] = local_iso(now)
    archive.save_record(rec)
    return True


def main():
    try:
        payload = json.loads(sys.stdin.read() or "{}")
    except ValueError:
        payload = {}
    event = payload.get("hook_event_name")
    out, changed = None, False
    try:
        if event == "UserPromptSubmit":
            out = on_prompt(payload)
            changed = archive.RECORDS.exists()   # nothing to rebuild for someone who never ran the app
        elif event == "Stop":
            changed = on_stop(payload)
    except Exception:
        log_error()
    if changed:
        try:
            archive.rebuild()
        except Exception:
            log_error()
    if out:
        print(json.dumps(out, ensure_ascii=False))


if __name__ == "__main__":
    main()
