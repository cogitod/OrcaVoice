import SwiftUI

struct ActivityLine: Identifiable {
  let id, name, value, icon: String
  var related = false
  var warning = false
  var busy = false
}

struct SpeechSubtitleActivity: View {
  @ObservedObject var attention: Attention
  @ObservedObject var activity: VoiceActivity
  @ObservedObject var voice: Voice
  let project: String
  @Binding var expanded: Bool

  private var subject: String { voice.subject ?? project }
  private func related(_ name: String) -> Bool {
    let key = Conductor.key(name)
    guard key.count > 1 else { return false }
    return key == Conductor.key(subject) || key == Conductor.key(project)
      || voice.recentNames.contains(key)
  }
  private var bots: [ActivityLine] {
    let directory = attention.directory
    return directory.bots.map { bot in
      let homes = directory.sessions.filter { $0.hostId == "local" && $0.orcaSessionId == bot.home }
      let state = bot.paused ? "paused" : (homes.count == 1 ? homes[0].state : "unverified")
      return ActivityLine(
        id: "bot-" + bot.id, name: bot.name, value: state.capitalized, icon: "cpu",
        related: related(bot.name), warning: ["waiting", "blocked"].contains(state),
        busy: state == "working")
    }.sorted(by: rank)
  }
  private var sessions: [ActivityLine] {
    let directory = attention.directory
    let relatedHomes = Set(directory.bots.filter { related($0.name) }.map(\.home))
    return directory.sessions.compactMap { item -> ActivityLine? in
      let matches =
        relatedHomes.contains(item.orcaSessionId ?? "") || related(item.workspace)
        || related(item.repo ?? "") || related(item.title ?? "")
      let waiting = ["waiting", "blocked"].contains(item.state)
      guard matches || waiting || item.state == "working" else { return nil }
      let label =
        item.title == (item.repo ?? item.workspace) ? (item.title ?? item.workspace) : item.label
      return ActivityLine(
        id: "session-" + item.id, name: label, value: item.state.capitalized,
        icon: "bubble.left", related: matches, warning: waiting, busy: item.state == "working")
    }.sorted(by: rank)
  }
  private func rank(_ a: ActivityLine, _ b: ActivityLine) -> Bool {
    if a.related != b.related { return a.related }
    if a.warning != b.warning { return a.warning }
    if a.busy != b.busy { return a.busy }
    return a.name.localizedStandardCompare(b.name) == .orderedAscending
  }
  private func age(_ date: Date?, _ now: Date) -> String {
    guard let date else { return "Pending" }
    let seconds = max(0, Int(now.timeIntervalSince(date)))
    if seconds < 60 { return "\(seconds)s" }
    if seconds < 3600 { return "\(seconds / 60)m" }
    return "\(seconds / 3600)h"
  }
  private func source(_ name: String, date: Date?, unavailable: Bool, now: Date) -> some View {
    let stale = date.map { now.timeIntervalSince($0) > 30 } == true
    let time = age(date, now)
    let state =
      unavailable ? (date == nil ? "Offline" : "Stale \(time)") : stale ? "Stale \(time)" : time
    return HStack(spacing: 5) {
      Circle().fill(unavailable || stale ? Theme.Colors.gold : Theme.Colors.textTertiary)
        .frame(width: 5, height: 5)
      Text(name)
      Text(state).foregroundStyle(Theme.Colors.textTertiary).monospacedDigit()
    }.foregroundStyle(Theme.Colors.textSecondary).font(.caption).lineLimit(1).help(
      "Time since the last successful read from \(name)")
  }

  private func row(_ item: ActivityLine) -> some View {
    HStack(spacing: 8) {
      Image(systemName: item.icon).frame(width: 16).foregroundStyle(.secondary)
      Text(item.name).lineLimit(1).truncationMode(.middle)
        .fontWeight(item.related ? .semibold : .regular).help(item.name)
      Spacer(minLength: 4)
      if item.related {
        Image(systemName: "link").font(.caption2).accessibilityLabel("Related to chat")
      }
      Text(item.value).font(.caption).lineLimit(1)
        .foregroundStyle(item.warning ? Theme.Colors.gold : Theme.Colors.textTertiary)
        .fixedSize()
    }.font(.callout).frame(minHeight: 23)
  }

  private func heading(_ title: String) -> some View {
    Text(title).font(.caption.weight(.semibold)).foregroundStyle(Theme.Colors.textTertiary).padding(
      .top, 6)
  }

