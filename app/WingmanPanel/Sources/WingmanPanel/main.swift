import AppKit
import SwiftUI
import Carbon.HIToolbox

// Wingman panel: Option+Space opens a floating Island (hidden from screen share).
// Type a question, Enter -> answer streams from the local Ask service (127.0.0.1).

struct Source: Identifiable, Decodable { let n: Int; let source: String; let title: String; let date: String; let url: String?; var id: Int { n } }
struct Footer: Decodable { let sources: [Source]; let t_first_word_s: Double?; let t_total_s: Double? }

@MainActor final class Model: ObservableObject {
  @Published var question = ""
  @Published var answer = ""
  @Published var sources: [Source] = []
  @Published var status = "Ask anything about your meetings, Slack, Jira, GitLab"
  @Published var busy = false
  @Published var depth = "brief"
  @Published var live = false
  @Published var askedBanner = ""
  var asked = ""
  var firstWordAt: Double? = nil
  var task: Task<Void, Never>?
  let port = ProcessInfo.processInfo.environment["WINGMAN_PORT"] ?? "8787"

  func ask(onDone: ((Double?, Double?) -> Void)? = nil) {
    let q = question.trimmingCharacters(in: .whitespaces); guard !q.isEmpty else { return }
    if q != asked { depth = depth == "brief" ? "brief" : depth }; asked = q
    task?.cancel(); answer = ""; sources = []; busy = true; status = "Searching…"; firstWordAt = nil
    let t0 = CACurrentMediaTime()
    task = Task {
      var req = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/ask")!)
      req.httpMethod = "POST"; req.setValue("application/json", forHTTPHeaderField: "Content-Type")
      req.httpBody = try? JSONSerialization.data(withJSONObject: ["q": q, "depth": depth, "live": live]); req.timeoutInterval = 120
      do {
        let (bytes, _) = try await URLSession.shared.bytes(for: req)
        var buf = Data(); var inFooter = false; var footer = Data()
        for try await b in bytes {
          if b == 0x1e { inFooter = true; continue }
          if inFooter { footer.append(b); continue }
          buf.append(b)
          if let s = String(data: buf, encoding: .utf8) {
            if firstWordAt == nil && !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { firstWordAt = CACurrentMediaTime() - t0 }
            answer += s; buf.removeAll()
            if answer.hasPrefix("- ") { answer = "• " + answer.dropFirst(2) }
            answer = answer.replacingOccurrences(of: "\n- ", with: "\n• ")
          }
        }
        answer = answer.trimmingCharacters(in: .whitespacesAndNewlines)
          .replacingOccurrences(of: "\n- ", with: "\n• ").replacingOccurrences(of: "^- ", with: "• ", options: .regularExpression)
        if let f = try? JSONDecoder().decode(Footer.self, from: footer) {
          sources = f.sources
          status = String(format: "first word %.1fs · total %.1fs · %d sources", f.t_first_word_s ?? 0, f.t_total_s ?? 0, f.sources.count)
        } else { status = "done" }
        busy = false; onDone?(firstWordAt, CACurrentMediaTime() - t0)
      } catch {
        busy = false; status = "Ask service not reachable on 127.0.0.1:\(port)"; onDone?(nil, nil)
      }
    }
  }
}

final class KeyPanel: NSPanel { override var canBecomeKey: Bool { true } }

