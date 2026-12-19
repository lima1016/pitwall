//! 명령 본체 (DESIGN.md 4.7).

use std::io::{Read, Write};
use std::path::Path;
use std::time::{Duration, Instant};

use base64::Engine;
use pitwall_core::team::ENTER_DELAY;
use serde_json::{Value, json};

use super::format::{Until, is_terminal, session_table, str_field, tag_of};
use super::http::{Conn, REQUEST_TIMEOUT, SPAWN_TIMEOUT, encode};
use super::track::Tracked;
use super::ws::{Incoming, Ws};
use super::{CliError, CliResult, Ctx, Exit, SpawnArgs};
use crate::server::{LEADER_HEADER, TAG_HEADER};

/// `session.removed` 뒤에 같은 tag의 세션이 다시 오기를 기다리는 시간 (id 바뀜, 4.5).
const REMOVED_GRACE: Duration = Duration::from_secs(3);
/// `spawn --wait-start`의 기본 시간 제한.
const START_TIMEOUT: Duration = Duration::from_secs(60);
/// `tail --follow`: 세션이 끝난 뒤 남은 출력을 기다리는 시간.
const DRAIN_QUIET: Duration = Duration::from_millis(300);

fn write_out(out: &mut dyn Write, bytes: &[u8]) -> CliResult {
    out.write_all(bytes)
        .and_then(|()| out.flush())
        .map_err(|_| CliError::new(Exit::Other, "could not write output"))
}

fn write_json(out: &mut dyn Write, v: &Value) -> CliResult {
    write_out(out, format!("{v}\n").as_bytes())
}

fn as_list(v: Value) -> CliResult<Vec<Value>> {
    match v {
        Value::Array(list) => Ok(list),
        _ => Err(CliError::new(
            Exit::Other,
            "unexpected response from the server",
        )),
    }
}

/// `id`나 `origin.tag`가 같은 세션.
fn find_session(conn: &Conn, id: &str) -> CliResult<Value> {
    as_list(conn.get("/api/sessions")?)?
        .into_iter()
        .find(|s| str_field(s, "id") == Some(id) || tag_of(s) == Some(id))
        .ok_or_else(|| CliError::new(Exit::NotFound, format!("no session with id {id:?}")))
}

/// 프로젝트 찾기: id → 이름(대소문자 무시) → 경로.
pub fn pick_project<'a>(projects: &'a [Value], wanted: &str, cwd: &Path) -> CliResult<&'a Value> {
    if let Some(p) = projects.iter().find(|p| str_field(p, "id") == Some(wanted)) {
        return Ok(p);
    }
    let lower = wanted.to_lowercase();
    let mut by_name = projects
        .iter()
        .filter(|p| str_field(p, "name").is_some_and(|n| n.to_lowercase() == lower));
    if let Some(first) = by_name.next() {
        if by_name.next().is_some() {
            return Err(CliError::new(
                Exit::Usage,
                format!("more than one project is named {wanted:?}. Use its id or path instead."),
            ));
        }
        return Ok(first);
    }
    let key = pitwall_core::paths::compare_key(&cwd.join(wanted));
    projects
        .iter()
        .find(|p| {
            str_field(p, "path")
                .is_some_and(|path| pitwall_core::paths::compare_key(Path::new(path)) == key)
        })
        .ok_or_else(|| {
            CliError::new(
                Exit::NotFound,
                format!(
                    "no registered project matches {wanted:?}. Add it in the pitwall app or board first."
                ),
            )
        })
}

pub fn sessions(ctx: &Ctx, project: Option<&str>, json: bool, out: &mut dyn Write) -> CliResult {
    let conn = Conn::load(&ctx.runtime_path)?;
    let projects = as_list(conn.get("/api/projects")?)?;
    let path = match project {
        Some(wanted) => {
            let p = pick_project(&projects, wanted, &ctx.cwd)?;
            format!(
                "/api/sessions?project={}",
                encode(str_field(p, "id").unwrap_or_default())
            )
        }
        None => "/api/sessions".to_owned(),
    };
    let list = conn.get(&path)?;
    if json {
        return write_json(out, &list);
    }
    let table = session_table(&as_list(list)?, &projects, jiff::Timestamp::now());
    write_out(out, table.as_bytes())
}

