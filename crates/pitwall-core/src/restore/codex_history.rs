//! Codex 세션 기록 (CLAUDE.md "절대 하지 말 것" 예외 4, DESIGN.md 4.8).
//!
//! `$CODEX_HOME/sessions/YYYY/MM/DD/rollout-*.jsonl`에서 세션 id·폴더·브랜치·첫 프롬프트만 읽는다.
//! 첫 줄 `session_meta`와 첫 `event_msg`/`user_message`까지만, 파일마다 앞 [`HEAD_BYTES`]까지.
//! 하위 에이전트 세션(`agent_role`이 있음)은 뺀다. 폴더가 없거나 형식이 바뀌면 빈 목록이다.
//! 프롬프트는 로그에 남기지 않는다.

use std::fs::File;
use std::io::{BufRead, BufReader, Read};
use std::path::{Path, PathBuf};
use std::time::SystemTime;

use chrono::{DateTime, Utc};
use serde_json::Value;

use super::history::{Cache, MAX_FILES, Scanned, one_line};
use super::is_safe_session_id;
use crate::agent::Agent;

/// 첫 프롬프트를 찾으려고 앞에서 읽는 최대 바이트. 첫 줄에 긴 지시문이 들어 있다.
const HEAD_BYTES: u64 = 1024 * 1024;

/// `sessions` 아래 기록 파일(최근 수정 순, [`MAX_FILES`]개까지)을 읽는다. 블로킹.
pub(crate) fn scan(sessions: &Path, cache: &Cache) -> Vec<Scanned> {
    let mut files = rollout_files(sessions);
    files.sort_by_key(|f| std::cmp::Reverse(f.1));
    files.truncate(MAX_FILES);
    let out = files
        .iter()
        .filter_map(|(p, m, l)| cache.get_or_scan_with(p, *m, *l, scan_file))
        .collect();
    cache.retain(&files.into_iter().map(|f| f.0).collect::<Vec<_>>());
    out
}

/// 그 id의 기록을 찾아 읽는다. 파일 이름이 `-<id>.jsonl`로 끝난다. 없으면 None. 블로킹.
pub(crate) fn find(sessions: &Path, session_id: &str) -> Option<Scanned> {
    if !is_safe_session_id(session_id) {
        return None;
    }
    let suffix = format!("-{session_id}.jsonl");
    rollout_files(sessions)
        .into_iter()
        .filter(|(p, _, _)| {
            p.file_name()
                .and_then(|n| n.to_str())
                .is_some_and(|n| n.ends_with(&suffix))
        })
        .find_map(|(p, m, _)| scan_file(&p, m))
        .filter(|s| s.session_id == session_id)
}

/// `YYYY/MM/DD/rollout-*.jsonl` (깊이 3). 링크는 따라가지 않는다.
fn rollout_files(sessions: &Path) -> Vec<(PathBuf, SystemTime, u64)> {
    let dirs = |p: &Path| -> Vec<PathBuf> {
        std::fs::read_dir(p)
            .map(|it| {
                it.flatten()
                    .filter(|d| d.file_type().is_ok_and(|t| t.is_dir()))
                    .map(|d| d.path())
                    .collect()
            })
            .unwrap_or_default()
    };
    dirs(sessions)
        .iter()
        .flat_map(|y| dirs(y))
        .flat_map(|m| dirs(&m))
        .filter_map(|d| std::fs::read_dir(d).ok())
        .flat_map(|it| it.flatten())
        .filter_map(|e| {
            let path = e.path();
            let name = path.file_name()?.to_str()?;
            if !name.starts_with("rollout-") || path.extension()? != "jsonl" {
                return None;
            }
            let meta = e.metadata().ok().filter(|m| m.is_file())?;
            Some((path, meta.modified().ok()?, meta.len()))
        })
        .collect()
}