  private var summary: some View {
    let lines = bots
    let active = attention.directory.sessions.filter { $0.state == "working" }.count
    let needs = attention.directory.sessions.filter { ["waiting", "blocked"].contains($0.state) }
      .count
    return HStack(spacing: 6) {
      Image(systemName: "point.3.connected.trianglepath.dotted").foregroundStyle(.secondary)
      if let first = lines.first, first.related {
        Text(first.name).fontWeight(.medium).lineLimit(1)
        if lines.count > 1 { Text("+\(lines.count - 1)").foregroundStyle(.secondary) }
      } else {
        Text(lines.isEmpty ? "Bot activity" : "\(lines.count) bots").lineLimit(1)
      }
      Spacer(minLength: 2)
      if attention.unavailable {
        Text("Incomplete").foregroundStyle(Theme.Colors.gold)
      } else if activity.orcaFetched != nil {
        Text("\(active) working").monospacedDigit()
        if needs > 0 { Text("· \(needs) waiting").foregroundStyle(Theme.Colors.gold) }
      } else {
        Text("Connecting…").foregroundStyle(.secondary)
      }
      Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.caption2)
    }.font(.callout).lineLimit(1).contentShape(Rectangle())
  }

  private var roster: some View {
    let snapshot = activity.snapshot
    let lines = bots
    let chats = sessions
    return ScrollView {
      VStack(alignment: .leading, spacing: 3) {
        if attention.unavailable {
          Text("Orca returned an incomplete list.").foregroundStyle(Theme.Colors.gold)
        }
        heading("Bots · \(lines.count)")
        ForEach(lines) { row($0) }
        if lines.isEmpty { Text("No bot homes reported.").foregroundStyle(.secondary) }
        heading("Related and active sessions · \(chats.count)")
        ForEach(chats) { row($0) }
        if chats.isEmpty { Text("No matching activity.").foregroundStyle(.secondary) }
        if let snapshot {
          if !snapshot.scope.isEmpty {
            heading("BreatheMCP · \(snapshot.scope)")
            if snapshot.tasks.isEmpty { Text("No recent tasks.").foregroundStyle(.secondary) }
            ForEach(snapshot.tasks.indices, id: \.self) { i in
              let task = snapshot.tasks[i]
              row(
                ActivityLine(
                  id: String(i), name: task.title, value: task.state.capitalized,
                  icon: "checklist", warning: task.state == "blocked"))
              if let owner = task.owner {
                Text(owner).font(.caption).foregroundStyle(.secondary).padding(.leading, 24)
              }
            }
          }
          heading("Recent project activity")
          ForEach(snapshot.projects, id: \.scope) { item in
            row(
              ActivityLine(
                id: item.scope, name: item.scope,
                value: "\(item.active) active · \(item.blocked) blocked", icon: "folder",
                related: related(item.scope), warning: item.blocked > 0))
            if let changed = item.lastChange {
              Text("Updated \(changed, style: .relative) ago").font(.caption).foregroundStyle(
                .secondary
              )
              .padding(.leading, 24).help("Last recorded activity")
            }
          }
        }
      }.font(.callout).padding(.bottom, 8).padding(.trailing, 4)
    }.frame(height: 258)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Divider()
      if let dictation = activity.dictation {
        Label(dictation, systemImage: "keyboard").font(.caption).foregroundStyle(.secondary)
      }
      Button {
        expanded.toggle()
      } label: {
        summary
      }
      .buttonStyle(.plain).help(expanded ? "Hide activity" : "Show bots, sessions and work")
      if expanded { roster }
      HStack(spacing: 12) {
        TimelineView(.periodic(from: .now, by: 1)) { tick in
          HStack(spacing: 14) {
            source(
              "Orca", date: activity.orcaFetched, unavailable: attention.unavailable, now: tick.date
            )
            source(
              "BreatheMCP", date: activity.snapshot?.fetched, unavailable: activity.failed,
              now: tick.date)
          }
        }
        Spacer(minLength: 0)
        Button {
          attention.update(force: true)
        } label: {
          if activity.fetching {
            ProgressView().controlSize(.small).frame(width: 22, height: 18)
          } else {
            Image(systemName: "arrow.clockwise").frame(width: 22, height: 18)
          }
        }.buttonStyle(.plain).disabled(activity.fetching)
          .help("Refresh Orca and BreatheMCP").accessibilityLabel("Refresh activity")
      }.foregroundStyle(.secondary)
    }.padding(.horizontal, 16).padding(.bottom, 12)
  }
}
