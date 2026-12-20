import AppKit
import Carbon.HIToolbox
import Combine
import SwiftUI

extension SpeechSubtitleView {
  func bind() {
    reset()
    versions.apply = {
      desk.book.draft = $0
      selection = NSRange(location: $0.utf16.count, length: 0)
    }
    if monitor == nil {
      monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
        guard event.window is Panel, expanded, event.window?.attachedSheet == nil,
          (event.window?.firstResponder as? NSTextView)?.hasMarkedText() != true
        else { return event }
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if voice.conversation && event.keyCode != 53 { return event }
        if flags == .command && event.keyCode == 2 {
          talk()
          return nil
        }
        if flags == .option && [123, 124].contains(event.keyCode) {
          versions.move(event.keyCode == 123 ? -1 : 1)
          return nil
        }
        guard flags.isEmpty else { return event }
        switch event.keyCode {
        case 53: park()
        case 48: toggleHistory()
        case 125, 126:
          guard recent else { return event }
          index = max(0, min(desk.book.jobs.count - 1, index + (event.keyCode == 125 ? 1 : -1)))
        case 36, 76:
          if attention.answering != nil { return nil }
          if voice.listening {
            voice.end()
          } else if recent && desk.book.jobs.indices.contains(index) {
            restore(desk.book.jobs[index])
          } else if canSend {
            submit(false)
          }
        default: return event
        }
        return nil
      }
    }
    voice.commit = { words in
      if commands
        && words.lowercased().trimmingCharacters(in: .punctuationCharacters) == "orca send"
      {
        submit(false)
        return true
      } else {
        append(words)
        return false
      }
    }
    desk.finished = { job in
      if voice.continueConversation(job, desk) {
        showReply = true
        return
      }
      if job.phase == .finished && job.folder == desk.book.folder {
        showReply = true
        expanded = true
        schedulePark()
      }
      if job.phase == .failed && attention.alerts {
        voice.speak("Task failed. Check the activity in History.")
      } else if speak && job.phase == .finished && !voice.busy {
        voice.speak(job.phase == .finished ? job.answer : "Task failed. Check history.")
      }
    }
  }
  func append(_ words: String) {
    var text = desk.book.draft
    if !text.isEmpty { text += "\n" }
    versions.record(text.trimmingCharacters(in: .newlines))
    desk.book.draft = text + words
    versions.record(desk.book.draft)
    selection = NSRange(location: desk.book.draft.utf16.count, length: 0)
  }
  func choose() {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    if panel.runModal() == .OK, let url = panel.url {
      let initial = desk.book.folder.isEmpty ? desk.book.draft : ""
      desk.book.folder = url.resolvingSymlinksInPath().path
      if !initial.isEmpty {
        append(initial)
        desk.book.drafts.removeValue(forKey: "")
      }
    }
  }
}

final class Panel: NSPanel {
  override var canBecomeKey: Bool { true }
}
#if !ORCA_PREVIEW
  @main
