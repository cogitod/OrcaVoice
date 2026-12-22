# OrcaVoice

Tap **Talk to Orca** once. Speak naturally. Orca listens, answers aloud, and checks with you before it sends work or opens a workspace. Tap again or say **stop** while listening to end the conversation.

![Orca Voice at rest, listening and confirming a request](preview.png)

## Hands-free wake

In **Voice Settings → Advanced → Listening & Privacy**, enable **Hands-free wake**. This unmutes Orca. An ear in the menu bar means the microphone is listening locally. Say **Hey Orca** or **Orca** on its own and wait for the reply. Orca returns to a pending question first. With no request pending, it starts a conversation. After a background launch, click the waveform once to enable the panel and listener.

Wake listening takes precedence over immediate listening after alerts. Anyone nearby can wake Orca. Waking never answers a question or approves an edit. The separate per-turn prefix setting still applies during conversation. Control–Option–M mutes the microphone. Disable wake listening to stop idle capture permanently.

Idle recognition requires on-device US English dictation plus Microphone and Speech Recognition permissions. The app discards idle audio and recognition results. Your normal provider and transcript settings apply after activation.

## Desktop build variants

The default macOS build runs `pnpm build:voice-macos` and stages Voice in `.build/public`. It needs no Breathe checkout. Desktop Voice ignores saved memory mappings in this mode and does not provision a Breathe connection for Codex. Existing user-configured MCP servers are independent. Local Desk tasks can run without memory. Actions that require a durable Breathe receipt, including tracked workspace launches, remain unavailable.

For embedded memory, set `ORCA_EMBED_BREATHE=1` for the entire build, packaging and development launch. This selects `.build/embedded` and requires both the addon and worker. Packaged apps use their bundled resources. Changing the environment at launch cannot add a missing provider.

### Embedded lifecycle

On macOS the desktop runtime starts Voice and an in-process Rust Breathe worker together. Voice uses the inherited Orca pipe. Codex gets a session-specific, read-only `context_resume` tool for connected local projects through an authenticated loopback endpoint inside Orca. Orca rechecks the folder mapping before returning a brief. Closing the chat revokes its grant. Committing to quit stops the Voice child, closes the endpoint and drains the worker. No separate Breathe executable is packaged. Models and the microphone are activated on demand.

**Existing installations.** A pre-existing `com.cogitod.breathe-mcp.plist` keeps the legacy server in charge to avoid opening a second store. The existing standalone app must quit before using the bundled bubble. The desktop never stops unrelated processes. Standalone Voice still requires an external Breathe endpoint. On clean installs the embedded worker uses `~/Library/Application Support/Orca Voice/Breathe`. For a planned migration, identify the existing data root, verify a restorable backup, and coordinate stopping the old owner and its other clients first. The desktop accepts an absolute `ORCA_BREATHE_ROOT` for an explicit root. The exclusive lease prevents a second writer. Never point a test at live data. External MCP registrations remain independent.

**Building.** Use the BreatheMCP checkout at `../Cogito/BreatheMCP` relative to the repository root, or set `ORCA_BREATHE_SOURCE` to an absolute checkout path. The build extracts the pinned commit from Git without changing that checkout. Install Rust 1.92 or newer, Xcode and Node with Node-API headers. The macOS native build runs `pnpm build:voice-macos`. The desktop package includes the signed Voice app, native addon and worker. The addon must match the desktop CPU architecture.

With workspace packages built, Electron installed and Codex on PATH, run these checks from the repository root. They use disposable data and no model inference.

```sh
ORCA_BACKGROUND_LAUNCH=1 one-build pnpm build:voice-macos
ORCA_BACKGROUND_LAUNCH=1 ORCA_EMBED_BREATHE=1 one-build pnpm build:voice-macos
ORCA_BACKGROUND_LAUNCH=1 node config/scripts/native-build/composition/check-voice-resources.mjs
ORCA_BACKGROUND_LAUNCH=1 node native/breathe-embedded/check.mjs native/voice-macos/.build/embedded
ORCA_BACKGROUND_LAUNCH=1 one-build node native/breathe-embedded/check-desktop.mjs
```

For a public-only checkout, run the first build and pass `public` to `check-voice-resources.mjs`. The script checks the staging directories and packaging manifest before distribution.

