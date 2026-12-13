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
    final opacity = theme.showArt ? p.terminalOpacity : 1.0;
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
                    color: terminal.background.withValues(alpha: opacity),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 18),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              prompt,
                              Expanded(child: Text('flutter test', style: style)),
                            ],
                          ),
                          Text('✓ ${L.terminalSamplePassed}', style: style.copyWith(color: terminal.green)),
                          const SizedBox(height: 14),
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              prompt,
                              Expanded(
                                child: TextField(
                                  key: const ValueKey('terminal-preview-input'),
                                  controller: _previewInput,
                                  style: style,
                                  cursorColor: terminal.cursor,
                                  minLines: 2,
                                  maxLines: 4,
                                  keyboardType: TextInputType.multiline,
                                  textInputAction: TextInputAction.newline,
                                  autocorrect: false,
                                  enableSuggestions: false,
                                  enableIMEPersonalizedLearning: false,
                                  decoration: InputDecoration.collapsed(
                                    hintText: L.terminalSampleHint,
                                    hintStyle: style.copyWith(color: terminal.foreground.withValues(alpha: .65)),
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
            ],
          ),
        ),
        const SizedBox(height: 14),
        Align(
          alignment: Alignment.centerLeft,
          child: PwButton(
            key: const ValueKey('terminal-reset'),
            label: L.resetDefaults,
            kind: ButtonKind.secondary,
            onPressed: () {
              theme.setTerminalFontSize(terminalFontDefault);
              theme.setSpacing(LineSpacing.normal);
            },
          ),
        ),
      ],
    );
  }
}
