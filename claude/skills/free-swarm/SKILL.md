---
name: free-swarm
description: >
  Use when the user says "ingyenes", "ingyen", "free swarm", "ingyenes swarm",
  "free workers", "fcc swarm", "kimi swarm", or asks to run work on free models.
  Splits the task and fans it out to headless Claude Code workers on free models
  (Free Claude Code proxy: Kimi K3.1 Pro on NVIDIA NIM, OpenRouter/Cerebras
  fallbacks) via `fcc-worker`, then verifies the results itself. Also start it
  unasked for mechanical bulk work that needs neither deep reasoning nor real code
  writing (same text edit across many files, lint/frontmatter fixes, lookups).
category: orchestration
---

# Free swarm (FCC workers)

Run a swarm of **headless Claude Code workers on free models** through the local
Free Claude Code (FCC) proxy. The main session stays planner and verifier; the
workers do the bounded, checkable pieces. The main session uses its usual quota.

## Start one without being asked

Owner rule (2026-12-18): when a task needs **neither deep reasoning nor real
code writing** — the same well-defined text edit across many files,
frontmatter/lint fixes, renames, bulk lookups or summaries, docs with a clear
check — start a free swarm yourself instead of doing it inline or asking first.
State the split in one line and launch. Real code writing, tricky logic,
security, money and cross-file design stay with you or the code lane.

## Preconditions (check once, fast)

```bash
systemctl --user is-active fcc-server   # must print "active"
command -v fcc-worker                   # the launcher
```

- Not active → `systemctl --user restart fcc-server`, then re-check.
- `fcc-worker` or the service missing → FCC is not installed on this machine. Say so
  in one line and stop. Never silently substitute paid agents.
