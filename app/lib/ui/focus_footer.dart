// 크게 보기 아래 세션 정보 줄 (DESIGN.md 8.1 "M6.0 UI 개편" 크게 보기 "아래 정보 줄").
// 시작·작업 위치·브랜치만 한 줄로. 분할 중이면 활성 칸 세션. 값은 한 줄 말줄임, 전체는 툴팁.

import 'package:material_ui/material_ui.dart';

import '../api/types.dart';
import '../i18n/strings.dart';
import '../theme/tokens.dart';

class FocusFooter extends StatelessWidget {
  const FocusFooter({super.key, required this.session});
  final Session session;

  static const height = 28.0;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final s = session;
    final started = s.startedAt?.toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    return Container(
      key: const ValueKey('focus-footer'),
      height: height,
      padding: const EdgeInsets.symmetric(horizontal: S.s3),
      decoration: BoxDecoration(
        color: p.panel,
        border: Border(top: BorderSide(color: p.line)),
      ),
      child: Row(
        children: [
          if (started != null) ...[
            _Item('started', L.detailStarted, '${two(started.hour)}:${two(started.minute)}'),
            const SizedBox(width: S.s4),
          ],
          Flexible(flex: 3, child: _Item('workspace', L.detailWorkspace, s.workspace, mono: true)),
          const SizedBox(width: S.s4),
          Flexible(flex: 2, child: _Item('branch', L.detailBranch, s.branch ?? L.cardNoBranch, mono: s.branch != null)),
        ],
      ),
    );
  }
}

class _Item extends StatelessWidget {
  const _Item(this.id, this.label, this.value, {this.mono = false});
  final String id;
  final String label;
  final String value;
  final bool mono;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(label, maxLines: 1, style: F.text(size: 11, color: p.faint)),
        const SizedBox(width: S.s2),
        Flexible(
          child: Tooltip(
            message: value,
            waitDuration: const Duration(milliseconds: 600),
            child: Text(
              value,
              key: ValueKey('footer-$id'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: mono ? F.code(size: 11, color: p.fg2) : F.text(size: 11.5, color: p.fg2),
            ),
          ),
        ),
      ],
    );
  }
}
