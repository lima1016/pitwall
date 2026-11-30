// 화면 문구는 이 사전 한 곳에 둔다 (DESIGN.md 8.1). 웹 web/src/i18n/ko.ts와 같은 말을 쓴다.
// 나중에 영어를 더할 때 같은 키로 en.dart를 만든다.

import '../api/types.dart';

abstract final class Ko {
  static const appName = 'pitwall';
  static const tagline = 'Claude Code 세션 관제탑';

  static const connConnecting = '연결 중…';
  static const connOpen = '실시간';
  static const connReconnecting = '연결 끊김. 다시 연결하는 중…';
  static const connDown = '서버 없음';

  static const serverDownTitle = '서버가 실행 중이 아닙니다';
  static const serverDownHint = '터미널에서 pitwall을 실행한 뒤 다시 시도하세요.';
  static const retry = '다시 시도';
  static const reasonNoRuntime = 'runtime.json을 찾지 못했습니다.';
  static const reasonBadRuntime = 'runtime.json을 읽을 수 없습니다.';
  static const reasonUnreachable = '서버에 연결할 수 없습니다.';
  static const reasonUnauthorized = '서버가 연결을 거부했습니다 (인증 실패).';

  static const projectsTitle = '프로젝트';
  static const projectsAll = '전체 세션';
  static const projectsUnclassified = '미분류';

  static const boardTitle = '세션';
  static const boardEmptyTitle = '보드가 비어 있습니다';
  static const boardEmpty =
      '아직 세션이 없습니다. pitwall init 후 아무 터미널에서 claude를 실행하세요.';
  static const boardEmptyFilteredTitle = '이 프로젝트에는 아직 없습니다';
  static const boardEmptyFiltered = '이 프로젝트의 세션이 없습니다.';

  static const cardStale = '30분 넘게 소식 없음';
  static const cardLastPrompt = '마지막 지시';
  static const cardActivity = '현재';
  static const cardPermission = '실행하려는 작업';
  static const cardNoBranch = '브랜치 없음';
  static const originOwned = 'pitwall에서 시작';
  static const originObserved = 'pitwall 밖에서 시작';

  static const detailBack = '전체 보기';
  static const detailWorkspace = '작업 위치';
  static const detailBranch = '브랜치';
  static const detailProject = '프로젝트';
  static const detailOrigin = '시작한 곳';
  static const detailStatus = '상태';

  // 크게 보기 (웹 focus.*)
  static const focusObserved = 'pitwall 밖에서 시작한 세션이라 여기서 터미널을 볼 수 없습니다.';
  static const focusDisconnected = 'pitwall 연결이 끊겼습니다. 다시 연결될 때까지 터미널 입력이 멈춥니다.';
  static const focusFinished = '세션이 끝났습니다. 마지막 화면입니다.';
  static const answerInIde = 'IDE 터미널에서 답하세요.';
  static const answerInTerminal = '세션을 열어 터미널에서 답하세요.';
  static const terminalKeysHint = '복사 Ctrl+Shift+C · 붙여넣기 Ctrl+V · Ctrl+C는 claude로 보냅니다';

  // 크게 보기 이동과 제자리 분할 (DESIGN.md 8.1)
  static const focusTabs = '같은 프로젝트 세션';
  static const focusTabHint = 'Alt+← / Alt+→ 이전·다음 세션 · j / k 대기 세션';
  static const splitRight = '오른쪽으로 나누기';
  static const splitDown = '아래로 나누기';
  static const splitMax = '분할은 최대 4칸입니다. 칸을 닫은 뒤 나누세요.';
  static const paneClose = '칸 닫기';
  static const panePickTitle = '세션 고르기';
  static const panePickHint = '이 칸에 열 같은 프로젝트 세션을 고르세요.';
  static const panePickEmpty = '이 프로젝트에는 고를 세션이 없습니다.';
  static const paneAlreadyOpen = '열려 있음';
  static const paneStartTitle = '새 세션 시작';
  static const paneQuickStart = '바로 시작 (메인 폴더)';
  static const paneQuickStartTip = '메인 폴더에서 첫 지시 없이 Claude를 시작해 이 칸에 엽니다';
  static const paneNewWorktree = '새 worktree로…';
  static const paneNewWorktreeTip = '새 세션 창을 열어 브랜치·작업 위치·첫 지시를 정합니다. 만든 세션은 이 칸에 열립니다';

