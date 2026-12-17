# Drive sync

Annotate syncs each session folder to Google Drive. This page is for people and for agents.

## Drive

### Set up Google sign-in

No OAuth client is in the repository. One person makes it once:

1. In [Google Cloud console](https://console.cloud.google.com/), create a project.
2. Enable the **Google Drive API**.
3. Configure the **OAuth consent screen** (Google Auth Platform):
   - Audience: **External**, so that personal Google accounts can sign in.
   - Data access: add the scopes `.../auth/drive.file` and `.../auth/drive.readonly`.
   - Publishing status: select **Publish app** to go **In production**. Do not stay in **Testing**: Google expires the refresh tokens of a Testing client after 7 days.
4. Create an **OAuth client ID** of type **Desktop app**. Copy the client id and the client secret.
5. Give them to Annotate, then sign in:

```sh
annotate sync config --mode google --client-id ID --client-secret SECRET
annotate sync login
```

`sync login` opens the browser. The app is not verified by Google, so the consent page shows **Google hasn't verified this app** one time. Select **Advanced**, then **Go to Annotate (unsafe)**, then allow access. The tokens go to the login Keychain.

A release build can carry the client in its `Info.plist` with the keys `AnnotateGoogleClientID` and `AnnotateGoogleClientSecret`. Then a teammate only runs `annotate sync login`. The client secret of a Desktop app is not confidential; PKCE protects the sign-in.

### Scope

Annotate asks for two scopes:

| Scope | Use | Google class |
| --- | --- | --- |
| `drive.file` | Create the `Annotate` folder and upload sessions into it. Annotate can change only files that it created. | Non-sensitive |
| `drive.readonly` | Read sessions that a teammate shared. Annotate never changes them. | Restricted |

Each sign-in asks only for what it needs (incremental authorization). `annotate sync login` asks for `drive.file` only, so the person who records never grants read access to their whole Drive. The first `annotate sync pull` adds `drive.readonly`.

The meeting calendar settings (`meetingCalendarLookup`, `meetingCalendarLink`) add `calendar.events` the same way, only when one of them is on: call `GoogleAuth.signIn(open:extraScopes: [GoogleOAuth.calendarScope])`, then `GoogleAuth.validAccessToken(requiring: GoogleOAuth.calendarScope)`. `OAuthTokens.canReadCalendar` and `canWriteCalendar` tell what is granted. Google classes this scope as sensitive.

After a call, the app can hand the session to the invitees: `DriveClient.sessionFolder(sessionId:root:)` gives the folder link before the upload ends, and `DriveClient.share(folderId:emails:role:sendNotificationEmail:)` shares it (reader, no Google email by default). `SyncJob.driveFolderLink` gives the link once the sync has made the folder.

An unverified client with a restricted scope works for up to 100 users and shows the warning above. That fits a person and a few teammates. Workspace or enterprise use later needs Google verification of the client, or an Internal client in that organization.

Annotate creates `My Drive/Annotate` once and keeps its id in `drive.json`. Every later sync reuses that folder, so you share it one time. If you delete it, the next sync makes a new one.

### Folder layout in Drive

```text
My Drive/
  Annotate/
    2026-12-17T04-48-59Z weekly-sync/
      SESSION.md
      session.json
      ...
      moments/
      recording_2026-12-17T04-49-00.120Z.mp4
```

The Drive folder has the same files as the local session folder.

### Upload order

1. `SESSION.md`, then the other text files (`*.json`, `*.jsonl`, `*.md`).
2. Screenshots in `moments/`.
3. Recordings.

An agent can read the session before the recording arrives. When a file changes, for example `SESSION.md` after transcription, the next sync uploads it again and replaces the old version.

Uploads are resumable. After a network loss, Annotate asks Drive how many bytes arrived and goes on from there. A quit or a sleep does not restart a large upload.

### Commands

```sh
annotate sync config [--mode off|google|drive-folder] [--client-id ID] [--client-secret SECRET] [--folder PATH] [--json]
annotate sync login
annotate sync logout
annotate sync status [--json]
annotate sync now [SESSION] [--destination google|drive-folder] [--json]
annotate sync retry [JOB]
annotate sync share EMAIL [--role reader|commenter|writer] [--no-email]
annotate sync pull [--folder-id ID]... [--no-recordings] [--via api|drive-folder] [--from PATH] [--to PATH] [--json]
annotate sync open SESSION [--print]
```

- `sync config --mode` sets `sync_mode` in `settings.json`. The app reads the same value.
- `sync now SESSION` adds the session to the queue and runs the queue. Without `SESSION`, it runs the jobs that are due. Exit code 1 when a job does not finish.
- `sync status` shows the account, the mode and each job.
- `sync retry` queues failed and waiting jobs again. `JOB` limits it to one job.
- `sync logout` revokes the grant at Google and deletes the local tokens.
- `sync share` and `sync pull`: see "Share sessions with a teammate".

### Sync queue

The queue survives quit, sleep and network loss. It is in:

```text
~/Library/Application Support/Annotate/sync-queue.json
```

Each job is one session and one destination. Its states:

| State | Meaning |
| --- | --- |
| `queued` | Ready to run |
| `running` | Runs now. After a relaunch it goes back to `queued`. |
| `retrying` | A transient error. It runs again at `retry_at`. The delay doubles from 5 s up to 15 min. |
| `waiting_for_network` | No network. It runs when the network is back. |
| `waiting_for_sign_in` | The sign-in ended. It runs after `annotate sync login`. |
| `done` | All files are at the destination |
| `failed` | Stopped. Run `annotate sync retry`. |

### Drive-folder mode

Use this mode when you have no OAuth client. It needs Google Drive for desktop.

```sh
annotate sync config --mode drive-folder
```

Annotate finds `~/Library/CloudStorage/GoogleDrive-*/My Drive` and copies each finished session into `My Drive/Annotate/<session id>/`. To use another synced folder, for example a shared one:

```sh
annotate sync config --mode drive-folder --folder "~/Library/CloudStorage/GoogleDrive-me@example.com/My Drive/Team sessions"
```

Each file is copied to a hidden temporary name and then renamed, so Google's app never uploads half a file. Google's app does the upload. Annotate shows no upload progress in this mode.

## Keychain access

The Google sign-in is one generic password item in the login Keychain. That keychain gives access to the program that created the item. Another program, or a rebuild of the same program with a new signature, needs your OK in a macOS dialog. Before this fix, a sync waited for that dialog with no sign, and `annotate sync status` hung.

No query flag stops that dialog. `kSecUseAuthenticationUIFail` and the old `SecKeychainSetUserInteractionAllowed(false)` cover the unlock dialog only ([Apple docs](https://developer.apple.com/documentation/security/seckeychainsetuserinteractionallowed(_:))). A test on the Mac confirmed it: an ad hoc CLI that asked for the secret with the no-UI flag still raised the dialog. Reading attributes (`kSecReturnAttributes`, no data) needs no OK.

Now:

- The item carries its writer's tag in `kSecAttrGeneric`: `teamid:<Team ID>;id:<signing identifier>` for a program with a team signature, nothing for an ad hoc build. The access list names the program that made the item, so the tag names the program, not only the team.
- A sync and `annotate sync status` first read attributes only. They read the secret only when the tag equals this program's own signature (team and identifier). Otherwise the job goes to `waiting_for_keychain`, the log says so, and nothing shows a dialog. Each query has a 1.2 s limit, so `status` stays under 3 s.
- The app owns the item. When a session waits for Keychain access, the app explains why, then macOS asks for your login password. Choose **Always Allow**. The app adds the item again with its tag. Every rebuild of the app with the same team and identifier reads it without a dialog. The CLI, even inside the signed app, has its own identifier, so it asks the app.
- While the app runs, `annotate sync status`, `annotate sync now` and `annotate sync unlock` go through the control socket (command `sync`). `status --json` shows `"source": "app"` and `"keychain": "ok" | "needs_access" | "none"`.
- Without the app, an ad hoc CLI never reads the secret by itself: `status` says to start Annotate, and `now` leaves jobs in `waiting_for_keychain`. Only `annotate sync unlock` asks macOS, for that run only, then syncs the waiting jobs.
- An item from an older build has no tag. After the update, syncing waits in `waiting_for_keychain` until you allow access once in the app. This is expected, not a fault.

| State | Meaning | Fix |
| --- | --- | --- |
| `waiting_for_keychain` | Reading the sign-in needs your OK. | Open Annotate and choose Continue, or run `annotate sync unlock`. |

### Data protection keychain (not used yet)

The data protection keychain with a shared access group would remove the dialog for good. It needs the `keychain-access-groups` entitlement, and on macOS that entitlement must be authorized by a provisioning profile. A plain command-line tool cannot carry a profile, so the CLI must live inside an app-like bundle (for example `Annotate.app/Contents/Helpers/annotate.app`), with `/usr/local/bin/annotate` as a symlink to its executable. Sources: [TN3137: On Mac keychain APIs and implementations](https://developer.apple.com/documentation/technotes/tn3137-on-mac-keychains), [Apple forums thread 836816](https://developer.apple.com/forums/thread/836816). That change belongs to packaging; until then the app owns the item and the CLI asks the app.

## Share sessions with a teammate

Annotate has no server. Sessions go from your Mac to your Drive, and from your Drive to your teammate's Mac. Your teammate needs only Annotate and a Google account; a personal account is fine. No Google Drive for desktop.

### One-time setup

You:

```sh
annotate sync share buddy@example.com        # shares My Drive/Annotate, as reader by default
```

Your teammate:

```sh
annotate sync login                          # once, with any Google account
```

### Every time

Your teammate:

```sh
annotate sync pull                           # all Annotate folders shared with this account
annotate sync pull --no-recordings           # text and screenshots only; recordings stay in Drive
annotate sync open "~/Movies/Annotate/2026-12-17T04-48-59Z weekly-sync"
```

- `sync pull` downloads `SESSION.md` and the other text first, then screenshots, then recordings. An agent can read a session before its recording arrives.
- Only new and changed files download. A hidden `.annotate-pull.json` in each local session keeps the Drive checksum of each file.
- Downloads go in 8 MiB ranges to a hidden partial file. After a network loss or a quit, the next pull continues from the bytes that arrived.
- Folders without `session.json` are still uploading. They are skipped and come with the next pull.
- With `--no-recordings`, `.annotate-remote.json` keeps the Drive link of each recording. `sync open` opens the local recording when it exists, else the Drive link, which streams in the browser at once.
- `--folder-id ID` pulls one Drive folder instead of all shared ones. `--to PATH` chooses the local folder.
- Pull never deletes and never writes to Drive.

### Which flows work

| Flow | Works | Why |
| --- | --- | --- |
| You share the `Annotate` folder that Annotate made (`sync share`) | Yes | Annotate created the folder, so `drive.file` can share it and write into it. |
| Upload into a folder that someone else made | No | `drive.file` cannot write into a folder that Annotate did not create. Use Drive-folder mode for that. |
| Teammate pulls through the Drive API (`sync pull`) | Yes | `drive.readonly` reads files that others shared. |
| Teammate pulls through Google Drive for desktop (`sync pull --via drive-folder`) | Yes | Their Drive app downloads the files. Annotate copies them from disk. |

### Alternative: Drive for desktop

If your teammate uses Google Drive for desktop, they can add the shared folder to My Drive (in Drive on the web: **Shared with me**, right-click **Annotate**, **Organize > Add shortcut**) and pull from disk:

```sh
annotate sync pull --via drive-folder --from "~/Library/CloudStorage/GoogleDrive-buddy@example.com/My Drive/Annotate"
```

## Environment variables

| Variable | Use |
| --- | --- |
| `ANNOTATE_GOOGLE_CLIENT_ID` | OAuth client id. Overrides the settings. |
| `ANNOTATE_GOOGLE_CLIENT_SECRET` | OAuth client secret. Overrides the settings. |
| `ANNOTATE_TOKEN_FILE` | Keep tokens in this file (mode 0600) instead of the Keychain. For CI and scripts. |
| `ANNOTATE_SUPPORT_DIR` | Use this folder instead of `~/Library/Application Support/Annotate` for settings and the queue. |

## Local storage

Sessions of the last 30 days (setting `storage_keep_days`) stay whole on the Mac. `storage_auto_offload` (default true) lets the app offload old sessions after each sync. In older sessions, recordings and files of 20 MB or more can leave the Mac after a verified sync, and come back on demand.

- A file leaves only when its sync job is done and the local fingerprint matches the synced one. In Google mode, Drive's MD5 and size must match the local file. In Drive-folder mode, the copy must exist with the same size.
- `.annotate-offloaded.json` (hidden, never uploaded) lists the files that live only at the destination. `annotate sessions verify` counts them as present.
- A fetch downloads the file again (resumable), checks the MD5, and restores the old modification time, so the next sync does not upload it again.
- The Drive viewer link plays an offloaded recording without a download.

```
annotate storage status [--json]            local, Drive-only and reclaimable space per session
annotate storage offload [SESSION] [--file PATH] [--force]
annotate storage fetch SESSION [--file PATH]
```

The app uses `StorageManager(sync: DriveSync)`: `report()`, `offload(session:paths:force:)`, `autoOffload()`, `fetch(session:paths:progress:)`, `streamLink(session:path:)`. The policy is `StoragePolicy(keepDays: 30, minFileBytes: 20 MiB, autoOffload: true)`.
