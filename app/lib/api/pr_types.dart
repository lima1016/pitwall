// PR·CI 칩 (DESIGN.md M6.5-3). Rust 정의: crates/pitwall-core/src/pr.rs

enum PrState { open, draft, merged, closed }

enum PrCi { pending, pass, fail }

class PrChip {
  const PrChip({
    required this.number,
    required this.title,
    required this.url,
    required this.state,
    this.ci,
    this.failed = 0,
    this.gitlab = false,
  });
  final int number;
  final String title;
  final String url;
  final PrState state;

  /// 체크가 없으면 null.
  final PrCi? ci;
  final int failed;

  /// GitLab MR(`!번호`). 실패 수를 세지 않는다.
  final bool gitlab;

  String get checksUrl => gitlab ? '$url/pipelines' : '$url/checks';

  /// `GET /api/sessions/{id}/pr`의 `pr`. 없거나 못 읽으면 null.
  static PrChip? parse(Object? v) {
    if (v is! Map) return null;
    final number = v['number'];
    final url = v['url'];
    final state = PrState.values.asNameMap()[v['state']];
    final gitlab = v['gitlab'] == true;
    // 사내 GitLab은 http를 허용한 계정일 수 있다.
    final web = url is String && (url.startsWith('https://') || (gitlab && url.startsWith('http://')));
    if (number is! int || !web || state == null) return null;
    final failed = v['failed'];
    final title = v['title'];
    return PrChip(
      number: number,
      title: title is String ? title : '',
      url: url,
      state: state,
      ci: PrCi.values.asNameMap()[v['ci']],
      failed: failed is int ? failed : 0,
      gitlab: gitlab,
    );
  }
}
