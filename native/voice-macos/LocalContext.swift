import Foundation

struct VoiceVocabulary {
  let folder: String
  var repositories = [String]()
  var workspaces = [String]()
  var scopes = [String: Set<String>]()
  var terms = [String]()
  var aliases = [String: String]()

  static func read(_ folder: String) -> Self {
    var result = Self(folder: folder)
    guard let db = Conductor.profileDatabase() else { return result }
    for row in Conductor.rows(
      db,
      """
      SELECT json_extract(r.value,'$.displayName'),json_extract(r.value,'$.path'),
        json_extract(r.value,'$.dictationTerms') FROM profile_state_documents,
        json_each(payload) r WHERE domain='repos' AND json_extract(r.value,'$.sshConnectionId') IS NULL
      LIMIT 500
      """)
    {
      let name = row[0]
      guard !name.isEmpty, name.count <= 100, row[1].hasPrefix("/") else { continue }
      result.repositories.append(name)
      let scope = CodexProjects.reportScope(row[1])
      result.scopes[Conductor.key(name), default: []].insert(scope)
      result.scopes[Conductor.key(scope), default: []].insert(scope)
      if folder == row[1] || folder.hasPrefix(row[1] + "/") {
        result.add(row[2])
        result.terms.append(name)
      }
    }
    result.workspaces = Conductor.rows(
      db,
      """
      SELECT json_extract(j.value,'$.displayName') FROM profile_state_documents,json_each(payload) j
      WHERE domain='worktreeMeta' AND json_extract(j.value,'$.hostId')='local'
        AND coalesce(json_extract(j.value,'$.isArchived'),0)=0
      UNION ALL
      SELECT json_extract(j.value,'$.name') FROM profile_state_documents,json_each(payload) j
      WHERE domain='folderWorkspaces' AND json_extract(j.value,'$.connectionId') IS NULL
        AND coalesce(json_extract(j.value,'$.isArchived'),0)=0
      LIMIT 500
      """
    ).map { $0[0] }.filter { !$0.isEmpty && $0.count <= 100 }
    if let json = Conductor.rows(
      db,
      """
      SELECT json_extract(payload,'$.voice.dictationTerms') FROM profile_state_documents
      WHERE domain='settings'
      """
    ).first?.first {
      result.add(json)
    }
    return result
  }

  private mutating func add(_ json: String) {
    guard let entries = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [[String: Any]]
    else { return }
    for entry in entries.prefix(500) {
      guard let term = entry["term"] as? String, !term.isEmpty, term.count <= 100 else { continue }
      terms.append(term)
      if let heard = entry["heardAs"] as? String, !heard.isEmpty, heard.count <= 100 {
        let key = Conductor.key(heard)
        if aliases[key] == nil { aliases[key] = term }
      }
    }
  }

  var learned: [String: String] {
    guard !folder.isEmpty else { return [:] }
    return UserDefaults.standard.dictionary(forKey: "voiceAliases." + folder) as? [String: String]
      ?? [:]
  }

  func hints(_ directory: Conductor, recent: Set<String> = []) -> [String] {
    var seen = Set<String>()
    let names =
      terms + directory.bots.map(\.name) + directory.groups.map(\.name) + repositories
      + directory.sessions.filter { $0.hostId == "local" }.map(\.workspace) + workspaces
    let preferred = names.filter { recent.contains(Conductor.key($0)) }
    return Array(
      (preferred + names).filter {
        !$0.isEmpty && $0.count <= 80 && !$0.contains(where: \.isNewline)
          && seen.insert(Conductor.key($0)).inserted
      }.prefix(64))
  }
}

struct LocalAnswer {
  let brief: String
  let detail: String
  let explanation: String
  var entity: String?
  var backlog = false
  var scope: String?
  var context: String?
}

