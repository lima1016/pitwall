// 여러 화면이 같이 쓰는 작은 위젯: 상태 배지, 작업 중 고리, 빈 상태, 버튼, 호버 표면, 오류 배너.

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:material_ui/material_ui.dart';

import '../diag/diag_recorder.dart';
import '../api/types.dart';
import '../i18n/strings.dart';
import '../theme/tokens.dart';
import 'beat.dart';

/// 불러오는 중 고리 (목업 `.spin`): 오른쪽 1/4이 빈 고리가 천천히 돈다. 세션 상태는 [StatusGlyph](돌지 않음)로 보인다.
/// 매 vsync가 아니라 [steps]단계로 끊어 돈다: 9px 고리 하나 때문에 창 전체를 초당 60번
/// 다시 그리지 않게 한다(DESIGN.md 13장 2026-12-01). 단계 사이에는 프레임을 요청하지 않는다.
/// 화면의 모든 고리가 시계 하나([_SpinClock])를 같이 쓰고, 그 시계는 펫과 같은 박자([Beat])에 맞춰 돈다:
/// 따로 돌면 위상이 어긋나 창을 더 자주 다시 그린다. 보이는 고리가 없거나 입력이 30초 없으면 멈춘다.
/// 접근성 "애니메이션 줄이기"(`MediaQuery.disableAnimations`)면 같은 고리가 멈춰 있다.
/// `TickerMode`가 꺼진 곳(가려진 경로 등)에서도 멈춘다.
/// 창이 숨거나 최소화되면 바로, 포커스를 잃고 [inactiveGrace]가 지나면 멈춘다(#199: 뒤에 있는 창이 계속 다시 그렸다).
class RunSpinner extends StatelessWidget {
  const RunSpinner({super.key, this.color, this.size = 9});

  /// 고리 색. 생략하면 강조색(accent).
  final Color? color;
  final double size;

  /// 고리 선 두께.
  static const stroke = 1.5;

  /// 한 바퀴 1초, 12단계(초당 12번, 30°씩). orca와 같은 박자 (2026-12-05).
  /// 6단계(초당 3.75번)는 GPU는 아꼈지만 60°씩 튀어 렉처럼 보였다. 단계마다 창 전체가 다시 그려지므로(Windows)
  /// 매 vsync로 부드럽게 돌리지는 않는다.
  static const period = Duration(seconds: 1);

  /// 한 바퀴를 나누는 단계 수. 박자 하나에 한 단계.
  static const steps = Beat.perSecond ~/ Beat.slow;

  /// 포커스를 잃은(inactive) 창이 이만큼 지나면 멈춘다. 펫과 같다.
  static const inactiveGrace = Duration(seconds: 3);

  static final _clock = _SpinClock();

  /// 공유 시계가 박자를 듣는 중인지(테스트용).
  @visibleForTesting
  static bool get debugClockRunning => _clock.running;

  @override
  Widget build(BuildContext context) {
    final still = (MediaQuery.maybeDisableAnimationsOf(context) ?? false) || !TickerMode.valuesOf(context).enabled;
    // 단계마다 고리만 다시 칠한다(옆 글자·카드는 그대로).
    return RepaintBoundary(
      child: RotationTransition(
        turns: still ? kAlwaysDismissedAnimation : _clock,
        child: CustomPaint(
          size: Size.square(size),
          painter: _ArcPainter(color: color ?? context.pal.accent, stroke: stroke),
        ),
      ),
    );
  }
}

/// 모든 [RunSpinner]가 같이 듣는 단계 시계. 첫 고리가 들으면 0단계부터 돌고, 마지막 고리가 떠나면 멈춘다.
/// 듣는 고리가 있어도 창이 활성이 아니면 멈춘다(창 상태는 듣는 동안만 본다).
class _SpinClock extends Animation<double>
    with AnimationLazyListenerMixin, AnimationLocalListenersMixin, AnimationLocalStatusListenersMixin {
  bool _onBeat = false;
  int _step = 0;
  AppLifecycleListener? _life;

  /// 창이 보이고 활성이다(inactive는 [RunSpinner.inactiveGrace] 동안만).
  bool _awake = true;
  Timer? _inactiveTimer;

  bool get running => _onBeat;

  @override
  double get value => _step / RunSpinner.steps;

  @override
  AnimationStatus get status => AnimationStatus.forward;

  @override
  void didStartListening() {
    _life = AppLifecycleListener(onStateChange: _setLife);
    _setLife(WidgetsBinding.instance.lifecycleState);
  }

  @override
  void didStopListening() {
    _life?.dispose();
    _life = null;
    _inactiveTimer?.cancel();
    _inactiveTimer = null;
    _awake = true;
    _stop();
    _step = 0;
  }

  void _setLife(AppLifecycleState? s) {
    if (s == AppLifecycleState.inactive) {
      // 이미 세고 있으면 그대로 둔다.
      _inactiveTimer ??= Timer(RunSpinner.inactiveGrace, () {
        _inactiveTimer = null;
        _awake = false;
        _stop();
      });
      return;
    }
    _inactiveTimer?.cancel();
    _inactiveTimer = null;
    _awake = s == null || s == AppLifecycleState.resumed;
    if (_awake) {
      _start();
    } else {
      _stop();
    }
  }

  void _start() {
    if (_onBeat || _life == null || !_awake) return;
    _onBeat = true;
    Beat.add(_tick);
  }

  void _tick(int beat) {
    if (beat % Beat.slow != 0) return;
    _step = (_step + 1) % RunSpinner.steps;
    diag.cause(DiagCause.spinner);
    notifyListeners();
  }

  void _stop() {
    if (!_onBeat) return;
    _onBeat = false;
    Beat.remove(_tick);
  }
}

