//! 서버가 그려 두는 터미널 화면 (DESIGN.md 4.5 "출력").
//! 출력 원본 대신 화면을 해석해 두고(`vt100`), 화면 위로 밀려난 줄만 서식 텍스트로 [`HISTORY_BYTES`]까지 남긴다.
//! attach 때 [`TermScreen::snapshot`]을 보내 다시 붙은 터미널이 지난 줄과 지금 화면을 그대로 그린다.
//! 출력 원본은 대부분 다시 그리기(스피너, 입력칸)라 그대로 보관하면 대화가 몇 화면만 남는다.

use std::collections::VecDeque;
use std::fmt::Write as _;
use std::num::NonZeroU16;

use vt100::capture::{BasicFormattedCaptureRange, BasicFormattedCaptureState, RowContents};

use crate::term_modes::ModeTracker;

/// 세션마다 남기는 밀려난 줄의 바이트 상한. 넘으면 오래된 줄부터 버린다.
pub const HISTORY_BYTES: usize = 1024 * 1024;

/// 대체 화면으로 들어가는 시퀀스.
const ALT_SCREEN_ON: &str = "\x1b[?1049h";
/// SGR 초기화.
const RESET_ATTRS: &str = "\x1b[m";

/// 밀려난 줄. 줄마다 혼자 그릴 수 있는 서식 텍스트다.
#[derive(Debug)]
struct History {
    rows: VecDeque<Box<str>>,
    bytes: usize,
    cap: usize,
    /// 제목으로 새로 받은 컨텍스트 사용률(%). [`TermScreen::take_context`]가 꺼낸다.
    context: Option<u8>,
}

impl History {
    fn push(&mut self, row: String) {
        self.bytes += row.len();
        self.rows.push_back(row.into_boxed_str());
        while self.bytes > self.cap {
            let Some(old) = self.rows.pop_front() else {
                break;
            };
            self.bytes -= old.len();
        }
    }

    fn clear(&mut self) {
        self.rows.clear();
        self.bytes = 0;
    }
}

impl vt100::Callbacks for History {
    fn on_scroll(&mut self, row: RowContents<'_>, alternate_screen: bool) {
        // 대체 화면(전체 화면 앱)은 스크롤백을 만들지 않는다.
        if !alternate_screen {
            self.push(format_row(&row));
        }
    }

    fn set_window_title(&mut self, _: &mut vt100::Screen, title: &[u8]) {
        if let Some(percent) = context_in_title(title) {
            self.context = Some(percent);
        }
    }
}

/// Codex가 `tui.terminal_title=["context-used"]`일 때 보내는 제목 `Context N% used`의 N (DESIGN.md 4.8).
fn context_in_title(title: &[u8]) -> Option<u8> {
    let n = title.strip_prefix(b"Context ")?.strip_suffix(b"% used")?;
    let n = std::str::from_utf8(n).ok()?.parse::<u8>().ok()?;
    (n <= 100).then_some(n)
}

/// 줄 하나를 기본 속성에서 시작해 속성을 되돌리고 끝나는 서식 텍스트로 만든다. 앞 줄을 버려도 남은 줄의 색이
/// 바뀌지 않는다. 자동 줄바꿈으로 다음 줄에 이어지는 줄이 아니면 `\r\n`으로 끝난다.
fn format_row(row: &RowContents<'_>) -> String {
    let mut out = String::new();
    let mut state = BasicFormattedCaptureState::new();
    // String에 쓰기는 실패하지 않는다.
    let _ = row.write_formatted_basic(&mut out, &mut state);
    if out.contains('\x1b') {
        out.push_str(RESET_ATTRS);
    }
    if ends_line(row, state) {
        out.push_str("\r\n");
    }
    out
}

/// 줄이 여기서 끝나는지(다음 줄로 이어지지 않는지). `vt100`은 이어지지 않는 줄 뒤에 오는 줄을 `\n`부터 쓰므로,
/// 같은 줄을 한 번 더 써서 첫 글자만 본다.
fn ends_line(row: &RowContents<'_>, mut state: BasicFormattedCaptureState) -> bool {
    struct First(Option<char>);
    impl std::fmt::Write for First {
        fn write_str(&mut self, s: &str) -> std::fmt::Result {
            match s.chars().next() {
                Some(c) => {
                    self.0 = Some(c);
                    // 첫 글자만 보면 된다. 나머지는 쓰지 않는다.
                    Err(std::fmt::Error)
                }
                None => Ok(()),
            }
        }
    }
    let mut first = First(None);
    let _ = row.write_formatted_basic(&mut first, &mut state);
    first.0 == Some('\n')
}

