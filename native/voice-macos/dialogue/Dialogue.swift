import Foundation

@main struct DialogueFixture {
  static func main() throws {
    let question = "What is EtherCloud working on?"
    let empty = Conductor(bots: [], groups: [], sessions: [])
    precondition(empty.answer(question) == empty.answer("What is AetherCloud working on?"))
    let latest = "Orca, what's the latest from EtherCloud?"
    precondition(empty.answer(latest)?.contains("AetherCloud") == true)
    let bot = Conductor.Bot(id: "1", name: "EtherCloud", home: "2", paused: false)
    let exact = Conductor(bots: [bot], groups: [], sessions: [])
    precondition(exact.answer(question)?.contains("EtherCloud") == true)
    precondition(exact.answer(latest)?.contains("EtherCloud") == true)
    let root = URL(fileURLWithPath: CommandLine.arguments[1])
    let desk = Desk(file: root.appendingPathComponent("desk"), binary: root.appendingPathComponent("missing"))
    desk.book.folder = root.path
    var respond: ((String) -> Void)?
    let voice = Voice { _, reply in respond = reply }
    let attention = Attention()
    let home = AgentFeed.Agent(paneKey: "p", state: "working", repo: "AetherCloud",
      title: "Updates", workspace: "Orchard", orcaSessionId: "00000000-0000-4000-8000-000000000001",
      kind: "chat", hostId: "local", lastAssistantMessage: "Checking dependencies.")
    attention.directory = Conductor(bots: [.init(id: "b", name: "AetherCloud",
      home: home.orcaSessionId!, paused: false)], groups: [], sessions: [home])
    voice.attention = attention
    voice.conducting = true
    voice.mode = .hosted
    voice.allowFinalReview = { true }
    var calls = 0
    voice.conversationEngine.handler = { request, complete in
      calls += 1
      complete(ConversationResult(reply: "Use 3.5 hours. Allow a break.", summary: "", intent: request.recent, clarification: ""))
    }
    voice.startConversation(desk)
    var segment = 0
    while let words = readLine() {
      segment += 1
      voice.session.timeline.removeAll()
      voice.replay(words, segment: segment, callback: respond!)
      precondition(desk.book.jobs.isEmpty && voice.conversation)
      let events = voice.session.timeline
      if words.hasPrefix("<echo>") {
        precondition(events.contains { $0.hasSuffix("playback echo rejected") })
      }
      if words.hasPrefix("<backchannel>") {
        precondition(events.contains { $0.hasSuffix("fragment or acknowledgment") })
      }
      let outcome = events.contains { $0.hasSuffix("false interruption resumed") } ? " resumed"
        : events.contains { $0.hasSuffix("review interrupted") } ? " interrupted" : ""
      let state = voice.reviewed != nil ? "review" : voice.collecting ? "listening" : "chat"
      let draft = desk.book.draft.replacingOccurrences(of: "\n", with: "|")
      let playback = ["Use ", "No reply", "1 sessions", "1 session,", "No sessions", "AetherCloud", "Yes, I’ll"]
        .contains(where: voice.cue.hasPrefix) ? " heard=\(voice.cue)" : ""
      print("\(state)\(outcome) calls=\(calls) draft=\(draft.isEmpty ? "-" : draft)\(playback)")
    }
    let archive = try String(contentsOf: desk.archive, encoding: .utf8)
    for line in archive.split(separator: "\n") {
      let entry = try JSONSerialization.jsonObject(with: Data(line.utf8)) as! [String: Any]
      precondition(entry["role"] as? String != "authorized")
    }
    voice.stopConversation()
  }
}
