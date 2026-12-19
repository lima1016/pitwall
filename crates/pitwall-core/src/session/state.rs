//! 세션 상태 머신. 상태 전환은 이 파일에서만 일어난다 (DESIGN.md 2.1).

use jiff::{SignedDuration, Timestamp};
use serde::Serialize;
use uuid::Uuid;

use super::{Origin, PendingRequest, Session, SessionEvent};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum Status {
    Starting,
    Working,
    NeedsPermission,
    NeedsInput,
    Idle,
    Ended,
    Failed,
    Stopped,
}

impl Status {
    pub fn is_terminal(self) -> bool {
        matches!(self, Status::Ended | Status::Failed | Status::Stopped)
    }

    pub fn is_waiting(self) -> bool {
        matches!(self, Status::NeedsPermission | Status::NeedsInput)
    }
}

/// 세션 hook의 도구 이벤트(`PreToolUse`·`PostToolUse`)는 async라 순서가 바뀌어 올 수 있다. 권한 요청·Stop 뒤
/// 이 시간 안에 온 도구 이벤트는 그 앞 도구의 늦은 이벤트로 본다 (DESIGN.md 4.4, 2026-12-09).
pub const LATE_TOOL_EVENT: SignedDuration = SignedDuration::from_secs(1);

/// hook이 이 시간 동안 오지 않으면 stale.
pub const STALE_AFTER: SignedDuration = SignedDuration::from_mins(30);

/// 다음 상태. 순수 함수라 전환표를 그대로 테스트한다.
pub fn transition(current: Status, event: &SessionEvent) -> Status {
    use SessionEvent as E;
    if current.is_terminal() {
        // 끝난 세션은 같은 id로 다시 시작(resume)할 때만 살아난다.
        return match event {
            E::Started => Status::Starting,
            _ => current,
        };
    }
    match event {
        E::Started => Status::Starting,
        E::PromptSubmitted { .. }
        | E::ToolStarting { .. }
        | E::ToolFinished { .. }
        | E::PermissionAnswered { .. } => Status::Working,
        // 터미널이 계속 묻고 있다. 상태는 그대로.
        E::PermissionExpired { .. } => current,
        E::PermissionRequested { .. } | E::PermissionPrompt { .. } => Status::NeedsPermission,
        E::InputRequested { .. } => Status::NeedsInput,
        // 백그라운드 작업이 남아도 차례는 끝났다. 남은 개수는 현재 작업 칸에만 보인다.
        E::Stopped { .. } | E::WaitingOnBackground { .. } => Status::Idle,
        E::ConversationEnded if current.is_waiting() => Status::Idle,
        E::ConversationEnded => current,
        E::Ended | E::ProcessExited { success: true } => Status::Ended,
        E::ProcessExited { success: false } => Status::Failed,
        E::StopRequested => Status::Stopped,
    }
}

/// 백그라운드 작업이 남은 Stop의 현재 작업 표시. 도구 요약처럼 화면에 그대로 나온다.
pub fn background_activity(tasks: usize) -> String {
    if tasks == 1 {
        "background: 1 task".to_owned()
    } else {
        format!("background: {tasks} tasks")
    }
}

