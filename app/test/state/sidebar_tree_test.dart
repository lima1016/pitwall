// 사이드바 트리 펼침 상태와 저장.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/settings/app_settings.dart';
import 'package:pitwall_app/state/sidebar_tree.dart';

void main() {
  late Directory dir;
  late File file;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('pitwall_tree_');
    file = File('${dir.path}${Platform.pathSeparator}pitwall${Platform.pathSeparator}app_settings.json');
  });
  tearDown(() => dir.deleteSync(recursive: true));

  Map<String, Object?> json() => (jsonDecode(file.readAsStringSync()) as Map).cast<String, Object?>();

  test('기본은 모두 접힘. 펼치기·접기는 알리고, 이미 펼친 것을 다시 펼치면 알리지 않는다', () {
    final tree = SidebarTree(SettingsStore(null));
    addTearDown(tree.dispose);
    var n = 0;
    tree.addListener(() => n++);
    expect(tree.isExpanded('p1'), isFalse);
    tree.expand('p1');
    expect(tree.isExpanded('p1'), isTrue);
    tree.expand('p1');
    expect(n, 1);
    tree.toggle('p1');
    expect(tree.isExpanded('p1'), isFalse);
    tree.toggle('p2');
    expect(tree.isExpanded('p2'), isTrue);
    expect(n, 3);
  });

  test('펼친 프로젝트 id를 sidebar_expanded에 저장하고 다시 켜면 불러온다. 테마·server_exe·모르는 필드는 그대로', () async {
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(jsonEncode({'theme': 'dark', 'server_exe': r'C:\x\pitwall.exe', 'other': 1}));
    final store = SettingsStore(file);
    final tree = SidebarTree(store);
    addTearDown(tree.dispose);
    tree.expand('p2');
    tree.expand('p1');
    await tree.saved;
    expect(json()['sidebar_expanded'], ['p1', 'p2']);
    expect(json()['theme'], 'dark');
    expect(json()['server_exe'], r'C:\x\pitwall.exe');
    expect(json()['other'], 1);

    final again = SidebarTree(SettingsStore(file));
    addTearDown(again.dispose);
    expect(again.isExpanded('p1'), isTrue);
    expect(again.isExpanded('p2'), isTrue);
    expect(again.isExpanded('p3'), isFalse);
  });

  test('테마 저장이 펼침 상태를 지우지 않고, 연달아 저장해도 둘 다 남는다', () async {
    final store = SettingsStore(file);
    final tree = SidebarTree(store);
    addTearDown(tree.dispose);
    tree.expand('p1');
    final theme = store.saveTheme(ThemeChoice.light);
    tree.toggle('p3');
    await Future.wait([theme, tree.saved]);
    expect(json()['theme'], 'light');
    expect(json()['sidebar_expanded'], ['p1', 'p3']);
  });

  test('없거나 깨졌거나 배열이 아니면 빈 목록. 문자열이 아닌 항목은 건너뛴다', () {
    expect(SettingsStore(null).loadExpandedProjects(), isEmpty);
    expect(SettingsStore(file).loadExpandedProjects(), isEmpty);
    file.parent.createSync(recursive: true);
    for (final body in ['{', '[]', '{"sidebar_expanded": "p1"}', '{"sidebar_expanded": null}']) {
      file.writeAsStringSync(body);
      expect(SettingsStore(file).loadExpandedProjects(), isEmpty, reason: body);
    }
    file.writeAsStringSync('{"sidebar_expanded": ["p1", 3, "", "p2"]}');
    expect(SettingsStore(file).loadExpandedProjects(), {'p1', 'p2'});
  });

  test('저장 파일에는 토큰·포트 같은 값이 없다', () async {
    final tree = SidebarTree(SettingsStore(file));
    addTearDown(tree.dispose);
    tree.expand('p1');
    await tree.saved;
    expect(json().keys.toSet(), {'sidebar_expanded'});
  });

  test('사이드바 접기: 기본은 펼침. 바꾸면 알리고 sidebar_collapsed에 저장, 다시 켜면 불러온다. 펼침 목록은 그대로', () async {
    file.parent.createSync(recursive: true);
    file.writeAsStringSync('{"sidebar_expanded": ["p1"], "theme": "dark"}');
    final tree = SidebarTree(SettingsStore(file));
    addTearDown(tree.dispose);
    expect(tree.collapsed, isFalse);
    var n = 0;
    tree.addListener(() => n++);
    tree.toggleCollapsed();
    expect(tree.collapsed, isTrue);
    expect(n, 1);
    await tree.saved;
    expect(json(), {
      'sidebar_expanded': ['p1'],
      'theme': 'dark',
      'sidebar_collapsed': true,
    });
    final again = SidebarTree(SettingsStore(file));
    addTearDown(again.dispose);
    expect(again.collapsed, isTrue);
    expect(again.isExpanded('p1'), isTrue);
    again.toggleCollapsed();
    await again.saved;
    expect(json()['sidebar_collapsed'], false);
  });

  test('sidebar_collapsed가 없거나 true가 아니면 펼침', () {
    file.parent.createSync(recursive: true);
    for (final body in [
      '',
      '{}',
      '{"sidebar_collapsed": "yes"}',
      '{"sidebar_collapsed": 1}',
      '{"sidebar_collapsed": false}',
    ]) {
      file.writeAsStringSync(body);
      expect(SettingsStore(file).loadSidebarCollapsed(), isFalse, reason: body);
    }
    file.writeAsStringSync('{"sidebar_collapsed": true}');
    expect(SettingsStore(file).loadSidebarCollapsed(), isTrue);
  });

  // 프로젝트 순서.
  group('project_order', () {
    test('정렬하지 않고 그대로 저장하고, 다른 필드는 그대로', () async {
      file.parent.createSync(recursive: true);
      file.writeAsStringSync(
        jsonEncode({
          'theme': 'dark',
          'sidebar_expanded': ['p1'],
        }),
      );
      final store = SettingsStore(file);
      await store.saveProjectOrder(['b', 'a']);
      expect(store.loadProjectOrder(), ['b', 'a']);
      expect(json()['theme'], 'dark');
      expect(json()['sidebar_expanded'], ['p1']);
    });

    test('깨진 값은 빈 순서. 문자열이 아닌 것·빈 문자열·중복은 버린다', () {
      file.parent.createSync(recursive: true);
      file.writeAsStringSync('{"project_order": 3}');
      expect(SettingsStore(file).loadProjectOrder(), isEmpty);
      file.writeAsStringSync('{"project_order": ["a", 1, "", "a", "b"]}');
      expect(SettingsStore(file).loadProjectOrder(), ['a', 'b']);
      expect(SettingsStore(null).loadProjectOrder(), isEmpty);
    });

    test('저장된 순서가 먼저, 없는 것은 들어온 순서대로 뒤에. 모르는 id는 무시', () async {
      file.parent.createSync(recursive: true);
      file.writeAsStringSync(
        jsonEncode({
          'project_order': ['c', 'z', 'a'],
        }),
      );
      final tree = SidebarTree(SettingsStore(file));
      addTearDown(tree.dispose);
      expect(tree.ordered(['a', 'b', 'c', 'd'], (s) => s), ['c', 'a', 'b', 'd']);
    });

    test('moveProject는 화면 순서 전체를 저장하고 알린다. 다시 켜도 같다', () async {
      final tree = SidebarTree(SettingsStore(file));
      addTearDown(tree.dispose);
      var n = 0;
      tree.addListener(() => n++);
      tree.moveProject(['a', 'b', 'c'], 'c', 0);
      expect(n, 1);
      expect(tree.ordered(['a', 'b', 'c'], (s) => s), ['c', 'a', 'b']);
      tree.moveProject(['c', 'a', 'b'], 'c', 99);
      expect(tree.ordered(['a', 'b', 'c'], (s) => s), ['a', 'b', 'c']);
      await tree.saved;
      expect(json()['project_order'], ['a', 'b', 'c']);
      final again = SidebarTree(SettingsStore(file));
      addTearDown(again.dispose);
      expect(again.ordered(['c', 'b', 'a'], (s) => s), ['a', 'b', 'c']);
    });

    test('없는 id를 옮기면 아무것도 하지 않는다', () {
      final tree = SidebarTree(SettingsStore(null));
      addTearDown(tree.dispose);
      var n = 0;
      tree.addListener(() => n++);
      tree.moveProject(['a', 'b'], 'x', 0);
      expect(n, 0);
      expect(tree.ordered(['a', 'b'], (s) => s), ['a', 'b']);
    });
  });

  // 주인이 지워진 값은 디스크에서도 뺀다 (split_layouts와 같다).
  test('같은 서버 목록에서 빠진 프로젝트 id만 sidebar_expanded·project_order에서 뺀다. 그대로면 쓰지 않는다', () async {
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(jsonEncode({'sidebar_expanded': ['p1', 'p2'], 'project_order': ['p2', 'p3', 'p1']}));
    final tree = SidebarTree(SettingsStore(file));
    addTearDown(tree.dispose);
    final stamp = file.lastModifiedSync();
    tree.seeProjects(1, {'p1', 'p2', 'p3'});
    tree.seeProjects(1, {'p1', 'p2', 'p3'});
    await tree.saved;
    expect(file.lastModifiedSync(), stamp, reason: '바뀐 것이 없으면 쓰지 않는다');

    tree.seeProjects(1, {'p1', 'p3'});
    await tree.saved;
    expect(tree.isExpanded('p2'), isFalse);
    expect(json()['sidebar_expanded'], ['p1']);
    expect(json()['project_order'], ['p3', 'p1']);
  });

  // 다른 PITWALL_HOME의 서버(다른 프로젝트 목록)에 붙어도 이 서버에서 본 적 없는 id는 지우지 않는다.
  test('다시 연결되면(다른 서버일 수 있다) 처음 목록은 비교하지 않는다', () async {
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(jsonEncode({'sidebar_expanded': ['p1'], 'project_order': ['p1', 'p2']}));
    final tree = SidebarTree(SettingsStore(file));
    addTearDown(tree.dispose);
    final stamp = file.lastModifiedSync();
    tree.seeProjects(1, {'p1', 'p2'});
    tree.seeProjects(2, {'other'});
    tree.seeProjects(2, const {});
    await tree.saved;
    expect(file.lastModifiedSync(), stamp, reason: '처음 보는 서버 목록에 없는 id는 남긴다');
    expect(tree.isExpanded('p1'), isTrue);
  });
}
