import AVFoundation
import Speech

struct SpeechSettings {
  let language = "en-US"
  var identifier = ""
  var rate = AVSpeechUtteranceDefaultSpeechRate
  var volume: Float = 1

  static var current: SpeechSettings {
    let prefs = UserDefaults.standard
    return SpeechSettings(
      identifier: prefs.string(forKey: "speechVoice") ?? "",
      rate: (prefs.object(forKey: "speechRate") as? NSNumber)?.floatValue
        ?? AVSpeechUtteranceDefaultSpeechRate,
      volume: (prefs.object(forKey: "speechVolume") as? NSNumber)?.floatValue ?? 1)
  }

  func utterance(_ text: String) -> AVSpeechUtterance {
    let line = AVSpeechUtterance(string: text)
    line.rate = min(
      AVSpeechUtteranceMaximumSpeechRate, max(AVSpeechUtteranceMinimumSpeechRate, rate))
    line.volume = min(1, max(0, volume))
    let voices = NativeVoice.available
    line.voice = voices.first { $0.identifier == identifier } ?? voices.first
    return line
  }
}

final class Voice: NSObject, ObservableObject {
  let session = VoiceSession()
  let speaker = NativeSpeech()
  @Published private(set) var compiling = false
  @Published private(set) var paused = false
  var stateLabel: String {
    if paused { return "Paused" }
    if muted { return "Muted" }
    if speaking { return "Speaking" }
    if reviewed != nil { return "Awaiting approval" }
    if pending != nil || interruptOnly { return "Executing" }
    if thinking { return compiling ? "Compiling intentions" : "Thinking" }
    if collecting || listening { return "Listening" }
    return conversation ? "Conversing" : "Idle"
  }

  @Published private(set) var conversation = false
  @Published private(set) var muted = UserDefaults.standard.bool(forKey: "voiceMuted") {
    didSet {
      if dialogue == nil { UserDefaults.standard.set(muted, forKey: "voiceMuted") }
    }
  }
  @Published var wakeEnabled = UserDefaults.standard.bool(forKey: "voiceIdleWake") {
    didSet {
      UserDefaults.standard.set(wakeEnabled, forKey: "voiceIdleWake")
      if wakeEnabled { resumeAlerts() }
    }
  }
  @Published var wakeReady = false
  @Published var wakeStatus = "Wake listening paused"

  func resumeAlerts() { muted = false }
  func mute() {
    muted = true
    stopConversation()
    attention?.cancel()
    hush()
    if listening { end() }
  }
  @Published var conducting = false
  private(set) var route: Conductor.Route?
  private var ownerAction: OwnerAction?
  private var workers = [SupervisedWorker]()
  private var stopping: SupervisedWorker?
  private var listedAt = Date.distantPast
  private var checkingReplies = false
  func receiveInbox(_ items: [DesktopRuntime.Item]) {
    if conversation && attention?.alerts == true { updates += items.prefix(3).map(\.spoken) }
  }
  private func checkTurns(_ desk: Desk) {
    guard conducting, !checkingReplies else { return }
    let folder = project
    let file = desk.deliveryFile
    checkingReplies = true
    DispatchQueue.global(qos: .utility).async {
      let receipts = TurnReceipt.pending(folder, file: file)
      let answers = receipts.compactMap { receipt in receipt.check().map { (receipt, $0) } }
      DispatchQueue.main.async {
        self.checkingReplies = false
        guard self.conversation, self.project == folder else { return }
        for (receipt, line) in answers {
          self.updates.append(line)
          TurnReceipt.finish(receipt, folder: folder, file: file)
        }
      }
    }
  }
  private var pendingAction: VoiceAction?
  private var peers = [Breathe.Peer]()
  private var peersUntil = 0.0
  private var localAnswer: LocalAnswer?
  private var workspaceRequest: WorkspaceRequest?
  private var pendingBrief = ""
  private var priorDraft = ""
  private var priorNote: ConversationNote?
  let conversationEngine = ConversationEngine()
  @Published var continuous = false
  @Published var mode: ConversationMode = .capture
  @Published private(set) var thinking = false
  private(set) var compiled = ""
  private var effort: WorkEffort = .medium
  @Published private(set) var collecting = false
  @Published private(set) var pending: UUID?
  private var reviewedFolder: String?
  func cancelWork() {
    if let pending { activeDesk?.stop(pending) }
    stopConversation()
  }

  private func interrupt(_ words: String) {
    paused = Conductor.key(words).hasSuffix("pause")
    if ["cancel", "orcacancel", "cancelwork", "cancelthattask", "stopwork", "stop"].contains(
      Conductor.key(words))
    {
      cancelWork()
      muted = true
    } else {
      mute()
    }
  }
  private var project = ""
  private var conversationScope = ""
  private weak var activeDesk: Desk?
  private var previousRecipients: [String] = []
  typealias Dialogue = (String, @escaping (String) -> Void) -> Void
  private let dialogue: Dialogue?
  var allowFinalReview: () -> Bool = { UserDefaults.standard.bool(forKey: "voiceCloudContext") }
  @Published private(set) var needsLuna = false
  func enableReview(_ desk: Desk) {
    guard needsLuna, conversation, !speaking, !thinking, activeDesk === desk,
      desk.book.buffer == project
    else { return }
    needsLuna = false
    cancelReply()
    infer(.compile, desk, shareOnce: true)
  }
  weak var attention: Attention?
  @Published private(set) var target: AgentFeed.Agent?
  @Published private(set) var reviewed: String?
  @Published private(set) var cue = ""
  @Published private(set) var operation: String?
  @Published private(set) var subject: String?
  @Published private(set) var activityScope: String?

  private var mentions: [(key: String, at: Date)] = []
  var recentNames: Set<String> {
    Set(mentions.filter { Date().timeIntervalSince($0.at) < 120 }.map(\.key))
  }
  private func noteMentions(_ words: String) {
    guard let attention else { return }
    let words = words.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    let names = attention.directory.bots.map(\.name)
      + attention.directory.sessions.flatMap { [$0.workspace, $0.repo, $0.title].compactMap { $0 } }
    let known = Set(names.map(Conductor.key))
    let now = Date()
    for i in words.indices {
      var part = ""
      for word in words[i...].prefix(6) {
        part += word
        guard part.count >= 3, known.contains(part) else { continue }
        mentions.removeAll { $0.key == part }
        mentions.append((part, now))
      }
    }
    mentions = Array(mentions.suffix(8))
  }

  private func showOperation(_ label: String) {
    operation = label
    cue = label + "…"
  }
  private var choices: [AgentFeed.Agent] = []
  private var inventoryPages = ArraySlice<String>()
  private var page = 0
  private var turn = UUID() {
    didSet {
      panelReply = nil
      decisionTicket = nil
      panelQuestion = nil
      inputID = nil
    }
  }
  @Published private(set) var inputID: UUID?
  @Published private(set) var keyboardInput = false
  private var panelReply: ((String) -> Void)?
  private(set) var panelQuestion: String?
  private(set) var decisionTicket: Challenge?

  var panelConfirmation: String? {
    if let decisionTicket { return decisionTicket.phrase }
    guard reviewed != nil else { return nil }
    if let pendingAction { return pendingAction.confirmation }
    if stopping != nil { return "confirm stop worker" }
    if route != nil || ownerAction != nil || workspaceRequest != nil { return "yes" }
    return "orca send"
  }

  func typeInstead(_ id: UUID) {
    guard inputID == id, conversation, !keyboardInput else { return }
    keyboardInput = true
    hush()
  }

  func resumeInput(_ id: UUID) {
    guard inputID == id, conversation, let panelReply, !listening, !speaking else { return }
    keyboardInput = false
    prompt("", completion: panelReply)
  }

  func respond(_ text: String, to id: UUID) {
    let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard inputID == id, conversation, let panelReply, !words.isEmpty,
      reviewed == nil || (!speaking && !interrupted) else { return }
    hush()
    panelReply(words)
  }
  private var updates: [String] = []
  private var capturing = false
  @Published private(set) var waitingForChat = false
  private var waitTimer: Timer?
  private var limitTimer: Timer?

  private func resumeChat() {
    waitTimer?.invalidate()
    waitingForChat = false
  }

  private func track(_ job: Job, _ desk: Desk) {
    session.mark("dispatch tracked")
    session.dispatches += 1
    pending = job.id
    if conducting && [.running, .waiting].contains(job.phase) {
      cue = "Codex · " + job.phase.rawValue + ". Say cancel to stop work."
      monitorDispatch()
      if dialogue == nil {
        let line = SpeechSettings.current.utterance(
          "Codex is " + job.phase.rawValue.lowercased() + ".")
        promptUtterance = line
        playPrompt(line)
      }
    }
    if job.phase != .running && job.phase != .waiting {
      _ = continueConversation(job, desk)
    }
  }

  private let breathe: Breathe?
  private var state = Breathe.State()
  private var connected = false
  private var interruptOnly = false
  private func monitorDispatch() {
    guard dialogue == nil, !keyboardInput else { return }
    interruptOnly = true
    if listening { end() }
    toggle()
  }
  private func endMonitor() {
    guard interruptOnly else { return }
    interruptOnly = false
    if promptUtterance != nil {
      promptUtterance = nil
      speaker.stop()
    }
    partial = ""
    end()
  }
  private func stillAuthorized(_ ticket: UUID, _ raw: String) -> () -> Bool {
    let folder = activeDesk?.book.folder
    return { [weak self] in
      DispatchQueue.main.sync {
        guard let self else { return false }
        return self.conversation && self.turn == ticket && self.connected
          && self.activeDesk?.book.folder == folder && self.activeDesk?.book.draft == raw
          && self.activeDesk?.book.buffer == self.project
      }
    }
  }
  private var statuses = [String: String]()
  private var checking = false
  init(breathe: Breathe? = nil, dialogue: Dialogue? = nil) {
    self.breathe = breathe
    self.dialogue = dialogue
    super.init()
    speaker.event = { [weak self] stage in
      guard let self else { return }
      if stage == "playback", let line = self.promptUtterance {
        self.speechTurn.playing(line.speechString)
      } else if ["stopped", "complete", "speech failed"].contains(stage) {
        self.speechTurn.stopped()
      }
      self.session.mark(stage)
    }
    conversationEngine.fallback = { [weak self] _ in
      self?.session.mark("fallback to Apple on device")
      self?.notice = "Switched to Apple on device for this reply."
    }
    conversationEngine.routing = { [weak self] choice, reason in
      self?.session.route(choice, reason)
      if choice == .hosted { self?.cue = "Thinking · sending context to Luna" }
    }
    conversationEngine.milestone = { [weak self] mark in
      if mark == "cloud started" { self?.session.cloud += 1 }
      self?.session.mark(mark)
    }
  }
  private func checkpoint(_ stage: String) {
    guard conducting, connected, let breathe else { return }
    state.stage = stage
    state.recipients = previousRecipients
    let snapshot = state
    let scope = conversationScope
    breathe.queue.async {
      do { try breathe.save(snapshot, scope: scope) } catch {
        DispatchQueue.main.async {
          guard self.state.session == snapshot.session else { return }
          self.connected = false
          self.notice = "Local draft kept. Say reconnect to Breathe before sending."
        }
      }
    }
  }

