import AppKit
import AVFoundation
import Speech

// Keep only this hold in memory. Never paste a truncated fallback.
final class HeldAudio: @unchecked Sendable {
  private let lock = NSLock()
  private var pcm = Data()
  private var sampleRate = 0.0
  private var overflow = false
  private var peak: Float = 0

  func append(_ data: Data, rate: Double, peak: Float) {
    lock.withLock {
      if sampleRate == 0 { sampleRate = rate }
      guard !overflow, sampleRate == rate, pcm.count + data.count <= Int(rate) * 4 * 90 else {
        overflow = true
        pcm = Data()
        return
      }
      self.peak = max(self.peak, peak)
      pcm.append(data)
    }
  }

  func ingest(_ buffer: AVAudioPCMBuffer) {
    guard let channels = buffer.floatChannelData, !buffer.format.isInterleaved else { return }
    let count = Int(buffer.frameLength)
    var best = 0
    var level: Float = 0
    for index in 0..<Int(buffer.format.channelCount) {
      let samples = UnsafeBufferPointer(start: channels[index], count: count)
      let maximum = samples.reduce(Float.zero) { max($0, abs($1)) }
      if maximum > level { best = index; level = maximum }
    }
    append(Data(bytes: channels[best], count: count * 4), rate: buffer.format.sampleRate, peak: level)
  }

  func transcribe() -> (String, String) {
    let (audio, rate, level, tooLong) = lock.withLock { (pcm, sampleRate, peak, overflow) }
    if tooLong { return ("error", "Recording too long or input changed. Try a shorter phrase.") }
    if audio.isEmpty { return ("error", "No microphone buffers. Check the input device.") }
    if level < 0.0001 { return ("error", "Microphone returned silence. Check the input and mute switch.") }
    let dir = FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent("Applications/Orca Voice.app/Contents/Resources")
    let fail = ("error", "Local speech engine unavailable. Check Orca Voice.")
    guard let path = try? String(contentsOf: dir.appendingPathComponent("node.path"), encoding: .utf8)
      .trimmingCharacters(in: .whitespacesAndNewlines) else { return fail }
    let process = Process()
    let input = Pipe(), output = Pipe()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = [dir.appendingPathComponent("worker.mjs").path]
    process.environment = ["HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin"]
    process.standardInput = input
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    do { try process.run() } catch { return fail }
    let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
    DispatchQueue.global().asyncAfter(deadline: .now() + 15, execute: timeout)
    defer { timeout.cancel() }
    DispatchQueue.global(qos: .userInitiated).async {
      defer { try? input.fileHandleForWriting.close() }
      let size = max(1, Int(rate * 0.032)) * 4
      var samples = Data(count: size * 10)
      samples.append(audio)
      samples.append(Data(count: size * 45))
      for offset in stride(from: 0, to: samples.count, by: size) {
        let chunk = samples[offset..<min(offset + size, samples.count)]
        do {
          var json = try JSONSerialization.data(withJSONObject:
            ["id": 1, "rate": rate, "pcm": chunk.base64EncodedString()])
          json.append(10)
          try input.fileHandleForWriting.write(contentsOf: json)
        } catch { return }
      }
    }
    let data = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { return fail }
    var phrases = [String]()
    for line in data.split(separator: 10) {
      guard let event = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
        event["kind"] as? String == "final", let text = event["text"] as? String else { continue }
      phrases.append(text)
    }
    return phrases.isEmpty ? ("error", "Audio received, but no speech recognized. Try again.")
      : ("done", phrases.joined(separator: " "))
  }
}

