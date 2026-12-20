# OrcaVoice

Tap **Talk to Orca** once. Speak naturally. Orca listens, answers aloud, and checks with you before it sends work or opens a workspace. Tap again or say **stop** while listening to end the conversation.

![Orca Voice at rest, listening and confirming a request](preview.png)

## Install from source

Use macOS 14 or later with the Xcode command line tools, on-device US English dictation and the Orca desktop app with its CLI. Voice delegation requires a local BreatheMCP server on port 34567. Local project tasks also need a signed-in Codex CLI in `/opt/homebrew/bin` or `/usr/local/bin`.

```sh
git clone --branch voice https://github.com/cogitod/OrcaVoice.git
cd OrcaVoice/native/voice-macos
./install.sh
open "$HOME/Applications/Orca Voice.app"
```

The installer builds locally and signs the app ad hoc. To upgrade, quit the app and move the previous bundle aside. The local journal stays in Application Support.

## One conversation

Grant microphone and speech recognition access on first use. Tap the floating control once in a private room. While Orca speaks, recognition listens only for interruption. Say **Orca stop** or tap the control. Normal recognition starts fresh after playback and renews during idle pauses. Stopping prevents pending sends from starting at their next check. It cannot recall a message or stop a running worker. Hide the panel to end the session. Anyone within earshot can hear replies and respond.

| Say                                                                           | What happens                                                                             |
| ----------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------- |
| “What’s running?” or “What needs my attention?”                               | Hear current sessions and blockers.                                                      |
| “List bots”, “List groups”, “List projects”, “List workspaces” or “List runs” | Hear a bounded inventory from Orca.                                                      |
| “Ask the Store bot to check guest checkout”                                   | Hear the recipient and proposed task. Answer yes or no.                                  |
| “Tell the Product group to review the release”                                | Hear the proposed recipients. A yes authorizes separate sends to those local home chats. |
| “What’s the latest from the Checkout session?”                                | Hear the most recent answer from a matching chat.                                        |
| “Open the Checkout workspace” or “Start a new Codex agent in Checkout”        | Confirm the exact local workspace and action before the CLI runs.                        |
| “Scratch that” or “Start over”                                                | Remove the last thought or clear the working draft. The archive remains.                 |

The conductor speaks with one voice and checks Orca for updates every five seconds while active. The model can propose a request. It cannot choose arbitrary shell commands or authorize a delivery. A changed draft or new turn invalidates confirmation. Each recipient is rechecked against the live list. An uncertain receipt stops delivery without retrying. Say **retry delivery** after a partial send to hear only the remaining chats and confirm again. A missing receipt requires checking Orca. **New topic** clears the retry record and starts a fresh conversation. It does not cancel work.

Orca reserves native room posting for its owner interfaces. Voice uses the group roster to address member chats individually. It reads the active profile’s local bot identity and group metadata through read-only SQLite queries. Paused bots, missing home chats, ambiguous names, remote members and incomplete lists can prevent delivery. Direct messages use Orca’s local chat CLI and its existing permissions. Terminals and external permission dialogs remain in Orca.

## Breathe sessions and tasks

Say **recap** to hear the current summary, **list tasks** to hear the five most recently updated voice tasks, or **new topic** for a new session. BreatheMCP holds the session ID, rolling summary, last recipients, delivery stage and task records. Hosted and local conversation use separate scopes, `OrcaVoice-talk-hosted` and `OrcaVoice-talk-local`. On resume, the app reads the latest handoff and open tasks. Long summaries use exact handoff pages. A local draft keeps unsynced speech. A restart never restores permission to act. If Breathe is unavailable, discussion and Orca status remain available. Stop and restart Talk to reconnect before dispatch.

An approved chat or Codex launch registers a planned Breathe task before sending. Each group member gets a separate task. The worker receives the ID and instructions to claim it and report verified results. A planned task can remain after a stopped or failed send. The app checks the ten most recently updated tasks every 30 seconds during conversation. **Accepted** means Orca acknowledged a message. **Done** means the worker updated Breathe. The app reads chat updates separately. It never infers completion from silence.

For example, say “Hold production, tell OneTake to preserve design, have PartWise run tests, report back.” When the model identifies both projects, Orca reads back a single coordination request to AetherCloud, including each assignment and the hold. AetherCloud owns downstream routing and separate project context. Orca Voice cannot verify downstream work from the front desk receipt. Production approval stays with a human.

## Conversation and privacy

The control shows the current model. By default ChatGPT Luna runs at low reasoning effort through the signed-in Codex CLI. Transcripts, rolling context and task briefs can go to ChatGPT and count against quota. Direct status commands use local data. Right-click **Use local Qwen** before starting to use an existing Ollama server with `qwen3:4b` on loopback port 11434. A model failure never switches providers. Hosted, local and manual drafts are kept separate.

Recognition requires on-device US English speech support. The app uses macOS speech synthesis. It stores no audio. Breathe stores summaries and approved tasks locally. The local delivery journal keeps a pending batch and receipts across restarts. Plaintext drafts and cached rolling summaries live in `~/Library/Application Support/Orca Voice/tasks.json`. The adjacent `conversation.jsonl` retains finalized speech, assistant replies and approvals, including undone thoughts. Review the spoken brief for omissions. A chat prompt passes to the local CLI as an argument. Keep secrets out of speech.

Right-click **History and manual controls** for the project editor, local read-only Codex, explicit edit approvals and history. Choose **Back** to return to the conductor. A workspace-write approval allows command execution for one turn. Stopping does not undo changes.

## Check

Run `one-build xcrun swiftc -parse-as-library Tasks.swift Breathe.swift Conductor.swift Conversation.swift Voice.swift Orb.swift Attention.swift check.swift -o "$TMPDIR/orca-voice-check"` and execute that binary. On machines without the shared build queue, omit `one-build`. It uses a disposable fixture without network requests. For live acceptance, check microphone denial and permission, pause and resume, hide and reopen, a read-only question and Stop, then a confirmed edit in a disposable checkout.

The offline check covers 100 simulated turns, receipt validation, ambiguous and paused destinations, group membership changes and stale authorization. Add `--live` to inspect local Orca availability. The optional `--routing` and `--hosted` checks each spend one ChatGPT call on synthetic input and send no bot messages.

## License

[MIT](LICENSE). The floating bar, menus, controls and editor adapt the BreathFlow voice interface with permission from Cogito Innovation. This license covers the files in OrcaVoice. Orca and Codex are separate applications.

## Private seven-day comparison

Keep a private note outside the repository for seven days. Use the same representative workflows with Orca Voice and Skydive, using a disposable project for repeated actions. Include a multi-project hold, corrections, a blocker reply, a group review, restart and completion reporting. Reserve desktop clicks, typing and screen reading for Skydive. Use no background logging or new telemetry.

For each day record voluntary starts per tool, decisions finished hands-free, estimated minutes saved against the usual workflow, and tasks tried and completed. Count a workflow as equally covered only if Skydive preserves the same recipients and intent, requires no extra manual step and respects every approval. Compare equivalent workflows divided by all paired attempts. At 90% or above recommend freezing new feature development. Record gaps and sample size before deciding. Leave the result unknown until the trial is complete.
