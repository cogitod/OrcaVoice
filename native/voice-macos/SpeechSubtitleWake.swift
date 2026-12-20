import AVFoundation
import AppKit
import Combine
import Speech

final class WakeListener {
  private lazy var engine = AVAudioEngine()
  private lazy var recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
  private var task: SFSpeechRecognitionTask?
  private var tapped = false
  private var generation = 0
  private var retry = Date.distantPast
  private var started = Date.distantPast
  private var candidate: DispatchWorkItem?
  private var timer: Timer?
  private var subscriptions = Set<AnyCancellable>()
  private var locked = false
  private var asleep = false
  private weak var voice: Voice?
  private weak var attention: Attention?
  private weak var desk: Desk?

  func attach(_ voice: Voice, _ attention: Attention, _ desk: Desk) {
    self.voice = voice
    self.attention = attention
    self.desk = desk
    Publishers.MergeMany(voice.$listening, voice.$conversation, voice.$muted, voice.speaker.$active)
      .filter { $0 }.sink { [weak self] _ in self?.pause() }.store(in: &subscriptions)
    voice.speaker.$active.dropFirst().filter { !$0 }.sink { [weak self] _ in
      self?.retry = Date().addingTimeInterval(0.65)
    }.store(in: &subscriptions)
    voice.$wakeEnabled.dropFirst().sink { [weak self] enabled in
      guard let self else { return }
      self.pause()
      self.schedule(enabled)
      if enabled { self.authorize() }
    }.store(in: &subscriptions)
    let workspace = NSWorkspace.shared.notificationCenter
    workspace.publisher(for: NSWorkspace.screensDidSleepNotification)
      .merge(with: workspace.publisher(for: NSWorkspace.willSleepNotification))
      .sink { [weak self] _ in
        self?.asleep = true
        self?.pause()
      }.store(in: &subscriptions)
    workspace.publisher(for: NSWorkspace.screensDidWakeNotification)
      .sink { [weak self] _ in self?.asleep = false }.store(in: &subscriptions)
    let center = DistributedNotificationCenter.default()
    for (name, value) in [
      ("com.apple.screenIsLocked", true), ("com.apple.screenIsUnlocked", false),
    ] {
      center.publisher(for: Notification.Name(name)).receive(on: DispatchQueue.main)
        .sink { [weak self] _ in
          self?.locked = value
          if value { self?.pause() }
        }.store(in: &subscriptions)
    }
    schedule(voice.wakeEnabled)
  }

  private func schedule(_ enabled: Bool) {
    timer?.invalidate()
    guard enabled else { return }
    timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
      self?.refresh()
    }
    timer?.tolerance = 0.1
  }

  private func authorize() {
    AVCaptureDevice.requestAccess(for: .audio) { [weak self] allowed in
      DispatchQueue.main.async {
        guard allowed, let self, self.voice?.wakeEnabled == true else { return }
        SFSpeechRecognizer.requestAuthorization { _ in }
      }
    }
  }

  private var available: Bool {
    guard let voice, let attention, attention.presentationEnabled, voice.wakeEnabled,
      !locked, !asleep, !voice.muted, !voice.busy, !voice.conversation,
      !attention.sending, attention.answering == nil,
      attention.activity.dictation?.contains("Recording") != true,
      !(NSApp.keyWindow?.firstResponder is NSTextView)
    else { return false }
    return true
  }

  private func refresh() {
    guard let voice else { return }
    guard available else {
      if tapped { pause() }
      return
    }
    guard Date() >= retry else { return }
    guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
      SFSpeechRecognizer.authorizationStatus() == .authorized
    else {
      if tapped { pause() }
      status("Allow Microphone and Speech Recognition in System Settings")
      return
    }
    guard let recognizer, recognizer.supportsOnDeviceRecognition, recognizer.isAvailable else {
      pause("On-device English recognition unavailable", delay: 10)
      return
    }
    if tapped {
      if !engine.isRunning || Date().timeIntervalSince(started) >= 50 { pause(delay: 0.1) }
      return
    }
    let node = engine.inputNode
    let format = node.outputFormat(forBus: 0)
    guard format.sampleRate > 0, format.channelCount > 0 else {
      pause("Microphone unavailable", delay: 5)
      return
    }
    let request = SFSpeechAudioBufferRecognitionRequest()
    request.requiresOnDeviceRecognition = true
    request.shouldReportPartialResults = true
    request.contextualStrings = ["Orca", "Hey Orca"]
    request.taskHint = .confirmation
    node.installTap(onBus: 0, bufferSize: 1024, format: nil) { buffer, _ in request.append(buffer) }
    tapped = true
    do { try engine.start() } catch {
      pause("Microphone unavailable", delay: 5)
      return
    }
    started = Date()
    let token = generation
    task = recognizer.recognitionTask(with: request) { [weak self] result, error in
      DispatchQueue.main.async {
        guard let self, self.generation == token else { return }
        if let result {
          self.candidate?.cancel()
          if Self.matches(result.bestTranscription.formattedString) {
            let work = DispatchWorkItem { [weak self] in self?.activate(token) }
            self.candidate = work
            DispatchQueue.main.asyncAfter(
              deadline: .now() + (result.isFinal ? 0 : 0.35), execute: work)
            return
          }
          if result.isFinal {
            self.pause(delay: 0.1)
            return
          }
          // End unrelated utterances so the next wake phrase starts a fresh transcript.
          let reset = DispatchWorkItem { [weak self] in
            guard let self, self.generation == token else { return }
            self.pause(delay: 0.1)
          }
          self.candidate = reset
          DispatchQueue.main.asyncAfter(deadline: .now() + 1.1, execute: reset)
        }
        if let error {
          if (error as NSError).code == 1110 {
            self.pause(delay: 0.1)
          } else {
            self.pause("Retrying wake listener", delay: 4)
          }
        }
      }
    }
    voice.wakeReady = true
    status("Listening for “Hey Orca” or “Orca”")
  }

  static func matches(_ text: String) -> Bool {
    let words = text.lowercased().split { $0.isWhitespace || $0.isPunctuation }
    return words == ["orca"] || words == ["hey", "orca"]
  }

  private func activate(_ token: Int) {
    guard token == generation, available, let voice, let desk, let attention else { return }
    pause()
    if let id = attention.requestedJob {
      if let job = desk.book.jobs.first(where: { $0.id == id }) { attention.ask(job) }
    } else if let agent = attention.requestedAgent {
      attention.readAgent(agent, listen: true)
    } else {
      let defaults = UserDefaults.standard
      let mode =
        defaults.string(forKey: "conversationProvider").flatMap(ConversationMode.init(rawValue:))
        ?? .preferred
      voice.mode = mode.usesCloud && !defaults.bool(forKey: "voiceCloudContext") ? .capture : mode
      voice.conducting = true
      voice.continuous = true
      voice.startConversation(desk)
    }
  }

  private func status(_ label: String) {
    if voice?.wakeStatus != label { voice?.wakeStatus = label }
  }

  private func pause(_ label: String = "Wake listening paused", delay: Double = 0.8) {
    generation += 1
    retry = Date().addingTimeInterval(delay)
    candidate?.cancel()
    candidate = nil
    if tapped {
      engine.stop()
      engine.inputNode.removeTap(onBus: 0)
      tapped = false
    }
    task?.cancel()
    task = nil
    if voice?.wakeReady == true { voice?.wakeReady = false }
    status(label)
  }

  func stop() {
    timer?.invalidate()
    subscriptions.removeAll()
    pause()
  }
}
