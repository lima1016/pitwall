part of 'settings_dialog.dart';

extension _TerminalSection on _SettingsDialogState {
  Widget _terminal() {
    final theme = widget.theme;
    final p = context.pal;
    final terminal = p.terminal;
    final style = TextStyle(
      fontFamily: F.mono,
      fontFamilyFallback: [...F.monoFallback, 'Segoe UI Emoji'],
      fontSize: theme.terminalFontSize.toDouble(),
      height: theme.spacing.height,
      color: terminal.foreground,
    );
    final opacity = theme.terminalOpacity(p.terminalOpacity);
    final prompt = Text('> ', style: style.copyWith(color: terminal.cyan));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          decoration: BoxDecoration(
            color: p.panel,
            border: Border.all(color: p.lineStrong),
            borderRadius: BorderRadius.circular(R.md),
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                child: Row(
                  children: [
                    Icon(Icons.terminal, size: 16, color: p.muted),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(L.terminalExample, style: F.text(size: 12, weight: 590, color: p.fg2)),
                    ),
                  ],
                ),
              ),
              Stack(
                children: [
                  if (opacity < 1) Positioned.fill(child: _art(theme.palette)),
                  ColoredBox(
                    key: const ValueKey('terminal-preview-background'),
                    color: terminal.background.withValues(alpha: opacity),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 18),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (_sampleVisible && _previewLines.isEmpty) ...[
                            Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                prompt,
                                Expanded(child: Text('flutter test', style: style)),
                              ],
                            ),
                            Text('✓ ${L.terminalSamplePassed}', style: style.copyWith(color: terminal.green)),
                          ],
                          for (final line in _previewLines) ...[
                            Text(
                              '> $line',
                              style: style.copyWith(color: terminal.cyan),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            Text(line, style: style, maxLines: 2, overflow: TextOverflow.ellipsis),
                          ],
                          const SizedBox(height: 14),
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              prompt,
                              Expanded(
                                child: Focus(
                                  canRequestFocus: false,
                                  onKeyEvent: (_, event) {
                                    if (event is! KeyDownEvent ||
                                        (event.logicalKey != LogicalKeyboardKey.enter &&
                                            event.logicalKey != LogicalKeyboardKey.numpadEnter) ||
                                        !_previewInput.value.composing.isCollapsed) {
                                      return KeyEventResult.ignored;
                                    }
                                    _submitPreview(_previewInput.text);
                                    return KeyEventResult.handled;
                                  },
                                  child: TextField(
                                    key: const ValueKey('terminal-preview-input'),
                                    controller: _previewInput,
                                    style: style,
                                    cursorColor: terminal.cursor,
                                    textInputAction: TextInputAction.done,
                                    onEditingComplete: () {},
                                    onSubmitted: _submitPreview,
                                    autocorrect: false,
                                    enableSuggestions: false,
                                    enableIMEPersonalizedLearning: false,
                                    decoration: InputDecoration.collapsed(
                                      hintText: L.terminalSampleHint,
                                      hintStyle: style.copyWith(color: terminal.foreground.withValues(alpha: .65)),
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 8),
        Text(L.terminalSampleNotice, style: F.text(size: 12, color: p.muted)),
        const SizedBox(height: 20),
        _TerminalControls(theme: theme),
      ],
    );
  }
}

class TerminalSettingsPanel extends StatefulWidget {
  const TerminalSettingsPanel({
    super.key,
    required this.theme,
    required this.bottom,
    required this.close,
    this.preview,
  });

  final ThemeController theme;
  final bool bottom;
  final VoidCallback close;
  final VoidCallback? preview;

