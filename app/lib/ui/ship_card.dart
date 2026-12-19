// [파일] 탭 [바뀐 것만] 아래 내보내기 카드 (DESIGN.md M6.2-2).
// 커밋 → 푸시 → PR → CI를 한 번에 버튼 하나로. 충돌·원격 앞섬은 pitwall이 고치지 않고 세션에 맡긴다.
// 진행 표시줄은 테마마다 모양이 다르다(기본 점, 그랑프리 섹터, 낙서장 도장, 숲 징검돌, 파노라마 별자리).
// 움직이는 그림은 없다(창이 가만히 있을 때 일을 하지 않는다).

import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../api/client.dart' show ApiException;
import '../api/pr_types.dart';
import '../api/ship_types.dart';
import '../api/types.dart';
import '../i18n/strings.dart';
import '../state/board_controller.dart';
import '../state/review.dart' show ReviewSend, reviewBytes, reviewSendState;
import '../state/ship.dart';
import '../theme/tokens.dart';
import 'common.dart';
import 'jira_view.dart' show openInBrowser;
import 'new_session_dialog.dart' show pwMenuItemStyle, pwMenuStyle;

class ShipCard extends StatefulWidget {
  const ShipCard({
    super.key,
    required this.controller,
    required this.projectId,
    required this.session,
    required this.root,
    required this.state,
    required this.picked,
    required this.base,
    required this.reload,
    required this.onCommitted,
  });
  final BoardController controller;
  final String projectId;

  /// 활성 칸 세션. [세션에 맡기기]가 이 세션에 보낸다.
  final Session session;
  final String root;
  final ShipState state;

  /// 커밋에 넣을 경로(고른 줄 + 옛 이름).
  final List<String> picked;

  /// 비교 기준(PR 기준 브랜치 기본값).
  final String? base;

  /// 내보낸 뒤 목록과 상태를 다시 읽는다.
  final Future<void> Function() reload;
  final VoidCallback onCommitted;

  /// [커밋] 옆 메뉴에서 고른 것. 앱을 끄면 잊는다.
  static bool pushAfterCommit = false;

  @override
  State<ShipCard> createState() => _ShipCardState();
}

class _ShipCardState extends State<ShipCard> {
  final _message = TextEditingController();
  final _title = TextEditingController();
  bool _busy = false;
  bool _confirmPush = false;
  bool _rejected = false;
  bool _draft = false;
  String? _error;
  PrChip? _pr;
  bool _prLoaded = false;
  int _prGen = 0;

  BoardController get c => widget.controller;

  bool get _wantsPr => widget.state.pushed && widget.state.ahead == 0 && canOpenPr(widget.state, widget.base);

  @override
  void initState() {
    super.initState();
    _message.addListener(_changed);
    _title.addListener(_changed);
    _title.text = widget.state.subject ?? '';
    if (_wantsPr) unawaited(_loadPr());
  }

  @override
  void didUpdateWidget(ShipCard old) {
    super.didUpdateWidget(old);
    if (old.root != widget.root) {
      _message.clear();
      _confirmPush = false;
      _rejected = false;
      _error = null;
      _pr = null;
      _prLoaded = false;
    }
    if (old.state.subject != widget.state.subject && _title.text == (old.state.subject ?? '')) {
      _title.text = widget.state.subject ?? '';
    }
    if (widget.state.behind == 0 && old.state.behind > 0) _rejected = false;
    if (_wantsPr && (!_prLoaded || old.state != widget.state)) unawaited(_loadPr());
  }

  @override
  void dispose() {
    _message.dispose();
    _title.dispose();
    super.dispose();
  }

  void _changed() => setState(() {});

  Future<void> _loadPr({bool refresh = false}) async {
    final gen = ++_prGen;
    final pr = await c.fetchPr(widget.session.id, refresh: refresh).catchError((_) => null);
    if (!mounted || gen != _prGen) return;
    setState(() {
      _pr = pr;
      _prLoaded = true;
    });
  }

