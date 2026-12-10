"""Rasat MCP server: lets Claude look at the workbench on its own.

Tools:
  look            take a photo now and return it
  show            show the user a photo with marks and a short explanation, in the app
  recent_frames   list the newest photos with their times
  status          is the app running, which camera, which settings
  set_capture     switch "capture while dictating" on or off
  open_archive    open the question archive (in the app; in the browser if the app is closed)

Speaks MCP over stdio (one JSON-RPC message per line). Python 3.9, standard library only.
"""
import base64
import json
import os
import subprocess
import sys
import tempfile
from datetime import datetime

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from core import ARCHIVE, CLIENTS, FRAMES, LOOKS, SEEN, AppError, NOT_RUNNING, app_running, read_status, request, settings  # noqa: E402

VERSION = "0.8.0"
MAX_EDGE = 1568   # longest side of the picture handed to the model, in pixels

INSTRUCTIONS = (
    "Rasat shows the user's physical workbench (electronics, 3D prints, mechanical parts). "
    "Call look whenever seeing the bench would help: to check a step the user says they finished, "
    "to find a part they mention, or when their words point at something. Describe what you actually "
    "see; if the picture does not show what you need, say so and ask the user to move the part or the camera. "
    "When your answer is about something on the bench (what this is, which pin, move it here), call show: it puts the "
    "photo with numbered points and a line for each in the Rasat window, where the user is looking. Answer exactly "
    "what was asked, one point per thing asked about, and nothing more. Call grid first when a point must sit on "
    "something small. For a procedure, send one card per step under one guide name.")

TOOLS = [
    {"name": "look",
     "description": "Take a photo of the user's workbench right now and return it. Use it to see the current "
                    "state of the bench: after the user says a step is done, before giving instructions that "
                    "depend on how things are wired or assembled, or when they refer to something on the bench.",
     "inputSchema": {"type": "object", "properties": {}, "additionalProperties": False}},
    {"name": "grid",
     "description": "Return a photo with a coordinate grid drawn on it: lines every 0.1 with their values, x along "
                    "the top and y down the left side. Call it before show whenever a point must sit on something "
                    "small or sits among similar things (a pin, a screw, one wire of several), and read the position "
                    "off the lines instead of estimating it. The user does not see this picture.",
     "inputSchema": {"type": "object", "additionalProperties": False, "properties": {
         "photo": {"type": "string", "description": "Path of the image. Default: the newest workbench photo."}}}},
    {"name": "show",
     "description": "Show the user a card in the Rasat window: a photo with numbered points on it and, beside it, "
                    "a title and one short line per point. Answer exactly what the user asked: one point per thing "
                    "they asked about, in the order they would look at it, and nothing they did not ask for. "
                    "A point is a frame around a whole part (x, y, x2, y2: two opposite corners, tight around the "
                    "part) or a ring on a small spot (x, y, r). For a procedure send one card per step, all with the "
                    "same guide name, with step and steps set; the user pages through them. Positions are fractions "
                    "of the photo, 0 to 1, from its top-left corner. The picture that comes back is what the user "
                    "sees plus a grid only you see: check every point against the lines, and if one is off its "
                    "target call show again with corrected positions (and the same step). Write all text in the "
                    "language the user writes in.",
     "inputSchema": {"type": "object", "additionalProperties": False, "required": ["title"], "properties": {
         "photo": {"type": "string", "description": "Path of the image to show: a workbench photo, or any other "
                                                    "image such as a pinout. Default: the newest workbench photo."},
         "title": {"type": "string", "description": "The answer in a few words: 'Three boards', 'GND is the third pin', "
                                                    "'Set the output voltage'. No step number; the window adds it."},
         "caption": {"type": "string", "maxLength": 200,
                     "description": "Optional and usually not needed. One sentence for what the points cannot say."},
         "points": {"type": "array", "maxItems": 6, "description": "What to look at or do, in order. Each gets a number "
                    "on the photo and its line beside the photo. Only what the question needs: three parts asked "
                    "about means three points.",
                    "items": {"type": "object", "additionalProperties": False, "required": ["text"], "properties": {
                        "text": {"type": "string", "maxLength": 90,
                                 "description": "One line, about ten words: the name, then what it does or what to do."},
                        "x": {"type": "number", "description": "Ring: its center. Frame: one corner. Leave x and y "
                                                               "out for a line with no place on the photo."},
                        "y": {"type": "number"},
                        "x2": {"type": "number", "description": "Frame: the opposite corner. Use a frame for a whole board or part."},
                        "y2": {"type": "number"},
                        "r": {"type": "number", "description": "Ring radius as a fraction of the photo width, just "
                                                               "larger than the spot. Default 0.04."},
                        "color": {"enum": ["yellow", "red", "green", "blue", "white"]}}}},
         "warning": {"type": "string", "maxLength": 140,
                     "description": "Optional. Only for a real risk in what the user is about to do (polarity, heat, "
                                    "voltage). One line, shown in a red box."},
         "guide": {"type": "string", "description": "Name of the procedure this card is a step of, the same on every "
                                                    "step: 'Buck converter setup'. Leave out for a single card."},
         "step": {"type": "integer", "minimum": 1, "maximum": 12, "description": "Which step of the guide this card is."},
         "steps": {"type": "integer", "minimum": 1, "maximum": 12, "description": "How many steps the guide has."},
         "marks": {"type": "array", "maxItems": 12, "description": "Extra drawing when points are not enough: an arrow "
                   "for a movement, a box around an area.", "items": {
             "type": "object", "additionalProperties": False, "required": ["type", "x", "y"], "properties": {
                 "type": {"enum": ["circle", "box", "arrow", "label"]},
                 "x": {"type": "number", "description": "circle: center. box: one corner. arrow: tail. label: center."},
                 "y": {"type": "number"},
                 "x2": {"type": "number", "description": "box: opposite corner. arrow: tip, the point it points at."},
                 "y2": {"type": "number"},
                 "r": {"type": "number", "description": "circle radius as a fraction of the photo width. Default 0.05."},
                 "text": {"type": "string", "description": "A word or two drawn next to the mark. Prefer points for text."},
                 "color": {"enum": ["yellow", "red", "green", "blue", "white"]}}}}}}},
    {"name": "recent_frames",
     "description": "List the newest workbench photos with the time each was taken, newest first: the ones "
                    "taken while the user dictated and the ones from look. Open any of them with Read.",
     "inputSchema": {"type": "object", "additionalProperties": False, "properties": {
         "limit": {"type": "integer", "minimum": 1, "maximum": 50, "description": "How many to list. Default 10."}}}},
    {"name": "status",
     "description": "Whether the Rasat app is running, which camera it uses, and its settings.",
     "inputSchema": {"type": "object", "properties": {}, "additionalProperties": False}},
    {"name": "set_capture",
     "description": "Switch automatic photos while the user dictates on or off. Off: messages go without "
                    "photos; look still works.",
     "inputSchema": {"type": "object", "additionalProperties": False, "required": ["enabled"], "properties": {
         "enabled": {"type": "boolean"}}}},
    {"name": "open_archive",
     "description": "Open the archive of past questions, photos and answers in a window of the Rasat app.",
     "inputSchema": {"type": "object", "properties": {}, "additionalProperties": False}},
]

