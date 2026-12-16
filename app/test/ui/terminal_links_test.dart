// 터미널 경로 Ctrl+클릭의 경로 찾기.

import 'dart:async';
import 'dart:io' show FileSystemEntityType, FileSystemException;

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/ui/terminal_links.dart';

void main() {
  group('pathCandidateAt', () {
    String? at(String line, int index) => pathCandidateAt(line, index)?.path;

    test('공백 사이 조각, 누른 자리가 그 안에 있어야 한다', () {
      const line = 'Wrote src/main.dart now';
      expect(at(line, 8), 'src/main.dart');
      expect(at(line, 6), 'src/main.dart');
      expect(at(line, 18), 'src/main.dart');
      expect(at(line, 2), 'Wrote');
      expect(at(line, 5), isNull, reason: '공백');
      expect(at(line, 99), isNull);
    });

    test('끝의 :줄, :줄:칸, 문장 부호를 떼고 밑줄은 :줄까지', () {
      final c = pathCandidateAt('see C:\\work\\app\\a.dart:12:3.', 6)!;
      expect(c.path, r'C:\work\app\a.dart');
      expect((c.start, c.end), (4, 'see C:\\work\\app\\a.dart:12:3'.length));
      expect(at('at lib/x.dart:7, then', 5), 'lib/x.dart');
      expect(at('(build/libs)', 3), 'build/libs');
    });

    test('드라이브 콜론은 남긴다', () {
      expect(at('C:/git/app', 0), 'C:/git/app');
      expect(at(r'C:\', 1), r'C:\');
    });

    test('따옴표·괄호·상자 문자가 경계다', () {
      expect(at('"C:\\a b\\c.txt"', 3), r'C:\a');
      expect(at('│ src/a.ts │', 3), 'src/a.ts');
      expect(at('⎿  Updated app/lib/x.dart', 15), 'app/lib/x.dart');
      expect(at("'./run.sh'", 3), './run.sh');
    });

    test('한글 경로 조각', () {
      expect(at(r'열기 C:\문서\보고서.md', 6), r'C:\문서\보고서.md');
    });
  });

  group('pathCandidatesAt', () {
    List<String> at(List<String> rows, int row, int index, {int cols = 40, Set<int> wrapped = const {}}) => [
      for (final c in pathCandidatesAt(
        row: row,
        index: index,
        cols: cols,
        rowText: (r) => r < 0 || r >= rows.length ? null : rows[r],
        isWrapped: wrapped.contains,
      ))
        c.path,
    ];

    test('다음 조각이 안 들어가서 나뉜 줄은 합친 경로를 먼저 본다', () {
      final rows = [r'  C:\Users\kimyo\AppData\Local\Temp\', r'  scratchpad\me\a.png'];
      const all = r'C:\Users\kimyo\AppData\Local\Temp\scratchpad\me\a.png';
      expect(at(rows, 0, 5), [all, r'C:\Users\kimyo\AppData\Local\Temp\']);
      expect(at(rows, 1, 5), [all, r'scratchpad\me\a.png']);
    });

    test('세 줄로 나뉜 경로', () {
      final rows = [r'C:\aaaaaaaaaaaaa\', r'bbbbbbbbbbbbbbbb\', 'c.txt:12.'];
      expect(at(rows, 1, 2, cols: 18).first, r'C:\aaaaaaaaaaaaa\bbbbbbbbbbbbbbbb\c.txt');
    });

    test('창이 넓어진 뒤 들여쓰기 없이 나뉜 시안 경로도 양쪽에서 찾는다', () {
      final rows = [
        r'C:\Users\kimyo\.codex\generated_images\01a27f24-c161-7270-8252-d7ad92cb399e\exec-',
        'eead176d-b449-45ef-9305-55fb370257e6.png',
      ];
      for (final row in [0, 1]) {
        expect(at(rows, row, 4, cols: 160).first, rows.join());
      }
      expect(at(['https://example.org/', '  file.png'], 0, 3), ['https://example.org/']);
    });

    test('터미널 폭에서 그대로 넘어간 줄', () {
      expect(at([r'see C:\work\a', r'pp\b.txt ok'], 1, 0, cols: 13, wrapped: {1}).first, r'C:\work\app\b.txt');
    });

    test('자리가 남는데 바뀐 줄, 줄 가운데 조각, 경로가 아닌 낱말은 합치지 않는다', () {
      expect(at([r'C:\git\', 'app'], 0, 2), [r'C:\git\']);
      expect(at([r'C:\git\aaaaaaaaaaaaaaaaaaaaaaaa ok yes', 'bbbbbbbbbb'], 0, 2), hasLength(1));
      expect(at(['${'a' * 38} ', 'bbbbbbbbbb'], 0, 2), hasLength(1));
    });
  });

  group('웹 주소', () {
    String? url(String line, int index) {
      final c = pathCandidateAt(line, index);
      return c == null ? null : terminalUrlOf(c.path);
    }

    test('http·https 주소를 찾고 끝의 문장 부호를 뗀다', () {
      const line = '링크: https://claude.ai/artifact/1B1AfhPc5NHnJy9QmnKQ4c 입니다';
      expect(url(line, 10), 'https://claude.ai/artifact/1B1AfhPc5NHnJy9QmnKQ4c');
      expect(url('see http://example.com/a?b=1&c=2#x.', 6), 'http://example.com/a?b=1&c=2#x');
      expect(url('[PR](https://github.com/o/r/pull/464)', 8), 'https://github.com/o/r/pull/464');
      expect(url('HTTPS://Example.com/', 2), 'HTTPS://Example.com/');
    });

    test('포트는 줄 번호로 떼지 않는다', () {
      expect(url('open http://127.0.0.1:8080', 8), 'http://127.0.0.1:8080');
      expect(url('http://localhost:3000/a:12', 3), 'http://localhost:3000/a:12');
    });

    test('붙은 한글은 주소가 아니다', () {
      expect(url('https://claude.ai/x입니다', 3), 'https://claude.ai/x');
    });

    test('http·https만, 호스트가 있어야 하고 경로는 주소가 아니다', () {
      expect(terminalUrlOf('file:///C:/a.txt'), isNull);
      expect(terminalUrlOf('javascript:alert(1)'), isNull);
      expect(terminalUrlOf('ftp://example.com'), isNull);
      expect(terminalUrlOf('https://'), isNull);
      expect(terminalUrlOf(r'C:\git\app'), isNull);
      expect(terminalUrlOf('src/https://x'), isNull);
      expect(terminalUrlOf('https://${'a' * 2100}.com'), isNull, reason: '너무 긴 주소');
    });

    test('여러 줄로 나뉜 주소를 잇는다', () {
      final rows = ['  https://claude.ai/artifact/', '  1B1AfhPc5NHnJy9QmnKQ4c'];
      final found = pathCandidatesAt(
        row: 1,
        index: 4,
        cols: 30,
        rowText: (r) => r < 0 || r >= rows.length ? null : rows[r],
        isWrapped: (_) => false,
      );
      expect(terminalUrlOf(found.first.path), 'https://claude.ai/artifact/1B1AfhPc5NHnJy9QmnKQ4c');
    });
  });

  group('resolveTerminalPath', () {
    FileSystemEntityType Function(String) fs(Map<String, FileSystemEntityType> known) =>
        (p) => known[p] ?? FileSystemEntityType.notFound;

    test('드라이브 절대 경로: / 를 \\ 로, 있는 파일·폴더만', () {
      final type = fs({
        r'C:\git\app\a.dart': FileSystemEntityType.file,
        r'C:\git\app\build\libs': FileSystemEntityType.directory,
      });
      expect(resolveTerminalPath('C:/git/app/a.dart', null, typeOf: type), (
        path: r'C:\git\app\a.dart',
        kind: TerminalPathKind.file,
      ));
      expect(resolveTerminalPath(r'C:\git\app\build\libs\', null, typeOf: type), (
        path: r'C:\git\app\build\libs',
        kind: TerminalPathKind.directory,
      ));
      expect(resolveTerminalPath(r'C:\git\app\missing.dart', null, typeOf: type), isNull);
    });

    test('상대 경로는 workspace 기준, . 과 .. 을 푼다', () {
      final type = fs({
        r'C:\git\app\src\a.dart': FileSystemEntityType.file,
        r'C:\git\other': FileSystemEntityType.directory,
      });
      expect(resolveTerminalPath('src/a.dart', r'C:\git\app', typeOf: type)?.path, r'C:\git\app\src\a.dart');
      expect(resolveTerminalPath(r'.\src\.\a.dart', r'C:\git\app\', typeOf: type)?.path, r'C:\git\app\src\a.dart');
      expect(resolveTerminalPath('../other', 'C:/git/app', typeOf: type)?.path, r'C:\git\other');
      expect(resolveTerminalPath('src/a.dart', null, typeOf: type), isNull, reason: 'workspace 없음');
      expect(resolveTerminalPath('src/a.dart', '', typeOf: type), isNull);
    });

    test('UNC, / 로 시작, ~, 너무 긴 조각, 드라이브 위로 .. 은 보지 않는다', () {
      FileSystemEntityType any(String _) => FileSystemEntityType.directory;
      expect(resolveTerminalPath(r'\\server\share', r'C:\git\app', typeOf: any), isNull);
      expect(resolveTerminalPath('/etc', r'C:\git\app', typeOf: any), isNull);
      expect(resolveTerminalPath(r'\Windows', r'C:\git\app', typeOf: any), isNull);
      expect(resolveTerminalPath('~/x', r'C:\git\app', typeOf: any), isNull);
      expect(resolveTerminalPath('a' * 1100, r'C:\git\app', typeOf: any), isNull);
      expect(resolveTerminalPath(r'..\..\..\x', r'C:\git', typeOf: any), isNull);
    });
  });

  test('finderArgs: macOS open은 파일을 -R로 고르기만, 경로는 -- 뒤', () {
    expect(finderArgs(['/select,', '/Users/me/a.jar']), ['-R', '--', '/Users/me/a.jar']);
    expect(finderArgs(['/Users/me/app']), ['--', '/Users/me/app']);
    expect(finderArgs(['-rf']), ['--', '-rf']);
  });

  test('explorerArgs: 폴더는 그 폴더, 파일은 /select, 로 고르기만', () {
    expect(explorerArgs((path: r'C:\git\app', kind: TerminalPathKind.directory)), [r'C:\git\app']);
    expect(explorerArgs((path: r'C:\git\app\a.jar', kind: TerminalPathKind.file)), ['/select,', r'C:\git\app\a.jar']);
  });

  group('TerminalPathCache', () {
    late List<String> looked;
    late DateTime now;
    late Completer<FileSystemEntityType> gate;
    TerminalPathCache make() => TerminalPathCache(
      now: () => now,
      typeOf: (p) {
        looked.add(p);
        return gate.future;
      },
    );

    setUp(() {
      looked = [];
      now = DateTime(2026, 12, 8);
      gate = Completer();
    });

    test('모르면 null, 같은 경로를 동시에 물으면 한 번만 본다', () async {
      final c = make();
      expect(c.known(r'C:\a'), isNull);
      final f1 = c.lookup(r'C:\a');
      final f2 = c.lookup(r'C:\a');
      gate.complete(FileSystemEntityType.file);
      expect(await f1, FileSystemEntityType.file);
      expect(await f2, FileSystemEntityType.file);
      expect(looked, [r'C:\a']);
      expect(c.known(r'C:\a'), FileSystemEntityType.file);
      expect(await c.lookup(r'C:\a'), FileSystemEntityType.file);
      expect(looked, hasLength(1));
    });

    test('잠깐 지나면 다시 본다', () async {
      final c = make();
      gate.complete(FileSystemEntityType.notFound);
      await c.lookup(r'C:\a');
      expect(c.known(r'C:\a'), FileSystemEntityType.notFound, reason: '없음도 기억한다');
      now = now.add(c.ttl + const Duration(milliseconds: 1));
      expect(c.known(r'C:\a'), isNull);
      await c.lookup(r'C:\a');
      expect(looked, hasLength(2));
    });

    test('보다가 실패하면 없음으로 본다', () async {
      final c = make();
      gate.completeError(const FileSystemException('x'));
      expect(await c.lookup(r'C:\a'), FileSystemEntityType.notFound);
    });
  });
}
