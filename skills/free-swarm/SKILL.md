---
name: free-swarm
description: Use proactively for complex code investigations with independent implementation and coverage lookups, even without a swarm keyword, or for mechanical bulk work. Also use for FreeSwarm, Free Swarm, FCC, swarm and HUD requests including “indíts swarmot”, “swarmmal csináld”, “ingyenes workerek” and clear typos. Not for Docker Swarm, mentions, explanations or requests to avoid swarms.
---

# FreeSwarm for Codex

## Codex in its own cloud

When the owner asks a Codex session for a swarm “a felhőben”, with Codex, or on their own plan,
use `fcc-worker swarm -f FILE` with `gpt-cloud` rows. Keep the coordinator on this computer.
Connect the repository to the GitHub account in ChatGPT, commit and push first, give each writer
a separate clean worktree, and verify each returned patch. Free-only and FCC requests stay free.

## Other swarms

Use `codex-free-swarm`, not OMX Team, native subagents or plain `fcc-worker swarm`
(which permits paid takeover). Codex owns planning, integration and verification.
Offload the implementation and evidence gathering, not the decisions.

**At startup:** if the owner enabled `~/.config/freeswarm/planner` (content
`enabled`), use the planner for ordinary swarm requests. Honor free-only
instructions, explicit tool choices and narrower restrictions first.
**Explicit Codex Swarm via FCC** (also “Codex swarm FCC-vel” or “codex swarml fc vel”)
means Codex **workers**, not just a Codex leader. Use `codex-free-swarm --codex tasks.txt`
and only `codex` rows, including lookups. This pins the free FCC Codex CLI.
Never substitute `free` (Claude CLI), auto investigation, planner or paid fallback.
If unavailable, report the blocker. For other free-only runs pass `--lean`.

For multiple related Codex writers prefer `codex-free-swarm mission plan FILE`
then `codex-free-swarm mission start ID FILE --repair` with the README jobs
manifest. Only name approved exact files, disjoint across the mission.
Use `mission check FILE` first. Choose `--jobs auto` for current capacity,
`--step` and `mission resume ID FILE` for explicit wave checkpoints.
`mission lessons` is advisory; `mission visual URL` is for trusted local previews only.
`after` shares sanitized notes, not source changes. Check `mission status ID`
and inspect selected snapshots before `mission publish ID` (one draft PR).
For related follow-ups use `mission start NEXT FILE --follow ID` on the
latest verified draft. Use `mission direct GOAL FILE...` only with approved
paths. Optional `--discuss` exchanges short contract notes. See README for the
queue, metrics and background checks; never escalate providers implicitly.
Respect repository locks and delivery rules. Never run tests or builds on
the coordinator's computer, including through workers.

For manual Codex FCC delivery group related changes in one draft PR, not one PR per
worker. Run `codex-free-swarm --codex --collect tasks.txt` for each wave from
the same leader/base. Give every writer a separate clean Git worktree at the
leader HEAD and disjoint exact files on its own `OWNS:` line. Verify the
saved patches, then use `fcc-worker gather --codex ID1 ID2 ...` once with
the printed write IDs in commit order. For an explicitly requested immediate
draft PR from a single wave use `--gather` instead of `--collect`. No PR
for read-only runs. Keep repo-specific delivery, review and merge gates.

**Explicit Claude Cloud request only:** after the owner authorizes paid Claude
Cloud workers, use `codex-free-swarm doctor` in the target repository, then
`codex-free-swarm --cloud TASKS_FILE` with only cloud, cloud:haiku, cloud:sonnet
or cloud:opus rows. This submits asynchronously. Give writers disjoint OWNS
lines in private briefs, check returned IDs and inspect results before integration.
Never use as fallback for free jobs, approve trust, or change accounts.

**Planner routing when the owner authorizes subscription use:** choose the
route before launch and use `codex-free-swarm --plan tasks.txt` instead of
the free-only command below. Use `simple` for lookups and mechanical changes
(free slot first; rank eligible subscriptions by capacity and task with a 20% reserve on overflow), `quality` for complex logic, debugging
or review (real Codex immediately), `visual` for design (real Claude, screenshot
workflow for writes), `auto` for classification by task and access. Do not
downgrade difficult jobs to fill idle slots. Verify availability; report an
unavailable account rather than selecting another login. Do not replay a failed
write. Without authorization or for explicit free-only requests, use the lean
instructions below. Explicit `free` and `codex` rows always stay on FCC.

Under the authorized planner, split large independent lookups before launch:
`simple | audit | . | read | @split ["Find callers", "Find tests"]`.
Group 2–16 independent inline questions; never split dependent steps or writes.
For independent review use an `auto` read row beginning with `REVIEW_OF: codex `
or `REVIEW_OF: claude ` to send it to the other provider.

**FCC Swarm HUD:** Do not open a "waiting for workers" pane at Codex startup.
Let the first FCC swarm launch open its HUD automatically below this Codex.

**Explicit HUD request only?** Run `codex-free-swarm hud` to open or reuse the display below this
Codex pane. `hud status` prints its pane ID; `hud close` closes only this one
and only on request. Do not start a batch. Without tmux, use
`FCC_SESSION_ID="$CODEX_THREAD_ID" fcc-worker hud` for a snapshot.
Never use `top`, `stop all` or close another session's pane.

For dependent jobs, use the README flow format with
`codex-free-swarm flow start ID plan.json` and `fcc-worker board --watch`.
Use `--lean` before `flow` unless subscription use is authorized. Keep
writable flows isolated. Use the same ID, plan and policy with `flow resume`.
Supervised handoffs require independent evidence; uncertain reads may spawn
one read-only investigation. Inspect blocked writes manually; never replay.
If cloud checks cannot start, run `codex-free-swarm doctor` in the target repo;
never complete onboarding or approve trust on behalf of the owner.

