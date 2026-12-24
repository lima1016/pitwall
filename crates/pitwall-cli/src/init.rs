//! `pitwall init`: Claude Code 사용자 설정에 hook을 설치/제거한다 (DESIGN.md 4.1).
//! 원칙: 백업 → 병합 → diff 확인 → 쓰기. 기존 hook은 지우거나 바꾸지 않는다.
//! 파싱할 수 없는 파일에는 절대 쓰지 않는다.

use std::io::{BufRead, Write};
use std::path::{Path, PathBuf};

use pitwall_core::agent::Agent;
use pitwall_core::hooks::HookKind;
use serde_json::{Map, Value, json};

#[derive(Debug, thiserror::Error)]
pub enum InitError {
    #[error("{path} is not valid JSON, so it was not modified: {source}")]
    BadJson {
        path: PathBuf,
        source: serde_json::Error,
    },
    #[error("{0}")]
    BadShape(String),
    #[error("{path}: {source}")]
    Io {
        path: PathBuf,
        source: std::io::Error,
    },
}

/// settings.json에 넣는 hook 명령. 실행 파일 절대 경로를 쓴다.
/// `/`로 통일해서 bash, cmd 어느 쪽에서 실행돼도 경로가 깨지지 않게 한다.
pub fn hook_command(exe: &Path, kind: HookKind) -> String {
    let exe = exe.to_string_lossy().replace('\\', "/");
    format!("\"{exe}\" hook {}", kind.as_str())
}

/// 전역 `settings.json`에 넣는 Claude Code hook 이벤트 (DESIGN.md 4.1). `Interrupt`는 세션 hook에만 있다.
pub const CLAUDE_EVENTS: [HookKind; 10] = [
    HookKind::SessionStart,
    HookKind::SessionEnd,
    HookKind::UserPromptSubmit,
    HookKind::PreToolUse,
    HookKind::PostToolUse,
    HookKind::PostToolUseFailure,
    HookKind::Notification,
    HookKind::Stop,
    HookKind::StopFailure,
    HookKind::PermissionRequest,
];

/// Codex hook 이벤트 (DESIGN.md 4.1). Codex에 없는 `Notification`·`StopFailure`는 뺀다.
pub const CODEX_EVENTS: [HookKind; 7] = [
    HookKind::SessionStart,
    HookKind::SessionEnd,
    HookKind::UserPromptSubmit,
    HookKind::PreToolUse,
    HookKind::PostToolUse,
    HookKind::PermissionRequest,
    HookKind::Stop,
];

/// 에이전트별 전역 hook 명령. Codex는 `--agent codex`를 붙이고, Windows에서는 Codex가 PowerShell로 돌리므로
/// `& `로 시작한다(따옴표로 시작하는 명령은 문자열로 읽혀 실행되지 않는다).
pub fn hook_command_for(exe: &Path, kind: HookKind, agent: Agent) -> String {
    match agent {
        Agent::Claude => hook_command(exe, kind),
        Agent::Codex => {
            let base = format!("{} --agent codex", hook_command(exe, kind));
            if !cfg!(windows) {
                return base;
            }
            // PowerShell 큰따옴표 안에서는 `$`·백틱이 풀린다. 그런 경로만 작은따옴표(`'`는 `''`)로 감싼다.
            let path = exe.to_string_lossy().replace('\\', "/");
            if path.contains(['$', '`', '"']) {
                let quoted = path.replace('\'', "''");
                format!("& '{quoted}' hook {} --agent codex", kind.as_str())
            } else {
                format!("& {base}")
            }
        }
    }
}

/// Claude Code가 끝나기를 기다리지 않는 전역 hook: 도구 전·후·실패(DESIGN.md 4.1). 세션 hook은 http라 async가 없다.
/// 도구마다 기다렸다. 늦게 와도 state.rs가 거른다. Codex는 기다리지 않는 hook이 없다.
fn is_async(kind: HookKind, agent: Agent) -> bool {
    agent == Agent::Claude
        && matches!(
            kind,
            HookKind::PreToolUse | HookKind::PostToolUse | HookKind::PostToolUseFailure
        )
}

fn kinds(agent: Agent) -> &'static [HookKind] {
    match agent {
        Agent::Claude => &CLAUDE_EVENTS,
        Agent::Codex => &CODEX_EVENTS,
    }
}

/// 세션 hook으로 실행될 때 `pitwall hook <event>` 뒤에 붙는 표시 (DESIGN.md 4.5 "세션 hook").
pub const SESSION_FLAG: &str = "--session";

/// owned 세션의 statusLine 명령. hook 명령처럼 `/` 경로를 따옴표로 감싼다.
pub fn statusline_command(exe: &Path) -> String {
    let exe = exe.to_string_lossy().replace('\\', "/");
    format!("\"{exe}\" statusline")
}

/// http 세션 hook 응답 한도(초). Claude Code가 응답을 기다리므로 짧게. 권한 요청은 서버 대기(리더 팀 300초)보다 조금 길게.
const HTTP_HOOK_TIMEOUT: u64 = 2;
const HTTP_PERMISSION_TIMEOUT: u64 = 310;

/// owned 세션에 `claude --settings`로 넘기는 설정. `SessionStart`는 `--session` 표시를 단 command(http를 받지 않는다),
/// 나머지는 이 서버로 바로 보내는 http hook(이벤트마다 프로세스를 띄우지 않는다, 인증은 tag별 hook 비밀값).
/// 상태 줄은 `pitwall statusline`(컨텍스트 사용률을 보내고 사용자 상태 줄을 이어 실행). 사용자 `settings.json`에는 쓰지 않는다.
/// `interrupt`: `Interrupt`도 넣는다. 이 이벤트를 모르는 Claude Code는 시작할 때마다 경고 창을 띄우므로 버전을 확인한 뒤에만.
pub fn session_settings(exe: &Path, port: u16, interrupt: bool) -> Value {
    let hooks: Map<String, Value> = HookKind::ALL
        .into_iter()
        .filter(|k| interrupt || *k != HookKind::Interrupt)
        .map(|kind| {
            let hook = if kind == HookKind::SessionStart {
                let command = format!("{} {SESSION_FLAG}", hook_command(exe, kind));
                json!({ "type": "command", "command": command })
            } else {
                let timeout = if kind == HookKind::PermissionRequest {
                    HTTP_PERMISSION_TIMEOUT
                } else {
                    HTTP_HOOK_TIMEOUT
                };
                json!({
                    "type": "http",
                    "url": format!("http://127.0.0.1:{port}/hooks/{}", kind.as_str()),
                    "headers": {
                        "Authorization": format!("Bearer ${}", pitwall_core::pty::HOOK_KEY_ENV),
                        "X-Pitwall-Session-Tag": format!("${}", pitwall_core::pty::SESSION_TAG_ENV),
                        "X-Pitwall-Hook-Source": "session",
                    },
                    "allowedEnvVars": [pitwall_core::pty::HOOK_KEY_ENV, pitwall_core::pty::SESSION_TAG_ENV],
                    "timeout": timeout,
                })
            };
            (kind.as_str().to_owned(), json!([{ "hooks": [hook] }]))
        })
        .collect();
    json!({
        "hooks": hooks,
        "statusLine": { "type": "command", "command": statusline_command(exe), "padding": 0 },
    })
}

/// [`session_settings`]를 파일로 쓴다(폴더가 없으면 만든다). 같은 내용이면 다시 써도 된다.
/// 원자적으로 쓴다: 쓰는 도중에 Claude가 읽어도 반쯤 쓴 JSON을 보지 않는다.
pub fn write_session_settings(
    path: &Path,
    exe: &Path,
    port: u16,
    interrupt: bool,
) -> Result<(), InitError> {
    let text = serde_json::to_string_pretty(&session_settings(exe, port, interrupt)).expect("json");
    pitwall_core::atomic_file::write_atomic(path, text.as_bytes()).map_err(|source| InitError::Io {
        path: path.to_path_buf(),
        source,
    })
}

/// pitwall이 추가한 명령인지. 프로그램(따옴표로 감쌌으면 따옴표 안 전체)의 파일 이름이 `pitwall`, `pitwall.exe`,
/// hook 사본 `pitwall-hook(.exe)`이고 첫 인자가 `hook`이어야 한다. 설치 경로에 ` hook `이 들어 있어도 된다.
/// PowerShell 호출 연산자 `& `로 시작하는 Codex 명령(Windows)도 같다.
pub fn is_pitwall_command(cmd: &str) -> bool {
    pitwall_args(cmd).is_some()
}

/// pitwall hook 명령이면 그 이벤트 이름(`hook` 다음 인자).
fn pitwall_hook_event(cmd: &str) -> Option<&str> {
    pitwall_args(cmd)?.split_whitespace().nth(1)
}

/// pitwall hook 명령이면 프로그램 뒤 인자 부분(`hook …`).
fn pitwall_args(cmd: &str) -> Option<&str> {
    pitwall_parts(cmd).map(|(_, rest)| rest)
}