/// 이벤트를 세션에 반영한다. 상태, 대기 요청, 현재 활동을 함께 갱신한다.
pub fn apply(session: &mut Session, event: &SessionEvent, now: Timestamp) {
    use SessionEvent as E;
    // 응답과 만료는 지금 대기 중인 그 요청에만 적용된다. 이미 정리된 요청이면 아무것도 안 한다.
    if let E::PermissionAnswered { request_id } | E::PermissionExpired { request_id } = event
        && pending_request_id(session) != Some(*request_id)
    {
        return;
    }
    // 권한을 건 에이전트가 아닌 쪽(병렬 하위 에이전트, 메인)의 도구 이벤트: 그 권한은 아직 터미널에서
    // 묻고 있으니 상태와 대기 요청을 그대로 둔다. 메인은 `agent_id`가 없다(None끼리 같은 에이전트).
    if let E::ToolStarting { agent_id, .. } | E::ToolFinished { agent_id } = event
        && let Some(PendingRequest::Permission {
            agent_id: asker, ..
        }) = &session.pending
        && asker != agent_id
        && !session.status.is_terminal()
    {
        session.updated_at = now;
        session.stale = false;
        return;
    }
    // 늦게 온 도구 이벤트: 권한 요청(같은 에이전트) 또는 Stop(idle) 바로 뒤. 아무것도 바꾸지 않는다.
    if let E::ToolStarting { .. } | E::ToolFinished { .. } = event
        && matches!(session.status, Status::NeedsPermission | Status::Idle)
        && session
            .late_guard_at
            .is_some_and(|at| now - at < LATE_TOOL_EVENT)
    {
        return;
    }
    let next = transition(session.status, event);
    let changed = next != session.status || !session.status.is_terminal();
    if next != session.status {
        session.status_since = now;
    }
    session.status = next;
    session.updated_at = now;
    session.stale = false;
    if !changed {
        return;
    }

    // 방금 답한 요청은 바로 다음 이벤트까지만 본다. 결정이 먹었으면 다음은 도구 이벤트 등이다.
    let answered = session.answered.take();
    match event {
        E::Started => {
            session.pending = None;
            session.current_activity = None;
            session.last_reply = None;
        }
        E::PromptSubmitted { prompt } => {
            session.last_prompt = Some(prompt.clone());
            session.last_reply = None;
            session.pending = None;
            session.current_activity = None;
        }
        E::ToolStarting { activity, .. } => {
            session.current_activity = Some(activity.clone());
            session.pending = None;
        }
        // 터미널에서 먼저 답한 경우를 포함해, 도구가 끝났으면 대기 요청은 끝난 것이다.
        // 활동 로그는 쌓지 않고 현재 작업 표시만 지운다 (DESIGN.md 4.3, 13장).
        E::ToolFinished { .. } => {
            session.pending = None;
            session.current_activity = None;
        }
        E::PermissionRequested {
            request_id,
            tool_name,
            summary,
            agent_id,
        } => {
            session.late_guard_at = Some(now);
            session.pending = Some(PendingRequest::Permission {
                request_id: *request_id,
                tool_name: tool_name.clone(),
                summary: summary.clone(),
                agent_id: agent_id.clone(),
            });
        }
        E::PermissionAnswered { .. } => {
            session.answered = session.pending.take();
        }
        E::PermissionExpired { .. } => {
            if let Some(PendingRequest::Permission { request_id, .. }) = &mut session.pending {
                *request_id = None;
            }
        }
        E::PermissionPrompt { message, agent_id } => {
            // 보드에서 답했는데 터미널이 다시 묻는다: 그 요청을 터미널에서 답할 대기로 되살린다 (DESIGN.md 4.4).
            if let Some(PendingRequest::Permission {
                tool_name,
                summary,
                agent_id: asker,
                ..
            }) = answered
                && asker == *agent_id
            {
                session.late_guard_at = Some(now);
                session.pending = Some(PendingRequest::Permission {
                    request_id: None,
                    tool_name,
                    summary,
                    agent_id: asker,
                });
            } else if !matches!(session.pending, Some(PendingRequest::Permission { .. })) {
                // PermissionRequest가 먼저 왔으면 그 상세 내용(과 request_id)을 유지한다.
                session.late_guard_at = Some(now);
                session.pending = Some(PendingRequest::Permission {
                    request_id: None,
                    tool_name: String::new(),
                    summary: message.clone(),
                    agent_id: agent_id.clone(),
                });
            }
        }
        E::InputRequested { message } => {
            session.pending = Some(PendingRequest::Input {
                message: message.clone(),
            });
        }
        // 차례는 끝났지만 일은 남았다. 대기 요청은 끝났고, 현재 작업 칸에 남은 개수를 보인다.
        E::WaitingOnBackground { tasks, reply } => {
            set_reply(session, reply);
            session.late_guard_at = Some(now);
            session.pending = None;
            session.current_activity = Some(background_activity(*tasks));
        }
        E::Stopped { .. }
        | E::Ended
        | E::ConversationEnded
        | E::ProcessExited { .. }
        | E::StopRequested => {
            if let E::Stopped { reply } = event {
                set_reply(session, reply);
                session.late_guard_at = Some(now);
            }
            session.pending = None;
            session.current_activity = None;
        }
    }
}

/// Stop의 답 첫 줄. 없으면(`StopFailure`, 답 없는 Stop) 지난 값을 그대로 둔다.
fn set_reply(session: &mut Session, reply: &Option<String>) {
    if let Some(r) = reply {
        session.last_reply = Some(r.clone());
    }
}

/// 이 이벤트가 "보드의 답을 무시하고 터미널이 다시 묻는다"는 신호면 그 요청의 도구 이름 (DESIGN.md 4.4).
/// `apply` 전에 부른다.
pub fn ignored_answer<'a>(session: &'a Session, event: &SessionEvent) -> Option<&'a str> {
    let SessionEvent::PermissionPrompt { agent_id, .. } = event else {
        return None;
    };
    match &session.answered {
        Some(PendingRequest::Permission {
            tool_name,
            agent_id: asker,
            ..
        }) if asker == agent_id && !session.status.is_terminal() => Some(tool_name),
        _ => None,
    }
}