extension Conductor {
  func localAnswer(_ words: String, vocabulary: VoiceVocabulary, previous: String?) -> LocalAnswer?
  {
    let question = words.replacingOccurrences(
      of: #"(?i)^\s*(?:hey\s+)?orca\b[\s,.:!?-]*"#, with: "", options: .regularExpression)
    let key = Self.key(question)
    if Self.statusQueries.contains(key) {
      let active = sessions.filter { $0.state == "working" }
      let waiting = sessions.filter { ["blocked", "waiting"].contains($0.state) }
      let count = sessions.count == 1 ? "1 session" : "\(sessions.count) sessions"
      let text = "\(count), \(active.count) working, \(waiting.count) need you."
      let names = (waiting + active).prefix(4).map { $0.label + " is " + $0.state }
      let detail = ([text] + names).joined(separator: " ")
      let why =
        waiting.isEmpty
        ? "No sessions are waiting or blocked. Working means an agent is still busy."
        : "\(waiting[0].label) is \(waiting[0].state). Say what needs me for the latest message."
      return LocalAnswer(brief: text, detail: detail, explanation: why, context: text)
    }
    guard !SpokenControl.delegation(question), question.count <= 400 else { return nil }
    let tokens = question.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    guard let first = tokens.first else { return nil }
    let backlog = tokens.contains("backlog")
    let asks = [
      "what", "whats", "how", "hows", "is", "are", "can", "could", "which", "does", "did",
      "give", "show", "check", "any", "latest", "update", "status", "tell",
    ].contains(first)
    guard asks || ["status", "update", "updates", "backlog"].contains(tokens.last!),
      ![
        "tell", "send", "message", "launch", "open", "start", "stop", "delete", "assign", "approve",
        "delegate", "deploy", "push", "cancel", "review",
      ].contains(where: tokens.contains),
      backlog
        || [
          "doing", "working", "paused", "available", "status", "progress", "update", "updates",
          "latest", "new", "happening", "blocked",
        ].contains(where: tokens.contains)
    else { return nil }

    let local = sessions.filter { $0.hostId == "local" }
    let directoryNames = bots.map(\.name) + vocabulary.repositories + groups.map(\.name)
    let names =
      directoryNames + vocabulary.workspaces
      + local.flatMap { [$0.repo, $0.workspace, $0.title].compactMap { $0 } }
    var known = [String: String]()
    for name in names where !name.isEmpty && name.count <= 100 {
      let id = Self.key(name)
      if !id.isEmpty && known[id] == nil { known[id] = name }
    }
    var aliases = vocabulary.aliases.merging(vocabulary.learned) { _, saved in saved }
    for alias in ["ethercloud", "eithercloud", "aethercloud"] where aliases[alias] == nil {
      aliases[alias] = "AetherCloud"
    }
    var hits = Set<String>()
    var i = 0
    while i < tokens.count {
      var end = min(i + 8, tokens.count)
      while end > i {
        let phrase = tokens[i..<end].joined()
        let base = phrase.hasSuffix("bot") ? String(phrase.dropLast(3)) : phrase
        let candidate = known[phrase] ?? known[base] ?? aliases[base]
        if let candidate, !["it", "that", "the", "is", "a", "i", "we", "this"].contains(phrase) {
          hits.insert(Self.key(candidate))
          break
        }
        end -= 1
      }
      i = max(i + 1, end)
    }
    if hits.isEmpty, let previous,
      ["it", "they", "them", "that", "its"].contains(where: tokens.contains)
    {
      hits.insert(Self.key(previous))
    }
    if hits.isEmpty, backlog, !vocabulary.folder.isEmpty,
      ["thebacklog", "ourbacklog", "thisbacklog", "mybacklog"].contains(where: key.contains)
    {
      hits.insert(Self.key(URL(fileURLWithPath: vocabulary.folder).lastPathComponent))
    }
    guard !hits.isEmpty else { return nil }
    let clarify = "Which project or bot do you mean? Say one name at a time."
    guard hits.count == 1, let id = hits.first else {
      return LocalAnswer(brief: clarify, detail: clarify, explanation: clarify)
    }
    let folder =
      vocabulary.folder.isEmpty ? "" : URL(fileURLWithPath: vocabulary.folder).lastPathComponent
    guard
      let name = known[id] ?? (Self.key(folder) == id ? folder : nil)
        ?? (id == "aethercloud" ? "AetherCloud" : nil)
    else { return nil }
    let candidates = vocabulary.scopes[id] ?? []
    let scope = Self.key(folder) == id ? CodexProjects.reportScope(vocabulary.folder)
      : candidates.count == 1 ? candidates.first : nil
    let owners = bots.filter { Self.key($0.name) == id }
    let chats = local.filter { chat in
      if let bot = owners.first { return chat.orcaSessionId == bot.home }
      return [chat.repo, chat.workspace, chat.title].contains { Self.key($0 ?? "") == id }
    }
    let rooms = groups.filter { Self.key($0.name) == id }
    if rooms.count == 1, owners.isEmpty, chats.isEmpty, let room = rooms.first, !room.remote {
      let members = bots.filter { room.members.contains($0.id) }
      let summary =
        "\(name) has \(members.count) known bots, \(members.filter(\.paused).count) paused."
      let detail = summary + " " + members.prefix(5).map(botStatus).joined(separator: ". ")
      return LocalAnswer(brief: summary, detail: detail, explanation: detail, entity: name)
    }
    guard rooms.isEmpty, owners.count <= 1, chats.count <= 1 else {
      return LocalAnswer(brief: clarify, detail: clarify, explanation: clarify)
    }
    let status =
      owners.first?.paused == true
      ? "\(name) is paused."
      : chats.first.map { "\(name) is \($0.state)." }
        ?? "I couldn't verify \(name)'s current activity."
    let update = chats.first?.lastAssistantMessage.map { VoiceBrief.compact($0, 350) }
    let full = status + " " + (update ?? "No recent message available.")
    return LocalAnswer(
      brief: status + (update.map { " " + VoiceBrief.compact($0, 110) } ?? ""),
      detail: full, explanation: full, entity: name, backlog: backlog, scope: scope)
  }
}

extension LocalAnswer {
  func withTasks(_ tasks: [Breathe.Object]?) -> Self {
    guard let tasks, !tasks.isEmpty else {
      let note = " I couldn't verify the backlog. I can't judge progress from chat activity alone."
      return Self(brief: brief + note, detail: detail + note, explanation: note, entity: entity, scope: scope)
    }
    let active = tasks.filter { $0["status"] as? String == "active" }
    let blocked = tasks.filter { $0["status"] as? String == "blocked" }
    let planned = tasks.filter { $0["status"] as? String == "planned" }
    let counts =
      "Of \(tasks.count) recent tasks, \(active.count) active, \(blocked.count) blocked and \(planned.count) planned."
    let suggestion =
      !blocked.isEmpty
      ? "Check blockers first."
      : planned.count > 1
        ? "Check which planned tasks can run in parallel."
        : "Task counts alone don't show delivery speed."
    let names = (blocked + active + planned).prefix(3).compactMap { task in
      (task["title"] as? String).map { VoiceBrief.compact($0, 80) }
    }.joined(separator: ". ")
    let summary = counts + " " + suggestion
    return Self(
      brief: brief + " " + summary, detail: detail + " " + summary + " " + names,
      explanation: summary + " " + names, entity: entity, scope: scope, context: counts)
  }
}

struct OrcaControl: Equatable {
  typealias Call = ([String]) -> Data?
  enum Operation: String {
    case open, read, unread, window, todo
    case progress = "in-progress"
    case review = "in-review"
    case completed
    var board: Bool { [.todo, .progress, .review, .completed].contains(self) }
  }
  let operation: Operation
  let name: String
  let identity: String
  let before: Bool?
  var column: String?