class _ArcPainter extends CustomPainter {
  const _ArcPainter({required this.color, required this.stroke});
  final Color color;
  final double stroke;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = (Offset.zero & size).deflate(stroke / 2);
    // 0 = 3시 방향, 시계 방향. 오른쪽 사분면(-45°~45°)을 비운다.
    canvas.drawArc(
      rect,
      math.pi / 4,
      math.pi * 3 / 2,
      false,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = stroke
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(_ArcPainter old) => old.color != color || old.stroke != stroke;
}

/// 상태 배지: 투명 배경 + 글자색 35% 테두리, 점 + 라벨. 색만으로 구분하지 않는다.
class StatusBadge extends StatelessWidget {
  const StatusBadge(this.status, {super.key, this.shrink = false});
  final Status status;

  /// 자리가 모자라면 상태 이름을 말줄임한다. 부르는 쪽이 Flexible로 감싸야 한다 (좁은 분할 칸, 영어 상태 이름이 더 길다).
  final bool shrink;

  @override
  Widget build(BuildContext context) {
    final color = context.pal.status(status);
    final label = Text(
      L.status(status),
      maxLines: 1,
      softWrap: false,
      overflow: shrink ? TextOverflow.ellipsis : null,
      style: F.text(size: 12, weight: status.isWaiting ? 590 : 510, color: color),
    );
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 1),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(R.pill),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(width: 6, height: 6, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
          const SizedBox(width: S.s1 + 2),
          if (shrink) Flexible(child: label) else label,
        ],
      ),
    );
  }
}

/// 목록, 탭, 접힌 사이드바에서 같은 정지 아이콘을 쓴다.
class StatusGlyph extends StatelessWidget {
  const StatusGlyph(this.status, {super.key, this.size = 14, this.color});
  final Status status;
  final double size;
  final Color? color;

  static StatusShape iconOf(Status s) => switch (s) {
    Status.starting =>
      Look.current.scenery ? StatusShape.sprout : StatusShape.play,
    Status.working => StatusShape.wave,
    Status.needsPermission => StatusShape.shield,
    Status.needsInput => StatusShape.bubble,
    Status.idle => StatusShape.check,
    Status.ended => StatusShape.flag,
    Status.failed => StatusShape.cross,
    Status.stopped => StatusShape.stop,
    Status.unknown => StatusShape.dot,
  };

  @override
  Widget build(BuildContext context) {
    final tint = color ?? context.pal.status(status);
    final shape = iconOf(status);
    if (shape.icon != null) return Icon(shape.icon, size: size, color: tint);
    if (shape == StatusShape.dot) {
      return SizedBox.square(
        dimension: size,
        child: Center(
          child: Container(
            width: 6,
            height: 6,
            decoration: BoxDecoration(color: tint, shape: BoxShape.circle),
          ),
        ),
      );
    }
    return CustomPaint(
      size: Size.square(size),
      painter: StatusPainter(shape, tint),
    );
  }
}

enum StatusShape {
  play(Icons.play_arrow_rounded),
  sprout(Icons.spa_outlined),
  wave,
  check,
  shield,
  bubble,
  flag(Icons.sports_score_rounded),
  cross(Icons.close_rounded),
  stop(Icons.stop_rounded),
  dot;

  const StatusShape([this.icon]);
  final IconData? icon;
}

/// 24 단위로 만든 경로를 모든 세션이 공유한다.
class StatusPainter extends CustomPainter {
  const StatusPainter(this.shape, this.color);
  final StatusShape shape;
  final Color color;

