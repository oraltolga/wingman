import SwiftUI
import WidgetKit

// Wingman desktop widget: the day at a glance (next meeting, its purpose, today's briefs).
// Data: the local Ask service (wingmand) on 127.0.0.1:8787 — GET /today, falling back to GET /brief.
// The extension is sandboxed with network.client, which is enough for loopback HTTP; no App Group needed.

struct Meeting: Decodable, Hashable {
  let id: String?; let title: String; let start: String; let end: String?
  let attendees: Int?; let brief_ready: Bool?; let purpose: String?; let brief_at: String?
  var startDate: Date? { Self.iso(start) }
  var briefAtDate: Date? { brief_at.flatMap(Self.iso) }
  static func iso(_ s: String) -> Date? {
    let f = ISO8601DateFormatter(); if let d = f.date(from: s) { return d }
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f.date(from: s)
  }
}
struct Today: Decodable { let meetings: [Meeting]; let error: String? }
struct BriefLite: Decodable { let event_id: String?; let title: String?; let start: String?; let purpose: String?; let attendees: Int?; let error: String? }

enum Feed {
  static let base = "http://127.0.0.1:" + (ProcessInfo.processInfo.environment["WINGMAN_PORT"] ?? "8787")
  static let ports = ["8787", "8788"]   // work + personal profile services (whichever run)
  static func get<T: Decodable>(_ path: String, _ t: T.Type, port: String? = nil) async -> T? {
    guard let u = URL(string: (port.map { "http://127.0.0.1:" + $0 } ?? base) + path) else { return nil }
    var req = URLRequest(url: u); req.timeoutInterval = 8
    guard let (d, r) = try? await URLSession.shared.data(for: req), (r as? HTTPURLResponse)?.statusCode == 200 else { return nil }
    return try? JSONDecoder().decode(T.self, from: d)
  }
  /// nil = service not reachable
  static func load() async -> [Meeting]? {
    var all: [Meeting] = []; var reached = false
    for p in ports { if let t = await get("/today", Today.self, port: p) { reached = true; all += t.meetings } }
    if reached { return all.sorted { ($0.startDate ?? .distantFuture) < ($1.startDate ?? .distantFuture) } }
    guard let b = await get("/brief", BriefLite.self) else { return nil }
    guard b.error == nil, let st = b.start, let title = b.title else { return [] }
    return [Meeting(id: b.event_id, title: title, start: st, end: nil, attendees: b.attendees, brief_ready: true, purpose: b.purpose, brief_at: nil)]
  }
}

struct DayEntry: TimelineEntry { let date: Date; let meetings: [Meeting]?; var next: Meeting? {
  meetings?.first { ($0.startDate ?? .distantPast) > date.addingTimeInterval(-5 * 60) } } }

struct Provider: TimelineProvider {
  // gallery preview: the day from the design (docs/design/before-meeting.html), seen at 10:21
  static let previewNow: Date = Calendar.current.date(bySettingHour: 10, minute: 21, second: 0, of: Date()) ?? Date()
  static let sample: [Meeting] = {
    let f = ISO8601DateFormatter()
    func m(_ t: String, _ h: Int, _ min: Int, _ ready: Bool, _ p: String? = nil) -> Meeting {
      let s = Calendar.current.date(bySettingHour: h, minute: min, second: 0, of: previewNow) ?? previewNow
      return Meeting(id: t, title: t, start: f.string(from: s), end: nil, attendees: 4, brief_ready: ready, purpose: p, brief_at: f.string(from: s.addingTimeInterval(-600))) }
    return [m("Pilot planning review", 10, 30, true, "Agree the pilot scope and the read-out date."), m("Design review", 11, 30, true),
            m("Weekly 1:1", 14, 0, true), m("Partner sync", 16, 0, false)]
  }()
  func placeholder(in c: Context) -> DayEntry { DayEntry(date: Self.previewNow, meetings: Self.sample) }
  func getSnapshot(in c: Context, completion: @escaping (DayEntry) -> Void) {
    if c.isPreview { completion(placeholder(in: c)); return }
    Task { completion(DayEntry(date: Date(), meetings: await Feed.load())) }
  }
  func getTimeline(in c: Context, completion: @escaping (Timeline<DayEntry>) -> Void) {
    Task {
      let ms = await Feed.load(); let now = Date()
      // one entry per minute so "in N min" stays right; ask WidgetKit for fresh data after 10 min (5 if the service is down)
      let entries = (0..<60).map { DayEntry(date: now.addingTimeInterval(Double($0) * 60), meetings: ms) }
      completion(Timeline(entries: entries, policy: .after(now.addingTimeInterval(ms == nil ? 300 : 600))))
    }
  }
}

