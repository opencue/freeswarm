#!/usr/bin/env bash
# KIND server / any: rows go to the project's own launcher, and status, result, stop, clean and -w know those jobs.
# The launcher is a fake: no network, no model.
set -euo pipefail
worker=$(realpath "$(dirname "$0")/../bin/fcc-worker")
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
export PATH="$tmp:$(getconf PATH)" HOME=$tmp FCC_WORKER_DIR="$tmp/jobs" FCC_BIN_DIR="$tmp" FCC_SESSION_ID=test FCC_SERVER_POLL=0
export FCC_PROC_MEMINFO="$tmp/meminfo" GIT_CONFIG_GLOBAL=/dev/null
unset TMUX TMUX_PANE FCC_MIN_FREE_MB FCC_SERVER_WORKER FCC_SERVER_MODEL CODEX_THREAD_ID
ln -s /bin/true "$tmp/systemctl"
# The launcher validates the CLI path, but these jobs must never run locally.
export FCC_CLAUDE_BIN=/bin/false
echo "MemAvailable: $((500 * 1024)) kB" > "$tmp/meminfo"
fail() { echo "FAIL: $*"; exit 1; }

repo=$tmp/repo
mkdir -p "$repo/scripts" "$tmp/plain"
cat > "$repo/scripts/server-worker.sh" <<'STUB'
#!/usr/bin/env bash
echo "$*" >> "$HOME/calls"
case $1 in
  swarm)
    cat "$3" >> "$HOME/rows"; cat "$(dirname "$3")/task.md" >> "$HOME/briefs"
    [ ! -e "$HOME/refuse" ] || { echo "commit first" >&2; exit 2; }
    n=$(($(cat "$HOME/n" 2>/dev/null || echo 0) + 1)); echo "$n" > "$HOME/n"
    id=$(printf '1224-1900%02d-%s-00a%s' "$n" "$(cut -d' ' -f1 "$3")" "$n")
    printf '%s\tqueued\t0\t-\tx\n' "$id" >> "$HOME/states"; echo "$id" ;;
  status) sleep "$(cat "$HOME/slow" 2>/dev/null || echo 0)"; [ ! -e "$HOME/offline" ] || exit 96; cat "$HOME/states" 2>/dev/null || true ;;
  result) echo "the answer of $2" ;;
  fetch) echo "patch:  /somewhere/$2.patch" ;;
esac
STUB
git -C "$repo" init -q && git -C "$repo" add -A && git -C "$repo" -c user.name=t -c user.email=t@t commit -qm x

printf 'server:opus | Big Review | %s | read | look at it\nserver | edit | %s | write | change it\n' "$repo" "$repo" > "$tmp/tasks"
wave=777-$(($(date +%s) - 120))
out=$(FCC_HUD_WAVE="$wave" "$worker" swarm -f "$tmp/tasks" -t 1200)
a=1224-190001-big-review-00a1 b=1224-190002-edit-00a2
[[ $out == *"$a"* && $out == *"$b"* ]] || fail "ids: $out"
grep -q '^big-review | read,model=opus,time=1200 | @task.md$' "$tmp/rows" || fail "first row: $(cat "$tmp/rows")"
grep -q '^edit | write,model=sonnet,time=1200 | @task.md$' "$tmp/rows" || fail "second row"
grep -q 'look at it' "$tmp/briefs" && grep -q '\[swarm rules\]' "$tmp/briefs" || fail "brief"
echo "ok: rows reach the launcher"

printf '%s\trunning\t5\t-\tx\n%s\tqueued\t0\t-\tx\n' "$a" "$b" > "$tmp/states"
echo 3 > "$tmp/slow"
before=$(date +%s%N); "$worker" status > "$tmp/out"; took=$((($(date +%s%N) - before) / 1000000))
(( took < 2000 )) || fail "status waited for the server: $took ms"
rm "$tmp/slow"
"$worker" _server_refresh; "$worker" status > "$tmp/out"
grep -q "^$a .*running.*\[server\] Big Review" "$tmp/out" && grep -q "^$b .*queued .*edit (0 before it)" "$tmp/out" || fail "status: $(cat "$tmp/out")"
[[ $("$worker" result "$a") == *"no output yet: running"* ]] || fail "result of a running job"
printf '%s\tdone\t5\t-\tx\n%s\tqueued\t0\t-\tx\n' "$a" "$b" > "$tmp/states"
out=$("$worker" result "$a")
[[ $out == *"the answer of $a"* && $out == *"patch:  /somewhere/$a.patch"* ]] || fail "result: $out"
# Another window is asking the launchers (it holds the lock): the answer of a finished job does not wait for it.
exec 8>> "$FCC_WORKER_DIR/.server/.asking"; flock 8
before=$(date +%s%N); out=$(FCC_SERVER_TIMEOUT=5 "$worker" result "$a" 8>&-); took=$((($(date +%s%N) - before) / 1000000))
exec 8>&-
[[ $out == *"the answer of $a"* ]] && (( took < 3000 )) || fail "result of a finished job waited: $took ms, $out"
touch "$tmp/offline"
"$worker" status | grep -q "^$b .*queued" || fail "an unreachable server must keep the last state"
rm "$tmp/offline"
hud() { echo "{\"session_id\":\"$1\"}" | FCC_LANG=hu NO_COLOR=1 COLUMNS=140 "${worker%/*}/claude-fcc-hud"; }
hud test > "$tmp/out"
grep -q '0 fut · 1 vár a szerveren · 1 kész' "$tmp/out" && grep -q 'edit .*Sonnet · szerver' "$tmp/out" &&
  grep -q 'sorban vár a szerveren · 0 van előtte' "$tmp/out" && grep -q 'Big Review .*Opus · szerver' "$tmp/out" || fail "hud: $(cat "$tmp/out")"
