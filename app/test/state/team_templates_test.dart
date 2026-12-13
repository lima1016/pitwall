import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/api/team_types.dart';
import 'package:pitwall_app/state/team_templates.dart';
import 'package:pitwall_app/settings/app_settings.dart';

void main() {
  test('구성만 저장하고 프롬프트는 제외한다', () async {
    final dir = await Directory.systemTemp.createTemp('team');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/settings.json');
    final store = SettingsStore(file);
    final member = Session.fromJson({
      'id': 's',
      'name': '민준',
      'team': 't',
      'project_id': 'p',
      'workspace': 'C:/repo',
      'last_prompt': '비공개',
    })!;
    final team = Team(
      id: 't',
      projectId: 'p',
      name: '검토',
      agent: Agent.codex,
      profiles: {member.key: const TeamProfile(face: 2, duty: '검증')},
    );
    await TeamTemplate.capture(team, [member]).save(store);
    final saved = TeamTemplate.load(SettingsStore(file)).single;
    expect(saved.agent, Agent.codex);
    expect(saved.members.single.name, '민준');
    expect(saved.members.single.duty, '검증');
    expect(saved.members.single.face, 2);
    expect(await file.readAsString(), isNot(contains('비공개')));
    await store.writeTemplate(team.name, null);
    expect(TeamTemplate.load(store), isEmpty);
  });
}
