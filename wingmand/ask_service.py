#!/usr/bin/env python3
"""Wingman Ask service: local index over your work memory + question answering.

Sources (each optional, configured in the profile):
  granola_archive  - the local store written by archive_granola.py
  slack            - your messages + mentions + full history of listed channels
  jira             - issues you are assignee / reporter / watcher of
  gitlab           - merge requests you authored (via the `glab` CLI)

Runs a local HTTP server on 127.0.0.1 only:
  POST /ask   {"q": "..."}  -> streamed text answer, then a JSON footer line
  GET  /health              -> index size, last refresh, per-source counts
Re-indexes every `refresh_minutes`. Only new or changed items are embedded.
"""
import argparse, base64, urllib.parse, shutil, hashlib, json, math, os, re, sqlite3, subprocess, sys, threading, time
from collections import Counter
from datetime import date, datetime, timedelta, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import httpx, numpy as np

# ---------- profile + secrets ----------
def keychain_get(name):
    r = subprocess.run(["security", "find-generic-password", "-s", name, "-a", "wingman", "-w"], capture_output=True, text=True)
    if r.returncode != 0: raise SystemExit(f"keychain item {name} not found")
    return r.stdout.strip()

def keychain_set(name, value):
    subprocess.run(["security", "delete-generic-password", "-s", name, "-a", "wingman"], capture_output=True)
    r = subprocess.run(["security", "add-generic-password", "-s", name, "-a", "wingman", "-w", value, "-U"], capture_output=True, text=True)
    if r.returncode != 0: raise RuntimeError(r.stderr.strip()[:120])

def read_var(path, var):
    if str(path).startswith("keychain:"): return keychain_get(str(path)[9:])
    for line in open(os.path.expanduser(path), errors="ignore"):
        m = re.match(rf'\s*(?:export\s+)?{re.escape(var)}=(.*)', line)
        if m: return m.group(1).strip().strip('"').strip("'")
    raise SystemExit(f"{var} not found in {path}")

def json_path(path, dotted):
    obj = json.load(open(os.path.expanduser(path)))
    for k in dotted.split("."): obj = obj[k]
    return obj

class Profile:
    def __init__(self, path):
        self.p = json.load(open(os.path.expanduser(path)))
        self.store = os.path.expanduser(self.p["store"]); os.makedirs(self.store, exist_ok=True)
        m = self.p["models"]
        self.provider = m.get("provider", "anthropic")
        self.key = read_var(m["key_file"], m["key_var"])
        self.base = m.get("base_url", "https://api.anthropic.com/v1")
        hdr = ({"x-api-key": self.key, "anthropic-version": "2023-06-01"} if self.provider == "anthropic" else {"Authorization": "Bearer " + self.key})
        self.http = httpx.Client(timeout=120, headers=hdr, limits=httpx.Limits(max_keepalive_connections=8, keepalive_expiry=300))
        self.embed_model, self.parse_model, self.answer_model = m["embed"], m["parse"], m["answer"]
        self.deep_model = m.get("deep", m["answer"])
        self.user = self.p.get("user_name", "the user")
        self.since = self.p.get("since", (date.today() - timedelta(days=60)).isoformat())

# ---------- sources ----------
def src_granola(prof, cfg, since):
    mdir = os.path.join(prof.store, "meetings"); out = []
    for f in sorted(os.listdir(mdir)) if os.path.isdir(mdir) else []:
        if not f.endswith(".json"): continue
        rec = json.load(open(os.path.join(mdir, f))); n = rec["note"]
        d = ((n.get("calendar_event") or {}).get("start_time") or n.get("created_at") or "")[:10]
        att = [a.get("name") or a.get("email") or "" for a in (n.get("attendees") or [])]
        head = f'{n.get("title")} ({d}; {", ".join(a for a in att[:8] if a)})'
        base = dict(source="meeting", date=d, title=n.get("title") or "", group=n["id"], people=" ".join(att).lower(), n_people=len(att), url=n.get("web_url"))
        for k, part in enumerate(re.split(r"\n(?=#+ )", n.get("summary_markdown") or "")):
            if part.strip(): out.append(dict(base, id=f'{n["id"]}:s{k}', head=head, text=part.strip()[:1500]))
        L = rec.get("transcript") or []
        for s in range(0, len(L), 7):
            seg = L[s:s + 10]
            txt = "\n".join((prof.user if l["speaker"].get("attribution") == "me" else (l["speaker"].get("name") or "Speaker")) + ": " + l["text"] for l in seg)
            out.append(dict(base, id=f'{n["id"]}:t{s}', head=head, text=txt[:2500]))
    return out

def slack_client(cfg):
    """Slack: a user token (xoxp, from your own Slack app) or browser session tokens (xoxc + d cookie)."""
    if cfg.get("token"):   # e.g. "keychain:wingman.work.slack"
        tok = read_var(cfg["token"], "SLACK_TOKEN") if not str(cfg["token"]).startswith("xox") else cfg["token"]
        return tok, httpx.Client(timeout=40, headers={"Authorization": "Bearer " + tok}), "https://slack.com/api/"
    tok = json_path(cfg["token_file"], cfg["xoxc_path"]); cookie = json_path(cfg["token_file"], cfg["xoxd_path"])
    return tok, httpx.Client(timeout=40, cookies={"d": cookie}, headers={"User-Agent": "Mozilla/5.0"}), f'https://{cfg["workspace"]}/api/'

def src_slack(prof, cfg, since):
    tok, c, api = slack_client(cfg)
    def call(m, **kw):
        for i in range(4):
            j = c.post(api + m, data={"token": tok, **kw}).json()
            if j.get("error") == "ratelimited": time.sleep(2 + 2 * i); continue
            return j
        return {}
    me = call("auth.test")["user_id"]; users = {}; cur = ""
    while True:
        j = call("users.list", limit=1000, cursor=cur)
        users.update({u["id"]: u.get("real_name") or u.get("name") for u in j.get("members", [])})
        cur = (j.get("response_metadata") or {}).get("next_cursor")
        if not cur: break
    oldest = str(datetime.fromisoformat(since).replace(tzinfo=timezone.utc).timestamp()); out = []
    def add(ch_id, ch_name, m, thread):
        txt = "\n".join(f'{users.get(t.get("user"), t.get("user"))}: {t.get("text","")[:800]}' for t in thread)[:3000]
        if len(txt.split()) < 6: return
        d = datetime.fromtimestamp(float(m["ts"]), tz=timezone.utc).strftime("%Y-%m-%d")
        out.append(dict(id=f'slack:{ch_id}:{m["ts"]}', source="slack", date=d, title=f"Slack #{ch_name}", head=f"Slack #{ch_name} ({d})", text=txt,
                        group=f'{ch_id}:{m.get("thread_ts", m["ts"])}', people=" ".join({(users.get(t.get("user")) or "").lower() for t in thread}), n_people=0,
                        url=f'https://{cfg.get("workspace", "app.slack.com")}/archives/{ch_id}/p{m["ts"].replace(".", "")}'))
    for ch in cfg.get("channels", []):
        name = (call("conversations.info", channel=ch).get("channel") or {}).get("name", ch); cur = ""
        while True:
            j = call("conversations.history", channel=ch, oldest=oldest, limit=200, cursor=cur)
            for m in j.get("messages", []):
                if m.get("subtype") in ("channel_join", "channel_leave"): continue
                th = [m] + (call("conversations.replies", channel=ch, ts=m["ts"], limit=200).get("messages", [])[1:] if m.get("reply_count") else [])
                add(ch, name, m, th)
            cur = (j.get("response_metadata") or {}).get("next_cursor")
            if not cur or not j.get("ok"): break
    for q in (f"from:<@{me}> after:{since}", f"<@{me}> after:{since}"):
        for page in range(1, 11):
            j = call("search.messages", query=q, count=100, page=page, sort="timestamp"); ms = j.get("messages", {})
            for x in ms.get("matches", []):
                ch = x.get("channel", {}); add(ch.get("id"), ch.get("name") or "DM", x, [x])
            if page >= (ms.get("paging") or {}).get("pages", 0): break
    return out

def adf(n):
    if isinstance(n, dict): return (n.get("text") or "") + " ".join(adf(c) for c in n.get("content", []))
    if isinstance(n, list): return " ".join(adf(c) for c in n)
    return ""

def jira_auth(cfg):
    email = cfg.get("email") or read_var(cfg["cred_file"], cfg["email_var"])
    token = read_var(cfg["token"], "JIRA_TOKEN") if cfg.get("token") else read_var(cfg["cred_file"], cfg["token_var"])
    return base64.b64encode(f"{email}:{token}".encode()).decode()

def src_jira(prof, cfg, since):
    auth = jira_auth(cfg)
    h = {"Authorization": "Basic " + auth, "Accept": "application/json", "Content-Type": "application/json"}; out = []; tok = None
    while True:
        body = {"jql": f'(assignee = currentUser() OR reporter = currentUser() OR watcher = currentUser()) AND updated >= "{since}" ORDER BY updated DESC',
                "fields": ["summary", "status", "description", "updated", "assignee", "comment"], "maxResults": 100}
        if tok: body["nextPageToken"] = tok
        j = httpx.post(f'https://{cfg["site"]}/rest/api/3/search/jql', headers=h, json=body, timeout=60).json()
        for it in j.get("issues", []):
            f = it["fields"]; com = (f.get("comment") or {}).get("comments", [])[-4:]
            txt = f'{it["key"]} {f["summary"]} [status: {f["status"]["name"]}; assignee: {(f.get("assignee") or {}).get("displayName")}]\n{adf(f.get("description"))[:1200]}\n' + \
                  "\n".join(f'{c["author"]["displayName"]} ({c["updated"][:10]}): {adf(c["body"])[:400]}' for c in com)
            out.append(dict(id=f'jira:{it["key"]}', source="jira", date=f["updated"][:10], title=f'Jira {it["key"]}', head=f'Jira {it["key"]} ({f["updated"][:10]})',
                            text=txt[:2500], group=it["key"], people="", n_people=0, url=f'https://{cfg["site"]}/browse/{it["key"]}'))
        tok = j.get("nextPageToken")
        if not tok or j.get("isLast"): return out

def gitlab_get(cfg, path):
    if cfg.get("token"):   # personal access token (read_api), any GitLab host
        host = cfg.get("host", "https://gitlab.com"); tok = read_var(cfg["token"], "GITLAB_TOKEN")
        r = httpx.get(f"{host}/api/v4/{path}", headers={"PRIVATE-TOKEN": tok}, timeout=60); r.raise_for_status(); return r.json()
    r = subprocess.run(["glab", "api", path], capture_output=True, text=True, timeout=120)
    if r.returncode != 0: raise RuntimeError((r.stderr or r.stdout).strip()[:120])
    s = r.stdout.strip()
    try: return json.loads(s)
    except Exception: return json.loads(s[min(i for i in (s.find("["), s.find("{")) if i >= 0):])

def src_gitlab(prof, cfg, since):
    out = []
    for page in range(1, 30):
        arr = gitlab_get(cfg, f'merge_requests?author_username={cfg["username"]}&scope=all&updated_after={since}T00:00:00Z&per_page=100&page={page}')
        arr = arr if isinstance(arr, list) else []
        for m in arr:
            ref = m["references"]["full"]; d = (m.get("merged_at") or m["updated_at"])[:10]
            txt = f'MR {ref}: {m["title"]} [{m["state"]}{", merged " + m["merged_at"][:10] if m.get("merged_at") else ""}]\n{(m.get("description") or "")[:1500]}'
            out.append(dict(id=f"gitlab:{ref}", source="gitlab", date=d, title=f"MR {ref}", head=f"MR {ref} ({d})", text=txt, group=ref, people="", n_people=0, url=m["web_url"]))
        if len(arr) < 100: return out
    return out


def src_wingman_live(prof, cfg, since):
    """Wingman's own live transcripts (store/live/*.jsonl). One session per file; title from the matching brief if any."""
    d = os.path.join(prof.store, "live"); out = []
    if not os.path.isdir(d): return out
    briefs = []
    bd = os.path.join(prof.store, "briefs")
    if os.path.isdir(bd):
        for f in os.listdir(bd):
            try: b = json.load(open(os.path.join(bd, f))); briefs.append((datetime.fromisoformat(b["start"]), b))
            except Exception: pass
    for f in sorted(os.listdir(d)):
        if not f.endswith(".jsonl"): continue
        try: st = datetime.strptime(f[:17], "%Y-%m-%d_%H%M%S").astimezone()
        except Exception: continue
        if st.date().isoformat() < since: continue
        lines = [json.loads(l) for l in open(os.path.join(d, f)) if l.strip()]
        if not lines: continue
        match = min(briefs, key=lambda x: abs((x[0] - st).total_seconds()), default=None)
        b = match[1] if match and abs((match[0] - st).total_seconds()) < 45 * 60 else None
        title = (b or {}).get("title") or f"Wingman session {st.strftime('%H:%M')}"
        names = " ".join(p.get("name", "") for p in (b or {}).get("people", [])).lower()
        head = f"{title} ({st.date().isoformat()}; live transcript by Wingman)"
        for s in range(0, len(lines), 8):
            seg = lines[s:s + 10]
            txt = "\n".join((prof.user if x.get("speaker") == "me" else (x.get("name") or "Them")) + ": " + x.get("text", "") for x in seg)
            names = names + " " + " ".join({(x.get("name") or "").lower() for x in seg})
            out.append(dict(id=f"live:{f}:{s}", source="meeting", date=st.date().isoformat(), title=title, head=head, text=txt[:2500],
                            group=f"live:{f}", people=names, n_people=(b or {}).get("attendees", 0) or 0, url=None))
    return out

def src_gdrive(prof, cfg, since):
    """Google Docs/Slides/Sheets you modified since `since` (Drive API, Google OAuth file in the profile)."""
    tok = google_token(prof); H = {"Authorization": "Bearer " + tok}; out = []; page = None
    mimes = {"application/vnd.google-apps.document": "text/plain", "application/vnd.google-apps.presentation": "text/plain", "application/vnd.google-apps.spreadsheet": "text/csv"}
    q = f"modifiedTime > '{since}T00:00:00' and trashed = false and (" + " or ".join(f"mimeType = '{m}'" for m in mimes) + ")"
    n = 0
    while n < int(cfg.get("max_files", 150)):
        p = {"q": q, "pageSize": 100, "orderBy": "modifiedTime desc", "fields": "nextPageToken,files(id,name,mimeType,modifiedTime,webViewLink,owners(displayName),lastModifyingUser(displayName))",
             "includeItemsFromAllDrives": "true", "supportsAllDrives": "true", "corpora": "allDrives"}
        if page: p["pageToken"] = page
        j = httpx.get("https://www.googleapis.com/drive/v3/files", headers=H, params=p, timeout=40).json()
        for f in j.get("files", []):
            n += 1
            if n > int(cfg.get("max_files", 150)): break
            try:
                r = httpx.get(f"https://www.googleapis.com/drive/v3/files/{f['id']}/export", headers=H, params={"mimeType": mimes[f["mimeType"]]}, timeout=60)
                if r.status_code != 200: continue
                txt = r.text[:12000]
            except Exception: continue
            d = f["modifiedTime"][:10]; who = (f.get("lastModifyingUser") or {}).get("displayName", "")
            for k in range(0, max(1, len(txt)), 2000):
                out.append(dict(id=f"gdrive:{f['id']}:{k}", source="drive", date=d, title=f["name"], head=f"Drive · {f['name']} ({d})",
                                text=txt[k:k + 2200], group=f"gdrive:{f['id']}", people=who.lower(), n_people=0, url=f.get("webViewLink")))
        page = j.get("nextPageToken")
        if not page: break
    return out

