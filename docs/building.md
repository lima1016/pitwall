# Building pitwall from source (Windows)


## 1. Prerequisites

| Tool | Version | Notes |
|---|---|---|
| [Claude Code](https://docs.anthropic.com/en/docs/claude-code) | latest | `claude` must be on `PATH` |
| [Rust](https://rustup.rs) | stable | edition 2024 |
| [Node.js](https://nodejs.org) | 24+ | builds the web UI embedded in the server |
| [Flutter](https://docs.flutter.dev/get-started/install/windows/desktop) | 3.50+ (stable) | Windows desktop target |
| Visual Studio 2022 | — | workload **Desktop development with C++** (needed by Flutter Windows builds) |

Developer Mode is **not** required (the app uses no Flutter plugins).

## 2. Build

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

## 3. Put both in one folder

The app looks for `pitwall.exe` next to `pitwall_app.exe` and starts the server for you.

```powershell
$dest = "$env:LOCALAPPDATA\Programs\pitwall"
New-Item -ItemType Directory -Force $dest | Out-Null
Copy-Item -Recurse -Force app\build\windows\x64\runner\Release\* $dest
Copy-Item -Force target\release\pitwall.exe $dest
```

## 4. Install the Claude Code hooks (once)

```powershell
& "$env:LOCALAPPDATA\Programs\pitwall\pitwall.exe" init
```

This adds pitwall hooks to `~/.claude/settings.json`. It backs up the file, shows you the diff and asks before writing. The hooks use the **absolute path** of `pitwall.exe`, so run `init` again if you move the folder.

## 5. Run

Start `pitwall_app.exe` from that folder (pin it to the taskbar if you like). Sessions you start from the app, and any `claude` you run in your own terminals after step 4, show up on the board.

Prefer the browser? Run `pitwall.exe` alone — it serves the same board on `http://127.0.0.1` and opens your browser.

## Uninstall

Installed with the one-line installer: **Settings → Apps → pitwall → Uninstall**. For a folder you built yourself:

```powershell
& "<your folder>\pitwall.exe" init --uninstall   # removes only pitwall's hooks
Remove-Item -Recurse "<your folder>"
```

Local data lives in `~/.pitwall` (server) and `%APPDATA%\pitwall` (app settings, pets). Delete them for a clean slate.

## Troubleshooting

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

See [DESIGN.md](DESIGN.md) for the full design (Korean).

## Tech stack

- **Server & CLI:** Rust (tokio, axum, portable-pty)
- **Desktop app:** Flutter (Windows)
- **Web UI:** TypeScript, React, Vite, xterm.js
