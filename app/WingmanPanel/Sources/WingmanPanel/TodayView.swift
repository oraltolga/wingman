import SwiftUI
import AppKit

// Today board in the panel: everything the widget cannot fit (widgets cannot scroll).
// Left today → click opens the brief · Done → click opens the recap · open actions: tick off, copy draft.
struct BLeft: Decodable, Hashable { let id: String?; let title: String; let start: String; let status: String?; let purpose: String?; var port: String? }
struct BAct: Decodable, Hashable { let id: String; let text: String; let due: String?; let meeting: String?; let date: String?; var port: String? }
struct BDone: Decodable, Hashable { let id: String?; let title: String; let start: String; let recap: String?; let notes_url: String?; var actions: [BAct]; var port: String? }
struct BBoard: Decodable { var left: [BLeft]; var done: [BDone]; var actions: [BAct] }

func parseISO(_ s: String) -> Date? {
  let f = ISO8601DateFormatter(); if let d = f.date(from: s) { return d }
  f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f.date(from: s)
}

@MainActor final class TodayModel: ObservableObject {
  static let shared = TodayModel()
  @Published var left: [BLeft] = []; @Published var done: [BDone] = []; @Published var older: [BAct] = []; @Published var loading = false
  @Published var finished: Set<String> = []
  var ports: [String] = ["8787"]
  var openBrief: (String, String) -> Void = { _, _ in }; var openRecap: (String, String) -> Void = { _, _ in }; var copyDraft: (String, String) -> Void = { _, _ in }
  func load() {
    loading = true
    Task {
      var L: [BLeft] = [], D: [BDone] = [], A: [BAct] = []
      for p in ports {
        guard let u = URL(string: "http://127.0.0.1:\(p)/board"), let (d, _) = try? await URLSession.shared.data(from: u), var b = try? JSONDecoder().decode(BBoard.self, from: d) else { continue }
        for i in b.left.indices { b.left[i].port = p }; for i in b.actions.indices { b.actions[i].port = p }
        for i in b.done.indices { b.done[i].port = p; for j in b.done[i].actions.indices { b.done[i].actions[j].port = p } }
        L += b.left.filter { $0.status != "solo" }; D += b.done; A += b.actions
      }
      left = L.sorted { (parseISO($0.start) ?? .distantFuture) < (parseISO($1.start) ?? .distantFuture) }
      done = D.sorted { (parseISO($0.start) ?? .distantPast) > (parseISO($1.start) ?? .distantPast) }; older = A; loading = false
    }
  }
  func finish(_ a: BAct) {
    finished.insert(a.id)
    var req = URLRequest(url: URL(string: "http://127.0.0.1:\(a.port ?? "8787")/actions/done")!); req.httpMethod = "POST"
    req.setValue("application/json", forHTTPHeaderField: "Content-Type"); req.httpBody = try? JSONSerialization.data(withJSONObject: ["id": a.id, "done": true])
    URLSession.shared.dataTask(with: req).resume()
  }
}

struct TodayView: View {
  @ObservedObject var t: TodayModel
  func hm(_ s: String) -> String { guard let d = parseISO(s) else { return "" }; let f = DateFormatter(); f.dateFormat = "HH:mm"; return f.string(from: d) }
  func head(_ s: String) -> some View { Text(s.uppercased()).font(.system(size: 10, weight: .semibold)).kerning(1.4).foregroundColor(C4).padding(.top, 16).padding(.bottom, 4) }
  func line() -> some View { Rectangle().fill(Color.white.opacity(0.05)).frame(height: 1) }
  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack { Text("Today").font(.system(size: 16, weight: .medium)).foregroundColor(C1); Spacer(); Hint(k: "esc", l: "close") }
      ScrollView {
        VStack(alignment: .leading, spacing: 0) {
          head(t.left.isEmpty ? "Nothing left today" : "Left today · \(t.left.count)")
          ForEach(t.left, id: \.self) { m in
            Button { t.openBrief(m.id ?? "", m.port ?? "8787") } label: {
              HStack(spacing: 12) {
                Text(hm(m.start)).font(.system(size: 12.5).monospacedDigit()).foregroundColor(C3).frame(width: 42, alignment: .leading)
                VStack(alignment: .leading, spacing: 2) {
                  Text(m.title).font(.system(size: 13.5)).foregroundColor(C1).lineLimit(1)
                  if let p = m.purpose { Text(p).font(.system(size: 12)).foregroundColor(C3).lineLimit(1) }
                }
                Spacer()
                Text(m.status == "ready" ? "brief ready" : m.status ?? "").font(.system(size: 11.5)).foregroundColor(m.status == "ready" ? LIVE : C4)
              }.padding(.vertical, 8).contentShape(Rectangle())
            }.buttonStyle(.plain).overlay(alignment: .top) { line() }
          }
          if !t.done.isEmpty { head("Done today") }
          ForEach(t.done, id: \.self) { d in
            Button { if let r = d.recap { t.openRecap(r, d.port ?? "8787") } else if let u = d.notes_url.flatMap(URL.init) { NSWorkspace.shared.open(u) } } label: {
              HStack(spacing: 12) {
                Text(hm(d.start)).font(.system(size: 12.5).monospacedDigit()).foregroundColor(C4).frame(width: 42, alignment: .leading)
                Text(d.title).font(.system(size: 13.5)).foregroundColor(C2).lineLimit(1); Spacer()
                Text(d.recap != nil ? "recap" : "notes").font(.system(size: 11.5)).foregroundColor(C4)
              }.padding(.vertical, 8).contentShape(Rectangle())
            }.buttonStyle(.plain).overlay(alignment: .top) { line() }
            ForEach(d.actions, id: \.self) { a in act(a, sub: nil).padding(.leading, 54) }
          }
          if !t.older.isEmpty { head("Open actions · last 7 days") }
          ForEach(t.older, id: \.self) { a in act(a, sub: a.meeting).overlay(alignment: .top) { line() } }
        }
      }.frame(maxHeight: 560)
    }
    .padding(.horizontal, 22).padding(.vertical, 18).frame(width: 640, alignment: .topLeading)
    .background(BG_SHEET).clipShape(RoundedRectangle(cornerRadius: 22))
    .onAppear { t.load() }
  }
  func act(_ a: BAct, sub: String?) -> some View {
    let isDone = t.finished.contains(a.id)
    return HStack(spacing: 10) {
      Button { withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { t.finish(a) } } label: {
        ZStack { RoundedRectangle(cornerRadius: 4).stroke(isDone ? LIVE : C4, lineWidth: 1.2).frame(width: 13, height: 13)
                 if isDone { Image(systemName: "checkmark").font(.system(size: 8, weight: .bold)).foregroundColor(LIVE) } }
      }.buttonStyle(.plain).focusable(false)
      Text(a.text).font(.system(size: 13)).foregroundColor(isDone ? C4 : C1).strikethrough(isDone, color: C4).lineLimit(2)
      Spacer()
      if let s = sub { Text(s).font(.system(size: 11)).foregroundColor(C4).lineLimit(1) }
      else if let d = a.due, !d.isEmpty { Text(d).font(.system(size: 11)).foregroundColor(C4) }
      Button("copy draft") { t.copyDraft(a.id, a.port ?? "8787") }.buttonStyle(.plain).focusable(false).font(.system(size: 11)).foregroundColor(C2)
        .padding(.horizontal, 7).padding(.vertical, 2).background(BG_PANE).clipShape(RoundedRectangle(cornerRadius: 6))
    }.padding(.vertical, 7)
  }
}
