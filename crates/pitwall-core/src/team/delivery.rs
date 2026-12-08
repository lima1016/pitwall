//! 받는 세션 상태와 입력 중 여부로 전달 방식을 정한다 (DESIGN.md 4.8).

use crate::session::state::Status;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Action {
    Deliver,
    Queue,
    Hold,
    Drop,
}

pub fn decide(status: Status, typing: bool) -> Action {
    match status {
        Status::Idle | Status::Starting if typing => Action::Queue,
        Status::Idle | Status::Starting => Action::Deliver,
        Status::Working => Action::Queue,
        Status::NeedsPermission | Status::NeedsInput => Action::Hold,
        Status::Ended | Status::Failed | Status::Stopped => Action::Drop,
    }
}

pub fn typing_after(prev: bool, data: &[u8]) -> bool {
    if data.is_empty() {
        return prev;
    }
    // 붙여넣기(bracketed paste)는 안에 줄 끝이 있어도 제출하지 않는다.
    if data.starts_with(b"\x1b[200~") {
        return true;
    }
    // 줄 끝·Ctrl+C·Esc 단독은 입력 줄을 비운다. 그 밖(ESC 시퀀스 포함)은 글자 입력.
    if data == b"\x1b" || data.iter().any(|&b| b == b'\r' || b == 0x03) {
        return false;
    }
    true
}

pub fn render_input(from_name: Option<&str>, text: &str) -> String {
    // 본문이 bracketed paste를 일찍 닫지 못하게 끝 표시를 지운다.
    let body = text.replace("\x1b[201~", "");
    match from_name {
        Some(n) => format!("\x1b[200~[팀 · {n}에게서] {body}\x1b[201~"),
        None => format!("\x1b[200~{body}\x1b[201~"),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn decide_table() {
        use Action::*;
        use Status::*;
        let table = [
            (Starting, false, Deliver),
            (Starting, true, Queue),
            (Idle, false, Deliver),
            (Idle, true, Queue),
            (Working, false, Queue),
            (Working, true, Queue),
            (NeedsPermission, false, Hold),
            (NeedsPermission, true, Hold),
            (NeedsInput, false, Hold),
            (NeedsInput, true, Hold),
            (Ended, false, Drop),
            (Ended, true, Drop),
            (Failed, false, Drop),
            (Failed, true, Drop),
            (Stopped, false, Drop),
            (Stopped, true, Drop),
        ];
        for (s, t, want) in table {
            assert_eq!(decide(s, t), want, "{s:?} typing={t}");
        }
    }

    #[test]
    fn typing_after_cases() {
        assert!(typing_after(false, b"ab"));
        assert!(!typing_after(true, b"\r"));
        assert!(!typing_after(true, b"x\r"));
        assert!(!typing_after(true, b"\x03"));
        assert!(!typing_after(true, b"\x1b"));
        assert!(typing_after(true, b"\x1b[A"));
        assert!(typing_after(true, b""));
        assert!(!typing_after(false, b""));
        // 붙여넣기는 안에 CR이 있어도 제출하지 않는다.
        assert!(typing_after(false, b"\x1b[200~a\rb\x1b[201~"));
    }

    #[test]
    fn render_input_wraps_and_strips_end_marker() {
        assert_eq!(
            render_input(Some("리뷰어"), "안녕 $HOME\n둘째 줄"),
            "\x1b[200~[팀 · 리뷰어에게서] 안녕 $HOME\n둘째 줄\x1b[201~"
        );
        assert_eq!(render_input(None, "hi"), "\x1b[200~hi\x1b[201~");
        assert_eq!(
            render_input(None, "a\x1b[201~b\x1b[201~\x1b[201~c"),
            "\x1b[200~abc\x1b[201~"
        );
    }
}
