# Build Pitwall on Windows x64

To use a published build, follow the [installation guide](../README.md#install). To work on the Flutter UI, see the [app development guide](../app/README.md).

## Prerequisites

- [Rust stable](https://rustup.rs) with Cargo and the MSVC toolchain
- [Flutter](https://docs.flutter.dev/get-started/install/windows/desktop) with Windows desktop support (CI uses 3.50.1)
- Visual Studio 2022 with **Desktop development with C++**
- Git, plus `claude` or `codex` on your PATH to run agent sessions

Run `flutter doctor -v` to check the Windows toolchain.

## Build and launch

In PowerShell, clone the repository and build the local server, hook helper and desktop app. The commands below keep the binaries in the build directory so you can leave an existing installation in place.

```powershell
git clone https://github.com/lima1016/pitwall.git
cd pitwall
cargo build --locked --release -p pitwall-cli -p pitwall-hook
Set-Location app
flutter pub get
flutter build windows --release
Set-Location ..
$runner = Resolve-Path 'app\build\windows\x64\runner\Release'
Copy-Item target\release\pitwall.exe, target\release\pitwall-hook.exe -Destination $runner
& "$runner\pitwall_app.exe"
```

Quit any running installation first. Local builds can share settings and session history with the installed app. The desktop app looks for `pitwall.exe` next to its own executable and starts the server.

## Connect a CLI

In **Settings → Agents & accounts**, choose a tool and review the proposed hook changes. You can also run `& "$runner\pitwall.exe" init` in the same PowerShell session. Codex requires approval in `/hooks`. Restart the CLI after connecting.

- Sessions in an IDE or external terminal report status through hooks. Their terminal stays in the original application.
- Sessions launched from Pitwall run in a pseudo-terminal. The desktop app can display their output and send input.

To disconnect the hooks, run `& "$runner\pitwall.exe" init --uninstall` before removing your build. If you also use a published installation, check its connection settings afterwards.

## Verify a change

From the repository root, run the checks for the Rust workspace and the [Flutter checks](../app/README.md#checks).

```powershell
cargo fmt --all -- --check
cargo clippy --workspace --locked -- -D warnings
cargo test --workspace --locked
```

Base feature branches on `develop` and target `develop` in pull requests. Include a screenshot for visible changes and remove any private project data.

## Troubleshooting

- **Server executable missing** — Repeat the copy step after a clean build. The app also checks `server_exe` in `%APPDATA%\pitwall\app_settings.json` and then PATH.
- **Port error 10013** — Windows can reserve port ranges for Hyper-V or WSL. Pitwall tries a free port automatically. To choose one manually, run `& "$runner\pitwall.exe" serve --port <n>` with an available port number.
- **External sessions missing** — Check the hook status for the CLI you launched, then start a fresh session.

See the [architecture and protocol notes](DESIGN.md) in Korean.
