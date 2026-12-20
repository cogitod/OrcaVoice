import Foundation
import SQLite3

struct Conductor {
  struct Bot: Equatable {
    let id, name, home: String
    let paused: Bool
  }
  struct Group: Equatable {
    let id, name: String
    let members: [String]
    let remote: Bool
    var revision: Int? = nil
  }
  struct Route {
    let names: [String]
    let chats: [AgentFeed.Agent]
    let label: String
    func matches(_ other: Route) -> Bool {
      label == other.label && chats.map(\.orcaSessionId) == other.chats.map(\.orcaSessionId)
        && chats.map(\.id) == other.chats.map(\.id)
    }
  }
  struct Problem: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
  }
  let bots: [Bot]
  let groups: [Group]
  let sessions: [AgentFeed.Agent]

  static func key(_ name: String) -> String {
    name.lowercased().filter { $0.isLetter || $0.isNumber }
  }

  static func read(_ sessions: [AgentFeed.Agent]) -> Self {
    if DesktopRuntime.enabled { return DesktopRuntime.directory(sessions) }
    let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("Orca")
    let profile =
      (try? Data(contentsOf: base.appendingPathComponent("orca-profile-index.json")))
      .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["activeProfileId"]
      as? String
    guard let profile, !profile.isEmpty, !profile.contains("/"), !profile.contains("..") else {
      return Self(bots: [], groups: [], sessions: sessions)
    }
    let bots = rows(
      base.appendingPathComponent("profiles/\(profile)/profile-state.db"),
      """
      SELECT json_extract(j.value,'$.id'),json_extract(j.value,'$.name'),
        json_extract(j.value,'$.chatSessionId'),json_extract(j.value,'$.paused')
      FROM profile_state_documents,json_each(payload) j
      WHERE domain='bots' AND json_extract(j.value,'$.hostId')='local'
      """
    ).map { Bot(id: $0[0], name: $0[1], home: $0[2], paused: $0[3] != "0") }
    let groups = rows(
      base.appendingPathComponent("orchestration.db"),
      """
      SELECT id,json_extract(record,'$.name'),
        (SELECT json_group_array(json_extract(value,'$.botId')) FROM json_each(record,'$.members')),
        coalesce(json_array_length(record,'$.remoteMembers'),0)
      FROM bot_groups WHERE json_extract(record,'$.hostId')='local'
      """
    ).compactMap { row -> Group? in
      guard let members = try? JSONDecoder().decode([String].self, from: Data(row[2].utf8)),
        members.allSatisfy({ id in bots.contains { $0.id == id } })
      else { return nil }
      return Group(id: row[0], name: row[1], members: members, remote: row[3] != "0")
    }
    return Self(bots: bots, groups: groups, sessions: sessions)
  }

  private static func rows(_ file: URL, _ sql: String) -> [[String]] {
    if let rows = query(file.path, sql) { return rows }
    // A read-only WAL database without sidecars cannot create its shared memory file.
    func snapshot() -> [AnyHashable]? {
      guard
        !["-wal", "-shm", "-journal"].contains(where: {
          FileManager.default.fileExists(atPath: file.path + $0)
        }),
        let values = try? file.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
        let date = values.contentModificationDate, let size = values.fileSize
      else { return nil }
      return [date, size]
    }
    guard let initial = snapshot(), let rows = query(file.absoluteString + "?immutable=1", sql),
      initial == snapshot()
    else { return [] }
    return rows
  }

  private static func query(_ path: String, _ sql: String) -> [[String]]? {
    var db: OpaquePointer?
    defer { sqlite3_close(db) }
    guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK
    else { return nil }
    var statement: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return nil }
    defer { sqlite3_finalize(statement) }
    var result = [[String]]()
    while true {
      switch sqlite3_step(statement) {
      case SQLITE_DONE: return result
      case SQLITE_ROW:
        result.append(
          (0..<sqlite3_column_count(statement)).map {
            sqlite3_column_text(statement, $0).map { String(cString: $0) } ?? ""
          })
      default: return nil
      }
    }
  }

  func resolve(_ names: [String]) throws -> Route {
    guard !names.isEmpty else { throw Problem("Which bot, group or session should handle this?") }
    var chats = [AgentFeed.Agent]()
    var labels = [String]()
    func addBot(_ bot: Bot) throws {
      guard !bot.paused else { throw Problem("\(bot.name) is paused. Who else should I ask?") }
      let matches = sessions.filter { $0.orcaSessionId == bot.home && $0.canMessage }
      guard matches.count == 1 else { throw Problem("\(bot.name)'s home chat is unavailable.") }
      chats.append(matches[0])
      labels.append(bot.name)
    }
    for name in names {
      let parts = name.split(separator: ":", maxSplits: 1)
      let kind = parts.count == 2 ? String(parts[0]).lowercased() : ""
      let key = Self.key(String(parts.last ?? ""))
      guard !key.isEmpty else { throw Problem("Who should I ask?") }
      let bs = bots.filter { Self.key($0.name) == key }
      let gs = groups.filter { Self.key($0.name) == key }
      if kind.isEmpty && !bs.isEmpty && !gs.isEmpty {
        throw Problem("Do you mean the bot or the group?")
      }
      if (kind == "bot" || kind.isEmpty) && bs.count == 1 {
        try addBot(bs[0])
      } else if (kind == "group" || kind.isEmpty) && gs.count == 1 {
        let group = gs[0]
        guard !group.remote, !group.members.isEmpty else {
          throw Problem("That room needs the Orca desktop.")
        }
        for id in group.members {
          guard let bot = bots.first(where: { $0.id == id }) else {
            throw Problem("Group membership changed.")
          }
          try addBot(bot)
        }
      } else if kind == "session" || (kind.isEmpty && bs.isEmpty && gs.isEmpty) {
        let matches = sessions.filter {
          $0.canMessage
            && [
              Self.key($0.title ?? ""), Self.key($0.name), Self.key($0.workspace),
              Self.key(String(($0.orcaSessionId ?? "").prefix(6))),
            ].contains(key)
        }
        guard matches.count == 1 else {
          throw Problem(
            matches.isEmpty
              ? "I can't find an available chat named \(name). Who should I ask?"
              : "I found several matches. Say session followed by the short ID. "
                + matches.prefix(5).map(\.name).joined(separator: ". "))
        }
        guard !bots.contains(where: { $0.home == matches[0].orcaSessionId && $0.paused }) else {
          throw Problem("That bot is paused.")
        }
        chats.append(matches[0])
        labels.append(matches[0].name)
      } else {
        throw Problem("I couldn't match \(name). Which destination did you mean?")
      }
    }
    guard !chats.isEmpty, Set(chats.compactMap(\.orcaSessionId)).count == chats.count else {
      throw Problem("The recipients overlap. Please name each once.")
    }
    return Route(names: names, chats: chats, label: labels.joined(separator: ", "))
  }

  func coordinationProject(_ name: String) -> String? {
    let explicit = name.lowercased().hasPrefix("bot:")
    guard explicit || !name.contains(":") else { return nil }
    let key = Self.key(explicit ? String(name.dropFirst(4)) : name)
    guard let project = ["BreatheMCP", "Orca", "OrcaVoice"].first(where: { Self.key($0) == key }),
      !bots.contains(where: { Self.key($0.name) == key }),
      !groups.contains(where: { Self.key($0.name) == key }),
      explicit || !sessions.contains(where: {
        [Self.key($0.title ?? ""), Self.key($0.workspace), Self.key($0.name)].contains(key)
      })
    else { return nil }
    return project
  }

  private func botStatus(_ bot: Bot) -> String {
    let homes = sessions.filter { $0.orcaSessionId == bot.home }
    let home = homes.count == 1 ? homes[0] : nil
    let status = bot.paused ? "paused" : home?.canMessage == true ? "available" : "unavailable"
    return "\(bot.name) \(status), home \(home?.state ?? "unverified")"
  }

  private func projectUpdate(_ project: String) -> String {
    let key = Self.key(project)
    let matches = bots.filter { Self.key($0.name) == key }
    let chats = matches.isEmpty
      ? sessions.filter { [Self.key($0.repo ?? ""), Self.key($0.workspace)].contains(key) }
      : sessions.filter { $0.orcaSessionId == matches.first?.home }
    guard matches.count <= 1, chats.count == 1, let chat = chats.first else {
      return "I couldn't identify one \(project) chat. Ask for sessions."
    }
    return (matches.first.map(botStatus) ?? "\(project) \(chat.state)") + ". "
      + VoiceBrief.compact(chat.lastAssistantMessage ?? "No recent message.", 350)
  }

  func answer(_ topic: String) -> String? {
    let question = topic.replacingOccurrences(
      of: #"(?i)^\s*(?:hey\s+)?orca\b[\s,.:!?-]*"#, with: "", options: .regularExpression)
    let intent = Self.key(question)
    for project in ["AetherCloud", "PartWise", "EtherCloud"] {
      let key = Self.key(project)
      if ["\(key)update", "\(key)updates", "\(key)status", "updateon\(key)",
        "anyupdateson\(key)", "latestfrom\(key)", "whatsnewwith\(key)", "howis\(key)doing",
        "whats\(key)workingon", "whatis\(key)workingon", "whatsthelatestfrom\(key)",
        "whatisthelatestfrom\(key)", "whatsthestatusof\(key)", "whatisthestatusof\(key)",
        "givemeanupdateon\(key)", "whatsgoingonwith\(key)"].contains(intent) {
        guard project == "EtherCloud" else { return projectUpdate(project) }
        let exact = bots.contains { Self.key($0.name) == "ethercloud" }
          || groups.contains { Self.key($0.name) == "ethercloud" }
          || sessions.contains { chat in
            [chat.title ?? "", chat.name, chat.workspace, chat.repo ?? ""].contains {
              Self.key($0) == "ethercloud"
            }
          }
        return projectUpdate(exact ? project : "AetherCloud")
      }
    }
    for bot in bots {
      let key = Self.key(bot.name)
      if ["\(key)homestatus", "\(key)home", "is\(key)paused", "is\(key)available",
        "\(key)botstatus"].contains(intent) {
        return bots.filter { Self.key($0.name) == key }.map(botStatus).joined(separator: ". ")
      }
    }
    switch intent {
    case "status", "orcastatus", "whatsthestatusoforca", "whatisthestatusoforca", "whatsorcasstatus", "howisorcadoing", "whatsrunning", "whatisrunning", "howisorca", "whatsgoingon", "whatsorcadoing",
      "whatshappening", "whatishappening", "whatshappeningrightnow", "whatishappeningrightnow":
      let working = sessions.filter { $0.state == "working" }
      let blocked = sessions.filter { ["waiting", "blocked"].contains($0.state) }
      return "\(sessions.count) sessions, \(working.count) working, \(blocked.count) need you. "
        + (blocked + working).prefix(4).map(\.label).joined(separator: ". ")
    case "attention", "whatneedsme", "whatneedsmyattention", "whatsblocked":
      let waiting = sessions.filter { ["waiting", "blocked"].contains($0.state) }
      return waiting.isEmpty
        ? "Nothing is waiting for you."
        : waiting.prefix(5).map {
          $0.label + ". " + VoiceBrief.compact($0.lastAssistantMessage ?? "Review in Orca.", 180)
        }.joined(separator: ". ")
    case "bots", "listbots", "whatbotsdoihave", "showmybots", "botstatus", "botmanagement",
      "bothomes", "bothomestatus", "whichbotsareavailable", "whatbotsareavailable",
      "availablebots", "pausedbots", "whichbotsarepaused", "whatbotsarepaused":
      guard !bots.isEmpty else { return "The bot directory is unavailable." }
      let selected = bots.filter { bot in
        if intent.contains("paused") { return bot.paused }
        if intent.contains("available") { return (try? resolve(["bot:" + bot.name])) != nil }
        return true
      }
      return selected.isEmpty ? "No matching bots." : selected.map(botStatus).joined(separator: ". ")
    case "groups", "listgroups", "listbotgroups":
      return groups.isEmpty
        ? "I found no local bot groups." : groups.map(\.name).joined(separator: ", ")
    case "sessions", "listsessions", "showmysessions":
      return sessions.isEmpty
        ? "No open sessions."
        : sessions.prefix(10).map { $0.name + ", " + $0.state }.joined(separator: ". ")
    default: return nil
    }
  }

  static func inventory(_ topic: String) -> [String]? {
    let spec: ([String], String, String)
    switch key(topic) {
    case "projects", "listprojects", "whatprojectsdoihave":
      spec = (["project", "list"], "projects", "displayName")
    case "workspaces", "worktrees", "listworkspaces", "listworktrees":
      spec = (["worktree", "list"], "worktrees", "displayName")
    case "runs", "listruns": spec = (["orchestration", "run-list"], "runs", "objective")
    default: return nil
    }
    guard let data = AgentFeed.call(spec.0),
      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      json["ok"] as? Bool == true,
      let result = json["result"] as? [String: Any], let list = result[spec.1] as? [[String: Any]]
    else { return nil }
    let names = list.map { String(($0[spec.2] as? String ?? "Unnamed").prefix(70)) }
    let count =
      (result["truncated"] as? Bool == true ? "At least " : "") + "\(list.count) \(spec.1). "
    if names.isEmpty { return [count] }
    return stride(from: 0, to: names.count, by: 8).map { offset in
      (offset == 0 ? count : "") + names.dropFirst(offset).prefix(8).joined(separator: ". ")
    }
  }
}

