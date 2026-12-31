// 한국어 화면 문구. 예전 웹 ko.ts와 같은 말을 썼다(웹은 2026-12-02 지움).
// 모양은 strings.dart의 `Strings`이고, 영어는 같은 키로 en.dart에 있다.

import '../api/accounts_types.dart';
import '../api/maintenance.dart';
import '../api/project_types.dart' show CleanBlock;
import '../api/ship_types.dart' show ShipOperation;
import '../api/team_types.dart' show DeliveryState;
import '../api/types.dart';
import '../platform.dart';
import 'strings.dart';

/// 한국어 사전. 테스트는 기대값을 이것으로 쓴다 (테스트 기본 언어가 한국어다).
const ko = KoStrings();

class KoStrings extends Strings {
  const KoStrings();
  @override
  String get diagEventManual => '직접 표시';
  @override
  String get diagEventIme => '한글 입력';
  @override
  String get diagEventScreen => '화면 깨짐';
  @override
  String get diagEventInput => '입력 지연';
  @override
  String get diagEventMissing => '미응답';
  @override
  String get diagEventStall => '화면 멈춤';
  @override
  String get diagEventRender => '렌더링 지연';
  @override
  String get diagEventCpu => 'CPU 부하';
  @override
  String get diagEventMemory => '메모리 증가';
  @override
  String get diagEventSession => '세션 오류';
  @override
  String get diagEventReconnect => '재연결';
  @override
  String get diagEventReset => '터미널 초기화';
  @override
  String get diagEventDuplicate => '중복 전송 의심';
  @override
  String get diagEventDiverged => '조합 불일치';
  @override
  String get diagEventDropped => '입력 연결 해제';
  @override
  String get diagEventJump => '커서 줄 이동';
  @override
  String get diagEventMismatch => '크기 불일치';
  @override
  String get diagEventBounce => '크기 튐';
  @override
  String get diagEventFramework => '화면 예외';
  @override
  String get diagEventAsyncError => '비동기 예외';
  @override
  String get diagEventApi => '서버 요청 실패';
  @override
  String get diagEventSlowApi => '서버 요청 지연';
  @override
  String get diagEventRestart => '서버 교체';
  @override
  String get diagEventGap => '측정 공백';
  @override
  @override
  String get diagEventQueue => '입력 큐 초과';
  @override
  String get diagEventFocus => '포커스 변경';
  @override
  String get diagEventResize => '창 크기 변경';
  @override
  String get diagEventLaunch => '세션 시작';
  @override
  String get diagSessions => '세션 진단';
  @override
  String get diagSessionHelp => '직접 실행한 세션의 상태가 바뀌면 표시합니다. 실패 전 30초와 이후 최대 15초를 자동으로 표시합니다.';
  @override
  String get diagWaitFailed => '종료 확인 실패';
  @override
  String get diagStopRequested => '중지 요청';
  @override
  String get diagConversation => '대화 종료 신호';
  @override
  String get diagExitCode => '종료 코드';
  @override
  String get diagDetails => '성능 상세';
  @override
  String get diagEventExit => '세션 종료';
  @override
  String get diagEventOutput => '출력 후 프레임 지연';
  @override
  String get diagReplay => '터미널 재현';
  @override
  String get diagDetail => '정밀';
  @override
  String get diagDaily => '일상';
  @override
  String get diagUnknown => '측정 불가';
  @override
  String get diagDetailRate => '정밀 · 1초';
  @override
  String get diagDailyRate => '일상 · 5초';
  @override
  String get diagReplayHelp => '터미널 재현 · 1초 간격 · 종료 시 원본 출력 별도 저장';
  @override
  String get diagModeHelp => '장시간은 일상, 짧은 재현은 정밀을 사용하세요. 아래 터미널 출력을 켜면 재현 모드로 바뀝니다.';
  @override
  String get diagShortcut => '기록 중 상단의 [문제 표시]를 누르면 전 30초와 후 15초를 함께 기록합니다. 좁은 창에서는 깃발을 누르세요.';
  @override
  String get diagWaiting => '두 번째 표본을 기다리는 중 · 이 PC에서 사용할 수 없는 항목은 제외됩니다.';
  @override
  String get diagAppCpu => '앱 CPU';
  @override
  String get diagAppMem => '앱 메모리';
  @override
  String get diagGpu => '앱 GPU';
  @override
  String get diagServerCpu => '서버 CPU';
  @override
  String get diagTreeCpu => '하위 CPU';
  @override
  String get diagTreeMem => '하위 메모리';
  @override
  String get diagUnits => '최근 30초 · GPU는 가장 바쁜 엔진 · 메모리는 전용 할당량';
  @override
  String diagSlow(Object a, Object b, Object c, Object d) => '느린 프레임 $a/$b · 멈춤 $c · 첫 출력 최대 ${d}ms';
  @override
  String diagInput(Object a, Object b, Object c) => '한글 조합 불일치 $a · 크기 불일치 $b · 재연결 $c';
  @override
  String get diagMark => '문제 표시';
  @override
  String diagMarkHint(Object a) =>
      '${isMac ? 'Control + Option' : 'Ctrl + Alt'} + F12 · 표시 $a건 · 이후 15초까지 기록을 유지하세요.';
  @override
  String diagSaved(Object a) => '저장 완료 · $a';
  @override
  String get diagSaveFail => '저장 실패 · 폴더 권한과 디스크 공간을 확인하세요.';
  @override
  String get diagNotice => 'ZIP에는 익명 수치와 사건 분류만 담습니다. 원본 출력은 제외하며 다음 비교용 수치를 같은 폴더에 저장합니다.';
  @override
  String get diagSaving => '저장 중';
  @override
  String get diagExport => '진단 ZIP 내보내기';
  @override
  String get diagOpen => '저장 폴더 열기';
  @override
  String diagOpenFail(Object a) => '폴더를 열 수 없습니다. $a';
  @override
  String get diagCpuDelta => '앱 CPU(%p)';
  @override
  String get diagMemoryDelta => '최대 메모리(MB)';
  @override
  String get diagFrameDelta => '느린 프레임(%p)';
  @override
  String get diagEchoDelta => '첫 출력 p95(ms)';
  @override
  String get diagStallDelta => '최대 멈춤(ms)';
  @override
  String diagPrevious(Object a, Object b) => '이전 내보내기 $a → $b · 작업량과 기록 시간이 다를 수 있음';
  @override
  String diagSessionSummary(Object a, Object b, Object c) => '기록 $a · 문제 표시 $b건 · 자동 사건 $c건';
  @override
  String diagEchoSummary(Object a, Object b, Object c, Object d) => '첫 출력 $a회 · 최대 ${b}ms · 2초 이상 $c회 · 출력 후 다음 프레임 최대 ${d}ms';
  @override
  String diagAvgCpu(Object a) => '전체 앱 CPU 평균 $a%';
  @override
  String get diagNoGpu => '앱 GPU 측정 불가';
  @override
  String diagOmitted(Object a, Object b) => '보관 한도 초과 · 이전 표본과 사건 $a개 · 이전 표시 $b개 제외';
  @override
  String diagMarker(Object a, Object b, Object c) => '$a  $b · 표본 $c개';
  @override
  String get diagStallHint => '멈춤 구간의 앱 CPU 시간과 UI 작업 시간을 함께 확인하세요.';
  @override
  String get diagResizeHint => '크기 변경과 터미널 초기화가 겹쳤는지 확인하세요.';
  @override
  String get diagEchoHint => '첫 출력은 입력 반영을 보장하지 않습니다. 다른 출력이나 무응답도 가능합니다.';
  @override
  String get diagReportHint => '시각은 기록 시작부터의 경과 시간입니다. 측정할 수 없는 수치는 -1입니다. GPU는 앱에서 가장 바쁜 엔진의 사용률입니다. 프로세스 묶음은 서버 직계 자식 기준으로 세션과 일치하지 않을 수 있습니다.';

  @override
  final connConnecting = '연결 중…';
  @override
  final connReconnecting = '연결 끊김. 다시 연결하는 중…';
  @override
  final connDown = '서버 없음';

  @override
  final serverDownTitle = '서버가 실행 중이 아닙니다';
  @override
  final serverDownHint = '터미널에서 pitwall을 실행한 뒤 다시 시도하세요.';
  @override
  final retry = '다시 시도';
  @override
  final reasonNoRuntime = 'runtime.json을 찾지 못했습니다.';
  @override
  final reasonBadRuntime = 'runtime.json을 읽을 수 없습니다.';
  @override
  final reasonUnreachable = '서버에 연결할 수 없습니다.';
  @override
  final reasonUnauthorized = '서버가 연결을 거부했습니다 (인증 실패).';

  @override
  final projectsTitle = '프로젝트';
  @override
  final projectsAll = '전체 세션';
  @override
  final projectsUnclassified = '미분류';

  @override
  final boardEmptyTitle = '아직 세션이 없습니다';
  @override
  final boardEmpty = 'pitwall에서 새 세션을 시작하세요. Claude Code를 연결해 두면 아무 터미널에서 띄운 세션도 여기에 나타납니다.';
  @override
  final boardEmptyFilteredTitle = '이 프로젝트에는 아직 없습니다';
  @override
  final boardEmptyFiltered = '이 프로젝트의 세션이 없습니다.';

  @override
  final cardPermission = '실행하려는 작업';
  @override
  final cardNoBranch = '브랜치 없음';
  @override
  final prCiPending = 'CI 진행 중';
  @override
  final prCiPass = 'CI 통과';
  @override
  String prCiFail(int n) => n > 0 ? 'CI 실패 $n' : 'CI 실패';
  @override
  final prMerged = '합쳐짐';
  @override
  final prClosed = '닫힘';
  @override
  final prRefresh = '다시 확인';

  @override
  final focusNewTab = '새 세션 (메인 폴더에서 바로 시작)';
  @override
  final detailWorkspace = '작업 위치';
  @override
  final detailBranch = '브랜치';

  // 크게 보기 (웹 focus.*)
  @override
  final focusDisconnected = 'pitwall 연결이 끊겼습니다. 다시 연결될 때까지 터미널 입력이 멈춥니다.';
  @override
  final focusFinished = '세션이 끝났습니다. 마지막 화면입니다.';
  @override
  final focusInputLost = '입력이 세션에 전달되지 않습니다. 세션을 끝내고 새로 시작하세요.';
  @override
  final focusRestart = '새로 시작';
  @override
  final answerInTerminal = '세션을 열어 터미널에서 답하세요.';

  // 크게 보기 이동과 제자리 분할
  @override
  final moveToSplit = '분할로 옮기기';
  @override
  final splitRight = '오른쪽';
  @override
  final splitLeft = '왼쪽';
  @override
  final splitDown = '아래';
  @override
  final splitUp = '위';
  @override
  final paneNewWorktree = '새 세션';

  // 권한 응답 (웹 permission.*)
  @override
  final permAllow = '허용';
  @override
  final permDeny = '거부';
  @override
  final permDenyReason = 'Claude에게 전할 사유 (선택)';
  @override
  final permDenyPlaceholder = '예: 대신 npm ci를 쓰세요';
  @override
  final permDenySubmit = '거부하기';
  @override
  final permCancel = '취소';
  @override
  final permSending = '보내는 중…';
  @override
  final permGone = '이미 처리된 요청입니다. 아직 묻고 있으면 터미널에서 답하세요.';
  @override
  String permFailed(String m) => '응답을 보내지 못했습니다: $m';