  static final _paths = {
    StatusShape.wave: Path()
      ..moveTo(4, 10)
      ..lineTo(4, 15)
      ..moveTo(9, 4)
      ..lineTo(9, 20)
      ..moveTo(15, 7)
      ..lineTo(15, 17)
      ..moveTo(20, 10)
      ..lineTo(20, 14),
    StatusShape.check: Path()
      ..moveTo(3, 12)
      ..lineTo(9, 18)
      ..lineTo(21, 6),
    StatusShape.shield: Path()
      ..moveTo(12, 2)
      ..lineTo(21, 6)
      ..lineTo(21, 12)
      ..quadraticBezierTo(20, 19, 12, 22)
      ..quadraticBezierTo(4, 19, 3, 12)
      ..lineTo(3, 6)
      ..close()
      ..moveTo(12, 8)
      ..lineTo(12, 13)
      ..moveTo(12, 16)
      ..lineTo(12, 16.1),
    StatusShape.bubble: Path()
      ..moveTo(4, 4)
      ..lineTo(20, 4)
      ..quadraticBezierTo(22, 4, 22, 6)
      ..lineTo(22, 16)
      ..quadraticBezierTo(22, 18, 20, 18)
      ..lineTo(9, 18)
      ..lineTo(3, 22)
      ..lineTo(3, 6)
      ..quadraticBezierTo(3, 4, 4, 4)
      ..close()
      ..moveTo(8, 11)
      ..lineTo(8.1, 11)
      ..moveTo(12, 11)
      ..lineTo(12.1, 11)
      ..moveTo(16, 11)
      ..lineTo(16.1, 11),
  };

  @override
  void paint(Canvas canvas, Size size) {
    final stroke = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..strokeWidth = switch (shape) {
        StatusShape.wave || StatusShape.check => 3.6,
        _ => size.width < 16 ? 2.9 : 2.2,
      };
    canvas.save();
    canvas.scale(size.width / 24, size.height / 24);
    canvas.drawPath(_paths[shape]!, stroke);
    canvas.restore();
  }

  @override
  bool shouldRepaint(StatusPainter oldDelegate) =>
      oldDelegate.shape != shape || oldDelegate.color != color;
}

/// 확인하지 않은 완료 점 (accent 7px). 접근성 라벨·툴팁은 "새로 끝남".
class UnseenDot extends StatelessWidget {
  const UnseenDot({super.key});

  @override
  Widget build(BuildContext context) => Tooltip(
    message: L.unseenDone,
    child: Semantics(
      label: L.unseenDone,
      child: Container(
        width: 7,
        height: 7,
        decoration: BoxDecoration(color: context.pal.accent, shape: BoxShape.circle),
      ),
    ),
  );
}

/// 빈 상태 하나 (목업 `.empty`): 44px 둥근 상자 안 아이콘, 제목, 설명,
/// 선택인 행동 버튼. 보드·서버 없음·프로젝트 빈 화면·대시보드·패널이 모두 쓴다.
class EmptyState extends StatelessWidget {
  const EmptyState({
    super.key,
    required this.icon,
    this.title,
    this.caption,
    this.lines = const [],
    this.action,
  });
  final IconData icon;
  final String? title;

  /// 제목 아래 mono 한 줄 (경로 등).
  final String? caption;
  final List<String> lines;
  final Widget? action;

  @override
  Widget build(BuildContext context) => Center(
    child: SingleChildScrollView(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 468), // 420 + 양쪽 24
        child: Padding(
          padding: const EdgeInsets.all(S.s4),
          child: EmptyStateBody(
            icon: icon,
            title: title,
            caption: caption,
            lines: lines,
            action: action,
          ),
        ),
      ),
    ),
  );
}

/// 빈 상태의 내용만 (가운데 정렬·스크롤 없이). 스크롤 안 패널(대시보드, 대화상자)은 이것을 바로 쓴다.
class EmptyStateBody extends StatelessWidget {
  const EmptyStateBody({
    super.key,
    required this.icon,
    this.title,
    this.caption,
    this.lines = const [],
    this.action,
  });
  final IconData icon;
  final String? title;
  final String? caption;
  final List<String> lines;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          key: const ValueKey('empty-icon'),
          width: 44,
          height: 44,
          decoration: BoxDecoration(
            color: p.surface,
            borderRadius: BorderRadius.circular(R.lg),
            border: Border.all(color: p.line),
          ),
          child: Icon(icon, size: 22, color: p.muted),
        ),
        if (title != null) ...[
          const SizedBox(height: 14),
          Text(
            title!,
            textAlign: TextAlign.center,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: F.title(size: 15, weight: 590, color: p.fg),
          ),
        ],
        if (caption != null) ...[
          const SizedBox(height: 4),
          Text(
            caption!,
            textAlign: TextAlign.center,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: F.code(size: 11.5, color: p.muted),
          ),
        ],
        for (final l in lines) ...[
          const SizedBox(height: 10),
          Text(l, textAlign: TextAlign.center, style: F.text(size: 13, color: p.muted, height: 1.5)),
        ],
        if (action != null) ...[const SizedBox(height: S.s4), action!],
      ],
    );
  }
}

