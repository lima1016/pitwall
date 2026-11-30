// 펫 관리 (DESIGN.md 8.1 "펫 (앱)" 관리). 상단 바의 펫 버튼 → "펫" 창.
// 켜기/끄기, 위치, 크기, 말풍선, 펫 목록(고르기·이름 바꾸기·삭제), 상태별 그림, 최대 파일 크기, [SVG 가져오기…].

import 'package:material_ui/material_ui.dart';

import '../i18n/ko.dart';
import '../theme/tokens.dart';
import '../ui/common.dart';
import '../ui/dialog_kit.dart';
import '../ui/sidebar.dart' show Sidebar;
import 'pet_controller.dart';
import 'pet_figure.dart';
import 'pet_overlay.dart';
import 'pet_settings.dart';

/// 상단 바 버튼. [PetScope]가 없으면(테스트·펫 없는 셸) 아무것도 그리지 않는다.
class PetMenuButton extends StatelessWidget {
  const PetMenuButton({super.key});

  @override
  Widget build(BuildContext context) {
    final pet = PetScope.maybeOf(context);
    if (pet == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(right: S.s2),
      child: PwIconButton(
        key: const ValueKey('pet-menu'),
        icon: pet.settings.enabled ? Icons.pets : Icons.pets_outlined,
        tooltip: Ko.petMenuTooltip,
        onPressed: () => showPetDialog(context, pet),
      ),
    );
  }
}

Future<void> showPetDialog(BuildContext context, PetController pet) => showDialog<void>(
  context: context,
  builder: (ctx) => PetDialog(pet: pet),
);

/// 사이드바 위치에서 펫이 보이는 최대 크기(사이드바 폭 - 양쪽 여백).
final int _sidebarCap = (Sidebar.width - petEdge * 2).toInt();

String petSlotLabel(PetSlot s) => switch (s) {
  PetSlot.base => Ko.petSlotBase,
  PetSlot.idle => Ko.petSlotIdle,
  PetSlot.working => Ko.petSlotWorking,
  PetSlot.waiting => Ko.petSlotWaiting,
  PetSlot.done => Ko.petSlotDone,
};

class PetDialog extends StatefulWidget {
  const PetDialog({super.key, required this.pet});
  final PetController pet;

  @override
  State<PetDialog> createState() => _PetDialogState();
}

class _PetDialogState extends State<PetDialog> {
  /// 썸네일(기본 그림) 캐시. 파일을 매번 다시 읽지 않는다.
  final _thumbs = <String, Future<String?>>{};

  PetController get pet => widget.pet;

  Future<String?> _thumb(String id) => _thumbs.putIfAbsent(id, () => pet.preview(id, PetSlot.base));

