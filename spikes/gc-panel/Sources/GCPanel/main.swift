import AppKit
import SwiftUI
import Carbon.HIToolbox

// G-C spike: floating panel hidden from screen share, global hotkey (Option+Space),
// fixed-size answer pane with streamed text, motion <= 150 ms.

@MainActor final class Model: ObservableObject {
  @Published var text = ""
  @Published var depth = "Say it"
  let full = "The rules ask for a revenue preference and quarterly reviews. That works for this year. Multi-year bets compete with quick wins every quarter, and they lose. So reserve a share of capacity for bets, and judge them on leading signals."
  private var timer: Timer?
  func stream() {
    text = ""; timer?.invalidate()
    var n = 0
    timer = Timer.scheduledTimer(withTimeInterval: 0.03, repeats: true) { [weak self] t in
      MainActor.assumeIsolated {
        guard let self else { t.invalidate(); return }
        n = min(n + 3, self.full.count)
        self.text = String(self.full.prefix(n))
        if n >= self.full.count { t.invalidate() }
      }
    }
  }
}

struct IslandView: View {
  @ObservedObject var m: Model
  let c1 = Color(red: 0.97, green: 0.97, blue: 0.97), c3 = Color(red: 0.54, green: 0.56, blue: 0.60)
  var body: some View {
    VStack(spacing: 8) {
      HStack(spacing: 10) {
        Circle().fill(Color(red: 0.15, green: 0.65, blue: 0.27)).frame(width: 6, height: 6)
        Text("Wingman").foregroundColor(c1).font(.system(size: 12.5, weight: .medium))
        Text("Listen").foregroundColor(c3).font(.system(size: 11))
        Spacer()
        Text("⌥Space").foregroundColor(c3).font(.system(size: 10, design: .monospaced))
      }
      .padding(.horizontal, 14).frame(width: 460, height: 34)
      .background(Color.black).clipShape(RoundedRectangle(cornerRadius: 17))
      HStack(alignment: .top, spacing: 12) {
        VStack(alignment: .leading, spacing: 6) {
          ForEach(["§2 \"Preference towards revenue\"", "G1 \"H1 vs H2 targets\"", "Gap: no goal for bets"], id: \.self) { s in
            Text(s).foregroundColor(c1).font(.system(size: 12)).padding(8)
              .frame(maxWidth: .infinity, alignment: .leading)
              .background(Color(white: 0.10)).clipShape(RoundedRectangle(cornerRadius: 7))
          }
          Spacer()
        }.frame(width: 220)
        VStack(alignment: .leading, spacing: 8) {
          Text(m.depth.uppercased()).foregroundColor(c3).font(.system(size: 10, weight: .semibold)).kerning(1.4)
          Text(m.text).foregroundColor(c1).font(.system(size: 14)).lineSpacing(3)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .padding(12).frame(width: 380, height: 200)   // FIXED size: streamed text never moves layout
        .background(Color(white: 0.10)).clipShape(RoundedRectangle(cornerRadius: 9))
        .accessibilityIdentifier("answerPane")
      }
      .padding(12).frame(width: 640, height: 224)
      .background(Color(red: 0.06, green: 0.063, blue: 0.067)).clipShape(RoundedRectangle(cornerRadius: 14))
    }
    .frame(width: 660, height: 270)
  }
}

@MainActor final class App: NSObject, NSApplicationDelegate {
  let m = Model()
  var panel: NSPanel!
  var hotKeyRef: EventHotKeyRef?
  var toggleTimes: [Double] = []

  func applicationDidFinishLaunching(_ n: Notification) {
    let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 660, height: 270),
                    styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = false
    p.level = .statusBar
    p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
    p.sharingType = .none                      // hidden from screen share / capture
    p.hidesOnDeactivate = false
    p.contentView = NSHostingView(rootView: IslandView(m: m))
    if let s = NSScreen.main { let f = s.visibleFrame; p.setFrameOrigin(NSPoint(x: f.midX - 330, y: f.maxY - 280)) }
    panel = p
    p.orderFrontRegardless(); m.stream()
    registerHotKey()
    if CommandLine.arguments.contains("--selftest") { DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { self.selfTest() } }
  }

