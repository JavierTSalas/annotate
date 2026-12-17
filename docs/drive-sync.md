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
annotate sync config --client-id ID --client-secret SECRET
annotate sync login
```

`sync login` opens the browser. After you allow access, the tokens go to the login Keychain.

Do not use a client in **Testing** status. Google expires its refresh tokens after 7 days.

### Scope

Annotate asks for `drive.file` only. It can see and change only the files that it creates. It cannot read your other Drive files.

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
annotate sync config [--destination google|drive_folder] [--client-id ID] [--client-secret SECRET] [--drive-folder PATH] [--auto on|off]
annotate sync login
annotate sync logout
annotate sync status [--json]
annotate sync now [SESSION] [--destination google|drive_folder] [--json]
annotate sync retry [JOB]
```

- `sync now SESSION` adds the session to the queue and runs the queue. Without `SESSION`, it runs the jobs that are due.
- `sync status` shows the account, the destination and each job.
- `sync retry` runs failed jobs again. `JOB` limits it to one job.
- `sync logout` revokes the grant at Google and deletes the local tokens.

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

### Drive-folder fallback

Use this mode when you have no OAuth client. It needs Google Drive for desktop.

```sh
annotate sync config --destination drive_folder
```

Annotate finds `~/Library/CloudStorage/GoogleDrive-*/My Drive`. To choose another folder:

```sh
annotate sync config --destination drive_folder --drive-folder "PATH/My Drive"
```

Annotate copies the finished session into `My Drive/Annotate/<session id>/`. Google's app uploads it. Annotate shows no upload progress in this mode.

## Environment variables

| Variable | Use |
| --- | --- |
| `ANNOTATE_GOOGLE_CLIENT_ID` | OAuth client id. Overrides the settings. |
| `ANNOTATE_GOOGLE_CLIENT_SECRET` | OAuth client secret. Overrides the settings. |
| `ANNOTATE_TOKEN_FILE` | Keep tokens in this file (mode 0600) instead of the Keychain. For CI and scripts. |
| `ANNOTATE_SUPPORT_DIR` | Use this folder instead of `~/Library/Application Support/Annotate` for settings and the queue. |