  // 권한 응답 (웹 permission.*)
  static const permAllow = '허용';
  static const permDeny = '거부';
  static const permDenyReason = 'Claude에게 전할 사유 (선택)';
  static const permDenyPlaceholder = '예: 대신 npm ci를 쓰세요';
  static const permDenySubmit = '거부 보내기';
  static const permCancel = '취소';
  static const permSending = '보내는 중…';
  static const permGone = '이미 처리됐거나 터미널로 넘어간 요청입니다. 터미널에서 아직 묻고 있으면 거기서 답하세요.';
  static String permFailed(String m) => '응답을 보내지 못했습니다: $m';

  // 세션 중지·지우기 (웹 session.*)
  static const sessionStop = '세션 중지';
  static const sessionStopping = '중지하는 중…';
  static String stopConfirm(String name) => '"$name" 세션을 중지할까요? claude 프로세스가 종료되고 카드도 함께 사라집니다.';
  static const stopConfirmButton = '중지';
  static String stopFailed(String m) => '세션을 중지하지 못했습니다: $m';
  static const sessionDismiss = '보드에서 지우기';
  static String dismissFailed(String m) => '세션을 지우지 못했습니다: $m';
  static const notConnected = 'pitwall에 연결되어 있지 않습니다.';
  static const errorClose = '닫기';

  // 테마
  static const themeLabel = '테마';
  static const themeLight = '라이트';
  static const themeDark = '다크';
  static const themeSystem = '시스템';

  static String waitingCount(int n) => '대기 $n';

  // 서버 자동 실행·종료 (DESIGN.md 9장 M5.1+)
  static const serverChecking = '서버 확인 중…';
  static const serverStarting = '서버 시작 중…';
  static const exeNotFoundTitle = '서버 실행 파일을 찾을 수 없습니다';
  static const exeNotFoundHint =
      'pitwall.exe를 앱과 같은 폴더에 두거나, %APPDATA%\\pitwall\\app_settings.json에 '
      '"server_exe": "<pitwall.exe 절대 경로>"를 넣거나, PATH에 추가하세요.';
  static const exeSearched = '찾아본 곳';
  static const startFailedTitle = '서버를 시작하지 못했습니다';
  static const startFailedTimeout = '15초 안에 서버가 준비되지 않았습니다.';
  static const startFailedExited = '서버가 시작하자마자 종료되었습니다. 터미널에서 pitwall serve를 실행해 오류를 확인하세요.';
  static const startFailedSpawn = '서버 실행 파일을 실행할 수 없습니다.';
  static String exitTitle(int n) => '세션 $n개가 실행 중입니다';
  static const exitBody = '앱이 띄운 서버에서 세션이 돌아가고 있습니다. 서버를 백그라운드에 두면 세션은 계속 실행되고, 앱을 다시 켜면 이어서 볼 수 있습니다.';
  static const exitKeep = '서버를 백그라운드에 두고 닫기';
  static const exitStopAll = '세션까지 모두 종료';
  static const exitCancel = '취소';

  // Windows 알림 (DESIGN.md 8.1 "알림 (앱)"). 세션 이름과 상태만 쓴다. 프롬프트·도구 입력은 넣지 않는다.
  static const notifyPermission = '권한 요청을 기다립니다';
  static const notifyInput = '입력을 기다립니다';
  static const notifyDone = '작업을 마쳤습니다';
  static String notifyMany(int n) => '세션 $n개를 확인하세요';
  static String notifyMore(int n) => '외 $n개';

