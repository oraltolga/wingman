#!/usr/bin/env python3
"""Self-contained smoke test for Wingman's demo pack (Acme Robotics).

Modes:
  python3 tests/smoke_test.py --fast         # BM25-only (no 1 GB embedding download; CI-friendly)
  python3 tests/smoke_test.py                # Full local embeddings + HTTP /health, /connections, /brief
  python3 tests/smoke_test.py --live-claude  # Also calls POST /ask against your Claude API key
"""
import argparse
import json
import os
import shutil
import socket
import subprocess
import sys
import tempfile
import time
import urllib.request
from datetime import datetime, timedelta
from pathlib import Path
from unittest import mock

import numpy as np

REPO = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(REPO / "wingmand"))
import ask_service as svc  # noqa: E402

QUERIES = [
    ("When is the pilot read-out planned?", ["Pilot planning", "Jira PIL-42", "Slack #gtm"]),
    ("What is the holdout percentage for the pilot?", ["Maya / Jordan 1:1"]),
    ("What did we decide about the onboarding form?", ["Design review"]),
]


def free_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


def build_temp_store(store: Path, fast: bool = False) -> Path:
    demo = REPO / "examples/demo-pack"
    (store / "briefs").mkdir(parents=True, exist_ok=True)
    (store / "live").mkdir(parents=True, exist_ok=True)
    key_file = os.environ.get("WINGMAN_KEY_FILE", "~/.config/wingman/anthropic.env")
    if fast and not Path(key_file).expanduser().exists():
        dummy_env = store / "dummy.env"
        dummy_env.write_text("ANTHROPIC_API_KEY=smoke-test-unused\n")
        key_file = str(dummy_env)
    brief = json.loads((demo / "brief.json").read_text())
    start = datetime.now().astimezone() + timedelta(minutes=9)
    brief.update(event_id="demo_pilot_review", start=start.isoformat(timespec="seconds"))
    (store / "briefs/demo_pilot_review.json").write_text(json.dumps(brief, indent=1))
    base = datetime.now().astimezone()
    events = {
        "base": base.isoformat(),
        "events": [
            {
                "id": "demo_pilot_review",
                "title": brief["title"],
                "offset_min": 9,
                "duration_min": 45,
                "people": ["Jordan", "Maya Chen", "Alex Romero", "Jon Park", "Sam Iyer"],
            }
        ],
    }
    (store / "demo-events.json").write_text(json.dumps(events, indent=1))
    profile = {
        "name": "smoke",
        "store": str(store),
        "user_name": "Jordan",
        "since": (datetime.now() - timedelta(days=60)).strftime("%Y-%m-%d"),
        "brief_min_people": 2,
        "calendar": {"demo_events": str(store / "demo-events.json")},
        "models": {
            "provider": "anthropic",
            "key_file": key_file,
            "key_var": "ANTHROPIC_API_KEY",
            "parse": "claude-haiku-4-5-20251001",
            "answer": "claude-haiku-4-5-20251001",
            "deep": "claude-sonnet-5-5",
            "embed": "local:sentence-transformers/paraphrase-multilingual-mpnet-base-v2",
        },
        "sources": {"fixtures": {"file": str(demo / "items.json")}},
        "retention_days": 90,
    }
    profile_path = store / "profile.json"
    profile_path.write_text(json.dumps(profile, indent=1))
    return profile_path


def wait_json(url: str, timeout: float = 60.0):
    deadline = time.time() + timeout
    while time.time() < deadline:
        try:
            with urllib.request.urlopen(url, timeout=3) as r:
                if r.status == 200:
                    return json.loads(r.read().decode())
        except Exception:
            pass
        time.sleep(0.5)
    raise RuntimeError(f"Timed out waiting for {url}")


