# Wingman.app (panel)

The Island. **⌥Space** opens it (falls back to ⌃⌥Space if taken); it opens on the screen under the mouse; pressing it while the panel is on another screen moves it to the mouse; type a question, Enter; Esc hides it. Hidden from screen sharing. Menu bar item: Open · Show on (Follow mouse / a pinned screen) · service status · Quit.
Talks to the local Ask service (`wingmand/ask_service.py`) on `127.0.0.1:${WINGMAN_PORT:-8787}`.

```bash
scripts/make-app.sh                       # builds ~/Applications/Wingman.app (DEST=… to change)
.build/release/WingmanPanel --selftest-ask "a question" [--depth brief|say|deep]
WINGMAN_ALLOW_CAPTURE=1 …                 # dev only: allow screenshots
```
Icons: put `assets/Wingman.icns` and `assets/MenuBarIcon.png` (+ `@2x`) before running `make-app.sh`.

## Signing
`make-app.sh` signs with a local identity named `Wingman Local` when it exists (so macOS keeps mic / system-audio permissions across rebuilds), otherwise ad-hoc. Create one once with openssl (codeSigning EKU) and `security import … -T /usr/bin/codesign`, or set `SIGN_ID` to your own identity.
