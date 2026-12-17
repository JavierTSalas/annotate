# Google Drive

**Planned.** The sync setting exists in `settings.json` (`sync_mode`). The upload is in progress.

Annotate always writes the session to your disk first. Sync starts after you stop. A network loss in the meeting loses nothing.

## Two modes

| Mode | Setup | How it works |
| --- | --- | --- |
| **Google sign-in** | Sign in once in the browser | Annotate uploads the session with the Drive API. It shows the progress. |
| **Drive folder** | Google Drive for desktop installed | Annotate copies the finished session into `My Drive/Annotate`. Google's app uploads it. |

Both give the same folder in Drive:

```text
My Drive/
  Annotate/
    2026-12-17T04-48-59Z weekly-sync/
      SESSION.md
      session.json
      moments/...
      recording_2026-12-17T04-49-00.120Z.mp4
      transcript.md
```

## Google sign-in

1. Onboarding offers **Connect Google Drive** when the build has a Google client. Later, open **Settings** › **Sessions**, choose **Google Drive (sign in)** and click **Connect…**.
2. Your browser opens. Sign in and allow access. The window continues by itself.
3. The CLI way: `annotate sync login`. The app and the CLI share one sign-in.

Annotate asks for the `drive.file` scope. It can see and change only the files that Annotate creates. It cannot read the rest of your Drive.

When a meeting calendar setting is on (**Settings** › **Meetings**), the sign-in from the app also asks for `calendar.events`. Annotate uses it for the meeting name, the invitees and the record link in the event.

The token is in your macOS Keychain.

Upload order: `SESSION.md` and the JSON files first, then the screenshots, then the recording. The transcript follows when it is ready.
So an agent can read the session in Drive before the video arrives.

The queue survives quit, sleep and network loss. An upload continues where it stopped.

### Administrators

Google sign-in needs an OAuth client for a desktop app:

- An **Internal** client in your Google Workspace organization, or a published **External** client.
- A client in **Testing** status does not work for long. Its tokens expire after 7 days.
- Set the client id in `settings.json` or in the `ANNOTATE_GOOGLE_CLIENT_ID` environment variable. The repository holds no client id.

## Drive folder

Use this mode when you have no OAuth client.

1. Install Google Drive for desktop and sign in.
2. Onboarding offers **Use Drive Folder**. Later, open **Settings** › **Sessions** and choose **Google Drive for desktop folder**.

Annotate finds `~/Library/CloudStorage/GoogleDrive-*/My Drive`. It never records into that folder. It copies the session after stop.

## CLI

```sh
annotate sync login
annotate sync status
annotate sync now "~/Movies/Annotate/<session>"
annotate sync logout
```

All four are **planned**.
