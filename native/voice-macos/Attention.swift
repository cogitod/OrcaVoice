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
    jobs.insert(Job(folder: original.folder, request: request, edit: edit, context: context), at: 0)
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
    var id: String { paneKey }
    var label: String {
      String((repo ?? workspace).prefix(36)) + " · " + String((title ?? workspace).prefix(64))
    }
  }
  let ok: Bool, result: Result
  var blocked: [Agent] { result.agents.filter { ["blocked", "waiting"].contains($0.state) } }
  static func read() -> AgentFeed? {
    let p = Process()
    let pipe = Pipe()
    guard
      let cli = ["/usr/local/bin/orca", "/opt/homebrew/bin/orca"].first(where: {
        FileManager.default.isExecutableFile(atPath: $0)
      })
    else { return nil }
    p.executableURL = URL(fileURLWithPath: cli)
    p.arguments = ["agent", "list", "--environment", "local", "--json"]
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
    guard p.terminationStatus == 0, let feed = try? JSONDecoder().decode(Self.self, from: data),
      feed.ok
    else { return nil }
    return feed
  }
}

final class Attention: ObservableObject {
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
      if !alerts { cancel() }
    }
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

    voice?.cancelReply()
  }
  func update() {
    guard let desk, let voice else { return }
    if alerts && tick % 15 == 0 && !polling {
      polling = true
      DispatchQueue.global(qos: .utility).async {
        let feed = AgentFeed.read()
        DispatchQueue.main.async {
          self.polling = false
          self.unavailable = feed == nil || feed?.result.truncated == true
          if let feed {
            self.agents = feed.blocked
            self.announced.formIntersection(Set(self.agents.map(\.id)))
          }
        }
      }
    }
    tick += 1
    if let challenge, challenge.deadline < Date() || !voice.busy { cancel() }
    guard alerts, !voice.busy, answering == nil else { return }
    if let job = desk.book.jobs.last(where: { $0.phase == .blocked }), !local.contains(job.id) {
      local.insert(job.id)
      if auto {
        ask(job)
      } else {
        voice.speak(
          "Blocked in " + URL(fileURLWithPath: job.folder).lastPathComponent + ". "
            + (Decision(job.answer)?.detail ?? "") + ". Choose Reply in Orca Voice.")
      }
      return
    }
    if let agent = agents.first(where: { !announced.contains($0.id) }) {
      announced.insert(agent.id)
      voice.speak(
        "Orca needs input. " + agent.label
          + ". Open that session in Orca and review its pending request.")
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
    cancel()
    voice?.speak(
      approved
        ? (words == nil ? "Cancelled." : "Continuing in Orca Voice.")
        : "No change. Please try again.")
  }
}