/// 보드에서 답할 수 있는 권한 요청의 id.
pub fn pending_request_id(session: &Session) -> Option<Uuid> {
    match &session.pending {
        Some(PendingRequest::Permission { request_id, .. }) => *request_id,
        _ => None,
    }
}

/// observed 세션에 hook이 이 시간 동안 오지 않으면 SessionEnd 없이 사라진 것으로 보고 보드에서 뺀다.
pub const PRUNE_AFTER: SignedDuration = SignedDuration::from_hours(6);

/// 보드에서 뺄 만큼 오래 조용한 observed 세션인가. 상태 전환이 아니다(지우기와 같다):
/// 살아 있던 세션이면 다음 hook이 새로 잡는다. owned는 PTY가 끝을 알려 주므로 보지 않는다.
pub fn is_abandoned(session: &Session, now: Timestamp) -> bool {
    session.origin == Origin::Observed
        && !session.status.is_terminal()
        && now - session.updated_at > PRUNE_AFTER
}

/// stale 플래그를 다시 계산한다. 바뀌었으면 true.
pub fn refresh_stale(session: &mut Session, now: Timestamp) -> bool {
    let stale = session.origin == Origin::Observed
        && !session.status.is_terminal()
        && now - session.updated_at > STALE_AFTER;
    let changed = stale != session.stale;
    session.stale = stale;
    changed
}

#[cfg(test)]
mod tests {
    use super::Status::*;
    use super::*;
    use std::path::PathBuf;

    fn ev_prompt() -> SessionEvent {
        SessionEvent::PromptSubmitted {
            prompt: "hi".into(),
        }
    }
    fn ev_tool() -> SessionEvent {
        SessionEvent::ToolStarting {
            activity: "Bash: ls".into(),
            agent_id: None,
        }
    }
    fn ev_perm() -> SessionEvent {
        SessionEvent::PermissionRequested {
            request_id: None,
            tool_name: "Bash".into(),
            summary: "Bash: rm x".into(),
            agent_id: None,
        }
    }
    fn ev_perm_prompt() -> SessionEvent {
        SessionEvent::PermissionPrompt {
            message: "needs permission".into(),
            agent_id: None,
        }
    }
    fn ev_input() -> SessionEvent {
        SessionEvent::InputRequested {
            message: "Which one?".into(),
        }
    }

    /// 전환표. (현재 상태, 이벤트, 기대 상태)
    #[test]
    fn transition_table() {
        let live = [Starting, Working, NeedsPermission, NeedsInput, Idle];
        for s in live {
            assert_eq!(transition(s, &SessionEvent::Started), Starting, "{s:?}");
            assert_eq!(transition(s, &ev_prompt()), Working, "{s:?}");
            assert_eq!(transition(s, &ev_tool()), Working, "{s:?}");
            assert_eq!(
                transition(s, &SessionEvent::ToolFinished { agent_id: None }),
                Working,
                "{s:?}"
            );
            assert_eq!(transition(s, &ev_perm()), NeedsPermission, "{s:?}");
            assert_eq!(transition(s, &ev_perm_prompt()), NeedsPermission, "{s:?}");
            assert_eq!(transition(s, &ev_input()), NeedsInput, "{s:?}");
            assert_eq!(
                transition(s, &SessionEvent::Stopped { reply: None }),
                Idle,
                "{s:?}"
            );
            let bg = SessionEvent::WaitingOnBackground {
                tasks: 1,
                reply: None,
            };
            assert_eq!(transition(s, &bg), Idle, "{s:?}");
            assert_eq!(transition(s, &SessionEvent::Ended), Ended, "{s:?}");
        }
    }

    #[test]
    fn terminal_states_only_restart_on_session_start() {
        for s in [Ended, Failed, Stopped] {
            assert_eq!(transition(s, &SessionEvent::Started), Starting, "{s:?}");
            for e in [
                ev_prompt(),
                ev_tool(),
                ev_perm(),
                ev_input(),
                SessionEvent::Stopped { reply: None },
            ] {
                assert_eq!(transition(s, &e), s, "{s:?} {e:?}");
            }
        }
    }

    fn session() -> Session {
        Session::new("s1".into(), PathBuf::from("/w"), Timestamp::now())
    }

