// 앱 안 업데이트 상태 (DESIGN.md M6.6, M6.8). 설정 창 "업데이트" 줄과 상단 바 알약이 같이 본다.
// 자동 확인(`update_check`, 기본 켬)은 시작 5초 뒤 한 번, 그 뒤 6시간마다. 끄면 [지금 확인]을 누르기 전에는 접속하지 않는다.
// 준비와 적용은 따로다 (M6.8 "준비와 적용 나누기"). [업데이트]를 누르면 앱이 켜진 채로 내려받고 검증해 옆 폴더에
// 풀어 두고(준비됨), [다시 시작해서 업데이트]를 눌러 확인창을 거치면 서버를 끄고 `apply.exe update-apply`를 띄우고 끝난다.
// 준비가 실패하면 설치 폴더는 그대로이고 앱도 그대로 쓴다.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';

import '../i18n/strings.dart';
import '../pet/pet_file_picker.dart' show pickFileNative;
import '../platform.dart';
import '../settings/app_settings.dart';
import 'installer.dart';
import 'mac_update.dart';
import 'registry.dart';
import 'release.dart';
import 'signature.dart';
import 'update_log.dart';
import 'version.dart';

enum UpdatePhase { idle, checking, upToDate, available, preparing, ready, failed }

/// 준비해 둔 업데이트. 내려받은 것이면 [version], 고른 zip이면 [zipName]. 둘 다 서명을 확인한 것이다.
class StagedUpdate {
  const StagedUpdate.release(ReleaseVersion this.version) : zipName = null;
  const StagedUpdate.zip(String this.zipName) : version = null;
  final ReleaseVersion? version;
  final String? zipName;
}

/// 이보다 크면 sha256을 별도 isolate에서 계산한다(릴리스 zip은 수십 MB라 UI 스레드에서 끊긴다).
const _hashInIsolateBytes = 1 << 20;

Future<String> _sha256(Uint8List bytes) =>
    bytes.length > _hashInIsolateBytes ? Isolate.run(() => sha256Hex(bytes)) : Future.value(sha256Hex(bytes));

/// 작업 폴더 준비([stageUpdate]). 화면 테스트는 파일을 쓰지 않는 가짜를 쓴다.
typedef StageFn = Future<void> Function({
  required String installDir,
  required Uint8List zip,
  ReleaseVersion? version,
  ReleaseVersion? current,
});

/// 고른 zip을 읽는다. 테스트는 가짜를 쓴다.
typedef ZipReader = Future<Uint8List> Function(String path);

/// 고른 zip 옆의 `<이름>.sha256`(또는 `.sig`) 내용. 없으면 null.
typedef SumReader = Future<String?> Function(String zipPath);

/// zip 바이트 전체에 대한 서명이 릴리스 키로 맞는지. 테스트는 키를 바꾼다.
typedef SignatureCheck = Future<bool> Function(Uint8List zip, Uint8List signature);

Future<String?> pickUpdateZip() => pickFileNative(L.updateZipFilter, '*.zip');

Future<Uint8List> readZipFile(String path) async {
  final f = File(path);
  if (await f.length() > maxZipBytes) throw const UpdateFailure(UpdateFailReason.download);
  return f.readAsBytes();
}

Future<String?> readSumBeside(String zipPath) async {
  final f = File('$zipPath.sha256');
  try {
    if (!await f.exists() || await f.length() > maxSumBytes) return null;
    return await f.readAsString();
  } catch (_) {
    return null;
  }
}

/// 고른 zip 옆의 `<이름>.sig`. 없거나 읽지 못하면 null. 너무 크면 깨진 서명(빈 문자열)으로 본다.
Future<String?> readSigBeside(String zipPath) async {
  final f = File('$zipPath.sig');
  try {
    if (!await f.exists()) return null;
    if (await f.length() > maxSigBytes) return '';
    return await f.readAsString();
  } catch (_) {
    return null;
  }
}

/// `.sig` 내용으로 zip 서명을 확인한다. 깨졌거나 맞지 않으면 [UpdateFailReason.signature].
Future<void> _checkSignature(Uint8List zip, String sigText, SignatureCheck verify) async {
  final sig = parseSignature(sigText);
  if (sig == null || !await verify(zip, sig)) throw const UpdateFailure(UpdateFailReason.signature);
}

