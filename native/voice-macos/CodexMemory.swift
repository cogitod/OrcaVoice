import AppKit
import Foundation

enum CodexProjects {
  static let directory = FileManager.default.urls(for: .applicationSupportDirectory,
    in: .userDomainMask)[0].appendingPathComponent("Orca Voice")
  #if CODEX_MEMORY_FIXTURE
    static let file = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent("codex-projects.json")
  #else
    static let file = directory.appendingPathComponent("codex-projects.json")
  #endif
  static func read() throws -> [String: String] {
    guard FileManager.default.fileExists(atPath: file.path) else { return [:] }
    return try JSONDecoder().decode([String: String].self, from: Data(contentsOf: file))
  }
  static func path(_ folder: String) -> String {
    URL(fileURLWithPath: folder).resolvingSymlinksInPath().standardizedFileURL.path
  }
  static func reportScope(_ folder: String) -> String {
    guard !Breathe.providerFree, !folder.isEmpty else { return "" }
    return scope(folder) ?? (Breathe.embedded ? "" : URL(fileURLWithPath: folder).lastPathComponent)
  }
  static func valid(_ scope: String) -> Bool {
    scope.range(of: #"\A[a-zA-Z0-9][a-zA-Z0-9_.-]{0,99}\z"#, options: .regularExpression) != nil
  }
  static func scope(_ folder: String) -> String? {
    guard !Breathe.providerFree else { return nil }
    guard folder.hasPrefix("/"), let name = try? read()[path(folder)], valid(name) else { return nil }
    return name
  }
  static func set(_ folder: String, scope: String?) throws {
    guard !Breathe.providerFree else { throw Breathe.Failure.offline }
    guard folder.hasPrefix("/"), scope.map(valid) ?? true else { throw Breathe.Failure.invalid }
    var projects = try read()
    projects[path(folder)] = scope
    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    try JSONEncoder().encode(projects).write(to: file, options: .atomic)
  }
}

extension Breathe {
  struct ProjectMatch {
    let id, date, excerpt: String
  }

  func searchProject(_ folder: String, scope: String, query: String) -> [ProjectMatch]? {
    guard Self.embedded, CodexProjects.scope(folder) == scope,
      let result = DesktopRuntime.call("memory.searchProject", ["folder": folder, "query": query]),
      result["scope"] as? String == scope, CodexProjects.scope(folder) == scope,
      let rows = result["records"] as? [Object], rows.count <= 3
    else { return nil }
    var matches = [ProjectMatch]()
    for row in rows {
      guard let id = row["id"] as? String, let date = row["date"] as? String,
        let excerpt = row["excerpt"] as? String, !excerpt.isEmpty else { return nil }
      matches.append(ProjectMatch(id: id, date: date, excerpt: excerpt))
    }
    return matches
  }

  func codexContext(_ scope: String) throws -> String {
    let data = try call("context_resume", ["scope": scope, "brief": true, "limit": 5])
    guard data["scope"] as? String == scope,
      let recent = data["recent"] as? [Object], let open = data["open_work"] as? [Object]
    else { throw Failure.invalid }
    var lines = [String]()
    if let handoff = data["handoff"] as? Object, let text = handoff["content"] as? String {
      lines.append("Latest handoff\n" + String(text.prefix(1400)))
    }
    let work = (data["work"] as? Object).map { [$0] } ?? []
    for item in (work + open).prefix(6) {
      guard let title = item["title"] as? String, let status = item["status"] as? String else {
        throw Failure.invalid
      }
      let owner = (item["claimed_by"] as? String).map { " · claimed by " + $0 } ?? ""
      let reason = (item["blocker"] as? String).map { " · " + $0 } ?? ""
      lines.append(String((status + owner + " · " + title + reason).prefix(360)))
    }
    for row in recent.prefix(5) {
      guard let kind = row["kind"] as? String, kind != "handoff",
        let title = row["title"] as? String, let summary = row["summary"] as? String else { continue }
      lines.append(String((kind + " · " + title + "\n" + summary).prefix(420)))
    }
    return lines.joined(separator: "\n\n")
  }

  func saveCodexNote(_ scope: String, kind: String, content: String) throws -> String {
    let text = content.trimmingCharacters(in: .whitespacesAndNewlines)
    guard CodexProjects.valid(scope), ["decision", "preference", "handoff"].contains(kind),
      !text.isEmpty, text.unicodeScalars.count <= 1500 else { throw Failure.invalid }
    let response = try call("memory_capture", [
      "scope": scope, "kind": kind, "source": "orca-voice-codex",
      "title": String(text.prefix(90)), "content": text,
    ])
    guard let id = response["id"] as? String, !id.isEmpty else { throw Failure.invalid }
    return id
  }
}

struct CodexRun {
  let scope, work, context, folder: String

  init(_ memory: Breathe, scope: String, job: Job) throws {
    self.scope = scope
    folder = job.folder
    context = try memory.codexContext(scope)
    guard CodexProjects.scope(folder) == scope else { throw Breathe.Failure.invalid }
    work = try memory.register(scope: scope, key: job.id.uuidString, recipient: "Codex run",
      brief: job.edit ? "Approved local edit" : "Read-only request")
    try transition(memory, "active", "Preparing a local Codex run")
  }

  func transition(_ memory: Breathe, _ status: String, _ reason: String) throws {
    let data = try memory.call("work_transition", ["id": work, "status": status, "reason": reason])
    guard let item = data["work"] as? Breathe.Object, item["scope"] as? String == scope,
      item["id"] as? String == work, item["status"] as? String == status
    else { throw Breathe.Failure.invalid }
  }

  func finish(_ memory: Breathe, phase: Phase, answer: String) throws {
    let finished = phase == .finished
    let status = finished ? "done" : phase == .stopped ? "cancelled" : "blocked"
    let note = "Local Codex run · " + phase.rawValue + ". This records execution only."
    try transition(memory, status, note)
    guard CodexProjects.scope(folder) == scope else { return }
    let result = try memory.call("work_evidence_record", [
      "id": work, "level": "implementation", "producer": "orca-voice-codex",
      "authority": "local", "note": note,
    ])
    guard result["event"] is Breathe.Object else { throw Breathe.Failure.invalid }
    guard finished || phase == .blocked else { return }
    let summary = String((VoiceBrief.lines(answer).first ?? "").prefix(900))
    let id = try memory.saveCodexNote(scope, kind: "handoff", content: note + "\n" + summary)
    let link = try memory.call("work_link_memory", ["work_id": work, "memory_id": id, "relation": "handoff"])
    guard link["linked"] as? Bool == true else { throw Breathe.Failure.invalid }
  }
}
