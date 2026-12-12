// macOS 앱 안 업데이트 (DESIGN.md M6.11). 확인·내려받기·서명 검사는 Windows와 같고, 풀기와 교체만 다르다.
// 새 `pitwall.app`을 옛 것 옆 숨은 작업 폴더에 풀어 두고 `renamex_np(RENAME_SWAP)`로 한 번에 맞바꾼다:
// 중간 상태가 없어 실패하거나 끊겨도 앱이 사라지지 않는다. 켜져 있는 앱도 맞바꿀 수 있다.

import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:archive/archive.dart';

import 'installer.dart';
import 'release.dart';

const macBundleName = 'pitwall.app';
const _binaries = ['pitwall_app', 'pitwall', 'pitwall-hook'];

/// 앱 실행 파일(`…/pitwall.app/Contents/MacOS/pitwall_app`)이 든 번들 폴더. 이 모양이 아니면(개발 빌드 등) null.
String? macBundleOf(String exePath) {
  const tail = '/$macBundleName/Contents/MacOS/pitwall_app';
  if (!exePath.startsWith('/') || !exePath.endsWith(tail)) return null;
  return exePath.substring(0, exePath.length - tail.length + macBundleName.length + 1);
}

/// 앱이 스스로 바꿀 수 있는 설치본: 서버가 든 `pitwall.app`이고, 번들과 그 폴더에 쓸 수 있다.
/// 브라우저로 받아 격리된 채 켠 앱은 읽기 전용 임시 경로(AppTranslocation)에서 돌아 안 된다.
bool canSelfUpdateMac(String exePath) {
  final bundle = macBundleOf(exePath);
  if (bundle == null || bundle.contains('/AppTranslocation/')) return false;
  if (!File('$bundle/Contents/MacOS/pitwall').existsSync()) return false;
  bool writable(String p) => Process.runSync('/bin/test', ['-w', p]).exitCode == 0;
  try {
    return writable(bundle) && writable(File(bundle).parent.path);
  } catch (_) {
    return false;
  }
}

/// 준비해 둔 새 번들. 맞바꾼 뒤에는 옛 번들이 여기 있고, 다음 실행이 작업 폴더째 지운다.
String macStagedBundle(String bundle) => '${updateWorkDir(bundle)}/new/$macBundleName';

typedef CommandRunner = Future<({int code, String out})> Function(String exe, List<String> args);

Future<({int code, String out})> runCommand(String exe, List<String> args) async {
  final r = await Process.run(exe, args);
  return (code: r.exitCode, out: '${r.stdout}');
}

/// 풀기 전에 zip 안을 본다: 모든 항목이 안전한 경로이고 [macBundleName] 아래이며, 링크는 그 안의 상대 경로이고,
/// 실행 파일 셋이 있어야 한다. 아니면 [UpdateFailReason.archive].
void checkMacZip(Uint8List bytes) {
  const bad = UpdateFailure(UpdateFailReason.archive);
  final Archive archive;
  try {
    archive = ZipDecoder().decodeBytes(bytes, verify: true);
  } catch (_) {
    throw bad;
  }
  var total = 0;
  final files = <String>{};
  for (final f in archive) {
    final parts = safeEntryPath(f.name);
    if (parts == null || parts.first != macBundleName) throw bad;
    total += f.size;
    if (total > maxUnpackedBytes) throw bad;
    if (f.isSymbolicLink) {
      final to = f.symbolicLink;
      if (to == null || safeEntryPath(to) == null) throw bad;
    } else if (f.isFile) {
      files.add(parts.join('/'));
    }
  }
  if (!_binaries.every((b) => files.contains('$macBundleName/Contents/MacOS/$b'))) throw bad;
}

