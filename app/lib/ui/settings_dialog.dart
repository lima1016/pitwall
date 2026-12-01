// 설정 창 (DESIGN.md 8.1 "M6.0 UI 개편" 설정 창). 상단 바 ⚙에서 연다.
// 왼쪽 목록 [일반] [펫] [알림] [서버] [연결된 계정], 오른쪽 내용. 바꾸면 바로 적용·저장된다.
// 알림은 config.toml을 읽기만 한다(앱에는 쓰기가 없다). 연결된 계정은 M6.5 자리만.

import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../api/client.dart' show ServerHealth;
import '../i18n/strings.dart';
import '../notify/notify_prefs.dart';
import '../notify/notify_rules.dart' show NotifyPrefs;
import '../pet/pet_controller.dart';
import '../pet/pet_menu.dart';
import '../server/supervisor.dart';
import '../settings/app_settings.dart';
import '../state/board_controller.dart';
import '../theme/tokens.dart';
import '../update/installer.dart';
import '../update/update_controller.dart';
import '../update/version.dart';
import 'common.dart';
import 'hooks_connect.dart';
import 'update_dialog.dart';

enum SettingsSection { general, pet, notify, server, accounts }

Future<void> showSettingsDialog(
  BuildContext context, {
  required BoardController controller,
  required ThemeController theme,
  LanguageController? language,
  PetController? pet,
  ServerSupervisor? supervisor,
  UpdateController? update,
  File? notifyFile,
}) => showDialog<void>(
  context: context,
  builder: (_) => SettingsDialog(
    controller: controller,
    theme: theme,
    language: language,
    pet: pet,
    supervisor: supervisor,
    update: update,
    notifyFile: notifyFile ?? configFile(Platform.environment),
  ),
);

class SettingsDialog extends StatefulWidget {
  const SettingsDialog({
    super.key,
    required this.controller,
    required this.theme,
    this.language,
    this.pet,
    this.supervisor,
    this.update,
    this.notifyFile,
  });
  final BoardController controller;
  final ThemeController theme;

  /// 없으면(테스트 셸) 언어 줄이 없다.
  final LanguageController? language;

  /// 없으면 펫 칸에 "펫을 쓸 수 없습니다".
  final PetController? pet;

  /// 없으면 "이 앱이 띄운 서버"는 아니요.
  final ServerSupervisor? supervisor;

  /// 앱 안 업데이트 (DESIGN.md M6.6). 없으면(테스트 셸) 업데이트 줄이 없다.
  final UpdateController? update;

  /// 알림 설정을 읽을 `config.toml`. 없으면 기본값.
  final File? notifyFile;

  @override
  State<SettingsDialog> createState() => _SettingsDialogState();
}

class _SettingsDialogState extends State<SettingsDialog> {
  SettingsSection _section = SettingsSection.general;
  Future<ServerHealth>? _health;

  String _label(SettingsSection s) => switch (s) {
    SettingsSection.general => L.settingsGeneral,
    SettingsSection.pet => L.settingsPet,
    SettingsSection.notify => L.settingsNotify,
    SettingsSection.server => L.settingsServer,
    SettingsSection.accounts => L.settingsAccounts,
  };

  IconData _icon(SettingsSection s) => switch (s) {
    SettingsSection.general => Icons.tune,
    SettingsSection.pet => Icons.pets_outlined,
    SettingsSection.notify => Icons.notifications_none,
    SettingsSection.server => Icons.dns_outlined,
    SettingsSection.accounts => Icons.link,
  };

