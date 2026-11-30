// 화면 언어 (DESIGN.md 8.1 "언어").
// - LanguageSwitcher: 상단 바의 [시스템] [한국어] [English] 세그먼트 컨트롤. 테마 전환과 같은 모양이다.
// - LanguageScope: 언어가 바뀌면 그 아래 모든 위젯(const 위젯, 열린 대화상자 포함)을 다시 그린다.
//   위젯 상태(터미널, 입력값, 스크롤, 분할)는 그대로 둔다. Windows 표시 언어가 바뀐 것도 여기서 받는다.

import 'package:material_ui/material_ui.dart';

import '../i18n/strings.dart';
import '../settings/app_settings.dart';
import '../theme/tokens.dart';
import 'dashboard.dart' show ViewSwitcher;

class LanguageSwitcher extends StatelessWidget {
  const LanguageSwitcher({super.key, required this.controller});
  final LanguageController controller;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    // 좁은 창에서는 보기 전환과 같은 기준으로 짧게(아이콘·KO·EN) 보이고 이름은 툴팁으로.
    final compact = MediaQuery.sizeOf(context).width < ViewSwitcher.compactBelow;
    Widget option(LanguageChoice c, String label, {IconData? icon, required String short}) {
      final selected = controller.choice == c;
      final fg = selected ? p.fg : p.muted;
      final pill = AnimatedContainer(
        duration: const Duration(milliseconds: 120),
        padding: EdgeInsets.symmetric(horizontal: compact ? 8 : 10, vertical: 4),
        decoration: BoxDecoration(
          color: selected ? p.surface : const Color(0x00000000),
          borderRadius: BorderRadius.circular(R.pill),
          border: Border.all(color: selected ? p.line : const Color(0x00000000)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) Icon(icon, size: 13, color: selected ? p.accent : p.muted),
            if (icon != null && !(compact && short.isEmpty)) const SizedBox(width: S.s1),
            if (!compact || short.isNotEmpty)
              Text(compact ? short : label, style: F.text(size: 12, weight: selected ? 590 : 400, color: fg)),
          ],
        ),
      );
      return Semantics(
        key: ValueKey('language-${c.wire}-option'),
        button: true,
        selected: selected,
        label: '${L.languageLabel}: $label',
        excludeSemantics: true,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          child: GestureDetector(
            key: ValueKey('language-${c.wire}'),
            onTap: () => controller.setChoice(c),
            child: compact ? Tooltip(message: label, child: pill) : pill,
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
          option(LanguageChoice.system, L.languageSystem, icon: Icons.translate, short: ''),
          option(LanguageChoice.ko, L.languageKo, short: 'KO'),
          option(LanguageChoice.en, L.languageEn, short: 'EN'),
        ],
      ),
    );
  }
}

class LanguageScope extends StatefulWidget {
  const LanguageScope({super.key, required this.controller, required this.child});
  final LanguageController controller;
  final Widget child;

  @override
  State<LanguageScope> createState() => _LanguageScopeState();
}

class _LanguageScopeState extends State<LanguageScope> with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_changed);
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didUpdateWidget(LanguageScope old) {
    super.didUpdateWidget(old);
    if (old.controller != widget.controller) {
      old.controller.removeListener(_changed);
      widget.controller.addListener(_changed);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.controller.removeListener(_changed);
    super.dispose();
  }

  @override
  void didChangeLocales(List<Locale>? locales) => widget.controller.systemLocaleChanged();

  /// 문구는 전역 사전(`L`)에서 읽으므로 의존성 추적이 없다. 그래서 아래 모든 요소를 다시 그리게 표시한다.
  /// const 위젯과 대화상자(Navigator 오버레이)도 이 아래에 있다. 요소를 새로 만들지 않으므로 상태는 남는다.
  void _changed() {
    void mark(Element e) {
      e.markNeedsBuild();
      e.visitChildren(mark);
    }

    if (mounted) (context as Element).visitChildren(mark);
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
