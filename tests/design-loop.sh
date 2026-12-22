#!/usr/bin/env bash
# KIND design: required screenshots, the reviewer, DESIGN references and the warnings.
# Real launcher, stub Claude. No real model, account, browser or network.
set -euo pipefail
cd "$(dirname "$0")/.."
repo=$PWD
tmp=$(mktemp -d)
trap 'for f in "$tmp"/.fcc/workers/*/pid; do [[ -f ${f%pid}exit ]] || kill "$(cat "$f" 2>/dev/null)" 2>/dev/null || true; done; rm -rf -- "$tmp"' EXIT
export HOME=$tmp FCC_WORKER_DIR="$tmp/.fcc/workers" FCC_SESSION_ID=test PATH="$tmp/bin:/usr/bin:/bin"
export FCC_BIN_DIR=$repo/bin FCC_CLAUDE_BIN=$tmp/bin/claude FCC_CLAUDE_ACCOUNTS=$tmp/accounts FCC_CODEX_ACCOUNTS=$tmp/none
unset TMUX TMUX_PANE FCC_URL FCC_HOME FCC_SWARM_RULES_FILE FCC_DESIGN_RULES_FILE FCC_DESIGN_CRITIC FCC_DESIGN_CRITIC_TIMEOUT CLAUDE_CONFIG_DIR
mkdir -p "$tmp/bin" "$FCC_WORKER_DIR" "$tmp/accounts"
ln -s /bin/true "$tmp/bin/systemctl"; ln -s /bin/false "$tmp/bin/systemd-run"; ln -s /bin/true "$tmp/bin/tmux"

# The task text steers the stub: SHOTS:… for the design worker, CRITIC:… for the reviewer.
cat > "$FCC_CLAUDE_BIN" <<'FAKE'
#!/usr/bin/env python3
import json, os, re, struct, sys, time
args = sys.argv[1:]
critic = any("design reviewer" in a for a in args)
text = sys.stdin.read() if critic else json.loads(sys.stdin.readline())["message"]["content"]
folder = re.search(r"^  Folder: (.*)$", text, re.M)
w = os.path.dirname(os.getcwd()) if critic else os.path.dirname(folder.group(1)) if folder else None
def mode(key, default):
    m = re.search(key + r":(\w+)", text)
    return m.group(1) if m else default
def say(**event): print(json.dumps(event), flush=True)
def use(name, **params): say(type="assistant", message={"content": [{"type": "tool_use", "id": "t", "name": name, "input": params}]})
calls = []
if w:
    record = {"who": "critic" if critic else "worker", "args": args, "text": text, "cwd": os.getcwd(),
              "home": os.environ.get("CLAUDE_CONFIG_DIR", "")}
    with open(w + "/calls", "a") as f: f.write(json.dumps(record) + "\n")
    calls = [json.loads(l)["who"] for l in open(w + "/calls")]
if critic:
    how = mode("CRITIC", "pass")
    if how == "hang": time.sleep(60)
    if how == "fail": sys.exit(1)
    if how != "noread":
        for name in ("mobile.png", "desktop.png"):
            assert os.path.isfile(name)
            use("Read", file_path=os.getcwd() + "/" + name)
    answer = {"pass": "Looks right.\nVERDICT: PASS", "noread": "VERDICT: PASS", "error": "VERDICT: PASS",
              "silent": "Looks fine to me, a clear PASS.", "fix": "- the header overlaps the menu at 375px\nVERDICT: FIX"}[how]
    say(type="result", is_error=how == "error", result=answer)
    sys.exit(0)
how = mode("SHOTS", "ok")
if how == "once": how = "none" if calls.count("worker") == 1 else "ok"
if folder and how != "none":
    for name, width in (("mobile.png", 500 if how == "wide" else 375), ("desktop.png", 1280)):
        path = folder.group(1) + "/" + name
        with open(path, "wb") as f:
            f.write(b"\x89PNG\r\n\x1a\n" + struct.pack(">I4sII", 13, b"IHDR", width, 800) + bytes(9))
        if how == "stale": os.utime(path, (time.time() - 3600,) * 2)
use("Bash", command="true")
say(type="result", is_error=False, result="SECRET-ANSWER", num_turns=1)
FAKE
chmod +x "$FCC_CLAUDE_BIN"

