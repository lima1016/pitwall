// 차례 기록 (DESIGN.md 4.10). Rust 정의: crates/pitwall-core/src/session/turn.rs

/// 마지막 테스트 결과. [none]: 코드를 고쳤는데 테스트를 돌리지 않았다.
enum TurnTest { pass, fail, ran, none }

/// 세션의 차례 요약 (서버 `Session.turn`). 쉬거나 끝났고 테스트·고친 파일이 있을 때만 온다.
class TurnSummary {
  const TurnSummary({required this.test, required this.files});

  /// 없으면 테스트를 안 돌렸고 코드도 안 고쳤다(문서·설정만).
  final TurnTest? test;
  final int files;

  static TurnSummary? parse(Object? v) {
    if (v is! Map) return null;
    final test = TurnTest.values.asNameMap()[v['test']];
    final files = v['files'];
    if ((test == null && v['test'] != null) || files is! int || files < 0) return null;
    return TurnSummary(test: test, files: files);
  }

  @override
  bool operator ==(Object other) => other is TurnSummary && other.test == test && other.files == files;

  @override
  int get hashCode => Object.hash(test, files);
}
