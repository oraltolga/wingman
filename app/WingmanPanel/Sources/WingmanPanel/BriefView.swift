import SwiftUI
import AppKit

struct BriefPerson: Decodable, Hashable { let name: String; let cares_about: String }
struct BriefRaise: Decodable, Hashable { let point: String; let why: String; let comment: String; let anchor: String? }
struct BriefQ: Decodable, Hashable { let q: String; let say: String; let deep: String? }
struct BriefCtx: Decodable, Hashable { let file: String; let note: String; let understood: String; let confirmed: Bool }
struct Brief: Decodable {
  let context: [BriefCtx]?
  let event_id: String?; let title: String?; let start: String?; let attendees: Int?
  let purpose: String?; let your_stake: String?; let open_threads: [String]?; let people: [BriefPerson]?
  let raise: [BriefRaise]?; let likely_questions: [BriefQ]?; let docs: [String]?; let error: String?
  var startDate: Date? { start.flatMap { ISO8601DateFormatter().date(from: $0) } }
}

struct BriefView: View {
  let b: Brief; var onSay: (BriefQ) -> Void; var onCopy: (String) -> Void
  @State var appear = false
  func card<C: View>(_ bg: Double, delay: Double, @ViewBuilder _ c: () -> C) -> some View {
    VStack(alignment: .leading, spacing: 0) { c() }.padding(.horizontal, 14).padding(.vertical, 12)
      .frame(maxWidth: .infinity, alignment: .topLeading).background(Color(white: bg)).clipShape(RoundedRectangle(cornerRadius: 12))
      .opacity(appear ? 1 : 0).offset(y: appear ? 0 : 8)
      .animation(.spring(response: 0.34, dampingFraction: 0.86).delay(delay), value: appear)
  }
  func label(_ t: String, _ r: String = "") -> some View {
    HStack { Text(t.uppercased()).font(.system(size: 10, weight: .semibold)).kerning(1.4).foregroundColor(C4); Spacer(); Text(r.uppercased()).font(.system(size: 10, weight: .semibold)).kerning(1.2).foregroundColor(C4) }.padding(.bottom, 7)
  }
  func section(_ t: String) -> some View { Text(t.uppercased()).font(.system(size: 11, weight: .semibold)).kerning(1.6).foregroundColor(C3).padding(.top, 12).padding(.bottom, 6).padding(.leading, 4) }
  var timeText: String {
    guard let d = b.startDate else { return "" }
    let m = Int(d.timeIntervalSinceNow / 60); let f = DateFormatter(); f.dateFormat = "HH:mm"
    return f.string(from: d) + (m > 0 ? " · in \(m) min" : m > -90 ? " · started" : "")
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(alignment: .top) {
        VStack(alignment: .leading, spacing: 4) {
          Text(b.title ?? "Meeting").font(.system(size: 18, weight: .medium)).foregroundColor(C1).lineLimit(1)
          Text(b.purpose ?? "").font(.system(size: 14)).foregroundColor(C2).lineLimit(2)
        }
        Spacer()
        VStack(alignment: .trailing, spacing: 4) {
          Text(timeText).font(.system(size: 12)).foregroundColor(C3)
          Text("\(b.attendees ?? 0) people").font(.system(size: 12)).foregroundColor(C4)
        }
      }.padding(.horizontal, 6).padding(.bottom, 12)
      if let cx = b.context?.filter({ $0.confirmed }), !cx.isEmpty {
        card(0.15, delay: 0.0) {
          label("Your context", "on top of every source")
          ForEach(cx, id: \.self) { x in
            HStack(alignment: .top, spacing: 8) {
              Image(systemName: "checkmark.circle.fill").foregroundColor(LIVE).font(.system(size: 12))
              VStack(alignment: .leading, spacing: 2) { Text(x.file).font(.system(size: 12.5, weight: .medium)).foregroundColor(C1); Text(x.understood).font(.system(size: 12)).foregroundColor(C3).lineLimit(2) }
            }.padding(.vertical, 3)
          }
        }.padding(.bottom, 10)
      }
      card(0.125, delay: 0.04) { label("Your stake"); Text(b.your_stake ?? "").font(.system(size: 14.5)).foregroundColor(C1).lineSpacing(2) }
      section("Your moves")
      HStack(alignment: .top, spacing: 10) {
        card(0.105, delay: 0.12) {
          label("Raise", "copy")
          ForEach(Array((b.raise ?? []).prefix(3).enumerated()), id: \.offset) { i, r in
            HStack(alignment: .top) {
              VStack(alignment: .leading, spacing: 2) { Text(r.point).font(.system(size: 13, weight: .medium)).foregroundColor(C1).lineLimit(2); Text(r.why).font(.system(size: 11.5)).foregroundColor(C3).lineLimit(2) }
              Spacer(minLength: 8)
              Button("Copy") { onCopy(r.comment) }.buttonStyle(.plain).focusable(false).font(.system(size: 11.5)).foregroundColor(C2)
                .padding(.horizontal, 8).padding(.vertical, 3).overlay(RoundedRectangle(cornerRadius: 7).stroke(Color.white.opacity(0.10)))
            }.padding(.vertical, 6).overlay(alignment: .top) { if i > 0 { Rectangle().fill(Color.white.opacity(0.05)).frame(height: 1) } }
          }
        }
        card(0.105, delay: 0.16) {
          label("Likely questions", "answers ready")
          ForEach(Array((b.likely_questions ?? []).prefix(3).enumerated()), id: \.offset) { i, q in
            HStack(alignment: .top) {
              VStack(alignment: .leading, spacing: 2) { Text("“\(q.q)”").font(.system(size: 13, weight: .medium)).foregroundColor(C1).lineLimit(2); Text(q.say).font(.system(size: 11.5)).foregroundColor(C3).lineLimit(1) }
              Spacer(minLength: 8)
              Button("Say it") { onSay(q) }.buttonStyle(.plain).focusable(false).font(.system(size: 11.5)).foregroundColor(C2)
                .padding(.horizontal, 8).padding(.vertical, 3).overlay(RoundedRectangle(cornerRadius: 7).stroke(Color.white.opacity(0.10)))
            }.padding(.vertical, 6).overlay(alignment: .top) { if i > 0 { Rectangle().fill(Color.white.opacity(0.05)).frame(height: 1) } }
          }
        }
      }
      section("Context")
      HStack(alignment: .top, spacing: 10) {
        card(0.07, delay: 0.22) {
          label("Open threads")
          ForEach(Array((b.open_threads ?? []).prefix(3).enumerated()), id: \.offset) { i, t in
            Text(t).font(.system(size: 12.5)).foregroundColor(C3).lineLimit(2).padding(.vertical, 5)
              .overlay(alignment: .top) { if i > 0 { Rectangle().fill(Color.white.opacity(0.05)).frame(height: 1) } }
          }
        }
        card(0.07, delay: 0.26) {
          label("People · what they care about")
          FlowChips(items: (b.people ?? []).prefix(6).map { ($0.name.components(separatedBy: " ").first ?? $0.name, $0.cares_about) })
        }
      }
      HStack {
        Text("From: invite · \(b.docs?.count ?? 0) doc\((b.docs?.count ?? 0) == 1 ? "" : "s") (tables + comments) · Slack · last meetings with these people").font(.system(size: 11.5)).foregroundColor(C4).lineLimit(1)
        Spacer(); Hint(k: "↩", l: "start listening")
      }.padding(.horizontal, 6).padding(.top, 12)
    }
    .padding(14).frame(width: 840)
    .background(RoundedRectangle(cornerRadius: 18).fill(Color(red: 0.06, green: 0.063, blue: 0.067)))
    .overlay(RoundedRectangle(cornerRadius: 18).stroke(Color.white.opacity(0.08)))
    .onAppear { appear = true }
  }
}

struct FlowChips: View {
  let items: [(String, String)]
  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      ForEach(Array(stride(from: 0, to: items.count, by: 2)), id: \.self) { i in
        HStack(spacing: 6) {
          ForEach(i..<min(i + 2, items.count), id: \.self) { j in
            (Text(items[j].0 + " ").foregroundColor(C1).fontWeight(.medium) + Text(items[j].1).foregroundColor(C3))
              .font(.system(size: 12)).lineLimit(1).padding(.horizontal, 9).padding(.vertical, 5)
              .background(Color(white: 0.12)).clipShape(RoundedRectangle(cornerRadius: 8))
          }
        }
      }
    }
  }
}
