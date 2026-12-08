//! `pitwall init`: Claude Code 사용자 설정에 hook을 설치/제거한다 (DESIGN.md 4.1).
//! 원칙: 백업 → 병합 → diff 확인 → 쓰기. 기존 hook은 지우거나 바꾸지 않는다.
//! 파싱할 수 없는 파일에는 절대 쓰지 않는다.

use std::io::{BufRead, Write};
use std::path::{Path, PathBuf};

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

/// 세션 hook으로 실행될 때 `pitwall hook <event>` 뒤에 붙는 표시 (DESIGN.md 4.5 "세션 hook").
pub const SESSION_FLAG: &str = "--session";

/// owned 세션의 statusLine 명령. hook 명령처럼 `/` 경로를 따옴표로 감싼다.
pub fn statusline_command(exe: &Path) -> String {
    let exe = exe.to_string_lossy().replace('\\', "/");
    format!("\"{exe}\" statusline")
}

/// owned 세션에 `claude --settings`로 넘기는 설정. 모든 hook을 `--session` 표시와 함께 넣고(도구 전·후는 async),
/// 상태 줄은 `pitwall statusline`(컨텍스트 사용률을 보내고 사용자 상태 줄을 이어 실행)으로 둔다.
/// 사용자 `settings.json`에는 쓰지 않는다.
pub fn session_settings(exe: &Path) -> Value {
    let hooks: Map<String, Value> = HookKind::ALL
        .into_iter()
        .map(|kind| {
            let command = format!("{} {SESSION_FLAG}", hook_command(exe, kind));
            let mut hook = json!({ "type": "command", "command": command });
            // 도구 전·후는 Claude Code가 기다리지 않게(도구마다 두 번이었다). 늦게 와도 state.rs가 거른다.
            if matches!(kind, HookKind::PreToolUse | HookKind::PostToolUse) {
                hook["async"] = json!(true);
            }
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
pub fn write_session_settings(path: &Path, exe: &Path) -> Result<(), InitError> {
    let text = serde_json::to_string_pretty(&session_settings(exe)).expect("json");
    pitwall_core::atomic_file::write_atomic(path, text.as_bytes()).map_err(|source| InitError::Io {
        path: path.to_path_buf(),
        source,
    })
}

/// pitwall이 추가한 명령인지. 프로그램(따옴표로 감쌌으면 따옴표 안 전체)의 파일 이름이 `pitwall`, `pitwall.exe`,
/// hook 사본 `pitwall-hook(.exe)`이고 첫 인자가 `hook`이어야 한다. 설치 경로에 ` hook `이 들어 있어도 된다.
pub fn is_pitwall_command(cmd: &str) -> bool {
    let cmd = cmd.trim_start();
    let (program, rest) = match cmd.strip_prefix('"') {
        Some(quoted) => match quoted.split_once('"') {
            Some(split) => split,
            None => return false,
        },
        None => cmd.split_at(cmd.find(char::is_whitespace).unwrap_or(cmd.len())),
    };
    // 따옴표 바로 뒤에 붙은 인자(`"…"hook`)는 셸에서 프로그램 이름의 일부가 된다.
    if !rest.starts_with(char::is_whitespace) {
        return false;
    }
    if !rest
        .split_whitespace()
        .next()
        .is_some_and(|a| a.eq_ignore_ascii_case("hook"))
    {
        return false;
    }
    let name = program.rsplit(['/', '\\']).next().unwrap_or(program);
    ["pitwall", "pitwall.exe", "pitwall-hook", "pitwall-hook.exe"]
        .iter()
        .any(|n| name.eq_ignore_ascii_case(n))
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
pub fn install(root: &mut Value, exe: &Path) -> Result<(), InitError> {
    let hooks = hooks_object(root)?;
    for kind in HookKind::ALL {
        let wanted = hook_command(exe, kind);
        let groups = hooks
            .entry(kind.as_str())
            .or_insert_with(|| json!([]))
            .as_array_mut()
            .ok_or_else(|| shape(&format!("hooks.{} is not an array", kind.as_str())))?;

        let mut found = false;
        for handler in groups
            .iter_mut()
            .filter_map(|g| g.get_mut("hooks").and_then(Value::as_array_mut))
            .flatten()
        {
            let is_ours = handler
                .get("command")
                .and_then(Value::as_str)
                .is_some_and(|c| {
                    is_pitwall_command(c) && c.ends_with(&format!(" hook {}", kind.as_str()))
                });
            if is_ours {
                found = true;
                handler["command"] = Value::String(wanted.clone());
            }
        }
        if !found {
            groups.push(json!({ "hooks": [{ "type": "command", "command": wanted }] }));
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
                .filter_map(move |h| h.get("command").and_then(Value::as_str).map(|c| (event, c)))
        })
}

/// 그 이벤트 자리에 있는 pitwall 명령들.
fn ours_for(root: &Value, kind: HookKind) -> Vec<&str> {
    let suffix = format!(" hook {}", kind.as_str());
    all_commands(root)
        .filter(|(event, c)| {
            *event == kind.as_str() && is_pitwall_command(c) && c.ends_with(&suffix)
        })
        .map(|(_, c)| c)
        .collect()
}

pub fn state_of(root: &Value, exe: &Path) -> HookState {
    if !all_commands(root).any(|(_, c)| is_pitwall_command(c)) {
        return HookState::Missing;
    }
    let exact = HookKind::ALL
        .into_iter()
        .all(|k| ours_for(root, k).contains(&hook_command(exe, k).as_str()));
    if exact {
        HookState::Installed
    } else {
        HookState::Outdated
    }
}

/// 설정 파일의 hook 상태. 파일이 없으면 `Missing`, JSON이 아니면 오류.
pub fn status(settings: &Path, exe: &Path) -> Result<HookState, InitError> {
    let original = read_settings(settings)?;
    Ok(state_of(&parse(original.as_deref(), settings)?, exe))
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

pub fn preview(settings: &Path, exe: &Path) -> Result<Preview, InitError> {
    let original = read_settings(settings)?;
    let root = parse(original.as_deref(), settings)?;
    let mut changes = Vec::new();
    for kind in HookKind::ALL {
        let wanted = hook_command(exe, kind);
        let ours = ours_for(&root, kind);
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
    let diff = match plan(original.as_deref(), settings, exe, false)? {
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
pub fn apply(settings: &Path, exe: &Path, remove: bool) -> Result<Applied, InitError> {
    let original = read_settings(settings)?;
    let Some(updated) = plan(original.as_deref(), settings, exe, remove)? else {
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
        let stamp = chrono::Local::now().format("%Y%m%d%H%M%S");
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
pub fn plan(
    original: Option<&str>,
    path: &Path,
    exe: &Path,
    remove: bool,
) -> Result<Option<String>, InitError> {
    let mut root = parse(original, path)?;
    let before = root.clone();
    if remove {
        uninstall(&mut root)?;
    } else {
        install(&mut root, exe)?;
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
}

/// 실제 실행. 사용자 확인은 `confirm`으로 받는다 (테스트에서 바꿀 수 있게).
pub fn run(
    opts: &Options,
    out: &mut impl Write,
    confirm: &mut impl BufRead,
) -> Result<(), InitError> {
    let original = read_settings(&opts.settings)?;
    let Some(updated) = plan(
        original.as_deref(),
        &opts.settings,
        &opts.exe,
        opts.uninstall,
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

    #[test]
    fn session_settings_have_every_hook_with_the_session_flag() {
        let v = session_settings(&exe());
        let hooks = v["hooks"].as_object().unwrap();
        assert_eq!(hooks.len(), HookKind::ALL.len());
        for kind in HookKind::ALL {
            let cmd = hooks[kind.as_str()][0]["hooks"][0]["command"]
                .as_str()
                .unwrap();
            assert_eq!(
                cmd,
                format!("{} {SESSION_FLAG}", hook_command(&exe(), kind))
            );
            assert_eq!(hooks[kind.as_str()][0]["hooks"][0]["type"], "command");
        }
    }

    /// 도구 전·후 hook만 async: Claude Code가 도구마다 hook 끝을 기다리지 않는다(렉 개선 2026-12-09, DESIGN.md 4.5).
    /// 권한 요청은 결정을 기다려야 하고, 나머지는 상태 순서가 중요해 그대로 둔다.
    #[test]
    fn only_tool_hooks_are_async_in_session_settings() {
        let v = session_settings(&exe());
        for kind in HookKind::ALL {
            let hook = &v["hooks"][kind.as_str()][0]["hooks"][0];
            let tool = matches!(kind, HookKind::PreToolUse | HookKind::PostToolUse);
            assert_eq!(
                hook.get("async").and_then(Value::as_bool),
                tool.then_some(true),
                "{kind:?}"
            );
        }
    }

    /// owned 세션의 상태 줄은 `pitwall statusline`.
    #[test]
    fn session_settings_set_the_statusline_command() {
        let v = session_settings(&exe());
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

    #[test]
    fn write_session_settings_creates_the_file() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("nested").join("session-hooks.json");
        write_session_settings(&path, &exe()).unwrap();
        let v: Value = serde_json::from_str(&std::fs::read_to_string(&path).unwrap()).unwrap();
        assert_eq!(v, session_settings(&exe()));
    }

    fn opts(settings: PathBuf, yes: bool, uninstall: bool) -> Options {
        Options {
            settings,
            exe: exe(),
            yes,
            uninstall,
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
        for k in HookKind::ALL {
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
        for k in HookKind::ALL {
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
        assert_eq!(p.changes.len(), HookKind::ALL.len());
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
        assert_eq!(p.changes.len(), HookKind::ALL.len());
        assert!(p.changes.iter().all(|c| c.action == ChangeAction::Update));
        assert_eq!(
            p.changes[0].command,
            hook_command(Path::new("/moved/pitwall"), HookKind::ALL[0])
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
}
