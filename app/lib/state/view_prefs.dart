// 다시 켜도 남기는 화면 선택 (`app_settings.json` `board_list`, `right_panel`). 기본값이면 키를 쓰지 않는다.

abstract interface class ViewPrefsStore {
  /// 목록 보기면 true. 없으면 카드 보기.
  bool loadBoardList();
  Future<void> saveBoardList(bool v);

  /// 크게 보기 오른쪽 패널을 사용자가 접었으면 false, 폈으면 true. 없으면 null(창 폭으로 자동).
  bool? loadRightPanel();
  Future<void> saveRightPanel(bool? v);
}
