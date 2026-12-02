# pitwall

> Your pit wall for Claude Code sessions.

One screen for every Claude Code session across your projects: see who is working and who is waiting for you, answer permission prompts, and jump into any session's terminal.

**Windows only** (macOS is not supported). Alpha. UI in English / 한국어.

## Features

- **Every session on one board**, grouped into *needs you* / *working* / *done*, updated live.
- **"Needs you" inbox**: sessions waiting on a permission prompt or your answer, plus a Windows notification.
- **Approve in place**: Allow / Deny from the app. pitwall never approves on its own.
- **Start sessions from the app** in a project folder or a new git worktree, with tabs and up to 4 terminals side by side. Paste images into Claude Code with `Alt+V` (or `Ctrl+V`).
- **Dashboard**: see what Claude Code leaves on disk and clean up old files and merged worktrees, plus pitwall's own memory and terminal status.
- **Project memory**: view and edit `CLAUDE.md` and `.claude/` rules.
- A small desk pet that reacts to your sessions (bring your own SVG).

## Install

Requires [Claude Code](https://docs.anthropic.com/en/docs/claude-code). In PowerShell:

```powershell
irm https://raw.githubusercontent.com/lima1016/pitwall/main/install.ps1 | iex
```
<img width="1913" height="1039" alt="image" src="https://github.com/user-attachments/assets/91555a33-db86-401f-b213-84434821613d" />
<img width="1916" height="1030" alt="image" src="https://github.com/user-attachments/assets/a546f839-eea7-49c2-814d-17f11c1d1dac" />
<img width="890" height="633" alt="image" src="https://github.com/user-attachments/assets/5adb330f-bbc0-4c6b-81d8-ca2c5a5159c7" />
<img width="987" height="703" alt="image" src="https://github.com/user-attachments/assets/397ef840-15d7-4241-b559-e13d68980f80" />



Then start **pitwall** from the desktop or Start menu.

**Update:** when a new release is out, pitwall shows an **Update** button (top bar, or Settings → General). One click downloads it, checks its sha256, swaps it in and restarts the app — no PowerShell involved. If the swap cannot finish, the previous version stays. If your network blocks the download, get `pitwall-windows-x64.zip` from the [releases page](https://github.com/lima1016/pitwall/releases) and use Settings → General → **Install from zip**. Running the install command again also works.

The installer connects pitwall to Claude Code by adding hooks to `~/.claude/settings.json`. It shows you the change and asks first, keeps a backup, and leaves your other settings alone.

**Uninstall:** Settings → Apps → pitwall → Uninstall.

## Privacy & safety

- Runs only on your machine (`127.0.0.1`), protected by a random token. No telemetry.
- The only outside connections are for updates and for accounts you connect:
  - Updates: at startup and then every 6 hours, the app asks GitHub for the latest release (no token or personal data), and when you click **Update** it downloads that release's zip and `.sha256`. Turn the check off in Settings → General.
  - Connected accounts (GitHub, GitLab, Jira): only after you register one in Settings. The server then talks only to the addresses you registered, and tokens stay in Windows Credential Manager.
- Permission requests are answered only when you click.

## Code signing policy

Windows release binaries (`pitwall.exe`, `pitwall_app.exe`) are currently unsigned, so SmartScreen or endpoint security may warn on first run. Signing through the SignPath Foundation may be added later. Each release's notes say whether it is signed.

- When signing is enabled, only binaries built by this repository's GitHub Actions release workflow from a `v*` tag are signed. Third-party files in the zip (Flutter engine, VC++ runtime) are shipped unchanged.
- Committers and reviewers: [lima1016](https://github.com/lima1016). Changes from other contributors are reviewed before merge.
- Approvers: [lima1016](https://github.com/lima1016). Every signing request is approved by hand.
- Privacy: pitwall does not send your data anywhere. Its only network traffic outside your machine is the update check to `api.github.com`, downloading a release from GitHub when you click **Update**, and requests to the GitHub, GitLab or Jira addresses you register as connected accounts (see above).

## More

- [Build from source](docs/building.md)
- [Scripting with the `pitwall` CLI](docs/cli.md)
- [Roadmap](https://github.com/lima1016/pitwall/milestones) · [Design (Korean)](docs/DESIGN.md)

Not affiliated with Anthropic. "Claude" and "Claude Code" are trademarks of Anthropic.

## License

MIT