  func checkWork(_ desk: Desk, spoken: Bool = false) {
    guard conversation, conducting, let breathe, spoken || !checking else { return }
    checking = true
    let scope = conversationScope
    let ticket = turn
    let session = state.session
    if spoken { showOperation("Searching BreatheMCP") }
    breathe.queue.async {
      let rows = try? breathe.tasks(scope)
      DispatchQueue.main.async {
        self.checking = false
        guard self.conversation, self.state.session == session else { return }
        guard let rows else {
          if spoken && self.turn == ticket { self.nextTurn("I couldn't read Breathe tasks.", desk) }
          return
        }
        var lines = [String]()
        for row in rows {
          guard let id = row["id"] as? String, let title = row["title"] as? String,
            let status = row["status"] as? String
          else { continue }
          let line = status + ". " + VoiceBrief.compact(title, 100)
          if let old = self.statuses[id], old != status,
            ["done", "blocked", "cancelled"].contains(status), !spoken
          {
            self.updates.append(line)
          }
          self.statuses[id] = status
          lines.append(line)
        }
        if spoken && self.turn == ticket {
          self.report(
            lines.isEmpty ? "No voice tasks." : lines.prefix(5).joined(separator: ". "), desk)
        }
      }
    }
  }

  func startConversation(_ desk: Desk, keyboard: Bool = false) {
    guard !busy, !conversation, attention?.sending != true else { return }
    keyboardInput = keyboard
    paused = false
    speechTurn = SpeechTurn()
    retriedCapture = false
    localAnswer = nil
    session.begin()
    mentions = []
    let sessionID = session.session
    conversationEngine.usage = { [weak self] usage in
      guard let session = self?.session, session.session == sessionID else { return }
      session.luna.add(usage)
      session.trace("luna usage", usage.description)
    }
    conversationEngine.resetAllowance(
      UserDefaults.standard.object(forKey: "hybridLimit") as? Int ?? 1)
    desk.sessionID = session.session
    if dialogue == nil { desk.pruneArchive() }
    let minutes = UserDefaults.standard.integer(forKey: "voiceSessionMinutes")
    if dialogue == nil && minutes > 0 {
      limitTimer = Timer.scheduledTimer(withTimeInterval: Double(minutes) * 60, repeats: false) {
        [weak self] _ in self?.mute()
      }
    }
    if !keyboard { muted = false }
    activeDesk = desk
    if conducting {
      if mode == .local && dialogue == nil { conversationEngine.prepareLocal() }
      conversationScope = desk.book.resumeVoice(mode)
    }
    project = desk.book.buffer
    collecting = conducting && desk.book.collecting?[project] == true
    if conducting && UserDefaults.standard.string(forKey: "voiceStyle") == "Listening-only" {
      collecting = true
    }
    conversation = true
    if dialogue == nil { attention?.refreshActivity(force: true) }
    if conducting {
      state = Breathe.State()
      statuses = [:]
      connected = false
      guard let breathe, !Breathe.providerFree else {
        nextTurn("I'm listening.", desk)
        return
      }
      let scope = conversationScope
      let ticket = turn
      showOperation("Loading BreatheMCP context")
      breathe.queue.async {
        let restored = try? breathe.resume(scope)
        DispatchQueue.main.async {
          guard self.conversation, self.turn == ticket else { return }
          guard let (saved, count) = restored else {
            self.nextTurn(
              "Sending is paused. I kept your draft. Say reconnect to Breathe to try again.", desk)
            return
          }
          self.connected = true
          self.state = saved
          self.previousRecipients = saved.recipients
          if saved.stage == "draft" && !saved.summary.isEmpty && desk.book.draft.isEmpty {
            desk.book.draft = saved.summary
            if desk.book.notes == nil { desk.book.notes = [:] }
            desk.book.notes?[self.project] = ConversationNote(
              mode: self.mode, source: saved.summary, summary: saved.summary, reply: "")
          }

          self.checkWork(desk)
          if ["dispatch pending", "check delivery"].contains(saved.stage) {
            self.nextTurn(
              "Check the previous delivery in Orca. Say retry delivery for unsent chats.", desk)
            return
          }
          self.nextTurn(count > 0 ? "I'm listening. You have open tasks." : "I'm listening.", desk)
        }
      }
      return
    }
    nextTurn(
      "Say Orca bots to choose a chat, or dictate your thoughts. Say Orca review when ready.", desk)
  }
  func stopConversation() {
    guard conversation else { return }
    connected = false
    needsLuna = false
    endMonitor()
    limitTimer?.invalidate()
    conversationEngine.closeLocal()
    pipeline?.stop()
    pipeline = nil
    activeDesk?.book.voiceBuffer = nil
    activeDesk = nil
    conversationScope = ""
    state = Breathe.State()
    statuses = [:]
    previousRecipients = []
    resumeChat()
    if thinking { session.mark("model cancelled") }
    deferredResult = nil
    conversationEngine.cancel()
    thinking = false
    compiled = ""
    reviewedFolder = nil
    collecting = false
    effort = .medium
    conversation = false
    keyboardInput = false
    pending = nil
    target = nil
    reviewed = nil
    choices = []
    workspaceRequest = nil
    pendingAction = nil
    peers = []
    localAnswer = nil
    route = nil
    pendingBrief = ""
    ownerAction = nil
    workers = []
    inventoryPages = []
    stopping = nil
    updates = []
    cue = ""
    operation = nil
    subject = nil
    mentions = []
    activityScope = nil
    turn = UUID()
    hush()
    if listening { end() }
    session.mark("session ended")
  }
  func continueConversation(_ job: Job, _ desk: Desk) -> Bool {
    guard conversation, job.id == pending else { return false }
    pending = nil
    endMonitor()
    guard desk.book.buffer == project else {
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
    var approval: Challenge?
    var question = URL(fileURLWithPath: job.folder).lastPathComponent + ". " + decision.detail
    switch decision {
    case .edit:
      approval = ticket
      question += " Allow one workspace write turn? Say " + ticket.phrase
    case .question:
      question += " Speak a read only answer"
    }
    listen(question + ", or say Orca reject or end voice.", desk,
      decision: approval, question: approval == nil ? decision.detail : nil) { [weak self] words, command in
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
      && attention?.agents.contains(where: {
        $0.id == agent.id && $0.lastAssistantMessage == agent.lastAssistantMessage
      }) != true
    {
      updates.append(
        agent.label + " needs you. "
          + VoiceBrief.compact(agent.lastAssistantMessage ?? "Review in Orca.", 160))
      announced(agent.id)
    }
    checkTurns(desk)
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
    if !collecting && !speechStarted && promptUtterance == nil && !interruptOnly && !thinking
      && capturing
      && listening
      && partial.isEmpty
      && !updates.isEmpty && reviewed == nil
    {
      cancelReply()
      nextTurn("", desk)
    }
  }

  private func listen(_ spoken: String, _ desk: Desk, decision: Challenge? = nil, question: String? = nil, receive: @escaping (String, String) -> Void) {
    let token = UUID()
    turn = token
    operation = nil
    cue = spoken
    let last = desk.interactions.last
    if last?.role != "assistant" || Self.spokenReply(last?.text ?? "") != spoken {
      desk.showInteraction("voice", spoken, target: target?.name)
    }
    capturing = reviewed == nil && pending == nil
    let ask: Dialogue = dialogue ?? self.prompt
    let accept: (String) -> Void = { [weak self] words in
      guard let self, self.conversation, self.turn == token else { return }
      self.turn = UUID()
      self.capturing = false
      let command = words.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " .!?"))
      if Self.stopCommand(command) {
        self.interrupt(command)
        return
      }
      guard
        !["", "end voice", "orca stop", "stop listening", "end conversation"].contains(command),
        self.project == desk.book.buffer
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
      self.noteMentions(words)
      self.session.route(nil, "Local input handling")
      receive(words, command)
    }
    decisionTicket = decision
    panelQuestion = question
    panelReply = accept
    inputID = token
    if keyboardInput {
      interrupted = false
      if !muted && !spoken.isEmpty && dialogue == nil && spoken != "I'm listening." {
        speak(spoken)
      }
    } else {
      ask(spoken, accept)
    }
  }

