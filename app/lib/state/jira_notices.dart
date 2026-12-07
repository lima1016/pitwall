// Jira 알림 상태 (DESIGN.md M6.5-J1). BoardController가 갖고, /ws 이벤트를 넘겨받는다.
// 타이머 없음: 서버가 확인하고, 여기서는 받은 것을 들고 배지·목록·토스트에 넘긴다.

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../api/jira_types.dart';

/// 큰 화면에서 열 이슈 (Windows 알림 클릭·오른쪽 [Jira] 탭, spec §5.1). Jira 화면이 읽고 비운다.
class JiraOpenRequest {
  const JiraOpenRequest({this.siteId, this.issueKey, this.commentId, this.notices = false});
  final String? siteId;
  final String? issueKey;

  /// 멘션 알림이면 강조할 댓글.
  final String? commentId;

  /// 알림 화면으로 연다(아니면 "내 담당").
  final bool notices;
}

class JiraNotices extends ChangeNotifier {
  JiraApi? _api;
  bool _disposed = false;

  /// Jira 계정이 연결돼 있다. 아니면 [◆ Jira] 버튼·탭이 없다.
  bool hasJira = false;
  int unread = 0;

  /// 서버 알림 번호 (읽음 요청에 쓴다).
  int seq = 0;
  List<JiraNotice> notices = const [];
  List<JiraSiteStatus> sites = const [];

  /// 한 번의 확인에서 새로 온 알림 묶음 (`jira.unread`가 오면 비운다). 토스트에 쓴다.
  final List<JiraNotice> _batch = [];

  /// 아직 Jira 화면이 받지 않은 열기 요청.
  JiraOpenRequest? openRequest;

  /// 큰 화면에서 그 이슈를 열어 달라고 한다. 화면을 바꾸는 것은 부르는 쪽(`setView`)이다.
  void requestOpen(JiraOpenRequest r) {
    openRequest = r;
    _notify();
  }

  /// Jira 화면이 요청을 가져간다.
  JiraOpenRequest? takeOpenRequest() {
    final r = openRequest;
    openRequest = null;
    return r;
  }

  /// 새 알림 묶음을 받는 쪽 (DesktopNotifier).
  void Function(List<JiraNotice> batch)? onNew;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  // ---- 보내지 못한 읽음·숨기기 (2026-12-04) ----
  // 화면은 누른 대로 바로 바꾸고, 서버(127.0.0.1) 요청이 실패하면 여기 적어 둔다. 다시 연결될 때([reload]) 한 번 다시 보낸다.
  // 타이머로 다시 묻지 않는다. 앱을 끄면 잊는다(다음 실행은 서버 상태를 따른다).

  final _pendingRead = <String>{};
  final _pendingHide = <String>{};
  int? _pendingReadSeq;

  /// 테스트용: 아직 서버에 못 보낸 것이 있다.
  @visibleForTesting
  bool get hasPending => _pendingRead.isNotEmpty || _pendingHide.isNotEmpty || _pendingReadSeq != null;

  /// 적어 둔 것을 보낸다. 보낸 것만 지운다.
  Future<void> _flush(JiraApi api) async {
    Future<void> send(Future<void> Function() call, void Function() done) async {
      try {
        await call();
        done();
      } catch (_) {
        // 아직 끊겨 있다. 다음 연결 때 다시.
      }
    }

    if (_pendingHide.isNotEmpty) {
      final keys = [..._pendingHide];
      await send(() => api.jiraHideNotices(keys), () => _pendingHide.removeAll(keys));
    }
    if (_pendingReadSeq case final s?) {
      await send(() => api.jiraMarkRead(s), () {
        if (_pendingReadSeq == s) _pendingReadSeq = null;
      });
    }
    if (_pendingRead.isNotEmpty) {
      final keys = [..._pendingRead];
      await send(() => api.jiraReadNotices(keys), () => _pendingRead.removeAll(keys));
    }
  }

  /// 설정에서 계정을 더하거나 지운 횟수. 열려 있는 Jira 화면이 바뀌면 사이트 목록을 다시 받는다
  /// (설정 창은 Jira 화면 위에 열려 화면이 새로 만들어지지 않는다. 서버에 계정 이벤트는 없다).
  int accountsEpoch = 0;

  /// 계정을 더하거나 지웠을 때 (설정 → 연결된 계정). 알린 뒤 [reload]한다.
  Future<void> accountsChanged(JiraApi? api) {
    accountsEpoch++;
    _notify();
    return reload(api);
  }

  /// 그 Jira 계정(사이트)을 지웠다: 그 사이트의 알림·확인 상태·열기 요청을 뺀다. 서버도 같이 지운다.
  void forgetSite(String siteId) {
    final gone = notices.where((n) => n.siteId == siteId).toList();
    final wasUnread = gone.where(isUnread).length;
    notices = [
      for (final x in notices)
        if (x.siteId != siteId) _fix(x),
    ];
    unread = (unread - wasUnread).clamp(0, unread);
    sites = [for (final s in sites) if (s.siteId != siteId) s];
    _batch.removeWhere((n) => n.siteId == siteId);
    _looked.removeAll(gone.map((n) => n.key));
    if (openRequest?.siteId == siteId) openRequest = null;
    _notify();
  }

