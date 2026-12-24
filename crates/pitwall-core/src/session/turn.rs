//! 차례 기록 (DESIGN.md 4.10): 한 차례 동안 마지막 테스트 결과와 고친 파일.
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
    /// 테스트 명령. 결과를 백그라운드 알림에서 받을 수 있으면 `background`는 그 작업 id.
    Test {
        outcome: Outcome,
        background: Option<String>,
    },
    Files(Vec<String>),
}

/// 서버 메모리에만 두는 차례 기록. 요약만 밖으로 나간다.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct TurnLog {
    /// 마지막 테스트 명령의 결과.
    pub test: Option<Outcome>,
    /// 그 테스트가 아직 백그라운드에서 돌면 작업 id.
    background: Option<String>,
    pub files: Vec<String>,
}

/// 세션 카드에 붙는 요약 (`Session.turn`).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
pub struct TurnSummary {
    /// 테스트를 안 돌렸고 코드도 안 고쳤으면 없다.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub test: Option<TestState>,
    pub files: usize,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum TestState {
    Pass,
    Fail,
    Ran,
    /// 세션 폴더 안의 코드를 고쳤는데 테스트를 돌리지 않았다.
    None,
}

const FILES_MAX: usize = 200;

impl TurnLog {
    pub fn clear(&mut self) {
        *self = TurnLog::default();
    }

    pub fn record(&mut self, record: ToolRecord) {
        match record {
            ToolRecord::Test {
                outcome,
                background,
            } => {
                self.test = Some(outcome);
                self.background = background;
            }
            ToolRecord::Files(paths) => {
                for path in paths {
                    if self.files.contains(&path) {
                        continue;
                    }
                    if self.files.len() >= FILES_MAX {
                        break;
                    }
                    self.files.push(path);
                }
            }
        }
    }

    /// `UserPromptSubmit`의 글이 백그라운드 작업 알림이면 기다리던 테스트의 결과를 넣고 true.
    /// Claude Code는 이 알림을 새 지시처럼 보낸다.
    pub fn background_notice(&mut self, prompt: &str) -> bool {
        let prompt = prompt.trim_start();
        if !prompt.starts_with("<task-notification>") {
            return false;
        }
        for notice in prompt.split("<task-notification>").skip(1) {
            let id = tag_text(notice, "task-id");
            if id.is_none() || id != self.background.as_deref() {
                continue;
            }
            self.background = None;
            self.test = Some(match tag_text(notice, "status") {
                Some("completed") => Outcome::Pass,
                Some("failed") => Outcome::Fail,
                _ => Outcome::Ran,
            });
        }
        true
    }

    /// 테스트도 고친 파일도 없으면 None.
    pub fn summary(&self) -> Option<TurnSummary> {
        let test = match self.test {
            Some(Outcome::Pass) => Some(TestState::Pass),
            Some(Outcome::Fail) => Some(TestState::Fail),
            Some(Outcome::Ran) => Some(TestState::Ran),
            None if self.files.is_empty() => return None,
            None => self
                .files
                .iter()
                .any(|f| is_project_code(f))
                .then_some(TestState::None),
        };
        Some(TurnSummary {
            test,
            files: self.files.len(),
        })
    }
}

/// 첫 `<name>글</name>`의 글.
fn tag_text<'a>(text: &'a str, name: &str) -> Option<&'a str> {
    let (_, rest) = text.split_once(&format!("<{name}>"))?;
    let (inner, _) = rest.split_once(&format!("</{name}>"))?;
    Some(inner.trim())
}

/// hook의 도구 이름·입력·출력에서 기록거리를 뽑는다. `workspace` 안의 파일은 상대 경로(`/`)로 바꾼다.
/// `output`은 명령의 출력(`PostToolUse`의 stdout·stderr, `PostToolUseFailure`의 `error`)이다.
/// `response`는 `tool_response`(Bash가 바꾼 파일 `bashEditDiff.changedFiles`와 `backgroundTaskId`를 읽는다).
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
            let mut out = Vec::new();
            if is_test_command(full) {
                let task = response
                    .and_then(|r| r.get("backgroundTaskId"))
                    .and_then(|v| v.as_str());
                out.push(match task {
                    // 아직 도는 중이다. 알림의 상태는 종료 코드라, 테스트가 마지막 조각일 때만 기다린다.
                    Some(id) => ToolRecord::Test {
                        outcome: Outcome::Ran,
                        background: ends_with_test(full).then(|| id.to_owned()),
                    },
                    None => ToolRecord::Test {
                        outcome: test_outcome(full, outcome, output),
                        background: None,
                    },
                });
            }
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
    if outcome == Outcome::Ran || ends_with_test(command) {
        return outcome;
    }
    output_verdict(output).unwrap_or(Outcome::Ran)
}

