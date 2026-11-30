// 앱 안 업데이트의 순수 부분 (DESIGN.md M6.6 "앱 안 업데이트").
// 앱이 외부에 접속하는 곳은 여기 [checkForUpdate] 하나뿐이다(7장 7). 토큰·사용자 정보는 보내지 않고,
// 응답 본문은 화면·로그에 내지 않는다. 내려받기와 sha256 검증은 install.ps1이 한다.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

const releaseRepo = 'lima1016/pitwall';
const releaseAsset = 'pitwall-windows-x64.zip';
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
  const UpdateAvailable(this.version);
  final ReleaseVersion version;
}

class CheckFailed extends UpdateCheck {
  const CheckFailed();
}

/// GitHub "latest release" 응답을 푼다. 새 버전은 태그 형식이 맞고, 자산이 있고, [current]보다 높을 때만.
/// 자산이 아직 없는 릴리스는 최신으로 본다(올리는 중일 수 있다). 그 밖에 이상한 응답은 확인 실패.
UpdateCheck interpretRelease(int status, String body, ReleaseVersion current) {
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
  final hasAsset = assets.any((a) => a is Map && a['name'] == releaseAsset);
  return hasAsset && v > current ? UpdateAvailable(v) : const UpToDate();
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
    return interpretRelease(r.status, r.body, current);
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

/// 설치 창을 띄우는 명령. 셸 인자는 고정 문자열과 형식 검사를 통과한 태그뿐이다.
class UpdateLaunch {
  const UpdateLaunch({required this.exe, required this.args, required this.environment});
  final String exe;
  final List<String> args;
  final Map<String, String> environment;
}

UpdateLaunch updateLaunch(ReleaseVersion version, String installDir) {
  final tag = version.tag;
  return UpdateLaunch(
    exe: 'cmd.exe',
    args: [
      '/c',
      'start',
      'pitwall update',
      'powershell.exe',
      '-NoProfile',
      '-ExecutionPolicy',
      'Bypass',
      '-Command',
      'irm https://raw.githubusercontent.com/$releaseRepo/$tag/install.ps1 | iex',
    ],
    environment: {'PITWALL_VERSION': tag, 'PITWALL_INSTALL_DIR': installDir, 'PITWALL_UPDATE': '1'},
  );
}

typedef UpdateLauncher = Future<void> Function(UpdateLaunch launch);

/// cmd.exe를 콘솔 없이 띄우고, `start`가 설치용 PowerShell 창을 새로 연다. 앱이 꺼져도 살아 있다.
Future<void> systemLaunch(UpdateLaunch l) async {
  await Process.start(
    l.exe,
    l.args,
    mode: ProcessStartMode.detached,
    environment: l.environment,
    runInShell: false,
  );
}
