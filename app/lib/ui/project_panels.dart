// 프로젝트 메모리/Git 패널 (DESIGN.md 8.1 "M5.5 메모리/Git 패널", 웹 ProjectPanel/MemoryPanel/GitPanel).
//
// 창 오른쪽에서 밀려 나오는 시트다. 프로젝트 클릭(필터)으로는 열지 않고 [showProjectPanels]를 부르는
// 명시적 동작(사이드바 [⋯] 메뉴의 "메모리/Git 보기")으로만 연다.

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../api/client.dart';
import '../api/project_types.dart';
import '../api/types.dart';
import '../i18n/ko.dart';
import '../state/board_controller.dart';
import '../state/memory_editor.dart';
import '../state/memory_revisions.dart';
import '../theme/tokens.dart';
import 'common.dart';

enum ProjectPanelTab { memory, git }

/// 패널이 쓰는 REST. 테스트에서 바꿔 끼운다.
abstract interface class ProjectSource {
  Future<MemoryListing> memory(String projectId);
  Future<MemorySaved> saveMemory(String projectId, {required String path, required String content, required String? baseHash});
  Future<GitSummary> git(String projectId);
}

/// 연결되어 있지 않을 때. 화면에는 [Ko.notConnected]로 보인다 ([describeApiError]).
class _NotConnected implements Exception {
  const _NotConnected();
}

/// [BoardController]의 지금 연결로 부른다. 연결이 없으면 실패한다.
class ControllerProjectSource implements ProjectSource {
  ControllerProjectSource(this.controller);
  final BoardController controller;

  PitwallApi get _api => controller.api ?? (throw const _NotConnected());

  @override
  Future<MemoryListing> memory(String projectId) async => _api.memory(projectId);

  @override
  Future<MemorySaved> saveMemory(String projectId, {required String path, required String content, required String? baseHash}) async =>
      _api.saveMemory(projectId, path: path, content: content, baseHash: baseHash);

  @override
  Future<GitSummary> git(String projectId) async => _api.git(projectId);
}

/// 프로젝트의 메모리/Git 패널을 연다. 사이드바 [⋯] 메뉴 "메모리/Git 보기"가 부른다.
/// 시트가 닫히면 끝난다. 열린 프로젝트가 목록에서 사라지면(등록 해제) 함께 닫힌다.
Future<void> showProjectPanels(
  BuildContext context,
  BoardController controller,
  ProjectSummary project, {
  ProjectPanelTab initialTab = ProjectPanelTab.memory,
}) => showProjectPanelSheet(
  context,
  project: project,
  source: ControllerProjectSource(controller),
  revisions: controller.memory,
  watch: controller,
  exists: () => controller.board.projects.any((p) => p.id == project.id),
  initialTab: initialTab,
);

/// [showProjectPanels]의 바탕. 데이터 출처를 직접 준다 (테스트).
Future<void> showProjectPanelSheet(
  BuildContext context, {
  required ProjectSummary project,
  required ProjectSource source,
  required MemoryRevisions revisions,
  Listenable? watch,
  bool Function()? exists,
  ProjectPanelTab initialTab = ProjectPanelTab.memory,
}) {
  final p = context.pal;
  return showGeneralDialog<void>(
    context: context,
    barrierDismissible: true,
    barrierLabel: Ko.panelClose,
    barrierColor: p.brightness == Brightness.dark ? const Color(0x73000000) : const Color(0x290B0C0D),
    transitionDuration: const Duration(milliseconds: 220),
    pageBuilder: (context, _, _) => ProjectPanelSheet(
      project: project,
      source: source,
      revisions: revisions,
      watch: watch,
      exists: exists,
      initialTab: initialTab,
    ),
    transitionBuilder: (context, animation, _, child) => SlideTransition(
      position: Tween(begin: const Offset(1, 0), end: Offset.zero).animate(
        CurvedAnimation(parent: animation, curve: Curves.easeOutCubic, reverseCurve: Curves.easeInCubic),
      ),
      child: child,
    ),
  );
}

