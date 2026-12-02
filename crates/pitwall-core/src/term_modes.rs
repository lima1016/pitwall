//! 터미널 출력에서 DEC 사설 모드 설정/해제만 훑는다 (DESIGN.md 4.5 "터미널 모드 복원").
//! 화면 내용은 해석하지 않는다. 링버퍼에서 밀려난 출력에 쓰고, attach 때 그 모드를 되살리는 시퀀스를 만든다.

use std::collections::BTreeMap;

/// 화면 버퍼를 바꾸는 모드. 다른 모드보다 먼저 되살린다 (버퍼를 바꾸면 그 버퍼 기준으로 그린다).
const BUFFER_MODES: [u16; 3] = [47, 1047, 1049];
/// 되살리지 않는 모드: 동기화 출력. 켠 채로 되살리면 끝 표시가 링버퍼 안에 없을 때 화면이 멈출 수 있다.
const SKIP_MODES: [u16; 1] = [2026];
/// 한 시퀀스의 매개변수 바이트 상한. 넘으면 시퀀스가 아닌 것으로 보고 버린다.
const MAX_PARAMS: usize = 64;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum State {
    Ground,
    Esc,
    /// `ESC [` 다음. `?`가 오면 사설 모드다.
    CsiStart,
    /// `ESC [ ?` 다음 매개변수.
    Private,
    /// 그 밖의 CSI. 끝 바이트까지 건너뛴다.
    OtherCsi,
}

/// 출력 바이트를 순서대로 받아 DEC 사설 모드 상태를 기억한다. 조각 경계에서 잘린 시퀀스도 이어 본다.
#[derive(Debug)]
pub struct ModeTracker {
    state: State,
    params: Vec<u8>,
    /// 모드 번호 → 켜짐. 한 번이라도 설정/해제된 모드만 있다.
    modes: BTreeMap<u16, bool>,
}

impl Default for ModeTracker {
    fn default() -> Self {
        ModeTracker {
            state: State::Ground,
            params: Vec::new(),
            modes: BTreeMap::new(),
        }
    }
}

impl ModeTracker {
    pub fn feed(&mut self, data: &[u8]) {
        for &b in data {
            self.step(b);
        }
    }

    fn step(&mut self, b: u8) {
        // ESC는 어느 상태에서든 새 시퀀스를 시작한다 (끝나지 않은 시퀀스는 버린다).
        if b == 0x1b {
            self.state = State::Esc;
            return;
        }
        let state = self.state;
        self.state = match state {
            State::Ground => State::Ground,
            State::Esc => match b {
                b'[' => State::CsiStart,
                b'c' => {
                    // RIS: 터미널 전체 초기화.
                    self.modes.clear();
                    State::Ground
                }
                _ => State::Ground,
            },
            State::CsiStart if b == b'?' => {
                self.params.clear();
                State::Private
            }
            State::CsiStart | State::OtherCsi => {
                if (0x40..=0x7e).contains(&b) {
                    State::Ground
                } else {
                    State::OtherCsi
                }
            }
            State::Private => match b {
                b'0'..=b'9' | b';' if self.params.len() < MAX_PARAMS => {
                    self.params.push(b);
                    State::Private
                }
                b'h' | b'l' => {
                    self.apply(b == b'h');
                    State::Ground
                }
                0x40..=0x7e => State::Ground,
                _ => State::OtherCsi,
            },
        };
    }

    fn apply(&mut self, on: bool) {
        for p in self.params.split(|&c| c == b';') {
            let mode = std::str::from_utf8(p)
                .ok()
                .and_then(|s| s.parse::<u16>().ok());
            if let Some(mode) = mode
                && !SKIP_MODES.contains(&mode)
            {
                self.modes.insert(mode, on);
            }
        }
    }

    /// 기억한 모드를 되살리는 시퀀스. 화면 버퍼 모드를 먼저, 나머지는 번호 순. 기억한 것이 없으면 빈 값.
    pub fn restore_sequence(&self) -> Vec<u8> {
        let buffer = self.modes.iter().filter(|(m, _)| BUFFER_MODES.contains(*m));
        let rest = self
            .modes
            .iter()
            .filter(|(m, _)| !BUFFER_MODES.contains(*m));
        let mut out = Vec::new();
        for (mode, on) in buffer.chain(rest) {
            let flag = if *on { 'h' } else { 'l' };
            out.extend_from_slice(format!("\x1b[?{mode}{flag}").as_bytes());
        }
        out
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn restore(data: &[u8]) -> String {
        let mut t = ModeTracker::default();
        t.feed(data);
        String::from_utf8(t.restore_sequence()).unwrap()
    }

    #[test]
    fn nothing_seen_restores_nothing() {
        assert_eq!(restore(b"plain text \x1b[31mred\x1b[0m"), "");
    }

    #[test]
    fn remembers_fullscreen_modes_buffer_first() {
        let s = restore(b"\x1b[?1000h\x1b[?1006h\x1b[?1049h\x1b[?25l hello");
        assert_eq!(s, "\x1b[?1049h\x1b[?25l\x1b[?1000h\x1b[?1006h");
    }

    #[test]
    fn several_modes_in_one_sequence_and_reset_later() {
        let s = restore(b"\x1b[?1000;1002;1006h\x1b[?1002l");
        assert_eq!(s, "\x1b[?1000h\x1b[?1002l\x1b[?1006h");
    }

    #[test]
    fn sequence_split_across_chunks() {
        let mut t = ModeTracker::default();
        let chunks: [&[u8]; 4] = [b"abc\x1b", b"[?10", b"49", b"h tail"];
        for chunk in chunks {
            t.feed(chunk);
        }
        assert_eq!(t.restore_sequence(), b"\x1b[?1049h");
    }

    #[test]
    fn ignores_non_private_csi_and_sync_output() {
        // 일반 CSI(`4h` 삽입 모드, 커서 이동)와 동기화 출력은 되살리지 않는다.
        assert_eq!(restore(b"\x1b[4h\x1b[10;20H\x1b[?2026h\x1b[?2026l"), "");
    }

    #[test]
    fn full_reset_forgets_modes() {
        assert_eq!(restore(b"\x1b[?1049h\x1bc\x1b[?2004h"), "\x1b[?2004h");
    }

    #[test]
    fn interrupted_sequence_is_dropped() {
        // 끝나지 않은 시퀀스 뒤에 새 ESC가 오면 앞 것은 버린다.
        assert_eq!(restore(b"\x1b[?1049\x1b[?1000h"), "\x1b[?1000h");
    }

    #[test]
    fn overlong_params_are_not_applied() {
        let mut data = b"\x1b[?".to_vec();
        data.resize(data.len() + MAX_PARAMS + 5, b'1');
        data.push(b'h');
        assert_eq!(restore(&data), "");
    }
}