The desktop check requires both variants. It exercises the real lifecycle module in a hidden Electron fixture with an empty agent directory and a synthetic speech model path. It launches the actual Swift helper and Codex app-server, checks scope enforcement, quits and reopens, then checks that public Voice ignores an existing mapping and legacy plist.

## Codex project memory

New conversations use a folder-specific identity across model changes. Existing unique folder mappings remain valid. Unmapped or ambiguous legacy drafts stay on disk and are never automatically assigned to a different project.

In embedded mode, ask **What did we decide about exports?** or **Search project memory for exports**. Voice searches up to three current decisions, references or preferences in the connected folder's scope and shows dates and source IDs. Matching text is historical context. A search grants no action permissions.

Select a folder, stop listening, then open **Settings → Advanced → Memory**. Check the proposed Breathe scope and choose **Connect this folder**. Choose a distinct scope for unrelated projects with the same folder name. Connecting two folders to one scope deliberately shares memory between them.

- Say **Remember for Codex the project bird is a kestrel**. Review the words and scope, then say **Confirm memory** within a minute or **No** to cancel. Say **Codex memory** to hear recent context and **Read full reply** for details.
- The Memory tab can add a decision, preference or handoff, refresh recent records and export the displayed summary. Disconnect stops automatic sharing on future launches. Saved records, existing threads, local history and independent MCP settings remain.
- Voice retrieves a bounded brief for each connected local job. The hosted Codex model receives that context. The existing read-only and approved-edit sandboxes still apply. Voice records run status and execution evidence, then links the first nonempty reply line, up to 900 characters, as a handoff. Keep sensitive information out of replies. Completion marks the run only. Check History if a write is unconfirmed.
- New local Codex chats in embedded mode use a scoped brief. Existing user MCP registrations are separate. Remote, custom, passive, bot and restricted read-only launches get no new configuration. Other agents retain their settings.

The folder map lives in `~/Library/Application Support/Orca Voice/codex-projects.json`. Run `./check-codex-memory.sh` for two real read-only Codex requests with synthetic data and in-memory Breathe responses. The check uses your Codex allowance.

## Activity in build 21

The voice bar shows the current operation, project or bot and counts of working and waiting sessions. Click the activity row for bot homes, related and active sessions, current project work and recent BreatheMCP activity. Links mark names related to the project or recent turns. The refresh arrow reads both sources. Turn off **Show activity** in the context menu for the small waveform.

The time beside each source is the age of the last successful read. The helper polls roughly every five seconds in conversation and every fifteen seconds at rest. A failed refresh or a read older than thirty seconds flags stale data. The BreatheMCP section shows up to ten recent tasks and thirty recently updated scopes. It reflects activity recorded by agents, hooks and MCP clients. It cannot see unreported changes. For a backlog question the helper can reuse a matching snapshot under three seconds old. It checks again before any action.

Right-Option dictation runs separately through Hammerspoon. When installed, its helper's recent recording, transcription and error states appear in the bar. Dictation text is excluded from the activity model and from BreatheMCP. The activity reader uses its own connection and makes no language model calls.

### Optional right-Option recovery

The separate Hammerspoon helper in `hammerspoon/` expects the existing right-Option configuration and standalone Orca Voice in `~/Applications`. Quit Hammerspoon before running `bash hammerspoon/install.sh`. The installer preserves the prior helper and source in `~/.hammerspoon/backup-orcavoice21` and refuses to replace an existing backup. Relaunch Hammerspoon. If macOS asks for microphone access, allow it and hold right Option again.

The helper uses authorized on-device Apple dictation when available. On release it keeps nonempty Apple text, including partial text. If there is no text it retries through the local Orca Voice worker using up to 90 seconds of in-memory audio. Empty buffers, silent input and unrecognized speech give different messages. The existing Hammerspoon shortcut still controls pasting and cancellation. To roll back, quit Hammerspoon, move the new helper and source aside and restore both original files from the backup.

## Local conversation and control in build 20

Use the **Orca** wake word before each turn if enabled. In **Just listen**, these phrases stay in your notes.