  // 세션 중지·지우기 (웹 session.*)
  @override
  final sessionStop = '세션 중지';
  @override
  final sessionStopping = '중지하는 중…';
  @override
  String stopConfirm(String name) => '"$name" 세션을 중지하고 카드를 지울까요?';
  @override
  final stopConfirmButton = '중지';
  @override
  final dontAskAgain = '다시 묻지 않기';
  @override
  String stopFailed(String m) => '세션을 중지하지 못했습니다: $m';
  @override
  final sessionDismiss = '보드에서 지우기';
  @override
  final tabClose = '탭 닫기';
  @override
  final tabCloseDismiss = '닫고 보드에서 지우기';
  @override
  final tabCopyPath = '작업 위치 경로 복사';
  @override
  final tabRename = '이름 바꾸기';
  @override
  final tabRenameSave = '저장';
  @override
  final tabRenameTooLong = '40자까지';
  @override
  String renameFailed(String m) => '이름을 바꾸지 못했습니다: $m';
  @override
  final groupNew = '새 그룹';
  @override
  final groupNewEllipsis = '새 그룹…';
  @override
  final groupMoveTo = '그룹으로 옮기기';
  @override
  final groupOut = '그룹에서 빼기';
  @override
  final groupUngroup = '그룹 풀기';
  @override
  String groupFailed(String m) => '그룹을 바꾸지 못했습니다: $m';
  @override
  final teamNew = '새 팀';
  @override
  final teamName = '팀 이름';
  @override
  final teamCreate = '만들기';
  @override
  final teamAddMember = '팀원';
  @override
  final teamDelete = '팀 지우기';
  @override
  String teamDeleteConfirm(String name, List<String> ended) => ended.isEmpty
      ? '"$name" 팀을 지웁니다.'
      : '"$name" 팀을 지우고 팀원 ${ended.length}명(${ended.join(', ')})의 세션을 끝냅니다.';
  @override
  final teamLeave = '팀에서 빼기';
  @override
  final teamNameInvalid = '1~40자';
  @override
  final teamNameDuplicate = '같은 이름의 팀이 있습니다';
  @override
  final teamTooMany = '프로젝트당 20개까지';
  @override
  final teamInOther = '이미 다른 팀에 있습니다';
  @override
  final teamEnded = '끝난 세션입니다';
  @override
  final teamNotIn = '팀에 없는 세션입니다';
  @override
  final teamJoinFailed = '세션은 떴지만 팀에 넣지 못했습니다';
  @override
  String teamFailed(String m) => '팀을 바꾸지 못했습니다: $m';
  @override
  final teamBackToChannel = '채널';
  @override
  final teamMe = '나';
  @override
  final teamSend = '보내기';
  @override
  String get teamSeparate => '팀원마다 별도 worktree 만들기';
  @override
  String get teamLeaderSwitch => '리더 두기';
  @override
  String get teamLeaderName => '리더';
  @override
  String teamPlanTasks(int n) => '작업 $n개';
  @override
  String teamPlanNewMembers(int n) => '새 팀원 $n명';
  @override
  String get teamPlanNew => '새로';
  @override
  String get teamPlanStart => '시작';
  @override
  String get teamPlanCancel => '취소';
  @override
  String get teamPlanHint => '고칠 점은 아래에';
  @override
  String get teamPlanStarted => '시작함';
  @override
  String get teamNoPlan => '계획 없음';
  @override
  String teamTaskNo(int n) => '작업 $n';
  @override
  String get teamAskOther => '다른 답';
  @override
  String get teamTasks => '작업';
  @override
  String get teamTasksEmpty => '시작하면 여기 표시됩니다';
  @override
  String get teamTaskDone => '완료';
  @override
  String get teamTaskRunning => '작업 중';
  @override
  String get teamTaskAsking => '답 기다림';
  @override
  String get teamTaskFailed => '실패';
  @override
  String get teamPausedReason => '연속 20건 또는 60초 30건 초과';
  @override
  String get routeAll => '전체';
  @override
  String get routeNote => '채널에만 기록';
  @override
  String get routeChoose => '받는 사람 선택';
  @override
  String get routeAuto => '멘션 자동 선택';
  @override
  String get routeFixed => '대상 고정';
  @override
  String get routeInvalid => '받는 사람 확인';
  @override
  String get routeHelp => '멘션을 수정하거나 수신자를 직접 선택하세요';
  @override
  String get routePlaceholder => '지시를 입력하세요 (@로 팀원 호출)';
  @override
  String get routeKeys => 'Enter 보내기    Shift + Enter 줄바꿈';
  @override
  String get teamFind => '대화 검색';
  @override
  String get teamRetry => '대화를 불러오지 못했습니다. 다시 시도';
  @override
  String get teamRoster => '팀원 상태';
  @override
  String get teamConflict => '같은 파일 편집 중';
  @override
  String get teamQueue => '대기 목록';
  @override
  String get teamEmptyQueue => '대기 중인 메시지가 없습니다';
  @override
  String get teamSaveTemplate => '팀 구성 저장';
  @override
  String get teamRestoreTemplate => '저장한 구성으로 시작';
  @override
  String get teamSaveInfo => '이름, 역할, 프로필을 이 기기에 저장합니다. 같은 이름은 덮어씁니다.';
  @override
  String get teamSaved => '팀 구성을 저장했습니다';
  @override
  String get teamRoleEdit => '역할 변경';
  @override
  String get teamInline => '채널에서 터미널 열기';
  @override
  String teamWaitingCount(int count) => '전달 대기 $count건';
  @override
  String get teamRestoreInfo => '팀원마다 새 세션을 엽니다. 이전 대화는 복원되지 않습니다.';
  @override
  String get teamNext => '다음 지시부터 변경 사항을 알립니다.';
  @override
  String get teamSource => '원래 지시';
  @override
  String get teamNeeds => '확인 필요';
  @override
  String get teamSaveFailed => '구성을 저장하지 못했습니다';
  @override
  String get teamQueueFail => '대기 목록이 변경됐거나 불러올 수 없습니다.';
  @override
  String get teamNoHits => '일치하는 메시지가 없습니다';
  @override
  String get teamTemplateDelete => '저장한 구성 삭제';
  @override
  String get teamUnsent => '입력 확인';
  @override
  String teamDelivery(DeliveryState s) => switch (s) {
    DeliveryState.pasted => '미제출',
    DeliveryState.cancelled => '취소',
    DeliveryState.delivered => '제출 완료',
    DeliveryState.queued => '대기',
    DeliveryState.held => '응답 대기',
    DeliveryState.dropped => '못 받음',
    DeliveryState.unknown => '',
  };
  @override
  String teamClock(DateTime t) =>
      '${t.hour < 12 ? '오전' : '오후'} ${(t.hour + 11) % 12 + 1}:${t.minute.toString().padLeft(2, '0')}';
  @override
  String teamJoined(String name) => '$name 님이 들어왔습니다';
  @override
  String teamLeft(String name) => '$name 님이 나갔습니다';
  @override
  final teamPlanNewLabel = '새 팀원';
  @override
  final teamPlanAdd = '팀원';
  @override
  final teamPlanAddName = '이름';
  @override
  final teamPlanAddDuty = '맡을 일 (선택)';
  @override
  final teamPlanAddOk = '넣기';
  @override
  final teamPlanReplan = '다시 짜기';
  @override
  final teamPlanReplanHint = '리더가 팀원에 맞춰 다시 짭니다';
  @override
  String teamReplanText(List<String> removed, List<String> added) {
    final parts = [
      if (removed.isNotEmpty) '${removed.join(', ')} ${added.isEmpty ? '빼기' : '빼고'}',
      if (added.isNotEmpty) '${added.join(', ')} 추가',
    ];
    return '팀원 조정: ${parts.join(' ')}. 이 팀원으로 계획을 다시 내라.';
  }
  @override
  final teamStampLeft = '나감';
  @override
  final teamStampEnded = '끝남';
  @override
  String teamMemberEnded(String name) => '$name 님이 끝났습니다';
  @override
  final teamIdle = '쉬는 중';
  @override
  String teamEditing(String file) => '$file 고치는 중…';
  @override
  String teamReading(String file) => '$file 읽는 중…';
  @override
  final teamRunning = '명령 돌리는 중…';
  @override
  final teamSearching = '찾는 중…';
  @override
  final teamWorkingNow = '작업 중…';
  @override
  final teamMemberTitle = '팀원 추가';
  @override
  final teamMemberRole = '역할';
  @override
  final teamMemberName = '이름';
  @override
  final teamMemberDuty = '맡을 일';
  @override
  final teamMemberFace = '프로필 그림';
  @override
  final teamMemberAdd = '추가';
  @override
  final teamRoleCustom = '직접 쓰기';
  @override
  final teamRoles = const [
    ('프론트', '화면과 버튼 쪽만 고친다. 서버 코드는 건드리지 않는다.'),
    ('백엔드', '서버와 API만 고친다. 화면 코드는 건드리지 않는다.'),
    ('리뷰어', '코드를 고치지 않고 읽는다. 버그와 빠진 테스트를 알려 준다.'),
    ('테스트', '테스트를 쓰고 돌린다. 실패하면 원인을 담당 팀원에게 알린다.'),
  ];
  @override
  final teamMemberNameInvalid = '1~40자, 쉼표와 all은 안 됩니다';
  @override
  final teamMemberNameDuplicate = '같은 이름의 팀원이 있습니다';
  @override
  final teamMemberDutyTooLong = '맡을 일은 500자까지';
  @override
  final teamExpand = '자세히 보기';
  @override
  final teamCollapse = '접기';
  @override
  final teamPaused = '멈춤';
  @override
  final teamResume = '이어가기';
  @override
  String teamPausedNotice(String name) => '$name 팀 멈춤';
  @override
  final teamAsking = '묻는 중';
  @override
  final teamAnswerInTerminal = '터미널에서 답하기';
  @override
  final teamSendInvalid = '보낼 수 없음';
  @override
  String teamSendFailed(String m) => '보내지 못함: $m';
  @override
  String teamResumeFailed(String m) => '이어가지 못함: $m';
  @override
  String teamTooLong(int bytes) => '$bytes / 8192바이트';
  @override
  final rpNewWorktree = '새 세션';
  @override
  final rpStartHere = '여기서 세션 시작';
  @override
  final rpNow = '지금';
  @override
  final rpActive = '작업 중';
  @override
  final rpNoSession = '세션 없음';
  @override
  String get rpOpenExplorer => isMac ? 'Finder에서 열기' : '탐색기에서 열기';
  @override
  String rpExplorerFailed(String e) => isMac ? 'Finder를 열지 못했습니다: $e' : '탐색기를 열지 못했습니다: $e';
  @override
  final rpCollapse = '패널 접기';
  @override
  final rpExpand = '패널 펴기';
  @override
  final rpUnclassified = '등록된 프로젝트의 세션만 worktree를 볼 수 있습니다.';
  @override
  String rpLoadFailed(String m) => 'worktree 목록을 읽지 못했습니다: $m';
  @override
  final rpTabFiles = '파일';
  @override
  final rpTabHistory = '기록';
  @override
  final historyScopeWorktree = '이 worktree';
  @override
  final historyScopeProject = '프로젝트';
  @override
  final historyScopeAll = '전체';
  @override
  final historySearchHint = '제목·프롬프트·브랜치 검색';
  @override
  final historyEmpty = '기록 없음';
  @override
  String historyLoadFailed(String m) => '기록을 읽지 못했습니다: $m';
  @override
  final historyCopyId = 'id 복사';
  @override
  final historyCopyCommand = '명령 복사';
  @override
  final historyFolderGone = '폴더 없음';
  @override
  String filesCurrent(String name) => '$name · 지금 탭의 worktree';
  @override
  final filesNotWorktree = '이 세션의 작업 위치는 이 프로젝트의 worktree가 아닙니다.';
  @override
  final diffLoadFailed = '바뀐 내용을 읽지 못했습니다.';
  @override
  String filesLoadFailed(String m) => '파일 목록을 읽지 못했습니다: $m';
  @override
  final filesTruncated = '파일이 많아 20,000개까지만 보입니다.';
  @override
  final filesEmpty = '파일이 없습니다.';
  @override
  final filesSearchHint = '파일 이름 검색';
  @override
  final filesSearchClear = '검색 지우기 (Esc)';
  @override
  final filesNoMatch = '맞는 파일이 없습니다.';
  @override
  final fileMention = '@ 세션에 넣기';
  @override
  final fileMentionWaiting = '응답을 기다리는 중에는 넣지 않습니다';
  @override
  final fileMentionStarting = 'Claude가 켜지는 중에는 넣지 않습니다';
  @override
  final fileMentionSpace = '공백이 든 경로는 @ 참조 형식이 공식 문서에 없어 넣지 않습니다. [경로 복사]를 쓰세요';
  @override
  final fileCopyPath = '경로 복사';
  @override
  final fileSkippedBinary = '바이너리 파일이라 보여 주지 않습니다.';
  @override
  final fileSkippedTooLarge = '1 MiB가 넘어 보여 주지 않습니다.';
  @override
  final filesChangedOnly = '바뀐 것만';
  @override
  String diffVsBase(String base) => '비교: $base';
  @override
  final diffUncommitted = '커밋 안 한 것만';
  @override
  final diffCompareWith = '비교 기준';
  @override
  final diffAuto = '자동';
  @override
  final shipStepCommit = '커밋';
  @override
  final shipStepPush = '푸시';
  @override
  final shipStepPr = 'PR';
  @override
  final shipStepCi = 'CI';
  @override
  final shipUncommitted = '커밋 안 함';
  @override
  final shipCommitted = '커밋함';
  @override
  final shipConflicts = '충돌';
  @override
  final shipNewFile = '새 파일';
  @override
  final shipMessageHint = '커밋 메시지';
  @override
  String shipFiles(int n) => '$n개 파일';
  @override
  final shipCommit = '커밋';
  @override
  final shipCommitAndPush = '커밋하고 푸시';
  @override
  final shipPush = '푸시';
  @override
  String shipPushAsk(String target) => '$target에 올릴까요?';
  @override
  final shipCancel = '취소';
  @override
  final shipPrTitle = '제목';
  @override
  String shipPrBase(String base) => '기준 $base';
  @override
  final shipDraft = '초안';
  @override
  final shipCreatePr = 'PR 만들기';
  @override
  final shipCreateMr = 'MR 만들기';
  @override
  final shipCiPending = 'CI 진행 중';
  @override
  final shipCiPass = 'CI 통과';
  @override
  String shipCiFail(int n) => n > 0 ? 'CI 실패 $n' : 'CI 실패';
  @override
  final shipHandOff = '세션에 맡기기';
  @override
  String shipInProgress(ShipOperation? op, int conflicts) =>
      '${_op(op)} 중${conflicts > 0 ? ' · 충돌 $conflicts' : ''}';
  @override
  String shipBehind(int behind) => behind > 0 ? '푸시 못 함: 원격에 받지 않은 커밋 $behind개' : '푸시 못 함: 원격이 앞서 있음';
  @override
  String shipFailed(String action, String? code, String? detail) {
    final what = switch (action) {
      'commit' => '커밋 못 함',
      'push' => '푸시 못 함',
      _ => 'PR 못 만듦',
    };
    final why = switch (code) {
      'not_changed' => '목록이 바뀜, 다시 읽기',
      'in_progress' => '합치는 중',
      'nothing' => '커밋할 변경 없음',
      'busy' => '다른 git 작업 중',
      'detached' => '브랜치 없음',
      'no_remote' => '원격 없음',
      'auth' => '인증 실패',
      'network' => '연결 실패',
      'no_gh' => 'gh 없음',
      'not_github' => 'GitHub 저장소 아님',
      'exists' => 'PR이 이미 있음',
      'not_pushed' => '먼저 푸시',
      _ => detail?.split('\n').lastWhere((l) => l.trim().isNotEmpty, orElse: () => '') ?? '',
    };
    return why.isEmpty ? what : '$what: $why';
  }

