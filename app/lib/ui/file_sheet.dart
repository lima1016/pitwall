// 파일 시트: 파일 하나를 읽기 전용으로 보여 준다 (DESIGN.md 8.1 "2026-12-01 오른쪽 패널 파일 탭").
//
// 메모리 시트(ProjectPanelSheet)와 같은 모양으로 창 오른쪽에서 밀려 나온다. 한 번에 한 파일, 열 때마다 서버에서 다시 읽는다.
// 본문은 mono 글꼴, 왼쪽 줄 번호, 줄바꿈 없이 가로 스크롤. 줄 단위로 보이는 것만 그린다.

import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../api/file_types.dart';
import '../api/launch_types.dart' show lastSegment;
import '../i18n/strings.dart';
import '../state/board_controller.dart';
import '../state/file_tree.dart';
import '../state/memory_editor.dart' show describeApiError;
import '../theme/tokens.dart';
import 'common.dart';
import 'files_tab.dart' show CopyPathButton, MentionButton;
import 'project_panels.dart' show ProjectPanelSheet;

const _fontSize = 12.5;
const _lineHeight = 19.0;

/// 파일 시트를 연다. [root]는 서버가 고른 worktree 경로, [path]는 그 기준 상대 경로.
Future<void> showFileSheet(
  BuildContext context, {
  required BoardController controller,
  required String projectId,
  required String root,
  required String path,
}) {
  final p = context.pal;
  return showGeneralDialog<void>(
    context: context,
    barrierDismissible: true,
    barrierLabel: L.panelClose,
    barrierColor: p.brightness == Brightness.dark ? const Color(0x73000000) : const Color(0x290B0C0D),
    transitionDuration: const Duration(milliseconds: 220),
    pageBuilder: (context, _, _) =>
        FileSheet(controller: controller, projectId: projectId, root: root, path: path),
    transitionBuilder: (context, animation, _, child) => SlideTransition(
      position: Tween(begin: const Offset(1, 0), end: Offset.zero).animate(
        CurvedAnimation(parent: animation, curve: Curves.easeOutCubic, reverseCurve: Curves.easeInCubic),
      ),
      child: child,
    ),
  );
}

class FileSheet extends StatefulWidget {
  const FileSheet({
    super.key,
    required this.controller,
    required this.projectId,
    required this.root,
    required this.path,
  });
  final BoardController controller;
  final String projectId;
  final String root;
  final String path;

  @override
  State<FileSheet> createState() => _FileSheetState();
}

class _FileSheetState extends State<FileSheet> {
  FileContent? _file;
  List<String>? _lines;
  String? _error;
  bool _loading = true;

