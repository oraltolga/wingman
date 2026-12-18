import SwiftUI
import AppKit

struct Conn: Decodable, Identifiable, Hashable {
  let id: String; let status: String; let label: String; let fields: [[FieldVal]]; let help: String; let connected: Bool
  let error: String?; let last_ok: String?; let ms: Int?
  let category: String?; let requires: String?; let available: Bool?; let message: String?
  enum FieldVal: Decodable, Hashable { case s(String), b(Bool)
    init(from d: Decoder) throws { let c = try d.singleValueContainer(); if let b = try? c.decode(Bool.self) { self = .b(b) } else { self = .s(try c.decode(String.self)) } }
    var str: String { if case .s(let v) = self { return v }; return "" }; var bool: Bool { if case .b(let v) = self { return v }; return false } }
}
struct ConnList: Decodable { let profile: String; let connections: [Conn] }

@MainActor final class ConnectionsModel: ObservableObject {
  @Published var port = "8787"; @Published var list: [Conn] = []; @Published var open: String?; @Published var values: [String: String] = [:]
  @Published var busy: String?; @Published var loading = false; @Published var notice: [String: String] = [:]
  var poll: Timer?
  var groups: [(String, [Conn])] {
    var order: [String] = []; var by: [String: [Conn]] = [:]
    for x in list { let k = x.category ?? "Other"; if by[k] == nil { order.append(k) }; by[k, default: []].append(x) }
    return order.map { ($0, by[$0]!) }
  }
  var attention: [String] { list.filter { $0.connected && $0.status == "down" }.map { $0.label } }
  func load(refresh: Bool = false) {
    loading = true
    URLSession.shared.dataTask(with: URL(string: "http://127.0.0.1:\(port)/connections" + (refresh ? "?refresh=1" : ""))!) { d, _, _ in
      let l = d.flatMap { try? JSONDecoder().decode(ConnList.self, from: $0) }
      DispatchQueue.main.async {
        self.loading = false; if let l { withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) { self.list = l.connections } }
        // a pending sign-in (Microsoft device code): re-check every 3 s until it is done
        let pending = self.list.contains { $0.message != nil && !$0.connected }
        if pending && self.poll == nil { self.poll = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { _ in MainActor.assumeIsolated { self.load() } } }
        if !pending { self.poll?.invalidate(); self.poll = nil }
      }
    }.resume()
  }
  func post(_ path: String, _ body: [String: Any]) {
    busy = body["id"] as? String
    var req = URLRequest(url: URL(string: "http://127.0.0.1:\(port)\(path)")!); req.httpMethod = "POST"; req.timeoutInterval = 60
    req.setValue("application/json", forHTTPHeaderField: "Content-Type"); req.httpBody = try? JSONSerialization.data(withJSONObject: body)
    let id = body["id"] as? String ?? ""
    URLSession.shared.dataTask(with: req) { d, _, _ in
      let j = d.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
      DispatchQueue.main.async {
        self.busy = nil; self.notice[id] = (j?["message"] as? String) ?? (j?["status"] as? String == "down" ? j?["error"] as? String : nil)
        if self.notice[id] == nil { self.open = nil; self.values = [:] }
        self.load()
      }
    }.resume()
  }
}

func ago(_ iso: String?) -> String {
  guard let iso, let d = ISO8601DateFormatter().date(from: String(iso.prefix(19)) + "Z") ?? ISO8601DateFormatter().date(from: iso) else { return "" }
  let m = Int(-d.timeIntervalSinceNow / 60); return m < 1 ? "just now" : m < 60 ? "\(m) min ago" : "\(m / 60) h ago"
}

