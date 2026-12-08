<h1 align="center">pitwall</h1>

<p align="center"><b>Your pit wall for Claude Code sessions.</b><br>
Every session, every project, one screen. See who is working, who is done, and who is waiting for you.</p>

<p align="center">Windows · macOS preview · Alpha · English / 한국어 · MIT</p>

![pitwall: a session asks for permission, it is approved from the board, another one finishes](docs/images/demo.gif)

## Why

Running several Claude Code sessions means tab-hopping to find the one that stopped to ask you something. pitwall watches them all and puts the ones that need you first.

## Features

- **One board for every session**: live status (*waiting* / *working* / *done*), grouped by project.
- **Approve in place**: answer permission prompts with **Allow** / **Deny**, on the board or right over the session's terminal. pitwall never approves on its own.
- **Never miss a prompt**: a "Waiting for you" list and desktop notifications.
- **Start sessions here**: **+** on the tab bar starts one in the project folder. Pick **New worktree…** or **Open past conversation** from the menu next to it. Tabs (Ctrl+1–9), up to 4 terminals side by side, and a terminal font size you can change with Ctrl+wheel.
- **Organize**: drag projects and sessions, sort sessions into folders, rename them.
- **Clean up**: see what Claude Code leaves on disk and remove old files and merged worktrees.
- **Project memory**: view and edit `CLAUDE.md` and `.claude/` rules.
- **Jira** (optional): browse your issues and get mention notifications next to your sessions.
- Themes, from plain dark and light to a forest landscape.
- A small desk pet that reacts to your sessions (bring your own SVG).

![pitwall dashboard: disk used by Claude Code and what can be freed](docs/images/dashboard.png)

## Install

Requires [Claude Code](https://docs.anthropic.com/en/docs/claude-code).

### Windows

In PowerShell:

```powershell
irm https://raw.githubusercontent.com/lima1016/pitwall/main/install.ps1 | iex
```

If security software blocks that command, run this in Command Prompt instead (same installer, saved to a file first):

```bat
curl.exe -fsSLo install.cmd https://raw.githubusercontent.com/lima1016/pitwall/main/install.cmd && install.cmd && del install.cmd
```

Then start **pitwall** from the desktop or Start menu.

**Update:** when a new release is out, pitwall shows an **Update** button (top bar, or Settings → General). One click downloads it, checks its sha256, swaps it in and restarts the app — no PowerShell involved. If the swap cannot finish, the previous version stays. If your network blocks the download, get `pitwall-windows-x64.zip` from the [releases page](https://github.com/lima1016/pitwall/releases) and use Settings → General → **Install from zip**. Running the install command again also works.

The installer connects pitwall to Claude Code by adding hooks to `~/.claude/settings.json` (or `$CLAUDE_CONFIG_DIR/settings.json` if you set it). It shows you the change and asks first, keeps a backup, and leaves your other settings alone.

**Uninstall:** Settings → Apps → pitwall → Uninstall.

### macOS (preview — not an official release)

> [!WARNING]
> The macOS build is an **early preview, not an official release**. It has had little testing, may lag behind the Windows version, and can break. Use it only if you want to try it and are fine reporting problems.

Apple Silicon only. The app is not notarized; downloading with `curl` as below avoids the Gatekeeper prompt. In Terminal:

```sh
cd ~/Downloads
curl -fLO https://github.com/lima1016/pitwall/releases/download/macos-preview-1/pitwall-macos-arm64.zip
curl -fLO https://github.com/lima1016/pitwall/releases/download/macos-preview-1/pitwall-macos-arm64.zip.sha256
shasum -a 256 -c pitwall-macos-arm64.zip.sha256
ditto -x -k pitwall-macos-arm64.zip /Applications
/Applications/pitwall.app/Contents/MacOS/pitwall init   # adds the hooks (shows the change, asks first)
open /Applications/pitwall.app
```

The in-app **Update** button is for Windows. To update the preview, repeat the steps with a newer preview from the [releases page](https://github.com/lima1016/pitwall/releases). To uninstall, run `/Applications/pitwall.app/Contents/MacOS/pitwall init --uninstall`, then delete `/Applications/pitwall.app`.

Found a problem? Please [open an issue](https://github.com/lima1016/pitwall/issues) and mention macOS.

## Privacy & safety

- Runs only on your machine (`127.0.0.1`), protected by a random token. No telemetry.
- The only outside connections are for updates and for accounts you connect:
  - Updates: at startup and then every 6 hours, the app asks GitHub for the latest release (no token or personal data), and when you click **Update** it downloads that release's zip and `.sha256`. Turn the check off in Settings → General.
  - Connected accounts (GitHub, Jira): only after you register one in Settings. The server then talks only to the addresses you registered, and tokens stay in Windows Credential Manager (the Keychain on macOS).
- Permission requests are answered only when you click.

## Code signing

Windows release binaries (`pitwall.exe`, `pitwall_app.exe`) are not code-signed, and there is no plan to sign them. On first run SmartScreen may say "Windows protected your PC": choose **More info** → **Run anyway**. If endpoint security blocks the install command, use `install.cmd` above.

Releases are still verified: the installer and the in-app update check each zip's sha256, and the app also checks its ed25519 signature.

## More

- [Build from source](docs/building.md)
- [Scripting with the `pitwall` CLI](docs/cli.md)
- [Roadmap](https://github.com/lima1016/pitwall/milestones) · [Design (Korean)](docs/DESIGN.md)

Not affiliated with Anthropic. "Claude" and "Claude Code" are trademarks of Anthropic.

## License

MIT
