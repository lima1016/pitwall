//! Claude Code가 이벤트마다 실행하는 클라이언트(`hook`, `statusline`). 서버 exe(`pitwall.exe`)를 통째로
//! 띄우지 않게 작은 실행 파일 `pitwall-hook.exe`로 따로 빌드한다 (DESIGN.md 4.1). 서버 exe도 같은 코드를
//! `pitwall hook`·`pitwall statusline`으로 그대로 쓴다(사본을 못 만들 때의 예전 경로).

pub mod hook;
mod identity;
pub mod runtime;
pub mod statusline;

/// owned 세션 tag 헤더. 서버(`pitwall-cli/src/server`)와 같은 값이어야 한다.
pub const TAG_HEADER: &str = "x-pitwall-session-tag";
/// 세션 hook(`--session`)에서 왔다는 헤더와 값 (DESIGN.md 4.5 "세션 hook").
pub const SOURCE_HEADER: &str = "x-pitwall-hook-source";
pub const SOURCE_SESSION: &str = "session";
/// Codex hook에서 왔다는 헤더와 값, 그 명령 인자 (DESIGN.md 4.8).
pub const AGENT_HEADER: &str = "x-pitwall-agent";
pub const AGENT_CODEX: &str = "codex";
/// Codex hook 자신의 pid. Codex는 tag를 넘기지 않아 서버가 이 pid의 조상으로 세션을 찾는다 (DESIGN.md 4.8).
pub const PID_HEADER: &str = "x-pitwall-pid";
pub const AGENT_FLAG: &str = "--agent";

/// 빌드 표시(이 crate 소스 해시, `build.rs`). 서버는 옆의 `pitwall-hook.exe`에 같은 표시가 있을 때만
/// 그것을 hook 사본으로 쓴다: 개발 중 다시 빌드하지 않은 옛 hook exe를 쓰지 않게 (DESIGN.md 4.1).
pub const BUILD_MARKER: &str = concat!("pitwall-hook-build:", env!("PITWALL_HOOK_BUILD"), ";");

/// 실행 파일 인자(`hook <Event> [--session]`, `statusline`)대로 실행한다. 틀린 인자는 아무것도 하지 않는다:
/// Claude Code가 실행하는 명령은 exit 2를 내면 "막기"로 읽힌다 (DESIGN.md 4.2).
pub fn run_args(args: &[String]) {
    match parse(args) {
        Some(Command::Hook {
            event,
            session,
            codex,
        }) => hook::run(&event, session, codex),
        Some(Command::Statusline) => statusline::run(),
        // 실행 파일에 빌드 표시를 남긴다(링커가 지우지 않게 쓰는 곳).
        Some(Command::BuildId) => println!("{BUILD_MARKER}"),
        None => {}
    }
}

#[derive(Debug, PartialEq, Eq)]
enum Command {
    Hook {
        event: String,
        session: bool,
        codex: bool,
    },
    Statusline,
    BuildId,
}

fn parse(args: &[String]) -> Option<Command> {
    let (cmd, rest) = args.split_first()?;
    match cmd.as_str() {
        "statusline" if rest.is_empty() => Some(Command::Statusline),
        "--build-id" if rest.is_empty() => Some(Command::BuildId),
        "hook" => {
            let mut session = 0;
            let mut codex = 0;
            let mut positional = Vec::new();
            let mut it = rest.iter();
            while let Some(a) = it.next() {
                match a.as_str() {
                    "--session" => session += 1,
                    AGENT_FLAG => {
                        // 값은 `codex`만. 다른 값·값 없음이면 명령 전체를 무시한다.
                        if it.next().map(String::as_str) != Some(AGENT_CODEX) {
                            return None;
                        }
                        codex += 1;
                    }
                    _ => positional.push(a),
                }
            }
            let [event] = positional[..] else {
                return None;
            };
            let ok = !event.starts_with('-') && session <= 1 && codex <= 1;
            ok.then(|| Command::Hook {
                event: event.clone(),
                session: session == 1,
                codex: codex == 1,
            })
        }
        _ => None,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn p(args: &[&str]) -> Option<Command> {
        parse(&args.iter().map(|s| s.to_string()).collect::<Vec<_>>())
    }

    /// `pitwall` 서버 exe의 clap 인자와 같은 것만 받는다. 나머지는 조용히 무시.
    #[test]
    fn args_match_the_server_exe_commands() {
        let hook = |event: &str, session| {
            Some(Command::Hook {
                event: event.into(),
                session,
                codex: false,
            })
        };
        assert_eq!(p(&["hook", "Stop"]), hook("Stop", false));
        assert_eq!(p(&["hook", "Stop", "--session"]), hook("Stop", true));
        assert_eq!(p(&["hook", "--session", "Stop"]), hook("Stop", true));
        assert_eq!(p(&["statusline"]), Some(Command::Statusline));
        assert_eq!(p(&["--build-id"]), Some(Command::BuildId));
        for bad in [
            &[][..],
            &["hook"],
            &["hook", "Stop", "extra"],
            &["hook", "Stop", "--bogus"],
            &["hook", "--session"],
            &["hook", "Stop", "--session", "--session"],
            &["hook", "Stop", "--agent"],
            &["hook", "Stop", "--agent", "gemini"],
            &["hook", "Stop", "--agent", "codex", "--agent", "codex"],
            &["hook", "--agent", "codex"],
            &["statusline", "extra"],
            &["statusline", "--bogus"],
            &["serve"],
            &["--help"],
        ] {
            assert_eq!(p(bad), None, "{bad:?}");
        }
    }

    #[test]
    fn parse_accepts_agent_codex() {
        let want = Some(Command::Hook {
            event: "Stop".into(),
            session: false,
            codex: true,
        });
        assert_eq!(p(&["hook", "Stop", "--agent", "codex"]), want);
        assert_eq!(p(&["hook", "--agent", "codex", "Stop"]), want);
    }
}
