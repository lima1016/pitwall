// Jira 화면 (DESIGN.md M6.5-J1·J2·J3). 사이드바 맨 위 화면 메뉴의 [Jira]로 연다. 왼쪽 메뉴(jira/jira_nav.dart)는
// 앱 사이드바 자리에 들어가고(8.1 "사이드바" 화면 메뉴), 여기는 가운데(jira/jira_list.dart·jira_notices_pane.dart 등) |
// 오른쪽(jira/jira_detail.dart) 두 칸이다. 상태는 state/jira_screen.dart.

import 'dart:io';

import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:material_ui/material_ui.dart';

import '../api/jira_types.dart';
import '../i18n/strings.dart';
import '../state/jira_notices.dart';
import '../state/jira_query.dart' show andJql, teamPersonCondition;
import '../state/jira_screen.dart';
import '../state/jira_workspace.dart';
import '../theme/tokens.dart';
import 'common.dart' show RunSpinner;
import 'jira/jira_common.dart';
import 'jira/jira_detail.dart';
import 'jira/jira_list.dart';
import 'jira/jira_my_work.dart';
import 'jira/jira_nav.dart';
import 'jira/jira_notices_pane.dart';
import 'jira/jira_session_chip.dart';
import 'jira/jira_team.dart';
import 'title_bar.dart' show WindowDragArea;
import 'top_bar.dart' show WindowStripScope, WindowStripTrailing;

/// Jira 브랜드 파랑 (아이콘·키 글자).
const jiraBlue = Color(0xFF2684FF);

/// 브라우저로 연다. http(s) 주소만. 테스트는 바꿔 끼운다.
Future<void> Function(String url) openInBrowser = _systemOpen;

Future<void> _systemOpen(String url) async {
  final u = Uri.tryParse(url);
  if (u == null || !(u.isScheme('https') || u.isScheme('http'))) return;
  if (Platform.isMacOS) {
    await Process.start('/usr/bin/open', [u.toString()], mode: ProcessStartMode.detached);
    return;
  }
  if (!Platform.isWindows) return;
  await Process.start('rundll32', ['url.dll,FileProtocolHandler', u.toString()], mode: ProcessStartMode.detached);
}

/// Jira 화면 상태([JiraScreen])를 Jira 화면이 열려 있는 동안만 둔다 (spec §5.9: 열 때 만들고 닫을 때 버린다).
/// [create]가 있으면 만들고(이미 있으면 그대로), null이 되면 버린다. 사이드바(Jira 메뉴)와 가운데([JiraView])가
/// [builder]로 같은 상태를 받는다. 위젯 구조는 열고 닫아도 같아서 사이드바·가운데 상태는 남는다.
/// [api]는 [create]가 쓰는 클라이언트: 서버에 다시 붙어 새 클라이언트가 오면 상태를 다시 만든다
/// (닫힌 옛 클라이언트를 계속 쓰지 않게). 다시 붙는 중(null)에는 보던 상태를 그대로 둔다.
class JiraScreenScope extends StatefulWidget {
  const JiraScreenScope({super.key, required this.create, required this.builder, this.api});
  final JiraScreen Function()? create;
  final Widget Function(BuildContext context, JiraScreen? screen) builder;
  final JiraWorkspaceApi? api;

  @override
  State<JiraScreenScope> createState() => _JiraScreenScopeState();
}

class _JiraScreenScopeState extends State<JiraScreenScope> {
  JiraScreen? _screen;

  /// [_screen]을 만들 때의 [JiraScreenScope.api].
  JiraWorkspaceApi? _api;

  @override
  void initState() {
    super.initState();
    _screen = widget.create?.call();
    _api = widget.api;
  }

  @override
  void didUpdateWidget(JiraScreenScope old) {
    super.didUpdateWidget(old);
    final create = widget.create;
    final api = widget.api;
    if (create == null) {
      _drop();
    } else if (_screen != null && api != null && !identical(api, _api)) {
      _drop();
      _screen = create();
      _api = api;
    } else if (_screen == null) {
      _screen = create();
      _api = api;
    }
  }

