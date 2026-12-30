#!/usr/bin/env bash
# Swarm guards tests — covers spec sections A–D
set -euo pipefail
cd "$(dirname "$0")/.."

tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
export FCC_GALLERY=off; unset FCC_GALLERY_DIR FCC_HOME
export HOME=$tmp FCC_WORKER_DIR="$tmp/.fcc/workers" FCC_SESSION_ID=test
mkdir -p "$HOME/.fcc" "$FCC_WORKER_DIR"

# --- Section A: swarm_rules() -------------------------------------------------

# Test 1: default built-in rules
(
  source <(sed -n '/^swarm_rules() {/,/^}/p' bin/fcc-worker)
  out=$(swarm_rules)
  [[ $out == "[swarm rules]"* ]] || { echo "FAIL: swarm_rules doesn't start with [swarm rules]"; exit 1; }
  [[ $out == *"Do not commit"* ]] || { echo "FAIL: swarm_rules missing 'Do not commit'"; exit 1; }
  [[ $out == *"Do not run full typecheck"* ]] || { echo "FAIL: swarm_rules missing 'Do not run full typecheck'"; exit 1; }
  [[ $out == *"End your answer with:"* ]] || { echo "FAIL: swarm_rules missing 'End your answer with'"; exit 1; }
  echo "ok: swarm_rules default"
)

# Test 2: FCC_SWARM_RULES_FILE override
(
  source <(sed -n '/^swarm_rules() {/,/^}/p' bin/fcc-worker)
  cat > "$tmp/custom-rules.txt" <<'EOF'
[custom rules]
- Only edit files in OWNS:
- No secrets.
EOF
  export FCC_SWARM_RULES_FILE="$tmp/custom-rules.txt"
  out=$(swarm_rules)
  [[ $out == "[custom rules]"* ]] || { echo "FAIL: swarm_rules didn't use FCC_SWARM_RULES_FILE"; exit 1; }
  [[ $out == *"Only edit files in OWNS:"* ]] || { echo "FAIL: custom rules content missing"; exit 1; }
  echo "ok: swarm_rules override"
)

# Test 3: FCC_SWARM_RULES_FILE unreadable falls back to default
(
  source <(sed -n '/^swarm_rules() {/,/^}/p' bin/fcc-worker)
  export FCC_SWARM_RULES_FILE="$tmp/nonexistent.txt"
  out=$(swarm_rules)
  [[ $out == "[swarm rules]"* ]] || { echo "FAIL: swarm_rules didn't fall back to default"; exit 1; }
  echo "ok: swarm_rules fallback"
)

# --- Section B: owns_conflict() -----------------------------------------------

# Test 4: equal path conflict
(
  source <(sed -n '/^owns_conflict() {/,/^}/p' bin/fcc-worker)
  printf '1\t/home/deadpool/a/b.ts\n2\t/home/deadpool/a/b.ts\n' | owns_conflict > "$tmp/out" 2>&1 && { echo "FAIL: equal path should exit 1"; exit 1; }
  grep -q 'line 1 and line 2 both own /home/deadpool/a/b.ts' "$tmp/out" || { echo "FAIL: wrong conflict message for equal paths"; cat "$tmp/out"; exit 1; }
  echo "ok: owns_conflict equal path"
)

# Test 5: directory prefix conflict (a/b vs a/b/c.ts)
(
  source <(sed -n '/^owns_conflict() {/,/^}/p' bin/fcc-worker)
  printf '3\t/home/deadpool/a/b\n4\t/home/deadpool/a/b/c.ts\n' | owns_conflict > "$tmp/out" 2>&1 && { echo "FAIL: dir prefix should exit 1"; exit 1; }
  grep -q 'line 3 and line 4 both own /home/deadpool/a/b' "$tmp/out" || { echo "FAIL: wrong conflict message for dir prefix"; cat "$tmp/out"; exit 1; }
  echo "ok: owns_conflict dir prefix"
)

# Test 6: reverse directory prefix conflict (a/b/c.ts vs a/b)
(
  source <(sed -n '/^owns_conflict() {/,/^}/p' bin/fcc-worker)
  printf '5\t/home/deadpool/x/y.ts\n6\t/home/deadpool/x\n' | owns_conflict > "$tmp/out" 2>&1 && { echo "FAIL: reverse dir prefix should exit 1"; exit 1; }
  grep -q 'line 5 and line 6 both own /home/deadpool/x' "$tmp/out" || { echo "FAIL: wrong conflict message for reverse dir prefix"; cat "$tmp/out"; exit 1; }
  echo "ok: owns_conflict reverse dir prefix"
)

