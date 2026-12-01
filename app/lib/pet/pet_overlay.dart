// 펫 오버레이 (DESIGN.md 8.1 "펫 (앱)" 위치·끌어 옮기기·말풍선).
// 앱 셸의 Stack에 [PetLayer] 하나만 얹는다. 펫 그림은 끌어서 아무 데나 옮길 수 있고(놓은 자리를 저장),
// 오른쪽 클릭이면 펫 빠른 패널을 연다. 클릭을 받는 것은 펫 그림과 말풍선뿐이고 오버레이의 나머지 영역은
// hit test 대상이 아니다.

import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../i18n/strings.dart';
import '../theme/tokens.dart';
import '../ui/dialog_kit.dart';
import 'pet_controller.dart';
import 'pet_figure.dart';
import 'pet_mood.dart';
import 'pet_quick.dart' show showPetQuickPanel;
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
/// 사이드바 위치는 사이드바 폭 안(양쪽 [petEdge], 사이드바를 접었으면 줄이지 않는다),
/// 어느 위치든 창 짧은 변의 절반까지. 최소 48.
double petDisplaySize(int size, PetPosition position, {required double sidebarWidth, required Size window}) {
  var d = size.toDouble();
  if (position == PetPosition.sidebar && sidebarWidth > 0) d = math.min(d, sidebarWidth - petEdge * 2);
  d = math.min(d, window.shortestSide / 2);
  return math.max(d, minPetSize.toDouble());
}

String petMoodLabel(PetMood m) => switch (m) {
  PetMood.idle => L.petMoodIdle,
  PetMood.working => L.petMoodWorking,
  PetMood.waiting => L.petMoodWaiting,
  PetMood.done => L.petMoodDone,
};

/// 셸 Stack의 자식으로 넣는다. [sidebarWidth]는 지금 보이는 사이드바 폭(접었으면 0).
class PetLayer extends StatefulWidget {
  const PetLayer({super.key, required this.pet, required this.sidebarWidth});
  final PetController pet;
  final double sidebarWidth;

  @override
  State<PetLayer> createState() => _PetLayerState();
}

class _PetLayerState extends State<PetLayer> {
  /// 끄는 중인 펫 그림의 왼쪽·아래 (오버레이 좌표). 놓으면 저장하고 null.
  Offset? _drag;

  /// 누른 곳(화면 좌표)과 그때 펫 자리.
  Offset? _grab;
  Offset? _grabAt;

  PetController get pet => widget.pet;

  /// 펫 그림의 왼쪽·아래 자리 (오버레이 좌표, y는 아래에서 잰다).
  Offset _rest(PetSettings s, Size area, double size) {
    final sidebar = widget.sidebarWidth > 0;
    return switch (s.position) {
      PetPosition.sidebar => Offset(petEdge, sidebar ? petSidebarBottom : petEdge),
      PetPosition.corner => Offset(area.width - petEdge - size, petEdge),
      PetPosition.free => Offset(
        petEdge + s.freeX * _range(area.width, size),
        petEdge + s.freeY * _range(area.height, size),
      ),
    };
  }

  static double _range(double side, double size) => math.max(0.0, side - size - petEdge * 2);

  Offset _clamp(Offset o, Size area, double size) => Offset(
    o.dx.clamp(petEdge, petEdge + _range(area.width, size)).toDouble(),
    o.dy.clamp(petEdge, petEdge + _range(area.height, size)).toDouble(),
  );

  void _openPanel(BuildContext figureContext) {
    final box = figureContext.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return;
    showPetQuickPanel(context, pet: pet, anchor: box.localToGlobal(Offset.zero) & box.size);
  }

  @override
  Widget build(BuildContext context) => Positioned.fill(
    child: ListenableBuilder(
      listenable: pet,
      builder: (context, _) => LayoutBuilder(builder: (context, box) => _build(context, box.biggest)),
    ),
  );

