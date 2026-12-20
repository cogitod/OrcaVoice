import Combine
import Foundation

enum Decision: Equatable {
  case edit(String)
  case question(String)
  init?(_ text: String) {
    let first = String(text.prefix(while: { !$0.isNewline }))
    for prefix in ["NEED_EDIT: ", "NEED_INPUT: "] where first.hasPrefix(prefix) {
      let detail = String(first.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
      guard !detail.isEmpty else { return nil }
      self =
        prefix == "NEED_EDIT: " && detail.count <= 120
        ? .edit(detail) : .question(String(detail.prefix(150)))
      return
    }
    return nil
  }
  var detail: String {
    switch self {
    case .edit(let s), .question(let s): return s
    }
  }
}

struct Challenge {
  let id: UUID
  let phrase: String
  let deadline: Date
  init(id: UUID, now: Date = Date()) {
    self.id = id
    phrase =
      "approve " + ["blue", "green", "red", "gold", "purple", "silver"].randomElement()! + " " + [
        "river", "garden", "ocean", "forest", "mountain", "valley",
      ].randomElement()!
    deadline = now.addingTimeInterval(45)
  }
  func accepts(_ words: String, for job: Job, now: Date = Date()) -> Bool {
    guard id == job.id, job.phase == .blocked, case .edit = Decision(job.answer), !job.edit,
      now < deadline
    else { return false }
    return words.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " .!?")) == phrase
  }
}

extension Journal {
  // Never use the current folder, current draft or another job's context to resume a decision.
  mutating func resolve(_ id: UUID, reply: String?, approval: Challenge? = nil) -> Bool {
    guard let i = jobs.firstIndex(where: { $0.id == id && $0.phase == .blocked }),
      let decision = Decision(jobs[i].answer)
    else { return false }
    let original = jobs[i]
    guard let reply else {
      jobs[i].phase = .stopped
      return true
    }
    let edit: Bool
    switch decision {
    case .edit:
      guard approval?.accepts(reply, for: original) == true else { return false }
      edit = true
    case .question:
      guard !reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
      edit = false
    }
    jobs[i].phase = .answered
    jobs[i].log.append(edit ? "Approved one local edit turn" : "Answered in read-only mode")
    let request =
      edit
      ? "Only perform this approved local change: " + decision.detail
      : "Continue the original request. My answer: " + reply
    let context =
      original.context + "\nOriginal request: " + original.request + "\nBlocked on: "
      + original.answer
    jobs.insert(
      Job(
        folder: original.folder, request: request, edit: edit,
        context: VoiceBrief.compact(context, 8000), effort: original.effort), at: 0)
    return true
  }
}

struct AgentFeed: Decodable {
  struct Result: Decodable {
    let agents: [Agent]
    let truncated: Bool?
  }
  struct Agent: Decodable, Identifiable {
    let paneKey: String, state: String, repo: String?, title: String?, workspace: String
    let orcaSessionId: String?, kind: String?, hostId: String?, lastAssistantMessage: String?
    var id: String { paneKey }
    var canMessage: Bool {
      kind == "chat" && hostId == "local" && orcaSessionId.flatMap(UUID.init(uuidString:)) != nil
        && ["working", "done"].contains(state)
    }
    var name: String {
      let title = title ?? workspace
      return (repo == nil || repo == title ? title : label) + " · "
        + String((orcaSessionId ?? id).prefix(6))
    }
    var label: String {
      String((repo ?? workspace).prefix(36)) + " · " + String((title ?? workspace).prefix(64))
    }
  }
  let ok: Bool, result: Result
  var blocked: [Agent] { result.agents.filter { ["blocked", "waiting"].contains($0.state) } }
  static func read() -> AgentFeed? {
    guard let data = call(["agent", "list"]),
      let feed = try? JSONDecoder().decode(Self.self, from: data), feed.ok
    else { return nil }
    return feed
  }
  static func call(_ args: [String]) -> Data? {
    if DesktopRuntime.enabled && args.first == "agent" && args.count > 1 && args[1] != "launch" {
      return DesktopRuntime.agent(args)
    }
    let p = Process()
    let pipe = Pipe()
    guard
      let cli = ["/usr/local/bin/orca", "/opt/homebrew/bin/orca"].first(where: {
        FileManager.default.isExecutableFile(atPath: $0)
      })
    else { return nil }
    p.executableURL = URL(fileURLWithPath: cli)
    p.arguments = args + ["--environment", "local", "--json"]
    p.environment = [
      "HOME": NSHomeDirectory(), "PATH": "/opt/homebrew/bin:/usr/local/bin:/bin:/usr/bin",
    ]
    p.standardOutput = pipe
    p.standardError = FileHandle.nullDevice
    p.standardInput = FileHandle.nullDevice
    do { try p.run() } catch { return nil }
    DispatchQueue.global().asyncAfter(deadline: .now() + 8) { if p.isRunning { p.terminate() } }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return p.terminationStatus == 0 ? data : nil
  }
}

