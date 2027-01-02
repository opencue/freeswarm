#!/usr/bin/env bash
# A job the cloud has no place for is done on this computer: only when there is room, never in both places, and its answer is read like
# any other. Claude and the local worker are fakes and GitHub a local repository: no network, no model.
set -euo pipefail
export FCC_CLOUD_CREW=1   # a session for each job; those that share a machine: cloud-crew.sh
src=$(realpath "$(dirname "$0")/../bin")
tmp=$(mktemp -d)
cp -r "$src" "$tmp/bin"; src=$tmp/bin
trap 'rm -f "$tmp/jobs/.cloud"/*/queued; pkill -f "$src/fcc-cloud _" || true; sleep .3; rm -rf -- "$tmp"' EXIT
export FCC_GALLERY=off; unset FCC_GALLERY_DIR FCC_HOME FCC_LOOP_ID FCC_CLOUD_STUCK FCC_CLOUD_BEGIN FCC_CLOUD_STARTS FCC_CLOUD_END FCC_CLOUD_RESTART FCC_CLOUD_HELPER FCC_CLOUD_HERE CLAUDE_PROJECT_DIR
unset FCC_CLAUDE_ACCOUNTS FCC_CODEX_ACCOUNTS FCC_CODEX_BIN FCC_CLAUDE_MAX_USE FCC_CLOUD_HERE_CLAUDE
export PATH="$tmp:$(getconf PATH)" HOME=$tmp FCC_WORKER_DIR="$tmp/jobs" FCC_BIN_DIR="$src" FCC_SESSION_ID=test FCC_SERVER_POLL=0 FCC_LANG=en
export GIT_CONFIG_GLOBAL="$tmp/gitconfig" FCC_CLAUDE_BIN="$tmp/claude" FCC_CLOUD_ANY_REMOTE=1 FCC_CLOUD_PUMP=1 FAKE=$tmp
export FCC_CLOUD_HERE_AFTER=0 FCC_CLOUD_HERE_GAP=0 FCC_CLOUD_HERE_POLL=.2
unset CLAUDE_CONFIG_DIR TMUX TMUX_PANE FCC_CLOUD_MODEL FCC_CLOUD_MAX FCC_CLOUD_LEAN FCC_CLOUD_STEPS FCC_CLOUD_ROUNDS CODEX_THREAD_ID
printf '[user]\n name = t\n email = t@t\n[init]\n defaultBranch = main\n' > "$tmp/gitconfig"
cloud=$tmp/jobs/.cloud; mkdir -p "$cloud"; echo 1 > "$cloud/.max"; echo on > "$cloud/.here"
fail() { echo "FAIL: $*"; cat "$cloud"/*/here.log 2> /dev/null || true; exit 1; }
soon() { for _ in $(seq 200); do ! eval "$1" || return 0; sleep .1; done; return 1; }
cat > "$tmp/claude" <<'STUB'
#!/usr/bin/env bash
echo "$*" >> "$FAKE/sessions"
[[ $1 != -p ]] || { echo '{"ok": true}'; exit; }
echo "View: https://claude.ai/code/session_01Fake$RANDOM$RANDOM?from=cli"
STUB
mv "$src/fcc-worker" "$src/real-worker"
cat > "$src/fcc-worker" <<'STUB'
#!/usr/bin/env bash
# The worker of this computer: it waits for $FAKE/go, writes a file, and ends with what $FAKE/code says.
jobs=$FCC_WORKER_DIR
case $1 in
  _room_gpt) echo "$*" >> "$FAKE/asked-room"; [[ -e $FAKE/room || -e $2/room ]] ;;
  _room_claude) [[ -e $FAKE/croom ]] ;;
  run) echo "$FCC_SESSION_ID $*" >> "$FAKE/runs"; echo "${FCC_CLAUDE_MODEL:-none} ${FCC_STRICT_ACCOUNT:-0}" > "$FAKE/lane"; [[ ! -e $FAKE/refuse ]] || exit 2
    while (( $# )); do [[ $1 != -d ]] || dir=$2; shift; done
    w=$jobs/0101-local-$RANDOM; mkdir "$w"; : > "$FCC_STARTS_NOTE"
    [[ ! -e $FAKE/lost ]] || exit 3
    if [[ -e $FAKE/late ]]; then ( sleep .5; echo "dir=$dir" > "$w/meta" ) > /dev/null 2>&1 & else echo "dir=$dir" > "$w/meta"; fi
    ( echo $BASHPID > "$w/pid"; until [[ -e $FAKE/go || -e $w/ctl.stop ]]; do sleep .1; done
      [[ ! -e $w/ctl.stop ]] || { echo 130 > "$w/exit"; exit; }
      echo "${FAKE_TEXT:-made}" > "$dir/$(cat "$FAKE/file")"; [[ $(< "$FAKE/code") != 75 ]] || { rm "$dir/$(cat "$FAKE/file")"; echo 75 > "$w/exit"; exit; }; cat "$FAKE/answer" > "$w/out.json"; cat "$FAKE/code" > "$w/exit" ) > /dev/null 2>&1 &
    [[ -e $FAKE/mute ]] || echo "${w##*/}" ;;
  stop) touch "$jobs/$2/ctl.stop" ;;
  result) echo "the local report $(cat "$FAKE/says" 2> /dev/null)" ;;
