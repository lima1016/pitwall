// 크게 보기 정보 줄의 PR/MR 칸 상태 (DESIGN.md 9장 M6.5-3).
// 묻는 때는 탭을 열 때(같은 탭은 1분 안에 다시 묻지 않는다)와 ↻뿐. 타이머 없음.
// 쓰기(PR 만들기)는 누를 때 한 번만 보내고 다시 보내지 않는다.

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../api/client.dart';
import '../api/pr_types.dart';
import '../api/types.dart';

/// 서버 호출과 세션 입력. 테스트는 바꿔 끼운다.
abstract class PrBackend {
  /// 서버에 연결돼 있는가. 아니면 묻지 않는다(칸도 비어 있다).
  bool get ready;

  Future<SessionPr> load(Session s);
  Future<SessionPr> create(Session s, {required String base, required String title, required String body, required bool draft});
  Future<String> log(Session s, String job);

  /// 세션 터미널에 그대로 입력한다. 보냈으면 true.
  bool input(Session s, String data);
}

class PrEntry {
  const PrEntry({this.value, this.at, this.loading = false, this.error});
  final SessionPr? value;
  final DateTime? at;
  final bool loading;
  final String? error;
}

/// 같은 탭을 다시 열어도 이 시간 안이면 묻지 않는다.
const prRecheckAfter = Duration(minutes: 1);

/// [세션에 보내기]에서 붙여 넣은 뒤 Enter까지 기다리는 시간 (붙여넣기 감지와 섞이지 않게).
const prSendEnterDelay = Duration(milliseconds: 300);

class PrStore extends ChangeNotifier {
  PrStore(this._backend, {DateTime Function()? now}) : _now = now ?? DateTime.now;
  final PrBackend _backend;
  final DateTime Function() _now;
  final _entries = <String, PrEntry>{};

  /// CI 실패 상자가 열린 세션 key. 한 번에 하나.
  String? boxFor;

  PrEntry? entry(String key) => _entries[key];

  /// 탭을 열 때. 1분 안에 물었거나 묻는 중이면 아무것도 하지 않는다.
  void ensure(Session s) {
    final e = _entries[s.key];
    if (e != null && (e.loading || (e.at != null && _now().difference(e.at!) < prRecheckAfter))) return;
    unawaited(refresh(s));
  }

  /// ↻. 묻는 중이면 겹쳐 보내지 않는다.
  Future<void> refresh(Session s) async {
    final key = s.key;
    final old = _entries[key];
    if ((old?.loading ?? false) || !_backend.ready) return;
    _entries[key] = PrEntry(value: old?.value, at: old?.at, loading: true);
    notifyListeners();
    try {
      final v = await _backend.load(s);
      _entries[key] = PrEntry(value: v, at: _now());
    } catch (e) {
      _entries[key] = PrEntry(value: old?.value, at: _now(), error: _message(e));
    }
    notifyListeners();
  }

  /// 초안 창의 [푸시하고 올리기]/[올리기]. 실패면 오류 문구, 성공이면 null.
  Future<String?> create(Session s, {required String base, required String title, required String body, required bool draft}) async {
    try {
      final v = await _backend.create(s, base: base, title: title, body: body, draft: draft);
      _entries[s.key] = PrEntry(value: v, at: _now());
      notifyListeners();
      return null;
    } catch (e) {
      // 결과를 모르면(시간 초과 등) 다시 만들지 않고 찾기만 다시 한다.
      if (e is ApiException && e.statusCode == 504 || e is TimeoutException) unawaited(refresh(s));
      return _message(e);
    }
  }

  Future<String> log(Session s, String job) => _backend.log(s, job);

  void openBox(String? key) {
    if (boxFor == key) return;
    boxFor = key;
    notifyListeners();
  }

  /// [세션에 보내기]: 지시와 로그를 붙여 넣고 잠시 뒤 Enter. 줄은 LF(Claude Code의 줄바꿈)로만.
  Future<bool> sendToSession(Session s, String text) async {
    final body = text.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    if (!_backend.input(s, body)) return false;
    await Future<void>.delayed(prSendEnterDelay);
    return _backend.input(s, '\r');
  }

  static String _message(Object e) => e is ApiException ? e.toString() : e is TimeoutException ? 'timeout' : '$e';
}

/// 실제 서버로 묻는 [PrBackend].
class ApiPrBackend implements PrBackend {
  ApiPrBackend(this._api, this._input);
  final PitwallApi? Function() _api;
  final bool Function(Session s, String data) _input;

  PitwallApi get _a => _api() ?? (throw StateError('not connected'));

  @override
  bool get ready => _api() != null;

  @override
  Future<SessionPr> load(Session s) => _a.sessionPr(s.key);

  @override
  Future<SessionPr> create(Session s, {required String base, required String title, required String body, required bool draft}) =>
      _a.createPr(s.key, base: base, title: title, body: body, draft: draft);

  @override
  Future<String> log(Session s, String job) => _a.prLog(s.key, job);

  @override
  bool input(Session s, String data) => _input(s, data);
}
