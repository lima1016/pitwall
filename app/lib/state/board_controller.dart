// 서버 연결과 화면 상태 (DESIGN.md 9장 M5.1, 13장: 상태 관리는 ChangeNotifier 하나).
//
// 연결 순서: runtime.json 읽기 → /ws 연결 → REST로 프로젝트·세션 목록을 받아 통째로 바꾸기
// → 그 사이 /ws로 온 이벤트를 위에 적용 → 이후 이벤트는 바로 적용.
// 한 번 붙은 뒤 끊기면 백오프로 계속 다시 붙는다(매번 runtime.json을 다시 읽는다).
// 처음부터 서버가 없으면 "서버가 실행 중이 아닙니다" 상태로 멈추고 [다시 시도]를 기다린다.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show AppLifecycleState;
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart' show SchedulerBinding;

import '../api/client.dart';
import '../api/diff_types.dart';
import '../api/file_types.dart';
import '../api/hooks_types.dart';
import '../api/jira_types.dart' show JiraWorkspaceApi;
import '../api/launch_types.dart';
import '../api/project_types.dart' show CleanableReport, GitSummary, WorktreeRemoved;
import '../api/pty.dart';
import '../api/pr_types.dart' show PrChip;
import '../api/restore_types.dart';
import '../api/ship_types.dart';
import '../api/runtime.dart';
import '../api/team_types.dart' show Team, TeamMessage, QueueEntry;
import '../api/types.dart';
import '../api/ws_decode.dart';
import '../diag/diag_recorder.dart';
import '../i18n/strings.dart';
import '../ui/beat.dart';
import 'board_state.dart';
import 'default_agent.dart';
import 'jira_notices.dart';
import 'jira_workspace.dart' show JiraViewsStore;
import 'file_tree.dart' show MentionState, mentionState, mentionText;
import 'focus_nav.dart';
import 'maintenance_loader.dart';
import 'memory_revisions.dart';
import 'project_nav.dart';
import 'review.dart';
import 'review.dart' as review_lib show sendReview, sendReviewText;
import 'split_layout.dart';
import 'status_groups.dart';
import 'team_state.dart';
import 'view_prefs.dart';

enum ConnectionStatus { connecting, open, reconnecting, serverDown }

enum DownReason { noRuntime, badRuntime, unreachable, unauthorized }

/// 세션이 끝날 때 띄우는 worktree 정리 안내 (DESIGN.md M6.1). [label]은 브랜치(없으면 폴더 이름).
class CleanupOffer {
  const CleanupOffer({required this.projectId, required this.path, required this.label});
  final String projectId;
  final String path;
  final String label;
}

/// 서버에 붙어 있지 않을 때 쓰기 동작이 던진다. 화면에는 [L.notConnected]로 보인다.
class NotConnectedException implements Exception {
  const NotConnectedException();
  @override
  String toString() => L.notConnected;
}

/// 가운데 영역: 세션 보드(크게 보기 포함) 또는 정리 대시보드(M6.9).
enum AppView { board, dashboard, jira }

/// 크게 보기 오른쪽 패널 탭.
enum RightPanelTab { files, worktrees, history }

typedef RuntimeLoader = RuntimeResult Function();

/// 웹 `defaultBackoff`와 같다: 0.5초부터 두 배씩, 최대 10초.
Duration defaultBackoff(int attempt) =>
    Duration(milliseconds: math.min(10000, 500 * math.pow(2, math.min(attempt, 10)).toInt()));

/// owned 세션은 첫 hook에서 `session.removed`와 `session.upserted`가 따로 온다 (DESIGN.md 4.5).
/// 이만큼 기다려도 같은 tag가 다시 오지 않으면 지워진 것으로 본다.
const ownedSwapGrace = Duration(milliseconds: 1500);

/// 붙었던 서버에 다시 연결이 이만큼 연달아 실패하면(접속 거부, `runtime.json` 없음·깨짐) 서버가 없다고 보고
/// serverDown([다시 시도])으로 바꾼다. 서버를 다시 띄우는 일은 앱의 서버 실행 쪽(`ensureServer`·`server_launch.dart`)이 맡고, 여기서는 다시 연결만 뒤에서 계속한다 (DESIGN.md 9장 M5.1+).
const serverGoneAfter = 3;

class BoardController extends ChangeNotifier {
  BoardController({RuntimeLoader? loadRuntime, Duration Function(int attempt)? backoff, this.ensureServer})
    : _loadRuntime = loadRuntime ?? readRuntime,
      _backoff = backoff ?? defaultBackoff {
    teams.sidebarChanges.addListener(_onTeams);
  }

  /// 연결 전에 서버를 준비한다(없으면 띄운다, DESIGN.md 9장 M5.1+). 준비되면 true.
  /// [start]와 [retry]마다 부른다. 없으면 바로 연결한다.
  final Future<bool> Function()? ensureServer;

  final RuntimeLoader _loadRuntime;
  final Duration Function(int) _backoff;

  final board = BoardState();

  /// diff 줄 댓글(M6.2). 메모리에만.
  final review = ReviewState();

  /// owned 세션 터미널 입출력. 보드와 같은 `/ws` 연결을 쓴다.
  late final pty = PtyHub(
    outputInterval: PtyHub.paced,
    onInputLost: _notify,
    onFrame: Beat.onSlowFrame,
    onPressure: (high) {
      _outputFull = high;
      _syncReading();
    },
  );
  bool _outputFull = false;

  void _syncReading() {
    final sub = _sub;
    if (sub == null) return;
    final pause = _outputFull || (_decoder?.congested ?? false);
    if (pause && !sub.isPaused) {
      sub.pause();
    } else if (!pause && sub.isPaused) {
      sub.resume();
    }
  }

  /// 프로젝트별 `memory.changed` 번호. 메모리/Git 패널(M5.5)이 듣는다.
  final memory = MemoryRevisions();

  /// 팀 (DESIGN.md 4.9): 팀 목록·메시지·안 읽은 수. 팀 이벤트는 `/ws`에서 바로 적용한다(보드 알림과 따로 울린다).
  late final teams = TeamState(
    board: board,
    fetchMessages: (id) => (_api ?? (throw const NotConnectedException())).teamMessages(id),
  );

  /// Jira 알림 (DESIGN.md M6.5-J1). Jira 계정이 없으면 [JiraNotices.hasJira]가 false다.
  late final jira = JiraNotices()..addListener(_onJira);

  bool _hadJira = false;

  /// Jira 작업 공간의 저장한 보기 (`app_settings.json` `jira_views`). 없으면(테스트) 저장하지 않는다.
  JiraViewsStore? jiraViews;

  /// Jira 작업 공간 호출을 테스트에서 바꿔 끼운다.
  @visibleForTesting
  JiraWorkspaceApi? jiraWorkspaceApiOverride;

  /// Jira 작업 공간 호출 (M6.5-J2). 연결되어 있지 않으면 null.
  JiraWorkspaceApi? get jiraWorkspaceApi => jiraWorkspaceApiOverride ?? api;

  /// Jira 계정이 생기거나 없어질 때만 셸(상단 바 버튼·오른쪽 탭)을 다시 그린다. 알림 수는 각 위젯이 직접 듣는다.
  void _onJira() {
    if (jira.hasJira == _hadJira) return;
    _hadJira = jira.hasJira;
    _notify();
  }

  /// 마지막으로 연결된 서버. 진단 중 서버가 바뀌면 표본 기준을 새로 잡는다.
  int? _connectedPid;
  int? get connectedPid => _connectedPid;

  /// 메모리/Git 패널이 REST를 부를 때 쓴다. 연결되어 있지 않으면 null.
  PitwallApi? get api => _status == ConnectionStatus.open ? _api : null;

  ConnectionStatus _status = ConnectionStatus.connecting;
  ConnectionStatus get status => _status;

  /// `/ws`가 열린 횟수. 다시 연결되면 바뀐다: 끊긴 동안 놓친 것을 다시 읽어야 하는 화면(대시보드)이 본다.
  int _connectionEpoch = 0;
  int get connectionEpoch => _connectionEpoch;

  DownReason? _downReason;

  /// 마지막 연결 실패 이유 (serverDown이거나 다시 연결 중일 때).
  DownReason? get downReason => _downReason;

  /// 마지막 실패의 예외 종류 이름. 메시지는 담지 않는다 (토큰이 섞일 여지를 없앤다).
  String? lastError;

  BoardFilter _filter = const AllFilter();
  BoardFilter get filter => _filter;

  String? _focusKey;
  Session? _lastFocused;

  // 연결 상태
  int _generation = 0;
  int _attempt = 0;
  bool _everOpen = false;

  /// 붙은 뒤 연달아 실패한 다시 연결 수 (토큰 거절은 세지 않는다). [serverGoneAfter]가 되면 serverDown.
  int _failedReconnects = 0;
  bool _disposed = false;
  Timer? _timer;
  PitwallApi? _api;
  WebSocket? _socket;
  StreamSubscription<Object?>? _sub;
  OrderedWsDecoder? _decoder;
  bool _refreshingProjects = false;
  final Set<String> _askedProjectIds = {};

  // ---- 화면 상태 ----

  // 세션 실행을 기다리는 동안 사용자가 다른 화면으로 이동하면 그 선택을 유지한다.
  int _navigationEpoch = 0;

  void setFilter(BoardFilter f) {
    _navigationEpoch++;
    _filter = f;
    _clearFocus();
    _view = AppView.board;
    _notify();
  }

  /// 살아 있는 세션이 없는 프로젝트를 눌렀을 때 터미널 자리에 보이는 빈 화면의 프로젝트 id
  ///. 크게 보기 중이면 null.
  String? _projectHome;
  String? get projectHome => _focusKey == null ? _projectHome : null;

  /// 사이드바 프로젝트 줄·보드 묶음 머리글: 카드로 거르지 않고 그 프로젝트의 터미널을 연다.
  /// 고르는 규칙은 [pickProjectSession](승인 대기 > 입력 대기 > 최근 활동). 분할 중이면 [openSession] 규칙.
  /// 살아 있는 세션이 없으면 크게 보기를 닫고 프로젝트 빈 화면(거르기는 그 프로젝트).
  void openProject(String projectId) {
    // 보던 탭이 살아 있으면 그 탭(orca). 대기 세션으로 가는 길은 인박스·[다음 대기] 칩.
    final last = _layouts[projectId]?.activeKey;
    final kept = last == null ? null : board.byKey(last);
    final target = kept != null && !kept.status.isFinished ? kept : pickProjectSession(board.sessions, projectId);
    if (target != null) {
      _projectHome = null;
      _filter = const AllFilter();
      return openSession(target);
    }
    _navigationEpoch++;
    _filter = ProjectFilter(projectId);
    _clearFocus();
    _projectHome = projectId;
    _view = AppView.board;
    _notify();
  }

  /// 크게 보기의 칸 배치 (orca 방식). 프로젝트마다 하나(미분류는 null 키).
  /// 보드로 나가도, 다른 프로젝트로 옮겨도 남고, [splitStore]에 저장해 앱을 다시 켜도 복원한다.
  /// 화면에 붙은 배치(지금 프로젝트)만 터미널·구독이 있다.
  final _layouts = <String?, SplitLayout>{};

  /// 크게 보기 중인 배치의 프로젝트.
  String? _layoutProject;

  /// 크게 보기 중인 프로젝트의 배치. 크게 보기가 아니면 null.
  SplitLayout? get split => _focusKey == null ? null : _layouts[_layoutProject];

  /// 이 터미널(tag)이 어느 프로젝트든 탭 줄에 열려 있는지. 숨은 탭 터미널을 남길지 고른다([TerminalKeep]).
  bool tagHasTab(String tag) {
    for (final layout in _layouts.values) {
      for (final key in layout.allKeys) {
        final origin = board.byKey(key)?.origin;
        if (origin is OwnedOrigin && origin.tag == tag) return true;
      }
    }
    return false;
  }

  /// 분할 배치 저장소 (`app_settings.json` `split_layouts`). 없으면(테스트) 저장하지 않는다.
  SplitLayoutsStore? splitStore;

  /// 배치가 바뀐 뒤 이만큼 모아서 한 번 저장한다.
  @visibleForTesting
  Duration splitSaveDelay = const Duration(milliseconds: 300);
  Timer? _saveTimer;

  /// 지운 프로젝트의 배치. 다음 저장 때 파일에서도 뺀다.
  final _forgottenLayouts = <String>{};

  /// 저장된 배치 전체. 처음 한 번만 파일에서 읽고, 그 뒤로는 저장할 때 이 값을 고쳐 쓴다(UI 스레드에서 매번 읽지 않는다).
  Map<String, Object?>? _savedLayouts;
  Map<String, Object?> get _saved => _savedLayouts ??= splitStore?.loadSplitLayouts() ?? {};

  static String _storeKey(String? projectId) => projectId ?? SplitLayoutsStore.unsortedKey;

  /// 그 프로젝트 배치. 없으면 저장된 것을 복원하고(없는 세션은 빼고), 그것도 없으면 한 칸.
  /// 그 프로젝트 세션 중 칸에 없고 닫지 않은 것은 활성 칸 끝에 붙인다.
  SplitLayout _layoutFor(String? projectId) {
    final have = _layouts[projectId];
    if (have != null) return have;
    final saved = _forgottenLayouts.contains(_storeKey(projectId))
        ? null
        : _saved[_storeKey(projectId)];
    final layout = SplitLayout.fromJson(saved, projectId: projectId) ?? SplitLayout(projectId: projectId);
    layout.prune((k) => _keepsTab(k) && !_closedTabs.contains(k));
    for (final s in board.sessions) {
      if (s.projectId == projectId && !_closedTabs.contains(s.key) && !_movedFrom.contains(s.key)) layout.add(s.key);
    }
    for (final k in layout.allKeys) {
      if (board.byKey(k) case final s?) _tabSeen[k] = s;
    }
    _layouts[projectId] = layout..addListener(_scheduleSave);
    return layout;
  }

  void _scheduleSave() {
    if (splitStore == null || _disposed) return;
    _saveTimer?.cancel();
    _saveTimer = Timer(splitSaveDelay, _saveLayouts);
  }

