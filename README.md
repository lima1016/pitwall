# pitwall

> Your pit wall for Claude Code sessions.
> A lightweight control tower that sits next to your IDE: see every session across every project, approve and reply from one screen, and keep each project's memory in view.

**Status:** alpha. Windows only — macOS is not supported. Windows desktop app is usable. UI: English / 한국어 (follows your Windows display language, switchable in Settings).

---

## Why

Running several Claude Code sessions across several projects gets messy quickly:

- You have 3 IDE windows with 3–4 terminals each, and you keep tab-hopping to find out **who is waiting for you**.
- A session sits blocked on a permission prompt or a question for 20 minutes because you didn't notice.
- Each project's `CLAUDE.md` and `.claude/` rules change as you work, and there's no single place to see them.

pitwall is a pit wall for that: one screen to watch every session, answer the ones that need you, and keep moving.

## Features

- **One board for all sessions**: a project → session tree in the sidebar with live status, and the board grouped into *needs you* / *working* / *done*.
- **"Needs you" inbox**: every session waiting on a permission prompt or your answer, at the top of the sidebar and as an orange *N waiting* button in the title bar.
- **Approve in place**: allow or deny permission requests from the app. pitwall never auto-approves.
- **Launch sessions where they belong**: **+ New session** (`N`) or click a project to open its Claude terminal; start in the main folder or a new worktree.
- **Tabs and split view**: session tabs per project (closing a tab stops that session after a confirmation; middle-click works too), up to 4 terminals side by side.
- **Dashboard**: token usage per project and per model (API-equivalent cost shown only as a reference).
- **Project memory & git panel**: view and edit `CLAUDE.md` and `.claude/` rules, see branch, worktrees and recent commits.
- **Notifications**: Windows notification + taskbar flash when a session needs you.
- **Desk pet**: a small pet that reacts to session state; import your own SVG.
- **Scriptable**: `pitwall spawn / wait / send / tail` lets an agent or a script run workers through pitwall (see below).
- Light / dark theme, custom title bar, settings dialog.

## Quick install (Windows)