  @override
  String shipHandOffConflict(ShipOperation? op, List<String> files) => [
    '${_op(op)} 중 충돌이 났어. 충돌을 풀고 계속해 줘.',
    for (final f in files) '- $f',
  ].join('\n');
  @override
  String shipHandOffBehind(String target) => '푸시가 거절됐어: $target에 받지 않은 커밋이 있어. 받아서 합친 뒤 알려 줘(force 푸시는 하지 마).';

  String _op(ShipOperation? op) => switch (op) {
    ShipOperation.rebase => '리베이스',
    ShipOperation.cherryPick => '체리픽',
    ShipOperation.revert => '되돌리기',
    _ => '합치기',
  };
  @override
  String includeSkipped(int n) => '.worktreeinclude 항목 $n개를 복사하지 못함';
  @override
  final reviewHeader = '아래 리뷰 댓글대로 고쳐줘.';
  @override
  final reviewDeletedMark = '(지운 줄)';
  @override
  final reviewSend = '세션에 보내기';
  @override
  final reviewClearAll = '모두 지우기';
  @override
  final reviewClose = '터미널로';
  @override
  final reviewAddComment = '댓글 달기';
  @override
  final reviewCancel = '취소';
  @override
  final reviewEdit = '고치기';
  @override
  final reviewDelete = '지우기';
  @override
  final reviewStale = '바뀜';
  @override
  final reviewTyping = '입력칸에 쓰던 글이 있습니다';
  @override
  final reviewFinishEdit = '댓글을 먼저 저장하거나 취소해 주세요';
  @override
  final reviewWaiting = '응답을 기다리는 중';
  @override
  final reviewStarting = '시작 중';
  @override
  final reviewNoSession = '보낼 세션 없음';
  @override
  final reviewChooseTarget = '보낼 세션을 다시 선택하세요';
  @override
  final reviewSendFailed = '전송을 확인하지 못했습니다. 터미널을 확인하세요.';
  @override
  final reviewBinary = '바이너리 파일';
  @override
  final reviewTooLarge = '너무 커서 표시할 수 없습니다';
  @override
  final reviewSendTo = '보낼 세션';
  @override
  final reviewFiles = '리뷰 중';
  @override
  String reviewCount(int n, int files) => '댓글 $n개 · 파일 $files개';
  @override
  String reviewTooLong(int n) => '너무 김 ($n/8192)';
  @override
  String reviewLine(String range) => '$range번 줄';
  @override
  final fileChanged = '바뀜';
  @override
  final fileImageTooLarge = '10 MiB가 넘어 보여 주지 않습니다.';
  @override
  final fileViewRendered = '보기';
  @override
  final fileViewSource = '원문';
  @override
  String fileLoadFailed(String m) => '파일을 읽지 못했습니다: $m';
  @override
  final rpCleanup = 'worktree 정리';
  @override
  final rpSessionOpen = '열기';
  @override
  final rpSessionDelete = '세션 삭제';
  @override
  String rpCleanupIgnored(List<String> files) => 'git이 무시하는 파일도 지워집니다.\n\n${files.join('\n')}';
  @override
  String rpCleanupLinks(List<String> links) => '링크만 지우고, 링크가 가리키는 폴더는 그대로 둡니다.\n\n${links.join('\n')}';
  @override
  String rpCleanupConfirm(String path) => '$path 폴더를 지웁니다(git worktree remove). 합쳐진 브랜치면 브랜치도 지우고, 아니면 브랜치는 남깁니다.';
  @override
  String rpCleanupConfirmMerged(String path, String branch) => '$path 폴더와 $branch 브랜치를 지웁니다.';
  @override
  String rpCleanupConfirmFolder(String path) => '$path 폴더를 지웁니다.';
  @override
  String rpDeleteBranchToo(String branch) => '$branch 브랜치도 지우기';
  @override
  String rpUnmergedLost(int? n) => n == null ? '합치지 않은 커밋이 사라집니다.' : '합치지 않은 커밋 $n개가 사라집니다.';
  @override
  final rpForceDelete = '강제로 지우기';
  @override
  String rpCleanupChanges(List<String> lines) => '커밋 안 된 변경이 사라집니다.\n\n${lines.join('\n')}';
  @override
  String rpCleaned(String branch) => 'worktree와 $branch 브랜치를 지웠습니다.';
  @override
  String rpCleanedKeptBranch(String branch) => 'worktree를 지웠습니다. $branch는 아직 합쳐지지 않아 브랜치를 남겼습니다.';
  @override
  String rpOpFailed(String m) => '할 수 없습니다: $m';
  @override
  final rpCleanable = '정리 가능';
  @override
  final rpCleanableTip = '합쳐졌거나 새 커밋이 없고, 바뀐 파일과 도는 세션이 없습니다. 지워도 잃는 것이 없습니다.';
  @override
  final rpArchived = '보관됨';
  @override
  final rpArchivedTip = 'worktree를 지웠지만 합치지 않아 남은 브랜치. 되살리면 같은 자리에 다시 만듭니다.';
  @override
  final rpRestore = '되살리기';
  @override
  String rpRestored(String branch) => '$branch 되살림';
  @override
  final rpNothingToClean = '정리할 worktree 없음';
  @override
  String rpBlocked(CleanBlock why) => switch (why) {
    CleanBlock.session => '세션 실행 중',
    CleanBlock.locked => '잠김',
    CleanBlock.base => '기준 브랜치',
    CleanBlock.detached => '브랜치 없음',
    CleanBlock.notMerged => '합치지 않은 커밋',
    CleanBlock.missing => '폴더 없음',
    CleanBlock.noCommits => '커밋 없음',
    CleanBlock.changes => '커밋 안 한 변경',
    CleanBlock.link => '링크 있음',
    CleanBlock.ignored => '무시된 파일 있음',
  };
  @override
  final rpCleanupAll = '모두 정리';
  @override
  final rpNoWorktrees = '아직 worktree가 없습니다.';
  @override
  final rpNotGit = 'git 저장소 아님';
  @override
  String rpCleanableCount(int n) => '정리 가능 $n개';
  @override
  String rpCleanupAllConfirm(int n) => '정리 가능한 worktree $n개의 폴더와 브랜치를 지웁니다. 모두 합쳐졌거나 새 커밋이 없어 잃는 것은 없습니다.';
  @override
  String rpCleanedAll(int n) => 'worktree $n개를 정리했습니다.';
  @override
  String cleanupOfferText(String label) => '$label worktree 정리 가능';
  @override
  final cleanupOfferAction = '지우기';
  @override
  final noticeLater = '나중에';
  @override
  final updateDownload = '받기';
  @override
  final cleanupOfferDone = 'worktree를 정리했습니다.';
  @override
  String cleanupOfferFailed(String m) => '정리하지 못했습니다: $m';
  @override
  final worktreeLocked = '잠긴 worktree';
  @override
  String rpCleanedSome(int done, int failed, String firstError) =>
      'worktree $done개를 정리했고 $failed개는 못 했습니다: $firstError';
  @override
  final hooksCardTitle = 'Claude Code 연결하기';
  @override
  final hooksCardTitleOutdated = 'Claude Code 연결 다시 하기';
  @override
  final codexCardTitleOutdated = 'Codex 연결 다시 하기';
  @override
  final hooksCardBody = '세션 상태와 권한 요청을 받으려면 pitwall hook이 필요합니다.';
  @override
  final hooksCardOutdated = 'hook 설정이 지금 pitwall과 달라 다시 연결해야 합니다.';
  @override
  final hooksConnect = '연결하기';
  @override
  final hooksPreviewTitle = 'Claude Code 설정에 hook 추가';
  @override
  final hooksPreviewFile = '설정 파일';
  @override
  final hooksPreviewChanges = '추가·변경될 hook';
  @override
  final hooksAdd = '추가';
  @override
  final hooksUpdatePath = '경로 변경';
  @override
  final hooksBackupNote = '기존 파일은 settings.json.pitwall-backup-<시각>으로 백업합니다.';
  @override
  final hooksNewFile = '설정 파일이 없어 새로 만듭니다.';
  @override
  final hooksNoChanges = '바꿀 것이 없습니다. 이미 연결되어 있습니다.';
  @override
  final hooksDone = '연결했습니다. 이미 열려 있는 claude 세션은 다시 시작해야 반영됩니다.';
  @override
  String hooksBackupAt(String path) => '백업: $path';
  @override
  String hooksFailed(String m) => 'Claude Code 설정을 바꾸지 못했습니다: $m';
  @override
  final settingsClaude = '에이전트 및 계정';
  @override
  final hooksSettingsHint = '세션 상태와 권한 요청을 받는 hook';
  @override
  final hooksStateInstalled = '연결됨';
  @override
  final hooksStateOtherCopy = '연결됨 · 다른 pitwall';
  @override
  final hooksStateMissing = '연결 안 됨';
  @override
  final hooksStateOutdated = '다시 연결 필요';
  @override
  final hooksStateUnknown = '확인할 수 없음';
  @override
  final hooksReconnect = '다시 연결';
  @override
  final hooksDisconnect = '연결 해제';
  @override
  final hooksDisconnectConfirm = 'Claude Code 설정에서 pitwall hook만 지웁니다. 다른 hook과 설정은 그대로입니다. 지울까요?';
  @override
  final hooksDisconnected = '연결을 해제했습니다. 이미 열려 있는 claude 세션은 다시 시작해야 반영됩니다.';
  @override
  final hooksStateUnavailable = '설치되지 않음';
  @override
  final codexTrustLine = 'Codex 설정의 Hooks에서 pitwall 항목을 승인하세요. CLI에서는 아래 명령을 사용하세요.';
  @override
  final codexTrustPending = '승인 대기';
  @override
  final codexOpenSettings = 'Codex 설정 열기';
  @override
  final codexOpenFailed = '설정을 열 수 없습니다. Codex CLI에서 /hooks를 실행하세요.';
  @override
  final codexPreviewTitle = 'Codex에 hook 추가';
  @override
  final codexBackupNote = '기존 파일은 hooks.json.pitwall-backup-<시각>으로 백업합니다.';
  @override
  final codexDone = 'Codex에 pitwall hook을 추가했습니다.';
  @override
  String codexFailed(String m) => 'Codex 설정을 바꾸지 못했습니다: $m';
  @override
  final codexDisconnectConfirm = 'Codex hooks.json에서 pitwall hook만 지웁니다. 다른 hook은 그대로입니다. 지울까요?';
  @override
  final codexDisconnected = '연결을 해제했습니다.';
  @override
  final newAgent = '에이전트';
  @override
  final newCodexMissing = 'Codex가 설치되어 있지 않습니다';
  @override
  String dismissFailed(String m) => '세션을 지우지 못했습니다: $m';
  @override
  final notConnected = 'pitwall에 연결되어 있지 않습니다.';
  @override
  final errorClose = '닫기';

