#!/usr/bin/env bash
# Swarm guards tests — covers spec sections A–D
set -euo pipefail
cd "$(dirname "$0")/.."

tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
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

# Test 13: low memory (MemAvailable < threshold)
(
  source <(sed -n '/^host_busy() {/,/^}/p' bin/fcc-worker)
  printf '1.0 1.0 1.0 1/100 12345\n' > "$tmp/loadavg"
  # MemAvailable: 1000 MiB = 1024000 kB < 2000 MiB
  printf 'MemAvailable: 1024000 kB\n' > "$tmp/meminfo"
  export FCC_PROC_LOADAVG="$tmp/loadavg" FCC_PROC_MEMINFO="$tmp/meminfo" FCC_NPROC=4 FCC_MAX_LOAD_PER_CPU=2.5 FCC_MIN_FREE_MB=2000
  host_busy && echo "ok: host_busy low memory" || { echo "FAIL: should be busy (low memory)"; exit 1; }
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

# --- Other Claude accounts ------------------------------------------------------
(
  acc=$tmp/accounts; mkdir -p "$acc/claude2" "$acc/claude3" "$acc/claude4" "$tmp/q"
  echo x > "$acc/claude2/.credentials.json"; echo x > "$acc/claude3/.credentials.json"
  cat > "$tmp/fake-claude" <<'FAKE'
#!/usr/bin/env bash
echo "$CLAUDE_CONFIG_DIR" >> "$CALLS"
[[ -n $REPORT ]] && echo "{\"type\":\"rate_limit_event\",\"rate_limit_info\":$REPORT}"
echo '{"type":"result"}'
[[ $REPORT != *rejected* ]]   # a refused account exits non-zero
FAKE
  chmod +x "$tmp/fake-claude"
  export PATH=/usr/bin:$PATH   # a python3 wrapper in the real HOME does not resolve here
  export FCC_CLAUDE_ACCOUNTS=$acc FCC_CLAUDE_BIN=$tmp/fake-claude CALLS=$tmp/calls ROOT=$tmp/q REPORT
  source <(sed -n '/^claude_account_dir() {/p; /^claude_account_ok() {/p; /^ACCOUNT_ENV=/p; /^claude_quota() {/,/^}/p' bin/fcc-worker)
  is() { [[ $2 == "$3" ]] || { echo "FAIL: $1: got '$2', want '$3'"; exit 1; }; echo "ok: $1"; }
  claude_account_ok claude2 || { echo "FAIL: logged-in account refused"; exit 1; }
  ! claude_account_ok claude4 || { echo "FAIL: account without login accepted"; exit 1; }
  ! claude_account_ok ../claude2 || { echo "FAIL: path accepted as account"; exit 1; }
  win() { echo "{\"status\":\"allowed\",\"unifiedWindows\":{\"five_hour\":{\"utilization\":$1,\"resetsAt\":100,\"status\":\"$2\"},\"seven_day\":{\"utilization\":$3,\"resetsAt\":200,\"status\":\"allowed\"}}}"; }
  REPORT=$(win 0.2 allowed 0.4); is "quota left" "$(claude_quota claude2)" "ok 40"
  is "asked on that account" "$(cat "$CALLS")" "$acc/claude2"
  claude_quota claude2 >/dev/null; is "quota asked once" "$(wc -l < "$CALLS")" 1
  REPORT=$(win 0.2 allowed 0.95); is "weekly window used up" "$(claude_quota claude3)" "full 200"
  rm -f "$ROOT"/.quota-*; REPORT=$(win 0.1 rejected 0.1); is "5-hour window refused" "$(claude_quota claude3)" "full 100"
  echo full > "$ROOT/.quota-claude3"; is "damaged cache ignored" "$(claude_quota claude3)" "full 100"
  rm -f "$ROOT"/.quota-*; REPORT=""; is "no report" "$(claude_quota claude3)" unknown
  [[ ! -e $ROOT/.quota-claude3 ]] || { echo "FAIL: unknown was cached"; exit 1; }
  mkdir -p "$tmp/acc-repo"
  echo "claude4 | a | $tmp/acc-repo | read | look" > "$tmp/acc-tasks"
  ! FCC_WORKER_DIR="$tmp/acc-w" bin/fcc-worker swarm -f "$tmp/acc-tasks" > "$tmp/out" 2>&1 || { echo "FAIL: swarm took an account without login"; exit 1; }
  grep -q "line 1: no logged-in Claude account 'claude4'" "$tmp/out" || { echo "FAIL: wrong message"; cat "$tmp/out"; exit 1; }
  echo "ok: swarm rejects an account without login"
)

echo "ok swarm-guards"
