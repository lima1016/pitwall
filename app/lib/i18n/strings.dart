// 화면 문구 사전의 공통 모양. 한국어(ko.dart)와 영어(en.dart)가 이 클래스를 구현한다.
// 키를 하나 더하면 두 사전 모두 구현해야 컴파일된다 (빠진 키는 컴파일 오류).
// 화면은 `L.키`로 지금 언어의 사전을 읽는다. 언어를 바꾸는 것은 `setLanguage` 하나뿐이다.

import '../api/accounts_types.dart';
import '../api/maintenance.dart';
import '../api/project_types.dart' show CleanBlock;
import '../api/ship_types.dart' show ShipOperation;
import '../api/team_types.dart' show DeliveryState;
import '../api/types.dart';
import 'en.dart';
import 'ko.dart';

/// 화면 언어. `app_settings.json`의 `language` 값("system"/"ko"/"en")과는 다르다: 이것은 해석된 결과다.
enum AppLanguage {
  ko,
  en;

  Strings get strings => switch (this) {
    AppLanguage.ko => const KoStrings(),
    AppLanguage.en => const EnStrings(),
  };
}

AppLanguage _language = AppLanguage.ko;
Strings _current = const KoStrings();

/// 지금 언어. 앱은 시작할 때 설정으로 정한다(`main`). 테스트 기본값은 한국어다.
AppLanguage get currentLanguage => _language;

/// 지금 언어의 사전. 화면 문구는 모두 이것을 거친다.
// ignore: non_constant_identifier_names
Strings get L => _current;

/// 지금 언어를 바꾼다. 다시 그리기는 부르는 쪽(LanguageScope)이 한다.
void setLanguage(AppLanguage lang) {
  _language = lang;
  _current = lang.strings;
}

abstract class Strings {
  const Strings();

  final appName = 'pitwall';

  String get connConnecting;
  String get connReconnecting;
  String get connDown;

  String get serverDownTitle;
  String get serverDownHint;
  String get retry;
  String get reasonNoRuntime;
  String get reasonBadRuntime;
  String get reasonUnreachable;
  String get reasonUnauthorized;

  String get projectsTitle;
  String get projectsAll;
  String get projectsUnclassified;

  String get boardEmptyTitle;
  String get boardEmpty;
  String get boardEmptyFilteredTitle;
  String get boardEmptyFiltered;

  String get cardPermission;
  String get cardNoBranch;
  String get prCiPending;
  String get prCiPass;
  String prCiFail(int n);
  String get prMerged;
  String get prClosed;
  String get prRefresh;

  String get focusNewTab;
  String get detailWorkspace;
  String get detailBranch;

  // 크게 보기
  String get focusDisconnected;
  String get focusFinished;
  String get focusInputLost;
  String get focusRestart;
  String get answerInTerminal;

  // 크게 보기 이동과 제자리 분할
  String get moveToSplit;
  String get splitRight;
  String get splitLeft;
  String get splitDown;
  String get splitUp;
  String get paneNewWorktree;

  // 권한 응답
  String get permAllow;
  String get permDeny;
  String get permDenyReason;
  String get permDenyPlaceholder;
  String get permDenySubmit;
  String get permCancel;
  String get permSending;
  String get permGone;
  String permFailed(String m);

  // 세션 중지·지우기
  String get sessionStop;
  String get sessionStopping;
  String stopConfirm(String name);
  String get stopConfirmButton;
  String get dontAskAgain;
  String stopFailed(String m);
  String get sessionDismiss;
  String dismissFailed(String m);

  /// 크게 보기 탭 × 툴팁: 잠든 탭(탭만 닫기), 끝난 세션(닫고 보드에서 지우기). owned 살아 있음은 [sessionStop].
  String get tabClose;
  String get tabCloseDismiss;

  /// 탭 오른쪽 클릭 메뉴: 그 세션의 작업 폴더 경로를 클립보드로.
  String get tabCopyPath;

  /// 탭 오른쪽 클릭 메뉴: 세션 이름 바꾸기. 창 제목·저장 버튼도 같이 쓴다.
  String get tabRename;
  String get tabRenameSave;

  /// 이름이 40자를 넘을 때 입력 창 아래 한 줄.
  String get tabRenameTooLong;
  String renameFailed(String m);

  /// 세션 그: 프로젝트 [⋯] "새 그룹", 세션 오른쪽 클릭 "그룹으로 옮기기",
  /// 그룹 줄 [⋯] "그룹 풀기", "그룹 없음" 줄, 이름 창의 [만들기], 실패 배너.
  String get groupNew;
  String get groupNewEllipsis;
  String get groupMoveTo;
  String get groupOut;
  String get groupUngroup;
  String groupFailed(String m);

  /// 팀 (DESIGN.md 4.9): 프로젝트 메뉴 "새 팀", 팀 줄 아래 [+ 팀원], 팀 줄 메뉴 "팀 지우기",
  /// 팀원 메뉴 "팀에서 빼기", 이름 창, 서버 오류 한 줄(코드별), 팀으로 띄웠는데 못 넣었을 때 알림.
  String get teamNew;
  String get teamName;
  String get teamCreate;
  String get teamAddMember;
  String get teamDelete;
  /// [ended]: 같이 끝나는 팀원 이름들.
  String teamDeleteConfirm(String name, List<String> ended);
  String get teamLeave;
  String get teamNameInvalid;
  String get teamNameDuplicate;
  String get teamTooMany;
  String get teamInOther;
  String get teamEnded;
  String get teamNotIn;
  String get teamJoinFailed;
  String teamFailed(String m);

  /// 가운데 팀 채널: 잠깐 연 팀원 터미널의 [← 채널], 보낸 사람 "나", 받는 사람, 입력칸, 전달 요약(0인 조각은 뺀다),
  /// 멈춤 줄·[이어가기], 보내기 실패·바이트 한도 한 줄, `team.paused` 알림(팀 이름만).
  String get teamBackToChannel;
  String get teamMe;
  String get teamSend;
  String get teamSeparate;
  String get teamLeaderSwitch;
  String get teamLeaderName;

