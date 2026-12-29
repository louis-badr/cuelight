# Antigravity hooks

Cuelight uses Antigravity's global lifecycle hooks in `~/.gemini/config/hooks.json`, shared across the VS Code extension, Antigravity CLI, Antigravity IDE, and Antigravity App. Cuelight owns only the top-level `"cuelight"` key in that file; all other named hooks are preserved.

## State mapping

The hook receives a camelCase JSON payload on stdin and writes `~/.cuelight/sessions/antigravity-<conversationId>.json`.

| Event | New state |
|---|---|
| `SessionStart` | `idle` |
| `PreInvocation` | `working` |
| `PreToolUse` (`matcher: "ask_question\|ask_permission"`) | `waiting` |
| `PostToolUse` (`matcher: "ask_question\|ask_permission"`) | `working` |
| `Stop` | `done` (stays `working` when `fullyIdle` is `false` and `terminationReason` is not `USER_CANCELED`); `idle` instead of `done` for a subagent |

`PreToolUse` and `PostToolUse` use grouped `{ "matcher": "...", "hooks": [...] }` entries, while `SessionStart`, `PreInvocation`, and `Stop` use flat handler arrays directly under the event key.

## Input and output contract

Because Antigravity payloads differ from Claude Code and Codex, `Cuelight hook antigravity <event>` normalizes the input into the shared session schema:

- `conversationId` → `session_id`
- `cwd` (falling back to `workspacePaths[0]` when `cwd` is missing or empty, with trailing `/` trimmed except for `"/"`) → `cwd`
- `rootConversationId`: differs from `conversationId` in a subagent, equal to it in a main conversation (checked with `agy -p`); only used to choose the state
- `hookEventName` (falling back to the CLI `<event>` argument) → `hook_event_name`

Unlike Claude Code and Codex hooks (which must stay silent on stdout), Antigravity hooks must return a JSON object on stdout and always exit with code 0:

- `PreToolUse`: `{"decision":"allow"}`
- All other events: `{}`

The installed command includes a shell fallback so Antigravity still receives valid JSON if the app was deleted:

```sh
~/.cuelight/bin/cuelight hook antigravity <event> 2>/dev/null || printf '{}\n'
```

(`printf '{"decision":"allow"}\n'` for `PreToolUse`).

## Waiting for an approval

No hook tells that Antigravity is asking to approve a command or an edit: `PreToolUse` runs before the prompt, whether there will be one or not. The app reads it from Antigravity's own database instead, `~/.gemini/<antigravity | antigravity-ide | antigravity-cli>/conversation_summaries.db` (SQLite): `has_waiting_steps` is 1 for the conversations that wait for the user.

- Checked with `agy`: it becomes 1 about 2 seconds after the prompt shows up, and 0 again about 2 seconds after the answer, approved or not.
- The database is only ever opened read-only, and only while an Antigravity session is `working`: the app then checks every 2 seconds.
- This is not a documented interface. If the file or the column goes away, only `ask_question` and `ask_permission` show as `waiting`, through the hooks.

## Known limitations

- **Interrupted turns**: pressing Esc on an approval prompt in `agy` sent no `Stop`, so the light keeps showing `working` until the next event or the end of the process.
- **No `SessionEnd` and no PID**: Antigravity does not expose a host PID or emit `SessionEnd` when the side panel closes. Once a `done` turn is seen (window focused), the light returns to `idle`, and session files are removed after 24 hours without an event.
- **Outside VS Code**: the hook records its first ancestor process that isn't a shell as the PID. Checked with `agy -p`, where it is the `agy` process. `agy` can also attach to a shared server; its hooks may then report the server's PID and app instead (not checked).
- **Subagents**: Subagent conversations share the project's light and emit `Stop` independently. The main conversation stays `working` while they run (its `Stop` has `fullyIdle: false`), then emits a last `Stop` of its own. If a version doesn't send `rootConversationId`, a subagent counts as a main conversation and its end shows as `done`.
- **Conversations without a project**: each one, subagents included, runs in its own folder, `~/.gemini/antigravity/brain/<conversation-id>/scratch` (`antigravity-ide`, `antigravity-cli`… for the other variants). They all share one light per app, named `Antigravity`.

## Installation and removal

On launch, Cuelight:

1. reads `~/.gemini/config/hooks.json` if it exists;
2. leaves the file untouched if it is not a valid JSON object, or if an existing `"cuelight"` key does not contain `.cuelight/bin/cuelight hook`;
3. sets `"cuelight"` to Cuelight's hook entries without modifying other top-level hooks;
4. backs up an existing file as `hooks.json.cuelight-backup-<date>` before writing atomically.

`Cuelight uninstall` removes only a `"cuelight"` entry containing `.cuelight/bin/cuelight hook`, using the same backup behavior.

Reference: [Antigravity hooks documentation](https://antigravity.google/docs/hooks).