struct ConnectionsView: View {
  @ObservedObject var c: ConnectionsModel; let profiles: [(String, String)]   // (name, port)
  func dot(_ s: String, _ connected: Bool) -> some View {
    Group {
      if !connected { Circle().stroke(C4, lineWidth: 1.2) }
      else if s == "ok" { Circle().fill(LIVE) }
      else { Circle().fill(Color(red: 0.86, green: 0.36, blue: 0.32)) }
    }.frame(width: 8, height: 8)
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack {
        Text("CONNECTIONS").font(.system(size: 10, weight: .semibold)).kerning(1.4).foregroundColor(C4)
        Spacer()
        if profiles.count > 1 {
          Seg(options: profiles.map { ($0.1, $0.0.capitalized) }, value: Binding(get: { c.port }, set: { c.port = $0; c.load() }))
        }
        Button(action: { c.load(refresh: true) }) { Image(systemName: "arrow.clockwise").foregroundColor(C3).rotationEffect(.degrees(c.loading ? 180 : 0)) }
          .buttonStyle(.plain).focusable(false).help("Test all")
      }.padding(.top, 14).padding(.bottom, 6)
      ForEach(c.groups, id: \.0) { g in
      Text(g.0.uppercased()).font(.system(size: 9.5, weight: .semibold)).kerning(1.2).foregroundColor(C4).padding(.top, 12).padding(.bottom, 2)
      ForEach(g.1) { x in
        VStack(alignment: .leading, spacing: 8) {
          HStack(spacing: 10) {
            dot(x.status, x.connected)
            VStack(alignment: .leading, spacing: 2) {
              Text(x.label).font(.system(size: 13)).foregroundColor(C1)
              Text(!x.connected ? ((x.available ?? true) ? "Not connected" : "Connect your \(x.requires == "microsoft" ? "Microsoft 365" : "Google") account first") : x.status == "ok" ? "Connected · checked \(ago(x.last_ok))" : "Needs attention · \(x.error ?? "")")
                .font(.system(size: 11)).foregroundColor(x.connected && x.status != "ok" ? Color(red: 0.86, green: 0.5, blue: 0.45) : C4).lineLimit(1)
            }
            Spacer()
            if c.busy == x.id { ProgressView().controlSize(.small).scaleEffect(0.6) }
            if x.connected {
              Button("Test") { c.post("/connections/test", ["id": x.id]) }.buttonStyle(.plain).focusable(false).font(.system(size: 11.5)).foregroundColor(C3)
            }
            if x.fields.isEmpty {
              if x.connected { Button("Turn off") { c.post("/connections/disconnect", ["id": x.id]) }.buttonStyle(.plain).focusable(false).font(.system(size: 11.5)).foregroundColor(C3) }
              else if x.available ?? true {
                Button("Turn on") { c.post("/connections/connect", ["id": x.id, "values": [String: String]()]) }.buttonStyle(.plain).focusable(false)
                  .font(.system(size: 11.5, weight: .medium)).foregroundColor(C1).padding(.horizontal, 9).padding(.vertical, 3).background(BG_RAISED).clipShape(RoundedRectangle(cornerRadius: 7))
              }
            }
            if !x.fields.isEmpty {
              Button(x.connected ? "Edit" : "Connect") { withAnimation(.spring(response: 0.3, dampingFraction: 0.86)) { c.open = c.open == x.id ? nil : x.id; c.values = [:] } }
                .buttonStyle(.plain).focusable(false).font(.system(size: 11.5, weight: .medium)).foregroundColor(C1)
                .padding(.horizontal, 9).padding(.vertical, 3).background(BG_RAISED).clipShape(RoundedRectangle(cornerRadius: 7))
            }
          }
          if let n = c.notice[x.id] ?? x.message {
            HStack(spacing: 8) {
              Text(n).font(.system(size: 11.5)).foregroundColor(C2).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
              if let u = n.range(of: #"https://\S+"#, options: .regularExpression).map({ String(n[$0]) }), let url = URL(string: u) {
                Button("Open") { NSWorkspace.shared.open(url) }.buttonStyle(.plain).focusable(false).font(.system(size: 11.5, weight: .medium)).foregroundColor(C1)
              }
            }.padding(.leading, 18)
          }
          if c.open == x.id {
            VStack(alignment: .leading, spacing: 7) {
              Text(x.help).font(.system(size: 11.5)).foregroundColor(C3).fixedSize(horizontal: false, vertical: true)
              ForEach(x.fields, id: \.self) { f in
                let key = f[0].str, label = f[1].str, secret = f.count > 2 && f[2].bool
                Group {
                  if secret { SecureField("", text: Binding(get: { c.values[key] ?? "" }, set: { c.values[key] = $0 }), prompt: Text(label).foregroundColor(C4)) }
                  else { TextField("", text: Binding(get: { c.values[key] ?? "" }, set: { c.values[key] = $0 }), prompt: Text(label).foregroundColor(C4)) }
                }.textFieldStyle(.plain).font(.system(size: 12.5)).foregroundColor(C1).padding(8).background(BG_PANE).clipShape(RoundedRectangle(cornerRadius: 8))
              }
              HStack {
                Text("Secrets are stored in your macOS Keychain.").font(.system(size: 10.5)).foregroundColor(C4)
                Spacer()
                if x.connected { Button("Disconnect") { c.post("/connections/disconnect", ["id": x.id]) }.buttonStyle(.plain).focusable(false).font(.system(size: 11.5)).foregroundColor(C3) }
                Button("Save & test") { c.post("/connections/connect", ["id": x.id, "values": c.values]) }.buttonStyle(.plain).focusable(false)
                  .font(.system(size: 12, weight: .medium)).foregroundColor(C1).padding(.horizontal, 11).padding(.vertical, 4).background(BG_ACTIVE).clipShape(RoundedRectangle(cornerRadius: 8))
              }
            }.padding(10).background(BG_WELL).clipShape(RoundedRectangle(cornerRadius: 10)).transition(.opacity.combined(with: .offset(y: -4)))
          }
        }.padding(.vertical, 8).overlay(alignment: .top) { Rectangle().fill(Color.white.opacity(0.05)).frame(height: 1) }
      }
      }
    }
    .onAppear { c.load() }
  }
}