/// 파일 하나를 읽는다. `session_meta`가 없거나, 하위 에이전트거나, 친 글이 없으면 None.
pub(crate) fn scan_file(path: &Path, modified: SystemTime) -> Option<Scanned> {
    let file = File::open(path).ok()?;
    let mut reader = BufReader::new(file.take(HEAD_BYTES));
    let mut line = Vec::new();
    let mut meta: Option<(String, PathBuf, Option<String>)> = None;
    loop {
        line.clear();
        match reader.read_until(b'\n', &mut line) {
            Ok(0) | Err(_) => return None,
            Ok(_) => {}
        }
        let Ok(v) = serde_json::from_slice::<Value>(&line) else {
            continue;
        };
        let payload = v.get("payload");
        match v.get("type").and_then(Value::as_str) {
            Some("session_meta") if meta.is_none() => {
                let p = payload?;
                if p.get("agent_role").is_some_and(|r| !r.is_null()) {
                    return None;
                }
                let id = p
                    .get("id")
                    .and_then(Value::as_str)
                    .filter(|id| is_safe_session_id(id))?;
                let cwd = p
                    .get("cwd")
                    .and_then(Value::as_str)
                    .filter(|c| !c.trim().is_empty())?;
                let branch = p
                    .get("git")
                    .and_then(|g| g.get("branch"))
                    .and_then(Value::as_str)
                    .filter(|b| !b.trim().is_empty())
                    .map(str::to_owned);
                meta = Some((id.to_owned(), PathBuf::from(cwd), branch));
            }
            Some("event_msg")
                if payload.and_then(|p| p.get("type")).and_then(Value::as_str)
                    == Some("user_message") =>
            {
                let (session_id, cwd, branch) = meta.take()?;
                let text = one_line(
                    payload?
                        .get("message")
                        .and_then(Value::as_str)
                        .unwrap_or(""),
                );
                if text.is_empty() {
                    meta = Some((session_id, cwd, branch));
                    continue;
                }
                return Some(Scanned {
                    session_id,
                    cwd,
                    branch,
                    title: None,
                    first_prompt: text,
                    last_at: DateTime::<Utc>::from(modified),
                    agent: Agent::Codex,
                });
            }
            _ => {}
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    const ID: &str = "01a268ce-d0ec-7112-8ce0-6e120d8a89b0";

    fn write(root: &Path, id: &str, lines: &[Value]) -> PathBuf {
        let d = root.join("2026").join("12").join("12");
        std::fs::create_dir_all(&d).unwrap();
        let p = d.join(format!("rollout-2026-12-12T14-51-54-{id}.jsonl"));
        let body: String = lines.iter().map(|l| format!("{l}\n")).collect();
        std::fs::write(&p, body).unwrap();
        p
    }

    fn meta(id: &str, cwd: &str) -> Value {
        json!({"type":"session_meta","payload":{"id":id,"cwd":cwd,"base_instructions":"긴 지시문","git":{"branch":"develop"}}})
    }

    fn prompt(text: &str) -> Value {
        json!({"type":"event_msg","payload":{"type":"user_message","message":text}})
    }

    #[test]
    fn reads_id_folder_branch_and_first_prompt() {
        let dir = tempfile::tempdir().unwrap();
        write(
            dir.path(),
            ID,
            &[
                meta(ID, r"C:\git\pitwall"),
                json!({"type":"event_msg","payload":{"type":"task_started"}}),
                prompt("  테스트\n고쳐 줘 "),
                prompt("두 번째"),
            ],
        );
        let list = scan(dir.path(), &Cache::default());
        assert_eq!(list.len(), 1);
        let s = &list[0];
        assert_eq!(s.session_id, ID);
        assert_eq!(s.cwd, PathBuf::from(r"C:\git\pitwall"));
        assert_eq!(s.branch.as_deref(), Some("develop"));
        assert_eq!(s.first_prompt, "테스트 고쳐 줘");
        assert_eq!(s.title, None);
        assert_eq!(s.agent, Agent::Codex);
    }

    #[test]
    fn skips_subagents_empty_and_broken_files() {
        let dir = tempfile::tempdir().unwrap();
        let sub = "01a268dd-1213-7010-9dc2-7b1710f7eeee";
        write(
            dir.path(),
            sub,
            &[
                json!({"type":"session_meta","payload":{"id":sub,"cwd":"C:\\w","agent_role":"worker"}}),
                prompt("하위"),
            ],
        );
        write(
            dir.path(),
            "01a268de-d25a-7591-95cc-478a58715440",
            &[meta("01a268de-d25a-7591-95cc-478a58715440", "C:\\w")],
        );
        let d = dir.path().join("2026").join("12").join("12");
        std::fs::write(
            d.join("rollout-x-01a26900-0000-7000-8000-000000000000.jsonl"),
            "not json\n",
        )
        .unwrap();
        std::fs::write(d.join("notes.txt"), "x").unwrap();
        assert!(scan(dir.path(), &Cache::default()).is_empty());
        assert!(scan(&dir.path().join("none"), &Cache::default()).is_empty());
    }

    #[test]
    fn find_by_id() {
        let dir = tempfile::tempdir().unwrap();
        write(dir.path(), ID, &[meta(ID, "C:\\w"), prompt("hi")]);
        assert_eq!(
            find(dir.path(), ID).map(|s| s.first_prompt).as_deref(),
            Some("hi")
        );
        assert!(find(dir.path(), "01a26900-0000-7000-8000-000000000000").is_none());
        assert!(find(dir.path(), "../x").is_none());
    }
}