  void _saveLayouts() {
    final store = splitStore;
    if (store == null) return;
    final all = {..._saved}..removeWhere((k, _) => _forgottenLayouts.contains(k));
    for (final MapEntry(:key, :value) in _layouts.entries) {
      if (value.activeKey == null) {
        all.remove(_storeKey(key));
      } else {
        all[_storeKey(key)] = value.toJson();
      }
    }
    _savedLayouts = all;
    unawaited(store.saveSplitLayouts(all));
  }

  /// 프로젝트를 지우면 그 배치도 잊는다.
  /// 그 프로젝트를 크게 보는 중이면 지금 세션으로 새 배치를 연다(크게 보기 중에는 배치가 늘 있다).
  /// 세션이 미분류로 바뀌면 [_syncLayouts]가 미분류 배치로 옮긴다.
  void _forgetLayout(String projectId) {
    _layouts.remove(projectId)?.removeListener(_scheduleSave);
    _forgottenLayouts.add(projectId);
    final current = focused;
    if (current != null && _layoutProject == projectId) openSession(current);
    _scheduleSave();
  }

  /// owned 세션은 첫 hook에서 `session.removed`와 `session.upserted`가 따로 온다 (DESIGN.md 4.5).
  /// 이만큼 기다려도 같은 tag가 다시 오지 않으면 탭을 뺀다.
  @visibleForTesting
  Duration ownedSwapGraceOverride = ownedSwapGrace;
  final _swapTimers = <String, Timer>{};

  /// 닫은 owned 탭의 id 교체 틈 타이머 (닫은 탭 기억을 교체 틈 뒤에 버린다).
  final _closedSwapTimers = <String, Timer>{};

  /// 칸 탭 세션의 마지막 모습. owned 세션의 id 교체 틈에 대신 보여 준다.
  final _tabSeen = <String, Session>{};

  @visibleForTesting
  int get debugTabSeenCount => _tabSeen.length;

  /// 칸 탭에 보여 줄 세션. owned는 id 교체 틈에 마지막 모습을 쓴다.
  Session? tabSession(String key) {
    final s = board.byKey(key);
    if (s != null) return s;
    if (_swapTimers.containsKey(key)) return _tabSeen[key];
    final r = sleeping(key);
    return r == null ? null : _sleepingSession(r);
  }

  /// 세션 목록이 바뀐 뒤 배치를 맞춘다: 새 세션은 활성 칸에 붙이고, 사라진 세션 탭은 뺀다(owned는 교체 틈을 기다린다).
  /// 다른 프로젝트로 옮겨 간 세션(등록 해제로 미분류가 됨 등)의 탭도 뺀다. 지금 세션이 옮겨 갔으면 크게 보기가 따라간다.
  /// 빼는 탭은 배치마다 모아 한 번에 빼고 지금 세션은 그 뒤에 한 번만 맞춘다(여럿이 사라져도 남은 탭으로).
  void _syncLayouts() {
    Session? movedFocus;
    for (final layout in [..._layouts.values]) {
      for (final s in board.sessions) {
        if (s.projectId == layout.projectId && !_closedTabs.contains(s.key) && !_movedFrom.contains(s.key)) {
          layout.add(s.key);
        }
      }
      final gone = <String>[];
      for (final key in [...layout.allKeys]) {
        final s = board.byKey(key);
        if (s != null && s.projectId != layout.projectId) {
          gone.add(key);
          if (key == _focusKey && identical(layout, split)) movedFocus = s;
          continue;
        }
        if (s != null) {
          _tabSeen[key] = s;
          _swapTimers.remove(key)?.cancel();
          continue;
        }
        if (_keepsTab(key)) continue;
        final seen = _tabSeen[key];
        if (seen != null && seen.isOwned && !_dismissing.contains(key)) {
          _swapTimers[key] ??= Timer(ownedSwapGraceOverride, () {
            _swapTimers.remove(key);
            if (board.byKey(key) == null) _dropTabs(layout, [key]);
          });
        } else {
          gone.add(key);
        }
      }
      if (gone.isNotEmpty && movedFocus == null) _dropTabs(layout, gone);
      if (movedFocus != null && identical(layout, split)) {
        for (final k in gone) {
          layout.remove(k);
        }
      } else if (gone.isNotEmpty && movedFocus != null) {
        _dropTabs(layout, gone);
      }
    }
    _tabSeen.removeWhere((k, _) => !_layouts.values.any((l) => l.paneOf(k) != null));
    if (movedFocus != null) openSession(movedFocus);
  }

  /// 탭들을 빼고, 크게 보기 중인 배치면 지금 세션을 활성 탭으로 한 번 맞춘다.
  void _dropTabs(SplitLayout layout, List<String> keys) {
    for (final key in keys) {
      _tabSeen.remove(key);
      layout.remove(key);
    }
    if (identical(layout, split)) _followLayout(layout);
  }

  /// 서버가 이전 카드를 뺀 경우도 여기로 온다. 자동으로 바뀐 활성 탭은 사용자의 화면 선택으로 세지 않는다.
  void _followLayout(SplitLayout layout) {
    final key = layout.activeKey;
    final s = key == null ? null : tabSession(key);
    if (s == null) {
      _clearFocus();
      return _notify();
    }
    if (s.key == _focusKey) return _notify();
    _focus(s);
  }

  /// 크게 보기의 지금 세션 key (= 활성 칸의 활성 탭).
  String? get focusKey => _focusKey;

  /// 세션 크게 보기를 연다 (카드, 사이드바, 알림 클릭, 새 세션).
  /// 그 프로젝트 배치(없으면 복원, 그것도 없으면 한 칸)를 열고, 그 탭이 있는 칸·탭을 활성으로(없으면 활성 칸에 붙인다).
  void openSession(Session s) {
    _channelBack = null;
    _peekAdded.clear();
    _openSession(s);
  }

  void _openSession(Session s) {
    _navigationEpoch++;
    _closedTabs.remove(s.key);
    _layoutProject = s.projectId;
    _tabSeen[s.key] = s;
    _layoutFor(s.projectId).show(s.key);
    _focus(s);
  }

  /// 활성 칸의 [n]번째 탭(1부터, 9는 마지막)을 연다 (Ctrl+숫자). 없는 번호면 아무 일도 없다.
  void openTabAt(int n) {
    final layout = split;
    if (layout == null) return;
    final tabs = [for (final k in layout.tabsOf(layout.activeId)) ?tabSession(k)];
    if (tabs.isEmpty) return;
    final i = n == 9 ? tabs.length - 1 : n - 1;
    if (i < 0 || i >= tabs.length) return;
    openSession(tabs[i]);
  }

  /// 세션을 [paneId] 칸에 넣고 활성으로 (그 칸 [+]로 만든 새 세션).
  /// 그 칸이 이미 닫혔거나 지금 배치가 다른 프로젝트면 [openSession]과 같다.
  void openInPane(int paneId, Session s) {
    final layout = split;
    if (layout == null || layout.projectId != s.projectId || !layout.paneIds.contains(paneId)) {
      return openSession(s);
    }
    _navigationEpoch++;
    _closedTabs.remove(s.key);
    _tabSeen[s.key] = s;
    layout.moveTo(s.key, paneId);
    _focus(s);
  }

  /// 칸을 활성으로 (칸을 누름). 지금 세션은 그 칸의 활성 탭.
  /// 이미 지금 칸이면(분할이 아니어도) 그 칸의 확인하지 않은 완료만 지운다(창 밖에 있는 사이 끝난 답변).
  void activatePane(int paneId) {
    final layout = split;
    if (layout == null || layout.activeId == paneId) {
      final key = _focusKey;
      if (key != null && _unseenDone.remove(key)) notifyListeners();
      return;
    }
    _navigationEpoch++;
    layout.activate(paneId);
    _followLayout(layout);
  }

  /// 탭을 끌어 [paneId] 칸의 [edge]에 놓았다(오른쪽 클릭 "분할로 옮기기"도 같다). 가장자리면 나누고, 가운데면 옮긴다.
  void dropTab(int paneId, Session s, DropEdge edge) {
    final layout = split;
    if (layout == null || layout.splitWith(s.key, paneId, edge) == null) return;
    _navigationEpoch++;
    _closedTabs.remove(s.key);
    _focus(s);
  }

  /// 탭을 [paneId] 칸 탭 줄의 [index] 자리로 (다른 칸이면 옮기기, 같은 칸이면 순서 바꾸기).
  void moveTab(Session s, int paneId, {int? index}) {
    final layout = split;
    if (layout == null || !layout.paneIds.contains(paneId)) return;
    _navigationEpoch++;
    layout.moveTo(s.key, paneId, index: index);
    _focus(s);
  }

  // ---- 크게 보기 탭 닫기 ----

  /// 보드에 남기고 탭만 닫은 세션 key. 다시 열면([openSession]) 돌아온다. 저장하지 않는다.
  final _closedTabs = <String>{};

  @visibleForTesting
  int get closedTabCount => _closedTabs.length;

  /// 탭만 닫는다(세션은 그대로, 보드 카드도 그대로).
  void hideTab(String key) {
    _closedTabs.add(key);
    _wakeErrors.remove(key);
    leaveTab(key);
  }

  /// 탭을 칸에서 뺀다. 칸이 비면 닫히고, 지금 세션은 활성 칸의 활성 탭(칸 안 최근 사용 순서)으로.
  /// 남은 탭이 없으면 보드로. 세션에는 아무 요청도 보내지 않는다.
  void leaveTab(String key) {
    final layout = split;
    if (layout == null || layout.paneOf(key) == null) return;
    if (_focusKey == key) _navigationEpoch++;
    _dropTabs(layout, [key]);
  }

  // ---- 권한에 답한 뒤 갈 곳 (DESIGN.md 2026-12-01). 앱 메모리에만 둔다. ----

  /// 지금 세션 바로 전에 크게 보던 세션 key. 보드에서 열었으면 null.
  String? _previousKey;

  /// 크게 보기에서 권한에 답한 세션 key. 다른 세션으로 옮기면 지운다.
  String? _answeredKey;

  /// 크게 보기 권한 상자에서 [허용]/[거부]를 누른 직후 화면이 부른다. 지금 세션일 때만 기억한다.
  void noteAnswered(Session s) {
    if (s.key != _focusKey || _answeredKey == s.key) return;
    _answeredKey = s.key;
    _notify(shell: false);
  }

  /// 답한 뒤 칩이 가리킬 세션: 다른 대기 세션이 있으면 그다음 대기 세션(`next` true),
  /// 없으면 바로 전에 보던 세션(`next` false). 답하지 않았거나 갈 곳이 없으면 null.
  ({Session session, bool next})? get afterAnswer {
    final key = _answeredKey;
    if (key == null || key != _focusKey) return null;
    final k = nextKey(waitingKeys(board.sessions), key, 1);
    final wait = k == null || k == key ? null : board.byKey(k);
    if (wait != null) return (session: wait, next: true);
    final prev = _previousKey;
    final back = prev == null || prev == key ? null : board.byKey(prev);
    return back == null ? null : (session: back, next: false);
  }

  void _focus(Session s) {
    _unseenDone.remove(s.key);
    _unseenNew.remove(s.key);
    if (_focusKey != s.key) {
      if (_focusKey != null) _previousKey = _focusKey;
      _answeredKey = null;
      if (diag.active) diag.switchBegin();
    }
    _teamChannel = null;
    if (_projectHome != null) {
      // 빈 화면에서 시작한 세션: [← 전체 보기]가 그 프로젝트가 아니라 전체로 가게 한다.
      _projectHome = null;
      _filter = const AllFilter();
    }
    _focusKey = s.key;
    _lastFocused = s;
    _view = AppView.board;
    _rememberFocusProject(_storeKey(_layoutProject));
    _notify();
  }

  // ---- 팀 채널 (DESIGN.md 4.9). 가운데 전체가 채널이 된다. 저장하지 않는다. ----

  String? _teamChannel;

  /// 가운데에 보이는 팀 채널 id. 팀이 없어졌으면 null.
  String? get teamChannel {
    final t = _teamChannel;
    return t != null && teams.team(t) != null ? t : null;
  }

  /// 사이드바 팀 줄: 크게 보기를 닫고 가운데를 그 팀 채널로. 잠깐 연 팀원 탭이 있으면 다시 뺀다.
  void openTeamChannel(String teamId) {
    _navigationEpoch++;
    _channelBack = null;
    _peekAdded
      ..forEach(_dropTab)
      ..clear();
    _teamChannel = teamId;
    for (final s in teams.members(teamId)) {
      _unseenDone.remove(s.key);
    }
    _rememberFocusProject(null);
    _focusKey = null;
    _previousKey = null;
    _answeredKey = null;
    _lastFocused = null;
    _projectHome = null;
    _view = AppView.board;
    _notify();
  }

  /// 탭을 빼고, 세션 소식이 와도 다시 생기지 않게 한다.
  void _dropTab(String key) {
    _closedTabs.add(key);
    for (final layout in _layouts.values) {
      if (layout.paneOf(key) != null) layout.remove(key);
    }
    _tabSeen.remove(key);
  }

  /// [← 채널]이 돌아갈 팀. 잠깐 연 팀원을 보는 동안만 있다.
  String? _channelBack;

  /// 잠깐 열기 전에는 탭 줄에 없던 세션 key들. 채널로 돌아가면 탭을 다시 뺀다.
  final _peekAdded = <String>{};

  /// 팀원 줄·머리줄 팀원 점: 그 팀원 터미널을 잠깐 연다. 팀원이 아니면 [openSession]과 같다.
  void peekMember(Session s) {
    final team = s.team;
    if (team == null) return openSession(s);
    final layout = _layouts[s.projectId];
    if (layout == null || layout.paneOf(s.key) == null || _closedTabs.contains(s.key)) _peekAdded.add(s.key);
    _channelBack = team;
    _openSession(s);
  }

  /// 크게 보는 세션이 아직 그 팀원이고 팀이 있으면 [← 채널]이 돌아갈 팀 id.
  String? get channelBack {
    final t = _channelBack;
    if (t == null || teams.team(t) == null) return null;
    return focused?.team == t ? t : null;
  }