/// `POST /api/sessions` 본문 (DESIGN.md 4.6).
pub fn launch_body(project_id: &str, args: &SpawnArgs, cwd: &Path) -> Value {
    let place = &args.place;
    let (location, branch, worktree) = if let Some(branch) = &place.worktree {
        ("new_worktree", Some(branch.clone()), None)
    } else if let Some(path) = &place.existing {
        let absolute = pitwall_core::paths::normalize(&cwd.join(path));
        ("existing_worktree", None, Some(absolute))
    } else {
        ("main_folder", None, None)
    };
    json!({
        "project_id": project_id,
        "location": location,
        "branch": branch,
        "worktree": worktree,
        "prompt": args.prompt,
    })
}

pub fn spawn(ctx: &Ctx, args: &SpawnArgs, out: &mut dyn Write) -> CliResult {
    let conn = Conn::load(&ctx.runtime_path)?;
    let projects = as_list(conn.get("/api/projects")?)?;
    let project = pick_project(&projects, &args.project, &ctx.cwd)?;
    let body = launch_body(str_field(project, "id").unwrap_or_default(), args, &ctx.cwd);
    // 만들기 전에 붙어야 첫 hook의 id 바뀜을 놓치지 않는다.
    let mut ws = match args.wait_start {
        true => Some(Ws::connect(&conn)?),
        false => None,
    };
    let session = conn.post("/api/sessions", Some(&body), SPAWN_TIMEOUT)?;
    let mut tracked = Tracked::new(session);
    if let Some(ws) = &mut ws {
        let limit = args.timeout.unwrap_or(START_TIMEOUT);
        follow(ws, &mut tracked, Some(Instant::now() + limit), |t| {
            if t.tag() != Some(t.id()) {
                Verdict::Done
            } else if is_terminal(t.status()) {
                Verdict::Fail(CliError::new(
                    Exit::Refused,
                    format!(
                        "session {} ended ({}) before Claude Code reported in",
                        t.id(),
                        t.status()
                    ),
                ))
            } else {
                Verdict::Keep
            }
        })
        .map_err(|e| timeout_hint(e, &tracked, "Claude Code to report in", limit))?;
    }
    if let Some(ws) = ws {
        ws.close();
    }
    if args.json {
        return write_json(out, &tracked.session);
    }
    write_out(out, format!("{}\n", tracked.id()).as_bytes())
}

enum Verdict {
    Done,
    Fail(CliError),
    Keep,
}

/// 시간 초과 오류에 무엇을 기다렸는지 붙인다. 다른 오류는 그대로.
fn timeout_hint(e: CliError, t: &Tracked, what: &str, limit: Duration) -> CliError {
    if e.exit != Exit::Timeout {
        return e;
    }
    CliError::new(
        Exit::Timeout,
        format!(
            "timed out after {limit:?} waiting for {what} (session {} is {})",
            t.id(),
            t.status()
        ),
    )
}

/// `check`가 끝났다고 할 때까지 이벤트로 세션을 따라간다.
/// 세션이 사라지면 종료 코드 5, `deadline`이 지나면 7.
fn follow(
    ws: &mut Ws,
    t: &mut Tracked,
    deadline: Option<Instant>,
    check: impl Fn(&Tracked) -> Verdict,
) -> CliResult {
    loop {
        let gone_at = t.removed_at.map(|at| at + REMOVED_GRACE);
        if gone_at.is_none() {
            match check(t) {
                Verdict::Done => return Ok(()),
                Verdict::Fail(e) => return Err(e),
                Verdict::Keep => {}
            }
        }
        let next = match (deadline, gone_at) {
            (Some(a), Some(b)) => Some(a.min(b)),
            (a, b) => a.or(b),
        };
        match ws.next(next)? {
            Some(Incoming::Event(v)) => t.apply(&v, Instant::now()),
            Some(Incoming::Pong) => {}
            None => {
                let now = Instant::now();
                if gone_at.is_some_and(|g| now >= g) {
                    return Err(CliError::new(
                        Exit::NotFound,
                        format!("session {} is gone from the board", t.id()),
                    ));
                }
                if deadline.is_some_and(|d| now >= d) {
                    return Err(CliError::new(Exit::Timeout, "timed out"));
                }
            }
        }
    }
}

