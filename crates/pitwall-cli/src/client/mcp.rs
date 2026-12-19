//! `pitwall mcp`: Claude 팀원의 팀 명령을 MCP 도구로 낸다 (DESIGN.md 4.7, 4.5 팀원 인자).
//! stdio에서 줄마다 JSON-RPC 메시지 하나. 도구는 `team` 명령과 같은 함수로 같은 REST를 부른다.
//! stdout에는 프로토콜만 쓴다. 토큰·리더 키는 어떤 응답에도 넣지 않는다.

use std::io::{BufRead, Read, Write};

use serde_json::{Value, json};

use super::{CliError, CliResult, Ctx, commands};

/// 받는 메시지 한 줄의 상한. 넘는 줄은 버리고 파싱 오류로 답한다(계획 64 KiB + 여유).
const LINE_MAX: u64 = 1024 * 1024;

/// 이 서버가 아는 MCP 버전. 클라이언트가 이 중 하나를 말하면 그대로, 아니면 맨 앞 것으로 답한다.
const PROTOCOL_VERSIONS: [&str; 4] = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"];

const INSTRUCTIONS: &str = "pitwall 팀 도구. 팀원에게 말할 때는 team_send, 팀원 보기는 team_members, \
작업 보고는 team_done·team_failed를 쓴다. 셸로 pitwall team 명령을 부르지 않는다.";

/// 입력이 끝날 때까지 메시지를 받아 답한다.
pub fn serve(ctx: &Ctx, mut input: impl BufRead, out: &mut dyn Write) -> CliResult {
    let mut line = Vec::new();
    loop {
        line.clear();
        let n = (&mut input)
            .take(LINE_MAX + 1)
            .read_until(b'\n', &mut line)
            .map_err(|_| CliError::new(super::Exit::Other, "could not read stdin"))?;
        if n == 0 {
            return Ok(());
        }
        let reply = if line.len() as u64 > LINE_MAX && !line.ends_with(b"\n") {
            // 남은 부분은 줄 끝까지 버린다.
            let mut rest = Vec::new();
            let _ = input.read_until(b'\n', &mut rest);
            Some(error(Value::Null, -32700, "message too large"))
        } else {
            let text = String::from_utf8_lossy(&line);
            let text = text.trim();
            if text.is_empty() {
                continue;
            }
            match serde_json::from_str::<Value>(text) {
                Ok(msg) => handle(ctx, &msg),
                Err(_) => Some(error(Value::Null, -32700, "parse error")),
            }
        };
        if let Some(reply) = reply {
            let mut bytes = serde_json::to_vec(&reply).unwrap_or_default();
            bytes.push(b'\n');
            out.write_all(&bytes)
                .and_then(|()| out.flush())
                .map_err(|_| CliError::new(super::Exit::Other, "could not write stdout"))?;
        }
    }
}

/// 메시지 하나. 알림(id 없음)에는 답하지 않는다.
fn handle(ctx: &Ctx, msg: &Value) -> Option<Value> {
    let id = msg.get("id").cloned()?;
    let Some(method) = msg.get("method").and_then(Value::as_str) else {
        return Some(error(id, -32600, "invalid request"));
    };
    let params = msg.get("params").cloned().unwrap_or(Value::Null);
    let result = match method {
        "initialize" => initialize(&params),
        "ping" => json!({}),
        "tools/list" => json!({ "tools": tools(ctx.leader_key.is_some()) }),
        "tools/call" => call(ctx, &params),
        _ => return Some(error(id, -32601, "method not found")),
    };
    Some(json!({ "jsonrpc": "2.0", "id": id, "result": result }))
}

fn error(id: Value, code: i64, message: &str) -> Value {
    json!({ "jsonrpc": "2.0", "id": id, "error": { "code": code, "message": message } })
}

fn initialize(params: &Value) -> Value {
    let asked = params.get("protocolVersion").and_then(Value::as_str);
    let version = asked
        .filter(|v| PROTOCOL_VERSIONS.contains(v))
        .unwrap_or(PROTOCOL_VERSIONS[0]);
    json!({
        "protocolVersion": version,
        "capabilities": { "tools": {} },
        "serverInfo": { "name": "pitwall", "version": env!("CARGO_PKG_VERSION") },
        "instructions": INSTRUCTIONS,
    })
}