class UpdateController extends ChangeNotifier {
  UpdateController({
    required SettingsStore store,
    ReleaseVersion? current,
    String? installDir,
    bool? installable,
    this._fetch = httpFetch,
    this._download = httpDownload,
    this._readZip = readZipFile,
    this._readSum = readSumBeside,
    this._readSig = readSigBeside,
    this._verifySignature = verifyUpdateSignature,
    this._launch = systemLaunch,
    StageFn? stage,
    this._swapBundle = swapMacBundle,
    this._pickZip = pickUpdateZip,
    Future<bool> Function()? stopServer,
    DisplayVersionStore? registry,
    VoidCallback? quit,
    UpdateLog? log,
  }) : _store = store,
       _log = log ?? UpdateLog(updateLogFile(Platform.environment)),
       current = current ?? ReleaseVersion.parse(appVersion)!,
       _stage = stage ?? (isMac ? stageMacUpdate : stageUpdate),
       installDir =
           installDir ??
           (isMac ? macBundleOf(Platform.resolvedExecutable) : null) ??
           File(Platform.resolvedExecutable).parent.path,
       canInstall =
           installable ??
           (isMac ? canSelfUpdateMac(Platform.resolvedExecutable) : canSelfUpdate(Platform.resolvedExecutable)),
       _stopServer = stopServer ?? (() async => true),
       _registry = registry ?? const Win32DisplayVersionStore(),
       _quit = quit ?? (() => exit(0)),
       _autoCheck = store.loadUpdateCheck();

  static const autoCheckDelay = Duration(seconds: 5);
  static const autoCheckEvery = Duration(hours: 6);

  final SettingsStore _store;
  final ReleaseVersion current;

  /// 말풍선 [나중에]를 누른 단계. 같은 단계는 다시 켜도 말풍선 없이 ⚙ 점만 남는다.
  String? get laterStage => _store.loadUpdateLater();
  Future<void> rememberLater(String stage) => _store.saveUpdateLater(stage);

  /// 앱 exe 폴더 = 설치 폴더. macOS는 번들 폴더(`…/pitwall.app`).
  final String installDir;

  /// 설치 스크립트로 깔았을 때만(macOS는 [canSelfUpdateMac]) true. 아니면 [업데이트]와 zip 설치가 비활성이다.
  final bool canInstall;

  final ReleaseFetcher _fetch;
  final Downloader _download;
  final ZipReader _readZip;
  final SumReader _readSum;
  final SumReader _readSig;
  final SignatureCheck _verifySignature;
  final UpdateLauncher _launch;
  final StageFn _stage;

  /// macOS만 쓴다.
  final BundleSwapper _swapBundle;
  final Future<String?> Function() _pickZip;

  /// zip 고르기 대화상자. 취소하면 null.
  Future<String?> pickZip() => _pickZip();
  final Future<bool> Function() _stopServer;
  final DisplayVersionStore _registry;
  final VoidCallback _quit;

  /// `%APPDATA%\pitwall\logs\update.log` (M6.8 "다음 실행 때").
  final UpdateLog _log;

  bool _autoCheck;
  bool get autoCheck => _autoCheck;

  UpdatePhase _phase = UpdatePhase.idle;
  UpdatePhase get phase => _phase;

  UpdateAvailable? _found;

  /// 설치할 수 있는 새 버전. [phase]가 available일 때만 있다.
  ReleaseVersion? get available => _phase == UpdatePhase.available ? _found?.version : null;

  StagedUpdate? _staged;

  /// 준비해 둔 업데이트. [phase]가 ready일 때만 있다.
  StagedUpdate? get staged => _phase == UpdatePhase.ready ? _staged : null;

  /// 준비 중 내려받은 비율(0~1). 모르거나 내려받는 중이 아니면 null.
  double? _progress;
  double? get progress => _phase == UpdatePhase.preparing ? _progress : null;

  UpdateFailReason? _installError;

