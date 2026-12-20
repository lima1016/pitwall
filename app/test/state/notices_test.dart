// 앱 알림 목록 (#273): 한 번에 하나, 같은 id는 바꿔 끼움, 버튼 없는 알림만 시간이 지나면 닫힘.

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/state/notices.dart';

void main() {
  AppNotice n(String id, {List<NoticeAction> actions = const [], void Function()? closed}) =>
      AppNotice(id: id, title: id, actions: actions, onClosed: closed);

  test('한 번에 하나만 보이고, 닫으면 다음 것', () {
    final c = NoticeCenter();
    addTearDown(c.dispose);
    c.show(n('a', actions: [NoticeAction('x', () {})]));
    c.show(n('b', actions: [NoticeAction('y', () {})]));
    expect(c.current?.id, 'a');
    c.close('a');
    expect(c.current?.id, 'b');
    c.close('b');
    expect(c.current, isNull);
  });

  test('같은 id는 자리를 지키고 내용만 바뀐다', () {
    final c = NoticeCenter();
    addTearDown(c.dispose);
    c.show(n('a', actions: [NoticeAction('x', () {})]));
    c.show(n('b', actions: [NoticeAction('y', () {})]));
    c.show(AppNotice(id: 'a', title: '새 글', actions: [NoticeAction('x', () {})]));
    expect(c.current?.title, '새 글');
    expect(c.pending, 2);
  });

  // 시계는 testWidgets의 가짜 시간(pump)을 쓴다.
  testWidgets('버튼 없는 알림은 시간이 지나면 닫히고, 버튼 있는 알림은 남는다', (tester) async {
    final c = NoticeCenter(autoHide: const Duration(seconds: 6));
    addTearDown(c.dispose);
    final closed = <String>[];
    c.show(n('text', closed: () => closed.add('text')));
    await tester.pump(const Duration(seconds: 5));
    expect(c.current?.id, 'text');
    await tester.pump(const Duration(seconds: 2));
    expect(c.current, isNull);
    expect(closed, ['text']);
    c.show(n('ask', actions: [NoticeAction('x', () {})]));
    await tester.pump(const Duration(minutes: 10));
    expect(c.current?.id, 'ask');
  });

  testWidgets('뒤에 기다리던 글자 알림은 앞으로 나온 뒤부터 시간을 잰다', (tester) async {
    final c = NoticeCenter(autoHide: const Duration(seconds: 6));
    addTearDown(c.dispose);
    c.show(n('first'));
    c.show(n('text'));
    await tester.pump(const Duration(seconds: 7));
    expect(c.current?.id, 'text');
    await tester.pump(const Duration(seconds: 4));
    expect(c.current?.id, 'text');
    await tester.pump(const Duration(seconds: 2));
    expect(c.current, isNull);
  });

  test('버튼을 누르면 먼저 닫고(onClosed 한 번) 동작을 부른다', () async {
    final c = NoticeCenter();
    addTearDown(c.dispose);
    final log = <String>[];
    final act = NoticeAction('지우기', () => log.add('pressed:${c.current?.id}'));
    c.show(n('a', actions: [act], closed: () => log.add('closed')));
    await c.press(c.current!, act);
    expect(log, ['closed', 'pressed:null']);
    c.close('a');
    expect(log, ['closed', 'pressed:null'], reason: '이미 닫힌 알림은 다시 닫지 않는다');
  });

  test('없는 id 닫기는 아무것도 안 한다', () {
    final c = NoticeCenter();
    addTearDown(c.dispose);
    var notified = 0;
    c.addListener(() => notified++);
    c.close('none');
    expect(notified, 0);
  });

  testWidgets('버튼 있는 알림이 떠 있으면 새 글자 알림을 앞에 끼워 보이고, 시간이 지나면 원래 알림으로', (tester) async {
    final c = NoticeCenter(autoHide: const Duration(seconds: 6));
    addTearDown(c.dispose);
    c.show(n('ask', actions: [NoticeAction('x', () {})]));
    c.show(n('text'));
    expect(c.current?.id, 'text', reason: '결과 알림이 묻히지 않는다');
    await tester.pump(const Duration(seconds: 7));
    expect(c.current?.id, 'ask');
  });
}
