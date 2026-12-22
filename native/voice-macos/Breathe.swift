import Foundation

final class Breathe {
  typealias Object = [String: Any]
  typealias Call = (String, Object) throws -> Object
  enum Failure: Error { case offline, invalid, expiredSession }
  struct State: Codable {
    var session = UUID()
    var summary = ""
    var recipients = [String]()
    var stage = "listening"
  }
  let queue = DispatchQueue(label: "orca.voice.breathe", qos: .utility)
  let call: Call
  static let embedded = DesktopRuntime.enabled && CommandLine.arguments.contains("--embedded-memory")
  static let providerFree = DesktopRuntime.enabled && !embedded && !CommandLine.arguments.contains("--legacy-memory")
  init(call: Call? = nil) {
    if let call { self.call = call }
    else if Self.embedded {
      self.call = { name, arguments in
        guard let result = DesktopRuntime.call("memory.call", ["name": name, "arguments": arguments])
        else { throw Failure.offline }
        return result
      }
    } else if Self.providerFree {
      self.call = { _, _ in throw Failure.offline }
    } else { self.call = Transport().call }
  }

  static func scope(_ mode: ConversationMode) -> String {
    switch mode {
    case .hybrid: return "OrcaVoice-talk-hybrid"
    case .local: return "OrcaVoice-talk-local"
    case .hosted: return "OrcaVoice-talk-hosted"
    case .capture: return "OrcaVoice-talk-capture"
    case .apple: return "OrcaVoice-talk-apple"
    }
  }

  func resume(_ scope: String) throws -> (State, Int) {
    let data = try call("context_resume", ["scope": scope, "brief": true, "limit": 5])
    guard data["scope"] as? String == scope, let tasks = data["open_work"] as? [Object] else {
      throw Failure.invalid
    }
    if data["handoff"] is NSNull { return (State(), tasks.count) }
    guard let handoff = data["handoff"] as? Object,
      handoff["title"] as? String == "Orca Voice session",
      var content = handoff["content"] as? String
    else { throw Failure.invalid }
    if let size = handoff["truncated_from_chars"] as? Int {
      guard let id = handoff["id"] as? String, size <= 12000 else { throw Failure.invalid }
      content = ""
      while content.unicodeScalars.count < size {
        let page = try call(
          "handoff_get",
          ["scope": scope, "handoff_id": id, "content_offset": content.unicodeScalars.count])
        guard page["scope"] as? String == scope, let item = page["handoff"] as? Object,
          item["current_id"] as? String == id,
          let part = item["content"] as? String, !part.isEmpty
        else { throw Failure.invalid }
        content += part
      }
      guard content.unicodeScalars.count == size else { throw Failure.invalid }
    }
    return (try JSONDecoder().decode(State.self, from: Data(content.utf8)), tasks.count)
  }

  func save(_ state: State, scope: String) throws {
    var copy = state
    if copy.recipients.count > 10 || copy.recipients.contains(where: { $0.utf8.count > 60 }) {
      copy.recipients = []
    }
    let content = String(decoding: try JSONEncoder().encode(copy), as: UTF8.self)
    guard content.unicodeScalars.count <= 12000 else { throw Failure.invalid }
    let result = try call(
      "memory_capture",
      [
        "scope": scope, "kind": "handoff", "title": "Orca Voice session", "content": content,
        "source": "orca-voice",
      ])
    guard result["id"] is String else { throw Failure.invalid }
  }

  func report(usage: Bool) throws -> String {
    if usage {
      let result = try call("system_usage", ["days": 1])
      guard let calls = result["total_calls"] as? Int, calls >= 0,
        result["window_days"] as? Int == 1 else { throw Failure.invalid }
      return "BreatheMCP recorded \(calls) tool calls across clients in its one-day window."
    }
    let result = try call("system_health", [:])
    guard let status = result["status"] as? String, let kernel = result["kernel_ready"] as? Bool,
      let writer = result["writer_ready"] as? Bool else { throw Failure.invalid }
    return status == "ok" && kernel && writer
      ? "BreatheMCP is healthy. Kernel and writer ready."
      : "BreatheMCP responded but is not fully ready."
  }

  func tasks(_ scope: String) throws -> [Object] {
    let data = try call(
      "work_search", ["scope": scope, "query": "", "order": "updated_desc", "limit": 10])
    guard let tasks = data["work"] as? [Object],
      tasks.allSatisfy({ $0["scope"] as? String == scope })
    else { throw Failure.invalid }
    return tasks
  }

  func evidence(_ scope: String) throws -> String {
    let recent = try tasks(scope)
    var lines = [String]()
    for row in recent.prefix(3) {
      guard let id = row["id"] as? String, UUID(uuidString: id) != nil else {
        throw Failure.invalid
      }
      let record = try call(
        "work_get", ["id": id, "event_limit": 20, "include_claim_renewals": false])
      guard let work = record["work"] as? Object, work["scope"] as? String == scope,
        work["id"] as? String == id, let title = work["title"] as? String,
        let status = work["status"] as? String, let events = record["events"] as? [Object]
      else { throw Failure.invalid }
      let note = events.reversed().compactMap { event -> String? in
        guard event["work_id"] as? String == id, event["kind"] as? String == "evidence",
          let payload = event["payload"] as? Object, let note = payload["note"] as? String,
          !note.isEmpty, let level = payload["level"] as? String
        else { return nil }
        return "Recorded " + level + " evidence. " + VoiceBrief.compact(note, 200)
      }.first
      lines.append(
        VoiceBrief.compact(title, 90) + ". Status " + status + ". "
          + (note ?? "No recent evidence found."))
    }
    return lines.isEmpty ? "No voice tasks." : lines.joined(separator: ". ")
  }

