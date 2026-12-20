// 앱 설정 (DESIGN.md 7.2). `%APPDATA%\pitwall\app_settings.json` 한 파일.
// 필드: `theme`(앱이 읽고 쓴다), `palette`(PaletteChoice의 색 묶음과 바탕 그림, 앱이 읽고 쓴다), `server_exe`(사용자가 직접 넣고 앱은 읽기만 한다),
// `sidebar_expanded`(사이드바 트리에서 펼친 프로젝트 id 배열, 앱이 읽고 쓴다),
// `sidebar_collapsed`(bool, 기본 false, 사이드바 전체 접기, 앱이 읽고 쓴다),
// `project_order`(사이드바 프로젝트 순서, 앱이 읽고 쓴다),
// `pet`(펫 설정 객체, pet_settings.dart가 읽고 쓴다),
// `language`("system" | "ko" | "en", 앱이 읽고 쓴다),
// `update_check`(bool, 기본 true, 앱이 읽고 쓴다, DESIGN.md M6.6), `update_later`([나중에]를 누른 업데이트 단계 하나),
// `jira_views`(`[{ site_id, name, jql }]`, 최대 30, 앱이 읽고 쓴다, DESIGN.md M6.5-J2),
// `jira_detail_width`(Jira 상세 칸 폭 290~720, 끌어서 정함),
// `jira_team_boards`(`{ site_id: [board id] }`, 사이트마다 최대 5, 앱이 읽고 쓴다, M6.5-J3),
// `jira_stalled_statuses`(`{ site_id: [status id] }`, 앱이 읽고 쓴다, M6.5-J3),
// `notifications`(`needs_permission`/`needs_input`/`done` → bool, 사용자가 설정 창에서 바꾼 값만),
// `split_layouts`(프로젝트 id(미분류 "_") → 크게 보기 분할 배치 `{tree, panes, active_pane}`, 세션 key와 칸 구조만,
// 앱이 읽고 쓴다), `last_focus_project`(마지막 크게 보기 프로젝트 id(미분류 "_"), 보드로 나가면 지운다, M6.3 잠든 탭).
// `terminal_font_size`(세션 터미널 글꼴 크기 10~20 정수, 기본 13이면 넣지 않는다, 앱이 읽고 쓴다, #338).
// 토큰·포트 같은 값은 절대 넣지 않는다 (runtime.json과 별개). 저장할 때 모르는 필드는 그대로 둔다.

import 'dart:convert';
import 'dart:io';
import 'dart:ui' show Locale, PlatformDispatcher;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart' show ThemeMode;

import '../api/agent.dart';
import '../api/launch_types.dart';
import '../diag/diag_recorder.dart';
import '../i18n/strings.dart';
import '../state/default_agent.dart';
import '../state/jira_query.dart';
import '../state/jira_team.dart';
import '../state/jira_workspace.dart';
import '../state/split_layout.dart';
import '../state/view_prefs.dart';
import '../update/release_notes.dart' show WhatsNewStore;
import 'app_dir.dart';

enum ThemeChoice {
  light('light', ThemeMode.light),
  dark('dark', ThemeMode.dark),
  system('system', ThemeMode.system);

  const ThemeChoice(this.wire, this.mode);
  final String wire;
  final ThemeMode mode;

  static ThemeChoice parse(Object? v) {
    for (final c in values) {
      if (c.wire == v) return c;
    }
    return system;
  }
}

/// 색 묶음(스타일). 밝기(ThemeChoice)와 따로 고른다: 파노라마는 고유 밝기를 쓴다.
enum PaletteChoice {
  basic('basic'),
  forest('forest'),
  grandPrix('grandPrix'),
  sketchbook('sketchbook'),
  midnight('midnight'),
  aurora('aurora'),
  sunset('sunset');

  bool get isPanorama => this == midnight || this == aurora || this == sunset;

  const PaletteChoice(this.wire);
  final String wire;

  static PaletteChoice parse(Object? v) {
    if (v == 'mugunghwa' || v == 'pit' || v == 'pi' || v == 'coni') return sketchbook;
    for (final c in values) {
      if (c.wire == v) return c;
    }
    return basic;
  }
}

typedef StyleSelection = ({PaletteChoice current, PaletteChoice panorama});

const defaultStyles = (current: PaletteChoice.basic, panorama: PaletteChoice.midnight);

/// 화면 언어 설정. `system`은 Windows UI 언어를 따른다.
enum LanguageChoice {
  system('system'),
  ko('ko'),
  en('en');

  const LanguageChoice(this.wire);
  final String wire;

  static LanguageChoice parse(Object? v) {
    for (final c in values) {
      if (c.wire == v) return c;
    }
    return system;
  }
}

