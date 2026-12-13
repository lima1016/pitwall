import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/api/agent.dart';
import 'package:pitwall_app/api/client.dart';
import 'package:pitwall_app/api/hooks_types.dart';
import 'package:pitwall_app/api/runtime.dart';
import 'package:pitwall_app/state/board_controller.dart';

class _Api extends PitwallApi {
  _Api() : super(const RuntimeInfo(port: 7311, token: 'test'));
  final responses = <Completer<HookStatus>>[];

  @override
  Future<HookStatus> hooksStatus({Agent agent = Agent.claude}) {
    final response = Completer<HookStatus>();
    responses.add(response);
    return response.future;
  }
}

class _Board extends BoardController {
  @override
  final _Api api = _Api();
}

void main() {
  const stale = HookStatus(state: HookState.missing, settingsPath: 'test');
  const connected = HookStatus(state: HookState.installed, settingsPath: 'test');

  test('먼저 시작한 조회가 최신 연결 결과를 덮지 않는다', () async {
    final board = _Board();
    addTearDown(board.api.close);
    addTearDown(board.dispose);
    final responses = board.api.responses;
    final old = board.refreshHooks();
    final recent = board.refreshHooks();
    responses[2].complete(connected);
    responses[3].complete(connected);
    await recent;
    responses[0].complete(stale);
    responses[1].complete(stale);
    await old;
    expect(board.hooks, connected);
    expect(board.hooksFor(Agent.codex), connected);
  });

  test('조회 도중 연결한 도구만 이전 응답을 버린다', () async {
    final board = _Board();
    addTearDown(board.api.close);
    addTearDown(board.dispose);
    final pending = board.refreshHooks();
    board.debugSetHooks(connected, agent: Agent.codex);
    for (final response in board.api.responses) {
      response.complete(stale);
    }
    await pending;
    expect(board.hooks, stale);
    expect(board.hooksFor(Agent.codex), connected);
  });
}