  void _drop() {
    final gone = _screen;
    _screen = null;
    // 이번 프레임에 Jira 화면 위젯들이 듣기를 멈춘 뒤 버린다.
    if (gone != null) WidgetsBinding.instance.addPostFrameCallback((_) => gone.dispose());
  }

  @override
  void dispose() {
    _screen?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _screen);
}

/// 사이드바 자리의 Jira 메뉴 (spec jira-easy §2.6 "사이드바 하나"). [header]는 맨 위 화면 메뉴.
/// 사이트를 아직 모르면 [header]만.
class JiraScreenNav extends StatelessWidget {
  const JiraScreenNav({super.key, required this.screen, this.header = const []});
  final JiraScreen screen;
  final List<Widget> header;

  @override
  Widget build(BuildContext context) {
    final ws = screen.ws;
    if (ws == null) return ListView(padding: JiraNavPane.padding, children: header);
    return ListenableBuilder(
      listenable: Listenable.merge([screen, ws]),
      builder: (context, _) {
        if (ws.site == null) return ListView(padding: JiraNavPane.padding, children: header);
        final team = screen.team;
        return JiraNavPane(
          ws: ws,
          notices: screen.jira,
          header: header,
          team: team,
          onTeam: screen.openTeam,
          onPickBoards: team == null ? null : () => showTeamBoardPicker(context, team),
        );
      },
    );
  }
}

/// 가운데 Jira 화면 (M6.5-J2 작업 공간, J3 사이드바 하나): 가운데(목록·내 할 일·팀 현황·알림) | 오른쪽(상세).
/// 왼쪽 메뉴는 사이드바 자리에 있다([JiraScreenNav]). 상태는 [screen]이 가진다. 서버에 붙어 있지 않으면 알림 목록만.
/// 가운데 칸의 머리 줄은 오른쪽 칸 위까지 가고 창 맨 위 줄을 겸한다(창 버튼은 그 끝, 셸은 창 버튼 줄을 두지 않는다).
/// 오른쪽 칸은 머리 줄 아래부터 (2026-12-05 사용자 결정).
class JiraView extends StatefulWidget {
  const JiraView({super.key, required this.screen, this.sessions, this.onStartWorktree, this.onOpenAccounts});
  final JiraScreen screen;

  /// pitwall 세션 목록 (세션 칩, J3). 없으면 칩을 그리지 않는다.
  final JiraSessionSource? sessions;
  final void Function(JiraIssueDetail detail)? onStartWorktree;
  final VoidCallback? onOpenAccounts;

  @override
  State<JiraView> createState() => _JiraViewState();
}

class _JiraViewState extends State<JiraView> {
  /// 가운데 칸 종류가 바뀌어도(오른쪽 칸이 다른 머리 줄 아래로 옮겨도) 상세 칸 상태(쓰던 댓글)를 지킨다.
  final _sideKey = GlobalKey();

  /// 끄는 동안의 상세 칸 폭. 이 칸만 다시 그리고, 놓을 때 한 번 [JiraWorkspaceController.setDetailWidth]·저장.
  final _dragWidth = ValueNotifier<double?>(null);
  double _dragStartWidth = 0, _dragStartX = 0;

  /// 이번 빌드의 상세 칸 폭과 최대 폭 (끌기 시작에 쓴다).
  double _shownWidth = 0, _room = JiraWorkspaceController.detailMax;

  JiraScreen get screen => widget.screen;

  @override
  void dispose() {
    _dragWidth.dispose();
    super.dispose();
  }

  void _dragStart(double x) {
    _dragStartX = x;
    _dragStartWidth = _shownWidth;
    _dragWidth.value = _shownWidth;
  }

  /// 커서를 따라간다: 시작 폭 + 시작점에서 움직인 거리 (범위 밖으로 갔다 와도 가장자리가 커서 밑에 있다).
  void _dragUpdate(double x) {
    _dragWidth.value = (_dragStartWidth + (_dragStartX - x)).clamp(JiraWorkspaceController.detailMin, _room).toDouble();
  }

  void _dragEnd() {
    final w = _dragWidth.value;
    if (w == null) return;
    final ws = screen.ws;
    if (ws != null) {
      ws.setDetailWidth(w);
      ws.saveDetailWidth();
    }
    _dragWidth.value = null;
  }

