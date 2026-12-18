import SwiftUI
import WidgetKit
import AppIntents

// Wingman desktop widget: a calm "today board".
//   Left today: upcoming real meetings (1-person blocks are left out) with brief status; click one (large) to see its brief preview in place.
//   Done: today's meetings with a recap or notes, with your open actions (tick to finish, "copy" puts the draft on the clipboard).
//   Earlier: open actions from the last 7 days. Widgets cannot scroll, so overflow ends in "+N more" which opens the Today board in the panel.
// Data: GET /board from the local services (work 8787, personal 8788); the extension is sandboxed with network.client.

struct LeftM: Codable, Hashable { let id: String?; let title: String; let start: String; let end: String?; let attendees: Int?; let status: String?
  let purpose: String?; let stake: String?; let raise: String?; let raise_why: String?; let question: String?; let answer: String?; let built_at: String?
  var port: String? }
struct Act: Codable, Hashable { let id: String; let text: String; let due: String?; let meeting: String?; let date: String?; var port: String? }
struct DoneM: Codable, Hashable { let id: String?; let title: String; let start: String; let recap: String?; let notes_url: String?; var actions: [Act]; var port: String? }
struct Board: Codable { var left: [LeftM]; var done: [DoneM]; var actions: [Act]; let error: String? }

func iso(_ s: String?) -> Date? {
  guard let s else { return nil }; let f = ISO8601DateFormatter(); if let d = f.date(from: s) { return d }
  f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f.date(from: s)
}

enum Feed {
  static let ports = ProcessInfo.processInfo.environment["WINGMAN_PORT"].map { [$0] } ?? ["8787", "8788"]
  static func board() async -> Board? {
    var all = Board(left: [], done: [], actions: [], error: nil); var reached = false
    for p in ports {
      guard let u = URL(string: "http://127.0.0.1:\(p)/board") else { continue }
      var req = URLRequest(url: u); req.timeoutInterval = 8
      guard let (d, r) = try? await URLSession.shared.data(for: req), (r as? HTTPURLResponse)?.statusCode == 200,
            var b = try? JSONDecoder().decode(Board.self, from: d) else { continue }
      reached = true
      for i in b.left.indices { b.left[i].port = p }; for i in b.actions.indices { b.actions[i].port = p }
      for i in b.done.indices { b.done[i].port = p; for j in b.done[i].actions.indices { b.done[i].actions[j].port = p } }
      all.left += b.left; all.done += b.done; all.actions += b.actions
    }
    guard reached else { return nil }
    all.left.sort { (iso($0.start) ?? .distantFuture) < (iso($1.start) ?? .distantFuture) }
    all.done.sort { (iso($0.start) ?? .distantPast) > (iso($1.start) ?? .distantPast) }       // most recent first
    return all
  }
  static func post(_ port: String, _ path: String, _ body: [String: Any]) async {
    guard let u = URL(string: "http://127.0.0.1:\(port)\(path)") else { return }
    var req = URLRequest(url: u); req.httpMethod = "POST"; req.timeoutInterval = 8
    req.setValue("application/json", forHTTPHeaderField: "Content-Type"); req.httpBody = try? JSONSerialization.data(withJSONObject: body)
    _ = try? await URLSession.shared.data(for: req)
  }
}

// ---------- selection (which upcoming meeting shows its preview); kept in the extension's defaults ----------
enum Sel {
  static let d = UserDefaults.standard
  static var id: String? {
    guard let id = d.string(forKey: "sel"), let at = d.object(forKey: "selAt") as? Date, Date().timeIntervalSince(at) < 15 * 60 else { return nil }
    return id
  }
  static func set(_ id: String?) { d.set(id, forKey: "sel"); d.set(Date(), forKey: "selAt") }
}

