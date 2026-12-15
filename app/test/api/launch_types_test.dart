import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/api/launch_types.dart';

void main() {
  test('세션 시작 시간은 허용한 단계의 음이 아닌 정수만 읽는다', () {
    expect(parseLaunchMs(null), isEmpty);
    expect(parseLaunchMs({'path': 0, 'git': 51, 'worktree': null, 'spawn': -1, 'total': 'x', 'extra': 8}),
        {'path': 0, 'git': 51});
  });
  test('discover: 목록이 아니면 빈 목록, 경로 없는 항목은 건너뛰고 이름이 없으면 마지막 조각', () {
    expect(parseDiscover(null), isEmpty);
    expect(parseDiscover({'x': 1}), isEmpty);
    final list = parseDiscover(jsonDecode(
      r'[{"path":"C:\\git\\app","name":"app"},{"name":"no-path"},{"path":"C:/git/web"},7,{"path":"C:/git/x","name":"x","extra":true}]',
    ));
    expect(list.map((c) => (c.name, c.path)), [
      ('app', r'C:\git\app'),
      ('web', 'C:/git/web'),
      ('x', 'C:/git/x'),
    ]);
  });

  test('CreateSessionRequest: null 필드는 보내지 않는다', () {
    expect(
      const CreateSessionRequest(projectId: 'p', location: LaunchLocation.mainFolder).toJson(),
      {'project_id': 'p', 'location': 'main_folder'},
    );
    expect(
      const CreateSessionRequest(projectId: 'p', location: LaunchLocation.newWorktree, branch: 'b', prompt: 'go').toJson(),
      {'project_id': 'p', 'location': 'new_worktree', 'branch': 'b', 'prompt': 'go'},
    );
    expect(
      const CreateSessionRequest(projectId: 'p', location: LaunchLocation.newWorktree, base: 'origin/main').toJson(),
      {'project_id': 'p', 'location': 'new_worktree', 'base': 'origin/main'},
    );
  });

  test('worktree 목록: 메인 폴더(구분자·대소문자·끝 / 무시)와 bare는 빼고, 깨진 항목은 건너뛴다', () {
    final git = {
      'branch': 'main',
      'worktrees': [
        {'path': 'c:/Git/App/', 'branch': 'main', 'detached': false, 'bare': false},
        {'path': 'C:/git/app-login', 'branch': 'feat/login', 'detached': false, 'bare': false},
        {'path': 'C:/git/app-old', 'branch': null, 'detached': true, 'bare': false},
        {'path': 'C:/git/app.git', 'bare': true},
        {'branch': 'no-path'},
        'garbage',
      ],
    };
    final list = parseLaunchWorktrees(git, r'C:\git\app');
    expect(list.map((w) => w.path), ['C:/git/app-login', 'C:/git/app-old']);
    expect(list[0].branch, 'feat/login');
    expect(list[1].detached, isTrue);
    expect(parseLaunchWorktrees(null, 'x'), isEmpty);
    expect(parseLaunchWorktrees({'worktrees': 3}, 'x'), isEmpty);
  });
}
