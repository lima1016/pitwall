// 연결된 계정 API 타입 (DESIGN.md M6.5, 6.1 `/api/accounts*`, 7.3)..
// 토큰은 요청 인자로만 보내고 어떤 타입에도 담지 않는다.

enum AccountProvider {
  gitlab,
  jira;

  String get wire => name;

  static AccountProvider? parse(Object? v) => switch (v) {
    'gitlab' => AccountProvider.gitlab,
    'jira' => AccountProvider.jira,
    _ => null,
  };
}

enum JiraKind {
  cloud,
  server;

  String get wire => name;

  static JiraKind? parse(Object? v) => switch (v) {
    'cloud' => JiraKind.cloud,
    'server' => JiraKind.server,
    _ => null,
  };
}

/// 확인 결과 (서버 `status` 또는 오류 `error` 코드).
enum AccountCheck {
  ok,
  unauthorized,
  unreachable,
  tls,
  notFound,
  redirect,
  httpInsecure,
  invalidUrl,
  invalidInput,
  unsupportedOs,
  loginMismatch,
  storage,
  other;

  /// 모르는 코드는 [other].
  static AccountCheck parse(Object? v) => switch (v) {
    'ok' => AccountCheck.ok,
    'unauthorized' => AccountCheck.unauthorized,
    'unreachable' => AccountCheck.unreachable,
    'tls' => AccountCheck.tls,
    'not_found' => AccountCheck.notFound,
    'redirect' => AccountCheck.redirect,
    'http_insecure' => AccountCheck.httpInsecure,
    'invalid_url' => AccountCheck.invalidUrl,
    'invalid_input' => AccountCheck.invalidInput,
    'unsupported_os' => AccountCheck.unsupportedOs,
    'credential_store' => AccountCheck.storage,
    'login_mismatch' => AccountCheck.loginMismatch,
    _ => AccountCheck.other,
  };
}

/// `accounts[]` 한 줄.
class ConnectedAccount {
  const ConnectedAccount({
    required this.id,
    required this.provider,
    required this.baseUrl,
    this.kind,
    this.email,
    this.label,
    this.allowInsecure = false,
    this.login,
    this.displayName,
    this.status,
  });

  final String id;
  final AccountProvider provider;
  final JiraKind? kind;
  final String baseUrl;
  final String? email;
  final String? label;
  final bool allowInsecure;
  /// 바뀌지 않는 사용자 식별자 (Jira Cloud는 accountId).
  final String? login;

  /// 화면에 보일 사용자 이름.
  final String? displayName;

  String? get who => displayName ?? login;

  /// 이번 서버 실행에서 확인한 결과. 아직 안 했으면 null.
  final AccountCheck? status;

  /// 화면 제목: 이름이 있으면 이름, 없으면 주소의 호스트(+경로).
  String get title => label ?? baseUrl.replaceFirst(RegExp(r'^https?://'), '');

  static ConnectedAccount? parse(Object? json) {
    if (json is! Map) return null;
    final id = json['id'];
    final provider = AccountProvider.parse(json['provider']);
    final base = json['base_url'];
    if (id is! String || provider == null || base is! String) return null;
    String? str(String k) => json[k] is String ? json[k] as String : null;
    final status = json['status'];
    return ConnectedAccount(
      id: id,
      provider: provider,
      kind: JiraKind.parse(json['kind']),
      baseUrl: base,
      email: str('email'),
      label: str('label'),
      allowInsecure: json['allow_insecure'] == true,
      login: str('login'),
      displayName: str('display_name'),
      status: status == null ? null : AccountCheck.parse(status),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is ConnectedAccount &&
      other.id == id &&
      other.provider == provider &&
      other.kind == kind &&
      other.baseUrl == baseUrl &&
      other.email == email &&
      other.label == label &&
      other.allowInsecure == allowInsecure &&
      other.login == login &&
      other.displayName == displayName &&
      other.status == status;

  @override
  int get hashCode => Object.hash(id, provider, kind, baseUrl, email, label, allowInsecure, login, displayName, status);
}

class GhHost {
  const GhHost({required this.host, required this.login, required this.ok});
  final String host;
  final String login;
  final bool ok;

  @override
  bool operator ==(Object other) => other is GhHost && other.host == host && other.login == login && other.ok == ok;

  @override
  int get hashCode => Object.hash(host, login, ok);
}

enum GithubState { notInstalled, loggedOut, hosts }

/// `gh` 로그인 상태. 서버가 아직 확인하지 않았으면 [AccountsOverview.github]가 null.
class GithubStatus {
  const GithubStatus(this.state, [this.hosts = const []]);
  final GithubState state;
  final List<GhHost> hosts;

  static GithubStatus? parse(Object? json) {
    if (json is! Map) return null;
    final state = switch (json['state']) {
      'not_installed' => GithubState.notInstalled,
      'logged_out' => GithubState.loggedOut,
      'hosts' => GithubState.hosts,
      _ => null,
    };
    if (state == null) return null;
    final hosts = <GhHost>[
      for (final h in (json['hosts'] is List ? json['hosts'] as List : const []))
        if (h is Map && h['host'] is String && h['login'] is String)
          GhHost(host: h['host'] as String, login: h['login'] as String, ok: h['ok'] == true),
    ];
    return GithubStatus(state, hosts);
  }
}

/// `GET /api/accounts`.
class AccountsOverview {
  const AccountsOverview({required this.github, required this.accounts});
  final GithubStatus? github;
  final List<ConnectedAccount> accounts;

  static AccountsOverview? parse(Object? json) {
    if (json is! Map || json['accounts'] is! List) return null;
    return AccountsOverview(
      github: GithubStatus.parse(json['github']),
      accounts: (json['accounts'] as List).map(ConnectedAccount.parse).whereType<ConnectedAccount>().toList(),
    );
  }
}

/// 연결된 계정 호출. [PitwallApi]가 구현하고, 테스트는 가짜를 쓴다.
abstract interface class AccountsApi {
  Future<AccountsOverview> accounts();
  Future<GithubStatus> checkGithub();

  /// 확인 실패는 422, 주소·입력 오류는 400 `ApiException` (`error` 코드는 [AccountCheck.parse]).
  Future<ConnectedAccount> addAccount({
    required AccountProvider provider,
    JiraKind? kind,
    required String baseUrl,
    String? email,
    required String token,
    String? label,
    bool allowInsecure = false,
  });
  Future<ConnectedAccount> checkAccount(String id, {bool ifStale = false});
  Future<ConnectedAccount> replaceToken(String id, String token);
  Future<void> removeAccount(String id);
}
