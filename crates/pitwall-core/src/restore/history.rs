//! 세션 기록 (DESIGN.md M6.3-2, CLAUDE.md "절대 하지 말 것" 예외 3).
//!
//! pitwall 밖에서 시작한 세션도 [이어서 하기]로 열 수 있게 Claude Code 대화 기록
//! `<projects>/*/<session_id>.jsonl`을 읽는다. 읽는 것은 세션 id·폴더·브랜치·제목·첫 프롬프트뿐이다.
//! 파일마다 읽는 양을 제한하고, 못 읽는 줄·파일은 건너뛴다. 폴더가 없거나 형식이 바뀌면 빈 목록이다.
//! 프롬프트는 로그에 남기지 않는다.

use std::collections::HashMap;
use std::fs::File;
use std::io::{BufRead, BufReader, Read, Seek, SeekFrom};
use std::path::{Path, PathBuf};
use std::sync::Mutex;
use std::time::SystemTime;

use chrono::{DateTime, Utc};
use serde::Serialize;
use serde_json::Value;

use super::is_safe_session_id;
use crate::agent::Agent;

/// 훑는 파일 수 상한(수정 시각 최근 순).
pub const MAX_FILES: usize = 300;
/// 첫 프롬프트를 찾으려고 앞에서 읽는 최대 바이트.
const HEAD_BYTES: u64 = 1024 * 1024;
/// 제목·마지막 브랜치를 찾으려고 뒤에서 읽는 바이트.
const TAIL_BYTES: u64 = 64 * 1024;
/// 첫 프롬프트 최대 글자 수.
pub const PROMPT_CHARS: usize = 500;

/// 대화 기록 파일 하나에서 읽은 것.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct Scanned {
    pub session_id: String,
    pub cwd: PathBuf,
    pub branch: Option<String>,
    pub title: Option<String>,
    pub first_prompt: String,
    pub last_at: DateTime<Utc>,
    pub agent: Agent,
}

/// `GET /api/history` 항목.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct HistoryEntry {
    pub session_id: String,
    pub project_id: String,
    pub cwd: PathBuf,
    pub branch: Option<String>,
    /// Claude가 붙인 제목(`/rename` > 자동 제목). 없으면 화면이 첫 프롬프트를 쓴다.
    pub title: Option<String>,
    pub first_prompt: String,
    pub last_at: DateTime<Utc>,
    /// `cwd`가 프로젝트 루트나 worktree와 같아 pitwall 안에서 이어서 열 수 있다.
    pub resumable: bool,
    pub agent: Agent,
}

/// (경로 → 수정 시각, 크기, 결과). 같은 파일은 다시 읽지 않는다.
#[derive(Default)]
pub(crate) struct Cache(Mutex<Entries>);

/// 경로 → (수정 시각, 크기, 읽은 결과).
type Entries = HashMap<PathBuf, (SystemTime, u64, Option<Scanned>)>;

impl Cache {
    fn get_or_scan(&self, path: &Path, modified: SystemTime, len: u64) -> Option<Scanned> {
        self.get_or_scan_with(path, modified, len, scan_file)
    }

    /// [`Cache::get_or_scan`]과 같고 읽는 함수를 고른다(Codex 기록).
    pub(crate) fn get_or_scan_with(
        &self,
        path: &Path,
        modified: SystemTime,
        len: u64,
        scan: fn(&Path, SystemTime) -> Option<Scanned>,
    ) -> Option<Scanned> {
        if let Some((m, l, v)) = self.lock().get(path)
            && *m == modified
            && *l == len
        {
            return v.clone();
        }
        let v = scan(path, modified);
        self.lock()
            .insert(path.to_path_buf(), (modified, len, v.clone()));
        v
    }

    fn lock(&self) -> std::sync::MutexGuard<'_, Entries> {
        self.0.lock().unwrap_or_else(|e| e.into_inner())
    }

    /// 이번 훑기에 없던 파일은 잊는다(지운 파일이 메모리에 남지 않게).
    pub(crate) fn retain(&self, keep: &[PathBuf]) {
        let keep: std::collections::HashSet<&PathBuf> = keep.iter().collect();
        self.lock().retain(|k, _| keep.contains(k));
    }
}

type FileInfo = (PathBuf, SystemTime, u64);