# Test 7: disjoint paths — silent, exit 0
(
  source <(sed -n '/^owns_conflict() {/,/^}/p' bin/fcc-worker)
  printf '7\t/home/deadpool/a/b.ts\n8\t/home/deadpool/c/d.ts\n' | owns_conflict > "$tmp/out" 2>&1 || { echo "FAIL: disjoint paths should exit 0"; exit 1; }
  [[ -s "$tmp/out" ]] && { echo "FAIL: disjoint paths should be silent"; cat "$tmp/out"; exit 1; }
  echo "ok: owns_conflict disjoint"
)

# Test 8: multiple lines, first conflict reported
(
  source <(sed -n '/^owns_conflict() {/,/^}/p' bin/fcc-worker)
  printf '9\t/home/deadpool/p/q.ts\n10\t/home/deadpool/p/q.ts\n11\t/home/deadpool/r/s.ts\n' | owns_conflict > "$tmp/out" 2>&1 && { echo "FAIL: should exit 1"; exit 1; }
  grep -q 'line 9 and line 10 both own /home/deadpool/p/q.ts' "$tmp/out" || { echo "FAIL: should report first conflict"; cat "$tmp/out"; exit 1; }
  echo "ok: owns_conflict first conflict"
)

# --- Section C: brief command -------------------------------------------------

# Test 9: brief default name
(
  source <(sed -n '/^cmd_brief() {/,/^}/p' bin/fcc-worker)
  out=$(cmd_brief)
  [[ $out == "# task"* ]] || { echo "FAIL: brief default name"; exit 1; }
  [[ $out == *"GOAL:"* ]] || { echo "FAIL: brief missing GOAL"; exit 1; }
  [[ $out == *"OWNS:"* ]] || { echo "FAIL: brief missing OWNS"; exit 1; }
  [[ $out == *"DO NOT TOUCH:"* ]] || { echo "FAIL: brief missing DO NOT TOUCH"; exit 1; }
  [[ $out == *"DONE WHEN:"* ]] || { echo "FAIL: brief missing DONE WHEN"; exit 1; }
  [[ $out == *"NOTES:"* ]] || { echo "FAIL: brief missing NOTES"; exit 1; }
  echo "ok: brief default"
)

# Test 10: brief custom name
(
  source <(sed -n '/^cmd_brief() {/,/^}/p' bin/fcc-worker)
  out=$(cmd_brief demo)
  [[ $out == "# demo"* ]] || { echo "FAIL: brief custom name"; exit 1; }
  echo "ok: brief custom name"
)

# Test 11: brief via CLI dispatch
out=$(bin/fcc-worker brief demo 2>&1)
[[ $out == "# demo"* ]] || { echo "FAIL: CLI brief demo"; exit 1; }
[[ $out == *"OWNS:"* ]] || { echo "FAIL: CLI brief missing OWNS"; exit 1; }
echo "ok: CLI brief"

# --- Section D: host_busy() ---------------------------------------------------

# Test 12: high load average (load / cpus > threshold)
(
  source <(sed -n '/^host_busy() {/,/^}/p' bin/fcc-worker)
  # loadavg: 10.0 5.0 2.0  2/100 12345  -> 10.0 / 4 = 2.5, threshold 2.5 -> NOT > (equal), so not busy
  # Make it 11.0 / 4 = 2.75 > 2.5 -> busy
  printf '11.0 5.0 2.0 2/100 12345\n' > "$tmp/loadavg"
  printf 'MemAvailable: 8000000 kB\n' > "$tmp/meminfo"
  export FCC_PROC_LOADAVG="$tmp/loadavg" FCC_PROC_MEMINFO="$tmp/meminfo" FCC_NPROC=4 FCC_MAX_LOAD_PER_CPU=2.5 FCC_MIN_FREE_MB=2000
  host_busy && echo "ok: host_busy high load" || { echo "FAIL: should be busy (high load)"; exit 1; }
)

