import AVFoundation
import Foundation

// Decode off the audio thread. A generation never crosses a turn or an approval boundary.
final class SpeechPipeline {
  struct Event: Decodable {
    let id, segment: Int
    let reason: String?
    let confidence: Double?
    let kind, text: String
    let silence, decode, detection: Int?
  }
  private let onset = UserDefaults.standard.integer(forKey: "voiceOnset")
  private let pause = UserDefaults.standard.integer(forKey: "voicePause")
  private let process = Process()
  private let input = Pipe()
  private let output = Pipe()
  private let writer = DispatchQueue(label: "voice.pcm", qos: .userInitiated)
  private let slots = DispatchSemaphore(value: 128)
  var receive: ((Event) -> Void)?
  var failed: (() -> Void)?
  var firstBuffer: ((Int) -> Void)?
  private var lastInputID: Int?
  private var stopped = false
  init?(resources: URL? = Bundle.main.resourceURL) {
    guard let resources else { return nil }
    let worker = resources.appendingPathComponent("worker.mjs")
    let binary = resources.appendingPathComponent("node.path")
    guard FileManager.default.fileExists(atPath: worker.path),
      let path = try? String(contentsOf: binary, encoding: .utf8).trimmingCharacters(
        in: .whitespacesAndNewlines),
      FileManager.default.isExecutableFile(atPath: path)
    else { return nil }
    process.executableURL = URL(fileURLWithPath: path)
    process.environment = ["HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin"]
    if DesktopRuntime.enabled,
      let models = ProcessInfo.processInfo.environment["ORCA_SPEECH_MODELS_DIR"]
    {
      process.environment?["ORCA_SPEECH_MODELS_DIR"] = models
    }
    let modules = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent(
      "node_modules/transcribe-cpp/dist/index.js")
    process.arguments =
      DesktopRuntime.enabled && FileManager.default.fileExists(atPath: modules.path)
      ? [worker.path, modules.path] : [worker.path]
    process.standardInput = input
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    do { try process.run() } catch { return nil }
    let handle = output.fileHandleForReading
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      var buffer = Data()
      while true {
        let chunk = handle.availableData
        if chunk.isEmpty { break }
        buffer.append(chunk)
        while let index = buffer.firstIndex(of: 10) {
          if let event = try? JSONDecoder().decode(Event.self, from: buffer[..<index]) {
            DispatchQueue.main.async { [weak self] in self?.receive?(event) }
          }
          buffer.removeSubrange(...index)
        }
      }
      DispatchQueue.main.async { [weak self] in
        if let self, !self.stopped { self.failed?() }
      }
    }
  }
  func setVocabulary(_ terms: [String]) {
    writer.async { [weak self] in
      guard let self, var line = try? JSONSerialization.data(withJSONObject: ["terms": terms])
      else { return }
      line.append(10)
      try? self.input.fileHandleForWriting.write(contentsOf: line)
    }
  }

  func push(_ buffer: AVAudioPCMBuffer, id: Int) {
    guard let data = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return }
    guard slots.wait(timeout: .now()) == .success else {
      DispatchQueue.main.async { [weak self] in self?.failed?() }
      return
    }
    let bytes = Data(bytes: data, count: Int(buffer.frameLength) * 4)
    let rate = buffer.format.sampleRate
    writer.async { [weak self] in
      guard let self else { return }
      defer { self.slots.signal() }
      if self.lastInputID != id {
        self.lastInputID = id
        DispatchQueue.main.async { [weak self] in self?.firstBuffer?(id) }
      }
      guard
        var line = try? JSONSerialization.data(withJSONObject: [
          "id": id, "rate": rate, "onset": [2, 3, 5].contains(self.onset) ? self.onset : 3,
          "pause": [500, 750, 1100].contains(self.pause) ? self.pause : 0,
          "pcm": bytes.base64EncodedString(),
        ])
      else { return }
      line.append(10)
      do {
        try self.input.fileHandleForWriting.write(contentsOf: line)
      } catch {
        DispatchQueue.main.async { [weak self] in self?.failed?() }
      }
    }
  }
  func stop() {
    stopped = true
    receive = nil
    failed = nil
    firstBuffer = nil
    if process.isRunning { process.terminate() }
  }
  deinit { stop() }
}

struct SpeechTurn {
  private var latest = 0
  private(set) var active = false
  private var playback = ""
  private var expires = 0.0
  private var reference = ""

  mutating func playing(_ text: String) {
    playback = Self.tokens(text)
    expires = .infinity
  }

  mutating func stopped() {
    expires = ProcessInfo.processInfo.systemUptime + 0.65
  }

  mutating func begin(_ segment: Int) -> Bool {
    guard segment > latest else { return false }
    latest = segment
    active = true
    reference = ProcessInfo.processInfo.systemUptime < expires ? playback : ""
    return true
  }

  mutating func accepts(_ event: SpeechPipeline.Event) -> Bool {
    guard active, event.segment == latest else { return false }
    if event.kind == "final" || event.kind == "rejected" { active = false }
    return true
  }

  private static func tokens(_ text: String) -> String {
    text.lowercased().split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
  }

  func echo(_ text: String) -> Bool {
    let heard = Self.tokens(text)
    guard !reference.isEmpty, !heard.isEmpty else { return false }
    if (" " + reference + " ").contains(" " + heard + " ") { return true }
    let source = reference.split(separator: " ")
    let words = heard.split(separator: " ")
    guard words.count >= 5, source.count >= words.count else { return false }
    return (0...(source.count - words.count)).contains { start in
      zip(source.dropFirst(start), words).filter { $0 != $1 }.count <= 1
    }
  }

  static func incidental(_ words: String) -> Bool {
    ["", "thats", "im", "uh", "um", "hmm", "mmhmm", "okay", "ok"].contains(Conductor.key(words))
  }
}
