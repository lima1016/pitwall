<p align="center"><img src="app/macos/Runner/Assets.xcassets/AppIcon.appiconset/app_icon_128.png" width="68" alt=""></p>
<h1 align="center">Pitwall</h1>
<p align="center"><strong>One desktop board for Claude Code and Codex CLI.</strong><br>See which sessions need you. Answer requests without switching terminals.</p>
<p align="center"><a href="#install">Install</a> · <a href="docs/setup.md">Setup guide</a> · <a href="README.ko.md">한국어</a> · <a href="https://github.com/lima1016/pitwall/releases/latest">Downloads</a></p>

![Review a test command, approve it and check the team channel](docs/images/demo.gif)

*Captured with sample data. Click any screenshot to enlarge.*

<table>
<tr>
  <td width="50%" valign="top">
    <a href="docs/images/split.png"><img src="docs/images/split.png" alt="Split terminals"></a><br>
    <strong>Split terminals</strong><br>Run Claude Code and Codex side by side in up to four panes.
  </td>
  <td width="50%" valign="top">
    <a href="docs/images/trees.png"><img src="docs/images/trees.png" alt="Git worktrees"></a><br>
    <strong>Git worktrees</strong><br>Give each task its own checkout and see which session owns each branch.
  </td>
</tr>
<tr>
  <td width="50%" valign="top">
    <a href="docs/images/team.png"><img src="docs/images/team.png" alt="Team channels"></a><br>
    <strong>Team channels</strong><br>Assign implementation and review to different agents in one channel.
  </td>
  <td width="50%" valign="top">
    <a href="docs/images/approvals.png"><img src="docs/images/approvals.png" alt="Approvals"></a><br>
    <strong>Approvals</strong><br>Review a command from any project before you allow or deny it.
  </td>
</tr>
<tr>
  <td width="50%" valign="top">
    <a href="docs/images/jira.png"><img src="docs/images/jira.png" alt="Jira"></a><br>
    <strong>Jira</strong><br>Read an assigned issue and check its status alongside your work.
  </td>
  <td width="50%" valign="top">
    <a href="docs/images/dashboard.png"><img src="docs/images/dashboard.png" alt="Dashboard"></a><br>
    <strong>Dashboard</strong><br>Check resource usage and see which caches you can clear.
  </td>
</tr>
</table>

## Install

Start with Claude Code or Codex CLI. Review the [Windows](install.ps1) or [macOS](install.sh) installer before running it.

**Windows x64 · PowerShell**

```powershell
irm https://raw.githubusercontent.com/lima1016/pitwall/main/install.ps1 | iex
```

**macOS 12+ · Apple Silicon (preview, not notarized)**

```sh
curl -fsSL https://raw.githubusercontent.com/lima1016/pitwall/main/install.sh | sh
```

Connect your CLI in **Settings → Agents & accounts**. For Codex, approve the hooks in `/hooks`, then start a new session.

[Setup & privacy](docs/setup.md) · [Build](docs/building.md) · [CLI](docs/cli.md) · [Report an issue](https://github.com/lima1016/pitwall/issues/new) · [MIT](LICENSE)

