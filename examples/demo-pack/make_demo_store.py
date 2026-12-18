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
# a fictional day: standup (done, with a recap and actions), lunch (1 person), the brief's meeting in 9 min, two more later
base = datetime.now().astimezone()
json.dump({"base": base.isoformat(), "events": [
    {"id": "demo_standup", "title": "Team standup", "offset_min": -150, "duration_min": 15, "people": ["Jordan", "Maya Chen", "Alex Romero", "Sam Iyer"]},
    {"id": "demo_pilot_review", "title": b["title"], "offset_min": 9, "duration_min": 45, "people": ["Jordan", "Maya Chen", "Alex Romero", "Jon Park", "Sam Iyer", "Lea Weber"]},
    {"id": "demo_lunch", "title": "Lunch", "offset_min": 70, "duration_min": 60, "people": []},
    {"id": "demo_design", "title": "Design review · onboarding", "offset_min": 180, "duration_min": 30, "people": ["Jordan", "Sam Iyer", "Maya Chen"]},
    {"id": "demo_partner", "title": "Partner sync", "offset_min": 260, "duration_min": 30, "people": ["Jordan", "Jon Park"]}]}, open(store + "/demo-events.json", "w"), indent=1)
os.makedirs(store + "/recaps", exist_ok=True); rs = base - timedelta(minutes=150)
json.dump({"title": "Team standup", "event_id": "demo_standup", "summary": ["Pilot data flows from tomorrow."], "decisions": ["Start the pilot with the onboarding play."],
           "my_actions": [{"action": "Send Maya the tagging plan", "due": "Fri", "draft": "Hi Maya, here is the tagging plan with the baseline proposal. Happy to walk through it on Monday."},
                          {"action": "Propose the active-user definition", "due": "Mon", "draft": "Proposal: an active user acts in the workspace at least once per week (send, enrol or log)."}],
           "others_actions": [{"who": "Sam Iyer", "action": "Send the legal review request"}], "questions_to_me": []},
          open(store + "/recaps/" + rs.strftime("%Y-%m-%d_%H%M%S") + ".json", "w"), indent=1)
ys = base - timedelta(days=1, hours=2)
json.dump({"title": "Pilot kickoff", "summary": [], "decisions": [], "my_actions": [{"action": "Book the read-out slot", "due": "", "draft": "Booking the read-out for the last week of March."}], "others_actions": []},
          open(store + "/recaps/" + ys.strftime("%Y-%m-%d_%H%M%S") + ".json", "w"), indent=1)
prof = {"name": "demo", "calendar": {"demo_events": store + "/demo-events.json"}, "brief_min_people": 2, "store": store, "user_name": "Jordan", "since": (datetime.now() - timedelta(days=60)).strftime("%Y-%m-%d"),
        "models": {"provider": "anthropic", "key_file": os.environ.get("WINGMAN_KEY_FILE", "~/.config/wingman/anthropic.env"), "key_var": "ANTHROPIC_API_KEY",
                   "parse": "claude-haiku-4-5-20251001", "answer": "claude-haiku-4-5-20251001", "deep": "claude-sonnet-5-5",
                   "embed": "local:sentence-transformers/paraphrase-multilingual-mpnet-base-v2"},
        "sources": {"fixtures": {"file": here + "/items.json"}, "wingman_live": {}}, "retention_days": 90}
json.dump(prof, open(here + "/profile.json", "w"), indent=1); print(store, here + "/profile.json")