  // 테마
  @override
  final themeLabel = '테마';
  @override
  final themeLight = '라이트';
  @override
  final themeDark = '다크';
  @override
  final themeSystem = '시스템';
  @override
  final paletteLabel = '스타일';
  @override
  final terminalFontLabel = '터미널 글꼴';
  @override
  final terminalFontSmaller = '작게';
  @override
  final terminalFontLarger = '크게';
  @override
  final paletteBasic = '기본';
  @override
  final palettePanorama = '파노라마';
  @override
  final paletteMidnight = '미드나이트';
  @override
  final paletteAurora = '오로라';
  @override
  final paletteSunset = '노을';
  @override
  final panoramaHint = '작업 화면에 펼쳐질 풍경을 고르세요.';
  @override
  final paletteSketchbook = '낙서장';
  @override
  final paletteForest = '숲';
  @override
  final paletteGrandPrix = '그랑프리';
  @override
  final raceSystem = '시스템 현황';

  // 언어
  @override
  final languageLabel = '언어';
  @override
  final languageSystem = '시스템';
  @override
  final languageKo = '한국어';

  // 서버 자동 실행·종료 (DESIGN.md 9장 M5.1+)
  @override
  final serverChecking = '서버 확인 중…';
  @override
  final serverStarting = '서버 시작 중…';
  @override
  final serverRestarting = '서버 다시 시작 중…';
  @override
  final exeNotFoundTitle = '서버 실행 파일을 찾을 수 없습니다';
  @override
  String get exeNotFoundHint => isMac
      ? 'pitwall을 앱과 같은 폴더에 두거나, ~/Library/Application Support/pitwall/app_settings.json에 '
            '"server_exe": "<pitwall 절대 경로>"를 넣거나, PATH에 추가하세요.'
      : 'pitwall.exe를 앱과 같은 폴더에 두거나, %APPDATA%\\pitwall\\app_settings.json에 '
            '"server_exe": "<pitwall.exe 절대 경로>"를 넣거나, PATH에 추가하세요.';
  @override
  final exeSearched = '찾아본 곳';
  @override
  final startFailedTitle = '서버를 시작하지 못했습니다';
  @override
  final startFailedTimeout = '15초 안에 서버가 준비되지 않았습니다.';
  @override
  final startFailedExited = '서버가 시작하자마자 종료되었습니다. 터미널에서 pitwall serve를 실행해 오류를 확인하세요.';
  @override
  final startFailedSpawn = '서버 실행 파일을 실행할 수 없습니다.';
  @override
  String exitTitle(int n) => '세션 $n개가 실행 중입니다';
  @override
  final exitBody = '서버를 백그라운드에 두면 세션은 계속 실행됩니다.';
  @override
  final exitKeep = '서버를 백그라운드에 두고 닫기';
  @override
  final exitStopAll = '세션까지 모두 종료';
  @override
  final exitCancel = '취소';
  @override
  final stopAllHint = '창을 닫으면 세션은 백그라운드에서 계속 실행됩니다.';
  @override
  final stopAllTitle = '세션까지 모두 종료할까요?';
  @override
  final stopAllBody = '실행 중인 세션과 서버를 끄고 pitwall을 닫습니다.';
  @override
  final stopAllFailed = '세션 목록을 읽지 못해 아무것도 끄지 않았습니다.';
  @override
  final stopAllRunning = '종료하는 중…';

  // Windows 알림. 세션 이름과 상태만 쓴다. 프롬프트·도구 입력은 넣지 않는다.
  @override
  final notifyPermission = '권한 요청을 기다립니다';
  @override
  final notifyInput = '입력을 기다립니다';
  @override
  final notifyDone = '작업을 마쳤습니다';
  @override
  final trayMute = '알림 끄기';
  @override
  final trayQuit = '종료';
  @override
  String notifyMany(int n) => '세션 $n개를 확인하세요';
  @override
  String notifyMore(int n) => '외 $n개';

  // ---- M5.3 사이드바·프로젝트 추가·새 세션 (웹 projects.* / add.* / new.*) ----
  @override
  final projectsDone = '완료';
  @override
  final projectsAdd = '프로젝트 추가';
  @override
  final projectsAddPlaceholder = r'폴더 경로 (예: C:\work\my-app)';
  @override
  final projectsAddSubmit = '추가';
  @override
  final projectsRemove = '등록 해제';
  @override
  String projectsRemoveConfirm(String name, int running) =>
      '"$name"을(를) pitwall에서 등록 해제할까요? ${running > 0 ? '돌고 있는 세션 $running개를 종료합니다. ' : ''}파일은 건드리지 않습니다.';
  @override
  String projectsRemoveFailed(String m) => '프로젝트를 등록 해제하지 못했습니다: $m';
  @override
  String projectsMore(String name) => '$name 더보기';
  @override
  final projectsNewSessionMenu = '새 세션';
  @override
  final projectsOpenPanelMenu = '메모리/Git 보기';
  @override
  String quickStartFailed(String name, String m) => '$name에서 세션을 시작하지 못했습니다: $m';

  // 세션 복원 (M6.3)
  @override
  String resumeFailed(String error) => '이어서 열지 못했습니다: $error';
  @override
  final resumeNoConversation = '이어갈 대화가 없습니다';
  @override
  final tabSleeping = '잠듦';
  @override
  final sleepingWaking = '이어서 여는 중';
  @override
  final resumeAction = '이어서';
  @override
  final resumeForgetTip = '목록에서 지우기 — git·폴더는 그대로';
  @override
  final historyInterrupted = '끊김';

  @override
  final addTitle = '프로젝트 추가';
  @override
  final addClose = '닫기';
  @override
  final addSearchPlaceholder = '이름이나 경로로 검색…';
  @override
  final addSearching = '찾는 중…';
  @override
  final addEmptyTitle = '찾은 저장소가 없습니다';
  @override
  final addEmpty = '찾은 git 저장소가 없습니다. 아래 [폴더 선택…]으로 고르세요.';
  @override
  final addNoMatchTitle = '일치하는 항목 없음';
  @override
  final addNoMatch = '다른 이름으로 검색하거나 아래 [폴더 선택…]으로 고르세요.';
  @override
  String addDiscoverFailed(String m) => '저장소를 찾지 못했습니다: $m';
  @override
  String addFailed(String m) => '프로젝트를 추가하지 못했습니다: $m';
  @override
  final addPickFolder = '폴더 선택…';
  @override
  final addPickerTitle = '프로젝트 폴더 선택';
  @override
  final addPickerUnavailable = '폴더 선택 창을 열 수 없습니다. 경로를 직접 입력하세요.';

  @override
  final newTitle = '새 세션 만들기';
  @override
  final newNoProjects = '먼저 왼쪽에서 프로젝트 폴더를 추가하세요.';
  @override
  final newProject = '프로젝트';
  @override
  final newLocation = '작업 위치';
  @override
  final newLocNew = '새 worktree';
  @override
  final newLocExisting = '기존 worktree';
  @override
  final newLocMain = '메인 폴더';
  @override
  final mainBadge = '메인';
  @override
  final tabNewMenu = '다른 방법으로 시작';
  @override
  final tabNewWorktree = '새 worktree…';
  @override
  final worktreeBadge = 'worktree';
  @override
  final newBranch = '브랜치';
  @override
  final newBranchPlaceholder = '자동';
  @override
  final newBase = '기준';
  @override
  final newBaseDefault = '기본 브랜치';
  @override
  String newLastFetch(String ago) => '마지막 fetch $ago';
  @override
  final newBranchSpaces = '브랜치 이름에는 공백을 넣을 수 없습니다.';
  @override
  final newWorktree = 'worktree';
  @override
  final newWorktreePlaceholder = r'예: C:\work\my-app-login';
  @override
  final newWorktreeHint = '이 프로젝트의 worktree여야 합니다 (git worktree list에 나오는 경로).';
  @override
  final newWorktreeRequired = 'worktree를 고르거나 경로를 입력하세요.';
  @override
  final newWorktreesLoading = 'worktree 목록을 불러오는 중…';
  @override
  final newNoWorktrees = '이 프로젝트에는 메인 폴더 말고 worktree가 없습니다. 경로를 직접 입력할 수 있습니다.';
  @override
  String newWorktreesFailed(String m) => 'worktree 목록을 불러오지 못했습니다: $m';
  @override
  final newDetached = 'detached';
  @override
  final newMainWarning = '주의: 메인 폴더에서 도는 다른 세션과 같은 파일을 고칠 수 있습니다.';
  @override
  final newPrompt = '첫 지시 (선택)';
  @override
  final newPromptPlaceholder = 'Claude가 무엇부터 시작할까요?';
  @override
  final newPreview = '실행될 명령';
  @override
  final newSubmit = '세션 시작';
  @override
  @override
  final newCancel = '취소';
  @override
  String newFailed(String m) => '세션을 시작하지 못했습니다: $m';

  // 보드/대시보드 전환과 대시보드 (웹 top.*, dashboard.*)
  @override
  final viewSessions = '세션';
  @override
  final viewDashboard = '대시보드';
  @override
  String resume(String name) => '$name(으)로 돌아가기';
  @override
  final dashLoading = '불러오는 중…';

