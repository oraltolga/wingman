import Foundation
import AVFoundation
import CoreAudio
import FluidAudio

// Live capture: "me" = default microphone (follows device changes), "others" = system audio tap
// (Core Audio process tap, independent of the output device). Both -> VAD -> Parakeet -> fixes -> JSONL.
// No audio is stored.

struct ProfileRef: Decodable { var name: String; var port: Int; var store: String; var vocabulary_file: String? }
struct ListenConfig: Decodable {
  var store: String; var vocabulary_file: String?; var user_name: String?; var profiles: [ProfileRef]?
  static func load() -> ListenConfig {
    let p = ("~/.config/wingman/listen.json" as NSString).expandingTildeInPath
    if let d = FileManager.default.contents(atPath: p), let c = try? JSONDecoder().decode(ListenConfig.self, from: d) { return c }
    return ListenConfig(store: "~/Library/Application Support/Wingman/default", vocabulary_file: nil, user_name: nil, profiles: nil)
  }
}
struct VocabFile: Decodable { struct Fix: Decodable { let from: String; let to: String }; let vocab: [String]; let fixes: [Fix] }

final class Converter16k {
  let out = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)!
  var conv: AVAudioConverter?; var inFmt: AVAudioFormat?
  // AVAudioConverter turns >2 discrete channels (audio interfaces, e.g. 4 inputs) into silence and drops channel 2 of
  // stereo: add the first two channels ourselves, then convert mono.
  private func mono(_ b: AVAudioPCMBuffer) -> AVAudioPCMBuffer {
    guard b.format.channelCount > 1, let src = b.floatChannelData,
          let f = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: b.format.sampleRate, channels: 1, interleaved: false),
          let m = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: b.frameLength), let dst = m.floatChannelData?[0] else { return b }
    m.frameLength = b.frameLength; let st = b.stride, l = src[0], r = b.format.isInterleaved ? src[0] + 1 : src[1]
    for i in 0..<Int(b.frameLength) { dst[i] = max(-1, min(1, l[i * st] + r[i * st])) }
    return m
  }
  func convert(_ raw: AVAudioPCMBuffer) -> [Float] {
    let buf = mono(raw)
    if inFmt != buf.format { inFmt = buf.format; conv = AVAudioConverter(from: buf.format, to: out) }
    guard let conv else { return [] }
    let cap = AVAudioFrameCount(Double(buf.frameLength) * 16000 / buf.format.sampleRate) + 32
    guard let o = AVAudioPCMBuffer(pcmFormat: out, frameCapacity: cap) else { return [] }
    var fed = false
    conv.convert(to: o, error: nil) { _, st in if fed { st.pointee = .noDataNow; return nil }; fed = true; st.pointee = .haveData; return buf }
    guard let ch = o.floatChannelData?[0] else { return [] }
    return Array(UnsafeBufferPointer(start: ch, count: Int(o.frameLength)))
  }
}

actor Transcriber {
  var asr: AsrManager?; var vad: VadManager?; var fixes: [VocabFile.Fix] = []
  func load(vocabFile: String?) async throws {
    if vad == nil { vad = try await VadManager(config: VadConfig(defaultThreshold: 0.6)) }
    if asr == nil { let models = try await AsrModels.downloadAndLoad(version: .ultra); let a = AsrManager(config: .default); try await a.loadModels(models); asr = a }
    guard let a = asr else { return }
    fixes = []; await a.setCustomVocabulary([])
    if let vf = vocabFile, let d = FileManager.default.contents(atPath: (vf as NSString).expandingTildeInPath),
       let v = try? JSONDecoder().decode(VocabFile.self, from: d) {
      fixes = v.fixes; await a.setCustomVocabulary(v.vocab.map { CustomVocabularyTerm(text: $0) })
    }
  }
  func vadManager() -> VadManager? { vad }
  func transcribe(_ s: [Float]) async throws -> (String, String) {
    guard let asr else { return ("", "") }
    var ds = TdtDecoderState.make(decoderLayers: await asr.decoderLayerCount)
    let r = try await asr.transcribe(s, decoderState: &ds)
    var t = r.text
    for f in fixes { t = t.replacingOccurrences(of: "\\b(?:" + f.from + ")\\b", with: f.to, options: [.regularExpression, .caseInsensitive]) }
    return (t, r.text)
  }
}

