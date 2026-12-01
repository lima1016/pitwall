use super::*;
use serde_json::json;

fn model(input: u64, output: u64, cost: f64) -> serde_json::Value {
    json!({
        "inputTokens": input, "outputTokens": output, "thinkingTokens": 1,
        "cacheReadInputTokens": 10, "cacheCreationInputTokens": 100, "costUSD": cost
    })
}

fn cost_state(session: &str, total: f64, models: serde_json::Value) -> String {
    json!({"type": "cost-state", "sessionId": session, "totalCostUSD": total, "modelUsage": models})
        .to_string()
}

/// `<projects>/<encode(cwd)>/<session>.jsonl`을 쓴다.
fn write_session(projects: &Path, cwd: &Path, session: &str, lines: &[String]) {
    let dir = projects.join(encode_cwd(cwd).unwrap());
    std::fs::create_dir_all(&dir).unwrap();
    std::fs::write(dir.join(format!("{session}.jsonl")), lines.join("\n")).unwrap();
}

fn chat() -> String {
    json!({"type": "user", "message": {"content": "secret prompt"}}).to_string()
}

#[test]
fn encodes_colon_and_both_slashes() {
    assert_eq!(
        encode_cwd(Path::new(r"C:\git\pitwall")).as_deref(),
        Some("C--git-pitwall")
    );
    assert_eq!(
        encode_cwd(Path::new("C:/git/pitwall")).as_deref(),
        Some("C--git-pitwall")
    );
    assert_eq!(
        encode_cwd(Path::new("/home/kim/app")).as_deref(),
        Some("-home-kim-app")
    );
}

#[test]
fn encodes_every_non_alphanumeric_char_independently() {
    // 점, 공백, 밑줄, 괄호, 물결 모두 `-` 하나로. 연속돼도 합치지 않고, 대소문자는 유지.
    let cases = [
        (r"C:\Users\Kim Y\my.app", "C--Users-Kim-Y-my-app"),
        (r"C:\git\my_proj (copy)", "C--git-my-proj--copy-"),
        ("/home/kim/~/a.b.c", "-home-kim---a-b-c"),
        (r"D:\Work\Foo.Bar\v1.2", "D--Work-Foo-Bar-v1-2"),
    ];
    for (cwd, want) in cases {
        assert_eq!(encode_cwd(Path::new(cwd)).as_deref(), Some(want), "{cwd}");
    }
}

#[test]
fn encodes_non_ascii_as_dash_per_char() {
    // 비ASCII는 실측하지 못해 보수적으로 문자 하나당 `-` 하나.
    assert_eq!(
        encode_cwd(Path::new("/home/김a")).as_deref(),
        Some("-home--a")
    );
}

#[test]
fn encoding_output_is_only_ascii_alnum_and_dash_and_rejects_empty() {
    for p in [
        r"C:\a\..\b",
        "/x/y/../z",
        r"\\server\share\p",
        ".",
        "..",
        "n\0b",
    ] {
        let e = encode_cwd(Path::new(p)).unwrap();
        assert!(
            e.chars().all(|c| c.is_ascii_alphanumeric() || c == '-'),
            "{e}"
        );
    }
    assert_eq!(encode_cwd(Path::new("")), None);
}

#[test]
fn projects_dir_prefers_config_dir_env() {
    assert_eq!(
        projects_dir_from(Some("/cfg".into()), Some("/home/u".into())),
        Some(PathBuf::from("/cfg").join("projects"))
    );
    // 빈 값은 없는 것으로 본다.
    assert_eq!(
        projects_dir_from(Some("".into()), Some("/home/u".into())),
        Some(PathBuf::from("/home/u").join(".claude").join("projects"))
    );
    assert_eq!(
        projects_dir_from(None, Some("/home/u".into())),
        Some(PathBuf::from("/home/u").join(".claude").join("projects"))
    );
    assert_eq!(projects_dir_from(None, None), None);
}

