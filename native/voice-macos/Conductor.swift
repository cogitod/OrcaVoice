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
    var db: OpaquePointer?
    defer { sqlite3_close(db) }
    guard sqlite3_open_v2(file.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return [] }
    var statement: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return [] }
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
      default: return []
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

  func answer(_ topic: String) -> String? {
    switch Self.key(topic) {
    case "status", "whatsrunning", "whatisrunning", "howisorca", "whatsgoingon", "whatsorcadoing":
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
    case "bots", "listbots", "whatbotsdoihave", "showmybots":
      return bots.isEmpty
        ? "The bot directory is unavailable."
        : bots.map { $0.name + ($0.paused ? " is paused" : "") }.joined(separator: ". ")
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

  static func inventory(_ topic: String) -> String? {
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
    else { return "I can't reach Orca right now." }
    return "\(list.count) \(spec.1). "
      + list.prefix(12).compactMap { ($0[spec.2] as? String).map { String($0.prefix(70)) } }.joined(
        separator: ". ")
  }
}

extension Attention {
  func deliver(
    _ route: Conductor.Route, brief: String, desk: Desk,
    completion: @escaping ([AgentFeed.Agent], String) -> Void
  ) {
    let source = desk.book.draft
    let folder = desk.book.buffer
    guard !sending, !brief.isEmpty, !source.isEmpty else {
      completion([], "Nothing sent. Try again when ready.")
      return
    }
    sending = true
    DispatchQueue.global(qos: .userInitiated).async {
      let reviews = route.chats.map {
        DispatchReview(target: $0, prompt: brief, folder: folder, source: source)
      }
      var accepted = [AgentFeed.Agent]()
      var issue = ""
      for review in reviews {
        guard let feed = AgentFeed.read(),
          let current = try? Conductor.read(feed.result.agents).resolve(route.names),
          route.matches(current), reviews.allSatisfy({ $0.arguments(feed) != nil }),
          let args = review.arguments(feed)
        else {
          issue = "The destination changed or became unavailable. I stopped."
          break
        }
        guard let data = AgentFeed.call(args), review.accepted(data) else {
          issue = "Delivery to \(review.target.name) is uncertain. Check Orca before retrying."
          break
        }
        accepted.append(review.target)
      }
      let delivered = accepted
      let message =
        issue.isEmpty
        ? "Sent to " + route.label + ". I'll listen for updates."
        : "\(accepted.count) of \(reviews.count) accepted. " + issue
      DispatchQueue.main.async {
        self.sending = false
        self.delivery = message
        if delivered.count == reviews.count && desk.book.drafts[folder] == source {
          desk.book.drafts[folder] = ""
          desk.book.notes?[folder] = nil
        }
        completion(delivered, message)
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
      ? "Start Codex in \(name) with that workspace's permissions? \(task)"
      : "Open \(name) in Orca?"
  }
  func perform() -> String {
    guard Self.lookup(name, launch: launch, task: task) == self else {
      return "The workspace changed. Nothing started."
    }
    var args =
      launch
      ? ["agent", "launch", "--agent", "codex", "--surface", "chat"] : ["worktree", "activate"]
    args += ["--worktree", "identity:" + identity]
    if launch && !task.isEmpty { args += ["--prompt", task] }
    guard let data = AgentFeed.call(args),
      let result = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      result["ok"] as? Bool == true
    else { return "I couldn't confirm the result. Check Orca before retrying." }
    return launch
      ? "Orca accepted the Codex launch in \(name)." : "Orca accepted the request to open \(name)."
  }
}