    #[test]
    fn apply_tracks_prompt_activity_and_pending() {
        let now = Timestamp::now();
        let mut s = session();
        apply(&mut s, &ev_prompt(), now);
        assert_eq!(s.status, Working);
        assert_eq!(s.last_prompt.as_deref(), Some("hi"));

        apply(&mut s, &ev_tool(), now);
        assert_eq!(s.current_activity.as_deref(), Some("Bash: ls"));

        apply(&mut s, &ev_perm(), now);
        assert_eq!(s.status, NeedsPermission);
        assert_eq!(
            s.pending,
            Some(PendingRequest::Permission {
                request_id: None,
                tool_name: "Bash".into(),
                summary: "Bash: rm x".into(),
                agent_id: None,
            })
        );

        // 터미널에서 먼저 답한 경우: PostToolUse가 오면(요청 1초 뒤) 대기 요청을 정리한다.
        apply(
            &mut s,
            &SessionEvent::ToolFinished { agent_id: None },
            now + LATE_TOOL_EVENT,
        );
        assert_eq!(s.status, Working);
        assert_eq!(s.pending, None);
        assert_eq!(s.current_activity, None);

        apply(&mut s, &SessionEvent::Stopped { reply: None }, now);
        assert_eq!(s.status, Idle);
        assert_eq!(s.current_activity, None);
    }

    #[test]
    fn last_reply_is_set_on_stop_and_cleared_on_new_turn() {
        let now = Timestamp::now();
        let mut s = session();
        let stop = |r: Option<&str>| SessionEvent::Stopped {
            reply: r.map(Into::into),
        };
        apply(&mut s, &ev_prompt(), now);
        apply(&mut s, &stop(Some("끝냈다")), now);
        assert_eq!(s.last_reply.as_deref(), Some("끝냈다"));
        // StopFailure(reply 없음)는 지난 답을 그대로 둔다.
        apply(&mut s, &stop(None), now);
        assert_eq!(s.last_reply.as_deref(), Some("끝냈다"));
        // 새 지시는 지운다.
        apply(&mut s, &ev_prompt(), now);
        assert_eq!(s.last_reply, None);
        apply(
            &mut s,
            &SessionEvent::WaitingOnBackground {
                tasks: 1,
                reply: Some("돌리는 중".into()),
            },
            now,
        );
        assert_eq!(s.last_reply.as_deref(), Some("돌리는 중"));
        // 시작(resume·clear)도 지운다.
        apply(&mut s, &SessionEvent::Started, now);
        assert_eq!(s.last_reply, None);
    }

    /// PostToolUse는 활동 로그를 쌓지 않고 현재 작업 표시만 지운다 (DESIGN.md 4.3, 13장).
    #[test]
    fn tool_finished_clears_current_activity() {
        let now = Timestamp::now();
        let mut s = session();
        apply(&mut s, &ev_tool(), now);
        assert_eq!(s.current_activity.as_deref(), Some("Bash: ls"));

        apply(&mut s, &SessionEvent::ToolFinished { agent_id: None }, now);
        assert_eq!(s.status, Working);
        assert_eq!(s.current_activity, None);
    }

    #[test]
    fn permission_prompt_keeps_existing_permission_details() {
        let now = Timestamp::now();
        let mut s = session();
        apply(&mut s, &ev_perm(), now);
        apply(&mut s, &ev_perm_prompt(), now);
        assert!(matches!(
            s.pending,
            Some(PendingRequest::Permission { ref summary, .. }) if summary == "Bash: rm x"
        ));
    }

    #[test]
    fn permission_prompt_without_request_uses_message() {
        let now = Timestamp::now();
        let mut s = session();
        apply(&mut s, &ev_perm_prompt(), now);
        assert!(matches!(
            s.pending,
            Some(PendingRequest::Permission { ref summary, .. }) if summary == "needs permission"
        ));
    }

    #[test]
    fn input_request_sets_pending_message_and_prompt_clears_it() {
        let now = Timestamp::now();
        let mut s = session();
        apply(&mut s, &ev_input(), now);
        assert_eq!(s.status, NeedsInput);
        assert_eq!(
            s.pending,
            Some(PendingRequest::Input {
                message: "Which one?".into()
            })
        );
        apply(&mut s, &ev_prompt(), now);
        assert_eq!(s.pending, None);
    }

    #[test]
    fn apply_updates_timestamp_and_clears_stale() {
        let start = Timestamp::now();
        let mut s = session();
        s.stale = true;
        let later = start + SignedDuration::from_mins(1);
        apply(&mut s, &ev_prompt(), later);
        assert_eq!(s.updated_at, later);
        assert!(!s.stale);
    }

