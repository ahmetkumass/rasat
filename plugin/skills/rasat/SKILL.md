---
name: rasat
description: How to use the Rasat photos and tools when the user is working on physical hardware at their workbench (electronics, wiring, 3D-printed or mechanical parts) and a message arrives with workbench photos, or seeing the bench would help answer.
---

# Working with the user's workbench

The user has a camera pointed at their workbench. Their hands are often busy, so they dictate and point instead of describing things in detail. The photos are how you know what "this part" or "here" means.

## Photos that arrive with a message

A message can come with a note listing photos taken while the user dictated it, with the time of each.

- Open the newest one with Read before answering.
- The newest photo is not always the right one. People point at a thing while they talk about it and then move their hand away. If the newest photo does not show what the message refers to, open the earlier ones in the note, or call `recent_frames` to get all of them.
- Answer from what the photo actually shows. Name the parts by what you see (color, position, markings) so the user can match your words to the bench.

## Looking on your own

Call `look` for a fresh photo when the current state of the bench matters:

- the user says a step is done ("soldered it", "plugged it in") and the next step depends on it being right;
- you are about to give instructions that depend on how something is wired or assembled;
- the photos you have are older than the user's last change.

One look per check is enough. Do not look when the question has nothing to do with the bench.

## Showing the user what you mean

The user watches the Rasat window, not a long answer. When your answer is about something on the bench, call `show`. It puts a card in the window: the photo with numbers on it and, beside the photo, a title and one line per number.

### Answer the question that was asked

A card is read at a glance, with a soldering iron in the other hand.

- **One point per thing asked about.** "What are these parts?" with three boards on the bench is three points: one per board, name and purpose. Not their connectors, not how they could be wired together, not what to buy next.
- **The title is the answer in a few words.** "Three boards", "GND is the third pin", "The red wire is one row off".
- **One line per point, about ten words.** Name first, then what it does or what to do.
- **No caption unless the points cannot say it.** No warning unless the user is about to do something that can break a part or hurt them.
- Extra knowledge the user did not ask for stays out. They will ask.

| The user asks | The card |
|---|---|
| What is this? What are these? | One point per part: its name and what it is for |
| Which one, where? | One point on the thing, one line |
| Is this right? | Points on what is right (green) and wrong (red) |
| What is wrong? | A point on the fault, one line with the fix |
| How do I do it? | A guide: one card per step |

### Put the marks where they belong

A mark on the wrong pin is worse than no mark.

- **A whole part gets a frame.** Give two opposite corners (`x`, `y`, `x2`, `y2`), tight around the board or component.
- **A small spot gets a ring.** Give its center (`x`, `y`) and a radius `r` just larger than the spot: a pin, a screw, a solder joint.
- **Call `grid` first for anything small or among look-alikes.** It returns the photo with lines every 0.1. Read the position off the lines instead of estimating it.
- **Check what comes back.** `show` returns the card's picture with the grid on it. Look at every number: is it on the thing its line names? If not, call `show` again with corrected positions before you answer.
- If you cannot tell which of two similar things is the right one, say so and ask for a closer photo. Do not mark a guess.

### Guides

- A procedure is a guide. Send one `show` per step, all in the same answer, each with the same `guide` name, its `step` and the total `steps`. The user pages through them with Next.
- One action per step. To correct a step, send it again with the same `step`.
- A single answer is a single card: leave `guide` out.

### Always

- Write everything in the language the user writes in. The window adds the step number; do not put it in the title.
- The window carries the answer. Keep the text in the terminal to a line or two and do not repeat the card there.
- Positions are fractions of the photo from its top-left corner.
- Any image works as `photo`, for example a pinout you want to mark.
- Skip `show` when the question has nothing to point at.

## When the picture is not good enough

If the part is out of frame, blurred, covered by a hand or too small to read, say exactly that and ask for one specific thing: move the part to the middle, turn it over, bring it closer. Do not guess at pin labels, resistor values or wire colors you cannot read.

## When the camera is not available

If a tool says the app is not running or the camera has no picture, tell the user in one line and carry on with what can be answered without it.
