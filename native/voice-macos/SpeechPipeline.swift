import AVFoundation
import Foundation

// Decode off the audio thread. A generation never crosses a turn or an approval boundary.
final class SpeechPipeline {
  struct Event: Decodable {
    let id: Int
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
      guard
        var line = try? JSONSerialization.data(withJSONObject: [
          "id": id, "rate": rate, "onset": [2, 3, 5].contains(self.onset) ? self.onset : 3,
          "pause": [500, 750, 1100].contains(self.pause) ? self.pause : 0,
          "pcm": bytes.base64EncodedString(),
        ])
      else { return }
      line.append(10)
      try? self.input.fileHandleForWriting.write(contentsOf: line)
    }
  }
  func stop() {
    stopped = true
    receive = nil
    failed = nil
    if process.isRunning { process.terminate() }
  }
  deinit { stop() }
}