final class Segmenter {
  let speaker: String; let tr: Transcriber; let onLine: ([String: Any]) -> Void
  var chunk: [Float] = []; var seg: [Float] = []; var pre: [Float] = []; var inSpeech = false
  var state: VadStreamState?; var cfg = VadSegmentationConfig.default
  var clock = 0.0; var segStart = 0.0; let t0: Date; var lastArrival = Date()
  let queue: DispatchQueue
  var onStart: (() -> Void)?
  init(speaker: String, tr: Transcriber, t0: Date, onLine: @escaping ([String: Any]) -> Void) {
    self.speaker = speaker; self.tr = tr; self.t0 = t0; self.onLine = onLine
    queue = DispatchQueue(label: "wingman.seg.\(speaker)")
    cfg.minSilenceDuration = 0.45; cfg.minSpeechDuration = 0.25
  }
  func feed(_ s: [Float]) {
    let arrived = Date()
    queue.async { self.lastArrival = arrived; self.chunk += s; while self.chunk.count >= 4096 { let c = Array(self.chunk.prefix(4096)); self.chunk.removeFirst(4096); self.process(c) } }
  }
  private func process(_ c: [Float]) {
    let sem = DispatchSemaphore(value: 0)
    Task {
      defer { sem.signal() }
      guard let vad = await tr.vadManager() else { return }
      if state == nil { state = await vad.makeStreamState() }
      clock += Double(c.count) / 16000
      guard let r = try? await vad.processStreamingChunk(c, state: state!, config: cfg, returnSeconds: true, timeResolution: 2) else { return }
      state = r.state
      if inSpeech { seg += c } else { pre = Array((pre + c).suffix(4800)) }
      if let ev = r.event {
        if ev.kind == .speechStart && !inSpeech { onStart?(); inSpeech = true; segStart = max(0, clock - 0.556); seg = pre }   // pre already ends with this chunk
        else if ev.kind == .speechEnd && inSpeech { inSpeech = false; await emit() }
      }
      if inSpeech && Double(seg.count) / 16000 > 8 { await emit(); segStart = clock }
    }
    sem.wait()
  }
  private func emit() async {
    let s = seg; seg = []
    guard s.count > 4800, let (text, raw) = try? await tr.transcribe(s), !text.trimmingCharacters(in: .whitespaces).isEmpty else { return }
    let lag = Date().timeIntervalSince(lastArrival)
    let wEnd = lastArrival, wStart = lastArrival.addingTimeInterval(-(clock - segStart))
    onLine(["speaker": speaker, "w_start": wStart.timeIntervalSince1970, "w_end": wEnd.timeIntervalSince1970, "start_s": (segStart * 100).rounded() / 100, "end_s": (clock * 100).rounded() / 100, "text": text, "raw": raw,
            "lag_s": (lag * 100).rounded() / 100, "ts": ISO8601DateFormatter().string(from: Date())])
  }
}

