# Scripting pitwall (CLI)


With pitwall running, the `pitwall` command can start workers, wait for them and read their terminals. It talks to the local server with the token in `~/.pitwall/runtime.json` and never prints it.

```bash
# start two workers in new worktrees and keep their ids
a=$(pitwall spawn --project myapp --worktree feat/login --prompt "fix the login bug")
b=$(pitwall spawn --project myapp --worktree feat/docs --prompt "update the README")

pitwall wait "$a" --until any --timeout 30m   # prints "<id> <status>"
pitwall tail "$a" --bytes 4000                # recent terminal output, raw
pitwall send "$a" "now run the tests" --enter
pitwall sessions --project myapp              # or --json
pitwall stop "$b"                             # no confirmation prompt
```

- `<id>` can be the id `spawn` printed; `wait` keeps following the session after Claude Code reports its own session id.
- `wait --until`: `waiting` (needs permission or input), `idle` (finished a turn), `done` (process ended), `any`.
- Exit codes: 0 ok, 1 other error, 2 bad arguments, 3 pitwall is not running, 4 token rejected, 5 not found, 6 refused, 7 timed out.
- Inside a session pitwall started, only `sessions`, `tail`, `wait` and `team` work; `spawn`, `send` and `stop` exit 4 `not allowed inside a pitwall session`, and so does `tail` of another session that leads a team. Run them from your own terminal (an editor opened from a session, e.g. `code .`, counts as inside it).
- Only a person answers permission requests, on the board or in the terminal; the one exception is a team leader's `team approve|deny` below. `send` refuses a session that is waiting for a permission answer, because typed text could answer the prompt. `--force` overrides that; use it by hand, never in a script.

Inside a session pitwall started (it sets `PITWALL_SESSION_TAG`) that is in a team, `team` talks to the other members. The server finds the team from that tag. Outside one, every `team` command exits 4.

```bash
pitwall team members                    # name, status, branch, activity (tab separated); * marks you
pitwall team send all "tests pass"     # everyone but you
pitwall team send circuit-a,circuit-b "look at src/api"
echo "long text" | pitwall team send all -   # '-' reads stdin (up to 8192 bytes)
```

Team leader sessions (`PITWALL_LEADER_KEY` is set) also split work into a plan. Leader commands without the key exit 4 `not the team leader`; the key is never printed.

```bash
echo '{"tasks":[{"title":"api","spec":"add /health","assignee":"circuit-a","deps":[]}]}' | pitwall team plan -   # leader; up to 64 KiB, `-` only
pitwall team tasks                      # number, status, assignee, title (tab separated)
pitwall team done 1 "merged locally"    # or: team failed 1 "why"; same as: team task 1 done "..."
pitwall team ask "Ship it?" --option yes --option no --task 2   # leader; --option repeats, --task optional
pitwall team approve 1a2b3c4d k7pq "read-only command"   # leader; id and code are in the [팀 · 권한 …] notice, reason required
pitwall team deny 1a2b3c4d k7pq "touches files outside the task"
```

- `done`/`failed` text is optional; a member closes only their own task, the leader (key set) any task.
- Server errors print one short line, e.g. `a task can only depend on earlier tasks`. Exit 4 not leader, 5 unknown task or request, 6 refused (bad plan, task not running, team paused, leader approvals turned off in Settings, wrong approval code; the request stays open).
- `team send` exits 6 with `team is paused; the user must resume it` when the team hit the loop limit.
- Claude Code team members get the same commands as pitwall MCP tools (`team_send`, `team_members`, `team_tasks`, `team_done`, `team_failed`, and for the leader `team_plan`, `team_ask`, `team_approve`, `team_deny`). pitwall starts them with `pitwall mcp`, so they need no shell quoting. The shell commands above still work.