/// 설정을 실제 언어로 푼다. system은 로케일 언어가 한국어(`ko`)면 한국어, 그 밖에는 영어.
AppLanguage resolveLanguage(LanguageChoice choice, Locale system) => switch (choice) {
  LanguageChoice.ko => AppLanguage.ko,
  LanguageChoice.en => AppLanguage.en,
  LanguageChoice.system => system.languageCode == 'ko' ? AppLanguage.ko : AppLanguage.en,
};

/// `<앱 폴더>/app_settings.json` ([appDataDir]). 폴더를 모르면 null (저장하지 않는다).
File? settingsFile(Map<String, String> env, {bool? macos}) {
  final dir = appDataDir(env, macos: macos);
  if (dir == null) return null;
  return File('$dir${appDataSep(macos: macos)}app_settings.json');
}

class SettingsStore
    implements JiraViewsStore, JiraEasyStore, SplitLayoutsStore, WhatsNewStore, AgentStore, CodexReviewStore, ClaudePermissionStore, ViewPrefsStore {
  SettingsStore(this.file);
  final saveFailed = ValueNotifier(false);

  /// 이 프로세스 환경의 기본 위치.
  factory SettingsStore.forEnvironment() => SettingsStore(settingsFile(Platform.environment));

  final File? file;

  // 읽은 내용 캐시. load*가 시작 때만 10번 넘게 불려 매번 읽고 풀지 않는다. 저장하면 쓴 값으로 바꾼다.
  // 밖에서 고친 파일(`server_exe` 직접 넣기)은 수정 시각·크기가 달라지면 다시 읽는다.
  Map<String, Object?>? _cache;
  (DateTime, int)? _cacheStamp;
  bool _cached = false;

  /// 바꿔 넣은 직후 부른다(테스트: 그 사이 다른 쓰기 흉내).
  @visibleForTesting
  void Function()? debugAfterRename;

  /// 실제로 파일을 읽어 푼 횟수(테스트용).
  @visibleForTesting
  int debugReads = 0;

  static (DateTime, int)? _stampOf(File f) {
    final st = f.statSync();
    return st.type == FileSystemEntityType.notFound ? null : (st.modified, st.size);
  }

  /// 파일의 JSON 객체. 없거나 깨졌거나 객체가 아니면 null. 메모장이 붙이는 BOM은 건너뛴다.
  Map<String, Object?>? _read() => diag.measure(DiagWork.io, _readFile);

  /// 파일은 있는데 JSON 객체가 아니다(깨짐). 저장할 때 `.bad`로 남기고 기본값에서 시작한다.
  bool _broken = false;

  /// 파일을 읽지 못했다(잠김 등). 이때 저장하면 다른 필드를 잃으니 쓰지 않는다.
  bool _unreadable = false;

  Map<String, Object?>? _readFile() {
    final f = file;
    if (f == null) return null;
    try {
      final stamp = _stampOf(f);
      if (_cached && stamp == _cacheStamp) return _cache;
      _cached = true;
      _cacheStamp = stamp;
      _cache = null;
      _broken = false;
      _unreadable = false;
      if (stamp == null) return null;
      debugReads++;
      var text = f.readAsStringSync();
      if (text.startsWith('﻿')) text = text.substring(1);
      final json = jsonDecode(text);
      _broken = json is! Map;
      return _cache = json is Map ? Map.unmodifiable(json.cast<String, Object?>()) : null;
    } on FormatException {
      _broken = true;
      return null;
    } on Object {
      // 다음에 다시 읽어 본다.
      _cached = false;
      _unreadable = true;
      return null;
    }
  }

  /// 없거나 깨졌거나 모르는 값이면 시스템.
  ThemeChoice loadTheme() => ThemeChoice.parse(_read()?['theme']);

  /// `palette`. 없거나 깨졌거나 모르는 값이면 기본.
  StyleSelection _loadStyles() {
    final data = _read();
    final current = PaletteChoice.parse(data?['palette']);
    final panorama = current.isPanorama ? current : PaletteChoice.parse(data?['last_panorama_palette']);
    return (
      current: current,
      panorama: panorama.isPanorama ? panorama : defaultStyles.panorama,
    );
  }

  Future<void> _saveStyles(StyleSelection styles) => _updateAll((old) => {
    ...?old,
    'palette': styles.current.wire,
    'last_panorama_palette': styles.panorama.wire,
  }..remove('last_pet_palette'));

  PaletteChoice loadPalette() => PaletteChoice.parse(_read()?['palette']);

  /// `palette`만 바꾼다. 나머지 필드는 [saveTheme]와 같이 그대로 둔다.
  Future<void> savePalette(PaletteChoice choice) => _save('palette', choice.wire);

  bool get confirmExit => _read()?['confirm_exit'] != false;
  bool get confirmTabStop => _read()?['confirm_tab_stop'] != false;
  bool get restoreTabs => _read()?['restore_tabs'] != false;
  int? get terminalTransparency => switch (_read()?['terminal_transparency']) {
    final int v when v >= 0 && v <= 100 => v,
    _ => null,
  };

  Future<void> saveTerminalTransparency(int? percent) => _updateAll(
    (old) => {
      for (final e in (old ?? const <String, Object?>{}).entries)
        if (e.key != 'terminal_transparency') e.key: e.value,
      'terminal_transparency': ?percent,
    },
  );

  bool get showArt => _read()?['background_art'] != false;
  LineSpacing get spacing {
    final name = _read()?['line_spacing'];
    return LineSpacing.values.where((v) => v.name == name).firstOrNull ?? LineSpacing.normal;
  }

  PerformanceMode get performance {
    final name = _read()?['performance_mode'];
    return PerformanceMode.values.where((v) => v.name == name).firstOrNull ?? PerformanceMode.balanced;
  }

  /// `terminal_font_size`. 없거나 정수가 아니거나 범위 밖이면 기본.
  int loadTerminalFontSize() => switch (_read()?['terminal_font_size']) {
    final int v when v >= terminalFontMin && v <= terminalFontMax => v,
    _ => terminalFontDefault,
  };

  /// `terminal_font_size`만 바꾼다. 기본값이면 필드를 뺀다.
  Future<void> saveTerminalFontSize(int size) => _updateAll(
    (old) => {
      for (final e in (old ?? const <String, Object?>{}).entries)
        if (e.key != 'terminal_font_size') e.key: e.value,
      if (size != terminalFontDefault) 'terminal_font_size': size,
    },
  );

  /// `terminal_scrollback`. 고를 수 있는 값이 아니면 기본.
  int loadTerminalScrollback() => switch (_read()?['terminal_scrollback']) {
    final int v when terminalScrollbackChoices.contains(v) => v,
    _ => terminalScrollbackDefault,
  };

  /// `terminal_scrollback`만 바꾼다. 기본값이면 필드를 뺀다.
  Future<void> saveTerminalScrollback(int lines) => _updateAll(
    (old) => {
      for (final e in (old ?? const <String, Object?>{}).entries)
        if (e.key != 'terminal_scrollback') e.key: e.value,
      if (lines != terminalScrollbackDefault) 'terminal_scrollback': lines,
    },
  );

  // 빈 키는 앱 기본값이다. 프로젝트 id는 비어 있지 않다.
  @override
  Map<String, CodexReview> loadReviews() {
    final data = _read()?['codex_review'];
    if (data is! Map) return {};
    final projects = data['projects'];
    return {
      if (data.containsKey('default')) '': CodexReview.parse(data['default']),
      if (projects is Map<String, dynamic>)
        for (final e in projects.entries)
          if (e.key.isNotEmpty) e.key: CodexReview.parse(e.value),
    };
  }

  @override
  Future<void> saveReviews(Map<String, CodexReview> reviews) => _save('codex_review', {
    'default': ?reviews['']?.wire,
    'projects': {
      for (final e in reviews.entries)
        if (e.key.isNotEmpty) e.key: e.value.wire,
    },
  });

  @override
  Map<String, ClaudePermission> loadPermissions() {
    final data = _read()?['claude_permission'];
    if (data is! Map) return {};
    final projects = data['projects'];
    return {
      if (data.containsKey('default')) '': ClaudePermission.parse(data['default']),
      if (projects is Map<String, dynamic>)
        for (final e in projects.entries)
          if (e.key.isNotEmpty) e.key: ClaudePermission.parse(e.value),
    };
  }

  @override
  Future<void> savePermissions(Map<String, ClaudePermission> modes) => _save('claude_permission', {
    'default': ?modes['']?.wire,
    'projects': {
      for (final e in modes.entries)
        if (e.key.isNotEmpty) e.key: e.value.wire,
    },
  });

  @override
  bool loadBoardList() => _read()?['board_list'] == true;

  @override
  Future<void> saveBoardList(bool v) => _updateAll(
    (old) => {
      for (final e in (old ?? const <String, Object?>{}).entries)
        if (e.key != 'board_list') e.key: e.value,
      if (v) 'board_list': true,
    },
  );

  @override
  bool? loadRightPanel() => switch (_read()?['right_panel']) {
    final bool v => v,
    _ => null,
  };

  @override
  Future<void> saveRightPanel(bool? v) => _updateAll(
    (old) => {
      for (final e in (old ?? const <String, Object?>{}).entries)
        if (e.key != 'right_panel') e.key: e.value,
      'right_panel': ?v,
    },
  );

  @override
  LaunchLocation loadLastLocation() => switch (_read()?['last_location']) {
    'new_worktree' => LaunchLocation.newWorktree,
    _ => LaunchLocation.mainFolder,
  };

  @override
  Future<void> saveLastLocation(LaunchLocation location) => _updateAll(
    (old) => {
      for (final e in (old ?? const <String, Object?>{}).entries)
        if (e.key != 'last_location') e.key: e.value,
      if (location == LaunchLocation.newWorktree) 'last_location': location.wire,
    },
  );

  @override
  Agent loadLastAgent() => Agent.parse(_read()?['last_agent']);

  @override
  Future<void> saveLastAgent(Agent agent) => _updateAll(
    (old) => {
      for (final e in (old ?? const <String, Object?>{}).entries)
        if (e.key != 'last_agent') e.key: e.value,
      if (agent != Agent.claude) 'last_agent': agent.wire,
    },
  );

  /// `server_exe` 문자열(앞뒤 공백 제거). 없거나 문자열이 아니거나 비었으면 null. 경로 검증은 locate가 한다.
  String? loadServerExe() {
    final v = _read()?['server_exe'];
    return v is String && v.trim().isNotEmpty ? v.trim() : null;
  }

  /// `theme`만 바꾸고 나머지 필드(`server_exe`, 모르는 필드)는 그대로 둔다.
  /// 임시 파일에 쓴 뒤 바꿔 넣는다. 실패해도 앱은 계속 동작한다(다음 실행에 기본값).
  Future<void> saveTheme(ThemeChoice choice) => _save('theme', choice.wire);

  /// `language`. 없거나 깨졌거나 모르는 값이면 system.
  LanguageChoice loadLanguage() => LanguageChoice.parse(_read()?['language']);

  /// `language`만 바꾼다. 나머지 필드는 [saveTheme]와 같이 그대로 둔다.
  Future<void> saveLanguage(LanguageChoice choice) => _save('language', choice.wire);

  /// 사이드바 트리에서 펼친 프로젝트 id (`sidebar_expanded`).
  /// 없거나 깨졌거나 배열이 아니면 빈 집합. 비어 있지 않은 문자열만 읽는다.
  Set<String> loadExpandedProjects() {
    final v = _read()?['sidebar_expanded'];
    if (v is! List) return {};
    return {
      for (final e in v)
        if (e is String && e.isNotEmpty) e,
    };
  }

  /// `sidebar_expanded`만 바꾼다(정렬해서 저장). 나머지 필드는 [saveTheme]와 같이 그대로 둔다.
  Future<void> saveExpandedProjects(Iterable<String> ids) => _save('sidebar_expanded', [...ids]..sort());

  /// 사이드바 프로젝트 순서 (`project_order`). 배열이 아니면 빈 순서.
  /// 비어 있지 않은 문자열만, 중복은 첫 것만 읽는다.
  List<String> loadProjectOrder() {
    final v = _read()?['project_order'];
    if (v is! List) return const [];
    return [
      ...{
        for (final e in v)
          if (e is String && e.isNotEmpty) e,
      },
    ];
  }

  /// `project_order`만 바꾼다(화면 순서 그대로, 정렬하지 않는다). 나머지 필드는 [saveTheme]와 같이 그대로 둔다.
  Future<void> saveProjectOrder(List<String> ids) => _save('project_order', [...ids]);

  /// 사이드바를 접어 두었는지 (`sidebar_collapsed`). `true`일 때만 접힘.
  bool loadSidebarCollapsed() => _read()?['sidebar_collapsed'] == true;

  /// `sidebar_collapsed`만 바꾼다. 나머지 필드는 [saveTheme]와 같이 그대로 둔다.
  Future<void> saveSidebarCollapsed(bool collapsed) => _save('sidebar_collapsed', collapsed);

  /// 업데이트 자동 확인 (`update_check`, DESIGN.md M6.6). `false`일 때만 끈다(없거나 깨졌으면 켬).
  bool loadUpdateCheck() => _read()?['update_check'] != false;

  /// `update_check`만 바꾼다. 나머지 필드는 [saveTheme]와 같이 그대로 둔다.
  Future<void> saveUpdateCheck(bool on) => _save('update_check', on);

  /// 업데이트 말풍선에서 [나중에]를 누른 단계(`available:v1.5.0`, `ready:v1.5.0`). 그 단계는 다시 띄우지 않는다.
  String? loadUpdateLater() => switch (_read()?['update_later']) {
    final String v => v,
    _ => null,
  };

  Future<void> saveUpdateLater(String stage) => _save('update_later', stage);

  /// 마지막으로 본 새 기능 버전 (`whats_new_seen`, DESIGN.md M6.6 "새 기능"). 문자열이 아니면 null.
  @override
  String? loadWhatsNewSeen() => switch (_read()?['whats_new_seen']) {
    final String v when v.isNotEmpty => v,
    _ => null,
  };

  /// `whats_new_seen`만 바꾼다. 나머지 필드는 [saveTheme]와 같이 그대로 둔다.
  @override
  Future<void> saveWhatsNewSeen(String version) => _save('whats_new_seen', version);

  /// 알림 종류 이름. config.toml `[notifications]`의 키와 같다.
  static const notifyKeys = ['needs_permission', 'needs_input', 'done'];

  /// 설정 창에서 바꾼 알림 켬/끔 (`notifications`). 적힌 키만 돌려준다.
  /// 없거나 깨졌거나 객체가 아니면 빈 값. 모르는 키와 bool이 아닌 값은 버린다.
  Map<String, bool> loadNotifyOverrides() => _notifyOverrides(_read());

  static Map<String, bool> _notifyOverrides(Map<String, Object?>? json) {
    final v = json?['notifications'];
    if (v is! Map) return {};
    return {
      for (final k in notifyKeys)
        if (v[k] case final bool b) k: b,
    };
  }

  /// 앱에서 지정한 항목만 지워 config.toml 설정으로 돌아간다.
  Future<void> resetNotifyOverrides() => replaceNotifyOverrides(const {});

  Future<void> replaceNotifyOverrides(Map<String, bool> values) => _writeNotifyOverrides(Map.of(values), replace: true);

  Future<void> _writeNotifyOverrides(Map<String, bool> changes, {required bool replace}) => _updateAll((old) {
    final next = {...?old};
    final values = next['notifications'];
    final kept = values is Map ? Map.of(values) : <String, Object?>{};
    if (replace) kept.removeWhere((key, _) => notifyKeys.contains(key));
    for (final key in notifyKeys) {
      if (changes[key] case final value?) kept[key] = value;
    }
    if (kept.isEmpty) {
      next.remove('notifications');
    } else {
      next['notifications'] = kept;
    }
    return next;
  });

  /// 알림 하나만 바꾼다.
  Future<void> saveNotifyOverride(String key, bool on) => _writeNotifyOverrides({key: on}, replace: false);

  /// pitwall에 저장한 Jira 보기 (`jira_views`, DESIGN.md M6.5-J2). 깨진 항목은 버리고 30개까지.
  @override
  List<JiraSavedView> loadJiraViews() => JiraSavedView.parseList(_read()?['jira_views']);

  /// Jira 상세 칸 폭 (`jira_detail_width`, 290~720). 숫자가 아니거나 범위 밖이면 null.
  @override
  double? loadJiraDetailWidth() {
    final v = _read()?['jira_detail_width'];
    if (v is! num) return null;
    final w = v.toDouble();
    return w >= JiraWorkspaceController.detailMin && w <= JiraWorkspaceController.detailMax ? w : null;
  }

  /// `jira_detail_width`만 바꾼다(정수로). 나머지 필드는 [saveTheme]와 같이 그대로 둔다.
  @override
  Future<void> saveJiraDetailWidth(double width) => _save('jira_detail_width', width.round());

  /// `jira_views`만 바꾼다. 나머지 필드는 [saveTheme]와 같이 그대로 둔다.
  /// 지운 사이트의 보기는 쓰지 않는다: Jira 화면이 지우기 전 목록을 들고 있다가 저장해도 되살아나지 않는다.
  @override
  Future<void> saveJiraViews(List<JiraSavedView> views) => _save('jira_views', [
    for (final v in views.where((v) => !_forgottenJiraSites.contains(v.siteId)).take(JiraSavedView.max)) v.toJson(),
  ]);

  /// 이번 실행에서 지운 Jira 사이트 id (계정 id는 다시 쓰이지 않는다).
  final _forgottenJiraSites = <String>{};

  /// 팀 현황에 고른 보드 (`jira_team_boards`, M6.5-J3). 사이트마다 정수 id만, 중복 없이 5개까지.
  @override
  Map<String, List<int>> loadJiraTeamBoards() => _perSite<int>('jira_team_boards', maxTeamBoards);

  /// `jira_team_boards`만 바꾼다. 나머지 필드는 [saveTheme]와 같이 그대로 둔다.
  @override
  Future<void> saveJiraTeamBoards(Map<String, List<int>> boards) => _save('jira_team_boards', {
    for (final MapEntry(:key, :value) in boards.entries)
      if (!_forgottenJiraSites.contains(key)) key: value.take(maxTeamBoards).toList(),
  });

  /// "멈춤으로 볼 상태" (`jira_stalled_statuses`, M6.5-J3). 사이트마다 문자열 id만.
  @override
  Map<String, List<String>> loadJiraStalledStatuses() => _perSite<String>('jira_stalled_statuses', null);

  /// `jira_stalled_statuses`만 바꾼다. 나머지 필드는 [saveTheme]와 같이 그대로 둔다.
  @override
  Future<void> saveJiraStalledStatuses(Map<String, List<String>> statuses) => _save('jira_stalled_statuses', {
    for (final MapEntry(:key, :value) in statuses.entries)
      if (!_forgottenJiraSites.contains(key)) key: value,
  });

  /// `{ site_id: [T] }`. 객체가 아니면 빈 값, 배열이 아닌 사이트와 [T]가 아닌 값은 버린다. 빈 사이트는 뺀다.
  Map<String, List<T>> _perSite<T>(String key, int? max) {
    final v = _read()?[key];
    if (v is! Map) return {};
    final out = <String, List<T>>{};
    for (final MapEntry(key: site, value: list) in v.entries) {
      if (site is! String || list is! List) continue;
      final ids = <T>{
        for (final e in list)
          if (e is T) e,
      }.take(max ?? list.length).toList();
      if (ids.isNotEmpty) out[site] = ids;
    }
    return out;
  }

  /// 크게 보기 분할 배치 (`split_layouts`). 없거나 깨졌거나 객체가 아니면 빈 값.
  /// 각 값의 모양은 [SplitLayout.fromJson]이 본다.
  @override
  Map<String, Object?> loadSplitLayouts() {
    if (!restoreTabs) return {};
    final v = _read()?['split_layouts'];
    return v is Map ? {for (final e in v.entries) '${e.key}': e.value} : {};
  }

  /// `split_layouts`만 바꾼다. 나머지 필드는 [saveTheme]와 같이 그대로 둔다.
  @override
  Future<void> saveSplitLayouts(Map<String, Object?> byProject) => _save('split_layouts', byProject);

  /// 마지막 크게 보기 프로젝트 (`last_focus_project`). 탭 배치 복원이 꺼져 있으면 null.
  @override
  String? loadLastFocusProject() {
    if (!restoreTabs) return null;
    final v = _read()?['last_focus_project'];
    return v is String && v.isNotEmpty ? v : null;
  }

  /// 보드로 나가면 null로 지운다.
  @override
  Future<void> saveLastFocusProject(String? key) => _updateAll((old) {
    final json = {...?old};
    if (key == null) {
      json.remove('last_focus_project');
    } else {
      json['last_focus_project'] = key;
    }
    return json;
  });

  /// `pet` 객체 그대로. 모양은 `PetSettings.fromJson`이 본다.
  Object? loadPet() => _read()?['pet'];

  /// `pet`만 바꾼다. 같은 저장 차례를 타서 다른 저장과 엇갈리지 않는다.
  Future<void> savePet(Map<String, Object?> pet) => _save('pet', pet);

  /// 저장은 한 번에 하나씩 차례로 한다 (같은 임시 파일을 두 저장이 동시에 쓰지 않게, 앞 저장의 값을 지우지 않게).
  Future<void> _queue = Future.value();

  Map<String, Object?> teamTemplates() {
    final raw = _read()?['team_templates'];
    return raw is Map<String, Object?> ? raw : {};
  }

  Future<void> writeTemplate(String name, Map<String, Object?>? value) => _update('team_templates', (old) {
    final raw = old?['team_templates'];
    final items = <String, Object?>{if (raw is Map<String, Object?>) ...raw};
    if (value == null) {
      items.remove(name);
    } else {
      items[name] = value;
    }
    return items;
  });

  Future<void> _save(String key, Object value) => _update(key, (_) => value);

  /// [key] 값을 지금 파일 내용으로 계산해 바꾼다. 계산도 차례 안에서 해서 앞 저장의 값을 잃지 않는다.
  Future<void> _update(String key, Object Function(Map<String, Object?>? json) value) =>
      _updateAll((old) => {...?old, key: value(old)});

  /// Jira 계정(사이트)을 지웠다: 그 사이트의 `jira_team_boards`·`jira_stalled_statuses`·`jira_views`를 한 번에 뺀다.
  @override
  Future<void> forgetJiraSite(String siteId) {
    _forgottenJiraSites.add(siteId);
    return _forgetJiraSite(siteId);
  }

  Future<void> _forgetJiraSite(String siteId) => _updateAll((old) {
    final json = {...?old};
    for (final key in ['jira_team_boards', 'jira_stalled_statuses']) {
      if (json[key] case final Map m when m.containsKey(siteId)) json[key] = {...m}..remove(siteId);
    }
    if (json['jira_views'] case final List views) {
      json['jira_views'] = [
        for (final v in views)
          if (!(v is Map && v['site_id'] == siteId)) v,
      ];
    }
    return json;
  });

  /// 파일 전체를 지금 내용으로 계산해 바꾼다. 임시 파일에 쓴 뒤 바꿔 넣고, 캐시도 쓴 값으로 바꾼다.
  Future<void> _updateAll(Map<String, Object?> Function(Map<String, Object?>? old) change) {
    final f = file;
    if (f == null) return Future.value();
    final next = _queue.then((_) async {
      final old = _read();
      if (_unreadable) {
        saveFailed.value = true;
        return;
      }
      final json = change(old);
      try {
        // 깨진 파일은 덮어쓰기 전에 `.bad` 하나로 남긴다(사용자가 손으로 되살릴 수 있게). 못 남기면 쓰지 않는다.
        if (_broken) await f.copy('${f.path}.bad');
        await f.parent.create(recursive: true);
        final tmp = File('${f.path}.tmp');
        await tmp.writeAsString(const JsonEncoder.withIndent('  ').convert(json), flush: true);
        // 쓴 내용의 수정 시각·크기는 바꿔 넣기 전에 임시 파일에서 잰다(이름 바꾸기는 그대로 둔다).
        // 바꿔 넣은 뒤 재면 그 사이 다른 쓰기(펫 설정)의 시각을 내 내용으로 잘못 기억한다.
        final stamp = _stampOf(tmp);
        await tmp.rename(f.path);
        debugAfterRename?.call();
        _cache = Map.unmodifiable(json);
        _cacheStamp = stamp;
        _cached = true;
        _broken = false;
        saveFailed.value = false;
      } on FileSystemException {
        saveFailed.value = true;
      }
    });
    // 예상 못 한 오류가 나도 다음 저장은 이어서 한다.
    _queue = next.catchError((Object _) {});
    return next;
  }
}

