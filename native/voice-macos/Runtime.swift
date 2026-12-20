import Foundation

// Only available when Orca launches its bundled helper with inherited pipes.
enum DesktopRuntime {
  static let enabled = CommandLine.arguments.contains("--orca-desktop")
  typealias Object = [String: Any]
  private static let lock = NSLock()
  private static var buffer = Data()
  static func call(_ method: String, _ params: Object? = nil) -> Object? {
    guard enabled, !Thread.isMainThread else { return nil }
    lock.lock()
    defer { lock.unlock() }
    let id = UUID().uuidString
    let request: Object = ["id": id, "method": method, "params": params ?? Object()]
    guard var data = try? JSONSerialization.data(withJSONObject: request) else { return nil }
    data.append(10)
    do { try FileHandle.standardOutput.write(contentsOf: data) } catch { return nil }
    let deadline = Date().addingTimeInterval(9)
    while deadline > Date() {
      if let index = buffer.firstIndex(of: 10) {
        let line = buffer[..<index]
        let object = try? JSONSerialization.jsonObject(with: line) as? Object
        buffer.removeSubrange(...index)
        if object?["id"] as? String == id {
          let result = object?["result"] as? Object
          if method == "agent.send", (result?["receipt"] as? Object)?["requestId"] as? String != id
          {
            return nil
          }
          return result
        }
        continue
      }
      var fd = pollfd(fd: 0, events: Int16(POLLIN), revents: 0)
      guard poll(&fd, 1, 1000) > 0 else { continue }
      let chunk = FileHandle.standardInput.availableData
      guard !chunk.isEmpty, buffer.count + chunk.count < 16_777_216 else { return nil }
      buffer.append(chunk)
    }
    return nil
  }
  static func agent(_ args: [String]) -> Data? {
    guard args.count >= 2 else { return nil }
    func value(_ key: String) -> String? {
      guard let index = args.firstIndex(of: key), index + 1 < args.count else { return nil }
      return args[index + 1]
    }
    var params = Object()
    switch args[1] {
    case "list": break
    case "wait": params = ["requestId": value("--request-id") ?? "", "timeoutMs": 1000]
    case "read": params = ["id": value("--id") ?? "", "limit": 20]
    case "send": params = ["id": value("--id") ?? "", "text": value("--text") ?? ""]
    default: return nil
    }
    guard let result = call("agent." + args[1], params) else { return nil }
    return try? JSONSerialization.data(withJSONObject: ["ok": true, "result": result])
  }
  struct Item: Equatable {
    let botID, bot, questionID, question: String
    let number: Int
    var label: String { "\(bot), item \(number)" }
    var spoken: String { label + ". " + VoiceBrief.compact(question, 210) }
  }
  static func items(_ bots: [Conductor.Bot]) -> [Item]? {
    var result = [Item]()
    for bot in bots {
      guard
        let rows = call(
          "bots.items.owner.list", ["botId": bot.id, "person": NSNull(), "needsYouOnly": true])?[
            "items"] as? [Object]
      else { return nil }
      for row in rows where row["status"] as? String == "needs_you" {
        guard let number = row["number"] as? Int, let q = row["question"] as? Object,
          let id = q["eventId"] as? String, let text = q["text"] as? String
        else { continue }
        result.append(
          Item(botID: bot.id, bot: bot.name, questionID: id, question: text, number: number))
      }
    }
    return result
  }
  static func directory(_ sessions: [AgentFeed.Agent]) -> Conductor {
    let bots = (call("bots.list")?["bots"] as? [Object] ?? []).compactMap { row -> Conductor.Bot? in
      guard let id = row["id"] as? String, let name = row["name"] as? String,
        row["hostId"] as? String == "local"
      else { return nil }
      return .init(
        id: id, name: name, home: row["chatSessionId"] as? String ?? "",
        paused: row["paused"] as? Bool ?? false)
    }
    let groups = (call("bots.groups.list")?["groups"] as? [Object] ?? []).compactMap {
      row -> Conductor.Group? in
      guard let id = row["id"] as? String, let name = row["name"] as? String,
        let members = row["members"] as? [Object], let revision = row["revision"] as? Int
      else { return nil }
      let ids = members.compactMap { $0["botId"] as? String }
      guard ids.count == members.count else { return nil }
      return .init(
        id: id, name: name, members: ids,
        remote: !(row["remoteMembers"] as? [Object] ?? []).isEmpty, revision: revision)
    }
    return Conductor(bots: bots, groups: groups, sessions: sessions)
  }
}

