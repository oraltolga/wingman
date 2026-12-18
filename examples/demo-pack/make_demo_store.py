#!/usr/bin/env python3
"""Build a demo store with fictional data (Acme Robotics) so you can try Wingman without connecting anything.
Usage: python3 examples/demo-pack/make_demo_store.py   -> ~/.wingman-demo + examples/demo-pack/profile.json"""
import json, os, shutil
from datetime import datetime, timedelta, timezone
here = os.path.dirname(os.path.abspath(__file__)); store = os.path.expanduser("~/.wingman-demo")
shutil.rmtree(store, ignore_errors=True); os.makedirs(store + "/briefs"); os.makedirs(store + "/live")
b = json.load(open(here + "/brief.json")); start = datetime.now().astimezone() + timedelta(minutes=9)
b.update(event_id="demo_pilot_review", start=start.isoformat(timespec="seconds")); json.dump(b, open(store + "/briefs/demo_pilot_review.json", "w"), indent=1)
t = datetime.now(timezone.utc) - timedelta(minutes=12)
with open(store + "/live/" + (datetime.now() - timedelta(minutes=12)).strftime("%Y-%m-%d_%H%M%S") + ".jsonl", "w") as f:
    for i, x in enumerate(json.load(open(here + "/live.json"))):
        rec = {"speaker": x["speaker"], "text": x["text"], "ts": (t + timedelta(seconds=40 * i)).isoformat()}
        if x["name"]: rec["name"] = x["name"]
        f.write(json.dumps(rec) + "\n")
prof = {"name": "demo", "store": store, "user_name": "Jordan", "since": (datetime.now() - timedelta(days=60)).strftime("%Y-%m-%d"),
        "models": {"provider": "anthropic", "key_file": os.environ.get("WINGMAN_KEY_FILE", "~/.config/wingman/anthropic.env"), "key_var": "ANTHROPIC_API_KEY",
                   "parse": "claude-haiku-4-5-20251001", "answer": "claude-haiku-4-5-20251001", "deep": "claude-sonnet-5-5",
                   "embed": "local:sentence-transformers/paraphrase-multilingual-mpnet-base-v2"},
        "sources": {"fixtures": {"file": here + "/items.json"}, "wingman_live": {}}, "retention_days": 90}
json.dump(prof, open(here + "/profile.json", "w"), indent=1); print(store, here + "/profile.json")