/// 세션 터미널 글꼴 크기 범위와 기본 (#338).
const terminalFontMin = 10;
const terminalFontMax = 20;
const terminalFontDefault = 13;

/// 칸마다 보관하는 스크롤백 줄 수. 한 줄이 칸마다 16바이트라 123칸 1만 줄이면 터미널 하나에 약 20 MB다.
const terminalScrollbackChoices = [5000, 10000, 25000, 50000];
const terminalScrollbackDefault = 5000;

enum LineSpacing {
  tight(1.05),
  normal(1.2),
  wide(1.5);

  const LineSpacing(this.height);
  final double height;
}

enum PerformanceMode {
  eco(1, 15),
  balanced(4, 30),
  smooth(8, 60);

  const PerformanceMode(this.keep, this.seconds);
  final int seconds;
  final int keep;

  /// 출력 묶음만 늦춘다. 키 입력과 펫 애니메이션은 이 간격을 쓰지 않는다.
  Duration outputDelay({required bool heavy}) {
    final hz = switch (this) {
      eco => heavy ? 6 : 8,
      balanced => heavy ? 8 : 12,
      smooth => 12,
    };
    return Duration(microseconds: 1000000 ~/ hz);
  }
}

/// 테마 선택 상태. 바꾸면 화면에 알리고 설정 파일에 저장한다.
class ThemeController extends ChangeNotifier {
  ThemeController(this._store)
    : _choice = _store.loadTheme(),
      _styles = _store._loadStyles(),
      _terminalFontSize = _store.loadTerminalFontSize(),
      _terminalScrollback = _store.loadTerminalScrollback(),
      _spacing = _store.spacing,
      _terminalTransparency = _store.terminalTransparency,
      _performance = _store.performance,
      _showArt = _store.showArt,
      _restoreTabs = _store.restoreTabs,
      _confirmExit = _store.confirmExit,
      _confirmTabStop = _store.confirmTabStop;