  /// 리더 계획 카드: 작업 수, 새 팀원 수, 새로 띄울 담당 표시, 버튼, 고칠 점 안내, 시작한 계획, 계획 없음 오류.
  String teamPlanTasks(int n);
  String teamPlanNewMembers(int n);
  String get teamPlanNew;
  String get teamPlanStart;
  String get teamPlanCancel;
  String get teamPlanHint;
  String get teamPlanStarted;
  String get teamNoPlan;

  /// 리더 질문 카드: 작업 번호, 직접 쓰는 답 칸.
  String teamTaskNo(int n);
  String get teamAskOther;

  /// 리더 팀 작업 패널: 머리, 시작 전 한 줄, 작업 칸 상태(기다리는 작업은 표시 없음).
  String get teamTasks;
  String get teamTasksEmpty;
  String get teamTaskDone;
  String get teamTaskRunning;
  String get teamTaskAsking;
  String get teamTaskFailed;
  String get teamPausedReason;
  String get routeAll;
  String get routeNote;
  String get routeChoose;
  String get routeAuto;
  String get routeFixed;
  String get routeInvalid;
  String get routeHelp;
  String get routePlaceholder;
  String get routeKeys;
  String get teamFind;
  String get teamRetry;
  String get teamRoster;
  String get teamConflict;
  String get teamQueue;
  String get teamEmptyQueue;
  String get teamSaveTemplate;
  String get teamRestoreTemplate;
  String get teamSaveInfo;
  String get teamSaved;
  String get teamRoleEdit;
  String get teamInline;
  String teamWaitingCount(int count);
  String get teamRestoreInfo;
  String get teamNext;
  String get teamSource;
  String get teamNeeds;
  String get teamSaveFailed;
  String get teamQueueFail;
  String get teamNoHits;
  String get teamTemplateDelete;
  String get teamUnsent;
  String teamDelivery(DeliveryState s);
  String teamClock(DateTime t);
  String teamJoined(String name);
  String teamLeft(String name);
  String get teamPlanNewLabel;
  String get teamPlanAdd;
  String get teamPlanAddName;
  String get teamPlanAddDuty;
  String get teamPlanAddOk;
  String get teamPlanReplan;
  String get teamPlanReplanHint;
  String teamReplanText(List<String> removed, List<String> added);
  String get teamStampLeft;
  String get teamStampEnded;
  String teamMemberEnded(String name);
  String get teamIdle;

  /// 팀원이 하는 일 한 줄: [file] 고치는·읽는 중, 명령 돌리는·찾는 중, 그 밖.
  String teamEditing(String file);
  String teamReading(String file);
  String get teamRunning;
  String get teamSearching;
  String get teamWorkingNow;

  /// 팀원 추가 창: 제목·칸 이름·역할(이름, 맡을 일)·검사.
  String get teamMemberTitle;
  String get teamMemberRole;
  String get teamMemberName;
  String get teamMemberDuty;
  String get teamMemberFace;
  String get teamMemberAdd;
  String get teamRoleCustom;
  List<(String, String)> get teamRoles;
  String get teamMemberNameInvalid;
  String get teamMemberNameDuplicate;
  String get teamMemberDutyTooLong;
  String get teamExpand;
  String get teamCollapse;
  String get teamPaused;
  String get teamResume;
  String teamPausedNotice(String name);
  String get teamAsking;
  String get teamAnswerInTerminal;
  String get teamSendInvalid;
  String teamSendFailed(String m);
  String teamResumeFailed(String m);
  String teamTooLong(int bytes);

  /// 크게 보기 오른쪽 worktree 패널.
  String get rpNewWorktree;
  String get rpStartHere;
  String get rpNow;
  String get rpActive;
  String get rpNoSession;
  String get rpOpenExplorer;
  String rpExplorerFailed(String e);
  String get rpCollapse;
  String get rpExpand;
  String get rpUnclassified;
  String rpLoadFailed(String m);

  /// 오른쪽 패널 파일 탭과 파일 시트.
  String get rpTabFiles;

  /// 오른쪽 패널 기록 탭 (DESIGN.md M6.3-2).
  String get rpTabHistory;
  String get historyScopeWorktree;
  String get historyScopeProject;
  String get historyScopeAll;
  String get historySearchHint;
  String get historyEmpty;
  String historyLoadFailed(String m);
  String get historyCopyId;
  String get historyCopyCommand;
  String get historyFolderGone;