/// 보통 화면에 보이는 줄들을 남긴 줄 하나(혼자 그릴 수 있는 서식 텍스트)로. 대체 화면이거나 비었으면 None.
/// 줄 사이에 이어지는 속성이 있을 수 있어 나누지 않고 한 덩어리로 남긴다.
fn visible_as_history(screen: &vt100::Screen) -> Option<String> {
    if screen.alternate_screen() {
        return None;
    }
    let mut visible = String::new();
    let _ =
        screen.write_contents_formatted_basic(&mut visible, BasicFormattedCaptureRange::Visible);
    let visible = visible.trim_end_matches(['\n', ' ']);
    if visible.is_empty() {
        return None;
    }
    let mut row = visible.replace('\n', "\r\n");
    row.push_str(RESET_ATTRS);
    row.push_str("\r\n");
    Some(row)
}

fn non_zero(n: u16) -> NonZeroU16 {
    NonZeroU16::new(n).unwrap_or(NonZeroU16::MIN)
}

/// 한 PTY의 화면. 출력을 [`feed`](Self::feed)로 받고 [`snapshot`](Self::snapshot)으로 다시 그릴 바이트를 만든다.
pub struct TermScreen {
    parser: vt100::Parser<History>,
    /// `vt100`이 따로 기억하지 않는 DEC 사설 모드(포커스 보고 등)와 스크롤백 지우기를 본다.
    modes: ModeTracker,
    /// 테스트용: 다음 `feed`에서 해석기 패닉을 흉내 낸다.
    #[cfg(test)]
    panic_next: bool,
}

impl TermScreen {
    pub fn new(cols: u16, rows: u16) -> Self {
        TermScreen::with_history(cols, rows, HISTORY_BYTES)
    }

    /// 밀려난 줄을 `history_bytes`까지만 남기는 화면.
    pub fn with_history(cols: u16, rows: u16, history_bytes: usize) -> Self {
        let history = History {
            rows: VecDeque::new(),
            bytes: 0,
            cap: history_bytes,
            context: None,
        };
        // 스크롤백 0: 밀려나는 줄은 해석기 대신 History가 서식 텍스트로 받는다.
        let parser = vt100::Parser::new_with_callbacks(non_zero(rows), non_zero(cols), 0, history);
        TermScreen {
            parser,
            modes: ModeTracker::default(),
            #[cfg(test)]
            panic_next: false,
        }
    }