pub fn wait(
    ctx: &Ctx,
    id: &str,
    until: Until,
    timeout: Option<Duration>,
    json: bool,
    out: &mut dyn Write,
) -> CliResult {
    let conn = Conn::load(&ctx.runtime_path)?;
    let deadline = timeout.map(|d| Instant::now() + d);
    // WebSocket이 먼저다: 서버가 구독한 뒤에 REST로 읽어야 그 사이의 변경을 놓치지 않는다.
    let mut ws = Ws::connect(&conn)?;
    let mut tracked = Tracked::new(find_session(&conn, id)?);
    let result = follow(&mut ws, &mut tracked, deadline, |t| {
        if until.matches(t.status()) {
            Verdict::Done
        } else if is_terminal(t.status()) {
            Verdict::Fail(CliError::new(
                Exit::Refused,
                format!(
                    "session {} is {} and will not change any more",
                    t.id(),
                    t.status()
                ),
            ))
        } else {
            Verdict::Keep
        }
    });
    ws.close();
    result.map_err(|e| {
        timeout_hint(
            e,
            &tracked,
            "the session",
            timeout.unwrap_or(Duration::ZERO),
        )
    })?;
    if json {
        return write_json(out, &tracked.session);
    }
    write_out(
        out,
        format!("{} {}\n", tracked.id(), tracked.status()).as_bytes(),
    )
}

/// `send`를 보내도 되는 세션인지 (DESIGN.md 4.7). 권한 프롬프트에 글자를 넣는 것은 `--force`만.
pub fn check_send(session: &Value, force: bool) -> CliResult {
    let id = str_field(session, "id").unwrap_or_default();
    let status = str_field(session, "status").unwrap_or_default();
    if is_terminal(status) {
        return Err(CliError::new(
            Exit::Refused,
            format!("cannot send to session {id}: it is {status}"),
        ));
    }
    if status == "needs_permission" && !force {
        return Err(CliError::new(
            Exit::Refused,
            format!(
                "session {id} is waiting for a permission answer. Text sent now could answer that prompt, \
                 and only a person may do that: answer it on the pitwall board. (--force sends anyway.)"
            ),
        ));
    }
    Ok(())
}

pub fn send(ctx: &Ctx, id: &str, text: &str, enter: bool, force: bool) -> CliResult {
    if text.is_empty() && !enter {
        return Err(CliError::new(
            Exit::Usage,
            "nothing to send: the text is empty and --enter is not set",
        ));
    }
    let conn = Conn::load(&ctx.runtime_path)?;
    let session = find_session(&conn, id)?;
    check_send(&session, force)?;
    let session_id = str_field(&session, "id").unwrap_or_default();
    let mut ws = Ws::connect(&conn)?;
    if !text.is_empty() {
        ws.input(session_id, text)?;
    }
    if enter {
        if !text.is_empty() {
            std::thread::sleep(ENTER_DELAY);
        }
        ws.input(session_id, "\r")?;
    }
    // 서버가 입력을 PTY에 쓴 뒤에 끊는다. 세션 안이라 버린 입력이면 실패다 (DESIGN.md 7장 12).
    let mut refused = false;
    ws.sync(|event| refused |= is_from_session_refusal(&event))?;
    ws.close();
    if refused {
        return Err(crate::client::http::from_session());
    }
    Ok(())
}

/// 세션 안에서 온 입력이라 서버가 버렸다는 알림인지.
/// 세션 안에서 attach를 거절당했다.
fn is_attach_refusal(event: &Value) -> bool {
    str_field(event, "type") == Some("pty.attach_failed")
        && str_field(event, "error") == Some("from_session")
}

