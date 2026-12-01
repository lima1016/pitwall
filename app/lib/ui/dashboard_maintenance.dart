// M6.9 대시보드 관리 패널 (DESIGN.md 9장 M6.9 "앱 화면"): 디스크, worktree, pitwall.
// 상태는 MaintenanceLoader 하나가 갖고, 여기는 그리기와 확인 창만 한다.

import 'package:material_ui/material_ui.dart';

import '../api/maintenance.dart';
import '../api/types.dart';
import '../i18n/strings.dart';
import '../state/maintenance_loader.dart';
import '../theme/tokens.dart';
import 'charts.dart';
import 'common.dart';
import 'dashboard.dart';
import 'dialog_kit.dart';

const _days = [7, 14, 30];

/// 패널 안 한 줄 문구 (불러오는 중·실패).
class _Note extends StatelessWidget {
  const _Note(this.text, {this.bad = false});
  final String text;
  final bool bad;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Text(text, style: F.text(size: 12.5, color: bad ? p.bad : p.muted));
  }
}

// ---------------------------------------------------------------------------
// 디스크
// ---------------------------------------------------------------------------

class DiskPanel extends StatelessWidget {
  const DiskPanel({super.key = const ValueKey('disk-panel'), required this.loader});
  final MaintenanceLoader loader;

