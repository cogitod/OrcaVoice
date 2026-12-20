import AVFoundation
import Foundation

struct NativeVoice: Identifiable, Hashable {
  let id, name, language, quality: String
  static func eligible(_ voice: AVSpeechSynthesisVoice) -> Bool {
    voice.language == "en-US" && voice.identifier.hasPrefix("com.apple.voice.")
      && (voice.quality == .premium || voice.quality == .enhanced)
  }

  static var available: [AVSpeechSynthesisVoice] {
    AVSpeechSynthesisVoice.speechVoices().filter(eligible).sorted {
      if $0.quality != $1.quality { return $0.quality.rawValue > $1.quality.rawValue }
      return ($0.name, $0.identifier) < ($1.name, $1.identifier)
    }
  }

  static func discover() -> [NativeVoice] {
    available.map { v in
      NativeVoice(
        id: v.identifier, name: v.name, language: v.language,
        quality: v.quality == .premium ? "Premium" : "Enhanced")
    }
  }
}

final class NativeSpeech: NSObject, ObservableObject, AVAudioPlayerDelegate,
  AVSpeechSynthesizerDelegate
{
  @Published private(set) var status = "Idle"
  @Published private(set) var actual = ""
  @Published private(set) var results = [String: String]()
  @Published private(set) var active = false
  var event: ((String) -> Void)?
  private var synth = AVSpeechSynthesizer()
  private var player: AVAudioPlayer?
  private var line: AVSpeechUtterance?
  private var completion: ((Bool) -> Void)?
  private var ticket = UUID()
  private var start = 0.0
  private var startup = 0
  private var checking = false
  private var verifiedStop = false
  private var requested = ""
  private var fallback = ""
  private var settings = SpeechSettings()
  private var elapsed: Int { Int((ProcessInfo.processInfo.systemUptime - start) * 1000) }
  var outputVolume: Float = 1

  func pauseForSpeech() -> Bool {
    active && !checking && synth.pauseSpeaking(at: .immediate)
  }

  func resumeAfterNoise() -> Bool {
    active && !checking && synth.continueSpeaking()
  }

  func stop() {
    ticket = UUID()
    player?.stop()
    player = nil
    line = nil
    synth.stopSpeaking(at: .immediate)
    completion = nil
    if active {
      status = "Stopped"
      event?("stopped")
    }
    active = false
  }

  func speak(
    _ utterance: AVSpeechUtterance, settings: SpeechSettings = .current,
    check: Bool = false, completion: @escaping (Bool) -> Void
  ) {
    stop()
    let token = ticket
    self.settings = settings
    self.completion = completion
    line = utterance
    requested = settings.identifier
    checking = check
    verifiedStop = false
    active = true
    fallback = ""
    start = ProcessInfo.processInfo.systemUptime
    startup = 0
    actual = ""
    status = "Starting " + requested
    event?("synthesis")
    DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in
      guard let self, self.ticket == token, self.startup == 0 else { return }
      if !self.checking && self.fallback.isEmpty && !self.requested.isEmpty {
        self.stopAndRetry()
      } else {
        self.finish(false)
      }
    }
    if !requested.isEmpty && utterance.voice?.identifier != requested {
      recover()
    } else {
      startAV()
    }
  }

  private func stopAndRetry() {
    ticket = UUID()
    synth.stopSpeaking(at: .immediate)
    let token = ticket
    recover()
    DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in
      if self?.ticket == token && self?.startup == 0 { self?.finish(false) }
    }
  }
  private func recover() {
    guard !checking, fallback.isEmpty, let line else {
      finish(false)
      return
    }
    player?.stop()
    player = nil
    fallback = "Fallback from \(requested) · "
    event?("fallback")
    var automatic = settings
    automatic.identifier = ""
    self.line = automatic.utterance(line.speechString)
    startAV()
  }

  private func startAV() {
    guard let line, let voice = line.voice, NativeVoice.eligible(voice) else {
      finish(false)
      return
    }
    actual = "AVSpeech · " + voice.identifier
    synth.delegate = self
    if !checking {
      line.volume *= outputVolume
      synth.speak(line)
      return
    }
    let token = ticket
    let audio = RenderedAudio()
    synth.write(line) { [weak self] buffer in
      guard let pcm = buffer as? AVAudioPCMBuffer else { return }
      if pcm.frameLength > 0 {
        audio.append(pcm)
        return
      }
      let data = audio.read()
      DispatchQueue.main.async {
        guard let self, self.ticket == token else { return }
        self.play(data)
      }
    }
  }

  private func play(_ data: Data?) {
    guard let data, let sound = try? AVAudioPlayer(data: data), sound.duration > 0 else {
      recover()
      return
    }
    player = sound
    sound.volume = min(1, max(0, settings.volume * outputVolume))
    sound.delegate = self
    guard sound.play() else {
      recover()
      return
    }
    started()
    if checking {
      let token = ticket
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
        guard let self, token == self.ticket else { return }
        guard sound.isPlaying, sound.currentTime > 0 else {
          self.finish(false)
          return
        }
        sound.stop()
        guard !sound.isPlaying else {
          self.finish(false)
          return
        }
        self.verifiedStop = true
        sound.currentTime = 0
        if !sound.play() { self.finish(false) }
      }
    }
  }

  private func started() {
    startup = max(1, elapsed)
    status = fallback + actual + " · started \(startup) ms"
    event?("playback")
    let token = ticket
    DispatchQueue.main.asyncAfter(deadline: .now() + (player?.duration ?? 300) + 5) { [weak self] in
      if self?.ticket == token { self?.finish(false) }
    }
  }
  private func finish(_ ok: Bool) {
    let done = completion
    let message =
      ok ? "Complete · startup \(startup) ms · total \(elapsed) ms" : "Failed · \(requested)"
    if checking {
      results[requested] = ok ? "Audio, stop and replay passed · \(startup) ms" : "Failed"
    }
    active = false
    stop()
    status = fallback + actual + " · " + message
    event?(ok ? "complete" : "speech failed")
    done?(ok)
  }
  func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
    if player === self.player { finish(flag && (!checking || verifiedStop)) }
  }
  func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
    if player === self.player { finish(false) }
  }
  func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance)
  {
    DispatchQueue.main.async { if !self.checking, utterance === self.line { self.started() } }
  }
  func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance)
  {
    DispatchQueue.main.async {
      if !self.checking, utterance === self.line { self.finish(self.startup > 0) }
    }
  }
}

private final class RenderedAudio {
  let url = FileManager.default.temporaryDirectory.appendingPathComponent(
    UUID().uuidString + ".caf")
  private var file: AVAudioFile?
  private var failed = false
  func append(_ buffer: AVAudioPCMBuffer) {
    do {
      if file == nil {
        file = try AVAudioFile(
          forWriting: url, settings: buffer.format.settings,
          commonFormat: buffer.format.commonFormat, interleaved: buffer.format.isInterleaved)
      }
      try file?.write(from: buffer)
    } catch { failed = true }
  }
  func read() -> Data? {
    file = nil
    guard !failed, let source = try? AVAudioFile(forReading: url),
      let buffer = AVAudioPCMBuffer(pcmFormat: source.processingFormat, frameCapacity: 4096)
    else { return nil }
    while source.framePosition < source.length {
      do { try source.read(into: buffer) } catch { return nil }
      guard buffer.frameLength > 0, let samples = buffer.floatChannelData?[0] else { return nil }
      if UnsafeBufferPointer(start: samples, count: Int(buffer.frameLength)).contains(where: {
        abs($0) > 0.0001
      }) {
        return try? Data(contentsOf: url)
      }
    }
    return nil
  }
  deinit { try? FileManager.default.removeItem(at: url) }
}