  /// 마지막 설치 준비·실행이 실패한 이유. 다시 시도하거나 확인하면 지워진다.
  UpdateFailReason? get installError => _installError;

  /// 예전 이름. 설치 실행이 실패했다.
  bool get launchFailed => _installError != null;

  UpdateOutcome? _recovered;

  /// 지난 업데이트 결과([recover]). 실패면 설정 창에도 남는다.
  UpdateOutcome? get recovered => _recovered;

  bool _recoveredShown = false;

  /// 알림으로 한 번만 보여 준다. 처음 부를 때만 결과를 돌려준다.
  UpdateOutcome? takeRecoveredNotice() {
    if (_recoveredShown) return null;
    _recoveredShown = true;
    return _recovered;
  }

  Timer? _timer;
  bool _disposed = false;

  Future<void> setAutoCheck(bool on) async {
    if (on == _autoCheck) return;
    _autoCheck = on;
    _notify();
    await _store.saveUpdateCheck(on);
  }

  /// 앱 시작 때 한 번(첫 화면 전). 지난 업데이트 결과(작은 파일)를 읽고 제거 등록 버전도 맞춘다.
  /// 내려받은 원본이 있으면 비동기로 재검증해 준비하고, 적용한 뒤에는 작업 폴더를 치운다.
  void recover() {
    if (!canInstall) return;
    if (ownsUpdateWork(installDir)) {
      final work = updateWorkDir(installDir);
      if (File('$work/.pitwall-update').existsSync() &&
          !File('$work/applying').existsSync() &&
          !File('$work/result.json').existsSync()) {
        if (File('$work/verified.sig').existsSync()) {
          _phase = UpdatePhase.preparing;
          _cleanup = _restoreDownload(work);
        } else {
          _cleanup = _deleteWorkDir();
        }
      } else {
        _recovered = readUpdateOutcome(installDir, current);
        _keepApplyLog();
        _cleanup = _deleteWorkDir();
      }
    }
    syncDisplayVersion(_registry, current.toString());
    syncUninstallCommand(_registry, installDir);
  }

  Future<void> _cleanup = Future.value();

  /// [recover]가 시작한 복구 또는 정리.
  @visibleForTesting
  Future<void> get cleanedUp => _cleanup;

  // 디스크에 풀려 있던 실행 파일은 신뢰하지 않는다. 서명과 앱 버전을 다시 확인한다.
  Future<void> _restoreDownload(String work) async {
    try {
      final pending = File('$work/pending.json');
      final signature = File('$work/verified.sig');
      if (await pending.length() > 4096 || await signature.length() > maxSigBytes) {
        throw const UpdateFailure(UpdateFailReason.archive);
      }
      final version = ReleaseVersion.parse(jsonDecode(await pending.readAsString())['version'] as String);
      if (version == null || !(version > current)) {
        await _deleteWorkDir();
        _phase = UpdatePhase.idle;
        _notify();
        return;
      }
      final sig = await signature.readAsString();
      final zip = await readZipFile('$work/verified.zip');
      await _checkSignature(zip, sig, _verifySignature);
      if (_disposed) return;
      await _stage(installDir: installDir, zip: zip, version: version, current: current);
      await _saveDownload(zip, sig);
      if (_disposed) return;
      _staged = StagedUpdate.release(version);
      _phase = UpdatePhase.ready;
      _notify();
    } catch (e) {
      await _deleteWorkDir();
      if (!_disposed) _fail(e is UpdateFailure ? e.reason : UpdateFailReason.files, UpdatePhase.idle);
    }
  }

  Future<void> _saveDownload(Uint8List zip, String sig) async {
    final work = updateWorkDir(installDir);
    if (!File('$work/pending.json').existsSync() || !ownsUpdateWork(installDir)) return;
    try {
      await File('$work/verified.zip').writeAsBytes(zip, flush: true);
      await File('$work/verified.sig').writeAsString(sig, flush: true);
    } on FileSystemException {
      // 남은 공간이 적어도 이번 실행에서 이미 검증한 업데이트는 적용할 수 있다.
      _log.append(['cache write failed']);
    }
  }