REASONS = {
    "no_camera": "No camera is connected. Ask the user to plug one in and pick it in the Rasat window.",
    "no_frames": "The camera is connected but delivers no picture. Ask the user to check that it is on and in webcam mode.",
    "write_error": "The photo could not be saved.",
}


def text(s):
    return {"type": "text", "text": s}


def downscaled(path):
    """The photo as base64 JPEG, longest side MAX_EDGE. None if sips is missing or fails."""
    with tempfile.TemporaryDirectory() as tmp:
        out = os.path.join(tmp, "look.jpg")
        try:
            subprocess.run(["/usr/bin/sips", "-Z", str(MAX_EDGE), "-s", "format", "jpeg", "-s", "formatOptions", "80",
                            path, "--out", out], check=True, capture_output=True, timeout=10)
            with open(out, "rb") as f:
                return base64.b64encode(f.read()).decode("ascii")
        except (OSError, subprocess.SubprocessError):
            return None


def look(_args):
    reply = request("look")
    if not reply.get("ok"):
        raise AppError(REASONS.get(reply.get("error"), f"The photo failed: {reply.get('error')}"))
    path = reply["file"]
    note = f"Workbench photo taken now ({datetime.now():%H:%M:%S}, {reply.get('camera', 'camera')}). Saved at {path}"
    image = downscaled(path)
    if image is None:
        return [text(note + "\nOpen it with Read.")]
    return [text(note), {"type": "image", "data": image, "mimeType": "image/jpeg"}]


def newest_photo():
    found = sorted((p.stat().st_mtime, p) for d in (FRAMES, LOOKS) for p in d.glob("*.jpg"))
    return str(found[-1][1]) if found else None


COLORS = ("yellow", "red", "green", "blue", "white")


