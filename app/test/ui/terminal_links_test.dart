// 터미널 경로 Ctrl+클릭의 경로 찾기 (DESIGN.md 8.1 "경로 Ctrl+클릭").

import 'dart:io' show FileSystemEntityType;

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

  test('explorerArgs: 폴더는 그 폴더, 파일은 /select, 로 고르기만', () {
    expect(explorerArgs((path: r'C:\git\app', kind: TerminalPathKind.directory)), [r'C:\git\app']);
    expect(explorerArgs((path: r'C:\git\app\a.jar', kind: TerminalPathKind.file)), ['/select,', r'C:\git\app\a.jar']);
  });
}