  @override
  Widget build(BuildContext context) {
    // 셸 안이면 창 줄을 겸한다. 테스트처럼 셸 밖이면 없다.
    final scope = WindowStripScope.maybeOf(context);
    Widget? trailing() => WindowStripTrailing.of(scope, height: jiraTopRowHeight, builder: (_, t) => t);
    final ws = screen.ws;
    if (ws == null) return _windowRowAbove(scope, trailing(), _NoticesOnly(jira: screen.jira));
    final p = context.pal;
    final onStart = widget.onStartWorktree;
    return ListenableBuilder(
      listenable: Listenable.merge([screen, ws]),
      builder: (context, _) {
        if (ws.site == null) {
          return _windowRowAbove(
            scope,
            trailing(),
            Container(
              color: p.mainFill,
              alignment: Alignment.center,
              child: ws.loadingSites
                  ? const RunSpinner(size: 18)
                  : Text(L.jiraNoSite, style: F.text(size: 13, color: p.muted)),
            ),
          );
        }
        final myWork = screen.myWork, team = screen.team, person = screen.person;
        final view = LayoutBuilder(
          builder: (context, box) {
            final narrow = box.maxWidth < 1000;
            final room = (box.maxWidth - 320).clamp(JiraWorkspaceController.detailMin, JiraWorkspaceController.detailMax);
            final detailWidth = (ws.detailWidth ?? (narrow ? 290.0 : 340.0)).clamp(JiraWorkspaceController.detailMin, room);
            _room = room;
            _shownWidth = detailWidth;
            // 오른쪽 칸은 볼 것이 있을 때만: 고른 이슈(닫기로 닫힌다) 또는 팀 현황의 팀원 요약.
            final sideOpen = ws.selectedKey != null || (person != null && team?.team != null && ws.nav is JiraNavTeam);
            final sideChild = switch ((person, team?.team)) {
              (final x?, final t?) when ws.nav is JiraNavTeam => JiraPersonPane(
                key: ValueKey('jira-person-${x.user.id}'),
                person: x,
                team: t,
                onIssue: screen.openIssue,
                onClose: () => screen.showPerson(null),
                onList: t.scope.jql.isEmpty || x.user.id.isEmpty
                    ? null
                    : () => screen.openList(x.user.name, andJql(t.scope.jql, teamPersonCondition(x.user.id))),
              ),
              _ => JiraDetailPane(ws: ws, onStartWorktree: onStart),
            };
            final side = !sideOpen
                ? null
                : Row(
                    key: _sideKey,
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      // 왼쪽 가장자리를 끌어 폭을 바꾼다(290~720, 가운데 목록은 320 이상 남긴다). 놓으면 저장.
                      _DetailResizeHandle(onStart: _dragStart, onUpdate: _dragUpdate, onEnd: _dragEnd),
                      // 끄는 동안은 이 칸만 다시 그린다(안의 상세는 같은 위젯이라 다시 만들지 않는다).
                      ValueListenableBuilder<double?>(
                        valueListenable: _dragWidth,
                        child: sideChild,
                        builder: (context, dragging, child) => SizedBox(
                          key: const ValueKey('jira-detail-pane'),
                          width: dragging ?? detailWidth,
                          child: child,
                        ),
                      ),
                    ],
                  );
            return Container(
              color: p.mainFill,
              child: JiraPaneFrame(
                side: side,
                windowRow: scope != null,
                chrome: scope?.chrome,
                trailing: trailing(),
                child: switch (ws.nav) {
                  JiraNavNotices() => JiraNoticesPane(jira: screen.jira, ws: ws),
                  JiraNavMyWork() when myWork != null => JiraMyWorkPane(
                    ws: ws,
                    mw: myWork,
                    onRefresh: screen.refreshMyWork,
                    onOpenTable: screen.openList,
                    onStart: onStart == null ? null : (key) => screen.start(key, onStart),
                  ),
                  JiraNavTeam() when team != null => JiraTeamPane(
                    team: team,
                    selectedPerson: person?.user.id,
                    onRefresh: screen.refreshTeam,
                    onPerson: screen.showPerson,
                    onIssue: screen.openIssue,
                    onTile: team.team?.scope.jql.isNotEmpty ?? false ? screen.openTile : null,
                  ),
                  _ => JiraListPane(
                    ws: ws,
                    newChanges: screen.newChanges,
                    onOpenAccounts: widget.onOpenAccounts,
                    onBack: screen.canGoBack ? screen.goBack : null,
                  ),
                },
              ),
            );
          },
        );
        final src = widget.sessions;
        return src == null ? view : JiraSessionScope(source: src, child: view);
      },
    );
  }

  /// 머리 줄이 없는 화면(사이트 없음·알림만)에서도 창을 끌고 창 버튼을 누를 수 있게 맨 위에 창 줄을 둔다.
  static Widget _windowRowAbove(WindowStripScope? scope, Widget? trailing, Widget child) {
    final body = JiraBody(child: child);
    if (scope == null) return body;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        WindowDragArea(
          chrome: scope.chrome,
          child: SizedBox(
            key: const ValueKey('jira-window-row'),
            height: jiraTopRowHeight,
            child: Row(children: [const Spacer(), ?trailing]),
          ),
        ),
        Expanded(child: body),
      ],
    );
  }
}