struct DispatchReview: Identifiable {
  let id = UUID()
  let target: AgentFeed.Agent
  let prompt: String
  let folder: String
  var source: String? = nil
  func arguments(_ feed: AgentFeed) -> [String]? {
    guard feed.ok, feed.result.truncated != true, target.canMessage,
      let address = target.orcaSessionId, !prompt.isEmpty,
      !prompt.hasPrefix("-"),
      feed.result.agents.contains(where: {
        $0.canMessage && $0.id == target.id && $0.orcaSessionId == address
          && $0.repo == target.repo && $0.workspace == target.workspace && $0.title == target.title
      })
    else { return nil }
    return ["agent", "send", "--id", "orca_session_id:" + address, "--text", prompt]
  }
  func accepted(_ data: Data) -> Bool { receiptID(data) != nil }
  func receiptID(_ data: Data) -> String? {
    guard let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      body["ok"] as? Bool == true,
      let result = body["result"] as? [String: Any], result["status"] as? String == "accepted",
      let receipt = result["receipt"] as? [String: Any], let address = target.orcaSessionId,
      receipt["orcaSessionId"] as? String == address, let id = receipt["requestId"] as? String,
      !id.isEmpty
    else { return nil }
    return id
  }
}

final class Attention: ObservableObject {
  let activity = VoiceActivity()
  var vocabulary = VoiceVocabulary(folder: "")
  @Published var directory = Conductor(bots: [], groups: [], sessions: [])
  @Published var sessions: [AgentFeed.Agent] = []
  @Published var sending = false
  @Published var delivery = ""
  var inbox: [DesktopRuntime.Item]?
  func send(_ review: DispatchReview, completion: ((String) -> Void)? = nil) {
    let raw = review.source ?? review.prompt
    guard !sending, let desk, desk.book.folder == review.folder, desk.book.draft == raw
    else {
      completion?("Draft changed. Review again.")
      return
    }
    sending = true
    delivery = "Checking " + review.target.name
    DispatchQueue.global(qos: .userInitiated).async {
      let args = AgentFeed.read().flatMap(review.arguments)
      let result = args.flatMap(AgentFeed.call)
      let ok = result.map(review.accepted) ?? false
      DispatchQueue.main.async {
        self.sending = false
        if ok {
          self.delivery = "Accepted by " + review.target.name
          if desk.book.drafts[review.folder] == raw {
            desk.book.drafts[review.folder] = ""
            desk.book.notes?[review.folder] = nil
          }
        } else {
          self.delivery =
            args == nil
            ? "Target unavailable or changed. Review before sending."
            : "Delivery uncertain. Check the chat before trying again."
        }
        completion?(self.delivery)
      }
    }
  }
  @Published var agents: [AgentFeed.Agent] = []
  @Published var unavailable = false
  @Published var challenge: Challenge?
  @Published var answering: UUID?

  @Published var auto = UserDefaults.standard.bool(forKey: "voiceDecision") {
    didSet {
      UserDefaults.standard.set(auto, forKey: "voiceDecision")
      if !auto { cancel() }
    }
  }
  @Published var alerts = (UserDefaults.standard.object(forKey: "blockAlerts") as? Bool) ?? true {
    didSet {
      UserDefaults.standard.set(alerts, forKey: "blockAlerts")
      if !alerts && requesting { dismissRequest() }
    }
  }
  @Published var requestedJob: UUID?
  @Published var requestedAgent: AgentFeed.Agent?
  var requesting: Bool { requestedJob != nil || requestedAgent != nil }
  var presentationEnabled = true

  func dismissRequest() {
    requestedJob = nil
    requestedAgent = nil
    cancel()
    voice?.hush()
  }

  func manualChallenge(_ job: Job) {
    guard requestedJob == job.id, case .edit = Decision(job.answer) else { return }
    cancel()
    voice?.hush()
    challenge = Challenge(id: job.id)
  }

