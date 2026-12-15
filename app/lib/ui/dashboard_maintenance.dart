// 대시보드 자원 타일과 디스크 패널. 디스크 검사와 실시간 측정은 독립적으로 갱신한다.

import 'package:flutter/foundation.dart' show listEquals;
import 'package:material_ui/material_ui.dart';

import '../api/maintenance.dart';
import '../state/dashboard_resources.dart';
import '../i18n/strings.dart';
import '../state/maintenance_loader.dart';
import '../theme/tokens.dart';
import 'common.dart';
import 'dashboard.dart';
import 'dialog_kit.dart';

const _days = [1, 3, 5];

/// 체크포인트·대화 기록 줄의 기간.
const _historyDays = [1, 3, 5, 7];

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
// 타일
// ---------------------------------------------------------------------------

/// 실시간 측정으로 갱신되는 영역은 디스크 목록과 분리한다.
class MaintenanceTiles extends StatelessWidget {
  const MaintenanceTiles({super.key, required this.loader, required this.resources});
  final MaintenanceLoader loader;
  final DashboardResources resources;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final disk = loader.disk;
    final st = loader.status;
    final server = resources.memory?.$2 ?? loader.serverMemory;
    final app = resources.memory?.$1 ?? loader.appMemory;
    final status = st is Loaded<ServerStatus> ? st.value : null;
    Widget sub(String text) => Text(
      text,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: tabular(F.text(size: 11.5, color: p.muted)),
    );
    Widget trend(Widget label, Iterable<double?> data) {
      if (!resources.live || data.length < 2 || data.whereType<double>().isEmpty) return label;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          label,
          const SizedBox(height: 6),
          SizedBox(
            height: 26,
            width: double.infinity,
            child: CustomPaint(painter: _Trend(data.toList(), p)),
          ),
        ],
      );
    }

    Widget usage(String label, double? value, String hint, IconData icon) => StatTile(
      valueKey: 'tile-${label.toLowerCase()}',
      forestIcon: icon,
      label: label,
      value: value == null ? '–' : '${value.toStringAsFixed(1)}%',
      sub: trend(
        sub(value == null ? (resources.sampled ? L.resourceMissing : L.dashLoading) : hint),
        resources.history.map((x) => label == 'CPU' ? x.value.cpu : x.value.gpu),
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: S.s3,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.terminal_rounded, size: 16, color: p.muted),
                const SizedBox(width: 6),
                Flexible(
                  child: Text.rich(
                    TextSpan(
                      children: [
                        TextSpan(text: '${L.tileTerminals} '),
                        WidgetSpan(
                          child: Text(
                            status == null ? '–' : '${status.ptysLive}',
                            key: const ValueKey('tile-terminals'),
                            style: F.text(size: 13, color: p.fg),
                          ),
                        ),
                      ],
                    ),
                    style: F.text(size: 13, color: p.muted),
                  ),
                ),
                if (status != null) ...[
                  const SizedBox(width: 8),
                  Flexible(child: sub(L.tileTerminalsSub(status.ptysExited, L.pwUptimeValue(status.uptimeSecs)))),
                ],
              ],
            ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (resources.live) sub('${resources.interval.inSeconds}${L.resourceSeconds}  '),
                Text(L.resourceLive, style: F.text(size: 13, color: p.fg)),
                Switch(
                  key: const ValueKey('resource-live'),
                  value: resources.live,
                  onChanged: resources.setLive,
                  activeThumbColor: p.accent,
                ),
              ],
            ),
          ],
        ),
        const SizedBox(height: 8),
        DashGrid(
          minWidth: 170,
          children: [
            usage('CPU', resources.current.cpu, L.resourceApp, Icons.speed),
            usage('GPU', resources.current.gpu, L.resourceGpu, Icons.graphic_eq),
            StatTile(
              valueKey: 'tile-memory',
              forestIcon: Icons.memory_rounded,
              label: L.tileMemory,
              value: formatBytes(app + (server ?? 0)),
              sub: trend(
                sub(L.tileMemorySub(formatBytes(app), server == null ? L.pwUnknown : formatBytes(server))),
                resources.history.map((x) => x.memory.toDouble()),
              ),
            ),
            StatTile(
              valueKey: 'tile-removable',
              forestIcon: Icons.eco_outlined,
              label: L.tileRemovable,
              value: disk is Loaded<DiskScan>
                  ? approxText(formatBytes(loader.selectedBytes), loader.selectedApproximate)
                  : '–',
              good: disk is Loaded<DiskScan> && loader.selectedBytes > 0,
              highlight: loader.lastClean != null,
              sub: sub(L.tileRemovableSub(loader.selectedFiles, approx: loader.selectedApproximate)),
            ),
          ],
        ),
      ],
    );
  }
}