/// 확인창: [취소] / [버리기]. 버리기면 true.
Future<bool> _confirmDiscard(BuildContext context, String message) async {
  final p = context.pal;
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      backgroundColor: p.surface,
      surfaceTintColor: const Color(0x00000000),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(R.lg), side: BorderSide(color: p.line)),
      title: Text(Ko.memoryDiscardTitle, style: F.text(size: 15, weight: 590, color: p.fg)),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Text(message, style: F.text(size: 13, color: p.fg2, height: 1.5)),
      ),
      actions: [
        PwButton(label: Ko.permCancel, kind: ButtonKind.secondary, onPressed: () => Navigator.of(ctx).pop(false)),
        PwButton(label: Ko.memoryDiscard, kind: ButtonKind.danger, onPressed: () => Navigator.of(ctx).pop(true)),
      ],
    ),
  );
  return ok == true;
}

/// 오른쪽 시트: 머리(이름·경로·[닫기]), [메모리] [Git] 탭.
class ProjectPanelSheet extends StatefulWidget {
  const ProjectPanelSheet({
    super.key,
    required this.project,
    required this.source,
    required this.revisions,
    this.watch,
    this.exists,
    this.initialTab = ProjectPanelTab.memory,
  });
  final ProjectSummary project;
  final ProjectSource source;
  final MemoryRevisions revisions;

  /// 바뀔 때마다 [exists]를 다시 본다 (프로젝트 목록).
  final Listenable? watch;
  final bool Function()? exists;
  final ProjectPanelTab initialTab;

  /// 창 폭에 맞춘 시트 폭: 창의 55%, 420~640.
  static double widthFor(double window) => (window * 0.55).clamp(420.0, 640.0).clamp(0.0, window);

  @override
  State<ProjectPanelSheet> createState() => _ProjectPanelSheetState();
}

class _ProjectPanelSheetState extends State<ProjectPanelSheet> {
  late final MemoryEditor _memory;
  late ProjectPanelTab _tab = widget.initialTab;
  late bool _gitOpened = widget.initialTab == ProjectPanelTab.git;
  late int _revision;
  bool _closed = false;

  String get _id => widget.project.id;

  @override
  void initState() {
    super.initState();
    _memory = MemoryEditor(
      load: () => widget.source.memory(_id),
      save: (path, content, base) => widget.source.saveMemory(_id, path: path, content: content, baseHash: base),
    );
    _revision = widget.revisions.of(_id);
    widget.revisions.addListener(_onRevision);
    widget.watch?.addListener(_onWatch);
    unawaited(_memory.reload());
  }

  @override
  void dispose() {
    widget.revisions.removeListener(_onRevision);
    widget.watch?.removeListener(_onWatch);
    _memory.dispose();
    super.dispose();
  }

  void _onRevision() {
    final r = widget.revisions.of(_id);
    if (r == _revision) return;
    _revision = r;
    unawaited(_memory.reload());
  }

  void _onWatch() {
    final exists = widget.exists;
    if (_closed || !mounted || exists == null || exists()) return;
    // 등록 해제된 프로젝트: 저장할 곳이 없으므로 묻지 않고 닫는다.
    _closed = true;
    final route = ModalRoute.of(context);
    final nav = Navigator.of(context);
    if (route == null) return;
    if (route.isCurrent) {
      nav.pop();
    } else {
      nav.removeRoute(route);
    }
  }

  Future<void> _onPopBlocked() async {
    if (!await _confirmDiscard(context, Ko.memoryCloseConfirm) || !mounted || _closed) return;
    _closed = true;
    Navigator.of(context).pop();
  }