def src_confluence(prof, cfg, since):
    """Confluence pages you created, contributed to or watch, modified since `since`."""
    from bs4 import BeautifulSoup
    site = cfg.get("site") or (prof.p.get("sources", {}).get("jira") or {}).get("site"); auth = jira_auth(cfg if (cfg.get("token") or cfg.get("cred_file")) else (prof.p.get("sources", {}).get("jira") or {}))
    H = {"Authorization": "Basic " + auth, "Accept": "application/json"}; out = []; start = 0
    cql = f'(creator = currentUser() OR contributor = currentUser() OR watcher = currentUser()) AND type = page AND lastmodified >= "{since}"'
    while start < int(cfg.get("max_pages", 200)):
        j = httpx.get(f"https://{site}/wiki/rest/api/content/search", headers=H, timeout=60,
                      params={"cql": cql, "limit": 50, "start": start, "expand": "body.storage,version,space"}).json()
        res = j.get("results", [])
        for pg in res:
            body = BeautifulSoup((pg.get("body", {}).get("storage", {}) or {}).get("value", ""), "html.parser").get_text("\n", strip=True)[:12000]
            d = (pg.get("version") or {}).get("when", "")[:10]; title = pg.get("title", ""); url = f"https://{site}/wiki" + (pg.get("_links") or {}).get("webui", "")
            for k in range(0, max(1, len(body)), 2000):
                out.append(dict(id=f"confluence:{pg['id']}:{k}", source="confluence", date=d, title=title, head=f"Confluence · {title} ({d})",
                                text=body[k:k + 2200], group=f"confluence:{pg['id']}", people=((pg.get("version") or {}).get("by") or {}).get("displayName", "").lower(), n_people=0, url=url))
        if len(res) < 50: break
        start += 50
    return out

def src_gmail(prof, cfg, since):
    """Your Gmail threads since `since` (read-only), without promotions/social. Opt-in."""
    import base64 as b64
    tok = google_token(prof); H = {"Authorization": "Bearer " + tok}; out = []; page = None; n = 0
    q = f"after:{since.replace('-', '/')} -category:promotions -category:social -in:spam"
    while n < int(cfg.get("max_threads", 300)):
        p = {"q": q, "maxResults": 100}
        if page: p["pageToken"] = page
        j = httpx.get("https://gmail.googleapis.com/gmail/v1/users/me/threads", headers=H, params=p, timeout=40).json()
        for t in j.get("threads", []):
            n += 1
            if n > int(cfg.get("max_threads", 300)): break
            th = httpx.get(f"https://gmail.googleapis.com/gmail/v1/users/me/threads/{t['id']}", headers=H, params={"format": "full"}, timeout=40).json()
            msgs = th.get("messages", []); parts = []; subj = ""; d = ""; ppl = set()
            for m in msgs[-6:]:
                hd = {h["name"].lower(): h["value"] for h in m.get("payload", {}).get("headers", [])}
                subj = subj or hd.get("subject", ""); d = datetime.fromtimestamp(int(m.get("internalDate", "0")) / 1000, tz=timezone.utc).strftime("%Y-%m-%d")
                frm = hd.get("from", ""); ppl.add(frm.lower())
                def walk(pl):
                    if pl.get("mimeType") == "text/plain" and pl.get("body", {}).get("data"): return b64.urlsafe_b64decode(pl["body"]["data"] + "==").decode(errors="ignore")
                    for c in pl.get("parts", []) or []:
                        x = walk(c)
                        if x: return x
                    return ""
                body = walk(m.get("payload", {})) or m.get("snippet", "")
                body = "\n".join(l for l in body.splitlines() if not l.startswith(">"))[:1500]
                parts.append(f"{frm}: {body}")
            if not parts: continue
            out.append(dict(id=f"gmail:{t['id']}", source="gmail", date=d, title=f"Email · {subj[:80]}", head=f"Email · {subj[:80]} ({d})",
                            text="\n".join(parts)[:3000], group=f"gmail:{t['id']}", people=" ".join(ppl), n_people=len(ppl),
                            url=f"https://mail.google.com/mail/u/0/#all/{t['id']}"))
        page = j.get("nextPageToken")
        if not page: break
    return out

def src_fixtures(prof, cfg, since):
    """Fictional items from a JSON file (demo pack / tests). Each item: source, days_ago, title, text, people."""
    out = []
    for i, x in enumerate(json.load(open(os.path.expanduser(cfg["file"])))):
        d = (date.today() - timedelta(days=int(x.get("days_ago", 0)))).isoformat()
        out.append(dict(id=f"fx:{i}", source=x["source"], date=d, title=x["title"], head=f'{x["title"]} ({d})', text=x["text"],
                        group=f"fx:{i}", people=x.get("people", ""), n_people=len([p for p in x.get("people", "").split(",") if p.strip()]), url=None))
    return out

# ---------- more providers: Microsoft 365, GitHub, IMAP, local folder ----------
_ms_tok = {"t": 0, "v": None}
MS_SCOPES = "offline_access User.Read Calendars.Read Mail.Read Files.Read.All Chat.Read"
def ms_cfg(prof): return (prof.p.get("accounts") or {}).get("microsoft") or {}
def ms_token(prof):
    """Access token from the Microsoft 365 refresh token in the Keychain (rotated tokens are saved back)."""
    if _ms_tok["v"] and time.time() - _ms_tok["t"] < 2700: return _ms_tok["v"]
    c = ms_cfg(prof); ref = c.get("refresh_token") or ""
    if not ref: raise RuntimeError("Microsoft 365 not signed in")
    rt = keychain_get(ref[9:]) if ref.startswith("keychain:") else ref
    j = httpx.post(f'https://login.microsoftonline.com/{c.get("tenant") or "common"}/oauth2/v2.0/token', timeout=20,
                   data={"client_id": c["client_id"], "grant_type": "refresh_token", "refresh_token": rt, "scope": MS_SCOPES}).json()
    if "access_token" not in j: raise RuntimeError(j.get("error_description", j.get("error", "token refresh failed"))[:140])
    if j.get("refresh_token") and ref.startswith("keychain:"): keychain_set(ref[9:], j["refresh_token"])
    _ms_tok.update(t=time.time(), v=j["access_token"]); return j["access_token"]

def graph(prof, path, params=None, headers=None):
    url = path if path.startswith("http") else "https://graph.microsoft.com/v1.0" + path
    r = httpx.get(url, params=params, headers={"Authorization": "Bearer " + ms_token(prof), **(headers or {})}, timeout=40)
    if r.status_code != 200: raise RuntimeError(f"Graph HTTP {r.status_code}: {r.text[:120]}")
    return r.json()

def graph_pages(prof, path, params, limit):
    out, url, p = [], path, params
    while url and len(out) < limit:
        j = graph(prof, url, p, {"Prefer": 'outlook.body-content-type="text"'}); out += j.get("value", []); url, p = j.get("@odata.nextLink"), None
    return out[:limit]

_ms_flow = {}
def ms_start_signin(prof, client_id, tenant):
    """Device-code sign-in: returns the code to show; a thread waits for approval and stores the refresh token in the Keychain."""
    tenant = tenant or "common"
    j = httpx.post(f"https://login.microsoftonline.com/{tenant}/oauth2/v2.0/devicecode", data={"client_id": client_id, "scope": MS_SCOPES}, timeout=20).json()
    if "device_code" not in j: raise RuntimeError(j.get("error_description", "device code failed")[:160])
    name = prof.p.get("name", "default"); ref = f"keychain:wingman.{name}.microsoft.refresh_token"
    def wait():
        t_end = time.time() + int(j.get("expires_in", 900))
        while time.time() < t_end:
            time.sleep(int(j.get("interval", 5)))
            r = httpx.post(f"https://login.microsoftonline.com/{tenant}/oauth2/v2.0/token", timeout=20,
                           data={"grant_type": "urn:ietf:params:oauth:grant-type:device_code", "client_id": client_id, "device_code": j["device_code"]}).json()
            if r.get("refresh_token"):
                keychain_set(ref[9:], r["refresh_token"]); prof.p.setdefault("accounts", {})["microsoft"] = {"client_id": client_id, "tenant": tenant, "refresh_token": ref}
                save_profile(prof); _ms_flow.pop(name, None); _health.pop("microsoft", None); return
            if r.get("error") not in ("authorization_pending", "slow_down"): _ms_flow[name] = {"error": r.get("error_description", r.get("error", ""))[:160]}; return
        _ms_flow[name] = {"error": "sign-in timed out"}
    _ms_flow[name] = {"message": j.get("message", "")}
    threading.Thread(target=wait, daemon=True).start()
    return f'Open {j.get("verification_uri")} and enter the code {j.get("user_code")}'

def ms_calendar_events(prof, tmin, tmax):
    ev = graph_pages(prof, "/me/calendarView", {"startDateTime": tmin.astimezone(timezone.utc).isoformat(), "endDateTime": tmax.astimezone(timezone.utc).isoformat(),
                     "$top": 100, "$orderby": "start/dateTime", "$select": "id,subject,start,end,attendees,bodyPreview,location,isOnlineMeeting,onlineMeeting,isAllDay,isCancelled"}, 300)
    out = []
    for e in ev:
        if e.get("isAllDay") or e.get("isCancelled"): continue
        st = datetime.fromisoformat(e["start"]["dateTime"][:19]).replace(tzinfo=timezone.utc); en = datetime.fromisoformat(e["end"]["dateTime"][:19]).replace(tzinfo=timezone.utc)
        att = [{"email": (a.get("emailAddress") or {}).get("address", ""), "displayName": (a.get("emailAddress") or {}).get("name", ""), "resource": a.get("type") == "resource"} for a in e.get("attendees", [])]
        join = (e.get("onlineMeeting") or {}).get("joinUrl")
        out.append({"id": e["id"][-60:].replace("/", "_").replace("=", "").replace("+", "-"), "summary": e.get("subject", ""), "start": {"dateTime": st.isoformat()}, "end": {"dateTime": en.isoformat()},
                    "attendees": att, "description": (e.get("bodyPreview") or "") + " " + ((e.get("location") or {}).get("displayName") or "") + " " + (join or ""),
                    "hangoutLink": join if e.get("isOnlineMeeting") else None})
    return sorted(out, key=lambda x: x["start"]["dateTime"])

def src_outlook_mail(prof, cfg, since):
    """Outlook / Microsoft 365 mail since `since` (read-only). Focused inbox only unless all_mail is true."""
    msgs = graph_pages(prof, "/me/messages", {"$filter": f"receivedDateTime ge {since}T00:00:00Z", "$orderby": "receivedDateTime desc", "$top": 50,
                       "$select": "subject,from,receivedDateTime,body,conversationId,webLink,inferenceClassification"}, int(cfg.get("max_messages", 500)))
    threads = {}
    for m in msgs:
        if not cfg.get("all_mail") and m.get("inferenceClassification") == "other": continue
        threads.setdefault(m.get("conversationId") or m["webLink"], []).append(m)
    out = []
    for cid, ms in threads.items():
        ms = sorted(ms, key=lambda x: x["receivedDateTime"])[-6:]; subj = ms[-1].get("subject") or ""; d = ms[-1]["receivedDateTime"][:10]
        ppl = {((m.get("from") or {}).get("emailAddress") or {}).get("name", "").lower() for m in ms}
        body = "\n".join(f'{((m.get("from") or {}).get("emailAddress") or {}).get("name", "")}: ' + "\n".join(l for l in (m.get("body") or {}).get("content", "").splitlines() if not l.startswith(">"))[:1500] for m in ms)
        out.append(dict(id=f"outlook:{hashlib.sha1(cid.encode()).hexdigest()[:16]}", source="email", date=d, title=f"Email · {subj[:80]}", head=f"Email · {subj[:80]} ({d})",
                        text=body[:3000], group=f"outlook:{cid[:40]}", people=" ".join(ppl), n_people=len(ppl), url=ms[-1].get("webLink")))
    return out

def src_onedrive(prof, cfg, since):
    """Recent OneDrive / SharePoint files (Word, PowerPoint, PDF, text) you used, as text."""
    import tempfile
    out = []; items = graph(prof, "/me/drive/recent", {"$top": 200}).get("value", [])
    for it in items[: int(cfg.get("max_files", 150))]:
        d = (it.get("lastModifiedDateTime") or "")[:10]; name = it.get("name", "")
        if d < since or not name.lower().endswith((".docx", ".pptx", ".pdf", ".md", ".txt")): continue
        ref = it.get("remoteItem") or it; drive = (ref.get("parentReference") or {}).get("driveId")
        try:
            r = httpx.get(f'https://graph.microsoft.com/v1.0/drives/{drive}/items/{ref["id"]}/content', headers={"Authorization": "Bearer " + ms_token(prof)}, timeout=60, follow_redirects=True)
            if r.status_code != 200 or len(r.content) > 20_000_000: continue
            with tempfile.NamedTemporaryFile(suffix=os.path.splitext(name)[1]) as f:
                f.write(r.content); f.flush(); txt = file_text(f.name, 12000) if not name.lower().endswith((".md", ".txt")) else r.text[:12000]
        except Exception: continue
        for k in range(0, max(1, len(txt)), 2000):
            out.append(dict(id=f"onedrive:{ref['id']}:{k}", source="drive", date=d, title=name, head=f"OneDrive · {name} ({d})", text=txt[k:k + 2200],
                            group=f"onedrive:{ref['id']}", people=((it.get("lastModifiedBy") or {}).get("user") or {}).get("displayName", "").lower(), n_people=0, url=it.get("webUrl")))
    return out

def src_teams_chat(prof, cfg, since):
    """Microsoft Teams chats (1:1, group, meeting chats) with messages since `since`."""
    from bs4 import BeautifulSoup
    out = []
    chats = graph_pages(prof, "/me/chats", {"$expand": "members", "$top": 50}, int(cfg.get("max_chats", 100)))
    for ch in chats:
        if (ch.get("lastUpdatedDateTime") or "")[:10] < since: continue
        try: msgs = graph(prof, f'/me/chats/{ch["id"]}/messages', {"$top": 50}).get("value", [])
        except Exception: continue
        msgs = [m for m in msgs if m.get("messageType") == "message" and (m.get("createdDateTime") or "")[:10] >= since][::-1]
        if not msgs: continue
        names = [m.get("displayName") or "" for m in ch.get("members", [])]
        title = ch.get("topic") or "Teams chat · " + ", ".join(n for n in names if n)[:60]
        for s in range(0, len(msgs), 15):
            seg = msgs[s:s + 15]; d = seg[-1]["createdDateTime"][:10]
            txt = "\n".join(f'{((m.get("from") or {}).get("user") or {}).get("displayName", "")}: ' + BeautifulSoup((m.get("body") or {}).get("content", ""), "html.parser").get_text(" ", strip=True)[:600] for m in seg)
            out.append(dict(id=f'teams:{ch["id"][:40]}:{s}', source="chat", date=d, title=title, head=f"{title} ({d})", text=txt[:3000],
                            group=f'teams:{ch["id"][:40]}', people=" ".join(names).lower(), n_people=len(names), url=ch.get("webUrl")))
    return out

def github_get(cfg, path, params=None):
    host = (cfg.get("host") or "https://api.github.com").rstrip("/"); tok = read_var(cfg["token"], "GITHUB_TOKEN") if cfg.get("token") else ""
    r = httpx.get(host + path, params=params, headers={"Authorization": "Bearer " + tok, "Accept": "application/vnd.github+json"}, timeout=30)
    if r.status_code != 200: raise RuntimeError(f"GitHub HTTP {r.status_code}: {r.text[:100]}")
    return r.json()