  /// 팀 목록이 바뀌었다: 보던 채널·돌아갈 채널의 팀이 지워졌으면 보드로(빈 화면·죽은 칩 없음).
  void _onTeams() {
    var changed = false;
    if (_teamChannel case final t? when teams.team(t) == null) {
      _teamChannel = null;
      changed = true;
    }
    if (_channelBack case final t? when teams.team(t) == null) {
      _channelBack = null;
      _peekAdded.clear();
      changed = true;
    }
    if (changed) _notify();
  }

  AppView _view = AppView.board;

  /// 대시보드가 크게 보기보다 우선한다. 대시보드에 가도 크게 보던 세션(`focused`)은 남는다(돌아가기 칩).
  AppView get view => _view;

  /// 이미 보드 쪽인데 [보드]를 다시 누르면(크게 보기·프로젝트 빈 화면) 보드로 돌아간다 ([← 전체 보기]와 같다).
  void setView(AppView v) {
    _channelBack = null;
    if (v == _view) {
      if (v == AppView.board && (_focusKey != null || _projectHome != null || _teamChannel != null)) closeSession();
      return;
    }
    _navigationEpoch++;
    _view = v;
    _notify();
  }

  // ---- 보드 필터와 보기. 크게 보기를 다녀와도 남는다. 보기(카드/목록)만 저장한다. ----

  /// 보기·오른쪽 패널 저장소. 없으면(테스트) 저장하지 않는다.
  ViewPrefsStore? get viewPrefs => _viewPrefs;
  ViewPrefsStore? _viewPrefs;
  set viewPrefs(ViewPrefsStore? store) {
    _viewPrefs = store;
    _boardList = store?.loadBoardList() ?? false;
    _rightPanel = store?.loadRightPanel();
  }

  StatusGroup? _boardGroup;
  bool _boardList = false;

  /// 보드 상태 필터. null이면 전체(세 묶음 모두).
  StatusGroup? get boardGroup => _boardGroup;

  /// true면 목록 보기(모든 묶음이 목록 줄), false면 카드 보기.
  bool get boardList => _boardList;

  void setBoardGroup(StatusGroup? g) {
    if (g == _boardGroup) return;
    _boardGroup = g;
    _notify();
  }

  void setBoardList(bool v) {
    if (v == _boardList) return;
    _boardList = v;
    unawaited(_viewPrefs?.saveBoardList(v));
    _notify();
  }

  // ---- 크게 보기 오른쪽 패널. 열림만 저장한다(탭은 저장하지 않는다). ----

  bool? _rightPanel;

  /// null이면 자동(크게 보기가 넓으면 열림). 사용자가 접거나 펴면 그 값.
  bool? get rightPanel => _rightPanel;

  void setRightPanel(bool open) {
    if (open == _rightPanel) return;
    _rightPanel = open;
    unawaited(_viewPrefs?.saveRightPanel(open));
    _notify();
  }

  /// 오른쪽 패널 탭. 처음엔 [파일]. 저장하지 않는다.
  RightPanelTab _rightPanelTab = RightPanelTab.files;
  RightPanelTab get rightPanelTab => _rightPanelTab;

  void setRightPanelTab(RightPanelTab t) {
    if (t == _rightPanelTab) return;
    _rightPanelTab = t;
    _notify();
  }

  /// 파일 탭에서 편 폴더 모음. root(경로 비교 키)마다 둔다. 앱을 끄면 사라진다.
  final _expandedDirs = <String, Set<String>>{};

  Set<String> expandedDirs(String root) => _expandedDirs.putIfAbsent(pathKey(root), () => <String>{});

  /// `GET /api/projects/:id/files?root=`. 연결이 없으면 [StateError].
  Future<FileListing> fetchFiles(String projectId, String root) {
    final api = _api;
    if (api == null) return Future.error(StateError('not connected'));
    return api.files(projectId, root);
  }

  /// `GET /api/projects/:id/files/content`. 연결이 없으면 [StateError].
  Future<FileContent> fetchFileContent(String projectId, String root, String path) {
    final api = _api;
    if (api == null) return Future.error(StateError('not connected'));
    return api.fileContent(projectId, root, path);
  }

  final _diffReviews = <String, ReviewTarget>{};

  /// 리뷰를 열고 닫을 때만 울린다. 세션 칸은 이것만 듣는다(보드 전체 알림에 묶지 않는다).
  final reviewsChanged = ValueNotifier<int>(0);

  /// 세션 [sessionKey] 칸에 열린 diff 리뷰. 없으면 null(터미널).
  ReviewTarget? reviewOf(String sessionKey) => _diffReviews[sessionKey];

  /// 세션 칸 가운데에 [root]의 [path] diff를 연다(터미널 위에 덮는다).
  void openReview(Session s, String root, String path, {String? oldPath}) {
    _diffReviews[s.key] = ReviewTarget(root: root, path: path, oldPath: oldPath);
    reviewsChanged.value++;
  }

  void closeReview(String sessionKey) {
    if (_diffReviews.remove(sessionKey) != null) reviewsChanged.value++;
  }

  /// [세션에 보내기] (M6.2): 묶음 붙여넣기 + Enter. 보냈으면 그 root 댓글을 비우고 터미널에 포커스.
  Future<bool> sendReview(Session s, String root, String message) async {
    bool ready() {
      final current = board.byKey(s.key);
      if (current == null || current.id != s.id || current.conversationEnded) return false;
      return switch (mentionState(current, root, '')) {
        MentionState.ready || MentionState.space => true,
        _ => false,
      };
    }
    final ok = await review_lib.sendReview(
      review,
      pty,
      s.key,
      root,
      message,
      conversationId: s.id,
      stillReady: ready,
    );
    if (ok) pty.focus(s.key);
    return ok;
  }

  /// 내보내기 상태 (M6.2-2). 연결이 없으면 [StateError].
  Future<ShipState> fetchShip(String projectId, String root) {
    final api = _api;
    if (api == null) return Future.error(StateError('not connected'));
    return api.ship(projectId, root);
  }

  Future<void> shipCommit(String projectId, String root, List<String> paths, String message) {
    final api = _api;
    if (api == null) return Future.error(StateError('not connected'));
    return api.shipCommit(projectId, root, paths, message);
  }

  Future<void> shipPush(String projectId, String root) {
    final api = _api;
    if (api == null) return Future.error(StateError('not connected'));
    return api.shipPush(projectId, root);
  }

  Future<String?> shipPr(String projectId, String root, {required String base, required String title, bool draft = false}) {
    final api = _api;
    if (api == null) return Future.error(StateError('not connected'));
    return api.shipPr(projectId, root, base: base, title: title, draft: draft);
  }

  /// 세션 브랜치의 PR (M6.5-3). 없거나 연결이 없으면 null.
  Future<PrChip?> fetchPr(String sessionId, {bool refresh = false}) async =>
      await _api?.sessionPr(sessionId, refresh: refresh);

  /// [세션에 맡기기] (M6.2-2): 상황 글을 [세션에 보내기]와 같은 길로 보낸다. 댓글은 지우지 않는다.
  Future<bool> sendToSession(Session s, String root, String message) async {
    bool ready() {
      final current = board.byKey(s.key);
      if (current == null || current.id != s.id || current.conversationEnded) return false;
      return switch (mentionState(current, root, '')) {
        MentionState.ready || MentionState.space => true,
        _ => false,
      };
    }
    final ok = await review_lib.sendReviewText(pty, s.key, message, conversationId: s.id, stillReady: ready);
    if (ok) pty.focus(s.key);
    return ok;
  }

  /// `GET /api/projects/:id/diff` (M6.2). 연결이 없으면 [StateError].
  Future<DiffList> fetchDiff(String projectId, String root, {String? base}) {
    final api = _api;
    if (api == null) return Future.error(StateError('not connected'));
    return api.diff(projectId, root, base: base);
  }

  /// `GET /api/projects/:id/diff/file` (M6.2). 연결이 없으면 [StateError].
  Future<FileDiff> fetchFileDiff(String projectId, String root, String path, {String? base, String? oldPath}) {
    final api = _api;
    if (api == null) return Future.error(StateError('not connected'));
    return api.fileDiff(projectId, root, path, base: base, oldPath: oldPath);
  }

  /// `GET /api/projects/:id/files/raw` (그림). 연결이 없으면 [StateError].
  Future<Uint8List> fetchFileRaw(String projectId, String root, String path) {
    final api = _api;
    if (api == null) return Future.error(StateError('not connected'));
    return api.fileRaw(projectId, root, path);
  }

  /// [@ 세션에 넣기]: `@경로 `를 그 세션 터미널 입력으로 보내고 포커스를 옮긴다. Enter는 보내지 않는다.
  /// 누를 수 있는 상태인지([mentionState])는 부르는 쪽이 먼저 본다. 보냈으면 true.
  bool insertMention(Session s, String rel) {
    if (!s.isOwned) return false;
    final sent = pty.input(s.key, mentionText(rel));
    if (sent) pty.focus(s.key);
    return sent;
  }

  /// `GET /api/projects/:id/git`. 연결이 없으면 [StateError].
  Future<GitSummary> fetchGit(String projectId) {
    final api = _api;
    if (api == null) return Future.error(StateError('not connected'));
    return api.git(projectId);
  }

  /// 대시보드 관리 패널이 쓰는 호출 (M6.9). 테스트는 바꿔 끼운다.
  MaintenanceBackend maintenanceBackend() => ControllerMaintenance(this);

  /// worktree 정리 (DESIGN.md M6.1). 패널 확인 창에서만 부른다. 연결이 없으면 [StateError].
  /// 정리 가능 worktree 경로와 정리 못 하는 이유 (M6.1 "정리 가능 표시"). 테스트는 바꿔 끼운다.
  Future<CleanableReport> fetchCleanable(String projectId) {
    final api = _api;
    if (api == null) return Future.error(StateError('not connected'));
    return api.cleanableWorktrees(projectId);
  }

  /// 보관된 브랜치를 worktree로 되살린다. 패널에서만 부른다. 연결이 없으면 [StateError].
  /// 돌려주는 값은 `.worktreeinclude`에서 복사하지 못한 항목 수.
  Future<int> restoreWorktree(String projectId, String branch) {
    final api = _api;
    if (api == null) return Future.error(StateError('not connected'));
    return api.restoreWorktree(projectId, branch);
  }

  Future<WorktreeRemoved> removeWorktree(
    String projectId,
    String path, {
    bool ignoredOk = false,
    bool linksOk = false,
    bool force = false,
    bool deleteBranch = false,
  }) {
    final api = _api;
    if (api == null) return Future.error(StateError('not connected'));
    return api.removeWorktree(
      projectId,
      path,
      ignoredOk: ignoredOk,
      linksOk: linksOk,
      force: force,
      deleteBranch: deleteBranch,
    );
  }

  // ---- 세션이 끝날 때 정리 안내 ----

  /// 지금 띄울 안내. 앱 아래 스낵바가 보고 띄운다.
  CleanupOffer? get cleanupOffer => _cleanupOffer;
  CleanupOffer? _cleanupOffer;

  /// 이번 실행에서 이미 물은 worktree 경로(비교 키).
  final _cleanupAsked = <String>{};

  /// 안내로 worktree를 지울 때마다 1씩 오른다. worktree 패널이 보고 다시 읽는다.
  int get worktreesRevision => _worktreesRevision;
  int _worktreesRevision = 0;

  /// owned 세션이 `ended`·`stopped`로 바뀌었고 메인 폴더가 아닌 worktree면 정리 가능인지 물어본다.
  /// `failed`는 이어서 하기 대상이라 묻지 않는다.
  void _maybeOfferCleanup(Status? prev, Session s) {
    if (!s.isOwned || prev == null || prev.isFinished) return;
    if (s.status != Status.ended && s.status != Status.stopped) return;
    final projectId = s.projectId;
    if (projectId == null || s.workspace.isEmpty) return;
    final project = board.projects.where((p) => p.id == projectId).firstOrNull;
    final key = pathKey(s.workspace);
    if (project == null || key == pathKey(project.path) || _cleanupAsked.contains(key)) return;
    if (s.status == Status.stopped) {
      // 새 버전 적용은 옛 세션을 끄고 곧 `session.restarted`로 옮긴다. 교체 틈만큼 기다려 옮겨 갔으면 묻지 않는다.
      final tag = s.key;
      _cleanupWaits.remove(tag)?.cancel();
      _cleanupWaits[tag] = Timer(ownedSwapGraceOverride, () {
        _cleanupWaits.remove(tag);
        if (!_disposed) unawaited(_checkCleanup(projectId, s));
      });
      return;
    }
    unawaited(_checkCleanup(projectId, s));
  }

  /// `stopped`가 된 owned 세션의 정리 확인을 미루는 타이머(tag별). [_moveTab]이 버린다.
  final _cleanupWaits = <String, Timer>{};

  Future<void> _checkCleanup(String projectId, Session s) async {
    final List<String> paths;
    try {
      paths = (await fetchCleanable(projectId)).paths;
    } on Object {
      return; // 판단할 수 없으면 묻지 않는다.
    }
    final key = pathKey(s.workspace);
    if (!paths.any((p) => pathKey(p) == key)) return;
    // 그 폴더에서 owned 세션이 아직 돈다(새 버전 적용으로 다시 뜬 세션 등): 묻지 않는다.
    if (board.sessions.any((x) => x.isOwned && !x.status.isFinished && pathKey(x.workspace) == key)) return;
    if (!_cleanupAsked.add(key)) return;
    final parts = s.workspace.split(RegExp(r'[\\/]')).where((p) => p.isNotEmpty);
    final branch = s.branch;
    final label = branch != null && branch.isNotEmpty ? branch : (parts.isEmpty ? s.workspace : parts.last);
    _cleanupOffer = CleanupOffer(projectId: projectId, path: s.workspace, label: label);
    _notify();
  }