  /// 연결될 때·계정이 바뀔 때. 실패하면 조용히 그대로 둔다. 보내지 못한 읽음·숨기기를 먼저 보낸다.
  Future<void> reload(JiraApi? api) async {
    _api = api;
    if (api == null) return;
    try {
      hasJira = await api.hasJiraAccount();
      if (hasJira) {
        await _flush(api);
        final o = await api.jiraNotices();
        // 아직 못 보낸 숨기기는 빼고, 못 보낸 읽음은 읽음으로 본다(서버 수에서도 뺀다).
        var stillUnread = 0;
        final fresh = <JiraNotice>[];
        for (final n in o.notices) {
          final pending = _pendingHide.contains(n.key) || _pendingRead.contains(n.key);
          if (pending && n.read == false) stillUnread++;
          if (_pendingHide.contains(n.key)) continue;
          fresh.add(_pendingRead.contains(n.key) ? n.copyWith(read: true) : n);
        }
        // 응답을 기다리는 사이 이벤트가 먼저 왔으면 그쪽이 새것이다. 목록은 합치고 번호가 큰 쪽을 쓴다.
        final known = {for (final n in notices) n.key};
        notices = [...notices, ...fresh.where((n) => !known.contains(n.key))].take(50).toList();
        if (o.seq >= seq) {
          seq = o.seq;
          unread = _pendingReadSeq != null ? 0 : (o.unread - stillUnread).clamp(0, o.unread);
          sites = o.sites;
        }
      } else {
        notices = const [];
        unread = 0;
        sites = const [];
      }
    } catch (_) {
      return;
    }
    _notify();
  }

  /// 안 읽은 알림인지. 서버가 `read`를 주면 그것을, 옛 서버면 앞쪽 [unread]개를 안 읽음으로 본다.
  bool isUnread(JiraNotice n) {
    final r = n.read;
    if (r != null) return !r;
    final i = notices.indexWhere((x) => x.key == n.key);
    return i >= 0 && i < unread;
  }

  /// 알림 목록을 보고 나갈 때 그 목록에 있던 알림 (메모리만, 앱을 다시 켜면 비운다).
  final _looked = <String>{};

  /// 새 알림: 안 읽었고 지난번 목록을 본 뒤에 들어온 것. 파란 줄은 이것만 (2026-12-05 사용자 요청).
  bool isNew(JiraNotice n) => isUnread(n) && !_looked.contains(n.key);

  /// 알림 목록을 떠날 때: 지금 있는 알림은 더 이상 새것이 아니다. 읽음은 바꾸지 않는다.
  /// 목록이 사라지는 중에 부르므로 알리지 않는다(다음에 그릴 때 반영).
  void looked() => _looked.addAll(notices.map((n) => n.key));

  /// 그 알림만 읽음 (M6.5-J2: 누른 알림, 줄의 [읽음]). 안 읽은 것일 때만 서버에 보낸다.
  void markOne(String key) {
    final api = _api;
    final n = notices.where((x) => x.key == key).firstOrNull;
    if (n == null || !isUnread(n)) return;
    notices = [for (final x in notices) x.key == key ? x.copyWith(read: true) : _fix(x)];
    if (unread > 0) unread--;
    _notify();
    if (api != null) unawaited(api.jiraReadNotices([key]).catchError((Object _) => _pendingRead.add(key)));
  }

  /// 이번 서버 실행 동안 목록에서 뺀다. 읽음도 같이 (본 것 기록은 그대로라 다시 알리지 않는다).
  void hide(String key) => hideAll([key]);

  /// [모두 지우기]: 여러 알림을 한 번에 뺀다. 목록에 있는 것만 한 요청으로 보낸다.
  /// 서버가 실패하면 되돌리지 않고 적어 두었다가 다시 연결될 때 보낸다.
  void hideAll(Iterable<String> keys) {
    final api = _api;
    final want = keys.toSet();
    final gone = [
      for (final x in notices)
        if (want.contains(x.key)) x,
    ];
    if (gone.isEmpty) return;
    final wasUnread = gone.where(isUnread).length;
    notices = [
      for (final x in notices)
        if (!want.contains(x.key)) _fix(x),
    ];
    unread = (unread - wasUnread).clamp(0, unread);
    _notify();
    final sent = [for (final x in gone) x.key];
    if (api != null) unawaited(api.jiraHideNotices(sent).catchError((Object _) => _pendingHide.addAll(sent)));
  }

  /// 옛 서버(`read` 없음)의 알림에 지금 읽음 상태를 적어 둔다. 목록 순서가 바뀌어도 맞게.
  JiraNotice _fix(JiraNotice x) => x.read != null ? x : x.copyWith(read: !isUnread(x));

  void onNotice(JiraNotice n) {
    hasJira = true;
    notices = [n.read == null ? n.copyWith(read: false) : n, ...notices.where((x) => x.key != n.key).map(_fix)].take(50).toList();
    _batch.add(n);
    _notify();
  }

  void onUnread(int count, {int seq = 0, List<JiraSiteStatus>? sites}) {
    unread = count;
    if (seq > this.seq) this.seq = seq;
    if (sites != null) this.sites = sites;
    if (_batch.isNotEmpty) {
      final batch = List<JiraNotice>.of(_batch);
      _batch.clear();
      onNew?.call(batch);
    }
    _notify();
  }

  /// [모두 읽음]. 안 읽은 게 없으면 요청하지 않는다.
  void markRead() {
    final api = _api;
    if (unread == 0 || api == null) return;
    unread = 0;
    notices = [for (final x in notices) x.read == false ? x.copyWith(read: true) : x];
    _notify();
    final s = seq;
    unawaited(
      api.jiraMarkRead(s).catchError((Object _) {
        final p = _pendingReadSeq;
        _pendingReadSeq = p == null || s > p ? s : p;
      }),
    );
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
