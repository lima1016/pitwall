// 고주사율 화면(90Hz 이상)에서 움직이는 펫이 화면 갱신 몇 번에 한 장 그릴지 정한다.
// Windows Flutter는 장마다 창 전체를 다시 그려서, 144Hz에서 갱신마다 그리면 회사 PC GPU를 약 30% 썼다
// (2026-12-16 기록, 초당 장수에 비례). 초당 60장 이상은 남기고 고른 간격으로 건너뛴다.
// 다음 장은 타이머로 "건너뛸 갱신 수 + 0.25 갱신" 뒤에 요청해 그다음 갱신에 맞춘다. 타이머가 거칠면(runner가
// 1ms 타이머를 못 얻음) 간격이 어긋나므로, 그런 일이 잦으면 실행 동안 건너뛰기를 끄고 갱신마다 그린다.

/// 펫 하나의 간격 검사. 건너뛰기를 끄는 것은 모든 펫에 같다([irregular]).
class PetPacer {
  /// 간격이 자주 어긋나 건너뛰기를 끈 상태(앱 실행 동안).
  static bool irregular = false;

  /// 검사 묶음 크기와, 한 묶음에서 이만큼 넘게 어긋나면 끈다.
  static const window = 20;
  static const maxBad = 4;

  /// 화면 갱신 몇 번에 한 장을 그릴지. 90Hz 미만·모름·[irregular]면 1(갱신마다).
  static int stepFor(double hz) => irregular || hz < 90 ? 1 : (hz / 60).floor();

  /// 한 장을 그린 뒤 다음 장을 요청하기까지 기다릴 시간. 건너뛰지 않으면 null(바로 요청).
  static Duration? waitFor(double hz) {
    final step = stepFor(hz);
    if (step <= 1) return null;
    return Duration(microseconds: ((step - 1 + 0.25) * 1e6 / hz).round());
  }

  int _checks = 0;
  int _bad = 0;

  /// 기다렸다 그린 장과 그 앞 장의 간격 [interval]을 본다. 기대 간격에서 반 갱신 넘게 벗어나면 어긋남.
  void check(Duration interval, double hz) {
    final step = stepFor(hz);
    if (step <= 1) return;
    final period = 1e6 / hz;
    if ((interval.inMicroseconds - step * period).abs() > period / 2) _bad++;
    if (++_checks < window) return;
    if (_bad > maxBad) irregular = true;
    _checks = 0;
    _bad = 0;
  }
}
