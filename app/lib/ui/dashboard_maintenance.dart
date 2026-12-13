// M6.9 대시보드 본: 큰 숫자 타일 4개와 디스크 패널.
// 상태는 MaintenanceLoader 하나가 갖고, 여기는 그리기와 확인 창만 한다.

import 'package:material_ui/material_ui.dart';

import '../api/maintenance.dart';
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

/// 지울 수 있음 · 디스크 사용 · 메모리 · 터미널. 아직 못 쟀으면 "–".
class MaintenanceTiles extends StatelessWidget {
  const MaintenanceTiles({super.key, required this.loader});
  final MaintenanceLoader loader;

  static const _dash = '–';

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final disk = loader.disk;
    final st = loader.status;
    final items = disk is Loaded<DiskScan> ? disk.value.items : const <DiskItem>[];
    final scanned = disk is Loaded<DiskScan>;
    final total = items.fold(0, (s, i) => s + i.totalBytes);
    final server = loader.serverMemory;
    final status = st is Loaded<ServerStatus> ? st.value : null;
    Widget sub(String text) => Text(
      text,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: tabular(F.text(size: 11.5, color: p.muted)),
    );
    return DashGrid(
      minWidth: 170,
      children: [
        StatTile(
          valueKey: 'tile-removable',
          forestIcon: Icons.eco_outlined,
          label: L.tileRemovable,
          value: scanned ? approxText(formatBytes(loader.selectedBytes), loader.selectedApproximate) : _dash,
          good: scanned && loader.selectedBytes > 0,
          highlight: loader.lastClean != null,
          sub: sub(L.tileRemovableSub(loader.selectedFiles, approx: loader.selectedApproximate)),
        ),
        StatTile(
          valueKey: 'tile-disk',
          forestIcon: Icons.storage_rounded,
          label: L.tileDisk,
          value: scanned ? approxText(formatBytes(total), items.any((i) => i.approximate)) : _dash,
          sub: sub(L.tileDiskSub),
        ),
        StatTile(
          valueKey: 'tile-memory',
          forestIcon: Icons.memory_rounded,
          label: L.tileMemory,
          value: formatBytes(loader.appMemory + (server ?? 0)),
          sub: sub(L.tileMemorySub(formatBytes(loader.appMemory), server == null ? L.pwUnknown : formatBytes(server))),
        ),
        StatTile(
          valueKey: 'tile-terminals',
          forestIcon: Icons.terminal_rounded,
          label: L.tileTerminals,
          value: status == null ? _dash : '${status.ptysLive}',
          sub: sub(status == null ? '' : L.tileTerminalsSub(status.ptysExited, L.pwUptimeValue(status.uptimeSecs))),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// 디스크
// ---------------------------------------------------------------------------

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
                Icon(key == 'disk-days' ? Icons.cleaning_services_outlined : Icons.history_rounded, size: 16, color: p.accent),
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
      items: [for (final i in value.items) if (!i.id.usesHistory) i],
    );
    final history = _group(
      p,
      label: L.diskGroupHistory,
      key: 'disk-history-days',
      options: _historyDays,
      value: loader.historyDays,
      onChanged: loader.setHistoryDays,
      items: [for (final i in value.items) if (i.id.usesHistory) i],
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
              children: [Expanded(child: temporary), const SizedBox(width: 32), Expanded(child: history)],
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

/// 체크박스 · 이름 · 막대(전체 대비 지울 수 있는 양) · "지울 수 있음 / 전체".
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
    final name = Text(L.diskItem(item.id), style: F.text(size: 13, weight: 510, color: p.fg));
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
      _ when picked && loader.cleanError != null =>
        Text(L.diskRowFailed, style: F.text(size: 11.5, weight: 590, color: p.bad)),
      _ => null,
    };
    final Widget value = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (mark != null) ...[KeyedSubtree(key: ValueKey('disk-mark-${item.id.wire}'), child: mark), const SizedBox(width: S.s2)],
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

