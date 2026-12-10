"""The question archive: one record per message, with its photos and Claude's answer.

archive/
  index.html        page to browse it
  dataset.jsonl     one line per question
  records/<id>/     prompt.txt, answer.md, the photos, record.json

The answer is read from the session transcript (all text Claude wrote in that turn, the tools
it used, which photos it opened). A record is read again when the next message is sent, so text
the transcript had not flushed at Stop time is filled in then. A record whose turn never
reached Stop is marked "interrupted".
"""
import html
import json
import os
import shutil
import time
from datetime import datetime

from core import ARCHIVE, EVENTS, FRAMES, LOOKS, OPEN, RECORDS, SHOWN, local_iso, write_json

MAX_AGE = 600   # photos older than this are not tied to a message
IMAGE_TYPES = (".jpg", ".jpeg", ".png")


def photos_since(since, now):
    """Photos taken since the previous message, oldest first. Look photos are not included."""
    out = []
    for p in FRAMES.glob("*.jpg"):
        t = p.stat().st_mtime
        if (since is None or t > since) and t <= now and now - t <= MAX_AGE:
            out.append((t, p))
    return [p for _, p in sorted(out)]


def events_between(start, end):
    out = []
    try:
        with open(EVENTS) as f:
            for line in f:
                try:
                    e = json.loads(line)
                except ValueError:
                    continue
                if isinstance(e, dict) and start < e.get("t", 0) <= end:
                    out.append(e)
    except OSError:
        pass
    return out


# ---------- transcript ----------

def text_of(content):
    if isinstance(content, str):
        return content
    if isinstance(content, list):
        if any(isinstance(b, dict) and b.get("type") == "tool_result" for b in content):
            return None
        parts = [b.get("text", "") for b in content if isinstance(b, dict) and b.get("type") == "text"]
        return "\n".join(parts) if parts else None
    return None


def is_prompt(e):
    """A message the person sent, not a tool result, skill text, summary or notification."""
    if e.get("type") != "user" or e.get("isSidechain"):
        return False
    if e.get("isMeta") or e.get("isCompactSummary") or e.get("isVisibleInTranscriptOnly"):
        return False
    origin = e.get("origin")
    if isinstance(origin, dict) and origin.get("kind") not in (None, "human"):
        return False
    return text_of((e.get("message") or {}).get("content")) is not None


def norm(s):
    return " ".join((s or "").split())


def read_transcript(path):
    entries = []
    try:
        with open(path) as f:
            for line in f:
                try:
                    e = json.loads(line)
                except ValueError:
                    e = {}
                entries.append(e if isinstance(e, dict) else {})
    except OSError:
        pass
    return entries


def find_turn(entries, rec):
    """Index of the record's question in the transcript, or None."""
    want = norm(rec["prompt"])
    start = max(0, rec.get("transcript_line", 0) - 30)
    for rng in (range(start, len(entries)), range(len(entries) - 1, -1, -1)):
        for i in rng:
            e = entries[i]
            if is_prompt(e):
                got = norm(text_of(e["message"]["content"]))
                if got == want or (want and (want[:200] in got or got[:200] in want)):
                    return i
    return None


def answer_from(entries, i):
    """Everything Claude wrote after prompt i, up to the next prompt."""
    texts, tools, opened, model, seen = [], [], set(), None, set()
    for e in entries[i + 1:]:
        if is_prompt(e):
            break
        if e.get("type") != "assistant" or e.get("isSidechain"):
            continue
        msg = e.get("message") or {}
        model = msg.get("model") or model
        for b in msg.get("content") or []:
            if not isinstance(b, dict):
                continue
            if b.get("type") == "text" and b.get("text", "").strip():
                key = (msg.get("id"), b["text"])
                if key not in seen:
                    seen.add(key)
                    texts.append(b["text"].strip())
            elif b.get("type") == "tool_use":
                tools.append(b.get("name"))
                path = (b.get("input") or {}).get("file_path", "")
                if b.get("name") == "Read" and str(path).lower().endswith(IMAGE_TYPES):
                    opened.add(path)
    return "\n\n".join(texts), tools, opened, model


# ---------- records ----------

