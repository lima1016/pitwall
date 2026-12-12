#!/bin/bash
# install.sh의 확인 절차를 일회용 키와 가짜 pitwall.app으로 시험한다 (macOS, CI). 진짜 서명 키는 쓰지 않는다.
set -euo pipefail
cd "$(dirname "$0")/.."
openssl=$(brew --prefix openssl@3)/bin/openssl
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
asset=pitwall-macos-arm64.zip
served=$t/latest/download
mkdir -p "$served" "$t/app/pitwall.app/Contents/MacOS"

cp /usr/bin/true "$t/app/pitwall.app/Contents/MacOS/pitwall_app"
cat > "$t/app/pitwall.app/Contents/Info.plist" <<'P'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict><key>CFBundleExecutable</key><string>pitwall_app</string><key>CFBundleIdentifier</key><string>test.pitwall</string></dict></plist>
P
codesign --force --deep --sign - "$t/app/pitwall.app"
(cd "$t/app" && ditto -c -k --keepParent pitwall.app "$served/$asset")
sum() { (cd "$served" && shasum -a 256 "$asset" > "$asset.sha256"); }

"$openssl" genpkey -algorithm ed25519 -out "$t/key.pem"
"$openssl" genpkey -algorithm ed25519 -out "$t/other.pem"
# PEM 공개 키 -> ssh 공개 키 본문.
pub=$("$openssl" pkey -in "$t/key.pem" -pubout -outform DER | python3 -c '
import base64, sys
k = sys.stdin.buffer.read()[-32:]
print(base64.b64encode(b"\0\0\0\x0bssh-ed25519\0\0\0\x20" + k).decode())')
sed -e "s|^signer=.*|signer='$pub'|" -e "s|https://github.com/\$repo/releases|file://$t|" install.sh > "$t/install.sh"
grep -q "$pub" "$t/install.sh"
grep -q "url=file://$t/latest/download" "$t/install.sh"

run() {
  rm -rf "$t/to"
  PITWALL_INSTALL_DIR=$t/to PITWALL_SKIP_INIT=1 PITWALL_VERSION='' sh "$t/install.sh" > "$t/out" 2>&1
}
refused() {
  if run; then cat "$t/out"; echo "FAIL: installed: $1"; exit 1; fi
  grep -q "$2" "$t/out" || { cat "$t/out"; echo "FAIL: wrong reason: $1"; exit 1; }
  [ ! -e "$t/to/pitwall.app" ] || { echo "FAIL: app left behind: $1"; exit 1; }
  echo "ok: refused: $1"
}

sum
python3 .github/sshsig.py "$openssl" "$t/key.pem" "$served/$asset"
run || { cat "$t/out"; echo 'FAIL: good release was refused'; exit 1; }
[ -x "$t/to/pitwall.app/Contents/MacOS/pitwall_app" ]
echo 'ok: good release installed'

cp "$served/$asset.sshsig" "$t/good.sshsig"
python3 .github/sshsig.py "$openssl" "$t/other.pem" "$served/$asset"
refused 'signed with another key' 'signature'

rm "$served/$asset.sshsig"
refused 'no signature' 'sshsig'

# 파일과 sha256을 같이 바꾼 경우: sha256만으로는 못 막는다.
cp "$t/good.sshsig" "$served/$asset.sshsig"
echo x >> "$t/app/pitwall.app/Contents/MacOS/extra"
codesign --force --deep --sign - "$t/app/pitwall.app" 2>/dev/null || true
rm "$served/$asset"
(cd "$t/app" && ditto -c -k --keepParent pitwall.app "$served/$asset")
sum
refused 'zip and sha256 both replaced' 'signature'
