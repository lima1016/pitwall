// 업데이트 준비와 결과 읽기.
// 앱이 켜진 채로 zip을 내려받고(또는 사용자가 고른 zip을 읽고) sha256과 서명을 확인해 `<installDir>.update\new`에 푼다.
// 여기까지는 설치 폴더를 건드리지 않는다. 교체는 `pitwall update-apply`(Rust)가 한다.
// 내려받기는 사용자가 [업데이트]를 눌렀을 때만, 확인 응답이 준 이 저장소의 자산 주소로만 한다(7장 7).

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:cryptography/dart.dart' show DartSha256;

import 'release.dart';

const maxZipBytes = 300 * 1024 * 1024;
const maxSumBytes = 4 * 1024;
const maxUnpackedBytes = 1024 * 1024 * 1024;

/// 새 버전 폴더 루트에 반드시 있어야 하는 파일.
const requiredFiles = ['pitwall_app.exe', 'pitwall.exe'];

/// 준비가 실패한 이유. 화면 문구를 고른다.
enum UpdateFailReason {
  /// 내려받지 못했다(네트워크, 200 아님, 크기 초과).
  download,

  /// sha256이 맞지 않거나 `.sha256` 내용이 이상하다.
  checksum,

  /// ed25519 서명이 맞지 않거나 `.sig` 내용이 이상하다 (DESIGN.md "코드 서명"의 "업데이트 서명").
  signature,

  /// 고른 zip 옆에 `.zip.sig`가 없다. 서명 없는 zip은 설치하지 않는다.
  unsigned,

  /// zip이 깨졌거나 위험한 경로가 있거나 필요한 파일이 없다.
  archive,

  /// zip 안 앱의 버전이 릴리스 태그와 다르거나 지금 버전보다 높지 않다(서명된 옛 zip 되올리기).
  version,

  /// 고른 zip 안 앱의 버전이 지금 버전보다 낮다(옛 릴리스로 되돌리기). 같은 버전은 허용한다.
  older,

  /// 작업 폴더를 만들거나 쓰지 못했다.
  files,

  /// 교체 도우미를 띄우지 못했다.
  launch,
  stop,

  /// macOS에서 새 앱과 맞바꾸지 못했다. 설치된 앱은 그대로다.
  swap,
}

class UpdateFailure implements Exception {
  const UpdateFailure(this.reason, [this.detail]);
  final UpdateFailReason reason;

  /// update.log에 남길 짧은 설명(HTTP 상태, 예외 종류, 호스트). 경로·쿼리·예외 메시지는 넣지 않는다.
  final String? detail;

  @override
  String toString() => 'UpdateFailure(${reason.name})';
}

/// 내려받기 예외를 update.log용 짧은 설명으로 바꾼다. 호스트만 쓰고 쿼리(서명된 자산 주소)는 쓰지 않는다.
String downloadFailureDetail(Object error, Uri uri) {
  final host = 'host=${uri.host}';
  return switch (error) {
    SocketException(:final osError) => 'socket errno=${osError?.errorCode ?? '-'} $host',
    HandshakeException() || TlsException() => 'tls $host',
    HttpException() => 'http_error $host',
    TimeoutException() => 'timeout $host',
    _ => 'other ${error.runtimeType} $host',
  };
}

/// 내려받은 바이트 수와 전체(모르면 null).
typedef DownloadProgress = void Function(int received, int? total);

/// [uri]를 [maxBytes]까지 받는다. 넘거나 실패하면 [UpdateFailure] (download).
typedef Downloader = Future<Uint8List> Function(Uri uri, int maxBytes, DownloadProgress onProgress);

