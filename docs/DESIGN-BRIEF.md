# Wingman — design brief (spine)

Wingman is an open-source macOS meeting copilot. It sits beside you in meetings, passes the right note at the right moment, and never speaks for you.

This repo is the **spine**: the generic app. It holds no user data. Everything specific to a person or a company comes from a **profile pack** loaded at runtime.

## 1. Phases
| Phase | What Wingman does |
|---|---|
| **Before** (T-10 min) | Builds a brief from the calendar invite, linked docs, recent chat threads and past meetings with the same people. Precomputes answers. |
| **During** | Pull first: you ask, it answers. Push only on 3 triggers: you are asked · your topic comes up · a checkable claim. |
| **After** | Your actions as drafts on the clipboard; others' actions listed; meeting state saved for next time. Nothing is posted anywhere. |

## 2. Modes
| Mode | Input | Output | Target |
|---|---|---|---|
| **Notebook** | You type 1–2 words | Cue cards and notes from your index | ≤ 0.5 s |
| **Listen** | Live transcript (last 30–60 s) | Pointers: "this is in X", "story #3 fits" | ≤ 2 s from speech to screen |

One hotkey switches modes; state is kept. Listen needs consent where the law or the meeting requires it.

## 3. Answer depth
1. **Line** — anchor in a few words. Precomputed, instant.
2. **Say it** — 2–3 sentences to say out loud. Streamed, first words ≤ 3 s.
3. **Deep** — evidence + sources, proposal, likely pushback + reply, follow-ups. Precomputed when possible.

## 4. UI: Island B2 ("hanging sheet")
- A small pill under the notch; a sheet hangs below it: list left, answer right, `Line · Say it · Deep` switch.
- The detail pane has a fixed size, so streamed text never moves the layout. Motion ≤ 150 ms; text never waits for animation.
- Hidden from screen sharing (`NSWindow.sharingType = .none`). Profile badge always visible.
- WidgetKit widget: next meeting + "brief ready" + open actions.
- Style: dark, flat, one accent colour, no glows, shadows or gradients.

## 5. Architecture
```
wingmand (launchd background service)
 ├─ profile router      → picks the profile per calendar account; unknown → ask once
 ├─ connector host      → loads connectors listed in the active profile pack
 ├─ health monitor      → auth refresh + status per connector
 ├─ brief builder       → Before phase, precompute
 ├─ live feed           → transcript polling or local capture
 ├─ classifier          → question detection → search → pick-or-abstain
 └─ store               → encrypted, one per profile
Panel (SwiftUI NSPanel) + Widget (WidgetKit) → read-only clients of wingmand
```

## 6. Profile packs (the only place user-specific things live)
A pack is a folder or a private repo. The spine never ships one with real content.
```
my-pack/
  profile.yaml      # name, calendar account, model provider + key reference, store path
  connectors.yaml   # which connectors, with which credentials reference (never the secret)
  vocabulary.txt    # names and terms for transcription and search
  prompts/          # optional prompt overrides
  index/            # notes, stories, facts (or a pointer to where they live)
  evals/            # labels for replay tests (no transcripts)
```
Rules:
- Profiles never read each other's stores, keys or packs.
- Secrets live in the macOS Keychain; packs only reference them.
- **Leak test** (eval gate): a meeting in profile A must not touch store, pack or keys of profile B.

## 7. Contracts (all JSON, `schema_version` on every record)
**7a. Service → panel event** (newline-delimited JSON over a local Unix socket)
```json
{"schema_version":1,"seq":142,"ts":"2027-01-10T10:14:07Z","type":"answer_chunk","profile":"personal","meeting_id":"evt_1","payload":{"answer_id":"ans_19","item_id":"itm_story_3","depth":"say","text":"In that project I…","final":false}}
```
`type` ∈ `phase · brief · card · pointer · answer_chunk · answer_done · status · action · clipboard · health`.

