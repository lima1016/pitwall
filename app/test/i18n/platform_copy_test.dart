// macOS 화면에 Windows 전용 이름(Windows 설정·알림·계정, 자격 증명 관리자, pitwall.exe, %APPDATA%, Ctrl·Alt)이
// 나오지 않는다. Windows에서는 그대로다.

import 'package:flutter/foundation.dart' show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/api/accounts_types.dart' show AccountCheck;
import 'package:pitwall_app/i18n/en.dart';
import 'package:pitwall_app/i18n/ko.dart';
import 'package:pitwall_app/i18n/strings.dart';

List<String> _copies(Strings d) => [
  d.settingsThemeHint,
  d.settingsNotifyDesc,
  d.setupHint,
  d.codexTemp,
  d.exeNotFoundHint,
  d.diagMarkHint(2),
  d.accCheckMessage(AccountCheck.storage),
];

void main() {
  tearDown(() => debugDefaultTargetPlatformOverride = null);

  test('macOS에서는 Windows 전용 이름을 쓰지 않는다', () {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    final windowsOnly = RegExp(r'Windows|자격 증명|Credential|pitwall\.exe|%APPDATA%|Ctrl|Alt\b');
    for (final d in [ko, en]) {
      for (final c in _copies(d)) {
        expect(c, isNot(matches(windowsOnly)), reason: c);
      }
    }
    expect(ko.settingsNotifyDesc, contains('macOS'));
    expect(en.diagMarkHint(2), contains('Control + Option + F12'));
  });

  test('Windows에서는 지금 문구 그대로다', () {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    expect(ko.settingsThemeHint, 'Windows 설정을 따르거나 직접 고릅니다');
    expect(ko.setupHint, '현재 Windows 계정에만 설치합니다.');
    expect(en.exeNotFoundHint, contains('pitwall.exe'));
    expect(ko.diagMarkHint(2), startsWith('Ctrl + Alt + F12'));
  });
}
