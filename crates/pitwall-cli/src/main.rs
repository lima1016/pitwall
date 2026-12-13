//! `pitwall` 실행 파일. 인자가 없으면 서버를 띄운다.

mod client;
mod hook_exe;
use pitwall_core::agent::Agent;
use pitwall_hook::{hook, statusline};
mod init;
mod logfile;
mod procs;
mod progress;
mod release_files;
mod runtime;
mod server;
mod uninstall;
mod update;

use std::path::PathBuf;
use std::process::ExitCode;
use std::sync::Mutex;

use clap::{Parser, Subcommand};
use tracing_subscriber::EnvFilter;
use tracing_subscriber::prelude::*;

#[derive(Parser)]
#[command(name = "pitwall", version = pitwall_core::VERSION, about)]
struct Cli {
    #[command(subcommand)]
    command: Option<Command>,
}

#[derive(Subcommand)]
enum Command {
    /// Run the board server (default command)
    Serve {
        /// Port to listen on (default: `port` in config.toml, otherwise 7311)
        #[arg(long)]
        port: Option<u16>,
        /// Accepted for compatibility (the app passes it). The server no longer opens a browser
        #[arg(long, hide = true)]
        no_open: bool,
    },
    /// Install pitwall hooks into your Claude Code user settings
    Init {
        /// Apply without showing the diff first
        #[arg(long)]
        yes: bool,
        /// Remove only the hooks pitwall added
        #[arg(long)]
        uninstall: bool,
        /// Target settings.json (default: $CLAUDE_CONFIG_DIR/settings.json, else ~/.claude/settings.json)
        #[arg(long, value_name = "PATH")]
        settings: Option<PathBuf>,
    },
    /// Called by Claude Code hooks. You don't need to run this yourself
    #[command(hide = true)]
    Hook {
        /// Hook event name (e.g. Stop)
        event: String,
        /// Set by the per-session hooks pitwall passes with `claude --settings` (DESIGN.md 4.5)
        #[arg(long)]
        session: bool,
        /// Set by the Codex hooks pitwall installs (DESIGN.md 4.8). Only `codex`
        #[arg(long, value_parser = ["codex"])]
        agent: Option<String>,
    },
    /// Called by Claude Code as the status line of sessions pitwall starts. You don't need to run this yourself
    #[command(hide = true)]
    Statusline,
    /// Swap in an update the app has staged. Run by the app (DESIGN.md M6.8)
    #[command(hide = true, name = "update-apply")]
    UpdateApply {
        /// Install folder to replace with `<target>.update/new`
        #[arg(long, value_name = "DIR")]
        target: PathBuf,
        /// Version being installed (written to the result file)
        #[arg(long)]
        version: Option<String>,
        /// Language of the progress window (ko, en). Default: the app's language setting
        #[arg(long)]
        lang: Option<String>,
        /// Only finish a swap that was cut off (`moving`); never start a new one. Run by the server at start
        #[arg(long)]
        resume: bool,
    },
    /// Remove pitwall (Settings > Apps > pitwall > Uninstall runs this). DESIGN.md M6.10
    #[command(hide = true, name = "uninstall-app")]
    UninstallApp {
        /// Install folder to remove. Only the copy in %TEMP% accepts it
        #[arg(long, value_name = "DIR")]
        target: Option<PathBuf>,
    },
    // 실행 중인 서버에 붙는 명령 (sessions, spawn, wait, send, stop, tail). DESIGN.md 4.7
    #[command(flatten)]
    Client(client::Command),
}

/// 인자 읽기 결과.
enum Parsed {
    Run(Cli),
    /// Claude Code가 실행하는 명령의 인자가 틀렸다: 아무것도 출력하지 않고 exit 0.
    Quiet,
    /// clap 오류·도움말: clap이 출력하고 끝낸다(오류는 exit 2).
    Clap(clap::Error),
}

/// Claude Code가 실행하는 명령(`hook`, `statusline`, 사본 `pitwall-hook.exe`도 같은 실행 파일)은
/// 인자가 틀려도 exit 0으로 조용히 끝난다. hook의 exit 2는 `PreToolUse`·`UserPromptSubmit`을
/// 막는다(DESIGN.md 4.2). 그 밖의 명령은 clap 오류를 그대로 낸다.
fn parse_args(args: Vec<std::ffi::OsString>) -> Parsed {
    match Cli::try_parse_from(&args) {
        Ok(cli) => Parsed::Run(cli),
        Err(e) => {
            let called_by_claude = args
                .get(1)
                .and_then(|a| a.to_str())
                .is_some_and(|a| matches!(a, "hook" | "statusline"));
            if called_by_claude && e.use_stderr() {
                Parsed::Quiet
            } else {
                Parsed::Clap(e)
            }
        }
    }
}

