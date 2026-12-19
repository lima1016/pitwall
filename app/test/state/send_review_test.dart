// [세션에 보내기] (M6.2): 입력칸에 쓰던 글·대기 상태·길이로 막고, 붙여넣기 뒤 Enter를 쓴다.

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/api/pty.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/state/review.dart';

import '../widget_test.dart' show session;

const root = r'C:\git\app';

void main() {
  late List<String> sent;
  late PtyHub hub;

  setUp(() {
    sent = [];
    hub = PtyHub();
    hub.connected((msg) {
      if (msg['type'] == 'pty.input') sent.add(msg['data'] as String);
      if (msg['type'] == 'pty.review_input') {
        sent.add(msg['data'] as String);
        hub.handleReviewResult(ReviewInputResult(msg['session_id'] as String, msg['input_id'] as int, true));
      }
      return true;
    });
  });

  Session owned(Status status) => session('taga1111', tag: 'taga1111', status: status, workspace: root);

  ReviewSend state(Session? s, {int count = 1, String message = 'm'}) =>
      reviewSendState(s, root, hub: hub, count: count, message: message);

  test('ready when idle with comments', () {
    expect(state(owned(Status.idle)), ReviewSend.ready);
    expect(state(owned(Status.working)), ReviewSend.ready);
  });

  test('empty, no session, waiting, starting', () {
    expect(state(owned(Status.idle), count: 0), ReviewSend.empty);
    expect(state(null), ReviewSend.noSession);
    expect(state(owned(Status.stopped)), ReviewSend.noSession);
    expect(state(owned(Status.needsPermission)), ReviewSend.waiting);
    expect(state(owned(Status.starting)), ReviewSend.starting);
  });

  test('이전 누락 경고가 남아도 줄을 비운 뒤에는 리뷰를 보낼 수 있다', () async {
    final s = owned(Status.working);
    hub.input(s.key, 'x');
    hub.handleInputFailed(s.key);
    hub.input(s.key, '\x03');
    expect(hub.inputLost(s.key), isTrue);
    expect(state(s), ReviewSend.ready);
    sent.clear();
    expect(await sendReviewText(hub, s.key, '리뷰', wait: (_) async {}), isTrue);
    expect(sent, ['\x1b[200~리뷰\x1b[201~', '\r']);
  });

  test('이전 누락 경고가 있어도 전송 중 다시 누락되면 Enter를 막는다', () async {
    final s = owned(Status.working);
    hub.handleInputFailed(s.key);
    final ok = await sendReviewText(hub, s.key, '리뷰', wait: (_) async => hub.handleInputFailed(s.key));
    expect(ok, isFalse);
    expect(sent, ['\x1b[200~리뷰\x1b[201~']);
  });

  test('큐가 거절한 단일 입력이 재연결 뒤 작성 중으로 남지 않는다', () {
    final s = owned(Status.working);
    hub.input(s.key, 'x');
    hub.handleInputFailed(s.key);
    hub.disconnected();
    hub.connected((_) => true);
    expect(hub.inputLost(s.key), isFalse);
    expect(hub.lineDirty(s.key), isFalse);
    expect(state(s), ReviewSend.ready);
  });

  test('typing blocks send', () {
    hub.input('taga1111', 'a');
    expect(hub.lineDirty('taga1111'), isTrue);
    expect(state(owned(Status.idle)), ReviewSend.typing);
  });

  test('enter clears typing', () {
    hub.input('taga1111', 'a');
    hub.input('taga1111', '\r');
    expect(state(owned(Status.idle)), ReviewSend.ready);
  });

  test('dialog keys while asking do not mark dirty', () {
    hub.setAsking('taga1111', true);
    hub.input('taga1111', '1');
    hub.setAsking('taga1111', false);
    expect(hub.lineDirty('taga1111'), isFalse);
  });

  test('double esc clears typing', () {
    var now = DateTime(2026);
    final h = PtyHub(clock: () => now)..connected((_) => true);
    h.input('t', 'a');
    h.input('t', '\x1b');
    expect(h.lineDirty('t'), isTrue, reason: 'Esc 한 번은 글을 지우지 않는다');
    now = now.add(const Duration(milliseconds: 300));
    h.input('t', '\x1b');
    expect(h.lineDirty('t'), isFalse);
  });

  test('too long blocks', () {
    expect(state(owned(Status.idle), message: '가' * 3000), ReviewSend.tooLong);
  });

  test('send writes paste then enter after delay', () async {
    final waited = <Duration>[];
    final gate = Completer<void>();
    final done = sendReviewText(
      hub,
      'taga1111',
      'a\x1b[201~b\nc',
      wait: (d) {
        waited.add(d);
        return gate.future;
      },
    );
    await Future<void>.delayed(Duration.zero);
    expect(sent, ['\x1b[200~ab\nc\x1b[201~']);
    expect(waited, [const Duration(milliseconds: 200)]);
    gate.complete();
    expect(await done, isTrue);
    expect(sent, ['\x1b[200~ab\nc\x1b[201~', '\r']);
    expect(hub.lineDirty('taga1111'), isFalse);
  });

  test('send clears comments of that root only when sent', () async {
    final r = ReviewState()
      ..add(root, ReviewComment(path: 'a', start: 1, end: 1, side: Side.added, text: 't', quoted: 'q'))
      ..add('other', ReviewComment(path: 'a', start: 1, end: 1, side: Side.added, text: 't', quoted: 'q'));
    expect(await sendReview(r, hub, 'taga1111', root, 'm', wait: (_) async {}), isTrue);
    expect(r.count(root), 0);
    expect(r.count('other'), 1);

    final offline = PtyHub();
    r.add(root, ReviewComment(path: 'a', start: 1, end: 1, side: Side.added, text: 't', quoted: 'q'));
    expect(await sendReview(r, offline, 'taga1111', root, 'm', wait: (_) async {}), isFalse);
    expect(r.count(root), 1);
  });

  // 붙여넣기와 Enter 사이에 권한 메뉴가 뜨면 Enter가 "허용"을 고른다(CLAUDE.md: 사용자 응답 없이 allow 금지).
  test('no enter when a menu appears during the delay', () async {
    final r = ReviewState()
      ..add(root, ReviewComment(path: 'a', start: 1, end: 1, side: Side.added, text: 't', quoted: 'q'));
    final ok = await sendReview(r, hub, 'taga1111', root, 'm', wait: (_) async => hub.setAsking('taga1111', true));
    expect(ok, isFalse);
    expect(sent, ['\x1b[200~m\x1b[201~']);
    expect(r.count(root), 1);
  });

  test('no enter when the session started waiting during the delay', () async {
    var waiting = false;
    final ok = await sendReviewText(
      hub,
      'taga1111',
      'm',
      wait: (_) async => waiting = true,
      stillReady: () => !waiting,
    );
    expect(ok, isFalse);
    expect(sent, ['\x1b[200~m\x1b[201~']);
  });

  test('no enter when the user typed during the delay', () async {
    final ok = await sendReviewText(hub, 'taga1111', 'm', wait: (_) async => hub.input('taga1111', 'x'));
    expect(ok, isFalse);
    expect(sent, ['\x1b[200~m\x1b[201~', 'x']);
  });

  test('전송 도중 연결이 바뀌면 새 연결로 Enter를 보내지 않는다', () async {
    final ok = await sendReviewText(
      hub,
      'taga1111',
      'm',
      wait: (_) async {
        hub.disconnected();
        hub.connected((msg) {
          sent.add(msg['data'] as String);
          return true;
        });
      },
    );
    expect(ok, isFalse);
    expect(sent, hasLength(1));
  });

  test('전송하는 동안 수정하거나 추가한 댓글은 보존한다', () async {
    ReviewComment note(String text) =>
        ReviewComment(path: 'a', start: 1, end: 1, side: Side.added, text: text, quoted: 'q');
    final edit = note('처음');
    final r = ReviewState()
      ..add(root, edit)
      ..add(root, note('전송됨'));
    final ok = await sendReview(
      r,
      hub,
      'taga1111',
      root,
      'm',
      wait: (_) async {
        r.edit(root, edit, '수정');
        r.add(root, note('추가'));
      },
    );
    expect(ok, isTrue);
    expect(r.comments(root).map((c) => c.text), ['수정', '추가']);
  });

  test('응답 없는 서버에 자동으로 Enter를 보내지 않는다', () async {
    final h = PtyHub()
      ..connected((msg) {
        sent.add(msg['data'] as String);
        return true;
      });
    final ok = await sendReviewText(h, 'taga1111', 'm', wait: (_) async {});
    expect(ok, isFalse);
    expect(sent, hasLength(1));
  });
}
