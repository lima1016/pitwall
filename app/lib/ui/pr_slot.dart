// 크게 보기 정보 줄 끝의 PR/MR 칸, 초안 창, CI 실패 상자 (DESIGN.md 9장 M6.5-3, 목업 github-pr.html).
// 연결된 GitHub·GitLab의 저장소가 아니면 아무것도 그리지 않는다.

import 'package:material_ui/material_ui.dart';

import '../api/pr_types.dart';
import '../api/types.dart';
import '../i18n/strings.dart';
import '../state/session_pr.dart';
import '../theme/tokens.dart';
import 'common.dart';
import 'dialog_kit.dart';
import 'jira_view.dart' show openInBrowser;

/// 정보 줄 오른쪽 끝. 처음 그리거나 세션이 바뀌면 [PrStore.ensure](1분 안이면 묻지 않는다).
class PrSlot extends StatefulWidget {
  const PrSlot({super.key, required this.session, required this.store});
  final Session session;
  final PrStore store;

  @override
  State<PrSlot> createState() => _PrSlotState();
}

class _PrSlotState extends State<PrSlot> {
  @override
  void initState() {
    super.initState();
    _ensureAfterFrame();
  }

  @override
  void didUpdateWidget(PrSlot old) {
    super.didUpdateWidget(old);
    if (old.session.key != widget.session.key) _ensureAfterFrame();
  }

  /// 빌드 중에는 알림을 보낼 수 없어 프레임이 끝난 뒤 묻는다.
  void _ensureAfterFrame() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.store.ensure(widget.session);
    });
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.store,
      builder: (context, _) {
        final s = widget.session;
        final e = widget.store.entry(s.key);
        final v = e?.value;
        final p = context.pal;
        final refresh = PwIconButton(
          key: const ValueKey('pr-refresh'),
          icon: Icons.refresh,
          tooltip: L.prRefresh,
          onPressed: e?.loading ?? true ? null : () => widget.store.refresh(s),
        );
        if (e?.error != null && v == null) {
          return Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Tooltip(
                message: L.prCheckFailed(e!.error!),
                child: Icon(Icons.error_outline, size: 14, color: p.faint),
              ),
              refresh,
            ],
          );
        }
        if (v == null || v.forge == null) return const SizedBox.shrink();
        final mr = v.forge == Forge.gitlab;
        final pr = v.pr;
        if (pr == null) {
          if (!v.canCreate) return const SizedBox.shrink();
          return Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              PwButton(
                key: const ValueKey('pr-create'),
                label: L.prCreate(mr),
                icon: Icons.call_split,
                kind: ButtonKind.secondary,
                onPressed: () => showPrDraft(context, widget.store, s, v),
              ),
              refresh,
            ],
          );
        }
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _Chip(
              key: const ValueKey('pr-number'),
              text: [
                '${mr ? '!' : '#'}${pr.number}',
                if (pr.draft && pr.state == PrState.open) L.prDraft,
                if (pr.state == PrState.merged) L.prMerged,
                if (pr.state == PrState.closed) L.prClosed,
              ].join(' · '),
              tooltip: pr.title,
              onTap: pr.url.isEmpty ? null : () => openInBrowser(pr.url),
            ),
            if (v.checks case final c? when c.state != CiState.none) ...[
              const SizedBox(width: S.s1),
              _Chip(
                key: const ValueKey('pr-ci'),
                text: switch (c.state) {
                  CiState.pass => L.ciPass,
                  CiState.fail => L.ciFail,
                  _ => L.ciPending,
                },
                color: switch (c.state) {
                  CiState.pass => p.ok,
                  CiState.fail => p.bad,
                  _ => p.run,
                },
                onTap: c.state == CiState.fail
                    ? () => widget.store.openBox(widget.store.boxFor == s.key ? null : s.key)
                    : null,
              ),
            ],
            refresh,
          ],
        );
      },
    );
  }
}

class _Chip extends StatelessWidget {
  const _Chip({super.key, required this.text, this.color, this.tooltip, this.onTap});
  final String text;
  final Color? color;
  final String? tooltip;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final c = color ?? p.fg2;
    final chip = Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(R.sm),
        border: Border.all(color: color == null ? p.line : c),
      ),
      child: Text(text, maxLines: 1, style: F.code(size: 11, color: c)),
    );
    final tappable = onTap == null
        ? chip
        : MouseRegion(cursor: SystemMouseCursors.click, child: GestureDetector(onTap: onTap, child: chip));
    return tooltip == null || tooltip!.isEmpty
        ? tappable
        : Tooltip(message: tooltip!, waitDuration: const Duration(milliseconds: 600), child: tappable);
  }
}

