// Jira 알림 상태 (DESIGN.md M6.5-J1). BoardController가 갖고, /ws 이벤트를 넘겨받는다.
// 타이머 없음: 서버가 확인하고, 여기서는 받은 것을 들고 배지·목록·토스트에 넘긴다.

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../api/jira_types.dart';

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

  /// 새 알림 묶음을 받는 쪽 (DesktopNotifier).
  void Function(List<JiraNotice> batch)? onNew;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  /// 연결될 때·계정이 바뀔 때. 실패하면 조용히 그대로 둔다.
  Future<void> reload(JiraApi? api) async {
    _api = api;
    if (api == null) return;
    try {
      hasJira = await api.hasJiraAccount();
      if (hasJira) {
        final o = await api.jiraNotices();
        // 응답을 기다리는 사이 이벤트가 먼저 왔으면 그쪽이 새것이다. 목록은 합치고 번호가 큰 쪽을 쓴다.
        final known = {for (final n in notices) n.key};
        notices = [...notices, ...o.notices.where((n) => !known.contains(n.key))].take(50).toList();
        if (o.seq >= seq) {
          seq = o.seq;
          unread = o.unread;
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

  void onNotice(JiraNotice n) {
    hasJira = true;
    notices = [n, ...notices.where((x) => x.key != n.key)].take(50).toList();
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

  /// 알림 목록이 실제로 보였을 때. 안 읽은 게 없으면 요청하지 않는다.
  void markRead() {
    final api = _api;
    if (unread == 0 || api == null) return;
    unread = 0;
    _notify();
    unawaited(api.jiraMarkRead(seq).catchError((Object _) {}));
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
