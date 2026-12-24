//! Claude Code가 스스로 업데이트됐을 때 다시 켤 쉬는 세션 고르기.
//! 세션을 띄운 claude exe의 (길이, 수정 시각)과 입력 상태를 tag별로 기억한다. 프로세스 실행은 [`warm`]뿐이다.

use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant, SystemTime};

use jiff::Timestamp;
use uuid::Uuid;

use crate::agent::Agent;
use crate::launch::Launcher;
use crate::session::{Session, SessionId, Status};
use crate::team::delivery::{is_terminal_report, typing_after};

/// 쉬는 세션이 이만큼 가만히 있으면(상태·입력 모두) 다시 켠다.
pub const RESTART_QUIET: Duration = Duration::from_secs(60);

/// exe 파일의 겉모습. 새 버전으로 덮어쓰면 달라진다.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct ExeStamp {
    len: u64,
    modified: SystemTime,
}

/// `path`의 [`ExeStamp`]. 파일이 없거나 읽을 수 없으면 None.
pub fn stamp(path: &Path) -> Option<ExeStamp> {
    let m = std::fs::metadata(path).ok()?;
    Some(ExeStamp {
        len: m.len(),
        modified: m.modified().ok()?,
    })
}

/// 한 번 실행을 기다리는 시간. 회사 PC에서 첫 실행이 52초 걸렸다(2026-12-23 진단).
const WARM_TIMEOUT: Duration = Duration::from_secs(180);

/// `Interrupt` hook이 생긴 Claude Code 버전.
const INTERRUPT_SINCE: [u32; 3] = [2, 1, 335];

/// 미리 실행한 claude ([`warm`]).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Warmed {
    exe: PathBuf,
    stamp: ExeStamp,
    /// `claude --version`. 실행하지 못했거나 읽을 수 없으면 None.
    version: Option<[u32; 3]>,
}

impl Warmed {
    /// `Interrupt` hook을 아는 버전인지. 버전을 모르면 false.
    pub fn knows_interrupt(&self) -> bool {
        self.version.is_some_and(|v| v >= INTERRUPT_SINCE)
    }
}

/// `2.1.358 (Claude Code)` → `[2, 1, 358]`.
fn parse_version(out: &str) -> Option<[u32; 3]> {
    let mut parts = out.split_whitespace().next()?.split('.');
    let mut next = || {
        let p = parts.next()?;
        p.split(|c: char| !c.is_ascii_digit()).next()?.parse().ok()
    };
    Some([next()?, next()?, next()?])
}

/// 새 claude exe를 처음 실행할 때만 오래 걸리는 PC가 있어(백신 검사로 추정) 사용자보다 먼저 `--version`으로
/// 한 번 실행하고 버전도 기억한다. `warmed`와 같은 파일이면 하지 않는다. 실행했으면 true. 블로킹.
pub fn warm(exe: &Path, warmed: &mut Option<Warmed>) -> bool {
    let Some(stamp) = stamp(exe) else {
        return false;
    };
    let (Some(dir), Some(name)) = (exe.parent(), exe.file_name()) else {
        return false;
    };
    if warmed
        .as_ref()
        .is_some_and(|w| w.exe == exe && w.stamp == stamp)
    {
        return false;
    }
    let program = Path::new(".").join(name);
    // Windows에서는 직접 띄우지 않는다: std는 프로세스 만들기를 전역 잠금으로 하나씩 해서, 그 한 번이 느리면 그동안
    // 서버의 git도 모두 멈춘다. 바로 뜨는 cmd가 대신 띄운다. 경로는 cmd가 풀지 않게 작업 폴더로 준다.
    let mut cmd = if cfg!(windows) {
        let mut cmd = crate::process::command("cmd");
        cmd.args(["/d", "/c"]).arg(program).current_dir(dir);
        cmd
    } else {
        crate::process::command(exe)
    };
    cmd.arg("--version").env("DISABLE_AUTOUPDATER", "1");
    let version = crate::process::output_with_timeout(&mut cmd, WARM_TIMEOUT)
        .ok()
        .and_then(|o| parse_version(&String::from_utf8_lossy(&o.stdout)));
    *warmed = Some(Warmed {
        exe: exe.to_owned(),
        stamp,
        version,
    });
    true
}

/// owned Claude 세션 하나에 대해 기억하는 값.
#[derive(Debug, Clone)]
pub struct Tracked {
    /// 띄운 exe.
    pub exe: PathBuf,
    /// 띄울 때의 exe 모습. None이면 알 수 없어 후보가 되지 않는다.
    pub stamp: Option<ExeStamp>,
    /// `--dangerously-skip-permissions`로 띄움. `--resume`으로 되살릴 수 없어 대상이 아니다.
    pub bypass: bool,
    /// 마지막 Enter 뒤 친 글자가 있다.
    pub typed: bool,
    pub last_input: Instant,
    /// 한 번 시도했다(실패 포함). 다시 고르지 않는다.
    pub skipped: bool,
}

