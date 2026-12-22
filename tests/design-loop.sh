#!/usr/bin/env bash
# KIND design: required screenshots, the reviewer, DESIGN references and the warnings.
# Real launcher, stub Claude. No real model, account, browser or network.
set -euo pipefail
cd "$(dirname "$0")/.."
repo=$PWD
tmp=$(mktemp -d)
chrome=$(command -v google-chrome || true)
trap 'for f in "$tmp"/.fcc/workers/*/pid; do [[ -f ${f%pid}exit ]] || kill "$(cat "$f" 2>/dev/null)" 2>/dev/null || true; done; rm -rf -- "$tmp"' EXIT
export FCC_MIN_FREE_MB=0 HOME=$tmp FCC_WORKER_DIR="$tmp/.fcc/workers" FCC_SESSION_ID=test PATH="$tmp/bin:/usr/bin:/bin"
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
folder = re.search(r'^  .* shots "URL" (.*)$', text, re.M)
w = os.path.dirname(os.getcwd()) if critic else os.path.dirname(folder.group(1)) if folder else None
def mode(key, default):
    m = re.search(key + r":(\w+)", text)
    return m.group(1) if m else default
def say(**event): print(json.dumps(event), flush=True)
def use(name, result=False, ident="t", **params):
    say(type="assistant", message={"content": [{"type": "tool_use", "id": ident, "name": name, "input": params}]})
    if result is not None:
        say(type="user", message={"content": [{"type": "tool_result", "tool_use_id": ident, "is_error": result, "content": "x"}]})
calls = []
if w:
    record = {"who": "critic" if critic else "worker", "args": args, "text": text, "cwd": os.getcwd(),
              "home": os.environ.get("CLAUDE_CONFIG_DIR", ""), "files": sorted(os.listdir("."))}
    with open(w + "/calls", "a") as f: f.write(json.dumps(record) + "\n")
    calls = [json.loads(l)["who"] for l in open(w + "/calls")]
if critic:
    how = mode("CRITIC", "pass")
    if how == "hang": time.sleep(60)
    if how == "fail": sys.exit(1)
    if how != "noread":
        for name in ("mobile.png", "desktop.png"):
            assert os.path.isfile(name)
            # elsewhere: the right file name in another folder. errread/noanswer: asked, never shown.
            path = ("/tmp/" if how == "elsewhere" else os.getcwd() + "/") + name
            use("Read", result={"errread": True, "noanswer": None}.get(how, False), ident=name, file_path=path)
    if how == "fixmove":   # the task folder changes before the repair can start
        d = re.search(r"TASKDIR=(\S+)", text).group(1)
        os.rename(d, d + ".old"); os.mkdir(d)
    fix = "- the header overlaps the menu at 375px\nVERDICT: FIX"
    answer = {"pass": "Looks right.\nVERDICT: PASS", "noread": "VERDICT: PASS", "error": "VERDICT: PASS",
              "elsewhere": "VERDICT: PASS", "errread": "VERDICT: PASS", "noanswer": "VERDICT: PASS", "fixmove": fix,
              "silent": "Looks fine to me, a clear PASS.", "fix": fix}[how]
    say(type="result", is_error=how == "error", result=answer)
    sys.exit(0)
how = mode("SHOTS", "ok")
if how == "once": how = "none" if calls.count("worker") == 1 else "ok"
if calls.count("worker") > 1 and "DESIGN REVIEW:" in text:   # the repair round
    repair = mode("REPAIR", "ok")
    if repair == "hang": time.sleep(60)
    if repair == "fail": say(type="result", is_error=True, result="boom"); sys.exit(1)
    if repair == "noshots": how = "none"
if folder and how != "none":
    tall = 6000 if how == "cut" else 800
    if how in ("cut", "viewport"):   # what `shots` reports about the page
        page = {"page": 9000, "shot": 6000}
        with open(folder.group(1) + "/shots.json", "w") as f: json.dump({"mobile.png": page, "desktop.png": page}, f)
    for name, width in (("mobile.png", 500 if how == "wide" else 375), ("desktop.png", 1280)):
        path = folder.group(1) + "/" + name
        with open(path, "wb") as f:
            f.write(b"\x89PNG\r\n\x1a\n" + struct.pack(">I4sII", 13, b"IHDR", width, tall) + bytes(9))
        if how == "stale": os.utime(path, (time.time() - 3600,) * 2)
