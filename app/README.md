# Pitwall desktop app

This Flutter app connects to the local Rust server on Windows and macOS. See the [project overview](../README.md) for installation and the [Windows build guide](../docs/building.md) for a complete build.

## Run from source

Start the server from the repository root in one terminal.

```sh
cargo run --locked -p pitwall-cli
```

In a second terminal, run the app from the repository root.

```sh
cd app
flutter pub get
flutter run -d windows
```

On an Apple Silicon Mac, use `flutter run -d macos`. Quit any installed copy before testing so you can tell which server the app is using.

## Checks

Run these commands from `app/`.

```sh
flutter analyze
flutter test
```

## Where to make changes

- [UI](lib/ui/) contains the session board, terminal views and settings.
- [API](lib/api/) handles local server discovery, HTTP and WebSocket events.
- [Translations](lib/i18n/) contains the English and Korean interface text.
- [Updates](lib/update/) checks releases and verifies downloads. The in-app release notes and GitHub release descriptions share [one bilingual file](assets/release_notes.json).