  bool _confirmExit;
  bool get confirmExit => _confirmExit;

  /// 탭 ×·가운데 버튼으로 살아 있는 세션을 닫을 때 묻는다(orca, 확인창의 [다시 묻지 않기]로 끈다).
  bool _confirmTabStop;
  bool get confirmTabStop => _confirmTabStop;

  Future<void> setConfirmTabStop(bool v) async {
    if (_confirmTabStop == v) return;
    _confirmTabStop = v;
    notifyListeners();
    await _store._save('confirm_tab_stop', v);
  }
  bool _restoreTabs;
  bool get restoreTabs => _restoreTabs;

  Future<void> setConfirmExit(bool v) async {
    if (_confirmExit == v) return;
    _confirmExit = v;
    notifyListeners();
    await _store._save('confirm_exit', v);
  }

  Future<void> setRestoreTabs(bool v) async {
    if (_restoreTabs == v) return;
    _restoreTabs = v;
    notifyListeners();
    await _store._save('restore_tabs', v);
  }

  int? _terminalTransparency;
  int? get terminalTransparency => _terminalTransparency;

  double terminalOpacity(double themeOpacity) {
    if (!showArt || themeOpacity == 1) return 1;
    final percent = _terminalTransparency;
    return percent == null ? themeOpacity : (100 - percent) / 100;
  }