/// 명령 칩 (목업 `.cmdchip`): `termBg`, mono, 흐린 `$` + 명령 + [복사]. 복사하면 아이콘이 체크로 바뀐다.
class CommandChip extends StatefulWidget {
  const CommandChip(this.command, {super.key});
  final String command;

  @override
  State<CommandChip> createState() => _CommandChipState();
}

class _CommandChipState extends State<CommandChip> {
  bool _copied = false;

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: widget.command));
    if (mounted) setState(() => _copied = true);
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 5, 5, 5),
      decoration: BoxDecoration(
        color: p.termBg,
        borderRadius: BorderRadius.circular(R.md),
        border: Border.all(color: p.line),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text('\$', style: F.code(size: 12, color: p.faint)),
          const SizedBox(width: 10),
          Flexible(
            child: Text(widget.command, maxLines: 1, overflow: TextOverflow.ellipsis, style: F.code(size: 12, color: p.fg)),
          ),
          const SizedBox(width: 10),
          PwIconButton(
            icon: _copied ? Icons.check : Icons.copy_rounded,
            tooltip: _copied ? L.copied : L.copyCommand,
            onPressed: _copy,
          ),
        ],
      ),
    );
  }
}

/// 키보드로 닿고(Tab) Enter/Space로 누를 수 있게 감싼다 (DESIGN.md 2026-12-01).
/// [builder]는 키보드 포커스 표시를 그릴지(`focused`)를 받는다. 마우스 누르기와 호버는 부르는 쪽이 맡는다.
/// [onActivate]가 null이면 포커스를 받지 않는다. 마우스로 눌러도 포커스를 가져가지 않는다(터미널 포커스 유지).
class PwFocusable extends StatefulWidget {
  const PwFocusable({super.key, required this.onActivate, required this.builder});
  final VoidCallback? onActivate;
  final Widget Function(BuildContext context, bool focused) builder;

  @override
  State<PwFocusable> createState() => _PwFocusableState();
}

class _PwFocusableState extends State<PwFocusable> {
  bool _focus = false;

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onActivate != null;
    return FocusableActionDetector(
      enabled: enabled,
      // 커서와 호버는 부르는 쪽 MouseRegion이 정한다.
      mouseCursor: MouseCursor.defer,
      onShowFocusHighlight: (v) {
        if (v != _focus) setState(() => _focus = v);
      },
      actions: {
        ActivateIntent: CallbackAction<ActivateIntent>(onInvoke: (_) => widget.onActivate?.call()),
      },
      child: widget.builder(context, _focus && enabled),
    );
  }
}

/// 키보드 포커스 표시. 레이아웃을 흔들지 않게 위에 덧그린다.
BoxDecoration focusRing(BuildContext context, double radius) => BoxDecoration(
  borderRadius: BorderRadius.circular(radius),
  border: Border.all(color: context.pal.ring, width: 2),
);

/// 마우스를 올리면 배경이 한 단계 바뀌는 누를 수 있는 표면. 색을 주지 않으면 팔레트의 fill/fillHover/line.
/// 누를 수 있으면 키보드로도 닿고(Tab) Enter/Space로 누른다. 포커스면 ring 테두리.
class HoverSurface extends StatefulWidget {
  const HoverSurface({
    super.key,
    required this.child,
    this.onTap,
    this.color,
    this.hoverColor,
    this.borderColor,
    this.noBorder = false,
    this.radius,
    this.padding = EdgeInsets.zero,
  });
  final Widget child;
  final VoidCallback? onTap;
  final Color? color;
  final Color? hoverColor;
  final Color? borderColor;
  final bool noBorder;
  /// 모서리. 없으면 [R.md].
  final double? radius;
  final EdgeInsets padding;

  @override
  State<HoverSurface> createState() => _HoverSurfaceState();
}

class _HoverSurfaceState extends State<HoverSurface> {
  bool _hover = false;

  /// 이번 빌드에서 바탕색이 위젯 값으로 바뀌었다(호버가 아니라 선택 표시 등). 그러면 페이드하지 않는다.
  bool _instant = false;

