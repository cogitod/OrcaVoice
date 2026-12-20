import CoreAudio
import Foundation
import OSLog

enum SpokenControl {
  static func delegation(_ words: String) -> Bool {
    words.range(
      of:
        #"(?i)^(?:orca[ ,]+)?(?:please )?(?:(?:ask|tell) (?!me\b).+? to |(?:send (?:this )?to|delegate to|message|assign to|launch a new agent for) .+)"#,
      options: .regularExpression) != nil
  }
  static func listen(_ words: String) -> String? {
    let clean = words.replacingOccurrences(of: "’", with: "'")
    let pattern =
      #"(?i)(?:^|[.!?,;]\s*|\s+(?:and|so)\s+)(?:(?:hey orca|so|orca)[ ,]+)?(?:please\s+)?(?:just listen|take notes|don'?t respond yet|do not respond yet|let me finish|hold your response)(?: for now)?(?=$|[.!?,;]|\s+(?:and|while|until|please)\b)"#
    guard let match = clean.range(of: pattern, options: .regularExpression) else { return nil }
    let before = String(clean[..<match.lowerBound])
    if before.range(
      of:
        #"(?i)\b(if|suppose|hypothetically|example|say|said|says|phrase|quote|command|imagine)\b[^.!?]*$"#,
      options: .regularExpression) != nil
    {
      return nil
    }
    if before.filter({ "\"“”".contains($0) }).count % 2 == 1 { return nil }
    let trim = CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters)
    let after = String(clean[match.upperBound...].drop { $0.isWhitespace || ".,;!?".contains($0) })
    return [before.trimmingCharacters(in: trim), after].filter { !$0.isEmpty }.joined(
      separator: "\n")
  }
  static let feedback = [
    "that voice sounds robotic": "Voice quality", "you interrupted me": "Interruption",
    "you responded too early": "Early reply", "that took too long": "Latency",
    "you misunderstood me": "Understanding", "you forgot what i said earlier": "Memory",
    "that response was too long": "Length", "that's exactly what i wanted": "Positive",
  ]
}

struct VoiceFeedback: Identifiable, Codable {
  var id = UUID(), date = Date()
  let session: UUID
  let turn: Int
  let category, model, voice, configuration, comment: String
  let timings: [String: Int]
  var resolved = false
}

final class VoiceSession: ObservableObject {
  @Published var timeline = [String]()
  @Published var stt = "Not started"
  @Published var turns = 0
  @Published var cloud = 0
  @Published var context = 0
  @Published var dispatches = 0
  @Published var luna = LunaUsage()
  var usageReport: String {
    "Luna \(cloud) requests · " + luna.description
      + " · \(max(0, cloud - luna.requests)) pending"
  }
  @Published var routing = "Local processing"
  var lastModel: ConversationMode?
  func route(_ mode: ConversationMode?, _ reason: String) {
    if let mode { lastModel = mode }
    routing =
      (mode?.rawValue ?? "Deterministic") + (mode == .hosted ? " · cloud · " : " · local · ")
      + reason
    mark(routing)
  }
  @Published var feedback: [VoiceFeedback] = []
  @Published var metrics = [String: Int]()
  @Published var samples = [Int]()
  @Published var lastReply = ""
  private(set) var session = UUID()
  private var previousMetrics = [String: Int]()
  private var start = ProcessInfo.processInfo.systemUptime
  private var endOfSpeech: Double?
  private var file: URL?
  private var clock: Double { ProcessInfo.processInfo.systemUptime }
  func setup(_ folder: URL) {
    file = folder.appendingPathComponent("feedback.json")
    if let file, let data = try? Data(contentsOf: file) {
      do { feedback = try JSONDecoder().decode([VoiceFeedback].self, from: data) } catch {
        self.file = nil
        mark("feedback unreadable")
      }
    }
  }
  func begin() {
    session = UUID()
    timeline = []
    turns = 0
    cloud = 0
    luna = LunaUsage()
    context = 0
    dispatches = 0
    lastModel = nil
    routing = "Local processing"
    lastReply = ""
    samples = []
    previousMetrics = [:]
    metrics = [:]
    endOfSpeech = nil
    start = clock
    mark("started")
  }
  func onset(_ detection: Int?) {
    previousMetrics = metrics
    turns += 1
    metrics = [:]
    endOfSpeech = nil
    if let detection { metrics["VAD window"] = detection }
    mark("speech")
  }
  func final(_ quiet: Int, _ decode: Int) {
    endOfSpeech = clock - Double(quiet + decode) / 1000
    metrics["silence"] = quiet
    metrics["STT finalization"] = decode
    mark("transcript")
  }
  private let log = Logger(subsystem: "cv.cogito.orca.voice", category: "turn")
  func trace(_ stage: String, _ detail: String = "") {
    guard UserDefaults.standard.object(forKey: "voiceArchive") as? Bool != false else { return }
    let ms = Int((clock - start) * 1000)
    log.notice("session=\(self.session.uuidString, privacy: .public) ms=\(ms) turn=\(self.turns) event=\(stage, privacy: .public) \(detail, privacy: .public)")
  }
  func mark(_ stage: String) {
    trace(stage)
    let ms = Int((clock - start) * 1000)
    if let endOfSpeech {
      let delta = Int((clock - endOfSpeech) * 1000)
      metrics[stage] = delta
      if stage == "playback" {
        samples = Array((samples + [delta]).suffix(200))
      }
      if stage == "complete" || stage == "stopped" { self.endOfSpeech = nil }
    }
    timeline = Array((timeline + ["\(ms) ms · \(turns) · \(stage)"]).suffix(120))
  }
  var latency: String {
    let a = samples.sorted()
    guard !a.isEmpty else { return "No completed startup measurements" }
    let median = Double(a[(a.count - 1) / 2] + a[a.count / 2]) / 2
    return
      "Estimated speech end → playback · n=\(a.count) · median \(median) ms · p95 \(a[Int(ceil(Double(a.count)*0.95))-1]) ms"
  }
  func add(
    _ category: String, comment: String = "", mode: ConversationMode, actual: String,
    spoken: Bool = false
  ) {
    let p = SpeechSettings.current
    let defaults = UserDefaults.standard
    let config =
      "\(p.language) · \(p.identifier) · rate \(p.rate) · volume \(p.volume) · \(defaults.string(forKey:"voiceStyle") ?? "Balanced") · sensitivity \(defaults.integer(forKey:"voiceOnset"))"
    feedback.append(
      VoiceFeedback(
        session: session, turn: max(0, turns - (spoken ? 1 : 0)), category: category,
        model: mode.rawValue, voice: actual, configuration: config, comment: comment,
        timings: spoken ? previousMetrics : metrics))
    save()
  }
  func save() {
    guard let file else { return }
    do {
      try JSONEncoder().encode(feedback).write(to: file, options: .atomic)
      try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    } catch { mark("feedback save failed") }
  }
  var improvement: String {
    let groups = Dictionary(grouping: feedback.filter { !$0.resolved }, by: \.category)
    let details = groups.keys.sorted().map { category in
      let items = groups[category] ?? []
      let delays = items.compactMap { $0.timings["playback"] }.sorted()
      let tail =
        delays.isEmpty ? "" : " · p95 playback \(delays[Int(ceil(Double(delays.count)*0.95))-1]) ms"
      return "\(category) × \(items.count)" + tail
    }
    return
      "Review Orca Voice issues. Reproduce each with synthetic data, measure before and after, preserve approvals and local privacy.\n"
      + details.joined(separator: "\n")
  }
  var report: String {
    "Orca Voice · \(turns) turns · \(usageReport) · \(dispatches) dispatches\n"
      + latency + "\n" + timeline.joined(separator: "\n")
  }

