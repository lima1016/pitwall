// 일반 설정은 대화상자에, 터미널 설정은 작업 화면 옆에 표시한다.
import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show mapEquals;
import 'package:flutter/services.dart' show KeyDownEvent, LogicalKeyboardKey;
import 'package:material_ui/material_ui.dart';

import '../api/agent.dart';
import '../api/jira_types.dart';
import 'codex_trust.dart';
import '../i18n/strings.dart';
import '../notify/notify_prefs.dart';
import '../notify/notify_rules.dart' show NotifyPrefs;
import '../platform.dart';
import '../settings/app_settings.dart';
import '../state/board_controller.dart';
import '../state/notices.dart';
import '../theme/day_phase.dart';
import '../theme/palettes.dart';
import '../theme/tokens.dart';
import '../update/installer.dart';
import '../update/release.dart' show macInstallCommand;
import '../update/release_notes.dart';
import '../update/update_controller.dart';
import '../update/version.dart';
import 'accounts_section.dart';
import 'common.dart';
import 'dialog_kit.dart' show showConfirm;
import 'codex_review_settings.dart';
import 'diag_controls.dart';
import 'hooks_connect.dart';
import 'sketchbook.dart';
import 'terminal_keep.dart' show TerminalKeep;
import 'terminal_pane.dart' show TerminalPane;
import 'theme_art.dart' show PanoramaArt, lakeAsset;
import 'update_dialog.dart';
import 'whats_new.dart';

part 'settings_appearance.dart';
part 'terminal_settings.dart';

enum SettingsSection { general, appearance, terminal, claude, notify, performance, update, developer }

Future<void> showSettingsDialog(
  BuildContext context, {
  required BoardController controller,
  required ThemeController theme,
  LanguageController? language,
  UpdateController? update,
  File? notifyFile,
  SettingsStore? settings,
  WhatsNew? whatsNew,
  SettingsSection? section,
  Set<String>? expandVersions,
  Future<void> Function()? onStopAll,
}) => showDialog<void>(
  context: context,
  barrierColor: const Color(0x00000000),
  builder: (_) => SettingsDialog(
    controller: controller,
    theme: theme,
    language: language,
    update: update,
    notifyFile: notifyFile ?? configFile(Platform.environment),
    settings: settings,
    whatsNew: whatsNew,
    section: section,
    expandVersions: expandVersions,
    onStopAll: onStopAll,
  ),
);

class SettingsDialog extends StatefulWidget {
  const SettingsDialog({
    super.key,
    required this.controller,
    required this.theme,
    this.language,
    this.update,
    this.notifyFile,
    this.settings,
    this.whatsNew,
    this.section,
    this.expandVersions,
    this.onStopAll,
  });
  final BoardController controller;
  final ThemeController theme;

  /// 없으면(테스트 셸) 언어 줄이 없다.
  final LanguageController? language;

  /// 앱 안 업데이트 (DESIGN.md M6.6). 없으면(테스트 셸) 업데이트 줄이 없다.
  final UpdateController? update;

  /// 알림 기본값을 읽을 `config.toml`. 없으면 기본값(켬).
  final File? notifyFile;

  /// 알림 켬/끔을 저장할 앱 설정. 없으면(테스트 셸) 화면에서만 바뀌고 저장하지 않는다.
  final SettingsStore? settings;

  /// 업데이트 칸 아래 새 기능 기록과, 안 본 새 기능 점 (DESIGN.md M6.6 "새 기능"). 없으면 둘 다 없다.
  final WhatsNew? whatsNew;

  /// 처음 열 칸. 없으면 일반.
  final SettingsSection? section;

  /// 새 기능 카드 [모두 보기]로 열 때 펼칠 버전. 있으면 기록까지 내려간다.
  final Set<String>? expandVersions;

  /// [세션까지 모두 종료]. 앱이 띄운 서버일 때만 있다. 없으면 버튼도 없다.
  final Future<void> Function()? onStopAll;

  @override
  State<SettingsDialog> createState() => _SettingsDialogState();
}

class _SettingsDialogState extends State<SettingsDialog> {
  late SettingsSection _section = widget.section ?? SettingsSection.general;
  late final SettingsStore _store = widget.settings ?? SettingsStore(null);
  late NotifyPrefs _notifyPrefs = effectiveNotifyPrefs(_store, widget.notifyFile);

  late final Map<SettingsSection, VoidCallback> _undo;
  late final Map<SettingsSection, bool Function()> _changed;
  late final Map<SettingsSection, bool Function()> _canReset;
  late Map<String, bool> _overrides;
  late final (int, LineSpacing, int?, int) _initialTerminal;

  @override
  void initState() {
    super.initState();
    // 기본값과 달리 창을 열기 전의 사용자 선택과 알림 상속 여부까지 기억한다.
    final t = widget.theme;
    _initialTerminal = (t.terminalFontSize, t.spacing, t.terminalTransparency, t.terminalScrollback);
    final general = (t.confirmExit, t.confirmTabStop, t.restoreTabs, widget.language?.choice);
    final appearance = (t.choice, t.styles, t.showArt);
    final performance = t.performance;
    final notifications = _store.loadNotifyOverrides();
    final prefs = _notifyPrefs;
    _overrides = {...notifications};
    _changed = {
      SettingsSection.general: () => general != (t.confirmExit, t.confirmTabStop, t.restoreTabs, widget.language?.choice),
      SettingsSection.appearance: () => appearance != (t.choice, t.styles, t.showArt),
      SettingsSection.performance: () => performance != t.performance,
      SettingsSection.notify: () => !mapEquals(notifications, _overrides),
    };
    _canReset = {
      SettingsSection.general: () => t.confirmExit || !t.confirmTabStop || !t.restoreTabs ||
          (widget.language?.choice ?? LanguageChoice.system) != LanguageChoice.system,
      SettingsSection.appearance: () => t.choice != ThemeChoice.system || t.styles != defaultStyles ||
          !t.showArt,
      SettingsSection.performance: () => t.performance != PerformanceMode.balanced,
      SettingsSection.notify: () => _overrides.isNotEmpty,
    };
    _undo = {
      SettingsSection.general: () {
        t.setConfirmExit(general.$1);
        t.setConfirmTabStop(general.$2);
        t.setRestoreTabs(general.$3);
        if (general.$4 case final choice?) widget.language?.setChoice(choice);
      },
      SettingsSection.appearance: () {
        t.setChoice(appearance.$1);
        t.setStyles(appearance.$2);
        t.setArt(appearance.$3);
      },
      SettingsSection.performance: () => t.setPerformance(performance),
      SettingsSection.notify: () {
        _overrides = {...notifications};
        _store.replaceNotifyOverrides(notifications);
        setState(() => _notifyPrefs = prefs);
      },
    };
  }