/// 초안 창. 사용자가 [푸시하고 올리기]/[올리기]를 누를 때만 보낸다. 만들었으면 true.
Future<bool> showPrDraft(BuildContext context, PrStore store, Session s, SessionPr v) async {
  final made = await showDialog<bool>(
    context: context,
    builder: (_) => _PrDraftDialog(store: store, session: s, value: v),
  );
  return made ?? false;
}

class _PrDraftDialog extends StatefulWidget {
  const _PrDraftDialog({required this.store, required this.session, required this.value});
  final PrStore store;
  final Session session;
  final SessionPr value;

  @override
  State<_PrDraftDialog> createState() => _PrDraftDialogState();
}

class _PrDraftDialogState extends State<_PrDraftDialog> {
  late final TextEditingController _base;
  late final TextEditingController _title;
  late final TextEditingController _body;
  bool _draft = true;
  bool _sending = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final (title, body) = draftText(widget.value);
    _base = TextEditingController(text: widget.value.base ?? '');
    _title = TextEditingController(text: title);
    _body = TextEditingController(text: body);
  }

  @override
  void dispose() {
    _base.dispose();
    _title.dispose();
    _body.dispose();
    super.dispose();
  }

  bool get _valid => _base.text.trim().isNotEmpty && _title.text.trim().isNotEmpty;

  Future<void> _send() async {
    if (_sending || !_valid) return;
    setState(() {
      _sending = true;
      _error = null;
    });
    final err = await widget.store.create(
      widget.session,
      base: _base.text.trim(),
      title: _title.text.trim(),
      body: _body.text,
      draft: _draft,
    );
    if (!mounted) return;
    if (err == null) {
      Navigator.of(context).pop(true);
      return;
    }
    // 실패해도 다시 보내지 않는다. 사용자가 다시 누를 수 있다.
    setState(() {
      _sending = false;
      _error = err;
    });
  }

  @override
  Widget build(BuildContext context) {
    final v = widget.value;
    final p = context.pal;
    return PwDialog(
      title: L.prDialogTitle(v.forge == Forge.gitlab),
      width: 560,
      onClose: _sending ? null : () => Navigator.of(context).pop(false),
      actions: [
        PwButton(
          label: L.prCancel,
          kind: ButtonKind.secondary,
          onPressed: _sending ? null : () => Navigator.of(context).pop(false),
        ),
        PwButton(
          key: const ValueKey('pr-send'),
          label: v.pushed ? L.prCreateOnly : L.prPushAndCreate,
          onPressed: _sending || !_valid ? null : _send,
        ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Flexible(child: Text(v.branch ?? '', maxLines: 1, overflow: TextOverflow.ellipsis, style: F.code(size: 12, color: p.fg2))),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: S.s2),
                child: Icon(Icons.arrow_forward, size: 14, color: p.faint),
              ),
              SizedBox(
                width: 180,
                child: PwTextField(key: const ValueKey('pr-base'), controller: _base, hint: L.prBase, mono: true, onChanged: (_) => setState(() {})),
              ),
            ],
          ),
          const SizedBox(height: S.s3),
          FieldLabel(L.prTitle),
          PwTextField(key: const ValueKey('pr-title'), controller: _title, onChanged: (_) => setState(() {})),
          const SizedBox(height: S.s3),
          FieldLabel(L.prBody),
          PwTextField(key: const ValueKey('pr-body'), controller: _body, mono: true, minLines: 5, maxLines: 10),
          const SizedBox(height: S.s2),
          Row(
            children: [
              Checkbox(
                key: const ValueKey('pr-draft'),
                value: _draft,
                onChanged: _sending ? null : (x) => setState(() => _draft = x ?? true),
              ),
              Text(L.prAsDraft, style: F.text(size: 12.5, color: p.fg2)),
              const Spacer(),
              Text(L.prCommits(v.ahead, v.pushed), style: F.text(size: 12, color: p.faint)),
            ],
          ),
          if (_error != null) ...[const SizedBox(height: S.s2), InlineError(_error!)],
        ],
      ),
    );
  }
}

/// CI 실패 상자: 정보 줄 위. job 목록(실패 먼저), 고른 실패 job의 로그 끝, [세션에 보내기].
class CiFailBox extends StatefulWidget {
  const CiFailBox({super.key, required this.session, required this.store});
  final Session session;
  final PrStore store;