/// pitwall hook 명령이면 (프로그램 경로, 뒤 인자 부분). PowerShell 작은따옴표 경로의 `''`는 그대로 둔다.
fn pitwall_parts(cmd: &str) -> Option<(&str, &str)> {
    let cmd = cmd.trim_start();
    let cmd = cmd.strip_prefix('&').map_or(cmd, str::trim_start);
    let (program, rest) = if let Some(quoted) = cmd.strip_prefix('"') {
        quoted.split_once('"')?
    } else if let Some(quoted) = cmd.strip_prefix('\'') {
        split_single_quoted(quoted)?
    } else {
        cmd.split_at(cmd.find(char::is_whitespace).unwrap_or(cmd.len()))
    };
    // 따옴표 바로 뒤에 붙은 인자(`"…"hook`)는 셸에서 프로그램 이름의 일부가 된다.
    if !rest.starts_with(char::is_whitespace) {
        return None;
    }
    if !rest
        .split_whitespace()
        .next()
        .is_some_and(|a| a.eq_ignore_ascii_case("hook"))
    {
        return None;
    }
    let name = program.rsplit(['/', '\\']).next().unwrap_or(program);
    ["pitwall", "pitwall.exe", "pitwall-hook", "pitwall-hook.exe"]
        .iter()
        .any(|n| name.eq_ignore_ascii_case(n))
        .then_some((program, rest))
}

/// PowerShell 작은따옴표 문자열(`''`는 `'` 하나)의 끝에서 나눈다: (따옴표 안, 닫는 따옴표 뒤).
fn split_single_quoted(s: &str) -> Option<(&str, &str)> {
    let bytes = s.as_bytes();
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'\'' {
            if bytes.get(i + 1) == Some(&b'\'') {
                i += 2;
                continue;
            }
            return Some((&s[..i], &s[i + 1..]));
        }
        i += 1;
    }
    None
}

/// 그 이벤트 자리의 pitwall 명령인지. Claude는 예전 규칙 그대로(`--session` 줄은 남의 것으로 본다),
/// Codex는 형태(따옴표·`& `·`--agent`)와 상관없이 이벤트 이름으로 본다.
fn is_ours(cmd: &str, kind: HookKind, agent: Agent) -> bool {
    match agent {
        Agent::Claude => {
            is_pitwall_command(cmd) && cmd.ends_with(&format!(" hook {}", kind.as_str()))
        }
        Agent::Codex => pitwall_hook_event(cmd) == Some(kind.as_str()),
    }
}

fn shape(msg: &str) -> InitError {
    InitError::BadShape(format!(
        "unexpected settings.json shape: {msg}. Nothing was modified."
    ))
}

fn hooks_object(root: &mut Value) -> Result<&mut Map<String, Value>, InitError> {
    let obj = root
        .as_object_mut()
        .ok_or_else(|| shape("top level is not an object"))?;
    obj.entry("hooks")
        .or_insert_with(|| json!({}))
        .as_object_mut()
        .ok_or_else(|| shape("\"hooks\" is not an object"))
}

/// pitwall hook을 추가한다. 이미 있으면 그대로, 경로가 바뀌었으면 명령만 고친다.
#[cfg(test)]
pub fn install(root: &mut Value, exe: &Path) -> Result<(), InitError> {
    install_for(root, exe, Agent::Claude)
}

/// [`install`]의 에이전트별 판. Codex는 같은 이벤트의 pitwall 명령을 첫 자리 하나만 남긴다
/// (Codex 앱이 Claude Code 설정에서 복사해 온 옛 명령이 겹쳐 있을 수 있다).
pub fn install_for(root: &mut Value, exe: &Path, agent: Agent) -> Result<(), InitError> {
    let hooks = hooks_object(root)?;
    for &kind in kinds(agent) {
        let wanted = hook_command_for(exe, kind, agent);
        let groups = hooks
            .entry(kind.as_str())
            .or_insert_with(|| json!([]))
            .as_array_mut()
            .ok_or_else(|| shape(&format!("hooks.{} is not an array", kind.as_str())))?;

        let mut found = false;
        for list in groups
            .iter_mut()
            .filter_map(|g| g.get_mut("hooks").and_then(Value::as_array_mut))
        {
            list.retain_mut(|handler| {
                let ours = handler
                    .get("command")
                    .and_then(Value::as_str)
                    .is_some_and(|c| is_ours(c, kind, agent));
                if !ours {
                    return true;
                }
                if found && agent == Agent::Codex {
                    return false;
                }
                found = true;
                handler["command"] = Value::String(wanted.clone());
                if is_async(kind, agent) {
                    handler["async"] = json!(true);
                } else if let Some(h) = handler.as_object_mut() {
                    h.remove("async");
                }
                true
            });
        }
        if agent == Agent::Codex {
            groups.retain(|g| {
                g.get("hooks")
                    .and_then(Value::as_array)
                    .is_none_or(|l| !l.is_empty())
            });
        }
        if !found {
            let mut handler = json!({ "type": "command", "command": wanted });
            if is_async(kind, agent) {
                handler["async"] = json!(true);
            }
            groups.push(json!({ "hooks": [handler] }));
        }
    }
    Ok(())
}

/// pitwall이 추가한 hook만 제거한다. 비게 된 그룹과 배열도 정리한다.
pub fn uninstall(root: &mut Value) -> Result<(), InitError> {
    let Some(obj) = root.as_object_mut() else {
        return Err(shape("top level is not an object"));
    };
    let Some(hooks) = obj.get_mut("hooks") else {
        return Ok(());
    };
    let hooks = hooks
        .as_object_mut()
        .ok_or_else(|| shape("\"hooks\" is not an object"))?;
    for groups in hooks.values_mut().filter_map(Value::as_array_mut) {
        for group in groups.iter_mut() {
            if let Some(list) = group.get_mut("hooks").and_then(Value::as_array_mut) {
                list.retain(|h| {
                    !h.get("command")
                        .and_then(Value::as_str)
                        .is_some_and(is_pitwall_command)
                });
            }
        }
        groups.retain(|g| {
            g.get("hooks")
                .and_then(Value::as_array)
                .is_none_or(|l| !l.is_empty())
        });
    }
    hooks.retain(|_, v| v.as_array().is_none_or(|a| !a.is_empty()));
    if hooks.is_empty() {
        obj.remove("hooks");
    }
    Ok(())
}

/// UTF-8 BOM. 메모장 등이 붙인다. 읽을 때 떼고, 쓸 때 원래 있었으면 다시 붙인다.
const BOM: char = '\u{feff}';

/// 파일 내용을 JSON으로 읽는다. 없거나 비었으면 빈 객체. 앞의 BOM은 무시한다.
fn parse(original: Option<&str>, path: &Path) -> Result<Value, InitError> {
    match original.map(|t| t.strip_prefix(BOM).unwrap_or(t)) {
        Some(text) if !text.trim().is_empty() => {
            serde_json::from_str(text).map_err(|source| InitError::BadJson {
                path: path.to_owned(),
                source,
            })
        }
        _ => Ok(json!({})),
    }
}

/// 설정 파일을 읽는다. 없으면 None.
fn read_settings(path: &Path) -> Result<Option<String>, InitError> {
    match std::fs::read_to_string(path) {
        Ok(t) => Ok(Some(t)),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(None),
        Err(source) => Err(InitError::Io {
            path: path.to_owned(),
            source,
        }),
    }
}

/// hook 설치 상태.
#[derive(Debug, Clone, Copy, PartialEq, Eq, serde::Serialize)]
#[serde(rename_all = "lowercase")]
pub enum HookState {
    /// 모든 이벤트에 지금 실행 파일 경로의 pitwall 명령이 있다.
    Installed,
    /// pitwall 명령이 하나도 없다.
    Missing,
    /// pitwall 명령은 있지만 빠진 이벤트가 있거나 실행 파일 경로가 다르다.
    Outdated,
}

/// 모든 hook 명령 문자열. 모양이 다른 곳은 건너뛴다(읽기 전용).
fn all_commands(root: &Value) -> impl Iterator<Item = (&str, &str)> {
    all_handlers(root)
        .filter_map(|(event, h)| h.get("command").and_then(Value::as_str).map(|c| (event, c)))
}

/// 모든 hook 항목과 그 이벤트. 모양이 다른 곳은 건너뛴다(읽기 전용).
fn all_handlers(root: &Value) -> impl Iterator<Item = (&str, &Value)> {
    root.get("hooks")
        .and_then(Value::as_object)
        .into_iter()
        .flatten()
        .filter_map(|(event, groups)| groups.as_array().map(|g| (event.as_str(), g)))
        .flat_map(|(event, groups)| {
            groups
                .iter()
                .filter_map(|g| g.get("hooks").and_then(Value::as_array))
                .flatten()
                .map(move |h| (event, h))
        })
}