- Models, fallbacks and keys live in `~/.fcc/.env` (Admin UI:
  http://127.0.0.1:8082/admin). Never print or echo API keys.

Routing is automatic: `fcc-worker run` refreshes model health (`fcc-diag --auto`) when
the cache is older than 15 minutes. Run it by hand to see the state:

```bash
fcc-worker diag          # add --auto to re-route now
```

It probes each model **directly at its provider** (not through FCC's queue), shows
load, upstream errors and the client-facing success rate, puts the best healthy model
first, and caches the healthy list in `~/.fcc/diag.json`. `fcc-worker run` spreads
workers round-robin over that list — each worker gets a different model/provider, so
one provider's rate limit does not throttle the whole swarm. Pin one with `-m <model>`.
Upstream 429/503 counts are normal on free tiers; act only if the client-facing success
rate drops below ~95%.

## Default protocol: free only

Plan and verify here. Send only authorized, non-secret inputs. Give independent
workers short briefs with owned files and acceptance criteria. Use separate
worktrees for writes. Launch one batch, one row per independent task:

```text
free | routes | /path/to/repo | read | Find the entry point; return file:line
free | docs | /path/to/worktree | write | Update the setup example in README.md
```

Run `fcc-worker swarm --lean -f tasks.txt [-c 'trusted local check']`.
Optional `-c` checks writers only (Linux bwrap, read-only /work, no network).
This waits, retries on free models only and returns one short
line per worker. No paid takeover. Read the actual changes, inspect `result ID`
only for missing evidence or errors, and run integration checks yourself.
Do not use the paid options below unless the user requests mixed mode.

## Optional protocol: mixed mode with paid takeover

1. **Split** the work into independent tasks with **disjoint files/dirs**. State the
   split in one short list before launching. Default 3, max 4 at once
   (`PROVIDER_MAX_CONCURRENCY=4`; more only queues).
2. **Isolate edits.** Workers that edit files run in a git worktree or scratch dir,
   never in a repo's primary checkout. Read-only workers may point at the checkout.
3. **Launch all workers with ONE `fcc-worker swarm` call** (preferred over several `run`
   calls), each task self-contained. Write a task file, one task per line
   `KIND | NAME | DIR | ACCESS | TASK` (`#` lines are comments; TASK is text or
   `@brief.md` for a multi-line brief):
   ```
   # kind | name | dir | access | task
   free   | docs     | ~/wt/a | write | Write the install section of README.md
   codex  | refactor | ~/wt/b | write | @brief-b.md
   claude | auth-fix | ~/wt/c | write | @brief-c.md
   design | landing  | ~/wt/d | write | @brief-d.md
   ```
   ```bash
   fcc-worker swarm -f tasks.txt [-t <seconds>] [-w]
   ```
   Every line is validated before anything starts (a typo launches nothing); it prints
   `KIND NAME ID` per worker. `-w`/`--wait` blocks until all finish, prints each result
   (last 15 lines) and exits 0 only if all are done, else 1. All kinds show in the same HUD.
   **Pick KIND per task:**
   - `free` (free Claude Code) / `codex` (free Codex CLI) — easy, search, mechanical or
     well-scoped work with a clear check.
   - `gpt` (real Codex on the user's own login with most usage left; the same as `codex:auto`) — code writing with a clear
     scope. It runs on this computer and takes no `msg`; without usage left the row starts on Claude and says so.
   - `claude` (real Claude, takes no FCC slot) — hard logic, security, cross-file
     reasoning, or a task a free worker already failed.
   - `server[:MODEL]` (paid Claude on the project's own machine, for repositories with `scripts/server-worker.sh`): takes no
     memory here. Only committed code goes there; `fcc-worker result ID` prints the answer and where the patch was saved.
   - `cloud[:MODEL]` (paid Claude, a cloud session with a machine of its own): code and tests run there, only code that is on
     GitHub. 15 at a time in all windows (`fcc-worker cloud-max [N]`), the rest wait. `-c` is not used: name the check in the task.
     `fcc-worker ship <word> -c "TEST"` then makes one tested and reviewed pull request of a swarm's cloud write jobs, and called
     again it goes on where it was. Add `--merge` only when the user wants it merged; exit 1 names what is not good or was left out.
   - `any` (paid): `cloud` when everything is committed and pushed and Claude trusts the folder; else `claude` here while memory
     allows, otherwise `server`. The default choice for a paid row.
   - `design` (paid: a `claude-auto` worker, or `claude` without an authmux account) — visual/UI work: layout,
     styling, component looks, landing pages, polish. In a swarm it always uses `design`, never `free` or `codex`;
     purely mechanical edits in UI files (renames, bulk text replacement) stay on `free`. `-F off` and `--lean` reject it.
     Put `DESIGN: <path or URL>` lines in the brief to name the reference (a missing local path aborts the swarm).
     With `write` access (Bash required) the worker must save full-page 375px and 1280px screenshots with
     `fcc-worker shots URL DIR` (else one more attempt, then `no-shots`);
     a second read-only Claude reviews them and `VERDICT: FIX` gives one repair round (`fcc-worker result ID` shows
     it). Cost: up to 3 paid Claude runs per row, plus retries. `critic: no verdict` is not a pass, so look at the
     work yourself; `FCC_DESIGN_CRITIC=off` skips the review.

   A single worker: `run`:
   ```bash
   fcc-worker run -n <short-name> -d <dir> -a read|write|"<tools>" -t <seconds> [-m <model>|claude] [-e codex] "<task>"
   ```
   - `-e codex` runs the free attempt as Codex CLI (`fcc-codex exec`, lean
     `~/.fcc/codex-home`: no AGENTS.md, skills, MCP, plugins or hooks) instead of Claude
     Code; same routing, retry and Claude takeover; HUD shows `Codex · <model>`. Codex
     workers take **no `msg`**; stall limit `FCC_CODEX_STALL` (default 300 s).
   - `-m <model>` pinned to a model FCC does not list is rejected at launch.
   - `-a read` (default: `Read,Glob,Grep`) for lookups; `-a write` (`Read,Glob,Grep,Edit,Write,Bash`)
     for edits — only in a worktree/scratch dir. An explicit comma list also works.
   - `-m claude` runs that worker on real Claude (mixed swarm); `-m <provider/model>` pins a
     free model; default is round-robin over the healthy models.
   - **Automatic Claude takeover**: a free worker that times out, goes silent for 150 s
     (`FCC_STALL`), fails, hits a denied tool, claims done without a real tool call, or (write task) claims done but changed no file is
     re-run on Claude automatically (`-F off` disables). The HUD shows "Claude átvette (…)".
   - Never pass or ask for `--dangerously-skip-permissions`.
   - `-t`: 600 for small tasks, 900–1200 for larger ones.
   - The task text names: goal, exact files it owns, files it must not touch, the
     check that proves it done, and "do not commit, do not push".
4. **Wait** — with `swarm -w` this is already done. Otherwise one background wait; never a loop around `fcc-worker status`
   (one `status` costs seconds of CPU, and many windows would run it):
   ```bash
   fcc-worker wait ID|NAME... [-t SECONDS] [--any]
   ```
   It ends when all (`--any`: one) of them are over and prints `ID STATE` per job. Exit 0 = done, 1 = one ended otherwise,
   124 = time-out, 2 = unknown job. Works for local, cloud and server jobs.
   Workers show live in the Claude status line — per worker: model, tool-call count,
   elapsed time and the current step (`⎿ olvas foo.ts`, `⎿ futtat npm test`), with a
   silence warning — and in tmux (`FCC ◯ N fut`).
5. **Collect**: `fcc-worker result <id>` per worker; `fcc-worker log <id>` on failure.
6. **Verify yourself**: read each diff, run the checks. A worker's "done" is a claim.
   Re-run failed / `timeout` / `stalled` / `denied` / `stopped` workers with
   `fcc-worker retry <id>` (add `-m claude` when a free model already failed it).
7. Report: per worker one line (done / taken over by Claude / failed), then what is verified.

## Managing a running swarm

`<id>` may be any unique part of the worker id or name (e.g. `ctl-a`); `all` targets every
running worker.

| Situation | Command |
|---|---|
| See every worker live (all sessions) | `fcc-worker top` — tmux: `prefix + F` popup |
| One-shot overview | `fcc-worker status` |
| Wait for jobs (never loop around `status`) | `fcc-worker wait ID\|NAME... [-t SEC] [--any]` |
| Launch a mixed swarm from a task file | `fcc-worker swarm -f FILE [-t SECONDS]` |
| Launch and wait for all (results printed, exit 0 only if all done) | `fcc-worker swarm -f FILE -w` (`--wait`) |
| Worker goes the wrong way / no longer needed | `fcc-worker stop <id\|all>` (no Claude takeover) |
| Worker needs an extra instruction or a correction | `fcc-worker msg <id\|all> "text"` — delivered after its current tool call; a takeover gets it in the handoff; not for `-e codex`/`codex` workers |
| Free model is too slow or weak for this task | `fcc-worker takeover <id\|all>` — re-runs it on Claude now |
| Re-run a finished/stopped task | `fcc-worker retry <id> [-m claude\|<provider/model>]` |
| Read output / debug | `fcc-worker result <id>`, `fcc-worker log <id>` |
| Providers or models misbehaving | `fcc-worker diag` (add `--auto` to re-route now) |
| Tidy up old runs | `fcc-worker clean [--days N]` |

Act on what the status line shows: a `⚠ … csend` warning that keeps growing, a worker
looping on the same step, or a free worker on a task that needs judgment → `takeover`.
A worker that misunderstood the task → `stop`, fix the brief, `retry` or launch anew.
The user can ask for any of these in plain words ("állítsd le", "add át Claude-nak",
"futtasd újra Claude-dal") — map them to the commands above and confirm in one line.

## Free review (Codex-quota fallback)

When a review is due and Codex is out of quota, run it on the free models before
falling back to a Claude reviewer:

```bash
fcc-worker review -d <worktree> -b origin/main [-t 1200]               # BugHunter (default)
fcc-worker review -d <worktree> -b origin/main -r classic [-f "<focus>"]
```

The default role (`-r auto`) is the GitGuardex BugHunter when gitguardex (`gx`) is installed, else the classic review. BugHunter: `fcc-bughunter` builds the prompt from gitguardex's
`src/review/bug-hunter.js` (installed gx first, `GUARDEX_BUG_HUNTER_JS` overrides), the worker reviews
only the diff, and the same validator decides the verdict: any finding anchored to a changed line, an
unparseable answer or a truncated diff is BLOCKED, as with `gx --gate-review`. A non-clean free review
is confirmed by Claude. `fcc-worker result <id>` ends with the validated findings.

The classic role is read-only (`Read,Glob,Grep` + `git diff/log/show`). The result ends with
`VERDICT: CLEAN` or `VERDICT: BLOCKED`; treat any CRITICAL/HIGH finding as blocking,
verify each finding against the code before acting on it, and use a Claude reviewer
only if FCC is unavailable or its review fails.

## Expectations

- Speed: 1–5 minutes for a small task; free providers throttle (HTTP 503/timeouts) and
  FCC falls back across models automatically.
- Quality: below Claude/Codex. Good for search, summaries, boilerplate, docs, small
  scoped edits with a clear check. Keep architecture, security-critical code and
  ambiguous design in the main session.
- Workers cannot spawn agents (Agent/Task/Workflow are disallowed) and do not commit.

## Swarm guards (brief the coordinator)

- Start each task brief with `fcc-worker brief NAME` to get the skeleton (GOAL, OWNS, DO NOT TOUCH, DONE WHEN, NOTES).
- Give every writing worker an `OWNS:` line listing its files; paths must be disjoint — overlapping or nested paths abort the swarm before any worker starts.
- A cloud write row that builds on others gets a line `AFTER: name[, name]` in its task: it starts by itself, from their changes, when those cloud write rows of the same file are done; in an inline row it must be the first word of the task, and with `OWNS:` too the task goes into a brief file (`@FILE`). Give each cloud write row its `OWNS:` line; two may own the same file only when one comes `AFTER:` the other. Look at the plan with `fcc-worker swarm -f FILE --plan` first: with a cloud row in the file it starts nothing (a file with only free or planner rows is started by it).
- Workers do not run full typecheck/test/build suites; the coordinator runs them once at the end.
- New workers queue automatically while the host is overloaded (1-min load / CPU > `FCC_MAX_LOAD_PER_CPU` (default 2.5) or MemAvailable < `FCC_MIN_FREE_MB` (default 3072)).
- Swarm rules are prepended to every task by default; use `--no-rules` to disable or `FCC_SWARM_RULES_FILE` to supply custom rules. `design` rows also get design rules (`FCC_DESIGN_RULES_FILE` replaces them; `--no-rules` drops both).