  void _select(ProjectPanelTab t) => setState(() {
    _tab = t;
    if (t == ProjectPanelTab.git) _gitOpened = true;
  });

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final width = ProjectPanelSheet.widthFor(MediaQuery.sizeOf(context).width);
    final project = widget.project;
    return ListenableBuilder(
      listenable: _memory,
      builder: (context, child) => PopScope(
        canPop: !_memory.dirty,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) unawaited(_onPopBlocked());
        },
        child: child!,
      ),
      child: Align(
        alignment: Alignment.centerRight,
        child: SizedBox(
          width: width,
          height: double.infinity,
          child: Semantics(
            container: true,
            explicitChildNodes: true,
            label: Ko.panelTitle(project.name),
            child: Material(
              color: p.panel,
              child: DecoratedBox(
                decoration: BoxDecoration(border: Border(left: BorderSide(color: p.line))),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _Header(project: project, onClose: () => Navigator.of(context).maybePop()),
                    _Tabs(selected: _tab, onSelect: _select),
                    Expanded(
                      child: IndexedStack(
                        index: _tab.index,
                        children: [
                          // 탭을 오가도 편집 중인 메모리가 사라지지 않게 둘 다 둔다.
                          _MemoryTab(editor: _memory),
                          _gitOpened ? _GitTab(source: widget.source, projectId: _id) : const SizedBox.shrink(),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({required this.project, required this.onClose});
  final ProjectSummary project;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Container(
      padding: const EdgeInsets.fromLTRB(S.s3, 12, S.s2 + 4, 12),
      decoration: BoxDecoration(border: Border(bottom: BorderSide(color: p.line))),
      child: Row(
        children: [
          Container(
            width: 30,
            height: 30,
            decoration: BoxDecoration(
              color: p.accent.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(R.sm),
            ),
            child: Icon(Icons.folder_outlined, size: 16, color: p.accent),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(project.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: F.text(size: 15, weight: 590, color: p.fg)),
                const SizedBox(height: 2),
                Tooltip(
                  message: project.path,
                  waitDuration: const Duration(milliseconds: 500),
                  child: Text(project.path, maxLines: 1, overflow: TextOverflow.ellipsis, style: F.code(size: 11, color: p.muted)),
                ),
              ],
            ),
          ),
          const SizedBox(width: S.s2),
          PwIconButton(icon: Icons.close, tooltip: Ko.panelClose, onPressed: onClose),
        ],
      ),
    );
  }
}

class _Tabs extends StatelessWidget {
  const _Tabs({required this.selected, required this.onSelect});
  final ProjectPanelTab selected;
  final ValueChanged<ProjectPanelTab> onSelect;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    Widget tab(ProjectPanelTab t, IconData icon, String label) {
      final on = t == selected;
      return Semantics(
        selected: on,
        button: true,
        label: label,
        excludeSemantics: true,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => onSelect(t),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              decoration: BoxDecoration(
                border: Border(bottom: BorderSide(color: on ? p.accent : const Color(0x00000000), width: 2)),
              ),
              child: Row(
                children: [
                  Icon(icon, size: 14, color: on ? p.accent : p.faint),
                  const SizedBox(width: 6),
                  Text(label, style: F.text(size: 13, weight: on ? 590 : 400, color: on ? p.fg : p.muted)),
                ],
              ),
            ),
          ),
        ),
      );
    }

    return Container(
      height: 40,
      padding: const EdgeInsets.symmetric(horizontal: S.s1),
      decoration: BoxDecoration(border: Border(bottom: BorderSide(color: p.line))),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          tab(ProjectPanelTab.memory, Icons.description_outlined, Ko.panelMemory),
          tab(ProjectPanelTab.git, Icons.call_split, Ko.panelGit),
        ],
      ),
    );
  }
}

/// 불러오는 중 표시.
class _Loading extends StatelessWidget {
  const _Loading(this.label);
  final String label;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Center(
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2, color: p.accent)),
          const SizedBox(width: S.s2),
          Text(label, style: F.text(size: 13, color: p.muted)),
        ],
      ),
    );
  }
}

/// 패널 안의 오류 줄 (빨강, 서버 문구 그대로).
class _InlineError extends StatelessWidget {
  const _InlineError(this.message);
  final String message;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: S.s2),
      decoration: BoxDecoration(
        color: p.badBg,
        borderRadius: BorderRadius.circular(R.md),
        border: Border.all(color: p.bad.withValues(alpha: 0.35)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(padding: const EdgeInsets.only(top: 1), child: Icon(Icons.error_outline, size: 15, color: p.bad)),
          const SizedBox(width: S.s2),
          Expanded(child: SelectableText(message, style: F.text(size: 12.5, color: p.bad, height: 1.45))),
        ],
      ),
    );
  }
}

// ---- 메모리 탭 ----

class _MemoryTab extends StatefulWidget {
  const _MemoryTab({required this.editor});
  final MemoryEditor editor;

  @override
  State<_MemoryTab> createState() => _MemoryTabState();
}

class _MemoryTabState extends State<_MemoryTab> {
  final _text = TextEditingController();
  final _focus = FocusNode(debugLabel: 'memory-editor');