/// 서버에 붙어 있지 않을 때: 알림 목록만.
class _NoticesOnly extends StatelessWidget {
  const _NoticesOnly({required this.jira});
  final JiraNotices jira;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Container(
      color: p.mainFill,
      padding: const EdgeInsets.fromLTRB(S.s4, S.s3, S.s4, S.s3),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const JiraMark(size: 16),
              const SizedBox(width: S.s2),
              Text(L.jiraNotices, style: F.title(size: 15, weight: 590, color: p.fg)),
              const Spacer(),
              _SiteStatus(jira: jira),
            ],
          ),
          const SizedBox(height: S.s3),
          Expanded(child: JiraNoticeList(jira: jira)),
        ],
      ),
    );
  }
}

class _SiteStatus extends StatelessWidget {
  const _SiteStatus({required this.jira});
  final JiraNotices jira;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: jira,
    builder: (context, _) {
      final p = context.pal;
      final failing = jira.sites.where((s) => s.state == JiraSiteState.failing).toList();
      if (failing.isNotEmpty) {
        return Text(
          L.jiraFailing(failing.first.error ?? ''),
          key: const ValueKey('jira-failing'),
          style: F.text(size: 12, color: p.bad),
        );
      }
      final next = jira.sites.map((s) => s.nextCheckAt).nonNulls.fold<DateTime?>(
        null,
        (a, b) => a == null || b.isBefore(a) ? b : a,
      );
      if (next == null) return const SizedBox.shrink();
      final t = next.toLocal();
      final hm = '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
      return Text(L.jiraNextCheck(hm), style: F.text(size: 12, color: p.muted));
    },
  );
}

/// 좁은 알림 목록 (서버에 붙지 않았을 때의 Jira 화면). 보이기만 해서는 읽음이 아니다 (M6.5-J2).
/// 줄을 누르면 그 알림만 읽음으로 하고 브라우저로 연다.
class JiraNoticeList extends StatefulWidget {
  const JiraNoticeList({super.key, required this.jira, this.dense = false});
  final JiraNotices jira;

  /// 오른쪽 패널처럼 좁은 곳.
  final bool dense;

  @override
  State<JiraNoticeList> createState() => _JiraNoticeListState();
}

class _JiraNoticeListState extends State<JiraNoticeList> {
  JiraNotices get jira => widget.jira;
  bool get dense => widget.dense;

  @override
  void dispose() {
    // 떠나면 지금 알림은 더 이상 새것이 아니다(파란 줄 → 점).
    jira.looked();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: jira,
    builder: (context, _) {
      final p = context.pal;
      final list = jira.notices;
      if (list.isEmpty) {
        return Center(
          child: Text(L.jiraNoNotices, style: F.text(size: 13, color: p.muted)),
        );
      }
      return ListView.builder(
        itemCount: list.length,
        itemBuilder: (context, i) => _NoticeRow(
          notice: list[i],
          unread: jira.isUnread(list[i]),
          fresh: jira.isNew(list[i]),
          dense: dense,
          onTap: () {
            jira.markOne(list[i].key);
            openInBrowser(list[i].url);
          },
        ),
      );
    },
  );
}