def fractions(item, keys):
    """The position fields of a mark or point that are numbers, held to 0...1."""
    return {k: min(1.0, max(0.0, float(item[k]))) for k in keys
            if isinstance(item.get(k), (int, float)) and not isinstance(item.get(k), bool)}


def clean_marks(marks):
    """Only the known fields, numbers held to 0...1, so the app gets what it expects."""
    out = []
    for m in marks if isinstance(marks, list) else []:
        if not isinstance(m, dict) or m.get("type") not in ("circle", "box", "arrow", "label"):
            continue
        mark = {"type": m["type"], **fractions(m, ("x", "y", "x2", "y2", "r"))}
        if m.get("text"):
            mark["text"] = str(m["text"])[:60]
        if m.get("color") in COLORS:
            mark["color"] = m["color"]
        out.append(mark)
    return out[:12]


LIMITS = {"point": 90, "caption": 200, "warning": 140}   # characters that fit the window and read at a glance


def clean_points(points):
    """The numbered points: a line of text each, with a place on the photo when x and y are given."""
    out = []
    for p in points if isinstance(points, list) else []:
        if not isinstance(p, dict) or not str(p.get("text") or "").strip():
            continue
        point = {"text": str(p["text"]).strip(), **fractions(p, ("x", "y", "x2", "y2", "r"))}
        if p.get("color") in COLORS:
            point["color"] = p["color"]
        out.append(point)
    return out


def whole(value, low, high):
    return min(high, max(low, int(value))) if isinstance(value, (int, float)) and not isinstance(value, bool) else 0


def existing_photo(args):
    photo = args.get("photo") or newest_photo()
    if not photo:
        raise AppError("There is no workbench photo yet. Call look first.")
    photo = os.path.abspath(os.path.expanduser(str(photo)))
    if not os.path.isfile(photo):
        raise AppError(f"There is no image at {photo}")
    return photo


def picture_error(reply, photo):
    return AppError({"not_an_image": f"{photo} is not an image the app can open.",
                     "no_photo": f"The app could not find {photo}."}.get(reply.get("error"), f"The app failed: {reply.get('error')}"))


def grid(args):
    photo = existing_photo(args)
    reply = request("grid", timeout=10.0, photo=photo)
    if not reply.get("ok"):
        raise picture_error(reply, photo)
    image = downscaled(reply["file"])
    note = (f"{photo} with a grid: lines every 0.1, x along the top, y down the left. Read each position off the "
            "lines, then call show. The user does not see this picture.")
    return [text(note)] + ([{"type": "image", "data": image, "mimeType": "image/jpeg"}] if image else [])


def show(args):
    photo = existing_photo(args)
    marks, points = clean_marks(args.get("marks")), clean_points(args.get("points"))
    caption, warning = str(args.get("caption") or "").strip(), str(args.get("warning") or "").strip()
    # A card is read at a glance. Too much text is sent back to be cut, not shown cut off.
    long = [f"point {i} ({len(p['text'])} characters, at most {LIMITS['point']})"
            for i, p in enumerate(points, 1) if len(p["text"]) > LIMITS["point"]]
    long += [f"{name} ({len(value)} characters, at most {LIMITS[name]})"
             for name, value in (("caption", caption), ("warning", warning)) if len(value) > LIMITS[name]]
    if len(points) > 6:
        long.append(f"{len(points)} points (at most 6)")
    if long:
        raise AppError("Too much for one card: " + "; ".join(long) + ". Keep only what the user asked about, "
                       "shorten the lines and call show again. Nothing was shown.")
    guide = str(args.get("guide") or "").strip()[:80]
    step = whole(args.get("step"), 1, 12) if guide else 0
    steps = max(step, whole(args.get("steps"), 1, 12)) if step else 0
    reply = request("show", timeout=10.0, photo=photo, marks=marks, points=points,
                    title=str(args.get("title") or "")[:120], caption=caption, warning=warning,
                    guide=guide if step else "", step=step, steps=steps)
    if not reply.get("ok"):
        raise picture_error(reply, photo)
    drawn = len(marks) + sum(1 for p in points if "x" in p and "y" in p)
    where = f"as step {step} of {steps} of \"{guide}\"" if step else "as a single card"
    note = (f"The user now sees this in the Rasat window {where}, with {drawn} mark{'' if drawn == 1 else 's'} on the photo. "
            f"Saved at {reply['file']}\nBelow is that picture with a grid only you see. Check each mark against the lines: "
            f"if one is off its target, call show again with {'the same step and ' if step else ''}corrected positions.")
    image = downscaled(reply.get("check") or reply["file"])
    return [text(note)] + ([{"type": "image", "data": image, "mimeType": "image/jpeg"}] if image else [])