final class Dictation: NSObject, NSApplicationDelegate {
  private let root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".hammerspoon")
  private var engine = AVAudioEngine()
  private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
  private var request: SFSpeechAudioBufferRecognitionRequest?
  private var task: SFSpeechRecognitionTask?
  private var timer: Timer?
  private var deadline: Timer?
  private var lastCommand = ""
  private var session = ""
  private var text = ""
  private var held: HeldAudio?
  private var recording = false
  private var pending = false
  private var finished = false

  private func write(_ state: String, _ message: String = "") {
    let body = ["state": state, "text": message, "session": session]
    if let data = try? JSONSerialization.data(withJSONObject: body) {
      try? data.write(to: root.appendingPathComponent("stt-result.json"), options: .atomic)
    }
  }
  private func command() -> [String: String]? {
    guard let data = try? Data(contentsOf: root.appendingPathComponent("stt-command.json")) else { return nil }
    return try? JSONDecoder().decode([String:String].self, from: data)
  }
  func applicationDidFinishLaunching(_ note: Notification) {
    lastCommand = command()?["id"] ?? ""
    write("idle")
    timer = Timer.scheduledTimer(withTimeInterval: 0.04, repeats: true) { [weak self] _ in self?.poll() }
  }
  private func poll() {
    guard let cmd = command(), let id = cmd["id"], id != lastCommand else { return }
    lastCommand = id
    if cmd["action"] == "start" {
      guard !recording && !pending else { return }
      session = cmd["session"] ?? id
      start()
    } else if cmd["session"] == session { stop() }
  }
  private func start() {
    if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
      write("error", "Allow microphone access, then hold right Option again.")
      AVCaptureDevice.requestAccess(for: .audio) { _ in }
      return
    }
    guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
      write("error", "Allow PushToTalk microphone access in System Settings.")
      return
    }
    text = ""
    engine = AVAudioEngine()
    let input = engine.inputNode
    let format = input.outputFormat(forBus: 0)
    guard format.sampleRate > 0, format.channelCount > 0 else {
      write("error", "No microphone input is available.")
      return
    }
    let audio = HeldAudio()
    held = audio
    let req = SFSpeechAudioBufferRecognitionRequest()
    req.shouldReportPartialResults = true
    req.requiresOnDeviceRecognition = true
    req.addsPunctuation = true
    let apple = SFSpeechRecognizer.authorizationStatus() == .authorized
      && recognizer?.isAvailable == true && recognizer?.supportsOnDeviceRecognition == true
    finished = !apple
    if apple {
      request = req
      task = recognizer?.recognitionTask(with: req) { [weak self] result, error in
        DispatchQueue.main.async {
          guard let self, self.request === req else { return }
          if let value = result?.bestTranscription.formattedString, !value.isEmpty {
            self.text = value
            if self.recording { self.write("recording", value) }
          }
          if result?.isFinal == true || error != nil {
            self.finished = true
            if !self.recording { self.finish() }
          }
        }
      }
    }
    input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
      audio.ingest(buffer)
      if apple { req.append(buffer) }
    }
    do {
      engine.prepare()
      try engine.start()
      recording = true
      write("recording")
    } catch {
      input.removeTap(onBus: 0)
      request = nil
      task?.cancel()
      task = nil
      held = nil
      write("error", "Unable to start the microphone. Check input settings.")
    }
  }
  private func stop() {
    guard recording else { return }
    recording = false
    pending = true
    engine.stop()
    engine.inputNode.removeTap(onBus: 0)
    write("transcribing", text)
    request?.endAudio()
    if finished { finish(); return }
    deadline = Timer.scheduledTimer(withTimeInterval: 3, repeats: false) { [weak self] _ in self?.finish() }
  }
  private func finish() {
    guard let audio = held, pending else { return }
    held = nil
    deadline?.invalidate()
    deadline = nil
    request = nil
    task?.cancel()
    task = nil
    let phrase = text.trimmingCharacters(in: .whitespacesAndNewlines)
    text = ""
    if !phrase.isEmpty {
      pending = false
      write("done", phrase)
      return
    }
    let token = session
    DispatchQueue.global(qos: .userInitiated).async {
      let result = audio.transcribe()
      DispatchQueue.main.async {
        guard self.pending, self.session == token else { return }
        self.pending = false
        self.write(result.0, result.1)
      }
    }
  }
}

signal(SIGPIPE, SIG_IGN)
if CommandLine.arguments.contains("--fixture") {
  let samples = FileHandle.standardInput.readDataToEndOfFile()
  let audio = HeldAudio()
  audio.append(samples, rate: 16000, peak: samples.contains { $0 != 0 } ? 1 : 0)
  let result = audio.transcribe()
  print(result.0, result.1)
  exit(0)
}
let app = NSApplication.shared
let delegate = Dictation()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
