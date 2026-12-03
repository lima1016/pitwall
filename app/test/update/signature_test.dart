// 업데이트 서명 확인: OpenSSL이 만든 서명을 받는지, 바뀐 것을 거부하는지, 공개 키가 CI와 같은지
// (DESIGN.md "코드 서명"의 "업데이트 서명").

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/dart.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/update/signature.dart';

/// OpenSSL 3.2 `openssl pkeyutl -sign -rawin`으로 릴리스 키에서 만든 서명. 메시지는 "test\n" 5바이트.
const vectorMessage = [0x74, 0x65, 0x73, 0x74, 0x0a];
const vectorSignature = 'cqB2HGMsr8RWPOKHMiHsXasMdvNwOL0ozvJkWHnJzkyV6BJbvhgotJWI/j8t1yN7UOzM6fvNr2AqWVNz19PLAQ==';

/// 테스트용 키 쌍(고정 시드)으로 서명한다.
Future<(String publicKey, Uint8List signature)> signWithTestKey(List<int> message, {int seed = 7}) async {
  final ed = DartEd25519();
  final pair = await ed.newKeyPairFromSeed(List.filled(32, seed));
  final pub = await pair.extractPublicKey();
  final sig = await ed.sign(message, keyPair: pair);
  return (base64.encode(pub.bytes), Uint8List.fromList(sig.bytes));
}

void main() {
  final msg = Uint8List.fromList(vectorMessage);

  group('parseSignature', () {
    test('base64 한 줄(앞뒤 공백·줄바꿈 허용)을 64바이트로 푼다', () {
      expect(parseSignature(vectorSignature)?.length, 64);
      expect(parseSignature('  $vectorSignature\r\n')?.length, 64);
    });

    test('base64가 깨졌거나 64바이트가 아니면 null', () {
      for (final bad in [
        '',
        'not base64!!',
        base64.encode(List.filled(63, 1)),
        base64.encode(List.filled(65, 1)),
        '${vectorSignature.substring(0, 40)}\n${vectorSignature.substring(40)}',
      ]) {
        expect(parseSignature(bad), isNull, reason: bad);
      }
    });
  });

  group('verifyUpdateSignature', () {
    test('릴리스 키 목록은 OpenSSL이 만든 서명을 받는다', () async {
      expect(await verifyUpdateSignature(msg, parseSignature(vectorSignature)!), isTrue);
    });

    test('메시지나 서명이 한 바이트라도 다르면 거부한다', () async {
      final sig = parseSignature(vectorSignature)!;
      final other = Uint8List.fromList(msg)..[0] ^= 1;
      expect(await verifyUpdateSignature(other, sig), isFalse);
      expect(await verifyUpdateSignature(Uint8List.fromList(utf8.encode('test')), sig), isFalse);
      for (final i in [0, 31, 32, 63]) {
        final flipped = Uint8List.fromList(sig)..[i] ^= 0x01;
        expect(await verifyUpdateSignature(msg, flipped), isFalse, reason: 'byte $i');
      }
    });

    test('길이가 64가 아닌 서명은 거부한다(예외 없이)', () async {
      expect(await verifyUpdateSignature(msg, Uint8List(63)), isFalse);
      expect(await verifyUpdateSignature(msg, Uint8List(0)), isFalse);
    });

    test('목록의 키 중 하나라도 맞으면 통과, 깨진 키는 건너뛴다', () async {
      final (pub, sig) = await signWithTestKey(msg);
      final (otherPub, _) = await signWithTestKey(msg, seed: 9);
      expect(await verifyUpdateSignature(msg, sig, keys: [otherPub, pub]), isTrue);
      final withBroken = [
        '!!',
        base64.encode(const [1, 2]),
        pub,
      ];
      expect(await verifyUpdateSignature(msg, sig, keys: withBroken), isTrue);
      expect(await verifyUpdateSignature(msg, sig, keys: [otherPub]), isFalse);
      expect(await verifyUpdateSignature(msg, sig, keys: const []), isFalse);
      expect(await verifyUpdateSignature(msg, sig), isFalse, reason: '테스트 키는 릴리스 키 목록에 없다');
    });

    test('큰 zip(별도 isolate)도 같은 결과', () async {
      final big = Uint8List(3 * 1024 * 1024)..[12345] = 7;
      final (pub, sig) = await signWithTestKey(big);
      expect(await verifyUpdateSignature(big, sig, keys: [pub]), isTrue);
      final changed = Uint8List.fromList(big)..[big.length - 1] = 1;
      expect(await verifyUpdateSignature(changed, sig, keys: [pub]), isFalse);
    });
  });

  test('CI가 확인에 쓰는 공개 키 PEM이 앱 목록에 있다', () {
    final pem = File('../.github/update-signing-key.pub.pem').readAsStringSync();
    final body = pem.split('\n').where((l) => l.isNotEmpty && !l.startsWith('-----')).join();
    final der = base64.decode(body);
    // Ed25519 SubjectPublicKeyInfo: 12바이트 머리 + 32바이트 키.
    expect(der.length, 44);
    expect(der.sublist(0, 12), [0x30, 0x2a, 0x30, 0x05, 0x06, 0x03, 0x2b, 0x65, 0x70, 0x03, 0x21, 0x00]);
    expect(updateSigningKeys, contains(base64.encode(der.sublist(12))));
    for (final k in updateSigningKeys) {
      expect(base64.decode(k).length, 32, reason: k);
    }
  });
}