  /// 안내를 닫는다(스낵바가 사라졌을 때). 다른 안내로 바뀌었으면 그대로 둔다.
  void dismissCleanupOffer(CleanupOffer o) {
    if (!identical(_cleanupOffer, o)) return;
    _cleanupOffer = null;
    _notify();
  }

  /// 안내의 [지우기]: 정리 API를 부르고 결과 한 줄을 돌려준다. 성공하면 worktree 패널을 다시 읽게 한다.
  Future<({bool done, String message})> acceptCleanup(CleanupOffer o) async {
    if (identical(_cleanupOffer, o)) _cleanupOffer = null;
    try {
      await removeWorktree(o.projectId, o.path);
      _worktreesRevision++;
      _notify();
      return (done: true, message: L.cleanupOfferDone);
    } on Object catch (e) {
      _notify();
      return (done: false, message: L.cleanupOfferFailed(_failure(e)));
    }
  }

  /// 크게 보기를 닫고 보드로 ([← 전체 보기]). 분할 배치는 남는다(프로젝트마다).
  void closeSession() {
    _navigationEpoch++;
    _clearFocus();
    _notify();
  }

  void _clearFocus() {
    _rememberFocusProject(null);
    _focusKey = null;
    _teamChannel = null;
    _channelBack = null;
    _peekAdded.clear();
    _previousKey = null;
    _answeredKey = null;
    _lastFocused = null;
    _projectHome = null;
  }

  /// 크게 보기 중인 세션. owned 세션은 id가 바뀌는 틈(removed → upserted)에 잠깐 목록에 없으므로
  /// 마지막으로 본 세션을 대신 보여 준다 (web `useFocusedSession`과 같은 이유).
  Session? get focused {
    final key = _focusKey;
    if (key == null) return null;
    final s = board.byKey(key);
    if (s != null) {
      _lastFocused = s;
      return s;
    }
    if (sleeping(key) case final r?) return _sleepingSession(r);
    final last = _lastFocused;
    return last != null && last.isOwned ? last : null;
  }

  // ---- 연결 ----

  void start() {
    _everOpen = false;
    _attempt = 0;
    _failedReconnects = 0;
    final ensure = ensureServer;
    if (ensure == null) {
      unawaited(_connect());
      return;
    }
    _timer?.cancel();
    _teardown();
    final gen = ++_generation;
    _setStatus(ConnectionStatus.connecting);
    unawaited(
      ensure().then((ok) {
        if (gen != _generation || _disposed) return;
        if (ok) {
          unawaited(_connect());
        } else {
          _downReason = DownReason.noRuntime;
          _setStatus(ConnectionStatus.serverDown);
        }
      }, onError: (Object _) {}),
    );
  }

  /// [다시 시도] 버튼.
  void retry() => start();

  Future<void> _connect() async {
    _timer?.cancel();
    _teardown();
    if (_disposed) return;
    final gen = ++_generation;
    // 서버가 없다고 본 뒤 뒤에서 다시 붙어 보는 동안은 serverDown([다시 시도])을 그대로 둔다.
    if (!(_everOpen && _status == ConnectionStatus.serverDown)) {
      _setStatus(_everOpen ? ConnectionStatus.reconnecting : ConnectionStatus.connecting);
    }

    final RuntimeInfo info;
    switch (_loadRuntime()) {
      case RuntimeOk(info: final i):
        info = i;
      case RuntimeMissing():
        return _failed(gen, DownReason.noRuntime, null);
      case RuntimeInvalid():
        return _failed(gen, DownReason.badRuntime, null);
    }

    final api = PitwallApi(info);
    _api = api;
    final WebSocket ws;
    try {
      ws = await api.openSocket();
    } on WebSocketException catch (e) {
      // 서버에 닿았지만 업그레이드를 거절했다 (토큰·Host·Origin 검사).
      return _failed(gen, DownReason.unauthorized, e);
    } catch (e) {
      return _failed(gen, DownReason.unreachable, e);
    }
    if (gen != _generation || _disposed) {
      unawaited(ws.close());
      return;
    }
    _connectedPid = info.pid;
    _socket = ws;
    // 보고 있는 터미널을 다시 attach한다 (재연결이면 화면을 지우고 서버가 그려 둔 화면부터 다시 받는다).
    pty.connected(_sendWs);

    final early = <BoardEvent>[];
    var synced = false;
    // `board.snapshot_begin`~`end` 사이에 온 세션 (id 순서대로). 끝나면 이것만 남긴다 (DESIGN.md 6.2).
    Map<String, Session>? snapshot;
    // 목록 동기화 전에 끝난 스냅샷. 그 앞의 이벤트는 이것이 대신한다.
    List<Session>? earlySnapshot;
    // 큰 메시지(다시 붙을 때 그려 둔 화면)는 다른 isolate에서 풀고, 받은 차례대로 넘긴다.
    final decoder = _decoder = OrderedWsDecoder((decoded) {
        if (gen != _generation || _disposed) return;
        final e = decoded.event;
        // 터미널 출력과 id → tag 학습은 목록 동기화를 기다리지 않는다.
        switch (e) {
          case PtyOutputEvent(:final sessionId, :final reset, :final sizes):
            if (decoded.bytes case final bytes?) pty.handleOutputBytes(sessionId, bytes, reset: reset, sizes: sizes);
            return;
          case PtyInputFailed(:final sessionId, :final inputId):
            pty.handleInputFailed(sessionId, inputId: inputId);
            return;
          case ReviewInputResult():
            pty.handleReviewResult(e);
            return;
          case MemoryChanged(:final projectId):
            memory.bump(projectId);
            return;
          case JiraNoticeEvent(:final notice):
            jira.onNotice(notice);
            return;
          case JiraUnreadEvent(:final count, :final seq, :final sites):
            jira.onUnread(count, seq: seq, sites: sites);
            return;
          case TeamUpserted() || TeamRemoved() || TeamMessageEvent() || TeamPausedEvent():
            teams.apply(e);
            return;
          case BoardSnapshotBegin():
            snapshot = {};
            teams.beginSnapshot();
            return;
          case BoardSnapshotEnd():
            teams.endSnapshot();
            final got = snapshot?.values.toList();
            snapshot = null;
            if (got == null) return;
            if (synced) {
              _applySnapshot(got);
            } else {
              early.clear();
              earlySnapshot = got;
            }
            return;
          case SessionUpserted(:final session):
            pty.noteSession(session);
            if (snapshot != null) {
              snapshot![session.id] = session;
              return;
            }
          case SessionRestarted():
            if (snapshot != null) return; // 드문 경우: 이때는 탭을 옮기지 않는다
          case SessionRemoved(:final sessionId):
            pty.forgetSession(sessionId);
            if (snapshot != null) {
              snapshot!.remove(sessionId);
              return;
            }
          default:
        }
        if (synced) {
          _holdLiveNotifies();
          _applyLive(e);
        } else {
          early.add(e);
        }
    });
    decoder.onDrained = _syncReading;
    _sub = ws.listen(
      _timedWs((data) {
        if (data is String) {
          decoder.add(data);
          if (decoder.congested) _syncReading();
        }
      }),
      onDone: () => _onClosed(gen),
      onError: (Object _) => _onClosed(gen),
      cancelOnError: true,
    );
    _syncReading();

    final List<ProjectSummary> projects;
    final List<Session> sessions;
    try {
      (projects, sessions) = await (api.projects(), api.sessions()).wait;
    } on ParallelWaitError<(List<ProjectSummary>?, List<Session>?), (AsyncError?, AsyncError?)> catch (e) {
      final err = e.errors.$1?.error ?? e.errors.$2?.error;
      final auth = err is ApiException && err.isAuth;
      return _failed(gen, auth ? DownReason.unauthorized : DownReason.unreachable, err);
    }
    if (gen != _generation || _disposed) return;

    _askedProjectIds.clear();
    board.replace(projects, sessions);
    for (final s in sessions) {
      pty.noteSession(s);
    }
    if (earlySnapshot case final snap?) board.replaceSessions(snap);
    for (final e in early) {
      board.apply(e);
    }
    // 끊긴 사이 지워진 세션의 기억은 버린다 (오래 켜 두어도 쌓이지 않게).
    pty.retainSessions({for (final s in board.sessions) s.id});
    pty.replaceAsking(board.sessions);
    _closedTabs.removeWhere((key) => board.byKey(key) == null && !_waking.containsKey(key));
    // 이어서 하기 목록이 오기 전에는 끊긴 탭을 지우지 않는다(잠든 탭일 수 있다).
    _resumableReady = false;
    _syncLayouts();
    synced = true;
    _everOpen = true;
    _attempt = 0;
    _failedReconnects = 0;
    _downReason = null;
    lastError = null;
    _status = ConnectionStatus.open;
    _connectionEpoch++;
    _notify();
    // 끊긴 사이 memory.changed를 놓쳤을 수 있다. 열린 메모리 패널이 다시 읽는다.
    memory.bumpAll();
    _maybeRefreshProjects();
    unawaited(_loadResumable());
    _checkAutoDismiss();
    unawaited(refreshHooks());
    unawaited(jira.reload(api));
  }

  // ---- Claude Code hook 연결 (#40) ----
  // 읽기(상태·미리 보기)는 자동으로 해도 되지만, 쓰기(설치·해제)는 사용자가 누른 버튼에서만 부른다.

  HookStatus? _hooks;
  HookStatus? _codexHooks;

  /// 마지막으로 읽은 Claude Code hook 상태. 아직 모르거나 읽지 못했으면(깨진 설정, 경로 모름, 끊김) null.
  HookStatus? get hooks => _hooks;

  /// 에이전트별 hook 상태 (Codex는 설정 창 연결 칸과 새 세션 창이 본다, DESIGN.md 4.8).
  HookStatus? hooksFor(Agent agent) => agent == Agent.codex ? _codexHooks : _hooks;

  /// 상태를 다시 읽는다. 실패하면 null로 둔다(카드를 그리지 않는다).
  Future<void> refreshHooks() async {
    final request = ++_hooksRead;
    final revisions = {..._hooksRevision};
    final api = this.api;
    if (api == null) return;
    Future<HookStatus?> read(Agent agent) async {
      try {
        return await api.hooksStatus(agent: agent);
      } on Object {
        return null;
      }
    }

    final (claude, codex) = await (read(Agent.claude), read(Agent.codex)).wait;
    if (_disposed || request != _hooksRead || !identical(api, this.api)) return;
    if (revisions[Agent.claude] == _hooksRevision[Agent.claude]) _setHooks(claude);
    if (revisions[Agent.codex] == _hooksRevision[Agent.codex]) _setHooks(codex, agent: Agent.codex);
  }

  int _hooksRead = 0;
  final _hooksRevision = <Agent, int>{};
  bool _checkingTrust = false;

  /// 승인 창을 보여 주는 동안 Codex만 확인한다. 실패하면 마지막 상태를 유지한다.
  Future<void> refreshCodexTrust() async {
    final client = api;
    final previous = _codexHooks;
    if (_disposed || _checkingTrust || client == null || previous?.needsTrust != true) return;
    _checkingTrust = true;
    try {
      final status = await client.hooksStatus(agent: Agent.codex);
      if (identical(client, api) && identical(previous, _codexHooks)) {
        _setHooks(status, agent: Agent.codex);
      }
    } on Object {
      // 일시적인 통신 오류는 다음 확인 때 복구한다.
    } finally {
      _checkingTrust = false;
    }
  }

  /// 앱을 켜고 처음 hook이 없거나 낡았다고 알게 되면 연결 창을 한 번 바로 연다
  /// (2026-12-01). 쓰기는 여전히 창의 [추가]를 눌러야 한다. 테스트는 끈다.
  bool firstRun = false;
  bool hooksPromptEnabled = true;
  bool _hooksPrompted = false;

  /// 지금 연결 창을 자동으로 열어야 하면 true를 한 번만 돌려준다(이번 실행 동안).
  /// 첫 실행에만 두 도구를 함께 안내한다. 그 뒤로는 hook이 없거나 바뀌어도 창을 띄우지 않고
  /// 연결 카드·사이드바 표시만 남긴다(herdr처럼, 2026-12-19 사용자 결정).
  bool takeHooksPrompt() {
    if (!hooksPromptEnabled || _hooksPrompted || !firstRun) return false;
    if (_hooks == null && _codexHooks == null) return false;
    _hooksPrompted = true;
    return true;
  }

  /// 바뀌었을 때만 알린다. 사이드바 연결 줄의 "hook 미연결"도 보므로 사이드바(shell)도 다시 그린다(드물게 바뀐다).
  void _setHooks(HookStatus? s, {Agent agent = Agent.claude}) {
    if (_disposed) return;
    _hooksRevision.update(agent, (n) => n + 1, ifAbsent: () => 1);
    if (s == hooksFor(agent)) return;
    if (agent == Agent.codex) {
      _codexHooks = s;
    } else {
      _hooks = s;
    }
    _notify();
  }

  /// 설치하면 바뀔 내용. 실패면 던진다(대화상자가 문구를 보인다).
  Future<HookPreview> previewHooks({Agent agent = Agent.claude}) async {
    final api = this.api;
    if (api == null) throw const NotConnectedException();
    return api.hooksPreview(agent: agent);
  }

  /// 미리 보기의 [추가]에서만 부른다. 성공하면 상태를 바꾼다. 실패면 던진다.
  Future<HookApplied> installHooks({Agent agent = Agent.claude}) =>
      _applyHooks(agent, (api) => api.hooksInstall(agent: agent));

  /// 확인한 [연결 해제]에서만 부른다.
  Future<HookApplied> uninstallHooks({Agent agent = Agent.claude}) =>
      _applyHooks(agent, (api) => api.hooksUninstall(agent: agent));

  Future<HookApplied> _applyHooks(Agent agent, Future<HookApplied> Function(PitwallApi api) call) async {
    final api = this.api;
    if (api == null) throw const NotConnectedException();
    final done = await call(api);
    if (identical(api, this.api)) _setHooks(done.status, agent: agent);
    return done;
  }

  /// 위젯 테스트용: hook 상태를 넣는다.
  @visibleForTesting
  void debugSetHooks(HookStatus? s, {Agent agent = Agent.claude}) => _setHooks(s, agent: agent);

