# OrcaVoice

Speak to an Orca chat from a floating macOS panel. Collect a series of thoughts, hear the assembled prompt and choose when to send. Local Codex is available for project work.

![Collapsed Orca Voice control and the listening panel](preview.png)

## Install from source

Use macOS 14 or later with the Xcode command line tools, on-device US English dictation and the Orca desktop app with its CLI. Local project tasks also need a signed-in Codex CLI in `/opt/homebrew/bin` or `/usr/local/bin`.

```sh
git clone --branch voice https://github.com/cogitod/OrcaVoice.git
cd OrcaVoice/native/voice-macos
./install.sh
open "$HOME/Applications/Orca Voice.app"
```

The installer builds locally and signs the app ad hoc. To upgrade, quit the app and move the previous bundle aside. The local journal stays in Application Support.

## Choose a conversation model

Open **Voice** and select a mode for this session.

| Mode               | What runs during the conversation                                                                                                                                                   |
| ------------------ | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Collect thoughts   | On-device US English recognition and macOS speech, with no model calls. The first thought is the goal and later thoughts become ordered details.                                    |
| Qwen · on this Mac | A local Ollama server with `qwen3:4b` on loopback port 11434. Install the model separately. No automatic download, model escalation or hosted fallback.                             |
| ChatGPT · Luna low | A signed-in Codex CLI with access to `gpt-6-luna` at low reasoning effort. Each model call uses ChatGPT quota. Draft text, rolling memory and local task reports can leave the Mac. |

The two model modes converse, compact older turns, compile intent and explain local results. Each model request uses a bounded summary plus up to 5,000 new characters. The prompt asks the model to retain decisions, separate suggestions and apply later corrections. Review the result for omissions. A clarification keeps the draft open. A model failure leaves the draft available for another review. The hosted adapter uses an empty temporary working directory, ephemeral read-only sessions, disabled shell, apps, plugins and web search, and no subagents. The app treats model output as data. Only the human confirmation path can enqueue work.

Use **Keep listening during idle pauses** for a longer private session. It renews idle recognition while collecting thoughts. Turn it off or end voice before leaving the room. Speech recognition errors can end a session. A new utterance can interrupt pending model inference. Say **stop** or **cancel** while listening to end the conversation. Use **End voice** during playback.

## Speak to a chat

Hover over the compact control, choose a mode under **Voice**, then **Start**. Grant microphone and speech access on first use. Start explicitly in a private room. Anyone within earshot can hear replies, send requests or repeat an approval phrase.

1. Say **Orca bots** to hear up to five available local chats. Say **Orca next** for another page, then **Orca one** through **Orca five**. Listen for the selected name. **Orca local** switches back to read-only Codex in the selected project.
2. Speak in fragments with pauses of about 1.5 seconds. The waveform follows your microphone. Each finalized thought is saved locally. Adjacent exact repeats collapse. **Orca undo** removes the last line.
3. Say **Orca review** to hear the destination and full request. “Okay, execute everything we discussed” also starts review. For local Codex, say **Orca routine**, **Orca standard** or **Orca complex** before review to set low, medium or high reasoning effort for the next task. The default is medium. An Orca chat controls its own model.
4. Say **Orca send** immediately after review. Any other turn requires another review. Chat delivery checks the session again and validates the receipt. Only the formatted prompt goes to that chat. Orca manages the chat’s history.
5. Say **Orca wait** to turn off the microphone until an update or five minutes have passed. A new reply from the selected chat is read aloud when the poll sees it complete. **Orca recent** repeats a shortened latest answer. **Orca reply** handles a local blocker in this project. Say **Orca reject** to decline one.
6. Say **end voice** while listening or click **End voice** anytime. Finalized drafts remain. A running task continues. By default idle capture expires after 40 seconds, with a shorter 16-second window for review and decisions.

Use a separate utterance for each command. The app listens after speech playback ends. The microphone stays off during a local job. No background wake word is enabled.

## Direct dictation and history