  BoardController get c => widget.controller;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final f = await c.fetchFileContent(widget.projectId, widget.root, widget.path);
      if (!mounted) return;
      setState(() {
        _file = f;
        // 탭은 폭을 셀 수 있게 공백 4칸으로 그린다. 끝의 빈 줄 하나는 줄로 치지 않는다.
        final text = f.content;
        _lines = text == null ? null : _splitLines(text);
        _loading = false;
      });
    } on Object catch (e) {
      if (!mounted) return;
      setState(() {
        _error = L.fileLoadFailed(describeApiError(e));
        _loading = false;
      });
    }
  }

  static List<String> _splitLines(String text) {
    final lines = text.replaceAll('\r\n', '\n').replaceAll('\t', '    ').split('\n');
    if (lines.length > 1 && lines.last.isEmpty) lines.removeLast();
    return lines;
  }

  void _mention() {
    final s = c.focused;
    if (s == null || mentionState(s, widget.root, widget.path) != MentionState.ready) return;
    // 시트를 닫아야 터미널이 키 입력을 받는다.
    Navigator.of(context).maybePop();
    c.insertMention(s, widget.path);
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final width = ProjectPanelSheet.widthFor(MediaQuery.sizeOf(context).width);
    return Align(
      alignment: Alignment.centerRight,
      child: SizedBox(
        key: const ValueKey('file-sheet'),
        width: width,
        height: double.infinity,
        child: Semantics(
          container: true,
          explicitChildNodes: true,
          label: lastSegment(widget.path),
          child: Material(
            color: p.panel,
            child: DecoratedBox(
              decoration: BoxDecoration(border: Border(left: BorderSide(color: p.line))),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [_header(context), Expanded(child: _body(context))],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _header(BuildContext context) {
    final p = context.pal;
    return Container(
      padding: const EdgeInsets.fromLTRB(S.s3, 10, S.s2, 10),
      decoration: BoxDecoration(border: Border(bottom: BorderSide(color: p.line))),
      child: Row(
        children: [
          Icon(Icons.description_outlined, size: 16, color: p.muted),
          const SizedBox(width: S.s2),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  lastSegment(widget.path),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: F.text(size: 14, weight: 590, color: p.fg),
                ),
                const SizedBox(height: 2),
                Tooltip(
                  message: widget.path,
                  waitDuration: const Duration(milliseconds: 600),
                  child: Text(
                    widget.path,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: F.text(size: 11.5, color: p.muted),
                  ),
                ),
              ],
            ),
          ),
          // 활성 칸 세션 상태가 바뀌면 버튼 상태도 바뀐다.
          ListenableBuilder(
            listenable: c.content,
            builder: (context, _) => MentionButton(
              key: const ValueKey('file-sheet-mention'),
              state: mentionState(c.focused, widget.root, widget.path),
              onPressed: _mention,
            ),
          ),
          CopyPathButton(key: const ValueKey('file-sheet-copy'), path: widget.path),
          PwIconButton(
            key: const ValueKey('file-sheet-close'),
            icon: Icons.close,
            tooltip: L.panelClose,
            onPressed: () => Navigator.of(context).maybePop(),
          ),
        ],
      ),
    );
  }

  Widget _body(BuildContext context) {
    final p = context.pal;
    if (_loading) return Center(child: RunSpinner(color: p.muted, size: 14));
    if (_error case final e?) {
      return Padding(
        padding: const EdgeInsets.all(S.s3),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(e, key: const ValueKey('file-sheet-error'), style: F.text(size: 12.5, color: p.bad)),
            const SizedBox(height: S.s2),
            PwButton(
              key: const ValueKey('file-sheet-retry'),
              label: L.retry,
              icon: Icons.refresh,
              kind: ButtonKind.secondary,
              onPressed: _load,
            ),
          ],
        ),
      );
    }
    final lines = _lines;
    if (lines == null) {
      final msg = _file?.skipped == 'too_large' ? L.fileSkippedTooLarge : L.fileSkippedBinary;
      return Padding(
        padding: const EdgeInsets.all(S.s3),
        child: Text(msg, key: const ValueKey('file-sheet-skipped'), style: F.text(size: 12.5, color: p.muted)),
      );
    }
    return _CodeView(lines: lines);
  }
}

/// 줄 번호 + 본문. 가로 스크롤은 본문만, 세로는 줄 단위로 보이는 것만 그린다.
class _CodeView extends StatelessWidget {
  const _CodeView({required this.lines});
  final List<String> lines;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final style = F.code(size: _fontSize, color: p.fg2).copyWith(height: _lineHeight / _fontSize);
    final gutterStyle = style.copyWith(color: p.faint);
    final digits = '${lines.length}'.length;
    final charWidth = _charWidth(style);
    final longest = lines.fold<int>(0, (m, l) => math.max(m, _columns(l)));
    final contentWidth = longest * charWidth + S.s3 * 2;
    return LayoutBuilder(
      builder: (context, box) {
        final gutter = digits * charWidth + S.s3 + S.s2;
        final width = math.max(contentWidth, box.maxWidth - gutter);
        return SelectionArea(
          child: Scrollbar(
            child: SingleChildScrollView(
              key: const ValueKey('file-sheet-hscroll'),
              scrollDirection: Axis.horizontal,
              child: SizedBox(
                width: gutter + width,
                height: box.maxHeight,
                child: ListView.builder(
                  key: const ValueKey('file-sheet-lines'),
                  padding: const EdgeInsets.symmetric(vertical: S.s2),
                  itemExtent: _lineHeight,
                  itemCount: lines.length,
                  itemBuilder: (context, i) => Row(
                    children: [
                      SizedBox(
                        width: gutter,
                        child: SelectionContainer.disabled(
                          child: Padding(
                            padding: const EdgeInsets.only(right: S.s2),
                            child: Text('${i + 1}', textAlign: TextAlign.right, style: gutterStyle),
                          ),
                        ),
                      ),
                      Expanded(child: Text(lines[i], maxLines: 1, softWrap: false, style: style)),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  /// 고정폭 글꼴에서 차지하는 칸 수. 한글·CJK 같은 넓은 글자는 두 칸으로 센다(폭을 넉넉히 잡아 잘리지 않게).
  static int _columns(String line) {
    var n = 0;
    for (final r in line.runes) {
      n += r >= 0x1100 ? 2 : 1;
    }
    return n;
  }

  static double _charWidth(TextStyle style) {
    final tp = TextPainter(text: TextSpan(text: 'M' * 10, style: style), textDirection: TextDirection.ltr)
      ..layout();
    final w = tp.width / 10;
    tp.dispose();
    return w;
  }
}
