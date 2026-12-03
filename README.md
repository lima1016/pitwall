<h1 align="center">pitwall</h1>

<p align="center"><b>Your pit wall for Claude Code sessions.</b><br>
Every session, every project, one screen. See who is working, who is done, and who is waiting for you.</p>

<p align="center">Windows · Alpha · English / 한국어 · MIT</p>

![pitwall board: sessions grouped by project, one waiting for approval](docs/images/board.png)

## Why

Running several Claude Code sessions means tab-hopping to find the one that stopped to ask you something. pitwall watches them all and puts the ones that need you first.

## Features

- **One board for every session**: live status (*waiting* / *working* / *done*), grouped by project.
- **Approve in place**: answer permission prompts with **Allow** / **Deny**. pitwall never approves on its own.
- **Never miss a prompt**: a "Waiting for you" list and Windows notifications.
- **Start sessions here**: in the project folder or a new git worktree, with tabs and up to 4 terminals side by side.
- **Organize**: drag projects and sessions, sort sessions into folders, rename them.
- **Clean up**: see what Claude Code leaves on disk and remove old files and merged worktrees.
- **Project memory**: view and edit `CLAUDE.md` and `.claude/` rules.
- A small desk pet that reacts to your sessions (bring your own SVG).

![pitwall dashboard: disk used by Claude Code and what can be freed](docs/images/dashboard.png)

## Install

Requires [Claude Code](https://docs.anthropic.com/en/docs/claude-code). In PowerShell:

```powershell
irm https://raw.githubusercontent.com/lima1016/pitwall/main/install.ps1 | iex
```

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
