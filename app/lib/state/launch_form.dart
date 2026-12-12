// 새 세션 창 입력값과 검사 (예전 웹 launch.ts를 옮겼다, 웹은 2026-12-02 지움. DESIGN.md 4.6).

import 'dart:convert';

import '../api/agent.dart';
import '../api/launch_types.dart';
import '../i18n/strings.dart';

class LaunchForm {
  const LaunchForm({
    required this.projectId,
    this.location = LaunchLocation.mainFolder,
    this.branch = '',
    this.base = '',
    this.worktree = '',
    this.prompt = '',
    this.agent = Agent.claude,
  });

  final String projectId;
  final LaunchLocation location;
  final String branch;
  final String base;
  final String worktree;
  final String prompt;
  final Agent agent;
}

/// 서버 `git::default_worktree_dir`와 같은 규칙: 프로젝트 옆 `<프로젝트>-<브랜치 마지막 조각>`.
String worktreeDir(String projectPath, String branch) {
  final sep = projectPath.contains(r'\') && !projectPath.contains('/') ? r'\' : '/';
  final trimmed = projectPath.replaceAll(RegExp(r'[\\/]+$'), '');
  final cut = trimmed.lastIndexOf('/') > trimmed.lastIndexOf(r'\') ? trimmed.lastIndexOf('/') : trimmed.lastIndexOf(r'\');
  final parent = cut >= 0 ? trimmed.substring(0, cut) : '';
  final name = cut >= 0 ? trimmed.substring(cut + 1) : trimmed;
  final last = branch.split('/').last;
  final dir = '$name-$last';
  return parent.isEmpty ? dir : '$parent$sep$dir';
}

/// 보내기 전 간단한 검사. 정식 검사(`git check-ref-format`, worktree 목록)는 서버가 한다.
/// 문제가 있으면 보여 줄 문구.
String? validateLaunch(LaunchForm f) {
  if (f.location == LaunchLocation.newWorktree) {
    // 비어 있으면 서버가 이름을 짓는다 (DESIGN.md 4.6).
    if (RegExp(r'\s').hasMatch(f.branch.trim())) return L.newBranchSpaces;
  }
  if (f.location == LaunchLocation.existingWorktree && f.worktree.trim().isEmpty) return L.newWorktreeRequired;
  return null;
}

/// [team]: 팀 [+ 팀원]에서 띄우면 그 팀 id (DESIGN.md 4.9).
CreateSessionRequest toRequest(LaunchForm f, {String? team, TeamMemberSpec? member}) {
  final prompt = f.prompt.trim();
  final newTree = f.location == LaunchLocation.newWorktree;
  String? orNull(String s) => s.trim().isEmpty ? null : s.trim();
  return CreateSessionRequest(
    projectId: f.projectId,
    location: f.location,
    branch: newTree ? orNull(f.branch) : null,
    base: newTree ? orNull(f.base) : null,
    worktree: f.location == LaunchLocation.existingWorktree ? f.worktree.trim() : null,
    prompt: prompt.isEmpty ? null : prompt,
    team: team,
    member: member,
    agent: f.agent,
  );
}

String _quote(String s) => jsonEncode(s);

/// 실행될 명령 미리보기. 보여 주기용이며 서버는 셸을 거치지 않고 직접 실행한다.
String commandPreview(String projectPath, LaunchForm f) {
  final lines = <String>[];
  var cwd = projectPath;
  if (f.location == LaunchLocation.newWorktree) {
    final b = f.branch.trim();
    final branch = b.isEmpty ? '<auto>' : b;
    final base = f.base.trim();
    cwd = worktreeDir(projectPath, branch);
    lines.add('git -C ${_quote(projectPath)} worktree add ${_quote(cwd)} -b $branch${base.isEmpty ? '' : ' $base'}');
  } else if (f.location == LaunchLocation.existingWorktree) {
    final w = f.worktree.trim();
    cwd = w.isEmpty ? '<worktree>' : w;
  }
  lines.add('cd ${_quote(cwd)}');
  final prompt = f.prompt.trim();
  // 서버와 같은 인자: Codex는 첫 지시 앞에 `--`를 넣는다 (DESIGN.md 4.8).
  lines.add(switch ((f.agent, prompt.isEmpty)) {
    (Agent.claude, true) => 'claude',
    (Agent.claude, false) => 'claude ${_quote(prompt)}',
    (Agent.codex, true) => 'codex',
    (Agent.codex, false) => 'codex -- ${_quote(prompt)}',
  });
  return lines.join('\n');
}
