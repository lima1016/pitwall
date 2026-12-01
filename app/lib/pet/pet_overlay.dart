// 펫 오버레이 (DESIGN.md 8.1 "펫 (앱)" 위치·클릭 통과·말풍선).
// 앱 셸의 Stack에 [PetLayer] 하나만 얹는다. 펫 그림은 IgnorePointer라 그 자리 클릭도 아래로 가고,
// 클릭을 받는 것은 말풍선뿐이다. 오버레이의 나머지 영역은 hit test 대상이 아니다.

import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../i18n/strings.dart';
import '../theme/tokens.dart';
import '../ui/dialog_kit.dart';
import 'pet_controller.dart';
import 'pet_figure.dart';
import 'pet_mood.dart';
import 'pet_settings.dart';

/// 사이드바 아래쪽 펫 버튼(빠른 패널)이 컨트롤러를 찾는 곳. 없으면(테스트) 버튼이 숨는다.
class PetScope extends InheritedNotifier<PetController> {
  const PetScope({super.key, required PetController controller, required super.child}) : super(notifier: controller);

  static PetController? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<PetScope>()?.notifier;
}

/// 사이드바 위치에서 창 아래로부터의 거리: 사이드바 연결 상태 줄(약 49px) 위.
const petSidebarBottom = 56.0;
const petEdge = S.s3;

/// 실제로 그리는 펫 크기. 설정 값([size], 48~320)을 위치·창 크기에 맞춰 줄인다:
/// 사이드바 위치는 사이드바 폭 안(양쪽 [petEdge]), 어느 위치든 창 짧은 변의 절반까지. 최소 48.
double petDisplaySize(int size, PetPosition position, {required double sidebarWidth, required Size window}) {
  var d = size.toDouble();
  if (position == PetPosition.sidebar) d = math.min(d, sidebarWidth - petEdge * 2);
  d = math.min(d, window.shortestSide / 2);
  return math.max(d, minPetSize.toDouble());
}

String petMoodLabel(PetMood m) => switch (m) {
  PetMood.idle => L.petMoodIdle,
  PetMood.working => L.petMoodWorking,
  PetMood.waiting => L.petMoodWaiting,
  PetMood.done => L.petMoodDone,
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
      final sidebar = s.position == PetPosition.sidebar;
      final size = petDisplaySize(s.size, s.position, sidebarWidth: sidebarWidth, window: MediaQuery.sizeOf(context));
      final bubble = pet.bubble;
      final figure = IgnorePointer(
        child: Semantics(
          label: petMoodLabel(pet.mood),
          child: PetFigure(
            key: const ValueKey('pet-figure'),
            mood: pet.mood,
            art: pet.artFor(pet.mood),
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
                    // 대기 중에 펫이 뛰어올라도 말풍선을 덮지 않게 그 높이만큼 띄운다.
                    padding: EdgeInsets.only(bottom: S.s1 + 2 + petPeakRise(PetMood.waiting, size)),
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
      // 펫은 매 프레임 움직이므로 자기 칠하기 범위에 둔다. 없으면 펫 한 프레임마다 셸 전체를 다시 칠한다.
      final layer = RepaintBoundary(child: column);
      return sidebar
          ? Positioned(left: petEdge, bottom: petSidebarBottom, child: layer)
          : Positioned(right: petEdge, bottom: petEdge, child: layer);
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
    // 펫이 크면 꼬리가 펫 가운데를 가리키도록 말풍선을 최소 그 자리까지 넓힌다(최대 폭 안에서).
    final minWidth = math.min(inset + _tailW + R.lg, maxWidth);
    return Semantics(
      container: true,
      label: '${bubble.title}, ${bubble.subtitle}. ${L.petBubbleOpenHint}',
      excludeSemantics: true,
      button: true,
      child: Tooltip(
        message: L.petBubbleOpenHint,
        waitDuration: const Duration(milliseconds: 600),
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: maxWidth),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: tailLeft ? CrossAxisAlignment.start : CrossAxisAlignment.end,
            children: [
              ConstrainedBox(
                constraints: BoxConstraints(minWidth: minWidth),
                child: PwPressable(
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
              ),
              Padding(
                padding: tailLeft ? EdgeInsets.only(left: inset) : EdgeInsets.only(right: inset),
                child: CustomPaint(
                  key: const ValueKey('pet-bubble-tail'),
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