  final _search = TextEditingController();
  final _searchFocus = FocusNode();
  final DayClock _clock = DayClock();
  // 미리보기는 설정 창 안에서만 유지하며 세션의 입력 스트림과 연결하지 않는다.
  final _previewInput = TextEditingController();
  final _previewLines = <String>[];
  bool _sampleVisible = true;

  void _submitPreview(String text) {
    _previewInput.clear();
    if (text.trim().isEmpty) return;
    setState(() {
      if (text.trim() == 'clear') {
        _previewLines.clear();
        _sampleVisible = false;
      } else {
        _previewLines.add(text);
        if (_previewLines.length > 2) _previewLines.removeAt(0);
      }
    });
  }

  @override
  void dispose() {
    _previewInput.dispose();
    _search.dispose();
    _searchFocus.dispose();
    _clock.dispose();
    super.dispose();
  }

  static final _space = RegExp(r'\s+');

  bool _matches(SettingsSection s) {
    final query = _search.text.trim();
    if (query.isEmpty) return true;
    final words = switch (s) {
      SettingsSection.general => '${L.languageLabel} ${L.restoreTabs} ${L.confirmExit} ${L.confirmTabStop} ${L.exitStopAll} ${L.stopAllHint}',
      SettingsSection.appearance => [
        L.themeLabel,
        L.settingsGroupAppearance,
        L.paletteLabel,
        L.paletteBasic,
        L.paletteForest,
        L.paletteSketchbook,
        L.palettePanorama,
        L.paletteMidnight,
        L.paletteAurora,
        L.paletteSunset,
        L.panoramaHint,
        L.paletteGrandPrix,
        L.backgroundArt,
        L.themeDark,
        L.themeLight,
        L.themeSystem,
      ].join(' '),
      SettingsSection.terminal => '${L.terminalFontLabel} ${L.lineSpacing} ${L.terminalTransparency} ${L.terminalScrollback}',
      SettingsSection.claude =>
        'Claude Code Codex GitHub GitLab Jira ${L.settingsAccounts} ${L.agentDefault} ${L.codexReviewTitle} ${L.codexUpdateTitle}',
      SettingsSection.notify =>
        '${L.settingsNotifyPermission} ${L.settingsNotifyInput} ${L.settingsNotifyDone} ${L.settingsTestNotice} ${L.settingsJiraNotify}',
      SettingsSection.performance => '${L.modeEco} ${L.modeBalanced} ${L.modeSmooth} ${L.hiddenTabs}',
      SettingsSection.update => '${L.updateAuto} ${L.whatsNewTitle}',
      _ => '',
    };
    final searchable = '${_label(s)} ${_desc(s)} $words'.toLowerCase().replaceAll(_space, '');
    return query.toLowerCase().split(_space).every(searchable.contains);
  }

  /// 업데이트 컨트롤러가 없으면(테스트 셸) 업데이트 칸은 없다.
  List<SettingsSection> get _sections => [
    for (final s in SettingsSection.values)
      if (_matches(s) &&
          (s != SettingsSection.update || widget.update != null) &&
          (s != SettingsSection.developer || diagUnlock.unlocked))
        s,
  ];

  String _label(SettingsSection s) => switch (s) {
    SettingsSection.general => L.settingsGeneral,
    SettingsSection.claude => L.settingsClaude,
    SettingsSection.notify => L.settingsNotify,
    SettingsSection.appearance => L.appearance,
    SettingsSection.terminal => L.terminalSettings,
    SettingsSection.performance => L.performance,
    SettingsSection.update => L.settingsAbout,
    SettingsSection.developer => L.settingsDeveloper,
  };

  IconData _icon(SettingsSection s) => switch (s) {
    SettingsSection.general => Icons.tune,
    SettingsSection.claude => Icons.link,
    SettingsSection.notify => Icons.notifications_none,
    SettingsSection.appearance => Icons.desktop_windows_outlined,
    SettingsSection.terminal => Icons.terminal,
    SettingsSection.performance => Icons.speed,
    SettingsSection.update => Icons.system_update_alt,
    SettingsSection.developer => Icons.bug_report_outlined,
  };

  String _desc(SettingsSection s) => switch (s) {
    SettingsSection.general => L.settingsGeneralDesc,
    SettingsSection.claude => L.settingsClaudeDesc,
    SettingsSection.notify => L.settingsNotifyDesc,
    SettingsSection.appearance || SettingsSection.terminal || SettingsSection.performance => '',
    SettingsSection.update => L.settingsUpdateDesc,
    SettingsSection.developer => L.settingsDeveloperDesc,
  };

  bool _accountsOnly = false;

  void _select(SettingsSection s) {
    if (s == SettingsSection.claude) {
      final query = _search.text.trim().toLowerCase();
      if (query.isNotEmpty) {
        _accountsOnly = query.split(_space).any('jira github gitlab ${L.settingsAccounts}'.toLowerCase().contains);
      }
    }
    _search.clear();
    _searchFocus.unfocus();
    setState(() => _section = s);
    // 업데이트 칸을 열면 새 기능을 본 것이다 (카드·점이 사라진다).
    if (s == SettingsSection.update) widget.whatsNew?.dismiss();
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return ListenableBuilder(
      listenable: Listenable.merge([widget.theme, ?widget.language, _clock]),
      builder: (context, _) {
        return Stack(
          fit: StackFit.expand,
          children: [
            const IgnorePointer(child: ColoredBox(color: Color(0x66000000))),
            _dialog(context, p),
          ],
        );
      },
    );
  }

