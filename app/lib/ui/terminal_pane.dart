// owned 세션 터미널 (xterm 패키지). 웹 Terminal.tsx와 같은 역할 (DESIGN.md 9장 M5.2).
// 서버가 attach 때 그려 둔 화면(지난 줄 + 지금 화면)을 먼저 보내고 실시간 출력을 이어 보낸다. 출력은 해석하지 않고 그대로 그린다.
// 입력 내용은 로그에 남기지 않는다.
//
// 텍스트 입력(IME, 유니코드)은 xterm 내장을 쓰지 않고 여기서 직접 붙인다 (DESIGN.md 13장).
// xterm 4.0.0은 TextInputConfiguration에 viewId를 넣지 않아 Windows 엔진이 setClient를 거절한다.

import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/gestures.dart' show GestureBinding, PointerScrollEvent, PointerSignalEvent, kPrimaryButton;
import 'package:flutter/rendering.dart' show RenderProxyBox;
import 'package:flutter/scheduler.dart' show SchedulerBinding;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:xterm2/xterm.dart';

import '../api/agent.dart';
import '../api/pty.dart';
import '../api/pty_control.dart';
import '../diag/diag_recorder.dart';
import '../diag/terminal_trace.dart';
import '../platform.dart';
import '../settings/app_settings.dart';
import '../theme/tokens.dart';
import 'conpty_cursor.dart';
import 'terminal_copy.dart';
import 'terminal_drag_select.dart';
import 'file_drop.dart';
import 'terminal_faint.dart';
import 'terminal_keep.dart';
import 'terminal_links.dart';

/// 터미널 키 (DESIGN.md 13장).
/// Ctrl+C는 넣지 않아 항상 PTY로 간다. 기본 단축키의 Ctrl+A(전체 선택)는 셸의 줄 처음 이동과 겹쳐 뺀다.
/// Ctrl+V·Alt+V·Shift+Insert는 여기 두지 않고 [TerminalPane]이 먼저 받는다 (M6.6 이미지 붙여넣기).
/// Ctrl+Insert(복사)·Shift+Insert(붙여넣기)는 Windows 터미널의 표준 키다(13장 2026-12-02).
Map<ShortcutActivator, Intent> get terminalShortcuts => isMac ? _macShortcuts : _commonShortcuts;

final Map<ShortcutActivator, Intent> _commonShortcuts = {
  const SingleActivator(LogicalKeyboardKey.keyC, control: true, shift: true): CopySelectionTextIntent.copy,
  const SingleActivator(LogicalKeyboardKey.insert, control: true): CopySelectionTextIntent.copy,
  const SingleActivator(LogicalKeyboardKey.keyV, control: true, shift: true): const PasteTextIntent(
    SelectionChangedCause.keyboard,
  ),
};

final Map<ShortcutActivator, Intent> _macShortcuts = {
  ..._commonShortcuts,
  const SingleActivator(LogicalKeyboardKey.keyC, meta: true): CopySelectionTextIntent.copy,
};

const _tabDigits = [
  LogicalKeyboardKey.digit1,
  LogicalKeyboardKey.digit2,
  LogicalKeyboardKey.digit3,
  LogicalKeyboardKey.digit4,
  LogicalKeyboardKey.digit5,
  LogicalKeyboardKey.digit6,
  LogicalKeyboardKey.digit7,
  LogicalKeyboardKey.digit8,
  LogicalKeyboardKey.digit9,
];

/// 크게 보기 탭 키 Ctrl+1~9(macOS는 Cmd도 지원)면 그 숫자, 아니면 0 (DESIGN.md 8장).
/// 이 키는 터미널로 보내지 않는다(Ctrl+2는 NUL 같은 제어 문자가 된다).
int tabShortcutDigit(KeyEvent e) {
  if (e is KeyUpEvent) return 0;
  final n = _tabDigits.indexOf(e.logicalKey) + 1;
  if (n == 0) return 0;
  final k = HardwareKeyboard.instance;
  if (k.isShiftPressed || k.isAltPressed || k.isControlPressed == k.isMetaPressed) return 0;
  if (k.isMetaPressed && !isMac) return 0;
  return n;
}

/// Claude Code의 "클립보드 이미지 붙여넣기" 키 (DESIGN.md M6.6). Windows는 Alt+V의 VT 표기,
/// macOS는 Ctrl+V(`0x16`). xterm 패키지는 Alt+글자를 ESC + 대문자로 보내므로(= Alt+Shift+V) 직접 보낸다.
String get imagePasteKey => isMac ? '\x16' : '\x1bv';

/// Claude Code와 macOS는 기존처럼 LF로 줄을 바꾼다.
const newlineKey = '\n';

/// Windows ConPTY에서 LF는 Ctrl+Enter로 읽힐 수 있어 Codex에 Ctrl+J를 직접 보낸다.
/// Win32 입력 모드의 가상 키, 스캔 코드, 문자, 누름 여부, 왼쪽 Ctrl, 반복 횟수 순이다.
const _codexNewline = '\x1b[74;36;10;1;8;1_\x1b[74;36;10;0;8;1_';

/// 디코딩된 조각을 받는 즉시 터미널에 쓴다. close는 할 일이 없다.
/// Windows 10 ConPTY의 잘못된 커서 숨기기는 고쳐 쓴다([ConptyCursorFix]).
class _TerminalSink implements Sink<String> {
  _TerminalSink(this._terminal);

  final Terminal _terminal;
  final _cursorFix = ConptyCursorFix();

  @override
  void add(String data) {
    final s = _cursorFix.apply(data);
    if (s.isNotEmpty) _terminal.write(s);
  }

  @override
  void close() {}
}

/// 세션 터미널 글꼴 크기를 내려 준다 (#338). 없으면 기본 크기로 그리고 Ctrl+휠도 하지 않는다.
class TerminalFontScope extends InheritedNotifier<ThemeController> {
  const TerminalFontScope({super.key, required ThemeController theme, required super.child})
    : super(notifier: theme);

  static ThemeController? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<TerminalFontScope>()?.notifier;

  /// 새 터미널의 스크롤백 줄 수 (DESIGN.md 13장 2026-12-05). 다시 그리지 않게 의존은 걸지 않는다.
  static int scrollbackOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<TerminalFontScope>()?.notifier?.terminalScrollback ??
      terminalScrollbackDefault;
}

/// Ctrl을 누른 동안은 휠로 버퍼를 스크롤하지 않는다. Ctrl+휠은 글꼴 크기다.
/// 바깥 Listener보다 안쪽 Scrollable이 휠을 먼저 잡으므로, 스크롤 쪽이 받지 않게 한다.
class _CtrlWheelPhysics extends ScrollPhysics {
  const _CtrlWheelPhysics({super.parent});

  @override
  _CtrlWheelPhysics applyTo(ScrollPhysics? ancestor) => _CtrlWheelPhysics(parent: buildParent(ancestor));

  @override
  bool shouldAcceptUserOffset(ScrollMetrics position) =>
      !HardwareKeyboard.instance.isControlPressed && super.shouldAcceptUserOffset(position);
}

class _HistoryScrollController extends ScrollController {
  @override
  ScrollPosition createScrollPosition(ScrollPhysics physics, ScrollContext context, ScrollPosition? oldPosition) =>
      _HistoryPosition(physics: physics, context: context, oldPosition: oldPosition);

  // xterm2는 화면을 지우고 300ms 동안 새 줄이 밀려나지 않으면 맨 아래로 내려간다.
  // 레이아웃에서 밀려난 줄 수를 반영한 다음 현재 읽는 위치를 다시 알려 자동 이동을 취소한다.
  void preserveHistory() {
    if (!hasClients || !position.hasContentDimensions || position.extentAfter == 0) return;
    final current = position as _HistoryPosition;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (hasClients && identical(position, current) && current.extentAfter > 0) current.reaffirm();
    });
  }
}

class _HistoryPosition extends ScrollPositionWithSingleContext {
  _HistoryPosition({required super.physics, required super.context, super.oldPosition});

  void reaffirm() => notifyListeners();
}

/// 터미널을 줄 높이로 나누고 남는 자투리(한 줄 미만)를 받아 가는 곳. 크게 보기가 아래 정보 줄 높이에 더한다.
/// 안의 터미널은 모두 높이가 같아야 한다(위아래로 나누지 않은 배치).
class TerminalSlackScope extends InheritedWidget {
  const TerminalSlackScope({super.key, required this.slack, required super.child});
  final TerminalSlack slack;

  @override
  bool updateShouldNotify(TerminalSlackScope old) => old.slack != slack;
}

/// 자투리 값. 한 프레임에는 처음 알린 터미널 것만 쓴다: 칸들이 같은 배치를 보고 차례로 고치면 앞 칸이 고친
/// 값에 뒤 칸이 또 더해 값이 흔들린다.
class TerminalSlack extends ValueNotifier<double> {
  TerminalSlack() : super(0);
  Duration? _frame;

  /// 이번 배치에서 잰 [rest]를 알린다. 이번 프레임에 이미 받았으면 버린다.
  void report(double rest) {
    final frame = SchedulerBinding.instance.currentFrameTimeStamp;
    if (frame == _frame) return;
    _frame = frame;
    if ((rest - value).abs() >= 0.01) value = rest;
  }
}

