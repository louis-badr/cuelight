<p align="center"><img src="assets/icon.png" width="128" alt="Cuelight icon"></p>

# Cuelight

Colored lights in the macOS menu bar that show what your coding agents are doing, one per project. In VS Code, the window's frame gets the same color, so you can tell at a glance which project needs you.

![Two VS Code windows with tinted frames and a terminal, with their three lights in the menu bar](assets/overview.png)

![Light states: idle, working, done, needs you](assets/states.png)

- **Click** a light to bring its VS Code window, or the agent's app, to the front.
- **Right-click** for the color palette, pinned projects to open in one click, and a chime when an agent is done.

## Where it works

Claude Code, Codex and Antigravity are supported:

- in **VS Code**, with their extensions or in its terminal;
- in **any terminal**, with their CLIs;
- in **their desktop apps**: Claude (local Code sessions), ChatGPT (for Codex) and Antigravity.

Each open VS Code window has a light, which covers every agent working in that project. A project that isn't open in VS Code gets one light per app its agents run in. When a light covers several sessions, it shows the most urgent state.

## Install

You need macOS 13 or later and Apple's command line tools (`xcode-select --install`). VS Code is optional.

```bash
curl -fsSL https://raw.githubusercontent.com/louis-badr/cuelight/main/install.sh | bash
```

This builds the app on your Mac, puts it in `~/Applications` and starts it. Cuelight then adds its hooks to the agents' settings (yours are kept, with a backup) and installs its VS Code extension. After that:

1. Allow Cuelight in **System Settings → Privacy & Security → Accessibility**, so that a click can make the VS Code window fill the screen.
2. Quit and reopen VS Code.
3. In Codex, approve the Cuelight hooks when asked (or with `/hooks`). They don't run until you do.

Cuelight starts by itself when you open VS Code or start an agent.

To uninstall, which removes the hooks, the extension, the app and `~/.cuelight/`:

```bash
curl -fsSL https://raw.githubusercontent.com/louis-badr/cuelight/main/install.sh | bash -s -- --uninstall
```

## Good to know

- **Window colors** are written to each project's `.vscode/settings.json`: add `.vscode/` to your global gitignore if you don't want them in your repositories. Disable Peacock or similar extensions, which write to the same settings.
- **Project colors** come from the project's name, and change only if another open window already has that color. To force one, add it to `~/.cuelight/colors.json`, for example `{ "my-project": "#F2A6A0" }`, then reload the VS Code window.
- **Outside VS Code**, a click opens the app, not the exact tab or conversation, and a result counts as seen as soon as the app is in front. A light with nothing new for an hour goes away until the next event.
- **No light** for agents run over SSH or in a temporary folder. In tmux, the light belongs to the terminal that started the tmux server.

## Development

From a clone, `./install.sh` builds and installs, and `./build.sh` only builds `dist/Cuelight.app`. [ARCHITECTURE.md](ARCHITECTURE.md) explains how it works, with details for the [Claude Code](docs/claude-hooks.md), [Codex](docs/codex-hooks.md) and [Antigravity](docs/antigravity-hooks.md) hooks.

## License

[MIT](LICENSE)
