//! Windows ConPTY 시작 질의 처리와, 실제로 쓰인 ConPTY 기록 (DESIGN.md 4.5).
//!
//! ConPTY는 시작할 때 커서 위치를 묻는다(`ESC[6n`). 내장 ConPTY는 답이 올 때까지 프로세스를 멈춘다.
//! 서버가 답해야 클라이언트가 붙기 전에도 프로세스가 시작된다. 그 질의를 앱 터미널까지 보내면
//! 앱이 한 번 더 답해 세션 입력에 글자가 들어갈 수 있으므로 떼어 낸다.
//! Codex도 시작할 때 모드를 묻는다. 앱의 출력 묶음이 늦으면 응답이 첫 지시에 섞이므로 서버가 바로 답한다.

use std::borrow::Cow;

/// 출력 맨 앞에 오는 것으로 확인된 시작 질의.
/// 내장 ConPTY(kernel32)는 `ESC[6n`, 실행 파일 옆 `conpty.dll` 1.25는 `ESC[1t ESC[6n ESC[c`.
const KNOWN: &[&[u8]] = &[b"\x1b[6n", b"\x1b[1t\x1b[6n\x1b[c"];

const DSR: &[u8] = b"\x1b[6n";

/// 커서 위치 질의(`ESC[6n`)에 서버가 보내는 답.
pub(crate) const DSR_REPLY: &[u8] = b"\x1b[1;1R";

/// `seq` 안에서 `ESC[6n`이 끝나는 위치.
fn dsr_end(seq: &[u8]) -> Option<usize> {
    seq.windows(DSR.len())
        .position(|w| w == DSR)
        .map(|i| i + DSR.len())
}

/// PTY 출력 맨 앞의 시작 질의를 찾는다. 출력 읽기마다 [`StartupQueries::feed`]에 넣는다.
#[derive(Debug, Default)]
pub(crate) struct StartupQueries {
    /// 아직 시작 질의의 앞부분일 수 있어 잡아 둔 바이트.
    held: Vec<u8>,
    /// 맞추기를 끝냈다. 그 뒤 출력은 그대로 넘긴다.
    done: bool,
    /// 이미 답했으면 그 질의가 끝나는 위치(`held` 기준). 어긋나도 여기까지는 뗀다.
    answered: Option<usize>,
}

/// [`StartupQueries::feed`] 결과.
#[derive(Debug, PartialEq, Eq)]
pub(crate) struct Fed<'a> {
    /// 화면과 클라이언트로 넘길 출력. 아직 맞추는 중이면 비어 있다.
    pub out: Cow<'a, [u8]>,
    /// 해당 시작 질의에 지금 답해야 한다. 질의 종류별로 한 PTY에서 한 번만 true다.
    pub reply: bool,
}

impl StartupQueries {
    /// `active`가 false면 처음부터 맞추지 않는다 (Windows가 아닌 PTY).
    pub(crate) fn new(active: bool) -> Self {
        Self {
            done: !active,
            ..Self::default()
        }
    }

    pub(crate) fn feed<'a>(&mut self, chunk: &'a [u8]) -> Fed<'a> {
        if self.done {
            return Fed {
                out: Cow::Borrowed(chunk),
                reply: false,
            };
        }
        self.held.extend_from_slice(chunk);
        let mut reply = false;
        if let Some(seq) = KNOWN.iter().find(|s| self.held.starts_with(s)) {
            // 다 왔다: 떼고 나머지를 넘긴다.
            reply = self.answered.is_none();
            let rest = self.held.split_off(seq.len());
            return self.finish(rest, reply);
        }
        if let Some(seq) = KNOWN.iter().find(|s| s.starts_with(&self.held)) {
            // 아직 앞부분만 왔다. `ESC[6n`까지 왔으면 나머지를 기다리지 않고 답한다.
            if self.answered.is_none()
                && let Some(end) = dsr_end(seq).filter(|&end| self.held.len() >= end)
            {
                self.answered = Some(end);
                reply = true;
            }
            return Fed {
                out: Cow::Borrowed(&[]),
                reply,
            };
        }
        // 어긋났다: 시작 질의가 아니다. 이미 답한 질의까지만 떼고 나머지는 그대로.
        let rest = self.held.split_off(self.answered.unwrap_or(0));
        self.finish(rest, false)
    }

    /// 출력이 끝났다(EOF). 잡아 둔 바이트가 있으면 돌려준다 (이미 답한 질의는 뗀다).
    pub(crate) fn flush(&mut self) -> Vec<u8> {
        if self.done {
            return Vec::new();
        }
        self.done = true;
        let mut held = std::mem::take(&mut self.held);
        held.split_off(self.answered.unwrap_or(0).min(held.len()))
    }

    fn finish<'a>(&mut self, rest: Vec<u8>, reply: bool) -> Fed<'a> {
        self.done = true;
        self.held = Vec::new();
        Fed {
            out: Cow::Owned(rest),
            reply,
        }
    }
}

