#!/bin/bash
# Two real, read-only Codex requests. Project memory lives only in this process.
set -euo pipefail
cd "$(dirname "$0")"
export ORCA_BACKGROUND_LAUNCH=1
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
git init --quiet "$tmp/Project"
cat > "$tmp/Smoke.swift" <<'SWIFT'
import Foundation

@main struct Smoke {
  static func main() throws {
    signal(SIGPIPE, SIG_IGN)
    let base = URL(fileURLWithPath: CommandLine.arguments[1])
    let folder = base.appendingPathComponent("Project").path
    let token = "violet-" + UUID().uuidString.prefix(8)
    try CodexProjects.set(folder, scope: "Fixture")
    precondition(CodexProjects.scope(folder) == "Fixture" && CodexProjects.scope(folder + "-other") == nil)
    var decision = ""
    var handoff: Breathe.Object?
    var linked = 0
    let client = Breathe { name, args in
      let scope = "Fixture"
      switch name {
      case "context_resume":
        if args["scope"] as? String != scope {
          return ["scope": args["scope"]!, "open_work": [], "handoff": NSNull()]
        }
        let record = ["kind": "decision", "title": "Project bird", "summary": decision]
        return ["scope": scope, "open_work": [], "recent": [record], "handoff": handoff as Any]
      case "work_search": return ["work": []]
      case "work_create":
        var row = args
        row["id"] = UUID().uuidString
        row["status"] = "planned"
        return ["work": row]
      case "work_transition":
        var row = args
        row["scope"] = scope
        return ["work": row]
      case "work_evidence_record": return ["event": ["kind": "evidence"]]
      case "memory_capture":
        if args["scope"] as? String == scope {
          if args["kind"] as? String == "decision" { decision = args["content"] as! String }
          else { handoff = args }
        }
        return ["id": "fixture"]
      case "work_link_memory":
        linked += 1
        return ["linked": true]
      default: throw Breathe.Failure.invalid
      }
    }
    let review = Desk(file: base.appendingPathComponent("voice"), binary: base, memory: client)
    review.book.folder = folder
    var reply: ((String) -> Void)?
    let voice = Voice(breathe: client) { _, receive in reply = receive }
    voice.conducting = true
    voice.mode = .hosted
    voice.conversationEngine.handler = { _, _ in preconditionFailure("Unexpected hosted chat") }
    func say(_ text: String?) {
      let receive = reply
      reply = nil
      if let text { receive?(text) } else { voice.startConversation(review) }
      let until = Date().addingTimeInterval(4)
      while reply == nil && Date() < until { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
      precondition(reply != nil)
    }
    say(nil)
    say("Remember for Codex the project bird is a raven")
    say("no")
    precondition(decision.isEmpty)
    say("Remember for Codex the project bird is a kestrel")
    say("confirm memory")
    precondition(decision == "the project bird is a kestrel")
    print("Verified spoken review, cancellation and confirmed memory")
    for i in 0...1 {
      let desk = Desk(file: base.appendingPathComponent("journal-\(i)"),
        binary: URL(fileURLWithPath: CommandLine.arguments[2]), memory: client)
      desk.book.folder = folder
      desk.book.draft = i == 0
        ? "Reply with just the project bird from the decision and this code \(token). No tools."
        : "Repeat only the project bird and code from the last handoff. No tools."
      desk.send(edit: false)
      let deadline = Date().addingTimeInterval(100)
      while Date() < deadline && desk.book.jobs.first?.phase == .running {
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
      }
      client.queue.sync {}
      guard let job = desk.book.jobs.first, job.phase == .finished, job.answer.contains(token),
        job.answer.lowercased().contains("kestrel"), linked == i + 1 else {
        print("Run failed", desk.book.jobs.first?.log.suffix(5) ?? [])
        exit(1)
      }
      print("Verified Codex run", i + 1, "and linked handoff")
    }
    say("Codex memory")
    precondition(voice.cue.contains(token))
    voice.stopConversation()
    try CodexProjects.set(folder, scope: nil)
    precondition(CodexProjects.scope(folder) == nil)
    let mismatch = Breathe { _, _ in ["scope": "Other", "recent": [], "open_work": []] }
    precondition((try? mismatch.codexContext("Fixture")) == nil)
    print("Verified fresh journals and scope mismatch rejection")
  }
}
SWIFT
one-build xcrun swiftc -D CODEX_MEMORY_FIXTURE -parse-as-library SpeechPipeline.swift NativeSpeech.swift VoiceSession.swift Runtime.swift Tasks.swift CodexMemory.swift Breathe.swift Conductor.swift LocalContext.swift VoiceRouting.swift Conversation.swift Voice.swift Orb.swift Attention.swift "$tmp/Smoke.swift" -o "$tmp/smoke"
"$tmp/smoke" "$tmp" "$(command -v codex)"