    #[test]
    fn stale_after_thirty_minutes_without_hooks() {
        let mut s = session();
        let t0 = s.updated_at;
        assert!(!refresh_stale(&mut s, t0 + SignedDuration::from_mins(29)));
        assert!(!s.stale);
        assert!(refresh_stale(&mut s, t0 + SignedDuration::from_mins(31)));
        assert!(s.stale);
        assert_eq!(s.status, Starting, "stale은 상태를 바꾸지 않는다");
        assert!(
            !refresh_stale(&mut s, t0 + SignedDuration::from_mins(40)),
            "이미 stale"
        );
    }

    /// owned 프로세스 종료와 중지 API (DESIGN.md 2.1, 4.5).
    #[test]
    fn process_exit_and_stop_transitions() {
        let exit_ok = SessionEvent::ProcessExited { success: true };
        let exit_err = SessionEvent::ProcessExited { success: false };
        for s in [Starting, Working, NeedsPermission, NeedsInput, Idle] {
            assert_eq!(transition(s, &exit_ok), Ended, "{s:?}");
            assert_eq!(transition(s, &exit_err), Failed, "{s:?}");
            assert_eq!(
                transition(s, &SessionEvent::StopRequested),
                Stopped,
                "{s:?}"
            );
        }
        // 중지한 뒤 죽은 프로세스의 종료 코드가 상태를 덮어쓰지 않는다.
        for s in [Ended, Failed, Stopped] {
            assert_eq!(transition(s, &exit_err), s, "{s:?}");
            assert_eq!(transition(s, &SessionEvent::StopRequested), s, "{s:?}");
        }
    }

    #[test]
    fn stop_clears_pending_and_activity() {
        let now = Timestamp::now();
        let mut s = session();
        s.origin = Origin::Owned {
            tag: uuid::Uuid::new_v4(),
        };
        apply(&mut s, &ev_perm(), now);
        apply(&mut s, &SessionEvent::StopRequested, now);
        assert_eq!(s.status, Stopped);
        assert_eq!(s.pending, None);
        assert_eq!(s.current_activity, None);
    }

    #[test]
    fn stop_with_background_tasks_goes_idle_and_shows_count() {
        let now = Timestamp::now();
        let mut s = session();
        apply(&mut s, &ev_input(), now);
        apply(
            &mut s,
            &SessionEvent::WaitingOnBackground {
                tasks: 2,
                reply: None,
            },
            now,
        );
        // 차례는 끝났다. 계속 도는 작업(개발 서버 등)이 있어도 working에 남지 않는다.
        assert_eq!(s.status, Idle);
        assert_eq!(s.pending, None);
        assert_eq!(s.current_activity.as_deref(), Some("background: 2 tasks"));
        assert_eq!(background_activity(1), "background: 1 task");
        // 다시 일하기 시작하면 보통 작업으로, 다음 Stop(빈 목록)이면 응답 완료.
        apply(&mut s, &ev_prompt(), now);
        assert_eq!(s.current_activity, None);
        apply(&mut s, &SessionEvent::Stopped { reply: None }, now);
        assert_eq!(s.status, Idle);
    }

    fn ev_perm_id(id: uuid::Uuid) -> SessionEvent {
        SessionEvent::PermissionRequested {
            request_id: Some(id),
            tool_name: "Bash".into(),
            summary: "Bash: rm x".into(),
            agent_id: None,
        }
    }

    use pending_request_id as pending_id;

    /// 보드에서 답하면 working으로 돌아가고 대기 요청이 사라진다 (DESIGN.md 2.1, 4.4).
    #[test]
    fn permission_answer_resumes_working() {
        let now = Timestamp::now();
        let id = uuid::Uuid::new_v4();
        for s in [Starting, Working, NeedsPermission, NeedsInput, Idle] {
            assert_eq!(
                transition(s, &SessionEvent::PermissionAnswered { request_id: id }),
                Working,
                "{s:?}"
            );
        }
        let mut s = session();
        apply(&mut s, &ev_perm_id(id), now);
        assert_eq!(pending_id(&s), Some(id));
        apply(
            &mut s,
            &SessionEvent::PermissionAnswered { request_id: id },
            now,
        );
        assert_eq!(s.status, Working);
        assert_eq!(s.pending, None);
    }