fn main() -> ExitCode {
    let cli = match parse_args(std::env::args_os().collect()) {
        Parsed::Run(cli) => cli,
        Parsed::Quiet => return ExitCode::SUCCESS,
        Parsed::Clap(e) => e.exit(),
    };
    match cli.command.unwrap_or(Command::Serve {
        port: None,
        no_open: false,
    }) {
        // hook은 stdout을 Claude Code가 읽으므로 로그를 켜지 않고 항상 exit 0.
        // statusLine: hook처럼 로그 없이, 출력은 사용자 상태 줄의 것만, 항상 exit 0 (DESIGN.md 4.5).
        Command::Statusline => {
            statusline::run();
            ExitCode::SUCCESS
        }
        Command::Hook {
            event,
            session,
            agent,
        } => {
            hook::run(&event, session, agent.is_some());
            ExitCode::SUCCESS
        }
        Command::Init {
            yes,
            uninstall,
            settings,
        } => run_init(yes, uninstall, settings),
        Command::Serve { port, no_open: _ } => {
            // 설치본에서 업데이트가 끊겼으면 서버 대신 이어받기를 띄우고 끝난다(DESIGN.md M6.8).
            if update::resume_on_start() {
                return ExitCode::SUCCESS;
            }
            run_serve(port)
        }
        Command::UpdateApply {
            target,
            version,
            lang,
            resume,
        } => update::run(&target, version.as_deref(), lang.as_deref(), resume),
        Command::UninstallApp { target } => uninstall::run(target.as_deref()),
        Command::Client(command) => client::run(command),
    }
}

/// 서버 작업 스레드 수: 코어 수만큼이 아니라 2~4개(#199). 서버는 가볍고, 막히는 일은 `spawn_blocking`으로 보낸다.
fn server_worker_threads(cores: usize) -> usize {
    cores.clamp(2, 4)
}

fn run_serve(port: Option<u16>) -> ExitCode {
    init_server_logging();
    let cores = std::thread::available_parallelism().map_or(2, |n| n.get());
    let runtime = match tokio::runtime::Builder::new_multi_thread()
        .worker_threads(server_worker_threads(cores))
        .enable_all()
        .build()
    {
        Ok(rt) => rt,
        Err(e) => {
            eprintln!("pitwall: failed to start runtime: {e}");
            return ExitCode::FAILURE;
        }
    };
    let opts = server::ServeOptions {
        config_path: pitwall_core::project::Config::default_path(),
        port,
    };
    match runtime.block_on(server::serve(opts)) {
        Ok(()) => ExitCode::SUCCESS,
        Err(e) => {
            tracing::error!(
                "{}: {e:#}",
                server::stop::stop_line(server::stop::StopReason::Error)
            );
            eprintln!("pitwall: {e:#}");
            ExitCode::FAILURE
        }
    }
}

/// stderr와 로그 파일(DESIGN.md M6.7)에 쓴다. 파일을 열 수 없으면 stderr만.
/// 패닉도 같은 로그에 남긴다. 프롬프트·도구 입력은 로그에 넣지 않는다.
fn init_server_logging() {
    let filter = EnvFilter::try_from_default_env().unwrap_or_else(|_| "info".into());
    let path = logfile::default_path();
    let file = logfile::RotatingFile::open(path.clone(), logfile::MAX_BYTES);
    let file_layer = file.ok().map(|f| {
        tracing_subscriber::fmt::layer()
            .with_ansi(false)
            .with_writer(Mutex::new(f))
    });
    let opened = file_layer.is_some();
    tracing_subscriber::registry()
        .with(filter)
        .with(tracing_subscriber::fmt::layer())
        .with(file_layer)
        .init();
    if !opened {
        tracing::warn!(
            path = %path.display(),
            "could not open the log file; logging to stderr only"
        );
    }
    std::panic::set_hook(Box::new(|info| {
        // 패닉 메시지에는 입력 원문이 섞일 수 있어 소스 위치만 남긴다.
        if let Some(loc) = info.location() {
            tracing::error!(site = %panic_site(loc.file(), loc.line()), "panic");
        } else {
            tracing::error!("panic");
        }
    }));
}

