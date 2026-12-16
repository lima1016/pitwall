// 파일 시트의 마크다운 보기. 블록·글자 나누기는 state/file_preview.dart.
// 링크는 http·https만 기본 브라우저로 연다(terminal_links.dart의 urlLauncher). 다른 주소는 글자 모양만.

import 'package:flutter/gestures.dart' show TapGestureRecognizer;
import 'package:material_ui/material_ui.dart';

import '../state/file_preview.dart';
import '../theme/tokens.dart';
import 'terminal_links.dart' show terminalUrlOf, urlLauncher;

class MarkdownView extends StatelessWidget {
  const MarkdownView({super.key, required this.blocks});
  final List<MdBlock> blocks;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return SelectionArea(
      child: ListView.builder(
        key: const ValueKey('file-sheet-markdown'),
        padding: const EdgeInsets.fromLTRB(S.s4, S.s3, S.s4, S.s4),
        itemCount: blocks.length,
        itemBuilder: (context, i) => Padding(
          padding: EdgeInsets.only(top: i == 0 ? 0 : _gapBefore(blocks[i], blocks[i - 1])),
          child: _block(blocks[i], p),
        ),
      ),
    );
  }

  static double _gapBefore(MdBlock b, MdBlock prev) => switch (b) {
    MdItem() when prev is MdItem => 3,
    MdHeading() => 16,
    _ => 10,
  };

  Widget _block(MdBlock b, Palette p) {
    final body = F.text(size: 13, color: p.fg2).copyWith(height: 1.55);
    return switch (b) {
      MdHeading(:final level, :final text) => _Inline(
        text,
        style: F
            .title(size: const [20.0, 17.0, 15.0, 14.0, 13.0, 13.0][level - 1], weight: 650, color: p.fg)
            .copyWith(height: 1.3),
      ),
      MdParagraph(:final text) => _Inline(text, style: body),
      MdItem(:final marker, :final text, :final depth) => Padding(
        padding: EdgeInsets.only(left: depth * 18.0),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 22,
              child: Text(marker, style: body.copyWith(color: p.muted)),
            ),
            Expanded(child: _Inline(text, style: body)),
          ],
        ),
      ),
      MdQuote(:final text) => Container(
        padding: const EdgeInsets.only(left: S.s3),
        decoration: BoxDecoration(
          border: Border(left: BorderSide(color: p.lineStrong, width: 3)),
        ),
        child: _Inline(text, style: body.copyWith(color: p.muted)),
      ),
      MdCode(:final text) => Container(
        width: double.infinity,
        padding: const EdgeInsets.all(S.s3),
        decoration: BoxDecoration(
          color: p.surface,
          borderRadius: BorderRadius.circular(R.sm),
          border: Border.all(color: p.line),
        ),
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Text(text, softWrap: false, style: F.code(size: 12.5, color: p.fg2).copyWith(height: 1.5)),
        ),
      ),
      MdRule() => Divider(height: 1, thickness: 1, color: p.line),
    };
  }
}

/// 굵게·기울임·코드·링크가 섞인 한 덩이 글. 링크 누름 인식기는 이 위젯이 만들고 버린다.
class _Inline extends StatefulWidget {
  const _Inline(this.text, {required this.style});
  final String text;
  final TextStyle style;

  @override
  State<_Inline> createState() => _InlineState();
}

class _InlineState extends State<_Inline> {
  List<MdSpan> _spans = const [];
  List<TapGestureRecognizer?> _taps = const [];

  @override
  void initState() {
    super.initState();
    _parse();
  }

  @override
  void didUpdateWidget(_Inline old) {
    super.didUpdateWidget(old);
    if (old.text != widget.text) {
      _drop();
      _parse();
    }
  }

  @override
  void dispose() {
    _drop();
    super.dispose();
  }

  void _parse() {
    _spans = parseInline(widget.text);
    _taps = [
      for (final s in _spans)
        switch (s.link) {
          final url? when terminalUrlOf(url) != null => TapGestureRecognizer()..onTap = () => urlLauncher(url),
          _ => null,
        },
    ];
  }

  void _drop() {
    for (final t in _taps) {
      t?.dispose();
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final base = widget.style;
    return Text.rich(
      TextSpan(
        children: [
          for (var i = 0; i < _spans.length; i++)
            TextSpan(text: _spans[i].text, style: _styleOf(_spans[i], base, p), recognizer: _taps[i]),
        ],
      ),
      style: base,
    );
  }

  static TextStyle _styleOf(MdSpan s, TextStyle base, Palette p) {
    var t = base;
    if (s.code) {
      t = F.code(size: (base.fontSize ?? 13) - 0.5, color: p.fg).copyWith(backgroundColor: p.fill);
    }
    if (s.bold) t = t.copyWith(fontWeight: FontWeight.w700);
    if (s.italic) t = t.copyWith(fontStyle: FontStyle.italic);
    if (s.link != null) t = t.copyWith(color: p.accent, decoration: TextDecoration.underline);
    return t;
  }
}