  // M6.9 관리 패널 (DESIGN.md 9장 M6.9)
  @override
  final dashManageTitle = '대시보드';
  @override
  final dashRemeasure = '새로고침';
  @override
  final tileRemovable = '지울 수 있음';
  @override
  String tileRemovableSub(int files, {bool approx = false}) => '체크한 항목 · 파일 ${approx ? '~' : ''}$files개';
  @override
  final tileDisk = '검사한 항목 합계';
  @override
  final tileDiskSub = 'Claude Code · Codex · 임시 파일';
  @override
  final tileMemory = '메모리';
  @override
  String tileMemorySub(String app, String server) => '앱 $app · 서버 $server';
  @override
  final tileTerminals = '터미널';
  @override
  String tileTerminalsSub(int exited, String uptime) => '끝난 것 $exited개 · 켜진 지 $uptime';
  @override
  String diskCleanSized(String size) => '선택 항목 정리 · $size';
  @override
  final diskPanel = '디스크 정리';
  @override
  String diskFileCount(int count) => '파일 $count개';
  @override
  final resourceLive = '실시간 측정';
  @override
  final resourceApp = '앱 프로세스';
  @override
  final resourceGpu = '앱의 가장 바쁜 GPU 엔진';
  @override
  final resourceMissing = '측정할 수 없음';
  @override
  final resourceDetails = '정리 상세보기';
  @override
  final resourceKeep = '유지';
  @override
  final resourceRemove = '정리 대상';
  @override
  final resourceSeconds = '초 간격';
  @override
  final diskLegend = '정리 가능 / 전체 용량';
  @override
  final diskOlderThan = '수정한 지 이보다 오래된 파일';
  @override
  final diskGroupTemp = '임시 파일';
  @override
  final diskGroupHistory = '대화·되돌리기';
  @override
  String diskDays(int days) => '$days일 넘음';
  @override
  String diskDaysShort(int days) => '$days일';
  @override
  String diskItem(DiskItemId id) => switch (id) {
    DiskItemId.codexCache => 'Codex 도구 캐시',
    DiskItemId.claudeCache => 'Claude Code 캐시',
    DiskItemId.claudeCheckpoints => '되돌리기용 파일 백업',
    DiskItemId.claudeTranscripts => 'Claude Code 지난 대화 기록',
    DiskItemId.codexTranscripts => 'Codex 지난 대화 기록',
    DiskItemId.temp => isMac ? 'macOS 임시 폴더' : 'Windows 임시 폴더',
    DiskItemId.pitwallBackups => 'Claude Code 설정 백업',
  };
  @override
  String diskItemHint(DiskItemId id) => switch (id) {
    DiskItemId.codexCache => '연결된 앱의 도구 목록·서버 정보만 정리. 대화와 생성 이미지는 유지',
    DiskItemId.claudeCache => '붙여넣기·셸 스냅샷·디버그 로그 등 Claude Code가 잠깐 쓰는 파일',
    DiskItemId.claudeCheckpoints => 'Claude가 파일을 고치기 전 원본. 지우면 그 세션은 되돌리기(/rewind)를 못 함',
    DiskItemId.claudeTranscripts => '지우면 그 대화를 이어서 하기(resume)를 못 함',
    DiskItemId.codexTranscripts => '지우면 그 Codex 대화를 이어서 하기(codex resume)를 못 함',
    DiskItemId.temp => '${isMac ? r'$TMPDIR' : '%TEMP%'}. 모든 프로그램이 함께 쓰는 임시 폴더',
    DiskItemId.pitwallBackups => 'pitwall이 hook을 연결할 때 만든 settings.json 백업. 최근 3개는 남김',
  };
  @override
  String diskProtected(int files) => '최근·실행 중이라 남김 $files개';
  @override
  final diskNoFolder = '폴더 없음';
  @override
  final diskClean = '선택 항목 정리';
  @override
  String diskConfirm(String size, int files) =>
      '$size, 파일 $files개를 바로 삭제합니다. 삭제 후에는 복구할 수 없습니다.';
  @override
  final diskConfirmOk = '삭제';
  @override
  String diskFreed(String size) => '$size 비움';
  @override
  String diskFreedDetail(int removed, int inUse) => inUse == 0 ? '파일 $removed개' : '파일 $removed개 · 사용 중 $inUse개 건너뜀';
  @override
  final diskRetry = '실패 · 다시 시도';
  @override
  final diskRowCleaning = '정리 중…';
  @override
  final diskRowCleaned = '비움';
  @override
  final diskRowFailed = '못 지움';
  @override
  String diskFailed(String m) => '디스크 사용량을 확인하지 못했습니다: $m';
  @override
  final diskLoading = '디스크 사용량을 확인하는 중… 파일이 많으면 잠시 걸립니다.';
  @override
  final diskTimedOut = '응답이 늦어 멈췄습니다. 새로고침을 눌러 다시 시도하세요.';
  @override
  final diskCleaning = '정리하는 중…';
  @override
  final diskNothingChecked = '지울 항목을 체크하세요.';
  @override
  String diskNoneOld(int days, String total) => '$days일 지난 파일 없음 · 전체 $total';
  @override
  String diskNothingOld(int days) => '체크한 항목에 $days일 지난 파일이 없습니다. 다른 항목을 체크하거나 기간을 줄여 보세요.';
  @override
  final pwUnknown = '알 수 없음';
  @override
  String pwUptimeValue(int secs) {
    final h = secs ~/ 3600, m = secs % 3600 ~/ 60;
    return h > 0 ? '$h시간 $m분' : '$m분';
  }

  // 메모리/Git 패널 (M5.5, 웹 panel.* / memory.* / git.*)
  @override
  String panelTitle(String name) => '$name 프로젝트 패널';
  @override
  final panelClose = '패널 닫기';
  @override
  final panelMemory = '메모리';
  @override
  final panelGit = 'Git';
  @override
  final memoryLoading = '메모리 파일을 불러오는 중…';
  @override
  String memoryLoadFailed(String m) => '메모리 파일을 읽지 못했습니다: $m';
  @override
  final memoryEmptyTitle = '저장된 메모리가 없습니다';
  @override
  final memoryEmpty = '아직 메모리 파일이 없습니다 (CLAUDE.md, CLAUDE.local.md, .claude/).';
  @override
  final memoryFiles = '메모리 파일';
  @override
  final memorySkipped = '보여 주지 않는 파일';
  @override
  final memorySkipBinary = '텍스트 아님';
  @override
  final memorySkipTooLarge = '1 MiB 초과';
  @override
  final memoryChanged = '방금 변경됨';
  @override
  String memoryEditor(String path) => '$path 내용';
  @override
  final memorySave = '저장';
  @override
  final memorySaving = '저장하는 중…';
  @override
  final memoryRevert = '되돌리기';
  @override
  final memoryUnsaved = '저장하지 않은 수정';
  @override
  String get memorySaveHint => '$commandKeyName+S 저장';
  @override
  String memorySaveFailed(String m) => '저장하지 못했습니다: $m';
  @override
  String memoryDiscardConfirm(String path) => '$path의 저장하지 않은 수정을 버릴까요?';
  @override
  final memoryCloseConfirm = '저장하지 않은 수정이 있습니다. 버리고 패널을 닫을까요?';
  @override
  final memoryDiscardTitle = '수정 버리기';
  @override
  final memoryDiscard = '버리기';
  @override
  final memoryConflict = '편집을 시작한 뒤 다른 곳에서 이 파일이 바뀌었습니다. 내 수정은 편집 칸에 그대로 있습니다. 아래 최신 내용과 비교해서 고르세요.';
  @override
  final memoryConflictDeleted = '편집을 시작한 뒤 다른 곳에서 이 파일이 지워졌습니다. 내 수정은 편집 칸에 그대로 있습니다.';
  @override
  final memoryLatest = '최신 내용';
  @override
  final memoryLoadLatest = '최신 내용 불러오기 (내 수정 버림)';
  @override
  final memoryOverwrite = '그래도 내 내용으로 저장';
  @override
  final gitRefresh = '새로고침';
  @override
  final gitLoading = '불러오는 중…';
  @override
  String gitFailed(String m) => 'git 상태를 읽지 못했습니다: $m';
  @override
  final gitBranch = '브랜치';
  @override
  final gitDetached = 'detached HEAD';
  @override
  final gitBare = 'bare';
  @override
  final gitChanged = '변경 파일';
  @override
  final gitWorktrees = 'worktree';
  @override
  final gitCommits = '최근 커밋';
  @override
  final gitNoCommits = '아직 커밋이 없습니다.';

  // 사이드바 트리·프로젝트 = 터미널·프로젝트별 보드
  @override
  String navExpand(String name) => '$name 펼치기';
  @override
  String navCollapse(String name) => '$name 접기';
  @override
  String navStatus(Status s) => switch (s) {
    Status.starting => '준비됨',
    Status.working => '작업 중',
    Status.needsPermission => '승인 대기',
    Status.needsInput => '입력 대기',
    Status.idle => '응답 완료',
    Status.ended => '종료됨',
    Status.failed => '실패',
    Status.stopped => '중지됨',
    Status.unknown => '알 수 없음',
  };
  @override
  final projectHomeEmpty = '실행 중인 세션이 없습니다.';
  @override
  String projectHomeFinished(int n) => '끝난 세션 $n개는 왼쪽 목록에서 열 수 있습니다.';
  @override
  final projectHomeHint = '새 세션을 시작하면 Claude 터미널이 바로 열립니다.';
  @override
  final projectHomeQuickStart = '바로 시작';
  @override
  final projectHomeQuickStartTip = '메인 폴더에서 첫 지시 없이 Claude를 시작합니다';
  @override
  final projectHomeNewWorktreeTip = '새 세션 창을 열어 브랜치·작업 위치·첫 지시를 정합니다';

  // 펫. 말풍선에는 개수와 세션 이름만.
  @override
  String petBubblePermission(int n) => '승인 대기 $n개';
  @override
  String petBubbleInput(int n) => '입력 대기 $n개';
  @override
  String petBubbleMixed(int n) => '대기 $n개';
  @override
  final petBubbleOpenHint = '눌러서 첫 대기 세션 열기';
  @override
  final petTitle = '펫';
  @override
  final petQuickOpen = '펫 설정';
  @override
  final petEnabled = '펫 보이기';
  @override
  final petEnabledHint = '세션 상태에 따라 움직이는 작은 펫. 펫 자리를 눌러도 아래 화면이 그대로 반응합니다.';
  @override
  final petDragHint = '끌어서 옮기기 · 오른쪽 클릭: 펫 설정';
  @override
  final petSize = '크기';
  @override
  final petFade = '흐리게';
  @override
  final petBubble = '대기 말풍선';
  @override
  final petBubbleHint = '승인·입력을 기다리는 세션이 있으면 개수와 첫 세션 이름을 보여 줍니다.';
  @override
  final petList = '펫';
  @override
  @override
  final petMong = '몽이';
  @override
  final petSomi = '솜이';
  @override
  final petInUse = '사용 중';
  @override
  final petUse = '이 펫 쓰기';
  @override
  final petImport = 'SVG 가져오기…';
  @override
  String petImportHint(String limit) => 'SVG $limit 이하. 상태별 그림이 없으면 기본 그림에 움직임으로 상태를 보여 줍니다.';
  @override
  final petImporting = '가져오는 중…';
  @override
  final petRename = '이름 바꾸기';
  @override
  final petNameHint = '펫 이름';
  @override
  final petNameEmpty = '이름을 입력하세요.';
  @override
  final petDelete = '삭제';
  @override
  String petDeleteConfirm(String name) => '"$name" 펫을 지울까요?';
  @override
  final petSlots = '상태별 그림';
  @override
  final petSlotBase = '기본';
  @override
  final petSlotWorking = '작업 중';
  @override
  final petSlotWaiting = '대기';
  @override
  final petSlotImport = '가져오기…';
  @override
  final petSlotClear = '지우기';
  @override
  final petSlotNone = '없음 (기본 그림)';
  @override
  final petSave = '저장';
  @override
  final petMoodIdle = '펫: 쉬는 중';
  @override
  final petMoodWorking = '펫: 작업 중';
  @override
  final petMoodWaiting = '펫: 대기 중인 세션이 있음';
  @override
  final petMoodDone = '펫: 작업을 마침';
  @override
  String petErrTooLarge(String limit) => 'SVG가 너무 큽니다 (최대 $limit).';
  @override
  final petErrNotUtf8 = 'UTF-8 텍스트 SVG가 아닙니다.';
  @override
  final petErrDoctype = 'DOCTYPE·ENTITY가 든 SVG는 받지 않습니다.';
  @override
  final petErrNotSvg = 'SVG 파일이 아닙니다.';
  @override
  final petErrBroken = 'SVG를 읽을 수 없습니다 (깨진 파일).';
  @override
  final petErrUnreadable = '파일을 읽지 못했습니다.';
  @override
  final petErrSave = '펫 파일을 저장하지 못했습니다.';
  @override
  final petErrPicker = '파일 선택 창을 열지 못했습니다.';
  @override
  final petPickerFilter = 'SVG 이미지 (*.svg)';