def src_github(prof, cfg, since):
    """Pull requests and issues you authored, reviewed, were assigned or mentioned in, updated since `since`."""
    user = cfg.get("username") or github_get(cfg, "/user")["login"]; out = []; seen = set()
    for page in range(1, 4):
        j = github_get(cfg, "/search/issues", {"q": f"involves:{user} updated:>={since}", "per_page": 100, "page": page, "sort": "updated"})
        for it in j.get("items", []):
            repo_ = it["repository_url"].split("/repos/")[-1]; kind = "PR" if it.get("pull_request") else "Issue"; ref = f'{repo_}#{it["number"]}'
            if ref in seen: continue
            seen.add(ref); d = it["updated_at"][:10]; merged = (it.get("pull_request") or {}).get("merged_at")
            txt = f'{kind} {ref}: {it["title"]} [{it["state"]}{", merged " + merged[:10] if merged else ""}; author {it["user"]["login"]}]\n{(it.get("body") or "")[:1500]}'
            out.append(dict(id=f"github:{ref}", source="github", date=d, title=f"{kind} {ref}", head=f"{kind} {ref} ({d})", text=txt, group=ref,
                            people=" ".join({it["user"]["login"]} | {a["login"] for a in it.get("assignees") or []}).lower(), n_people=0, url=it["html_url"]))
        if len(j.get("items", [])) < 100: break
    return out

def imap_conn(cfg):
    import imaplib
    pw = read_var(cfg["password"], "IMAP_PASSWORD") if str(cfg.get("password", "")).startswith(("keychain:", "~", "/")) else cfg.get("password", "")
    m = imaplib.IMAP4_SSL(cfg["host"], int(cfg.get("port") or 993)); m.login(cfg["username"], pw); return m

def src_imap(prof, cfg, since):
    """Any IMAP mailbox (iCloud, Fastmail, Proton Bridge, company mail), read-only, newest `max_messages` since `since`."""
    import email, email.header, email.utils
    from bs4 import BeautifulSoup
    def dec(s): return str(email.header.make_header(email.header.decode_header(s or "")))
    m = imap_conn(cfg); out = []; threads = {}
    try:
        for folder in [f.strip() for f in str(cfg.get("folders") or "INBOX").split(",") if f.strip()]:
            if m.select(f'"{folder}"', readonly=True)[0] != "OK": continue
            _, ids = m.search(None, "SINCE", datetime.fromisoformat(since).strftime("%d-%b-%Y"))
            for i in ids[0].split()[-int(cfg.get("max_messages", 300)):]:
                _, data = m.fetch(i, "(BODY.PEEK[])")
                msg = email.message_from_bytes(data[0][1]); subj = dec(msg.get("Subject")); frm = email.utils.parseaddr(dec(msg.get("From")))
                try: d = email.utils.parsedate_to_datetime(msg.get("Date")).date().isoformat()
                except Exception: d = since
                body = ""
                for part in msg.walk():
                    ct = part.get_content_type()
                    if ct in ("text/plain", "text/html") and not part.get_filename():
                        raw = part.get_payload(decode=True) or b""; t = raw.decode(part.get_content_charset() or "utf-8", errors="ignore")
                        body = t if ct == "text/plain" else BeautifulSoup(t, "html.parser").get_text("\n", strip=True)
                        if ct == "text/plain": break
                body = "\n".join(l for l in body.splitlines() if not l.startswith(">"))[:1500]
                key = re.sub(r"^((re|aw|fwd?|wg)\s*:\s*)+", "", subj, flags=re.I).strip().lower()[:80]
                threads.setdefault(key, []).append((d, frm[0] or frm[1], subj, body))
    finally:
        try: m.logout()
        except Exception: pass
    for key, ms in threads.items():
        ms = sorted(ms)[-6:]; d = ms[-1][0]; subj = ms[-1][2]; ppl = {x[1].lower() for x in ms}
        out.append(dict(id=f"imap:{hashlib.sha1(key.encode()).hexdigest()[:16]}", source="email", date=d, title=f"Email · {subj[:80]}", head=f"Email · {subj[:80]} ({d})",
                        text="\n".join(f"{x[1]}: {x[3]}" for x in ms)[:3000], group=f"imap:{key}", people=" ".join(ppl), n_people=len(ppl), url=None))
    return out

LOCAL_EXT = (".md", ".markdown", ".txt", ".org", ".docx", ".pptx", ".pdf")
def src_local_folder(prof, cfg, since):
    """Notes and documents in local folders (Obsidian vault, Markdown notes, exported docs). Hidden folders are skipped."""
    out = []; n = 0; cutoff = datetime.fromisoformat(since).timestamp()
    for root_ in [os.path.expanduser(p.strip()) for p in str(cfg.get("paths", "")).split(",") if p.strip()]:
        for dp_, dirs, files in os.walk(root_):
            dirs[:] = [x for x in dirs if not x.startswith(".") and x not in ("node_modules", "__pycache__")]
            for fn in files:
                p = os.path.join(dp_, fn)
                if not fn.lower().endswith(LOCAL_EXT) or os.path.getmtime(p) < cutoff: continue
                n += 1
                if n > int(cfg.get("max_files", 2000)): return out
                try: txt = file_text(p, 12000) if fn.lower().endswith((".docx", ".pptx", ".pdf")) else open(p, errors="ignore").read()[:12000]
                except Exception: continue
                d = datetime.fromtimestamp(os.path.getmtime(p)).date().isoformat(); title = os.path.splitext(fn)[0]
                for k in range(0, max(1, len(txt)), 2000):
                    out.append(dict(id=f"local:{hashlib.sha1(p.encode()).hexdigest()[:16]}:{k}", source="notes", date=d, title=title, head=f"Note · {title} ({d})",
                                    text=txt[k:k + 2200], group=f"local:{p}", people="", n_people=0, url="file://" + urllib.parse.quote(p)))
    return out

SOURCES = {"fixtures": src_fixtures, "gdrive": src_gdrive, "confluence": src_confluence, "gmail": src_gmail, "wingman_live": src_wingman_live, "granola_archive": src_granola, "slack": src_slack, "jira": src_jira, "gitlab": src_gitlab, "outlook_mail": src_outlook_mail, "onedrive": src_onedrive, "teams_chat": src_teams_chat, "github": src_github, "imap": src_imap, "local_folder": src_local_folder}

# ---------- index ----------
TOK = re.compile(r"[a-z0-9]+(?:-[0-9]+)?")
STOP = set("the a an what did we i my me about for of to in on is was and when which last week how who".split())

class Index:
    def __init__(self, prof):
        self.prof = prof; self.db = sqlite3.connect(os.path.join(prof.store, "index.sqlite"), check_same_thread=False)
        self.db.execute("create table if not exists runs(source text primary key, last text)")
        self.db.execute("create table if not exists meta(k text primary key, v text)")
        self.db.execute("create table if not exists items(id text primary key, hash text, source text, date text, title text, head text, text text, grp text, people text, n_people int, url text, emb blob)")
        self.lock = threading.Lock(); self.status = {"last_refresh": None, "sources": {}, "errors": {}}
        self.reembed_if_model_changed(); self.load()

    def reembed_if_model_changed(self):
        cur = dict(self.db.execute("select k, v from meta")).get("embed_model")
        if cur == self.prof.embed_model: return
        rows = self.db.execute("select id, head, text from items").fetchall()
        for i in range(0, len(rows), 256):
            part = rows[i:i + 256]; E = self.embed([f"{h}\n{t}" for _, h, t in part])
            with self.db: self.db.executemany("update items set emb = ? where id = ?", [(E[k].tobytes(), part[k][0]) for k in range(len(part))])
        with self.db: self.db.execute("insert or replace into meta values ('embed_model', ?)", (self.prof.embed_model,))

    _local = None
    def embed(self, texts, query=False):
        if self.prof.embed_model.startswith("local:"):
            if Index._local is None:
                from fastembed import TextEmbedding
                Index._local = TextEmbedding(self.prof.embed_model[6:])
            f = Index._local.query_embed if query else Index._local.embed
            a = np.array(list(f([t[:4000] for t in texts])), dtype=np.float32)
            return a / np.linalg.norm(a, axis=1, keepdims=True)
        out = []
        for i in range(0, len(texts), 200):
            r = self.prof.http.post(f"{self.prof.base}/embeddings",
                           json={"model": self.prof.embed_model, "input": [t[:6000] for t in texts[i:i + 200]]}, timeout=120)
            r.raise_for_status(); out += [d["embedding"] for d in r.json()["data"]]
        a = np.array(out, dtype=np.float32); return a / np.linalg.norm(a, axis=1, keepdims=True)

    def refresh(self):
        for name, cfg in self.prof.p.get("sources", {}).items():
            if not cfg.get("enabled", True): continue
            last = dict(self.db.execute("select source, last from runs")).get(name)
            since = self.prof.since if not last else max(self.prof.since, (date.fromisoformat(last[:10]) - timedelta(days=2)).isoformat())
            started = datetime.now(timezone.utc).isoformat()
            try:
                items = SOURCES[name](self.prof, cfg, since)
            except Exception as e:
                self.status["errors"][name] = f"{type(e).__name__}: {e}"[:300]; continue
            self.status["errors"].pop(name, None)
            have = dict(self.db.execute("select id, hash from items where id like ?", ("live:%",))) if name == "wingman_live" else \
                   dict(self.db.execute("select id, hash from items where source in (?,?)", ({"granola_archive": "meeting", "gdrive": "drive", "onedrive": "drive", "outlook_mail": "email", "imap": "email", "teams_chat": "chat", "local_folder": "notes"}.get(name, name), name)))
            new = []
            for it in {x["id"]: x for x in items}.values():
                h = hashlib.sha1((it["head"] + it["text"]).encode()).hexdigest()
                if have.get(it["id"]) != h: new.append((it, h))
            if new:
                E = self.embed([f'{it["head"]}\n{it["text"]}' for it, _ in new])
                with self.db:
                    self.db.executemany("insert or replace into items values (?,?,?,?,?,?,?,?,?,?,?,?)",
                        [(it["id"], h, it["source"], it["date"], it["title"], it["head"], it["text"], it["group"], it["people"], it["n_people"], it["url"], E[k].tobytes()) for k, (it, h) in enumerate(new)])
            with self.db: self.db.execute("insert or replace into runs values (?,?)", (name, started))
            self.status["sources"][name] = {"fetched": len(items), "since": since, "embedded_now": len(new)}
        days = self.prof.p.get("retention_days")
        if days:
            cutoff = (date.today() - timedelta(days=int(days))).isoformat()
            with self.db: n = self.db.execute("delete from items where date < ?", (cutoff,)).rowcount
            self.status["retention"] = {"days": days, "cutoff": cutoff, "deleted_now": n}
        self.status["last_refresh"] = datetime.now(timezone.utc).isoformat(); self.load()

    def forget(self, group):
        with self.db: n = self.db.execute("delete from items where grp = ?", (group,)).rowcount
        p = os.path.join(self.prof.store, "meetings", group + ".json")
        if os.path.exists(p): os.remove(p)
        self.load(); return n

    def load(self):
        rows = self.db.execute("select id, source, date, title, head, text, grp, people, n_people, url, emb from items").fetchall()
        items = [dict(zip(["id", "source", "date", "title", "head", "text", "group", "people", "n_people", "url"], r[:10])) for r in rows]
        E = np.vstack([np.frombuffer(r[10], dtype=np.float32) for r in rows]) if rows else np.zeros((0, 384), np.float32)
        docs = [TOK.findall((x["head"] + " " + x["text"]).lower()) for x in items]
        df = Counter(t for d in docs for t in set(d))
        with self.lock:
            self.items, self.E, self.tf, self.dl, self.df = items, E, [Counter(d) for d in docs], np.array([len(d) for d in docs] or [1]), df
            self.avgdl = float(self.dl.mean()) if len(docs) else 1.0

    def bm25(self, q):
        s = np.zeros(len(self.items), np.float32); N = len(self.items)
        for t in {t for t in TOK.findall(q.lower()) if t not in STOP}:
            if t not in self.df: continue
            idf = math.log(1 + (N - self.df[t] + .5) / (self.df[t] + .5))
            for i, tf in enumerate(self.tf):
                f = tf.get(t)
                if f: s[i] += idf * f * 2.2 / (f + 1.2 * (0.25 + 0.75 * self.dl[i] / self.avgdl))
        return s / (s.max() or 1)

# ---------- ask ----------
PARSE = """Parse a question to {user}'s work memory (meetings, chat, tickets, code, docs, notes, email). Today is {today}.
Return JSON: {{"people":[first names, excluding {user}],"after":"YYYY-MM-DD|null","before":"YYYY-MM-DD|null",
"sources":[subset of "meeting","slack","chat","jira","gitlab","github","drive","confluence","notes","email" the question restricts to ("chat" = Teams; "drive" = Google Drive or OneDrive docs); empty = all],
"intent":"when|latest|status|decision|summary|list|other","search":"<key terms>"}}
"when" = asks when/how often. "latest" = last time / last meeting / most recent. "list" = asks which/what items."""
ANSWER = """You are Wingman, answering {user}'s question from their work memory. Use ONLY the sources.
Be direct. No hedging when the sources contain the answer.
2-5 short bullets, most important first. Each bullet ends with [S#] and the date.
If there is a time range, start with the window used in brackets, e.g. "(Dec 8–14)".
For "list": include only items that match the topic and the window.
For "when": list occurrences in date order (oldest first).
Only say a named person said something if the source line shows that person as the speaker. Lines marked "Speaker" are unknown: write "someone said".
If the sources do not answer it, say so in one line."""


_usage_lock = threading.Lock()
def log_usage(prof, model, kind, u):
    """Append one model call's token usage (Anthropic usage object) to <store>/usage.jsonl."""
    if not u: return
    rec = {"ts": datetime.now(timezone.utc).isoformat(), "model": model, "kind": kind,
           "in": u.get("input_tokens", 0), "out": u.get("output_tokens", 0),
           "cache_read": u.get("cache_read_input_tokens", 0), "cache_write": u.get("cache_creation_input_tokens", 0)}
    with _usage_lock: open(os.path.join(prof.store, "usage.jsonl"), "a").write(json.dumps(rec) + "\n")

def usage_summary(prof, since=None, until=None):
    p = os.path.join(prof.store, "usage.jsonl"); prices = prof.p.get("prices_usd_per_mtok") or {}
    tot = {}
    if os.path.exists(p):
        for line in open(p):
            r = json.loads(line)
            if since and r["ts"] < since: continue
            if until and r["ts"] > until: continue
            t = tot.setdefault(r["model"], {"calls": 0, "in": 0, "out": 0})
            t["calls"] += 1; t["in"] += r["in"] + r["cache_read"] + r["cache_write"]; t["out"] += r["out"]
    usd = None
    if prices and all(m in prices for m in tot):
        usd = round(sum(t["in"] / 1e6 * prices[m]["in"] + t["out"] / 1e6 * prices[m]["out"] for m, t in tot.items()), 4)
    return {"by_model": tot, "usd": usd, "prices_set": bool(prices)}

def llm(prof, model, system, user, json_mode=False, stream=False, max_tokens=900, kind="llm"):
    if prof.provider == "anthropic":
        sysmsg = system + ("\nReply with ONE JSON object only. No prose, no code fences." if json_mode else "")
        body = {"model": model, "max_tokens": max_tokens, "system": [{"type": "text", "text": sysmsg, "cache_control": {"type": "ephemeral"}}],
                "messages": [{"role": "user", "content": user}]}
        if not stream:
            r = prof.http.post(f"{prof.base}/messages", json=body, timeout=60); r.raise_for_status()
            log_usage(prof, model, kind, r.json().get("usage"))
            txt = "".join(b.get("text", "") for b in r.json()["content"])
            if json_mode:
                m = re.search(r"\{.*\}", txt, re.S); txt = m.group(0) if m else "{}"
            return txt
        body["stream"] = True
        def gen_a():
            u = {}
            with prof.http.stream("POST", f"{prof.base}/messages", json=body, timeout=60) as r:
                for line in r.iter_lines():
                    if line.startswith("data: "):
                        d = json.loads(line[6:])
                        if d.get("type") == "message_start": u.update(d["message"].get("usage", {}))
                        elif d.get("type") == "message_delta": u["output_tokens"] = d.get("usage", {}).get("output_tokens", u.get("output_tokens", 0))
                        elif d.get("type") == "content_block_delta" and d["delta"].get("type") == "text_delta": yield d["delta"]["text"]
            log_usage(prof, model, kind, u)
        return gen_a()
    body = {"model": model, "messages": [{"role": "system", "content": system}, {"role": "user", "content": user}]}
    if model.startswith("gpt-5"): body["reasoning_effort"] = "none"
    if json_mode: body["response_format"] = {"type": "json_object"}
    if not stream:
        r = prof.http.post(f"{prof.base}/chat/completions", json=body, timeout=60); r.raise_for_status()
        return r.json()["choices"][0]["message"]["content"]
    body["stream"] = True
    def gen():
        with prof.http.stream("POST", f"{prof.base}/chat/completions", json=body, timeout=60) as r:
            for line in r.iter_lines():
                if line.startswith("data: ") and not line.endswith("[DONE]"):
                    d = json.loads(line[6:]); ch = d["choices"][0]["delta"].get("content") if d.get("choices") else None
                    if ch: yield ch
    return gen()