    /// 출력을 그린다. 해석기(`vt100`)가 패닉하면 화면을 새 해석기로 다시 시작한다.
    /// 패닉이 출력 펌프 스레드를 죽이면 ConPTY 파이프가 차서 claude가 멈춘다. 원본 출력은 펌프가 그대로 넘긴다.
    pub fn feed(&mut self, data: &[u8]) {
        let fed = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| self.feed_inner(data)));
        if fed.is_err() {
            self.restart();
        }
    }

    /// 해석기를 새로 만든다. 크기와 남긴 줄(서식 텍스트, 해석기 상태와 무관)은 그대로 둔다.
    fn restart(&mut self) {
        let (cols, rows) = self.size();
        self.restart_at(cols, rows);
    }

    fn restart_at(&mut self, cols: u16, rows: u16) {
        // 지금 화면에 보이던 줄도 남긴 줄로 옮긴다(지난 대화를 올려 볼 수 있게). 해석기 상태가 깨져 이것도
        // 패닉하면 화면은 버린다.
        let parser = &self.parser;
        let visible = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
            visible_as_history(parser.screen())
        }))
        .ok()
        .flatten();
        if let Some(row) = visible {
            self.parser.callbacks_mut().push(row);
        }
        let old = self.parser.callbacks_mut();
        let history = History {
            rows: std::mem::take(&mut old.rows),
            bytes: std::mem::take(&mut old.bytes),
            cap: old.cap,
            context: old.context,
        };
        self.parser = vt100::Parser::new_with_callbacks(non_zero(rows), non_zero(cols), 0, history);
        self.modes = ModeTracker::default();
    }

    fn feed_inner(&mut self, mut data: &[u8]) {
        #[cfg(test)]
        if std::mem::take(&mut self.panic_next) {
            panic!("test: parser panic");
        }
        // 스크롤백 지우기를 만나면 거기까지 그리고 남긴 줄을 비운다.
        while let Some(end) = self.modes.feed_until_erase_scrollback(data) {
            self.parser.process(&data[..end]);
            self.parser.callbacks_mut().clear();
            data = &data[end..];
        }
        self.parser.process(data);
    }

    /// 지난번에 꺼낸 뒤 제목으로 새로 온 컨텍스트 사용률(%).
    pub fn take_context(&mut self) -> Option<u8> {
        self.parser.callbacks_mut().context.take()
    }

    /// 크기를 바꾼다. 줄어들어 화면 위로 밀려난 줄은 남긴 줄에 들어간다.
    /// 해석기가 패닉하면 새 크기로 다시 시작한다 ([`feed`](Self::feed)와 같은 까닭).
    pub fn resize(&mut self, cols: u16, rows: u16) {
        let parser = &mut self.parser;
        let done = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
            parser.set_size(non_zero(rows), non_zero(cols));
        }));
        if done.is_err() {
            self.restart_at(cols, rows);
        }
    }

    /// 지금 크기 (cols, rows).
    pub fn size(&self) -> (u16, u16) {
        let (rows, cols) = self.parser.screen().size();
        (cols.get(), rows.get())
    }

    /// 남긴 줄의 바이트 합.
    pub fn history_bytes(&self) -> usize {
        self.parser.callbacks().bytes
    }

    /// 새 터미널(같은 크기)에 그리면 지금과 같아지는 바이트: 남긴 줄 → 지금 화면 → 커서·속성 → 모드.
    /// 대체 화면이면 남긴 줄 뒤에 대체 화면으로 들어가 그 화면을 그린다(그 아래 보통 화면은 보내지 않는다).
    pub fn snapshot(&self) -> Vec<u8> {
        let screen = self.parser.screen();
        let history = self.parser.callbacks();
        let mut out = String::with_capacity(history.bytes + 16 * 1024);
        for row in &history.rows {
            out.push_str(row);
        }
        if screen.alternate_screen() {
            out.push_str(ALT_SCREEN_ON);
            out.push_str(&screen.contents_formatted());
        } else {
            // 남긴 줄에 이어 그려야 남긴 줄이 터미널 스크롤백으로 올라간다(화면 지우기·커서 이동을 쓰지 않는다).
            let mut visible = String::new();
            let _ = screen
                .write_contents_formatted_basic(&mut visible, BasicFormattedCaptureRange::Visible);
            let _ = write!(out, "{}", visible.replace('\n', "\r\n"));
            out.push_str(&screen.cursor_state_formatted());
        }
        out.push_str(&screen.attributes_formatted());
        let mut bytes = out.into_bytes();
        bytes.extend(self.modes.restore_sequence_except_buffers());
        bytes.extend(screen.input_mode_formatted().into_bytes());
        bytes
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// 스냅샷을 같은 크기의 새 터미널(스크롤백 넉넉히)에 그린다.
    fn replay(s: &TermScreen) -> vt100::Parser {
        let (cols, rows) = s.size();
        let mut p = vt100::Parser::new(non_zero(rows), non_zero(cols), 100_000);
        p.process(&s.snapshot());
        p
    }

    /// 스크롤백 + 화면의 글자만, 줄마다 (끝 공백 뺌). 이어진 줄은 한 줄이다.
    fn lines(p: &vt100::Parser) -> Vec<String> {
        let mut text = String::new();
        let mut state = BasicFormattedCaptureState::new();
        p.screen()
            .write_contents_formatted_basic(&mut text, BasicFormattedCaptureRange::Full(&mut state))
            .unwrap();
        strip_sgr(&text)
            .split('\n')
            .map(|l| l.trim_end().to_owned())
            .collect()
    }

    fn strip_sgr(s: &str) -> String {
        let mut out = String::new();
        let mut in_seq = false;
        for c in s.chars() {
            match (in_seq, c) {
                (false, '\x1b') => in_seq = true,
                (false, c) => out.push(c),
                (true, 'm') => in_seq = false,
                (true, _) => {}
            }
        }
        out
    }

    #[test]
    fn context_comes_from_the_codex_title() {
        let mut s = TermScreen::new(80, 24);
        s.feed(b"hello \x1b]0;C:\\node.exe\x07");
        assert_eq!(s.take_context(), None);
        // 조각이 나뉘어 와도, OSC 0·2 어느 쪽이어도, 끝이 BEL·ST 어느 쪽이어도 읽는다.
        s.feed(b"\x1b]0;Context 4");
        assert_eq!(s.take_context(), None);
        s.feed(b"2% used\x07");
        assert_eq!(s.take_context(), Some(42));
        assert_eq!(s.take_context(), None, "한 번만 꺼낸다");
        s.feed(b"\x1b]2;Context 7% used\x1b\\");
        assert_eq!(s.take_context(), Some(7));
    }

    #[test]
    fn other_titles_are_not_context() {
        for t in [
            "",
            "Context",
            "Context 12% left",
            "Context 101% used",
            "Context -1% used",
            "app | Context 5% used",
            "Context % used",
        ] {
            assert_eq!(context_in_title(t.as_bytes()), None, "{t:?}");
        }
        assert_eq!(context_in_title(b"Context 0% used"), Some(0));
        assert_eq!(context_in_title(b"Context 100% used"), Some(100));
    }

    fn numbered(n: usize) -> Vec<u8> {
        (0..n)
            .map(|i| format!("line {i}\r\n"))
            .collect::<String>()
            .into_bytes()
    }

    #[test]
    fn keeps_lines_scrolled_off_the_screen() {
        let mut s = TermScreen::new(20, 5);
        s.feed(&numbered(100));
        let got = lines(&replay(&s));
        let want: Vec<String> = (0..100).map(|i| format!("line {i}")).collect();
        assert_eq!(&got[..100], &want[..]);
    }

    #[test]
    fn redraws_on_one_line_do_not_fill_history() {
        // 스피너처럼 같은 줄을 계속 다시 그리는 출력은 남긴 줄을 늘리지 않는다.
        let mut s = TermScreen::new(40, 5);
        s.feed(b"done\r\n");
        for i in 0..10_000 {
            s.feed(format!("\r\x1b[2Kthinking {i}").as_bytes());
        }
        assert_eq!(s.history_bytes(), 0);
        let got = lines(&replay(&s));
        assert_eq!(got[0], "done");
        assert_eq!(got[1], "thinking 9999");
    }

    #[test]
    fn history_is_capped_by_bytes_oldest_first() {
        let mut s = TermScreen::with_history(20, 5, 200);
        s.feed(&numbered(100));
        assert!(s.history_bytes() <= 200, "{}", s.history_bytes());
        let got = lines(&replay(&s));
        assert!(!got.contains(&"line 0".to_owned()));
        assert!(got.contains(&"line 94".to_owned()));
        assert!(got.contains(&"line 99".to_owned()));
    }

    #[test]
    fn erase_scrollback_clears_history_even_split_across_chunks() {
        let mut s = TermScreen::new(20, 5);
        s.feed(&numbered(50));
        assert!(s.history_bytes() > 0);
        s.feed(b"\x1b[2J\x1b[H\x1b[");
        s.feed(b"3J");
        assert_eq!(s.history_bytes(), 0);
        s.feed(b"after\r\n");
        let got = lines(&replay(&s));
        assert!(!got.iter().any(|l| l == "line 0"));
        assert!(got.contains(&"after".to_owned()));
    }

    #[test]
    fn alternate_screen_is_not_history_and_snapshot_reenters_it() {
        let mut s = TermScreen::new(20, 5);
        s.feed(&numbered(10));
        let before = s.history_bytes();
        s.feed(b"\x1b[?1049h");
        for i in 0..20 {
            s.feed(format!("alt {i}\r\n").as_bytes());
        }
        assert_eq!(s.history_bytes(), before, "대체 화면 줄은 남기지 않는다");
        let snap = String::from_utf8(s.snapshot()).unwrap();
        assert_eq!(snap.matches(ALT_SCREEN_ON).count(), 1);
        let p = replay(&s);
        assert!(p.screen().alternate_screen());
        assert!(p.screen().contents().contains("alt 19"));
        assert_eq!(p.screen().contents(), s.parser.screen().contents());
    }

    #[test]
    fn wrapped_line_stays_one_line() {
        let mut s = TermScreen::new(10, 3);
        s.feed(b"abcdefghijKLMNO\r\n");
        s.feed(&numbered(5));
        let got = lines(&replay(&s));
        assert_eq!(got[0], "abcdefghijKLMNO");
        assert_eq!(got[1], "line 0");
    }

    #[test]
    fn wide_hangul_is_kept_two_cells_wide() {
        let mut s = TermScreen::new(20, 3);
        s.feed("한글 테스트\r\n".as_bytes());
        s.feed(&numbered(5));
        s.feed("가나".as_bytes());
        let p = replay(&s);
        let got = lines(&p);
        assert_eq!(got[0], "한글 테스트");
        assert_eq!(p.screen().cursor_position(), (2, 4), "한글 두 글자 = 4칸");
        assert_eq!(
            p.screen().cursor_position(),
            s.parser.screen().cursor_position()
        );
    }

    #[test]
    fn snapshot_restores_screen_cursor_colors_and_modes() {
        let mut s = TermScreen::new(30, 6);
        s.feed(b"\x1b[?2004h\x1b[?1004h");
        s.feed(&numbered(20));
        s.feed(b"\x1b[32mgreen\x1b[0m tail\x1b[3;5H\x1b[1m");
        let p = replay(&s);
        assert_eq!(p.screen().contents(), s.parser.screen().contents());
        assert_eq!(p.screen().cursor_position(), (2, 4));
        assert!(p.screen().bracketed_paste());
        assert!(p.screen().bold(), "지금 SGR(굵게)도 되살린다");
        let snap = String::from_utf8(s.snapshot()).unwrap();
        assert!(
            snap.contains("\x1b[?1004h"),
            "vt100이 모르는 모드도 되살린다"
        );
    }

    #[test]
    fn colors_survive_when_earlier_rows_are_dropped() {
        // 줄마다 혼자 그릴 수 있어야 한다: 앞 줄(색을 켠 줄)을 버려도 다음 줄은 같은 색이다.
        let mut s = TermScreen::with_history(20, 3, 30);
        s.feed(b"\x1b[31mred one\r\nred two\x1b[0m\r\n");
        s.feed(b"a\r\nb\r\nc\r\n");
        let p = replay(&s);
        let got = lines(&p);
        assert!(!got.contains(&"red one".to_owned()));
        let row = got
            .iter()
            .position(|l| l == "red two")
            .expect("red two 남음");
        // 스크롤백까지 올려 그 줄의 첫 칸 색을 본다.
        let mut p = p;
        p.screen_mut().set_scrollback(usize::MAX);
        let cell = p.screen().cell(u16::try_from(row).unwrap(), 0).unwrap();
        assert_eq!(cell.fgcolor(), vt100::Color::Idx(1));
    }

    /// 해석기가 패닉해도 출력 펌프는 죽지 않는다(죽으면 ConPTY 파이프가 차서 claude가 멈춘다).
    /// 화면은 새 해석기로 다시 시작하고, 남긴 줄과 크기는 그대로다.
    #[test]
    fn parser_panic_resets_the_screen_and_keeps_history() {
        let mut s = TermScreen::new(20, 5);
        s.feed(&numbered(30));
        let kept = s.history_bytes();
        assert!(kept > 0);
        s.panic_next = true;
        s.feed(b"boom");
        assert_eq!(s.size(), (20, 5));
        assert!(
            s.history_bytes() > kept,
            "남긴 줄은 그대로 두고 보이던 줄을 더한다"
        );
        s.feed(b"after\r\n");
        let got = lines(&replay(&s));
        assert!(got.contains(&"line 0".to_owned()));
        // 패닉 때 화면에 있던 줄도 남긴 줄로 옮긴다 (지난 대화를 올려 볼 수 있어야 한다).
        for visible in ["line 26", "line 27", "line 28", "line 29"] {
            assert!(got.contains(&visible.to_owned()), "{visible}: {got:?}");
        }
        assert!(got.contains(&"after".to_owned()));
    }

    #[test]
    fn shrinking_rows_pushes_top_rows_into_history() {
        let mut s = TermScreen::new(20, 5);
        s.feed(b"one\r\ntwo\r\nthree\r\nfour\r\nfive");
        s.resize(20, 2);
        assert_eq!(s.size(), (20, 2));
        let got = lines(&replay(&s));
        assert_eq!(&got[..5], ["one", "two", "three", "four", "five"]);
    }
}
