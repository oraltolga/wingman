import SwiftUI
import AppKit

// ---------- the wing (three feathers from the logo, 100x100 box) ----------
struct Feather: Shape {
  let pts: [CGFloat]   // M x y, then (c1x c1y c2x c2y x y) * 4
  func path(in r: CGRect) -> Path {
    let s = min(r.width, r.height) / 100; var p = Path()
    func pt(_ i: Int) -> CGPoint { CGPoint(x: r.minX + pts[i] * s, y: r.minY + pts[i + 1] * s) }
    p.move(to: pt(0)); var i = 2
    while i + 5 < pts.count { p.addCurve(to: pt(i + 4), control1: pt(i), control2: pt(i + 2)); i += 6 }
    p.closeSubpath(); return p
  }
}
let FEATHERS: [[CGFloat]] = [
  [18,84, 20,60,28,44,50,35, 65,28,80,21,91,10, 90,30,78,45,57,51, 42,55,29,63,18,84],
  [27,83, 31,69,39,59,55,55, 65,52,75,50,85,43, 81,57,69,63,55,65, 44,66,35,71,27,83],
  [32,85, 37,77,45,73,57,72, 64,71,71,71,77,67, 73,77,65,81,55,81, 47,81,39,82,32,85]]

struct WingView: View {
  var spread: Double; var bank: Double; var color: Color
  var body: some View {
    ZStack {
      ForEach(0..<3, id: \.self) { i in
        Feather(pts: FEATHERS[i]).fill(color)
          .rotationEffect(.degrees(-Double(i + 1) * spread * 7 + bank * (i == 0 ? 1.3 : 1)), anchor: UnitPoint(x: 0.18, y: 0.84))
          .offset(y: -spread * 2.2 * (i == 0 ? 1.4 : i == 1 ? 1.0 : 0.6) * 0.3)
      }
    }
  }
}

// ---------- live state ----------
enum Phase: Equatable { case idle, pre, listening, ghost, asked, folded, landed }
@MainActor final class Live: ObservableObject {
  @Published var phase: Phase = .idle
  @Published var level: Double = 0
  @Published var bank: Double = 0
  @Published var ghost = ""
  @Published var folded = ""
  @Published var startedAt: Date?
  @Published var cmdHeld = false
  @Published var nextQ = ""; @Published var nextReady = false
  var nextAnswer = ""; var nextSources: [Source] = []
  @Published var log: [(String, String)] = []
  @Published var brief: Brief?; @Published var showBrief = false
  let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
  func spring(_ r: Double = 0.38, _ d: Double = 0.82) -> Animation { reduceMotion ? .easeOut(duration: 0.18) : .spring(response: r, dampingFraction: d) }
  func doBank(_ deg: Double) {
    guard !reduceMotion else { return }
    withAnimation(.spring(response: 0.22, dampingFraction: 0.5)) { bank = deg }
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { withAnimation(.spring(response: 0.45, dampingFraction: 0.6)) { self.bank = 0 } }
  }
}

// ---------- small pieces ----------
let C1 = Color(red: 0.97, green: 0.97, blue: 0.97), C2 = Color(red: 0.82, green: 0.84, blue: 0.88), C3 = Color(red: 0.54, green: 0.56, blue: 0.60), C4 = Color(red: 0.38, green: 0.40, blue: 0.43)
let LIVE = Color(red: 0.15, green: 0.65, blue: 0.27)
struct Kbd: View { let k: String; var body: some View {
  Text(k).font(.system(size: 10.5, design: .monospaced)).foregroundColor(C2).padding(.horizontal, 5).padding(.vertical, 1)
    .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.white.opacity(0.10))) } }