final class SystemTap {
  var tapID = AudioObjectID(kAudioObjectUnknown); var aggID = AudioObjectID(kAudioObjectUnknown); var procID: AudioDeviceIOProcID?
  var fmt: AVAudioFormat?
  func start(onBuffer: @escaping (AVAudioPCMBuffer) -> Void) throws {
    let desc = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
    desc.uuid = UUID(); desc.muteBehavior = .unmuted; desc.isPrivate = true; desc.name = "Wingman"
    var err = AudioHardwareCreateProcessTap(desc, &tapID)
    guard err == noErr else { throw NSError(domain: "tap", code: Int(err), userInfo: [NSLocalizedDescriptionKey: "AudioHardwareCreateProcessTap \(err)"]) }
    var addr = AudioObjectPropertyAddress(mSelector: kAudioTapPropertyFormat, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var asbd = AudioStreamBasicDescription(); var sz = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
    err = AudioObjectGetPropertyData(tapID, &addr, 0, nil, &sz, &asbd)
    guard err == noErr, let f = AVAudioFormat(streamDescription: &asbd) else { throw NSError(domain: "tap", code: Int(err), userInfo: [NSLocalizedDescriptionKey: "tap format \(err)"]) }
    fmt = f
    // the default output device is the clock for the aggregate; without it the tap runs at the wrong rate
    var outID = AudioObjectID(kAudioObjectUnknown); var osz = UInt32(MemoryLayout<AudioObjectID>.size)
    var oaddr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultSystemOutputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &oaddr, 0, nil, &osz, &outID)
    var outUID: CFString = "" as CFString; var usz = UInt32(MemoryLayout<CFString>.size)
    var uaddr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceUID, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    _ = withUnsafeMutablePointer(to: &outUID) { AudioObjectGetPropertyData(outID, &uaddr, 0, nil, &usz, $0) }
    let ouid = outUID as String
    FileHandle.standardError.write("tap format: \(f) · clock device: \(ouid)\n".data(using: .utf8)!)
    let agg: [String: Any] = [kAudioAggregateDeviceNameKey: "Wingman Tap", kAudioAggregateDeviceUIDKey: UUID().uuidString,
                              kAudioAggregateDeviceMainSubDeviceKey: ouid,
                              kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: ouid]],
                              kAudioAggregateDeviceIsPrivateKey: true, kAudioAggregateDeviceIsStackedKey: false,
                              kAudioAggregateDeviceTapAutoStartKey: true,
                              kAudioAggregateDeviceTapListKey: [[kAudioSubTapDriftCompensationKey: true, kAudioSubTapUIDKey: desc.uuid.uuidString]]]
    err = AudioHardwareCreateAggregateDevice(agg as CFDictionary, &aggID)
    guard err == noErr else { throw NSError(domain: "tap", code: Int(err), userInfo: [NSLocalizedDescriptionKey: "aggregate \(err)"]) }
    let q = DispatchQueue(label: "wingman.tap")
    err = AudioDeviceCreateIOProcIDWithBlock(&procID, aggID, q) { [weak self] _, inData, _, _, _ in
      guard let self, let f = self.fmt, let b = AVAudioPCMBuffer(pcmFormat: f, bufferListNoCopy: inData, deallocator: nil) else { return }
      onBuffer(b)
    }
    guard err == noErr else { throw NSError(domain: "tap", code: Int(err), userInfo: [NSLocalizedDescriptionKey: "ioproc \(err)"]) }
    err = AudioDeviceStart(aggID, procID)
    guard err == noErr else { throw NSError(domain: "tap", code: Int(err), userInfo: [NSLocalizedDescriptionKey: "start \(err)"]) }
  }
  func stop() {
    if let p = procID { AudioDeviceStop(aggID, p); AudioDeviceDestroyIOProcID(aggID, p) }
    if aggID != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(aggID) }
    if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID) }
    procID = nil; aggID = AudioObjectID(kAudioObjectUnknown); tapID = AudioObjectID(kAudioObjectUnknown)
  }
}

@MainActor final class Listener {
  let tr = Transcriber(); var engine = AVAudioEngine(); let tap = SystemTap()
  let micConv = Converter16k(); let sysConv = Converter16k()
  var me: Segmenter?; var others: Segmenter?; var out: FileHandle?; var outPath = ""
  var running = false; var status = "idle"; var recentOthers: [(Date, Set<String>)] = []
  var onStatus: ((String) -> Void)?
  var onLine: ((String, String) -> Void)?
  var onLevel: ((Double) -> Void)?
  var onSpeechStart: ((String) -> Void)?
  let meet = MeetSpeakers()
  private var lvMe = 0.0, lvOthers = 0.0, lastLevel = Date()
  nonisolated func rms(_ s: [Float]) -> Double { guard !s.isEmpty else { return 0 }; var a: Float = 0; for x in s { a += x * x }; return Double(sqrt(a / Float(s.count))) }
  func level(_ who: String, _ v: Double) {
    if who == "me" { lvMe = v } else { lvOthers = v }
    guard Date().timeIntervalSince(lastLevel) > 0.08 else { return }; lastLevel = Date()
    onLevel?(min(1, max(lvMe, lvOthers) * 9))
  }
  private var cfgObserver: NSObjectProtocol?