# Test 13: the memory gate waits, lets waiters go one at a time, and gives up without starting
(
  source <(sed -n '/^meta_get() {/,/^}/p;/^meta_set() {/,/^}/p;/^MEM_START_GAP=/,/^# The blocking form/p' bin/fcc-worker)
  ROOT=$tmp/mem; mkdir -p "$ROOT/a" "$ROOT/b" "$ROOT/c"
  export FCC_PROC_MEMINFO="$tmp/meminfo"
  unset FCC_MIN_FREE_MB FCC_LOAD_WAIT_MAX
  step() { local rc=0; mem_step "$ROOT/$1" || rc=$?; [[ $rc == "$2" ]] || { echo "FAIL: memory gate, $3: got $rc, want $2"; exit 1; }; }
  mem() { echo "MemAvailable: $(($1 * 1024)) kB" > "$tmp/meminfo"; }
  mem 2500; step a 1 "below the 3072 default"
  [[ $(meta_get "$ROOT/a" waiting_reason) == "low memory: 2500 MiB free, needs 3072" ]] || { echo "FAIL: no reason"; exit 1; }
  FCC_MIN_FREE_MB=0 step b 0 "0 turns it off"
  mem 8000; step a 0 "memory is back"
  [[ -z $(meta_get "$ROOT/a" waiting_reason) ]] || { echo "FAIL: reason not cleared"; exit 1; }
  [[ ! -e $ROOT/.mem-start ]] || { echo "FAIL: a poll wrote the start stamp"; exit 1; }
  mem_start || { echo "FAIL: first waiter may not start"; exit 1; }
  step b 1 "second waiter right after the first"
  if mem_start; then echo "FAIL: two starts inside the gap"; exit 1; fi
  MEM_SINCE=$(($(date +%s) - 600)); step b 75 "held back by the spacing for the longest wait"
  echo $(($(date +%s) - MEM_START_GAP)) > "$ROOT/.mem-start"; step b 0 "second waiter after the gap"
  mem 100; MEM_SINCE=$(($(date +%s) - 600)); FCC_LOAD_WAIT_MAX=08 step c 75 "a leading zero is decimal"
  rm "$ROOT/.mem-start"; mkdir "$ROOT/.mem-start"; mem 8000; MEM_WAITED=1
  step c 0 "unusable stamp file"; mem_start 2>/dev/null || { echo "FAIL: unusable stamp blocks the start"; exit 1; }
  mem 100; MEM_SINCE=$(($(date +%s) - 600)); step c 75 "still short after the longest wait"
  [[ $(meta_get "$ROOT/c" reason) == "not started: low memory: 100 MiB free"* ]] || { echo "FAIL: no give-up report"; exit 1; }
  MEM_SINCE=$(($(date +%s) - 600)); FCC_LOAD_WAIT_MAX=0 step c 1 "no limit"
  echo "ok: memory gate"
)

# Test 14: both disabled with 0
(
  source <(sed -n '/^host_busy() {/,/^}/p' bin/fcc-worker)
  printf '100.0 100.0 100.0 1/100 12345\n' > "$tmp/loadavg"
  printf 'MemAvailable: 100 kB\n' > "$tmp/meminfo"
  export FCC_PROC_LOADAVG="$tmp/loadavg" FCC_PROC_MEMINFO="$tmp/meminfo" FCC_NPROC=4 FCC_MAX_LOAD_PER_CPU=0 FCC_MIN_FREE_MB=0
  host_busy && { echo "FAIL: should NOT be busy (both disabled)"; exit 1; } || echo "ok: host_busy disabled"
)

# Test 15: unreadable files = not busy
(
  source <(sed -n '/^host_busy() {/,/^}/p' bin/fcc-worker)
  export FCC_PROC_LOADAVG="$tmp/nonexistent_loadavg" FCC_PROC_MEMINFO="$tmp/nonexistent_meminfo" FCC_NPROC=4 FCC_MAX_LOAD_PER_CPU=2.5 FCC_MIN_FREE_MB=2000
  host_busy && { echo "FAIL: should NOT be busy (unreadable files)"; exit 1; } || echo "ok: host_busy unreadable"
)