  String _fail(String action, Object e) {
    if (e is ApiException) {
      final body = e.body;
      final detail = body is Map && body['detail'] is String ? body['detail'] as String : null;
      return L.shipFailed(action, e.serverMessage, detail);
    }
    return L.shipFailed(action, null, null);
  }

  Future<void> _run(Future<void> Function() work) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await work();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _commit({required bool thenPush}) => _run(() async {
    ShipCard.pushAfterCommit = thenPush;
    try {
      await c.shipCommit(widget.projectId, widget.root, widget.picked, _message.text);
    } on Object catch (e) {
      if (mounted) setState(() => _error = _fail('commit', e));
      return;
    }
    _message.clear();
    widget.onCommitted();
    if (thenPush) await _pushNow();
    await widget.reload();
  });

  Future<void> _pushNow() async {
    try {
      await c.shipPush(widget.projectId, widget.root);
      _rejected = false;
    } on Object catch (e) {
      if (!mounted) return;
      setState(() {
        if (e is ApiException && e.serverMessage == 'behind') {
          _rejected = true;
        } else {
          _error = _fail('push', e);
        }
      });
    }
  }

  Future<void> _push() => _run(() async {
    _confirmPush = false;
    await _pushNow();
    await widget.reload();
  });

  Future<void> _createPr() => _run(() async {
    try {
      await c.shipPr(
        widget.projectId,
        widget.root,
        base: prBase(widget.base),
        title: _title.text,
        draft: _draft,
      );
    } on Object catch (e) {
      if (mounted) setState(() => _error = _fail('pr', e));
      return;
    }
    await _loadPr(refresh: true);
  });

  /// [세션에 맡기기]: 지금 세션이 받을 수 있을 때만 [세션에 보내기]와 같은 길로.
  Future<void> _handOff(String text) => _run(() async {
    final ready = reviewSendState(widget.session, widget.root, hub: c.pty, count: 1, message: text);
    if (ready != ReviewSend.ready) {
      setState(() => _error = _blocked(ready, text));
      return;
    }
    final ok = await c.sendToSession(widget.session, widget.root, text);
    if (!ok && mounted) setState(() => _error = L.reviewTyping);
  });

  String _blocked(ReviewSend s, String text) => switch (s) {
    ReviewSend.typing => L.reviewTyping,
    ReviewSend.waiting => L.reviewWaiting,
    ReviewSend.starting => L.reviewStarting,
    ReviewSend.tooLong => L.reviewTooLong(reviewBytes(text)),
    _ => L.reviewNoSession,
  };

  String get _target => '${widget.state.remote ?? 'origin'}/${widget.state.branch ?? ''}';