esac
STUB
chmod +x "$tmp/claude" "$src/fcc-worker"; echo 0 > "$tmp/code"; touch "$tmp/runs"; echo made > "$tmp/file"; echo '{"result":"fine","is_error":false}' > "$tmp/answer"
hub=$tmp/hub.git; git init -q --bare "$hub"; repo=$tmp/repo; git init -q "$repo"; cd "$repo"
echo one > file; git add -A; git commit -qm first; git remote add origin "$hub"; git push -q origin main
printf '{"hasCompletedOnboarding":true,"oauthAccount":{"accountUuid":"a"},"projects":{"%s":{"hasTrustDialogAccepted":true}}}' "$repo" > "$tmp/.claude.json"
last() { sed -n "s/^$2=//p" "$cloud/$1/job" | tail -n 1; }
state() { cat "$cloud/$1/state" 2> /dev/null || echo open; }
start() {  # NAME ACCESS [TASK] → id
  printf '%s | %s,time=900 | @task.md\n' "$1" "$2" > "$tmp/row"; printf '%s\n' "${3:-look at it}" > "$tmp/task.md"
  bash "$src/fcc-cloud" swarm -f "$tmp/row" 2> "$tmp/err" || fail "start: $(cat "$tmp/err")"
}
runs() { grep -c . "$tmp/runs" || true; }

# The one place of the cloud is taken by the first.
first=$(start first read); [[ -n $(last "$first" session) ]] || fail "the first has no session"

# 0. Nobody has allowed it on this computer: also with room it stays in the line.
rm "$cloud/.here"; touch "$tmp/room"; a=$(start zero write); sleep 3
[[ -e $cloud/$a/queued && $(runs) == 0 && $(bash "$src/fcc-cloud" here) == off:* ]] || fail "it runs here without being allowed to"
[[ $(bash "$src/fcc-cloud" here on) == on:* ]] || fail "here on"
sleep 3; [[ -e $cloud/$a/queued && $(runs) == 0 ]] || fail "one that was given before it was allowed runs here"
rm "$tmp/room"; bash "$src/fcc-cloud" stop "$a" > /dev/null
echo "ok: only when the owner has said so"

# 1. No room here: it stays in the line.
a=$(start alpha write); sleep 3
[[ -e $cloud/$a/queued && $(runs) == 0 ]] || fail "it left the line without room here"
echo "ok: without room on this computer it waits"

# 2. With room it works here, once, without a session, and takes no place in the cloud.
touch "$tmp/room"; soon '[[ -n $(last "$a" local) ]]' || fail "it does not start here"
bash "$src/fcc-cloud" status > "$tmp/out" 2>&1; grep -q "^$a"$'\trunning\t' "$tmp/out" && grep -q '1 work\|1 are starting' "$tmp/out" || fail "status: $(cat "$tmp/out")"
sleep 2; [[ $(runs) == 1 && -z $(last "$a" session) && ! -e $cloud/$a/queued ]] || fail "in both places: $(cat "$cloud/$a/job")"
grep -q '^test run -n alpha .*-a write -t 3600 -m codex:auto' "$tmp/runs" || fail "its start: $(cat "$tmp/runs")"
"$src/real-worker" _server_refresh; "$src/real-worker" status > "$tmp/out"; grep -q "^$a .*running .*it runs on this computer.*$(last "$a" local)" "$tmp/out" || fail "worker status: $(cat "$tmp/out")"
! bash "$src/fcc-cloud" clean "$a" 2> /dev/null || fail "cleaned while it works"
rm "$tmp/room"; touch "$tmp/go"; soon '[[ $(state "$a") == done && -z $(last "$a" here) ]]' || fail "no end: $(state "$a")"
bash "$src/fcc-cloud" fetch "$a" > "$tmp/out"; grep -q '^+made' "$cloud/$a/patch" && grep -q "the local report" "$cloud/$a/answer.md" || fail "fetch: $(cat "$tmp/out")"
[[ $(git -C "$hub" log -1 --format=%s "fcc-cloud/$a") == "FCC-CLOUD $a done" && ! -e $cloud/$a/tree ]] || fail "its branch or folder"
git -C "$repo" worktree list | grep -q "$a" && fail "its worktree is left"
echo "ok: it is done here once, and its answer is read like any other"