fail() { echo "FAIL: $1"; [[ -z ${2:-} ]] || cat "$2"; exit 1; }
declare -A ids=()
start() {  # NAME ACCESS TASK… — one design row per swarm, so each case keeps its own environment
  local name=$1 acc=$2; shift 2
  mkdir -p "$tmp/$name"
  printf 'design | %s | %s | %s | @%s\n' "$name" "$tmp/$name" "$acc" "$tmp/$name.md" > "$tmp/$name.tasks"
  printf '%s\n' "$@" > "$tmp/$name.md"
  "$repo/bin/fcc-worker" swarm -f "$tmp/$name.tasks" > "$tmp/$name.out" 2>&1 || fail "$name did not start" "$tmp/$name.out"
  ids[$name]=$(awk '$1 == "design" { print $3 }' "$tmp/$name.out")
  [[ -n ${ids[$name]} ]] || fail "$name has no id" "$tmp/$name.out"
}
wd() { printf '%s' "$FCC_WORKER_DIR/${ids[$1]}"; }
finish() {
  local i; for ((i = 0; i < 300; i++)); do [[ -f $(wd "$1")/exit ]] && return; sleep .1; done
  fail "$1 did not finish" "$(wd "$1")/attempts.log"
}
runs() {  # NAME → "worker critic …"
  python3 -I -c 'import json,sys; print(" ".join(json.loads(l)["who"] for l in open(sys.argv[1])))' "$(wd "$1")/calls"
}
call() {  # NAME INDEX FIELD
  python3 -I -c 'import json,sys; v=json.loads(open(sys.argv[1]).readlines()[int(sys.argv[2])])[sys.argv[3]]
print(" ".join(v) if isinstance(v, list) else v)' "$(wd "$1")/calls" "$2" "$3"
}
state() { "$repo/bin/fcc-worker" status | awk -v id="${ids[$1]}" '$1 == id { print $2 }'; }
result() { "$repo/bin/fcc-worker" result "${ids[$1]}" > "$tmp/result"; }
expect() {  # NAME STATE RUNS TEXT-IN-RESULT
  finish "$1"; result "$1"
  [[ $(state "$1") == "$2" ]] || fail "$1: state $(state "$1"), not $2" "$(wd "$1")/attempts.log"
  [[ $(runs "$1") == "$3" ]] || fail "$1: runs were '$(runs "$1")', not '$3'" "$(wd "$1")/attempts.log"
  grep -qF -- "$4" "$tmp/result" || fail "$1: result lacks '$4'" "$tmp/result"
}

echo brand > "$tmp/brand.md"
mkdir -p "$tmp/accounts/work"; echo x > "$tmp/accounts/work/.credentials.json"; echo 'ok 10' > "$FCC_WORKER_DIR/.quota-work"
start pass write "DESIGN: $tmp/brand.md" "DESIGN: https://example.com/mock" "polish the header"
start missing write "SHOTS:none"
start once write "SHOTS:once"
start wide write "SHOTS:wide"
start stale write "SHOTS:stale"
start fix write "CRITIC:fix"
start silent write "CRITIC:silent"
start noread write "CRITIC:noread"
start crash write "CRITIC:fail"
start cerror write "CRITIC:error"
FCC_DESIGN_CRITIC_TIMEOUT=1 start slow write "CRITIC:hang"
FCC_DESIGN_CRITIC=off start off write "CRITIC:fix"
start ro read "SHOTS:none"
start stop write "CRITIC:hang"
# The account path: `run` with an account, as `design` does when authmux has one.
mkdir -p "$tmp/acct"
ids[acct]=$("$repo/bin/fcc-worker" run -m work -k design -n acct -d "$tmp/acct" -a write "polish")

for ((i = 0; i < 300; i++)); do
  grep -qs '"who": "critic"' "$(wd stop)/calls" && break; sleep .1
done
"$repo/bin/fcc-worker" stop "${ids[stop]}" >/dev/null || fail "could not stop during the review"

expect missing no-shots "worker worker" "no valid screenshots: mobile.png missing, desktop.png missing"
[[ $(cat "$(wd missing)/exit") == 4 ]] || fail "wrong exit code for missing screenshots"
[[ $(call missing 1 text) == *"did not leave valid screenshots"* ]] || fail "the retry was not told why"
echo "ok: missing screenshots: one more attempt, then no-shots"
expect once "done" "worker worker critic" "--- critic: PASS ---"
echo "ok: screenshots on the second attempt"
expect wide no-shots "worker worker" "mobile.png is 500px wide, not 375px"
echo "ok: wrong width"
expect stale no-shots "worker worker" "mobile.png is older than the attempt"
echo "ok: stale screenshots"

expect pass "done" "worker critic" "--- critic: PASS ---"
shots=$(wd pass)/shots
[[ $(stat -c %a "$shots") == 700 && -z $(ls -A "$tmp/pass") ]] || fail "screenshot folder not private or in the project"
[[ $(call pass 0 args) == *"--add-dir $shots"* && $(call pass 0 args) != *dangerously* ]] || fail "worker cannot write the folder"
[[ $(call pass 0 text) == *"--window-size=1280,800"*"--window-size=375,812"* ]] || fail "worker was not told how"
a=$(call pass 1 args); t=$(call pass 1 text)
[[ $a == *"--tools Read Glob Grep WebFetch --allowedTools Read Glob Grep WebFetch(domain:example.com) "* ]] || fail "reviewer tools: $a"
[[ $a == *"--add-dir $tmp "* && $a != *dangerously* ]] || fail "reviewer cannot read the reference: $a"
[[ $t == *"polish the header"*"DESIGN REFERENCE:"*"$tmp/brand.md"*"https://example.com/mock"* ]] || fail "reviewer task or reference missing"
[[ $t != *SECRET-ANSWER* && $(call pass 1 cwd) == "$(wd pass)"/critic.* ]] || fail "reviewer saw the worker's side"
echo "ok: PASS"