#endif
final class App: NSObject, NSApplicationDelegate {
  let attention = Attention()
  let voice = Voice(breathe: Breathe())
  let desk = Desk(
    file: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("Orca Voice/tasks.json"),
    binary: URL(
      fileURLWithPath: ["/opt/homebrew/bin/codex", "/usr/local/bin/codex"].first {
        FileManager.default.isExecutableFile(atPath: $0)
      } ?? "/opt/homebrew/bin/codex"))
  var panel: Panel!
  var item: NSStatusItem!
  private var muteKey: EventHotKeyRef?
  private var keyHandler: EventHandlerRef?
  private func registerMute() {
    var event = EventTypeSpec(
      eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
    let target = GetApplicationEventTarget()
    let installed = InstallEventHandler(
      target,
      { _, _, context in
        guard let context else { return OSStatus(eventNotHandledErr) }
        let owner = Unmanaged<App>.fromOpaque(context).takeUnretainedValue()
        owner.voice.mute()
        return noErr
      }, 1, &event, Unmanaged.passUnretained(self).toOpaque(), &keyHandler)
    let id = EventHotKeyID(signature: 0x4F52_4341, id: 1)
    if installed != noErr
      || RegisterEventHotKey(
        UInt32(kVK_ANSI_M), UInt32(controlKey | optionKey), id, target, 0, &muteKey) != noErr
    {
      voice.notice = "Mute shortcut unavailable. Tap the bubble to mute."
    }
  }

  private var termination: DispatchSourceSignal?
  private var parentExit: DispatchSourceProcess?
  private var ownership: Int32 = -1

  private func superviseDesktop() {
    let quit = { NSApp.terminate(nil) }
    signal(SIGTERM, SIG_IGN)
    let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
    source.setEventHandler(handler: quit)
    termination = source
    source.resume()
    let parent = getppid()
    guard parent > 1 else { quit(); return }
    let watcher = DispatchSource.makeProcessSource(identifier: parent, eventMask: .exit, queue: .main)
    watcher.setEventHandler(handler: quit)
    parentExit = watcher
    watcher.resume()
    if getppid() != parent { quit() }
  }

  private let wake = WakeListener()
  private var wakeIndicator: AnyCancellable?
  private var presentation: AnyCancellable?
  private var engaged = false
  var status: AnyCancellable?
  static func main() {
    signal(SIGPIPE, SIG_IGN)
    let directory = CodexProjects.directory
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    let lock = open(directory.appendingPathComponent("voice.lock").path,
      O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
    guard lock >= 0, flock(lock, LOCK_EX | LOCK_NB) == 0 else { return }
    let app = NSApplication.shared
    let delegate = App()
    delegate.ownership = lock
    app.delegate = delegate
    withExtendedLifetime(delegate) { app.run() }
  }
  func resize(_ size: CGSize) {
    guard let panel = self.panel, size.height > 0, size.width > 0 else { return }
    let before = panel.frame.width > 100
    let after = size.width > 100
    let delta: CGFloat = before == after ? 0 : (after ? 1 : -1)
    var rect = NSRect(
      x: panel.frame.minX - 8 * delta, y: panel.frame.maxY - size.height,
      width: size.width, height: size.height)
    if let screen = panel.screen?.visibleFrame {
      rect.origin.x = max(screen.minX, min(screen.maxX - size.width, rect.minX))
      rect.origin.y = max(screen.minY, min(screen.maxY - size.height, rect.minY))
    }
    panel.setFrame(rect, display: true)
  }
  func applicationDidFinishLaunching(_ note: Notification) {
    if DesktopRuntime.enabled { superviseDesktop() }
    panel = Panel(
      contentRect: NSRect(x: 0, y: 0, width: 420, height: 385),
      styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered, defer: false)
    panel.acceptsMouseMovedEvents = true
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.level = .floating
    panel.hidesOnDeactivate = false
    panel.isMovableByWindowBackground = true
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    let host = NSHostingController(
      rootView: VoicePanel(
        desk: desk, voice: voice, attention: attention,
        resize: { [weak self] size in self?.resize(size) }))
    host.sizingOptions = []
    panel.contentViewController = host
    panel.setContentSize(host.view.fittingSize)
    panel.center()
    if let area = NSScreen.main?.visibleFrame {
      panel.setFrameTopLeftPoint(NSPoint(x: area.midX - 102, y: area.minY + 150))
    }
    if let point = UserDefaults.standard.string(forKey: "voicePosition").map(NSPointFromString),
      NSScreen.screens.contains(where: { $0.visibleFrame.contains(point) })
    {
      panel.setFrameTopLeftPoint(point)
      resize(panel.frame.size)
    }
    item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    item.button?.image = NSImage(
      systemSymbolName: "waveform.circle", accessibilityDescription: "Orca Voice")
    status = desk.$book.map { book in
      let count = book.jobs.filter { [.waiting, .running].contains($0.phase) }.count
      return count > 0 ? " \(count)" : book.jobs.first.map { " " + $0.phase.rawValue } ?? ""
    }.removeDuplicates().sink { [weak self] label in self?.item.button?.title = label }
    item.button?.target = self
    item.button?.action = #selector(toggle)
    let menu = NSMenu()
    let edit = NSMenu(title: "Edit")
    for (name, key) in [("Cut", "x"), ("Copy", "c"), ("Paste", "v"), ("Select All", "a")] {
      edit.addItem(
        withTitle: name,
        action: NSSelectorFromString(name == "Select All" ? "selectAll:" : name.lowercased() + ":"),
        keyEquivalent: key)
    }
    let editItem = NSMenuItem()
    editItem.submenu = edit
    menu.addItem(editItem)
    NSApp.mainMenu = menu
    voice.session.setup(desk.archive.deletingLastPathComponent())
    desk.pruneArchive()
    NSWorkspace.shared.notificationCenter.addObserver(
      self, selector: #selector(sleeping), name: NSWorkspace.willSleepNotification, object: nil)
    voice.attention = attention
    attention.presentationEnabled = ProcessInfo.processInfo.environment["ORCA_BACKGROUND_LAUNCH"] != "1"
    if attention.presentationEnabled { registerMute() }
    presentation = Publishers.CombineLatest3(
      attention.$requestedJob, attention.$requestedAgent, voice.$conversation
    ).map { job, agent, conversation in
      job != nil || agent != nil || conversation
    }.removeDuplicates().receive(on: DispatchQueue.main).sink { [weak self] needed in
      guard let self, self.attention.presentationEnabled else { return }
      if needed {
        self.engaged = true
        if !self.panel.isVisible { self.panel.orderFrontRegardless() }
      } else if self.engaged {
        self.engaged = false
        self.panel.orderOut(nil)
      }
    }
    wakeIndicator = voice.$wakeReady.combineLatest(voice.$wakeStatus, voice.$wakeEnabled)
      .sink { [weak self] ready, label, enabled in
        self?.item.button?.image = NSImage(systemSymbolName: ready ? "ear" : "waveform.circle",
          accessibilityDescription: ready ? label : "Orca Voice")
        self?.item.button?.toolTip = enabled ? label : "Orca Voice"
      }
    wake.attach(voice, attention, desk)
    attention.start(desk, voice)
  }
  @objc private func sleeping() {
    if voice.listening || voice.conversation {
      voice.mute()
      voice.notice = "Paused for sleep. Tap to resume."
    }
    voice.hush()
  }
  func applicationWillTerminate(_ notification: Notification) {
    wake.stop()
    desk.shutdown()
    voice.conversationEngine.cancel()
    voice.conversationEngine.closeLocal()
    if let muteKey { UnregisterEventHotKey(muteKey) }
    if let keyHandler { RemoveEventHandler(keyHandler) }
    if panel.isVisible {
      UserDefaults.standard.set(
        NSStringFromPoint(NSPoint(x: panel.frame.minX, y: panel.frame.maxY)),
        forKey: "voicePosition")
    }
    voice.stopConversation()
    voice.hush()
  }
  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool
  {
    show()
    return true
  }
  func show() {
    if !attention.presentationEnabled {
      attention.presentationEnabled = true
      registerMute()
      attention.update(force: true)
    }
    panel.makeKeyAndOrderFront(nil)
  }
  @objc func toggle() {
    if panel.isVisible {
      voice.stopConversation()
      voice.hush()
      attention.dismissRequest()
      voice.end()
      panel.orderOut(nil)
    } else {
      show()
    }
  }
}

struct Changes: View {
  let folder: String
  @State var patch: String?
  var body: some View {
    Button(patch == nil ? "Show current tracked changes" : "Hide changes") {
      if patch != nil {
        patch = nil
        return
      }
      patch = "Reading project…"
      Task {
        let path = folder
        let result = await Task.detached { Self.read(path) }.value
        if patch != nil { patch = result }
      }
    }
    if let patch { Text(patch).font(.caption.monospaced()).textSelection(.enabled) }
  }
  nonisolated static func read(_ folder: String) -> String {
    let process = Process()
    let pipe = Pipe()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    process.currentDirectoryURL = URL(fileURLWithPath: folder)
    process.arguments = [
      "--no-pager", "-c", "core.fsmonitor=false", "diff", "--no-ext-diff", "--no-textconv",
      "--no-color", "HEAD", "--", ".",
    ]
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    do { try process.run() } catch { return error.localizedDescription }
    var data = Data()
    while true {
      let chunk = pipe.fileHandleForReading.availableData
      if chunk.isEmpty { break }
      data.append(chunk.prefix(32769 - data.count))
    }
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { return "Could not compare this folder with HEAD." }
    if data.isEmpty { return "No tracked changes since HEAD." }
    return "Current changes since HEAD, including other work.\n"
      + String(decoding: data.prefix(32768), as: UTF8.self)
      + (data.count > 32768 ? "\nPreview truncated." : "")
  }
}

extension SpeechSubtitleView {
  func schedulePark() {
    fold?.cancel()
    let item = DispatchWorkItem {
      guard !voice.conversation, !hovering, !voice.listening, !waiting, !recent, !confirm,
        attention.answering == nil,
        !focused, desk.book.draft.isEmpty
      else { return }
      expanded = false
    }
    fold = item
    DispatchQueue.main.asyncAfter(deadline: .now() + (showReply ? 6 : 1), execute: item)
  }
  func park() {
    voice.stopConversation()
    attention.cancel()
    voice.end()
    focused = false
    NSApp.keyWindow?.makeFirstResponder(nil)
    recent = false
    showReply = false
    expanded = false
  }
  func orbTap() {
    if voice.conversation {
      voice.stopConversation()
      return
    }
    if voice.listening || text.isEmpty || attention.answering != nil {
      talk()
      return
    }
    expanded = true
    recent = false
    contextOpen.toggle()
  }
  func talk() {
    if voice.conversation {
      voice.stopConversation()
      return
    }
    expanded = true
    if attention.answering != nil {
      attention.cancel()
      return
    }
    if voice.listening {
      voice.end()
      focused = true
      return
    }
    if desk.book.folder.isEmpty { choose() }
    if !desk.book.folder.isEmpty {
      showReply = false
      contextOpen = false
      recent = false
      voice.toggle()
    }
  }
  func reset() {
    contextOpen = false
    snapshot?.cancel()
    versions.reset(desk.book.draft)
    selection = NSRange(location: desk.book.draft.utf16.count, length: 0)
    showReply = false
  }
  func saveLater() {
    snapshot?.cancel()
    let item = DispatchWorkItem { versions.record(desk.book.draft) }
    snapshot = item
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.65, execute: item)
  }
  func submit(_ edit: Bool) {
    guard canSend else { return }
    if desk.book.folder.isEmpty {
      choose()
      return
    }
    desk.send(edit: edit)
    if desk.book.draft.isEmpty {
      reset()
      focused = false
      recent = false
      schedulePark()
    }
  }
  func toggleHistory() {
    contextOpen = false
    recent.toggle()
    index = 0
  }
  func restore(_ job: Job) {
    guard !voice.listening else { return }
    if desk.book.folder != job.folder {
      desk.book.folder = job.folder
      versions.reset(desk.book.draft)
    }
    append(job.request)
    recent = false
    focused = true
  }
}