  private func nextTurn(_ spoken: String, _ desk: Desk) {
    if collecting && reviewed == nil {
      listen("", desk) { [weak self] words, command in self?.handle(words, command, desk) }
      return
    }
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

  private static let executionCommands: Set<String> = [
    "orca review", "orca execute", "okay execute", "execute everything we discussed",
    "okay execute everything we discussed", "okay, execute everything we discussed",
    "start working on it", "apply those changes", "go ahead", "go ahead and execute",
  ]

  private enum ReplayRequest {
    case repeatReply, full

    init?(_ words: String) {
      let command = words.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " .!?"))
        .replacingOccurrences(of: "orca ", with: "", options: .anchored)
      switch command {
      case "repeat", "repeat that", "say that again": self = .repeatReply
      case "read full reply", "read the full reply": self = .full
      default: return nil
      }
    }
  }

  private static func spokenReply(_ reply: String) -> String {
    guard UserDefaults.standard.bool(forKey: "voiceShortReplies"),
      let end = reply.range(of: #"[!?。！？]|\.(?!\d)"#, options: .regularExpression)
    else { return reply }
    return String(reply[..<end.upperBound])
  }

  private func handle(_ words: String, _ command: String, _ desk: Desk) {
    needsLuna = false
    let raw = desk.book.draft
    let snapshot = reviewed
    let localReview = reviewedFolder
    reviewedFolder = nil
    let approvedRoute = route
    let worker = stopping
    stopping = nil
    let owner = ownerAction
    ownerAction = nil
    let action = pendingAction
    pendingAction = nil
    let workspace = workspaceRequest
    workspaceRequest = nil
    reviewed = nil
    route = nil
    let normalized = command.replacingOccurrences(of: "’", with: "'")
    let control = normalized.replacingOccurrences(of: ",", with: " ")
      .split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    if ["don't send", "don't send it", "no don't send", "no don't send it"].contains(control)
      || (snapshot != nil && ["no", "no thanks", "reject"].contains(control))
    {
      compiled = ""
      pendingBrief = ""
      nextTurn("Nothing sent. Draft kept.", desk)
      return
    }
    if (control == "yes send it" && (approvedRoute == nil || !["yes send it", "yes, send it"].contains(command)))
      || (collecting && ["send it", "orca send"].contains(command))
    {
      nextTurn("There's no current proposal. What should I do?", desk)
      return
    }
    if conducting {
      if let action {
        performAction(action, command, snapshot, desk)
        return
      }
      if !collecting, let replay = ReplayRequest(command) {
        compiled = ""
        if snapshot != nil || !pendingBrief.isEmpty {
          pendingBrief = ""
          nextTurn("Nothing sent. Say Orca review to review again.", desk)
        } else if session.lastReply.isEmpty {
          nextTurn("No reply to repeat yet.", desk)
        } else {
          nextTurn(replay == .full ? session.lastReply : Self.spokenReply(session.lastReply), desk)
        }
        return
      }
      if let category = SpokenControl.feedback[normalized] {
        session.add(category, mode: session.lastModel ?? mode, actual: speaker.actual, spoken: true)
        nextTurn("", desk)
        return
      }
      if let remainder = SpokenControl.listen(words) {
        session.mark("listening only")
        collecting = true
        pendingBrief = ""
        compiled = ""
        if desk.book.collecting == nil { desk.book.collecting = [:] }
        desk.book.collecting?[project] = true
        if !remainder.isEmpty { desk.book.draft = raw.isEmpty ? remainder : raw + "\n" + remainder }
        nextTurn("", desk)
        return
      }
      if ["let's talk", "lets talk", "resume chat", "what do you think", "summarize everything"]
        .contains(normalized)
      {
        collecting = false
        desk.book.collecting?[project] = nil
        if mode != .capture && !raw.isEmpty {
          infer(.brainstorm, desk, question: normalized)
        } else {
          nextTurn(raw.isEmpty ? "Listening." : VoiceBrief.compact(raw, 500), desk)
        }
        return
      }
      if collecting && !Self.executionCommands.contains(command)
        && ![
          "scratch that", "orca scratch that", "orca undo", "new topic", "start over",
          "clear draft",
        ].contains(command) && !command.hasPrefix("correction replace last ")
      {
        if VoiceBrief.lines(raw).last != words {
          desk.book.draft = raw.isEmpty ? words : raw + "\n" + words
        }
        nextTurn("", desk)
        return
      }
      if normalized == "actually, change that" || normalized == "actually change that" {
        nextTurn("What would you like to change?", desk)
        return
      }
      if ["reconnect", "reconnect to breathe", "reconnect to breath"].contains(command) {
        stopConversation()
        startConversation(desk)
        return
      }
      if directRequest(words, command, desk) { return }
      if let worker, command == "confirm stop worker" {
        guard snapshot == raw, connected, let breathe,
          desk.record("authorized", "stop worker", target: worker.dispatchId)
        else {
          nextTurn("Nothing stopped.", desk)
          return
        }
        let ticket = turn
        let authorized = stillAuthorized(ticket, raw)
        monitorDispatch()
        breathe.queue.async {
          let response = worker.stop(authorized: authorized)
          DispatchQueue.main.async {
            guard self.conversation, self.turn == ticket else { return }
            self.endMonitor()
            self.nextTurn(response, desk)
          }
        }
        return
      }
      if command.hasPrefix("stop worker ") {
        let ordinal = String(command.dropFirst(12))
        let index =
          Int(ordinal) ?? ["one", "two", "three", "four", "five"].firstIndex(of: ordinal).map {
            $0 + 1
          } ?? 0
        guard index > 0, index <= 5, workers.indices.contains(index - 1),
          Date().timeIntervalSince(listedAt) < 60
        else {
          nextTurn("Say list workers first.", desk)
          return
        }
        let found = workers[index - 1]
        stopping = found
        reviewed = raw
        nextTurn(
          "Stop " + found.label
            + " and its helpers? This may close terminals. Say confirm stop worker or no.", desk)
        return
      }
      if let owner, ["yes", "send", "send it", "go ahead"].contains(command) {
        guard let breathe, connected, snapshot == raw,
          desk.record("authorized", owner.text, target: owner.label)
        else {
          nextTurn("Review again. Nothing sent.", desk)
          return
        }
        let ticket = turn
        let scope = conversationScope
        let session = state.session
        let authorized = stillAuthorized(ticket, raw)
        monitorDispatch()
        breathe.queue.async {
          let line = owner.perform(breathe, scope: scope, session: session, authorized: authorized)
          DispatchQueue.main.async {
            guard self.conversation, self.turn == ticket else { return }
            self.endMonitor()
            if line.hasPrefix("Posted to") {
              desk.book.draft = ""
              self.state.summary = ""
              self.session.dispatches += 1
              self.checkpoint("posted")
            }
            self.nextTurn(line, desk)
          }
        }
        return
      }
      if let inbox = attention?.inbox, command.hasPrefix("reply to item ") {
        let parts = words.split(separator: " ", maxSplits: 4)
        guard parts.count == 5, let number = Int(parts[3].filter(\.isNumber)),
          let item = inbox.first(where: { $0.number == number }),
          inbox.filter({ $0.number == number }).count == 1
        else {
          nextTurn("Say reply to item, its number, then your answer.", desk)
          return
        }
        let answer = String(parts[4])
        guard !OwnerAction.protected(item.question + " " + answer) else {
          nextTurn("Review permissions and production decisions in Orca.", desk)
          return
        }
        ownerAction = .reply(item, answer)
        reviewed = raw
        nextTurn("Reply to " + item.label + "? " + answer + " Say yes or no.", desk)
        return
      }
      if breathe != nil && !connected && (workspace != nil || approvedRoute != nil) {
        nextTurn("Reconnect to Breathe and review again. Nothing sent.", desk)
        return
      }
      if let workspace, ["yes", "go ahead", "open it", "start it"].contains(command) {
        guard snapshot == raw,
          desk.record("authorized", workspace.description, target: workspace.name)
        else {
          nextTurn("The request changed. Nothing started.", desk)
          return
        }
        let ticket = turn
        let folder = project
        showOperation("Contacting Orca")
        guard let breathe else {
          nextTurn("Breathe unavailable.", desk)
          return
        }
        let scope = conversationScope
        let session = state.session
        let authorized = stillAuthorized(ticket, raw)
        monitorDispatch()
        breathe.queue.async {
          let result = workspace.perform(
            breathe: breathe, scope: scope, session: session, authorized: authorized)
          DispatchQueue.main.async {
            if desk.book.drafts[folder] == raw && result.hasPrefix("Orca accepted") {
              desk.book.drafts[folder] = ""
              desk.book.notes?[folder] = nil
            }
            guard self.conversation, self.turn == ticket else { return }
            self.endMonitor()
            if result.hasPrefix("Orca accepted") {
              self.state.summary = ""
              self.session.dispatches += 1
              self.checkpoint("accepted")
              self.checkWork(desk)
            }
            self.nextTurn(result, desk)
          }
        }
        return
      }
      if let approvedRoute,
        ["yes", "send", "send it", "go ahead", "orca send", "yes send it", "yes, send it"].contains(
          command)
      {
        guard snapshot == raw, !raw.isEmpty, !compiled.isEmpty, let attention else {
          nextTurn("The draft changed. Please review it again.", desk)
          return
        }
        let brief = compiled
        compiled = ""
        let ticket = turn
        guard desk.record("authorized", brief, target: approvedRoute.label) else {
          stopConversation()
          return
        }
        showOperation("Sending via Orca")
        guard let breathe else {
          nextTurn("Breathe unavailable.", desk)
          return
        }
        checkpoint("dispatch pending")
        monitorDispatch()
        attention.deliver(
          approvedRoute, brief: brief, desk: desk, breathe: breathe, scope: conversationScope,
          session: state.session, authorized: stillAuthorized(ticket, raw)
        ) { [weak self] chats, message in
          guard let self, self.conversation, self.turn == ticket else { return }
          self.endMonitor()
          if chats.count == approvedRoute.chats.count {
            self.previousRecipients = approvedRoute.names
            self.state.summary = ""
            self.session.dispatches += 1
            self.checkpoint("accepted")
            self.checkWork(desk)
          }
          if chats.count != approvedRoute.chats.count {
            self.checkpoint("check delivery")
          }
          self.nextTurn(message, desk)
        }
        return
      }
      if let folder = localReview {
        if ["go ahead", "orca send", "send it", "yes"].contains(command) {
          guard folder == desk.book.folder, !folder.isEmpty, snapshot == raw, !raw.isEmpty,
            !compiled.isEmpty, desk.record("authorized", compiled, target: folder)
          else {
            nextTurn("Please review the project and draft again. Nothing sent.", desk)
            return
          }
          let last = desk.book.jobs.first?.id
          desk.send(edit: false, reviewed: compiled, effort: effort)
          compiled = ""
          guard let job = desk.book.jobs.first, job.id != last else {
            nextTurn("Could not submit. Draft retained.", desk)
            return
          }
          effort = .medium
          state.summary = ""
          checkpoint("submitted")
          track(job, desk)
          return
        }
      }
      if Self.executionCommands.contains(command) && approvedRoute == nil && owner == nil
        && workspace == nil && worker == nil && pendingBrief.isEmpty
      {
        guard !VoiceBrief.lines(raw).isEmpty else {
          nextTurn("What should I include?", desk)
          return
        }
        collecting = false
        desk.book.collecting?[project] = nil
        infer(.compile, desk)
        return
      }
      if ["yes", "send", "send it", "go ahead", "orca send"].contains(command) {
        nextTurn("There's no current proposal. What should I do?", desk)
        return
      }
      if answer(command, desk) { return }
      if ["resume", "where were we", "recap", "summarize our conversation"].contains(command) {
        nextTurn(
          state.summary.isEmpty
            ? "No saved summary for this topic." : VoiceBrief.compact(state.summary, 450), desk)
        return
      }
      if ["retry delivery", "retry remaining"].contains(command) {
        do {
          guard let batch = try Delivery.load(desk.deliveryFile)[project], batch.source == raw,
            let attention, !attention.unavailable
          else {
            nextTurn("No matching delivery available.", desk)
            return
          }
          let route = try batch.remaining(attention.directory.resolve(batch.names))
          propose(route, batch.brief, desk)
        } catch { nextTurn(error.localizedDescription, desk) }
        return
      }
      if ["start over", "clear draft", "new topic"].contains(command) {
        do { try Delivery.clear(project, file: desk.deliveryFile) } catch {
          nextTurn("Could not reset the delivery record.", desk)
          return
        }
        collecting = false
        desk.book.collecting?[project] = nil
        desk.book.draft = ""
        desk.book.notes?[project] = nil
        pendingBrief = ""
        previousRecipients = []
        session.lastReply = ""
        localAnswer = nil
        subject = nil
        mentions = []
        activityScope = nil
        peers = []
        state = Breathe.State()
        checkpoint("listening")
        nextTurn("Ready.", desk)
        return
      }
      if !pendingBrief.isEmpty, let directory = attention?.directory {
        let name = command.replacingOccurrences(
          of: "session ", with: "session:", options: .anchored)
        if let found = try? directory.resolve([name]) {
          propose(found, pendingBrief, desk)
          return
        }
      }
      if ![
        "orca routine", "orca complex", "orca standard", "orca reply", "orca undo", "scratch that",
        "orca scratch that", "orca recent",
      ].contains(
        command)
      {
        priorDraft = raw
        priorNote = desk.book.notes?[project]
        pendingBrief = ""
        if command.hasPrefix("correction replace last ") {
          let replacement = words.split(separator: " ").dropFirst(3).joined(separator: " ")
          desk.book.draft = (VoiceBrief.lines(raw).dropLast() + [replacement]).joined(
            separator: "\n")
          state.summary = ""
          checkpoint("draft")
        } else if VoiceBrief.lines(raw).last != words {
          desk.book.draft = raw.isEmpty ? words : raw + "\n" + words
        }
        guard desk.warning.isEmpty else {
          stopConversation()
          return
        }
        if collecting {
          nextTurn("", desk)
        } else if SpokenControl.delegation(command) {
          infer(.compile, desk)
        } else if mode == .capture {
          nextTurn("", desk)
        } else {
          infer(.brainstorm, desk)
        }
        return
      }
    }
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
          ? desk.book.jobs.first { $0.folder == desk.book.folder && $0.phase == .finished }?.answer
          : nil)
      nextTurn(VoiceBrief.compact(answer ?? "No recent reply.", 500), desk)
    case "orca reply":
      if let job = desk.book.jobs.last(where: {
        $0.folder == desk.book.folder && $0.phase == .blocked
      }) {
        decide(job, desk)
      } else {
        nextTurn("No local question. External approvals stay in Orca.", desk)
      }
    case "orca undo", "scratch that", "orca scratch that":
      state.summary = ""
      checkpoint("draft")
      desk.book.draft = raw.components(separatedBy: "\n").dropLast().joined(separator: "\n")
      nextTurn("Draft has \(VoiceBrief.lines(desk.book.draft).count) thoughts.", desk)
    case let action where Self.executionCommands.contains(action):
      guard !VoiceBrief.lines(raw).isEmpty else {
        nextTurn("What should I include?", desk)
        return
      }
      guard target != nil || !project.isEmpty else {
        nextTurn("Say Orca bots to choose a chat or select a project for Codex.", desk)
        return
      }
      if mode == .capture || mode == .apple {
        review(VoiceBrief.format(raw), desk)
      } else {
        infer(.compile, desk)
      }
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

  private func readInventoryPage(_ desk: Desk) {
    guard let line = inventoryPages.popFirst() else {
      nextTurn("No more entries. Ask for a fresh list.", desk)
      return
    }
    report(line + (inventoryPages.isEmpty ? "" : ". Say next page for more."), desk)
  }

  private func answer(_ topic: String, _ desk: Desk) -> Bool {
    let intent = Conductor.key(topic.replacingOccurrences(
      of: #"(?i)^(?:hey\s+)?orca\b[\s,.:!?-]*"#, with: "", options: .regularExpression))
    if ["orcavoiceusage", "voiceusage", "lunausage", "tokenusage", "howmanytokenshaveweused",
      "whatsorcavoiceusage", "orcavoicestatus", "voicestatus", "howmanylunatokenshaveiused",
      "howmanylunatokenshaveweused", "howmanytokenshaveiused", "lunatokens",
      "whatsthestatusoforcavoice", "whatisthestatusoforcavoice"].contains(intent) {
      session.route(nil, "voice usage")
      report("This session, \(session.turns) turns, \(session.dispatches) dispatches. "
        + session.usageReport, desk)
      return true
    }
    let usage = ["breatheusage", "breathemcpusage", "breathusage", "breathmcpusage",
      "whatsbreathemcpusage"].contains(intent)
    if usage || ["breathehealth", "breathemcphealth", "breathmcphealth", "breathhealth",
      "breathestatus", "breathemcpstatus", "howisbreathemcp", "isbreathemcphealthy",
      "whatsthestatusofbreathemcp", "whatisthestatusofbreathemcp", "whatsbreathemcpsstatus",
      "isbreathemcprunning", "checkbreathemcphealth"].contains(intent) {
      session.route(nil, "BreatheMCP report")
      showOperation("Checking BreatheMCP")
      guard let breathe else {
        nextTurn("BreatheMCP is unavailable.", desk)
        return true
      }
      let ticket = turn
      breathe.queue.async {
        let result = try? breathe.report(usage: usage)
        DispatchQueue.main.async {
          guard self.conversation, self.turn == ticket else { return }
          self.report(result ?? "BreatheMCP report unavailable.", desk)
        }
      }
      return true
    }
    if intent == "nextpage" {
      readInventoryPage(desk)
      return true
    }
    inventoryPages = []
    if ["workers", "listworkers", "activeworkers"].contains(Conductor.key(topic)) {
      let ticket = turn
      showOperation("Checking workers")
      DispatchQueue.global(qos: .userInitiated).async {
        let active = SupervisedWorker.active()
        DispatchQueue.main.async {
          guard self.conversation, self.turn == ticket else { return }
          self.workers = active ?? []
          self.listedAt = Date()
          let lines = self.workers.prefix(5).enumerated().map {
            "Worker " + String($0.offset + 1) + ". " + $0.element.label
          }
          self.report(
            active == nil
              ? "Worker list unavailable."
              : lines.isEmpty
                ? "No active local supervised workers." : lines.joined(separator: ". "), desk)
        }
      }
      return true
    }
    if let breathe,
      ["evidence", "taskevidence", "checkevidence", "whatwasverified"].contains(
        Conductor.key(topic))
    {
      let ticket = turn
      let scope = conversationScope
      showOperation("Checking BreatheMCP evidence")
      breathe.queue.async {
        let report = try? breathe.evidence(scope)
        DispatchQueue.main.async {
          guard self.conversation, self.turn == ticket else { return }
          self.report(report ?? "I couldn't verify task evidence with Breathe.", desk)
        }
      }
      return true
    }
    if breathe != nil
      && ["tasks", "mytasks", "listtasks", "whataremytasks", "taskstatus", "whatsdone"].contains(
        Conductor.key(topic))
    {
      checkWork(desk, spoken: true)
      return true
    }
    if let inbox = attention?.inbox,
      ["inbox", "whatneedsme", "whatneedsmyattention", "attention"].contains(Conductor.key(topic)),
      !inbox.isEmpty
    {
      report(inbox.prefix(4).map(\.spoken).joined(separator: ". "), desk)
      return true
    }
    if explain(topic, desk) { return true }
    if let result = (attention?.directory ?? Conductor(bots: [], groups: [], sessions: [])).answer(topic) {
      session.route(nil, "Orca status")
      let text = attention?.unavailable != false ? "Orca's session list is incomplete." : result
      report(text, desk)
      return true
    }
    guard
      [
        "projects", "listprojects", "whatprojectsdoihave", "workspaces", "worktrees",
        "listworkspaces", "listworktrees", "runs", "listruns",
      ].contains(Conductor.key(topic))
    else { return false }
    let ticket = turn
    showOperation("Checking Orca")
    DispatchQueue.global(qos: .userInitiated).async {
      let result = Conductor.inventory(topic)
      DispatchQueue.main.async {
        guard self.conversation, self.turn == ticket else { return }
        guard let result else {
          self.nextTurn("I couldn't read that list.", desk)
          return
        }
        self.inventoryPages = result[...]
        self.readInventoryPage(desk)
      }
    }
    return true
  }

  private func propose(_ destination: Conductor.Route, _ brief: String, _ desk: Desk, explanation: String = "") {
    pendingBrief = ""
    subject = destination.label
    route = destination
    compiled = brief
    reviewed = desk.book.draft
    let intro = destination.chats.count > 1 ? "Send separately to " : "Send to "
    nextTurn(
      explanation + intro + destination.label + " and track in Breathe? " + brief + " Say yes or no.", desk)
  }

  private func translate(_ result: ConversationResult, _ desk: Desk) -> Bool {
    guard conducting, let action = result.action else { return false }
    if ["read", "open", "launch", "propose"].contains(action) {
      let source = desk.book.draft.lowercased().split { !$0.isLetter && !$0.isNumber }
      let verified = (result.recipients ?? []).allSatisfy { target in
        let parts = target.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count <= 2, !target.contains(where: { $0.isNewline }) else { return false }
        let name = Conductor.key(String(parts.last ?? ""))
        guard !name.isEmpty else { return false }
        if target == "previous" { return source.contains("them") || source.contains("previous") }
        return source.indices.contains { start in
          var candidate = ""
          for word in source[start...] {
            candidate += word
            if candidate.count >= name.count { return candidate == name }
          }
          return false
        }
      }
      guard verified else {
        nextTurn("I couldn't match that name to what you said. Who should handle this?", desk)
        return true
      }
    }
    if [
      "tasks", "status", "attention", "bots", "groups", "sessions", "projects", "workspaces",
      "runs",
    ]
    .contains(action) {
      desk.book.draft = priorDraft
      desk.book.notes?[project] = priorNote
      return answer(action, desk)
    }
    if ["propose", "launch"].contains(action), Self.productionAction(result.intent) {
      nextTurn("Production decisions stay with you in Orca. Nothing sent.", desk)
      return true
    }
    if ["open", "launch"].contains(action) {
      guard let name = result.recipients?.first, result.recipients?.count == 1,
        result.clarification.isEmpty
      else {
        nextTurn("Which workspace?", desk)
        return true
      }
      let ticket = turn
      showOperation("Finding workspace")
      DispatchQueue.global(qos: .userInitiated).async {
        let found = WorkspaceRequest.lookup(
          name, launch: action == "launch", task: action == "launch" ? result.intent : "")
        DispatchQueue.main.async {
          guard self.conversation, self.turn == ticket else { return }
          guard let found else {
            self.nextTurn(
              "I couldn't identify a unique local workspace. Ask for the workspace list.", desk)
            return
          }
          self.workspaceRequest = found
          self.reviewed = desk.book.draft
          self.nextTurn(found.description + " Say yes or no.", desk)
        }
      }
      return true
    }
    if action == "read", let directory = attention?.directory {
      do {
        let found = try directory.resolve(result.recipients ?? [])
        let lines = found.chats.map {
          $0.label + ". " + VoiceBrief.compact($0.lastAssistantMessage ?? $0.state, 450)
        }
        self.report(lines.joined(separator: ". "), desk)
      } catch { nextTurn(error.localizedDescription, desk) }
      return true
    }
    guard action == "propose" else { return false }
    let brief = result.intent.trimmingCharacters(in: .whitespacesAndNewlines)
    guard result.clarification.isEmpty, !brief.isEmpty else {
      nextTurn(
        result.clarification.isEmpty ? "What should I ask them?" : result.clarification, desk)
      return true
    }
    guard let attention, !attention.unavailable else {
      nextTurn("I can't verify the recipients right now. Nothing sent.", desk)
      return true
    }
    do {
      let requested = result.recipients ?? []
      let names = requested == ["previous"] ? previousRecipients : requested
      if DesktopRuntime.enabled, names.count == 1, let name = names.first,
        name.lowercased().hasPrefix("group:")
      {
        let matches = attention.directory.groups.filter {
          Conductor.key($0.name) == Conductor.key(String(name.dropFirst(6)))
        }
        guard matches.count == 1, let room = matches.first,
          let members = attention.directory.memberNames(room)
        else {
          nextTurn("I cannot verify that room. Review it in Orca.", desk)
          return true
        }
        let proposal = OwnerAction.room(room, members, brief)
        ownerAction = proposal
        reviewed = desk.book.draft
        nextTurn("Post to " + proposal.label + "? " + brief + " Say yes or no.", desk)
        return true
      }
      if names.count > 1 {
        guard
          names.allSatisfy({ name in
            name.lowercased().hasPrefix("bot:")
              || (!name.contains(":")
                && !attention.directory.groups.contains {
                  Conductor.key($0.name) == Conductor.key(name)
                })
          }),
          let instruction = result.coordination(
            for: names.map { String($0.split(separator: ":").last ?? "") })
        else {
          nextTurn("Please give one assignment per project, or name one chat or group.", desk)
          return true
        }
        let front = try attention.directory.resolve(["bot:AetherCloud"])
        propose(front, instruction, desk)
      } else {
        if let name = names.first, requested != ["previous"],
          let project = attention.directory.coordinationProject(name)
        {
          let front = try attention.directory.resolve(["bot:AetherCloud"])
          let instruction =
            "Coordinate \(project) through Breathe. Hold production. Verify the project before routing. Report checks and blockers. "
            + brief
          guard instruction.count <= 6000 else { throw Conductor.Problem("Please shorten the brief.") }
          propose(front, instruction, desk, explanation: "I found no dedicated bot for \(project). ")
          return true
        }
        let destination = try attention.directory.resolve(names)
        propose(destination, brief, desk)
      }
    } catch {
      pendingBrief =
        (result.recipients ?? []).count > 1 || result.recipients == ["previous"] ? "" : brief
      nextTurn(error.localizedDescription, desk)
    }
    return true
  }

  private func review(_ brief: String, _ desk: Desk) {
    if conducting {
      guard !desk.book.folder.isEmpty, !Self.productionAction(brief) else {
        nextTurn(
          "Check the selected project and review production actions in Orca. Nothing sent.", desk)
        return
      }
      reviewedFolder = desk.book.folder
    }
    let recipient =
      target.map { $0.name + ", using its own permissions" }
      ?? "Read only Codex, " + effort.rawValue + " effort, in "
      + URL(fileURLWithPath: desk.book.folder).lastPathComponent
    compiled = brief
    reviewed = desk.book.draft
    nextTurn(recipient + ". " + brief + "\nSay Orca send or keep dictating.", desk)
  }

  private func infer(
    _ purpose: ConversationRequest.Purpose, _ desk: Desk, report: String? = nil,
    question: String? = nil, shareOnce: Bool = false
  ) {
    let finalReview = conducting && purpose == .compile
    let selectedFolder = desk.book.folder
    if finalReview {
      guard mode == .hosted || conversationEngine.remaining > 0 else {
        nextTurn("You’ve reached the Luna limit. Your draft is saved. Nothing sent.", desk)
        return
      }
      guard shareOnce || allowFinalReview() else {
        needsLuna = true
        nextTurn(
          "Luna needs this topic to prepare your brief and choose a recipient. Sharing uses ChatGPT quota.",
          desk)
        return
      }
      guard desk.book.draft.utf8.count <= 96000 else {
        nextTurn(
          "This topic is too long for a single review. Please split it before sending.", desk)
        return
      }
    }
    session.mark("context start")
    let raw = desk.book.draft
    let note = desk.book.notes?[project]
    let valid = note.flatMap { entry in
      (conducting || entry.mode == mode)
        && (raw == entry.source || raw.hasPrefix(entry.source + "\n")) ? entry : nil
    }
    var prior =
      valid.map { $0.summary + "\nAssistant: " + $0.reply }
      ?? (conducting && connected ? state.summary : "")
    if purpose == .brainstorm, let fact = localAnswer?.context, allowFinalReview(),
      let latest = VoiceBrief.lines(raw).last?.lowercased(),
      latest.range(of: #"\b(that|those|this|them|it|faster|backlog)\b"#, options: .regularExpression) != nil {
      prior = "Most recent local report, for explanation only: " + fact
    }
    let offset = finalReview ? 0 : valid?.source.count ?? 0
    let remaining = raw.dropFirst(offset)
    let chunk =
      finalReview ? raw : String(remaining.prefix(mode == .apple || mode == .hybrid ? 1800 : 5000))
    let more = remaining.count > chunk.count
    let request = ConversationRequest(
      purpose: more ? .compact : purpose, summary: prior,
      recent: report
        ?? ((chunk.isEmpty ? String(raw.suffix(1800)) : chunk)
          + (more ? "" : question.map { "\n" + $0 } ?? "")),
      conducting: conducting && !more && (purpose == .brainstorm || finalReview),
      sourceHistory: String(raw.prefix(offset).suffix(1000)), finalReview: finalReview)
    if dialogue == nil {
      listen("", desk) { [weak self] words, command in
        guard let self else { return }
        self.session.mark("model superseded")
        self.deferredResult = nil
        self.conversationEngine.cancel()
        self.thinking = false
        self.handle(words, command, desk)
      }
      capturing = false
      guard conversation else { return }
    }
    let token = turn
    session.mark("context ready")
    compiling = purpose == .compile
    thinking = true
    cue = purpose == .compile ? "Preparing your brief…" : "Thinking…"
    session.context = request.recent.count + request.summary.count + request.sourceHistory.count
    session.mark("model request")
    session.trace("request", "purpose=\(purpose.rawValue)")
    let finish: ConversationEngine.Completion = { [weak self, weak desk] result in
      guard let self, let desk, self.turn == token, self.conversation else { return }
      self.session.mark(result == nil ? "model failed" : "model complete")
      self.thinking = false
      self.cancelReply(keepCapture: self.conducting)
      guard desk.book.folder == selectedFolder, desk.book.buffer == self.project,
        desk.book.draft == raw
      else {
        self.stopConversation()
        return
      }
      guard let result else {
        let message: String
        if let report {
          message = VoiceBrief.compact(report, 400)
        } else if finalReview {
          message = "Luna couldn’t prepare the brief. Draft saved. Nothing sent."
        } else if self.conversationEngine.actualMode == .apple && !ConversationMode.appleAvailable {
          self.session.mark("Apple model unavailable")
          message = "Apple Intelligence is unavailable. Draft saved. Nothing sent."
            + (self.conducting ? " You can still ask “What’s running?”" : "")
        } else {
          message = "The conversation model is unavailable. I kept your draft. Nothing was sent."
        }
        self.nextTurn(message, desk)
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
        if self.conducting
          && ![
            "tasks", "status", "attention", "bots", "groups", "sessions", "projects", "workspaces",
            "runs", "read",
          ].contains(result.action ?? "")
        {
          self.state.summary = result.summary
          self.checkpoint("draft")
        }
        if more {
          self.infer(purpose, desk, question: question)
          return
        }
      }
      if self.conducting, ["propose", "open", "launch"].contains(result.action ?? "") {
        guard self.conversationEngine.actualMode == .hosted else {
          self.nextTurn("Say Orca review when you’re ready for Luna to choose a recipient.", desk)
          return
        }
        if self.translate(result, desk) { return }
      }
      if purpose == .brainstorm && self.translate(result, desk) { return }
      if finalReview
        && (self.conversationEngine.actualMode != .hosted || !(result.recipients ?? []).isEmpty
          || !["chat", ""].contains(result.action ?? "")
          || SpokenControl.delegation(String(VoiceBrief.lines(raw).last ?? "")))
      {
        self.nextTurn(
          result.clarification.isEmpty
            ? "Which bot should handle this? Nothing was sent." : result.clarification, desk)
        return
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
        self.localAnswer = nil
        self.session.lastReply = result.reply
        self.nextTurn(Self.spokenReply(result.reply), desk)
      }
    }
    conversationEngine.converse(mode, request) { [weak self] result in
      guard let self, self.turn == token, self.conversation else { return }
      if self.speechStarted || !self.partial.isEmpty {
        self.session.mark("result held during speech")
        self.deferredResult = { finish(result) }
      } else {
        finish(result)
      }
    }
  }
  @Published var listening = false
  @Published var partial = ""
  @Published var notice = ""
  private var audioObserver: NSObjectProtocol?
  private var recovery: DispatchWorkItem?
  private var readyGeneration: Int?
  private var retriedCapture = false
  private var pipeline: SpeechPipeline?
  private var deferredResult: (() -> Void)?
  private var speechTurn = SpeechTurn()
  private var interrupted = false
  private var playbackPaused = false
  private var speechStarted = false
  private let engine = AVAudioEngine()
  private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
  private var task: SFSpeechRecognitionTask?
  private var generation = 0
  private var silence: Timer?
  private var tapped = false
  var commit: ((String) -> Bool)?
  private var reply: ((String) -> Void)?
  @Published private(set) var speaking = false
  private var promptUtterance: AVSpeechUtterance? {
    didSet { speaking = promptUtterance != nil }
  }
  private var timeout: Timer?
  var busy: Bool { listening || speaker.active || reply != nil }
  func cancelReply(keepCapture: Bool = false) {
    guard reply != nil else { return }
    reply = nil
    promptUtterance = nil
    timeout?.invalidate()
    partial = ""
    if keepCapture && tapped && pipeline != nil && !speechStarted {
      // Synchronous handoffs can reuse the tap. Close it if no listener took over.
      DispatchQueue.main.async { [weak self] in
        guard let self, self.reply == nil, !self.interruptOnly, self.listening else { return }
        self.end()
      }
    } else {
      end()
    }
    speaker.stop()
  }
  func hush() {
    cancelReply()
    speaker.stop()
  }
  func prompt(_ text: String, completion: @escaping (String) -> Void) {
    hush()
    if listening && reviewed != nil { end() }
    reply = completion
    interrupted = false
    playbackPaused = false
    if text.isEmpty {
      openMicrophone()
      return
    }
    let u = SpeechSettings.current.utterance(text)
    promptUtterance = u
    playPrompt(u)
    if conducting && conversation && !listening && !keyboardInput { toggle() }
  }
  private func playPrompt(_ utterance: AVSpeechUtterance) {
    speaker.speak(utterance) { [weak self] ok in
      guard let self, self.promptUtterance === utterance else { return }
      if !ok { self.notice = "Speech failed. Check Voice Settings." }
      self.promptUtterance = nil
      guard self.reply != nil else { return }
      if self.listening && self.pipeline != nil {
        self.resetTimeout()
        return
      }
      if self.listening {
        let callback = self.reply
        self.reply = nil
        self.partial = ""
        self.end()
        self.reply = callback
      }
      self.openMicrophone()
    }
  }
  private func openMicrophone() {
    if !listening { toggle() }
    resetTimeout()
  }
  private func resetTimeout() {
    timeout?.invalidate()
    let token = turn
    timeout = Timer.scheduledTimer(
      withTimeInterval: capturing || thinking ? 40 : 16, repeats: false
    ) { [weak self] _ in
      guard let self, self.turn == token, self.reply != nil else { return }
      if self.speechStarted && self.pipeline != nil {
        self.resetTimeout()
        return
      }
      if self.wakeEnabled && self.partial.isEmpty && !self.thinking && self.pending == nil {
        if self.conversation { self.stopConversation() } else { self.cancelReply() }
        return
      }
      if !self.renewIdleCapture() { self.fail("Listening timed out. Finalized thoughts kept.") }
    }
  }
  private func renewIdleCapture() -> Bool {
    guard conversation, (continuous && capturing) || collecting || thinking, partial.isEmpty,
      let callback = reply
    else { return false }
    if pipeline != nil && engine.isRunning {
      resetTimeout()
      return true
    }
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
    muted = false
    if promptUtterance == nil { speaker.stop() }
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
        if self.conducting && self.conversation {
          self.beginLocalSpeech()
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
    speaker.stop()
    speaker.speak(SpeechSettings.current.utterance(String(text.prefix(350)))) { _ in }
  }
  private func fail(_ reason: String) {
    if conversation {
      session.mark("capture failed")
      stopConversation()
    } else if reply != nil { cancelReply() } else { end() }
    notice = reason
  }
  @discardableResult func end() -> Bool {
    if reply != nil {
      cancelReply()
      return true
    }
    speechStarted = false
    generation += 1
    recovery?.cancel()
    recovery = nil
    if let audioObserver {
      NotificationCenter.default.removeObserver(audioObserver)
      self.audioObserver = nil
    }
    silence?.invalidate()
    if tapped {
      if conducting { session.mark("capture stopped") }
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
  static func playbackStop(_ transcript: String) -> Bool {
    let words = transcript.lowercased().split { !$0.isLetter }.suffix(2).joined(separator: " ")
    return ["stop", "cancel", "orca stop", "orca cancel", "end voice", "can stop", "can cancel"]
      .contains(words)
  }

  static func productionAction(_ text: String) -> Bool {
    let words = text.lowercased().split { !$0.isLetter }.joined(separator: " ")
    return words.range(
      of:
        #"\b(deploy|release|publish|promote|ship|approve|authorize|enable|push|merge)\w*\b.{0,60}\b(prod|production|live)\b|\b(prod|production) (approval|deploy\w*|release|rollout)\b"#,
      options: .regularExpression) != nil
  }
  static func stopCommand(_ words: String) -> Bool {
    guard !words.contains(where: { "\"“”".contains($0) }) else { return false }
    return [
      "stop", "cancel", "orcastop", "orcacancel", "orcanstop", "orcancancel", "endvoice",
      "stoplistening", "pause", "orcapause", "mute", "orcamute", "cancelwork", "cancelthattask",
      "stopwork",
    ].contains(Conductor.key(words))
  }
  private func beginLocalSpeech() {
    if pipeline == nil { pipeline = SpeechPipeline() }
    pipeline?.setVocabulary(speechHints)
    guard let pipeline else {
      fail("Local speech engine unavailable. Check the Orca Voice install.")
      return
    }
    pipeline.receive = { [weak self] in self?.receiveSpeech($0) }
    pipeline.firstBuffer = { [weak self] id in
      guard let self, self.generation == id, self.listening else { return }
      self.readyGeneration = id
      self.retriedCapture = false
      self.session.trace("first audio buffer", "generation=\(id)")
    }
    pipeline.failed = { [weak self] in
      self?.fail("Local speech stopped. Check the Parakeet and Silero models.")
    }
    let node = engine.inputNode
    do {
      if !node.isVoiceProcessingEnabled { try node.setVoiceProcessingEnabled(true) }
    } catch {
      fail("Echo cancellation unavailable. Check the audio device.")
      return
    }
    // Keep the voice processor's output bus connected even during silent capture.
    _ = engine.mainMixerNode
    let format = node.outputFormat(forBus: 0)
    guard format.channelCount > 0, format.sampleRate > 0 else {
      fail("No microphone available.")
      return
    }
    let token = generation
    node.installTap(onBus: 0, bufferSize: 1024, format: nil) { [weak pipeline] buffer, _ in
      if let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 {
        var peak: Float = 0
        for i in stride(from: 0, to: Int(buffer.frameLength), by: 8) {
          peak = max(peak, abs(samples[i]))
        }
        Meter.shared.push(min(1, Double(peak) * 8))
      }
      pipeline?.push(buffer, id: token)
    }
    tapped = true
    do { try engine.start() } catch {
      fail("Could not start microphone.")
      return
    }
    session.mark("capture started")
    DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
      guard let self, self.generation == token, self.listening, self.readyGeneration != token else {
        return
      }
      self.session.mark("no audio buffers")
      guard !self.retriedCapture, !self.speaking, !self.thinking, self.reviewed == nil,
        !self.interruptOnly, let callback = self.reply else {
        self.fail("No microphone audio. Check the input device and try again.")
        return
      }
      self.retriedCapture = true
      self.cancelReply()
      self.reply = callback
      self.openMicrophone()
    }
    audioObserver = NotificationCenter.default.addObserver(
      forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
    ) { [weak self] _ in
      DispatchQueue.main.async { [weak self] in
        guard let self, self.generation == token, self.listening, self.conversation else { return }
        self.session.mark("audio route changed")
        guard self.reviewed == nil, self.pending == nil, !self.interruptOnly,
          !self.thinking, !self.speaking else {
          self.mute()
          self.notice = "Audio changed. Tap to resume and review again."
          return
        }
        self.recoverCapture(token)
      }
    }
  }

  private func recoverCapture(_ token: Int, attempt: Int = 0) {
    guard !engine.isRunning, recovery == nil else { return }
    let work = DispatchWorkItem { [weak self] in
      guard let self, self.generation == token, self.conversation, self.listening else { return }
      self.recovery = nil
      guard !self.engine.isRunning else { return }
      guard self.reviewed == nil, !self.interruptOnly, !self.speaking, !self.thinking else {
        self.mute()
        return
      }
      if (try? self.engine.start()) != nil && self.engine.isRunning {
        self.session.mark("capture recovered")
      } else if attempt < 2 {
        self.recoverCapture(token, attempt: attempt + 1)
      } else {
        self.fail("Microphone interrupted. Check the input and try again.")
      }
    }
    recovery = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: work)
  }

  private func receiveSpeech(_ event: SpeechPipeline.Event) {
    if event.kind == "ready" {
      session.stt = event.text
      session.mark("recognizer ready")
      return
    }
    guard event.id == generation, conversation, listening, reply != nil || interruptOnly else {
      session.trace("stale speech event")
      return
    }
    if event.kind == "noise" {
      session.trace("noise rejected", "voiced_ms=\(event.detection ?? 0)")
      return
    }
    if event.kind == "onset" {
      guard speechTurn.begin(event.segment) else {
        session.trace("duplicate onset")
        return
      }
      session.onset(event.detection)
      if dialogue == nil { attention?.refreshActivity() }
      session.trace("onset", "segment=\(event.segment) detection_ms=\(event.detection ?? 0)")
      speechStarted = true
      if !interruptOnly { resetTimeout() }
      return
    }
    guard speechTurn.accepts(event) else {
      session.trace("duplicate or stale event")
      return
    }
    session.trace(
      event.kind,
      "segment=\(event.segment) chars=\(event.text.count) voiced_ms=\(event.detection ?? 0)"
        + " silence_ms=\(event.silence ?? 0) decode_ms=\(event.decode ?? 0)"
        + " confidence=\(event.confidence ?? -1)")
    if event.kind == "speech" {
      if promptUtterance != nil {
        interrupted = true
        playbackPaused = dialogue != nil || speaker.pauseForSpeech()
        if !playbackPaused {
          promptUtterance = nil
          speaker.stop()
        }
        session.mark("playback interrupted")
      }
      return
    }
    if event.kind == "partial" {
      if partial.isEmpty { session.mark("first partial") }
      if !interruptOnly {
        resetTimeout()
        partial = event.text
      }
      return
    }
    guard event.kind == "final" || event.kind == "rejected" else { return }
    speechStarted = false
    partial = ""
    func ignore(_ reason: String) {
      session.mark(reason)
      if playbackPaused, promptUtterance != nil {
        if dialogue != nil || speaker.resumeAfterNoise() {
          interrupted = false
          session.mark("false interruption resumed")
        } else {
          promptUtterance = nil
          speaker.stop()
          session.mark("playback resume failed")
        }
      }
      playbackPaused = false
      let resume = deferredResult
      deferredResult = nil
      if !interruptOnly { resetTimeout() }
      resume?()
    }
    if event.kind == "rejected" {
      ignore("rejected " + (event.reason ?? "unknown"))
      return
    }
    session.final(event.silence ?? 0, event.decode ?? 0)
    var words = event.text.trimmingCharacters(in: .whitespacesAndNewlines)
    if speechTurn.echo(words) {
      ignore("playback echo rejected")
      return
    }
    if Self.stopCommand(words) {
      session.mark("stop command")
      interrupt(words)
      return
    }
    if UserDefaults.standard.bool(forKey: "voiceWake") {
      guard let prefix = words.range(of: #"(?i)^(?:hey[\s,]+)?orca\b[\s,.:!?-]*"#, options: .regularExpression)
      else {
        ignore("wake word missing")
        return
      }
      words.removeSubrange(prefix)
      let action = words.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " .!?"))
      if ["review", "execute", "undo", "reply", "recent", "routine", "complex", "standard"]
        .contains(action)
      {
        words = "Orca " + words
      }
    }
    if interruptOnly {
      ignore("execution monitor")
      return
    }
    guard let callback = reply else { return }
    if words.isEmpty || (!collecting && SpeechTurn.incidental(words)) {
      ignore("fragment or acknowledgment")
      return
    }
    if promptUtterance != nil {
      interrupted = true
      promptUtterance = nil
      speaker.stop()
      playbackPaused = false
    }
    if interrupted && reviewed != nil {
      session.mark("review interrupted")
      reviewedFolder = nil
      stopping = nil
      ownerAction = nil
      reviewed = nil
      route = nil
      workspaceRequest = nil
      pendingAction = nil
      compiled = ""
      if let desk = activeDesk,
        Self.executionCommands.contains(
          words.lowercased().trimmingCharacters(in: .punctuationCharacters)) || words.isEmpty
          || ReplayRequest(words) != nil
          || ["yes", "yessendit", "send", "sendit", "orcasend", "goahead", "startit", "openit"].contains(
            Conductor.key(words))
      {
        nextTurn("Review interrupted. Please repeat the request.", desk)
        return
      }
    }
    session.mark("turn accepted")
    cancelReply(keepCapture: reviewed == nil)
    callback(words)
  }
  private func begin() {
    guard let recognizer, recognizer.supportsOnDeviceRecognition else {
      fail("On-device US English dictation unavailable. You can type here.")
      return
    }
    let request = SFSpeechAudioBufferRecognitionRequest()
    request.contextualStrings = speechHints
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
        if self.promptUtterance != nil || self.interruptOnly {
          if let result, Self.playbackStop(result.bestTranscription.formattedString) {
            self.stopConversation()
          }
          return
        }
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

#if DIALOGUE_FIXTURE
extension Voice {
  func replay(_ words: String, segment: Int, callback: @escaping (String) -> Void) {
    reply = callback
    listening = true
    let playback = words.hasPrefix("<")
    let text = playback ? String(words.drop(while: { $0 != ">" }).dropFirst()).trimmingCharacters(in: .whitespaces) : words
    func emit(_ kind: String) {
      receiveSpeech(.init(id: generation, segment: segment, reason: nil, confidence: nil,
        kind: kind, text: text, silence: nil, decode: nil, detection: nil))
    }
    if playback {
      precondition(reviewed != nil)
      promptUtterance = AVSpeechUtterance(string: cue)
      speechTurn.playing(cue)
    }
    emit("onset")
    if playback { emit("speech") }
    emit(words == "<rejected>" ? "rejected" : "final")
    if playback {
      if reviewed != nil { precondition(!interrupted) }
      interrupted = false
      promptUtterance = nil
      speechTurn = SpeechTurn()
    }
  }
}
#endif

extension Voice {
  private func vocabulary(_ desk: Desk) -> VoiceVocabulary {
    if let vocabulary = attention?.vocabulary, vocabulary.folder == desk.book.folder {
      return vocabulary
    }
    return VoiceVocabulary(folder: desk.book.folder)
  }

  private var speechHints: [String] {
    guard let desk = activeDesk, let attention else { return [] }
    return vocabulary(desk).hints(attention.directory, recent: recentNames)
  }

  private func report(_ text: String, _ desk: Desk) {
    sayLocal(LocalAnswer(brief: text, detail: text, explanation: text), desk)
  }

  private func sayLocal(_ result: LocalAnswer, _ desk: Desk) {
    localAnswer = result
    subject = result.entity
    activityScope = result.scope
    if dialogue == nil { attention?.refreshActivity() }
    session.lastReply = result.detail.isEmpty ? result.brief : result.detail
    if !result.detail.isEmpty && result.detail != result.brief {
      desk.showInteraction("detail", result.detail, target: result.entity)
    }
    nextTurn(result.brief, desk)
  }

  private func fresh(_ ticket: UUID, _ desk: Desk, _ folder: String) -> Bool {
    conversation && turn == ticket && desk.book.folder == folder && desk.book.buffer == project
  }

  private func explain(_ topic: String, _ desk: Desk) -> Bool {
    let intent = Conductor.key(topic)
    if ["canyouspeakinenglish","englishplease","speakinenglish","speakenglish"].contains(intent) {
      nextTurn("Yes, I’ll speak English.", desk)
      return true
    }
    if let localAnswer {
      if ["whatdoesthatevenmean","whatdoesthatmean","whatdoyoumean","explainthat","why",
          "tellmemore","moredetails","details"].contains(intent) {
        let details = ["tellmemore","moredetails","details"].contains(intent)
        nextTurn(details ? localAnswer.detail : localAnswer.explanation, desk)
        return true
      }
    }
    let directory = attention?.directory ?? Conductor(bots: [], groups: [], sessions: [])
    guard let answer = directory.localAnswer(topic, vocabulary: vocabulary(desk),
      previous: localAnswer?.entity) else { return false }
    session.route(nil, "Local Orca context")
    subject = answer.entity
    activityScope = answer.scope
    if dialogue == nil { attention?.refreshActivity() }
    guard attention?.unavailable == false else {
      sayLocal(LocalAnswer(brief: "Orca’s session list is incomplete.",
        detail: "I couldn't verify current Orca activity.",
        explanation: "The session list is unavailable or truncated."), desk)
      return true
    }
    guard answer.backlog else { sayLocal(answer, desk); return true }
    guard let scope = answer.scope, let breathe else {
      sayLocal(answer.withTasks(nil), desk)
      return true
    }
    if let activity = attention?.activity, !activity.failed, let snapshot = activity.snapshot,
      snapshot.scope == scope, Date().timeIntervalSince(snapshot.fetched) < 3 {
      sayLocal(answer.withTasks(snapshot.tasks.map { ["title": $0.title, "status": $0.state] }), desk)
      return true
    }
    let ticket = turn
    let folder = desk.book.folder
    showOperation("Searching BreatheMCP backlog")
    breathe.queue.async {
      let tasks = try? breathe.tasks(scope)
      DispatchQueue.main.async {
        guard self.fresh(ticket, desk, folder) else { return }
        self.sayLocal(answer.withTasks(tasks), desk)
      }
    }
    return true
  }

  private func proposeAction(_ target: VoiceAction.Target, _ desk: Desk) {
    guard connected, breathe != nil else {
      nextTurn("Reconnect to Breathe before reviewing this request.", desk)
      return
    }
    switch target {
    case .chat(let route, _): subject = route.label
    case .peer(let peer, _): subject = peer.scope
    case .control(let request): subject = request.name
    case .note(let scope, _): subject = scope
    case .alias(_, let term): subject = term
    }
    let action = VoiceAction(target: target, folder: desk.book.folder)
    pendingAction = action
    reviewed = desk.book.draft
    nextTurn(action.description + ". Say " + action.confirmation + " or no.", desk)
  }

  private func performAction(_ action: VoiceAction, _ command: String, _ snapshot: String?, _ desk: Desk) {
    let raw = desk.book.draft
    guard command == action.confirmation, action.valid, snapshot == raw, connected,
      let breathe, desk.book.folder == action.folder, project == desk.book.buffer,
      desk.record("authorized", action.description, target: action.delivery.uuidString)
    else {
      nextTurn("Review dismissed. Nothing requested.", desk)
      return
    }
    let ticket = turn
    let authorized = stillAuthorized(ticket, raw)
    switch action.target {
    case .peer: showOperation("Sending via BreatheMCP")
    case .chat: showOperation("Sending via Orca")
    case .control: showOperation("Updating Orca")
    case .note: showOperation("Saving project decision")
    case .alias: showOperation("Updating vocabulary")
    }
    monitorDispatch()
    breathe.queue.async {
      let response = action.perform(breathe, authorized: authorized)
      DispatchQueue.main.async {
        guard self.conversation, self.turn == ticket else { return }
        self.endMonitor()
        if self.dialogue == nil { self.attention?.update(force: true) }
        if response.contains("accepted the message") { self.session.dispatches += 1 }
        self.nextTurn(response, desk)
      }
    }
  }

  private func directRequest(_ words: String, _ command: String, _ desk: Desk) -> Bool {
    let folder = desk.book.folder
    let ticket = turn
    let scope = CodexProjects.reportScope(folder)
    let clean = command.replacingOccurrences(of: #"^(?:hey )?orca[ ,]+"#, with: "", options: .regularExpression)
    if let prefix = ["search project memory for ", "what did we decide about ",
      "what did i tell you about "].first(where: { clean.hasPrefix($0) }) {
      let query = String(clean.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
      guard let breathe, Breathe.embedded, !scope.isEmpty else {
        nextTurn("Connect this folder to embedded memory first.", desk)
        return true
      }
      guard !query.isEmpty, query.utf16.count <= 160 else {
        nextTurn("Give me a short topic to search for.", desk)
        return true
      }
      let revision = desk.projectRevision
      showOperation("Searching project memory")
      breathe.queue.async {
        let matches = breathe.searchProject(folder, scope: scope, query: query)
        DispatchQueue.main.async {
          guard self.conversation, self.turn == ticket else { return }
          guard self.fresh(ticket, desk, folder), revision == desk.projectRevision,
            CodexProjects.scope(folder) == scope, let matches else {
            self.nextTurn("Project memory unavailable. Check the selected folder.", desk)
            return
          }
          guard let first = matches.first else {
            self.nextTurn("No matching project memory found.", desk)
            return
          }
          let detail = matches.map { "\($0.date) [\($0.id)] \($0.excerpt)" }.joined(separator: "\n")
          self.sayLocal(LocalAnswer(brief: "Saved \(first.date). " + VoiceBrief.compact(first.excerpt, 240),
            detail: detail, explanation: detail), desk)
        }
      }
      return true
    }
    if clean.hasPrefix("remember for codex ") {
      guard let connectedScope = CodexProjects.scope(folder) else {
        nextTurn("Connect this folder in Memory settings first.", desk)
        return true
      }
      let text = words.replacingOccurrences(
        of: #"(?i)^\s*(?:(?:hey )?orca[ ,]+)?remember for codex[ ,]+"#, with: "", options: .regularExpression
      ).trimmingCharacters(in: .whitespacesAndNewlines)
      guard text != words, !text.isEmpty, text.count <= 400, !OwnerAction.protected(text) else {
        nextTurn("Use a short project decision without sensitive details.", desk)
        return true
      }
      proposeAction(.note(connectedScope, text), desk)
      return true
    }
    if clean.hasPrefix("remember alias ") || clean.hasPrefix("forget alias ") {
      let remove = clean.hasPrefix("forget alias ")
      let text = String(clean.dropFirst((remove ? "forget alias " : "remember alias ").count))
      let parts = text.components(separatedBy: " as ")
      guard !folder.isEmpty, parts.count == (remove ? 1 : 2),
        parts.allSatisfy({ !$0.isEmpty && $0.count <= 60 && $0.allSatisfy { $0.isLetter || $0.isNumber || $0 == " " } })
      else { nextTurn("Select a project and say remember alias, the phrase, then as and the name.", desk); return true }
      if remove {
        proposeAction(.alias(parts[0], nil), desk)
      } else {
        let directory = attention?.directory ?? Conductor(bots: [], groups: [], sessions: [])
        let names = directory.bots.map(\.name) + vocabulary(desk).repositories + vocabulary(desk).workspaces
          + directory.sessions.filter { $0.hostId == "local" }.map(\.workspace)
        let matches = Set(names.filter { Conductor.key($0) == Conductor.key(parts[1]) })
        guard matches.count == 1, let match = matches.first else {
          nextTurn("Name one known local bot, repository or workspace.", desk)
          return true
        }
        proposeAction(.alias(parts[0], match), desk)
      }
      return true
    }
    if ["project decisions","recent decisions","what did we decide","project tasks","project evidence",
      "codex memory","project memory","codex handoff"].contains(clean) {
      guard let breathe, !scope.isEmpty else {
        nextTurn("Select a project and connect Breathe first.", desk)
        return true
      }
      showOperation("Loading BreatheMCP context")
      breathe.queue.async {
        let lines = try? breathe.projectReport(scope, query: clean)
        DispatchQueue.main.async {
          guard self.fresh(ticket, desk, folder) else { return }
          guard let lines else { self.nextTurn("Project context unavailable.", desk); return }
          let detail = lines.joined(separator: ". ")
          self.sayLocal(LocalAnswer(brief: VoiceBrief.compact(lines.first ?? "No entries for this project.", 280),
            detail: detail, explanation: detail), desk)
        }
      }
      return true
    }
    if ["list breathe agents","breathe agents","list breathe peers","list breath agents","breath agents"].contains(clean) {
      peers = []
      guard let breathe, !scope.isEmpty else {
        nextTurn("Select a project and connect Breathe first.", desk)
        return true
      }
      showOperation("Finding BreatheMCP agents")
      breathe.queue.async {
        let peers = try? breathe.peers(scope)
        DispatchQueue.main.async {
          guard self.fresh(ticket, desk, folder) else { return }
          self.peers = peers ?? []
          self.peersUntil = ProcessInfo.processInfo.systemUptime + 90
          let labels = self.peers.enumerated().map { "Agent \($0.offset + 1). " + $0.element.label }
          self.report(peers == nil ? "Breathe agents unavailable." :
            labels.isEmpty ? "No active claims found for \(scope)." : labels.joined(separator: ". "), desk)
        }
      }
      return true
    }
    if clean.hasPrefix("message breathe ") || clean.hasPrefix("message breath ") || clean.hasPrefix("message orca ") {
      let original = words.replacingOccurrences(of: #"(?i)^(?:hey )?orca[ ,]+"#, with: "", options: .regularExpression)
      guard let split = original.range(of: #"[ ,]+saying[ ,]+"#, options: [.regularExpression,.caseInsensitive])
      else {
        nextTurn("Name a Breathe agent number or an Orca bot or chat, then say saying and the message.", desk)
        return true
      }
      let target = original[..<split.lowerBound].lowercased()
        .replacingOccurrences(of: "message breath ", with: "message breathe ", options: .anchored)
      let body = String(original[split.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
      guard !body.isEmpty, body.count <= 400, !body.hasPrefix("-"),
        !Self.productionAction(body), !OwnerAction.protected(body)
      else { nextTurn("Use a short message. Review sensitive actions in Orca.", desk); return true }
      if target.hasPrefix("message breathe ") {
        let number = target.replacingOccurrences(of: "message breathe agent ", with: "", options: .anchored)
          .trimmingCharacters(in: .punctuationCharacters)
        let index = ["one","two","three","four","five"].firstIndex(of: number)
          ?? ["1","2","3","4","5"].firstIndex(of: number) ?? -1
        guard peers.indices.contains(index), peers[index].scope == scope,
          ProcessInfo.processInfo.systemUptime < peersUntil else {
          nextTurn("Say list Breathe agents first, then message Breathe agent one saying your message.", desk)
          return true
        }
        proposeAction(.peer(peers[index], body), desk)
      } else {
        let bot = target.hasPrefix("message orca bot ")
        let prefix = bot ? "message orca bot " : "message orca chat "
        guard target.hasPrefix(prefix), let attention, !attention.unavailable,
          let route = try? attention.directory.resolve([(bot ? "bot:" : "session:") + target.dropFirst(prefix.count)])
        else { nextTurn("Name one available Orca bot or chat. Nothing sent.", desk); return true }
        proposeAction(.chat(route, body), desk)
      }
      return true
    }
    if clean.hasPrefix("message breathe") || clean.hasPrefix("message orca") {
      nextTurn("Name one Breathe agent number or Orca bot or chat, then say saying and the message.", desk)
      return true
    }
    if ["confirm change","confirm message","confirm memory"].contains(clean) {
      nextTurn("There's no current request.", desk)
      return true
    }
    if ["app status","orca app status","runtime status","is orca running"].contains(clean) {
      showOperation("Checking Orca")
      DispatchQueue.global(qos: .userInitiated).async {
        let text = OrcaControl.health()
        DispatchQueue.main.async {
          guard self.fresh(ticket, desk, folder) else { return }
          self.report(text, desk)
        }
      }
      return true
    }
    if ["windows", "list windows", "which window is active", "unread workspaces",
        "list unread workspaces", "workspace status"].contains(clean) {
      let windows = clean.contains("window")
      showOperation("Reading Orca state")
      DispatchQueue.global(qos: .userInitiated).async {
        let rows = OrcaControl.list(windows, call: AgentFeed.call)
        DispatchQueue.main.async {
          guard self.fresh(ticket, desk, folder) else { return }
          guard let rows else { self.nextTurn("Orca state unavailable.", desk); return }
          let labels = rows.compactMap { row -> String? in
            if windows {
              guard let title = row["title"] as? String else { return nil }
              return (row["focused"] as? Bool == true ? "Active, " : "") + VoiceBrief.compact(title, 70)
            }
            guard row["hostId"] as? String == "local", let name = row["displayName"] as? String,
              !clean.contains("unread") || row["isUnread"] as? Bool == true else { return nil }
            return name + ", " + (row["workspaceStatus"] as? String ?? "no status")
          }
          let text = labels.isEmpty ? "No matches." : labels.prefix(4).joined(separator: ". ")
          let detail = labels.isEmpty ? text : labels.prefix(12).joined(separator: ". ")
          self.sayLocal(LocalAnswer(brief: text, detail: detail, explanation: detail), desk)
        }
      }
      return true
    }
    if let (operation, name) = OrcaControl.parse(clean) {
      showOperation("Checking Orca")
      DispatchQueue.global(qos: .userInitiated).async {
        let control = OrcaControl.lookup(operation, name)
        DispatchQueue.main.async {
          guard self.fresh(ticket, desk, folder) else { return }
          guard let control else {
            self.nextTurn("I couldn't verify one matching local target. Nothing changed.", desk)
            return
          }
          self.proposeAction(.control(control), desk)
        }
      }
      return true
    }
    return false
  }
}
