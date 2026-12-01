// 활동 글자만 바뀐 세션 갱신을 받아 자기 부분만 다시 그리는 작은 위젯 (DESIGN.md M6.7 "5. 셸 다시 빌드 줄이기").
// 가운데 영역(보드·크게 보기)은 그런 갱신에 다시 빌드하지 않으므로(`BoardController.content`), 활동 줄·시간 글자처럼
// 그 글자를 보이는 곳만 이 위젯으로 감싼다. 자기 세션 객체가 바뀌었을 때만 다시 빌드한다.

import 'package:material_ui/material_ui.dart';

import '../api/types.dart';
import '../state/board_controller.dart';

class LiveSession extends StatefulWidget {
  const LiveSession({super.key, required this.session, required this.controller, required this.builder});

  /// 부모가 마지막으로 빌드할 때의 세션. 목록에서 잠깐 빠져 있으면(owned id 교체 틈) 이것을 쓴다.
  final Session session;

  /// null이면(테스트, 미리 보기) [session]을 그대로 그린다.
  final BoardController? controller;
  final Widget Function(BuildContext context, Session session) builder;

  @override
  State<LiveSession> createState() => _LiveSessionState();
}

class _LiveSessionState extends State<LiveSession> {
  Session? _built;

  Session get _now => widget.controller?.board.byKey(widget.session.key) ?? widget.session;

  @override
  void initState() {
    super.initState();
    widget.controller?.activity.addListener(_onActivity);
  }

  @override
  void didUpdateWidget(LiveSession old) {
    super.didUpdateWidget(old);
    if (old.controller != widget.controller) {
      old.controller?.activity.removeListener(_onActivity);
      widget.controller?.activity.addListener(_onActivity);
    }
  }

  @override
  void dispose() {
    widget.controller?.activity.removeListener(_onActivity);
    super.dispose();
  }

  void _onActivity() {
    if (mounted && !identical(_now, _built)) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final s = _built = _now;
    return widget.builder(context, s);
  }
}
