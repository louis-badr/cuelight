# Menu bar app (Swift)

## Role

Show **one light per open VS Code window**, in the project's color, reflecting the most urgent Claude Code, Codex, or Antigravity state in that project, plus **one per project and app** for the agents running elsewhere (a terminal, the Claude app; rules in [ARCHITECTURE.md](../ARCHITECTURE.md), "Which lights to show"). On click, bring the right VS Code window to the front and make it fill the screen, or bring the other app to the front.

## Shape

- Agent app: no Dock icon, no window (`LSUIElement`).
- One `NSStatusItem` per light, added or removed as VS Code windows and agent sessions come and go. Each one is a separate button, 16 pt wide instead of the standard square width, with a 14 pt light in it (a filled disc looks bigger than a ring: 14 pt matches a 16 pt ring with a 2 pt stroke), so the lights take less room.
- Don't group them into a single item (tried twice and dropped). Since macOS 27 the system draws the menu bar itself: on a click it highlights the whole item and only calls the item's action, so subviews of the button never get the click and a single light can't be highlighted.
- Kept side by side: macOS puts a new icon at the left end of the icons, so an icon added between two lights created at different times (another app's, or a light for a window opened later) splits them. Half a second after the lights stop moving (`NSWindow.didMoveNotification`), the app compares the frames of their windows. If there is a gap, it removes all the lights and re-creates them at once, which puts them back side by side at the left end. It tries once until they are seen side by side again, so it can't loop if macOS keeps them apart (crowded menu bar).
- Each light gets a new `autosaveName` (`light-<UUID>`) when it is created. macOS puts an item back where an item of the same name was (a Cmd-drag position, for instance), which can be away from the other lights; with the default names (`Item-0`, `Item-1`…) re-created lights went back to their old places and stayed split. An item with a new name lands at the left end.
- Color assigned with the algorithm in [color.md](color.md), over all the lights, VS Code windows first (same palettes, assignment and test vectors as the extension), so two lights don't share a color (exceptions in [color.md](color.md), "Collisions").
- Started by the VS Code extension when a window opens, and by the hook when an agent session starts outside VS Code (`open -g -b com.louisbadr.cuelight`), not at login.
- The same binary is the Claude Code, Codex, and Antigravity hook (`Cuelight hook <agent>`, see [claude-hooks.md](claude-hooks.md), [codex-hooks.md](codex-hooks.md), and [antigravity-hooks.md](antigravity-hooks.md)).

## Automatic setup

On every launch, in the background, the app installs whatever is missing (nothing happens if everything is in place):
1. the `~/.cuelight/bin/cuelight` link to its binary;
2. the hooks in `~/.claude/settings.json`, `~/.codex/hooks.json`, and `~/.gemini/config/hooks.json` (backup, then merge; see [claude-hooks.md](claude-hooks.md), [codex-hooks.md](codex-hooks.md), and [antigravity-hooks.md](antigravity-hooks.md));
3. the VS Code extension: if `~/.vscode/extensions/louisbadr.cuelight-<version>` doesn't exist, it runs `code --install-extension cuelight.vsix --force` with the `.vsix` embedded in `Contents/Resources`.

A plain link in `~/.vscode/extensions` isn't enough: VS Code keeps a registry (`extensions.json`) and ignores folders dropped there by hand.

## Drawing the states

Every state is drawn in the full project color, never transparent: a pale light was almost invisible in the menu bar and dulled the color.

| State | Drawing |
|---|---|
| `idle`, or no agent | solid disc: nothing to do (an open window with no agent session looks the same, a separate drawing was more confusing than useful) |
| `working` | loading spinner: a three-quarter arc turning, nothing in the center (one turn per second, animated by Core Animation so the app doesn't wake up for each frame) |
| `done` | solid disc with a white dot in the center: a result is waiting to be seen |
| `waiting` | solid disc with a white question mark, to catch the eye |

The light is drawn by hand (not a template image), since the color is the information.

## Clicking a light

**Left click: the project's VS Code window comes to the front and fills the screen.**

"Fills the screen" means **not** macOS full screen: the menu bar and the Dock stay visible, no dedicated Space. It is the equivalent of macOS *Window → Fill*.

1. Run `open -a "Visual Studio Code" <path>`. VS Code reuses the window already open on this folder and brings it to the front.
2. After 0.6 s, through the Accessibility API (`AXUIElement`): set the focused window's `AXPosition` and `AXSize` to the visible area of its screen (`NSScreen.visibleFrame`, which excludes the menu bar and the Dock). `NSScreen` has its origin at the bottom left, the Accessibility API at the top left of the main screen: convert.

This needs the **Accessibility** permission (System Settings → Privacy & Security). Without it, the click only brings the window to the front. Each rebuild changes the app's ad hoc signature, so macOS may ask for the permission again: remove Cuelight from the list and add it back.

A light outside VS Code only brings its app to the front (`open -b <bundle id>`), without resizing it: there is no general way to reach a given terminal tab or conversation. Its tooltip and menu title include the app's name (`my-app · Terminal · Agent done`), since a project can have a light for each app.

**Right click: menu.**

```
my-app · Agent needs you
─────────────────────────────
Pinned Projects
   ● api                      (⌥: Unpin api)
   ● website
─────────────────────────────
Palette  ▸  Vivid ✓ / Pastel
Pin my-app
Sound When Done
─────────────────────────────
Quit Cuelight
```

The palette, the pins and the sound are saved in `~/.cuelight/settings.json` (see ARCHITECTURE.md). The app redraws its lights right away, and the extension recolors the title bar within about a second.

## Pinned projects

A list of projects to open in one click, in the right-click menu of any light. Pinned projects don't get a light of their own: there can be many more of them than fit in the menu bar.

- **Pin <name>** (checked when pinned) adds or removes the project of the light that was right-clicked. The only way to pin is from a light. A pinned project always opens in VS Code, even when it was pinned from another app's light.
- Saved in the `pinned` list of `~/.cuelight/settings.json`, with the `path` and `name` of the window, so the menu shows the project's color.
- The menu lists them by name (case-insensitive), each with a dot of its color. Clicking one brings its window to the front and fills the screen if it is open (same as clicking its light). Otherwise `open -a "Visual Studio Code" <path>` opens it; the window takes a moment to appear, so instead of waiting 0.6 s, the app maximizes it as soon as its `windows/` file shows up (given up after 30 s). The window file's id is the SHA-1 of the path (see ARCHITECTURE.md).
- Holding Option turns each entry into **Unpin <name>** (alternate menu items), to remove a project that isn't open.

## Sound

With **Sound When Done** checked (off by default), the app plays a short chime when an agent finishes its turn and the result isn't seen yet. Turning it on plays the chime of the light that was right-clicked.

- Detected per session, not per light: a session that ends while another one in the same project still waits for you chimes too.
- Only for unseen results, with the same rule as the `done` light: no chime if the window has the focus (an Esc in the window you are looking at stays silent), or outside VS Code if the session's app is in front.
- Each result chimes once: the app remembers the `<session file>@<updatedAt>` pairs of unseen results from one pass to the next and only chimes for new ones. Nothing plays at launch for results already waiting.
- At most one chime per window per pass, even if several sessions end together.
- Each project has its own chime: three rising notes that always make a major chord (the major third is what makes it sound cheerful; a fifth or an octave alone sounds neutral). The first note is between F4 and F5, and the chord is one of four shapes: root position, two inversions and an open voicing. They come from bytes 4 and 5 of the SHA-256 of the project name (the color uses bytes 0-3, so two projects with the same color usually sound different). The sound is synthesized as a WAV in memory and played with `NSSound`; there are no sound files.

## Reading the state folder

- The app watches `~/.cuelight/`, `windows/` and `sessions/` (`DispatchSource` on the directories: atomic writes show up as renames) and re-reads them when they change, plus every 10 seconds as a fallback that also catches dead processes.
- Colors are recomputed on every pass, since opening or closing a window can change the assignment.
- Windows and sessions whose `pid` no longer exists are deleted.
- The frontmost app comes from `NSWorkspace` (`didActivateApplicationNotification`) and is kept in memory with the time each app was left, to tell whether a result outside VS Code was seen.
- An unreadable or incomplete file is skipped and retried on the next pass; the app never crashes on it.

## Order of the lights

By opening order (`openedAt`, or when the light appeared outside VS Code).

## Stack

Swift + AppKit (`NSStatusItem`, `AXUIElement`), a single file compiled with `swiftc` by `build.sh`, which assembles the `.app` bundle by hand (`Info.plist` with `LSUIElement`, icon, ad hoc signature). No Xcode project.