  // 새 Codex 세션의 승인 검토 방식. 프로젝트 지정이 없으면 전체 기본값을 따른다.
  CodexReviewStore? reviewStore;
  late final Map<String, CodexReview> _reviews = reviewStore?.loadReviews() ?? {};
  CodexReview? reviewOverride(String id) => _reviews[id];
  CodexReview reviewFor(String id) => _reviews[id] ?? _reviews[''] ?? CodexReview.autoReview;

  Future<void> setReview(String? projectId, CodexReview? mode) async {
    final key = projectId ?? '';
    if (mode == null) {
      if (_reviews.remove(key) == null) return;
    } else {
      _reviews[key] = mode;
    }
    await reviewStore?.saveReviews(_reviews);
  }

  // 새 Claude 세션의 권한 모드. 프로젝트 지정이 없으면 전체 기본값(auto)을 따른다 (DESIGN.md 4.5).
  ClaudePermissionStore? permissionStore;
  late final Map<String, ClaudePermission> _permissions = permissionStore?.loadPermissions() ?? {};
  ClaudePermission? permissionOverride(String id) => _permissions[id];
  ClaudePermission permissionFor(String id) => _permissions[id] ?? _permissions[''] ?? ClaudePermission.auto;

  Future<void> setPermission(String? projectId, ClaudePermission? mode) async {
    final key = projectId ?? '';
    if (mode == null) {
      if (_permissions.remove(key) == null) return;
    } else {
      _permissions[key] = mode;
    }
    await permissionStore?.savePermissions(_permissions);
  }

  /// 새 세션 요청에 에이전트별 실행 방식(Codex 검토·Claude 권한 모드)을 붙인다.
  CreateSessionRequest reviewedRequest(CreateSessionRequest req) => switch (req.agent) {
    Agent.codex => req.withModes(reviewer: reviewFor(req.projectId)),
    Agent.claude => req.withModes(permission: permissionFor(req.projectId)),
  };

  // ---- 마지막에 고른 에이전트 (`last_agent`, DESIGN.md 4.8) ----

  /// 없으면(테스트) 저장하지 않는다.
  AgentStore? agentStore;
  Agent? _lastAgent;

  /// 새 세션 창의 처음 값, [⋯] 이전 대화 열기의 에이전트. 세션은 늘 사용자가 고른 에이전트로 띄운다.
  Agent get lastAgent => _lastAgent ??= agentStore?.loadLastAgent() ?? Agent.claude;

  /// 세션을 띄울 때 부른다. 화면을 다시 그리지 않는다(다음에 여는 창이 읽는다).
  void rememberAgent(Agent agent) {
    if (agent == lastAgent) return;
    _lastAgent = agent;
    unawaited(agentStore?.saveLastAgent(agent));
  }

  LaunchLocation? _lastLocation;

  /// 위치를 정하지 않고 연 새 세션 창(사이드바 [⋯], 상단 [+])의 처음 위치. 메인 폴더·새 worktree만 기억한다.
  LaunchLocation get lastLocation => _lastLocation ??= agentStore?.loadLastLocation() ?? LaunchLocation.mainFolder;

  void rememberLocation(LaunchLocation location) {
    if (location == LaunchLocation.existingWorktree || location == lastLocation) return;
    _lastLocation = location;
    unawaited(agentStore?.saveLastLocation(location));
  }

  // ---- 확인하지 않은 완료 (DESIGN.md 2026-12-01). 앱 메모리에만 둔다. ----

  final _unseenDone = <String>{};

  /// 작업 중·대기에서 완료(`idle`/`ended`)나 실패로 바뀌었는데 그 뒤로 열어 보지 않은 세션.
  bool isUnseenDone(Session s) => _unseenDone.contains(s.key);

  /// 시작을 기다리는 동안 다른 화면으로 가서 열지 않고 둔 새 세션.
  final _unseenNew = <String>{};
  bool isUnseenNew(Session s) => _unseenNew.contains(s.key);

  /// 지금 크게 보기의 지금 칸에서 보고 있는 세션. 분할의 다른 칸은 보이더라도 안 본 것으로 친다(끝나면 칸 테두리).
  /// pitwall 창이 앞에 없으면(다른 창을 보는 중) 지금 칸도 안 본 것으로 친다.
  bool _lookingAt(String key) => _view == AppView.board && key == _focusKey && _windowFocused();

  /// 열려 있는 팀 채널의 팀원. 답이 채널에 바로 보이므로 본 것으로 친다(팀의 안 읽은 수와 같은 기준).
  bool _inOpenChannel(Session s) => _view == AppView.board && s.team != null && s.team == teamChannel;

  bool Function() _windowFocused = _lifecycleFocused;

  /// 테스트용: 창이 앞에 있는지 정한다.
  @visibleForTesting
  set debugWindowFocused(bool Function() f) => _windowFocused = f;

  /// 데스크톱에서 창이 포커스를 잃으면 `inactive`, 최소화하면 `hidden`이다.
  static bool _lifecycleFocused() {
    try {
      final s = SchedulerBinding.instance.lifecycleState;
      return s == null || s == AppLifecycleState.resumed;
    } catch (_) {
      return true; // 바인딩이 없는 단위 테스트
    }
  }

  void _trackDone(Status? before, Session after) {
    if (before == null) return;
    final wasBusy = before == Status.working || before == Status.starting || before.isWaiting;
    final done = after.status == Status.idle || after.status == Status.ended || after.status == Status.failed;
    // 채널에 보이는 것은 답뿐이다. 끝나거나 실패한 팀원은 곧 팀에서 빠지니 표시를 남긴다.
    final inChannel = after.status == Status.idle && _inOpenChannel(after);
    if (wasBusy && done && !_lookingAt(after.key) && !inChannel) {
      _unseenDone.removeWhere((k) => board.byKey(k) == null);
      _unseenDone.add(after.key);
    } else if (!done) {
      _unseenDone.remove(after.key);
    }
  }

  /// 위젯 테스트용: `/ws`로 온 것처럼 이벤트를 적용한다.
  @visibleForTesting
  void debugApplyLive(BoardEvent e) => _applyLive(e);

  /// 스냅샷 적용 중에는 알림을 모았다가 끝에서 한 번 울린다.
  bool _batching = false;
  bool _batchDirty = false;
  bool _batchActivity = false;

  /// 세션 스냅샷이 끝났다(밀려서 다시 맞춤): [sessions]만 남긴다. 끊긴 사이·밀린 사이 지워진 세션(유령 카드)을 지운다.
  /// 세션마다 실시간 이벤트처럼 적용해(완료 표시·칸 탭·자동 지우기) 화면 알림은 한 번만 울린다.
  void _applySnapshot(List<Session> sessions) {
    final ids = {for (final s in sessions) s.id};
    _batching = true;
    _batchDirty = false;
    _batchActivity = false;
    try {
      for (final s in sessions) {
        _applyLive(SessionUpserted(s));
      }
      for (final gone in board.sessions.where((s) => !ids.contains(s.id)).toList()) {
        pty.forgetSession(gone.id);
        _applyLive(SessionRemoved(gone.id));
      }
      pty.replaceAsking(board.sessions);
    } finally {
      _batching = false;
    }
    if (_batchActivity) _activity.ping();
    if (_batchDirty) _notify();
  }

  void _applyLive(BoardEvent e) {
    if (e is SessionRestarted) return _moveTab(e.oldTag, e.newTag);
    final before = e is SessionUpserted ? board.byId(e.session.id) : null;
    final prevStatus = e is SessionUpserted ? board.byKey(e.session.key)?.status : null;
    final activityOnly = e is SessionUpserted && before != null && onlyActivityChanged(before, e.session);
    // 이번 실행에서 끝난 owned 세션은 [이어서 하기] 목록에 들어간다 (DESIGN.md 9장 M6.3, 2026-12-02).
    final ownedEnded = switch (e) {
      SessionUpserted(:final session) =>
        session.isOwned && session.status.isFinished && !(prevStatus?.isFinished ?? false),
      // 보드에서 지우기(끝난 세션만 가능). id 교체 때 지워지는 묶이기 전 세션은 끝난 상태가 아니다.
      SessionRemoved(:final sessionId) => board.byId(sessionId)?.isFinishedOwned ?? false,
      _ => false,
    };
    // 지워진 세션의 닫은 탭 기억도 버린다. owned는 id 교체(removed → upserted)일 수 있으므로 교체 틈이
    // 지나도 돌아오지 않았을 때만 버린다(닫은 owned 탭이 새 id로 다시 붙지 않게).
    if (e case SessionRemoved(:final sessionId)) {
      if (board.byId(sessionId) case final gone? when _closedTabs.contains(gone.key)) {
        final key = gone.key;
        if (gone.isOwned && !_dismissing.contains(key)) {
          _closedSwapTimers[key]?.cancel();
          _closedSwapTimers[key] = Timer(ownedSwapGraceOverride, () {
            _closedSwapTimers.remove(key);
            if (board.byKey(key) == null) _closedTabs.remove(key);
          });
        } else {
          _closedTabs.remove(key);
        }
      }
    }
    // 칸 탭 세션의 마지막 모습: owned id 교체 틈에 탭을 남기고 대신 보여 준다.
    if (e case SessionRemoved(:final sessionId)) {
      if (board.byId(sessionId) case final gone? when gone.isOwned) {
        pty.setAsking(gone.key, false);
      }
      if (board.byId(sessionId) case final gone? when _layouts.values.any((l) => l.paneOf(gone.key) != null)) {
        _tabSeen[gone.key] = gone;
      }
    }
    final changed = board.apply(e);
    if (_movedFrom.isNotEmpty) _movedFrom.removeWhere((k) => board.byKey(k) == null);
    if (ownedEnded) _scheduleResumableReload();
    if (e is SessionUpserted) {
      if (diag.active) {
        if (prevStatus != e.session.status || before?.exitCode != e.session.exitCode ||
            before?.conversationEnded != e.session.conversationEnded) {
          final timeline = diag.current!.timeline;
          timeline.sessionChange(diag.elapsed.inMilliseconds, e.session, initial: _batching);
          diag.markCount.value = timeline.marks.length + timeline.expiredMarks;
        }
        if (prevStatus == null && e.session.isOwned) diag.note(Incident.launch);
        if (e.session.status.isFinished && !(prevStatus?.isFinished ?? false)) diag.note(Incident.exit);
      }
      _trackDone(prevStatus, e.session);
      // 권한·질문 메뉴에서 고르는 키는 입력칸 글로 치지 않는다(M6.2 [세션에 보내기]).
      if (e.session.isOwned && prevStatus?.isWaiting != e.session.status.isWaiting) {
        pty.setAsking(e.session.key, e.session.status.isWaiting);
      }
      _maybeOfferCleanup(prevStatus, e.session);
    }
    _maybeRefreshProjects();
    if (changed && !activityOnly) _syncLayouts();
    if (changed) {
      _checkAutoDismiss();
      if (activityOnly) {
        // 활동 글자만 바뀌었다: 그 글자를 그리는 곳([activity])만 깨운다. 전체 알림(펫·데스크톱 알림·안내 등
        // notifyListeners 구독자)은 상태가 바뀔 때만 필요하다(세션이 많으면 이벤트마다 O(N)으로 돌았다).
        if (_batching) {
          _batchActivity = true; // 스냅샷 끝에서 한 번만
        } else if (_holdLive) {
          _heldActivity = true;
        } else {
          _activity.ping();
        }
      } else {
        _notify();
      }
    }
  }

  /// `/ws`로 몰려온 이벤트(서버가 250ms마다 묶어 보낸다)의 화면 알림을 한 프레임([liveNotifyWindow]) 모았다가
  /// 한 번 울린다. 이벤트마다 울리면 세션 K개 변경에 가운데 영역·사이드바·펫·데스크톱 알림이 K번 돈다
  /// (렉 개선 2026-12-08). 소켓은 한 묶음도 여러 차례에 나눠 넘기므로 한 차례만 모아서는 모자랐다.
  /// 보드 내용은 바로 바뀌고 화면 알림만 최대 한 프레임 늦는다.
  static const liveNotifyWindow = Duration(milliseconds: 16);
  bool _holdLive = false;
  bool _heldAny = false;
  bool _heldShell = false;
  bool _heldContent = false;
  bool _heldActivity = false;
  Timer? _releaseTimer;

  void _holdLiveNotifies() {
    if (_holdLive) return;
    _holdLive = true;
    _releaseTimer = Timer(liveNotifyWindow, _releaseLiveNotifies);
  }

  void _releaseLiveNotifies() {
    _releaseTimer = null;
    _holdLive = false;
    final any = _heldAny;
    final shell = _heldShell;
    final content = _heldContent;
    final activity = _heldActivity;
    _heldAny = _heldShell = _heldContent = _heldActivity = false;
    if (_disposed) return;
    if (activity) _activity.ping();
    if (any) _notify(shell: shell, content: content);
  }

  bool _sendWs(Map<String, Object?> msg) {
    final ws = _socket;
    if (ws == null || ws.readyState != WebSocket.open) return false;
    try {
      ws.add(jsonEncode(msg));
      return true;
    } on Object {
      return false;
    }
  }

  // ---- 쓰기 동작 (DESIGN.md 9장 M5.2). 모두 사용자가 누른 버튼에서만 부른다. ----

  final _answering = <String>{};
  final _stopping = <String>{};
  final _dismissing = <String>{};

  /// 중지를 누른 세션(key). 끝난 상태가 되면 자동으로 지운다.
  final _autoDismiss = <String>{};

  /// 화면 위쪽 오류 배너. 응답 본문의 서버 오류 문구만 담는다.
  String? actionError;

  void clearActionError() {
    actionError = null;
    _notify();
  }

  bool isAnswering(Session s) {
    final id = s.answerableRequestId;
    return id != null && _answering.contains(id);
  }

  bool isStopping(Session s) => _stopping.contains(s.key);
  bool isDismissing(Session s) => _dismissing.contains(s.key);

  Future<String> checkCodex() async {
    final client = api;
    if (client == null) return 'unknown';
    try {
      final result = await client.codexReadiness();
      return identical(client, api) ? result : 'unknown';
    } on Object {
      return 'unknown';
    }
  }

