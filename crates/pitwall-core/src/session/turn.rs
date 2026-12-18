//! 차례 기록 (DESIGN.md 4.10): 한 차례 동안 에이전트가 돌린 명령·고친 파일·거부된 권한.
//! 서버 메모리에만 두고 디스크·로그에 쓰지 않는다. 상태 전환이 아니다.

use std::path::Path;

use serde::Serialize;

/// 명령 하나의 결과.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum Outcome {
    /// 성공으로 끝났다(Claude Code `PostToolUse`).
    Pass,
    /// 실패로 끝났다(`PostToolUseFailure`, 종료 코드 0 아님).
    Fail,
    /// 돌렸지만 결과를 모른다(Codex, 사용자 중단).
    Ran,
}

/// 도구 hook 하나에서 뽑은 기록거리.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ToolRecord {
    Command { command: String, outcome: Outcome },
    Files(Vec<String>),
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct CommandRun {
    pub command: String,
    pub result: Outcome,
}

/// `GET /api/sessions/:id/turn` 응답.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize)]
pub struct TurnLog {
    pub tests: Vec<CommandRun>,
    pub files: Vec<String>,
    /// 테스트가 아닌 명령.
    pub commands: Vec<CommandRun>,
    pub denied: Vec<String>,
    pub truncated: bool,
}

/// 세션 카드에 붙는 요약 (`Session.turn`).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
pub struct TurnSummary {
    pub test: TestState,
    pub files: usize,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum TestState {
    Pass,
    Fail,
    Ran,
    /// 파일은 고쳤는데 테스트를 돌리지 않았다.
    None,
}

pub const COMMAND_MAX_CHARS: usize = 200;
const COMMANDS_MAX: usize = 30;
const FILES_MAX: usize = 200;
const DENIED_MAX: usize = 10;

impl TurnLog {
    pub fn clear(&mut self) {
        *self = TurnLog::default();
    }

    pub fn record(&mut self, record: ToolRecord) {
        match record {
            ToolRecord::Command { command, outcome } => {
                let run = CommandRun {
                    command,
                    result: outcome,
                };
                if self.tests.len() + self.commands.len() >= COMMANDS_MAX {
                    self.truncated = true;
                } else if is_test_command(&run.command) {
                    self.tests.push(run);
                } else {
                    self.commands.push(run);
                }
            }
            ToolRecord::Files(paths) => {
                for path in paths {
                    if self.files.contains(&path) {
                        continue;
                    }
                    if self.files.len() >= FILES_MAX {
                        self.truncated = true;
                        break;
                    }
                    self.files.push(path);
                }
            }
        }
    }

    pub fn record_denied(&mut self, summary: &str) {
        if self.denied.len() >= DENIED_MAX {
            self.truncated = true;
        } else {
            self.denied.push(summary.to_owned());
        }
    }