/// [stageUpdate]의 macOS판. [installDir]은 번들 폴더(`/Applications/pitwall.app`)다. 설치된 앱은 건드리지 않는다.
Future<void> stageMacUpdate({
  required String installDir,
  required Uint8List zip,
  ReleaseVersion? version,
  ReleaseVersion? current,
  CommandRunner run = runCommand,
}) async {
  final work = updateWorkDir(installDir);
  if (!clearWorkDir(installDir)) throw const UpdateFailure(UpdateFailReason.files);
  Future<String> must(UpdateFailReason reason, String exe, List<String> args) async {
    final r = await run(exe, args);
    if (r.code != 0) throw UpdateFailure(reason, '${exe.split('/').last} exit=${r.code}');
    return r.out.trim();
  }

  try {
    await Isolate.run(() => checkMacZip(zip));
    final package = File('$work/package.zip');
    await package.parent.create(recursive: true);
    await package.writeAsBytes(zip, flush: true);
    // ditto는 앱 번들 안 링크와 실행 권한을 그대로 푼다.
    await must(UpdateFailReason.archive, '/usr/bin/ditto', ['-x', '-k', package.path, '$work/new']);
    await package.delete();
    final staged = macStagedBundle(installDir);
    await must(UpdateFailReason.archive, '/usr/bin/codesign', ['--verify', '--deep', '--strict', staged]);
    if (version != null) {
      final text = await must(UpdateFailReason.version, '/usr/libexec/PlistBuddy', [
        '-c',
        'Print :CFBundleShortVersionString',
        '$staged/Contents/Info.plist',
      ]);
      final built = ReleaseVersion.parse(text);
      if (built == null || built != version || (current != null && !(built > current))) {
        throw UpdateFailure(UpdateFailReason.version, 'inside=${built ?? '-'} tag=$version');
      }
    }
    await File('$work/pending.json').writeAsString(jsonEncode({'version': version?.toString()}), flush: true);
  } catch (e) {
    clearWorkDir(installDir);
    if (e is UpdateFailure) rethrow;
    throw UpdateFailure(UpdateFailReason.files, e.runtimeType.toString());
  }
}

typedef BundleSwapper = void Function(String installDir);

/// 설치된 번들과 준비한 번들을 한 번에 맞바꾼다. 실패하면 아무것도 바뀌지 않고 [UpdateFailReason.swap].
void swapMacBundle(String installDir) {
  final errno = _renameSwap(macStagedBundle(installDir), installDir);
  if (errno != 0) throw UpdateFailure(UpdateFailReason.swap, 'errno=$errno');
}

/// `renamex_np(a, b, RENAME_SWAP)`. 성공하면 0, 아니면 errno.
int _renameSwap(String a, String b) {
  const renameSwap = 0x2;
  final c = DynamicLibrary.process();
  final malloc = c.lookupFunction<Pointer<Uint8> Function(Size), Pointer<Uint8> Function(int)>('malloc');
  final free = c.lookupFunction<Void Function(Pointer<Uint8>), void Function(Pointer<Uint8>)>('free');
  final rename = c
      .lookupFunction<
        Int32 Function(Pointer<Uint8>, Pointer<Uint8>, Uint32),
        int Function(Pointer<Uint8>, Pointer<Uint8>, int)
      >('renamex_np');
  final errno = c.lookupFunction<Pointer<Int32> Function(), Pointer<Int32> Function()>('__error');
  Pointer<Uint8> cString(String s) {
    final bytes = utf8.encode(s);
    final p = malloc(bytes.length + 1);
    p.asTypedList(bytes.length + 1)
      ..setAll(0, bytes)
      ..[bytes.length] = 0;
    return p;
  }

  final pa = cString(a), pb = cString(b);
  try {
    if (rename(pa, pb, renameSwap) == 0) return 0;
    final code = errno().value;
    return code == 0 ? -1 : code;
  } finally {
    free(pa);
    free(pb);
  }
}

/// 이 앱([pid])이 끝나기를 기다렸다가(길어야 20초) 새 앱을 연다. 먼저 열면 macOS가 끝나 가는 앱을 앞으로 부르기만 한다.
/// 경로는 스크립트에 넣지 않고 인자로 넘긴다.
UpdateLaunch macRelaunch(String bundle, int pid) => UpdateLaunch(
  exe: '/bin/sh',
  args: [
    '-c',
    r'i=0; while kill -0 "$1" 2>/dev/null && [ $i -lt 100 ]; do sleep 0.2; i=$((i+1)); done; exec /usr/bin/open "$2"',
    'pitwall-relaunch',
    '$pid',
    bundle,
  ],
  workingDirectory: '/',
);