  Future<void> _confirmClean(BuildContext context) async {
    final ok = await showConfirm(
      context,
      title: L.diskClean,
      body: L.diskConfirm(formatBytes(loader.selectedBytes), loader.selectedFiles),
      confirmLabel: L.diskConfirmOk,
      danger: true,
    );
    if (ok) await loader.clean();
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final disk = loader.disk;
    final canClean = !loader.cleaning && disk is Loaded<DiskScan> && loader.selectedFiles > 0;
    final result = loader.lastClean;
    return DashPanel(
      title: L.diskPanel,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: S.s3,
            runSpacing: S.s2,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(L.diskOlderThan, style: F.text(size: 12.5, color: p.muted)),
              Segmented<int>(
                value: loader.days,
                keyPrefix: 'disk-days',
                options: [for (final d in _days) SegmentOption(d, L.diskDays(d), id: '$d')],
                onChanged: loader.setDays,
              ),
            ],
          ),
          const SizedBox(height: S.s3),
          switch (disk) {
            Loading() => _Note(L.dashLoading),
            Failed(:final message) => _Note(L.diskFailed(message), bad: true),
            Loaded(:final value) => Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [for (final item in value.items) _DiskRow(item: item, loader: loader)],
            ),
          },
          const SizedBox(height: S.s3),
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: S.s3,
            runSpacing: S.s2,
            children: [
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 520),
                child: switch ((result, loader.cleanError)) {
                  (_, final String e) => _Note(L.rpOpFailed(e), bad: true),
                  (final CleanReport r, _) => Text(
                    L.diskResult(r.removedFiles, r.skippedInUse),
                    key: const ValueKey('disk-result'),
                    style: F.text(size: 12.5, color: p.fg2),
                  ),
                  _ => const SizedBox.shrink(),
                },
              ),
              PwButton(
                key: const ValueKey('disk-clean'),
                label: L.diskClean,
                icon: Icons.delete_outline,
                kind: ButtonKind.danger,
                onPressed: canClean ? () => _confirmClean(context) : null,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _DiskRow extends StatelessWidget {
  const _DiskRow({required this.item, required this.loader});
  final DiskItem item;
  final MaintenanceLoader loader;

  bool get _showProtected => item.id == DiskItemId.claudeCheckpoints || item.id == DiskItemId.claudeTranscripts;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final on = loader.checked.contains(item.id);
    final details = item.root == null
        ? L.diskNoFolder
        : [
            L.diskTotal(formatBytes(item.totalBytes)),
            L.diskRemovable(formatBytes(item.removableBytes), item.removableFiles),
            if (_showProtected && item.protectedFiles > 0) L.diskProtected(item.protectedFiles),
          ].join(' · ');
    return Padding(
      key: ValueKey('disk-row-${item.id.wire}'),
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        children: [
          Checkbox(
            key: ValueKey('disk-check-${item.id.wire}'),
            value: on,
            onChanged: loader.cleaning ? null : (v) => loader.toggle(item.id, v ?? false),
          ),
          const SizedBox(width: S.s2),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(L.diskItem(item.id), style: F.text(size: 13, weight: 510, color: p.fg)),
                Text(details, style: tabular(F.text(size: 11.5, color: p.muted))),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// worktree
// ---------------------------------------------------------------------------

class WorktreePanel extends StatelessWidget {
  const WorktreePanel({super.key = const ValueKey('worktree-panel'), required this.loader, required this.projects});
  final MaintenanceLoader loader;
  final List<ProjectSummary> projects;

  @override
  Widget build(BuildContext context) {
    final names = {for (final pr in projects) pr.id: pr.name};
    final wt = loader.worktrees;
    return DashPanel(
      title: L.wtPanel,
      child: switch (wt) {
        Loading() => _Note(L.dashLoading),
        Failed(:final message) => _Note(L.rpLoadFailed(message), bad: true),
        Loaded(:final value) when value.every((p) => p.worktrees.isEmpty) => _Note(L.wtNone),
        Loaded(:final value) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final pr in value)
              for (final w in pr.worktrees)
                _WorktreeRow(projectId: pr.projectId, project: names[pr.projectId] ?? pr.projectId, info: w, loader: loader),
          ],
        ),
      },
    );
  }
}

class _WorktreeRow extends StatelessWidget {
  const _WorktreeRow({required this.projectId, required this.project, required this.info, required this.loader});
  final String projectId;
  final String project;
  final WorktreeInfo info;
  final MaintenanceLoader loader;

  /// 정리를 막는 이유. 없으면 null (M6.1 `remove_worktree`와 같은 규칙).
  String? get _blocked => info.branch == null
      ? L.wtNoBranch
      : info.liveSession
      ? L.wtLive
      : info.dirty
      ? L.wtDirty
      : null;

  Future<void> _confirm(BuildContext context) async {
    final ok = await showConfirm(
      context,
      title: L.rpCleanup,
      body: L.rpCleanupConfirm(info.path),
      confirmLabel: L.rpCleanup,
      danger: true,
    );
    if (ok) await loader.removeWorktree(projectId, info.path);
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final blocked = _blocked;
    final error = loader.worktreeError(info.path);
    final busy = loader.isRemoving(info.path);
    Widget tag(String text, Color color) => Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(R.pill),
        border: Border.all(color: color.withValues(alpha: 0.4)),
      ),
      child: Text(text, style: F.text(size: 11, weight: 510, color: color)),
    );
    return Padding(
      key: ValueKey('wt-row-${info.path}'),
      padding: const EdgeInsets.symmetric(vertical: S.s1 + 2),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: S.s2,
                  runSpacing: 2,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      '$project · ${info.branch ?? L.wtNoBranch}',
                      style: F.text(size: 13, weight: 510, color: p.fg),
                    ),
                    if (info.merged) tag(L.wtMerged, p.accent),
                    if (blocked != null && info.branch != null) tag(blocked, p.muted),
                  ],
                ),
                Text(
                  info.path,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: F.code(size: 11.5, color: p.muted),
                ),
                if (error != null) _Note(L.rpOpFailed(error), bad: true),
              ],
            ),
          ),
          const SizedBox(width: S.s2),
          PwIconButton(
            key: ValueKey('wt-remove-${info.path}'),
            icon: Icons.delete_outline,
            tooltip: blocked ?? L.rpCleanup,
            onPressed: blocked != null || busy ? null : () => _confirm(context),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// pitwall
// ---------------------------------------------------------------------------

class PitwallPanel extends StatelessWidget {
  const PitwallPanel({super.key = const ValueKey('pitwall-panel'), required this.loader});
  final MaintenanceLoader loader;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final st = loader.status;
    final server = loader.serverMemory;
    Widget row(String label, String value, String key) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          Expanded(child: Text(label, style: F.text(size: 12.5, color: p.muted))),
          Text(value, key: ValueKey(key), style: tabular(F.text(size: 12.5, weight: 510, color: p.fg))),
        ],
      ),
    );
    return DashPanel(
      title: L.pwPanel,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          row(L.pwAppMemory, formatBytes(loader.appMemory), 'pw-app-memory'),
          switch (st) {
            Loading() => _Note(L.dashLoading),
            Failed(:final message) => _Note(L.dashFailed(message), bad: true),
            Loaded(:final value) => Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                row(L.pwServerMemory, server == null ? L.pwUnknown : formatBytes(server), 'pw-server-memory'),
                row(L.pwTerminals, L.pwTerminalsValue(value.ptysLive, value.ptysExited), 'pw-terminals'),
                row(L.pwRing, formatBytes(value.ringBytes), 'pw-ring'),
                row(L.pwSessions, L.pwSessionsValue(value.sessionsLive, value.sessionsEnded), 'pw-sessions'),
                row(L.pwUptime, L.pwUptimeValue(value.uptimeSecs), 'pw-uptime'),
              ],
            ),
          },
        ],
      ),
    );
  }
}