  Widget _dialog(BuildContext context, Palette p) {
    final sections = _sections;
    final screen = MediaQuery.sizeOf(context);
    final width = (screen.width - 32).clamp(280.0, 1000.0);
    final height = (screen.height - 32).clamp(240.0, 738.0);
    final circuitLight = p.racing && p.brightness == Brightness.light && widget.theme.showArt;
    final navWidth = width < 560
        ? 136.0
        : width < 800
        ? 180.0
        : 220.0;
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
              padding: const EdgeInsets.fromLTRB(10, 16, 10, 14),
              decoration: BoxDecoration(
                color: circuitLight ? null : p.panel,
                gradient: circuitLight
                    ? LinearGradient(colors: [const Color(0xFFF2F5F8), p.surface], stops: const [.68, 1])
                    : null,
                border: circuitLight ? null : Border(right: BorderSide(color: p.line)),
              ),
              child: Stack(
                clipBehavior: circuitLight ? Clip.none : Clip.hardEdge,
                fit: StackFit.expand,
                children: [
                  if (widget.theme.showArt && height > 540)
                    Positioned(
                      left: -10,
                      right: -10,
                      bottom: -14,
                      height: height - 485,
                      child: _art(widget.theme.palette, fade: true),
                    ),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(
                        child: ListView(
                          children: [
                            Padding(
                              padding: const EdgeInsets.fromLTRB(8, 0, 8, 14),
                              child: Row(
                                children: [
                                  Container(
                                    width: 22,
                                    height: 22,
                                    decoration: BoxDecoration(
                                      color: p.runBg,
                                      borderRadius: BorderRadius.circular(R.sm),
                                    ),
                                    child: Icon(Icons.settings_outlined, size: 14, color: p.brand),
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      L.settingsTitle,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: F.text(size: 14, weight: 590, color: p.fg),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            Padding(
                              padding: const EdgeInsets.only(bottom: 12),
                              child: TextField(
                                key: const ValueKey('settings-search'),
                                controller: _search,
                                focusNode: _searchFocus,
                                onChanged: (_) => setState(() {}),
                                onSubmitted: (_) {
                                  if (_sections.isNotEmpty) _select(_sections.first);
                                },
                                style: F.text(size: 13, color: p.fg),
                                decoration: InputDecoration(
                                  isDense: true,
                                  hintText: L.settingsSearch,
                                  prefixIcon: const Icon(Icons.search, size: 17),
                                  prefixIconConstraints: const BoxConstraints(minWidth: 30),
                                  suffixIcon: _search.text.isEmpty
                                      ? null
                                      : IconButton(
                                          icon: const Icon(Icons.clear, size: 16),
                                          onPressed: () => setState(_search.clear),
                                        ),
                                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                                  contentPadding: const EdgeInsets.symmetric(vertical: 12),
                                ),
                              ),
                            ),
                            if (sections.isEmpty) _Muted(L.addNoMatchTitle),
                            for (final s in sections)
                              _NavItem(
                                key: ValueKey('settings-nav-${s.name}'),
                                id: s.name,
                                label: _label(s),
                                icon: _icon(s),
                                selected: s == _section,
                                onTap: () => _select(s),
                                // 새 버전이 있으면 "업데이트" 옆에 점.
                                dot: s == SettingsSection.update ? _updateDot() : null,
                              ),
                          ],
                        ),
                      ),
                      ColoredBox(
                        color: circuitLight ? const Color(0x00000000) : p.panel.withValues(alpha: .83),
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(8, 5, 8, 3),
                          // 10번 이어 누르면 [개발자] 탭이 생긴다 (lib/ui/diag_controls.dart).
                          child: GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: () {
                              final was = diagUnlock.unlocked;
                              if (diagUnlock.tap(DateTime.now()) && !was) _select(SettingsSection.developer);
                            },
                            child: Text(
                              L.settingsVersionFooter(appVersion),
                              key: const ValueKey('settings-nav-version'),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: F.code(size: 11, color: circuitLight ? p.fg2 : p.faint),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Container(
                    key: const ValueKey('settings-header'),
                    decoration: BoxDecoration(
                      border: circuitLight ? null : Border(bottom: BorderSide(color: p.line)),
                    ),
                    child: Stack(
                      children: [
                        if (widget.theme.showArt && p.look != Look.sketchbook)
                          Positioned.fill(child: _art(widget.theme.palette, header: true)),
                        Padding(
                          padding: const EdgeInsets.fromLTRB(22, 16, 12, 16),
                          child: Row(
                            children: [
                              Expanded(child: _SectionTitle(_label(_section), _desc(_section))),
                              if (widget.theme.showArt && p.look == Look.sketchbook)
                                SizedBox(
                                  width: ((width - navWidth - 340) * .6).clamp(0.0, 158.0),
                                  height: 44,
                                  child: SketchbookFriends.miniature(
                                    key: const ValueKey('settings-sketchbook-preview'),
                                    dark: p.brightness == Brightness.dark,
                                  ),
                                ),
                              if (_section == SettingsSection.terminal)
                                _TerminalRestore(theme: widget.theme, initial: _initialTerminal)
                              else if (_undo[_section] case final undo?)
                                _RestoreActions(
                                  undo: _changed[_section]!() ? undo : null,
                                  reset: _canReset[_section]!() ? _reset : null,
                                ),
                              PwIconButton(
                                icon: Icons.close,
                                tooltip: L.windowClose,
                                onPressed: () => Navigator.of(context).pop(),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  Expanded(
                    child: SingleChildScrollView(
                      key: ValueKey(_section),
                      padding: EdgeInsets.all(width < 700 ? 12 : 22),
                      child: _body(context),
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

  void _reset() {
    final theme = widget.theme;
    switch (_section) {
      case SettingsSection.general:
        theme.setConfirmExit(false);
        theme.setConfirmTabStop(true);
        theme.setRestoreTabs(true);
        widget.language?.setChoice(LanguageChoice.system);
      case SettingsSection.notify:
        _overrides.clear();
        _store.resetNotifyOverrides();
        setState(() => _notifyPrefs = readNotifyPrefs(widget.notifyFile));
      case SettingsSection.performance:
        theme.setPerformance(PerformanceMode.balanced);
      case SettingsSection.appearance:
        theme.setChoice(ThemeChoice.system);
        theme.setStyles(defaultStyles);
        theme.setArt(true);
      default:
        break;
    }
  }

  Widget _body(BuildContext context) {
    return switch (_section) {
      SettingsSection.general => _general(),
      SettingsSection.claude => _claude(),
      SettingsSection.notify => _notify(),
      SettingsSection.appearance => _appearance(),
      SettingsSection.terminal => ValueListenableBuilder<int>(valueListenable: TerminalPane.shownCount, builder: (_, _, _) => _terminal()),
      SettingsSection.performance => _performance(),
      SettingsSection.update => _updateSection(widget.update!),
      SettingsSection.developer => _developer(),
    };
  }

  /// [세션까지 모두 종료]가 도는 중.
  bool _stoppingAll = false;

  Widget _general() {
    final lang = widget.language;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _SettingGroup(
          title: L.settingsGeneral,
          children: [
            if (lang != null)
              _SettingRow(
                first: true,
                icon: Icons.translate,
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
            _option(
              'restore',
              L.restoreTabs,
              L.restoreHint,
              widget.theme.restoreTabs,
              widget.theme.setRestoreTabs,
              first: lang == null,
            ),
            _option('confirm', L.confirmExit, L.confirmHint, widget.theme.confirmExit, widget.theme.setConfirmExit),
            _option(
              'tab-stop',
              L.confirmTabStop,
              L.confirmTabStopHint,
              widget.theme.confirmTabStop,
              widget.theme.setConfirmTabStop,
            ),
            if (widget.onStopAll case final stopAll?)
              _SettingRow(
                title: L.exitStopAll,
                hint: L.stopAllHint,
                control: PwButton(
                  key: const ValueKey('settings-stop-all'),
                  label: _stoppingAll ? L.stopAllRunning : L.exitStopAll,
                  kind: ButtonKind.danger,
                  // 세션을 하나씩 끄는 동안은 다시 누를 수 없다.
                  onPressed: _stoppingAll
                      ? null
                      : () async {
                          final ok = await showConfirm(
                            context,
                            title: L.stopAllTitle,
                            body: L.stopAllBody,
                            confirmLabel: L.exitStopAll,
                            danger: true,
                          );
                          if (!ok || !mounted || _stoppingAll) return;
                          setState(() => _stoppingAll = true);
                          try {
                            await stopAll();
                          } finally {
                            if (mounted) setState(() => _stoppingAll = false);
                          }
                        },
                ),
              ),
          ],
        ),
      ],
    );
  }

  Widget _option(String key, String title, String hint, bool value, ValueChanged<bool> change, {bool first = false}) =>
      _SettingRow(
        first: first,
        title: title,
        hint: hint,
        control: SettingsSwitch(
          key: ValueKey('$key-switch'),
          label: title,
          on: value,
          change: change,
        ),
      );

  Widget _agent() => _SettingRow(
    first: true,
    title: L.agentDefault,
    hint: L.agentHint,
    icon: Icons.terminal,
    control: Segmented<Agent>(
      keyPrefix: 'agent-default',
      semanticPrefix: L.agentDefault,
      value: widget.controller.lastAgent,
      onChanged: (a) => setState(() => widget.controller.rememberAgent(a)),
      options: [
        SegmentOption(Agent.codex, 'Codex', id: 'codex'),
        SegmentOption(Agent.claude, 'Claude Code', id: 'claude'),
      ],
    ),
  );

  Widget _performance() => _SettingGroup(
    title: L.performance,
    children: [
      _SettingRow(
        first: true,
        title: L.hiddenTabs,
        hint: L.performanceHint(
          // 스크롤백이 길면 실제로 붙여 두는 수가 준다.
          TerminalKeep.capacityFor(widget.theme.performance.keep, widget.theme.terminalScrollback),
          widget.theme.performance.seconds,
          slowOutput: widget.theme.performance != PerformanceMode.smooth,
        ),
        control: Segmented<PerformanceMode>(
          keyPrefix: 'speed',
          semanticPrefix: L.performance,
          value: widget.theme.performance,
          onChanged: widget.theme.setPerformance,
          options: [
            for (final m in PerformanceMode.values)
              SegmentOption(m, '${[L.modeEco, L.modeBalanced, L.modeSmooth][m.index]} · ${m.keep}', id: m.name),
          ],
        ),
      ),
    ],
  );

  Widget _developer() => _SettingGroup(
    key: const ValueKey('settings-group-diag'),
    title: L.settingsGroupDiag,
    children: [
      _SettingRow(
        first: true,
        icon: Icons.monitor_heart_outlined,
        title: L.diagSessions,
        hint: L.diagHint,
        control: DiagSettingsControl(controller: widget.controller),
      ),
      const DiagDashboard(),
      _SettingRow(icon: Icons.terminal, title: L.diagTrace, hint: L.diagTraceHint, control: const TraceSwitch()),
      _SettingRow(
        icon: Icons.timer_outlined,
        title: L.diagLaunchTiming,
        hint: L.diagLaunchTimingHint,
        control: LaunchTimingSwitch(
          load: widget.controller.api?.launchTimingLog,
          set: widget.controller.api?.setLaunchTimingLog,
        ),
      ),
      _SettingRow(icon: Icons.animation, title: L.diagBeat, hint: L.diagBeatHint, control: const BeatSwitch()),
      // 알림 말풍선 자리 확인용(#273): 버튼 있는 알림 하나, 글자만 있는 알림 둘. 실제로는 아무것도 하지 않는다.
      _SettingRow(
        icon: Icons.chat_bubble_outline,
        title: L.diagNoticeTest,
        hint: L.diagNoticeTestHint,
        control: PwButton(
          key: const ValueKey('diag-notice-test'),
          label: L.diagNoticeTestSend,
          kind: ButtonKind.secondary,
          onPressed: () => sendTestNotices(NoticeScope.read(context)),
        ),
      ),
    ],
  );

  Widget _claude() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      SizedBox(
        height: 36,
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: UnderlineTabs<bool>(
            keyPrefix: 'agent-tab',
            value: _accountsOnly,
            options: [
              SegmentOption(false, L.agentList, id: 'agents'),
              SegmentOption(true, L.settingsAccounts, id: 'accounts'),
            ],
            onChanged: (accounts) => setState(() => _accountsOnly = accounts),
          ),
        ),
      ),
      const SizedBox(height: 12),
      if (!_accountsOnly) ...[
        _agent(),
        for (final agent in [Agent.claude, Agent.codex]) ...[
          const SizedBox(height: 12),
          _SettingGroup(
            key: ValueKey('settings-group-${agent.wire}'),
            title: agent == Agent.codex ? 'Codex' : 'Claude Code',
            children: [
              if (agent == Agent.codex)
                Padding(padding: const EdgeInsets.symmetric(horizontal: 14), child: CodexReadiness(controller: widget.controller)),
              HooksSettingsSection(controller: widget.controller, agent: agent),
              if (agent == Agent.codex) CodexReviewSettings(controller: widget.controller),
              if (widget.controller.api case final api? when agent == Agent.codex)
                CodexUpdateSetting(key: ObjectKey(api), load: api.codexUpdate, save: api.setCodexUpdate),
              if (agent == Agent.claude) ClaudePermissionSettings(controller: widget.controller),
              if (widget.controller.api case final api? when agent == Agent.claude)
                LeaderApprovalSetting(load: api.leaderApprovals, save: api.setLeaderApprovals),
            ],
          ),
        ],
      ] else ...[
        _Muted(L.settingsAccountsDesc),
        const SizedBox(height: 8),
        _accounts(),
      ],
    ],
  );

  /// 목록의 "업데이트" 점. 새 버전을 찾았으면 hot 점(상단 바 알약과 달리 설치할 수 없어도 보인다),
  /// 아니고 안 본 새 기능이 있으면 accent 점.
  Widget _updateDot() {
    final u = widget.update!;
    final w = widget.whatsNew;
    Widget dot(String key, Color color) => Container(
      key: ValueKey(key),
      width: 7,
      height: 7,
      decoration: BoxDecoration(color: color, shape: BoxShape.circle),
    );
    return ListenableBuilder(
      listenable: Listenable.merge([u, ?w]),
      builder: (context, _) => u.available != null || u.staged != null
          ? dot('settings-nav-update-dot', context.pal.hot)
          : w != null && w.unseen
          ? dot('settings-nav-whats-new-dot', context.pal.accent)
          : const SizedBox.shrink(),
    );
  }

  /// "업데이트" 칸 (DESIGN.md M6.6 "화면", M6.8): 맨 위 카드에 현재 버전(크게)과
  /// [지금 확인]/[업데이트], 그 아래 상태 한 줄. 아래 묶음에 자동 확인 켬/끔과 zip 파일로 설치.
  /// 준비 중이면 진행률, 준비가 실패했거나 지난 업데이트가 끝나지 않았으면 그 이유를 보인다.
  Widget _updateSection(UpdateController u) => ListenableBuilder(
    listenable: u,
    builder: (context, _) {
      final p = context.pal;
      final available = u.available;
      final staged = u.staged;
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
              UpdatePhase.ready => staged?.version != null ? L.updateReady(staged!.version!.tag) : L.updateReadyZip,
              UpdatePhase.failed => L.updateFailed,
            };
      // macOS에서 앱이 스스로 바꿀 수 없거나 바꾸다 실패했으면 설치 명령을 보여 준다.
      final macCommand = isMac && available != null && (!u.canInstall || error != null);
      final String? hint;
      if (macCommand) {
        hint = L.updateMacHint;
      } else if (available != null && !u.canInstall) {
        hint = L.updateNotInstallable;
      } else if (error == UpdateFailReason.download) {
        hint = L.updateFailZipHint;
      } else if (notFinished && u.phase == UpdatePhase.idle) {
        final r = u.recovered;
        hint = r is UpdateNotFinished ? notFinishedHint(r) : L.updateNotFinishedOther;
      } else {
        hint = null;
      }
      final checking = u.phase == UpdatePhase.checking;
      // 상태 점: 새 버전 = brand, 최신 = ok, 실패 = bad, 그 밖 = muted.
      final statusColor = error != null || u.phase == UpdatePhase.failed
          ? p.bad
          : available != null || staged != null
          ? p.brand
          : u.phase == UpdatePhase.upToDate
          ? p.ok
          : p.muted;
      final action = staged != null
          ? PwButton(
              key: const ValueKey('update-apply'),
              label: L.updateApply,
              onPressed: u.canInstall ? () => confirmApply(context, u, widget.controller) : null,
            )
          : (available != null && (u.canInstall || !isMac)) || preparing
          ? PwButton(
              key: const ValueKey('update-install'),
              label: L.updateInstall,
              onPressed: u.canInstall && !preparing ? () => startUpdate(context, u) : null,
            )
          : PwButton(
              key: const ValueKey('update-check-now'),
              label: L.updateCheckNow,
              kind: ButtonKind.secondary,
              onPressed: checking ? null : u.checkNow,
            );
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            key: const ValueKey('update-hero'),
            margin: const EdgeInsets.only(bottom: 20),
            padding: const EdgeInsets.all(18),
            decoration: BoxDecoration(
              color: p.surface2,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: available != null || staged != null ? p.ring : p.line),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(color: p.runBg, borderRadius: BorderRadius.circular(10)),
                      child: Icon(Icons.rocket_launch_outlined, size: 20, color: p.brand),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(L.updateCurrent, style: F.text(size: 12, color: p.muted)),
                          const SizedBox(height: 2),
                          Text(appVersion, style: F.code(size: 22, weight: 590, color: p.fg)),
                        ],
                      ),
                    ),
                    const SizedBox(width: 12),
                    action,
                  ],
                ),
                const SizedBox(height: 14),
                Container(height: 1, color: p.line),
                const SizedBox(height: 12),
                Row(
                  key: const ValueKey('update-status'),
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 5),
                      child: Container(
                        width: 7,
                        height: 7,
                        decoration: BoxDecoration(color: statusColor, shape: BoxShape.circle),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(status, style: F.text(size: 13, weight: 550, color: p.fg)),
                          if (hint != null) ...[
                            const SizedBox(height: 2),
                            Text(hint, style: F.text(size: 12, color: p.muted, height: 1.45)),
                          ],
                          if (macCommand) ...[const SizedBox(height: 8), const CommandChip(macInstallCommand)],
                        ],
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          _SettingGroup(
            key: const ValueKey('settings-group-update'),
            title: L.settingsUpdate,
            children: [
              _SettingRow(
                first: true,
                icon: Icons.autorenew,
                title: L.updateAuto,
                hint: L.updateAutoHint,
                control: SettingsSwitch(
                  key: ValueKey('update-auto-switch'),
                  label: L.updateAuto,
                  on: u.autoCheck,
                  change: u.setAutoCheck,
                ),
              ),
              if (u.canInstall)
                _SettingRow(
                  key: const ValueKey('update-zip'),
                  icon: Icons.folder_zip_outlined,
                  title: L.updateZipTitle,
                  hint: L.updateZipHint,
                  control: PwButton(
                    key: const ValueKey('update-zip-pick'),
                    label: L.updateZipPick,
                    kind: ButtonKind.secondary,
                    onPressed: preparing ? null : () => pickZipUpdate(context, u),
                  ),
                ),
            ],
          ),
          if (widget.whatsNew?.notes case final notes? when notes.isNotEmpty)
            _SettingGroup(
              key: const ValueKey('settings-group-whats-new'),
              title: L.whatsNewTitle,
              children: [ReleaseHistory(notes: notes, expanded: widget.expandVersions)],
            ),
        ],
      );
    },
  );

  /// 알림 켬/끔. 바꾸면 바로 앱 설정에 저장되고 다음 알림부터 적용된다.
  Widget _notify() {
    final prefs = _notifyPrefs;
    void set(String key, bool on) {
      setState(
        () => _notifyPrefs = NotifyPrefs(
          needsPermission: key == 'needs_permission' ? on : prefs.needsPermission,
          needsInput: key == 'needs_input' ? on : prefs.needsInput,
          done: key == 'done' ? on : prefs.done,
        ),
      );
      _overrides[key] = on;
      _store.saveNotifyOverride(key, on);
    }

    Widget row(String key, IconData icon, String title, bool on, {bool first = false}) => _SettingRow(
      key: ValueKey('notify-$key'),
      first: first,
      icon: icon,
      title: title,
      control: SettingsSwitch(
        key: ValueKey('notify-$key-switch'),
        label: title,
        on: on,
        change: (v) => set(key, v),
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _SettingGroup(
          key: const ValueKey('settings-group-notify'),
          title: L.settingsGroupNotify,
          children: [
            row(
              'needs_permission',
              Icons.shield_outlined,
              L.settingsNotifyPermission,
              prefs.needsPermission,
              first: true,
            ),
            row('needs_input', Icons.chat_bubble_outline, L.settingsNotifyInput, prefs.needsInput),
            row('done', Icons.check_circle_outline, L.settingsNotifyDone, prefs.done),
          ],
        ),
        _Muted(L.settingsNotifyHint),
        Align(
          alignment: Alignment.centerLeft,
          child: PwButton(
            label: L.settingsTestNotice,
            kind: ButtonKind.secondary,
            onPressed: () {
              NoticeScope.read(context)
                  ?.show(AppNotice(id: 'settings-preview', title: L.settingsTestNotice, tone: NoticeTone.ok));
            },
          ),
        ),
        if (widget.controller.jira.hasJira && widget.controller.api != null) ...[
          const SizedBox(height: S.s3),
          _JiraNotifyGroup(api: widget.controller.api!),
        ],
      ],
    );
  }

  Widget _accounts() => AccountsSection(
    api: widget.controller.api,
    // Jira 사이트별 "멈춤으로 볼 상태" (M6.5-J3).
    jiraApi: widget.controller.jiraWorkspaceApi,
    jiraStore: _store,
    // Jira 계정이 생기거나 없어지면 [◆ Jira] 버튼·탭과 열려 있는 Jira 화면의 사이트 목록을 맞춘다.
    onChanged: () => widget.controller.jira.accountsChanged(widget.controller.api),
    // 지운 사이트의 알림은 메모리에서도 뺀다(다시 읽을 때 합치지 않게).
    onRemoved: (id) => widget.controller.jira.forgetSite(id),
  );
}

class _RestoreActions extends StatelessWidget {
  const _RestoreActions({required this.undo, required this.reset, this.prefix = 'settings'});
  final VoidCallback? undo;
  final VoidCallback? reset;
  final String prefix;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      if (undo != null) ...[
        PwIconButton(key: ValueKey('$prefix-undo'), icon: Icons.undo, tooltip: L.undoSettings, onPressed: undo),
        const SizedBox(width: 6),
      ],
      Flexible(
        child: PwButton(
          key: ValueKey('$prefix-reset'),
          label: L.resetDefaults,
          kind: ButtonKind.secondary,
          onPressed: reset,
        ),
      ),
      const SizedBox(width: 6),
    ],
  );
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.text, this.desc);
  final String text;
  final String desc;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Padding(
      // 오른쪽 위 [닫기] 자리를 비워 둔다.
      padding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(text, style: F.title(size: 18, weight: 590, color: p.fg)),
          if (desc.isNotEmpty) const SizedBox(height: 4),
          if (desc.isNotEmpty) Text(desc, style: F.text(size: 12.5, color: p.muted, height: 1.4)),
        ],
      ),
    );
  }
}

