import AVFoundation
import ServiceManagement
import SwiftUI

struct VoiceSettingsView: View {
  @ObservedObject var voice: Voice
  @ObservedObject var desk: Desk
  @ObservedObject var speaker: NativeSpeech
  @ObservedObject var session: VoiceSession
  @StateObject private var trial = ModelTrial()
  @Binding var provider: ConversationMode
  @State private var voices = [NativeVoice]()
  @State private var tab = 0
  @State private var advanced = false
  @State private var allVoices = false
  @State private var signedIn = false
  @AppStorage("hybridLimit") private var limit = 1
  @AppStorage("voiceCloudContext") private var cloudAllowed = false
  @State private var search = ""
  @State private var quality = ""
  @State private var favoritesOnly = false
  @State private var compare = [NativeVoice]()
  @State private var sample = 0
  @State private var custom = ""
  @State private var category = "Latency"
  @State private var comment = ""
  @State private var deleting = false
  @State private var deletingSession = false
  @State private var login = SMAppService.mainApp.status == .enabled
  @State private var error = ""
  @AppStorage("speechVoice") private var identifier = ""
  @AppStorage("speechRate") private var rate = 0.5
  @AppStorage("speechVolume") private var volume = 1.0
  @AppStorage("voiceStyle") private var style = "Balanced"
  @AppStorage("voiceShortReplies") private var short = false
  @AppStorage("voiceOnset") private var onset = 3
  @AppStorage("voicePause") private var pause = 0
  @AppStorage("voiceSessionMinutes") private var minutes = 0
  @AppStorage("voiceWake") private var wake = false
  @AppStorage("voiceArchive") private var archive = true
  @AppStorage("voiceRetention") private var days = 0
  @AppStorage("voiceFallback") private var fallback = "Keep draft"
  @AppStorage("voiceFavorites") private var favorites = Data()
  @AppStorage("voiceRatings") private var ratings = Data()
  private let examples = [
    "Good morning. I've reviewed your projects, and everything is running smoothly. Would you like to continue where we left off, or work on something new today?",
    "Shall we continue?",
    "Let's take this one step at a time. First, we'll review yesterday’s decisions. Then we can choose the next experiment. We have room to change direction, so feel free to interrupt if I’ve missed something important. What would you like to explore first?",
    "Good morning. 早上好，今天想聊什么？ 早晨，今日想傾啲咩？ Bonjour, comment allez-vous ?",
    "Check the SwiftUI view, run pnpm test, and review the JSON response from localhost port 8080. Does getUserID return nil?",
  ]
  private var text: String { sample == examples.count ? custom : examples[sample] }
  private var stars: Set<String> {
    (try? JSONDecoder().decode(Set<String>.self, from: favorites)) ?? []
  }
  private var scores: [String: Int] {
    (try? JSONDecoder().decode([String: Int].self, from: ratings)) ?? [:]
  }
  private var locked: Bool { voice.conversation || voice.listening }
  private var filtered: [NativeVoice] {
    let liked = stars
    return voices.filter { v in
      (quality.isEmpty || quality == v.quality)
        && (!favoritesOnly || liked.contains(v.id))
        && (search.isEmpty
          || "\(v.name) \(v.language) \(v.id)".localizedCaseInsensitiveContains(search))
    }
  }
  private func refresh() {
    Task { voices = await Task.detached { NativeVoice.discover() }.value }
  }
  private func filter(
    _ label: String, _ key: KeyPath<NativeVoice, String>, _ selection: Binding<String>
  ) -> some View {
    Picker(label, selection: selection) {
      Text(label).tag("")
      ForEach(Set(voices.map { $0[keyPath: key] }).sorted(), id: \.self) { value in
        Text(value).tag(value)
      }
    }.labelsHidden().accessibilityLabel(label)
  }
  private func play(_ queue: [NativeVoice], check: Bool = false, scriptOverride: String? = nil) {
    let script = scriptOverride ?? text
    let prefs = SpeechSettings(
      rate: Float(rate), volume: Float(volume))
    func next(_ i: Int) {
      guard i < queue.count, !locked else { return }
      var p = prefs
      p.identifier = queue[i].id
      speaker.speak(p.utterance(script), settings: p, check: check) { ok in
        if ok { next(i + 1) }
      }
    }
    next(0)
  }
  private func row(_ v: NativeVoice) -> some View {
    HStack {
      Button {
        var set = stars
        if !set.insert(v.id).inserted { set.remove(v.id) }
        favorites = (try? JSONEncoder().encode(set)) ?? favorites
      } label: {
        Image(systemName: stars.contains(v.id) ? "star.fill" : "star")
      }.help("Favorite")
      VStack(alignment: .leading) {
        Text(v.name).fontWeight(.medium)
        Text("\(v.language) · \(v.quality) · \(speaker.results[v.id] ?? "Untested")")
          .font(.caption).foregroundStyle(.secondary)
      }.help(v.id)
      Spacer()
      Picker(
        "Rating",
        selection: Binding(
          get: { scores[v.id] ?? 0 },
          set: { score in
            var values = scores
            values[v.id] = score
            ratings = (try? JSONEncoder().encode(values)) ?? ratings
          })
      ) {
        ForEach(0...5, id: \.self) { n in Text(n == 0 ? "Rate" : "\(n)/5").tag(n) }
      }.labelsHidden().frame(width: 70)
      Button(compare.contains(v) ? "Remove" : "Compare") {
        if compare.contains(v) { compare.removeAll { $0.id == v.id } } else { compare.append(v) }
      }
      Button("Play") { play([v]) }.disabled(locked || text.isEmpty)
      Button("Test") { play([v], check: true, scriptOverride: examples[0]) }.disabled(
        locked || volume == 0)
      Button(identifier == v.id ? "Selected" : "Use") {
        identifier = v.id
      }.disabled(locked || identifier == v.id)
    }.buttonStyle(.bordered).controlSize(.small)
  }
  private var shortlist: [NativeVoice] {
    let choices = voices.filter { v in
      search.isEmpty || "\(v.name) \(v.language)".localizedCaseInsensitiveContains(search)
    }
    let liked = stars
    func rank(_ v: NativeVoice) -> Int {
      if v.id == identifier { return 0 }
      if liked.contains(v.id) { return 1 }
      return 2
    }
    let sorted = choices.sorted { rank($0) < rank($1) }
    return allVoices || !search.isEmpty ? sorted : Array(sorted.prefix(4))
  }
  private var simple: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text("US English voices").font(.headline)
        Spacer()
        if speaker.active && !locked { Button("Stop") { speaker.stop() } }
      }
      if voices.count > 4 || !search.isEmpty {
        TextField("Find a voice", text: $search)
      }
      ScrollView {
        LazyVStack(spacing: 10) {
          ForEach(shortlist) { v in
            HStack {
              VStack(alignment: .leading) {
                Text(v.name.components(separatedBy: " (").first ?? v.name).fontWeight(.medium)
                Text("English (US) · \(v.quality)")
                  .font(.caption).foregroundStyle(.secondary)
              }
              Spacer()
              Button("Listen") {
                sample = 0
                play([v], scriptOverride: examples[0])
              }.accessibilityLabel("Listen to " + v.name)
              Button(identifier == v.id ? "Selected" : "Use") {
                identifier = v.id
              }.frame(minWidth: 68).disabled(identifier == v.id)
            }.disabled(locked)
            Divider()
          }
          if search.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
              Text(voices.isEmpty ? "Download a voice to hear replies" : "Add more voices")
                .fontWeight(.medium)
              Text("In System Settings → Accessibility → Read & Speak, click ⓘ beside System voice and choose English (US).")
              Text("Look for Ava or Zoe (Premium), or Nathan, Evan, Allison or Tom (Enhanced).")
                .foregroundStyle(.secondary)
              Button("Refresh voices") { refresh() }
            }.font(.callout).fixedSize(horizontal: false, vertical: true)
              .frame(maxWidth: .infinity, alignment: .leading)
          } else if shortlist.isEmpty {
            Text("No installed voices match.").foregroundStyle(.secondary)
          }
        }.padding(.horizontal, 4)
      }
      if voices.count > 4 && !allVoices && search.isEmpty { Button("All voices") { allVoices = true } }
      if locked {
        Text("Stop listening to change your voice.").font(.caption)
      } else if speaker.status.contains("Failed") || speaker.status.contains("Fallback") {
        Text("This voice didn’t work. Try another one.").font(.caption)
      }
      Divider()
      Picker("Conversation", selection: $provider) {
        Text("Automatic").tag(ConversationMode.preferred)
        if ConversationMode.appleAvailable { Text("Just listen").tag(ConversationMode.capture) }
        if provider != .capture && provider != ConversationMode.preferred {
          Text(provider.rawValue).tag(provider)
        }
      }.disabled(locked)
      Text(
        provider.usesCloud
          ? "Cloud chat is enabled. Change it in Advanced."
          : ConversationMode.appleAvailable && provider == .apple
            ? "Talk on this Mac. Luna prepares the final brief and suggests who should receive it. You approve each send."
            : "Orca takes notes quietly. Ask for a review when you’re ready."
      )
      .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
  }
  private var speech: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        TextField("Search voices or identifiers", text: $search)
        filter("Quality", \.quality, $quality)
        Toggle("Favorites", isOn: $favoritesOnly)
      }
      HStack {
        Text(
          voices.contains { $0.id == identifier } ? identifier : "Automatic · US English"
        ).lineLimit(1)
        Spacer()
        Button("Automatic") {
          identifier = ""
        }.disabled(locked)
        Button("Refresh") { refresh() }
      }
      Text(
        "US English only. Download Premium or Enhanced voices in Accessibility → Read & Speak."
      ).font(.caption).foregroundStyle(.secondary)
      ScrollView {
        LazyVStack(spacing: 8) {
          ForEach(filtered) { v in
            row(v)
            Divider()
          }
        }.padding(8)
      }.background(Color(nsColor: .textBackgroundColor))
      Picker("Preview", selection: $sample) {
        ForEach(
          Array(["Standard", "Short", "Long", "Languages", "Code", "Custom"].enumerated()),
          id: \.offset
        ) { i, title in Text(title).tag(i) }
      }.pickerStyle(.segmented)
      if sample == examples.count {
        TextField("Preview text", text: $custom, axis: .vertical).lineLimit(1...3)
      }
      HStack {
        Slider(value: $rate, in: 0.35...0.65) { Text("Rate \(Int(rate*200))%") }
        Slider(value: $volume, in: 0...1) { Text("Volume \(Int(volume*100))%") }
      }
      HStack {
        Button("Stop") { speaker.stop() }.disabled(!speaker.active || locked)
        Button("Replay selection") {
          if let v = voices.first(where: { $0.id == identifier }) { play([v]) }
        }
        .disabled(locked || text.isEmpty || !voices.contains { $0.id == identifier })
        Button("Play comparison (\(compare.count))") { play(compare) }.disabled(
          locked || compare.count < 2 || text.isEmpty)
        Button("Clear") { compare = [] }
      }
      Text(compare.map(\.name).joined(separator: " → ")).lineLimit(1).font(.caption)
      Text(locked ? "End listening to preview voices." : speaker.status).lineLimit(2).font(.caption)
    }.padding()
  }
  private var intelligence: some View {
    Form {
      Toggle(
        "Allow Luna to review shared topic history without asking each time. Uses ChatGPT quota.",
        isOn: $cloudAllowed
      )
      .onChange(of: cloudAllowed) { if !cloudAllowed && provider.usesCloud { provider = .capture } }
      Picker("Conversation", selection: $provider) {
        Text("Automatic · Apple + Luna").tag(ConversationMode.hybrid).disabled(
          !cloudAllowed || !signedIn || !ConversationMode.appleAvailable)
        Text("Collect thoughts · no model").tag(ConversationMode.capture)
        Text("Apple Intelligence · on device").tag(ConversationMode.apple).disabled(
          !ConversationMode.appleAvailable)
        Text("Qwen 3 4B · local Ollama").tag(ConversationMode.local)
        Text("GPT Luna · cloud · ChatGPT quota").tag(ConversationMode.hosted).disabled(
          !cloudAllowed || !signedIn)
      }
      Picker("Luna calls per session outside Luna-only mode", selection: $limit) {
        ForEach([0, 1, 2, 5, 10], id: \.self) { n in Text(String(n)).tag(n) }
      }
      Text(
        "Automatic keeps everyday chat local. One call starts one Luna request, even if interrupted. At the limit, chat stays local and final review waits. Luna-only mode and approved Codex jobs are separate."
      ).font(.caption)
      Picker("On failure", selection: $fallback) {
        Text("Keep draft").tag("Keep draft")
        Text("Retry with Apple on device").tag("Apple")
      }
      Picker("Response style", selection: $style) {
        ForEach(["Concise", "Balanced", "Detailed", "Listening-only", "Proactive"], id: \.self) {
          Text($0)
        }
      }
      Toggle("Speak the first sentence and keep the full reply in Diagnostics", isOn: $short)
      Text(
        "Compare eight synthetic turns per check. Tests include corrections, summary, hypothetical speech and a brief. No work is dispatched."
      )
      ForEach([ConversationMode.apple, .local, .hosted, .hybrid], id: \.self) { mode in
        VStack(alignment: .leading) {
          HStack {
            Text(mode.rawValue).bold()
            Spacer()
            Button(
              mode == .hybrid
                ? "Test · up to \(min(limit,8)) cloud calls"
                : mode.usesCloud ? "Test · 8 cloud calls" : "Test on Mac"
            ) { trial.run(mode, limit: limit) }
            .disabled(
              trial.running != nil || (mode.usesCloud && !signedIn)
                || ((mode == .apple || mode == .hybrid) && !ConversationMode.appleAvailable))
          }
          Text(info(mode)).font(.caption).foregroundStyle(.secondary)
          if let report = trial.reports[mode] {
            Text(report).font(.caption).textSelection(.enabled)
          }
        }
      }
      if trial.running != nil { Button("Cancel test") { trial.stop() } }
    }.formStyle(.grouped).disabled(locked)
  }
  private func info(_ mode: ConversationMode) -> String {
    if mode == .apple {
      return
        "\(ConversationMode.appleStatus) · local, no API fee · structured stream · 4,096 tokens"
    }
    if mode.usesCloud && !signedIn {
      return "ChatGPT sign-in unavailable. API key billing disabled."
    }
    if mode == .hybrid {
      return
        "Local dialogue · Luna for final review and explicit requests when budget allows · ChatGPT quota"
    }
    let name = mode == .local ? "ollama" : "codex"
    let found = ["/usr/local/bin/", "/opt/homebrew/bin/"].contains {
      FileManager.default.isExecutableFile(atPath: $0 + name)
    }
    let detail =
      mode == .local
      ? "Local · requires qwen3:4b · no API fee · structured batch · 8,192 tokens"
      : "Cloud · requires ChatGPT sign-in · uses quota · structured batch · provider context limit. No API key billing integration."
    return detail + (found ? " · CLI found, test readiness" : " · CLI missing")
  }
  private var diagnostics: some View {
    Form {
      Section("Session") {
        Text(
          "\(voice.stateLabel) · \(session.turns) turns · \(session.cloud) hosted attempts · \(voice.mode.rawValue)"
        )
        Text(session.routing)
        Text(
          "Context input · \(session.context) characters · \(session.dispatches) dispatches · \(session.usageReport) · no separate API charge, quota value unknown"
        )
        Text(
          "Mic · \(VoiceSession.device(input:true))    Output · \(VoiceSession.device(input:false))"
        )
        Text("STT · \(session.stt)    Selected · \(identifier.isEmpty ? "Automatic" : identifier)")
        Text(speaker.status)
        if !voice.notice.isEmpty { Text(voice.notice) }
        Text(
          "Draft · \(VoiceBrief.lines(desk.book.draft).count) entries · \(desk.book.draft.count) characters · \(desk.book.jobs.filter { $0.phase == .running || $0.phase == .waiting }.count) active jobs"
        )
        Text(session.latency)
        Text(
          session.metrics.keys.sorted().map { "\($0) \(session.metrics[$0] ?? 0) ms" }.joined(
            separator: " · "))
        if !session.lastReply.isEmpty {
          DisclosureGroup("Full reply") { Text(session.lastReply).textSelection(.enabled) }
        }
        DisclosureGroup("Timeline") {
          Text(session.timeline.joined(separator: "\n")).textSelection(.enabled)
        }
        Button("Copy timing report without content") { copy(session.report) }
      }
      Section("Feedback · stored locally") {
        Picker("Category", selection: $category) {
          ForEach(SpokenControl.feedback.values.sorted(), id: \.self) { Text($0) }
        }
        TextField("Optional comment", text: $comment)
        HStack {
          Button("Save feedback") {
            session.add(
              category, comment: comment, mode: session.lastModel ?? voice.mode,
              actual: speaker.actual)
            comment = ""
          }
          Button("Copy improvement task for Codex") { copy(session.improvement) }
        }
        ForEach($session.feedback) { $item in
          DisclosureGroup("\(item.date.formatted()) · \(item.category) · turn \(item.turn)") {
            Text(
              [
                item.model, item.voice, item.configuration, item.comment,
                String(describing: item.timings),
              ].joined(separator: "\n"))
            Toggle("Resolved", isOn: $item.resolved).onChange(of: item.resolved) { session.save() }
          }
        }
      }
    }.formStyle(.grouped)
  }
  private func copy(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
  }
  private var listening: some View {
    Form {
      Section("Hands-free wake") {
        Toggle("Unmute and listen for “Hey Orca” or “Orca” while idle", isOn: $voice.wakeEnabled)
        if voice.wakeEnabled {
          Text(voice.muted ? "Muted" : voice.wakeStatus).font(.callout.weight(.medium))
          if voice.muted { Button("Resume wake listening") { voice.resumeAlerts() } }
        }
        Text("Uses the microphone and on-device English recognition. Idle audio and text are discarded. Anyone nearby can wake Orca. Wait for the prompt before answering. Control–Option–M mutes listening.")
      }
      Section("Applies on next start · local microphone") {
        Picker("Interruption sensitivity", selection: $onset) {
          Text("High").tag(2)
          Text("Balanced").tag(3)
          Text("Low").tag(5)
        }
        Picker("Pause before responding", selection: $pause) {
          Text("Adaptive").tag(0)
          ForEach([500, 750, 1100], id: \.self) { Text("\($0) ms").tag($0) }
        }
        Picker("Listening limit", selection: $minutes) {
          Text("Until stopped").tag(0)
          ForEach([5, 15, 30, 60], id: \.self) { Text("\($0) minutes").tag($0) }
        }
        Toggle("Require “Orca” at the start of each turn except stop or mute", isOn: $wake)
        Text("Press Control–Option–M to mute Orca from any app.")
        Text(
          "The microphone and local transcription stay on during a session. TDT v3 supports English and 24 European languages. No Mandarin or Cantonese recognition with this model."
        )
      }
      Section("Privacy") {
        Toggle("Archive conversational transcripts locally", isOn: $archive)
        Picker("Transcript retention", selection: $days) {
          Text("Keep").tag(0)
          ForEach([1, 7, 30, 90], id: \.self) { Text("\($0) days").tag($0) }
        }
        Text(
          "Drafts, rolling summaries, feedback and authorization records are separate. Hosted chat sends conversation context. Approved work can send the reviewed brief to Codex."
        )
        Button("Delete last session transcript…", role: .destructive) { deletingSession = true }
          .disabled(session.timeline.isEmpty)
          .confirmationDialog("Remove this session’s transcript?", isPresented: $deletingSession) {
            Button("Delete transcript", role: .destructive) {
              desk.pruneArchive(session: session.session)
            }
          }
        Button("Delete archived transcripts…", role: .destructive) { deleting = true }
          .confirmationDialog(
            "Delete all archived conversation transcripts?", isPresented: $deleting
          ) {
            Button("Delete transcripts", role: .destructive) { desk.pruneArchive(delete: true) }
          }
      }
      Toggle("Launch at login", isOn: $login).onChange(of: login) {
        do {
          if login {
            try SMAppService.mainApp.register()
          } else {
            try SMAppService.mainApp.unregister()
          }
        } catch { self.error = error.localizedDescription }
      }
      Text(error)
    }.formStyle(.grouped).disabled(locked)
  }
  var body: some View {
    VStack {
      if !advanced {
        simple
      } else {
        Picker("Settings", selection: $tab) {
          Text("Voice").tag(0)
          Text("Intelligence").tag(1)
          Text("Listening & Privacy").tag(2)
          Text("Memory").tag(4)
          Text("Diagnostics & Feedback").tag(3)
        }.pickerStyle(.segmented).labelsHidden()
        switch tab {
        case 1: intelligence
        case 2: listening
        case 3: diagnostics
        case 4: CodexMemorySettings(folder: desk.book.folder)
          .id(desk.book.folder).disabled(locked || desk.book.jobs.contains { [.running, .waiting].contains($0.phase) })
        default: speech
        }
      }
      HStack {
        Button(advanced ? "Back" : "Advanced") { advanced.toggle() }
        Spacer()
        if locked { Button("Mute microphone") { voice.mute() } }
      }
    }.padding().frame(width: advanced ? 740 : 410, height: advanced ? 560 : allVoices ? 540 : 470)
      .background(Color(nsColor: .windowBackgroundColor))
      .onAppear { refresh() }
      .onReceive(NotificationCenter.default.publisher(
        for: AVSpeechSynthesizer.availableVoicesDidChangeNotification)
      ) { _ in refresh() }
      .task { signedIn = await Task.detached { ConversationEngine.subscriptionCLI() != nil }.value }
      .onDisappear {
        trial.stop()
        if !locked { speaker.stop() }
      }
  }
}
