import AVFoundation
import Foundation

@main struct Check {
  static func latency(_ folder: URL) throws {
    guard let pipe = SpeechPipeline(resources: folder), ConversationMode.appleAvailable else {
      print("Local speech or Apple unavailable")
      return
    }
    defer { pipe.stop() }
    let chat = ConversationEngine()
    let tts = NativeSpeech()
    tts.outputVolume = 0
    let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
    let session = VoiceSession()
    session.begin()
    let clips = try FileManager.default.contentsOfDirectory(
      at: folder, includingPropertiesForKeys: nil
    )
    .filter { $0.pathExtension == "raw" }.sorted { $0.path < $1.path }
    var ready = false
    var summary = ""
    pipe.receive = { if $0.kind == "ready" { ready = true } }
    let deadline = Date().addingTimeInterval(20)
    while !ready && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    guard ready else { throw CocoaError(.fileReadUnknown) }
    for (index, url) in clips.enumerated() {
      let data = try Data(contentsOf: url)
      let pcm = data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
      let end = Double(pcm.lastIndex { abs($0) > 0.01 } ?? 0) / 16000
      var done = false
      var heard = ""
      var final = 0
      var model = 0
      let start = ProcessInfo.processInfo.systemUptime
      func sinceEnd() -> Int { Int((ProcessInfo.processInfo.systemUptime - start - end) * 1000) }
      tts.event = { mark in
        if mark == "playback" {
          session.samples.append(sinceEnd())
          print(heard, "STT", final, "Apple", model - final, "playback", sinceEnd(), "ms")
          done = true
        }
      }
      pipe.receive = { event in
        guard event.id == index, event.kind == "final", heard.isEmpty else { return }
        heard = event.text
        final = sinceEnd()
        chat.run(
          .apple,
          ConversationRequest(
            purpose: .brainstorm, summary: summary, recent: heard, conducting: true)
        ) { response in
          guard let response else {
            done = true
            return
          }
          summary = response.summary
          model = sinceEnd()
          let prefs = SpeechSettings()
          tts.speak(prefs.utterance(response.reply), settings: prefs) { _ in done = true }
        }
      }
      for i in stride(from: 0, to: pcm.count, by: 512) {
        let count = min(512, pcm.count - i)
        let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count))!
        buf.frameLength = buf.frameCapacity
        pcm.withUnsafeBufferPointer {
          buf.floatChannelData![0].update(from: $0.baseAddress! + i, count: count)
        }
        let delay = Double(i + count) / 16000 - (ProcessInfo.processInfo.systemUptime - start)
        if delay > 0 { RunLoop.main.run(until: Date().addingTimeInterval(delay)) }
        if !heard.isEmpty { break }
        pipe.push(buf, id: index)
      }
      while !done && sinceEnd() < 15000 { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
      chat.cancel()
      tts.stop()
    }
    print(session.latency, "of", clips.count, "synthetic clips, output muted")
  }
  static func checkSpeechTurns() {
    var turn = SpeechTurn()
    func event(_ segment: Int, _ kind: String, _ text: String) -> SpeechPipeline.Event {
      .init(id: 1, segment: segment, reason: nil, confidence: nil, kind: kind, text: text,
        silence: nil, decode: nil, detection: nil)
    }
    turn.playing("I will check on your project.")
    precondition(turn.begin(1))
    turn.stopped()
    precondition(turn.echo("Check on your project."))
    precondition(turn.echo("I will check on the project."))
    precondition(!turn.echo("Wait, change that."))
    precondition(turn.accepts(event(1, "partial", "Go ahead")) && turn.active)
    precondition(turn.accepts(event(1, "final", "Go ahead and wait")) && !turn.active)
    precondition(!turn.accepts(event(1, "final", "Go ahead")))
    precondition(!turn.begin(1) && turn.begin(2))
    precondition(!turn.accepts(event(1, "final", "Yes")) && turn.active)
    precondition(turn.accepts(event(2, "rejected", "")) && !turn.active)
    precondition(SpeechTurn.incidental("That’s") && SpeechTurn.incidental("Okay."))
    precondition(!SpeechTurn.incidental("That's what I wanted."))
    print("PASS: playback leakage, incomplete turns, stale and duplicate finals")
  }
  static func main() throws {
    if let i = CommandLine.arguments.firstIndex(of: "--latency") {
      try latency(URL(fileURLWithPath: CommandLine.arguments[i + 1]))
      return
    }
    if CommandLine.arguments.contains("--final-trial") {
      let engine = ConversationEngine()
      let source =
        "Ask Store to change checkout to blue. Actually make it green instead. Keep guest checkout. Do not deploy."
      let request = ConversationRequest(
        purpose: .compile, summary: "", recent: source, conducting: true, finalReview: true)
      var done = false
      engine.usage = { print("Luna tokens", $0) }
      engine.converse(.apple, request) { result in
        print(
          "Synthetic review", result?.action ?? "unavailable", result?.recipients ?? [],
          result?.intent ?? "")
        done = true
      }
      while !done { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
      return
    }
    if CommandLine.arguments.contains("--native-trial") {
      signal(SIGPIPE, SIG_IGN)
      let engine = NativeSpeech()
      engine.outputVolume = CommandLine.arguments.contains("--audible") ? 1 : 0
      let catalog = NativeVoice.discover()
      print("Catalog", catalog.count)
      precondition(catalog.allSatisfy {
        $0.language == "en-US" && ["Premium", "Enhanced"].contains($0.quality)
      })
      print(catalog.map { $0.id })
      func run(_ id: String, check: Bool) -> Bool {
        var result: Bool?
        let prefs = SpeechSettings(identifier: id)
        engine.speak(
          prefs.utterance("Good morning. Would you like to continue where we left off?"),
          settings: prefs, check: check
        ) { result = $0 }
        let deadline = Date().addingTimeInterval(20)
        while result == nil && deadline > Date() {
          RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        }
        print(id, engine.status, engine.results[id] ?? "")
        return result == true
      }
      precondition(!run("com.apple.speech.synthesis.voice.Bahh", check: true))
      precondition(!run("com.apple.voice.compact.en-US.Samantha", check: true))
      precondition(!run("say:Bells", check: true))
      if let first = catalog.first {
        precondition(run(first.id, check: true))
        precondition(run("say:Bells", check: false) && engine.actual.contains(first.id))
      } else {
        precondition(!run("", check: false))
        precondition(!run("say:Bells", check: false))
      }
      return
    }
    if CommandLine.arguments.contains("--compare-models") {
      guard ConversationEngine.subscriptionCLI() != nil else {
        print("ChatGPT sign-in unavailable")
        return
      }
      for mode in [ConversationMode.apple, .hosted, .hybrid] {
        let trial = ModelTrial()
        trial.run(mode)
        while trial.running != nil { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
        print(mode.rawValue, trial.reports[mode] ?? "No result")
        fflush(stdout)
      }
      return
    }
    if CommandLine.arguments.contains("--apple-trial") {
      print(ConversationMode.appleStatus)
      let trial = ModelTrial()
      trial.run(.apple, rounds: 3)
      while trial.running != nil { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
      print(trial.reports[.apple] ?? "No result")
      return
    }
    if DesktopRuntime.enabled {
      let done = DispatchSemaphore(value: 0)
      DispatchQueue.global().async {
        let roster = DesktopRuntime.directory([])
        precondition(roster.bots.count == 1 && roster.groups.count == 1)
        let item = DesktopRuntime.items(roster.bots)!.first!
        let send = ["agent", "send", "--id", "orca_session_id:home", "--text", "Fixture"]
        precondition(DesktopRuntime.agent(send) == nil)
        precondition(DesktopRuntime.agent(send) != nil)
        let b = Breathe { method, args in
          if method == "work_search" { return ["work": []] }
          precondition(method == "work_create")
          var row = args
          row["id"] = UUID().uuidString
          row["status"] = "planned"
          return ["work": row]
        }
        let room = OwnerAction.room(roster.groups[0], ["Store"], "Check the sample")
        precondition(
          room.perform(b, scope: "fixture", session: UUID(), authorized: { true }).hasPrefix(
            "Posted to"))
        let reply = OwnerAction.reply(item, "Blue")
        precondition(
          reply.perform(b, scope: "fixture", session: UUID(), authorized: { true }).hasPrefix(
            "Reply recorded"))
        precondition(
          reply.perform(b, scope: "fixture", session: UUID(), authorized: { true }).contains(
            "changed"))
        done.signal()
      }
      precondition(done.wait(timeout: .now() + 15) == .success)
      return
    }
    checkSpeechTurns()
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
    echo '{"type":"turn.completed","usage":{"input_tokens":12,"output_tokens":9}}'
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
    try checkVoiceRouting(root)
    var prompts = [String]()
    var respond: ((String) -> Void)?
    let voice = Voice { line, reply in
      prompts.append(line)
      respond = reply
    }
    voice.allowFinalReview = { true }
    desk.finished = { job in _ = voice.continueConversation(job, desk) }
    desk.book.draft = ""
    voice.startConversation(desk)
    let before = desk.book.jobs.count
    respond?("Which files changed?")
    respond?("Include tests")
    respond?("Include tests")
    respond?("Orca send")
    precondition(
      desk.book.jobs.count == before && desk.book.draft == "Which files changed?\nInclude tests")
    respond?("Orca review")
    respond?("Skip tests")
    respond?("Orca send")
    precondition(desk.book.jobs.count == before)
    respond?("Orca undo")
    respond?("Orca review")
    precondition(
      prompts.last!.contains(
        "Goal\nWhich files changed?\nDetails in order (later corrections take priority)\n1. Include tests"
      ))
    let stale = respond
    respond?("Orca send")
    stale?("Orca send")
    let timeout = Date().addingTimeInterval(6)
    while prompts.last != "Ready" && Date() < timeout {
      RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    }
    precondition(prompts.last == "Ready" && voice.conversation)
    respond?("End voice.")
    precondition(
      !voice.conversation && desk.book.jobs.count == before + 1
        && desk.book.jobs.first?.edit == false)
    print("PASS: read-only conversation, spoken continuation and no send on stop")
    let attention = Attention()
    attention.sessions = [request.target]
    voice.attention = attention
    voice.startConversation(desk)
    respond?("Orca bots")
    respond?("Orca one")
    respond?("Orca wait")
    precondition(voice.waitingForChat)
    let updated = AgentFeed.Agent(
      paneKey: "home", state: "done", repo: nil, title: "Home", workspace: "Sample",
      orcaSessionId: session, kind: "chat", hostId: "local", lastAssistantMessage: "Which branch?")
    voice.observe(AgentFeed(ok: true, result: .init(agents: [updated], truncated: false)), desk) {
      _ in
    }
    precondition(!voice.waitingForChat && prompts.last!.contains("Which branch?"))
    respond?("New goal")
    respond?("Orca review")
    precondition(
      voice.target?.id == request.target.id && prompts.last!.contains(request.target.name))
    desk.book.draft = "Changed"
    respond?("Orca send")
    precondition(!attention.sending && desk.book.draft == "Changed")
    respond?("End voice")
    let missing = Desk(
      file: root.appendingPathComponent("missing-state"),
      binary: root.appendingPathComponent("missing-cli"))
    missing.book.folder = root.path
    voice.startConversation(missing)
    respond?("Check status")
    respond?("Orca review")
    respond?("Orca send")
    precondition(prompts.last == "Failed")
    respond?("End voice")
    var long = Journal(folder: "project")
    for n in 0..<6 {
      long.jobs.append(
        Job(
          folder: "project", request: "request \(n)", edit: false,
          phase: .finished, answer: String(repeating: "x", count: 10000) + "end \(n)"))
    }
    long.draft = "now"
    precondition(long.enqueue(edit: false))
    let context = long.jobs[0].context
    precondition(
      context.count <= 8000 && context.contains("end 3") && !context.contains("request 4"))
    print("PASS: stale review, bot selection, multi-turn assembly and bounded context")
    var topics = Journal(folder: "Alpha")
    let scopeA = topics.resumeVoice(.apple)
    precondition(scopeA.hasPrefix("OrcaVoice-topic-"))
    var legacy = Journal(folder: "Alpha")
    let oldMode = ConversationMode.apple.rawValue
    legacy.drafts["orca-voice:" + oldMode] = "Private Alpha"
    precondition(legacy.resumeVoice(.apple) != Breathe.scope(.apple) && legacy.draft.isEmpty)
    legacy.voiceTopics = ["Alpha": oldMode]
    precondition(legacy.resumeVoice(.hosted) == Breathe.scope(.apple) && legacy.draft == "Private Alpha")
    legacy.voiceTopics = ["Alpha": oldMode, "Beta": oldMode]
    precondition(legacy.resumeVoice(.apple) != Breathe.scope(.apple))
    legacy.folder = "Beta"
    precondition(legacy.resumeVoice(.apple) != Breathe.scope(.apple) && legacy.draft.isEmpty)
    precondition(legacy.drafts["orca-voice:" + oldMode] == "Private Alpha")
    topics.draft = "Sunday, not Friday"
    topics.voiceBuffer = nil
    topics = try JSONDecoder().decode(Journal.self, from: JSONEncoder().encode(topics))
    precondition(topics.resumeVoice(.hybrid) == scopeA && topics.draft == "Sunday, not Friday")
    topics.folder = "Beta"
    precondition(topics.resumeVoice(.hosted) != scopeA && topics.draft.isEmpty)
    let local = ConversationRequest(purpose: .brainstorm, summary: "", recent: "How are you?")
    precondition(local.route(.hybrid).0 == .apple && local.route(.capture).0 == .capture)
    let complex = ConversationRequest(
      purpose: .brainstorm, summary: "", recent: "Brainstorm alternatives")
    precondition(complex.route(.hybrid).0 == .apple && complex.route(.apple).0 == .apple)
    let depth = ConversationRequest(
      purpose: .brainstorm, summary: "", recent: "Compare options in depth")
    precondition(depth.route(.hybrid).0 == .apple && depth.route(.hybrid, remaining: 0).0 == .apple)
    precondition(depth.route(.apple).0 == .apple)
    let mention = ConversationRequest(
      purpose: .brainstorm, summary: "",
      recent: "What if I say ask my team to compare options in depth?")
    precondition(mention.route(.hybrid).0 == .apple)
    let compile = ConversationRequest(purpose: .compile, summary: "", recent: "Plan")
    precondition(
      compile.route(.hybrid, remaining: 0).0 == .apple && compile.route(.hybrid).0 == .hosted)
    let gated = ConversationRequest(
      purpose: .compile, summary: "", recent: "Ask Store", conducting: true, finalReview: true)
    precondition(
      gated.route(.apple).0 == .hosted && gated.route(.apple, remaining: 0).0 == .capture)
    precondition(!Voice.stopCommand("“Stop”"))
    let blocked = ConversationEngine()
    blocked.resetAllowance(0)
    blocked.handler = { _, _ in preconditionFailure("Exceeded cloud limit") }
    var refused = false
    blocked.converse(.hybrid, gated) { refused = $0 == nil }
    precondition(refused)
    let handsFree = Desk(file: root.appendingPathComponent("hands-free"), binary: binary)
    handsFree.book.folder = root.path
    handsFree.finished = { job in _ = voice.continueConversation(job, handsFree) }
    voice.conducting = true
    voice.mode = .hosted
    var compilations = 0
    voice.conversationEngine.handler = { request, finish in
      precondition(request.purpose != .brainstorm)
      if request.purpose == .compile {
        precondition(
          request.recent.contains("Note 1\n") && request.recent.contains("Revised ending")
            && !request.recent.contains("Note 100"))
        compilations += 1
      }
      finish(
        ConversationResult(
          reply: "Ready", summary: "Notes", intent: "Inspect notes", clarification: ""))
    }
    voice.startConversation(handsFree)
    precondition(SpokenControl.listen("If I say just listen, what happens?") == nil)
    precondition(SpokenControl.listen("She said, “just listen.”") == nil)
    precondition(SpokenControl.listen("We should just listen to the interview.") == nil)
    precondition(SpokenControl.listen("Please don’t respond yet.") == "")
    precondition(SpokenControl.listen("Let me finish.") == "")
    precondition(SpokenControl.listen("So just listen. Keep the animation.") == "Keep the animation.")
    respond?(
      "I have several things I want to discuss. Just listen for now, and I'll tell you when I'm finished."
    )
    precondition(voice.collecting && handsFree.book.draft.contains("several things"))
    respond?("List projects")
    precondition(handsFree.book.draft.contains("List projects"))
    respond?("Just listen")
    for index in 1...100 { respond?("Note \(index)") }
    respond?("Pause")
    voice.startConversation(handsFree)
    precondition(voice.collecting)
    respond?("Correction replace last Revised ending")
    precondition(compilations == 0 && handsFree.book.jobs.isEmpty)
    respond?("Apply those changes.")
    precondition(compilations == 1 && handsFree.book.jobs.isEmpty)
    handsFree.book.folder = root.appendingPathComponent("other").path
    respond?("Go ahead")
    precondition(handsFree.book.jobs.isEmpty)
    handsFree.book.folder = root.path
    respond?("Start working on it")
    let confirm = respond
    confirm?("Go ahead")
    confirm?("Go ahead")
    let batchDeadline = Date().addingTimeInterval(5)
    while voice.pending != nil && Date() < batchDeadline {
      RunLoop.main.run(until: Date().addingTimeInterval(0.02))
    }
    precondition(
      handsFree.book.jobs.count == 1 && handsFree.book.jobs.first?.tokens == 21
        && handsFree.book.jobs.first?.edit == false && handsFree.book.draft.isEmpty)
    respond?("Pause")
    precondition(!voice.conversation && voice.muted && !voice.listening)
    voice.conducting = false
    print(
      "PASS: hands-free batching, correction, changed project, one read-only approval and token accounting"
    )
    let chatDesk = Desk(file: root.appendingPathComponent("chat-state"), binary: binary)
    chatDesk.book.folder = root.path
    chatDesk.finished = { job in _ = voice.continueConversation(job, chatDesk) }
    voice.mode = .local
    var calls = 0
    voice.conversationEngine.handler = { request, complete in
      calls += 1
      precondition(request.prompt.count < 12000)
      let brief = request.purpose == .compile ? "Use blue instead of red" : "Orca send"
      complete(
        ConversationResult(
          reply: "Tell me more", summary: "Kept \(calls)", intent: brief, clarification: ""))
    }
    let log = root.appendingPathComponent("runs")
    let baseline = try String(contentsOf: log, encoding: .utf8)
    voice.startConversation(chatDesk)
    for n in 1...100 {
      respond?("Thought \(n) " + String(repeating: "a", count: 110))
    }
    let saved = Desk(file: root.appendingPathComponent("chat-state"), binary: binary)
    precondition(saved.book.notes?[root.path]?.summary == "Kept 100")
    precondition(
      saved.book.draft.contains("Thought 1 ") && saved.book.draft.contains("Thought 100 "))
    respond?("Actually use blue instead of red")
    respond?("Orca complex")
    respond?("Okay, execute everything we discussed.")
    precondition(voice.reviewed != nil && chatDesk.book.jobs.isEmpty)
    let beforeApproval = try String(contentsOf: log, encoding: .utf8)
    precondition(beforeApproval == baseline)
    respond?("Orca send")
    let until = Date().addingTimeInterval(6)
    while calls < 103 && Date() < until {
      RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    }
    let afterApproval = try String(contentsOf: log, encoding: .utf8)
    precondition(
      afterApproval.split(separator: "\n").count == baseline.split(separator: "\n").count + 1)
    precondition(chatDesk.book.jobs.first?.request == "Use blue instead of red" && calls == 103)
    precondition(chatDesk.book.jobs.first?.args.contains("model_reasoning_effort=\"high\"") == true)
    let archive = try String(
      contentsOf: root.appendingPathComponent("conversation.jsonl"), encoding: .utf8)
    precondition(archive.contains("Thought 1 ") && archive.contains("Actually use blue"))
    respond?("End voice")
    print(
      "PASS: 100 simulated turns, raw archive, persisted summary, one authorized execution and report"
    )
    var delayed: ConversationEngine.Completion?
    voice.conversationEngine.handler = { _, callback in delayed = callback }
    voice.startConversation(chatDesk)
    respond?("Keep this thought")
    precondition(voice.thinking)
    voice.stopConversation()
    delayed?(ConversationResult(reply: "late", summary: "late", intent: "Run", clarification: ""))
    precondition(
      !voice.conversation && voice.reviewed == nil && chatDesk.book.draft == "Keep this thought")
    voice.conversationEngine.handler = { _, callback in callback(nil) }
    voice.startConversation(chatDesk)
    respond?("Orca review")
    respond?("Orca send")
    precondition(chatDesk.book.jobs.count == 1 && voice.reviewed == nil)
    respond?("Stop")
    precondition(chatDesk.book.draft == "Keep this thought")
    precondition(!voice.conversation && chatDesk.book.draft == "Keep this thought")
    print("PASS: late callback, unavailable model and stop cannot execute")
    let other = AgentFeed.Agent(
      paneKey: "another", state: "done", repo: nil, title: "Home", workspace: "Sample",
      orcaSessionId: "00000000-0000-4000-8000-000000000002", kind: "chat", hostId: "local",
      lastAssistantMessage: nil)
    let bots = [
      Conductor.Bot(id: "one", name: "Store", home: session, paused: false),
      Conductor.Bot(id: "two", name: "Design", home: other.orcaSessionId!, paused: false),
      Conductor.Bot(id: "three", name: "Idle", home: "missing", paused: true),
    ]
    let roster = Conductor(
      bots: bots,
      groups: [.init(id: "g", name: "Product", members: ["one", "two"], remote: false)],
      sessions: [chat, other])
    let group = try roster.resolve(["group:Product"])
    precondition(group.chats.map(\.id) == ["home", "another"])
    precondition((try? roster.resolve(["bot:Idle"])) == nil)
    precondition((try? roster.resolve(["session:Home"])) == nil)
    precondition((try? roster.resolve(["group:Product", "bot:Store"])) == nil)
    let changed = Conductor(
      bots: bots, groups: [.init(id: "g", name: "Product", members: ["two"], remote: false)],
      sessions: [chat, other])
    let newGroup = try changed.resolve(["group:Product"])
    precondition(!group.matches(newGroup))
    attention.directory = roster
    voice.conducting = true
    voice.conversationEngine.handler = { _, callback in
      callback(
        ConversationResult(
          reply: "", summary: "store", intent: "Check checkout", clarification: "",
          action: "propose", recipients: ["bot:Store"]))
    }
    voice.startConversation(chatDesk)
    precondition(chatDesk.book.draft.isEmpty)
    respond?("What's running?")
    precondition(prompts.last!.contains("2 sessions"))
    voice.allowFinalReview = { false }
    respond?("Ask Store to check checkout")
    precondition(voice.needsLuna && voice.reviewed == nil && voice.route == nil)
    voice.allowFinalReview = { true }
    respond?("Orca review")
    precondition(voice.conversationEngine.actualMode == .hosted)
    precondition(voice.route?.label == "Store" && voice.reviewed != nil)
    respond?("No")
    respond?("Yes")
    precondition(!attention.sending && voice.reviewed == nil && voice.route == nil)
    respond?("Stop")
    precondition(chatDesk.book.draft == "Keep this thought")
    print(
      "PASS: group membership, ambiguous session, paused bot, spoken status and stale confirmation")
    let usage = LunaUsage.parse(Data("""
      {"type":"turn.completed","usage":{"input_tokens":12,"cached_input_tokens":8,"output_tokens":9}}
      {"type":"turn.completed","usage":{"input_tokens":6,"output_tokens":1}}
      {"type":"turn.completed","usage":{"input_tokens":3,"cached_input_tokens":4}}
      """.utf8))
    precondition(usage.input == 21 && usage.cached == 8 && usage.uncached == 4
      && usage.output == 10 && usage.missing == 1 && usage.missingCache == 2)
    precondition(LunaUsage.parse(Data()).missing == 1)
    let sample =
      "Hold production. Keep the OneTake design. Actually, navigation can change. Have PartWise run tests and report back."
    attention.directory = Conductor(
      bots: [.init(id: "front", name: "AetherCloud", home: session, paused: false)], groups: [],
      sessions: [chat])
    voice.conversationEngine.handler = { _, callback in
      callback(
        .init(
          reply: "", summary: sample, intent: sample, clarification: "", action: "propose",
          recipients: ["bot:OneTake", "bot:PartWise"],
          assignments: ["Keep design except navigation.", "Run tests and report back."]))
    }
    voice.startConversation(chatDesk)
    respond?("new topic")
    respond?(sample)
    if voice.reviewed == nil { respond?("Orca review") }
    precondition(
      voice.route?.label == "AetherCloud" && prompts.last!.contains("Hold production")
        && prompts.last!.contains("OneTake. Keep design except navigation.")
        && prompts.last!.contains("PartWise. Run tests and report back."))
    voice.conversationEngine.handler = { _, callback in
      callback(
        .init(
          reply: "", summary: sample, intent: sample, clarification: "", action: "propose",
          recipients: ["bot:OneTake", "bot:PartWise"],
          assignments: ["Forward PartWise feedback", "Run tests"]))
    }
    respond?("Actually, keep navigation too.")
    precondition(voice.reviewed == nil && voice.route == nil)
    respond?("yes")
    precondition(!attention.sending && voice.reviewed == nil)
    respond?("cancel")
    precondition(!voice.conversation && !attention.sending)
    precondition(
      Voice.playbackStop("Reading the draft. Orca stop!") && !Voice.playbackStop("yes send it"))
    let scope = chatDesk.book.resumeVoice(.local)
    chatDesk.book.voiceBuffer = nil
    var checkpoint: Breathe.Object = [:]
    var tasks = [Breathe.Object]()
    var offlineResume = false
    let client = Breathe { operation, args in
      guard args["scope"] as? String == scope else { throw Breathe.Failure.invalid }
      switch operation {
      case "memory_capture":
        checkpoint = args
        return ["id": "fixture"]
      case "handoff_get":
        let content = checkpoint["content"] as! String
        return [
          "scope": scope,
          "handoff": [
            "current_id": "fixture",
            "content": String(content.dropFirst(args["content_offset"] as! Int).prefix(1500)),
          ],
        ]
      case "context_resume":
        if offlineResume { throw Breathe.Failure.offline }
        var preview = checkpoint
        let content = preview["content"] as! String
        preview["truncated_from_chars"] = content.count
        preview["content"] = String(content.prefix(1500))
        preview["id"] = "fixture"
        return ["scope": scope, "handoff": preview, "open_work": tasks]
      case "work_search":
        let q = args["query"] as! String
        return ["work": tasks.filter { q.isEmpty || ($0["description"] as! String).contains(q) }]
      case "work_create":
        var row = args
        row["id"] = UUID().uuidString
        row["status"] = "planned"
        tasks.append(row)
        return ["work": row]
      default: throw Breathe.Failure.invalid
      }
    }
    let state = Breathe.State(summary: String(repeating: sample, count: 40))
    try client.save(state, scope: scope)
    let resumed = try client.resume(scope)
    precondition(
      resumed.0.session == state.session && resumed.0.summary == state.summary
        && (try? client.resume(Breathe.scope(.hosted))) == nil)
    var sent = [String]()
    let ledger = root.appendingPathComponent("delivery")
    let all = AgentFeed(ok: true, result: .init(agents: [chat, other], truncated: false))
    func deliverFixture(_ route: Conductor.Route, offline: Bool = false, uncertain: Bool = false)
      -> Delivery.Outcome
    {
      Delivery.run(
        route, brief: "Report", folder: scope, source: "Report", file: ledger,
        register: { key, name in
          if offline { throw Breathe.Failure.offline }
          return try client.register(scope: scope, key: key, recipient: name, brief: "Report")
        }, session: state.session,
        refresh: {
          if sent.count == 1 && route.chats.count == 2 { return nil }
          return (all, roster)
        },
        send: { args in
          let address = String(args[3].dropFirst("orca_session_id:".count))
          sent.append(address)
          if uncertain { return nil }
          return Data(receipt.replacingOccurrences(of: session, with: address).utf8)
        })
    }
    precondition(!deliverFixture(group, offline: true).complete && sent.isEmpty)
    precondition(deliverFixture(group).accepted.count == 1)
    let retry = try Delivery.load(ledger)[scope]!.remaining(group)
    precondition(retry.chats.count == 1 && deliverFixture(retry).complete)
    precondition(
      !deliverFixture(group).complete && sent == [session, other.orcaSessionId!] && tasks.count == 2
    )
    try Delivery.clear(scope, file: ledger)
    precondition(
      !deliverFixture(group, uncertain: true).complete && !deliverFixture(group).complete
        && sent.count == 3)
    print(
      "PASS: AetherCloud routing, playback command isolation, Breathe scope, resume, offline, partial retry and uncertain receipt"
    )
    let resumedVoice = Voice(breathe: client) { line, reply in
      prompts.append(line)
      respond = reply
    }
    resumedVoice.mode = .local
    resumedVoice.conducting = true
    resumedVoice.attention = attention
    func waitForReply(_ issue: () -> Void) {
      respond = nil
      issue()
      let deadline = Date().addingTimeInterval(2)
      while respond == nil && Date() < deadline {
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
      }
      precondition(respond != nil)
    }
    offlineResume = true
    waitForReply { resumedVoice.startConversation(chatDesk) }
    precondition(prompts.last?.contains("Sending is paused") == true)
    offlineResume = false
    let reconnect = respond
    waitForReply { reconnect?("Reconnect to Breathe") }
    respond?("recap")
    precondition(prompts.last?.hasPrefix(sample) == true)
    let askTasks = respond
    waitForReply { askTasks?("list tasks") }
    precondition(prompts.last?.contains("planned") == true && resumedVoice.reviewed == nil)
    respond?("yes")
    precondition(!attention.sending)
    let beforeMessage = chatDesk.book.draft
    respond?("Message Orca bot AetherCloud saying Check the backlog")
    precondition(resumedVoice.reviewed == beforeMessage && prompts.last!.contains("confirm message"))
    respond?("yes")
    precondition(resumedVoice.reviewed == nil && !attention.sending)
    respond?("confirm message")
    precondition(resumedVoice.reviewed == nil && chatDesk.book.draft == beforeMessage)
    respond?("stop")
    print("PASS: resumed spoken recap and Breathe task list cannot restore an approval")
    precondition(Voice.stopCommand("Or can stop.") && !Voice.stopCommand("don't stop"))
    precondition(Voice.productionAction("deploy to production") && !Voice.productionAction(sample))
    precondition(OwnerAction.protected("Permission to deploy?"))
    let records = TurnReceipt.pending(scope, file: ledger)
    precondition(records.count == 2 && records[0].session == session)
    let correlated = records[0]
    func envelope(_ result: [String: Any]) -> Data? {
      try? JSONSerialization.data(withJSONObject: ["ok": true, "result": result])
    }
    let actual = correlated.check { args in
      if args[1] == "wait" {
        return envelope([
          "status": "done", "turn": "own", "outcome": "success", "requestId": correlated.request,
          "orcaSessionId": session,
        ])
      }
      return envelope([
        "orcaSessionId": session, "kind": "chat",
        "entries": [
          ["role": "user", "text": "Report" + WorkspaceRequest.tracking(correlated.work, UUID())],
          ["role": "assistant", "text": "Verified"],
          ["role": "user", "text": "Another task about BreatheMCP work " + correlated.work],
          ["role": "assistant", "text": "Different answer"],
        ],
      ])
    }
    precondition(actual?.hasSuffix("Verified") == true)
    precondition(
      correlated.check { _ in envelope(["requestId": "wrong", "status": "done"]) } == nil)
    let evidence = Breathe { method, _ in
      let row: Breathe.Object = [
        "scope": scope, "id": correlated.work, "status": "done", "title": "Tests",
      ]
      if method == "work_search" { return ["work": [row]] }
      return [
        "work": row,
        "events": [
          [
            "kind": "evidence", "work_id": correlated.work,
            "payload": ["level": "implementation", "note": "Built"],
          ],
          [
            "kind": "evidence", "work_id": "other",
            "payload": ["level": "verification", "note": "Passed"],
          ],
        ],
      ]
    }
    precondition(
      (try? evidence.evidence(scope))
        == "Tests. Status done. Recorded implementation evidence. Built")
    print(
      "PASS: exact receipt, isolated evidence, later unrelated reply, spoken interruption and production hold"
    )
    if let offset = CommandLine.arguments.firstIndex(of: "--audio-log") {
      let dir = URL(fileURLWithPath: CommandLine.arguments[offset + 1]).deletingLastPathComponent()
      let pipe = SpeechPipeline(resources: dir)!
      defer { pipe.stop() }
      var ready = false
      var final = ""
      var onset: Date?
      pipe.receive = { event in
        if event.kind == "ready" { ready = true }
        if event.kind == "onset" { onset = Date() }
        if event.kind == "final" { final = event.text }
      }
      let by = Date().addingTimeInterval(15)
      while !ready && Date() < by { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
      precondition(ready)
      let file = try Data(contentsOf: dir.appendingPathComponent("voice.raw"))
      let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
      let clock = Date()
      var first: Double?
      for i in stride(from: 0, to: file.count, by: 2048) {
        let frames = min(2048, file.count - i) / 4
        let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))!
        buf.frameLength = buf.frameCapacity
        let samples = buf.floatChannelData![0]
        file.copyBytes(
          to: UnsafeMutableBufferPointer(start: samples, count: frames), from: i..<(i + frames * 4))
        if first == nil && (0..<frames).contains(where: { abs(samples[$0]) > 0.01 }) {
          first = Double(i) / 64000
        }
        RunLoop.main.run(until: clock.addingTimeInterval(Double(i + frames * 4) / 64000))
        pipe.push(buf, id: 123)
      }
      while final.isEmpty && Date() < by {
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
      }
      precondition(Voice.stopCommand(final))
      let latency = onset!.timeIntervalSince(clock) - first!
      print("Synthetic speech onset to Swift callback:", Int(latency * 1000), "ms")
      precondition(latency < 0.5)
      let lines = try String(contentsOfFile: CommandLine.arguments[offset + 1], encoding: .utf8)
        .split(separator: "\n")
      let statements = try lines.compactMap { line -> String? in
        let event = try JSONSerialization.jsonObject(with: Data(line.utf8)) as! [String: Any]
        return event["kind"] as? String == "final" ? event["text"] as? String : nil
      }
      for text in statements {
        if !resumedVoice.conversation { waitForReply { resumedVoice.startConversation(chatDesk) } }
        if Voice.stopCommand(text) {
          respond?(text)
          precondition(!resumedVoice.conversation)
        } else if Conductor.key(text).contains("tasks") {
          let ask = respond
          waitForReply { ask?(text) }
          precondition(prompts.last!.contains("planned"))
        }
      }
      precondition(!attention.sending && !resumedVoice.conversation)
      print(
        "PASS: synthetic speech to local recognition to spoken task responses and cancellation")
    }
    for (flag, mode) in [("--local", ConversationMode.local), ("--luna", .hosted)]
    where CommandLine.arguments.contains(flag) {
      let engine = ConversationEngine()
      if mode == .local { engine.prepareLocal() }
      defer { engine.closeLocal() }
      RunLoop.main.run(until: Date().addingTimeInterval(1.2))
      var done = false
      var received = false
      engine.run(
        mode,
        ConversationRequest(purpose: .brainstorm, summary: "", recent: sample, conducting: true)
      ) { result in
        print(
          result == nil
            ? mode.rawValue + " unavailable. No fallback."
            : mode.rawValue + " " + (result?.action ?? "") + " "
              + (result?.recipients ?? []).joined(separator: ", ") + " " + (result?.intent ?? ""))
        let names = result?.recipients?.map { String($0.split(separator: ":").last ?? "") } ?? []
        received = true
        print("Assignments", result?.assignments ?? [], result?.clarification ?? "")
        if let brief = result?.coordination(for: names) { print(brief) }
        fflush(stdout)
        done =
          result?.action == "propose" && Set(names) == Set(["OneTake", "PartWise"])
          && result?.coordination(for: names)?.lowercased().contains("navigation") == true
      }
      let deadline = Date().addingTimeInterval(50)
      while !received && Date() < deadline {
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
      }
      precondition(done)
    }
    if CommandLine.arguments.contains("--routing") {
      let engine = ConversationEngine()
      var done = false
      engine.run(
        .hosted,
        ConversationRequest(
          purpose: .brainstorm, summary: "",
          recent: "Ask the Store bot to check guest checkout on mobile", conducting: true)
      ) { answer in
        print(
          "Hosted route:", answer?.action ?? "none", answer?.recipients ?? [], answer?.intent ?? "")
        done = true
      }
      let deadline = Date().addingTimeInterval(55)
      while !done && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
    }
    if CommandLine.arguments.contains("--hosted") {
      let engine = ConversationEngine()
      var done = false
      engine.run(
        .hosted,
        ConversationRequest(
          purpose: .compile, summary: "Make the sample square red.",
          recent: "Correction, make the square blue instead.")
      ) { answer in
        print("Hosted synthetic brief:", answer?.intent ?? "Unavailable")
        done = answer?.intent.lowercased().contains("blue") == true
      }
      let deadline = Date().addingTimeInterval(55)
      while !done && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
      if !done { throw CocoaError(.coderInvalidValue) }
    }
    if CommandLine.arguments.contains("--live") {
      for topic in ["projects", "workspaces"] {
        print(topic, "pages:", Conductor.inventory(topic)?.count ?? 0)
      }
      let expired = Breathe.Transport(sessionID: UUID().uuidString)
      let recovered = Breathe(call: expired.call)
      _ = try recovered.resume(Breathe.scope(.hosted))
      _ = try recovered.tasks(Breathe.scope(.hosted))
      print("PASS: expired MCP session recovered and reused for hosted task reads")
      let local = Breathe()
      print(
        "Breathe local resume:", (try? local.resume(scope)) != nil, "task list:",
        (try? local.tasks(scope)) != nil)
      guard let feed = AgentFeed.read() else { fatalError("Cannot read Orca") }
      let directory = Conductor.read(feed.result.agents)
      let vocabulary = VoiceVocabulary.read(FileManager.default.currentDirectoryPath)
      print("Local vocabulary:", vocabulary.repositories.count, "repositories,",
        vocabulary.hints(directory).count, "speech hints")
      print("Orca health:", OrcaControl.health())
      let snapshot = try ActivitySnapshot.read("OrcaVoice", using: local)
      print("Breathe activity:", snapshot.projects.count, "projects,", snapshot.tasks.count, "recent tasks")
      let peers = try local.peers("OrcaVoice")
      print("Breathe active claims:", peers.count)
      let started = ProcessInfo.processInfo.systemUptime
      let answer = directory.localAnswer("Is either CloudBot working on the backlog properly?",
        vocabulary: vocabulary, previous: nil)
      print("Local backlog resolution:", answer?.backlog == true,
        Int((ProcessInfo.processInfo.systemUptime - started) * 1000), "ms")
      print("Directory:", directory.bots.count, "bots,", directory.groups.count, "groups")
      for bot in directory.bots where !bot.paused {
        print("Active home chat resolved:", (try? directory.resolve(["bot:" + bot.name])) != nil)
      }
      print("Orca live: \(feed.result.agents.count) sessions, \(feed.blocked.count) waiting")
    }
    print(
      "PASS: buffer, reload, single dispatch, modes, queue, cancel, recovery and scoped history")
  }
}

extension Check {
  static func checkVoiceRouting(_ root: URL) throws {
    let work = UUID().uuidString
    let delivery = UUID()
    let client = "codex:fixture"
    var claim: Breathe.Object = ["active": true, "work_id": work, "repository_id": "Demo",
      "client_instance_id": client, "generation": "first"]
    var writes = 0
    let service = Breathe { method, args in
      let row: Breathe.Object = ["id": work, "scope": "Demo", "status": "active",
        "claim": claim, "title": "Plan backlog"]
      switch method {
      case "context_resume":
        return ["scope": args["scope"]!, "handoff": NSNull(), "open_work": []]
      case "work_search": return ["work": args["scope"] as? String == "Demo" ? [row] : []]
      case "work_get": return ["work": row]
      case "mesh_sync":
        return ["status": "joined", "repository_id": "Demo", "client_instance_id": args["client_instance_id"]!,
          "lease_capability": "fixture"]
      case "coordination_write":
        writes += 1
        let binding = args["binding"] as! Breathe.Object
        return ["action": "send", "receipt": ["state": "committed", "idempotency_key": args["idempotency_key"]!],
          "message": ["id": "one", "sender_client_instance_id": binding["client_instance_id"]!,
            "repository_id": "Demo", "recipient_client_instance_id": args["recipient_client_instance_id"]!]]
      default: throw Breathe.Failure.invalid
      }
    }
    let peers = try service.peers("Demo")
    precondition(peers.count == 1)
    let peer = peers[0]
    let accepted = service.send("Hello", to: peer, delivery: delivery) { true }
    precondition(accepted.hasPrefix("Breathe accepted") && writes == 1)
    claim["generation"] = "reassigned"
    let refused = service.send("Hello", to: peer, delivery: UUID()) { true }
    precondition(refused.contains("Nothing sent") && writes == 1)
    let desk = Desk(file: root.appendingPathComponent("direct-routing"), binary: root.appendingPathComponent("missing"))
    desk.book.folder = root.appendingPathComponent("Demo").path
    var receive: ((String) -> Void)?
    let voice = Voice(breathe: service) { _, reply in receive = reply }
    voice.conducting = true
    voice.mode = .hosted
    voice.conversationEngine.handler = { _, _ in preconditionFailure("Local messages must not use the model") }
    func say(_ words: String?) {
      let respond = receive
      receive = nil
      if let words { respond?(words) } else { voice.startConversation(desk) }
      let deadline = Date().addingTimeInterval(3)
      while receive == nil && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
      precondition(receive != nil)
    }
    say(nil)
    say("List Breathe agents")
    say("Message Breathe agent one saying Check the backlog")
    precondition(voice.reviewed != nil && voice.cue.contains("Check the backlog"))
    say("yes")
    say("confirm message")
    precondition(writes == 1 && voice.reviewed == nil)
    say("Message Breathe agent one saying Check the backlog")
    say("confirm message")
    say("confirm message")
    precondition(writes == 2 && voice.session.dispatches == 1 && desk.book.draft.isEmpty)
    voice.stopConversation()
    var identity = "wt2:local:first"
    let call: OrcaControl.Call = { args in
      precondition(args == ["worktree", "list"])
      let row: Breathe.Object = ["displayName": "Sample", "hostId": "local",
        "identity": ["key": identity], "isUnread": true]
      return try? JSONSerialization.data(withJSONObject: ["ok": true, "result": ["worktrees": [row]]])
    }
    let control = OrcaControl.lookup(.read, "sample", call: call)!
    identity = "wt2:local:second"
    precondition(control.perform(authorized: { true }, call: call).contains("Nothing requested"))
    let directory = Conductor(bots: [.init(id: "b", name: "Lantern", home: "home", paused: false)],
      groups: [], sessions: [])
    var vocab = VoiceVocabulary(folder: "/Demo")
    vocab.aliases["lanterns"] = "Lantern"
    precondition(vocab.hints(directory) == ["Lantern"])
    precondition(directory.localAnswer("What are lanterns working on?", vocabulary: vocab, previous: nil)?.entity == "Lantern")
    precondition((try? directory.resolve(["bot:lanterns"])) == nil)
    precondition(OrcaControl.parse("mark workspace sample in review")?.0 == .review)
    print("PASS: Breathe agent claim replacement and Orca workspace identity changes invalidate approval")
  }
}
