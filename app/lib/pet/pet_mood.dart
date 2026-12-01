// 펫 상태 매핑과 말풍선 문구 (DESIGN.md 8.1 "펫 (앱)"). 순수 Dart라 테스트에서 바로 쓴다.
// 말풍선에는 세션 이름과 개수만 싣는다. 프롬프트·도구 입력·권한 요약·Claude 메시지는 넣지 않는다.

import '../api/types.dart';
import '../i18n/strings.dart';

enum PetMood { idle, working, waiting, done }

/// 거른 범위와 상관없이 전체 세션으로 정한다. 대기 > 작업 > 끝남 > 없음.
PetMood petMoodOf(Iterable<Session> sessions) {
  var any = false;
  var working = false;
  for (final s in sessions) {
    any = true;
    if (s.status.isWaiting) return PetMood.waiting;
    // 준비됨(`starting`)은 첫 지시를 기다리는 중이라 작업 중으로 세지 않는다 (DESIGN.md 8.1 "상태 매핑").
    if (s.status == Status.working) working = true;
  }
  if (working) return PetMood.working;
  return any ? PetMood.done : PetMood.idle;
}

/// `done`을 잠깐만 보이게 한다. 작업·대기에서 끝남으로 바뀐 순간부터 [doneFor] 동안만 done,
/// 처음 볼 때(또는 세션 없음에서) 이미 끝나 있으면 idle.
class PetMoodTracker {
  static const doneFor = Duration(seconds: 4);

  PetMood? _lastBase;
  DateTime? _doneUntil;

  /// 지금 보일 상태. [base]는 [petMoodOf] 결과.
  PetMood observe(PetMood base, DateTime now) {
    final prev = _lastBase;
    _lastBase = base;
    if (base != PetMood.done) {
      _doneUntil = null;
      return base;
    }
    if (prev == PetMood.working || prev == PetMood.waiting) _doneUntil = now.add(doneFor);
    final until = _doneUntil;
    return until != null && now.isBefore(until) ? PetMood.done : PetMood.idle;
  }

  /// done이 끝나기까지 남은 시간. done이 아니면 null (타이머를 걸 필요가 없다).
  Duration? remaining(DateTime now) {
    final until = _doneUntil;
    if (until == null || !now.isBefore(until)) return null;
    return until.difference(now);
  }
}

/// 말풍선 내용. [first]는 누르면 열 세션(보드 순서의 첫 대기 세션).
class PetBubble {
  const PetBubble({required this.title, required this.subtitle, required this.first});
  final String title;
  final String subtitle;
  final Session first;
}

/// 대기 세션이 없으면 null. [sessions]는 보드 순서.
PetBubble? petBubble(Iterable<Session> sessions) {
  Session? first;
  var perm = 0;
  var input = 0;
  for (final s in sessions) {
    if (!s.status.isWaiting) continue;
    first ??= s;
    s.status == Status.needsPermission ? perm++ : input++;
  }
  if (first == null) return null;
  final n = perm + input;
  final title = input == 0 ? L.petBubblePermission(n) : (perm == 0 ? L.petBubbleInput(n) : L.petBubbleMixed(n));
  return PetBubble(title: title, subtitle: first.name, first: first);
}