struct Hint: View { let k: String; let l: String; var body: some View { HStack(spacing: 5) { Kbd(k: k); Text(l).font(.system(size: 11.5)).foregroundColor(C3) } } }
struct IconBtn: View {
  let symbol: String; let key: String; var on = false; let cmd: Bool; let action: () -> Void
  @State var hover = false
  var body: some View {
    Button(action: action) {
      Image(systemName: on ? symbol + ".fill" : symbol).font(.system(size: 13, weight: .regular)).foregroundColor(on ? LIVE : C2)
        .frame(width: 30, height: 30).background(hover ? Color(white: 0.15) : .clear).clipShape(RoundedRectangle(cornerRadius: 8))
    }.buttonStyle(.plain).focusable(false).onHover { hover = $0 }
    .overlay(alignment: .bottom) { if cmd { Kbd(k: key).background(Color.black).offset(y: 22).transition(.opacity) } }
  }
}

// ---------- the island ----------
struct IslandView: View {
  @ObservedObject var m: Model; @ObservedObject var live: Live
  var onNext: () -> Void = {}; var onFeedback: (Bool) -> Void = { _ in }
  var onSay: (BriefQ) -> Void = { _ in }; var onCopyText: (String) -> Void = { _ in }
  @FocusState var focused: Bool
  @State var vote: Int = 0
  var sheetOpen: Bool { live.phase == .asked || (live.phase == .idle && !m.question.isEmpty) || m.manual }
  var title: String {
    switch live.phase {
    case .idle: return "Wingman"
    case .pre: return "Next · " + (live.brief?.title ?? "meeting")
    case .listening, .ghost: return "Listening"
    case .asked: return m.asked ? "You were asked" : "Wingman"
    case .folded: return live.folded
    case .landed: return "Landed"
    }
  }
  var body: some View {
    VStack(spacing: 8) {
      pill
      if live.showBrief, let b = live.brief { BriefView(b: b, onSay: onSay, onCopy: onCopyText).transition(live.reduceMotion ? .opacity : .asymmetric(
          insertion: .scale(scale: 0.97, anchor: .top).combined(with: .opacity).combined(with: .offset(y: -6)), removal: .opacity)) }
      else if sheetOpen { sheet.transition(live.reduceMotion ? .opacity : .asymmetric(
          insertion: .scale(scale: 0.96, anchor: .top).combined(with: .opacity).combined(with: .offset(y: -6)),
          removal: .scale(scale: 0.98, anchor: .top).combined(with: .opacity))) }
      if live.phase == .landed { summary.transition(.move(edge: .bottom).combined(with: .opacity)) }
      Spacer(minLength: 0)
    }
    .frame(width: 880, height: 700, alignment: .top)
    .animation(live.spring(0.42, 0.8), value: live.showBrief)
    .animation(live.spring(0.42, 0.8), value: sheetOpen)
    .animation(live.spring(), value: live.phase)
  }

  var pill: some View {
    HStack(spacing: 12) {
      WingView(spread: live.phase == .idle || live.phase == .landed ? 0 : 0.15 + live.level * 0.85, bank: live.bank, color: C1)
        .frame(width: 26, height: 26).animation(live.reduceMotion ? nil : .interpolatingSpring(stiffness: 170, damping: 14), value: live.level)
      Text(title).font(.system(size: 13.5, weight: .medium)).foregroundColor(m.asked && live.phase == .asked ? LIVE : C1).lineLimit(1).truncationMode(.tail).frame(maxWidth: 360, alignment: .leading).fixedSize(horizontal: title.count < 44, vertical: false)
      if live.phase == .pre, let d = live.brief?.startDate {
        TimelineView(.periodic(from: .now, by: 20)) { ctx in
          let mins = Int(d.timeIntervalSince(ctx.date) / 60)
          Text(mins > 0 ? "in \(mins) min" : "now").font(.system(size: 12.5)).foregroundColor(C3) }
        Text("● brief ready").font(.system(size: 12.5)).foregroundColor(LIVE)
      }
      if live.phase != .idle && live.phase != .landed && live.phase != .pre {
        Circle().fill(LIVE).frame(width: 7, height: 7)
        if let s = live.startedAt {
          TimelineView(.periodic(from: .now, by: 1)) { ctx in
            let t = Int(ctx.date.timeIntervalSince(s)); Text(String(format: "%02d:%02d", t / 60, t % 60))
              .font(.system(size: 12, design: .monospaced)).monospacedDigit().foregroundColor(C3).frame(width: 42, alignment: .leading)
          }
        }
      }
      if live.phase == .ghost {
        (Text("Question: ").foregroundColor(C2) + Text("“\(live.ghost)”").foregroundColor(C1).fontWeight(.medium))
          .font(.system(size: 13)).lineLimit(1).truncationMode(.tail).frame(maxWidth: 460, alignment: .leading)
          .transition(.asymmetric(insertion: .offset(x: -10).combined(with: .opacity), removal: .opacity))
      }
      if live.phase == .idle && sheetOpen {
        TextField("", text: $m.question, prompt: Text("Ask… e.g. what did we decide about X?").foregroundColor(C3))
          .textFieldStyle(.plain).foregroundColor(C1).font(.system(size: 13)).focused($focused).frame(width: 420)
          .onSubmit { m.asked = false; m.ask() }
      }
      hints.fixedSize()
    }
    .padding(.horizontal, 14).frame(height: 44).fixedSize()
    .background(Capsule().fill(Color.black)).overlay(Capsule().stroke(Color.white.opacity(0.08)))
    .onAppear { focused = true }
  }