def recency(d, today):
    try: return 0.03 * max(0, 1 - (today - date.fromisoformat(d)).days / 60)
    except Exception: return 0.0

def retrieve(ix, q):
    prof = ix.prof; today = date.today(); t0 = time.time()
    q = re.sub(r"\b(?!(?:FY|CW|KW|QBR|EOQ|EOY|ARR|NRR)\b)([A-Z]{2,6}) ?(\d{2,6})\b", r"\1-\2", q)   # ticket keys only (uppercase): RI2939 / RI 2939 -> RI-2939; "June 19" untouched
    pr = {}
    gl = prof.p.get("glossary") or {}
    sysp = PARSE.format(user=prof.user, today=today) + ("\nGLOSSARY (use it for search/expand):\n" + "\n".join(f"- {k}: {v}" for k, v in gl.items()) if gl else "")
    # fast path: skip the parse call when the question has no dates, names, sources, "last/when/which" or ticket ids
    words_ = q.split()
    needs = bool(re.search(r"(?i)\b(today|yesterday|tomorrow|last|latest|recent|week|month|year|since|before|after|when|which|list|who|slack|jira|gitlab|meeting|call|q[1-4]|jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec|monday|tuesday|wednesday|thursday|friday)\b", q)) \
            or bool(re.search(r"\b[A-Z]{2,6}-?\d{2,6}\b", q)) or any(w[:1].isupper() and i > 0 and w.lower() not in ("i",) for i, w in enumerate(words_))
    if needs:
        th = threading.Thread(target=lambda: pr.update(p=llm(prof, prof.parse_model, sysp, q, json_mode=True, kind="parse"))); th.start()
    else:
        th = threading.Thread(target=lambda: pr.update(p=json.dumps({"intent": "other", "search": q}))); th.start()
    qe = ix.embed([q], query=True)[0]; t_emb = time.time() - t0; th.join(); pq = json.loads(pr.get("p") or "{}"); t_parse = time.time() - t0
    with ix.lock:
        items, E = ix.items, ix.E
        dense = E @ qe
        sq = pq.get("search"); sq = " ".join(sq) if isinstance(sq, list) else (sq or "")
        gl_ = prof.p.get("glossary") or {}
        alts = [v for k, v in gl_.items() if re.search(rf"\b{re.escape(k)}\b", q, re.I)][:3]   # local glossary expansion, no extra LLM time
        if sq.strip() or alts:
            try:
                QE = ix.embed([x for x in [sq] + alts if x.strip()], query=True)
                dense = np.maximum(dense, (E @ QE.T).max(axis=1))
            except Exception: pass
        sq = " ".join([sq] + alts)
        sc = dense + float(prof.p.get("keyword_weight", 0.35)) * ix.bm25(q + " " + sq) + np.array([recency(x["date"], today) for x in items], np.float32)
    ids = [i.lower() for i in re.findall(r"[A-Za-z]+-\d+|!\d+", q)]
    ppl = [p.lower() for p in pq.get("people") or []]; srcs = set(pq.get("sources") or []); srcs |= {"gmail"} if "email" in srcs else set()
    def ok(x):
        blob = (x["people"] + " " + x["head"] + " " + x["text"]).lower()
        return ((not srcs or x["source"] in srcs) and (not pq.get("after") or x["date"] >= pq["after"]) and (not pq.get("before") or x["date"] <= pq["before"])
                and all(p in blob for p in ppl) and all(t in blob for t in ids))
    mask = np.array([ok(x) for x in items])
    intent = pq.get("intent")
    if pq.get("after") and not pq.get("before"): pq["before"] = today.isoformat()
    if intent == "list":
        noise = STOP | {"mr", "mrs", "merge", "merged", "request", "requests", "ticket", "tickets", "jira", "slack", "gitlab", "meeting", "meetings", "items"}
        topic = [t for t in TOK.findall(sq.lower() + " " + q.lower()) if t not in noise and len(t) > 2]
        topic = list(dict.fromkeys(topic))
        if topic:
            need = len(topic) if len(topic) <= 2 else math.ceil(len(topic) / 2)
            tfs = ix.tf
            mask &= np.array([sum(1 for t in topic if t in tfs[i]) >= need for i in range(len(items))])
        mask &= np.array([(not pq.get("after") or x["date"] >= pq["after"]) and (not pq.get("before") or x["date"] <= pq["before"]) for x in items])
    if intent == "latest" and ppl and (not srcs or "meeting" in srcs):
        pool = [i for i in range(len(items)) if mask[i] and items[i]["source"] == "meeting" and all(p in items[i]["people"] for p in ppl)]
        pool = [i for i in pool if items[i]["n_people"] == 2] or [i for i in pool if items[i]["n_people"] <= 3] or pool
        if pool:
            last = max(items[i]["date"] for i in pool); grp = {items[i]["group"] for i in pool if items[i]["date"] == last}
            mask &= np.array([x["group"] in grp for x in items])
    s2 = np.where(mask, sc, -9); order = [i for i in np.argsort(-s2) if s2[i] > -9]; found = bool(order)
    if not found: order = list(np.argsort(-sc))
    cap, k = (1, 14) if intent == "when" else (3, 10); best = s2[order[0]] if found else 0; per = {}; top = []
    for i in order:
        if intent == "when" and found and s2[i] < best - 0.15: break
        g = items[i]["group"]
        if per.get(g, 0) >= cap: continue
        per[g] = per.get(g, 0) + 1; top.append(i)
        if len(top) >= k: break
    if intent in ("when", "list"): top.sort(key=lambda i: items[i]["date"])
    pq["_t"] = {"embed": round(t_emb, 2), "parse_done": round(t_parse, 2), "retrieve": round(time.time() - t0, 2)}
    return pq, [items[i] for i in top], found, time.time() - t0

DEPTH = {
  "brief": "",
  "say": "\nFORMAT OVERRIDE: write 2-3 natural sentences {user} can say out loud in the meeting. No bullets. Put the source tags at the very end, e.g. [S1][S3].",
  "deep": "\nFORMAT OVERRIDE: 5-8 bullets. Include the key evidence (short quotes), dates, who decided what, and open questions. Cite [S#] on every bullet.",
}
_cache = {}
def live_tail(prof, minutes=5, max_chars=4000):
    d = os.path.join(prof.store, "live")
    if not os.path.isdir(d): return ""
    fs = sorted(f for f in os.listdir(d) if f.endswith(".jsonl"))
    if not fs: return ""
    p = os.path.join(d, fs[-1])
    if time.time() - os.path.getmtime(p) > minutes * 60: return ""
    cut = datetime.now(timezone.utc) - timedelta(minutes=minutes); out = []
    for line in open(p):
        try: x = json.loads(line)
        except Exception: continue
        try:
            if datetime.fromisoformat(x["ts"].replace("Z", "+00:00")) < cut: continue
        except Exception: pass
        out.append((prof.user if x.get("speaker") == "me" else (x.get("name") or "Them")) + ": " + x.get("text", ""))
    return "\n".join(out)[-max_chars:]

def answer(ix, q, depth="brief", live=False):
    key = q.strip().lower()
    if key in _cache and time.time() - _cache[key][4] < 600:
        pq, srcs, found, t_ret, _ = _cache[key]; t_ret = 0.0
    else:
        pq, srcs, found, t_ret = retrieve(ix, q); _cache[key] = (pq, srcs, found, t_ret, time.time())
        if len(_cache) > 50: _cache.pop(next(iter(_cache)))
    if depth == "deep" and len(srcs) < 14:
        pass
    note = "" if found else "NOTE: no source matched all filters; these are the closest items.\n"
    ctx = "\n\n".join(f'[S{n + 1}] {x["source"].upper()} · {x["title"]} · {x["date"]}\n{x["text"][:1100]}' for n, x in enumerate(srcs))
    tail = live_tail(ix.prof) if live else ""
    cm = current_meeting(ix.prof) if live else None
    pctx = ctx_block(ix.prof, (cm or {}).get("id")) if cm else ""
    live_block = (f"LIVE MEETING, last minutes (Them = other participants):\n{tail}\n\nThe question was asked in this live meeting. Answer as {ix.prof.user} would say it, using the sources and the meeting context.\n\n" if tail else "")
    window = f'WINDOW USED: {pq.get("after")} to {pq.get("before")}\n' if pq.get("after") or pq.get("before") else ""
    stream = llm(ix.prof, ix.prof.deep_model if depth == "deep" else ix.prof.answer_model, ANSWER.format(user=ix.prof.user) + DEPTH.get(depth, "").format(user=ix.prof.user), f'{pctx + chr(10) + chr(10) if pctx else ""}{live_block}INTENT: {pq.get("intent")}\n{window}{note}QUESTION: {q}\n\nSOURCES:\n{ctx}', stream=True)
    sources = [{"n": n + 1, "source": x["source"], "title": x["title"], "date": x["date"], "url": x["url"]} for n, x in enumerate(srcs)]
    return stream, sources, pq, t_ret


# ---------- calendar layer: Google API (oauth file) or secret iCal URLs ----------
_ics_cache = {"t": 0, "cals": []}
def calendar_events(prof, tmin, tmax):
    """Events between tmin and tmax (aware datetimes) in a Google-like shape: id, summary, start/end dateTime, attendees, description."""
    cfg = prof.p.get("calendar") or {}
    if cfg.get("google_oauth_file"):
        tok = google_token(prof)
        ev = httpx.get("https://www.googleapis.com/calendar/v3/calendars/primary/events", headers={"Authorization": "Bearer " + tok}, timeout=20,
                       params={"timeMin": tmin.isoformat(), "timeMax": tmax.isoformat(), "singleEvents": "true", "orderBy": "startTime"}).json()
        return [e for e in ev.get("items", []) if e.get("start", {}).get("dateTime")]
    if cfg.get("microsoft"): return ms_calendar_events(prof, tmin, tmax)
    if cfg.get("demo_events"):          # demo pack: fictional events placed relative to when the store was built
        base = datetime.fromisoformat(json.load(open(os.path.expanduser(cfg["demo_events"])))["base"]); out = []
        for x in json.load(open(os.path.expanduser(cfg["demo_events"])))["events"]:
            st = base + timedelta(minutes=x["offset_min"]); en = st + timedelta(minutes=x.get("duration_min", 30))
            if en < tmin or st > tmax: continue
            out.append({"id": x["id"], "summary": x["title"], "start": {"dateTime": st.isoformat()}, "end": {"dateTime": en.isoformat()},
                        "attendees": [{"email": f"p{i}@example.com", "displayName": n} for i, n in enumerate(x.get("people", []))], "description": "", "hangoutLink": "https://meet.google.com"})
        return sorted(out, key=lambda e: e["start"]["dateTime"])
    if cfg.get("ical_file") or cfg.get("ical_keychain"):
        import icalendar, recurring_ical_events
        if time.time() - _ics_cache["t"] > 300:
            raw = keychain_get(cfg["ical_keychain"][9:]) if cfg.get("ical_keychain") else open(os.path.expanduser(cfg["ical_file"])).read()
            urls = [l.strip() for l in raw.splitlines() if l.strip() and not l.startswith("#")]
            _ics_cache.update(t=time.time(), cals=[icalendar.Calendar.from_ical(httpx.get(u, timeout=30, follow_redirects=True).content) for u in urls])
        out = []
        for cal in _ics_cache["cals"]:
            for e in recurring_ical_events.of(cal).between(tmin, tmax):
                st, en = e.get("DTSTART").dt, (e.get("DTEND") or e.get("DTSTART")).dt
                if not isinstance(st, datetime): continue            # skip all-day events
                st = st if st.tzinfo else st.astimezone(); en = en if en.tzinfo else en.astimezone()
                att = e.get("ATTENDEE"); att = att if isinstance(att, list) else ([att] if att else [])
                attendees = [{"email": str(a).replace("mailto:", ""), "displayName": a.params.get("CN", "") if hasattr(a, "params") else ""} for a in att]
                desc = str(e.get("DESCRIPTION") or ""); loc = str(e.get("LOCATION") or "")
                out.append({"id": f'{e.get("UID")}_{st.strftime("%Y%m%dT%H%M%S")}', "summary": str(e.get("SUMMARY") or ""),
                            "start": {"dateTime": st.isoformat()}, "end": {"dateTime": en.isoformat()},
                            "attendees": attendees, "description": desc + " " + loc,
                            "hangoutLink": "https://meet.google.com" if "meet.google.com" in desc + loc else None})
        return sorted(out, key=lambda x: x["start"]["dateTime"])
    return []

# ---------- meeting context + next question ----------
_now_cache = {"t": 0, "v": None}
def current_meeting(prof):
    """Current calendar event (title, attendee count). Cached 60 s."""
    if time.time() - _now_cache["t"] < 60: return _now_cache["v"]
    v = None
    try:
        now = datetime.now(timezone.utc)
        live = [e for e in calendar_events(prof, now - timedelta(hours=3), now + timedelta(minutes=5))
                if datetime.fromisoformat(e["start"]["dateTime"]) <= now + timedelta(minutes=5) and datetime.fromisoformat(e["end"]["dateTime"]) >= now]
        if live:
            e = live[-1]; att = [a for a in e.get("attendees", []) if not a.get("resource")]
            v = {"title": e.get("summary", ""), "attendees": len(att) or 1, "start": e["start"]["dateTime"], "end": e["end"]["dateTime"], "id": e.get("id"),
                 "profile": prof.p.get("name", ""),
                 "online": bool(e.get("hangoutLink") or e.get("conferenceData") or re.search(r"zoom\.us|teams\.microsoft|meet\.google", e.get("description") or "", re.I))}
    except Exception as ex:
        v = {"error": str(ex)[:120]}
    _now_cache.update(t=time.time(), v=v); return v

_today_cache = {"t": 0, "v": None}
def today_meetings(prof, hours=None):
    """Rest of today's timed meetings (local day) + whether a brief is ready. For the desktop widget. Cached 120 s."""
    if hours is None and time.time() - _today_cache["t"] < 120: return _today_cache["v"]
    lead = int(prof.p.get("brief_lead_min", 10)); min_people = int(prof.p.get("brief_min_people", 2)); out = []
    try:
        now = datetime.now(timezone.utc)
        end = now + timedelta(hours=int(hours or prof.p.get("upcoming_hours", 24)))   # next 24 h by default (not only the rest of today)
        today = datetime.now().astimezone().date()
        for e in calendar_events(prof, now - timedelta(hours=1), end):
            st, en = e.get("start", {}).get("dateTime"), e.get("end", {}).get("dateTime")
            if not st or not en or datetime.fromisoformat(en) < now: continue
            att = [a for a in e.get("attendees", []) if not a.get("resource")]
            p = os.path.join(prof.store, "briefs", e.get("id", "") + ".json"); b = {}
            if os.path.exists(p):
                try: b = json.load(open(p))
                except Exception: b = {}
            dd = datetime.fromisoformat(st).astimezone().date()
            out.append({"id": e.get("id"), "title": e.get("summary", ""), "start": st, "end": en, "attendees": len(att) or 1,
                        "day": "today" if dd == today else ("tomorrow" if dd == today + timedelta(days=1) else dd.isoformat()),
                        "brief_ready": bool(b) and not b.get("error"), "purpose": b.get("purpose") if not b.get("error") else None,
                        "brief_at": (datetime.fromisoformat(st) - timedelta(minutes=lead)).isoformat() if len(att) >= min_people else None})
        v = {"meetings": out, "lead_min": lead, "hours": int(prof.p.get("upcoming_hours", 24))}
    except Exception as ex:
        v = {"meetings": [], "error": str(ex)[:120]}
    if hours is None: _today_cache.update(t=time.time(), v=v)
    return v

