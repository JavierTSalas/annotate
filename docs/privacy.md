# Privacy

**Short version:** Annotate keeps everything on your Mac. Nothing leaves your Mac unless you turn on Drive sync. Annotate has no server, no account and no analytics.

## What Annotate records

| Data | When | Where it goes |
| --- | --- | --- |
| Screen video of one display, with your ink | Only while Recording is on | The session folder |
| System audio: the other people in the call, and any other sound your Mac plays | Only while Recording is on | Track 2 of the recording, and the mix on track 1 |
| Your microphone | Only while Recording is on | Track 3 of the recording, and the mix on track 1 |
| A screenshot at the end of each moment | Each time you draw in screen or whiteboard mode, with or without a recording | `moments/` |
| Your strokes | Same as screenshots | `session.json`, `moments/*.json` |
| A transcript of the system and microphone tracks | After you stop, when the transcript is on | `transcript.json`, `transcript.md` |

The screenshot shows the whole display. It can show notifications, other windows and private data. Turn on **Do Not Disturb** during calls.

Annotate does not record:

- Anything while Recording is off, except moment screenshots when you draw.
- The playground.
- Its own floating bar and wheel.
- Your keystrokes. The hotkey is a system hotkey. Annotate sees only that chord.

## Where it is stored

| Item | Path |
| --- | --- |
| Sessions | `~/Movies/Annotate/` (setting `sessions_root`) |
| Settings | `~/Library/Application Support/Annotate/settings.json` |
| Parakeet speech model, if you downloaded it | `~/Library/Application Support/Annotate/speech-models/` |
| Google token | macOS Keychain *(planned)* |

The files are not encrypted by Annotate. FileVault protects them at rest.
To delete a session, delete its folder.

## What leaves your Mac

| Data | Leaves when | To |
| --- | --- | --- |
| Session folders | You turn on Google sign-in sync | Your Google Drive, `Annotate/` folder |
| Session folders | You turn on Drive folder sync | The Google Drive for desktop folder. Google's app uploads it. |
| Text of a session: transcript, window titles, text on screen. Never audio or video. | You pick an AI provider that is not on this Mac (Claude Code, Codex, OpenRouter) for automatic names or the dictionary, and say yes on its sheet | The service of that provider |
| Nothing else | | |

The review page (`review.html`, planned) makes no network request. `annotate review` serves pages on `127.0.0.1` only. Other computers cannot reach it.

- The transcript runs on your Mac, with Parakeet Ultra when its model is here, else with Apple SpeechAnalyzer. Audio is not sent to anyone. macOS may download Apple's speech model once.
- The Parakeet model (632 MB) downloads one time, from `huggingface.co/FluidInference`, and only when you click Download in the first steps or in Settings › Recording, or run `annotate transcribe --prepare --engine parakeet`. The request has no data about you or your sessions. Remove in Settings deletes the model. Annotate never downloads it by itself.
- Google sign-in asks for `drive.file` only. Annotate can reach only the files it created. It cannot read the rest of your Drive.
- Annotate has no telemetry and no crash reporter.
- An AI provider gets text only after your yes. The sheet says what goes, where it goes and what stays. The default is "New sessions only". A switch back to "On this Mac" stops a run that started. Code enforces this: `StructuredOutput.run` refuses a provider that leaves the Mac without an `AIConsent` for that provider and destination.
- A local agent (Claude Code, Codex) that Annotate starts runs in a controlled context: a folder of its own, no tools, none of your agent setup. It still sends the text to its service, with your sign-in.
- Once a session is in Drive, Drive's sharing rules apply. Share the folder with care.

## Agents

An agent that reads a session folder, through the CLI or through Drive, sees everything in it: screenshots, transcript and video. Give an agent only the sessions it needs.

**Keep Away from AI Services** in the menu of a session marks it (the file `.annotate-no-ai.json` in its folder). Then Annotate sends its text to no AI provider, and the MCP server (`annotate mcp`) does not list it and does not open it for an agent. The mark does not stop an agent that reads the folder itself, and it does not change Drive sync.

## Consent

You record other people. Tell them before you start. Your employer or local law can require consent from every person in the call. This is your responsibility.

Annotate shows that it records: a coral dot and a timer in the menu bar. macOS also shows its own screen recording indicator. The other people in the call do not see these.

## Status

This page describes the design. Capture is in review. Drive sync and the transcript are planned. This page changes when they ship.