  func registerHotKey() {
    var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
    InstallEventHandler(GetApplicationEventTarget(), { _, _, ud in
      let me = Unmanaged<App>.fromOpaque(ud!).takeUnretainedValue()
      DispatchQueue.main.async { me.toggle() }
      return noErr
    }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), nil)
    let id = EventHotKeyID(signature: OSType(0x57494E47), id: 1)   // 'WING'
    let st = RegisterEventHotKey(UInt32(kVK_Space), UInt32(optionKey), id, GetApplicationEventTarget(), 0, &hotKeyRef)
    print("hotkey_registered: \(st == noErr)")
  }

  func toggle(completion: (() -> Void)? = nil) {
    let showing = panel.isVisible && panel.alphaValue > 0.5
    let t0 = CACurrentMediaTime()
    if !showing { panel.alphaValue = 0; panel.orderFrontRegardless(); m.stream() }
    NSAnimationContext.runAnimationGroup({ ctx in
      ctx.duration = 0.12                         // motion <= 150 ms
      panel.animator().alphaValue = showing ? 0 : 1
    }, completionHandler: {
      MainActor.assumeIsolated {
        if showing { self.panel.orderOut(nil) }
        self.toggleTimes.append((CACurrentMediaTime() - t0) * 1000)
        completion?()
      }
    })
  }

  func selfTest() {
    var r: [String: Any] = [:]
    let wid = CGWindowID(panel.windowNumber)
    r["window_id"] = Int(wid)
    // 1. sharing state as reported by the window server (0 = none)
    if let info = CGWindowListCopyWindowInfo([.optionIncludingWindow], wid) as? [[String: Any]], let w = info.first {
      r["window_sharing_state"] = w[kCGWindowSharingState as String] ?? "missing"
      r["window_on_screen"] = w[kCGWindowIsOnscreen as String] ?? "missing"
    }
    // 2. screen capture of the panel's screen area via the system screenshot tool
    let f = panel.frame, sh = NSScreen.main!.frame.height
    let rect = "\(Int(f.minX)),\(Int(sh - f.maxY)),\(Int(f.width)),\(Int(f.height))"
    r["capture_rect"] = rect
    // 3. fixed pane: sample the answer-pane frame while text streams
    var frames = Set<String>()
    func pane(_ v: NSView) -> NSView? { if v.accessibilityIdentifier() == "answerPane" { return v }; for s in v.subviews { if let x = pane(s) { return x } }; return nil }
    m.stream()
    var samples = 0
    Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { t in
      MainActor.assumeIsolated {
        samples += 1
        frames.insert(NSStringFromRect(self.panel.contentView!.fittingSize == .zero ? .zero : NSRect(origin: .zero, size: self.panel.contentView!.fittingSize)))
        if samples >= 50 {
          t.invalidate()
          r["layout_sizes_seen_during_stream"] = frames.count
          r["stream_complete"] = self.m.text == self.m.full
          self.runToggles(20) { r["toggle_ms_max"] = self.toggleTimes.max() ?? -1
            r["toggle_ms_p50"] = self.toggleTimes.sorted()[self.toggleTimes.count/2]
            r["toggles"] = self.toggleTimes.count
            self.panel.alphaValue = 1; self.panel.orderFrontRegardless()
            let d = try! JSONSerialization.data(withJSONObject: r, options: [.sortedKeys])
            print("SELFTEST " + String(data: d, encoding: .utf8)!)
            fflush(stdout)
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { NSApp.terminate(nil) }   // window stays up 3 s for external capture
          }
        }
      }
    }
  }

  func runToggles(_ n: Int, done: @escaping () -> Void) {
    if n == 0 { done(); return }
    toggle { self.runToggles(n - 1, done: done) }
  }
}

MainActor.assumeIsolated {
  let app = NSApplication.shared
  let delegate = App()
  app.delegate = delegate
  app.setActivationPolicy(.accessory)
  withExtendedLifetime(delegate) { app.run() }
}
