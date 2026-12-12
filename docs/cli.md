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
- There is no command to answer permission requests: only a person answers them, on the board or in the terminal. `send` refuses a session that is waiting for a permission answer, because typed text could answer the prompt. `--force` overrides that; use it by hand, never in a script.

Inside a session pitwall started (it sets `PITWALL_SESSION_TAG`) that is in a team, `team` talks to the other members. The server finds the team from that tag. Outside one, both commands exit 4.

```bash
pitwall team members                    # name, status, branch, activity (tab separated); * marks you
pitwall team send all "tests pass"     # everyone but you
pitwall team send circuit-a,circuit-b "look at src/api"
echo "long text" | pitwall team send all -   # '-' reads stdin (up to 8192 bytes)
```

- `team send` exits 6 with `team is paused; the user must resume it` when the team hit the loop limit.