class TerminalPane extends StatefulWidget {
  /// 화면에 보이는(숨은 탭이 아닌) 터미널 칸 수. 설정 창은 이것이 0일 때만 미리보기를 보인다.
  /// 빌드 중에 바뀌므로 프레임이 끝난 뒤 알린다.
  static final shownCount = ValueNotifier<int>(0);
  static int _shown = 0;
  static bool _shownScheduled = false;

  static bool get anyShown => _shown > 0;

  static void _countShown(int delta) {
    _shown += delta;
    if (_shownScheduled) return;
    _shownScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _shownScheduled = false;
      shownCount.value = _shown;
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  const TerminalPane({
    super.key,
    required this.hub,
    required this.tag,
    this.agent = Agent.claude,
    this.readOnly = false,
    this.autofocus = true,
    this.workspace,
    this.hidden = false,
  });

  /// 크기 변경을 모으는 시간. 이 안에 다시 바뀌면 마지막 크기만 서버에 보낸다 (#199).
  static const resizeDebounce = Duration(milliseconds: 100);

  /// 입력이 이만큼 멈춘 뒤에만 엔진 입력 버퍼를 비운다. 조합 중에 비우기가 엔진에 닿으면
  /// 엔진은 조합이 끝난 줄 알고 이어지는 조합 글자를 덧붙여 "세요요요"가 된다.
  static const inputResetIdle = Duration(seconds: 1);

  /// 세션 작업 위치. 경로 Ctrl+클릭에서 상대 경로의 기준이다.
  final String? workspace;

  final PtyHub hub;
  final Agent agent;

  /// owned 세션 tag. session_id가 바뀌어도 같은 값이라 터미널이 끊기지 않는다.
  final String tag;

  /// 끝난 세션이나 연결이 끊긴 동안: 화면만 보여 주고 입력은 보내지 않는다.
  final bool readOnly;

  /// 스스로 포커스를 잡는다 (들어올 때, 다시 연결될 때, false → true로 바뀔 때).
  /// 분할 화면에서는 활성 칸만 true라 키 입력이 활성 칸 터미널로만 간다.
  /// 누르면 이 값과 상관없이 포커스를 잡는다.
  final bool autofocus;

  /// 칸 뒤에 붙여 둔 숨은 탭(focus_screen `_WarmTabs`). 그리기 객체(글자 모양 캐시)는 남기고, 화면에는
  /// 빈 터미널을 물려 출력이 와도 다시 그리지 않는다. 크기도 보내지 않는다. 다시 보이면 이어서 그린다.
  final bool hidden;

  @override
  State<TerminalPane> createState() => _TerminalPaneState();
}

class _TerminalPaneState extends State<TerminalPane> with TextInputClient implements PtyView, TerminalDropTarget {
  late FaintTerminal _terminal;
  late ByteConversionSink _decoder;
  late GlobalKey<TerminalViewState> _viewKey;
  // 종료·연결 끊김 뒤에도 마우스 보고 모드가 남는다. 이때 휠은 로컬 기록을 움직여야 한다.
  late final _controller = TerminalController(suspendPointerInput: widget.readOnly, pointerInputs: _pointerInputs);

  PointerInputs get _pointerInputs => widget.agent == Agent.codex
      ? const PointerInputs({PointerInput.tap, PointerInput.scroll, PointerInput.drag})
      : const PointerInputs({PointerInput.tap, PointerInput.scroll});

  /// 터미널 스크롤(스크롤백). 입력하면 맨 아래로 내린다([_toBottom]).
  final _scroll = _HistoryScrollController();

  /// 드래그 중 스크롤해도 시작점이 밀리지 않게 하고, 끝 밖으로 끌면 저절로 스크롤한다 ([TerminalDragSelect]).
  late final _drag = TerminalDragSelect(
    view: () => _viewKey.currentState,
    controller: _controller,
    terminal: () => _terminal,
  );
  final _focus = FocusNode(debugLabel: 'terminal');
  VoidCallback? _unsubscribe;

  /// 플랫폼 텍스트 입력 연결. 포커스가 있고 입력을 받을 때만 붙어 있다.
  TextInputConnection? _connection;
  TextEditingValue _value = TextEditingValue.empty;

  /// IME 조합 중인 글자. PTY로 보내지 않고 커서 자리에 그리기만 한다.
  String? _composing;

  /// 엔진 입력 버퍼에서 조합 부분을 뺀(확정된) 텍스트 중 이미 PTY로 보낸 것.
  /// 확정마다 버퍼를 비우면 비우기가 엔진에 닿기 전에 온 값에 보낸 글자가 다시 들어 있어 두 번 쳐진다.
  String _sent = '';

  /// 버퍼 비우기를 요청했을 때의 버퍼. 이걸로 시작하지 않는 값이 오면 엔진이 비운 것이다.
  String? _resetFrom;

  @override
  void initState() {
    super.initState();
    if (!widget.hidden) TerminalPane._countShown(1);
    _viewParked = widget.hidden;
    _open();
    _lifecycle = AppLifecycleListener(onResume: () => _checkSizeOnInput = true);
    _focus.addListener(_syncInput);
    _focusSoon();
    terminalDropTargets.add(this);
    HardwareKeyboard.instance.addHandler(_onModifier);
  }

  /// 허브에 붙인 화면(숨은 탭이 되어도 구독째로 [TerminalKeep]에 넘긴다).
  TerminalRelay? _relay;

  /// 이 tag의 터미널을 연다. 최근에 숨긴 탭이면 그 터미널을 그대로 이어 쓴다(다시 그리지 않는다).
  void _open() {
    final kept = TerminalKeep.of(widget.hub).take(widget.tag);
    if (kept != null) {
      // 숨은 동안 스크롤백 설정이 바뀌었으면 그 자리에서 맞춘다.
      kept.terminal.scrollback = TerminalFontScope.scrollbackOf(context);
      _useTerminal(kept.terminal, kept.decoder);
      _relay = kept.relay..target = this;
      _unsubscribe = kept.unsubscribe;
    } else {
      _newTerminal();
      final relay = _relay = TerminalRelay(this);
      _unsubscribe = widget.hub.subscribe(widget.tag, relay);
    }
    if (diag.switching != null) _diagSwitch(kept != null ? 'kept' : 'new');
    if (widget.hidden) {
      _hide();
    } else {
      TerminalKeep.of(widget.hub).shown(widget.tag);
    }
  }

  /// 숨은 동안 화면이 물고 있는 빈 터미널. 진짜 터미널의 변화가 그리기 객체에 닿지 않게 한다.
  final _parked = Terminal(maxLines: 1);

  /// 화면이 [_parked]를 물고 있다. 숨기는 프레임에는 그리기 객체가 아직 한 번 더 그려진다. 그때 빈 터미널을 물고
  /// 있으면 xterm2가 글자 모양 캐시를 통째로 비운다. 그래서 그 프레임이 끝난 뒤에 바꾼다.
  bool _viewParked = false;