fn is_from_session_refusal(event: &Value) -> bool {
    str_field(event, "type") == Some("pty.input_failed")
        && str_field(event, "error") == Some("from_session")
}

pub fn stop(ctx: &Ctx, id: &str) -> CliResult {
    let conn = Conn::load(&ctx.runtime_path)?;
    let session = find_session(&conn, id)?;
    let path = format!(
        "/api/sessions/{}/stop",
        encode(str_field(&session, "id").unwrap_or_default())
    );
    conn.post(&path, None, REQUEST_TIMEOUT).map(|_| ())
}

/// `pty.output`이면 그 바이트.
fn output_bytes(event: &Value) -> Option<Vec<u8>> {
    if str_field(event, "type") != Some("pty.output") {
        return None;
    }
    base64::engine::general_purpose::STANDARD
        .decode(str_field(event, "data")?)
        .ok()
}

pub fn tail(
    ctx: &Ctx,
    id: &str,
    follow: bool,
    bytes: Option<usize>,
    out: &mut dyn Write,
) -> CliResult {
    let conn = Conn::load(&ctx.runtime_path)?;
    let mut ws = Ws::connect(&conn)?;
    let session = find_session(&conn, id)?;
    let mut tracked = Tracked::new(session);
    // 이 연결은 터미널 하나만 attach하므로 오는 pty.output은 모두 이 세션의 것이다.
    ws.attach(tracked.id())?;
    let mut backlog = Vec::new();
    let mut refused = false;
    ws.sync(|v| match output_bytes(&v) {
        Some(chunk) => backlog.extend_from_slice(&chunk),
        None => {
            refused |= is_attach_refusal(&v);
            tracked.apply(&v, Instant::now());
        }
    })?;
    // 세션 안에서 남의 리더 터미널은 볼 수 없다(DESIGN.md 4.9).
    if refused {
        ws.close();
        return Err(crate::client::http::from_session());
    }
    let start = bytes.map_or(0, |n| backlog.len().saturating_sub(n));
    write_out(out, &backlog[start..])?;
    if !follow {
        ws.close();
        return Ok(());
    }
    loop {
        let quiet = if is_terminal(tracked.status()) {
            Some(DRAIN_QUIET)
        } else {
            tracked.removed_at.map(|_| REMOVED_GRACE)
        };
        match ws.next(quiet.map(|q| Instant::now() + q))? {
            Some(Incoming::Event(v)) => match output_bytes(&v) {
                Some(chunk) => write_out(out, &chunk)?,
                None => tracked.apply(&v, Instant::now()),
            },
            Some(Incoming::Pong) => {}
            None if quiet.is_some() => {
                ws.close();
                return Ok(());
            }
            None => {}
        }
    }
}

/// `team send` 본문 한도 (서버의 8 KiB와 같다).
const TEAM_TEXT_MAX: u64 = 8192;

/// 세션 안이 아니면 4. 서버를 부르기 전에 확인한다.
fn session_tag(ctx: &Ctx) -> CliResult<&str> {
    ctx.session_tag
        .as_deref()
        .ok_or_else(|| CliError::new(Exit::Auth, "not a pitwall team session"))
}

/// `-`면 stdin에서 읽는다 (최대 8192바이트, UTF-8). 크기·문자 검사는 서버가 한다.
pub fn team_text(text: &str, stdin: &mut dyn Read) -> CliResult<String> {
    if text != "-" {
        return Ok(text.to_owned());
    }
    let mut buf = Vec::new();
    stdin
        .take(TEAM_TEXT_MAX + 1)
        .read_to_end(&mut buf)
        .map_err(|_| CliError::new(Exit::Usage, "could not read the message from stdin"))?;
    if buf.len() as u64 > TEAM_TEXT_MAX {
        return Err(CliError::new(
            Exit::Usage,
            "the message from stdin is longer than 8192 bytes",
        ));
    }
    String::from_utf8(buf)
        .map_err(|_| CliError::new(Exit::Usage, "the message from stdin is not valid UTF-8"))
}