  Widget _build(BuildContext context, Size area) {
    final s = pet.settings;
    // 빈 Stack은 hit test 대상이 아니다: 펫을 끄면 오버레이 전체가 아래로 통과한다.
    if (!s.enabled) return const Stack();
    final size = petDisplaySize(s.size, s.position, sidebarWidth: widget.sidebarWidth, window: MediaQuery.sizeOf(context));
    final at = _clamp(_drag ?? _rest(s, area, size), area, size);
    // 말풍선은 펫이 화면 왼쪽 절반이면 왼쪽 정렬(꼬리 왼쪽), 오른쪽 절반이면 오른쪽 정렬.
    final leftSide = at.dx + size / 2 <= area.width / 2;
    final inSidebar = s.position == PetPosition.sidebar && widget.sidebarWidth > 0 && _drag == null;
    final bubble = pet.bubble;
    final figure = Builder(
      builder: (figureContext) => Tooltip(
        message: L.petDragHint,
        waitDuration: const Duration(milliseconds: 900),
        child: MouseRegion(
          cursor: _drag == null ? SystemMouseCursors.grab : SystemMouseCursors.grabbing,
          child: GestureDetector(
            key: const ValueKey('pet-handle'),
            behavior: HitTestBehavior.opaque,
            // 누른 곳 기준으로 따라온다: 끌기 문턱만큼 펫이 커서보다 늦게 따라오지 않는다.
            onPanDown: (d) {
              _grab = d.globalPosition;
              _grabAt = at;
            },
            onPanStart: (_) => setState(() => _drag = at),
            onPanUpdate: (d) {
              final from = _grab ?? d.globalPosition, base = _grabAt ?? at;
              final moved = d.globalPosition - from;
              setState(() => _drag = _clamp(base + Offset(moved.dx, -moved.dy), area, size));
            },
            onPanEnd: (_) => _drop(area, size),
            // 취소(다른 제스처가 가져감 등)면 저장하지 않고 원래 자리로.
            onPanCancel: () => setState(() => _drag = null),
            onSecondaryTapUp: (_) => _openPanel(figureContext),
            child: Semantics(
              label: petMoodLabel(pet.mood),
              child: PetFigure(
                key: const ValueKey('pet-figure'),
                mood: pet.mood,
                art: pet.artFor(pet.mood),
                size: size,
              ),
            ),
          ),
        ),
      ),
    );
    final column = Column(
      key: const ValueKey('pet-layer'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: leftSide ? CrossAxisAlignment.start : CrossAxisAlignment.end,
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
                    tailLeft: leftSide,
                    tailInset: size / 2,
                    maxWidth: inSidebar ? widget.sidebarWidth - petEdge * 2 : 280,
                    onTap: pet.openFirstWaiting,
                  ),
                ),
        ),
        figure,
      ],
    );
    // 펫은 매 프레임 움직이므로 자기 칠하기 범위에 둔다. 없으면 펫 한 프레임마다 셸 전체를 다시 칠한다.
    final layer = RepaintBoundary(child: column);
    // 펫 그림의 한쪽 끝을 고정한다: 말풍선이 펫보다 넓어도 펫이 밀리지 않는다.
    return Stack(
      clipBehavior: Clip.none,
      children: [
        leftSide
            ? Positioned(left: at.dx, bottom: at.dy, child: layer)
            : Positioned(right: area.width - at.dx - size, bottom: at.dy, child: layer),
      ],
    );
  }

  /// 놓은 자리를 비율로 저장한다. 그냥 눌렀다 뗀 것(움직이지 않음)은 저장하지 않는다.
  void _drop(Size area, double size) {
    final d = _drag;
    if (d == null) return;
    setState(() => _drag = null);
    final s = pet.settings;
    final before = _clamp(_rest(s, area, size), area, size);
    if ((d - before).distance < 1) return;
    double frac(double v, double side) {
      final r = _range(side, size);
      return r <= 0 ? 0 : (v - petEdge) / r;
    }

    pet.setFreePosition(frac(d.dx, area.width), frac(d.dy, area.height));
  }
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
