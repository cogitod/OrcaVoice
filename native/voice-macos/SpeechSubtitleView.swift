import AppKit
// BreathFlow floating bar, adapted for OrcaVoice. Copyright 2026 Cogito Innovation.
import SwiftUI

struct SpeechSubtitleView: View {
  @ObservedObject var desk: Desk
  @ObservedObject var voice: Voice
  @ObservedObject var attention: Attention
  var resize: (CGSize) -> Void = { _ in }
  @StateObject var versions = Versions()
  @State var expanded = false
  @State var recent = false
  @State var contextOpen = false
  @State var expandedCard: UUID?
  @State var index = 0
  @State var focused = false
  @State var selection = NSRange(location: 0, length: 0)
  @State var measured: CGFloat = 46
  @State var confirm = false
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
    voice.listening ? "LISTENING" : waiting ? "NEEDS INPUT" : current != nil ? "WORKING" : "READY"
  }
  var tint: Color {
    voice.listening
      ? Theme.Colors.leaf
      : waiting
        ? Theme.Colors.gold : current != nil ? Theme.Colors.cyan : Theme.Colors.textSecondary
  }
  var canSend: Bool {
    !voice.listening && attention.answering == nil
      && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }
  var body: some View {
    ZStack(alignment: .topLeading) {
      if expanded {
        VStack(spacing: 0) {
          header
          HStack(alignment: .top, spacing: 12) {
            Color.clear.frame(width: 36, height: 36)
            VStack(alignment: .leading, spacing: 5) {
              ZStack(alignment: .topLeading) {
                if text.isEmpty {
                  Text(voice.listening ? "Listening…" : "Click the orb to speak, or type here")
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
                    if voice.listening && attention.answering == nil { voice.end() }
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
        .frame(width: 620)
        .background(
          LinearGradient(
            colors: [Theme.Colors.textSecondary.opacity(0.08), .clear], startPoint: .top,
            endPoint: .bottom)
        )
        .background(Theme.Colors.background.opacity(0.95))
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(
          RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(
            voice.listening ? Theme.Colors.gold.opacity(0.28) : Theme.Colors.leaf.opacity(0.18))
        )
        .overlay(alignment: .top) {
          ZStack {
            Image(systemName: "line.3.horizontal").font(.system(size: 10)).opacity(0.5)
            WindowDragHandle()
          }.frame(width: 36, height: 16)
        }
        .transition(.opacity)
      } else {
        Color.clear.frame(width: 44, height: 44)
      }
    }
    .overlay(alignment: .topLeading) {
      Button(action: orbTap) { VoiceOrb(mode: mode, size: 36).contentShape(Circle()) }
        .buttonStyle(PressScaleStyle()).frame(width: 44, height: 44).opacity(
          expanded || waiting ? 1 : 0.72
        )
        .offset(x: expanded ? 12 : 0, y: expanded ? 38 : 0)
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
    .onChange(of: desk.book.folder) { _, _ in reset() }
    .onChange(of: voice.listening) { _, listening in
      if listening { expanded = true } else if !hovering { schedulePark() }
    }
    .onChange(of: attention.answering) { _, id in if id != nil { expanded = true } }
    .onChange(of: waiting) { _, new in if new { expanded = true } }
    .alert("Allow local changes?", isPresented: $confirm) {
      Button("Cancel", role: .cancel) {}
      Button("Run once") { submit(true) }
    } message: {
      Text(
        "Codex can run commands and change files in \(desk.book.folder). Use an isolated checkout. Stopping won’t undo changes.\n\n\(desk.book.draft)"
      )
    }
  }
  var header: some View {
    HStack(spacing: 6) {
      ZStack(alignment: .leading) {
        WindowDragHandle()
        StatePill(label: state, dot: tint, active: voice.listening || current != nil).padding(
          .leading, 12
        ).allowsHitTesting(false)
      }.frame(maxWidth: .infinity)
      if attention.answering != nil {
        BarButton("Cancel", style: .stop) { attention.cancel() }
      } else if voice.listening {
        BarButton("Stop ↵", style: .stop) { voice.end() }
      } else {
        if let current { BarButton("Stop", style: .stop) { desk.stop(current.id) } }
        if desk.book.folder.isEmpty {
          BarButton("Project…") { choose() }
        } else {
          BarButton("Edit…") { confirm = true }.disabled(!canSend).opacity(canSend ? 1 : 0.5)
        }
        BarButton("Ask ↵", style: .primary) { submit(false) }.disabled(!canSend).opacity(
          canSend ? 1 : 0.5
        ).help("Send to Codex read-only")
      }
    }.padding(.trailing, 14).frame(height: 32).overlay(alignment: .bottom) {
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
        Text("Click the orb to talk or recall context")
        Text("⌘ D · Continue dictating")
        Text("Return · Stop recording or ask Codex")
        Text("Shift Return · New line")
        Text("Escape · Park to orb")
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
    ) { choose() }.disabled(voice.listening)
    Button(voice.listening ? "Stop recording" : "Continue dictating") { talk() }.disabled(
      attention.answering != nil)
    Button("Recent requests") {
      expanded = true
      toggleHistory()
    }
    Toggle("Show footer", isOn: $footer)
    Divider()
    Toggle("Announce blockers", isOn: $attention.alerts)
    Toggle("Listen after alerts • anyone nearby can approve", isOn: $attention.auto).disabled(
      !attention.alerts)
    Toggle("Read replies aloud", isOn: $speak)
    Toggle("Allow “Orca send” for read-only requests", isOn: $commands).disabled(voice.listening)
    Button("Stop speaking") {
      attention.cancel()
      voice.hush()
    }
    if attention.unavailable { Text("Orca session list unavailable or incomplete") }
    Divider()
    Button("Park orb") { park() }
    Button("Quit Orca Voice") { NSApp.terminate(nil) }.disabled(current != nil)
  }
  @ViewBuilder var tray: some View {
    if let job = blocked, let decision = Decision(job.answer) {
      Text(URL(fileURLWithPath: job.folder).lastPathComponent + " · " + decision.detail)
        .foregroundStyle(Theme.Colors.gold).fixedSize(horizontal: false, vertical: true)
      if attention.answering == job.id {
        if case .edit = decision {
          Text("One workspace write turn · Say “" + (attention.challenge?.phrase ?? "") + "”")
        }
      } else {
        HStack {
          BarButton("Reply by voice", style: .primary) { attention.ask(job) }
          BarButton("Decline") { attention.finish(job.id, nil) }
        }.disabled(voice.listening)
      }
    }
    if let agent = attention.agents.first {
      Text("Open in Orca · " + agent.label).foregroundStyle(Theme.Colors.gold)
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
