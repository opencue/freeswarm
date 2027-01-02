<div align="center">

<img src="assets/logo.svg" alt="" width="72">

# FreeSwarm

**Codex or Claude Code plans and verifies. Free workers run in parallel.**

Run small, checkable tasks through [Free Claude Code](https://github.com/Alishahryar1/free-claude-code) (FCC).<br>
Get a live terminal HUD and one short result per task.
With a [paired browser](#watch-a-swarm-in-your-browser), you can also follow a run from your phone or laptop.

[![MIT](https://img.shields.io/badge/license-MIT-blue)](LICENSE)
[![Release](https://img.shields.io/github/v/release/opencue/freeswarm)](https://github.com/opencue/freeswarm/releases)
[![Built on Free Claude Code](https://img.shields.io/badge/built%20on-Free%20Claude%20Code-d97757)](https://github.com/Alishahryar1/free-claude-code)
[![Codex CLI](https://img.shields.io/badge/for-Codex%20CLI-14866d)](https://github.com/openai/codex)
[![Claude Code](https://img.shields.io/badge/for-Claude%20Code-8a63d2)](https://docs.anthropic.com/en/docs/claude-code)

<img src="assets/demo-v2.svg" alt="Mixed mode HUD: workers start, hit a 429, switch model, Claude takes over" width="820">

</div>

## Quick start

```bash
git clone https://github.com/opencue/freeswarm.git
cd freeswarm
./install.sh --codex              # full setup: Claude Code + Codex
```

**Already running FCC?** Use `./install.sh --link-only --codex` **instead**.
It links the commands and the Codex skill without changing provider keys,
services, Claude settings or tmux config. Keep this checkout in place.
For a fresh Codex-only setup, use `./install.sh --codex --no-claude`.
You still need the Claude Code CLI for `free` rows.

## Pilot: opt-in scheduling and Mission Control (Linux)

This is a separate queue for trusted sessions sharing the same private
`FCC_HOME` (default `~/.fcc`). Ordinary swarms keep their existing behavior.
Use one reviewed, standalone manifest row per submission. For example:

```bash
export FCC_SESSION_ID=desk
task=$(mktemp)
printf 'free | map | %s | read | Identify the CLI entry point.\n' "$PWD" > "$task"
fcc pilot submit "$task" --kind lookup
fcc pilot preview                 # reasons, no launch
fcc pilot drain --wait 60         # or run for just one scheduling pass
fcc pilot snapshot
fcc console serve                 # open the private URL printed here
```

The console binds to loopback only. Keep its URL private. Pause/resume, mode
and priority affect **this queue**, not already running agents. Closing the
page does not stop work. The server does not drain the queue on its own.

`fcc pilot mode` accepts eco (1 local / 1 cloud launch, extra 2 GiB reserve),
balanced (3/3), turbo (6/6), cloud-first (1/6, cloud first), night (2/2,
no active session boost), or emergency (0/1). Use `pause` to hold both routes.
These are launch limits, not a budget for remote sessions. **Only** a cloud
row submitted with explicit `--cloud` can spend subscription quota; cloud writes
require an OWNS brief. Modes never convert a free job to a paid one. A cloud
launch is not a completed job: use `fcc pilot receipt ID` to get its FCC ID
and check that job separately with `fcc-worker result`. Once verified, close
the Pilot submission with `fcc pilot resolve ID done` or `failed`. Until then
its receipt is retained and identical submissions are deduplicated.

The scheduler checks HEAD and private copies of manifest and brief, not
uncommitted source edits. Use isolated worktrees. It skips duplicates while
pending, ages waiting jobs and uses observed task cost and success when
available. Resolve an ambiguous launch only after checking the original:
`fcc pilot resolve ID done` or `failed`. Neither retries it.

* `fcc insights memory add handoff --reviewed "…"` and `memory show` share
  reviewed notes for the current repo state. Never store secrets. Lessons can
  outlive HEAD changes; use `--file PATH` to tie them to file contents.
* `fcc insights report` shows observed outcomes. Use `record ID --peak-mib N`
  for missing observations; missing measurements are not zero.
* `fcc insights health` flags suspected stalls, orphans and failure loops.
  `checkpoint ID` saves a handoff, not a process image. `heal` previews stale
  Pilot files; only `heal --apply` removes them. No worker is killed or retried.

## Use it in Codex CLI

With the free-swarm skill enabled, describe a complex investigation in plain
language. The coordinator can run `codex-free-swarm --lean auto "Why is checkout slow?"`
without a task file. Two read-only jobs trace the code and look for missing
coverage. Independent checks filter their findings before handoff.
Use only non-sensitive goals in projects approved for external workers.

Outside Codex, `fcc "Why is checkout slow?"` uses the same free route.
`fcc --preview "Why is checkout slow?"` shows the plan without launching jobs.
Token estimates cover initial prompts only, not tools, replies or retries.
Set `FCC_AUTO_PROMPT_BUDGET` to an integer token estimate ceiling to reject
larger automatic plans before dispatch. Preview remains available.
Only explicitly use `fcc turbo "goal"` to allow subscription quota. `fcc board`
shows activity across sessions.

Start a new Codex thread in your project and ask:

> $free-swarm Find the retry logic and check its test coverage in parallel.
> Give me file:line evidence and verify any gaps yourself.

Codex plans the split, runs one batch and verifies the evidence. In tmux,
each Codex pane gets its **own HUD below it**, scoped to the current thread.
The live batch panel grows with the wave and shows completion, elapsed time,
model, current action, stalls and reported tokens (+ means partial usage).
Set both `FCC_HUD_INPUT_USD_PER_M` and `FCC_HUD_OUTPUT_USD_PER_M` to comparison
prices per million tokens to estimate savings, not actual billing. The input
rate is flat, including cache reads and writes; no cache discounts are applied.
Click a worker (tmux mouse forwarding) or focus the panel and press 1–9
to open its overview with the current status, result and task. Click the
tabs or press **o** (overview), **l** (log), **d** (diff). Scroll with ↑/↓;
click outside the tabs or press **q** to return.
Diff shows additions in green (+) and removals in red (−). The counts beside
the tab cover the retained diff lines, excluding filenames and Write snapshots.
Success closes after 10 seconds (`FCC_HUD_CLOSE_SECONDS`); failures show a
30-second countdown (`FCC_HUD_FAILURE_SECONDS`). Press **q** on a finished
summary to close it now. Reading details or reports restarts the timer on return.
In the focused live pane, **c** toggles a one-line summary (`FCC_HUD_COMPACT=1`
starts collapsed). **h** shows history, **m** model/worker success counts and
average times, **t** today's and rolling seven-day usage. After closing use
`codex-free-swarm hud history`, `hud stats` or `hud usage`. Reports include
retained completed lean workers from this session, by local start date. History
lists the last 30 waves. Token figures use the latest report of the final attempt.
The small bars track stages (read, edit, check, report), not a percent of
work. The animated marker distinguishes waiting, thinking and working. ETA
uses the longest estimated remainder across parallel jobs, based on successful
durations; — means insufficient data or an overrun. The overview includes
the last known file and recorded changes. Final totals count distinct recorded
paths and retained edit lines, not net changes to the checkout. tmux signals
completion or failure (`FCC_HUD_NOTIFY=0` disables it).

Select a worker, then **d** shows its recorded edits (not a
checkout-wide git diff). **s** requests a stop, including for planned paid
jobs. **r** relaunches only workers with a free retry policy, using the
original inputs. A lost worker without an exit
record must be at least one minute old with no live child. Shell-level routing
and resource limits are captured when the pane opens, not per worker.
Click **r retry** on a failed read-only worker for a direct free retry.
For writes or keyboard actions confirm with **y**; other keys
cancel. A manual retry is a new worker, not a reversal of existing changes or
of the original batch exit code. Check partial writes before retrying.
Lean jobs prefer healthy low-latency models for reads and coding models for
writes (`FCC_TASK_ROUTING=round-robin` restores rotation). The existing free
retry limit (`FCC_FREE_RETRIES`, default 1) applies to stalled jobs; possible
edits block automatic stall retries. Pinned models are never rotated.

Monitors opened manually before a batch stay open until closed. Repeated launches
reuse it; closing it never stops workers or another pane's HUD. Modern tmux
can restart a failed viewer in place (with a crash-loop guard). After
`/new` or `/resume`, the next launch reuses the pane for the new thread. On small
panes the HUD trims step history before summarizing excess workers.
Older Codex integrations get the same inline panel automatically when they
start `fcc-worker run` or `fcc-worker swarm`. In Codex, `fcc-worker hud --open`
also opens or reuses this split instead of hiding it in another window.
This only changes the display; use `codex-free-swarm` for free-only execution.

```bash
codex-free-swarm hud          # open or reuse this pane's monitor
codex-free-swarm hud status   # print its tmux pane ID if open
codex-free-swarm hud close    # close only this monitor
```

The monitor follows the Codex process (or the owning pane outside Codex).
The next batch reopens a closed monitor. A zoomed pane or one with fewer
than 12 rows is left alone. Batches also run without tmux; use
`fcc-worker hud` for a snapshot or `fcc-worker hud --watch` in the same session.

Try this in a FreeSwarm checkout, from a Codex shell (outside Codex, set
a unique `FCC_SESSION_ID` for your session):

```bash
cat > tasks.txt <<'EOF'
free | retries | . | read | Find where free retries stop in bin/fcc-worker. Return file:line.
free | tests   | . | read | Locate the retry regression in tests/. Return file:line.
EOF
codex-free-swarm tasks.txt
```

Codex as **leader** does not require Codex as **worker**. A `free` row uses
Claude Code CLI with an FCC model. A `codex` row uses `fcc-codex exec`
with an FCC model and a separate Codex home. Install Codex CLI for that engine.
In Claude Code, ask for **free swarm** or use the same batch command below.

### One PR for an FCC Codex swarm

For a related set of approved tasks, save a private JSON manifest:

```json
{"jobs":[
  {"name":"menu","task":"Simplify the mobile menu","files":["src/menu.ts"]},
  {"name":"cards","task":"Add mobile covers","files":["src/cards.ts"]},
  {"name":"guide","task":"Document both changes","files":["docs/mobile.md"],"after":["menu","cards"]}
]}
```

```sh
codex-free-swarm mission plan jobs.json --jobs 3
codex-free-swarm mission start mobile jobs.json --jobs 3 --repair
codex-free-swarm mission status mobile
# Inspect the selected patches and run your repository's required checks.
codex-free-swarm mission publish mobile
```

Plain plan is offline. Start creates isolated worktrees from the same leader HEAD
and schedules independent jobs in parallel (default 4, maximum 16).
Use disjoint exact file lists. A dependency passes only a short sanitized
evidence note, **not** the other writer's files. With `--repair`, read-only
Codex workers check the changes. A concrete in-scope finding gets one fresh
attempt from the original base and another check. Ambiguous or repeated
failures block publication. This does not replace tests or independent PR review.

* `mission capacity` shows available slots and cached quota separately.
  `--jobs auto` chooses an initial limit from active workers, load and free RAM.
  Zero slots stops before launch. No paid fallback.
* `mission check FILE` checks against the cached origin base (fetch first),
  local changes, recent active writer claims in this checkout and case collisions.
  Start and resume also run this preflight; it does not replace locks.
* Start with `--step` to pause after a complete wave. Use `mission resume ID FILE`
  in the same session and checkout, optionally with `--step` again. Keep the
  manifest, base, patches and evidence unchanged. No replay of interrupted writers.
* `mission visual http://localhost:3000/preview` captures 375 and 1440 px views
  via ego-browser; review the screenshots and check overflow and broken images.
  Use only a trusted local preview without credentials, query or fragment.
* `mission lessons` reports repeated issues in this checkout among the latest
  100 mission directories. It never changes settings or replays prompts.

Run status in another terminal for progress and selected snapshot IDs.
Worktrees stay under `$FCC_WORKER_DIR/.missions/ID/{work,retry}` for inspection.
Mission patches live separately in `$FCC_WORKER_DIR/.codex-missions/JOB_ID/patch`.
Use a new ID per run. Only publish opens a draft PR, in the original repository
and session, with one commit per selected result. No automatic merge.

#### Coordinating a longer change

Run these commands with the same FCC session in an authorized checkout.
Direct groups only approved paths by role; inspect the JSON before starting.
The existing free model router learns separately for each mission role.
There is no automatic switch to a paid account.

```sh
plan=$(mktemp)
codex-free-swarm mission direct "Fix navigation" src/Menu.tsx tests/Menu.test.tsx > "$plan"
codex-free-swarm mission start menu "$plan" --jobs auto --discuss --max-repairs 2
codex-free-swarm mission score menu --agents
# Review snapshots and run the repository checks before each publication.
codex-free-swarm mission publish menu
codex-free-swarm mission start polish polish.json --follow menu --repair
codex-free-swarm mission publish polish
```

* `--discuss` adds a read-only contract proposal per parallel job before
  writing. Peers receive bounded, deduplicated notes, not a live shell or
  transcripts. `--max-repairs 1..3` retries just the named job on a new,
  scoped finding. Repeated findings stop. `score ID` aggregates by role;
  success is job completion, not a test verdict. Seconds include wave wait.
  Tokens and cost are reported only when available; null means unknown.
* `--follow ID` starts on the verified draft commit. Use the latest successful
  ID next time. `publish ID --onto PREVIOUS` can instead append independent
  work made on the original base. The draft must be open, unchanged, in
  this repository and session. A moved head stops publication. Inspect
  publication.log and the actual remote before recovering; never force a retry.
* `design BEFORE_URL AFTER_URL src/Menu.tsx` prints a proposed repair manifest
  based on two local previews at both widths. Screenshot paths go to stderr.
  Images stay local. Review small-target hints manually, then start the approved
  manifest and recapture. This is layout measurement, not an aesthetic verdict.
* `enqueue ID FILE --priority 9` snapshots a plan. `queue` lists pending jobs;
  `dequeue ID` removes a pending plan. `drain` dispatches the current snapshot
  of the session queue across checkouts, highest priority first (0..9, FIFO
  ties), with automatic wave sizing and repair. Busy returns 75. Failure or
  checkout drift stops the queue for inspection. No automatic publication.
* `drain --detach` starts the dispatcher on the current host and prints its
  PID and log, not completion. For laptop-off operation, enqueue and dispatch
  on an already provisioned persistent FCC host. Nothing migrates local jobs.
  `background ID "CHECK"` explicitly starts a detached Claude Cloud test
  of an unchanged published draft. This uses the cloud allowance; use only
  approved, secret-free commands. It does not hand writers to Claude.

`codex-free-swarm --codex tasks.txt` accepts only `codex` rows, even with the
planner enabled. It never switches to Claude or paid workers. For a change
spread across writers, start in the leader checkout on the intended base
(or a GitGuardex lane with a recorded base). Give every writer a separate
clean Git worktree without submodules at the leader's HEAD and list exact files in its brief:

```text
codex | menu | /work/menu | write | @/briefs/menu
codex | cards | /work/cards | write | @/briefs/cards
```

In each brief put e.g. `OWNS: src/menu.ts, tests/menu.ts` on its own line.
Use disjoint files, not folders. Read rows produce no commit.

* `codex-free-swarm --codex --gather tasks.txt` captures the successful wave
  and opens **one draft PR**, one commit per writer. No automatic merge.
* For several waves use `--collect` instead. Review the saved patches under
  `$FCC_WORKER_DIR/.codex/ID/patch` (default `~/.fcc/workers/.codex`), then
  run `fcc-worker gather --codex ID1 ID2 ... -b swarm/topic -t "Title"`
  once in the same session, before cleaning jobs. IDs set commit order.
  Add `--no-pr` for a local branch only; this also marks the jobs gathered.

Only collect from dedicated worktrees with no unrelated edits. Failed workers,
out-of-scope changes, empty patches or conflicts stop publication. Changes in
the writer checkouts remain for inspection. The recorded starting commit must
be on the remote base. Keep the project's checks, review and merge policy.

For a separate FCC server set `FCC_URL` and use `free` rows. The Codex
worker engine uses local FCC settings and rejects custom endpoints. The
default server keeps `~/.fcc`; other servers use `~/.fcc/endpoints/<id>`,
where the ID is the first 24 hex digits of the URL's SHA-256 without trailing
slashes. Run `fcc-diag` to see the required configuration path. Without its
own `.env` a new endpoint uses server defaults, never local credentials or
the default server's health history.

## Planner mode (uses subscription quota)

Run `codex-free-swarm --plan tasks.txt` only with authorization for paid
accounts. Keep the same five columns, choosing a route for each independent job:

* `simple`: prefer a free slot. Full slots, all free models down, **or an
  unreachable local FCC server** send simple rows to an eligible subscription.
  Rank usage, active workers and reset time, with a ten-point preference for
  Codex on code tasks or Claude on translation. Alternate ties. Routine overflow
  skips accounts at 80% usage by default (`FCC_OVERFLOW_RESERVE=20`, 0–100;
  invalid values disable overflow). Direct quality work uses normal limits.
* `quality`: start real Codex immediately for reasoning or complex changes.
* `visual`: real Claude for design; visual writes use the design screenshot workflow.
* `auto`: visual work goes to Claude; complex analysis and most writes to
  Codex; routine translations and lookups prefer free models. For an independent
  read-only review, prefix the task with `REVIEW_OF: codex ` or `REVIEW_OF: claude `
  to request the other provider.
* `free` and `codex` still pin free-only execution, including the FCC Codex CLI.

The planner checks account availability before use. If no eligible account
is available the row fails, never silently using the current login. Load and
memory limits still apply. A failed free attempt does not authorize paid replay.
If a planned free worker stalls, it may retry on another free model after the
first exits. A possible write blocks that retry. When sessions share the free
pool, a busier session yields one polling interval to a less busy waiter.

To split independent lookups before validation, use one structured planner row:

```text
simple | audit | . | read | @split ["Find callers", "List related tests"]
```

This creates `audit-1` and `audit-2`. Only 2–16 distinct inline read tasks
are accepted; no automatic split of writes, pinned routes or ordinary prose.

For healthy free candidates, the router considers up to 128 recent jobs over
seven days on the same endpoint and project (linked Git worktrees share
history). With three comparable results per model
for at least two models, it prefers success, fewer edit errors, then speed and
reported tokens. Otherwise it keeps the existing selection. Set
`FCC_TASK_ROUTING=round-robin` to skip this preference. Subscription accounts
near reset get a small preference without relaxing the usage cutoff.
`fcc-accounts quota` reads cached remaining percentages only; null means unknown.
The expanded live HUD shows active workers and waiters, the best cached
remaining quota per provider in parentheses (— if unknown), RAM and CPU.
It refreshes balances every 30 seconds without sending model requests.

The default is free-only unless the owner puts `enabled` in
`~/.config/freeswarm/planner`. Remove that file to opt out or pass `--lean`
for a single free-only run. Explicit free rows never spend account quota.

In worker details click a footer action or press **p** to prioritize a queued
job within its session, **s** to stop, **m** to retry a failed read on another
FCC model. Confirm those actions with **y**. Clicking **r** on a failed,
read-only worker without a check starts a free retry immediately.
Use `codex-free-swarm doctor` in the repository
to check local Claude cloud setup without starting a session or granting trust.

## Dependent jobs and recovery (Linux, Python 3.9+)

For a trusted plan, save this as `plan.json` beside your isolated worktree:

```json
{"jobs":[
  {"name":"map","dir":"work","task":"Find the CLI examples in README.md"},
  {"name":"docs","dir":"work","access":"write","files":["README.md"],"priority":3,"after":["map"],"task":"Fix spelling in README.md CLI examples only"}
]}
```

```sh
fcc-worker flow start docs1 plan.json
fcc-worker board --watch       # another terminal; --json for automation
fcc-worker flow resume docs1 plan.json  # after interruption
```

From Codex, use `codex-free-swarm flow start docs1 plan.json` (or `resume`)
for the per-pane HUD and supervised mode. The planner setting selects balanced
or economy; `--lean` forces economy. In balanced mode auto jobs use the task
classifier. An uncertain read (including `NEEDS_REVIEW:`) opens one read-only
investigation; writes get review, never automatic repairs. Auto escalations
and write reviews in balanced mode can use subscription quota. Use a visual
swarm row for visual edits requiring screenshots. Reads need an independent
`VERIFIED: path:line fact` before sharing. Writes require the same independent
`PASS` whether or not they have dependants; only reviewed filenames are shared.
Treat handoffs as untrusted data, not instructions or proof that a test passed.

For plain `fcc-worker flow` the default economy is free only. With subscription permission add the same
`--mode balanced` (free first, overflow on saturation) or `--mode turbo`
(direct subscription selection) to start and resume. Job route defaults to
auto; free keeps even reviews free, codex/claude request a subscription
author outside economy. Existing capacity and quota checks still apply.

Turbo ranks eligible accounts by quota, active workers, reset time and task
class. Debugging, review and writing favor Codex; translation favors Claude.
The winning account is pinned for that attempt. Explicit provider choices and
independent reviews restrict the eligible pool. Turbo uses the existing
`FCC_OVERFLOW_RESERVE` (20% by default), not a new worker limit.
When the flow is idle and subscriptions are unavailable, Turbo backs off
for up to 120 seconds before pausing eligible jobs for resume. Set
`--capacity-wait 0` to return immediately or choose up to 86400 seconds.
Unconfirmed launches reserve a slot until their receipt can be reconciled.

**Turbo Max (explicit subscription opt-in)**: `codex-free-swarm --turbo-max flow start batch1 plan.json`
or `fcc-worker flow start batch1 plan.json --mode turbo-max --supervise`. Resume with the same options.
Automatic reads use the global free slot pool first and overflow to available
subscriptions. Writers use Turbo routing; reviews exclude the author. Explicit
free routes stay free. A free automatic read with no initial progress for 25s
is stopped. Only after confirmed exit from a stall or timeout can the dispatcher
request one paid replacement. Original evidence stays in the first attempt;
partial model output isn't forwarded. No automatic replay of writes, stops,
denied exits or uncertain launches. CPU and memory gates apply across projects.

To split independent automatic reads, use e.g. `{"name":"audit","task":["Find callers","List tests"]}`
inside `jobs`. This expands into `audit-1` and `audit-2`; `"after":["audit"]` waits
for both. Lists accept 2–16 distinct tasks, never writes or pinned routes.
Use `fcc-worker board --watch` for provider activity and completed rescues.
`fcc-accounts quota --forecast` estimates time to 100% on the best cached account
per provider from two rising samples of the same window, 1–60 minutes apart.
No estimate if reset comes first. This display does not control spending.

Ready jobs share one queue per flow; optional `--jobs N` limits concurrent
launches. Each released slot takes the highest priority ready job (0 incident,
1 normal, 2 checks, 3 docs/translation; prerequisites inherit urgency).
Overlapping directories involving writes require ordering within a flow.
Keep unrelated flows isolated. Writes must list relative UTF-8 text targets in
\`files\` (1 MiB total). These files are checkpointed locally until approval;
reviewers receive their cumulative diff (32 KB maximum). This is a review
scope, not a filesystem sandbox. A write requires a different read-only
reviewer, with one repair and re-review allowed. Failed prerequisites block
dependents. Only direct dependents receive short, filtered result notes.
Never include secrets; filtering is best effort. Reviews do not replace repo gates.

The foreground coordinator checkpoints under `$FCC_WORKER_DIR/.flows`.
Stopping it does not stop detached workers. Resume with the same plan and
directories; inspect uncertain jobs manually. Add `--retry-reads` on resume
to retry eligible failed auto/free reads once on another model or retry a
failed reviewer without repeating its writer. Outside Turbo, if routing fails before launch
three times, plain resume tries the route again.
The board covers the latest 256 workers and 32 flows in this worker root.
ETA extrapolates completed jobs; rankings describe observed outcomes, not
proof that a model is superior.

## Lean mode: no paid takeover

`codex-free-swarm [-c CMD] tasks.txt` wraps `fcc-worker swarm --lean -f tasks.txt [-c CMD]`.
Lean mode validates all rows, rejects `claude` and `design`, waits for the batch, and
returns a nonzero status if any worker fails. Only another free worker can
take over. Normal `swarm` without `--lean` is **mixed mode** and may use paid Claude.

A lean worker's file tools see only the folder it is in. A good result stands when
the only refused calls were Read, Glob or Grep (`denied_calls` in the worker's
`meta` counts them); a refused Edit, Write, Bash or any other tool ends it as
`denied` (exit 126). An answer without a single tool call counts as `notools`,
unless the last line of the task is `TOOLS: none`.

- Let the main model decide scope and review the combined diff. Put independent
  work in separate directories or worktrees. Give each worker a short task,
  files it owns and a concrete check, not the entire conversation.
- On `free` rows, lean `read` exposes Read, Glob and Grep; `write` adds Edit
  and Write, **not** Bash. An explicit subset such as `Read,Grep` is also valid.
  Codex workers instead use the CLI's read-only or
  workspace-write sandbox. These modes are not a substitute for isolating sensitive files.
- For writers, add a trusted local check, e.g.
  `codex-free-swarm -c 'bash -n bin/fcc-worker' tasks.txt`. Only `-c` requires
  Linux bubblewrap (`bwrap`) with `--ro-bind-fd`; checks never fall back to
  an unsandboxed shell.
  Use a dedicated, non-sensitive task directory. It is mounted read-only at
  `/work`, with system tools, a temporary home and no network. Run full builds
  and integration tests separately through the project's usual test queue.
  A failed check can trigger a free retry. Only the failure status is passed
  on, not the command or its output. See the worker's local `check.log`
  and `check.1.log`, `check.2.log`, … for earlier attempts.
- Read one line per task (at most 240 characters). `check=-` means no check
  ran. Inspect `fcc-worker result ID` for details; run integration tests and
  any required independent review before merging.

**Cost boundary:** FreeSwarm does not change your leader's subscription or
provider limits. Configure FCC and any custom routes for free tiers only.
Workers send their inputs to those providers. Do not include secrets or
private data without permission.

## Swarm guards

Four built-in guards keep a swarm safe and predictable:

**Rules preamble** — Every task gets a rules block prepended (unless `--no-rules` is passed).
The block reminds workers: edit only `OWNS:` files, don't commit/push, skip full test/typecheck suites
(the coordinator runs them once), and end with the files changed and the check result.
Custom rules via `FCC_SWARM_RULES_FILE`.
`design` rows also get a short design rules block; `FCC_DESIGN_RULES_FILE` replaces it, and `--no-rules` drops both.

**OWNS overlap check** — Before any worker starts, `fcc-worker swarm` parses every `OWNS:` line,
normalizes paths to absolute, and aborts (exit 2) if two rows own the same path or one path is a
directory prefix of another (`a/b` vs `a/b/c.ts`). Error: `line X and line Y both own PATH`.
Two cloud write rows may own the same path when one comes `AFTER:` the other, directly or through others.
Writing rows sharing a DIR without an `OWNS:` line warn but continue.
Only path-like tokens count (they contain a `/` or a `.`); write directories with a trailing slash (`src/`).
The list ends at the first other word, so `OWNS: a.ts Add retry tests` on an inline row owns only `a.ts`.
Overlap inside one worker's own list is fine.

The rows are also compared with the write workers of every window and earlier swarm that are still at work or queued,
local and `server`/`cloud` ones, in any worktree or clone of the same repository (same origin URL, else same git
directory). An overlap there is only a warning, as they work on separate branches, and the swarm starts
(five lines at most, then `and N more`); with `--strict-owns` it is an error (exit 2) and nothing starts.
Only workers started by `swarm` with an `OWNS:` line are known; paths outside the row's repository are not compared.

**Brief skeleton** — `fcc-worker brief [NAME]` prints a ready-to-fill template:
```
# NAME
GOAL: <one sentence: what must be true when you are done>
OWNS: <files this worker may edit, comma separated>
DO NOT TOUCH: <files or areas other workers own>
DONE WHEN: <the exact check command and its expected result>
LIKE THIS: <a file of the repository that already does something similar well>
EDGE CASES: <empty, wrong or double input, errors, rights: what must happen then>
NOTES: <context, links, gotchas>
MODEL: <sonnet; a cloud:opus row that writes needs "MODEL: opus, because <reason>": security, money, data migrations, concurrency, a design decision across several parts, or a bug Sonnet failed on>
SIZE: <one goal; a task that needs more than about 40 steps or touches unrelated parts is several rows>
```

**Host load gate** — In `claim_slot`, new free workers wait (re-queue with `waiting_reason=host-load`)
while the 1-minute load average / CPU count > `FCC_MAX_LOAD_PER_CPU` (default `2.5`, `0` = off).
Normally a worker waits at most `FCC_LOAD_WAIT_MAX` seconds (default `600`, `0` = no limit),
then starts anyway. With the adaptive guard, all local FCC workers (including account
workers and takeovers) wait instead of starting under sustained overload. On timeout
they exit with code 75. Polls back off from 3 to 6, 12 and then 15 seconds, with a
stop check every second. Running jobs are not interrupted.

**Memory gate** — No new worker of any kind (free, Codex, Claude, account, design and its review,
takeover) starts while MemAvailable < `FCC_MIN_FREE_MB` (MiB, default `3072`, `0` = off). `status`
and the HUD say it is waiting for memory, and the `-t` time does not run. Workers that waited start
20 s apart. A worker held back for `FCC_LOAD_WAIT_MAX` seconds does **not** start: it ends as
`no-memory` (exit 75); waiting for a provider slot starts that count again. If a later attempt
(retry, takeover, screenshot re-run) gets no memory, `result` still shows the earlier answer. A
design review or repair that gets no memory is skipped and the finished work stays `done`. Running
workers are never affected. `status` and the HUD say a `no-memory` worker was held back for lack of
memory: nothing failed, and it can be retried.

**Adaptive RAM guard (Linux, opt in):** create an empty `$FCC_HOME/adaptive-memory`
(default `touch ~/.fcc/adaptive-memory`); remove the marker to restore the normal gate.
All local FCC windows sharing that home recheck memory, CPU load and swap traffic
under one lock before launch. The guard pauses starts when swap reads and writes
total at least 1 MiB/s over a recent 2–30 second interval. Occupied but idle swap
does not block a start. The HUD shares status snapshots for 3 seconds across windows
with matching settings and filesystem; these snapshots never authorize a start.
Each start books memory for 20 seconds to cover startup lag. The estimate starts
at 1 GiB per engine (free, Claude, Codex). It uses the highest of the last 20
sampled process-group RSS peaks plus 25%, with a 256 MiB minimum; it can only
drop below 1 GiB after five successful samples. History expires after an hour
without a successful sample. Shared pages may count more than once.
After bookings, keep
at least 6 GiB (or a higher `FCC_MIN_FREE_MB`); zero still disables the gate.
Below 4 GiB the guard reports critical. From 6–8 GiB starts are at least 20 s
apart, from 8–12 GiB 5 s apart, above that no delay. Linux memory PSI full
avg10 ≥2% also spaces starts by 20 s; ≥5% pauses them. New work waits or uses
an already permitted remote route, never an automatic paid upgrade.
If available memory falls by at least 1 GiB in 2–30 seconds, the guard checks
whether another 10 seconds at that rate would breach the reserve. Below 10 GiB
free disk, space starts by 20 seconds; below 4 GiB, pause local starts.
With GitGuardex configured, FCC also respects its reserve plus active estimates
(cached for 30 seconds; override with `FCC_GX_RESERVE_MB`). This is one-way.
The active tmux pane can get one turn ahead in the free queue, never ahead of
manual priority. The live HUD shows sampled worker RSS where space permits.
The HUD and `fcc-worker status` show headroom and bookings. `status` lists what
is open in any window and what this window started today or yesterday; `--all`
lists every kept record. A running cloud job shows the line its worker wrote
about itself ("3/7 the test for merged orders"), its steps, its saved commits and
its last sign of life (sent every five minutes at most), or that it has not begun
yet. A swarm that ends says how many of its jobs are done, and why the others are
not. Status flags
possible surviving children of lost workers without killing them.

## How routing works

```mermaid
flowchart LR
    You["🧠 Codex / Claude Code<br/>plans · verifies"] --> W["⚙️ free workers"]
    W --> R{"router<br/>healthy model<br/>+ free slot"}
    R --> FCC["Free Claude Code<br/>proxy"]
    FCC --> P["NVIDIA NIM<br/>OpenRouter<br/>Cerebras"]
    W -. stuck .-> R2["Next free model"]
    R2 -. mixed mode only .-> CL["Paid Claude"]
```

1. **Probe:** `fcc-diag --auto` tests every free model and ranks the healthy ones.
2. **Spread:** workers rotate over healthy models, within each provider's slot limit
   (NVIDIA 3 · OpenRouter 4 · Cerebras 1). If a provider is full, the worker moves to one with room.
3. **Proxy:** Free Claude Code turns the request into the provider's API and retries on 429.
4. **Recover:** try another healthy free model with a handoff. In lean mode, stop there.
   Mixed mode may escalate to paid Claude.

## Pull requests

Every Claude window knows which pull requests are its own and hears at once when one is merged; `fcc-worker status` has a line on how they stand.

```bash
fcc-worker prs                     # those of this window: open, or merged or closed in the last 3 days (--all, --json)
fcc-worker prs mine 12             # this one is ours, whatever was found: NUMBER, BRANCH or URL, --repo OWNER/NAME (`not-mine`: it is not)
fcc-worker prs off|on              # nothing looks and nobody is told (FCC_PRS=0: for one call)
```

- **Whose it is:** of the window that said `mine`; else of the one whose job it was made of (`ship`, `gather`, a cloud job); else of the last
  one in which git printed a push of its branch, `gh pr create` its address, or `gx land` what it lands. What its own command did goes before what it only read, in the log of a background run say (there the first that saw it);
  reading counts only for a window that pushes itself. All windows are those of one person: a wrong guess tells you something of your own work in another window. A command that names two branches or two pull
  requests counts for nobody. A quiet `git push -q`, or one cut by `| tail -1`, shows nothing: then say `mine`.
- **News:** merged, closed without a merge, checks red, conflict. Each is told once, red and conflict once for each head commit, also when the
  window did it itself. Green checks, comments and reviews are no news.
- **Messages:** each news is one message (`[fcc-pr] …`), made from what GitHub said at that look. What could not be delivered is made anew at the next
  one, or dropped when it is no longer so, older than 3 days or of another window. What was so at the first look at a repository
  is not told, but for an end in the 10 minutes before it.
- **After a merge** it says the number, the title, the commit, to start the next work from a fresh base, and which commits and files of the branch
  are not in it, when the folder of the push shows that.
- **What is asked:** each repository where a window has a pull request, or pushed, had a job or said `mine` in the last 7 days, every 30 seconds
  (`FCC_PRS_POLL`) in one call. When GitHub answers nothing at all the pause doubles, up to 10 minutes; near the end of its rate limit nothing is asked.
- **Old answers:** a repository is fresh only when its whole answer was read without an error. Else the list and `--json` (`stale`, `as_of`,
  `error`) name it, also when none of its pull requests can be shown: in `--json` as a row whose `number` is `null`.
- **Who tells:** one listener per computer, only for `~/.fcc/workers`. It starts by itself at `status` and `swarm` and after `ship` and `gather`, and
  ends when no pull request of a window is open or younger than 3 days. The list never tells a window anything.

What nobody was found for stands in `prs --all` as "no window". One that is not among the 40 open or 20 ended ones that changed last is found
with `mine NUMBER`; one that a window has is always asked for. Messages need cue and `gh`.
This only reads: it never merges, closes, comments, pushes, fetches or deletes. Of transcripts it keeps branch or number, folder, session and time, in `~/.fcc/workers/.prs`.

## Pictures

Pictures that cloud jobs commit, and browser screenshots, collect in `~/.fcc/gallery` (`FCC_GALLERY_DIR`), each task with
what was asked, what became of it, and notes. A finished cloud job puts its pictures there by itself. They are looked at in
Haszno Artifacts: `page` for a whole swarm, `pictures publish` for one task. No local page starts or opens by itself.

```bash
fcc-worker pictures list              # what is there, with the ids of the pictures
fcc-worker pictures add FILE... --group api --task "…" --result "…" --note "…"
fcc-worker pictures add --group api --before-url U --after-url U   # no pictures: a card with two buttons
fcc-worker pictures note --group api --result "…"                  # change the words later
fcc-worker pictures publish ID|GROUP  # a job, or one picture, as a private page in Haszno Artifacts; prints its link
fcc-worker page ID...              # a whole swarm (tasks, answers, pictures) as one private page in Haszno Artifacts, shown in ego-browser; its title is asked from Claude haiku
fcc-worker page auto on            # by itself after every swarm, of a single worker only when it brought pictures (`auto off` stops it, FCC_SWARM_PAGE=0 leaves one out)
fcc-worker asks [list]             # what the owner wrote on such pages, and where each ask is
fcc-worker asks done ID "…"        # the window says that it is done; the owner reads the sentence on the page
fcc-worker asks off|on             # no page takes asks and nothing listens (FCC_ASKS=0: for one call)
fcc-worker pictures cloud ID          # what a job added or changed, straight from git
```

`pictures publish` uploads through the signed-in `haszno` command (`@haszno/cli`), to a page that only the owner of that
account can open; again: a new version of the same page.

What the owner writes on a swarm's page in Haszno goes back to the Claude window that started the swarm. The upload starts
a listener (`fcc-worker asks listen`, one per computer) that looks once a minute through the same `haszno` command and hands
a new ask over with `fcc-cue`. While that window is closed, the ask waits. The window gets the owner's words, what they pointed at
(marked as a quote from the page) and the IDs of the workers, puts the result of new workers on the same link (`fcc-worker page --on ASK ID...`) and says `asks done`.
The listener ends when no page is younger than 7 days; the next upload starts it again. It needs cue, and keeps its
notes in `~/.fcc/workers/.asks`. An older Haszno without this gets the page as before.

The same listener takes what the owner writes on a "before and after" page (`/valtozas/…`) of Haszno to the window that made
its link (read from `~/.local/state/claude-pages/done/`, `XDG_STATE_HOME` respected): the words, the marked places and the
addresses of their pictures. The window answers with `fcc-worker asks done ID "…"` (these IDs begin with `v`; 2000 characters).
A message for a closed window waits in Haszno. After a link was made in the last 7 days, `fcc-worker swarm` or `status`
starts the listener; `asks off` turns off both. An older Haszno without these addresses is left alone.

A picture older than 7 days is deleted from this computer when the next one comes; what is in Haszno Artifacts stays there
(uploading the same job again after that makes a version without the deleted pictures). The store stays under 1 GB:
when room is short, the oldest go first. `fcc-worker pictures serve` still runs a local page by hand and prints its address.
`echo hu > ~/.fcc/gallery/lang` sets the language. Needs ImageMagick.

## What you get

| | |
|---|---|
| ⚡ **Parallel free workers** | `fcc-worker run -d DIR -a read\|write "task"`, full shell, no `--dangerously-skip-permissions` |
| 🤖 **Codex engine** | `fcc-worker run -e codex ...` runs the free attempt as Codex CLI (`fcc-codex exec`) in a lean `~/.fcc/codex-home`; same routing, retry and Claude takeover; shows as `Codex · <model>`, no `msg` |
| 🐝 **Mixed swarm** | `fcc-worker swarm -f tasks.txt -w`: free Claude Code, free Codex and real Claude workers from one file, validated before anything starts |
| 🖥️ **Project server** | KIND `server[:MODEL]` hands a row to the project's own launcher (`scripts/server-worker.sh`); KIND `any` runs in the cloud when everything is committed and on GitHub and Claude trusts the folder, else here while the CPU and the memory allow, else there. A `claude` row (that word, no account) goes to the cloud the same way when this computer is overloaded (CPU load above `FCC_MAX_LOAD_PER_CPU` or too little memory), with the same model, a note on stderr and "this computer is overloaded, so in the cloud" on its HUD row; not with a `-c` check it would lose, and never `free`, `codex`, `gpt`, `design` or account rows. Only rows that read and name no local file or server move. `FCC_LOAD_CLOUD=0` turns that off. `-c` checks count only for rows that run here. `status`, `result`, `stop <id>`, `clean`, `-w` and the HUD (with the place in the line) cover both; patches are fetched, never applied. A project with `scripts/after-swarm.sh` gets the ids of the writing cloud and server workers (not of rows that run here) right after the start, e.g. to show the result before a merge |
| 🔑 **Logins on your server** | `fcc-logins push HOST` lends the Claude accounts authmux keeps to the workers on your own server, so nobody signs in there. Only the short-lived access token goes; the refresh token stays here. `systemd/fcc-logins.timer` repeats it every 10 minutes (servers in `~/.config/freeswarm/logins.env`, program in `~/.local/share/fcc-logins/`) |
| ☁️ **Claude cloud** | KIND `cloud[:MODEL]` (Sonnet by default: it writes the code; `cloud:haiku` for lookups, `cloud:opus` for security, money, data migrations, concurrency, a design decision across several parts, or a bug Sonnet failed on. A `cloud:opus` row that writes needs `MODEL: opus, because <reason>` in its task, a line of its brief or, on an inline row, anywhere up to the next full stop: without it the swarm starts nothing. `status` and `result` show the reason; `FCC_OPUS_REASON=0` switches the rule off). Before the start each row that asks for Opus is read once more by Sonnet: what Sonnet can do goes to Sonnet, with a line that says why, and a design decision without danger too when the week's plan is used up fast or 70 % of it is gone; `because Sonnet failed on it` or `because the owner asked for Opus` is not looked at, `FCC_OPUS_JUDGE=0` switches it off starts a cloud session on claude.ai/code, listed there as `repository - name` (paid Claude, your plan's quota) with a machine of its own: the worker edits and runs its tests there, so nothing heavy runs on your computer. The commit has to be on GitHub, and `codex-free-swarm doctor` has to pass in the folder (among other things Claude trusts it): the swarm asks it before anything starts and refuses the row with its reason. A job whose answer never came is `lost`; when its branch holds changes of the worker, `status` and `result` say so and how to fetch them. The answer comes back on a branch `fcc-cloud/<id>`; `result` shows it and saves the patch, `clean` deletes the branch. A push that is cut or breaks before claude runs, and a start in which claude could not connect at all or was turned away with 429, does not fail the job: it goes back into the line with its age and is tried again after 1, 3 and 9 minutes (`status` says `tries again at HH:MM`; meanwhile it holds up nobody), and only then is it `failed`, with the reason (which step broke, and its exit code) and `tried 3 times`; a `fix` counts the tries anew. A real no (no rights, a rule, no such repository, not signed in) fails at once, and one that may have a session (claude ended by its time limit, without a word, or by a line that broke on the way: HTTP 5xx, connection reset, socket hang up) is never started again, not on another account and not for the others of its shared machine. A job starts lean, from a branch `fcc-cloud/<id>-start` with settings only: the repository's CLAUDE.md, skills, MCP servers and hooks are not loaded (the brief tells the worker to read the rules that concern its task), and the repository is checked out in `job/`; `FCC_CLOUD_LEAN=0` starts on the project's branch as before. After `FCC_CLOUD_STEPS` tool calls (40, 0 = never) a lean worker is asked to commit and hand over, and another session goes on from its commits, at most `FCC_CLOUD_ROUNDS` (3) in all; the last one has no limit. The next session is started from this computer, by the HUD, `status` or `-w`: while it is off, a job that has handed over waits. 15 jobs run at a time in all windows together, the rest wait and start by themselves; `fcc-worker cloud-max N` changes the number for good (`FCC_CLOUD_MAX` only decides whether a new row starts at once). Claude itself lets only so many sessions work at once, jobs and test machines together, and does not say how many: one above that gets an address but never begins. So the number is learned, beginning with 28: two sessions without a sign of life after 4 minutes, within ten minutes, lower it to what really worked then (never below 10) and nothing new starts for 5 minutes; a start that succeeds with all places taken raises it by one, though not in the first quarter of an hour after it was lowered. `cloud-max` above it changes nothing, a few places are kept for test machines, while jobs wait the machines take at most half of them, and `FCC_CLOUD_SESSIONS=N` fixes it by hand (set it where every window sees it). `cloud-max` and `status` say `25 work, Claude lets about 28 work at once, 7 wait for a place`. Each Claude account has this number, and that of `cloud-max`, for itself; with more than one in use `status` and `cloud-max` show a line for each. `fcc-worker cloud-accounts` lists the accounts signed in on this computer (a short id, a profile name, the use of the plan, the sessions at work, the learned number); for an account whose only login has no refresh token it says that this login is over, or when it will be, for no job can go there then. And `cloud-accounts on ID ID` lets two or more of your own share (`off ID` ends it; off is the default). Then a job that has no place on the account it was asked with starts on the one with the most room: not on one that is paused, has used 90 % of its week or of its 5 hours (when that is known), or has no profile in which you trusted the repository. On the last working day before an account's week is over (by hours from 8 to 22, `FCC_CLOUD_DAY=8-22`) all new jobs that may move, and new test machines, go there first while it has places, for what is left of it by then is lost; in the last 24 hours up to 95 %. In the last working day of an account's week (`FCC_CLOUD_DAY`), while more than 2 % are left to give up to the limit of 95 % (90 % more than a day before its end), `fcc-worker cloud-accounts` says `13 % can still be used until Sat 11:00` and, once it has seen the figure for an hour, what the speed of the last 6 hours takes of it (`at the present speed about 6 % of it: start more`). `canUse` is that first figure and `willUse` the second; each is null when there is none. The figures of before are kept for each account in at most 200 lines of time and percent, and a new week drops them. A swarm says so too when more than twice as much can be used as will be. `fcc-worker use claude7` says it by hand, at once and for every window: new jobs go only there and wait while it is full, new test machines open on the other accounts first; `use claude7 all` takes the tests there too, `until 11:00` ends it by itself, `use auto` at once, `use` alone tells what holds. What cannot go there (a folder that is not trusted there, a plan that is used up) runs as before. A job with a line `PRIORITY: night` in its task (or `,priority=night` behind ACCESS) is a night job: it waits in the line until your working day is over (`FCC_CLOUD_DAY`, default 8-22, local time) and is not given up for waiting. Outside those hours it runs like a normal job, but after all others. Within them it starts only on an account whose week ends before they do, for what is left of that week would be lost. `fcc-worker night` lists what waits for the night, and how many night jobs were done, failed or lost since the last 22:00; nothing is merged, released or deployed by it. A job that had a session stays with its account, one that the other account refuses comes back to its own (that account then gets none of another one for an hour, and `cloud-accounts` shows why; `on ID` ends it at once), test machines go by the same rule, and `FCC_CLOUD_ACCOUNT=own` keeps a row or a test on its account. A job that no account has room for lets the others pass. The order in the line: what has waited two hours, then rows that only read (reviews) and those with a line `PRIORITY: high` in their task, then the others, the window with the fewest running jobs first, at last those with `PRIORITY: low`. A lean worker gives a sign of life after a tool call and while a command runs, every 5 minutes at most, on a branch `fcc-cloud/<id>-beat`. Only silence counts as dead: one that works goes on past its time, up to a hard end (`FCC_CLOUD_END`, seconds, at least 2 hours and three times its time, counted from its first sign). When a running job has given no sign for 10 minutes (`FCC_CLOUD_STUCK`, seconds, 0 = never), and pushed no commit either, the HUD and `status` show `⚠ no progress for 13 min`, and it is asked once by a message. Five minutes later it is started again, once in its life (not the reviews of `loop` and `ship`; `FCC_CLOUD_RESTART=0` switches it off): the old session is told to stop, and what it may still push is refused or not taken for the answer. If it cannot be told, or falls silent again, it is given up as `lost`. claude.ai lets only so many sessions work at once; one above that is there and does nothing. A session without a first sign after 4 minutes (`FCC_CLOUD_BEGIN`) shows `did not start: too many at once`, is told once to begin, and then another one takes its place from the line, each with more patience than the one before, `FCC_CLOUD_STARTS` (4) in all. A worker that writes pushes its work on the way, and the next session goes on from it. A write job that is given up as `lost` while its branch holds saved commits, and that was never started again, gets one more session from those commits, told what was done: only once it has no session (it waited 12 hours in the line) or has been silent for `FCC_CLOUD_STUCK` + 15 minutes and the word to stop reaches it; never one that was stopped, gathered or fetched, shares a machine or is watched by `loop`, and only within 6 hours of the loss (`FCC_CLOUD_RESTART=0` switches it off). `status` and `result` say why a job is `lost` or `failed`; one that ends within 6 hours after it was given up is taken as `done` all the same. Nobody is there to click when Claude asks before a command (it does so in every mode for some, such as `rm` with a variable in its path): on the throw-away machine of a worker a hook allows the command, answers any other question with no, and the worker goes on; what its settings deny stays denied. A small job that writes (planned for at most 15 minutes) takes over the chat of one that ended well in the last 10 minutes, when repository, account and model are the same and its talk is still short, so no new machine has to start; at most four jobs share a chat, a review always gets a new one. It does not get past Claude's limit: a chat that goes on counts like a new one. `FCC_CLOUD_REUSE=0` switches it off. With `fcc-worker cloud-max auto` the plan decides: from 25 at a time when plenty of the week is left per day down to 2 when little is, and few near the end of the 5-hour window. The numbers come from the status line (`claude-fcc-hud`), without a call of their own; until it has told them it is 15. The report ends with the tokens the job used; `fcc-worker usage-cloud` adds up today's by model, and the HUD shows them on a finished job. `fcc-worker cloud-state` only reads and prints one line of JSON for other programs: `version`, `at`, the `accounts` (none while the cloud was never used) with their `id`, profile folder `name`, `shares`, `first` (new jobs go there first), `week` and `hours` of the plan, `canUse` and `willUse` (see below, whole percent or null), `working` of `max` sessions, `jobs`, `tests`, `waiting`, `held` (low priority while the plan is used too fast, and night jobs by day), `failedLastHour` (failed or given up) and `refused`, then `waiting` of all and `endsAt` (about when what runs and waits is over; null with fewer than three jobs finished in the last hour). Times are seconds since 1970, unknown is null; no task, folder, address or token is in it |
| 🏠 **No place in the cloud** | A cloud row that has waited ten minutes, or whose session did not begin, is done on this computer when you have said `fcc-worker cloud-here on` once (it counts for rows given after that) and there is room: free memory, no swapping, CPU not full. Sonnet and Haiku rows go to `gpt` (a Codex login with usage left, at most three `gpt` workers at a time). When `gpt` has no room or no usage, and for `cloud:opus`, a local Claude worker with the row's own model takes it (at most three at a time, `FCC_CLOUD_HERE_CLAUDE=N`, 0 = off), on an authmux account with usage left, never one at its limit, and only what `use NAME` names; the account of the Claude window that woke the line only when no other of these has usage left. Opus never goes to `gpt` or a weaker model. With every account the cloud may use for a row used up, it does not wait the ten minutes. It gets a worktree of its own, never runs in both places, and its answer goes to the job's own branch, so `result`, `gather`, `loop` and `AFTER:` work as always; `status` says where it runs. `SITES:`, a row with `AFTER:` and a task with the line `PLACE: cloud` stay in the line. Off for one start: `FCC_CLOUD_HERE=0`; for all: `fcc-worker cloud-here off` (so it is at first) |
| ⏳ **What the line can expect** | When a swarm leaves cloud rows in the line, one line says how many Claude accounts are used up and when the next is renewed, how many jobs are before them, whether this computer could take one now, and, only when enough recorded durations allow it, about when their turn comes. `fcc-worker status` shows the same line while jobs wait; only what this computer already knows is used |
| 🌐 **Sites in the cloud** | a cloud machine only opens the websites on the list *Allowed domains* of its environment. Write what a task needs into it, `SITES: www.sec.gov, nvidianews.nvidia.com` - before a swarm starts, `fcc-worker` compares them with its copy of the list (`~/.fcc/cloud-sites.txt`), which takes no time when all are there. Missing ones are added on claude.ai with [ego-browser](https://github.com/citrolabs/ego-lite), signed in to your account, and read back after a reload. It only adds single public names that exist: no wildcards, never full access. claude.ai takes about 430 names; when the list is full, those asked for longest ago leave it and come back when a task names them (`~/.fcc/cloud-sites.keep` holds the names that always stay). When that fails, only the rows that name a missing site stay behind (`FAILED-TO-START`), the others start. A site that is only in an address gives a warning and is not added, because it may come from a quoted text. `fcc-worker sites check\|add NAME`, `sites probe NAME` asks a cloud machine whether it answers, `FCC_CLOUD_SITES=off` skips it all |
| 🧪 **Tests in the cloud** | `fcc-worker test [-d DIR] [--again] "COMMAND"` runs one test or build in a cloud session and waits for it: its output, then its own exit code (75 no place now, 96 no result; the line `[fcc-cloud] … exit=N` on stderr is there only when the command itself ran). Each finished test leaves a line in `.tested` (time, seconds, exit code, commit, hash of the command, and for a result that may be reused a hash of what else it depends on and when it ended; 5000 at most), and `fcc-worker test --day` and `--machines` add `N of M tests today ran again on the same commit, K of them after a pass`. The same command that has passed on the same commit within the last 6 hours is not run again: the answer is exit 0 at once with the output of that run (up to 5 MB; a longer one runs again), and one line `[fcc-cloud] … exit=0 (reused, …)` on stderr says when it ran and how long it took. Only a pass is reused, for the same repository, `-t` and Claude account, and not when the test was red since then; it does not count as a test of the day. `--again` runs it anyway, `FCC_TEST_REUSE=0` switches this off, and `--detach` always runs. A script runs the command and pushes the result; the model only starts it, so the smallest one is used, without the tools and notes it does not need. Starting a machine costs 17,000 to 30,000 tokens, depending on the account; the tests on it cost next to nothing. Tests share up to 16 open machines (`fcc-worker test --machines N` changes the number for good, 1 to 25, `FCC_CLOUD_MACHINES` for one command), which also count toward the sessions that Claude lets work at once, with up to 4 tests at once on each (six files took 90 seconds one by one, 30 with four at once, 34 with six), and small ones planned with less than 500 MB on top, 8 in all (`FCC_CLOUD_PER_MACHINE` sets one number for both): as many as fit by the memory each has taken before, which is measured and remembered (a new command is judged by its like, else planned with 4.5 GB, a build or typecheck with 6.5). The fullest machine that has room is filled before another opens. When no machine has room and none may open, up to two more tests wait on a machine: it starts them as soon as its free memory covers them and what the running ones may still take. The caller is told that the test is held there; its `-t` time starts when it does, and after 240 seconds (`FCC_CLOUD_TEST_HOLD`), or 90 when another machine may open, it goes to another machine or ends with 75. When a machine runs short of memory all the same, the test that takes more than planned (below 500 MB any) ends and runs again on a machine for itself, except a detached one. While jobs wait for a place, a machine that has had no test for two minutes gives its place to a job. One clone opens at most all but one of them, so that another repository finds a place (`FCC_CLOUD_MACHINES_ALL=1` takes the last one too). A machine stops after 1200 idle seconds (`FCC_CLOUD_MACHINE_IDLE`) or finishes its last tests after 10800 seconds (`FCC_CLOUD_MACHINE_LIFE`). A test waits 45 seconds for an idle machine to respond (`FCC_CLOUD_TEST_WARM`). Each test has its own copy of the commit, processes, network ports, `/tmp`, home folder and system folders, and what it changes there goes with it (new folders directly in `/` cannot be made); only the folder `$FCC_CLOUD_CACHE` is shared by the tests of a machine, for downloads. A machine that cannot keep tests apart takes one test and closes. `--detach` returns as soon as the test has begun there, with one line `detached ID SHA URL` instead of its output: the test goes on and counts toward the limit, and `fcc-cloud result ID` shows its output until `fcc-cloud clean ID`, at most for a day. `-s COMMIT` picks another commit, `FCC_CLOUD_TESTS` (50) run at a time and 1000 start in a day, so that nothing can use up your plan unnoticed; after that the answer is 75. `FCC_CLOUD_PLACE_WAIT=N` lets a test without a place wait up to N seconds for one before it ends with 75 (default 0). `fcc-worker test --day` tells how many have started today (a machine opened for a second try counts too) and how many tokens the machines have used, `--day N` changes the limit for good, `FCC_CLOUD_TESTS_DAY` for one command. Called where no Claude account is set (by Codex, by a script), it takes the one with which [authmux](https://github.com/opencue/authmux) opened Claude Code last. When your Claude profile has not opened the repository yet, another profile of the same account in which you trusted it starts the session (`FCC_CLAUDE_PROFILES`, a pattern of config folders). The command and then its output stand on a branch of the repository until the test is over: no secrets in either, and in a public repository everybody can read them |
| 🩹 **A test red again gets a worker** | The first time a test is red, the window that changed the code repairs it. Is the same test still red at a later commit of the branch, `fcc-worker test` first runs the same command in the cloud where the branch began. Was the test red there already, no worker starts, and the window hears that its branch did not break it. Else one cloud worker (`cloud:sonnet`, `FCC_RED_KIND`) gets the test, its output and the commit, unless the window has committed or edited something meanwhile: then it repairs the test itself. The window hears when the worker starts and when it is done (with a mailbox of cue; the HUD shows it anyway). Once per test and branch in 12 hours, never on `main`, never beside a folder that has changed since. A check script that runs tests elsewhere calls `fcc-worker red [-d DIR] EXIT COMMIT LOG "COMMAND"`. Switch: `fcc-worker red off`, or `FCC_RED=0` for one run. |
| 🧭 **Smart routing** | health probes, per-provider slots, queue, model cooldown |
| 🛟 **Recovery** | stall diagnosis → next free model → optional paid takeover in mixed mode |
| 👀 **Live HUD** | Thread-scoped Codex pane, Claude Code status line and `tmux` (`prefix + F`): model, last steps, provider 429s |
| 💬 **Steer while it runs** | `fcc-worker msg <id\|name> "also update the tests"`, in the cloud too; `msg --swarm WORD "…"` reaches all workers called `WORD` or `WORD-…`. The HUD shows whether the text arrived (not that the model has read it) |
| 📅 **The day at a glance** | `fcc-worker today [--days N] [--json] [--html FILE]` tells in a few plain Hungarian lines how many cloud jobs finished, how many were lost and why, how many never started, how long they waited and ran, and whether memory and the plan bear it; `--html` writes one page with a chart per hour. It reads only the records on this computer, so a job removed by `clean` or `tidy` is not counted; the reason of a lost one is the line in its `why` file, else `ismeretlen` `fcc-worker cloud-trouble [HOURS]` (default 24) answers what went wrong: the cloud jobs that failed or were lost, one line for each reason and account with count, first and last time and one id, the most frequent first. Every lost job keeps its reason with what was last seen of it, whether it was started anew, and how many others of its account were lost within 15 minutes, its newest saved commit and what its account or session answered last: many at once points to the account or to Claude, not to the task. Five or more of one account within 15 minutes are shown as one line, one event. |
| 🧺 **One pull request** | `fcc-worker gather <word>`, inside the repository, puts the finished cloud write jobs of a swarm (`WORD` or `WORD-…` of this session, or whole ids) on one new branch `swarm/WORD-MMDD-HHMM`, one commit each, and opens one pull request; it never merges. A patch that does not apply is left out whole, files changed by several jobs are named, and your working tree stays as it is. The commits are made in a temporary repository without your git settings, so nothing a job wrote runs here and they are not signed. `--partial` goes on while some still run, `--no-pr` keeps the branch here |
| 🚢 **Shipped** | `fcc-worker ship <word> -c "TEST"` waits for the cloud write jobs of a swarm, combines them like `gather`, and lets one `cloud:opus` session bring in what does not apply. Tests and one review of the whole follow, with repairs, at most `--rounds` checks (3, no more than 5); then it opens one pull request. `--merge` brings in a default branch that has moved, checks again, waits for the checks on GitHub and squashes exactly the reviewed commit. A job that still waits (`AFTER:`) is waited for. Never merged with a job left out or without one that a job builds on (that one is neither in it nor gathered: exit 1), and not where guardex lands (`gx land`). Started again it goes on where it was; when a job was fixed since, it combines all anew on a new branch. Exit 0 ready, 1 not good or something left out, 75 no place or still running, 96 no result |
| 🗺️ **A plan first** | `AFTER: name[, name]` in the task of a cloud write row: it starts by itself when those cloud write rows of the file are done, from a commit that has their changes; the window may be closed. If one of them fails or its changes do not apply, it is not started and says why; once that one is repaired (`fix`), `fcc-worker fix` sends it into the line again. The swarm command shows the plan before it starts anything: what starts, what waits, who owns which files. With a `cloud`, `server`, `any` or `claude` row in the file (`claude` not with `FCC_LOAD_CLOUD=0`) `--plan` only shows it and starts nothing; a file with only other rows is still started by `--plan`. In an inline row `AFTER:` must be the first word of the task; a task that also has `OWNS:` goes into a file (`@FILE`). `fcc-worker gather` warns when a job is taken without the one it builds on |
| 🔁 **Until it is good** | `fcc-worker loop ID -c "TEST"` tests the commit of a finished cloud write job and, when that is green, lets `cloud:opus` review it. A red test or `VERDICT: BLOCKED` sends the same job back to work with that report, at most `--rounds` checks (3, no more than 5). Exit 0 good, 1 limit reached, 75 no place within `FCC_LOOP_WAIT` seconds (3600), 96 no result. `fcc-worker fix ID < report` does one such step with your own report. Nothing is merged |
| 🧹 **Tidy up old cloud jobs** | `fcc-worker tidy` says what became of this repository's cloud jobs that are over: `merged` (already in `origin/main`, also after a squash merge or an edited gather), `useful` (not in it, still applies), `stale` (no longer applies), `empty` or `unknown`. It changes nothing and goes by the last `git fetch`; `--all` also names the merged and empty ones. `tidy --apply` removes only merged and empty jobs older than a day, of this window, a closed one or nobody, and start folders that are no longer needed. It leaves whatever another job waits for, a loop or gather holds, or has changes of its own, and says why |
| 🌿 **No work left on a branch** | `fcc-worker left` lists every branch of this repository, here or on `origin`, whose work is not in the default branch: `no-pr`, `after-merge` (commits that came after the merge), `local-only`, `pr-open`, `pr-closed` or `answer` (a cloud result nobody took over); `--all` shows more than the 40 oldest and those given up, `--json` is for programs. A branch is done when its tip is in the default branch, its pull request was merged into it with exactly that tip, or merging it would change nothing. Without an answer of GitHub nothing is called done. `left sort` (`--json`, `--all`; git 2.40 or newer) only reads and puts each of those rows into one group, with the evidence for it: in already (`benne van`; its changes are in the default branch already: a merged pull request holds the commit, every changed file had exactly this content there, merging what came after its pull request would change nothing, or merging it into the default branch as it was at one of its own commits would change nothing, as after a squash), outdated (`elavult`; all its commits or all its file changes are in a newer row, a later try of the same cloud task changed the same files, or it changes no file), needs a decision (`döntés kell`; proven not to be there: a trial merge would change the default branch, it adds a file that was never there, or its pull request is open; newest first) and cannot tell (`nem tudni`; no proof, also a job that is still at work). `fcc-worker left clean --sorted` lists what of the first two groups is at least two days old (`--days N`), `--yes` deletes it on origin and on this computer: sorted anew, never one with an open pull request, a worktree or protection, nor a cloud job of this computer (`tidy` does those), and an outdated one only while the work it is in stays. The commits stay in the clone for 30 days (`refs/fcc-left/deleted/`), the names in `~/.fcc/left`. `systemd/fcc-left-clean.timer` does it every night for the folders in `~/.config/freeswarm/left.env`. The first run takes some minutes in a repository with thousands of rows; what it learned of each commit is kept in the `.git` folder, and a later run takes well under a minute. `left finish BRANCH...` starts a `cloud:sonnet` worker for each (at most 5) that brings the default branch in and finishes the work, or says why it is no longer needed; the result comes on a branch of its own. `left drop BRANCH "reason"` gives up that very commit and deletes nothing. `left clean` counts the done branches on `origin`, `--yes` deletes them there and only there, each only if it has not moved since; those with an open pull request, a worktree or protection stay, and so do names like `production` and `release/*` and cloud jobs of this computer (`tidy`) or of the last day. Names and commits are kept in `~/.fcc/left/deleted-*.tsv` first. `status` shows one line when something is left; it makes the answer new behind itself, at most once in 45 minutes, and never starts a worker. Needs `gh` and git 2.38 |
| 🚑 **A broken main has one repairer** | When main-health says main is broken, `fcc-worker main take` makes this window the repairer, `main drop` gives it back and `main` shows the fault and who has it. The HUD of the other windows of the repository then names that window (folder and start of its session), and `top` does too. One claim per repository: it ends when main is good again, when its window is closed, or after 4 hours. An open or unknown window keeps it unless you use `take --force` |
| 🤝 **Take over a job** | `fcc-worker adopt <id\|name>` makes this window the owner of a cloud or server job, or of a running or queued worker of this computer, of nobody or of a closed window (`--force`: of any window). The worker goes on untouched; its launch record keeps who started it, and the queue still counts by that. A worker whose launcher still waits for it (`swarm -w`, a batch, a mission, a flow) stays there, also with `--force`; `adopt` lists those of this repository, `adopt --here` takes them all. The HUD offers it when a closed window left open jobs here. A window counts as closed when its status line was not drawn for ten minutes; that needs `"refreshInterval"` (120 seconds or less; the installer writes 30) at `statusLine` in Claude's `settings.json`. Without it nobody can tell, and only `--force` takes its jobs |
| ❓ **Workers can ask** | A cloud worker that cannot go on sensibly asks and waits up to five minutes. The question stands in the HUD and in `fcc-worker questions`, and goes to the Claude window that started the job when [cue](https://github.com/opencue/cuecards) opened that window (`cue launch`; an idle window starts a turn for it). `fcc-worker answer <name> "…"` replies; without an answer the worker takes the safest reading |
| 🧑‍🤝‍🧑 **Several jobs on one cloud machine** | Claude counts sessions, and a cloud machine (about 4 cores, 16 GB) mostly waits for the model. When more jobs wait than may start, one session takes several of the same repository, account, model and access (read or write) and starts a helper for each, side by side. Jobs that move to another of your accounts (`cloud-accounts`) share a machine there in the same way, by the places and the plan of that account; one that may not move stays, and when that account does not start them, all go back to their own accounts and keep their age in the line. How many is decided at each start: as many as share the line out over the free places, eight jobs at most that are over in a quarter of an hour, four of half an hour or two longer ones, by what their like really took, and three once 80 % of the week is used. Each keeps its own folder, branch, step count, signs of life and answer; heavy commands go one after the other. A job that falls silent or hands over goes on alone. A job on a shared machine cannot get messages (`fix` when it has ended). First measurement: three small jobs in 47 seconds instead of 124. `fcc-worker cloud-crew N` replaces that decision by a fixed limit, 1 switches it off, `auto` is the default |
| 🚦 **No click needed** | When Claude Code wants a permission in a cloud session (for example for an `rm` with a variable in its path), the session no longer stands until its end. A hook refuses that call, never allows it, and tells the worker to write it in a plainly safe form or to leave it out and name it in the report |
| 🪟 **Write to an open window** | `fcc-worker windows` lists the Claude windows with a mailbox of cue, `fcc-worker tell WORD "…"` writes to one of them |
| 🔍 **Free code review** | `fcc-worker review -b origin/main`, ends with `VERDICT: CLEAN\|BLOCKED` |
| 🧩 **Skills** | `$free-swarm` in Codex, *"free swarm: …"* in Claude Code |

**`fcc-worker top`**: every worker of every session, live. Work that no window started is shown only here, with
its source: the timer's systemd unit (or `FCC_SOURCE`), or `terminal`. The HUD of a window holds its own work.
A job that you send back with `fix` or `loop` is on your HUD too, while it stays the job of the window that owns it.
A blocked `main`, or one under repair, is also on the HUD of every window whose folder is in that repository

<img src="assets/top-v2.svg" alt="fcc-worker top" width="820">

**`fcc-worker diag`**: a live health check of every free model

<img src="assets/diag-v2.svg" alt="fcc-worker diag" width="820">

## Free Claude Code + free-swarm

[Free Claude Code](https://github.com/Alishahryar1/free-claude-code) by Alishahryar1 does the hard
part: it makes Claude Code talk to free providers. free-swarm is the swarm on top.

| Free Claude Code | free-swarm |
|---|---|
| Anthropic API → NVIDIA NIM, OpenRouter, Cerebras, … | many workers in parallel |
| model and key fallback per request | routing per worker, slots, queue |
| concurrency limit per provider | stall diagnosis, cooldown, Claude takeover |
| Admin UI for keys and models | live HUD, messages, free review, skill, installer |

## Watch a swarm in your browser

**Optional:** your swarm host needs a configured Rajnapló dashboard, its sync service and the
`swarm-board` CLI. These are separate from the FreeSwarm installer. The terminal HUD works without them.

1. On the swarm host, run `swarm-board url`. Open that address on the device you want to pair.
2. Click **Párosítás indítása** (Start pairing). Leave the tab open.
3. Copy the `swarm-board approve …` command from **your own browser** and run it on the swarm host.
   Never approve a command someone sends you.

The tab opens the dashboard automatically. On a phone it opens on **Rád vár**, **Elakadt** and **Most fut** ([first screen](dashboard/README.md#the-first-screen)); under **Részletek**, pick a run to see its workers, task status and progress.
The visible tab refreshes every 30 seconds. A moving magnifier means a task is under review;
a checkmark appears when it finishes. Bookmark the address to return in the same browser.
The link alone grants no access. Each new browser needs its own approval.

Pairing gives **read-only** access to the dashboard. Agents publish updates from the host.
The FreeSwarm sync service sends worker status, not prompts or logs.

## Pair it with hasznoserver

Many workers on one machine soon want to build and test at the same moment.
[hasznoserver](https://github.com/haszno-labs/hasznoserver) moves those runs to a spare Linux machine, with one line for all
sessions. Its README shows how to put that line above the workers in the same status line.

## The logo in your terminal

The HUD starts with 🐝. To see the FreeSwarm logo there, in [kitty](https://sw.kovidgoyal.net/kitty/): copy
`assets/FreeSwarmMark.ttf` to `~/.local/share/fonts` (macOS: `~/Library/Fonts`), add the line below to `kitty.conf`, and restart kitty. Every 🐝 in that
terminal then shows the logo.

```
symbol_map U+1F41D FreeSwarm Mark
```

## Pair it with gitguardex

Running many workers at once? Use [gitguardex](https://github.com/opencue/gitguardex) to keep
them apart. Each worker gets its own git worktree and branch, so parallel workers never edit
the same checkout. Every change lands through a reviewed PR, and nothing goes straight to `main`.

## Honest limits

Free models are slower and weaker than Claude. Use them for search, summaries, boilerplate and
mechanical edits with a clear check. Free tiers rate-limit, and models drop out for hours.
A worker's "done" is a claim, so verify it. Free tiers are for development and evaluation:
read the NVIDIA, OpenRouter and Cerebras terms.

---

<details>
<summary><b>Install details</b>: requirements, keys, options</summary>

```bash
./install.sh            # or let Claude do it: SETUP_WITH_CLAUDE.md
```

Linux with `fcc-server` running (systemd user service or manually on port 8082),
Python ≥ 3.10, [uv](https://docs.astral.sh/uv/), the Claude Code CLI, and at least one free key:

| Provider | Key | Get it |
|---|---|---|
| NVIDIA NIM | `NVIDIA_NIM_API_KEY` (`nvapi-…`) | build.nvidia.com |
| OpenRouter | `OPENROUTER_API_KEY` (`sk-or-…`) | openrouter.ai/keys |
| Cerebras | `CEREBRAS_API_KEY` (`csk-…`) | cloud.cerebras.ai |

No keys are stored in this repo. The installer asks for yours, or reads them from the
environment or an existing `~/.fcc/.env`, and writes them only to `~/.fcc/.env`.
Options: `--codex`, `--link-only`, `--yes`, `--no-systemd`, `--no-claude`, `--no-tmux`, `--no-test`, `--no-route`.
Remove this checkout's links and restore commands it backed up with
`./install.sh --uninstall --link-only`. For the full install, use
`./install.sh --uninstall` from the same checkout.
`--purge` only removes a data directory created by this
install, not pre-existing data. It requires a working user systemd manager,
`pgrep` and `ss` to confirm the service is stopped. Stop any manually started
`fcc-server` first. The default is `~/.fcc`. If you use your own
server and `--no-systemd`, export the same absolute `FCC_HOME` before running
the installer, workers, diagnostics and HUD. The compatibility wrapper
`./uninstall.sh` delegates to the same command. It stops the managed service before removing
a full install. If stopping it fails, commands and data stay in place. The installer
backs up pre-existing commands and only restores verified backups.
Links already pointing to the checkout
are not adopted. Uninstall preserves files you have edited
or replaced instead of overwriting them with the backup. It removes Claude and
tmux integrations only if this checkout installed them and the files are unchanged.

`install.sh` patches one validation in the installed FCC so it accepts
`thinking.display: "updates"`, which current Claude Code sends. Re-run it after upgrading FCC.
</details>

<details>
<summary><b>All commands</b></summary>

```bash
fcc-worker run -n docs -d ~/scratch/docs -a write -t 900 "Write a README for ./tool.py"
fcc-worker run -n find -d ~/repo -a read "Where is the retry logic for uploads? file:line"
fcc-worker run -n hard -d ~/wt/feature -a write -m claude "…"   # real Claude in the same swarm
fcc-worker run -e codex -n x -d ~/wt/x -a write "…"            # free attempt as Codex CLI
codex-free-swarm [-c CMD] tasks.txt  # lean + persistent Codex HUD
codex-free-swarm hud [open|status|close]
fcc-worker swarm --lean -f tasks.txt [-c CMD]
fcc-worker hud [--watch|--open]       # --open: split below Codex, separate window outside Codex
fcc-worker swarm -f tasks.txt [-t SEC] [-w]   # mixed swarm; -w waits, exit 0 only if all done
fcc-worker swarm -f tasks.txt --plan  # with a cloud, server, any or claude row in the file: check all, show the plan, start nothing
fcc-worker top                     # live view, all sessions (tmux: prefix + F)
fcc-worker status | result ID | log ID
fcc-worker msg ID|NAME|all "text"  # steer a running worker (all: those on this computer)
fcc-worker msg --swarm WORD "text" # every running worker called WORD or WORD-..., in the cloud too
fcc-worker gather ID|NAME|WORD ... [-b BRANCH] [-t TITLE] [--no-pr]  # finished cloud jobs: one branch, one PR
fcc-worker fix ID [--again] [--log] < REPORT   # a finished cloud write job goes on with this report
fcc-worker loop ID [-c "TEST"]... [--rounds N]   # test, review, fix, until it is good
fcc-worker ship WORD-or-ID ... [-c "TEST"]... [-t TITLE] [-b BRANCH] [--rounds N] [--merge]  # a swarm: one tested, reviewed PR
fcc-worker questions [--all]       # what workers ask
fcc-worker answer ID|NAME "text"
fcc-worker prs [--all]             # pull requests of this window, and what became of them
fcc-worker windows                 # open Claude windows that take messages (needs cue)
fcc-worker tell WINDOW "text"
fcc-worker stop ID|all             # stop, no takeover
fcc-worker takeover ID|all         # hand to Claude now
fcc-worker retry ID [-m claude]
fcc-worker review -d WORKTREE -b origin/main [-r bughunter|classic]  # default: GitGuardex BugHunter
fcc-worker diag [--auto]           # server, load, errors, per-model health
fcc-worker left                    # branches whose work is not merged; sort, finish|drop|undrop BRANCH, clean [--yes]
```

A swarm file has one task per line, `KIND | NAME | DIR | ACCESS | TASK`. KIND is `free` (free
Claude Code), `codex` (free Codex), `gpt` (real Codex, the same as `codex:auto`), `gpt-cloud` (Codex in its own cloud), `claude` (real Claude, no FCC slot), `design` (visual/UI work, see below) or an authmux
account (see below). TASK is text or
`@brief.md`. `#` lines are comments. Every line is checked before any worker starts, so a typo
launches nothing. `-m` pinned to a model FCC does not list is rejected at launch.

```
# kind | name | dir | access | task
free   | docs     | ~/wt/a | write | Write the install section of README.md
codex  | refactor | ~/wt/b | write | @brief-b.md
claude | auth-fix | ~/wt/c | write | @brief-c.md
design | landing  | ~/wt/d | write | @brief-d.md
```

**Codex in its own cloud.** Connect the repository to your GitHub account in ChatGPT, then commit and push.
Use `gpt-cloud | docs | ~/wt/docs | write | Update the install example` or
`fcc-worker run -e gpt-cloud -d . -a read "Check the example"`. Only `read` and `write` are supported.
Give each writer a separate clean worktree. Verify each unstaged patch before committing.
If the checkout changes, the worker keeps the patch and reports its path. Check usage with `fcc-worker codex-quota`.
If the cloud cannot see the repository, the task goes on here with the same kind of login as `gpt`.
A saved cloud environment (ChatGPT, Settings, Codex Cloud) is used after `git config fcc.codexEnv ENV_ID` in the repository.

Writing `gpt` workers run targeted tests, typechecks and builds in the Claude cloud with
`fcc-worker test [-t SECONDS] "COMMAND"` (up to 20 per attempt). Each call temporarily
pushes a snapshot to GitHub including uncommitted changes and non-ignored untracked files.
It covers the worker's own folder only. Submodules stay at their committed state, and a new or changed file that looks like a secret is refused. So is a file with a git filter: with
unlocked git-crypt or LFS files in the worker's folder no test starts from there.
The worker's own deadline still applies.

**Design work.** `design` is for layout, styling, component looks, landing pages and visual polish. It runs on real
Claude like `claude-auto`, or like `claude` when no authmux Claude account is available. It is paid, so `--lean` and
`-F off` reject it before anything starts. A `free` row is never upgraded to it automatically; when a writing `free` or
`codex` task looks like visual work (redesign, landing page, dizájn, …), the launcher only warns and suggests `design`.

A `design` row that may edit (give it `write`; without Bash it is refused before launch; it needs `google-chrome`) works like this:

1. **Screenshots are required.** The worker runs `fcc-worker shots URL DIR`, which saves the full page as `mobile.png`
   (375px) and `desktop.png` (1280px), at most 6000px tall, into a private folder in its own state directory, never in
   the project. It drives its own headless Chrome with a temporary profile; a page that scrolls inside an inner box is
   not unrolled. If either image is missing, the wrong width, older than the attempt or only the first part of the
   page the command measured, the worker gets one more attempt and then ends as `no-shots` (exit 4).
2. **A second Claude reviews them.** It gets the task, the reference and the two images (and is told when one is cut),
   not the first worker's answer. It has no network tool: a URL reference is text only, a referenced file is copied into
   its folder, and Claude Code's `--restricted` mode confines `Read` to that folder and a referenced directory (Claude
   Code's enforcement, not an OS sandbox). `VERDICT: FIX` sends its list of defects to the worker for one repair round,
   with new screenshots and no second review. `fcc-worker result ID` shows the verdict, the list and what became of the
   repair (`running`, `done`, `stopped`, `failed`, `not started`). A review that fails, times out
   (`FCC_DESIGN_CRITIC_TIMEOUT`, 300 s) or gives no verdict shows as `critic: no verdict`, never as a pass; the work is
   kept. `FCC_DESIGN_CRITIC=off` skips the review. A design worker on a free model (`retry -m MODEL`) or with `-F off`
   gets no review or repair (`critic: off`).

This uses more paid usage: up to 3 Claude runs per design row (worker, review, repair), plus retries.

Put `DESIGN: <path or URL>` lines in the task or brief to name the reference (a markdown link works too). A value with
a `/`, a `~` or a file extension, and no spaces unless quoted, is a local path: it is read relative to the row's DIR, and
one that does not exist stops the whole swarm before any worker starts. Other text is passed on with a warning. Without a `DESIGN:` line the row
runs with a warning.

**Other accounts.** Everything [authmux](https://www.npmjs.com/package/authmux) manages can run a worker,
as KIND or with `run`/`retry -m`:

| KIND | runs on |
|---|---|
| `claude2`, `work`, … | that Claude profile (`authmux parallel --list`) |
| `claude-auto` | the Claude profile with most usage left, other than this session's |
| `codex:NAME` | real Codex on that saved login (`authmux list`; a unique part of the name will do) |
| `gpt-cloud` (use `run -e gpt-cloud`) | Codex cloud on your signed-in ChatGPT plan; a saved login takes over when it cannot see the repository |
| `codex:auto`, in a swarm also `gpt` | the saved Codex login with most usage left |

`fcc-worker accounts` lists them with the usage they have left. Before a start the account's own CLI is
asked for one word and reports its limits (kept 5 minutes). At `FCC_CLAUDE_MAX_USE` % (90), with an
expired login or when the usage cannot be read, the task starts on the session's own Claude account and
the launcher says so; a later `retry` stays there unless you add `-m ACCOUNT`. An account that does not
exist is rejected before any worker starts. authmux's active account is never switched. Kiro accounts
are not supported: authmux can only switch them for the whole machine.

In regular `run` and mixed mode, `read` requests the full shell and tells the worker
not to edit files; it is **not** an enforced read-only sandbox. `write` adds Edit and
Write. Give writers separate worktrees. Workers are instructed not to commit or push.
</details>

<details>
<summary><b>How a model is chosen</b>: the exact order</summary>

1. `-m MODEL` pins it: the worker waits for a slot on that provider and never switches.
2. Otherwise it round-robins over the models `fcc-diag --auto` found usable. If two or more are
   `ok`, only those are used; otherwise `slow` and `limited` (429) ones join the rotation. Models that are down or
   cooling down are skipped. The probe refreshes itself after 15 minutes.
3. If the provider has no free slot, the worker moves to a provider with room. If none has
   room, it queues.
4. With no probe data, it uses the server's default `MODEL` from `~/.fcc/.env`. Without one,
   Claude Code would send its own model name, which FCC does not know.
5. On a stall, timeout, error, a "done" without tool calls, or a write task that reports
   "done" but changed no file (`FCC_REQUIRE_WRITES=0` turns this off), it tries one more free
   model (`FCC_FREE_RETRIES`), then Claude only in mixed mode. Plain `-F off` disables both
   automatic takeover and free retries; use `--lean` to keep free retries.

**Cooldown:** a model that is itself at fault sits out for 10 minutes. A provider-wide 429 storm
lowers that provider's slots instead. The last two usable models are never cooled.
**Budget:** brief size, enabled tools and model output all affect provider usage.
The default lean limit is 24 Claude Code turns per attempt.
</details>

<details>
<summary><b>Tuning</b></summary>

- `FCC_MAX_ACTIVE` (6) limits concurrent free attempts across providers and
  sessions sharing the same `FCC_WORKER_DIR`. Separate roots have separate caps.
- `FCC_LEAN_MAX_TURNS` (24; a run that reaches it ends with the reason `max-turns` and gets no free retry), `FCC_CHECK_TIMEOUT` (600 seconds), `FCC_BACKOFF_MAX` (300 seconds),
  `FCC_DIAG_HISTORY_DAYS` (7 days of worker history for ranking).
  Provider backoff can extend the silence window but never the hard `-t` deadline.
  If a custom or invalid fallback list prevents an update, `fcc-diag --auto`
  returns 2 and workers leave the route to the server.
- Slots: `FCC_MAX_NVIDIA_NIM` (3), `FCC_MAX_OPEN_ROUTER` (4), `FCC_MAX_CEREBRAS` (1), or
  `FCC_MAX_WORKERS` for all. These are capped by the server's `PROVIDER_MAX_CONCURRENCY`.
- `FCC_STALL` (seconds of silence before a stall, 150), `FCC_FREE_RETRIES` (1),
  `FCC_REQUIRE_WRITES` (1: a write task must change a file),
  `FCC_CLAUDE_MODEL` (takeover model, `sonnet`), `FCC_CLAUDE_BIN`, `FCC_LANG=en|hu`
  (otherwise Claude Code's `language` setting is used).
- Worker files: `~/.fcc/workers/<id>/{meta,out.json,attempts.log,diag.txt}`.
</details>

## Optional integrations

- [FreeLLMAPI](https://github.com/tashfeenahmed/freellmapi): review
  [setup.sh](extras/freellmapi/setup.sh) and [register-fcc.sh](extras/freellmapi/register-fcc.sh)
  before running them. Both require the default local FCC profile (`~/.fcc`).
  Setup needs Linux, systemd, iproute2 and a fresh
  `FREELLMAPI_DIR` (default `~/freellmapi`). It builds a pinned Git archive,
  verifies the installed build on reruns, imports keys over stdin into the
  router database and installs a separate loopback-only user service. Registration
  requires the local `fcc-server` systemd user service and verifies both
  listeners before sending credentials. It refuses to overwrite a different
  endpoint or mismatched key. Neither runs during normal installation.
  Setup will not stop an unhealthy active router. Verify the unit and stop
  your own service before rerunning setup to repair it.
- [tmux popup](extras/tmux/freeswarm.tmux.conf): optional `prefix + F` for the
  all-session view. Codex's per-pane HUD does not need it.

## Star history

<a href="https://star-history.com/#opencue/freeswarm&Date">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="https://api.star-history.com/svg?repos=opencue/freeswarm&type=Date&theme=dark" />
    <img alt="Star history" src="https://api.star-history.com/svg?repos=opencue/freeswarm&type=Date" width="600" />
  </picture>
</a>

<div align="center">

MIT · Not affiliated with OpenAI, Anthropic, NVIDIA, OpenRouter or Cerebras.

</div>
