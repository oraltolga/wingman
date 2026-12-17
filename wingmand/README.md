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