  String filesCurrent(String name);
  String get filesNotWorktree;
  String filesLoadFailed(String m);
  String get diffLoadFailed;
  String get filesTruncated;
  String get filesEmpty;
  String get filesSearchHint;
  String get filesSearchClear;
  String get filesNoMatch;
  String get fileMention;
  String get fileMentionWaiting;
  String get fileMentionStarting;
  String get fileMentionSpace;
  String get fileCopyPath;
  String get fileSkippedBinary;
  String get fileSkippedTooLarge;
  String get filesChangedOnly;
  String diffVsBase(String base);
  String get diffUncommitted;
  String get diffCompareWith;
  String get diffAuto;
  String get shipStepCommit;
  String get shipStepPush;
  String get shipStepPr;
  String get shipStepCi;
  String get shipUncommitted;
  String get shipCommitted;
  String get shipConflicts;
  String get shipNewFile;
  String get shipMessageHint;
  String shipFiles(int n);
  String get shipCommit;
  String get shipCommitAndPush;
  String get shipPush;
  String shipPushAsk(String target);
  String get shipCancel;
  String get shipPrTitle;
  String shipPrBase(String base);
  String get shipDraft;
  String get shipCreatePr;
  String get shipCreateMr;
  String get shipCiPending;
  String get shipCiPass;
  String shipCiFail(int n);
  String get shipHandOff;
  String shipInProgress(ShipOperation? op, int conflicts);
  String shipBehind(int behind);
  String shipFailed(String action, String? code, String? detail);
  String shipHandOffConflict(ShipOperation? op, List<String> files);
  String shipHandOffBehind(String target);
  String includeSkipped(int n);
  String get reviewHeader;
  String get reviewDeletedMark;
  String get reviewSend;
  String get reviewClearAll;
  String get reviewClose;
  String get reviewAddComment;
  String get reviewCancel;
  String get reviewEdit;
  String get reviewDelete;
  String get reviewStale;
  String get reviewTyping;
  String get reviewFinishEdit;
  String get reviewWaiting;
  String get reviewStarting;
  String get reviewNoSession;
  String get reviewChooseTarget;
  String get reviewSendFailed;
  String get reviewBinary;
  String get reviewTooLarge;
  String get reviewSendTo;
  String get reviewFiles;
  String reviewCount(int n, int files);
  String reviewTooLong(int n);
  String reviewLine(String range);
  String get fileChanged;
  String get fileImageTooLarge;
  String get fileViewRendered;
  String get fileViewSource;
  String fileLoadFailed(String m);

  /// 오른쪽 worktree 패널의 합치기·정리.
  String get rpCleanup;
  String get rpSessionOpen;
  String get rpSessionDelete;
  String rpCleanupConfirm(String path);
  String rpCleanupConfirmMerged(String path, String branch);
  String rpCleanupConfirmFolder(String path);
  String rpDeleteBranchToo(String branch);
  /// 합치지 않은 커밋 수를 모르면 null.
  String rpUnmergedLost(int? n);
  String get rpForceDelete;
  String rpCleanupChanges(List<String> lines);
  String rpCleanupIgnored(List<String> files);
  String rpCleanupLinks(List<String> links);
  String rpCleaned(String branch);
  String rpCleanedKeptBranch(String branch);
  String rpOpFailed(String m);

  /// 정리 가능 표시와 [모두 정리].
  String get rpCleanable;
  String get rpCleanableTip;

  /// 보관됨 묶음(worktree 없는 안 합친 브랜치)과 그 툴팁, 줄의 [되살리기].
  String get rpArchived;
  String get rpArchivedTip;
  String get rpRestore;
  String rpRestored(String branch);
  String get rpNothingToClean;

  /// worktree 이름 툴팁 둘째 줄: 정리 못 하는 이유 (짧게).
  String rpBlocked(CleanBlock why);
  String get rpCleanupAll;

  /// 메인 폴더 말고 worktree가 없을 때 (메인 폴더 카드는 두지 않는다, 2026-12-02).
  String get rpNoWorktrees;
  String get rpNotGit;
  String rpCleanableCount(int n);
  String rpCleanupAllConfirm(int n);
  String rpCleanedAll(int n);
  String cleanupOfferText(String label);
  String get cleanupOfferAction;

  /// 알림 말풍선의 [나중에] (#273).
  String get noticeLater;

  /// 새 버전 알림 말풍선의 [받기].
  String get updateDownload;
  String get cleanupOfferDone;
  String cleanupOfferFailed(String m);
  String rpCleanedSome(int done, int failed, String firstError);

  /// worktree 정리 409 `locked`(`git worktree lock`, 다른 도구 것).
  String get worktreeLocked;

  // Claude Code hook 연결 (#40)
  String get hooksCardTitle;
  String get hooksCardTitleOutdated;

  /// Codex hook이 낡았을 때 보드 위 카드 제목.
  String get codexCardTitleOutdated;
  String get hooksCardBody;
  String get hooksCardOutdated;
  String get hooksConnect;
  String get hooksPreviewTitle;
  String get hooksPreviewFile;
  String get hooksPreviewChanges;
  String get hooksAdd;
  String get hooksUpdatePath;
  String get hooksBackupNote;
  String get hooksNewFile;
  String get hooksNoChanges;
  String get hooksDone;
  String hooksBackupAt(String path);
  String hooksFailed(String m);
  String get settingsClaude;
  String get hooksSettingsHint;
  String get hooksStateInstalled;

  /// 다른 pitwall(설치본·개발 빌드)의 hook으로 연결됨.
  String get hooksStateOtherCopy;
  String get hooksStateMissing;
  String get hooksStateOutdated;
  String get hooksStateUnknown;
  String get hooksReconnect;
  String get hooksDisconnect;
  String get hooksDisconnectConfirm;
  String get hooksDisconnected;
  String get hooksStateUnavailable;
  String get codexTrustLine;
  String get codexTrustPending;
  String get codexOpenSettings;
  String get codexOpenFailed;
  String get codexPreviewTitle;
  String get codexBackupNote;
  String get codexDone;
  String codexFailed(String m);
  String get codexDisconnectConfirm;
  String get codexDisconnected;
  String get newAgent;
  String get newCodexMissing;
  String get notConnected;
  String get errorClose;

  // 테마
  String get themeLabel;
  String get themeLight;
  String get themeDark;
  String get themeSystem;
  String get paletteLabel;
  String get terminalFontLabel;
  String get terminalFontSmaller;
  String get terminalFontLarger;
  String get paletteBasic;
  String get palettePanorama;
  String get paletteMidnight;
  String get paletteAurora;
  String get paletteSunset;
  String get panoramaHint;
  String get paletteSketchbook;
  String get paletteForest;
  String get paletteGrandPrix;
  String get raceSystem;

  // 언어. 언어 이름은 어느 사전에서나 그 언어 자신의 말로 쓴다(못 읽는 언어로 바뀌어도 되돌릴 수 있게).
  // 한글은 ko.dart에만 두므로 영어 사전은 `languageKo`를 한국어 사전에서 빌린다.
  String get languageLabel;
  String get languageSystem;
  String get languageKo;
  final languageEn = 'English';

