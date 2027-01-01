#!/usr/bin/env bash
# fcc-worker msg, questions and answer: local workers through the inbox, cloud jobs through fcc-cloud.
# Claude and fcc-cloud are fakes: no network, no model.
set -euo pipefail
worker=$(realpath "$(dirname "$0")/../bin/fcc-worker")
tmp=$(mktemp -d)
pids=()
trap 'kill "${pids[@]}" 2>/dev/null || true; for f in "$tmp"/jobs/*/pid; do [[ -f ${f%pid}exit ]] || kill "$(cat "$f" 2>/dev/null)" 2>/dev/null || true; done; rm -rf -- "$tmp"' EXIT
export HOME=$tmp FCC_HOME="$tmp/.fcc" FCC_WORKER_DIR="$tmp/jobs" FCC_BIN_DIR="$tmp/bin" FCC_CLAUDE_BIN="$tmp/bin/claude" FAKE=$tmp
export PATH="$tmp/bin:$(getconf PATH)" FCC_SESSION_ID=mine FCC_SERVER_POLL=9999 FCC_MIN_FREE_MB=0 FCC_MSG_WAIT=1 FCC_LANG=en FCC_STATUS_TTL=0
unset TMUX TMUX_PANE CODEX_THREAD_ID CLAUDE_CODE_SESSION_ID CLAUDE_CONFIG_DIR FCC_URL
jobs=$FCC_WORKER_DIR; mkdir -p "$tmp/bin" "$jobs/.server" "$jobs/.cloud" "$tmp/proj"; touch "$jobs/.server/.asked"
fail() { echo "FAIL: $*"; exit 1; }
run() { rc=0; "$worker" "$@" > "$tmp/out" 2>&1 || rc=$?; out=$(cat "$tmp/out"); }   # sets out and rc
want() { [[ $rc == "$1" ]] || fail "$2: exit $rc, not $1: $out"; }
ln -s /bin/true "$tmp/bin/systemctl"; ln -s /bin/false "$tmp/bin/systemd-run"; ln -s /bin/true "$tmp/bin/fcc-diag"

cat > "$tmp/bin/fcc-cloud" <<'STUB'
#!/usr/bin/env bash
[ "$1" = msg ] || exit 2
( flock 9; echo $(( $(cat "$FAKE/now" 2>/dev/null || echo 0) + 1 )) > "$FAKE/now"; cat "$FAKE/now" >> "$FAKE/load" ) 9>> "$FAKE/lock"
cat > "$FAKE/got.$2"; echo "$*" >> "$FAKE/calls"
sleep "${SLOW:-0}"
( flock 9; echo $(( $(cat "$FAKE/now") - 1 )) > "$FAKE/now" ) 9>> "$FAKE/lock"
case $2 in *-wait-*) exit 75 ;; *-bad-*) printf 'noise\nfcc-cloud: the session \033[31mrefused\n' >&2; exit 1 ;; *-over-*) echo "fcc-cloud: job has ended" >&2; exit 2 ;; esac
STUB
cat > "$tmp/bin/claude" <<'STUB'
#!/usr/bin/env python3
# Reads its task, then every message until END or the end of the input.
import json, sys
w = json.loads(sys.stdin.readline())["message"]["content"]
def result(): print(json.dumps({"type": "result", "is_error": False, "result": "ok", "num_turns": 1}, separators=(",", ":")), flush=True)
if ".late " in w:  # it has its result, and the process still takes a while to end
    import time
    print(json.dumps({"type": "assistant", "message": {"content": [{"type": "tool_use", "id": "t", "name": "Read", "input": {}}]}}), flush=True)
    result(); sys.stdin.read(); time.sleep(8); sys.exit()
print(json.dumps({"type": "assistant", "message": {"content": [{"type": "tool_use", "id": "t", "name": "Read", "input": {}}]}}), flush=True)
for line in sys.stdin:
    text = json.loads(line)["message"]["content"]
    open(w.split()[0], "a").write(text + "\n")
    if text == "END": break
result()
STUB
chmod +x "$tmp/bin/"{claude,fcc-cloud}

local_worker() {  # ID NAME SESSION: a worker that runs but whose runner is not there
  mkdir -p "$jobs/$1"; sleep 300 & pids+=($!); echo $! > "$jobs/$1/pid"
  printf 'name=%s\nsession=%s\nengine=claude\n' "$2" "$3" > "$jobs/$1/meta"; echo task > "$jobs/$1/prompt.txt"
}
cloud_job() {  # ID NAME SESSION [LAUNCHER]
  mkdir -p "$jobs/.cloud/$1"
  printf 'script=%s\ndir=%s\nname=%s\nsession=%s\nstate=running\nsince=%s\n' "${4:-$tmp/bin/fcc-cloud}" "$tmp" "$2" "$3" "$(date +%s)" > "$jobs/.server/$1"
}
ask() { printf '{"id":"0badcafe","at":%s,"text":"%s","until":%s}' "$(($(date +%s) - ${3:-125}))" "$2" "$(($(date +%s) + ${4:-600}))" > "$1/question"; }
last_state() { tail -n 1 "$1/messages" | python3 -c 'import json,sys; print(json.load(sys.stdin)["state"])'; }