| Say                                                                                                           | Result                                                                                                                                                                                         |
| ------------------------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| “What's happening right now?” then “What does that even mean?”                                                | Short session counts, then an explanation from the same snapshot. “More details” reads names and states.                                                                                       |
| “Is AetherCloud working on the backlog?”                                                                      | Local bot activity plus up to ten recent Breathe work items when a matching project scope is known. Activity alone cannot prove progress.                                                      |
| “Project tasks”, “Project decisions”, “Project evidence”                                                      | Read the selected folder's Breathe scope. “Read full reply” expands the list.                                                                                                                  |
| “App status”, “List windows”, “Workspace status”, “Unread workspaces”                                         | Read local runtime, window or workspace state.                                                                                                                                                 |
| “Open workspace Checkout”, “Focus window main”, “Mark workspace Checkout in review”                           | Review one local target. Say **Confirm change** within 60 seconds. Other states include read, unread, to do, in progress and completed. Folder workspaces cannot be activated through the CLI. |
| “Remember alias lanterns as Lantern”, “Forget alias lanterns”                                                 | Review a read-only pronunciation shortcut for the selected folder. Say **Confirm change** to save or remove it.                                                                                |
| “List Breathe agents” then “Message Breathe agent one saying Please check the backlog”                        | Select from up to five active claims in the current project. The spoken list expires after 90 seconds.                                                                                         |
| “Message Orca bot Store saying Please check checkout” or “Message Orca chat Checkout saying How is it going?” | Review a literal message to a single available chat.                                                                                                                                           |

For either message transport, listen to the target and text, then say **Confirm message** within 60 seconds. A plain “yes” dismisses this kind of review. A change in the draft, project, claim or destination invalidates the request. An accepted receipt means the transport accepted the message. It does not prove that someone read it or completed work. Verify uncertain deliveries before repeating. Existing task delegation and group review remain separate.

The helper refreshes names and terms with the local Orca directory. It reads the active profile's personal and repository dictionaries and local workspace metadata. Up to 64 hints go to speech engines that support them. Exact entity names take precedence over aliases. Only read-only questions use aliases. The dictionary stays on this Mac. With context sharing enabled, a related model follow-up can include aggregate session or task counts. Direct messages bypass model summarization and preserve your draft.

## Conversation in build 17

With Require Orca on, start with “Orca” or “Hey Orca”. Say “Orca review” to review the current draft. “Orca no, don’t send it” keeps the draft and withdraws the proposal. “Orca new topic” clears the draft and exits listening-only mode. Read-only project updates accept “EtherCloud” for AetherCloud when no EtherCloud target exists. This pronunciation match never selects recipients.

## Local reports in build 16

During conversation, ask “What’s the status of BreatheMCP?”, “BreatheMCP usage”, “Orca status”, “Orca Voice status”, “Available bots”, “Paused bots”, “Bot home status”, “What is AetherCloud working on?” or “What’s the latest from PartWise?” These requests use local snapshots or read-only BreatheMCP calls and skip Luna. Project updates read the last assistant message from a unique matching chat. Bot status never changes a bot. Listening-only mode keeps capturing dictation.

BreatheMCP usage counts tool calls across clients in its one-day window. “How many Luna tokens have I used?” reports the current listening session. Diagnostics and turn logs show reported input, its cached subset, known uncached input and output. Total tokens count input and output once. Missing reports and unknown cache splits are flagged separately. A missing split contributes to neither cache subtotal.

If BreatheMCP, Orca or OrcaVoice has no dedicated bot, review can offer AetherCloud as coordinator. Orca reads the missing bot, actual recipient and proposed assignment aloud. Say “no” to keep the draft. Sending requires fresh confirmation. Unknown names, paused bots and unavailable homes still require clarification.

## Install from source

Use macOS 14 or later with the Xcode command line tools, on-device US English dictation and the Orca desktop app with its CLI. Voice delegation requires a local BreatheMCP server on port 34567. Chat reasoning and local project tasks need a signed-in Codex CLI in `/opt/homebrew/bin` or `/usr/local/bin`.

```sh
git clone --branch voice-conductor https://github.com/cogitod/OrcaVoice.git
cd OrcaVoice
pnpm install --frozen-lockfile
cd native/voice-macos
./install.sh
open "$HOME/Applications/Orca Voice.app"
```

The installer builds locally and signs the app ad hoc. To upgrade, quit the app and move the previous bundle aside. The local journal stays in Application Support.