  // 드래그 중에는 화면만 갱신하고 손을 놓을 때 한 번 저장한다.
  void previewTransparency(int? percent) {
    final next = percent?.clamp(0, 100);
    if (next == _terminalTransparency) return;
    _terminalTransparency = next;
    notifyListeners();
  }

  Future<void> setTerminalTransparency(int? percent) {
    previewTransparency(percent);
    return _store.saveTerminalTransparency(_terminalTransparency);
  }

  LineSpacing _spacing;
  LineSpacing get spacing => _spacing;
  PerformanceMode _performance;
  PerformanceMode get performance => _performance;
  bool _showArt;
  bool get showArt => _showArt;

  Future<void> setSpacing(LineSpacing v) async {
    if (v == _spacing) return;
    _spacing = v;
    notifyListeners();
    await _store._save('line_spacing', v.name);
  }

  Future<void> setPerformance(PerformanceMode v) async {
    if (v == _performance) return;
    _performance = v;
    notifyListeners();
    await _store._save('performance_mode', v.name);
  }

  Future<void> setArt(bool v) async {
    if (v == _showArt) return;
    _showArt = v;
    notifyListeners();
    await _store._save('background_art', v);
  }

  final SettingsStore _store;
  ThemeChoice _choice;
  ThemeChoice get choice => _choice;
  StyleSelection _styles;
  StyleSelection get styles => _styles;
  PaletteChoice get palette => _styles.current;
  PaletteChoice get panoramaStyle => _styles.panorama;