  // ---- M5.3 사이드바·프로젝트 추가·새 세션 (웹 projects.* / add.* / new.*) ----
  static const projectsDone = '완료';
  static const projectsAdd = '프로젝트 추가';
  static const projectsAddPlaceholder = '폴더 경로 (예: C:/work/my-app)';
  static const projectsAddSubmit = '추가';
  static const projectsRemove = '등록 해제';
  static String projectsRemoveConfirm(String name) => '"$name"을(를) pitwall에서 등록 해제할까요? 파일은 건드리지 않습니다.';
  static String projectsRemoveFailed(String m) => '프로젝트를 등록 해제하지 못했습니다: $m';
  static String projectsQuickStart(String name) => '$name에서 Claude 바로 시작';
  static String projectsMore(String name) => '$name 더보기';
  static const projectsNewSessionMenu = '새 worktree로 세션 시작…';
  static const projectsOpenPanelMenu = '메모리/Git 보기';
  static String quickStartFailed(String name, String m) => '$name에서 Claude를 시작하지 못했습니다: $m';

  static const addTitle = '프로젝트 추가';
  static const addClose = '닫기';
  static const addSearch = '저장소 검색';
  static const addSearchPlaceholder = '이름이나 경로로 검색…';
  static const addSearching = '찾는 중…';
  static const addEmptyTitle = '찾은 저장소가 없어요';
  static const addEmpty = '자주 쓰는 개발 폴더 아래에 git 저장소가 없습니다. 아래 "경로 직접 입력"을 쓰세요.';
  static const addNoMatchTitle = '일치하는 항목 없음';
  static const addNoMatch = '다른 이름으로 검색하거나 아래에서 경로를 직접 입력하세요.';
  static String addDiscoverFailed(String m) => '저장소를 찾지 못했습니다: $m';
  static String addFailed(String m) => '프로젝트를 추가하지 못했습니다: $m';
  static const addManual = '경로 직접 입력';
  static const addManualLabel = '폴더 경로';

  static const newTitle = '새 세션';
  static const newNoProjects = '먼저 왼쪽에서 프로젝트 폴더를 추가하세요.';
  static const newProject = '프로젝트';
  static const newLocation = '작업 위치';
  static const newLocNew = '새 worktree';
  static const newLocExisting = '기존 worktree';
  static const newLocMain = '메인 폴더';
  static const newBranch = '브랜치';
  static const newBranchPlaceholder = '예: feat/login';
  static const newBranchRequired = '브랜치 이름을 입력하세요.';
  static const newBranchSpaces = '브랜치 이름에는 공백을 넣을 수 없습니다.';
  static const newWorktree = 'worktree';
  static const newWorktreePlaceholder = '예: C:/work/my-app-login';
  static const newWorktreeHint = '이 프로젝트의 worktree여야 합니다 (git worktree list에 나오는 경로).';
  static const newWorktreeRequired = 'worktree를 고르거나 경로를 입력하세요.';
  static const newWorktreesLoading = 'worktree 목록을 불러오는 중…';
  static const newNoWorktrees = '이 프로젝트에는 메인 폴더 말고 worktree가 없습니다. 경로를 직접 입력할 수 있습니다.';
  static String newWorktreesFailed(String m) => 'worktree 목록을 불러오지 못했습니다: $m';
  static const newDetached = 'detached';
  static const newMainWarning = '주의: 메인 폴더에서 도는 다른 세션과 같은 파일을 고칠 수 있습니다.';
  static const newPrompt = '첫 지시 (선택)';
  static const newPromptPlaceholder = 'Claude가 무엇부터 시작할까요?';
  static const newPreview = '실행될 명령';
  static const newSubmit = '세션 시작';
  static const newSubmitting = '시작하는 중…';
  static const newCancel = '취소';
  static String newFailed(String m) => '세션을 시작하지 못했습니다: $m';

