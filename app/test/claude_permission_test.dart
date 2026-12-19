import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/api/agent.dart';
import 'package:pitwall_app/api/launch_types.dart';
import 'package:pitwall_app/settings/app_settings.dart';

import 'widget_test.dart' show FakeController;

void main() {
  test('Claude 새 세션에만 권한 모드를 붙이고(기본 auto) 프로젝트별로 저장한다', () async {
    final dir = Directory.systemTemp.createTempSync('pitwall_perm_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/app_settings.json')..writeAsStringSync('{"other":true}');
    final c = FakeController()..permissionStore = SettingsStore(file);
    addTearDown(c.dispose);
    const req = CreateSessionRequest(projectId: 'p1', location: LaunchLocation.mainFolder, prompt: '작업');
    expect(c.reviewedRequest(req).toJson(), {...req.toJson(), 'claude_permission': 'auto'});
    const codex = CreateSessionRequest(projectId: 'p1', location: LaunchLocation.mainFolder, agent: Agent.codex);
    expect(c.reviewedRequest(codex).toJson().containsKey('claude_permission'), isFalse);

    await c.setPermission('p1', ClaudePermission.bypass);
    await c.setPermission('p2', ClaudePermission.claude);
    final restored = FakeController()..permissionStore = SettingsStore(file);
    addTearDown(restored.dispose);
    expect(restored.reviewedRequest(req).toJson()['claude_permission'], 'bypass');
    expect(restored.permissionFor('p2'), ClaudePermission.claude);
    expect(restored.permissionFor('p3'), ClaudePermission.auto);
    await restored.setPermission('p1', null);
    expect(restored.permissionFor('p1'), ClaudePermission.auto);
    await restored.setPermission(null, ClaudePermission.acceptEdits);
    final reopened = FakeController()..permissionStore = SettingsStore(file);
    addTearDown(reopened.dispose);
    expect(reopened.reviewedRequest(req).toJson()['claude_permission'], 'accept_edits');
    const p2 = CreateSessionRequest(projectId: 'p2', location: LaunchLocation.mainFolder);
    expect(reopened.reviewedRequest(p2).toJson().containsKey('claude_permission'), isFalse, reason: 'Claude 설정 따르기');
    expect(jsonDecode(file.readAsStringSync())['other'], true);
  });
}
