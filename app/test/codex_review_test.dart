import 'dart:io';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/api/agent.dart';
import 'package:pitwall_app/api/launch_types.dart';
import 'package:pitwall_app/settings/app_settings.dart';

import 'widget_test.dart' show FakeController;

void main() {
  test('Codex 새 세션에만 적용하고 프로젝트별로 저장한다', () async {
    final dir = Directory.systemTemp.createTempSync('pitwall_review_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/app_settings.json')..writeAsStringSync('{"other":true}');
    final c = FakeController()..reviewStore = SettingsStore(file);
    addTearDown(c.dispose);
    const req = CreateSessionRequest(
      projectId: 'p1',
      agent: Agent.codex,
      location: LaunchLocation.mainFolder,
      team: 't',
      prompt: '작업',
    );
    expect(c.reviewedRequest(req).toJson(), {...req.toJson(), 'codex_reviewer': 'auto_review'});
    const claude = CreateSessionRequest(projectId: 'p1', location: LaunchLocation.mainFolder);
    expect(c.reviewedRequest(claude).toJson(), {...claude.toJson(), 'claude_permission': 'auto'});
    await c.setReview('p1', CodexReview.user);
    await c.setReview('p2', CodexReview.codex);
    final restored = FakeController()..reviewStore = SettingsStore(file);
    addTearDown(restored.dispose);
    expect(restored.reviewedRequest(req).toJson()['codex_reviewer'], 'user');
    expect(restored.reviewFor('p2'), CodexReview.codex);
    expect(restored.reviewFor('p3'), CodexReview.autoReview);
    await restored.setReview('p1', null);
    expect(restored.reviewFor('p1'), CodexReview.autoReview);
    for (final mode in [CodexReview.user, CodexReview.codex]) {
      await restored.setReview(null, mode);
      final reopened = FakeController()..reviewStore = SettingsStore(file);
      addTearDown(reopened.dispose);
      expect(reopened.reviewFor('p1'), mode);
      expect(reopened.reviewFor('p2'), CodexReview.codex);
      expect(reopened.reviewedRequest(req).toJson()['codex_reviewer'], mode == CodexReview.user ? 'user' : null);
    }
    expect(jsonDecode(file.readAsStringSync())['other'], true);
  });
}
