#!/usr/bin/env bash
# KIND cloud: a row starts a Claude cloud session through fcc-cloud, and its pushed answer comes back.
# Claude is a fake and GitHub a local repository: no network, no model.
set -euo pipefail
export FCC_OPUS_JUDGE=0   # which rows need Opus: cloud-model.sh
export FCC_CLOUD_CREW=1   # a session for each job; those that share a machine: cloud-crew.sh
bin=$(realpath "$(dirname "$0")/../bin") worker=$(realpath "$(dirname "$0")/../bin/fcc-worker")
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
export FCC_GALLERY=off; unset FCC_GALLERY_DIR FCC_HOME
export PATH="$tmp:$(getconf PATH)" HOME=$tmp FCC_WORKER_DIR="$tmp/jobs" FCC_BIN_DIR="$bin" FCC_SESSION_ID=test FCC_SERVER_POLL=0
export GIT_CONFIG_GLOBAL="$tmp/gitconfig" FCC_CLAUDE_BIN="$tmp/claude" FCC_CLOUD_ANY_REMOTE=1 FCC_CLOUD_PUMP=1 FAKE=$tmp ANTHROPIC_API_KEY=must-not-reach-it
unset CLAUDE_CONFIG_DIR TMUX TMUX_PANE FCC_CLOUD_MODEL FCC_CLOUD_MAX FCC_CLOUD_LEAN FCC_CLOUD_STEPS FCC_CLOUD_ROUNDS CODEX_THREAD_ID; mkdir -p "$tmp/jobs/.cloud"; echo 2 > "$tmp/jobs/.cloud/.max"
printf '[user]\n name = t\n email = t@t\n[init]\n defaultBranch = main\n' > "$tmp/gitconfig"
fail() { echo "FAIL: $*"; exit 1; }
# Into a file first: grep -q ends early, and pipefail would take the broken pipe for a failure.
seen() { "$worker" status > "$tmp/seen"; grep -q "$1" "$tmp/seen"; }

git init -q --bare "$tmp/hub.git"
repo=$tmp/repo; git init -q "$repo"; cd "$repo"
echo one > file; git add -A; git commit -qm first; git remote add origin "$tmp/hub.git"; git push -q origin main
# Claude knows and trusts the folder: an explicit cloud row is refused otherwise.
trust() { printf '{"hasCompletedOnboarding":true,"oauthAccount":{"accountUuid":"a"},"projects":{"%s":{"hasTrustDialogAccepted":true}}}' "$repo" > "${1:-$tmp}/.claude.json"; }
trust
mkdir -p "$HOME/.config/freeswarm"
echo enabled > "$HOME/.config/freeswarm/planner"
for kind in any free claude gpt server cloud:unknown; do
  printf 'cloud | first | %s | read | lookup\n%s | second | %s | read | lookup\n' "$repo" "$kind" "$repo" > "$tmp/mixed"
  if "$bin/codex-free-swarm" --cloud "$tmp/mixed" > "$tmp/out" 2>&1; then fail "accepted $kind"; fi
  grep -q 'line 2: --cloud requires' "$tmp/out" || fail "cloud validation: $(cat "$tmp/out")"
  [[ ! -e $tmp/briefs && ! -e $tmp/jobs/.server ]] || fail "started a mixed batch"
done
cat > "$tmp/claude" <<'STUB'
#!/usr/bin/env bash
if [ "$1" = -p ]; then echo "$*" >> "$FAKE/messages"; echo '{"ok": true}'; exit; fi
[ -t 1 ] || { echo "Error: --cloud requires an interactive terminal."; exit 1; }
[ -z "${ANTHROPIC_API_KEY:-}" ] || { echo "a key reached the session"; exit 1; }
[ ! -e "$FAKE/asks" ] || { printf 'No, exit\n Yes, I trust this repository\n'; exec sleep 77; }
[ ! -e "$FAKE/full" ] || { echo "no memory"; exit 75; }
[ ! -e "$FAKE/refuse" ] || { echo "Error: not signed in"; exit 1; }
printf '%s\n' "$*" >> "$FAKE/briefs"; echo "${CLAUDE_CONFIG_DIR:-default}" >> "$FAKE/accounts"
LC_ALL=C ls -A | tr '\n' ' ' >> "$FAKE/trees"; echo >> "$FAKE/trees"   # what the session is started in
echo "View: https://claude.ai/code/session_01Fake$RANDOM?from=cli"
STUB
chmod +x "$tmp/claude"
answer() {  # ID STATE [FILE TEXT]: what the worker in the cloud does
  rm -rf "$tmp/vm"; git clone -q "$tmp/hub.git" "$tmp/vm"; cd "$tmp/vm"; git checkout -qB "fcc-cloud/$1" "origin/fcc-cloud/$1" 2>/dev/null || git checkout -qB "fcc-cloud/$1" origin/main
  if [ -n "${3:-}" ]; then echo "$4" > "$3"; [ -z "${SHOT:-}" ] || { mkdir -p fcc-shots; cp "$SHOT" fcc-shots/; }; git add -A; git commit -q --allow-empty -m "the work"; git push -q origin "HEAD:refs/heads/fcc-cloud/$1"; [ "$2" != half ] || { cd "$repo"; return 0; }; fi
  git commit -q --allow-empty -m "FCC-CLOUD $1 $2" -m "report of $1; it's \"quoted\"" ${USAGE:+-m "$USAGE"}; git push -q origin "HEAD:refs/heads/fcc-cloud/$1"; cd "$repo"
}