/// 제목 있는 묶음 카드: 작은 제목 아래 `surface2` 카드, 카드 안 줄 사이는 선.
class _SettingGroup extends StatelessWidget {
  const _SettingGroup({super.key, required this.title, required this.children});
  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Padding(
      padding: const EdgeInsets.only(bottom: 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.only(left: 2, bottom: 8),
            child: Text(title, style: F.text(size: 12, weight: 590, color: p.fg2)),
          ),
          Container(
            decoration: BoxDecoration(
              color: p.surface2,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: p.line),
            ),
            clipBehavior: Clip.antiAlias,
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children),
          ),
        ],
      ),
    );
  }
}

class _Muted extends StatelessWidget {
  const _Muted(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Text(text, style: F.text(size: 12, color: context.pal.muted, height: 1.45));
}

/// 설정 한 줄 (목업 `.set`): 왼쪽 이름·설명, 오른쪽 조절. 좁으면 조절이 아래로 내려간다.
/// 설정 → 알림의 Jira 묶음 (DESIGN.md M6.5-J1). 서버 설정(`/api/jira/notify-settings`)을 읽고 쓴다.
class _JiraNotifyGroup extends StatefulWidget {
  const _JiraNotifyGroup({required this.api});
  final JiraApi api;

  @override
  State<_JiraNotifyGroup> createState() => _JiraNotifyGroupState();
}

class _JiraNotifyGroupState extends State<_JiraNotifyGroup> {
  JiraNotifySettings? _s;

