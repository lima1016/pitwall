// Jira 작업 공간이 같이 쓰는 작은 조각: 상태 알약, 유형 네모, 우선순위 화살표, 이니셜 원, 오류 문구,
// 붙여 띄우는 작은 창 (DESIGN.md M6.5-J2).

import 'package:material_ui/material_ui.dart';

import '../../api/jira_types.dart';
import '../../i18n/strings.dart';
import '../../notify/desktop_shell.dart' show WindowChrome;
import '../../theme/tokens.dart';
import '../common.dart' show RunSpinner;
import '../jira_view.dart' show jiraBlue;
import '../terminal_pane.dart' show TerminalFontScope;
import '../theme_art.dart';
import '../title_bar.dart' show WindowDragArea;

extension JiraPalette on Palette {
  Color get jiraAccent => petTheme ? accent : jiraBlue;
}

/// Jira 화면 맨 위 줄의 창 버튼 높이. 크게 보기 탭 줄과 같다.
const jiraTopRowHeight = 36.0;

/// 가운데 칸 머리 줄 여백. 대시보드 머리 줄과 맞춘다: 끝 버튼이 창 버튼 바로 왼쪽 8px.
const jiraHeadPadding = EdgeInsets.fromLTRB(14, 0, 8, 8);

/// 머리 줄 첫 줄: 창 버튼 줄 높이 안에서 세로 가운데 (대시보드 머리 줄과 같다). 더 큰 것이 있으면 늘어난다.
class JiraHeadLine extends StatelessWidget {
  const JiraHeadLine({super.key, required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: const BoxConstraints(minHeight: jiraTopRowHeight),
    child: Row(children: children),
  );
}

/// 머리 줄 제목 글씨 (대시보드 제목과 같다).
TextStyle jiraHeadTitleStyle(BuildContext context) => F.text(size: 14, weight: 650, color: context.pal.fg);

/// [JiraView]가 가운데 칸에 넘기는 틀: 오른쪽 칸(상세·팀원 요약)과 창 줄.
/// 가운데 칸의 머리 줄은 창 폭 끝까지 가고(오른쪽 칸 위까지), 오른쪽 칸은 그 아래부터다 (2026-12-05 사용자 결정).
class JiraPaneFrame extends InheritedWidget {
  const JiraPaneFrame({super.key, this.side, this.windowRow = false, this.chrome, this.trailing, required super.child});

  /// 머리 줄 아래 본문 오른쪽에 붙는 칸 (끌기 손잡이 + 상세). 없으면 본문만.
  final Widget? side;

  /// 머리 줄이 창 맨 위 줄을 겸한다(셸이 창 버튼 줄을 두지 않는다): 빈 곳을 끌면 창 이동.
  final bool windowRow;
  final WindowChrome? chrome;

  /// 머리 줄 오른쪽 끝의 창 버튼 묶음.
  final Widget? trailing;

  static JiraPaneFrame? maybeOf(BuildContext context) => context.dependOnInheritedWidgetOfExactType<JiraPaneFrame>();

  @override
  bool updateShouldNotify(JiraPaneFrame old) =>
      side != old.side || windowRow != old.windowRow || chrome != old.chrome || trailing != old.trailing;
}

/// 상세 칸을 제외한 본문 크기로 펫 풍경을 그린다. 너비가 바뀌어도 본문 상태는 유지한다.
class JiraBody extends StatelessWidget {
  const JiraBody({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.expand,
    children: [
      if (context.pal.petTheme && (TerminalFontScope.maybeOf(context)?.showArt ?? true))
        const ThemeArt(sidebarWidth: 0),
      child,
    ],
  );
}

/// 가운데 칸(목록·내 할 일·팀·알림)의 머리 줄 | 본문. [JiraPaneFrame] 안이면 머리 줄이 오른쪽 칸 위까지 가고,
/// 창 맨 위 줄이면 창 버튼이 그 끝에 붙는다. [divider]면 머리 줄 아래 선(폭 끝까지).
class JiraPaneLayout extends StatelessWidget {
  const JiraPaneLayout({super.key, required this.head, required this.body, this.divider = false});
  final Widget head;
  final Widget body;
  final bool divider;