/// 가장 오래된 항목부터 빼고 같은 시각이면 먼저 발견한 파일을 남긴다.
pub(super) fn most_recent(files: impl Iterator<Item = FileInfo>) -> Vec<FileInfo> {
    use std::cmp::Reverse;
    let mut newest = std::collections::BinaryHeap::with_capacity(MAX_FILES + 1);
    for (index, (path, modified, len)) in files.enumerate() {
        let key = (Reverse(modified), index, path, len);
        if newest.len() < MAX_FILES {
            newest.push(key);
        } else if let Some(mut oldest) = newest.peek_mut()
            && key < *oldest
        {
            *oldest = key;
        }
    }
    newest
        .into_sorted_vec()
        .into_iter()
        .map(|(Reverse(time), _, path, len)| (path, time, len))
        .collect()
}

/// `projects` 아래 대화 기록을 최근 순으로 읽는다. 폴더가 없으면 빈 목록. 블로킹.
pub(crate) fn scan(projects: &Path, cache: &Cache) -> Vec<Scanned> {
    let Ok(dirs) = std::fs::read_dir(projects) else {
        return Vec::new();
    };
    let files = most_recent(
        dirs.flatten()
            .filter(|d| d.file_type().is_ok_and(|t| t.is_dir()))
            .filter_map(|d| std::fs::read_dir(d.path()).ok())
            .flat_map(|it| it.flatten())
            .filter_map(|e| {
                let path = e.path();
                let id = path.file_stem()?.to_str()?;
                if path.extension()? != "jsonl" || !is_safe_session_id(id) {
                    return None;
                }
                let meta = e.metadata().ok().filter(|m| m.is_file())?;
                Some((path, meta.modified().ok()?, meta.len()))
            }),
    );
    let out = files
        .iter()
        .filter_map(|(p, m, l)| cache.get_or_scan(p, *m, *l))
        .collect();
    cache.retain(&files.into_iter().map(|f| f.0).collect::<Vec<_>>());
    out
}

/// 그 id의 대화 기록 파일을 찾아 읽는다. 없거나 못 읽으면 None. 블로킹.
pub(crate) fn find(projects: &Path, session_id: &str) -> Option<Scanned> {
    if !is_safe_session_id(session_id) {
        return None;
    }
    let file = format!("{session_id}.jsonl");
    std::fs::read_dir(projects)
        .ok()?
        .flatten()
        .map(|d| d.path().join(&file))
        .find(|p| p.is_file())
        .and_then(|p| {
            let modified = std::fs::metadata(&p).and_then(|m| m.modified()).ok()?;
            scan_file(&p, modified)
        })
}

/// 파일 하나를 읽는다. 첫 프롬프트가 없으면(빈 대화) None.
pub(crate) fn scan_file(path: &Path, modified: SystemTime) -> Option<Scanned> {
    let session_id = path.file_stem()?.to_str()?.to_owned();
    let file = File::open(path).ok()?;
    let len = file.metadata().ok()?.len();
    let mut head = Head::default();
    let mut reader = BufReader::new(file.take(HEAD_BYTES));
    let mut line = Vec::new();
    while head.first_prompt.is_none() {
        line.clear();
        match reader.read_until(b'\n', &mut line) {
            Ok(0) | Err(_) => break,
            Ok(_) => {}
        }
        if let Ok(v) = serde_json::from_slice::<Value>(&line) {
            head.take(&v);
        }
    }
    // 친 글이 없으면 슬래시 명령(`/clear`는 다른 명령이 없을 때만)을 첫 프롬프트로 (orca처럼 빼지 않는다).
    let first_prompt = head.first_prompt.or(head.command)?;
    let cwd = head.cwd?;
    let mut tail = head.meta;
    let mut file = reader.into_inner().into_inner();
    if len > 0 {
        let start = len.saturating_sub(TAIL_BYTES);
        if file.seek(SeekFrom::Start(start)).is_ok() {
            let mut buf = Vec::new();
            if file.take(TAIL_BYTES).read_to_end(&mut buf).is_ok() {
                // 중간에서 시작했으면 잘린 첫 줄을 버린다.
                let body = if start > 0 {
                    buf.iter()
                        .position(|b| *b == b'\n')
                        .map_or(&buf[..0], |i| &buf[i + 1..])
                } else {
                    &buf[..]
                };
                for l in body.split(|b| *b == b'\n') {
                    if let Ok(v) = serde_json::from_slice::<Value>(l) {
                        tail.take(&v);
                    }
                }
            }
        }
    }
    Some(Scanned {
        session_id,
        cwd,
        branch: tail.branch,
        title: tail.custom.or(tail.title),
        first_prompt,
        last_at: DateTime::<Utc>::from(modified),
        agent: Agent::Claude,
    })
}