def recent_frames(args):
    limit = max(1, min(50, int(args.get("limit") or 10)))
    found = [(p.stat().st_mtime, "dictation or manual", p) for p in FRAMES.glob("*.jpg")]
    found += [(p.stat().st_mtime, "look", p) for p in LOOKS.glob("*.jpg")]
    found.sort(reverse=True)
    if not found:
        return [text("No photos yet.")]
    lines = [f"{datetime.fromtimestamp(t):%Y-%m-%d %H:%M:%S}  {kind:<19}  {p}" for t, kind, p in found[:limit]]
    return [text(f"Newest {len(lines)} of {len(found)} photos, newest first. Open one with Read.\n" + "\n".join(lines))]


def status(_args):
    st = read_status()
    if not app_running(st):
        return [text(NOT_RUNNING)]
    s = settings(st)
    camera = f"{st.get('camera')} ({st.get('resolution')})" if st.get("camera") else "none connected"
    return [text("\n".join([
        f"Rasat {st.get('version', '')} is running.",
        f"Camera: {camera}{'' if st.get('camera_ok') else ', no picture'}",
        f"Capture while dictating: {'on' if s['capture'] else 'off'}",
        f"First photo {s['first_delay']:g} s after dictation starts, then every {s['interval']:g} s; "
        f"the newest {s['attach']} go with each message.",
        f"Dictating now: {'yes' if st.get('dictating') else 'no'}",
    ]))]


def set_capture(args):
    reply = request("set", capture=bool(args.get("enabled")))
    return [text(f"Capture while dictating is now {'on' if reply.get('capture') else 'off'}.")]


def open_archive(_args):
    page = ARCHIVE / "index.html"
    if not page.exists():
        return [text("The archive is empty: no question has been sent while Rasat was open.")]
    if app_running(read_status()):
        try:
            request("archive")
            return [text("Opened the archive in Rasat.")]
        except AppError:
            pass
    subprocess.run(["/usr/bin/open", str(page)], check=False)   # the app is closed: use the browser
    return [text(f"Opened {page}")]


HANDLERS = {"look": look, "grid": grid, "show": show, "recent_frames": recent_frames, "status": status,
            "set_capture": set_capture, "open_archive": open_archive}


def call_tool(params):
    handler = HANDLERS.get(params.get("name"))
    if handler is None:
        return {"content": [text(f"Unknown tool: {params.get('name')}")], "isError": True}
    try:
        return {"content": handler(params.get("arguments") or {})}
    except AppError as e:
        return {"content": [text(str(e))], "isError": True}
    except Exception as e:   # a tool error must not take the server down
        return {"content": [text(f"{type(e).__name__}: {e}")], "isError": True}


def handle(msg):
    method, params = msg.get("method"), msg.get("params") or {}
    if method == "initialize":
        return {"protocolVersion": params.get("protocolVersion", "2024-11-05"),
                "capabilities": {"tools": {}},
                "serverInfo": {"name": "rasat", "version": VERSION},
                "instructions": INSTRUCTIONS}
    if method == "tools/list":
        return {"tools": TOOLS}
    if method == "tools/call":
        return call_tool(params)
    if method == "ping":
        return {}
    raise LookupError(method)


def register():
    """Tell the app a Claude Code session is open. The app drops the file if this process dies."""
    try:
        CLIENTS.mkdir(parents=True, exist_ok=True)
        SEEN.touch()
        mine = CLIENTS / f"{os.getpid()}.json"
        mine.write_text(json.dumps({"pid": os.getpid(), "version": VERSION, "cwd": os.getcwd()}))
        return mine
    except OSError:
        return None


def main():
    mine = register()
    try:
        serve()
    finally:
        if mine:
            try:
                mine.unlink()
            except OSError:
                pass


def serve():
    for line in sys.stdin:
        line = line.strip()
        if not line:
            continue
        try:
            msg = json.loads(line)
        except ValueError:
            continue
        if not isinstance(msg, dict) or "id" not in msg:
            continue   # a notification: nothing to answer
        reply = {"jsonrpc": "2.0", "id": msg["id"]}
        try:
            reply["result"] = handle(msg)
        except LookupError:
            reply["error"] = {"code": -32601, "message": f"Method not found: {msg.get('method')}"}
        sys.stdout.write(json.dumps(reply, ensure_ascii=False) + "\n")
        sys.stdout.flush()


if __name__ == "__main__":
    main()
