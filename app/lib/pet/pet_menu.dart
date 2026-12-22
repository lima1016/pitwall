// 펫 관리. 사이드바 아래쪽 펫 빠른 패널(pet_quick.dart, #30)에만 있다
// (예전 상단 바 버튼·펫 창, M6.0 설정 창 "펫" 칸은 없앴다).
// 켜기/끄기, 크기, 흐리게, 말풍선, 펫 목록(고르기·이름 바꾸기·삭제), 상태별 그림, [SVG 가져오기…].

import 'package:material_ui/material_ui.dart';

import '../i18n/strings.dart';
import '../theme/tokens.dart';
import '../ui/common.dart';
import '../ui/dialog_kit.dart';
import 'pet_controller.dart';
import 'pet_figure.dart';
import 'pet_mood.dart';
import 'pet_settings.dart';
import 'pet_svg.dart' show petSvgHardLimitBytes;

/// 펫 목록 썸네일 크기.
const _thumbSize = 28.0;

String petSlotLabel(PetSlot s) => switch (s) {
  PetSlot.base => L.petSlotBase,
  PetSlot.working => L.petSlotWorking,
  PetSlot.waiting => L.petSlotWaiting,
};

/// 펫 빠른 패널의 내용. 스크롤은 감싸는 쪽(빠른 패널)이 한다.
class PetSettingsPane extends StatefulWidget {
  const PetSettingsPane({super.key, required this.pet});
  final PetController pet;

  @override
  State<PetSettingsPane> createState() => _PetSettingsPaneState();
}