expect fix "done" "worker critic worker" "- the header overlaps the menu at 375px"
grep -qF -- "--- critic: FIX ---" "$tmp/result" || fail "FIX not reported" "$tmp/result"
[[ $(call fix 2 text) == *"DESIGN REVIEW:"*"- the header overlaps the menu"*"[screenshots - required]"* ]] || fail "repair prompt"
echo "ok: FIX, then exactly one repair"

for n in silent noread crash cerror slow; do
  expect "$n" "done" "worker critic" "--- critic: no verdict ---"
  ! grep -qF 'critic: PASS' "$tmp/result" || fail "$n counted as PASS"
done
grep -qF 'timed out after 1s' "$tmp/result" || fail "timeout not reported" "$tmp/result"
echo "ok: no verdict is not PASS"
expect off "done" "worker" "--- critic: off ---"
echo "ok: critic off"
expect stop stopped "worker critic" "no verdict: stopped"
echo "ok: stop during the review"
finish ro; [[ $(state ro) == "done" && ! -e $(wd ro)/shots && ! -e $(wd ro)/calls ]] || fail "read-only row got screenshots or a review"
result ro; ! grep -q critic "$tmp/result" || fail "read-only row reports a review"
echo "ok: read-only design row"
expect acct "done" "worker critic" "--- critic: PASS ---"
[[ $(call acct 0 home) == "$tmp/accounts/work" && $(call acct 1 home) == "$tmp/accounts/work" ]] || fail "reviewer on another account"
echo "ok: reviewer uses the worker's account"

again=$("$repo/bin/fcc-worker" retry "${ids[off]}") || fail "retry of a design worker"
ids[again]=$again
expect again "done" "worker critic worker" "--- critic: FIX ---"
echo "ok: retry stays a design worker"

# --- references and warnings: `run` only records, nothing is launched -------------
d=$tmp/swarm; mkdir -p "$d/repo" "$d/calls"; : > "$d/repo/mock.png"
sed 's|^  run) shift; cmd_run "\$@" ;;$|  run) shift; touch "$FCC_TEST_CALLS/$RANDOM$RANDOM"; cat >/dev/null; echo id ;;|' bin/fcc-worker > "$d/fcc-worker"
grep -qF 'FCC_TEST_CALLS' "$d/fcc-worker" || fail "could not stub run"
chmod +x "$d/fcc-worker"
export FCC_TEST_CALLS=$d/calls
ln -s /bin/true "$tmp/bin/fcc-codex"; ln -s /bin/true "$tmp/bin/codex"
swarm() { rm -f "$d"/calls/*; printf '%s\n' "$@" > "$d/tasks"; "$d/fcc-worker" swarm -f "$d/tasks" > "$d/out" 2>&1; }

printf 'DESIGN: mock.png\nDESIGN: `%s`\nDESIGN: https://example.com/x\nbuild it\n' "$d/repo/mock.png" > "$d/brief"
swarm "design | a | $d/repo | write | @$d/brief" || fail "good references rejected" "$d/out"
! grep -q warning "$d/out" || fail "unexpected warning" "$d/out"
printf 'DESIGN: nope/missing.png\nbuild it\n' > "$d/brief"
rc=0; swarm "free | b | $d/repo | read | look" "design | a | $d/repo | write | @$d/brief" || rc=$?
[[ $rc == 2 && -z $(ls -A "$d/calls") ]] || fail "missing reference did not stop the swarm (exit $rc)" "$d/out"
grep -qF 'line 2: no such DESIGN reference: nope/missing.png' "$d/out" || fail "wrong message" "$d/out"
echo "ok: DESIGN references"

swarm "design | a | $d/repo | write | polish" || fail "design without DESIGN: did not run" "$d/out"
grep -qF 'warning: line 1: design row without a DESIGN:' "$d/out" && [[ -n $(ls -A "$d/calls") ]] || fail "no DESIGN warning" "$d/out"
echo "ok: warning without a DESIGN reference"

for task in "Redesign the settings page" "restyle the buttons" "Build a landing page" "Új dizájn a fejlécnek" "javítsd a kinézetet"; do
  swarm "free | a | $d/repo | write | $task" || fail "warned row did not run" "$d/out"
  grep -qF 'warning: line 1: this looks like visual work; consider KIND design' "$d/out" || fail "no warning for: $task" "$d/out"
  grep -q '^free ' "$d/out" || fail "the kind was changed" "$d/out"
done
swarm "codex | a | $d/repo | Read,Edit | restyle it" || fail "codex row" "$d/out"
grep -qF 'consider KIND design' "$d/out" || fail "no warning on a codex row" "$d/out"
printf '[swarm rules]\n- never redesign anything\n  no restyle either\n\nrename a variable\n' > "$d/brief"
for row in "free | a | $d/repo | write | @$d/brief" "free | a | $d/repo | read | redesign it" \
           "free | a | $d/repo | write | design the database schema" "claude | a | $d/repo | write | redesign it"; do
  swarm "$row" || fail "quiet row did not run" "$d/out"
  ! grep -q 'consider KIND design' "$d/out" || fail "false warning: $row" "$d/out"
done
echo "ok: visual-work warning"
echo "ok design-loop"
