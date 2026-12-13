"""zip에 SSH 서명(.sshsig)을 붙인다: python3 sshsig.py <openssl 3> <ed25519 비밀 키 PEM> <zip>

install.ps1과 install.sh가 쓴다. macOS 기본 openssl(LibreSSL)은 ed25519 .sig를 확인하지 못하지만 기본 ssh-keygen은
이 형식을 확인한다. 키는 .sig와 같고, 이 스크립트는 키를 읽지 않고 openssl에 경로만 넘긴다.
형식: https://github.com/openssh/openssh-portable/blob/master/PROTOCOL.sshsig
"""

import base64
import hashlib
import os
import struct
import subprocess
import sys
import tempfile

NAMESPACE = b"pitwall-release"


def string(b):
    return struct.pack(">I", len(b)) + b


def main(openssl, key, path):
    der = subprocess.run([openssl, "pkey", "-in", key, "-pubout", "-outform", "DER"], check=True, capture_output=True).stdout
    if len(der) != 44:
        raise SystemExit("not an ed25519 key")
    public = string(b"ssh-ed25519") + string(der[-32:])
    with open(path, "rb") as f:
        digest = hashlib.file_digest(f, "sha512").digest() if hasattr(hashlib, "file_digest") else hashlib.sha512(f.read()).digest()
    head = string(NAMESPACE) + string(b"") + string(b"sha512")
    with tempfile.TemporaryDirectory() as tmp:
        blob, raw = os.path.join(tmp, "blob"), os.path.join(tmp, "raw")
        with open(blob, "wb") as f:
            f.write(b"SSHSIG" + head + string(digest))
        subprocess.run([openssl, "pkeyutl", "-sign", "-rawin", "-inkey", key, "-in", blob, "-out", raw], check=True)
        with open(raw, "rb") as f:
            signature = f.read()
    if len(signature) != 64:
        raise SystemExit(f"unexpected signature length: {len(signature)}")
    body = b"SSHSIG" + struct.pack(">I", 1) + string(public) + head + string(string(b"ssh-ed25519") + string(signature))
    text = base64.b64encode(body).decode()
    lines = [text[i : i + 70] for i in range(0, len(text), 70)]
    with open(path + ".sshsig", "w", newline="\n") as f:
        f.write("\n".join(["-----BEGIN SSH SIGNATURE-----", *lines, "-----END SSH SIGNATURE-----", ""]))


if __name__ == "__main__":
    main(*sys.argv[1:])
