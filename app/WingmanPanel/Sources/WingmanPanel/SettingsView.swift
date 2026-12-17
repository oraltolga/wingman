import SwiftUI
import AppKit

@MainActor final class SettingsModel: ObservableObject {
  @Published var evening = "Off"; @Published var hours = 24; @Published var lead = 10; @Published var batch = "08:00"; @Published var minPeople = 2
  @Published var glossary: [(String, String)] = []
  @Published var listenMode = UserDefaults.standard.string(forKey: "listenMode") ?? "ask"
  @Published var showPill = UserDefaults.standard.object(forKey: "showBriefPill") as? Bool ?? true
  @Published var saved = ""
  var port = ProcessInfo.processInfo.environment["WINGMAN_PORT"] ?? "8787"
  func load() {
    URLSession.shared.dataTask(with: URL(string: "http://127.0.0.1:\(port)/settings")!) { d, _, _ in
      guard let d, let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return }
      DispatchQueue.main.async {
        self.hours = j["upcoming_hours"] as? Int ?? 24; let ev = (j["brief_evening_batch"] as? String) ?? ""; self.evening = ev.isEmpty ? "Off" : ev; self.lead = j["brief_lead_min"] as? Int ?? 10; self.batch = (j["brief_morning_batch"] as? String) ?? "Off"; self.minPeople = j["brief_min_people"] as? Int ?? 2
        self.glossary = ((j["glossary"] as? [String: String]) ?? [:]).sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
      }
    }.resume()
  }
  func save() {
    UserDefaults.standard.set(listenMode, forKey: "listenMode"); UserDefaults.standard.set(showPill, forKey: "showBriefPill")
    var g: [String: String] = [:]; for (k, v) in glossary where !k.trimmingCharacters(in: .whitespaces).isEmpty { g[k] = v }
    let body: [String: Any] = ["brief_evening_batch": evening == "Off" ? "" : evening, "upcoming_hours": hours, "brief_lead_min": lead, "brief_morning_batch": batch == "Off" ? "" : batch, "brief_min_people": minPeople, "glossary": g]
    var req = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/settings")!); req.httpMethod = "POST"
    req.setValue("application/json", forHTTPHeaderField: "Content-Type"); req.httpBody = try? JSONSerialization.data(withJSONObject: body)
    URLSession.shared.dataTask(with: req) { _, r, _ in DispatchQueue.main.async { self.saved = (r as? HTTPURLResponse)?.statusCode == 200 ? "saved" : "service not reachable" } }.resume()
  }
}

struct Seg: View {
  let options: [(String, String)]; @Binding var value: String
  var body: some View {
    HStack(spacing: 2) {
      ForEach(options, id: \.0) { o in
        Button(action: { value = o.0 }) {
          Text(o.1).font(.system(size: 12, weight: .medium)).foregroundColor(value == o.0 ? C1 : C3).padding(.horizontal, 10).padding(.vertical, 4)
            .background(value == o.0 ? Color(white: 0.17) : .clear).clipShape(RoundedRectangle(cornerRadius: 7))
        }.buttonStyle(.plain).focusable(false)
      }
    }.padding(3).background(Color(white: 0.05)).clipShape(RoundedRectangle(cornerRadius: 9))
  }
}

