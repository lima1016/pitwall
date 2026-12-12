// 앱 안 업데이트의 순수 부분 (DESIGN.md M6.6 "앱 안 업데이트", M6.8).
// 앱이 외부에 접속하는 곳은 여기 [checkForUpdate]와 installer.dart의 자산 내려받기뿐이다(7장 7).
// 토큰·사용자 정보는 보내지 않고, 응답 본문은 화면·로그에 내지 않는다.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show TargetPlatform, defaultTargetPlatform;

const releaseRepo = 'lima1016/pitwall';
const releaseAsset = 'pitwall-windows-x64.zip';
const releaseSumAsset = '$releaseAsset.sha256';

/// zip 바이트의 ed25519 서명(base64 한 줄). DESIGN.md "코드 서명"의 "업데이트 서명".
const releaseSigAsset = '$releaseAsset.sig';

/// macOS 앱(DESIGN.md M6.11). 앱이 스스로 바꿀 수 없으면 [macInstallCommand]를 보여 준다.
const releaseMacAsset = 'pitwall-macos-arm64.zip';
const macInstallCommand = 'curl -fsSL https://raw.githubusercontent.com/$releaseRepo/main/install.sh | sh';
final latestReleaseUri = Uri.parse('https://api.github.com/repos/$releaseRepo/releases/latest');
const releaseHeaders = {'User-Agent': 'pitwall-app', 'Accept': 'application/vnd.github+json'};
const releaseTimeout = Duration(seconds: 10);

/// `<정수>.<정수>.<정수>` 버전. 태그는 정확히 `v` + 이 형식만 받는다(셸 인자에 들어가므로).
class ReleaseVersion implements Comparable<ReleaseVersion> {
  const ReleaseVersion(this.major, this.minor, this.patch);
  final int major, minor, patch;

  static final _plain = RegExp(r'^(0|[1-9][0-9]{0,5})\.(0|[1-9][0-9]{0,5})\.(0|[1-9][0-9]{0,5})$');

  /// `1.2.3`. 형식이 다르면 null.
  static ReleaseVersion? parse(String s) {
    final m = _plain.firstMatch(s);
    if (m == null) return null;
    return ReleaseVersion(int.parse(m[1]!), int.parse(m[2]!), int.parse(m[3]!));
  }

  /// `v1.2.3`. 형식이 다르면 null.
  static ReleaseVersion? parseTag(String s) => s.startsWith('v') ? parse(s.substring(1)) : null;

  String get tag => 'v$major.$minor.$patch';

  @override
  int compareTo(ReleaseVersion o) => major != o.major
      ? major.compareTo(o.major)
      : minor != o.minor
      ? minor.compareTo(o.minor)
      : patch.compareTo(o.patch);

  bool operator >(ReleaseVersion o) => compareTo(o) > 0;

  @override
  bool operator ==(Object other) => other is ReleaseVersion && compareTo(other) == 0;

  @override
  int get hashCode => Object.hash(major, minor, patch);

  @override
  String toString() => '$major.$minor.$patch';
}

/// 확인 결과.
sealed class UpdateCheck {
  const UpdateCheck();
}

class UpToDate extends UpdateCheck {
  const UpToDate();
}

class UpdateAvailable extends UpdateCheck {
  const UpdateAvailable(this.version, {required this.zipUrl, required this.sumUrl, required this.sigUrl});
  final ReleaseVersion version;

  /// zip, `.sha256`, `.sig` 자산 주소. [releaseAssetUrl]과 정확히 같은 것만 받는다.
  final Uri zipUrl;
  final Uri sumUrl;
  final Uri sigUrl;
}

/// 이 저장소, 이 태그의 자산 주소. 응답의 `browser_download_url`은 이것과 같아야 한다.
Uri releaseAssetUrl(ReleaseVersion v, String name) =>
    Uri.parse('https://github.com/$releaseRepo/releases/download/${v.tag}/$name');

class CheckFailed extends UpdateCheck {
  const CheckFailed();
}

