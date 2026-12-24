//! Claude Code hook 이벤트 파싱. 필드는 관대하게 받는다: 모르는 필드는 무시하고, 없는 필드는 기본값.
//! 공식 문서: https://code.claude.com/docs/en/hooks (2026-11-10 확인)

use std::path::PathBuf;
use std::str::FromStr;

use serde::Deserialize;

use crate::session::SessionEvent;
use crate::team::mask_approval_codes;

/// pitwall이 등록하는 hook 이벤트.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum HookKind {
    SessionStart,
    SessionEnd,
    UserPromptSubmit,
    PreToolUse,
    PostToolUse,
    /// 도구가 실패로 끝남(Bash 종료 코드 0 아님 등). 상태는 `PostToolUse`와 같고 차례 기록에 실패로 (DESIGN.md 4.10).
    PostToolUseFailure,
    Notification,
    Stop,
    /// API 오류로 끝난 차례. 이때는 `Stop`이 오지 않는다.
    StopFailure,
    /// 사용자 중단(Esc 등)으로 차례가 끝남. Claude Code 2.1.335부터라 세션 hook에만 넣는다 (DESIGN.md 4.5).
    Interrupt,
    PermissionRequest,
}

impl HookKind {
    pub const ALL: [HookKind; 11] = [
        HookKind::SessionStart,
        HookKind::SessionEnd,
        HookKind::UserPromptSubmit,
        HookKind::PreToolUse,
        HookKind::PostToolUse,
        HookKind::PostToolUseFailure,
        HookKind::Notification,
        HookKind::Stop,
        HookKind::StopFailure,
        HookKind::Interrupt,
        HookKind::PermissionRequest,
    ];

    pub fn as_str(self) -> &'static str {
        match self {
            HookKind::SessionStart => "SessionStart",
            HookKind::SessionEnd => "SessionEnd",
            HookKind::UserPromptSubmit => "UserPromptSubmit",
            HookKind::PreToolUse => "PreToolUse",
            HookKind::PostToolUse => "PostToolUse",
            HookKind::PostToolUseFailure => "PostToolUseFailure",
            HookKind::Notification => "Notification",
            HookKind::Stop => "Stop",
            HookKind::StopFailure => "StopFailure",
            HookKind::Interrupt => "Interrupt",
            HookKind::PermissionRequest => "PermissionRequest",
        }
    }
}

impl FromStr for HookKind {
    type Err = UnknownHook;

    fn from_str(s: &str) -> Result<Self, Self::Err> {
        HookKind::ALL
            .into_iter()
            .find(|k| k.as_str() == s)
            .ok_or_else(|| UnknownHook(s.to_owned()))
    }
}

#[derive(Debug, thiserror::Error)]
#[error("unknown hook event: {0}")]
pub struct UnknownHook(pub String);

/// hook 입력 JSON. 이벤트마다 쓰는 필드가 다르므로 전부 선택 필드로 둔다.
#[derive(Debug, Clone, Default, Deserialize)]
#[serde(default)]
pub struct HookPayload {
    pub session_id: String,
    pub cwd: Option<PathBuf>,
    pub hook_event_name: Option<String>,
    pub source: Option<String>,
    pub reason: Option<String>,
    pub prompt: Option<String>,
    pub tool_name: Option<String>,
    pub tool_input: Option<serde_json::Value>,
    pub message: Option<String>,
    pub title: Option<String>,
    pub notification_type: Option<String>,
    pub last_assistant_message: Option<String>,
    /// Stop: 아직 도는 백그라운드 작업. 항목 내용은 정해져 있지 않아 개수만 쓴다 (DESIGN.md 4.3).
    pub background_tasks: Option<Vec<serde_json::Value>>,
    /// 공통 필드: 하위 에이전트 안에서 난 이벤트에만 있다. 메인 에이전트면 없다 (DESIGN.md 4.3).
    pub agent_id: Option<String>,
    /// Codex만 보내는 턴 id. 표시 없는 hook이 Codex에서 왔는지 가리는 데만 쓴다 (DESIGN.md 4.8).
    pub turn_id: Option<String>,
    /// `PostToolUseFailure`: 도구가 스스로 실패한 게 아니라 중단됐다.
    pub is_interrupt: Option<bool>,
    /// `PostToolUse`: 도구 결과. 차례 기록이 Bash 출력의 테스트 결과 줄과 바뀐 파일(`bashEditDiff`)만 본다(DESIGN.md 4.10).
    pub tool_response: Option<serde_json::Value>,
    /// `PostToolUseFailure`: 실패 내용(`Exit code N` + 출력).
    pub error: Option<String>,
}