struct TurnReceipt: Codable {
  let request, session, work, recipient: String
  func check(call: ([String]) -> Data? = AgentFeed.call) -> String? {
    func result(_ args: [String]) -> [String: Any]? {
      guard let data = call(args),
        let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
        body["ok"] as? Bool == true
      else { return nil }
      return body["result"] as? [String: Any]
    }
    guard let wait = result(["agent", "wait", "--request-id", request, "--timeout", "1"]),
      wait["requestId"] as? String == request, let status = wait["status"] as? String
    else { return nil }
    if status == "timed_out" { return nil }
    if status == "done" && wait["orcaSessionId"] as? String != session { return nil }
    guard status == "done",
      wait["outcome"] as? String == "success"
    else {
      return recipient + ". " + (wait["outcome"] as? String ?? status) + ". Check Orca."
    }
    guard wait["turn"] as? String == "own" else {
      return recipient + " answered in a shared turn. Check Orca for context."
    }
    let fallback = recipient + " answered. Check the exact reply in Orca."
    guard
      let read = result(["agent", "read", "--id", "orca_session_id:" + session, "--limit", "20"]),
      read["orcaSessionId"] as? String == session,
      let entries = read["entries"] as? [[String: Any]],
      read["kind"] as? String == "chat"
    else { return fallback }
    let matches = entries.indices.filter { index in
      let entry = entries[index]
      return entry["role"] as? String == "user" && entry["shortened"] as? Bool != true
        && (entry["text"] as? String ?? "").contains(
          "\nTrack this task in BreatheMCP work " + work + " for voice session ")
    }
    guard matches.count == 1, let start = matches.first,
      let answer = entries.dropFirst(start + 1).prefix(while: { $0["role"] as? String != "user" })
        .last(where: { $0["role"] as? String == "assistant" }),
      answer["shortened"] as? Bool != true, let text = answer["text"] as? String, !text.isEmpty
    else { return fallback }
    return recipient + " replied. " + VoiceBrief.compact(text, 240)
  }
}

enum OwnerAction {
  case room(Conductor.Group, [String], String)
  case reply(DesktopRuntime.Item, String)
  var label: String {
    switch self {
    case .room(let group, let names, _):
      return group.name + " room with " + names.joined(separator: ", ")
    case .reply(let item, _): return item.label
    }
  }
  var text: String {
    switch self {
    case .room(_, _, let text), .reply(_, let text): return text
    }
  }
  func perform(_ breathe: Breathe, scope: String, session: UUID, authorized: () -> Bool) -> String {
    let current = DesktopRuntime.directory([])
    guard authorized() else { return "Cancelled." }
    let changed = "The destination changed. Review the request again."
    switch self {
    case .room(let group, let names, let brief):
      guard current.groups.contains(group), let revision = group.revision,
        current.memberNames(group) == names
      else { return changed }
      let id = UUID().uuidString.lowercased()
      guard let work = try? breathe.register(scope: scope, key: id, recipient: label, brief: brief),
        authorized()
      else { return "Room delivery stopped." }
      let result = DesktopRuntime.call(
        "bots.groups.send",
        [
          "groupId": group.id, "revision": revision, "messageId": id, "followUps": "queue",
          "text": brief + WorkspaceRequest.tracking(work, session),
        ])
      guard let message = result?["message"] as? DesktopRuntime.Object,
        message["groupId"] as? String == group.id, message["id"] as? String == id
      else { return "Room receipt uncertain. Check Orca." }
      return "Posted to " + label + "."
    case .reply(let item, let text):
      guard let bot = current.bots.first(where: { $0.id == item.botID && !$0.paused }),
        DesktopRuntime.items([bot])?.contains(item) == true, authorized()
      else { return changed }
      let result = DesktopRuntime.call(
        "bots.items.owner.comment",
        [
          "botId": item.botID, "item": String(item.number), "questionId": item.questionID,
          "requestId": UUID().uuidString, "text": text,
        ])
      return result?["eventId"] is String
        ? "Reply recorded for " + label + "." : "Reply receipt uncertain. Check Orca."
    }
  }
}