  @ViewBuilder var hints: some View {
    switch live.phase {
    case .idle: if sheetOpen { Hint(k: "esc", l: "close") } else { Hint(k: "⌥Space", l: "open") }
    case .pre: if live.showBrief { HStack(spacing: 10) { Hint(k: "esc", l: "close"); Hint(k: "↩", l: "start listening") } } else { Hint(k: "⌥Space", l: "brief") }
    case .listening: Hint(k: "⌥Space", l: "ask")
    case .ghost: Hint(k: "⌥Space", l: "take it")
    case .asked: HStack(spacing: 10) { Hint(k: "esc", l: "close"); Hint(k: "⌘", l: "shortcuts") }
    case .folded: Hint(k: "⌥Space", l: "expand")
    case .landed: Hint(k: "⌥Space", l: "summary")
    }
  }

  var sheet: some View {
    HStack(alignment: .top, spacing: 12) {
      VStack(alignment: .leading, spacing: 7) {
        Text("SOURCES").font(.system(size: 10, weight: .semibold)).kerning(1.4).foregroundColor(C4)
        ForEach(Array(m.sources.prefix(6).enumerated()), id: \.element.id) { i, s in
          Button(action: { if let u = s.url, let url = URL(string: u) { NSWorkspace.shared.open(url) } }) {
            VStack(alignment: .leading, spacing: 2) {
              Text("\(s.source.uppercased()) · \(s.date)").font(.system(size: 9.5, weight: .semibold)).kerning(1.0).foregroundColor(C4)
              Text(s.title).font(.system(size: 12)).foregroundColor(C1).lineLimit(2).multilineTextAlignment(.leading)
            }.padding(.horizontal, 10).padding(.vertical, 8).frame(maxWidth: .infinity, alignment: .leading)
             .background(Color(white: 0.09)).clipShape(RoundedRectangle(cornerRadius: 9))
          }.buttonStyle(.plain).focusable(false)
          .transition(.offset(y: 8).combined(with: .opacity))
        }
        Spacer(minLength: 0)
      }.frame(width: 240, height: 330, alignment: .top).clipped()
      VStack(alignment: .leading, spacing: 0) {
        Text(m.question.isEmpty ? " " : "“\(m.question)”").font(.system(size: 12)).foregroundColor(C3).lineLimit(2).padding(.bottom, 8)
        ScrollView {
          Text((try? AttributedString(markdown: m.answer.isEmpty ? (m.busy ? "…" : "") : m.answer, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(m.answer))
            .font(.system(size: 15.5)).foregroundColor(C1).lineSpacing(3.5).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .topLeading)
        }
        if !live.nextQ.isEmpty {
          Group {
            HStack(spacing: 8) {
              Text("↳").foregroundColor(C4); Text(live.nextQ).foregroundColor(C2).lineLimit(1)
              if live.nextReady { Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundColor(LIVE) }
              else { ProgressView().controlSize(.mini).scaleEffect(0.6).frame(width: 12, height: 12) }
              Kbd(k: "⇥")
            }.font(.system(size: 12.5)).padding(.horizontal, 10).padding(.vertical, 6).background(Color(white: 0.12)).clipShape(RoundedRectangle(cornerRadius: 9))
          }.contentShape(Rectangle()).onTapGesture { if live.nextReady { onNext() } }
          .padding(.vertical, 10).transition(.offset(y: 4).combined(with: .opacity))
        }
        HStack(spacing: 6) {
          HStack(spacing: 2) {
            ForEach([("brief", "Brief", "⌘1"), ("say", "Say it", "⌘2"), ("deep", "Deep", "⌘3")], id: \.0) { d in
              Button(action: { m.depth = d.0; m.ask() }) {
                Text(d.1).font(.system(size: 12, weight: .medium)).foregroundColor(m.depth == d.0 ? C1 : C3)
                  .padding(.horizontal, 11).padding(.vertical, 5)
                  .background(m.depth == d.0 ? Color(white: 0.17) : .clear).clipShape(RoundedRectangle(cornerRadius: 7))
              }.buttonStyle(.plain).focusable(false)
              .overlay(alignment: .bottom) { if live.cmdHeld { Kbd(k: d.2).background(Color.black).offset(y: 22) } }
            }
          }.padding(3).background(Color(white: 0.05)).clipShape(RoundedRectangle(cornerRadius: 9))
          Spacer()
          IconBtn(symbol: "doc.on.doc", key: "⌘C", cmd: live.cmdHeld) { m.copy() }
          IconBtn(symbol: "hand.thumbsup", key: "⌘↑", on: vote == 1, cmd: live.cmdHeld) { vote = 1; onFeedback(true) }
          IconBtn(symbol: "hand.thumbsdown", key: "⌘↓", on: vote == -1, cmd: live.cmdHeld) { vote = -1; onFeedback(false) }
        }
        Text(m.status).font(.system(size: 10.5, design: .monospaced)).foregroundColor(C4).padding(.top, 8)
      }
      .padding(.horizontal, 16).padding(.vertical, 14).frame(width: 500, height: 330, alignment: .topLeading)
      .background(Color(white: 0.09)).clipShape(RoundedRectangle(cornerRadius: 11))
    }
    .padding(12).frame(width: 780, height: 354)
    .background(RoundedRectangle(cornerRadius: 18).fill(Color(red: 0.06, green: 0.063, blue: 0.067)))
    .overlay(RoundedRectangle(cornerRadius: 18).stroke(Color.white.opacity(0.08)))
    .onChange(of: m.question) { _ in vote = 0 }
  }

  var summary: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text(live.log.isEmpty ? "Meeting ended" : "Meeting ended · \(live.log.count) question\(live.log.count == 1 ? "" : "s") to you")
        .font(.system(size: 16, weight: .medium)).foregroundColor(C1).padding(.bottom, 10)
      ForEach(Array(live.log.suffix(5).enumerated()), id: \.offset) { _, e in
        HStack { Text("“\(e.0)”").foregroundColor(C2).lineLimit(1); Spacer(); Text(String(e.1.prefix(40))).foregroundColor(C3).lineLimit(1) }
          .font(.system(size: 13)).padding(.vertical, 9).overlay(alignment: .top) { Rectangle().fill(Color.white.opacity(0.05)).frame(height: 1) }
      }
    }
    .padding(18).frame(width: 640, alignment: .leading)
    .background(RoundedRectangle(cornerRadius: 18).fill(Color(red: 0.06, green: 0.063, blue: 0.067)))
    .overlay(RoundedRectangle(cornerRadius: 18).stroke(Color.white.opacity(0.08)))
  }
}