**7b. Index item**
```json
{"schema_version":1,"id":"itm_story_3","kind":"star_story","title":"Changing direction mid-project","tags":["change","adapt"],"line":"Owner changed mid-way; kept scope","say":"…","deep":{"evidence":[],"pushback":[],"follow_ups":[]},"source":{"kind":"note","ref":"index/stories.md#3"},"checked_at":null,"profile":"personal"}
```
`kind` ∈ `brief_point · note · star_story · fact · meeting_state · doc_anchor`. `checked_at` is required for `fact`.

**7c. Connector health**
```json
{"schema_version":1,"connector":"gcal","profile":"personal","status":"ok","auth":{"kind":"oauth","last_refresh":"2027-01-10T09:00:00Z"},"latency_ms":210,"error":null,"impact":null}
```
`status` ∈ `ok · degraded · down`. A gap is always shown on the brief, never silent.

**7d. Pointer event**
```json
{"schema_version":1,"pointer_id":"ptr_7","meeting_id":"evt_1","item_id":"itm_story_3","trigger":"asked","confidence":0.91,"latency_ms":1450,"latency_parts":{"transcript_delay_ms":1000,"detect_ms":30,"search_ms":10,"pick_ms":410},"mode":"listen","outcome":null}
```
`trigger` ∈ `asked · own_topic · checkable_claim · pull`. Abstains are logged with `item_id: null`.

## 8. Classifier
1. **Detect**: is the latest line a question, and is it aimed at the user? Rules first (name, turn order), small model second.
2. **Search**: meaning-based search of the transcript window against the index → top 3–5.
3. **Pick or abstain**: a small fast model returns one item id or `none`.
4. **Gate**: confidence threshold, item cooldown (~5 min), skip lines < 6 words, skip while the user speaks.

Precision over recall: a wrong pointer costs more than a missed one. Notebook is the fallback.

## 9. Latency
| Target | Value |
|---|---|
| Asked → Line on screen | ≤ 2 s |
| Say it, first words | ≤ 3 s |
| Deep | instant if precomputed, else ≤ 8 s |
| Notebook search | ≤ 0.5 s |
Tactics: precompute before the meeting · start preparing when the name or topic appears · cache the meeting context as a prompt prefix · small model for picks, larger only for "Say it" · label slow paths honestly.

## 10. Evaluation
- Replay labelled past meetings at real speed. Measure precision, missed moments, abstains, latency, cost.
- **Label before you run.** Labels after seeing output are biased.
- Listen ships only at **precision ≥ 0.90** on a 5-meeting suite and the latency targets.
- First result from a private suite (one 90-min meeting, 10 items): small model at threshold 0.8 → precision 0.81, 11/14 moments caught, pick latency p50 0.52 s. Weak spot: "asked you" detection without speaker names.

## 11. Build order
| # | Step | Verify |
|---|---|---|
| G-C | Swift spike: panel hidden from share, global hotkey, streamed text | Screen share shows no panel; hotkey 10/10; pane frame constant during stream |
| 1 | `wingmand` + health monitor + profile router | Service survives kill (restart ≤ 10 s); health JSON for every connector |
| 2 | Before: brief builder + precompute | Brief for a test event has all linked sources; 0 broken anchors |
| 3 | Panel v1 (B2, Before cards, clipboard) | UI tests pass; clipboard matches |
| 4 | After: actions, drafts, meeting state → **v1** | Replay on 1 meeting gives owner-split actions |
| 5 | Index + Notebook → **v2** | Search p95 ≤ 500 ms |
| 6 | Classifier + replay harness | Suite runs end to end, prints metrics |
| 7 | Listen (pull, then push) → **v3** | Gate in §10 passes |
| 8 | Leak test + second profile | Leak test passes |

## 12. Open-source hygiene
- No user data, ever. CI: secret scan + block data file types (audio, transcripts, `*.env`).
- Ship `examples/demo-pack/` with fake data, so anyone can try it.
- `LICENSE` (to choose: MIT or Apache-2.0), `CONTRIBUTING.md`, `SECURITY.md`.
- Connectors are plugins with a small interface; community connectors welcome.