  // 서버 자동 실행·종료
  String get serverChecking;
  String get serverStarting;
  String get serverRestarting;
  String get exeNotFoundTitle;
  String get exeNotFoundHint;
  String get exeSearched;
  String get startFailedTitle;
  String get startFailedTimeout;
  String get startFailedExited;
  String get startFailedSpawn;
  String exitTitle(int n);
  String get exitBody;
  String get exitKeep;
  String get exitStopAll;
  String get exitCancel;
  String get stopAllHint;
  String get stopAllTitle;
  String get stopAllBody;
  String get stopAllFailed;
  String get stopAllRunning;

  // Windows 알림
  String get notifyPermission;
  String get notifyInput;
  String get notifyDone;
  String get trayMute;
  String get trayQuit;
  String notifyMany(int n);
  String notifyMore(int n);

  // 사이드바·프로젝트 추가·새 세션
  String get projectsDone;
  String get projectsAdd;
  String get projectsAddPlaceholder;
  String get projectsAddSubmit;
  String get projectsRemove;
  String projectsRemoveConfirm(String name, int running);
  String projectsRemoveFailed(String m);
  String projectsMore(String name);
  String get projectsNewSessionMenu;
  String get projectsOpenPanelMenu;
  String quickStartFailed(String name, String m);

  // 세션 복원 (M6.3)
  String resumeFailed(String error);
  String get resumeNoConversation;

  /// 잠든 탭 (DESIGN.md M6.3): 서버가 다시 켜진 뒤 아직 이어서 띄우지 않은 탭. 상태 툴팁과 칸 안 한 줄.
  String get tabSleeping;
  String get sleepingWaking;

  String get resumeAction;
  String get resumeForgetTip;

  /// [기록] 탭 맨 위 끊긴 세션 표시 (서버가 다시 켜지기 전에 끝나지 않은 pitwall 세션).
  String get historyInterrupted;

  String get addTitle;
  String get addClose;
  String get addSearchPlaceholder;
  String get addSearching;
  String get addEmptyTitle;
  String get addEmpty;
  String get addNoMatchTitle;
  String get addNoMatch;
  String addDiscoverFailed(String m);
  String addFailed(String m);
  String get addPickFolder;
  String get addPickerTitle;
  String get addPickerUnavailable;

  String get newTitle;
  String get newNoProjects;
  String get newProject;
  String get newLocation;
  String get newLocNew;
  String get newLocExisting;
  String get newLocMain;

  /// 메인 폴더에서 도는 세션·메인 폴더 줄의 짧은 배지 (사이드바 세션 줄, worktree 패널).
  String get mainBadge;
  String get tabNewMenu;
  String get tabNewWorktree;
  String get worktreeBadge;
  String get newBranch;
  String get newBranchPlaceholder;
  String get newBase;
  String get newBaseDefault;

  /// 새 세션 창 기준 칸 아래: 오래 fetch하지 않았다. [ago]는 [Strings.ago] 결과.
  String newLastFetch(String ago);
  String get newBranchSpaces;
  String get newWorktree;
  String get newWorktreePlaceholder;
  String get newWorktreeHint;
  String get newWorktreeRequired;
  String get newWorktreesLoading;
  String get newNoWorktrees;
  String newWorktreesFailed(String m);
  String get newDetached;
  String get newMainWarning;
  String get newPrompt;
  String get newPromptPlaceholder;
  String get newPreview;
  String get newSubmit;
  String get newCancel;
  String newFailed(String m);

  // 보드/대시보드 전환과 대시보드
  String get viewSessions;
  String get viewDashboard;
  String resume(String name);
  String get dashLoading;
  // M6.9 관리 패널 (DESIGN.md 9장 M6.9)
  String get dashManageTitle;
  String get dashRemeasure;
  String get tileRemovable;
  String tileRemovableSub(int files, {bool approx = false});
  String get tileDisk;
  String get tileDiskSub;
  String get tileMemory;
  String tileMemorySub(String app, String server);
  String get tileTerminals;
  String tileTerminalsSub(int exited, String uptime);
  String diskCleanSized(String size);
  String get diskPanel;
  String diskFileCount(int count);
  String get resourceLive;
  String get resourceApp;
  String get resourceGpu;
  String get resourceMissing;
  String get resourceDetails;
  String get resourceKeep;
  String get resourceRemove;
  String get resourceSeconds;
  String get diskLegend;
  String get diskOlderThan;
  String get diskGroupTemp;
  String get diskGroupHistory;
  String diskDays(int days);
  String diskDaysShort(int days);
  String diskItem(DiskItemId id);
  String diskItemHint(DiskItemId id);
  String diskProtected(int files);
  String get diskNoFolder;
  String get diskClean;
  String diskConfirm(String size, int files);
  String get diskConfirmOk;
  String diskFreed(String size);
  String diskFreedDetail(int removed, int inUse);
  String get diskRetry;
  String get diskRowCleaning;
  String get diskRowCleaned;
  String get diskRowFailed;
  String diskFailed(String m);
  String get diskLoading;
  String get diskTimedOut;
  String get diskCleaning;
  String get diskNothingChecked;
  String diskNothingOld(int days);
  String diskNoneOld(int days, String total);
  String get pwUnknown;
  String pwUptimeValue(int secs);