  void _select(SettingsSection s) => setState(() {
    _section = s;
    // 서버 칸을 열 때 한 번 버전을 묻는다.
    if (s == SettingsSection.server) _health = widget.controller.api?.health();
  });

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final screen = MediaQuery.sizeOf(context);
    final width = (screen.width - 32).clamp(280.0, 720.0);
    final height = (screen.height - 32).clamp(240.0, 500.0);
    final navWidth = width < 560 ? 132.0 : 160.0;
    return Dialog(
      insetPadding: const EdgeInsets.all(16),
      backgroundColor: p.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(R.lg),
        side: BorderSide(color: p.line),
      ),
      clipBehavior: Clip.antiAlias,
      child: SizedBox(
        width: width,
        height: height,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              key: const ValueKey('settings-nav'),
              width: navWidth,
              padding: const EdgeInsets.fromLTRB(8, 14, 8, 14),
              decoration: BoxDecoration(
                color: p.panel,
                border: Border(right: BorderSide(color: p.line)),
              ),
              child: ListView(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(8, 2, 8, 10),
                    child: Text(L.settingsTitle, style: F.text(size: 13, weight: 590, color: p.fg)),
                  ),
                  for (final s in SettingsSection.values)
                    _NavItem(
                      key: ValueKey('settings-nav-${s.name}'),
                      label: _label(s),
                      icon: _icon(s),
                      selected: s == _section,
                      onTap: () => _select(s),
                    ),
                ],
              ),
            ),
            Expanded(
              child: Stack(
                children: [
                  Positioned.fill(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(24, 22, 24, 22),
                      child: _body(context),
                    ),
                  ),
                  Positioned(
                    top: 10,
                    right: 10,
                    child: PwIconButton(
                      icon: Icons.close,
                      tooltip: L.windowClose,
                      onPressed: () => Navigator.of(context).pop(),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _body(BuildContext context) {
    final title = _SectionTitle(_label(_section));
    final content = switch (_section) {
      SettingsSection.general => _general(),
      SettingsSection.pet => _pet(),
      SettingsSection.notify => _notify(),
      SettingsSection.server => _server(),
      SettingsSection.accounts => _accounts(),
    };
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [title, content]);
  }

  Widget _general() {
    final lang = widget.language;
    final update = widget.update;
    return ListenableBuilder(
      listenable: Listenable.merge([widget.theme, ?lang, ?update]),
      builder: (context, _) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _SettingRow(
            first: true,
            title: L.themeLabel,
            hint: L.settingsThemeHint,
            control: Segmented<ThemeChoice>(
              keyPrefix: 'theme',
              semanticPrefix: L.themeLabel,
              value: widget.theme.choice,
              onChanged: widget.theme.setChoice,
              options: [
                SegmentOption(ThemeChoice.system, L.themeSystem, id: 'system'),
                SegmentOption(ThemeChoice.light, L.themeLight, id: 'light'),
                SegmentOption(ThemeChoice.dark, L.themeDark, id: 'dark'),
              ],
            ),
          ),
          if (lang != null)
            _SettingRow(
              title: L.languageLabel,
              hint: L.settingsLanguageHint,
              control: Segmented<LanguageChoice>(
                keyPrefix: 'language',
                semanticPrefix: L.languageLabel,
                value: lang.choice,
                onChanged: lang.setChoice,
                options: [
                  SegmentOption(LanguageChoice.system, L.languageSystem, id: LanguageChoice.system.wire),
                  SegmentOption(LanguageChoice.ko, L.languageKo, id: LanguageChoice.ko.wire),
                  SegmentOption(LanguageChoice.en, L.languageEn, id: LanguageChoice.en.wire),
                ],
              ),
            ),
          HooksSettingsSection(controller: widget.controller),
          if (update != null) ..._update(update),
        ],
      ),
    );
  }

  /// "업데이트" 줄들 (DESIGN.md M6.6 "화면", M6.8): 현재 버전, 자동 확인 켬/끔, 상태 + [지금 확인]/[업데이트],
  /// zip 파일로 설치. 준비 중이면 진행률, 준비가 실패했거나 지난 업데이트가 끝나지 않았으면 그 이유를 보인다.
  List<Widget> _update(UpdateController u) {
    final available = u.available;
    final preparing = u.phase == UpdatePhase.preparing;
    final error = u.installError;
    final notFinished = u.recovered is UpdateNotFinished;
    final progress = u.progress;
    final status = error != null
        ? L.updateInstallFailed(updateFailText(error))
        : switch (u.phase) {
            UpdatePhase.idle => notFinished ? L.updateNotFinished : L.updateNotChecked,
            UpdatePhase.checking => L.updateChecking,
            UpdatePhase.upToDate => L.updateLatest,
            UpdatePhase.available => L.updateAvailable(available!.tag),
            UpdatePhase.preparing =>
              progress == null ? L.updatePreparing : L.updateDownloading((progress * 100).round()),
            UpdatePhase.failed => L.updateFailed,
          };
    final String? hint;
    if (available != null && !u.canInstall) {
      hint = L.updateNotInstallable;
    } else if (error == UpdateFailReason.download) {
      hint = L.updateFailZipHint;
    } else if (notFinished && u.phase == UpdatePhase.idle) {
      final r = u.recovered;
      hint = r is UpdateNotFinished && r.reason == 'in_use' ? L.updateNotFinishedInUse : L.updateNotFinishedOther;
    } else {
      hint = null;
    }
    final checking = u.phase == UpdatePhase.checking;
    return [
      _SettingRow(title: L.updateCurrent, control: _ReadOnlyValue(appVersion, mono: true)),
      _SettingRow(
        title: L.updateAuto,
        hint: L.updateAutoHint,
        control: Segmented<bool>(
          keyPrefix: 'update-auto',
          semanticPrefix: L.updateAuto,
          value: u.autoCheck,
          onChanged: u.setAutoCheck,
          options: [
            SegmentOption(true, L.settingsOn, id: 'on'),
            SegmentOption(false, L.settingsOff, id: 'off'),
          ],
        ),
      ),
      _SettingRow(
        key: const ValueKey('update-status'),
        title: status,
        hint: hint,
        control: available != null || preparing
            ? PwButton(
                key: const ValueKey('update-install'),
                label: L.updateInstall,
                onPressed: u.canInstall && !preparing ? () => confirmUpdate(context, u, widget.controller) : null,
              )
            : PwButton(
                key: const ValueKey('update-check-now'),
                label: L.updateCheckNow,
                kind: ButtonKind.secondary,
                onPressed: checking ? null : u.checkNow,
              ),
      ),
      if (u.canInstall)
        _SettingRow(
          key: const ValueKey('update-zip'),
          title: L.updateZipTitle,
          hint: L.updateZipHint,
          control: PwButton(
            key: const ValueKey('update-zip-pick'),
            label: L.updateZipPick,
            kind: ButtonKind.secondary,
            onPressed: preparing ? null : () => confirmZipUpdate(context, u, widget.controller),
          ),
        ),
    ];
  }

  Widget _pet() {
    final pet = widget.pet;
    if (pet == null) return _Muted(L.settingsPetUnavailable);
    return PetSettingsPane(pet: pet);
  }

  Widget _notify() {
    final file = widget.notifyFile;
    final NotifyPrefs prefs = readNotifyPrefs(file);
    Widget row(String key, String title, bool on, {bool first = false}) => _SettingRow(
      key: ValueKey('notify-$key'),
      first: first,
      title: title,
      control: _ReadOnlyValue(on ? L.settingsOn : L.settingsOff, on: on),
    );
    final p = context.pal;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        row('needs_permission', L.settingsNotifyPermission, prefs.needsPermission, first: true),
        row('needs_input', L.settingsNotifyInput, prefs.needsInput),
        row('done', L.settingsNotifyDone, prefs.done),
        const SizedBox(height: S.s3),
        _Muted(L.settingsNotifyHint),
        if (file != null) ...[
          const SizedBox(height: S.s2),
          Row(
            children: [
              Text('${L.settingsNotifyFile}  ', style: F.text(size: 12, color: p.muted)),
              Expanded(
                child: Tooltip(
                  message: file.path,
                  child: Text(
                    file.path,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: F.code(size: 11.5, color: p.fg2),
                  ),
                ),
              ),
            ],
          ),
        ],
      ],
    );
  }

  Widget _server() {
    final api = widget.controller.api;
    final owned = widget.supervisor?.ownsServer ?? false;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _SettingRow(
          first: true,
          title: L.settingsServerAddress,
          control: _ReadOnlyValue(api == null ? L.settingsNotConnected : '127.0.0.1:${api.port}', mono: api != null),
        ),
        _SettingRow(
          title: L.settingsServerVersion,
          control: FutureBuilder<ServerHealth>(
            future: _health,
            builder: (context, snap) {
              final v = snap.data?.version ?? '';
              return _ReadOnlyValue(v.isEmpty ? '—' : v, mono: v.isNotEmpty);
            },
          ),
        ),
        _SettingRow(title: L.settingsServerOwned, control: _ReadOnlyValue(owned ? L.settingsYes : L.settingsNo)),
      ],
    );
  }

  Widget _accounts() {
    final p = context.pal;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: p.surface2,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: p.line),
      ),
      child: Row(
        children: [
          Icon(Icons.hub_outlined, size: 22, color: p.fg2),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(L.settingsGithub, style: F.text(size: 13, weight: 590, color: p.fg)),
                const SizedBox(height: 2),
                Text(L.settingsGithubHint, style: F.text(size: 12, color: p.muted, height: 1.45)),
              ],
            ),
          ),
          const SizedBox(width: 12),
          Tooltip(
            message: L.soon,
            child: PwButton(label: L.settingsConnect, kind: ButtonKind.secondary, onPressed: null),
          ),
        ],
      ),
    );
  }
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    // 오른쪽 위 [닫기] 자리를 비워 둔다.
    padding: const EdgeInsets.only(bottom: 6, right: 28),
    child: Text(text, style: F.text(size: 15, weight: 590, color: context.pal.fg)),
  );
}