// ---------- view ----------
let BG = Color(red: 0.078, green: 0.082, blue: 0.086)          // #141516
let T1 = Color(white: 0.93), T2 = Color(white: 0.72), T3 = Color(white: 0.52), T4 = Color(white: 0.38)
let READY = Color(red: 0.45, green: 0.78, blue: 0.56)

func hhmm(_ d: Date?) -> String {
  guard let d else { return "" }; let f = DateFormatter(); f.dateFormat = "HH:mm"
  let cal = Calendar.current
  if cal.isDateInToday(d) { return f.string(from: d) }
  if cal.isDateInTomorrow(d) { return "Tmrw " + f.string(from: d) }
  f.dateFormat = "EEE HH:mm"; return f.string(from: d)
}
func until(_ d: Date?, from now: Date) -> String {
  guard let d else { return "" }; let m = Int((d.timeIntervalSince(now) / 60).rounded(.up))
  if m <= 0 { return "now" }; if m < 60 { return "in \(m) min" }
  let h = m / 60, r = m % 60; return r == 0 ? "in \(h) h" : "in \(h) h \(r) min"
}

struct DayView: View {
  let e: DayEntry; @Environment(\.widgetFamily) var family
  var rows: Int { family == .systemLarge ? 7 : family == .systemMedium ? 3 : 0 }
  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      if e.meetings == nil {
        label("Wingman"); Spacer()
        Text("Ask service not running").font(.system(size: 14, weight: .medium)).foregroundColor(T1)
        Text("Start wingmand on 127.0.0.1:8787").font(.system(size: 11.5)).foregroundColor(T3).padding(.top, 3)
        Spacer()
      } else if let n = e.next {
        label("Next · " + until(n.startDate, from: e.date))
        Text(n.title).font(.system(size: 15, weight: .medium)).foregroundColor(T1).lineLimit(family == .systemSmall ? 2 : 1).padding(.bottom, 4)
        Text(n.purpose ?? (n.brief_ready == true ? "Brief ready" : "Brief " + statusText(n))).font(.system(size: 12)).foregroundColor(T3)
          .lineLimit(family == .systemSmall ? 3 : 1)
        if rows > 0 {
          if family == .systemLarge { Color.clear.frame(height: 14) } else { Spacer(minLength: 8) }
          let rest = (e.meetings ?? []).filter { $0 != n && ($0.startDate ?? .distantPast) > e.date }.prefix(rows)
          if rest.isEmpty { Text("Nothing else today").font(.system(size: 12)).foregroundColor(T4) }
          ForEach(Array(rest.enumerated()), id: \.offset) { i, m in
            HStack(spacing: 8) {
              Text(hhmm(m.startDate)).font(.system(size: 12).monospacedDigit()).foregroundColor(T3)
              Text(m.title).font(.system(size: 12.5)).foregroundColor(T2).lineLimit(1)
              Spacer(minLength: 6)
              Text(statusText(m)).font(.system(size: 11.5)).foregroundColor(m.brief_ready == true ? READY : T4)
            }.padding(.vertical, 5).overlay(alignment: .top) { if i > 0 { Rectangle().fill(Color.white.opacity(0.05)).frame(height: 1) } }
          }
          if family == .systemLarge { Spacer(minLength: 0) }
        } else { Spacer(minLength: 0) }
      } else {
        label("Wingman"); Spacer()
        Text("No meetings in the next 24 h").font(.system(size: 14, weight: .medium)).foregroundColor(T1)
        Spacer()
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .environment(\.colorScheme, .dark)
  }
  func label(_ t: String) -> some View {
    Text(t.uppercased()).font(.system(size: 10, weight: .semibold)).kerning(1.2).foregroundColor(T4).lineLimit(1).padding(.bottom, 7)
  }
  func statusText(_ m: Meeting) -> String {
    if m.brief_ready == true { return "brief ready" }
    if let a = m.briefAtDate { return "at " + hhmm(a) }
    return "no brief"
  }
}

struct WingmanDayWidget: Widget {
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: "WingmanDay", provider: Provider()) { e in
      DayView(e: e).containerBackground(BG, for: .widget).widgetURL(URL(string: "wingman://open"))
    }
    .configurationDisplayName("Wingman · Today")
    .description("Next meeting, its purpose, and which briefs are ready.")
    .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
  }
}

@main struct WingmanWidgets: WidgetBundle { var body: some Widget { WingmanDayWidget() } }
