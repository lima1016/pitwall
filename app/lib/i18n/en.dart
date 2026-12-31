// 영어 화면 문구. 키는 ko.dart와 같다(`Strings`를 구현).
// 예전 웹 en.ts에 같은 뜻의 키가 있던 것은 그 말을 그대로 쓴다(웹은 2026-12-02 지움).

import '../api/accounts_types.dart';
import '../api/maintenance.dart';
import '../api/project_types.dart' show CleanBlock;
import '../api/ship_types.dart' show ShipOperation;
import '../api/team_types.dart' show DeliveryState;
import '../api/types.dart';
import '../platform.dart';
import 'ko.dart';
import 'strings.dart';

/// 영어 사전.
const en = EnStrings();

/// 개수에 따라 단수/복수 문구를 고른다.
String _plural(int n, String one, String many) => n == 1 ? one : many;

class EnStrings extends Strings {
  const EnStrings();
  @override
  String get diagEventManual => 'Manual mark';
  @override
  String get diagEventIme => 'IME';
  @override
  String get diagEventScreen => 'Display issue';
  @override
  String get diagEventInput => 'Input latency';
  @override
  String get diagEventMissing => 'No output';
  @override
  String get diagEventStall => 'UI stall';
  @override
  String get diagEventRender => 'Slow frame';
  @override
  String get diagEventCpu => 'CPU load';
  @override
  String get diagEventMemory => 'Memory growth';
  @override
  String get diagEventSession => 'Session error';
  @override
  String get diagEventReconnect => 'Reconnect';
  @override
  String get diagEventReset => 'Terminal reset';
  @override
  String get diagEventDuplicate => 'Possible duplicate';
  @override
  String get diagEventDiverged => 'IME mismatch';
  @override
  String get diagEventDropped => 'Input disconnected';
  @override
  String get diagEventJump => 'Cursor jump';
  @override
  String get diagEventMismatch => 'Size mismatch';
  @override
  String get diagEventBounce => 'Size bounce';
  @override
  String get diagEventFramework => 'Flutter error';
  @override
  String get diagEventAsyncError => 'Async error';
  @override
  String get diagEventApi => 'Request failed';
  @override
  String get diagEventSlowApi => 'Slow request';
  @override
  String get diagEventRestart => 'Server changed';
  @override
  String get diagEventGap => 'Sample gap';
  @override
  @override
  String get diagEventQueue => 'Input queue full';
  @override
  String get diagEventFocus => 'Focus changed';
  @override
  String get diagEventResize => 'Window resized';
  @override
  String get diagEventLaunch => 'Session started';
  @override
  String get diagSessions => 'Session diagnostics';
  @override
  String get diagSessionHelp => 'Tracks status changes in launched sessions. Marks 30 seconds before and up to 15 seconds after a failure.';
  @override
  String get diagWaitFailed => 'Could not verify exit';
  @override
  String get diagStopRequested => 'Stop requested';
  @override
  String get diagConversation => 'Conversation end signal';
  @override
  String get diagExitCode => 'Exit code';
  @override
  String get diagDetails => 'Performance details';
  @override
  String get diagEventExit => 'Session ended';
  @override
  String get diagEventOutput => 'Slow output frame';
  @override
  String get diagReplay => 'Replay';
  @override
  String get diagDetail => 'Detailed';
  @override
  String get diagDaily => 'Daily';
  @override
  String get diagUnknown => 'Unavailable';
  @override
  String get diagDetailRate => 'Detailed · 1s';
  @override
  String get diagDailyRate => 'Daily · 5s';
  @override
  String get diagReplayHelp => 'Replay · 1s · Saves raw output separately when stopped.';
  @override
  String get diagModeHelp => 'Use daily for long runs or detailed to reproduce an issue. Turn on terminal output below for replay.';
  @override
  String get diagShortcut => 'Click Mark issue in the top bar to capture 30 seconds before and 15 seconds after. In narrow windows, click the flag.';
  @override
  String get diagWaiting => 'Waiting for the second sample. Unavailable metrics are omitted.';
  @override
  String get diagAppCpu => 'App CPU';
  @override
  String get diagAppMem => 'App memory';
  @override
  String get diagGpu => 'App GPU';
  @override
  String get diagServerCpu => 'Server CPU';
  @override
  String get diagTreeCpu => 'Child CPU';
  @override
  String get diagTreeMem => 'Child memory';
  @override
  String get diagUnits => 'Last 30s · busiest GPU engine · private memory';
  @override
  String diagSlow(Object a, Object b, Object c, Object d) => 'Slow frames $a/$b · stalls $c · longest wait for output $d ms';
  @override
  String diagInput(Object a, Object b, Object c) => 'IME conflicts $a · size mismatches $b · reconnects $c';
  @override
  String get diagMark => 'Mark issue';
  @override
  String diagMarkHint(Object a) =>
      '${isMac ? 'Control + Option' : 'Ctrl + Alt'} + F12 · $a marks · keep recording for 15s after marking.';
  @override
  String diagSaved(Object a) => 'Saved · $a';
  @override
  String get diagSaveFail => 'Check folder permissions and free space.';
  @override
  String get diagNotice => 'The ZIP excludes terminal contents. Comparison metrics are saved alongside it.';
  @override
  String get diagSaving => 'Saving';
  @override
  String get diagExport => 'Export ZIP';
  @override
  String get diagOpen => 'Open folder';
  @override
  String diagOpenFail(Object a) => 'Cannot open folder $a';
  @override
  String get diagCpuDelta => 'App CPU (pp)';
  @override
  String get diagMemoryDelta => 'Peak memory (MB)';
  @override
  String get diagFrameDelta => 'Slow frames (pp)';
  @override
  String get diagEchoDelta => 'First output p95 (ms)';
  @override
  String get diagStallDelta => 'Longest stall (ms)';
  @override
  String diagPrevious(Object a, Object b) => 'Previous export $a → $b · Workload and duration may differ.';
  @override
  String diagSessionSummary(Object a, Object b, Object c) => 'Duration $a · marks $b · events $c';
  @override
  String diagEchoSummary(Object a, Object b, Object c, Object d) => 'First output $a times · maximum $b ms · over 2s $c · next frame up to $d ms';
  @override
  String diagAvgCpu(Object a) => 'Average app CPU $a%';
  @override
  String get diagNoGpu => 'GPU unavailable';
  @override
  String diagOmitted(Object a, Object b) => 'Older samples and events omitted $a · marks omitted $b';
  @override
  String diagMarker(Object a, Object b, Object c) => '$a  $b · samples $c';
  @override
  String get diagStallHint => 'Check app CPU and UI work during the stall.';
  @override
  String get diagResizeHint => 'Check for overlapping resize and terminal reset events.';
  @override
  String get diagEchoHint => 'First output can include unrelated activity and does not confirm that input was applied.';
  @override
  String get diagReportHint => 'Times are relative to the recording start. Missing metrics use -1. GPU shows the busiest app engine. Each group starts at a direct child of the server and may differ from a session.';

  @override
  final connConnecting = 'Connecting…';
  @override
  final connReconnecting = 'Disconnected. Reconnecting…';
  @override
  final connDown = 'No server';

  @override
  final serverDownTitle = 'The server is not running';
  @override
  final serverDownHint = 'Run pitwall in a terminal, then try again.';
  @override
  final retry = 'Try again';
  @override
  final reasonNoRuntime = 'runtime.json was not found.';
  @override
  final reasonBadRuntime = 'Could not read runtime.json.';
  @override
  final reasonUnreachable = 'Could not reach the server.';
  @override
  final reasonUnauthorized = 'The server refused the connection (authentication failed).';

  @override
  final projectsTitle = 'Projects';
  @override
  final projectsAll = 'All sessions';
  @override
  final projectsUnclassified = 'Unclassified';

  @override
  final boardEmptyTitle = 'No sessions yet';
  @override
  final boardEmpty =
      'Start a new session from pitwall. Once Claude Code is connected, sessions started in any terminal show up here too.';
  @override
  final boardEmptyFilteredTitle = 'Nothing in this project yet';
  @override
  final boardEmptyFiltered = 'This project has no sessions.';

  @override
  final cardPermission = 'Wants to run';
  @override
  final cardNoBranch = 'no branch';
  @override
  final prCiPending = 'CI running';
  @override
  final prCiPass = 'CI passed';
  @override
  String prCiFail(int n) => n > 0 ? 'CI failed $n' : 'CI failed';
  @override
  final prMerged = 'merged';
  @override
  final prClosed = 'closed';
  @override
  final prRefresh = 'Check again';

  @override
  final focusNewTab = 'New session (start now in the main folder)';
  @override
  final detailWorkspace = 'Workspace';
  @override
  final detailBranch = 'Branch';

  // 크게 보기
  @override
  final focusDisconnected = 'Disconnected from pitwall. Terminal input is paused until it reconnects.';
  @override
  final focusFinished = 'The session has ended. This is its last screen.';
  @override
  final focusInputLost = "Input isn't reaching this session. End it and start fresh.";
  @override
  final focusRestart = 'Start fresh';
  @override
  final answerInTerminal = 'Open the session and answer in its terminal.';

  // 크게 보기 이동과 제자리 분할
  @override
  final moveToSplit = 'Move to split';
  @override
  final splitRight = 'Right';
  @override
  final splitLeft = 'Left';
  @override
  final splitDown = 'Down';
  @override
  final splitUp = 'Up';
  @override
  final paneNewWorktree = 'New session';

  // 권한 응답 (웹 permission.*)
  @override
  final permAllow = 'Allow';
  @override
  final permDeny = 'Deny';
  @override
  final permDenyReason = 'Reason for Claude (optional)';
  @override
  final permDenyPlaceholder = 'e.g. use npm ci instead';
  @override
  final permDenySubmit = 'Send deny';
  @override
  final permCancel = 'Cancel';
  @override
  final permSending = 'Sending…';
  @override
  final permGone = 'Already handled. If it is still asking, answer in the terminal.';
  @override
  String permFailed(String m) => 'Could not send the answer: $m';