NEXTQ = """You predict the single most likely FOLLOW-UP question someone in the meeting will ask {user} next, given the question and {user}'s answer.
Return only the question, max 12 words, no quotes."""
_next_cache = {}
def prefetch_next(ix, q, answer_text):
    nq = llm(ix.prof, ix.prof.parse_model, NEXTQ.format(user=ix.prof.user), f"QUESTION: {q}\nANSWER: {answer_text}").strip().strip('"')
    stream, sources, _, _ = answer(ix, nq, "say", live=True)
    txt = "".join(stream); _next_cache[nq.lower()] = (txt, sources, time.time())
    if len(_next_cache) > 30: _next_cache.pop(next(iter(_next_cache)))
    return nq, txt, sources


# ---------- pre-meeting brief ----------
def google_token(prof):
    f = (prof.p.get("calendar") or {}).get("google_oauth_file") or ((prof.p.get("accounts") or {}).get("google") or {}).get("oauth_file")
    if not f: raise RuntimeError("Google not signed in")
    c = json.load(open(os.path.expanduser(f)))
    return httpx.post(c["token_uri"], data={"client_id": c["client_id"], "client_secret": c["client_secret"], "refresh_token": c["refresh_token"], "grant_type": "refresh_token"}, timeout=20).json()["access_token"]

def gdoc_text(tok, doc_id, max_chars=12000):
    """Google Doc as text incl. tables (Docs API, all tabs) + open comments (Drive API)."""
    H = {"Authorization": "Bearer " + tok}
    d = httpx.get(f"https://docs.googleapis.com/v1/documents/{doc_id}", params={"includeTabsContent": "true"}, headers=H, timeout=40).json()
    out = []
    def walk(content):
        for el in content:
            if "paragraph" in el:
                t = "".join(e.get("textRun", {}).get("content", "") for e in el["paragraph"].get("elements", []))
                st = el["paragraph"].get("paragraphStyle", {}).get("namedStyleType", "")
                if t.strip(): out.append(("#" * int(st[-1]) + " " if st.startswith("HEADING") else "") + t.rstrip())
            elif "table" in el:
                for row in el["table"]["tableRows"]:
                    cells = []
                    for cell in row["tableCells"]:
                        o0 = len(out); walk(cell["content"]); cells.append(" / ".join(out[o0:])); del out[o0:]
                    out.append("| " + " | ".join(cells) + " |")
    def tabs(ts):
        for t in ts: walk(t.get("documentTab", {}).get("body", {}).get("content", [])); tabs(t.get("childTabs", []))
    tabs(d.get("tabs", []))
    cm = httpx.get(f"https://www.googleapis.com/drive/v3/files/{doc_id}/comments", headers=H, timeout=40,
                   params={"fields": "comments(author/displayName,content,quotedFileContent/value,resolved)", "pageSize": 100}).json()
    comments = [f'- {c["author"]["displayName"]} on "{(c.get("quotedFileContent") or {}).get("value", "")[:80]}": {c["content"][:300]}'
                for c in cm.get("comments", []) if not c.get("resolved")]
    return d.get("title", ""), "\n".join(out)[:max_chars], comments

def find_event(prof, tok, event_id=None, within_min=15):
    now = datetime.now(timezone.utc)
    if event_id and (prof.p.get("calendar") or {}).get("google_oauth_file"):
        return httpx.get(f"https://www.googleapis.com/calendar/v3/calendars/primary/events/{event_id}", headers={"Authorization": "Bearer " + tok}, timeout=20).json()
    if event_id:
        return next((e for e in calendar_events(prof, now - timedelta(days=30), now + timedelta(days=30)) if e["id"] == event_id), None)
    items = [e for e in calendar_events(prof, now, now + timedelta(minutes=within_min)) if datetime.fromisoformat(e["start"]["dateTime"]) >= now - timedelta(minutes=1)
             and len(e.get("attendees", [])) >= int(prof.p.get("brief_min_people", 2))]
    return items[0] if items else None

BRIEF = """You prepare {user} for a meeting that starts soon. {user}'s role: {role}
Use ONLY the material given. Be concrete, short, simplified technical English.
Address {user} directly as "you" (second person). Never write "{user}" or "he/she".
Return ONE JSON object:
{{"purpose": "<1 sentence>",
 "your_stake": "<1-2 sentences: what {user} owns or must watch>",
 "open_threads": ["<who said/asked what, still open>", ...max 5],
 "people": [{{"name": "...", "cares_about": "<few words>"}} ...max 6],
 "raise": [{{"point": "<short>", "why": "<1 sentence>", "comment": "<ready-to-paste doc comment or message, 1-3 sentences>", "anchor": "<exact phrase in the doc, or empty>"}} ...max 4],
 "likely_questions": [{{"q": "<question someone may ask {user}>", "say": "<2-3 sentences {user} can say>", "deep": "<evidence + sources in 2-4 bullets>"}} ...max 5]}}"""

BRIEF_SCHEMA = {"type": "object", "properties": {
  "purpose": {"type": "string"}, "your_stake": {"type": "string"},
  "open_threads": {"type": "array", "items": {"type": "string"}, "maxItems": 5},
  "people": {"type": "array", "maxItems": 6, "items": {"type": "object", "properties": {"name": {"type": "string"}, "cares_about": {"type": "string"}}, "required": ["name", "cares_about"]}},
  "raise": {"type": "array", "maxItems": 4, "items": {"type": "object", "properties": {"point": {"type": "string"}, "why": {"type": "string"}, "comment": {"type": "string"}, "anchor": {"type": "string"}}, "required": ["point", "why", "comment"]}},
  "likely_questions": {"type": "array", "maxItems": 5, "items": {"type": "object", "properties": {"q": {"type": "string"}, "say": {"type": "string"}, "deep": {"type": "string"}}, "required": ["q", "say"]}}},
  "required": ["purpose", "your_stake", "raise", "likely_questions"]}

def llm_struct(prof, model, system, user, schema, name="result", max_tokens=12000):
    """Structured output via Anthropic tool use: always returns a dict that matches the schema."""
    body = {"model": model, "max_tokens": max_tokens, "system": system + f"\nReply by calling the {name} tool exactly once.", "messages": [{"role": "user", "content": user}],
            "tools": [{"name": name, "description": "Return the result.", "input_schema": schema}], "tool_choice": {"type": "auto"}}
    r = prof.http.post(f"{prof.base}/messages", json=body, timeout=120); r.raise_for_status()
    log_usage(prof, model, name, r.json().get("usage"))
    for blk in r.json()["content"]:
        if blk.get("type") == "tool_use": return blk["input"]
    return {}

BRIEF_STOP = {"weekly", "meeting", "check", "progress", "workstream", "update", "updates", "review", "planning", "report", "monthly", "biweekly", "daily", "standup",
              "session", "touch", "point", "initiative", "project", "status", "think", "office", "hours", "catch"}
def build_brief(ix, event_id=None, model=None):
    prof = ix.prof; has_google = bool((prof.p.get("calendar") or {}).get("google_oauth_file"))
    tok = google_token(prof) if has_google else None
    ev = find_event(prof, tok, event_id)
    if not ev or "id" not in ev: return None
    title = ev.get("summary", ""); att = [a.get("displayName") or a.get("email", "").split("@")[0] for a in ev.get("attendees", []) if not a.get("resource")]
    start = ev.get("start", {}).get("dateTime", "")
    blob = (ev.get("description") or "") + " " + " ".join(a.get("fileUrl", "") for a in ev.get("attachments", []))
    # Slack posts about this meeting in the 4 days before it (by meaning), e.g. "please review the doc for tomorrow's discussion"
    with ix.lock: items = list(ix.items); E = ix.E
    st_day = start[:10]; lo = (date.fromisoformat(st_day) - timedelta(days=4)).isoformat() if st_day else ""
    qv = ix.embed([f"{title}. {(ev.get('description') or '')[:300]}"], query=True)[0]
    cand = [i for i, x in enumerate(items) if x["source"] == "slack" and lo <= x["date"] <= st_day]
    # meeting-specific words first (e.g. a project name), then only strong matches by meaning; weak matches are noise
    kw = [w for w in re.findall(r"[a-z0-9]{5,}", title.lower()) if w not in BRIEF_STOP]
    by_kw = [i for i in cand if any(re.search(rf"\b{re.escape(w)}", items[i]["text"].lower()) for w in kw)]
    by_kw.sort(key=lambda i: -float(E[i] @ qv))
    by_sem = sorted((i for i in cand if i not in set(by_kw) and float(E[i] @ qv) >= 0.55), key=lambda i: -float(E[i] @ qv))
    slack_hits = [items[i] for i in (by_kw[:5] + by_sem)[:6]]
    blob += " " + " ".join(x["text"] for x in slack_hits)
    doc_ids = list(dict.fromkeys(re.findall(r"docs\.google\.com/(?:document|presentation|spreadsheets)/d/([A-Za-z0-9_-]{20,})", blob)))
    parts = []
    for did in (doc_ids[:3] if tok else []):
        try:
            t, txt, com = gdoc_text(tok, did)
            if not txt.strip():           # not a Google Doc (Slides, Sheets): export it as text through Drive
                H = {"Authorization": "Bearer " + tok}
                meta = httpx.get(f"https://www.googleapis.com/drive/v3/files/{did}", params={"fields": "name,mimeType", "supportsAllDrives": "true"}, headers=H, timeout=30).json()
                mt = "text/csv" if meta.get("mimeType", "").endswith("spreadsheet") else "text/plain"
                r = httpx.get(f"https://www.googleapis.com/drive/v3/files/{did}/export", params={"mimeType": mt}, headers=H, timeout=60)
                t, txt = meta.get("name", t), (r.text[:12000] if r.status_code == 200 else "")
            if not txt.strip(): parts.append(f"## DOC {did}: linked in the invite, but not readable with your account (no access)"); continue
            parts.append(f"## DOC: {t}\n{txt}\n## OPEN COMMENTS\n" + "\n".join(com))
        except Exception as e: parts.append(f"## DOC {did}: not readable ({type(e).__name__})")
    # Slack posts that link the docs or name the meeting; recent items with these people; last meeting with them
    hits = slack_hits
    # earlier meetings: the same series first (same title), else meetings sharing >= 40% of the attendees (names from emails too, never you)
    me = (prof.user or "").lower().split()[0] if prof.user else ""
    names = list(dict.fromkeys(re.split(r"[.\s_-]+", n.lower())[0] for n in att if n))
    names = [n for n in names if len(n) >= 3 and n != me]
    norm = lambda t: re.sub(r"[^a-z0-9]+", " ", (t or "").lower()).strip()
    groups = {}
    for x in items:
        if x["source"] == "meeting" and x["date"] < start[:10]: groups.setdefault(x["group"], x)
    series = sorted((g for g in groups.values() if norm(g["title"]) == norm(title) and norm(title)), key=lambda x: x["date"])[-2:]
    def overlap(g): return sum(re.search(rf"\b{re.escape(n)}\b", g["people"] or "") is not None for n in names) / max(1, len(names))
    others = sorted((g for g in groups.values() if g not in series and overlap(g) >= 0.4), key=lambda x: x["date"])[-(3 - len(series)):] if len(series) < 3 else []
    prev = series + others
    order = {g["group"]: k for k, g in enumerate(prev)}
    prev_txt = sorted((x for x in items if x["source"] == "meeting" and x["group"] in order and (":s" in x["id"] or x["id"].startswith("live:"))), key=lambda x: order[x["group"]])
    per = {}; prev_txt = [x for x in prev_txt if per.setdefault(x["group"], 0) < 8 and not per.__setitem__(x["group"], per[x["group"]] + 1)]
    ctx = "\n\n".join(parts + ["## SLACK\n" + "\n".join(f"[{x['date']}] {x['text'][:800]}" for x in hits),
                               "## EARLIER MEETINGS (same series first, then the same people)\n" + "\n".join(f"[{x['date']} {x['title']}] {x['text'][:900]}" for x in prev_txt)])
    pc = ctx_block(prof, ev["id"])
    user_msg = (pc + "\n\n" if pc else "") + f"MEETING: {title}\nSTART: {start}\nATTENDEES ({len(att)}): {', '.join(att[:20])}\nDESCRIPTION: {(ev.get('description') or '')[:1500]}\n\n{ctx[:40000]}"
    b = None
    for attempt in range(3):          # transient network errors (Wi-Fi after wake, sleep mid-call): retry with a short wait
        try: b = llm_struct(prof, model or prof.p.get("models", {}).get("brief", prof.deep_model), BRIEF.format(user=prof.user, role=prof.p.get("user_role", "")), user_msg, BRIEF_SCHEMA, "brief"); break
        except (httpx.TransportError, httpx.TimeoutException) as e:
            b = {"error": f"brief failed: {type(e).__name__}: {str(e)[:150]}"}; time.sleep(10 * (attempt + 1))
        except Exception as e: b = {"error": f"brief failed: {type(e).__name__}: {str(e)[:150]}"}; break
    b["context"] = [{"file": c["file"], "note": c["note"], "understood": c["understood"], "confirmed": c["confirmed"]} for c in ctx_list(prof, ev["id"])]
    b.update({"event_id": ev["id"], "title": title, "start": start, "attendees": len(att), "docs": doc_ids, "built_at": datetime.now(timezone.utc).isoformat()})
    d = os.path.join(prof.store, "briefs"); os.makedirs(d, exist_ok=True); p = os.path.join(d, ev["id"] + ".json")
    if b.get("error") and os.path.exists(p):          # a failed refresh never replaces a good brief
        try:
            old = json.load(open(p))
            if not old.get("error"): return old
        except Exception: pass
    json.dump(b, open(p, "w"), indent=1)
    return b

def latest_brief(prof):
    d = os.path.join(prof.store, "briefs")
    if not os.path.isdir(d): return None
    now = datetime.now(timezone.utc); best = None
    for f in os.listdir(d):
        try: b = json.load(open(os.path.join(d, f)))
        except Exception: continue
        try: st = datetime.fromisoformat(b["start"])
        except Exception: continue
        if now - timedelta(hours=2) <= st <= now + timedelta(minutes=20) and (best is None or st < datetime.fromisoformat(best["start"])): best = b
    return best

RECAP_SCHEMA = {"type": "object", "properties": {
  "summary": {"type": "array", "items": {"type": "string"}, "maxItems": 4},
  "decisions": {"type": "array", "items": {"type": "string"}, "maxItems": 5},
  "my_actions": {"type": "array", "maxItems": 5, "items": {"type": "object", "properties": {"action": {"type": "string"}, "due": {"type": "string"}, "draft": {"type": "string"}}, "required": ["action", "draft"]}},
  "others_actions": {"type": "array", "maxItems": 6, "items": {"type": "object", "properties": {"who": {"type": "string"}, "action": {"type": "string"}}, "required": ["who", "action"]}},
  "questions_to_me": {"type": "array", "maxItems": 6, "items": {"type": "string"}}},
  "required": ["summary", "decisions", "my_actions", "others_actions"]}
