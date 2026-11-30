// 크게 보기 오른쪽 검사 패널 (DESIGN.md 8.1 "M6.0 UI 개편" 크게 보기).
// 권한 요청(분할이 아닐 때만, 이때 터미널 위 상자는 그리지 않는다), 세션 정보 kv.
// 변경 파일·[리뷰하고 피드백]·[main에 합치기]는 세션 worktree 파일 목록 API가 생기는 M6.1/M6.2에서 넣는다.

import 'package:material_ui/material_ui.dart';

import '../api/types.dart';
import '../i18n/strings.dart';
import '../state/board_controller.dart';
import '../theme/tokens.dart';
import 'permission_actions.dart';
import 'session_card.dart' show CommandBlock;

class FocusInspector extends StatelessWidget {
  const FocusInspector({super.key, required this.controller, required this.session, required this.showPermission});
  final BoardController controller;
  final Session session;

  /// 분할이 아니면 권한 요청을 여기서 보인다. 분할 중에는 칸마다 칸 안에 있다.
  final bool showPermission;

  static const width = 340.0;

  /// 가운데 영역이 이 폭 이상일 때만 패널을 둔다(터미널이 560px 이상 남게).
  static const showAbove = 900.0;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final s = session;
    final pending = s.pending;
    final started = s.startedAt;
    String two(int n) => n.toString().padLeft(2, '0');
    final startedText = started == null
        ? null
        : '${two(started.toLocal().hour)}:${two(started.toLocal().minute)} · ${L.elapsedFor(DateTime.now().difference(started))}';
    return Container(
      key: const ValueKey('focus-inspector'),
      width: width,
      decoration: BoxDecoration(
        color: p.panel,
        border: Border(left: BorderSide(color: p.line)),
      ),
      child: ListView(
        padding: EdgeInsets.zero,
        children: [
          if (showPermission && pending is PermissionPending)
            _Section(
              key: const ValueKey('inspector-permission'),
              title: L.cardPermission,
              child: Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: p.surface,
                  borderRadius: BorderRadius.circular(R.md),
                  border: Border.all(color: p.line),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Icon(Icons.shield_outlined, size: 14, color: p.hot),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            pending.toolName.isEmpty ? L.status(s.status) : pending.toolName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: F.text(size: 11.5, weight: 590, color: p.hot),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: S.s2),
                    CommandBlock(pending.summary.isEmpty ? pending.toolName : pending.summary, wrap: true),
                    const SizedBox(height: S.s2),
                    if (s.answerableRequestId case final id?)
                      PermissionActions(
                        key: ValueKey(id),
                        busy: controller.isAnswering(s),
                        onAnswer: (d, m) => controller.answerPermission(s, d, message: m),
                      )
                    else
                      AnswerHint(owned: s.isOwned),
                  ],
                ),
              ),
            ),
          _Section(
            title: L.inspectorSession,
            child: Column(
              children: [
                _Kv('project', L.detailProject, controller.board.projectName(s.projectId) ?? L.projectsUnclassified),
                _Kv('worktree', L.detailWorkspace, s.workspace, mono: true),
                _Kv('branch', L.detailBranch, s.branch ?? L.cardNoBranch, mono: s.branch != null),
                _Kv('origin', L.detailOrigin, s.isOwned ? L.originOwned : L.originObserved),
                _Kv('status', L.detailStatus, L.status(s.status)),
                if (startedText != null) _Kv('started', L.detailStarted, startedText),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _Section extends StatelessWidget {
  const _Section({super.key, required this.title, required this.child});
  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Container(
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
      decoration: BoxDecoration(border: Border(bottom: BorderSide(color: p.line))),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(title, style: F.text(size: 11, weight: 590, color: p.faint).copyWith(letterSpacing: 0.44)),
          const SizedBox(height: 10),
          child,
        ],
      ),
    );
  }
}

/// kv 한 줄 (목업 `.kv`, 라벨 76px). 값은 한 줄 말줄임, 전체는 툴팁.
class _Kv extends StatelessWidget {
  const _Kv(this.id, this.label, this.value, {this.mono = false});
  final String id;
  final String label;
  final String value;
  final bool mono;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Padding(
      padding: const EdgeInsets.only(bottom: 7),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 76,
            child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: F.text(size: 12.5, color: p.muted)),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Tooltip(
              message: value,
              waitDuration: const Duration(milliseconds: 600),
              child: Text(
                value,
                key: ValueKey('kv-$id'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: mono ? F.code(size: 11.5, color: p.fg2) : F.text(size: 12.5, color: p.fg2),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