  // 세션 중지·지우기 (웹 session.*)
  @override
  final sessionStop = 'Stop session';
  @override
  final sessionStopping = 'Stopping…';
  @override
  String stopConfirm(String name) => 'Stop "$name" and remove its card?';
  @override
  final stopConfirmButton = 'Stop';
  @override
  final dontAskAgain = "Don't ask again";
  @override
  String stopFailed(String m) => 'Could not stop the session: $m';
  @override
  final sessionDismiss = 'Remove from board';
  @override
  final tabClose = 'Close tab';
  @override
  final tabCloseDismiss = 'Close and remove from board';
  @override
  final tabCopyPath = 'Copy working folder path';
  @override
  final tabRename = 'Rename';
  @override
  final tabRenameSave = 'Save';
  @override
  final tabRenameTooLong = 'Up to 40 characters';
  @override
  String renameFailed(String m) => 'Could not rename the session: $m';
  @override
  final groupNew = 'New group';
  @override
  final groupNewEllipsis = 'New group…';
  @override
  final groupMoveTo = 'Move to group';
  @override
  final groupOut = 'Remove from group';
  @override
  final groupUngroup = 'Ungroup';
  @override
  String groupFailed(String m) => 'Could not change the group: $m';
  @override
  final teamNew = 'New team';
  @override
  final teamName = 'Team name';
  @override
  final teamCreate = 'Create';
  @override
  final teamAddMember = 'Member';
  @override
  final teamDelete = 'Delete team';
  @override
  String teamDeleteConfirm(String name, List<String> ended) => ended.isEmpty
      ? 'Delete team "$name".'
      : 'Delete team "$name" and end sessions for ${ended.join(', ')}.';
  @override
  final teamLeave = 'Remove from team';
  @override
  final teamNameInvalid = '1–40 characters';
  @override
  final teamNameDuplicate = 'A team with this name exists';
  @override
  final teamTooMany = 'Up to 20 teams per project';
  @override
  final teamInOther = 'Already in another team';
  @override
  final teamEnded = 'Session has ended';
  @override
  final teamNotIn = 'Not in this team';
  @override
  final teamJoinFailed = 'Session started but could not join the team';
  @override
  String teamFailed(String m) => 'Could not change the team: $m';
  @override
  final teamBackToChannel = 'Channel';
  @override
  final teamMe = 'You';
  @override
  final teamSend = 'Send';
  @override
  String get teamSeparate => 'New worktree for each member';
  @override
  String get teamLeaderSwitch => 'Add a leader';
  @override
  String get teamLeaderName => 'Leader';
  @override
  String teamPlanTasks(int n) => n == 1 ? '1 task' : '$n tasks';
  @override
  String teamPlanNewMembers(int n) => n == 1 ? '1 new member' : '$n new members';
  @override
  String get teamPlanNew => 'new';
  @override
  String get teamPlanStart => 'Start';
  @override
  String get teamPlanCancel => 'Cancel';
  @override
  String get teamPlanHint => 'Changes below';
  @override
  String get teamPlanStarted => 'Started';
  @override
  String get teamNoPlan => 'No plan';
  @override
  String teamTaskNo(int n) => 'Task $n';
  @override
  String get teamAskOther => 'Other answer';
  @override
  String get teamTasks => 'Tasks';
  @override
  String get teamTasksEmpty => 'Shows here once started';
  @override
  String get teamTaskDone => 'Done';
  @override
  String get teamTaskRunning => 'Working';
  @override
  String get teamTaskAsking => 'Needs answer';
  @override
  String get teamTaskFailed => 'Failed';
  @override
  String get teamPausedReason => 'Message limit exceeded';
  @override
  String get routeAll => 'Everyone';
  @override
  String get routeNote => 'Channel only';
  @override
  String get routeChoose => 'Recipients';
  @override
  String get routeAuto => 'Auto by mention';
  @override
  String get routeFixed => 'Fixed target';
  @override
  String get routeInvalid => 'Check recipients';
  @override
  String get routeHelp => 'Fix the mention or choose recipients';
  @override
  String get routePlaceholder => 'Write a message or mention a teammate with @';
  @override
  String get routeKeys => 'Enter to send    Shift + Enter for a new line';
  @override
  String get teamFind => 'Search messages';
  @override
  String get teamRetry => 'Could not load messages. Retry';
  @override
  String get teamRoster => 'Team status';
  @override
  String get teamConflict => 'Editing the same file';
  @override
  String get teamQueue => 'Delivery queue';
  @override
  String get teamEmptyQueue => 'No queued messages';
  @override
  String get teamSaveTemplate => 'Save team template';
  @override
  String get teamRestoreTemplate => 'Use saved team';
  @override
  String get teamSaveInfo => 'Save names, roles and avatars locally. Replaces a template with the same name.';
  @override
  String get teamSaved => 'Team template saved';
  @override
  String get teamRoleEdit => 'Edit role';
  @override
  String get teamInline => 'Open terminal here';
  @override
  String teamWaitingCount(int count) => 'Queued: $count';
  @override
  String get teamRestoreInfo => 'Starts new sessions without previous conversations.';
  @override
  String get teamNext => 'Changes are shared with the next instruction.';
  @override
  String get teamSource => 'Original instruction';
  @override
  String get teamNeeds => 'Needs attention';
  @override
  String get teamSaveFailed => 'Could not save template';
  @override
  String get teamQueueFail => 'Queue changed or could not be loaded.';
  @override
  String get teamNoHits => 'No matches';
  @override
  String get teamTemplateDelete => 'Delete saved team';
  @override
  String get teamUnsent => 'Check input';
  @override
  String teamDelivery(DeliveryState s) => switch (s) {
    DeliveryState.pasted => 'Not submitted',
    DeliveryState.cancelled => 'Cancelled',
    DeliveryState.delivered => 'Submitted',
    DeliveryState.queued => 'queued',
    DeliveryState.held => 'held',
    DeliveryState.dropped => 'not delivered',
    DeliveryState.unknown => '',
  };
  @override
  String teamClock(DateTime t) =>
      '${(t.hour + 11) % 12 + 1}:${t.minute.toString().padLeft(2, '0')} ${t.hour < 12 ? 'AM' : 'PM'}';
  @override
  String teamJoined(String name) => '$name joined';
  @override
  String teamLeft(String name) => '$name left';
  @override
  final teamPlanNewLabel = 'New';
  @override
  final teamPlanAdd = 'Member';
  @override
  final teamPlanAddName = 'Name';
  @override
  final teamPlanAddDuty = 'Duty (optional)';
  @override
  final teamPlanAddOk = 'Add';
  @override
  final teamPlanReplan = 'Replan';
  @override
  final teamPlanReplanHint = 'The leader replans for these members';
  @override
  String teamReplanText(List<String> removed, List<String> added) {
    final parts = [
      if (removed.isNotEmpty) 'remove ${removed.join(', ')}',
      if (added.isNotEmpty) 'add ${added.join(', ')}',
    ];
    return 'Member change: ${parts.join(', ')}. Replan with these members.';
  }
  @override
  final teamStampLeft = 'left';
  @override
  final teamStampEnded = 'ended';
  @override
  String teamMemberEnded(String name) => '$name ended';
  @override
  final teamIdle = 'idle';
  @override
  String teamEditing(String file) => 'editing $file…';
  @override
  String teamReading(String file) => 'reading $file…';
  @override
  final teamRunning = 'running a command…';
  @override
  final teamSearching = 'searching…';
  @override
  final teamWorkingNow = 'working…';
  @override
  final teamMemberTitle = 'Add member';
  @override
  final teamMemberRole = 'Role';
  @override
  final teamMemberName = 'Name';
  @override
  final teamMemberDuty = 'Job';
  @override
  final teamMemberFace = 'Avatar';
  @override
  final teamMemberAdd = 'Add';
  @override
  final teamRoleCustom = 'Custom';
  @override
  final teamRoles = const [
    ('frontend', 'Change only screens and buttons. Do not touch server code.'),
    ('backend', 'Change only the server and API. Do not touch UI code.'),
    ('reviewer', 'Read code without changing it. Report bugs and missing tests.'),
    ('tester', 'Write and run tests. Tell the member in charge why a test fails.'),
  ];
  @override
  final teamMemberNameInvalid = '1 to 40 characters, no comma, not "all"';
  @override
  final teamMemberNameDuplicate = 'A member already has this name';
  @override
  final teamMemberDutyTooLong = 'Job is limited to 500 characters';
  @override
  final teamExpand = 'Show more';
  @override
  final teamCollapse = 'Collapse';
  @override
  final teamPaused = 'Paused';
  @override
  final teamResume = 'Resume';
  @override
  String teamPausedNotice(String name) => '$name paused';
  @override
  final teamAsking = 'asking';
  @override
  final teamAnswerInTerminal = 'Answer in terminal';
  @override
  final teamSendInvalid = 'Cannot send';
  @override
  String teamSendFailed(String m) => 'Not sent: $m';
  @override
  String teamResumeFailed(String m) => 'Could not resume: $m';
  @override
  String teamTooLong(int bytes) => '$bytes / 8192 bytes';
  @override
  final rpNewWorktree = 'New session';
  @override
  final rpStartHere = 'Start here';
  @override
  final rpNow = 'Now';
  @override
  final rpActive = 'Active';
  @override
  final rpNoSession = 'No session';
  @override
  String get rpOpenExplorer => isMac ? 'Open in Finder' : 'Open in Explorer';
  @override
  String rpExplorerFailed(String e) => "Couldn't open ${isMac ? 'Finder' : 'Explorer'}: $e";
  @override
  final rpCollapse = 'Collapse panel';
  @override
  final rpExpand = 'Expand panel';
  @override
  final rpUnclassified = 'Worktrees are shown only for sessions in a registered project.';
  @override
  String rpLoadFailed(String m) => 'Could not read worktrees: $m';
  @override
  final rpTabFiles = 'Files';
  @override
  final rpTabHistory = 'History';
  @override
  final historyScopeWorktree = 'This worktree';
  @override
  final historyScopeProject = 'Project';
  @override
  final historyScopeAll = 'All';
  @override
  final historySearchHint = 'Search title, prompt, branch';
  @override
  final historyEmpty = 'No history';
  @override
  String historyLoadFailed(String m) => "Couldn't read history: $m";
  @override
  final historyCopyId = 'Copy ID';
  @override
  final historyCopyCommand = 'Copy command';
  @override
  final historyFolderGone = 'Folder not found';
  @override
  String filesCurrent(String name) => '$name · worktree of this tab';
  @override
  final filesNotWorktree = "This session's working folder is not a worktree of this project.";
  @override
  final diffLoadFailed = 'Could not read the changes.';
  @override
  String filesLoadFailed(String m) => 'Could not read the file list: $m';
  @override
  final filesTruncated = 'Too many files: only the first 20,000 are shown.';
  @override
  final filesEmpty = 'No files.';
  @override
  final filesSearchHint = 'Search file names';
  @override
  final filesSearchClear = 'Clear search (Esc)';
  @override
  final filesNoMatch = 'No matching files.';
  @override
  final fileMention = '@ Insert into session';
  @override
  final fileMentionWaiting = 'Not inserted while the session is waiting for an answer';
  @override
  final fileMentionStarting = 'Not inserted while Claude is starting up';
  @override
  final fileMentionSpace =
      'Paths with spaces are not inserted: the official docs do not describe an @ form for them. Use [Copy path]';
  @override
  final fileCopyPath = 'Copy path';
  @override
  final fileSkippedBinary = 'Binary file: not shown.';
  @override
  final fileSkippedTooLarge = 'Larger than 1 MiB: not shown.';
  @override
  final filesChangedOnly = 'Changed only';
  @override
  String diffVsBase(String base) => 'vs $base';
  @override
  final diffUncommitted = 'Uncommitted only';
  @override
  final diffCompareWith = 'Compare with';
  @override
  final diffAuto = 'auto';
  @override
  final shipStepCommit = 'Commit';
  @override
  final shipStepPush = 'Push';
  @override
  final shipStepPr = 'PR';
  @override
  final shipStepCi = 'CI';
  @override
  final shipUncommitted = 'Uncommitted';
  @override
  final shipCommitted = 'Committed';
  @override
  final shipConflicts = 'Conflicts';
  @override
  final shipNewFile = 'new';
  @override
  final shipMessageHint = 'Commit message';
  @override
  String shipFiles(int n) => n == 1 ? '1 file' : '$n files';
  @override
  final shipCommit = 'Commit';
  @override
  final shipCommitAndPush = 'Commit and push';
  @override
  final shipPush = 'Push';
  @override
  String shipPushAsk(String target) => 'Push to $target?';
  @override
  final shipCancel = 'Cancel';
  @override
  final shipPrTitle = 'Title';
  @override
  String shipPrBase(String base) => 'into $base';
  @override
  final shipDraft = 'Draft';
  @override
  final shipCreatePr = 'Create PR';
  @override
  final shipCreateMr = 'Create MR';
  @override
  final shipCiPending = 'CI running';
  @override
  final shipCiPass = 'CI passed';
  @override
  String shipCiFail(int n) => n > 0 ? 'CI failed $n' : 'CI failed';
  @override
  final shipHandOff = 'Hand to session';
  @override
  String shipInProgress(ShipOperation? op, int conflicts) =>
      '${_op(op)} in progress${conflicts > 0 ? ' · $conflicts conflicts' : ''}';
  @override
  String shipBehind(int behind) =>
      behind > 0 ? 'Push rejected: $behind new commits on the remote' : 'Push rejected: the remote is ahead';
  @override
  String shipFailed(String action, String? code, String? detail) {
    final what = switch (action) {
      'commit' => 'Commit failed',
      'push' => 'Push failed',
      _ => 'PR not created',
    };
    final why = switch (code) {
      'not_changed' => 'files changed, reload',
      'in_progress' => 'merge in progress',
      'nothing' => 'nothing to commit',
      'busy' => 'another git command is running',
      'detached' => 'no branch',
      'no_remote' => 'no remote',
      'auth' => 'authentication failed',
      'network' => 'cannot reach the remote',
      'no_gh' => 'gh is not installed',
      'not_github' => 'not a GitHub repository',
      'exists' => 'a PR already exists',
      'not_pushed' => 'push first',
      _ => detail?.split('\n').lastWhere((l) => l.trim().isNotEmpty, orElse: () => '') ?? '',
    };
    return why.isEmpty ? what : '$what: $why';
  }

