# Meetings

Annotate finds a meeting call on the Mac, offers to record it, and stores
the meeting facts in the session: provider, title, meeting code, join link
and the calendar invitees. Google Meet is the first provider. The design is
generic, so Zoom, Teams or another app is one new file.

Out of scope: a bot that joins the call, keyword listening, live captions,
names of the remote speakers in the transcript.

## How a call is found

| Signal | Source on macOS | Permission |
| --- | --- | --- |
| Window titles of browsers and meeting apps | `CGWindowListCopyWindowInfo` | Screen Recording (Annotate has it already) |
| Processes that record from a microphone | Core Audio process list (macOS 14+) | None |

No browser extension, no Apple Events, no network.

Rules (`MeetingDetector`, tested in `Tests/AnnotateCoreTests/MeetingTests.swift`):

- A **call starts** when a provider matches a window, and the app of that
  window records the microphone, for 3 s. A browser title with a media note
  ("Microphone recording") also counts. A Meet lobby with the microphone
  off is not a call.
- A **call stays** while its app still records the microphone, or its window
  title says that it records. A switch to another tab keeps the call. The
  Meet page can keep its code after "Leave call", so the page alone does not
  keep the call.
- A **call ends** when neither is true for 15 s.
- A browser records in a helper process. `BrowserCatalog` maps each browser
  to its audio processes, for example Safari to `com.apple.WebKit`.

## Google Meet

`GoogleMeetProvider` reads:

- the address `https://meet.google.com/abc-defg-hij`, when a source gives it;
- the window title `Meet - abc-defg-hij` or `Meet - <event title>`, with the
  browser name, the profile name and media notes removed. Chrome, Edge,
  Arc, Brave, Safari, Firefox and installed Meet web apps are covered.

The Meet home page (`Google Meet`, `/landing`) is not a call.

## Title and invitees

After a call starts, Annotate reads the primary Google Calendar around that
time and takes the event whose conference link has the same meeting code.
Without a code, the event title must equal the window title. The event gives
the title, the scheduled times and the invitees. Meeting rooms are left out.

- Scope: `https://www.googleapis.com/auth/calendar.events.readonly`, added to
  the Google sign-in of Drive sync (incremental consent).
- Invitees are not attendance: a person may not have joined.
- The Meet REST API is not used. It lists only calls that you organized,
  and only after they end.

## What the app does

`MeetingAdvisor` maps each event to actions. `AnnotateSettings.meetingRecording`:

| Setting | Call starts | Call ends |
| --- | --- | --- |
| `off` | nothing | nothing |
| `offer` (default) | "Record <title>?" | "Stop recording?" if the recording began from the offer |
| `auto` | start recording | stop, if the recording began for this call |

A recording that the person started by hand is never stopped for them.
`AnnotateSettings.meetingCalendarLookup` (default on) turns the calendar
lookup on or off.

The session title is the meeting title, so the folder name carries it:
`2026-12-17T10-00-00Z weekly-sync`.

## Handoff at the end of a call

When a call ends and its session is in Drive, the app:

1. Shares the session folder with the invitees. `AnnotateSettings.meetingShareWith`:
   `all_invitees` (default), `same_domain` or `nobody`. Never the person who
   records, never a room. With a public mail domain (gmail.com and the
   like), `same_domain` shares with nobody. `MeetingHandoff.shareTargets`.
2. Adds a short block to the calendar event description, at once, before
   the upload ends (`meetingCalendarLink`, default on). It says that the
   call was recorded, gives the folder link, says that the video and the
   transcript arrive soon, and tells an agent to read `SESSION.md`. It holds
   nothing of what was said. A second run replaces the block. Guests get
   no email (`sendUpdates=none`). `GoogleCalendarLinkPublisher`.

The calendar change needs the scope `calendar.events` instead of
`calendar.events.readonly`. Google shows the change to every guest only
when the person who records organizes the event, or guests can change it.

## In the app

`Sources/AnnotateApp/Meetings/MeetingCoordinator.swift` runs the monitor
when `meetingRecording` is not `off`, and carries out the advisor actions.
The record offer is a small panel at the top right. It does not take focus
from the call, it is not visible in a screen share or in the recording, and
it closes after 30 s. When the calendar title arrives, the open offer shows
it. After a stop from the coordinator, it runs the handoff.
`MeetingCoordinator.install()` must run before launch (AppDelegate).

Each decision writes one log line: offer shown, offer accepted, auto record
or stop, calendar lookup result or the reason it was skipped, handoff steps
or the reason they were skipped. Read them with:

```sh
log show --predicate 'subsystem == "com.annotate.app" AND category == "meetings"' --last 1h
```

A stop from the coordinator writes `reason` (`meeting_offer` or
`meeting_auto`) on `recording_stopped` and `session_ended` in
`events.jsonl`. Other stops set `SessionStore.stopReason` (`bar`, `menu`,
`quit`) before they stop.

To grant the Calendar scope: sign in to Google in Settings > Sync, then
Sessions > Calendar > Connect Google Calendar.

## Session format

`session.json` has an optional `meeting` object. `events.jsonl` has a
`meeting` event each time the facts change, so `sessions rebuild` restores
them. `SESSION.md` shows a `Meeting:` line and an `Invitees:` line.

```json
"meeting": {
  "provider": "google_meet",
  "provider_name": "Google Meet",
  "title": "Weekly sync",
  "code": "abc-defg-hij",
  "url": "https://meet.google.com/abc-defg-hij",
  "app": "com.google.Chrome",
  "started_at": "2026-12-17T10:00:02.000Z",
  "ended_at": "2026-12-17T10:31:40.000Z",
  "calendar_event_id": "evt1",
  "scheduled_start": "2026-12-17T10:00:00.000Z",
  "scheduled_end": "2026-12-17T10:30:00.000Z",
  "participants": [
    {"name": "Ana", "email": "ana@example.com", "source": "calendar", "organizer": true, "response": "accepted"}
  ]
}
```

## Add a provider

1. Write a type that conforms to `MeetingProvider` in
   `Sources/AnnotateCore/Meeting/`: an id, a display name, the bundle ids of
   its native app, `match(_:)` for a window or tab, and
   `meetingCode(inText:)` for the calendar match.
2. Add it to `MeetingProviders.all`.
3. Add title and address cases to the tests.

The detector, the advisor, the calendar match, the session format and the
meeting audio track do not change.

## Seams

| Seam | Provided by | Used by |
| --- | --- | --- |
| `MeetingSignalSource` | AnnotateMeetings (`SystemMeetingSignalSource`) | `MeetingMonitor` |
| `MeetingMonitor.events()` | AnnotateCore | App: passes each event to `MeetingAdvisor` |
| `MeetingEnriching` | AnnotateCore (`GoogleCalendarEnricher`) with a token from Drive sign-in | App |
| `SessionStore.setMeeting` / `attachMeeting` | AnnotateCore | App |
| `AnnotateMeetings.meetingAudioApps(for:)` | AnnotateMeetings | Capture: `RecordingSettings.meetingApps`, so track 4 holds only the call |

## CLI

```text
annotate meetings providers
annotate meetings parse --title "Meet - abc-defg-hij - Google Chrome"
annotate meetings detect [--json]          macOS: one read of this Mac
annotate meetings watch [--seconds N]      macOS: one JSON line for each event
annotate meetings replay FILE [--policy offer|auto|off]
annotate meetings calendar --code abc-defg-hij [--at TIME]
```

`calendar` reads a token from `ANNOTATE_GOOGLE_ACCESS_TOKEN` until the Drive
sign-in grants the calendar scope.
