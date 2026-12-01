// 메모리/Git 패널(M5.5) API 타입. 모양은 web/src/api/types.ts의 Memory*, GitSummary와 같다.
// DESIGN.md 6.1 "메모리 API 세부", "git API 세부".
//
// 파싱 원칙은 types.dart와 같다: 모양이 틀리면 빈 목록, 못 읽는 항목은 그 항목만 건너뛴다.

T? _as<T>(Object? v) => v is T ? v : null;

List<T> _list<T>(Object? v, T? Function(Object?) parse) =>
    (_as<List>(v) ?? const []).map(parse).whereType<T>().toList();

/// 메모리 파일 하나. `path`는 프로젝트 루트 기준 상대 경로(구분자 `/`), `hash`는 내용의 SHA-256 16진수.
class MemoryFile {
  const MemoryFile({required this.path, required this.content, required this.hash});
  final String path;
  final String content;
  final String hash;

  static MemoryFile? fromJson(Object? json) {
    final m = _as<Map>(json);
    final path = _as<String>(m?['path']);
    final hash = _as<String>(m?['hash']);
    if (m == null || path == null || path.isEmpty || hash == null) return null;
    return MemoryFile(path: path, content: _as<String>(m['content']) ?? '', hash: hash);
  }
}

/// 텍스트가 아니어서 내용을 보내지 않은 파일. `reason`: `binary`, `too_large` (모르는 값은 그대로 보인다).
class MemorySkipped {
  const MemorySkipped({required this.path, required this.reason});
  final String path;
  final String reason;

  static MemorySkipped? fromJson(Object? json) {
    final m = _as<Map>(json);
    final path = _as<String>(m?['path']);
    if (m == null || path == null || path.isEmpty) return null;
    return MemorySkipped(path: path, reason: _as<String>(m['reason']) ?? '');
  }
}

/// `GET /api/projects/:id/memory`
class MemoryListing {
  const MemoryListing({required this.files, required this.skipped});
  final List<MemoryFile> files;
  final List<MemorySkipped> skipped;

  static const empty = MemoryListing(files: [], skipped: []);

  static MemoryListing parse(Object? json) {
    final m = _as<Map>(json);
    return MemoryListing(
      files: _list(m?['files'], MemoryFile.fromJson),
      skipped: _list(m?['skipped'], MemorySkipped.fromJson),
    );
  }

  MemoryFile? file(String path) {
    for (final f in files) {
      if (f.path == path) return f;
    }
    return null;
  }

  /// 같은 경로는 바꾸고 없으면 끝에 붙인 새 목록 (저장 성공 뒤 반영).
  MemoryListing withFile(MemoryFile f) {
    final exists = files.any((x) => x.path == f.path);
    return MemoryListing(
      files: exists ? [for (final x in files) x.path == f.path ? f : x] : [...files, f],
      skipped: skipped,
    );
  }
}

/// `PUT /api/projects/:id/memory` 성공 200.
class MemorySaved {
  const MemorySaved({required this.path, required this.hash});
  final String path;
  final String hash;

  static MemorySaved parse(Object? json) {
    final m = _as<Map>(json);
    final hash = _as<String>(m?['hash']);
    if (hash == null) throw const FormatException('memory saved');
    return MemorySaved(path: _as<String>(m?['path']) ?? '', hash: hash);
  }
}

class Worktree {
  const Worktree({required this.path, this.head, this.branch, this.detached = false, this.bare = false});
  final String path;
  final String? head;

  /// `refs/heads/`를 뗀 이름. detached면 null.
  final String? branch;
  final bool detached;
  final bool bare;

  static Worktree? fromJson(Object? json) {
    final m = _as<Map>(json);
    final path = _as<String>(m?['path']);
    if (m == null || path == null || path.isEmpty) return null;
    return Worktree(
      path: path,
      head: _as<String>(m['head']),
      branch: _as<String>(m['branch']),
      detached: _as<bool>(m['detached']) ?? false,
      bare: _as<bool>(m['bare']) ?? false,
    );
  }
}

class Commit {
  const Commit({required this.hash, required this.shortHash, required this.author, required this.date, required this.subject});
  final String hash;
  final String shortHash;
  final String author;

  /// ISO 8601 (작성자 시각대 그대로)
  final String date;
  final String subject;

  static Commit? fromJson(Object? json) {
    final m = _as<Map>(json);
    final hash = _as<String>(m?['hash']);
    if (m == null || hash == null || hash.isEmpty) return null;
    final short = _as<String>(m['short_hash']);
    return Commit(
      hash: hash,
      shortHash: short == null || short.isEmpty ? hash.substring(0, hash.length < 7 ? hash.length : 7) : short,
      author: _as<String>(m['author']) ?? '',
      date: _as<String>(m['date']) ?? '',
      subject: _as<String>(m['subject']) ?? '',
    );
  }
}

/// `GET /api/projects/:id/git`. git 실패는 422.
class GitSummary {
  const GitSummary({required this.branch, required this.worktrees, required this.changedFiles, required this.recentCommits});

  /// detached HEAD면 null
  final String? branch;
  final List<Worktree> worktrees;

  /// `git status --porcelain` 줄 수
  final int changedFiles;

  /// 최근 10개
  final List<Commit> recentCommits;

  static GitSummary parse(Object? json) {
    final m = _as<Map>(json);
    return GitSummary(
      branch: _as<String>(m?['branch']),
      worktrees: _list(m?['worktrees'], Worktree.fromJson),
      changedFiles: _as<int>(m?['changed_files']) ?? 0,
      recentCommits: _list(m?['recent_commits'], Commit.fromJson),
    );
  }
}

// ---- worktree 합치기·정리 (DESIGN.md M6.1 "worktree 동작") ----

/// `POST /api/projects/:id/worktrees/merge` 성공.
class WorktreeMerged {
  const WorktreeMerged({required this.upToDate, required this.branch, required this.into});

  /// 이미 합쳐져 있어 아무것도 하지 않았다.
  final bool upToDate;
  final String branch;
  final String into;

  static WorktreeMerged parse(Object? json) {
    final m = _as<Map>(json);
    return WorktreeMerged(
      upToDate: m?['result'] == 'up_to_date',
      branch: _as<String>(m?['branch']) ?? '',
      into: _as<String>(m?['into']) ?? '',
    );
  }
}

/// `POST /api/projects/:id/worktrees/remove` 성공.
class WorktreeRemoved {
  const WorktreeRemoved({required this.branch, required this.branchDeleted});
  final String branch;

  /// 합쳐진 브랜치라 지웠다. false면 브랜치는 남아 있다.
  final bool branchDeleted;

  static WorktreeRemoved parse(Object? json) {
    final m = _as<Map>(json);
    return WorktreeRemoved(branch: _as<String>(m?['branch']) ?? '', branchDeleted: m?['branch_deleted'] == true);
  }
}

/// 합치기 충돌 409 본문의 `conflicts`. 충돌이 아니면 null.
abstract final class WorktreeConflict {
  static List<String>? from(Object? errorBody) {
    final list = _as<Map>(errorBody)?['conflicts'];
    if (list is! List) return null;
    return [for (final f in list) if (f is String) f];
  }
}

/// `2026-11-14T09:00:00+09:00` → `2026-11-14 09:00` (웹 `shortDate`, 작성자 시각 그대로).
String shortCommitDate(String iso) => iso.length < 16 ? iso : iso.substring(0, 16).replaceFirst('T', ' ');
