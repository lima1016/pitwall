part of 'settings_dialog.dart';

class TerminalSettingsPanel extends StatefulWidget {
  const TerminalSettingsPanel({
    super.key,
    required this.theme,
    this.back,
    this.close,
    this.sample = false,
    this.bottom = false,
  });
  final VoidCallback? close;
  final bool bottom;
  final ThemeController theme;
  final VoidCallback? back;
  final bool sample;

  @override
  State<TerminalSettingsPanel> createState() => _TerminalSettingsPanelState();
}

class _TerminalSettingsPanelState extends State<TerminalSettingsPanel> {
  late final int _size;
  late final LineSpacing _spacing;

  @override
  void initState() {
    super.initState();
    _size = widget.theme.terminalFontSize;
    _spacing = widget.theme.spacing;
  }

  @override
  Widget build(BuildContext context) {
    final TerminalSettingsPanel(:theme, :bottom, :sample, :back, :close) = widget;
    final p = context.pal;
    final narrow = bottom || (close == null && MediaQuery.sizeOf(context).width < 700);
    return ListenableBuilder(
      listenable: theme,
      builder: (context, _) {
        final sampleText = Text(
          '> flutter test\n✓ ${L.terminalExample}\n> pitwall',
          style: TextStyle(
            color: p.fg,
            fontFamily: F.mono,
            fontFamilyFallback: const [F.sans, ...F.monoFallback],
            fontSize: theme.terminalFontSize.toDouble(),
            height: theme.spacing.height,
          ),
        );
        return SafeArea(
          child: Align(
            alignment: narrow ? Alignment.bottomCenter : Alignment.centerRight,
            child: Material(
              color: p.panel,
              elevation: close == null ? 16 : 0,
              child: SizedBox(
                width: narrow ? double.infinity : 310,
                height: narrow ? null : double.infinity,
                child: SingleChildScrollView(
                  padding: EdgeInsets.all(bottom ? 6 : 16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        children: [
                          if (back != null)
                            PwIconButton(
                              key: const ValueKey('terminal-back'),
                              icon: Icons.arrow_back,
                              tooltip: L.settingsBack,
                              onPressed: back,
                            ),
                          Expanded(
                            child: Text(L.terminalSettings, style: F.title(size: 17, weight: 590, color: p.fg)),
                          ),
                          PwIconButton(
                            key: const ValueKey('terminal-undo'),
                            icon: Icons.undo,
                            tooltip: L.undoSettings,
                            onPressed: () {
                              theme.setTerminalFontSize(_size);
                              theme.setSpacing(_spacing);
                            },
                          ),
                          PwIconButton(
                            icon: Icons.close,
                            tooltip: L.windowClose,
                            key: const ValueKey('terminal-settings-close'),
                            onPressed: close ?? () => Navigator.pop(context),
                          ),
                        ],
                      ),
                      if (sample)
                        Container(
                          color: p.bg,
                          margin: const EdgeInsets.only(top: 12),
                          padding: const EdgeInsets.all(12),
                          child: sampleText,
                        ),
                      SizedBox(height: bottom ? 0 : 12),
                      _SettingRow(
                        title: L.terminalFontLabel,
                        control: _TerminalFontStepper(theme: theme),
                      ),
                      _SettingRow(
                        title: L.lineSpacing,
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
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
