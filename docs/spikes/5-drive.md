# Spike 5: Drive

**Status:** desk research done. Code and mock tests done. Measurements on a real Mac and a real Google account are PENDING. They need an OAuth client from the person.

## Question

Does the `drive.file` scope allow folder create, folder list, and a resumable 1 GB upload? Does the upload resume after a network loss? Can the Drive connector see the folder? Does Markdown with images convert to a Google Doc?

**Pass when:** the upload resumes after a network loss, and the folder is visible to the Drive connector.

## Method

### Desk research (done)

- [OAuth 2.0 for desktop apps](https://developers.google.com/identity/protocols/oauth2/native-app): system browser, loopback redirect to `http://127.0.0.1:PORT`, any port, PKCE with S256.
- A forum report says that Google's token endpoint asks for `client_secret` for Desktop clients, also with PKCE: [discussion](https://discuss.google.dev/t/desktop-oauth-pkce-exchange-returns-invalid-request-after-successful-loopback-callback-with-no-client-secret/390526). The documentation calls it optional. The code sends the secret when it is set.
- `drive.file` gives access only to files that the app creates or that the person opens with it. Google classes it as non-sensitive.
- Resumable upload: `POST .../upload/drive/v3/files?uploadType=resumable` returns a session URL. Each `PUT` sends a chunk with `Content-Range`. `308` with a `Range` header gives the confirmed bytes. `PUT` with `Content-Range: bytes */TOTAL` asks for the status. A session lasts one week.
- Drive imports `text/markdown` into Google Docs since 2024.

### Mock tests (done)

`Tests/AnnotateDriveTests` runs the client against a `URLProtocol` mock. It covers sign-in, token refresh, folder create, chunked upload, a network loss in the middle of a file, and resume from a saved session URL.

### Real account (PENDING)

Run these in `/Users/jsalas/Projects/annotate`:

```sh
annotate sync config --client-id ID --client-secret SECRET
annotate sync login
annotate sync now "Examples/2026-12-17T04-48-59Z weekly-sync"
annotate sync status --json
```

Network loss: start `annotate sync now SESSION` on a session with a 1 GB recording. Turn Wi-Fi off for 30 s. Turn it on. The upload must continue from the confirmed byte, not from 0.

Connector check: ask Claude with the Google Drive connector to list `My Drive/Annotate`.

## Result

Live run on the person's Mac, 2026-12-17, base d4de340, External client in production (unverified).

- Sign-in (`annotate sync login`): done in under 30 s. No Keychain prompt blocked a command.
- Folder create with `drive.file`: PASS. The `Annotate` root folder is made once and its id is kept in `drive.json`.
- Upload (`annotate sync now`): PASS. A synthetic session with a 50 MB recording (52,428,800 bytes) and 12 files uploaded in 28.7 s (about 1.7 MB/s). Progress came in 8 MiB steps. `sync status` showed state done with the folder link.
- Pull (`annotate sync pull --via api`): PASS. 12 files in 30.6 s. `sessions verify` on the pulled copy: OK, 0 warnings. The pulled recording is byte-identical (`cmp`).
- 1 GB upload (1,073,741,824 bytes): PASS, 0 to 100 %, exit 0.
- Resume after process kill: PASS. `kill -9` on `annotate sync now` at 30 % of a 1 GB upload. The next `sync now` started at 30 % (it asked Drive for the confirmed bytes) and finished, exit 0, state done.
- Resume after network loss (Wi-Fi off): NOT RUN on the Mac, because Wi-Fi off also cuts the person off from Claude. Mock tests cover the offline path (`GoogleDriveRunnerTests`).

## Decision

- Scope: `drive.file` only.
- Sign-in: system browser, loopback receiver on 127.0.0.1 port 0, PKCE S256, `access_type=offline`. Send `client_secret` when the settings have one.
- Tokens in the login Keychain.
- Upload: 8 MiB chunks, resumable. Save the session URL in the sync queue. After an error, ask Drive for the confirmed bytes, then continue.
- Markdown to Google Doc: not in v1. `SESSION.md` stays a plain file, so agents read it raw.

## Open risks

- **Client status.** Resolved: the client is External and in production, unverified. Each user sees Google's "unverified app" screen once. Google caps it at 100 users over the project's life. Verification is needed before wider release.
- **Keychain prompts.** An unsigned `annotate` binary gets a new identity at each rebuild. macOS can then ask for access to the Keychain item. A signed build removes the prompt. CI and scripts can set `ANNOTATE_TOKEN_FILE`.
- **No client in the repo.** The person must create the OAuth client and give its id and secret.