  @override
  void initState() {
    super.initState();
    widget.api.jiraSettings().then(
      (v) {
        if (mounted) setState(() => _s = v);
      },
      onError: (Object _) {
        if (mounted) setState(() => _s = JiraNotifySettings.defaults);
      },
    );
  }

  Future<void> _put(JiraNotifySettings next) async {
    setState(() => _s = next);
    try {
      final saved = await widget.api.putJiraSettings(next);
      if (mounted) setState(() => _s = saved);
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final s = _s;
    if (s == null) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _SettingGroup(
          key: const ValueKey('settings-group-jira'),
          title: L.settingsJiraGroup,
          children: [
            _SettingRow(
              key: const ValueKey('notify-jira'),
              first: true,
              icon: Icons.diamond_outlined,
              title: L.settingsJiraNotify,
              control: SettingsSwitch(
                key: ValueKey('notify-jira-switch'),
                label: L.settingsJiraNotify,
                on: s.enabled,
                change: (v) => _put(JiraNotifySettings(enabled: v, intervalMinutes: s.intervalMinutes)),
              ),
            ),
            _SettingRow(
              key: const ValueKey('notify-jira-interval'),
              icon: Icons.schedule,
              title: L.settingsJiraInterval,
              control: Segmented<int>(
                keyPrefix: 'jira-interval',
                semanticPrefix: L.settingsJiraInterval,
                value: s.intervalMinutes,
                onChanged: (v) => _put(JiraNotifySettings(enabled: s.enabled, intervalMinutes: v)),
                options: [
                  for (final m in JiraNotifySettings.intervals) SegmentOption(m, L.settingsJiraMinutes(m), id: '$m'),
                ],
              ),
            ),
          ],
        ),
        _Muted(L.settingsJiraHint),
      ],
    );
  }
}