  // 메모리/Git 패널
  String panelTitle(String name);
  String get panelClose;
  String get panelMemory;
  String get panelGit;
  String get memoryLoading;
  String memoryLoadFailed(String m);
  String get memoryEmptyTitle;
  String get memoryEmpty;
  String get memoryFiles;
  String get memorySkipped;
  String get memorySkipBinary;
  String get memorySkipTooLarge;
  String get memoryChanged;
  String memoryEditor(String path);
  String get memorySave;
  String get memorySaving;
  String get memoryRevert;
  String get memoryUnsaved;
  String get memorySaveHint;
  String memorySaveFailed(String m);
  String memoryDiscardConfirm(String path);
  String get memoryCloseConfirm;
  String get memoryDiscardTitle;
  String get memoryDiscard;
  String get memoryConflict;
  String get memoryConflictDeleted;
  String get memoryLatest;
  String get memoryLoadLatest;
  String get memoryOverwrite;
  String get gitRefresh;
  String get gitLoading;
  String gitFailed(String m);
  String get gitBranch;
  String get gitDetached;
  String get gitBare;
  String get gitChanged;
  String get gitWorktrees;
  String get gitCommits;
  String get gitNoCommits;

  // 사이드바 트리·프로젝트 = 터미널·프로젝트별 보드
  String navExpand(String name);
  String navCollapse(String name);
  String navStatus(Status s);
  String get projectHomeEmpty;
  String projectHomeFinished(int n);
  String get projectHomeHint;
  String get projectHomeQuickStart;
  String get projectHomeQuickStartTip;
  String get projectHomeNewWorktreeTip;

  // 펫. 말풍선에는 개수와 세션 이름만.
  String petBubblePermission(int n);
  String petBubbleInput(int n);
  String petBubbleMixed(int n);
  String get petBubbleOpenHint;
  String get petTitle;
  String get petQuickOpen;
  String get petEnabled;
  String get petEnabledHint;
  String get petDragHint;
  String get petSize;
  String get petFade;
  String petFadeValue(int percent) => '$percent%';
  String petSizeValue(int px) => '${px}px';

  String get petBubble;
  String get petBubbleHint;
  String get petList;
  String get petMong;
  String get petSomi;
  String get petInUse;
  String get petUse;
  String get petImport;
  String petImportHint(String limit);

  /// SVG 크기 상한 표시. 1MB 단위로 떨어지면 MB, 아니면 KB. 두 언어 같은 표기다.
  String petSvgSize(int bytes) {
    const mb = 1024 * 1024;
    return bytes >= mb && bytes % mb == 0 ? '${bytes ~/ mb}MB' : '${bytes ~/ 1024}KB';
  }

  String get petImporting;
  String get petRename;
  String get petNameHint;
  String get petNameEmpty;
  String get petDelete;
  String petDeleteConfirm(String name);
  String get petSlots;
  String get petSlotBase;
  String get petSlotWorking;
  String get petSlotWaiting;
  String get petSlotImport;
  String get petSlotClear;
  String get petSlotNone;
  String get petSave;
  String get petMoodIdle;
  String get petMoodWorking;
  String get petMoodWaiting;
  String get petMoodDone;

  /// 상한(20MB 고정, #31)을 넘은 SVG.
  String petErrTooLarge(String limit);
  String get petErrNotUtf8;
  String get petErrDoctype;
  String get petErrNotSvg;
  String get petErrBroken;
  String get petErrUnreadable;
  String get petErrSave;
  String get petErrPicker;
  String get petPickerFilter;

  // M6.0 UI 개편
  // 창 버튼
  String get windowMinimize;
  String get windowMaximize;
  String get windowRestore;
  String get windowClose;
  // 상단 바
  String get sidebarCollapse;
  String get sidebarExpand;
  String get newSession;
  String get codexStartSetup;
  String get teamWaitingStart;
  String get agentList;
  String get codexLogin;
  String get codexTemp;
  String get codexCheckFailed;
  String get codexReady;
  String get codexSetupHint;
  String get codexRecheck;
  String get teamCodexHooks;
  String get teamAgentHint;
  String get teamExisting;
  String get approvalEmpty;
  String get approvalTitle;

  /// 권한 팝업·펫 말풍선: 다음 요청으로 넘기기, 나머지 요청 수와 승인함 열기.
  String get noticeNext;
  String approvalMore(int n);