  func acknowledge(_ agent: AgentFeed.Agent, words: String) {
    guard requestedAgent?.id == agent.id else { return }
    switch words.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " .!?")) {
    case "later", "dismiss", "got it": dismissRequest()
    case "repeat": readAgent(agent)
    default: break
    }
  }

  func readAgent(_ agent: AgentFeed.Agent, listen: Bool = false) {
    guard requestedAgent?.id == agent.id, let voice else { return }
    voice.hush()
    let line = agent.label + ". " + VoiceBrief.compact(agent.lastAssistantMessage ?? "Review in Orca.", 160)
    if listen {
      voice.prompt(line + ". Say dismiss or repeat.") { [weak self] words in
        self?.acknowledge(agent, words: words)
      }
    } else { voice.speak(line) }
  }

  func answer(_ job: Job, _ words: String?) {
    guard job.id == requestedJob, voice?.conversation != true else { return }
    finish(job.id, words)
  }

  private var announced = Set<String>()
  private var local = Set<UUID>()
  private var polling = false
  private weak var voice: Voice?
  private weak var desk: Desk?
  private var timer: Timer?
  private var tick = 0
  func start(_ desk: Desk, _ voice: Voice) {
    self.desk = desk
    self.voice = voice
    timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
      self?.update()
    }
    update()
  }
  func cancel() {
    challenge = nil
    answering = nil

    if voice?.conversation != true { voice?.cancelReply() }
  }
  func refreshActivity(force: Bool = false) {
    guard let desk, let voice else { return }
    let folder = desk.book.folder
    let selected = CodexProjects.reportScope(folder)
    activity.update(scope: voice.activityScope ?? selected, active: voice.conversation, force: force)
  }

  func update(force: Bool = false) {
    guard let desk, let voice else { return }
    refreshActivity(force: force)
    if tick % 30 == 0 { voice.checkWork(desk) }
    if (force || tick % (voice.conversation ? 5 : 15) == 0) && !polling {
      polling = true
      let folder = desk.book.folder
      DispatchQueue.global(qos: .utility).async {
        let vocabulary = VoiceVocabulary.read(folder)
        let feed = AgentFeed.read()
        let directory = feed.map { Conductor.read($0.result.agents) }
        let inbox =
          DesktopRuntime.enabled ? directory.flatMap { DesktopRuntime.items($0.bots) } : nil
        DispatchQueue.main.async {
          if desk.book.folder == folder { self.vocabulary = vocabulary }
          self.polling = false
          self.unavailable = feed == nil || feed?.result.truncated == true
          if let feed, let directory {
            self.directory = directory
            if !self.unavailable { self.activity.orcaFetched = Date() }
            if let inbox {
              voice.receiveInbox(inbox.filter { self.inbox?.contains($0) != true })
            }
            self.inbox = inbox
            if !self.unavailable {
              voice.observe(feed, desk) { self.announced.insert($0) }
            }
            self.sessions = feed.result.agents
            if !self.unavailable {
              for agent in feed.blocked where !voice.conversation {
                if let old = self.agents.first(where: { $0.id == agent.id }),
                  old.lastAssistantMessage != agent.lastAssistantMessage {
                  self.announced.remove(agent.id)
                }
              }
              if let current = self.requestedAgent,
                !feed.blocked.contains(where: {
                  $0.id == current.id && $0.lastAssistantMessage == current.lastAssistantMessage
                }) { self.dismissRequest() }
            }
            self.agents = feed.blocked
            self.announced.formIntersection(Set(self.agents.map(\.id)))
          }
        }
      }
    }
    tick += 1
    if let challenge, challenge.deadline < Date() || (answering != nil && !voice.busy) { cancel() }
    if let requestedJob, !desk.book.jobs.contains(where: {
      $0.id == requestedJob && $0.phase == .blocked
    }) { dismissRequest() }
    guard alerts, presentationEnabled, !requesting, !voice.conversation,
      !voice.busy, answering == nil else { return }
    if let job = desk.book.jobs.last(where: {
      $0.phase == .blocked && !local.contains($0.id) && Decision($0.answer) != nil
    }) {
      requestedJob = job.id
      local.insert(job.id)
      guard !voice.muted else { return }
      if auto && !voice.wakeEnabled {
        ask(job)
      } else {
        voice.speak(
          "Blocked in " + URL(fileURLWithPath: job.folder).lastPathComponent + ". "
            + (Decision(job.answer)?.detail ?? "")
            + (voice.wakeEnabled ? ". Say Hey Orca when ready." : ". Tap Speak to answer."))
      }
      return
    }
    if !unavailable, let agent = agents.first(where: { !announced.contains($0.id) }) {
      requestedAgent = agent
      announced.insert(agent.id)
      if !voice.muted { readAgent(agent, listen: auto && !voice.wakeEnabled) }
    }
  }
  func ask(_ job: Job) {
    guard let voice, !voice.listening, job.phase == .blocked, let decision = Decision(job.answer)
    else { return }
    cancel()
    local.insert(job.id)
    let ticket = Challenge(id: job.id)
    challenge = ticket
    answering = job.id
    let intro =
      "Blocked in " + URL(fileURLWithPath: job.folder).lastPathComponent.prefix(30) + ". "
      + decision.detail
    let instruction: String
    switch decision {
    case .edit:
      instruction = " Allow one workspace write turn? Say " + ticket.phrase + ", or cancel."
    case .question: instruction = " Speak your answer for a read only follow up, or say cancel."
    }
    voice.prompt(String(intro) + instruction) { [weak self] words in
      guard let self, self.challenge?.phrase == ticket.phrase, self.answering == job.id else {
        return
      }
      let clean = words.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " .!?"))
      if clean == "cancel" || clean == "deny" {
        self.finish(job.id, nil)
        return
      }
      if clean.isEmpty || ticket.deadline < Date() {
        self.cancel()
        return
      }
      self.finish(job.id, words)
    }
  }
  func finish(_ id: UUID, _ words: String?) {
    let approved = desk?.resolve(id, reply: words, approval: challenge) ?? false
    if approved && requestedJob == id { requestedJob = nil }
    cancel()
    guard voice?.muted == false else { return }
    voice?.speak(
      approved
        ? (words == nil ? "Cancelled." : "Continuing in Orca Voice.")
        : "No change. Please try again.")
  }
}

