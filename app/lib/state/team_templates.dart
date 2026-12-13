import 'package:flutter/foundation.dart' show listEquals;

import '../api/launch_types.dart';
import '../api/team_types.dart';
import '../api/types.dart';
import '../settings/app_settings.dart';

class TeamTemplate {
  const TeamTemplate(this.name, this.agent, this.members);
  final String name;
  final Agent agent;
  final List<TeamMemberSpec> members;

  factory TeamTemplate.capture(Team team, List<Session> sessions) => TeamTemplate(team.name, team.agent, [
    for (final s in sessions)
      if (s.team == team.id)
        TeamMemberSpec(name: s.name, duty: team.profiles[s.key]?.duty, face: team.profiles[s.key]?.face),
  ]);

  Future<void> save(SettingsStore store) async {
    await store.writeTemplate(name, {'agent': agent.wire, 'members': members.map((s) => s.toJson()).toList()});
    if (!load(store).any((t) => t.name == name && t.agent == agent && listEquals(t.members, members))) {
      throw StateError('template');
    }
  }

  static List<TeamTemplate> load(SettingsStore store) {
    final result = <TeamTemplate>[];
    for (final entry in store.teamTemplates().entries) {
      if (entry.value case {'agent': final String agent, 'members': final List rows}) {
        if (!Agent.values.any((a) => a.wire == agent)) continue;
        final members = <TeamMemberSpec>[];
        for (final row in rows) {
          if (row case {'name': final String name}) {
            final duty = row['duty'], face = row['face'];
            if (name.trim().isEmpty ||
                name.length > 160 ||
                (duty != null && duty is! String) ||
                (face != null && (face is! int || face < 0 || face >= teamFaces))) {
              continue;
            }
            members.add(TeamMemberSpec(name: name, duty: duty as String?, face: face as int?));
          }
        }
        if (members.length == rows.length) result.add(TeamTemplate(entry.key, Agent.parse(agent), members));
      }
    }
    return result;
  }
}