fn ends_with_test(command: &str) -> bool {
    segments(command).last().is_some_and(|s| is_test_part(s))
}

/// 셸 명령을 `;`·`&`·`&&`·`|`·`||`·줄 바꿈으로 나눈다(빈 조각은 뺀다). 따옴표·주석·heredoc 본문 안은
/// 나누지 않는다: 커밋 메시지나 파일 내용에 적힌 `cargo test`를 실행으로 보면 안 된다.
fn segments(command: &str) -> Vec<&str> {
    let bytes = command.as_bytes();
    let line_end = |from: usize| {
        command[from..]
            .find('\n')
            .map_or(command.len(), |n| from + n)
    };
    let mut out = Vec::new();
    let mut quote: Option<u8> = None;
    let mut heredocs: Vec<&str> = Vec::new();
    let mut start = 0;
    let mut i = 0;
    while i < bytes.len() {
        let b = bytes[i];
        let next = bytes.get(i + 1).copied();
        let prev = i.checked_sub(1).map(|p| bytes[p]);
        if let Some(q) = quote {
            if b == b'\\' && q == b'"' {
                i += 1;
            } else if b == q {
                quote = None;
            }
            i += 1;
            continue;
        }
        match b {
            b'\'' | b'"' => quote = Some(b),
            // 이스케이프한 따옴표, 줄 잇기(`\`, PowerShell은 `` ` ``).
            b'\\' | b'`' if matches!(next, Some(b'\n' | b'\'' | b'"')) => i += 1,
            b'#' if prev.is_none_or(|p| p.is_ascii_whitespace() || p == b';') => {
                out.push(&command[start..i]);
                i = line_end(i);
                start = i;
                continue;
            }
            b'<' if command[i..].starts_with("<<<") => i += 2,
            b'<' if next == Some(b'<') => {
                let word = command[i + 2..line_end(i)]
                    .trim_start_matches('-')
                    .trim_start()
                    .split(|c: char| c.is_whitespace() || matches!(c, ';' | '|' | '&' | '>' | ')'))
                    .next()
                    .unwrap_or_default()
                    .trim_matches(['\'', '"', '\\']);
                if !word.is_empty() {
                    heredocs.push(word);
                }
                i += 1;
            }
            b'\n' => {
                out.push(&command[start..i]);
                i += 1;
                for end in heredocs.drain(..) {
                    while i < command.len() {
                        let stop = line_end(i);
                        let line = command[i..stop].trim();
                        i = (stop + 1).min(command.len());
                        if line == end {
                            break;
                        }
                    }
                }
                start = i;
                continue;
            }
            // `2>&1`, `&>file`은 연결이 아니다.
            b'&' if prev == Some(b'>') || next == Some(b'>') => {}
            b';' | b'|' | b'&' => {
                out.push(&command[start..i]);
                start = i + 1;
            }
            _ => {}
        }
        i += 1;
    }
    out.push(&command[start..]);
    out.retain_mut(|part| {
        *part = part.trim();
        !part.is_empty()
    });
    out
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

/// 세션 폴더 안의 코드 파일. 문서·설정·화면 꾸밈 파일은 테스트가 없는 게 보통이라 넣지 않는다.
fn is_project_code(path: &str) -> bool {
    const CODE: &[&str] = &[
        "rs", "dart", "ts", "tsx", "mts", "cts", "js", "jsx", "mjs", "cjs", "vue", "svelte", "py",
        "go", "java", "kt", "kts", "scala", "groovy", "swift", "m", "mm", "c", "h", "cc", "cpp",
        "cxx", "hh", "hpp", "cs", "fs", "vb", "rb", "php", "ex", "exs", "erl", "clj", "hs", "ml",
        "lua", "pl", "r", "jl", "zig",
    ];
    let p = Path::new(path);
    !p.has_root()
        && !p.is_absolute()
        && !path.starts_with("../")
        && p.extension()
            .and_then(|e| e.to_str())
            .is_some_and(|e| CODE.contains(&e.to_ascii_lowercase().as_str()))
}

/// 알려진 테스트 실행기로 시작하는 조각이 있으면 테스트 명령 (DESIGN.md 4.10).
pub fn is_test_command(command: &str) -> bool {
    segments(command).into_iter().any(is_test_part)
}

/// 명령 앞에 붙는 말(`(`, `do`, `RUST_LOG=x`, `env`, `timeout 600`)을 뗀다.
fn strip_prefix_words<'a>(mut words: &'a [&'a str]) -> &'a [&'a str] {
    loop {
        words = match words {
            ["timeout", rest @ ..] => {
                // `-k 5 600`처럼 숫자로 시작하는 값까지 건너뛴다.
                let n = rest
                    .iter()
                    .take_while(|w| {
                        w.starts_with('-') || w.starts_with(|c: char| c.is_ascii_digit())
                    })
                    .count();
                &rest[n..]
            }
            [
                "{" | "!" | "if" | "then" | "else" | "while" | "do" | "time" | "env" | "sudo"
                | "nohup" | "exec" | "command",
                rest @ ..,
            ] => rest,
            [w, rest @ ..] if w.contains('=') && !w.starts_with('-') => rest,
            _ => return words,
        };
    }
}

fn is_test_part(part: &str) -> bool {
    let words: Vec<&str> = part
        .split_whitespace()
        .map(|w| w.trim_matches(['(', ')']))
        .filter(|w| !w.is_empty())
        .collect();
    let words = strip_prefix_words(&words);
    let Some((first, args)) = words.split_first() else {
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
    // `cargo +1.101 test`, `flutter --no-color test`의 앞 옵션은 건너뛴다.
    let mut plain = args.iter().filter(|w| !w.starts_with(['-', '+']));
    // `test`, `test:unit`, `test-ui`
    let is_test = |w: &str| w == "test" || w.starts_with("test:") || w.starts_with("test-");
    match name.as_str() {
        "jest" | "vitest" | "pytest" | "rspec" | "phpunit" | "ctest" => true,
        "cargo" => matches!(plain.next(), Some(&"test" | &"nextest")),
        "flutter" | "dart" | "go" | "mix" | "dotnet" => plain.next() == Some(&"test"),
        "make" | "mvn" | "gradlew" | "gradle" => plain.any(|w| is_test(w) || w.ends_with(":test")),
        "npm" | "pnpm" | "yarn" | "bun" => match plain.next() {
            Some(&"run") => plain.next().is_some_and(|w| is_test(w)),
            Some(&w) => w == "t" || is_test(w),
            None => false,
        },
        "npx" | "bunx" => matches!(plain.next(), Some(&"jest" | &"vitest" | &"pytest")),
        "python" | "python3" | "py" => matches!(args, ["-m", "pytest", ..]),
        _ => false,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn test_ran(outcome: Outcome) -> ToolRecord {
        ToolRecord::Test {
            outcome,
            background: None,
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
            "cd app\nflutter test",
            "cd app\r\nflutter test\r\n",
            "timeout 600 cargo test",
            "timeout -k 5 600 env A=1 cargo test",
            "cargo +1.101 test",
            "for i in 0 1; do (flutter test --shard-index $i) & done",
            "# don't skip\nmake test",
            "make -C sub test",
            "npm run test:unit",
            "yarn test:unit",
            "mvn -q clean test",
            "cat > a.txt <<'E'\nit's\nE\ncargo test",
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
            "git commit -m \"fix\n\ncargo test 통과\"",
            "git commit -m 'fix; cargo test'",
            "cat > a.sh <<'E'\ncargo test\nE",
            "cat > a.sh <<-E\n\tcargo test\n\tE\nls",
            "ls # && cargo test",
            "npm run build",
            "npm install test",
            "make build",
            "timeout 5",
        ] {
            assert!(!is_test_command(c), "{c}");
        }
    }

    #[test]
    fn summary_follows_last_test_and_files() {
        let mut log = TurnLog::default();
        assert_eq!(log.summary(), None);
        log.record(ToolRecord::Files(vec!["a.rs".into(), "a.rs".into()]));
        assert_eq!(
            log.summary(),
            Some(TurnSummary {
                test: Some(TestState::None),
                files: 1
            })
        );
        log.record(test_ran(Outcome::Pass));
        log.record(test_ran(Outcome::Fail));
        assert_eq!(log.summary().unwrap().test, Some(TestState::Fail));
        log.record(test_ran(Outcome::Pass));
        assert_eq!(log.summary().unwrap().test, Some(TestState::Pass));
        log.clear();
        assert_eq!(log, TurnLog::default());
    }

    #[test]
    fn missing_test_is_reported_only_for_project_code() {
        let test_of = |files: &[&str]| {
            let mut log = TurnLog::default();
            log.record(ToolRecord::Files(
                files.iter().map(|f| f.to_string()).collect(),
            ));
            log.summary().unwrap().test
        };
        let outside = if cfg!(windows) {
            "C:/other/b.rs"
        } else {
            "/other/b.rs"
        };
        assert_eq!(
            test_of(&["README.md", "a.yml", "Makefile", "../b.rs", outside]),
            None
        );
        assert_eq!(test_of(&["README.md", "src/A.TS"]), Some(TestState::None));
        assert_eq!(
            serde_json::to_value(TurnSummary {
                test: None,
                files: 2
            })
            .unwrap(),
            json!({ "files": 2 })
        );
    }

    #[test]
    fn files_are_capped() {
        let mut log = TurnLog::default();
        log.record(ToolRecord::Files(
            (0..250).map(|i| format!("f{i}")).collect(),
        ));
        assert_eq!(log.files.len(), FILES_MAX);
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
            test_ran(Outcome::Fail)
        );
        // `; echo`가 코드를 덮었다: 출력에 결과 줄이 없으면 모른다.
        assert_eq!(
            run("npm test; echo \"exit=$?\"", Outcome::Pass, "exit=1"),
            test_ran(Outcome::Ran)
        );
        assert_eq!(
            run(
                "cargo test 2>&1 | tail -5",
                Outcome::Pass,
                "test result: FAILED. 3 passed; 1 failed"
            ),
            test_ran(Outcome::Fail)
        );
        assert_eq!(
            run(
                "cargo test 2>&1 | tail -5",
                Outcome::Pass,
                "test result: ok. 4 passed"
            ),
            test_ran(Outcome::Pass)
        );
        // 따옴표 안의 `|`는 나누지 않는다.
        assert_eq!(
            run("pytest -k \"a|b\"", Outcome::Pass, ""),
            test_ran(Outcome::Pass)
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
            vec![ToolRecord::Files(vec![
                "README.md".into(),
                "src/b.rs".into()
            ])]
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
                Some(&json!({ "command": "cd app\ncargo test\necho done" })),
                Outcome::Pass,
                ws
            ),
            Some(test_ran(Outcome::Ran))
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
    fn background_test_waits_for_its_notice() {
        let start = |command: &str, id: &str| {
            let mut log = TurnLog::default();
            for r in tool_records(
                "Bash",
                Some(&json!({ "command": command })),
                Some(&json!({ "stdout": "", "backgroundTaskId": id })),
                "",
                Outcome::Pass,
                Path::new("/"),
            ) {
                log.record(r);
            }
            log
        };
        let notice = |id: &str, status: &str| {
            format!(
                "<task-notification>\n<task-id>{id}</task-id>\n<status>{status}</status>\n</task-notification>\n"
            )
        };
        for (status, want) in [
            ("completed", Outcome::Pass),
            ("failed", Outcome::Fail),
            ("killed", Outcome::Ran),
        ] {
            let mut log = start("cd app && npm test", "b1");
            assert_eq!(log.test, Some(Outcome::Ran), "끝나기 전");
            assert!(log.background_notice(&notice("b2", "failed")));
            assert_eq!(log.test, Some(Outcome::Ran), "다른 작업의 알림");
            let both = notice("b2", "failed") + &notice("b1", status);
            assert!(log.background_notice(&both));
            assert_eq!(log.test, Some(want), "{status}");
        }
        // 뒤 명령이 종료 코드를 덮으면 알림을 믿지 않는다.
        let mut log = start("npm test; echo done", "b1");
        log.background_notice(&notice("b1", "completed"));
        assert_eq!(log.test, Some(Outcome::Ran));
        // 그 뒤에 돌린 테스트가 이긴다.
        let mut log = start("npm test", "b1");
        log.record(test_ran(Outcome::Pass));
        log.background_notice(&notice("b1", "failed"));
        assert_eq!(log.test, Some(Outcome::Pass));
        assert!(!log.background_notice("고쳐 줘 <task-notification>"));
    }
}
