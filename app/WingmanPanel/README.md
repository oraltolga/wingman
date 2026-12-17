# Wingman.app (panel)

The Island. **⌥Space** opens it (falls back to ⌃⌥Space if taken); type a question, Enter; **⌃⌥→** moves it to the next screen; Esc hides it. Hidden from screen sharing. Menu bar item: Open · Show on (Follow mouse / a pinned screen) · service status · Quit.
Talks to the local Ask service (`wingmand/ask_service.py`) on `127.0.0.1:${WINGMAN_PORT:-8787}`.

```bash
scripts/make-app.sh                       # builds ~/Applications/Wingman.app (DEST=… to change)
.build/release/WingmanPanel --selftest-ask "a question" [--depth brief|say|deep]
WINGMAN_ALLOW_CAPTURE=1 …                 # dev only: allow screenshots
```
Icons: put `assets/Wingman.icns` and `assets/MenuBarIcon.png` (+ `@2x`) before running `make-app.sh`.