extension Attention {
  func deliver(
    _ route: Conductor.Route, brief: String, desk: Desk, breathe: Breathe, scope: String,
    session: UUID, authorized: @escaping () -> Bool,
    completion: @escaping ([AgentFeed.Agent], String) -> Void
  ) {
    let source = desk.book.draft
    let folder = desk.book.buffer
    let file = desk.deliveryFile
    guard !sending, !brief.isEmpty, !source.isEmpty else {
      completion([], "Nothing sent. Try again when ready.")
      return
    }
    sending = true
    breathe.queue.async {
      let result = Delivery.run(
        route, brief: brief, folder: folder, source: source, file: file,
        register: { key, recipient in
          try breathe.register(scope: scope, key: key, recipient: recipient, brief: brief)
        }, session: session, authorized: authorized,
        refresh: {
          guard let feed = AgentFeed.read() else { return nil }
          return (feed, Conductor.read(feed.result.agents))
        }, send: AgentFeed.call)
      DispatchQueue.main.async {
        self.sending = false
        self.delivery = result.message
        if result.complete && desk.book.drafts[folder] == source {
          desk.book.drafts[folder] = ""
          desk.book.notes?[folder] = nil
          if desk.warning.isEmpty { try? Delivery.clear(folder, file: file) }
        }
        completion(result.accepted, result.message)
      }
    }
  }
}

