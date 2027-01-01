// 펫 오버레이.
// 앱 셸의 Stack에 [PetLayer] 하나만 얹는다. 펫은 끌어서 창 안 아무 데나 옮기고(놓은 자리를 저장),
// 오른쪽 클릭이면 펫 빠른 패널을 연다. 펫 위 커서는 Windows 기본 손 모양(`click`).
// 빠른 패널처럼 펫 위를 덮는 화면은 [PetGripArea]로 같은 끌기를 넘겨준다.
// 클릭을 받는 것은 펫 그림과 말풍선뿐이고 오버레이의 나머지 영역은 hit test 대상이 아니다.

import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../i18n/strings.dart';
import '../state/notices.dart';
import '../theme/tokens.dart';
import '../platform.dart';
import '../ui/context_menu.dart' show isMacContextClick;
import '../ui/dialog_kit.dart';
import '../ui/notice_bubble.dart';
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

/// 펫 위 자리가 이보다 좁으면 말풍선을 펫 아래로 뒤집는다(창 밖으로 잘리지 않게).
const _flipRoom = 160.0;

/// 권한 요청 말풍선은 버튼까지 들어가 더 높다.
const _approvalFlipRoom = 300.0;

/// 펫과 창 가장자리 사이 최소 여백. 0이라 창 끝까지 붙여 놓을 수 있다(2026-12-01 사용자 요청).
const petEdge = 0.0;

/// 실제로 그리는 펫 크기. 설정 값([size], 48~320)을 창 짧은 변의 절반까지 줄인다. 최소 48.
double petDisplaySize(int size, {required Size window}) =>
    math.max(math.min(size.toDouble(), window.shortestSide / 2), minPetSize.toDouble());

String petMoodLabel(PetMood m) => switch (m) {
  PetMood.idle => L.petMoodIdle,
  PetMood.working => L.petMoodWorking,
  PetMood.waiting => L.petMoodWaiting,
  PetMood.done => L.petMoodDone,
};

/// 펫 위 마우스 영역: Windows 기본 손 커서를 보이고 끌기·오른쪽 클릭을 [grip]에 넘긴다.
/// 펫 층 안의 펫 그림과, 펫 위를 덮는 화면(빠른 패널)의 투명한 손잡이가 같이 쓴다.
class PetGripArea extends StatelessWidget {
  const PetGripArea({super.key, required this.grip, this.onSecondaryTap, this.child});
  final PetGrip grip;
  final VoidCallback? onSecondaryTap;
  final Widget? child;

  @override
  Widget build(BuildContext context) => MouseRegion(
    key: const ValueKey('pet-grip'),
    // Windows에는 손바닥(grab) 커서가 없어 Flutter `grab`은 화살표로 나온다. 링크 위와 같은 기본 손을 쓴다.
    cursor: SystemMouseCursors.click,
    // macOS는 누르는 순간 연다([ContextMenuRegion]과 같은 이유).
    child: Listener(
      onPointerDown: isMac && onSecondaryTap != null
          ? (e) {
              if (isMacContextClick(e)) onSecondaryTap!();
            }
          : null,
      child: _gestures(),
    ),
  );