  @override
  String shipHandOffConflict(ShipOperation? op, List<String> files) => [
    'The ${_op(op).toLowerCase()} stopped with conflicts. Please resolve them and continue.',
    for (final f in files) '- $f',
  ].join('\n');
  @override
  String shipHandOffBehind(String target) =>
      'The push was rejected: $target has commits this branch does not. Please bring them in and tell me (no force push).';

  String _op(ShipOperation? op) => switch (op) {
    ShipOperation.rebase => 'Rebase',
    ShipOperation.cherryPick => 'Cherry-pick',
    ShipOperation.revert => 'Revert',
    _ => 'Merge',
  };
  @override
  String includeSkipped(int n) => "Couldn't copy $n .worktreeinclude ${n == 1 ? 'item' : 'items'}";
  @override
  final reviewHeader = 'Please address these review comments.';
  @override
  final reviewDeletedMark = '(deleted line)';
  @override
  final reviewSend = 'Send to session';
  @override
  final reviewClearAll = 'Clear all';
  @override
  final reviewClose = 'Back to terminal';
  @override
  final reviewAddComment = 'Comment';
  @override
  final reviewCancel = 'Cancel';
  @override
  final reviewEdit = 'Edit';
  @override
  final reviewDelete = 'Delete';
  @override
  final reviewStale = 'Changed';
  @override
  final reviewTyping = 'Text in the input line';
  @override
  final reviewFinishEdit = 'Save or cancel the comment first';
  @override
  final reviewWaiting = 'Waiting for an answer';
  @override
  final reviewStarting = 'Starting';
  @override
  final reviewNoSession = 'No session to send to';
  @override
  final reviewChooseTarget = 'Select a session again';
  @override
  final reviewSendFailed = 'Could not confirm delivery. Check the terminal.';
  @override
  final reviewBinary = 'Binary file';
  @override
  final reviewTooLarge = 'Too large to show';
  @override
  final reviewSendTo = 'Send to';
  @override
  final reviewFiles = 'Reviewing';
  @override
  String reviewCount(int n, int files) => '$n comments · $files files';
  @override
  String reviewTooLong(int n) => 'Too long ($n/8192)';
  @override
  String reviewLine(String range) => 'line $range';
  @override
  final fileChanged = 'Changed';
  @override
  final fileImageTooLarge = 'Larger than 10 MiB: not shown.';
  @override
  final fileViewRendered = 'Preview';
  @override
  final fileViewSource = 'Source';
  @override
  String fileLoadFailed(String m) => 'Could not read the file: $m';
  @override
  final rpCleanup = 'Clean up worktree';
  @override
  final rpSessionOpen = 'Open';
  @override
  final rpSessionDelete = 'Delete session';
  @override
  String rpCleanupIgnored(List<String> files) => 'Files git ignores will be deleted too.\n\n${files.join('\n')}';
  @override
  String rpCleanupLinks(List<String> links) => 'Only the links are removed. The folders they point to are kept.\n\n${links.join('\n')}';
  @override
  String rpCleanupConfirm(String path) =>
      'Delete the folder $path (git worktree remove). A merged branch is deleted too; an unmerged branch is kept.';
  @override
  String rpCleanupConfirmMerged(String path, String branch) => 'Delete the folder $path and the $branch branch.';
  @override
  String rpCleanupConfirmFolder(String path) => 'Delete the folder $path.';
  @override
  String rpDeleteBranchToo(String branch) => 'Also delete the $branch branch';
  @override
  String rpUnmergedLost(int? n) => switch (n) {
    null => 'Unmerged commits will be lost.',
    1 => '1 unmerged commit will be lost.',
    _ => '$n unmerged commits will be lost.',
  };
  @override
  final rpForceDelete = 'Force delete';
  @override
  String rpCleanupChanges(List<String> lines) => 'Uncommitted changes will be lost.\n\n${lines.join('\n')}';
  @override
  String rpCleaned(String branch) => 'Removed the worktree and the $branch branch.';
  @override
  String rpCleanedKeptBranch(String branch) =>
      'Removed the worktree. $branch is not merged yet, so the branch was kept.';
  @override
  String rpOpFailed(String m) => 'Could not do that: $m';
  @override
  final rpCleanable = 'Safe to clean';
  @override
  final rpCleanableTip = 'Merged or no new commits, no changed files, and no running session. Nothing is lost.';
  @override
  final rpArchived = 'Archived';
  @override
  final rpArchivedTip = 'Branches whose worktree was removed before merging. Restoring recreates it in the same place.';
  @override
  final rpRestore = 'Restore';
  @override
  String rpRestored(String branch) => 'Restored $branch';
  @override
  final rpNothingToClean = 'Nothing to clean';
  @override
  String rpBlocked(CleanBlock why) => switch (why) {
    CleanBlock.session => 'Session running',
    CleanBlock.locked => 'Locked',
    CleanBlock.base => 'Base branch',
    CleanBlock.detached => 'No branch',
    CleanBlock.notMerged => 'Unmerged commits',
    CleanBlock.missing => 'Folder missing',
    CleanBlock.noCommits => 'No commits',
    CleanBlock.changes => 'Uncommitted changes',
    CleanBlock.link => 'Contains a link',
    CleanBlock.ignored => 'Has ignored files',
  };
  @override
  final rpCleanupAll = 'Clean up all';
  @override
  final rpNoWorktrees = 'No worktrees yet.';
  @override
  final rpNotGit = 'Not a git repository';
  @override
  String rpCleanableCount(int n) => n == 1 ? '1 worktree safe to clean' : '$n worktrees safe to clean';
  @override
  String rpCleanupAllConfirm(int n) =>
      'Delete the folders and branches of $n worktree${n == 1 ? '' : 's'}. All are merged or have no new commits, so nothing is lost.';
  @override
  String rpCleanedAll(int n) => 'Cleaned up $n worktree${n == 1 ? '' : 's'}.';
  @override
  String cleanupOfferText(String label) => 'Worktree $label can be cleaned up';
  @override
  final cleanupOfferAction = 'Delete';
  @override
  final noticeLater = 'Later';
  @override
  final updateDownload = 'Download';
  @override
  final cleanupOfferDone = 'Worktree cleaned up.';
  @override
  String cleanupOfferFailed(String m) => 'Could not clean up: $m';
  @override
  final worktreeLocked = 'Locked worktree';
  @override
  String rpCleanedSome(int done, int failed, String firstError) =>
      'Cleaned up $done; could not clean up $failed: $firstError';
  @override
  final hooksCardTitle = 'Connect Claude Code';
  @override
  final hooksCardTitleOutdated = 'Reconnect Claude Code';
  @override
  final codexCardTitleOutdated = 'Reconnect Codex';
  @override
  final hooksCardBody = 'Session status and permission requests need the pitwall hooks.';
  @override
  final hooksCardOutdated = 'The hooks differ from this pitwall and need reconnecting.';
  @override
  final hooksConnect = 'Connect';
  @override
  final hooksPreviewTitle = 'Add hooks to Claude Code settings';
  @override
  final hooksPreviewFile = 'Settings file';
  @override
  final hooksPreviewChanges = 'Hooks to add or update';
  @override
  final hooksAdd = 'Add';
  @override
  final hooksUpdatePath = 'Update path';
  @override
  final hooksBackupNote = 'The current file is backed up as settings.json.pitwall-backup-<time>.';
  @override
  final hooksNewFile = 'The settings file does not exist yet and will be created.';
  @override
  final hooksNoChanges = 'Nothing to change. Already connected.';
  @override
  final hooksDone = 'Connected. Restart any claude sessions that are already open to pick this up.';
  @override
  String hooksBackupAt(String path) => 'Backup: $path';
  @override
  String hooksFailed(String m) => 'Could not change the Claude Code settings: $m';
  @override
  final settingsClaude = 'Agents & accounts';
  @override
  final hooksSettingsHint = 'Hooks that report session status and permission requests';
  @override
  final hooksStateInstalled = 'Connected';
  @override
  final hooksStateOtherCopy = 'Connected · another pitwall';
  @override
  final hooksStateMissing = 'Not connected';
  @override
  final hooksStateOutdated = 'Needs reconnecting';
  @override
  final hooksStateUnknown = 'Unknown';
  @override
  final hooksReconnect = 'Reconnect';
  @override
  final hooksDisconnect = 'Disconnect';
  @override
  final hooksDisconnectConfirm =
      'This removes only the pitwall hooks from your Claude Code settings. Other hooks and settings stay as they are. Remove them?';
  @override
  final hooksDisconnected = 'Disconnected. Restart any claude sessions that are already open to pick this up.';
  @override
  final hooksStateUnavailable = 'Not installed';
  @override
  final codexTrustLine = 'Approve the pitwall hooks under Settings → Hooks in Codex. In the CLI, use the command below.';
  @override
  final codexTrustPending = 'Awaiting approval';
  @override
  final codexOpenSettings = 'Open Codex settings';
  @override
  final codexOpenFailed = 'Could not open settings. Run /hooks in the Codex CLI.';
  @override
  final codexPreviewTitle = 'Add hooks to Codex';
  @override
  final codexBackupNote = 'The current file is backed up as hooks.json.pitwall-backup-<time>.';
  @override
  final codexDone = 'Added the pitwall hooks to Codex.';
  @override
  String codexFailed(String m) => "Couldn't change the Codex settings: $m";
  @override
  final codexDisconnectConfirm = 'This removes only the pitwall hooks from Codex hooks.json. Other hooks stay. Remove them?';
  @override
  final codexDisconnected = 'Disconnected.';
  @override
  final newAgent = 'Agent';
  @override
  final newCodexMissing = 'Codex is not installed';
  @override
  String dismissFailed(String m) => 'Could not remove the session: $m';
  @override
  final notConnected = 'Not connected to pitwall.';
  @override
  final errorClose = 'Close';

