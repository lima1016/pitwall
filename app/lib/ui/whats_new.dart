// 업데이트 뒤 처음 켤 때 오른쪽 아래 새 기능 카드, 설정 → 업데이트의 새 기능 기록 (DESIGN.md M6.6 "새 기능").
// 카드는 창을 막지 않고 저절로 사라지지 않는다. [확인]·[✕]·[모두 보기] 중 하나를 누르면 다시 뜨지 않는다.

import 'package:material_ui/material_ui.dart';

import '../i18n/strings.dart';
import '../theme/tokens.dart';
import '../update/release_notes.dart';
import 'common.dart';
import 'jira_view.dart' show openInBrowser;

/// [child] 위 오른쪽 아래에 [whatsNew] 카드를 띄운다. 보일 것이 없으면 [child]만.
class WhatsNewOverlay extends StatefulWidget {
  const WhatsNewOverlay({super.key, required this.whatsNew, required this.onShowAll, required this.child});
  final WhatsNew whatsNew;

  /// [모두 보기]: 설정 창 업데이트 칸을 열고 이 버전들을 펼친다.
  final void Function(BuildContext context, Set<String> versions) onShowAll;
  final Widget child;

  @override
  State<WhatsNewOverlay> createState() => _WhatsNewOverlayState();
}

class _WhatsNewOverlayState extends State<WhatsNewOverlay> {
  void _close() => widget.whatsNew.dismiss();

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.whatsNew,
    builder: (context, child) => widget.whatsNew.unseen ? _withCard(context, child!) : child!,
    child: widget.child,
  );

  Widget _withCard(BuildContext context, Widget child) {
    return Stack(
      fit: StackFit.expand,
      children: [
        child,
        Positioned(
          right: S.s3,
          bottom: S.s3,
          child: WhatsNewCard(
            whatsNew: widget.whatsNew,
            onClose: _close,
            onShowAll: () {
              final versions = {for (final n in widget.whatsNew.pending) n.version};
              _close();
              widget.onShowAll(context, versions);
            },
          ),
        ),
      ],
    );
  }
}

/// 카드 본체: 버전, 앞줄 [WhatsNew.cardLines]개, 나머지 수, 고침 수.
class WhatsNewCard extends StatelessWidget {
  const WhatsNewCard({super.key, required this.whatsNew, required this.onClose, required this.onShowAll});
  final WhatsNew whatsNew;
  final VoidCallback onClose, onShowAll;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final w = whatsNew;
    final title = w.from == null ? w.current : '${w.from} → ${w.current}';
    final more = w.moreCount, fixes = w.fixCount;
    return Container(
      key: const ValueKey('whats-new-card'),
      width: 340,
      padding: const EdgeInsets.fromLTRB(14, 10, 10, 10),
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: p.lineStrong),
        boxShadow: const [BoxShadow(color: Color(0x33000000), blurRadius: 24, offset: Offset(0, 8))],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              _VersionPill(title),
              const SizedBox(width: S.s2),
              Expanded(child: Text(L.whatsNewTitle, style: F.text(size: 14, weight: 650, color: p.fg))),
              PwIconButton(
                key: const ValueKey('whats-new-close'),
                icon: Icons.close,
                tooltip: L.whatsNewClose,
                onPressed: onClose,
              ),
            ],
          ),
          const SizedBox(height: 6),
          for (final i in w.headline) _Line(i.text),
          if (more > 0 || fixes > 0)
            Container(
              margin: const EdgeInsets.only(top: 6),
              padding: const EdgeInsets.only(top: 8),
              decoration: BoxDecoration(border: Border(top: BorderSide(color: p.line))),
              child: Wrap(
                spacing: S.s2,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (more > 0) Text(L.whatsNewMore(more), style: F.text(size: 12.5, color: p.muted)),
                  if (fixes > 0) _Chip(L.whatsNewFixes(fixes)),
                ],
              ),
            ),
          const SizedBox(height: 10),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              PwButton(
                key: const ValueKey('whats-new-all'),
                label: L.whatsNewSeeAll,
                kind: ButtonKind.secondary,
                onPressed: onShowAll,
              ),
              const SizedBox(width: S.s2),
              PwButton(key: const ValueKey('whats-new-ok'), label: L.whatsNewOk, onPressed: onClose),
            ],
          ),
        ],
      ),
    );
  }
}

/// 설정 → 업데이트의 새 기능 기록: 버전마다 한 줄, 누르면 펼친다. 맨 아래는 GitHub 릴리스 링크.
class ReleaseHistory extends StatefulWidget {
  const ReleaseHistory({super.key, required this.notes, this.expanded});
  final List<ReleaseNote> notes;

  /// 처음 펼칠 버전. 없으면 맨 위(지금) 버전만.
  final Set<String>? expanded;