impl HookPayload {
    pub fn parse(json: &[u8]) -> Result<Self, serde_json::Error> {
        serde_json::from_slice(json)
    }

    /// `AskUserQuestion`의 `PermissionRequest`인지. 허용/거부가 아니라 질문이라 카드를 만들지 않는다
    /// (DESIGN.md 4.4).
    pub fn is_question(&self) -> bool {
        self.tool_name.as_deref() == Some(ASK_USER_QUESTION)
    }

    /// 세션 상태 머신에 넣을 이벤트로 바꾼다. 상태에 영향이 없는 hook이면 None.
    pub fn to_event(&self, kind: HookKind) -> Option<SessionEvent> {
        let tool = || self.tool_name.clone().unwrap_or_else(|| "tool".into());
        Some(match kind {
            HookKind::SessionStart => SessionEvent::Started,
            HookKind::SessionEnd => SessionEvent::Ended,
            HookKind::UserPromptSubmit => SessionEvent::PromptSubmitted {
                prompt: truncate(
                    &mask_approval_codes(self.prompt.as_deref().unwrap_or_default()),
                    PROMPT_MAX,
                ),
            },
            HookKind::PreToolUse => SessionEvent::ToolStarting {
                activity: mask_approval_codes(&tool_summary(&tool(), self.tool_input.as_ref())),
                agent_id: self.agent_id.clone(),
            },
            HookKind::PostToolUse | HookKind::PostToolUseFailure => SessionEvent::ToolFinished {
                agent_id: self.agent_id.clone(),
            },
            HookKind::PermissionRequest if self.is_question() => SessionEvent::InputRequested {
                message: self.first_question().unwrap_or_else(tool),
            },
            // request_id는 응답을 기다리는 쪽(Board::request_permission)이 채운다.
            HookKind::PermissionRequest => SessionEvent::PermissionRequested {
                request_id: None,
                tool_name: tool(),
                summary: mask_approval_codes(&tool_summary(&tool(), self.tool_input.as_ref())),
                agent_id: self.agent_id.clone(),
            },
            HookKind::Stop => {
                let reply = self
                    .last_assistant_message
                    .as_deref()
                    .map(mask_approval_codes)
                    .as_deref()
                    .and_then(reply_line);
                match self.background_tasks.as_ref().map_or(0, Vec::len) {
                    0 => SessionEvent::Stopped { reply },
                    tasks => SessionEvent::WaitingOnBackground { tasks, reply },
                }
            }
            // 오류 문구(`last_assistant_message`)는 답이 아니다. 지난 답 줄을 그대로 둔다.
            HookKind::StopFailure | HookKind::Interrupt => SessionEvent::Stopped { reply: None },
            HookKind::Notification => {
                let message = self.message.clone().unwrap_or_default();
                match self.notification_type.as_deref() {
                    Some("elicitation_dialog" | "agent_needs_input") => {
                        SessionEvent::InputRequested { message }
                    }
                    Some("permission_prompt") => SessionEvent::PermissionPrompt {
                        message,
                        agent_id: self.agent_id.clone(),
                    },
                    _ => return None,
                }
            }
        })
    }

    /// `AskUserQuestion` 입력의 첫 질문 한 줄.
    fn first_question(&self) -> Option<String> {
        let q = self
            .tool_input
            .as_ref()?
            .get("questions")?
            .get(0)?
            .get("question")?;
        let line = q.as_str()?.lines().next()?;
        Some(truncate(line, SUMMARY_MAX))
    }
}

const ASK_USER_QUESTION: &str = "AskUserQuestion";
const SUMMARY_MAX: usize = 120;
/// 마지막 지시(`last_prompt`)로 남기는 최대 글자 수. 세션 upsert마다 UI로 나가므로 앞부분만 둔다.
const PROMPT_MAX: usize = 300;

/// 세션 카드의 마지막 답(`last_reply`) 최대 글자 수.
pub const REPLY_LINE_MAX: usize = 120;

