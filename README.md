<p align="center">
  <img src="app/macos/Runner/Assets.xcassets/AppIcon.appiconset/app_icon_128.png" width="80" alt="">
</p>
<h1 align="center">Pitwall</h1>
<p align="center">
  <strong>One desktop board for Claude Code and Codex CLI.</strong><br>
  See which sessions need you. Review requests without switching terminals.
</p>
<p align="center">
  <a href="#install">Install</a> · <a href="#first-run">First run</a> · <a href="https://github.com/lima1016/pitwall/releases/latest">Releases</a> · <a href="docs/cli.md">CLI</a> · <a href="README.ko.md">한국어</a>
</p>
<p align="center">Windows x64 · macOS on Apple Silicon (preview) · MIT</p>

![Pitwall on Windows showing a permission request alongside project sessions, team chat and Jira](docs/images/demo.gif)

You're reviewing a diff in one project. A second session needs permission to run a command, and a third has finished its tests. Open **Waiting for you**, read the command and respond in **Approvals**. Your current terminal stays in view.

## How it fits your workflow

| When you want to… | In Pitwall |
| --- | --- |
| Keep using your IDE terminal | Connect hooks to see session status by project and get desktop notifications. |
| Work on two changes in parallel | Start each session in its own Git worktree. View up to four terminals side by side. |
| Coordinate a team | Choose Claude Code or Codex for the team, assign working directories and message individual members in a shared channel. Save the setup for reuse. |
| Pick up yesterday's work | Open a past conversation, or start a fresh session in the same project. |
| Wrap up a project | Review disk usage, inspect cleanup candidates and remove merged worktrees. |

<details>
<summary>See the disk usage dashboard</summary>

![Dashboard showing disk usage and cleanup candidates](docs/images/dashboard.png)

</details>

## Install

Have [Claude Code](https://docs.anthropic.com/en/docs/claude-code) or [Codex CLI](https://github.com/openai/codex) installed and ready to use. You only need the tool you plan to run. The app supports English and Korean.

### Windows x64

Open PowerShell. [Review the installer](install.ps1) before running it. Signature verification requires Windows OpenSSH Client or Git for Windows with OpenSSL 3.

```powershell
irm https://raw.githubusercontent.com/lima1016/pitwall/main/install.ps1 | iex
```

Launch **Pitwall** from the Start menu. Windows may show a SmartScreen warning because the executables may lack an Authenticode signature.

<details>
<summary>Install from Command Prompt</summary>

Download the [command file](install.cmd), review it and run it from the download directory.

```bat
curl.exe -fsSLo install.cmd https://raw.githubusercontent.com/lima1016/pitwall/main/install.cmd
type install.cmd
install.cmd
```

</details>

### macOS preview

Requires an Apple Silicon Mac running macOS 12 or later. The app is not notarized. Testing on physical Macs is limited. [Review the installer](install.sh), then run it in Terminal.

```sh
curl -fsSL https://raw.githubusercontent.com/lima1016/pitwall/main/install.sh | sh
```

Open **pitwall** from Applications. Both platform installers verify the release archive's SHA-256 checksum and Ed25519 signature.

## First run

1. Open **Settings → Agents & accounts**. Choose the CLI you use and review the proposed hook changes. Pitwall backs up the configuration before writing changes.
2. For Codex, run `/hooks` in the CLI or open **Settings → Hooks** in Codex Desktop. Review and approve the Pitwall entries.
3. Start a **new** session in your usual terminal and ask it to summarize a sample project. Look for the project on the board. To see terminal output and type directly in Pitwall, start a session with **+** in the app.

If the session is missing, check the connection in settings and restart the CLI after enabling hooks. For Codex teams, each member needs the hooks to receive messages.

## What stays local

Pitwall runs a token-protected server on `127.0.0.1` and collects no telemetry. The CLIs you run still communicate with their respective providers.

- **Permissions** — You decide how to answer requests shown in Pitwall. Your CLI's own approval settings, including Codex auto-review, still apply.
- **Accounts** — GitHub and Jira integrations are optional. Account tokens are stored in Windows Credential Manager or macOS Keychain.
- **Updates** — Pitwall checks GitHub Releases at startup and every six hours. You can disable these checks in settings.

<details>
<summary><strong>Update or uninstall Pitwall</strong></summary>

Open **Settings → Updates** to download an update. Review the sessions that will end before confirming the restart.

On Windows, you can also download `pitwall-windows-x64.zip`, its `.sig` and its `.sha256` from the [same release](https://github.com/lima1016/pitwall/releases). Put them in one folder and select the ZIP in **Settings → Updates**.

Quit Pitwall and stop its sessions before reinstalling or uninstalling.

- **Windows** — Use **Settings → Apps → Pitwall → Uninstall**. Settings and session history are kept.
- **macOS** — Run `/Applications/pitwall.app/Contents/MacOS/pitwall init --uninstall` to remove the hooks, then delete the app from Applications.

</details>

## Developers

[Build from source](docs/building.md) · [Script sessions with the CLI](docs/cli.md) · [Architecture (Korean)](docs/DESIGN.md) · [Roadmap](https://github.com/lima1016/pitwall/milestones)

[Report an issue](https://github.com/lima1016/pitwall/issues/new) with your OS, Pitwall version, CLI version and steps to reproduce. Remove private paths, prompts and credentials from screenshots and logs.

[MIT license](LICENSE). Pitwall is an independent project with no affiliation with Anthropic or OpenAI.
