import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/api/diff_types.dart';
import 'package:pitwall_app/state/review.dart';

ReviewComment c(String path, int start, String text, {int? end, Side side = Side.added, String quoted = 'q'}) =>
    ReviewComment(path: path, start: start, end: end ?? start, side: side, text: text, quoted: quoted);

String msg(List<ReviewComment> cs) => reviewMessage(cs, header: 'H', deletedMark: '(del)');

void main() {
  test('message orders by path then line', () {
    final m = msg([c('b.rs', 1, 'B'), c('a.rs', 9, 'A9'), c('a.rs', 2, 'A2')]);
    expect(m.indexOf('a.rs:2') < m.indexOf('a.rs:9'), isTrue);
    expect(m.indexOf('a.rs:9') < m.indexOf('b.rs:1'), isTrue);
    expect(m.startsWith('H\n\n'), isTrue);
  });

  test('message formats range, quote and deleted line', () {
    final m = msg([
      c('a.rs', 42, 'fix', end: 43, quoted: 'let x = 1;'),
      c('b.rs', 7, 'gone', side: Side.removed),
    ]);
    expect(m, 'H\n\na.rs:42-43\n  > let x = 1;\n  fix\n\nb.rs:7 (del)\n  > q\n  gone');
  });

  test('message strips paste end and keeps newlines', () {
    final m = msg([c('a.rs', 1, 'x\x1b[201~y\n둘째\tz', quoted: 'p\x1b[200~')]);
    expect(m.contains('\x1b'), isFalse);
    expect(m, contains('  xy\n  둘째\tz'));
    expect(m, contains('  > p'));
  });

  test('quote is cut to 120 and keeps first line only', () {
    final m = msg([c('a.rs', 1, 't', quoted: '${'x' * 200}\nsecond')]);
    expect(m, contains('  > ${'x' * reviewQuoteMax}\n'));
    expect(m.contains('second'), isFalse);
  });

  test('bytes count utf8', () {
    expect(reviewBytes('가'), 3);
    expect(reviewMaxBytes, 8192);
  });

  test('add, count, edit, remove, clear per root', () {
    final r = ReviewState();
    final a = c('a.rs', 1, 'one');
    r.add('R1', a);
    r.add('R1', c('b.rs', 2, 'two'));
    r.add('R2', c('a.rs', 1, 'other'));
    expect(r.count('R1'), 2);
    expect(r.count('R1', path: 'a.rs'), 1);
    r.edit('R1', a, 'changed');
    expect(r.comments('R1').first.text, 'changed');
    r.remove('R1', a);
    expect(r.count('R1'), 1);
    r.clear('R1');
    expect(r.count('R1'), 0);
    expect(r.count('R2'), 1);
  });

  test('forget roots drops comments and base of gone roots', () {
    final r = ReviewState();
    r.add('R1', c('a.rs', 1, 'x'));
    r.setBase('R1', 'main');
    r.add('R2', c('a.rs', 1, 'y'));
    r.forgetRoots({'R2'});
    expect(r.count('R1'), 0);
    expect(r.baseOverride('R1'), isNull);
    expect(r.count('R2'), 1);
  });

  test('reanchor marks changed lines stale', () {
    final r = ReviewState();
    final same = c('a.rs', 11, 'k', quoted: 'keep');
    final moved = c('a.rs', 12, 'm', quoted: 'old text');
    final del = c('a.rs', 5, 'd', side: Side.removed, quoted: 'gone');
    r.add('R', same);
    r.add('R', moved);
    r.add('R', del);
    final diff = FileDiff(path: 'a.rs', binary: false, tooLarge: false, hunks: [
      Hunk(oldStart: 5, oldLines: 1, newStart: 11, newLines: 2, lines: const [
        DiffLine(kind: LineKind.del, oldNo: 5, text: 'gone'),
        DiffLine(kind: LineKind.add, newNo: 11, text: 'keep'),
        DiffLine(kind: LineKind.add, newNo: 12, text: 'new text'),
      ]),
    ]);
    r.reanchor('R', 'a.rs', diff);
    expect(same.stale, isFalse);
    expect(moved.stale, isTrue);
    expect(del.stale, isFalse);
  });
}