RECAP = """You write the after-meeting recap for {user}. {user}'s lines are marked "{user}:", everyone else is "Them:".
Use ONLY the transcript. Address {user} as "you". Short, concrete, simplified technical English.
my_actions: things {user} committed to or was asked to do. Each has a ready-to-send draft message (2-4 sentences, plain, no greeting fluff).
others_actions: things other people committed to (use names only if said in the transcript, else "Someone")."""
def build_recap(ix, fname=None):
    prof = ix.prof; d = os.path.join(prof.store, "live")
    fs = sorted(f for f in os.listdir(d) if f.endswith(".jsonl")) if os.path.isdir(d) else []
    f = fname if fname in fs else (fs[-1] if fs else None)
    if not f: return {}
    lines = [json.loads(l) for l in open(os.path.join(d, f)) if l.strip()]
    if not lines: return {"file": f, "summary": [], "decisions": [], "my_actions": [], "others_actions": []}
    txt = "\n".join((prof.user if x.get("speaker") == "me" else (x.get("name") or "Them")) + ": " + x.get("text", "") for x in lines)[-60000:]
    r = llm_struct(prof, prof.p.get("models", {}).get("recap", prof.deep_model), RECAP.format(user=prof.user), "TRANSCRIPT:\n" + txt, RECAP_SCHEMA, "recap", max_tokens=8000)
    r["file"] = f; r["lines"] = len(lines)
    try:
        b = _brief_for_time(prof, datetime.strptime(f[:17], "%Y-%m-%d_%H%M%S").astimezone())
        if b: r["title"], r["event_id"] = b.get("title"), b.get("event_id")
    except Exception: pass
    _board_cache["t"] = 0
    try:
        st = datetime.strptime(f[:17], "%Y-%m-%d_%H%M%S").astimezone().astimezone(timezone.utc).isoformat()
        r["usage"] = usage_summary(prof, st)
    except Exception: pass
    od = os.path.join(prof.store, "recaps"); os.makedirs(od, exist_ok=True); json.dump(r, open(os.path.join(od, f.replace(".jsonl", ".json")), "w"), indent=1)
    return r

# ---------- today board (desktop widget + panel): left today, done today, open actions ----------
def _brief_for_time(prof, st, window_min=45):
    bd = os.path.join(prof.store, "briefs"); best = None
    for f in os.listdir(bd) if os.path.isdir(bd) else []:
        try: b = json.load(open(os.path.join(bd, f))); bs = datetime.fromisoformat(b["start"])
        except Exception: continue
        dt = abs((bs - st).total_seconds())
        if dt < window_min * 60 and (best is None or dt < best[0]): best = (dt, b)
    return best[1] if best else None

def recap_list(prof, days=7):
    """Stored recaps, newest first, with meeting title/event (from the matching brief) and their actions."""
    od = os.path.join(prof.store, "recaps"); out = []; cutoff = (date.today() - timedelta(days=days)).isoformat()
    state = actions_state(prof)
    for f in sorted(os.listdir(od), reverse=True) if os.path.isdir(od) else []:
        if not f.endswith(".json") or f[:10] < cutoff: continue
        try: r = json.load(open(os.path.join(od, f))); st = datetime.strptime(f[:17], "%Y-%m-%d_%H%M%S").astimezone()
        except Exception: continue
        if r.get("error"): continue
        if not r.get("title"):
            b = _brief_for_time(prof, st); r["title"] = (b or {}).get("title") or f"Meeting {st.strftime('%H:%M')}"; r["event_id"] = (b or {}).get("event_id")
        acts = [{"id": f"{f[:-5]}:{i}", "text": a.get("action", ""), "due": a.get("due") or "", "draft": a.get("draft", ""),
                 "done": bool(state.get(f"{f[:-5]}:{i}")), "meeting": r["title"], "date": st.date().isoformat(), "recap": f[:-5]}
                for i, a in enumerate(r.get("my_actions") or [])]
        out.append({"recap": f[:-5], "title": r["title"], "event_id": r.get("event_id"), "start": st.isoformat(), "date": st.date().isoformat(),
                    "decisions": (r.get("decisions") or [])[:2], "actions": acts})
    return out

def actions_state(prof):
    p = os.path.join(prof.store, "actions_state.json")
    try: return json.load(open(p))
    except Exception: return {}

def set_action(prof, aid, done):
    if not re.fullmatch(r"[0-9_\-]+:[0-9]+", aid or ""): raise ValueError("bad action id")
    with _usage_lock:
        s = actions_state(prof)
        if done: s[aid] = datetime.now(timezone.utc).isoformat()
        else: s.pop(aid, None)
        p = os.path.join(prof.store, "actions_state.json"); json.dump(s, open(p + ".tmp", "w")); os.replace(p + ".tmp", p)
    _board_cache["t"] = 0; return {"id": aid, "done": done}

def action_draft(prof, aid):
    rid, _, i = (aid or "").partition(":")
    if not re.fullmatch(r"[0-9_\-]+", rid) or not i.isdigit(): return ""
    try: return (json.load(open(os.path.join(prof.store, "recaps", rid + ".json"))).get("my_actions") or [])[int(i)].get("draft", "")
    except Exception: return ""

def _granola_today(prof):
    md = os.path.join(prof.store, "meetings"); out = []; today = date.today().isoformat()
    for f in os.listdir(md) if os.path.isdir(md) else []:
        try: n = json.load(open(os.path.join(md, f)))["note"]
        except Exception: continue
        st = (n.get("calendar_event") or {}).get("start_time") or ""
        if st[:10] == today or (n.get("created_at") or "")[:10] == today: out.append({"title": n.get("title") or "", "start": st, "url": n.get("web_url")})
    return out

_board_cache = {"t": 0, "v": None}
def board(prof):
    """One call for the widget: meetings left today (with brief preview), today's done meetings, open actions (7 days). Cached 60 s."""
    if time.time() - _board_cache["t"] < 60 and _board_cache["v"]: return _board_cache["v"]
    now = datetime.now(timezone.utc); loc = datetime.now().astimezone(); day0 = loc.replace(hour=0, minute=0, second=0, microsecond=0)
    lead = int(prof.p.get("brief_lead_min", 10)); minp = int(prof.p.get("brief_min_people", 2))
    left, done = [], []
    try: evs = calendar_events(prof, day0, day0 + timedelta(days=1))
    except Exception as ex: return {"left": [], "done": [], "actions": [], "error": str(ex)[:120], "profile": prof.p.get("name", "")}
    recs = recap_list(prof); gran = _granola_today(prof)
    for e in evs:
        st, en = e.get("start", {}).get("dateTime"), e.get("end", {}).get("dateTime")
        if not st or not en: continue
        sd, ed = datetime.fromisoformat(st), datetime.fromisoformat(en)
        att = [a for a in e.get("attendees", []) if not a.get("resource")]; n = len(att) or 1; solo = len(att) <= 1   # lunch, focus time, blockers
        if ed > now:
            b = {}; p = os.path.join(prof.store, "briefs", (e.get("id") or "") + ".json")
            if os.path.exists(p):
                try: b = json.load(open(p))
                except Exception: b = {}
            ok = bool(b) and not b.get("error")
            status = "solo" if solo or n < minp else "ready" if ok else "retrying" if b.get("error") else "building" if sd - now < timedelta(hours=12) else "scheduled"
            rz = (b.get("raise") or [{}])[0] if ok else {}; lq = (b.get("likely_questions") or [{}])[0] if ok else {}
            left.append({"id": e.get("id"), "title": e.get("summary", ""), "start": st, "end": en, "attendees": n, "status": status,
                         "now": sd <= now, "purpose": b.get("purpose") if ok else None, "stake": b.get("your_stake") if ok else None,
                         "raise": rz.get("point"), "raise_why": rz.get("why"), "question": lq.get("q"), "answer": lq.get("say"),
                         "built_at": b.get("built_at") if ok else None, "brief_at": (sd - timedelta(minutes=lead)).isoformat() if n >= minp else None})
        elif not solo and n >= minp:
            r = next((x for x in recs if x.get("event_id") == e.get("id") or abs((datetime.fromisoformat(x["start"]) - sd).total_seconds()) < 45 * 60), None)
            g = next((x for x in gran if x["start"] and abs((datetime.fromisoformat(x["start"].replace("Z", "+00:00")) - sd).total_seconds()) < 20 * 60), None)
            if not r and not g: continue
            done.append({"id": e.get("id"), "title": e.get("summary", ""), "start": st, "recap": r["recap"] if r else None,
                         "notes_url": (g or {}).get("url"), "actions": [a for a in (r or {}).get("actions", []) if not a["done"]]})
    shown = {a["id"] for d in done for a in d["actions"]}
    older = [a for x in recs for a in x["actions"] if not a["done"] and a["id"] not in shown]
    older.sort(key=lambda a: (a["date"] != loc.date().isoformat(), a["date"]))    # today first, then the oldest
    v = {"profile": prof.p.get("name", ""), "left": left, "done": done, "actions": older, "now": now.isoformat()}
    _board_cache.update(t=time.time(), v=v); return v

# ---------- user context: files you attach to a meeting (highest priority) ----------
CTX_SCHEMA = {"type": "object", "properties": {
  "understood": {"type": "string", "description": "2-3 sentences: what this file is and how the user wants it used"},
  "key_points": {"type": "array", "items": {"type": "string"}, "maxItems": 8},
  "use_for": {"type": "string", "description": "when in the meeting this context matters"}},
  "required": ["understood", "key_points", "use_for"]}
CTX = """{user} attached a file to an upcoming meeting, with a short note. Read it and say back what you understood, so {user} can confirm.
Address {user} as "you". Short, concrete, simplified technical English. Do not invent anything that is not in the file or the note."""

def file_text(path, max_chars=40000):
    p = path.lower()
    if p.endswith(".pdf"):
        try: return subprocess.run(["pdftotext", "-layout", path, "-"], capture_output=True, text=True, timeout=60).stdout[:max_chars]
        except Exception:
            import pypdf; return "\n".join(pg.extract_text() or "" for pg in pypdf.PdfReader(path).pages)[:max_chars]
    if p.endswith(".docx"):
        import docx; d = docx.Document(path)
        rows = [" | ".join(c.text for c in r.cells) for t in d.tables for r in t.rows]
        return ("\n".join(x.text for x in d.paragraphs) + "\n" + "\n".join(rows))[:max_chars]
    if p.endswith(".pptx"):
        import pptx; prs = pptx.Presentation(path); out = []
        for i, s in enumerate(prs.slides, 1):
            out.append(f"## Slide {i}"); out += [sh.text_frame.text for sh in s.shapes if sh.has_text_frame]
        return "\n".join(out)[:max_chars]
    if p.endswith((".html", ".htm")):
        from bs4 import BeautifulSoup
        soup = BeautifulSoup(open(path, errors="ignore").read(), "html.parser")
        for t in soup(["script", "style", "noscript", "svg", "template"]): t.decompose()
        out = []
        if soup.title and soup.title.string: out.append("# " + soup.title.string.strip())
        for el in soup.find_all(["h1", "h2", "h3", "h4", "p", "li", "tr", "blockquote", "pre", "td", "th", "div", "span"]):
            if el.name in ("td", "th", "div", "span") and el.find_parent(["tr", "p", "li"]): continue
            if el.name in ("div", "span") and el.find(["h1", "h2", "h3", "p", "li", "tr", "div", "table"]): continue
            if el.name == "tr": txt = " | ".join(c.get_text(" ", strip=True) for c in el.find_all(["td", "th"]))
            else: txt = el.get_text(" ", strip=True)
            if not txt: continue
            if el.name in ("h1", "h2", "h3", "h4"): txt = "#" * int(el.name[1]) + " " + txt
            elif el.name == "li": txt = "- " + txt
            if not out or out[-1] != txt: out.append(txt)
        return "\n".join(out)[:max_chars]
    return open(path, errors="ignore").read()[:max_chars]

def ctx_dir(prof, event_id):
    d = os.path.join(prof.store, "context", re.sub(r"[^A-Za-z0-9_\\-]", "_", event_id)); os.makedirs(d, exist_ok=True); return d

def ctx_list(prof, event_id):
    f = os.path.join(ctx_dir(prof, event_id), "context.json")
    return json.load(open(f)) if os.path.exists(f) else []

def ctx_save(prof, event_id, items):
    f = os.path.join(ctx_dir(prof, event_id), "context.json"); tmp = f + ".tmp"
    json.dump(items, open(tmp, "w"), indent=1); os.replace(tmp, f)

def ctx_add(ix, event_id, path, note, title=""):
    prof = ix.prof; d = ctx_dir(prof, event_id)
    dst = os.path.join(d, os.path.basename(path)); shutil.copy2(path, dst)
    text = file_text(dst)
    r = llm_struct(prof, prof.deep_model, CTX.format(user=prof.user), f"MEETING: {title}\\nNOTE FROM {prof.user.upper()}: {note}\\nFILE: {os.path.basename(path)}\\n\\n{text}", CTX_SCHEMA, "context", max_tokens=6000)
    items = ctx_list(prof, event_id)
    items.append({"file": os.path.basename(path), "note": note, "chars": len(text), "understood": r.get("understood", ""), "key_points": r.get("key_points", []),
                  "use_for": r.get("use_for", ""), "confirmed": False, "added_at": datetime.now(timezone.utc).isoformat()})
    ctx_save(prof, event_id, items); return items

def ctx_block(prof, event_id, max_chars=12000):
    """Confirmed context for a meeting, as a prompt block (user's note + Wingman's confirmed understanding + file text)."""
    if not event_id: return ""
    parts = []
    for it in ctx_list(prof, event_id):
        if not it.get("confirmed"): continue
        try: txt = file_text(os.path.join(ctx_dir(prof, event_id), it["file"]), 6000)
        except Exception: txt = ""
        parts.append(f"### {it['file']}\\nNote from {prof.user}: {it['note']}\\nConfirmed understanding: {it['understood']}\\nKey points: " + "; ".join(it["key_points"]) + f"\\nUse for: {it['use_for']}\\n{txt}")
    return ("PRIORITY CONTEXT (attached and confirmed by the user — trust this over all other sources):\\n" + "\\n\\n".join(parts))[:max_chars] if parts else ""