fn tool(name: &str, description: &str, properties: Value, required: &[&str]) -> Value {
    json!({
        "name": name,
        "description": description,
        "inputSchema": {
            "type": "object",
            "properties": properties,
            "required": required,
            "additionalProperties": false,
        },
    })
}

/// 도구 목록. 리더 도구는 리더 키가 있는 세션에만 보인다.
fn tools(leader: bool) -> Vec<Value> {
    let task_report = |name: &str, what: &str| {
        tool(
            name,
            &format!("작업 N을 {what}로 보고한다(자기 작업, 리더는 아무 작업이나)."),
            json!({
                "task": { "type": "integer", "minimum": 1, "description": "작업 번호" },
                "text": { "type": "string", "description": "한 줄 요약 또는 이유" },
            }),
            &["task"],
        )
    };
    let mut list = vec![
        tool(
            "team_send",
            "팀원에게 메시지를 보낸다. 사용자에게 답하려고 쓰지 않는다.",
            json!({
                "to": { "type": "string", "description": "all, 또는 팀원 이름(여럿이면 쉼표로)" },
                "text": { "type": "string", "description": "보낼 글(8 KiB까지)" },
            }),
            &["to", "text"],
        ),
        tool(
            "team_members",
            "팀원 목록: 이름, 상태, 브랜치, 하는 일, 맡은 일(탭 구분). *가 나다.",
            json!({}),
            &[],
        ),
        tool(
            "team_tasks",
            "계획의 작업 목록: 번호, 상태, 담당, 제목(탭 구분).",
            json!({}),
            &[],
        ),
        task_report("team_done", "끝냄"),
        task_report("team_failed", "실패"),
    ];
    if leader {
        list.extend([
            tool(
                "team_plan",
                "계획을 낸다. 고칠 때는 전체 목록을 다시 보낸다. 사용자가 [시작]해야 새 팀원을 띄운다.",
                json!({
                    "tasks": {
                        "type": "array",
                        "items": {
                            "type": "object",
                            "properties": {
                                "title": { "type": "string" },
                                "spec": { "type": "string" },
                                "assignee": { "type": "string", "description": "팀원 이름" },
                                "deps": { "type": "array", "items": { "type": "integer" }, "description": "앞 작업 번호" },
                            },
                            "required": ["title", "spec", "assignee"],
                        },
                    },
                    "new_members": {
                        "type": "array",
                        "description": "6명까지",
                        "items": {
                            "type": "object",
                            "properties": {
                                "name": { "type": "string" },
                                "duty": { "type": "string" },
                            },
                            "required": ["name"],
                        },
                    },
                }),
                &["tasks"],
            ),
            tool(
                "team_ask",
                "사용자에게 묻는다. ready인 작업이 이 답을 기다릴 수 있다.",
                json!({
                    "question": { "type": "string" },
                    "options": { "type": "array", "items": { "type": "string" }, "description": "고를 답" },
                    "task": { "type": "integer", "minimum": 1, "description": "이 질문을 기다리는 작업" },
                }),
                &["question"],
            ),
            permission_tool("team_approve", "허용"),
            permission_tool("team_deny", "거부"),
        ]);
    }
    list
}

fn permission_tool(name: &str, what: &str) -> Value {
    tool(
        name,
        &format!("팀원의 권한 요청 한 건을 {what}한다. 코드와 이유는 꼭 적는다."),
        json!({
            "request": { "type": "string", "description": "알림의 8자 요청 번호" },
            "code": { "type": "string", "description": "알림의 허용 team approve 줄에 있는 코드" },
            "reason": { "type": "string" },
        }),
        &["request", "code", "reason"],
    )
}

/// `tools/call`. 인자 오류·명령 실패는 프로토콜 오류가 아니라 `isError` 결과로 돌려준다.
fn call(ctx: &Ctx, params: &Value) -> Value {
    let name = params.get("name").and_then(Value::as_str).unwrap_or("");
    let args = params
        .get("arguments")
        .cloned()
        .unwrap_or_else(|| json!({}));
    let mut out = Vec::new();
    let result = run_tool(ctx, name, &args, &mut out);
    let (text, is_error) = match result {
        Ok(()) if out.is_empty() => ("ok".to_owned(), false),
        Ok(()) => (String::from_utf8_lossy(&out).into_owned(), false),
        Err(e) => (e.message, true),
    };
    json!({ "content": [{ "type": "text", "text": text }], "isError": is_error })
}

