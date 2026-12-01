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

    test('id 이름은 서버 값과 오간다', () {
      for (final id in DiskItemId.values) {
        expect(DiskItemId.parse(id.wire), id);
      }
      expect(DiskItemId.claudeTranscripts.wire, 'claude_transcripts');
    });

    test('정리 결과', () {
      final r = CleanReport.parse({'removed_files': 5, 'removed_bytes': 50, 'skipped_in_use': 1});
      expect((r.removedFiles, r.removedBytes, r.skippedInUse, r.skippedProtected), (5, 50, 1, 0));
      expect(CleanReport.parse(null).removedFiles, 0);
    });

    test('worktree 목록', () {
      final list = parseProjectWorktrees({
        'projects': [
          {
            'project_id': 'p1',
            'worktrees': [
              {'path': r'C:\git\app-feat', 'branch': 'feat', 'merged': true, 'dirty': false, 'live_session': true},
              {'path': r'C:\git\app-det', 'branch': null},
              {'branch': 'no-path'},
            ],
          },
          {'worktrees': []},
        ],
      });
      expect(list.length, 1);
      expect(list.single.projectId, 'p1');
      final w = list.single.worktrees;
      expect(w.length, 2);
      expect((w[0].branch, w[0].merged, w[0].dirty, w[0].liveSession), ('feat', true, false, true));
      expect((w[1].branch, w[1].merged), (null, false));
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

    test('재기·정리·worktree·상태 경로와 본문', () async {
      reply = {'days': 30, 'items': <Object?>[]};
      expect((await api.diskScan(30)).days, 30);
      reply = {'removed_files': 2};
      final r = await api.cleanDisk({DiskItemId.temp, DiskItemId.claudeCache}, 7);
      expect(r.removedFiles, 2);
      reply = {'projects': <Object?>[]};
      expect(await api.maintenanceWorktrees(), isEmpty);
      reply = {'pid': 9};
      expect((await api.serverStatus()).pid, 9);

      expect(seen[0].$1, 'GET');
      expect(seen[0].$2, '/api/maintenance/disk?days=30');
      expect(seen[1].$1, 'POST');
      expect(seen[1].$2, '/api/maintenance/disk/clean');
      final body = seen[1].$3 as Map;
      expect(body['days'], 7);
      expect((body['ids'] as List).toSet(), {'claude_cache', 'temp'});
      expect(seen[2].$2, '/api/maintenance/worktrees');
      expect(seen[3].$2, '/api/status');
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
