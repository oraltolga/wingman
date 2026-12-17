#!/usr/bin/env python3
"""G-B probe: is a Granola note (and its transcript) visible through the API while the meeting runs?
Usage: granola_live_probe.py --key-file F --key-var V --minutes 10 --out log.jsonl"""
import argparse, json, re, time, os
from datetime import datetime, timezone
import httpx
ap = argparse.ArgumentParser(); ap.add_argument("--key-file"); ap.add_argument("--key-var", default="GRANOLA_API_KEY")
ap.add_argument("--minutes", type=float, default=10); ap.add_argument("--interval", type=float, default=10); ap.add_argument("--out")
a = ap.parse_args()
key = next(l.split("=", 1)[1].strip().strip('"\'') for l in open(os.path.expanduser(a.key_file)) if l.startswith(a.key_var + "="))
c = httpx.Client(timeout=30, headers={"Authorization": "Bearer " + key}); API = "https://public-api.granola.ai/v1"
start = time.time(); known = None; out = open(a.out, "a")
while time.time() - start < a.minutes * 60:
    now = datetime.now(timezone.utc)
    notes = c.get(f"{API}/notes", params={"page_size": 10, "created_after": now.strftime("%Y-%m-%d")}).json().get("notes", [])
    if known is None: known = {n["id"] for n in notes}
    rec = {"t": now.isoformat(), "n_notes": len(notes), "new": []}
    for n in notes:
        if n["id"] in known: continue
        tr = c.get(f"{API}/notes/{n['id']}/transcript").json()
        lines = tr.get("transcript", []) if isinstance(tr, dict) else []
        last = lines[-1]["end_time"] if lines else None
        lag = (now - datetime.fromisoformat(last.replace("Z", "+00:00"))).total_seconds() if last else None
        rec["new"].append({"id": n["id"], "title": n.get("title"), "created_at": n.get("created_at"), "lines_page1": len(lines), "has_more": tr.get("hasMore") if isinstance(tr, dict) else None, "last_end": last, "lag_s": lag})
    out.write(json.dumps(rec) + "\n"); out.flush()
    time.sleep(a.interval)