struct SelectMeeting: AppIntent {
  static var title: LocalizedStringResource = "Show brief preview"
  static var isDiscoverable = false
  @Parameter(title: "Event") var event: String
  init() {}; init(_ e: String) { event = e }
  func perform() async throws -> some IntentResult { Sel.set(event); return .result() }
}
struct BackToToday: AppIntent {
  static var title: LocalizedStringResource = "Back to today"
  static var isDiscoverable = false
  func perform() async throws -> some IntentResult { Sel.set(nil); return .result() }
}
struct ToggleAction: AppIntent {
  static var title: LocalizedStringResource = "Finish action"
  static var isDiscoverable = false
  @Parameter(title: "Action") var action: String
  @Parameter(title: "Port") var port: String
  init() {}; init(_ a: String, _ p: String) { action = a; port = p }
  func perform() async throws -> some IntentResult { await Feed.post(port, "/actions/done", ["id": action, "done": true]); return .result() }
}

// ---------- timeline ----------
struct E: TimelineEntry { let date: Date; let b: Board?; let sel: String? }
struct Provider: TimelineProvider {
  static let sample: Board = {
    let f = ISO8601DateFormatter(); let n = Date()
    func at(_ m: Double) -> String { f.string(from: n.addingTimeInterval(m * 60)) }
    return Board(left: [
      LeftM(id: "a", title: "Vendor trial sync", start: at(206), end: at(236), attendees: 8, status: "ready", purpose: "Agree whether the trial goes to 5 pilot reps.", stake: "You own the integration test.",
            raise: "Ask for the usage numbers first", raise_why: nil, question: "Who owns the integration test?", answer: "You do; first run Monday.", built_at: at(-90), port: "8787"),
      LeftM(id: "b", title: "Weekly workstream check-in", start: at(326), end: at(371), attendees: 11, status: "ready", purpose: nil, stake: nil, raise: nil, raise_why: nil, question: nil, answer: nil, built_at: nil, port: "8787")],
      done: [DoneM(id: "c", title: "Team standup", start: at(-60), recap: "r", notes_url: nil, actions: [Act(id: "r:0", text: "Send Maya the tagging plan", due: "Fri", meeting: "Team standup", date: nil, port: "8787")], port: "8787")],
      actions: [Act(id: "s:0", text: "Book the read-out slot", due: nil, meeting: "Pilot kickoff", date: nil, port: "8787")], error: nil)
  }()
  func placeholder(in c: Context) -> E { E(date: Date(), b: Self.sample, sel: nil) }
  func getSnapshot(in c: Context, completion: @escaping (E) -> Void) {
    if c.isPreview { completion(placeholder(in: c)); return }
    Task { completion(E(date: Date(), b: await Feed.board(), sel: Sel.id)) }
  }
  func getTimeline(in c: Context, completion: @escaping (Timeline<E>) -> Void) {
    Task {
      let b = await Feed.board(); let now = Date(); let s = Sel.id
      // one entry per minute so countdowns stay right; new data after 5 min; the preview closes itself after 15 min
      let entries = (0..<30).map { E(date: now.addingTimeInterval(Double($0) * 60), b: b, sel: $0 < 15 ? s : nil) }
      completion(Timeline(entries: entries, policy: .after(now.addingTimeInterval(300))))
    }
  }
}

// ---------- look (#0d0e10 surface, luminance hierarchy, one accent for "ready") ----------
let BG = Color(red: 0.051, green: 0.055, blue: 0.063)
let SURF = Color(red: 0.090, green: 0.094, blue: 0.102)
let T1 = Color(red: 0.969, green: 0.973, blue: 0.973), T2 = Color(red: 0.816, green: 0.839, blue: 0.878), T3 = Color(red: 0.541, green: 0.561, blue: 0.596), T4 = Color(red: 0.384, green: 0.400, blue: 0.427)
let READY = Color(red: 0.153, green: 0.651, blue: 0.267), WARN = Color(red: 0.85, green: 0.64, blue: 0.25)

