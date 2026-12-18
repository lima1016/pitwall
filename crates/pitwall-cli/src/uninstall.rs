//! `pitwall uninstall-app` (DESIGN.md M6.10 "`pitwall uninstall-app`"). PowerShell 없이 제거한다.
//!
//! 설정 > 앱 > pitwall > 제거가 `"<dest>\pitwall.exe" uninstall-app`을 부른다. 설치 폴더 안의 exe로는
//! 그 폴더를 지울 수 없으므로, 처음 실행은 자신을 `%TEMP%`로 복사해 `--target <dest>`로 띄우고 끝난다.
//! 사본이 진행 창을 띄우고 4단계를 한다. 끝나면 사본은 스스로 지워지게 걸어 둔다.
//! `~/.pitwall`에서는 hook 실행 파일 사본(`bin/`)·`logs/`·다시 만드는 파일만 지우고, 설정과 기록
//! (`config.toml`, `sessions.json`, 계정·Jira 파일, `%APPDATA%\pitwall`)은 남긴다.

use crate::procs::{self, Holder};
use crate::progress::model::{Action, Event, FAIL_ACTIONS, LaneState, Report, Status};
use crate::progress::text::{Job, Lang};
use crate::progress::{self, Control};
use crate::release_files::{self, DATA_DIR};
use std::fs;
use std::io::{self, Write};
use std::path::{Path, PathBuf};
use std::time::Duration;

/// 못 지운 파일을 다시 지워 보는 간격과 횟수(10초).
pub const RETRY_EVERY: Duration = Duration::from_millis(500);
pub const RETRIES: u32 = 20;

/// 앱이 있어야 하는 파일. 둘 다 없으면 pitwall 설치 폴더가 아니라고 보고 지우지 않는다.
pub const REQUIRED: [&str; 2] = ["pitwall.exe", "pitwall_app.exe"];

/// 제거 등록 키 (`HKCU\` 아래).
#[cfg_attr(not(windows), allow(dead_code))]
pub const UNINSTALL_KEY: &str = r"Software\Microsoft\Windows\CurrentVersion\Uninstall\pitwall";

/// uninstall.log 상한. 넘으면 `.1` 하나로 돌린다.
const LOG_MAX: u64 = 256 * 1024;

const STEP_CLOSE: usize = 0;
const STEP_HOOKS: usize = 1;
const STEP_LINKS: usize = 2;
const STEP_FILES: usize = 3;

/// 제거가 하는 바깥일. 테스트는 임시 폴더와 가짜를 쓴다.
pub trait Ops {
    /// 실행 파일이 `dir` 바로 안에 있는 프로세스(하위 폴더의 다른 pitwall은 빼낸다).
    fn running(&mut self, dir: &Path) -> Vec<Holder>;
    /// Claude Code 설정에서 pitwall 항목만 지운다. 바꿨으면 Ok(true).
    fn remove_hooks(&mut self, exe: &Path) -> Result<bool, String>;
    /// 지울 바로가기 후보(있으면 지운다).
    fn shortcuts(&self) -> Vec<PathBuf>;
    /// 설정 > 앱 등록을 지운다. 지웠거나 원래 없으면 true.
    fn remove_registration(&mut self) -> bool;
    fn remove_file(&mut self, path: &Path) -> io::Result<()>;
    fn sleep(&mut self, d: Duration);
    /// uninstall.log를 둘 폴더. 모르면 None.
    fn log_dir(&self) -> Option<PathBuf>;
    /// pitwall 홈(`~/.pitwall`). 모르면 None.
    fn pitwall_home(&self) -> Option<PathBuf>;
}

/// pitwall 홈에서 제거 때 지우는 파일. 나머지(설정·기록)는 남긴다. 폴더는 비었을 때만 지운다
/// (`PITWALL_HOME`이 넓은 폴더면 남의 `bin\`·`logs\`가 있을 수 있다).
const HOME_FILES: [&str; 3] = ["session-hooks.json", "runtime.json", "server.lock"];
/// `logs/` 안의 서버 로그와 돌린 것.
const LOG_FILES: [&str; 2] = ["server.log", "server.log.1"];
/// `bin/` 안의 hook exe 사본 이름. 교체하다 남은 `<이름>.<숫자>.new`/`.old`도 지운다.
const HOOK_EXE: &str = if cfg!(windows) {
    "pitwall-hook.exe"
} else {
    "pitwall-hook"
};

/// `%TEMP%`에 만드는 자기 사본 이름: `pitwall-uninstall-<pid>.exe`.
const COPY_PREFIX: &str = "pitwall-uninstall-";

/// 있는 파일마다 pitwall hook만 지운다(Claude Code `settings.json`, Codex `hooks.json`). 하나라도 바꿨으면 Ok(true).
/// 없는 파일은 만들지 않는다. 첫 오류에서 멈춘다.
fn remove_hooks_in(files: &[PathBuf], exe: &Path) -> Result<bool, String> {
    let mut changed = false;
    for file in files.iter().filter(|f| f.exists()) {
        changed |= crate::init::apply_for(file, exe, true, pitwall_core::agent::Agent::Claude)
            .map(|a| a.changed)
            .map_err(|e| e.to_string())?;
    }
    Ok(changed)
}

struct SystemOps;

impl Ops for SystemOps {
    fn running(&mut self, dir: &Path) -> Vec<Holder> {
        procs::running_in(dir)
    }
    fn remove_hooks(&mut self, exe: &Path) -> Result<bool, String> {
        let files: Vec<PathBuf> = pitwall_core::paths::claude_user_settings()
            .into_iter()
            .chain(crate::init::codex_hooks_target(
                pitwall_core::paths::codex_home(),
            ))
            .collect();
        remove_hooks_in(&files, exe)
    }
    fn shortcuts(&self) -> Vec<PathBuf> {
        sys::shortcut_dirs()
            .into_iter()
            .map(|d| d.join("pitwall.lnk"))
            .collect()
    }
    fn remove_registration(&mut self) -> bool {
        sys::remove_registration()
    }
    fn remove_file(&mut self, path: &Path) -> io::Result<()> {
        remove_entry(path)
    }
    fn sleep(&mut self, d: Duration) {
        std::thread::sleep(d);
    }
    fn log_dir(&self) -> Option<PathBuf> {
        progress::logs_dir()
    }
    fn pitwall_home(&self) -> Option<PathBuf> {
        Some(pitwall_core::paths::pitwall_home())
    }
}

#[cfg(windows)]
mod sys {
    use std::path::PathBuf;
    use winsafe::{self as w, co};