struct ProjectActivity {
  let scope: String
  let active, blocked: Int
  let lastChange: Date?
}

struct TaskActivity {
  let title, state: String
  let owner: String?
}

struct ActivitySnapshot {
  let scope: String
  let projects: [ProjectActivity]
  let tasks: [TaskActivity]
  let fetched: Date

  static func read(_ scope: String, using service: Breathe) throws -> Self {
    let response = try service.call("scope_summary_read", ["limit": 30])
    guard let rows = response["scopes"] as? [Breathe.Object] else { throw Breathe.Failure.invalid }
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    let projects = rows.compactMap { row -> ProjectActivity? in
      guard let name = row["name"] as? String, let work = row["work"] as? Breathe.Object,
        let active = work["active"] as? Int, let blocked = work["blocked"] as? Int else { return nil }
      return ProjectActivity(scope: name, active: active, blocked: blocked,
        lastChange: (row["newest_activity_at"] as? String).flatMap(formatter.date))
    }
    let tasks = try scope.isEmpty ? [] : service.tasks(scope)
    let summaries = tasks.compactMap { row -> TaskActivity? in
      guard let title = row["title"] as? String, let status = row["status"] as? String else { return nil }
      let claim = row["claim"] as? Breathe.Object
      let client = claim?["active"] as? Bool == true ? claim?["client_instance_id"] as? String : nil
      return TaskActivity(title: String(title.prefix(100)), state: status,
        owner: client.map { String($0.prefix(14)) })
    }
    return Self(scope: scope, projects: projects, tasks: summaries, fetched: Date())
  }
}

struct DictationStatus: Decodable {
  let state: String
  let noSpeech: Bool
  enum CodingKeys: String, CodingKey { case state, text }

  init(from decoder: Decoder) throws {
    let fields = try decoder.container(keyedBy: CodingKeys.self)
    state = try fields.decode(String.self, forKey: .state)
    noSpeech = state == "error" && (try? fields.decode(String.self, forKey: .text)) == "No speech detected"
  }

  static func recent() -> String? {
    let file = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".hammerspoon/stt-result.json")
    guard let info = try? file.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]),
      info.isRegularFile == true, let size = info.fileSize, size < 65536,
      let date = info.contentModificationDate, Date().timeIntervalSince(date) < 60,
      let data = try? Data(contentsOf: file), let report = try? JSONDecoder().decode(Self.self, from: data)
    else { return nil }
    switch report.state {
    case "recording": return "Right Option · Recording"
    case "transcribing": return "Right Option · Transcribing"
    case "error": return report.noSpeech ? "Right Option · No speech detected" : "Right Option · Dictation error"
    default: return nil
    }
  }
}

final class VoiceActivity: ObservableObject {
  @Published var snapshot: ActivitySnapshot?
  @Published var failed = false
  @Published var fetching = false
  @Published var orcaFetched: Date?
  @Published var dictation: String?
  private let reader = Breathe()
  private var requested: String?
  private var nextRead = Date.distantPast
  private var checkingKey = false

  func update(scope: String, active: Bool, force: Bool = false) {
    if !checkingKey {
      checkingKey = true
      DispatchQueue.global(qos: .utility).async {
        let status = DictationStatus.recent()
        DispatchQueue.main.async {
          self.checkingKey = false
          if self.dictation != status { self.dictation = status }
        }
      }
    }
    if requested != scope {
      requested = scope
      snapshot = nil
      failed = false
      nextRead = .distantPast
    }
    let age = snapshot.map { Date().timeIntervalSince($0.fetched) } ?? .infinity
    guard !fetching, force || nextRead <= Date() || (active && !failed && age >= 5) else { return }
    fetching = true
    reader.queue.async {
      let result = try? ActivitySnapshot.read(scope, using: self.reader)
      DispatchQueue.main.async {
        self.fetching = false
        guard self.requested == scope else { return }
        self.failed = result == nil
        if let result { self.snapshot = result }
        self.nextRead = Date().addingTimeInterval(active && result != nil ? 5 : 15)
      }
    }
  }
}
