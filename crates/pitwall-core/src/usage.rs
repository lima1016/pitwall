//! 토큰 사용량·비용 집계 (DESIGN.md 3.3, 선택 기능).
//!
//! Claude Code 트랜스크립트(`<홈>/<인코딩된 cwd>/<session_id>.jsonl`)의 `cost-state` 줄을 읽는다.
//! 읽기 전용이고, 못 읽는 것은 오류가 아니라 빈 결과로 본다.

use std::collections::HashMap;
use std::ffi::OsString;
use std::path::{Path, PathBuf};
use std::sync::{LazyLock, Mutex};
use std::time::SystemTime;

use memchr::memmem;
use serde::Serialize;

/// 모델 하나의 사용량 합계.
#[derive(Debug, Clone, Default, PartialEq, Serialize)]
pub struct ModelUsage {
    pub model: String,
    pub input_tokens: u64,
    pub output_tokens: u64,
    pub thinking_tokens: u64,
    pub cache_read_tokens: u64,
    pub cache_creation_tokens: u64,
    pub cost_usd: f64,
}

/// 세션 하나의 사용량. 토큰은 모든 모델의 합계다.
#[derive(Debug, Clone, Default, PartialEq, Serialize)]
pub struct SessionUsage {
    pub session_id: String,
    pub cost_usd: f64,
    pub input_tokens: u64,
    pub output_tokens: u64,
    pub thinking_tokens: u64,
    pub cache_read_tokens: u64,
    pub cache_creation_tokens: u64,
    /// 모델별 합산용. API에는 내보내지 않는다.
    #[serde(skip)]
    pub models: Vec<ModelUsage>,
}

/// 프로젝트(루트 + worktree) 사용량.
#[derive(Debug, Clone, Default, PartialEq, Serialize)]
pub struct ProjectUsage {
    pub total_cost_usd: f64,
    pub by_model: Vec<ModelUsage>,
    pub sessions: Vec<SessionUsage>,
}

/// cwd를 Claude Code 트랜스크립트 폴더 이름으로 바꾼다: ASCII 영문/숫자가 아닌 문자는
/// 하나하나 `-`로 (연속돼도 합치지 않고, 대소문자는 유지) (DESIGN.md 3.3).
/// 결과는 `[A-Za-z0-9-]`뿐이라 구분자·`.`·`..`·NUL이 남지 않고 트랜스크립트 홈 바로 아래 한 단계만 가리킨다.
/// 비어 있으면 None.
pub fn encode_cwd(cwd: &Path) -> Option<String> {
    let name: String = cwd
        .to_string_lossy()
        .chars()
        .map(|c| if c.is_ascii_alphanumeric() { c } else { '-' })
        .collect();
    (!name.is_empty()).then_some(name)
}

/// 트랜스크립트 홈 계산 (환경을 직접 읽지 않는 순수 함수).
/// `config_dir`가 있고 비어 있지 않으면 `<config_dir>/projects`, 아니면 `<home>/.claude/projects`.
pub fn projects_dir_from(config_dir: Option<OsString>, home: Option<PathBuf>) -> Option<PathBuf> {
    match config_dir.filter(|d| !d.is_empty()) {
        Some(dir) => Some(PathBuf::from(dir).join("projects")),
        None => home.map(|h| h.join(".claude").join("projects")),
    }
}

/// 이 PC의 트랜스크립트 홈: `CLAUDE_CONFIG_DIR/projects` 또는 `~/.claude/projects`.
/// 홈 디렉터리는 `paths::home_dir` (Windows는 `USERPROFILE`)로 찾는다.
pub fn claude_projects_dir() -> Option<PathBuf> {
    projects_dir_from(
        std::env::var_os("CLAUDE_CONFIG_DIR"),
        crate::paths::home_dir(),
    )
}

/// 줄에 `cost-state`가 들어 있는지. 큰 줄을 JSON으로 파싱하기 전에 거르는 용도.
fn mentions_cost_state(line: &[u8]) -> bool {
    static FINDER: LazyLock<memmem::Finder<'static>> =
        LazyLock::new(|| memmem::Finder::new(b"cost-state"));
    FINDER.find(line).is_some()
}

/// 캐시에 두는 파일 수 상한. 넘으면 비우고 다시 채운다 (지워진 트랜스크립트가 쌓이지 않게).
const CACHE_MAX_FILES: usize = 4096;