/// `Stop`의 `last_assistant_message`에서 카드에 보일 한 줄. 내용이 있는 첫 줄에서 제어 문자와 가벼운
/// 마크다운 표시(줄 앞 `#`·`>`·`-`·`*`, `**`)를 빼고 120자에서 자른다. 없으면 None.
pub fn reply_line(raw: &str) -> Option<String> {
    raw.lines()
        .map(clean_reply_line)
        .find(|l| !l.is_empty())
        .map(|l| truncate(&l, REPLY_LINE_MAX))
}

fn clean_reply_line(line: &str) -> String {
    let text: String = line
        .chars()
        .map(|c| if c == '\t' { ' ' } else { c })
        .filter(|c| !c.is_control())
        .collect();
    let mut t = text.trim().trim_start_matches(['#', '>', ' ']);
    for bullet in ["- ", "* "] {
        if let Some(rest) = t.strip_prefix(bullet) {
            t = rest;
        }
    }
    // 구분선·코드 울타리만 있는 줄은 내용이 없다.
    if t.chars()
        .all(|c| matches!(c, '-' | '*' | '_' | '=' | '`' | '~' | ' '))
    {
        return String::new();
    }
    t.replace("**", "").trim().to_owned()
}

/// 카드에 보여 줄 한 줄 요약. 예: `Bash: ./gradlew test`
pub fn tool_summary(tool_name: &str, input: Option<&serde_json::Value>) -> String {
    let detail = input.and_then(|v| {
        [
            "command",
            "file_path",
            "path",
            "pattern",
            "url",
            "description",
        ]
        .iter()
        .find_map(|k| v.get(*k).and_then(|x| x.as_str()))
    });
    let text = match detail {
        Some(d) => format!("{tool_name}: {}", d.lines().next().unwrap_or("")),
        None => tool_name.to_owned(),
    };
    truncate(&text, SUMMARY_MAX)
}