  Widget _gestures() => GestureDetector(
      behavior: HitTestBehavior.opaque,
      onPanDown: (d) => grip.handler?.down(d.globalPosition),
      onPanStart: (_) => grip.handler?.start(),
      onPanUpdate: (d) => grip.handler?.update(d.globalPosition),
      onPanEnd: (_) => grip.handler?.end(),
      onPanCancel: () => grip.handler?.cancel(),
      onSecondaryTapUp: onSecondaryTap == null || isMac ? null : (_) => onSecondaryTap!(),
      child: child ?? const SizedBox.expand(),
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
    setState(() => _drag = _clamp(base + Offset(moved.dx, -moved.dy), _size, _petSize));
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
      listenable: Listenable.merge([pet, pet.approval]),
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
    // 권한 요청이 있으면 요약 말풍선 자리에 그 요청을 그린다(말풍선은 늘 하나).
    final approval = pet.hostsApproval ? pet.approval.value : null;
    final bubble = approval == null ? pet.bubble : null;
    // 앱 알림(#273)은 대기 말풍선 위에 쌓는다(대기가 펫 쪽). 펫 위에 자리가 모자라면 둘 다 펫 아래로 뒤집는다.
    final notices = NoticeScope.maybeOf(context);
    final notice = notices?.current;
    final petTop = area.height - at.dy - size;
    final below =
        (bubble != null || notice != null || approval != null) &&
        petTop < (approval == null ? _flipRoom : _approvalFlipRoom);
    // 흐리게: 펫 그림만. 말풍선은 그대로 읽힌다. 0이어도 Opacity를 늘 둔다: 0일 때만 빼면 흐리게를 켜고 끌 때
    // 위젯 구조가 바뀌어 PetFigure가 새로 만들어지고, 움직임 시계와 구운 그림이 처음으로 돌아가 펫이 튄다.
    // (불투명도 1이면 Opacity는 따로 합성하지 않고 그대로 그린다.)
    final Widget art = Opacity(
      key: const ValueKey('pet-fade-art'),
      opacity: 1 - s.fade,
      child: PetFigure(
        key: const ValueKey('pet-figure'), mood: pet.mood, art: pet.artFor(pet.mood),
        size: size,
        crew: s.builtin,
      ),
    );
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
    // 펫에 가장 가까운 말풍선만 꼬리를 단다.
    final waitingTail = BubbleTail(left: leftSide, inset: size / 2, up: below);
    final Widget? waitingView = approval != null
        ? PetApprovalView(
            key: const ValueKey('pet-approval'),
            approval: approval,
            tail: waitingTail,
            maxHeight: math.max(160, (below ? at.dy : petTop) - S.s4),
          )
        : bubble == null
        ? null
        : PetBubbleView(
            key: const ValueKey('pet-bubble-view'),
            bubble: bubble,
            tail: waitingTail,
            maxWidth: 280,
            onTap: pet.openFirstWaiting,
          );
    final Widget? noticeView = notice == null || notices == null
        ? null
        : NoticeBubbleView(
            key: ValueKey('pet-notice-${notice.id}'),
            notice: notice,
            notices: notices,
            tail: waitingView == null ? waitingTail : null,
          );
    // 펫 바로 위에 붙인다. 대기 중이면 펫이 뛰어오르므로 그 높이만큼만 더 띄운다(펫 위일 때만).
    final rise = S.s1 + (pet.mood == PetMood.waiting ? petPeakRise(PetMood.waiting, size) : 0);
    final bubbles = AnimatedSwitcher(
      duration: const Duration(milliseconds: 160),
      transitionBuilder: (child, a) => FadeTransition(
        opacity: a,
        child: SlideTransition(
          position: Tween(begin: Offset(0, below ? -0.15 : 0.15), end: Offset.zero).animate(a),
          child: child,
        ),
      ),
      child: waitingView == null && noticeView == null
          ? const SizedBox.shrink(key: ValueKey('pet-no-bubble'))
          : Padding(
              // 권한 요청끼리 바뀔 때는 애니메이션 없이 갈아 끼운다: 사라지는 말풍선의 버튼이 눌리지 않게.
              key: ValueKey('pet-bubble-${notice?.id}-${bubble != null}-${approval != null}-$below'),
              padding: below ? const EdgeInsets.only(top: S.s1 + 2) : EdgeInsets.only(bottom: rise),
              child: Column(
                key: const ValueKey('pet-bubble'),
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: leftSide ? CrossAxisAlignment.start : CrossAxisAlignment.end,
                children: below
                    ? [?waitingView, if (waitingView != null && noticeView != null) const SizedBox(height: 6), ?noticeView]
                    : [?noticeView, if (waitingView != null && noticeView != null) const SizedBox(height: 6), ?waitingView],
              ),
            ),
    );
    final column = Column(
      key: const ValueKey('pet-layer'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: leftSide ? CrossAxisAlignment.start : CrossAxisAlignment.end,
      children: below ? [figure, bubbles] : [bubbles, figure],
    );
    // 펫은 매 프레임 움직이므로 자기 칠하기 범위에 둔다. 없으면 펫 한 프레임마다 셸 전체를 다시 칠한다.
    final layer = RepaintBoundary(child: column);
    return Stack(
      key: _area,
      clipBehavior: Clip.none,
      children: [
        // 펫 그림의 한쪽 끝을 고정한다: 말풍선이 펫보다 넓어도 펫이 밀리지 않는다.
        // 아래로 뒤집었으면 펫 위 끝을 고정한다.
        if (below)
          leftSide
              ? Positioned(left: at.dx, top: petTop, child: layer)
              : Positioned(right: area.width - at.dx - size, top: petTop, child: layer)
        else
          leftSide
              ? Positioned(left: at.dx, bottom: at.dy, child: layer)
              : Positioned(right: area.width - at.dx - size, bottom: at.dy, child: layer),
      ],
    );
  }
}

/// 권한 요청 말풍선. 내용(세션·요약·[허용] [거부])은 승인 팝업이 그린다. 높으면 안에서 스크롤한다.
class PetApprovalView extends StatelessWidget {
  const PetApprovalView({super.key, required this.approval, required this.tail, required this.maxHeight});
  final PetApproval approval;
  final BubbleTail? tail;
  final double maxHeight;

