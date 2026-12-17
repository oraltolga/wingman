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
  private func tick() {
    if tiles.isEmpty || Date().timeIntervalSince(lastScan) > 5 { scanTiles() }
    let who = tiles.first(where: speaking).map(name) ?? ""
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