class _NoticeRow extends StatelessWidget {
  const _NoticeRow({
    required this.notice,
    required this.unread,
    required this.fresh,
    required this.dense,
    required this.onTap,
  });
  final JiraNotice notice;
  final bool unread;

  /// 새 알림이면 왼쪽 파란 줄, 안 읽었지만 새것이 아니면 키 앞 점.
  final bool fresh;
  final bool dense;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final what = switch (notice.kind) {
      JiraNoticeKind.assigned => L.jiraAssignedBy(notice.actor),
      JiraNoticeKind.mentioned => L.jiraMentionedBy(notice.actor),
    };
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Material(
        color: p.surface2,
        borderRadius: BorderRadius.circular(8),
        child: InkWell(
          key: ValueKey('jira-notice-${notice.key}'),
          borderRadius: BorderRadius.circular(8),
          onTap: onTap,
          child: Container(
            key: fresh ? ValueKey('jira-notice-new-${notice.key}') : null,
            padding: EdgeInsets.all(dense ? 8 : 10),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(8),
              border: Border(left: BorderSide(color: fresh ? p.jiraAccent : const Color(0x00000000), width: 3)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    if (unread && !fresh) ...[
                      JiraUnreadDot(key: ValueKey('jira-notice-dot-${notice.key}')),
                      const SizedBox(width: 6),
                    ],
                    Text(notice.issueKey, style: F.code(size: 12, color: p.jiraAccent)),
                    const SizedBox(width: S.s2),
                    Expanded(
                      child: Text(
                        notice.summary,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: F.text(size: 13, color: p.fg),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 2),
                Text(what, style: F.text(size: 12, color: p.muted)),
                if (notice.excerpt case final ex? when !dense)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(ex, maxLines: 2, overflow: TextOverflow.ellipsis, style: F.text(size: 12, color: p.fg2)),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 빨간 숫자 배지 (0이면 안 그린다).
class UnreadBadge extends StatelessWidget {
  const UnreadBadge({super.key, required this.count});
  final int count;

  @override
  Widget build(BuildContext context) {
    if (count <= 0) return const SizedBox.shrink();
    return Container(
      key: const ValueKey('jira-badge'),
      constraints: const BoxConstraints(minWidth: 16),
      height: 16,
      padding: const EdgeInsets.symmetric(horizontal: 4),
      alignment: Alignment.center,
      decoration: BoxDecoration(color: context.pal.bad, borderRadius: BorderRadius.circular(8)),
      child: Text(
        count > 99 ? '99+' : '$count',
        style: F.text(size: 10, weight: 700, color: const Color(0xFFFFFFFF)),
      ),
    );
  }
}

/// 상세 칸 왼쪽 가장자리의 끌기 손잡이 (폭 6, 마우스를 올리면 좌우 화살표). 누른 곳부터 센다(끌기 시작 여유만큼 튀지 않는다).
class _DetailResizeHandle extends StatelessWidget {
  const _DetailResizeHandle({required this.onStart, required this.onUpdate, required this.onEnd});

  /// 포인터의 전역 x.
  final ValueChanged<double> onStart;
  final ValueChanged<double> onUpdate;
  final VoidCallback onEnd;

  @override
  Widget build(BuildContext context) => MouseRegion(
    cursor: SystemMouseCursors.resizeColumn,
    child: GestureDetector(
      key: const ValueKey('jira-detail-resize'),
      behavior: HitTestBehavior.opaque,
      dragStartBehavior: DragStartBehavior.down,
      onHorizontalDragStart: (d) => onStart(d.globalPosition.dx),
      onHorizontalDragUpdate: (d) => onUpdate(d.globalPosition.dx),
      onHorizontalDragEnd: (_) => onEnd(),
      onHorizontalDragCancel: onEnd,
      child: SizedBox(
        width: 6,
        child: Center(child: VerticalDivider(width: 1, thickness: 1, color: context.pal.line)),
      ),
    ),
  );
}
