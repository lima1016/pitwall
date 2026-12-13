// 업데이트 준비와 적용 확인창. 업데이트 알림 말풍선(#273), 설정 창
// [업데이트]·[다시 시작해서 업데이트]·[zip 고르기…]가 같이 쓴다. 준비는 확인창 없이 백그라운드로 하고,
// 적용(서버를 다시 켜므로 owned 세션이 끝난다)은 확인창에서 [업데이트]를 눌렀을 때만 한다.

import 'package:material_ui/material_ui.dart';

import '../api/types.dart';
import '../i18n/strings.dart';
import '../state/board_controller.dart';
import '../state/notices.dart';
import '../theme/tokens.dart';
import '../update/installer.dart';
import '../update/update_controller.dart';
import 'common.dart';
import 'jira_view.dart' show openInBrowser;
import 'setup.dart';

/// 서버가 꺼지면 끝나는 세션 수: 끝나지 않은 owned 세션(모르는 origin도 센다). 종료 확인(7.2 "세션 보호")과 같은 기준.
Iterable<Session> _ending(Iterable<Session> sessions) =>
    sessions.where((s) => s.origin is! ObservedOrigin && !s.status.isFinished);

int liveOwnedSessions(Iterable<Session> sessions) => _ending(sessions).length;

/// 찾은 새 버전을 백그라운드로 내려받아 준비한다. 세션은 건드리지 않으므로 확인창이 없다.
Future<void> startUpdate(BuildContext context, UpdateController update) async {
  if (update.available == null || !update.canInstall) return;
  final notices = NoticeScope.read(context);
  await update.prepare();
  _reportFailure(notices, update);
}

/// zip을 고르면 검증·준비한다. 적용은 [confirmApply].
Future<void> pickZipUpdate(BuildContext context, UpdateController update) async {
  if (!update.canInstall || update.phase == UpdatePhase.preparing) return;
  final notices = NoticeScope.read(context);
  final String? path;
  try {
    path = await update.pickZip();
  } catch (_) {
    return;
  }
  if (path == null) return;
  await update.prepareZip(path);
  _reportFailure(notices, update);
}

/// 준비된 업데이트의 확인창을 띄우고 [업데이트]면 적용한다. 도우미를 띄우지 못하면 앱에 남아 알린다.
Future<void> confirmApply(BuildContext context, UpdateController update, BoardController board) async {
  final staged = update.staged;
  if (staged == null || !update.canInstall) return;
  final notices = NoticeScope.read(context);
  final version = staged.version;
  final ok = await showDialog<bool>(
    context: context,
    builder: (_) => ListenableBuilder(
      listenable: board,
      builder: (context, _) => UpdateConfirmDialog(
        versions: version == null ? null : '${update.current.tag}   →   ${version.tag}',
        release: version?.tag,
        ending: _ending(board.board.sessions).toList(),
        body: version != null ? L.updateConfirmBody(version.tag) : L.updateZipConfirmBody(staged.zipName ?? ''),
        // 맞는 서명(.sig) 없이 고른 zip은 한 줄 경고를 따로 보인다.
        warning: staged.verified ? null : L.updateZipUnverified,
        liveSessions: liveOwnedSessions(board.board.sessions),
      ),
    ),
  );
  if (ok != true || !identical(staged, update.staged)) return;
  await update.apply();
  _reportFailure(notices, update);
}

void _reportFailure(NoticeCenter? notices, UpdateController update) {
  final e = update.installError;
  if (e != null) {
    notices?.show(
      AppNotice(id: 'update-failed', title: L.updateInstallFailed(updateFailText(e)), tone: NoticeTone.bad),
    );
  }
}

/// 준비 실패 이유 문구.
String updateFailText(UpdateFailReason r) => switch (r) {
  UpdateFailReason.download => L.updateFailDownload,
  UpdateFailReason.checksum => L.updateFailChecksum,
  UpdateFailReason.signature => L.updateFailSignature,
  UpdateFailReason.archive => L.updateFailArchive,
  UpdateFailReason.version => L.updateFailVersion,
  UpdateFailReason.files => L.updateFailFiles,
  UpdateFailReason.launch => L.updateFailLaunch,
  UpdateFailReason.stop => L.updateFailStop,
  UpdateFailReason.swap => L.updateFailSwap,
};