if os.environ.get("ANTHROPIC_BASE_URL"):   # free lane: a write task must write something
    with open("free.txt", "w") as f: f.write("x")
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
start elsewhere write "CRITIC:elsewhere"
start errread write "CRITIC:errread"
start noanswer write "CRITIC:noanswer"
start viewport write "SHOTS:viewport"
start cut write "SHOTS:cut"
start rfail write "CRITIC:fix" "REPAIR:fail"
start rshots write "CRITIC:fix" "REPAIR:noshots"
start rstop write "CRITIC:fix" "REPAIR:hang"
start rmove write "CRITIC:fixmove" "TASKDIR=$tmp/rmove"
mkdir -p "$tmp/refdir"
start dirref write "DESIGN: [mock]($tmp/refdir)" "DESIGN: keep it calm"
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
[[ $(call pass 0 text) == *"$repo/bin/fcc-worker shots \"URL\" $shots"* ]] || fail "worker was not told how"
a=$(call pass 1 args); t=$(call pass 1 text)
[[ $a == *"--restricted --permission-mode dontAsk --tools Read --allowedTools Read --disallowedTools "*WebFetch* ]] || fail "reviewer tools: $a"
[[ $a != *--add-dir* && $a != *dangerously* ]] || fail "reviewer reaches outside its folder: $a"
[[ $(call pass 1 files) == "desktop.png mobile.png reference1.md" ]] || fail "reference not copied: $(call pass 1 files)"
[[ $t == *"polish the header"*"DESIGN REFERENCE:"*"/reference1.md (copy of $tmp/brand.md)"*"https://example.com/mock"* ]] || fail "reviewer task or reference missing"
[[ $t != *SECRET-ANSWER* && $(call pass 1 cwd) == "$(wd pass)"/critic.* ]] || fail "reviewer saw the worker's side"
echo "ok: PASS"

expect fix "done" "worker critic worker" "- the header overlaps the menu at 375px"
grep -qF -- "--- critic: FIX ---" "$tmp/result" || fail "FIX not reported" "$tmp/result"
[[ $(call fix 2 text) == *"DESIGN REVIEW:"*"- the header overlaps the menu"*"[screenshots - required]"* ]] || fail "repair prompt"
grep -qF 'repair: done' "$tmp/result" || fail "repair not reported" "$tmp/result"
echo "ok: FIX, then exactly one repair"

for n in silent noread elsewhere errread noanswer crash cerror slow; do
  expect "$n" "done" "worker critic" "--- critic: no verdict ---"
  ! grep -qF 'critic: PASS' "$tmp/result" || fail "$n counted as PASS"
done
grep -qF 'timed out after 1s' "$tmp/result" || fail "timeout not reported" "$tmp/result"
echo "ok: no verdict is not PASS"
expect viewport no-shots "worker worker" "mobile.png is 800px tall, only a part of the 9000px page"
echo "ok: a viewport shot of a taller page is rejected"
expect cut "done" "worker critic" "--- critic: PASS ---"
[[ $(call cut 1 text) == *"mobile.png is CUT: it shows the first 6000px of a 9000px page"* ]] || fail "reviewer not told about the cut"
echo "ok: reviewer told when a page is cut"
expect dirref "done" "worker critic" "--- critic: PASS ---"
[[ $(call dirref 1 args) == *"--tools Read Glob "*"--add-dir $tmp/refdir "* && $(call dirref 1 text) == *"keep it calm"* ]] || fail "folder or prose reference"
grep -qF 'warning: line 1: DESIGN value is not a path or URL, not checked: keep it calm' "$tmp/dirref.out" || fail "no prose warning" "$tmp/dirref.out"
echo "ok: folder, markdown link and prose references"
expect rfail "failed(1)" "worker critic worker" "repair: failed"
expect rshots no-shots "worker critic worker" "repair: failed"
expect rmove "failed(2)" "worker critic" "repair: not started"
grep -qF SECRET-ANSWER "$tmp/result" || fail "first answer lost when the repair did not start" "$tmp/result"
for ((i = 0; i < 300; i++)); do [[ $(runs rstop) == "worker critic worker" ]] && break; sleep .1; done
result rstop; grep -qF 'repair: running' "$tmp/result" || fail "running repair not reported" "$tmp/result"
"$repo/bin/fcc-worker" stop "${ids[rstop]}" >/dev/null || fail "could not stop during the repair"
expect rstop stopped "worker critic worker" "repair: stopped"
rm "$(wd rfail)/out.json"; result rfail || fail "result crashed without out.json" "$tmp/result"
grep -qF '(no model output)' "$tmp/result" && grep -qF -- '--- critic: FIX ---' "$tmp/result" || fail "result without out.json" "$tmp/result"
echo "ok: repair state: done, failed, not started, running, stopped"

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

