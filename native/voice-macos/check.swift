import Foundation

@main struct Check {
  static func main() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    let file = root.appendingPathComponent("state")
    let binary = root.appendingPathComponent("fixture")
    try """
    #!/bin/sh
    echo "$@" >> runs
    cat >> prompts
    echo '{"type":"item.completed","item":{"type":"agent_message","text":"Ready"}}'
    echo '{"type":"turn.completed"}'
    """.write(to: binary, atomically: true, encoding: .utf8)
    try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: binary.path)
    let desk = Desk(file: file, binary: binary)
    desk.book.folder = root.path
    for line in ["Simplify", "Keep hero", "Delete motion", "Delete motion", "Actually keep fade"] {
      desk.book.draft += line + "\n"
    }
    precondition(!fm.fileExists(atPath: root.appendingPathComponent("runs").path))
    let reload = Desk(file: file, binary: binary)
    precondition(reload.book.draft == desk.book.draft)
    desk.send(edit: false)
    desk.send(edit: false)
    precondition(desk.book.jobs.count == 1)
    precondition(
      desk.book.jobs[0].request == "Simplify\nKeep hero\nDelete motion\nActually keep fade")
    desk.book.draft = "second"
    desk.send(edit: true)
    let interrupted = Desk(file: file, binary: binary)
    precondition(interrupted.book.jobs.allSatisfy { $0.phase == .interrupted })
    desk.book.draft = "discard"
    desk.send(edit: true)
    desk.stop(desk.book.jobs[0].id)
    let deadline = Date().addingTimeInterval(8)
    while desk.book.jobs[1].phase != .finished && Date() < deadline {
      RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    }
    let runs = try String(contentsOf: root.appendingPathComponent("runs"), encoding: .utf8).split(
      separator: "\n")
    precondition(
      runs.count == 2 && runs[0].contains("read-only") && runs[1].contains("workspace-write"))
    precondition(desk.book.jobs.map(\.phase) == [.stopped, .finished, .finished])
    desk.book.draft = "next"
    var copy = desk.book
    precondition(copy.enqueue(edit: false) && copy.jobs[0].context.contains("Ready"))
    copy.folder = "/another"
    precondition(copy.draft.isEmpty)
    copy.draft = "new"
    precondition(copy.enqueue(edit: false) && copy.jobs[0].context.isEmpty)
    var job = Job(folder: root.path, request: "Update the heading", edit: false)
    job.phase = .blocked
    job.answer = "NEED_EDIT: Update the heading in Home.swift"
    let ticket = Challenge(id: job.id)
    copy.jobs.insert(job, at: 0)
    copy.draft = "Unrelated draft"
    precondition(!copy.resolve(job.id, reply: "yes", approval: ticket))
    precondition(!copy.resolve(job.id, reply: "do not " + ticket.phrase, approval: ticket))
    precondition(!ticket.accepts(ticket.phrase, for: job, now: ticket.deadline))
    precondition(!copy.resolve(job.id, reply: ticket.phrase, approval: Challenge(id: UUID())))
    precondition(copy.resolve(job.id, reply: ticket.phrase, approval: ticket))
    precondition(
      copy.jobs.first?.edit == true && copy.jobs.first?.folder == root.path
        && copy.draft == "Unrelated draft")
    precondition(!copy.resolve(job.id, reply: ticket.phrase, approval: ticket))
    job.id = UUID()
    job.answer = "NEED_INPUT: Which page?"
    copy.jobs.insert(job, at: 0)
    precondition(copy.resolve(job.id, reply: "Home page"))
    precondition(!copy.jobs[0].edit && copy.jobs[0].request.contains("Home page"))
    job.id = UUID()
    copy.jobs.insert(job, at: 0)
    let count = copy.jobs.count
    precondition(
      copy.resolve(job.id, reply: nil) && count == copy.jobs.count && copy.jobs[0].phase == .stopped
    )
    let json =
      #"{"ok":true,"result":{"agents":[{"state":"waiting","paneKey":"a","workspace":"app"},{"state":"working","paneKey":"b","workspace":"app"},{"state":"blocked","paneKey":"c","workspace":"app"}]}}"#
    let feed = try JSONDecoder().decode(AgentFeed.self, from: Data(json.utf8))
    precondition(feed.blocked.map(\.id) == ["a", "c"])
    print("PASS: spoken decisions, expiry, replay, denial, isolation and Orca waiting states")
    let session = "00000000-0000-4000-8000-000000000001"
    let chat = AgentFeed.Agent(
      paneKey: "home", state: "done", repo: nil, title: "Home", workspace: "Sample",
      orcaSessionId: session, kind: "chat", hostId: "local", lastAssistantMessage: nil)
    let request = DispatchReview(target: chat, prompt: "Check progress", folder: "/example")
    precondition(request.arguments(feed) == nil)
    let available = AgentFeed(ok: true, result: .init(agents: [chat], truncated: false))
    precondition(request.arguments(available)?.last == "Check progress")
    let receipt =
      #"{"ok":true,"result":{"status":"accepted","receipt":{"orcaSessionId":"00000000-0000-4000-8000-000000000001","requestId":"test"}}}"#
    precondition(request.accepted(Data(receipt.utf8)))
    precondition(
      !request.accepted(Data(receipt.replacingOccurrences(of: session, with: "another").utf8)))
    print("PASS: exact chat, stale target and receipt validation")
    var prompts = [String]()
    var respond: ((String) -> Void)?
    let voice = Voice { line, reply in
      prompts.append(line)
      respond = reply
    }
    desk.finished = { job in _ = voice.continueConversation(job, desk) }
    desk.book.draft = ""
    voice.startConversation(desk)
    let before = desk.book.jobs.count
    respond?("Which files changed?")
    let timeout = Date().addingTimeInterval(6)
    while prompts.count < 2 && Date() < timeout {
      RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    }
    precondition(prompts.count == 2 && prompts.last == "Ready" && voice.conversation)
    respond?("End voice.")
    precondition(
      !voice.conversation && desk.book.jobs.count == before + 1
        && desk.book.jobs.first?.edit == false)
    print("PASS: read-only conversation, spoken continuation and no send on stop")
    if CommandLine.arguments.contains("--live") {
      guard let feed = AgentFeed.read() else { fatalError("Cannot read Orca") }
      print("Orca live: \(feed.result.agents.count) sessions, \(feed.blocked.count) waiting")
    }
    print(
      "PASS: buffer, reload, single dispatch, modes, queue, cancel, recovery and scoped history")
  }
}