fn run_tool(ctx: &Ctx, name: &str, args: &Value, out: &mut dyn Write) -> CliResult {
    let leader = ctx.leader_key.is_some();
    match name {
        "team_send" => commands::team_send_text(ctx, &string(args, "to")?, &string(args, "text")?),
        "team_members" => commands::team_members(ctx, out),
        "team_tasks" => commands::team_tasks(ctx, out),
        "team_done" | "team_failed" => commands::team_task(
            ctx,
            task(args, "task")?.ok_or_else(|| usage("task is required"))?,
            name == "team_done",
            &optional(args, "text")?.unwrap_or_default(),
        ),
        "team_plan" if leader => {
            let mut plan = json!({ "tasks": args.get("tasks").cloned().unwrap_or(Value::Null) });
            if let Some(members) = args.get("new_members") {
                plan["new_members"] = members.clone();
            }
            commands::team_plan_value(ctx, &plan)
        }
        "team_ask" if leader => {
            let options = match args.get("options") {
                None | Some(Value::Null) => Vec::new(),
                Some(Value::Array(items)) => items
                    .iter()
                    .map(|v| {
                        v.as_str()
                            .map(str::to_owned)
                            .ok_or_else(|| usage("options must be strings"))
                    })
                    .collect::<CliResult<_>>()?,
                Some(_) => return Err(usage("options must be a list")),
            };
            commands::team_ask(
                ctx,
                &string(args, "question")?,
                &options,
                task(args, "task")?,
            )
        }
        "team_approve" | "team_deny" if leader => commands::team_permission(
            ctx,
            &string(args, "request")?,
            &string(args, "code")?,
            name == "team_approve",
            &string(args, "reason")?,
        ),
        _ => Err(usage("unknown tool")),
    }
}

fn usage(message: &str) -> CliError {
    CliError::new(super::Exit::Usage, message)
}

fn string(args: &Value, key: &str) -> CliResult<String> {
    optional(args, key)?.ok_or_else(|| usage(&format!("{key} is required")))
}

fn optional(args: &Value, key: &str) -> CliResult<Option<String>> {
    match args.get(key) {
        None | Some(Value::Null) => Ok(None),
        Some(Value::String(s)) => Ok(Some(s.clone())),
        Some(_) => Err(usage(&format!("{key} must be a string"))),
    }
}