func hhmm(_ d: Date?) -> String { guard let d else { return "" }; let f = DateFormatter(); f.dateFormat = "HH:mm"; return f.string(from: d) }
func until(_ d: Date?, _ now: Date) -> String {
  guard let d else { return "" }; let m = Int((d.timeIntervalSince(now) / 60).rounded(.up))
  if m <= 0 { return "now" }; if m < 60 { return "in \(m) min" }; let h = m / 60, r = m % 60; return r == 0 ? "in \(h) h" : "in \(h) h \(r) m"
}
func link(_ path: String, _ q: [String: String?]) -> URL {
  var c = URLComponents(); c.scheme = "wingman"; c.host = path
  c.queryItems = q.compactMap { k, v in v.map { URLQueryItem(name: k, value: $0) } }; return c.url ?? URL(string: "wingman://today")!
}

struct Label: View { let t: String; var c: Color = T4
  var body: some View { Text(t.uppercased()).font(.system(size: 9.5, weight: .semibold)).kerning(1.2).foregroundColor(c).lineLimit(1) } }

struct Dot: View { let status: String?
  var body: some View {
    Group {
      if status == "ready" { Circle().fill(READY) } else if status == "retrying" { Circle().fill(WARN) } else { Circle().stroke(T4, lineWidth: 1.1) }
    }.frame(width: 6, height: 6)
  }
}