Use Node 22 or later. The installer records the local Node executable path. Rebuild if that path changes. Install Orca in `/Applications` with its transcribe-cpp runtime and download Silero VAD v6.2 and Parakeet Unified EN through Orca. Orca Voice reads the existing Orca speech catalog and model directory. It uses Unified for streaming when installed, or Parakeet TDT v3 or v2 for utterance-level recognition. No separate voice model download is required.

Use `./install.sh --stage` to build under `~/Applications/.orca-voice-stage` for an upgrade. Use `./install.sh --desktop` before building Orca to include the helper from `.build`. Bundled Voice starts with the desktop and supports native room posts and inbox replies. The standalone helper cannot access the desktop pipe.

## One conversation

Grant microphone and speech recognition access on first use. Tap the floating control once in a private room. Sustained speech pauses playback. If the final transcript matches playback or is rejected, Orca tries to resume. Say **Orca stop** or tap the control to end the session. Stopping prevents pending sends from starting at their next check. It cannot recall a message or cancel a remote worker. Say **cancel work** to stop the local Codex task being monitored. Say **mute** or **pause** to close the microphone and suppress automatic spoken prompts until you tap to resume. Hide the panel to end the session. Anyone within earshot can hear replies and respond.

| Say                                                                           | What happens                                                                                                                                        |
| ----------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------- |
| “What’s running?” or “What needs my attention?”                               | Hear current sessions and blockers.                                                                                                                 |
| “List bots”, “List groups”, “List projects”, “List workspaces” or “List runs” | Say “next page” to continue through projects, workspaces or runs.                                                                                   |
| “Ask the Store bot to check guest checkout”                                   | Hear the recipient and proposed task. Answer yes or no.                                                                                             |
| “Tell the Product group to review the release”                                | Hear the proposed recipients. Desktop mode posts once to the room after checking membership. Standalone mode confirms separate sends to home chats. |
| “What’s the latest from the Checkout session?”                                | Hear the most recent answer from a matching chat.                                                                                                   |
| “Open the Checkout workspace” or “Start a new Codex agent in Checkout”        | Confirm the exact local workspace and action before the CLI runs.                                                                                   |
| “Scratch that” or “Start over”                                                | Remove the last thought or clear the working draft. The archive remains.                                                                            |

The conductor speaks with one voice and checks Orca for updates every five seconds while active. The model can propose a request. It cannot choose arbitrary shell commands or authorize a delivery. A changed draft or new turn invalidates confirmation. Each recipient is rechecked against the live list. An uncertain receipt stops delivery without retrying. Say **retry delivery** after a partial send to hear only the remaining chats and confirm again. A missing receipt requires checking Orca. **New topic** clears the retry record and starts a fresh conversation. It does not cancel work.

The desktop helper uses the Orca owner interface for room posts. Standalone Voice uses the group roster to address member chats individually. It reads the active profile’s local bot identity and group metadata through read-only SQLite queries. Paused bots, missing home chats, ambiguous names, remote members and incomplete lists can prevent delivery. Direct messages use Orca’s local chat CLI and its existing permissions. Terminals and external permission dialogs remain in Orca.

## Breathe sessions and tasks

Say **recap** to hear the current summary, **list tasks** to hear the five most recently updated voice tasks, or **new topic** for a new session. BreatheMCP holds the session ID, rolling summary, last recipients, delivery stage and task records. The first provider used for a project anchors its conversation. Changing models keeps that topic and its Breathe scope. Other projects get independent topics. Old provider-specific drafts are preserved in the journal and are never merged automatically. On resume, the app reads the latest handoff and open tasks. Long summaries use exact handoff pages. A local draft keeps unsynced speech. A restart never restores permission to act. If Breathe is unavailable, discussion and Orca status remain available. Orca renews expired Breathe connections automatically. If sending is paused, say **reconnect to Breathe**. Review the proposal again before sending.

An approved chat or Codex launch registers a planned Breathe task before sending. Standalone group sends create a task per member. A native room post creates one shared task. The worker receives the ID and instructions to claim it and report verified results. A planned task can remain after a stopped or failed send. The app checks the ten most recently updated tasks every 30 seconds during conversation. **Accepted** means Orca acknowledged a message. **Done** means the worker updated Breathe. Say **check evidence** to hear the latest recorded evidence for each of the three most recently updated tasks, drawn from the last 20 events per task. These are worker reports. The app reads chat updates separately. It never infers completion from silence.

