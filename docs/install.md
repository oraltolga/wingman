# Install guide

Wingman requires macOS 14.4 or later and your own Claude API key.

## Option 1: One-step install (DMG)

1. Download `Wingman-0.1.0.dmg` from [GitHub Releases](https://github.com/verluna/wingman/releases).
2. Drag **Wingman.app** into `/Applications`.
3. Open **Wingman**. On first launch it automatically bootstraps the bundled local Python service in `~/Library/Application Support/Wingman/runtime` (installing `uv` if needed, ~30 s on first run) and opens the 6-step **Setup wizard** to add your Claude key, calendar, read-only sources, and permissions with no terminal commands.

> Tip: if the DMG is not yet notarized during pre-release testing, right-click `Wingman.app` -> **Open** once (or remove quarantine with `xattr -dr com.apple.quarantine /Applications/Wingman.app`).

## Option 2: Homebrew Cask

Once `v0.1.0` is published with the release DMG:

```bash
brew install --cask verluna/tap/wingman
```

The cask definition lives in [`packaging/homebrew/wingman.rb`](../packaging/homebrew/wingman.rb).

## Option 3: Build from source

About 20 minutes. You need: macOS 14.4 or later, Xcode command-line tools (`xcode-select --install`), [uv](https://docs.astral.sh/uv/), and a Claude API key.

### 1. Get the code and the service

```bash
git clone https://github.com/verluna/wingman ~/Projects/wingman && cd ~/Projects/wingman
uv sync                      # Python service; downloads the local embedding model on first run (~1 GB)
```

## 2. Write a profile

A profile is one JSON file: who you are, where the store is, which model, which sources. **It holds no secrets**, only paths to key files or Keychain items. Keep it outside this repo.

```bash
mkdir -p ~/.config/wingman/profiles
cp examples/profile.example.json ~/.config/wingman/profiles/work.json   # edit name, store, user_name
```

Put the Claude key in a 0600 file:

```bash
umask 077; echo 'ANTHROPIC_API_KEY=sk-ant-...' > ~/.config/wingman/anthropic.env
```

## 3. Build the index and start the service

```bash
.venv/bin/python wingmand/ask_service.py --profile ~/.config/wingman/profiles/work.json --refresh-once
bin/wingman-install-service --profile ~/.config/wingman/profiles/work.json --name work --port 8787
bin/wingman health                                     # items per source, errors
bin/wingman ask "what did we decide about the pilot?"
```

The service listens on `127.0.0.1` only. It refreshes every hour and checks connections every 15 minutes.

## 4. Build and start the app

```bash
cd app/WingmanPanel && scripts/make-app.sh             # -> ~/Applications/Wingman.app (+ widget if Xcode is installed)
cd ../.. && bin/wingman-install-service --panel        # start at login
```

Tip: create a self-signed code-signing certificate called **Wingman Local** in Keychain Access (Certificate Assistant → Create a Certificate → Code Signing). Then macOS keeps the microphone and audio permissions across rebuilds. Without it the app is signed ad hoc.

The app lists its profiles in `~/.config/wingman/listen.json`:

```json
{"user_name": "Jordan",
 "profiles": [{"name": "work", "port": 8787, "store": "~/Library/Application Support/Wingman/work"},
              {"name": "personal", "port": 8788, "store": "~/Library/Application Support/Wingman/personal"}]}
```

## 5. Permissions (first run)

| Permission | Why | When |
|---|---|---|
| Microphone | Your side of the meeting | First listen |
| System audio recording | The other side (Core Audio tap) | First listen |
| Accessibility | Speaker names from Meet / Zoom / Teams | First call with names |

Audio is transcribed on-device and never stored.

## 6. Connect your tools

Open **Wingman menu → Settings → Connections**, or follow the [Connections guide](connections.md).

## Two profiles (work and personal)

Run one service per profile, on its own port, store and key:

```bash
bin/wingman-install-service --profile ~/.config/wingman/profiles/personal.json --name personal --port 8788
```

The app picks the profile whose calendar owns the next meeting. Nothing is shared between the two stores.

## Uninstall

```bash
bin/wingman-install-service --uninstall --name work
bin/wingman-install-service --uninstall --panel
rm -rf ~/Applications/Wingman.app "~/Library/Application Support/Wingman"
```

## Building a signed & notarized DMG (maintainers)

`make-app.sh` bundles the Python service and `bootstrap-service.sh` inside `Wingman.app/Contents/Resources/service/`. To build a distributable DMG:

```bash
cd app/WingmanPanel
./scripts/make-dmg.sh                                          # local / ad-hoc DMG in dist/
SIGN_ID="Developer ID Application: Your Name (TEAMID)" \
NOTARY_PROFILE="wingman-notary" \
./scripts/make-dmg.sh                                          # signed + notarized DMG
```

Store notarization credentials once with `xcrun notarytool store-credentials "wingman-notary"`.

## Troubleshooting

| Symptom | Check |
|---|---|
| Ask says "service offline" | `bin/wingman health`; logs in `~/Library/Logs/Wingman/` |
| A source shows "needs attention" | Settings → Connections → Test; usually an expired token |
| No speaker names | System Settings → Privacy → Accessibility → Wingman on |
| Service slow after restart | Normal for ~40 s while the embedding model loads |