  var profile: ProfileRef?
  func start() async {
    guard !running else { return }
    var cfg = ListenConfig.load()
    if let p = profile { cfg.store = p.store; cfg.vocabulary_file = p.vocabulary_file }
    let dir = (cfg.store as NSString).expandingTildeInPath + "/live"
    try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd_HHmmss"
    outPath = "\(dir)/\(f.string(from: Date())).jsonl"
    FileManager.default.createFile(atPath: outPath, contents: nil); out = FileHandle(forWritingAtPath: outPath)
    let micAllowed = await AVCaptureDevice.requestAccess(for: .audio)   // wait for the answer: a mic started before it stays silent
    set("loading models…")
    do { try await tr.load(vocabFile: cfg.vocabulary_file) } catch { set("model load failed: \(error.localizedDescription)"); return }
    let t0 = Date()
    me = Segmenter(speaker: "me", tr: tr, t0: t0) { [weak self] l in DispatchQueue.main.async { self?.write(l) } }
    others = Segmenter(speaker: "others", tr: tr, t0: t0) { [weak self] l in DispatchQueue.main.async { self?.write(l) } }
    me?.onStart = { [weak self] in DispatchQueue.main.async { self?.onSpeechStart?("me") } }
    do { try startMic() } catch { set("mic failed: \(error.localizedDescription)") }
    do { try tap.start { [weak self] b in guard let self else { return }; let s = self.sysConv.convert(b); self.others?.feed(s); let v = self.rms(s); DispatchQueue.main.async { self.level("others", v) } } }
    catch { set("system audio failed: \(error.localizedDescription)") }
    if MeetSpeakers.trusted(prompt: true) { meet.start() }   // speaker names from Google Meet (needs Accessibility permission)
    running = true; set(micAllowed ? "listening" : "listening · microphone not allowed")
  }
  func startMic() throws {
    engine.stop(); engine = AVAudioEngine()
    let input = engine.inputNode; let fmt = input.outputFormat(forBus: 0)
    input.installTap(onBus: 0, bufferSize: 4096, format: fmt) { [weak self] b, _ in guard let self else { return }; let s = self.micConv.convert(b); self.me?.feed(s); let v = self.rms(s); DispatchQueue.main.async { self.level("me", v) } }
    try engine.start()
    if let o = cfgObserver { NotificationCenter.default.removeObserver(o) }
    // AirPods / laptop mic / headset switch -> rebuild the mic path
    cfgObserver = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
      MainActor.assumeIsolated { try? self?.startMic(); self?.set("mic switched") }
    }
  }
  func stop() {
    engine.stop(); tap.stop(); meet.stop(); running = false; out?.closeFile(); set("stopped · \(outPath)")
  }
  private func set(_ s: String) { status = s; onStatus?(s) }
  private func words(_ t: String) -> Set<String> { Set(t.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { $0.count > 2 }) }
  private func write(_ l: [String: Any]) {
    let text = l["text"] as? String ?? ""; let w = words(text)
    if text.split(separator: " ").count < 3 && !text.contains("?") { return }      // drop fragments ("Peace.", "It's it")
    if (l["speaker"] as? String) == "others" { recentOthers.append((Date(), w)); recentOthers = recentOthers.filter { Date().timeIntervalSince($0.0) < 20 } }
    else {   // hold my lines 3 s: if the meeting audio says the same, it was speaker echo -> drop
      DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
        guard let self else { return }
        for (_, o) in self.recentOthers where !w.isEmpty && Double(w.intersection(o).count) / Double(w.count) > 0.6 { return }
        self.commit(l, text)
      }
      return
    }
    commit(l, text)
  }
  private func commit(_ l0: [String: Any], _ text: String) {
    var l = l0
    if (l["speaker"] as? String) == "others", let a = l["w_start"] as? Double, let b = l["w_end"] as? Double {
      let who = meet.speaker(from: Date(timeIntervalSince1970: a), to: Date(timeIntervalSince1970: b)); if !who.isEmpty { l["name"] = who }
    }
    l.removeValue(forKey: "w_start"); l.removeValue(forKey: "w_end")
    onLine?(l["speaker"] as? String ?? "", text)
    if let d = try? JSONSerialization.data(withJSONObject: l, options: [.sortedKeys]) { out?.write(d + "\n".data(using: .utf8)!) }
    set("listening · last: \(l["speaker"] ?? "") \(String(text.prefix(40)))")
  }
}