fn panic_site(file: &str, line: u32) -> String {
    let name = file.rsplit(['/', '\\']).next().unwrap_or("?");
    format!("{name}:{line}")
}

fn run_init(yes: bool, uninstall: bool, settings: Option<PathBuf>) -> ExitCode {
    // `--settings`로 파일을 골랐으면 그 파일만. 아니면 Codex가 있을 때 Codex hook도 (DESIGN.md 4.1).
    let with_codex = settings.is_none();
    let Some(settings) = settings.or_else(pitwall_core::paths::claude_user_settings) else {
        eprintln!("pitwall: could not find your home directory. Use --settings <PATH>.");
        return ExitCode::FAILURE;
    };
    let exe = match std::env::current_exe() {
        // 서버와 같은 hook 사본을 쓴다.
        Ok(p) => hook_exe::for_hooks(
            pitwall_core::paths::normalize(&p),
            &pitwall_core::paths::pitwall_home(),
        ),
        Err(e) => {
            eprintln!("pitwall: could not find the pitwall executable path: {e}");
            return ExitCode::FAILURE;
        }
    };
    let mut targets = vec![(settings, Agent::Claude)];
    if with_codex && let Some(codex) = init::codex_hooks_target(pitwall_core::paths::codex_home()) {
        targets.push((codex, Agent::Codex));
    }
    let stdin = std::io::stdin();
    let mut stdout = std::io::stdout();
    for (settings, agent) in targets {
        let opts = init::Options {
            settings,
            exe: exe.clone(),
            yes,
            uninstall,
            agent,
        };
        if let Err(e) = init::run(&opts, &mut stdout, &mut stdin.lock()) {
            eprintln!("pitwall: {e}");
            return ExitCode::FAILURE;
        }
        if agent == Agent::Codex && !uninstall {
            println!(
                "Codex runs new hooks only after you approve them: open Codex and run /hooks."
            );
        }
    }
    ExitCode::SUCCESS
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn panic_log_uses_only_the_source_basename_and_line() {
        assert_eq!(panic_site("private/path/server.rs", 42), "server.rs:42");
    }

    #[test]
    fn server_uses_two_to_four_worker_threads() {
        assert_eq!(server_worker_threads(1), 2);
        assert_eq!(server_worker_threads(3), 3);
        assert_eq!(server_worker_threads(28), 4);
    }

    fn parse(args: &[&str]) -> Parsed {
        parse_args(args.iter().map(Into::into).collect())
    }

    /// hook·statusline은 인자가 틀려도 exit 2(Claude Code에서 "막기")를 내지 않는다.
    #[test]
    fn hook_and_statusline_parse_errors_are_quiet() {
        for args in [
            &["pitwall", "hook"][..],
            &["pitwall", "hook", "Stop", "--bogus"],
            &["pitwall", "hook", "Stop", "extra"],
            &["pitwall", "statusline", "extra"],
            &["pitwall", "statusline", "--bogus"],
            &["pitwall", "hook", "Stop", "--agent", "gemini"],
            &["pitwall", "hook", "Stop", "--agent"],
        ] {
            assert!(matches!(parse(args), Parsed::Quiet), "{args:?}");
        }
        assert!(matches!(
            parse(&["pitwall", "hook", "Stop", "--session"]),
            Parsed::Run(Cli {
                command: Some(Command::Hook { session: true, .. })
            })
        ));
        assert!(matches!(
            parse(&["pitwall", "hook", "Stop", "--agent", "codex"]),
            Parsed::Run(Cli {
                command: Some(Command::Hook {
                    session: false,
                    agent: Some(_),
                    ..
                })
            })
        ));
        assert!(matches!(
            parse(&["pitwall", "statusline"]),
            Parsed::Run(Cli {
                command: Some(Command::Statusline)
            })
        ));
    }

    #[test]
    fn other_parse_errors_stay_clap_errors() {
        for args in [
            &["pitwall", "bogus"][..],
            &["pitwall", "serve", "--port", "x"],
        ] {
            match parse(args) {
                Parsed::Clap(e) => assert!(e.use_stderr(), "{args:?}"),
                _ => panic!("{args:?}"),
            }
        }
        // 도움말은 오류가 아니다(exit 0).
        assert!(matches!(parse(&["pitwall", "--help"]), Parsed::Clap(e) if !e.use_stderr()));
    }
}