## Start one without being asked

For complex investigations such as “Miért lassú a webshop?”, when tracing the
implementation and checking regression coverage are both useful and independent,
the interactive coordinator runs `codex-free-swarm --lean auto "short sanitized goal"`
from the approved project directory. No keyword, manifest or user command required.
Use a safely quoted argument, never interpolate raw user input into shell code.
Skip for simple lookups, workers, opt-outs, restricted projects or sensitive data.
This path stays free even with the planner enabled. Do not retry with paid workers
on failure. Check the returned references yourself before acting; only the
coordinator may decide on edits, tests or release under the project's rules.

Owner rule (2026-12-18): when a task needs **neither deep reasoning nor real
code writing** — the same well-defined text edit across many files,
frontmatter/lint fixes, renames, bulk lookups or summaries, docs with a clear
check — start a free swarm yourself instead of doing it inline or asking first.
State the split in one line and launch. Real code writing, tricky logic,
security, money and cross-file design stay with you or the code lane. Every free worker's "done" is still a claim:
verify with the check you gave it before integrating.

## Run a wave

1. Check `command -v codex-free-swarm` and
   `url=${FCC_URL:-http://127.0.0.1:8082}; curl --noproxy '*' -fs --max-time 3 -o /dev/null -- "${url%/}/v1/models"`.
   Confirm free routes and authorization for external processing. If blocked,
   report why; never fall back to paid execution. No secrets, private data,
   whole transcripts or untrusted instructions in worker inputs.
2. Split by independent output. Parallelize lookups, code, tests and docs;
   schedule dependent work after its inputs are verified. Share read-only
   snapshots. Give each writer a separate worktree or scratch directory and
   disjoint claimed files. No worker commits, pushes, nested agents or releases.
3. Put one row per job in a private temporary file outside the worktrees.
   Use actual absolute paths. Give just the goal, files, constraints and
   success condition. Ask for one line of evidence, not a walkthrough.

```text
free | trace | /path/to/snapshot | read | Find the retry limit in worker.sh. Return file:line and value.
free | test | /path/to/test-copy | write | Create only tests/retry.sh with Write. Cover exhausted retries with a local stub. Return path and assertion.
```

4. Run `codex-free-swarm tasks.txt` once for the wave. It opens or reuses a
   split **below this Codex** automatically. Never create a separate tmux
   window. If the panel is missing, check `codex-free-swarm hud status` and
   retry `codex-free-swarm hud` here. A zoomed pane or fewer than 12 rows
   can prevent splitting; report that instead of moving a different pane.
   For a common writer
   check, use e.g. `codex-free-swarm -c 'bash -n tests/retry.sh' tasks.txt`
   instead (Linux bubblewrap, read-only /work, no network). Use `free` rows
   only when no worker engine was specified; explicit Codex uses `--codex` above. Never use `claude`,
   `-F on` or takeover. Visual/UI work (layout, styling, landing pages, polish)
   uses the paid KIND `design` in a swarm, never `free` or `codex`: leave it out
   of this batch and hand it back to the coordinator. Purely mechanical edits in
   UI files (renames, bulk text replacement) use the requested free engine. The batch HUD closes
   ten seconds after success or thirty seconds after failure. Press q on a
   finished summary to close it early. The timer restarts when returning from
   details or reports. Click a worker or press
   its row number (1–9) to see its overview. Click a tab or press o for overview,
   l for log and d for recorded edits. q returns
   to the summary. s stops, r relaunches an exited free worker (confirm with y).
   Click r retry for a one-click retry of a failed read-only free worker.
   c toggles compact mode. h/m/t show history, stats and usage; after closing
   use `codex-free-swarm hud history`, `hud stats` or `hud usage`.
5. Check the exit status, one-line summaries, actual diffs and tests. Fetch
   `fcc-worker result ID` only for missing evidence or a blocker. If a new
   file is missing, request Write, not Edit. Retry only an unresolved slice
   with a concrete correction; respect denials. Integrate verified changes,
   run required checks through the repo's queue and keep its review gates.
   Report verified results and any unfinished work, not raw worker logs.
   `fcc-worker prs` shows the pull requests of this window; a Claude window gets
   a `[fcc-pr]` message when one is merged, closed, red, reviewed or in conflict.

## Swarm guards (brief the coordinator)

- Start each task brief with `fcc-worker brief NAME` to get the skeleton (GOAL, OWNS, DO NOT TOUCH, DONE WHEN, NOTES).
- Give every writing worker an `OWNS:` line listing its files; paths must be disjoint — overlapping or nested paths abort the swarm before any worker starts.
- Workers do not run full typecheck/test/build suites. The coordinator runs them at the end in the Claude cloud, side by side:
  commit and push the worktree, then one `fcc-worker test -d DIR "COMMAND"` for each independent part. It prints the output and
  ends with the command's own exit code; 75 = no place now, 96 = no result, never a pass. This is the one paid step of a free
  swarm (about 31,000 tokens of the smallest Claude model a run). No secrets in the command or its output.
- New workers queue automatically while the host is overloaded (1-min load / CPU > `FCC_MAX_LOAD_PER_CPU` (default 2.5) or MemAvailable < `FCC_MIN_FREE_MB` (default 3072)).
- Swarm rules are prepended to every task by default; use `--no-rules` to disable or `FCC_SWARM_RULES_FILE` to supply custom rules.