  MemoryEditor get _e => widget.editor;

  @override
  void initState() {
    super.initState();
    _e.addListener(_sync);
    _sync();
  }

  @override
  void dispose() {
    _e.removeListener(_sync);
    _text.dispose();
    _focus.dispose();
    super.dispose();
  }

  /// 편집 칸을 편집 상태에 맞춘다. 사용자가 친 글자는 이미 같아서 건드리지 않는다.
  void _sync() {
    final want = _e.text;
    if (_text.text == want) return;
    final offset = _text.selection.baseOffset.clamp(0, want.length);
    _text.value = TextEditingValue(text: want, selection: TextSelection.collapsed(offset: offset));
  }

  Future<void> _choose(String path) async {
    final edit = _e.edit;
    if (edit != null && _e.needsDiscardConfirm(path)) {
      if (!await _confirmDiscard(context, Ko.memoryDiscardConfirm(edit.path)) || !mounted) return;
    }
    _e.choose(path);
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _e,
      builder: (context, _) {
        final listing = _e.listing;
        final err = _e.loadError;
        if (listing == null) {
          if (err == null) return const _Loading(Ko.memoryLoading);
          return Padding(
            padding: const EdgeInsets.all(S.s3),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _InlineError(Ko.memoryLoadFailed(err)),
                const SizedBox(height: 12),
                PwButton(label: Ko.retry, icon: Icons.refresh, kind: ButtonKind.secondary, onPressed: _e.reload),
              ],
            ),
          );
        }
        if (listing.files.isEmpty) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (err != null) Padding(padding: const EdgeInsets.all(S.s3), child: _InlineError(Ko.memoryLoadFailed(err))),
              const Expanded(
                child: EmptyState(icon: Icons.description_outlined, title: Ko.memoryEmptyTitle, lines: [Ko.memoryEmpty]),
              ),
              if (listing.skipped.isNotEmpty)
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 180),
                  child: ListView(
                    padding: const EdgeInsets.all(S.s2),
                    children: _skippedRows(context, listing.skipped),
                  ),
                ),
            ],
          );
        }
        return LayoutBuilder(
          builder: (context, box) {
            final p = context.pal;
            final wide = box.maxWidth >= 560;
            final files = _FileList(
              editor: _e,
              onChoose: _choose,
              skipped: _skippedRows(context, listing.skipped),
            );
            final pane = _EditorPane(editor: _e, text: _text, focus: _focus);
            if (wide) {
              return Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(width: 212, child: files),
                  Container(width: 1, color: p.line),
                  Expanded(child: pane),
                ],
              );
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ConstrainedBox(constraints: BoxConstraints(maxHeight: (box.maxHeight * 0.3).clamp(88.0, 160.0)), child: files),
                Container(height: 1, color: p.line),
                Expanded(child: pane),
              ],
            );
          },
        );
      },
    );
  }

  List<Widget> _skippedRows(BuildContext context, List<MemorySkipped> skipped) {
    if (skipped.isEmpty) return const [];
    final p = context.pal;
    return [
      const Padding(
        padding: EdgeInsets.fromLTRB(S.s2, S.s3, S.s2, S.s1 + 2),
        child: Label(Ko.memorySkipped, upper: true),
      ),
      for (final s in skipped)
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: S.s2, vertical: 3),
          child: Row(
            children: [
              Icon(Icons.block, size: 13, color: p.faint),
              const SizedBox(width: S.s2),
              Expanded(
                child: Text(s.path, maxLines: 1, overflow: TextOverflow.ellipsis, style: F.code(size: 11.5, color: p.muted)),
              ),
              const SizedBox(width: S.s1 + 2),
              Text(
                switch (s.reason) {
                  'binary' => Ko.memorySkipBinary,
                  'too_large' => Ko.memorySkipTooLarge,
                  final other => other,
                },
                style: F.text(size: 11, color: p.muted),
              ),
            ],
          ),
        ),
    ];
  }
}

