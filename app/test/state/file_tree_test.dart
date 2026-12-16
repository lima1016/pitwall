// 파일 탭 트리와 [@ 세션에 넣기] 규칙.

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/api/file_types.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/state/file_tree.dart';

import '../widget_test.dart' show session;

List<String> rows(FileTree t, Set<String> expanded) => [
  for (final r in t.visible(expanded)) '${'  ' * r.depth}${r.node.name}${r.node.isDir ? '/' : ''}',
];

void main() {
  group('트리', () {
    final tree = FileTree.build(['b.txt', 'src/main.rs', 'A.md', 'src/ui/x.dart', 'docs/z.md', 'src/a.rs', 'b.txt']);

    test('처음엔 모두 접힘: 폴더 먼저, 각각 이름순(대소문자 무시), 중복 없음', () {
      expect(rows(tree, {}), ['docs/', 'src/', 'A.md', 'b.txt']);
    });

    test('편 폴더 안만 보인다. 접힌 부모 안의 편 폴더는 안 보인다', () {
      expect(rows(tree, {'src'}), ['docs/', 'src/', '  ui/', '  a.rs', '  main.rs', 'A.md', 'b.txt']);
      expect(rows(tree, {'src', 'src/ui'}), ['docs/', 'src/', '  ui/', '    x.dart', '  a.rs', '  main.rs', 'A.md', 'b.txt']);
      expect(rows(tree, {'src/ui'}), ['docs/', 'src/', 'A.md', 'b.txt']);
    });

    test('줄의 경로는 root 기준 상대 경로', () {
      final ui = tree.visible({'src', 'src/ui'}).firstWhere((r) => r.node.name == 'x.dart');
      expect(ui.node.path, 'src/ui/x.dart');
      expect(tree.visible({}).first.node.path, 'docs');
    });

    test('빈 목록', () => expect(FileTree.build(const []).visible({}), isEmpty));

    test('정렬되지 않은 목록(같은 폴더를 다시 들르거나 중복이 떨어져 있어도)은 정렬된 목록과 같은 트리', () {
      const messy = ['src/b.rs', 'docs/z.md', 'src/a.rs', 'src/ui/x.dart', 'src/b.rs', 'top.md', 'src/ui/x.dart', 'docs/Y.md'];
      final sorted = [...messy]..sort();
      const all = {'src', 'src/ui', 'docs'};
      expect(rows(FileTree.build(messy), all), rows(FileTree.build(sorted), all));
      expect(rows(FileTree.build(messy), all), ['docs/', '  Y.md', '  z.md', 'src/', '  ui/', '    x.dart', '  a.rs', '  b.rs', 'top.md']);
    });
  });

  group('파일 이름 검색', () {
    // 서버가 정렬해서 준 순서.
    final index = FileIndex(const ['README.md', 'docs/main-notes.md', 'main/x.txt', 'src/main.rs', 'src/ui/Main_View.dart']);

    test('대소문자 무시, 파일 이름에 맞은 것 먼저, 각 묶음은 받은 순서', () {
      expect(index.search('MAIN'), ['docs/main-notes.md', 'src/main.rs', 'src/ui/Main_View.dart', 'main/x.txt']);
    });

    test('낱말이 여럿이면 모두 들어 있어야 한다. 이름에 다 맞아야 이름 묶음', () {
      expect(index.search('ui main'), ['src/ui/Main_View.dart']);
      expect(index.search('main md'), ['docs/main-notes.md']);
      expect(index.search('src main'), ['src/main.rs', 'src/ui/Main_View.dart'], reason: 'src는 경로에만 있다');
    });

    test('빈 검색어나 맞는 것이 없으면 빈 목록', () {
      expect(index.search('  '), isEmpty);
      expect(index.search('zzz'), isEmpty);
    });

    test('2만 개에서 결과가 전부 맞아도 정렬 없이 한 번 훑는다 (원래 순서 유지)', () {
      final files = [for (var i = 0; i < 20000; i++) 'src/m$i/file_$i.dart'];
      final hits = FileIndex(files).search('file');
      expect(hits.length, 20000);
      expect(hits.first, files.first);
      expect(hits.last, files.last);
    });
  });

  group('[@ 세션에 넣기]', () {
    const root = r'C:\git\app';
    Session owned(Status status, {String workspace = r'C:\git\app'}) =>
        session('taga1111', tag: 'taga1111', status: status, workspace: workspace);

    test('owned이고 working/idle, 작업 위치가 그 worktree 루트일 때만 누를 수 있다', () {
      expect(mentionState(owned(Status.working), root, 'src/main.rs'), MentionState.ready);
      expect(mentionState(owned(Status.idle, workspace: 'c:/git/app/'), root, 'src'), MentionState.ready);
    });

    test('응답을 기다리는 중에는 넣지 않는다 (메뉴를 고를 수 있다)', () {
      expect(mentionState(owned(Status.needsPermission), root, 'a'), MentionState.waiting);
      expect(mentionState(owned(Status.needsInput), root, 'a'), MentionState.waiting);
    });

    test('준비됨(starting): Claude가 첫 hook을 보낸 뒤(id가 tag에서 바뀜)면 넣을 수 있고, 그 전이면 막는다', () {
      // 묶기 전: 서버가 세션 id를 tag 그대로 둔다(Claude가 뜨는 중, 신뢰 확인 메뉴가 있을 수 있다).
      expect(mentionState(owned(Status.starting), root, 'a'), MentionState.starting);
      // 첫 hook(SessionStart) 뒤: id가 Claude session_id로 바뀐다 = 입력칸이 떠 있다.
      final bound = session('0b8e-claude-id', tag: 'taga1111', status: Status.starting, workspace: root);
      expect(mentionState(bound, root, 'src/main.rs'), MentionState.ready);
    });

    test('공백 경로는 막는다', () {
      expect(mentionState(owned(Status.idle), root, 'my docs/a.md'), MentionState.space);
      expect(mentionState(owned(Status.idle), root, 'a\x1b[2J.md'), MentionState.space, reason: '제어 문자');
      expect(mentionState(owned(Status.idle), root, 'a\u007f.md'), MentionState.space);
    });

    test('observed, 끝난 세션, 하위 폴더 작업 위치, 세션 없음은 보이지 않는다', () {
      expect(mentionState(session('obsa1111', workspace: root), root, 'a'), MentionState.hidden);
      expect(mentionState(owned(Status.stopped), root, 'a'), MentionState.hidden);
      expect(mentionState(owned(Status.idle, workspace: r'C:\git\app\src'), root, 'a'), MentionState.hidden);
      expect(mentionState(null, root, 'a'), MentionState.hidden);
    });

    test('넣는 글자는 @경로 + 공백 하나, Enter 없음', () {
      expect(mentionText('src/main.rs'), '@src/main.rs ');
      expect(mentionText('src'), '@src ');
    });
  });

  test('바뀐 파일을 둔 폴더: 모든 조상, 맨 위 파일은 폴더 없음', () {
    expect(changedDirs(['README.md', 'src/ui/x.dart', 'src/a.rs', 'docs/z.md']), {'src', 'src/ui', 'docs'});
    expect(changedDirs(const []), isEmpty);
  });

  group('API 타입', () {
    test('목록: 모양이 틀린 항목은 건너뛴다', () {
      final l = FileListing.parse({
        'root': r'C:\git\app',
        'files': ['a', 1, '', 'b/c'],
        'truncated': true,
      });
      expect((l.root, l.truncated), (r'C:\git\app', true));
      expect(l.files, ['a', 'b/c']);
      expect(FileListing.parse(null).files, isEmpty);
    });

    test('changed: 있으면 목록, 옛 서버(필드 없음)는 null', () {
      expect(FileListing.parse({'files': ['a'], 'changed': ['a', 2, '']}).changed, ['a']);
      expect(FileListing.parse({'files': ['a'], 'changed': []}).changed, isEmpty);
      expect(FileListing.parse({'files': ['a']}).changed, isNull);
    });

    test('내용: 텍스트 또는 skipped', () {
      final t = FileContent.parse({'path': 'a', 'content': 'x'});
      expect((t.content, t.skipped), ('x', null));
      final b = FileContent.parse({'path': 'a', 'skipped': 'too_large'});
      expect((b.content, b.skipped), (null, 'too_large'));
      expect(FileContent.parse({'path': 'a'}).skipped, 'binary');
    });
  });
}