run msg all hi; want 2 "nobody runs"; [[ $out == *"no worker"* ]] || fail "$out"
run msg nobody hi; want 2 "no such worker"
run questions; want 0 questions; [[ $out == "no open questions" ]] || fail "$out"
echo "ok: no running worker"

# The real runner takes the message and says so.
start() { "$worker" run -n "$1" -d "$tmp/proj" -m claude "$tmp/heard.$1 task"; }
one=$(start steer); for _ in $(seq 50); do [[ -s $jobs/$one/child ]] && break; sleep .1; done
export FCC_MSG_WAIT=15
nasty=$'--swarm "q" \'s\' $(touch '"$tmp"$'/pwned) `id`\nnew\tline \e[31mred ő'
run msg steer "$nasty"; want 0 "a running worker"; [[ $out == *"arrived → $one (steer)"*"1 of 1 got it" ]] || fail "$out"
clean="--swarm \"q\" 's' \$(touch $tmp/pwned) \`id\` new line  [31mred ő"
[[ $(cat "$tmp/heard.steer") == "$clean" && ! -e $tmp/pwned ]] || fail "text: $(cat "$tmp/heard.steer")"
python3 - "$jobs/$one/messages" "$clean" <<'PY' || fail "messages: $(cat "$jobs/$one/messages")"
import json, re, sys
a, b = map(json.loads, open(sys.argv[1]))
assert a["state"] == "sent" and b["state"] == "arrived" and a["id"] == b["id"] and re.fullmatch("[0-9a-f]{8}", a["id"])
assert a["text"] == sys.argv[2] and a["from"] == "session-mine" and isinstance(a["at"], int)
PY
[[ $(cat "$jobs/$one/inbox.sent") == "$clean" ]] || fail "inbox.sent"
echo "ok: a local message arrives as written"

# Two at once, beside a line in the old way.
echo "old line" >> "$jobs/$one/inbox"
"$worker" msg "$one" same > "$tmp/o1" & p1=$!; "$worker" msg steer same > "$tmp/o2" & p2=$!
wait $p1 && wait $p2 || fail "two at once: $(cat "$tmp/o1" "$tmp/o2")"
[[ $(grep -cx same "$tmp/heard.steer") == 2 && $(grep -cx "old line" "$tmp/heard.steer") == 1 ]] || fail "two at once: $(cat "$tmp/heard.steer")"
[[ $(grep -c '"arrived"' "$jobs/$one/messages") == 3 ]] || fail "states of two at once"
ask "$jobs/$one" "Which port?"
run answer steer 8080; want 0 answer; grep -qx 8080 "$tmp/heard.steer" && [[ ! -e $jobs/$one/question ]] || fail "answer: $out"
run answer steer again; want 2 "nothing asked"; [[ $out == *"no open question"* ]] || fail "$out"
ask "$jobs/$one" "Left open?"
run msg steer END; want 0 "last message"
for _ in $(seq 80); do [[ -f $jobs/$one/exit ]] && break; sleep .1; done
for _ in $(seq 20); do [[ ! -e $jobs/$one/question ]] && break; sleep .1; done
[[ $(cat "$jobs/$one/exit") == 0 && ! -e $jobs/$one/question ]] || fail "the end of a worker"
run msg "$one" late; want 2 "a finished worker"; [[ $out == *"not running any more"*"(done)"* ]] || fail "$out"
echo "ok: two at once, old lines, answer, end"

# The model has its result, but the worker still runs: nobody promises that the message gets there.
late=$(start late); for _ in $(seq 100); do [[ -e $jobs/$late/inbox.closed ]] && break; sleep .1; done
FCC_MSG_WAIT=1 run msg late "do not deploy"; want 1 "a model that has finished"
[[ $out == *"waiting → $late (late): its model has finished"* && $out != *"by itself"* ]] || fail "$out"
for _ in $(seq 150); do [[ -f $jobs/$late/exit && $(last_state "$jobs/$late") == failed ]] && break; sleep .1; done
[[ $(cat "$jobs/$late/exit") == 0 && $(last_state "$jobs/$late") == failed ]] || fail "a message nobody read: $(cat "$jobs/$late/messages")"
echo "ok: a message that comes too late is not called arrived"

