// 알림 판단 로직. 네트워크·창 없이 순수 함수만 본다.

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/i18n/ko.dart';
import 'package:pitwall_app/notify/notify_rules.dart';
import 'package:pitwall_app/state/board_state.dart';

Session s(
  String id, {
  Status status = Status.working,
  String? project = 'p1',
  String? tag,
  PendingRequest? pending,
  String? prompt,
  String? activity,
  String workspace = r'C:\git\app',
}) => Session(
  id: id,
  projectId: project,
  workspace: workspace,
  branch: null,
  origin: OwnedOrigin(tag ?? id),
  status: status,
  currentActivity: activity,
  lastPrompt: prompt,
  pending: pending,
  startedAt: null,
  updatedAt: null,
);

List<(String, NotifyKind)> keys(List<NotifyEntry> list) => [for (final e in list) (e.session.key, e.kind)];

NotifyEntry entry(Session session, NotifyKind kind) => NotifyEntry(session, kind);

void main() {
  group('NotifyTracker', () {
    test('대기 상태로 바뀔 때 한 번만. 같은 상태가 다시 와도(스냅샷, 재연결) 다시 알리지 않는다', () {
      final t = NotifyTracker();
      expect(t.track([s('a')]), isEmpty);
      expect(keys(t.track([s('a', status: Status.needsPermission)])), [('a', NotifyKind.permission)]);
      expect(t.track([s('a', status: Status.needsPermission)]), isEmpty);
      expect(t.track([s('a', status: Status.needsPermission)]), isEmpty, reason: '같은 요청의 갱신');
    });

    test('다른 상태로 갔다가 돌아오면 다시 알린다. 대기 두 종류 사이 전환도 바뀐 것이다', () {
      final t = NotifyTracker();
      t.track([s('a', status: Status.needsPermission)]);
      expect(keys(t.track([s('a', status: Status.needsInput)])), [('a', NotifyKind.input)]);
      expect(t.track([s('a')]), isEmpty);
      expect(keys(t.track([s('a', status: Status.needsPermission)])), [('a', NotifyKind.permission)]);
    });

    test('처음 보는 세션이 이미 대기 중이면 알린다 (웹과 같다. 보이는지는 따로 거른다)', () {
      final t = NotifyTracker();
      expect(keys(t.track([s('a', status: Status.needsInput)])), [('a', NotifyKind.input)]);
    });

    test('owned 세션은 tag로 기억해 id가 바뀌어도(목록에서 잠깐 빠져도) 다시 알리지 않는다', () {
      final t = NotifyTracker();
      expect(t.track([s('tag-1', tag: 'tag-1', status: Status.needsInput)]), hasLength(1));
      expect(t.track([]), isEmpty);
      expect(t.track([s('claude-1', tag: 'tag-1', status: Status.needsInput)]), isEmpty);
    });

    test('완료(idle, ended): 바뀔 때 한 번. idle ↔ ended는 같은 완료라 다시 알리지 않는다', () {
      final t = NotifyTracker();
      t.track([s('a')]);
      expect(keys(t.track([s('a', status: Status.idle)])), [('a', NotifyKind.done)]);
      expect(t.track([s('a', status: Status.ended)]), isEmpty);
      t.track([s('a')]);
      expect(keys(t.track([s('a', status: Status.idle)])), [('a', NotifyKind.done)]);
    });

    test('처음 보는 세션이 이미 완료면 알리지 않는다 (앱을 켤 때 한꺼번에 알리지 않게)', () {
      final t = NotifyTracker();
      expect(t.track([s('a', status: Status.idle), s('b', status: Status.ended)]), isEmpty);
    });

    test('중지·실패·시작·모르는 상태는 알리지 않는다', () {
      final t = NotifyTracker();
      t.track([s('a')]);
      for (final st in [Status.stopped, Status.failed, Status.starting, Status.unknown]) {
        expect(t.track([s('a', status: st)]), isEmpty, reason: st.wire);
      }
    });

    test('여러 세션을 따로 센다', () {
      final t = NotifyTracker();
      t.track([s('a'), s('b')]);
      expect(
        keys(t.track([s('a', status: Status.needsPermission), s('b', status: Status.needsInput)])),
        [('a', NotifyKind.permission), ('b', NotifyKind.input)],
      );
    });
  });

  group('NotifyPrefs', () {
    test('기본값은 서버 config.toml 기본과 같다: 권한 O, 입력 O, 완료 O', () {
      const p = NotifyPrefs.defaults;
      expect(p.allows(NotifyKind.permission), isTrue);
      expect(p.allows(NotifyKind.input), isTrue);
      expect(p.allows(NotifyKind.done), isTrue);
    });
  });

  group('ScreenView.shows', () {
    final a = s('a', project: 'p1');
    final b = s('b', project: 'p2');

    test('창이 뒤에 있으면 아무것도 보이지 않는다', () {
      expect(const ScreenView(foreground: false).shows(a), isFalse);
    });

    test('앞에 있고 보드(전체)면 모두 보인다', () {
      expect(const ScreenView(foreground: true).shows(a), isTrue);
    });

    test('앞에 있고 다른 프로젝트로 걸렀으면 안 보인다', () {
      const v = ScreenView(foreground: true, filter: ProjectFilter('p2'));
      expect(v.shows(a), isFalse);
      expect(v.shows(b), isTrue);
    });

    test('크게 보기: 그 세션만 보인다 (owned는 tag로)', () {
      const v = ScreenView(foreground: true, focusKey: 'a');
      expect(v.shows(a), isTrue);
      expect(v.shows(b), isFalse);
      expect(const ScreenView(foreground: true, focusKey: 'tag-1').shows(s('claude-1', tag: 'tag-1')), isTrue);
    });

    test('대시보드: 세션 카드도 크게 보기도 안 보인다 (크게 보던 세션이 남아 있어도)', () {
      expect(const ScreenView(foreground: true, sessionsHidden: true).shows(a), isFalse);
      expect(const ScreenView(foreground: true, sessionsHidden: true, focusKey: 'a').shows(a), isFalse);
      expect(const ScreenView(foreground: true, sessionsHidden: true, focusKey: 'a', paneKeys: {'b'}).shows(b), isFalse);
    });

    test('분할 중: 칸에 열린 세션은 활성 칸이 아니어도 보인다', () {
      const v = ScreenView(foreground: true, focusKey: 'a', paneKeys: {'a', 'b'});
      expect(v.shows(a), isTrue);
      expect(v.shows(b), isTrue);
      expect(v.shows(s('c')), isFalse);
    });
  });

  group('planNotifications', () {
    final asking = s('abcdef1234', status: Status.needsPermission);

    test('창이 뒤에 있으면 알림 + 깜빡임', () {
      final plan = planNotifications([entry(asking, NotifyKind.permission)], NotifyPrefs.defaults, const ScreenView(foreground: false));
      expect(plan.flash, isTrue);
      expect(plan.toast!.key, 'abcdef1234');
      expect(plan.toast!.title, 'app');
      expect(plan.toast!.body, ko.notifyPermission);
    });

    test('창이 앞에 있고 그 세션이 보이면 아무것도 하지 않는다', () {
      final plan = planNotifications([entry(asking, NotifyKind.permission)], NotifyPrefs.defaults, const ScreenView(foreground: true));
      expect(plan.toast, isNull);
      expect(plan.flash, isFalse);
    });

    test('창이 앞에 있지만 다른 세션 크게 보기면 알린다. 깜빡이지는 않는다', () {
      final plan = planNotifications(
        [entry(asking, NotifyKind.permission)],
        NotifyPrefs.defaults,
        const ScreenView(foreground: true, focusKey: 'other'),
      );
      expect(plan.toast!.key, 'abcdef1234');
      expect(plan.flash, isFalse);
    });

    test('창이 앞에 있으면 다른 세션의 완료는 OS 알림을 띄우지 않는다', () {
      final done = entry(s('other111', status: Status.idle), NotifyKind.done);
      final input = entry(s('q2222222', status: Status.needsInput), NotifyKind.input);
      const front = ScreenView(foreground: true, focusKey: 'mine1111');
      expect(planNotifications([done], NotifyPrefs.defaults, front).toast, isNull);
      expect(planNotifications([done, input], NotifyPrefs.defaults, front).toast!.key, 'q2222222');
      expect(planNotifications([done], NotifyPrefs.defaults, const ScreenView(foreground: false)).toast, isNotNull);
    });

    test('설정에서 끈 종류는 알리지도 깜빡이지도 않는다', () {
      const off = NotifyPrefs(needsPermission: false, needsInput: true, done: false);
      final plan = planNotifications([entry(asking, NotifyKind.permission)], off, const ScreenView(foreground: false));
      expect(plan.toast, isNull);
      expect(plan.flash, isFalse);

      final done = planNotifications(
        [entry(s('x', status: Status.idle), NotifyKind.done)],
        off,
        const ScreenView(foreground: false),
      );
      expect(done.toast, isNull, reason: '끈 종류(여기서는 done도 끔)');

      final doneOn = planNotifications(
        [entry(s('x', status: Status.idle), NotifyKind.done)],
        const NotifyPrefs(needsPermission: true, needsInput: true, done: true),
        const ScreenView(foreground: false),
      );
      expect(doneOn.toast!.body, ko.notifyDone);
    });

    test('입력 대기 문구', () {
      final plan = planNotifications(
        [entry(s('q', status: Status.needsInput), NotifyKind.input)],
        NotifyPrefs.defaults,
        const ScreenView(foreground: false),
      );
      expect(plan.toast!.body, ko.notifyInput);
    });

    test('여러 세션이면 알림 하나로 묶는다. 누르면 창만 앞으로(key 없음), 이름은 3개까지', () {
      final list = [
        for (final id in ['s1aaaaaaa', 's2bbbbbbb', 's3ccccccc', 's4ddddddd'])
          entry(s(id, status: Status.needsInput), NotifyKind.input),
      ];
      final plan = planNotifications(list, NotifyPrefs.defaults, const ScreenView(foreground: false));
      expect(plan.toast!.key, isNull);
      expect(plan.toast!.title, ko.notifyMany(4));
      expect(plan.toast!.body, contains('app'));
      expect(plan.toast!.body, contains('app'));
      expect(plan.toast!.body, isNot(contains('s4dddddd')));
      expect(plan.toast!.body, contains(ko.notifyMore(1)));
    });

    test('보이는 세션은 묶음에서 빠진다. 남은 게 하나면 그 세션 알림', () {
      final mine = s('mine1111', status: Status.needsInput);
      final plan = planNotifications(
        [entry(mine, NotifyKind.input), entry(asking, NotifyKind.permission)],
        NotifyPrefs.defaults,
        const ScreenView(foreground: true, focusKey: 'mine1111'),
      );
      expect(plan.toast!.key, 'abcdef1234');
    });

    test('문구에 프롬프트, 도구 입력, 권한 요약, Claude 메시지를 넣지 않는다', () {
      const secret = 'SECRET-정보';
      final perm = s(
        'p1111111',
        status: Status.needsPermission,
        prompt: 'prompt $secret',
        activity: 'Bash: echo $secret',
        pending: const PermissionPending(requestId: 'r1', toolName: 'Bash $secret', summary: 'Bash: rm $secret'),
      );
      final input = s('i1111111', status: Status.needsInput, pending: const InputPending('질문 $secret'));
      for (final entries in [
        [entry(perm, NotifyKind.permission)],
        [entry(input, NotifyKind.input)],
        [entry(perm, NotifyKind.permission), entry(input, NotifyKind.input)],
      ]) {
        final t = planNotifications(entries, NotifyPrefs.defaults, const ScreenView(foreground: false)).toast!;
        expect('${t.title} ${t.body}', isNot(contains(secret)));
      }
    });

    test('알릴 게 없으면 빈 계획', () {
      final plan = planNotifications(const [], NotifyPrefs.defaults, const ScreenView(foreground: false));
      expect(plan.toast, isNull);
      expect(plan.flash, isFalse);
    });
  });

  test('창 제목: 대기 수가 있으면 pitwall (N), 없으면 pitwall', () {
    expect(windowTitle(0), 'pitwall');
    expect(windowTitle(2), 'pitwall (2)');
  });
}
