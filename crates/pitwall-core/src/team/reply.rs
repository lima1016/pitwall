//! 답 올리기: 채널에서 시킨 일의 마지막 답을 채널에 올린다 (DESIGN.md 4.9 "답 올리기").

use std::time::{Duration, Instant};

/// 허브가 쓴 Enter의 `UserPromptSubmit`을 이만큼 기다린다. 넘으면 hook이 없는 명령(`/compact` 등)이었다고 본다.
const SUBMIT_WAIT: Duration = Duration::from_secs(5);

/// 답 본문 최대 바이트. 넘으면 잘라 `…`를 붙인다.
pub const REPLY_MAX_BYTES: usize = 8192;
const ELLIPSIS: char = '…';

/// `Stop`의 `last_assistant_message`를 채널에 올릴 본문으로 만든다. 줄바꿈은 `\n`으로 맞추고 `\n`·`\t` 밖의
/// 제어 문자는 뺀다. 공백뿐이면 `None`, 길면 글자 경계에서 잘라 `…`를 붙인다(`validate_text`를 늘 통과).
pub fn reply_text(raw: &str) -> Option<String> {
    let mut s: String = raw
        .replace("\r\n", "\n")
        .chars()
        .filter(|&c| !c.is_control() || c == '\n' || c == '\t')
        .collect();
    if s.trim().is_empty() {
        return None;
    }
    if s.len() > REPLY_MAX_BYTES {
        let mut cut = REPLY_MAX_BYTES - ELLIPSIS.len_utf8();
        while !s.is_char_boundary(cut) {
            cut -= 1;
        }
        s.truncate(cut);
        s.push(ELLIPSIS);
    }
    Some(s)
}

/// 팀원 하나의 "답 기다림". 허브가 넣은 팀 메시지로 시작된 차례만 켜고, 사용자가 터미널에서 직접 시킨
/// 차례(그 터미널에서 친 제출의 `UserPromptSubmit`)는 끈다.
#[derive(Default, Clone, Copy, Debug, PartialEq, Eq)]
pub(super) struct ReplyWait {
    pub(super) on: bool,
    /// 허브가 Enter를 쓴 때. 그 `UserPromptSubmit`을 아직 못 봤다.
    expect_submit: Option<Instant>,
    /// 허브가 Enter를 건너뛰어 붙여넣은 글이 입력 줄에 남아 있다.
    pasted: bool,
    /// 사용자가 터미널에서 제출한 글의 `UserPromptSubmit`을 아직 못 봤다.
    typed: bool,
}

impl ReplyWait {
    /// 허브가 붙여넣기 뒤 Enter를 썼다.
    pub(super) fn entered(&mut self) {
        self.on = true;
        self.expect_submit = Some(Instant::now());
        self.pasted = false;
        self.typed = false;
    }

    /// 허브가 Enter를 건너뛰었다.
    pub(super) fn paste_left(&mut self) {
        self.pasted = true;
    }

    /// 사용자가 입력 줄을 제출했다. 허브가 남긴 붙여넣기였으면 허브 Enter와 같다.
    pub(super) fn user_submit(&mut self) {
        if self.pasted {
            self.entered();
        } else {
            if self
                .expect_submit
                .is_some_and(|t| t.elapsed() > SUBMIT_WAIT)
            {
                self.expect_submit = None;
            }
            self.typed = true;
        }
    }

    /// 사용자가 제출 없이 입력 줄을 비웠다(Ctrl+C·Esc 두 번).
    pub(super) fn line_cleared(&mut self) {
        self.pasted = false;
    }

    /// `UserPromptSubmit`. 기다리던 제출이면 그것만 지우고, 사용자가 직접 시킨 일이면 끈다.
    /// 아무도 안 쳤으면(하위 에이전트 완료 메시지 등) 하던 일이 이어지는 것이라 그대로 둔다.
    pub(super) fn prompt_submitted(&mut self) {
        if self.expect_submit.is_some() {
            self.expect_submit = None;
        } else if self.typed {
            self.typed = false;
            self.on = false;
        }
    }

    /// `Stop`. 이번 답을 올릴지(켜져 있었는지) 돌려준다. 백그라운드 작업이 남아 있으면 다음 `Stop`도 기다린다.
    pub(super) fn stop(&mut self, background: usize) -> bool {
        let post = self.on;
        if post && background == 0 {
            self.on = false;
        }
        post
    }

    pub(super) fn off(&mut self) {
        *self = Self::default();
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reply_text_trims_crlf_and_controls() {
        assert_eq!(reply_text("a\r\nb\u{7}\tc").as_deref(), Some("a\nb\tc"));
    }

    #[test]
    fn reply_text_empty_or_blank_is_none() {
        assert_eq!(reply_text(""), None);
        assert_eq!(reply_text(" \n\t "), None);
    }

    #[test]
    fn reply_text_cuts_on_char_boundary_with_ellipsis() {
        let r = reply_text(&"가".repeat(5000)).unwrap(); // 15000바이트
        assert!(r.len() <= REPLY_MAX_BYTES);
        assert!(r.ends_with('…'));
        assert!(crate::team::validate_text(&r).is_ok());
    }

    #[test]
    fn wait_on_enter_and_matched_submit_keeps_on() {
        let mut w = ReplyWait::default();
        w.entered();
        w.prompt_submitted();
        assert!(w.on);
    }

    #[test]
    fn only_typed_submit_turns_off() {
        let mut w = ReplyWait::default();
        w.entered();
        w.prompt_submitted();
        w.prompt_submitted();
        assert!(w.on);
        w.user_submit();
        w.prompt_submitted();
        assert!(!w.on);
    }

    #[test]
    fn stop_with_background_keeps_on_then_next_stop_turns_off() {
        let mut w = ReplyWait::default();
        w.entered();
        w.prompt_submitted();
        assert!(w.stop(2));
        assert!(w.on);
        assert!(w.stop(0));
        assert!(!w.on);
        assert!(!w.stop(0));
    }

    #[test]
    fn pasted_line_submitted_by_user_arms() {
        let mut w = ReplyWait::default();
        w.paste_left();
        w.user_submit();
        assert!(w.on);
    }

    /// `/compact`처럼 hook을 내지 않는 명령을 채널에서 보낸 뒤 사용자가 직접 시킨 일.
    #[test]
    fn own_prompt_after_a_command_without_hook_turns_off() {
        let mut w = ReplyWait::default();
        w.entered();
        w.expect_submit = Instant::now().checked_sub(SUBMIT_WAIT * 2);
        w.user_submit();
        w.prompt_submitted();
        assert!(!w.on);
    }

    #[test]
    fn cleared_paste_then_user_submit_does_not_arm() {
        let mut w = ReplyWait::default();
        w.paste_left();
        w.line_cleared();
        w.user_submit();
        assert!(!w.on);
    }
}