  @override
  State<ReleaseHistory> createState() => _ReleaseHistoryState();
}

class _ReleaseHistoryState extends State<ReleaseHistory> {
  late final Set<String> _open = {
    ...?widget.expanded ?? (widget.notes.isEmpty ? null : {widget.notes.first.version}),
  };
  final Set<String> _fixesOpen = {};

  @override
  void initState() {
    super.initState();
    // [모두 보기]로 열었으면 기록이 보이게 내려간다.
    if (widget.expanded != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) Scrollable.ensureVisible(context, duration: const Duration(milliseconds: 200));
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (i, n) in widget.notes.indexed) _version(context, n, first: i == 0),
        InkWell(
          key: const ValueKey('whats-new-older'),
          onTap: () => openInBrowser(ReleaseNote.releasesUrl),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
            decoration: BoxDecoration(border: Border(top: BorderSide(color: p.line))),
            child: Row(
              children: [
                Flexible(child: Text(L.whatsNewOlder, style: F.text(size: 12.5, color: p.accent))),
                const SizedBox(width: 4),
                Icon(Icons.open_in_new, size: 13, color: p.accent),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _version(BuildContext context, ReleaseNote n, {required bool first}) {
    final p = context.pal;
    final open = _open.contains(n.version);
    final fixesOpen = _fixesOpen.contains(n.version);
    final counts = [
      if (n.features.isNotEmpty) L.whatsNewFeatures(n.features.length),
      if (n.fixes.isNotEmpty) L.whatsNewFixes(n.fixes.length),
    ].join(' · ');
    return Container(
      key: ValueKey('whats-new-version-${n.version}'),
      decoration: BoxDecoration(border: first ? null : Border(top: BorderSide(color: p.line))),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            key: ValueKey('whats-new-toggle-${n.version}'),
            onTap: () => setState(() => open ? _open.remove(n.version) : _open.add(n.version)),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              child: Row(
                children: [
                  Icon(open ? Icons.expand_more : Icons.chevron_right, size: 16, color: p.faint),
                  const SizedBox(width: 6),
                  Text(n.version, style: F.code(size: 13, weight: 600, color: p.fg)),
                  const SizedBox(width: S.s2),
                  Text(n.date, style: F.text(size: 12, color: p.faint)),
                  if (first) ...[const SizedBox(width: S.s2), _VersionPill(L.whatsNewNow)],
                  const SizedBox(width: S.s2),
                  Expanded(
                    child: Text(
                      counts,
                      textAlign: TextAlign.end,
                      overflow: TextOverflow.ellipsis,
                      style: F.text(size: 12, color: p.faint),
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (open)
            Padding(
              padding: const EdgeInsets.fromLTRB(36, 0, 14, 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final i in n.features) _Line(i.text, dense: true),
                  if (n.fixes.isNotEmpty) ...[
                    InkWell(
                      key: ValueKey('whats-new-fixes-${n.version}'),
                      onTap: () => setState(() => fixesOpen ? _fixesOpen.remove(n.version) : _fixesOpen.add(n.version)),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        child: Row(
                          children: [
                            Icon(fixesOpen ? Icons.expand_more : Icons.chevron_right, size: 14, color: p.muted),
                            const SizedBox(width: 4),
                            Text(L.whatsNewFixes(n.fixes.length), style: F.text(size: 12.5, color: p.muted)),
                          ],
                        ),
                      ),
                    ),
                    if (fixesOpen)
                      for (final i in n.fixes)
                        Padding(
                          padding: const EdgeInsets.only(left: 18, top: 1, bottom: 1),
                          child: Text(i.text, style: F.text(size: 12.5, color: p.muted)),
                        ),
                  ],
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _Line extends StatelessWidget {
  const _Line(this.text, {this.dense = false});
  final String text;
  final bool dense;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Padding(
      padding: EdgeInsets.symmetric(vertical: dense ? 2 : 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 6, right: 8),
            child: Container(width: 5, height: 5, decoration: BoxDecoration(color: p.accent, shape: BoxShape.circle)),
          ),
          Expanded(child: Text(text, style: F.text(size: 13, color: p.fg2, height: 1.4))),
        ],
      ),
    );
  }
}

class _VersionPill extends StatelessWidget {
  const _VersionPill(this.text);
  final String text;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 1),
      decoration: BoxDecoration(color: p.runBg, borderRadius: BorderRadius.circular(99)),
      child: Text(text, style: F.code(size: 11.5, weight: 600, color: p.accent)),
    );
  }
}

class _Chip extends StatelessWidget {
  const _Chip(this.text);
  final String text;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 1),
      decoration: BoxDecoration(color: p.fill, borderRadius: BorderRadius.circular(99)),
      child: Text(text, style: F.text(size: 11.5, color: p.muted)),
    );
  }
}
