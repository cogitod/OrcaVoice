import AppKit
import SwiftUI

@main struct Preview {
  @MainActor static func main() throws {
    let _ = NSApplication.shared
    let output = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? ".")
    UserDefaults.standard.register(defaults: ["voiceShowActivity": true])
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let desk = Desk(
      file: root.appendingPathComponent("journal"), binary: URL(fileURLWithPath: "/usr/bin/false"))
    let voice = Voice()
    var respond: ((String) -> Void)?
    let live = Voice { _, reply in respond = reply }
    desk.book.folder = "/Projects/Store"
    live.conducting = true
    live.startConversation(desk)
    for thought in ["Fix checkout", "Keep guest access", "Test on mobile"] { respond?(thought) }
    for _ in 0..<5 { Meter.shared.push(0.93) }
    live.listening = true
    live.partial = "Ask the Store bot to fix checkout and keep guest access."
    let attention = Attention()
    var reviewResponse: ((String) -> Void)?
    let reviewing = Voice { _, callback in reviewResponse = callback }
    reviewing.mode = .hosted
    reviewing.allowFinalReview = { true }
    reviewing.conducting = true
    reviewing.attention = attention
    let address = "00000000-0000-4000-8000-000000000003"
    let chat = AgentFeed.Agent(
      paneKey: "fixture", state: "done", repo: nil, title: "Store", workspace: "Store",
      orcaSessionId: address, kind: "chat", hostId: "local", lastAssistantMessage: nil)
    attention.directory = Conductor(
      bots: [.init(id: "store", name: "Store", home: address, paused: false)], groups: [],
      sessions: [chat])
    reviewing.conversationEngine.handler = { _, finish in
      finish(
        ConversationResult(
          reply: "", summary: "Checkout",
          intent:
            "Fix mobile checkout\n\n• Preserve guest access.\n• Verify that a guest can place an order on mobile.",
          clarification: "", action: "propose", recipients: ["bot:Store"]))
    }
    let cloud = AgentFeed.Agent(paneKey: "api", state: "working", repo: "AetherCloud",
      title: "Queue health", workspace: "API", orcaSessionId: "demo-cloud", kind: "chat",
      hostId: "local", lastAssistantMessage: nil)
    let parts = AgentFeed.Agent(paneKey: "parts", state: "waiting", repo: "PartWise",
      title: "Parts import", workspace: "Parts", orcaSessionId: "demo-parts", kind: "chat",
      hostId: "local", lastAssistantMessage: nil)
    attention.directory = Conductor(bots: attention.directory.bots + [
      .init(id: "cloud", name: "AetherCloud", home: "demo-cloud", paused: false),
      .init(id: "parts", name: "PartWise", home: "demo-parts", paused: false)],
      groups: [], sessions: [chat, cloud, parts])
    attention.activity.snapshot = ActivitySnapshot(scope: "Store", projects: [
      .init(scope: "Store", active: 3, blocked: 1, lastChange: Date().addingTimeInterval(-120))],
      tasks: [.init(title: "Verify guest checkout on mobile", state: "active", owner: "codex:fixture")],
      fetched: Date().addingTimeInterval(-4))
    attention.activity.orcaFetched = Date().addingTimeInterval(-2)
    reviewing.startConversation(desk)
    reviewResponse?("Ask Store to fix checkout")
    reviewing.listening = true
    let request = Attention()
    let task = Job(folder: "/Projects/Store", request: "Verify checkout", edit: false,
      phase: .blocked, answer: "NEED_INPUT: Should the mobile checkout test include guest orders?")
    desk.book.jobs.append(task)
    request.requestedJob = task.id
    let content = VStack(alignment: .center, spacing: 20) {
      VoicePanel(desk: desk, voice: voice, attention: request)
      HStack(alignment: .top, spacing: 20) {
        VoicePanel(desk: desk, voice: live, attention: attention, activityOpen: true)
        VoicePanel(desk: desk, voice: reviewing, attention: attention, historyOpen: true)
      }
    }.padding(30).background(Color(white: 0.85))
    let host = NSHostingView(rootView: content)
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 680, height: 280), styleMask: .borderless,
      backing: .buffered, defer: false)
    window.contentView = host
    window.setContentSize(host.fittingSize)
    RunLoop.main.run(until: Date().addingTimeInterval(0.25))
    host.layoutSubtreeIfNeeded()
    print(host.bounds)
    guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
      throw CocoaError(.fileWriteUnknown)
    }
    host.cacheDisplay(in: host.bounds, to: bitmap)
    try bitmap.representation(using: .png, properties: [:])?.write(
      to: output.appendingPathComponent("preview.png"))

    if CommandLine.arguments.contains("--activity-only") { return }
    let settings = NSHostingView(
      rootView: VoiceSettingsView(
        voice: voice, desk: desk, speaker: voice.speaker, session: voice.session,
        provider: .constant(.preferred)))
    window.contentView = settings
    window.setContentSize(settings.fittingSize)
    RunLoop.main.run(until: Date().addingTimeInterval(1.5))
    settings.layoutSubtreeIfNeeded()
    guard let shot = settings.bitmapImageRepForCachingDisplay(in: settings.bounds) else {
      throw CocoaError(.fileWriteUnknown)
    }
    settings.cacheDisplay(in: settings.bounds, to: shot)
    try shot.representation(using: .png, properties: [:])?.write(
      to: output.appendingPathComponent("settings.png"))
    var measured: [CGFloat] = []
    let bar = NSHostingController(
      rootView: VoicePanel(
        desk: desk, voice: voice, attention: attention,
        resize: { size in
          measured.append(size.width)
          window.setContentSize(size)
        }))
    bar.sizingOptions = []
    window.contentViewController = bar
    window.setContentSize(bar.view.fittingSize)
    RunLoop.main.run(until: Date().addingTimeInterval(0.2))
    voice.listening = true
    RunLoop.main.run(until: Date().addingTimeInterval(0.35))
    print("Measured widths", measured)
    guard measured.first == 360, measured.last == 360 else { throw CocoaError(.coderInvalidValue) }
  }
}
