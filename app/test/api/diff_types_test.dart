import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/api/diff_types.dart';

void main() {
  test('parses diff list with base and entries', () {
    final l = DiffList.parse({
      'root': 'C:/work/app',
      'base': 'origin/develop',
      'auto': true,
      'candidates': ['origin/develop', 'main'],
      'files': [
        {'path': 'a.rs', 'status': 'modified', 'added': 3, 'removed': 1, 'binary': false},
        {'path': 'b.rs', 'status': 'renamed', 'old_path': 'old.rs', 'added': 0, 'removed': 0, 'binary': false},
        {'status': 'added'},
      ],
      'truncated': false,
    });
    expect(l.base, 'origin/develop');
    expect(l.auto, isTrue);
    expect(l.candidates, ['origin/develop', 'main']);
    expect(l.files.map((f) => f.path), ['a.rs', 'b.rs']);
    expect(l.files[0].added, 3);
    expect(l.files[1].oldPath, 'old.rs');
  });

  test('null base means uncommitted only', () {
    final l = DiffList.parse({'root': 'r', 'base': null, 'auto': false, 'candidates': [], 'files': [], 'truncated': true});
    expect(l.base, isNull);
    expect(l.truncated, isTrue);
  });

  test('parses file diff hunks and line numbers', () {
    final f = FileDiff.parse({
      'path': 'a.rs',
      'binary': false,
      'too_large': false,
      'hunks': [
        {
          'old_start': 10,
          'old_lines': 2,
          'new_start': 10,
          'new_lines': 2,
          'lines': [
            {'kind': 'ctx', 'old_no': 10, 'new_no': 10, 'text': 'a'},
            {'kind': 'del', 'old_no': 11, 'text': 'b'},
            {'kind': 'add', 'new_no': 11, 'text': 'c'},
          ],
        },
      ],
    });
    final lines = f.hunks.single.lines;
    expect(lines.map((l) => l.kind), [LineKind.ctx, LineKind.del, LineKind.add]);
    expect(lines[1].oldNo, 11);
    expect(lines[1].newNo, isNull);
    expect(lines[2].text, 'c');
    expect(f.tooLarge, isFalse);
  });
}