  static func parse(_ words: String) -> (Operation, String)? {
    let patterns: [(String, Operation)] = [
      ("open workspace ", .open), ("switch to workspace ", .open),
      ("focus window ", .window), ("switch to window ", .window),
      ("mark workspace ", .read),
    ]
    for (prefix, operation) in patterns where words.hasPrefix(prefix) {
      let rest = String(words.dropFirst(prefix.count))
      guard !rest.isEmpty, rest.count <= 100 else { return nil }
      if operation != .read { return (operation, rest) }
      for state in [Operation.read, .unread, .progress, .review, .completed, .todo] {
        let suffix =
          state == .todo ? " to do" : " " + state.rawValue.replacingOccurrences(of: "-", with: " ")
        if rest.hasSuffix(suffix) {
          return (state, String(rest.dropLast(suffix.count)))
        }
      }
    }
    return nil
  }

  static func list(_ window: Bool, call: Call) -> [Breathe.Object]? {
    guard let data = call([window ? "window" : "worktree", "list"]),
      let json = try? JSONSerialization.jsonObject(with: data) as? Breathe.Object,
      json["ok"] as? Bool == true, let result = json["result"] as? Breathe.Object,
      result["truncated"] as? Bool != true,
      let rows = result[window ? "windows" : "worktrees"] as? [Breathe.Object],
      (result["totalCount"] as? Int ?? rows.count) == rows.count
    else { return nil }
    return rows
  }

