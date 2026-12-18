# Contributing

Thanks for helping. Wingman is small on purpose.

- **Issues first** for anything bigger than a fix. Say what problem it solves in a real meeting.
- **No real data** in issues, tests, screenshots or fixtures. Use the [demo pack](examples/demo-pack/) (Acme Robotics) or add fictional items to it.
- **Read-only.** No feature may write to an external system.
- **Local first.** Audio stays on the Mac. New sources send only what a question needs.
- **Keep it simple.** One file per concern; stdlib or an existing dependency before a new one.

## Dev loop

```bash
uv sync
python3 examples/demo-pack/make_demo_store.py
.venv/bin/python wingmand/ask_service.py --profile examples/demo-pack/profile.json --port 8799
cd app/WingmanPanel && swift build -c release && WINGMAN_PORT=8799 .build/release/WingmanPanel --demo-tour
```

UI states without a meeting: `--demo-phase listening|ghost|asked|landed|brief|settings`.

## Adding a source

1. A `src_<name>(prof, cfg, since)` function in `wingmand/ask_service.py` that returns items (`id, source, date, title, text, people, url`).
2. Register it in `SOURCES` and add a `CONNECTORS` entry (label, fields, help) plus a check in `check_connection`.
3. A section in [docs/connections.md](docs/connections.md).