Click the Orca mark to select a trusted project and dictate into the editable transcript. With text present the mark opens matching project history. Use the options menu to continue dictating or switch projects. Ask runs Codex read-only. Edit requests require confirmation. Recent shows requests, activity and changed files. Escape collapses the panel and preserves the draft.

## Bots and decisions

Open Bots for the live session list. Type or dictate a prompt, select a local chat and review the recipient and text before sending. The recipient uses its own permissions. This action passes the message to the local Orca CLI as an argument. Keep sensitive data out of prompts. Accepted means the chat received it. If delivery is uncertain, check the chat before retrying. Terminals and blocked sessions are view-only here.

Review a local blocker to see the task, folder and current changes. Approve allows one workspace-write turn after confirmation. Reject stops the blocked request. Recent shows activity and changed files. The word count stays visible in the footer.

## Permissions and privacy

Ask Codex uses a read-only sandbox. Outside conversation mode the options menu enables spoken replies and optional direct read-only submission without review. Pause between the request and “Orca send”. Use this only in private. Anyone audible can trigger it. The Edit button requires one confirmation per job. Use a dedicated isolated checkout. This grants workspace-write for the turn, including command execution. Instructions about external actions are prompts, not an approval firewall. Stop requests termination and does not roll back effects.

Transcription runs on device. Each prior local exchange keeps the beginning and end of long requests and replies within separate budgets. Middle content may be omitted. Codex receives the request, up to four completed exchanges in the same folder (8,000 characters total), and project material its tools read. The CLI runs ephemeral sessions without user config, so desktop chat, MCP memory and bot settings are separate. Drafts, summaries, task records and answers remain in plaintext in `~/Library/Application Support/Orca Voice/tasks.json`. The adjacent append-only `conversation.jsonl` stores finalized conversation input, including repeated and undone thoughts, model replies and authorized briefs. Sending or undoing leaves this archive intact. Quit before moving the journal aside. Audio is not saved by this app.

Jobs run serially. History shows event types and changed paths when reported. The diff preview compares tracked files with HEAD at inspection time, including unrelated changes. After an interruption check for surviving workers and existing edits before returning a request to draft. No automatic replay.

## Check

Run `one-build xcrun swiftc -parse-as-library Tasks.swift Conversation.swift Voice.swift Orb.swift Attention.swift check.swift -o "$TMPDIR/orca-voice-check"` and execute that binary. On machines without the shared build queue, omit `one-build`. It uses a disposable fixture without network requests. For live acceptance, check microphone denial and permission, pause and resume, hide and reopen, a read-only question and Stop, then a confirmed edit in a disposable checkout.

## Spoken decisions

While the app is open, Announce blockers checks local Orca sessions about every 15 seconds. Each waiting or blocked pane gets one spoken alert until cleared. The alert names the session. Review and respond inside Orca for these external prompts. No terminal input or orchestration identity is borrowed. The alert may reveal project and session titles to bystanders.

Jobs started here can report NEED_INPUT or NEED_EDIT on the first line of their final response. These are model conventions. A job that omits the marker may look complete. Use Reply by voice on the oldest pending job or enable Listen after alerts for hands-free replies. If enabled, a local prompt opens a 16-second microphone window after speech finishes, even with the panel hidden. Use only in private. It cannot identify the speaker. In this standalone prompt say cancel to decline. In conversation mode say Orca reject. Stop listening leaves the job pending.

Answers create a new read-only Codex turn with the original context and folder. For local edits the final transcript must match a randomly chosen phrase within 45 seconds of the prompt. This authorizes one workspace-write turn in that folder. The sandbox does not restrict the turn to an individual file. No automatic approval of other sessions, deployments or account prompts. A timeout or mismatch leaves the decision open. Check History for results.

The offline check simulates 100 turns with fixture responses and counts execution launches. Pass `--live` to read the installed Orca session list or `--hosted` to spend one ChatGPT call compiling a synthetic correction.

## License

[MIT](LICENSE). The floating bar, menus, controls and editor adapt the BreathFlow voice interface with permission from Cogito Innovation. This license covers the files in OrcaVoice. Orca and Codex are separate applications.
