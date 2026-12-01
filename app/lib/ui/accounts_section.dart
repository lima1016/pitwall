// 설정 → 연결된 계정 (DESIGN.md M6.5, spec 6장). GitHub(gh) 카드, GitLab·Jira 목록.
// 상태는 이 위젯이 살아 있는 동안만 든다(AccountsController). 열 때 한 번 읽고, 확인은 누를 때만.

import 'package:material_ui/material_ui.dart';

import '../api/accounts_types.dart';
import '../i18n/strings.dart';
import '../state/accounts_controller.dart';
import '../theme/tokens.dart';
import 'account_dialog.dart';
import 'common.dart';
import 'dialog_kit.dart';

class AccountsSection extends StatefulWidget {
  const AccountsSection({super.key, required this.api, this.onChanged});

  /// 서버에 연결되지 않았으면 null.
  final AccountsApi? api;

  /// 계정을 더하거나 지웠을 때 (Jira 버튼·탭을 맞춘다).
  final VoidCallback? onChanged;

  @override
  State<AccountsSection> createState() => _AccountsSectionState();
}

class _AccountsSectionState extends State<AccountsSection> {
  AccountsController? _c;

  @override
  void initState() {
    super.initState();
    _start();
  }

  void _start() {
    final api = widget.api;
    _c = api == null ? null : (AccountsController(api, onChanged: widget.onChanged)..load());
  }

  /// 서버에 다시 붙어 클라이언트가 바뀌면 새로 읽는다.
  @override
  void didUpdateWidget(AccountsSection old) {
    super.didUpdateWidget(old);
    if (!identical(old.api, widget.api)) {
      _c?.dispose();
      _start();
    }
  }

  @override
  void dispose() {
    _c?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = _c;
    if (c == null) return _Muted(L.accNoServer);
    return ListenableBuilder(
      listenable: c,
      builder: (context, _) {
        if (c.loading) return _Muted(L.accChecking);
        if (c.loadFailed) return _Muted(L.accLoadFailed);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _GithubCard(c: c),
            const SizedBox(height: S.s3),
            _ProviderCard(c: c, provider: AccountProvider.gitlab),
            const SizedBox(height: S.s3),
            _ProviderCard(c: c, provider: AccountProvider.jira),
          ],
        );
      },
    );
  }
}

class _Muted extends StatelessWidget {
  const _Muted(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Text(text, style: F.text(size: 13, color: context.pal.muted, height: 1.5));
}

class _Card extends StatelessWidget {
  const _Card({required this.icon, required this.title, required this.hint, required this.children, this.action});
  final IconData icon;
  final String title;
  final String hint;
  final Widget? action;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: p.surface2,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: p.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(icon, size: 20, color: p.fg2),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: F.text(size: 13, weight: 590, color: p.fg)),
                    const SizedBox(height: 2),
                    Text(hint, style: F.text(size: 12, color: p.muted, height: 1.45)),
                  ],
                ),
              ),
              if (action != null) ...[const SizedBox(width: 12), action!],
            ],
          ),
          if (children.isNotEmpty) ...[const SizedBox(height: S.s3), ...children],
        ],
      ),
    );
  }
}

/// 상태 점 + 글자 한 줄.
class _Row extends StatelessWidget {
  const _Row({super.key, required this.ok, required this.title, this.sub, this.warn = false, this.actions = const []});
  final bool? ok;
  final String title;
  final String? sub;
  final bool warn;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final dot = switch (ok) {
      true => p.ok,
      false => p.bad,
      null => p.faint,
    };
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          Container(width: 8, height: 8, decoration: BoxDecoration(color: dot, shape: BoxShape.circle)),
          const SizedBox(width: S.s2),
          if (warn) ...[Icon(Icons.warning_amber_rounded, size: 14, color: p.hot), const SizedBox(width: 4)],
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: F.code(size: 12, color: p.fg), overflow: TextOverflow.ellipsis),
                if (sub != null) Text(sub!, style: F.text(size: 12, color: p.muted, height: 1.4)),
              ],
            ),
          ),
          for (final a in actions) ...[const SizedBox(width: S.s1), a],
        ],
      ),
    );
  }
}