struct WorkspaceRequest: Equatable {
  let name: String
  let identity: String
  let launch: Bool
  let task: String

  static func lookup(_ name: String, launch: Bool, task: String) -> Self? {
    guard let data = AgentFeed.call(["worktree", "list"]),
      let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      body["ok"] as? Bool == true, let result = body["result"] as? [String: Any],
      result["truncated"] as? Bool != true, let rows = result["worktrees"] as? [[String: Any]]
    else { return nil }
    let matches = rows.filter {
      $0["hostId"] as? String == "local"
        && Conductor.key($0["displayName"] as? String ?? "") == Conductor.key(name)
    }
    guard matches.count == 1, let display = matches[0]["displayName"] as? String,
      let identity = matches[0]["identity"] as? [String: Any], let key = identity["key"] as? String,
      key.hasPrefix("wt2:local:"), !name.isEmpty
    else { return nil }
    return Self(name: display, identity: key, launch: launch, task: task)
  }
  var description: String {
    launch
      ? "Start Codex in \(name) with that workspace's permissions and track in Breathe? \(task)"
      : "Open \(name) in Orca?"
  }
  static func tracking(_ id: String, _ session: UUID) -> String {
    "\nTrack this task in BreatheMCP work " + id + " for voice session " + session.uuidString
      + ". Claim before working. Record evidence and status in Breathe. Reply with outcome, checks and blockers separately. This does not authorize production changes or bypass any permission."
  }
  func perform(breathe: Breathe, scope: String, session: UUID, authorized: () -> Bool) -> String {
    guard authorized(), Self.lookup(name, launch: launch, task: task) == self else {
      return "The workspace changed. Nothing started."
    }
    var args =
      launch
      ? ["agent", "launch", "--agent", "codex", "--surface", "chat"] : ["worktree", "activate"]
    args += ["--worktree", "identity:" + identity]
    if launch {
      guard !task.isEmpty,
        let id = try? breathe.register(
          scope: scope, key: UUID().uuidString, recipient: name, brief: task)
      else {
        return "I couldn't register this task with Breathe. Nothing launched."
      }
      args += ["--prompt", task + Self.tracking(id, session)]
    }
    guard authorized(), let data = AgentFeed.call(args),
      let result = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      result["ok"] as? Bool == true
    else { return "I couldn't confirm the result. Check Orca before retrying." }
    return launch
      ? "Orca accepted the Codex launch in \(name)." : "Orca accepted the request to open \(name)."
  }
}