def test_retrieval(profile_path: Path, fast: bool):
    prof = svc.Profile(str(profile_path))
    ix = svc.Index(prof)

    def zero_embed(self, texts, query=False):
        return np.zeros((len(texts), 384), dtype=np.float32)

    def noop_llm(*args, **kwargs):
        return json.dumps({"intent": "other", "search": ""})

    if fast:
        with mock.patch.object(svc.Index, "embed", zero_embed), mock.patch.object(svc, "llm", noop_llm):
            ix.refresh()
            assert len(ix.items) >= 6, f"Expected >= 6 indexed items, got {len(ix.items)}"
            for q, expected in QUERIES:
                pq, hits, found, _ = svc.retrieve(ix, q)
                assert found, f"Query {q!r} returned found=False"
                titles = [h.get("title", "") for h in hits[:5]]
                assert any(any(exp.lower() in t.lower() for t in titles) for exp in expected), (
                    f"Query {q!r} missed {expected}; got {titles}"
                )
                print(f"OK [BM25] {q!r} -> {titles[:3]}")
    else:
        ix.refresh()
        assert len(ix.items) >= 6, f"Expected >= 6 indexed items, got {len(ix.items)}"
        with mock.patch.object(svc, "llm", noop_llm):
            for q, expected in QUERIES:
                pq, hits, found, _ = svc.retrieve(ix, q)
                assert found, f"Query {q!r} returned found=False"
                titles = [h.get("title", "") for h in hits[:5]]
                assert any(any(exp.lower() in t.lower() for t in titles) for exp in expected), (
                    f"Query {q!r} missed {expected}; got {titles}"
                )
                print(f"OK [local embeddings] {q!r} -> {titles[:3]}")


def test_http_endpoints(profile_path: Path, live_claude: bool):
    port = free_port()
    proc = subprocess.Popen(
        [sys.executable, str(REPO / "wingmand/ask_service.py"), "--profile", str(profile_path), "--port", str(port)],
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )
    try:
        health = wait_json(f"http://127.0.0.1:{port}/health", timeout=60)
        assert health.get("items", 0) >= 6, f"Unexpected /health items: {health}"
        assert not health.get("errors"), f"Unexpected /health errors: {health['errors']}"
        print(f"OK [HTTP /health] items={health['items']} errors=0")

        conns = wait_json(f"http://127.0.0.1:{port}/connections", timeout=10)
        cids = {c["id"] for c in conns.get("connections", [])}
        for req in ("anthropic", "calendar_ical", "slack"):
            assert req in cids, f"Missing connector {req!r} in /connections"
        print(f"OK [HTTP /connections] {len(cids)} connectors registered")

        brief = wait_json(f"http://127.0.0.1:{port}/brief", timeout=10)
        title = brief.get("title") or (brief.get("brief") or {}).get("title") or ""
        assert "Pilot planning review" in title, f"Unexpected /brief payload: {brief}"
        print(f"OK [HTTP /brief] title={title!r}")

        if live_claude:
            for q, expected in QUERIES:
                payload = json.dumps({"q": q, "depth": "brief", "live": False}).encode()
                req = urllib.request.Request(
                    f"http://127.0.0.1:{port}/ask",
                    data=payload,
                    headers={"Content-Type": "application/json"},
                )
                with urllib.request.urlopen(req, timeout=45) as resp:
                    raw = resp.read()
                parts = raw.split(b"\x1d")
                head = json.loads(parts[1].decode())
                text = parts[2].split(b"\x1e")[0].decode().strip()
                titles = [s.get("title", "") for s in head.get("sources", [])]
                assert text, f"Empty /ask answer for {q!r}"
                assert any(any(exp.lower() in t.lower() for t in titles) for exp in expected), (
                    f"/ask {q!r} missed {expected}; got {titles}"
                )
                print(f"OK [HTTP /ask live] {q!r} -> {titles[:3]} ({len(text)} chars)")
    finally:
        proc.terminate()
        try:
            proc.wait(timeout=5)
        except subprocess.TimeoutExpired:
            proc.kill()


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--fast", action="store_true", help="Run BM25-only retrieval without downloading embedding models")
    p.add_argument("--live-claude", action="store_true", help="Also run POST /ask against configured Claude API key")
    args = p.parse_args()

    tmp = Path(tempfile.mkdtemp(prefix="wingman-smoke-"))
    try:
        profile_path = build_temp_store(tmp, fast=args.fast)
        test_retrieval(profile_path, fast=args.fast)
        if not args.fast:
            test_http_endpoints(profile_path, live_claude=args.live_claude)
        print("SMOKE_TEST_PASSED")
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    main()