/// 지난 업데이트 결과 알림 문구. 알릴 것이 없으면 null.
String? recoveredText(UpdateOutcome? o) => switch (o) {
  UpdateSucceeded(:final version) => L.updateDone(version.tag),
  final UpdateNotFinished r => '${L.updateNotFinished}. ${notFinishedHint(r)}',
  null => null,
};

/// 마치지 못한 이유 안내. 이유(`in_use`·`swap`)로 고르고, OS 오류 번호는 쓰지 않는다
/// (파일을 쥔 프로세스가 있어도 폴더 이름 바꾸기는 5를 돌려준다). 실패 때 아직 떠 있던 pitwall 프로그램이
/// 있으면 이름을 덧붙인다 (M6.8 "기록").
String notFinishedHint(UpdateNotFinished r) {
  final base = switch (r.reason) {
    'in_use' => L.updateNotFinishedInUse,
    'swap' => L.updateNotFinishedSwap,
    _ => L.updateNotFinishedOther,
  };
  return r.holders.isEmpty ? base : '$base (${L.updateNotFinishedHolders(r.holders.join(', '))})';
}

class UpdateConfirmDialog extends StatelessWidget {
  const UpdateConfirmDialog({
    super.key,
    required this.body,
    required this.liveSessions,
    this.warning,
    this.versions,
    this.release,
    this.ending = const [],
  });
  final String body;
  final String? warning, versions, release;
  final List<Session> ending;
  final int liveSessions;

  static const installKey = ValueKey('update-confirm-install');
  static const cancelKey = ValueKey('update-confirm-cancel');

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return AlertDialog(
      scrollable: true,
      clipBehavior: Clip.antiAlias,
      titlePadding: EdgeInsets.zero,
      backgroundColor: p.surface,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      title: DecoratedBox(
        decoration: const BoxDecoration(
          image: DecorationImage(
            image: AssetImage('assets/theme/circuit/dusk.webp'),
            fit: BoxFit.cover,
            alignment: Alignment.centerRight,
          ),
        ),
        child: Container(
          padding: const EdgeInsets.fromLTRB(26, 30, 26, 23),
          decoration: const BoxDecoration(gradient: LinearGradient(colors: [Color(0xdd06112b), Color(0x0006112b)])),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(L.updateConfirmTitle, style: F.title(size: 24, weight: 700, color: Colors.white)),
              if (versions != null) Text(versions!, style: F.text(size: 14, weight: 600, color: Colors.white)),
            ],
          ),
        ),
      ),
      content: SizedBox(
        width: 472,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const SizedBox(height: 16),
            if (warning == null)
              Wrap(
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 6,
                children: [
                  Icon(Icons.verified_outlined, color: p.ok, size: 17),
                  Text(L.updateVerified, style: F.text(size: 13, color: p.ok)),
                  if (release != null)
                    TextButton(
                      onPressed: () => openInBrowser(
                        'https://github.com/lima1016/pitwall/releases/tag/${Uri.encodeComponent(release!)}',
                      ),
                      child: Text(L.updateChanges),
                    ),
                ],
              ),
            Text(body, style: F.text(size: 13, color: p.fg2, height: 1.5)),
            if (warning case final w?) ...[
              const SizedBox(height: 8),
              Text(w, style: F.text(size: 13, weight: 550, color: p.bad, height: 1.5)),
            ],
            if (liveSessions > 0) ...[
              const SizedBox(height: 14),
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(color: p.bad.withValues(alpha: .08), borderRadius: BorderRadius.circular(10)),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      L.updateSessionsEnd(liveSessions),
                      style: F.text(size: 13, weight: 550, color: p.bad, height: 1.5),
                    ),
                    for (final session in ending)
                      Padding(
                        key: ValueKey('ending-${session.id}'),
                        padding: const EdgeInsets.only(top: 6),
                        child: Text(
                          '•  ${session.name}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: F.text(size: 13, color: p.fg),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        PwButton(
          key: cancelKey,
          label: L.noticeLater,
          kind: ButtonKind.secondary,
          onPressed: () => Navigator.of(context).pop(false),
        ),
        SetupAction(L.updateApply, () => Navigator.of(context).pop(true), key: installKey, primary: true),
      ],
    );
  }
}