  String codexStatusText(String state) => switch (state) {
    'ready' => L.codexReady,
    'missing' => L.newCodexMissing,
    'temp_home' => L.codexTemp,
    'updating' => L.codexUpdating,
    'login' => L.codexLogin,
    'hooks' || 'trust' => L.teamCodexHooks,
    _ => L.codexCheckFailed,
  };

  String _failure(Object e) => switch (e) {
    ApiException(serverMessage: final String code) when code.startsWith('codex_') => codexStatusText(code.substring(6)),
    _ when isWorktreeLocked(e) => L.worktreeLocked,
    ApiException() => e.toString(),
    _ => L.notConnected,
  };

  /// [허용] / [거부하기]. 요청 id마다 보내는 중에는 다시 보내지 않는다.
  /// 답할 수 없는 요청(request_id 없음)은 보내지 않는다. 자동으로 부르는 곳은 없다.
  Future<void> answerPermission(Session s, Decision decision, {String? message}) async {
    final requestId = s.answerableRequestId;
    if (requestId == null || _answering.contains(requestId)) return;
    final api = _api;
    if (api == null || _status != ConnectionStatus.open) {
      actionError = L.permFailed(L.notConnected);
      _notify();
      return;
    }
    _answering.add(requestId);
    actionError = null;
    _notify();
    try {
      await api.answerPermission(s.key, requestId, decision, message: message);
    } on Object catch (e) {
      actionError = e is ApiException && e.statusCode == HttpStatus.notFound ? L.permGone : L.permFailed(_failure(e));
    } finally {
      _answering.remove(requestId);
      _notify();
    }
  }

  /// owned 세션 중지. 끝난 상태가 되면 카드도 지운다. 중지 요청이 받아들여졌으면 true.
  /// 연결이 없거나 실패하면 [actionError]에 알리고 false. 이미 중지 중이면 false.
  Future<bool> stopSession(Session s) async {
    final key = s.key;
    final api = _api;
    if (_stopping.contains(key)) return false;
    if (api == null) {
      actionError = L.stopFailed(L.notConnected);
      _notify();
      return false;
    }
    _stopping.add(key);
    _autoDismiss.add(key);
    actionError = null;
    _notify();
    var ok = true;
    try {
      await api.stopSession(key);
    } on Object catch (e) {
      ok = false;
      _autoDismiss.remove(key);
      actionError = L.stopFailed(_failure(e));
    } finally {
      _stopping.remove(key);
      _notify();
    }
    _checkAutoDismiss();
    return ok;
  }

  /// 세션 이름을 바꾼다(탭 이름 바꾸기). null이나 빈 이름이면 자동 이름으로. 화면은 서버의
  /// `session.updated`로 바뀐다. 연결이 없거나 실패하면 [actionError]에 알리고 false.
  Future<bool> renameSession(Session s, String? name) async {
    final api = _api;
    if (api == null) {
      actionError = L.renameFailed(L.notConnected);
      _notify();
      return false;
    }
    actionError = null;
    try {
      await api.renameSession(s.key, name);
      return true;
    } on Object catch (e) {
      final code = e is ApiException ? e.serverMessage : null;
      actionError = L.renameFailed(switch (code) {
        'invalid_name' => L.teamMemberNameInvalid,
        'duplicate_name' => L.teamMemberNameDuplicate,
        _ => _failure(e),
      });
      _notify();
      return false;
    }
  }

  // ---- 세션 그룹. 사용자가 누른 메뉴·끌어 놓기에서만 부른다. ----

  /// 그룹 요청 하나. 실패하면 [actionError]에 알리고 false. 그룹 목록은 끝나면 다시 읽는다.
  Future<bool> _groupCall(Future<void> Function(PitwallApi api) call, {bool reload = true}) async {
    final api = _api;
    if (api == null) {
      actionError = L.groupFailed(L.notConnected);
      _notify();
      return false;
    }
    actionError = null;
    try {
      await call(api);
      if (reload) await _reloadProjects(api);
      return true;
    } on Object catch (e) {
      actionError = L.groupFailed(_failure(e));
      _notify();
      return false;
    }
  }

  /// 그룹을 만든다. [move]가 있으면 만든 뒤 그 세션을 바로 넣는다.
  Future<bool> createGroup(String projectId, String name, {Session? move}) => _groupCall((api) async {
    final group = await api.createGroup(projectId, name);
    if (move != null) await api.setSessionGroup(move.key, group.id);
  });

  Future<bool> renameGroup(String projectId, String groupId, String name) =>
      _groupCall((api) => api.renameGroup(projectId, groupId, name));

  /// 그룹 순서 옮기기. [position]은 옮긴 뒤 목록에서의 자리. 끝나면 프로젝트 목록을 다시 읽는다.
  Future<bool> moveGroup(String projectId, String groupId, int position) =>
      _groupCall((api) => api.moveGroup(projectId, groupId, position));

  /// 그룹 풀기. 세션은 멈추지 않고 서버의 `session.upserted`로 "그룹 없음"이 된다.
  Future<bool> deleteGroup(String projectId, String groupId) =>
      _groupCall((api) => api.deleteGroup(projectId, groupId));

  /// 세션을 그룹으로 옮긴다(null이면 "그룹 없음"). 같은 그룹이면 아무것도 보내지 않는다.
  Future<bool> moveToGroup(Session s, String? groupId) async {
    if (s.group == groupId) return true;
    return _groupCall((api) => api.setSessionGroup(s.key, groupId), reload: false);
  }

  // ---- 팀 (DESIGN.md 4.9). 사용자가 누른 버튼에서만 부른다. 실패하면 던진다(화면이 한 줄로 보인다). ----

  /// 팀 만들기. 응답을 바로 넣는다(같은 `team.upserted`가 뒤따라와도 그대로).
  Future<Team> createTeam(String projectId, String name, {Agent agent = Agent.claude}) async {
    final t = await _requireApi().createTeam(projectId, name, agent: agent);
    teams.apply(TeamUpserted(t));
    return t;
  }

  Future<Team> renameTeam(String teamId, String name) async {
    final t = await _requireApi().renameTeam(teamId, name);
    teams.apply(TeamUpserted(t));
    return t;
  }

  /// 팀 지우기. 세션은 그대로.
  Future<void> deleteTeam(String teamId) async {
    await _requireApi().deleteTeam(teamId);
    teams.apply(TeamRemoved(teamId));
  }

  /// 기존 owned 세션을 팀에 넣는다. 바뀐 세션은 `session.upserted`로 온다.
  Future<void> addTeamMember(String teamId, Session s) => _requireApi().addMember(teamId, s.key);

  Future<void> removeTeamMember(String teamId, Session s) => _requireApi().removeMember(teamId, s.key);

  Future<List<QueueEntry>> teamQueue(String id) => _requireApi().teamQueue(id);
  Future<void> cancelTeam(String id, QueueEntry item) => _requireApi().cancelTeam(id, item);
  Future<void> setDuty(String id, Session s, String duty) async {
    teams.apply(TeamUpserted(await _requireApi().setDuty(id, s.key, duty)));
  }

  Future<void> setMemberFace(String teamId, Session s, int face) async {
    teams.apply(TeamUpserted(await _requireApi().setMemberFace(teamId, s.key, face)));
  }

  /// 사용자 팀 메시지 보내기 ([to]가 null이면 전체). 응답을 바로 넣는다(같은 `team.message`가 뒤따라와도 그대로).
  Future<TeamMessage> sendTeamMessage(String teamId, List<String>? to, String text) async {
    final m = await _requireApi().sendTeamMessage(teamId, to, text);
    // POST보다 먼저 도착한 제출·취소 이벤트를 이전 상태로 되돌리지 않는다.
    if (!teams.messages(teamId).any((item) => item.id == m.id)) teams.apply(TeamMessageEvent(m));
    return m;
  }

  /// 멈춘 팀 이어가기. 풀림은 서버의 `team.upserted`로 온다.
  Future<void> resumeTeam(String teamId) => _requireApi().resumeTeam(teamId);

  /// 리더 계획 [시작]. [permission]은 새 Claude 세션과 같은 프로젝트 권한 모드다(화면이 [permissionFor]로 정한다).
  Future<void> startTeamPlan(String teamId, {ClaudePermission? permission}) async {
    teams.apply(TeamUpserted(await _requireApi().startPlan(teamId, permission: permission)));
  }

  /// 계획 [취소]. 바뀐 팀은 서버의 `team.upserted`로 온다.
  Future<void> cancelTeamPlan(String teamId) => _requireApi().cancelPlan(teamId);

  /// 리더 질문에 답한다. 답이 적힌 `ask` 메시지를 바로 넣는다.
  Future<void> answerTeamAsk(String teamId, int messageId, String text) async {
    teams.apply(TeamMessageEvent(await _requireApi().answerAsk(teamId, messageId, text)));
  }

  /// 끝난 세션을 보드에서 지운다. 카드는 서버의 `session.removed`로 사라진다.
  Future<void> dismissSession(Session s) async {
    final key = s.key;
    final api = _api;
    if (api == null || _dismissing.contains(key)) return;
    _dismissing.add(key);
    actionError = null;
    _notify();
    try {
      await api.dismissSession(key);
      // 다른 프로젝트로 옮겼더라도 삭제한 탭을 뺀다. removed가 올 때까지 새로 붙이지 않는다.
      final layout = split;
      _dropTab(key);
      if (board.byKey(key) == null) _closedTabs.remove(key);
      if (_focusKey == key) {
        layout == null ? closeSession() : _followLayout(layout);
      }
    } on Object catch (e) {
      actionError = L.dismissFailed(_failure(e));
    } finally {
      _dismissing.remove(key);
      _notify();
    }
  }

  /// 보드 "완료" 묶음의 [끝난 세션 지우기] (DESIGN.md 2026-12-01). 확인 창은 화면이 띄운다.
  /// 끝난 세션(`ended`/`failed`/`stopped`)만 하나씩 기존 `DELETE /api/sessions/:id`로 지운다(새 API 없음).
  /// 하나가 실패해도 나머지는 계속한다(오류 배너는 마지막 실패).
  Future<void> dismissFinished(Iterable<Session> list) async {
    for (final s in [...list.where((s) => s.status.isFinished)]) {
      await dismissSession(s);
    }
  }

  void _checkAutoDismiss() {
    for (final key in _autoDismiss.toList()) {
      final s = board.byKey(key);
      if (s != null && s.status.isFinished) {
        _autoDismiss.remove(key);
        unawaited(dismissSession(s));
      }
    }
  }

  /// 모르는 project_id가 보이면 프로젝트 목록을 다시 받는다. 같은 id로는 한 번만 묻는다.
  void _maybeRefreshProjects() {
    final api = _api;
    if (api == null || _refreshingProjects) return;
    final unknown = board.unknownProjectIds.difference(_askedProjectIds);
    if (unknown.isEmpty) return;
    _askedProjectIds.addAll(unknown);
    _refreshingProjects = true;
    final gen = _generation;
    api
        .projects()
        .then((list) {
          if (gen != _generation || _disposed) return;
          board.setProjects(list);
          _notify();
        }, onError: (Object _) {})
        .whenComplete(() => _refreshingProjects = false);
  }

  /// `/ws` 메시지 처리기. 진단 기록 중이면 메시지 하나를 처리하는 데 걸린 시간을 센다(멈춤 원인).
  static void Function(dynamic) _timedWs(void Function(dynamic) handle) => (data) {
    if (!diag.active) return handle(data);
    if (data is String) diag.current?.timeline.wsMessage(data);
    diag.measure(DiagWork.ws, () => handle(data), bytes: data is String ? data.length : 0);
  };

  void _onClosed(int gen) {
    if (gen != _generation || _disposed) return;
    _scheduleReconnect();
  }

  void _failed(int gen, DownReason reason, Object? error) {
    if (gen != _generation || _disposed) return;
    _downReason = reason;
    lastError = error?.runtimeType.toString();
    if (_everOpen) {
      // 토큰 거절은 서버가 살아 있다는 뜻이다.
      if (reason != DownReason.unauthorized) _failedReconnects++;
      _scheduleReconnect(serverGone: _failedReconnects >= serverGoneAfter);
    } else {
      _teardown();
      _setStatus(ConnectionStatus.serverDown);
    }
  }

  /// [serverGone]이면 serverDown으로 두고(서버를 띄우는 것은 [다시 시도]가 한다) 다시 연결은 계속한다.
  /// 사용자가 서버를 다시 켜면 그대로 붙는다.
  void _scheduleReconnect({bool serverGone = false}) {
    _generation++; // 진행 중이던 시도의 결과는 버린다.
    _teardown();
    _setStatus(serverGone ? ConnectionStatus.serverDown : ConnectionStatus.reconnecting);
    _timer?.cancel();
    _timer = Timer(_backoff(_attempt++), () => unawaited(_connect()));
  }

  void _teardown() {
    pty.disconnected();
    unawaited(_sub?.cancel());
    _sub = null;
    _decoder?.close();
    _decoder = null;
    unawaited(_socket?.close());
    _socket = null;
    _api?.close();
    _api = null;
    _refreshingProjects = false;
  }

  void _setStatus(ConnectionStatus s) {
    _status = s;
    _notify();
  }

  /// [shell]이 false면 사이드바·상단 바는, [content]도 false면 가운데 영역도 다시 빌드하지 않는다
  /// (활동 글자만 바뀐 세션 갱신, hook 상태).
  void _notify({bool shell = true, bool content = true}) {
    if (_disposed) return;
    _scheduleWakeVisible();
    if (_batching) {
      _batchDirty = true;
      return;
    }
    if (_holdLive) {
      _heldAny = true;
      _heldShell |= shell;
      _heldContent |= content;
      return;
    }
    diag.cause(DiagCause.board);
    if (shell) _shell.ping();
    if (content) _content.ping();
    notifyListeners();
  }

  final _shell = _Signal();
  final _content = _Signal();
  final _activity = _Signal();

