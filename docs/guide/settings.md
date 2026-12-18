# Settings

**Available.** The Settings window, the settings file and `annotate settings` change the same values. A change takes effect without a restart.

## The Settings window

Click the Annotate icon in the menu bar. Select **Settings** › **Settings…**, or press ⌘, while the menu is open.

| Tab | What it holds |
| --- | --- |
| **General** | Hotkey, hold time, ink expiry, ink color and width, **Show again** for onboarding |
| **Recording** | Audio sources, video size and frame rate, moment pause, screen context, transcript |
| **Meetings** | What happens when a call starts, and what happens when it ends |
| **Sessions** | The sessions folder and Google Drive sync |
| **Permissions** | Screen Recording, Microphone, System Audio Recording, and web page access for each browser |

To change the hotkey, click the key caps in **General** and press the new shortcut. Annotate saves it at once. It tells you when another app uses the shortcut.

### Permissions

macOS does not tell an app if **System Audio Recording** is on. Without it, the recording has silence in place of the call. So Annotate listens for a sound that you play. Annotate plays no sound itself:

1. Click **Check** in the System Audio Recording row. macOS asks the first time.
2. Play any sound, for example a video. The row changes to **Allowed** when Annotate hears your Mac.
3. No change? Click **Open Settings**. Turn on Annotate under **System Audio Recording Only** in **Screen & System Audio Recording**.

The CLI opens the same pane: `annotate permissions open system-audio`.

**Annotate is not in a list?** The small Annotate panel beside System Settings helps:

- Drag the Annotate icon from the panel into the list.
- Or click **+** under the list. A file window opens at Applications. Click **Copy Path** in the panel. In the file window press ⇧⌘G, then ⌘V, then Return.
- Or click **Install in Applications**. Annotate copies itself into Applications and starts again from there. Then **+** shows it.

Use the top list, **Screen & System Audio Recording**. It is for the screen and the sound. Use **System Audio Recording Only** only when Annotate still hears no sound.

### Meetings

- **When a call starts**: do nothing, offer to record, or record automatically.
- **Read the calendar for title and invitees**: the session takes the name of the meeting.
- **Share the session folder with**: nobody, invitees in your domain, or all invitees. Invitees get view access. Drive sends no email.
- **Add the record link to the calendar event**: invitees find the recording in the event.

The last two need **Google Drive (sign in)** in the **Sessions** tab.

### Sessions

- **Off**: sessions stay on this Mac.
- **Google Drive (sign in)**: click **Connect…**. Your browser opens. Sign in and allow access. The row then shows your address and **Sign Out**.
- **Google Drive for desktop folder**: Annotate copies each finished session into `My Drive/Annotate`.
- **Storage on this Mac**: how long a session stays whole on this Mac, and if older recordings move to Drive. A file leaves this Mac only after Drive has a verified copy.

See [Google Drive](drive.md).

## The file

All settings are in one JSON file:

```text
~/Library/Application Support/Annotate/settings.json
```

The app, the CLI and the tests read the same file. Keys use snake_case. A key that is not in the file takes its default. The app reloads the file when the CLI changes it.

| Key | Default | Meaning |
| --- | --- | --- |
| `expiry_seconds` | `60` | Seconds from the last stroke to the fade, 0 to 3600. `0` means never. |
| `moment_gap_ms` | `2500` | Pause that closes a moment, 250 to 30000 ms |
| `hotkey` | `ctrl+opt+a` | The hotkey chord |
| `wheel_hold_ms` | `180` | Hold time that opens the wheel, 100 to 600 ms |
| `ink_color` | `#FF5B45` | Ink color, `#RRGGBB` |
| `ink_width` | `4` | Ink width, 1 to 24. 4 is the standard stroke, which grows with the height of the display |
| `record_system_audio` | `true` | Record the sound of the Mac |
| `record_microphone` | `true` | Record your microphone |
| `record_screen_context` | `true` | Save the front app, window title and browser address with each moment |
| `max_long_edge_px` | `2560` | Video long edge cap: 1280, 1920, 2560 or 3840 px |
| `frames_per_second` | `30` | Video frame rate: 15, 24, 30 or 60 |
| `sessions_root` | `~/Movies/Annotate` | The folder for sessions |
| `sync_mode` | `off` | `off`, `google_sign_in` or `drive_folder` |
| `storage_keep_days` | `30` | Days a session stays whole on this Mac, 1 to 3650. Older big files can live only in Drive. |
| `storage_auto_offload` | `true` | Move big files of old sessions to Drive after a verified sync |
| `meeting_recording` | `offer` | When a call starts: `off`, `offer` or `auto` |
| `meeting_calendar_lookup` | `true` | Read the calendar for the meeting title and invitees |
| `meeting_share_with` | `all_invitees` | Share the session folder when a call ends: `nobody`, `same_domain` or `all_invitees` |
| `meeting_calendar_link` | `true` | Add the record link to the calendar event when a call ends |
| `transcript_locale` | system language | Transcript language, for example `en-US` |
| `transcribe_after_recording` | `true` | Start the transcript when you stop |
| `session_insights_model` | `device` | Smart search: who writes session names, summaries and keywords. `device` (the model of macOS, nothing leaves this Mac), `provider` (the `ai_provider`, only after your yes in the app) or `off`. Older values `haiku` and `sonnet` read as `provider` with Claude Code. |
| `ai_provider` | none | The AI provider of smart search: `claude_code`, `codex`, `openrouter` or `openai_compatible`. None is a default. Keys live in the Keychain, never here. |
| `ai_model` | `default` | The model of the provider, for example `haiku` or a model name of OpenRouter |
| `ai_endpoint` | none | The base URL of an OpenAI-compatible endpoint, for example `http://localhost:11434/v1`. On localhost nothing leaves the Mac. |
| `system_audio_heard` | `false` | Annotate heard the sound of this Mac, so System Audio Recording works. Annotate sets it; `false` makes it check again. |
| `onboarding_completed` | `false` | Set to `false` to see onboarding at the next start |
| `onboarding_step` | none | The onboarding step to resume after a restart |

Example:

```json
{
  "expiry_seconds": 30,
  "sessions_root": "~/Documents/Meetings",
  "sync_mode": "drive_folder"
}
```

## The CLI

```sh
annotate settings show
annotate settings show --explain
annotate settings get hotkey
annotate settings set expiry_seconds 30
annotate settings reset ink_color
annotate settings path
```

`annotate settings show --json` prints the file as JSON. An invalid value prints the reason and exits with 1; the file does not change.

```sh
annotate onboarding status
annotate onboarding reset
```

`annotate onboarding reset` shows onboarding at the next start.
