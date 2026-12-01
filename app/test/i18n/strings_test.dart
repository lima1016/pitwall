// 화면 문구 사전 (DESIGN.md 8.1 "언어"): 두 사전이 같은 키를 갖고(컴파일로 보장), 함수형 문구가 언어마다 맞게 나온다.

import 'package:flutter_test/flutter_test.dart';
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
    expect(en.stopConfirm('app'), startsWith('Stop "app"?'));
    expect(en.resume('app · 1234'), 'Back to app · 1234');
    expect(en.quickStartFailed('app', 'boom'), 'Could not start Claude in app: boom');
    // 정리 결과: 전체 대비 지운 수, 사용 중이라 못 지운 수 (없으면 그 문장은 뺀다).
    expect(ko.diskResult(7, 5, '3.7 MB', 2), '7개 중 5개 지움(3.7 MB). 2개는 사용 중이라 지우지 못했습니다.');
    expect(ko.diskResult(5, 5, '3.7 MB', 0), '5개 지움(3.7 MB).');
    expect(en.diskResult(7, 5, '3.7 MB', 2), 'Deleted 5 of 7 files (3.7 MB). 2 were in use and were not deleted.');
    expect(en.diskResult(5, 5, '3.7 MB', 0), 'Deleted 5 files (3.7 MB).');
    // 기간은 "그보다 오래된" 뜻이 보이게.
    expect(ko.diskDays(3), '3일 넘음');
    expect(en.diskDays(3), '3d+');
    expect(en.panelTitle('web'), 'web project panel');
    expect(en.petErrTooLarge('20MB'), 'The SVG is too large (max 20MB).');
    expect(en.petSizeSidebarCap(216), 'Below the sidebar, shown at 216px to fit its width.');
    expect(ko.petSizeSidebarCap(216), '사이드바 아래에서는 사이드바 폭에 맞춰 216px로 보입니다.');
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
    expect(ko.agoShort(const Duration(seconds: 12)), '12초');
    expect(ko.agoShort(const Duration(seconds: 179)), '2분');
    expect(ko.ago(const Duration(minutes: 3)), '3분 전');
    expect(ko.elapsedFor(const Duration(minutes: 12, seconds: 59)), '12분째');
    expect(ko.agoShort(const Duration(hours: 5, minutes: 59)), '5시간');
    expect(ko.agoShort(const Duration(days: 3, hours: 2)), '3일');
    expect(ko.agoShort(const Duration(seconds: -5)), '0초');
    expect(en.agoShort(const Duration(seconds: 12)), '12s');
    expect(en.ago(const Duration(minutes: 3)), '3m ago');
    expect(en.elapsedFor(const Duration(hours: 2)), 'for 2h');
  });

  test('M6.0 보드 요약: 대기 0이면 뒤 조각 없음. 영어는 단수·복수', () {
    expect(ko.boardSummary(7, 2), '세션 7개 · 대기 2');
    expect(ko.boardSummary(3, 0), '세션 3개');
    expect(en.boardSummary(1, 0), '1 session');
    expect(en.boardSummary(7, 2), '7 sessions · 2 waiting');
  });
}