/// 실제 HTTPS 내려받기. GitHub 자산 주소는 자산 저장소로 리디렉션되며, https 리디렉션만 따라간다.
Future<Uint8List> httpDownload(Uri uri, int maxBytes, DownloadProgress onProgress) async {
  if (uri.scheme != 'https') throw UpdateFailure(UpdateFailReason.download, 'not_https host=${uri.host}');
  final client = HttpClient()
    ..connectionTimeout = releaseTimeout
    ..idleTimeout = const Duration(seconds: 30);
  var target = uri;
  try {
    HttpClientResponse? res;
    for (var hop = 0; hop < 5; hop++) {
      final req = await client.getUrl(target).timeout(releaseTimeout);
      req.followRedirects = false;
      req.headers.set('User-Agent', releaseHeaders['User-Agent']!);
      req.headers.set('Accept', 'application/octet-stream');
      final r = await req.close().timeout(releaseTimeout);
      if (r.isRedirect) {
        final loc = r.headers.value(HttpHeaders.locationHeader);
        await r.drain<void>();
        final next = loc == null ? null : target.resolve(loc);
        if (next == null || next.scheme != 'https') {
          throw UpdateFailure(UpdateFailReason.download, 'bad_redirect host=${target.host}');
        }
        target = next;
        continue;
      }
      res = r;
      break;
    }
    if (res == null) throw UpdateFailure(UpdateFailReason.download, 'too_many_redirects host=${target.host}');
    if (res.statusCode != 200) {
      throw UpdateFailure(UpdateFailReason.download, 'http ${res.statusCode} host=${target.host}');
    }
    final total = res.contentLength >= 0 ? res.contentLength : null;
    if (total != null && total > maxBytes) throw UpdateFailure(UpdateFailReason.download, 'too_large host=${target.host}');
    final out = BytesBuilder(copy: false);
    await for (final chunk in res.timeout(const Duration(seconds: 30))) {
      out.add(chunk);
      if (out.length > maxBytes) throw UpdateFailure(UpdateFailReason.download, 'too_large host=${target.host}');
      onProgress(out.length, total);
    }
    return out.takeBytes();
  } on UpdateFailure {
    rethrow;
  } catch (e) {
    throw UpdateFailure(UpdateFailReason.download, downloadFailureDetail(e, target));
  } finally {
    client.close(force: true);
  }
}

/// `.sha256` 파일 내용(`<64자 hex>  <이름>` 또는 hex만)에서 해시를 꺼낸다. 형식이 다르면 null.
String? parseSha256(String text) {
  final first = text.trim().split(RegExp(r'\s+')).first.toLowerCase();
  return RegExp(r'^[0-9a-f]{64}$').hasMatch(first) ? first : null;
}

/// 서명 확인(signature.dart)과 같은 `cryptography` 패키지로 계산한다.
String sha256Hex(List<int> bytes) =>
    [for (final b in const DartSha256().hashSync(bytes).bytes) b.toRadixString(16).padLeft(2, '0')].join();