  @override
  void didUpdateWidget(HoverSurface old) {
    super.didUpdateWidget(old);
    _instant = old.color != widget.color;
  }

  @override
  void setState(VoidCallback fn) {
    _instant = false;
    super.setState(fn);
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final tappable = widget.onTap != null;
    final base = widget.color ?? p.fill;
    final hover = widget.hoverColor ?? p.fillHover;
    return MouseRegion(
      cursor: tappable ? SystemMouseCursors.click : MouseCursor.defer,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: PwFocusable(
        onActivate: widget.onTap,
        builder: (context, focused) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: AnimatedContainer(
            // 바탕색(선택 표시)이 바뀐 빌드는 바로, 호버만 페이드 (2026-12-02: 탭을 오가면 줄이 깜빡였다).
            duration: _instant ? Duration.zero : const Duration(milliseconds: 120),
            padding: widget.padding,
            decoration: BoxDecoration(
              // 호버색이 반투명이면 바탕 위에 겹쳐 칠한다 (라이트의 흰 카드 위 4% 검정).
              color: _hover && tappable ? Color.alphaBlend(hover, base) : base,
              borderRadius: BorderRadius.circular(widget.radius ?? R.md),
              border: widget.noBorder ? null : Border.all(color: widget.borderColor ?? p.line),
            ),
            foregroundDecoration: focused ? focusRing(context, widget.radius ?? R.md) : null,
            child: widget.child,
          ),
        ),
      ),
    );
  }
}

enum ButtonKind { primary, danger, secondary }

/// 설정은 다음 동작 대신 현재 상태를 글자와 스위치로 표시한다.
class SettingsSwitch extends StatelessWidget {
  const SettingsSwitch({super.key, required this.label, required this.on, required this.change, this.busy = false, this.reason});
  final String label;
  final bool? on;
  final ValueChanged<bool>? change;
  final bool busy;
  final String? reason;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    if (busy) return const SizedBox.square(dimension: 18, child: RunSpinner(size: 18));
    if (on == null) {
      final unknown = Text(L.diagUnknown, style: F.text(size: 12, color: p.muted));
      return reason == null ? unknown : Tooltip(message: reason!, child: unknown);
    }
    final enabled = on!;
    final state = enabled ? L.settingsOn : L.settingsOff;
    final control = MergeSemantics(
      child: Row(
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Text(state, style: F.text(size: 13, weight: 590, color: enabled ? p.accent : p.muted)),
          const SizedBox(width: 6),
          Semantics(
            label: label,
            child: Switch(
              value: enabled,
              materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              activeTrackColor: p.accent,
              activeThumbColor: p.onBrand,
              inactiveTrackColor: p.surfaceHover,
              inactiveThumbColor: p.muted,
              onChanged: change,
            ),
          ),
        ],
      ),
    );
    if (reason == null) return control;
    return Tooltip(message: reason!, child: control);
  }
}

/// `onPressed`가 null이면 비활성.
class PwButton extends StatelessWidget {
  const PwButton({super.key, required this.label, required this.onPressed, this.icon, this.kind = ButtonKind.primary});
  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;
  final ButtonKind kind;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final enabled = onPressed != null;
    final (bg, hover, fg, border) = switch (kind) {
      ButtonKind.primary => (p.brand, p.accentHover, p.onBrand, null),
      ButtonKind.danger => (p.badBg, p.badBg, p.bad, p.bad.withValues(alpha: 0.35)),
      ButtonKind.secondary => (p.fill, p.fillHover, p.fg2, p.line),
    };
    return _SwallowTaps(
      when: !enabled,
      child: Semantics(
      button: true,
      enabled: enabled,
      label: label,
      excludeSemantics: true,
      child: Opacity(
        opacity: enabled ? 1 : 0.5,
        child: HoverSurface(
          onTap: onPressed,
          color: bg,
          hoverColor: hover,
          borderColor: border,
          noBorder: border == null,
          radius: R.button,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (icon != null) ...[Icon(icon, size: 15, color: fg), const SizedBox(width: S.s1 + 2)],
              Flexible(
                child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: F.text(size: 13, weight: 510, color: fg)),
              ),
            ],
          ),
        ),
      ),
    ),
    );
  }
}

/// 비활성 버튼을 누른 탭이 부모(카드 열기)로 새지 않게 삼킨다.
class _SwallowTaps extends StatelessWidget {
  const _SwallowTaps({required this.when, required this.child});
  final bool when;
  final Widget child;

  @override
  Widget build(BuildContext context) =>
      when ? GestureDetector(behavior: HitTestBehavior.opaque, onTap: () {}, child: child) : child;
}

