import AppKit
import SwiftUI
import Carbon.HIToolbox

struct Source: Identifiable, Decodable { let n: Int; let source: String; let title: String; let date: String; let url: String?; var id: String { "\(n)-\(title)" } }
struct Footer: Decodable { let t_first_word_s: Double?; let t_total_s: Double? }
struct Head: Decodable { let sources: [Source] }

@MainActor final class Model: ObservableObject {
  @Published var question = ""; @Published var answer = ""; @Published var sources: [Source] = []
  @Published var status = ""; @Published var busy = false; @Published var depth = "brief"
  @Published var asked = false; @Published var manual = false
  var live = false; var task: Task<Void, Never>?; var onDone: (() -> Void)?; var lastFirstWord: Double = 0
  var port = ProcessInfo.processInfo.environment["WINGMAN_PORT"] ?? "8787"
  func copy() { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(answer, forType: .string); status = "copied" }
  func show(_ q: String, _ a: String, _ s: [Source]) { task?.cancel(); question = q; answer = a; busy = false; withAnimation(.spring(response: 0.38, dampingFraction: 0.82)) { sources = Array(s.prefix(6)) }; status = "prefetched · instant" }
  func ask() {
    let q = question.trimmingCharacters(in: .whitespaces); guard !q.isEmpty else { return }
    task?.cancel(); answer = ""; busy = true; status = "searching…"; let t0 = CACurrentMediaTime()
    withAnimation(.easeOut(duration: 0.12)) { sources = [] }
    task = Task {
      var req = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/ask")!); req.httpMethod = "POST"
      req.setValue("application/json", forHTTPHeaderField: "Content-Type"); req.timeoutInterval = 120
      req.httpBody = try? JSONSerialization.data(withJSONObject: ["q": q, "depth": depth, "live": live])
      do {
        let (bytes, _) = try await URLSession.shared.bytes(for: req)
        var buf = Data(); var head = Data(); var mode = 0  // 0 before header, 1 in header, 2 text, 3 footer
        var footer = Data(); var firstAt: Double?
        for try await b in bytes {
          if Task.isCancelled { return }
          if b == 0x1d { mode = (mode == 1) ? 2 : 1
            if mode == 2, let h = try? JSONDecoder().decode(Head.self, from: head) {
              status = String(format: "sources %.1fs", CACurrentMediaTime() - t0)
              for (i, s) in h.sources.prefix(6).enumerated() {
                try? await Task.sleep(nanoseconds: i == 0 ? 0 : 70_000_000)
                withAnimation(.spring(response: 0.34, dampingFraction: 0.85)) { sources.append(s) } } }
            continue }
          if b == 0x1e { mode = 3; continue }
          switch mode { case 1: head.append(b); case 3: footer.append(b)
          default:
            buf.append(b)
            if let s = String(data: buf, encoding: .utf8) {
              if firstAt == nil && !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { firstAt = CACurrentMediaTime() - t0 }
              answer += s; buf.removeAll()
              if answer.hasPrefix("- ") { answer = "• " + answer.dropFirst(2) }
              answer = answer.replacingOccurrences(of: "\n- ", with: "\n• ") } }
        }
        answer = answer.trimmingCharacters(in: .whitespacesAndNewlines); busy = false
        let f = try? JSONDecoder().decode(Footer.self, from: footer)
        lastFirstWord = firstAt ?? f?.t_first_word_s ?? 0
        status = String(format: "sources · first words %.1fs · total %.1fs", firstAt ?? f?.t_first_word_s ?? 0, CACurrentMediaTime() - t0)
        onDone?()
      } catch { if !Task.isCancelled { busy = false; status = "Ask service not reachable on 127.0.0.1:\(port)" } }
    }
  }
}

final class KeyPanel: NSPanel { override var canBecomeKey: Bool { true } }

// dev/demo only: a neutral "video call" backdrop so recordings never show anything else on screen
struct DemoBackdrop: View {
  let names = ["Maya Chen", "Alex Romero", "Jon Park", "Sam Iyer", "Lea Weber", "You"]
  var body: some View {
    GeometryReader { g in
      LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3), spacing: 10) {
        ForEach(names, id: \.self) { n in
          ZStack(alignment: .bottomLeading) {
            RoundedRectangle(cornerRadius: 12).fill(Color(white: n == "Maya Chen" ? 0.11 : 0.075))
            Text(n).font(.system(size: 14)).foregroundColor(Color(white: 0.55)).padding(12)
          }.frame(height: (g.size.height - 260) / 2)
        }
      }.padding(.horizontal, 60).padding(.top, 230)
    }.background(Color(red: 0.03, green: 0.035, blue: 0.04))
  }
}

@MainActor final class App: NSObject, NSApplicationDelegate {
  let m = Model(); let live = Live(); let settings = SettingsModel(); let ctx = ContextModel(); let conns = ConnectionsModel(); var panel: KeyPanel!; var hk: EventHotKeyRef?; var hotkeyLabel = "none"
  var statusItem: NSStatusItem!
  var bundledService: Process?
  var servicePoll: Timer?
  let healthItem = NSMenuItem(title: "Ask service: checking…", action: nil, keyEquivalent: "")
  let attentionItem = NSMenuItem(title: "Connections: checking…", action: #selector(App.menuSettings), keyEquivalent: "")
  var attention: [String: [String]] = [:]
  let listener = Listener()
  let listenItem = NSMenuItem(title: "Start listening", action: nil, keyEquivalent: "")
  let listenStatus = NSMenuItem(title: "Listen: idle", action: nil, keyEquivalent: "")
  let userName: String = (ListenConfig.load().user_name ?? "").lowercased()
  var meetingSize = 0; var lastTrigger = Date.distantPast; var lastQuestionAt = Date.distantPast; var ghostTimer: Timer?

  // ----- window -----
  var screenChoice: String { get { UserDefaults.standard.string(forKey: "screen") ?? "mouse" } set { UserDefaults.standard.set(newValue, forKey: "screen") } }
  func targetScreen() -> NSScreen {
    if screenChoice != "mouse", let s = NSScreen.screens.first(where: { $0.localizedName == screenChoice }) { return s }
    let p = NSEvent.mouseLocation
    return NSScreen.screens.first(where: { NSMouseInRect(p, $0.frame, false) }) ?? NSScreen.main ?? NSScreen.screens[0]
  }
  func place() { let f = targetScreen().visibleFrame; panel.setFrameOrigin(NSPoint(x: f.midX - 440, y: f.maxY - 700 - 6)) }
  func surface(key: Bool) {
    if !panel.isVisible { place(); panel.alphaValue = 1 }
    if key { panel.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true) } else { panel.orderFrontRegardless() }
  }
  func hideIfIdle() { if live.phase == .idle { panel.orderOut(nil) } }