pub fn team_send(ctx: &Ctx, to: &str, text: &str) -> CliResult {
    session_tag(ctx)?;
    let text = team_text(text, &mut std::io::stdin())?;
    team_send_text(ctx, to, &text)
}

/// 본문을 그대로 보낸다(`-`도 글자 그대로). MCP 도구는 stdin이 프로토콜이라 이것만 쓴다.
pub fn team_send_text(ctx: &Ctx, to: &str, text: &str) -> CliResult {
    let tag = session_tag(ctx)?;
    let to = if to.trim() == "all" {
        json!("all")
    } else {
        let names: Vec<&str> = to
            .split(',')
            .map(str::trim)
            .filter(|n| !n.is_empty())
            .collect();
        if names.is_empty() {
            return Err(CliError::new(Exit::Usage, "no recipient given"));
        }
        json!(names)
    };
    let conn = Conn::load(&ctx.runtime_path)?;
    conn.post_with_headers(
        "/api/team/send",
        &json!({ "to": to, "text": text }),
        &[("X-Pitwall-Session-Tag", tag)],
    )
    .map(|_| ())
    .map_err(|e| match e.message.as_str() {
        "team_paused" => CliError::new(e.exit, "team is paused; the user must resume it"),
        _ => e,
    })
}

/// 한 줄에 `이름<TAB>상태<TAB>브랜치<TAB>하는 일<TAB>맡은 일`, 나는 `*` 접두. 토큰·세션 id는 찍지 않는다.
/// 팀은 내 tag의 세션에서 찾는다(끌어다 넣은 세션에는 팀 환경 변수가 없고, 팀을 옮길 수도 있다).
pub fn team_members(ctx: &Ctx, out: &mut dyn Write) -> CliResult {
    let tag = session_tag(ctx)?;
    let conn = Conn::load(&ctx.runtime_path)?;
    let sessions = as_list(conn.get("/api/sessions")?)?;
    let team = sessions
        .iter()
        .find(|s| tag_of(s) == Some(tag))
        .and_then(|s| str_field(s, "team"))
        .ok_or_else(|| CliError::new(Exit::Auth, "this session is not in a team"))?;
    let project = sessions
        .iter()
        .find(|s| tag_of(s) == Some(tag))
        .and_then(|s| str_field(s, "project_id"))
        .unwrap_or_default();
    let teams = as_list(conn.get(&format!("/api/projects/{project}/teams"))?)?;
    let profiles = teams
        .iter()
        .find(|t| str_field(t, "id") == Some(team))
        .map(|t| &t["profiles"]);
    let mut text = String::new();
    for s in &sessions {
        if str_field(s, "team") != Some(team) {
            continue;
        }
        let field = |k| one_line(str_field(s, k).unwrap_or_default());
        let me = if tag_of(s) == Some(tag) { "*" } else { "" };
        text.push_str(&format!(
            "{me}{}\t{}\t{}\t{}\t{}\n",
            field("name"),
            field("status"),
            field("branch"),
            field("current_activity"),
            one_line(
                profiles
                    .zip(tag_of(s))
                    .and_then(|(p, t)| p[t]["duty"].as_str())
                    .unwrap_or_default()
            )
        ));
    }
    write_out(out, text.as_bytes())
}

/// `team plan` 입력 한도 (서버의 64 KiB와 같다).
const TEAM_PLAN_MAX: u64 = 64 * 1024;