# A worker that ends in between, and one that does not take it in time.
export FCC_MSG_WAIT=8
local_worker 1229-100000-gone-1 gone mine
( for _ in $(seq 50); do [[ -s $jobs/1229-100000-gone-1/inbox ]] && break; sleep .1; done; echo 0 > "$jobs/1229-100000-gone-1/exit" ) &
run msg gone hello; want 1 "ended in between"; [[ $out == *"failed → "*"ended in between"*"0 of 1 got it" ]] || fail "$out"
[[ $(last_state "$jobs/1229-100000-gone-1") == failed ]] || fail "state after the end"
export FCC_MSG_WAIT=1
local_worker 1229-100000-busy-2 busy mine
printf '{"id":"cut o' > "$jobs/1229-100000-busy-2/messages"
run msg busy hello; want 75 waiting; [[ $out == *"waiting → 1229-100000-busy-2 (busy): in its inbox"* ]] || fail "$out"
[[ $(last_state "$jobs/1229-100000-busy-2") == sent && $(cat "$jobs/1229-100000-busy-2/inbox") == hello ]] || fail "a line that was cut off"
run msg busy $' \n\t'; want 2 "an empty text"
run msg busy "$(printf 'x%.0s' $(seq 2000))"; [[ $out != *"at most 2000"* ]] || fail "exactly 2000 is not too long"
run msg busy "$(printf 'ő%.0s' $(seq 2500))"; [[ $out == *"at most 2000"* ]] || fail "no word about the cut"
 [[ $(tail -n 1 "$jobs/1229-100000-busy-2/inbox" | python3 -c 'import sys; print(len(sys.stdin.buffer.read().decode().strip()))') == 2000 ]] || fail "length"
run msg busy "$(printf 'x%.0s' $(seq 1999)) DO NOT DEPLOY"; [[ $out == *"at most 2000"* ]] || fail "no word about a cut at a blank"
echo "ok: ended, waiting, broken line, empty and long text"

# Names: this session first; several need an id.
local_worker 1229-100000-twin-3 twin mine; local_worker 1229-100000-twin-4 twin other
run msg twin hi; [[ $out == *"-twin-3"* && $out != *"-twin-4"* && ! -e $jobs/1229-100000-twin-4/inbox ]] || fail "this session first: $out"
FCC_SESSION_ID=third run msg twin hi; want 2 "two of others"; [[ $out == *"-twin-3"*"-twin-4"* ]] || fail "$out"
local_worker 1229-100000-fix-tests-8 fix-tests mine; mkdir "$jobs/1229-100000-fix-9"; printf 'name=fix\nsession=mine\nengine=claude\n' > "$jobs/1229-100000-fix-9/meta"; echo 0 > "$jobs/1229-100000-fix-9/exit"
run msg fix hi; want 2 "a worker that has ended"; [[ ! -e $jobs/1229-100000-fix-tests-8/inbox ]] || fail "its sibling got the message"
for part in tests-8 8 1229 0-fix; do run msg "$part" hi; want 2 "a part of an id: $part"; [[ $out == *"did you mean"*"1229-100000-fix-tests-8"* && ! -e $jobs/1229-100000-fix-tests-8/inbox ]] || fail "$out"; done
ask "$jobs/1229-100000-fix-tests-8" "Drop it?"; run answer 8 yes; want 2 "an answer by a part"; [[ ! -e $jobs/1229-100000-fix-tests-8/inbox ]] || fail "$out"; rm "$jobs/1229-100000-fix-tests-8/question"
run msg 1229-100000-fix-tests-8 hi; want 75 "its whole id"; [[ -s $jobs/1229-100000-fix-tests-8/inbox ]] || fail "$out"
local_worker 1229-100000-alone-7 alone other
run msg alone hi; want 2 "only another session has it"; [[ $out == *"another session"*"1229-100000-alone-7"* && ! -e $jobs/1229-100000-alone-7/inbox ]] || fail "$out"
run msg --swarm alone hi; want 2 "a swarm of another session"; [[ ! -e $jobs/1229-100000-alone-7/inbox ]] || fail "$out"
run msg alone-7 hi; want 2 "a part of a foreign id"
run msg 1229-100000-alone-7 hi; [[ $out == *"waiting → 1229-100000-alone-7"* ]] || fail "its whole id: $out"
FCC_SESSION_ID=third run msg --swarm twin hi; want 2 "two foreign swarms"
FCC_SESSION_ID=third run msg 1229-100000-twin-4 hi; [[ $out == *"waiting → 1229-100000-twin-4"* ]] || fail "by id: $out"
local_worker 1229-100000-twin-5 twin mine
run msg twin hi; want 2 "two of this session"; [[ $out == *"-twin-3"*"-twin-5"* && $out != *"-twin-4"* ]] || fail "$out"
printf 'name=cx\nsession=mine\nengine=codex\n' > "$jobs/1229-100000-twin-5/meta"
run msg cx hi; want 1 codex; [[ $out == *"takes no messages → "* && ! -e $jobs/1229-100000-twin-5/inbox ]] || fail "$out"
echo "ok: names"

