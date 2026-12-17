import SwiftUI
import AppKit

struct UpMeeting: Decodable, Hashable, Identifiable { let id: String?; let title: String; let start: String; let day: String?; let attendees: Int?; var port: String?
  var key: String { (id ?? "") + (port ?? "") }; var startDate: Date? { ISO8601DateFormatter().date(from: start) } }
struct UpList: Decodable { let meetings: [UpMeeting] }
struct CtxItem: Decodable, Hashable { let file: String; let note: String; let understood: String; let key_points: [String]?; let use_for: String?; let confirmed: Bool }
struct CtxResp: Decodable { let items: [CtxItem]?; let error: String? }

@MainActor final class ContextModel: ObservableObject {
  @Published var files: [URL] = []; @Published var meetings: [UpMeeting] = []; @Published var pick: UpMeeting?
  @Published var note = ""; @Published var busy = false; @Published var result: CtxItem?; @Published var index = -1
  @Published var edited = ""; @Published var editing = false; @Published var error = ""; @Published var done = false
  func load(ports: [String], prefer eventId: String?) {
    meetings = []; pick = nil
    for p in ports {
      URLSession.shared.dataTask(with: URL(string: "http://127.0.0.1:\(p)/today?hours=168")!) { d, _, _ in
        guard let d, let l = try? JSONDecoder().decode(UpList.self, from: d) else { return }
        DispatchQueue.main.async {
          self.meetings += l.meetings.map { var m = $0; m.port = p; return m }
          self.meetings.sort { ($0.startDate ?? .distantFuture) < ($1.startDate ?? .distantFuture) }
          let upcoming = self.meetings.filter { ($0.startDate ?? .distantPast) > Date().addingTimeInterval(-3600) }
          self.pick = self.meetings.first(where: { $0.id == eventId }) ?? upcoming.first(where: { ($0.attendees ?? 0) >= 2 }) ?? upcoming.first
        }
      }.resume()
    }
  }
  func post(_ path: String, _ body: [String: Any], port: String, done: @escaping (CtxResp?) -> Void) {
    var req = URLRequest(url: URL(string: "http://127.0.0.1:\(port)\(path)")!); req.httpMethod = "POST"; req.timeoutInterval = 180
    req.setValue("application/json", forHTTPHeaderField: "Content-Type"); req.httpBody = try? JSONSerialization.data(withJSONObject: body)
    URLSession.shared.dataTask(with: req) { d, _, _ in let r = d.flatMap { try? JSONDecoder().decode(CtxResp.self, from: $0) }; DispatchQueue.main.async { done(r) } }.resume()
  }
  func add() {
    guard let m = pick, let ev = m.id, let port = m.port, let f = files.first else { return }
    busy = true; error = ""
    post("/context", ["event_id": ev, "path": f.path, "note": note, "title": m.title], port: port) { r in
      self.busy = false
      if let it = r?.items?.last { self.result = it; self.index = (r?.items?.count ?? 1) - 1; self.edited = it.understood } else { self.error = r?.error ?? "could not read the file" }
    }
  }
  func confirm() {
    guard let m = pick, let ev = m.id, let port = m.port, index >= 0 else { return }
    post("/context/confirm", ["event_id": ev, "index": index, "understood": edited], port: port) { _ in withAnimation(.spring(response: 0.38, dampingFraction: 0.82)) { self.done = true } }
  }
  func remove() {
    guard let m = pick, let ev = m.id, let port = m.port, index >= 0 else { return }
    post("/context/remove", ["event_id": ev, "index": index], port: port) { _ in self.result = nil; self.files = [] }
  }
}

func whenText(_ m: UpMeeting) -> String {
  guard let d = m.startDate else { return "" }; let f = DateFormatter()
  f.dateFormat = Calendar.current.isDateInToday(d) ? "HH:mm" : (Calendar.current.isDateInTomorrow(d) ? "'Tmrw' HH:mm" : "EEE d MMM · HH:mm"); return f.string(from: d)
}

