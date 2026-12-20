// 개발자 칸 [알림 말풍선 시험]: 가짜 알림 세 개 (#273). 버튼 있는 것이 먼저, 차례로 보인다.

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/state/notices.dart';
import 'package:pitwall_app/ui/settings_dialog.dart' show sendTestNotices;

void main() {
  test('알림 세 개: 글자 알림 둘이 먼저, 버튼 있는 정리 안내는 그 뒤', () {
    final c = NoticeCenter();
    addTearDown(c.dispose);
    sendTestNotices(c);
    expect(c.pending, 3);
    expect(c.current?.id, 'test-done');
    c.close('test-done');
    expect(c.current?.id, 'test-failed');
    c.close('test-failed');
    expect(c.current?.id, 'test-cleanup');
    expect(c.current?.sticky, isTrue);
  });

  test('알림 목록이 없으면 아무것도 안 한다', () => sendTestNotices(null));
}
