import AVFoundation
import Speech

final class Voice: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
  @Published private(set) var conversation = false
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
  private var pending: UUID?
  private var project = ""
  private weak var activeDesk: Desk?
  private var previousRecipients: [String] = []
  typealias Dialogue = (String, @escaping (String) -> Void) -> Void
  private let dialogue: Dialogue?
  weak var attention: Attention?
  @Published private(set) var target: AgentFeed.Agent?
  @Published private(set) var reviewed: String?
  @Published private(set) var cue = ""
  private var choices: [AgentFeed.Agent] = []
  private var inventoryPages = ArraySlice<String>()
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

  private let breathe: Breathe?
  private var state = Breathe.State()
  private var connected = false
  private var interruptOnly = false
  private func monitorDispatch() {
    guard dialogue == nil else { return }
    interruptOnly = true
    toggle()
  }
  private func endMonitor() {
    guard interruptOnly else { return }
    interruptOnly = false
    partial = ""
    end()
  }
  private func stillAuthorized(_ ticket: UUID, _ raw: String) -> () -> Bool {
    { [weak self] in
      DispatchQueue.main.sync {
        guard let self else { return false }
        return self.conversation && self.turn == ticket && self.connected
          && self.activeDesk?.book.draft == raw && self.activeDesk?.book.buffer == self.project
      }
    }
  }
  private var statuses = [String: String]()
  private var checking = false
  init(breathe: Breathe? = nil, dialogue: Dialogue? = nil) {
    self.breathe = breathe
    self.dialogue = dialogue
    super.init()
  }
  private func checkpoint(_ stage: String) {
    guard conducting, connected, let breathe else { return }
    state.stage = stage
    state.recipients = previousRecipients
    let snapshot = state
    let scope = Breathe.scope(mode)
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
    let scope = Breathe.scope(mode)
    let ticket = turn
    let session = state.session
    if spoken { cue = "Checking Breathe…" }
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
          self.nextTurn(
            lines.isEmpty ? "No voice tasks." : lines.prefix(5).joined(separator: ". "), desk)
        }
      }
    }
  }

  func startConversation(_ desk: Desk) {
    guard !busy, !conversation, attention?.sending != true else { return }
    if conducting {
      if mode == .local && dialogue == nil { conversationEngine.prepareLocal() }
      activeDesk = desk
      desk.book.voiceBuffer = "orca-voice:" + mode.rawValue
    }
    project = desk.book.buffer
    conversation = true
    if conducting {
      guard let breathe else {
        nextTurn("I'm listening.", desk)
        return
      }
      let scope = Breathe.scope(mode)
      let ticket = turn
      state = Breathe.State()
      statuses = [:]
      connected = false
      cue = "Resuming with Breathe…"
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
    endMonitor()
    conversationEngine.closeLocal()
    pipeline?.stop()
    pipeline = nil
    activeDesk?.book.voiceBuffer = nil
    activeDesk = nil
    previousRecipients = []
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
    workspaceRequest = nil
    route = nil
    pendingBrief = ""
    ownerAction = nil
    workers = []
    inventoryPages = []
    stopping = nil
    updates = []
    cue = ""
    turn = UUID()
    hush()
  }
  func continueConversation(_ job: Job, _ desk: Desk) -> Bool {
    guard conversation, job.id == pending else { return false }
    pending = nil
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
    if !speechStarted && promptUtterance == nil && !interruptOnly && !thinking && capturing
      && listening
      && partial.isEmpty
      && !updates.isEmpty && reviewed == nil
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
      if Self.stopCommand(command) {
        self.stopConversation()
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
    let approvedRoute = route
    let worker = stopping
    stopping = nil
    let owner = ownerAction
    ownerAction = nil
    let workspace = workspaceRequest
    workspaceRequest = nil
    reviewed = nil
    route = nil
    if conducting {
      if ["reconnect", "reconnect to breathe", "reconnect to breath"].contains(command) {
        stopConversation()
        startConversation(desk)
        return
      }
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
        let scope = Breathe.scope(mode)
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
        cue = "Contacting Orca…"
        guard let breathe else {
          nextTurn("Breathe unavailable.", desk)
          return
        }
        let scope = Breathe.scope(mode)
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
        cue = "Sending to " + approvedRoute.label
        guard let breathe else {
          nextTurn("Breathe unavailable.", desk)
          return
        }
        checkpoint("dispatch pending")
        monitorDispatch()
        attention.deliver(
          approvedRoute, brief: brief, desk: desk, breathe: breathe, scope: Breathe.scope(mode),
          session: state.session, authorized: stillAuthorized(ticket, raw)
        ) { [weak self] chats, message in
          guard let self, self.conversation, self.turn == ticket else { return }
          self.endMonitor()
          if chats.count == approvedRoute.chats.count {
            self.previousRecipients = approvedRoute.names
            self.state.summary = ""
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
      if (workspace != nil || approvedRoute != nil || owner != nil || worker != nil)
        && ["no", "no thanks", "don't send", "reject"].contains(command)
      {
        compiled = ""
        pendingBrief = ""
        nextTurn("Nothing sent. What would you like to change?", desk)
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
        desk.book.draft = ""
        desk.book.notes?[project] = nil
        pendingBrief = ""
        previousRecipients = []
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
      if !["orca reply", "orca undo", "scratch that", "orca scratch that", "orca recent"].contains(
        command)
      {
        priorDraft = raw
        priorNote = desk.book.notes?[project]
        pendingBrief = ""
        if VoiceBrief.lines(raw).last != words {
          desk.book.draft = raw.isEmpty ? words : raw + "\n" + words
        }
        guard desk.warning.isEmpty else {
          stopConversation()
          return
        }
        if mode == .capture { nextTurn("", desk) } else { infer(.brainstorm, desk) }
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

  private func readInventoryPage(_ desk: Desk) {
    guard let line = inventoryPages.popFirst() else {
      nextTurn("No more entries. Ask for a fresh list.", desk)
      return
    }
    nextTurn(line + (inventoryPages.isEmpty ? "" : ". Say next page for more."), desk)
  }

  private func answer(_ topic: String, _ desk: Desk) -> Bool {
    if Conductor.key(topic) == "nextpage" {
      readInventoryPage(desk)
      return true
    }
    inventoryPages = []
    if ["workers", "listworkers", "activeworkers"].contains(Conductor.key(topic)) {
      let ticket = turn
      DispatchQueue.global(qos: .userInitiated).async {
        let active = SupervisedWorker.active()
        DispatchQueue.main.async {
          guard self.conversation, self.turn == ticket else { return }
          self.workers = active ?? []
          self.listedAt = Date()
          let lines = self.workers.prefix(5).enumerated().map {
            "Worker " + String($0.offset + 1) + ". " + $0.element.label
          }
          self.nextTurn(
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
      let scope = Breathe.scope(mode)
      cue = "Checking task evidence…"
      breathe.queue.async {
        let report = try? breathe.evidence(scope)
        DispatchQueue.main.async {
          guard self.conversation, self.turn == ticket else { return }
          self.nextTurn(report ?? "I couldn't verify task evidence with Breathe.", desk)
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
      nextTurn(inbox.prefix(4).map(\.spoken).joined(separator: ". "), desk)
      return true
    }
    if let directory = attention?.directory, let result = directory.answer(topic) {
      nextTurn(attention?.unavailable == true ? "Orca's session list is incomplete." : result, desk)
      return true
    }
    guard
      [
        "projects", "listprojects", "whatprojectsdoihave", "workspaces", "worktrees",
        "listworkspaces", "listworktrees", "runs", "listruns",
      ].contains(Conductor.key(topic))
    else { return false }
    let ticket = turn
    cue = "Checking Orca…"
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

  private func propose(_ destination: Conductor.Route, _ brief: String, _ desk: Desk) {
    pendingBrief = ""
    route = destination
    compiled = brief
    reviewed = desk.book.draft
    let intro = destination.chats.count > 1 ? "Send separately to " : "Send to "
    nextTurn(
      intro + destination.label + " and track in Breathe? " + brief + " Say yes or no.", desk)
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
      cue = "Finding the workspace…"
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
        nextTurn(lines.joined(separator: ". "), desk)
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
    let prior =
      valid.map { $0.summary + "\nAssistant: " + $0.reply }
      ?? (conducting && connected ? state.summary : "")
    let offset = valid?.source.count ?? 0
    let remaining = raw.dropFirst(offset)
    let chunk = String(remaining.prefix(5000))
    let more = remaining.count > chunk.count
    let request = ConversationRequest(
      purpose: more ? .compact : purpose, summary: prior,
      recent: report ?? (chunk.isEmpty ? String(raw.suffix(2400)) : chunk),
      conducting: conducting && !more && purpose == .brainstorm)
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
      if self.speechStarted || !self.partial.isEmpty { return }
      self.cancelReply()
      guard desk.book.buffer == self.project, desk.book.draft == raw else {
        self.stopConversation()
        return
      }
      guard let result else {
        self.nextTurn(
          report.map { VoiceBrief.compact($0, 400) }
            ?? "The conversation model is unavailable. I kept your draft. Nothing was sent.",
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
          self.infer(purpose, desk)
          return
        }
      }
      if purpose == .brainstorm && self.translate(result, desk) { return }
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
  private var pipeline: SpeechPipeline?
  private var interrupted = false
  private var speechStarted = false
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
    interrupted = false
    let u = AVSpeechUtterance(string: text)
    promptUtterance = u
    speaker.speak(u)
    if conducting && conversation { toggle() }
  }
  func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance)
  {
    DispatchQueue.main.async {
      guard utterance === self.promptUtterance, self.reply != nil else { return }
      self.promptUtterance = nil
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
    if promptUtterance == nil { speaker.stopSpeaking(at: .immediate) }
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
    speechStarted = false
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
    [
      "stop", "cancel", "orcastop", "orcacancel", "orcanstop", "orcancancel", "endvoice",
      "stoplistening",
    ].contains(Conductor.key(words))
  }
  private func beginLocalSpeech() {
    if pipeline == nil { pipeline = SpeechPipeline() }
    guard let pipeline else {
      fail("Local speech engine unavailable. Check the Orca Voice install.")
      return
    }
    pipeline.receive = { [weak self] in self?.receiveSpeech($0) }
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
    let format = node.outputFormat(forBus: 0)
    guard format.channelCount > 0, format.sampleRate > 0 else {
      fail("No microphone available.")
      return
    }
    let token = generation
    node.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak pipeline] buffer, _ in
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
    do { try engine.start() } catch { fail("Could not start microphone.") }
  }
  private func receiveSpeech(_ event: SpeechPipeline.Event) {
    guard event.id == generation, conversation, listening else { return }
    if event.kind == "onset" {
      speechStarted = true
      if promptUtterance != nil {
        interrupted = true
        promptUtterance = nil
        speaker.stopSpeaking(at: .immediate)
      }
      resetTimeout()
      return
    }
    if Self.stopCommand(event.text) && event.kind == "final" {
      stopConversation()
      return
    }
    if event.kind == "partial" {
      resetTimeout()
      if !interruptOnly { partial = event.text }
      return
    }
    guard event.kind == "final" else { return }
    speechStarted = false
    partial = ""
    guard !interruptOnly, let callback = reply else { return }
    let words = event.text.trimmingCharacters(in: .whitespacesAndNewlines)
    if interrupted && reviewed != nil {
      stopping = nil
      ownerAction = nil
      reviewed = nil
      route = nil
      workspaceRequest = nil
      compiled = ""
      if let desk = activeDesk,
        words.isEmpty
          || ["yes", "send", "sendit", "goahead", "startit", "openit"].contains(
            Conductor.key(words))
      {
        nextTurn("Review interrupted. Please repeat the request.", desk)
        return
      }
    }
    guard !words.isEmpty else {
      resetTimeout()
      return
    }
    cancelReply()
    callback(words)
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
