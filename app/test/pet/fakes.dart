// 펫 테스트가 같이 쓰는 가짜 보드와 세션.

import 'package:pitwall_app/api/runtime.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/state/board_controller.dart';

/// 네트워크 없이 세션 목록만 바꾸고, 세션에 대한 쓰기 요청을 기록한다.
class FakeBoard extends BoardController {
  FakeBoard() : super(loadRuntime: () => const RuntimeMissing());
  final writes = <String>[];

  void set(List<Session> sessions) {
    board.replace(const [], sessions);
    debugSet(status: ConnectionStatus.open);
  }

  @override
  Future<void> answerPermission(Session s, Decision decision, {String? message}) async =>
      writes.add('answer:${decision.wire}');

  @override
  Future<bool> stopSession(Session s) async {
    writes.add('stop');
    return true;
  }

  @override
  Future<void> dismissSession(Session s) async => writes.add('dismiss');
}

Session session(String id, Status status, {String? tag}) => Session(
  id: id,
  projectId: null,
  workspace: 'C:\\git\\app',
  branch: null,
  origin: tag == null ? const ObservedOrigin() : OwnedOrigin(tag),
  status: status,
  currentActivity: null,
  lastPrompt: null,
  pending: null,
  stale: false,
  startedAt: null,
  updatedAt: null,
);
