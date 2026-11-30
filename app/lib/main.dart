// pitwall 데스크톱 앱 (DESIGN.md 9장 M5). 서버 REST/WebSocket API의 클라이언트.
// M5.1: 서버 연결 + 읽기 전용 세션 보드. M5.1+: 서버가 없으면 띄우고, 창을 닫을 때 정리한다.

import 'package:material_ui/material_ui.dart';

import 'i18n/ko.dart';
import 'server/supervisor.dart';
import 'state/board_controller.dart';
import 'theme/tokens.dart';
import 'ui/board_view.dart';
import 'ui/server_launch.dart';
import 'ui/sidebar.dart';

void main() {
  final supervisor = ServerSupervisor();
  final controller = BoardController(ensureServer: supervisor.ensure)..start();
  runApp(PitwallApp(controller: controller, supervisor: supervisor));
}

class PitwallApp extends StatelessWidget {
  const PitwallApp({super.key, required this.controller, this.supervisor});
  final BoardController controller;

  /// 없으면(테스트) 서버 자동 실행·종료 확인을 붙이지 않는다.
  final ServerSupervisor? supervisor;

  @override
  Widget build(BuildContext context) {
    final base = ThemeData(brightness: Brightness.dark, useMaterial3: true);
    final sup = supervisor;
    Widget body = ListenableBuilder(
      listenable: controller,
      builder: (context, _) => Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Sidebar(controller: controller),
          Expanded(
            child: sup == null
                ? MainArea(controller: controller)
                : LaunchGate(supervisor: sup, onRetry: controller.retry, child: MainArea(controller: controller)),
          ),
        ],
      ),
    );
    if (sup != null) body = ExitGuard(supervisor: sup, child: body);
    return MaterialApp(
      title: Ko.appName,
      debugShowCheckedModeBanner: false,
      theme: base.copyWith(
        scaffoldBackgroundColor: C.bg,
        colorScheme: base.colorScheme.copyWith(primary: C.brand, surface: C.panel, onSurface: C.fg),
        textTheme: base.textTheme.apply(
          fontFamily: F.sans,
          fontFamilyFallback: F.sansFallback,
          bodyColor: C.fg,
          displayColor: C.fg,
        ),
        tooltipTheme: TooltipThemeData(
          decoration: BoxDecoration(
            color: C.surfaceHover,
            borderRadius: BorderRadius.circular(R.sm),
            border: Border.all(color: C.line),
          ),
          textStyle: F.text(size: 12, color: C.fg2),
        ),
        textSelectionTheme: const TextSelectionThemeData(selectionColor: C.ring),
      ),
      home: Scaffold(body: body),
    );
  }
}