  // 보드/대시보드 전환과 대시보드 (웹 top.*, dashboard.*, DESIGN.md 8.1 "M5.4 대시보드")
  static const viewLabel = '화면';
  static const viewBoard = '보드';
  static const viewDashboard = '대시보드';
  static String resume(String name) => '$name(으)로 돌아가기';
  static const countWaiting = '입력 대기';
  static const countWorking = '작업 중';
  static const countDone = '완료';
  static const dashTitle = '사용량·비용';
  static const dashRefresh = '새로고침';
  static const dashTotalCost = '총 비용';
  static const costNote = '(API 환산, 참고용)';
  static const costNoteTip =
      'Claude Code가 API로 썼다면 이만큼이라고 계산해 로그에 남긴 환산값입니다. 정액제에서 실제로 청구되는 금액이 아닙니다.';
  static const dashTotalTokens = '토큰 합계';
  static const dashTokens = '토큰';
  static const tokenInput = '입력';
  static const tokenOutput = '출력';
  static const tokenCacheRead = '캐시 읽기';
  static const tokenCacheWrite = '캐시 쓰기';
  static const dashStatusChart = '세션 상태';
  static const dashPartial = '일부 프로젝트는 불러오지 못해 합계에서 빠졌습니다.';
  static const dashModelUsage = '모델별 사용량';
  static const dashModelCostChart = '모델별 비용';
  static const dashModelTokenChart = '모델별 토큰';
  static const dashModelTokenHint = '(입력 + 출력 + 캐시)';
  static const dashByProject = '프로젝트별 비용';
  static const dashProjects = '프로젝트';
  static const dashModels = '모델별 비용';
  static const dashOtherModels = '기타';
  static String dashMoreModels(int n) => '외 $n개';
  static const dashModelDetails = '모델별 자세히 보기';
  static const dashModelCol = '모델';
  static const dashCostCol = '비용';
  static const dashLoading = '불러오는 중…';
  static String dashFailed(String m) => '사용량을 불러오지 못했습니다: $m';
  static const dashNoUsage = '아직 기록된 사용량이 없습니다.';
  static const dashNoUsageHint = '이 프로젝트에서 Claude Code 세션을 실행하면 여기에 사용량이 쌓입니다.';
  static const dashEmptyTitle = '첫 프로젝트를 추가하세요';
  static const dashEmpty = '아직 프로젝트가 없습니다. 왼쪽에서 폴더를 추가하세요.';
  // 대시보드 가독성 개편 + 프로젝트별 토큰 (DESIGN.md 8.1)
  static const dashTotalTokenTile = '총 토큰';
  static const dashProjectTokens = '프로젝트별 토큰';
  static const dashProjectDetails = '프로젝트 상세';
  static const dashNoData = '데이터 없음';
  static const tokenTotal = '합계';
  static const dashCostShort = '비용';
  static const dashShortWaiting = '대기';
  static const dashShortWorking = '작업';
  static const dashShortDone = '완료';
  static String dashExactTokens(String n) => '$n 토큰';