struct ContextView: View {
  @ObservedObject var c: ContextModel; var close: () -> Void
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack { Text(c.done ? "Context added" : "Add context").font(.system(size: 16, weight: .medium)).foregroundColor(C1); Spacer(); Hint(k: "esc", l: "close") }
      HStack(spacing: 8) {
        Image(systemName: "doc.text").foregroundColor(C2)
        Text(c.files.map { $0.lastPathComponent }.joined(separator: ", ")).font(.system(size: 13)).foregroundColor(C1).lineLimit(1)
        Spacer()
        if let m = c.pick { Text(c.meetings.first(where: { $0.key == m.key })?.port == "8788" ? "PERSONAL" : "WORK").font(.system(size: 9.5, weight: .semibold)).kerning(1.2).foregroundColor(C3)
          .padding(.horizontal, 6).padding(.vertical, 2).overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.white.opacity(0.10))) }
      }.padding(10).background(Color(white: 0.09)).clipShape(RoundedRectangle(cornerRadius: 9))
      if c.result == nil {
        Text("MEETING").font(.system(size: 10, weight: .semibold)).kerning(1.4).foregroundColor(C4)
        Menu {
          ForEach(c.meetings, id: \.key) { m in Button("\(whenText(m))   \(m.title)") { c.pick = m } }
        } label: { Text(c.pick.map { "\(whenText($0))   \($0.title)" } ?? "No upcoming meetings").foregroundColor(C1).lineLimit(1) }
        .menuStyle(.borderlessButton).font(.system(size: 13)).padding(10).background(Color(white: 0.09)).clipShape(RoundedRectangle(cornerRadius: 9))
        Text("A SHORT NOTE · HOW SHOULD WINGMAN USE IT?").font(.system(size: 10, weight: .semibold)).kerning(1.4).foregroundColor(C4)
        TextField("", text: $c.note, prompt: Text("e.g. my CV, use it for experience questions").foregroundColor(C3), axis: .vertical)
          .textFieldStyle(.plain).font(.system(size: 13)).foregroundColor(C1).lineLimit(2...4).padding(10).background(Color(white: 0.09)).clipShape(RoundedRectangle(cornerRadius: 9))
          .onSubmit { c.add() }
        HStack {
          if c.busy { ProgressView().controlSize(.small).scaleEffect(0.7); Text("Reading the file…").font(.system(size: 12)).foregroundColor(C3) }
          if !c.error.isEmpty { Text(c.error).font(.system(size: 12)).foregroundColor(C3) }
          Spacer()
          Button(action: { c.add() }) { HStack(spacing: 6) { Text("Add"); Kbd(k: "↩") }.font(.system(size: 12.5, weight: .medium)).foregroundColor(C1)
            .padding(.horizontal, 12).padding(.vertical, 5).background(Color(white: 0.17)).clipShape(RoundedRectangle(cornerRadius: 8)) }
            .buttonStyle(.plain).focusable(false).disabled(c.busy || c.pick == nil)
        }
      } else if let r = c.result {
        Text("I UNDERSTOOD").font(.system(size: 10, weight: .semibold)).kerning(1.4).foregroundColor(C4)
        if c.editing {
          TextEditor(text: $c.edited).font(.system(size: 13.5)).foregroundColor(C1).scrollContentBackground(.hidden).frame(height: 80)
            .padding(8).background(Color(white: 0.09)).clipShape(RoundedRectangle(cornerRadius: 9))
        } else {
          Text(c.edited).font(.system(size: 14)).foregroundColor(C1).lineSpacing(2.5).padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(white: 0.125)).clipShape(RoundedRectangle(cornerRadius: 11))
        }
        if let kp = r.key_points, !kp.isEmpty {
          Text("KEY POINTS").font(.system(size: 10, weight: .semibold)).kerning(1.4).foregroundColor(C4)
          VStack(alignment: .leading, spacing: 5) { ForEach(kp.prefix(5), id: \.self) { Text("• " + $0).font(.system(size: 12.5)).foregroundColor(C2).lineLimit(2) } }
        }
        if let u = r.use_for, !u.isEmpty { (Text("Used for: ").foregroundColor(C3) + Text(u).foregroundColor(C2)).font(.system(size: 12.5)).lineLimit(2) }
        HStack {
          if c.done { Image(systemName: "checkmark.circle.fill").foregroundColor(LIVE); Text("Confirmed · on top of every other source for this meeting").font(.system(size: 12)).foregroundColor(C3) }
          Spacer()
          if !c.done {
            Button(action: { c.remove() }) { Text("Remove").font(.system(size: 12)).foregroundColor(C3) }.buttonStyle(.plain).focusable(false)
            Button(action: { c.editing.toggle() }) { Text(c.editing ? "Done editing" : "Edit").font(.system(size: 12.5)).foregroundColor(C2).padding(.horizontal, 10).padding(.vertical, 5)
              .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.white.opacity(0.10))) }.buttonStyle(.plain).focusable(false)
            Button(action: { c.editing = false; c.confirm() }) { HStack(spacing: 6) { Image(systemName: "checkmark"); Text("Correct"); Kbd(k: "⌘↩") }.font(.system(size: 12.5, weight: .medium)).foregroundColor(C1)
              .padding(.horizontal, 12).padding(.vertical, 5).background(Color(white: 0.17)).clipShape(RoundedRectangle(cornerRadius: 8)) }
              .buttonStyle(.plain).focusable(false).keyboardShortcut(.return, modifiers: .command)
          } else { Button("Close", action: close).buttonStyle(.plain).focusable(false).font(.system(size: 12.5)).foregroundColor(C2) }
        }
      }
    }
    .padding(18).frame(width: 640, alignment: .leading)
    .background(RoundedRectangle(cornerRadius: 18).fill(Color(red: 0.06, green: 0.063, blue: 0.067)))
    .overlay(RoundedRectangle(cornerRadius: 18).stroke(Color.white.opacity(0.08)))
  }
}