For example, say “Hold production. Keep the OneTake design. Actually, navigation can change. Have PartWise run tests and report back.” Say “Orca review” when you’re done. When Luna identifies both projects, Orca reads back a single coordination request to AetherCloud, including the navigation exception, each assignment and the hold. If the model fails to separate the assignments, Orca asks for clarification. AetherCloud owns downstream routing and separate project context. Orca Voice cannot verify downstream work from the front desk receipt. Production approval stays with a human.

Say **list workers**, then **stop worker one**. Review the worker identity before saying **confirm stop worker**. This can close terminals. In the integrated desktop build, say **reply to item 17 blue** to propose an inbox response. Orca checks the question again before sending the confirmed answer. External permission prompts stay in Orca.

## From conversation to a local task

Select a project once in **History and manual controls**, then return to the bubble. Say **Just listen** to collect notes without a model call per thought. Say **Correction replace last** followed by the replacement, or **Scratch that** to undo the last thought. Say **Let’s talk** to discuss your notes with the selected model.

Say **Execute everything we discussed**, **Start working on it** or **Apply those changes**. Orca reads back the project and compiled brief. Say **Go ahead** to start one read-only Codex task. Changing the project or draft invalidates that approval. Workspace edits require a separate spoken challenge. The local runner requests termination after 15 minutes. The bubble menu shows completed local jobs and tokens reported by those workers, excluding chat and delegated agents.

In chat, say **Repeat that** to hear the last model reply using your short-reply setting, or **Read the full reply** to hear it all. Both work locally. **New topic** and switching projects clear the reply. During **Just listen**, these words become notes. During review, they dismiss the proposal without sending.

Open the sliders on the bubble. Choose **Listen** beside any name, then **Use**. **All voices** shows more options. **Automatic** uses on-device Apple conversation where available. **Just listen** collects thoughts. Speech requires a downloaded Apple US English Premium or Enhanced voice. In System Settings → Accessibility → Read & Speak → System voice → ⓘ, download Ava or Zoe (Premium) or Nathan (Enhanced), then refresh voices. Automatic speech prefers Premium. Without an eligible voice, replies stay silent. **Advanced** has a quality filter, comparison queue, favorites, ratings and tests. Stop the microphone before playing samples. Voice tests play a short fragment, stop and replay the standard sample. Listen for naturalness yourself.

## Conversation and privacy

Adaptive pauses allow about 550 ms for ordinary speech, 850 ms for longer turns and up to 1.5 seconds after cues such as “that’s” or “because”. A fixed pause in settings overrides those timings. For longer thinking breaks, say **just listen** before dictating. Say **pause** to close the microphone and tap to continue with saved notes. Use **Require “Orca”** near a TV or other speakers. Echo filtering can also suppress a deliberate repetition just after playback.

With transcript archiving enabled, inspect recent timing and decision events in macOS unified logging. Match the session UUID to the conversation in the local archive. The system controls log retention. Events contain counts and timing, without microphone audio or transcript text. Rejected and partial text is never archived. A confidence of -1 means the decoder supplied no score.

```sh
/usr/bin/log show --last 15m --style compact --predicate 'process == "OrcaVoice" AND subsystem == "cv.cogito.orca.voice" AND category == "turn"'
```

The normal conversation path starts locally. Say **just listen for now** within a longer thought to take silent notes, then **what do you think** or **summarize everything**. Say **Orca review** to prepare a brief. An explicit request like “Ask Store to check checkout” also starts review. Luna needs the topic, prior summary and instructions to suggest the recipient and brief. Allow one share from the bubble or enable sharing under Advanced. Review the recipient and corrections before saying yes. Sharing for review and authorizing delivery are separate steps. An unavailable Luna, exhausted allowance or unverified recipient leaves the draft unsent. The standalone manual editor and direct inbox controls retain their existing approval flows.

