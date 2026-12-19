// 메모리/Git 패널(M5.5) API 타입 (Memory*, GitSummary).
//.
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
  const GitSummary({
    required this.branch,
    this.defaultBase,
    this.lastFetch,
    required this.worktrees,
    required this.changedFiles,
    required this.recentCommits,
  });

  /// detached HEAD면 null
  final String? branch;

  /// 새 worktree 기본 기준 (DESIGN.md 4.6). null이면 메인 폴더 HEAD.
  final String? defaultBase;

  /// 마지막 fetch 시각 (`FETCH_HEAD` 수정 시각). 모르면 null.
  final DateTime? lastFetch;
  final List<Worktree> worktrees;

  /// `git status --porcelain` 줄 수
  final int changedFiles;

  /// 최근 10개
  final List<Commit> recentCommits;

  static GitSummary parse(Object? json) {
    final m = _as<Map>(json);
    return GitSummary(
      branch: _as<String>(m?['branch']),
      defaultBase: _as<String>(m?['default_base']),
      lastFetch: switch (_as<String>(m?['last_fetch'])) {
        final v? => DateTime.tryParse(v),
        null => null,
      },
      worktrees: _list(m?['worktrees'], Worktree.fromJson),
      changedFiles: _as<int>(m?['changed_files']) ?? 0,
      recentCommits: _list(m?['recent_commits'], Commit.fromJson),
    );
  }
}

// ---- worktree 정리 ----

/// worktree를 정리하지 못하는 첫 이유 (DESIGN.md 6장 `cleanable`의 `blocked`).
enum CleanBlock {
  session('session'),
  locked('locked'),
  base('base'),
  detached('detached'),
  notMerged('not_merged'),
  missing('missing'),
  noCommits('no_commits'),
  changes('changes'),
  link('link'),
  ignored('ignored');

  const CleanBlock(this.wire);
  final String wire;

  static CleanBlock? parse(Object? v) {
    for (final b in values) {
      if (b.wire == v) return b;
    }
    return null;
  }
}

/// `GET /api/projects/:id/worktrees/cleanable` (M6.1 "정리 가능 표시").
class CleanableReport {
  const CleanableReport({
    this.paths = const [],
    this.blocked = const [],
    this.archived = const [],
    this.unmerged = const {},
  });

  /// 지워도 잃을 게 없는 worktree 경로.
  final List<String> paths;

  /// 정리 못 하는 worktree와 첫 이유. 옛 서버는 비어 있다.
  final List<(String, CleanBlock)> blocked;

  /// 보관됨: worktree 없는 안 합친 로컬 브랜치 (최근 커밋 순). 옛 서버는 비어 있다.
  final List<String> archived;

  /// 안 합친 worktree(서버가 준 경로) → 기준에 없는 커밋 수. 못 센 것·옛 서버는 없다.
  final Map<String, int> unmerged;
}

/// [CleanableReport]. 이상한 값과 모르는 이유는 건너뛴다.
CleanableReport parseCleanable(Object? json) {
  final m = _as<Map>(json);
  return CleanableReport(
    paths: [
      for (final p in _as<List>(m?['paths']) ?? const [])
        if (p is String && p.isNotEmpty) p,
    ],
    blocked: [
      for (final b in _as<List>(m?['blocked']) ?? const [])
        if (_as<Map>(b) case final e?)
          if ((_as<String>(e['path']), CleanBlock.parse(e['reason'])) case (final path?, final why?))
            if (path.isNotEmpty) (path, why),
    ],
    archived: [
      for (final a in _as<List>(m?['archived']) ?? const [])
        if (_as<String>(_as<Map>(a)?['branch']) case final b? when b.isNotEmpty) b,
    ],
    unmerged: {
      for (final b in _as<List>(m?['blocked']) ?? const [])
        if (_as<Map>(b) case final e?)
          if ((_as<String>(e['path']), _as<int>(e['unmerged'])) case (final path?, final n?))
            if (path.isNotEmpty && n > 0) path: n,
    },
  );
}

/// `POST /api/projects/:id/worktrees/remove` 성공.
class WorktreeRemoved {
  const WorktreeRemoved({required this.branch, required this.branchDeleted});
  final String branch;

  /// 브랜치를 지웠다(합쳐졌거나 사용자가 골랐다). false면 브랜치는 남아 있다.
  final bool branchDeleted;

  static WorktreeRemoved parse(Object? json) {
    final m = _as<Map>(json);
    return WorktreeRemoved(branch: _as<String>(m?['branch']) ?? '', branchDeleted: m?['branch_deleted'] == true);
  }
}

/// `2026-11-14T09:00:00+09:00` → `2026-11-14 09:00` (웹 `shortDate`, 작성자 시각 그대로).
String shortCommitDate(String iso) => iso.length < 16 ? iso : iso.substring(0, 16).replaceFirst('T', ' ');
