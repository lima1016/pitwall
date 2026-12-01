// M6.9 대시보드 본문 (DESIGN.md 9장 M6.9 "앱 화면"): 큰 숫자 타일 4개와 디스크 패널.
// 상태는 MaintenanceLoader 하나가 갖고, 여기는 그리기와 확인 창만 한다.

import 'package:material_ui/material_ui.dart';

import '../api/maintenance.dart';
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
      style: tabular(F.text(size: 11.5, color: p.faint)),
    );
    return DashGrid(
      minWidth: 170,
      equalHeight: true,
      children: [
        StatTile(
          valueKey: 'tile-removable',
          label: L.tileRemovable,
          value: scanned ? formatBytes(loader.selectedBytes) : _dash,
          good: scanned && loader.selectedBytes > 0,
          sub: sub(L.tileRemovableSub(loader.selectedFiles)),
        ),
        StatTile(
          valueKey: 'tile-disk',
          label: L.tileDisk,
          value: scanned ? formatBytes(total) : _dash,
          sub: sub(L.tileDiskSub),
        ),
        StatTile(
          valueKey: 'tile-memory',
          label: L.tileMemory,
          value: formatBytes(loader.appMemory + (server ?? 0)),
          sub: sub(L.tileMemorySub(formatBytes(loader.appMemory), server == null ? L.pwUnknown : formatBytes(server))),
        ),
        StatTile(
          valueKey: 'tile-terminals',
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

  /// [선택 항목 정리]가 꺼진 이유. 누를 수 있으면 null.
  String? _disabledReason(Load<DiskScan> disk) {
    if (loader.cleaning) return L.diskCleaning;
    if (disk is! Loaded<DiskScan>) return null; // 재는 중·실패는 위 줄이 이미 말한다.
    if (loader.checked.isEmpty) return L.diskNothingChecked;
    if (loader.selectedFiles == 0) return L.diskNothingOld(loader.days);
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final disk = loader.disk;
    final canClean =!loader.cleaning && disk is Loaded<DiskScan> && loader.selectedFiles > 0;
    final result = loader.lastClean;
    return DashPanel(
      title: L.diskPanel,
      trailing: Segmented<int>(
        value: loader.days,
        keyPrefix: 'disk-days',
        semanticPrefix: L.diskOlderThan,
        options: [for (final d in _days) SegmentOption(d, L.diskDays(d), id: '$d')],
        onChanged: loader.setDays,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          switch (disk) {
            Loading() => _Note(L.diskLoading),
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
              switch ((result, loader.cleanError)) {
                (_, final String e) => _Note(L.rpOpFailed(e), bad: true),
                (final CleanReport r, _) => Text(
                  L.diskResult(r.removedFiles, r.skippedInUse),
                  key: const ValueKey('disk-result'),
                  style: F.text(size: 12.5, color: p.fg2),
                ),
                // 버튼이 꺼져 있으면 왜인지 한 줄 (고장처럼 보이지 않게).
                _ => switch (_disabledReason(disk)) {
                  final String why => KeyedSubtree(key: const ValueKey('disk-clean-why'), child: _Note(why)),
                  null => const SizedBox.shrink(),
                },
              },
              PwButton(
                key: const ValueKey('disk-clean'),
                label: canClean ? L.diskCleanSized(formatBytes(loader.selectedBytes)) : L.diskClean,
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

/// 체크박스 · 이름 · 막대(전체 대비 지울 수 있는 양) · "지울 수 있음 / 전체".
class _DiskRow extends StatelessWidget {
  const _DiskRow({required this.item, required this.loader});
  final DiskItem item;
  final MaintenanceLoader loader;

  bool get _showProtected => item.id == DiskItemId.claudeCheckpoints || item.id == DiskItemId.claudeTranscripts;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final on = loader.checked.contains(item.id);
    final share = item.totalBytes == 0 ? 0.0 : (item.removableBytes / item.totalBytes).clamp(0.0, 1.0);
    final numbers = item.root == null
        ? L.diskNoFolder
        : [
            // 지울 게 없으면 "0 B / 4.2 GB" 대신 왜 0인지 말한다.
            if (item.removableFiles == 0)
              L.diskNoneOld(loader.days, formatBytes(item.totalBytes))
            else
              '${formatBytes(item.removableBytes)} / ${formatBytes(item.totalBytes)}',
            if (_showProtected && item.protectedFiles > 0) L.diskProtected(item.protectedFiles),
          ].join(' · ');
    final name = Text(
      L.diskItem(item.id),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: F.text(size: 13, weight: 510, color: p.fg),
    );
    final bar = ClipRRect(
      borderRadius: BorderRadius.circular(4),
      child: SizedBox(
        height: 8,
        child: Stack(
          fit: StackFit.expand,
          children: [
            ColoredBox(color: p.fill),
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
    final value = Text(
      numbers,
      key: ValueKey('disk-value-${item.id.wire}'),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: tabular(F.code(size: 11.5, color: p.muted)),
    );
    return Padding(
      key: ValueKey('disk-row-${item.id.wire}'),
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: LayoutBuilder(
        builder: (context, box) {
          final check = Checkbox(
            key: ValueKey('disk-check-${item.id.wire}'),
            value: on,
            onChanged: loader.cleaning ? null : (v) => loader.toggle(item.id, v ?? false),
          );
          // 넓으면 한 줄(이름 · 막대 · 숫자), 좁으면 이름 줄 아래에 막대와 숫자.
          if (box.maxWidth >= 560) {
            return Row(
              children: [
                check,
                const SizedBox(width: S.s2),
                SizedBox(width: 168, child: name),
                const SizedBox(width: S.s3),
                Expanded(child: bar),
                const SizedBox(width: S.s3),
                SizedBox(width: 190, child: Align(alignment: Alignment.centerRight, child: value)),
              ],
            );
          }
          return Row(
            children: [
              check,
              const SizedBox(width: S.s2),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [name, const SizedBox(height: 4), bar, const SizedBox(height: 2), value],
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}