class _GithubCard extends StatelessWidget {
  const _GithubCard({required this.c});
  final AccountsController c;

  @override
  Widget build(BuildContext context) {
    final gh = c.github;
    final recheck = PwButton(
      key: const ValueKey('github-recheck'),
      label: L.accRecheck,
      kind: ButtonKind.secondary,
      onPressed: c.githubBusy ? null : c.recheckGithub,
    );
    final children = <Widget>[
      if (gh == null || c.githubBusy)
        _Row(ok: null, title: L.accChecking)
      else
        switch (gh.state) {
          GithubState.notInstalled => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [_Muted(L.accGhMissing), const SizedBox(height: S.s2), const CommandChip('gh auth login')],
          ),
          GithubState.loggedOut => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [_Muted(L.accGhLoggedOut), const SizedBox(height: S.s2), const CommandChip('gh auth login')],
          ),
          GithubState.hosts => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final h in gh.hosts)
                _Row(ok: h.ok, title: '@${h.login} (${h.host})', sub: h.ok ? null : L.accGhHostError),
              const SizedBox(height: S.s1),
              Text(L.accGhEnterprise, style: F.text(size: 11, color: context.pal.faint)),
            ],
          ),
        },
    ];
    return _Card(icon: Icons.hub_outlined, title: L.settingsGithub, hint: L.accGithubHint, action: recheck, children: children);
  }
}

class _ProviderCard extends StatelessWidget {
  const _ProviderCard({required this.c, required this.provider});
  final AccountsController c;
  final AccountProvider provider;

  Future<void> _remove(BuildContext context, ConnectedAccount a) async {
    final ok = await showConfirm(
      context,
      title: L.accDisconnectTitle(a.title),
      body: L.accDisconnectBody,
      confirmLabel: L.accDisconnect,
      danger: true,
    );
    if (ok) await c.remove(a.id);
  }

  @override
  Widget build(BuildContext context) {
    final gitlab = provider == AccountProvider.gitlab;
    final list = c.accounts.where((a) => a.provider == provider).toList();
    return _Card(
      icon: gitlab ? Icons.merge_type : Icons.task_alt,
      title: gitlab ? L.accGitlab : L.accJira,
      hint: gitlab ? L.accGitlabHint : L.accJiraHint,
      action: PwButton(
        key: ValueKey('account-add-${provider.wire}'),
        label: L.accAdd,
        icon: Icons.add,
        kind: ButtonKind.secondary,
        onPressed: () => showAddAccountDialog(context, c, provider),
      ),
      children: [
        if (list.isEmpty) _Muted(L.accNone),
        for (final a in list)
          _Row(
            key: ValueKey('account-${a.id}'),
            ok: c.busy.contains(a.id) || a.status == null ? null : a.status == AccountCheck.ok,
            warn: a.allowInsecure,
            title: [
              a.title,
              if (a.who != null) a.who!,
              if (a.kind == JiraKind.server) 'Server',
              if (a.kind == JiraKind.cloud) 'Cloud',
            ].join('  ·  '),
            sub: c.busy.contains(a.id)
                ? L.accChecking
                : [
                    if (a.status != null && a.status != AccountCheck.ok) L.accCheckMessage(a.status!),
                    if (a.status == null) L.accNotChecked,
                    if (a.allowInsecure) L.accInsecure,
                  ].join(' · ').ifEmpty(null),
            actions: [
              if (a.status == AccountCheck.unauthorized)
                PwIconButton(
                  icon: Icons.key_outlined,
                  tooltip: L.accReplaceToken,
                  onPressed: () => showReplaceTokenDialog(context, c, a),
                ),
              PwIconButton(
                icon: Icons.refresh,
                tooltip: L.accRecheck,
                onPressed: c.busy.contains(a.id) ? null : () => c.recheck(a.id),
              ),
              PwIconButton(icon: Icons.link_off, tooltip: L.accDisconnect, onPressed: () => _remove(context, a)),
            ],
          ),
      ],
    );
  }
}

extension on String {
  String? ifEmpty(String? other) => isEmpty ? other : this;
}
