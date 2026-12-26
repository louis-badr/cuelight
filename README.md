<p align="center"><img src="assets/icon.png" width="128" alt="Cuelight icon"></p>

# Cuelight

A colored light in the macOS menu bar for each VS Code window, showing what Claude Code, Codex, or Antigravity is doing in that project. The same color tints the window's title bar, so you can tell at a glance which project needs you. Agents running in a terminal or in the Claude, ChatGPT (Codex) and Antigravity apps get a light too.

![Three VS Code windows with tinted title bars, and their lights in the menu bar](assets/overview.png)

Each light shows the most urgent agent state in its project:

![Light states: idle, working, done, needs you](assets/states.png)

Click a light to bring its VS Code window to the front and fill the screen, or to bring the agent's app to the front. Right-click for the palette, pinned projects (pin any project from its light, then open it from any light's menu in one click, even when its window is closed), a sound when an agent is done (each project has its own chime) and Quit.

## Outside VS Code

An agent working in a project that isn't open in VS Code gets a light for its project and app: any terminal (Terminal, iTerm2, Ghostty, Warp…), the Claude app for its local Code sessions, the ChatGPT app for Codex, or the Antigravity app. Clicking it brings that app to the front.

- The title bar is only tinted in VS Code.
- The click opens the app, not the exact tab or conversation. A result counts as seen as soon as its app is in front, even if another tab is showing.
- The light goes away when the session ends, or after an hour with nothing new.
- Agents run in a temporary folder or over SSH get no light.
- In tmux, the light belongs to the terminal that started the tmux server, so the click may open another terminal than the one you are using. If the server was started from VS Code's terminal, there is no light.

## Supported agents

- **Codex:** the VS Code extension, Codex CLI, and Codex in the ChatGPT app, through the shared lifecycle hooks in `~/.codex/hooks.json`.
- **Claude Code:** the VS Code extension, CLI, and local Code sessions of the Claude app, through hooks in `~/.claude/settings.json`.
- **Antigravity:** the VS Code extension, CLI, Antigravity IDE, and Antigravity App, through the shared lifecycle hooks in `~/.gemini/config/hooks.json`.

If a light covers several agent sessions, Cuelight displays the most urgent state: needs you, done, working, then idle.

## Requirements

- macOS 13 or later
- Claude Code, Codex, and/or Google Antigravity
- VS Code, for the tinted title bars (optional if you only use terminals or the agents' own apps)
- Apple's command line tools (`xcode-select --install`)

## Install

```bash
curl -fsSL https://raw.githubusercontent.com/louis-badr/cuelight/main/install.sh | bash
```

This downloads the source, builds `Cuelight.app` on your Mac, puts it in `~/Applications` and starts it. Because it is built locally, macOS doesn't block it even though it isn't notarized.

On first launch, Cuelight sets up the rest by itself:

- adds its hooks to `~/.claude/settings.json`, `~/.codex/hooks.json`, and `~/.gemini/config/hooks.json`, after saving backups next to files that already exist. Your other settings and hooks are kept;
- installs its VS Code extension.

Then:

1. Allow Cuelight in **System Settings → Privacy & Security → Accessibility**. This is only needed to resize the VS Code window when you click its light.
2. Quit and reopen VS Code, if you use it.
3. If you use Codex, review and trust the Cuelight hooks when Codex prompts you. You can also open the hook review with `/hooks`. Codex intentionally does not run newly installed hooks until you approve them.

From then on, opening VS Code or starting an agent session in a terminal or in its own app starts Cuelight.

If you use Peacock or a similar extension that colors the title bar, disable it. Both would write to the same settings.

## Uninstall

```bash
curl -fsSL https://raw.githubusercontent.com/louis-badr/cuelight/main/install.sh | bash -s -- --uninstall
```

This removes the hooks from `~/.claude/settings.json`, `~/.codex/hooks.json`, and `~/.gemini/config/hooks.json` (after backups), the VS Code extension, the app and `~/.cuelight/`.

## Good to know

- **Title bar colors** are written to each project's `.vscode/settings.json`. Add `.vscode/` to your global gitignore if you don't want them in your repositories.
- **Colors:** each project has the color its name gives it, but two open windows never share one: a project whose color is already taken by an open window gets another one while it is open. To force a project's color, add it to `~/.cuelight/colors.json`, then reload the VS Code window:
  ```json
  { "my-project": "#F2A6A0" }
  ```

## Build from source

```bash
git clone https://github.com/louis-badr/cuelight.git
cd cuelight
./install.sh        # build and install from this folder
./build.sh          # only build dist/Cuelight.app
```

How it works: [ARCHITECTURE.md](ARCHITECTURE.md).

Agent integration details: [Codex hooks](docs/codex-hooks.md) · [Claude Code hooks](docs/claude-hooks.md) · [Antigravity hooks](docs/antigravity-hooks.md).

## License

[MIT](LICENSE)
