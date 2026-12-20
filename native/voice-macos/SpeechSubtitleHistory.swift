import SwiftUI

struct SavedTurn: Decodable, Identifiable {
  var id = UUID()
  let time: Date
  let folder, session, conversation: String?
  let role, text: String
  enum CodingKeys: CodingKey { case time, folder, session, conversation, role, text }

  func matchesThread(_ thread: String?, query: String, label: String) -> Bool {
    (thread == nil || thread == conversation)
      && (query.isEmpty
        || [text, role, folder ?? "", session ?? "", label].contains {
          $0.localizedCaseInsensitiveContains(query)
        })
  }

  static func read(_ file: URL) async throws -> ([SavedTurn], Int) {
    guard FileManager.default.fileExists(atPath: file.path) else { return ([], 0) }
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    var turns = [SavedTurn]()
    var skipped = 0
    for line in try Data(contentsOf: file).split(separator: 10) {
      try Task.checkCancellation()
      if let turn = try? decoder.decode(SavedTurn.self, from: line) {
        if !turn.text.isEmpty { turns.append(turn) }
      } else {
        skipped += 1
      }
    }
    return (turns, skipped)
  }
}

struct SpeechSubtitleHistory: View {
  @ObservedObject var desk: Desk
  @ObservedObject var voice: Voice
  @ObservedObject var attention: Attention
  private enum Section: String, CaseIterable {
    case chat = "Conversation"
    case saved = "Saved"
    case jobs = "Tasks"
    case events = "Events"
  }
  @State private var section = Section.chat
  @State private var query = ""
  @State private var saved = [SavedTurn]()
  @State private var message = ""
  @State private var thread: String?

  private func matches(_ fields: String...) -> Bool {
    query.isEmpty || fields.contains { $0.localizedCaseInsensitiveContains(query) }
  }

  private func name(_ role: String) -> String {
    switch role {
    case "user": return "You"
    case "authorized": return "Approved"
    case "detail": return "Details"
    case "assistant", "voice": return "Orca"
    default: return role.capitalized
    }
  }

  private func destination(_ id: String) -> String {
    attention.directory.sessions.first { $0.orcaSessionId == id }?.label ?? id
  }

