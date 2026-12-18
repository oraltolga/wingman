import AppKit
import ApplicationServices

// Active-speaker detection for Google Meet in Chrome via the macOS Accessibility tree.
// Chrome exposes DOM class names (AXDOMClassList). Selectors are configurable because Meet's classes change.
struct MeetSelectors: Decodable { var tile = "dkjMxf"; var speaking = "kssMZb"; var selfPreview = "aGWPv" }

final class MeetSpeakers {
  private(set) var events: [(Date, String)] = []      // (time, name) when the active speaker changed
  private var timer: Timer?; private var tiles: [AXUIElement] = []; private var lastScan = Date.distantPast
  private var current = ""; let sel: MeetSelectors; let lag: TimeInterval = 0.8
  var onChange: ((String) -> Void)?
  init(selectors: MeetSelectors = MeetSelectors()) { sel = selectors }

  static func trusted(prompt: Bool) -> Bool {
    AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: prompt] as CFDictionary)
  }
  func start() { timer?.invalidate(); timer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: true) { [weak self] _ in self?.tick() } }
  func stop() { timer?.invalidate(); timer = nil; tiles = [] }

  private func ax(_ e: AXUIElement, _ a: String) -> AnyObject? { var v: AnyObject?; return AXUIElementCopyAttributeValue(e, a as CFString, &v) == .success ? v : nil }
  private func kids(_ e: AXUIElement) -> [AXUIElement] { (ax(e, kAXChildrenAttribute) as? [AXUIElement]) ?? [] }
  private func classes(_ e: AXUIElement) -> [String] { (ax(e, "AXDOMClassList") as? [String]) ?? [] }

  private func meetWebArea() -> AXUIElement? {
    guard let chrome = NSRunningApplication.runningApplications(withBundleIdentifier: "com.google.Chrome").first else { return nil }
    let app = AXUIElementCreateApplication(chrome.processIdentifier)
    AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)   // Chrome builds its web AX tree on request
    for w in (ax(app, kAXWindowsAttribute) as? [AXUIElement]) ?? [] {
      var stack = [w]; var n = 0
      while let e = stack.popLast(), n < 400 {
        n += 1
        if (ax(e, kAXRoleAttribute) as? String) == "AXWebArea" {
          let url = (ax(e, "AXURL") as? URL)?.absoluteString ?? (ax(e, "AXURL") as? String) ?? ""
          if url.contains("meet.google.com") { return e }
          continue
        }
        stack.append(contentsOf: kids(e))
      }
    }
    return nil
  }
  private func scanTiles() {
    tiles = []; lastScan = Date()
    guard let web = meetWebArea() else { return }
    var stack = [web]; var n = 0
    while let e = stack.popLast(), n < 8000 {
      n += 1; let c = classes(e)
      if c.contains(sel.tile) && !c.contains(sel.selfPreview) { tiles.append(e); continue }
      stack.append(contentsOf: kids(e))
    }
  }
  private func name(of tile: AXUIElement) -> String {
    var stack = [tile]; var n = 0; var best = ""
    while let e = stack.popLast(), n < 300 {
      n += 1
      if (ax(e, kAXRoleAttribute) as? String) == "AXStaticText" {
        let t = ((ax(e, kAXValueAttribute) as? String) ?? (ax(e, kAXTitleAttribute) as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if t.count >= 2 && t.count <= 40 && !t.contains(":") && t.lowercased() != "you" { best = t; break }
      }
      stack.append(contentsOf: kids(e).reversed())
    }
    return best
  }
  private func speaking(_ tile: AXUIElement) -> Bool {
    var stack = [tile]; var n = 0
    while let e = stack.popLast(), n < 300 { n += 1; if classes(e).contains(sel.speaking) { return true }; stack.append(contentsOf: kids(e)) }
    return false
  }
  // ---- Zoom / Teams: label-based (AXDescription / AXTitle / AXHelp contain a "speaking" word next to a name) ----
  static let speakingWords = ["is speaking", "speaking", "active speaker", "spricht", "sprecher", "parle", "habla", "sta parlando"]
  private func appElement(_ bundles: [String]) -> AXUIElement? {
    for b in bundles { if let a = NSRunningApplication.runningApplications(withBundleIdentifier: b).first { return AXUIElementCreateApplication(a.processIdentifier) } }
    return nil
  }
  private func labelSpeaker(_ app: AXUIElement) -> String? {
    var stack = (ax(app, kAXWindowsAttribute) as? [AXUIElement]) ?? []; var n = 0
    while let e = stack.popLast(), n < 6000 {
      n += 1
      for a in [kAXDescriptionAttribute, kAXTitleAttribute, kAXHelpAttribute, kAXValueAttribute] {
        guard let s = ax(e, a) as? String, s.count < 160 else { continue }
        let l = s.lowercased()
        if let w = Self.speakingWords.first(where: { l.contains($0) }) {
          // "Laura Thierman, speaking" / "Laura Thierman is speaking" / "Speaking: Laura"
          var name = s.replacingOccurrences(of: w, with: "", options: .caseInsensitive)
          name = name.components(separatedBy: CharacterSet(charactersIn: ",;:()|·")).map { $0.trimmingCharacters(in: .whitespaces) }.first { $0.count >= 2 && $0.count <= 40 } ?? ""
          if !name.isEmpty && !["you", "du", "sie"].contains(name.lowercased()) { return name }
        }
      }
      stack.append(contentsOf: kids(e))
    }
    return nil
  }
  static let zoomIds = ["us.zoom.xos"], teamsIds = ["com.microsoft.teams2", "com.microsoft.teams"]
  private func otherAppsSpeaker() -> String {
    for ids in [Self.teamsIds, Self.zoomIds] { if let app = appElement(ids), let n = labelSpeaker(app) { return n } }
    return ""
  }
  // calibration: dump the AX tree of Zoom / Teams / Chrome windows to a JSON file (no audio, local only)
  func dump(to dir: String) -> String {
    var out: [[String: Any]] = []
    func walk(_ e: AXUIElement, _ depth: Int, _ budget: inout Int) {
      guard budget > 0, depth < 40 else { return }; budget -= 1
      var rec: [String: Any] = ["d": depth]
      for a in [kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute, kAXValueAttribute, "AXDOMClassList", "AXIdentifier"] {
        if let v = ax(e, a) { rec[a] = v is String ? v : String(describing: v).prefix(200) } }
      out.append(rec); for k in kids(e) { walk(k, depth + 1, &budget) }
    }
    for ids in [Self.teamsIds, Self.zoomIds, ["com.google.Chrome"]] {
      guard let app = appElement(ids) else { continue }
      AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
      var budget = 15000
      for w in (ax(app, kAXWindowsAttribute) as? [AXUIElement]) ?? [] { out.append(["app": ids[0]]); walk(w, 0, &budget) }
    }
    try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    let f = dir + "/ax-sample-\(Int(Date().timeIntervalSince1970)).json"
    if let d = try? JSONSerialization.data(withJSONObject: out, options: []) { FileManager.default.createFile(atPath: f, contents: d) }
    return f
  }
  private func tick() {
    if tiles.isEmpty || Date().timeIntervalSince(lastScan) > 5 { scanTiles() }
    var who = tiles.first(where: speaking).map(name) ?? ""
    if who.isEmpty && tiles.isEmpty { who = otherAppsSpeaker() }
    if who != current { current = who; events.append((Date().addingTimeInterval(-lag), who)); if events.count > 2000 { events.removeFirst(500) }; onChange?(who) }
  }
  // the name that overlaps [a, b] the most ("" = unknown)
  func speaker(from a: Date, to b: Date) -> String {
    var acc: [String: TimeInterval] = [:]
    for (i, ev) in events.enumerated() {
      let s = ev.0, e = i + 1 < events.count ? events[i + 1].0 : Date()
      let o = min(e, b).timeIntervalSince(max(s, a)); if o > 0 && !ev.1.isEmpty { acc[ev.1, default: 0] += o }
    }
    guard let top = acc.max(by: { $0.value < $1.value }), top.value >= 0.35 * b.timeIntervalSince(a) else { return "" }
    return top.key
  }
}
