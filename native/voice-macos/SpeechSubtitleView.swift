import AVFoundation
import AppKit
// BreathFlow floating bar, adapted for OrcaVoice. Copyright 2026 Cogito Innovation.
import SwiftUI

struct SpeechSubtitleView: View {
  @ObservedObject var desk: Desk
  @ObservedObject var voice: Voice
  @ObservedObject var attention: Attention
  var resize: (CGSize) -> Void = { _ in }
  var backToVoice: (() -> Void)? = nil
  @StateObject var versions = Versions()
  @State var expanded = false
  @State var recent = false
  @State var contextOpen = false
  @State var expandedCard: UUID?
  @State var index = 0
  @State var focused = false
  @State var selection = NSRange(location: 0, length: 0)
  @State var measured: CGFloat = 46
  @State var review: DispatchReview?
  @State var approving: Job?
  @State var inspect = false
  @State var confirm = false
  @State var startVoice = false
  @State var commands = false
  @State var fold: DispatchWorkItem?
  @State var monitor: Any?
  @State var snapshot: DispatchWorkItem?
  @State var showReply = false
  @State var hovering = false
  @AppStorage("speak") var speak = false
  @AppStorage("showFooter") var footer = true
  @Environment(\.accessibilityReduceMotion) var reduced
  var current: Job? { desk.book.jobs.last { $0.phase == .running } }
  var blocked: Job? { desk.book.jobs.last { $0.phase == .blocked } }
  var waiting: Bool { blocked != nil || !attention.agents.isEmpty }
  var text: String {
    let draft = desk.book.draft
    return voice.partial.isEmpty || attention.answering != nil
      ? draft : [draft, voice.partial].filter { !$0.isEmpty }.joined(separator: " ")
  }
  var editorHeight: CGFloat { min(recent ? 120 : 300, max(38, measured)) }
  var mode: VoiceOrb.Mode {
    voice.listening ? .listening : waiting ? .blocked : current != nil ? .processing : .idle
  }
  var state: String {
    if voice.reviewed != nil { return "REVIEW" }
    if voice.thinking { return "THINKING" }
    if voice.waitingForChat { return "WAITING" }
    return voice.listening
      ? "LISTENING"
      : voice.conversation && current == nil
        ? "SPEAKING" : waiting ? "NEEDS INPUT" : current != nil ? "WORKING" : "READY"
  }
  var tint: Color {
    voice.listening
      ? Theme.Colors.leaf
      : waiting
        ? Theme.Colors.gold : current != nil ? Theme.Colors.cyan : Theme.Colors.textSecondary
  }
  var canSend: Bool {
    !attention.sending && !voice.conversation && !voice.listening && attention.answering == nil
      && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }
  var body: some View {
    ZStack(alignment: .topLeading) {
      if expanded {
        VStack(spacing: 0) {
          header
          if voice.conversation {
            conversationBody
          } else {
            HStack(alignment: .top, spacing: 12) {

              VStack(alignment: .leading, spacing: 5) {
                ZStack(alignment: .topLeading) {
                  if text.isEmpty {
                    Text(
                      voice.listening ? "Listening…" : "Dictate with the Orca mark or start Voice"
                    )
                    .font(.system(size: 15)).foregroundStyle(Theme.Colors.textPrimary.opacity(0.5))
                    .padding(.top, 6).allowsHitTesting(false)
                  }
                  SpeechSubtitleReviewTextView(
                    text: Binding(
                      get: { text },
                      set: {
                        desk.book.draft = $0
                        saveLater()
                      }), isFocused: $focused, selectedRange: $selection, height: editorHeight,
                    onUserIntent: {
                      if voice.conversation {
                        voice.stopConversation()
                      } else if voice.listening && attention.answering == nil {
                        voice.end()
                      }
                    }, onMeasuredHeight: { measured = $0 }
                  )
                  .frame(height: editorHeight).accessibilityLabel("Transcript, editable")
                }
                tray
                if contextOpen { memoryTray }
                if recent { history }
              }.frame(maxWidth: .infinity, alignment: .leading)
            }.padding(.leading, 16).padding(.trailing, 14).padding(.vertical, 10)
            if footer { panelFooter }
          }
        }
        .frame(width: 520)
        .background(
          LinearGradient(
            colors: [Theme.Colors.textSecondary.opacity(0.08), .clear], startPoint: .top,
            endPoint: .bottom)
        )
        .background(Theme.Colors.background.opacity(0.95))
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(
          RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(
            waiting ? Theme.Colors.gold.opacity(0.55) : Color.white.opacity(0.18))
        )
        .overlay(alignment: .top) {
          ZStack {
            Image(systemName: "line.3.horizontal").font(.system(size: 10)).opacity(0.5)
            WindowDragHandle()
          }.frame(width: 36, height: 16)
        }
        .transition(.opacity)
      } else {
        Theme.Colors.background.frame(width: 96, height: 44).clipShape(Capsule())
      }
    }
    .overlay(alignment: .topLeading) {
      Button(action: orbTap) {
        HStack(spacing: 5) {
          VoiceOrb(mode: mode, size: 36)
          if !expanded { VoiceWave(active: false).frame(width: 40, height: 28) }
        }.frame(width: expanded ? 44 : 96, height: 44).contentShape(Rectangle())
      }
      .buttonStyle(PressScaleStyle())
      .offset(x: expanded ? 8 : 0, y: 0)
      .accessibilityLabel(
        voice.listening
          ? "Stop recording" : text.isEmpty ? "Talk" : "Search recent project memory"
      )
      .contextMenu { options }
    }
    .fixedSize().foregroundStyle(Theme.Colors.textPrimary).preferredColorScheme(.dark)
    .background(
      GeometryReader { proxy in
        Color.clear.onChange(of: proxy.size, initial: true) { _, size in
          DispatchQueue.main.async { resize(size) }
        }
      }
    )
    .onHover { inside in
      hovering = inside
      fold?.cancel()
      if inside { expanded = true } else { schedulePark() }
    }
    .onAppear { bind() }
    .onChange(of: expanded) { _, open in if !open { contextOpen = false } }
    .onDisappear {
      if let monitor {
        NSEvent.removeMonitor(monitor)
        self.monitor = nil
      }
    }
    .onChange(of: desk.book.folder) { _, _ in
      voice.stopConversation()
      voice.session.lastReply = ""
      reset()
    }
    .onChange(of: voice.listening) { _, listening in
      if listening { expanded = true } else if !hovering { schedulePark() }
    }
    .onChange(of: attention.answering) { _, id in if id != nil { expanded = true } }
    .onChange(of: waiting) { _, new in if new { expanded = true } }
    .alert(item: $review) { item in
      Alert(
        title: Text("Send to " + item.target.name + "?"),
        message: Text(
          "This chat uses its own permissions. Only this prompt is sent.\n\n" + item.prompt),
        primaryButton: .default(Text("Send")) { attention.send(item) }, secondaryButton: .cancel())
    }
    .alert(item: $approving) { job in
      Alert(
        title: Text("Allow one workspace-write turn?"),
        message: Text(job.folder + "\n\n" + job.request + "\n\n" + job.answer),
        primaryButton: .default(Text("Approve once")) {
          let ticket = Challenge(id: job.id)
          if desk.resolve(job.id, reply: ticket.phrase, approval: ticket) { inspect = false }
        }, secondaryButton: .cancel())
    }
    .alert("Start hands-free voice?", isPresented: $startVoice) {
      Button("Cancel", role: .cancel) {}
      Button("Start") {
        recent = false
        contextOpen = false
        showReply = false
        voice.startConversation(desk)
      }
    } message: {
      Text(
        (voice.continuous ? "The microphone reopens during idle pauses. " : "")
          + (voice.mode == .hosted
            ? "ChatGPT Luna uses your quota. Draft, memory and local task reports go to ChatGPT. "
            : voice.mode.rawValue + ". ")
          + "Pauses save thoughts locally. Say Orca review, then Orca send. Chats use their own permissions. Replies play aloud and the microphone reopens. Anyone nearby can speak or approve. Say end voice to stop."
      )
    }
    .alert("Allow local changes?", isPresented: $confirm) {
      Button("Cancel", role: .cancel) {}
      Button("Run once") { submit(true) }
    } message: {
      Text(
        "Codex can run commands and change files in \(desk.book.folder). Use an isolated checkout. Stopping won’t undo changes.\n\n\(desk.book.draft)"
      )
    }
  }
  var conversationBody: some View {
    let fragments = VoiceBrief.lines(desk.book.draft)
    return VStack(alignment: .leading, spacing: 12) {
      HStack {
        Label(
          voice.target?.name
            ?? (desk.book.folder.isEmpty
              ? "Say “Orca bots”"
              : "Codex · " + URL(fileURLWithPath: desk.book.folder).lastPathComponent),
          systemImage: "bubble.left"
        )
        .lineLimit(1)
        Spacer()
        Text("\(fragments.count) thoughts").monospacedDigit()
      }.foregroundStyle(.secondary)
      if voice.mode != .capture { Text(voice.mode.rawValue).font(.caption) }
      VoiceWave(active: voice.listening).frame(height: 46).opacity(voice.waitingForChat ? 0.25 : 1)
      if let agent = attention.agents.first {
        Label(agent.label + " needs you in Orca", systemImage: "bell.fill")
          .foregroundStyle(Theme.Colors.gold).lineLimit(2)
      }
      if voice.reviewed != nil {
        ScrollView {
          Text(voice.compiled).frame(maxWidth: .infinity, alignment: .leading).textSelection(
            .enabled)
        }.frame(height: 102).id(voice.compiled)
      } else if !voice.cue.isEmpty {
        ScrollView {
          Text(voice.cue).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
        }
        .frame(height: 64).id(voice.cue)
      }
      if voice.reviewed == nil {
        ForEach(fragments.indices.suffix(4), id: \.self) { i in
          HStack {
            Text("\(i + 1)").monospacedDigit().foregroundStyle(.secondary)
            Text(fragments[i]).lineLimit(2)
            Spacer()
          }.padding(9).background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
        }
      }
      if !voice.partial.isEmpty { Text(voice.partial).italic().lineLimit(3) }
      if !desk.warning.isEmpty { Text(desk.warning).foregroundStyle(.orange) }
      Divider()
      if voice.thinking {
        Label("Keep talking or say “stop”", systemImage: "mic")
      } else if voice.waitingForChat {
        Label("Listening resumes after an update or five minutes", systemImage: "mic.slash")
      } else if voice.reviewed != nil {
        Label("Say “Orca send” or keep dictating", systemImage: "mic")
      } else if current == nil && blocked == nil {
        Label("Say “Orca review”  ·  “Orca undo”  ·  “Orca bots”", systemImage: "mic")
          .foregroundStyle(Theme.Colors.textSecondary)
      }
    }.padding(16)
  }

