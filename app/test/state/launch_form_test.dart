// web/src/launch.test.ts와 같은 경우를 Dart로 옮긴다.

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/api/launch_types.dart';
import 'package:pitwall_app/i18n/ko.dart';
import 'package:pitwall_app/state/launch_form.dart';

LaunchForm form({
  LaunchLocation location = LaunchLocation.newWorktree,
  String branch = '',
  String base = '',
  String worktree = '',
  String prompt = '',
}) => LaunchForm(projectId: 'p1', location: location, branch: branch, base: base, worktree: worktree, prompt: prompt);

void main() {
  group('defaultBranch', () {
    test('현지 시각으로 session-YYYYMMDD-HHMMSS, 0을 채운다', () {
      expect(defaultBranch(DateTime(2026, 1, 5, 7, 8, 9)), 'session-20260105-070809');
      expect(defaultBranch(DateTime(2026, 11, 14, 23, 59, 30)), 'session-20261114-235930');
    });

    test('클라이언트 검사를 통과한다', () {
      expect(validateLaunch(form(branch: defaultBranch(DateTime.now()))), isNull);
    });
  });

  test('worktreeDir: 서버처럼 프로젝트 옆 <프로젝트>-<브랜치 마지막 조각>', () {
    expect(worktreeDir('C:/work/app', 'feat/login'), 'C:/work/app-login');
    expect(worktreeDir('/home/me/app/', 'fix'), '/home/me/app-fix');
    expect(worktreeDir(r'C:\work\app', 'feat/login'), r'C:\work\app-login');
  });

  group('validateLaunch', () {
    test('새 worktree 브랜치는 비워도 되고(서버가 짓는다), 공백은 안 된다', () {
      expect(validateLaunch(form()), isNull);
      expect(validateLaunch(form(branch: '  ')), isNull);
      expect(validateLaunch(form(branch: 'feat login')), ko.newBranchSpaces);
      expect(validateLaunch(form(branch: 'feat/login')), isNull);
    });

    test('기존 worktree는 경로가 필요하다', () {
      expect(validateLaunch(form(location: LaunchLocation.existingWorktree)), ko.newWorktreeRequired);
      expect(validateLaunch(form(location: LaunchLocation.existingWorktree, worktree: 'C:/work/app-x')), isNull);
    });

    test('메인 폴더는 더 필요한 것이 없다', () {
      expect(validateLaunch(form(location: LaunchLocation.mainFolder)), isNull);
    });
  });

  test('toRequest: 고른 위치의 필드만, 앞뒤 공백을 떼고', () {
    expect(
      toRequest(form(branch: ' feat/x ', worktree: 'ignored', prompt: '  ')).toJson(),
      {'project_id': 'p1', 'location': 'new_worktree', 'branch': 'feat/x'},
    );
    // 빈 브랜치·기준은 보내지 않는다(서버 기본값).
    expect(toRequest(form(branch: '  ', base: ' ')).toJson(), {'project_id': 'p1', 'location': 'new_worktree'});
    expect(
      toRequest(form(base: ' develop ')).toJson(),
      {'project_id': 'p1', 'location': 'new_worktree', 'base': 'develop'},
    );
    expect(
      toRequest(form(location: LaunchLocation.existingWorktree, worktree: ' C:/w ', prompt: ' go ')).toJson(),
      {'project_id': 'p1', 'location': 'existing_worktree', 'worktree': 'C:/w', 'prompt': 'go'},
    );
    expect(
      toRequest(form(location: LaunchLocation.mainFolder, branch: 'x', base: 'y')).toJson(),
      {'project_id': 'p1', 'location': 'main_folder'},
    );
  });

  group('commandPreview', () {
    test('worktree 만들기, 폴더, 첫 지시를 붙인 claude', () {
      expect(
        commandPreview('C:/work/app', form(branch: 'feat/login', prompt: 'fix "it"')),
        [
          'git -C "C:/work/app" worktree add "C:/work/app-login" -b feat/login',
          'cd "C:/work/app-login"',
          r'claude "fix \"it\""',
        ].join('\n'),
      );
    });

    test('빈 브랜치는 <auto>, 기준이 있으면 끝에 붙인다', () {
      expect(
        commandPreview('C:/work/app', form(base: 'origin/main')).split('\n').first,
        'git -C "C:/work/app" worktree add "C:/work/app-<auto>" -b <auto> origin/main',
      );
    });

    test('기존 worktree와 메인 폴더는 그냥 claude', () {
      expect(
        commandPreview('C:/work/app', form(location: LaunchLocation.existingWorktree, worktree: 'C:/work/app-x')),
        'cd "C:/work/app-x"\nclaude',
      );
      expect(commandPreview('C:/work/app', form(location: LaunchLocation.mainFolder)), 'cd "C:/work/app"\nclaude');
    });

    test('채우기 전에는 자리표시', () {
      expect(commandPreview('C:/work/app', form()), contains('-b <auto>'));
      expect(
        commandPreview('C:/work/app', form(location: LaunchLocation.existingWorktree)),
        'cd "<worktree>"\nclaude',
      );
    });

    test('Windows 경로는 JSON 문자열처럼 역슬래시를 이스케이프한다', () {
      expect(commandPreview(r'C:\work\app', form(location: LaunchLocation.mainFolder)), r'cd "C:\\work\\app"' '\nclaude');
    });
  });
}