#[test]
fn reads_cost_state_and_ignores_other_lines() {
    let dir = tempfile::tempdir().unwrap();
    let cwd = Path::new(r"C:\work\app");
    write_session(
        dir.path(),
        cwd,
        "s1",
        &[
            chat(),
            cost_state(
                "s1",
                1.5,
                json!({"opus": model(1000, 200, 1.0), "haiku": model(5, 6, 0.5)}),
            ),
            chat(),
        ],
    );
    let sessions = sessions_for_cwd(dir.path(), cwd);
    assert_eq!(sessions.len(), 1);
    let s = &sessions[0];
    assert_eq!(s.session_id, "s1");
    assert_eq!(s.cost_usd, 1.5);
    assert_eq!(s.input_tokens, 1005);
    assert_eq!(s.output_tokens, 206);
    assert_eq!(s.thinking_tokens, 2);
    assert_eq!(s.cache_read_tokens, 20);
    assert_eq!(s.cache_creation_tokens, 200);
    assert_eq!(s.models.len(), 2);
}

#[test]
fn multiple_cost_states_use_the_largest_total() {
    let dir = tempfile::tempdir().unwrap();
    let cwd = Path::new("/work/app");
    write_session(
        dir.path(),
        cwd,
        "s1",
        &[
            cost_state("s1", 1.0, json!({"opus": model(10, 1, 1.0)})),
            cost_state("s1", 3.0, json!({"opus": model(30, 3, 3.0)})),
            cost_state("s1", 2.0, json!({"opus": model(20, 2, 2.0)})),
        ],
    );
    let s = &sessions_for_cwd(dir.path(), cwd)[0];
    assert_eq!(s.cost_usd, 3.0);
    assert_eq!(s.input_tokens, 30);
}

#[test]
fn bad_lines_and_fields_do_not_fail_the_file() {
    let dir = tempfile::tempdir().unwrap();
    let cwd = Path::new("/work/app");
    let weird = json!({"type": "cost-state", "sessionId": "s1", "totalCostUSD": "NaN?",
        "modelUsage": {"opus": {"inputTokens": "many", "outputTokens": -5, "costUSD": 2.0}, "bad": 7}})
    .to_string();
    write_session(
        dir.path(),
        cwd,
        "s1",
        &[
            "{ not json at all".into(),
            "\"cost-state\" but not an object".into(),
            r#"{"type":"cost-state","totalCostUSD":"#.into(),
            weird,
            cost_state("s1", 0.5, json!({"opus": model(1, 1, 0.5)})),
        ],
    );
    let sessions = sessions_for_cwd(dir.path(), cwd);
    assert_eq!(sessions.len(), 1);
    // 숫자가 아닌 totalCostUSD는 0으로 본다. 정상 줄(0.5)이 가장 크다.
    assert_eq!(sessions[0].cost_usd, 0.5);

    // 이상한 필드만 있는 줄 하나뿐이어도 파일은 살아 있다.
    let cwd2 = Path::new("/work/other");
    write_session(
        dir.path(),
        cwd2,
        "s2",
        &[json!({"type": "cost-state", "sessionId": "s2", "modelUsage": {"opus": {"inputTokens": "many", "outputTokens": -5, "costUSD": 2.0}, "bad": 7}}).to_string()],
    );
    let s = &sessions_for_cwd(dir.path(), cwd2)[0];
    assert_eq!(s.input_tokens, 0);
    assert_eq!(s.output_tokens, 0);
    assert_eq!(s.models.len(), 1);
}

#[test]
fn files_without_cost_state_and_non_jsonl_are_skipped() {
    let dir = tempfile::tempdir().unwrap();
    let cwd = Path::new("/work/app");
    write_session(dir.path(), cwd, "plain", &[chat(), chat()]);
    let folder = dir.path().join(encode_cwd(cwd).unwrap());
    std::fs::write(folder.join("notes.txt"), cost_state("x", 9.0, json!({}))).unwrap();
    std::fs::create_dir(folder.join("sub.jsonl")).unwrap();
    assert!(sessions_for_cwd(dir.path(), cwd).is_empty());
}

