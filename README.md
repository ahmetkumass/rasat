# Rasat

**Ask how to wire it. Claude draws the answer on your own board.**

```
> How do I power the Jetson from a 24 V battery with the green converter?
```

![A five-step guide drawn on the photo of the bench, paged with Next](docs/images/guide-steps.gif)

Describing a circuit board in words is a losing game. "The third pin from the left. No, the other left."

Rasat gives Claude Code a camera on your workbench. You ask, Claude looks at the real thing and answers **on the photo**: a frame around the part, a ring on the pin, one short line for each. A procedure arrives as steps you page through, with your hands still on the iron.

- **Native and small.** A Swift menu bar app and a Python plugin. No dependencies on either side.
- **No account, no server.** The app and the plugin talk through files in one local folder.
- **Any camera.** USB webcam, action camera, an iPhone through Continuity Camera, or the built-in one.
- **Hands-free.** Dictate your question and the photos are taken while you talk. Typing works too.

*Rasat* is Turkish for observation.

## Quick start

Needs macOS 14 or later on Apple silicon, Claude Code, Python 3.9 or later and Xcode's command line tools.

```sh
git clone https://github.com/ahmetkumass/rasat
cd rasat
./app/build.sh --install
```

1. Open Rasat and allow camera access.
2. Click **Connect to Claude Code**. The app carries the plugin and installs it.
3. Start a new Claude Code session and ask about what is on your bench.

Prefer to install the plugin yourself?

```
/plugin marketplace add ahmetkumass/rasat
/plugin install rasat@rasat
```

## Pick a camera

Any camera macOS can see works. Choose it from the camera menu on the live view; Rasat remembers it.

| Camera | How |
|---|---|
| Built-in | Works out of the box. Tilt the lid until the bench is in view |
| USB webcam or action camera | Plug it in and pick it from the menu. A camera on an arm above the bench gives the best photos |
| iPhone | Bring it near the Mac; it appears in the menu through Continuity Camera |

When a card from Claude fills the window, click the small live picture to bring the live view and the camera menu back.

## Ask by voice

Your hands are busy, so talk. Rasat takes photos while you dictate and sends them with the message.

1. Turn Dictation on once: **System Settings > Keyboard > Dictation**. The shortcut is shown there.
2. Click into Claude Code, press the shortcut and talk: "is this the right pin?" Point at the thing while you speak.
3. A red frame in the Rasat window shows each photo being taken: the first one 2 seconds after you start, then one every 3 seconds.
4. Stop dictating and press Return. The newest 3 photos go with the message.

Change the timing or switch this off behind the gear in the window, or with `/rasat:off` and `/rasat:on`.

Prefer the keyboard? Type as usual. Claude takes a photo itself when it needs one, and the round button in the window takes one for your next message.

## What you can ask

| You ask | You get |
|---|---|
| "What are these two boards?" | A frame around each part, with its name and purpose |
| "Where do I plug the power in?" | A ring on the exact spot |
| "How do I power this from a 24 V battery?" | A guide: one card per step, paged with Back and Next |
| "Can you see it now?" | Claude takes a fresh photo and answers from it |

```
> What are these two boards?
```

![Claude names the two boards on the bench and frames each one](docs/images/identify-window.png)

```
> Where do I plug the power into the Jetson?
```

![Claude rings the power jack of the Jetson](docs/images/locate-window.png)

The whole guide, from question to last step:

![A five-step guide for powering the Jetson from a battery](docs/images/guide.gif)

## How it works

```
 camera --> Rasat.app --- photos, status ---> plugin --> Claude Code
               ^                                              |
               +---------- show: marks and text <-------------+
```

1. The app keeps a live view of the bench and takes photos: while you dictate, when you click Take Photo, or when Claude asks.
2. The plugin attaches the newest photos to your message.
3. Claude answers with `show`. The card appears in the Rasat window, next to the live view.
4. Before it answers, Claude gets its own marks back on a coordinate grid and corrects any that missed.
5. Every question is archived with its photos and the answer.

The app never opens the microphone. It only notices that Dictation started.

## Tools Claude gets

The plugin is a stdio MCP server with two hooks.

| Tool | What it does |
|---|---|
| `look` | Takes a photo of the bench now |
| `grid` | Returns a photo with a coordinate grid, for placing marks precisely |
| `show` | Puts a card in the window: photo, numbered points, one line each |
| `recent_frames` | Lists the latest photos |
| `status` | Reports the app, the camera and the settings |
| `set_capture` | Turns automatic photos on or off |
| `open_archive` | Opens the archive |

Slash commands: `/rasat:look`, `/rasat:on`, `/rasat:off`, `/rasat:status`, `/rasat:archive`.

## The archive

Every question is kept with its photos and Claude's answer in `~/Library/Application Support/Rasat/archive`, as a browsable page and as `dataset.jsonl`, one line per question. It records which photos Claude was given and which it actually opened. See [docs/archive.md](docs/archive.md).

## Privacy

- Photos and the archive live in `~/Library/Application Support/Rasat`, outside your projects, so they cannot be committed by accident.
- A photo leaves your Mac only as part of your own Claude Code conversation.
- Photos are taken only while you dictate, when you click Take Photo, or when Claude calls `look`. A red frame in the window shows each one.
- Quit the app and the plugin does nothing.

## Limits

- macOS on Apple silicon only.
- Claude places the marks, and it can be wrong. Frames on boards and rings on connectors land well; on a single pin of a dense header, check before you trust it.
- Dictation is detected as "a microphone started", so a video call also triggers photos. Turn capture off with `/rasat:off` during calls.
- Rebuilding the app changes its signature, and macOS asks for camera access again.

## Development

```sh
./app/build.sh                             # builds build/Rasat.app
python3 -m unittest discover -s tests -v   # plugin tests, no camera needed
claude plugin validate ./plugin
claude --plugin-dir ./plugin               # try the plugin without installing it
```

```
app/Sources/      the macOS app (Swift, AppKit)
plugin/scripts/   hook.py, mcp_server.py, archive.py, core.py (Python standard library)
plugin/skills/    how Claude should use the photos
plugin/commands/  the slash commands
tests/            end-to-end tests with a fake app
```

The app writes `status.json` every second and the plugin drops requests into `requests/`. `plugin/scripts/core.py` describes the layout.

## License

MIT