struct IslandView: View {
  @ObservedObject var m: Model
  @FocusState var focused: Bool
  let c1 = Color(red: 0.97, green: 0.97, blue: 0.97), c2 = Color(red: 0.82, green: 0.84, blue: 0.88), c3 = Color(red: 0.54, green: 0.56, blue: 0.60)
  var body: some View {
    VStack(spacing: 8) {
      HStack(spacing: 10) {
        Circle().fill(m.busy ? Color(red: 0.15, green: 0.65, blue: 0.27) : c3).frame(width: 6, height: 6)
        Text(m.askedBanner.isEmpty ? "Wingman" : m.askedBanner).foregroundColor(m.askedBanner.isEmpty ? c1 : Color(red: 0.15, green: 0.65, blue: 0.27)).font(.system(size: 12.5, weight: .medium))
        TextField("", text: $m.question, prompt: Text("Ask… e.g. what did we decide about X?").foregroundColor(c3))
          .textFieldStyle(.plain).foregroundColor(c1).font(.system(size: 13)).focused($focused)
          .onSubmit { m.askedBanner = ""; m.ask() }
        Text("⌥Space · esc").foregroundColor(c3).font(.system(size: 10, design: .monospaced))
      }
      .padding(.horizontal, 14).frame(width: 740, height: 38)
      .background(Color.black).clipShape(RoundedRectangle(cornerRadius: 19))
      HStack(alignment: .top, spacing: 12) {
        VStack(alignment: .leading, spacing: 6) {
          Text("SOURCES").foregroundColor(c3).font(.system(size: 10, weight: .semibold)).kerning(1.4)
          ScrollView { VStack(alignment: .leading, spacing: 6) {
            ForEach(m.sources) { s in
              Button(action: { if let u = s.url, let url = URL(string: u) { NSWorkspace.shared.open(url) } }) {
                VStack(alignment: .leading, spacing: 2) {
                  Text("S\(s.n) · \(s.source.uppercased()) · \(s.date)").foregroundColor(c3).font(.system(size: 9.5, weight: .semibold))
                  Text(s.title).foregroundColor(c1).font(.system(size: 11.5)).lineLimit(2).multilineTextAlignment(.leading)
                }.padding(8).frame(maxWidth: .infinity, alignment: .leading)
                 .background(Color(white: 0.10)).clipShape(RoundedRectangle(cornerRadius: 7))
              }.buttonStyle(.plain)
            }
          } }
        }.frame(width: 230)
        VStack(alignment: .leading, spacing: 8) {
          HStack(spacing: 4) {
            ForEach([("brief", "Brief"), ("say", "Say it"), ("deep", "Deep")], id: \.0) { d in
              Button(action: { m.depth = d.0; m.ask() }) {
                Text(d.1).font(.system(size: 11, weight: .medium)).foregroundColor(m.depth == d.0 ? c1 : c3)
                  .padding(.horizontal, 10).padding(.vertical, 4)
                  .background(m.depth == d.0 ? Color(white: 0.17) : Color.clear).clipShape(RoundedRectangle(cornerRadius: 5))
              }.buttonStyle(.plain)
            }
            Spacer()
            Button(action: { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(m.answer, forType: .string); m.status = "copied" }) {
              Text("Copy").font(.system(size: 11, weight: .medium)).foregroundColor(c2)
                .padding(.horizontal, 10).padding(.vertical, 4).overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.white.opacity(0.08)))
            }.buttonStyle(.plain).disabled(m.answer.isEmpty)
          }.padding(3).background(Color(white: 0.07)).clipShape(RoundedRectangle(cornerRadius: 7))
          ScrollView {
            Text((try? AttributedString(markdown: m.answer, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(m.answer))
              .foregroundColor(c1).font(.system(size: 13.5)).lineSpacing(3).textSelection(.enabled)
              .frame(maxWidth: .infinity, alignment: .topLeading)
          }
          Text(m.status).foregroundColor(c3).font(.system(size: 10.5, design: .monospaced))
        }
        .padding(12).frame(width: 470, height: 300)       // fixed size: streaming never moves layout
        .background(Color(white: 0.10)).clipShape(RoundedRectangle(cornerRadius: 9))
      }
      .padding(12).frame(width: 740, height: 324)
      .background(Color(red: 0.06, green: 0.063, blue: 0.067)).clipShape(RoundedRectangle(cornerRadius: 14))
    }
    .frame(width: 760, height: 380)
    .onAppear { focused = true }
  }
}

@MainActor final class App: NSObject, NSApplicationDelegate {
  let m = Model(); var panel: KeyPanel!; var hk: EventHotKeyRef?
  var statusItem: NSStatusItem!
  var hotkeyLabel = "none"
  let healthItem = NSMenuItem(title: "Ask service: checking…", action: nil, keyEquivalent: "")
  let listener = Listener()
  let listenItem = NSMenuItem(title: "Start listening", action: nil, keyEquivalent: "")
  let listenStatus = NSMenuItem(title: "Listen: idle", action: nil, keyEquivalent: "")
  var lastTrigger = Date.distantPast
  let userName: String = (ListenConfig.load().user_name ?? "").lowercased()
  // Push trigger 1: someone in the meeting asks the user by name -> open the panel with the question and a "Say it" answer.
  func onMeetingLine(_ speaker: String, _ text: String) {
    guard speaker == "others", !userName.isEmpty else { return }
    let t = text.lowercased()
    guard t.contains(userName), t.contains("?") || t.hasPrefix(userName) else { return }
    guard Date().timeIntervalSince(lastTrigger) > 20 else { return }
    lastTrigger = Date()
    m.question = text; m.depth = "say"; m.live = true; m.askedBanner = "You were asked"
    show(); m.ask()
  }
  @objc func toggleListen() {
    if listener.running { listener.stop(); listenItem.title = "Start listening"; m.live = false }
    else { listenItem.title = "Stop listening"; m.live = true; Task { await listener.start() } }
  }

