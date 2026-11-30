// 모든 테스트의 공통 설정. 테스트는 기본 언어를 한국어로 고정한다 (DESIGN.md 8.1 "언어"):
// 기존 테스트가 기대값을 한국어 사전(`ko.x`)으로 쓰고, 영어로 바꾸는 테스트가 다음 테스트에 새지 않게 한다.
// 접근성 "애니메이션 줄이기"도 켠다: 작업 중 고리처럼 끝없이 도는 표시가 멈춰 있어야 pumpAndSettle이 끝난다
// (도는 동작은 test/ui/run_spinner_test.dart가 끄고 확인한다). 켜져 있으면 AnimationController의 forward도
// 빨리 끝나므로, 움직임 시간을 재는 테스트는 그 안에서 `accessibilityFeaturesTestValue`를 다시 정한다.

import 'dart:async';

import 'package:flutter/foundation.dart' show BindingBase;
import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/i18n/strings.dart';

Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  // 위젯 테스트가 있는 파일에서만 (testWidgets가 선언될 때 바인딩을 만든다). 순수 test() 파일에서 바인딩을 만들면
  // 테스트 바인딩이 실제 HTTP를 막는다.
  TestWidgetsFlutterBinding? binding() =>
      BindingBase.debugBindingType() == null ? null : TestWidgetsFlutterBinding.instance;
  setUp(() {
    setLanguage(AppLanguage.ko);
    binding()?.platformDispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(disableAnimations: true);
  });
  tearDown(() => binding()?.platformDispatcher.clearAccessibilityFeaturesTestValue());
  await testMain();
}
