// 읽기 전용 파일 API 타입 (DESIGN.md 6.1 "파일 API 세부", 8.1 "오른쪽 패널 파일 탭").
//
// 파싱 원칙은 types.dart와 같다: 모양이 틀리면 빈 목록, 못 읽는 항목은 그 항목만 건너뛴다.

T? _as<T>(Object? v) => v is T ? v : null;

/// `GET /api/projects/:id/files?root=`. `root`는 서버가 고른 worktree 경로, `files`는 그 기준 상대 경로(`/`).
class FileListing {
  const FileListing({required this.root, required this.files, this.truncated = false});
  final String root;
  final List<String> files;

  /// 20,000개를 넘어 앞에서 잘랐다.
  final bool truncated;

  static FileListing parse(Object? json) {
    final m = _as<Map>(json);
    return FileListing(
      root: _as<String>(m?['root']) ?? '',
      files: [
        for (final f in _as<List>(m?['files']) ?? const [])
          if (f is String && f.isNotEmpty) f,
      ],
      truncated: _as<bool>(m?['truncated']) ?? false,
    );
  }
}

/// `GET /api/projects/:id/files/content`. 텍스트면 [content], 아니면 [skipped](`binary`, `too_large`).
class FileContent {
  const FileContent({required this.path, this.content, this.skipped});
  final String path;
  final String? content;
  final String? skipped;

  static FileContent parse(Object? json) {
    final m = _as<Map>(json);
    final content = _as<String>(m?['content']);
    return FileContent(
      path: _as<String>(m?['path']) ?? '',
      content: content,
      // 둘 다 없으면 보여 줄 것이 없으므로 바이너리로 본다.
      skipped: _as<String>(m?['skipped']) ?? (content == null ? 'binary' : null),
    );
  }
}
