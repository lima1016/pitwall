<h1 align="center">Pitwall</h1>

<p align="center"><b>Keep your terminals. See which session needs you next.</b><br>
A desktop board for Claude Code and Codex CLI sessions across projects.</p>

<p align="center">Windows x64 alpha · macOS Apple Silicon preview · English / 한국어 · MIT</p>

<p align="center"><a href="#install">Install</a> · <a href="https://github.com/lima1016/pitwall/releases/latest">Downloads</a></p>

![Pitwall on Windows showing project sessions, a Claude Code permission request, team chat, and Jira](docs/images/demo.gif)

*Recorded in Pitwall on Windows with sample projects.*

## Install

For Claude Code sessions, install [Claude Code](https://docs.anthropic.com/en/docs/claude-code) first.

### Windows (x64)

In PowerShell ([view the install script](install.ps1)):

```powershell
irm https://raw.githubusercontent.com/lima1016/pitwall/main/install.ps1 | iex
```

If security software blocks that command, run this in Command Prompt instead (same installer, saved to a file first):

```bat
curl.exe -fsSLo install.cmd https://raw.githubusercontent.com/lima1016/pitwall/main/install.cmd && install.cmd && del install.cmd
```

Then start **Pitwall** from the desktop or Start menu. For a first run, open a sample project in Claude Code and review a permission request in Pitwall. Choose **Allow** or **Deny** after reading what the session wants to run.

**Update:** choose **Download** in the notification or open **Settings → Updates**. Pitwall verifies the checksum and signature while sessions keep running. Choose **Restart to update** and confirm when you are ready to end the sessions started by Pitwall. If downloading is blocked, put `pitwall-windows-x64.zip`, its `.sig` and its `.sha256` from the [same release](https://github.com/lima1016/pitwall/releases) together and choose the zip in **Settings → Updates**. Quit Pitwall and stop its sessions before running the installer again.

The installer can connect Claude Code through `~/.claude/settings.json` (or `$CLAUDE_CONFIG_DIR/settings.json` if you set it). If Codex is installed, it also offers to connect Codex. Review the pitwall entries in **Settings → Hooks** in the Codex desktop app or run `/hooks` in the Codex CLI. Pitwall checks for approval while the connection panel is open. For each tool, the installer shows you the change and asks first, keeps a backup, and leaves your other settings alone.

**Uninstall:** quit Pitwall and stop its sessions, then choose Settings → Apps → pitwall → Uninstall. Settings and session history are kept. If a step fails, correct the reported issue and choose Retry.

### macOS (preview)

Apple Silicon, macOS 12 or later. The macOS build is tested automatically but has had little use on real Macs; please [report problems](https://github.com/lima1016/pitwall/issues). In Terminal:

```sh
curl -fsSL https://raw.githubusercontent.com/lima1016/pitwall/main/install.sh | sh
```

It checks the download's sha256, puts **pitwall** in Applications, and asks before adding Claude Code or Codex hooks, like on Windows. The app is not notarized, so use this command rather than a browser download, which macOS would block.

**Update:** use the in-app **Update** button, or quit pitwall and run the install command again.

**Uninstall:** run `/Applications/pitwall.app/Contents/MacOS/pitwall init --uninstall` to remove the hooks, then delete pitwall from Applications.

## Why

Running several Claude Code sessions means tab-hopping to find the one that stopped to ask you something. pitwall watches them all and puts the ones that need you first.

## Features

- **One board for Claude Code and Codex CLI**: live status (*waiting* / *working* / *done*), grouped by project.
- **Approve in place**: answer permission prompts with **Allow** / **Deny**, on the board or right over the session's terminal. pitwall never approves on its own.
- **Local team chat (Claude Code only)**: group sessions into a team and follow their messages in one channel.
- **Never miss a prompt**: a "Waiting for you" list and desktop notifications.
- **Start sessions here**: **+** on the tab bar starts one in the project folder. Pick **New worktree…** or **Open past conversation** from the menu next to it. Tabs (Ctrl+1–9), up to 4 terminals side by side, and a terminal font size you can change with Ctrl+wheel.
- **Organize**: drag projects and sessions, sort sessions into folders, rename them.
- **Clean up**: see what Claude Code leaves on disk and remove old files and merged worktrees.
- **Project memory**: view and edit `CLAUDE.md` and `.claude/` rules.
- **Jira** (optional): browse your issues and get mention notifications next to your sessions.
- Themes, from plain dark and light to a forest landscape.
- A small desk pet that reacts to your sessions (bring your own SVG).

![pitwall dashboard: disk used by Claude Code and what can be freed](docs/images/dashboard.png)

## Privacy & safety

- Runs only on your machine (`127.0.0.1`), protected by a random token. No telemetry.
- The only outside connections are for updates and for accounts you connect:
  - Updates: at startup and then every 6 hours, the app asks GitHub for the latest release (no token or personal data), and when you click **Update** it downloads that release's zip, `.sha256` and `.sig`. Turn the check off in Settings → General.
  - Connected accounts (GitHub, Jira): only after you register one in Settings. The server then talks only to the addresses you registered, and tokens stay in Windows Credential Manager (the Keychain on macOS).
- Permission requests are answered only when you click.

## Code signing

Windows release binaries (`pitwall.exe`, `pitwall_app.exe`) are not code-signed, and there is no plan to sign them. On first run SmartScreen may say "Windows protected your PC": choose **More info** → **Run anyway**. If endpoint security blocks the install command, use `install.cmd` above.

온라인 설치와 앱 내 자동 업데이트는 ZIP의 SHA-256과 Ed25519 서명을 확인합니다. Windows에서는 Git for Windows의 OpenSSL 3 또는 Windows OpenSSH 클라이언트가 필요합니다. `.sshsig`가 없는 구버전은 Git for Windows로 검증합니다. 검증에 실패하면 압축을 풀지 않습니다.

## More

- [Build from source](docs/building.md)
- [Scripting with the `pitwall` CLI](docs/cli.md)
- [Roadmap](https://github.com/lima1016/pitwall/milestones) · [Design (Korean)](docs/DESIGN.md)

Not affiliated with Anthropic. "Claude" and "Claude Code" are trademarks of Anthropic.

## License

MIT