    /// 다른 요청에 대한 응답은 지금 대기 요청을 건드리지 않는다.
    #[test]
    fn answer_for_other_request_keeps_pending() {
        let now = Timestamp::now();
        let id = uuid::Uuid::new_v4();
        let mut s = session();
        apply(&mut s, &ev_perm_id(id), now);
        let other = uuid::Uuid::new_v4();
        apply(
            &mut s,
            &SessionEvent::PermissionAnswered { request_id: other },
            now,
        );
        assert_eq!(s.status, NeedsPermission);
        assert_eq!(pending_id(&s), Some(id));
        apply(
            &mut s,
            &SessionEvent::PermissionExpired { request_id: other },
            now,
        );
        assert_eq!(pending_id(&s), Some(id));
    }

    /// 보드에서 답했는데 터미널이 다시 물으면(`requiresUserInteraction` MCP 도구) 그 요청을
    /// 터미널에서 답할 대기로 되살리고, 무시된 도구 이름을 알려 준다 (DESIGN.md 4.4).
    #[test]
    fn prompt_after_answer_reopens_request_for_terminal() {
        let now = Timestamp::now();
        let id = uuid::Uuid::new_v4();
        let mut s = session();
        apply(&mut s, &ev_perm_id(id), now);
        let answered = SessionEvent::PermissionAnswered { request_id: id };
        assert_eq!(ignored_answer(&s, &answered), None);
        apply(&mut s, &answered, now);
        assert_eq!(s.status, Working);
        assert_eq!(ignored_answer(&s, &ev_perm_prompt()), Some("Bash"));
        apply(&mut s, &ev_perm_prompt(), now);
        assert_eq!(s.status, NeedsPermission);
        assert_eq!(
            s.pending,
            Some(PendingRequest::Permission {
                request_id: None,
                tool_name: "Bash".into(),
                summary: "Bash: rm x".into(),
                agent_id: None,
            })
        );
        // 한 번만 쓴다.
        assert_eq!(ignored_answer(&s, &ev_perm_prompt()), None);
    }

    /// 답한 뒤 같은 에이전트의 다른 이벤트가 먼저 오면 결정이 먹은 것이다. 뒤의 알림은 새 요청이다.
    #[test]
    fn answer_is_settled_by_next_event() {
        let now = Timestamp::now();
        let id = uuid::Uuid::new_v4();
        for next in [
            SessionEvent::ToolFinished { agent_id: None },
            ev_tool(),
            ev_prompt(),
            SessionEvent::Stopped { reply: None },
        ] {
            let mut s = session();
            apply(&mut s, &ev_perm_id(id), now);
            apply(
                &mut s,
                &SessionEvent::PermissionAnswered { request_id: id },
                now,
            );
            apply(&mut s, &next, now);
            assert_eq!(ignored_answer(&s, &ev_perm_prompt()), None, "{next:?}");
            apply(&mut s, &ev_perm_prompt(), now);
            assert_eq!(
                s.pending,
                Some(PendingRequest::Permission {
                    request_id: None,
                    tool_name: String::new(),
                    summary: "needs permission".into(),
                    agent_id: None,
                }),
                "{next:?}"
            );
        }
    }

    /// 다른 에이전트의 알림은 답한 요청과 상관없다.
    #[test]
    fn prompt_from_other_agent_is_not_the_answered_request() {
        let now = Timestamp::now();
        let id = uuid::Uuid::new_v4();
        let mut s = session();
        apply(&mut s, &ev_perm_id(id), now);
        apply(
            &mut s,
            &SessionEvent::PermissionAnswered { request_id: id },
            now,
        );
        let other = SessionEvent::PermissionPrompt {
            message: "needs permission".into(),
            agent_id: Some("sub".into()),
        };
        assert_eq!(ignored_answer(&s, &other), None);
    }

    /// 타임아웃: 터미널이 계속 묻고 있으므로 상태는 그대로, 보드에서는 답할 수 없게 된다.
    #[test]
    fn permission_expiry_keeps_status_but_drops_request_id() {
        let now = Timestamp::now();
        let id = uuid::Uuid::new_v4();
        let expired = SessionEvent::PermissionExpired { request_id: id };
        for s in [
            Starting,
            Working,
            NeedsPermission,
            NeedsInput,
            Idle,
            Ended,
            Stopped,
        ] {
            assert_eq!(transition(s, &expired), s, "{s:?}");
        }
        let mut s = session();
        apply(&mut s, &ev_perm_id(id), now);
        apply(&mut s, &expired, now);
        assert_eq!(s.status, NeedsPermission);
        assert_eq!(
            s.pending,
            Some(PendingRequest::Permission {
                request_id: None,
                tool_name: "Bash".into(),
                summary: "Bash: rm x".into(),
                agent_id: None,
            })
        );
    }

