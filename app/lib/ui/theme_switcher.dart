// 상단 바의 테마 전환: [라이트] [다크] [시스템] 세그먼트 컨트롤 (DESIGN.md 8.1 "라이트 테마").

import 'package:material_ui/material_ui.dart';

import '../i18n/strings.dart';
import '../settings/app_settings.dart';
import '../theme/tokens.dart';

class ThemeSwitcher extends StatelessWidget {
  const ThemeSwitcher({super.key, required this.controller});
  final ThemeController controller;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    Widget option(ThemeChoice c, String label, IconData icon) {
      final selected = controller.choice == c;
      return Semantics(
        button: true,
        selected: selected,
        label: '${L.themeLabel}: $label',
        excludeSemantics: true,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          child: GestureDetector(
            onTap: () => controller.setChoice(c),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 120),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: selected ? p.surface : const Color(0x00000000),
                borderRadius: BorderRadius.circular(R.pill),
                border: Border.all(color: selected ? p.line : const Color(0x00000000)),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(icon, size: 13, color: selected ? p.accent : p.muted),
                  const SizedBox(width: S.s1),
                  Text(label, style: F.text(size: 12, weight: selected ? 590 : 400, color: selected ? p.fg : p.muted)),
                ],
              ),
            ),
          ),
        ),
      );
    }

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
          option(ThemeChoice.light, L.themeLight, Icons.light_mode_outlined),
          option(ThemeChoice.dark, L.themeDark, Icons.dark_mode_outlined),
          option(ThemeChoice.system, L.themeSystem, Icons.desktop_windows_outlined),
        ],
      ),
    );
  }
}
