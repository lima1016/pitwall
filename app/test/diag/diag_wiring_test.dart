// 멈춤 원인을 재는 곳이 진단 기록([diag])에 이어져 있는지. 기록 중이 아니면 세지 않는다.

import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/api/pty.dart';
import 'package:pitwall_app/diag/diag_recorder.dart';
import 'package:pitwall_app/diag/isolate_beat.dart';
import 'package:pitwall_app/notify/desktop_shell.dart';
import 'package:pitwall_app/settings/app_settings.dart';

import '../api/pty_test.dart' show FakeView, Wire, b64;

const _env = DiagEnv(appVersion: '0.0.0', os: 'test', locale: 'ko_KR', dpr: 1);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDown(diag.stop);

  test('터미널 쓰기(term)', () {
    final hub = PtyHub();
    hub.connected(Wire().send);
    final v = FakeView();
    hub.subscribe('t1', v);
    hub.handleOutput('t1', b64('before'));
    diag.start(_env);
    hub.handleOutput('t1', b64('hello'));
    expect(v.text, 'beforehello');
    expect(diag.debugWorkCount(DiagWork.term), 1);
  });

  test('다시 연결: 보던 터미널이 있을 때만 reconnect로 센다', () {
    final hub = PtyHub();
    diag.start(_env);
    hub.connected(Wire().send); // 첫 연결
    hub.disconnected();
    hub.connected(Wire().send); // 보던 터미널 없음
    hub.subscribe('t1', FakeView());
    hub.disconnected();
    hub.connected(Wire().send);
    expect(diag.debugEventCount(DiagEvent.reconnect), 1);
    expect(diag.stop()!.reconnects, 1);
  });

  test('IME 값 처리 시간은 input으로 잰다는 것을 measure로 확인', () {
    diag.start(_env);
    expect(diag.measure(DiagWork.input, () => 1), 1);
    expect(diag.debugWorkCount(DiagWork.input), 1);
  });

  test('보조 isolate 박자: 띄우고 멈춰도 예외가 없고, 멈춘 뒤에는 알리지 않는다', () async {
    final lags = <int>[];
    final stop = startIsolateBeat((_, lag) => lags.add(lag));
    await Future<void>.delayed(const Duration(milliseconds: 300));
    stop();
    final n = lags.length;
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(lags.length, n);
  });

  test('설정 파일 읽기(io)', () {
    final dir = Directory.systemTemp.createTempSync('pitwall-diag-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}${Platform.pathSeparator}settings.json')..writeAsStringSync(jsonEncode({'theme': 'dark'}));
    final store = SettingsStore(file);
    store.loadTheme();
    diag.start(_env);
    expect(store.loadTheme(), ThemeChoice.dark);
    expect(diag.debugWorkCount(DiagWork.io), 1);
  });

  test('창 끌기·위 가장자리 크기 바꾸기 시작(drag)', () async {
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(const MethodChannel(WindowChrome.channelName), (_) async => null);
    addTearDown(() => messenger.setMockMethodCallHandler(const MethodChannel(WindowChrome.channelName), null));
    final chrome = WindowChrome();
    await chrome.drag();
    diag.start(_env);
    await chrome.drag();
    await chrome.resizeTop();
    expect(diag.debugEventCount(DiagEvent.drag), 2);
  });
}
