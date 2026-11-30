// owned 세션 터미널 (xterm 패키지). 웹 Terminal.tsx와 같은 역할 (DESIGN.md 8.1, 9장 M5.2).
// 서버가 attach 때 링버퍼를 먼저 보내고 실시간 출력을 이어 보낸다. 출력은 해석하지 않고 그대로 그린다.
// 입력 내용은 로그에 남기지 않는다.

import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:xterm/xterm.dart';

import '../api/pty.dart';
import '../theme/tokens.dart';

/// 터미널 키 (DESIGN.md 8.1 "M5.2 터미널 키", 13장).
/// Ctrl+C는 넣지 않아 항상 PTY로 간다. 기본 단축키의 Ctrl+A(전체 선택)는 셸의 줄 처음 이동과 겹쳐 뺀다.
final Map<ShortcutActivator, Intent> terminalShortcuts = {
  const SingleActivator(LogicalKeyboardKey.keyC, control: true, shift: true): CopySelectionTextIntent.copy,
  const SingleActivator(LogicalKeyboardKey.keyV, control: true): const PasteTextIntent(SelectionChangedCause.keyboard),
  const SingleActivator(LogicalKeyboardKey.keyV, control: true, shift: true):
      const PasteTextIntent(SelectionChangedCause.keyboard),
};

/// 디코딩된 조각을 받는 즉시 터미널에 쓴다. close는 할 일이 없다.
class _TerminalSink implements Sink<String> {
  _TerminalSink(this._terminal);

  final Terminal _terminal;

  @override
  void add(String data) {
    if (data.isNotEmpty) _terminal.write(data);
  }

  @override
  void close() {}
}

class TerminalPane extends StatefulWidget {
  const TerminalPane({super.key, required this.hub, required this.tag, this.readOnly = false});

  final PtyHub hub;

  /// owned 세션 tag. session_id가 바뀌어도 같은 값이라 터미널이 끊기지 않는다.
  final String tag;

  /// 끝난 세션이나 연결이 끊긴 동안: 화면만 보여 주고 입력은 보내지 않는다.
  final bool readOnly;

  @override
  State<TerminalPane> createState() => _TerminalPaneState();
}

class _TerminalPaneState extends State<TerminalPane> implements PtyView {
  late Terminal _terminal;
  late ByteConversionSink _decoder;
  final _controller = TerminalController();
  VoidCallback? _unsubscribe;

  @override
  void initState() {
    super.initState();
    _newTerminal();
    _unsubscribe = widget.hub.subscribe(widget.tag, this);
  }

  /// 새 터미널과 UTF-8 스트리밍 디코더. 조각 경계에서 잘린 멀티바이트 문자(한글)를 이어 붙인다.
  void _newTerminal() {
    final terminal = Terminal(maxLines: 5000);
    terminal.onOutput = (data) {
      if (!widget.readOnly) widget.hub.input(widget.tag, data);
    };
    terminal.onResize = (cols, rows, _, _) => _sendSize(cols, rows);
    _terminal = terminal;
    _reported = null;
    // withCallback은 close 때 한 번만 내보내므로 쓰면 안 된다. 터미널 스트림은 닫히지 않는다.
    _decoder = const Utf8Decoder(
      allowMalformed: true,
    ).startChunkedConversion(StringConversionSink.from(_TerminalSink(terminal)));
  }

  @override
  void write(Uint8List data) => _decoder.add(data);

  /// 다시 연결: 화면을 지운다. xterm 4.0.0에는 reset API가 없어 새 객체로 바꾼다 (13장).
  @override
  void reset() {
    if (!mounted) return;
    setState(_newTerminal);
    // 새 터미널도 지금 크기를 서버에 알린다 (첫 레이아웃 뒤).
    WidgetsBinding.instance.addPostFrameCallback((_) => _reportSize());
  }

  /// 서버에 마지막으로 알린 크기. 같은 크기를 다시 보내지 않는다.
  (int, int)? _reported;

  void _sendSize(int cols, int rows) {
    if (cols <= 0 || rows <= 0 || _reported == (cols, rows)) return;
    if (widget.hub.resize(widget.tag, cols, rows)) _reported = (cols, rows);
  }

  void _reportSize() {
    if (!mounted) return;
    _sendSize(_terminal.viewWidth, _terminal.viewHeight);
  }

  @override
  void didUpdateWidget(TerminalPane old) {
    super.didUpdateWidget(old);
    if (old.tag != widget.tag || old.hub != widget.hub) {
      _unsubscribe?.call();
      _newTerminal();
      _unsubscribe = widget.hub.subscribe(widget.tag, this);
    }
  }

  @override
  void dispose() {
    _unsubscribe?.call();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return LayoutBuilder(
      builder: (context, _) {
        // 레이아웃이 끝나면 크기를 서버 PTY에 맞춰 둔다 (fit이 크기를 바꾸지 않았어도).
        WidgetsBinding.instance.addPostFrameCallback((_) => _reportSize());
        return TerminalView(
          _terminal,
          key: ObjectKey(_terminal),
          controller: _controller,
          theme: p.terminal,
          textStyle: const TerminalStyle(
            fontSize: 13,
            fontFamily: F.mono,
            fontFamilyFallback: [...F.monoFallback, 'Segoe UI Emoji'],
          ),
          padding: const EdgeInsets.all(S.s2),
          autofocus: !widget.readOnly,
          readOnly: widget.readOnly,
          keyboardAppearance: p.brightness,
          cursorType: TerminalCursorType.block,
          shortcuts: terminalShortcuts,
        );
      },
    );
  }
}
