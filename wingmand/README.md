# wingmand

Background pieces of Wingman. Each reads a **profile** file (no secrets in it; it points to a key file).

## archive_granola.py
Copies your Granola notes + transcripts to a local store, because Granola deletes transcripts after a few days. Stdlib only, idempotent, atomic writes.

```bash
python3 wingmand/archive_granola.py --profile path/to/profile.json
```
Profile:
```json
{"name": "work", "store": "~/Library/Application Support/Wingman/work",
 "granola_key_file": "~/granola.env", "granola_key_var": "GRANOLA_API_KEY",
 "owner_emails": ["you@example.com"], "lookback_days": 14}
```
Run hourly with launchd (`StartInterval` 3600). Output: `<store>/meetings/<note_id>.json` + `<store>/archive-last-run.json`.

## ask_service.py
Local index + question answering over your work memory. Sources (each optional): `granola_archive`, `slack`, `jira`, `gitlab`. Runs on `127.0.0.1` only.

```bash
uv sync
.venv/bin/python wingmand/ask_service.py --profile profile.json --refresh-once   # build/refresh the index
.venv/bin/python wingmand/ask_service.py --profile profile.json                   # serve on 127.0.0.1:8787
bin/wingman ask "what did we decide about X?"
bin/wingman health
```
Profile adds `user_name`, `since`, `models` (`base_url`, `key_file`, `key_var`, `embed`, `parse`, `answer`) and `sources` (see `ask_service.py` docstring). Index: SQLite in the store. Only new or changed items are embedded.