Requires [Claude Code](https://docs.anthropic.com/en/docs/claude-code) (`claude` on `PATH`). In PowerShell:

```powershell
irm https://raw.githubusercontent.com/lima1016/pitwall/main/install.ps1 | iex
```

This downloads the latest [release](https://github.com/lima1016/pitwall/releases) (checksum-verified), installs it to `%LOCALAPPDATA%\Programs\pitwall`, adds **pitwall** Start menu and desktop shortcuts, registers it under **Settings → Apps** (per-user, no admin rights), and runs `pitwall init` to add the Claude Code hooks (it shows a diff and asks before changing `~/.claude/settings.json`). Run the same command again to update.

Options (set before running): `$env:PITWALL_VERSION = "v0.1.0"` to pin a version, `$env:PITWALL_SKIP_INIT = "1"` to skip the hook step.

Uninstall: **Settings → Apps → pitwall → Uninstall**. It closes pitwall, removes only pitwall's hooks from `~/.claude/settings.json` (after a backup), the shortcuts and the install folder. Your pitwall settings in `~/.pitwall` are kept. Same thing from PowerShell:

```powershell
& "$env:LOCALAPPDATA\Programs\pitwall\uninstall.ps1"
```

## Build from source (Windows)

### 1. Prerequisites

| Tool | Version | Notes |
|---|---|---|
| [Claude Code](https://docs.anthropic.com/en/docs/claude-code) | latest | `claude` must be on `PATH` |
| [Rust](https://rustup.rs) | stable | edition 2024 |
| [Node.js](https://nodejs.org) | 24+ | builds the web UI embedded in the server |
| [Flutter](https://docs.flutter.dev/get-started/install/windows/desktop) | 3.50+ (stable) | Windows desktop target |
| Visual Studio 2022 | — | workload **Desktop development with C++** (needed by Flutter Windows builds) |

Developer Mode is **not** required (the app uses no Flutter plugins).

### 2. Build

In PowerShell:

```powershell
git clone https://github.com/lima1016/pitwall.git
cd pitwall

# web UI (embedded into the server binary)
cd web; npm ci; npm run build; cd ..

# server / CLI  ->  target\release\pitwall.exe
cargo build --release -p pitwall-cli

# desktop app  ->  app\build\windows\x64\runner\Release\
cd app; flutter build windows --release; cd ..
```

### 3. Put both in one folder

The app looks for `pitwall.exe` next to `pitwall_app.exe` and starts the server for you.

```powershell
$dest = "$env:LOCALAPPDATA\Programs\pitwall"
New-Item -ItemType Directory -Force $dest | Out-Null
Copy-Item -Recurse -Force app\build\windows\x64\runner\Release\* $dest
Copy-Item -Force target\release\pitwall.exe $dest
```

### 4. Install the Claude Code hooks (once)

```powershell
& "$env:LOCALAPPDATA\Programs\pitwall\pitwall.exe" init
```

This adds pitwall hooks to `~/.claude/settings.json`. It backs up the file, shows you the diff and asks before writing. The hooks use the **absolute path** of `pitwall.exe`, so run `init` again if you move the folder.

### 5. Run

Start `pitwall_app.exe` from that folder (pin it to the taskbar if you like). Sessions you start from the app, and any `claude` you run in your own terminals after step 4, show up on the board.

Prefer the browser? Run `pitwall.exe` alone — it serves the same board on `http://127.0.0.1` and opens your browser.

### Uninstall

Installed with the one-line installer: **Settings → Apps → pitwall → Uninstall**. For a folder you built yourself:

```powershell
& "<your folder>\pitwall.exe" init --uninstall   # removes only pitwall's hooks
Remove-Item -Recurse "<your folder>"
```

Local data lives in `~/.pitwall` (server) and `%APPDATA%\pitwall` (app settings, pets). Delete them for a clean slate.

### Troubleshooting

- **"서버 실행 파일을 찾을 수 없습니다" (server executable not found)**: `pitwall.exe` is not next to the app. Copy it there, or set `server_exe` in `%APPDATA%\pitwall\app_settings.json`.
- **Port error `os error 10013`**: Windows reserves some port ranges (Hyper-V/WSL). pitwall falls back to a free port automatically; set a fixed one with `pitwall serve --port <n>` if needed.
- **Sessions from your IDE terminal don't appear**: run `pitwall.exe init` and restart those `claude` sessions.

## How it works

```
Claude Code sessions ──(official hooks)──▶ pitwall server (127.0.0.1) ──▶ desktop app / web UI
                    ◀──(PTY, for sessions pitwall launched)──┘
```

- **Observed sessions**: sessions you start yourself (for example in an IDE terminal) report their status through Claude Code hooks. pitwall shows their status and can answer permission requests through the `PermissionRequest` hook.
- **Owned sessions**: sessions launched from pitwall run in a pseudo-terminal that pitwall owns, so you can type into them directly.

See [docs/DESIGN.md](docs/DESIGN.md) for the full design (Korean).

## Scripting pitwall

With pitwall running, the `pitwall` command can start workers, wait for them and read their terminals. It talks to the local server with the token in `~/.pitwall/runtime.json` and never prints it.

```bash
# start two workers in new worktrees and keep their ids
a=$(pitwall spawn --project myapp --worktree feat/login --prompt "fix the login bug")
b=$(pitwall spawn --project myapp --worktree feat/docs --prompt "update the README")

pitwall wait "$a" --until any --timeout 30m   # prints "<id> <status>"
pitwall tail "$a" --bytes 4000                # recent terminal output, raw
pitwall send "$a" "now run the tests" --enter
pitwall sessions --project myapp              # or --json
pitwall stop "$b"                             # no confirmation prompt
```

- `<id>` can be the id `spawn` printed; `wait` keeps following the session after Claude Code reports its own session id.
- `wait --until`: `waiting` (needs permission or input), `idle` (finished a turn), `done` (process ended), `any`.
- Exit codes: 0 ok, 1 other error, 2 bad arguments, 3 pitwall is not running, 4 token rejected, 5 not found, 6 refused, 7 timed out.
- There is no command to answer permission requests: only a person answers them, on the board or in the terminal. `send` refuses a session that is waiting for a permission answer, because typed text could answer the prompt. `--force` overrides that; use it by hand, never in a script.

## Security model

pitwall can start processes and answer permission prompts, so it is built to be boring and safe:

- Listens on `127.0.0.1` only. Never on a public interface.
- Every request needs a random token generated at startup (stored in `~/.pitwall`, never shown in the UI or logs).
- Permission requests are only answered when you click Allow/Deny. No auto-approve path exists.
- `pitwall init` never overwrites your Claude Code settings. It backs them up, shows you the diff, and merges.
- No telemetry.

## Tech stack

- **Server & CLI:** Rust (tokio, axum, portable-pty)
- **Desktop app:** Flutter (Windows)
- **Web UI:** TypeScript, React, Vite, xterm.js

## Roadmap

- [x] M0–M4: hooks, board, owned sessions (PTY), approvals, memory & git panels (web)
- [x] M5: Flutter desktop app — terminal, approvals, sidebar tree, dashboard, split view, notifications, pet, English UI
- [x] Packaged Windows release + one-line installer
- [ ] M6: agent workflow ([milestone](https://github.com/lima1016/pitwall/milestone/8))
  - [x] UI refresh: custom title bar, "needs you" inbox, settings dialog, grouped board, new dashboard and icon
  - [x] `pitwall` CLI for agents and scripts
  - [x] Uninstall from Settings → Apps
  - [ ] Connect Claude Code from the app (no `pitwall init` needed), pet quick panel
  - [ ] Session restore after a restart
  - [ ] Worktree per task (create, merge back, clean up), tray badge and global shortcut
  - [ ] Diff review loop: comment on changed lines and send them to the agent
  - [ ] Optional GitHub integration: start from issues, draft PRs, send failing CI to the agent
- [ ] Later: winget / scoop

macOS is not supported and not planned.

## Not affiliated with Anthropic

pitwall is an independent open-source project. "Claude" and "Claude Code" are trademarks of Anthropic. pitwall works with Claude Code through its public hooks and CLI.

## License

MIT