class _PetSettingsPaneState extends State<PetSettingsPane> {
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
      title: L.petDelete,
      body: L.petDeleteConfirm(e.name),
      confirmLabel: L.petDelete,
      danger: true,
    );
    if (!ok) return;
    _thumbs.remove(e.id);
    await pet.delete(e.id);
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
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
                title: L.petEnabled,
                hint: L.petEnabledHint,
                value: s.enabled,
                onChanged: pet.setEnabled,
              ),
              const SizedBox(height: S.s2),
              Opacity(
                opacity: s.enabled ? 1 : 0.5,
                child: IgnorePointer(
                  ignoring: !s.enabled,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _SliderRow(
                        sliderKey: const ValueKey('pet-size'),
                        label: L.petSize,
                        min: minPetSize.toDouble(),
                        max: maxPetSize.toDouble(),
                        divisions: (maxPetSize - minPetSize) ~/ 8,
                        value: s.size.toDouble(),
                        text: L.petSizeValue(s.size),
                        onChanged: (v) => pet.setSize(v.round()),
                      ),
                      const SizedBox(height: S.s1),
                      // 펫 그림만 흐리게 (말풍선은 그대로). 0%면 원래대로.
                      _SliderRow(
                        sliderKey: const ValueKey('pet-fade'),
                        label: L.petFade,
                        min: 0,
                        max: maxPetFade,
                        divisions: (maxPetFade * 20).round(),
                        value: s.fade,
                        text: L.petFadeValue((s.fade * 100).round()),
                        onChanged: pet.setFade,
                      ),
                      const SizedBox(height: S.s2),
                      _ToggleRow(
                        key: const ValueKey('pet-bubble-toggle'),
                        title: L.petBubble,
                        hint: L.petBubbleHint,
                        value: s.bubble,
                        onChanged: pet.setBubble,
                      ),
                      if (s.builtin == BuiltinPet.mong)
                        _ToggleRow(
                          key: const ValueKey('pet-christmas'),
                          title: L.petMongChristmas,
                          hint: L.petMongChristmasHint,
                          value: pet.mongChristmas,
                          onChanged: pet.setMongChristmas,
                        ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: S.s2),
              Divider(height: 1, color: p.lineSoft),
              const SizedBox(height: S.s2),
              Label(L.petList, upper: true),
              for (final option in BuiltinPet.values) ...[
                const SizedBox(height: S.s1 + 2),
                _PetTile(
                  key: ValueKey('pet-tile-${option.id}'),
                  name: switch (option) {
                    BuiltinPet.mong => L.petMong,
                    BuiltinPet.somi => L.petSomi,
                  },
                  selected: s.builtin == option,
                  thumb: crewPicture(option, PetMood.working, _thumbSize, christmas: pet.mongChristmas),
                  onSelect: () => pet.select(option.id),
                ),
              ],
              for (final e in s.pets) ...[
                const SizedBox(height: S.s1 + 2),
                _PetTile(
                  key: ValueKey('pet-tile-${e.id}'),
                  name: e.name,
                  selected: s.selected == e.id,
                  thumb: FutureBuilder<String?>(
                    future: _thumb(e.id),
                    builder: (context, snap) => petPicture(snap.data, _thumbSize),
                  ),
                  onSelect: () => pet.select(e.id),
                  onRename: () => _rename(e),
                  onDelete: pet.busy ? null : () => _delete(e),
                  slots: s.selected == e.id ? _SlotList(pet: pet, entry: e) : null,
                ),
              ],
              const SizedBox(height: S.s2),
              // 최대 파일 크기는 20MB 고정이라 고르는 칸이 없다(#31). 안내 문구(상한 포함)는 버튼 툴팁으로.
              Align(
                alignment: Alignment.centerLeft,
                child: Tooltip(
                  message: L.petImportHint(L.petSvgSize(petSvgHardLimitBytes)),
                  child: PwButton(
                    key: const ValueKey('pet-import'),
                    label: pet.busy ? L.petImporting : L.petImport,
                    icon: Icons.upload_file,
                    onPressed: pet.canImport && !pet.busy ? pet.importNew : null,
                  ),
                ),
              ),
              if (error != null) ...[
                const SizedBox(height: S.s2),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(child: InlineError(error)),
                    PwIconButton(icon: Icons.close, tooltip: L.errorClose, onPressed: pet.clearError),
                  ],
                ),
              ],
            ],
          );
        },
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
    // 설명은 툴팁으로: 패널을 작게(2026-12-01 사용자 요청 "펫 설정 화면 너무 크다").
    return Row(
      children: [
        Expanded(
          child: Tooltip(
            message: hint,
            waitDuration: const Duration(milliseconds: 500),
            child: Text(title, style: F.text(size: 13, weight: 510, color: p.fg)),
          ),
        ),
        const SizedBox(width: S.s2),
        Semantics(
          label: title,
          hint: hint,
          child: Switch(
            materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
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
            semanticLabel: selected ? '$name, ${L.petInUse}' : '$name, ${L.petUse}',
            radius: R.md,
            padding: const EdgeInsets.symmetric(horizontal: S.s2, vertical: S.s1 + 2),
            child: Row(
              children: [
                Container(
                  width: _thumbSize + 6,
                  height: _thumbSize + 6,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(color: p.bg, borderRadius: BorderRadius.circular(R.sm)),
                  child: SizedBox.square(dimension: _thumbSize, child: thumb),
                ),
                const SizedBox(width: S.s2),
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
                    child: Text(L.petInUse, style: F.text(size: 11, weight: 510, color: p.accent)),
                  )
                else
                  Text(L.petUse, style: F.text(size: 12, color: p.muted)),
                if (onRename != null) ...[
                  const SizedBox(width: S.s2),
                  PwIconButton(icon: Icons.edit_outlined, tooltip: L.petRename, onPressed: onRename),
                ],
                if (onRename != null)
                  PwIconButton(icon: Icons.delete_outline, tooltip: L.petDelete, onPressed: onDelete),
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
      padding: const EdgeInsets.fromLTRB(S.s2, S.s1 + 2, S.s1, S.s1 + 2),
      decoration: BoxDecoration(border: Border(top: BorderSide(color: p.lineSoft))),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Label(L.petSlots),
          const SizedBox(height: S.s1),
          for (final slot in PetSlot.values.where((s) => s != PetSlot.base))
            Padding(
              key: ValueKey('pet-slot-${slot.wire}'),
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Row(
                children: [
                  // 파일 이름·"없음"은 표시 아이콘의 툴팁으로 (패널을 작게).
                  Tooltip(
                    message: entry.slots.contains(slot) ? slot.fileName : L.petSlotNone,
                    child: Icon(
                      entry.slots.contains(slot) ? Icons.check_circle : Icons.radio_button_unchecked,
                      size: 13,
                      color: entry.slots.contains(slot) ? p.ok : p.faint,
                    ),
                  ),
                  const SizedBox(width: S.s1 + 2),
                  Expanded(
                    child: Text(
                      petSlotLabel(slot),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: F.text(size: 12, color: p.fg2),
                    ),
                  ),
                  if (entry.slots.contains(slot))
                    _SmallLink(label: L.petSlotClear, onPressed: pet.busy ? null : () => pet.clearSlot(entry.id, slot)),
                  _SmallLink(
                    label: L.petSlotImport,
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
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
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
    title: L.petRename,
    width: 400,
    actions: [
      PwButton(label: L.permCancel, kind: ButtonKind.secondary, onPressed: () => Navigator.of(context).pop()),
      PwButton(key: const ValueKey('pet-rename-save'), label: L.petSave, onPressed: _submit),
    ],
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        PwTextField(
          key: const ValueKey('pet-rename-field'),
          controller: _text,
          hint: L.petNameHint,
          autofocus: true,
          onSubmitted: (_) => _submit(),
        ),
        if (_empty) ...[const SizedBox(height: S.s2), InlineError(L.petNameEmpty)],
      ],
    ),
  );
}

/// 이름 칸(88px) + 슬라이더 + 값 글자 한 줄. [sliderKey]는 슬라이더에 붙는다.
class _SliderRow extends StatelessWidget {
  const _SliderRow({
    required this.sliderKey,
    required this.label,
    required this.min,
    required this.max,
    required this.divisions,
    required this.value,
    required this.text,
    required this.onChanged,
  });
  final Key sliderKey;
  final String label;
  final double min;
  final double max;
  final int divisions;
  final double value;
  final String text;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Row(
      children: [
        SizedBox(width: 56, child: FieldLabel(label)),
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
              // 줄 높이를 줄인다(기본 48px 칸).
              overlayShape: const RoundSliderOverlayShape(overlayRadius: 12),
            ),
            child: Slider(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              key: sliderKey,
              min: min,
              max: max,
              divisions: divisions,
              value: value.clamp(min, max).toDouble(),
              label: text,
              onChanged: onChanged,
            ),
          ),
        ),
        SizedBox(
          width: 44,
          child: Text(text, textAlign: TextAlign.right, style: F.code(size: 12, color: p.fg2)),
        ),
      ],
    );
  }
}
