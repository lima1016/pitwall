// 오른쪽 패널 파일 탭의 트리와 [@ 세션에 넣기] 규칙 (DESIGN.md 8.1 "2026-12-01 오른쪽 패널 파일 탭").
// 화면과 떼어 둔 순수 로직이다.

import '../api/launch_types.dart' show pathKey;
import '../api/types.dart';

/// 트리의 폴더 하나. 자식은 폴더 먼저, 그다음 파일, 각각 이름순(대소문자 무시).
class FileNode {
  FileNode._(this.name, this.path, {required this.isDir});
  final String name;

  /// root 기준 상대 경로(`/`). 맨 위(root)는 빈 문자열.
  final String path;
  final bool isDir;
  final List<FileNode> children = [];
}

/// 화면에 보이는 줄 하나.
class FileRow {
  const FileRow(this.node, this.depth);
  final FileNode node;
  final int depth;
}

int _byName(FileNode a, FileNode b) {
  if (a.isDir != b.isDir) return a.isDir ? -1 : 1;
  final c = a.name.toLowerCase().compareTo(b.name.toLowerCase());
  return c != 0 ? c : a.name.compareTo(b.name);
}

/// 서버의 평평한 목록으로 만든 트리.
class FileTree {
  FileTree._(this.root);
  final FileNode root;

  factory FileTree.build(Iterable<String> files) {
    final root = FileNode._('', '', isDir: true);
    final dirs = <String, FileNode>{'': root};
    FileNode dirOf(String path) {
      final found = dirs[path];
      if (found != null) return found;
      final cut = path.lastIndexOf('/');
      final parent = dirOf(cut < 0 ? '' : path.substring(0, cut));
      final node = FileNode._(path.substring(cut + 1), path, isDir: true);
      parent.children.add(node);
      return dirs[path] = node;
    }

    final seen = <String>{};
    for (final f in files) {
      if (f.isEmpty || f.endsWith('/') || !seen.add(f)) continue;
      final cut = f.lastIndexOf('/');
      final parent = dirOf(cut < 0 ? '' : f.substring(0, cut));
      parent.children.add(FileNode._(f.substring(cut + 1), f, isDir: false));
    }
    for (final d in dirs.values) {
      d.children.sort(_byName);
    }
    return FileTree._(root);
  }

  /// 편 폴더([expanded])의 안만 펼친 줄 목록.
  List<FileRow> visible(Set<String> expanded) {
    final out = <FileRow>[];
    void walk(FileNode dir, int depth) {
      for (final n in dir.children) {
        out.add(FileRow(n, depth));
        if (n.isDir && expanded.contains(n.path)) walk(n, depth + 1);
      }
    }

    walk(root, 0);
    return out;
  }
}

/// 파일 이름 검색 색인. 목록을 받을 때 한 번 만들고, 글자를 칠 때마다 목록을 한 번만 훑는다.
/// - 소문자 경로를 미리 만들어 둔다. 대문자가 없는 경로는 `toLowerCase`가 같은 문자열을 돌려주므로 메모리가 늘지 않는다.
/// - 다시 정렬하지 않는다: 서버가 정렬해서 주므로, 파일 이름에 맞은 것 / 경로에만 맞은 것으로 나누기만 한다(O(n)).
class FileIndex {
  FileIndex(this.files) : _lower = List.generate(files.length, (i) => files[i].toLowerCase(), growable: false);
  final List<String> files;
  final List<String> _lower;

  static final _space = RegExp(r'\s+');

  /// 공백으로 나눈 낱말이 모두 경로에 들어 있는 파일(대소문자 무시). 파일 이름에 맞은 것 먼저,
  /// 각 묶음 안은 받은 순서 그대로. 빈 검색어면 빈 목록.
  List<String> search(String query) {
    final terms = query.toLowerCase().split(_space).where((t) => t.isNotEmpty).toList(growable: false);
    if (terms.isEmpty) return const [];
    final byName = <String>[];
    final byPath = <String>[];
    for (var i = 0; i < _lower.length; i++) {
      final l = _lower[i];
      var all = true;
      for (final t in terms) {
        if (!l.contains(t)) {
          all = false;
          break;
        }
      }
      if (!all) continue;
      final nameStart = l.lastIndexOf('/') + 1;
      var inName = true;
      for (final t in terms) {
        if (l.indexOf(t, nameStart) < 0) {
          inName = false;
          break;
        }
      }
      (inName ? byName : byPath).add(files[i]);
    }
    return byName..addAll(byPath);
  }
}

/// [@ 세션에 넣기] 버튼 상태.
enum MentionState {
  /// 보이지 않는다: owned가 아니거나, 작업 위치가 그 worktree 루트가 아니거나, 끝난 세션.
  hidden,

  /// 누를 수 있다.
  ready,

  /// 시작 중.
  starting,

  /// 권한·입력 응답을 기다리는 중. 터미널에 선택 메뉴가 떠 있어 글자가 메뉴를 고를 수 있다.
  waiting,

  /// 경로에 공백(또는 제어 문자)이 있다. `@` 참조 형식이 공식 문서에 없다.
  space,
}

/// 세션 [s]에 `root`(서버가 고른 worktree 경로) 기준 [rel]을 넣을 수 있는지.
MentionState mentionState(Session? s, String root, String rel) {
  if (s == null || !s.isOwned || s.status.isFinished || root.isEmpty) return MentionState.hidden;
  if (pathKey(s.workspace) != pathKey(root)) return MentionState.hidden;
  if (s.status.isWaiting) return MentionState.waiting;
  if (s.status != Status.working && s.status != Status.idle) return MentionState.starting;
  // 공백과 제어 문자(ESC 등)는 터미널 입력으로 보내지 않는다.
  if (rel.contains(RegExp(r'[\s\x00-\x1f\x7f]'))) return MentionState.space;
  return MentionState.ready;
}

/// 터미널에 넣는 글자: `@경로 `. Enter는 넣지 않는다(사용자가 이어서 쓰고 직접 보낸다).
String mentionText(String rel) => '@$rel ';
