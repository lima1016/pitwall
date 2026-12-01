// 펫 상태 매핑과 말풍선 문구 (DESIGN.md 8.1 "펫 (앱)").

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/pet/pet_mood.dart';

Session s(String id, Status status, {PendingRequest? pending, String? lastPrompt, String? activity}) => Session(
  id: id,
  projectId: 'p1',
  workspace: 'C:\\git\\app',
  branch: null,
  origin: const ObservedOrigin(),
  status: status,
  currentActivity: activity,
  lastPrompt: lastPrompt,
  pending: pending,
  stale: false,
  startedAt: null,
  updatedAt: null,
);

void main() {
  group('petMoodOf', () {
    test('세션이 없으면 idle', () {
      expect(petMoodOf(const []), PetMood.idle);
    });

    test('대기가 하나라도 있으면 waiting (작업 중보다 우선)', () {
      expect(petMoodOf([s('a', Status.working), s('b', Status.needsPermission)]), PetMood.waiting);
      expect(petMoodOf([s('a', Status.ended), s('b', Status.needsInput)]), PetMood.waiting);
    });

    test('대기가 없고 작업 중이 있으면 working', () {
      expect(petMoodOf([s('a', Status.working), s('b', Status.ended)]), PetMood.working);
      expect(petMoodOf([s('a', Status.working), s('b', Status.starting)]), PetMood.working);
    });

    test('준비됨(starting)은 첫 지시를 기다리는 것이라 작업 중이 아니다: 처음 보면 쉬는 중', () {
      expect(petMoodOf([s('a', Status.starting)]), PetMood.done);
      expect(PetMoodTracker().observe(petMoodOf([s('a', Status.starting)]), DateTime(2026)), PetMood.idle);
    });

    test('모두 끝났거나 완료(idle)면 done, 모르는 상태도 살아 있는 것으로 세지 않는다', () {
      expect(petMoodOf([s('a', Status.idle), s('b', Status.ended)]), PetMood.done);
      expect(petMoodOf([s('a', Status.failed), s('b', Status.stopped)]), PetMood.done);
      expect(petMoodOf([s('a', Status.unknown)]), PetMood.done);
    });
  });

  group('PetMoodTracker', () {
    final t0 = DateTime(2026, 11, 30, 9);

    test('처음 볼 때 이미 끝나 있으면 done을 건너뛰고 idle', () {
      final tr = PetMoodTracker();
      expect(tr.observe(PetMood.done, t0), PetMood.idle);
      expect(tr.remaining(t0), isNull);
    });

    test('작업 → 끝남이면 4초 동안 done, 그 뒤 idle', () {
      final tr = PetMoodTracker();
      expect(tr.observe(PetMood.working, t0), PetMood.working);
      expect(tr.observe(PetMood.done, t0), PetMood.done);
      expect(tr.remaining(t0), PetMoodTracker.doneFor);
      final later = t0.add(const Duration(seconds: 2));
      expect(tr.observe(PetMood.done, later), PetMood.done, reason: '같은 상태가 다시 와도 시간을 늘리지 않는다');
      expect(tr.remaining(later), const Duration(seconds: 2));
      expect(tr.observe(PetMood.done, t0.add(PetMoodTracker.doneFor)), PetMood.idle);
      expect(tr.remaining(t0.add(PetMoodTracker.doneFor)), isNull);
    });

    test('대기 → 끝남도 done, 다시 작업하면 done이 사라진다', () {
      final tr = PetMoodTracker();
      tr.observe(PetMood.waiting, t0);
      expect(tr.observe(PetMood.done, t0), PetMood.done);
      expect(tr.observe(PetMood.working, t0), PetMood.working);
      expect(tr.remaining(t0), isNull);
    });

    test('idle(세션 없음) → done은 점프하지 않는다', () {
      final tr = PetMoodTracker();
      tr.observe(PetMood.idle, t0);
      expect(tr.observe(PetMood.done, t0), PetMood.idle);
    });
  });

  group('petBubble', () {
    test('대기가 없으면 null', () {
      expect(petBubble([s('a', Status.working)]), isNull);
    });

    test('모두 권한이면 승인 대기, 모두 입력이면 입력 대기, 섞이면 대기 + 첫 세션', () {
      final perm = petBubble([s('a', Status.working), s('b', Status.needsPermission), s('c', Status.needsPermission)])!;
      expect(perm.title, '승인 대기 2개');
      expect(perm.first.id, 'b');
      expect(perm.subtitle, perm.first.name);

      expect(petBubble([s('a', Status.needsInput)])!.title, '입력 대기 1개');
      expect(petBubble([s('a', Status.needsInput), s('b', Status.needsPermission)])!.title, '대기 2개');
    });

    test('프롬프트·도구 입력·권한 요약·Claude 메시지를 싣지 않는다', () {
      final secret = s(
        'a',
        Status.needsPermission,
        lastPrompt: 'SECRET-PROMPT',
        activity: 'Bash rm SECRET-TOOL',
        pending: const PermissionPending(requestId: null, toolName: 'Bash', summary: 'SECRET-SUMMARY'),
      );
      final input = s('b', Status.needsInput, pending: const InputPending('SECRET-MESSAGE'));
      final b = petBubble([secret, input])!;
      final text = '${b.title} ${b.subtitle}';
      for (final word in ['SECRET', 'Bash']) {
        expect(text.contains(word), isFalse, reason: word);
      }
    });
  });
}
