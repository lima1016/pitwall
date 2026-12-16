// 파일 시트: 파일 하나를 읽기 전용으로 보여 준다.
//
// 메모리 시트(ProjectPanelSheet)와 같은 모양으로 창 오른쪽에서 밀려 나온다. 한 번에 한 파일, 열 때마다 서버에서 다시 읽는다.
// 본문은 mono 글꼴, 왼쪽 줄 번호, 줄바꿈 없이 가로 스크롤. 줄 단위로 보이는 것만 그린다.
// 그림(png·jpg·gif·webp·bmp)은 `files/raw`로 받아 폭에 맞춰(키우지는 않는다) 보여 준다.
// 마크다운은 [보기]/[원문]을 고른다(처음은 보기).

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../api/client.dart' show ApiException;
import '../api/file_types.dart';
import '../api/launch_types.dart' show lastSegment;
import '../i18n/strings.dart';
import '../state/board_controller.dart';
import '../state/file_preview.dart';
import '../state/file_tree.dart';
import '../state/memory_editor.dart' show describeApiError;
import '../theme/tokens.dart';
import 'common.dart';
import 'files_tab.dart' show CopyPathButton, MentionButton;
import 'markdown_view.dart';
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

  /// 그림 원본과 머리에서 읽은 크기. 못 보여 주면 [_skipNote].
  Uint8List? _image;
  (int, int)? _imageSize;
  String? _skipNote;

  /// 마크다운 블록. 처음 [보기]를 그릴 때 만든다.
  List<MdBlock>? _md;
  bool _source = false;

  bool get _isImage => isImagePath(widget.path);
  bool get _isMarkdown => isMarkdownPath(widget.path);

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
    if (_isImage) return _loadImage();
    try {
      final f = await c.fetchFileContent(widget.projectId, widget.root, widget.path);
      if (!mounted) return;
      setState(() {
        _file = f;
        // 탭은 폭을 셀 수 있게 공백 4칸으로 그린다. 끝의 빈 줄 하나는 줄로 치지 않는다.
        final text = f.content;
        _lines = text == null ? null : _splitLines(text);
        _md = null;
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

  Future<void> _loadImage() async {
    try {
      final bytes = await c.fetchFileRaw(widget.projectId, widget.root, widget.path);
      if (!mounted) return;
      setState(() {
        _image = bytes;
        _imageSize = imageSize(bytes);
        _skipNote = null;
        _loading = false;
      });
    } on Object catch (e) {
      if (!mounted) return;
      // 413: 10 MiB 초과. 415: 앞 바이트가 그림이 아니다. 오류 문구 없는 404: `files/raw`가 없는 옛 서버.
      final note = switch (e) {
        ApiException(statusCode: 413) => L.fileImageTooLarge,
        ApiException(statusCode: 415) || ApiException(statusCode: 404, serverMessage: null) => L.fileSkippedBinary,
        _ => null,
      };
      setState(() {
        _skipNote = note;
        if (note == null) _error = L.fileLoadFailed(describeApiError(e));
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
          Icon(_isImage ? Icons.image_outlined : Icons.description_outlined, size: 16, color: p.muted),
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
                  style: F.title(size: 14, weight: 590, color: p.fg),
                ),
                const SizedBox(height: 2),
                Tooltip(
                  message: widget.path,
                  waitDuration: const Duration(milliseconds: 600),
                  child: Text.rich(
                    TextSpan(
                      text: widget.path,
                      children: [
                        if (_imageMeta case final meta?)
                          TextSpan(text: '  ·  $meta', style: F.text(size: 11.5, color: p.faint)),
                      ],
                    ),
                    key: const ValueKey('file-sheet-path'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: F.text(size: 11.5, color: p.muted),
                  ),
                ),
              ],
            ),
          ),
          if (_isMarkdown && _lines != null) ...[
            Segmented<bool>(
              keyPrefix: 'file-sheet-view',
              value: _source,
              onChanged: (v) => setState(() => _source = v),
              options: [
                SegmentOption(false, L.fileViewRendered, id: 'rendered', icon: Icons.visibility_outlined, iconOnly: true),
                SegmentOption(true, L.fileViewSource, id: 'source', icon: Icons.code, iconOnly: true),
              ],
            ),
            const SizedBox(width: S.s1),
          ],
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
    if (_skipNote case final note?) {
      return Padding(
        padding: const EdgeInsets.all(S.s3),
        child: Text(note, key: const ValueKey('file-sheet-skipped'), style: F.text(size: 12.5, color: p.muted)),
      );
    }
    if (_image case final bytes?) return _ImageView(bytes: bytes, size: _imageSize);
    final lines = _lines;
    if (lines == null) {
      final msg = _file?.skipped == 'too_large' ? L.fileSkippedTooLarge : L.fileSkippedBinary;
      return Padding(
        padding: const EdgeInsets.all(S.s3),
        child: Text(msg, key: const ValueKey('file-sheet-skipped'), style: F.text(size: 12.5, color: p.muted)),
      );
    }
    if (_isMarkdown && !_source) return MarkdownView(blocks: _md ??= parseMarkdown(_file?.content ?? ''));
    return _CodeView(lines: lines);
  }

  /// 헤더의 그림 정보: `가로×세로 · 크기`.
  String? get _imageMeta {
    final bytes = _image;
    if (bytes == null) return null;
    final size = formatBytes(bytes.length);
    return switch (_imageSize) {
      (final w, final h) => '$w×$h · $size',
      null => size,
    };
  }
}

/// 그림 하나. 창보다 크면 폭에 맞춰 줄이고, 작으면 원래 크기. 세로로 길면 스크롤.
class _ImageView extends StatelessWidget {
  const _ImageView({required this.bytes, required this.size});
  final Uint8List bytes;
  final (int, int)? size;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return LayoutBuilder(
      builder: (context, box) {
        final room = math.max(0.0, box.maxWidth - S.s3 * 2);
        final natural = size?.$1.toDouble();
        final width = natural == null ? room : math.min(natural, room);
        return SingleChildScrollView(
          key: const ValueKey('file-sheet-image'),
          padding: const EdgeInsets.all(S.s3),
          child: Align(
            alignment: Alignment.topLeft,
            child: Image.memory(
              bytes,
              width: width,
              fit: BoxFit.fitWidth,
              filterQuality: FilterQuality.medium,
              gaplessPlayback: true,
              errorBuilder: (context, _, _) =>
                  Text(L.fileSkippedBinary, style: F.text(size: 12.5, color: p.muted)),
            ),
          ),
        );
      },
    );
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
