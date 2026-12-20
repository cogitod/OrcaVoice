import AVFoundation
import Speech

final class Voice: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
  @Published var listening = false
  @Published var partial = ""
  @Published var notice = ""
  private let engine = AVAudioEngine()
  private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
  private let speaker = AVSpeechSynthesizer()
  private var task: SFSpeechRecognitionTask?
  private var generation = 0
  private var silence: Timer?
  private var tapped = false
  var commit: ((String) -> Bool)?
  private var reply: ((String) -> Void)?
  private var promptUtterance: AVSpeechUtterance?
  private var timeout: Timer?
  var busy: Bool { listening || speaker.isSpeaking || reply != nil }
  func cancelReply() {
    guard reply != nil else { return }
    reply = nil
    promptUtterance = nil
    timeout?.invalidate()
    partial = ""
    end()
    speaker.stopSpeaking(at: .immediate)
  }
  func hush() {
    cancelReply()
    speaker.stopSpeaking(at: .immediate)
  }
  func prompt(_ text: String, completion: @escaping (String) -> Void) {
    hush()
    speaker.delegate = self
    reply = completion
    let u = AVSpeechUtterance(string: text)
    promptUtterance = u
    speaker.speak(u)
  }
  func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance)
  {
    DispatchQueue.main.async {
      guard utterance === self.promptUtterance, self.reply != nil else { return }
      self.promptUtterance = nil
      self.toggle()
      self.timeout = Timer.scheduledTimer(withTimeInterval: 16, repeats: false) { _ in
        if self.reply != nil { self.fail("Reply timed out. Choose Reply to try again.") }
      }
    }
  }
  func toggle() {
    if listening {
      end()
      return
    }
    speaker.stopSpeaking(at: .immediate)
    listening = true
    notice = ""
    let token = generation
    AVCaptureDevice.requestAccess(for: .audio) { ok in
      DispatchQueue.main.async {
        guard token == self.generation else { return }
        guard ok else {
          self.fail("Enable microphone access in System Settings.")
          return
        }
        SFSpeechRecognizer.requestAuthorization { status in
          DispatchQueue.main.async {
            guard token == self.generation else { return }
            if status == .authorized {
              self.begin()
            } else {
              self.fail("Enable Speech Recognition in System Settings.")
            }
          }
        }
      }
    }
  }
  func speak(_ text: String) {
    guard !listening, reply == nil else { return }
    speaker.stopSpeaking(at: .immediate)
    speaker.speak(AVSpeechUtterance(string: String(text.prefix(350))))
  }
  private func fail(_ reason: String) {
    if reply != nil { cancelReply() } else { end() }
    notice = reason
  }
  @discardableResult func end() -> Bool {
    if reply != nil {
      cancelReply()
      return true
    }
    generation += 1
    silence?.invalidate()
    if tapped {
      engine.stop()
      engine.inputNode.removeTap(onBus: 0)
      tapped = false
    }
    task?.cancel()
    task = nil
    listening = false
    let words = partial
    partial = ""
    return !words.isEmpty && (commit?(words) ?? false)
  }
  private func rotate() {
    if end() { return }
    listening = true
    let token = generation
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
      if token == self.generation { self.begin() }
    }
  }
  private func begin() {
    guard let recognizer, recognizer.supportsOnDeviceRecognition else {
      fail("On-device US English dictation unavailable. You can type here.")
      return
    }
    let request = SFSpeechAudioBufferRecognitionRequest()
    request.requiresOnDeviceRecognition = true
    request.shouldReportPartialResults = true
    let node = engine.inputNode
    let format = engine.inputNode.outputFormat(forBus: 0)
    guard format.sampleRate > 0, format.channelCount > 0 else {
      fail("No microphone available.")
      return
    }
    node.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
      if let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 {
        var energy: Float = 0
        for i in stride(from: 0, to: Int(buffer.frameLength), by: 4) {
          energy += samples[i] * samples[i]
        }
        let db = 10 * log10(max(1e-9, Double(energy) * 4 / Double(buffer.frameLength)))
        Meter.shared.push(min(1, max(0, (db + 58) / 42)))
      }
      request.append(buffer)
    }
    tapped = true
    do { try engine.start() } catch {
      fail(error.localizedDescription)
      return
    }
    let token = generation
    task = recognizer.recognitionTask(with: request) { result, error in
      DispatchQueue.main.async {
        guard token == self.generation else { return }
        if let result {
          self.partial = result.bestTranscription.formattedString
          self.silence?.invalidate()
          if self.reply != nil {
            if result.isFinal, let done = self.reply {
              let words = self.partial
              self.cancelReply()
              done(words)
            } else {
              self.silence = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: false) { _ in
                guard token == self.generation else { return }
                if self.tapped {
                  self.engine.stop()
                  self.engine.inputNode.removeTap(onBus: 0)
                  self.tapped = false
                }
                request.endAudio()
              }
            }
            return
          }
          if result.isFinal {
            self.rotate()
            return
          }
          self.silence = Timer.scheduledTimer(withTimeInterval: 1.8, repeats: false) { _ in
            if token == self.generation { self.rotate() }
          }
        }
        if let error { self.fail(error.localizedDescription) }
      }
    }
  }
}
