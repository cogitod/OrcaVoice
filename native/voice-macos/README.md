# OrcaVoice

Tap **Talk to Orca** once. Speak naturally. Orca listens, answers aloud, and checks with you before it sends work or opens a workspace. Tap again or say **stop** while listening to end the conversation.

![Orca Voice at rest, listening and confirming a request](preview.png)

## Install from source

Use macOS 14 or later with the Xcode command line tools, on-device US English dictation and the Orca desktop app with its CLI. Local project tasks also need a signed-in Codex CLI in `/opt/homebrew/bin` or `/usr/local/bin`.

```sh
git clone --branch voice https://github.com/cogitod/OrcaVoice.git
cd OrcaVoice/native/voice-macos
./install.sh
open "$HOME/Applications/Orca Voice.app"
```

The installer builds locally and signs the app ad hoc. To upgrade, quit the app and move the previous bundle aside. The local journal stays in Application Support.

## One conversation

Grant microphone and speech recognition access on first use. Tap the floating control once in a private room. The microphone opens after Orca speaks and renews during idle pauses. During playback, tap the control to interrupt. Hide the panel to end the session. Anyone within earshot can hear replies and respond.

| Say                                                                           | What happens                                                                             |
| ----------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------- |
| “What’s running?” or “What needs my attention?”                               | Hear current sessions and blockers.                                                      |
| “List bots”, “List groups”, “List projects”, “List workspaces” or “List runs” | Hear a bounded inventory from Orca.                                                      |
| “Ask the Store bot to check guest checkout”                                   | Hear the recipient and proposed task. Answer yes or no.                                  |
| “Tell the Product group to review the release”                                | Hear the proposed recipients. A yes authorizes separate sends to those local home chats. |
| “What’s the latest from the Checkout session?”                                | Hear the most recent answer from a matching chat.                                        |
| “Open the Checkout workspace” or “Start a new Codex agent in Checkout”        | Confirm the exact local workspace and action before the CLI runs.                        |
| “Scratch that” or “Start over”                                                | Remove the last thought or clear the working draft. The archive remains.                 |

The conductor speaks with one voice and checks Orca for updates every five seconds while active. The model can propose a request. It cannot choose arbitrary shell commands or authorize a delivery. A changed draft or new turn invalidates confirmation. Each recipient is rechecked against the live list. An uncertain receipt stops delivery without retrying. A partial group delivery can leave earlier messages delivered. Check Orca before repeating a request.

Orca reserves native room posting for its owner interfaces. Voice uses the group roster to address member chats individually. It reads the active profile’s local bot identity and group metadata through read-only SQLite queries. Paused bots, missing home chats, ambiguous names, remote members and incomplete lists can prevent delivery. Direct messages use Orca’s local chat CLI and its existing permissions. Terminals and external permission dialogs remain in Orca.

## Conversation and privacy

The control shows the current model. By default ChatGPT Luna runs at low reasoning effort through the signed-in Codex CLI. Transcripts, rolling context and task briefs can go to ChatGPT and count against quota. Direct status commands use local data. Right-click **Use local Qwen** before starting to use an existing Ollama server with `qwen3:4b` on loopback port 11434. A model failure never switches providers. Hosted, local and manual drafts are kept separate.

Recognition requires on-device US English speech support. The app uses macOS speech synthesis. It stores no audio. Plaintext drafts and rolling summaries live in `~/Library/Application Support/Orca Voice/tasks.json`. The adjacent `conversation.jsonl` retains finalized speech, assistant replies and approvals, including undone thoughts. Review the spoken brief for omissions. A chat prompt passes to the local CLI as an argument. Keep secrets out of speech.

Right-click **History and manual controls** for the project editor, local read-only Codex, explicit edit approvals and history. Choose **Back** to return to the conductor. A workspace-write approval allows command execution for one turn. Stopping does not undo changes.

## Check

Run `one-build xcrun swiftc -parse-as-library Tasks.swift Conductor.swift Conversation.swift Voice.swift Orb.swift Attention.swift check.swift -o "$TMPDIR/orca-voice-check"` and execute that binary. On machines without the shared build queue, omit `one-build`. It uses a disposable fixture without network requests. For live acceptance, check microphone denial and permission, pause and resume, hide and reopen, a read-only question and Stop, then a confirmed edit in a disposable checkout.

The offline check covers 100 simulated turns, receipt validation, ambiguous and paused destinations, group membership changes and stale authorization. Add `--live` to inspect local Orca availability. The optional `--routing` and `--hosted` checks each spend one ChatGPT call on synthetic input and send no bot messages.

## License

[MIT](LICENSE). The floating bar, menus, controls and editor adapt the BreathFlow voice interface with permission from Cogito Innovation. This license covers the files in OrcaVoice. Orca and Codex are separate applications.
