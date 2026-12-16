part of 'settings_dialog.dart';

extension _Appearance on _SettingsDialogState {
  Widget _art(PaletteChoice choice, {bool header = false, bool fade = false}) {
    if (choice == PaletteChoice.basic || (header && choice.isPanorama)) return const SizedBox.shrink();
    if (choice.isPanorama) {
      final picture = PanoramaArt(palettesOf(choice).$1.panorama!);
      if (!fade) return picture;
      return ShaderMask(
        blendMode: BlendMode.dstIn,
        shaderCallback: (rect) => const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Colors.transparent, Color(0x38FFFFFF), Color(0x12FFFFFF)],
          stops: [0, .6, 1],
        ).createShader(rect),
        child: picture,
      );
    }
    final p = context.pal;
    final light = p.brightness == Brightness.light;
    if (choice == PaletteChoice.sketchbook) {
      if (!fade) return SketchbookArt(dark: !light, compact: true);
      // 왼쪽 목록 아래: 다른 테마처럼 위쪽은 비우고 아래로 갈수록 보이게.
      return ShaderMask(
        key: const ValueKey('settings-sketchbook-nav'),
        blendMode: BlendMode.dstIn,
        shaderCallback: (rect) => const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Colors.transparent, Color(0x99FFFFFF), Color(0xCCFFFFFF)],
          stops: [0, .45, 1],
        ).createShader(rect),
        child: SketchbookArt(dark: !light, nav: true),
      );
    }
    final phase = _clock.phase.name;
    final asset = choice == PaletteChoice.forest ? lakeAsset(_clock.phase) : 'assets/theme/circuit/$phase.webp';
    final image = Image.asset(
      asset,
      excludeFromSemantics: true,
      cacheWidth: header || fade ? 960 : 640,
      fit: BoxFit.cover,
      alignment: choice == PaletteChoice.grandPrix
          ? const Alignment(.65, .58)
          : const Alignment(-.45, .55),
    );
    if (!fade && !header) return image;
    if (choice == PaletteChoice.grandPrix && light) {
      // 밝은 패널 위에서는 제목과 조작부를 비우고 서킷 윤곽만 남긴다.
      return ShaderMask(
        key: const ValueKey('settings-circuit-light'),
        blendMode: BlendMode.dstIn,
        shaderCallback: (rect) =>
            (header
                    ? const LinearGradient(
                        colors: [Color(0x00ffffff), Color(0x00ffffff), Color(0x33ffffff), Color(0x00ffffff)],
                        stops: [0, .36, .7, 1],
                      )
                    : const LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [Color(0x00ffffff), Color(0x18ffffff), Color(0x6Bffffff), Color(0x00ffffff)],
                        stops: [.04, .32, .73, .96],
                      ))
                .createShader(rect),
        child: ShaderMask(
          blendMode: BlendMode.dstIn,
          shaderCallback: (rect) =>
              (header
                      ? const LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [Color(0x00ffffff), Color(0xffffffff), Color(0xffffffff), Color(0x00ffffff)],
                          stops: [.04, .24, .52, .96],
                        )
                      : const LinearGradient(colors: [Color(0xffffffff), Color(0x00ffffff)], stops: [.62, .98]))
                  .createShader(rect),
          // 반 픽셀에 걸린 마스크 경계에 원본 사진이 한 줄 남지 않도록 투명한 여백을 둔다.
          child: Padding(
            padding: EdgeInsets.fromLTRB(header ? 2 : 0, 2, 2, 2),
            child: ColorFiltered(
              colorFilter: const ColorFilter.mode(Color(0x88758292), BlendMode.saturation),
              child: image,
            ),
          ),
        ),
      );
    }
    const clear = Color(0x00000000);
    const ink = Color(0xffffffff);
    return ShaderMask(
      blendMode: BlendMode.dstIn,
      shaderCallback: (rect) =>
          (header
                  ? const LinearGradient(
                      colors: [clear, clear, Color(0x88ffffff), clear, clear],
                      stops: [0, .31, .62, .86, 1],
                    )
                  : const LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [clear, ink, ink],
                      stops: [0, .42, 1],
                    ))
              .createShader(rect),
      child: image,
    );
  }

  Widget _appearance() {
    final theme = widget.theme;
    final p = context.pal;
    final light = p.brightness == Brightness.light;
    return Column(
      key: const ValueKey('settings-group-appearance'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (theme.palette.isPanorama)
          _SettingRow(
            first: true,
            title: L.palettePanorama,
            hint: L.panoramaHint,
            control: Segmented<PaletteChoice>(
              keyPrefix: 'palette',
              semanticPrefix: L.paletteLabel,
              value: theme.palette,
              onChanged: theme.setPalette,
              options: [
                for (final choice in PaletteChoice.values)
                  if (choice.isPanorama)
                    SegmentOption(choice, _name(choice), id: choice.name),
              ],
            ),
          )
        else
          _SettingRow(
            first: true,
            title: L.themeLabel,
            hint: L.settingsThemeHint,
            control: Segmented<ThemeChoice>(
              keyPrefix: 'theme',
              semanticPrefix: L.themeLabel,
              value: theme.choice,
              onChanged: theme.setChoice,
              options: [
                SegmentOption(ThemeChoice.system, L.themeSystem, id: 'system'),
                SegmentOption(ThemeChoice.light, L.themeLight, id: 'light'),
                SegmentOption(ThemeChoice.dark, L.themeDark, id: 'dark'),
              ],
            ),
          ),
        const SizedBox(height: 10),
        Text(L.paletteLabel, style: F.title(size: 15, weight: 590, color: p.fg)),
        const SizedBox(height: 12),
        LayoutBuilder(
          builder: (context, box) {
            final width = box.maxWidth;
            final small = width < 324 ? width : ((width - 24) / 3).floorToDouble();
            final large = width < 324 ? width : (width - 12) / 2;
            final h = (MediaQuery.sizeOf(context).height * .18 - 28).clamp(75.0, 116.0);
            return Wrap(
              spacing: 12,
              runSpacing: 12,
              children: [
                for (final choice in [PaletteChoice.basic, PaletteChoice.forest, PaletteChoice.grandPrix])
                  _card(choice, small, h, light),
                _card(theme.panoramaStyle, large, h, light),
                _card(PaletteChoice.sketchbook, large, h, light),
              ],
            );
          },
        ),
        const SizedBox(height: 18),
        _SettingRow(
          title: L.backgroundArt,
          control: SettingsSwitch(
            key: ValueKey('art-switch'),
            label: L.backgroundArt,
            on: theme.showArt,
            change: theme.setArt,
          ),
        ),
      ],
    );
  }

  String _name(PaletteChoice choice) => switch (choice) {
    PaletteChoice.basic => L.paletteBasic,
    PaletteChoice.sketchbook => L.paletteSketchbook,
    PaletteChoice.forest => L.paletteForest,
    PaletteChoice.grandPrix => L.paletteGrandPrix,
    PaletteChoice.midnight => L.paletteMidnight,
    PaletteChoice.aurora => L.paletteAurora,
    PaletteChoice.sunset => L.paletteSunset,
  };

  Widget _card(PaletteChoice choice, double width, double height, bool light) {
    final p = context.pal;
    final selected = choice == widget.theme.palette;
    final circuitLight = widget.theme.showArt && choice == PaletteChoice.grandPrix && light;
    final label = choice.isPanorama ? L.palettePanorama : _name(choice);
    final id = choice.isPanorama ? 'panorama' : choice.name;
    final (day, night) = palettesOf(choice);
    final tone = light ? day : night;
    Widget bar(double width, Color color) => Container(
      width: width,
      height: 4,
      margin: const EdgeInsets.only(top: 6),
      decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(3)),
    );
    return SizedBox(
      width: width,
      child: Semantics(
        button: true,
        selected: selected,
        child: Material(
          color: p.panel,
          clipBehavior: Clip.antiAlias,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: BorderSide(color: selected ? p.brand : p.line, width: selected ? 2 : 1),
          ),
          child: InkWell(
            key: ValueKey('palette-$id'),
            onTap: () => widget.theme.setPalette(choice),
            child: Column(
              children: [
                SizedBox(
                  height: height,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      ColoredBox(color: tone.surface),
                      if (widget.theme.showArt) _art(choice),
                      if (circuitLight)
                        DecoratedBox(
                          key: const ValueKey('circuit-card-fade'),
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              colors: [tone.bg.withValues(alpha: .9), tone.bg.withValues(alpha: .22), p.panel],
                              stops: const [0, .72, 1],
                            ),
                          ),
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                colors: [p.panel, p.panel.withValues(alpha: 0)],
                                stops: const [.08, .55],
                              ),
                            ),
                          ),
                        ),
                      Align(
                        alignment: Alignment.centerLeft,
                        child: Container(
                          width: width * .25,
                          padding: const EdgeInsets.all(9),
                          color: circuitLight ? null : tone.panel.withValues(alpha: .78),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              FittedBox(
                                child: Text('pitwall', style: F.title(size: 10, weight: 600, color: tone.fg)),
                              ),
                              bar(54, tone.brand),
                              bar(39, tone.muted),
                              bar(48, tone.muted),
                            ],
                          ),
                        ),
                      ),
                      if (choice == PaletteChoice.basic && height >= 100)
                        Positioned(
                          left: width * .29,
                          right: width * .05,
                          bottom: height * .12,
                          child: Container(
                            color: tone.panel,
                            padding: const EdgeInsets.all(6),
                            child: Text(
                              '> flutter test',
                              style: F.code(size: 10, color: tone.brand),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ),
                      if (choice == PaletteChoice.basic || choice == PaletteChoice.forest)
                        Positioned(
                          left: width * .64,
                          right: width * .04,
                          top: height * .12,
                          child: Container(
                            padding: const EdgeInsets.all(9),
                            decoration: BoxDecoration(
                              color: tone.panel.withValues(alpha: .85),
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(color: tone.line),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [bar(30, tone.question), bar(62, tone.muted), bar(42, tone.muted)],
                            ),
                          ),
                        ),
                      if ((!choice.isPanorama && choice != PaletteChoice.sketchbook) || !widget.theme.showArt)
                        Positioned(
                          left: width * .29,
                          top: height * .12,
                          child: Container(
                            width: width * .32,
                            padding: const EdgeInsets.all(9),
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(6),
                              color: tone.panel.withValues(alpha: .85),
                              border: Border.all(color: tone.line),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [bar(38, tone.brand), bar(86, tone.muted), bar(58, tone.muted)],
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.all(10),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text.rich(
                          TextSpan(
                            text: label,
                            children: [
                              if (choice.isPanorama)
                                TextSpan(
                                  text: '  ${_name(choice)}',
                                  style: F.text(size: 12, color: p.muted),
                                ),
                            ],
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: F.text(size: 13, weight: 560, color: p.fg),
                        ),
                      ),
                      if (width > (choice.isPanorama ? 255 : 200))
                        for (final color in [tone.surface, tone.brand, tone.question])
                          Container(
                            margin: const EdgeInsets.only(right: 6),
                            width: 10,
                            height: 10,
                            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
                          ),
                      Icon(
                        selected ? Icons.check_circle : Icons.radio_button_unchecked,
                        size: 17,
                        color: selected ? p.brand : p.faint,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