    /// 시작 메뉴 Programs와 바탕화면(OneDrive로 옮겨진 경우도 Windows가 알려 준 곳).
    pub fn shortcut_dirs() -> Vec<PathBuf> {
        [&co::KNOWNFOLDERID::Programs, &co::KNOWNFOLDERID::Desktop]
            .into_iter()
            .filter_map(|id| w::SHGetKnownFolderPath(id, co::KF::DEFAULT, None).ok())
            .map(PathBuf::from)
            .collect()
    }

    pub fn remove_registration() -> bool {
        match w::HKEY::CURRENT_USER.RegDeleteTree(Some(super::UNINSTALL_KEY)) {
            Ok(()) => true,
            Err(e) => e == co::ERROR::FILE_NOT_FOUND,
        }
    }
}

#[cfg(not(windows))]
mod sys {
    use std::path::PathBuf;
    pub fn shortcut_dirs() -> Vec<PathBuf> {
        Vec::new()
    }
    pub fn remove_registration() -> bool {
        true
    }
}

/// 명령 진입점. `--target`이 없으면 사본을 만들어 띄우고 끝난다.
pub fn run(target: Option<&Path>) -> std::process::ExitCode {
    let ok = match target {
        None => relaunch_from_temp(),
        Some(t) => run_copy(t),
    };
    if ok {
        std::process::ExitCode::SUCCESS
    } else {
        std::process::ExitCode::FAILURE
    }
}

/// 설치 폴더 안 exe → `%TEMP%\pitwall-uninstall-<pid>.exe`로 복사해 `--target <dest>`로 띄운다.
fn relaunch_from_temp() -> bool {
    let Ok(me) = std::env::current_exe() else {
        return false;
    };
    let Some(dest) = me.parent() else {
        return false;
    };
    remove_old_copies(&std::env::temp_dir());
    let copy = std::env::temp_dir().join(format!("{COPY_PREFIX}{}.exe", std::process::id()));
    if fs::copy(&me, &copy).is_err() {
        return false;
    }
    let mut cmd = std::process::Command::new(&copy);
    cmd.arg("uninstall-app").arg("--target").arg(dest);
    cmd.current_dir(std::env::temp_dir());
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        // DETACHED_PROCESS: 사본에 콘솔 창을 붙이지 않는다.
        cmd.creation_flags(0x0000_0008);
    }
    cmd.spawn().is_ok()
}

/// 앞 제거가 남긴 `pitwall-uninstall-<숫자>.exe`를 지운다. 아직 도는 사본은 잠겨 있어 실패하고 남는다.
pub fn remove_old_copies(temp: &Path) {
    let Ok(entries) = fs::read_dir(temp) else {
        return;
    };
    for e in entries.flatten() {
        let name = e.file_name().to_string_lossy().into_owned();
        let pid = name
            .strip_prefix(COPY_PREFIX)
            .and_then(|r| r.strip_suffix(".exe"));
        if pid.is_some_and(|p| !p.is_empty() && p.bytes().all(|c| c.is_ascii_digit()))
            && e.file_type().is_ok_and(|t| t.is_file())
        {
            let _ = fs::remove_file(e.path());
        }
    }
}

/// 이 사본이 끝난 뒤 지워지게 한다: 창 없는 `cmd`가 2초쯤 기다렸다가 지운다(관리자 권한 없이 된다).
/// 실패하면 다음 제거가 `remove_old_copies`로 지운다.
fn schedule_self_delete(me: &Path) {
    #[cfg(windows)]
    {
        let _ = self_delete_command(me, 3).spawn();
    }
    #[cfg(not(windows))]
    let _ = me;
}

/// `pings`번 ping(약 1초씩)으로 기다렸다가 `path`를 지우는 창 없는 `cmd`. 경로는 환경 변수로 넘긴다:
/// 명령줄에 넣으면 `%`가 든 경로를 cmd가 변수로 펼친다. 펼친 값은 다시 펼치지 않고, 따옴표 안이라
/// `&`·`^`도 그대로다(지연 확장은 `/v:off`로 끈다).
#[cfg(windows)]
fn self_delete_command(path: &Path, pings: u32) -> std::process::Command {
    use std::os::windows::process::CommandExt;
    let mut cmd = pitwall_core::process::command("cmd.exe");
    cmd.env("PITWALL_DELETE", path);
    cmd.raw_arg(format!(
        "/d /v:off /c ping -n {pings} 127.0.0.1 >nul & del /f /q \"%PITWALL_DELETE%\""
    ));
    cmd.current_dir(std::env::temp_dir());
    cmd.stdin(std::process::Stdio::null())
        .stdout(std::process::Stdio::null())
        .stderr(std::process::Stdio::null());
    cmd
}

/// 사본만 받는 `--target` 검사: 이 exe가 `%TEMP%` 안에서 돌고, 대상에 pitwall 실행 파일 둘이 다 있어야 한다.
pub fn target_is_safe(me: &Path, temp: &Path, target: &Path) -> bool {
    procs::is_under(&me.to_string_lossy(), temp)
        && !procs::is_under(&target.to_string_lossy(), temp)
        && (REQUIRED.iter().all(|f| target.join(f).is_file())
            || (update_was_cut(target) && REQUIRED.iter().any(|f| target.join(f).is_file())))
}

/// 업데이트가 끊긴 폴더(`<target>.update\moving`). 앱이 먼저 빠져 있을 수 있다.
fn update_was_cut(target: &Path) -> bool {
    crate::update::work_dir(target).is_some_and(|w| w.join(crate::update::MOVING).is_file())
}

fn run_copy(target: &Path) -> bool {
    let Ok(me) = std::env::current_exe() else {
        return false;
    };
    if !target_is_safe(&me, &std::env::temp_dir(), target) {
        return false;
    }
    let lang = progress::app_settings_file()
        .map(|p| Lang::from_app_settings(&p, progress::system_is_korean()))
        .unwrap_or(Lang::En);
    let job = Job::Uninstall {
        folder: target.to_string_lossy().into_owned(),
    };
    let target = target.to_path_buf();
    let done = std::sync::Arc::new(std::sync::atomic::AtomicBool::new(false));
    let done2 = done.clone();
    progress::run(&job, lang, move |ctl| {
        let ok = confirm(ctl) && drive(&target, &mut SystemOps, ctl);
        done2.store(ok, std::sync::atomic::Ordering::SeqCst);
    });
    schedule_self_delete(&me);
    done.load(std::sync::atomic::Ordering::SeqCst)
}

fn confirm(ctl: &dyn Control) -> bool {
    ctl.send(Event::Finish {
        actions: vec![Action::Close, Action::Remove],
        close_after: None,
    });
    if ctl.wait_action() != Action::Remove {
        return false;
    }
    ctl.send(Event::Reset);
    true
}

