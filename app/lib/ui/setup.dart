import 'package:material_ui/material_ui.dart';

import '../i18n/strings.dart';
import '../theme/tokens.dart';

const setupOrange = Color(0xffffae6b);

/// 설치와 첫 실행이 함께 쓰는 화면. 작은 창에서는 그림을 접고 본문만 스크롤한다.
class SetupFrame extends StatelessWidget {
  const SetupFrame({
    super.key,
    required this.title,
    required this.version,
    required this.children,
    required this.actions,
  });
  final String title, version;
  final List<Widget> children, actions;

  @override
  Widget build(BuildContext context) => Material(
    color: const Color(0xff1d1f26),
    child: LayoutBuilder(
      builder: (context, box) => Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (box.maxWidth >= 704)
            SizedBox(
              width: box.maxWidth * .375,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  Image.asset('assets/theme/circuit/dusk.webp', fit: BoxFit.cover, alignment: const Alignment(.74, 0)),
                  const DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [Color(0xaa070d20), Color(0x00070d20), Color(0xe6070d20)],
                      ),
                    ),
                  ),
                  const Positioned(
                    left: 26,
                    top: 26,
                    child: Text(
                      'pitwall',
                      style: TextStyle(
                        color: Colors.white,
                        fontFamily: F.sans,
                        fontSize: 24,
                        fontWeight: FontWeight.w800,
                        letterSpacing: -1,
                      ),
                    ),
                  ),
                  Positioned(
                    left: 26,
                    bottom: 26,
                    child: Text(
                      version,
                      style: const TextStyle(
                        color: Colors.white,
                        fontFamily: F.mono,
                        fontFamilyFallback: [F.sans],
                        fontSize: 13,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          Expanded(
            child: Center(
              child: SingleChildScrollView(
                padding: EdgeInsets.all(box.maxWidth < 480 ? 18 : 34),
                child: DefaultTextStyle(
                  style: const TextStyle(fontFamily: F.sans, color: Color(0xffc1c6d3), fontSize: 14, height: 1.5),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        title,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 27,
                          letterSpacing: -.7,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 23),
                      ...children,
                      const SizedBox(height: 28),
                      Wrap(alignment: WrapAlignment.end, spacing: 10, runSpacing: 8, children: actions),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    ),
  );
}

class SetupAction extends StatelessWidget {
  const SetupAction(this.label, this.action, {super.key, this.primary = false});
  final String label;
  final VoidCallback action;
  final bool primary;
  @override
  Widget build(BuildContext context) => TextButton(
    style: TextButton.styleFrom(
      backgroundColor: primary ? setupOrange : Colors.transparent,
      foregroundColor: primary ? const Color(0xff231608) : const Color(0xffd4d7e1),
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(9)),
    ),
    onPressed: action,
    child: Text(label, style: const TextStyle(fontWeight: FontWeight.bold)),
  );
}

class SetupPage extends StatefulWidget {
  const SetupPage({
    super.key,
    required this.path,
    required this.version,
    required this.onExit,
    this.allowDesktop = true,
  });
  final String path, version;
  final ValueChanged<int> onExit;
  final bool allowDesktop;
  @override
  State<SetupPage> createState() => _SetupPageState();
}

class _SetupPageState extends State<SetupPage> {
  late bool desktop = widget.allowDesktop;
  bool launch = true;

  Widget option(String label, bool value, ValueChanged<bool> change) => CheckboxListTile(
    title: Text(label, style: const TextStyle(color: Colors.white, fontSize: 14)),
    activeColor: setupOrange,
    checkColor: Colors.black,
    contentPadding: EdgeInsets.zero,
    controlAffinity: ListTileControlAffinity.leading,
    value: value,
    onChanged: (v) => setState(() => change(v == true)),
  );

  @override
  Widget build(BuildContext context) => Scaffold(
    body: SetupFrame(
      title: L.setupTitle,
      version: widget.version,
      actions: [
        SetupAction(L.permCancel, () => widget.onExit(0)),
        SetupAction(L.setupInstall, () => widget.onExit(20 + (desktop ? 1 : 0) + (launch ? 2 : 0)), primary: true),
      ],
      children: [
        Text(L.setupPath),
        const SizedBox(height: 8),
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(color: const Color(0xff15171d), borderRadius: BorderRadius.circular(8)),
          child: Text(
            widget.path,
            style: const TextStyle(fontFamily: F.mono, fontFamilyFallback: [F.sans], color: Colors.white),
          ),
        ),
        const SizedBox(height: 7),
        Text(L.setupHint, style: const TextStyle(fontSize: 12)),
        const SizedBox(height: 14),
        if (widget.allowDesktop) option(L.setupDesktop, desktop, (v) => desktop = v),
        option(L.setupLaunch, launch, (v) => launch = v),
      ],
    ),
  );
}
