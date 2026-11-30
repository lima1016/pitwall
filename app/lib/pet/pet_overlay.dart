// 펫 오버레이 (DESIGN.md 8.1 "펫 (앱)" 위치·클릭 통과·말풍선).
// 앱 셸의 Stack에 [PetLayer] 하나만 얹는다. 펫 그림은 IgnorePointer라 그 자리 클릭도 아래로 가고,
// 클릭을 받는 것은 말풍선뿐이다. 오버레이의 나머지 영역은 hit test 대상이 아니다.

import 'package:material_ui/material_ui.dart';

import '../i18n/ko.dart';
import '../theme/tokens.dart';
import '../ui/dialog_kit.dart';
import 'pet_controller.dart';
import 'pet_figure.dart';
import 'pet_mood.dart';
import 'pet_settings.dart';

/// 상단 바 펫 버튼이 컨트롤러를 찾는 곳. 없으면(테스트) 버튼이 숨는다.
class PetScope extends InheritedNotifier<PetController> {
  const PetScope({super.key, required PetController controller, required super.child}) : super(notifier: controller);

  static PetController? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<PetScope>()?.notifier;
}

/// 사이드바 위치에서 창 아래로부터의 거리: 사이드바 연결 상태 줄(약 49px) 위.
const petSidebarBottom = 56.0;
const petEdge = S.s3;

String petMoodLabel(PetMood m) => switch (m) {
  PetMood.idle => Ko.petMoodIdle,
  PetMood.working => Ko.petMoodWorking,
  PetMood.waiting => Ko.petMoodWaiting,
  PetMood.done => Ko.petMoodDone,
};

/// 셸 Stack의 자식으로 넣는다. [sidebarWidth]는 사이드바 위젯의 폭 상수.
class PetLayer extends StatelessWidget {
  const PetLayer({super.key, required this.pet, required this.sidebarWidth});
  final PetController pet;
  final double sidebarWidth;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: pet,
    builder: (context, _) {
      final s = pet.settings;
      if (!s.enabled) return const Positioned(left: 0, top: 0, child: SizedBox.shrink());
      final size = s.size.toDouble();
      final sidebar = s.position == PetPosition.sidebar;
      final bubble = pet.bubble;
      final figure = IgnorePointer(
        child: Semantics(
          label: petMoodLabel(pet.mood),
          child: PetFigure(
            key: const ValueKey('pet-figure'),
            mood: pet.mood,
            svg: pet.svgFor(pet.mood),
            size: size,
          ),
        ),
      );
      final column = Column(
        key: const ValueKey('pet-layer'),
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: sidebar ? CrossAxisAlignment.start : CrossAxisAlignment.end,
        children: [
          AnimatedSwitcher(
            duration: const Duration(milliseconds: 160),
            transitionBuilder: (child, a) => FadeTransition(
              opacity: a,
              child: SlideTransition(
                position: Tween(begin: const Offset(0, 0.15), end: Offset.zero).animate(a),
                child: child,
              ),
            ),
            child: bubble == null
                ? const SizedBox.shrink(key: ValueKey('pet-no-bubble'))
                : Padding(
                    key: const ValueKey('pet-bubble'),
                    padding: const EdgeInsets.only(bottom: S.s1 + 2),
                    child: PetBubbleView(
                      bubble: bubble,
                      tailLeft: sidebar,
                      tailInset: size / 2,
                      maxWidth: sidebar ? sidebarWidth - petEdge * 2 : 280,
                      onTap: pet.openFirstWaiting,
                    ),
                  ),
          ),
          figure,
        ],
      );
      return sidebar
          ? Positioned(left: petEdge, bottom: petSidebarBottom, child: column)
          : Positioned(right: petEdge, bottom: petEdge, child: column);
    },
  );
}

/// 말풍선: 개수 + 첫 대기 세션 이름. 꼬리가 펫 쪽을 가리킨다. 누르면 그 세션 크게 보기.
class PetBubbleView extends StatelessWidget {
  const PetBubbleView({
    super.key,
    required this.bubble,
    required this.onTap,
    required this.maxWidth,
    required this.tailLeft,
    required this.tailInset,
  });
  final PetBubble bubble;
  final VoidCallback onTap;
  final double maxWidth;

  /// 꼬리를 왼쪽(사이드바) 또는 오른쪽(구석)에 둔다. [tailInset]은 그쪽 끝에서 꼬리 가운데까지.
  final bool tailLeft;
  final double tailInset;

  static const _tailW = 12.0;
  static const _tailH = 6.0;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final border = p.hot.withValues(alpha: 0.45);
    final inset = (tailInset - _tailW / 2).clamp(R.lg, double.infinity);
    return Semantics(
      container: true,
      label: '${bubble.title}, ${bubble.subtitle}. ${Ko.petBubbleOpenHint}',
      excludeSemantics: true,
      button: true,
      child: Tooltip(
        message: Ko.petBubbleOpenHint,
        waitDuration: const Duration(milliseconds: 600),
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: maxWidth),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: tailLeft ? CrossAxisAlignment.start : CrossAxisAlignment.end,
            children: [
              PwPressable(
                onPressed: onTap,
                color: p.surface,
                hoverColor: p.fillHover,
                borderColor: border,
                radius: R.md + 2,
                padding: const EdgeInsets.fromLTRB(10, 7, 8, 7),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 7,
                      height: 7,
                      decoration: BoxDecoration(color: p.hot, shape: BoxShape.circle),
                    ),
                    const SizedBox(width: S.s2),
                    Flexible(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            bubble.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: F.text(size: 12, weight: 590, color: p.fg),
                          ),
                          const SizedBox(height: 1),
                          Text(
                            bubble.subtitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: F.text(size: 11, color: p.muted),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: S.s1 + 2),
                    Icon(Icons.chevron_right, size: 14, color: p.muted),
                  ],
                ),
              ),
              Padding(
                padding: tailLeft ? EdgeInsets.only(left: inset) : EdgeInsets.only(right: inset),
                child: CustomPaint(
                  size: const Size(_tailW, _tailH),
                  painter: _TailPainter(fill: p.surface, border: border),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 아래를 가리키는 작은 삼각형. 위쪽 변은 말풍선 테두리와 겹쳐 지운다.
class _TailPainter extends CustomPainter {
  const _TailPainter({required this.fill, required this.border});
  final Color fill;
  final Color border;

  @override
  void paint(Canvas canvas, Size size) {
    final path = Path()
      ..moveTo(0, -1)
      ..lineTo(size.width / 2, size.height)
      ..lineTo(size.width, -1);
    canvas.drawPath(path..close(), Paint()..color = fill);
    final edge = Path()
      ..moveTo(0, -0.5)
      ..lineTo(size.width / 2, size.height)
      ..lineTo(size.width, -0.5);
    canvas.drawPath(
      edge,
      Paint()
        ..color = border
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1,
    );
  }

  @override
  bool shouldRepaint(_TailPainter old) => old.fill != fill || old.border != border;
}