/// 아이콘만 있는 작은 버튼. 이름은 툴팁과 접근성 라벨로 준다.
class PwIconButton extends StatelessWidget {
  const PwIconButton({super.key, required this.icon, required this.tooltip, required this.onPressed});
  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Tooltip(
      message: tooltip,
      child: _SwallowTaps(
        when: onPressed == null,
        child: Semantics(
        button: true,
        label: tooltip,
        child: Opacity(
          opacity: onPressed == null ? 0.5 : 1,
          child: HoverSurface(
            onTap: onPressed,
            color: const Color(0x00000000),
            noBorder: true,
            radius: R.sm,
            padding: const EdgeInsets.all(4),
            child: Icon(icon, size: 15, color: p.muted),
          ),
        ),
      ),
      ),
    );
  }
}

/// 작은 회색 라벨 (섹션 제목, 카드 안 항목 이름).
class Label extends StatelessWidget {
  const Label(this.text, {super.key, this.upper = false});
  final String text;
  final bool upper;

  @override
  Widget build(BuildContext context) => Text(
    upper ? text.toUpperCase() : text,
    style: F.text(size: 11, weight: 510, color: context.pal.muted).copyWith(letterSpacing: upper ? 0.6 : 0),
  );
}

/// 밑줄 탭 (오른쪽 패널 첫 줄, 2026-12-05). 고른 탭은 `fg`·굵게·2px accent 밑줄, 나머지는 `muted`.
/// [Segmented]와 같은 키: `ValueKey('$keyPrefix-$id')`(누르는 곳)와 `…-option`(Semantics). 줄 높이를 꽉 채운다.
class UnderlineTabs<T> extends StatelessWidget {
  const UnderlineTabs({super.key, required this.value, required this.options, required this.onChanged, required this.keyPrefix});
  final T value;
  final List<SegmentOption<T>> options;
  final ValueChanged<T> onChanged;
  final String keyPrefix;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    Widget tab(SegmentOption<T> o) {
      final on = o.value == value;
      final body = Container(
        padding: const EdgeInsets.symmetric(horizontal: 9),
        decoration: BoxDecoration(
          border: Border(bottom: BorderSide(color: on ? p.accent : const Color(0x00000000), width: 2)),
        ),
        alignment: Alignment.center,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              o.label,
              maxLines: 1,
              softWrap: false,
              style: F.text(size: 12.5, weight: on ? 600 : 500, color: on ? p.fg : p.muted),
            ),
            if (o.count != null) ...[
              const SizedBox(width: 4),
              Text(
                '${o.count}',
                style: F.text(size: 11.5, weight: 500, color: p.faint).copyWith(
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ],
        ),
      );
      return Semantics(
        key: ValueKey('$keyPrefix-${o.id}-option'),
        button: true,
        selected: on,
        label: o.label,
        excludeSemantics: true,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          child: PwFocusable(
            onActivate: () => onChanged(o.value),
            builder: (context, focused) => GestureDetector(
              key: ValueKey('$keyPrefix-${o.id}'),
              behavior: HitTestBehavior.opaque,
              onTap: () => onChanged(o.value),
              child: focused
                  ? DecoratedBox(position: DecorationPosition.foreground, decoration: focusRing(context, R.sm), child: body)
                  : body,
            ),
          ),
        ),
      );
    }

    return Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [for (final o in options) tab(o)],
    );
  }
}

/// 세그먼트 컨트롤 (목업 `.seg`): 설정 창의 테마·언어, 보드 필터·보기 전환.
/// 고른 칸은 `surface` 바탕. 칸마다 `ValueKey('$keyPrefix-$id')`(누르는 곳)와 `…-option`(Semantics).
/// 아이콘만 있는 칸은 `label`을 툴팁과 접근성 라벨로 쓴다.
class Segmented<T> extends StatelessWidget {
  const Segmented({
    super.key,
    required this.value,
    required this.options,
    required this.onChanged,
    required this.keyPrefix,
    this.semanticPrefix,
    this.wrap = false,
  });
  final T value;
  final List<SegmentOption<T>> options;
  final ValueChanged<T> onChanged;
  final String keyPrefix;