# Cloud jobs.
for i in 1 2 3 4 5 6 7; do cloud_job "1229-110000-blue-$i-000$i" "blue-$i" mine; done
cloud_job 1229-110000-bluebird-aaaa bluebird mine; cloud_job 1229-110000-blue-x-bbbb blue-x other
export SLOW=1; before=$SECONDS
run msg --swarm blue "$nasty"; want 0 swarm; [[ $out == *"7 of 7 got it" && $out != *bluebird* && $out != *blue-x* ]] || fail "$out"
[[ $(sort -n "$tmp/load" | tail -n 1) == 5 ]] && (( SECONDS - before < 6 )) || fail "side by side: $(sort -n "$tmp/load" | tail -n 1)"
[[ $(cat "$tmp/got.1229-110000-blue-3-0003") == "$clean" && ! -e $tmp/pwned ]] || fail "text for the cloud"
grep -qx 'msg 1229-110000-blue-3-0003 --from session-mine' "$tmp/calls" || fail "call: $(cat "$tmp/calls")"
unset SLOW
for k in wait bad over ok; do cloud_job "1229-120000-red-$k-cccc" "red-$k" mine; done
cloud_job 1229-120000-red-srv-dddd red-srv mine "$tmp/server-worker.sh"; touch "$tmp/server-worker.sh"; local_worker 1229-120000-red-l red-l mine
run msg --swarm red hi; want 1 "a mixed swarm"
for l in "waiting → 1229-120000-red-wait-cccc" "failed → 1229-120000-red-bad-cccc (red-bad): the session  [31mrefused" "failed → 1229-120000-red-over-cccc (red-over): job has ended" \
  "arrived → 1229-120000-red-ok-cccc" "takes no messages → 1229-120000-red-srv-dddd" "waiting → 1229-120000-red-l" "1 of 6 got it"; do
  [[ $out == *"$l"* ]] || fail "no '$l' in: $out"
done
run msg blue-3 hi; want 0 "a cloud job by name"
run msg all hi; [[ $out != *blue* && $out == *"-busy-2"* ]] || fail "all is this machine: $out"
mv "$tmp/bin/fcc-cloud" "$tmp/away"; run msg blue-3 hi; want 1 "no helper"; [[ $out == *"fcc-cloud is missing"* ]] || fail "$out"; mv "$tmp/away" "$tmp/bin/fcc-cloud"
echo stopped > "$jobs/.cloud/1229-110000-blue-7-0007/state"
run msg blue-7 hi; want 2 "a cloud job that is over"
run msg 1229-110000-blue-7-0007 hi; want 2 "the same by id"; [[ $out == *"not running any more"* ]] || fail "$out"
echo "ok: cloud jobs"

ask "$jobs/.cloud/1229-110000-blue-1-0001" 'Red \u001b[31m\u202e or $(id)?'; ask "$jobs/.cloud/1229-110000-blue-x-bbbb" "Other?"
ask "$jobs/1229-100000-busy-2" "Too late?" 100 -5; echo '{"id": 3' > "$jobs/.cloud/1229-110000-blue-2-0002/question"
run questions; want 0 questions; [[ $out == '❓ blue-1 (1229-110000-blue-1-0001) 2m: Red  [31m  or $(id)?' ]] || fail "questions: $out"
run questions --all; [[ $out == *"Other?"* && $out != *late* ]] || fail "all questions: $out"
run status; [[ $(grep -c '❓$' <<< "$out") == 2 ]] && grep -q '^1229-110000-blue-1-0001 .*blue-1 ❓$' <<< "$out" || fail "status: $out"
ask "$jobs/1229-100000-twin-3" "Me?"; run status; grep -q '^1229-100000-twin-3 .*❓$' <<< "$out" || fail "status here: $out"
run answer busy yes; want 2 "an expired question"
run answer blue-1 yes; want 0 "answer to the cloud"; [[ $(cat "$tmp/got.1229-110000-blue-1-0001") == yes && ! -e $jobs/.cloud/1229-110000-blue-1-0001/question ]] || fail "$out"
run answer 1229-100000-twin-3 yes; want 75 "an answer that waits"; [[ -e $jobs/1229-100000-twin-3/question ]] || fail "the question must stay open"
FCC_LANG=hu run help; [[ $out == *"answer <id|name>"*"válasz egy worker kérdésére"* ]] || fail "help"
echo "ok: questions and answers"