  void _parkAfterFrame() {
    // 이 프레임의 배치(선반 크기)가 진짜 터미널 크기를 바꾸지 않게 잡아 둔다.
    final hiding = _terminal..holdResize();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !widget.hidden || _viewParked) return;
      hiding.cancelResize();
      setState(() => _viewParked = true);
    });
  }

  /// 숨은 동안 출력이 많아(다시 연결 등) 구독을 뗐다. 보일 때 새로 받는다.
  bool _stale = false;

  void _hide() {
    _sizeTimer?.cancel();
    _sizeTimer = null;
    _pendingSize = null;
    _terminal.cancelResize();
    _terminal.onResize = null;
    final tag = widget.tag, hub = widget.hub;
    // 숨은 동안 키 입력은 없다. 터미널이 스스로 내는 응답(커서 위치 질의 등)은 그대로 보낸다([TerminalKeep]과 같다).
    _terminal.onOutput = (data) => hub.reply(tag, data);
    TerminalKeep.of(hub).hidden(tag); // [TerminalKeep.hiddenFor]가 지나면 칸이 이 탭을 뗀다.
    _relay?.hide(_decoder, () {
      _stale = true;
      _release(_terminal); // 보일 때 새로 받는다. 숨은 동안 스크롤백을 들고 있지 않는다.
      _relay?.target = null;
      _unsubscribe?.call();
      _unsubscribe = null;
      _relay = null;
    });
  }

  /// 버릴 터미널의 줄(스크롤백 포함)을 비워 메모리를 놓는다. 그리기 객체가 아직 물고 있어도 된다.
  static void _release(Terminal t) {
    t.mainBuffer.reset();
    t.altBuffer.reset();
  }

  void _show() {
    // 숨은 시간이 다 된 직후에 눌렀어도 보이는 탭이다: 다시 남길 수 있게 한다.
    TerminalKeep.of(widget.hub).shown(widget.tag);
    if (_stale || _relay == null) {
      _stale = false;
      _newTerminal(keepView: true);
      final relay = _relay = TerminalRelay(this);
      _unsubscribe = widget.hub.subscribe(widget.tag, relay);
      if (diag.switching != null) _diagSwitch('new');
      return;
    }
    _relay!.show(this);
    // 그리기 객체는 그대로 쓴다(새 GlobalKey를 만들지 않는다). 크기는 첫 레이아웃 뒤 다시 알린다.
    _useTerminal(_terminal, _decoder, keepView: true);
    if (diag.switching != null) _diagSwitch('warm');
  }

  /// 탭 전환 진단: 이어 쓴 터미널인지와, 새 그리기 객체가 처음 그릴 화면(크기, ASCII 밖 글자 수).
  void _diagSwitch(String how) {
    final b = _terminal.buffer;
    var wide = 0;
    for (var i = (b.lines.length - b.viewHeight).clamp(0, b.lines.length); i < b.lines.length; i++) {
      for (final r in b.lines[i].toString().runes) {
        if (r > 0x7f) wide++;
      }
    }
    diag.switchTerminal(how: how, cols: _terminal.viewWidth, rows: _terminal.viewHeight, wide: wide);
  }

  /// 칸이 사라진다. 탭이 열려 있으면 구독째 [TerminalKeep]에 남기고, 아니면 뗀다.
  void _close(PtyHub hub, String tag) {
    _terminal.onDisplayErased = null;
    final relay = _relay, unsubscribe = _unsubscribe;
    _relay = null;
    _unsubscribe = null;
    _terminal.removeListener(_imeChanged);
    _terminal.cancelResize();
    if (relay == null || unsubscribe == null) return;
    final kept = KeptTerminal(terminal: _terminal, decoder: _decoder, relay: relay, unsubscribe: unsubscribe);
    if (!TerminalKeep.of(hub).keep(tag, kept)) {
      relay.target = null;
      unsubscribe();
    }
  }

  /// 새 터미널과 UTF-8 스트리밍 디코더. 조각 경계에서 잘린 멀티바이트 문자(한글)를 이어 붙인다.
  void _newTerminal({bool keepView = false}) {
    // 서버 PTY는 Windows에서 ConPTY다. 줄 끝을 공백으로 채우고 다음 줄로 가므로 그 줄바꿈을 진짜 줄바꿈으로 본다.
    // reflow 끔: 크기가 바뀌면 ConPTY가 맨 위부터 다시 그리는데, 앞서 줄을 다시 접어 밀어낸 줄이 스크롤백에 겹친다.
    // 흐린 글자(추천 문구)는 테마에서 보이는 색으로 (terminal_faint.dart).
    _useTerminal(
      FaintTerminal(
        maxLines: TerminalFontScope.scrollbackOf(context),
        windowsPtyMode: Platform.isWindows,
        reflowEnabled: false,
      ),
      null,
      keepView: keepView,
    );
  }

  /// [terminal]을 이 칸의 터미널로. [decoder]가 있으면 숨겼던 탭이다(이미 그린 화면이 있다).
  void _useTerminal(FaintTerminal terminal, ByteConversionSink? decoder, {bool keepView = false}) {
    _clearLink(rebuild: false); // 밑줄은 지난 터미널 버퍼의 칸을 가리킨다.
    _hoverCell = null;
    terminal.preferAppScroll = widget.agent == Agent.codex && !widget.readOnly;
    terminal.onDisplayErased = _scroll.preserveHistory;
    terminal.onOutput = (data) {
      if (widget.readOnly) return;
      // 포커스 알림(ESC[I·ESC[O)은 사람이 친 입력이 아니다: 입력 우선 처리·응답 시간 측정에서 뺀다.
      if (terminal.replying || data == '\x1b[I' || data == '\x1b[O') {
        widget.hub.reply(widget.tag, data);
        return;
      }
      if (data == '\x7f') diag.backspace(toPty: true);
      widget.hub.input(widget.tag, data);
    };
    terminal.onResize = (cols, rows, _, _) {
      if (_ownResize) return; // 다시 그리기용 크기 변경은 화면 크기가 아니다.
      _viewSize = (cols, rows);
      _trace?.size(_tracePane, 'view', cols, rows);
      if (!_replaying) {
        // 끌기가 멈춰 미뤄 둔 크기를 적용한 것이면 이미 기다렸다: 서버에도 바로.
        if (terminal.settling && _reported != null) {
          _sendNow(cols, rows);
        } else {
          _sendSize(cols, rows);
        }
      }
      if (diag.active) {
        diag.terminalSize(cols, rows);
        _watchSize();
      }
    };
    _terminal = terminal;
    if (_composing != null) terminal.addListener(_imeChanged);
    _blank = decoder == null;
    if (!keepView) _viewKey = GlobalKey<TerminalViewState>();
    _sizeTimer?.cancel(); // 모아 둔 크기는 지난 터미널(tag) 것이다.
    _sizeTimer = null;
    _pendingSize = null;
    _reported = null;
    _replaying = false;
    _viewSize = null;
    // withCallback은 close 때 한 번만 내보내므로 쓰면 안 된다. 터미널 스트림은 닫히지 않는다.
    _decoder =
        decoder ??
        const Utf8Decoder(allowMalformed: true)
            .startChunkedConversion(StringConversionSink.from(_TerminalSink(terminal)));
  }

  /// 진단 기록의 터미널 출력 기록과 그 안에서 이 칸의 번호 (DESIGN.md 7장 10).
  TerminalTrace? _tracing;
  int _tracePane = 0;
  int _traceGeneration = 0;

  /// 포커스가 없는 동안 출력이 와서 기록에 빠졌다. 다시 포커스를 얻으면 화면부터 다시 남긴다.
  bool _traceMissed = false;

  /// 터미널 출력을 기록 중이고 이 칸이 포커스면 그 기록. 이 기록에서 처음이거나, 기록이 새 조각으로 넘어갔거나,
  /// 포커스가 없던 동안 출력을 빠뜨렸으면 지금 화면부터 남긴다.
  TerminalTrace? get _trace {
    final t = diag.trace;
    if (t == null) return null;
    final known = identical(t, _tracing);
    if (!_focus.hasFocus) {
      if (known) _traceMissed = true;
      return null;
    }
    final again = !known
        ? null
        : _traceMissed
        ? 'focus'
        : t.generation != _traceGeneration
        ? 'segment'
        : null;
    if (!known || again != null) {
      _tracing = t;
      _traceGeneration = t.generation;
      _traceMissed = false;
      final b = _terminal.buffer;
      final top = b.lines.length - b.viewHeight;
      _tracePane = t.begin(
        pane: again == null ? null : _tracePane,
        again: again,
        cols: _terminal.viewWidth,
        rows: _terminal.viewHeight,
        cursorX: b.cursorX,
        cursorY: b.cursorY,
        sent: _reported,
        screen: [for (var i = top < 0 ? 0 : top; i < b.lines.length; i++) b.lines[i].toString().trimRight()],
      );
    }
    return t;
  }

  /// 지금 터미널에 아직 출력이 오지 않았다. 세션을 열 때 오는 [reset]은 이 터미널을 그대로 쓴다.
  bool _blank = true;
  bool _awaitingFrame = false;

  @override
  void write(Uint8List data) {
    _blank = false;
    _trace?.output(_tracePane, data);
    _decoder.add(data);
    // 첫 출력은 PtyHub에서 이미 쟀다. 포커스된 칸만 화면 지우기와 다음 프레임을 잰다.
    if (!diag.active || !_focus.hasFocus) return;
    diag.output(data, composing: _composing != null, pane: widget.tag, matchInput: false);
    final current = diag.current;
    if (current != null && syncMarkerOnly(data)) {
      current.syncMarkers++;
    } else if (current != null && !_awaitingFrame) {
      _awaitingFrame = true;
      final start = diag.elapsed.inMilliseconds;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _awaitingFrame = false;
        if (!mounted || !identical(current, diag.current)) return;
        final ms = diag.elapsed.inMilliseconds - start;
        current.timeline.stage('outputToFrame', ms * 1000);
        if (ms > current.timeline.frameAfterOutputMax) current.timeline.frameAfterOutputMax = ms;
        if (ms >= 100) diag.note(Incident.output, ms);
      });
    }
    if (_composing != null) _diagComposingSoon();
  }

  /// 지난 출력을 그때 크기로 다시 그리는 중. 이동안 크기를 서버에 보내지 않는다.
  bool _replaying = false;

  /// 화면(레이아웃)이 정한 마지막 크기. 다시 그리기가 끝나면 이 크기로 돌아온다. 아직 레이아웃 전이면 null.
  (int, int)? _viewSize;

  /// 다시 그리기 때문에 터미널 크기를 바꾸는 중. 그때 오는 크기 알림은 화면 크기가 아니다.
  bool _ownResize = false;

  void _resizeQuietly(int cols, int rows) {
    _ownResize = true;
    try {
      _terminal.resizeNow(cols, rows);
    } finally {
      _ownResize = false;
    }
  }

  /// 이어지는 출력은 [cols]×[rows] 터미널에 그렸던 것이다. 그 크기로 그려야 ConPTY가 크기를 바꿀 때마다
  /// 맨 위부터 다시 그린 화면이 스크롤백에 겹쳐 쌓이지 않는다.
  @override
  void replaySize(int cols, int rows) {
    if (!mounted || cols <= 0 || rows <= 0) return;
    _terminal.flushResize(); // 끌기 중 미뤄 둔 화면 크기가 다시 그리는 도중에 끼어들지 않게 먼저.
    _replaying = true;
    _trace?.size(_tracePane, 'replay', cols, rows);
    _resizeQuietly(cols, rows);
  }

  /// 다시 그리기 끝: 화면 크기로 돌아가고, 서버에도 화면 크기를 알린다(이미 같으면 보내지 않는다).
  /// 아직 레이아웃 전이면 첫 레이아웃이 화면 크기로 맞춘다.
  @override
  void replayDone() {
    if (!_replaying) return;
    _replaying = false;
    final view = _viewSize;
    if (view == null || !mounted) return;
    _trace?.size(_tracePane, 'replay-done', view.$1, view.$2);
    _resizeQuietly(view.$1, view.$2);
    _sendSize(view.$1, view.$2);
  }

  /// 다시 연결: 화면을 지운다. xterm 4.0.0에는 reset API가 없어 새 객체로 바꾼다 (13장).
  @override
  void reset() {
    if (!mounted) return;
    diag.terminalReset();
    _trace?.mark(_tracePane, 'reset');
    // 세션을 열 때마다 오므로 빈 터미널은 다시 만들지 않는다(TerminalView를 통째로 새로 만들면 그 프레임이 무겁다).
    if (!_blank) {
      _terminal.removeListener(_imeChanged);
      _terminal.cancelResize();
      // 창이 숨으면 프레임이 없어 다시 빌드할 때까지 옛 터미널이 남는다. 스크롤백은 지금 놓는다.
      _release(_terminal);
      setState(_newTerminal);
    }
    // 새 터미널도 지금 크기를 서버에 알린다 (첫 레이아웃 뒤).
    WidgetsBinding.instance.addPostFrameCallback((_) => _reportSize());
    _focusSoon();
  }

  late final AppLifecycleListener _lifecycle;
  bool _checkSizeOnInput = false;

  /// 창을 옮기거나 다른 앱 창에서 같은 세션을 본 뒤에는 입력보다 먼저 실제 칸 수를 보낸다.
  /// 다른 창이 PTY를 바꿨을 수 있으므로 복귀 후 첫 입력만 같은 크기도 다시 알린다.
  void _syncSizeBeforeInput() {
    if (!_checkSizeOnInput && _pendingSize == null && !_terminal.resizePending) return;
    if (widget.readOnly || _replaying || !widget.hub.isConnected) return;
    if (_terminal.resizePending) _terminal.flushResize();
    _sendNow(_terminal.viewWidth, _terminal.viewHeight, force: _checkSizeOnInput);
  }

  /// 서버에 마지막으로 알린 크기. 같은 크기를 다시 보내지 않는다.
  (int, int)? _reported;

  /// 진단용: 이 tag로 마지막에 알린 크기. [_reported]와 달리 숨겼다 다시 보여도 남는다.
  (int, int)? _lastSent;

  /// 레이아웃 뒤 크기 알림 콜백이 이미 걸려 있다.
  bool _afterLayoutScheduled = false;

  /// [TerminalPane.resizeDebounce] 뒤 보낼 크기와 그 Timer.
  (int, int)? _pendingSize;
  Timer? _sizeTimer;

  /// 처음 크기는 바로, 그 뒤 크기 변경은 [TerminalPane.resizeDebounce] 모아 마지막 것만 보낸다.
  /// 창을 끄는 동안 매 프레임 보내면 claude가 그때마다 화면을 다시 그린다(#199).
  void _sendSize(int cols, int rows) {
    if (cols <= 0 || rows <= 0) return;
    if (_reported == null) {
      _sendNow(cols, rows);
      return;
    }
    if ((_pendingSize ?? _reported) == (cols, rows)) return;
    _pendingSize = (cols, rows);
    _sizeTimer?.cancel();
    _sizeTimer = Timer(TerminalPane.resizeDebounce, _sendPending);
  }

  void _sendPending() {
    // 아직 끄는 중이면 멈출 때까지 미룬다. 멈춘 크기가 다르면 [FaintTerminal.flushResize]가 바로 보내며 이것을 지운다.
    if (_terminal.resizePending) {
      _sizeTimer = Timer(FaintTerminal.resizeSettle, _sendPending);
      return;
    }
    final size = _pendingSize;
    _pendingSize = null;
    _sizeTimer = null;
    if (size != null && mounted) _sendNow(size.$1, size.$2);
  }

  void _sendNow(int cols, int rows, {bool force = false}) {
    _sizeTimer?.cancel();
    _sizeTimer = null;
    _pendingSize = null;
    if (!force && _reported == (cols, rows)) return;
    if (widget.hub.resize(widget.tag, cols, rows)) {
      _checkSizeOnInput = false;
      diag.sizeSent(widget.tag, from: _lastSent, to: (cols, rows));
      _lastSent = _reported = (cols, rows);
      _trace?.size(_tracePane, 'sent', cols, rows);
    }
  }

  /// 터미널 바깥 여백. 조합 글자와 터미널의 좌표 원점을 맞춘다. 커서 좌표에는 바깥 여백이 없다.
  /// 아래는 0: 줄 높이로 나누고 남는 자투리는 [TerminalSlackScope]가 받아 간다.
  static const _inset = EdgeInsets.fromLTRB(S.s2, 2, S.s1, 0);

  /// 줄을 그리는 높이를 줄 높이로 나눈 나머지를 [TerminalSlackScope]에 알린다. 받는 쪽이 그만큼 높아져
  /// 터미널이 줄 높이의 배수가 된다. 지금 받아 간 만큼을 더해서 재므로 두 번째 배치에서 값이 그대로다.
  /// 줄 수는 바뀌지 않는다(자투리는 한 줄 미만): PTY 크기를 다시 보내지 않는다.
  void _reportSlack() {
    if (!mounted || widget.hidden) return;
    final slack = context.getInheritedWidgetOfExactType<TerminalSlackScope>()?.slack;
    final view = _viewKey.currentState;
    if (slack == null || view == null || !view.mounted) return;
    final box = view.renderTerminal;
    final cell = box.cellSize.height;
    if (!box.hasSize || cell <= 0) return;
    // 그리기 객체의 높이에는 [_inset]이 이미 빠져 있다. 0.001은 소수 오차로 한 줄이 모자라게 되지 않게 남긴다.
    var rest = (box.size.height + slack.value) % cell - 0.001;
    if (rest < 0.001 || cell - rest < 0.003) rest = 0;
    slack.report(rest);
  }

  void _reportSize() {
    // 다시 그리는 중의 터미널 크기는 지난 크기다. 끝나면 [replayDone]이 화면 크기를 알린다.
    if (!mounted || _replaying) return;
    _sendSize(_terminal.viewWidth, _terminal.viewHeight);
  }

  @override
  void didUpdateWidget(TerminalPane old) {
    super.didUpdateWidget(old);
    if (old.agent != widget.agent) _controller.setPointerInputs(_pointerInputs);
    if (old.agent != widget.agent || old.readOnly != widget.readOnly) {
      _terminal.preferAppScroll = widget.agent == Agent.codex && !widget.readOnly;
    }
    if (old.hidden != widget.hidden) TerminalPane._countShown(widget.hidden ? -1 : 1);
    if (old.tag != widget.tag || old.hub != widget.hub) {
      _close(old.hub, old.tag);
      _lastSent = null;
      _viewParked = widget.hidden;
      _open();
      _focusSoon();
    } else if (old.hidden != widget.hidden) {
      if (widget.hidden) {
        _hide();
        _parkAfterFrame();
      } else {
        _viewParked = false;
        _show();
        final shown = _terminal..holdResize();
        WidgetsBinding.instance.addPostFrameCallback((_) {
          shown.releaseResize();
          _reportSize();
        });
      }
    }
    if (old.readOnly != widget.readOnly) {
      _controller.setSuspendPointerInput(widget.readOnly);
      _syncInput();
      _focusSoon();
    }
    if (!old.autofocus && widget.autofocus) _focusSoon();
  }

  @override
  void dispose() {
    if (!widget.hidden) TerminalPane._countShown(-1);
    _lifecycle.dispose();
    _scroll.dispose();
    _drag.reset();
    HardwareKeyboard.instance.removeHandler(_onModifier);
    _sizeTimer?.cancel();
    _diagSizeTimer?.cancel();
    _resetTimer?.cancel();
    _clearLink(rebuild: false);
    terminalDropTargets.remove(this);
    _close(widget.hub, widget.tag);
    _focus.removeListener(_syncInput);
    _closeInput(rebuild: false);
    _focus.dispose();
    _imeRevision.dispose();
    _controller.dispose();
    super.dispose();
  }

  // ---- 포커스와 텍스트 입력 ----

  /// 입력을 받을 수 있으면 다음 프레임에 포커스를 잡는다 (크게 보기 진입, 다시 연결).
  void _focusSoon() {
    if (widget.readOnly || !widget.autofocus) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !widget.readOnly && widget.autofocus) _takeFocus();
    });
  }

  @override
  void focus() {
    if (mounted && !widget.readOnly) _takeFocus();
  }

  /// 포커스를 잡고 텍스트 입력을 붙인다. 이미 포커스가 있어도 입력 연결이 끊겼으면 다시 붙인다.
  void _takeFocus() {
    _focus.requestFocus();
    _syncInput();
  }

  void _syncInput() {
    if (!mounted) return;
    if (_focus.hasFocus && !widget.readOnly) {
      _openInput();
    } else {
      _closeInput();
    }
  }

  void _openInput() {
    final c = _connection;
    if (c != null && c.attached) {
      c.show();
      return;
    }
    _value = TextEditingValue.empty;
    _sent = '';
    _resetFrom = null;
    final connection = TextInput.attach(
      this,
      TextInputConfiguration(
        // Windows 엔진은 viewId가 없으면 setClient를 거절한다.
        viewId: View.of(context).viewId,
        inputAction: TextInputAction.newline,
        autocorrect: false,
        enableSuggestions: false,
        enableIMEPersonalizedLearning: false,
      ),
    );
    _connection = connection;
    diag.imeAttach();
    connection.show();
    connection.setEditingState(_value);
    WidgetsBinding.instance.addPostFrameCallback((_) => _updateImeRect());
  }

  void _closeInput({bool rebuild = true}) {
    final c = _connection;
    _connection = null;
    _resetTimer?.cancel();
    _resetTimer = null;
    if (c != null && c.attached) {
      diag.imeDetach();
      c.close();
    }
    _setComposing(null, rebuild: rebuild);
  }

  /// 조합 글자는 터미널 위에 따로 그려 중간 커서 이동의 영향을 받지 않게 한다.
  /// 조합이 시작·끝날 때만 다시 빌드한다(커서 모양, [_cursorType]). 조합 중 글자가 바뀔 때는 빌드하지 않는다.
  void _setComposing(String? text, {bool rebuild = true}) {
    final toggled = (text == null) != (_composing == null);
    if (toggled) _trace?.mark(_tracePane, text == null ? 'composing-end' : 'composing');
    _composing = text;
    if (text == null) _lastComposition = null;
    if (toggled && rebuild && mounted) setState(() {});
    if (toggled) {
      if (text == null) {
        _terminal.removeListener(_imeChanged);
      } else {
        _terminal.addListener(_imeChanged);
      }
    }
    if (text != null) _imeChanged();
    if (text == null) {
      diag.composingEnd();
    } else if (diag.active) {
      _diagComposingSoon();
    }
  }

  // ---- 진단 기록 (lib/diag) ----

  bool _diagComposingScheduled = false;

  /// 다음 프레임에 조합 글자를 그린 자리(커서 행)를 센다.
  void _diagComposingSoon() {
    if (_diagComposingScheduled) return;
    _diagComposingScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _diagComposingScheduled = false;
      if (!mounted || _composing == null) return;
      diag.composingFrame(
        cursorVisible: _terminal.cursorVisibleMode,
        cursorRow: _terminal.imeCell.$2,
        cursorCol: _terminal.imeCell.$1,
        cols: _terminal.viewWidth,
      );
    });
  }

  Timer? _diagSizeTimer;

  /// 크기를 바꾼 뒤 0.5초가 지나도 서버에 알린 크기가 화면과 다르면 센다.
  void _watchSize() {
    _diagSizeTimer?.cancel();
    _diagSizeTimer = Timer(const Duration(milliseconds: 500), () {
      _diagSizeTimer = null;
      // 끊긴 동안은 크기를 보낼 수 없으니 어긋남이 아니다.
      if (!mounted || _replaying || !widget.hub.isConnected) return;
      if (_reported != (_terminal.viewWidth, _terminal.viewHeight)) diag.sizeMismatch();
    });
  }

  /// 조합 중에는 블록 커서가 조합 글자 배경 둘레로 삐져나오지 않게 밑줄을 쓴다.
  TerminalCursorType get _cursorType => _composing == null ? TerminalCursorType.block : TerminalCursorType.underline;

  final _imeRevision = ValueNotifier<int>(0);
  bool _imeRectScheduled = false;

  (String, int, int, int)? _lastComposition;

  void _imeChanged() {
    final text = _composing;
    if (text == null) return;
    final (x, y) = _terminal.imeCell;
    final next = (text, x, y, _terminal.buffer.lines.length);
    if (next == _lastComposition) return;
    _lastComposition = next;
    _imeRevision.value++;
    if (_imeRectScheduled) return;
    _imeRectScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _imeRectScheduled = false;
      if (mounted && _composing != null) _updateImeRect();
    });
  }

  Rect _imeRect(TerminalViewState view) {
    final rect = view.cursorRect;
    final (x, y) = _terminal.imeCell;
    final b = _terminal.buffer;
    final cell = view.renderTerminal.cellSize;
    return rect.shift(Offset((x - b.cursorX) * cell.width, (y - b.cursorY) * cell.height));
  }

  /// IME 후보창이 커서 근처에 뜨도록 위치를 알려 준다.
  void _updateImeRect() {
    final c = _connection;
    final view = _viewKey.currentState;
    if (c == null || !c.attached || view == null || !view.mounted) return;
    final box = view.renderTerminal;
    if (!box.hasSize) return;
    c.setEditableSizeAndTransform(box.size, box.getTransformTo(null));
    final caret = _imeRect(view);
    c.setComposingRect(caret);
    c.setCaretRect(caret);
  }

  /// 조합 중에는 키를 터미널로 보내지 않는다 (IME가 처리한다). xterm 내장 입력과 같은 규칙.
  /// Alt+V·Ctrl+V·Shift+Insert와 Shift+Enter는 xterm 단축키보다 먼저 여기서 받는다.
  /// 글자는 텍스트 입력 한 통로로만 받는다: 텍스트 입력이 붙어 있으면 글자 키는 처리하지 않은 것으로
  /// 돌려 엔진이 텍스트 입력으로 넘기게 한다(TextField와 같은 경로). 둘 다 보내면 두 번 쳐진다.
  KeyEventResult _onKeyEvent(FocusNode node, KeyEvent event) {
    if (diag.active && event is KeyDownEvent && !widget.readOnly) {
      final tag = widget.tag, at = diag.inputStage(tag, InputStage.key);
      // 글자 키는 텍스트 입력으로 나중에 보낸다. 그 밖의 키는 이 처리 안에서 보내므로, 남아 있으면 보내지 않은 키다.
      if (!_isTextKey(event, HardwareKeyboard.instance)) {
        scheduleMicrotask(() => diag.dropInputStage(tag, InputStage.key, at));
      }
    }
    if (event is! KeyUpEvent) {
      _syncSizeBeforeInput();
      _traceKey(event);
    }
    if (_composing != null) {
      if (event is KeyDownEvent && event.logicalKey == LogicalKeyboardKey.backspace) diag.backspace(toPty: false);
      return KeyEventResult.skipRemainingHandlers;
    }
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    if (_silentIme && _sent.isNotEmpty && (_connection?.attached ?? false)) {
      if (_isBareBackspace(event)) return KeyEventResult.skipRemainingHandlers; // 입력기가 지운다([performSelector]).
      if (!_isTextKey(event, HardwareKeyboard.instance) && !_modifierKeys.contains(event.logicalKey)) _restartInput();
    }
    if (tabShortcutDigit(event) > 0) return KeyEventResult.handled; // 크게 보기가 HardwareKeyboard에서 받는다.
    final kb = HardwareKeyboard.instance;
    if (_isShiftEnter(event, kb)) {
      if (!widget.readOnly) {
        final codexOnWindows = Platform.isWindows && widget.agent == Agent.codex;
        widget.hub.input(widget.tag, codexOnWindows ? _codexNewline : newlineKey);
        _toBottom();
      }
      return KeyEventResult.handled;
    }
    if (_isTextKey(event, kb)) {
      if (_connection?.attached ?? false) return KeyEventResult.skipRemainingHandlers;
      if (!widget.readOnly) diag.keyText(event.character!);
    }
    if (_isShiftInsert(event, kb)) {
      if (!widget.readOnly) _pasteOrImage(); // Ctrl+V와 같다 (Windows Terminal의 Shift+Insert)
      return KeyEventResult.handled;
    }
    if (event.logicalKey != LogicalKeyboardKey.keyV) return KeyEventResult.ignored;
    if (_isMacPaste(kb)) {
      if (!widget.readOnly) _pasteOrImage(); // macOS Cmd+V는 Ctrl+V와 같다.
      return KeyEventResult.handled;
    }
    if (kb.isShiftPressed || kb.isMetaPressed || kb.isAltPressed == kb.isControlPressed) return KeyEventResult.ignored;
    if (widget.readOnly) return KeyEventResult.handled;
    if (kb.isAltPressed) {
      _sendImageKey();
    } else {
      _pasteOrImage();
    }
    return KeyEventResult.handled;
  }

  /// macOS 한글 입력기는 조합 표시([TextEditingValue.composing]) 없이 앞 글자를 바꿔 넣는다(가 → 간).
  /// 그래서 조합 중인지 알 수 없고, 키를 터미널만 받으면 입력기는 앞 글자를 계속 조합한다(가, Enter, ㄴ → 간).
  static bool get _silentIme => isMac;

  static bool _isBareBackspace(KeyEvent event) {
    final kb = HardwareKeyboard.instance;
    return event.logicalKey == LogicalKeyboardKey.backspace &&
        !kb.isControlPressed &&
        !kb.isAltPressed &&
        !kb.isMetaPressed;
  }

  static final _modifierKeys = {
    LogicalKeyboardKey.shiftLeft,
    LogicalKeyboardKey.shiftRight,
    LogicalKeyboardKey.controlLeft,
    LogicalKeyboardKey.controlRight,
    LogicalKeyboardKey.altLeft,
    LogicalKeyboardKey.altRight,
    LogicalKeyboardKey.metaLeft,
    LogicalKeyboardKey.metaRight,
    LogicalKeyboardKey.capsLock,
    LogicalKeyboardKey.fn,
  };

  /// 입력 연결을 새로 붙인다. 엔진이 옛 연결을 닫으며 입력기의 조합을 버리고, 버퍼도 빈다.
  void _restartInput() {
    _closeInput(rebuild: false);
    _openInput();
  }

  /// 터미널 출력 기록에 키 이름만 남긴다. 글자 키는 남기지 않는다(확정 글자 수는 텍스트 입력에서 센다).
  void _traceKey(KeyEvent event) {
    final t = _trace;
    if (t == null) return;
    final kb = HardwareKeyboard.instance;
    final k = event.logicalKey;
    final name = _tracedKeys[k];
    if (name != null) {
      t.key(_tracePane, '${kb.isControlPressed ? 'ctrl+' : ''}${kb.isShiftPressed ? 'shift+' : ''}$name');
    } else if (kb.isControlPressed && !kb.isAltPressed && k.keyLabel.length == 1) {
      t.key(_tracePane, 'ctrl+${k.keyLabel.toLowerCase()}'); // Ctrl+U 같은 명령 키
    }
  }

  static final _tracedKeys = {
    LogicalKeyboardKey.backspace: 'backspace',
    LogicalKeyboardKey.delete: 'delete',
    LogicalKeyboardKey.enter: 'enter',
    LogicalKeyboardKey.numpadEnter: 'enter',
    LogicalKeyboardKey.escape: 'escape',
    LogicalKeyboardKey.tab: 'tab',
    LogicalKeyboardKey.arrowLeft: 'left',
    LogicalKeyboardKey.arrowRight: 'right',
    LogicalKeyboardKey.arrowUp: 'up',
    LogicalKeyboardKey.arrowDown: 'down',
    LogicalKeyboardKey.home: 'home',
    LogicalKeyboardKey.end: 'end',
    LogicalKeyboardKey.lang1: 'hangul',
    LogicalKeyboardKey.hangulMode: 'hangul',
  };

  /// Shift만 누른 Insert. 없으면 xterm이 Insert 키 코드(`ESC [2;2~`)를 PTY로 보내 아무 일도 없었다.
  static bool _isShiftInsert(KeyEvent event, HardwareKeyboard kb) =>
      event.logicalKey == LogicalKeyboardKey.insert &&
      kb.isShiftPressed &&
      !kb.isControlPressed &&
      !kb.isAltPressed &&
      !kb.isMetaPressed;

  /// macOS에서 Cmd만 누른 V.
  static bool _isMacPaste(HardwareKeyboard kb) =>
      isMac && kb.isMetaPressed && !kb.isControlPressed && !kb.isAltPressed && !kb.isShiftPressed;

  /// Shift만 누른 Enter(숫자패드 Enter 포함). 키 반복도 같다.
  static bool _isShiftEnter(KeyEvent event, HardwareKeyboard kb) {
    final enter = event.logicalKey == LogicalKeyboardKey.enter || event.logicalKey == LogicalKeyboardKey.numpadEnter;
    return enter && kb.isShiftPressed && !kb.isControlPressed && !kb.isAltPressed && !kb.isMetaPressed;
  }

  /// 인쇄 가능한 글자를 내는 키. Ctrl·Alt·Win이 없거나 AltGr(Ctrl+Alt)일 때만.
  /// Ctrl+C, Alt+B 같은 조합과 Enter·Tab·Backspace(제어 문자)는 xterm이 키 이벤트로 보낸다.
  static bool _isTextKey(KeyEvent event, HardwareKeyboard kb) {
    final ch = event.character;
    if (ch == null || ch.isEmpty) return false;
    final code = ch.codeUnitAt(0);
    if (code < 0x20 || code == 0x7f) return false;
    if (kb.isMetaPressed) return false;
    return kb.isControlPressed == kb.isAltPressed;
  }

  void _sendImageKey() {
    if (!widget.readOnly) widget.hub.input(widget.tag, imagePasteKey);
  }

  /// 위로 올려 둔 터미널을 맨 아래(입력칸)로. 이미 맨 아래면 아무것도 하지 않는다.
  void _toBottom() {
    if (!_scroll.hasClients) return;
    final pos = _scroll.position;
    if (pos.pixels < pos.maxScrollExtent) pos.jumpTo(pos.maxScrollExtent);
  }

  /// 클립보드에 텍스트가 있으면 텍스트 붙여넣기, 없으면(이미지 등) Claude Code에 이미지 키를 넘긴다.
  /// 복사(Ctrl+Shift+C·Ctrl+Insert·Cmd+C)는 앞 들여쓰기와 넘어간 줄 사이 공백을 정리해 넣는다([terminalSelectionText]).
  /// 블록 선택이면 xterm이 만든 글자 그대로.
  Future<void> _copySelection(String raw) async {
    final range = _controller.selectionFor(_terminal.buffer);
    final text = range == null ? raw : terminalSelectionText(_terminal.buffer, range) ?? raw;
    await Clipboard.setData(ClipboardData(text: text));
  }

  Future<void> _pasteOrImage() async {
    final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
    if (!mounted || widget.readOnly) return;
    _toBottom();
    if (text == null || text.isEmpty) {
      _sendImageKey();
      return;
    }
    _syncSizeBeforeInput();
    if (diag.active) diag.inputStage(widget.tag, InputStage.paste);
    _terminal.paste(text);
    _controller.clearSelection();
  }

  // 파일 끌어다 놓기 (DESIGN.md M6.6): 놓은 자리가 이 칸이면 경로를 붙여넣고 포커스를 잡는다.
  @override
  RenderObject? get dropRenderObject => mounted ? context.findRenderObject() : null;

  @override
  bool get acceptsDrop => !widget.readOnly;

  @override
  void receiveDrop(String text) {
    if (!mounted || widget.readOnly) return;
    _syncSizeBeforeInput();
    if (diag.active) diag.inputStage(widget.tag, InputStage.paste);
    _terminal.paste(text);
    if (_silentIme && _sent.isNotEmpty) _closeInput(rebuild: false); // 아래에서 다시 붙는다([_restartInput]).
    _takeFocus();
  }

  @override
  TextEditingValue? get currentTextEditingValue => _value;

  @override
  AutofillScope? get currentAutofillScope => null;

  /// 엔진 입력 버퍼가 이만큼 차면 입력이 멈춘 뒤([TerminalPane.inputResetIdle]) 비운다. 값마다 버퍼 전체가 오므로 너무 길게 두지 않는다.
  static const _resetAfter = 64;

  @override
  void updateEditingValue(TextEditingValue value) => diag.measure(DiagWork.input, () => _updateEditingValue(value));

  void _updateEditingValue(TextEditingValue value) {
    if (diag.active && !widget.readOnly) diag.inputStage(widget.tag, InputStage.ime);
    _syncSizeBeforeInput();
    _value = value;
    _resetTimer?.cancel();
    _resetTimer = null;
    final text = value.text;
    final composing = value.composing;
    final isComposing = composing.isValid && !composing.isCollapsed && composing.end <= text.length;
    // 조합이 끝난 글자만 보낸다. 조합 중인 부분은 커서 자리에 그리기만 한다.
    final committed = isComposing ? text.replaceRange(composing.start, composing.end, '') : text;
    if (diag.active) {
      final sel = value.selection;
      diag.cause(DiagCause.ime);
      diag.imeValue(
        composingMid: isComposing && composing.end != text.length,
        composingMulti: isComposing && composing.end - composing.start > 1,
        caretNotEnd: sel.isValid && (!sel.isCollapsed || sel.extentOffset != text.length),
      );
    }
    final from = _resetFrom;
    if (from != null && !committed.startsWith(from)) {
      // 엔진이 비우기를 적용했다. 이 값은 빈 버퍼부터 다시 쌓인 것이다.
      _resetFrom = null;
      _sent = '';
    }
    // 지난번 보낸 것과 같은 앞부분 뒤만 새 글자다. 엔진이 지운 것(짧아짐)은 보낼 게 없다.
    final same = _commonPrefix(_sent, committed);
    final fresh = committed.substring(same);
    if (same < _sent.length) diag.imeShrink(_sent.length - same);
    if (fresh.isNotEmpty) {
      if (same < _sent.length) diag.imeDiverged(_sent.length - same);
      diag.imeCommit(fresh);
      diag.composingEnd(); // 확정으로 조합 하나가 끝났다. 이어지는 조합은 새로 잰다.
    }
    // 엔진이 보낸 글자를 바꾸면서(가나 → 가다) 새 글자도 더했다: 바뀐 만큼 지우고 보낸다.
    // 짧아지기만 한 것은 Backspace 키로 이미 지웠으니 보내지 않는다. macOS는 그 키를 입력기에 맡겼으니 보낸다.
    final rewritten = fresh.isEmpty && !_silentIme ? 0 : _sent.substring(same).runes.length;
    _sent = committed;
    if (rewritten > 0 && !widget.readOnly) widget.hub.input(widget.tag, '\x7f' * rewritten);
    if (rewritten > 0) _trace?.key(_tracePane, 'ime-rewrite×$rewritten');
    if (fresh.isNotEmpty) {
      _trace?.text(_tracePane, fresh.runes.length);
      _terminal.textInput(fresh);
    }
    // 위로 올려 둔 채 치면 입력칸(맨 아래)으로. 조합 글자도 커서 자리에 그려지니 같이.
    // Enter·화살표 같은 키는 xterm이 스스로 내린다.
    if (!widget.readOnly && (fresh.isNotEmpty || rewritten > 0 || isComposing)) _toBottom();

    if (isComposing) {
      _setComposing(composing.textInside(text));
      return;
    }
    _setComposing(null);
    final maybeComposing = _silentIme && _endsWithHangul.hasMatch(committed);
    if (_resetFrom == null && committed.length >= _resetAfter && !maybeComposing) {
      _resetTimer = Timer(TerminalPane.inputResetIdle, _resetBuffer);
    }
  }

  static final _endsWithHangul = RegExp(r'[\u1100-\u11ff\u3131-\u318e\uac00-\ud7a3]$');

  Timer? _resetTimer;

  void _resetBuffer() {
    _resetTimer = null;
    final c = _connection;
    if (!mounted || _composing != null || c == null || !c.attached) return;
    if (_silentIme) return _restartInput();
    _resetFrom = _sent;
    c.setEditingState(TextEditingValue.empty);
  }

  static int _commonPrefix(String a, String b) {
    final n = a.length < b.length ? a.length : b.length;
    var i = 0;
    while (i < n && a.codeUnitAt(i) == b.codeUnitAt(i)) {
      i++;
    }
    // 이모지 두 글자가 UTF-16의 상위 코드 단위만 공유하면 문자 시작부터 다시 보낸다.
    if (i > 0 && i < n && (a.codeUnitAt(i - 1) & 0xfc00) == 0xd800) return i - 1;
    return i;
  }

  /// Enter는 키 이벤트로 이미 보낸다. 여기서 또 보내면 두 번 들어간다.
  @override
  void performAction(TextInputAction action) {}

  /// macOS: 입력기가 쓰지 않고 돌려준 편집 명령. 터미널에 맡긴 Backspace만 온다.
  @override
  void performSelector(String selectorName) {
    if (selectorName != 'deleteBackward:' || widget.readOnly) return;
    widget.hub.input(widget.tag, '\x7f');
    _toBottom();
    _restartInput(); // 엔진 버퍼에는 지운 글자가 남아 있다.
  }

  @override
  void connectionClosed() {
    diag.imeDropped();
    _connection = null;
    _setComposing(null);
  }

  @override
  void updateFloatingCursor(RawFloatingCursorPoint point) {}

  @override
  void showAutocorrectionPromptRect(int start, int end) {}

  @override
  void performPrivateCommand(String action, Map<String, dynamic> data) {}

  // ---- 경로 Ctrl+클릭 (macOS는 Cmd+클릭도) ----

  /// 마우스가 마지막으로 있던 화면 좌표. 벗어나면 null.
  Offset? _hoverAt;

  /// 왼쪽 버튼을 누른 화면 좌표. 떼는 자리가 가까우면 클릭으로 본다.
  Offset? _downAt;

  /// 지금 밑줄을 친 경로와 그 칸(0번부터, 끝은 제외). 여러 줄로 나뉜 경로면 줄마다 하나.
  final _underlines = <TerminalUnderline>[];
  List<_LinkCells>? _linkCells;

  /// 누름과 뗌 사이 이보다 멀리 움직이면 끌기(선택)다.
  static const _clickSlop = 4.0;

  bool get _ctrl => commandPressed;

  /// Ctrl(macOS는 Cmd도)을 누르거나 떼면 마우스 아래 밑줄을 다시 본다. 키는 그대로 흘려보낸다.
  bool _onModifier(KeyEvent e) {
    final k = e.logicalKey;
    if (k == LogicalKeyboardKey.controlLeft ||
        k == LogicalKeyboardKey.controlRight ||
        (isMac && (k == LogicalKeyboardKey.metaLeft || k == LogicalKeyboardKey.metaRight))) {
      _refreshLink();
    }
    return false;
  }

  /// 경로 종류를 잠깐 기억한다. 디스크는 비동기로 본다(네트워크 드라이브에서 UI가 멈추지 않게).
  final _paths = TerminalPathCache();

  /// 마지막으로 경로를 찾아 본 칸. 같은 칸 안에서 움직이면 다시 찾지 않는다.
  ({int x, int y})? _hoverCell;

  /// [global] 자리의 칸. 터미널 밖이면 null.
  ({int x, int y})? _cellAt(Offset global) {
    final view = _viewKey.currentState;
    if (view == null) return null;
    final rt = view.renderTerminal;
    final local = rt.globalToLocal(global);
    if (!(Offset.zero & rt.size).contains(local)) return null;
    final c = rt.getCellOffset(local);
    return (x: c.x, y: c.y);
  }

  /// 한 줄의 글자와 칸 ↔ 글자 위치. 넓은 글자(한글)의 둘째 칸은 앞 글자와 같은 위치다.
  ({String text, List<int> cellOfIndex, List<int> indexOfCell}) _rowText(BufferLine line) {
    final text = StringBuffer();
    final cellOfIndex = <int>[];
    final indexOfCell = List<int>.filled(line.length, 0);
    for (var i = 0; i < line.length; i++) {
      if (line.getWidth(i) == 0 && i > 0 && line.getWidth(i - 1) == 2) {
        indexOfCell[i] = indexOfCell[i - 1];
        continue;
      }
      final code = line.getCodePoint(i);
      final ch = code == 0 ? ' ' : String.fromCharCode(code);
      indexOfCell[i] = text.length;
      text.write(ch);
      for (var u = 0; u < ch.length; u++) {
        cellOfIndex.add(i);
      }
    }
    return (text: text.toString(), cellOfIndex: cellOfIndex, indexOfCell: indexOfCell);
  }

  /// [cell] 글자의 경로 후보들(절대 경로, 긴 것부터, 디스크는 보지 않는다)과 그 칸. 나뉜 줄은 이어 본다.
  List<(String, List<_LinkCells>)> _candidatesAt(({int x, int y}) cell) {
    final lines = _terminal.buffer.lines;
    if (cell.y < 0 || cell.y >= lines.length || cell.x >= lines[cell.y].length) return const [];
    final rows = <int, ({String text, List<int> cellOfIndex, List<int> indexOfCell})>{};
    ({String text, List<int> cellOfIndex, List<int> indexOfCell})? row(int y) =>
        y < 0 || y >= lines.length ? null : rows[y] ??= _rowText(lines[y]);
    final found = pathCandidatesAt(
      row: cell.y,
      index: row(cell.y)!.indexOfCell[cell.x],
      cols: lines[cell.y].length,
      rowText: (y) => row(y)?.text,
      isWrapped: (y) => lines[y].isWrapped,
    );
    return [
      for (final f in found)
        if (terminalUrlOf(f.path) ?? terminalAbsolutePath(f.path, widget.workspace) case final path?)
          (
            path,
            [
              for (final q in f.parts)
                () {
                  final last = row(q.row)!.cellOfIndex[q.end - 1];
                  return (
                    y: q.row,
                    x1: row(q.row)!.cellOfIndex[q.start],
                    x2: last + (lines[q.row].getWidth(last) == 2 ? 2 : 1),
                  );
                }(),
            ],
          ),
    ];
  }

  /// [force]가 아니면 같은 칸에서는 다시 찾지 않는다. 모르는 경로는 디스크를 비동기로 보고 끝나면 다시 부른다.
  void _refreshLink({bool force = false}) {
    if (!mounted) return;
    final at = _hoverAt;
    final cell = at != null && _ctrl ? _cellAt(at) : null;
    if (cell == null) {
      _hoverCell = null;
      _clearLink();
      return;
    }
    if (!force && cell == _hoverCell) return;
    _hoverCell = cell;
    for (final (path, cells) in _candidatesAt(cell)) {
      final isUrl = terminalUrlOf(path) != null;
      final type = isUrl ? null : _paths.known(path);
      if (!isUrl && type == null) {
        unawaited(
          _paths.lookup(path).then((_) {
            if (mounted && _hoverCell == cell) _refreshLink(force: true);
          }),
        );
        if (!listEquals(cells, _linkCells)) _clearLink();
        return;
      }
      if (!isUrl && terminalPathOf(path, type!) == null) continue;
      if (listEquals(cells, _linkCells)) return;
      _clearLink(rebuild: false);
      for (final q in cells) {
        _underlines.add(
          _controller.underline(
            p1: _terminal.buffer.createAnchor(q.x1, q.y),
            p2: _terminal.buffer.createAnchor(q.x2, q.y),
            color: context.pal.accent,
          ),
        );
      }
      setState(() => _linkCells = cells);
      return;
    }
    _clearLink();
  }

  void _clearLink({bool rebuild = true}) {
    if (_underlines.isEmpty && _linkCells == null) return;
    for (final u in _underlines) {
      u.dispose();
    }
    _underlines.clear();
    if (rebuild && mounted) {
      setState(() => _linkCells = null);
    } else {
      _linkCells = null;
    }
  }

  /// 후보 가운데 처음으로 있는 경로를 연다. 주소는 기본 브라우저로.
  Future<void> _openFirst(List<(String, List<_LinkCells>)> found) async {
    for (final (path, _) in found) {
      if (terminalUrlOf(path) case final url?) {
        urlLauncher(url);
        return;
      }
      if (terminalPathOf(path, await _paths.lookup(path)) case final target?) {
        explorerLauncher(explorerArgs(target));
        return;
      }
    }
  }

  void _onPointerUp(PointerUpEvent e) {
    final down = _downAt;
    _downAt = null;
    if (down == null || !_ctrl || (e.position - down).distance > _clickSlop) return;
    final cell = _cellAt(e.position);
    if (cell != null) unawaited(_openFirst(_candidatesAt(cell)));
  }

  void _startDrag(PointerDownEvent e) {
    if (widget.agent == Agent.codex && !widget.readOnly && e.buttons == kPrimaryButton) {
      // Shift를 먼저 놓아도 누름 없이 이동만 Codex에 전송되지 않게 한다.
      if (HardwareKeyboard.instance.isShiftPressed) {
        _controller.setSuspendPointerInput(true);
      } else if (_terminal.mouseMode != MouseMode.none) {
        // Codex가 대화를 선택하는 동안에는 로컬 선택과 자동 스크롤을 시작하지 않는다.
        return;
      }
    }
    _drag.down(e);
  }

  void _endDrag() {
    _drag.reset();
    if (!widget.readOnly && _controller.suspendedPointerInputs) _controller.setSuspendPointerInput(false);
  }

  // 감싼 스크롤 동작은 바깥 설정이 바뀔 때만 새로 만든다. 빌드마다 새로 만들면 ScrollConfiguration이
  // 바뀐 것으로 알려 Scrollable이 스크롤 위치 객체를 매번 다시 만든다.
  ScrollBehavior? _scrollOuter;
  ScrollBehavior? _scrollInner;

  ScrollBehavior _scrollBehavior(BuildContext context) {
    final outer = ScrollConfiguration.of(context);
    if (!identical(outer, _scrollOuter) || _scrollInner == null) {
      _scrollOuter = outer;
      _scrollInner = outer.copyWith(physics: _CtrlWheelPhysics(parent: outer.getScrollPhysics(context)));
    }
    return _scrollInner!;
  }

  /// Ctrl+휠: 위로 한 칸이면 1 키우고 아래로면 1 줄인다. 칸 수 변경은 [_reportSize]가 모아 보낸다.
  void _onWheel(PointerSignalEvent e, ThemeController? fonts) {
    if (fonts == null || e is! PointerScrollEvent || e.scrollDelta.dy == 0) return;
    if (!HardwareKeyboard.instance.isControlPressed) return;
    final step = e.scrollDelta.dy < 0 ? 1 : -1;
    GestureBinding.instance.pointerSignalResolver.register(e, (_) {
      unawaited(fonts.setTerminalFontSize(fonts.terminalFontSize + step));
    });
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final fonts = TerminalFontScope.maybeOf(context);
    // 스크롤백 설정이 바뀌면 지금 터미널(숨은 탭 포함)에 그 자리에서 맞춘다. 같으면 아무것도 하지 않는다.
    _terminal.scrollback = fonts?.terminalScrollback ?? terminalScrollbackDefault;
    const inset = _inset;
    final fontSize = (fonts?.terminalFontSize ?? terminalFontDefault).toDouble();
    return LayoutBuilder(
      builder: (context, _) {
        // 레이아웃이 끝나면 크기를 서버 PTY에 맞춰 둔다 (fit이 크기를 바꾸지 않았어도).
        // 한 프레임에 여러 번 빌드돼도 콜백은 하나만 건다 (DESIGN.md M6.7).
        if (!_afterLayoutScheduled) {
          _afterLayoutScheduled = true;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            _afterLayoutScheduled = false;
            _reportSize();
            _reportSlack();
            if (_composing != null) _updateImeRect();
          });
        }
        return MouseRegion(
          onExit: (_) {
            _hoverAt = null;
            _hoverCell = null;
            _clearLink();
          },
          child: Listener(
            // 터미널을 누르면 확실히 포커스를 잡는다. 제스처 경쟁에 끼지 않아 선택·드래그는 그대로다.
            onPointerDown: (e) {
              _downAt = e.buttons == kPrimaryButton ? e.position : null;
              if (!widget.readOnly && e.buttons == kPrimaryButton) _takeFocus();
              _startDrag(e);
            },
            onPointerMove: _drag.move,
            onPointerUp: (e) {
              _endDrag();
              _onPointerUp(e);
            },
            onPointerCancel: (_) => _endDrag(),
            onPointerSignal: (e) => _onWheel(e, fonts),
            onPointerHover: (e) {
              _hoverAt = e.position;
              _refreshLink();
            },
            child: Stack(
              fit: StackFit.passthrough,
              children: [
                RepaintBoundary(
                  child: ScrollConfiguration(
                    behavior: _scrollBehavior(context),
                    // 탭 전환 진단만: 전환 프레임의 터미널 레이아웃·그리기 시간.
                    child: DiagTimedBox(child: TerminalView(
                      _viewParked ? _parked : _terminal,
                      key: _viewKey,
                      controller: _controller,
                      scrollController: _scroll,
                      focusNode: _focus,
                      theme: p.terminal,
                      // 글자·선택 영역은 그대로 두고 기본 바탕만 비춘다.
                      backgroundOpacity: fonts?.terminalOpacity(p.terminalOpacity) ?? p.terminalOpacity,
                      textStyle: TerminalStyle(
                        fontSize: fontSize,
                        height: fonts?.spacing.height ?? LineSpacing.normal.height,
                        fontFamily: F.mono,
                        fontFamilyFallback: [...F.monoFallback, 'Segoe UI Emoji'],
                      ),
                      padding: inset,
                      readOnly: widget.readOnly,
                      // 내장 텍스트 입력은 끈다. 글자 키는 키 이벤트의 character로, IME는 위 TextInputClient로 받는다.
                      hardwareKeyboardOnly: true,
                      onKeyEvent: _onKeyEvent,
                      keyboardAppearance: p.brightness,
                      cursorType: _cursorType,
                      // 프로그램이 깜박임을 요청해도 깜박이지 않는다. 깜박일 때마다 터미널을 다시 그린다.
                      cursorBlink: false,
                      shortcuts: terminalShortcuts,
                      onCopy: _copySelection,
                      // 마우스 추적 중인 Codex가 대화 선택과 자동 스크롤을 맡는다. Shift는 터미널에서 선택한다.
                      dragOverridesMouseReporting: widget.agent != Agent.codex,
                      shiftOverridesMouseReporting: widget.agent == Agent.codex,
                      mouseCursor: _linkCells == null ? SystemMouseCursors.text : SystemMouseCursors.click,
                    )),
                  ),
                ),
                if (_composing != null)
                  Positioned.fill(
                    left: inset.left,
                    top: inset.top,
                    right: inset.right,
                    bottom: inset.bottom,
                    child: IgnorePointer(
                      child: CustomPaint(
                        painter: _ImePainter(
                          repaint: Listenable.merge([_imeRevision, _scroll]),
                          text: () => _composing,
                          caret: () {
                            final view = _viewKey.currentState;
                            return view == null || !view.mounted ? null : _imeRect(view);
                          },
                          style: TextStyle(
                            fontFamily: F.mono,
                            fontFamilyFallback: F.monoFallback,
                            fontSize: fontSize,
                            height: fonts?.spacing.height ?? LineSpacing.normal.height,
                            color: p.terminal.foreground,
                            backgroundColor: p.terminal.background,
                            decoration: TextDecoration.underline,
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// 탭 전환 프레임에서 터미널(TerminalView) 레이아웃·그리기 시간을 진단에 더한다. 전환 중이 아니면 재지 않는다.
/// 전환마다 그리기 객체가 새로 붙으므로 첫 그리기는 이 상자의 paint 안에서 일어난다.
class DiagTimedBox extends SingleChildRenderObjectWidget {
  const DiagTimedBox({super.key, super.child});

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderDiagTimed();
}

class _RenderDiagTimed extends RenderProxyBox {
  @override
  void performLayout() {
    if (diag.switching == null) return super.performLayout();
    final t = Stopwatch()..start();
    super.performLayout();
    diag.switchWork(layoutUs: t.elapsedMicroseconds);
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (diag.switching == null) return super.paint(context, offset);
    final t = Stopwatch()..start();
    super.paint(context, offset);
    diag.switchWork(paintUs: t.elapsedMicroseconds);
  }
}

class _ImePainter extends CustomPainter {
  _ImePainter({required super.repaint, required this.text, required this.caret, required this.style});

  final String? Function() text;
  final Rect? Function() caret;
  final TextStyle style;

  @override
  void paint(Canvas canvas, Size size) {
    final value = text();
    if (value == null) return;
    final rect = caret();
    if (rect == null) return;
    final line = TextPainter(
      text: TextSpan(text: value, style: style),
      textDirection: TextDirection.ltr,
    )..layout();
    final left = rect.left.clamp(0.0, (size.width - line.width).clamp(0.0, size.width));
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    line.paint(canvas, Offset(left, rect.top));
    canvas.restore();
    line.dispose();
  }

  @override
  bool shouldRepaint(_ImePainter oldDelegate) => true;
}

/// 밑줄 친 경로의 한 줄 몫.
typedef _LinkCells = ({int y, int x1, int x2});
