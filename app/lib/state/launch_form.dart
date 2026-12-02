// 새 세션 창 입력값과 검사 (예전 웹 launch.ts를 옮겼다, 웹은 2026-12-02 지움. DESIGN.md 4.6, 8장).

import 'dart:convert';

import '../api/launch_types.dart';
import '../i18n/strings.dart';

class LaunchForm {
  const LaunchForm({
    required this.projectId,
    this.location = LaunchLocation.newWorktree,
    this.branch = '',
    this.worktree = '',
    this.prompt = '',
  });

  final String projectId;
  final LaunchLocation location;
  final String branch;
  final String worktree;
  final String prompt;
}

String _pad(int n) => n.toString().padLeft(2, '0');

/// 새 worktree 브랜치 기본값 `session-YYYYMMDD-HHMMSS` (현지 시각). 숫자와 `-`뿐이라
/// `git check-ref-format --branch`를 통과한다.
String defaultBranch(DateTime now) =>
    'session-${now.year}${_pad(now.month)}${_pad(now.day)}-${_pad(now.hour)}${_pad(now.minute)}${_pad(now.second)}';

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
    final branch = f.branch.trim();
    if (branch.isEmpty) return L.newBranchRequired;
    if (RegExp(r'\s').hasMatch(branch)) return L.newBranchSpaces;
  }
  if (f.location == LaunchLocation.existingWorktree && f.worktree.trim().isEmpty) return L.newWorktreeRequired;
  return null;
}

CreateSessionRequest toRequest(LaunchForm f) {
  final prompt = f.prompt.trim();
  return CreateSessionRequest(
    projectId: f.projectId,
    location: f.location,
    branch: f.location == LaunchLocation.newWorktree ? f.branch.trim() : null,
    worktree: f.location == LaunchLocation.existingWorktree ? f.worktree.trim() : null,
    prompt: prompt.isEmpty ? null : prompt,
  );
}

String _quote(String s) => jsonEncode(s);

/// 실행될 명령 미리보기. 보여 주기용이며 서버는 셸을 거치지 않고 직접 실행한다.
String commandPreview(String projectPath, LaunchForm f) {
  final lines = <String>[];
  var cwd = projectPath;
  if (f.location == LaunchLocation.newWorktree) {
    final b = f.branch.trim();
    final branch = b.isEmpty ? '<branch>' : b;
    cwd = worktreeDir(projectPath, branch);
    lines.add('git -C ${_quote(projectPath)} worktree add ${_quote(cwd)} -b $branch');
  } else if (f.location == LaunchLocation.existingWorktree) {
    final w = f.worktree.trim();
    cwd = w.isEmpty ? '<worktree>' : w;
  }
  lines.add('cd ${_quote(cwd)}');
  final prompt = f.prompt.trim();
  lines.add(prompt.isEmpty ? 'claude' : 'claude ${_quote(prompt)}');
  return lines.join('\n');
}