/// 서버 오류 코드 → 짧은 영어 한 줄. 모르는 코드는 `request failed: <코드>`.
pub fn team_error_line(code: &str) -> String {
    let line = match code {
        "not_in_team" => "this session is not in a team",
        "not_leader" => "not the team leader",
        "no_plan" => "there is no plan yet",
        "unknown_task" => "no such task",
        "task_not_running" => "the task is not running",
        "task_not_ready" => "the task is not ready",
        "too_many_tasks" => "a plan can have at most 20 tasks",
        "too_many_members" => "a plan can add at most 6 new members",
        "invalid_task" => {
            "a task needs a title (1-80 chars), a spec (up to 4096 bytes) and an assignee"
        }
        "bad_dep" => "a task can only depend on earlier tasks",
        "unknown_assignee" => "a task is assigned to someone who is not on the team",
        "duplicate_name" => "that name is already taken in the team",
        "running_task_changed" => "a task that already started cannot be changed",
        "invalid_text" => "the text is empty, too long or has control characters",
        "too_large" => "the request is too large",
        "team_paused" => "team is paused; the user must resume it",
        "already_answered" => "that request was already answered",
        "leader_taken" => "this team already has a leader",
        "invalid_body" => "the request is malformed",
        "not_found" => "no such request",
        "bad_code" => "wrong approval code; copy it from the [팀 · 권한 …] notice",
        other => return format!("request failed: {other}"),
    };
    line.to_owned()
}

/// 서버가 준 코드(공백 없는 소문자·밑줄)만 바꾼다. 그 밖의 설명은 그대로.
fn team_error(e: CliError) -> CliError {
    let is_code = !e.message.is_empty()
        && e.message
            .chars()
            .all(|c| c.is_ascii_lowercase() || c == '_');
    if is_code {
        CliError::new(e.exit, team_error_line(&e.message))
    } else {
        e
    }
}

/// 리더 명령: 세션 tag와 리더 키가 모두 있어야 한다(서버를 부르기 전에 본다). (tag, key).
fn leader_ids(ctx: &Ctx) -> CliResult<(&str, &str)> {
    let tag = session_tag(ctx)?;
    let key = ctx
        .leader_key
        .as_deref()
        .ok_or_else(|| CliError::new(Exit::Auth, "not the team leader"))?;
    Ok((tag, key))
}

/// `-`만 받는다: stdin에서 최대 64 KiB를 읽어 JSON으로 푼다.
pub fn team_plan_input(source: &str, stdin: &mut dyn Read) -> CliResult<Value> {
    if source != "-" {
        return Err(CliError::new(
            Exit::Usage,
            "give `-` and pass the plan JSON on stdin",
        ));
    }
    let mut buf = Vec::new();
    stdin
        .take(TEAM_PLAN_MAX + 1)
        .read_to_end(&mut buf)
        .map_err(|_| CliError::new(Exit::Usage, "could not read the plan from stdin"))?;
    if buf.len() as u64 > TEAM_PLAN_MAX {
        return Err(CliError::new(Exit::Usage, "plan is too large"));
    }
    // Windows PowerShell·리다이렉트가 붙이는 UTF-8 BOM은 벗긴다.
    let json = buf.strip_prefix(b"\xEF\xBB\xBF").unwrap_or(&buf);
    serde_json::from_slice(json)
        .map_err(|_| CliError::new(Exit::Usage, "the plan from stdin is not valid JSON"))
}

pub fn team_plan(ctx: &Ctx, source: &str, stdin: &mut dyn Read) -> CliResult {
    leader_ids(ctx)?;
    let plan = team_plan_input(source, stdin)?;
    team_plan_value(ctx, &plan)
}

/// 이미 읽은 계획 JSON을 낸다(MCP 도구).
pub fn team_plan_value(ctx: &Ctx, plan: &Value) -> CliResult {
    let (tag, key) = leader_ids(ctx)?;
    let conn = Conn::load(&ctx.runtime_path)?;
    conn.post_with_headers(
        "/api/team/plan",
        plan,
        &[(TAG_HEADER, tag), (LEADER_HEADER, key)],
    )
    .map(|_| ())
    .map_err(team_error)
}