  func applicationDidFinishLaunching(_ n: Notification) {
    let p = KeyPanel(contentRect: NSRect(x: 0, y: 0, width: 880, height: 700), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = false; p.level = .statusBar
    p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
    p.sharingType = ProcessInfo.processInfo.environment["WINGMAN_ALLOW_CAPTURE"] == "1" ? .readOnly : .none
    p.hidesOnDeactivate = false
    p.contentView = NSHostingView(rootView: IslandView(m: m, live: live, onNext: { [weak self] in self?.askNext() }, onFeedback: { [weak self] up in self?.feedback(up) },
      onSay: { [weak self] q in self?.sayPrepared(q) }, onCopyText: { t in NSPasteboard.general.clearContents(); NSPasteboard.general.setString(t, forType: .string) }, settings: settings, conns: conns, profileList: (ListenConfig.load().profiles ?? []).map { ($0.name, String($0.port)) }, ctx: ctx, onDropFiles: { [weak self] u in self?.dropFiles(u) }, onCloseContext: { [weak self] in self?.closeContext() },
      onFinishOnboarding: { [weak self] in self?.finishOnboarding(runDemo: false) }, onStartDemo: { [weak self] in self?.finishOnboarding(runDemo: true) }))
    panel = p
    m.onDone = { [weak self] in self?.afterAnswer(); if let s = self { s.event("answer", ["first_word_s": s.m.lastFirstWord, "kind": s.m.asked ? "asked" : (s.m.live ? "live" : "typed")]) } }
    NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] e in self?.key(e) ?? e }
    registerHotKey(); setupStatusItem()
    Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { _ in MainActor.assumeIsolated { self.refreshMeeting(); self.refreshBrief() } }; refreshMeeting(); refreshBrief()
    let args = CommandLine.arguments
    if args.contains("--listen") { toggleListen() }
    if let i = args.firstIndex(of: "--selftest-ask"), i + 1 < args.count {
      m.manual = true; surface(key: true); m.question = args[i + 1]; m.ask()
      DispatchQueue.main.asyncAfter(deadline: .now() + 12) { print("SELFTEST " + self.m.status + " · sources \(self.m.sources.count) · chars \(self.m.answer.count)"); fflush(stdout); NSApp.terminate(nil) }
    }
    if let i = args.firstIndex(of: "--demo-phase"), i + 1 < args.count { demo(args[i + 1]) }
    if let i = args.firstIndex(of: "--demo-save"), i + 1 < args.count {
      let out = args[i + 1]
      DispatchQueue.main.asyncAfter(deadline: .now() + 4.5) {
        if let v = self.panel.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
          v.cacheDisplay(in: v.bounds, to: rep)
          try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
        }
        NSApp.terminate(nil)
      }
    }
    if args.contains("--demo-tour") { tour() }
    let hasDevArg = args.contains { $0.hasPrefix("--demo-") || $0.hasPrefix("--selftest-") }
    if !hasDevArg {
      if let script = Bundle.main.resourceURL?.appendingPathComponent("service/bootstrap-service.sh"),
         FileManager.default.isExecutableFile(atPath: script.path) {
        ensureBundledService(script: script)
      } else if !UserDefaults.standard.bool(forKey: "onboardingDone") {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { self.checkFirstRun() }
      }
    }
    if let i = args.firstIndex(of: "--demo-drop"), i + 1 < args.count {
      dropFiles([URL(fileURLWithPath: args[i + 1])])
      if let j = args.firstIndex(of: "--demo-note"), j + 1 < args.count {
        let note = args[j + 1]
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { if let p = self.ctx.meetings.first(where: { $0.title.contains(ProcessInfo.processInfo.environment["WINGMAN_DEMO_MATCH"] ?? "~") }) { self.ctx.pick = p }; self.ctx.note = note; self.ctx.add() } }
    }
  }

  // ----- keys -----
  func key(_ e: NSEvent) -> NSEvent? {
    if e.type == .flagsChanged { let c = e.modifierFlags.contains(.command); if c != live.cmdHeld { withAnimation(.easeOut(duration: 0.12)) { live.cmdHeld = c } }; return e }
    let cmd = e.modifierFlags.contains(.command)
    switch Int(e.keyCode) {
    case kVK_Escape where live.showOnboarding: withAnimation(live.spring()) { live.showOnboarding = false }; hideIfIdle(); return nil
    case kVK_Escape where live.showContext: closeContext(); return nil
    case kVK_Escape where live.showToday: withAnimation(live.spring()) { live.showToday = false }; hideIfIdle(); return nil
    case kVK_Escape where live.showSettings: withAnimation(live.spring()) { live.showSettings = false }; rebuildListenMode(); hideIfIdle(); return nil
    case kVK_Escape where live.phase == .landed: set(.idle); hideIfIdle(); return nil
    case kVK_Escape where live.phase == .pre && !live.started.isEmpty: live.started = ""; set(.idle); hideIfIdle(); return nil
    case kVK_Escape: if live.showBrief { withAnimation(live.spring()) { live.showBrief = false }; dismissedBrief = live.brief?.event_id; if live.phase == .pre { set(.idle); hideIfIdle() }; return nil }; close(); return nil
    case kVK_Return where live.showBrief: withAnimation(live.spring()) { live.showBrief = false }; if !listener.running { toggleListen() }; return nil
    case kVK_Tab where !live.nextQ.isEmpty && sheetOpen: askNext(); return nil
    case kVK_ANSI_1 where cmd: m.depth = "brief"; m.ask(); return nil
    case kVK_ANSI_2 where cmd: m.depth = "say"; m.ask(); return nil
    case kVK_ANSI_3 where cmd, kVK_ANSI_D where cmd: m.depth = "deep"; m.ask(); return nil
    case kVK_ANSI_C where cmd && sheetOpen && (NSApp.keyWindow?.firstResponder as? NSTextView)?.selectedRange().length ?? 0 == 0: m.copy(); return nil
    case kVK_UpArrow where cmd: feedback(true); return nil
    case kVK_DownArrow where cmd: feedback(false); return nil
    default: return e
    }
  }
  var sheetOpen: Bool { live.phase == .asked || m.manual }
  // ----- context: files dropped on the pill / brief -----
  func dropFiles(_ urls: [URL]) {
    ctx.files = urls; ctx.note = ""; ctx.result = nil; ctx.done = false; ctx.error = ""; ctx.editing = false
    ctx.load(ports: profiles.isEmpty ? [m.port] : profiles.map { String($0.port) }, prefer: live.showBrief ? live.brief?.event_id : nil)
    live.showBrief = false; live.showSettings = false
    withAnimation(live.spring()) { live.showContext = true }; surface(key: true)
  }
  func closeContext() { withAnimation(live.spring()) { live.showContext = false }; refreshBrief(); if live.phase == .idle && !m.manual { hideIfIdle() } }
  func close() {
    m.manual = false
    if listener.running { set(.listening) } else { set(.idle); m.question = ""; DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self.hideIfIdle() } }
  }
  func set(_ p: Phase) { withAnimation(live.spring()) { live.phase = p } }

  // ----- hotkey: one key -----
  func hotkey() {
    switch live.phase {
    case .pre where !live.started.isEmpty: live.started = ""; toggleListen()
    case .pre: withAnimation(live.spring()) { live.showBrief.toggle() }; surface(key: true)
    case .idle:
      if live.brief != nil && !m.manual && briefIsCurrent { set(.pre); withAnimation(live.spring()) { live.showBrief = true }; surface(key: true); return }
      if panel.isVisible && m.manual { close() } else { m.manual = true; m.asked = false; m.question = ""; m.answer = ""; m.sources = []; surface(key: true) }
    case .listening: m.manual = true; m.asked = false; m.question = ""; m.answer = ""; m.sources = []; set(.idle); surface(key: true)
    case .ghost: takeGhost()
    case .asked: surface(key: true)
    case .folded: set(.asked); surface(key: true)
    case .landed: set(.idle); m.manual = false; hideIfIdle()
    }
    let ps = NSScreen.screens.first(where: { NSMouseInRect(NSPoint(x: panel.frame.midX, y: panel.frame.maxY - 30), $0.frame, false) })
    if screenChoice == "mouse" && ps != targetScreen() { place() }
  }

  // ----- live -----
  // ----- profile router: the profile whose calendar has the current meeting wins; menu can pin one -----
  // WINGMAN_PORT pins one service (demo / dev): no profile routing, so nothing else can show up
  let profiles: [ProfileRef] = ProcessInfo.processInfo.environment["WINGMAN_PORT"] != nil ? [] : (ListenConfig.load().profiles ?? [])
  var profileChoice: String { get { UserDefaults.standard.string(forKey: "profile") ?? "auto" } set { UserDefaults.standard.set(newValue, forKey: "profile") } }
  func activate(_ name: String) {
    guard let p = profiles.first(where: { $0.name == name }), !listener.running else { return }
    if live.profile != p.name { live.profile = p.name; m.port = String(p.port); listener.profile = p; settings.port = String(p.port); live.brief = nil; refreshBrief() }
  }
  func routeProfile(completion: @escaping () -> Void = {}) {
    if profileChoice != "auto" { activate(profileChoice); completion(); return }
    guard profiles.count > 1 else { if let p = profiles.first { activate(p.name) }; completion(); return }
    let g = DispatchGroup(); var hits: [(String, Date)] = []
    for p in profiles {
      g.enter()
      URLSession.shared.dataTask(with: URL(string: "http://127.0.0.1:\(p.port)/now")!) { d, _, _ in
        if let d, let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any], let s = (j["start"] as? String).flatMap({ ISO8601DateFormatter().date(from: $0) }) { DispatchQueue.main.async { hits.append((p.name, s)) } }
        g.leave()
      }.resume()
    }
    g.notify(queue: .main) {
      if let best = hits.max(by: { $0.1 < $1.1 }) { self.activate(best.0) }     // the most recently started meeting
      else if self.live.profile.isEmpty, let p = self.profiles.first { self.activate(p.name) }
      completion()
    }
  }

  // auto-listen: "ask" (default) shows a "Started · ⌥Space listen" pill; "always" starts on its own; "never" does nothing
  var listenMode: String { UserDefaults.standard.string(forKey: "listenMode") ?? "ask" }
  var promptedFor: Set<String> = []
  func refreshMeeting() {
    routeProfile { self.refreshMeetingActive() }
  }
  func refreshMeetingActive() {
    URLSession.shared.dataTask(with: URL(string: "http://127.0.0.1:\(m.port)/now")!) { d, _, _ in
      let j = d.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
      DispatchQueue.main.async {
        self.meetingSize = j["attendees"] as? Int ?? 0
        guard let id = j["id"] as? String, let title = j["title"] as? String, let st = (j["start"] as? String).flatMap({ ISO8601DateFormatter().date(from: $0) }),
              self.meetingSize >= 2, !self.listener.running, self.listenMode != "never", !self.promptedFor.contains(id) else { return }
        let since = -st.timeIntervalSinceNow
        guard since > -60 && since < 10 * 60 else { return }       // from 1 min before to 10 min after the start
        self.promptedFor.insert(id)
        if self.listenMode == "always" { self.toggleListen(); return }
        if self.live.phase == .idle || self.live.phase == .pre {
          self.live.started = title; withAnimation(self.live.spring()) { self.live.showBrief = false }; self.set(.pre); self.live.doBank(9); self.surface(key: false)
        }
      }
    }.resume()
  }
  // ----- validation events (local, for the weekly report) -----
  func event(_ type: String, _ extra: [String: Any] = [:]) {
    var req = URLRequest(url: URL(string: "http://127.0.0.1:\(m.port)/event")!); req.httpMethod = "POST"
    req.setValue("application/json", forHTTPHeaderField: "Content-Type"); req.httpBody = try? JSONSerialization.data(withJSONObject: ["type": type].merging(extra) { a, _ in a })
    URLSession.shared.dataTask(with: req).resume()
  }

  // ----- wingman:// links (desktop widget): brief, recap, copy, today -----
  func application(_ application: NSApplication, open urls: [URL]) { for u in urls { handle(u) } }
  func handle(_ u: URL) {
    guard u.scheme == "wingman" else { return }
    let q = Dictionary(uniqueKeysWithValues: (URLComponents(url: u, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
    let port = q["port"].flatMap { Int($0) != nil ? $0 : nil } ?? m.port
    switch u.host ?? "" {
    case "brief": openBrief(q["event"] ?? "", port)
    case "recap": openRecap(q["id"] ?? "", port)
    case "copy": copyDraft(q["id"] ?? "", port)
    case "today": openToday()
    default: openToday()
    }
  }
  func closeOverlays() { live.showBrief = false; live.showSettings = false; live.showContext = false; live.showToday = false; m.manual = false }
  func openToday() {
    let t = TodayModel.shared; t.ports = profiles.isEmpty ? [m.port] : profiles.map { String($0.port) }
    t.openBrief = { [weak self] e, p in self?.openBrief(e, p) }; t.openRecap = { [weak self] r, p in self?.openRecap(r, p) }; t.copyDraft = { [weak self] a, p in self?.copyDraft(a, p) }
    t.finished = []; closeOverlays(); if live.phase == .landed || live.phase == .pre { set(.idle) }
    withAnimation(live.spring()) { live.showToday = true }; surface(key: true); t.load()
  }
  func openBrief(_ event: String, _ port: String) {
    guard event.range(of: #"^[A-Za-z0-9_\-]+$"#, options: .regularExpression) != nil, let u = URL(string: "http://127.0.0.1:\(port)/brief?event=\(event)") else { return }
    URLSession.shared.dataTask(with: u) { d, _, _ in
      guard let d, let b = try? JSONDecoder().decode(Brief.self, from: d), b.event_id != nil, b.error == nil else { return }
      DispatchQueue.main.async {
        self.closeOverlays(); self.live.brief = b; self.dismissedBrief = nil; self.set(.pre)
        withAnimation(self.live.spring()) { self.live.showBrief = true }; self.surface(key: true)
      }
    }.resume()
  }
  func openRecap(_ id: String, _ port: String) {
    guard let u = URL(string: "http://127.0.0.1:\(port)/recaps/\(id)") else { return }
    URLSession.shared.dataTask(with: u) { d, _, _ in
      guard let d, let r = try? JSONDecoder().decode(Recap.self, from: d), r.summary != nil else { return }
      DispatchQueue.main.async { self.closeOverlays(); self.live.log = []; self.live.recapping = false; self.live.recap = r; self.set(.landed); self.surface(key: true) }
    }.resume()
  }
  func copyDraft(_ id: String, _ port: String) {
    guard let enc = id.addingPercentEncoding(withAllowedCharacters: .alphanumerics), let u = URL(string: "http://127.0.0.1:\(port)/actions/draft?id=\(enc)") else { return }
    URLSession.shared.dataTask(with: u) { d, _, _ in
      guard let d, let j = try? JSONSerialization.jsonObject(with: d) as? [String: String], let t = j["draft"], !t.isEmpty else { return }
      DispatchQueue.main.async {
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(t, forType: .string)
        if self.live.phase == .idle && !self.live.showToday {
          self.live.folded = "Draft copied"; self.set(.folded); self.surface(key: false)
          DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { if self.live.phase == .folded && self.live.folded == "Draft copied" { self.set(.idle); self.hideIfIdle() } }
        }
      }
    }.resume()
  }

  // ----- brief -----
  var dismissedBrief: String?
  var briefIsCurrent: Bool { guard let d = live.brief?.startDate else { return false }; let s = d.timeIntervalSinceNow; return s < 20 * 60 && s > -120 * 60 }
  func refreshBrief() {
    let ev = ProcessInfo.processInfo.environment["WINGMAN_DEMO_EVENT"].map { "?event=" + $0 } ?? ""
    URLSession.shared.dataTask(with: URL(string: "http://127.0.0.1:\(m.port)/brief" + ev)!) { d, _, _ in
      guard let d, let b = try? JSONDecoder().decode(Brief.self, from: d), b.event_id != nil, b.error == nil else { return }
      DispatchQueue.main.async {
        self.live.brief = b
        if (UserDefaults.standard.object(forKey: "showBriefPill") as? Bool ?? true) && self.live.phase == .idle && !self.m.manual && self.briefIsCurrent && b.event_id != self.dismissedBrief,
           let s = b.startDate?.timeIntervalSinceNow, s > 0 { self.set(.pre); self.surface(key: false) }   // the pill only, never steals focus
      }
    }.resume()
  }
  func words(_ t: String) -> Set<String> { Set(t.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { $0.count > 3 }) }
  func preparedMatch(_ text: String) -> BriefQ? {
    let w = words(text); guard !w.isEmpty else { return nil }
    return (live.brief?.likely_questions ?? []).map { ($0, Double(words($0.q).intersection(w).count) / Double(max(1, min(w.count, words($0.q).count)))) }
      .filter { $0.1 >= 0.5 }.max { $0.1 < $1.1 }?.0
  }
  func sayPrepared(_ q: BriefQ) {
    withAnimation(live.spring()) { live.showBrief = false }
    m.depth = "say"; m.asked = false; m.manual = true; m.show(q.q, q.say, []); m.status = "prepared in the brief · instant"
    if live.phase == .pre { set(.idle) }; surface(key: true)
  }

  func askedScore(_ text: String) -> Double {
    let t = " " + text.lowercased() + " "
    let qWords = ["what", "when", "how", "why", "who", "where", "which", "can", "could", "would", "will", "do", "does", "did", "is", "are", "should"]
    let first = t.split(separator: " ").first.map(String.init) ?? ""
    let question = t.contains("?") || qWords.contains(first)
    guard question else { return 0 }
    var s = 0.3
    if !userName.isEmpty && t.contains(userName) { s += 0.6 }
    if [" you ", " your ", " you?", "can you", "could you", "do you"].contains(where: { t.contains($0) }) { s += 0.2 }
    if meetingSize > 0 && meetingSize <= 3 { s += 0.3 }
    return s
  }
  func onMeetingLine(_ speaker: String, _ text: String) {
    guard speaker == "others" else { return }
    let s = askedScore(text)
    if s < 0.5 { checkPointer(text) }
    if s >= 0.8, Date().timeIntervalSince(lastTrigger) > 8 {   // a new strong question replaces the current one
      lastTrigger = Date(); live.doBank(14); event("asked_trigger")
      m.question = text; m.depth = "say"; m.live = true; m.asked = true; live.nextQ = ""; live.nextReady = false
      set(.asked); surface(key: false)
      if let p = preparedMatch(text) { m.show(text, p.say, []); m.status = "prepared in the brief · instant"; afterAnswer() } else { m.ask() }
    } else if s >= 0.5, live.phase == .listening {
      live.doBank(9); live.ghostKind = "question"; event("question_shown"); withAnimation(live.spring()) { live.ghost = text; live.phase = .ghost }
      ghostTimer?.invalidate(); ghostTimer = Timer.scheduledTimer(withTimeInterval: 12, repeats: false) { _ in MainActor.assumeIsolated { if self.live.phase == .ghost { self.set(.listening) } } }
    }
  }
  // topic pointers (only when a brief exists): one per item per meeting, high confidence only
  var shownPointers: Set<String> = []
  func checkPointer(_ text: String) {
    guard live.phase == .listening, live.brief != nil, text.split(separator: " ").count >= 6 else { return }
    var req = URLRequest(url: URL(string: "http://127.0.0.1:\(m.port)/pointer")!); req.httpMethod = "POST"; req.timeoutInterval = 10
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    req.httpBody = try? JSONSerialization.data(withJSONObject: ["text": text, "event_id": live.brief?.event_id ?? ""])
    URLSession.shared.dataTask(with: req) { d, _, _ in
      guard let d, let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any], let it = j["item"] as? [String: Any],
            let title = it["title"] as? String, let detail = it["detail"] as? String else { return }
      DispatchQueue.main.async {
        guard self.live.phase == .listening, !self.shownPointers.contains(title) else { return }
        self.shownPointers.insert(title); self.event("pointer_shown"); self.live.doBank(6); self.live.ghostKind = "topic"; self.live.ghostDetail = detail
        withAnimation(self.live.spring()) { self.live.ghost = title; self.live.phase = .ghost }
        self.ghostTimer?.invalidate(); self.ghostTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: false) { _ in MainActor.assumeIsolated { if self.live.phase == .ghost { self.set(.listening) } } }
      }
    }.resume()
  }
  func takeGhost() {
    event(live.ghostKind == "topic" ? "pointer_opened" : "question_taken")
    if live.ghostKind == "topic" { ghostTimer?.invalidate(); m.depth = "say"; m.asked = false; m.manual = false; m.show(live.ghost, live.ghostDetail, []); m.status = "from your brief · instant"; set(.asked); surface(key: true); return }
    ghostTimer?.invalidate(); m.question = live.ghost; m.depth = "say"; m.live = true; m.asked = true; live.nextQ = ""; live.nextReady = false; set(.asked); surface(key: true); m.ask() }
  func onSpeechStart(_ speaker: String) {
    guard speaker == "me", live.phase == .asked, m.asked, !m.answer.isEmpty, !m.manual else { return }
    let firstLine = m.answer.replacingOccurrences(of: "• ", with: "").components(separatedBy: CharacterSet(charactersIn: ".\n")).first ?? ""
    live.folded = "“" + String(firstLine.prefix(64)) + "”"; set(.folded)
  }
  func afterAnswer() {
    if m.asked { live.log.append((m.question, m.answer)) }
    guard m.live || m.asked else { return }
    let q = m.question, a = m.answer
    live.nextQ = ""; live.nextReady = false
    var req = URLRequest(url: URL(string: "http://127.0.0.1:\(m.port)/next")!); req.httpMethod = "POST"; req.timeoutInterval = 60
    req.setValue("application/json", forHTTPHeaderField: "Content-Type"); req.httpBody = try? JSONSerialization.data(withJSONObject: ["q": q, "answer": a])
    withAnimation(live.spring()) { live.nextQ = "thinking of the next question…" }
    URLSession.shared.dataTask(with: req) { d, _, _ in
      guard let d, let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any], let nq = j["question"] as? String, !nq.isEmpty else { return }
      let srcs = (try? JSONDecoder().decode([Source].self, from: JSONSerialization.data(withJSONObject: j["sources"] ?? []))) ?? []
      DispatchQueue.main.async { withAnimation(self.live.spring()) { self.live.nextQ = nq; self.live.nextReady = true }; self.live.nextAnswer = (j["answer"] as? String) ?? ""; self.live.nextSources = srcs }
    }.resume()
  }
  func askNext() {
    guard !live.nextQ.isEmpty else { return }
    if live.nextReady { m.show(live.nextQ, live.nextAnswer, live.nextSources); let q = live.nextQ; live.nextQ = ""; m.question = q; afterAnswer() }
    else { m.question = live.nextQ; live.nextQ = ""; m.ask() }
  }
  func feedback(_ up: Bool) {
    let dir = (ListenConfig.load().store as NSString).expandingTildeInPath + "/feedback.jsonl"
    let rec: [String: Any] = ["ts": ISO8601DateFormatter().string(from: Date()), "q": m.question, "answer": m.answer, "depth": m.depth, "helpful": up, "asked": m.asked]
    if let d = try? JSONSerialization.data(withJSONObject: rec) {
      if !FileManager.default.fileExists(atPath: dir) { FileManager.default.createFile(atPath: dir, contents: nil) }
      if let h = FileHandle(forWritingAtPath: dir) { h.seekToEndOfFile(); h.write(d + "\n".data(using: .utf8)!); h.closeFile() } }
    m.status = up ? "helpful · saved" : "not helpful · saved"; event(up ? "feedback_up" : "feedback_down")
  }

  // ----- listening -----
  @objc func toggleListen() {
    if listener.running {
      let file = (listener.outPath as NSString).lastPathComponent
      listener.stop(); listenItem.title = "Start listening"; m.live = false
      live.recap = nil; live.recapping = true; set(.landed); surface(key: true)
      var req = URLRequest(url: URL(string: "http://127.0.0.1:\(m.port)/recap")!); req.httpMethod = "POST"; req.timeoutInterval = 120
      req.setValue("application/json", forHTTPHeaderField: "Content-Type"); req.httpBody = try? JSONSerialization.data(withJSONObject: ["file": file])
      URLSession.shared.dataTask(with: req) { d, _, _ in
        let r = d.flatMap { try? JSONDecoder().decode(Recap.self, from: $0) }
        DispatchQueue.main.async { withAnimation(self.live.spring()) { self.live.recap = r; self.live.recapping = false } }
      }.resume()
    } else {
      listenItem.title = "Stop listening"; m.live = true; live.log = []; live.startedAt = Date(); live.showBrief = false; shownPointers = []
      if let p = profiles.first(where: { $0.name == live.profile }) { listener.profile = p }
      set(.listening); surface(key: false)
      Task { await listener.start() }
    }
  }
  func demo(_ p: String) {   // dev: show a phase for screenshots
    live.startedAt = Date()
    switch p {
    case "listening": set(.listening); surface(key: false)
    case "ghost": live.ghost = "what did we decide about the onboarding form?"; set(.ghost); surface(key: false)
    case "asked": m.question = "When is the holdout read-out planned?"; m.depth = "say"; m.asked = true; m.live = true; set(.asked); surface(key: false); m.ask()
    case "brief": refreshBrief(); DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { self.set(.pre); withAnimation(self.live.spring()) { self.live.showBrief = true }; self.surface(key: false) }
    case "settings": menuSettings()
    case "onboarding": openOnboarding()
    case "today": openToday()
    case "tour": tour()
    case "landed":
      live.log = [("Alex, what did you and Maya agree on for the pilot fields?", "")]; live.recapping = true; set(.landed); surface(key: false)
      var req = URLRequest(url: URL(string: "http://127.0.0.1:\(m.port)/recap")!); req.httpMethod = "POST"; req.setValue("application/json", forHTTPHeaderField: "Content-Type")
      req.httpBody = try? JSONSerialization.data(withJSONObject: ["file": ProcessInfo.processInfo.environment["WINGMAN_DEMO_LIVE"] ?? ""])
      URLSession.shared.dataTask(with: req) { d, _, _ in let r = d.flatMap { try? JSONDecoder().decode(Recap.self, from: $0) }
        DispatchQueue.main.async { withAnimation(self.live.spring()) { self.live.recap = r; self.live.recapping = false } } }.resume()
    default: break
    }
  }

  // dev: a scripted ~35 s tour of the real UI on the demo pack (for screenshots and the README video)
  var tourLevel: Timer?
  var backdrop: NSWindow?
  func showBackdrop() {
    let f = targetScreen().frame
    let w = NSWindow(contentRect: f, styleMask: [.borderless], backing: .buffered, defer: false)
    w.level = .floating; w.isOpaque = true; w.backgroundColor = NSColor(red: 0.03, green: 0.035, blue: 0.04, alpha: 1)
    w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]; w.ignoresMouseEvents = true
    w.contentView = NSHostingView(rootView: DemoBackdrop()); w.setFrame(f, display: true); w.orderFrontRegardless(); backdrop = w
    panel.orderFrontRegardless()
  }
  func tour() {
    let at: (Double, @escaping () -> Void) -> Void = { t, f in DispatchQueue.main.asyncAfter(deadline: .now() + t, execute: f) }
    showBackdrop()
    refreshBrief()
    at(1.5) { self.set(.pre); self.surface(key: false) }
    at(4.0) { withAnimation(self.live.spring()) { self.live.showBrief = true } }
    at(10.5) { withAnimation(self.live.spring()) { self.live.showBrief = false }; self.live.startedAt = Date(); self.set(.listening)
      self.tourLevel = Timer.scheduledTimer(withTimeInterval: 0.12, repeats: true) { _ in MainActor.assumeIsolated { self.live.level = Double.random(in: 0.25...0.95) } } }
    at(14.5) { self.live.doBank(9); self.live.ghostKind = "question"; withAnimation(self.live.spring()) { self.live.ghost = "what did we decide about the onboarding form?"; self.live.phase = .ghost } }
    at(18.5) { self.live.doBank(14); self.m.question = "Jordan, when is the pilot read-out planned?"; self.m.depth = "say"; self.m.asked = true; self.m.live = true
      self.set(.asked); self.m.ask() }
    at(28.0) { self.live.folded = "“End of March, on the onboarding play”"; self.set(.folded) }
    at(31.0) { self.tourLevel?.invalidate(); self.live.level = 0; self.live.log = [("Jordan, when is the pilot read-out planned?", "")]; self.live.recapping = true; self.set(.landed)
      var req = URLRequest(url: URL(string: "http://127.0.0.1:\(self.m.port)/recap")!); req.httpMethod = "POST"; req.setValue("application/json", forHTTPHeaderField: "Content-Type")
      req.httpBody = try? JSONSerialization.data(withJSONObject: [:] as [String: Any])
      URLSession.shared.dataTask(with: req) { d, _, _ in let r = d.flatMap { try? JSONDecoder().decode(Recap.self, from: $0) }
        DispatchQueue.main.async { withAnimation(self.live.spring()) { self.live.recap = r; self.live.recapping = false } } }.resume() }
  }

  // ----- menu -----
  let screenMenu = NSMenu(); let listenModeMenu = NSMenu(); let profileMenu = NSMenu()
  func rebuildProfileMenu() {
    profileMenu.removeAllItems()
    for (k, t) in [("auto", "Auto (from the calendar)")] + profiles.map({ ($0.name, $0.name.capitalized) }) {
      let it = NSMenuItem(title: t, action: #selector(pickProfile(_:)), keyEquivalent: ""); it.target = self; it.representedObject = k
      it.state = k == profileChoice ? .on : .off; profileMenu.addItem(it) }
  }
  @objc func pickProfile(_ s: NSMenuItem) { profileChoice = (s.representedObject as? String) ?? "auto"; rebuildProfileMenu(); routeProfile() }
  func rebuildListenMode() {
    listenModeMenu.removeAllItems()
    for (k, t) in [("ask", "Ask me (pill)"), ("always", "Start listening"), ("never", "Do nothing")] {
      let it = NSMenuItem(title: t, action: #selector(pickListenMode(_:)), keyEquivalent: ""); it.target = self; it.representedObject = k
      it.state = k == listenMode ? .on : .off; listenModeMenu.addItem(it) }
  }
  @objc func pickListenMode(_ s: NSMenuItem) { UserDefaults.standard.set(s.representedObject as? String, forKey: "listenMode"); rebuildListenMode() }
  func setupStatusItem() {
    statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    if let b = statusItem.button {
      let img = Bundle.main.image(forResource: "MenuBarIcon") ?? NSImage(systemSymbolName: "airplane", accessibilityDescription: "Wingman")
      img?.size = NSSize(width: 18, height: 18); img?.isTemplate = true; b.image = img; b.toolTip = "Wingman (\(hotkeyLabel))"
    }
    let menu = NSMenu()
    let open = NSMenuItem(title: "Open Wingman  (\(hotkeyLabel))", action: #selector(menuOpen), keyEquivalent: ""); open.target = self; menu.addItem(open)
    let scr = NSMenuItem(title: "Show on", action: nil, keyEquivalent: ""); scr.submenu = screenMenu; rebuildScreenMenu(); menu.addItem(scr)
    NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { _ in MainActor.assumeIsolated { self.rebuildScreenMenu() } }
    listenItem.action = #selector(toggleListen); listenItem.target = self
    listener.onStatus = { [weak self] s in DispatchQueue.main.async { self?.listenStatus.title = "Listen: " + s } }
    listener.onLine = { [weak self] sp, tx in DispatchQueue.main.async { self?.onMeetingLine(sp, tx) } }
    listener.onLevel = { [weak self] v in DispatchQueue.main.async { self?.live.level = v } }
    listener.onSpeechStart = { [weak self] sp in DispatchQueue.main.async { self?.onSpeechStart(sp) } }
    menu.addItem(.separator()); menu.addItem(listenItem); menu.addItem(listenStatus)
    let lm = NSMenuItem(title: "When a meeting starts", action: nil, keyEquivalent: ""); lm.submenu = listenModeMenu; rebuildListenMode(); menu.addItem(lm)
    if profiles.count > 1 { let pm = NSMenuItem(title: "Profile", action: nil, keyEquivalent: ""); pm.submenu = profileMenu; rebuildProfileMenu(); menu.addItem(pm) }
    menu.addItem(.separator()); menu.addItem(healthItem); attentionItem.target = self; menu.addItem(attentionItem)
    let cal = NSMenuItem(title: "Record speaker sample (during a call)", action: #selector(recordSpeakerSample), keyEquivalent: ""); cal.target = self
    menu.addItem(.separator()); menu.addItem(cal)
    let td = NSMenuItem(title: "Today…", action: #selector(menuToday), keyEquivalent: "t"); td.target = self; menu.addItem(td)
    let wiz = NSMenuItem(title: "Setup wizard…", action: #selector(menuOnboarding), keyEquivalent: ""); wiz.target = self
    let st = NSMenuItem(title: "Settings…", action: #selector(menuSettings), keyEquivalent: ","); st.target = self
    menu.addItem(.separator()); menu.addItem(wiz); menu.addItem(st)
    let quit = NSMenuItem(title: "Quit Wingman", action: #selector(menuQuit), keyEquivalent: "q"); quit.target = self
    menu.addItem(.separator()); menu.addItem(quit)
    statusItem.menu = menu
    Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in MainActor.assumeIsolated { self.refreshHealth() } }; refreshHealth()
  }
  func rebuildScreenMenu() {
    screenMenu.removeAllItems()
    for (key, title) in [("mouse", "Follow mouse")] + NSScreen.screens.map({ ($0.localizedName, $0.localizedName) }) {
      let it = NSMenuItem(title: title, action: #selector(pickScreen(_:)), keyEquivalent: ""); it.target = self
      it.representedObject = key; it.state = (key == screenChoice) ? .on : .off; screenMenu.addItem(it)
    }
  }
  @objc func pickScreen(_ s: NSMenuItem) { screenChoice = (s.representedObject as? String) ?? "mouse"; rebuildScreenMenu(); if panel.isVisible { place() } }
  @objc func menuOpen() { hotkey() }
  @objc func menuQuit() { NSApp.terminate(nil) }
  @objc func menuToday() { openToday() }
  @objc func recordSpeakerSample() {
    guard MeetSpeakers.trusted(prompt: true) else { listenStatus.title = "Listen: allow Accessibility for Wingman first"; return }
    let dir = (ListenConfig.load().store as NSString).expandingTildeInPath + "/ax-samples"
    var files: [String] = []
    for i in 0..<5 { DispatchQueue.main.asyncAfter(deadline: .now() + Double(i) * 2) { files.append(self.listener.meet.dump(to: dir)); if files.count == 5 { self.listenStatus.title = "Listen: speaker sample saved (\(files.count) snapshots)" } } }
  }
  @objc func menuOnboarding() { openOnboarding() }
  func openOnboarding() {
    m.manual = false; live.showBrief = false; live.showSettings = false; live.showToday = false; live.showContext = false
    conns.port = m.port; conns.load()
    withAnimation(live.spring()) { live.showOnboarding = true }
    surface(key: true)
  }
  func finishOnboarding(runDemo: Bool) {
    UserDefaults.standard.set(true, forKey: "onboardingDone")
    withAnimation(live.spring()) { live.showOnboarding = false }
    refreshBrief(); refreshHealth()
    if runDemo { tour() } else { hideIfIdle() }
  }
  func applicationWillTerminate(_ n: Notification) {
    servicePoll?.invalidate(); servicePoll = nil
    if let p = bundledService, p.isRunning { p.terminate() }
  }
  func ensureBundledService(script: URL) {
    guard let healthURL = URL(string: "http://127.0.0.1:\(m.port)/health") else { return }
    URLSession.shared.dataTask(with: healthURL) { _, resp, _ in
      let ok = (resp as? HTTPURLResponse)?.statusCode == 200
      DispatchQueue.main.async {
        if ok {
          if !UserDefaults.standard.bool(forKey: "onboardingDone") { self.checkFirstRun() }
          return
        }
        self.startBundledService(script: script, healthURL: healthURL)
      }
    }.resume()
  }
  func startBundledService(script: URL, healthURL: URL) {
    healthItem.title = "Ask service: starting (first run ~30 s)..."
    let logsDir = ("~/Library/Logs/Wingman" as NSString).expandingTildeInPath
    try? FileManager.default.createDirectory(atPath: logsDir, withIntermediateDirectories: true)
    let logPath = logsDir + "/bootstrap.log"
    if !FileManager.default.fileExists(atPath: logPath) { FileManager.default.createFile(atPath: logPath, contents: nil) }
    let logHandle = FileHandle(forWritingAtPath: logPath)
    logHandle?.seekToEndOfFile()

    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: "/bin/bash")
    proc.arguments = [script.path, "--port", m.port]
    var env = ProcessInfo.processInfo.environment
    let basePath = env["PATH"] ?? "/usr/bin:/bin"
    env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:\(NSHomeDirectory())/.local/bin:\(basePath)"
    proc.environment = env
    proc.standardOutput = logHandle
    proc.standardError = logHandle
    do {
      try proc.run()
      bundledService = proc
    } catch {
      healthItem.title = "Ask service: failed to start"
      return
    }

    var attempts = 0
    servicePoll?.invalidate()
    servicePoll = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] timer in
      attempts += 1
      URLSession.shared.dataTask(with: healthURL) { _, resp, _ in
        let ok = (resp as? HTTPURLResponse)?.statusCode == 200
        DispatchQueue.main.async {
          guard let self else { timer.invalidate(); return }
          if ok {
            timer.invalidate(); self.servicePoll = nil
            self.refreshHealth(); self.refreshBrief(); self.conns.load()
            if !UserDefaults.standard.bool(forKey: "onboardingDone") { self.checkFirstRun() }
          } else if attempts >= 45 || !(self.bundledService?.isRunning ?? false) {
            timer.invalidate(); self.servicePoll = nil
            self.healthItem.title = "Ask service: check ~/Library/Logs/Wingman/bootstrap.log"
          }
        }
      }.resume()
    }
  }
  func checkFirstRun() {
    guard let url = URL(string: "http://127.0.0.1:\(m.port)/connections") else { return }
    URLSession.shared.dataTask(with: url) { d, _, _ in
      guard let d, let l = try? JSONDecoder().decode(ConnList.self, from: d) else { return }
      let hasClaude = l.connections.contains { $0.id == "anthropic" && $0.connected }
      DispatchQueue.main.async {
        if hasClaude { UserDefaults.standard.set(true, forKey: "onboardingDone") }
        else { self.openOnboarding() }
      }
    }.resume()
  }
  @objc func menuSettings() { m.manual = false; live.showBrief = false; live.showOnboarding = false; conns.port = m.port; conns.load(); withAnimation(live.spring()) { live.showSettings = true }; surface(key: true) }
  func refreshHealth() {
    // connection attention across all profiles (shown in the menu + menu bar icon)
    for p in profiles.isEmpty ? [ProfileRef(name: "work", port: Int(m.port) ?? 8787, store: "", vocabulary_file: nil)] : profiles {
      URLSession.shared.dataTask(with: URL(string: "http://127.0.0.1:\(p.port)/connections")!) { d, _, _ in
        let l = d.flatMap { try? JSONDecoder().decode(ConnList.self, from: $0) }
        DispatchQueue.main.async {
          self.attention[p.name] = (l?.connections ?? []).filter { $0.connected && $0.status == "down" }.map { $0.label }
          let all = self.attention.flatMap { k, v in v.map { "\($0) (\(k))" } }
          self.attentionItem.title = all.isEmpty ? "Connections: all ok" : "⚠︎ Needs attention: " + all.joined(separator: ", ")
          self.statusItem.button?.appearsDisabled = false
          self.statusItem.button?.toolTip = all.isEmpty ? "Wingman (\(self.hotkeyLabel))" : "Wingman · needs attention: " + all.joined(separator: ", ")
        }
      }.resume()
    }
    URLSession.shared.dataTask(with: URL(string: "http://127.0.0.1:\(m.port)/health")!) { data, _, _ in
      var title = "Ask service: not reachable"
      if let d = data, let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any], let n = j["items"] as? Int {
        let errs = (j["errors"] as? [String: Any])?.count ?? 0; title = "Ask service: \(n) items" + (errs > 0 ? " · \(errs) source error(s)" : " · ok") }
      DispatchQueue.main.async { self.healthItem.title = title }
    }.resume()
  }
  func registerHotKey() {
    var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
    InstallEventHandler(GetApplicationEventTarget(), { _, _, ud in
      let me = Unmanaged<App>.fromOpaque(ud!).takeUnretainedValue(); DispatchQueue.main.async { me.hotkey() }; return noErr
    }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), nil)
    // Wingman owns ⌥Space; fall back to ⌃⌥Space if taken.
    for (i, c) in [(UInt32(kVK_Space), UInt32(optionKey), "⌥Space"), (UInt32(kVK_Space), UInt32(controlKey | optionKey), "⌃⌥Space")].enumerated() {
      let id = EventHotKeyID(signature: OSType(0x57494E47), id: UInt32(i + 1))
      if RegisterEventHotKey(c.0, c.1, id, GetApplicationEventTarget(), 0, &hk) == noErr { hotkeyLabel = c.2; break }
    }
  }
}

MainActor.assumeIsolated {
  let app = NSApplication.shared; let d = App(); app.delegate = d; app.setActivationPolicy(.accessory)
  withExtendedLifetime(d) { app.run() }
}
