//! Claude Code 대화 기록 파일이 있는지만 본다 (CLAUDE.md "절대 하지 말 것" 예외 2, DESIGN.md 5장 M6.3 조건 4).
//!
//! 내용은 읽지 않는다. `<projects>/*/<session_id>.jsonl`이 파일로 있는지만 본다.
//! 폴더를 못 읽으면 "모름"(None)이다. 그러면 부르는 쪽은 목록에서 빼지 않는다.

use std::path::Path;

/// `session_id`는 [`super::is_safe_session_id`]를 통과한 값이어야 한다(경로 구분자가 없다).
pub(crate) fn has_transcript(projects: &Path, session_id: &str) -> Option<bool> {
    let file = format!("{session_id}.jsonl");
    let entries = std::fs::read_dir(projects).ok()?;
    let found = entries.flatten().any(|e| e.path().join(&file).is_file());
    Some(found)
}