def link(src, dst):
    try:
        os.link(src, dst)       # same file, no extra disk space
    except OSError:
        shutil.copy2(src, dst)


def clock(t):
    return datetime.fromtimestamp(t).strftime("%H-%M-%S")


def open_record(payload, session, now, since, photos, attached, s, st):
    """Start the record for a message that was just sent."""
    base = datetime.fromtimestamp(now).strftime("%Y-%m-%d_%H-%M-%S")
    rid, n = base, 2
    while (RECORDS / rid).exists():
        rid, n = f"{base}_{n}", n + 1
    d = RECORDS / rid
    d.mkdir(parents=True)

    items = []
    for i, p in enumerate(photos, 1):
        t = p.stat().st_mtime
        name = f"photo_{i:02d}_{clock(t)}.jpg"
        link(p, d / name)
        items.append({"file": name, "source": "capture", "source_path": str(p), "taken_at": local_iso(t),
                      "attached": p in attached, "opened": False})

    transcript = payload.get("transcript_path", "")
    rec = {
        "id": rid,
        "status": "pending",
        "asked_at": local_iso(now),
        "asked_ts": now,
        "answered_at": None,
        "prompt": payload.get("prompt", ""),
        "answer": "",
        "input": None,
        "model": None,
        "photos": items,
        "events": events_between(since if since else now - MAX_AGE, now),
        "settings": s,
        "camera": {"name": st.get("camera", ""), "resolution": st.get("resolution", "")},
        "tools": [],
        "session": session,
        "project": payload.get("cwd", ""),
        "transcript": transcript,
        "transcript_line": len(read_transcript(transcript)) if transcript else 0,
    }
    save_record(rec)
    OPEN.mkdir(parents=True, exist_ok=True)
    write_json(OPEN / f"{session}.json", {"id": rid})
    return rec


def add_looks(rec, until):
    """Photos Claude took with the look tool during this turn."""
    d = RECORDS / rec["id"]
    known = {p["source_path"] for p in rec["photos"]}
    found = sorted((p.stat().st_mtime, p) for p in LOOKS.glob("*.jpg"))
    n = sum(1 for p in rec["photos"] if p.get("source") == "look")
    for t, p in found:
        if not rec["asked_ts"] < t <= until or str(p) in known:
            continue
        n += 1
        name = f"look_{n:02d}_{clock(t)}.jpg"
        link(p, d / name)
        # The look tool hands the picture straight to Claude: attached and seen.
        rec["photos"].append({"file": name, "source": "look", "source_path": str(p), "taken_at": local_iso(t),
                              "attached": True, "opened": True})


def add_shown(rec, until):
    """Pictures Claude showed the user with the show tool during this turn, with its words."""
    d = RECORDS / rec["id"]
    known = {p["source_path"] for p in rec["photos"]}
    n = sum(1 for p in rec["photos"] if p.get("source") == "shown")
    for t, p in sorted((p.stat().st_mtime, p) for p in SHOWN.glob("*.jpg")):
        if not rec["asked_ts"] < t <= until or str(p) in known:
            continue
        try:
            note = json.loads(p.with_suffix(".json").read_text())
        except (OSError, ValueError):
            note = {}
        n += 1
        name = f"shown_{n:02d}_{clock(t)}.jpg"
        link(p, d / name)
        rec["photos"].append({"file": name, "source": "shown", "source_path": str(p), "taken_at": local_iso(t),
                              "attached": True, "opened": True, "title": note.get("title", ""),
                              "caption": note.get("caption", ""), "marks": note.get("marks", []),
                              "points": note.get("points", []), "warning": note.get("warning", ""),
                              "guide": note.get("guide", ""), "step": note.get("step", 0), "steps": note.get("steps", 0),
                              "marked_photo": note.get("photo", "")})


