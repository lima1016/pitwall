// 세션 에이전트(Claude Code·Codex) 타입과 기본 에이전트 설정 (DESIGN.md 4.8).

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/api/hooks_types.dart';
import 'package:pitwall_app/api/launch_types.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/settings/app_settings.dart';

void main() {
  test('session_agent_defaults_to_claude: 없거나 모르는 값이면 Claude Code', () {
    final base = {'id': 's1', 'workspace': r'C:\w', 'origin': {'kind': 'owned', 'tag': 's1'}, 'status': 'idle'};
    expect(Session.fromJson(base)!.agent, Agent.claude);
    expect(Session.fromJson({...base, 'agent': 'codex'})!.agent, Agent.codex);
    expect(Session.fromJson({...base, 'agent': 'gemini'})!.agent, Agent.claude);
  });

  test('create_request_omits_claude_agent: Claude면 agent를 보내지 않는다', () {
    const claude = CreateSessionRequest(projectId: 'p1', location: LaunchLocation.mainFolder);
    expect(claude.toJson().containsKey('agent'), isFalse);
    const codex = CreateSessionRequest(projectId: 'p1', location: LaunchLocation.mainFolder, agent: Agent.codex);
    expect(codex.toJson()['agent'], 'codex');
    expect(codex == claude, isFalse);
  });

  test('Codex hook 상태: unavailable은 경로 없이, needs_trust를 읽는다', () {
    final none = HookStatus.parse({'state': 'unavailable'})!;
    expect(none.state, HookState.unavailable);
    expect(none.state.needsConnect, isFalse);
    final trust = HookStatus.parse({'state': 'installed', 'settings_path': 'h.json', 'needs_trust': true})!;
    expect(trust.needsTrust, isTrue);
    expect(HookStatus.parse({'state': 'installed', 'settings_path': 'h.json'})!.needsTrust, isFalse);
    expect(HookStatus.parse({'state': 'missing'}), isNull);
  });

  test('다른 pitwall 홈의 사본으로 연결됨: other_copy를 읽는다', () {
    final other = HookStatus.parse({'state': 'installed', 'settings_path': 's.json', 'other_copy': true})!;
    expect(other.otherCopy, isTrue);
    expect(other.state.needsConnect, isFalse);
    expect(HookStatus.parse({'state': 'installed', 'settings_path': 's.json'})!.otherCopy, isFalse);
  });

  test('마지막 에이전트: Codex만 파일에 남기고 Claude로 돌리면 키를 뺀다', () async {
    final dir = Directory.systemTemp.createTempSync('pitwall_agent_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}${Platform.pathSeparator}app_settings.json');
    final store = SettingsStore(file);
    expect(store.loadLastAgent(), Agent.claude);
    await store.saveLastAgent(Agent.codex);
    expect(jsonDecode(file.readAsStringSync())['last_agent'], 'codex');
    expect(SettingsStore(file).loadLastAgent(), Agent.codex);
    await store.saveLastAgent(Agent.claude);
    expect((jsonDecode(file.readAsStringSync()) as Map).containsKey('last_agent'), isFalse);
  });
}