  func setupStatusItem() {
    statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    if let b = statusItem.button {
      let img = Bundle.main.image(forResource: "MenuBarIcon") ?? NSImage(systemSymbolName: "airplane", accessibilityDescription: "Wingman")
      img?.size = NSSize(width: 18, height: 18); img?.isTemplate = true; b.image = img; b.toolTip = "Wingman (\(hotkeyLabel))"
    }
    let menu = NSMenu()
    let open = NSMenuItem(title: "Open Wingman  (\(hotkeyLabel))", action: #selector(menuOpen), keyEquivalent: ""); open.target = self
    menu.addItem(open)
    let scr = NSMenuItem(title: "Show on", action: nil, keyEquivalent: ""); scr.submenu = screenMenu; rebuildScreenMenu(); menu.addItem(scr)
    NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { _ in MainActor.assumeIsolated { self.rebuildScreenMenu() } }
    listenItem.action = #selector(toggleListen); listenItem.target = self
    listener.onStatus = { [weak self] s in DispatchQueue.main.async { self?.listenStatus.title = "Listen: " + s } }
    listener.onLine = { [weak self] sp, tx in DispatchQueue.main.async { self?.onMeetingLine(sp, tx) } }
    menu.addItem(.separator()); menu.addItem(listenItem); menu.addItem(listenStatus)
    menu.addItem(.separator()); menu.addItem(healthItem)
    let quit = NSMenuItem(title: "Quit Wingman", action: #selector(menuQuit), keyEquivalent: "q"); quit.target = self
    menu.addItem(.separator()); menu.addItem(quit)
    statusItem.menu = menu
    Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in MainActor.assumeIsolated { self.refreshHealth() } }
    refreshHealth()
  }
  @objc func menuOpen() { show() }
  @objc func menuQuit() { NSApp.terminate(nil) }
  func refreshHealth() {
    let url = URL(string: "http://127.0.0.1:\(m.port)/health")!
    URLSession.shared.dataTask(with: url) { data, _, _ in
      var title = "Ask service: not reachable"
      if let d = data, let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any], let n = j["items"] as? Int {
        let errs = (j["errors"] as? [String: Any])?.count ?? 0
        title = "Ask service: \(n) items" + (errs > 0 ? " · \(errs) source error(s)" : " · ok")
      }
      DispatchQueue.main.async { self.healthItem.title = title }
    }.resume()
  }
  func applicationDidFinishLaunching(_ n: Notification) {
    let p = KeyPanel(contentRect: NSRect(x: 0, y: 0, width: 760, height: 380), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = false; p.level = .statusBar
    p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
    p.sharingType = ProcessInfo.processInfo.environment["WINGMAN_ALLOW_CAPTURE"] == "1" ? .readOnly : .none; p.hidesOnDeactivate = false
    p.contentView = NSHostingView(rootView: IslandView(m: m))
    panel = p
    NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
      if e.keyCode == UInt16(kVK_Escape) { self?.hide(); return nil }
      return e }
    registerHotKey()
    setupStatusItem()
    let args = CommandLine.arguments
    if args.contains("--listen") { listenItem.title = "Stop listening"; m.live = true; Task { await listener.start() } }
    if let i = args.firstIndex(of: "--selftest-ask"), i + 1 < args.count {
      show(); m.question = args[i + 1]
      if let j = args.firstIndex(of: "--depth"), j + 1 < args.count { m.depth = args[j + 1] }
      m.ask { first, total in
        let r: [String: Any] = ["first_word_s": first ?? -1, "total_s": total ?? -1, "answer_chars": self.m.answer.count, "sources": self.m.sources.count,
                                "sharing_state_none": self.panel.sharingType == .none, "frame": NSStringFromRect(self.panel.frame), "wid": self.panel.windowNumber, "status": self.m.status]
        print("SELFTEST " + String(data: try! JSONSerialization.data(withJSONObject: r, options: [.sortedKeys]), encoding: .utf8)!); fflush(stdout)
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { NSApp.terminate(nil) }
      }
    }
  }
  // Screen choice: "mouse" (default) = the screen under the cursor, or a pinned screen by name.
  var screenChoice: String { get { UserDefaults.standard.string(forKey: "screen") ?? "mouse" } set { UserDefaults.standard.set(newValue, forKey: "screen") } }
  func targetScreen() -> NSScreen {
    if screenChoice != "mouse", let s = NSScreen.screens.first(where: { $0.localizedName == screenChoice }) { return s }
    let p = NSEvent.mouseLocation
    return NSScreen.screens.first(where: { NSMouseInRect(p, $0.frame, false) }) ?? NSScreen.main ?? NSScreen.screens[0]
  }
  func place() {
    let f = targetScreen().visibleFrame
    panel.setFrameOrigin(NSPoint(x: f.midX - panel.frame.width / 2, y: f.maxY - panel.frame.height - 10))
  }
  let screenMenu = NSMenu()
  func rebuildScreenMenu() {
    screenMenu.removeAllItems()
    let opts = [("mouse", "Follow mouse")] + NSScreen.screens.map { ($0.localizedName, $0.localizedName) }
    for (key, title) in opts {
      let it = NSMenuItem(title: title, action: #selector(pickScreen(_:)), keyEquivalent: ""); it.target = self
      it.representedObject = key; it.state = (key == screenChoice) ? .on : .off; screenMenu.addItem(it)
    }
  }
  @objc func pickScreen(_ s: NSMenuItem) { screenChoice = (s.representedObject as? String) ?? "mouse"; rebuildScreenMenu(); if panel.isVisible { place() } }
  @objc func nextScreen() {
    let ss = NSScreen.screens; guard ss.count > 1 else { return }
    let cur = ss.firstIndex(where: { NSMouseInRect(NSPoint(x: panel.frame.midX, y: panel.frame.midY), $0.frame, false) }) ?? 0
    let f = ss[(cur + 1) % ss.count].visibleFrame
    panel.setFrameOrigin(NSPoint(x: f.midX - panel.frame.width / 2, y: f.maxY - panel.frame.height - 10))
  }
  func show() {
    place(); panel.alphaValue = 0; panel.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
    NSAnimationContext.runAnimationGroup { $0.duration = 0.12; panel.animator().alphaValue = 1 }
  }
  func hide() {
    NSAnimationContext.runAnimationGroup({ $0.duration = 0.12; panel.animator().alphaValue = 0 }, completionHandler: { MainActor.assumeIsolated { self.panel.orderOut(nil) } })
  }
  // One key: open where the mouse is; if open on another screen, move it there; otherwise close.
  func toggle() {
    let open = panel.isVisible && panel.alphaValue > 0.5
    if !open { show(); return }
    let mouseScreen = targetScreen()
    let panelScreen = NSScreen.screens.first(where: { NSMouseInRect(NSPoint(x: panel.frame.midX, y: panel.frame.midY), $0.frame, false) })
    if screenChoice == "mouse" && panelScreen != mouseScreen { place(); panel.makeKeyAndOrderFront(nil) } else { hide() }
  }
  func registerHotKey() {
    var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
    InstallEventHandler(GetApplicationEventTarget(), { _, _, ud in
      let me = Unmanaged<App>.fromOpaque(ud!).takeUnretainedValue(); DispatchQueue.main.async { me.toggle() }; return noErr
    }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), nil)
    // Wingman owns ⌥Space. If another app registered it first, fall back to ⌃⌥Space.
    let combos: [(UInt32, UInt32, String)] = [(UInt32(kVK_Space), UInt32(optionKey), "⌥Space"),
                                             (UInt32(kVK_Space), UInt32(controlKey | optionKey), "⌃⌥Space")]
    for (i, c) in combos.enumerated() {
      let id = EventHotKeyID(signature: OSType(0x57494E47), id: UInt32(i + 1))
      if RegisterEventHotKey(c.0, c.1, id, GetApplicationEventTarget(), 0, &hk) == noErr { hotkeyLabel = c.2; break }
    }
    FileHandle.standardError.write("hotkey: \(hotkeyLabel)\n".data(using: .utf8)!)
  }
}

MainActor.assumeIsolated {
  let app = NSApplication.shared; let d = App(); app.delegate = d; app.setActivationPolicy(.accessory)
  withExtendedLifetime(d) { app.run() }
}