  Future<void> setPalette(PaletteChoice c) => setStyles((
    current: c,
    panorama: c.isPanorama ? c : panoramaStyle,
  ));

  Future<void> setStyles(StyleSelection next) async {
    if (next == _styles) return;
    _styles = next;
    notifyListeners();
    await _store._saveStyles(next);
  }

  Future<void> setChoice(ThemeChoice c) async {
    if (c == _choice) return;
    _choice = c;
    notifyListeners();
    await _store.saveTheme(c);
  }

  int _terminalFontSize;
  int get terminalFontSize => _terminalFontSize;

  /// 범위 밖 값은 끝 값으로 맞춘다.
  Future<void> setTerminalFontSize(int size) async {
    final v = size.clamp(terminalFontMin, terminalFontMax);
    if (v == _terminalFontSize) return;
    _terminalFontSize = v;
    notifyListeners();
    await _store.saveTerminalFontSize(v);
  }

  int _terminalScrollback;
  int get terminalScrollback => _terminalScrollback;

  /// 새로 여는 터미널부터 쓴다. 고를 수 없는 값은 무시한다.
  Future<void> setTerminalScrollback(int lines) async {
    if (lines == _terminalScrollback || !terminalScrollbackChoices.contains(lines)) return;
    _terminalScrollback = lines;
    notifyListeners();
    await _store.saveTerminalScrollback(lines);
  }
}

