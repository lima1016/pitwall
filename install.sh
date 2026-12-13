#!/bin/sh
# pitwall installer for macOS (Apple Silicon).
#
#   curl -fsSL https://raw.githubusercontent.com/lima1016/pitwall/main/install.sh | sh
#
# Downloads the latest GitHub Release zip, checks its sha256 and signature, installs pitwall.app to /Applications
# (or ~/Applications if that is not writable) and runs `pitwall init` (shows a diff and asks before
# touching ~/.claude/settings.json). Run it again to update.
#
# The app is ad-hoc signed, not notarized. Files fetched with curl carry no quarantine flag, so
# Gatekeeper does not block it; a zip downloaded with a browser would be blocked.
#
# Optional environment variables:
#   PITWALL_VERSION      tag to install (e.g. v0.9.0). Default: latest release.
#   PITWALL_INSTALL_DIR  folder to put pitwall.app in. Default: /Applications
#   PITWALL_SKIP_INIT=1  do not run `pitwall init`
#   PITWALL_ZIP          install from a local zip instead of downloading (for testing)

set -eu

repo='lima1016/pitwall'
asset='pitwall-macos-arm64.zip'
# Release signing key, the same one as .github/update-signing-key.pub.pem.
signer='AAAAC3NzaC1lZDI1NTE5AAAAIAhbC3o4KidzvKx7X9ENqggH6tcynCxyiQy4Md3AkOTC'
tmp=''
staged=''

fail() {
  echo "pitwall: $*" >&2
  exit 1
}

cleanup() {
  [ -z "$tmp" ] || rm -rf "$tmp"
  [ -z "$staged" ] || rm -rf "$staged"
}

# Everything runs from main, called on the last line, so a cut-off download runs nothing.
main() {
  [ "$(uname -s)" = Darwin ] || fail 'this installer is for macOS. On Windows use install.ps1.'
  [ "$(sysctl -n hw.optional.arm64 2>/dev/null || echo 0)" = 1 ] || fail 'pitwall needs a Mac with Apple Silicon.'
  [ "$(sw_vers -productVersion | cut -d. -f1)" -ge 12 ] || fail 'pitwall needs macOS 12 or later.'

  if [ -n "${PITWALL_INSTALL_DIR:-}" ]; then
    dir=$PITWALL_INSTALL_DIR
  elif [ -w /Applications ]; then
    dir=/Applications
  else
    dir=$HOME/Applications
  fi
  mkdir -p "$dir"
  dir=$(cd "$dir" && pwd)
  app=$dir/pitwall.app
  if [ -e "$app" ] && [ ! -f "$app/Contents/MacOS/pitwall_app" ]; then
    fail "$app exists and is not pitwall; refusing to replace it."
  fi
  check_not_running

  trap cleanup EXIT
  trap 'exit 1' HUP INT TERM
  tmp=$(mktemp -d)
  zip=$tmp/$asset
  if [ -n "${PITWALL_ZIP:-}" ]; then
    echo "pitwall: using local zip $PITWALL_ZIP"
    cp "$PITWALL_ZIP" "$zip"
  else
    if [ -n "${PITWALL_VERSION:-}" ]; then
      url=https://github.com/$repo/releases/download/$PITWALL_VERSION/$asset
    else
      url=https://github.com/$repo/releases/latest/download/$asset
    fi
    echo "pitwall: downloading ${PITWALL_VERSION:-the latest release}..."
    curl -fsSL -o "$zip" "$url" ||
      fail "could not download $url. A new release gets its macOS build a few minutes later; try again soon."
    # Fail closed: never install a download that could not be verified.
    curl -fsSL -o "$zip.sha256" "$url.sha256" || fail "could not download $url.sha256; refusing to install."
    want=$(cut -d' ' -f1 "$zip.sha256")
    got=$(shasum -a 256 "$zip" | cut -d' ' -f1)
    [ "$want" = "$got" ] || fail "checksum mismatch (expected $want, got $got)."
    # The checksum comes from the same place as the zip, so it only catches a broken download.
    # The signature shows that the zip was built by the pitwall release workflow.
    curl -fsSL -o "$zip.sshsig" "$url.sshsig" || fail "could not download $url.sshsig; refusing to install."
    echo "pitwall namespaces=\"pitwall-release\" ssh-ed25519 $signer" > "$tmp/signers"
    /usr/bin/ssh-keygen -Y verify -f "$tmp/signers" -I pitwall -n pitwall-release -s "$zip.sshsig" < "$zip" >/dev/null 2>&1 ||
      fail 'the signature does not match; this is not a pitwall release. Nothing was changed.'
    echo 'pitwall: checksum and signature OK'
  fi

  # Unpack next to the old app (same volume), then swap with renames. Unpacking over the old bundle
  # would leave its files behind and break the signature.
  staged=$(mktemp -d "$dir/.pitwall-install.XXXXXX")
  ditto -x -k "$zip" "$staged"
  [ -f "$staged/pitwall.app/Contents/MacOS/pitwall_app" ] || fail 'the zip does not contain pitwall.app.'
  codesign --verify --deep --strict "$staged/pitwall.app" || fail 'the app signature is broken; nothing was changed.'
  check_not_running
  if [ -e "$app" ]; then
    mv "$app" "$staged/old.app"
  fi
  if ! mv "$staged/pitwall.app" "$app"; then
    [ ! -e "$staged/old.app" ] || mv "$staged/old.app" "$app"
    fail 'could not move the new version into place; the previous version was kept.'
  fi
  echo "pitwall: installed $app"

  # stdin is the script itself under `curl | sh`, so ask on the terminal.
  if [ "${PITWALL_SKIP_INIT:-}" != 1 ]; then
    if (: </dev/tty) 2>/dev/null; then
      "$app/Contents/MacOS/pitwall" init </dev/tty ||
        echo 'pitwall: installed, but hook setup did not finish. Check Claude Code and Codex in Settings.'
    else
      echo 'pitwall: no terminal to ask on. Check Claude Code and Codex connections in Settings.'
    fi
  fi
  echo "pitwall: done. Start it with: open \"$app\""
}

# Stopping the server would end the sessions in it, so leave that to the user.
check_not_running() {
  if ps -axo comm= | grep -qxF -e "$app/Contents/MacOS/pitwall_app" -e "$app/Contents/MacOS/pitwall"; then
    fail 'pitwall is running. Quit it with "Stop all sessions too", then run this again. Nothing was changed.'
  fi
}

main