  @override
  Widget build(BuildContext context) {
    final s = widget.state;
    final stage = shipStage(s, picked: widget.picked.length, pr: _wantsPr ? _pr : null, rejected: _rejected, base: widget.base);
    if (stage == ShipStage.none) return const SizedBox.shrink();
    final p = context.pal;
    final bad = stage == ShipStage.conflict || stage == ShipStage.behind;
    final ciRunning = stage == ShipStage.open && _pr?.ci == PrCi.pending;
    final tone = bad ? RailTone.bad : (ciRunning ? RailTone.run : RailTone.now);
    final body = <Widget>[
      if (stage != ShipStage.conflict) ShipRail(step: _railStep(stage), tone: tone),
      ...switch (stage) {
        ShipStage.commit => _commitBody(context),
        ShipStage.push => _pushBody(context),
        ShipStage.behind => _behindBody(context),
        ShipStage.pr => _prLoaded ? _prBody(context) : const <Widget>[],
        ShipStage.open => _openBody(context),
        ShipStage.conflict => _conflictBody(context),
        ShipStage.done || ShipStage.none => const <Widget>[],
      },
      if (_error case final e?)
        Text(e, key: const ValueKey('ship-error'), maxLines: 2, overflow: TextOverflow.ellipsis, style: F.text(size: 12, color: p.bad)),
    ];
    return Container(
      key: const ValueKey('ship-card'),
      decoration: BoxDecoration(
        color: bad ? Color.alphaBlend(p.badBg, p.surface2) : p.surface2,
        border: Border(top: BorderSide(color: bad ? p.bad.withValues(alpha: .3) : p.line)),
      ),
      padding: const EdgeInsets.fromLTRB(S.s2 + 4, S.s2 + 2, S.s2 + 4, S.s2 + 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final (i, w) in body.indexed) ...[if (i > 0) const SizedBox(height: S.s2), w],
        ],
      ),
    );
  }

  /// 표시줄의 지금 단계. 끝났으면 4(모두 지나옴).
  int _railStep(ShipStage stage) => stage == ShipStage.open && _pr?.ci == PrCi.pass ? 4 : stage.rail;

  Widget _field(BuildContext context, TextEditingController ctl, String hint, {Key? key, int maxLines = 1}) {
    final p = context.pal;
    OutlineInputBorder border(Color color) =>
        OutlineInputBorder(borderRadius: BorderRadius.circular(R.sm), borderSide: BorderSide(color: color));
    return TextField(
      key: key,
      controller: ctl,
      minLines: 1,
      maxLines: maxLines,
      enabled: !_busy,
      style: F.text(size: 12.5, color: p.fg),
      cursorColor: p.accent,
      decoration: InputDecoration(
        isDense: true,
        hintText: hint,
        hintStyle: F.text(size: 12.5, color: p.faint),
        filled: true,
        fillColor: p.bg,
        contentPadding: const EdgeInsets.symmetric(horizontal: 9, vertical: 8),
        enabledBorder: border(p.lineStrong),
        disabledBorder: border(p.line),
        focusedBorder: border(p.accent),
      ),
    );
  }

  Widget _meta(BuildContext context, String text, {Key? key}) =>
      Text(text, key: key, maxLines: 1, overflow: TextOverflow.ellipsis, style: F.text(size: 12, color: context.pal.muted));

  List<Widget> _commitBody(BuildContext context) {
    final p = context.pal;
    final ready = !_busy && _message.text.trim().isNotEmpty;
    final thenPush = ShipCard.pushAfterCommit && widget.state.remote != null;
    return [
      _field(context, _message, L.shipMessageHint, key: const ValueKey('ship-message'), maxLines: 4),
      Row(
        children: [
          Expanded(child: _meta(context, L.shipFiles(widget.picked.length))),
          if (_busy) ...[RunSpinner(color: p.muted), const SizedBox(width: S.s2)],
          PwButton(
            key: const ValueKey('ship-commit'),
            label: thenPush ? L.shipCommitAndPush : L.shipCommit,
            onPressed: ready ? () => unawaited(_commit(thenPush: thenPush)) : null,
          ),
          const SizedBox(width: 2),
          MenuAnchor(
            style: pwMenuStyle(context, minWidth: 170),
            menuChildren: [
              MenuItemButton(
                key: const ValueKey('ship-commit-only'),
                style: pwMenuItemStyle(context),
                leadingIcon: Icon(thenPush ? null : Icons.check, size: 14),
                onPressed: ready ? () => unawaited(_commit(thenPush: false)) : null,
                child: Text(L.shipCommit),
              ),
              if (widget.state.remote != null)
                MenuItemButton(
                  key: const ValueKey('ship-commit-push'),
                  style: pwMenuItemStyle(context),
                  leadingIcon: Icon(thenPush ? Icons.check : null, size: 14),
                  onPressed: ready ? () => unawaited(_commit(thenPush: true)) : null,
                  child: Text(L.shipCommitAndPush),
                ),
            ],
            builder: (context, menu, _) => PwIconButton(
              key: const ValueKey('ship-commit-menu'),
              icon: Icons.expand_more,
              tooltip: L.shipCommitAndPush,
              onPressed: () => menu.isOpen ? menu.close() : menu.open(),
            ),
          ),
        ],
      ),
    ];
  }

  Widget _commits(BuildContext context) {
    final p = context.pal;
    final list = widget.state.commits.take(4).toList();
    return Container(
      key: const ValueKey('ship-commits'),
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
      decoration: BoxDecoration(
        color: p.bg,
        borderRadius: BorderRadius.circular(R.sm),
        border: Border.all(color: p.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final c in list)
            Text.rich(
              TextSpan(
                children: [
                  TextSpan(text: '${c.shortHash}  ', style: F.code(size: 11.5, color: p.faint)),
                  TextSpan(text: c.subject, style: F.code(size: 11.5, color: p.fg2)),
                ],
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          if (widget.state.commits.length > list.length)
            Text('+${widget.state.ahead - list.length}', style: F.code(size: 11.5, color: p.faint)),
        ],
      ),
    );
  }

  List<Widget> _pushBody(BuildContext context) {
    final s = widget.state;
    final p = context.pal;
    return [
      if (s.commits.isNotEmpty) _commits(context),
      Row(
        children: [
          Expanded(
            child: _meta(context, _confirmPush ? L.shipPushAsk(_target) : '↑ ${s.ahead} · ${s.remote}', key: const ValueKey('ship-push-meta')),
          ),
          if (_busy) ...[RunSpinner(color: p.muted), const SizedBox(width: S.s2)],
          if (_confirmPush) ...[
            PwButton(
              key: const ValueKey('ship-push-cancel'),
              label: L.shipCancel,
              kind: ButtonKind.secondary,
              onPressed: _busy ? null : () => setState(() => _confirmPush = false),
            ),
            const SizedBox(width: S.s1 + 2),
            PwButton(key: const ValueKey('ship-push-confirm'), label: L.shipPush, onPressed: _busy ? null : () => unawaited(_push())),
          ] else
            PwButton(
              key: const ValueKey('ship-push'),
              label: L.shipPush,
              onPressed: _busy ? null : () => setState(() => _confirmPush = true),
            ),
        ],
      ),
    ];
  }

  List<Widget> _behindBody(BuildContext context) {
    final s = widget.state;
    return [
      Text(L.shipBehind(s.behind), style: F.text(size: 12, color: context.pal.bad)),
      Row(
        children: [
          Expanded(child: _meta(context, '↑ ${s.ahead}  ↓ ${s.behind}')),
          PwButton(
            key: const ValueKey('ship-handoff'),
            label: L.shipHandOff,
            onPressed: _busy ? null : () => unawaited(_handOff(L.shipHandOffBehind(_target))),
          ),
        ],
      ),
    ];
  }

  List<Widget> _prBody(BuildContext context) {
    final p = context.pal;
    final ready = !_busy && _title.text.trim().isNotEmpty;
    return [
      _field(context, _title, L.shipPrTitle, key: const ValueKey('ship-pr-title')),
      Row(
        children: [
          Expanded(child: _meta(context, L.shipPrBase(prBase(widget.base)))),
          Text(L.shipDraft, style: F.text(size: 12, color: p.fg2)),
          Transform.scale(
            scale: .7,
            child: Switch(
              key: const ValueKey('ship-draft'),
              value: _draft,
              onChanged: _busy ? null : (v) => setState(() => _draft = v),
            ),
          ),
          if (_busy) ...[RunSpinner(color: p.muted), const SizedBox(width: S.s2)],
          PwButton(key: const ValueKey('ship-create-pr'), label: widget.state.gitlab ? L.shipCreateMr : L.shipCreatePr, onPressed: ready ? () => unawaited(_createPr()) : null),
        ],
      ),
    ];
  }

  List<Widget> _openBody(BuildContext context) {
    final p = context.pal;
    final pr = _pr!;
    final ci = switch (pr.ci) {
      PrCi.pass => (L.shipCiPass, p.ok),
      PrCi.fail => (L.shipCiFail(pr.failed), p.bad),
      PrCi.pending => (L.shipCiPending, p.ready),
      null => (null, p.muted),
    };
    return [
      HoverSurface(
        key: const ValueKey('ship-pr'),
        onTap: () => unawaited(openInBrowser(pr.url)),
        color: p.bg,
        borderColor: p.line,
        radius: R.sm,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
        child: Row(
          children: [
            Text('${pr.gitlab ? '!' : '#'}${pr.number}', style: F.text(size: 12.5, weight: 600, color: p.ok)),
            const SizedBox(width: S.s2),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(pr.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: F.text(size: 12.5, color: p.fg)),
                  if (ci.$1 case final label?) Text(label, style: F.text(size: 11.5, color: ci.$2)),
                ],
              ),
            ),
            Icon(Icons.open_in_new, size: 13, color: p.muted),
          ],
        ),
      ),
    ];
  }

  List<Widget> _conflictBody(BuildContext context) {
    final s = widget.state;
    return [
      Text(L.shipInProgress(s.operation, s.conflicts.length), key: const ValueKey('ship-conflict'), style: F.text(size: 12, weight: 550, color: context.pal.bad)),
      Row(
        children: [
          const Spacer(),
          PwButton(
            key: const ValueKey('ship-handoff'),
            label: L.shipHandOff,
            onPressed: _busy ? null : () => unawaited(_handOff(L.shipHandOffConflict(s.operation, s.conflicts))),
          ),
        ],
      ),
    ];
  }
}