/// Codex가 묶음 붙여넣기를 켠 직후 보내는 두 질의. xterm2에서 2004는 켜져 있고 9001은 지원하지 않는다.
const PASTE_ON: &[u8] = b"\x1b[?2004h";
const FOCUS_OFF: &[u8] = b"\x1b[?1004l";
const FOCUS_ON: &[u8] = b"\x1b[?1004h";
const MODE_QUERIES: &[u8] = b"\x1b[?2004$p\x1b[?9001$p";
pub(crate) const MODE_REPLY: &[u8] = b"\x1b[?2004;1$y\x1b[?9001;0$y";

/// Windows Codex 시작 출력에서만 동작한다. 시작 안내가 먼저 올 수 있어 첫 8 KiB까지 찾는다.
#[derive(Default)]
pub(crate) struct CodexStartup {
    remaining: usize,
    paste: usize,
    held: Vec<u8>,
}

impl CodexStartup {
    pub(crate) fn new(active: bool) -> Self {
        Self {
            remaining: if active { 8192 } else { 0 },
            ..Self::default()
        }
    }

    pub(crate) fn feed<'a>(&mut self, chunk: &'a [u8]) -> Fed<'a> {
        if self.remaining == 0 {
            return Fed {
                out: Cow::Borrowed(chunk),
                reply: false,
            };
        }
        let mut out = Vec::with_capacity(chunk.len());
        let mut reply = false;
        for (i, &byte) in chunk.iter().enumerate() {
            self.remaining -= 1;
            if self.paste < PASTE_ON.len() {
                // 설정 자체는 앱에도 필요하다. ESC는 시퀀스 처음에만 나온다.
                out.push(byte);
                self.paste = if byte == PASTE_ON[self.paste] {
                    self.paste + 1
                } else {
                    usize::from(byte == 0x1b)
                };
            } else {
                self.held.push(byte);
                if self.held == MODE_QUERIES {
                    self.held.clear();
                    self.remaining = 0;
                    reply = true;
                } else if self.held == FOCUS_OFF || self.held == FOCUS_ON {
                    out.append(&mut self.held);
                } else if ![FOCUS_OFF, FOCUS_ON, MODE_QUERIES]
                    .iter()
                    .any(|seq| seq.starts_with(&self.held))
                {
                    self.remaining = 0;
                }
            }
            if self.remaining == 0 {
                out.append(&mut self.held);
                out.extend_from_slice(&chunk[i + 1..]);
                break;
            }
        }
        Fed {
            out: Cow::Owned(out),
            reply,
        }
    }

    pub(crate) fn flush(&mut self) -> Vec<u8> {
        std::mem::take(&mut self.held)
    }
}

/// 처음 PTY를 띄운 뒤 한 번: 실제로 쓰인 ConPTY를 로그에 남긴다 (DESIGN.md 4.5).
/// portable-pty는 실행 파일 옆 `conpty.dll`을 먼저 열고, 못 열면 내장(kernel32)을 쓴다.
#[cfg(windows)]
pub(crate) fn log_loaded_once() {
    static ONCE: std::sync::Once = std::sync::Once::new();
    ONCE.call_once(|| match sideloaded() {
        Some((path, version)) => tracing::info!(%path, %version, "conpty: conpty.dll"),
        None => tracing::info!("conpty: windows built-in"),
    });
}