struct Cached {
    len: u64,
    modified: Option<SystemTime>,
    usage: Option<SessionUsage>,
}

/// 파일별 읽은 결과. (경로, 크기, 수정 시각)이 같으면 다시 읽지 않는다.
/// 요청마다 모든 트랜스크립트를 다시 읽지 않으려고 둔다. 읽는 동안에는 잠그지 않는다.
#[derive(Default)]
struct FileCache {
    files: Mutex<HashMap<PathBuf, Cached>>,
}

impl FileCache {
    fn get(
        &self,
        path: &Path,
        len: u64,
        modified: Option<SystemTime>,
        read: impl FnOnce() -> Option<SessionUsage>,
    ) -> Option<SessionUsage> {
        let lock = || self.files.lock().unwrap_or_else(|e| e.into_inner());
        if let Some(c) = lock().get(path)
            && c.len == len
            && c.modified == modified
        {
            return c.usage.clone();
        }
        let usage = read();
        let mut files = lock();
        if files.len() >= CACHE_MAX_FILES {
            files.clear();
        }
        files.insert(
            path.to_owned(),
            Cached {
                len,
                modified,
                usage: usage.clone(),
            },
        );
        usage
    }
}

static FILE_CACHE: LazyLock<FileCache> = LazyLock::new(FileCache::default);

fn tokens(v: Option<&serde_json::Value>) -> u64 {
    v.and_then(serde_json::Value::as_u64).unwrap_or(0)
}

fn money(v: Option<&serde_json::Value>) -> f64 {
    v.and_then(serde_json::Value::as_f64)
        .filter(|c| c.is_finite() && *c >= 0.0)
        .unwrap_or(0.0)
}

/// `cost-state` 줄 하나를 읽는다. 다른 type이거나 JSON 객체가 아니면 None.
/// 필드 하나가 이상하면 그 필드만 0으로 본다.
fn parse_cost_state(line: &str) -> Option<SessionUsage> {
    let v: serde_json::Value = serde_json::from_str(line).ok()?;
    if v.get("type")?.as_str()? != "cost-state" {
        return None;
    }
    let mut models: Vec<ModelUsage> = v
        .get("modelUsage")
        .and_then(serde_json::Value::as_object)
        .map(|m| {
            m.iter()
                .filter(|(_, u)| u.is_object())
                .map(|(name, u)| ModelUsage {
                    model: name.clone(),
                    input_tokens: tokens(u.get("inputTokens")),
                    output_tokens: tokens(u.get("outputTokens")),
                    thinking_tokens: tokens(u.get("thinkingTokens")),
                    cache_read_tokens: tokens(u.get("cacheReadInputTokens")),
                    cache_creation_tokens: tokens(u.get("cacheCreationInputTokens")),
                    cost_usd: money(u.get("costUSD")),
                })
                .collect()
        })
        .unwrap_or_default();
    models.sort_by(|a, b| a.model.cmp(&b.model));
    let sum = |f: fn(&ModelUsage) -> u64| models.iter().fold(0u64, |t, m| t.saturating_add(f(m)));
    Some(SessionUsage {
        session_id: v
            .get("sessionId")
            .and_then(serde_json::Value::as_str)
            .unwrap_or_default()
            .to_owned(),
        cost_usd: money(v.get("totalCostUSD")),
        input_tokens: sum(|m| m.input_tokens),
        output_tokens: sum(|m| m.output_tokens),
        thinking_tokens: sum(|m| m.thinking_tokens),
        cache_read_tokens: sum(|m| m.cache_read_tokens),
        cache_creation_tokens: sum(|m| m.cache_creation_tokens),
        models,
    })
}