# 3. A failed one says so, and a reading one changes nothing.
echo 1 > "$tmp/code"; touch "$tmp/room"; b=$(start beta read); soon '[[ $(state "$b") == failed && -z $(last "$b" here) ]]' || fail "failed: $(state "$b")"
grep -q "on this computer ended with 1" "$cloud/$b/why" && bash "$src/fcc-cloud" fetch "$b" > /dev/null && [[ ! -e $cloud/$b/patch ]] || fail "why: $(cat "$cloud/$b/why")"
echo "ok: a failure is a failure, and a reading job changes nothing"

# 4. A stop ends the worker, and nothing is pushed.
rm "$tmp/go"; c=$(start gamma write); soon '[[ -n $(last "$c" local) ]]' || fail "gamma"
bash "$src/fcc-cloud" stop "$c"; soon '[[ -z $(last "$c" here) ]]' || fail "it goes on after the stop"
[[ $(state "$c") == stopped && $(cat "$tmp/jobs/$(last "$c" local)/exit") == 130 ]] && ! git -C "$hub" rev-parse -q --verify "refs/heads/fcc-cloud/$c" && [[ ! -d $cloud/$c/tree ]] || fail "stop"
rm "$tmp/room"; c=$(start gamma2 write); touch "$tmp/room"; soon '[[ -n $(last "$c" local) ]]' || fail "gamma2"
echo half > "$cloud/$c/tree/half"; bash "$src/fcc-cloud" stop "$c"; soon '[[ -z $(last "$c" here) ]]' || fail "gamma2 goes on"
[[ -e $cloud/$c/tree/half ]] && ! bash "$src/fcc-cloud" clean "$c" 2> /dev/null || fail "a stop threw half of the work away"
echo "ok: a stop ends it"

# 5. What needs the cloud stays there.
n=$(runs); d=$(start delta read $'look\nPLACE: cloud'); e=$(start epsilon read $'look\nSITES: a.com'); f=$(FCC_CLOUD_HERE=0 start zeta read)
sleep 3; [[ $(runs) == "$n" && -e $cloud/$d/queued && -e $cloud/$e/queued && -e $cloud/$f/queued ]] || fail "one that needs the cloud was done here"
echo off > "$cloud/.here"
printf 'nu | write,model=opus,time=900 | @task.md\n' > "$tmp/row"; echo "MODEL: opus, because it is a test" > "$tmp/task.md"; o=$(bash "$src/fcc-cloud" swarm -f "$tmp/row" 2> /dev/null)
here() { FCC_CLOUD_HERE_AFTER=$2 bash "$src/fcc-cloud" _here "$1"; }
calm() { pkill -f "$src/fcc-cloud _pump" || true; sleep 2; echo on > "$cloud/.here"; }   # only the calls below; the next start brings the loop back
calm; here "$o" 0; [[ $(runs) == "$n" && -e $cloud/$o/queued ]] || fail "opus was done here"
echo off > "$cloud/.here"; m=$(start mu read); echo may=1 >> "$cloud/$m/job"; here "$m" 0; [[ $(runs) == "$n" ]] || fail "the switch does not hold for a start that is under way"
calm; here "$m" 600; [[ $(runs) == "$n" && -e $cloud/$m/queued ]] || fail "before its ten minutes"
rm "$tmp/room"; here "$m" 0; touch "$tmp/room"
mkdir "$cloud/0101-000000-busy-0000"; printf 'here_since=%s\nhere=%s\n' "$(awk '{ sub(/.*\) /, ""); print $20 }' "/proc/$$/stat")" "$$" > "$cloud/0101-000000-busy-0000/job"; here "$m" 0; rm -r "$cloud/0101-000000-busy-0000"   # another is just beginning
[[ $(runs) == "$n" ]] || fail "a start that is under way does not look for room"
printf 'here=999999999\nhere_since=1\nunstarted=1\n' >> "$cloud/$m/job"   # a program that died while it took the job
here "$m" 600 & soon '[[ -n $(last "$m" local) ]]' || fail "one that did not begin waits on"
echo off > "$cloud/.here"
bash "$src/fcc-cloud" stop "$m"; soon '[[ -z $(last "$m" here) ]]' || fail "mu"; n=$(runs)
g=$(start eta read); echo may=1 >> "$cloud/$g/job"; sleep 3; [[ $(runs) == "$n" && -e $cloud/$g/queued ]] || fail "the switch"
echo "ok: what needs the cloud waits for it, and the switch holds for all"

