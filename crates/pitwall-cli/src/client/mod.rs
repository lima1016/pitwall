//! 실행 중인 서버에 붙는 CLI 명령 (DESIGN.md 4.7): sessions, spawn, wait, send, stop, tail.
//! 서버의 클라이언트일 뿐이다. 기존 REST와 WebSocket만 쓰고, 토큰은 출력하지 않는다.
//! 권한 요청에 답하는 명령은 일부러 없다.

mod commands;
mod format;
mod http;
mod mcp;
mod track;
mod ws;

#[cfg(test)]
mod tests;

use std::io::Write;
use std::path::PathBuf;
use std::process::ExitCode;
use std::time::Duration;

use clap::{Args, Subcommand};

use format::{Until, parse_duration};

/// 종료 코드 (DESIGN.md 4.7). 0은 성공, 2는 clap이 내는 인자 오류와 같다.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Exit {
    Other = 1,
    Usage = 2,
    NotRunning = 3,
    Auth = 4,
    NotFound = 5,
    Refused = 6,
    Timeout = 7,
}

/// 사람이 읽을 설명과 종료 코드. 설명에 토큰을 넣지 않는다.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CliError {
    pub exit: Exit,
    pub message: String,
}

impl CliError {
    pub fn new(exit: Exit, message: impl Into<String>) -> Self {
        CliError {
            exit,
            message: message.into(),
        }
    }
}

pub type CliResult<T = ()> = Result<T, CliError>;

/// 명령이 바깥에서 받는 것. 테스트는 임시 폴더를 넣는다.
pub struct Ctx {
    pub runtime_path: PathBuf,
    /// `--existing`의 상대 경로 기준.
    pub cwd: PathBuf,
    /// `PITWALL_SESSION_TAG`: pitwall이 띄운 세션 안에서만 있다 (`team` 명령용, 4.9).
    pub session_tag: Option<String>,
    /// `PITWALL_LEADER_KEY`: 리더 세션에만 있다. 어떤 출력·오류에도 넣지 않는다.
    pub leader_key: Option<String>,
}

/// 리더 세션의 비밀값 환경 변수 (서버가 `launch.rs`에서 넣는다).
const LEADER_KEY_ENV: &str = "PITWALL_LEADER_KEY";

#[derive(Subcommand, Debug)]
pub enum Command {
    /// List sessions on the running pitwall server
    Sessions {
        /// Only sessions of this project (name, id or path)
        #[arg(long, value_name = "PROJECT")]
        project: Option<String>,
        /// Print the server's session objects as a JSON array
        #[arg(long)]
        json: bool,
    },
    /// Start a Claude Code session that pitwall owns and print its id
    Spawn(SpawnArgs),
    /// Wait until a session reaches a state
    Wait {
        /// Session id, or the tag `spawn` printed
        id: String,
        /// waiting = needs permission or input, idle = finished a turn, done = process ended
        #[arg(long, value_enum)]
        until: Until,
        /// Give up after this long (500ms, 30s, 5m, 2h). Exit code 7. Default: no limit
        #[arg(long, value_name = "DURATION", value_parser = parse_duration)]
        timeout: Option<Duration>,
        /// Print the session object as JSON
        #[arg(long)]
        json: bool,
    },
    /// Type text into an owned session's terminal
    Send {
        /// Session id, or the tag `spawn` printed
        id: String,
        /// Text to type
        text: String,
        /// Press Enter after the text
        #[arg(long)]
        enter: bool,
        /// Send even if the session is waiting for a permission answer.
        /// Your text may answer the prompt in the terminal. Don't use this in scripts
        #[arg(long)]
        force: bool,
    },
    /// Talk to your team (only inside a pitwall team session)
    Team {
        #[command(subcommand)]
        cmd: TeamCmd,
    },
    /// Team tools as an MCP server on stdio (started by Claude Code in a pitwall team session)
    #[command(hide = true)]
    Mcp,
    /// Stop an owned session. Does not ask for confirmation
    Stop {
        /// Session id, or the tag `spawn` printed
        id: String,
    },
    /// Print an owned session's recent terminal output (raw, with control characters)
    Tail {
        /// Session id, or the tag `spawn` printed
        id: String,
        /// Keep printing new output until the session ends
        #[arg(long)]
        follow: bool,
        /// Only the last N bytes of the recent output
        #[arg(long, value_name = "N")]
        bytes: Option<usize>,
    },
}