  // 테마
  @override
  final themeLabel = 'Theme';
  @override
  final themeLight = 'Light';
  @override
  final themeDark = 'Dark';
  @override
  final themeSystem = 'System';
  @override
  final paletteLabel = 'Style';
  @override
  final terminalFontLabel = 'Terminal font';
  @override
  final terminalFontSmaller = 'Smaller';
  @override
  final terminalFontLarger = 'Larger';
  @override
  final paletteBasic = 'Default';
  @override
  final palettePanorama = 'Panorama';
  @override
  final paletteMidnight = 'Midnight';
  @override
  final paletteAurora = 'Aurora';
  @override
  final paletteSunset = 'Sunset';
  @override
  final panoramaHint = 'Choose a landscape for your workspace.';
  @override
  final paletteSketchbook = 'Sketchbook';
  @override
  final paletteForest = 'Forest';
  @override
  final paletteGrandPrix = 'Grand Prix';
  @override
  final raceSystem = 'System overview';

  // 언어. 한국어 이름은 한국어 사전의 것을 그대로 쓴다.
  @override
  final languageLabel = 'Language';
  @override
  final languageSystem = 'System';
  @override
  String get languageKo => ko.languageKo;

  // 서버 자동 실행·종료
  @override
  final serverChecking = 'Checking server…';
  @override
  final serverStarting = 'Starting server…';
  @override
  final serverRestarting = 'Restarting server…';
  @override
  final exeNotFoundTitle = 'Server executable not found';
  @override
  String get exeNotFoundHint => isMac
      ? 'Put pitwall next to the app, add "server_exe": "<absolute path to pitwall>" to '
            '~/Library/Application Support/pitwall/app_settings.json, or add it to PATH.'
      : 'Put pitwall.exe next to the app, add "server_exe": "<absolute path to pitwall.exe>" to '
            '%APPDATA%\\pitwall\\app_settings.json, or add it to PATH.';
  @override
  final exeSearched = 'Searched';
  @override
  final startFailedTitle = 'Could not start the server';
  @override
  final startFailedTimeout = 'The server was not ready within 15 seconds.';
  @override
  final startFailedExited = 'The server exited right after starting. Run pitwall serve in a terminal to see the error.';
  @override
  final startFailedSpawn = 'Could not run the server executable.';
  @override
  String exitTitle(int n) => _plural(n, '1 session is running', '$n sessions are running');
  @override
  final exitBody = 'Keep the server in the background and sessions keep running.';
  @override
  final exitKeep = 'Close and keep server running';
  @override
  final exitStopAll = 'Stop all sessions too';
  @override
  final exitCancel = 'Cancel';
  @override
  final stopAllHint = 'Closing the window keeps sessions running in the background.';
  @override
  final stopAllTitle = 'Stop all sessions and quit?';
  @override
  final stopAllBody = 'Stops running sessions and the server, then closes pitwall.';
  @override
  final stopAllFailed = 'Couldn\'t read the session list. Nothing was stopped.';
  @override
  final stopAllRunning = 'Quitting…';

  // Windows 알림. 세션 이름과 상태만 쓴다.
  @override
  final notifyPermission = 'Needs permission';
  @override
  final notifyInput = 'Waiting for your input';
  @override
  final notifyDone = 'Finished';
  @override
  final trayMute = 'Mute notifications';
  @override
  final trayQuit = 'Quit';
  @override
  String notifyMany(int n) => _plural(n, '1 session needs you', '$n sessions need you');
  @override
  String notifyMore(int n) => '+$n more';

  // 사이드바·프로젝트 추가·새 세션 (웹 projects.* / add.* / new.*)
  @override
  final projectsDone = 'Done';
  @override
  final projectsAdd = 'Add project';
  @override
  final projectsAddPlaceholder = r'Folder path, e.g. C:\work\my-app';
  @override
  final projectsAddSubmit = 'Add';
  @override
  final projectsRemove = 'Remove';
  @override
  String projectsRemoveConfirm(String name, int running) =>
      'Remove "$name" from pitwall? ${running > 0 ? 'Ends $running running session${running == 1 ? '' : 's'}. ' : ''}Files are not touched.';
  @override
  String projectsRemoveFailed(String m) => 'Could not remove the project: $m';
  @override
  String projectsMore(String name) => 'More actions for $name';
  @override
  final projectsNewSessionMenu = 'New session';
  @override
  final projectsOpenPanelMenu = 'View memory / Git';
  @override
  String quickStartFailed(String name, String m) => 'Could not start a session in $name: $m';

  // Session restore (M6.3)
  @override
  String resumeFailed(String error) => "Couldn't resume: $error";
  @override
  final resumeNoConversation = 'No conversation to resume';
  @override
  final tabSleeping = 'Asleep';
  @override
  final sleepingWaking = 'Resuming';
  @override
  final resumeAction = 'Resume';
  @override
  final resumeForgetTip = 'Remove from list — git and folders stay';
  @override
  final historyInterrupted = 'Interrupted';

  @override
  final addTitle = 'Add project';
  @override
  final addClose = 'Close';
  @override
  final addSearchPlaceholder = 'Search by name or path…';
  @override
  final addSearching = 'Searching…';
  @override
  final addEmptyTitle = 'No repositories found';
  @override
  final addEmpty = 'No git repositories found. Use "Choose a folder…" below.';
  @override
  final addNoMatchTitle = 'No matches';
  @override
  final addNoMatch = 'Try another name, or enter the path yourself below.';
  @override
  String addDiscoverFailed(String m) => 'Could not search for repositories: $m';
  @override
  String addFailed(String m) => 'Could not add the project: $m';
  @override
  final addPickFolder = 'Choose a folder…';
  @override
  final addPickerTitle = 'Choose a project folder';
  @override
  final addPickerUnavailable = 'Could not open the folder picker. Enter the path instead.';

  @override
  final newTitle = 'Create session';
  @override
  final newNoProjects = 'Add a project folder first (left panel).';
  @override
  final newProject = 'Project';
  @override
  final newLocation = 'Where to work';
  @override
  final newLocNew = 'New worktree';
  @override
  final newLocExisting = 'Existing worktree';
  @override
  final newLocMain = 'Main folder';
  @override
  final mainBadge = 'Main';
  @override
  final tabNewMenu = 'More ways to start';
  @override
  final tabNewWorktree = 'New worktree…';
  @override
  final worktreeBadge = 'Worktree';
  @override
  final newBranch = 'Branch';
  @override
  final newBranchPlaceholder = 'auto';
  @override
  final newBase = 'Base';
  @override
  final newBaseDefault = 'default branch';
  @override
  String newLastFetch(String ago) => 'Last fetch $ago';
  @override
  final newBranchSpaces = 'Branch names cannot contain spaces.';
  @override
  final newWorktree = 'Worktree';
  @override
  final newWorktreePlaceholder = r'e.g. C:\work\my-app-login';
  @override
  final newWorktreeHint = 'Must be a worktree of this project (as listed by git worktree list).';
  @override
  final newWorktreeRequired = 'Pick a worktree or enter its path.';
  @override
  final newWorktreesLoading = 'Loading worktrees…';
  @override
  final newNoWorktrees = 'This project has no worktrees besides the main folder. You can enter a path instead.';
  @override
  String newWorktreesFailed(String m) => 'Could not load worktrees: $m';
  @override
  final newDetached = 'detached';
  @override
  final newMainWarning = 'Careful: other sessions in the main folder may edit the same files.';
  @override
  final newPrompt = 'First prompt (optional)';
  @override
  final newPromptPlaceholder = 'What should Claude start with?';
  @override
  final newPreview = 'Command to run';
  @override
  final newSubmit = 'Start session';
  @override
  @override
  final newCancel = 'Cancel';
  @override
  String newFailed(String m) => 'Could not start the session: $m';

  // 보드/대시보드 전환과 대시보드 (웹 top.*, dashboard.*)
  @override
  final viewSessions = 'Sessions';
  @override
  final viewDashboard = 'Dashboard';
  @override
  String resume(String name) => 'Back to $name';
  @override
  final dashLoading = 'Loading…';