struct BoardView: View {
  let e: E; @Environment(\.widgetFamily) var fam
  var b: Board? { e.b }
  var left: [LeftM] { (b?.left ?? []).filter { $0.status != "solo" } }
  var openCount: Int { (b?.done ?? []).reduce(0) { $0 + $1.actions.count } + (b?.actions.count ?? 0) }
  var body: some View {
    Group {
      if b == nil { offline }
      else if fam == .systemLarge, let s = e.sel, let m = left.first(where: { $0.id == s }) { preview(m) }
      else if fam == .systemSmall { small }
      else { today(budget: fam == .systemLarge ? 12 : 4) }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .environment(\.colorScheme, .dark)
  }

  var offline: some View {
    VStack(alignment: .leading, spacing: 4) {
      Label(t: "Wingman"); Spacer()
      Text("Wingman is not running").font(.system(size: 13.5, weight: .medium)).foregroundColor(T1)
      Text("Open Wingman from the menu bar").font(.system(size: 11.5)).foregroundColor(T3); Spacer()
    }
  }

  // ----- default: left today + done (+ open actions) -----
  func today(budget: Int) -> some View {
    let L = Array(left.prefix(fam == .systemLarge ? 4 : 2))
    var rows: [AnyView] = []; var hidden = 0
    var slots = budget - L.count - (L.isEmpty ? 1 : 0) - 2          // 2 = the "done" label + footer room
    let done = b?.done ?? []
    for d in done {
      if slots <= 0 { hidden += d.actions.count; continue }
      if fam == .systemLarge { rows.append(AnyView(doneRow(d))); slots -= 1 }
      for a in d.actions { if slots > 0 { rows.append(AnyView(actRow(a, indent: fam == .systemLarge))); slots -= 1 } else { hidden += 1 } }
    }
    let older = b?.actions ?? []
    if !older.isEmpty && slots > 1 && fam == .systemLarge { rows.append(AnyView(Label(t: "Earlier").padding(.top, 5).padding(.bottom, 1))); slots -= 1 }
    for a in older { if slots > 0 { rows.append(AnyView(actRow(a, indent: false, sub: a.meeting))); slots -= 1 } else { hidden += 1 } }
    return VStack(alignment: .leading, spacing: 0) {
      HStack { Label(t: L.isEmpty ? "Nothing left today" : "Left today · \(left.count)" + (fam == .systemMedium && openCount > 0 ? " · \(openCount) open actions" : ""))
               Spacer(); if fam == .systemLarge { Label(t: dayLabel) } }.padding(.bottom, 4)
      ForEach(Array(L.enumerated()), id: \.offset) { i, m in leftRow(m, first: i == 0) }
      if fam == .systemLarge && !rows.isEmpty {
        Rectangle().fill(Color.white.opacity(0.06)).frame(height: 1).padding(.vertical, 6)
        Label(t: openCount > 0 ? "Done · \(openCount) open action" + (openCount == 1 ? "" : "s") : "Done").padding(.bottom, 2)
      } else if !rows.isEmpty { Color.clear.frame(height: 2) }
      ForEach(Array(rows.enumerated()), id: \.offset) { _, r in r }
      if rows.isEmpty && fam == .systemLarge {
        Rectangle().fill(Color.white.opacity(0.06)).frame(height: 1).padding(.vertical, 6)
        Label(t: "Done").padding(.bottom, 3)
        Text("Your open actions show here after a meeting with a recap.").font(.system(size: 11.5)).foregroundColor(T4)
      }
      Spacer(minLength: 0)
      if fam == .systemLarge || hidden > 0 {
        HStack {
          if fam == .systemLarge { Text("⌥Space ask").font(.system(size: 10.5)).foregroundColor(T4) }
          Spacer()
          if hidden > 0 { Link(destination: link("today", [:])) { Text("+\(hidden) more").font(.system(size: 10.5, weight: .medium)).foregroundColor(T2) } }
        }
      }
    }
  }
  var dayLabel: String { let f = DateFormatter(); f.dateFormat = "EEE d MMM"; return f.string(from: e.date) }

  func leftRow(_ m: LeftM, first: Bool) -> some View {
    let content = HStack(spacing: 9) {
      Text(hhmm(iso(m.start))).font(.system(size: 12).monospacedDigit()).foregroundColor(T3).frame(width: 36, alignment: .leading)
      Text(m.title).font(.system(size: 12.5)).foregroundColor(T1).lineLimit(1)
      Spacer(minLength: 4)
      if first { Text(until(iso(m.start), e.date)).font(.system(size: 11)).foregroundColor(T3).lineLimit(1) }
      else if m.status == "building" || m.status == "retrying" { Text(m.status == "retrying" ? "retrying" : "building").font(.system(size: 11)).foregroundColor(T4) }
      Dot(status: m.status)
    }.padding(.vertical, 5).contentShape(Rectangle())
    return Group {
      if fam == .systemLarge, let id = m.id, m.status == "ready" { Button(intent: SelectMeeting(id)) { content }.buttonStyle(.plain) }
      else { Link(destination: link("brief", ["event": m.id, "port": m.port])) { content } }
    }
  }
  func doneRow(_ d: DoneM) -> some View {
    Link(destination: d.recap != nil ? link("recap", ["id": d.recap, "port": d.port]) : URL(string: d.notes_url ?? "wingman://today")!) {
      HStack(spacing: 9) {
        Text(hhmm(iso(d.start))).font(.system(size: 12).monospacedDigit()).foregroundColor(T4).frame(width: 36, alignment: .leading)
        Text(d.title).font(.system(size: 12.5)).foregroundColor(T3).lineLimit(1)
        Spacer(minLength: 4)
        Text(d.recap != nil ? "recap" : "notes").font(.system(size: 11)).foregroundColor(T4)
      }.padding(.vertical, 4)
    }
  }
  func actRow(_ a: Act, indent: Bool, sub: String? = nil) -> some View {
    HStack(spacing: 8) {
      Button(intent: ToggleAction(a.id, a.port ?? "8787")) {
        RoundedRectangle(cornerRadius: 3.5).stroke(T4, lineWidth: 1.1).frame(width: 11, height: 11).contentShape(Rectangle())
      }.buttonStyle(.plain)
      Text(a.text).font(.system(size: 12.5)).foregroundColor(T1).lineLimit(1)
      Spacer(minLength: 4)
      if let s = sub, fam == .systemLarge { Text(s).font(.system(size: 10.5)).foregroundColor(T4).lineLimit(1).frame(maxWidth: 90, alignment: .trailing) }
      else if let d = a.due, !d.isEmpty { Text(d).font(.system(size: 10.5)).foregroundColor(T4).lineLimit(1).frame(maxWidth: 70, alignment: .trailing) }
      Link(destination: link("copy", ["id": a.id, "port": a.port])) {
        Text("copy").font(.system(size: 10)).foregroundColor(T2).padding(.horizontal, 5).padding(.vertical, 1).background(SURF).clipShape(RoundedRectangle(cornerRadius: 5))
      }
    }.padding(.leading, indent ? 45 : 0).padding(.vertical, 4)
  }

  // ----- large: preview of one upcoming meeting -----
  func preview(_ m: LeftM) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack {
        Button(intent: BackToToday()) { Label(t: "‹ Today", c: T2) }.buttonStyle(.plain)
        Spacer(); Label(t: until(iso(m.start), e.date) + " · \(m.attendees ?? 0) people")
      }
      Text(m.title).font(.system(size: 16, weight: .medium)).foregroundColor(T1).lineLimit(1).padding(.top, 7)
      if let p = m.purpose { Text(p).font(.system(size: 12.5)).foregroundColor(T2).lineLimit(2).padding(.top, 3) }
      if let s = m.stake { block("Your stake", s, nil) }
      if let r = m.raise { block("Raise", r, m.stake == nil ? m.raise_why : nil) }
      if let q = m.question { block("Likely question", "“\(q)”", m.answer) }
      Spacer(minLength: 0)
      HStack {
        Link(destination: link("brief", ["event": m.id, "port": m.port])) { Text("Full brief ›").font(.system(size: 10.5, weight: .medium)).foregroundColor(T2) }
        Spacer()
        if let t = iso(m.built_at) { Text("built " + hhmm(t)).font(.system(size: 10.5)).foregroundColor(T4) }
      }
    }
  }
  func block(_ k: String, _ t: String, _ s: String?) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      Label(t: k)
      Text(t).font(.system(size: 12.5)).foregroundColor(T1).lineLimit(2).fixedSize(horizontal: false, vertical: true)
      if let s { Text(s).font(.system(size: 11.5)).foregroundColor(T3).lineLimit(1) }
    }.padding(.horizontal, 10).padding(.vertical, 8).frame(maxWidth: .infinity, alignment: .leading).background(SURF).clipShape(RoundedRectangle(cornerRadius: 11)).padding(.top, 8)
  }

  // ----- small: next meeting + countdown -----
  var small: some View {
    let n = left.first(where: { (iso($0.end) ?? .distantFuture) > e.date })
    return VStack(alignment: .leading, spacing: 0) {
      if let n {
        Label(t: "Next · " + hhmm(iso(n.start)))
        let mins = max(0, Int(((iso(n.start) ?? e.date).timeIntervalSince(e.date) / 60).rounded(.up)))
        Text(mins >= 60 ? "\(mins / 60):" + String(format: "%02d", mins % 60) : "\(mins)").font(.system(size: 32, weight: .medium).monospacedDigit()).foregroundColor(T1).padding(.top, 4)
        Text(mins >= 60 ? "hours" : mins == 0 ? "now" : "min").font(.system(size: 11.5)).foregroundColor(T3)
        Spacer(minLength: 4)
        Text(n.title).font(.system(size: 13.5, weight: .medium)).foregroundColor(T1).lineLimit(2)
        HStack(spacing: 5) { Dot(status: n.status); Text(openCount > 0 ? "\(openCount) open actions" : (n.status == "ready" ? "brief ready" : n.status ?? "")).font(.system(size: 11)).foregroundColor(T3) }.padding(.top, 2)
      } else {
        Label(t: "Today"); Spacer()
        Text("Day done").font(.system(size: 16, weight: .medium)).foregroundColor(T1)
        Text(openCount > 0 ? "\(openCount) open actions" : "No open actions").font(.system(size: 11.5)).foregroundColor(T3)
      }
    }.widgetURL(n.map { link("brief", ["event": $0.id, "port": $0.port]) } ?? link("today", [:]))
  }
}

struct WingmanDayWidget: Widget {
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: "WingmanDay", provider: Provider()) { e in
      BoardView(e: e).containerBackground(BG, for: .widget)
    }
    .configurationDisplayName("Wingman · Today")
    .description("Meetings left today with their briefs, and your open actions.")
    .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
  }
}

@main struct WingmanWidgets: WidgetBundle { var body: some Widget { WingmanDayWidget() } }