/// Claude Code 묶음의 "리더가 팀원 권한 승인" 스위치 (DESIGN.md 4.9). 서버 설정(`/api/team-settings`)을 읽고 쓴다.
/// 못 읽으면 숨긴다.
class LeaderApprovalSetting extends StatefulWidget {
  const LeaderApprovalSetting({super.key, required this.load, required this.save});
  final Future<bool> Function() load;
  final Future<bool> Function(bool on) save;

  @override
  State<LeaderApprovalSetting> createState() => _LeaderApprovalSettingState();
}

class _LeaderApprovalSettingState extends State<LeaderApprovalSetting> {
  bool? _on;

  @override
  void initState() {
    super.initState();
    widget.load().then((v) {
      if (mounted) setState(() => _on = v);
    }, onError: (Object _) {});
  }

  Future<void> _put(bool next) async {
    final before = _on;
    setState(() => _on = next);
    try {
      final saved = await widget.save(next);
      if (mounted) setState(() => _on = saved);
    } catch (_) {
      if (mounted) setState(() => _on = before);
    }
  }

  @override
  Widget build(BuildContext context) {
    final on = _on;
    if (on == null) return const SizedBox.shrink();
    return _SettingRow(
      key: const ValueKey('leader-approval'),
      icon: Icons.groups_outlined,
      title: L.leaderApprovalTitle,
      hint: L.leaderApprovalHint,
      control: SettingsSwitch(
        key: const ValueKey('leader-approval-switch'),
        label: L.leaderApprovalTitle,
        on: on,
        change: _put,
      ),
    );
  }
}

