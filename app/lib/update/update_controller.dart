// 앱 안 업데이트 상태 (DESIGN.md M6.6). 설정 창 "업데이트" 줄과 상단 바 알약이 같이 본다.
// 자동 확인(`update_check`, 기본 켬)은 시작 5초 뒤 한 번, 그 뒤 6시간마다. 끄면 [지금 확인]을 누르기 전에는 접속하지 않는다.
// 설치는 사용자가 확인창에서 [업데이트]를 눌렀을 때만 한다.

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../settings/app_settings.dart';
import 'release.dart';
import 'version.dart';

enum UpdatePhase { idle, checking, upToDate, available, failed }

class UpdateController extends ChangeNotifier {
  UpdateController({
    required SettingsStore store,
    ReleaseVersion? current,
    String? installDir,
    bool? installable,
    this._fetch = httpFetch,
    this._launch = systemLaunch,
    VoidCallback? quit,
  }) : _store = store,
       current = current ?? ReleaseVersion.parse(appVersion)!,
       installDir = installDir ?? File(Platform.resolvedExecutable).parent.path,
       canInstall = installable ?? canSelfUpdate(Platform.resolvedExecutable),
       _quit = quit ?? (() => exit(0)),
       _autoCheck = store.loadUpdateCheck();

  static const autoCheckDelay = Duration(seconds: 5);
  static const autoCheckEvery = Duration(hours: 6);

  final SettingsStore _store;
  final ReleaseVersion current;

  /// 앱 exe 폴더 = 설치 폴더.
  final String installDir;

  /// 설치 스크립트로 깔았을 때만 true. 아니면 [업데이트]가 비활성이다.
  final bool canInstall;

  final ReleaseFetcher _fetch;
  final UpdateLauncher _launch;
  final VoidCallback _quit;

  bool _autoCheck;
  bool get autoCheck => _autoCheck;

  UpdatePhase _phase = UpdatePhase.idle;
  UpdatePhase get phase => _phase;

  ReleaseVersion? _available;

  /// 설치할 수 있는 새 버전. [phase]가 available일 때만 있다.
  ReleaseVersion? get available => _phase == UpdatePhase.available ? _available : null;

  bool _launchFailed = false;

  /// 마지막 설치 실행이 실패했다.
  bool get launchFailed => _launchFailed;

  Timer? _timer;
  bool _disposed = false;

  Future<void> setAutoCheck(bool on) async {
    if (on == _autoCheck) return;
    _autoCheck = on;
    _notify();
    await _store.saveUpdateCheck(on);
  }

  /// 앱 시작 때 한 번 부른다. 5초 뒤 한 번, 그 뒤 [autoCheckEvery]마다 확인한다.
  /// 타이머는 늘 하나뿐이라 그 사이에는 하는 일이 없다. 자동 확인이 꺼져 있거나, 확인 중이거나,
  /// 새 버전을 이미 찾았으면 그 차례는 건너뛴다(타이머가 울릴 때마다 다시 본다).
  void scheduleAutoCheck() => _arm(autoCheckDelay);

  void _arm(Duration after) {
    _timer?.cancel();
    if (_disposed) return;
    _timer = Timer(after, () {
      if (_disposed) return;
      if (_autoCheck && _phase != UpdatePhase.checking && _phase != UpdatePhase.available) checkNow();
      _arm(autoCheckEvery);
    });
  }

  /// 설정과 상관없이 한 번 확인한다. 확인 중이면 무시한다.
  Future<void> checkNow() async {
    if (_phase == UpdatePhase.checking) return;
    _phase = UpdatePhase.checking;
    _notify();
    final r = await checkForUpdate(current: current, fetch: _fetch);
    if (_disposed) return;
    switch (r) {
      case UpdateAvailable(:final version):
        _available = version;
        _phase = UpdatePhase.available;
      case UpToDate():
        _phase = UpdatePhase.upToDate;
      case CheckFailed():
        _phase = UpdatePhase.failed;
    }
    _notify();
  }

  /// 설치 창을 띄우고 앱을 끝낸다. 띄우지 못하면 앱은 그대로 둔다.
  Future<void> install() async {
    final v = available;
    if (v == null || !canInstall) return;
    _launchFailed = false;
    try {
      await _launch(updateLaunch(v, installDir));
    } catch (_) {
      _launchFailed = true;
      _notify();
      return;
    }
    _quit();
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
