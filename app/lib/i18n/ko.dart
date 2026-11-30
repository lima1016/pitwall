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
