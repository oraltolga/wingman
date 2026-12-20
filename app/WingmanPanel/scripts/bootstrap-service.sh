#!/usr/bin/env bash
# Bootstrap and run the bundled Wingman Python service inside a writable runtime directory.
# Keeps Wingman.app read-only and valid under macOS code signing.
set -euo pipefail

SERVICE_DIR="$(cd "$(dirname "$0")" && pwd)"
PORT="8787"
PROFILE="$HOME/.config/wingman/profiles/default.json"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --port) PORT="$2"; shift 2 ;;
    --profile) PROFILE="$2"; shift 2 ;;
    *) echo "Unknown argument: $1" >&2; exit 2 ;;
  esac
done

CONFIG_DIR="$HOME/.config/wingman"
PROFILES_DIR="$CONFIG_DIR/profiles"
STORE_DIR="$HOME/Library/Application Support/Wingman/default"
RUNTIME_DIR="$HOME/Library/Application Support/Wingman/runtime"
LOG_DIR="$HOME/Library/Logs/Wingman"

mkdir -p "$PROFILES_DIR" "$STORE_DIR" "$RUNTIME_DIR" "$LOG_DIR"

if [[ ! -f "$PROFILE" ]]; then
  /usr/bin/python3 - "$SERVICE_DIR/profile.example.json" "$PROFILE" "$STORE_DIR" <<'PY'
import json, sys
src, dst, store = sys.argv[1], sys.argv[2], sys.argv[3]
with open(src, "r", encoding="utf-8") as f:
    cfg = json.load(f)
cfg["name"] = "default"
cfg["store"] = store
cfg["user_name"] = ""
cfg["user_role"] = ""
cfg["calendar"] = {}
cfg["sources"] = {"wingman_live": {}}
with open(dst, "w", encoding="utf-8") as f:
    json.dump(cfg, f, indent=2)
PY
fi

LISTEN_CFG="$CONFIG_DIR/listen.json"
if [[ ! -f "$LISTEN_CFG" ]]; then
  /usr/bin/python3 - "$LISTEN_CFG" "$PORT" "$STORE_DIR" <<'PY'
import json, sys
dst, port, store = sys.argv[1], int(sys.argv[2]), sys.argv[3]
data = {
    "user_name": "",
    "store": store,
    "profiles": [{"name": "default", "port": port, "store": store}],
}
with open(dst, "w", encoding="utf-8") as f:
    json.dump(data, f, indent=2)
PY
fi

find_uv() {
  if command -v uv >/dev/null 2>&1; then command -v uv; return 0; fi
  for c in /opt/homebrew/bin/uv /usr/local/bin/uv "$HOME/.local/bin/uv" "$HOME/.cargo/bin/uv"; do
    if [[ -x "$c" ]]; then echo "$c"; return 0; fi
  done
  return 1
}

UV_BIN="$(find_uv || true)"
if [[ -z "$UV_BIN" ]]; then
  echo "Installing uv..." >&2
  curl -LsSf https://astral.sh/uv/install.sh | sh
  UV_BIN="$HOME/.local/bin/uv"
fi

if [[ ! -x "$UV_BIN" ]]; then
  echo "Failed to locate or install uv." >&2
  exit 1
fi

sync_file_if_changed() {
  local src="$1" dst="$2"
  if [[ ! -f "$dst" ]] || [[ "$(shasum -a 256 "$src" | awk '{print $1}')" != "$(shasum -a 256 "$dst" | awk '{print $1}')" ]]; then
    cp "$src" "$dst"
    return 0
  fi
  return 1
}

CHANGED=0
sync_file_if_changed "$SERVICE_DIR/pyproject.toml" "$RUNTIME_DIR/pyproject.toml" && CHANGED=1 || true
sync_file_if_changed "$SERVICE_DIR/uv.lock" "$RUNTIME_DIR/uv.lock" && CHANGED=1 || true

if [[ "$CHANGED" -eq 1 ]] || [[ ! -x "$RUNTIME_DIR/.venv/bin/python" ]]; then
  echo "Syncing Python environment in $RUNTIME_DIR..." >&2
  (cd "$RUNTIME_DIR" && "$UV_BIN" sync --frozen --no-dev)
fi

exec "$RUNTIME_DIR/.venv/bin/python" "$SERVICE_DIR/wingmand/ask_service.py" --profile "$PROFILE" --port "$PORT"