# Test 16: normal conditions = not busy
(
  source <(sed -n '/^host_busy() {/,/^}/p' bin/fcc-worker)
  printf '1.0 1.0 1.0 1/100 12345\n' > "$tmp/loadavg"
  printf 'MemAvailable: 8000000 kB\n' > "$tmp/meminfo"
  export FCC_PROC_LOADAVG="$tmp/loadavg" FCC_PROC_MEMINFO="$tmp/meminfo" FCC_NPROC=4 FCC_MAX_LOAD_PER_CPU=2.5 FCC_MIN_FREE_MB=2000
  host_busy && { echo "FAIL: should NOT be busy (normal)"; exit 1; } || echo "ok: host_busy normal"
)

# Test 17: overlap inside one worker is not a conflict
(
  source <(sed -n '/^owns_conflict() {/,/^}/p' bin/fcc-worker)
  printf '3\t/w/src\n3\t/w/src/x.ts\n3\t/w/src/x.ts\n4\t/w/other.ts\n' | owns_conflict > "$tmp/out" 2>&1 || { echo "FAIL: same-row overlap must not conflict"; cat "$tmp/out"; exit 1; }
  echo "ok: owns_conflict same row"
)

# Test 18: end to end — prose after OWNS: on an inline row is ignored, backticks are stripped,
# and a real overlap still aborts before any worker starts.
(
  mkdir -p "$tmp/e2e/repo"
  cat > "$tmp/e2e/tasks.txt" <<EOF
# rows 3-6 are tasks
free | a | $tmp/e2e/repo | write | OWNS: a.ts Add retry tests
free | b | $tmp/e2e/repo | write | OWNS: b.ts Add retry tests

free | c | $tmp/e2e/repo | write | OWNS: \`c.ts\`, d/ fix things
free | e | $tmp/e2e/repo | write | OWNS: ./c.ts
EOF
  set +e
  FCC_CLAUDE_BIN=/bin/true FCC_WORKER_DIR="$tmp/e2e/w" bin/fcc-worker swarm -f "$tmp/e2e/tasks.txt" > "$tmp/e2e/out" 2>&1; rc=$?
  set -e
  [[ $rc == 2 ]] || { echo "FAIL: overlap should exit 2 (got $rc)"; cat "$tmp/e2e/out"; exit 1; }
  grep -q "line 5 and line 6 both own $tmp/e2e/repo/c.ts" "$tmp/e2e/out" || { echo "FAIL: wrong e2e conflict"; cat "$tmp/e2e/out"; exit 1; }
  ! grep -qi "Add\|retry" "$tmp/e2e/out" || { echo "FAIL: prose was parsed as a path"; cat "$tmp/e2e/out"; exit 1; }
  [[ ! -d $tmp/e2e/w ]] || [[ -z $(ls -A "$tmp/e2e/w") ]] || { echo "FAIL: a worker was started"; exit 1; }
  echo "ok: swarm e2e OWNS parsing"
)

# Test 19: the load gate gives up after FCC_LOAD_WAIT_MAX (static check of the wait cap)
grep -q 'FCC_LOAD_WAIT_MAX:-600' bin/fcc-worker || { echo "FAIL: load gate has no wait cap"; exit 1; }
echo "ok: load gate wait cap"

# --- authmux accounts -------------------------------------------------------------
(
  acc=$tmp/accounts cx=$tmp/codex
  mkdir -p "$acc"/{claude2,work,claude4} "$cx/accounts" "$tmp/q" "$tmp/acc-repo"
  for a in claude2 work; do echo x > "$acc/$a/.credentials.json"; done
  for a in one@x.test two@x.test; do echo "$a" > "$cx/accounts/$a.json"; done
  printf 'model = "m1"\n[mcp_servers.x]\nmodel = "no"\n' > "$cx/config.toml"
  cat > "$tmp/fake-claude" <<'FAKE'
#!/usr/bin/env bash
echo "${CLAUDE_CONFIG_DIR##*/} ${CLAUDE_CODE_OAUTH_TOKEN:-}" >> "$CALLS"
r=$(cat "$CLAUDE_CONFIG_DIR/report" 2>/dev/null)
[[ -n $r ]] && echo "{\"type\":\"rate_limit_event\",\"rate_limit_info\":$r}"
if [[ -f $CLAUDE_CONFIG_DIR/says ]]; then echo "{\"type\":\"result\",\"is_error\":true,\"result\":\"$(cat "$CLAUDE_CONFIG_DIR/says")\"}"; else echo '{"type":"result"}'; fi
[[ $r != *rejected* ]]   # a refused account exits non-zero
FAKE
  cat > "$tmp/fake-codex" <<'FAKE'
#!/usr/bin/env bash
who=$(cat "$CODEX_HOME/auth.json"); cat > /dev/null
case $who in
  one*) mkdir -p "$CODEX_HOME/sessions"
        echo '{"payload":{"rate_limits":{"primary":{"used_percent":7.0,"resets_at":100},"secondary":null}}}' > "$CODEX_HOME/sessions/a.jsonl"
        rm "$CODEX_HOME/auth.json"; echo "one refreshed" > "$CODEX_HOME/auth.json" ;;   # a CLI that replaces the file
  *) echo '{"type":"error","message":"Your access token could not be refreshed. Please log out and sign in again."}'; exit 1 ;;
esac
FAKE
  chmod +x "$tmp"/fake-claude "$tmp"/fake-codex
  export PATH=/usr/bin:$PATH   # a python3 wrapper in the real HOME does not resolve here
  export FCC_CLAUDE_ACCOUNTS=$acc FCC_CODEX_ACCOUNTS=$cx FCC_CLAUDE_BIN=$tmp/fake-claude FCC_CODEX_BIN=$tmp/fake-codex CALLS=$tmp/calls FCC_WORKER_DIR=$tmp/q
  export CLAUDE_CODE_OAUTH_TOKEN=session CLAUDE_CONFIG_DIR=$tmp/runtime@claude9/claude
  is() { [[ $2 == "$3" ]] || { echo "FAIL: $1: got '$2', want '$3'"; exit 1; }; echo "ok: $1"; }
  no() { ! bin/fcc-accounts check "$2" 2>/dev/null || { echo "FAIL: $1"; exit 1; }; echo "ok: $1"; }
  pick() { bin/fcc-accounts pick "$1"; }
  win() { echo "{\"status\":\"allowed\",\"unifiedWindows\":{\"five_hour\":{\"utilization\":$2,\"resetsAt\":100,\"status\":\"$3\"},\"seven_day\":{\"utilization\":$4,\"resetsAt\":200,\"status\":\"allowed\"}}}" > "$acc/$1/report"; }
  bin/fcc-accounts check work; no "no login" claude4; no "path" ../claude2; no "unknown account" codex:nobody; no "ambiguous account" codex:x.test
  win claude2 0.2 allowed 0.4; win work 0.1 allowed 0.1
  is "usage left" "$(pick claude2)" "ok claude2 40"
  is "asked on that account, without the session's token" "$(cat "$CALLS")" "claude2 "
  pick claude2 >/dev/null; is "asked once" "$(wc -l < "$CALLS")" 1
  is "auto takes the least used" "$(pick claude-auto)" "ok work 10"
  is "auto leaves out the session's own" "$(CLAUDE_CONFIG_DIR=$acc/work pick claude-auto)" "ok claude2 40"
  rm -f "$tmp"/q/.quota-*; win claude2 0.2 allowed 0.95; win work 0.1 rejected 0.1
  is "weekly window used up" "$(pick claude2)" "full claude2 200"
  is "5-hour window refused" "$(pick work)" "full work 100"
  is "auto with none left" "$(pick claude-auto)" "full claude-auto 100"
  echo full > "$tmp/q/.quota-work"; is "damaged cache ignored" "$(pick work)" "full work 100"
  rm -f "$tmp"/q/.quota-* "$acc/work/report"; is "no report" "$(pick work)" "unknown work"
  touch -d "-2 minutes" "$tmp/q/.quota-work"; win work 0.1 allowed 0.1; is "unreadable is asked again" "$(pick work)" "ok work 10"
  rm -f "$tmp"/q/.quota-* "$acc/work/report"
  echo "Login expired · Run /login to sign in again" > "$acc/work/says"; is "claude login expired" "$(pick work)" "login work"
  rm -f "$tmp"/q/.quota-*; echo "Claude Code can't use your Claude subscription" > "$acc/work/says"; is "subscription ended" "$(pick work)" "plan work"
  is "codex by part of the name" "$(pick codex:ONE)" "ok codex:one@x.test 7"
  is "a replaced login is handed back" "$(cat "$cx/accounts/one@x.test.json")" "one refreshed"
  home=$(bin/fcc-accounts home codex:one@x.test)
  [[ -L $home/auth.json ]] || { echo "FAIL: login is not a link"; exit 1; }
  is "only the model is taken over" "$(grep -v '^#' "$home/config.toml")" 'model = "m1"'
  is "codex login expired" "$(pick codex:two)" "login codex:two@x.test"
  ! bin/fcc-accounts home codex:one 2>/dev/null || { echo "FAIL: home took a part of a name"; exit 1; }
  login() { echo "{\"tokens\":{\"account_id\":\"w1\",\"id_token\":\"x.$(printf '{"sub":"%s"}' "$1" | base64 -w0 | tr -d =).x\",\"r\":\"$2\"}}"; }
  login u1 old > "$cx/accounts/alpha.json"; login u2 old > "$cx/accounts/beta.json"; login u2 new > "$cx/auth.json"
  is "the live login stands for its account" "$(readlink "$(bin/fcc-accounts home codex:beta)/auth.json")" "$cx/auth.json"
  is "other logins keep their copy" "$(readlink "$(bin/fcc-accounts home codex:alpha)/auth.json")" "$cx/accounts/alpha.json"
  home=$(bin/fcc-accounts home codex:beta); rm "$home/auth.json"; login u2 newer > "$home/auth.json"; login u3 other > "$cx/auth.json"
  bin/fcc-accounts home codex:beta > /dev/null
  is "a login is never written over another one" "$(cat "$cx/auth.json")" "$(login u3 other)"
  is "it goes back to its own saved copy" "$(cat "$cx/accounts/beta.json")" "$(login u2 newer)"
  echo '{"OPENAI_API_KEY":"x"}' > "$cx/auth.json"; no "unknown live login: no Codex accounts" codex:beta
  rm "$cx/auth.json" "$cx/accounts/"{alpha,beta}.json
  is "codex auto" "$(pick codex:auto)" "ok codex:one@x.test 7"
  touch -d '+5 seconds' "$cx/accounts/two@x.test.json"; echo one-again > "$cx/accounts/two@x.test.json"; touch -d '+5 seconds' "$cx/accounts/two@x.test.json"
  is "used again after a new login" "$(pick codex:two)" "ok codex:two@x.test 7"
  for row in "claude4:no logged-in Claude account 'claude4'" "nosuch:line 1: KIND must be" "codex:nobody:no saved Codex account matches 'nobody'"; do
    kind=${row%:*}; [[ $row != nosuch* ]] || kind=nosuch
    echo "$kind | a | $tmp/acc-repo | read | look" > "$tmp/acc-tasks"
    ! bin/fcc-worker swarm -f "$tmp/acc-tasks" > "$tmp/out" 2>&1 || { echo "FAIL: swarm took $kind"; exit 1; }
    grep -qF "${row#"$kind":}" "$tmp/out" || { echo "FAIL: wrong message for $kind"; cat "$tmp/out"; exit 1; }
  done
  echo "work | a | $tmp/acc-repo | read | look" > "$tmp/acc-tasks"
  ! bin/fcc-worker swarm -F off -f "$tmp/acc-tasks" > "$tmp/out" 2>&1 || { echo "FAIL: -F off took a paid account"; exit 1; }
  [[ -z $(ls "$tmp/q") ]] || { echo "FAIL: a worker was started"; exit 1; }
  echo "ok: swarm rejects accounts it cannot use"
)

# --- KIND design ------------------------------------------------------------------
(
  d=$tmp/design
  mkdir -p "$d/repo" "$d/accounts/work" "$d/none" "$d/calls"
  echo x > "$d/accounts/work/.credentials.json"
  # A copy whose `run` only records what swarm passes to it: no worker is ever launched.
  sed 's|^  run) shift; cmd_run "\$@" ;;$|  run) shift; . "$FCC_TEST_RUN_STUB" ;;|' bin/fcc-worker > "$d/fcc-worker"
  grep -qF 'FCC_TEST_RUN_STUB' "$d/fcc-worker" || { echo "FAIL: could not stub run"; exit 1; }
  chmod +x "$d/fcc-worker"
  cat > "$d/run-stub" <<'STUB'
args=$*
while [[ $1 != -n ]]; do shift; done
printf '%s\n' "$args" > "$CALLS_DIR/$2.args"
cat > "$CALLS_DIR/$2.prompt"
echo "id-$2"
STUB
  export PATH=/usr/bin:$PATH FCC_BIN_DIR=$PWD/bin FCC_CLAUDE_BIN=/bin/true FCC_CODEX_ACCOUNTS=$d/none
  export FCC_CLAUDE_ACCOUNTS=$d/accounts FCC_TEST_RUN_STUB=$d/run-stub CALLS_DIR=$d/calls FCC_WORKER_DIR=$d/q
  unset FCC_SWARM_RULES_FILE FCC_DESIGN_RULES_FILE
  fail() { echo "FAIL: $1"; cat "$d/out"; exit 1; }
  swarm() { rm -f "$d"/calls/*; "$d/fcc-worker" swarm -f "$d/tasks" "$@" > "$d/out" 2>&1; }
  printf 'free | plain | %s | read | restyle the landing page\ndesign | look | %s | write | polish\n' "$d/repo" "$d/repo" > "$d/tasks"

  swarm || fail "design swarm failed"
  grep -q -- '-m claude-auto ' "$d/calls/look.args" || fail "design did not take the account path"
  grep -q '^design  *look  *id-look$' "$d/out" || fail "listing does not show design"
  ! grep -q -- ' -m ' "$d/calls/plain.args" || fail "a free row was upgraded"
  echo "ok: design runs as claude-auto"

  p=$(cat "$d/calls/look.prompt")
  [[ $p == "[swarm rules]"*"[design rules]"*"*.dc.html"*"375px"*"polish" ]] || fail "design block missing or misplaced"
  ! grep -qF '[design rules]' "$d/calls/plain.prompt" || fail "design block on a free row"
  echo "ok: design rules only on design rows"

  printf '[my design rules]\n' > "$d/rules"
  FCC_DESIGN_RULES_FILE=$d/rules swarm || fail "swarm with a design rules file failed"
  grep -qF '[my design rules]' "$d/calls/look.prompt" && ! grep -qF '[design rules]' "$d/calls/look.prompt" ||
    fail "FCC_DESIGN_RULES_FILE not used"
  ! grep -qF '[my design rules]' "$d/calls/plain.prompt" || fail "custom design block on a free row"
  echo "ok: design rules override"

  FCC_DESIGN_RULES_FILE=$d/rules swarm --no-rules || fail "--no-rules swarm failed"
  [[ $(cat "$d/calls/look.prompt") == polish ]] || fail "--no-rules kept a rules block"
  echo "ok: design --no-rules"

  mkdir -p "$d/codex/accounts"; echo '{"tokens":{"account_id":"u1","refresh_token":"r"}}' > "$d/codex/accounts/one@x.test.json"
  cp "$d/tasks" "$d/tasks.design"
  printf 'gpt | real | %s | read | look\ncodex | gratis | %s | read | look\n' "$d/repo" "$d/repo" > "$d/tasks"
  FCC_CODEX_ACCOUNTS=$d/codex swarm || fail "gpt swarm failed"
  grep -q -- '-m codex:auto ' "$d/calls/real.args" || fail "gpt is not the real Codex"
  grep -q -- '-e codex ' "$d/calls/gratis.args" && ! grep -q -- ' -m ' "$d/calls/gratis.args" || fail "codex is no longer free"
  ! FCC_CODEX_ACCOUNTS=$d/codex swarm -F off || fail "-F off took gpt"
  mv "$d/tasks.design" "$d/tasks"
  echo "ok: gpt is the real Codex, codex stays free"

  FCC_CLAUDE_ACCOUNTS=$d/none swarm || fail "design without accounts failed"
  grep -q -- '-m claude ' "$d/calls/look.args" || fail "no fallback to claude"
  grep -q '^design  *look ' "$d/out" || fail "fallback listing does not show design"
  grep -qF '[design rules]' "$d/calls/look.prompt" || fail "fallback lost the design block"
  echo "ok: design without accounts runs as claude"

  for flag in "-F off" --lean; do
    for dir in accounts none; do
      rc=0; FCC_CLAUDE_ACCOUNTS=$d/$dir swarm $flag || rc=$?
      [[ $rc == 2 ]] || fail "$flag took a design row (exit $rc)"
      grep -qF 'line 2: claude is not allowed with -F off' "$d/out" || fail "wrong $flag message"
      [[ -z $(ls -A "$d/calls") ]] || fail "$flag: a worker was started"
    done
  done
  echo "ok: design rejected with -F off and --lean"
)

echo "ok swarm-guards"