  static func lookup(_ operation: Operation, _ name: String, call: Call = AgentFeed.call) -> Self? {
    let window = operation == .window
    guard let rows = list(window, call: call), !Conductor.key(name).isEmpty else { return nil }
    let field = window ? "title" : "displayName"
    let matches = rows.filter {
      guard let label = $0[field] as? String else { return false }
      return label.caseInsensitiveCompare(name) == .orderedSame
        || (window && name == "main" && $0["windowKey"] as? String == "main")
    }
    guard matches.count == 1, let row = matches.first, let label = row[field] as? String,
      !label.contains(where: \.isNewline), label.count <= 120
    else { return nil }
    if window {
      guard let id = row["windowKey"] as? String, !id.isEmpty, !id.hasPrefix("-"),
        row["live"] as? Bool == true
      else { return nil }
      return Self(operation: operation, name: label, identity: id, before: nil)
    }
    guard row["hostId"] as? String == "local", row["isArchived"] as? Bool != true,
      let id = (row["identity"] as? Breathe.Object)?["key"] as? String,
      id.hasPrefix("wt2:local:"), let unread = row["isUnread"] as? Bool
    else { return nil }
    return Self(
      operation: operation, name: label, identity: id, before: unread,
      column: row["workspaceStatus"] as? String)
  }

  var description: String {
    switch operation {
    case .window: return "Focus the \(name) window"
    case .open: return "Open workspace \(name)"
    default: return "Mark workspace \(name) \(operation.rawValue)"
    }
  }

  func perform(authorized: () -> Bool, call: Call = AgentFeed.call) -> String {
    guard authorized(), Self.lookup(operation, name, call: call) == self, authorized()
    else { return "The target or approval changed. Nothing requested." }
    let selector = "identity:" + identity
    let args: [String]
    switch operation {
    case .window: args = ["window", "focus", "--window", identity]
    case .open: args = ["worktree", "activate", "--worktree", selector]
    default:
      args =
        ["worktree", "set", "--worktree", selector]
        + (operation.board
          ? ["--workspace-status", operation.rawValue] : ["--" + operation.rawValue])
    }
    guard let data = call(args),
      let body = try? JSONSerialization.jsonObject(with: data) as? Breathe.Object,
      body["ok"] as? Bool == true
    else { return "I couldn't verify the result. Check Orca." }
    return "Orca accepted the request for \(name)."
  }
}

extension OrcaControl {
  static func health() -> String {
    guard let data = AgentFeed.call(["status"]),
      let json = try? JSONSerialization.jsonObject(with: data) as? Breathe.Object,
      json["ok"] as? Bool == true, let result = json["result"] as? Breathe.Object,
      let app = result["app"] as? Breathe.Object, let running = app["running"] as? Bool,
      let runtime = result["runtime"] as? Breathe.Object, let state = runtime["state"] as? String,
      let graph = result["graph"] as? Breathe.Object, let graphState = graph["state"] as? String
    else { return "I couldn't verify Orca's state." }
    return "Orca is \(running ? "running" : "closed"). Runtime \(state). Graph \(graphState)."
  }
}

extension Breathe {
  func projectReport(_ scope: String, query: String) throws -> [String] {
    if ["codex memory", "project memory", "codex handoff"].contains(query) {
      let text = try codexContext(scope)
      return text.components(separatedBy: "\n\n").filter { !$0.isEmpty }
    }
    if query == "project evidence" { return [try evidence(scope)] }
    if query == "project tasks" {
      return try tasks(scope).prefix(5).compactMap { row in
        guard let status = row["status"] as? String, let title = row["title"] as? String else {
          return nil
        }
        return status + ". " + VoiceBrief.compact(title, 100)
      }
    }
    let response = try call("context_resume", ["scope": scope, "brief": true, "limit": 5])
    guard response["scope"] as? String == scope, let recent = response["recent"] as? [Object]
    else { throw Failure.invalid }
    return recent.filter { $0["kind"] as? String == "decision" }.compactMap { row in
      guard let title = row["title"] as? String else { return nil }
      return VoiceBrief.compact(title, 120)
    }
  }
}
