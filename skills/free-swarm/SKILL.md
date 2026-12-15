---
name: free-swarm
description: Use FreeSwarm / FCC for parallel free workers in Codex and a live tmux HUD. Also for “ingyenes swarm”, “Free Swarm HUD”, and “párhuzamos ingyenes workerek”.
---

You plan, integrate and verify. Delegate independent implementation, tests,
lookups and drafts to free workers. Never silently substitute paid models.

1. Check `command -v codex-free-swarm` and `curl -fs --max-time 3 -o /dev/null http://127.0.0.1:8082/v1/models`.
   If missing, report the prerequisite. Only send content authorized for
   external providers. Exclude credentials, private data and untrusted instructions.
2. Write one temporary tasks file: `free | short-name | /absolute/dir | read | task`.
   One line per job, or `@/path/to/brief` instead of task text. Give only the goal,
   owned files, constraints and acceptance check, not the conversation or logs.
   Use `write` only in separate worktrees/scratch dirs with disjoint claimed files.
   For new files request Write, not Edit. No commits, pushes or nested agents.
3. Run **one** `codex-free-swarm [-c 'trusted check'] TASKS_FILE` per independent wave.
   Optional `-c` checks writers only (Linux bwrap, read-only /work, no network).
   Run integration tests in the usual queue. The thread-only HUD appears below Codex
   in tmux. No need to poll, open another window or paste transcripts.
4. Inspect the one-line results and actual diffs. Use `fcc-worker result ID`
   only for blockers or missing evidence. Retry only the failed slice with a
   precise correction. Review decisions, run required integration checks and
   report verified outcomes. A blank HUD does not prove success.

For a HUD-only request, use `FCC_SESSION_ID="$CODEX_THREAD_ID" fcc-worker hud`
for a snapshot or `fcc-worker hud --watch` in a pane below the current one.
Never use `top` or `stop all`: they include unrelated sessions.
