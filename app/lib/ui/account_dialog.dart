// GitLab·Jira 연결 / 토큰 바꾸기 대화상자 (DESIGN.md M6.5, spec 6장).
// 토큰 칸은 가린다. 실패하면 남겨 고쳐 다시 누를 수 있고(orca), 창이 닫히면 함께 사라진다(메모리에만).

import 'package:material_ui/material_ui.dart';

import '../api/accounts_types.dart';
import '../i18n/strings.dart';
import '../state/accounts_controller.dart';
import '../theme/tokens.dart';
import 'common.dart';
import 'dialog_kit.dart';

// 입력한 것을 잃지 않게 바깥을 눌러도 닫히지 않는다. [취소]·×·Esc로 닫는다.
Future<void> showAddAccountDialog(BuildContext context, AccountsController c, AccountProvider provider) =>
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => AddAccountDialog(controller: c, provider: provider),
    );

Future<void> showReplaceTokenDialog(BuildContext context, AccountsController c, ConnectedAccount a) =>
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => ReplaceTokenDialog(controller: c, account: a),
    );

/// 주소 앞에 `http://`·`https://`가 없으면 `https://`를 붙인다.
String withScheme(String url) {
  final u = url.trim();
  return u.isEmpty || RegExp(r'^[a-zA-Z][a-zA-Z0-9+.-]*://').hasMatch(u) ? u : 'https://$u';
}

/// Atlassian이 호스팅하는 Jira(`*.atlassian.net`, `*.jira.com`)는 늘 Cloud다.
bool isJiraCloudUrl(String url) {
  final host = Uri.tryParse(withScheme(url))?.host.toLowerCase() ?? '';
  return host.endsWith('.atlassian.net') || host.endsWith('.jira.com');
}

/// 토큰을 만드는 페이지 주소. 주소를 모르면 null.
String? tokenPage(AccountProvider provider, JiraKind kind, String base) {
  final b = base.trim().replaceFirst(RegExp(r'/+$'), '');
  final hasHost = RegExp(r'^https?://[^/\s]+').hasMatch(b);
  return switch (provider) {
    AccountProvider.gitlab => hasHost ? '$b/-/user_settings/personal_access_tokens' : null,
    AccountProvider.jira =>
      kind == JiraKind.cloud
          ? 'https://id.atlassian.com/manage-profile/security/api-tokens'
          : (hasHost ? '$b/secure/ViewProfile.jspa' : null),
  };
}

class AddAccountDialog extends StatefulWidget {
  const AddAccountDialog({super.key, required this.controller, required this.provider});
  final AccountsController controller;
  final AccountProvider provider;

  @override
  State<AddAccountDialog> createState() => _AddAccountDialogState();
}

class _AddAccountDialogState extends State<AddAccountDialog> {
  final _url = TextEditingController();
  final _email = TextEditingController();
  final _token = TextEditingController();
  final _label = TextEditingController();
  JiraKind _kind = JiraKind.server;
  bool _allowInsecure = false;
  bool _busy = false;
  AccountCheck? _error;

  bool get _jira => widget.provider == AccountProvider.jira;
  bool get _http => _url.text.trim().toLowerCase().startsWith('http://');
  bool get _cloud => _jira && _kind == JiraKind.cloud;
  bool get _filled =>
      _url.text.trim().isNotEmpty && _token.text.isNotEmpty && (!_cloud || _email.text.trim().isNotEmpty);

  /// 고치기 시작하면 지난 실패 문구를 지운다.
  void _edited() => setState(() => _error = null);