  Future<void> _deleteWorkDir() async {
    final d = Directory(updateWorkDir(installDir));
    try {
      if (await d.exists() && ownsUpdateWork(installDir)) await d.delete(recursive: true);
    } catch (_) {
      // 아직 끝나는 중인 apply.exe가 쥐고 있을 수 있다. 다음 준비가 다시 지운다.
    }
  }

  /// 작업 폴더가 지워지기 전에 교체 도우미의 기록(`apply.log`)과 결과(`result.json`)를 update.log로 옮긴다.
  void _keepApplyLog() {
    final sep = Platform.pathSeparator;
    final work = updateWorkDir(installDir);
    if (!Directory(work).existsSync()) return;
    String read(String name, int max) {
      try {
        final f = File('$work$sep$name');
        if (!f.existsSync()) return '';
        final text = f.readAsStringSync();
        return text.length > max ? text.substring(text.length - max) : text;
      } catch (_) {
        return '';
      }
    }

    final lines = <String>['recover current=$current outcome=${_outcomeText(_recovered)}'];
    final result = read('result.json', 4 * 1024).trim();
    // M6.10부터 교체 도우미가 update.log에 직접 남긴다(`logged`). 그때는 apply.log를 다시 옮기지 않는다.
    final logged = RegExp(r'"logged"\s*:\s*true').hasMatch(result);
    if (!logged) {
      for (final l in read('apply.log', 32 * 1024).split('\n')) {
        if (l.trim().isNotEmpty) lines.add('apply: ${l.trimRight()}');
      }
    }
    if (result.isNotEmpty) lines.add('result: $result');
    _log.append(lines);
  }

  static String _outcomeText(UpdateOutcome? o) => switch (o) {
    UpdateSucceeded(:final version) => 'ok $version',
    UpdateNotFinished(:final reason) => 'failed $reason',
    null => 'none',
  };

  /// 앱 시작 때 한 번 부른다. 5초 뒤 한 번, 그 뒤 [autoCheckEvery]마다 확인한다.
  /// 타이머는 늘 하나뿐이라 그 사이에는 하는 일이 없다. 자동 확인이 꺼져 있으면 그 차례는 건너뛴다
  /// (타이머가 울릴 때마다 다시 본다).
  void scheduleAutoCheck() => _arm(autoCheckDelay);

  void _arm(Duration after) {
    _timer?.cancel();
    if (_disposed) return;
    _timer = Timer(after, () {
      if (_disposed) return;
      if (_autoCheck) autoCheckNow();
      _arm(autoCheckEvery);
    });
  }

  /// 자동 확인 한 번. 이미 찾았거나 받아 둔 버전이 있으면 화면은 그대로 두고, 더 높은 버전이 나왔을 때만
  /// 새 버전 있음으로 바꾼다(안 그러면 옛 버전을 거쳐 한 단계씩 올라간다). 고른 zip은 건드리지 않는다.
  @visibleForTesting
  Future<void> autoCheckNow() async {
    // 시작 때 받아 둔 것을 되살리는 중이면 끝난 뒤에 본다.
    if (_phase == UpdatePhase.preparing) await _cleanup;
    if (_disposed || _applying) return;
    final phase = _phase;
    if (phase == UpdatePhase.checking || phase == UpdatePhase.preparing) return;
    if (phase != UpdatePhase.available && phase != UpdatePhase.ready) return checkNow();
    final known = phase == UpdatePhase.ready ? _staged?.version : _found?.version;
    if (known == null) return;
    final generation = ++_checkGeneration;
    final r = await checkForUpdate(current: current, fetch: _fetch);
    if (_disposed || _applying || generation != _checkGeneration || _phase != phase) return;
    if (r is! UpdateAvailable || !(r.version > known)) return;
    _found = r;
    _staged = null;
    _installError = null;
    _phase = UpdatePhase.available;
    _notify();
  }

  int _checkGeneration = 0;
  bool _applying = false;

