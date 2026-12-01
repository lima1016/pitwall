// 폴더 선택 창 COM 배치 확인 (DESIGN.md 8.1 M5.3 → 2026-12-01). 창은 띄우지 않는다.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/ui/folder_picker.dart';

void main() {
  test('IFileOpenDialog를 만들고 폴더 고르기 옵션을 설정한 뒤 해제한다', () {
    final opts = debugProbeFolderDialog();
    expect(opts & 0x20, 0x20, reason: 'FOS_PICKFOLDERS');
    expect(opts & 0x40, 0x40, reason: 'FOS_FORCEFILESYSTEM');
    expect(opts & 0x800, 0x800, reason: 'FOS_PATHMUSTEXIST');
  }, skip: !Platform.isWindows);
}
