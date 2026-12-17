# WingmanWidget

macOS desktop widget (WidgetKit) for Wingman: the day at a glance.

- **Next** meeting title and "in N min".
- Its one-line purpose (from the brief, when the brief is ready).
- The rest of today's meetings with `brief ready` or `at HH:MM` (when the brief will be built).

Sizes: small, medium, large. Design: `docs/design/before-meeting.html` → "Desktop widget".

## Data: the widget calls the Ask service directly

The widget extension reads `GET /today` from the local Ask service (`wingmand`, `http://127.0.0.1:8787`).
If `/today` is not there (older service), it falls back to `GET /brief` and shows only that meeting.
If the service does not answer, the widget shows "Ask service not running".

Why not an App Group snapshot: WidgetKit extensions must be sandboxed. A sandbox with
`com.apple.security.network.client` can open loopback HTTP, so no shared container is needed.
App Group containers on macOS want a team-ID prefix or a provisioning profile, and a locally
signed (not notarized) app has neither. Direct HTTP is the simpler path and it works with the
"Wingman Local" signature (checked on macOS 14+ with `pluginkit` and the widget gallery).

Refresh: the timeline has one entry per minute for an hour (so "in N min" stays right) and asks
WidgetKit for new data after 10 min (5 min when the service is down). WidgetKit can delay reloads.

`/today` returns `{"meetings": [{id, title, start, end, attendees, brief_ready, purpose, brief_at}], "lead_min"}`
for the rest of the local day. `brief_at` is `start - brief_lead_min`, or `null` for meetings below `brief_min_people`.

## Build

`app/WingmanPanel/scripts/make-app.sh` builds this target with `xcodebuild` (no signing), copies
`WingmanWidget.appex` to `Wingman.app/Contents/PlugIns/`, signs the extension with
`WingmanWidget.entitlements`, signs the app, and registers both (`lsregister`, `pluginkit -a`).
`SKIP_WIDGET=1` builds the app without the widget.

The Xcode project is generated from `project.yml`. After you change `project.yml` or add files:

    brew install xcodegen   # once
    cd app/WingmanWidget && xcodegen generate

Check: `pluginkit -m -p com.apple.widgetkit-extension | grep wingman`.
Add it: right-click the desktop → Edit Widgets… → search "Wingman" → drag a size to the desktop.