# Opus writes only with a reason; without one nothing starts.
(  # its own repository, hub and jobs: what follows counts them
export FCC_WORKER_DIR="$tmp/opus-jobs"; git init -q --bare "$tmp/opus-hub.git"; git clone -q "$repo" "$tmp/opus-repo"
repo=$tmp/opus-repo; cd "$repo"; git remote set-url origin "$tmp/opus-hub.git"; git push -q origin main; trust
mkdir -p "$FCC_WORKER_DIR/.cloud"; echo 5 > "$FCC_WORKER_DIR/.cloud/.max"
printf 'cloud | ok | %s | read | q\ncloud:opus | hard | %s | write | fix it\n' "$repo" "$repo" > "$tmp/opus"
for task in 'fix it' 'fix it. MODEL: opus, because . Then test' 'MODEL: opus, because <reason>' '@~/skeleton'; do
  "$worker" brief > "$tmp/skeleton"
  sed -i "2s#[^|]*\$# $task#" "$tmp/opus"; rc=0; "$worker" swarm -f "$tmp/opus" > "$tmp/out" 2>&1 || rc=$?
  [[ $rc == 2 ]] && grep -q 'line 2: .*MODEL: opus, because.*else cloud:sonnet' "$tmp/out" || fail "opus without a reason ($task, $rc): $(cat "$tmp/out")"
  [[ ! -e $tmp/briefs && -z $(find "$FCC_WORKER_DIR" -name "[0-9]*-*") ]] || fail "something started without a reason"
done
sed -n 2p "$tmp/opus" > "$tmp/row"; FCC_OPUS_REASON=0 "$worker" swarm -f "$tmp/row" > "$tmp/out" 2>&1 || fail "the switch: $(cat "$tmp/out")"
opus=$(grep -oE '[0-9]{4}-[0-9]{6}-hard-[0-9a-f]{4}' "$tmp/out")
printf 'fix it\n  MODEL: opus, because a race\033[31m in v1.2 of the lock\n' > "$tmp/why.md"
printf 'cloud:opus | why | %s | write | @%s\ncloud:opus | inline | %s | write | do it. MODEL: opus, because money is moved. Test it\n' "$repo" "$tmp/why.md" "$repo" > "$tmp/opus"
"$worker" swarm -f "$tmp/opus" > "$tmp/out" 2>&1 || fail "opus with a reason: $(cat "$tmp/out")"
why=$(grep -oE '[0-9]{4}-[0-9]{6}-why-[0-9a-f]{4}' "$tmp/out") inline=$(grep -oE '[0-9]{4}-[0-9]{6}-inline-[0-9a-f]{4}' "$tmp/out")
"$worker" status > "$tmp/seen"
grep -qF '(opus: a race[31m in v1.2 of the lock)' "$tmp/seen" && grep -qF '(opus: money is moved)' "$tmp/seen" || fail "the reason in status: $(cat "$tmp/seen")"
! grep -q $'\033' "$tmp/seen" || fail "a control character in status"
"$worker" result "$inline" > "$tmp/out"; grep -qx 'model: opus, because money is moved' "$tmp/out" || fail "result: $(cat "$tmp/out")"
for id in "$opus" "$why" "$inline"; do "$worker" stop "$id" > /dev/null 2>&1 || true; done
)
rm -f "$tmp/briefs" "$tmp/accounts" "$tmp/trees" "$tmp/messages"; trust
echo "ok: opus writes only with a reason"

printf 'cloud:opus | Big Look | %s | read | what is "in" it, $HOME and `id`?\ncloud | edit | %s | write | change it\n' "$repo" "$repo" > "$tmp/tasks"
out=$("$bin/codex-free-swarm" --cloud "$tmp/tasks" 2>&1) || fail "start: $out"
a=$(grep -oE '[0-9]{4}-[0-9]{6}-big-look-[0-9a-f]{4}' <<< "$out") b=$(grep -oE '[0-9]{4}-[0-9]{6}-edit-[0-9a-f]{4}' <<< "$out")
grep -q -- '--model opus --cloud You are a headless worker' "$tmp/briefs" && grep -q -- '--model sonnet --cloud' "$tmp/briefs" || fail "models"
grep -qF 'what is "in" it, $HOME and `id`?' "$tmp/briefs" || fail "the task did not arrive as written"
sha=$(git rev-parse HEAD)
grep -qF "git fetch origin $sha && git worktree add -B fcc-cloud/$a job $sha && cd job" "$tmp/briefs" || fail "the start commit"
[[ $(sort -u "$tmp/trees") == ".claude .git .gitignore vercel.json " ]] || fail "the session got the files of the repository: $(cat "$tmp/trees")"
[[ -n $(git ls-remote origin "refs/heads/fcc-cloud/$a-start") ]] || fail "no start branch"
git show "refs/remotes/origin/fcc-cloud/$a-start:.claude/settings.json" | python3 -I -c 'import json, sys
s = json.load(sys.stdin)
assert "**/CLAUDE.md" in s["claudeMdExcludes"] and s["hooks"]["PostToolUse"] and not s.get("disableAllHooks")
assert not {"Bash", "Read", "Edit", "Write", "Glob", "Grep"} & set(s["permissions"]["deny"])
# A question that Claude asks in every mode is answered with no, whatever it is about: nobody is there (the owner, 2027-01-01).
[g] = s["hooks"]["PermissionRequest"]
assert "matcher" not in g and [h["command"].endswith("steps.sh\" asked") for h in g["hooks"]] == [True]' || fail "settings of a job"
grep -q 'comes with a test that fails without it' "$tmp/briefs" && grep -q 'names the file and line' "$tmp/briefs" || fail "how to work, for a write and a read task"
grep -q 'no change of the environment or its network access' "$tmp/briefs" || fail "the worker may stop with a question"
grep -q -- '--name hub - edit$' "$tmp/briefs" || fail "the name of a session"
echo "ok: rows start sessions"

