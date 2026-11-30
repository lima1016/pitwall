// pitwall 데스크톱 앱 (DESIGN.md 9장 M5). 서버 REST/WebSocket API의 클라이언트.

import 'package:material_ui/material_ui.dart';

import 'i18n/ko.dart';
import 'settings/app_settings.dart';
import 'state/board_controller.dart';
import 'theme/tokens.dart';
import 'ui/board_view.dart';
import 'ui/sidebar.dart';

void main() {
  final controller = BoardController()..start();
  final theme = ThemeController(SettingsStore.forEnvironment());
  runApp(PitwallApp(controller: controller, theme: theme));
}

/// 팔레트 하나로 Material 테마를 만든다. 위젯은 `context.pal`로 같은 값을 읽는다.
ThemeData themeFor(Palette p) {
  final base = ThemeData(brightness: p.brightness, useMaterial3: true);
  return base.copyWith(
    extensions: [p],
    scaffoldBackgroundColor: p.bg,
    canvasColor: p.bg,
    colorScheme: base.colorScheme.copyWith(primary: p.brand, surface: p.panel, onSurface: p.fg, error: p.bad),
    textTheme: base.textTheme.apply(
      fontFamily: F.sans,
      fontFamilyFallback: F.sansFallback,
      bodyColor: p.fg,
      displayColor: p.fg,
    ),
    iconTheme: IconThemeData(color: p.muted),
    tooltipTheme: TooltipThemeData(
      decoration: BoxDecoration(
        color: p.surfaceHover,
        borderRadius: BorderRadius.circular(R.sm),
        border: Border.all(color: p.line),
      ),
      textStyle: F.text(size: 12, color: p.fg2),
    ),
    textSelectionTheme: TextSelectionThemeData(selectionColor: p.ring, cursorColor: p.accent),
    dialogTheme: DialogThemeData(backgroundColor: p.surface),
  );
}

class PitwallApp extends StatelessWidget {
  const PitwallApp({super.key, required this.controller, required this.theme});
  final BoardController controller;
  final ThemeController theme;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: theme,
      builder: (context, _) => MaterialApp(
        title: Ko.appName,
        debugShowCheckedModeBanner: false,
        theme: themeFor(Palette.light),
        darkTheme: themeFor(Palette.dark),
        themeMode: theme.choice.mode,
        // 테마 전환은 즉시 바꾼다 (보간된 중간 색은 의미가 없다).
        themeAnimationDuration: Duration.zero,
        home: Scaffold(
          body: ListenableBuilder(
            listenable: controller,
            builder: (context, _) => Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Sidebar(controller: controller),
                Expanded(child: MainArea(controller: controller, theme: theme)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