/// 언어 선택 상태. 현재 사전(`L`)을 바꾸는 곳은 이것 하나다.
/// 만들 때 저장된 값으로 현재 사전을 맞추고, 바꾸면 사전을 바꾼 뒤 화면에 알리고 저장한다.
class LanguageController extends ChangeNotifier {
  LanguageController(this._store, {Locale Function()? systemLocale})
    : _systemLocale = systemLocale ?? (() => PlatformDispatcher.instance.locale),
      _choice = _store.loadLanguage() {
    _apply();
  }

  final SettingsStore _store;
  final Locale Function() _systemLocale;
  LanguageChoice _choice;
  LanguageChoice get choice => _choice;
  AppLanguage get language => resolveLanguage(_choice, _systemLocale());

  /// 현재 사전을 지금 설정에 맞춘다. 바뀌었으면 true.
  bool _apply() {
    final next = language;
    if (next == currentLanguage) return false;
    setLanguage(next);
    return true;
  }

  Future<void> setChoice(LanguageChoice c) async {
    if (c == _choice) return;
    _choice = c;
    _apply();
    notifyListeners();
    await _store.saveLanguage(c);
  }

  /// Windows 표시 언어가 바뀌었을 때 (`didChangeLocales`). system일 때만 결과가 달라진다.
  void systemLocaleChanged() {
    if (_apply()) notifyListeners();
  }
}