  Future<void> _rename(PetEntry e) async {
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => _RenameDialog(initial: e.name),
    );
    if (name != null) pet.rename(e.id, name);
  }

  Future<void> _delete(PetEntry e) async {
    final ok = await showConfirm(
      context,
      title: Ko.petDelete,
      body: Ko.petDeleteConfirm(e.name),
      confirmLabel: Ko.petDelete,
      danger: true,
    );
    if (!ok) return;
    _thumbs.remove(e.id);
    await pet.delete(e.id);
  }

  @override
  Widget build(BuildContext context) {
    return PwDialog(
      title: Ko.petTitle,
      width: 560,
      closeTooltip: Ko.petClose,
      onClose: () => Navigator.of(context).pop(),
      child: ListenableBuilder(
        listenable: pet,
        builder: (context, _) {
          final p = context.pal;
          final s = pet.settings;
          final error = pet.error;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _ToggleRow(
                key: const ValueKey('pet-enabled'),
                title: Ko.petEnabled,
                hint: Ko.petEnabledHint,
                value: s.enabled,
                onChanged: pet.setEnabled,
              ),
              const SizedBox(height: S.s3),
              Opacity(
                opacity: s.enabled ? 1 : 0.5,
                child: IgnorePointer(
                  ignoring: !s.enabled,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          SizedBox(width: 88, child: FieldLabel(Ko.petPosition)),
                          _Segment<PetPosition>(
                            value: s.position,
                            options: const [
                              (PetPosition.sidebar, Ko.petPosSidebar, Icons.view_sidebar_outlined),
                              (PetPosition.corner, Ko.petPosCorner, Icons.south_east),
                            ],
                            onChanged: pet.setPosition,
                          ),
                        ],
                      ),
                      const SizedBox(height: S.s2),
                      Row(
                        children: [
                          SizedBox(width: 88, child: FieldLabel(Ko.petSize)),
                          Expanded(
                            child: SliderTheme(
                              data: SliderThemeData(
                                activeTrackColor: p.accent,
                                inactiveTrackColor: p.line,
                                thumbColor: p.accent,
                                overlayColor: p.ring.withValues(alpha: 0.2),
                                trackHeight: 3,
                                activeTickMarkColor: const Color(0x00000000),
                                inactiveTickMarkColor: const Color(0x00000000),
                              ),
                              child: Slider(
                                key: const ValueKey('pet-size'),
                                min: minPetSize.toDouble(),
                                max: maxPetSize.toDouble(),
                                divisions: (maxPetSize - minPetSize) ~/ 8,
                                value: s.size.toDouble(),
                                label: Ko.petSizeValue(s.size),
                                onChanged: (v) => pet.setSize(v.round()),
                              ),
                            ),
                          ),
                          SizedBox(
                            width: 48,
                            child: Text(
                              Ko.petSizeValue(s.size),
                              textAlign: TextAlign.right,
                              style: F.code(size: 12, color: p.fg2),
                            ),
                          ),
                        ],
                      ),
                      if (s.position == PetPosition.sidebar && s.size > _sidebarCap)
                        Padding(
                          key: const ValueKey('pet-size-cap'),
                          padding: const EdgeInsets.only(left: 88, top: S.s1),
                          child: Text(
                            Ko.petSizeSidebarCap(_sidebarCap),
                            style: F.text(size: 11, color: p.muted),
                          ),
                        ),
                      const SizedBox(height: S.s2),
                      _ToggleRow(
                        key: const ValueKey('pet-bubble-toggle'),
                        title: Ko.petBubble,
                        hint: Ko.petBubbleHint,
                        value: s.bubble,
                        onChanged: pet.setBubble,
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: S.s3),
              Divider(height: 1, color: p.lineSoft),
              const SizedBox(height: S.s3),
              const Label(Ko.petList, upper: true),
              const SizedBox(height: S.s2),
              _PetTile(
                key: const ValueKey('pet-tile-builtin'),
                name: Ko.petBuiltinName,
                selected: s.selected == null,
                thumb: builtinPetPicture(36),
                onSelect: () => pet.select(null),
              ),
              for (final e in s.pets) ...[
                const SizedBox(height: S.s1 + 2),
                _PetTile(
                  key: ValueKey('pet-tile-${e.id}'),
                  name: e.name,
                  selected: s.selected == e.id,
                  thumb: FutureBuilder<String?>(
                    future: _thumb(e.id),
                    builder: (context, snap) => petPicture(snap.data, 36),
                  ),
                  onSelect: () => pet.select(e.id),
                  onRename: () => _rename(e),
                  onDelete: pet.busy ? null : () => _delete(e),
                  slots: s.selected == e.id ? _SlotList(pet: pet, entry: e) : null,
                ),
              ],
              const SizedBox(height: S.s3),
              Row(
                key: const ValueKey('pet-max-svg'),
                children: [
                  SizedBox(width: 88, child: FieldLabel(Ko.petMaxSvg)),
                  _Segment<int>(
                    value: s.maxSvgKb,
                    options: [for (final kb in petSvgLimitChoicesKb) (kb, Ko.petSvgSize(kb * 1024), null)],
                    onChanged: pet.setMaxSvgKb,
                  ),
                ],
              ),
              const SizedBox(height: S.s2),
              Row(
                children: [
                  PwButton(
                    key: const ValueKey('pet-import'),
                    label: pet.busy ? Ko.petImporting : Ko.petImport,
                    icon: Icons.upload_file,
                    onPressed: pet.canImport && !pet.busy ? pet.importNew : null,
                  ),
                  const SizedBox(width: S.s3),
                  Expanded(child: Text(Ko.petImportHint(Ko.petSvgSize(s.maxSvgBytes)), style: F.text(size: 11, color: p.muted, height: 1.4))),
                ],
              ),
              if (error != null) ...[
                const SizedBox(height: S.s2),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(child: InlineError(error)),
                    PwIconButton(icon: Icons.close, tooltip: Ko.errorClose, onPressed: pet.clearError),
                  ],
                ),
              ],
            ],
          );
        },
      ),
    );
  }
}