# 6. A start that is refused here goes back into the line and is not tried again. Its program gone: lost, not for ever at work.
touch "$tmp/refuse"; echo on > "$cloud/.here"; soon '[[ $(last "$g" stay) == 1 && -e $cloud/$g/queued ]]' || fail "back into the line"
sleep 2; [[ $(runs) == $((n + 1)) && -z $(last "$g" here) ]] || fail "tried again"
rm "$tmp/refuse"; h=$(start theta write); soon '[[ -n $(last "$h" local) ]]' || fail "theta"
kill -9 "$(last "$h" here)"; soon 'bash "$src/fcc-cloud" status > /dev/null 2>&1; [[ $(state "$h") == lost ]]' || fail "not lost: $(state "$h")"
grep -q "on this computer is gone" "$cloud/$h/why" || fail "why: $(cat "$cloud/$h/why")"
! bash "$src/fcc-cloud" clean "$h" 2> /dev/null && [[ -d $cloud/$h/tree ]] || fail "cleaned under the hands of its worker"
bash "$src/fcc-cloud" stop "$h"; soon '[[ -s $tmp/jobs/$(last "$h" local)/exit ]]' || fail "its worker goes on"
# GitHub does not take the answer: the files stay.
echo 0 > "$tmp/code"; k=$(start kappa write); soon '[[ -n $(last "$k" local) ]]' || fail "kappa"
mv "$hub" "$hub.away"; touch "$tmp/go"; soon '[[ $(state "$k") == failed && -z $(last "$k" here) ]]' || fail "kappa: $(state "$k")"
mv "$hub.away" "$hub"; [[ -e $cloud/$k/tree/made ]] && grep -q "could not be pushed" "$cloud/$k/why" || fail "the files of an answer that was not pushed are gone"
git -C "$repo" config status.showUntrackedFiles no
! bash "$src/fcc-cloud" clean "$k" 2> /dev/null && [[ -e $cloud/$k/tree/made ]] || fail "the only copy was cleaned away"
rm -rf "$cloud/$k/tree"; bash "$src/fcc-cloud" clean "$k" && [[ ! -d $cloud/$k ]] || fail "clean after that"
echo .env > "$tmp/file"; l=$(start lambda write); soon '[[ $(state "$l") == failed && -z $(last "$l" here) ]]' || fail "lambda: $(state "$l")"
grep -q "refusing possible secret .env" "$cloud/$l/here.log" && [[ -e $cloud/$l/tree/.env ]] && ! git -C "$hub" rev-parse -q --verify "refs/heads/fcc-cloud/$l" || fail "a secret went to GitHub: $(cat "$cloud/$l/why")"
echo made > "$tmp/file"
touch "$tmp/mute"; r=$(start rho write); soon '[[ $(state "$r") == done && -z $(last "$r" here) ]]' || fail "a start that did not tell its name: $(state "$r")"; rm "$tmp/mute"
cp "$tmp/answer" "$tmp/good"; echo '{"resu' > "$tmp/answer"; r=$(start omicron read); soon '[[ $(state "$r") == failed && -z $(last "$r" here) ]]' || fail "half an answer counts as done: $(state "$r")"
mv "$tmp/good" "$tmp/answer"; echo 75 > "$tmp/code"; r=$(start pi write); soon '[[ $(last "$r" stay) == 1 && -e $cloud/$r/queued && -z $(last "$r" here) ]]' || fail "no memory after all: $(state "$r")"
echo 0 > "$tmp/code"; soon '[[ ! -d $cloud/$r/tree ]]'; [[ $(state "$r") == open && ! -d $cloud/$r/tree ]] || fail "pi: $(state "$r")"; bash "$src/fcc-cloud" stop "$r" > /dev/null
rm "$tmp/go"; r=$(start pi2 write); soon '[[ -n $(last "$r" local) ]]' || fail "pi2"
echo early > "$cloud/$r/tree/early"; echo 75 > "$tmp/code"; touch "$tmp/go"; soon '[[ -s $cloud/$r/state && -z $(last "$r" here) ]]' || fail "pi2 does not end"
[[ ! -e $cloud/$r/queued ]] && git -C "$hub" show "fcc-cloud/$r:early" > /dev/null || fail "work that was begun was thrown away and is done again"; echo 0 > "$tmp/code"
f=$(start phi read); soon '[[ -s $cloud/$f/state ]]' || fail phi; d=$cloud/0101-000000-psi-0000; mkdir "$d"; { grep -v '^here\|^local\|^session\|^started' "$cloud/$f/job"; echo "started=$(date +%s)"; } > "$d/job"
! bash "$src/fcc-cloud" clean "${d##*/}" 2> /dev/null && [[ -d $d ]] || fail "one the cloud is just beginning was cleaned away"; rm -rf "$d"
echo off > "$cloud/.here"; r=$(start omega read); rm "$cloud/$r/queued"; printf 'here=999999999\nhere_since=1\n' >> "$cloud/$r/job"; bash "$src/fcc-cloud" status > /dev/null 2>&1 || true
[[ -e $cloud/$r/queued && $(last "$r" stay) == 1 && $(state "$r") == open ]] || fail "gone before it started anything, and lost: $(state "$r")"; bash "$src/fcc-cloud" stop "$r" > /dev/null; echo on > "$cloud/.here"
touch "$tmp/late"; r=$(start rho2 write); soon '[[ $(state "$r") == done && -z $(last "$r" here) ]]' || fail "a start that was noted late: $(state "$r")"; rm "$tmp/late"
touch "$tmp/lost"; r=$(start rho3 write); soon '[[ $(state "$r") == lost ]]' || fail "a start nobody knows of: $(state "$r")"; rm "$tmp/lost"
[[ -d $cloud/$r/tree && ! -e $cloud/$r/queued ]] || fail "a start nobody knows of is done twice"
rm "$tmp/room"; r=$(start rho4 write); mv "$hub" "$hub.away"
! bash "$src/fcc-cloud" clean "$r" 2> /dev/null && [[ -e $cloud/$r/queued ]] || fail "a clean that failed took it out of the line"
mv "$hub.away" "$hub"
( flock 6; if bash "$src/fcc-cloud" clean "$r" 2> /dev/null; then exit 1; fi; n=$(runs); touch "$tmp/room"; sleep 3; rm "$tmp/room"; sleep 1
  [[ $(runs) == "$n" && -e $cloud/$r/queued ]] ) 6>> "$cloud/$r/.clean" || fail "one that is being cleaned away began here"