fn task(args: &Value, key: &str) -> CliResult<Option<u32>> {
    match args.get(key) {
        None | Some(Value::Null) => Ok(None),
        // `1.0`처럼 소수점으로 온 정수도 받는다.
        Some(v) => v
            .as_u64()
            .or_else(|| {
                v.as_f64()
                    .filter(|f| f.fract() == 0.0 && *f >= 1.0 && *f <= f64::from(u32::MAX))
                    .map(|f| f as u64)
            })
            .and_then(|n| u32::try_from(n).ok())
            .filter(|n| *n > 0)
            .map(Some)
            .ok_or_else(|| usage(&format!("{key} must be a task number"))),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn ctx(tag: Option<&str>, leader: bool) -> Ctx {
        Ctx {
            runtime_path: std::path::PathBuf::from("no-such-dir/runtime.json"),
            cwd: std::path::PathBuf::from("."),
            session_tag: tag.map(str::to_owned),
            leader_key: leader.then(|| "k".repeat(64)),
        }
    }

    /// 줄들을 넣고 답한 줄들을 JSON으로.
    fn exchange(ctx: &Ctx, lines: &[&str]) -> Vec<Value> {
        let input = lines.join("\n");
        let mut out = Vec::new();
        serve(ctx, input.as_bytes(), &mut out).unwrap();
        String::from_utf8(out)
            .unwrap()
            .lines()
            .map(|l| serde_json::from_str(l).unwrap())
            .collect()
    }

    fn names(reply: &Value) -> Vec<String> {
        reply["result"]["tools"]
            .as_array()
            .unwrap()
            .iter()
            .map(|t| t["name"].as_str().unwrap().to_owned())
            .collect()
    }

    #[test]
    fn initialize_echoes_known_version_and_lists_tools() {
        let ctx = ctx(Some("t"), false);
        let r = exchange(
            &ctx,
            &[
                r#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"c","version":"1"}}}"#,
                r#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#,
                r#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#,
                r#"{"jsonrpc":"2.0","id":3,"method":"ping"}"#,
            ],
        );
        assert_eq!(r.len(), 3, "알림에는 답하지 않는다: {r:?}");
        assert_eq!(r[0]["id"], 1);
        assert_eq!(r[0]["result"]["protocolVersion"], "2025-06-18");
        assert_eq!(r[0]["result"]["serverInfo"]["name"], "pitwall");
        assert!(r[0]["result"]["capabilities"]["tools"].is_object());
        assert_eq!(
            names(&r[1]),
            [
                "team_send",
                "team_members",
                "team_tasks",
                "team_done",
                "team_failed"
            ]
        );
        assert_eq!(r[2]["result"], json!({}));
    }

    #[test]
    fn unknown_version_gets_the_newest_known() {
        let r = exchange(
            &ctx(None, false),
            &[
                r#"{"jsonrpc":"2.0","id":"a","method":"initialize","params":{"protocolVersion":"2099-01-01"}}"#,
            ],
        );
        assert_eq!(r[0]["id"], "a");
        assert_eq!(r[0]["result"]["protocolVersion"], PROTOCOL_VERSIONS[0]);
    }

    #[test]
    fn leader_sees_leader_tools_and_members_cannot_call_them() {
        let list = r#"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#;
        let leader = names(&exchange(&ctx(Some("t"), true), &[list])[0]);
        for t in ["team_plan", "team_ask", "team_approve", "team_deny"] {
            assert!(leader.contains(&t.to_owned()), "{t}");
        }
        let r = exchange(
            &ctx(Some("t"), false),
            &[
                r#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"team_approve","arguments":{"request":"abcd1234","code":"c","reason":"x"}}}"#,
            ],
        );
        assert_eq!(r[0]["result"]["isError"], true);
        assert_eq!(r[0]["result"]["content"][0]["text"], "unknown tool");
    }

    #[test]
    fn bad_input_is_answered_without_stopping() {
        let r = exchange(
            &ctx(Some("t"), false),
            &[
                "not json",
                r#"{"jsonrpc":"2.0","id":1,"method":"nope"}"#,
                r#"{"jsonrpc":"2.0","id":2}"#,
                r#"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"team_send","arguments":{"to":"all"}}}"#,
                r#"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"team_done","arguments":{"task":0}}}"#,
                r#"{"jsonrpc":"2.0","id":5,"method":"ping"}"#,
            ],
        );
        assert_eq!(r[0]["error"]["code"], -32700);
        assert_eq!(r[0]["id"], Value::Null);
        assert_eq!(r[1]["error"]["code"], -32601);
        assert_eq!(r[2]["error"]["code"], -32600);
        assert_eq!(r[3]["result"]["isError"], true);
        assert_eq!(r[3]["result"]["content"][0]["text"], "text is required");
        assert_eq!(
            r[4]["result"]["content"][0]["text"],
            "task must be a task number"
        );
        assert_eq!(r[5]["id"], 5, "오류 뒤에도 계속 답한다");
    }

    #[test]
    fn task_number_accepts_whole_floats_only() {
        assert_eq!(task(&json!({"task": 3}), "task"), Ok(Some(3)));
        assert_eq!(task(&json!({"task": 3.0}), "task"), Ok(Some(3)));
        assert_eq!(task(&json!({}), "task"), Ok(None));
        for bad in [json!(2.5), json!(0), json!(-1), json!("3"), json!(1e12)] {
            assert!(task(&json!({ "task": bad }), "task").is_err(), "{bad}");
        }
    }

    #[test]
    fn outside_a_team_session_tools_fail_without_calling_the_server() {
        let r = exchange(
            &ctx(None, false),
            &[
                r#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"team_members","arguments":{}}}"#,
            ],
        );
        assert_eq!(r[0]["result"]["isError"], true);
        assert_eq!(
            r[0]["result"]["content"][0]["text"],
            "not a pitwall team session"
        );
    }

    #[test]
    fn oversized_line_is_refused_and_next_line_still_answered() {
        let big = format!(
            r#"{{"jsonrpc":"2.0","id":1,"method":"ping","params":{{"x":"{}"}}}}"#,
            "a".repeat(LINE_MAX as usize + 10)
        );
        let r = exchange(
            &ctx(None, false),
            &[&big, r#"{"jsonrpc":"2.0","id":2,"method":"ping"}"#],
        );
        assert_eq!(r.len(), 2);
        assert_eq!(r[0]["error"]["code"], -32700);
        assert_eq!(r[1]["id"], 2);
    }
}
