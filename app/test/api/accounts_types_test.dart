// 연결된 계정 API 타입 (DESIGN.md 6.1 `/api/accounts*`). 서버 응답 모양 그대로 파싱한다.

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/api/accounts_types.dart';

void main() {
  test('목록 응답을 파싱한다 (GitHub 캐시 없음 = null)', () {
    final o = AccountsOverview.parse({
      'github': null,
      'accounts': [
        {
          'id': 'a1',
          'provider': 'jira',
          'kind': 'server',
          'base_url': 'https://jira.corp',
          'allow_insecure': false,
          'login': 'kim',
          'status': 'ok',
          'checked_at': '2026-12-01T00:00:00Z',
        },
        {
          'id': 'a2',
          'provider': 'jira',
          'kind': 'cloud',
          'base_url': 'https://x.atlassian.net',
          'email': 'me@x',
          'login': '557058:abc',
          'display_name': 'Kim',
          'allow_insecure': false,
          'status': null,
        },
        {'id': 'bad'},
        // GitLab 연결은 없앴다: 옛 서버가 보내도 버린다.
        {'id': 'g1', 'provider': 'gitlab', 'base_url': 'https://g', 'allow_insecure': false},
      ],
    })!;
    expect(o.github, isNull);
    expect(o.accounts, hasLength(2));
    expect(o.accounts[0].status, AccountCheck.ok);
    expect(o.accounts[0].title, 'jira.corp');
    expect(o.accounts[1].kind, JiraKind.cloud);
    expect(o.accounts[1].status, isNull);
    expect(o.accounts[1].who, 'Kim');
    expect(o.accounts[0].who, 'kim');
  });

  test('GitHub 상태: hosts·not_installed·logged_out, 모르는 값은 null', () {
    final g = GithubStatus.parse({
      'state': 'hosts',
      'hosts': [
        {'host': 'github.com', 'login': 'octo', 'ok': true},
        {'host': 'ghe.corp', 'login': 'kim', 'ok': false},
      ],
    })!;
    expect(g.state, GithubState.hosts);
    expect(g.hosts, [
      const GhHost(host: 'github.com', login: 'octo', ok: true),
      const GhHost(host: 'ghe.corp', login: 'kim', ok: false),
    ]);
    expect(GithubStatus.parse({'state': 'not_installed', 'hosts': []})!.state, GithubState.notInstalled);
    expect(GithubStatus.parse({'state': 'logged_out'})!.state, GithubState.loggedOut);
    expect(GithubStatus.parse({'state': '??'}), isNull);
  });

  test('오류 코드: 서버 코드를 모두 알고, 모르는 코드는 other', () {
    expect(AccountCheck.parse('not_found'), AccountCheck.notFound);
    expect(AccountCheck.parse('http_insecure'), AccountCheck.httpInsecure);
    expect(AccountCheck.parse('login_mismatch'), AccountCheck.loginMismatch);
    expect(AccountCheck.parse('unsupported_os'), AccountCheck.unsupportedOs);
    expect(AccountCheck.parse('credential_store'), AccountCheck.storage);
    expect(AccountCheck.parse('unknown_error'), AccountCheck.other);
    expect(AccountCheck.parse(null), AccountCheck.other);
  });
}
