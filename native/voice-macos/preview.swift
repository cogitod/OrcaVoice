import AppKit
import SwiftUI

@main struct Preview {
  @MainActor static func main() throws {
    let _ = NSApplication.shared
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let desk = Desk(
      file: root.appendingPathComponent("journal"), binary: URL(fileURLWithPath: "/usr/bin/false"))
    desk.book.folder = root.path
    desk.book.draft = "Keep the hero section and simplify the rest of the page."
    let voice = Voice()
    let attention = Attention()
    let content = VStack(alignment: .leading, spacing: 20) {
      SpeechSubtitleView(desk: desk, voice: voice, attention: attention)
      SpeechSubtitleView(desk: desk, voice: voice, attention: attention, expanded: true)
    }.padding(30).background(Color(red: 0.14, green: 0.19, blue: 0.175))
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
    guard measured.first == 44, measured.last == 620 else { throw CocoaError(.coderInvalidValue) }
  }
}