  var targetMenu: some View {
    let running = attention.sessions.filter { $0.state == "working" }.count
    return Menu {
      Text(
        "Orca · " + String(running) + " running · " + String(attention.agents.count) + " waiting")
      if attention.unavailable { Text("Session list incomplete") }
      if !canSend { Text("Dictate or type a prompt to send") }
      ForEach(attention.sessions) { agent in
        Button {
          review = DispatchReview(target: agent, prompt: desk.book.draft, folder: desk.book.folder)
        } label: {
          Text(agent.name + " · " + agent.state + (agent.kind == "terminal" ? " · terminal" : ""))
        }.disabled(!canSend || !agent.canMessage)
      }
    } label: {
      Label(running == 0 ? "Bots" : "Bots · " + String(running), systemImage: "square.grid.2x2")
    }.menuStyle(.borderlessButton).fixedSize().help("Review agents or send this draft to a chat")
  }
  var header: some View {
    HStack(spacing: 6) {
      ZStack(alignment: .leading) {
        WindowDragHandle()
        HStack {
          Text("Orca Voice").font(.headline)
          StatePill(label: state, dot: tint, active: voice.listening || current != nil)
        }.padding(
          .leading, 52
        ).allowsHitTesting(false)
      }.frame(maxWidth: .infinity)
      if let backToVoice, !voice.conversation && !voice.listening {
        BarButton("Back", action: backToVoice)
      }
      if !voice.conversation && !voice.listening && attention.answering == nil { targetMenu }
      if voice.conversation {
        if let current {
          BarButton("Stop task", style: .stop) {
            voice.stopConversation()
            desk.stop(current.id)
          }
        }
        BarButton("End voice", style: .stop) { voice.stopConversation() }
      } else if attention.answering != nil {
        BarButton("Cancel", style: .stop) { attention.cancel() }
      } else if voice.listening {
        BarButton("Stop", style: .stop) { voice.end() }
      } else {
        if let current { BarButton("Stop", style: .stop) { desk.stop(current.id) } }
        if backToVoice == nil && current == nil && attention.answering == nil && !attention.sending
        {
          Menu {
            ForEach([ConversationMode.capture, .hosted], id: \.self) { choice in
              Button(choice.rawValue) {
                voice.mode = choice
                startVoice = true
              }
            }
            Divider()
            Toggle("Keep listening during idle pauses", isOn: $voice.continuous)
          } label: {
            Label("Voice", systemImage: "waveform")
          }.menuStyle(.borderlessButton).fixedSize().help("Choose a conversation model")
        }
        if desk.book.folder.isEmpty {
          BarButton("Project…") { choose() }
        } else {
          BarButton("Edit…") { confirm = true }.disabled(!canSend).opacity(canSend ? 1 : 0.5)
        }
        BarButton("Ask", style: .primary) { submit(false) }.disabled(!canSend).opacity(
          canSend ? 1 : 0.5
        ).help("Send to Codex read-only")
      }
    }.padding(.trailing, 14).frame(height: 44).overlay(alignment: .bottom) {
      Divider().opacity(0.4)
    }
  }
  var panelFooter: some View {
    HStack(spacing: 8) {
      Button {
        toggleHistory()
      } label: {
        HStack(spacing: 5) {
          Text("⇥").font(.system(size: 11, weight: .semibold, design: .monospaced))
          Text("recent").font(.system(size: 11, weight: .medium))
          Text("↑/↓").font(.system(size: 10, design: .monospaced))
        }.frame(minHeight: 44).contentShape(Rectangle())
      }.buttonStyle(.plain).disabled(desk.book.jobs.isEmpty).opacity(
        desk.book.jobs.isEmpty ? 0.35 : 1)
      if versions.versions.count > 1 { VersionBrowseChip(model: versions) }
      Spacer(minLength: 4)
      Text("\(text.split(whereSeparator:{$0.isWhitespace}).count) w").font(
        .system(size: 11, weight: .medium, design: .monospaced)
      ).contentTransition(.numericText())
      Menu {
        Text("Click the Orca mark to talk or recall context")
        Text("⌘ D · Continue dictating")
        Text("Return · Stop recording or ask Codex")
        Text("Shift Return · New line")
        Text("Escape · Collapse")
        Text("Tab · Recent history")
        Text("Option ← / → · Text versions")
      } label: {
        Image(systemName: "questionmark.circle").frame(width: 32, height: 32)
      }.accessibilityLabel("Keyboard shortcuts")
      Menu {
        options
      } label: {
        Image(systemName: "square.grid.2x2").frame(width: 32, height: 32)
      }.accessibilityLabel("OrcaVoice options")
    }.menuStyle(.borderlessButton).menuIndicator(.hidden).padding(.horizontal, 14).frame(height: 44)
      .overlay(alignment: .top) { Divider().opacity(0.4) }
  }
  @ViewBuilder var options: some View {
    Button(
      desk.book.folder.isEmpty
        ? "Choose project…"
        : "Project · " + URL(fileURLWithPath: desk.book.folder).lastPathComponent + "…"
    ) { choose() }.disabled(voice.listening || voice.conversation)
    Button(voice.listening ? "Stop recording" : "Continue dictating") { talk() }.disabled(
      attention.answering != nil)
    if voice.conversation { Button("End voice") { voice.stopConversation() } }
    Button("Recent requests") {
      expanded = true
      toggleHistory()
    }
    Toggle("Show footer", isOn: $footer)
    Divider()
    Toggle("Announce blockers", isOn: $attention.alerts)
    Toggle("Listen after alerts • anyone nearby can approve", isOn: $attention.auto).disabled(
      !attention.alerts || voice.wakeEnabled)
    Toggle("Read replies aloud", isOn: $speak)
    Toggle("Allow “Orca send” for read-only requests", isOn: $commands).disabled(voice.listening)
    Button("Stop speaking") {
      voice.stopConversation()
      attention.cancel()
      voice.hush()
    }
    if attention.unavailable { Text("Orca session list unavailable or incomplete") }
    Divider()
    Button("Collapse") { park() }
    Button("Quit Orca Voice") { NSApp.terminate(nil) }.disabled(current != nil)
  }
  @ViewBuilder var tray: some View {
    if !attention.delivery.isEmpty {
      HStack {
        Text(attention.delivery).font(.caption)
        Button {
          attention.delivery = ""
        } label: {
          Image(systemName: "xmark")
        }.buttonStyle(.plain).disabled(attention.sending)
      }
    }
    if let job = blocked, let decision = Decision(job.answer) {
      Text(URL(fileURLWithPath: job.folder).lastPathComponent + " · " + decision.detail)
        .foregroundStyle(Theme.Colors.gold).fixedSize(horizontal: false, vertical: true)
      if attention.answering == job.id {
        if case .edit = decision {
          Text("One workspace write turn · Say “" + (attention.challenge?.phrase ?? "") + "”")
        }
      } else {
        HStack {
          BarButton(inspect ? "Close" : "Review") { inspect.toggle() }
          if case .edit = decision { BarButton("Approve…", style: .primary) { approving = job } }
          BarButton("Reject") {
            attention.finish(job.id, nil)
            inspect = false
          }
          Button {
            attention.ask(job)
          } label: {
            Image(systemName: "mic")
          }.accessibilityLabel("Reply by voice")
        }.disabled(voice.listening || voice.conversation)
        if inspect {
          ScrollView {
            Text(job.folder + "\n" + job.request + "\n" + job.answer).textSelection(.enabled)
            Changes(folder: job.folder)
          }.frame(maxHeight: 150)
        }
      }
    }
    if let agent = attention.agents.first {
      DisclosureGroup("Review in Orca · " + agent.label) {
        Text(agent.lastAssistantMessage ?? "Open the original Orca session to review this request.")
          .lineLimit(4).textSelection(.enabled)
      }.foregroundStyle(Theme.Colors.gold)
    }
    if !voice.notice.isEmpty { Text(voice.notice).foregroundStyle(Theme.Colors.gold) }
    if !desk.warning.isEmpty { Text(desk.warning).foregroundStyle(.red) }
    if showReply && !recent,
      let job = desk.book.jobs.first(where: {
        $0.folder == desk.book.folder && $0.phase == .finished
      })
    {
      Button {
        toggleHistory()
      } label: {
        Text(job.answer).lineLimit(3).multilineTextAlignment(.leading)
      }.buttonStyle(.plain)
    }
  }
  var history: some View {
    ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 0) {
          ForEach(Array(desk.book.jobs.enumerated()), id: \.element.id) { i, job in
            VStack(alignment: .leading, spacing: 4) {
              Button {
                restore(job)
              } label: {
                HStack(alignment: .top, spacing: 10) {
                  Text(job.request).fixedSize(horizontal: false, vertical: true).frame(
                    maxWidth: .infinity, alignment: .leading)
                  Text(job.phase.rawValue).font(.system(size: 10, design: .monospaced))
                }
              }.buttonStyle(.plain).disabled(voice.listening)
              Text(job.folder).font(.caption).foregroundStyle(.secondary)
              if !job.answer.isEmpty { Text(job.answer).textSelection(.enabled) }
              if [.waiting, .running].contains(job.phase) { Button("Stop") { desk.stop(job.id) } }
              DisclosureGroup("Activity") {
                Text(job.log.joined(separator: "\n")).font(.caption.monospaced()).textSelection(
                  .enabled)
                Changes(folder: job.folder)
              }
            }.padding(.horizontal, 6).padding(.vertical, 9).background(
              index == i ? Theme.Colors.leaf.opacity(0.12) : Color.clear,
              in: RoundedRectangle(cornerRadius: 8)
            ).id(i)
          }
        }
      }.frame(height: 220).onChange(of: index) { _, n in proxy.scrollTo(n, anchor: .center) }
    }
  }
}

