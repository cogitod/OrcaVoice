import SwiftUI

struct SpeechSubtitlePrompt: View {
  @ObservedObject var voice: Voice
  @ObservedObject var attention: Attention
  let job: Job?
  let agent: AgentFeed.Agent?
  let turn: UUID?
  let lastInput: String?
  @State private var answer = ""
  @FocusState private var typing: Bool

  private var detail: String {
    if let job { return Decision(job.answer)?.detail ?? job.answer }
    if let agent { return agent.lastAssistantMessage ?? "Review this request in Orca." }
    if voice.keyboardInput && voice.cue == "I'm listening." { return "What would you like to do?" }
    return voice.cue
  }

  private var editing: Bool {
    if let job, case .edit = Decision(job.answer) { return true }
    return false
  }

  private var yesNo: Bool {
    let question = job == nil ? voice.panelQuestion : detail
    guard let first = question?.lowercased().split(separator: " ").first else { return false }
    return ["is", "are", "can", "should", "would", "do", "does", "will", "did"].contains(first)
  }

  private func listen() {
    typing = false
    if let job {
      attention.ask(job)
    } else if let agent {
      attention.readAgent(agent, listen: true)
    } else if let turn {
      voice.resumeInput(turn)
    }
  }

  private func submit(_ text: String) {
    let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !words.isEmpty else { return }
    if let job {
      let reject = ["deny", "cancel"].contains(words.lowercased())
      attention.answer(job, reject ? nil : words)
    } else if let agent {
      attention.acknowledge(agent, words: words)
    } else if let turn {
      voice.respond(words, to: turn)
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      if let job {
        Text(
          URL(fileURLWithPath: job.folder).lastPathComponent
            + (editing ? " · One workspace edit" : " · Read-only reply")
        )
        .font(.caption.weight(.semibold)).foregroundStyle(Theme.Colors.textTertiary)
      } else if let agent {
        Text(agent.label).font(.caption.weight(.semibold))
      }
      if voice.conversation && voice.partial.isEmpty, let lastInput {
        Text("You · " + lastInput).font(.caption).lineLimit(2).truncationMode(.head)
          .foregroundStyle(Theme.Colors.textTertiary)
      }
      if !detail.isEmpty {
        ViewThatFits(in: .vertical) {
          Text(detail).fixedSize(horizontal: false, vertical: true)
          ScrollView { Text(detail).frame(maxWidth: .infinity, alignment: .leading) }
        }.frame(maxHeight: 180).textSelection(.enabled).font(.body)
      }
      if !voice.partial.isEmpty {
        Text(voice.partial).lineLimit(3).truncationMode(.head).foregroundStyle(
          Theme.Colors.textSecondary)
      }
      if attention.requesting && voice.wakeEnabled && !voice.muted && !voice.busy && !typing {
        Label(voice.wakeStatus, systemImage: voice.wakeReady ? "ear" : "mic.slash")
          .font(.caption).foregroundStyle(Theme.Colors.textTertiary)
      }
      if !voice.notice.isEmpty {
        Text(voice.notice).font(.caption).foregroundStyle(Theme.Colors.gold)
      }
      if agent != nil {
        Text("Review in Orca. Say or type “repeat” or “dismiss”.").font(.caption)
      }
      if editing, let ticket = attention.challenge, ticket.id == job?.id {
        Text("Say or type “" + ticket.phrase + "”").font(.callout.weight(.medium))
      }
      if job != nil || agent != nil || turn != nil {
        HStack {
          Button(action: listen) {
            Label(voice.listening ? "Listening" : "Speak", systemImage: "mic.fill")
          }.buttonStyle(.borderedProminent).disabled(voice.listening || voice.speaking)
          TextField(editing ? "Approval phrase" : "Type a reply", text: $answer)
            .textFieldStyle(.roundedBorder).focused($typing)
            .onSubmit { submit(answer) }
            .onAppear { if voice.keyboardInput && !voice.thinking { typing = true } }
            .onChange(of: typing) { _, value in
              guard value else { return }
              if let turn {
                voice.typeInstead(turn)
              } else {
                voice.hush()
                attention.answering = nil
                if editing, attention.challenge == nil, let job { attention.manualChallenge(job) }
              }
            }
          Button {
            submit(answer)
          } label: {
            Image(systemName: "arrow.up.circle.fill")
          }
          .help("Submit reply").accessibilityLabel("Submit reply")
          .disabled(answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }.disabled(voice.thinking || (voice.reviewed != nil && voice.speaking))
      }
      HStack {
        if let job {
          Button("Later") { attention.dismissRequest() }
          Spacer()
          Button(editing ? "Deny" : "Cancel task") { attention.answer(job, nil) }
          if editing {
            if let ticket = attention.challenge, ticket.id == job.id {
              Button("Approve edit") { submit(ticket.phrase) }
            } else {
              Button("Review edit") { attention.manualChallenge(job) }
            }
          }
        } else if agent != nil {
          Button("Repeat") { submit("repeat") }
          Spacer()
          Button("Dismiss") { submit("dismiss") }
        } else if let confirmation = voice.panelConfirmation, turn != nil {
          Button(voice.decisionTicket == nil ? "No" : "Reject") {
            submit(voice.decisionTicket == nil ? "no" : "orca reject")
          }
          Spacer()
          Button(voice.decisionTicket == nil ? "Confirm" : "Approve edit") { submit(confirmation) }
            .disabled(voice.speaking)
        } else if voice.panelQuestion != nil, turn != nil {
          Button("Reject") { submit("orca reject") }
          Spacer()
        } else if turn != nil && voice.collecting {
          Button("Review") { submit("orca review") }
        }
        if yesNo {
          Button("No") { submit("No") }
          Button("Yes") { submit("Yes") }
        }
      }
    }.padding(.horizontal, 16).padding(.bottom, 14)
      .frame(maxWidth: .infinity, alignment: .leading)
  }
}