// ---- 진행 표시줄 ----

enum RailTone { now, run, bad }

enum _Mark { done, now, run, bad, todo }

/// 커밋·푸시·PR·CI 네 단계. [step]보다 앞은 지나옴, [step]은 지금([tone]), 뒤는 아직.
class ShipRail extends StatelessWidget {
  const ShipRail({super.key, required this.step, this.tone = RailTone.now});
  final int step;
  final RailTone tone;

  _Mark _mark(int i) => i < step
      ? _Mark.done
      : i > step
      ? _Mark.todo
      : switch (tone) {
          RailTone.now => _Mark.now,
          RailTone.run => _Mark.run,
          RailTone.bad => _Mark.bad,
        };

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final labels = [L.shipStepCommit, L.shipStepPush, L.shipStepPr, L.shipStepCi];
    final style = _style(p);
    if (style == _RailStyle.sector) return _sectors(context, labels);
    final marks = [for (var i = 0; i < 4; i++) _mark(i)];
    final markSize = switch (style) {
      _RailStyle.dot => const Size(10, 10),
      _RailStyle.stamp => const Size(24, 24),
      _RailStyle.stone => const Size(28, 22),
      _ => const Size(20, 20),
    };
    final under = style != _RailStyle.dot;
    Widget node(int i) {
      final m = marks[i];
      final color = _labelColor(p, m);
      final label = Text(
        labels[i],
        maxLines: 1,
        softWrap: false,
        style: F.text(size: 11.5, weight: m == _Mark.todo || m == _Mark.done ? 400 : 600, color: color),
      );
      final mark = CustomPaint(size: markSize, painter: _MarkPainter(style, m, p));
      return under
          ? Column(mainAxisSize: MainAxisSize.min, children: [mark, const SizedBox(height: 2), label])
          : Row(mainAxisSize: MainAxisSize.min, children: [mark, const SizedBox(width: 5), label]);
    }

