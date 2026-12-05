// 새 기능 파일과 첫 실행 카드에 보일 버전 고르기 (DESIGN.md M6.6 "새 기능").

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/update/release.dart' show ReleaseVersion;
import 'package:pitwall_app/update/release_notes.dart';
import 'package:pitwall_app/update/version.dart';

class MemoryWhatsNewStore implements WhatsNewStore {
  MemoryWhatsNewStore([this.seen]);
  String? seen;
  final saved = <String>[];

  @override
  String? loadWhatsNewSeen() => seen;

  @override
  Future<void> saveWhatsNewSeen(String version) async {
    seen = version;
    saved.add(version);
  }
}

NoteItem item(String t, {bool head = false}) => NoteItem(ko: t, en: t, head: head);

ReleaseNote note(String v, {int features = 1, int fixes = 0, int heads = 0}) => ReleaseNote(
  version: v,
  date: '2026-12-01',
  features: [for (var i = 0; i < features; i++) item('$v-f$i', head: i < heads)],
  fixes: [for (var i = 0; i < fixes; i++) item('$v-x$i')],
);

void main() {
  group('앱에 넣은 assets/release_notes.json', () {
    final text = File('assets/release_notes.json').readAsStringSync();
    final raw = jsonDecode(text) as List;
    final notes = ReleaseNote.parseList(text);

    test('맨 위가 지금 앱 버전이다 (버전을 올리면 그 버전 문장을 넣어야 한다)', () {
      expect(notes.first.version, appVersion);
    });

    test('버린 항목 없이 최신 먼저, 최근 ${ReleaseNote.kept}개까지만', () {
      expect(raw.length, notes.length);
      expect(raw.length, lessThanOrEqualTo(ReleaseNote.kept));
      expect([for (final e in raw) (e as Map)['version']], [for (final n in notes) n.version]);
    });

    test('버전마다 날짜와 문장이 있고, 문장은 한국어·영어 둘 다 있다', () {
      for (final e in raw.cast<Map>()) {
        expect(e['date'], matches(RegExp(r'^\d{4}-\d{2}-\d{2}$')), reason: '${e['version']}');
        final all = [...(e['features'] as List), ...(e['fixes'] as List)].cast<Map>();
        expect(all, isNotEmpty, reason: '${e['version']}');
        for (final i in all) {
          expect((i['ko'] as String).trim(), isNotEmpty);
          expect((i['en'] as String).trim(), isNotEmpty);
        }
      }
    });
  });

  group('parseList', () {
    test('깨진 JSON·배열이 아니면 빈 목록', () {
      expect(ReleaseNote.parseList('{'), isEmpty);
      expect(ReleaseNote.parseList('{}'), isEmpty);
    });

    test('버전 형식이 틀리거나 문장이 반쪽인 것은 버리고, 최신 먼저 정렬해 ${ReleaseNote.kept}개까지', () {
      final list = [
        for (final v in ['0.1.0', '0.10.0', '0.2.0', 'x', '0.9.0', '0.3.0', '0.4.0'])
          {
            'version': v,
            'date': '2026-12-01',
            'features': [
              {'ko': '가', 'en': 'a', 'head': true},
              {'ko': '나만'},
            ],
          },
      ];
      final notes = ReleaseNote.parseList(jsonEncode(list));
      expect([for (final n in notes) n.version], ['0.10.0', '0.9.0', '0.4.0', '0.3.0', '0.2.0']);
      expect(notes.first.features.single.head, isTrue);
    });
  });

  group('WhatsNew', () {
    final notes = [note('0.6.0', features: 6, fixes: 2, heads: 2), note('0.5.0', features: 3, fixes: 1, heads: 3), note('0.4.0')];

    test('새로 설치한 첫 실행: 카드 없이 지금 버전을 본 것으로 적는다', () {
      final store = MemoryWhatsNewStore();
      final w = WhatsNew(notes: notes, store: store, firstRun: true, current: '0.6.0');
      expect(w.pending, isEmpty);
      expect(store.saved, ['0.6.0']);
    });

    test('이 기능 전 버전에서 올라옴(본 버전 없음, 설정 파일 있음): 지금 버전만', () {
      final store = MemoryWhatsNewStore();
      final w = WhatsNew(notes: notes, store: store, firstRun: false, current: '0.6.0');
      expect([for (final n in w.pending) n.version], ['0.6.0']);
      expect(w.from, isNull);
      expect(store.saved, isEmpty);
    });

    test('이미 본 버전이면 없다', () {
      final w = WhatsNew(notes: notes, store: MemoryWhatsNewStore('0.6.0'), firstRun: false, current: '0.6.0');
      expect(w.pending, isEmpty);
    });

    test('여러 버전을 건너뛰면 본 버전 다음부터 지금까지, 제목은 본 버전 → 지금', () {
      final w = WhatsNew(notes: notes, store: MemoryWhatsNewStore('0.4.0'), firstRun: false, current: '0.6.0');
      expect([for (final n in w.pending) n.version], ['0.6.0', '0.5.0']);
      expect(w.from, '0.4.0');
    });

    test('지금 버전보다 높은 문장은 보이지 않는다', () {
      final w = WhatsNew(notes: notes, store: MemoryWhatsNewStore('0.4.0'), firstRun: false, current: '0.5.0');
      expect([for (final n in w.pending) n.version], ['0.5.0']);
      expect(w.from, isNull);
    });

    test('앞줄은 head부터 최대 4개, 나머지 새 기능 수와 고침 수', () {
      final w = WhatsNew(notes: notes, store: MemoryWhatsNewStore('0.4.0'), firstRun: false, current: '0.6.0');
      expect([for (final i in w.headline) i.ko], ['0.6.0-f0', '0.6.0-f1', '0.5.0-f0', '0.5.0-f1']);
      expect(w.moreCount, 6 + 3 - 4);
      expect(w.fixCount, 3);
    });

    test('unseen은 dismiss 전까지, dismiss는 한 번만 알리고 적는다', () async {
      final store = MemoryWhatsNewStore('0.5.0');
      final w = WhatsNew(notes: notes, store: store, firstRun: false, current: '0.6.0');
      var told = 0;
      w.addListener(() => told++);
      expect(w.unseen, isTrue);
      await w.dismiss();
      await w.dismiss();
      expect(w.unseen, isFalse);
      expect(told, 1);
      expect(store.saved, ['0.6.0']);
      expect(WhatsNew(notes: notes, store: MemoryWhatsNewStore('0.6.0'), firstRun: false, current: '0.6.0').unseen, isFalse);
    });

    test('dismiss는 지금 버전을 본 것으로 적는다', () async {
      final store = MemoryWhatsNewStore('0.4.0');
      await WhatsNew(notes: notes, store: store, firstRun: false, current: '0.6.0').dismiss();
      expect(store.seen, '0.6.0');
    });

    test('지금 버전 형식이 이상하면 아무것도 보이지 않는다', () {
      expect(ReleaseVersion.parse('dev'), isNull);
      final w = WhatsNew(notes: notes, store: MemoryWhatsNewStore('0.4.0'), firstRun: false, current: 'dev');
      expect(w.pending, isEmpty);
    });
  });
}
