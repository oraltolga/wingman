# Connections guide

Every source is optional. Wingman reads only. Secrets go to the **macOS Keychain** (when you connect in Settings) or to 0600 files the profile points to. Never put a secret in the profile or in git.

**Work and personal:** connect each source in the profile it belongs to. A personal calendar never goes into the work profile, and the other way round.

**Pick by category.** Settings → Connections groups providers by Calendar, Email, Chat, Docs, Code & tickets and Meeting notes. Use the ones you have. Google and Microsoft 365 are **accounts**: sign in once, then turn on the parts you want (calendar, mail, files, chat). One calendar per profile.

| Source | Gives Wingman | Setup | Secret |
|---|---|---|---|
| Claude | The model | console.anthropic.com → API keys | API key |
| Google Calendar | Meetings, attendees, linked docs | Google OAuth (below) | OAuth file |
| Outlook Calendar | Meetings, attendees, Teams links | Microsoft 365 sign-in (below) | refresh token |
| Calendar (iCal) | Meetings from any calendar | Secret iCal address | URL |
| Google Drive | Recent Docs, Slides, Sheets | Google OAuth (same file) | — |
| Gmail (opt-in) | Recent threads, no promotions/social/spam | Google OAuth with `--gmail` | — |
| Outlook mail (opt-in) | Focused-inbox threads | Microsoft 365 sign-in | — |
| Other email (IMAP, opt-in) | Any mailbox: iCloud, Fastmail, Proton Bridge, company mail | App password | password |
| Slack | Channels and DMs you are in | Slack app with user token | `xoxp-` token |
| Microsoft Teams chat | 1:1, group and meeting chats | Microsoft 365 sign-in | — |
| OneDrive / SharePoint | Recent Word, PowerPoint, PDF, text files | Microsoft 365 sign-in | — |
| Local folder | Markdown/Obsidian notes, docs on disk | Folder path | — |
| Jira | Issues you are involved in | Atlassian API token | token |
| Confluence | Pages you created, edited or watch | Same Atlassian token | token |
| GitLab | Your MRs and issues | Personal access token, `read_api` | token |
| GitHub | PRs and issues you are involved in | Fine-grained read-only token | token |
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

## Microsoft 365 (Outlook Calendar, Outlook mail, OneDrive, Teams chat)

Use an app registration in **your own** tenant (or ask your IT team for one).

1. entra.microsoft.com → App registrations → **New registration** → "Wingman", single tenant (or any account type for personal Microsoft accounts).
2. Authentication → **Allow public client flows: Yes**. No secret is needed.
3. API permissions → Microsoft Graph → **Delegated**: `User.Read`, `Calendars.Read`, `Mail.Read`, `Files.Read.All`, `Chat.Read`. Some companies require admin consent.
4. Settings → Connections → **Microsoft 365 account** → paste the Application (client) ID and the tenant ID → Save.
5. Wingman shows a code. Open the link, enter the code and approve. The refresh token goes to the Keychain.
6. Turn on Outlook Calendar, Outlook mail, OneDrive and Teams chat as you need.

All scopes are read-only. Outlook mail indexes the Focused inbox only.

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

## GitHub

github.com → Settings → Developer settings → **Fine-grained tokens** → Generate. Pick the repositories; permissions **read-only**: Issues, Pull requests, Metadata. Settings → Connections → GitHub → paste. GitHub Enterprise: set the API host (`https://your-host/api/v3`).

## Other email (IMAP)

Use an **app password**, never your main password.

| Provider | Server | App password |
|---|---|---|
| iCloud | `imap.mail.me.com` | appleid.apple.com → Sign-in and security → App-specific passwords |
| Fastmail | `imap.fastmail.com` | Settings → Privacy & Security → App passwords |
| Proton | `127.0.0.1`, port from Proton Mail Bridge | Bridge shows it |
| Gmail / Outlook via IMAP | `imap.gmail.com` / `outlook.office365.com` | Prefer the Google or Microsoft 365 connection instead |

Wingman opens folders read-only (`INBOX` by default; list others comma separated).

## Local folder

Point Wingman at folders with notes or documents: an Obsidian vault, Markdown notes, exported docs. It reads `.md .txt .org .docx .pptx .pdf`, skips hidden folders, and keeps the index on your Mac.

## Granola

Granola → Settings → API → create a key → Settings → Connections → Granola. Granola deletes transcripts after a few days, so `wingmand/archive_granola.py` keeps a local copy (run it hourly).

## Health

Settings → Connections shows each source as **ok**, **needs attention** or **off**, with the last check time. The menu bar shows "Needs attention" when something breaks. **Test** re-checks one source; **Disconnect** removes its secret from the Keychain.