bash "$src/fcc-cloud" clean "$r" && [[ ! -d $cloud/$r ]] || fail "clean of one that waits"
touch "$tmp/room"
printf 'sk-ant-%s' aaaaaaaaaaaaaaaaaaaaaaaa > "$tmp/says"; q=$(start xi read); soon '[[ $(state "$q") == failed && -z $(last "$q" here) ]]' || fail "xi: $(state "$q")"
git -C "$hub" log -1 --format=%B "fcc-cloud/$q" > "$tmp/out"; grep -q "stays on this computer" "$tmp/out" && ! grep -q sk-ant "$tmp/out" || fail "a key in the report went to GitHub"
rm "$tmp/says"
rm "$tmp/go"; u=$(start sigma write); soon '[[ -s $tmp/jobs/$(last "$u" local)/pid ]]' || fail "sigma"
echo half > "$cloud/$u/tree/half"; kill -9 "$(cat "$tmp/jobs/$(last "$u" local)/pid")"; soon '[[ $(state "$u") == lost ]]' || fail "a worker without an end: $(state "$u")"
[[ -e $cloud/$u/tree/half ]] && ! git -C "$hub" rev-parse -q --verify "refs/heads/fcc-cloud/$u" || fail "half of the work was handed over"
touch "$tmp/go"; rm "$tmp/room"; v=$(start tau write); mkdir "$cloud/$v/tree"; echo foreign > "$cloud/$v/tree/foreign"; touch "$tmp/room"
soon '[[ $(last "$v" stay) == 1 ]]' || fail "tau"
[[ -e $cloud/$v/tree/foreign ]] || fail "a start that failed threw away a folder it had not made"
bash "$src/fcc-cloud" stop "$v" > /dev/null 2>&1 || true
echo "ok: a refused start and a lost program are told"