  // M6.0 UI 개편
  @override
  final windowMinimize = '최소화';
  @override
  final windowMaximize = '최대화';
  @override
  final windowRestore = '이전 크기로 복원';
  @override
  final windowClose = '닫기';
  @override
  final sidebarCollapse = '사이드바 접기';
  @override
  final sidebarExpand = '사이드바 펴기';
  @override
  final newSession = '새 세션';
  @override
  final codexStartSetup = 'Codex 단독 세션 열기';
  @override
  final teamWaitingStart = '연결 대기 중 · 터미널에서 로그인이나 초기 설정을 확인하세요. 연결 후 메시지가 전달됩니다.';
  @override
  final agentList = '에이전트';
  @override
  final codexLogin = '먼저 터미널에서 Codex에 로그인하고 다시 확인하세요.';
  @override
  final codexTemp = 'Codex 홈이 임시 폴더라 설정을 마칠 수 없습니다. 기본 홈으로 서버를 다시 시작하세요.';
  @override
  final codexCheckFailed = 'Codex 상태를 확인하지 못했습니다. 다시 확인하세요.';
  @override
  final codexReady = '로그인 및 hook 승인 완료';
  @override
  final codexSetupHint = '처음에는 작업 폴더에서 codex를 한 번 실행해 폴더 신뢰와 샌드박스 설정을 마치세요.';
  @override
  final codexRecheck = '다시 확인';
  @override
  final teamCodexHooks = '팀 메시지를 받으려면 설정에서 Codex를 연결하고 hook을 승인하세요.';
  @override
  final teamAgentHint = '모든 팀원이 이 에이전트를 사용합니다. 팀을 만든 뒤에는 변경할 수 없습니다.';
  @override
  final teamExisting = '기존 세션 추가';
  @override
  final approvalEmpty = '대기 중인 요청이 없습니다.';
  @override
  final approvalTitle = '승인함';
  @override
  final noticeNext = '다음';
  @override
  String approvalMore(int n) => '+$n 승인함';
  @override
  String approvalAllowAll(int n) => '$n개 모두 허용';
  @override
  String approvalAllowAllConfirm(int n) => '확인 · $n개 허용';
  @override
  final approvalNew = '새 요청';
  @override
  final inboxTitle = '나를 기다림';
  @override
  String inboxWaiting(int n) => '대기 $n';
  @override
  String contextTip(int percent) => '컨텍스트 $percent% 사용';
  @override
  final refreshTerminalScreen = '터미널 화면 다시 맞추기';
  @override
  final detailContext = '컨텍스트';
  @override
  String chipWorking(int n) => '작업 $n';
  @override
  String chipReady(int n) => '준비 $n';
  @override
  String chipDone(int n) => '완료 $n';
  @override
  String inboxOpenTip(int n) => '승인함 열기 · 권한이나 입력을 기다리는 세션 $n개';
  @override
  final settingsTitle = '설정';
  @override
  final settingsGeneral = '일반';
  @override
  final settingsNotify = '알림';
  @override
  final settingsAccounts = '연결된 계정';
  @override
  String get settingsThemeHint => '${isMac ? 'macOS' : 'Windows'} 설정을 따르거나 직접 고릅니다';
  @override
  final settingsLanguageHint = '바꾸면 바로 적용됩니다';
  @override
  final settingsNotifyPermission = '권한 요청';
  @override
  final settingsNotifyInput = '입력 대기';
  @override
  final settingsNotifyDone = '작업 완료';
  @override
  final settingsOn = '켬';
  @override
  final settingsOff = '끔';
  @override
  final settingsNotifyHint = '기본은 모두 켬입니다. 바꾸면 다음 알림부터 적용됩니다.';
  @override
  final settingsConnect = '연결';
  @override
  final accGithubHint = 'GitHub CLI(gh) 로그인을 그대로 씁니다. pitwall은 GitHub 토큰을 보관하지 않습니다.';
  @override
  final accGhMissing = 'GitHub CLI(gh)가 없습니다. 설치한 뒤 아래 명령으로 로그인하세요.';
  @override
  final accGhLoggedOut = 'gh에 로그인되어 있지 않습니다. 아래 명령을 실행한 뒤 [다시 확인]을 누르세요.';
  @override
  final accGhEnterprise = '회사 GitHub Enterprise는 gh auth login --hostname <호스트>로 추가합니다.';
  @override
  final accGhHostError = '로그인이 만료됐습니다';
  @override
  final accGitlabHint = '회사 GitLab도 됩니다. 주소와 개인 액세스 토큰으로 연결합니다.';
  @override
  final accJiraHint = 'Jira Cloud와 회사 Jira(Server/Data Center)를 연결합니다.';
  @override
  final accAdd = '추가';
  @override
  final accRecheck = '다시 확인';
  @override
  final accDisconnect = '연결 해제';
  @override
  final accReplaceToken = '토큰 바꾸기';
  @override
  final accNone = '연결된 계정이 없습니다';
  @override
  final accChecking = '확인 중…';
  @override
  final accNotChecked = '아직 확인하지 않았습니다';
  @override
  final accInsecure = '암호화 안 됨';
  @override
  final accNoServer = '서버에 연결되면 계정을 관리할 수 있습니다.';
  @override
  final accLoadFailed = '계정 목록을 읽지 못했습니다.';
  @override
  String accDisconnectTitle(String name) => "'$name' 연결 해제";
  @override
  String get accDisconnectBody => isMac ? '저장된 토큰도 이 Mac의 키체인에서 지웁니다.' : '저장된 토큰도 이 PC의 자격 증명 관리자에서 지웁니다.';
  @override
  final accAddGitlab = 'GitLab 연결';
  @override
  final accAddJira = 'Jira 연결';
  @override
  String accReplaceTitle(String name) => "'$name' 토큰 바꾸기";
  @override
  final accUrl = '주소';
  @override
  final accEmail = 'Atlassian 이메일';
  @override
  final accToken = '토큰';
  @override
  final accLabel = '이름 (선택)';
  @override
  final accJiraCloud = 'Cloud';
  @override
  final accJiraServer = 'Server / Data Center';
  @override
  final accAllowInsecure = '암호화 안 된 연결 허용 (사내망 전용)';
  @override
  final accTokenWhere = '토큰 만드는 곳';
  @override
  final accGitlabScope = '권한 api. LDAP 계정도 개인 액세스 토큰으로.';
  @override
  final accJiraServerPat = 'Jira 8.14 이상의 개인 액세스 토큰(PAT)을 씁니다.';
  @override
  String get accTokenStored => isMac ? '토큰은 이 Mac의 키체인에만 저장됩니다.' : '토큰은 이 PC의 Windows 자격 증명 관리자에만 저장됩니다.';
  @override
  String accCheckMessage(AccountCheck c) => switch (c) {
    AccountCheck.ok => '연결됨',
    AccountCheck.unauthorized => '토큰이 틀렸거나 만료됐습니다',
    AccountCheck.unreachable => '서버에 닿지 않습니다. 사내망·VPN 연결을 확인하세요',
    AccountCheck.tls => '인증서를 믿을 수 없습니다. 회사 인증서가 이 PC에 설치돼 있는지 확인하세요',
    AccountCheck.notFound => '주소에서 API를 찾지 못했습니다. 주소 경로를 확인하세요',
    AccountCheck.redirect => '다른 주소로 넘어갑니다. 최종 주소를 넣어 보세요',
    AccountCheck.httpInsecure => '암호화되지 않은 주소입니다. 사내망이면 아래 허용을 체크하세요',
    AccountCheck.invalidUrl => 'https://host 형식의 주소를 넣으세요',
    AccountCheck.invalidInput => '빈 칸을 채우세요',
    AccountCheck.unsupportedOs => '이 OS에서는 토큰을 안전하게 저장할 수 없습니다',
    AccountCheck.storage =>
      '계정 정보를 저장하지 못했습니다. 저장 위치와 ${isMac ? '키체인' : '자격 증명 관리자'} 접근 권한을 확인하세요.',
    AccountCheck.loginMismatch => '다른 사용자의 토큰입니다. 연결을 해제한 뒤 새로 추가하세요',
    AccountCheck.other => '연결하지 못했습니다',
  };
  @override
  final viewJira = 'Jira';
  @override
  final jiraNotices = 'Jira 알림';
  @override
  final jiraNoNotices = '새 알림이 없습니다';
  @override
  String jiraNextCheck(String time) => "다음 확인 $time";
  @override
  String jiraFailing(String error) => "확인 실패: $error";
  @override
  String jiraAssignedBy(String who) => "$who → 나에게 할당";
  @override
  String jiraMentionedBy(String who) => "$who 님이 댓글에서 나를 멘션";
  @override
  String jiraToastAssigned(String key) => "Jira · $key 나에게 할당됨";
  @override
  String jiraToastMentioned(String key) => "Jira · $key 댓글에서 나를 멘션";
  @override
  String jiraToastMany(int n) => "Jira · 새 알림 $n건";
  // Jira 작업 공간 (DESIGN.md M6.5-J2)
  // Jira 작업 공간 (DESIGN.md M6.5-J2)
  @override
  final jiraNoticeAll = '전체';
  @override
  final jiraNoticeAssigned = '할당';
  @override
  final jiraNoticeMentioned = '멘션';
  @override
  final jiraReadAll = '모두 읽음';
  @override
  final jiraRead = '읽음';
  @override
  final jiraHide = '숨기기';
  @override
  final jiraToday = '오늘';
  @override
  final jiraYesterday = '어제';
  @override
  final jiraEarlier = '이전';
  // Jira 작업 공간 (DESIGN.md M6.5-J2)
  @override
  final jiraNavNotices = '알림';
  @override
  final jiraNavMyWork = '내 할 일';
  @override
  final jiraNavTeam = '팀';
  @override
  final jiraMyIssues = '내 이슈';
  @override
  final jiraMineAssigned = '담당';
  @override
  final jiraMineReported = '등록';
  @override
  final jiraMineMentioned = '멘션';
  @override
  final jiraMineWatching = '지켜보기';
  @override
  final jiraFavFilters = 'Jira 즐겨찾기';
  @override
  final jiraSavedViews = '저장한 필터';
  @override
  final jiraSaveView = '＋ 지금 조건 저장';
  @override
  final jiraSavedEmpty = '없음';
  @override
  final jiraSaveViewTitle = '필터 저장';
  @override
  final jiraViewName = '이름';
  @override
  final jiraViewMenu = '필터 메뉴';
  @override
  final jiraSave = '저장';
  @override
  final jiraRename = '이름 바꾸기';
  @override
  final jiraDelete = '지우기';
  @override
  final jiraViewsFull = '저장한 필터는 30개까지입니다';
  @override
  String jiraOpenCount(int n) => "이슈 $n개";
  @override
  final jiraJustRefreshed = '방금 새로고침';
  @override
  final jiraNewChanges = '새 변경 있음 · ↻';
  @override
  final jiraJqlToggle = 'JQL';
  @override
  final jiraFilter = '필터';
  @override
  final jiraQuickViews = '빠른 보기';
  @override
  final jiraConditions = '조건';
  @override
  final jiraCondAny = '전체';
  @override
  final jiraClearAll = '모두 지우기';
  @override
  final jiraRefresh = '새로고침';
  @override
  final jiraChipProject = '프로젝트';
  @override
  final jiraChipStatus = '상태';
  @override
  final jiraChipType = '유형';
  @override
  final jiraChipPriority = '우선순위';
  @override
  final jiraChipReporter = '보고자';
  @override
  final jiraChipAssignee = '담당자';
  @override
  final jiraChipUpdated = '업데이트';
  @override
  final jiraSearchHint = '제목·키 검색';
  @override
  final jiraFilterSearch = '검색';
  @override
  final jiraClearChip = '조건 지우기';
  @override
  final jiraCategory = '범주';
  @override
  final jiraStatuses = '상태';
  @override
  final jiraCatTodo = '할 일';
  @override
  final jiraCatProgress = '진행 중';
  @override
  final jiraCatDone = '완료';
  @override
  final jiraUpdatedAny = '전체';
  @override
  final jiraUpdatedToday = '오늘';
  @override
  final jiraUpdatedWeek = '7일';
  @override
  final jiraUpdatedMonth = '30일';
  @override
  final jiraMe = '나';
  @override
  final jiraTypeToSearch = '이름을 입력하세요';
  @override
  final jiraJqlHint = 'JQL (Enter로 검색)';
  @override
  final jiraJqlTooLong = 'JQL은 4000자까지입니다';
  @override
  final jiraJqlInvalid = 'JQL 오류';
  @override
  final jiraDropJqlTitle = '기본 모드로 돌아가기';
  @override
  final jiraDropJqlBody = '칩으로 나타낼 수 없는 조건은 버려집니다.';
  @override
  final jiraDropJqlOk = '돌아가기';
  @override
  final jiraColKey = '키';
  @override
  final jiraColSummary = '제목';
  @override
  final jiraColStatus = '상태';
  @override
  final jiraColPriority = '우선';
  @override
  final jiraColUpdated = '업데이트';
  @override
  final jiraOverdue = '기한 지남';
  @override
  final jiraEmpty = '조건에 맞는 이슈가 없습니다';
  @override
  final jiraNarrow = '필터를 좁혀 주세요';
  @override
  String jiraFooterTotal(int shown, int total) => "$total개 중 $shown개 표시";
  @override
  String jiraFooterMore(int shown) => "$shown개 표시 · 더 있음";
  @override
  String jiraFooterShown(int shown) => "$shown개 표시";
  @override
  final jiraRetry = '다시 시도';
  @override
  final jiraOpenAccounts = '연결된 계정 열기';
  @override
  final jiraErrUnauthorized = '토큰을 확인해 주세요 (설정 → 연결된 계정)';
  @override
  final jiraErrNotFound = '이슈나 사이트를 찾지 못했습니다';
  @override
  final jiraErrBadRequest = '요청이 올바르지 않습니다';
  @override
  final jiraErrTooMany = '범위가 넓습니다. 스프린트가 있는 보드를 고르거나 보드 필터를 좁혀 주세요';
  @override
  final jiraErrNoActiveSprint = '진행 중인 스프린트가 없습니다';
  @override
  String jiraErrOther(String code) => "Jira 요청 실패: $code";
  @override
  final jiraNoSite = 'Jira 사이트를 불러오지 못했습니다';
  @override
  final jiraSelectIssue = '이슈를 고르면 여기에 상세가 보입니다';
  @override
  final jiraStartWorktree = 'worktree에서 시작';
  @override
  final jiraOpenBrowser = '브라우저로 열기';
  @override
  final jiraPropAssignee = '담당자';
  @override
  final jiraPropReporter = '보고자';
  @override
  final jiraPropPriority = '우선순위';
  @override
  final jiraPropEpic = '에픽';
  @override
  final jiraPropDue = '기한';
  @override
  String jiraDue(DateTime d, int daysLeft) => '${d.month}월 ${d.day}일 (${daysLeft >= 0 ? '$daysLeft일 남음' : '${-daysLeft}일 지남'})';
  @override
  final jiraUnassigned = '없음';
  @override
  final jiraMoreInBrowser = '더 보기 (브라우저)';
  @override
  String jiraComments(int n) => "댓글 $n";
  @override
  String jiraOlderComments(int n) => "이전 댓글 $n개는 브라우저에서";
  @override
  final jiraNoComments = '댓글이 없습니다';
  @override
  final jiraNeedsScreen = 'Jira에서 추가 입력이 필요합니다';
  @override
  final jiraNoTransitions = '바꿀 수 있는 상태가 없습니다';
  @override
  String get jiraCommentHint => '댓글 쓰기 (@로 멘션, $commandKeyName+Enter로 보내기)';
  @override
  final jiraCommentSend = '댓글 달기';
  @override
  final jiraCommentUnknown = '보냈는지 확인하지 못했습니다. 댓글 목록을 확인해 주세요.';
  @override
  String jiraCommentFailed(String why) => "댓글을 보내지 못했습니다: $why";
  @override
  final jiraCommentTooLong = '8000자까지 쓸 수 있습니다';
  @override
  final jiraMwInProgress = '진행 중';
  @override
  final jiraMwWaiting = '확인 필요';
  @override
  final jiraMwNext = '할 일';
  @override
  final jiraMwInProgressWhy = '내 담당 · 진행 중';
  @override
  final jiraMwWaitingWhy = '멘션 · 새로 할당 · 보류';
  @override
  final jiraMwNextWhy = '이번 스프린트 · 내 담당 · 우선순위 순';
  @override
  final jiraMwNextNoSprint = '내 담당 · 할 일';
  @override
  final jiraMwDoneHidden = '완료는 숨김';
  @override
  final jiraMwEmpty = '없음';
  @override
  final jiraOpenAsTable = '표로 보기';
  @override
  final jiraLoadMore = '더 받기';
  @override
  final jiraBack = '돌아가기';
  @override
  final jiraSessionStart = '시작';
  @override
  final jiraSessionOpen = '세션 열기';
  @override
  final jiraSessionLabel = 'pitwall 세션';
  @override
  final jiraQuickOverdue = '기한 지남';
  @override
  final jiraQuickStale = '오래 안 움직임';
  @override
  final jiraQuickSprint = '이번 스프린트';
  @override
  final jiraQuickStalled = '보류';
  @override
  final jiraQuickUnassigned = '담당자 없음';
  @override
  final jiraQuickRecent = '최근 본 것';
  @override
  final jiraQuickStalledOff = '설정에서 보류로 볼 상태를 고르세요';
  @override
  final jiraColSession = 'pitwall 세션';
  @override
  final jiraTeamPick = '보드';
  @override
  final jiraTeamRemove = '빼기';
  @override
  final jiraTeamPickTitle = '팀 현황에 볼 보드';
  @override
  String jiraTeamPickHint(int max) => '왼쪽 메뉴에 $max개까지 둘 수 있습니다';
  @override
  final jiraTeamNoBoards = '보드가 없습니다';
  @override
  final jiraTeamScrum = '스크럼';
  @override
  final jiraTeamKanban = '칸반';
  @override
  final jiraTeamBoardFilter = '열린 이슈 + 최근 2주 완료';
  @override
  String jiraTeamDates(DateTime start, DateTime end) => '${start.month}월 ${start.day}일 – ${end.month}월 ${end.day}일';
  @override
  String jiraTeamDaysLeft(int days) => days >= 0 ? '$days일 남음' : '${-days}일 지남';
  @override
  final jiraTeamProgress = '진행';
  @override
  String jiraTeamDoneOf(int total) => '/ $total 완료';
  @override
  final jiraTeamPeople = '팀원별 진행';
  @override
  final jiraTeamPeopleSub = '담당 · 보류 · 기한 지남';
  @override
  final jiraTeamColName = '이름';
  @override
  final jiraTeamColLoad = '담당';
  @override
  final jiraTeamColStalled = '보류';
  @override
  final jiraTeamNoPeople = '담당자가 있는 이슈가 없습니다';
  @override
  final jiraTeamAttention = '먼저 챙길 이슈';
  @override
  final jiraTeamAttentionSub = '급한 것부터';
  @override
  final jiraTeamNoAttention = '챙길 이슈가 없습니다';
  @override
  final jiraTagFlagged = '플래그';
  @override
  final jiraTagStalledStatus = '보류 상태';
  @override
  String jiraTagOverdue(int days) => '기한 $days일 지남';
  @override
  String jiraTagStale(int days) => '$days일째 안 움직임';
  @override
  String jiraTeamCounted(int n) => '이슈 $n개를 세었음';
  @override
  final jiraTeamIdle = '보드를 고르면 팀 현황을 셉니다';
  @override
  String jiraPersonSub(String scope, int n) => '$scope · $n개 담당';
  @override
  final jiraPersonFirst = '먼저 챙길 것';
  @override
  String jiraPersonDone(int n) => '완료 $n';
  @override
  final jiraShowMore = '펼치기';
  @override
  final jiraAssignChange = '담당자 바꾸기';
  @override
  final jiraAssignSearch = '사람 찾기';
  @override
  final jiraAssignNone = '찾은 사람이 없습니다';
  @override
  final jiraAssignNoPerm = '이 이슈의 담당자를 바꿀 권한이 없습니다';
  @override
  final jiraAssignUnknown = '바뀌었는지 확인하지 못했습니다. 담당자를 확인해 주세요.';
  @override
  final jiraStalledTitle = '보류로 볼 상태';
  @override
  final jiraStalledHint = '고른 상태의 이슈와 보드에서 플래그를 건 이슈를 보류로 셉니다. 사이트마다 따로 저장합니다.';
  @override
  String jiraStalledCount(int n) => '보류로 볼 상태 $n개';
  @override
  final jiraStalledLoadFailed = '상태 목록을 받지 못했습니다';
  @override
  final jiraEpicGroup = '에픽별 묶기';
  @override
  final jiraNoEpic = '에픽 없음';
  @override
  final jiraPersonAsList = '목록으로 보기';
  @override
  final settingsJiraGroup = 'Jira 알림';
  @override
  final settingsJiraNotify = '할당·멘션 알림';
  @override
  final settingsJiraInterval = '확인 간격';
  @override
  String settingsJiraMinutes(int n) => "$n분";
  @override
  final settingsJiraHint = 'pitwall이 켜져 있을 때만 Jira에 묻습니다.';
  @override
  final restoreTabs = '이전 탭 배치 복원';
  @override
  final restoreHint = '다음 시작 시 실행 중인 세션의 탭 순서와 화면 분할을 복원합니다.';
  @override
  final confirmExit = '종료 전 확인';
  @override
  final confirmHint = '끄면 실행 중인 세션과 서버를 유지하고 창만 닫습니다.';
  @override
  final confirmTabStop = '탭 닫을 때 확인';
  @override
  final confirmTabStopHint = '끄면 탭 ×가 세션을 바로 중지합니다.';
  @override
  final appearance = '화면 및 테마';
  @override
  final settingsSearch = '설정 검색';
  @override
  final terminalSettings = '터미널';
  @override
  final lineSpacing = '줄 간격';
  @override
  final terminalTransparency = '배경 투명도';
  @override
  final terminalScrollback = '스크롤 기록';
  @override
  final terminalArtOff = '배경 그림이 있는 스타일에서 그림을 켜면 조절할 수 있습니다.';
  @override
  final spacingTight = '좁게';
  @override
  final spacingNormal = '기본';
  @override
  final spacingWide = '넓게';
  @override
  final resetDefaults = '기본값 복원';
  @override
  final undoSettings = '이전 설정으로 되돌리기';
  @override
  final backgroundArt = '배경 그림';
  @override
  final performance = '성능';
  @override
  final modeEco = '절전';
  @override
  final modeBalanced = '균형';
  @override
  final modeSmooth = '부드럽게';
  @override
  final hiddenTabs = '성능 모드';
  @override
  String performanceHint(int keep, int seconds, {required bool slowOutput}) =>
      '숨은 탭 $keep개 유지${slowOutput ? ' · 부하 때 출력 늦춤' : ''} · $seconds초 쉬면 애니메이션 멈춤';
  @override
  final agentDefault = '기본 에이전트';
  @override
  final agentHint = '다음 새 세션에 사용할 에이전트입니다. 마지막 선택을 기억합니다.';
  @override
  final terminalExample = '터미널 미리보기';
  @override
  final terminalSamplePassed = '테스트 3개 통과';
  @override
  final terminalSampleHint = '입력 후 Enter로 미리 보기';
  @override
  final terminalSampleNotice = '미리보기일 뿐 명령은 실행되지 않습니다.';
  @override
  final settingsAbout = '앱 정보 및 업데이트';
  @override
  final settingsTestNotice = '알림 테스트';
  @override
  final settingsGeneralDesc = '언어와 시작·종료 동작';
  @override
  String get settingsNotifyDesc => '어떤 상황에서 ${isMac ? 'macOS' : 'Windows'} 알림을 띄울지';
  @override
  final settingsAccountsDesc = '외부 서비스 연결 (선택)';
  @override
  final settingsGroupAppearance = '화면';
  @override
  final settingsUpdate = '업데이트';
  @override
  final settingsUpdateDesc = 'pitwall 버전과 새 버전 확인';
  @override
  final codexReviewTitle = '승인 요청 검토';
  @override
  final codexReviewDefault = '전체 기본값';
  @override
  final codexReviewInherit = '기본값 사용';
  @override
  final codexReviewCli = 'Codex 설정 따르기';
  @override
  final codexReviewUser = '직접 승인';
  @override
  final codexReviewAuto = '자동 검토';
  @override
  final codexReviewHint = '새 Codex 세션에 적용됩니다. 자동 검토를 선택하면 Codex가 검토 가능한 요청을 승인하거나 거절합니다. 샌드박스 권한은 유지됩니다.';
  @override
  final codexUpdateTitle = 'Codex CLI 자동 업데이트';
  @override
  final codexUpdateHint = '6시간마다 새 버전을 확인하고 Pitwall의 Codex 세션이 모두 끝나면 설치합니다. 이 PC에서 함께 쓰는 Codex 서버가 재시작될 수 있습니다.';
  @override
  final codexUpdating = 'Codex CLI 업데이트 중입니다. 설치가 끝나면 세션을 열 수 있습니다.';
  @override
  String codexUpdateWaiting(String current, String latest) => '$current → $latest · Codex 세션 종료 대기 중';
  @override
  String codexUpdateCurrent(String version) => '현재 $version · 최신 버전입니다.';
  @override
  String codexUpdateDone(String version) => '$version 설치 완료 · 새 세션부터 적용됩니다.';
  @override
  final codexUpdateUnsupported = '자동 업데이트를 지원하는 Codex CLI를 찾지 못했습니다.';
  @override
  final codexUpdateFailed = '업데이트를 확인하거나 설치하지 못했습니다. 다음 확인 때 다시 시도합니다.';
  @override
  final codexReviewScope = '적용 대상';
  @override
  final claudePermTitle = '권한 요청';
  @override
  final claudePermCli = 'Claude 설정 따르기';
  @override
  final claudePermEdits = '수정 자동 허용';
  @override
  final claudePermAuto = '자동';
  @override
  final claudePermBypass = '전부 허용';
  @override
  final claudePermHint = '새 Claude 세션에 적용됩니다. 자동은 Claude Code가 위험하지 않은 요청을 스스로 허용하고, 전부 허용은 아무것도 묻지 않습니다.';
  @override
  final leaderApprovalTitle = '리더가 팀원 권한 승인';
  @override
  final leaderApprovalHint = '끄면 나만 답합니다.';
  @override
  final settingsClaudeDesc = '기본 에이전트, 연결 상태 및 외부 계정';
  @override
  String settingsVersionFooter(String version) => 'pitwall v$version';
  @override
  final settingsDeveloper = '개발자';
  @override
  final settingsDeveloperDesc = '진단 도구';
  @override
  final settingsGroupDiag = '진단 기록';
  @override
  final diagHint = '기본은 메모리 기록 · 종료 후 선택해서 내보내기';
  @override
  final diagNoticeTest = '알림 말풍선 시험';
  @override
  final diagNoticeTestHint = '가짜 알림 3개, 아무것도 지우지 않음';
  @override
  final diagNoticeTestSend = '보내기';
  @override
  final diagBeat = '움직임';
  @override
  final diagLaunchTiming = '세션 시작 시간';
  @override
  final diagLaunchTimingHint = '단계별 시간을 서버 로그에, 서버를 다시 켜면 꺼짐';
  @override
  final diagBeatHint = '펫·로딩 표시 멈춤, 비교 측정용';
  @override
  final diagTraceLocked = '기록을 끝낸 뒤 변경할 수 있습니다.';
  @override
  final diagStart = '시작';
  @override
  final diagStop = '끝내기';
  @override
  final diagSummaryTitle = '진단 요약';
  @override
  final diagCopy = '복사';
  @override
  final diagTrace = '터미널 출력';
  @override
  final diagTraceHint = '보고 있는 터미널 화면과 출력을 파일에 저장합니다. 비밀번호 등 민감한 내용이 포함될 수 있습니다.';
  @override
  final diagOpenFolder = '폴더 열기';
  @override
  final diagDelete = '기록 삭제';
  @override
  final diagDeletePrompt = '이번에 저장한 터미널 출력 파일을 삭제할까요?';
  @override
  final diagDeleteFailed = '기록이 변경됐거나 삭제할 수 없습니다.';
  @override
  final settingsGroupNotify = '알림 받을 상황';
  @override
  final updateCurrent = '현재 버전';
  @override
  final updateAuto = '업데이트 자동 확인';
  @override
  final updateAutoHint = '앱을 켤 때와 그 뒤 6시간마다 GitHub에서 새 릴리스를 확인합니다.';
  @override
  final updateNotChecked = '아직 확인하지 않았습니다';
  @override
  final updateChecking = '확인 중…';
  @override
  final updateLatest = '최신 버전입니다';
  @override
  String updateAvailable(String tag) => '$tag 버전을 설치할 수 있습니다';
  @override
  final updateFailed = '연결을 확인하고 다시 시도하세요';
  @override
  final updateCheckNow = '지금 확인';
  @override
  final setupTitle = 'pitwall 설치';
  @override
  final setupPath = '설치 위치';
  @override
  final setupDesktop = '바탕 화면에 바로가기 만들기';
  @override
  final setupLaunch = '설치 후 pitwall 실행';
  @override
  final setupInstall = '설치하기';
  @override
  String get setupHint => '현재 ${isMac ? 'macOS' : 'Windows'} 계정에만 설치합니다.';
  @override
  final setupTools = '사용할 도구를 연결하세요';
  @override
  final setupLater = '나중에 연결';
  @override
  final setupBoard = '보드로 이동';
  @override
  final setupNote = '변경할 내용을 먼저 보여 드립니다. 기존 설정 파일은 백업합니다.';
  @override
  final updateVerified = '서명 확인 완료';
  @override
  final updateChanges = '변경 사항 보기';
  @override
  final updateInstall = '업데이트';
  @override
  final updateNotInstallable = '설치 스크립트로 설치한 경우에만 앱에서 업데이트할 수 있습니다';
  @override
  final updateMacHint = 'pitwall을 종료하고 터미널에서 실행하세요';
  @override
  String updatePill(String tag) => '$tag 업데이트';
  @override
  final updateConfirmTitle = '업데이트';
  @override
  String updateConfirmBody(String tag) => 'pitwall을 닫고 $tag 버전으로 바꿉니다. 끝나면 pitwall이 다시 켜집니다.';
  @override
  String updateSessionsEnd(int n) => '실행 중인 세션 $n개가 끝납니다';
  @override
  String updateReady(String tag) => '$tag 버전 준비 완료. ‘다시 시작해서 업데이트’를 누르면 적용됩니다';
  @override
  final updateReadyZip = 'zip 준비 완료. 지금 적용하지 않으면 다음 실행 때 다시 선택하세요';
  @override
  final updateApply = '다시 시작해서 업데이트';
  @override
  String updateDownloading(int percent) => '내려받는 중… $percent%';
  @override
  final updatePreparing = '준비 중…';
  @override
  String updateInstallFailed(String reason) => '업데이트를 준비하지 못했습니다: $reason';
  @override
  final updateFailDownload = '내려받지 못했습니다';
  @override
  final updateFailChecksum = '파일 확인값이 맞지 않습니다. zip을 다시 받으세요';
  @override
  final updateFailSignature = '서명이 맞지 않습니다. 같은 릴리스의 zip과 서명 파일을 다시 받으세요';
  @override
  final updateFailUnsigned = '서명 파일(.zip.sig)이 없습니다. 릴리스에서 zip과 .zip.sig를 같은 폴더에 받으세요';
  @override
  final updateFailArchive = 'zip 파일이 올바르지 않습니다';
  @override
  final updateFailVersion = 'zip 안 버전이 맞지 않습니다';
  @override
  final updateFailOlder = '지금보다 낮은 버전은 설치할 수 없습니다';
  @override
  final updateFailFiles = '디스크 여유 공간과 설치 폴더 옆 .update 폴더에 다른 파일이 있는지 확인하세요';
  @override
  final updateFailLaunch = '교체 도우미를 실행하지 못했습니다';
  @override
  final updateFailStop = '서버 종료를 확인하지 못했습니다. 세션을 확인한 후 다시 시도하세요.';
  @override
  final settingsSaveFailed = '설정을 저장하지 못했습니다. 저장 공간과 폴더 권한을 확인하세요.';
  @override
  final updateFailSwap = '새 버전으로 바꾸지 못했습니다';
  @override
  final updateFailZipHint = '네트워크가 막혀 있으면 아래 "zip 파일로 설치"를 쓸 수 있습니다';
  @override
  final updateZipTitle = 'zip 파일로 설치';
  @override
  String get updateZipHint =>
      'github.com/lima1016/pitwall/releases에서 ${isMac ? 'pitwall-macos-arm64.zip' : 'pitwall-windows-x64.zip'}과 .zip.sig를 같은 폴더에 받아 zip을 고릅니다';
  @override
  final updateZipPick = 'zip 고르기…';
  @override
  final whatsNewTitle = '새 기능';
  @override
  final whatsNewSeeAll = '모두 보기';
  @override
  final whatsNewOk = '확인';
  @override
  final whatsNewClose = '닫기';
  @override
  final whatsNewNow = '지금';
  @override
  final whatsNewOlder = '이전 버전은 GitHub 릴리스에서';
  @override
  String whatsNewMore(int n) => '그 밖에 새 기능 $n개';
  @override
  String whatsNewFixes(int n) => '고침 $n';
  @override
  String whatsNewFeatures(int n) => '새 기능 $n';
  @override
  final updateZipFilter = 'pitwall zip';
  @override
  String updateZipConfirmBody(String name) => 'pitwall을 닫고 $name 파일의 버전으로 바꾼 뒤 다시 켭니다.';
  @override
  String updateDone(String tag) => '$tag 버전으로 업데이트했습니다';
  @override
  final updateNotFinished = '지난 업데이트를 마치지 못했습니다';
  @override
  final updateNotFinishedInUse = '설치 폴더를 쓰는 프로그램이 있어 바꾸지 못했습니다. 이전 버전을 그대로 씁니다';
  @override
  final updateNotFinishedOther = '이전 버전을 그대로 씁니다. 다시 시도하거나 zip 파일로 설치할 수 있습니다';
  @override
  final updateNotFinishedSwap = '새 버전 파일을 다른 프로그램(보안 검사 등)이 쓰고 있어 바꾸지 못했습니다. 이전 버전을 그대로 씁니다. 다시 시도하거나 zip 파일로 설치하세요';
  @override
  String updateNotFinishedHolders(String names) => '아직 떠 있던 프로그램: $names';
  @override
  final boardAllTitle = '전체 세션';
  @override
  final groupWorking = '작업 중';
  @override
  final groupReady = '준비됨';
  @override
  final groupDone = '완료';
  @override
  final filterAll = '전체';
  @override
  final filterWaiting = '대기';
  @override
  final viewCards = '카드';
  @override
  final viewList = '목록';
  @override
  final copyCommand = '복사';
  @override
  final copied = '복사했습니다';

