// M6.9 관리 API (DESIGN.md 9장 M6.9 "API"). 파싱은 관대하게, REST는 가짜 HttpServer로 경로·본문을 본다.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/api/client.dart';
import 'package:pitwall_app/api/maintenance.dart';
import 'package:pitwall_app/api/runtime.dart';

const token = 'maint-token-0123456789';

void main() {
  group('파싱', () {
    test('디스크 재기: 모르는 id는 버리고 빠진 숫자는 0', () {
      final scan = DiskScan.parse({
        'days': 14,
        'items': [
          {
            'id': 'claude_cache',
            'root': r'C:\Users\u\.claude',
            'total_bytes': 2048,
            'total_files': 3,
            'removable_bytes': 1024,
            'removable_files': 2,
            'protected_files': 0,
          },
          {'id': 'pitwall_backups', 'root': null},
          {'id': 'future_item', 'total_bytes': 9},
          'garbage',
        ],
      });
      expect(scan.days, 14);
      expect(scan.items.map((i) => i.id), [DiskItemId.claudeCache, DiskItemId.pitwallBackups]);
      final cache = scan.items.first;
      expect(cache.root, r'C:\Users\u\.claude');
      expect((cache.totalBytes, cache.totalFiles, cache.removableBytes, cache.removableFiles), (2048, 3, 1024, 2));
      final backups = scan.items.last;
      expect(backups.root, isNull);
      expect((backups.totalBytes, backups.removableFiles, backups.protectedFiles), (0, 0, 0));
    });

    test('기간별 셈(by_days)을 읽고, 다른 기간으로 바꾼 결과를 서버 없이 만든다', () {
      final scan = DiskScan.parse({
        'days': 1,
        'items': [
          {
            'id': 'temp',
            'total_bytes': 900,
            'total_files': 9,
            'removable_bytes': 600,
            'removable_files': 6,
            'protected_files': 0,
            'by_days': [
              {'days': 1, 'removable_bytes': 600, 'removable_files': 6, 'protected_files': 0},
              {'days': 3, 'removable_bytes': 300, 'removable_files': 3, 'protected_files': 1},
              'garbage',
            ],
          },
        ],
      });
      final t = scan.items.single;
      expect(t.byDays.keys, [1, 3]);
      final three = scan.forDays(3)!;
      expect(three.days, 3);
      final t3 = three.items.single;
      expect((t3.removableBytes, t3.removableFiles, t3.protectedFiles), (300, 3, 1));
      expect((t3.totalBytes, t3.totalFiles, t3.root), (900, 9, t.root));
      // 그 기간 셈이 없는 항목이 있으면(옛 서버) 서버에 다시 물어야 한다.
      expect(scan.forDays(5), isNull);
    });

    test('approximate: 상한에 걸려 멈춘 줄만 켜지고, 없으면 false. 기간을 바꿔도 남는다', () {
      final scan = DiskScan.parse({
        'days': 1,
        'items': [
          {
            'id': 'temp',
            'approximate': true,
            'by_days': [
              {'days': 1},
              {'days': 3},
            ],
          },
          {
            'id': 'claude_cache',
            'by_days': [
              {'days': 1},
              {'days': 3},
            ],
          },
        ],
      });
      expect(scan.items.map((i) => i.approximate), [true, false]);
      expect(scan.forDays(3)!.items.map((i) => i.approximate), [true, false]);
    });

    test('체크포인트·대화 기록 줄은 history_days 기간으로, 나머지는 days 기간으로 바꾼다', () {
      Map<String, Object?> row(String id, List<int> days) => {
        'id': id,
        'by_days': [
          for (final d in days) {'days': d, 'removable_files': d, 'removable_bytes': d * 10},
        ],
      };
      final scan = DiskScan.parse({
        'days': 1,
        'history_days': 7,
        'items': [row('temp', [1, 3, 5]), row('claude_transcripts', [1, 3, 5, 7])],
      });
      expect(scan.historyDays, 7);
      expect(DiskItemId.claudeCheckpoints.usesHistory && DiskItemId.claudeTranscripts.usesHistory, isTrue);
      expect(DiskItemId.temp.usesHistory, isFalse);
      final next = scan.forDays(3, historyDays: 5)!;
      expect((next.days, next.historyDays), (3, 5));
      expect(next.items.map((i) => i.removableFiles), [3, 5]);
      expect(scan.forDays(1, historyDays: 7)!.items.last.removableFiles, 7);
      expect(DiskScan.parse({'items': <Object?>[]}).historyDays, 7, reason: '옛 서버: 기본 7');
    });

    test('id 이름은 서버 값과 오간다', () {
      for (final id in DiskItemId.values) {
        expect(DiskItemId.parse(id.wire), id);
      }
      expect(DiskItemId.claudeTranscripts.wire, 'claude_transcripts');
      expect(DiskItemId.parse('codex_transcripts'), DiskItemId.codexTranscripts);
      expect(DiskItemId.codexTranscripts.usesHistory, isTrue, reason: '대화·되돌리기 묶음, 기간은 history_days');
    });

    test('정리 결과', () {
      final r = CleanReport.parse({'removed_files': 5, 'removed_bytes': 50, 'skipped_in_use': 1});
      expect((r.removedFiles, r.removedBytes, r.skippedInUse, r.skippedProtected), (5, 50, 1, 0));
      expect(CleanReport.parse(null).removedFiles, 0);
    });


    test('서버 상태', () {
      final s = ServerStatus.parse({
        'pid': 77,
        'uptime_secs': 3600,
        'sessions_live': 2,
        'sessions_ended': 1,
        'ptys_live': 1,
        'ptys_exited': 4,
        'ring_bytes': 900,
      });
      expect((s.pid, s.uptimeSecs, s.sessionsLive, s.sessionsEnded), (77, 3600, 2, 1));
      expect((s.ptysLive, s.ptysExited, s.ringBytes), (1, 4, 900));
      expect(ServerStatus.parse('x').pid, 0);
    });
  });

  group('REST', () {
    late HttpServer server;
    late PitwallApi api;
    final seen = <(String, String, Object?)>[];
    Object? reply;
    var status = HttpStatus.ok;

    setUp(() async {
      seen.clear();
      status = HttpStatus.ok;
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((r) async {
        final text = await utf8.decoder.bind(r).join();
        expect(r.headers.value(HttpHeaders.authorizationHeader), 'Bearer $token');
        seen.add((r.method, r.requestedUri.toString().replaceFirst(RegExp(r'^http://[^/]+'), ''), text.isEmpty ? null : jsonDecode(text)));
        r.response.statusCode = status;
        r.response.headers.contentType = ContentType.json;
        r.response.write(jsonEncode(reply));
        await r.response.close();
      });
      api = PitwallApi(RuntimeInfo(port: server.port, token: token, pid: 1));
    });

    tearDown(() => server.close(force: true));

    test('재기·정리·상태 경로와 본문', () async {
      reply = {'days': 5, 'items': <Object?>[]};
      expect((await api.diskScan(5)).days, 5);
      reply = {'removed_files': 2};
      final r = await api.cleanDisk({DiskItemId.temp, DiskItemId.claudeCache}, 7);
      expect(r.removedFiles, 2);
      reply = {'pid': 9};
      expect((await api.serverStatus()).pid, 9);

      expect(seen[0].$1, 'GET');
      expect(seen[0].$2, '/api/maintenance/disk?days=5&history_days=7');
      expect(seen[1].$1, 'POST');
      expect(seen[1].$2, '/api/maintenance/disk/clean');
      final body = seen[1].$3 as Map;
      expect(body['days'], 7);
      expect(body['history_days'], 7);
      expect((body['ids'] as List).toSet(), {'claude_cache', 'temp'});
      expect(seen[2].$2, '/api/status');
    });

    test('다시 재기를 누를 때만 refresh=1 (서버 45초 캐시를 건너뛴다)', () async {
      reply = {'days': 1, 'items': <Object?>[]};
      await api.diskScan(1);
      await api.diskScan(1, refresh: true);
      expect(seen[0].$2, '/api/maintenance/disk?days=1&history_days=7');
      expect(seen[1].$2, '/api/maintenance/disk?days=1&history_days=7&refresh=1');
    });

    test('체크포인트·대화 기록 기간(history_days)을 재기와 정리에 같이 보낸다', () async {
      reply = {'days': 3, 'history_days': 5, 'items': <Object?>[]};
      expect((await api.diskScan(3, historyDays: 5)).historyDays, 5);
      reply = {'removed_files': 0};
      await api.cleanDisk({DiskItemId.claudeTranscripts}, 3, historyDays: 5);
      expect(seen[0].$2, '/api/maintenance/disk?days=3&history_days=5');
      expect((seen[1].$3 as Map)['history_days'], 5);
    });

    test('409면 서버 문구를 담은 ApiException', () async {
      status = HttpStatus.conflict;
      reply = {'error': 'another disk scan or cleanup is running'};
      await expectLater(
        api.diskScan(7),
        throwsA(isA<ApiException>().having((e) => e.statusCode, 'status', 409)),
      );
    });
  });
}