  /// 설정과 상관없이 한 번 확인한다. 확인·준비 중이거나 준비됨이면 무시한다.
  Future<void> checkNow() async {
    if (_phase == UpdatePhase.checking || _phase == UpdatePhase.preparing || _phase == UpdatePhase.ready) return;
    final generation = ++_checkGeneration;
    _phase = UpdatePhase.checking;
    _notify();
    final r = await checkForUpdate(current: current, fetch: _fetch);
    if (_disposed || generation != _checkGeneration) return;
    switch (r) {
      case UpdateAvailable():
        _found = r;
        _phase = UpdatePhase.available;
      case UpToDate():
        _phase = UpdatePhase.upToDate;
      case CheckFailed():
        _phase = UpdatePhase.failed;
    }
    _notify();
  }

  /// 최신 버전을 다시 확인한 뒤(실패하면 찾아 둔 버전) 내려받아 검증하고 작업 폴더에 풀어 둔다(준비됨). 서버·세션은 건드리지 않는다. 실패하면 앱은 그대로다.
  Future<void> prepare() async {
    if (_found == null || _phase != UpdatePhase.available || !canInstall) return;
    late String sigText;
    await _prepare(() => StagedUpdate.release(_found!.version), () async {
      final latest = await checkForUpdate(current: current, fetch: _fetch);
      if (latest is UpdateAvailable) _found = latest;
      final found = _found!;
      final sumText = await _download(found.sumUrl, maxSumBytes, (_, _) {});
      final want = parseSha256(String.fromCharCodes(sumText));
      if (want == null) throw const UpdateFailure(UpdateFailReason.checksum);
      sigText = String.fromCharCodes(await _download(found.sigUrl, maxSigBytes, (_, _) {}));
      final zip = await _download(found.zipUrl, maxZipBytes, (got, total) {
        if (total == null || total <= 0) return;
        final p = got / total;
        if (_progress == null || p - _progress! >= 0.01 || p >= 1) {
          _progress = p.clamp(0, 1).toDouble();
          _notify();
        }
      });
      if (await _sha256(zip) != want) throw const UpdateFailure(UpdateFailReason.checksum);
      // 풀기 전에 서명을 확인한다. `.sha256`은 같은 릴리스에서 와서 릴리스가 바뀌면 함께 바뀐다.
      await _checkSignature(zip, sigText, _verifySignature);
      return zip;
    }, signature: () => sigText);
  }

  /// 사용자가 고른 zip을 준비한다. 옆 `.sig`가 맞아야 하고(없으면 [UpdateFailReason.unsigned]) `.sha256`은 있으면 확인한다.
  /// 같은 곳의 `.sha256`은 무결성만 보여 주고 출처는 보여 주지 못한다. 안 버전이 지금보다 낮으면 준비가 거부한다.
  Future<void> prepareZip(String path) async {
    if (_applying || !canInstall || _phase == UpdatePhase.preparing) return;
    final name = path.split(RegExp(r'[\\/]')).last;
    await _prepare(() => StagedUpdate.zip(name), () async {
      final Uint8List zip;
      try {
        zip = await _readZip(path);
      } on UpdateFailure {
        rethrow;
      } catch (_) {
        throw const UpdateFailure(UpdateFailReason.files);
      }
      final sumText = await _readSum(path);
      if (sumText != null) {
        final want = parseSha256(sumText);
        if (want == null || await _sha256(zip) != want) throw const UpdateFailure(UpdateFailReason.checksum);
      }
      final sigText = await _readSig(path);
      if (sigText == null) throw const UpdateFailure(UpdateFailReason.unsigned);
      await _checkSignature(zip, sigText, _verifySignature);
      return zip;
    });
  }

  /// [describe]는 [obtain] 뒤에 부른다(받기 직전에 버전이 바뀔 수 있다).
  Future<void> _prepare(
    StagedUpdate Function() describe,
    Future<Uint8List> Function() obtain, {
    String Function()? signature,
  }) async {
    // 수동 설치가 먼저 끝나더라도 이전 조회 응답이 준비 상태를 덮지 못한다.
    ++_checkGeneration;
    final before = _phase == UpdatePhase.checking
        ? UpdatePhase.idle
        : _phase == UpdatePhase.ready
        ? (_found != null ? UpdatePhase.available : UpdatePhase.idle)
        : _phase;
    _phase = UpdatePhase.preparing;
    _progress = null;
    _installError = null;
    _staged = null;
    _notify();
    try {
      await _cleanup;
      final zip = await obtain();
      if (_disposed) return;
      _progress = null;
      _notify();
      final staged = describe();
      await _stage(installDir: installDir, zip: zip, version: staged.version, current: current);
      if (_disposed) return;
      if (signature != null) await _saveDownload(zip, signature());
      if (_disposed) return;
      _staged = staged;
      _phase = UpdatePhase.ready;
      _notify();
    } on UpdateFailure catch (e) {
      _logPrepareFailure(e.reason, e.detail);
      _fail(e.reason, before);
    } catch (e) {
      _logPrepareFailure(UpdateFailReason.files, e.runtimeType.toString());
      _fail(UpdateFailReason.files, before);
    }
  }

