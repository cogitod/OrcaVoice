# OrcaVoice

Talk to Codex from a floating macOS orb. Dictate a request, review it and hear when a task needs your input.

![BreathFlow orb and review bar in OrcaVoice](preview.png)

## Install from source

Use macOS 14 or later with the Xcode command line tools, on-device US English dictation and a signed-in Codex CLI in `/opt/homebrew/bin` or `/usr/local/bin`. Monitoring other sessions also requires the Orca desktop app and its CLI.

```sh
git clone --branch voice https://github.com/cogitod/OrcaVoice.git
cd OrcaVoice/native/voice-macos
./install.sh
open "$HOME/Applications/Orca Voice.app"
```

The installer builds locally and signs the app ad hoc. To upgrade, quit the app and move the previous bundle aside. The local journal stays in Application Support.

## Talk and review

Hover over the parked orb to open the BreathFlow voice bar. Click the orb to choose a trusted Git project and start talking. Grant microphone and speech access on first use. Dictation streams into the same editable transcript. Press Return once to stop recording and again to ask Codex. Shift-Return adds a line. Edit requests require confirmation. Escape parks the bar and preserves your draft.

Use the header grip to drag the bar. Tab opens recent requests. Use the arrows and Return to append one. Option-Left and Option-Right navigate draft versions. With a draft present, click the orb for relevant memory from completed jobs in this project. This local word match uses the last 80 completed requests. Use ⌘D to continue dictating. The question mark shows shortcuts. The grid menu and right-click menu offer project selection, voice controls and footer visibility. The waveform in the Mac menu bar hides or restores the orb.

The orb follows your microphone level in green, shimmers during work and turns amber when input is needed. Silence separates thoughts. Adjacent repeated lines collapse. Later corrections take priority in the prompt and the model resolves meaning at send time.

## Bots and decisions

Open Bots for the live session list. Type or dictate a prompt, select a local chat and review the recipient and text before sending. The recipient uses its own permissions. This action passes the message to the local Orca CLI as an argument. Keep sensitive data out of prompts. Accepted means the chat received it. If delivery is uncertain, check the chat before retrying. Terminals and blocked sessions are view-only here.

Review a local blocker to see the task, folder and current changes. Approve allows one workspace-write turn after confirmation. Reject stops the blocked request. Recent shows activity and changed files. The word count stays visible in the footer.

## Hands-free conversation

With an empty draft and a selected project, click the waveform in the header and confirm Start. The app speaks first, listens for your answer, sends each completed utterance to Codex read-only, reads back a short reply and listens again. Say “end voice” or click End voice to stop. Ending a conversation leaves an already running job alone. Stop task also requests cancellation.

Use this in private. Other voices can trigger requests. A pause of about 1.5 seconds ends a turn. A 16-second response timeout or a blocker ends hands-free mode. Local edits always require a separate decision.

## Permissions and privacy

Ask Codex uses a read-only sandbox. The options menu enables spoken replies and optional hands-free read-only submission. Pause between the request and “Orca send”. Use this only in private. Anyone audible can trigger it. The Edit button requires one confirmation per job. Use a dedicated isolated checkout. This grants workspace-write for the turn, including command execution. Instructions about external actions are prompts, not an approval firewall. Stop requests termination and does not roll back effects.

Only transcription is on device. Codex receives the request, up to four completed exchanges in the same folder (8,000 characters total), and project material its tools read. The CLI runs ephemeral sessions without user config, so desktop chat, MCP memory and bot settings are separate. Drafts, task records and answers remain in plaintext at ~/Library/Application Support/Orca Voice/tasks.json until removed. Quit before moving the journal aside. Audio is not saved by this app.

Jobs run serially. History shows event types and changed paths when reported. The diff preview compares tracked files with HEAD at inspection time, including unrelated changes. After an interruption check for surviving workers and existing edits before returning a request to draft. No automatic replay.

## Check

Run `xcrun swiftc -parse-as-library Tasks.swift Voice.swift Orb.swift Attention.swift check.swift -o "$TMPDIR/orca-voice-check"` and execute that binary. It uses a disposable fixture without network requests. For live acceptance, check microphone denial and permission, pause and resume, hide and reopen, a read-only question and Stop, then a confirmed edit in a disposable checkout.

## Spoken decisions

While the app is open, Announce blockers checks local Orca sessions about every 15 seconds. Each waiting or blocked pane gets one spoken alert until cleared. The alert names the session. Review and respond inside Orca for these external prompts. No terminal input or orchestration identity is borrowed. The alert may reveal project and session titles to bystanders.

Jobs started here can report NEED_INPUT or NEED_EDIT on the first line of their final response. These are model conventions. A job that omits the marker may look complete. Use Reply by voice on the oldest pending job or enable Listen after alerts for hands-free replies. If enabled, a local prompt opens a 16-second microphone window after speech finishes, even with the panel hidden. Use only in private. It cannot identify the speaker. Say cancel to decline. Stop listening leaves the job pending.

Answers create a new read-only Codex turn with the original context and folder. For local edits the final transcript must match a randomly chosen phrase within 45 seconds of the prompt. This authorizes one workspace-write turn in that folder. The sandbox does not restrict the turn to an individual file. No automatic approval of other sessions, deployments or account prompts. A timeout or mismatch leaves the decision open. Check History for results.

Pass --live to the check binary for a read-only check against the installed Orca CLI.

## License

[MIT](LICENSE). The floating bar, menus, controls and editor adapt the BreathFlow voice interface with permission from Cogito Innovation. This license covers the files in OrcaVoice. Orca and Codex are separate applications.
