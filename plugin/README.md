# Rasat plugin for Claude Code

Lets Claude see your workbench. It works together with the Rasat app for macOS, which shows a camera pointed at your bench and takes photos of it while you dictate.

## What it adds

| Part | What it does |
|---|---|
| Hooks | When you send a message, the photos taken since your previous message go with it. When Claude finishes, the question, its photos and the answer are saved to the archive. |
| Tools | `look` takes a photo now and hands it to Claude. `show` puts a card in the app window: the photo with numbered points and one line each. `grid` returns a photo with a coordinate grid so marks land where they belong. `recent_frames` lists the newest photos. `status`, `set_capture` and `open_archive` control the app. |
| Commands | `/rasat:look`, `/rasat:on`, `/rasat:off`, `/rasat:status`, `/rasat:archive` |
| Skill | Tells Claude when to open a photo, when to take a fresh look, and what to do when the picture is not good enough. |

## Requirements

- macOS 14 or later with the Rasat app running
- `python3` 3.9 or later on your PATH (standard library only, nothing to install)

With the app closed the plugin does nothing: no photos, no archive, no change to your messages.

## Where the data is

Everything stays on your Mac, in `~/Library/Application Support/Rasat`. Nothing is uploaded by the plugin; photos reach the model only as part of your own Claude Code session.

See the repository README for setup and the archive format.