/// 제거하고, 끝나면 [닫기]를 기다린다. 실패면 [다시 시도]도 받는다. 다 지웠으면 true.
pub fn drive(target: &Path, ops: &mut impl Ops, ctl: &dyn Control) -> bool {
    loop {
        let Err(reason) = uninstall(target, ops, ctl) else {
            ctl.send(Event::Status(Some(Status::Removed)));
            ctl.send(Event::Finish {
                actions: vec![Action::Close],
                close_after: None,
            });
            ctl.wait_action();
            ctl.close();
            return true;
        };
        ctl.send(Event::Status(Some(reason)));
        ctl.send(Event::Finish {
            actions: FAIL_ACTIONS.to_vec(),
            close_after: None,
        });
        match ctl.wait_action() {
            Action::Retry => ctl.send(Event::Reset),
            _ => {
                ctl.close();
                return false;
            }
        }
    }
}

fn lane(report: &dyn Report, index: usize, state: LaneState, meta: impl Into<String>) {
    report.send(Event::Lane {
        index,
        state,
        meta: meta.into(),
    });
}

/// 기록: 진행 창([기록 복사])과 uninstall.log.
struct Log<'a> {
    lines: Vec<String>,
    report: &'a dyn Report,
}

impl Log<'_> {
    fn line(&mut self, text: &str) {
        let at = jiff::Timestamp::now().strftime("%Y-%m-%dT%H:%M:%S%.3fZ");
        let line = format!("{at} {text}");
        self.report.log(&line);
        self.lines.push(line);
    }

    fn keep(&self, dir: Option<PathBuf>) {
        let Some(dir) = dir else { return };
        if fs::create_dir_all(&dir).is_err() {
            return;
        }
        let path = dir.join("uninstall.log");
        if fs::metadata(&path).is_ok_and(|m| m.len() > LOG_MAX) {
            let _ = fs::rename(&path, dir.join("uninstall.log.1"));
        }
        if let Ok(mut f) = fs::OpenOptions::new().create(true).append(true).open(&path) {
            for l in &self.lines {
                let _ = writeln!(f, "{l}");
            }
        }
    }
}

/// 4단계를 한다. 중단한 단계와 이유를 진행 창에 알린다.
pub fn uninstall(target: &Path, ops: &mut impl Ops, report: &dyn Report) -> Result<(), Status> {
    let mut log = Log {
        lines: Vec::new(),
        report,
    };
    log.line("uninstall start");

    let log_dir = ops.log_dir();
    let fail = |log: &mut Log<'_>, step, reason| {
        lane(report, step, LaneState::Fail, "");
        log.line(&format!("uninstall failed {reason:?}"));
        log.keep(log_dir.clone());
        Err(reason)
    };
    lane(report, STEP_CLOSE, LaneState::Run, "");
    if ops
        .running(target)
        .iter()
        .any(|h| release_files::is_own_exe(&h.name))
    {
        return fail(&mut log, STEP_CLOSE, Status::StillRunning);
    }
    let Ok(owned) = release_files::owned(target) else {
        return fail(&mut log, STEP_CLOSE, Status::ManifestFailed);
    };
    // 바로가기와 등록 정보를 지우기 전에 설치 파일을 빠짐없이 읽을 수 있는지 확인한다.
    let owned_data = owned.contains(&DATA_DIR);
    let Ok(mut files) = install_files(target, &owned) else {
        return fail(&mut log, STEP_CLOSE, Status::ManifestFailed);
    };
    lane(report, STEP_CLOSE, LaneState::Done, "");

    lane(report, STEP_HOOKS, LaneState::Run, "");
    match ops.remove_hooks(&target.join("pitwall.exe")) {
        Ok(changed) => {
            log.line(&format!("hooks changed={changed}"));
        }
        Err(e) => {
            log.line(&format!(
                "hooks failed {}",
                e.chars().take(120).collect::<String>()
            ));
            return fail(&mut log, STEP_HOOKS, Status::DisconnectFailed);
        }
    };
    lane(report, STEP_HOOKS, LaneState::Done, "");

    // 3. 바로가기·앱 등록.
    lane(report, STEP_LINKS, LaneState::Run, "");
    let mut links = 0;
    for l in ops.shortcuts() {
        if l.try_exists().unwrap_or(true) {
            if !l.is_file() || ops.remove_file(&l).is_err() {
                return fail(&mut log, STEP_LINKS, Status::RegistrationFailed);
            }
            links += 1;
        }
    }
    let reg = ops.remove_registration();
    log.line(&format!("shortcuts removed={links} registration={reg}"));
    if !reg {
        return fail(&mut log, STEP_LINKS, Status::RegistrationFailed);
    }
    lane(report, STEP_LINKS, LaneState::Done, "");

    // 4. 설치 폴더: 릴리스 파일을 하나씩 지우며 막대를 채운다. 남은 파일은 다시 해 본다.

    // 목록은 다른 파일이 모두 사라진 뒤에만 지운다.
    let manifest = target.join(release_files::MANIFEST);
    let has_manifest = files.contains(&manifest);
    files.retain(|f| f != &manifest);
    let total = files.len() as u32 + u32::from(has_manifest);
    let mut left: Vec<PathBuf> = Vec::new();
    for (i, f) in files.iter().enumerate() {
        if ops.remove_file(f).is_err() {
            left.push(f.clone());
        }
        report.send(Event::Count {
            index: STEP_FILES,
            done: (i + 1) as u32 - left.len() as u32,
            total,
        });
    }
    let mut tries = 0;
    while !left.is_empty() && tries < RETRIES {
        tries += 1;
        // 업데이트 창처럼 오른쪽에는 다시 시도 횟수만 쓴다(좁은 칸에 들어가게).
        lane(
            report,
            STEP_FILES,
            LaneState::Wait,
            format!("{tries}/{RETRIES}"),
        );
        if tries == 1 {
            report.send(Event::Status(Some(Status::Waiting)));
        }
        ops.sleep(RETRY_EVERY);
        left.retain(|f| ops.remove_file(f).is_err());
    }
    if left.is_empty() {
        let Ok(files) = install_files(target, &owned) else {
            return fail(&mut log, STEP_FILES, Status::ManifestFailed);
        };
        left.extend(files.into_iter().filter(|f| *f != manifest));
    }
    if left.is_empty() && has_manifest && ops.remove_file(&manifest).is_err() {
        left.push(manifest);
    }
    if owned_data {
        remove_empty_dirs(&target.join(DATA_DIR));
    }
    remove_work_dir(target);
    // 사용자가 둔 파일이 있으면 폴더를 남긴다.
    let _ = fs::remove_dir(target);
    if let Some(home) = ops.pitwall_home() {
        let removed = clean_home(&home, ops);
        log.line(&format!("home removed={removed}"));
    }
    let remaining = left.len() as u32;
    if remaining == 0 {
        if tries > 0 {
            report.send(Event::Status(None));
        }
        log.line(&format!("files removed={total}"));
        lane(
            report,
            STEP_FILES,
            LaneState::Done,
            format!("{total}/{total}"),
        );
    } else {
        log.line(&format!(
            "files left={remaining} of {total} retries={tries}"
        ));
        lane(
            report,
            STEP_FILES,
            LaneState::Fail,
            format!("{}/{}", total - remaining, total),
        );
    }
    log.line(if remaining == 0 {
        "uninstall ok"
    } else {
        "uninstall failed"
    });
    log.keep(ops.log_dir());
    if remaining == 0 {
        Ok(())
    } else {
        Err(Status::FilesLeft { count: remaining })
    }
}