  @override
  State<TerminalSettingsPanel> createState() => _TerminalSettingsPanelState();
}

class _TerminalSettingsPanelState extends State<TerminalSettingsPanel> {
  late final _initial = (widget.theme.terminalFontSize, widget.theme.spacing, widget.theme.terminalTransparency);

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Material(
      color: p.panel,
      child: SizedBox(
        width: widget.bottom ? double.infinity : 310,
        height: widget.bottom ? null : double.infinity,
        child: SingleChildScrollView(
          padding: EdgeInsets.all(widget.bottom ? 6 : 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(L.terminalSettings, style: F.title(size: 17, weight: 590, color: p.fg)),
                  ),
                  if (widget.preview case final preview?)
                    PwIconButton(
                      key: const ValueKey('open-terminal-preview'),
                      icon: Icons.preview,
                      tooltip: L.terminalExample,
                      onPressed: preview,
                    ),
                  PwIconButton(
                    key: const ValueKey('terminal-settings-close'),
                    icon: Icons.close,
                    tooltip: L.windowClose,
                    onPressed: widget.close,
                  ),
                ],
              ),
              _TerminalControls(theme: widget.theme),
              const SizedBox(height: 12),
              _TerminalRestore(theme: widget.theme, initial: _initial),
            ],
          ),
        ),
      ),
    );
  }
}

class _TerminalControls extends StatelessWidget {
  const _TerminalControls({required this.theme});
  final ThemeController theme;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final enabled = theme.showArt && p.terminalOpacity < 1;
    final percent = ((1 - theme.terminalOpacity(p.terminalOpacity)) * 100).round();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          decoration: BoxDecoration(
            color: p.surface2,
            border: Border.all(color: p.line),
            borderRadius: BorderRadius.circular(R.md),
          ),
          child: Column(
            children: [
              _SettingRow(
                first: true,
                title: L.terminalFontLabel,
                icon: Icons.format_size,
                control: _TerminalFontStepper(theme: theme),
              ),
              _SettingRow(
                title: L.lineSpacing,
                icon: Icons.format_line_spacing,
                control: Segmented<LineSpacing>(
                  keyPrefix: 'spacing',
                  semanticPrefix: L.lineSpacing,
                  value: theme.spacing,
                  onChanged: theme.setSpacing,
                  options: [
                    SegmentOption(LineSpacing.tight, L.spacingTight, id: 'tight'),
                    SegmentOption(LineSpacing.normal, L.spacingNormal, id: 'normal'),
                    SegmentOption(LineSpacing.wide, L.spacingWide, id: 'wide'),
                  ],
                ),
              ),
              _SettingRow(
                title: L.terminalTransparency,
                icon: Icons.opacity,
                hint: enabled ? null : L.terminalArtOff,
                control: SizedBox(
                  width: 214,
                  child: Row(
                    children: [
                      Expanded(
                        child: Semantics(
                          label: L.terminalTransparency,
                          child: Slider(
                            key: const ValueKey('terminal-transparency'),
                            value: percent.toDouble(),
                            max: 100,
                            divisions: 100,
                            activeColor: p.brand,
                            inactiveColor: p.lineStrong,
                            onChanged: enabled ? (v) => theme.previewTransparency(v.round()) : null,
                            onChangeEnd: enabled ? (v) => theme.setTerminalTransparency(v.round()) : null,
                          ),
                        ),
                      ),
                      SizedBox(
                        width: 42,
                        child: Text('$percent%', textAlign: TextAlign.right, style: F.code(size: 13, color: p.fg)),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _TerminalRestore extends StatelessWidget {
  const _TerminalRestore({required this.theme, required this.initial});
  final ThemeController theme;
  final (int, LineSpacing, int?) initial;

  @override
  Widget build(BuildContext context) {
    final current = (theme.terminalFontSize, theme.spacing, theme.terminalTransparency);
    void apply((int, LineSpacing, int?) value) {
      theme.setTerminalFontSize(value.$1);
      theme.setSpacing(value.$2);
      theme.setTerminalTransparency(value.$3);
    }

    const defaults = (terminalFontDefault, LineSpacing.normal, null);
    return _RestoreActions(
      prefix: 'terminal',
      undo: current == initial ? null : () => apply(initial),
      reset: current == defaults ? null : () => apply(defaults),
    );
  }
}