  @override
  Widget build(BuildContext context) {
    final f = JiraPaneFrame.maybeOf(context);
    final side = f?.side;
    Widget top = head;
    if (f != null && f.windowRow) {
      top = WindowDragArea(
        chrome: f.chrome,
        child: Row(
          key: const ValueKey('jira-window-row'),
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [Expanded(child: head), ?f.trailing],
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        top,
        if (divider) Divider(height: 1, color: context.pal.line),
        // 오른쪽 칸이 열리고 닫혀도 본문 구조는 같다(표의 포커스·스크롤이 남는다).
        Expanded(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [Expanded(child: JiraBody(child: body)), ?side],
          ),
        ),
      ],
    );
  }
}

/// 상태 범주 색 알약. [onTap]이 있으면 누를 수 있다(상태 바꾸기). [busy]면 진행 표시.
class JiraStatusPill extends StatelessWidget {
  const JiraStatusPill({super.key, required this.status, this.onTap, this.busy = false});
  final JiraStatus status;
  final VoidCallback? onTap;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final (bg, fg) = switch (status.category) {
      JiraStatusCategory.todo => (p.fillHover, p.fg2),
      JiraStatusCategory.inProgress => (p.jiraAccent.withValues(alpha: 0.14), p.jiraAccent),
      JiraStatusCategory.done => (p.okBg, p.ok),
    };
    final pill = Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(4)),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: Text(
              status.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: F.text(size: 11, weight: 600, color: fg),
            ),
          ),
          if (busy) ...[
            const SizedBox(width: 4),
            RunSpinner(size: 9, color: fg),
          ] else if (onTap != null) ...[
            const SizedBox(width: 2),
            Icon(Icons.arrow_drop_down, size: 14, color: fg),
          ],
        ],
      ),
    );
    if (onTap == null || busy) return pill;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(onTap: onTap, child: pill),
    );
  }
}

/// 이슈 유형 색 네모 (버그 빨강, 스토리 초록, 그 밖 파랑).
class JiraTypeSquare extends StatelessWidget {
  const JiraTypeSquare({super.key, required this.type});
  final JiraNamed? type;

  static Color colorOf(String? name) {
    // 영어 유형 이름만 가른다. 다른 언어 이름은 기본 파랑(이름은 툴팁으로 보인다).
    final n = (name ?? '').toLowerCase();
    if (n.contains('bug')) return const Color(0xFFE5493A);
    if (n.contains('story')) return const Color(0xFF63BA3C);
    if (n.contains('epic')) return const Color(0xFF904EE2);
    return const Color(0xFF4BADE8);
  }

  @override
  Widget build(BuildContext context) => Tooltip(
    message: type?.name ?? '',
    child: Container(
      width: 12,
      height: 12,
      decoration: BoxDecoration(color: colorOf(type?.name), borderRadius: BorderRadius.circular(3)),
    ),
  );
}

/// 우선순위 화살표. 이름으로 높음(↑↑)·중간(↑)·낮음(↓)을 가른다.
class JiraPriority extends StatelessWidget {
  const JiraPriority({super.key, required this.priority, this.withName = false});
  final JiraNamed? priority;
  final bool withName;

  @override
  Widget build(BuildContext context) {
    final pr = priority;
    if (pr == null) return const SizedBox.shrink();
    final p = context.pal;
    final n = pr.name.toLowerCase();
    final (arrow, color) = n.contains('highest') || n.contains('blocker') || n.contains('critical')
        ? ('↑↑', p.bad)
        : n.contains('high') || n.contains('major')
        ? ('↑', p.bad)
        : n.contains('low') || n.contains('minor') || n.contains('trivial')
        ? ('↓', p.muted)
        : ('↑', p.hot);
    return Tooltip(
      message: pr.name,
      child: Text(
        withName ? '$arrow ${pr.name}' : arrow,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: F.text(size: 11.5, weight: 700, color: color),
      ),
    );
  }
}