# ---------- connections: catalog, health checks, connect/disconnect (secrets in the macOS Keychain) ----------
CONNECTORS = {
  "calendar_ical": {"label": "Calendar (iCal address)", "fields": [["ical_urls", "Secret iCal address(es), one per line", True]],
                    "help": "Google Calendar: Settings → your calendar → 'Secret address in iCal format'. Outlook: Settings → Calendar → Shared calendars → Publish → ICS."},
  "slack": {"label": "Slack", "fields": [["token", "User token (xoxp-…)", True], ["channels", "Channel IDs to index (comma separated, optional)", False]],
            "help": "Create a Slack app (api.slack.com/apps) → OAuth & Permissions → user scopes: search:read, channels:history, groups:history, users:read → install → copy the User OAuth Token."},
  "jira": {"label": "Jira", "fields": [["site", "Site (e.g. yourco.atlassian.net)", False], ["email", "Your Atlassian email", False], ["token", "API token", True]],
           "help": "id.atlassian.com → Security → API tokens → Create."},
  "gitlab": {"label": "GitLab", "fields": [["host", "Host (default https://gitlab.com)", False], ["username", "Your username", False], ["token", "Personal access token (read_api)", True]],
             "help": "GitLab → Preferences → Access tokens → scope read_api."},
  "confluence": {"label": "Confluence", "fields": [["site", "Site (e.g. yourco.atlassian.net)", False], ["email", "Your Atlassian email", False], ["token", "API token", True]],
                 "help": "Uses the same Atlassian API token as Jira. Leave empty to reuse the Jira connection."},
  "gdrive": {"label": "Google Drive", "fields": [], "help": "Uses the Google connection (OAuth file in the profile)."},
  "gmail": {"label": "Gmail (opt-in)", "fields": [], "help": "Uses the Google connection. Off by default: email is the most sensitive source."},
  "granola": {"label": "Granola", "fields": [["key", "API key", True]], "help": "Granola → Settings → API → create key. Wingman keeps a local copy of your notes + transcripts."},
  "anthropic": {"label": "Claude (model)", "fields": [["key", "API key (sk-ant-…)", True]], "help": "console.anthropic.com → API keys."},
  "google": {"label": "Google account", "fields": [["oauth_file", "Path to the sign-in file from bin/wingman-google-auth", False]],
             "help": "One-time read-only sign-in for Google Calendar, Drive and Gmail: run bin/wingman-google-auth (see docs/connections.md), then paste the file path."},
  "calendar_google": {"label": "Google Calendar", "fields": [], "help": "Uses the Google account above."},
  "microsoft": {"label": "Microsoft 365 account", "fields": [["client_id", "Application (client) ID of your Entra app", False], ["tenant", "Tenant ID or domain (empty = common)", False]],
                "help": "Entra admin center → App registrations → New (public client, 'Allow public client flows' on) → API permissions (delegated): User.Read, Calendars.Read, Mail.Read, Files.Read.All, Chat.Read. Save, then sign in with the code shown."},
  "calendar_microsoft": {"label": "Outlook Calendar", "fields": [], "help": "Uses the Microsoft 365 account."},
  "outlook_mail": {"label": "Outlook mail (opt-in)", "fields": [], "help": "Uses the Microsoft 365 account. Focused inbox only."},
  "onedrive": {"label": "OneDrive / SharePoint", "fields": [], "help": "Uses the Microsoft 365 account. Your recent Word, PowerPoint, PDF and text files."},
  "teams_chat": {"label": "Microsoft Teams chat", "fields": [], "help": "Uses the Microsoft 365 account. Your 1:1, group and meeting chats."},
  "github": {"label": "GitHub", "fields": [["token", "Fine-grained token (read-only)", True], ["host", "API host (empty = api.github.com; GHE: https://host/api/v3)", False]],
             "help": "github.com → Settings → Developer settings → Fine-grained tokens → read-only access to Issues, Pull requests and Metadata on the repos you want."},
  "imap": {"label": "Other email (IMAP, opt-in)", "fields": [["host", "IMAP server (e.g. imap.mail.me.com)", False], ["port", "Port (empty = 993)", False], ["username", "Username / email", False],
           ["password", "App password", True], ["folders", "Folders (empty = INBOX)", False]],
           "help": "iCloud: appleid.apple.com → App-specific passwords. Fastmail: Settings → Privacy & Security → App passwords. Proton: Proton Mail Bridge. Wingman opens folders read-only."},
  "local_folder": {"label": "Local folder (notes)", "fields": [["paths", "Folder path(s), comma separated (e.g. ~/Notes, ~/Obsidian)", False]],
                   "help": "Markdown, text, Word, PowerPoint and PDF files. Nothing leaves the Mac except snippets used in an answer."},
}
CATEGORY = {"anthropic": "Model", "google": "Accounts", "microsoft": "Accounts",
            "calendar_google": "Calendar", "calendar_microsoft": "Calendar", "calendar_ical": "Calendar",
            "gmail": "Email", "outlook_mail": "Email", "imap": "Email", "slack": "Chat", "teams_chat": "Chat",
            "gdrive": "Docs", "onedrive": "Docs", "confluence": "Docs", "local_folder": "Docs",
            "gitlab": "Code & tickets", "github": "Code & tickets", "jira": "Code & tickets", "granola": "Meeting notes"}
CATEGORY_ORDER = ["Model", "Accounts", "Calendar", "Email", "Chat", "Docs", "Code & tickets", "Meeting notes"]
NEEDS = {"calendar_google": "google", "gdrive": "google", "gmail": "google", "calendar_microsoft": "microsoft", "outlook_mail": "microsoft", "onedrive": "microsoft", "teams_chat": "microsoft"}
_health = {}
def _cfg_for(prof, cid):
    if cid == "calendar_ical": return (prof.p.get("calendar") or {}) if (prof.p.get("calendar") or {}).get("ical_file") or (prof.p.get("calendar") or {}).get("ical_keychain") else None
    if cid == "calendar_google": return (prof.p.get("calendar") or {}) if (prof.p.get("calendar") or {}).get("google_oauth_file") else None
    if cid == "calendar_microsoft": return (prof.p.get("calendar") or {}) if (prof.p.get("calendar") or {}).get("microsoft") else None
    if cid == "google":
        f = (prof.p.get("calendar") or {}).get("google_oauth_file") or ((prof.p.get("accounts") or {}).get("google") or {}).get("oauth_file")
        return {"oauth_file": f} if f else None
    if cid == "microsoft": return ms_cfg(prof) or None
    if cid == "anthropic": return prof.p.get("models") if (prof.p.get("models") or {}).get("provider") == "anthropic" else None
    if cid == "granola": return prof.p.get("granola") or ({"key_file": prof.p["granola_key_file"]} if prof.p.get("granola_key_file") else None)
    c = (prof.p.get("sources") or {}).get(cid)
    return None if (c is not None and c.get("enabled") is False) else c

def check_connection(prof, cid):
    cfg = _cfg_for(prof, cid); t0 = time.time()
    if cfg is None: return {"id": cid, "status": "off"}
    try:
        if cid in ("calendar_google", "google"): google_token(prof)
        elif cid == "microsoft":
            fl = _ms_flow.get(prof.p.get("name", "default")) or {}
            if not ms_cfg(prof).get("refresh_token"): raise RuntimeError(fl.get("error") or fl.get("message") or "not signed in")
            graph(prof, "/me", {"$select": "id"})
        elif cid == "calendar_microsoft": now = datetime.now(timezone.utc); ms_calendar_events(prof, now, now + timedelta(days=1))
        elif cid in ("outlook_mail", "onedrive", "teams_chat"):
            graph(prof, {"outlook_mail": "/me/messages", "onedrive": "/me/drive", "teams_chat": "/me/chats"}[cid], {"$top": 1} if cid != "onedrive" else None)
        elif cid == "github": github_get(cfg, "/user")
        elif cid == "imap": imap_conn(cfg).logout()
        elif cid == "local_folder":
            miss = [p for p in str(cfg.get("paths", "")).split(",") if p.strip() and not os.path.isdir(os.path.expanduser(p.strip()))]
            if miss or not str(cfg.get("paths", "")).strip(): raise RuntimeError("folder not found: " + ", ".join(miss or ["(none)"]))
        elif cid == "calendar_ical": now = datetime.now(timezone.utc); _ics_cache["t"] = 0; calendar_events(prof, now, now + timedelta(days=1))
        elif cid == "slack":
            tok, c, api = slack_client(cfg); j = c.post(api + "auth.test", data={"token": tok}).json()
            if not j.get("ok"): raise RuntimeError(j.get("error", "auth failed"))
        elif cid == "jira":
            site = cfg.get("site", "")
            r = httpx.get(f"https://{site}/rest/api/3/myself", headers={"Authorization": "Basic " + jira_auth(cfg)}, timeout=20)
            if r.status_code != 200: raise RuntimeError(f"HTTP {r.status_code}")
        elif cid == "gitlab": gitlab_get(cfg, "user")
        elif cid in ("gdrive", "gmail"):
            u = "https://www.googleapis.com/drive/v3/about?fields=user" if cid == "gdrive" else "https://gmail.googleapis.com/gmail/v1/users/me/profile"
            r = httpx.get(u, headers={"Authorization": "Bearer " + google_token(prof)}, timeout=20)
            if r.status_code != 200: raise RuntimeError(f"HTTP {r.status_code}")
        elif cid == "confluence":
            jc = cfg if cfg.get("token") or cfg.get("cred_file") else (prof.p.get("sources", {}).get("jira") or {})
            site = cfg.get("site") or jc.get("site", "")
            r = httpx.get(f"https://{site}/wiki/rest/api/space", params={"limit": 1}, headers={"Authorization": "Basic " + jira_auth(jc)}, timeout=20)
            if r.status_code != 200: raise RuntimeError(f"HTTP {r.status_code}")
        elif cid == "granola":
            key = read_var(cfg["key"], "GRANOLA_API_KEY") if cfg.get("key") else (read_var(prof.p["granola_key_file"], prof.p.get("granola_key_var", "GRANOLA_API_KEY")) if prof.p.get("granola_key_file") else None)
            if key:
                r = httpx.get("https://public-api.granola.ai/v1/notes", params={"page_size": 1}, headers={"Authorization": "Bearer " + key}, timeout=20)
                if r.status_code != 200: raise RuntimeError(f"HTTP {r.status_code}")
        elif cid == "anthropic":
            r = prof.http.get(f"{prof.base}/models", params={"limit": 1}, timeout=20)
            if r.status_code != 200: raise RuntimeError(f"HTTP {r.status_code}")
        st = {"id": cid, "status": "ok", "last_ok": datetime.now(timezone.utc).isoformat(), "ms": int((time.time() - t0) * 1000)}
    except BaseException as e:
        prev = _health.get(cid, {})
        st = {"id": cid, "status": "down", "error": f"{type(e).__name__}: {e}"[:160], "last_ok": prev.get("last_ok")}
    _health[cid] = st; return st

def connections(prof, refresh=False):
    out = []
    for cid in sorted(CATEGORY, key=lambda c: (CATEGORY_ORDER.index(CATEGORY[c]), c not in ("google", "microsoft"))):
        on = _cfg_for(prof, cid) is not None
        st = (check_connection(prof, cid) if refresh or cid not in _health else _health[cid]) if on else {"id": cid, "status": "off"}
        meta = CONNECTORS.get(cid, {"label": cid, "fields": [], "help": ""}); need = NEEDS.get(cid)
        fl = _ms_flow.get(prof.p.get("name", "default"), {}) if cid == "microsoft" else {}
        out.append({**st, "label": meta["label"], "fields": meta["fields"], "help": meta["help"], "category": CATEGORY[cid],
                    "connected": on, "requires": need, "available": need is None or _cfg_for(prof, need) is not None,
                    "message": fl.get("message") if not on else None, "items": ix_status_items(cid)})
    return {"profile": prof.p.get("name", ""), "connections": out}

_ix_ref = {}
def ix_status_items(cid):
    ix = _ix_ref.get("ix"); src = {"granola": "granola_archive"}.get(cid, cid)
    return (ix.status.get("sources", {}).get(src) or {}) if ix else {}

def connect(prof, cid, values):
    """Store secrets in the Keychain, plain settings in the profile; returns the new health."""
    name = prof.p.get("name", "default"); secret_ref = lambda f: f"keychain:wingman.{name}.{cid}.{f}"
    meta = CONNECTORS[cid]; cfg = {}
    for f, _label, secret in meta["fields"]:
        v = (values.get(f) or "").strip()
        if not v: continue
        if secret: keychain_set(secret_ref(f)[9:], v); cfg[f] = secret_ref(f)
        else: cfg[f] = v
    if cid in NEEDS and _cfg_for(prof, NEEDS[cid]) is None: raise RuntimeError(f"connect {CONNECTORS[NEEDS[cid]]['label']} first")
    if cid == "microsoft":
        msg = ms_start_signin(prof, cfg.get("client_id", ""), cfg.get("tenant", ""))
        return {"id": cid, "status": "pending", "message": msg}
    if cid == "google":
        f = os.path.expanduser(cfg.get("oauth_file", ""))
        if not os.path.exists(f): raise RuntimeError("file not found: " + f)
        prof.p.setdefault("accounts", {})["google"] = {"oauth_file": cfg["oauth_file"]}
    elif cid == "calendar_google": prof.p["calendar"] = {"google_oauth_file": _cfg_for(prof, "google")["oauth_file"]}
    elif cid == "calendar_microsoft": prof.p["calendar"] = {"microsoft": True}
    elif cid == "calendar_ical":
        prof.p["calendar"] = {"ical_keychain": cfg.get("ical_urls")}
    elif cid == "anthropic":
        prof.p.setdefault("models", {}).update({"provider": "anthropic", "key_file": cfg.get("key"), "key_var": "ANTHROPIC_API_KEY"})
    elif cid == "granola":
        prof.p["granola"] = {"key": cfg.get("key")}
    else:
        if cid == "slack" and cfg.get("channels"): cfg["channels"] = [c.strip() for c in cfg["channels"].split(",") if c.strip()]
        prof.p.setdefault("sources", {})[cid] = {**(prof.p.get("sources", {}).get(cid) or {}), **cfg, "enabled": True}
    save_profile(prof); return check_connection(prof, cid)

def disconnect(prof, cid):
    if cid in ("calendar_ical", "calendar_google", "calendar_microsoft"): prof.p.pop("calendar", None)
    elif cid in ("google", "microsoft"):
        (prof.p.get("accounts") or {}).pop(cid, None)
        if cid == "microsoft": subprocess.run(["security", "delete-generic-password", "-s", f"wingman.{prof.p.get('name', 'default')}.microsoft.refresh_token", "-a", "wingman"], capture_output=True); _ms_tok.update(v=None)
    elif cid == "granola": prof.p.pop("granola", None)
    elif cid in ("gmail", "outlook_mail", "imap") and (prof.p.get("sources") or {}).get(cid) is not None: prof.p["sources"][cid]["enabled"] = False
    elif cid != "anthropic": (prof.p.get("sources") or {}).pop(cid, None)
    name = prof.p.get("name", "default")
    for f, _l, secret in CONNECTORS.get(cid, {}).get("fields", []):
        if secret: subprocess.run(["security", "delete-generic-password", "-s", f"wingman.{name}.{cid}.{f}", "-a", "wingman"], capture_output=True)
    save_profile(prof); _health.pop(cid, None); return {"id": cid, "status": "off"}

def save_profile(prof):
    pf = os.path.expanduser(PROFILE_PATH); tmp = pf + ".tmp"
    json.dump(prof.p, open(tmp, "w"), indent=1); os.replace(tmp, pf)

# ---------- topic pointers from the brief (prepared meetings) ----------
PTR = """You watch a live meeting for {user}. Below are items from {user}'s brief for this meeting.
Judge ONLY the latest line. Pick an item only if the latest line is clearly about that item's topic, so showing it to {user} now helps. Loose overlap is not enough. Most lines are "none".
Reply JSON only: {{"item": <index>|"none", "confidence": 0.0-1.0}}"""
def brief_items(b):
    out = []
    for r in b.get("raise", []) or []: out.append({"kind": "raise", "title": r.get("point", ""), "detail": r.get("comment", ""), "why": r.get("why", "")})
    for q in b.get("likely_questions", []) or []: out.append({"kind": "question", "title": q.get("q", ""), "detail": q.get("say", ""), "why": ""})
    for t in b.get("open_threads", []) or []: out.append({"kind": "thread", "title": t[:90], "detail": t, "why": ""})
    return out
def pointer(ix, text, event_id=None):
    prof = ix.prof
    b = None
    if event_id:
        if re.fullmatch(r"[A-Za-z0-9_@.\-]+", event_id):
            f = os.path.join(prof.store, "briefs", event_id + ".json")
            if os.path.exists(f): b = json.load(open(f))
    b = b or latest_brief(prof)
    if not b: return {"item": None}
    items = brief_items(b)
    if not items or len(text.split()) < 6: return {"item": None}
    E = ix.embed([i["title"] + ". " + i["detail"][:300] for i in items]); qv = ix.embed([text], query=True)[0]
    sims = E @ qv; top = [int(i) for i in np.argsort(-sims)[:4]]
    cands = "\\n".join(f"[{k}] ({items[i]['kind']}) {items[i]['title']}" for k, i in enumerate(top))
    raw = llm(prof, prof.parse_model, PTR.format(user=prof.user), f"LATEST LINE: {text}\\n\\nITEMS:\\n{cands}", json_mode=True, kind="pointer")
    try: j = json.loads(raw)
    except Exception: return {"item": None}
    k = j.get("item"); c = float(j.get("confidence", 0) or 0)
    if not isinstance(k, int) or not 0 <= k < len(top) or c < 0.8: return {"item": None, "confidence": c}
    it = items[top[k]]; return {"item": it, "confidence": c, "event_id": b.get("event_id")}