/// 한 줄에 `번호<TAB>상태<TAB>담당<TAB>제목`.
pub fn team_tasks(ctx: &Ctx, out: &mut dyn Write) -> CliResult {
    let tag = session_tag(ctx)?;
    let conn = Conn::load(&ctx.runtime_path)?;
    let tasks = as_list(
        conn.get_with_headers("/api/team/tasks", &[(TAG_HEADER, tag)])
            .map_err(team_error)?,
    )?;
    let mut text = String::new();
    for t in &tasks {
        let field = |k| one_line(str_field(t, k).unwrap_or_default());
        text.push_str(&format!(
            "{}\t{}\t{}\t{}\n",
            t["id"].as_u64().unwrap_or_default(),
            field("status"),
            field("assignee"),
            field("title")
        ));
    }
    write_out(out, text.as_bytes())
}

/// `team task|done|failed`. 리더 키가 있으면 같이 보낸다(남의 작업을 닫을 때만 서버가 본다).
pub fn team_task(ctx: &Ctx, id: u32, done: bool, text: &str) -> CliResult {
    let tag = session_tag(ctx)?;
    let mut body = json!({ "task": id, "status": if done { "done" } else { "failed" } });
    if !text.trim().is_empty() {
        body["text"] = json!(text);
    }
    let mut headers = vec![(TAG_HEADER, tag)];
    if let Some(key) = ctx.leader_key.as_deref() {
        headers.push((LEADER_HEADER, key));
    }
    let conn = Conn::load(&ctx.runtime_path)?;
    conn.post_with_headers("/api/team/task", &body, &headers)
        .map(|_| ())
        .map_err(team_error)
}

pub fn team_ask(ctx: &Ctx, question: &str, options: &[String], task: Option<u32>) -> CliResult {
    let (tag, key) = leader_ids(ctx)?;
    let mut body = json!({ "question": question });
    if !options.is_empty() {
        body["options"] = json!(options);
    }
    if let Some(task) = task {
        body["task"] = json!(task);
    }
    let conn = Conn::load(&ctx.runtime_path)?;
    conn.post_with_headers(
        "/api/team/ask",
        &body,
        &[(TAG_HEADER, tag), (LEADER_HEADER, key)],
    )
    .map(|_| ())
    .map_err(team_error)
}

/// `team approve|deny <요청 id> <코드> <이유>`. 코드·이유는 필수(clap이 막는다).
pub fn team_permission(
    ctx: &Ctx,
    request: &str,
    code: &str,
    allow: bool,
    reason: &str,
) -> CliResult {
    let (tag, key) = leader_ids(ctx)?;
    let body = json!({
        "request": request,
        "code": code,
        "decision": if allow { "allow" } else { "deny" },
        "reason": reason,
    });
    let conn = Conn::load(&ctx.runtime_path)?;
    conn.post_with_headers(
        "/api/team/permission",
        &body,
        &[(TAG_HEADER, tag), (LEADER_HEADER, key)],
    )
    .map(|_| ())
    .map_err(team_error)
}

