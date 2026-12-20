import AVFoundation
import Speech

final class Voice: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
  @Published private(set) var conversation = false
  let conversationEngine = ConversationEngine()
  @Published var continuous = false
  @Published var mode: ConversationMode = .capture
  @Published private(set) var thinking = false
  private(set) var compiled = ""
  private var effort: WorkEffort = .medium
  private var pending: UUID?
  private var project = ""
  typealias Dialogue = (String, @escaping (String) -> Void) -> Void
  private let dialogue: Dialogue?
  weak var attention: Attention?
  @Published private(set) var target: AgentFeed.Agent?
  @Published private(set) var reviewed: String?
  @Published private(set) var cue = ""
  private var choices: [AgentFeed.Agent] = []
  private var page = 0
  private var turn = UUID()
  private var updates: [String] = []
  private var capturing = false
  @Published private(set) var waitingForChat = false
  private var waitTimer: Timer?

  private func resumeChat() {
    waitTimer?.invalidate()
    waitingForChat = false
  }

  private func track(_ job: Job, _ desk: Desk) {
    pending = job.id
    if job.phase != .running && job.phase != .waiting {
      _ = continueConversation(job, desk)
    }
  }

  init(dialogue: Dialogue? = nil) {
    self.dialogue = dialogue
    super.init()
  }
  func startConversation(_ desk: Desk) {
    guard !busy, !conversation, attention?.sending != true else { return }
    project = desk.book.folder
    conversation = true
    nextTurn(
      "Say Orca bots to choose a chat, or dictate your thoughts. Say Orca review when ready.", desk)
  }
  func stopConversation() {
    guard conversation else { return }
    resumeChat()
    conversationEngine.cancel()
    thinking = false
    compiled = ""
    effort = .medium
    conversation = false
    pending = nil
    target = nil
    reviewed = nil
    choices = []
    updates = []
    cue = ""
    turn = UUID()
    hush()
  }
  func continueConversation(_ job: Job, _ desk: Desk) -> Bool {
    guard conversation, job.id == pending else { return false }
    pending = nil
    guard desk.book.folder == project else {
      stopConversation()
      return false
    }
    if job.phase == .blocked {
      decide(job, desk)
    } else if mode != .capture {
      let report =
        "Status: " + job.phase.rawValue + "\nRequest: " + VoiceBrief.compact(job.request, 900)
        + "\nResult: " + VoiceBrief.compact(job.answer, 2600) + "\nActivity: "
        + VoiceBrief.compact(job.log.suffix(6).joined(separator: "\n"), 500)
      infer(.report, desk, report: report)
    } else {
      nextTurn(
        job.phase == .finished ? VoiceBrief.compact(job.answer, 400) : job.phase.rawValue, desk)
    }
    return true
  }

  private func decide(_ job: Job, _ desk: Desk) {
    guard let decision = Decision(job.answer) else {
      stopConversation()
      return
    }
    let ticket = Challenge(id: job.id)
    var question = URL(fileURLWithPath: job.folder).lastPathComponent + ". " + decision.detail
    switch decision {
    case .edit:
      question += " Allow one workspace write turn? Say " + ticket.phrase
    case .question:
      question += " Speak a read only answer"
    }
    listen(question + ", or say Orca reject or end voice.", desk) { [weak self] words, command in
      guard let self else { return }
      if ["stop", "cancel"].contains(command) {
        self.stopConversation()
        return
      }
      let reject = ["orca reject", "deny", "reject"].contains(command)
      guard desk.resolve(job.id, reply: reject ? nil : words, approval: ticket) else {
        self.nextTurn("No change. Say Orca reply to try again.", desk)
        return
      }
      if reject {
        self.nextTurn("Rejected.", desk)
      } else {
        if let next = desk.book.jobs.first { self.track(next, desk) }
      }
    }
    capturing = false
  }

  func observe(_ feed: AgentFeed, _ desk: Desk, announced: (String) -> Void) {
    guard conversation else { return }
    for agent in feed.blocked
    where attention?.alerts == true
      && attention?.agents.contains(where: { $0.id == agent.id }) != true
    {
      updates.append(agent.label + " needs you. Review in Orca.")
      announced(agent.id)
    }
    if let old = target,
      let fresh = feed.result.agents.first(where: {
        $0.id == old.id && $0.orcaSessionId == old.orcaSessionId && $0.workspace == old.workspace
          && $0.title == old.title && $0.repo == old.repo
      })
    {
      if fresh.state == "done", let message = fresh.lastAssistantMessage,
        message != old.lastAssistantMessage || old.state == "working"
      {
        updates.append(fresh.label + ". " + VoiceBrief.compact(message, 380))
      }
      target = fresh
    }
    if waitingForChat && !updates.isEmpty {
      resumeChat()
      nextTurn("", desk)
      return
    }
    if !thinking && capturing && listening && partial.isEmpty && !updates.isEmpty && reviewed == nil
    {
      cancelReply()
      nextTurn("", desk)
    }
  }

  private func listen(_ spoken: String, _ desk: Desk, receive: @escaping (String, String) -> Void) {
    let token = UUID()
    turn = token
    cue = spoken
    capturing = reviewed == nil && pending == nil
    let ask: Dialogue = dialogue ?? self.prompt
    ask(spoken) { [weak self] words in
      guard let self, self.conversation, self.turn == token else { return }
      self.turn = UUID()
      self.capturing = false
      let command = words.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " .!?"))
      guard
        !["", "end voice", "orca stop", "stop listening", "end conversation"].contains(command),
        self.project == desk.book.folder
      else {
        self.stopConversation()
        return
      }
      if ["cancel", "stop", "orca cancel"].contains(command) {
        self.stopConversation()
        return
      }
      guard desk.record("user", words, target: self.target?.orcaSessionId) else {
        self.stopConversation()
        return
      }
      receive(words, command)
    }
  }

  private func nextTurn(_ spoken: String, _ desk: Desk) {
    let message = (updates + [spoken]).filter { !$0.isEmpty }.joined(separator: " ")
    updates = []
    listen(message, desk) { [weak self] words, command in
      self?.handle(words, command, desk)
    }
  }

  private func list(_ desk: Desk) {
    let names = choices.dropFirst(page).prefix(5).enumerated().map {
      "\($0.offset + 1). \($0.element.name)"
    }
    nextTurn(
      names.isEmpty
        ? "No available local chats."
        : names.joined(separator: ". ") + ". Say Orca one through five, or Orca next.", desk)
  }

  private func handle(_ words: String, _ command: String, _ desk: Desk) {
    let raw = desk.book.draft
    let snapshot = reviewed
    reviewed = nil
    switch command {
    case "stop", "cancel": stopConversation()
    case "orca bots":
      guard let attention, !attention.unavailable else {
        nextTurn("Session list unavailable. Try again.", desk)
        return
      }
      choices = attention.sessions.filter(\.canMessage)
      page = 0
      list(desk)
    case "orca next":
      page = page + 5 < choices.count ? page + 5 : 0
      list(desk)
    case "orca routine", "orca complex", "orca standard":
      guard target == nil else {
        nextTurn("Orca chats choose their own model. Say Orca local to work in this project.", desk)
        return
      }
      effort = command == "orca routine" ? .low : command == "orca complex" ? .high : .medium
      nextTurn("Local work will use " + effort.rawValue + " reasoning effort.", desk)
    case "orca local":
      target = nil
      nextTurn("Local read only Codex.", desk)
    case "orca wait":
      guard target != nil else {
        nextTurn("Select a chat first.", desk)
        return
      }
      waitingForChat = true
      cue = "Microphone off · Waiting for an Orca update"
      waitTimer = Timer.scheduledTimer(withTimeInterval: 300, repeats: false) {
        [weak self, weak desk] _ in
        guard let self, let desk, self.waitingForChat else { return }
        self.resumeChat()
        self.nextTurn("No update in five minutes. Say Orca wait to keep waiting.", desk)
      }
    case "orca recent":
      let answer =
        target?.lastAssistantMessage
        ?? (target == nil
          ? desk.book.jobs.first { $0.folder == project && $0.phase == .finished }?.answer : nil)
      nextTurn(VoiceBrief.compact(answer ?? "No recent reply.", 500), desk)
    case "orca reply":
      if let job = desk.book.jobs.last(where: { $0.folder == project && $0.phase == .blocked }) {
        decide(job, desk)
      } else {
        nextTurn("No local question. External approvals stay in Orca.", desk)
      }
    case "orca undo", "scratch that", "orca scratch that":
      desk.book.draft = raw.components(separatedBy: "\n").dropLast().joined(separator: "\n")
      nextTurn("Draft has \(VoiceBrief.lines(desk.book.draft).count) thoughts.", desk)
    case "orca review", "orca execute", "okay execute", "execute everything we discussed",
      "okay execute everything we discussed", "okay, execute everything we discussed":
      guard !VoiceBrief.lines(raw).isEmpty else {
        nextTurn("What should I include?", desk)
        return
      }
      guard target != nil || !project.isEmpty else {
        nextTurn("Say Orca bots to choose a chat or select a project for Codex.", desk)
        return
      }
      if mode == .capture { review(VoiceBrief.format(raw), desk) } else { infer(.compile, desk) }
    case "orca send":
      guard snapshot == raw, !raw.isEmpty else {
        nextTurn("Say Orca review first.", desk)
        return
      }
      let brief = compiled
      compiled = ""
      guard !brief.isEmpty, desk.record("authorized", brief, target: target?.orcaSessionId) else {
        stopConversation()
        return
      }
      if let target {
        guard let attention else {
          stopConversation()
          return
        }
        let token = turn
        cue = "Checking " + target.name
        attention.send(DispatchReview(target: target, prompt: brief, folder: project, source: raw))
        {
          [weak self] result in
          guard let self, self.conversation, self.turn == token else { return }
          self.nextTurn(
            result + (result.hasPrefix("Accepted") ? ". Say Orca wait to listen for a reply." : ""),
            desk)
        }
      } else {
        let last = desk.book.jobs.first?.id
        cue = "Waiting for Codex"
        desk.send(edit: false, reviewed: brief, effort: effort)
        effort = .medium
        guard let job = desk.book.jobs.first, job.id != last else {
          nextTurn("Could not submit. Draft retained.", desk)
          return
        }
        track(job, desk)
      }
    default:
      let numbers = ["one", "two", "three", "four", "five"]
      if let index = numbers.indices.first(where: {
        command == "orca " + numbers[$0] || command == "orca \($0 + 1)"
      }) {
        guard choices.indices.contains(page + index) else {
          nextTurn("Say Orca bots first.", desk)
          return
        }
        target = choices[page + index]
        nextTurn("Selected " + choices[page + index].name, desk)
      } else if command.hasPrefix("orca ") {
        nextTurn("Say Orca bots, local, recent, reply, undo, review or send.", desk)
      } else {
        if command.hasPrefix("correction replace last ") {
          var lines = raw.components(separatedBy: "\n")
          if !lines.isEmpty { lines.removeLast() }
          lines.append(words.split(separator: " ").dropFirst(3).joined(separator: " "))
          desk.book.draft = lines.joined(separator: "\n")
        } else if VoiceBrief.lines(raw).last != words {
          desk.book.draft = raw.isEmpty ? words : raw + "\n" + words
        }
        if mode == .capture { nextTurn("", desk) } else { infer(.brainstorm, desk) }
      }
    }
  }

  private func review(_ brief: String, _ desk: Desk) {
    let recipient =
      target.map { $0.name + ", using its own permissions" }
      ?? "Read only Codex, " + effort.rawValue + " effort, in "
      + URL(fileURLWithPath: project).lastPathComponent
    compiled = brief
    reviewed = desk.book.draft
    nextTurn(recipient + ". " + brief + "\nSay Orca send or keep dictating.", desk)
  }

  private func infer(_ purpose: ConversationRequest.Purpose, _ desk: Desk, report: String? = nil) {
    let raw = desk.book.draft
    let note = desk.book.notes?[project]
    let valid = note.flatMap { entry in
      entry.mode == mode && (raw == entry.source || raw.hasPrefix(entry.source)) ? entry : nil
    }
    let prior = valid.map { $0.summary + "\nAssistant: " + $0.reply } ?? ""
    let offset = valid?.source.count ?? 0
    let remaining = raw.dropFirst(offset)
    let chunk = String(remaining.prefix(5000))
    let more = remaining.count > chunk.count
    let request = ConversationRequest(
      purpose: more ? .compact : purpose, summary: prior,
      recent: report ?? (chunk.isEmpty ? String(raw.suffix(2400)) : chunk))
    if dialogue == nil {
      listen("", desk) { [weak self] words, command in
        guard let self else { return }
        self.conversationEngine.cancel()
        self.thinking = false
        self.handle(words, command, desk)
      }
      capturing = false
      guard conversation else { return }
    }
    let token = turn
    thinking = true
    cue = purpose == .compile ? "Preparing your brief…" : "Thinking…"
    conversationEngine.run(mode, request) { [weak self, weak desk] result in
      guard let self, let desk, self.turn == token, self.conversation else { return }
      self.thinking = false
      if !self.partial.isEmpty { return }
      self.cancelReply()
      guard desk.book.folder == self.project, desk.book.draft == raw else {
        self.stopConversation()
        return
      }
      guard let result else {
        self.nextTurn(
          report.map { VoiceBrief.compact($0, 400) }
            ?? "Conversation model unavailable. Draft kept. No work sent. Try Orca review again or switch to Collect thoughts.",
          desk)
        return
      }
      guard desk.record("assistant", result.reply, target: self.target?.orcaSessionId) else {
        self.stopConversation()
        return
      }
      if purpose != .report {
        let entry = ConversationNote(
          mode: self.mode, source: String(raw.prefix(offset + chunk.count)),
          summary: result.summary, reply: result.reply)
        if desk.book.notes == nil { desk.book.notes = [:] }
        desk.book.notes?[self.project] = entry
        guard desk.warning.isEmpty else {
          self.stopConversation()
          return
        }
        if more {
          self.infer(purpose, desk)
          return
        }
      }
      if purpose == .compile {
        let intent = result.intent.trimmingCharacters(in: .whitespacesAndNewlines)
        if !result.clarification.isEmpty || intent.isEmpty {
          self.nextTurn(
            result.clarification.isEmpty
              ? "What should the task accomplish?" : result.clarification, desk)
        } else {
          self.review(intent, desk)
        }
      } else {
        self.nextTurn(result.reply, desk)
      }
    }
  }
  @Published var listening = false
  @Published var partial = ""
  @Published var notice = ""
  private let engine = AVAudioEngine()
  private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
  private let speaker = AVSpeechSynthesizer()
  private var task: SFSpeechRecognitionTask?
  private var generation = 0
  private var silence: Timer?
  private var tapped = false
  var commit: ((String) -> Bool)?
  private var reply: ((String) -> Void)?
  private var promptUtterance: AVSpeechUtterance?
  private var timeout: Timer?
  var busy: Bool { listening || speaker.isSpeaking || reply != nil }
  func cancelReply() {
    guard reply != nil else { return }
    reply = nil
    promptUtterance = nil
    timeout?.invalidate()
    partial = ""
    end()
    speaker.stopSpeaking(at: .immediate)
  }
  func hush() {
    cancelReply()
    speaker.stopSpeaking(at: .immediate)
  }
  func prompt(_ text: String, completion: @escaping (String) -> Void) {
    hush()
    speaker.delegate = self
    reply = completion
    if text.isEmpty {
      openMicrophone()
      return
    }
    let u = AVSpeechUtterance(string: text)
    promptUtterance = u
    speaker.speak(u)
  }
  func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance)
  {
    DispatchQueue.main.async {
      guard utterance === self.promptUtterance, self.reply != nil else { return }
      self.promptUtterance = nil
      self.openMicrophone()
    }
  }
  private func openMicrophone() {
    toggle()
    resetTimeout()
  }
  private func resetTimeout() {
    timeout?.invalidate()
    timeout = Timer.scheduledTimer(
      withTimeInterval: capturing || thinking ? 40 : 16, repeats: false
    ) { _ in
      guard self.reply != nil else { return }
      if !self.renewIdleCapture() { self.fail("Listening timed out. Finalized thoughts kept.") }
    }
  }
  private func renewIdleCapture() -> Bool {
    guard conversation, (continuous && capturing) || thinking, partial.isEmpty,
      let callback = reply
    else { return false }
    cancelReply()
    reply = callback
    openMicrophone()
    return true
  }

  func toggle() {
    if listening {
      end()
      return
    }
    speaker.stopSpeaking(at: .immediate)
    listening = true
    notice = ""
    let token = generation
    AVCaptureDevice.requestAccess(for: .audio) { ok in
      DispatchQueue.main.async {
        guard token == self.generation else { return }
        guard ok else {
          self.fail("Enable microphone access in System Settings.")
          return
        }
        SFSpeechRecognizer.requestAuthorization { status in
          DispatchQueue.main.async {
            guard token == self.generation else { return }
            if status == .authorized {
              self.begin()
            } else {
              self.fail("Enable Speech Recognition in System Settings.")
            }
          }
        }
      }
    }
  }
  func speak(_ text: String) {
    guard !listening, reply == nil else { return }
    speaker.stopSpeaking(at: .immediate)
    speaker.speak(AVSpeechUtterance(string: String(text.prefix(350))))
  }
  private func fail(_ reason: String) {
    if conversation { stopConversation() } else if reply != nil { cancelReply() } else { end() }
    notice = reason
  }
  @discardableResult func end() -> Bool {
    if reply != nil {
      cancelReply()
      return true
    }
    generation += 1
    silence?.invalidate()
    if tapped {
      engine.stop()
      engine.inputNode.removeTap(onBus: 0)
      tapped = false
    }
    task?.cancel()
    task = nil
    listening = false
    let words = partial
    partial = ""
    return !words.isEmpty && (commit?(words) ?? false)
  }
  private func rotate() {
    if end() { return }
    listening = true
    let token = generation
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
      if token == self.generation { self.begin() }
    }
  }
  private func begin() {
    guard let recognizer, recognizer.supportsOnDeviceRecognition else {
      fail("On-device US English dictation unavailable. You can type here.")
      return
    }
    let request = SFSpeechAudioBufferRecognitionRequest()
    request.requiresOnDeviceRecognition = true
    request.shouldReportPartialResults = true
    let node = engine.inputNode
    let format = engine.inputNode.outputFormat(forBus: 0)
    guard format.sampleRate > 0, format.channelCount > 0 else {
      fail("No microphone available.")
      return
    }
    node.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
      if let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 {
        var energy: Float = 0
        for i in stride(from: 0, to: Int(buffer.frameLength), by: 4) {
          energy += samples[i] * samples[i]
        }
        let db = 10 * log10(max(1e-9, Double(energy) * 4 / Double(buffer.frameLength)))
        Meter.shared.push(min(1, max(0, (db + 58) / 42)))
      }
      request.append(buffer)
    }
    tapped = true
    do { try engine.start() } catch {
      fail(error.localizedDescription)
      return
    }
    let token = generation
    task = recognizer.recognitionTask(with: request) { result, error in
      DispatchQueue.main.async {
        guard token == self.generation else { return }
        if let result {
          self.partial = result.bestTranscription.formattedString
          let interrupt = self.partial.lowercased().trimmingCharacters(
            in: CharacterSet(charactersIn: " .!?"))
          if self.conversation
            && ["stop", "cancel", "orca cancel", "orca stop", "end voice"].contains(interrupt)
          {
            self.stopConversation()
            return
          }
          self.silence?.invalidate()
          if self.reply != nil {
            self.resetTimeout()
            if result.isFinal && self.renewIdleCapture() { return }
            if result.isFinal, let done = self.reply {
              let words = self.partial
              self.cancelReply()
              done(words)
            } else {
              self.silence = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: false) { _ in
                guard token == self.generation else { return }
                if self.tapped {
                  self.engine.stop()
                  self.engine.inputNode.removeTap(onBus: 0)
                  self.tapped = false
                }
                request.endAudio()
              }
            }
            return
          }
          if result.isFinal {
            self.rotate()
            return
          }
          self.silence = Timer.scheduledTimer(withTimeInterval: 1.8, repeats: false) { _ in
            if token == self.generation { self.rotate() }
          }
        }
        if let error {
          if (error as NSError).code == 1110 && self.renewIdleCapture() { return }
          self.fail(error.localizedDescription)
        }
      }
    }
  }
}