impl Tracked {
    pub fn new(exe: PathBuf, bypass: bool, now: Instant) -> Self {
        let stamp = stamp(&exe);
        Tracked {
            exe,
            stamp,
            bypass,
            typed: false,
            last_input: now,
            skipped: false,
        }
    }

    /// 사용자 입력 하나를 반영한다. 터미널이 스스로 보낸 보고(포커스·마우스)는 입력이 아니다.
    /// 쓰다 만 글 판단은 팀 전달과 같은 규칙(붙여넣기·지난 글 불러오기 포함).
    pub fn on_input(&mut self, data: &[u8], now: Instant) {
        if data.is_empty() || is_terminal_report(data) {
            return;
        }
        self.last_input = now;
        self.typed = typing_after(self.typed, data);
    }
}

/// exe가 바뀌었는지를 뺀 나머지 조건. `quiet`는 상태 유지 시간과 입력 없는 시간 모두에 쓴다.
pub fn eligible(
    session: &Session,
    t: &Tracked,
    now: Timestamp,
    now_i: Instant,
    quiet: Duration,
) -> bool {
    if t.skipped || t.bypass || t.typed || t.stamp.is_none() {
        return false;
    }
    if session.agent != Agent::Claude
        || session.team.is_some()
        || session.status != Status::Idle
        || session.id == session.origin.tag().to_string()
    {
        return false;
    }
    let quiet_ms = i64::try_from(quiet.as_millis()).unwrap_or(i64::MAX);
    let idle_ms = now.as_millisecond() - session.status_since.as_millisecond();
    idle_ms >= quiet_ms && now_i.saturating_duration_since(t.last_input) >= quiet
}

impl Launcher {
    /// 입력을 기억한다 ([`Tracked::on_input`]). Claude가 아니면 기억하는 게 없어 아무 일 없다.
    pub(crate) fn note_input(&self, tag: Uuid, data: &[u8]) {
        let mut map = self.restart.lock().unwrap_or_else(|e| e.into_inner());
        if let Some(t) = map.get_mut(&tag) {
            t.on_input(data, Instant::now());
        }
    }

    /// 세션이 보드에서 사라질 때 기억을 지운다.
    pub(crate) fn forget_restart(&self, tag: Uuid) {
        self.restart
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .remove(&tag);
    }

    /// 이 tag는 다시 고르지 않는다(시도했거나 실패했다).
    pub fn skip_restart(&self, tag: Uuid) {
        let mut map = self.restart.lock().unwrap_or_else(|e| e.into_inner());
        if let Some(t) = map.get_mut(&tag) {
            t.skipped = true;
        }
    }

    /// 지금 이 세션을 다시 켜도 되는지([`eligible`]). 후보를 고른 뒤 사용자가 쳤을 수 있어 끄기 직전에 다시 본다.
    /// exe는 보지 않는다.
    pub fn restart_ready(&self, id: &str, quiet: Duration) -> bool {
        let Some(session) = self.board().sessions(None).into_iter().find(|s| s.id == id) else {
            return false;
        };
        let map = self.restart.lock().unwrap_or_else(|e| e.into_inner());
        map.get(&session.origin.tag())
            .is_some_and(|t| eligible(&session, t, Timestamp::now(), Instant::now(), quiet))
    }

    /// 새 claude로 다시 켤 세션 id들. 지금 시각 기준 [`eligible`]하고 exe가 띄울 때와 달라진 세션.
    /// 후보가 있을 때만 exe를 stat한다(경로당 한 번). 새 모습은 두 번 잇달아 같아야 한다(아직 쓰는 중인 파일).
    pub fn restart_candidates(&self, now: Timestamp, quiet: Duration) -> Vec<SessionId> {
        self.candidates_at(now, Instant::now(), quiet)
    }

