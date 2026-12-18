// 차례 기록 (DESIGN.md 4.10). Rust 정의: crates/pitwall-core/src/session/turn.rs

/// 명령 결과. [none]은 요약에서만: 파일은 고쳤는데 테스트를 돌리지 않았다.
enum TurnTest { pass, fail, ran, none }

/// 세션의 차례 요약 (서버 `Session.turn`). 쉬거나 끝났고 테스트·고친 파일이 있을 때만 온다.
class TurnSummary {
  const TurnSummary({required this.test, required this.files});
  final TurnTest test;
  final int files;

  static TurnSummary? parse(Object? v) {
    if (v is! Map) return null;
    final test = TurnTest.values.asNameMap()[v['test']];
    final files = v['files'];
    if (test == null || files is! int || files < 0) return null;
    return TurnSummary(test: test, files: files);
  }

  @override
  bool operator ==(Object other) => other is TurnSummary && other.test == test && other.files == files;

  @override
  int get hashCode => Object.hash(test, files);
}

class TurnRun {
  const TurnRun(this.command, this.result);
  final String command;

  /// [TurnTest.none]은 오지 않는다.
  final TurnTest result;
}

/// `GET /api/sessions/:id/turn`.
class TurnLog {
  const TurnLog({
    this.tests = const [],
    this.files = const [],
    this.commands = const [],
    this.denied = const [],
    this.truncated = false,
  });
  final List<TurnRun> tests;
  final List<String> files;

  /// 테스트가 아닌 명령.
  final List<TurnRun> commands;
  final List<String> denied;
  final bool truncated;

  bool get isEmpty => tests.isEmpty && files.isEmpty && commands.isEmpty && denied.isEmpty;

  static TurnLog parse(Object? v) {
    if (v is! Map) return const TurnLog();
    List<TurnRun> runs(Object? list) => [
      if (list is List)
        for (final r in list)
          if (r is Map && r['command'] is String)
            TurnRun(r['command'] as String, TurnTest.values.asNameMap()[r['result']] ?? TurnTest.ran),
    ];
    List<String> texts(Object? list) => [
      if (list is List)
        for (final t in list)
          if (t is String) t,
    ];
    return TurnLog(
      tests: runs(v['tests']),
      files: texts(v['files']),
      commands: runs(v['commands']),
      denied: texts(v['denied']),
      truncated: v['truncated'] == true,
    );
  }
}