  /// 승인함 일괄 허용: 처음, 두 번째로 누를 때, 그사이 들어와 빠진 요청 표시.
  String approvalAllowAll(int n);
  String approvalAllowAllConfirm(int n);
  String get approvalNew;
  String get inboxTitle;
  String inboxWaiting(int n);
  String chipWorking(int n);
  String chipReady(int n);
  String contextTip(int percent);
  String get refreshTerminalScreen;
  String get detailContext;
  String chipDone(int n);
  String inboxOpenTip(int n);
  // 설정 창
  String get settingsTitle;
  String get settingsGeneral;
  String get settingsNotify;
  String get settingsAccounts;
  String get settingsThemeHint;
  String get settingsLanguageHint;
  String get settingsNotifyPermission;
  String get settingsNotifyInput;
  String get settingsNotifyDone;
  String get settingsOn;
  String get settingsOff;
  String get settingsNotifyHint;
  final settingsGithub = 'GitHub';
  String get settingsConnect;
  // 연결된 계정 (DESIGN.md M6.5)
  final accGitlab = 'GitLab';
  final accJira = 'Jira';
  String get accGithubHint;
  String get accGhMissing;
  String get accGhLoggedOut;
  String get accGhEnterprise;
  String get accGhHostError;
  String get accGitlabHint;
  String get accJiraHint;
  String get accAdd;
  String get accRecheck;
  String get accDisconnect;
  String get accReplaceToken;
  String get accNone;
  String get accChecking;
  String get accNotChecked;
  String get accInsecure;
  String get accNoServer;
  String get accLoadFailed;
  String accDisconnectTitle(String name);
  String get accDisconnectBody;
  String get accAddGitlab;
  String get accAddJira;
  String accReplaceTitle(String name);
  String get accUrl;
  String get accEmail;
  String get accToken;
  String get accLabel;
  String get accJiraCloud;
  String get accJiraServer;
  String get accAllowInsecure;
  String get accTokenWhere;
  String get accGitlabScope;
  String get accJiraServerPat;
  String get accTokenStored;
  String accCheckMessage(AccountCheck c);
  // Jira 알림 (DESIGN.md M6.5-J1)
  String get viewJira;
  String get jiraNotices;
  String get jiraNoNotices;
  String jiraNextCheck(String time);
  String jiraFailing(String error);
  String jiraAssignedBy(String who);
  String jiraMentionedBy(String who);
  String jiraToastAssigned(String key);
  String jiraToastMentioned(String key);
  String jiraToastMany(int n);
  // Jira 작업 공간 (DESIGN.md M6.5-J2)
  String get jiraNoticeAll;
  String get jiraNoticeAssigned;
  String get jiraNoticeMentioned;
  String get jiraReadAll;
  String get jiraRead;
  String get jiraHide;
  String get jiraToday;
  String get jiraYesterday;
  String get jiraEarlier;
  // Jira 작업 공간 (DESIGN.md M6.5-J2)
  String get jiraNavNotices;
  String get jiraNavMyWork;
  String get jiraNavTeam;
  String get jiraMyIssues;
  String get jiraMineAssigned;
  String get jiraMineReported;
  String get jiraMineMentioned;
  String get jiraMineWatching;
  String get jiraFavFilters;
  String get jiraSavedViews;
  String get jiraSaveView;
  String get jiraSavedEmpty;
  String get jiraSaveViewTitle;
  String get jiraViewName;
  String get jiraViewMenu;
  String get jiraSave;
  String get jiraRename;
  String get jiraDelete;
  String get jiraViewsFull;
  String jiraOpenCount(int n);
  String get jiraJustRefreshed;
  String get jiraNewChanges;
  String get jiraJqlToggle;
  String get jiraFilter;
  String get jiraQuickViews;
  String get jiraConditions;
  String get jiraCondAny;
  String get jiraClearAll;
  String get jiraRefresh;
  String get jiraChipProject;
  String get jiraChipStatus;
  String get jiraChipType;
  String get jiraChipPriority;
  String get jiraChipReporter;
  String get jiraChipAssignee;
  String get jiraChipUpdated;
  String get jiraSearchHint;
  String get jiraFilterSearch;
  String get jiraClearChip;
  String get jiraCategory;
  String get jiraStatuses;
  String get jiraCatTodo;
  String get jiraCatProgress;
  String get jiraCatDone;
  String get jiraUpdatedAny;
  String get jiraUpdatedToday;
  String get jiraUpdatedWeek;
  String get jiraUpdatedMonth;
  String get jiraMe;
  String get jiraTypeToSearch;
  String get jiraJqlHint;
  String get jiraJqlTooLong;
  String get jiraJqlInvalid;
  String get jiraDropJqlTitle;
  String get jiraDropJqlBody;
  String get jiraDropJqlOk;
  String get jiraColKey;
  String get jiraColSummary;
  String get jiraColStatus;
  String get jiraColPriority;
  String get jiraColUpdated;
  String get jiraOverdue;
  String get jiraEmpty;
  String get jiraNarrow;
  String jiraFooterTotal(int shown, int total);
  String jiraFooterMore(int shown);
  String jiraFooterShown(int shown);
  String get jiraRetry;
  String get jiraOpenAccounts;
  String get jiraErrUnauthorized;
  String get jiraErrNotFound;
  String get jiraErrBadRequest;
  String get jiraErrTooMany;
  String get jiraErrNoActiveSprint;
  String jiraErrOther(String code);
  String get jiraNoSite;
  String get jiraSelectIssue;
  String get jiraStartWorktree;
  String get jiraOpenBrowser;
  String get jiraPropAssignee;
  String get jiraPropReporter;
  String get jiraPropPriority;
  String get jiraPropEpic;
  String get jiraPropDue;
  String jiraDue(DateTime d, int daysLeft);
  String get jiraUnassigned;
  String get jiraMoreInBrowser;
  String jiraComments(int n);
  String jiraOlderComments(int n);
  String get jiraNoComments;
  String get jiraNeedsScreen;
  String get jiraNoTransitions;
  String get jiraCommentHint;
  String get jiraCommentSend;
  String get jiraCommentUnknown;
  String jiraCommentFailed(String why);
  String get jiraCommentTooLong;
  // Jira 쉽게 쓰기 (M6.5-J3)
  String get jiraMwInProgress;
  String get jiraMwWaiting;
  String get jiraMwNext;
  String get jiraMwInProgressWhy;
  String get jiraMwWaitingWhy;
  String get jiraMwNextWhy;
  String get jiraMwNextNoSprint;
  String get jiraMwDoneHidden;
  String get jiraMwEmpty;
  String get jiraOpenAsTable;
  String get jiraLoadMore;
  String get jiraBack;
  String get jiraSessionStart;
  String get jiraSessionOpen;
  String get jiraSessionLabel;
  String get jiraQuickOverdue;
  String get jiraQuickStale;
  String get jiraQuickSprint;
  String get jiraQuickStalled;
  String get jiraQuickUnassigned;
  String get jiraQuickRecent;
  String get jiraQuickStalledOff;
  String get jiraColSession;
  String get jiraTeamPick;
  String get jiraTeamRemove;
  String get jiraTeamPickTitle;
  String jiraTeamPickHint(int max);
  String get jiraTeamNoBoards;
  String get jiraTeamScrum;
  String get jiraTeamKanban;
  String get jiraTeamBoardFilter;
  String jiraTeamDates(DateTime start, DateTime end);
  String jiraTeamDaysLeft(int days);
  String get jiraTeamProgress;
  String jiraTeamDoneOf(int total);
  String get jiraTeamPeople;
  String get jiraTeamPeopleSub;
  String get jiraTeamColName;
  String get jiraTeamColLoad;
  String get jiraTeamColStalled;
  String get jiraTeamNoPeople;
  String get jiraTeamAttention;
  String get jiraTeamAttentionSub;
  String get jiraTeamNoAttention;
  String get jiraTagFlagged;
  String get jiraTagStalledStatus;
  String jiraTagOverdue(int days);
  String jiraTagStale(int days);
  String jiraTeamCounted(int n);
  String get jiraTeamIdle;
  String jiraPersonSub(String scope, int n);
  String get jiraPersonFirst;
  String jiraPersonDone(int n);
  String get jiraShowMore;
  String get jiraAssignChange;
  String get jiraAssignSearch;
  String get jiraAssignNone;
  String get jiraAssignNoPerm;
  String get jiraAssignUnknown;
  String get jiraStalledTitle;
  String get jiraStalledHint;
  String jiraStalledCount(int n);
  String get jiraStalledLoadFailed;
  String get jiraEpicGroup;
  String get jiraNoEpic;
  String get jiraPersonAsList;
  String get settingsJiraGroup;
  String get settingsJiraNotify;
  String get settingsJiraInterval;
  String settingsJiraMinutes(int n);
  String get settingsJiraHint;
  String get restoreTabs;
  String get restoreHint;
  String get confirmExit;
  String get confirmHint;
  String get confirmTabStop;
  String get confirmTabStopHint;
  String get appearance;
  String get settingsSearch;
  String get terminalSettings;
  String get lineSpacing;
  String get terminalTransparency;
  String get terminalScrollback;
  String get terminalArtOff;
  String get spacingTight;
  String get spacingNormal;
  String get spacingWide;
  String get resetDefaults;
  String get undoSettings;
  String get backgroundArt;
  String get performance;
  String get modeEco;
  String get modeBalanced;
  String get modeSmooth;
  String get hiddenTabs;
  String performanceHint(int keep, int seconds, {required bool slowOutput});
  String get agentDefault;
  String get agentHint;
  String get terminalExample;
  String get terminalSamplePassed;
  String get terminalSampleHint;
  String get terminalSampleNotice;
  String get settingsAbout;
  String get settingsTestNotice;
  String get settingsGeneralDesc;
  String get settingsNotifyDesc;
  String get settingsAccountsDesc;
  String get settingsGroupAppearance;
  String get settingsUpdate;
  String get settingsUpdateDesc;
  String get codexReviewTitle;
  String get codexReviewDefault;
  String get codexReviewInherit;
  String get codexReviewCli;
  String get codexReviewUser;
  String get codexReviewAuto;
  String get codexReviewHint;
  String get codexUpdateTitle;
  String get codexUpdateHint;
  String get codexUpdating;
  String codexUpdateWaiting(String current, String latest);
  String codexUpdateCurrent(String version);
  String codexUpdateDone(String version);
  String get codexUpdateUnsupported;
  String get codexUpdateFailed;
  String get codexReviewScope;
  String get claudePermTitle;
  String get claudePermCli;
  String get claudePermEdits;
  String get claudePermAuto;
  String get claudePermBypass;
  String get claudePermHint;
  String get leaderApprovalTitle;
  String get leaderApprovalHint;
  String get settingsClaudeDesc;
  String settingsVersionFooter(String version);
  String get settingsDeveloper;
  String get settingsDeveloperDesc;
  String get settingsGroupDiag;
  String get diagHint;