/// 그 이벤트 자리에 있는 pitwall 명령들.
fn ours_for(root: &Value, kind: HookKind, agent: Agent) -> Vec<&str> {
    all_commands(root)
        .filter(|(event, c)| *event == kind.as_str() && is_ours(c, kind, agent))
        .map(|(_, c)| c)
        .collect()
}

#[cfg(test)]
pub fn state_of(root: &Value, exe: &Path) -> HookState {
    state_of_for(root, exe, Agent::Claude)
}

pub fn state_of_for(root: &Value, exe: &Path, agent: Agent) -> HookState {
    if !all_commands(root).any(|(_, c)| is_pitwall_command(c)) {
        return HookState::Missing;
    }
    if matches_exe(root, exe, agent) || on_other_copy(root, exe, agent) {
        HookState::Installed
    } else {
        HookState::Outdated
    }
}

/// 모든 이벤트가 `exe` 대신 다른 pitwall 홈의 있는 hook 사본(`<홈>/bin/pitwall-hook.exe`)으로 연결돼 있는지.
/// 설치본과 개발 빌드는 홈이 달라 사본 경로가 다르지만, hook은 경로와 상관없이 같은 서버로 보낸다 (DESIGN.md 4.1).
pub fn on_other_copy(root: &Value, exe: &Path, agent: Agent) -> bool {
    let mut seen: Vec<PathBuf> = Vec::new();
    for (event, cmd) in all_commands(root) {
        let Some(kind) = kinds(agent).iter().find(|k| k.as_str() == event) else {
            continue;
        };
        if !is_ours(cmd, *kind, agent) {
            continue;
        }
        let Some((program, _)) = pitwall_parts(cmd) else {
            continue;
        };
        let path = PathBuf::from(program.replace("''", "'"));
        if seen.contains(&path) {
            continue;
        }
        seen.push(path.clone());
        if is_hook_copy(&path)
            && pitwall_core::paths::compare_key(&path) != pitwall_core::paths::compare_key(exe)
            && matches_exe(root, &path, agent)
        {
            return true;
        }
    }
    false
}

/// `<폴더>/bin/pitwall-hook(.exe)` 파일이 있는지.
fn is_hook_copy(path: &Path) -> bool {
    path.file_name()
        .is_some_and(|n| n.eq_ignore_ascii_case(crate::hook_exe::FILE_NAME))
        && path
            .parent()
            .and_then(Path::file_name)
            .is_some_and(|n| n.eq_ignore_ascii_case("bin"))
        && path.is_file()
}

/// 모든 이벤트에 `exe`로 만든 pitwall 명령이 맞는 async로 있는지.
fn matches_exe(root: &Value, exe: &Path, agent: Agent) -> bool {
    kinds(agent).iter().all(|&k| {
        let ours = ours_for(root, k, agent);
        let wanted = hook_command_for(exe, k, agent);
        // Codex는 옛 명령이 함께 남아 있으면 아직 고칠 것이 있다.
        ours.contains(&wanted.as_str())
            && (agent == Agent::Claude || ours.len() == 1)
            && all_handlers(root)
                .filter(|(event, h)| {
                    *event == k.as_str()
                        && h.get("command").and_then(Value::as_str) == Some(wanted.as_str())
                })
                .all(|(_, h)| {
                    (h.get("async").and_then(Value::as_bool) == Some(true)) == is_async(k, agent)
                })
    })
}

/// 설정 파일의 hook 상태. 파일이 없으면 `Missing`, JSON이 아니면 오류.
#[cfg(test)]
pub fn status(settings: &Path, exe: &Path) -> Result<HookState, InitError> {
    status_for(settings, exe, Agent::Claude)
}

pub fn status_for(settings: &Path, exe: &Path, agent: Agent) -> Result<HookState, InitError> {
    let original = read_settings(settings)?;
    Ok(state_of_for(
        &parse(original.as_deref(), settings)?,
        exe,
        agent,
    ))
}

/// [`status_for`]와 같고, 다른 pitwall 홈의 사본으로 연결돼 있는지([`on_other_copy`])도 함께.
pub fn status_detail_for(
    settings: &Path,
    exe: &Path,
    agent: Agent,
) -> Result<(HookState, bool), InitError> {
    let root = read_root(settings)?;
    let state = state_of_for(&root, exe, agent);
    let other = state == HookState::Installed && !matches_exe(&root, exe, agent);
    Ok((state, other))
}

/// 설정 파일을 읽어 JSON으로. 없으면 빈 객체.
pub fn read_root(settings: &Path) -> Result<Value, InitError> {
    let original = read_settings(settings)?;
    parse(original.as_deref(), settings)
}

/// Codex hook 파일 위치. Codex 폴더가 없으면(설치 안 됨) None.
pub fn codex_hooks_target(codex_home: Option<PathBuf>) -> Option<PathBuf> {
    codex_home
        .filter(|h| h.is_dir())
        .map(|h| h.join("hooks.json"))
}

/// Codex에서 pitwall hook을 아직 승인(`/hooks`)하지 않았는지. `config.toml`의 `[hooks.state]` 아래
/// `'<hooks.json 경로>:<event_snake>:<그룹>:<순서>'` 키가 pitwall hook 자리마다 있어야 승인된 것으로 본다.
/// 해시 일치 여부는 Codex가 판단한다. 읽지 못하거나 비활성화된 항목은 승인 완료로 표시하지 않는다.
pub fn codex_needs_trust(config: Option<&str>, root: &Value, hooks_file: &Path) -> bool {
    let Some(text) = config else {
        return true;
    };
    let Ok(cfg) = text.parse::<toml::Table>() else {
        return true;
    };
    let state = cfg
        .get("hooks")
        .and_then(|h| h.get("state"))
        .and_then(toml::Value::as_table);
    let Some(state) = state else {
        return true;
    };
    let file = pitwall_core::paths::compare_key(hooks_file);
    let trusted = |event: &str, group: usize, index: usize| {
        state.iter().any(|(k, entry)| {
            if entry.get("enabled").and_then(toml::Value::as_bool) == Some(false)
                || !entry
                    .get("trusted_hash")
                    .and_then(toml::Value::as_str)
                    .is_some_and(|v| !v.trim().is_empty())
            {
                return false;
            }
            let mut parts = k.rsplitn(4, ':');
            let (Some(i), Some(g), Some(e), Some(path)) =
                (parts.next(), parts.next(), parts.next(), parts.next())
            else {
                return false;
            };
            i == index.to_string()
                && g == group.to_string()
                && e == event
                && pitwall_core::paths::compare_key(Path::new(path)) == file
        })
    };
    CODEX_EVENTS.iter().any(|&kind| {
        let Some((group, index)) = position_of_ours(root, kind) else {
            return false;
        };
        !trusted(&snake(kind.as_str()), group, index)
    })
}

/// 그 이벤트의 Codex pitwall hook 자리(그룹, 순서).
fn position_of_ours(root: &Value, kind: HookKind) -> Option<(usize, usize)> {
    let groups = root.get("hooks")?.get(kind.as_str())?.as_array()?;
    groups.iter().enumerate().find_map(|(g, group)| {
        group
            .get("hooks")?
            .as_array()?
            .iter()
            .position(|h| {
                h.get("command")
                    .and_then(Value::as_str)
                    .is_some_and(|c| is_ours(c, kind, Agent::Codex))
            })
            .map(|i| (g, i))
    })
}

/// `PreToolUse` → `pre_tool_use` (Codex 신뢰 키의 이벤트 이름).
fn snake(name: &str) -> String {
    let mut out = String::new();
    for (i, c) in name.chars().enumerate() {
        if c.is_ascii_uppercase() && i > 0 {
            out.push('_');
        }
        out.push(c.to_ascii_lowercase());
    }
    out
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, serde::Serialize)]
#[serde(rename_all = "lowercase")]
pub enum ChangeAction {
    /// 그 이벤트에 pitwall 명령이 없어 새로 넣는다.
    Add,
    /// pitwall 명령은 있지만 실행 파일 경로가 달라 명령만 고친다.
    Update,
}

#[derive(Debug, serde::Serialize)]
pub struct Change {
    pub event: &'static str,
    pub command: String,
    pub action: ChangeAction,
}

/// 설치하면 바뀔 내용. 쓰지 않는다.
#[derive(Debug, serde::Serialize)]
pub struct Preview {
    pub settings_path: PathBuf,
    pub changes: Vec<Change>,
    /// 지금 파일 → 설치 뒤 unified diff. 바뀔 것이 없으면 빈 문자열.
    pub diff: String,
    /// 지금 파일이 있어 설치할 때 백업이 생긴다.
    pub backup: bool,
}

fn unified_diff(path: &Path, old: &str, new: &str) -> String {
    similar::TextDiff::from_lines(old, new)
        .unified_diff()
        .context_radius(3)
        .header(
            &format!("{} (current)", path.display()),
            "(after pitwall init)",
        )
        .to_string()
}