/// 이니셜 원 + 이름. 아바타 이미지는 받지 않는다 (spec §5.9).
class JiraPerson extends StatelessWidget {
  const JiraPerson({super.key, required this.user, this.size = 12});
  final JiraUser? user;
  final double size;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final u = user;
    if (u == null) return Text(L.jiraUnassigned, style: F.text(size: size, color: p.faint));
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 18,
          height: 18,
          alignment: Alignment.center,
          decoration: BoxDecoration(color: p.surface2, shape: BoxShape.circle, border: Border.all(color: p.line)),
          child: Text(u.initial, style: F.text(size: 10, color: p.fg2)),
        ),
        const SizedBox(width: 5),
        Flexible(
          child: Text(u.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: F.text(size: size, color: p.fg2)),
        ),
      ],
    );
  }
}

/// 오류 한 줄.
String jiraErrorText(JiraError e) => switch (e.kind) {
  JiraErrorKind.jql => e.message ?? L.jiraJqlInvalid,
  JiraErrorKind.unauthorized => L.jiraErrUnauthorized,
  JiraErrorKind.notFound => L.jiraErrNotFound,
  JiraErrorKind.needsScreen => L.jiraNeedsScreen,
  JiraErrorKind.unknownResult => L.jiraCommentUnknown,
  JiraErrorKind.badRequest => L.jiraErrBadRequest,
  JiraErrorKind.tooMany => L.jiraErrTooMany,
  JiraErrorKind.noActiveSprint => L.jiraErrNoActiveSprint,
  JiraErrorKind.other => L.jiraErrOther(e.message ?? ''),
};

/// 상대 시각 ("5분 전"). 시각이 없으면 빈 글자.
String jiraAgo(DateTime? t, {DateTime? now}) {
  if (t == null) return '';
  final d = (now ?? DateTime.now()).difference(t);
  return L.ago(d.isNegative ? Duration.zero : d);
}

/// [anchor] 위젯 바로 아래에 작은 창을 띄운다. 바깥을 누르거나 Esc면 닫힌다.
Future<T?> showJiraPopup<T>(BuildContext anchor, {required WidgetBuilder builder, double width = 220}) {
  final box = anchor.findRenderObject() as RenderBox?;
  final overlay = Navigator.of(anchor).overlay?.context.findRenderObject() as RenderBox?;
  if (box == null || overlay == null) return Future.value();
  final origin = box.localToGlobal(Offset(0, box.size.height + 4), ancestor: overlay);
  final screen = overlay.size;
  final left = origin.dx.clamp(8.0, (screen.width - width - 8).clamp(8.0, double.infinity));
  final maxH = (screen.height - origin.dy - 8).clamp(120.0, 420.0);
  final top = origin.dy + maxH > screen.height ? (screen.height - maxH - 8).clamp(8.0, double.infinity) : origin.dy;
  return showGeneralDialog<T>(
    context: anchor,
    barrierDismissible: true,
    barrierLabel: L.addClose,
    barrierColor: const Color(0x00000000),
    transitionDuration: Duration.zero,
    pageBuilder: (ctx, _, _) {
      final p = ctx.pal;
      return Stack(
        children: [
          Positioned(
            left: left,
            top: top,
            width: width,
            child: ConstrainedBox(
              constraints: BoxConstraints(maxHeight: maxH),
              child: Material(
                color: p.surface,
                borderRadius: BorderRadius.circular(R.md),
                child: Container(
                  padding: const EdgeInsets.all(6),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(R.md),
                    border: Border.all(color: p.lineStrong),
                  ),
                  child: builder(ctx),
                ),
              ),
            ),
          ),
        ],
      );
    },
  );
}

/// 작은 창 안의 한 줄 (체크 또는 그냥 누르는 줄).
class JiraPopupRow extends StatelessWidget {
  const JiraPopupRow({super.key, required this.label, required this.onTap, this.checked, this.leading, this.trailing});
  final String label;
  final VoidCallback onTap;

