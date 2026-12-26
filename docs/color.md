# Colors

## Principle

A project's color is **computed from its name and the list of open windows**, deterministically. The VS Code extension (JavaScript) and the app (Swift) do the same computation and get the same hex without passing it to each other. A project keeps the color its name gives it, unless an open window already has it.

## Palettes

Instead of a continuous hue over 360°, each project gets one of **10 fixed colors**: the one its name gives (the hash below), or a free one if an open project already has it (see Assignment).

Two palettes, chosen in the app's menu (right-click on a light) and saved in `~/.cuelight/settings.json` (see ARCHITECTURE.md). Both have 10 colors, so switching palettes keeps each project's index; the hues of the two palettes don't match one to one.

| index | `vivid` (default) | `pastel` |
|---|---|---|
| 0 | `#F72585` | `#FFADAD` |
| 1 | `#B5179E` | `#FFD6A5` |
| 2 | `#7209B7` | `#FDFFB6` |
| 3 | `#560BAD` | `#CAFFBF` |
| 4 | `#480CA8` | `#9BF6FF` |
| 5 | `#3A0CA3` | `#A0C4FF` |
| 6 | `#3F37C9` | `#BDB2FF` |
| 7 | `#4361EE` | `#FFC6FF` |
| 8 | `#4895EF` | `#CDB4DB` |
| 9 | `#4CC9F0` | `#B5E48C` |

`vivid` is [this palette](https://coolors.co/palette/f72585-b5179e-7209b7-560bad-480ca8-3a0ca3-3f37c9-4361ee-4895ef-4cc9f0), a gradient from pink to cyan, chosen for its look over its contrast: neighboring colors (indices 3 to 5 especially) are close, so a collision is less obvious than with `pastel`. `pastel` is mostly [this palette](https://coolors.co/palette/ffadad-ffd6a5-fdffb6-caffbf-9bf6ff-a0c4ff-bdb2ff-ffc6ff), plus a lilac and a soft green.

The tables are copied as is into `vscode-extension/extension.js` and `menubar-app/main.swift`. **Change all three together**, then recompute the test vectors.

Title bar text: dark `#1D1D22` when the color's relative luminance (WCAG) is above 0.4, white otherwise. So with `vivid` the text is white except on `#4CC9F0`, always dark with `pastel`, and the rule also covers a color forced in `colors.json`. Inactive window: same color at 70% opacity, text at 60%.

## Algorithm

### Preferred index of a name

1. **Project name** = the name of the root folder open in VS Code (last path component), as is (case kept).
2. `h = SHA-256(name as UTF-8)`.
3. `index = (h[0] << 24 | h[1] << 16 | h[2] << 8 | h[3]) mod 10` (unsigned integer, big-endian bytes).

`palette` is read from `settings.json` (`vivid` by default). A project that isn't open (a pinned project in the app's menu) is shown in `colors.json`'s color if it has one, otherwise `PALETTES[palette][index]`.

### Assignment over the open windows

This part covers VS Code windows. The app then gives the lights outside VS Code (see ARCHITECTURE.md) a color with steps 3 and 4, in order of appearance, among the indices still free. The extension doesn't know those lights and doesn't need to: they never change a window's color, but a window that opens can change theirs.

The extension and the app compute the same assignment, each on its own, from the same files:

1. **Open windows** = the files in `~/.cuelight/windows/` that have a string `path` and `name`, minus those whose `pid` is dead (`kill(pid, 0)` fails with anything but `EPERM`; a missing `pid` counts as alive).
2. **Order**: by `openedAt` (compared as a string, missing = `""`), then by window id. A window opened earlier keeps its color: a newcomer never takes it.
3. **Forced colors first**: each window whose name is in `colors.json` gets that color. If it equals a palette color (case ignored), that index is taken.
4. **Then, in order**, each other window takes its preferred index if it isn't taken. Otherwise it takes the free index **farthest from the taken ones** (the largest smallest distance `|i − t|`, the palette is not circular; ties go to the lowest index), so that it doesn't land on a nearly identical neighbor in a gradient palette. If no index is free (more than 10 windows), it takes its preferred index. The index is then taken.

Consequences, all rare since they need a collision:
- A window that got a free color goes back to its own when the window holding it closes.
- Reloading a window (Reload Window) recreates its file with a new `openedAt`: if it held a color another open window prefers, the two swap.
- Two windows on folders with the same name (different paths) get different colors.

## Test vectors

| Name | index | `vivid` | `pastel` |
|---|---|---|---|
| `my-app` | 6 | `#3F37C9` | `#BDB2FF` |
| `api-server` | 5 | `#3A0CA3` | `#A0C4FF` |
| `website` | 3 | `#560BAD` | `#CAFFBF` |
| `dotfiles` | 5 | `#3A0CA3` | `#A0C4FF` |
| `Notes App` (space) | 6 | `#3F37C9` | `#BDB2FF` |
| `café` (non-ASCII) | 4 | `#480CA8` | `#9BF6FF` |

`api-server` and `dotfiles` have the same preferred color.

### Assignment (`vivid`)

Windows opened in this order, with no `colors.json`:

| Order | Name | preferred | assigned |
|---|---|---|---|
| 1 | `api-server` | 5 | 5 `#3A0CA3` |
| 2 | `dotfiles` | 5 | 0 `#F72585` |
| 3 | `my-app` | 6 | 6 `#3F37C9` |
| 4 | `Notes App` | 6 | 9 `#4CC9F0` |
| 5 | `website` | 3 | 3 `#560BAD` |

If `api-server` closes, `dotfiles` goes back to 5.

## Collisions

Two open windows share a color only when more than 10 are open, or when `colors.json` forces the same color on two of them. A light outside VS Code can also match a window's color when `colors.json` forces its color, since windows are assigned first.