class _ToggleRow extends StatelessWidget {
  const _ToggleRow({super.key, required this.title, required this.hint, required this.value, required this.onChanged});
  final String title;
  final String hint;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: F.text(size: 13, weight: 510, color: p.fg)),
              const SizedBox(height: 2),
              Text(hint, style: F.text(size: 11, color: p.muted, height: 1.4)),
            ],
          ),
        ),
        const SizedBox(width: S.s3),
        Semantics(
          label: title,
          child: Switch(
            value: value,
            onChanged: onChanged,
            activeThumbColor: p.onBrand,
            activeTrackColor: p.brand,
            inactiveThumbColor: p.muted,
            inactiveTrackColor: p.fillHover,
            trackOutlineColor: WidgetStatePropertyAll(p.line),
          ),
        ),
      ],
    );
  }
}

/// 테마 전환과 같은 모양의 작은 세그먼트 컨트롤.
class _Segment<T> extends StatelessWidget {
  const _Segment({required this.value, required this.options, required this.onChanged});
  final T value;
  final List<(T, String, IconData?)> options;
  final ValueChanged<T> onChanged;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Container(
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        color: p.fillHover,
        borderRadius: BorderRadius.circular(R.pill),
        border: Border.all(color: p.line),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final (v, label, icon) in options)
            PwPressable(
              key: ValueKey('pet-seg-$v'),
              onPressed: () => onChanged(v),
              selected: v == value,
              semanticLabel: label,
              color: v == value ? p.surface : const Color(0x00000000),
              borderColor: v == value ? p.line : null,
              radius: R.pill,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (icon != null) ...[
                    Icon(icon, size: 13, color: v == value ? p.accent : p.muted),
                    const SizedBox(width: S.s1),
                  ],
                  Text(
                    label,
                    style: F.text(size: 12, weight: v == value ? 590 : 400, color: v == value ? p.fg : p.muted),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _PetTile extends StatelessWidget {
  const _PetTile({
    super.key,
    required this.name,
    required this.selected,
    required this.thumb,
    required this.onSelect,
    this.onRename,
    this.onDelete,
    this.slots,
  });
  final String name;
  final bool selected;
  final Widget thumb;
  final VoidCallback onSelect;
  final VoidCallback? onRename;
  final VoidCallback? onDelete;
  final Widget? slots;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Container(
      decoration: BoxDecoration(
        color: p.fill,
        borderRadius: BorderRadius.circular(R.md),
        border: Border.all(color: selected ? p.accent.withValues(alpha: 0.6) : p.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          PwPressable(
            onPressed: selected ? null : onSelect,
            selected: selected,
            semanticLabel: selected ? '$name, ${Ko.petInUse}' : '$name, ${Ko.petUse}',
            radius: R.md,
            padding: const EdgeInsets.symmetric(horizontal: S.s2 + 2, vertical: S.s2),
            child: Row(
              children: [
                Container(
                  width: 44,
                  height: 44,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(color: p.bg, borderRadius: BorderRadius.circular(R.sm)),
                  child: SizedBox.square(dimension: 36, child: thumb),
                ),
                const SizedBox(width: S.s3),
                Expanded(
                  child: Text(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: F.text(size: 13, weight: selected ? 590 : 400, color: p.fg),
                  ),
                ),
                if (selected)
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                    decoration: BoxDecoration(
                      color: p.accent.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(R.pill),
                    ),
                    child: Text(Ko.petInUse, style: F.text(size: 11, weight: 510, color: p.accent)),
                  )
                else
                  Text(Ko.petUse, style: F.text(size: 12, color: p.muted)),
                if (onRename != null) ...[
                  const SizedBox(width: S.s2),
                  PwIconButton(icon: Icons.edit_outlined, tooltip: Ko.petRename, onPressed: onRename),
                ],
                if (onRename != null)
                  PwIconButton(icon: Icons.delete_outline, tooltip: Ko.petDelete, onPressed: onDelete),
              ],
            ),
          ),
          ?slots,
        ],
      ),
    );
  }
}

/// 고른 펫의 상태별 그림 칸 4개.
class _SlotList extends StatelessWidget {
  const _SlotList({required this.pet, required this.entry});
  final PetController pet;
  final PetEntry entry;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Container(
      padding: const EdgeInsets.fromLTRB(S.s3, S.s2, S.s2, S.s2),
      decoration: BoxDecoration(border: Border(top: BorderSide(color: p.lineSoft))),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Label(Ko.petSlots),
          const SizedBox(height: S.s1),
          for (final slot in PetSlot.values.where((s) => s != PetSlot.base))
            Padding(
              key: ValueKey('pet-slot-${slot.wire}'),
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Row(
                children: [
                  SizedBox(width: 64, child: Text(petSlotLabel(slot), style: F.text(size: 12, color: p.fg2))),
                  Icon(
                    entry.slots.contains(slot) ? Icons.check_circle : Icons.radio_button_unchecked,
                    size: 13,
                    color: entry.slots.contains(slot) ? p.ok : p.faint,
                  ),
                  const SizedBox(width: S.s1 + 2),
                  Expanded(
                    child: Text(
                      entry.slots.contains(slot) ? slot.fileName : Ko.petSlotNone,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: entry.slots.contains(slot)
                          ? F.code(size: 11, color: p.fg2)
                          : F.text(size: 11, color: p.muted),
                    ),
                  ),
                  if (entry.slots.contains(slot))
                    _SmallLink(label: Ko.petSlotClear, onPressed: pet.busy ? null : () => pet.clearSlot(entry.id, slot)),
                  _SmallLink(
                    label: Ko.petSlotImport,
                    onPressed: pet.busy || !pet.canImport ? null : () => pet.importSlot(entry.id, slot),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _SmallLink extends StatelessWidget {
  const _SmallLink({required this.label, required this.onPressed});
  final String label;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return PwPressable(
      onPressed: onPressed,
      semanticLabel: label,
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      child: Text(label, style: F.text(size: 12, weight: 510, color: onPressed == null ? p.faint : p.accent)),
    );
  }
}

class _RenameDialog extends StatefulWidget {
  const _RenameDialog({required this.initial});
  final String initial;

  @override
  State<_RenameDialog> createState() => _RenameDialogState();
}

class _RenameDialogState extends State<_RenameDialog> {
  late final _text = TextEditingController(text: widget.initial);
  bool _empty = false;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _submit() {
    if (_text.text.trim().isEmpty) {
      setState(() => _empty = true);
      return;
    }
    Navigator.of(context).pop(_text.text);
  }

  @override
  Widget build(BuildContext context) => PwDialog(
    title: Ko.petRename,
    width: 400,
    actions: [
      PwButton(label: Ko.permCancel, kind: ButtonKind.secondary, onPressed: () => Navigator.of(context).pop()),
      PwButton(key: const ValueKey('pet-rename-save'), label: Ko.petSave, onPressed: _submit),
    ],
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        PwTextField(
          key: const ValueKey('pet-rename-field'),
          controller: _text,
          hint: Ko.petNameHint,
          autofocus: true,
          onSubmitted: (_) => _submit(),
        ),
        if (_empty) ...[const SizedBox(height: S.s2), const InlineError(Ko.petNameEmpty)],
      ],
    ),
  );
}