struct SettingsView: View {
  @ObservedObject var s: SettingsModel
  @ObservedObject var conn: ConnectionsModel
  var profiles: [(String, String)] = []
  @State var tab = "connections"
  func row<C: View>(_ t: String, _ sub: String = "", @ViewBuilder _ c: () -> C) -> some View {
    HStack { VStack(alignment: .leading, spacing: 2) { Text(t).font(.system(size: 13)).foregroundColor(C2); if !sub.isEmpty { Text(sub).font(.system(size: 11)).foregroundColor(C4) } }; Spacer(); c() }
      .padding(.vertical, 9).overlay(alignment: .top) { Rectangle().fill(Color.white.opacity(0.05)).frame(height: 1) }
  }
  func header(_ t: String) -> some View { Text(t.uppercased()).font(.system(size: 10, weight: .semibold)).kerning(1.4).foregroundColor(C4).padding(.top, 14).padding(.bottom, 4) }
  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack { Text("Settings").font(.system(size: 16, weight: .medium)).foregroundColor(C1); Spacer(); Text(s.saved).font(.system(size: 11)).foregroundColor(LIVE); Hint(k: "esc", l: "close") }
      Seg(options: [("connections", "Connections"), ("general", "General"), ("glossary", "Glossary")], value: $tab).padding(.top, 10)
      if tab == "connections" { ScrollView { ConnectionsView(c: conn, profiles: profiles) }.frame(maxHeight: 470) }
      if tab == "general" {
      header("Before meetings")
      row("Morning batch", "Build briefs for all of today's meetings") { Seg(options: [("Off", "Off"), ("07:30", "07:30"), ("08:00", "08:00"), ("09:00", "09:00")], value: $s.batch) }
      row("Upcoming meetings", "Widget and day view") {
        Seg(options: [("12", "12 h"), ("24", "24 h"), ("48", "48 h")], value: Binding(get: { String(s.hours) }, set: { s.hours = Int($0) ?? 24 })) }
      row("Evening batch", "Build tomorrow's briefs the evening before") { Seg(options: [("Off", "Off"), ("18:00", "18:00"), ("20:00", "20:00"), ("22:00", "22:00")], value: $s.evening) }
      row("Refresh before each meeting") {
        Seg(options: [("5", "5"), ("10", "10"), ("15", "15"), ("30", "30 min")], value: Binding(get: { String(s.lead) }, set: { s.lead = Int($0) ?? 10 })) }
      row("Brief only for meetings with at least") {
        Seg(options: [("1", "1"), ("2", "2"), ("3", "3 people")], value: Binding(get: { String(s.minPeople) }, set: { s.minPeople = Int($0) ?? 2 })) }
      row("Show the pill when a brief is ready") { Toggle("", isOn: $s.showPill).toggleStyle(.switch).labelsHidden().controlSize(.small).tint(LIVE) }
      header("When a meeting starts")
      row("Listening", "Ask = a pill you confirm with ⌥Space") { Seg(options: [("ask", "Ask me"), ("always", "Always"), ("never", "Never")], value: $s.listenMode) }
      }
      if tab == "glossary" {
      header("Glossary · your shorthand")
      ScrollView {
        VStack(spacing: 6) {
          ForEach(s.glossary.indices, id: \.self) { i in
            HStack(spacing: 8) {
              TextField("term", text: Binding(get: { s.glossary[i].0 }, set: { s.glossary[i].0 = $0 })).textFieldStyle(.plain).frame(width: 110)
              TextField("what it means", text: Binding(get: { s.glossary[i].1 }, set: { s.glossary[i].1 = $0 })).textFieldStyle(.plain)
              Button(action: { s.glossary.remove(at: i) }) { Image(systemName: "minus.circle").foregroundColor(C3) }.buttonStyle(.plain).focusable(false)
            }.font(.system(size: 12.5)).foregroundColor(C1).padding(.horizontal, 10).padding(.vertical, 6).background(Color(white: 0.09)).clipShape(RoundedRectangle(cornerRadius: 8))
          }
        }
      }.frame(maxHeight: 190)
      HStack {
        Button(action: { s.glossary.append(("", "")) }) { Label("Add term", systemImage: "plus").font(.system(size: 12)).foregroundColor(C2) }.buttonStyle(.plain).focusable(false)
        Spacer()
        Button(action: { s.save() }) { Text("Save").font(.system(size: 12.5, weight: .medium)).foregroundColor(C1).padding(.horizontal, 14).padding(.vertical, 5)
          .background(Color(white: 0.17)).clipShape(RoundedRectangle(cornerRadius: 8)) }.buttonStyle(.plain).focusable(false).keyboardShortcut("s", modifiers: .command)
      }.padding(.top, 10)
      }
      if tab == "general" { HStack { Spacer(); Button(action: { s.save() }) { Text("Save").font(.system(size: 12.5, weight: .medium)).foregroundColor(C1).padding(.horizontal, 14).padding(.vertical, 5)
          .background(Color(white: 0.17)).clipShape(RoundedRectangle(cornerRadius: 8)) }.buttonStyle(.plain).focusable(false) }.padding(.top, 10) }
    }
    .padding(18).frame(width: 640, alignment: .leading)
    .background(RoundedRectangle(cornerRadius: 18).fill(Color(red: 0.06, green: 0.063, blue: 0.067)))
    .overlay(RoundedRectangle(cornerRadius: 18).stroke(Color.white.opacity(0.08)))
    .onAppear { s.load() }
  }
}