"$worker" _server_refresh; "$worker" status > "$tmp/out"
grep -q "^$a .*running.*\[cloud\] Big Look" "$tmp/out" || fail "status: $(cat "$tmp/out")"
[[ $("$worker" result "$a") == *"running in the cloud"* ]] || fail "result while running"
printf 'cloud | third | %s | read | q\n' "$repo" > "$tmp/one"
q=$("$bin/codex-free-swarm" --cloud "$tmp/one" | grep -oE '[0-9]{4}-[0-9]{6}-third-[0-9a-f]{4}') || fail "a third job must wait"
sleep 3; "$worker" _server_refresh; "$worker" status > "$tmp/out"
grep -q "^$q .*queued .*third (0 before it)" "$tmp/out" && [[ $(ls "$FCC_WORKER_DIR/.cloud"/*/start.log | wc -l) == 2 ]] || fail "queue: $(cat "$tmp/out")"
[[ -z $(git ls-remote origin "refs/heads/fcc-cloud/$q-start") ]] || fail "a waiting job has a start branch already"
echo '{"session_id":"test"}' | FCC_LANG=hu NO_COLOR=1 COLUMNS=140 "$bin/claude-fcc-hud" > "$tmp/out"
# The Codex pane is scoped to a launch, unlike Claude's whole-session HUD.
wave=$(sed -n 's/^hud_wave=//p' "$FCC_WORKER_DIR/.server/$a")
next=$(sed -n 's/^hud_wave=//p' "$FCC_WORKER_DIR/.server/$q")
[[ -n $wave && -n $next && $wave != "$next" ]] || fail "missing cloud wave"
frame() { FCC_HUD_FOCUS="$q" FCC_LANG=en COLUMNS=140 "$bin/claude-fcc-hud" --frame "$1" <<< "{\"session_id\":\"$2\"}"; }
frame "$wave" test | python3 -c 'import json,sys; d=json.load(sys.stdin); assert sorted(d["ids"]) == sorted(sys.argv[1:]) and d["running"] == 2, d' "$a" "$b"
frame "$wave+$next" test | python3 -c '
import json,sys
d=json.load(sys.stdin)
assert len(d["ids"]) == 3 and not d["finished"] and d["card"]["queued"], d
assert "waiting for the cloud" in " ".join(d["lines"]), d'
FCC_HUD_SAMPLE_CLOUD=1 frame "$wave+$next" test | python3 -c '
import json,sys
d=json.load(sys.stdin)
assert d["counts"] == {"cloud": 2, "queued": 1}, d'
frame "$wave" other | python3 -c 'import json,sys; assert not json.load(sys.stdin)["ids"]'
for local_job in local-active local-waiting; do
  dir="$FCC_WORKER_DIR/$local_job"
  mkdir "$dir"
  printf 'session=test\nname=%s\nkind=lean\nstarted=%s\nhud_wave=%s\n' "$local_job" "$(date +%s)" "$wave" > "$dir/meta"
  echo $$ > "$dir/pid"
done
date +%s > "$FCC_WORKER_DIR/local-waiting/queued"
FCC_HUD_SAMPLE_CLOUD=1 frame "$wave+$next" test | python3 -c '
import json,sys
d=json.load(sys.stdin)
assert sorted(d["ids"]) == sorted(sys.argv[1:]) and not d["finished"], d
assert d["counts"] == {"cloud": 2, "queued": 2, "FCC": 1}, d' "$a" "$b" "$q" local-active local-waiting
rm -r "$FCC_WORKER_DIR/local-active" "$FCC_WORKER_DIR/local-waiting"
grep -q 'Opus · ☁️' "$tmp/out" && grep -q 'most indul a felhőben' "$tmp/out" && grep -q '2 Claude · 1 sorban vár' "$tmp/out" && grep -q 'sorban vár a felhőre' "$tmp/out" || fail "hud: $(cat "$tmp/out")"
echo "ok: status, limit and HUD"

answer "$a" done
for _ in $(seq 20); do "$worker" _server_refresh; seen "^$q .*running" && break; sleep .5; done
seen "^$q .*running" || fail "the waiting job did not start when a place was free"
frame "$wave+$next" test | python3 -c '
import json,sys
d=json.load(sys.stdin)
assert d["counts"] == {"cloud": 2} and not d["card"]["queued"] and not d["finished"], d'
answer "$q" done
echo "ok: the third waits and starts by itself"
answer "$b" half file two
out=$("$worker" result "$a")
[[ $out == *"report of $a; it's \"quoted\""* && $out == *"session_01Fake"* && $out == *"cloud job: done"* && $out != *patch:* ]] || fail "result: $out"
[[ $("$worker" result "$b") == *"running in the cloud"* ]] || fail "a push without the last commit is not an answer"
convert -size 8x8 xc:red "$tmp/look-390.png"; SHOT="$tmp/look-390.png" answer "$b" done file two
out=$("$worker" result "$b")
"$worker" _server_refresh
frame "$wave+$next" test | python3 -c '
import json,sys
d=json.load(sys.stdin)
assert len(d["ids"]) == 3 and d["finished"] and d["success"] and not d["counts"], d'
patch=$(sed -n 's/^patch:  //p' <<< "$out"); [[ -s $patch ]] || fail "patch: $out"
git apply --3way "$patch" && [[ $(cat file) == two ]] || fail "the patch does not apply"
[[ $(git status --porcelain) == "M  file" ]] || fail "state after the patch"
! grep -q fcc-shots "$patch" || fail "pictures in the patch"
for _ in {1..40}; do ls "$tmp"/.fcc/gallery/items/*.png > /dev/null 2>&1 && break; sleep .25; done
[[ $(ls "$tmp"/.fcc/gallery/items/*.png | wc -l) == 1 ]] || fail "the picture did not reach the page once"
echo "ok: answer and patch come back, nothing is applied by itself"

! "$worker" swarm -f "$tmp/one" > /dev/null 2> "$tmp/err" || fail "uncommitted code"
grep -q 'commit first' "$tmp/err" || fail "uncommitted: $(cat "$tmp/err")"
git commit -qm local
! "$worker" swarm -f "$tmp/one" > /dev/null 2> "$tmp/err" || fail "code that is not on GitHub"
grep -q 'push first' "$tmp/err" || fail "unpushed: $(cat "$tmp/err")"
git push -q origin main
touch "$tmp/refuse"
! "$worker" swarm -f "$tmp/one" > /dev/null 2> "$tmp/err" || fail "a refused start"
grep -q 'not signed in' "$tmp/err" && [[ $(ls "$FCC_WORKER_DIR/.cloud" | wc -l) == 3 ]] || fail "refused: $(cat "$tmp/err")"
[[ $(git ls-remote origin 'refs/heads/fcc-cloud/*-start' | wc -l) == 3 && $(git worktree list | wc -l) == 4 ]] || fail "a refused start left its branch"
rm "$tmp/refuse"
touch "$tmp/asks"; before=$SECONDS
! "$worker" swarm -f "$tmp/one" > /dev/null 2> "$tmp/err" || fail "a folder nobody trusts"
grep -q "open claude once in $repo" "$tmp/err" && (( SECONDS - before < 10 )) || fail "trust: $(cat "$tmp/err")"
sleep 1; ! pgrep -f "$FCC_WORKER_DIR/.cloud/.*/start.sh" > /dev/null || fail "the refused start still runs"
rm "$tmp/asks"
rm "$tmp/.claude.json"; started=$(wc -l < "$tmp/briefs"); printf 'free | ok | %s | read | q\ncloud | third | %s | read | q\n' "$repo" "$repo" > "$tmp/untrusted"
jobs=$(ls "$FCC_WORKER_DIR/.cloud" | wc -l)
! "$worker" swarm -f "$tmp/untrusted" > /dev/null 2> "$tmp/err" || fail "a cloud row in a folder Claude does not trust"
grep -q 'line 2: .*cannot go to the cloud: .*repository trust not confirmed' "$tmp/err" || fail "doctor: $(cat "$tmp/err")"
[[ $(wc -l < "$tmp/briefs") == "$started" && $(ls "$FCC_WORKER_DIR/.cloud" | wc -l) == "$jobs" && ! -e $tmp/.claude.json ]] &&
  ! compgen -G "$FCC_WORKER_DIR/*-ok-*" > /dev/null || fail "something started, or the folder was marked as trusted"
trust
! "$worker" swarm -F off -f "$tmp/one" > /dev/null 2>&1 || fail "-F off must refuse paid rows"
! "$worker" swarm --lean -f "$tmp/one" > /dev/null 2>&1 || fail "--lean must refuse paid rows"
echo "ok: refusals"

c=$("$worker" swarm -f "$tmp/one" | grep -oE '[0-9]{4}-[0-9]{6}-third-[0-9a-f]{4}')
"$worker" stop "$c" | grep -q "stop → $c (cloud)" || fail "stop"
grep -q 'Stop now.*--cloud session_01Fake' "$tmp/messages" || fail "the message"
# Overdue, but maybe still at work: the message goes out all the same. A waiting job just leaves the line.
"$worker" cloud-max 1 > /dev/null
c=$("$worker" swarm -t 60 -f "$tmp/one" | grep -oE '[0-9]{4}-[0-9]{6}-third-[0-9a-f]{4}'); w=$("$worker" swarm -f "$tmp/one" | grep -oE '[0-9]{4}-[0-9]{6}-third-[0-9a-f]{4}')
[[ $c != "$w" ]] || fail "ids"
"$worker" stop "$w" > /dev/null; [[ $(wc -l < "$tmp/messages") == 1 && ! -e $FCC_WORKER_DIR/.cloud/$w/queued ]] || fail "stop of a waiting job"
sed -i 's/^started=.*/started=1000/' "$FCC_WORKER_DIR/.cloud/$c/job"
"$worker" stop "$c" > /dev/null; [[ $(wc -l < "$tmp/messages") == 2 ]] || fail "stop of an overdue job sent nothing"
"$worker" cloud-max 2 > /dev/null
# Cleaned with fcc-cloud itself: no record stays that the HUD would call lost.
[[ -e $FCC_WORKER_DIR/.server/$w ]] || fail "no record of a job"
bash "$bin/fcc-cloud" clean "$w" > /dev/null 2>&1 && [[ ! -e $FCC_WORKER_DIR/.server/$w ]] || fail "a cleaned job kept its record"
"$worker" clean --days 0 > /dev/null
[[ $("$worker" status) == "no workers" && -z $(git ls-remote origin 'refs/heads/fcc-cloud/*') && -z $(git for-each-ref refs/fcc-cloud) ]] || fail "clean left something"
[[ -n $(git ls-remote origin refs/heads/main) ]] || fail "clean went too far"
[[ $(git worktree list | wc -l) == 1 && -z $(git for-each-ref | grep fcc-cloud) ]] || fail "clean left a start folder"
echo "ok: stop and clean"

d=$("$worker" swarm -t 60 -f "$tmp/one" | grep -oE '[0-9]{4}-[0-9]{6}-third-[0-9a-f]{4}')
sed -i 's/^started=.*/started=1000/' "$FCC_WORKER_DIR/.cloud/$d/job"
"$worker" _server_refresh; seen "^$d .*lost" || fail "a job that never answered"
answer "$d" done
[[ $("$worker" result "$d") == *"report of $d"* ]] || fail "an answer that came late"
echo "ok: silence ends as lost, a late answer is still found"

# One repository is gone: the other jobs are still seen, and the dead one ends too.
"$worker" clean --days 0 > /dev/null
printf 'cloud | dead | %s | read | q\ncloud | alive | %s | read | q\n' "$repo" "$repo" > "$tmp/two"
out=$("$worker" swarm -f "$tmp/two"); x=$(grep -oE '[0-9-]+-dead-[0-9a-f]{4}' <<< "$out") y=$(grep -oE '[0-9-]+-alive-[0-9a-f]{4}' <<< "$out")
sed -i "s#^url=.*#url=$tmp/nowhere.git#" "$FCC_WORKER_DIR/.cloud/$x/job"
answer "$y" failed
"$worker" _server_refresh; "$worker" status > "$tmp/out"
grep -q "^$y .*failed" "$tmp/out" && grep -q "^$x .*running" "$tmp/out" || fail "one dead repository: $(cat "$tmp/out")"
sed -i 's/^started=.*/started=1000/' "$FCC_WORKER_DIR/.cloud/$x/job"
"$worker" _server_refresh; seen "^$x .*lost" || fail "the dead job never ends"
"$worker" clean --days 0 > /dev/null 2>&1; "$worker" status > "$tmp/out"
grep -q "^$x " "$tmp/out" && ! grep -q "^$y " "$tmp/out" || fail "clean must keep what it could not delete: $(cat "$tmp/out")"
echo "ok: one unreachable repository does not hide the others"

# No memory for the start itself: the job waits instead of failing.
"$worker" clean --days 0 > /dev/null 2>&1 || true
touch "$tmp/full"; m=$("$worker" swarm -f "$tmp/one" 2> "$tmp/err" | grep -oE '[0-9]{4}-[0-9]{6}-third-[0-9a-f]{4}') || fail "a full computer: $(cat "$tmp/err")"
# Each try takes it out of the line for half a second.
sleep 2; for _ in 1 2 3 4 5; do "$worker" _server_refresh; ! seen "^$m .*queued" || break; sleep .3; done
seen "^$m .*queued" || { sleep .7; "$worker" _server_refresh; seen "^$m .*queued"; } || fail "it does not wait"
rm "$tmp/full"
for _ in $(seq 20); do "$worker" _server_refresh; seen "^$m .*running" && break; sleep .5; done
seen "^$m .*running" || fail "it did not start when there was memory"
answer "$m" done; "$worker" _server_refresh
echo "ok: a full computer only delays the start"

# A waiting job starts on the account it was queued with, whoever wakes the line. An account that is gone is refused.
"$worker" clean --days 0 > /dev/null 2>&1 || true
mkdir "$tmp/acc-a" "$tmp/acc-b"; trust "$tmp/acc-a"; trust "$tmp/acc-b"; : > "$tmp/accounts"; touch "$tmp/full"
(unset CLAUDE_CONFIG_DIR; "$worker" swarm -f "$tmp/one") > "$tmp/o1" 2>/dev/null
sleep 1.1; CLAUDE_CONFIG_DIR=$tmp/acc-a "$worker" swarm -f "$tmp/one" > "$tmp/o2" 2>/dev/null
pkill -f "$bin/fcc-cloud _pump" || true; rm "$tmp/full"; sleep 1.2
for _ in $(seq 20); do CLAUDE_CONFIG_DIR=$tmp/acc-b "$worker" _server_refresh; [[ $(wc -l < "$tmp/accounts") == 2 ]] && break; sleep .5; done
# Both start together: each on its own account, in either order.
[[ $(sort "$tmp/accounts") == "$(printf '%s\n' default "$tmp/acc-a" | sort)" ]] || fail "accounts: $(cat "$tmp/accounts")"
for f in o1 o2; do answer "$(grep -oE '[0-9]{4}-[0-9]{6}-third-[0-9a-f]{4}' "$tmp/$f")" done; done; "$worker" _server_refresh
! CLAUDE_CONFIG_DIR=$tmp/nowhere "$worker" swarm -f "$tmp/one" > /dev/null 2> "$tmp/err" || fail "an account that is gone"
grep -q 'account folder of this job is gone' "$tmp/err" || fail "gone: $(cat "$tmp/err")"
echo "ok: every job runs on its own account"

# The number of places can be changed while jobs wait in line.
"$worker" clean --days 0 > /dev/null 2>&1 || true
rm "$FCC_WORKER_DIR/.cloud/.max"; [[ $("$worker" cloud-max) == *" of 15 cloud jobs run" ]] || fail "the default: $("$worker" cloud-max)"
"$worker" cloud-max 1 > /dev/null
printf 'cloud | one | %s | read | q\ncloud | two | %s | read | q\n' "$repo" "$repo" > "$tmp/two"
FCC_CLOUD_MAX=1 "$worker" swarm -f "$tmp/two" > /dev/null; sleep 2; "$worker" _server_refresh
seen ' two' && "$worker" status | grep -c queued > "$tmp/out" || true; [[ $(cat "$tmp/out") == 1 ]] || fail "one place: $("$worker" status)"
for n in 0 x 1000; do ! "$worker" cloud-max "$n" > /dev/null 2>&1 || fail "cloud-max $n"; done
"$worker" cloud-max 2 > /dev/null
for _ in $(seq 20); do "$worker" _server_refresh; seen queued || break; sleep .5; done
! seen queued || fail "a new place did not start the waiting job"
[[ $("$worker" cloud-max) == *$'\n'"2 of 2 cloud jobs run" ]] || fail "cloud-max: $("$worker" cloud-max)"
"$worker" cloud-max 9 > /dev/null
echo "ok: cloud-max changes the line that already waits"

# A review does not stand behind work that writes, though that came earlier.
for j in $("$worker" status | grep -oE '^[0-9]{4}-[0-9]{6}-(one|two)-[0-9a-f]{4}'); do answer "$j" done; done; "$worker" _server_refresh
"$worker" clean --days 0 > /dev/null 2>&1 || true
"$worker" cloud-max 1 > /dev/null
printf 'cloud | busy | %s | read | q\n' "$repo" > "$tmp/line"; FCC_CLOUD_MAX=1 "$worker" swarm -f "$tmp/line" > /dev/null
printf 'cloud | early | %s | write | q\n' "$repo" > "$tmp/line"; FCC_CLOUD_MAX=1 "$worker" swarm -f "$tmp/line" > /dev/null; sleep 1.1
printf 'cloud | look | %s | read | q\n' "$repo" > "$tmp/line"; FCC_CLOUD_MAX=1 "$worker" swarm -f "$tmp/line" > /dev/null; "$worker" _server_refresh
seen ' look (0 before it)' && seen ' early (1 before it)' || fail "the order in the line: $("$worker" status)"
"$worker" cloud-max 2 > /dev/null
for _ in $(seq 20); do "$worker" _server_refresh; seen 'running .* look' && break; sleep .5; done
seen 'running .* look' && seen 'queued .* early' || fail "the review waited: $("$worker" status)"
early=$(grep -oE '[0-9]{4}-[0-9]{6}-early-[0-9a-f]{4}' "$tmp/seen" | head -1)
printf 'cloud | late | %s | read | q\n' "$repo" > "$tmp/line"; FCC_CLOUD_MAX=1 "$worker" swarm -f "$tmp/line" > /dev/null
# After two hours it is no longer passed.
sed -i "s/^started=.*/started=$(($(date +%s) - 7300))/" "$FCC_WORKER_DIR/.cloud/$early/job"; "$worker" cloud-max 3 > /dev/null
for _ in $(seq 20); do "$worker" _server_refresh; seen 'running .* early' && break; sleep .5; done
seen 'running .* early' && seen 'queued .* late' || fail "it is passed for ever: $("$worker" status)"
for j in $("$worker" status | grep -oE '^[0-9]{4}-[0-9]{6}-(busy|early|look|late)-[0-9a-f]{4}'); do "$worker" stop "$j" > /dev/null; done
"$worker" clean --days 0 > /dev/null 2>&1 || true; "$worker" cloud-max 9 > /dev/null
echo "ok: a review goes first"

# `auto` goes by what the status line tells of the plan: kept per account, the highest number of a window, nothing once it has started again.
mkdir -p "$tmp/me" "$tmp/also-me" "$tmp/other"
echo '{"oauthAccount": {"accountUuid": "a", "organizationUuid": "o"}}' | tee "$tmp/me/.claude.json" > "$tmp/also-me/.claude.json"
echo '{"oauthAccount": {"accountUuid": "b", "organizationUuid": "o"}}' > "$tmp/other/.claude.json"
now=$(date +%s) plan=$FCC_WORKER_DIR/.cloud/.plan
says() {  # PROFILE 5-HOURS% RESETS-IN WEEK% RESETS-IN [SESSION]
  printf '{"session_id": "'"${6:-s}"'", "rate_limits": {"five_hour": {"used_percentage": %s, "resets_at": %s}, "seven_day": {"used_percentage": %s, "resets_at": %s}}}' "$2" $((now + $3)) "$4" $((now + $5)) |
    CLAUDE_CONFIG_DIR=$tmp/$1 python3 "$bin/claude-fcc-hud" > /dev/null
}
may() { local n; n=$(CLAUDE_CONFIG_DIR=$tmp/$1 "$worker" cloud-max); [[ $n == *" of $2 cloud jobs run (auto: "* ]] || fail "auto, $3: $n"; }
day=86400
"$worker" cloud-max auto > /dev/null; may me 15 "nothing known"
says me 10 9000 24 $((67 * day / 10)); may me 16 "24 % on the first day"; may also-me 16 "another profile of the account"; may other 15 "another account"
says me 10 9000 20 $((67 * day / 10)) resting; may me 16 "an old number of a resting window"
says me 10 9000 90 $((67 * day / 10)) busy; may me 2 "a busy window right after a resting one"
cp "$tmp/me/.claude.json" "$tmp/before"; cp "$tmp/other/.claude.json" "$tmp/me/.claude.json"
says me 10 9000 90 $((67 * day / 10)) busy; may me 15 "the old account's number after another one has signed in"
cp "$tmp/before" "$tmp/me/.claude.json"; rm "$plan"/[0-9a-f]*
printf '{"session_id": "week", "rate_limits": {"seven_day": {"used_percentage": 97, "resets_at": %s}}}' $((now + 5 * day)) | CLAUDE_CONFIG_DIR=$tmp/me python3 "$bin/claude-fcc-hud" > /dev/null
may me 2 "a week without the 5 hours"; rm "$plan"/[0-9a-f]*
says me 80 9000 24 $((67 * day / 10)); may me 4 "80 % of the 5 hours"
says me 95 9000 24 $((67 * day / 10)); may me 2 "95 % of the 5 hours"
says me 5 27000 24 $((67 * day / 10)); may me 16 "the next 5 hours"
rm "$plan"/[0-9a-f]* "$plan"/.seen-*; says me 5 27000 60 $((57 * day / 10)); may me 8 "60 % after a day"
says me 5 27000 97 $((57 * day / 10)); may me 2 "97 % after a day"
says me 5 27000 0 $((13 * day)); may me 8 "the next week, far away"
rm "$plan"/[0-9a-f]* "$plan"/.seen-*; says me 5 9000 70 $((day / 2)); may me 25 "30 % left for half a day"
rm "$plan"/[0-9a-f]* "$plan"/.seen-*; says me 95 -5 70 -5; may me 15 "a week that is over"
: | CLAUDE_CONFIG_DIR=$tmp/me python3 "$bin/claude-fcc-hud"; echo '{"session_id": "s"}' | CLAUDE_CONFIG_DIR=$tmp/me python3 "$bin/claude-fcc-hud" > /dev/null || fail "a status line without the plan"
! "$worker" cloud-max automatic > /dev/null 2>&1 || fail "cloud-max automatic"
"$worker" cloud-max 9 > /dev/null; [[ $(cat "$FCC_WORKER_DIR/.cloud/.max") == 9 ]] || fail "back to a number"
echo "ok: cloud-max auto goes by the plan"

# A lean job hands over: the next session starts from its tip, and the patch holds both.
"$worker" clean --days 0 > /dev/null 2>&1 || true
job() { "$worker" swarm -f "$tmp/row" 2> "$tmp/err" | grep -oE '[0-9]{4}-[0-9]{6}-hand-[0-9a-f]{4}'; }
printf 'cloud | hand | %s | write | two steps\n' "$repo" > "$tmp/row"
export USAGE='USAGE messages=3 output=1000 input=10 cache_write=20000 cache_read=1200000'
h=$(job); started=$(wc -l < "$tmp/trees")
answer "$h" more first one
tip=$(git ls-remote origin "refs/heads/fcc-cloud/$h" | cut -f1)
for _ in $(seq 20); do "$worker" _server_refresh; (( $(wc -l < "$tmp/trees") > started )) && break; sleep .5; done
grep -qF "git fetch origin $tip && git worktree add -B fcc-cloud/$h job $tip && cd job" "$tmp/briefs" || fail "no second session from the tip"
sed -n '/^<<< /,/^>>> /p' "$tmp/briefs" > "$tmp/handover"
grep -q "report of $h" "$tmp/handover" && ! grep -q USAGE "$tmp/handover" || fail "handover: $(cat "$tmp/handover")"
"$worker" _server_refresh; "$worker" _server_refresh; sleep 1
seen "^$h .*running" && [[ $(wc -l < "$tmp/trees") == $((started + 1)) ]] || fail "the same handover was used twice"
answer "$h" done second two
"$worker" _server_refresh; seen "^$h .*done" || fail "the second session"
out=$("$worker" result "$h"); patch=$(sed -n 's/^patch:  //p' <<< "$out")
grep -q ' b/first$' "$patch" && grep -q ' b/second$' "$patch" || fail "the patch lost a session: $out"
[[ $(wc -l < "$FCC_WORKER_DIR/.cloud/$h/usage") == 2 ]] || fail "usage of the job"
[[ $("$worker" usage-cloud | grep '^sonnet') == "$(printf 'sonnet\t1\t6\t2000\t40000\t2400000')" ]] || fail "usage: $("$worker" usage-cloud)"
echo '{"session_id":"test"}' | FCC_LANG=hu NO_COLOR=1 COLUMNS=140 "$bin/claude-fcc-hud" > "$tmp/out"
grep -q '2\.4M tok' "$tmp/out" || fail "hud tokens: $(cat "$tmp/out")"
unset USAGE
h2=$(FCC_CLOUD_ROUNDS=1 job)
git show "refs/remotes/origin/fcc-cloud/$h2-start:.claude/steps.sh" | grep -q 'max=0$' || fail "the last session has a step limit"
! grep -q "FCC-CLOUD $h2 more" "$tmp/briefs" || fail "the last session is told how to hand over"
answer "$h2" more; "$worker" _server_refresh; seen "^$h2 .*failed" || fail "the last session may not hand over"
# A job that has just handed over can be stopped, before its next session or once that has started.
h3=$(job); answer "$h3" more; "$worker" _server_refresh
for _ in $(seq 20); do "$worker" stop "$h3" > "$tmp/out" 2>&1 && break; grep -q 'just starting' "$tmp/out" || fail "stop: $(cat "$tmp/out")"; sleep .5; done
sleep 1; seen "^$h3 .*stopped" || fail "a stopped job goes on: $(cat "$tmp/seen")"
# No memory for the start, then there is some: the waiting job starts, though its start folder was removed in between.
touch "$tmp/full"; h4=$(job); seen "^$h4 .*queued" || fail "no memory: $(cat "$tmp/seen")"; rm "$tmp/full"
for _ in $(seq 20); do "$worker" _server_refresh; seen "^$h4 .*running" && break; sleep .5; done
seen "^$h4 .*running" || fail "a job that waited for memory: $(cat "$tmp/seen")"
# It counts as running from the moment it has its place; its session comes a little later.
for _ in $(seq 20); do ! grep -q '^session=' "$FCC_WORKER_DIR/.cloud/$h4/job" || break; sleep .5; done; answer "$h4" done; "$worker" _server_refresh
p=$(FCC_CLOUD_LEAN=0 job)
grep -qF "git checkout -B fcc-cloud/$p $(git rev-parse HEAD)" "$tmp/briefs" && [[ $(tail -n 1 "$tmp/trees") == *file* &&
  -z $(git ls-remote origin "refs/heads/fcc-cloud/$p-start") ]] || fail "FCC_CLOUD_LEAN=0 ($p): $(tail -n 3 "$tmp/trees"; grep -c "checkout -B fcc-cloud/$p " "$tmp/briefs"; git ls-remote origin "refs/heads/fcc-cloud/$p*"; ls "$FCC_WORKER_DIR/.cloud/$p"; cat "$FCC_WORKER_DIR/.cloud/$p/job")"
s=$(FCC_CLOUD_STEPS=3 job)
git show "refs/remotes/origin/fcc-cloud/$s-start:.claude/steps.sh" > "$tmp/steps.sh"
out=$(echo '{"tool_name":"Bash"}' | TMPDIR=$tmp bash "$tmp/steps.sh" asked) || fail "the answer to a request for permission failed"
python3 -I -c 'import json, sys
o = json.loads(sys.argv[1])["hookSpecificOutput"]
assert o["hookEventName"] == "PermissionRequest" and o["decision"]["behavior"] == "deny" and o["decision"]["message"]' "$out" || fail "a request for permission: $out"
[[ ! -s $tmp/fcc-cloud-steps-$s ]] || fail "a request for permission counts as a step"
for n in $(seq 8); do
  out=$(echo '{}' | TMPDIR=$tmp bash "$tmp/steps.sh") || fail "the step hook failed"
  if (( n == 3 || n == 8 )); then
    python3 -I -c 'import json, sys
o = json.loads(sys.argv[1])["hookSpecificOutput"]
assert o["hookEventName"] == "PostToolUse" and "FCC-CLOUD" in o["additionalContext"]' "$out" || fail "the reminder at $n: $out"
  else [[ -z $out ]] || fail "a reminder at $n: $out"; fi
done
answer "$p" done; answer "$s" done; "$worker" _server_refresh
"$worker" clean --days 0 > /dev/null 2>&1 || true
[[ -z $(git ls-remote origin "refs/heads/fcc-cloud/$h*" "refs/heads/fcc-cloud/$s*") ]] || fail "branches of a finished job stay"
echo "ok: a lean job hands over, within its limits"

# Started with fcc-cloud itself, without fcc-worker: the HUD of the session shows it all the same.
echo look > "$tmp/direct.md"; echo 'direct | read,model=haiku,time=600 | @direct.md' > "$tmp/direct"
d=$("$bin/fcc-cloud" swarm -f "$tmp/direct"); "$worker" _server_refresh
echo '{"session_id":"test"}' | FCC_LANG=en NO_COLOR=1 COLUMNS=140 "$bin/claude-fcc-hud" > "$tmp/out"
grep -q 'direct' "$tmp/out" && grep -q 'Haiku · ☁️' "$tmp/out" || fail "a job started directly is not on the HUD: $(cat "$tmp/out")"
answer "$d" done; "$worker" _server_refresh; "$worker" clean --days 0 > /dev/null 2>&1 || true
echo "ok: a job started directly is on the HUD"

# KIND any: the cloud, also with memory here; else here while there is memory, else the project's server.
export FCC_PROC_MEMINFO="$tmp/meminfo"; echo "MemAvailable: 1000 kB" > "$tmp/meminfo"
mkdir -p "$tmp/launcher"
cat > "$tmp/launcher/server-worker.sh" <<'STUB'
#!/usr/bin/env bash
case $1 in status) ;; swarm) echo 1224-190001-any-00a1 ;; esac
STUB
export FCC_SERVER_WORKER="$tmp/launcher/server-worker.sh"
printf 'any | any | %s | read | q\n' "$repo" > "$tmp/any"
rm "$tmp/.claude.json"
"$worker" swarm -f "$tmp/any" > "$tmp/out"; ! grep -q '^cloud ' "$tmp/out" || fail "any in a folder that is not trusted"
printf '{"hasCompletedOnboarding":true,"oauthAccount":{"accountUuid":"a"},"projects":{"%s":{"hasTrustDialogAccepted":true}}}' "$repo" > "$tmp/.claude.json"
echo "MemAvailable: 90000000 kB" > "$tmp/meminfo"
"$worker" swarm -f "$tmp/any" > "$tmp/out"; grep -q '^cloud ' "$tmp/out" || fail "any: $(cat "$tmp/out")"
echo "MemAvailable: 1000 kB" > "$tmp/meminfo"; touch new-file
"$worker" swarm -f "$tmp/any" > "$tmp/out"; ! grep -q '^cloud ' "$tmp/out" || fail "any with a new file that is only here"
"$worker" stop all > /dev/null 2>&1 || true; rm new-file
git commit -q --allow-empty -m "not on GitHub"; echo "MemAvailable: 1000 kB" > "$tmp/meminfo"
"$worker" swarm -f "$tmp/any" > "$tmp/out"; grep -q '^server ' "$tmp/out" || fail "any with a commit that is only here: $(cat "$tmp/out")"
git reset -q --hard HEAD~1; echo "MemAvailable: 90000000 kB" > "$tmp/meminfo"
echo "ok: any takes the cloud first"

"$worker" stop all > /dev/null 2>&1 || true; "$worker" clean --days 0 > /dev/null 2>&1 || true; "$worker" cloud-max 9 > /dev/null; trust
p=$("$worker" swarm -t 60 -f "$tmp/one" | grep -oE '[0-9]{4}-[0-9]{6}-third-[0-9a-f]{4}')
e=$("$worker" swarm -t 60 -f "$tmp/one" | grep -oE '[0-9]{4}-[0-9]{6}-third-[0-9a-f]{4}')
answer "$p" half file partly
sed -i 's/^started=.*/started=1000/' "$FCC_WORKER_DIR/.cloud/$p/job" "$FCC_WORKER_DIR/.cloud/$e/job"
"$worker" _server_refresh; "$worker" status > "$tmp/out"
grep -q "^$p .*lost .*partial work is on the branch: git fetch origin fcc-cloud/$p" "$tmp/out" || fail "lost with work: $(cat "$tmp/out")"
grep "^$e .*lost" "$tmp/out" | grep -vq partial || fail "lost without work: $(cat "$tmp/out")"
[[ $("$worker" result "$p") == *"partial work is on the branch fcc-cloud/$p; fetch it with: git fetch origin fcc-cloud/$p"* ]] || fail "result of a lost job with work"
[[ $("$worker" result "$e") != *"partial work"* ]] || fail "partial work where there is none"
echo "ok: a lost job says that work is on its branch"
