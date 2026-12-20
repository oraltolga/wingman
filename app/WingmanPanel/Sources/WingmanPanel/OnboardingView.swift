import SwiftUI
import AppKit
import AVFoundation

enum OnboardingStep: Int, CaseIterable, Identifiable {
  case welcome = 0
  case claude
  case calendar
  case sources
  case permissions
  case demo

  var id: Int { rawValue }
  var title: String {
    switch self {
    case .welcome: return "Welcome"
    case .claude: return "Claude key"
    case .calendar: return "Calendar"
    case .sources: return "Sources"
    case .permissions: return "Permissions"
    case .demo: return "Ready"
    }
  }
}

struct OnboardingView: View {
  @ObservedObject var conns: ConnectionsModel
  var onFinish: () -> Void
  var onStartDemo: () -> Void

  @State private var step: OnboardingStep = .welcome
  @State private var apiKey = ""
  @State private var micGranted = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
  @State private var axGranted = MeetSpeakers.trusted(prompt: false)

  private let calendarIDs = ["calendar_ical", "google", "calendar_google", "microsoft", "calendar_microsoft"]
  private let sourceIDs = ["slack", "gdrive", "local_folder", "jira", "github", "gitlab", "confluence", "granola", "gmail"]

  private var claudeConn: Conn? { conns.list.first { $0.id == "anthropic" } }
  private var claudeReady: Bool { claudeConn?.connected == true && claudeConn?.status == "ok" }
  private var calendarConns: [Conn] { calendarIDs.compactMap { id in conns.list.first { $0.id == id } } }
  private var calendarReady: Bool {
    ["calendar_ical", "calendar_google", "calendar_microsoft"].contains { id in
      conns.list.first { $0.id == id }?.connected == true
    }
  }
  private var sourceConns: [Conn] { sourceIDs.compactMap { id in conns.list.first { $0.id == id } } }
  private var connectedSourceCount: Int { sourceConns.filter(\.connected).count }

  private func dot(_ status: String, _ connected: Bool) -> some View {
    Group {
      if !connected { Circle().stroke(C4, lineWidth: 1.2) }
      else if status == "ok" { Circle().fill(LIVE) }
      else { Circle().fill(Color(red: 0.86, green: 0.36, blue: 0.32)) }
    }
    .frame(width: 8, height: 8)
  }