/// pitwall 홈에서 pitwall이 만든 이름의 파일만 지운다: `HOME_FILES`, `logs/`의 `LOG_FILES`, 그리고
/// 연결 해제 뒤 `bin/`의 hook exe 사본(남은 `.new`/`.old` 포함). `bin/`·`logs/`는 비었을 때만 지운다.
/// 실패는 건너뛴다(설치 폴더 수에 안 넣음). 지운 파일 수.
fn clean_home(home: &Path, ops: &mut impl Ops) -> u32 {
    let mut files: Vec<PathBuf> = HOME_FILES.iter().map(|f| home.join(f)).collect();
    let logs = home.join("logs");
    files.extend(LOG_FILES.iter().map(|f| logs.join(f)));
    let bin = home.join("bin");
    files.push(bin.join(HOOK_EXE));
    files.extend(
        fs::read_dir(&bin)
            .into_iter()
            .flatten()
            .flatten()
            .filter(|e| is_hook_leftover(&e.file_name().to_string_lossy()))
            .map(|e| e.path()),
    );
    let mut removed = 0;
    for f in files {
        // 링크·폴더는 건드리지 않는다(링크 너머를 지우지 않게).
        if fs::symlink_metadata(&f).is_ok_and(|m| m.is_file()) && ops.remove_file(&f).is_ok() {
            removed += 1;
        }
    }
    for dir in [bin, logs] {
        let _ = fs::remove_dir(dir);
    }
    removed
}

/// `pitwall-hook.exe.<pid>.<시각>.new`/`.old` (`hook_exe.rs`가 교체하다 남긴 것).
fn is_hook_leftover(name: &str) -> bool {
    let Some(rest) = name
        .strip_prefix(HOOK_EXE)
        .and_then(|r| r.strip_prefix('.'))
    else {
        return false;
    };
    let stamp = rest
        .strip_suffix(".new")
        .or_else(|| rest.strip_suffix(".old"));
    stamp.is_some_and(|s| !s.is_empty() && s.bytes().all(|c| c.is_ascii_digit() || c == b'.'))
}

/// 설치 폴더에서 지울 파일: pitwall 것(`release_files::owned`: 설치 목록 ∩ 릴리스 이름) 중 있는 파일과
/// (pitwall 것이면) `data` 아래 전부.
/// 다른 파일·폴더는 남긴다. 링크는 링크 자체만.
fn install_files(target: &Path, owned: &[&str]) -> io::Result<Vec<PathBuf>> {
    let mut out = Vec::new();
    for &name in owned {
        let p = target.join(name);
        match fs::symlink_metadata(&p) {
            Ok(m) if m.is_dir() => {
                if name == DATA_DIR {
                    out.extend(list_files(&p)?);
                } else {
                    return Err(io::Error::from(io::ErrorKind::InvalidData));
                }
            }
            Ok(_) => out.push(p),
            Err(e) if e.kind() == io::ErrorKind::NotFound => {}
            Err(e) => return Err(e),
        }
    }
    out.sort();
    Ok(out)
}

/// 업데이트 작업 폴더 `<target>.update`를 지운다. pitwall이 만든 것(`moving`·`apply.exe`·`pending.json`)일 때만.
/// 링크는 따라가지 않는다(`remove_dir_all`은 링크 자체만 지운다).
fn remove_work_dir(target: &Path) {
    let Some(work) = crate::update::work_dir(target) else {
        return;
    };
    if !fs::symlink_metadata(&work).is_ok_and(|m| m.is_dir()) {
        return;
    }
    // 앱의 ownsUpdateWork와 같은 범위만 허용한다. 제거는 중단된 교체도 정리할 수 있다.
    let Ok(entries) = fs::read_dir(&work) else {
        return;
    };
    for entry in entries {
        let Ok(entry) = entry else {
            return;
        };
        let Ok(kind) = entry.file_type() else {
            return;
        };
        match entry.file_name().to_str() {
            Some("new" | "old") if kind.is_dir() => {}
            Some(
                ".pitwall-update"
                | "pending.json"
                | "result.json"
                | "apply.exe"
                | "apply.log"
                | "package.zip"
                | "verified.zip"
                | "verified.sig"
                | "applying"
                | crate::update::MOVING,
            ) if kind.is_file() => {}
            _ => return,
        }
    }
    let marked = fs::read(work.join(".pitwall-update")).is_ok_and(|v| v == b"pitwall");
    let legacy = work.join("pending.json").is_file() && work.join("apply.exe").is_file();
    let interrupted = work.join(crate::update::MOVING).is_file() && work.join("old").is_dir();
    if marked || legacy || interrupted {
        let _ = fs::remove_dir_all(&work);
    }
}

/// `dir` 아래 파일 전부(깊은 것부터 순서는 상관없다). 링크는 따라가지 않고 링크 자체를 지운다.
fn list_files(dir: &Path) -> io::Result<Vec<PathBuf>> {
    let mut out = Vec::new();
    let mut stack = vec![dir.to_path_buf()];
    while let Some(d) = stack.pop() {
        for e in fs::read_dir(&d)? {
            let entry = e?;
            if entry.file_type()?.is_dir() {
                stack.push(entry.path());
            } else {
                out.push(entry.path());
            }
        }
    }
    out.sort();
    Ok(out)
}

/// 파일이나 링크를 지운다. 폴더 링크(정션)는 `remove_file`로 안 지워져 링크 자체만 `remove_dir`로 지운다.
fn remove_entry(path: &Path) -> io::Result<()> {
    fs::remove_file(path).or_else(|e| {
        if fs::symlink_metadata(path).is_ok_and(|m| m.file_type().is_symlink()) {
            fs::remove_dir(path).map_err(|_| e)
        } else {
            Err(e)
        }
    })
}