  /// 준비해 둔 업데이트를 적용한다: 서버를 끄고 교체 도우미를 띄운 뒤 앱을 끝낸다.
  /// 도우미를 띄우지 못하면 작업 폴더를 치우고 새 버전 있음(또는 처음 상태)으로 돌아간다.
  Future<void> apply() async {
    final staged = this.staged;
    if (staged == null || !canInstall || _applying) return;
    _applying = true;
    try {
      await _apply(staged);
    } finally {
      _applying = false;
    }
  }

  Future<void> _apply(StagedUpdate staged) async {
    try {
      final work = updateWorkDir(installDir);
      if (!ownsUpdateWork(installDir)) throw const UpdateFailure(UpdateFailReason.files);
      File('$work/applying').createSync(exclusive: true);
    } catch (_) {
      _fail(UpdateFailReason.files, UpdatePhase.ready);
      return;
    }
    // macOS는 켜진 채로 맞바꿀 수 있어, 서버(세션)를 끄기 전에 먼저 한다. 실패하면 세션이 그대로 남는다.
    if (isMac) {
      try {
        _swapBundle(installDir);
      } catch (e) {
        _log.append(['apply swap failed ${e is UpdateFailure ? e.detail : e.runtimeType} current=$current']);
        clearWorkDir(installDir);
        _staged = null;
        _fail(UpdateFailReason.swap, _found != null ? UpdatePhase.available : UpdatePhase.idle);
        return;
      }
    }
    // 사용자가 적용을 확인한 뒤에만 앱이 띄운 서버를 끈다.
    var stopped = false;
    try {
      stopped = await _stopServer();
    } on Object {
      stopped = false;
    }
    if (!stopped) {
      try {
        var marker = File('${updateWorkDir(installDir)}/applying');
        if (isMac) {
          // 재복원 도중 중단되어도 자동 정리가 이전 번들을 지우지 못하게 한다.
          marker = marker.renameSync('${updateWorkDir(installDir)}/restoring');
          _swapBundle(installDir);
        }
        marker.deleteSync();
      } on Object {
        _staged = null;
        _fail(isMac ? UpdateFailReason.swap : UpdateFailReason.files, UpdatePhase.failed);
        return;
      }
      _fail(UpdateFailReason.stop, UpdatePhase.ready);
      return;
    }
    _installError = null;
    try {
      await _launch(
        isMac ? macRelaunch(installDir, pid) : updateLaunch(installDir, staged.version, lang: currentLanguage.name),
      );
    } catch (e) {
      _log.append(['apply launch failed ${e.runtimeType} current=$current']);
      // macOS는 이미 새 앱으로 바뀌었다. 다시 켜기만 못 했으니 끝내고 사용자가 연다.
      if (isMac) return _quit();
      clearWorkDir(installDir);
      _staged = null;
      _fail(UpdateFailReason.launch, _found != null ? UpdatePhase.available : UpdatePhase.idle);
      return;
    }
    _quit();
  }

  void _logPrepareFailure(UpdateFailReason reason, String? detail) {
    _log.append(['prepare failed reason=${reason.name}${detail == null ? '' : ' detail=$detail'} current=$current']);
  }

  void _fail(UpdateFailReason reason, UpdatePhase back) {
    if (_disposed) return;
    _installError = reason;
    _phase = back == UpdatePhase.preparing ? UpdatePhase.idle : back;
    _progress = null;
    _notify();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    super.dispose();
  }
}
