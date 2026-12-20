import AppKit
import SwiftUI

@main struct Preview {
  @MainActor static func main() throws {
    let _ = NSApplication.shared
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let desk = Desk(
      file: root.appendingPathComponent("journal"), binary: URL(fileURLWithPath: "/usr/bin/false"))
    let voice = Voice()
    var respond: ((String) -> Void)?
    let live = Voice { _, reply in respond = reply }
    desk.book.folder = "/Projects/Store"
    live.startConversation(desk)
    for thought in ["Fix checkout", "Keep guest access", "Test on mobile"] { respond?(thought) }
    for _ in 0..<5 { Meter.shared.push(0.93) }
    live.listening = true
    let attention = Attention()
    var reviewResponse: ((String) -> Void)?
    let reviewing = Voice { _, callback in reviewResponse = callback }
    reviewing.mode = .hosted
    reviewing.conversationEngine.handler = { _, finish in
      finish(
        ConversationResult(
          reply: "", summary: "Checkout",
          intent:
            "Fix mobile checkout\n\n• Preserve guest access.\n• Verify that a guest can place an order on mobile.",
          clarification: ""))
    }
    reviewing.startConversation(desk)
    reviewResponse?("Orca review")
    reviewing.listening = true
    let content = VStack(alignment: .center, spacing: 20) {
      SpeechSubtitleView(desk: desk, voice: voice, attention: attention)
      HStack(alignment: .top, spacing: 20) {
        SpeechSubtitleView(desk: desk, voice: live, attention: attention, expanded: true)
        SpeechSubtitleView(desk: desk, voice: reviewing, attention: attention, expanded: true)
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
      to: URL(fileURLWithPath: "preview.png"))

    var measured: [CGFloat] = []
    let bar = NSHostingController(
      rootView: SpeechSubtitleView(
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
    guard measured.first == 96, measured.last == 520 else { throw CocoaError(.coderInvalidValue) }
  }
}