/// 탭·줄바꿈이 열을 깨지 않게 공백으로 바꾼다.
fn one_line(text: &str) -> String {
    text.replace(['\t', '\n', '\r'], " ")
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::client::Place;

    fn projects() -> Vec<Value> {
        vec![
            json!({"id": "p1", "name": "App", "path": "/nowhere/pitwall-test/app"}),
            json!({"id": "p2", "name": "twin", "path": "/nowhere/pitwall-test/a/twin"}),
            json!({"id": "p3", "name": "Twin", "path": "/nowhere/pitwall-test/b/twin"}),
        ]
    }

    #[test]
    fn project_by_id_name_or_path() {
        let list = projects();
        let cwd = Path::new("/nowhere/pitwall-test");
        let id = |r: CliResult<&Value>| r.map(|p| p["id"].as_str().unwrap().to_owned());
        assert_eq!(id(pick_project(&list, "p2", cwd)), Ok("p2".into()));
        assert_eq!(id(pick_project(&list, "app", cwd)), Ok("p1".into()));
        assert_eq!(
            id(pick_project(&list, "/nowhere/pitwall-test/b/twin/", cwd)),
            Ok("p3".into())
        );
        assert_eq!(id(pick_project(&list, "a/twin", cwd)), Ok("p2".into()));
        assert_eq!(
            pick_project(&list, "twin", cwd).unwrap_err().exit,
            Exit::Usage
        );
        assert_eq!(
            pick_project(&list, "nope", cwd).unwrap_err().exit,
            Exit::NotFound
        );
    }

    fn args(place: Place, prompt: Option<&str>) -> SpawnArgs {
        SpawnArgs {
            project: "app".into(),
            place,
            prompt: prompt.map(str::to_owned),
            wait_start: false,
            timeout: None,
            json: false,
        }
    }

    #[test]
    fn launch_body_for_each_place() {
        let cwd = Path::new("/nowhere/pitwall-test");
        let place = |worktree: Option<&str>, main, existing: Option<&str>| Place {
            worktree: worktree.map(str::to_owned),
            main,
            existing: existing.map(Into::into),
        };
        assert_eq!(
            launch_body(
                "p1",
                &args(place(Some("feat/x"), false, None), Some("go")),
                cwd
            ),
            json!({"project_id": "p1", "location": "new_worktree", "branch": "feat/x",
                   "worktree": null, "prompt": "go"})
        );
        assert_eq!(
            launch_body("p1", &args(place(None, true, None), None), cwd),
            json!({"project_id": "p1", "location": "main_folder", "branch": null,
                   "worktree": null, "prompt": null})
        );
        let body = launch_body("p1", &args(place(None, false, Some("wt/a")), None), cwd);
        assert_eq!(body["location"], "existing_worktree");
        let sent = body["worktree"].as_str().unwrap();
        assert!(Path::new(sent).is_absolute(), "{sent}");
        assert!(
            sent.replace('\\', "/").ends_with("pitwall-test/wt/a"),
            "{sent}"
        );
    }

    #[test]
    fn send_is_refused_for_ended_and_permission_prompts() {
        let owned = |status: &str| {
            json!({"id": "s1", "status": status,
                   "origin": {"kind": "owned", "tag": "3f0c1c4e-0000-4000-8000-000000000001"}})
        };
        for status in ["ended", "failed", "stopped"] {
            assert_eq!(
                check_send(&owned(status), true).unwrap_err().exit,
                Exit::Refused,
                "{status}"
            );
        }
        for status in ["starting", "working", "needs_input", "idle"] {
            assert_eq!(check_send(&owned(status), false), Ok(()), "{status}");
        }
        let e = check_send(&owned("needs_permission"), false).unwrap_err();
        assert_eq!(e.exit, Exit::Refused);
        assert!(e.message.contains("--force"), "{}", e.message);
        assert_eq!(check_send(&owned("needs_permission"), true), Ok(()));
    }

    #[test]
    fn attach_refusal_is_only_the_tagged_attach_failure() {
        assert!(is_attach_refusal(
            &json!({"type": "pty.attach_failed", "session_id": "s", "error": "from_session"})
        ));
        assert!(!is_attach_refusal(
            &json!({"type": "pty.attach_failed", "session_id": "s"})
        ));
        assert!(!is_attach_refusal(
            &json!({"type": "pty.input_failed", "error": "from_session"})
        ));
    }

    #[test]
    fn from_session_refusal_is_only_the_tagged_input_failure() {
        assert!(is_from_session_refusal(
            &json!({"type": "pty.input_failed", "session_id": "s", "error": "from_session"})
        ));
        assert!(!is_from_session_refusal(
            &json!({"type": "pty.input_failed", "session_id": "s"})
        ));
        assert!(!is_from_session_refusal(
            &json!({"type": "pty.output", "error": "from_session"})
        ));
    }

    #[test]
    fn only_pty_output_carries_bytes() {
        assert_eq!(
            output_bytes(&json!({"type": "pty.output", "session_id": "s", "data": "aGkK"})),
            Some(b"hi\n".to_vec())
        );
        assert_eq!(
            output_bytes(&json!({"type": "session.removed", "session_id": "s"})),
            None
        );
        assert_eq!(
            output_bytes(&json!({"type": "pty.output", "data": "!!"})),
            None
        );
    }
}
