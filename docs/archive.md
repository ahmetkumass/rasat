# The archive

Every question asked while the app is open is kept with its photos and Claude's answer, in `~/Library/Application Support/Rasat/archive`:

```
archive/
  index.html        browse and search it
  dataset.jsonl     one line per question
  records/
    2026-12-09_12-52-19/
      prompt.txt
      answer.md
      photo_01_12-51-39.jpg
      look_01_12-52-40.jpg
      record.json
```

Each line of `dataset.jsonl`:

| Field | Meaning |
|---|---|
| `prompt`, `answer` | The message as sent, and all text Claude wrote in that turn |
| `photos` | Every photo tied to the question, paths relative to `archive/` |
| `attached` | The photos Claude was told about |
| `opened` | The photos Claude actually opened |
| `looks` | The photos Claude took itself with `look` |
| `status` | `answered`, `interrupted` or `pending` |
| `asked_at`, `answered_at`, `model`, `input`, `tools`, `settings`, `camera`, `session` | Context for the turn |

`attached` and `opened` differ more often than you would expect: people point at a thing while they talk and then move their hand, so the photo that matters is often not the newest one. The archive records which one it was.
