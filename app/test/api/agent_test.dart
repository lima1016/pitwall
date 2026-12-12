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
    final base = {'id': 's1', 'workspace': r'C:\w', 'origin': 'observed', 'status': 'idle'};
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

  test('기본 에이전트: Codex만 파일에 남기고 Claude로 돌리면 키를 뺀다', () async {
    final dir = Directory.systemTemp.createTempSync('pitwall_agent_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}${Platform.pathSeparator}app_settings.json');
    final store = SettingsStore(file);
    expect(store.loadDefaultAgent(), Agent.claude);
    await store.saveDefaultAgent(Agent.codex);
    expect(jsonDecode(file.readAsStringSync())['default_agent'], 'codex');
    expect(SettingsStore(file).loadDefaultAgent(), Agent.codex);
    await store.saveDefaultAgent(Agent.claude);
    expect((jsonDecode(file.readAsStringSync()) as Map).containsKey('default_agent'), isFalse);
  });
}
