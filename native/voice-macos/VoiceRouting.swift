import Foundation

extension Breathe {
  struct Peer: Equatable {
    let scope, work, title, client, generation: String

    init?(_ row: Object, scope: String) {
      guard row["scope"] as? String == scope, row["status"] as? String == "active",
        let work = row["id"] as? String, UUID(uuidString: work) != nil,
        let title = row["title"] as? String, !title.isEmpty,
        let claim = row["claim"] as? Object, claim["active"] as? Bool == true,
        claim["repository_id"] as? String == scope, claim["work_id"] as? String == work,
        let client = claim["client_instance_id"] as? String, !client.isEmpty,
        let generation = claim["generation"] as? String, !generation.isEmpty
      else { return nil }
      self.scope = scope
      self.work = work
      self.title = title
      self.client = client
      self.generation = generation
    }

    var label: String { "\(scope), \(client.prefix(14)), \(VoiceBrief.compact(title, 80))" }
  }

  func peers(_ scope: String) throws -> [Peer] {
    let result = try call(
      "work_search", ["scope": scope, "query": "", "status": "active", "limit": 20])
    guard let rows = result["work"] as? [Object] else { throw Failure.invalid }
    return Array(rows.compactMap { Peer($0, scope: scope) }.prefix(5))
  }

  func send(_ body: String, to peer: Peer, delivery: UUID, authorized: () -> Bool) -> String {
    let stopped = "Breathe target or approval changed. Nothing sent."
    let uncertain = "Delivery unverified. Check Breathe before sending again."
    guard authorized(), !body.isEmpty, body.utf8.count <= 2000 else { return stopped }
    let sender = "orca-voice:" + delivery.uuidString.lowercased()
    var mesh: Object = [
      "event": "join", "repository_id": peer.scope, "client_instance_id": sender,
      "goal": "Deliver reviewed voice message", "intent": "Direct message", "lease_seconds": 120,
      "limit": 1,
    ]
    guard let joined = try? call("mesh_sync", mesh), joined["status"] as? String == "joined",
      joined["repository_id"] as? String == peer.scope,
      joined["client_instance_id"] as? String == sender,
      let lease = joined["lease_capability"] as? String, !lease.isEmpty
    else { return "Could not connect to the Breathe mesh. Nothing sent." }
    defer {
      mesh["event"] = "retire"
      mesh["lease_capability"] = lease
      _ = try? call("mesh_sync", mesh)
    }
    guard let current = try? call("work_get", ["id": peer.work, "event_limit": 1]),
      let row = current["work"] as? Object, Peer(row, scope: peer.scope) == peer, authorized()
    else { return stopped }
    let key = delivery.uuidString.lowercased()
    let binding = [
      "repository_id": peer.scope, "client_instance_id": sender, "lease_capability": lease,
    ]
    let request: Object = [
      "action": "send", "binding": binding, "body": body,
      "recipient_client_instance_id": peer.client, "idempotency_key": key, "reply_required": false,
    ]
    guard let response = try? call("coordination_write", request),
      response["action"] as? String == "send",
      let receipt = response["receipt"] as? Object, receipt["idempotency_key"] as? String == key,
      receipt["state"] as? String == "committed",
      let message = response["message"] as? Object, let id = message["id"] as? String, !id.isEmpty,
      message["sender_client_instance_id"] as? String == sender,
      message["recipient_client_instance_id"] as? String == peer.client,
      message["repository_id"] as? String == peer.scope
    else { return uncertain }
    return "Breathe accepted the message for \(peer.client.prefix(14))."
  }
}

struct VoiceAction {
  enum Target {
    case note(String, String)
    case control(OrcaControl)
    case alias(String, String?)
    case peer(Breathe.Peer, String)
    case chat(Conductor.Route, String)
  }
  let target: Target
  let folder: String
  let deadline = ProcessInfo.processInfo.systemUptime + 60
  let delivery = UUID()
  var valid: Bool { ProcessInfo.processInfo.systemUptime < deadline }

  var confirmation: String {
    if case .note = target { return "confirm memory" }
    if case .control = target { return "confirm change" }
    if case .alias = target { return "confirm change" }
    return "confirm message"
  }

  var description: String {
    switch target {
    case .note(let scope, let text): return "Save this decision in \(scope)? \(text)"
    case .alias(let heard, let term):
      return term.map { "Remember \(heard) as \($0) for this project" }
        ?? "Forget the alias \(heard)"
    case .control(let command): return command.description
    case .peer(let peer, let body): return "Message Breathe agent \(peer.label). \(body)"
    case .chat(let route, let body): return "Message Orca \(route.label). \(body)"
    }
  }

  func perform(_ breathe: Breathe, authorized: () -> Bool) -> String {
    func current() -> Bool { valid && authorized() }
    switch target {
    case .note(let scope, let text):
      guard CodexProjects.scope(folder) == scope, current() else { return "Nothing saved." }
      guard (try? breathe.saveCodexNote(scope, kind: "decision", content: text)) != nil else {
        return "Save unconfirmed. Check project memory before retrying."
      }
      return "Decision saved in " + scope + "."
    case .alias(let heard, let term):
      var entries = VoiceVocabulary(folder: folder).learned
      entries[Conductor.key(heard)] = term
      guard !folder.isEmpty, entries.count <= 100, current() else { return "Dictionary unchanged." }
      UserDefaults.standard.set(entries, forKey: "voiceAliases." + folder)
      return term == nil ? "Alias removed." : "Alias saved."
    case .control(let command): return command.perform(authorized: current)
    case .peer(let peer, let body):
      return breathe.send(body, to: peer, delivery: delivery, authorized: current)
    case .chat(let route, let body):
      guard current(), let feed = AgentFeed.read(), feed.result.truncated != true,
        let fresh = try? Conductor.read(feed.result.agents).resolve(route.names),
        fresh.matches(route), route.chats.count == 1, let chat = route.chats.first
      else { return "Orca target changed. Nothing sent." }
      let review = DispatchReview(target: chat, prompt: body, folder: folder)
      guard let args = review.arguments(feed), current() else { return "Nothing sent." }
      guard let result = AgentFeed.call(args), review.accepted(result)
      else { return "Delivery unverified. Check Orca before sending again." }
      return "Orca accepted the message for \(route.label)."
    }
  }
}
