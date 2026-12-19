// 크게 보기 정보 줄 오른쪽 끝의 PR·CI 칩 (DESIGN.md M6.5-3). 읽기만.
// 세션을 열거나 우클릭 메뉴에서 다시 확인할 때만 묻는다. PR이 없거나 실패하면 아무것도 그리지 않는다.
// 받은 칩은 세션마다 메모리에 기억한다. 탭을 다시 열면 바로 그리고, 서버 캐시(1분)가 지났을 때만 뒤에서 다시 묻는다.
// `#번호`는 PR, 알약은 체크 화면(합쳐짐·닫힘은 PR)을 브라우저로 연다. 다시 묻지 않는다.

import 'package:material_ui/material_ui.dart';

import '../api/pr_types.dart';
import '../i18n/strings.dart';
import '../theme/tokens.dart';
import 'context_menu.dart';
import 'jira_view.dart' show openInBrowser;
import 'new_session_dialog.dart' show pwMenuItemStyle;

typedef PrLoader = Future<PrChip?> Function(String sessionId, {bool refresh});

class PrChipView extends StatefulWidget {
  const PrChipView({super.key, required this.sessionId, required this.load});
  final String sessionId;
  final PrLoader load;

  /// 이보다 오래된 기억만 다시 묻는다(서버 캐시와 같은 1분).
  static const fresh = Duration(minutes: 1);

  /// 기억하는 세션 수. 넘으면 오래 안 본 것부터 잊는다.
  static const _keep = 64;
  static final _memo = <String, (DateTime, PrChip?)>{};

  @visibleForTesting
  static DateTime Function() clock = DateTime.now;

  @visibleForTesting
  static void debugForget() => _memo.clear();

  static void _remember(String id, PrChip? chip) {
    _memo.remove(id);
    _memo[id] = (clock(), chip);
    if (_memo.length > _keep) _memo.remove(_memo.keys.first);
  }

  @override
  State<PrChipView> createState() => _PrChipViewState();
}

class _PrChipViewState extends State<PrChipView> {
  PrChip? _chip;
  bool _busy = false;
  int _gen = 0;

  @override
  void initState() {
    super.initState();
    _open();
  }

  /// 기억한 칩을 먼저 그리고, 없거나 [PrChipView.fresh]보다 오래됐으면 묻는다.
  void _open() {
    _gen++; // 다른 세션을 묻던 응답은 버린다.
    final seen = PrChipView._memo[widget.sessionId];
    _chip = seen?.$2;
    if (seen == null || PrChipView.clock().difference(seen.$1) >= PrChipView.fresh) _fetch(refresh: false);
  }

  @override
  void didUpdateWidget(PrChipView old) {
    super.didUpdateWidget(old);
    if (old.sessionId != widget.sessionId) {
      _busy = false;
      _open();
    }
  }

  Future<void> _fetch({required bool refresh}) async {
    final gen = ++_gen;
    if (refresh) setState(() => _busy = true);
    final id = widget.sessionId;
    PrChip? chip;
    try {
      chip = await widget.load(id, refresh: refresh);
      PrChipView._remember(id, chip); // 실패는 기억하지 않는다: 다음에 열 때 다시 묻는다.
    } catch (_) {
      chip = null;
    }
    if (!mounted || gen != _gen) return;
    setState(() {
      _chip = chip;
      _busy = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = _chip;
    if (c == null) return const SizedBox.shrink();
    final p = context.pal;
    final (String? label, Color fg, Color bg, String target) = switch ((c.state, c.ci)) {
      (PrState.merged, _) => (L.prMerged, p.muted, p.surface2, c.url),
      (PrState.closed, _) => (L.prClosed, p.muted, p.surface2, c.url),
      (_, PrCi.pending) => (L.prCiPending, p.run, p.runBg, c.checksUrl),
      (_, PrCi.pass) => (L.prCiPass, p.ok, p.okBg, c.checksUrl),
      (_, PrCi.fail) => (L.prCiFail(c.failed), p.bad, p.badBg, c.checksUrl),
      (_, null) => (null, p.muted, p.surface2, c.url),
    };
    final dot = c.ci != null && c.state != PrState.merged && c.state != PrState.closed;
    return ContextMenuRegion(
      key: const ValueKey('pr-chip'),
      minWidth: 140,
      menuChildren: [
        MenuItemButton(
          style: pwMenuItemStyle(context),
          leadingIcon: const Icon(Icons.refresh, size: 16),
          onPressed: _busy ? null : () => _fetch(refresh: true),
          child: Text(L.prRefresh),
        ),
      ],
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _Link(
            key: const ValueKey('pr-chip-number'),
            tooltip: c.title,
            onTap: () => openInBrowser(c.url),
            child: Text(c.gitlab ? 'MR !${c.number}' : 'PR #${c.number}', style: F.code(size: 11, color: p.fg2)),
          ),
          if (label != null) ...[
            const SizedBox(width: S.s2),
            _Link(
              key: const ValueKey('pr-chip-pill'),
              onTap: () => openInBrowser(target),
              child: Container(
                height: 18,
                padding: const EdgeInsets.symmetric(horizontal: 7),
                decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(9)),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (dot) ...[
                      Container(
                        width: 6,
                        height: 6,
                        decoration: BoxDecoration(color: fg, shape: BoxShape.circle),
                      ),
                      const SizedBox(width: 5),
                    ],
                    Text(label, style: F.text(size: 10.5, weight: 600, color: fg)),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _Link extends StatelessWidget {
  const _Link({super.key, required this.child, required this.onTap, this.tooltip});
  final Widget child;
  final VoidCallback onTap;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    Widget w = MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(behavior: HitTestBehavior.opaque, onTap: onTap, child: child),
    );
    final t = tooltip;
    if (t != null && t.isNotEmpty) w = Tooltip(message: t, waitDuration: const Duration(milliseconds: 600), child: w);
    return w;
  }
}