class _FileList extends StatelessWidget {
  const _FileList({required this.editor, required this.onChoose, required this.skipped});
  final MemoryEditor editor;
  final ValueChanged<String> onChoose;
  final List<Widget> skipped;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final files = editor.listing?.files ?? const <MemoryFile>[];
    final current = editor.current;
    final changed = editor.changed;
    final editingPath = editor.edit?.path;
    return Semantics(
      label: Ko.memoryFiles,
      child: ListView(
        padding: const EdgeInsets.all(S.s2),
        children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(S.s2, S.s1, S.s2, S.s1 + 2),
            child: Label(Ko.memoryFiles, upper: true),
          ),
          for (final f in files)
            Padding(
              key: ValueKey('memory-file-${f.path}'),
              padding: const EdgeInsets.only(bottom: 2),
              child: Semantics(
                selected: f.path == current,
                child: HoverSurface(
                  onTap: () => onChoose(f.path),
                  color: f.path == current ? p.fillHover : const Color(0x00000000),
                  hoverColor: p.fillHover,
                  noBorder: true,
                  radius: R.sm,
                  padding: const EdgeInsets.symmetric(horizontal: S.s2, vertical: 6),
                  child: Row(
                    children: [
                      Icon(
                        Icons.description_outlined,
                        size: 14,
                        color: f.path == current ? p.accent : p.faint,
                      ),
                      const SizedBox(width: S.s2),
                      Expanded(
                        child: Text(
                          f.path,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: F.code(size: 12, weight: f.path == current ? 510 : 400, color: f.path == current ? p.fg : p.fg2),
                        ),
                      ),
                      if (editingPath == f.path) ...[
                        const SizedBox(width: S.s1),
                        Tooltip(
                          message: Ko.memoryUnsaved,
                          child: Container(width: 6, height: 6, decoration: BoxDecoration(color: p.accent, shape: BoxShape.circle)),
                        ),
                      ],
                      if (changed.contains(f.path)) ...[
                        const SizedBox(width: S.s1 + 2),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                          decoration: BoxDecoration(color: p.hotBg, borderRadius: BorderRadius.circular(R.pill)),
                          child: Text(Ko.memoryChanged, style: F.text(size: 10.5, weight: 590, color: p.hot)),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ...skipped,
        ],
      ),
    );
  }
}

class _EditorPane extends StatelessWidget {
  const _EditorPane({required this.editor, required this.text, required this.focus});
  final MemoryEditor editor;
  final TextEditingController text;
  final FocusNode focus;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final e = editor;
    final current = e.current;
    if (current == null || (e.file == null && !e.editing)) return const SizedBox.shrink();
    final conflict = e.showConflict ? e.conflict : null;
    final saveError = e.saveError;
    final fieldBorder = OutlineInputBorder(
      borderRadius: BorderRadius.circular(R.md),
      borderSide: BorderSide(color: p.line),
    );
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyS, control: true): () {
          if (e.canSave) unawaited(e.save());
        },
      },
      child: Padding(
        padding: const EdgeInsets.all(S.s3),
        child: LayoutBuilder(
          builder: (context, box) => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(current, maxLines: 1, overflow: TextOverflow.ellipsis, style: F.code(size: 12, weight: 510, color: p.fg2)),
                  ),
                  if (e.editing) ...[
                    Container(width: 6, height: 6, decoration: BoxDecoration(color: p.accent, shape: BoxShape.circle)),
                    const SizedBox(width: S.s1 + 2),
                    Text(Ko.memoryUnsaved, style: F.text(size: 11.5, weight: 510, color: p.accent)),
                  ],
                ],
              ),
              const SizedBox(height: S.s2),
              Expanded(
                child: Semantics(
                  label: Ko.memoryEditor(current),
                  textField: true,
                  child: TextField(
                    key: const ValueKey('memory-editor'),
                    controller: text,
                    focusNode: focus,
                    expands: true,
                    maxLines: null,
                    keyboardType: TextInputType.multiline,
                    textAlignVertical: TextAlignVertical.top,
                    style: F.code(size: 12.5, color: p.fg).copyWith(height: 1.55),
                    cursorColor: p.accent,
                    onChanged: e.change,
                    decoration: InputDecoration(
                      filled: true,
                      fillColor: p.brightness == Brightness.dark ? p.bg : p.surface,
                      hoverColor: const Color(0x00000000),
                      contentPadding: const EdgeInsets.all(12),
                      enabledBorder: fieldBorder,
                      border: fieldBorder,
                      focusedBorder: fieldBorder.copyWith(borderSide: BorderSide(color: p.accent.withValues(alpha: 0.7))),
                    ),
                  ),
                ),
              ),
              if (conflict != null) ...[
                const SizedBox(height: 12),
                ConstrainedBox(
                  constraints: BoxConstraints(maxHeight: box.maxHeight * 0.45),
                  child: _ConflictBox(editor: e, conflict: conflict),
                ),
              ],
              if (saveError != null) ...[
                const SizedBox(height: 12),
                _InlineError(Ko.memorySaveFailed(saveError)),
              ],
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: Text(Ko.memorySaveHint, maxLines: 1, overflow: TextOverflow.ellipsis, style: F.text(size: 11, color: p.faint)),
                  ),
                  PwButton(
                    label: Ko.memoryRevert,
                    kind: ButtonKind.secondary,
                    onPressed: e.editing && !e.saving ? e.revert : null,
                  ),
                  const SizedBox(width: S.s2),
                  PwButton(
                    label: e.saving ? Ko.memorySaving : Ko.memorySave,
                    onPressed: e.canSave ? () => unawaited(e.save()) : null,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ConflictBox extends StatelessWidget {
  const _ConflictBox({required this.editor, required this.conflict});
  final MemoryEditor editor;
  final MemoryConflict conflict;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final latest = conflict.latest;
    return Container(
      decoration: BoxDecoration(
        color: p.hotBg,
        borderRadius: BorderRadius.circular(R.md),
        border: Border.all(color: p.hot.withValues(alpha: 0.35)),
      ),
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(12),
        child: Semantics(
          liveRegion: true,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(padding: const EdgeInsets.only(top: 1), child: Icon(Icons.warning_amber_rounded, size: 16, color: p.hot)),
                  const SizedBox(width: S.s2),
                  Expanded(
                    child: Text(
                      latest != null ? Ko.memoryConflict : Ko.memoryConflictDeleted,
                      style: F.text(size: 12.5, color: p.fg, height: 1.5),
                    ),
                  ),
                ],
              ),
              if (latest != null) ...[
                const SizedBox(height: S.s2 + 2),
                const Label(Ko.memoryLatest),
                const SizedBox(height: S.s1 + 2),
                Container(
                  constraints: const BoxConstraints(maxHeight: 160),
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: p.brightness == Brightness.dark ? p.bg : p.surface,
                    borderRadius: BorderRadius.circular(R.sm),
                    border: Border.all(color: p.line),
                  ),
                  child: SingleChildScrollView(
                    child: SelectableText(latest.content, style: F.code(size: 12, color: p.fg2).copyWith(height: 1.5)),
                  ),
                ),
              ],
              const SizedBox(height: 12),
              Wrap(
                spacing: S.s2,
                runSpacing: S.s2,
                children: [
                  PwButton(
                    label: Ko.memoryLoadLatest,
                    kind: ButtonKind.secondary,
                    onPressed: editor.saving ? null : editor.loadLatest,
                  ),
                  PwButton(
                    label: Ko.memoryOverwrite,
                    kind: ButtonKind.danger,
                    onPressed: editor.saving ? null : () => unawaited(editor.overwrite()),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ---- Git 탭 ----

class _GitTab extends StatefulWidget {
  const _GitTab({required this.source, required this.projectId});
  final ProjectSource source;
  final String projectId;

  @override
  State<_GitTab> createState() => _GitTabState();
}

class _GitTabState extends State<_GitTab> {
  GitSummary? _summary;
  String? _error;
  bool _loading = false;
  int _seq = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  /// 처음과 [새로고침]. 늦게 온 이전 응답은 버린다.
  Future<void> _load() async {
    final seq = ++_seq;
    setState(() => _loading = true);
    try {
      final s = await widget.source.git(widget.projectId);
      if (!mounted || seq != _seq) return;
      setState(() {
        _summary = s;
        _error = null;
      });
    } on Object catch (e) {
      if (!mounted || seq != _seq) return;
      setState(() => _error = describeApiError(e));
    } finally {
      if (mounted && seq == _seq) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final s = _summary;
    final err = _error;
    if (s == null && err == null) return const _Loading(Ko.gitLoading);
    return ListView(
      padding: const EdgeInsets.all(S.s3),
      children: [
        Row(
          children: [
            const Spacer(),
            PwButton(
              label: _loading ? Ko.gitLoading : Ko.gitRefresh,
              icon: Icons.refresh,
              kind: ButtonKind.secondary,
              onPressed: _loading ? null : () => unawaited(_load()),
            ),
          ],
        ),
        const SizedBox(height: 12),
        if (err != null) ...[_InlineError(Ko.gitFailed(err)), const SizedBox(height: S.s3)],
        if (s != null) ...[
          IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  flex: 3,
                  child: _Stat(
                    label: Ko.gitBranch,
                    icon: Icons.call_split,
                    child: Text(
                      s.branch ?? Ko.gitDetached,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: F.code(size: 14, weight: 510, color: s.branch == null ? p.hot : p.fg),
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  flex: 2,
                  child: _Stat(
                    label: Ko.gitChanged,
                    icon: Icons.edit_note,
                    child: Text('${s.changedFiles}', style: F.text(size: 22, weight: 590, color: p.fg).copyWith(height: 1.1)),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: S.s4),
          _SectionTitle(Ko.gitWorktrees, count: s.worktrees.length),
          const SizedBox(height: S.s2),
          if (s.worktrees.isNotEmpty)
            _Rows(
              children: [
                for (final w in s.worktrees)
                  Row(
                    children: [
                      Icon(Icons.folder_outlined, size: 14, color: p.faint),
                      const SizedBox(width: S.s2),
                      Expanded(
                        child: Tooltip(
                          message: w.path,
                          waitDuration: const Duration(milliseconds: 500),
                          child: Text(w.path, maxLines: 1, overflow: TextOverflow.ellipsis, style: F.code(size: 12, color: p.fg2)),
                        ),
                      ),
                      const SizedBox(width: S.s2),
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 160),
                        child: Text(
                          w.bare ? Ko.gitBare : (w.detached || w.branch == null ? Ko.gitDetached : w.branch!),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: F.code(size: 11.5, color: p.muted),
                        ),
                      ),
                    ],
                  ),
              ],
            ),
          const SizedBox(height: S.s4),
          _SectionTitle(Ko.gitCommits, count: s.recentCommits.length),
          const SizedBox(height: S.s2),
          if (s.recentCommits.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: S.s2),
              child: Text(Ko.gitNoCommits, style: F.text(size: 13, color: p.muted)),
            )
          else
            _Rows(
              children: [
                for (final c in s.recentCommits)
                  Tooltip(
                    message: c.hash,
                    waitDuration: const Duration(milliseconds: 600),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SizedBox(
                          width: 64,
                          child: Text(c.shortHash, maxLines: 1, overflow: TextOverflow.clip, style: F.code(size: 12, color: p.accent)),
                        ),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(c.subject, maxLines: 1, overflow: TextOverflow.ellipsis, style: F.text(size: 13, color: p.fg)),
                              const SizedBox(height: 2),
                              Text(
                                '${c.author} · ${shortCommitDate(c.date)}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: F.text(size: 11, color: p.muted),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
        ],
      ],
    );
  }
}

class _Stat extends StatelessWidget {
  const _Stat({required this.label, required this.icon, required this.child});
  final String label;
  final IconData icon;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: BorderRadius.circular(R.md),
        border: Border.all(color: p.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Row(
            children: [
              Icon(icon, size: 13, color: p.faint),
              const SizedBox(width: 6),
              Label(label),
            ],
          ),
          const SizedBox(height: S.s2),
          child,
        ],
      ),
    );
  }
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.text, {required this.count});
  final String text;
  final int count;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Row(
      children: [
        Label(text, upper: true),
        const SizedBox(width: 6),
        Text('$count', style: F.text(size: 11, color: p.faint)),
      ],
    );
  }
}

/// 테두리 있는 목록 상자. 줄 사이는 옅은 선.
class _Rows extends StatelessWidget {
  const _Rows({required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Container(
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: BorderRadius.circular(R.md),
        border: Border.all(color: p.line),
      ),
      child: Column(
        children: [
          for (var i = 0; i < children.length; i++)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
              decoration: BoxDecoration(
                border: i == 0 ? null : Border(top: BorderSide(color: p.lineSoft)),
              ),
              child: children[i],
            ),
        ],
      ),
    );
  }
}