#[test]
fn session_id_falls_back_to_file_name() {
    let dir = tempfile::tempdir().unwrap();
    let cwd = Path::new("/work/app");
    let line = json!({"type": "cost-state", "totalCostUSD": 1.0, "modelUsage": {}}).to_string();
    write_session(dir.path(), cwd, "abc-123", &[line]);
    assert_eq!(sessions_for_cwd(dir.path(), cwd)[0].session_id, "abc-123");
}

#[test]
fn missing_folders_and_homes_give_empty_results() {
    let dir = tempfile::tempdir().unwrap();
    assert!(sessions_for_cwd(dir.path(), Path::new("/work/none")).is_empty());
    assert!(sessions_for_cwd(&dir.path().join("no-such-home"), Path::new("/w")).is_empty());
    let u = usage_for_cwds(&dir.path().join("no-such-home"), &[PathBuf::from("/w")]);
    assert_eq!(u, ProjectUsage::default());
    // 인코딩할 수 없는 cwd도 조용히 비어 있다.
    assert!(sessions_for_cwd(dir.path(), Path::new("..")).is_empty());
}

#[test]
fn aggregates_across_cwds_by_model_and_sorts() {
    let dir = tempfile::tempdir().unwrap();
    let (a, b) = (Path::new("/work/app"), Path::new("/work/app-feat"));
    write_session(
        dir.path(),
        a,
        "s1",
        &[cost_state(
            "s1",
            1.0,
            json!({"opus": model(100, 10, 0.75), "haiku": model(1, 1, 0.25)}),
        )],
    );
    write_session(
        dir.path(),
        b,
        "s2",
        &[cost_state("s2", 4.0, json!({"opus": model(200, 20, 4.0)}))],
    );
    // 같은 cwd를 두 번 줘도(메인 worktree = 루트) 한 번만 센다.
    let u = usage_for_cwds(dir.path(), &[a.into(), b.into(), a.into()]);
    assert_eq!(u.total_cost_usd, 5.0);
    assert_eq!(u.sessions.len(), 2);
    assert_eq!(u.sessions[0].session_id, "s2", "비용이 큰 순");
    assert_eq!(u.by_model.len(), 2);
    let opus = &u.by_model[0];
    assert_eq!(opus.model, "opus");
    assert_eq!(opus.input_tokens, 300);
    assert_eq!(opus.output_tokens, 30);
    assert_eq!(opus.cache_read_tokens, 20);
    assert_eq!(opus.cache_creation_tokens, 200);
    assert_eq!(opus.cost_usd, 4.75);
    assert_eq!(u.by_model[1].model, "haiku");
}

#[test]
fn project_usage_includes_git_worktrees() {
    let dir = tempfile::tempdir().unwrap();
    // 제품은 프로젝트·세션 경로를 normalize한 실제 경로로 쓰고, git도 실제 경로를 돌려준다.
    // 임시 폴더는 8.3 짧은 경로(Windows CI)나 심볼릭 링크(macOS `/var`)일 수 있어서 먼저 푼다.
    let base = crate::paths::normalize(dir.path());
    let repo = crate::git::tests::init_repo(&base);
    let wt = base.join("app-feat");
    crate::git::add_worktree(&repo, &wt, "feat").unwrap();
    let home = base.join("claude-projects");
    // git이 돌려주는 경로 표기를 그대로 cwd로 쓴 세션과, 루트 세션.
    write_session(
        &home,
        &repo,
        "root",
        &[cost_state("root", 1.0, json!({"m": model(1, 1, 1.0)}))],
    );
    write_session(
        &home,
        &wt,
        "feat",
        &[cost_state("feat", 2.0, json!({"m": model(2, 2, 2.0)}))],
    );
    // 상관없는 프로젝트의 세션은 섞이지 않는다.
    write_session(
        &home,
        &base.join("elsewhere"),
        "x",
        &[cost_state("x", 100.0, json!({"m": model(9, 9, 100.0)}))],
    );
    let u = project_usage(&home, &repo);
    assert_eq!(u.sessions.len(), 2, "{u:?}");
    assert_eq!(u.total_cost_usd, 3.0);
}