  private func refreshPermissions() {
    micGranted = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    axGranted = MeetSpeakers.trusted(prompt: false)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      header
      progressBar.padding(.top, 12).padding(.bottom, 16)
      Group {
        switch step {
        case .welcome: welcomeBody
        case .claude: claudeBody
        case .calendar: connectorListBody(
          heading: "Connect a calendar",
          sub: "Pick one so Wingman knows when a meeting starts and builds your brief 10 minutes ahead.",
          items: calendarConns,
          emptyHint: "No calendar connectors returned by the local service yet."
        )
        case .sources: connectorListBody(
          heading: "Connect 1 to 3 sources",
          sub: "\(connectedSourceCount) connected · 1 to 3 recommended. Every connector is strictly read-only.",
          items: sourceConns,
          emptyHint: "No source connectors returned by the local service yet."
        )
        case .permissions: permissionsBody
        case .demo: readyBody
        }
      }
      .frame(maxWidth: .infinity, minHeight: 290, maxHeight: 370, alignment: .topLeading)
      footer.padding(.top, 16)
    }
    .padding(18)
    .frame(width: 640, alignment: .leading)
    .background(RoundedRectangle(cornerRadius: 18).fill(BG_SHEET))
    .overlay(RoundedRectangle(cornerRadius: 18).stroke(Color.white.opacity(0.08)))
    .onAppear {
      conns.load()
      refreshPermissions()
    }
  }

  // MARK: - Chrome

  private var header: some View {
    HStack(spacing: 10) {
      WingView(spread: 0.12, bank: 0, color: C1).frame(width: 22, height: 22)
      Text("Setup").font(.system(size: 16, weight: .medium)).foregroundColor(C1)
      Text("· \(step.title)").font(.system(size: 13.5)).foregroundColor(C3)
      Spacer()
      Text("Step \(step.rawValue + 1) of \(OnboardingStep.allCases.count)")
        .font(.system(size: 11, design: .monospaced)).foregroundColor(C4)
      Hint(k: "esc", l: "close")
    }
  }

  private var progressBar: some View {
    HStack(spacing: 6) {
      ForEach(OnboardingStep.allCases) { s in
        Capsule()
          .fill(s.rawValue <= step.rawValue ? Color(red: 0.23, green: 0.51, blue: 0.96) : BG_RAISED)
          .frame(height: 3)
          .onTapGesture { withAnimation(.spring(response: 0.32, dampingFraction: 0.85)) { step = s } }
      }
    }
  }

  private var footer: some View {
    HStack(spacing: 10) {
      if step.rawValue > 0 {
        Button("Back") {
          withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
            step = OnboardingStep(rawValue: step.rawValue - 1) ?? .welcome
          }
        }
        .buttonStyle(.plain).focusable(false)
        .font(.system(size: 12.5)).foregroundColor(C2)
        .padding(.horizontal, 12).padding(.vertical, 6)
        .background(BG_WELL).clipShape(RoundedRectangle(cornerRadius: 8))
      }
      Spacer()
      if step != .demo {
        Button("Skip for now") { onFinish() }
          .buttonStyle(.plain).focusable(false)
          .font(.system(size: 12)).foregroundColor(C4)
        Button(step == .welcome ? "Get started" : "Continue") {
          withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
            step = OnboardingStep(rawValue: step.rawValue + 1) ?? .demo
          }
        }
        .buttonStyle(.plain).focusable(false)
        .font(.system(size: 12.5, weight: .medium)).foregroundColor(C1)
        .padding(.horizontal, 14).padding(.vertical, 6)
        .background(Color(red: 0.09, green: 0.27, blue: 0.72))
        .clipShape(RoundedRectangle(cornerRadius: 8))
      } else {
        Button("Finish setup") { onFinish() }
          .buttonStyle(.plain).focusable(false)
          .font(.system(size: 12.5)).foregroundColor(C2)
          .padding(.horizontal, 12).padding(.vertical, 6)
          .background(BG_RAISED).clipShape(RoundedRectangle(cornerRadius: 8))
        Button("Run 30 s demo tour") { onStartDemo() }
          .buttonStyle(.plain).focusable(false)
          .font(.system(size: 12.5, weight: .medium)).foregroundColor(C1)
          .padding(.horizontal, 14).padding(.vertical, 6)
          .background(Color(red: 0.09, green: 0.27, blue: 0.72))
          .clipShape(RoundedRectangle(cornerRadius: 8))
      }
    }
    .padding(.top, 10)
    .overlay(alignment: .top) { Rectangle().fill(Color.white.opacity(0.06)).frame(height: 1) }
  }

  // MARK: - Step 1: Welcome

  private var welcomeBody: some View {
    VStack(alignment: .leading, spacing: 18) {
      VStack(alignment: .leading, spacing: 6) {
        Text("Walk into every call prepared.")
          .font(.system(size: 22, weight: .semibold)).foregroundColor(C1)
        Text("Answer anything without leaving the room.")
          .font(.system(size: 15)).foregroundColor(C3)
      }
      .padding(.top, 6)

      VStack(spacing: 10) {
        principleRow(
          icon: "waveform",
          title: "On-device transcription",
          detail: "FluidAudio Parakeet transcribes live on your Mac. Audio is never stored or uploaded."
        )
        principleRow(
          icon: "lock.shield",
          title: "Read-only on every source",
          detail: "Local SQLite index on your disk. Wingman never posts to Slack, sends email, or edits tickets."
        )
        principleRow(
          icon: "eye.slash",
          title: "Hidden from screen share",
          detail: "Rendered with NSWindow.sharingType = .none so only you see the Island during calls."
        )
      }

      Text("You can finish setup right here in under two minutes, with no terminal commands.")
        .font(.system(size: 12)).foregroundColor(C4)
        .padding(.top, 4)
    }
  }

  private func principleRow(icon: String, title: String, detail: String) -> some View {
    HStack(alignment: .top, spacing: 12) {
      Image(systemName: icon)
        .font(.system(size: 13.5, weight: .medium))
        .foregroundColor(Color(red: 0.58, green: 0.77, blue: 0.99))
        .frame(width: 28, height: 28)
        .background(BG_PANE)
        .clipShape(RoundedRectangle(cornerRadius: 8))
      VStack(alignment: .leading, spacing: 2) {
        Text(title).font(.system(size: 13, weight: .medium)).foregroundColor(C1)
        Text(detail).font(.system(size: 11.5)).foregroundColor(C3).fixedSize(horizontal: false, vertical: true)
      }
      Spacer(minLength: 0)
    }
    .padding(12)
    .background(BG_WELL)
    .clipShape(RoundedRectangle(cornerRadius: 12))
  }

  // MARK: - Step 2: Claude Key

  private var claudeBody: some View {
    VStack(alignment: .leading, spacing: 14) {
      VStack(alignment: .leading, spacing: 4) {
        Text("Add your Claude API key")
          .font(.system(size: 17, weight: .semibold)).foregroundColor(C1)
        Text("Wingman calls Anthropic directly with your own key. No middleman server sees your notes.")
          .font(.system(size: 12.5)).foregroundColor(C3)
      }

      VStack(alignment: .leading, spacing: 10) {
        HStack(spacing: 8) {
          dot(claudeConn?.status ?? "", claudeConn?.connected ?? false)
          Text(claudeReady ? "Claude API key connected" : (claudeConn?.connected == true ? "Needs attention · \(claudeConn?.error ?? "")" : "Not connected yet"))
            .font(.system(size: 12.5, weight: .medium))
            .foregroundColor(claudeReady ? LIVE : C2)
          Spacer()
          if conns.busy == "anthropic" { ProgressView().controlSize(.small).scaleEffect(0.6) }
          Button("Open console.anthropic.com") {
            if let u = URL(string: "https://console.anthropic.com/settings/keys") { NSWorkspace.shared.open(u) }
          }
          .buttonStyle(.plain).focusable(false)
          .font(.system(size: 11.5)).foregroundColor(Color(red: 0.58, green: 0.77, blue: 0.99))
        }

        SecureField("", text: $apiKey, prompt: Text("sk-ant-...").foregroundColor(C4))
          .textFieldStyle(.plain)
          .font(.system(size: 13, design: .monospaced))
          .foregroundColor(C1)
          .padding(10)
          .background(BG_PANE)
          .clipShape(RoundedRectangle(cornerRadius: 9))

        HStack {
          Text("Stored in your macOS Keychain. Typical cost ~$0.25 per meeting.")
            .font(.system(size: 11)).foregroundColor(C4)
          Spacer()
          if claudeConn?.connected == true {
            Button("Test") { conns.post("/connections/test", ["id": "anthropic"]) }
              .buttonStyle(.plain).focusable(false)
              .font(.system(size: 12)).foregroundColor(C3)
          }
          Button("Save & test") {
            conns.post("/connections/connect", ["id": "anthropic", "values": ["key": apiKey.trimmingCharacters(in: .whitespacesAndNewlines)]])
          }
          .buttonStyle(.plain).focusable(false)
          .disabled(apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
          .font(.system(size: 12, weight: .medium)).foregroundColor(C1)
          .padding(.horizontal, 12).padding(.vertical, 5)
          .background(BG_ACTIVE).clipShape(RoundedRectangle(cornerRadius: 8))
        }

        if let n = conns.notice["anthropic"] ?? claudeConn?.message {
          Text(n).font(.system(size: 11.5)).foregroundColor(C2)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
      .padding(14)
      .background(BG_WELL)
      .clipShape(RoundedRectangle(cornerRadius: 12))

      Text("Tip: Haiku handles quick live answers (~0.6 s). Sonnet handles your T-10 brief, Deep answers, and recap.")
        .font(.system(size: 11.5)).foregroundColor(C4)
    }
  }

  // MARK: - Steps 3 & 4: Reusable Connector Picker

  private func connectorListBody(heading: String, sub: String, items: [Conn], emptyHint: String) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      VStack(alignment: .leading, spacing: 4) {
        Text(heading).font(.system(size: 17, weight: .semibold)).foregroundColor(C1)
        Text(sub).font(.system(size: 12.5)).foregroundColor(C3)
      }
      ScrollView {
        VStack(alignment: .leading, spacing: 0) {
          if items.isEmpty {
            Text(emptyHint).font(.system(size: 12)).foregroundColor(C4).padding(.vertical, 12)
          }
          ForEach(items) { x in connectorRow(x) }
        }
      }
      .frame(maxHeight: 300)
    }
  }

  private func connectorRow(_ x: Conn) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 10) {
        dot(x.status, x.connected)
        VStack(alignment: .leading, spacing: 2) {
          Text(x.label).font(.system(size: 13)).foregroundColor(C1)
          Text(
            !x.connected
              ? ((x.available ?? true) ? "Not connected" : "Connect your \(x.requires == "microsoft" ? "Microsoft 365" : "Google") account first")
              : x.status == "ok" ? "Connected · checked \(ago(x.last_ok))" : "Needs attention · \(x.error ?? "")"
          )
          .font(.system(size: 11))
          .foregroundColor(x.connected && x.status != "ok" ? Color(red: 0.86, green: 0.5, blue: 0.45) : C4)
          .lineLimit(1)
        }
        Spacer()
        if conns.busy == x.id { ProgressView().controlSize(.small).scaleEffect(0.6) }
        if x.connected {
          Button("Test") { conns.post("/connections/test", ["id": x.id]) }
            .buttonStyle(.plain).focusable(false).font(.system(size: 11.5)).foregroundColor(C3)
        }
        if x.fields.isEmpty {
          if x.connected {
            Button("Turn off") { conns.post("/connections/disconnect", ["id": x.id]) }
              .buttonStyle(.plain).focusable(false).font(.system(size: 11.5)).foregroundColor(C3)
          } else if x.available ?? true {
            Button("Turn on") { conns.post("/connections/connect", ["id": x.id, "values": [String: String]()]) }
              .buttonStyle(.plain).focusable(false)
              .font(.system(size: 11.5, weight: .medium)).foregroundColor(C1)
              .padding(.horizontal, 9).padding(.vertical, 3)
              .background(BG_RAISED).clipShape(RoundedRectangle(cornerRadius: 7))
          }
        } else {
          Button(x.connected ? "Edit" : "Connect") {
            withAnimation(.spring(response: 0.3, dampingFraction: 0.86)) {
              conns.open = conns.open == x.id ? nil : x.id
              conns.values = [:]
            }
          }
          .buttonStyle(.plain).focusable(false)
          .font(.system(size: 11.5, weight: .medium)).foregroundColor(C1)
          .padding(.horizontal, 9).padding(.vertical, 3)
          .background(BG_RAISED).clipShape(RoundedRectangle(cornerRadius: 7))
        }
      }
      if let n = conns.notice[x.id] ?? x.message {
        HStack(spacing: 8) {
          Text(n).font(.system(size: 11.5)).foregroundColor(C2).textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
          if let u = n.range(of: #"https://\S+"#, options: .regularExpression).map({ String(n[$0]) }),
             let url = URL(string: u) {
            Button("Open") { NSWorkspace.shared.open(url) }
              .buttonStyle(.plain).focusable(false)
              .font(.system(size: 11.5, weight: .medium)).foregroundColor(C1)
          }
        }
        .padding(.leading, 18)
      }
      if conns.open == x.id {
        VStack(alignment: .leading, spacing: 7) {
          Text(x.help).font(.system(size: 11.5)).foregroundColor(C3).fixedSize(horizontal: false, vertical: true)
          ForEach(x.fields, id: \.self) { f in
            let key = f[0].str, label = f[1].str, secret = f.count > 2 && f[2].bool
            Group {
              if secret {
                SecureField("", text: Binding(get: { conns.values[key] ?? "" }, set: { conns.values[key] = $0 }), prompt: Text(label).foregroundColor(C4))
              } else {
                TextField("", text: Binding(get: { conns.values[key] ?? "" }, set: { conns.values[key] = $0 }), prompt: Text(label).foregroundColor(C4))
              }
            }
            .textFieldStyle(.plain).font(.system(size: 12.5)).foregroundColor(C1)
            .padding(8).background(BG_PANE).clipShape(RoundedRectangle(cornerRadius: 8))
          }
          HStack {
            Text("Secrets are stored in your macOS Keychain.").font(.system(size: 10.5)).foregroundColor(C4)
            Spacer()
            if x.connected {
              Button("Disconnect") { conns.post("/connections/disconnect", ["id": x.id]) }
                .buttonStyle(.plain).focusable(false).font(.system(size: 11.5)).foregroundColor(C3)
            }
            Button("Save & test") { conns.post("/connections/connect", ["id": x.id, "values": conns.values]) }
              .buttonStyle(.plain).focusable(false)
              .font(.system(size: 12, weight: .medium)).foregroundColor(C1)
              .padding(.horizontal, 11).padding(.vertical, 4)
              .background(BG_ACTIVE).clipShape(RoundedRectangle(cornerRadius: 8))
          }
        }
        .padding(10).background(BG_WELL).clipShape(RoundedRectangle(cornerRadius: 10))
        .transition(.opacity.combined(with: .offset(y: -4)))
      }
    }
    .padding(.vertical, 8)
    .overlay(alignment: .top) { Rectangle().fill(Color.white.opacity(0.05)).frame(height: 1) }
  }

  // MARK: - Step 5: Permissions

  private var permissionsBody: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack {
        VStack(alignment: .leading, spacing: 4) {
          Text("macOS permissions").font(.system(size: 17, weight: .semibold)).foregroundColor(C1)
          Text("All audio stays on your Mac and is never saved to disk.").font(.system(size: 12.5)).foregroundColor(C3)
        }
        Spacer()
        Button("Re-check") { refreshPermissions() }
          .buttonStyle(.plain).focusable(false)
          .font(.system(size: 11.5, weight: .medium)).foregroundColor(C2)
          .padding(.horizontal, 10).padding(.vertical, 4)
          .background(BG_RAISED).clipShape(RoundedRectangle(cornerRadius: 7))
      }

      VStack(spacing: 10) {
        permRow(
          granted: micGranted,
          optional: false,
          title: "Microphone",
          detail: "Transcribes your own voice locally via FluidAudio Parakeet.",
          actionTitle: micGranted ? "Allowed" : "Allow"
        ) {
          Task { @MainActor in
            let ok = await AVCaptureDevice.requestAccess(for: .audio)
            micGranted = ok
          }
        }

        permRow(
          granted: nil,
          optional: false,
          title: "System Audio Capture",
          detail: "Captures meeting audio via Core Audio process tap. macOS prompts automatically the first time you start listening.",
          actionTitle: "Open System Settings"
        ) {
          if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture") {
            NSWorkspace.shared.open(u)
          }
        }

        permRow(
          granted: axGranted,
          optional: true,
          title: "Accessibility (optional)",
          detail: "Reads the active speaker name in Google Meet, Zoom, or Teams during a call.",
          actionTitle: axGranted ? "Allowed" : "Grant"
        ) {
          axGranted = MeetSpeakers.trusted(prompt: true)
          DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { refreshPermissions() }
        }
      }
    }
  }

  private func permRow(granted: Bool?, optional: Bool, title: String, detail: String, actionTitle: String, action: @escaping () -> Void) -> some View {
    HStack(spacing: 12) {
      Group {
        if let g = granted {
          Circle().fill(g ? LIVE : Color.clear)
            .overlay(Circle().stroke(g ? LIVE : C4, lineWidth: 1.2))
        } else {
          Image(systemName: "info.circle").font(.system(size: 11)).foregroundColor(C3)
        }
      }
      .frame(width: 10, height: 10)

      VStack(alignment: .leading, spacing: 2) {
        HStack(spacing: 6) {
          Text(title).font(.system(size: 13, weight: .medium)).foregroundColor(C1)
          if optional {
            Text("OPTIONAL").font(.system(size: 9, weight: .semibold)).kerning(0.8).foregroundColor(C4)
              .padding(.horizontal, 5).padding(.vertical, 1)
              .background(BG_PANE).clipShape(RoundedRectangle(cornerRadius: 4))
          }
        }
        Text(detail).font(.system(size: 11.5)).foregroundColor(C3).fixedSize(horizontal: false, vertical: true)
      }
      Spacer()
      Button(actionTitle, action: action)
        .buttonStyle(.plain).focusable(false)
        .font(.system(size: 11.5, weight: .medium))
        .foregroundColor(granted == true ? LIVE : C1)
        .padding(.horizontal, 10).padding(.vertical, 4)
        .background(granted == true ? BG_PANE : BG_RAISED)
        .clipShape(RoundedRectangle(cornerRadius: 7))
    }
    .padding(12)
    .background(BG_WELL)
    .clipShape(RoundedRectangle(cornerRadius: 12))
  }

  // MARK: - Step 6: Ready & Demo

  private var readyBody: some View {
    VStack(alignment: .leading, spacing: 14) {
      VStack(alignment: .leading, spacing: 4) {
        Text("You are ready to run Wingman.")
          .font(.system(size: 18, weight: .semibold)).foregroundColor(C1)
        Text("Press ⌥Space anywhere to open Wingman, or start with the 30-second scripted demo.")
          .font(.system(size: 12.5)).foregroundColor(C3)
      }

      VStack(spacing: 8) {
        summaryLine("Claude API key", ok: claudeReady, note: claudeReady ? "Connected" : "Add later in Settings")
        summaryLine("Calendar", ok: calendarReady, note: calendarReady ? "Connected" : "Add later in Settings")
        summaryLine("Context sources", ok: connectedSourceCount > 0, note: "\(connectedSourceCount) connected")
        summaryLine("Microphone", ok: micGranted, note: micGranted ? "Allowed" : "Will prompt when listening")
        summaryLine("Accessibility", ok: axGranted, note: axGranted ? "Allowed" : "Optional (speaker names)")
      }
      .padding(12)
      .background(BG_WELL)
      .clipShape(RoundedRectangle(cornerRadius: 12))

      Text("Re-open this wizard anytime from the menu bar icon: Setup wizard…")
        .font(.system(size: 11.5)).foregroundColor(C4)
    }
  }

  private func summaryLine(_ label: String, ok: Bool, note: String) -> some View {
    HStack {
      Circle().fill(ok ? LIVE : Color.clear).overlay(Circle().stroke(ok ? LIVE : C4, lineWidth: 1.2)).frame(width: 8, height: 8)
      Text(label).font(.system(size: 13)).foregroundColor(C1)
      Spacer()
      Text(note).font(.system(size: 12)).foregroundColor(ok ? LIVE : C4)
    }
    .padding(.vertical, 3)
  }
}