  static func device(input: Bool) -> String {
    var address = AudioObjectPropertyAddress(
      mSelector: input
        ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice,
      mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var id: AudioDeviceID = 0
    var size = UInt32(MemoryLayout.size(ofValue: id))
    guard
      AudioObjectGetPropertyData(
        AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id) == noErr
    else { return "Unknown" }
    address.mSelector = kAudioObjectPropertyName
    var name: CFString = "" as CFString
    size = UInt32(MemoryLayout<CFString>.size)
    let status = withUnsafeMutablePointer(to: &name) {
      AudioObjectGetPropertyData(id, &address, 0, nil, &size, $0)
    }
    return status == noErr ? name as String : "Unknown"
  }
}

struct LunaUsage {
  private(set) var requests = 0
  private(set) var input = 0, cached = 0, uncached = 0, output = 0
  private(set) var missing = 0, missingCache = 0

  static func parse(_ data: Data) -> Self {
    var counts = Self()
    counts.requests = 1
    var completed = false
    for line in data.split(separator: 10) {
      guard let row = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
        row["type"] as? String == "turn.completed"
      else { continue }
      completed = true
      let usage = row["usage"] as? [String: Any]
      func count(_ key: String) -> Int? {
        guard let number = usage?[key] as? NSNumber,
          CFGetTypeID(number) != CFBooleanGetTypeID(),
          let value = Int(number.stringValue), (0...Int(Int32.max)).contains(value)
        else { return nil }
        return value
      }
      let input = count("input_tokens"), output = count("output_tokens")
      counts.input += input ?? 0
      counts.output += output ?? 0
      if input == nil || output == nil { counts.missing += 1 }
      if let input, let cached = count("cached_input_tokens"), cached <= input {
        counts.cached += cached
        counts.uncached += input - cached
      } else if input != nil {
        counts.missingCache += 1
      }
    }
    if !completed { counts.missing = 1 }
    return counts
  }

  mutating func add(_ other: Self) {
    requests += other.requests
    input += other.input
    cached += other.cached
    uncached += other.uncached
    output += other.output
    missing += other.missing
    missingCache += other.missingCache
  }

  var description: String {
    "\(input + output) reported tokens · \(input) input including \(cached) cached · \(uncached) known uncached · \(output) output · \(missing) missing or incomplete reports · \(missingCache) unknown cache splits"
  }
}