One cloud call means one started Luna CLI request. The CLI may make multiple network requests. A cancelled request still counts. The default limit is one per listening session. Zero disables review. Each new listening session resets the counter. In Advanced, hybrid reserves one call for review and allows an explicit “use Luna” request when more are available. Luna-only conversation and explicit model checks use their own ChatGPT quota outside the limit. Approved Codex work is separate and can send project context. The app checks ChatGPT sign-in and supplies no direct API key. Reported tokens do not imply a dollar price. Optional local Qwen requires an existing Ollama and qwen3:4b installation. Only ordinary chat can optionally fall back to Apple.

Control–Option–M mutes the microphone globally while the app is running normally. Sleep mutes an active conversation. Resume deliberately after waking. Drag the bubble to move it. Optional “Orca” activation filters locally transcribed turns while the microphone is on. It is not speaker identification. Anyone within earshot can speak. The microphone and local transcription remain on until mute or timeout.

**Advanced → Listening & Privacy** controls archiving, retention and deletion. The local plaintext journal in `~/Library/Application Support/Orca Voice/tasks.json` stores drafts, rolling notes and jobs independently of the transcript archive. `conversation.jsonl` includes approvals, which are retained on transcript deletion. Retention runs at launch and session start. Speech rendering can use temporary audio files, removed after use. Breathe and delivery receipts are separate. Avoid secrets in conversation.

Say “you interrupted me” or “that took too long” as a separate turn, or open **Advanced → Diagnostics & Feedback**. Feedback stays in `feedback.json`. The timing report excludes comments, transcripts, paths and device names. Copying an improvement task does not send it.

## Target Mac evaluation

Tested on an M5 Mac running macOS 26.5.2. English is the current supported input. The installed local worker uses Silero VAD with Parakeet TDT v3 and continuously accepts 16 kHz mono PCM. This model finalizes after a pause with no partial text or explicit language selection. The pre-existing Unified EN path streams partial text when installed. Manual dictation uses on-device US English recognition. No new recognition engine was installed.

