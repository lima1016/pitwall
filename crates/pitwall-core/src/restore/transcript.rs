//! Claude Code 대화 기록 파일이 있는지만 본다 (CLAUDE.md "절대 하지 말 것" 예외 2, DESIGN.md 5장 M6.3 조건 4).
//!
//! 내용은 읽지 않는다. `<projects>/*/<session_id>.jsonl`이 파일로 있는지만 본다.
//! 폴더를 못 읽으면 "모름"(None)이다. 그러면 부르는 쪽은 목록에서 빼지 않는다.

use std::path::{Path, PathBuf};

/// `projects` 아래 폴더 목록. 한 번 읽어 여러 세션을 확인할 때 쓴다. 못 읽으면 "모름"(None).
pub(crate) struct Folders(Vec<PathBuf>);

impl Folders {
    pub(crate) fn read(projects: &Path) -> Option<Folders> {
        let entries = std::fs::read_dir(projects).ok()?;
        Some(Folders(entries.flatten().map(|e| e.path()).collect()))
    }

    /// `session_id`는 [`super::is_safe_session_id`]를 통과한 값이어야 한다(경로 구분자가 없다).
    pub(crate) fn has(&self, session_id: &str) -> bool {
        let file = format!("{session_id}.jsonl");
        self.0.iter().any(|dir| dir.join(&file).is_file())
    }
}

/// `session_id`는 [`super::is_safe_session_id`]를 통과한 값이어야 한다(경로 구분자가 없다).
pub(crate) fn has_transcript(projects: &Path, session_id: &str) -> Option<bool> {
    Folders::read(projects).map(|f| f.has(session_id))
}