#[cfg(test)]
pub fn preview(settings: &Path, exe: &Path) -> Result<Preview, InitError> {
    preview_for(settings, exe, Agent::Claude)
}

pub fn preview_for(settings: &Path, exe: &Path, agent: Agent) -> Result<Preview, InitError> {
    let original = read_settings(settings)?;
    let root = parse(original.as_deref(), settings)?;
    let mut changes = Vec::new();
    for &kind in kinds(agent) {
        let wanted = hook_command_for(exe, kind, agent);
        let ours = ours_for(&root, kind, agent);
        let action = if ours.is_empty() {
            ChangeAction::Add
        } else if ours.iter().all(|c| *c == wanted) {
            continue;
        } else {
            ChangeAction::Update
        };
        changes.push(Change {
            event: kind.as_str(),
            command: wanted,
            action,
        });
    }
    let diff = match plan_for(original.as_deref(), settings, exe, false, agent)? {
        Some(updated) => unified_diff(settings, original.as_deref().unwrap_or_default(), &updated),
        None => String::new(),
    };
    Ok(Preview {
        settings_path: settings.to_owned(),
        changes,
        diff,
        backup: original.is_some(),
    })
}

/// [`apply`] 결과.
#[derive(Debug)]
pub struct Applied {
    pub changed: bool,
    pub backup: Option<PathBuf>,
}

/// 확인 없이 설치(또는 제거)한다. 확인은 부르는 쪽이 받는다(CLI 프롬프트, 앱 미리 보기의 [추가]).
#[cfg(test)]
pub fn apply(settings: &Path, exe: &Path, remove: bool) -> Result<Applied, InitError> {
    apply_for(settings, exe, remove, Agent::Claude)
}

pub fn apply_for(
    settings: &Path,
    exe: &Path,
    remove: bool,
    agent: Agent,
) -> Result<Applied, InitError> {
    let original = read_settings(settings)?;
    let Some(updated) = plan_for(original.as_deref(), settings, exe, remove, agent)? else {
        return Ok(Applied {
            changed: false,
            backup: None,
        });
    };
    let backup = write_with_backup(settings, original.as_deref(), &updated)?;
    Ok(Applied {
        changed: true,
        backup,
    })
}

/// `init`이 남기는 백업 수. 더 오래된 것은 쓸 때마다 지운다.
const KEEP_BACKUPS: usize = pitwall_core::maintenance::KEEP_BACKUPS;

/// 원본이 있으면 백업하고, 임시 파일에 쓰고 디스크에 내린 뒤 바꿔 넣는다. 만든 백업 경로를 돌려준다.
/// `original`은 계획할 때 읽은 내용이다. 쓰기 직전에 다시 읽어 다르면(그 사이 다른 프로그램이 고침)
/// 쓰지 않는다. 원래 BOM이 있었으면 붙여 쓴다. `settings`가 링크면 가리키는 파일에 쓴다.
fn write_with_backup(
    settings: &Path,
    original: Option<&str>,
    updated: &str,
) -> Result<Option<PathBuf>, InitError> {
    let io = |source| InitError::Io {
        path: settings.to_owned(),
        source,
    };
    if let Some(dir) = settings.parent() {
        std::fs::create_dir_all(dir).map_err(io)?;
    }
    if read_settings(settings)?.as_deref() != original {
        return Err(io(changed()));
    }
    let target = write_target(settings).map_err(io)?;
    let backup = if original.is_some() {
        let stamp = jiff::ZonedDateTime::now().strftime("%Y%m%d%H%M%S");
        // 같은 초에 두 번 쓰면(설치 직후 제거) 앞 백업을 덮지 않게 번호를 붙인다.
        // 번호는 1000개까지만 찾는다. 다 차 있으면 멈추거나 panic하지 않고 쓰지 않은 채 오류.
        let backup = (0..1000)
            .map(|n| {
                let mut b = settings.to_owned().into_os_string();
                b.push(format!(".pitwall-backup-{stamp}"));
                if n > 0 {
                    b.push(format!("-{n}"));
                }
                PathBuf::from(b)
            })
            .find(|b| !b.exists())
            .ok_or_else(|| {
                io(std::io::Error::new(
                    std::io::ErrorKind::AlreadyExists,
                    "no unused backup name",
                ))
            })?;
        std::fs::copy(settings, &backup).map_err(io)?;
        Some(backup)
    } else {
        None
    };
    let text = match original {
        Some(t) if t.starts_with(BOM) => format!("{BOM}{updated}"),
        _ => updated.to_owned(),
    };
    // 임시 파일에 쓰고 바꿔치기해서 중간에 끊겨도 원본이 깨지지 않게 한다(실패하면 임시 파일을 지운다).
    // 바꿔 넣기 바로 전에 한 번 더 읽어, 백업·쓰기 사이에 바뀌었으면 넣지 않는다.
    let unchanged = || match read_settings(settings) {
        Ok(now) if now.as_deref() == original => Ok(()),
        _ => Err(changed()),
    };
    pitwall_core::atomic_file::write_atomic_checked(&target, text.as_bytes(), unchanged)
        .map_err(io)?;
    if backup.is_some() {
        prune_backups(settings);
    }
    Ok(backup)
}

fn changed() -> std::io::Error {
    std::io::Error::other("the file changed after it was read; nothing was written, try again")
}

/// 실제로 쓸 파일. 링크면 가리키는 파일(링크를 보통 파일로 바꾸지 않게), 아니면 그대로.
/// 가리키는 파일이 없어도(끊긴 링크) 링크에 적힌 경로를 쓴다.
fn write_target(settings: &Path) -> std::io::Result<PathBuf> {
    match std::fs::symlink_metadata(settings) {
        Ok(md) if md.file_type().is_symlink() => {
            let target = std::fs::read_link(settings)?;
            let target = match settings.parent() {
                Some(dir) if target.is_relative() => dir.join(target),
                _ => target,
            };
            Ok(pitwall_core::paths::normalize(&target))
        }
        _ => Ok(settings.to_owned()),
    }
}

/// `<settings>.pitwall-backup-*` 중 이름이 최근인 `KEEP_BACKUPS`개만 남긴다. 실패는 무시한다.
fn prune_backups(settings: &Path) {
    let (Some(dir), Some(name)) = (settings.parent(), settings.file_name()) else {
        return;
    };
    let prefix = format!("{}.pitwall-backup-", name.to_string_lossy());
    let Ok(entries) = std::fs::read_dir(dir) else {
        return;
    };
    // `<시각>` 또는 `<시각>-<번호>`: 시각, 번호 순으로 숫자로 비교한다(문자열이면 -10이 -9보다 앞).
    let mut backups: Vec<((String, u32), PathBuf)> = entries
        .flatten()
        .filter(|e| e.file_type().is_ok_and(|t| t.is_file()))
        .filter_map(|e| {
            let name = e.file_name().to_string_lossy().into_owned();
            let rest = name.strip_prefix(&prefix)?;
            let key = match rest.split_once('-') {
                Some((stamp, n)) => (stamp.to_owned(), n.parse().unwrap_or(0)),
                None => (rest.to_owned(), 0),
            };
            Some((key, e.path()))
        })
        .collect();
    backups.sort_by(|a, b| b.0.cmp(&a.0));
    for (_, path) in backups.into_iter().skip(KEEP_BACKUPS) {
        let _ = std::fs::remove_file(path);
    }
}

/// 바꾼 뒤의 파일 내용. 변경이 없으면 None.
pub fn plan_for(
    original: Option<&str>,
    path: &Path,
    exe: &Path,
    remove: bool,
    agent: Agent,
) -> Result<Option<String>, InitError> {
    let mut root = parse(original, path)?;
    let before = root.clone();
    if remove {
        uninstall(&mut root)?;
    } else {
        install_for(&mut root, exe, agent)?;
    }
    if root == before {
        return Ok(None);
    }
    let mut text = serde_json::to_string_pretty(&root).expect("JSON value serializes");
    text.push('\n');
    Ok(Some(text))
}

pub struct Options {
    pub settings: PathBuf,
    pub exe: PathBuf,
    pub yes: bool,
    pub uninstall: bool,
    pub agent: Agent,
}