- Six synthetic English commands passed before and after. The default short-turn pause changed from 750 ms to a 550 ms threshold, observed at 576 ms in 32 ms frames. Long turns or unfinished streaming clauses get 850 ms. The synthetic onset callback took 165 ms in the final command check.
- Six additional English questions passed. For the local worker, Apple and muted default AVSpeech, the median from the final above-threshold sample to playback callback was 1,864.5 ms and nearest-rank p95 was 1,979 ms. This excludes physical capture, live app orchestration and speaker output. The earlier 4–5 second user observation used different conditions.
- The worker used about 319 MiB RSS after six seconds of synthetic silence and 337 MiB after three clips. Cumulative CPU was 0.28 seconds including startup then 0.92 seconds after the clips. GPU and energy remain unmeasured.
- [Apple Foundation Models](https://developer.apple.com/documentation/FoundationModels/generating-content-and-performing-tasks-with-foundation-models) was available on this Mac. It requires macOS 26 and a compatible [Apple Intelligence setup](https://support.apple.com/en-us/121115). The app uses guided streaming output and fresh sessions with bounded recent history to manage the 4,096-token context. Tools are deliberately absent. A first experiment lost corrections in three of six summaries. Including recent user turns retained both tested details in all six. Answers still sometimes repeated earlier suggestions.

Eight synthetic turns per configuration, including two non-English text probes. The original checker reported the lower middle value as p50. The current checker averages the two middle values for even samples. These are model completion times.

| Configuration            | Initial p50 / p95 ms | Luna requests | Reported Luna tokens | App CPU / peak RSS |
| ------------------------ | -------------------- | ------------- | -------------------- | ------------------ |
| Apple                    | 849 / 1,060          | 0             | 0                    | 253 ms / 25 MiB    |
| Luna                     | 4,149 / 5,430        | 8             | 79,620               | 66 ms / 25 MiB     |
| Hybrid before tightening | 1,064 / 4,825        | 2             | 19,586               | 265 ms / 26 MiB    |

All three returned eight parseable replies and retained Sunday and the peanut restriction in two summary checks and one brief. Those checks do not score naturalness. The app CPU figures exclude child processes and system model services. The final policy keeps ordinary brainstorming local. A separate one-call final review used 10,017 reported tokens and proposed Store with the corrected green checkout, guest access and no deployment. No bot received a message.

## Check

Run `one-build xcrun swiftc -parse-as-library SpeechPipeline.swift NativeSpeech.swift VoiceSession.swift Runtime.swift Tasks.swift CodexMemory.swift Breathe.swift Conductor.swift LocalContext.swift VoiceRouting.swift Conversation.swift Voice.swift Orb.swift Attention.swift check.swift -o "$TMPDIR/orca-voice-check"` and execute that binary. On machines without the shared build queue, omit `one-build`. It uses a disposable fixture without network requests. For live acceptance, check microphone denial and permission, pause and resume, hide and reopen, a read-only question and Stop, then a confirmed edit in a disposable checkout.

The offline check covers 100 simulated turns, receipt validation, ambiguous and paused destinations, group membership changes and stale authorization. Add `--live` to inspect local Orca availability. Add `--local` to test Qwen or `--luna` for one hosted call on the synthetic two-project request. Run `bash speech-check.sh "$TMPDIR/orca-voice-check"` with ffmpeg installed for synthetic speech and a simulated desktop pipe. This bypasses the physical microphone and sends no bot messages. The optional `--routing` and `--hosted` checks each spend one ChatGPT call on synthetic input and send no bot messages.

### Offline conversation replay

From the repository root on macOS with Node, npm, Swift and `one-build`, install the isolated MIT Botium Core 1.15.20 dependencies once, then run the second command offline.

```sh
BOTIUM_ANALYTICS=false npm ci --prefix native/voice-macos/dialogue --workspaces=false --ignore-scripts --no-audit --no-fund
ORCA_BACKGROUND_LAUNCH=1 BOTIUM_ANALYTICS=false bash native/voice-macos/dialogue/run.sh
```

Edit `dialogue/voice.convo.txt` in alternating Botium `#me` and `#bot` turns. Each expected line checks conversation state, interruption outcome when applicable, cumulative model stub calls and the draft. The Swift fixture injects recognizer events into Voice with Require Orca enabled. It simulates successful playback pause and resume. It checks for zero jobs and zero authorization records in a disposable desk. The fixture excludes FoundationModels and uses a synchronous model stub, no microphone, no connected services and no executable worker.

Following [LiveKit’s distinction between false and actual interruptions](https://docs.livekit.io/agents/logic/turns/), `<rejected>`, `<backchannel>` and `<echo>` exercise resumed playback. `<interrupt>` speaks over a review and invalidates it. With archiving enabled, compare “false interruption resumed”, “playback resume failed” and “review interrupted” events in the turn log. Physical playback and microphone checks remain separate.

### Repeatable checks

Run from this directory with `ORCA_BACKGROUND_LAUNCH=1`. For the compiled checker use `--native-trial` for real muted audio, `--apple-trial` for local model trials and `bash speech-check.sh "$TMPDIR/orca-voice-check" --latency` for the local synthetic pipeline. In a private listening environment, add `--audible` to the native trial. Opt-in `--final-trial` uses one real Luna request. `--compare-models` uses eight Luna-only requests plus up to one hybrid request. No automatic cloud runs are needed.

For human acceptance, compare the same text and rate with headphones, internal speakers and Bluetooth. Test background noise, quiet speech and interrupting mid-sentence. Verify no self-transcription or stale approval. Change the microphone and output while idle and during review, sleep and wake, restart, and hold a long conversation with corrections. Confirm permission denial, loss of network, archive deletion, no model use during mute and no dispatch without fresh approval. Measure energy in Instruments over matching idle and active windows. These physical and extended live checks remain open.

## License

[MIT](LICENSE). The floating bar, menus, controls and editor adapt the BreathFlow voice interface with permission from Cogito Innovation. This license covers the files in OrcaVoice. Orca and Codex are separate applications.

## Private seven-day comparison

Keep a private note outside the repository for seven days. Use the same representative workflows with Orca Voice and Skydive, using a disposable project for repeated actions. Include a multi-project hold, corrections, a blocker reply, a group review, restart and completion reporting. Reserve desktop clicks, typing and screen reading for Skydive. Use no background logging or new telemetry.

For each day record voluntary starts per tool, decisions finished hands-free, estimated minutes saved against the usual workflow, and tasks tried and completed. Count a workflow as equally covered only if Skydive preserves the same recipients and intent, requires no extra manual step and respects every approval. Compare equivalent workflows divided by all paired attempts. At 90% or above recommend freezing new feature development. Record gaps and sample size before deciding. Leave the result unknown until the trial is complete.