/// 이 프로세스에 `conpty.dll`이 올라와 있으면 (경로, 파일 버전).
#[cfg(windows)]
fn sideloaded() -> Option<(String, String)> {
    use winsafe as w;
    let module = w::HINSTANCE::GetModuleHandle(Some("conpty.dll")).ok()?;
    let path = module.GetModuleFileName().ok()?;
    let version = w::HVERSIONINFO::GetFileVersionInfo(&path)
        .ok()
        .and_then(|info| info.version_info().ok().map(|v| v.dwFileVersion()))
        .map(|[a, b, c, d]| format!("{a}.{b}.{c}.{d}"))
        .unwrap_or_else(|| "unknown".into());
    Some((path, version))
}

#[cfg(test)]
mod tests {
    use super::*;

    const NEW: &[u8] = b"\x1b[1t\x1b[6n\x1b[c";

    fn codex(chunks: &[&[u8]], active: bool) -> (Vec<u8>, usize) {
        let mut modes = CodexStartup::new(active);
        let mut out = Vec::new();
        let mut replies = 0;
        for chunk in chunks {
            let fed = modes.feed(chunk);
            out.extend_from_slice(&fed.out);
            replies += usize::from(fed.reply);
        }
        out.extend(modes.flush());
        (out, replies)
    }

    #[test]
    fn codex_answers_only_the_first_pair_at_every_read_boundary() {
        for focus in [&b""[..], b"\x1b[?1004l\x1b[?1004h"] {
            let setup = [b"hello\x1b[?9001h".as_slice(), PASTE_ON, focus].concat();
            let stream = [setup.as_slice(), MODE_QUERIES, b"ready", MODE_QUERIES].concat();
            let expected = ([setup.as_slice(), b"ready", MODE_QUERIES].concat(), 1);
            for i in 0..=stream.len() {
                assert_eq!(
                    codex(&[&stream[..i], &stream[i..]], true),
                    expected,
                    "경계 {i}"
                );
            }
            assert_eq!(codex(&stream.chunks(1).collect::<Vec<_>>(), true), expected);
            assert_eq!(codex(&[&stream], false), (stream, 0));
        }
    }

    #[test]
    fn codex_leaves_other_and_incomplete_queries_untouched() {
        for stream in [
            MODE_QUERIES.to_vec(),
            [PASTE_ON, b"\x1b[?2004$p\x1b[?900"].concat(),
            [PASTE_ON, b"\x1b[?2004$p\x1b[?9002$p"].concat(),
            [PASTE_ON, b"\x1b[?2004l", MODE_QUERIES].concat(),
            [PASTE_ON, b"ready", PASTE_ON, MODE_QUERIES].concat(),
            [vec![b'x'; 8192].as_slice(), PASTE_ON, MODE_QUERIES].concat(),
        ] {
            assert_eq!(
                codex(&stream.chunks(1).collect::<Vec<_>>(), true),
                (stream, 0)
            );
        }
    }

    /// 조각들을 차례로 넣고 (넘긴 출력 전부, 답한 횟수, 처음 답한 조각 번호).
    fn run(chunks: &[&[u8]]) -> (Vec<u8>, usize, Option<usize>) {
        let mut q = StartupQueries::new(true);
        let mut out = Vec::new();
        let mut replies = 0;
        let mut first = None;
        for (i, c) in chunks.iter().enumerate() {
            let fed = q.feed(c);
            out.extend_from_slice(&fed.out);
            if fed.reply {
                replies += 1;
                first.get_or_insert(i);
            }
        }
        out.extend(q.flush());
        (out, replies, first)
    }

    #[test]
    fn built_in_query_is_answered_and_removed() {
        assert_eq!(run(&[b"\x1b[6nhello"]), (b"hello".to_vec(), 1, Some(0)));
        assert_eq!(
            run(&[b"\x1b[6n", b"hello"]),
            (b"hello".to_vec(), 1, Some(0))
        );
    }