  // 메모리/Git 패널 (M5.5, 웹 panel.* / memory.* / git.*)
  static String panelTitle(String name) => '$name 프로젝트 패널';
  static const panelClose = '패널 닫기';
  static const panelMemory = '메모리';
  static const panelGit = 'Git';
  static const memoryLoading = '메모리 파일을 불러오는 중…';
  static String memoryLoadFailed(String m) => '메모리 파일을 읽지 못했습니다: $m';
  static const memoryEmptyTitle = '저장된 메모리가 없습니다';
  static const memoryEmpty = '아직 메모리 파일이 없습니다 (CLAUDE.md, CLAUDE.local.md, .claude/).';
  static const memoryFiles = '메모리 파일';
  static const memorySkipped = '보여 주지 않는 파일';
  static const memorySkipBinary = '텍스트 아님';
  static const memorySkipTooLarge = '1 MiB 초과';
  static const memoryChanged = '방금 변경됨';
  static String memoryEditor(String path) => '$path 내용';
  static const memorySave = '저장';
  static const memorySaving = '저장하는 중…';
  static const memoryRevert = '되돌리기';
  static const memoryUnsaved = '저장하지 않은 수정';
  static const memorySaveHint = 'Ctrl+S 저장';
  static String memorySaveFailed(String m) => '저장하지 못했습니다: $m';
  static String memoryDiscardConfirm(String path) => '$path의 저장하지 않은 수정을 버릴까요?';
  static const memoryCloseConfirm = '저장하지 않은 수정이 있습니다. 버리고 패널을 닫을까요?';
  static const memoryDiscardTitle = '수정 버리기';
  static const memoryDiscard = '버리기';
  static const memoryConflict =
      '편집을 시작한 뒤 다른 곳에서 이 파일이 바뀌었습니다. 내 수정은 편집 칸에 그대로 있습니다. 아래 최신 내용과 비교해서 고르세요.';
  static const memoryConflictDeleted = '편집을 시작한 뒤 다른 곳에서 이 파일이 지워졌습니다. 내 수정은 편집 칸에 그대로 있습니다.';
  static const memoryLatest = '최신 내용';
  static const memoryLoadLatest = '최신 내용 불러오기 (내 수정 버림)';
  static const memoryOverwrite = '그래도 내 내용으로 저장';
  static const gitRefresh = '새로고침';
  static const gitLoading = '불러오는 중…';
  static String gitFailed(String m) => 'git 상태를 읽지 못했습니다: $m';
  static const gitBranch = '브랜치';
  static const gitDetached = 'detached HEAD';
  static const gitBare = 'bare';
  static const gitChanged = '변경 파일';
  static const gitWorktrees = 'worktree';
  static const gitCommits = '최근 커밋';
  static const gitNoCommits = '아직 커밋이 없습니다.';

  // 사이드바 트리·프로젝트 = 터미널·프로젝트별 보드 (DESIGN.md 8.1 "사이드바 트리와 프로젝트 = 터미널")
  static const navNoSessions = '세션 없음';
  static const navStart = '시작';
  static String navExpand(String name) => '$name 펼치기';
  static String navCollapse(String name) => '$name 접기';
  static String navStartTip(String name) => '$name에서 바로 시작 (메인 폴더)';
  static String navStatus(Status s) => switch (s) {
    Status.starting => '시작 중',
    Status.working => '작업 중',
    Status.needsPermission => '승인 대기',
    Status.needsInput => '입력 대기',
    Status.idle => '유휴',
    Status.ended => '완료',
    Status.failed => '실패',
    Status.stopped => '중지됨',
    Status.unknown => '알 수 없음',
  };
  static const projectHomeEmpty = '실행 중인 세션이 없습니다.';
  static String projectHomeFinished(int n) => '끝난 세션 $n개는 왼쪽 목록에서 열 수 있습니다.';
  static const projectHomeHint = '새 세션을 시작하면 Claude 터미널이 바로 열립니다.';
  static const projectHomeQuickStart = '바로 시작';
  static const projectHomeQuickStartTip = '메인 폴더에서 첫 지시 없이 Claude를 시작합니다';
  static const projectHomeNewWorktreeTip = '새 세션 창을 열어 브랜치·작업 위치·첫 지시를 정합니다';
  static String boardGroupOpen(String name) => '$name 터미널 열기';
  // 펫 (DESIGN.md 8.1 "펫 (앱)"). 말풍선에는 개수와 세션 이름만.
  static String petBubblePermission(int n) => '승인 대기 $n개';
  static String petBubbleInput(int n) => '입력 대기 $n개';
  static String petBubbleMixed(int n) => '대기 $n개';
  static const petBubbleOpenHint = '눌러서 첫 대기 세션 열기';
  static const petTitle = '펫';
  static const petMenuTooltip = '펫 설정';
  static const petEnabled = '펫 보이기';
  static const petEnabledHint = '세션 상태에 따라 움직이는 작은 펫. 펫 자리를 눌러도 아래 화면이 그대로 반응합니다.';
  static const petPosition = '위치';
  static const petPosSidebar = '사이드바 아래';
  static const petPosCorner = '오른쪽 아래';
  static const petSize = '크기';
  static String petSizeValue(int px) => '${px}px';
  static String petSizeSidebarCap(int px) => '사이드바 아래에서는 사이드바 폭에 맞춰 ${px}px로 보입니다.';
  static const petBubble = '대기 말풍선';
  static const petBubbleHint = '승인·입력을 기다리는 세션이 있으면 개수와 첫 세션 이름을 보여 줍니다.';
  static const petList = '펫';
  static const petBuiltinName = '피트 (기본)';
  static const petInUse = '사용 중';
  static const petUse = '이 펫 쓰기';
  static const petImport = 'SVG 가져오기…';
  static String petImportHint(String limit) => 'SVG $limit 이하. 상태별 그림이 없으면 기본 그림에 움직임으로 상태를 보여 줍니다.';
  static const petMaxSvg = '최대 파일 크기';

