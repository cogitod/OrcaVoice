import Foundation
import Combine
import SQLite3

// Only fixed event names, numeric measurements and generated identifiers enter the recorder.
final class Flight: @unchecked Sendable {
  static let shared = Flight()
  private let queue = DispatchQueue(label: "voice.diagnostics", qos: .utility)
  private let slots = DispatchSemaphore(value: 512)
  private let lock = NSLock()
  private var lost = 0
  private var db: OpaquePointer?
  private let session = UUID().uuidString
  private let start = ProcessInfo.processInfo.systemUptime
  private let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "dev"
  private let env = ProcessInfo.processInfo.environment
  private var batch = [String]()
  private var untilCleanup = 0
  private var previous = [UUID:String]()
  private var links = [UUID:(UUID,UUID)]()
  private var active = Set<UUID>()
  private var conversation = UUID()
  private var turn = UUID()
  private var launched = false
  private var timer: Timer?
  private var lastCPU = clock()
  private var lastSample = ProcessInfo.processInfo.systemUptime
  var enabled: Bool { !["1","true"].contains(env["ORCA_DIAGNOSTICS_DISABLED"]?.lowercased() ?? "") && env["CI"] == nil }
  private var days: Int { min(30,max(1,Int(env["ORCA_TRACE_DAYS"] ?? "") ?? 7)) }

  private var observers = Set<AnyCancellable>()
  private var levelTimer: Timer?
  private var state = 0
  private var revision = 0
  private var lastSpeech: TimeInterval?

  private func transition(_ next: Int, _ event: StaticString) {
    let before = state
    state = next
    emit(event, ["before":before,"after":next])
  }

  func observe(_ voice: Voice) {
    guard enabled else { return }
    voice.$conversation.removeDuplicates().dropFirst().sink { [weak self] on in
      if on { self?.begin(true) }
      self?.emit(on ? "voice.conversation" : "voice.stop")
    }.store(in:&observers)
    voice.$listening.removeDuplicates().dropFirst().sink { [weak self,weak voice] on in
      guard let self else { return }
      self.levelTimer?.invalidate()
      if on {
        self.begin(voice?.conversation != true)
        self.revision = 0
        self.lastSpeech = nil
        self.transition(1,"voice.listen")
        _ = Meter.shared.take()
        self.levelTimer = Timer.scheduledTimer(withTimeInterval:0.5,repeats:true) { [weak self] _ in self?.levels() }
      } else {
        self.levels()
        self.transition(0,"voice.idle")
        if let last = self.lastSpeech {
          self.emit("stt.boundary",["revisions":self.revision,"silenceMs":Int((ProcessInfo.processInfo.systemUptime-last)*1000)])
        } else { self.emit("stt.empty") }
      }
    }.store(in:&observers)
    voice.$partial.removeDuplicates().sink { [weak self] words in
      guard let self, !words.isEmpty else { return }
      if self.state == 1 { self.transition(2,"voice.transcribe") }
      self.lastSpeech = ProcessInfo.processInfo.systemUptime
      self.revision += 1
      self.emit("stt.revision",["bytes":words.utf8.count,"revisions":self.revision])
    }.store(in:&observers)
    voice.$notice.dropFirst().sink { [weak self] text in
      if !text.isEmpty { self?.emit("voice.failure",error:true) }
    }.store(in:&observers)
  }

  private func levels() {
    let (low,high,n) = Meter.shared.take()
    if n > 0 { emit("audio.level",["floor":Int(low*100),"peak":Int(high*100),"samples":n]) }
  }

  func launch() {
    guard enabled, !launched else { return }
    launched = true
    emit("app.start", ["retentionDays":days, "cores":ProcessInfo.processInfo.activeProcessorCount])
    sample()
    timer = Timer.scheduledTimer(withTimeInterval: 30, repeats:true) { _ in self.sample() }
  }

