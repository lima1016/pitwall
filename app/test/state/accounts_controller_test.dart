// 연결된 계정 상태: 계정이 더해지거나 빠지거나 확인 결과(로그인)가 생기고 없어지면 알린다(Jira 화면의 사이트 목록을 맞춘다).

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/api/accounts_types.dart';
import 'package:pitwall_app/state/accounts_controller.dart';

import '../ui/accounts_section_test.dart' show FakeAccountsApi;

class _Api extends FakeAccountsApi {
  _Api(List<ConnectedAccount> accounts) : super(accounts: accounts);

  /// 다음 확인·토큰 바꾸기의 결과.
  ConnectedAccount? next;

  @override
  Future<ConnectedAccount> checkAccount(String id, {bool ifStale = false}) async => next ?? super.checkAccount(id);

  @override
  Future<ConnectedAccount> replaceToken(String id, String token) async => next ?? super.replaceToken(id, token);
}

const _jira = ConnectedAccount(id: 'j1', provider: AccountProvider.jira, baseUrl: 'https://acme.atlassian.net');
const _jiraOk = ConnectedAccount(
  id: 'j1',
  provider: AccountProvider.jira,
  baseUrl: 'https://acme.atlassian.net',
  login: 'me',
  status: AccountCheck.ok,
);

void main() {
  test('더하고 지우면 알린다', () async {
    var changed = 0;
    final c = AccountsController(_Api([]), onChanged: () => changed++);
    await c.add(provider: AccountProvider.jira, baseUrl: 'https://x', token: 't');
    expect(changed, 1);
    await c.remove(c.accounts.single.id);
    expect(changed, 2);
    c.dispose();
  });

  test('토큰을 바꿔 확인되면 알린다', () async {
    var changed = 0;
    final api = _Api([_jira]);
    final c = AccountsController(api, onChanged: () => changed++);
    await c.load();
    api.next = _jiraOk;
    expect(await c.replaceToken('j1', 't'), isNull);
    expect(changed, 1);
    c.dispose();
  });

  test('다시 확인: 로그인이 생기거나 없어질 때만 알린다', () async {
    var changed = 0;
    final api = _Api([_jira]);
    final c = AccountsController(api, onChanged: () => changed++);
    await c.load();
    expect(changed, 0, reason: '결과가 같으면 알리지 않는다');
    api.next = _jiraOk;
    await c.recheck('j1');
    expect(changed, 1);
    await c.recheck('j1');
    expect(changed, 1);
    api.next = _jira;
    await c.recheck('j1');
    expect(changed, 2);
    c.dispose();
  });
}