/// 파일 하나에서 세션 사용량을 읽는다: `cost-state` 중 `totalCostUSD`가 가장 큰 줄 (같으면 뒤의 줄).
/// 줄 단위로 읽고 깨진 줄은 건너뛴다. 못 열거나 `cost-state`가 없으면 None.
pub fn read_session_file(path: &Path) -> Option<SessionUsage> {
    use std::io::BufRead;
    let mut reader = std::io::BufReader::new(std::fs::File::open(path).ok()?);
    let mut best: Option<SessionUsage> = None;
    let mut buf = Vec::new();
    loop {
        buf.clear();
        // 읽다가 오류가 나면 거기까지 읽은 것만 쓴다.
        match reader.read_until(b'\n', &mut buf) {
            Ok(0) | Err(_) => break,
            Ok(_) => {}
        }
        if !mentions_cost_state(&buf) {
            continue;
        }
        let Some(found) = parse_cost_state(&String::from_utf8_lossy(&buf)) else {
            continue;
        };
        if best.as_ref().is_none_or(|b| found.cost_usd >= b.cost_usd) {
            best = Some(found);
        }
    }
    let mut usage = best?;
    if usage.session_id.is_empty() {
        usage.session_id = path.file_stem()?.to_string_lossy().into_owned();
    }
    Some(usage)
}

/// cwd 하나의 트랜스크립트 폴더에 있는 세션들. 폴더가 없거나 못 읽으면 빈 목록.
pub fn sessions_for_cwd(projects_dir: &Path, cwd: &Path) -> Vec<SessionUsage> {
    let Some(name) = encode_cwd(cwd) else {
        return Vec::new();
    };
    let Ok(entries) = std::fs::read_dir(projects_dir.join(name)) else {
        return Vec::new();
    };
    entries
        .flatten()
        // 일반 파일만. 심볼릭 링크나 폴더는 열지 않는다.
        .filter(|e| e.file_type().is_ok_and(|t| t.is_file()))
        .filter(|e| {
            e.path()
                .extension()
                .is_some_and(|x| x.eq_ignore_ascii_case("jsonl"))
        })
        .filter_map(|e| {
            let path = e.path();
            // 크기·시각을 못 읽으면 캐시 없이 읽는다.
            let Ok(meta) = e.metadata() else {
                return read_session_file(&path);
            };
            FILE_CACHE.get(&path, meta.len(), meta.modified().ok(), || {
                read_session_file(&path)
            })
        })
        .collect()
}

/// 여러 cwd의 세션을 모아 합산한다. 인코딩 결과가 같은 폴더는 한 번만 읽는다.
pub fn usage_for_cwds(projects_dir: &Path, cwds: &[PathBuf]) -> ProjectUsage {
    let mut seen = std::collections::HashSet::new();
    let mut sessions = Vec::new();
    for cwd in cwds {
        let Some(name) = encode_cwd(cwd) else {
            continue;
        };
        let key = if cfg!(windows) {
            name.to_lowercase()
        } else {
            name
        };
        if seen.insert(key) {
            sessions.extend(sessions_for_cwd(projects_dir, cwd));
        }
    }

    let mut totals: std::collections::BTreeMap<String, ModelUsage> = Default::default();
    for m in sessions.iter().flat_map(|s| &s.models) {
        let t = totals.entry(m.model.clone()).or_insert_with(|| ModelUsage {
            model: m.model.clone(),
            ..Default::default()
        });
        t.input_tokens = t.input_tokens.saturating_add(m.input_tokens);
        t.output_tokens = t.output_tokens.saturating_add(m.output_tokens);
        t.thinking_tokens = t.thinking_tokens.saturating_add(m.thinking_tokens);
        t.cache_read_tokens = t.cache_read_tokens.saturating_add(m.cache_read_tokens);
        t.cache_creation_tokens = t
            .cache_creation_tokens
            .saturating_add(m.cache_creation_tokens);
        t.cost_usd += m.cost_usd;
    }
    let mut by_model: Vec<ModelUsage> = totals.into_values().collect();
    by_model.sort_by(|a, b| {
        b.cost_usd
            .total_cmp(&a.cost_usd)
            .then_with(|| a.model.cmp(&b.model))
    });
    sessions.sort_by(|a, b| {
        b.cost_usd
            .total_cmp(&a.cost_usd)
            .then_with(|| a.session_id.cmp(&b.session_id))
    });
    ProjectUsage {
        total_cost_usd: sessions.iter().map(|s| s.cost_usd).sum(),
        by_model,
        sessions,
    }
}

/// 프로젝트 루트와 그 모든 git worktree의 사용량. git 저장소가 아니면 루트만 본다.
pub fn project_usage(projects_dir: &Path, root: &Path) -> ProjectUsage {
    let mut cwds = vec![root.to_path_buf()];
    cwds.extend(crate::git::worktree_paths(root));
    usage_for_cwds(projects_dir, &cwds)
}

#[cfg(test)]
mod tests;