  /// null이면 체크 칸이 없다.
  final bool? checked;
  final Widget? leading;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final c = checked;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(5),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 5),
        child: Row(
          children: [
            if (c != null) ...[
              Container(
                width: 13,
                height: 13,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: c ? p.jiraAccent : const Color(0x00000000),
                  borderRadius: BorderRadius.circular(3),
                  border: c ? null : Border.all(color: p.lineStrong),
                ),
                child: c ? const Icon(Icons.check, size: 10, color: Color(0xFFFFFFFF)) : null,
              ),
              const SizedBox(width: 7),
            ],
            if (leading != null) ...[leading!, const SizedBox(width: 7)],
            Expanded(
              child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: F.text(size: 12, color: p.fg2)),
            ),
            ?trailing,
          ],
        ),
      ),
    );
  }
}

/// 작은 창 안의 묶음 제목.
class JiraPopupGroup extends StatelessWidget {
  const JiraPopupGroup(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(6, 6, 6, 2),
    child: Text(text, style: F.text(size: 10.5, color: context.pal.faint)),
  );
}

/// 왼쪽·작은 글자 섹션 제목.
class JiraSection extends StatelessWidget {
  const JiraSection(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(8, 12, 8, 4),
    child: Text(
      text.toUpperCase(),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: F.text(size: 11, color: context.pal.faint).copyWith(letterSpacing: 0.4),
    ),
  );
}

/// 이슈 키에서 브랜치 이름 (`issue-<KEY>-<slug>`, M6.5-J3). 제목의 영문·숫자만 소문자로, 40자까지.
String jiraBranchFor(String key, String summary) {
  final slug = summary
      .toLowerCase()
      .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
      .replaceAll(RegExp(r'^-+|-+$'), '');
  final cut = slug.length > 40 ? slug.substring(0, 40).replaceAll(RegExp(r'-+$'), '') : slug;
  return cut.isEmpty ? 'issue-$key' : 'issue-$key-$cut';
}

/// [worktree에서 시작]의 첫 지시: 키·제목·설명 앞 1000자를 한 줄로.
/// `claude.cmd`로 띄우면 서버가 줄바꿈과 cmd.exe 특수 문자가 든 첫 지시를 거부하므로(DESIGN.md 4.5) 빈칸으로 바꾼다.
String jiraFirstPrompt(JiraIssueDetail d) {
  final desc = d.description.length > 1000 ? d.description.substring(0, 1000) : d.description;
  return '${d.row.key} ${d.row.summary} $desc'.replaceAll(_cmdSpecial, ' ').trim();
}

final _cmdSpecial = RegExp(r'["%^&|<>!()\s]+');

/// Jira 표시: 둥근 마름모 (로고가 아니다, spec 2026-12-02-jira-easy §2 비목표). 가운데는 뚫려 있다.
class JiraMark extends StatelessWidget {
  const JiraMark({super.key, this.size = 14, this.color});
  final double size;
  final Color? color;

  @override
  Widget build(BuildContext context) =>
      SizedBox(width: size, height: size, child: CustomPaint(painter: _MarkPainter(color ?? context.pal.jiraAccent)));
}

class _MarkPainter extends CustomPainter {
  const _MarkPainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.shortestSide / 24;
    Path diamond(double side, double radius) {
      final half = side * s / 2;
      final rect = Rect.fromCenter(center: Offset.zero, width: half * 2, height: half * 2);
      return Path()..addRRect(RRect.fromRectAndRadius(rect, Radius.circular(radius * s)));
    }

    final shape = Path.combine(PathOperation.difference, diamond(14, 3.5), diamond(5.6, 1.2));
    canvas
      ..save()
      ..translate(size.width / 2, size.height / 2)
      ..rotate(0.785398)
      ..drawPath(shape, Paint()..color = color)
      ..restore();
  }

  @override
  bool shouldRepaint(_MarkPainter old) => old.color != color;
}

/// 안 읽었지만 새것이 아닌 알림: 키 앞 6px 점 (새 알림은 왼쪽 줄).
class JiraUnreadDot extends StatelessWidget {
  const JiraUnreadDot({super.key});

  @override
  Widget build(BuildContext context) => SizedBox(
    width: 6,
    height: 6,
    child: DecoratedBox(decoration: BoxDecoration(color: context.pal.jiraAccent, shape: BoxShape.circle)),
  );
}