extension Conductor {
  func memberNames(_ group: Group) -> [String]? {
    guard !group.remote, !group.members.isEmpty else { return nil }
    let names = group.members.compactMap { id in bots.first { $0.id == id && !$0.paused }?.name }
    return names.count == group.members.count ? names : nil
  }
}

extension TurnReceipt {
  private static let lock = NSLock()
  private static func update(_ file: URL, _ change: (inout [String: [TurnReceipt]]) -> Void) throws
  {
    lock.lock()
    defer { lock.unlock() }
    let url = file.appendingPathExtension("turns")
    var all =
      FileManager.default.fileExists(atPath: url.path)
      ? try JSONDecoder().decode([String: [TurnReceipt]].self, from: Data(contentsOf: url)) : [:]
    change(&all)
    try JSONEncoder().encode(all).write(to: url, options: .atomic)
  }
  static func store(_ receipt: Self, folder: String, file: URL) throws {
    try update(file) { $0[folder, default: []].append(receipt) }
  }
  static func finish(_ receipt: Self, folder: String, file: URL) {
    try? update(file) { $0[folder]?.removeAll { $0.request == receipt.request } }
  }
  static func pending(_ folder: String, file: URL) -> [Self] {
    lock.lock()
    defer { lock.unlock() }
    let url = file.appendingPathExtension("turns")
    return (try? JSONDecoder().decode([String: [Self]].self, from: Data(contentsOf: url)))?[folder]
      ?? []
  }
}

extension OwnerAction {
  static func protected(_ text: String) -> Bool {
    let terms = Set(text.lowercased().split { !$0.isLetter }.map(String.init))
    return !terms.isDisjoint(with: [
      "approve", "approval", "approved", "production", "deploy", "deployment", "publish", "prod",
      "permission", "permissions", "sign", "password", "secret", "credentials", "authorize",
      "release", "payment",
    ])
  }
}

struct SupervisedWorker: Equatable, Decodable {
  let dispatchId, taskId, runId, agentTerminalHandle, workerState: String
  var label: String {
    "Task " + String(taskId.suffix(8)) + ", dispatch " + String(dispatchId.suffix(8)) + ", "
      + workerState
  }
  static func active(call: ([String]) -> Data? = AgentFeed.call) -> [Self]? {
    guard
      let data = call(["orchestration", "worker-list", "--terminal-state", "active", "--full"]),
      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      json["ok"] as? Bool == true,
      let result = json["result"] as? [String: Any],
      let rows = result["workers"] as? [[String: Any]],
      (result["page"] as? [String: Any])?["hasMore"] as? Bool == false
    else { return nil }
    return rows.compactMap { row in
      guard row["terminalState"] as? String == "active", row["server"] == nil,
        row["coordinatedFrom"] == nil,
        let raw = try? JSONSerialization.data(withJSONObject: row)
      else { return nil }
      return try? JSONDecoder().decode(Self.self, from: raw)
    }
  }
  func stop(authorized: () -> Bool, call: ([String]) -> Data? = AgentFeed.call) -> String {
    guard Self.active(call: call)?.filter({ $0 == self }).count == 1, authorized() else {
      return "Worker changed. No stop sent."
    }
    guard let data = call(["orchestration", "worker-stop", "--dispatch", dispatchId, "--full"]),
      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      json["ok"] as? Bool == true,
      let result = json["result"] as? [String: Any], result["dispatchId"] as? String == dispatchId,
      let state = result["state"] as? String
    else { return "Stop unconfirmed. Check Orca." }
    return "Orca reports " + state + ". Check helper status in Orca."
  }
}