/// 실제 실행. 사용자 확인은 `confirm`으로 받는다 (테스트에서 바꿀 수 있게).
pub fn run(
    opts: &Options,
    out: &mut impl Write,
    confirm: &mut impl BufRead,
) -> Result<(), InitError> {
    let original = read_settings(&opts.settings)?;
    let Some(updated) = plan_for(
        original.as_deref(),
        &opts.settings,
        &opts.exe,
        opts.uninstall,
        opts.agent,
    )?
    else {
        let _ = writeln!(out, "No changes needed: {}", opts.settings.display());
        return Ok(());
    };

    let _ = writeln!(
        out,
        "{}",
        unified_diff(
            &opts.settings,
            original.as_deref().unwrap_or_default(),
            &updated
        )
    );

    if !opts.yes {
        let _ = write!(out, "Apply these changes? [y/N] ");
        let _ = out.flush();
        let mut answer = String::new();
        let _ = confirm.read_line(&mut answer);
        if !matches!(answer.trim(), "y" | "Y" | "yes") {
            let _ = writeln!(out, "Cancelled. Nothing was modified.");
            return Ok(());
        }
    }

    if let Some(backup) = write_with_backup(&opts.settings, original.as_deref(), &updated)? {
        let _ = writeln!(out, "Backup: {}", backup.display());
    }
    let _ = writeln!(
        out,
        "{} {}",
        if opts.uninstall {
            "Removed pitwall hooks from"
        } else {
            "Installed pitwall hooks in"
        },
        opts.settings.display()
    );
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    const EXE: &str = r"C:\tools\pitwall.exe";

    fn exe() -> PathBuf {
        PathBuf::from(EXE)
    }

    const PORT: u16 = 7311;

    /// `SessionStart`만 command(http를 받지 않는다), 나머지는 프로세스를 띄우지 않는 http (DESIGN.md 4.5).
    #[test]
    fn session_settings_use_http_except_session_start() {
        let v = session_settings(&exe(), PORT, false);
        let hooks = v["hooks"].as_object().unwrap();
        assert_eq!(hooks.len(), CLAUDE_EVENTS.len());
        let start = &hooks["SessionStart"][0]["hooks"][0];
        assert_eq!(start["type"], "command");
        assert_eq!(
            start["command"],
            format!(
                "{} {SESSION_FLAG}",
                hook_command(&exe(), HookKind::SessionStart)
            )
        );
        for kind in CLAUDE_EVENTS
            .into_iter()
            .filter(|k| *k != HookKind::SessionStart)
        {
            let hook = &hooks[kind.as_str()][0]["hooks"][0];
            assert_eq!(hook["type"], "http", "{kind:?}");
            assert_eq!(
                hook["url"],
                format!("http://127.0.0.1:{PORT}/hooks/{}", kind.as_str())
            );
            assert_eq!(
                hook["headers"],
                json!({
                    "Authorization": "Bearer $PITWALL_HOOK_KEY",
                    "X-Pitwall-Session-Tag": "$PITWALL_SESSION_TAG",
                    "X-Pitwall-Hook-Source": "session",
                })
            );
            assert_eq!(
                hook["allowedEnvVars"],
                json!(["PITWALL_HOOK_KEY", "PITWALL_SESSION_TAG"])
            );
            // http hook에는 async가 없다. 응답을 기다리니 짧게, 권한 요청만 길게.
            assert!(hook.get("async").is_none());
            let timeout = if kind == HookKind::PermissionRequest {
                310
            } else {
                2
            };
            assert_eq!(hook["timeout"], timeout, "{kind:?}");
        }
    }

    /// owned 세션의 상태 줄은 `pitwall statusline`.
    #[test]
    fn session_settings_set_the_statusline_command() {
        let v = session_settings(&exe(), PORT, false);
        assert_eq!(v["statusLine"]["type"], "command");
        assert_eq!(v["statusLine"]["command"], statusline_command(&exe()));
        assert_eq!(v["statusLine"]["padding"], 0);
        let cmd = statusline_command(&exe());
        assert!(
            cmd.starts_with('"') && cmd.ends_with("\" statusline"),
            "{cmd}"
        );
        assert!(!cmd.contains('\\'), "Git Bash에서 깨지지 않게 /로: {cmd}");
    }

    #[test]
    fn hook_copy_commands_are_pitwall_commands() {
        let copy = PathBuf::from(r"C:\Users\me\.pitwall\bin\pitwall-hook.exe");
        assert!(is_pitwall_command(&hook_command(&copy, HookKind::Stop)));
        assert!(!is_pitwall_command(r#""C:/x/pitwall-hooks.exe" hook Stop"#));
    }

    #[test]
    fn session_hook_commands_are_still_pitwall_commands() {
        // 사용자가 이 줄을 전역 settings.json에 옮겨 붙여도 pitwall 것으로 알아본다.
        let cmd = format!("{} {SESSION_FLAG}", hook_command(&exe(), HookKind::Stop));
        assert!(is_pitwall_command(&cmd));
    }

    /// `Interrupt`는 고른 때만, 세션 hook에만 넣는다. 전역 설정에는 없다.
    #[test]
    fn interrupt_is_only_in_session_settings_when_asked() {
        assert!(session_settings(&exe(), PORT, false)["hooks"]["Interrupt"].is_null());
        let v = session_settings(&exe(), PORT, true);
        let hook = &v["hooks"]["Interrupt"][0]["hooks"][0];
        assert_eq!(hook["type"], "http");
        assert_eq!(
            hook["url"],
            format!("http://127.0.0.1:{PORT}/hooks/Interrupt")
        );
        let mut global = json!({});
        install(&mut global, &exe()).unwrap();
        assert!(global["hooks"]["Interrupt"].is_null());
    }

    #[test]
    fn write_session_settings_creates_the_file() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("nested").join("session-hooks.json");
        write_session_settings(&path, &exe(), PORT, false).unwrap();
        let v: Value = serde_json::from_str(&std::fs::read_to_string(&path).unwrap()).unwrap();
        assert_eq!(v, session_settings(&exe(), PORT, false));
    }

    fn opts(settings: PathBuf, yes: bool, uninstall: bool) -> Options {
        Options {
            settings,
            exe: exe(),
            yes,
            uninstall,
            agent: Agent::Claude,
        }
    }

    fn run_with(o: &Options, answer: &str) -> (Result<(), InitError>, String) {
        let mut out = Vec::new();
        let r = run(o, &mut out, &mut answer.as_bytes());
        (r, String::from_utf8(out).unwrap())
    }

    #[test]
    fn command_format_and_detection() {
        let c = hook_command(&exe(), HookKind::Stop);
        assert_eq!(c, "\"C:/tools/pitwall.exe\" hook Stop");
        assert!(is_pitwall_command(&c));
        assert!(is_pitwall_command("pitwall hook Stop"));
        assert!(is_pitwall_command(
            "/usr/local/bin/pitwall hook Notification"
        ));
        assert!(!is_pitwall_command("my-pitwall-helper hook Stop"));
        assert!(!is_pitwall_command("echo pitwall"));
        assert!(!is_pitwall_command("notify.sh"));
    }

    /// 설치 경로에 ` hook `이 들어 있어도 자기 명령을 알아보고, 다시 설치해도 겹치지 않는다.
    #[test]
    fn install_path_containing_hook_word() {
        let odd = PathBuf::from(r"C:\my hook tools\pitwall.exe");
        let c = hook_command(&odd, HookKind::Stop);
        assert!(is_pitwall_command(&c), "{c}");
        assert!(is_pitwall_command(&format!("{c} {SESSION_FLAG}")));
        // 같은 폴더의 다른 프로그램, 따옴표 안에서 끝나는 이름은 pitwall 것이 아니다.
        assert!(!is_pitwall_command(
            r#""C:/my hook tools/notify.exe" hook Stop"#
        ));
        assert!(!is_pitwall_command(r#""C:/pitwall hook x/run.exe" go"#));
        assert!(!is_pitwall_command(r#""C:/tools/pitwall.exe" statusline"#));
        assert!(!is_pitwall_command(r#""C:/tools/pitwall.exe"hook Stop"#));

        let mut v = json!({});
        install(&mut v, &odd).unwrap();
        install(&mut v, &odd).unwrap();
        for k in CLAUDE_EVENTS {
            assert_eq!(v["hooks"][k.as_str()].as_array().unwrap().len(), 1, "{k:?}");
        }
        assert_eq!(state_of(&v, &odd), HookState::Installed);
        uninstall(&mut v).unwrap();
        assert_eq!(v, json!({}));
    }

    #[test]
    fn install_into_empty_adds_all_events() {
        let mut v = json!({});
        install(&mut v, &exe()).unwrap();
        for k in CLAUDE_EVENTS {
            assert_eq!(
                v["hooks"][k.as_str()][0]["hooks"][0]["command"],
                hook_command(&exe(), k)
            );
        }
    }

    #[test]
    fn install_keeps_existing_hooks_and_other_settings() {
        let mut v = json!({
            "model": "opus",
            "hooks": {
                "Stop": [{ "hooks": [{ "type": "command", "command": "notify.sh" }] }],
                "PreToolUse": [{ "matcher": "Bash", "hooks": [{ "type": "command", "command": "guard.sh" }] }]
            }
        });
        install(&mut v, &exe()).unwrap();
        assert_eq!(v["model"], "opus");
        assert_eq!(v["hooks"]["Stop"][0]["hooks"][0]["command"], "notify.sh");
        assert_eq!(v["hooks"]["Stop"].as_array().unwrap().len(), 2);
        assert_eq!(v["hooks"]["PreToolUse"][0]["matcher"], "Bash");
    }

    #[test]
    fn install_is_idempotent_and_updates_moved_exe() {
        let mut v = json!({});
        install(&mut v, &exe()).unwrap();
        let once = v.clone();
        install(&mut v, &exe()).unwrap();
        assert_eq!(v, once);

        install(&mut v, Path::new("/new/place/pitwall")).unwrap();
        assert_eq!(v["hooks"]["Stop"].as_array().unwrap().len(), 1);
        assert_eq!(
            v["hooks"]["Stop"][0]["hooks"][0]["command"],
            "\"/new/place/pitwall\" hook Stop"
        );
    }

    /// 전역 hook도 도구 전·후만 async: owned 세션에서 바로 끝나는 전역 hook도 도구마다 기다렸다(DESIGN.md 4.1).
    #[test]
    fn install_makes_only_claude_tool_hooks_async() {
        let mut v = json!({});
        install(&mut v, &exe()).unwrap();
        for k in CLAUDE_EVENTS {
            let tool = matches!(
                k,
                HookKind::PreToolUse | HookKind::PostToolUse | HookKind::PostToolUseFailure
            );
            assert_eq!(
                v["hooks"][k.as_str()][0]["hooks"][0]
                    .get("async")
                    .and_then(Value::as_bool),
                tool.then_some(true),
                "{}",
                k.as_str()
            );
        }

        let mut codex = json!({});
        install_for(&mut codex, &copy(), Agent::Codex).unwrap();
        assert!(!serde_json::to_string(&codex).unwrap().contains("async"));
    }

    #[test]
    fn sync_tool_hook_from_older_install_is_outdated_and_fixed_in_place() {
        let mut v = json!({});
        install(&mut v, &exe()).unwrap();
        // 지난 판이 쓴 모양: async 없음. 바뀐 Stop에 누가 async를 붙였어도 지운다.
        v["hooks"]["PreToolUse"][0]["hooks"][0]
            .as_object_mut()
            .unwrap()
            .remove("async");
        v["hooks"]["Stop"][0]["hooks"][0]["async"] = json!(true);
        assert_eq!(state_of(&v, &exe()), HookState::Outdated);

        install(&mut v, &exe()).unwrap();
        assert_eq!(state_of(&v, &exe()), HookState::Installed);
        assert_eq!(v["hooks"]["PreToolUse"].as_array().unwrap().len(), 1);
        assert_eq!(
            v["hooks"]["PreToolUse"][0]["hooks"][0]["async"],
            json!(true)
        );
        assert!(v["hooks"]["Stop"][0]["hooks"][0].get("async").is_none());
    }

    #[test]
    fn uninstall_removes_only_pitwall_entries() {
        let mut v = json!({
            "hooks": {
                "Stop": [{ "hooks": [{ "type": "command", "command": "notify.sh" }] }]
            }
        });
        let original = v.clone();
        install(&mut v, &exe()).unwrap();
        uninstall(&mut v).unwrap();
        assert_eq!(v, original);

        let mut only_ours = json!({ "model": "x" });
        install(&mut only_ours, &exe()).unwrap();
        uninstall(&mut only_ours).unwrap();
        assert_eq!(only_ours, json!({ "model": "x" }));
    }

    #[test]
    fn bad_shapes_are_rejected() {
        assert!(install(&mut json!([]), &exe()).is_err());
        assert!(install(&mut json!({"hooks": []}), &exe()).is_err());
        assert!(install(&mut json!({"hooks": {"Stop": {}}}), &exe()).is_err());
    }

    #[test]
    fn run_on_missing_file_creates_it_without_backup() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join(".claude").join("settings.json");
        let (r, out) = run_with(&opts(path.clone(), true, false), "");
        r.unwrap();
        assert!(!out.contains("Backup:"));
        let v: Value = serde_json::from_str(&std::fs::read_to_string(&path).unwrap()).unwrap();
        assert!(v["hooks"]["SessionStart"].is_array());
    }

    #[test]
    fn run_with_existing_hooks_backs_up_and_merges() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("settings.json");
        let original = "{\n  \"hooks\": {\n    \"Stop\": [{\"hooks\": [{\"type\": \"command\", \"command\": \"notify.sh\"}]}]\n  }\n}\n";
        std::fs::write(&path, original).unwrap();

        let (r, out) = run_with(&opts(path.clone(), false, false), "y\n");
        r.unwrap();
        assert!(out.contains("+"), "diff is shown");
        assert!(out.contains("Backup:"));

        let backups: Vec<_> = std::fs::read_dir(dir.path())
            .unwrap()
            .filter_map(|e| e.ok())
            .filter(|e| e.file_name().to_string_lossy().contains(".pitwall-backup-"))
            .collect();
        assert_eq!(backups.len(), 1);
        assert_eq!(
            std::fs::read_to_string(backups[0].path()).unwrap(),
            original
        );

        let v: Value = serde_json::from_str(&std::fs::read_to_string(&path).unwrap()).unwrap();
        assert_eq!(v["hooks"]["Stop"][0]["hooks"][0]["command"], "notify.sh");
        assert_eq!(v["hooks"]["Stop"].as_array().unwrap().len(), 2);
    }

    #[test]
    fn run_without_confirmation_does_not_write() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("settings.json");
        std::fs::write(&path, "{}").unwrap();
        let (r, out) = run_with(&opts(path.clone(), false, false), "\n");
        r.unwrap();
        assert!(out.contains("Cancelled"));
        assert_eq!(std::fs::read_to_string(&path).unwrap(), "{}");
        assert_eq!(
            std::fs::read_dir(dir.path()).unwrap().count(),
            1,
            "no backup"
        );
    }

    #[test]
    fn run_on_broken_json_errors_and_does_not_write() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("settings.json");
        std::fs::write(&path, "{ broken").unwrap();
        let (r, _) = run_with(&opts(path.clone(), true, false), "");
        assert!(matches!(r, Err(InitError::BadJson { .. })));
        assert_eq!(std::fs::read_to_string(&path).unwrap(), "{ broken");
        assert_eq!(std::fs::read_dir(dir.path()).unwrap().count(), 1);
    }

    #[test]
    fn run_twice_reports_no_changes() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("settings.json");
        run_with(&opts(path.clone(), true, false), "").0.unwrap();
        let (r, out) = run_with(&opts(path.clone(), true, false), "");
        r.unwrap();
        assert!(out.contains("No changes needed"));
    }

    #[test]
    fn state_missing_installed_outdated() {
        let mut v = json!({ "hooks": { "Stop": [{ "hooks": [{ "type": "command", "command": "notify.sh" }] }] } });
        assert_eq!(state_of(&v, &exe()), HookState::Missing);
        assert_eq!(state_of(&json!({}), &exe()), HookState::Missing);
        install(&mut v, &exe()).unwrap();
        assert_eq!(state_of(&v, &exe()), HookState::Installed);
        assert_eq!(
            state_of(&v, Path::new("/moved/pitwall")),
            HookState::Outdated,
            "실행 파일 경로가 다르면 outdated"
        );
        // 한 이벤트가 빠져도 outdated.
        v["hooks"].as_object_mut().unwrap().remove("Stop");
        assert_eq!(state_of(&v, &exe()), HookState::Outdated);
    }

    #[test]
    fn status_reads_file_and_rejects_broken_json() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("settings.json");
        assert_eq!(
            status(&path, &exe()).unwrap(),
            HookState::Missing,
            "파일 없음"
        );
        std::fs::write(&path, "{ broken").unwrap();
        assert!(matches!(
            status(&path, &exe()),
            Err(InitError::BadJson { .. })
        ));
    }

    #[test]
    fn preview_lists_changes_without_writing() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("settings.json");
        let p = preview(&path, &exe()).unwrap();
        assert_eq!(p.changes.len(), CLAUDE_EVENTS.len());
        assert!(p.changes.iter().all(|c| c.action == ChangeAction::Add));
        assert!(!p.backup, "파일이 없으면 백업도 없다");
        assert!(p.diff.contains("pitwall.exe"));
        assert!(!path.exists(), "미리 보기는 쓰지 않는다");

        apply(&path, &exe(), false).unwrap();
        let p = preview(&path, &exe()).unwrap();
        assert!(p.changes.is_empty());
        assert!(p.diff.is_empty());
        assert!(p.backup);

        let p = preview(&path, Path::new("/moved/pitwall")).unwrap();
        assert_eq!(p.changes.len(), CLAUDE_EVENTS.len());
        assert!(p.changes.iter().all(|c| c.action == ChangeAction::Update));
        assert_eq!(
            p.changes[0].command,
            hook_command(Path::new("/moved/pitwall"), CLAUDE_EVENTS[0])
        );
    }

    #[test]
    fn apply_backs_up_and_round_trips_without_losing_backups() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("settings.json");
        let original = "{\n  \"model\": \"opus\"\n}\n";
        std::fs::write(&path, original).unwrap();

        let a = apply(&path, &exe(), false).unwrap();
        assert!(a.changed);
        let first = a.backup.unwrap();
        assert_eq!(std::fs::read_to_string(&first).unwrap(), original);
        assert_eq!(status(&path, &exe()).unwrap(), HookState::Installed);

        let again = apply(&path, &exe(), false).unwrap();
        assert!(!again.changed);
        assert!(
            again.backup.is_none(),
            "바뀔 것이 없으면 쓰지도 백업하지도 않는다"
        );

        let r = apply(&path, &exe(), true).unwrap();
        assert!(r.changed);
        assert_ne!(
            r.backup.unwrap(),
            first,
            "같은 초여도 앞 백업을 덮지 않는다"
        );
        assert_eq!(std::fs::read_to_string(&first).unwrap(), original);
        let v: Value = serde_json::from_str(&std::fs::read_to_string(&path).unwrap()).unwrap();
        assert_eq!(v, json!({ "model": "opus" }));
    }

    #[test]
    fn run_uninstall_round_trip() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("settings.json");
        std::fs::write(&path, "{\n  \"model\": \"opus\"\n}\n").unwrap();
        run_with(&opts(path.clone(), true, false), "").0.unwrap();
        run_with(&opts(path.clone(), true, true), "").0.unwrap();
        let v: Value = serde_json::from_str(&std::fs::read_to_string(&path).unwrap()).unwrap();
        assert_eq!(v, json!({ "model": "opus" }));
    }

    /// 메모장이 붙인 UTF-8 BOM이 있어도 읽고, 쓸 때 BOM을 그대로 둔다(제거도 된다).
    #[test]
    fn bom_settings_are_read_and_kept() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("settings.json");
        std::fs::write(&path, "\u{feff}{\n  \"model\": \"opus\"\n}\n").unwrap();
        assert_eq!(status(&path, &exe()).unwrap(), HookState::Missing);
        assert!(apply(&path, &exe(), false).unwrap().changed);
        let text = std::fs::read_to_string(&path).unwrap();
        assert!(text.starts_with('\u{feff}'));
        assert_eq!(status(&path, &exe()).unwrap(), HookState::Installed);
        assert!(apply(&path, &exe(), true).unwrap().changed);
        assert_eq!(status(&path, &exe()).unwrap(), HookState::Missing);
    }

    /// 백업은 최근 3개만 남긴다. 다른 파일의 백업은 건드리지 않는다.
    #[test]
    fn backups_are_pruned_to_newest_three() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("settings.json");
        std::fs::write(&path, "{}\n").unwrap();
        for i in 1..=4 {
            let b = dir
                .path()
                .join(format!("settings.json.pitwall-backup-2020010100000{i}"));
            std::fs::write(b, "{}").unwrap();
        }
        let other = dir
            .path()
            .join("settings.local.json.pitwall-backup-20200101000001");
        std::fs::write(&other, "{}").unwrap();
        let backup = apply(&path, &exe(), false).unwrap().backup.unwrap();
        let mut names: Vec<String> = std::fs::read_dir(dir.path())
            .unwrap()
            .flatten()
            .map(|e| e.file_name().to_string_lossy().into_owned())
            .filter(|n| n.starts_with("settings.json.pitwall-backup-"))
            .collect();
        names.sort();
        assert_eq!(names.len(), 3, "{names:?}");
        assert!(backup.exists());
        assert!(names.contains(&"settings.json.pitwall-backup-20200101000004".to_string()));
        assert!(other.exists());
        let leftovers = std::fs::read_dir(dir.path())
            .unwrap()
            .flatten()
            .filter(|e| e.file_name().to_string_lossy().ends_with(".tmp"))
            .count();
        assert_eq!(leftovers, 0);
    }

    /// 확인을 기다리는 사이에 파일이 바뀌면 쓰지 않는다.
    #[test]
    fn changed_after_read_is_not_overwritten() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("settings.json");
        std::fs::write(&path, "{}\n").unwrap();
        struct Edit<'a>(&'a Path);
        impl std::io::Read for Edit<'_> {
            fn read(&mut self, _: &mut [u8]) -> std::io::Result<usize> {
                unreachable!()
            }
        }
        impl BufRead for Edit<'_> {
            fn fill_buf(&mut self) -> std::io::Result<&[u8]> {
                unreachable!()
            }
            fn consume(&mut self, _: usize) {}
            fn read_line(&mut self, buf: &mut String) -> std::io::Result<usize> {
                std::fs::write(self.0, "{\"model\": \"sonnet\"}\n").unwrap();
                buf.push_str("y\n");
                Ok(2)
            }
        }
        let mut out = Vec::new();
        let r = run(
            &opts(path.clone(), false, false),
            &mut out,
            &mut Edit(&path),
        );
        assert!(r.is_err());
        assert_eq!(
            std::fs::read_to_string(&path).unwrap(),
            "{\"model\": \"sonnet\"}\n"
        );
    }

    /// `settings.json`이 링크면 링크를 보통 파일로 바꾸지 않고 가리키는 파일에 쓴다.
    #[test]
    fn symlinked_settings_write_through_to_target() {
        let dir = tempfile::tempdir().unwrap();
        let target = dir.path().join("dotfiles").join("settings.json");
        std::fs::create_dir_all(target.parent().unwrap()).unwrap();
        std::fs::write(&target, "{}\n").unwrap();
        let link = dir.path().join("settings.json");
        #[cfg(windows)]
        let made = std::os::windows::fs::symlink_file(&target, &link).is_ok();
        #[cfg(not(windows))]
        let made = std::os::unix::fs::symlink(&target, &link).is_ok();
        if !made {
            // Windows에서 개발자 모드가 아니면 심볼릭 링크를 만들 수 없다.
            return;
        }
        assert!(apply(&link, &exe(), false).unwrap().changed);
        assert!(
            std::fs::symlink_metadata(&link)
                .unwrap()
                .file_type()
                .is_symlink()
        );
        assert_eq!(status(&target, &exe()).unwrap(), HookState::Installed);
    }

    /// 같은 초 백업의 번호는 숫자로 비교한다: -11, -10이 -9보다 최근이다.
    #[test]
    fn backups_with_numbers_are_pruned_numerically() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("settings.json");
        std::fs::write(&path, "{}\n").unwrap();
        let name = |n: u32| format!("settings.json.pitwall-backup-20200101000000-{n}");
        for n in [9, 10, 11] {
            std::fs::write(dir.path().join(name(n)), "{}").unwrap();
        }
        apply(&path, &exe(), false).unwrap();
        assert!(!dir.path().join(name(9)).exists());
        assert!(dir.path().join(name(10)).exists());
        assert!(dir.path().join(name(11)).exists());
    }

    /// 끊긴 링크(가리키는 파일이 없음)도 링크를 보통 파일로 바꾸지 않고 적힌 경로에 쓴다.
    #[test]
    fn dangling_symlink_writes_to_its_target() {
        let dir = tempfile::tempdir().unwrap();
        let target = dir.path().join("dotfiles").join("settings.json");
        std::fs::create_dir_all(target.parent().unwrap()).unwrap();
        let link = dir.path().join("settings.json");
        #[cfg(windows)]
        let made = std::os::windows::fs::symlink_file(&target, &link).is_ok();
        #[cfg(not(windows))]
        let made = std::os::unix::fs::symlink(&target, &link).is_ok();
        if !made {
            return;
        }
        assert!(apply(&link, &exe(), false).unwrap().changed);
        assert!(
            std::fs::symlink_metadata(&link)
                .unwrap()
                .file_type()
                .is_symlink()
        );
        assert_eq!(status(&target, &exe()).unwrap(), HookState::Installed);
    }

    // ---- Codex (DESIGN.md 4.1, 4.8) ----

    const HOOK_COPY: &str = r"C:\Users\x\.pitwall\bin\pitwall-hook.exe";

    fn copy() -> PathBuf {
        PathBuf::from(HOOK_COPY)
    }

    #[test]
    fn codex_command_single_quotes_powershell_specials_on_windows() {
        // PowerShell 큰따옴표 안에서는 `$`·백틱이 풀린다. 그런 경로만 작은따옴표로 감싸고 `'`는 `''`로.
        let exe = Path::new(r"C:\Users\a$b'c\.pitwall\bin\pitwall-hook.exe");
        let c = hook_command_for(exe, HookKind::Stop, Agent::Codex);
        if cfg!(windows) {
            assert_eq!(
                c,
                "& 'C:/Users/a$b''c/.pitwall/bin/pitwall-hook.exe' hook Stop --agent codex"
            );
        }
        assert!(is_pitwall_command(&c), "{c}");
        assert!(is_ours(&c, HookKind::Stop, Agent::Codex), "{c}");
        assert!(!is_ours(&c, HookKind::SessionStart, Agent::Codex), "{c}");
    }

    #[test]
    fn codex_command_uses_ampersand_on_windows() {
        let c = hook_command_for(&copy(), HookKind::Stop, Agent::Codex);
        if cfg!(windows) {
            assert_eq!(
                c,
                "& \"C:/Users/x/.pitwall/bin/pitwall-hook.exe\" hook Stop --agent codex"
            );
        } else {
            assert_eq!(
                c,
                "\"C:/Users/x/.pitwall/bin/pitwall-hook.exe\" hook Stop --agent codex"
            );
        }
        assert!(is_pitwall_command(&c), "{c}");
        assert_eq!(
            hook_command_for(&copy(), HookKind::Stop, Agent::Claude),
            hook_command(&copy(), HookKind::Stop)
        );
    }

    /// 다른 pitwall 홈(설치본·개발 빌드)의 사본으로 연결돼 있으면, 그 사본이 있는 동안은 연결됨이다.
    /// 설정 파일은 하나라 홈마다 서로 낡았다고 보면 켤 때마다 연결 창이 뜬다.
    #[test]
    fn hooks_on_another_pitwall_copy_count_as_installed() {
        let dir = tempfile::tempdir().unwrap();
        let other = dir
            .path()
            .join("other-home")
            .join("bin")
            .join(crate::hook_exe::FILE_NAME);
        std::fs::create_dir_all(other.parent().unwrap()).unwrap();
        std::fs::write(&other, b"hook").unwrap();
        for agent in [Agent::Claude, Agent::Codex] {
            let mut v = json!({});
            install_for(&mut v, &other, agent).unwrap();
            assert_eq!(
                state_of_for(&v, &copy(), agent),
                HookState::Installed,
                "{agent:?}"
            );
            assert!(on_other_copy(&v, &copy(), agent), "{agent:?}");
            assert!(!on_other_copy(&v, &other, agent), "{agent:?}");
        }
        // 이벤트 일부만 다른 사본이면 낡음.
        let mut v = json!({});
        install_for(&mut v, &other, Agent::Claude).unwrap();
        v["hooks"]["Stop"][0]["hooks"][0]["command"] = json!(hook_command(&copy(), HookKind::Stop));
        assert_eq!(state_of(&v, &copy()), HookState::Outdated);
        // 사본 파일이 없어지면 낡음.
        let mut v = json!({});
        install_for(&mut v, &other, Agent::Claude).unwrap();
        std::fs::remove_file(&other).unwrap();
        assert_eq!(state_of(&v, &copy()), HookState::Outdated);
        assert!(!on_other_copy(&v, &copy(), Agent::Claude));
    }

    /// 사본이 아닌 실행 파일(예전 서버 exe 직접 실행)은 있어도 낡음 그대로다.
    #[test]
    fn hooks_on_a_server_exe_elsewhere_stay_outdated() {
        let dir = tempfile::tempdir().unwrap();
        let server = dir.path().join("bin").join("pitwall.exe");
        std::fs::create_dir_all(server.parent().unwrap()).unwrap();
        std::fs::write(&server, b"server").unwrap();
        let mut v = json!({});
        install(&mut v, &server).unwrap();
        assert_eq!(state_of(&v, &copy()), HookState::Outdated);
    }

    #[test]
    fn install_codex_adds_seven_events() {
        let mut v = json!({});
        install_for(&mut v, &copy(), Agent::Codex).unwrap();
        let hooks = v["hooks"].as_object().unwrap();
        assert_eq!(hooks.len(), 7);
        assert!(!hooks.contains_key("Notification"));
        assert!(!hooks.contains_key("StopFailure"));
        for kind in CODEX_EVENTS {
            assert_eq!(
                hooks[kind.as_str()][0]["hooks"][0]["command"],
                hook_command_for(&copy(), kind, Agent::Codex)
            );
        }
        assert_eq!(
            state_of_for(&v, &copy(), Agent::Codex),
            HookState::Installed
        );
        // Claude 기준으로는 빠진 이벤트가 있다.
        assert_eq!(state_of(&v, &copy()), HookState::Outdated);
    }

    /// Codex 앱이 Claude Code 설정에서 복사해 온 옛 형태(따옴표로 시작, `--agent` 없음)를 바꾸고 하나만 남긴다.
    #[test]
    fn install_codex_replaces_copied_claude_hooks() {
        let mut v = json!({ "hooks": {} });
        for kind in CODEX_EVENTS {
            v["hooks"][kind.as_str()] = json!([{ "hooks": [{
                "type": "command",
                "command": format!("\"C:/Users/x/.pitwall/bin/pitwall-hook.exe\" hook {}", kind.as_str()),
            }]}]);
        }
        assert_eq!(state_of_for(&v, &copy(), Agent::Codex), HookState::Outdated);
        install_for(&mut v, &copy(), Agent::Codex).unwrap();
        install_for(&mut v, &copy(), Agent::Codex).unwrap();
        for kind in CODEX_EVENTS {
            let groups = v["hooks"][kind.as_str()].as_array().unwrap();
            let cmds: Vec<&str> = groups
                .iter()
                .flat_map(|g| g["hooks"].as_array().unwrap())
                .map(|h| h["command"].as_str().unwrap())
                .collect();
            assert_eq!(
                cmds,
                vec![hook_command_for(&copy(), kind, Agent::Codex)],
                "{kind:?}"
            );
        }
        assert_eq!(
            state_of_for(&v, &copy(), Agent::Codex),
            HookState::Installed
        );
    }

    #[test]
    fn install_codex_keeps_other_hooks() {
        let mut v = json!({ "hooks": { "Stop": [{ "hooks": [{ "type": "command", "command": "python x.py" }] }] } });
        install_for(&mut v, &copy(), Agent::Codex).unwrap();
        let stop = v["hooks"]["Stop"].as_array().unwrap();
        assert_eq!(stop[0]["hooks"][0]["command"], "python x.py");
        assert_eq!(stop.len(), 2);
    }

    #[test]
    fn uninstall_codex_removes_both_forms() {
        let mut v = json!({ "hooks": { "Stop": [
            { "hooks": [{ "type": "command", "command": "\"C:/p/pitwall-hook.exe\" hook Stop" }] },
            { "hooks": [{ "type": "command", "command": "& \"C:/p/pitwall-hook.exe\" hook Stop --agent codex" }] },
            { "hooks": [{ "type": "command", "command": "python x.py" }] },
        ] } });
        uninstall(&mut v).unwrap();
        assert_eq!(
            v,
            json!({ "hooks": { "Stop": [{ "hooks": [{ "type": "command", "command": "python x.py" }] }] } })
        );
    }

    #[test]
    fn codex_needs_trust_reads_state_keys() {
        let file = PathBuf::from(r"C:\h\hooks.json");
        let mut v = json!({});
        install_for(&mut v, &copy(), Agent::Codex).unwrap();
        let key = |event: &str| {
            format!("[hooks.state.'C:\\h\\hooks.json:{event}:0:0']\ntrusted_hash = \"sha256:x\"\n")
        };
        let one = key("stop");
        assert!(codex_needs_trust(Some(&one), &v, &file));
        let all: String = [
            "session_start",
            "session_end",
            "user_prompt_submit",
            "pre_tool_use",
            "post_tool_use",
            "permission_request",
            "stop",
        ]
        .iter()
        .map(|e| key(e))
        .collect();
        assert!(!codex_needs_trust(Some(&all), &v, &file));
        // 경로 대소문자·구분자는 가리지 않는다(Windows).
        if cfg!(windows) {
            let lower = all.replace(r"C:\h\hooks.json", "c:/H/hooks.json");
            assert!(!codex_needs_trust(Some(&lower), &v, &file));
        }
        assert!(codex_needs_trust(None, &v, &file));
        assert!(
            codex_needs_trust(Some("not [toml"), &v, &file),
            "읽을 수 없으면 승인 완료로 간주하지 않는다"
        );
        // 다른 hook 뒤에 있으면 그 자리(그룹 1)의 키를 본다.
        let mut w = json!({ "hooks": { "Stop": [{ "hooks": [{ "type": "command", "command": "python x.py" }] }] } });
        install_for(&mut w, &copy(), Agent::Codex).unwrap();
        assert!(codex_needs_trust(Some(&all), &w, &file));
        for missing in [
            "",
            "trusted_hash = \"\"",
            "enabled = false\ntrusted_hash = \"sha256:x\"",
        ] {
            let partial = all.replacen("trusted_hash = \"sha256:x\"", missing, 1);
            assert!(codex_needs_trust(Some(&partial), &v, &file));
        }
        let shifted = all.replace("stop:0:0", "stop:1:0");
        assert!(!codex_needs_trust(Some(&shifted), &w, &file));
    }

    #[test]
    fn init_skips_codex_without_codex_home() {
        let dir = tempfile::tempdir().unwrap();
        assert_eq!(codex_hooks_target(Some(dir.path().join("missing"))), None);
        assert_eq!(codex_hooks_target(None), None);
        assert_eq!(
            codex_hooks_target(Some(dir.path().to_owned())),
            Some(dir.path().join("hooks.json"))
        );
    }
}
