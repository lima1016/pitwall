// 앱 알림 목록 (#273): worktree 정리 가능·정리 결과, 업데이트 있음·준비됨·실패·지난 결과, 빌드 결과 복사.
// 화면 아래 전체 폭 스낵바를 쓰지 않는다. 그리는 자리만 다르고 목록은 하나다:
// 펫을 켰으면 펫 머리 위(pet_overlay), 껐으면 사이드바 아래 펫 아이콘 위, 사이드바를 접었으면 접힌 띠 옆(notice_bubble).
// 한 번에 하나만 보이고 나머지는 차례로. 버튼이 있는 알림은 누르거나 닫을 때까지 남고,
// 글자만 있는 알림은 앞에 나온 뒤 [NoticeCenter.autoHide]가 지나면 닫힌다.

import 'dart:async';

import 'package:flutter/widgets.dart';

import '../i18n/strings.dart';

enum NoticeTone { info, ok, bad }

class NoticeAction {
  const NoticeAction(this.label, this.onPressed, {this.primary = false, this.id});
  final String label;
  final FutureOr<void> Function() onPressed;

  /// 채운 버튼. 아니면 테두리 버튼.
  final bool primary;

  /// 테스트용 key 꼬리 (`notice-<알림 id>-<id>`).
  final String? id;
}

class AppNotice {
  const AppNotice({
    required this.id,
    required this.title,
    this.subtitle,
    this.tone = NoticeTone.info,
    this.actions = const [],
    this.onClosed,
  });

  /// 같은 id를 다시 보이면 자리를 지키고 내용만 바뀐다.
  final String id;
  final String title;
  final String? subtitle;
  final NoticeTone tone;
  final List<NoticeAction> actions;

  /// 어떤 식으로든(버튼·닫기·시간) 목록에서 빠질 때 한 번.
  final VoidCallback? onClosed;

  bool get sticky => actions.isNotEmpty;
}

class NoticeCenter extends ChangeNotifier {
  NoticeCenter({this.autoHide = const Duration(seconds: 6)});

  final Duration autoHide;
  final List<AppNotice> _queue = [];
  Timer? _timer;
  bool _disposed = false;

  /// 지금 보이는 알림. 없으면 null.
  AppNotice? get current => _queue.isEmpty ? null : _queue.first;

  /// 보이는 것을 포함한 남은 알림 수.
  int get pending => _queue.length;

  void show(AppNotice n) {
    if (_disposed) return;
    final i = _queue.indexWhere((e) => e.id == n.id);
    // 새 글자 알림은 버튼 있는 알림보다 앞에 선다: 결과가 묻히지 않고, 시간이 지나면 버튼 있는 알림이 돌아온다.
    final sticky = n.sticky ? -1 : _queue.indexWhere((e) => e.sticky);
    final at = i >= 0 ? i : (sticky >= 0 ? sticky : _queue.length);
    if (i >= 0) {
      _queue[i] = n;
    } else {
      _queue.insert(at, n);
    }
    if (at == 0) _arm();
    notifyListeners();
  }

  void close(String id) {
    final i = _queue.indexWhere((e) => e.id == id);
    if (i < 0) return;
    final n = _queue.removeAt(i);
    n.onClosed?.call();
    if (_disposed) return;
    if (i == 0) _arm();
    notifyListeners();
  }

  /// 버튼: 먼저 닫고 동작을 부른다(동작이 새 알림을 띄울 수 있다).
  Future<void> press(AppNotice n, NoticeAction a) async {
    close(n.id);
    await a.onPressed();
  }

  /// 앞에 나온 알림이 글자만 있으면 시간을 잰다.
  void _arm() {
    _timer?.cancel();
    _timer = null;
    final n = current;
    if (n == null || n.sticky) return;
    _timer = Timer(autoHide, () {
      if (identical(current, n)) close(n.id);
    });
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    super.dispose();
  }
}

/// 앱 전체(대화상자 포함)가 같은 목록을 찾는 곳. MaterialApp `builder`에서 Navigator 위에 둔다.
class NoticeScope extends InheritedNotifier<NoticeCenter> {
  const NoticeScope({super.key, required NoticeCenter notices, required super.child}) : super(notifier: notices);

  /// 다시 그리기를 걸고 찾는다(그리는 쪽).
  static NoticeCenter? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<NoticeScope>()?.notifier;

  /// 다시 그리기 없이 찾는다(버튼·콜백 쪽).
  static NoticeCenter? read(BuildContext context) => context.getInheritedWidgetOfExactType<NoticeScope>()?.notifier;
}

/// [NoticeCenter]를 만들고 버린다. 앱 하나에 하나.
class NoticeHost extends StatefulWidget {
  const NoticeHost({super.key, required this.child, this.saveFailed, this.autoHide = const Duration(seconds: 6)});
  final Widget child;
  final Duration autoHide;
  final ValueNotifier<bool>? saveFailed;

  @override
  State<NoticeHost> createState() => _NoticeHostState();
}

class _NoticeHostState extends State<NoticeHost> {
  late final NoticeCenter _notices = NoticeCenter(autoHide: widget.autoHide);

  @override
  void initState() {
    super.initState();
    widget.saveFailed?.addListener(_report);
    if (widget.saveFailed?.value == true) _report();
  }

  @override
  void didUpdateWidget(NoticeHost oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.saveFailed != widget.saveFailed) {
      oldWidget.saveFailed?.removeListener(_report);
      widget.saveFailed?.addListener(_report);
      _report();
    }
  }

  void _report() {
    const id = 'settings-save-failed';
    if (widget.saveFailed?.value == true) {
      _notices.show(AppNotice(id: id, title: L.settingsSaveFailed, tone: NoticeTone.bad));
    } else {
      _notices.close(id);
    }
  }

  @override
  void dispose() {
    widget.saveFailed?.removeListener(_report);
    _notices.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => NoticeScope(notices: _notices, child: widget.child);
}