fn truncate(s: &str, max: usize) -> String {
    if s.chars().count() <= max {
        s.to_owned()
    } else {
        let mut out: String = s.chars().take(max - 1).collect();
        out.push('…');
        out
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn fixture(name: &str) -> HookPayload {
        let path = format!("{}/tests/fixtures/{name}.json", env!("CARGO_MANIFEST_DIR"));
        HookPayload::parse(&std::fs::read(path).unwrap()).unwrap()
    }

    #[test]
    fn kind_round_trips() {
        for k in HookKind::ALL {
            assert_eq!(k.as_str().parse::<HookKind>().unwrap(), k);
        }
        assert!("Nope".parse::<HookKind>().is_err());
    }

    #[test]
    fn every_fixture_parses_with_session_and_cwd() {
        for k in HookKind::ALL {
            let p = fixture(k.as_str());
            assert_eq!(p.session_id, "abc123", "{}", k.as_str());
            assert!(p.cwd.is_some(), "{}", k.as_str());
            assert_eq!(p.hook_event_name.as_deref(), Some(k.as_str()));
        }
    }

    #[test]
    fn unknown_fields_and_missing_fields_are_fine() {
        let p = HookPayload::parse(br#"{"session_id":"x","brand_new_field":{"a":1}}"#).unwrap();
        assert_eq!(p.session_id, "x");
        assert!(p.cwd.is_none());
        let p = HookPayload::parse(b"{}").unwrap();
        assert_eq!(p.session_id, "");
    }

    #[test]
    fn approval_codes_never_reach_the_board() {
        let line = "허용 team approve ab12cd34 k7qx 이유 / 거절 team deny ab12cd34 k7qx 이유";
        let p = HookPayload::parse(
            serde_json::json!({
                "session_id": "x",
                "prompt": line,
                "tool_name": "Bash",
                "tool_input": { "command": "pitwall team approve ab12cd34 k7qx ok" },
                "last_assistant_message": "team approve ab12cd34 k7qx 로 허용했다",
            })
            .to_string()
            .as_bytes(),
        )
        .unwrap();
        for kind in [
            HookKind::UserPromptSubmit,
            HookKind::PreToolUse,
            HookKind::PermissionRequest,
            HookKind::Stop,
        ] {
            let e = format!("{:?}", p.to_event(kind));
            assert!(!e.contains("k7qx"), "{e}");
            assert!(e.contains("••••"), "{e}");
        }
    }

    #[test]
    fn stop_failure_ends_the_turn() {
        assert_eq!(
            "StopFailure".parse::<HookKind>().unwrap(),
            HookKind::StopFailure
        );
        let p = HookPayload::parse(br#"{"session_id":"x","error":"rate_limit"}"#).unwrap();
        assert_eq!(
            p.to_event(HookKind::StopFailure),
            Some(SessionEvent::Stopped { reply: None })
        );
    }

    #[test]
    fn stop_with_background_tasks_counts_them() {
        let p = HookPayload::parse(br#"{"session_id":"x"}"#).unwrap();
        assert_eq!(
            p.to_event(HookKind::Stop),
            Some(SessionEvent::Stopped { reply: None })
        );
        let p = HookPayload::parse(
            br#"{"session_id":"x","background_tasks":[{"id":"b1","type":"shell"},{"id":"a2","type":"subagent"}],"session_crons":[]}"#,
        )
        .unwrap();
        assert_eq!(
            p.to_event(HookKind::Stop),
            Some(SessionEvent::WaitingOnBackground {
                tasks: 2,
                reply: None
            })
        );
        // 예약만 있으면 지금 도는 것이 없다.
        let p = HookPayload::parse(
            br#"{"session_id":"x","background_tasks":[],"session_crons":[{"id":"c"}]}"#,
        )
        .unwrap();
        assert_eq!(
            p.to_event(HookKind::Stop),
            Some(SessionEvent::Stopped { reply: None })
        );
    }

    #[test]
    fn stop_carries_first_reply_line_and_failure_does_not() {
        assert_eq!(
            fixture("Stop").to_event(HookKind::Stop),
            Some(SessionEvent::Stopped {
                reply: Some("I've completed the refactoring.".into())
            })
        );
        let p = HookPayload::parse(
            br#"{"session_id":"x","last_assistant_message":"done","background_tasks":[{"id":"b"}]}"#,
        )
        .unwrap();
        assert_eq!(
            p.to_event(HookKind::Stop),
            Some(SessionEvent::WaitingOnBackground {
                tasks: 1,
                reply: Some("done".into())
            })
        );
        // StopFailure의 오류 문구는 답이 아니다.
        assert_eq!(
            fixture("StopFailure").to_event(HookKind::StopFailure),
            Some(SessionEvent::Stopped { reply: None })
        );
        assert_eq!(
            fixture("Interrupt").to_event(HookKind::Interrupt),
            Some(SessionEvent::Stopped { reply: None })
        );
    }

    #[test]
    fn reply_line_is_a_light_first_line() {
        assert_eq!(reply_line(""), None);
        assert_eq!(reply_line(" \n\t\r\n  "), None);
        assert_eq!(
            reply_line("\n\n  Fixed the bug.\nDetails below").as_deref(),
            Some("Fixed the bug.")
        );
        assert_eq!(reply_line("## Summary").as_deref(), Some("Summary"));
        assert_eq!(reply_line("> quoted").as_deref(), Some("quoted"));
        assert_eq!(reply_line("- item one").as_deref(), Some("item one"));
        assert_eq!(reply_line("* item two").as_deref(), Some("item two"));
        assert_eq!(reply_line("**Done.**").as_deref(), Some("Done."));
        assert_eq!(
            reply_line("**완료:** 테스트 통과").as_deref(),
            Some("완료: 테스트 통과")
        );
        // 구분선만 있는 줄은 건너뛴다.
        assert_eq!(reply_line("---\nok").as_deref(), Some("ok"));
        assert_eq!(
            reply_line("a\u{1b}[31mb\u{7}c\td").as_deref(),
            Some("a[31mbc d")
        );
        let long = "가".repeat(300);
        let line = reply_line(&long).unwrap();
        assert_eq!(line.chars().count(), REPLY_LINE_MAX);
        assert!(line.ends_with('…'));
        assert_eq!(
            reply_line(&"a".repeat(REPLY_LINE_MAX))
                .unwrap()
                .chars()
                .count(),
            REPLY_LINE_MAX
        );
    }

    #[test]
    fn pre_tool_use_summary() {
        let e = fixture("PreToolUse").to_event(HookKind::PreToolUse);
        assert_eq!(
            e,
            Some(SessionEvent::ToolStarting {
                activity: "Bash: npm test".into(),
                agent_id: None,
            })
        );
    }

    #[test]
    fn permission_request_event() {
        let e = fixture("PermissionRequest").to_event(HookKind::PermissionRequest);
        assert_eq!(
            e,
            Some(SessionEvent::PermissionRequested {
                request_id: None,
                tool_name: "Bash".into(),
                summary: "Bash: rm -rf node_modules".into(),
                agent_id: None,
            })
        );
    }

    /// `AskUserQuestion` 권한 요청은 질문 대기(`needs_input`). 메시지는 첫 질문.
    #[test]
    fn ask_user_question_permission_is_input_request() {
        let p = HookPayload::parse(
            r#"{"session_id":"x","tool_name":"AskUserQuestion","tool_input":{"questions":[{"question":"A or B?"},{"question":"C?"}]}}"#.as_bytes(),
        )
        .unwrap();
        assert!(p.is_question());
        assert_eq!(
            p.to_event(HookKind::PermissionRequest),
            Some(SessionEvent::InputRequested {
                message: "A or B?".into()
            })
        );
        let p = HookPayload::parse(br#"{"session_id":"x","tool_name":"AskUserQuestion"}"#).unwrap();
        assert_eq!(
            p.to_event(HookKind::PermissionRequest),
            Some(SessionEvent::InputRequested {
                message: "AskUserQuestion".into()
            })
        );
        assert!(!fixture("PermissionRequest").is_question());
    }

    /// 공통 필드 `agent_id`: 하위 에이전트 이벤트에만 있고, 없으면 None (메인 에이전트).
    #[test]
    fn agent_id_is_carried_into_events() {
        let p = HookPayload::parse(
            br#"{"session_id":"x","agent_id":"a1","agent_type":"Explore","tool_name":"Read"}"#,
        )
        .unwrap();
        let a1 = Some("a1".to_owned());
        assert_eq!(
            p.to_event(HookKind::PostToolUse),
            Some(SessionEvent::ToolFinished {
                agent_id: a1.clone()
            })
        );
        assert!(matches!(
            p.to_event(HookKind::PreToolUse),
            Some(SessionEvent::ToolStarting { agent_id, .. }) if agent_id == a1
        ));
        assert!(matches!(
            p.to_event(HookKind::PermissionRequest),
            Some(SessionEvent::PermissionRequested { agent_id, .. }) if agent_id == a1
        ));
        assert_eq!(
            fixture("PostToolUse").to_event(HookKind::PostToolUse),
            Some(SessionEvent::ToolFinished { agent_id: None })
        );
    }

    #[test]
    fn notification_types_map_to_events() {
        let mut p = fixture("Notification");
        assert!(matches!(
            p.to_event(HookKind::Notification),
            Some(SessionEvent::PermissionPrompt { .. })
        ));
        p.notification_type = Some("elicitation_dialog".into());
        assert!(matches!(
            p.to_event(HookKind::Notification),
            Some(SessionEvent::InputRequested { .. })
        ));
        p.notification_type = Some("idle_prompt".into());
        assert_eq!(p.to_event(HookKind::Notification), None);
        p.notification_type = None;
        assert_eq!(p.to_event(HookKind::Notification), None);
    }

    #[test]
    fn summary_truncates_and_uses_first_line() {
        let long = serde_json::json!({ "command": format!("{}\nsecond", "x".repeat(300)) });
        let s = tool_summary("Bash", Some(&long));
        assert_eq!(s.chars().count(), SUMMARY_MAX);
        assert!(!s.contains("second"));
        assert_eq!(tool_summary("Task", None), "Task");
    }

    /// 마지막 지시는 upsert마다 나가므로 앞부분만 둔다. 한글처럼 여러 바이트 글자도 글자 단위로 자른다.
    #[test]
    fn prompt_is_truncated_on_char_boundary() {
        let prompt_of = |text: String| {
            let p = HookPayload {
                prompt: Some(text),
                ..Default::default()
            };
            match p.to_event(HookKind::UserPromptSubmit) {
                Some(SessionEvent::PromptSubmitted { prompt }) => prompt,
                e => panic!("unexpected {e:?}"),
            }
        };
        let long = prompt_of("가".repeat(PROMPT_MAX * 3));
        assert_eq!(long.chars().count(), PROMPT_MAX);
        assert!(long.ends_with('…'));
        let short = "짧은 지시\n둘째 줄".to_owned();
        assert_eq!(prompt_of(short.clone()), short);
        let exact = "x".repeat(PROMPT_MAX);
        assert_eq!(prompt_of(exact.clone()), exact);
    }
}
