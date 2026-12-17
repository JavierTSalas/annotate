# Settings

**Available** as a file. The Settings window and `annotate settings` are **planned**.

All settings are in one JSON file:

```text
~/Library/Application Support/Annotate/settings.json
```

The app, the CLI and the tests read the same file. Keys use snake_case. A key that is not in the file takes its default.

| Key | Default | Meaning |
| --- | --- | --- |
| `expiry_seconds` | `60` | Seconds from your last action to the ink fade. `0` means never. |
| `moment_gap_ms` | `2500` | Pause that closes a moment, in ms. The minimum is 250. |
| `hotkey` | `ctrl+opt+a` | The hotkey |
| `wheel_hold_ms` | `180` | Hold time that opens the wheel, in ms |
| `ink_color` | `#FF5A36` | Ink color, `#RRGGBB` |
| `ink_width` | `4` | Ink width in points |
| `record_system_audio` | `true` | Record the call on track 1 |
| `record_microphone` | `true` | Record your microphone on track 2 |
| `max_long_edge_px` | `2560` | Largest video edge, in pixels |
| `frames_per_second` | `30` | Video frame rate |
| `sessions_root` | `~/Movies/Annotate` | The folder for sessions |
| `sync_mode` | `off` | `off`, `google_sign_in` or `drive_folder` |
| `transcript_locale` | system locale | Transcript language, for example `en-US` |
| `transcribe_after_recording` | `true` | Start the transcript when you stop |
| `onboarding_completed` | `false` | Set to `false` to see onboarding again |

Example:

```json
{
  "expiry_seconds": 30,
  "sessions_root": "~/Documents/Meetings",
  "sync_mode": "drive_folder"
}
```

The planned CLI:

```sh
annotate settings show
annotate settings set expiry_seconds 30
```

The design goal: every change takes effect without a restart.
