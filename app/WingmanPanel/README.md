# WingmanPanel

The Island. ⌥Space opens it; type a question, Enter; Esc hides it. Hidden from screen sharing.
Talks to the local Ask service (`wingmand/ask_service.py`) on `127.0.0.1:${WINGMAN_PORT:-8787}`.

```bash
swift build -c release && .build/release/WingmanPanel
.build/release/WingmanPanel --selftest-ask "a question"     # prints timings and exits
WINGMAN_ALLOW_CAPTURE=1 …                                     # dev only: allow screenshots
```