  /// 접근성 라벨 앞에 붙는 이름(예: "테마").
  final String? semanticPrefix;
  final bool wrap;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    Widget option(SegmentOption<T> o) {
      final on = o.value == value;
      final fg = on ? p.fg : p.muted;
      final iconOnly = o.iconOnly && o.icon != null;
      Widget pill = Container(
        height: 24,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(
          color: on ? p.surface : const Color(0x00000000),
          borderRadius: BorderRadius.circular(R.sm),
          border: Border.all(color: on ? p.lineStrong : const Color(0x00000000)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (o.icon != null) Icon(o.icon, size: 14, color: fg),
            if (o.icon != null && !iconOnly) const SizedBox(width: 6),
            if (!iconOnly)
              Text(o.label, maxLines: 1, softWrap: false, style: F.text(size: 12, weight: 550, color: fg)),
            if (o.count != null) ...[
              const SizedBox(width: 6),
              Text(
                '${o.count}',
                style: F.text(size: 12, weight: 500, color: p.faint).copyWith(
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ],
        ),
      );
      if (iconOnly) pill = Tooltip(message: o.label, child: pill);
      final prefix = semanticPrefix;
      return Semantics(
        key: ValueKey('$keyPrefix-${o.id}-option'),
        button: true,
        selected: on,
        label: prefix == null ? o.label : '$prefix: ${o.label}',
        excludeSemantics: true,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          child: PwFocusable(
            onActivate: () => onChanged(o.value),
            builder: (context, focused) => GestureDetector(
              key: ValueKey('$keyPrefix-${o.id}'),
              behavior: HitTestBehavior.opaque,
              onTap: () => onChanged(o.value),
              child: focused
                  ? DecoratedBox(position: DecorationPosition.foreground, decoration: focusRing(context, R.sm), child: pill)
                  : pill,
            ),
          ),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        color: p.fillHover,
        borderRadius: BorderRadius.circular(R.md),
        border: Border.all(color: p.line),
      ),
      child: wrap
          ? Wrap(children: [for (final o in options) option(o)])
          : Row(mainAxisSize: MainAxisSize.min, children: [for (final o in options) option(o)]),
    );
  }
}

class SegmentOption<T> {
  const SegmentOption(this.value, this.label, {required this.id, this.icon, this.iconOnly = false, this.count});
  final T value;
  final String label;

  /// 키 조각 (`theme-light`의 `light`).
  final String id;
  final IconData? icon;
  final bool iconOnly;

  /// 있으면 라벨 뒤에 흐린 숫자.
  final int? count;
}

/// [child] 위 가운데에 오류 알림을 띄운다. 자리를 차지하지 않아 아래 화면(터미널)이 밀리거나 크기가 바뀌지 않는다.
class ErrorBannerHost extends StatelessWidget {
  const ErrorBannerHost({super.key, required this.message, required this.onClose, required this.child});
  final String? message;
  final VoidCallback onClose;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final m = message;
    return Stack(
      children: [
        Positioned.fill(child: child),
        if (m != null)
          Positioned(
            top: S.s2,
            left: S.s4,
            right: S.s4,
            child: Center(child: ErrorBanner(message: m, onClose: onClose)),
          ),
      ],
    );
  }
}

/// 한 줄 오류 알림 + [닫기]. [autoClose] 뒤 스스로 닫는다(새 글이 오면 다시 잰다).
class ErrorBanner extends StatefulWidget {
  const ErrorBanner({super.key, required this.message, required this.onClose});
  final String message;
  final VoidCallback onClose;

  static const autoClose = Duration(seconds: 6);

  @override
  State<ErrorBanner> createState() => _ErrorBannerState();
}

class _ErrorBannerState extends State<ErrorBanner> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _arm();
  }

  @override
  void didUpdateWidget(ErrorBanner old) {
    super.didUpdateWidget(old);
    if (old.message != widget.message) _arm();
  }

  void _arm() {
    _timer?.cancel();
    _timer = Timer(ErrorBanner.autoClose, () => widget.onClose());
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Material(
      type: MaterialType.transparency,
      child: Container(
        constraints: const BoxConstraints(maxWidth: 560),
        padding: const EdgeInsets.fromLTRB(S.s3, S.s1, S.s1, S.s1),
        decoration: BoxDecoration(
          color: p.badBg,
          borderRadius: BorderRadius.circular(R.md),
          border: Border.all(color: p.bad.withValues(alpha: 0.35)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.error_outline, size: 14, color: p.bad),
            const SizedBox(width: S.s2),
            Flexible(
              child: Text(widget.message, maxLines: 1, overflow: TextOverflow.ellipsis, style: F.text(size: 12, color: p.bad)),
            ),
            PwIconButton(icon: Icons.close, tooltip: L.errorClose, onPressed: widget.onClose),
          ],
        ),
      ),
    );
  }
}

/// [IndexedStack] 자식들을 보이는 것([index])만 `TickerMode`를 켜서 감싼다. IndexedStack은 숨은 자식을
/// 살려 두기만 하고 애니메이션을 멈추지 않아, 안 보이는 탭의 고리([RunSpinner])가 창을 다시 그렸다.
/// 키는 `$keyPrefix-$i`.
List<Widget> tickOnlyVisible(int index, List<Widget> children, {required String keyPrefix}) => [
  for (var i = 0; i < children.length; i++)
    TickerMode(key: ValueKey('$keyPrefix-$i'), enabled: i == index, child: children[i]),
];