/// 서버가 설치를 맡는다. 이 화면에서는 설정을 바꾸고 진행 상태만 조회한다.
class CodexUpdateSetting extends StatefulWidget {
  const CodexUpdateSetting({super.key, required this.load, required this.save});
  final Future<CodexUpdate> Function() load;
  final Future<CodexUpdate> Function(bool enabled) save;

  @override
  State<CodexUpdateSetting> createState() => _CodexUpdateSettingState();
}

class _CodexUpdateSettingState extends State<CodexUpdateSetting> {
  CodexUpdate? _info;
  Timer? _timer;
  bool _saving = false;
  bool _saveFailed = false;
  int _request = 0;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _refresh([bool? next]) async {
    _timer?.cancel();
    final id = ++_request;
    if (next != null) setState(() => _saving = true);
    try {
      final result = await (next == null ? widget.load() : widget.save(next));
      if (!mounted || _request != id) return;
      setState(() {
        _info = result;
        _saveFailed = false;
        _saving = false;
      });
    } catch (_) {
      if (!mounted || _request != id) return;
      // 이전 버전 서버에는 이 설정이 없다.
      if (next != null) {
        setState(() {
          _saving = false;
          _saveFailed = true;
        });
      }
    }
    final info = _info;
    if (info != null && info.enabled) {
      final seconds = switch (info.state) {
        'checking' || 'updating' => 2,
        'waiting' => 10,
        _ => 60,
      };
      _timer = Timer(Duration(seconds: seconds), _refresh);
    }
  }