  private func sample() {
    let info = ProcessInfo.processInfo
    let now = info.systemUptime
    let cpu = clock()
    let percent = 100 * Double(cpu-lastCPU) / Double(CLOCKS_PER_SEC) / max(0.001, now-lastSample)
    lastCPU = cpu
    lastSample = now
    var usage = rusage()
    getrusage(RUSAGE_SELF, &usage)
    emit("system.sample", ["cpuPercent":Int(percent),"peakRSS":Int(usage.ru_maxrss),
      "thermal":info.thermalState.rawValue,"lowPower":info.isLowPowerModeEnabled ? 1:0])
  }

  func begin(_ fresh: Bool) {
    queue.async {
      if fresh { self.conversation = UUID() }
      self.turn = UUID()
    }
  }

  func report(_ words: String) -> Bool {
    let command = words.lowercased().trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
    guard enabled, let index = ["something went wrong","you just interrupted me","save this session for debugging"].firstIndex(of:command) else { return false }
    emit("feedback.voice", ["reason":index], incident:true)
    return true
  }

  func emit(_ event: StaticString, _ values: [String:Int] = [:], job: UUID? = nil,
            error: Bool = false, incident: Bool = false, duration: Double = 0) {
    guard enabled else { return }
    guard slots.wait(timeout:.now()) == .success else { lock.withLock { lost += 1 }; return }
    let wall = Int64(Date().timeIntervalSince1970 * 1000)
    let elapsed = Int((ProcessInfo.processInfo.systemUptime-start)*1000)
    let name = event.description
    queue.async { [self] in
      defer { slots.signal() }
      if let job {
        if links[job] == nil { links[job] = (turn,conversation) }
        if name == "worker.start" { active.insert(job) }
        if name == "worker.end" { active.remove(job) }
      }
      let (trace,origin) = job.flatMap { links[$0] } ?? (turn,conversation)
      let id = UUID().uuidString.replacingOccurrences(of:"-",with:"").lowercased()
      let dropped = lock.withLock { let n = lost; lost = 0; return n }
      var row: [String:Any] = ["type":"effect-span","name":name,"sessionId":session,
        "conversationId":origin.uuidString,"traceId":trace.uuidString.replacingOccurrences(of:"-",with:"").lowercased(),
        "spanId":String(id.prefix(16)),"eventId":id,"elapsedMs":elapsed,"appVersion":build,"configVersion":1,
        "severity":error ? "error":"info","attributes":values,"activeWorkers":active.count,"dropped":dropped,
        "startTimeUnixNano":String((wall-Int64(duration))*1000000),"endTimeUnixNano":String(wall*1000000),
        "durationMs":duration,"exit":["_tag":error ? "Failure":"Success"],"events":[],"kind":"internal"]
      row["taskId"] = job?.uuidString
      row["previousEventId"] = previous[trace]
      if previous.count >= 512 { previous.removeAll() }
      previous[trace] = id
      if links.count > 512, let old = links.keys.first(where:{ !active.contains($0) && $0 != job }) { links.removeValue(forKey:old) }
      if error || incident { row["incidentId"] = id }
      guard let data = try? JSONSerialization.data(withJSONObject:row) else { return }
      batch.append("(\(wall),\(error || incident ? 1:0),'\(String(decoding:data,as:UTF8.self).replacingOccurrences(of:"'",with:"''"))')")
      if batch.count == 1 { queue.asyncAfter(deadline:.now()+0.2) { self.flush() } }
      if error || incident || batch.count >= 64 { flush() }
    }
  }

  private func sql(_ statement: String) -> Bool {
    sqlite3_exec(db,statement,nil,nil,nil) == SQLITE_OK
  }

