#!/usr/bin/env python3
"""Weekly Wingman report: helpful rate (👍/👎), the 👎 questions to fix, questions you were asked, model usage.
Usage: feedback_report.py --profile profile.json [--days 7]   (writes to profile["reports_dir"] or prints)"""
import argparse, json, os
from datetime import datetime, timedelta, timezone
from collections import Counter
ap = argparse.ArgumentParser(); ap.add_argument("--profile", required=True); ap.add_argument("--days", type=int, default=7); a = ap.parse_args()
p = json.load(open(os.path.expanduser(a.profile))); store = os.path.expanduser(p["store"])
since = (datetime.now(timezone.utc) - timedelta(days=a.days)).isoformat()
def rows(name):
    f = os.path.join(store, name)
    return [r for r in (json.loads(l) for l in open(f) if l.strip()) if r.get("ts", "") >= since] if os.path.exists(f) else []
fb = rows("feedback.jsonl"); us = rows("usage.jsonl"); ev = rows("events.jsonl")
evc = Counter(e.get("type") for e in ev)
fw = sorted(e["first_word_s"] for e in ev if e.get("type") == "answer" and e.get("first_word_s"))
p50 = fw[len(fw) // 2] if fw else None; p90 = fw[int(len(fw) * 0.9)] if fw else None
up = sum(1 for r in fb if r.get("helpful")); down = len(fb) - up
asked = sum(1 for r in fb if r.get("asked"))
by_model = Counter(); toks = {}
for r in us:
    by_model[r["model"]] += 1; t = toks.setdefault(r["model"], [0, 0]); t[0] += r["in"] + r.get("cache_read", 0) + r.get("cache_write", 0); t[1] += r["out"]
live = os.path.join(store, "live"); sessions = [f for f in os.listdir(live)] if os.path.isdir(live) else []
week = [f for f in sessions if f[:10] >= since[:10]]
lines = [f"# Wingman weekly report · {datetime.now().strftime('%Y-%m-%d')} (last {a.days} days)", "",
         "| Metric | Value |", "|---|---|",
         f"| Live sessions | {len(week)} |", f"| Ratings | {len(fb)} (👍 {up} · 👎 {down}) |",
         f"| Helpful rate | {round(100 * up / len(fb)) if fb else '—'}% |", f"| Rated answers to questions asked to you | {asked} |",
         f"| Model calls | {sum(by_model.values())} |", "", "## Live behaviour", "| Event | Count |", "|---|---|",
         f"| 'Asked you' opened the panel | {evc['asked_trigger']} |", f"| Question lines shown / taken | {evc['question_shown']} / {evc['question_taken']} |",
         f"| Topic pointers shown / opened | {evc['pointer_shown']} / {evc['pointer_opened']} |",
         f"| Answers (first words p50 / p90) | {evc['answer']} ({p50 if p50 is not None else '—'} s / {p90 if p90 is not None else '—'} s) |", "", "## Not helpful (fix these)"]
lines += [f"- “{r['q'][:120]}” ({r.get('depth')}) → {r.get('answer', '')[:160]!r}" for r in fb if not r.get("helpful")] or ["- none"]
lines += ["", "## Usage by model", "| Model | Calls | Tokens in | Tokens out |", "|---|---|---|---|"]
lines += [f"| {m} | {c} | {toks[m][0]:,} | {toks[m][1]:,} |" for m, c in by_model.most_common()]
out = "\n".join(lines) + "\n"
d = p.get("reports_dir")
if d:
    d = os.path.expanduser(d); os.makedirs(d, exist_ok=True); f = os.path.join(d, f"weekly-{datetime.now().strftime('%Y-%m-%d')}.md")
    open(f, "w").write(out); print(f)
else: print(out)
