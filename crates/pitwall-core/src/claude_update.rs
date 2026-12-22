//! Claude Code가 스스로 업데이트됐을 때 다시 켤 쉬는 세션 고르기.
//! 세션을 띄운 claude exe의 (길이, 수정 시각)과 입력 상태를 tag별로 기억한다. 프로세스 실행·파일 읽기는 없다.

use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant, SystemTime};

use jiff::Timestamp;
use uuid::Uuid;

use crate::agent::Agent;
use crate::launch::Launcher;
use crate::session::{Session, SessionId, Status};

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

    /// 사용자 입력 하나를 반영한다. 이스케이프 시퀀스(포커스·마우스)는 글자가 아니다.
    pub fn on_input(&mut self, data: &[u8], now: Instant) {
        self.last_input = now;
        if data.first() == Some(&0x1b) {
            return;
        }
        if data == b"\x03" || data.last() == Some(&b'\r') {
            self.typed = false;
        } else if !data.is_empty() {
            self.typed = true;
        }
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

    /// 새 claude로 다시 켤 세션 id들. 지금 시각 기준 [`eligible`]하고 exe가 띄울 때와 달라진 세션.
    /// 후보가 있을 때만 exe를 stat한다(경로당 한 번).
    pub fn restart_candidates(&self, now: Timestamp, quiet: Duration) -> Vec<SessionId> {
        self.candidates_at(now, Instant::now(), quiet)
    }

    pub(crate) fn candidates_at(
        &self,
        now: Timestamp,
        now_i: Instant,
        quiet: Duration,
    ) -> Vec<SessionId> {
        let mut map = self.restart.lock().unwrap_or_else(|e| e.into_inner());
        if map.is_empty() {
            return Vec::new();
        }
        let sessions = self.board().sessions(None);
        // 보드에서 사라진 세션의 기억은 여기서도 털어 낸다.
        map.retain(|tag, _| sessions.iter().any(|s| s.origin.tag() == *tag));
        let mut now_stamp: HashMap<PathBuf, Option<ExeStamp>> = HashMap::new();
        let mut out = Vec::new();
        for s in &sessions {
            let Some(t) = map.get(&s.origin.tag()) else {
                continue;
            };
            if !eligible(s, t, now, now_i, quiet) {
                continue;
            }
            let current = *now_stamp
                .entry(t.exe.clone())
                .or_insert_with(|| stamp(&t.exe));
            if current.is_some() && current != t.stamp {
                out.push(s.id.clone());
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
        assert!(t.typed, "이스케이프는 그대로");
        t.on_input(b"\r", now);
        assert!(!t.typed);
        t.on_input(b"a", now);
        t.on_input(b"\x03", now);
        assert!(!t.typed);
        t.on_input(b"", now);
        assert!(!t.typed);
    }
}