  private func open() -> Bool {
    if db != nil { return true }
    #if DIAGNOSTIC_FIXTURE
    let base = URL(fileURLWithPath:env["FIXTURE_ROOT"]!).resolvingSymlinksInPath()
    #else
    let base = FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0]
    #endif
    let dir = base.appendingPathComponent("Orca Voice/Diagnostics")
    do {
      try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
      try FileManager.default.setAttributes([.posixPermissions:0o700],ofItemAtPath:dir.path)
    } catch { return false }
    guard sqlite3_open_v2(dir.appendingPathComponent("flight.sqlite").path,&db,SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOFOLLOW,nil) == SQLITE_OK,
      sql("""
      PRAGMA max_page_count=4096;
      PRAGMA secure_delete=ON;
      CREATE TABLE IF NOT EXISTS events(t INTEGER, incident INTEGER, body TEXT);
      CREATE TABLE IF NOT EXISTS snapshots(t INTEGER, body TEXT);
      CREATE INDEX IF NOT EXISTS timeline ON events(t);
      CREATE INDEX IF NOT EXISTS incidents ON events(incident,t);
      """) else { sqlite3_close(db); db = nil; return false }
    sqlite3_busy_timeout(db, 250)
    return true
  }

  private func flush() {
    guard !batch.isEmpty else { return }
    defer { batch.removeAll() }
    let cutoff = Int64(Date().addingTimeInterval(-86400*Double(days)).timeIntervalSince1970*1000)
    untilCleanup -= batch.count
    let cleanup = untilCleanup <= 0 ? """
      DELETE FROM events WHERE t < \(cutoff);
      DELETE FROM snapshots WHERE t < \(cutoff);
      DELETE FROM events WHERE rowid IN (SELECT rowid FROM events ORDER BY rowid DESC LIMIT -1 OFFSET 6000);
      """ : ""
    if untilCleanup <= 0 { untilCleanup = 128 }
    let preserve = batch.contains { $0.contains(",1,'") } ? """
      INSERT INTO snapshots SELECT t,body FROM events ORDER BY rowid DESC LIMIT 80;
      DELETE FROM snapshots WHERE rowid IN (SELECT rowid FROM snapshots ORDER BY rowid DESC LIMIT -1 OFFSET 640);
      """ : ""
    guard open(), sql("""
      BEGIN IMMEDIATE;
      \(cleanup)
      INSERT INTO events VALUES \(batch.joined(separator:","));
      \(preserve)
      COMMIT;
      """) else {
      if db != nil { _ = sql("ROLLBACK") }
      lock.withLock { lost += batch.count }
      return
    }
  }

  func summary(_ update: @escaping ([String]) -> Void) {
    queue.async { [self] in
      flush()
      var lines = [String]()
      var statement: OpaquePointer?
      defer { sqlite3_finalize(statement); DispatchQueue.main.async { [lines] in update(lines) } }
      guard enabled, open(), sqlite3_prepare_v2(db,"SELECT body FROM events ORDER BY rowid DESC LIMIT 120",-1,&statement,nil) == SQLITE_OK else {
        lines.append(enabled ? "Recorder unavailable" : "Recorder disabled")
        return
      }
      var errors = 0, tokens = 0, incidents = 0
      while sqlite3_step(statement) == SQLITE_ROW {
        guard let raw = sqlite3_column_text(statement,0),
          let row = try? JSONSerialization.jsonObject(with:Data(String(cString:raw).utf8)) as? [String:Any],
          let name = row["name"] as? String, let fields = row["attributes"] as? [String:Int] else { continue }
        if row["severity"] as? String == "error" { errors += 1 }
        if row["incidentId"] != nil { incidents += 1 }
        tokens += (fields["input_tokens"] ?? 0) + (fields["output_tokens"] ?? 0)
        let ms = Int(row["durationMs"] as? Double ?? 0)
        let detail = fields.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator:" · ")
        let stamp = (row["sessionId"] as? String ?? "").prefix(5)
        lines.append("\(stamp) +\(row["elapsedMs"] as? Int ?? 0)ms  \(name)  \(ms > 0 ? String(ms)+"ms" : "") \(detail) \(row["incidentId"] as? String ?? "")")
      }
      lines.insert("Latest \(lines.count) events · \(incidents) incidents · \(errors) errors · \(tokens) reported tokens", at:0)
    }
  }

  func erase() {
    queue.async { [self] in
      batch.removeAll()
      previous.removeAll()
      links.removeAll()
      if open() { _ = sql("DELETE FROM events; DELETE FROM snapshots;") }
    }
  }
  func drain() { queue.sync { flush() } }
}