  /// 개발자 칸: 알림 말풍선 시험 (#273). 가짜 알림 세 개를 넣는다.
  String get diagNoticeTest;
  String get diagNoticeTestHint;
  String get diagNoticeTestSend;

  /// 개발자 칸: 펫·로딩 고리·"N초"가 듣는 박자 끄기 (비교 측정).
  String get diagBeat;
  String get diagLaunchTiming;
  String get diagLaunchTimingHint;
  String get diagBeatHint;
  String get diagTraceLocked;
  String get diagEventManual;
  String get diagEventIme;
  String get diagEventScreen;
  String get diagEventInput;
  String get diagEventMissing;
  String get diagEventStall;
  String get diagEventRender;
  String get diagEventCpu;
  String get diagEventMemory;
  String get diagEventSession;
  String get diagEventReconnect;
  String get diagEventReset;
  String get diagEventDuplicate;
  String get diagEventDiverged;
  String get diagEventDropped;
  String get diagEventJump;
  String get diagEventMismatch;
  String get diagEventBounce;
  String get diagEventFramework;
  String get diagEventAsyncError;
  String get diagEventApi;
  String get diagEventSlowApi;
  String get diagEventRestart;
  String get diagEventGap;
  String get diagEventQueue;
  String get diagEventFocus;
  String get diagEventResize;
  String get diagEventLaunch;
  String get diagSessions;
  String get diagSessionHelp;
  String get diagWaitFailed;
  String get diagStopRequested;
  String get diagConversation;
  String get diagExitCode;
  String get diagDetails;
  String get diagEventExit;
  String get diagEventOutput;
  String get diagReplay;
  String get diagDetail;
  String get diagDaily;
  String get diagUnknown;
  String get diagDetailRate;
  String get diagDailyRate;
  String get diagReplayHelp;
  String get diagModeHelp;
  String get diagShortcut;
  String get diagWaiting;
  String get diagAppCpu;
  String get diagAppMem;
  String get diagGpu;
  String get diagServerCpu;
  String get diagTreeCpu;
  String get diagTreeMem;
  String get diagUnits;
  String diagSlow(Object a, Object b, Object c, Object d);
  String diagInput(Object a, Object b, Object c);
  String get diagMark;
  String diagMarkHint(Object a);
  String diagSaved(Object a);
  String get diagSaveFail;
  String get diagNotice;
  String get diagSaving;
  String get diagExport;
  String get diagOpen;
  String diagOpenFail(Object a);
  String get diagCpuDelta;
  String get diagMemoryDelta;
  String get diagFrameDelta;
  String get diagEchoDelta;
  String get diagStallDelta;
  String diagPrevious(Object a, Object b);
  String diagSessionSummary(Object a, Object b, Object c);
  String diagEchoSummary(Object a, Object b, Object c, Object d);
  String diagAvgCpu(Object a);
  String get diagNoGpu;
  String diagOmitted(Object a, Object b);
  String diagMarker(Object a, Object b, Object c);
  String get diagStallHint;
  String get diagResizeHint;
  String get diagEchoHint;
  String get diagReportHint;
  String get diagStart;
  String get diagStop;
  String get diagSummaryTitle;
  String get diagCopy;