[[ -z $(hud other) ]] || fail "another session sees the job"
echo "ok: status, result and HUD"
frame() { "${worker%/*}/claude-fcc-hud" --frame "$wave" <<< '{"session_id":"test"}'; }
frame | python3 -c 'import json,sys; d=json.load(sys.stdin); assert len(d["ids"]) == 2 and not d["finished"] and d["counts"] == {"queued": 1}, d'

"$worker" stop all > /dev/null 2>&1 && fail "stop all has nothing local to stop"
! grep -q '^stop' "$tmp/calls" || fail "stop all reached the server"
"$worker" stop "$b" | grep -q "stop → $b" || fail "stop"
grep -q "^stop $b$" "$tmp/calls" || fail "stop did not reach the server"
frame | python3 -c 'import json,sys; d=json.load(sys.stdin); assert len(d["ids"]) == 2 and d["finished"] and d["failed"] and "2m " in d["lines"][0], d'
"$worker" clean --days 0 > /dev/null
[[ $("$worker" status) == "no workers" ]] || fail "clean"
echo "ok: stop and clean"

printf 'any | small | %s | read | q\n' "$repo" > "$tmp/tasks"
(for _ in $(seq 50); do [ -s "$tmp/n" ] && [ "$(cat "$tmp/n")" = 3 ] && break; sleep .1; done
 printf '1224-190003-small-00a3\tdone\t5\t-\tx\n' > "$tmp/states") &
out=$("$worker" swarm -w -f "$tmp/tasks") || fail "-w: $out"
[[ $out == *"— done"* && $out == *"the answer of 1224-190003-small-00a3"* ]] || fail "-w result: $out"
echo "ok: any goes to the server on low memory, -w waits for it"

# The worktree of a job is gone: another job's launcher answers for it. No answer at all: -w gives up.
printf 'server | gone | %s | read | q\n' "$repo" > "$tmp/tasks"
gone=$("$worker" swarm -f "$tmp/tasks" | grep -oE '1224-[0-9]+-gone-[0-9a-f]+')
sed -i "s#^script=.*#script=/nowhere#; s#^dir=.*#dir=/nowhere#" "$FCC_WORKER_DIR/.server/$gone"
printf '%s\tdone\t5\t-\tx\n' "$gone" > "$tmp/states"
[[ $("$worker" result "$gone") == *"the answer of $gone"* ]] || fail "a job without its worktree"
touch "$tmp/offline"
printf 'server | lost | %s | read | q\n' "$repo" > "$tmp/tasks"
! FCC_SERVER_GIVE_UP=1 timeout 60 "$worker" swarm -w -f "$tmp/tasks" > "$tmp/out" 2>&1 || fail "-w without an answer must fail"
grep -q -- '— queued' "$tmp/out" || fail "-w did not give up: $(cat "$tmp/out")"
rm "$tmp/offline"
echo "ok: lost worktree and silent server"

# After the start the project's own scripts/after-swarm.sh hears of the workers that may write, and cannot fail the swarm.
printf 'echo "$@" >> "$HOME/after"; sleep 60 & exit 3\n' > "$repo/scripts/after-swarm.sh"
printf 'server | reader | %s | read | q\nserver | writer | %s | write | w\nserver | second | %s | write | w\n' "$repo" "$repo" "$repo" > "$tmp/tasks"
timeout 40 "$worker" swarm -f "$tmp/tasks" > /dev/null 2> "$tmp/err" || fail "a failing after-swarm.sh, or one with a waiter behind it, must not fail the swarm"
[[ $(wc -l < "$tmp/after") == 1 ]] && grep -qE '^1224-[0-9]+-writer-[0-9a-f]+ 1224-[0-9]+-second-[0-9a-f]+$' "$tmp/after" || fail "after-swarm.sh: $(cat "$tmp/after")"
printf 'server | third | %s | write | w\n' "$repo" > "$tmp/tasks"   # one row: the fake's numbers have one digit
FCC_AFTER_SWARM=0 timeout 40 "$worker" swarm -f "$tmp/tasks" > /dev/null 2>&1 || fail "a swarm without the script"
[[ $(wc -l < "$tmp/after") == 1 ]] || fail "after-swarm.sh ran with FCC_AFTER_SWARM=0"
rm "$repo/scripts/after-swarm.sh"
echo "ok: after-swarm.sh"

touch "$tmp/refuse"
printf 'server | no | %s | read | q\n' "$repo" > "$tmp/tasks"
! "$worker" swarm -f "$tmp/tasks" > /dev/null 2> "$tmp/err" || fail "a refused start must fail"
grep -q 'FAILED-TO-START' "$tmp/err" && grep -q 'commit first' "$tmp/err" || fail "refused: $(cat "$tmp/err")"
printf 'server | no | %s | read | q\n' "$tmp/plain" > "$tmp/tasks"
! "$worker" swarm -f "$tmp/tasks" > /dev/null 2> "$tmp/err" || fail "no launcher"
grep -q 'no scripts/server-worker.sh' "$tmp/err" || fail "launcher message"
printf 'server | no | %s | read | q\n' "$repo" > "$tmp/tasks"
! "$worker" swarm -F off -f "$tmp/tasks" > /dev/null 2>&1 || fail "-F off must refuse paid rows"
! "$worker" swarm --lean -f "$tmp/tasks" > /dev/null 2>&1 || fail "--lean must refuse paid rows"
echo "ok: refusals"