  /// 가운데 영역(보드·크게 보기·대시보드)과 오른쪽 패널이 듣는 알림 (DESIGN.md M6.7).
  /// 활동 글자만 바뀐 세션 갱신에는 울리지 않는다. hook 상태처럼 [shell]이 울리지 않는 변화에도 울린다.
  Listenable get content => _content;

  /// 활동 글자만 바뀐 세션 갱신에만 울린다. 그 글자를 보이는 작은 위젯(카드 활동 줄 등)이
  /// `board.byKey`로 자기 세션을 다시 읽는다 (`LiveSession`).
  Listenable get activity => _activity;

  /// 사이드바·상단 바처럼 세션의 활동 글자를 보이지 않는 곳이 듣는 알림 (DESIGN.md M6.7).
  /// 세션 갱신 중 활동 글자(`current_activity`, `last_prompt`, `updated_at`)만 바뀐 것에는
  /// 울리지 않는다. 그 밖의 모든 변화에는 이 컨트롤러와 함께 울린다.
  Listenable get shell => _shell;

  // ---- 사이드바·새 세션·프로젝트 관리. 모두 사용자가 누른 버튼에서만 부른다. ----

  /// 서버 응답을 기다리는 새 세션. claude를 띄우는 데 몇 초~1분 걸리는 PC가 있어 탭 자리에 "시작 중"을 보인다.
  /// 기다리는 중에도 또 누르면 또 보낸다. [paneId]는 분할 새 칸에서 시작했을 때.
  final _starting = <({String projectId, int? paneId, Agent agent})>[];

  /// 사이드바 프로젝트 목록 아래 오류 (바로 시작·등록 해제 실패).
  String? sidebarError;

  void clearSidebarError() {
    sidebarError = null;
    _notify();
  }

  /// 이 프로젝트에서 시작 중인 세션의 에이전트(누른 순서).
  /// [paneId]를 주면 그 칸에 열릴 것만: 칸을 정하지 않았거나 그 칸이 없어졌으면 활성 칸.
  List<Agent> startingIn(String? projectId, {int? paneId}) {
    final layout = split;
    bool here(int? pane) =>
        paneId == null ||
        paneId == (pane != null && (layout?.paneIds.contains(pane) ?? false) ? pane : layout?.activeId);
    return [
      for (final s in _starting)
        if (s.projectId == projectId && here(s.paneId)) s.agent,
    ];
  }

  /// 화면에 보일 오류 문구: 서버 오류 본문, 아니면 "연결되어 있지 않습니다".
  String errorText(Object e) => _failure(e);

  PitwallApi _requireApi() {
    final api = _api;
    if (api == null || _status != ConnectionStatus.open) throw const NotConnectedException();
    return api;
  }

  /// 프로젝트 추가 후보. 실패하면 던진다 (추가 창이 오류를 보여 준다).
  Future<List<DiscoverCandidate>> discover() async => _requireApi().discover();

  /// 경로로 프로젝트 등록 후 목록을 다시 받는다. 실패하면 던진다 (추가 창이 서버 오류를 보여 준다).
  Future<void> addProject(String path) async {
    final api = _requireApi();
    await api.addProject(path);
    await _reloadProjects(api);
  }

  /// 등록 해제. 확인 창은 화면이 띄운다. 보던 필터면 전체로 돌린다. 실패는 [sidebarError].
  Future<void> removeProject(ProjectSummary p) async {
    sidebarError = null;
    try {
      final api = _requireApi();
      await api.removeProject(p.id);
      await setReview(p.id,null);
      if (_filter case ProjectFilter(:final projectId) when projectId == p.id) _filter = const AllFilter();
      if (_projectHome == p.id) _projectHome = null;
      _forgetLayout(p.id);
      await _reloadProjects(api);
      unawaited(_loadResumable());
    } on Object catch (e) {
      sidebarError = L.projectsRemoveFailed(_failure(e));
    }
    _notify();
  }

  // ---- 세션 복원 ----

  var _resumable = const <Resumable>[];
  final _resuming = <String>{};

  /// 이어서 할 수 있는(끊긴) 세션. [기록] 탭 맨 위에 보인다.
  /// 서버에 붙을 때와 이어서 하기·지우기·등록 해제·[새로고침] 뒤에 다시 받는다.
  List<Resumable> get resumable => _resumable;

  List<Resumable> resumableFor(String projectId) => [
    for (final r in _resumable)
      if (r.projectId == projectId) r,
  ];

  bool isResuming(String sessionId) => _resuming.contains(sessionId);

  Timer? _resumableReload;
  int _resumableEpoch = 0;

  void _removeResumable(String id) {
    // 실행 전에 읽기 시작한 목록이 늦게 도착해 잠든 탭을 되살리지 못하게 한다.
    _resumableEpoch++;
    _resumable = [for (final r in _resumable) if (r.sessionId != id) r];
  }

  /// owned 세션이 끝나거나 지워지면 잠깐 뒤 한 번 다시 받는다. 서버가 기록을 쓸 틈을 두고, 몰리면 한 번으로 묶는다.
  void _scheduleResumableReload() {
    _resumableReload?.cancel();
    _resumableReload = Timer(const Duration(milliseconds: 600), () => unawaited(_loadResumable()));
  }

  /// 목록 받기. 실패해도 오류를 띄우지 않고 빈 목록으로 둔다(복원은 부가 기능).
  Future<void> _loadResumable() async {
    final api = _api;
    if (api == null) return;
    final epoch = ++_resumableEpoch;
    List<Resumable> list;
    try {
      list = await api.resumable();
    } on Object {
      list = const [];
    }
    if (_disposed || !identical(api, _api) || epoch != _resumableEpoch) return;
    _resumable = list;
    _resumableReady = true;
    _syncLayouts();
    _restoreLastView();
    _notify();
  }

  /// [기록] 탭 [새로고침]: 끊긴 세션 목록도 다시 받는다.
  Future<void> reloadResumable() => _loadResumable();

  /// [이어서]: 같은 폴더에서 `claude --resume`. 성공하면 크게 보기하고 null, 실패하면 한 줄 오류 문구.
  /// 보내는 중 다시 부르면 아무 일 없이 null. 던지지 않는다.
  Future<String?> resumeSession(Resumable r) async {
    if (_resuming.contains(r.sessionId)) return null;
    // 분할 배치에 잠든 탭으로 있으면 그 자리에서 깨운다.
    if (r.tag case final tag?
        when sleeping(tag)?.sessionId == r.sessionId && _layouts[r.projectId]?.paneOf(tag) != null) {
      _wakeErrors.remove(tag);
      _openSession(_sleepingSession(r));
      return null;
    }
    _resuming.add(r.sessionId);
    _notify();
    String? error;
    try {
      await _openRestored(r.sessionId, () => _requireApi().resumeSession(r.sessionId), tab: r.tag);
    } on Object catch (e) {
      error = L.resumeFailed(_failure(e));
    } finally {
      _resuming.remove(r.sessionId);
      _notify();
    }
    unawaited(_loadResumable());
    return error;
  }

  final _resumeErrors = <String, String>{};

  bool canRestartEnded(Session s) =>
      s.isOwned && s.status.isFinished && s.projectId != null && board.projectName(s.projectId) != null;

  /// 대화 ID가 연결되기 전에는 특정 대화를 바로 열 수 없다.
  bool canResumeEnded(Session s) => canRestartEnded(s) && s.id != s.key;

  /// 같은 에이전트와 작업 폴더로 열고, 성공한 뒤에만 이전 탭을 접는다.
  Future<void> restartEnded(Session s, {bool pickConversation = false}) async {
    if (!canRestartEnded(s) || !_resuming.add(s.id)) return;
    final project = board.projects.firstWhere((p) => p.id == s.projectId);
    final main = pathKey(s.workspace) == pathKey(project.path);
    _resumeErrors.remove(s.id);
    actionError = null;
    _notify();
    try {
      await createSession(
        CreateSessionRequest(
          projectId: project.id,
          agent: s.agent,
          location: main ? LaunchLocation.mainFolder : LaunchLocation.existingWorktree,
          worktree: main ? null : s.workspace,
          resume: pickConversation,
        ),
        intoPane: split?.paneOf(s.key),
      );
      if (board.byKey(s.key) != null) hideTab(s.key);
    } on Object catch (e) {
      _reportFor(s, _resumeErrors, L.quickStartFailed(project.name, _failure(e)));
    } finally {
      _resuming.remove(s.id);
      _notify();
    }
  }

  /// 마지막 [resumeEnded] 실패 문구. 다시 누르면 지운다.
  String? resumeError(String sessionId) => _resumeErrors[sessionId];

  /// 끝난 owned 세션 [이어서]: 같은 폴더에서 `claude --resume <id>`를 띄워 있던 칸에 연다.
  /// 옛 탭은 새 세션이 뜬 뒤 서버가 뺀다. 실패하면 [resumeError], 크게 보고 있지 않으면 [actionError]. 던지지 않는다.
  Future<void> resumeEnded(Session s) async {
    final id = s.id;
    if (!_resuming.add(id)) return;
    _resumeErrors.remove(id);
    actionError = null;
    _notify();
    try {
      await _openRestored(id, () => _requireApi().resumeHistory(id, s.workspace), tab: s.key);
    } on ApiException catch (e) {
      final text = e.statusCode == HttpStatus.notFound ? L.resumeNoConversation : L.resumeFailed(_failure(e));
      _reportFor(s, _resumeErrors, text);
    } on Object catch (e) {
      _reportFor(s, _resumeErrors, L.resumeFailed(_failure(e)));
    } finally {
      _resuming.remove(id);
      _notify();
    }
    unawaited(_loadResumable());
  }

  /// 그 세션을 크게 보고 있으면 [errors](그 화면)에, 보드 목록에서 눌렀으면 화면 위 배너에 알린다.
  void _reportFor(Session s, Map<String, String> errors, String text) {
    if (_focusKey == s.key) {
      errors[s.id] = text;
    } else {
      actionError = text;
    }
  }

  /// 세션 기록 (DESIGN.md M6.3-2). 연결이 없으면 [StateError]. 테스트는 바꿔 끼운다.
  Future<List<HistoryEntry>> fetchHistory({String? projectId, String? path}) {
    final api = _api;
    if (api == null) return Future.error(StateError('not connected'));
    return api.history(projectId: projectId, path: path);
  }

  /// 기록에서 [이어서 하기]: 그 폴더에서 `claude --resume <id>`. 성공하면 크게 보기하고 null,
  /// 실패하면 한 줄 오류 문구. 던지지 않는다.
  Future<String?> resumeFromHistory(HistoryEntry e) async {
    if (!_resuming.add(e.sessionId)) return null;
    _notify();
    try {
      await _openRestored(e.sessionId, () => _requireApi().resumeHistory(e.sessionId, e.cwd));
      return null;
    } on Object catch (err) {
      return L.resumeFailed(_failure(err));
    } finally {
      _resuming.remove(e.sessionId);
      _notify();
      unawaited(_loadResumable());
    }
  }

  /// [지우기]: 목록과 `sessions.json`에서만 지운다. 404면 이미 없는 것으로 보고 조용히 뺀다.
  /// 실패하면 한 줄 오류 문구, 아니면 null. 던지지 않는다.
  Future<String?> forgetResumable(Resumable r) async {
    String? error;
    try {
      await _requireApi().forgetResumable(r.sessionId);
    } on ApiException catch (e) {
      if (e.statusCode != HttpStatus.notFound) error = L.resumeFailed(_failure(e));
    } on Object catch (e) {
      error = L.resumeFailed(_failure(e));
    }
    if (error == null) {
      _removeResumable(r.sessionId);
    }
    _notify();
    unawaited(_loadResumable());
    return error;
  }

  /// 새 세션 요청. 테스트는 바꿔 끼운다.
  Future<({Session session, int includeSkipped})> requestSession(CreateSessionRequest req) =>
      _requireApi().createSessionResult(req);

  /// 새 세션. 성공하면 보드에 넣고 크게 보기를 연다(팀원은 열지 않는다). 실패하면 던진다 (새 세션 창이 오류를 보여 준다).
  /// [intoPane]: 분할 새 칸에서 시작했으면 그 칸 id. 만든 세션이 그 칸에 열린다 ([openInPane]).
  Future<Session> createSession(CreateSessionRequest req, {int? intoPane}) async {
    final navigation = _navigationEpoch;
    var skipped = 0;
    // 팀원은 탭을 만들지 않는다.
    final starting = req.team != null ? null : (projectId: req.projectId, paneId: intoPane, agent: req.agent);
    if (starting != null) {
      _starting.add(starting);
      _notify();
    }
    final Session s;
    try {
      s = await _launched(() async {
        final r = await requestSession(reviewedRequest(req));
        skipped = r.includeSkipped;
        return r.session;
      });
    } finally {
      if (starting != null) {
        _starting.remove(starting);
        _notify();
      }
    }
    // 새 worktree에 `.env` 같은 파일을 다 옮기지 못했다(DESIGN.md 4.6). 세션은 그대로 뜬다. 다른 오류는 덮지 않는다.
    if (skipped > 0) sidebarError ??= L.includeSkipped(skipped);
    if (req.team != null && s.team == req.team) {
      _memberCreated(s);
    } else {
      _sessionCreated(s, intoPane, navigation);
    }
    return s;
  }

  /// 세션을 띄우는 요청(새 세션, 이어서, 가져오기). 진단 기록 중이면 응답·첫 출력·첫 hook까지 잰다
  /// ([DiagRecorder.launchBegin]).
  Future<Session> _launched(Future<Session> Function() call) async {
    final launch = diag.launchBegin();
    final Session s;
    try {
      s = await call();
    } on Object {
      diag.launchEnd(launch, null);
      rethrow;
    }
    final origin = s.origin;
    diag.launchEnd(launch, origin is OwnedOrigin ? origin.tag : null);
    return s;
  }