#[test]
fn project_usage_of_non_repo_reads_only_the_root() {
    let dir = tempfile::tempdir().unwrap();
    let root = dir.path().join("plain");
    std::fs::create_dir(&root).unwrap();
    let home = dir.path().join("h");
    write_session(
        &home,
        &root,
        "s",
        &[cost_state("s", 1.25, json!({"m": model(1, 1, 1.25)}))],
    );
    let u = project_usage(&home, &root);
    assert_eq!(u.total_cost_usd, 1.25);
    assert_eq!(u.sessions.len(), 1);
}

#[test]
fn json_shape_matches_the_api() {
    let u = ProjectUsage {
        total_cost_usd: 1.0,
        by_model: vec![ModelUsage {
            model: "m".into(),
            ..Default::default()
        }],
        sessions: vec![SessionUsage {
            session_id: "s".into(),
            models: vec![ModelUsage::default()],
            ..Default::default()
        }],
    };
    let v = serde_json::to_value(&u).unwrap();
    assert_eq!(v["total_cost_usd"], 1.0);
    assert_eq!(v["by_model"][0]["cache_creation_tokens"], 0);
    assert_eq!(v["sessions"][0]["session_id"], "s");
    assert!(v["sessions"][0].get("models").is_none());
}

#[test]
fn cost_state_filter_finds_the_needle_anywhere() {
    assert!(mentions_cost_state(br#"{"type":"cost-state"}"#));
    assert!(mentions_cost_state(b"cost-state"));
    assert!(!mentions_cost_state(b"cost_state cost-stat"));
    assert!(!mentions_cost_state(b""));
}

#[test]
fn cache_reads_a_file_once_until_its_size_or_time_changes() {
    let cache = FileCache::default();
    let path = Path::new("/t/a.jsonl");
    let t0 = std::time::SystemTime::UNIX_EPOCH;
    let t1 = t0 + std::time::Duration::from_secs(1);
    let reads = std::cell::Cell::new(0);
    let get = |len: u64, time, cost: f64| {
        cache
            .get(path, len, Some(time), || {
                reads.set(reads.get() + 1);
                Some(SessionUsage {
                    session_id: "s".into(),
                    cost_usd: cost,
                    ..Default::default()
                })
            })
            .map(|u| u.cost_usd)
    };
    assert_eq!(get(10, t0, 1.0), Some(1.0));
    assert_eq!(get(10, t0, 9.0), Some(1.0), "그대로면 다시 읽지 않는다");
    assert_eq!(reads.get(), 1);
    assert_eq!(get(20, t0, 2.0), Some(2.0), "크기가 바뀌면 다시 읽는다");
    assert_eq!(get(20, t1, 3.0), Some(3.0), "시각이 바뀌면 다시 읽는다");
    assert_eq!(reads.get(), 3);
}

#[test]
fn cached_listing_picks_up_appended_cost_state() {
    let dir = tempfile::tempdir().unwrap();
    let projects = dir.path().join("projects");
    let cwd = dir.path().join("app");
    let first = cost_state("s1", 1.0, json!({"m": model(1, 1, 1.0)}));
    write_session(&projects, &cwd, "s1", std::slice::from_ref(&first));
    assert_eq!(sessions_for_cwd(&projects, &cwd)[0].cost_usd, 1.0);
    assert_eq!(sessions_for_cwd(&projects, &cwd)[0].cost_usd, 1.0);
    let second = cost_state("s1", 2.5, json!({"m": model(2, 2, 2.5)}));
    write_session(&projects, &cwd, "s1", &[first, second]);
    assert_eq!(sessions_for_cwd(&projects, &cwd)[0].cost_usd, 2.5);
}