/// 빈 폴더를 아래부터 지운다(파일이 남은 폴더는 그대로 둔다). 링크(정션)는 따라 들어가지 않는다.
fn remove_empty_dirs(dir: &Path) {
    if !fs::symlink_metadata(dir).is_ok_and(|m| m.is_dir()) {
        return;
    }
    if let Ok(entries) = fs::read_dir(dir) {
        for e in entries.flatten() {
            if e.file_type().is_ok_and(|t| t.is_dir()) {
                remove_empty_dirs(&e.path());
            }
        }
    }
    let _ = fs::remove_dir(dir);
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::HashMap;
    use std::sync::Mutex;

    struct FakeOps {
        running: Vec<Holder>,
        hooks: Result<bool, String>,
        links: Vec<PathBuf>,
        registration: bool,
        registration_blocked: bool,
        /// 파일 이름 → 이만큼 지우기를 실패시킨다.
        stuck: HashMap<String, u32>,
        sleeps: u32,
        log_dir: Option<PathBuf>,
        home: Option<PathBuf>,
    }

    impl FakeOps {
        fn new() -> Self {
            FakeOps {
                running: Vec::new(),
                hooks: Ok(true),
                links: Vec::new(),
                registration: false,
                registration_blocked: false,
                stuck: HashMap::new(),
                sleeps: 0,
                log_dir: None,
                home: None,
            }
        }
    }

    impl Ops for FakeOps {
        fn running(&mut self, _root: &Path) -> Vec<Holder> {
            self.running.clone()
        }
        fn remove_hooks(&mut self, _exe: &Path) -> Result<bool, String> {
            self.hooks.clone()
        }
        fn shortcuts(&self) -> Vec<PathBuf> {
            self.links.clone()
        }
        fn remove_registration(&mut self) -> bool {
            if self.registration_blocked {
                return false;
            }
            self.registration = true;
            true
        }
        fn remove_file(&mut self, path: &Path) -> io::Result<()> {
            let name = path.file_name().unwrap().to_string_lossy().into_owned();
            if let Some(n) = self.stuck.get_mut(&name)
                && *n > 0
            {
                *n -= 1;
                return Err(io::Error::from_raw_os_error(32));
            }
            remove_entry(path)
        }
        fn sleep(&mut self, _d: Duration) {
            self.sleeps += 1;
        }
        fn log_dir(&self) -> Option<PathBuf> {
            self.log_dir.clone()
        }
        fn pitwall_home(&self) -> Option<PathBuf> {
            self.home.clone()
        }
    }

    #[derive(Default)]
    struct Rec {
        events: Mutex<Vec<Event>>,
        answers: Mutex<Vec<Action>>,
        closed: Mutex<u32>,
    }

    impl Report for Rec {
        fn send(&self, event: Event) {
            self.events.lock().unwrap().push(event);
        }
    }

    impl Control for Rec {
        fn wait_action(&self) -> Action {
            let mut a = self.answers.lock().unwrap();
            if a.is_empty() {
                Action::Close
            } else {
                a.remove(0)
            }
        }
        fn close(&self) {
            *self.closed.lock().unwrap() += 1;
        }
    }

    impl Rec {
        fn events(&self) -> Vec<Event> {
            self.events.lock().unwrap().clone()
        }
    }

    /// 설치 폴더 흉내: exe 둘, data 폴더 파일 셋.
    fn install() -> (tempfile::TempDir, PathBuf) {
        let tmp = tempfile::tempdir().unwrap();
        let dest = tmp.path().join("Programs").join("pitwall");
        fs::create_dir_all(dest.join("data").join("flutter_assets")).unwrap();
        for f in REQUIRED {
            fs::write(dest.join(f), "x").unwrap();
        }
        fs::write(dest.join("data").join("app.so"), "x").unwrap();
        fs::write(dest.join("data").join("icudtl.dat"), "x").unwrap();
        fs::write(dest.join("data").join("flutter_assets").join("a.json"), "x").unwrap();
        (tmp, dest)
    }

    #[test]
    fn removes_everything_and_reports_count() {
        let (tmp, dest) = install();
        let link = tmp.path().join("pitwall.lnk");
        fs::write(&link, "lnk").unwrap();
        let mut ops = FakeOps::new();

        ops.links = vec![link.clone(), tmp.path().join("missing.lnk")];
        let rec = Rec::default();
        assert_eq!(uninstall(&dest, &mut ops, &rec), Ok(()));
        assert!(!dest.exists(), "설치 폴더가 통째로 사라진다");
        assert!(!link.exists());
        assert!(ops.registration);
        let counts: Vec<(u32, u32)> = rec
            .events()
            .into_iter()
            .filter_map(|e| match e {
                Event::Count { done, total, .. } => Some((done, total)),
                _ => None,
            })
            .collect();
        assert_eq!(
            counts,
            vec![(1, 5), (2, 5), (3, 5), (4, 5), (5, 5)],
            "지운 파일 수만큼 찬다"
        );
        assert!(rec.events().contains(&Event::Lane {
            index: STEP_FILES,
            state: LaneState::Done,
            meta: "5/5".into()
        }));
    }

    /// zip을 다운로드 폴더에 풀었거나 `PITWALL_INSTALL_DIR`이 넓은 폴더면 남의 파일이 섞여 있다.
    /// 릴리스 이름만 지우고, 남의 파일·폴더(빈 폴더 포함)와 설치 폴더는 남긴다.
    #[test]
    fn removes_only_release_files_and_keeps_user_files() {
        let (_tmp, dest) = install();
        let ours = [
            dest.join("pitwall-hook.exe"),
            dest.join("flutter_windows.dll"),
            dest.join("msvcp140.dll"),
            dest.join("vcruntime140.dll"),
            dest.join("vcruntime140_1.dll"),
            dest.join("conpty.dll"),
            dest.join("OpenConsole.exe"),
            dest.join("LICENSE"),
            dest.join("uninstall.ps1"),
        ];
        let theirs = [
            dest.join("report.docx"),
            dest.join("other.dll"),
            dest.join("photos").join("a.jpg"),
            dest.join("data-backup").join("b.txt"),
        ];
        for f in ours.iter().chain(&theirs) {
            fs::create_dir_all(f.parent().unwrap()).unwrap();
            fs::write(f, "x").unwrap();
        }
        let empty = dest.join("empty");
        fs::create_dir_all(&empty).unwrap();
        let mut ops = FakeOps::new();
        ops.running = vec![Holder {
            name: "tool.exe".into(),
            pid: 7,
        }];
        assert_eq!(uninstall(&dest, &mut ops, &Rec::default()), Ok(()));
        for f in ours.iter().chain(REQUIRED.map(|f| dest.join(f)).iter()) {
            assert!(!f.exists(), "{}", f.display());
        }
        assert!(!dest.join("data").exists());
        for f in &theirs {
            assert!(f.exists(), "{}", f.display());
        }
        assert!(empty.is_dir(), "남의 빈 폴더도 남긴다");
        assert!(dest.is_dir(), "남은 것이 있으면 폴더도 남긴다");
    }

    #[test]
    fn retries_stuck_files_then_succeeds() {
        let (_tmp, dest) = install();
        let mut ops = FakeOps::new();
        ops.stuck.insert("app.so".into(), 3);
        let rec = Rec::default();
        assert_eq!(uninstall(&dest, &mut ops, &rec), Ok(()));
        assert_eq!(ops.sleeps, 3);
        assert!(!dest.exists());
        assert!(rec.events().contains(&Event::Status(Some(Status::Waiting))));
        assert!(
            rec.events().contains(&Event::Status(None)),
            "되면 기다리는 중을 지운다"
        );
    }

    #[test]
    fn reports_files_left_and_keeps_them() {
        let (_tmp, dest) = install();
        let mut ops = FakeOps::new();
        ops.stuck.insert("app.so".into(), u32::MAX);
        ops.stuck.insert("icudtl.dat".into(), u32::MAX);
        let rec = Rec::default();
        assert_eq!(
            uninstall(&dest, &mut ops, &rec),
            Err(Status::FilesLeft { count: 2 })
        );
        assert_eq!(ops.sleeps, RETRIES);
        assert!(
            dest.join("data").join("app.so").is_file(),
            "못 지운 파일은 남는다"
        );
        assert!(!dest.join("pitwall.exe").exists(), "나머지는 지운다");
        assert!(
            !dest.join("data").join("flutter_assets").exists(),
            "빈 폴더도 지운다"
        );
        assert!(rec.events().contains(&Event::Lane {
            index: STEP_FILES,
            state: LaneState::Fail,
            meta: "3/5".into()
        }));
    }

    #[test]
    fn hook_failure_is_retryable() {
        let (_tmp, dest) = install();
        let mut ops = FakeOps::new();
        ops.hooks = Err("settings.json is not valid JSON".into());
        assert!(!drive(&dest, &mut ops, &Rec::default()));
        assert!(dest.exists());
    }

    #[test]
    fn writes_uninstall_log() {
        let (tmp, dest) = install();
        let logs = tmp.path().join("logs");
        let mut ops = FakeOps::new();
        ops.log_dir = Some(logs.clone());
        uninstall(&dest, &mut ops, &Rec::default()).unwrap();
        let text = fs::read_to_string(logs.join("uninstall.log")).unwrap();
        assert!(text.contains("uninstall start"), "{text}");
        assert!(text.contains("hooks changed=true"), "{text}");
        assert!(text.contains("files removed=5"), "{text}");
        assert!(text.contains("uninstall ok"), "{text}");
        assert!(
            !text.contains(&*dest.to_string_lossy()),
            "경로는 쓰지 않는다"
        );
    }

    #[test]
    fn retry_preserves_unlisted_files() {
        let (_tmp, dest) = install();
        fs::write(dest.join("LICENSE"), "user").unwrap();
        release_files::write_manifest(&dest, REQUIRED).unwrap();
        let mut ops = FakeOps::new();
        ops.stuck.insert("pitwall_app.exe".into(), RETRIES + 1);
        let rec = Rec::default();
        rec.answers.lock().unwrap().push(Action::Retry);
        assert!(drive(&dest, &mut ops, &rec));
        assert!(dest.join("data/app.so").exists());
        assert!(dest.join("LICENSE").exists());
    }

    #[test]
    fn unreadable_manifest_stops_removal() {
        let (_tmp, dest) = install();
        fs::create_dir(dest.join(release_files::MANIFEST)).unwrap();
        assert!(!drive(&dest, &mut FakeOps::new(), &Rec::default()));
        assert!(dest.join("data/app.so").exists());
    }

    #[test]
    fn registration_error_is_retryable() {
        let (_tmp, dest) = install();
        let mut ops = FakeOps::new();
        ops.registration_blocked = true;
        assert!(!drive(&dest, &mut ops, &Rec::default()));
        assert!(dest.join("pitwall.exe").exists());
        ops.registration_blocked = false;
        assert!(drive(&dest, &mut ops, &Rec::default()));
    }

    #[test]
    fn invalid_release_directory_stops_before_disconnect() {
        let (_tmp, dest) = install();
        let path = dest.join("pitwall.exe");
        fs::remove_file(&path).unwrap();
        fs::create_dir(&path).unwrap();
        let mut ops = FakeOps::new();
        ops.hooks = Err("must not run".into());
        assert_eq!(
            uninstall(&dest, &mut ops, &Rec::default()),
            Err(Status::ManifestFailed)
        );
        assert!(dest.join("pitwall_app.exe").exists());
        assert!(list_files(&dest.join("missing")).is_err());
    }

    #[test]
    fn running_app_blocks_removal() {
        let (_tmp, dest) = install();
        let mut ops = FakeOps::new();
        ops.running.push(Holder {
            name: "pitwall.exe".into(),
            pid: 42,
        });
        assert!(!drive(&dest, &mut ops, &Rec::default()));
        assert!(dest.join("pitwall.exe").exists());
        assert!(!ops.registration);
    }

    #[test]
    fn shortcut_error_is_retryable() {
        let (tmp, dest) = install();
        let mut ops = FakeOps::new();
        let link = tmp.path().join("pitwall.lnk");
        fs::write(&link, "x").unwrap();
        ops.links.push(link);
        ops.stuck.insert("pitwall.lnk".into(), 1);
        assert!(!drive(&dest, &mut ops, &Rec::default()));
        assert!(drive(&dest, &mut ops, &Rec::default()));
    }

    #[test]
    fn removal_needs_explicit_confirmation() {
        assert!(!confirm(&progress::Headless));
        let rec = Rec::default();
        assert!(!confirm(&rec));
        rec.answers.lock().unwrap().push(Action::Remove);
        assert!(confirm(&rec));
        assert_eq!(rec.events().last(), Some(&Event::Reset));
    }

    #[test]
    fn drive_retries_then_closes() {
        let (_tmp, dest) = install();
        let mut ops = FakeOps::new();
        ops.stuck.insert("app.so".into(), RETRIES + 1);
        let rec = Rec::default();
        rec.answers.lock().unwrap().push(Action::Retry);
        assert!(drive(&dest, &mut ops, &rec), "두 번째에 다 지운다");
        let ev = rec.events();
        assert!(ev.contains(&Event::Status(Some(Status::FilesLeft { count: 1 }))));
        assert!(ev.contains(&Event::Reset));
        assert_eq!(
            ev.last(),
            Some(&Event::Finish {
                actions: vec![Action::Close],
                close_after: None
            })
        );
        assert_eq!(*rec.closed.lock().unwrap(), 1);
    }

    #[test]
    fn target_must_be_a_pitwall_install_and_copy_must_run_from_temp() {
        let (tmp, dest) = install();
        let temp = tmp.path().join("Temp");
        fs::create_dir_all(&temp).unwrap();
        let copy = temp.join("pitwall-uninstall-1.exe");
        assert!(target_is_safe(&copy, &temp, &dest));
        assert!(
            !target_is_safe(&dest.join("pitwall.exe"), &temp, &dest),
            "설치 폴더 안에서 돌면 거부"
        );
        let other = tmp.path().join("Documents");
        fs::create_dir_all(&other).unwrap();
        assert!(
            !target_is_safe(&copy, &temp, &other),
            "pitwall 실행 파일이 없는 폴더는 거부"
        );
        assert!(!target_is_safe(&copy, &temp, &temp), "TEMP 자체는 거부");
    }

    /// pitwall 홈에서 hook 실행 파일 사본·로그·다시 만들 파일은 지우고, 설정·세션 기록은 남긴다.
    #[test]
    fn removes_hook_copy_and_logs_but_keeps_settings() {
        let (tmp, dest) = install();
        let home = tmp.path().join(".pitwall");
        let gone = [
            home.join("bin").join(HOOK_EXE),
            home.join("logs").join("server.log"),
            home.join("session-hooks.json"),
            home.join("runtime.json"),
            home.join("server.lock"),
        ];
        let kept = [
            home.join("config.toml"),
            home.join("sessions.json"),
            home.join("accounts.json"),
            home.join("jira_seen.json"),
        ];
        for f in gone.iter().chain(&kept) {
            fs::create_dir_all(f.parent().unwrap()).unwrap();
            fs::write(f, "x").unwrap();
        }
        let mut ops = FakeOps::new();
        ops.home = Some(home.clone());
        assert_eq!(uninstall(&dest, &mut ops, &Rec::default()), Ok(()));
        for f in &gone {
            assert!(!f.exists(), "{}", f.display());
        }
        assert!(!home.join("bin").exists());
        assert!(!home.join("logs").exists());
        for f in &kept {
            assert!(f.exists(), "{}", f.display());
        }
    }

    /// 앞 제거가 `%TEMP%`에 남긴 사본은 지운다. 다른 파일은 건드리지 않는다.
    #[test]
    fn old_temp_copies_are_removed() {
        let tmp = tempfile::tempdir().unwrap();
        let old = tmp.path().join("pitwall-uninstall-123.exe");
        let other = tmp.path().join("pitwall-uninstall-notes.txt");
        let unrelated = tmp.path().join("setup.exe");
        for f in [&old, &other, &unrelated] {
            fs::write(f, "x").unwrap();
        }
        remove_old_copies(tmp.path());
        assert!(!old.exists());
        assert!(other.exists());
        assert!(unrelated.exists());
    }

    /// hook을 지우지 못했으면(settings.json이 깨졌거나 바뀜) hook exe 사본은 남긴다. 지우면
    /// Claude Code가 이벤트마다 없는 exe를 부르며 오류를 낸다.
    #[test]
    fn hook_copy_stays_when_hooks_were_not_removed() {
        let (tmp, dest) = install();
        let home = tmp.path().join(".pitwall");
        let hook = home.join("bin").join(HOOK_EXE);
        let log = home.join("logs").join("server.log");
        for f in [&hook, &log] {
            fs::create_dir_all(f.parent().unwrap()).unwrap();
            fs::write(f, "x").unwrap();
        }
        let mut ops = FakeOps::new();
        ops.home = Some(home.clone());
        ops.hooks = Err("bad json".into());
        assert!(uninstall(&dest, &mut ops, &Rec::default()).is_err());
        assert!(hook.exists());
        assert!(log.exists());
    }

    /// `PITWALL_HOME`이 넓은 폴더여도 pitwall이 만든 이름만 지운다. 남은 것이 있으면 폴더도 남긴다.
    #[test]
    fn only_known_pitwall_files_are_removed_from_home() {
        let (tmp, dest) = install();
        let home = tmp.path().join("work");
        let ours = [
            home.join("bin").join(HOOK_EXE),
            home.join("bin").join(format!("{HOOK_EXE}.123.old")),
            home.join("bin").join(format!("{HOOK_EXE}.123.new")),
            home.join("logs").join("server.log"),
            home.join("logs").join("server.log.1"),
        ];
        let theirs = [
            home.join("bin").join("tool.exe"),
            home.join("bin").join("sub").join("x.dll"),
            home.join("logs").join("build.log"),
        ];
        for f in ours.iter().chain(&theirs) {
            fs::create_dir_all(f.parent().unwrap()).unwrap();
            fs::write(f, "x").unwrap();
        }
        let mut ops = FakeOps::new();
        ops.home = Some(home.clone());
        uninstall(&dest, &mut ops, &Rec::default()).unwrap();
        for f in &ours {
            assert!(!f.exists(), "{}", f.display());
        }
        for f in &theirs {
            assert!(f.exists(), "{}", f.display());
        }
    }

    /// 설치 목록이 있으면 거기 적힌 릴리스 이름만 지운다. 목록에 없는 `data`·`LICENSE`(사용자 것)는 남는다.
    #[test]
    fn manifest_keeps_unlisted_release_names() {
        let (_tmp, dest) = install();
        fs::write(dest.join("data").join("my-notes.txt"), "user").unwrap();
        fs::write(dest.join("LICENSE"), "user").unwrap();
        fs::write(dest.join("vcruntime140.dll"), "x").unwrap();
        fs::write(
            dest.join(release_files::MANIFEST),
            "pitwall.exe\r\npitwall_app.exe\r\nvcruntime140.dll\r\nnotes.txt\r\npitwall-files.txt\r\n",
        )
        .unwrap();
        fs::write(dest.join("notes.txt"), "user").unwrap();
        let rec = Rec::default();
        assert_eq!(uninstall(&dest, &mut FakeOps::new(), &rec), Ok(()));
        for f in [
            "pitwall.exe",
            "pitwall_app.exe",
            "vcruntime140.dll",
            release_files::MANIFEST,
        ] {
            assert!(!dest.join(f).exists(), "{f}");
        }
        assert_eq!(fs::read_to_string(dest.join("LICENSE")).unwrap(), "user");
        assert_eq!(
            fs::read_to_string(dest.join("data").join("my-notes.txt")).unwrap(),
            "user"
        );
        assert!(
            dest.join("data").join("app.so").exists(),
            "목록에 없는 data는 통째로 남는다"
        );
        assert!(
            dest.join("notes.txt").exists(),
            "목록에 적혀도 릴리스 이름이 아니면 남는다"
        );
        assert!(rec.events().contains(&Event::Lane {
            index: STEP_FILES,
            state: LaneState::Done,
            meta: "4/4".into()
        }));
    }

    /// 업데이트가 끊겨 앱이 빠진 폴더도 제거를 받아들이고, `.update` 작업 폴더(옛·새 버전)도 지운다.
    #[test]
    fn cut_update_is_accepted_and_work_dir_removed() {
        let (tmp, dest) = install();
        let temp = tmp.path().join("Temp");
        fs::create_dir_all(&temp).unwrap();
        let copy = temp.join("pitwall-uninstall-1.exe");
        let work = tmp.path().join("Programs").join("pitwall.update");
        fs::create_dir_all(work.join("old")).unwrap();
        fs::rename(
            dest.join(release_files::APP_EXE),
            work.join("old").join(release_files::APP_EXE),
        )
        .unwrap();
        fs::create_dir_all(work.join("new").join("data")).unwrap();
        fs::write(work.join("new").join(release_files::APP_EXE), "new").unwrap();
        assert!(!target_is_safe(&copy, &temp, &dest), "moving이 없으면 거부");
        fs::write(work.join(crate::update::MOVING), "old").unwrap();
        assert!(target_is_safe(&copy, &temp, &dest));
        fs::remove_file(dest.join("pitwall.exe")).unwrap();
        assert!(
            !target_is_safe(&copy, &temp, &dest),
            "exe가 하나도 없으면 거부"
        );
        fs::write(dest.join("pitwall.exe"), "x").unwrap();
        assert_eq!(
            uninstall(&dest, &mut FakeOps::new(), &Rec::default()),
            Ok(())
        );
        assert!(!dest.exists());
        assert!(!work.exists());
    }

    /// 작업 폴더 이름이 같아도 pitwall이 만든 것이 아니면 남긴다.
    #[test]
    fn unrelated_update_folder_is_kept() {
        let (tmp, dest) = install();
        let work = tmp.path().join("Programs").join("pitwall.update");
        fs::create_dir_all(&work).unwrap();
        fs::write(work.join("mine.txt"), "user").unwrap();
        fs::write(work.join("pending.json"), "{}").unwrap();
        fs::write(work.join("apply.exe"), "x").unwrap();
        uninstall(&dest, &mut FakeOps::new(), &Rec::default()).unwrap();
        assert!(work.join("mine.txt").exists());
    }

    #[cfg(windows)]
    fn junction(link: &Path, to: &Path) {
        let ok = std::process::Command::new("cmd")
            .arg("/c")
            .arg("mklink")
            .arg("/J")
            .arg(link)
            .arg(to)
            .stdout(std::process::Stdio::null())
            .status()
            .unwrap()
            .success();
        assert!(ok);
    }

    /// 릴리스 이름(`data` 포함)이나 `data` 안의 것이 폴더 정션이면 링크만 지운다. 너머의 파일과
    /// 빈 폴더는 그대로 두고, 링크를 지웠으면 남은 수에 넣지 않는다.
    #[cfg(windows)]
    #[test]
    fn junctions_are_removed_without_touching_what_they_point_to() {
        let (tmp, dest) = install();
        let outside = tmp.path().join("outside");
        fs::create_dir_all(outside.join("empty").join("inner")).unwrap();
        fs::write(outside.join("keep.txt"), "k").unwrap();
        fs::remove_dir_all(dest.join("data")).unwrap();
        junction(&dest.join("data"), &outside);
        let other = tmp.path().join("other");
        fs::create_dir_all(other.join("empty")).unwrap();
        junction(&dest.join("LICENSE"), &other);
        let rec = Rec::default();
        assert_eq!(uninstall(&dest, &mut FakeOps::new(), &rec), Ok(()));
        assert!(outside.join("keep.txt").is_file());
        assert!(outside.join("empty").join("inner").is_dir(), "너머 빈 폴더");
        assert!(other.join("empty").is_dir());
        assert!(!dest.exists());

        let (tmp, dest) = install();
        let outside = tmp.path().join("outside");
        fs::create_dir_all(outside.join("empty")).unwrap();
        junction(&dest.join("data").join("link"), &outside);
        assert_eq!(uninstall(&dest, &mut FakeOps::new(), &rec), Ok(()));
        assert!(outside.join("empty").is_dir());
        assert!(!dest.exists());
    }

    /// `%`·`&`·`^`가 든 경로도 그대로 지운다(cmd가 변수로 펼치지 않는다). 옆 파일은 남는다.
    #[cfg(windows)]
    #[test]
    fn self_delete_handles_special_characters() {
        let tmp = tempfile::tempdir().unwrap();
        let target = tmp.path().join("a%PATH%b&c^d.exe");
        let decoy = tmp.path().join("aC");
        fs::write(&target, "x").unwrap();
        fs::write(&decoy, "x").unwrap();
        let status = self_delete_command(&target, 1).status().unwrap();
        assert!(status.success());
        assert!(!target.exists());
        assert!(decoy.exists());
    }

    /// 앱 제거는 Claude Code 설정과 Codex hook 파일 둘 다에서 pitwall 항목만 지운다 (DESIGN.md 4.1, 4.8).
    #[test]
    fn remove_hooks_cleans_claude_and_codex_files() {
        let dir = tempfile::tempdir().unwrap();
        let claude = dir.path().join("settings.json");
        let codex = dir.path().join("hooks.json");
        let exe = dir.path().join("pitwall.exe");
        std::fs::write(&claude, r#"{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"\"C:/p/pitwall-hook.exe\" hook Stop"}]}]}}"#).unwrap();
        std::fs::write(&codex, r#"{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"& \"C:/p/pitwall-hook.exe\" hook Stop --agent codex"},{"type":"command","command":"python x.py"}]}]}}"#).unwrap();
        let missing = dir.path().join("nope.json");
        assert_eq!(
            remove_hooks_in(&[claude.clone(), codex.clone(), missing.clone()], &exe),
            Ok(true)
        );
        assert!(
            !std::fs::read_to_string(&claude)
                .unwrap()
                .contains("pitwall-hook")
        );
        let left = std::fs::read_to_string(&codex).unwrap();
        assert!(!left.contains("pitwall-hook"), "{left}");
        assert!(left.contains("python x.py"), "{left}");
        assert!(!missing.exists());
        assert_eq!(remove_hooks_in(&[claude, codex], &exe), Ok(false));
    }
}