#[derive(Default)]
struct Head {
    cwd: Option<PathBuf>,
    /// 브랜치·제목은 앞부분에서도 모으고 뒷부분이 덮는다.
    meta: Tail,
    first_prompt: Option<String>,
    /// 첫 슬래시 명령(`/review 123`). `/clear`는 다른 명령이 오면 바꾼다.
    command: Option<String>,
}

impl Head {
    fn take(&mut self, v: &Value) {
        if self.cwd.is_none()
            && let Some(cwd) = str_field(v, "cwd")
        {
            self.cwd = Some(PathBuf::from(cwd));
        }
        self.meta.take(v);
        if self.first_prompt.is_none()
            && let Some(text) = user_text(v)
        {
            if !text.starts_with('<') {
                self.first_prompt = Some(text);
            } else if let Some(cmd) = slash_command(&text)
                && self.command.as_deref().is_none_or(|c| c == "/clear")
            {
                self.command = Some(cmd);
            }
        }
    }
}

#[derive(Default)]
struct Tail {
    branch: Option<String>,
    /// 자동 제목(`aiTitle`).
    title: Option<String>,
    /// 사용자가 붙인 제목(`customTitle`).
    custom: Option<String>,
}

impl Tail {
    fn take(&mut self, v: &Value) {
        if let Some(b) = str_field(v, "gitBranch") {
            self.branch = Some(b.to_owned());
        }
        match v.get("type").and_then(Value::as_str) {
            Some("custom-title") => {
                if let Some(t) = str_field(v, "customTitle") {
                    self.custom = Some(one_line(t));
                }
            }
            Some("ai-title") => {
                if let Some(t) = str_field(v, "aiTitle") {
                    self.title = Some(one_line(t));
                }
            }
            _ => {}
        }
    }
}

fn str_field<'a>(v: &'a Value, key: &str) -> Option<&'a str> {
    v.get(key)
        .and_then(Value::as_str)
        .filter(|s| !s.trim().is_empty())
}

/// 사람이 보낸 `user` 줄의 글(한 줄로 줄임). 메타·곁가지·다른 세션이 보낸 글·도구 결과는 None.
fn user_text(v: &Value) -> Option<String> {
    if v.get("type").and_then(Value::as_str) != Some("user") {
        return None;
    }
    if v.get("isMeta").and_then(Value::as_bool) == Some(true)
        || v.get("isSidechain").and_then(Value::as_bool) == Some(true)
    {
        return None;
    }
    if let Some(kind) = v.get("origin").and_then(|o| o.get("kind"))
        && kind.as_str() != Some("human")
    {
        return None;
    }
    let content = v.get("message")?.get("content")?;
    let text = match content {
        Value::String(s) => s.clone(),
        Value::Array(parts) => parts
            .iter()
            .filter(|p| p.get("type").and_then(Value::as_str) == Some("text"))
            .filter_map(|p| p.get("text").and_then(Value::as_str))
            .collect::<Vec<_>>()
            .join(" "),
        _ => return None,
    };
    let text = one_line(&text);
    (!text.is_empty()).then_some(text)
}

/// `<command-name>/x</command-name>` + `<command-args>…</command-args>` → `/x …`. 다른 `<…>` 알림은 None.
fn slash_command(text: &str) -> Option<String> {
    let tag = |name: &str| {
        let open = format!("<{name}>");
        let start = text.find(&open)? + open.len();
        let end = text[start..].find(&format!("</{name}>"))? + start;
        Some(text[start..end].trim())
    };
    let name = tag("command-name").filter(|n| !n.is_empty())?;
    let name = if name.starts_with('/') {
        name.to_owned()
    } else {
        format!("/{name}")
    };
    Some(match tag("command-args").filter(|a| !a.is_empty()) {
        Some(args) => one_line(&format!("{name} {args}")),
        None => name,
    })
}

