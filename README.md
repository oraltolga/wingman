<p>
  <a href="https://verluna.de/wingman">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="docs/brand/wingman-lockup-dark.svg">
      <source media="(prefers-color-scheme: light)" srcset="docs/brand/wingman-lockup-light.svg">
      <img src="docs/brand/wingman-lockup-light.svg" height="52" alt="Wingman by Verluna Labs">
    </picture>
  </a>
</p>

**Walk into every call prepared.**<br>**Answer anything without leaving the room.**
It prepares you before the meeting, gives you the answer when you are asked, and writes your actions after it. Transcription runs on your Mac. Your notes stay on your Mac.

Made by [Verluna Labs](https://verluna.de/wingman) ([verluna.de](https://verluna.de)) · [Install guide](docs/install.md) · [Connections](docs/connections.md) · [Apache-2.0](LICENSE)

<p align="center">
  <a href="https://verluna.de/wingman">
    <img src="docs/media/wingman-launch-poster.jpg" width="760" alt="Watch the Wingman launch film (with sound) on verluna.de/wingman">
  </a>
  <br>
  <sub><strong>Watch the full 1080p launch film (with sound):</strong> <a href="https://verluna.de/wingman">verluna.de/wingman</a> · <a href="docs/media/wingman-demo.mp4">direct MP4</a></sub>
</p>

> All screenshots and the demo use the fictional [demo pack](examples/demo-pack/) (Acme Robotics).

## What it does

| Phase | Wingman |
|---|---|
| **Before** | 10 min before a meeting: a one-screen brief. Purpose, your stake, points to raise, likely questions with answers ready, open threads, who cares about what. |
| **During** | Listens on-device. When someone asks *you* a question, the answer is already on screen. When a topic from your brief comes up, a one-line pointer. Otherwise it stays quiet. |
| **Ask** | <kbd>⌥ Space</kbd> anywhere: ask your own memory: meetings, chat (Slack, Teams), docs (Google Drive, OneDrive, Confluence, local notes), code and tickets (GitHub, GitLab, Jira), email (Gmail, Outlook, IMAP). Answers cite sources. First words in about 0.6 s for simple questions. |
| **After** | Decisions, your actions (with a draft on the clipboard), others' actions, what you were asked. Nothing is posted anywhere. |

| Brief | Asked | Recap |
|---|---|---|
| ![brief](docs/media/brief.png) | ![asked](docs/media/asked-answer.png) | ![recap](docs/media/recap.png) |

## Principles

- **Pull first.** You ask, it answers. It only pushes when you are asked something or your prepared topic comes up.
- **Local first.** Audio never leaves the Mac (on-device speech recognition). The index is SQLite on your disk. Only the question and the top snippets go to the model.
- **Read-only.** Wingman reads your tools. It never writes, posts or sends.
- **Separate profiles.** Work and personal live in separate stores, services and keys. The calendar decides which one is active.

## Quick start (5 minutes, no accounts)

Needs macOS 14.4+, Xcode command-line tools, [uv](https://docs.astral.sh/uv/), and a Claude API key.

```bash
git clone https://github.com/verluna/wingman && cd wingman
uv sync
python3 examples/demo-pack/make_demo_store.py          # fictional data -> ~/.wingman-demo
.venv/bin/python wingmand/ask_service.py --profile examples/demo-pack/profile.json --port 8799 &
cd app/WingmanPanel && swift build -c release
WINGMAN_PORT=8799 .build/release/WingmanPanel --demo-tour
```

Then connect your own tools: **[Install guide](docs/install.md)** · **[Connections guide](docs/connections.md)**.

## How it works

```
 calendar ─┐                                   ┌─ Wingman.app (menu bar, ⌥Space, Island, widget)
 meetings ─┤   wingmand/ask_service.py         │    mic + system audio -> on-device ASR
 Slack     ├─> local index (SQLite, BM25 +  ───┤    "asked you" detection, topic pointers
 Jira ...  ┘   local embeddings) on 127.0.0.1  └─ bin/wingman (CLI)
                       │
                       └─ Claude (question + top snippets only)
```

| Part | Path |
|---|---|
| Background service (index, Ask, brief, recap, connections) | `wingmand/ask_service.py` |
| Menu-bar app | `app/WingmanPanel` |
| Desktop widget | `app/WingmanWidget` |
| CLI | `bin/wingman ask "…"` |
| Weekly self-check report | `wingmand/feedback_report.py` |

## Bundle ID & canonical home

The macOS bundle identifier is `com.verluna.wingman` and the canonical repository home is `github.com/verluna/wingman`. Keeping `com.verluna.wingman` preserves macOS Microphone, System Audio, and Accessibility permissions across updates (changing the bundle ID resets those permissions and requires a migration step).

## Status

Early and opinionated. Used daily by its author. Speaker names work for Google Meet; Zoom and Teams readers are in calibration. See [docs/DESIGN-BRIEF.md](docs/DESIGN-BRIEF.md).

## License

[Apache-2.0](LICENSE).