    return Semantics(
      label: labels[math.min(step, 3)],
      child: Row(
        key: ValueKey('ship-rail-${style.name}'),
        crossAxisAlignment: under ? CrossAxisAlignment.start : CrossAxisAlignment.center,
        children: [
          for (var i = 0; i < 4; i++) ...[
            node(i),
            if (i < 3)
              Expanded(
                child: Padding(
                  padding: EdgeInsets.only(left: 4, right: 4, top: under ? markSize.height / 2 - 4 : 0),
                  child: CustomPaint(size: const Size.fromHeight(8), painter: _LinkPainter(style, i < step, p)),
                ),
              ),
          ],
        ],
      ),
    );
  }

  /// 그랑프리: S1~S4 기울어진 섹터 막대와 체커기.
  Widget _sectors(BuildContext context, List<String> labels) {
    final p = context.pal;
    return Row(
      key: const ValueKey('ship-rail-sector'),
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        for (var i = 0; i < 4; i++) ...[
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text.rich(
                  TextSpan(
                    children: [
                      TextSpan(text: 'S${i + 1} ', style: F.text(size: 10.5, weight: 700, color: p.faint)),
                      TextSpan(text: labels[i], style: F.text(size: 11, weight: _mark(i) == _Mark.todo ? 400 : 600, color: _labelColor(p, _mark(i)))),
                    ],
                  ),
                  maxLines: 1,
                  style: const TextStyle(fontStyle: FontStyle.italic),
                ),
                const SizedBox(height: 3),
                CustomPaint(size: const Size.fromHeight(6), painter: _MarkPainter(_RailStyle.sector, _mark(i), p)),
              ],
            ),
          ),
          const SizedBox(width: 3),
        ],
        CustomPaint(size: const Size(22, 16), painter: _FlagPainter(step >= 4, p)),
      ],
    );
  }

  static Color _labelColor(Palette p, _Mark m) => switch (m) {
    _Mark.done => p.fg2,
    _Mark.now => p.fg,
    _Mark.run => p.ready,
    _Mark.bad => p.bad,
    _Mark.todo => p.faint,
  };
}