def fill_answer(rec, last_message=None, final=False):
    """Read the answer for this record from the transcript. True when there is one."""
    entries = read_transcript(rec.get("transcript", ""))
    i = find_turn(entries, rec)
    answer, tools, opened, model = ("", [], set(), None) if i is None else answer_from(entries, i)
    if not answer and last_message:
        answer = last_message.strip()
    if i is not None:
        rec["input"] = entries[i].get("promptSource") or rec.get("input")
    rec["answer"] = answer or rec.get("answer") or ""
    rec["model"] = model or rec.get("model")
    rec["tools"] = sorted(set(t for t in tools if t)) or rec.get("tools", [])
    for p in rec["photos"]:
        own = str(RECORDS / rec["id"] / p["file"])
        p["opened"] = p.get("opened", False) or p["source_path"] in opened or own in opened
    if final and rec["status"] == "pending":
        rec["status"] = "interrupted"
    return bool(answer)


def save_record(rec):
    d = RECORDS / rec["id"]
    write_json(d / "record.json", rec)
    (d / "prompt.txt").write_text(rec["prompt"] + "\n")
    if rec.get("answer"):
        (d / "answer.md").write_text(rec["answer"] + "\n")


def load_open(session):
    try:
        rid = json.loads((OPEN / f"{session}.json").read_text())["id"]
        return json.loads((RECORDS / rid / "record.json").read_text())
    except (OSError, ValueError, KeyError):
        return None


def close_open(session):
    """The previous question of this session: read its answer once more and close it."""
    prev = load_open(session)
    if not prev:
        return
    fill_answer(prev, final=True)
    add_looks(prev, time.time())
    add_shown(prev, time.time())
    save_record(prev)
    (OPEN / f"{session}.json").unlink()


# ---------- dataset and page ----------

def all_records():
    out = []
    for p in sorted(RECORDS.glob("*/record.json")):
        try:
            out.append(json.loads(p.read_text()))
        except (OSError, ValueError):
            pass
    return out


def rebuild():
    """Write dataset.jsonl and index.html from all records."""
    recs = all_records()
    lines = []
    for r in recs:
        rel = f"records/{r['id']}/"
        lines.append(json.dumps({
            "id": r["id"], "asked_at": r["asked_at"], "answered_at": r.get("answered_at"),
            "status": r["status"], "input": r.get("input"), "model": r.get("model"),
            "prompt": r["prompt"], "answer": r.get("answer", ""),
            "photos": [rel + p["file"] for p in r["photos"]],
            "attached": [rel + p["file"] for p in r["photos"] if p.get("attached")],
            "opened": [rel + p["file"] for p in r["photos"] if p.get("opened")],
            "looks": [rel + p["file"] for p in r["photos"] if p.get("source") == "look"],
            "settings": r.get("settings"), "camera": r.get("camera"), "tools": r.get("tools", []),
            "session": r.get("session"),
        }, ensure_ascii=False))
    ARCHIVE.mkdir(parents=True, exist_ok=True)
    tmp = ARCHIVE / "dataset.jsonl.tmp"
    tmp.write_text("".join(line + "\n" for line in lines))
    tmp.replace(ARCHIVE / "dataset.jsonl")
    tmp = ARCHIVE / "index.html.tmp"
    tmp.write_text(page(recs))
    tmp.replace(ARCHIVE / "index.html")


STATE = {"answered": ("answered", "ok"), "interrupted": ("interrupted", "warn"), "pending": ("waiting for answer", "wait")}


def dictation_line(events):
    parts = []
    for e in events:
        t = e.get("time", "")[11:19]
        if e.get("event") == "dictation_started":
            parts.append(f"{t} dictation started")
        elif e.get("event") == "dictation_ended":
            parts.append(f"{t} ended ({e.get('seconds', 0):g} s, {e.get('photos', 0)} photos)")
        elif e.get("event") == "photo_failed":
            parts.append(f"{t} photo failed: {e.get('reason', '')}")
    return " · ".join(parts)