/// 지난 업데이트 결과를 앱이 뜬 뒤 한 번 알린다.
class RecoveredUpdateNotice extends StatefulWidget {
  const RecoveredUpdateNotice({super.key, required this.update, required this.child});
  final UpdateController update;
  final Widget child;

  @override
  State<RecoveredUpdateNotice> createState() => _RecoveredUpdateNoticeState();
}

class _RecoveredUpdateNoticeState extends State<RecoveredUpdateNotice> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final outcome = widget.update.takeRecoveredNotice();
      final text = recoveredText(outcome);
      if (text == null) return;
      NoticeScope.read(context)?.show(
        AppNotice(
          id: 'update-recovered',
          title: text,
          tone: outcome is UpdateSucceeded ? NoticeTone.ok : NoticeTone.bad,
        ),
      );
    });
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// 새 버전 알림 (#273, U2): 머리 줄 알약 대신 알림 말풍선 한 번. 새 버전이 보이면 "v0.6.3 업데이트 [받기] [나중에]",
/// 받아 두면 "다시 시작하면 바뀝니다 [다시 시작해서 업데이트] [나중에]". 같은 단계는 한 번만 띄운다(닫으면 다시 안 뜬다).
/// 그 뒤에는 사이드바 ⚙의 점([SettingsButton])과 설정 [업데이트] 칸에 남는다.
class UpdateAvailableNotice extends StatefulWidget {
  const UpdateAvailableNotice({super.key, required this.update, required this.board, required this.child});
  final UpdateController update;
  final BoardController board;
  final Widget child;

  static const id = 'update';

  @override
  State<UpdateAvailableNotice> createState() => _UpdateAvailableNoticeState();
}

class _UpdateAvailableNoticeState extends State<UpdateAvailableNotice> {
  /// 이미 띄운 단계(`available:v0.6.3`, `ready:v0.6.3`).
  final _shown = <String>{};
  String? _stage;

  @override
  void initState() {
    super.initState();
    widget.update.addListener(_onChange);
    WidgetsBinding.instance.addPostFrameCallback((_) => _onChange());
  }

  @override
  void didUpdateWidget(UpdateAvailableNotice old) {
    super.didUpdateWidget(old);
    if (old.update != widget.update) {
      old.update.removeListener(_onChange);
      widget.update.addListener(_onChange);
    }
  }

  @override
  void dispose() {
    widget.update.removeListener(_onChange);
    super.dispose();
  }

  void _onChange() {
    if (!mounted) return;
    final notices = NoticeScope.read(context);
    if (notices == null) return;
    final u = widget.update;
    final available = u.canInstall ? u.available : null;
    final staged = u.canInstall ? u.staged : null;
    final stage = staged != null
        ? 'ready:${staged.version?.tag ?? staged.zipName}'
        : available != null
        ? 'available:${available.tag}'
        : null;
    if (stage == _stage) return;
    _stage = stage;
    if (stage == null || !_shown.add(stage)) {
      // 단계가 지났다(받는 중·실패·최신): 남아 있던 말풍선을 내린다.
      notices.close(UpdateAvailableNotice.id);
      return;
    }
    final later = NoticeAction(L.noticeLater, id: 'later', () {});
    notices.show(
      staged != null
          ? AppNotice(
              id: UpdateAvailableNotice.id,
              title: staged.version != null ? L.updateReady(staged.version!.tag) : L.updateReadyZip,
              actions: [
                NoticeAction(L.updateApply, id: 'apply', primary: true, () => confirmApply(context, u, widget.board)),
                later,
              ],
            )
          : AppNotice(
              id: UpdateAvailableNotice.id,
              title: L.updatePill(available!.tag),
              actions: [
                NoticeAction(L.updateDownload, id: 'download', primary: true, () => startUpdate(context, u)),
                later,
              ],
            ),
    );
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// 업데이트를 기다리는 중인지 (새 버전이 있거나 받아 둠). 사이드바 ⚙의 점과, 누르면 설정 [업데이트] 칸을 여는 데 쓴다.
bool updatePending(UpdateController? u) => u != null && u.canInstall && (u.available != null || u.staged != null);