enum _RailStyle { dot, sector, stamp, stone, star }

_RailStyle _style(Palette p) {
  if (p.panorama != null) return _RailStyle.star;
  if (p.racing) return _RailStyle.sector;
  if (p.look == Look.sketchbook) return _RailStyle.stamp;
  if (p.look == Look.forest) return _RailStyle.stone;
  return _RailStyle.dot;
}

/// 지나온 길 색: 그랑프리·파노라마는 `ok`가 회색이라 `run`을 쓴다.
Color _doneColor(Palette p) => p.racing || p.panorama != null ? p.run : p.ok;

class _MarkPainter extends CustomPainter {
  _MarkPainter(this.style, this.mark, this.p);
  final _RailStyle style;
  final _Mark mark;
  final Palette p;

  Color get _color => switch (mark) {
    _Mark.done => _doneColor(p),
    _Mark.now => style == _RailStyle.stamp ? p.brand : p.accent,
    _Mark.run => p.ready,
    _Mark.bad => p.bad,
    _Mark.todo => p.faint,
  };

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final fill = Paint()..color = _color;
    final stroke = Paint()
      ..color = _color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5;
    switch (style) {
      case _RailStyle.dot:
        final r = size.shortestSide / 2 - 1;
        if (mark == _Mark.todo || mark == _Mark.run) {
          canvas.drawCircle(c, r, stroke);
        } else {
          if (mark != _Mark.done) canvas.drawCircle(c, r + 3, Paint()..color = _color.withValues(alpha: .18));
          canvas.drawCircle(c, r, fill);
        }
      case _RailStyle.sector:
        // 기울어진 막대. 아직이면 선 색, CI가 도는 중이면 끊긴 막대.
        final skew = size.height * .36;
        Path bar(double l, double r) => Path()
          ..moveTo(l + skew, 0)
          ..lineTo(r + skew, 0)
          ..lineTo(r, size.height)
          ..lineTo(l, size.height)
          ..close();
        final color = mark == _Mark.todo ? p.line : _color;
        if (mark == _Mark.run) {
          for (var x = 0.0; x < size.width; x += 10) {
            canvas.drawPath(bar(x, math.min(x + 6, size.width)), Paint()..color = color);
          }
        } else {
          canvas.drawPath(bar(0, size.width - skew), Paint()..color = color);
        }
      case _RailStyle.stamp:
        // 손그림 도장: 살짝 찌그러진 동그라미, 지나온 것은 ✓, 지금은 ★, 아직은 점선.
        final r = size.shortestSide / 2 - 1.5;
        canvas.save();
        canvas.translate(c.dx, c.dy);
        canvas.rotate(mark == _Mark.done ? -.1 : (mark == _Mark.now ? .09 : 0));
        final rect = Rect.fromCenter(center: Offset.zero, width: r * 2.04, height: r * 1.96);
        if (mark == _Mark.todo) {
          _dashedOval(canvas, rect, Paint()
            ..color = p.faint
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.6);
        } else {
          canvas.drawOval(rect, Paint()..color = mark == _Mark.done ? p.okBg : (mark == _Mark.run ? p.surface : _color));
          canvas.drawOval(rect, Paint()
            ..color = mark == _Mark.run ? p.ready : p.fg
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.8);
          final ink = Paint()
            ..color = switch (mark) {
              _Mark.done => _doneColor(p),
              _Mark.now => p.onBrand,
              _Mark.bad => p.bg,
              _ => p.ready,
            }
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2
            ..strokeCap = StrokeCap.round
            ..strokeJoin = StrokeJoin.round;
          switch (mark) {
            case _Mark.done:
              canvas.drawPath(Path()
                ..moveTo(-r * .42, 0)
                ..lineTo(-r * .1, r * .32)
                ..lineTo(r * .45, -r * .35), ink);
            case _Mark.now:
              canvas.drawPath(_star(5, r * .55, r * .24), ink..style = PaintingStyle.fill);
            case _Mark.bad:
              canvas.drawLine(Offset(0, -r * .45), Offset(0, r * .1), ink);
              canvas.drawCircle(Offset(0, r * .42), 1.2, ink..style = PaintingStyle.fill);
            default:
              for (final x in [-r * .35, 0.0, r * .35]) {
                canvas.drawCircle(Offset(x, 0), 1.1, ink..style = PaintingStyle.fill);
              }
          }
        }
        canvas.restore();
      case _RailStyle.stone:
        // 징검돌. 지나온 돌에는 새싹 두 잎.
        final stone = Rect.fromCenter(center: Offset(c.dx, size.height - 6), width: size.width - 2, height: 11);
        if (mark == _Mark.run) {
          _dashedOval(canvas, stone, stroke);
        } else {
          final color = switch (mark) {
            _Mark.todo => p.lineStrong,
            _Mark.done => p.muted,
            _ => _color,
          };
          if (mark == _Mark.now || mark == _Mark.bad) {
            canvas.drawOval(stone.inflate(3), Paint()..color = _color.withValues(alpha: .18));
          }
          canvas.drawOval(stone, Paint()..color = color);
        }
        if (mark == _Mark.done) {
          final leaf = Paint()..color = _doneColor(p);
          for (final side in [-1.0, 1.0]) {
            canvas.save();
            canvas.translate(c.dx, stone.top + 1);
            canvas.scale(side, 1);
            canvas.drawPath(Path()
              ..moveTo(0, 0)
              ..quadraticBezierTo(1, -9, 8, -10)
              ..quadraticBezierTo(7, -2, 0, 0), leaf);
            canvas.restore();
          }
        }
      case _RailStyle.star:
        // 별자리: 지나온 별은 강조색으로 빛나고, 지금 별은 크게, 아직은 작고 흐리게.
        final (outer, color, glow) = switch (mark) {
          _Mark.todo => (4.0, p.faint.withValues(alpha: .5), false),
          _Mark.done => (7.0, p.accent, true),
          _Mark.now => (9.5, p.fg, true),
          _Mark.run => (7.0, p.ready, true),
          _Mark.bad => (8.5, p.bad, true),
        };
        canvas.save();
        canvas.translate(c.dx, c.dy);
        final star = _star(4, outer, outer * .28);
        if (glow) {
          canvas.drawPath(star, Paint()
            ..color = (mark == _Mark.now ? p.accent : color).withValues(alpha: .55)
            ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 3.5));
        }
        canvas.drawPath(star, Paint()..color = color);
        canvas.restore();
    }
  }

  static Path _star(int points, double outer, double inner) {
    final path = Path();
    for (var i = 0; i < points * 2; i++) {
      final r = i.isEven ? outer : inner;
      final a = -math.pi / 2 + i * math.pi / points;
      final pt = Offset(r * math.cos(a), r * math.sin(a));
      i == 0 ? path.moveTo(pt.dx, pt.dy) : path.lineTo(pt.dx, pt.dy);
    }
    return path..close();
  }

  static void _dashedOval(Canvas canvas, Rect rect, Paint paint) {
    const n = 14;
    for (var i = 0; i < n; i++) {
      final a = i * 2 * math.pi / n;
      canvas.drawArc(rect, a, math.pi / n * .9, false, paint);
    }
  }

  @override
  bool shouldRepaint(_MarkPainter old) => old.style != style || old.mark != mark || old.p != p;
}