  // M6.9 management panels (DESIGN.md 9 M6.9)
  @override
  final dashManageTitle = 'Dashboard';
  @override
  final dashRemeasure = 'Refresh';
  @override
  final tileRemovable = 'Can free up';
  @override
  String tileRemovableSub(int files, {bool approx = false}) =>
      'Checked items · ${approx ? '~' : ''}${_plural(files, '1 file', '$files files')}';
  @override
  final tileDisk = 'Scanned items';
  @override
  final tileDiskSub = 'Claude Code · Codex · Temp';
  @override
  final tileMemory = 'Memory';
  @override
  String tileMemorySub(String app, String server) => 'App $app · server $server';
  @override
  final tileTerminals = 'Terminals';
  @override
  String tileTerminalsSub(int exited, String uptime) => '$exited exited · up $uptime';
  @override
  String diskCleanSized(String size) => 'Free up $size';
  @override
  final diskPanel = 'Disk cleanup';
  @override
  String diskFileCount(int count) => '$count files';
  @override
  final resourceLive = 'Live monitoring';
  @override
  final resourceApp = 'App process';
  @override
  final resourceGpu = 'Busiest app GPU engine';
  @override
  final resourceMissing = 'Unavailable';
  @override
  final resourceDetails = 'Cleanup details';
  @override
  final resourceKeep = 'Keep';
  @override
  final resourceRemove = 'Removable';
  @override
  final resourceSeconds = 's interval';
  @override
  final diskLegend = 'Removable / Total';
  @override
  final diskOlderThan = 'Files not modified for';
  @override
  final diskGroupTemp = 'Temporary files';
  @override
  final diskGroupHistory = 'Chats · rewind';
  @override
  String diskDays(int days) => '${days}d+';
  @override
  String diskDaysShort(int days) => '${days}d';
  @override
  String diskItem(DiskItemId id) => switch (id) {
    DiskItemId.codexCache => 'Codex tool cache',
    DiskItemId.claudeCache => 'Claude Code cache',
    DiskItemId.claudeCheckpoints => 'File backups for rewind',
    DiskItemId.claudeTranscripts => 'Past Claude Code conversations',
    DiskItemId.codexTranscripts => 'Past Codex conversations',
    DiskItemId.temp => isMac ? 'macOS temp folder' : 'Windows temp folder',
    DiskItemId.pitwallBackups => 'Claude Code settings backups',
  };
  @override
  String diskItemHint(DiskItemId id) => switch (id) {
    DiskItemId.codexCache => 'Only cached tool lists and server details. Conversations and generated images are kept.',
    DiskItemId.claudeCache => 'Short-lived Claude Code files: pastes, shell snapshots, debug logs',
    DiskItemId.claudeCheckpoints =>
      'Originals saved before Claude edits a file. Deleting them ends /rewind for that session',
    DiskItemId.claudeTranscripts => 'Deleting them means that conversation can no longer be resumed',
    DiskItemId.codexTranscripts => 'Deleting them means that Codex conversation can no longer be resumed',
    DiskItemId.temp => '${isMac ? r'$TMPDIR' : '%TEMP%'}, shared by every app, not just Claude Code',
    DiskItemId.pitwallBackups => 'settings.json backups pitwall made when connecting hooks. The newest 3 are kept',
  };
  @override
  String diskProtected(int files) => '$files kept (recent or running)';
  @override
  final diskNoFolder = 'No folder';
  @override
  final diskClean = 'Clean selected';
  @override
  String diskConfirm(String size, int files) =>
      'Permanently delete $files files ($size). This cannot be undone.';
  @override
  final diskConfirmOk = 'Delete';
  @override
  String diskFreed(String size) => 'Freed $size';
  @override
  String diskFreedDetail(int removed, int inUse) => inUse == 0
      ? _plural(removed, '1 file', '$removed files')
      : '${_plural(removed, '1 file', '$removed files')} · $inUse in use, skipped';
  @override
  final diskRetry = 'Failed · Retry';
  @override
  final diskRowCleaning = 'Cleaning…';
  @override
  final diskRowCleaned = 'Freed';
  @override
  final diskRowFailed = 'Not removed';
  @override
  String diskFailed(String m) => 'Could not check disk usage: $m';
  @override
  final diskLoading = 'Checking disk usage… this can take a moment with many files.';
  @override
  final diskTimedOut = 'It took too long and stopped. Press Refresh to try again.';
  @override
  final diskCleaning = 'Cleaning…';
  @override
  final diskNothingChecked = 'Check the items to clean.';
  @override
  String diskNoneOld(int days, String total) => 'Nothing older than $days days · $total total';
  @override
  String diskNothingOld(int days) =>
      'The checked items have no files older than $days days. Check other items or pick a shorter period.';
  @override
  final pwUnknown = 'Unknown';
  @override
  String pwUptimeValue(int secs) {
    final h = secs ~/ 3600, m = secs % 3600 ~/ 60;
    return h > 0 ? '${h}h ${m}m' : '${m}m';
  }

  // 메모리/Git 패널 (웹 panel.* / memory.* / git.*)
  @override
  String panelTitle(String name) => '$name project panel';
  @override
  final panelClose = 'Close panel';
  @override
  final panelMemory = 'Memory';
  @override
  final panelGit = 'Git';
  @override
  final memoryLoading = 'Loading memory files…';
  @override
  String memoryLoadFailed(String m) => 'Could not read memory files: $m';
  @override
  final memoryEmptyTitle = 'Nothing saved yet';
  @override
  final memoryEmpty = 'No memory files yet (CLAUDE.md, CLAUDE.local.md, .claude/).';
  @override
  final memoryFiles = 'Memory files';
  @override
  final memorySkipped = 'Not shown';
  @override
  final memorySkipBinary = 'not text';
  @override
  final memorySkipTooLarge = 'over 1 MiB';
  @override
  final memoryChanged = 'Just changed';
  @override
  String memoryEditor(String path) => 'Contents of $path';
  @override
  final memorySave = 'Save';
  @override
  final memorySaving = 'Saving…';
  @override
  final memoryRevert = 'Revert';
  @override
  final memoryUnsaved = 'Unsaved changes';
  @override
  String get memorySaveHint => '$commandKeyName+S to save';
  @override
  String memorySaveFailed(String m) => 'Could not save: $m';
  @override
  String memoryDiscardConfirm(String path) => 'Discard unsaved edits to $path?';
  @override
  final memoryCloseConfirm = 'You have unsaved edits. Discard them and close the panel?';
  @override
  final memoryDiscardTitle = 'Discard edits';
  @override
  final memoryDiscard = 'Discard';
  @override
  final memoryConflict =
      'This file was changed elsewhere since you started editing. Your edits are kept in the editor. '
      'Compare with the latest version below and choose.';
  @override
  final memoryConflictDeleted =
      'This file was deleted elsewhere since you started editing. Your edits are kept in the editor.';
  @override
  final memoryLatest = 'Latest version';
  @override
  final memoryLoadLatest = 'Load latest (drop my edits)';
  @override
  final memoryOverwrite = 'Save mine anyway';
  @override
  final gitRefresh = 'Refresh';
  @override
  final gitLoading = 'Loading…';
  @override
  String gitFailed(String m) => 'Could not read git status: $m';
  @override
  final gitBranch = 'Branch';
  @override
  final gitDetached = 'detached HEAD';
  @override
  final gitBare = 'bare';
  @override
  final gitChanged = 'Changed files';
  @override
  final gitWorktrees = 'Worktrees';
  @override
  final gitCommits = 'Recent commits';
  @override
  final gitNoCommits = 'No commits yet.';

  // 사이드바 트리·프로젝트 = 터미널·프로젝트별 보드
  @override
  String navExpand(String name) => 'Expand $name';
  @override
  String navCollapse(String name) => 'Collapse $name';
  @override
  String navStatus(Status s) => switch (s) {
    Status.starting => 'Ready',
    Status.working => 'Working',
    Status.needsPermission => 'Needs approval',
    Status.needsInput => 'Needs input',
    Status.idle => 'Idle',
    Status.ended => 'Done',
    Status.failed => 'Failed',
    Status.stopped => 'Stopped',
    Status.unknown => 'Unknown',
  };
  @override
  final projectHomeEmpty = 'No sessions running.';
  @override
  String projectHomeFinished(int n) => _plural(
    n,
    '1 finished session can be opened from the list on the left.',
    '$n finished sessions can be opened from the list on the left.',
  );
  @override
  final projectHomeHint = 'Start a session and its Claude terminal opens right away.';
  @override
  final projectHomeQuickStart = 'Start now';
  @override
  final projectHomeQuickStartTip = 'Start Claude in the main folder with no prompt';
  @override
  final projectHomeNewWorktreeTip = 'Open the new session dialog to choose the branch, location and first prompt';

  // 펫. 말풍선에는 개수와 세션 이름만.
  @override
  String petBubblePermission(int n) => _plural(n, '1 needs approval', '$n need approval');
  @override
  String petBubbleInput(int n) => _plural(n, '1 needs input', '$n need input');
  @override
  String petBubbleMixed(int n) => '$n waiting';
  @override
  final petBubbleOpenHint = 'Click to open the first waiting session';
  @override
  final petTitle = 'Pet';
  @override
  final petQuickOpen = 'Pet settings';
  @override
  final petEnabled = 'Show pet';
  @override
  final petEnabledHint = 'A small pet that reacts to session states. Clicks pass through it to the screen below.';
  @override
  final petDragHint = 'Drag to move · Right-click: pet settings';
  @override
  final petSize = 'Size';
  @override
  final petFade = 'Fade';
  @override
  final petBubble = 'Waiting bubble';
  @override
  final petBubbleHint = 'When sessions need approval or input, shows the count and the first session name.';
  @override
  final petList = 'Pets';
  @override
  @override
  final petMong = 'Mongi';
  @override
  final petSomi = 'Somi';
  @override
  final petInUse = 'In use';
  @override
  final petUse = 'Use this pet';
  @override
  final petImport = 'Import SVG…';
  @override
  String petImportHint(String limit) =>
      'SVG up to $limit. Without per-state images, the base image shows the state through motion.';
  @override
  final petImporting = 'Importing…';
  @override
  final petRename = 'Rename';
  @override
  final petNameHint = 'Pet name';
  @override
  final petNameEmpty = 'Enter a name.';
  @override
  final petDelete = 'Delete';
  @override
  String petDeleteConfirm(String name) => 'Delete the pet "$name"?';
  @override
  final petSlots = 'Per-state images';
  @override
  final petSlotBase = 'Base';
  @override
  final petSlotWorking = 'Working';
  @override
  final petSlotWaiting = 'Waiting';
  @override
  final petSlotImport = 'Import…';
  @override
  final petSlotClear = 'Clear';
  @override
  final petSlotNone = 'None (base image)';
  @override
  final petSave = 'Save';
  @override
  final petMoodIdle = 'Pet: idle';
  @override
  final petMoodWorking = 'Pet: working';
  @override
  final petMoodWaiting = 'Pet: sessions are waiting';
  @override
  final petMoodDone = 'Pet: finished';
  @override
  String petErrTooLarge(String limit) => 'The SVG is too large (max $limit).';
  @override
  final petErrNotUtf8 = 'Not a UTF-8 text SVG.';
  @override
  final petErrDoctype = 'SVGs with DOCTYPE or ENTITY declarations are not accepted.';
  @override
  final petErrNotSvg = 'Not an SVG file.';
  @override
  final petErrBroken = 'Could not read the SVG (broken file).';
  @override
  final petErrUnreadable = 'Could not read the file.';
  @override
  final petErrSave = 'Could not save the pet file.';
  @override
  final petErrPicker = 'Could not open the file picker.';
  @override
  final petPickerFilter = 'SVG images (*.svg)';

