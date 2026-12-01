// 펫 오버레이 (DESIGN.md 8.1 "펫 (앱)" 위치·끌어 옮기기·커서·흐리게·말풍선).
// 앱 셸의 Stack에 [PetLayer] 하나만 얹는다. 펫은 끌어서 창 안 아무 데나 옮기고(놓은 자리를 저장),
// 오른쪽 클릭이면 펫 빠른 패널을 연다. 펫 위에서는 시스템 커서 대신 손바닥 아이콘을 그린다(Windows에는
// 손바닥 커서가 없다). 빠른 패널처럼 펫 위를 덮는 화면은 [PetGripArea]로 같은 끌기를 넘겨준다.
// 클릭을 받는 것은 펫 그림과 말풍선뿐이고 오버레이의 나머지 영역은 hit test 대상이 아니다.

import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../i18n/strings.dart';
import '../theme/tokens.dart';
import '../ui/dialog_kit.dart';
import 'pet_controller.dart';
import 'pet_figure.dart';
import 'pet_grip.dart';
import 'pet_mood.dart';
import 'pet_quick.dart' show showPetQuickPanel;
import 'pet_settings.dart';

/// 사이드바 아래쪽 펫 버튼(빠른 패널)이 컨트롤러를 찾는 곳. 없으면(테스트) 버튼이 숨는다.
class PetScope extends InheritedNotifier<PetController> {
  const PetScope({super.key, required PetController controller, required super.child}) : super(notifier: controller);

  static PetController? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<PetScope>()?.notifier;
}

/// 펫과 창 가장자리 사이 최소 여백. 0이라 창 끝까지 붙여 놓을 수 있다(2026-12-01 사용자 요청).
const petEdge = 0.0;

/// 손바닥 커서 아이콘 크기.
const petPalmSize = 22.0;

/// 실제로 그리는 펫 크기. 설정 값([size], 48~320)을 창 짧은 변의 절반까지 줄인다. 최소 48.
double petDisplaySize(int size, {required Size window}) =>
    math.max(math.min(size.toDouble(), window.shortestSide / 2), minPetSize.toDouble());

String petMoodLabel(PetMood m) => switch (m) {
  PetMood.idle => L.petMoodIdle,
  PetMood.working => L.petMoodWorking,
  PetMood.waiting => L.petMoodWaiting,
  PetMood.done => L.petMoodDone,
};

/// 펫 위 마우스 영역: 시스템 커서를 숨기고(손바닥은 [PetLayer]가 그린다) 끌기·오른쪽 클릭을 [grip]에 넘긴다.
/// 펫 층 안의 펫 그림과, 펫 위를 덮는 화면(빠른 패널)의 투명한 손잡이가 같이 쓴다.
class PetGripArea extends StatelessWidget {
  const PetGripArea({super.key, required this.grip, this.onSecondaryTap, this.child});
  final PetGrip grip;
  final VoidCallback? onSecondaryTap;
  final Widget? child;

  @override
  Widget build(BuildContext context) => MouseRegion(
    key: const ValueKey('pet-grip'),
    cursor: SystemMouseCursors.none,
    onHover: (e) => grip.handler?.hover(e.position),
    onExit: (_) => grip.handler?.exit(),
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onPanDown: (d) => grip.handler?.down(d.globalPosition),
      onPanStart: (_) => grip.handler?.start(),
      onPanUpdate: (d) => grip.handler?.update(d.globalPosition),
      onPanEnd: (_) => grip.handler?.end(),
      onPanCancel: () => grip.handler?.cancel(),
      onSecondaryTapUp: onSecondaryTap == null ? null : (_) => onSecondaryTap!(),
      child: child ?? const SizedBox.expand(),
    ),
  );
}

/// 셸 Stack의 자식으로 넣는다.
class PetLayer extends StatefulWidget {
  const PetLayer({super.key, required this.pet});
  final PetController pet;

  @override
  State<PetLayer> createState() => _PetLayerState();
}

class _PetLayerState extends State<PetLayer> implements PetPointerHandler {
  final _area = GlobalKey();
  final _figure = GlobalKey();

  /// 끄는 중인 펫 그림의 왼쪽·아래 (오버레이 좌표, y는 아래에서 잰다). 놓으면 저장하고 null.
  Offset? _drag;

  /// 누른 곳(화면 좌표)과 그때 펫 자리. 끌기 문턱만큼 펫이 커서보다 늦게 따라오지 않게 누른 곳 기준으로 옮긴다.
  Offset? _grab;
  Offset? _grabAt;

  /// 손바닥을 그릴 자리(화면 좌표). 펫 위에 마우스가 없고 끌지도 않으면 null.
  Offset? _palm;

  /// 마지막으로 그린 오버레이 크기·펫 크기·펫 자리.
  Size _size = Size.zero;
  double _petSize = 0;
  Offset _at = Offset.zero;

  PetController get pet => widget.pet;
  PetGrip get grip => pet.grip;

  @override
  void initState() {
    super.initState();
    grip.handler = this;
  }

  @override
  void didUpdateWidget(PetLayer old) {
    super.didUpdateWidget(old);
    if (old.pet != widget.pet) {
      if (old.pet.grip.handler == this) old.pet.grip.handler = null;
      grip.handler = this;
    }
  }

  @override
  void dispose() {
    if (grip.handler == this) grip.handler = null;
    grip.setRect(null);
    super.dispose();
  }