/// "12초", "3분" 같은 짧은 경과 시간.
/// 1분 미만은 모든 줄이 같이 듣는 1초 시계 하나로, 그 위는 표시 단위의 다음 경계(다음 분, 다음 시간, …)에
/// 자기만 다시 그린다. 화면에서 빠지면 타이머도 멈춘다.
class AgoText extends StatefulWidget {
  const AgoText({super.key, required this.at, this.clock, this.style});
  final DateTime at;

  /// 지금 시각. 테스트에서 바꿔 끼운다.
  final DateTime Function()? clock;
  final TextStyle? style;

  /// 1초 공유 시계를 듣는 줄 수(테스트용).
  @visibleForTesting
  static int get debugSecondListeners => _AgoSecondClock._listeners.length;

  /// 1초 공유 시계가 도는 중인지(테스트용).
  @visibleForTesting
  static bool get debugSecondClockRunning => _AgoSecondClock.running;

  @override
  State<AgoText> createState() => _AgoTextState();
}

class _AgoTextState extends State<AgoText> {
  Timer? _timer;
  bool _onSecondClock = false;

  void _tick() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _timer?.cancel();
    if (_onSecondClock) _AgoSecondClock.remove(_tick);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final elapsed = (widget.clock ?? DateTime.now)().difference(widget.at);
    _timer?.cancel();
    _timer = null;
    if (elapsed < const Duration(minutes: 1)) {
      // 초 단위: 줄마다 타이머를 두면 위상이 어긋나 줄 수만큼 초당 다시 그린다. 시계 하나를 같이 듣는다
      // (경계보다 최대 1초 늦게 바뀔 수 있다).
      if (!_onSecondClock) _AgoSecondClock.add(_tick);
      _onSecondClock = true;
    } else {
      if (_onSecondClock) _AgoSecondClock.remove(_tick);
      _onSecondClock = false;
      _timer = Timer(untilNextAgoUnit(elapsed), _tick);
    }
    return Text(L.agoShort(elapsed), style: widget.style);
  }
}

/// 1분 미만인 [AgoText]가 같이 듣는 1초 시계. 고리·펫과 같은 박자([Beat])의 12박자마다 한 번이라
/// 같은 프레임에 바뀐다. 듣는 줄이 없으면 박자에서 빠진다.
abstract final class _AgoSecondClock {
  static final _listeners = <VoidCallback>{};
  static bool _onBeat = false;

  static bool get running => _onBeat;

  static void _tick(int beat) {
    if (beat % Beat.perSecond != 0) return;
    diag.cause(DiagCause.clock);
    for (final l in [..._listeners]) {
      l();
    }
  }

  static void add(VoidCallback l) {
    _listeners.add(l);
    if (!_onBeat) {
      _onBeat = true;
      Beat.add(_tick);
    }
  }

  static void remove(VoidCallback l) {
    _listeners.remove(l);
    if (_listeners.isEmpty && _onBeat) {
      _onBeat = false;
      Beat.remove(_tick);
    }
  }
}

/// [elapsed]의 짧은 표시("58초", "3분", "2시간", "1일")가 다음으로 바뀔 때까지 남은 시간.
Duration untilNextAgoUnit(Duration elapsed) {
  if (elapsed.isNegative) return const Duration(seconds: 1);
  final ms = elapsed.inMilliseconds;
  const second = 1000, minute = 60 * second, hour = 60 * minute, day = 24 * hour;
  final step = ms < minute
      ? second
      : ms < hour
      ? minute
      : ms < day
      ? hour
      : day;
  return Duration(milliseconds: step - ms % step);
}

/// 바이트 크기: 1024 단위, 소수 한 자리 (예: `512 B`, `1.5 KB`, `2.0 GB`).
String formatBytes(int bytes) {
  if (bytes < 1024) return '${bytes < 0 ? 0 : bytes} B';
  const units = ['KB', 'MB', 'GB', 'TB'];
  var v = bytes / 1024;
  var i = 0;
  while (v >= 1024 && i < units.length - 1) {
    v /= 1024;
    i++;
  }
  return '${v.toStringAsFixed(1)} ${units[i]}';
}

/// 고정폭 숫자: 값이 바뀌어도 자리가 흔들리지 않는다.
TextStyle tabular(TextStyle s) => s.copyWith(fontFeatures: const [FontFeature.tabularFigures()]);
