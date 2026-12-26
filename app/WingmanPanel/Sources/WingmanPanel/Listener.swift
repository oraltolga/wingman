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
  func convert(_ buf: AVAudioPCMBuffer) -> [Float] {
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
  private typealias OnChange = @convention(block) (UInt32, UnsafePointer<AudioObjectPropertyAddress>) -> Void   // a real block: Core Audio removes it by its address
  private static let system = AudioObjectID(kAudioObjectSystemObject)
  private static func address(_ s: AudioObjectPropertySelector) -> AudioObjectPropertyAddress { .init(mSelector: s, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain) }
  var tapID = AudioObjectID(kAudioObjectUnknown); var aggID = AudioObjectID(kAudioObjectUnknown); var procID: AudioDeviceIOProcID?
  private let q = DispatchQueue(label: "wingman.tap"); private var fmt: AVAudioFormat?   // fmt is used on q only
  private var onRate: OnChange?; private var onOutput: OnChange?; private var clockUID = ""; private var onBuffer: ((AVAudioPCMBuffer) -> Void)?
  func start(onBuffer: @escaping (AVAudioPCMBuffer) -> Void) throws {
    stop(); self.onBuffer = onBuffer; try open()
    // another output device (AirPods connected or gone): the clock device changes, so build the tap again
    let b: OnChange = { [weak self] _, _ in self?.reopen() }
    var a = Self.address(kAudioHardwarePropertyDefaultOutputDevice)
    if AudioObjectAddPropertyListenerBlock(Self.system, &a, .main, b) == noErr { onOutput = b }
  }
  func stop() {
    if let b = onOutput { var a = Self.address(kAudioHardwarePropertyDefaultOutputDevice); AudioObjectRemovePropertyListenerBlock(Self.system, &a, .main, b); onOutput = nil }
    onBuffer = nil; close()
  }
  // Right after a change the new device is often not ready: try again.
  private func reopen(_ tries: Int = 5) {
    guard onBuffer != nil, procID == nil || Self.outputUID() != clockUID else { return }
    close()
    do { try open() } catch {
      FileHandle.standardError.write("tap restart failed: \(error.localizedDescription)\n".data(using: .utf8)!)
      if tries > 1 { DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in self?.reopen(tries - 1) } }
    }
  }
  private static func outputUID() -> String {
    var id = AudioObjectID(kAudioObjectUnknown); var z = UInt32(MemoryLayout<AudioObjectID>.size); var a = address(kAudioHardwarePropertyDefaultOutputDevice)
    guard AudioObjectGetPropertyData(system, &a, 0, nil, &z, &id) == noErr, id != kAudioObjectUnknown else { return "" }
    var uid: Unmanaged<CFString>?; z = UInt32(MemoryLayout<Unmanaged<CFString>?>.size); a = address(kAudioDevicePropertyDeviceUID)
    return AudioObjectGetPropertyData(id, &a, 0, nil, &z, &uid) == noErr ? (uid?.takeRetainedValue() as String? ?? "") : ""
  }
  // The tap delivers samples at the rate of the clock device, not at the rate in the tap format. AirPods drop from 48 to
  // 24 kHz when their microphone starts: with the old rate the speech runs at double speed and is misheard. Runs on q.
  private func readRate(_ id: AudioObjectID) {
    var a = Self.address(kAudioDevicePropertyNominalSampleRate); var rate = Float64(0); var z = UInt32(MemoryLayout<Float64>.size)
    guard AudioObjectGetPropertyData(id, &a, 0, nil, &z, &rate) == noErr, rate > 0, let f = fmt, f.sampleRate != rate else { return }
    var d = f.streamDescription.pointee; d.mSampleRate = rate
    if let n = AVAudioFormat(streamDescription: &d) { fmt = n }
  }
  private func open() throws {
    func check(_ err: OSStatus, _ what: String) throws { if err != noErr { throw NSError(domain: "tap", code: Int(err), userInfo: [NSLocalizedDescriptionKey: "\(what) \(err)"]) } }
    do {
      let desc = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
      desc.uuid = UUID(); desc.muteBehavior = .unmuted; desc.isPrivate = true; desc.name = "Wingman"
      try check(AudioHardwareCreateProcessTap(desc, &tapID), "AudioHardwareCreateProcessTap")
      var a = Self.address(kAudioTapPropertyFormat); var asbd = AudioStreamBasicDescription(); var z = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
      try check(AudioObjectGetPropertyData(tapID, &a, 0, nil, &z, &asbd), "tap format")
      guard let f = AVAudioFormat(streamDescription: &asbd) else { try check(-1, "tap format"); return }
      // the default output device is the clock for the aggregate; without it the tap runs at the wrong rate
      let ouid = Self.outputUID(); if ouid.isEmpty { try check(-1, "no output device") }
      FileHandle.standardError.write("tap format: \(f) · clock device: \(ouid)\n".data(using: .utf8)!)
      let agg: [String: Any] = [kAudioAggregateDeviceNameKey: "Wingman Tap", kAudioAggregateDeviceUIDKey: UUID().uuidString,
                                kAudioAggregateDeviceMainSubDeviceKey: ouid,
                                kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: ouid]],
                                kAudioAggregateDeviceIsPrivateKey: true, kAudioAggregateDeviceIsStackedKey: false,
                                kAudioAggregateDeviceTapAutoStartKey: true,
                                kAudioAggregateDeviceTapListKey: [[kAudioSubTapDriftCompensationKey: true, kAudioSubTapUIDKey: desc.uuid.uuidString]]]
      try check(AudioHardwareCreateAggregateDevice(agg as CFDictionary, &aggID), "aggregate")
      let id = aggID, sink = onBuffer
      let b: OnChange = { [weak self] _, _ in self?.readRate(id) }
      a = Self.address(kAudioDevicePropertyNominalSampleRate)
      if AudioObjectAddPropertyListenerBlock(id, &a, q, b) == noErr { onRate = b }
      q.sync { fmt = f; readRate(id) }
      try check(AudioDeviceCreateIOProcIDWithBlock(&procID, id, q) { [weak self] _, inData, _, _, _ in
        // an output device with inputs (audio interface) adds its own buffers in front: the tap is the last one
        guard let self, let f = self.fmt, let tap = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inData)).last else { return }
        var one = AudioBufferList(mNumberBuffers: 1, mBuffers: tap)
        withUnsafePointer(to: &one) { p in if let b = AVAudioPCMBuffer(pcmFormat: f, bufferListNoCopy: p, deallocator: nil) { sink?(b) } }
      }, "ioproc")
      try check(AudioDeviceStart(id, procID), "start")
      clockUID = ouid
    } catch { close(); throw error }
  }
  private func close() {
    if let b = onRate { var a = Self.address(kAudioDevicePropertyNominalSampleRate); AudioObjectRemovePropertyListenerBlock(aggID, &a, q, b); onRate = nil }
    if let p = procID { AudioDeviceStop(aggID, p); AudioDeviceDestroyIOProcID(aggID, p) }
    q.sync { fmt = nil }   // wait for a running callback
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
    running = true; set("listening")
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
