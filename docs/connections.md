# Connections guide

Every source is optional. Wingman reads only. Secrets go to the **macOS Keychain** (when you connect in Settings) or to 0600 files the profile points to. Never put a secret in the profile or in git.

**Work and personal:** connect each source in the profile it belongs to. A personal calendar never goes into the work profile, and the other way round.

| Source | Gives Wingman | Setup | Secret |
|---|---|---|---|
| Claude | The model | console.anthropic.com → API keys | API key |
| Google Calendar | Meetings, attendees, linked docs | Google OAuth (below) | OAuth file |
| Calendar (iCal) | Meetings from any calendar | Secret iCal address | URL |
| Google Drive | Recent Docs, Slides, Sheets | Google OAuth (same file) | — |
| Gmail (opt-in) | Recent threads, no promotions/social/spam | Google OAuth with `--gmail` | — |
| Slack | Channels and DMs you are in | Slack app with user token | `xoxp-` token |
| Jira | Issues you are involved in | Atlassian API token | token |
| Confluence | Pages you created, edited or watch | Same Atlassian token | token |
| GitLab | Your MRs and issues | Personal access token, `read_api` | token |
| Granola | Meeting notes + transcripts (kept locally) | Granola → Settings → API | key |
| Wingman live | Transcripts of meetings Wingman listened to | Built in | — |

## Claude

1. console.anthropic.com → API keys → Create key.
2. Settings → Connections → Claude → paste. Or a file: `ANTHROPIC_API_KEY=…` in `~/.config/wingman/anthropic.env` (chmod 600).
3. Models per task live in the profile (`models.parse`, `answer`, `deep`, `brief`, `brief_batch`, `recap`). The batch briefs use the small model; the refresh 10 minutes before uses the large one.

## Google (Calendar, Drive, Gmail)

Use **your own** Google Cloud project, so no third party holds your token.

1. console.cloud.google.com → new project → enable **Google Calendar API**, **Google Drive API**, **Google Docs API** (and **Gmail API** if you want Gmail).
2. OAuth consent screen → External or Internal → add yourself as a test user.
3. Credentials → Create OAuth client → **Desktop app** → download the JSON.
4. Sign in once:
   ```bash
   bin/wingman-google-auth --client ~/Downloads/client_secret_….json --out ~/.config/wingman/google-work.json
   # add --gmail to also allow gmail.readonly
   ```
5. In the profile: `"calendar": {"google_oauth_file": "~/.config/wingman/google-work.json"}` and the sources `"gdrive": {"max_files": 150}`, `"gmail": {"enabled": false}`.

Scopes are read-only: `calendar.readonly`, `drive.readonly`, `documents.readonly`, optionally `gmail.readonly`.

## Calendar via iCal (Outlook, iCloud, a personal Google calendar)

- Google: Calendar settings → your calendar → **Secret address in iCal format**.
- Outlook: Settings → Calendar → Shared calendars → Publish → ICS link.
- iCloud: Calendar app → share → Public calendar → copy link.

Paste in Settings → Connections → Calendar (iCal). The address is a secret: it goes to the Keychain.

## Slack

1. api.slack.com/apps → Create app → From scratch → your workspace.
2. OAuth & Permissions → **User token scopes**: `search:read`, `channels:history`, `groups:history`, `im:history`, `mpim:history`, `users:read`.
3. Install to workspace → copy the **User OAuth Token** (`xoxp-…`).
4. Settings → Connections → Slack → paste. Optional: list channel IDs to index only those.

Some workspaces need an admin to approve the app. A user token only sees what you can see.

## Jira and Confluence

1. id.atlassian.com → Security → API tokens → Create.
2. Settings → Connections → Jira: site (`yourco.atlassian.net`), your email, token.
3. Confluence reuses the Jira connection unless you fill it separately.

## GitLab

GitLab → Preferences → Access tokens → scope **read_api** → Settings → Connections → GitLab (host, username, token).

## Granola

Granola → Settings → API → create a key → Settings → Connections → Granola. Granola deletes transcripts after a few days, so `wingmand/archive_granola.py` keeps a local copy (run it hourly).

## Health

Settings → Connections shows each source as **ok**, **needs attention** or **off**, with the last check time. The menu bar shows "Needs attention" when something breaks. **Test** re-checks one source; **Disconnect** removes its secret from the Keychain.
