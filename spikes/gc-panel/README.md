# G-C spike: panel

A floating panel hidden from screen sharing, opened with a global hotkey, with streamed text in a fixed-size pane.

Run: `swift build -c release && .build/release/GCPanel` (toggle with ⌥Space) · self-test: `.build/release/GCPanel --selftest`

## Result (2026-12-16, macOS 27.2.1)
| Check | Result | Pass |
|---|---|---|
| Hidden from capture | `kCGWindowSharingState = 0`; `screencapture -l <id>` → "could not create image"; a region screenshot shows only the content behind the panel | ✅ |
| On screen meanwhile | `kCGWindowIsOnscreen = true` | ✅ |
| Fixed pane during stream | 1 layout size across 50 samples while text streamed | ✅ |
| Motion ≤ 150 ms | 20 toggles: p50 119 ms, max 130 ms | ✅ |
| Global hotkey | registered (Carbon `RegisterEventHotKey`, no Accessibility permission needed) | ✅ registered · manual 10/10 presses passed |
| Real meeting share | panel not visible to others in a live share (manual check) | ✅ |
