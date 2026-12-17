# WingmanListen

Live transcription, fully on-device: audio → VAD (Silero via FluidAudio) → Parakeet TDT Ultra (FluidAudio, CoreML/ANE) → vocabulary fixes → JSONL.
No audio is stored. First run downloads the models (~0.5 GB).

```bash
swift build -c release
.build/release/WingmanListen --file talk.wav [--speaker me|others] [--vocab "Term1,Term2"] [--fixes fixes.json] [--out live.jsonl] [--fast]
```
`fixes.json`: `[{"from": "regex", "to": "replacement"}]` (case-insensitive, whole words).
Next: live mic (me) + meeting-app audio tap (others) as two streams.