class _Trend extends CustomPainter {
  _Trend(this.values, this.palette);
  final List<double?> values;
  final Palette palette;
  @override
  void paint(Canvas canvas, Size size) {
    final max = values.whereType<double>().fold(1.0, (a, b) => a > b ? a : b);
    final paint = Paint()
      ..color = palette.accent
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round;
    Offset? last;
    for (var i = 0; i < values.length; i++) {
      final v = values[i];
      if (v == null) {
        last = null;
        continue;
      }
      final point = Offset(i * size.width / (values.length - 1), size.height - 2 - (size.height - 4) * v / max);
      if (palette.racing || palette.petTheme) {
        canvas.drawLine(Offset(point.dx, size.height), point, paint);
      } else if (last != null) {
        canvas.drawLine(last, point, paint);
      }
      last = point;
    }
  }

  @override
  bool shouldRepaint(_Trend oldDelegate) => palette != oldDelegate.palette || !listEquals(values, oldDelegate.values);
}

/// 서버가 상한에 걸려 세다 멈춘 값이면 앞에 "~" (설명 문장 없이).
String approxText(String value, bool approximate) => approximate ? '~$value' : value;

class DiskPanel extends StatelessWidget {
  const DiskPanel({super.key = const ValueKey('disk-panel'), required this.loader});
  final MaintenanceLoader loader;

  Future<void> _confirmClean(BuildContext context) async {
    final details = [
      loader.checked.map(L.diskItem).join(' · '),
      for (final id in loader.checked.where((id) => id.usesHistory)) L.diskItemHint(id),
    ];
    final ok = await showConfirm(
      context,
      title: L.diskClean,
      body: [
        L.diskConfirm(approxText(formatBytes(loader.selectedBytes), loader.selectedApproximate), loader.selectedFiles),
        ...details,
      ].join('\n'),
      confirmLabel: L.diskConfirmOk,
      danger: true,
    );
    if (ok) await loader.clean();
  }