/// zip 항목 이름을 안전한 상대 경로 조각들로 바꾼다. 위험하면 null.
/// `..`, 빈 이름, 절대 경로(`/`, `\`), 드라이브 문자·스트림(`:`)이 든 이름은 받지 않는다.
List<String>? safeEntryPath(String name) {
  final n = name.replaceAll(r'\', '/');
  if (n.isEmpty || n.startsWith('/') || n.contains(':')) return null;
  final parts = n.split('/').where((p) => p.isNotEmpty).toList();
  if (parts.isEmpty || parts.any((p) => p == '.' || p == '..')) return null;
  return parts;
}

/// zip을 [dest]에 푼다. 위험한 항목이 하나라도 있거나 [requiredFiles]가 루트에 없으면 아무것도 쓰기 전에 거부한다.
void unpackZip(Uint8List bytes, String dest) {
  final Archive archive;
  try {
    archive = ZipDecoder().decodeBytes(bytes, verify: true);
  } catch (_) {
    throw const UpdateFailure(UpdateFailReason.archive);
  }
  final entries = <(List<String>, ArchiveFile)>[];
  var total = 0;
  for (final f in archive) {
    final parts = safeEntryPath(f.name);
    if (parts == null || f.isSymbolicLink) throw const UpdateFailure(UpdateFailReason.archive);
    total += f.size;
    if (total > maxUnpackedBytes) throw const UpdateFailure(UpdateFailReason.archive);
    entries.add((parts, f));
  }
  final roots = {
    for (final (parts, f) in entries)
      if (f.isFile && parts.length == 1) parts.single.toLowerCase(),
  };
  if (!requiredFiles.every(roots.contains)) throw const UpdateFailure(UpdateFailReason.archive);

  final sep = Platform.pathSeparator;
  try {
    Directory(dest).createSync(recursive: true);
    for (final (parts, f) in entries) {
      final path = '$dest$sep${parts.join(sep)}';
      if (!f.isFile) {
        Directory(path).createSync(recursive: true);
        continue;
      }
      final data = f.readBytes();
      if (data == null) throw const UpdateFailure(UpdateFailReason.archive);
      File(path)
        ..parent.createSync(recursive: true)
        ..writeAsBytesSync(data, flush: true);
    }
  } on UpdateFailure {
    rethrow;
  } catch (_) {
    throw const UpdateFailure(UpdateFailReason.files);
  }
}

/// exe의 버전 리소스(`VS_VERSION_INFO`의 `VS_FIXEDFILEINFO`) 파일 버전 `X.Y.Z`. 없으면 null.
/// Flutter Windows 러너가 pubspec `version`을 여기에 넣는다(Runner.rc).
ReleaseVersion? exeFileVersion(Uint8List bytes) {
  const key = 'VS_VERSION_INFO';
  final pattern = [for (final c in key.codeUnits) ...[c, 0]];
  final data = ByteData.sublistView(bytes);
  outer:
  for (var i = 0; i + pattern.length <= bytes.length; i++) {
    for (var j = 0; j < pattern.length; j++) {
      if (bytes[i + j] != pattern[j]) continue outer;
    }
    // 키 뒤 0 문자·4바이트 정렬 패딩 다음에 서명 0xFEEF04BD가 온다.
    final end = i + pattern.length;
    for (var k = end; k + 16 <= bytes.length && k <= end + 16; k += 2) {
      if (data.getUint32(k, Endian.little) != 0xFEEF04BD) continue;
      final ms = data.getUint32(k + 8, Endian.little);
      final ls = data.getUint32(k + 12, Endian.little);
      return ReleaseVersion(ms >> 16, ms & 0xffff, ls >> 16);
    }
  }
  return null;
}

/// 새 폴더만 표시한다. 기존 버전은 작업 파일 조합으로 구분한다.
bool ownsUpdateWork(String installDir) {
  final path = updateWorkDir(installDir);
  try {
    if (FileSystemEntity.typeSync(path, followLinks: false) != FileSystemEntityType.directory) return false;
    final names = <String>{};
    for (final entry in Directory(path).listSync(followLinks: false)) {
      final name = entry.path.split(Platform.pathSeparator).last;
      if (entry is Directory ? !const {'new', 'old'}.contains(name)
          : entry is! File || !const {
            '.pitwall-update', 'pending.json', 'result.json', 'apply.exe', 'apply.log',
            'package.zip', 'verified.zip', 'verified.sig', 'applying',
          }.contains(name)) {
        return false;
      }
      names.add(name);
    }
    if (names.contains('.pitwall-update')) {
      final marker = File('$path/.pitwall-update');
      return marker.lengthSync() == 7 && marker.readAsStringSync() == 'pitwall';
    }
    return names.contains('pending.json') &&
        (names.contains('apply.exe') || (installDir.endsWith('.app') && names.contains('new')));
  } catch (_) {
    return false;
  }
}

void createUpdateWork(String installDir) {
  if (!clearWorkDir(installDir)) throw const UpdateFailure(UpdateFailReason.files);
  final path = updateWorkDir(installDir);
  try {
    if (FileSystemEntity.typeSync(path, followLinks: false) != FileSystemEntityType.notFound) {
      throw const UpdateFailure(UpdateFailReason.files);
    }
    Directory(path).createSync();
    File('$path/.pitwall-update')..createSync(exclusive: true)..writeAsStringSync('pitwall', flush: true);
  } catch (_) {
    throw const UpdateFailure(UpdateFailReason.files);
  }
}

/// 작업 폴더를 지운다. 못 지우면 false(아직 끝나는 중인 `apply.exe`가 쥐고 있을 수 있다).
bool clearWorkDir(String installDir) {
  final d = Directory(updateWorkDir(installDir));
  try {
    if (d.existsSync()) {
      if (!ownsUpdateWork(installDir)) return false;
      d.deleteSync(recursive: true);
    }
    return true;
  } catch (_) {
    return false;
  }
}

/// 푼 앱의 버전 [built]를 확인한다. 릴리스([tag] 있음)는 태그와 같고 [current]보다 높아야 한다([UpdateFailReason.version]).
/// 고른 zip([tag] 없음)은 읽을 수 있어야 하고([UpdateFailReason.version]) [current]보다 낮으면 안 된다([UpdateFailReason.older]).
void checkBuiltVersion(ReleaseVersion? built, {ReleaseVersion? tag, ReleaseVersion? current}) {
  if (tag != null) {
    if (built == null || built != tag || (current != null && !(built > current))) {
      throw UpdateFailure(UpdateFailReason.version, 'inside=${built ?? '-'} tag=$tag');
    }
    return;
  }
  if (built == null) throw const UpdateFailure(UpdateFailReason.version, 'inside=-');
  if (current != null && current > built) {
    throw UpdateFailure(UpdateFailReason.older, 'inside=$built current=$current');
  }
}

/// [zip]을 `<installDir>.update\new`에 풀고 `uninstall.ps1`, `apply.exe`(지금 설치된 `pitwall.exe`), `pending.json`을 둔다.
/// 푼 `pitwall_app.exe`의 버전은 [checkBuiltVersion]으로 본다. [version](릴리스 태그)과 [current]가 모두 없으면 보지 않는다.
/// 실패하면 작업 폴더를 지우고 [UpdateFailure]를 던진다. 설치 폴더는 건드리지 않는다.
Future<void> stageUpdate({
  required String installDir,
  required Uint8List zip,
  ReleaseVersion? version,
  ReleaseVersion? current,
}) async {
  final sep = Platform.pathSeparator;
  final work = updateWorkDir(installDir);
  createUpdateWork(installDir);
  try {
    final newDir = '$work${sep}new';
    // 수십 MB를 풀고 쓰므로 UI 스레드를 막지 않게 따로 돈다.
    await Isolate.run(() => unpackZip(zip, newDir));
    if (version != null || current != null) {
      final ReleaseVersion? built;
      try {
        built = exeFileVersion(await File('$newDir${sep}pitwall_app.exe').readAsBytes());
      } catch (_) {
        throw const UpdateFailure(UpdateFailReason.version);
      }
      checkBuiltVersion(built, tag: version, current: current);
    }
    try {
      final uninstall = File('$installDir${sep}uninstall.ps1');
      if (uninstall.existsSync()) uninstall.copySync('$newDir${sep}uninstall.ps1');
      File('$installDir${sep}pitwall.exe').copySync('$work${sep}apply.exe');
      File('$work${sep}pending.json').writeAsStringSync(jsonEncode({'version': version?.toString()}), flush: true);
    } catch (_) {
      throw const UpdateFailure(UpdateFailReason.files);
    }
  } catch (e) {
    clearWorkDir(installDir);
    if (e is UpdateFailure) rethrow;
    throw const UpdateFailure(UpdateFailReason.files);
  }
}

/// 지난 업데이트의 결과 (`UpdateController.recover`).
sealed class UpdateOutcome {
  const UpdateOutcome();
}

/// [version]으로 바뀌었다.
class UpdateSucceeded extends UpdateOutcome {
  const UpdateSucceeded(this.version);
  final ReleaseVersion version;
}

/// 마치지 못했다. [reason]은 `in_use`/`swap`/`interrupted` 등.
class UpdateNotFinished extends UpdateOutcome {
  const UpdateNotFinished(this.reason, {this.osError, this.holders = const []});
  final String reason;

  /// 교체 도우미가 마지막으로 받은 Windows 오류 번호(5 접근 거부, 32 사용 중). 모르면 null.
  final int? osError;

  /// 실패 때 아직 떠 있던 pitwall 프로그램 이름(최대 5개).
  final List<String> holders;
}

/// 결과 파일의 프로그램 이름 목록에서 형식이 맞는 것만 5개까지.
List<String> _holderNames(Object? v) => v is List
    ? v.whereType<String>().where((n) => RegExp(r'^[A-Za-z0-9._ -]{1,64}$').hasMatch(n)).take(5).toList()
    : const [];

/// 작업 폴더의 `pending.json`·`result.json`을 읽는다. 작업 폴더가 없으면 null.
/// 지금 버전이 `pending.json`의 버전과 같으면, 결과 파일이 없어도 성공으로 본다(교체는 끝났다).
UpdateOutcome? readUpdateOutcome(String installDir, ReleaseVersion current) {
  final sep = Platform.pathSeparator;
  final work = Directory(updateWorkDir(installDir));
  if (!work.existsSync()) return null;
  Map<String, Object?> read(String name) {
    try {
      final j = jsonDecode(File('${work.path}$sep$name').readAsStringSync());
      return j is Map<String, Object?> ? j : const {};
    } catch (_) {
      return const {};
    }
  }

  final pending = read('pending.json');
  final result = read('result.json');
  if (pending.isEmpty && result.isEmpty) return null;
  final wanted = switch (pending['version']) {
    final String s => ReleaseVersion.parse(s),
    _ => null,
  };
  final status = result['status'];
  if (status == 'ok' || (wanted != null && wanted == current)) {
    if (wanted != null && wanted != current) return const UpdateNotFinished('version');
    return UpdateSucceeded(current);
  }
  if (status == 'failed') {
    final r = result['reason'];
    final code = result['os_error'];
    return UpdateNotFinished(
      r is String && RegExp(r'^[a-z_]{1,20}$').hasMatch(r) ? r : 'failed',
      osError: code is int ? code : null,
      holders: _holderNames(result['holders']),
    );
  }
  return const UpdateNotFinished('interrupted');
}