def page(recs):
    e = html.escape
    cards = []
    for r in reversed(recs):
        label, cls = STATE.get(r["status"], (r["status"], "wait"))
        thumbs = ""
        for p in r["photos"]:
            classes = " ".join(c for c, on in (("sent", p.get("attached")), ("seen", p.get("opened")),
                                               ("look", p.get("source") == "look")) if on)
            src = f'records/{e(r["id"])}/{e(p["file"])}'
            thumbs += (f'<a href="{src}" target="_blank" class="{classes}" title="{e(p.get("caption", ""))}"><img loading="lazy" src="{src}">'
                       f'<span>{e(p["taken_at"][11:19])}{" · " + p["source"] if p.get("source") in ("look", "shown") else ""}</span></a>')
        count = len(r["photos"])
        meta = " · ".join(x for x in [
            r["asked_at"][:16].replace("T", " "), f'{count} photo{"" if count == 1 else "s"}',
            r.get("input") or "", r.get("model") or ""] if x)
        dic = dictation_line(r.get("events", []))
        cards.append(f'''<article data-photos="{count}">
<header><b>{e(meta)}</b><em class="{cls}">{label}</em></header>
<h3>Question</h3><p class="q">{e(r["prompt"])}</p>
{f'<div class="thumbs">{thumbs}</div>' if thumbs else ''}
{f'<p class="dic">{e(dic)}</p>' if dic else ''}
<h3>Answer</h3><p class="a">{e(r.get("answer") or "")}</p>
<footer>records/{e(r["id"])}/</footer></article>''')
    total = len(recs)
    return f'''<!DOCTYPE html>
<html lang="en"><head><meta charset="utf-8"><title>Rasat archive</title>
<style>
body{{font:15px/1.5 -apple-system,system-ui,sans-serif;background:#f4f4f2;color:#1d1d1f;margin:0;padding:24px}}
.top{{max-width:980px;margin:0 auto 16px;display:flex;gap:16px;align-items:center;flex-wrap:wrap}}
h1{{font-size:22px;margin:0;flex:1}} input[type=search]{{font:inherit;padding:6px 10px;width:260px}}
article{{max-width:980px;margin:0 auto 16px;background:#fff;border-radius:10px;padding:16px 20px;box-shadow:0 1px 3px #0002}}
header{{display:flex;justify-content:space-between;gap:12px;color:#555}}
em{{font-style:normal;font-size:13px;padding:2px 8px;border-radius:10px}}
.ok{{background:#e3f4e6;color:#1b6d2a}} .warn{{background:#fdecd8;color:#9a4b00}} .wait{{background:#eee;color:#555}}
h3{{font-size:12px;text-transform:uppercase;letter-spacing:.05em;color:#888;margin:14px 0 4px}}
.q,.a{{white-space:pre-wrap;margin:0}} .q{{font-weight:600}}
.thumbs{{display:flex;gap:8px;flex-wrap:wrap;margin-top:12px}}
.thumbs a{{position:relative;display:block;border:3px solid transparent;border-radius:6px}}
.thumbs a.sent{{border-color:#4a90d9}} .thumbs a.seen{{border-color:#d0392b}} .thumbs a.look{{border-style:dashed}}
.thumbs img{{width:150px;height:84px;object-fit:cover;display:block;border-radius:3px}}
.thumbs span{{position:absolute;left:4px;bottom:4px;background:#000a;color:#fff;font-size:11px;padding:0 4px;border-radius:3px}}
.dic{{font-size:12px;color:#777;margin:8px 0 0}} footer{{font-size:11px;color:#aaa;margin-top:12px}}
.legend{{font-size:12px;color:#666}} .legend b{{display:inline-block;width:10px;height:10px;border-radius:2px;margin:0 4px 0 10px;vertical-align:-1px}}
</style></head><body>
<div class="top"><h1>Rasat archive · {total} question{"" if total == 1 else "s"}</h1>
<label><input type="checkbox" id="only"> with photos only</label>
<input type="search" id="q" placeholder="search">
<span class="legend"><b style="background:#4a90d9"></b>attached<b style="background:#d0392b"></b>opened by Claude<b style="border:2px dashed #d0392b;box-sizing:border-box"></b>Claude looked</span></div>
{"".join(cards) or '<article>No questions yet.</article>'}
<script>
const q=document.getElementById('q'),only=document.getElementById('only');
function f(){{const s=q.value.toLowerCase();for(const a of document.querySelectorAll('article[data-photos]'))
a.style.display=((!only.checked||a.dataset.photos>0)&&a.textContent.toLowerCase().includes(s))?'':'none'}}
q.oninput=f;only.onchange=f;
</script></body></html>
'''
