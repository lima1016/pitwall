# Set up Pitwall

[Back to Pitwall](../README.md)

## Install

Have [Claude Code](https://docs.anthropic.com/en/docs/claude-code) or [Codex CLI](https://github.com/openai/codex) installed and ready to use. You only need the tool you plan to run. The app supports English and Korean.

### Windows x64

Open PowerShell. [Review the installer](../install.ps1) before running it. Signature verification requires Windows OpenSSH Client or Git for Windows with OpenSSL 3.

```powershell
irm https://raw.githubusercontent.com/lima1016/pitwall/main/install.ps1 | iex
```

Launch **Pitwall** from the Start menu. Windows may show a SmartScreen warning because the executables may lack an Authenticode signature.

<details>
<summary>Install from Command Prompt</summary>

Download the [command file](../install.cmd), review it and run it from the download directory.

```bat
curl.exe -fsSLo install.cmd https://raw.githubusercontent.com/lima1016/pitwall/main/install.cmd
type install.cmd
install.cmd
```

</details>

### macOS preview

Requires an Apple Silicon Mac running macOS 12 or later. The app is not notarized. Testing on physical Macs is limited. [Review the installer](../install.sh), then run it in Terminal.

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
- **Pitwall updates** — Pitwall checks GitHub Releases at startup and every six hours. You can disable these checks in settings.
- **Codex CLI updates** are off by default. Enable them in **Settings → Agents & accounts → Codex** to check GitHub for stable releases immediately and every six hours. If an update is available, Pitwall waits for all its Codex sessions to end and runs `codex update` on supported installations. This can restart the Codex server shared with other apps. Your model selection stays the same.

### Update or uninstall Pitwall

Open **Settings → Updates** to download an update. Review the sessions that will end before confirming the restart.

On Windows, you can also download `pitwall-windows-x64.zip`, its `.sig` and its `.sha256` from the [same release](https://github.com/lima1016/pitwall/releases). Put them in one folder and select the ZIP in **Settings → Updates**.

Quit Pitwall and stop its sessions before reinstalling or uninstalling.

- **Windows** — Use **Settings → Apps → Pitwall → Uninstall**. Settings and session history are kept.
- **macOS** — Run `/Applications/pitwall.app/Contents/MacOS/pitwall init --uninstall` to remove the hooks, then delete the app from Applications.