  static const width = 340.0;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final border = p.hot.withValues(alpha: 0.45);
    final tail = this.tail;
    Widget tailView(BubbleTail tail) {
      final inset = (tail.inset - BubbleTail.width / 2).clamp(R.lg, width - BubbleTail.width - R.lg).toDouble();
      return Padding(
        padding: tail.left ? EdgeInsets.only(left: inset) : EdgeInsets.only(right: inset),
        child: CustomPaint(
          size: const Size(BubbleTail.width, BubbleTail.height),
          painter: BubbleTailPainter(fill: p.surface, border: border, up: tail.up),
        ),
      );
    }

    return SizedBox(
      width: width,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: tail?.left ?? true ? CrossAxisAlignment.start : CrossAxisAlignment.end,
        children: [
          if (tail != null && tail.up) tailView(tail),
          Material(
            color: p.surface,
            elevation: 8,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(R.md + 2),
              side: BorderSide(color: border),
            ),
            clipBehavior: Clip.antiAlias,
            child: ConstrainedBox(
              constraints: BoxConstraints(maxHeight: maxHeight),
              child: SingleChildScrollView(
                key: ValueKey(approval.id),
                padding: const EdgeInsets.fromLTRB(12, 8, 8, 10),
                child: Builder(builder: approval.builder),
              ),
            ),
          ),
          if (tail != null && !tail.up) tailView(tail),
        ],
      ),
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
    required this.tail,
  });
  final PetBubble bubble;
  final VoidCallback onTap;
  final double maxWidth;

  /// 꼬리: 펫이 화면 왼쪽 절반이면 왼쪽, 오른쪽 절반이면 오른쪽. 말풍선이 펫 아래면 위를 가리킨다.
  final BubbleTail tail;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final border = p.hot.withValues(alpha: 0.45);
    final inset = (tail.inset - BubbleTail.width / 2).clamp(R.lg, double.infinity);
    // 펫이 크면 꼬리가 펫 가운데를 가리키도록 말풍선을 최소 그 자리까지 넓힌다(최대 폭 안에서).
    final minWidth = math.min(inset + BubbleTail.width + R.lg, maxWidth);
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
            crossAxisAlignment: tail.left ? CrossAxisAlignment.start : CrossAxisAlignment.end,
            children: [
              if (tail.up) _tailView(inset, p.surface, border),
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
              if (!tail.up) _tailView(inset, p.surface, border),
            ],
          ),
        ),
      ),
    );
  }

  Widget _tailView(double inset, Color fill, Color border) => Padding(
    padding: tail.left ? EdgeInsets.only(left: inset) : EdgeInsets.only(right: inset),
    child: CustomPaint(
      key: const ValueKey('pet-bubble-tail'),
      size: const Size(BubbleTail.width, BubbleTail.height),
      painter: BubbleTailPainter(fill: fill, border: border, up: tail.up),
    ),
  );
}