    pub(crate) fn candidates_at(
        &self,
        now: Timestamp,
        now_i: Instant,
        quiet: Duration,
    ) -> Vec<SessionId> {
        if self
            .restart
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .is_empty()
        {
            return Vec::new();
        }
        let sessions = self.board().sessions(None);
        // 잠금 안에서는 판단만 한다. stat은 놓은 뒤에.
        let picked: Vec<(SessionId, PathBuf, Option<ExeStamp>)> = {
            let mut map = self.restart.lock().unwrap_or_else(|e| e.into_inner());
            if map.is_empty() {
                return Vec::new();
            }
            // 보드에서 사라진 세션의 기억은 여기서도 털어 낸다.
            map.retain(|tag, _| sessions.iter().any(|s| s.origin.tag() == *tag));
            sessions
                .iter()
                .filter_map(|s| {
                    let t = map.get(&s.origin.tag())?;
                    eligible(s, t, now, now_i, quiet)
                        .then(|| (s.id.clone(), t.exe.clone(), t.stamp))
                })
                .collect()
        };
        // 경로마다 한 번 stat하고, 지난번 본 모습과 같아야(다 써진 파일) 바뀐 것으로 본다.
        let mut now_stamp: HashMap<PathBuf, (Option<ExeStamp>, bool)> = HashMap::new();
        let mut out = Vec::new();
        for (id, exe, launched) in picked {
            let (current, settled) = *now_stamp.entry(exe.clone()).or_insert_with(|| {
                let current = stamp(&exe);
                let before = self
                    .restart_seen
                    .lock()
                    .unwrap_or_else(|e| e.into_inner())
                    .insert(exe.clone(), current);
                (current, before == Some(current))
            });
            if settled && current.is_some() && current != launched {
                out.push(id);
            }
        }
        out
    }

    #[cfg(test)]
    pub(crate) fn restart_tracked(&self) -> usize {
        self.restart.lock().unwrap_or_else(|e| e.into_inner()).len()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn version_is_read_from_the_first_word() {
        assert_eq!(parse_version("2.1.358 (Claude Code)\n"), Some([2, 1, 358]));
        assert_eq!(parse_version("2.2.0-beta.1"), Some([2, 2, 0]));
        for bad in ["", "claude", "2.1", "error: 1.2.3"] {
            assert_eq!(parse_version(bad), None, "{bad}");
        }
        assert!([2, 2, 0] >= INTERRUPT_SINCE && [2, 1, 99] < INTERRUPT_SINCE);
    }

    /// 폴더 이름의 빈칸·`&`·`%`에도 그 파일이 실행되고, 파일이 바뀔 때만 다시 실행한다.
    #[cfg(windows)]
    #[test]
    fn warm_runs_once_per_exe_version() {
        let dir = tempfile::tempdir().unwrap();
        let bin = dir.path().join("a b & %TEMP%");
        std::fs::create_dir(&bin).unwrap();
        let exe = bin.join("claude.cmd");
        let runs = || {
            std::fs::read_to_string(bin.join("runs.txt"))
                .unwrap_or_default()
                .lines()
                .map(|l| l.trim().to_owned())
                .collect::<Vec<_>>()
        };
        let mut warmed = None;
        assert!(!warm(&exe, &mut warmed), "없는 파일");
        std::fs::write(
            &exe,
            "@echo %*>>runs.txt\r\n@echo 2.1.334 (Claude Code)\r\n",
        )
        .unwrap();
        assert!(warm(&exe, &mut warmed));
        assert!(!warm(&exe, &mut warmed));
        assert!(!warmed.as_ref().unwrap().knows_interrupt());
        assert_eq!(runs(), ["--version"]);
        std::fs::write(
            &exe,
            "@echo %*>>runs.txt\r\n@echo 2.1.335 (Claude Code)\r\n@rem new\r\n",
        )
        .unwrap();
        assert!(warm(&exe, &mut warmed));
        assert!(warmed.as_ref().unwrap().knows_interrupt());
        assert_eq!(runs().len(), 2);
    }

    #[test]
    fn stamp_changes_when_file_is_rewritten() {
        let dir = tempfile::tempdir().unwrap();
        let p = dir.path().join("claude.exe");
        std::fs::write(&p, "v1").unwrap();
        let a = stamp(&p).unwrap();
        assert_eq!(Some(a), stamp(&p));
        std::fs::write(&p, "version two").unwrap();
        assert_ne!(Some(a), stamp(&p));
        assert!(stamp(&dir.path().join("none")).is_none());
    }

    #[test]
    fn input_rules() {
        let now = Instant::now();
        let mut t = Tracked::new(PathBuf::from("x"), false, now);
        t.on_input(b"abc", now);
        assert!(t.typed);
        t.on_input(b"\x1b[I", now);
        assert!(t.typed, "포커스 보고는 그대로");
        t.on_input(b"\r", now);
        assert!(!t.typed);
        t.on_input(b"\x1b[200~text\x1b[201~", now);
        assert!(t.typed, "붙여넣기는 글자");
        t.on_input(b"\x03", now);
        assert!(!t.typed);
        t.on_input(b"\x1b[A", now);
        assert!(t.typed, "위 화살표는 지난 글을 불러온다");
    }

    #[test]
    fn terminal_reports_do_not_refresh_last_input() {
        let t0 = Instant::now();
        let mut t = Tracked::new(PathBuf::from("x"), false, t0);
        let later = t0 + Duration::from_secs(30);
        t.on_input(b"\x1b[I", later);
        assert_eq!(t.last_input, t0);
        t.on_input(b"\r", later);
        assert_eq!(t.last_input, later);
    }
}
