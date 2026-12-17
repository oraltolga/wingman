#!/usr/bin/env python3
"""Wingman archiver: copy Granola notes + transcripts to a local store.

Granola deletes transcripts after a few days. This keeps a local copy.
Stdlib only. Idempotent: run it as often as you like.

Usage: archive_granola.py --profile <profile.json>
profile.json:
  {"name": "...", "store": "~/Library/Application Support/Wingman/<name>",
   "granola_key_file": "~/path/to/file.env", "granola_key_var": "GRANOLA_API_KEY",
   "owner_emails": ["me@example.com"], "lookback_days": 14}
"""
import argparse, json, os, sys, time, urllib.parse, urllib.request
from datetime import datetime, timedelta, timezone

API = "https://public-api.granola.ai/v1"

def load_key(path, var):
    if str(path).startswith("keychain:"):
        import subprocess
        r = subprocess.run(["security", "find-generic-password", "-s", str(path)[9:], "-a", "wingman", "-w"], capture_output=True, text=True)
        if r.returncode: sys.exit(f"keychain item {path} not found")
        return r.stdout.strip()
    for line in open(os.path.expanduser(path)):
        line = line.strip()
        if line.startswith(var + "="):
            return line.split("=", 1)[1].strip().strip('"').strip("'")
    sys.exit(f"key {var} not found in {path}")

def get(path, key, params=None, tries=4):
    url = API + path + ("?" + urllib.parse.urlencode(params) if params else "")
    for i in range(tries):
        try:
            req = urllib.request.Request(url, headers={"Authorization": "Bearer " + key})
            with urllib.request.urlopen(req, timeout=60) as r:
                return json.load(r)
        except urllib.error.HTTPError as e:
            if e.code in (429, 500, 502, 503) and i < tries - 1:
                time.sleep(2 ** i); continue
            if e.code == 404:
                return None
            raise
        except urllib.error.URLError:
            if i < tries - 1: time.sleep(2 ** i); continue
            raise

def list_notes(key, after):
    out, cur = [], None
    while True:
        p = {"page_size": 30, "created_after": after}
        if cur: p["cursor"] = cur
        j = get("/notes", key, p) or {}
        out += j.get("notes", [])
        if not j.get("hasMore"): return out
        cur = j["cursor"]

def transcript(key, nid):
    out, cur = [], None
    while True:
        j = get(f"/notes/{nid}/transcript", key, {"cursor": cur} if cur else None)
        if not j: return out
        out += j.get("transcript", [])
        if not j.get("hasMore"): return out
        cur = j["cursor"]

def mine(detail, emails):
    att = {(a.get("email") or "").lower() for a in (detail.get("attendees") or [])}
    owner = ((detail.get("owner") or {}).get("email") or "").lower()
    return bool(emails & (att | {owner}))

def main():
    ap = argparse.ArgumentParser(); ap.add_argument("--profile", required=True); a = ap.parse_args()
    prof = json.load(open(os.path.expanduser(a.profile)))
    store = os.path.expanduser(prof["store"]); mdir = os.path.join(store, "meetings")
    os.makedirs(mdir, exist_ok=True); os.chmod(store, 0o700)
    for f in os.listdir(mdir):                    # leftovers from an interrupted run
        if f.endswith(".tmp"): os.remove(os.path.join(mdir, f))
    key = load_key((prof.get("granola") or {}).get("key") or prof["granola_key_file"], prof.get("granola_key_var", "GRANOLA_API_KEY"))
    emails = {e.lower() for e in prof["owner_emails"]}
    after = (datetime.now(timezone.utc) - timedelta(days=prof.get("lookback_days", 14))).strftime("%Y-%m-%d")
    skip_path = os.path.join(store, "not-mine.json")
    skip = json.load(open(skip_path)) if os.path.exists(skip_path) else {}
    stats = {"listed": 0, "mine": 0, "new": 0, "updated": 0, "kept": 0, "no_transcript": 0, "errors": 0}
    for n in list_notes(key, after):
        stats["listed"] += 1
        if skip.get(n["id"]) == n.get("updated_at"):
            continue
        path = os.path.join(mdir, n["id"] + ".json")
        old = json.load(open(path)) if os.path.exists(path) else None
        if old and old["note"].get("updated_at") == n.get("updated_at") and old.get("transcript"):
            stats["kept"] += 1; continue
        try:
            d = get(f"/notes/{n['id']}", key)
            if not d: continue
            if not mine(d, emails):
                skip[n["id"]] = n.get("updated_at"); continue
            stats["mine"] += 1
            tr = transcript(key, n["id"])
            if old and old.get("transcript") and not tr:
                tr = old["transcript"]            # Granola deleted it: keep our copy
            if not tr: stats["no_transcript"] += 1
            rec = {"schema_version": 1, "archived_at": datetime.now(timezone.utc).isoformat(), "note": d, "transcript": tr}
            tmp = path + ".tmp"; json.dump(rec, open(tmp, "w")); os.replace(tmp, path)
            stats["updated" if old else "new"] += 1
        except Exception as e:
            stats["errors"] += 1; print(f"error {n['id']}: {e}", file=sys.stderr)
    json.dump(skip, open(skip_path, "w"))
    days = prof.get("retention_days")
    if days:   # delete local copies older than the retention period
        cutoff = (datetime.now(timezone.utc) - timedelta(days=int(days))).strftime("%Y-%m-%d")
        for f in os.listdir(mdir):
            if not f.endswith(".json"): continue
            rec = json.load(open(os.path.join(mdir, f))); n = rec.get("note", {})
            d = ((n.get("calendar_event") or {}).get("start_time") or n.get("created_at") or "9999")[:10]
            if d < cutoff: os.remove(os.path.join(mdir, f)); stats["pruned"] = stats.get("pruned", 0) + 1
    stats["ts"] = datetime.now(timezone.utc).isoformat()
    open(os.path.join(store, "archive-last-run.json"), "w").write(json.dumps(stats))
    print(json.dumps(stats))

if __name__ == "__main__":
    main()