  // M6.0 UI refresh
  @override
  final windowMinimize = 'Minimize';
  @override
  final windowMaximize = 'Maximize';
  @override
  final windowRestore = 'Restore';
  @override
  final windowClose = 'Close';
  @override
  final sidebarCollapse = 'Hide sidebar';
  @override
  final sidebarExpand = 'Show sidebar';
  @override
  final newSession = 'New session';
  @override
  final codexStartSetup = 'Open a standalone Codex session';
  @override
  final teamWaitingStart = 'Waiting for connection. Check sign-in and setup in the terminal. Messages will follow once connected.';
  @override
  final agentList = 'Agents';
  @override
  final codexLogin = 'Sign in to Codex in a terminal, then check again.';
  @override
  final codexTemp = 'Restart the server with the default Codex home outside the temporary folder.';
  @override
  final codexCheckFailed = 'Could not check Codex. Try again.';
  @override
  final codexReady = 'Signed in and hooks approved';
  @override
  final codexSetupHint = 'Run codex once in the working folder to complete trust and sandbox setup.';
  @override
  final codexRecheck = 'Check again';
  @override
  final teamCodexHooks = 'Connect Codex in Settings and approve its hooks to receive team messages.';
  @override
  final teamAgentHint = 'All members use this agent. You cannot change it after creating the team.';
  @override
  final teamExisting = 'Add existing session';
  @override
  final approvalEmpty = 'No pending requests.';
  @override
  final approvalTitle = 'Approvals';
  @override
  final noticeNext = 'Next';
  @override
  String approvalMore(int n) => '+$n in Approvals';
  @override
  String approvalAllowAll(int n) => 'Allow all $n';
  @override
  String approvalAllowAllConfirm(int n) => 'Confirm · allow $n';
  @override
  final approvalNew = 'New';
  @override
  final inboxTitle = 'Waiting for you';
  @override
  String inboxWaiting(int n) => '$n waiting';
  @override
  String contextTip(int percent) => 'Context $percent% used';
  @override
  final refreshTerminalScreen = 'Refresh terminal screen';
  @override
  final detailContext = 'Context';
  @override
  String chipWorking(int n) => '$n working';
  @override
  String chipReady(int n) => '$n ready';
  @override
  String chipDone(int n) => '$n done';
  @override
  String inboxOpenTip(int n) => n == 1
      ? '1 session is waiting for a permission or your input — click to open'
      : '$n sessions are waiting for a permission or your input — click to open approvals';
  @override
  final settingsTitle = 'Settings';
  @override
  final settingsGeneral = 'General';
  @override
  final settingsNotify = 'Notifications';
  @override
  final settingsAccounts = 'Connected accounts';
  @override
  String get settingsThemeHint => 'Follow ${isMac ? 'macOS' : 'Windows'} or pick one';
  @override
  final settingsLanguageHint = 'Applies right away';
  @override
  final settingsNotifyPermission = 'Permission requests';
  @override
  final settingsNotifyInput = 'Waiting for input';
  @override
  final settingsNotifyDone = 'Finished work';
  @override
  final settingsOn = 'On';
  @override
  final settingsOff = 'Off';
  @override
  final settingsNotifyHint = 'All on by default. Changes apply from the next notification.';
  @override
  final settingsConnect = 'Connect';
  @override
  final accGithubHint = 'Uses your GitHub CLI (gh) login. pitwall does not keep a GitHub token.';
  @override
  final accGhMissing = 'GitHub CLI (gh) is not installed. Install it, then sign in with the command below.';
  @override
  final accGhLoggedOut = 'gh is not signed in. Run the command below, then press Check again.';
  @override
  final accGhEnterprise = 'Add GitHub Enterprise with gh auth login --hostname <host>.';
  @override
  final accGhHostError = 'Sign-in expired';
  @override
  final accGitlabHint = 'Self-hosted GitLab works too. Connect with the address and a personal access token.';
  @override
  final accJiraHint = 'Connect Jira Cloud or your company Jira (Server/Data Center).';
  @override
  final accAdd = 'Add';
  @override
  final accRecheck = 'Check again';
  @override
  final accDisconnect = 'Disconnect';
  @override
  final accReplaceToken = 'Replace token';
  @override
  final accNone = 'No accounts connected';
  @override
  final accChecking = 'Checking…';
  @override
  final accNotChecked = 'Not checked yet';
  @override
  final accInsecure = 'Not encrypted';
  @override
  final accNoServer = 'Connect to the server to manage accounts.';
  @override
  final accLoadFailed = 'Could not load accounts.';
  @override
  String accDisconnectTitle(String name) => "Disconnect '$name'";
  @override
  String get accDisconnectBody => isMac
      ? 'The saved token is also removed from the keychain on this Mac.'
      : 'The saved token is also removed from Credential Manager on this PC.';
  @override
  final accAddGitlab = 'Connect GitLab';
  @override
  final accAddJira = 'Connect Jira';
  @override
  String accReplaceTitle(String name) => "Replace token for '$name'";
  @override
  final accUrl = 'Address';
  @override
  final accEmail = 'Atlassian email';
  @override
  final accToken = 'Token';
  @override
  final accLabel = 'Name (optional)';
  @override
  final accJiraCloud = 'Cloud';
  @override
  final accJiraServer = 'Server / Data Center';
  @override
  final accAllowInsecure = 'Allow an unencrypted connection (internal network only)';
  @override
  final accTokenWhere = 'Create a token at';
  @override
  final accGitlabScope = 'Scope: api. LDAP accounts use a personal access token too.';
  @override
  final accJiraServerPat = 'Uses a personal access token (Jira 8.14 or later).';
  @override
  String get accTokenStored => isMac
      ? 'The token is stored only in the keychain on this Mac.'
      : 'The token is stored only in Windows Credential Manager on this PC.';
  @override
  String accCheckMessage(AccountCheck c) => switch (c) {
    AccountCheck.ok => 'Connected',
    AccountCheck.unauthorized => 'The token is wrong or expired',
    AccountCheck.unreachable => 'Cannot reach the server. Check your internal network or VPN',
    AccountCheck.tls => 'The certificate is not trusted. Check that your company certificate is installed on this PC',
    AccountCheck.notFound => 'No API at this address. Check the path',
    AccountCheck.redirect => 'The server redirects elsewhere. Try the final address',
    AccountCheck.httpInsecure => 'This address is not encrypted. On an internal network, tick Allow below',
    AccountCheck.invalidUrl => 'Enter an address like https://host',
    AccountCheck.invalidInput => 'Fill in the empty fields',
    AccountCheck.unsupportedOs => 'Tokens cannot be stored securely on this OS',
    AccountCheck.storage => 'Could not save the account. Check file and credential store permissions.',
    AccountCheck.loginMismatch => "This token belongs to another user. Disconnect, then add it again",
    AccountCheck.other => 'Could not connect',
  };
  @override
  final viewJira = 'Jira';
  @override
  final jiraNotices = 'Jira notifications';
  @override
  final jiraNoNotices = 'No new notifications';
  @override
  String jiraNextCheck(String time) => "Next check $time";
  @override
  String jiraFailing(String error) => "Check failed: $error";
  @override
  String jiraAssignedBy(String who) => "$who assigned it to you";
  @override
  String jiraMentionedBy(String who) => "$who mentioned you in a comment";
  @override
  String jiraToastAssigned(String key) => "Jira · $key assigned to you";
  @override
  String jiraToastMentioned(String key) => "Jira · $key mentioned you";
  @override
  String jiraToastMany(int n) => "Jira · $n new notifications";
  // Jira 작업 공간 (DESIGN.md M6.5-J2)
  // Jira 작업 공간 (DESIGN.md M6.5-J2)
  @override
  final jiraNoticeAll = 'All';
  @override
  final jiraNoticeAssigned = 'Assigned';
  @override
  final jiraNoticeMentioned = 'Mentions';
  @override
  final jiraReadAll = 'Mark all read';
  @override
  final jiraRead = 'Read';
  @override
  final jiraHide = 'Hide';
  @override
  final jiraToday = 'Today';
  @override
  final jiraYesterday = 'Yesterday';
  @override
  final jiraEarlier = 'Earlier';
  // Jira 작업 공간 (DESIGN.md M6.5-J2)
  @override
  final jiraNavNotices = 'Notifications';
  @override
  final jiraNavMyWork = 'My work';
  @override
  final jiraNavTeam = 'Team';
  @override
  final jiraMyIssues = 'My issues';
  @override
  final jiraMineAssigned = 'Assigned';
  @override
  final jiraMineReported = 'Reported';
  @override
  final jiraMineMentioned = 'Mentions';
  @override
  final jiraMineWatching = 'Watching';
  @override
  final jiraFavFilters = 'Jira favorites';
  @override
  final jiraSavedViews = 'Saved filters';
  @override
  final jiraSaveView = '+ Save current filter';
  @override
  final jiraSavedEmpty = 'None';
  @override
  final jiraSaveViewTitle = 'Save filter';
  @override
  final jiraViewName = 'Name';
  @override
  final jiraViewMenu = 'Filter menu';
  @override
  final jiraSave = 'Save';
  @override
  final jiraRename = 'Rename';
  @override
  final jiraDelete = 'Delete';
  @override
  final jiraViewsFull = 'You can save up to 30 filters';
  @override
  String jiraOpenCount(int n) => "$n issues";
  @override
  final jiraJustRefreshed = 'Just refreshed';
  @override
  final jiraNewChanges = 'New changes · ↻';
  @override
  final jiraJqlToggle = 'JQL';
  @override
  final jiraFilter = 'Filter';
  @override
  final jiraQuickViews = 'Quick views';
  @override
  final jiraConditions = 'Conditions';
  @override
  final jiraCondAny = 'Any';
  @override
  final jiraClearAll = 'Clear all';
  @override
  final jiraRefresh = 'Refresh';
  @override
  final jiraChipProject = 'Project';
  @override
  final jiraChipStatus = 'Status';
  @override
  final jiraChipType = 'Type';
  @override
  final jiraChipPriority = 'Priority';
  @override
  final jiraChipReporter = 'Reporter';
  @override
  final jiraChipAssignee = 'Assignee';
  @override
  final jiraChipUpdated = 'Updated';
  @override
  final jiraSearchHint = 'Search title or key';
  @override
  final jiraFilterSearch = 'Search';
  @override
  final jiraClearChip = 'Clear';
  @override
  final jiraCategory = 'Category';
  @override
  final jiraStatuses = 'Statuses';
  @override
  final jiraCatTodo = 'To do';
  @override
  final jiraCatProgress = 'In progress';
  @override
  final jiraCatDone = 'Done';
  @override
  final jiraUpdatedAny = 'Any time';
  @override
  final jiraUpdatedToday = 'Today';
  @override
  final jiraUpdatedWeek = '7 days';
  @override
  final jiraUpdatedMonth = '30 days';
  @override
  final jiraMe = 'Me';
  @override
  final jiraTypeToSearch = 'Type a name';
  @override
  final jiraJqlHint = 'JQL (Enter to search)';
  @override
  final jiraJqlTooLong = 'JQL can be up to 4000 characters';
  @override
  final jiraJqlInvalid = 'Invalid JQL';
  @override
  final jiraDropJqlTitle = 'Back to basic mode';
  @override
  final jiraDropJqlBody = 'Conditions that chips cannot show will be dropped.';
  @override
  final jiraDropJqlOk = 'Go back';
  @override
  final jiraColKey = 'Key';
  @override
  final jiraColSummary = 'Summary';
  @override
  final jiraColStatus = 'Status';
  @override
  final jiraColPriority = 'Pri.';
  @override
  final jiraColUpdated = 'Updated';
  @override
  final jiraOverdue = 'Overdue';
  @override
  final jiraEmpty = 'No issues match';
  @override
  final jiraNarrow = 'Narrow the filter to see more';
  @override
  String jiraFooterTotal(int shown, int total) => "Showing $shown of $total";
  @override
  String jiraFooterMore(int shown) => "Showing $shown · more";
  @override
  String jiraFooterShown(int shown) => "Showing $shown";
  @override
  final jiraRetry = 'Retry';
  @override
  final jiraOpenAccounts = 'Open connected accounts';
  @override
  final jiraErrUnauthorized = 'Check your token (Settings → Connected accounts)';
  @override
  final jiraErrNotFound = 'Issue or site not found';
  @override
  final jiraErrBadRequest = 'Invalid request';
  @override
  final jiraErrTooMany = 'Too many issues. Pick a board with a sprint or narrow the board filter';
  @override
  final jiraErrNoActiveSprint = 'No active sprint';
  @override
  String jiraErrOther(String code) => "Jira request failed: $code";
  @override
  final jiraNoSite = 'Could not load Jira sites';
  @override
  final jiraSelectIssue = 'Pick an issue to see its details here';
  @override
  final jiraStartWorktree = 'Start in worktree';
  @override
  final jiraOpenBrowser = 'Open in browser';
  @override
  final jiraPropAssignee = 'Assignee';
  @override
  final jiraPropReporter = 'Reporter';
  @override
  final jiraPropPriority = 'Priority';
  @override
  final jiraPropEpic = 'Epic';
  @override
  final jiraPropDue = 'Due';
  @override
  String jiraDue(DateTime d, int daysLeft) => '${const ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'][d.month - 1]} ${d.day} (${daysLeft >= 0 ? '$daysLeft days left' : '${-daysLeft} days overdue'})';
  @override
  final jiraUnassigned = 'Unassigned';
  @override
  final jiraMoreInBrowser = 'More in browser';
  @override
  String jiraComments(int n) => "Comments $n";
  @override
  String jiraOlderComments(int n) => "$n older comments in the browser";
  @override
  final jiraNoComments = 'No comments';
  @override
  final jiraNeedsScreen = 'Jira needs more input for this change';
  @override
  final jiraNoTransitions = 'No status changes available';
  @override
  String get jiraCommentHint => 'Write a comment (@ to mention, $commandKeyName+Enter to send)';
  @override
  final jiraCommentSend = 'Comment';
  @override
  final jiraCommentUnknown = 'Could not confirm it was sent. Check the comment list.';
  @override
  String jiraCommentFailed(String why) => "Could not send the comment: $why";
  @override
  final jiraCommentTooLong = 'Up to 8000 characters';
  @override
  final jiraMwInProgress = 'In progress';
  @override
  final jiraMwWaiting = 'Needs me';
  @override
  final jiraMwNext = 'To do';
  @override
  final jiraMwInProgressWhy = 'Assigned to me · in progress';
  @override
  final jiraMwWaitingWhy = 'Mentions · new assignments · blocked issues';
  @override
  final jiraMwNextWhy = 'This sprint · assigned to me · by priority';
  @override
  final jiraMwNextNoSprint = 'Assigned to me · to do';
  @override
  final jiraMwDoneHidden = 'done hidden';
  @override
  final jiraMwEmpty = 'Nothing here';
  @override
  final jiraOpenAsTable = 'Open as table';
  @override
  final jiraLoadMore = 'Load more';
  @override
  final jiraBack = 'Back';
  @override
  final jiraSessionStart = 'Start';
  @override
  final jiraSessionOpen = 'Open session';
  @override
  final jiraSessionLabel = 'pitwall session';
  @override
  final jiraQuickOverdue = 'Overdue';
  @override
  final jiraQuickStale = 'Not moving';
  @override
  final jiraQuickSprint = 'This sprint';
  @override
  final jiraQuickStalled = 'Stalled';
  @override
  final jiraQuickUnassigned = 'Unassigned';
  @override
  final jiraQuickRecent = 'Recently viewed';
  @override
  final jiraQuickStalledOff = 'Pick stalled statuses in Settings';
  @override
  final jiraColSession = 'pitwall session';
  @override
  final jiraTeamPick = 'Board';
  @override
  final jiraTeamRemove = 'Remove';
  @override
  final jiraTeamPickTitle = 'Boards for the team overview';
  @override
  String jiraTeamPickHint(int max) => 'Up to $max boards in the menu';
  @override
  final jiraTeamNoBoards = 'No boards';
  @override
  final jiraTeamScrum = 'Scrum';
  @override
  final jiraTeamKanban = 'Kanban';
  @override
  final jiraTeamBoardFilter = 'Open issues + done in the last 2 weeks';
  @override
  String jiraTeamDates(DateTime start, DateTime end) => '${_month(start)} ${start.day} – ${_month(end)} ${end.day}';
  @override
  String jiraTeamDaysLeft(int days) => days >= 0 ? '$days days left' : 'ended ${-days} days ago';
  @override
  final jiraTeamProgress = 'Progress';
  @override
  String jiraTeamDoneOf(int total) => '/ $total done';
  @override
  final jiraTeamPeople = 'By person';
  @override
  final jiraTeamPeopleSub = 'Workload · stalled · overdue';
  @override
  final jiraTeamColName = 'Name';
  @override
  final jiraTeamColLoad = 'Workload';
  @override
  final jiraTeamColStalled = 'Stalled';
  @override
  final jiraTeamNoPeople = 'No assigned issues';
  @override
  final jiraTeamAttention = 'Needs attention';
  @override
  final jiraTeamAttentionSub = 'Most urgent first';
  @override
  final jiraTeamNoAttention = 'Nothing needs attention';
  @override
  final jiraTagFlagged = 'Flagged';
  @override
  final jiraTagStalledStatus = 'Stalled status';
  @override
  String jiraTagOverdue(int days) => '$days days overdue';
  @override
  String jiraTagStale(int days) => 'Idle for $days days';
  @override
  String jiraTeamCounted(int n) => 'Counted $n issues';
  @override
  final jiraTeamIdle = 'Choose a board to see the team overview';
  @override
  String jiraPersonSub(String scope, int n) => '$scope · $n issues';
  @override
  final jiraPersonFirst = 'First';
  @override
  String jiraPersonDone(int n) => 'Done $n';
  @override
  final jiraShowMore = 'Show';
  @override
  final jiraAssignChange = 'Change assignee';
  @override
  final jiraAssignSearch = 'Find a person';
  @override
  final jiraAssignNone = 'No one found';
  @override
  final jiraAssignNoPerm = "You don't have permission to change this issue's assignee";
  @override
  final jiraAssignUnknown = 'Could not confirm the change. Check the assignee.';
  @override
  final jiraStalledTitle = 'Statuses that count as stalled';
  @override
  final jiraStalledHint = 'Issues in these statuses, and issues flagged on a board, count as stalled. Saved per site.';
  @override
  String jiraStalledCount(int n) => '$n stalled statuses';
  @override
  final jiraStalledLoadFailed = "Couldn't load the status list";
  @override
  final jiraEpicGroup = 'Group by epic';
  @override
  final jiraNoEpic = 'No epic';
  @override
  final jiraPersonAsList = 'View as list';

  static String _month(DateTime d) =>
      const ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'][d.month - 1];
  @override
  final settingsJiraGroup = 'Jira notifications';
  @override
  final settingsJiraNotify = 'Assignments and mentions';
  @override
  final settingsJiraInterval = 'Check every';
  @override
  String settingsJiraMinutes(int n) => "$n min";
  @override
  final settingsJiraHint = 'pitwall asks Jira only while the app is open.';
  @override
  final restoreTabs = 'Restore tab layout';
  @override
  final restoreHint = 'Restore tab order and splits for running sessions on next launch.';
  @override
  final confirmExit = 'Confirm before closing';
  @override
  final confirmHint = 'When off, closing the window leaves active sessions and their server running.';
  @override
  final confirmTabStop = 'Confirm before closing a tab';
  @override
  final confirmTabStopHint = 'When off, a tab\'s × stops its session right away.';
  @override
  final appearance = 'Appearance';
  @override
  final settingsSearch = 'Search settings';
  @override
  final terminalSettings = 'Terminal';
  @override
  final lineSpacing = 'Line spacing';
  @override
  final terminalTransparency = 'Background transparency';
  @override
  final terminalScrollback = 'Scrollback';
  @override
  final terminalArtOff = 'Enable background art in a style with artwork to adjust transparency.';
  @override
  final spacingTight = 'Tight';
  @override
  final spacingNormal = 'Default';
  @override
  final spacingWide = 'Wide';
  @override
  final resetDefaults = 'Reset defaults';
  @override
  final undoSettings = 'Undo changes';
  @override
  final backgroundArt = 'Background art';
  @override
  final performance = 'Performance';
  @override
  final modeEco = 'Eco';
  @override
  final modeBalanced = 'Balanced';
  @override
  final modeSmooth = 'Smooth';
  @override
  final hiddenTabs = 'Performance mode';
  @override
  String performanceHint(int keep, int seconds, {required bool slowOutput}) =>
      'Keeps $keep hidden tabs${slowOutput ? ' · slows output under load' : ''} · pauses animations after ${seconds}s idle';
  @override
  final agentDefault = 'Default agent';
  @override
  final agentHint = 'Used for new sessions. Remembers your last choice.';
  @override
  final terminalExample = 'Terminal preview';
  @override
  final terminalSamplePassed = '3 tests passed';
  @override
  final terminalSampleHint = 'Type and press Enter to preview';
  @override
  final terminalSampleNotice = 'Preview only; commands never run.';
  @override
  final settingsAbout = 'About & updates';
  @override
  final settingsTestNotice = 'Test notification';
  @override
  final settingsGeneralDesc = 'Language, startup and closing';
  @override
  String get settingsNotifyDesc => 'When to show a ${isMac ? 'macOS' : 'Windows'} notification';
  @override
  final settingsAccountsDesc = 'Connect outside services (optional)';
  @override
  final settingsGroupAppearance = 'Appearance';
  @override
  final settingsUpdate = 'Updates';
  @override
  final settingsUpdateDesc = 'Your pitwall version and new releases';
  @override
  final codexReviewTitle = 'Approval review';
  @override
  final codexReviewDefault = 'All projects';
  @override
  final codexReviewInherit = 'Use default';
  @override
  final codexReviewCli = 'Use Codex settings';
  @override
  final codexReviewUser = 'Ask me';
  @override
  final codexReviewAuto = 'Auto-review';
  @override
  final codexReviewHint = 'Applies to new Codex sessions. Auto-review lets Codex approve or deny eligible requests without changing sandbox permissions.';
  @override
  final codexUpdateTitle = 'Automatically update Codex CLI';
  @override
  final codexUpdateHint = 'Check every 6 hours and install when all Codex sessions in Pitwall have ended. This may restart the shared Codex server on this computer.';
  @override
  final codexUpdating = 'Codex CLI is updating. You can open sessions when installation finishes.';
  @override
  String codexUpdateWaiting(String current, String latest) => '$current → $latest · Waiting for Codex sessions to end';
  @override
  String codexUpdateCurrent(String version) => '$version is up to date.';
  @override
  String codexUpdateDone(String version) => 'Installed $version for new sessions.';
  @override
  final codexUpdateUnsupported = 'No Codex CLI installation with automatic update support found.';
  @override
  final codexUpdateFailed = 'Could not check for or install the update. Pitwall will retry at the next check.';
  @override
  final codexReviewScope = 'Applies to';
  @override
  final claudePermTitle = 'Permission requests';
  @override
  final claudePermCli = 'Use Claude settings';
  @override
  final claudePermEdits = 'Auto-accept edits';
  @override
  final claudePermAuto = 'Auto';
  @override
  final claudePermBypass = 'Allow all';
  @override
  final claudePermHint = 'Applies to new Claude sessions. Auto lets Claude Code approve safe requests itself; Allow all never asks.';
  @override
  final leaderApprovalTitle = 'Leader approves member permissions';
  @override
  final leaderApprovalHint = 'Off: only you answer.';
  @override
  final settingsClaudeDesc = 'Default agent, connection status and linked accounts';
  @override
  String settingsVersionFooter(String version) => 'pitwall v$version';
  @override
  final settingsDeveloper = 'Developer';
  @override
  final settingsDeveloperDesc = 'Diagnostics tools';
  @override
  final settingsGroupDiag = 'Diagnostics';
  @override
  final diagHint = 'In memory by default · export after recording';
  @override
  final diagNoticeTest = 'Notice bubble test';
  @override
  final diagNoticeTestHint = '3 fake notices, nothing is deleted';
  @override
  final diagNoticeTestSend = 'Send';
  @override
  final diagBeat = 'Motion';
  @override
  final diagLaunchTiming = 'Session start timing';
  @override
  final diagLaunchTimingHint = 'Step times to the server log, off after a server restart';
  @override
  final diagBeatHint = 'Freezes pet and loading spinners, for comparison';
  @override
  final diagTraceLocked = 'Stop recording to change this setting.';
  @override
  final diagStart = 'Start';
  @override
  final diagStop = 'Stop';
  @override
  final diagSummaryTitle = 'Diagnostics';
  @override
  final diagCopy = 'Copy';
  @override
  final diagTrace = 'Terminal output';
  @override
  final diagTraceHint = 'Saves the focused terminal screen and output to a file. It may contain passwords or other sensitive data.';
  @override
  final diagOpenFolder = 'Open folder';
  @override
  final diagDelete = 'Delete trace';
  @override
  final diagDeletePrompt = 'Delete the terminal output file saved for this recording?';
  @override
  final diagDeleteFailed = 'The trace has changed or could not be deleted.';
  @override
  final settingsGroupNotify = 'Notify me when';
  @override
  final updateCurrent = 'Current version';
  @override
  final updateAuto = 'Check for updates';
  @override
  final updateAutoHint = 'Checks GitHub for a new release at startup and every 6 hours.';
  @override
  final updateNotChecked = 'Not checked yet';
  @override
  final updateChecking = 'Checking…';
  @override
  final updateLatest = 'You are up to date';
  @override
  String updateAvailable(String tag) => '$tag is available';
  @override
  final updateFailed = 'Check your connection and try again';
  @override
  final updateCheckNow = 'Check now';
  @override
  final setupTitle = 'Install pitwall';
  @override
  final setupPath = 'Install location';
  @override
  final setupDesktop = 'Create a desktop shortcut';
  @override
  final setupLaunch = 'Launch pitwall after installation';
  @override
  final setupInstall = 'Install';
  @override
  String get setupHint => 'Only for your ${isMac ? 'macOS' : 'Windows'} account.';
  @override
  final setupTools = 'Connect your tools';
  @override
  final setupLater = 'Connect later';
  @override
  final setupBoard = 'Open board';
  @override
  final setupNote = 'Review changes before connecting. Existing settings files are backed up.';
  @override
  final updateVerified = 'Signature verified';
  @override
  final updateChanges = 'View release notes';
  @override
  final updateInstall = 'Update';
  @override
  final updateNotInstallable = 'In-app updates work only when pitwall was installed with the install script';
  @override
  final updateMacHint = 'Quit pitwall, then run this in Terminal';
  @override
  String updatePill(String tag) => 'Update to $tag';
  @override
  final updateConfirmTitle = 'Update';
  @override
  String updateConfirmBody(String tag) =>
      'pitwall will close and switch to $tag. pitwall starts again when it finishes.';
  @override
  String updateSessionsEnd(int n) => _plural(n, '1 running session will end', '$n running sessions will end');
  @override
  String updateReady(String tag) => '$tag is ready. Select “Restart to update” to install it';
  @override
  final updateReadyZip = 'The zip is ready. If you quit, select it again next time';
  @override
  final updateApply = 'Restart to update';
  @override
  String updateDownloading(int percent) => 'Downloading… $percent%';
  @override
  final updatePreparing = 'Preparing…';
  @override
  String updateInstallFailed(String reason) => 'Could not prepare the update: $reason';
  @override
  final updateFailDownload = 'download failed';
  @override
  final updateFailChecksum = 'checksum mismatch. Download the zip again';
  @override
  final updateFailSignature = 'signature mismatch. Download the zip and signature from the same release';
  @override
  final updateFailUnsigned = 'no signature file (.zip.sig). Download the zip and its .zip.sig from the release into the same folder';
  @override
  final updateFailArchive = 'the zip file is not valid';
  @override
  final updateFailVersion = 'the version inside the zip does not match';
  @override
  final updateFailOlder = "can't install a version older than the current one";
  @override
  final updateFailFiles = 'check free disk space and look for unrelated files in the adjacent .update folder';
  @override
  final updateFailLaunch = 'could not start the update helper';
  @override
  final updateFailStop = 'Could not confirm server shutdown. Check your sessions and try again.';
  @override
  final settingsSaveFailed = 'Could not save settings. Check available space and folder permissions.';
  @override
  final updateFailSwap = "couldn't swap in the new version";
  @override
  final updateFailZipHint = 'If your network blocks it, use "Install from zip" below';
  @override
  final updateZipTitle = 'Install from zip';
  @override
  String get updateZipHint =>
      'Download ${isMac ? 'pitwall-macos-arm64.zip' : 'pitwall-windows-x64.zip'} and its .zip.sig from github.com/lima1016/pitwall/releases into the same folder, then pick the zip';
  @override
  final updateZipPick = 'Choose zip…';
  @override
  final whatsNewTitle = "What's new";
  @override
  final whatsNewSeeAll = 'See all';
  @override
  final whatsNewOk = 'OK';
  @override
  final whatsNewClose = 'Close';
  @override
  final whatsNewNow = 'Current';
  @override
  final whatsNewOlder = 'Older versions on GitHub Releases';
  @override
  String whatsNewMore(int n) => '$n more';
  @override
  String whatsNewFixes(int n) => n == 1 ? '1 fix' : '$n fixes';
  @override
  String whatsNewFeatures(int n) => n == 1 ? '1 new' : '$n new';
  @override
  final updateZipFilter = 'pitwall zip';
  @override
  String updateZipConfirmBody(String name) => 'pitwall will close, switch to the version in $name, and start again.';
  @override
  String updateDone(String tag) => 'Updated to $tag';
  @override
  final updateNotFinished = 'The last update did not finish';
  @override
  final updateNotFinishedInUse = 'Another program was using the install folder. The previous version is still in use';
  @override
  final updateNotFinishedOther = 'The previous version is still in use. Try again, or install from a zip file';
  @override
  final updateNotFinishedSwap =
      'Another program (such as a security scan) was using the new files. The previous version is still in use. Try again, or install from a zip file';
  @override
  String updateNotFinishedHolders(String names) => 'Still running: $names';
  @override
  final boardAllTitle = 'All projects';

  @override
  final groupWorking = 'Working';
  @override
  final groupReady = 'Ready';
  @override
  final groupDone = 'Done';
  @override
  final filterAll = 'All';
  @override
  final filterWaiting = 'Waiting';
  @override
  final viewCards = 'Cards';
  @override
  final viewList = 'List';
  @override
  final copyCommand = 'Copy';
  @override
  final copied = 'Copied';

  String _unit(Duration d) {
    final (n, u) = timeUnitOf(d);
    return switch (u) {
      TimeUnit.second => '${n}s',
      TimeUnit.minute => '${n}m',
      TimeUnit.hour => '${n}h',
      TimeUnit.day => '${n}d',
    };
  }

  @override
  String ago(Duration d) => '${_unit(d)} ago';
  @override
  String elapsedFor(Duration d) => 'for ${_unit(d)}';
  @override
  String waitFor(Duration d) => switch (waitParts(d)) {
    null => 'just now',
    (0, final m) => '${m}m',
    (final h, 0) when h < 24 => '${h}h',
    (final h, final m) when h < 24 => '${h}h ${m}m',
    (final h, _) => '${h ~/ 24}d',
  };

  // 2026-12-01 UX polish
  @override
  final codeExpand = 'Show all';
  @override
  final codeCollapse = 'Collapse';
  @override
  String afterAnswerNext(String name) => 'Next waiting: $name';
  @override
  String afterAnswerBack(String name) => 'Back to $name';
  @override
  final hooksSidebarMissing = 'Hooks not connected';
  @override
  final hooksSidebarOutdated = 'Reconnect hooks';
  @override
  final projectsPastConversationMenu = 'Open past conversation';
  @override
  final unseenDone = 'Newly finished (not opened yet)';
  @override
  final unseenChip = 'New';
  @override
  final unseenNew = 'New session (not opened yet)';
  @override
  final unseenNewChip = 'New session';
  @override
  final tabStarting = 'Starting';
  @override
  final turnTestPass = 'passed';
  @override
  final turnTestFail = 'failed';
  @override
  final turnTestRan = 'ran';
  @override
  final turnTestNone = 'not run';
  @override
  String turnChipTip(String? test, int files) => '${test == null ? '' : 'Tests $test · '}$files files changed';
  @override
  final clearFinished = 'Clear finished';
  @override
  String treeEnded(int n) => '$n finished';

  @override
  String status(Status s) => switch (s) {
    Status.starting => 'Ready',
    Status.working => 'Working',
    Status.needsPermission => 'Needs permission',
    Status.needsInput => 'Needs input',
    Status.idle => 'Idle',
    Status.ended => 'Ended',
    Status.failed => 'Failed',
    Status.stopped => 'Stopped',
    Status.unknown => 'Unknown',
  };
}
