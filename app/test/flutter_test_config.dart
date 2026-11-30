// 모든 테스트의 공통 설정. 테스트는 기본 언어를 한국어로 고정한다 (DESIGN.md 8.1 "언어"):
// 기존 테스트가 기대값을 한국어 사전(`ko.x`)으로 쓰고, 영어로 바꾸는 테스트가 다음 테스트에 새지 않게 한다.

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/i18n/strings.dart';

Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  setUp(() => setLanguage(AppLanguage.ko));
  await testMain();
}