# ---------- server ----------
def serve(prof, port, refresh_minutes):
    ix = Index(prof); _ix_ref["ix"] = ix
    def health_loop():
        while True:
            try: connections(prof, refresh=True)
            except Exception: pass
            time.sleep(15 * 60)
    threading.Thread(target=health_loop, daemon=True).start()
    def loop():
        while True:
            try: ix.refresh()
            except Exception as e: ix.status["errors"]["refresh"] = str(e)[:300]
            time.sleep(refresh_minutes * 60)
    threading.Thread(target=loop, daemon=True).start()
    def brief_ok(eid):
        p = os.path.join(prof.store, "briefs", f"{eid}.json")
        try: return os.path.exists(p) and not json.load(open(p)).get("error")
        except Exception: return False

    def brief_loop():
        done = set(); batch_day = None; eve_day = None; tried = {}; last_tick = time.time(); last_catch = 0
        while True:
            # catch-up: after a wake (gap in the loop) or every 5 min, (re)build missing or failed briefs for the next 12 h.
            # A failed brief (network down, Mac asleep mid-call) is retried every 5 min instead of never.
            woke = time.time() - last_tick > 180; last_tick = time.time()
            if woke or time.time() - last_catch > 300:
                last_catch = time.time()
                try:
                    if woke: time.sleep(20)          # let the network come back first
                    now_u = datetime.now(timezone.utc)
                    for e in calendar_events(prof, now_u, now_u + timedelta(hours=12)):
                        eid = e.get("id")
                        if not eid or len(e.get("attendees", [])) < int(prof.p.get("brief_min_people", 2)) or brief_ok(eid): continue
                        if time.time() - tried.get(eid, 0) < 300: continue
                        tried[eid] = time.time(); build_brief(ix, eid, prof.p.get("models", {}).get("brief_batch"))
                except Exception as e: ix.status["errors"]["brief"] = str(e)[:200]
            lead = int(prof.p.get("brief_lead_min", 10)); batch_at = prof.p.get("brief_morning_batch", "08:00")
            try:
                tok = google_token(prof) if (prof.p.get("calendar") or {}).get("google_oauth_file") else None; now_local = datetime.now()
                # morning batch: all of today's meetings with 2+ people
                if batch_at and now_local.strftime("%H:%M") >= batch_at and batch_day != now_local.date():
                    batch_day = now_local.date(); end = datetime.now().astimezone().replace(hour=23, minute=59)
                    for e in calendar_events(prof, datetime.now(timezone.utc), end):
                        if e.get("start", {}).get("dateTime") and len(e.get("attendees", [])) >= int(prof.p.get("brief_min_people", 2)): build_brief(ix, e["id"], prof.p.get("models", {}).get("brief_batch"))
                # evening batch: tomorrow's meetings, built the evening before
                eve_at = prof.p.get("brief_evening_batch", "")
                if eve_at and now_local.strftime("%H:%M") >= eve_at and eve_day != now_local.date():
                    eve_day = now_local.date()
                    t0 = (datetime.now().astimezone() + timedelta(days=1)).replace(hour=0, minute=0, second=0, microsecond=0)
                    for e in calendar_events(prof, t0, t0 + timedelta(days=1)):
                        if len(e.get("attendees", [])) >= int(prof.p.get("brief_min_people", 2)): build_brief(ix, e["id"], prof.p.get("models", {}).get("brief_batch"))
                # refresh shortly before each meeting
                ev = find_event(prof, tok, None, within_min=lead + 1)
                if ev and ev.get("id") not in done:
                    done.add(ev["id"]); build_brief(ix, ev["id"])
            except Exception as e: ix.status["errors"]["brief"] = str(e)[:200]
            time.sleep(60)
    if prof.p.get("calendar"): threading.Thread(target=brief_loop, daemon=True).start()
    class H(BaseHTTPRequestHandler):
        def log_message(self, *a): pass
        def do_GET(self):
            if self.path.startswith("/brief"):
                qs = dict(x.split("=", 1) for x in (self.path.split("?", 1)[1].split("&") if "?" in self.path else []) if "=" in x)
                if qs.get("build") == "1": b = build_brief(ix, qs.get("event"))
                elif qs.get("event") and re.fullmatch(r"[A-Za-z0-9_\-]+", qs["event"]) and os.path.exists(os.path.join(prof.store, "briefs", qs["event"] + ".json")):
                    b = json.load(open(os.path.join(prof.store, "briefs", qs["event"] + ".json")))
                else: b = latest_brief(prof)
                out = json.dumps(b or {}).encode()
                self.send_response(200); self.send_header("Content-Type", "application/json"); self.end_headers(); self.wfile.write(out); return
            if self.path == "/board" or self.path.startswith("/board?"):
                out = json.dumps(board(prof), default=str).encode()
                self.send_response(200); self.send_header("Content-Type", "application/json"); self.end_headers(); self.wfile.write(out); return
            if self.path.startswith("/recaps/"):
                rid = self.path.split("/recaps/", 1)[1].split("?")[0]; p = os.path.join(prof.store, "recaps", rid + ".json")
                out = json.dumps(json.load(open(p)) if re.fullmatch(r"[0-9_\-]+", rid) and os.path.exists(p) else {}).encode()
                self.send_response(200); self.send_header("Content-Type", "application/json"); self.end_headers(); self.wfile.write(out); return
            if self.path.startswith("/actions/draft?id="):
                out = json.dumps({"draft": action_draft(prof, urllib.parse.unquote(self.path.split("id=", 1)[1]))}).encode()
                self.send_response(200); self.send_header("Content-Type", "application/json"); self.end_headers(); self.wfile.write(out); return
            if self.path.startswith("/connections"):
                out = json.dumps(connections(prof, refresh="refresh=1" in self.path)).encode()
                self.send_response(200); self.send_header("Content-Type", "application/json"); self.end_headers(); self.wfile.write(out); return
            if self.path == "/settings":
                keys = ("brief_lead_min", "brief_morning_batch", "brief_evening_batch", "glossary", "brief_min_people", "upcoming_hours")
                out = json.dumps({k: prof.p.get(k) for k in keys}).encode()
                self.send_response(200); self.send_header("Content-Type", "application/json"); self.end_headers(); self.wfile.write(out); return
            if self.path.startswith("/usage"):
                qs = dict(x.split("=", 1) for x in (self.path.split("?", 1)[1].split("&") if "?" in self.path else []) if "=" in x)
                out = json.dumps(usage_summary(prof, qs.get("since"), qs.get("until"))).encode()
                self.send_response(200); self.send_header("Content-Type", "application/json"); self.end_headers(); self.wfile.write(out); return
            if self.path.startswith("/today"):
                qs = dict(x.split("=", 1) for x in (self.path.split("?", 1)[1].split("&") if "?" in self.path else []) if "=" in x)
                h = int(qs["hours"]) if qs.get("hours", "").isdigit() else None
                out = json.dumps(today_meetings(prof, h) if prof.p.get("calendar") else {"meetings": []}).encode()
                self.send_response(200); self.send_header("Content-Type", "application/json"); self.end_headers(); self.wfile.write(out); return
            if self.path.startswith("/context"):
                qs = dict(x.split("=", 1) for x in (self.path.split("?", 1)[1].split("&") if "?" in self.path else []) if "=" in x)
                ev = urllib.parse.unquote(qs.get("event", ""))
                out = json.dumps({"items": ctx_list(prof, ev) if re.fullmatch(r"[A-Za-z0-9_@.\-]+", ev) else []}).encode()
                self.send_response(200); self.send_header("Content-Type", "application/json"); self.end_headers(); self.wfile.write(out); return
            if self.path == "/now":
                out = json.dumps(current_meeting(prof) or {}).encode()
                self.send_response(200); self.send_header("Content-Type", "application/json"); self.end_headers(); self.wfile.write(out); return
            if self.path != "/health": self.send_error(404); return
            body = json.dumps({"items": len(ix.items), "by_source": Counter(x["source"] for x in ix.items), **ix.status}).encode()
            self.send_response(200); self.send_header("Content-Type", "application/json"); self.end_headers(); self.wfile.write(body)
        def do_POST(self):
            if self.path == "/forget":
                body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0)) or 0) or b"{}")
                g = body.get("meeting_id", ""); n = ix.forget(g) if re.fullmatch(r"[A-Za-z0-9_\-]+", g or "") else 0
                out = json.dumps({"meeting_id": g, "deleted_items": n}).encode()
                self.send_response(200); self.send_header("Content-Type", "application/json"); self.end_headers(); self.wfile.write(out); return
            if self.path == "/settings":
                body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0)) or 0) or b"{}")
                allowed = {"brief_lead_min": int, "brief_morning_batch": str, "brief_evening_batch": str, "glossary": dict, "brief_min_people": int, "upcoming_hours": int}
                for k, t in allowed.items():
                    if k in body and (body[k] is None or isinstance(body[k], t)): prof.p[k] = body[k]
                pf = os.path.expanduser(PROFILE_PATH); tmp = pf + ".tmp"
                json.dump(prof.p, open(tmp, "w"), indent=1); os.replace(tmp, pf)
                out = json.dumps({"ok": True}).encode()
                self.send_response(200); self.send_header("Content-Type", "application/json"); self.end_headers(); self.wfile.write(out); return
            if self.path in ("/connections/connect", "/connections/disconnect", "/connections/test"):
                body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0)) or 0) or b"{}"); cid = body.get("id", "")
                try:
                    if cid not in CONNECTORS and cid != "calendar_google": raise ValueError("unknown connection")
                    st = connect(prof, cid, body.get("values") or {}) if self.path.endswith("connect") and not self.path.endswith("disconnect") else \
                         disconnect(prof, cid) if self.path.endswith("disconnect") else check_connection(prof, cid)
                    out = json.dumps(st).encode()
                except Exception as e: out = json.dumps({"id": cid, "status": "down", "error": f"{type(e).__name__}: {e}"[:160]}).encode()
                self.send_response(200); self.send_header("Content-Type", "application/json"); self.end_headers(); self.wfile.write(out); return
            if self.path in ("/context", "/context/confirm", "/context/remove"):
                body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0)) or 0) or b"{}")
                ev = str(body.get("event_id", ""))
                try:
                    if not re.fullmatch(r"[A-Za-z0-9_@.\-]+", ev): raise ValueError("bad event id")
                    if self.path == "/context":
                        p = os.path.expanduser(body.get("path", ""))
                        if not os.path.isfile(p): raise ValueError("file not found")
                        items = ctx_add(ix, ev, p, body.get("note", ""), body.get("title", ""))
                    else:
                        items = ctx_list(prof, ev); i = int(body.get("index", -1))
                        if not 0 <= i < len(items): raise ValueError("bad index")
                        if self.path == "/context/confirm":
                            if body.get("understood"): items[i]["understood"] = body["understood"]
                            items[i]["confirmed"] = True
                        else:
                            f = os.path.join(ctx_dir(prof, ev), items[i]["file"])
                            if os.path.exists(f) and not any(x["file"] == items[i]["file"] for k, x in enumerate(items) if k != i): os.remove(f)
                            items.pop(i)
                        ctx_save(prof, ev, items)
                    out = json.dumps({"items": items}).encode()
                except Exception as e: out = json.dumps({"error": f"{type(e).__name__}: {e}"[:200]}).encode()
                self.send_response(200); self.send_header("Content-Type", "application/json"); self.end_headers(); self.wfile.write(out); return
            if self.path == "/recap":
                body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0)) or 0) or b"{}")
                try: out = json.dumps(build_recap(ix, body.get("file"))).encode()
                except Exception as e: out = json.dumps({"error": f"{type(e).__name__}: {str(e)[:150]}"}).encode()
                self.send_response(200); self.send_header("Content-Type", "application/json"); self.end_headers(); self.wfile.write(out); return
            if self.path == "/actions/done":
                body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0)) or 0) or b"{}")
                try: out = json.dumps(set_action(prof, body.get("id", ""), bool(body.get("done", True)))).encode()
                except Exception as e: out = json.dumps({"error": str(e)[:120]}).encode()
                self.send_response(200); self.send_header("Content-Type", "application/json"); self.end_headers(); self.wfile.write(out); return
            if self.path == "/event":
                body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0)) or 0) or b"{}")
                rec = {"ts": datetime.now(timezone.utc).isoformat(), **{k: body[k] for k in ("type", "kind", "first_word_s", "phase", "detail") if k in body}}
                with _usage_lock: open(os.path.join(prof.store, "events.jsonl"), "a").write(json.dumps(rec) + "\n")
                self.send_response(200); self.send_header("Content-Type", "application/json"); self.end_headers(); self.wfile.write(b"{}"); return
            if self.path == "/pointer":
                body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0)) or 0) or b"{}")
                try: out = json.dumps(pointer(ix, body.get("text", ""), body.get("event_id"))).encode()
                except Exception as e: out = json.dumps({"item": None, "error": str(e)[:120]}).encode()
                self.send_response(200); self.send_header("Content-Type", "application/json"); self.end_headers(); self.wfile.write(out); return
            if self.path == "/next":
                body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0)) or 0) or b"{}")
                t0 = time.time()
                try: nq, txt, srcs = prefetch_next(ix, body.get("q", ""), body.get("answer", ""))
                except Exception as e: nq, txt, srcs = "", "", []
                out = json.dumps({"question": nq, "answer": txt, "sources": srcs, "t_s": round(time.time() - t0, 2)}).encode()
                self.send_response(200); self.send_header("Content-Type", "application/json"); self.end_headers(); self.wfile.write(out); return
            if self.path != "/ask": self.send_error(404); return
            body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0)) or 0) or b"{}")
            q = body.get("q", "").strip(); depth = body.get("depth", "brief"); live = bool(body.get("live"))
            if not q: self.send_error(400); return
            t0 = time.time(); stream, sources, pq, t_ret = answer(ix, q, depth, live)
            self.send_response(200); self.send_header("Content-Type", "text/plain; charset=utf-8"); self.send_header("X-Content-Type-Options", "nosniff"); self.send_header("Cache-Control", "no-cache"); self.end_headers()
            self.wfile.write(("\x1d" + json.dumps({"sources": sources, "t_retrieve_s": round(t_ret, 2)}) + "\x1d").encode()); self.wfile.flush()   # sources first
            first = None
            for ch in stream:
                if first is None: first = time.time() - t0
                self.wfile.write(ch.encode()); self.wfile.flush()
            footer = {"sources": sources, "parse": pq, "t_retrieve_s": round(t_ret, 2), "t_first_word_s": round(first or 0, 2), "t_total_s": round(time.time() - t0, 2)}
            self.wfile.write(("\n\n" + "\x1e" + json.dumps(footer)).encode())
    ThreadingHTTPServer(("127.0.0.1", port), H).serve_forever()

if __name__ == "__main__":
    ap = argparse.ArgumentParser(); ap.add_argument("--profile", required=True); ap.add_argument("--port", type=int, default=8787)
    ap.add_argument("--refresh-minutes", type=int, default=60); ap.add_argument("--refresh-once", action="store_true")
    a = ap.parse_args(); prof = Profile(a.profile); PROFILE_PATH = a.profile
    if a.refresh_once:
        ix = Index(prof); ix.refresh(); print(json.dumps({"items": len(ix.items), **ix.status}, default=str)); sys.exit(0)
    serve(prof, a.port, a.refresh_minutes)
