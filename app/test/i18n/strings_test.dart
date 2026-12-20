// 화면 문구 사: 두 사전이 같은 키를 갖고(컴파일로 보장), 함수형 문구가 언어마다 맞게 나온다.

import 'dart:io';

import 'package:flutter/foundation.dart' show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/api/maintenance.dart' show DiskItemId;
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/i18n/en.dart';
import 'package:pitwall_app/i18n/ko.dart';
import 'package:pitwall_app/i18n/strings.dart';

final _hangul = RegExp(r'[ㄱ-ㆎ가-힣]');

void main() {
  test('테스트 기본 언어는 한국어다', () {
    expect(currentLanguage, AppLanguage.ko);
    expect(L, same(ko));
  });

  test('setLanguage로 현재 사전이 바뀐다', () {
    setLanguage(AppLanguage.en);
    expect(currentLanguage, AppLanguage.en);
    expect(L.permAllow, 'Allow');
    setLanguage(AppLanguage.ko);
    expect(L.permAllow, '허용');
  });

  test('상태 이름: 모든 상태에 두 언어 모두 비어 있지 않고 영어에는 한글이 없다', () {
    for (final s in Status.values) {
      for (final dict in [ko, en]) {
        expect(dict.status(s), isNotEmpty, reason: '$s');
        expect(dict.navStatus(s), isNotEmpty, reason: '$s');
      }
      expect(en.status(s), isNot(matches(_hangul)), reason: '$s');
      expect(en.navStatus(s), isNot(matches(_hangul)), reason: '$s');
    }
    expect(en.status(Status.needsPermission), 'Needs permission');
    expect(en.navStatus(Status.needsPermission), 'Needs approval');
    expect(en.status(Status.unknown), 'Unknown');
    // 한국어 상태 이름은 사이드바 줄·카드·웹이 같은 한 벌 (DESIGN.md 13장 2026-12-01).
    expect([for (final s in Status.values) ko.status(s)], [
      for (final s in Status.values) ko.navStatus(s),
    ]);
    expect(ko.status(Status.starting), '준비됨');
    expect(en.status(Status.starting), 'Ready');
    expect(ko.status(Status.needsPermission), '승인 대기');
    expect(ko.status(Status.idle), '응답 완료');
    expect(ko.status(Status.ended), '종료됨');
  });

  test('개수 문구: 영어는 단수·복수를 가른다, 한국어는 그대로', () {
    expect(en.exitTitle(1), '1 session is running');
    expect(en.exitTitle(3), '3 sessions are running');
    expect(en.notifyMany(2), '2 sessions need you');
    expect(en.notifyMore(4), '+4 more');
    expect(en.petBubblePermission(1), '1 needs approval');
    expect(en.petBubblePermission(2), '2 need approval');
    expect(en.petBubbleInput(1), '1 needs input');
    expect(en.petBubbleInput(5), '5 need input');
    expect(en.petBubbleMixed(3), '3 waiting');
    expect(en.projectHomeFinished(1), startsWith('1 finished session can'));
    expect(en.projectHomeFinished(2), startsWith('2 finished sessions can'));
    expect(en.waitingCount(2), '2 waiting');

    expect(ko.exitTitle(1), '세션 1개가 실행 중입니다');
    expect(ko.notifyMany(2), '세션 2개를 확인하세요');
    expect(ko.petBubblePermission(2), '승인 대기 2개');
    expect(ko.projectHomeFinished(3), '끝난 세션 3개는 왼쪽 목록에서 열 수 있습니다.');
  });

  test('이름·메시지 인자 문구', () {
    expect(en.stopConfirm('app'), startsWith('Stop "app"'));
    expect(en.resume('app · 1234'), 'Back to app · 1234');
    expect(en.quickStartFailed('app', 'boom'), 'Could not start a session in app: boom');
    // 정리 결과: 전체 대비 지운 수, 사용 중이라 못 지운 수 (없으면 그 문장은 뺀다).
    expect(ko.diskFreed('3.7 MB'), '3.7 MB 비움');
    expect(ko.diskFreedDetail(5, 2), '파일 5개 · 사용 중 2개 건너뜀');
    expect(ko.diskFreedDetail(5, 0), '파일 5개');
    expect(en.diskFreed('3.7 MB'), 'Freed 3.7 MB');
    expect(en.diskFreedDetail(5, 2), '5 files · 2 in use, skipped');
    expect(en.diskFreedDetail(1, 0), '1 file');
    // 기간은 "그보다 오래된" 뜻이 보이게.
    expect(ko.diskDays(3), '3일 넘음');
    expect(en.diskDays(3), '3d+');
    expect(en.panelTitle('web'), 'web project panel');
    expect(en.petErrTooLarge('20MB'), 'The SVG is too large (max 20MB).');
    expect(en.petFadeValue(35), '35%');
    expect(ko.petFade, '흐리게');
    expect(ko.resume('app'), 'app(으)로 돌아가기');
    expect(ko.petErrTooLarge('20MB'), 'SVG가 너무 큽니다 (최대 20MB).');
  });

  test('언어 중립 문구는 두 사전이 같다', () {
    expect(en.appName, ko.appName);
    expect(en.petSvgSize(5 * 1024 * 1024), '5MB');
    expect(ko.petSvgSize(512 * 1024), '512KB');
    expect(en.petSizeValue(64), ko.petSizeValue(64));
  });

  test('언어 이름은 어느 사전에서나 그 언어 자신의 말이다', () {
    for (final dict in [ko, en]) {
      expect(dict.languageKo, '한국어');
      expect(dict.languageEn, 'English');
    }
    expect(en.languageSystem, 'System');
    expect(ko.languageSystem, '시스템');
  });

  test('M6.0 시간 문구: 초·분·시간·일, 버림, 음수는 0초', () {
    expect(ko.ago(const Duration(seconds: 12)), '12초 전');
    expect(ko.ago(const Duration(seconds: 179)), '2분 전');
    expect(ko.ago(const Duration(minutes: 3)), '3분 전');
    expect(ko.elapsedFor(const Duration(minutes: 12, seconds: 59)), '12분째');
    expect(ko.ago(const Duration(hours: 5, minutes: 59)), '5시간 전');
    expect(ko.ago(const Duration(days: 3, hours: 2)), '3일 전');
    expect(ko.ago(const Duration(seconds: -5)), '0초 전');
    expect(en.ago(const Duration(seconds: 12)), '12s ago');
    expect(en.ago(const Duration(minutes: 3)), '3m ago');
    expect(en.elapsedFor(const Duration(hours: 2)), 'for 2h');
  });

  test('대기 시간: 1분 미만은 방금, 분, 시간+분, 일', () {
    expect(ko.waitFor(const Duration(seconds: 59)), '방금');
    expect(ko.waitFor(const Duration(seconds: -5)), '방금');
    expect(ko.waitFor(const Duration(minutes: 3, seconds: 59)), '3분');
    expect(ko.waitFor(const Duration(hours: 1, minutes: 5)), '1시간 5분');
    expect(ko.waitFor(const Duration(hours: 2)), '2시간');
    expect(ko.waitFor(const Duration(days: 1, hours: 3)), '1일');
    expect(en.waitFor(const Duration(seconds: 10)), 'just now');
    expect(en.waitFor(const Duration(minutes: 3)), '3m');
    expect(en.waitFor(const Duration(hours: 1, minutes: 5)), '1h 5m');
  });

  test('디스크 정리의 임시 폴더는 그 OS의 이름과 위치로 적는다', () {
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    expect(ko.diskItem(DiskItemId.temp), 'Windows 임시 폴더');
    expect(ko.diskItemHint(DiskItemId.temp), contains('%TEMP%'));
    expect(en.diskItemHint(DiskItemId.temp), contains('%TEMP%'));
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    expect(ko.diskItem(DiskItemId.temp), 'macOS 임시 폴더');
    expect(en.diskItem(DiskItemId.temp), 'macOS temp folder');
    for (final dict in [ko, en]) {
      expect(dict.diskItemHint(DiskItemId.temp), allOf(contains(r'$TMPDIR'), isNot(contains('%TEMP%'))));
    }
  });

  group('문구 정리 (2026-12-20)', () {
    final source = File('lib/i18n/ko.dart').readAsStringSync();
    bool oneSentence(String t) => !RegExp(r'[.?!]\s+\S').hasMatch(t);

    test('hook은 한 가지로 쓴다', () => expect(source.contains('훅'), isFalse));

    test('합니다체로 맞춘다 (해요체 없음)', () {
      final lit = RegExp(r"'((?:[^'\\]|\\.)*)'");
      final yo = RegExp(r'(어요|아요|해요|여요|돼요|에요|예요|봐요|와요|줘요|려요|있어요|보여요|알려요)[.?!]?$');
      final bad = [for (final m in lit.allMatches(source)) m[1]!].where(yo.hasMatch).toList();
      expect(bad, isEmpty);
    });

    test('중지 확인은 에이전트 이름을 박지 않는다', () {
      for (final d in [ko, en]) {
        expect(d.stopConfirm('app').toLowerCase(), isNot(contains('claude')));
      }
    });

    test('팀 작업 상태는 세션과 같은 말', () {
      expect(ko.teamTaskDone, '완료');
      expect(ko.teamTaskFailed, ko.status(Status.failed));
    });

    test('늘 보이는 안내와 확인 창은 한 문장', () {
      for (final d in [ko, en]) {
        for (final t in [
          d.hooksCardBody,
          d.terminalSampleNotice,
          d.exitBody,
          d.clearFinishedBody(3),
          d.stopConfirm('app'),
          d.performanceHint(4, 30, slowOutput: true),
        ]) {
          expect(oneSentence(t), isTrue, reason: t);
          expect(t.length, lessThanOrEqualTo(d == ko ? 48 : 80), reason: t);
        }
      }
    });

    test('성능 모드는 바꾸는 세 가지를 한 줄에 보인다', () {
      expect(ko.hiddenTabs, '성능 모드');
      expect(ko.performanceHint(4, 30, slowOutput: true), allOf(contains('4'), contains('30')));
      expect(ko.performanceHint(8, 60, slowOutput: false), isNot(equals(ko.performanceHint(8, 60, slowOutput: true))));
    });
  });
}