#[derive(Subcommand, Debug)]
pub enum TeamCmd {
    /// Send a message to team members
    Send {
        /// `all`, or member names (circuit names) separated by commas
        to: String,
        /// Message text, or `-` to read it from stdin (up to 8 KiB)
        #[arg(allow_hyphen_values = true)]
        text: String,
    },
    /// List the members of your team. A `*` marks you
    Members,
    /// Leader: submit the plan as JSON on stdin: {tasks: [{title, spec, assignee, deps}], new_members: [{name, duty}]} (up to 6 new members, started in your folder after the user's Start)
    Plan {
        /// `-` reads the plan JSON from stdin (up to 64 KiB)
        json: String,
    },
    /// List the plan's tasks: number, status, assignee, title (tab separated)
    Tasks,
    /// Report a task as done or failed (your own; the leader may close any)
    Task {
        /// Task number
        id: u32,
        #[arg(value_parser = ["done", "failed"])]
        status: String,
        /// What happened (optional)
        #[arg(allow_hyphen_values = true, trailing_var_arg = true)]
        text: Vec<String>,
    },
    /// Leader: ask the user a question. A task that is `ready` can be waiting on it
    Ask {
        question: String,
        /// An answer to offer (repeat for more)
        #[arg(long = "option", value_name = "TEXT")]
        options: Vec<String>,
        /// The task this question blocks
        #[arg(long, value_name = "N")]
        task: Option<u32>,
    },
    /// Leader: allow a member's permission request (the 8-character id and the code from the notice)
    Approve {
        id: String,
        /// The code from the notice
        code: String,
        /// Why (required)
        #[arg(required = true, allow_hyphen_values = true, trailing_var_arg = true)]
        reason: Vec<String>,
    },
    /// Leader: deny a member's permission request
    Deny {
        id: String,
        /// The code from the notice
        code: String,
        /// Why (required)
        #[arg(required = true, allow_hyphen_values = true, trailing_var_arg = true)]
        reason: Vec<String>,
    },
    /// Same as `task <N> done`
    Done {
        id: u32,
        #[arg(allow_hyphen_values = true, trailing_var_arg = true)]
        text: Vec<String>,
    },
    /// Same as `task <N> failed`
    Failed {
        id: u32,
        #[arg(allow_hyphen_values = true, trailing_var_arg = true)]
        text: Vec<String>,
    },
}

#[derive(Args, Debug)]
pub struct SpawnArgs {
    /// Project name, id or path (must already be registered)
    #[arg(long, value_name = "PROJECT")]
    pub project: String,
    #[command(flatten)]
    pub place: Place,
    /// First instruction for the session
    #[arg(long, value_name = "TEXT")]
    pub prompt: Option<String>,
    /// Wait until Claude Code reports in, then print its session id instead of the tag
    #[arg(long)]
    pub wait_start: bool,
    /// How long --wait-start waits (default 60s). Exit code 7
    #[arg(long, value_name = "DURATION", value_parser = parse_duration, requires = "wait_start")]
    pub timeout: Option<Duration>,
    /// Print the session object as JSON
    #[arg(long)]
    pub json: bool,
}

/// 세션이 일할 폴더. 셋 중 정확히 하나 (기본값 없음, DESIGN.md 4.7).
#[derive(Args, Debug)]
#[group(required = true, multiple = false)]
pub struct Place {
    /// Create a new git worktree on this new branch
    #[arg(long, value_name = "BRANCH")]
    pub worktree: Option<String>,
    /// Run in the project's main folder
    #[arg(long)]
    pub main: bool,
    /// Run in an existing worktree of the project
    #[arg(long, value_name = "PATH")]
    pub existing: Option<PathBuf>,
}

/// 명령 하나를 실행한다. 결과는 `out`에, 오류는 돌려준다.
pub fn execute(cmd: Command, ctx: &Ctx, out: &mut dyn Write) -> CliResult {
    match cmd {
        Command::Sessions { project, json } => {
            commands::sessions(ctx, project.as_deref(), json, out)
        }
        Command::Spawn(args) => commands::spawn(ctx, &args, out),
        Command::Wait {
            id,
            until,
            timeout,
            json,
        } => commands::wait(ctx, &id, until, timeout, json, out),
        Command::Send {
            id,
            text,
            enter,
            force,
        } => commands::send(ctx, &id, &text, enter, force),
        Command::Team { cmd } => match cmd {
            TeamCmd::Send { to, text } => commands::team_send(ctx, &to, &text),
            TeamCmd::Members => commands::team_members(ctx, out),
            TeamCmd::Plan { json } => commands::team_plan(ctx, &json, &mut std::io::stdin()),
            TeamCmd::Tasks => commands::team_tasks(ctx, out),
            TeamCmd::Task { id, status, text } => {
                commands::team_task(ctx, id, status == "done", &text.join(" "))
            }
            TeamCmd::Ask {
                question,
                options,
                task,
            } => commands::team_ask(ctx, &question, &options, task),
            TeamCmd::Approve { id, code, reason } => {
                commands::team_permission(ctx, &id, &code, true, &reason.join(" "))
            }
            TeamCmd::Deny { id, code, reason } => {
                commands::team_permission(ctx, &id, &code, false, &reason.join(" "))
            }
            TeamCmd::Done { id, text } => commands::team_task(ctx, id, true, &text.join(" ")),
            TeamCmd::Failed { id, text } => commands::team_task(ctx, id, false, &text.join(" ")),
        },
        Command::Mcp => mcp::serve(ctx, std::io::stdin().lock(), out),
        Command::Stop { id } => commands::stop(ctx, &id),
        Command::Tail { id, follow, bytes } => commands::tail(ctx, &id, follow, bytes, out),
    }
}

fn env_nonempty(name: &str) -> Option<String> {
    std::env::var(name).ok().filter(|v| !v.trim().is_empty())
}

/// `main`에서 부른다. 오류는 stderr에 `pitwall: <설명>` 한 줄.
pub fn run(cmd: Command) -> ExitCode {
    let ctx = Ctx {
        runtime_path: crate::runtime::path(),
        cwd: std::env::current_dir().unwrap_or_else(|_| PathBuf::from(".")),
        session_tag: env_nonempty(pitwall_core::pty::SESSION_TAG_ENV),
        leader_key: env_nonempty(LEADER_KEY_ENV),
    };
    let stdout = std::io::stdout();
    match execute(cmd, &ctx, &mut stdout.lock()) {
        Ok(()) => ExitCode::SUCCESS,
        Err(e) => {
            eprintln!("pitwall: {}", e.message);
            ExitCode::from(e.exit as u8)
        }
    }
}