  @override
  Widget build(BuildContext context) {
    final info = _info;
    if (info == null) return const SizedBox.shrink();
    final status = switch (info.state) {
      'off' => '',
      'checking' => L.updateChecking,
      'waiting' => L.codexUpdateWaiting(info.current ?? '…', info.latest ?? '…'),
      'updating' => L.codexUpdating,
      'current' => L.codexUpdateCurrent(info.current ?? '…'),
      'updated' => L.codexUpdateDone(info.current ?? '…'),
      'unsupported' => L.codexUpdateUnsupported,
      _ => L.codexUpdateFailed,
    };
    return _SettingRow(
      icon: Icons.system_update_alt_outlined,
      title: L.codexUpdateTitle,
      hint: [L.codexUpdateHint, if (_saveFailed) L.settingsSaveFailed else if (status.isNotEmpty) status].join('\n'),
      control: SettingsSwitch(
        key: const ValueKey('codex-update-switch'),
        label: L.codexUpdateTitle,
        on: info.enabled,
        busy: _saving,
        change: _refresh,
      ),
    );
  }
}

class _SettingRow extends StatelessWidget {
  const _SettingRow({super.key, required this.title, required this.control, this.hint, this.icon, this.first = false});
  final String title;
  final IconData? icon;
  final String? hint;
  final Widget control;
  final bool first;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final text = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(title, style: F.text(size: 13, weight: 550, color: p.fg)),
        if (hint != null) ...[const SizedBox(height: 2), Text(hint!, style: F.text(size: 12, color: p.muted))],
      ],
    );
    final label = icon == null
        ? text
        : Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 1),
                child: Icon(icon, size: 16, color: p.muted),
              ),
              const SizedBox(width: 10),
              Flexible(child: text),
            ],
          );
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        border: first ? null : Border(top: BorderSide(color: p.line)),
      ),
      child: LayoutBuilder(
        builder: (context, box) => box.maxWidth < (control is SettingsSwitch ? 280 : 420)
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  label,
                  const SizedBox(height: S.s2),
                  // 한 줄에 놓인 다른 줄의 컨트롤처럼 오른쪽 끝에 맞춘다.
                  Align(
                    alignment: Alignment.centerRight,
                    child: FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerRight, child: control),
                  ),
                ],
              )
            : Row(
                children: [
                  Expanded(child: label),
                  const SizedBox(width: 20),
                  // 칸이 많은 컨트롤(스타일)이 넘치면 제목 자리를 남기고 살짝 줄인다.
                  ConstrainedBox(
                    constraints: BoxConstraints(maxWidth: math.max(0, box.maxWidth - 28 - 160)),
                    child: FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerRight, child: control),
                  ),
                ],
              ),
      ),
    );
  }
}

class _NavItem extends StatelessWidget {
  const _NavItem({
    super.key,
    required this.id,
    required this.label,
    required this.icon,
    required this.selected,
    required this.onTap,
    this.dot,
  });
  final String id;

  /// 이름 오른쪽에 붙는 표시 (새 버전 점 등).
  final Widget? dot;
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
          color: selected ? p.brand.withValues(alpha: .13) : const Color(0x00000000),
          noBorder: true,
          radius: 7,
          padding: EdgeInsets.fromLTRB(
            0,
            MediaQuery.sizeOf(context).height > 700 ? 11 : 7,
            8,
            MediaQuery.sizeOf(context).height > 700 ? 11 : 7,
          ),
          child: Row(
            children: [
              // 고른 칸 표시: 왼쪽 brand 막대.
              selected
                  ? Container(
                      key: ValueKey('settings-nav-mark-$id'),
                      width: 3,
                      height: 16,
                      decoration: BoxDecoration(color: p.brand, borderRadius: BorderRadius.circular(2)),
                    )
                  : const SizedBox(width: 3),
              const SizedBox(width: 8),
              Icon(icon, size: 15, color: selected ? p.brand : p.muted),
              const SizedBox(width: 9),
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: F.text(size: 13, weight: selected ? 550 : 400, color: selected ? p.brand : p.fg2),
                ),
              ),
              ?dot,
            ],
          ),
        ),
      ),
    );
  }
}

/// 개발자 칸 [보내기]: 가짜 알림 세 개. 설정 창을 닫으면 펫 위(또는 사이드바 아래)에 차례로 보인다.
void sendTestNotices(NoticeCenter? notices) {
  if (notices == null) return;
  notices.show(
    AppNotice(
      id: 'test-cleanup',
      title: L.cleanupOfferText('feat/sample'),
      tone: NoticeTone.ok,
      actions: [
        NoticeAction(L.cleanupOfferAction, id: 'accept', primary: true, () {}),
        NoticeAction(L.noticeLater, id: 'later', () {}),
      ],
    ),
  );
  notices.show(AppNotice(id: 'test-done', title: L.updateDone('v9.9.9'), tone: NoticeTone.ok));
  notices.show(AppNotice(id: 'test-failed', title: L.updateInstallFailed(L.updateFailDownload), tone: NoticeTone.bad));
}

/// 세션 터미널 글꼴 크기 `[−] 13 [+]` (#338). 범위 끝이면 그쪽 버튼을 끈다. 터미널 위 Ctrl+휠과 같은 값.
class _TerminalFontStepper extends StatelessWidget {
  const _TerminalFontStepper({required this.theme});
  final ThemeController theme;

  @override
  Widget build(BuildContext context) {
    final size = theme.terminalFontSize;
    return Row(
      key: const ValueKey('terminal-font-size'),
      mainAxisSize: MainAxisSize.min,
      children: [
        PwIconButton(
          key: const ValueKey('terminal-font-down'),
          icon: Icons.remove,
          tooltip: L.terminalFontSmaller,
          onPressed: size > terminalFontMin ? () => theme.setTerminalFontSize(theme.terminalFontSize - 1) : null,
        ),
        SizedBox(
          width: 28,
          child: Text(
            '$size',
            textAlign: TextAlign.center,
            style: F.text(size: 13, weight: 510, color: context.pal.fg),
          ),
        ),
        PwIconButton(
          key: const ValueKey('terminal-font-up'),
          icon: Icons.add,
          tooltip: L.terminalFontLarger,
          onPressed: size < terminalFontMax ? () => theme.setTerminalFontSize(theme.terminalFontSize + 1) : null,
        ),
      ],
    );
  }
}
