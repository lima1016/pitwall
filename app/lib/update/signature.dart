// 업데이트 서명 확인 (DESIGN.md "코드 서명"의 "업데이트 서명").
// 릴리스 CI가 zip 바이트 전체에 ed25519로 서명해 `<zip>.sig`(64바이트 서명의 base64 한 줄)를 올린다.
// 앱은 아래 공개 키 중 하나로 서명이 맞을 때만 업데이트한다. sha256과 달리 GitHub 계정이 털려도 바꿀 수 없다.

import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:cryptography/dart.dart';

/// 릴리스 서명 공개 키(32바이트 raw, base64). 키를 바꿀 때는 새 키를 더한 릴리스를 먼저 내보낸다.
/// `.github/update-signing-key.pub.pem`(CI 확인용)과 같아야 한다(테스트가 본다).
const updateSigningKeys = <String>['CFsLejgqJ3O8rHtf0Q2qCAfq1zKcLHKJDLgx3cCQ5MI='];

/// `.sig` 파일 상한.
const maxSigBytes = 4 * 1024;

const _signatureLength = 64;
const _publicKeyLength = 32;

/// 이보다 크면 별도 isolate에서 확인한다(릴리스 zip은 수십 MB라 UI 스레드에서 끊긴다).
const _verifyInIsolateBytes = 1 << 20;

/// `.sig` 내용(base64 한 줄, 앞뒤 공백 허용)을 서명 바이트로 푼다. 깨졌거나 64바이트가 아니면 null.
Uint8List? parseSignature(String text) {
  try {
    final bytes = base64.decode(text.trim());
    return bytes.length == _signatureLength ? bytes : null;
  } on FormatException {
    return null;
  }
}

/// [message] 전체에 대한 [signature]가 [keys] 중 하나로 맞으면 true. 어떤 이상도 false다(예외를 던지지 않는다).
Future<bool> verifyUpdateSignature(
  Uint8List message,
  Uint8List signature, {
  List<String> keys = updateSigningKeys,
}) {
  if (signature.length != _signatureLength) return Future.value(false);
  return message.length > _verifyInIsolateBytes
      ? Isolate.run(() => _verify(message, signature, keys))
      : _verify(message, signature, keys);
}

Future<bool> _verify(Uint8List message, Uint8List signature, List<String> keys) async {
  final ed = DartEd25519();
  for (final k in keys) {
    final List<int> pub;
    try {
      pub = base64.decode(k);
    } on FormatException {
      continue;
    }
    if (pub.length != _publicKeyLength) continue;
    try {
      final ok = await ed.verify(
        message,
        signature: Signature(signature, publicKey: SimplePublicKey(pub, type: KeyPairType.ed25519)),
      );
      if (ok) return true;
    } catch (_) {
      // 깨진 키·서명은 맞지 않은 것으로 본다.
    }
  }
  return false;
}