  /// 한 번 누르기 시작(탭 줄 [+], 프로젝트 빈 화면 [바로 시작])의 요청 (DESIGN.md 2026-12-08):
  /// 메인 폴더, 첫 지시 없음: 세션 이름은 서버가 서킷 이름으로 짓는다. 새 worktree는 새 세션 창에서 고른다.
  /// [agent]는 [+] 목록에서 고른 것 (DESIGN.md 4.8).
  CreateSessionRequest quickRequest(String projectId, {Agent agent = Agent.claude}) =>
      CreateSessionRequest(projectId: projectId, location: LaunchLocation.mainFolder, agent: agent);

  /// [바로 시작]. 누를 때마다 하나씩 보낸다(앞 세션을 기다리지 않는다). 실패는 [sidebarError].
  Future<void> quickStart(ProjectSummary p, {Agent agent = Agent.claude}) =>
      _quickStart(p, () => quickRequest(p.id, agent: agent));

  /// 분할 칸 [+]: [quickStart]와 같고, 만든 세션은 그 칸에 들어간다.
  Future<void> quickStartInPane(ProjectSummary p, int paneId, {Agent agent = Agent.claude}) =>
      _quickStart(p, () => quickRequest(p.id, agent: agent), intoPane: paneId);

  /// [⋯] "이전 대화 열기": 메인 폴더에서 `claude --resume`(대화 고르기). orca·herdr 등에서 쓰던 대화를 연다
  /// (DESIGN.md M6.3 "이전 대화 열기").
  /// [intoPane]: 탭 줄 [v]에서 골랐으면 그 칸에 연다.
  Future<void> openPastConversation(ProjectSummary p, {int? intoPane}) => _quickStart(
    p,
    () => CreateSessionRequest(projectId: p.id, location: LaunchLocation.mainFolder, resume: true, agent: lastAgent),
    intoPane: intoPane,
  );

  Future<void> _quickStart(
    ProjectSummary p,
    CreateSessionRequest Function() request, {
    int? intoPane,
    void Function(Session)? onCreated,
  }) async {
    // 팀원은 늘 Claude Code라 사용자가 고른 것이 아니다.
    if (request().team == null) rememberAgent(request().agent);
    sidebarError = null;
    _notify();
    try {
      final s = await createSession(request(), intoPane: intoPane);
      onCreated?.call(s);
    } on Object catch (e) {
      sidebarError = L.quickStartFailed(p.name, _failure(e));
    } finally {
      _notify();
    }
  }

  /// 새 세션 창의 [시작]: 창은 바로 닫히고 여기서 응답을 기다린다. 실패는 [sidebarError].
  /// [onCreated]: 만든 세션을 받는다(팀 [+ 팀원]이 팀에 들어갔는지 본다).
  Future<void> startInBackground(
    ProjectSummary p,
    CreateSessionRequest req, {
    int? intoPane,
    void Function(Session)? onCreated,
  }) => _quickStart(p, () => req, intoPane: intoPane, onCreated: onCreated);

  /// 새 세션 창의 기존 worktree 목록 (메인 폴더와 bare 제외). 실패하면 던진다.
  Future<List<WorktreeEntry>> worktrees(ProjectSummary p) async =>
      parseLaunchWorktrees(await _requireApi().gitSummary(p.id), p.path);

  Future<void> _reloadProjects(PitwallApi api) async {
    final list = await api.projects();
    if (_disposed) return;
    board.setProjects(list);
    _notify();
  }

  Future<void> _openRestored(String id, Future<Session> Function() launch, {String? tab}) async {
    final navigation = _navigationEpoch;
    final created = await _launched(launch);
    _removeResumable(id);
    _sessionCreated(created, tab == null ? null : split?.paneOf(tab), navigation);
  }

  /// 새 세션은 `/ws`로도 오지만 응답을 바로 넣어 곧장 크게 보기를 연다. 응답보다 첫 hook(id 변경)이
  /// 먼저 왔으면 옛 id로 다시 넣지 않는다 (카드 중복 방지, web `sessionCreated`와 같다).
  void _sessionCreated(Session s, int? intoPane, int navigation) {
    if (_disposed) return;
    pty.noteSession(s);
    if (board.byKey(s.key) == null) board.apply(SessionUpserted(s));
    if (navigation != _navigationEpoch) {
      _unseenNew
        ..removeWhere((k) => board.byKey(k) == null)
        ..add(s.key);
      _syncLayouts();
      _notify();
      return;
    }
    intoPane == null ? openSession(s) : openInPane(intoPane, s);
  }

  /// 새 팀원: 보고 있던 화면(팀 채널)을 그대로 두고 탭도 만들지 않는다. 터미널은 [peekMember]로 본다.
  void _memberCreated(Session s) {
    pty.noteSession(s);
    // `/ws`가 응답보다 먼저 와서 이미 탭이 생겼을 수 있다.
    if (_focusKey != s.key) _dropTab(s.key);
    if (board.byKey(s.key) == null) board.apply(SessionUpserted(s));
    _syncLayouts();
    _notify();
  }

  // ---- 잠든 탭 (DESIGN.md M6.3). 서버가 다시 켜져도 배치에 남은 끊긴 탭. 칸에 보일 때만 깨운다. ----

  /// 연결 뒤 이어서 하기 목록을 받았다(실패해도). 연결할 때 거짓이 되고, 그동안은 보드에 없는 탭을 지우지 않는다.
  var _resumableReady = true;

  /// 깨우는 중인 탭 key → 목록 항목. 서버가 그동안 목록에서 빼도 탭을 남긴다.
  final _waking = <String, Resumable>{};
  final _wakeErrors = <String, String>{};
  var _wakeScheduled = false;
  var _lastViewRestored = false;

  /// 보드에 없는 탭을 남길지: 목록이 아직 안 왔거나 잠든 탭.
  bool _keepsTab(String key) =>
      board.byKey(key) != null || (!_dismissing.contains(key) && (!_resumableReady || sleeping(key) != null));

  /// 이 key가 잠든 탭이면 그 이어서 하기 항목.
  Resumable? sleeping(String key) {
    if (board.byKey(key) != null) return null;
    if (_waking[key] case final r?) return r;
    for (final r in _resumable) {
      if (r.tag == key) return r;
    }
    return null;
  }

  bool isSleeping(String key) => sleeping(key) != null;
  bool isWaking(String key) => _waking.containsKey(key);

  /// 마지막 깨우기 실패 문구. [retryWake]나 탭 닫기로 지운다.
  String? wakeError(String key) => _wakeErrors[key];

  void retryWake(String key) {
    if (_wakeErrors.remove(key) == null) return;
    _notify();
  }

  /// 잠든 탭의 화면용 세션. 서버에는 없다(끝난 owned처럼 보이고 입력을 받지 않는다).
  Session _sleepingSession(Resumable r) => Session(
    id: r.sessionId,
    projectId: r.projectId,
    workspace: r.workspace,
    branch: r.branch,
    origin: OwnedOrigin(r.tag!),
    status: Status.stopped,
    currentActivity: null,
    lastPrompt: null,
    pending: null,
    startedAt: r.startedAt,
    updatedAt: r.lastAt,
    customName: r.label,
    agent: r.agent,
  );

  /// 화면이 바뀐 뒤 한 번: 보이는 칸의 잠든 탭을 깨운다.
  void _scheduleWakeVisible() {
    if (_wakeScheduled || (_resumable.isEmpty && _waking.isEmpty)) return;
    _wakeScheduled = true;
    scheduleMicrotask(() {
      _wakeScheduled = false;
      if (!_disposed) _wakeVisible();
    });
  }

  void _wakeVisible() {
    final layout = split;
    if (layout == null || !_resumableReady || _view != AppView.board || _status != ConnectionStatus.open) return;
    for (final key in layout.visibleKeys) {
      if (_dismissing.contains(key) || _closedTabs.contains(key)) continue;
      if (!_waking.containsKey(key) && !_wakeErrors.containsKey(key)) {
        if (sleeping(key) case final r?) unawaited(_wake(key, r));
      }
    }
  }

  /// 같은 폴더에서 이어서 띄우고, 성공하면 그 탭 자리에 새 세션을 넣는다. 던지지 않는다.
  Future<void> _wake(String key, Resumable r) async {
    if (!_resuming.add(r.sessionId)) return;
    _waking[key] = r;
    _notify();
    try {
      final created = await _launched(() => _requireApi().resumeSession(r.sessionId));
      if (_disposed) return;
      pty.noteSession(created);
      if (board.byKey(created.key) == null) board.apply(SessionUpserted(created));
      _removeResumable(r.sessionId);
      _tabSeen.remove(key);
      // 응답 전에 닫았다면 새 태그로도 닫힌 채로 둔다. 먼저 온 /ws가 만든 탭도 뺀다.
      if (_closedTabs.remove(key)) {
        if (_focusKey != created.key) _dropTab(created.key);
        return;
      }
      _tabSeen[created.key] = created;
      for (final layout in _layouts.values) {
        layout.replaceKey(key, created.key);
      }
      if (_focusKey == key) _focus(created);
    } on ApiException catch (e) {
      _wakeErrors[key] = e.statusCode == HttpStatus.notFound ? L.resumeNoConversation : L.resumeFailed(_failure(e));
    } on Object catch (e) {
      _wakeErrors[key] = L.resumeFailed(_failure(e));
    } finally {
      _waking.remove(key);
      _resuming.remove(r.sessionId);
      _notify();
    }
  }

  /// 새 버전 적용으로 다시 뜬 세션: 옛 tag의 탭·포커스를 새 tag로 옮긴다([_wake]와 같은 모양).
  /// 옛 세션 removed가 먼저 와도 교체 틈 안이면 탭이 아직 칸에 있어 그대로 옮겨진다.
  /// 새 tag로 옮겨 간 옛 tag. 옛 세션이 보드에서 지워질 때까지 칸에 다시 붙이지 않는다.
  final _movedFrom = <String>{};

  void _moveTab(String from, String to) {
    if (from == to) return;
    _swapTimers.remove(from)?.cancel();
    _closedSwapTimers.remove(from)?.cancel();
    _cleanupWaits.remove(from)?.cancel(); // 다시 뜬 세션의 worktree는 그대로 쓴다
    // 옮기기 전에 이미 뜬 정리 안내는 거둔다. 새 세션이 끝날 때 다시 묻는다.
    if (_cleanupOffer case final o?) {
      final key = pathKey(o.path);
      final moved = [board.byKey(from) ?? _tabSeen[from], board.byKey(to)];
      if (moved.any((x) => x != null && pathKey(x.workspace) == key)) {
        _cleanupOffer = null;
        _cleanupAsked.remove(key);
      }
    }
    _tabSeen.remove(from);
    if (_diffReviews.remove(from) case final r?) {
      _diffReviews[to] = r;
      reviewsChanged.value++;
    }
    if (_closedTabs.remove(from)) {
      if (_focusKey != to) _dropTab(to);
      _notify(); // 거둔 정리 안내를 바로 내린다
      return;
    }
    final created = board.byKey(to);
    if (created != null) _tabSeen[to] = created;
    if (board.byKey(from) != null) _movedFrom.add(from); // 옛 세션이 지워질 때까지 칸에 다시 붙지 않게
    for (final layout in _layouts.values) {
      layout.replaceKey(from, to);
    }
    if (_focusKey == from && created != null) {
      final prev = _previousKey;
      _focus(created);
      _previousKey = prev == to ? null : prev; // 옛 tag로 덮인 이전 세션을 되돌린다
    }
    _notify();
  }

  /// 크게 보기 프로젝트를 기억한다(앱을 다시 켜면 그 배치로 연다). 바뀔 때만 쓴다.
  void _rememberFocusProject(String? key) {
    final store = splitStore;
    if (store == null) return;
    if (!_lastViewRestored) {
      _rememberedProject = store.loadLastFocusProject();
      _lastViewRestored = true;
    }
    if (key == _rememberedProject) return;
    _rememberedProject = key;
    unawaited(store.saveLastFocusProject(key));
  }

  /// 마지막으로 저장한 값. 처음에는 파일 값([_restoreLastView]가 읽는다).
  String? _rememberedProject;

  /// 앱을 켠 뒤 첫 목록에서 한 번: 마지막 크게 보기 프로젝트 배치를 연다(보이는 칸은 [_wakeVisible]이 깨운다).
  void _restoreLastView() {
    if (_lastViewRestored) return;
    _lastViewRestored = true;
    final key = splitStore?.loadLastFocusProject();
    _rememberedProject = key;
    if (key == null || _focusKey != null || _teamChannel != null) return;
    final projectId = key == SplitLayoutsStore.unsortedKey ? null : key;
    if (projectId != null && board.projectName(projectId) == null) return;
    final active = _layoutFor(projectId).activeKey;
    final s = active == null ? null : tabSession(active);
    if (s != null) _openSession(s);
  }

  /// 위젯 테스트용: 이어서 할 세션 목록을 바꿔 끼운다.
  @visibleForTesting
  void debugSetResumable(List<Resumable> list) {
    _resumable = list;
    _notify();
  }

  /// 위젯 테스트용: 네트워크 없이 상태를 바꾸고 화면을 갱신한다.
  @visibleForTesting
  void debugSet({ConnectionStatus? status, DownReason? reason}) {
    if (status == ConnectionStatus.open && _status != ConnectionStatus.open) _connectionEpoch++;
    if (status != null) _status = status;
    if (reason != null) _downReason = reason;
    // 테스트가 board를 직접 바꿨으면 배치도 맞춘다 (실제로는 [_applyLive]가 한다).
    _syncLayouts();
    _notify();
  }

  @override
  void dispose() {
    _disposed = true;
    review.dispose();
    reviewsChanged.dispose();
    _releaseTimer?.cancel();
    _resumableReload?.cancel();
    if (_saveTimer?.isActive ?? false) _saveLayouts();
    _saveTimer?.cancel();
    for (final t in [..._swapTimers.values, ..._closedSwapTimers.values, ..._cleanupWaits.values]) {
      t.cancel();
    }
    _generation++;
    _timer?.cancel();
    _teardown();
    pty.dispose();
    memory.dispose();
    jira.dispose();
    teams.dispose();
    _shell.dispose();
    _content.dispose();
    _activity.dispose();
    super.dispose();
  }
}

class _Signal extends ChangeNotifier {
  void ping() => notifyListeners();
}
