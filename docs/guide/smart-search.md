# Smart search and AI providers

Smart search writes a name, a one-line summary, topics, tags, keywords, follow-ups and chapters for
each session, so that search finds a session by what was said. It is on by default, with the
language model of macOS: nothing leaves the Mac.

## Providers

You can let an AI provider write instead. Annotate prefers none of them, and lists them in the
same words, side by side (Settings › Smart search, and the onboarding step "Make it searchable"):

| Provider | How it runs | Where the text goes |
| --- | --- | --- |
| Claude Code | `claude -p` on this Mac, with your sign-in, in Annotate's controlled context | Anthropic |
| Codex | `codex exec` on this Mac, with your sign-in, in Annotate's controlled context | OpenAI |
| OpenRouter | HTTPS, with your key from the Keychain. Only upstream providers that keep no data (`zdr`, `data_collection: deny`) | OpenRouter and the maker of the model |
| OpenAI-compatible endpoint | HTTPS or HTTP to the URL that you give (Ollama, LM Studio, a server of your team) | That host. On `localhost` nothing leaves the Mac. |

## No text leaves the Mac without your yes

- A provider that leaves the Mac turns on only with a yes given on a sheet (or on the onboarding
  step) that says what goes (words, names, window titles, text on the screen), where it goes, and
  what never goes (audio, video, screenshots). "New sessions only" is the default.
- A setting of an older version (`haiku` or `sonnet`) becomes Claude Code with that model. Its old yes
  does not carry over: nothing goes out before a new yes.
- Another provider or another endpoint needs a new yes.
- Back to "On this Mac" or "Off", from any screen or from `annotate settings set`, takes the yes back
  and stops the run under way at once. A local agent that ignores the stop is ended after one second.
- A session marked "Keep Away from AI Services" never goes to a provider that leaves the Mac.
- "Test" in Settings sends one fixed sentence and no text of a session.

## The controlled context of a local agent

Claude Code and Codex run in a folder of their own under Annotate's support folder (mode 0700, removed
after the run), get the prompt on standard input, a short list of environment values, and flags that
keep out your tools, servers (MCP), hooks, plugins, skills, memory, instruction files and session
history. Annotate reads the agent's event stream and stops the run at the first tool, server, skill or
hook. An agent that does not know one of the isolation flags is not run in a plain way: Annotate says
"Update Claude Code" (or Codex).

## One structured path

Every provider gets the same request: one tool (`submit_session_index`) with a strict JSON Schema,
forced where the provider allows it. The answer passes three checks: JSON, the schema, and the rules of
the job (a chapter starts at a line that exists; a keyword that the session does not hold is dropped).
A failed check goes back to the model with the errors (two repair turns at most). Too many requests, a
busy server (`Retry-After` is honoured) or a lost connection run again after a growing wait inside a
time budget. An answer cut at the token limit is asked again with twice the room. Nothing half-valid is
saved.

## Command line

```sh
annotate sessions insights --all                                   # the setting (device by default)
annotate sessions insights <folder> --provider codex --send-text   # Codex, yes for this run
ANNOTATE_AI_KEY=… annotate sessions insights <folder> --provider openrouter --ai-model <model> --send-text
annotate sessions insights <folder> --provider openai_compatible --endpoint http://localhost:11434/v1 --ai-model llama3.2
annotate sessions insights <folder> --dry-run                      # print the prompt; send nothing
```