  /// SVG 크기 상한 표시. 1MB 단위로 떨어지면 MB, 아니면 KB.
  static String petSvgSize(int bytes) {
    const mb = 1024 * 1024;
    return bytes >= mb && bytes % mb == 0 ? '${bytes ~/ mb}MB' : '${bytes ~/ 1024}KB';
  }

  static const petImporting = '가져오는 중…';
  static const petRename = '이름 바꾸기';
  static const petNameHint = '펫 이름';
  static const petNameEmpty = '이름을 입력하세요.';
  static const petDelete = '삭제';
  static String petDeleteConfirm(String name) => '"$name" 펫을 지울까요? 가져온 SVG 파일도 함께 지워집니다.';
  static const petSlots = '상태별 그림';
  static const petSlotBase = '기본';
  static const petSlotIdle = '쉬는 중';
  static const petSlotWorking = '작업 중';
  static const petSlotWaiting = '대기';
  static const petSlotDone = '완료';
  static const petSlotImport = '가져오기…';
  static const petSlotClear = '지우기';
  static const petSlotNone = '없음 (기본 그림)';
  static const petSave = '저장';
  static const petClose = '닫기';
  static const petMoodIdle = '펫: 쉬는 중';
  static const petMoodWorking = '펫: 작업 중';
  static const petMoodWaiting = '펫: 대기 중인 세션이 있음';
  static const petMoodDone = '펫: 작업을 마침';
  static String petErrTooLarge(String limit, {bool canRaise = false}) =>
      canRaise ? 'SVG가 $limit보다 큽니다. 위의 "$petMaxSvg"에서 상한을 올릴 수 있습니다.' : 'SVG가 $limit보다 큽니다.';
  static const petErrNotUtf8 = 'UTF-8 텍스트 SVG가 아닙니다.';
  static const petErrDoctype = 'DOCTYPE·ENTITY가 든 SVG는 받지 않습니다.';
  static const petErrNotSvg = 'SVG 파일이 아닙니다.';
  static const petErrBroken = 'SVG를 읽을 수 없습니다 (깨진 파일).';
  static const petErrUnreadable = '파일을 읽지 못했습니다.';
  static const petErrSave = '펫 파일을 저장하지 못했습니다.';
  static const petErrPicker = '파일 선택 창을 열지 못했습니다.';
  static const petPickerFilter = 'SVG 이미지 (*.svg)';

  static String status(Status s) => switch (s) {
    Status.starting => '시작',
    Status.working => '작업 중',
    Status.needsPermission => '권한 요청',
    Status.needsInput => '입력 대기',
    Status.idle => '대기',
    Status.ended => '종료',
    Status.failed => '실패',
    Status.stopped => '중지됨',
    Status.unknown => '알 수 없음',
  };
}
