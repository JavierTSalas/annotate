# Drive sync

Annotate syncs each session folder to Google Drive. This page is for people and for agents.

## Drive

### Set up Google sign-in

No OAuth client is in the repository. Make one once:

1. In [Google Cloud console](https://console.cloud.google.com/), create a project.
2. Enable the **Google Drive API**.
3. Configure the **OAuth consent screen**. Select **Internal** (your Workspace organization).
4. Create an **OAuth client ID** of type **Desktop app**. Copy the client id and the client secret.
5. Give them to Annotate, then sign in:

```sh
annotate sync config --mode google --client-id ID --client-secret SECRET
annotate sync login
```

`sync login` opens the browser. After you allow access, the tokens go to the login Keychain.

Do not use a client in **Testing** status. Google expires its refresh tokens after 7 days.

### Scope

Annotate asks for `drive.file` only. It can see and change only the files that it creates. It cannot read your other Drive files.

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
annotate sync pull [--from PATH] [--to PATH] [--json]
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

## Share sessions with a teammate

Annotate has no server. Sessions go from your Mac to Drive, and from Drive to your teammate's Mac. Your teammate opens `SESSION.md` or `review.html` from their copy.

The `drive.file` scope decides which flows work:

| Flow | Works | Why |
| --- | --- | --- |
| Google mode, you share the `Annotate` folder that Annotate made | Yes | Annotate created the folder, so it can write into it. |
| Google mode, upload into a folder that someone else made | No | `drive.file` cannot write into a folder that Annotate did not create. |
| Drive-folder mode into any synced folder, shared ones too | Yes | Google Drive for desktop does the upload with your full Drive access. |
| Teammate pulls through Google Drive for desktop | Yes | Their Drive app downloads the files. Annotate reads them on disk. |
| Teammate pulls through the Drive API with `drive.file` | No | Their Annotate did not create your files, so it cannot see them. |

### Steps

You:

```sh
annotate sync share buddy@example.com              # Google mode: shares My Drive/Annotate as reader
```

In Drive-folder mode, share the folder in the Drive web page instead.

Your teammate:

1. Install Google Drive for desktop and sign in.
2. In Drive on the web, open **Shared with me**, right-click the `Annotate` folder, and select **Organize > Add shortcut**. Put the shortcut in **My Drive**.
3. Pull the sessions:

```sh
annotate sync config --folder "~/Library/CloudStorage/GoogleDrive-buddy@example.com/My Drive/Annotate"
annotate sync pull
```

`sync pull` copies each complete session that is new or changed into the local sessions folder (`~/Movies/Annotate` by default). A session is complete when `session.json` reads and its recordings exist. Sessions that are still uploading are skipped and come with the next pull. Pull never deletes and never writes to Drive.

## Environment variables

| Variable | Use |
| --- | --- |
| `ANNOTATE_GOOGLE_CLIENT_ID` | OAuth client id. Overrides the settings. |
| `ANNOTATE_GOOGLE_CLIENT_SECRET` | OAuth client secret. Overrides the settings. |
| `ANNOTATE_TOKEN_FILE` | Keep tokens in this file (mode 0600) instead of the Keychain. For CI and scripts. |
| `ANNOTATE_SUPPORT_DIR` | Use this folder instead of `~/Library/Application Support/Annotate` for settings and the queue. |
