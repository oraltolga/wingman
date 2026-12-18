# Security

Wingman handles meeting audio and work data, so the bar is high.

| Area | Design |
|---|---|
| Audio | Transcribed on-device. Never written to disk, never sent. |
| Index | SQLite in `~/Library/Application Support/Wingman/<profile>`. Retention per profile (`retention_days`). |
| Network | The service binds to `127.0.0.1` only. Outbound: your sources (read-only APIs) and the model provider. |
| Model calls | The question plus the top snippets. No full archive, no audio. |
| Secrets | macOS Keychain or 0600 files. Never in profiles, logs or git. |
| Profiles | Separate store, port and keys per profile. No cross-profile reads. |
| Writes | None. Wingman never posts, sends or edits in another system. |

## Reporting a vulnerability

Please do not open a public issue. Use GitHub's **Report a vulnerability** (Security tab) on this repository. You will get a reply within 7 days.
