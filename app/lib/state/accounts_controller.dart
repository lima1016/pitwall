// 설정 → 연결된 계정 화면 상태 (DESIGN.md M6.5). 설정 창이 열려 있을 때만 살아 있다.
// BoardController에 넣지 않아 보드·사이드바 빌드와 무관하다. 타이머·주기 확인은 없다.

import 'package:flutter/foundation.dart';

import '../api/accounts_types.dart';
import '../api/client.dart' show ApiException;

class AccountsController extends ChangeNotifier {
  AccountsController(this._api, {this.onChanged, this.onRemoved});

  final AccountsApi _api;

  /// 계정을 더하거나 지웠을 때, 확인 결과(로그인)가 생기거나 없어졌을 때 (서버의 Jira 사이트 목록이 바뀐다).
  final VoidCallback? onChanged;

  /// 계정을 지웠을 때 그 id. 앱에 남은 그 계정의 저장 값을 지운다.
  final void Function(String id)? onRemoved;
  bool _disposed = false;

  bool loading = true;
  bool loadFailed = false;
  GithubStatus? github;
  bool githubBusy = false;
  List<ConnectedAccount> accounts = const [];

  /// 확인 중인 계정 id.
  final Set<String> busy = {};

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  /// 목록을 읽고, 오래된 것만 확인한다(서버가 10분 안 결과는 그대로 돌려준다). GitHub은 캐시가 없을 때만.
  Future<void> load() async {
    try {
      final o = await _api.accounts();
      github = o.github;
      accounts = o.accounts;
      loadFailed = false;
    } catch (_) {
      loadFailed = true;
    }
    loading = false;
    _notify();
    if (loadFailed) return;
    await Future.wait([
      if (github == null) recheckGithub(),
      for (final a in accounts) recheck(a.id, ifStale: true),
    ]);
  }

  Future<void> recheckGithub() async {
    githubBusy = true;
    _notify();
    try {
      github = await _api.checkGithub();
    } catch (_) {
      github ??= const GithubStatus(GithubState.loggedOut);
    }
    githubBusy = false;
    _notify();
  }

  /// 바꾼다. 로그인이 생기거나 없어졌으면 알린다(서버는 확인된 계정만 Jira 사이트로 쓴다).
  void _replace(ConnectedAccount a) {
    final before = accounts.where((x) => x.id == a.id).firstOrNull;
    accounts = [for (final x in accounts) x.id == a.id ? a : x];
    if (before != null && (before.login != null) != (a.login != null)) onChanged?.call();
  }

  Future<void> recheck(String id, {bool ifStale = false}) async {
    if (!busy.add(id)) return;
    _notify();
    try {
      _replace(await _api.checkAccount(id, ifStale: ifStale));
    } catch (_) {
      // 목록은 그대로 둔다. 다음에 다시 확인.
    }
    busy.remove(id);
    _notify();
  }

  static AccountCheck _error(Object e) =>
      e is ApiException ? AccountCheck.parse(e.serverMessage) : AccountCheck.unreachable;

  /// 성공이면 null, 실패면 이유.
  Future<AccountCheck?> add({
    required AccountProvider provider,
    JiraKind? kind,
    required String baseUrl,
    String? email,
    required String token,
    String? label,
    bool allowInsecure = false,
  }) async {
    try {
      final a = await _api.addAccount(
        provider: provider,
        kind: kind,
        baseUrl: baseUrl,
        email: email,
        token: token,
        label: label,
        allowInsecure: allowInsecure,
      );
      accounts = [...accounts.where((x) => x.id != a.id), a];
      _notify();
      onChanged?.call();
      return null;
    } catch (e) {
      return _error(e);
    }
  }

  Future<AccountCheck?> replaceToken(String id, String token) async {
    try {
      _replace(await _api.replaceToken(id, token));
      _notify();
      return null;
    } catch (e) {
      return _error(e);
    }
  }

  Future<bool> remove(String id) async {
    try {
      await _api.removeAccount(id);
    } catch (_) {
      return false;
    }
    accounts = accounts.where((a) => a.id != id).toList();
    _notify();
    onRemoved?.call(id);
    onChanged?.call();
    return true;
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