  /// 개발자 칸: 다음 진단 기록에 터미널 출력도 파일로 남김 (DESIGN.md 7장 10).
  String get diagTrace;
  String get diagTraceHint;
  String get diagOpenFolder;
  String get diagDelete;
  String get diagDeletePrompt;
  String get diagDeleteFailed;
  String get settingsGroupNotify;
  // 앱 안 업데이트 (DESIGN.md M6.6)
  String get updateCurrent;
  String get updateAuto;
  String get updateAutoHint;
  String get updateNotChecked;
  String get updateChecking;
  String get updateLatest;
  String updateAvailable(String tag);
  String get updateFailed;
  String get updateCheckNow;
  String get setupTitle;
  String get setupPath;
  String get setupDesktop;
  String get setupLaunch;
  String get setupInstall;
  String get setupHint;
  String get setupTools;
  String get setupLater;
  String get setupBoard;
  String get setupNote;
  String get updateVerified;
  String get updateChanges;
  String get updateInstall;
  String get updateNotInstallable;
  String get updateMacHint;
  String updatePill(String tag);
  String get updateConfirmTitle;
  String updateConfirmBody(String tag);
  String updateSessionsEnd(int n);
  // 준비와 적용 나누기 (DESIGN.md M6.8)
  String updateReady(String tag);
  String get updateReadyZip;
  String get updateApply;
  // 업데이트 준비·zip 설치·지난 결과 (DESIGN.md M6.8)
  String updateDownloading(int percent);
  String get updatePreparing;
  String updateInstallFailed(String reason);
  String get updateFailDownload;
  String get updateFailChecksum;
  String get updateFailSignature;
  String get updateFailUnsigned;
  String get updateFailArchive;
  String get updateFailVersion;
  String get updateFailOlder;
  String get updateFailFiles;
  String get updateFailLaunch;
  String get updateFailStop;
  String get settingsSaveFailed;
  String get updateFailSwap;
  String get updateFailZipHint;
  String get updateZipTitle;
  String get updateZipHint;
  String get updateZipPick;
  String get whatsNewTitle;
  String get whatsNewSeeAll;
  String get whatsNewOk;
  String get whatsNewClose;
  String get whatsNewNow;
  String get whatsNewOlder;
  String whatsNewMore(int n);
  String whatsNewFixes(int n);
  String whatsNewFeatures(int n);
  String get updateZipFilter;
  String updateZipConfirmBody(String name);
  String updateDone(String tag);
  String get updateNotFinished;
  String get updateNotFinishedInUse;
  String get updateNotFinishedOther;
  String get updateNotFinishedSwap;
  String updateNotFinishedHolders(String names);
  // 사이드바
  // 보드
  String get boardAllTitle;
  String get groupWorking;
  String get groupReady;
  String get groupDone;
  String get filterAll;
  String get filterWaiting;
  String get viewCards;
  String get viewList;
  String get copyCommand;
  String get copied;
  // 크게 보기 아래 정보 줄
  // 시간 (초·분·시간·일, 버림)
  /// 카드 아래 줄: "3분 전".
  String ago(Duration d);

  /// 작업 중 카드: "12분째".
  String elapsedFor(Duration d);

  /// 사용자를 기다린 시간: "방금", "3분", "1시간 5분", "2일".
  String waitFor(Duration d);

  // 2026-12-01 UX 다듬기
  String get codeExpand;
  String get codeCollapse;
  String afterAnswerNext(String name);
  String afterAnswerBack(String name);
  String get hooksSidebarMissing;
  String get hooksSidebarOutdated;
  String get projectsPastConversationMenu;
  String get unseenDone;

  /// 세션 목록 줄의 안 본 완료 칩. 짧게.
  String get unseenChip;

  /// 시작했지만 아직 열어 보지 않은 세션: 툴팁과 세션 목록 칩.
  String get unseenNew;
  String get unseenNewChip;

  /// 탭 자리: 서버가 세션을 띄우는 중.
  String get tabStarting;

  /// 차례 기록 칩·창 (DESIGN.md 4.10). 테스트 결과는 한 단어.
  String get turnTestPass;
  String get turnTestFail;
  String get turnTestRan;
  String get turnTestNone;
  String turnChipTip(String? test, int files);
  String get clearFinished;
  String treeEnded(int n);

  /// 상태 배지 라벨.
  String status(Status s);
}

/// 시간 단위 하나로 줄인다 (초·분·시간·일, 버림). 음수는 0초.
(int, TimeUnit) timeUnitOf(Duration d) {
  final s = d.inSeconds < 0 ? 0 : d.inSeconds;
  if (s < 60) return (s, TimeUnit.second);
  if (s < 3600) return (s ~/ 60, TimeUnit.minute);
  if (s < 86400) return (s ~/ 3600, TimeUnit.hour);
  return (s ~/ 86400, TimeUnit.day);
}

enum TimeUnit { second, minute, hour, day }

/// 대기 시간의 (시간, 분). 1분 미만(음수 포함)이면 null.
(int, int)? waitParts(Duration d) => d.inMinutes < 1 ? null : (d.inHours, d.inMinutes % 60);
