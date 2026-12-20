# Changelog

All notable changes to Wingman are documented in this file.

## v0.1.0 (Initial Public Release)

### Added
- **Verluna Labs brand system:** Native dark-slate Island UI, wing mark, menu-bar icon, macOS app icon (`Wingman.icns`), `1200x630` Open Graph card, and GitHub social preview.
- **On-device live transcription:** FluidAudio Parakeet transcription on macOS via microphone and Core Audio process tap. Audio is never stored or uploaded.
- **Before / During / After workflow:**
  - T-10 minute pre-meeting brief (purpose, stake, points to raise, likely questions, attendee context).
  - Pull-first live answers (`Brief`, `Say it`, `Deep`) with local source citations and quiet one-line topic pointers.
  - Drag-and-drop meeting context support (`.pdf`, `.docx`, `.pptx`, `.html`, `.md`, `.txt`).
  - Post-meeting local recap with decisions, copyable action drafts, and questions asked to you.
- **Read-only connectors:** Google Calendar/Drive/Gmail (opt-in), Microsoft 365/Outlook/OneDrive/Teams chat, iCal, Slack, Jira, Confluence, GitHub, GitLab, Granola, IMAP, and local folders.
- **Strict profile isolation:** Separate SQLite stores, local ports, and macOS Keychain items for Work and Personal profiles.
- **First-run onboarding wizard:** 6-step native SwiftUI wizard (`Welcome`, `Claude key`, `Calendar`, `Sources`, `Permissions`, `Ready / 30 s demo tour`) so new users can set up without a terminal.
- **One-step install packaging:** Bundled Python service + `uv` bootstrap inside `Wingman.app/Contents/Resources/service/`, DMG builder (`make-dmg.sh`) with optional Developer ID signing and notarization, and Homebrew cask (`packaging/homebrew/wingman.rb`).
- **Automated smoke test & CI:** `tests/smoke_test.py` (`--fast` BM25 mode for CI, full local embeddings + HTTP checks, optional `--live-claude`), GitHub Actions workflow, issue/PR templates, and fictional Acme Robotics demo pack.
- **Launch film:** Seamless 1080p widescreen demo video featuring live speaking/listening avatars, connectors, document drop, full brief, screen-share cloak, and recap.