    /// 터미널에서 먼저 답한 경우: PostToolUse, UserPromptSubmit, Stop이 대기 요청을 지운다.
    #[test]
    fn terminal_answer_clears_answerable_request() {
        let now = Timestamp::now();
        for e in [
            SessionEvent::ToolFinished { agent_id: None },
            ev_prompt(),
            SessionEvent::Stopped { reply: None },
        ] {
            let mut s = session();
            apply(&mut s, &ev_perm_id(uuid::Uuid::new_v4()), now);
            apply(&mut s, &e, now + LATE_TOOL_EVENT);
            assert_eq!(s.pending, None, "{e:?}");
        }
    }

    fn ev_tool_by(agent: Option<&str>) -> SessionEvent {
        SessionEvent::ToolStarting {
            activity: "Read: a.rs".into(),
            agent_id: agent.map(Into::into),
        }
    }
    fn ev_done_by(agent: Option<&str>) -> SessionEvent {
        SessionEvent::ToolFinished {
            agent_id: agent.map(Into::into),
        }
    }
    fn ev_perm_by(id: uuid::Uuid, agent: Option<&str>) -> SessionEvent {
        SessionEvent::PermissionRequested {
            request_id: Some(id),
            tool_name: "Bash".into(),
            summary: "Bash: rm x".into(),
            agent_id: agent.map(Into::into),
        }
    }

    /// 병렬 하위 에이전트: 권한을 건 에이전트가 아닌 쪽의 도구 이벤트는 대기를 지우지 않는다.
    /// 메인(None)이 기다릴 때 하위 B, 하위 A가 기다릴 때 메인과 하위 B 모두 같다.
    #[test]
    fn other_agent_tool_events_keep_pending() {
        let now = Timestamp::now();
        for (asker, other) in [(None, Some("b")), (Some("a"), None), (Some("a"), Some("b"))] {
            let id = uuid::Uuid::new_v4();
            let mut s = session();
            apply(&mut s, &ev_perm_by(id, asker), now);
            for e in [ev_tool_by(other), ev_done_by(other)] {
                apply(&mut s, &e, now);
                assert_eq!(s.status, NeedsPermission, "{asker:?} {e:?}");
                assert_eq!(pending_id(&s), Some(id), "{asker:?} {e:?}");
            }
            // 권한을 건 에이전트의 도구가 끝나면(터미널에서 먼저 답함) 정리한다. None끼리도 같은 에이전트.
            apply(&mut s, &ev_done_by(asker), now + LATE_TOOL_EVENT);
            assert_eq!(s.status, Working, "{asker:?}");
            assert_eq!(s.pending, None, "{asker:?}");
        }
    }

    /// 같은 에이전트(메인 None 포함)의 PreToolUse도 지금처럼 대기를 정리한다.
    #[test]
    fn same_agent_tool_start_clears_pending() {
        let now = Timestamp::now();
        for agent in [None, Some("a")] {
            let mut s = session();
            apply(&mut s, &ev_perm_by(uuid::Uuid::new_v4(), agent), now);
            apply(&mut s, &ev_tool_by(agent), now + LATE_TOOL_EVENT);
            assert_eq!(s.status, Working, "{agent:?}");
            assert_eq!(s.pending, None, "{agent:?}");
        }
    }

    /// 세션 hook의 도구 이벤트는 async라 늦게 올 수 있다(렉 개선 2026-12-09, DESIGN.md 4.4).
    /// 권한 요청 1초 안에 온 같은 에이전트의 도구 이벤트는 앞 도구의 늦은 이벤트로 보고 대기를 지우지 않는다.
    #[test]
    fn tool_events_right_after_permission_keep_pending() {
        let now = Timestamp::now();
        for agent in [None, Some("a")] {
            let id = uuid::Uuid::new_v4();
            let mut s = session();
            apply(&mut s, &ev_perm_by(id, agent), now);
            for e in [ev_tool_by(agent), ev_done_by(agent)] {
                apply(&mut s, &e, now + SignedDuration::from_millis(300));
                assert_eq!(s.status, NeedsPermission, "{agent:?} {e:?}");
                assert_eq!(pending_id(&s), Some(id), "{agent:?} {e:?}");
            }
            // 알림(Notification)이 와도 요청 시각은 그대로다.
            apply(
                &mut s,
                &SessionEvent::PermissionPrompt {
                    message: "needs permission".into(),
                    agent_id: agent.map(Into::into),
                },
                now + SignedDuration::from_millis(900),
            );
            apply(&mut s, &ev_done_by(agent), now + LATE_TOOL_EVENT);
            assert_eq!(s.pending, None, "{agent:?}");
        }
    }