    /// 테스트도 고친 파일도 없으면 None.
    pub fn summary(&self) -> Option<TurnSummary> {
        let test = match self.tests.last() {
            Some(run) => match run.result {
                Outcome::Pass => TestState::Pass,
                Outcome::Fail => TestState::Fail,
                Outcome::Ran => TestState::Ran,
            },
            None if self.files.is_empty() => return None,
            None => TestState::None,
        };
        Some(TurnSummary {
            test,
            files: self.files.len(),
        })
    }
}

/// hook의 도구 이름·입력·출력에서 기록거리를 뽑는다. `workspace` 안의 파일은 상대 경로(`/`)로 바꾼다.
/// `output`은 명령의 출력(`PostToolUse`의 stdout·stderr, `PostToolUseFailure`의 `error`)이다.
/// `response`는 `tool_response`(Bash가 바꾼 파일 `bashEditDiff.changedFiles`를 읽는다).
pub fn tool_records(
    tool_name: &str,
    input: Option<&serde_json::Value>,
    response: Option<&serde_json::Value>,
    output: &str,
    outcome: Outcome,
    workspace: &Path,
) -> Vec<ToolRecord> {
    let Some(input) = input else {
        return Vec::new();
    };
    let text = |key: &str| input.get(key).and_then(|v| v.as_str());
    let file = |key: &str| text(key).map(|p| vec![ToolRecord::Files(vec![relative(p, workspace)])]);
    match tool_name {
        "Bash" | "PowerShell" | "shell" | "exec_command" => {
            let Some(full) = text("command").map(str::trim).filter(|c| !c.is_empty()) else {
                return Vec::new();
            };
            let outcome = if is_test_command(full) {
                test_outcome(full, outcome, output)
            } else {
                outcome
            };
            let mut out = vec![ToolRecord::Command {
                command: one_line(full),
                outcome,
            }];
            let changed: Vec<String> = response
                .and_then(|r| r.get("bashEditDiff"))
                .and_then(|d| d.get("changedFiles"))
                .and_then(|v| v.as_array())
                .into_iter()
                .flatten()
                .filter_map(|v| v.as_str())
                .map(|p| relative(p, workspace))
                .collect();
            if !changed.is_empty() {
                out.push(ToolRecord::Files(changed));
            }
            out
        }
        "Edit" | "Write" | "MultiEdit" => file("file_path").unwrap_or_default(),
        "NotebookEdit" => file("notebook_path").unwrap_or_default(),
        "apply_patch" => {
            let files: Vec<String> = text("command")
                .into_iter()
                .flat_map(patch_files)
                .map(|p| relative(p, workspace))
                .collect();
            if files.is_empty() {
                Vec::new()
            } else {
                vec![ToolRecord::Files(files)]
            }
        }
        _ => Vec::new(),
    }
}

/// 테스트 명령의 결과. 종료 코드는 마지막 조각의 것이라, 테스트가 마지막 조각일 때만 믿는다
/// (`npm test; echo $?`, `cargo test | tail`은 뒤 명령의 코드). 아니면 출력의 결과 줄로 보고, 모르면 `Ran`.
fn test_outcome(command: &str, outcome: Outcome, output: &str) -> Outcome {
    if outcome == Outcome::Ran || is_test_part(last_segment(command).trim()) {
        return outcome;
    }
    output_verdict(output).unwrap_or(Outcome::Ran)
}

/// `;`·`&&`·`||`·`|` 뒤 마지막 조각. 따옴표 안은 나누지 않는다. `2>&1`의 `&`는 나누지 않는다.
fn last_segment(command: &str) -> &str {
    let bytes = command.as_bytes();
    let mut quote: Option<u8> = None;
    let mut start = 0;
    let mut i = 0;
    while i < bytes.len() {
        let b = bytes[i];
        match quote {
            Some(q) if b == q => quote = None,
            Some(_) => {}
            None => match b {
                b'\'' | b'"' => quote = Some(b),
                b';' => start = i + 1,
                b'|' => {
                    // `||`는 두 글자 한 번.
                    if bytes.get(i + 1) == Some(&b'|') {
                        i += 1;
                    }
                    start = i + 1;
                }
                b'&' if bytes.get(i + 1) == Some(&b'&') => {
                    i += 1;
                    start = i + 1;
                }
                _ => {}
            },
        }
        i += 1;
    }
    &command[start..]
}

/// 흔한 테스트 실행기의 결과 줄. 실패 표시를 먼저 본다.
fn output_verdict(output: &str) -> Option<Outcome> {
    const FAIL: [&str; 9] = [
        "test result: FAILED",
        "error: test failed",
        "Some tests failed",
        "npm error",
        "npm ERR!",
        "Tests failed",
        " failed,",
        " failed in ",
        "\nFAIL",
    ];
    const PASS: [&str; 6] = [
        "test result: ok",
        "All tests passed",
        " passed in ",
        "Tests:  ",
        "\nok  ",
        "Test Files  ",
    ];
    if FAIL.iter().any(|m| output.contains(m)) {
        Some(Outcome::Fail)
    } else if PASS.iter().any(|m| output.contains(m)) {
        Some(Outcome::Pass)
    } else {
        None
    }
}

/// 여러 줄 명령은 첫 줄만, 200자에서 자른다.
fn one_line(command: &str) -> String {
    let first = command.trim().lines().next().unwrap_or_default().trim();
    let mut out: String = first.chars().take(COMMAND_MAX_CHARS).collect();
    if first.chars().count() > COMMAND_MAX_CHARS || command.trim().lines().nth(1).is_some() {
        out.push('…');
    }
    out
}

/// Codex `apply_patch` 본문에서 고친 파일 경로.
fn patch_files(patch: &str) -> impl Iterator<Item = &str> {
    const HEADS: [&str; 4] = [
        "*** Add File: ",
        "*** Update File: ",
        "*** Delete File: ",
        "*** Move to: ",
    ];
    patch.lines().filter_map(|line| {
        HEADS
            .iter()
            .find_map(|h| line.strip_prefix(h))
            .map(str::trim)
            .filter(|p| !p.is_empty())
    })
}

fn relative(path: &str, workspace: &Path) -> String {
    let p = Path::new(path);
    let shown = match p.strip_prefix(workspace) {
        Ok(rel) if p.is_absolute() => rel,
        _ => p,
    };
    shown.to_string_lossy().replace('\\', "/")
}

/// 알려진 테스트 실행기로 시작하는 조각이 있으면 테스트 명령 (DESIGN.md 4.10).
pub fn is_test_command(command: &str) -> bool {
    command
        .split(['&', ';', '|'])
        .any(|part| is_test_part(part.trim()))
}

fn is_test_part(part: &str) -> bool {
    let words: Vec<&str> = part
        .split_whitespace()
        .skip_while(|w| w.contains('=') && !w.starts_with('-')) // `RUST_LOG=x cargo test`
        .collect();
    let Some(first) = words.first() else {
        return false;
    };
    // `./gradlew`, `C:/x/pytest.exe` 같은 경로·확장자는 이름만 본다.
    let name = first.rsplit(['/', '\\']).next().unwrap_or(first);
    let name = name
        .strip_suffix(".exe")
        .or_else(|| name.strip_suffix(".cmd"))
        .or_else(|| name.strip_suffix(".bat"))
        .unwrap_or(name)
        .to_ascii_lowercase();
    let second = words.get(1).copied().unwrap_or_default();
    let third = words.get(2).copied().unwrap_or_default();
    match name.as_str() {
        "jest" | "vitest" | "pytest" | "rspec" | "phpunit" | "ctest" => true,
        "cargo" => matches!(second, "test" | "nextest"),
        "flutter" | "dart" | "go" | "mix" | "dotnet" | "mvn" | "gradlew" | "gradle" => {
            second == "test"
        }
        "npm" | "pnpm" | "yarn" | "bun" => {
            second == "test" || (second == "run" && third == "test") || second == "t"
        }
        "npx" | "bunx" => matches!(second, "jest" | "vitest" | "pytest"),
        "python" | "python3" | "py" => second == "-m" && third == "pytest",
        _ => false,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn cmd(c: &str, outcome: Outcome) -> ToolRecord {
        ToolRecord::Command {
            command: c.into(),
            outcome,
        }
    }

    #[test]
    fn test_commands_are_recognized() {
        for c in [
            "cargo test -p pitwall-core",
            "cargo nextest run",
            "flutter test test/ui",
            "cd app && flutter test",
            "RUST_LOG=debug cargo test",
            "npm test",
            "npm run test -- --watch=false",
            "pnpm test",
            "npx vitest run",
            "python -m pytest -q",
            "pytest tests/",
            "./gradlew test",
            "go test ./...",
            "C:/tools/pytest.exe -x",
        ] {
            assert!(is_test_command(c), "{c}");
        }
        for c in [
            "cargo build",
            "cargo fmt",
            "git status",
            "npm install",
            "echo cargo test",
            "flutter analyze",
            "cat test.txt",
        ] {
            assert!(!is_test_command(c), "{c}");
        }
    }

    #[test]
    fn summary_follows_last_test_and_files() {
        let mut log = TurnLog::default();
        assert_eq!(log.summary(), None);
        log.record(cmd("git status", Outcome::Pass));
        assert_eq!(log.summary(), None, "명령만 있으면 요약 없음");
        log.record(ToolRecord::Files(vec!["a.rs".into(), "a.rs".into()]));
        assert_eq!(
            log.summary(),
            Some(TurnSummary {
                test: TestState::None,
                files: 1
            })
        );
        log.record(cmd("cargo test", Outcome::Pass));
        log.record(cmd("cargo test worktree", Outcome::Fail));
        assert_eq!(log.summary().unwrap().test, TestState::Fail);
        log.record(cmd("cargo test", Outcome::Pass));
        assert_eq!(log.summary().unwrap().test, TestState::Pass);
        assert_eq!(log.tests.len(), 3);
        assert_eq!(log.commands.len(), 1);
        log.clear();
        assert_eq!(log, TurnLog::default());
    }

    #[test]
    fn limits_set_truncated() {
        let mut log = TurnLog::default();
        for i in 0..40 {
            log.record(cmd(&format!("echo {i}"), Outcome::Pass));
        }
        assert_eq!(log.commands.len(), COMMANDS_MAX);
        assert!(log.truncated);
        let mut log = TurnLog::default();
        log.record(ToolRecord::Files(
            (0..250).map(|i| format!("f{i}")).collect(),
        ));
        assert_eq!(log.files.len(), FILES_MAX);
        assert!(log.truncated);
        let mut log = TurnLog::default();
        for _ in 0..12 {
            log.record_denied("Bash: git push");
        }
        assert_eq!(log.denied.len(), DENIED_MAX);
        assert!(log.truncated);
    }

    fn tool_record(
        tool: &str,
        input: Option<&serde_json::Value>,
        outcome: Outcome,
        ws: &Path,
    ) -> Option<ToolRecord> {
        tool_records(tool, input, None, "", outcome, ws)
            .into_iter()
            .next()
    }

    #[test]
    fn wrapped_test_trusts_output_not_the_last_exit_code() {
        let ws = Path::new("/");
        let run = |command: &str, outcome, output: &str| {
            tool_records(
                "Bash",
                Some(&json!({ "command": command })),
                None,
                output,
                outcome,
                ws,
            )
            .into_iter()
            .next()
            .unwrap()
        };
        // 마지막 조각이 테스트면 종료 코드를 믿는다.
        assert_eq!(
            run("cd x && npm test", Outcome::Fail, ""),
            cmd("cd x && npm test", Outcome::Fail)
        );
        // `; echo`가 코드를 덮었다: 출력에 결과 줄이 없으면 모른다.
        assert_eq!(
            run("npm test; echo \"exit=$?\"", Outcome::Pass, "exit=1"),
            cmd("npm test; echo \"exit=$?\"", Outcome::Ran)
        );
        assert_eq!(
            run(
                "cargo test 2>&1 | tail -5",
                Outcome::Pass,
                "test result: FAILED. 3 passed; 1 failed"
            ),
            cmd("cargo test 2>&1 | tail -5", Outcome::Fail)
        );
        assert_eq!(
            run(
                "cargo test 2>&1 | tail -5",
                Outcome::Pass,
                "test result: ok. 4 passed"
            ),
            cmd("cargo test 2>&1 | tail -5", Outcome::Pass)
        );
        // 따옴표 안의 `|`는 나누지 않는다.
        assert_eq!(
            run("pytest -k \"a|b\"", Outcome::Pass, ""),
            cmd("pytest -k \"a|b\"", Outcome::Pass)
        );
    }

    #[test]
    fn bash_changed_files_come_from_edit_diff() {
        let (ws, a, b) = if cfg!(windows) {
            (
                "C:\\w\\proj",
                "C:\\w\\proj\\README.md",
                "C:\\w\\proj\\src\\b.rs",
            )
        } else {
            ("/w/proj", "/w/proj/README.md", "/w/proj/src/b.rs")
        };
        let response = json!({ "stdout": "", "bashEditDiff": { "changedFiles": [a, b] } });
        assert_eq!(
            tool_records(
                "Bash",
                Some(&json!({ "command": "echo hi >> README.md" })),
                Some(&response),
                "",
                Outcome::Pass,
                Path::new(ws)
            ),
            vec![
                cmd("echo hi >> README.md", Outcome::Pass),
                ToolRecord::Files(vec!["README.md".into(), "src/b.rs".into()])
            ]
        );
    }

    #[test]
    fn records_from_tool_inputs() {
        let ws = Path::new(if cfg!(windows) {
            "C:\\w\\proj"
        } else {
            "/w/proj"
        });
        let inside = if cfg!(windows) {
            "C:\\w\\proj\\src\\a.rs"
        } else {
            "/w/proj/src/a.rs"
        };
        assert_eq!(
            tool_record(
                "Edit",
                Some(&json!({ "file_path": inside })),
                Outcome::Pass,
                ws
            ),
            Some(ToolRecord::Files(vec!["src/a.rs".into()]))
        );
        let outside = if cfg!(windows) {
            "C:\\other\\b.rs"
        } else {
            "/other/b.rs"
        };
        assert_eq!(
            tool_record(
                "Write",
                Some(&json!({ "file_path": outside })),
                Outcome::Pass,
                ws
            ),
            Some(ToolRecord::Files(vec![outside.replace('\\', "/")]))
        );
        assert_eq!(
            tool_record(
                "Bash",
                Some(&json!({ "command": "cargo test\necho done" })),
                Outcome::Fail,
                ws
            ),
            Some(cmd("cargo test…", Outcome::Fail))
        );
        let patch = "*** Begin Patch\n*** Update File: src/a.rs\n@@\n-x\n+y\n*** Add File: b.md\n+z\n*** End Patch";
        assert_eq!(
            tool_record(
                "apply_patch",
                Some(&json!({ "command": patch })),
                Outcome::Ran,
                ws
            ),
            Some(ToolRecord::Files(vec!["src/a.rs".into(), "b.md".into()]))
        );
        assert_eq!(
            tool_record(
                "Read",
                Some(&json!({ "file_path": inside })),
                Outcome::Pass,
                ws
            ),
            None
        );
        assert_eq!(tool_record("Bash", None, Outcome::Pass, ws), None);
    }

    #[test]
    fn long_command_is_cut() {
        let long = "x".repeat(500);
        let ToolRecord::Command { command, .. } = tool_record(
            "Bash",
            Some(&json!({ "command": long })),
            Outcome::Pass,
            Path::new("/"),
        )
        .unwrap() else {
            panic!()
        };
        assert_eq!(command.chars().count(), COMMAND_MAX_CHARS + 1);
    }
}