  static double _range(double side, double size) => math.max(0.0, side - size - petEdge * 2);

  Offset _rest(PetSettings s, Size area, double size) =>
      Offset(petEdge + s.x * _range(area.width, size), petEdge + s.y * _range(area.height, size));

  Offset _clamp(Offset o, Size area, double size) => Offset(
    o.dx.clamp(petEdge, petEdge + _range(area.width, size)).toDouble(),
    o.dy.clamp(petEdge, petEdge + _range(area.height, size)).toDouble(),
  );

  // ---- PetPointerHandler: 펫 그림과 빠른 패널 손잡이가 같이 부른다 ----

  @override
  void hover(Offset global) => setState(() => _palm = global);

  @override
  void exit() {
    if (_drag == null) setState(() => _palm = null);
  }

  @override
  void down(Offset global) {
    _grab = global;
    _grabAt = _at;
  }

  @override
  void start() => setState(() => _drag = _at);

  @override
  void update(Offset global) {
    final from = _grab ?? global, base = _grabAt ?? _at;
    final moved = global - from;
    setState(() {
      _palm = global;
      _drag = _clamp(base + Offset(moved.dx, -moved.dy), _size, _petSize);
    });
  }

  /// 놓은 자리를 비율로 저장한다. 움직이지 않았으면 저장하지 않는다.
  @override
  void end() {
    final d = _drag;
    if (d == null) return;
    setState(() => _drag = null);
    final before = _clamp(_rest(pet.settings, _size, _petSize), _size, _petSize);
    if ((d - before).distance < 1) return;
    double frac(double v, double side) {
      final r = _range(side, _petSize);
      return r <= 0 ? 0 : (v - petEdge) / r;
    }

    pet.setPlace(frac(d.dx, _size.width), frac(d.dy, _size.height));
  }

  /// 취소(다른 제스처가 가져감 등)면 저장하지 않고 원래 자리로.
  @override
  void cancel() => setState(() => _drag = null);

  void _openPanel() {
    final box = _figure.currentContext?.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return;
    showPetQuickPanel(context, pet: pet, anchor: box.localToGlobal(Offset.zero) & box.size);
  }

  /// 그린 뒤 펫 그림의 화면 좌표를 [grip]에 알린다(빠른 패널 손잡이가 그 자리를 덮는다).
  void _publishRect() {
    if (!mounted) return;
    final box = _figure.currentContext?.findRenderObject();
    grip.setRect(box is RenderBox && box.hasSize && box.attached ? box.localToGlobal(Offset.zero) & box.size : null);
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
    if (!s.enabled) {
      WidgetsBinding.instance.addPostFrameCallback((_) => grip.setRect(null));
      return const Stack();
    }
    final size = petDisplaySize(s.size, window: MediaQuery.sizeOf(context));
    final at = _clamp(_drag ?? _rest(s, area, size), area, size);
    _size = area;
    _petSize = size;
    _at = at;
    WidgetsBinding.instance.addPostFrameCallback((_) => _publishRect());
    // 말풍선은 펫이 화면 왼쪽 절반이면 왼쪽 정렬(꼬리 왼쪽), 오른쪽 절반이면 오른쪽 정렬.
    final leftSide = at.dx + size / 2 <= area.width / 2;
    final bubble = pet.bubble;
    Widget art = PetFigure(key: const ValueKey('pet-figure'), mood: pet.mood, art: pet.artFor(pet.mood), size: size);
    // 흐리게: 펫 그림만. 말풍선은 그대로 읽힌다.
    if (s.fade > 0) art = Opacity(key: const ValueKey('pet-fade'), opacity: 1 - s.fade, child: art);
    final figure = Tooltip(
      message: L.petDragHint,
      waitDuration: const Duration(milliseconds: 900),
      child: PetGripArea(
        key: _figure,
        grip: grip,
        onSecondaryTap: _openPanel,
        child: Semantics(label: petMoodLabel(pet.mood), child: art),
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
                    maxWidth: 280,
                    onTap: pet.openFirstWaiting,
                  ),
                ),
        ),
        figure,
      ],
    );
    // 펫은 매 프레임 움직이므로 자기 칠하기 범위에 둔다. 없으면 펫 한 프레임마다 셸 전체를 다시 칠한다.
    final layer = RepaintBoundary(child: column);
    final palm = _palm;
    final areaBox = _area.currentContext?.findRenderObject();
    final palmAt = palm != null && areaBox is RenderBox && areaBox.attached ? areaBox.globalToLocal(palm) : null;
    final p = context.pal;
    return Stack(
      key: _area,
      clipBehavior: Clip.none,
      children: [
        // 펫 그림의 한쪽 끝을 고정한다: 말풍선이 펫보다 넓어도 펫이 밀리지 않는다.
        leftSide
            ? Positioned(left: at.dx, bottom: at.dy, child: layer)
            : Positioned(right: area.width - at.dx - size, bottom: at.dy, child: layer),
        if (palmAt != null)
          Positioned(
            left: palmAt.dx - petPalmSize / 2,
            top: palmAt.dy - petPalmSize / 2,
            child: IgnorePointer(
              child: Icon(
                _drag == null ? Icons.pan_tool_outlined : Icons.pan_tool,
                key: const ValueKey('pet-palm'),
                size: petPalmSize,
                color: p.fg,
                shadows: [Shadow(color: p.bg, blurRadius: 3)],
              ),
            ),
          ),
      ],
    );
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