# A design worker on a free model, with and without -F off: screenshots yes, paid reviewer no.
ln -s /bin/true "$tmp/bin/curl"; mkdir -p "$tmp/.fcc"
for f in on off; do
  mkdir -p "$tmp/free$f"
  echo '{}' > "$tmp/diag.json"   # a fresh, empty health cache: nothing is probed
  ids[free$f]=$(FCC_URL=http://127.0.0.1:9 FCC_DIAG_CACHE="$tmp/diag.json" "$repo/bin/fcc-worker" run -F "$f" -k design -n "free$f" -d "$tmp/free$f" -a write "CRITIC:fix")
  expect "free$f" "done" "worker" "--- critic: off ---"
done
rm "$tmp/bin/curl"
echo "ok: free model or -F off: no paid review"

# --- the real screenshot helper, when this machine has Chrome ----------------------
if [[ -n $chrome ]]; then
  cat > "$tmp/tall.html" <<'HTML'
<!doctype html><meta name="viewport" content="width=device-width"><style>body{margin:0}div{height:1200px}
@media (max-width:400px){div{height:2600px}}</style><div></div>
HTML
  mkdir "$tmp/real" "$tmp/chrome"; ln -s "$chrome" "$tmp/chrome/google-chrome"   # only Chrome, not its whole folder
  PATH="$tmp/chrome:$PATH" "$repo/bin/fcc-worker" shots "file://$tmp/tall.html" "$tmp/real" > "$tmp/real.out" 2>&1 || fail "shots" "$tmp/real.out"
  grep -qxF 'mobile.png: 375x2600 (full page)' "$tmp/real.out" && grep -qxF 'desktop.png: 1280x1200 (full page)' "$tmp/real.out" ||
    fail "full page or media query" "$tmp/real.out"
  echo "ok: real Chrome: full pages, media query applied at 375px"
else
  echo "skip: no google-chrome"
fi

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
mkdir -p "$d/repo/a b"; : > "$d/repo/a b/m.png"
printf 'DESIGN: "a b/m.png"\nDESIGN: [mock](mock.png)\nDESIGN: [site](https://example.com/x)\nbuild it\n' > "$d/brief"
swarm "design | a | $d/repo | write | @$d/brief" || fail "quoted path or markdown link rejected" "$d/out"
! grep -q warning "$d/out" || fail "unexpected warning" "$d/out"
printf 'DESIGN: keep it calm\nDESIGN: light/dark as today\nbuild it\n' > "$d/brief"
swarm "design | a | $d/repo | write | @$d/brief" || fail "prose aborted the swarm" "$d/out"
[[ $(grep -c 'DESIGN value is not a path or URL' "$d/out") == 2 && -n $(ls -A "$d/calls") ]] || fail "no prose warning" "$d/out"
for row in "Read,Edit" "Read,Write,Glob"; do
  rc=0; swarm "free | b | $d/repo | read | look" "design | a | $d/repo | $row | polish" || rc=$?
  [[ $rc == 2 && -z $(ls -A "$d/calls") ]] || fail "design without Bash was launched ($row)" "$d/out"
  grep -qF 'line 2: a design row that may edit needs Bash' "$d/out" || fail "wrong message" "$d/out"
done
rc=0; "$repo/bin/fcc-worker" run -m claude -k design -d "$d/repo" -a Read,Edit polish > "$d/out" 2>&1 || rc=$?
[[ $rc == 2 ]] && grep -qF 'needs Bash' "$d/out" || fail "run accepted design without Bash" "$d/out"
echo "ok: design without Bash is refused before launch"
printf 'DESIGN: [gone](nope/x.png)\nbuild it\n' > "$d/brief"
rc=0; swarm "design | a | $d/repo | write | @$d/brief" || rc=$?
[[ $rc == 2 ]] && grep -qF 'no such DESIGN reference: nope/x.png' "$d/out" || fail "missing link target accepted" "$d/out"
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