  func register(scope: String, key: String, recipient: String, brief: String) throws -> String {
    let found = try call(
      "work_search", ["scope": scope, "query": key, "query_mode": "literal", "limit": 2])
    guard let rows = found["work"] as? [Object], rows.count <= 1 else { throw Failure.invalid }
    let title = VoiceBrief.compact(recipient + " · " + brief, 115)
    let description = brief + "\nOrca Voice reference " + key
    let work: Object
    if let row = rows.first {
      work = row
    } else {
      let created = try call(
        "work_create", ["scope": scope, "title": title, "description": description])
      guard let row = created["work"] as? Object else { throw Failure.invalid }
      work = row
    }
    guard work["scope"] as? String == scope, work["description"] as? String == description,
      work["status"] as? String == "planned", let id = work["id"] as? String,
      UUID(uuidString: id) != nil
    else { throw Failure.invalid }
    return id
  }

  final class Transport {
    private var sessionID: String?
    init(sessionID: String? = nil) { self.sessionID = sessionID }
    private var sequence = 0
    private let client: URLSession = {
      let config = URLSessionConfiguration.ephemeral
      config.connectionProxyDictionary = [:]
      config.timeoutIntervalForResource = 6
      return URLSession(configuration: config, delegate: LoopbackOnly(), delegateQueue: nil)
    }()
    deinit { client.invalidateAndCancel() }
    private final class Response: @unchecked Sendable {
      var data: Data?
      var http: HTTPURLResponse?
    }
    func post(_ method: String, _ params: Object) throws -> Object {
      var request = URLRequest(url: URL(string: "http://127.0.0.1:34567/mcp")!)
      request.httpMethod = "POST"
      request.setValue("application/json", forHTTPHeaderField: "Content-Type")
      request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
      request.setValue(sessionID, forHTTPHeaderField: "Mcp-Session-Id")
      let notification = method == "notifications/initialized"
      var body: Object = ["jsonrpc": "2.0", "method": method, "params": params]
      sequence += 1
      if !notification { body["id"] = sequence }
      request.httpBody = try JSONSerialization.data(withJSONObject: body)
      let result = Response()
      let gate = DispatchSemaphore(value: 0)
      let task = client.dataTask(with: request) { data, response, _ in
        result.data = data
        result.http = response as? HTTPURLResponse
        gate.signal()
      }
      task.resume()
      guard gate.wait(timeout: .now() + 7) == .success, let http = result.http
      else {
        task.cancel()
        throw Failure.offline
      }
      if http.statusCode == 404, sessionID != nil,
        let data = result.data, String(decoding: data, as: UTF8.self).contains("Session not found")
      {
        throw Failure.expiredSession
      }
      guard (200..<300).contains(http.statusCode) else { throw Failure.offline }
      if notification { return [:] }
      guard let data = result.data else { throw Failure.invalid }
      let text = String(decoding: data, as: UTF8.self)
      for line in text.split(separator: "\n").filter({ $0.hasPrefix("data:") }).map({
        String($0.dropFirst(5))
      }) + [text] {
        guard let rpc = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? Object,
          rpc["id"] as? Int == sequence, let output = rpc["result"] as? Object
        else { continue }
        if method == "initialize" {
          guard (output["serverInfo"] as? Object)?["name"] as? String == "breathe-mcp",
            let id = http.value(forHTTPHeaderField: "Mcp-Session-Id")
          else { throw Failure.invalid }
          sessionID = id
        }
        return output
      }
      throw Failure.invalid
    }
    func call(_ name: String, _ args: Object) throws -> Object {
      do {
        return try send(name, args)
      } catch {
        sessionID = nil
        // A missing session was rejected before dispatch. Never replay an uncertain write.
        let read = ["context_resume", "handoff_get", "work_search", "work_get", "system_health", "system_usage", "scope_summary_read"].contains(name)
        guard error as? Failure == .expiredSession || (read && error as? Failure == .offline)
        else { throw error }
        do { return try send(name, args) } catch {
          sessionID = nil
          throw error
        }
      }
    }
    private func send(_ name: String, _ args: Object) throws -> Object {
      if sessionID == nil {
        _ = try post(
          "initialize",
          [
            "protocolVersion": "2025-06-18", "capabilities": Object(),
            "clientInfo": ["name": "orca-voice", "version": "23"],
          ])
        _ = try post("notifications/initialized", [:])
      }
      let result = try post("tools/call", ["name": name, "arguments": args])
      guard result["isError"] as? Bool != true else { throw Failure.invalid }
      if let obj = result["structuredContent"] as? Object { return obj }
      guard let text = (result["content"] as? [Object])?.first?["text"] as? String,
        let obj = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? Object
      else { throw Failure.invalid }
      return obj
    }
  }
}
