// diff API 타입 (DESIGN.md M6.2). 파싱 원칙은 file_types.dart와 같다: 못 읽는 항목은 건너뛴다.

T? _as<T>(Object? v) => v is T ? v : null;

/// `GET /api/projects/:id/diff`. [base]가 null이면 커밋 안 한 것만과 비교했다.
class DiffList {
  const DiffList({
    required this.root,
    this.base,
    this.auto = false,
    this.candidates = const [],
    this.files = const [],
    this.truncated = false,
  });
  final String root;
  final String? base;
  final bool auto;
  final List<String> candidates;
  final List<DiffEntry> files;
  final bool truncated;

  static DiffList parse(Object? json) {
    final m = _as<Map>(json);
    return DiffList(
      root: _as<String>(m?['root']) ?? '',
      base: _as<String>(m?['base']),
      auto: _as<bool>(m?['auto']) ?? false,
      candidates: [
        for (final c in _as<List>(m?['candidates']) ?? const [])
          if (c is String && c.isNotEmpty) c,
      ],
      files: [
        for (final f in _as<List>(m?['files']) ?? const []) ?DiffEntry.parse(f),
      ],
      truncated: _as<bool>(m?['truncated']) ?? false,
    );
  }
}

class DiffEntry {
  const DiffEntry({
    required this.path,
    required this.status,
    this.oldPath,
    this.added = 0,
    this.removed = 0,
    this.binary = false,
  });
  final String path;

  /// `added` | `modified` | `deleted` | `renamed`.
  final String status;
  final String? oldPath;
  final int added;
  final int removed;
  final bool binary;

  static DiffEntry? parse(Object? json) {
    final m = _as<Map>(json);
    final path = _as<String>(m?['path']);
    if (path == null || path.isEmpty) return null;
    return DiffEntry(
      path: path,
      status: _as<String>(m?['status']) ?? 'modified',
      oldPath: _as<String>(m?['old_path']),
      added: _as<int>(m?['added']) ?? 0,
      removed: _as<int>(m?['removed']) ?? 0,
      binary: _as<bool>(m?['binary']) ?? false,
    );
  }
}

/// `GET /api/projects/:id/diff/file`.
class FileDiff {
  const FileDiff({required this.path, this.oldPath, this.binary = false, this.tooLarge = false, this.hunks = const []});
  final String path;
  final String? oldPath;
  final bool binary;
  final bool tooLarge;
  final List<Hunk> hunks;

  static FileDiff parse(Object? json) {
    final m = _as<Map>(json);
    return FileDiff(
      path: _as<String>(m?['path']) ?? '',
      oldPath: _as<String>(m?['old_path']),
      binary: _as<bool>(m?['binary']) ?? false,
      tooLarge: _as<bool>(m?['too_large']) ?? false,
      hunks: [
        for (final h in _as<List>(m?['hunks']) ?? const [])
          if (_as<Map>(h) case final hm?) Hunk.parse(hm),
      ],
    );
  }
}

class Hunk {
  const Hunk({
    required this.oldStart,
    required this.oldLines,
    required this.newStart,
    required this.newLines,
    this.lines = const [],
  });
  final int oldStart;
  final int oldLines;
  final int newStart;
  final int newLines;
  final List<DiffLine> lines;

  static Hunk parse(Map m) => Hunk(
    oldStart: _as<int>(m['old_start']) ?? 0,
    oldLines: _as<int>(m['old_lines']) ?? 0,
    newStart: _as<int>(m['new_start']) ?? 0,
    newLines: _as<int>(m['new_lines']) ?? 0,
    lines: [
      for (final l in _as<List>(m['lines']) ?? const []) ?DiffLine.parse(l),
    ],
  );
}

enum LineKind { ctx, add, del }

class DiffLine {
  const DiffLine({required this.kind, this.oldNo, this.newNo, required this.text});
  final LineKind kind;
  final int? oldNo;
  final int? newNo;
  final String text;

  static DiffLine? parse(Object? json) {
    final m = _as<Map>(json);
    final kind = switch (_as<String>(m?['kind'])) {
      'ctx' => LineKind.ctx,
      'add' => LineKind.add,
      'del' => LineKind.del,
      _ => null,
    };
    if (kind == null) return null;
    return DiffLine(
      kind: kind,
      oldNo: _as<int>(m?['old_no']),
      newNo: _as<int>(m?['new_no']),
      text: _as<String>(m?['text']) ?? '',
    );
  }
}
