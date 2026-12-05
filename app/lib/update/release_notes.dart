// 버전마다 사용자에게 알릴 새 기능 (DESIGN.md M6.6 "새 기능").
// 내용은 앱에 넣은 `assets/release_notes.json` 하나(최신 먼저, 최근 [ReleaseNote.kept]개)다. 인터넷을 쓰지 않는다.
// 릴리스 PR에서 그 버전 문장을 넣고, 같은 파일로 GitHub 릴리스 본문도 만든다(release.yml).

import 'dart:convert';

import 'package:flutter/foundation.dart' show ChangeNotifier;
import 'package:flutter/services.dart' show rootBundle;

import '../i18n/strings.dart';
import 'release.dart' show ReleaseVersion;
import 'version.dart';

/// 문장 하나. [head]면 첫 실행 카드 앞줄에 먼저 보인다.
class NoteItem {
  const NoteItem({required this.ko, required this.en, this.head = false});
  final String ko, en;
  final bool head;

  /// 지금 언어의 문장.
  String get text => currentLanguage == AppLanguage.en ? en : ko;
}

/// 한 버전의 새 기능과 고친 것.
class ReleaseNote {
  const ReleaseNote({required this.version, required this.date, this.features = const [], this.fixes = const []});
  final String version;

  /// `2026-12-04`.
  final String date;
  final List<NoteItem> features, fixes;

  /// 앱에 남기는 버전 수. 그 전 버전은 GitHub 릴리스 페이지로 안내한다.
  static const kept = 5;

  /// 이전 버전을 보는 곳 (브라우저로 연다, 앱은 접속하지 않는다).
  static const releasesUrl = 'https://github.com/lima1016/pitwall/releases';

  /// JSON 배열을 푼다. 형식이 틀린 항목은 버리고, 버전 형식이 맞는 것만, 최신 먼저 [kept]개까지.
  static List<ReleaseNote> parseList(String text) {
    Object? json;
    try {
      json = jsonDecode(text);
    } on FormatException {
      return const [];
    }
    if (json is! List) return const [];
    List<NoteItem> items(Object? v) => [
      if (v is List)
        for (final e in v)
          if (e is Map && e['ko'] is String && e['en'] is String)
            NoteItem(ko: e['ko'] as String, en: e['en'] as String, head: e['head'] == true),
    ];
    final notes = [
      for (final e in json)
        if (e is Map && e['version'] is String && ReleaseVersion.parse(e['version'] as String) != null)
          ReleaseNote(
            version: e['version'] as String,
            date: e['date'] is String ? e['date'] as String : '',
            features: items(e['features']),
            fixes: items(e['fixes']),
          ),
    ]..sort((a, b) => ReleaseVersion.parse(b.version)!.compareTo(ReleaseVersion.parse(a.version)!));
    return notes.take(kept).toList();
  }
}

/// 앱에 넣은 새 기능 파일을 읽는다. 없거나 깨졌으면 빈 목록(카드·기록이 없을 뿐 앱은 그대로).
Future<List<ReleaseNote>> loadReleaseNotes() async {
  try {
    return ReleaseNote.parseList(await rootBundle.loadString('assets/release_notes.json'));
  } on Object {
    return const [];
  }
}

/// 마지막으로 본 새 기능 버전 저장소 (`app_settings.json`의 `whats_new_seen`).
abstract interface class WhatsNewStore {
  String? loadWhatsNewSeen();
  Future<void> saveWhatsNewSeen(String version);
}

/// 업데이트 뒤 처음 켤 때 한 번 보일 새 기능. 카드와 설정 창 "업데이트" 점이 [unseen]을 듣는다.
class WhatsNew extends ChangeNotifier {
  /// [firstRun]은 설정 파일이 아직 없던 실행(새로 설치). 그때는 카드를 띄우지 않고 지금 버전을 본 것으로 적는다.
  /// 본 버전이 없는데 설정 파일은 있으면(이 기능 전 버전에서 올라옴) 지금 버전 것만 보인다.
  WhatsNew({required this.notes, required this.store, required bool firstRun, this.current = appVersion}) {
    final cur = ReleaseVersion.parse(current);
    final seenText = store.loadWhatsNewSeen();
    final seen = seenText == null ? null : ReleaseVersion.parse(seenText);
    if (cur == null) {
      pending = const [];
    } else if (seen == null) {
      pending = firstRun ? const [] : notes.where((n) => n.version == current).toList();
      if (firstRun) store.saveWhatsNewSeen(current);
    } else {
      pending = notes.where((n) {
        final v = ReleaseVersion.parse(n.version)!;
        return v > seen && !(v > cur);
      }).toList();
    }
    from = pending.length > 1 ? seenText : null;
  }

  final List<ReleaseNote> notes;
  final WhatsNewStore store;
  final String current;

  /// 아직 안 본 버전 (최신 먼저). 비면 카드가 없다.
  late final List<ReleaseNote> pending;

  /// 여러 버전을 건너뛰었으면 마지막으로 본 버전 (`0.4.0 → 0.6.0`), 아니면 null.
  late final String? from;

  /// 카드 앞줄 수. 나머지는 숫자로만.
  static const cardLines = 4;

  /// 카드 앞줄: 최신 버전의 [NoteItem.head]부터, 모자라면 표시 없는 것으로 [cardLines]개까지.
  List<NoteItem> get headline {
    final all = [for (final n in pending) ...n.features];
    return [...all.where((i) => i.head), ...all.where((i) => !i.head)].take(cardLines).toList();
  }

  /// 앞줄에 못 들어간 새 기능 수.
  int get moreCount => pending.fold(0, (a, n) => a + n.features.length) - headline.length;

  /// 고친 것 수 (문장은 기록에서만).
  int get fixCount => pending.fold(0, (a, n) => a + n.fixes.length);

  bool _seen = false;

  /// 아직 보지 않은 새 기능이 있다 (카드, 업데이트 칸 점).
  bool get unseen => pending.isNotEmpty && !_seen;

  /// 카드 [확인]·[✕]·[모두 보기], 또는 설정 창 업데이트 칸을 열었을 때: 카드와 점을 없애고 다시 띄우지 않는다.
  Future<void> dismiss() async {
    if (!unseen) return;
    _seen = true;
    notifyListeners();
    await store.saveWhatsNewSeen(current);
  }
}