/// GitHub "latest release" 응답을 푼다. 새 버전은 태그 형식이 맞고, zip·`.sha256`·`.sig` 자산이 정해진 주소로 있고,
/// [current]보다 높을 때만. 자산이 아직 없거나 주소가 다르면 최신으로 본다(올리는 중일 수 있다).
/// 서명(`.sig`) 없는 릴리스도 받지 않는다.
/// [mac]이면 macOS 자산 셋을 본다(Windows보다 몇 분 늦게 올라간다).
/// 그 밖에 이상한 응답은 확인 실패.
UpdateCheck interpretRelease(int status, String body, ReleaseVersion current, {bool mac = false}) {
  if (status != 200) return const CheckFailed();
  final Object? json;
  try {
    json = jsonDecode(body);
  } on FormatException {
    return const CheckFailed();
  }
  if (json is! Map) return const CheckFailed();
  final tag = json['tag_name'];
  final assets = json['assets'];
  if (tag is! String || assets is! List) return const CheckFailed();
  final v = ReleaseVersion.parseTag(tag);
  if (v == null) return const CheckFailed();
  if (!(v > current)) return const UpToDate();
  Uri? url(String name) {
    final want = releaseAssetUrl(v, name);
    for (final a in assets) {
      if (a is Map && a['name'] == name && a['browser_download_url'] == want.toString()) return want;
    }
    return null;
  }

  final asset = mac ? releaseMacAsset : releaseAsset;
  final zip = url(asset);
  final sum = url('$asset.sha256');
  final sig = url('$asset.sig');
  if (zip == null || sum == null || sig == null) return const UpToDate();
  return UpdateAvailable(v, zipUrl: zip, sumUrl: sum, sigUrl: sig);
}

typedef ReleaseReply = ({int status, String body});
typedef ReleaseFetcher = Future<ReleaseReply> Function(Uri uri, Map<String, String> headers);

/// 실제 HTTP GET. 시간 제한은 [checkForUpdate]가 건다.
Future<ReleaseReply> httpFetch(Uri uri, Map<String, String> headers) async {
  final client = HttpClient()..connectionTimeout = releaseTimeout;
  try {
    final req = await client.getUrl(uri);
    headers.forEach(req.headers.set);
    final res = await req.close();
    final body = await res.transform(utf8.decoder).join();
    return (status: res.statusCode, body: body);
  } finally {
    client.close(force: true);
  }
}

/// 최신 릴리스를 한 번 묻는다. 어떤 오류도 [CheckFailed]로 조용히 끝난다.
Future<UpdateCheck> checkForUpdate({required ReleaseVersion current, ReleaseFetcher fetch = httpFetch}) async {
  try {
    final r = await fetch(latestReleaseUri, releaseHeaders).timeout(releaseTimeout);
    return interpretRelease(r.status, r.body, current, mac: defaultTargetPlatform == TargetPlatform.macOS);
  } catch (_) {
    return const CheckFailed();
  }
}

/// 앱 exe 폴더에 `pitwall.exe`와 `uninstall.ps1`(install.ps1이 만든다)이 함께 있으면 설치 스크립트로 깐 것이다.
bool canSelfUpdate(String exePath) {
  final dir = File(exePath).parent.path;
  final sep = Platform.pathSeparator;
  return File('$dir${sep}pitwall.exe').existsSync() && File('$dir${sep}uninstall.ps1').existsSync();
}

/// 설치 폴더 옆 작업 폴더 `<installDir>.update` (DESIGN.md M6.8 "작업 폴더").
/// macOS 번들(`…/pitwall.app`)이면 Finder에 안 보이게 앞에 점을 붙인다(M6.11).
String updateWorkDir(String installDir) {
  var d = installDir;
  while (d.length > 1 && (d.endsWith(r'\') || d.endsWith('/'))) {
    d = d.substring(0, d.length - 1);
  }
  if (d.endsWith('.app')) {
    final i = d.lastIndexOf('/') + 1;
    return '${d.substring(0, i)}.${d.substring(i)}.update';
  }
  return '$d.update';
}

/// 교체 도우미를 띄우는 명령. 인자는 설치 폴더와 형식 검사를 통과한 버전뿐이다.
class UpdateLaunch {
  const UpdateLaunch({required this.exe, required this.args, required this.workingDirectory});
  final String exe;
  final List<String> args;
  final String workingDirectory;
}

/// `<installDir>.update\apply.exe update-apply --target <installDir> [--version X.Y.Z] --lang ko|en`.
/// `lang`은 진행 창 언어다(DESIGN.md M6.10). 앱과 같은 언어로 보인다.
UpdateLaunch updateLaunch(String installDir, ReleaseVersion? version, {String lang = 'ko'}) {
  final work = updateWorkDir(installDir);
  final sep = Platform.pathSeparator;
  return UpdateLaunch(
    exe: '$work${sep}apply.exe',
    args: [
      'update-apply',
      '--target',
      installDir,
      if (version != null) ...['--version', version.toString()],
      '--lang',
      lang,
    ],
    workingDirectory: work,
  );
}

typedef UpdateLauncher = Future<void> Function(UpdateLaunch launch);

/// 콘솔 없이(DETACHED_PROCESS) 띄운다. 앱이 꺼져도 살아 있다. PowerShell·cmd를 거치지 않는다.
Future<void> systemLaunch(UpdateLaunch l) async {
  await Process.start(
    l.exe,
    l.args,
    mode: ProcessStartMode.detached,
    workingDirectory: l.workingDirectory,
    runInShell: false,
  );
}
