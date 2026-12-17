import Foundation
import AVFoundation
import FluidAudio

// wingman-listen: audio -> VAD -> Parakeet (FluidAudio) -> vocabulary fix -> JSONL lines.
// Input: --file <wav> (played at real-time speed) for tests. Mic / meeting-audio capture come next.
// Output: one JSON line per utterance: {speaker, start_s, end_s, text, raw, lag_s}

struct Fix: Decodable { let from: String; let to: String }
struct Args {
  var file: String?; var speaker = "others"; var vocab: [String] = []; var fixes: [Fix] = []; var out: String?; var realtime = true
  init() {
    var it = CommandLine.arguments.dropFirst().makeIterator()
    while let a = it.next() {
      switch a {
      case "--file": file = it.next()
      case "--speaker": speaker = it.next() ?? speaker
      case "--vocab": vocab = (it.next() ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
      case "--fixes": if let p = it.next(), let d = FileManager.default.contents(atPath: (p as NSString).expandingTildeInPath) { fixes = (try? JSONDecoder().decode([Fix].self, from: d)) ?? [] }
      case "--out": out = it.next()
      case "--fast": realtime = false
      default: break
      }
    }
  }
}

func applyFixes(_ s: String, _ fixes: [Fix]) -> String {
  var t = s
  for f in fixes { t = t.replacingOccurrences(of: "\\b" + f.from + "\\b", with: f.to, options: [.regularExpression, .caseInsensitive]) }
  return t
}

@main struct Main {
  static func main() async throws {
    let a = Args()
    guard let file = a.file else { print("usage: WingmanListen --file x.wav [--speaker me|others] [--vocab a,b] [--fixes fixes.json] [--out f.jsonl] [--fast]"); return }
    let t0Load = Date()
    let vad = try await VadManager(config: VadConfig(defaultThreshold: 0.6))
    let models = try await AsrModels.downloadAndLoad(version: .ultra)
    let asr = AsrManager(config: .default)
    try await asr.loadModels(models)
    if !a.vocab.isEmpty { await asr.setCustomVocabulary(a.vocab.map { CustomVocabularyTerm(text: $0) }) }
    FileHandle.standardError.write("loaded in \(String(format: "%.1f", Date().timeIntervalSince(t0Load)))s\n".data(using: .utf8)!)

    let samples = try AudioConverter().resampleAudioFile(URL(fileURLWithPath: file))   // 16 kHz mono Float
    let sr = 16000.0, chunk = 4096
    var state = await vad.makeStreamState()
    var vcfg = VadSegmentationConfig.default
    vcfg.minSilenceDuration = 0.45      // commit a block after ~0.45 s of silence
    vcfg.minSpeechDuration = 0.25
    var seg: [Float] = []; var inSpeech = false; var segStart = 0.0
    var preroll: [Float] = []
    let outH: FileHandle? = a.out.flatMap { p in
      FileManager.default.createFile(atPath: p, contents: nil); return FileHandle(forWritingAtPath: p) }
    outH?.seekToEndOfFile()
    let t0 = Date()
    var i = 0
    func emit(_ end: Double) async throws {
      guard seg.count > Int(0.3 * sr) else { seg = []; return }
      var ds = TdtDecoderState.make(decoderLayers: await asr.decoderLayerCount)   // fresh state per utterance
      let r = try await asr.transcribe(seg, decoderState: &ds)
      let fixed = applyFixes(r.text, a.fixes)
      let lag = Date().timeIntervalSince(t0) - end
      let line: [String: Any] = ["speaker": a.speaker, "start_s": (segStart * 100).rounded() / 100, "end_s": (end * 100).rounded() / 100,
                                 "text": fixed, "raw": r.text, "lag_s": (lag * 100).rounded() / 100]
      let d = try JSONSerialization.data(withJSONObject: line, options: [.sortedKeys])
      print(String(data: d, encoding: .utf8)!); fflush(stdout)
      outH?.write(d + "\n".data(using: .utf8)!)
      seg = []
    }
    while i < samples.count {
      let c = Array(samples[i..<min(i + chunk, samples.count)]); i += c.count
      let audioT = Double(i) / sr
      if a.realtime { let wait = audioT - Date().timeIntervalSince(t0); if wait > 0 { try await Task.sleep(nanoseconds: UInt64(wait * 1e9)) } }
      let res = try await vad.processStreamingChunk(c, state: state, config: vcfg, returnSeconds: true, timeResolution: 2)
      state = res.state
      if inSpeech { seg += c } else { preroll = Array((preroll + c).suffix(Int(0.3 * sr))) }
      if let ev = res.event {
        if ev.kind == .speechStart && !inSpeech { inSpeech = true; segStart = max(0, audioT - Double(c.count) / sr - 0.3); seg = preroll + c }
        else if ev.kind == .speechEnd && inSpeech { inSpeech = false; try await emit(audioT) }
      }
      // cap very long utterances so text keeps flowing (max 15 s)
      if inSpeech && Double(seg.count) / sr > 8 { try await emit(audioT); segStart = audioT }
    }
    if inSpeech { try await emit(Double(samples.count) / sr) }
  }
}