# 7. Real Claude, when GPT has no room, and for Opus: on an account with usage left, with the job's model, and no wait when all are used up.
cp "$src/fcc-accounts" "$tmp/accounts.real"; rm -f "${cloud:?}"/*/queued; rm "$tmp/room"; echo 0 > "$tmp/code"; echo made > "$tmp/file"; touch "$tmp/go"
printf '%s\n' 'import sys; print("ok %s 5" % sorted(sys.argv[2:])[0] if sys.argv[1] == "pick-among" else "ok codex:x 3")' > "$src/fcc-accounts"
mkdir -p "$tmp/.claude-accounts/claude9"; echo '{}' > "$tmp/.claude-accounts/claude9/.credentials.json"
printf '{"oauthAccount":{"accountUuid":"nine"}}' > "$tmp/.claude-accounts/claude9/.claude.json"
opus() { printf 'nu | write,model=opus,time=900 | @task.md\n' > "$tmp/row"; echo "MODEL: opus, because it is a test" > "$tmp/task.md"; bash "$src/fcc-cloud" swarm -f "$tmp/row" 2> /dev/null; }
touch "$tmp/room"; o=$(opus); sleep 3; [[ -e $cloud/$o/queued ]] || fail "opus went to gpt"
touch "$tmp/croom"; soon '[[ $(state "$o") == done && -z $(last "$o" here) ]]' || fail "opus by claude: $(state "$o") $(cat "$cloud/$o/job")"
grep -q -- '-m claude9 ' <(tail -n 1 "$tmp/runs") && [[ $(cat "$tmp/lane") == 'opus 1' ]] || fail "its account or model: $(tail -n 1 "$tmp/runs") / $(cat "$tmp/lane")"
git -C "$hub" log -1 --format=%B "fcc-cloud/$o" | grep -q 'by Claude (opus)' || fail "who did it"
rm "$tmp/room"; s=$(start sonnet-by-claude read); soon '[[ $(state "$s") == done && -z $(last "$s" here) ]]' || fail "sonnet without gpt: $(state "$s")"
grep -q -- '-m claude9 ' <(tail -n 1 "$tmp/runs") && [[ $(cat "$tmp/lane") == 'sonnet 1' ]] || fail "sonnet: $(tail -n 1 "$tmp/runs")"
echo "ok: Claude does it with the job's own model"
# An account at its limit is never used.
mkdir -p "$cloud/.plan"; later=$(( $(date +%s) + 7200 ))
id9=$(python3 -c 'import hashlib; print(hashlib.sha256(b"nineNone").hexdigest()[:16])')
echo "99 $later 10 $((later + 400000))" > "$cloud/.plan/$id9"
n=$(runs); o=$(opus); sleep 3; [[ $(runs) == "$n" && -e $cloud/$o/queued ]] || fail "a used up account was used"
rm "$cloud/.plan/$id9"; soon '[[ $(state "$o") == done && -z $(last "$o" here) ]]' || fail "after its renewal"
echo "ok: never an account at its limit"
# It waits its time, but not when every account of the job is used up.
own=$(last "$o" account); [[ $own =~ ^[0-9a-f]{16}$ ]] || fail "no account of the job"
export FCC_CLOUD_HERE_AFTER=3600; pkill -f "$src/fcc-cloud _pump" || true; sleep 2
n=$(runs); o=$(opus); sleep 3; [[ $(runs) == "$n" && -e $cloud/$o/queued ]] || fail "before its wait"
line=$(bash "$src/fcc-cloud" _expect "$o"); [[ $line == 'cloud line: 1 waiting'*'0 of 1 Claude accounts used up'*'(Claude) may take one once it has waited 60 more min' ]] || fail "expect: $line"
echo "99 $later 10 $((later + 400000))" > "$cloud/.plan/$own"
line=$(bash "$src/fcc-cloud" _expect "$o"); [[ $line == *'1 of 1 Claude accounts used up, the next is renewed at '* && $line != *'turn comes'* ]] || fail "expect when used up: $line"
bash "$src/fcc-cloud" here on > /dev/null; soon '[[ $(state "$o") == done && -z $(last "$o" here) ]]' || fail "it waits though all accounts are used up"
rm "$cloud/.plan/$own"; export FCC_CLOUD_HERE_AFTER=0; rm "$tmp/croom"
# A long line asks about room once for a repository, not once for each job; and one repository's answer is not another's.
echo off > "$cloud/.here"; pkill -f "$src/fcc-cloud _pump" || true; sleep 2
w1=$(start w1 read); w2=$(start w2 read); w3=$(start w3 read); for i in "$w1" "$w2" "$w3"; do echo may=1 >> "$cloud/$i/job"; done
pkill -f "$src/fcc-cloud _pump" || true; sleep 2; echo on > "$cloud/.here"; : > "$tmp/asked-room"
bash "$src/fcc-cloud" _expect "$w1" "$w2" "$w3" > "$tmp/out"; [[ $(grep -c ' known$' "$tmp/asked-room") == 1 ]] || fail "asked for each job: $(cat "$tmp/asked-room" "$tmp/out")"
echo off > "$cloud/.here"; for i in "$w1" "$w2" "$w3"; do bash "$src/fcc-cloud" stop "$i" > /dev/null; done
sed '/^case \${1:-} in$/,$d' "$src/fcc-cloud" > "$tmp/lib.sh"
lib() { bash -c 'set -u; . "$1"; shift; "$@"' "$src/fcc-cloud" "$tmp/lib.sh" "$@"; }
mkdir -p "$tmp/no" "$tmp/yes"; touch "$tmp/yes/room"
lib eval "! room_once _room_gpt '$tmp/no' && room_once _room_gpt '$tmp/yes' && ! room_once _room_gpt '$tmp/no'" || fail "the answer of one repository counts for another"
echo "ok: room is asked once for each repository"
[[ -z $(bash "$src/fcc-cloud" _expect) ]] || fail "a line without a job in the line"
echo "ok: at once when every account is used up, and the line says what to expect"
cp "$tmp/accounts.real" "$src/fcc-accounts"

# 8. Room: the real question, with a fake of the logins.
printf '%s\n' 'import os; print(open(os.environ["FAKE"] + "/login").read())' > "$src/fcc-accounts"
room() { FCC_MAX_LOAD_PER_CPU=0 FCC_MIN_FREE_MB=${1:-0} "$src/real-worker" _room_gpt "$repo" > /dev/null 2>&1; }
touch "$tmp/go"; sleep 1; echo "ok codex:x 3" > "$tmp/login"; room || fail "there is room"
! room 999999999 || fail "no memory is no room"
echo "full codex:x 3" > "$tmp/login"; ! room || fail "no login is no room"
echo "ok codex:x 3" > "$tmp/login"; sleep 60 & p=$!
for i in 1 2 3; do mkdir "$tmp/jobs/0102-gpt-$i"; echo "$p" > "$tmp/jobs/0102-gpt-$i/pid"; echo account=codex:x > "$tmp/jobs/0102-gpt-$i/meta"; done
! room || fail "a fourth gpt worker"
claude() { FCC_MAX_LOAD_PER_CPU=0 FCC_MIN_FREE_MB=${1:-0} "$src/real-worker" _room_claude "$repo" > /dev/null 2>&1; }
for i in 1 2 3; do printf 'account=claude9\ndir=%s/x/tree\n' "$cloud" > "$tmp/jobs/0102-gpt-$i/meta"; done
! claude || fail "a fourth claude worker"
FCC_CLOUD_HERE_CLAUDE=4 claude || fail "the limit of claude workers"
rm -r "${tmp:?}"/jobs/0102-gpt-*; claude || fail "room for claude"
! claude 999999999 && ! FCC_CLOUD_HERE_CLAUDE=0 claude || fail "no memory, or switched off"
kill "$p"; echo "ok: memory, login and the number of gpt workers decide"

# 9. The account, with the real fcc-accounts and the real worker: only the logins are fakes. Every account asked is written down.
cp "$tmp/accounts.real" "$src/fcc-accounts"; rm -rf "${tmp:?}/.claude-accounts"
printf '#!/usr/bin/env bash\necho x >> "$FAKE/codex-asked"\n' > "$tmp/codex"
cat > "$tmp/quota-claude" <<'STUB'
#!/usr/bin/env bash
n=${CLAUDE_CONFIG_DIR##*/}; echo "$n" >> "$FAKE/asked"
printf '{"type":"rate_limit_event","rate_limit_info":{"status":"allowed","unifiedWindows":{"five_hour":{"utilization":%s,"resetsAt":%s}}}}\n' "$(cat "$FAKE/used-$n")" "$(($(date +%s) + 3600))"
STUB
chmod +x "$tmp/codex" "$tmp/quota-claude"; export FCC_CLAUDE_BIN="$tmp/quota-claude" FCC_CODEX_BIN="$tmp/codex"
signed() { mkdir -p "$1"; echo '{}' > "$1/.credentials.json"; printf '{"oauthAccount":{"accountUuid":"%s"}}' "$2" > "$1/.claude.json"; }   # FOLDER UUID
of() { printf '%sNone' "$1" | sha256sum | cut -c1-16; }
for i in 1 2 3; do signed "$tmp/.claude-accounts/claude$i" "u$i"; done
signed "$tmp/window1" u1   # another profile of the first account, as a window has it
j=$cloud/0101-000000-pick-0001; mkdir "$j"; : > "$j/job"
used() { echo "$1" > "$tmp/used-claude1"; echo "$2" > "$tmp/used-claude2"; echo "$3" > "$tmp/used-claude3"; rm -f "$tmp"/jobs/.quota-claude*; : > "$tmp/asked"; }
only() { printf '%s\n' "$(of u1)" "$(of u2)" "$(of u3)" > "$cloud/.accounts"; echo "jobs $*" > "$cloud/.use"; }   # ACCOUNT... as `use` keeps them
takes() { lib eval "claude_here '${j##*/}' ${1:-} && echo \"\$REPLY\"" || echo none; }
only "$(of u1)" "$(of u2)"; used 0.5 0.1 0
[[ $(takes) == claude2 ]] && ! grep -q claude3 "$tmp/asked" || fail "not the one with the most usage left of those that use names: $(cat "$tmp/asked")"
used 0.95 0.95 0; [[ $(takes) == none ]] && ! grep -q claude3 "$tmp/asked" || fail "an account that use excludes was taken: $(cat "$tmp/asked")"
printf 'share=own\naccount=%s\n' "$(of u3)" > "$j/job"; used 0.1 0.1 0; [[ $(takes) == none && $(takes known) == none ]] || fail "a job that stays with an excluded account was done"
printf 'share=own\naccount=%s\n' "$(of u2)" > "$j/job"; used 0.1 0.95 0; [[ $(takes) == none ]] && ! grep -q 'claude[13]' "$tmp/asked" || fail "it fell back from its own account: $(cat "$tmp/asked")"
: > "$j/job"
# The account of the window that wakes the line: only when no other that may be taken has usage left.
export CLAUDE_CONFIG_DIR=$tmp/window1
used 0.1 0.5 0; [[ $(takes) == claude2 ]] && ! grep -q claude1 "$tmp/asked" || fail "the window's account was taken though another has usage: $(cat "$tmp/asked")"
used 0.1 0.95 0; [[ $(takes) == claude1 ]] || fail "the window's account, when the others are used up"
only "$(of u1)"; used 0.1 0.1 0; [[ $(takes) == claude1 && $(takes known) == claude1 ]] || fail "the window's account, when it is the only one"
used 0.95 0.1 0; [[ $(takes) == none ]] && ! grep -q 'claude[23]' "$tmp/asked" || fail "another than the only one"
unset CLAUDE_CONFIG_DIR
echo "ok: only what use names, and the window's own account last"
# The real worker: the named account or none, never another one or the caller's own.
used 0.95 0 0; before=$(ls "$tmp/jobs"); rc=0
FCC_STRICT_ACCOUNT=1 FCC_MAX_LOAD_PER_CPU=0 FCC_MIN_FREE_MB=0 "$src/real-worker" run -n strict -d "$repo" -a read -t 900 -m claude1 look > "$tmp/out" 2>&1 || rc=$?
(( rc )) && grep -q 'claude1 unavailable' "$tmp/out" && [[ $(ls "$tmp/jobs") == "$before" ]] && ! grep -q 'claude[23]' "$tmp/asked" || fail "strict: $rc $(cat "$tmp/out")"
echo "ok: a used up account gives no worker on another one"
# GPT's room by what is kept: no login is asked.
known() { FCC_MAX_LOAD_PER_CPU=0 FCC_MIN_FREE_MB=0 "$src/real-worker" _room_gpt "$repo" known > /dev/null 2>&1; }
rm -f "$tmp"/jobs/.quota-codex*; ! known || fail "known: room without a Codex login"
mkdir -p "$tmp/.codex/accounts"; echo '{}' > "$tmp/.codex/accounts/x.json"
known || fail "known: a login of which nothing is kept yet"
kept=$tmp/jobs/.quota-codex_x-$(printf codex:x | sha256sum | cut -c1-8)
echo "full $(($(date +%s) + 3600))" > "$kept"; ! known || fail "known: a used up login"
echo 'ok 3' > "$kept"; known || fail "known: a login with usage left"
[[ ! -e $tmp/codex-asked ]] || fail "known asked a login"
echo "ok: what is kept about Codex is enough for the forecast"
