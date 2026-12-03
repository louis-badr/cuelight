# Architecture

## Overview

```
 VS Code (one window per project)        Claude Code / Codex / Antigravity
 ┌───────────────────────────┐           ┌───────────────────────────┐
 │ Cuelight extension        │           │ hooks → Cuelight hook     │
 │  - color (see below)      │           └─────────────┬─────────────┘
 │  - tints the title bar    │                         │
 │  - declares the window    │                         │
 └─────────────┬─────────────┘                         │
               │ windows/<id>.json                     │ sessions/<sid>.json
               ▼                                       ▼
        ┌──────────────────────── ~/.cuelight/ ────────────────────────┐
        └──────────────────────────────┬───────────────────────────────┘
                                       │ read on change
                                       ▼
                             Swift menu bar app
                  one light per open VS Code window, same color
                  click → window to the front, filling the screen
```

Principles:
- **The color is never passed around.** The extension and the app each compute it with the same algorithm ([docs/color.md](docs/color.md)), from the project name and the list of open windows in `windows/`. A project keeps the color its name gives it, unless an open project already has that color: then it gets a free one, so two open windows never share a color (up to 10 open windows).
- **Each producer writes only its own files.** The app reads all of them; the extension also reads `windows/` (to assign colors), `settings.json` and `colors.json`.
- The extension just says "this window is open on this folder". The app can't reliably list VS Code windows itself: the macOS Accessibility API doesn't always see windows on other Spaces, and matching a window title to a folder is fragile.

## The state folder `~/.cuelight/`

This is the contract between the pieces. Change this format here first, then in the code.

```
~/.cuelight/
├── bin/
│   └── cuelight              link to the app's binary, called by the hooks
├── windows/
│   └── <window-id>.json      written by the VS Code extension
├── sessions/
│   └── <agent>-<session-id>.json
│                              written by Claude Code, Codex, or Antigravity hooks
├── settings.json             optional, written by the app (palette, sound, pinned projects)
└── colors.json               optional, written by hand (forced colors)
```

Common rules:
- Everything is UTF-8 JSON.
- **Atomic writes**: write to a temporary file in the same folder, then `rename`. The app must never read a half-written file.
- Dates are ISO 8601 UTC with milliseconds (JavaScript's `toISOString()`).
- `window-id` = the first 12 hex characters of the SHA-1 of the folder's absolute path, without a trailing `/`.

### `windows/<window-id>.json`

One file per VS Code window open on a folder. No color in it.

```json
{
  "path": "/Users/me/Projects/my-app",
  "name": "my-app",
  "pid": 41237,
  "openedAt": "2026-10-15T11:10:00.000Z",
  "focused": false,
  "lastFocusedAt": "2026-10-15T11:42:07.512Z"
}
```

- `pid`: the extension host process. The app checks that it is alive, to remove the light if VS Code crashed without cleaning up.
- `focused`: the window has the focus right now.
- `lastFocusedAt`: the last moment the window had the focus (updated when it gains and when it loses the focus). Missing if it never had it. Used to tell whether a `done` result was seen.
- Created when the window opens, rewritten on every focus change, deleted when it closes.
- Read by the app, and by every extension to assign colors (only windows whose `pid` is alive count, `openedAt` sets the order).

### `sessions/<agent>-<session-id>.json`

One file per Claude Code, Codex, or Antigravity session, written by the hook (the app's binary run as `Cuelight hook claude`, `Cuelight hook codex`, or `Cuelight hook antigravity <event>`; see [docs/claude-hooks.md](docs/claude-hooks.md), [docs/codex-hooks.md](docs/codex-hooks.md), and [docs/antigravity-hooks.md](docs/antigravity-hooks.md)).

```json
{
  "agent": "codex",
  "state": "working",
  "updatedAt": "2026-10-15T11:40:31.204Z",
  "pid": "",
  "event": { "session_id": "…", "cwd": "/Users/me/Projects/my-app", "hook_event_name": "PreToolUse" }
}
```

- `state` ∈ `idle` | `working` | `waiting` | `done`. `done`: the agent finished its turn (`Stop`). `idle`: nothing was asked yet in this session.
- `updatedAt`: when the hook wrote this `state`.
- `agent`: `claude`, `codex`, or `antigravity`.
- `pid`: the Claude Code process when available through `CLAUDE_PID`. Neither Codex nor Antigravity exposes a host PID to hooks, so their records use an empty string; Codex sessions are removed by `SessionEnd`, while Antigravity has no `SessionEnd`, so both rely on a 24-hour fallback for crash/staleness recovery.
- `event`: the last event received, normalized to `session_id`, `cwd` and `hook_event_name` (the full event can carry large tool outputs). The app reads `cwd` from it.
- Deleted when the session ends (`SessionEnd` hook, where supported).

### `colors.json` (optional)

Forces a project's color (rarely needed: open windows already get different colors). Read by the extension **and** the app. If it is one of the palette's colors, no other open window gets it.

```json
{ "my-app": "#F2A6A0" }
```

### `settings.json` (optional)

Settings chosen in the app's menu (right-click on a light). Written by the app, read by the extension **and** the app. Missing = defaults.

```json
{ "palette": "vivid", "sound": true, "pinned": [{ "path": "/Users/me/Projects/my-app", "name": "my-app" }] }
```

- `palette` ∈ `vivid` | `pastel` (default `vivid`, also used for unknown values, such as the former `soft`). See [docs/color.md](docs/color.md).
- `sound`: play a short chime when an agent finishes its turn and the result isn't seen yet (default `false`). Read only by the app; the extension ignores it. See [docs/menubar-app.md](docs/menubar-app.md).
- `pinned`: projects listed in the app's right-click menu, to open them in one click (default none). `path` and `name` are copied from the window's `windows/<window-id>.json` when the project is pinned, so the menu shows the project's color. Read only by the app; the extension ignores it.
- The extension watches this file and recolors the title bar when it changes.

## Install and launch

- `install.sh` (run through `curl … | bash`) downloads the source, calls `build.sh` to make `Cuelight.app` (which embeds the VS Code extension as a `.vsix`), moves it to `~/Applications` and starts it. Run from a clone, it uses the local source.
- `install.sh --uninstall` runs `Cuelight uninstall` (removes the hooks and the extension), then deletes the app and `~/.cuelight/`.
- **On every launch**, the app installs whatever is missing: the `~/.cuelight/bin/cuelight` link, the hooks in `~/.claude/settings.json`, `~/.codex/hooks.json`, and `~/.gemini/config/hooks.json` (backup, then merge), and the VS Code extension (through the `code` CLI, if this version isn't installed yet). Codex asks the user to review and trust newly installed hooks before running them.
- **When a VS Code window opens**, the extension starts the app if it isn't running (`open -g -b com.louisbadr.cuelight`).

## Which lights to show

**One light per file in `windows/`**, that is per open VS Code window. Pinned projects get no light of their own. An agent session with no matching VS Code window (terminal only) gets no light.

## Matching a session to a window

A session's `cwd` can be a subfolder of the project. The app matches each session to the window whose `path` is the **longest prefix** of its `cwd`.

## State of a light

- No matching session: `idle` (drawn the same as an idle session, see [docs/menubar-app.md](docs/menubar-app.md)).
- Otherwise, the most urgent state among its sessions: `waiting` > `done` > `working` > `idle`.
- A `done` session counts as `idle` once its result was seen: the window has the focus (`focused`), or had it after the turn ended (`lastFocusedAt` ≥ the session's `updatedAt`). Clicking the light focuses the window, so it marks the result as seen.

A session whose `pid` no longer exists is dead and ignored.