    #[test]
    fn sideloaded_queries_are_answered_and_removed() {
        let mut one = NEW.to_vec();
        one.extend_from_slice(b"\x1b[?1004hhi");
        assert_eq!(run(&[&one]), (b"\x1b[?1004hhi".to_vec(), 1, Some(0)));
    }

    /// 여러 읽기로 나뉘어 와도 맞춘다. 한 바이트씩 와도 같다. 답은 한 번.
    #[test]
    fn queries_split_across_reads() {
        for seq in [&b"\x1b[6n"[..], NEW] {
            let mut stream = seq.to_vec();
            stream.extend_from_slice(b"hello");
            let bytes: Vec<&[u8]> = stream.chunks(1).collect();
            let (out, replies, _) = run(&bytes);
            assert_eq!(out, b"hello", "{seq:?}");
            assert_eq!(replies, 1, "{seq:?}");
        }
        assert_eq!(
            run(&[b"\x1b[1t", b"\x1b[6", b"n\x1b[", b"chello"]),
            (b"hello".to_vec(), 1, Some(2))
        );
    }

    /// `ESC[6n`까지 오면 뒤의 `ESC[c`를 기다리지 않고 답한다 (질의 사이에서 멈추는 ConPTY에 대비).
    #[test]
    fn reply_does_not_wait_for_the_rest() {
        let mut q = StartupQueries::new(true);
        assert!(!q.feed(b"\x1b[1t").reply);
        let fed = q.feed(b"\x1b[6n");
        assert!(fed.reply);
        assert!(fed.out.is_empty());
        let fed = q.feed(b"\x1b[cok");
        assert!(!fed.reply, "한 번만 답한다");
        assert_eq!(&*fed.out, b"ok");
    }

    /// 프로그램이 나중에 묻는 커서 위치는 그대로 넘긴다. 서버는 답하지 않는다.
    #[test]
    fn later_cursor_queries_are_kept() {
        assert_eq!(
            run(&[b"\x1b[6n", b"prompt", b"\x1b[6n"]),
            (b"prompt\x1b[6n".to_vec(), 1, Some(0))
        );
        assert_eq!(
            run(&[NEW, b"x\x1b[6n\x1b[1t\x1b[c"]),
            (b"x\x1b[6n\x1b[1t\x1b[c".to_vec(), 1, Some(0))
        );
    }

    /// 맨 앞이 확인된 시퀀스가 아니면 아무것도 떼지 않고 답하지 않는다.
    #[test]
    fn other_output_passes_untouched() {
        for chunks in [
            &[&b"hi\x1b[6n"[..]][..],
            &[b"\x1b[2J\x1b[6n"],
            &[b"\x1b[", b"1;31mred"],
            &[b"\x1b[1t", b"oops"],
            &[b"\x1b[6", b"x"],
        ] {
            let all: Vec<u8> = chunks.concat();
            assert_eq!(run(chunks), (all, 0, None), "{chunks:?}");
        }
    }

    /// 답한 뒤에 어긋나면 답한 질의까지만 떼고 나머지는 넘긴다 (앱이 같은 질의에 또 답하지 않게).
    #[test]
    fn mismatch_after_reply_keeps_the_rest() {
        assert_eq!(
            run(&[b"\x1b[1t\x1b[6n", b"zz"]),
            (b"zz".to_vec(), 1, Some(0))
        );
    }

    /// 앞부분만 오고 출력이 끝나면 잡아 둔 바이트를 돌려준다.
    #[test]
    fn flush_returns_held_bytes() {
        assert_eq!(run(&[b"\x1b[1t"]), (b"\x1b[1t".to_vec(), 0, None));
        assert_eq!(run(&[b"\x1b[1t\x1b[6n"]), (Vec::new(), 1, Some(0)));
    }

    #[test]
    fn inactive_passes_everything() {
        let mut q = StartupQueries::new(false);
        let fed = q.feed(b"\x1b[6nhi");
        assert_eq!((&*fed.out, fed.reply), (&b"\x1b[6nhi"[..], false));
    }
}