extension SpeechSubtitleView {
  // Scope recall to this project. Ranking never sends the draft off the Mac.
  var matches: [Job] {
    func words(_ value: String) -> Set<String> {
      Set(
        value.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).filter {
          $0.count > 2
        }.map(String.init))
    }
    let query = words(text)
    let items = desk.book.jobs.filter { $0.folder == desk.book.folder && $0.phase == .finished }
      .prefix(80)
    return items.map { ($0, words($0.request + " " + $0.answer).intersection(query).count) }
      .filter { $0.1 > 0 }.sorted { $0.1 > $1.1 }.prefix(3).map { $0.0 }
  }
  var memoryTray: some View {
    let cards = matches
    return VStack(alignment: .leading, spacing: 10) {
      Divider()
      HStack(spacing: 8) {
        Text("RELEVANT MEMORY").font(.system(size: 10, weight: .semibold, design: .monospaced))
          .foregroundStyle(Theme.Colors.cyan.opacity(0.85))
        Text("from this project").font(.system(size: 11, weight: .medium)).opacity(0.5)
        Spacer()
        Button {
          contextOpen = false
        } label: {
          Image(systemName: "xmark")
        }.accessibilityLabel("Close memory")
      }
      if cards.isEmpty {
        Text("No matching project history").font(.caption).opacity(0.7)
      } else {
        ScrollView {
          VStack(alignment: .leading, spacing: 6) {
            ForEach(cards) { card in
              HStack(alignment: .top, spacing: 8) {
                Button {
                  expandedCard = expandedCard == card.id ? nil : card.id
                } label: {
                  VStack(alignment: .leading, spacing: 4) {
                    Text(card.request).font(.system(size: 12, weight: .medium)).lineLimit(1)
                    Text(card.answer).font(.system(size: 12)).lineLimit(
                      expandedCard == card.id ? nil : 2
                    ).opacity(0.75).fixedSize(horizontal: false, vertical: true)
                  }.frame(maxWidth: .infinity, alignment: .leading)
                }
                Button {
                  append(card.answer)
                  contextOpen = false
                } label: {
                  Image(systemName: "plus")
                }.accessibilityLabel("Append context")
              }.padding(8).background(.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
            }
          }
        }.frame(height: expandedCard == nil ? CGFloat(cards.count * 79) : 240)
      }
    }.buttonStyle(.plain)
  }
}