  @override
  State<CiFailBox> createState() => _CiFailBoxState();
}

class _CiFailBoxState extends State<CiFailBox> {
  String? _job;
  String? _log;
  String? _error;
  bool _loading = false;
  bool _sent = false;

  @override
  void initState() {
    super.initState();
    final first = _jobs.where((j) => j.hasLog).firstOrNull;
    if (first != null) _pick(first);
  }

  List<CiJob> get _jobs => widget.store.entry(widget.session.key)?.value?.checks?.jobs ?? const [];

  Future<void> _pick(CiJob j) async {
    setState(() {
      _job = j.id;
      _log = null;
      _error = null;
      _sent = false;
      _loading = j.hasLog;
    });
    if (!j.hasLog) return;
    try {
      final text = await widget.store.log(widget.session, j.id);
      if (!mounted || _job != j.id) return;
      setState(() {
        _log = text;
        _loading = false;
      });
    } catch (e) {
      if (!mounted || _job != j.id) return;
      setState(() {
        _error = L.ciLogFailed('$e');
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final s = widget.session;
    final pr = widget.store.entry(s.key)?.value?.pr;
    final job = _jobs.where((j) => j.id == _job).firstOrNull;
    final log = _log;
    return Container(
      key: const ValueKey('ci-box'),
      constraints: const BoxConstraints(maxHeight: 320),
      padding: const EdgeInsets.all(S.s3),
      decoration: BoxDecoration(color: p.surface, border: Border(top: BorderSide(color: p.line))),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  pr == null ? '' : '${pr.title}  #${pr.number}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: F.text(size: 12.5, weight: 510, color: p.fg),
                ),
              ),
              if (pr != null && pr.url.isNotEmpty)
                PwIconButton(icon: Icons.open_in_new, tooltip: L.ciOpenBrowser, onPressed: () => openInBrowser(pr.url)),
              PwIconButton(icon: Icons.close, tooltip: L.prCancel, onPressed: () => widget.store.openBox(null)),
            ],
          ),
          const SizedBox(height: S.s2),
          Expanded(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  width: 200,
                  child: ListView(
                    children: [
                      for (final j in _jobs)
                        InkWell(
                          key: ValueKey('ci-job-${j.id}'),
                          onTap: j.hasLog
                              ? () => _pick(j)
                              : (j.url == null ? null : () => openInBrowser(j.url!)),
                          child: Container(
                            color: j.id == _job ? p.fill : null,
                            padding: const EdgeInsets.symmetric(horizontal: S.s2, vertical: 4),
                            child: Row(
                              children: [
                                Icon(switch (j.bucket) {
                                  CiBucket.fail => Icons.close,
                                  CiBucket.pass => Icons.check,
                                  CiBucket.pending => Icons.schedule,
                                  _ => Icons.remove,
                                }, size: 13, color: switch (j.bucket) {
                                  CiBucket.fail => p.bad,
                                  CiBucket.pass => p.ok,
                                  _ => p.faint,
                                }),
                                const SizedBox(width: S.s2),
                                Expanded(child: Text(j.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: F.text(size: 12, color: p.fg2))),
                              ],
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(width: S.s3),
                Expanded(
                  child: Container(
                    padding: const EdgeInsets.all(S.s2),
                    decoration: BoxDecoration(color: p.bg, borderRadius: BorderRadius.circular(R.sm)),
                    child: _loading
                        ? const Center(child: SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)))
                        : _error != null
                        ? InlineError(_error!)
                        : SingleChildScrollView(
                            reverse: true,
                            child: SelectableText(
                              log == null || log.isEmpty ? L.ciNoLog : log,
                              key: const ValueKey('ci-log'),
                              style: F.code(size: 11, color: p.fg2),
                            ),
                          ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: S.s2),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              if (_sent) Text(L.ciSent, style: F.text(size: 12, color: p.faint)),
              const SizedBox(width: S.s2),
              PwButton(
                key: const ValueKey('ci-send'),
                label: L.ciSendToSession,
                icon: Icons.send,
                onPressed: job == null || log == null || log.isEmpty || _sent || !s.isOwned || s.status.isFinished
                    ? null
                    : () async {
                        setState(() => _sent = true);
                        final ok = await widget.store.sendToSession(s, ciFixPrompt(L.ciFixAsk(job.name), log));
                        if (!ok && mounted) setState(() => _sent = false);
                      },
              ),
            ],
          ),
        ],
      ),
    );
  }
}