struct Delivery: Codable {
  let folder, source, brief: String
  let names, addresses: [String]
  var batchID = UUID()
  var receipts = [String: String]()
  var uncertain: String?
  struct Outcome {
    var turns = [TurnReceipt]()
    var accepted = [AgentFeed.Agent]()
    var message = ""
    var complete = false
  }
  static func load(_ file: URL) throws -> [String: Self] {
    guard FileManager.default.fileExists(atPath: file.path) else { return [:] }
    return try JSONDecoder().decode([String: Self].self, from: Data(contentsOf: file))
  }
  static func clear(_ folder: String, file: URL) throws {
    var records = try load(file)
    guard records.removeValue(forKey: folder) != nil else { return }
    try JSONEncoder().encode(records).write(to: file, options: .atomic)
  }
  func remaining(_ route: Conductor.Route) throws -> Conductor.Route {
    guard addresses == route.chats.compactMap(\.orcaSessionId), names == route.names else {
      throw Conductor.Problem("Recipients changed. Check Orca before starting over.")
    }
    guard uncertain == nil else {
      throw Conductor.Problem("A receipt is missing. Check Orca before starting over.")
    }
    let chats = route.chats.filter { receipts[$0.orcaSessionId ?? ""] == nil }
    guard !chats.isEmpty else { throw Conductor.Problem("Already delivered. Start a new topic.") }
    return .init(names: names, chats: chats, label: chats.map(\.name).joined(separator: ", "))
  }
  static func run(
    _ route: Conductor.Route, brief: String, folder: String, source: String, file: URL,
    register: (String, String) throws -> String, session: UUID, authorized: () -> Bool = { true },
    refresh: () -> (AgentFeed, Conductor)?, send: ([String]) -> Data?
  ) -> Outcome {
    var result = Outcome()
    do {
      var records = try load(file)
      var batch =
        records[folder]
        ?? Self(
          folder: folder, source: source, brief: brief, names: route.names,
          addresses: route.chats.compactMap(\.orcaSessionId))
      guard batch.source == source, batch.brief == brief, batch.names == route.names,
        batch.uncertain == nil,
        batch.addresses.filter({ batch.receipts[$0] == nil })
          == route.chats.compactMap(\.orcaSessionId)
      else {
        throw Conductor.Problem("Previous delivery on file. Check Orca before starting over.")
      }
      func persist() throws {
        records[folder] = batch
        try JSONEncoder().encode(records).write(to: file, options: .atomic)
      }
      try persist()
      let initial = batch
      for chat in route.chats {
        guard authorized() else { throw Conductor.Problem("Delivery stopped.") }
        let review = DispatchReview(target: chat, prompt: brief, folder: folder, source: source)
        guard let (feed, directory) = refresh(),
          let current = try? directory.resolve(route.names),
          current.chats.compactMap(\.orcaSessionId) == batch.addresses,
          current.matches(route) || (try? initial.remaining(current))?.matches(route) == true,
          let match = current.chats.first(where: { $0.orcaSessionId == chat.orcaSessionId }),
          match.id == chat.id, let address = chat.orcaSessionId, var args = review.arguments(feed)
        else {
          throw Conductor.Problem(
            "Destination unavailable or changed. Say retry delivery to review remaining chats.")
        }
        let workID: String
        do { workID = try register(batch.batchID.uuidString + "-" + address, chat.name) } catch {
          throw Conductor.Problem(
            "Breathe could not verify the task. No further sends. Say retry delivery.")
        }
        args[args.count - 1] += WorkspaceRequest.tracking(workID, session)
        guard authorized() else { throw Conductor.Problem("Delivery stopped.") }
        batch.uncertain = address
        try persist()
        guard let data = send(args), let id = review.receiptID(data) else {
          throw Conductor.Problem(
            "Delivery to " + chat.name + " uncertain. Check Orca before starting over.")
        }
        let turn = TurnReceipt(request: id, session: address, work: workID, recipient: chat.name)
        result.turns.append(turn)
        batch.receipts[address] = id
        batch.uncertain = nil
        try persist()
        try TurnReceipt.store(turn, folder: folder, file: file)
        result.accepted.append(chat)
      }
      result.complete = true
      result.message = "Accepted by " + route.label + ". I'll listen for results."
    } catch {
      result.message =
        (result.accepted.isEmpty
          ? "" : "Accepted by " + result.accepted.map(\.name).joined(separator: ", ") + ". ")
        + error.localizedDescription
    }
    return result
  }
}