  Widget _group(
    Palette p, {
    required String label,
    required String key,
    required List<int> options,
    required int value,
    required ValueChanged<int> onChanged,
    required List<DiskItem> items,
  }) => LayoutBuilder(
    builder: (context, box) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: S.s1, bottom: S.s1),
          child: Wrap(
            key: ValueKey('$key-group'),
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: S.s3,
            runSpacing: S.s1,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    key == 'disk-days' ? Icons.cleaning_services_outlined : Icons.history_rounded,
                    size: 16,
                    color: p.accent,
                  ),
                  const SizedBox(width: S.s1),
                  Text(label, style: F.text(size: 13, weight: 600, color: p.fg)),
                ],
              ),
              IgnorePointer(
                ignoring: loader.cleaning,
                child: Opacity(
                  opacity: loader.cleaning ? 0.5 : 1,
                  child: Segmented<int>(
                    wrap: true,
                    value: value,
                    keyPrefix: key,
                    semanticPrefix: '$label · ${L.diskOlderThan}',
                    // 좁은 창은 "N일"만(칸 넷이 들어가게).
                    options: [
                      for (final d in options)
                        SegmentOption(d, box.maxWidth < 560 ? L.diskDaysShort(d) : L.diskDays(d), id: '$d'),
                    ],
                    onChanged: onChanged,
                  ),
                ),
              ),
            ],
          ),
        ),
        for (final item in items) _DiskRow(item: item, loader: loader),
      ],
    ),
  );

  Widget _diskGroups(Palette p, DiskScan value) {
    final temporary = _group(
      p,
      label: L.diskGroupTemp,
      key: 'disk-days',
      options: _days,
      value: loader.days,
      onChanged: loader.setDays,
      items: [
        for (final i in value.items)
          if (!i.id.usesHistory) i,
      ],
    );
    final history = _group(
      p,
      label: L.diskGroupHistory,
      key: 'disk-history-days',
      options: _historyDays,
      value: loader.historyDays,
      onChanged: loader.setHistoryDays,
      items: [
        for (final i in value.items)
          if (i.id.usesHistory) i,
      ],
    );
    final stacked = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        temporary,
        Padding(
          padding: const EdgeInsets.symmetric(vertical: S.s2),
          child: Divider(height: 1, thickness: 1, color: p.line),
        ),
        history,
      ],
    );
    return LayoutBuilder(
      builder: (context, box) => box.maxWidth < 820
          ? stacked
          : Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: temporary),
                const SizedBox(width: 32),
                Expanded(child: history),
              ],
            ),
    );
  }

  /// [선택 항목 정리]가 꺼진 이유. 누를 수 있으면 null.
  String? _disabledReason(Load<DiskScan> disk) {
    if (loader.cleaning) return null; // 버튼이 "정리하는 중…"으로 말한다.
    if (disk is! Loaded<DiskScan>) return null; // 재는 중·실패는 위 줄이 이미 말한다.
    if (loader.checked.isEmpty) return L.diskNothingChecked;
    if (loader.selectedFiles == 0) {
      // 체크한 줄이 모두 체크포인트·대화 기록이면 그 기간으로 말한다.
      return L.diskNothingOld(loader.checked.every((id) => id.usesHistory) ? loader.historyDays : loader.days);
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final disk = loader.disk;
    final canClean = !loader.cleaning && disk is Loaded<DiskScan> && loader.selectedFiles > 0;
    final result = loader.lastClean;
    return DashPanel(
      title: L.diskPanel,
      trailing: Text(L.diskLegend, style: F.text(size: 12, color: p.muted)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (disk case Loaded<DiskScan>(:final value)) _DiskSummary(value.items),
          switch (disk) {
            Loading() => _Note(L.diskLoading),
            Failed(:final message) => _Note(L.diskFailed(message), bad: true),
            // 두 묶음, 묶음마다 기간(2026-12-05 사용자 선택): 임시 파일(1/3/5일), 대화·되돌리기(1/3/5/7일, 기본 7).
            Loaded(:final value) => _diskGroups(p, value),
          },
          const SizedBox(height: S.s3),
          // 아래 줄: 결과·안내 → [선택 항목 정리].
          Align(
            alignment: Alignment.centerRight,
            child: Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: S.s3,
              runSpacing: S.s2,
              children: [
                // 버튼 왼쪽 한 줄: 결과 자세히 · 실패 이유 · 버튼이 꺼진 이유.
                switch ((result, loader.cleanError)) {
                  (_, final String e) => KeyedSubtree(key: const ValueKey('disk-error'), child: _Note(e, bad: true)),
                  (final CleanReport r, _) => Text(
                    L.diskFreedDetail(r.removedFiles, r.skippedInUse),
                    key: const ValueKey('disk-result-detail'),
                    style: tabular(F.text(size: 12.5, color: p.muted)),
                  ),
                  _ => switch (_disabledReason(disk)) {
                    final String why => KeyedSubtree(key: const ValueKey('disk-clean-why'), child: _Note(why)),
                    null => const SizedBox.shrink(),
                  },
                },
                // 버튼 자리 하나가 상태를 말한다: 정리 → 정리하는 중 → 비움(초록) / 실패·다시 시도(빨강).
                // 움직이는 표시는 없다(바뀔 때 한 번만 그린다).
                if (loader.cleaning)
                  PwButton(
                    key: const ValueKey('disk-cleaning'),
                    label: L.diskCleaning,
                    icon: Icons.hourglass_empty_rounded,
                    kind: ButtonKind.secondary,
                    onPressed: null,
                  )
                else if (result != null)
                  _FreedChip(key: const ValueKey('disk-result'), size: formatBytes(result.removedBytes))
                else if (loader.cleanError != null)
                  PwButton(
                    key: const ValueKey('disk-retry'),
                    label: L.diskRetry,
                    icon: Icons.error_outline_rounded,
                    kind: ButtonKind.danger,
                    onPressed: () => _confirmClean(context),
                  )
                else
                  PwButton(
                    key: const ValueKey('disk-clean'),
                    label: canClean
                        ? L.diskCleanSized(approxText(formatBytes(loader.selectedBytes), loader.selectedApproximate))
                        : L.diskClean,
                    icon: Icons.delete_outline,
                    kind: ButtonKind.danger,
                    onPressed: canClean ? () => _confirmClean(context) : null,
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 검사한 항목만 분류하고 실제 디스크 전체 크기와 구분한다.
class _DiskSummary extends StatelessWidget {
  const _DiskSummary(this.items);
  final List<DiskItem> items;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final total = items.fold(0, (s, i) => s + i.totalBytes);
    final groups = <String, int>{};
    for (final i in items) {
      final name = switch (i.id) {
        DiskItemId.codexCache || DiskItemId.codexTranscripts => 'Codex',
        DiskItemId.temp || DiskItemId.pitwallBackups => L.diskItem(i.id),
        _ => 'Claude Code',
      };
      groups.update(name, (n) => n + i.totalBytes, ifAbsent: () => i.totalBytes);
    }
    final colors = [p.accent, p.ok, p.hot, p.muted];
    final entries = groups.entries.toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 10,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(L.tileDisk, style: F.text(size: 13, color: p.fg)),
            Text(
              approxText(formatBytes(total), items.any((i) => i.approximate)),
              key: const ValueKey('tile-disk'),
              style: F.text(size: 16, weight: 650, color: p.fg),
            ),
            Text(L.tileDiskSub, style: F.text(size: 11.5, color: p.muted)),
          ],
        ),
        const SizedBox(height: 10),
        ClipRRect(
          borderRadius: BorderRadius.circular(p.racing ? 1 : 8),
          child: SizedBox(
            height: 9,
            child: Row(
              children: [
                for (final (idx, e) in entries.indexed)
                  if (e.value > 0)
                    Expanded(
                      flex: e.value,
                      child: ColoredBox(color: colors[idx], child: const SizedBox.expand()),
                    ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 18,
          runSpacing: 6,
          children: [
            for (final (idx, e) in entries.indexed)
              Text.rich(
                TextSpan(
                  children: [
                    TextSpan(
                      text: '●  ',
                      style: TextStyle(color: colors[idx]),
                    ),
                    TextSpan(text: '${e.key}   ${formatBytes(e.value)}'),
                    if (total > 0)
                      TextSpan(
                        text: '  ${(100 * e.value / total).round()}%',
                        style: TextStyle(color: p.muted),
                      ),
                  ],
                ),
                style: F.text(size: 12, color: p.fg),
              ),
          ],
        ),
        const SizedBox(height: 14),
        Divider(height: 1, color: p.line),
        const SizedBox(height: 8),
      ],
    );
  }
}

class _DiskRow extends StatelessWidget {
  const _DiskRow({required this.item, required this.loader});
  final DiskItem item;
  final MaintenanceLoader loader;

  bool get _showProtected => item.id.usesHistory;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final on = loader.checked.contains(item.id);
    final share = item.totalBytes == 0 ? 0.0 : (item.removableBytes / item.totalBytes).clamp(0.0, 1.0);
    String size(int bytes) => approxText(formatBytes(bytes), item.approximate);
    final numbers = item.root == null
        ? L.diskNoFolder
        : [
            // 지울 게 없으면 "0 B / 4.2 GB" 대신 왜 0인지 말한다.
            if (item.removableFiles == 0)
              L.diskNoneOld(loader.periodOf(item.id), size(item.totalBytes))
            else
              '${size(item.removableBytes)} / ${size(item.totalBytes)}',
            if (_showProtected && item.protectedFiles > 0) L.diskProtected(item.protectedFiles),
          ].join(' · ');
    final name = TextButton(
      key: ValueKey('disk-detail-${item.id.wire}'),
      style: TextButton.styleFrom(
        padding: EdgeInsets.zero,
        minimumSize: Size.zero,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      onPressed: () => showDialog<void>(
        context: context,
        builder: (ctx) => PwDialog(
          title: L.diskItem(item.id),
          onClose: () => Navigator.of(ctx).pop(),
          child: Column(
            key: ValueKey('disk-breakdown-${item.id.wire}'),
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(L.diskItemHint(item.id), style: F.text(size: 13, color: p.muted)),
              const SizedBox(height: 16),
              for (final (label, bytes, count) in [
                (L.resourceRemove, item.removableBytes, item.removableFiles),
                (L.resourceKeep, item.totalBytes - item.removableBytes, item.totalFiles - item.removableFiles),
              ])
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Text(
                    '$label   ${size(bytes)}  ·  ${L.diskFileCount(count)}',
                    style: F.text(size: 14, color: p.fg),
                  ),
                ),
            ],
          ),
        ),
      ),
      child: Tooltip(
        message: L.resourceDetails,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: Text(L.diskItem(item.id), style: F.text(size: 13, weight: 510, color: p.fg)),
            ),
            Icon(Icons.chevron_right_rounded, size: 16, color: p.muted),
          ],
        ),
      ),
    );
    final hint = Text(
      L.diskItemHint(item.id),
      key: ValueKey('disk-hint-${item.id.wire}'),
      style: F.text(size: 11.5, color: p.muted),
    );
    final bar = ClipRRect(
      borderRadius: BorderRadius.circular(4),
      child: SizedBox(
        height: 8,
        child: Stack(
          fit: StackFit.expand,
          children: [
            ColoredBox(color: p.line), // 칸(전체)이 보여야 채운 막대가 비율로 읽힌다
            FractionallySizedBox(
              key: ValueKey('disk-bar-${item.id.wire}'),
              alignment: Alignment.centerLeft,
              widthFactor: share,
              child: ColoredBox(color: on ? p.accent : p.muted.withValues(alpha: 0.5)),
            ),
          ],
        ),
      ),
    );
    final picked = loader.cleanedIds.contains(item.id);
    final Widget? mark = switch (()) {
      _ when loader.cleaning && on => null,
      _ when picked && loader.lastClean != null => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.check_rounded, size: 13, color: p.ok),
          const SizedBox(width: 3),
          Text(L.diskRowCleaned, style: F.text(size: 11.5, weight: 590, color: p.ok)),
        ],
      ),
      _ when picked && loader.cleanError != null => Text(
        L.diskRowFailed,
        style: F.text(size: 11.5, weight: 590, color: p.bad),
      ),
      _ => null,
    };
    final Widget value = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (mark != null) ...[
          KeyedSubtree(key: ValueKey('disk-mark-${item.id.wire}'), child: mark),
          const SizedBox(width: S.s2),
        ],
        Flexible(
          child: Text(
            loader.cleaning && on ? L.diskRowCleaning : numbers,
            key: ValueKey('disk-value-${item.id.wire}'),
            textAlign: TextAlign.right,
            style: tabular(F.text(size: 12, color: p.muted)),
          ),
        ),
      ],
    );
    // 칸 폭을 고정하지 않는다: 첫 줄 이름(왼쪽)·숫자(오른쪽), 둘째 줄 설명, 그 아래 막대.
    // 자리가 모자라면 말줄임 없이 다음 줄로 넘긴다.
    // 정리하는 동안 체크 안 한 줄은 흐리게(이번 정리와 상관없음).
    return Opacity(
      key: ValueKey('disk-row-${item.id.wire}'),
      opacity: loader.cleaning && !on ? 0.45 : 1,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 5),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Checkbox(
              key: ValueKey('disk-check-${item.id.wire}'),
              value: on,
              onChanged: loader.cleaning ? null : (v) => loader.toggle(item.id, v ?? false),
            ),
            const SizedBox(width: S.s2),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Wrap(
                      alignment: WrapAlignment.spaceBetween,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: S.s3,
                      runSpacing: 2,
                      children: [name, value],
                    ),
                    const SizedBox(height: 2),
                    hint,
                    const SizedBox(height: 6),
                    bar,
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 정리 직후 버튼 자리: 초록 "✓ N 비움". 누를 수 없다(기간·체크를 바꾸거나 새로고침하면 버튼으로 돌아간다).
class _FreedChip extends StatelessWidget {
  const _FreedChip({super.key, required this.size});
  final String size;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
        color: p.okBg,
        borderRadius: BorderRadius.circular(R.sm),
        border: Border.all(color: p.ok.withValues(alpha: 0.35)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.check_rounded, size: 15, color: p.ok),
          const SizedBox(width: S.s1 + 2),
          Text(L.diskFreed(size), style: tabular(F.text(size: 13, weight: 590, color: p.ok))),
        ],
      ),
    );
  }
}