struct VoicePanel: View {
  @ObservedObject var desk: Desk
  @ObservedObject var voice: Voice
  @ObservedObject var attention: Attention
  var resize: (CGSize) -> Void = { _ in }
  @State private var details = false
  @State var activityOpen = false
  @State var historyOpen = false
  @AppStorage("voiceShowActivity") private var showActivity = true
  @State private var confirmShare = false
  @State private var settings = false
  @AppStorage("voiceCloudContext") private var cloudAllowed = false
  @AppStorage("conversationProvider") private var provider = ConversationMode.preferred
  @AppStorage("showVoiceTranscript") private var transcript = false

  var active: Bool { voice.conversation || voice.listening || attention.answering != nil }
  private var projectName: String {
    desk.book.folder.isEmpty ? "" : URL(fileURLWithPath: desk.book.folder).lastPathComponent
  }
  var status: String {
    if attention.requesting {
      if voice.listening { return "Listening" }
      return voice.muted ? "Needs you · Muted" : "Needs you"
    }
    if let operation = voice.operation { return operation }
    if voice.thinking {
      if voice.session.lastModel == .hosted { return voice.compiling ? "Luna reviewing" : "Thinking with Luna" }
      return "Processing context"
    }
    if voice.speaking { return voice.listening ? "Speaking · Mic on" : "Speaking" }
    if voice.reviewed != nil { return "Confirm" }
    if voice.pending != nil { return "Codex · Mic on" }
    if voice.collecting { return "Taking notes" }
    if attention.sending { return "Sending" }
    if voice.listening { return "Listening" }
    if voice.conversation { return voice.inputID == nil ? "Working" : "Your turn" }
    if voice.wakeReady { return "Say Hey Orca" }
    if voice.paused { return "Resume" }
    if voice.muted { return "Unmute and talk" }
    if !attention.agents.isEmpty { return "Needs you" }
    return "Talk to Orca"
  }
  private var indicator: VoiceOrb.Mode {
    if voice.needsLuna || voice.reviewed != nil || !desk.warning.isEmpty || !voice.notice.isEmpty {
      return .blocked
    }
    if voice.operation != nil || voice.thinking || voice.speaking { return .processing }
    return voice.listening ? .listening : .idle
  }
  var caption: String {
    if !desk.warning.isEmpty { return desk.warning }
    if !voice.notice.isEmpty { return voice.notice }
    if transcript && !voice.partial.isEmpty { return voice.partial }
    if voice.conversation { return voice.cue }
    return ""
  }
  func toggleVoice() {
    if attention.requesting {
      if voice.listening || voice.speaking {
        voice.hush()
        attention.cancel()
      }
      else if let job = desk.book.jobs.first(where: { $0.id == attention.requestedJob }) { attention.ask(job) }
      else if let agent = attention.requestedAgent { attention.readAgent(agent, listen: true) }
      return
    }
    if voice.conversation {
      voice.stopConversation()
      voice.hush()
      return
    }
    if active {
      voice.mute()
      return
    }
    startInput(keyboard: false)
  }
  private func startInput(keyboard: Bool) {
    if provider.usesCloud && !cloudAllowed {
      settings = true
      return
    }
    voice.hush()
    voice.conducting = true
    voice.mode = provider
    voice.continuous = true
    voice.startConversation(desk, keyboard: keyboard)
  }
  private var controls: some View {
    HStack(spacing: 0) {
      Button(action: toggleVoice) {
        HStack(spacing: 9) {
          VoiceOrb(mode: indicator, size: 34)
          if showActivity {
            VStack(alignment: .leading, spacing: 2) {
              Text(status).font(.callout.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.85)
              Text(voice.subject ?? (projectName.isEmpty ? "Orca Voice" : projectName))
                .font(.caption).foregroundStyle(Theme.Colors.textTertiary).lineLimit(1)
            }
          }
          Spacer(minLength: 0)
          VoiceWave(active: voice.listening || voice.speaking || voice.thinking).frame(
            width: showActivity ? 52 : (active ? 78 : 54), height: 30)
          if active {
            Image(systemName: "stop.fill").font(.caption)
          }
        }.padding(.horizontal, 12).frame(height: 52).contentShape(Rectangle())
      }.buttonStyle(.plain)
        .accessibilityLabel(active ? "Stop voice" : status)
        .accessibilityValue(Text(active ? status + ". " + caption : caption))
        .help(
          active
            ? "Stop listening and speaking"
            : provider.usesCloud
              ? "Start continuous conversation. GPT Luna receives transcripts and uses quota."
              : "Start continuous listening with " + provider.rawValue)
      if !active && !attention.requesting {
        Button { startInput(keyboard: true) } label: {
          Image(systemName: "keyboard").frame(width: 32, height: 32)
        }.buttonStyle(.plain).help("Start by typing").accessibilityLabel("Start by typing")
      }
      if !attention.requesting {
        Button {
          historyOpen.toggle()
          if historyOpen { activityOpen = false }
        } label: {
          Image(systemName: historyOpen ? "bubble.left.and.bubble.right.fill" : "bubble.left.and.bubble.right")
            .frame(width: 34, height: 32)
        }.buttonStyle(.plain)
          .help(historyOpen ? "Close conversation" : "Browse conversation and tasks")
          .accessibilityLabel(historyOpen ? "Close conversation" : "Open conversation")
      }
      Button {
        settings = true
      } label: {
        Image(systemName: "slider.horizontal.3").padding(.trailing, 12)
      }
      .buttonStyle(.plain).help("Voice settings, diagnostics and feedback")
      .accessibilityLabel("Voice settings, diagnostics and feedback")
    }
  }
  @ViewBuilder private var shareControl: some View {
    if voice.needsLuna {
      Button {
        confirmShare = true
      } label: {
        Image(systemName: "icloud.and.arrow.up").frame(width: 44, height: 28)
      }
      .popover(isPresented: $confirmShare) {
        Button("Share this topic with Luna once") {
          confirmShare = false
          if voice.needsLuna && !voice.speaking { voice.enableReview(desk) }
        }.padding()
      }
      .help("Share this topic with Luna once")
      .accessibilityLabel("Share this topic with Luna once")
      .disabled(voice.speaking).padding(.bottom, 10)
    }
  }
  var body: some View {
    if details && !attention.requesting {
      SpeechSubtitleView(
        desk: desk, voice: voice, attention: attention, resize: resize,
        backToVoice: { details = false }, expanded: true
      )

      .contextMenu { Button("Back to Orca Voice") { details = false } }
    } else {
      VStack(spacing: 0) {
        controls
        if attention.requesting || voice.conversation {
          SpeechSubtitlePrompt(voice: voice, attention: attention,
            job: desk.book.jobs.first { $0.id == attention.requestedJob },
            agent: attention.requestedAgent, turn: voice.inputID,
            lastInput: desk.interactions.last(where: { $0.role == "user" })?.text)
            .id(voice.inputID?.uuidString ?? attention.requestedJob?.uuidString ?? attention.requestedAgent?.id)
        }
        if showActivity && !attention.requesting {
          SpeechSubtitleActivity(attention: attention, activity: attention.activity,
            voice: voice, project: projectName, expanded: $activityOpen)
        }
        if historyOpen && !attention.requesting {
          SpeechSubtitleHistory(desk: desk, voice: voice, attention: attention)
        }
        shareControl
        if !attention.requesting && !voice.conversation && !historyOpen && (transcript || (showActivity && voice.reviewed != nil)) && !caption.isEmpty {
          Divider().padding(.horizontal, 14)
          Text(caption).font(.system(size: 14)).lineSpacing(3).lineLimit(6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 17).padding(.vertical, 13)
        }
      }
      .frame(width: historyOpen ? 460 : attention.requesting || voice.conversation ? 400 : showActivity ? 360 : (transcript && !caption.isEmpty ? 350 : (active ? 230 : 214)))
      .onChange(of: activityOpen) { _, open in
        if open { historyOpen = false }
      }
      .foregroundStyle(Theme.Colors.textPrimary)
      .background(Theme.Colors.surface)
      .clipShape(RoundedRectangle(cornerRadius: 24))
      .overlay(RoundedRectangle(cornerRadius: 24).strokeBorder(.white.opacity(0.16)))
      .overlay(alignment: .top) { WindowDragHandle().frame(width: 70, height: 8) }
      .fixedSize()
      .popover(isPresented: $settings) {
        VoiceSettingsView(
          voice: voice, desk: desk, speaker: voice.speaker, session: voice.session,
          provider: $provider)
      }
      .contextMenu {
        Button("Voice Settings…") { settings = true }
        Toggle("Show activity", isOn: $showActivity)
        Toggle("Live transcript", isOn: $transcript)
        if voice.pending != nil {
          Button("Cancel Codex task") { voice.cancelWork() }
        }
        if active { Button("Mute microphone and end voice") { voice.mute() } }
        if !desk.book.jobs.isEmpty {
          let completed = desk.book.jobs.filter { $0.phase == .finished }.count
          let tokens = desk.book.jobs.compactMap(\.tokens).reduce(0, +)
          Text("Codex · \(completed) done · \(tokens) reported tokens")
        }
        if voice.muted { Button("Resume spoken alerts") { voice.resumeAlerts() } }
        Toggle("Unmute and listen for “Hey Orca” or “Orca”", isOn: $voice.wakeEnabled)
        if voice.wakeEnabled && !voice.muted && !active {
          Button("Mute microphone") { voice.mute() }
        }
        Toggle("Announce blockers", isOn: $attention.alerts)
        Toggle("Listen after alerts • anyone nearby can approve", isOn: $attention.auto)
          .disabled(!attention.alerts || voice.wakeEnabled)
        Button("History and manual controls") {
          voice.conducting = false
          details = true
        }.disabled(active)
        Button("Quit Orca Voice") {
          voice.stopConversation()
          NSApp.terminate(nil)
        }
        .disabled(attention.sending || desk.book.jobs.contains { $0.phase == .running })
      }
      .background(
        GeometryReader { proxy in
          Color.clear.onChange(of: proxy.size, initial: true) { _, value in
            DispatchQueue.main.async { resize(value) }
          }
        }
      )
      .onAppear {
        desk.finished = { job in _ = voice.continueConversation(job, desk) }
      }
    }
  }
}