    /// Stop 1초 안에 늦게 온 도구 이벤트는 다시 작업 중으로 돌리지 않는다. 그 뒤의 도구 이벤트는 진짜 일이다.
    #[test]
    fn late_tool_events_after_stop_stay_idle() {
        let now = Timestamp::now();
        let mut s = session();
        apply(&mut s, &ev_prompt(), now);
        apply(&mut s, &SessionEvent::Stopped { reply: None }, now);
        for e in [ev_tool_by(None), ev_done_by(None)] {
            apply(&mut s, &e, now + SignedDuration::from_millis(200));
            assert_eq!(s.status, Idle, "{e:?}");
            assert_eq!(s.current_activity, None, "{e:?}");
        }
        apply(&mut s, &ev_tool_by(None), now + LATE_TOOL_EVENT);
        assert_eq!(s.status, Working);
    }

    /// 지시 입력과 Stop은 누가 권한을 걸었든 대기를 정리한다(터미널에서 거절하면 PostToolUse가 없다).
    #[test]
    fn prompt_and_stop_clear_pending_of_any_agent() {
        let now = Timestamp::now();
        for agent in [None, Some("a")] {
            for e in [ev_prompt(), SessionEvent::Stopped { reply: None }] {
                let mut s = session();
                apply(&mut s, &ev_perm_by(uuid::Uuid::new_v4(), agent), now);
                apply(&mut s, &e, now);
                assert_eq!(s.pending, None, "{agent:?} {e:?}");
            }
        }
    }

    #[test]
    fn owned_sessions_never_go_stale() {
        let mut s = session();
        s.origin = Origin::Owned {
            tag: uuid::Uuid::new_v4(),
        };
        let t0 = s.updated_at;
        assert!(!refresh_stale(&mut s, t0 + SignedDuration::from_hours(5)));
    }

    #[test]
    fn owned_origin_serializes_with_tag() {
        let tag = uuid::Uuid::nil();
        let v = serde_json::to_value(Origin::Owned { tag }).unwrap();
        assert_eq!(
            v,
            serde_json::json!({"kind": "owned", "tag": tag.to_string()})
        );
        let v = serde_json::to_value(Origin::Observed).unwrap();
        assert_eq!(v, serde_json::json!({"kind": "observed"}));
    }

    #[test]
    fn ended_sessions_never_go_stale() {
        let mut s = session();
        let t0 = s.updated_at;
        apply(&mut s, &SessionEvent::Ended, t0);
        assert!(!refresh_stale(&mut s, t0 + SignedDuration::from_hours(5)));
        assert_eq!(s.origin, Origin::Observed);
    }

    /// `status_since`는 상태가 실제로 바뀔 때만 움직인다. 같은 상태 이벤트·다른 에이전트 도구 이벤트에는 그대로다.
    #[test]
    fn status_since_moves_only_on_status_change() {
        let t0 = Timestamp::now();
        let at = |secs: i64| t0 + SignedDuration::from_secs(secs);
        let mut s = Session::new("s1".into(), PathBuf::from("/w"), t0);
        assert_eq!(s.status_since, t0);

        apply(&mut s, &ev_prompt(), at(1));
        assert_eq!((s.status, s.status_since), (Working, at(1)));
        apply(&mut s, &ev_tool(), at(5));
        assert_eq!(s.status_since, at(1));

        let id = uuid::Uuid::new_v4();
        apply(&mut s, &ev_perm_by(id, None), at(10));
        assert_eq!((s.status, s.status_since), (NeedsPermission, at(10)));
        // 병렬 하위 에이전트 도구 이벤트: updated_at만 움직인다.
        apply(&mut s, &ev_tool_by(Some("b")), at(20));
        apply(&mut s, &ev_done_by(Some("b")), at(30));
        assert_eq!(s.updated_at, at(30));
        assert_eq!((s.status, s.status_since), (NeedsPermission, at(10)));
        // 같은 상태로 가는 알림도 그대로다.
        apply(&mut s, &ev_perm_prompt(), at(40));
        assert_eq!(s.status_since, at(10));

        apply(
            &mut s,
            &SessionEvent::PermissionAnswered { request_id: id },
            at(50),
        );
        assert_eq!((s.status, s.status_since), (Working, at(50)));
        apply(&mut s, &ev_input(), at(60));
        assert_eq!((s.status, s.status_since), (NeedsInput, at(60)));
        apply(&mut s, &ev_input(), at(70));
        assert_eq!(s.status_since, at(60));
    }

    #[test]
    fn status_since_is_serialized() {
        let s = session();
        let v = serde_json::to_value(&s).unwrap();
        assert!(v["status_since"].is_string());
    }
}