class _LinkPainter extends CustomPainter {
  _LinkPainter(this.style, this.done, this.p);
  final _RailStyle style;
  final bool done;
  final Palette p;

  @override
  void paint(Canvas canvas, Size size) {
    final y = size.height / 2;
    final color = done ? _doneColor(p).withValues(alpha: style == _RailStyle.star ? .55 : .7) : p.lineStrong;
    final line = Paint()
      ..color = color
      ..strokeWidth = style == _RailStyle.star ? 1 : 1.5
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;
    switch (style) {
      case _RailStyle.stamp:
        // 연필 물결 점선.
        final path = Path()..moveTo(0, y);
        for (var x = 0.0; x < size.width; x += 8) {
          path.quadraticBezierTo(x + 2, y + ((x ~/ 8).isEven ? 3 : -3), math.min(x + 8, size.width), y);
        }
        var drawn = 0.0;
        for (final m in path.computeMetrics()) {
          while (drawn < m.length) {
            canvas.drawPath(m.extractPath(drawn, math.min(drawn + 3, m.length)), line);
            drawn += 5.4;
          }
        }
      case _RailStyle.stone:
        // 오솔길 점.
        for (var x = 2.0; x < size.width; x += 7) {
          canvas.drawCircle(Offset(x, y), 1.3, Paint()..color = color);
        }
      default:
        canvas.drawLine(Offset(0, y), Offset(size.width, y), line);
    }
  }

  @override
  bool shouldRepaint(_LinkPainter old) => old.style != style || old.done != done || old.p != p;
}

/// 체커기. 다 돌면 켜진다.
class _FlagPainter extends CustomPainter {
  _FlagPainter(this.won, this.p);
  final bool won;
  final Palette p;

  @override
  void paint(Canvas canvas, Size size) {
    const cell = 4.0;
    final skew = size.height * .36;
    canvas.save();
    canvas.transform(Matrix4.skewX(-skew / size.height).storage);
    canvas.translate(skew, 0);
    final ink = Paint()..color = p.fg.withValues(alpha: won ? 1 : .25);
    for (var y = 0; y * cell < size.height; y++) {
      for (var x = 0; x * cell < size.width - skew; x++) {
        if ((x + y).isEven) canvas.drawRect(Rect.fromLTWH(x * cell, y * cell, cell, cell), ink);
      }
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_FlagPainter old) => old.won != won || old.p != p;
}