class _Muted extends StatelessWidget {
  const _Muted(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Text(text, style: F.text(size: 12, color: context.pal.muted, height: 1.45));
}

/// 설정 한 줄 (목업 `.set`): 왼쪽 이름·설명, 오른쪽 조절. 좁으면 조절이 아래로 내려간다.
class _SettingRow extends StatelessWidget {
  const _SettingRow({super.key, required this.title, required this.control, this.hint, this.first = false});
  final String title;
  final String? hint;
  final Widget control;
  final bool first;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final label = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(title, style: F.text(size: 13, weight: 550, color: p.fg)),
        if (hint != null) ...[const SizedBox(height: 2), Text(hint!, style: F.text(size: 12, color: p.muted))],
      ],
    );
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 14),
      decoration: BoxDecoration(
        border: first ? null : Border(top: BorderSide(color: p.line)),
      ),
      child: LayoutBuilder(
        builder: (context, box) => box.maxWidth < 420
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  label,
                  const SizedBox(height: S.s2),
                  FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft, child: control),
                ],
              )
            : Row(
                children: [
                  Expanded(child: label),
                  const SizedBox(width: 20),
                  control,
                ],
              ),
      ),
    );
  }
}

/// 읽기 전용 값 (누를 수 없다).
class _ReadOnlyValue extends StatelessWidget {
  const _ReadOnlyValue(this.text, {this.on, this.mono = false});
  final String text;
  final bool? on;
  final bool mono;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final color = on == null ? p.fg2 : (on! ? p.ok : p.muted);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (on != null) ...[
          Container(
            width: 6,
            height: 6,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          const SizedBox(width: 6),
        ],
        Text(
          text,
          style: mono ? F.code(size: 12, color: color) : F.text(size: 12.5, weight: 510, color: color),
        ),
      ],
    );
  }
}

class _NavItem extends StatelessWidget {
  const _NavItem({super.key, required this.label, required this.icon, required this.selected, required this.onTap});
  final String label;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Padding(
      padding: const EdgeInsets.only(bottom: 2),
      child: Semantics(
        button: true,
        selected: selected,
        child: HoverSurface(
          onTap: onTap,
          color: selected ? p.fillHover : const Color(0x00000000),
          borderColor: selected ? p.line : null,
          noBorder: !selected,
          radius: 7,
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          child: Row(
            children: [
              Icon(icon, size: 14, color: selected ? p.fg : p.faint),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: F.text(size: 13, weight: selected ? 550 : 400, color: selected ? p.fg : p.fg2),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