/// 공백을 한 칸으로 줄이고 [`PROMPT_CHARS`]자까지 자른다.
pub(crate) fn one_line(s: &str) -> String {
    let mut out = s.split_whitespace().collect::<Vec<_>>().join(" ");
    if let Some((i, _)) = out.char_indices().nth(PROMPT_CHARS) {
        out.truncate(i);
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    const ID: &str = "0b6c5f5e-6d3a-4c0b-9a51-3f1f0c2d9e7a";

    fn write(dir: &Path, folder: &str, id: &str, lines: &[Value]) -> PathBuf {
        let d = dir.join(folder);
        std::fs::create_dir_all(&d).unwrap();
        let p = d.join(format!("{id}.jsonl"));
        let body: String = lines.iter().map(|l| format!("{l}\n")).collect();
        std::fs::write(&p, body).unwrap();
        p
    }

    fn user(text: Value) -> Value {
        json!({"type":"user","cwd":"C:\\work\\app","gitBranch":"main","sessionId":ID,
               "message":{"role":"user","content":text}})
    }

    fn now() -> SystemTime {
        SystemTime::now()
    }

    #[test]
    fn recent_files_preserve_order_at_ties() {
        let input = (0..1000).map(|i| {
            (
                PathBuf::from(i.to_string()),
                SystemTime::UNIX_EPOCH + std::time::Duration::from_secs(i % 7),
                i,
            )
        });
        let mut expected: Vec<_> = input.clone().collect();
        expected.sort_by_key(|f| std::cmp::Reverse(f.1));
        assert_eq!(most_recent(input), expected[..MAX_FILES]);
    }

    #[test]
    fn reads_folder_branch_title_and_first_human_prompt() {
        let dir = tempfile::tempdir().unwrap();
        let p = write(
            dir.path(),
            "C--work-app",
            ID,
            &[
                json!({"type":"custom-title","customTitle":"old","sessionId":ID}),
                json!({"type":"system","cwd":"C:\\work\\app","gitBranch":"main"}),
                json!({"type":"user","isMeta":true,"cwd":"C:\\work\\app","message":{"content":"meta"}}),
                user(json!("<command-name>/clear</command-name>")),
                json!({"type":"user","origin":{"kind":"peer"},"cwd":"C:\\work\\app","message":{"content":"from peer"}}),
                json!({"type":"user","isSidechain":true,"cwd":"C:\\work\\app","message":{"content":"side"}}),
                user(json!([{"type":"tool_result","content":"x"}])),
                user(json!([{"type":"text","text":"  로그인\n  고쳐 줘 "}])),
                user(json!("second")),
                json!({"type":"ai-title","aiTitle":"로그인 버그","sessionId":ID}),
                json!({"type":"assistant","gitBranch":"feat/login","cwd":"C:\\work\\app"}),
            ],
        );
        let s = scan_file(&p, now()).unwrap();
        assert_eq!(s.session_id, ID);
        assert_eq!(s.cwd, PathBuf::from("C:\\work\\app"));
        assert_eq!(s.first_prompt, "로그인 고쳐 줘");
        assert_eq!(s.branch.as_deref(), Some("feat/login"), "마지막 브랜치");
        assert_eq!(
            s.title.as_deref(),
            Some("old"),
            "사용자 제목이 자동 제목보다 먼저"
        );
    }

    #[test]
    fn slash_command_is_the_prompt_only_when_nothing_was_typed() {
        let dir = tempfile::tempdir().unwrap();
        let cmd = |name: &str, args: &str| {
            user(json!(format!(
                "<command-message>x</command-message>
<command-name>{name}</command-name>
<command-args>{args}</command-args>"
            )))
        };
        let p = write(
            dir.path(),
            "f",
            ID,
            &[
                cmd("/clear", ""),
                cmd("/review", " 123 "),
                user(json!("<local-command-stdout>ok</local-command-stdout>")),
            ],
        );
        assert_eq!(
            scan_file(&p, now()).unwrap().first_prompt,
            "/review 123",
            "친 글이 없으면 /clear 말고 첫 명령"
        );
        let p = write(dir.path(), "g", ID, &[cmd("/clear", "")]);
        assert_eq!(scan_file(&p, now()).unwrap().first_prompt, "/clear");
        let p = write(
            dir.path(),
            "h",
            ID,
            &[cmd("/review", "1"), user(json!("고쳐 줘"))],
        );
        assert_eq!(scan_file(&p, now()).unwrap().first_prompt, "고쳐 줘");
    }

    #[test]
    fn ai_title_is_used_when_no_custom_title() {
        let dir = tempfile::tempdir().unwrap();
        let p = write(
            dir.path(),
            "f",
            ID,
            &[
                user(json!("hi")),
                json!({"type":"ai-title","aiTitle":"인사"}),
            ],
        );
        assert_eq!(scan_file(&p, now()).unwrap().title.as_deref(), Some("인사"));
    }

    #[test]
    fn empty_broken_or_promptless_files_are_skipped() {
        let dir = tempfile::tempdir().unwrap();
        let d = dir.path().join("f");
        std::fs::create_dir_all(&d).unwrap();
        let empty = d.join(format!("{ID}.jsonl"));
        std::fs::write(&empty, "").unwrap();
        assert_eq!(scan_file(&empty, now()), None);
        std::fs::write(&empty, "not json\n{\"type\":\"user\"\n").unwrap();
        assert_eq!(scan_file(&empty, now()), None);
        let p = write(
            dir.path(),
            "g",
            ID,
            &[json!({"type":"system","cwd":"C:\\x"})],
        );
        assert_eq!(scan_file(&p, now()), None, "프롬프트가 없으면 뺀다");
    }

    #[test]
    fn long_prompts_are_cut_to_one_line() {
        let long = "가".repeat(PROMPT_CHARS + 50);
        let dir = tempfile::tempdir().unwrap();
        let p = write(dir.path(), "f", ID, &[user(json!(long))]);
        let s = scan_file(&p, now()).unwrap();
        assert_eq!(s.first_prompt.chars().count(), PROMPT_CHARS);
    }

    #[test]
    fn scan_lists_newest_first_and_skips_unsafe_names() {
        let dir = tempfile::tempdir().unwrap();
        write(dir.path(), "a", "aaa", &[user(json!("one"))]);
        std::thread::sleep(std::time::Duration::from_millis(30));
        write(dir.path(), "b", "bbb", &[user(json!("two"))]);
        write(dir.path(), "b", "-bad", &[user(json!("x"))]);
        std::fs::write(dir.path().join("b").join("notes.txt"), "x").unwrap();
        let cache = Cache::default();
        let ids: Vec<String> = scan(dir.path(), &cache)
            .into_iter()
            .map(|s| s.session_id)
            .collect();
        assert_eq!(ids, vec!["bbb", "aaa"]);
        assert!(scan(&dir.path().join("missing"), &cache).is_empty());
    }

    #[test]
    fn cache_rereads_only_changed_files() {
        let dir = tempfile::tempdir().unwrap();
        let p = write(dir.path(), "a", "aaa", &[user(json!("one"))]);
        let cache = Cache::default();
        assert_eq!(scan(dir.path(), &cache)[0].first_prompt, "one");
        std::fs::write(&p, format!("{}\n", user(json!("changed!")))).unwrap();
        assert_eq!(scan(dir.path(), &cache)[0].first_prompt, "changed!");
        std::fs::remove_file(&p).unwrap();
        assert!(scan(dir.path(), &cache).is_empty());
        assert!(cache.lock().is_empty(), "지운 파일은 잊는다");
    }

    #[test]
    fn find_locates_a_session_in_any_folder() {
        let dir = tempfile::tempdir().unwrap();
        write(dir.path(), "x", ID, &[user(json!("hello"))]);
        assert_eq!(find(dir.path(), ID).unwrap().first_prompt, "hello");
        assert!(find(dir.path(), "nope").is_none());
        assert!(find(dir.path(), "../x").is_none());
    }

    #[test]
    fn title_after_a_huge_middle_is_found_in_the_tail() {
        let dir = tempfile::tempdir().unwrap();
        let big = "x".repeat(200 * 1024);
        let p = write(
            dir.path(),
            "f",
            ID,
            &[
                user(json!("start")),
                json!({"type":"assistant","note":big}),
                json!({"type":"custom-title","customTitle":"끝 제목"}),
            ],
        );
        assert_eq!(
            scan_file(&p, now()).unwrap().title.as_deref(),
            Some("끝 제목")
        );
    }
}