  @override
  void dispose() {
    _url.dispose();
    _email.dispose();
    _token.dispose();
    _label.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    final err = await widget.controller.add(
      provider: widget.provider,
      kind: _jira ? _kind : null,
      baseUrl: withScheme(_url.text),
      email: _cloud ? _email.text.trim() : null,
      token: _token.text,
      label: _label.text.trim().isEmpty ? null : _label.text.trim(),
      allowInsecure: _http && _allowInsecure,
    );
    if (!mounted) return;
    if (err == null) {
      Navigator.of(context).pop();
      return;
    }
    setState(() {
      _busy = false;
      _error = err;
    });
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final page = tokenPage(widget.provider, _kind, _url.text);
    return PwDialog(
      title: _jira ? L.accAddJira : L.accAddGitlab,
      width: 480,
      onClose: () => Navigator.of(context).pop(),
      actions: [
        PwButton(label: L.permCancel, kind: ButtonKind.secondary, onPressed: () => Navigator.of(context).pop()),
        PwButton(
          key: const ValueKey('account-connect'),
          label: L.settingsConnect,
          onPressed: _busy || !_filled ? null : _submit,
        ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_jira) ...[
            Segmented<JiraKind>(
              value: _kind,
              keyPrefix: 'jira-kind',
              options: [
                SegmentOption(JiraKind.server, L.accJiraServer, id: 'server'),
                SegmentOption(JiraKind.cloud, L.accJiraCloud, id: 'cloud'),
              ],
              onChanged: (k) => setState(() => _kind = k),
            ),
            const SizedBox(height: S.s3),
          ],
          FieldLabel(L.accUrl),
          PwTextField(
            key: const ValueKey('account-url'),
            controller: _url,
            mono: true,
            autofocus: true,
            hint: _jira ? 'https://jira.example.com' : 'https://gitlab.example.com',
            onChanged: (v) => setState(() {
              _error = null;
              if (_jira && isJiraCloudUrl(v)) _kind = JiraKind.cloud;
            }),
          ),
          if (_http) ...[
            const SizedBox(height: S.s2),
            _Check(
              key: const ValueKey('account-insecure'),
              value: _allowInsecure,
              label: L.accAllowInsecure,
              onChanged: (v) => setState(() => _allowInsecure = v),
            ),
          ],
          if (_jira && _kind == JiraKind.cloud) ...[
            const SizedBox(height: S.s3),
            FieldLabel(L.accEmail),
            PwTextField(key: const ValueKey('account-email'), controller: _email, onChanged: (_) => _edited()),
          ],
          const SizedBox(height: S.s3),
          FieldLabel(L.accToken),
          PwTextField(
            key: const ValueKey('account-token'),
            controller: _token,
            obscure: true,
            mono: true,
            onChanged: (_) => _edited(),
          ),
          const SizedBox(height: S.s1 + 2),
          Text(
            [
              if (widget.provider == AccountProvider.gitlab) L.accGitlabScope,
              if (_jira && _kind == JiraKind.server) L.accJiraServerPat,
              L.accTokenStored,
            ].join(' '),
            style: F.text(size: 12, color: p.muted, height: 1.45),
          ),
          if (page != null) ...[
            const SizedBox(height: S.s2),
            Text(L.accTokenWhere, style: F.text(size: 12, color: p.fg2)),
            const SizedBox(height: S.s1),
            CommandChip(page),
          ],
          const SizedBox(height: S.s3),
          FieldLabel(L.accLabel),
          PwTextField(key: const ValueKey('account-label'), controller: _label),
          if (_busy) ...[
            const SizedBox(height: S.s3),
            Text(L.accChecking, style: F.text(size: 12, color: p.muted)),
          ],
          if (_error != null) ...[
            const SizedBox(height: S.s3),
            InlineError(L.accCheckMessage(_error!)),
          ],
        ],
      ),
    );
  }
}

class ReplaceTokenDialog extends StatefulWidget {
  const ReplaceTokenDialog({super.key, required this.controller, required this.account});
  final AccountsController controller;
  final ConnectedAccount account;

  @override
  State<ReplaceTokenDialog> createState() => _ReplaceTokenDialogState();
}

class _ReplaceTokenDialogState extends State<ReplaceTokenDialog> {
  final _token = TextEditingController();
  bool _busy = false;
  AccountCheck? _error;

  @override
  void dispose() {
    _token.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    final err = await widget.controller.replaceToken(widget.account.id, _token.text);
    if (!mounted) return;
    if (err == null) {
      Navigator.of(context).pop();
      return;
    }
    setState(() {
      _busy = false;
      _error = err;
    });
  }

  @override
  Widget build(BuildContext context) => PwDialog(
    title: L.accReplaceTitle(widget.account.title),
    width: 440,
    onClose: () => Navigator.of(context).pop(),
    actions: [
      PwButton(label: L.permCancel, kind: ButtonKind.secondary, onPressed: () => Navigator.of(context).pop()),
      PwButton(
        key: const ValueKey('token-save'),
        label: L.accReplaceToken,
        onPressed: _busy || _token.text.isEmpty ? null : _submit,
      ),
    ],
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        FieldLabel(L.accToken),
        PwTextField(
          key: const ValueKey('token-field'),
          controller: _token,
          obscure: true,
          mono: true,
          autofocus: true,
          onChanged: (_) => setState(() => _error = null),
        ),
        if (_error != null) ...[const SizedBox(height: S.s3), InlineError(L.accCheckMessage(_error!))],
      ],
    ),
  );
}

class _Check extends StatelessWidget {
  const _Check({super.key, required this.value, required this.label, required this.onChanged});
  final bool value;
  final String label;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return InkWell(
      onTap: () => onChanged(!value),
      borderRadius: BorderRadius.circular(R.sm),
      child: Row(
        children: [
          Icon(value ? Icons.check_box : Icons.check_box_outline_blank, size: 18, color: value ? p.hot : p.muted),
          const SizedBox(width: S.s2),
          Expanded(child: Text(label, style: F.text(size: 12, color: p.fg2))),
        ],
      ),
    );
  }
}