  private func row(_ role: String, _ text: String, _ date: Date, _ target: String) -> some View {
    VStack(alignment: .leading, spacing: 5) {
      HStack {
        Text(name(role)).fontWeight(.semibold)
        Text(target).lineLimit(1).truncationMode(.middle).help(target)
        Spacer(minLength: 4)
        Text(date, format: .dateTime.month().day().hour().minute()).monospacedDigit().fixedSize()
      }.font(.caption).foregroundStyle(.secondary)
      Text(text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
      Divider()
    }.padding(.trailing, 6)
  }

  @ViewBuilder private var chat: some View {
    let items = desk.interactions.reversed().filter {
      matches(name($0.role), $0.text, destination($0.target))
    }
    if query.isEmpty {
      if !desk.warning.isEmpty { Text(desk.warning).foregroundStyle(Theme.Colors.gold) }
      if !voice.notice.isEmpty { Text(voice.notice) }
      if !voice.partial.isEmpty { Text(voice.partial).italic().lineLimit(4) }
      if voice.reviewed != nil && !voice.cue.contains(voice.compiled) {
        Text(voice.compiled).textSelection(.enabled)
      }
      if !attention.delivery.isEmpty { Text(attention.delivery).textSelection(.enabled) }
    }
    if items.isEmpty && (voice.partial.isEmpty || !query.isEmpty) {
      empty("Your next conversation will appear here.")
    }
    ForEach(items) { item in
      row(item.role, item.text, item.date, destination(item.target))
    }
  }

  @ViewBuilder private var archive: some View {
    let items = saved.reversed().filter {
      if query.isEmpty { return thread == nil || thread == $0.conversation }
      return $0.matchesThread(
        thread, query: query, label: name($0.role) + " " + destination($0.session ?? ""))
    }
    if !message.isEmpty { Text(message).foregroundStyle(.secondary) }
    if items.isEmpty && message.isEmpty { empty("No saved conversations.") }
    ForEach(items) { item in
      VStack(alignment: .leading) {
        if thread == nil, let id = item.conversation {
          Button("View conversation") {
            thread = id
            query = ""
          }.buttonStyle(.link).font(.caption)
        }
        let target = destination(item.session ?? "")
        row(item.role, item.text, item.time, target.isEmpty ? item.folder ?? "" : target)
      }
    }
  }

  @ViewBuilder private var jobs: some View {
    let items = desk.book.jobs.filter {
      matches($0.request, $0.answer, $0.folder, $0.phase.rawValue)
        || (!query.isEmpty && $0.log.contains { $0.localizedCaseInsensitiveContains(query) })
    }
    if items.isEmpty { empty("No local tasks yet.") }
    ForEach(items) { job in
      VStack(alignment: .leading, spacing: 6) {
        row(job.phase.rawValue, job.request, job.date, job.folder)
        if !job.answer.isEmpty { Text(job.answer).textSelection(.enabled) }
        if !job.log.isEmpty {
          DisclosureGroup("Activity") {
            Text(job.log.joined(separator: "\n")).font(.caption.monospaced()).textSelection(
              .enabled)
          }
        }
      }
    }
  }

  private func empty(_ title: String) -> some View {
    Text(query.isEmpty ? title : "No matches").foregroundStyle(.secondary).padding(.vertical, 12)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      Picker("History", selection: $section) {
        ForEach(Section.allCases, id: \.self) { Text($0.rawValue).tag($0) }
      }.pickerStyle(.segmented).labelsHidden()
      HStack {
        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
        TextField("Search " + section.rawValue.lowercased(), text: $query).textFieldStyle(.plain)
        if !query.isEmpty {
          Button {
            query = ""
          } label: {
            Image(systemName: "xmark.circle.fill")
          }
          .buttonStyle(.plain).accessibilityLabel("Clear search")
        }
        if section == .saved && thread != nil {
          Button("All saved") { thread = nil }.buttonStyle(.link)
        } else {
          Text("Newest first").font(.caption).foregroundStyle(.secondary)
        }
      }
      Divider()
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 10) {
          switch section {
          case .chat: chat
          case .saved: archive
          case .jobs: jobs
          case .events: InteractionEvents(session: voice.session, query: query)
          }
        }
      }.frame(height: 310).id(section).id(thread)
    }.font(.callout).padding(16)
      .onChange(of: section) { _, _ in
        query = ""
        thread = nil
      }
      .task(id: section == .saved ? desk.archiveRevision : -1) {
        guard section == .saved else {
          saved = []
          return
        }
        if saved.isEmpty { message = "Loading saved conversations…" }
        do {
          let (rows, skipped) = try await SavedTurn.read(desk.archive)
          try Task.checkCancellation()
          saved = rows
          message = skipped == 0 ? "" : "Skipped \(skipped) unreadable entries."
          if !rows.contains(where: { $0.conversation == thread }) { thread = nil }
        } catch {
          if !Task.isCancelled {
            saved = []
            message = "Unable to read saved conversations."
          }
        }
      }
  }
}

private struct InteractionEvents: View {
  @ObservedObject var session: VoiceSession
  let query: String

  var body: some View {
    let events = session.timeline.reversed().filter {
      query.isEmpty || $0.localizedCaseInsensitiveContains(query)
    }
    Text(session.routing).fontWeight(.medium)
    Text("Elapsed time · Turn · Event").font(.caption).foregroundStyle(.secondary)
    if events.isEmpty {
      Text(query.isEmpty ? "No voice events yet." : "No matches").foregroundStyle(.secondary)
    }
    ForEach(Array(events.enumerated()), id: \.offset) { _, event in
      Text(event).font(.caption.monospaced()).textSelection(.enabled)
    }
  }
}
