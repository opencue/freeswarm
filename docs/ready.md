# `fcc-worker ready`: problems before a swarm starts

`fcc-worker ready -f FILE [--json] [--net]` reads the rows of `fcc-worker swarm -f` and starts nothing. All problems come at
once, each with the step that solves it.

- **stop** (exit 1): missing folder, NAME, TASK or brief file; for a cloud row: not trusted or signed in (what
  `fcc-cloud doctor` says), uncommitted or unpushed commits, a site on a `SITES:` line that is not on the list; a writing
  `cloud:opus` row without a `MODEL: opus, because …` line (`swarm` refuses it).
- **advice** (exit 0): Sonnet is probably enough for a `cloud:opus` row; a file under `OWNS:` is changed and not merged in
  another worktree touched in the last 24 hours (at most 20 git calls and 1.5 s; it says when not all were looked at).
- Exit 2: wrong use, unreadable file, no rows.

Without `--net` nothing goes over the network: "unpushed" is judged from what the clone knows of `origin`.
`--json` gives `{"ok", "rows", "problems": [{"line", "name", "level", "code", "text", "fix"}]}`.
Test: `bash tests/ready.sh`.