  String _unit(Duration d) {
    final (n, u) = timeUnitOf(d);
    return switch (u) {
      TimeUnit.second => '$n초',
      TimeUnit.minute => '$n분',
      TimeUnit.hour => '$n시간',
      TimeUnit.day => '$n일',
    };
  }

  @override
  String ago(Duration d) => '${_unit(d)} 전';
  @override
  String elapsedFor(Duration d) => '${_unit(d)}째';
  @override
  String waitFor(Duration d) => switch (waitParts(d)) {
    null => '방금',
    (0, final m) => '$m분',
    (final h, 0) when h < 24 => '$h시간',
    (final h, final m) when h < 24 => '$h시간 $m분',
    (final h, _) => '${h ~/ 24}일',
  };

  // 2026-12-01 UX 다듬기
  @override
  final codeExpand = '전체 보기';
  @override
  final codeCollapse = '접기';
  @override
  String afterAnswerNext(String name) => '다음 대기: $name';
  @override
  String afterAnswerBack(String name) => '이전 세션: $name';
  @override
  final hooksSidebarMissing = 'hook 미연결';
  @override
  final hooksSidebarOutdated = 'hook 다시 연결';
  @override
  final projectsPastConversationMenu = '이전 대화 열기';
  @override
  final unseenDone = '새로 끝남 (아직 열어 보지 않음)';
  @override
  final unseenChip = '새 답변';
  @override
  final unseenNew = '새 세션 (아직 열어 보지 않음)';
  @override
  final unseenNewChip = '새 세션';
  @override
  final tabStarting = '시작 중';
  @override
  final turnTestPass = '통과';
  @override
  final turnTestFail = '실패';
  @override
  final turnTestRan = '실행함';
  @override
  final turnTestNone = '안 돌림';
  @override
  String turnChipTip(String? test, int files) => '${test == null ? '' : '테스트 $test · '}고친 파일 $files';
  @override
  final clearFinished = '끝난 세션 지우기';
  @override
  String treeEnded(int n) => '끝난 $n개';

  @override
  String status(Status s) => switch (s) {
    Status.starting => '준비됨',
    Status.working => '작업 중',
    Status.needsPermission => '승인 대기',
    Status.needsInput => '입력 대기',
    Status.idle => '응답 완료',
    Status.ended => '종료됨',
    Status.failed => '실패',
    Status.stopped => '중지됨',
    Status.unknown => '알 수 없음',
  };
}
