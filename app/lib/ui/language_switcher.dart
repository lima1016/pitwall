// 화면 언어 (DESIGN.md 8.1 "언어").
// LanguageScope: 언어가 바뀌면 그 아래 모든 위젯(const 위젯, 열린 대화상자 포함)을 다시 그린다.
// 위젯 상태(터미널, 입력값, 스크롤, 분할)는 그대로 둔다. Windows 표시 언어가 바뀐 것도 여기서 받는다.
// 언어 전환 자체는 M6.0부터 설정 창 "일반"에 있다 (settings_dialog.dart).

import 'package:material_ui/material_ui.dart';

import '../settings/app_settings.dart';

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
