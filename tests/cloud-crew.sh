#!/usr/bin/env bash
# Jobs that wait for a place share one machine, each with its own folder, signs of life and answer. Claude is a fake and GitHub a local repository:
# no network, no model.
set -euo pipefail
src=$(realpath "$(dirname "$0")/../bin")
tmp=$(mktemp -d)
cp -r "$src" "$tmp/bin"; src=$tmp/bin   # so that only the loops of this test are found and ended
trap 'rm -f "$tmp/jobs/.cloud"/*/queued; pkill -f "$src/fcc-cloud _pump" || true; sleep .3; rm -rf -- "$tmp"' EXIT
export FCC_GALLERY=off; unset FCC_GALLERY_DIR FCC_HOME FCC_LOOP_ID FCC_HUD_ALL FCC_CLOUD_STUCK FCC_CLOUD_BEGIN FCC_CLOUD_STARTS FCC_CLOUD_END FCC_CLOUD_RESTART FCC_CLOUD_REUSE FCC_CLOUD_CREW FCC_CLOUD_HELPER CLAUDE_PROJECT_DIR
export PATH="$tmp:$(getconf PATH)" HOME=$tmp FCC_WORKER_DIR="$tmp/jobs" FCC_BIN_DIR="$src" FCC_SESSION_ID=test FCC_SERVER_POLL=0 FCC_LANG=en
export GIT_CONFIG_GLOBAL="$tmp/gitconfig" FCC_CLAUDE_BIN="$tmp/claude" FCC_CLOUD_ANY_REMOTE=1 FCC_CLOUD_PUMP=1 FAKE=$tmp
unset CLAUDE_CONFIG_DIR TMUX TMUX_PANE FCC_CLOUD_MODEL FCC_CLOUD_MAX FCC_CLOUD_LEAN FCC_CLOUD_STEPS FCC_CLOUD_ROUNDS CODEX_THREAD_ID
printf '[user]\n name = t\n email = t@t\n[init]\n defaultBranch = main\n' > "$tmp/gitconfig"
cloud=$tmp/jobs/.cloud; mkdir -p "$cloud"; echo 30 > "$cloud/.max"
fail() { echo "FAIL: $*"; exit 1; }
soon() { for _ in $(seq 100); do ! eval "$1" || return 0; sleep .1; done; return 1; }
cat > "$tmp/claude" <<'STUB'
#!/usr/bin/env bash
if [[ $1 == -p ]]; then echo "$*" >> "$FAKE/messages"; printf '%s' "$2" > "$FAKE/said"; [[ ! -e $FAKE/deaf ]] || exit 1; echo '{"ok": true}'; exit; fi
printf '%s\n' "$*" >> "$FAKE/briefs"; printf '%s' "$4" > "$FAKE/brief"; [[ ! -e $FAKE/refuse ]] || { rm "$FAKE/refuse"; echo no; exit 1; }
echo "View: https://claude.ai/code/session_01Fake$RANDOM$RANDOM?from=cli"
STUB
chmod +x "$tmp/claude"
hub=$tmp/hub.git; git init -q --bare "$hub"; repo=$tmp/repo; git init -q "$repo"; cd "$repo"
echo one > file; git add -A; git commit -qm first; git remote add origin "$hub"; git push -q origin main
printf '{"hasCompletedOnboarding":true,"oauthAccount":{"accountUuid":"a"},"projects":{"%s":{"hasTrustDialogAccepted":true}}}' "$repo" > "$tmp/.claude.json"

last() { sed -n "s/^$2=//p" "$cloud/$1/job" | tail -n 1; }
on_hub() { git -C "$hub" rev-parse -q --verify "refs/heads/fcc-cloud/$1" || true; }
start() {  # NAME ACCESS → id
  printf '%s | %s,time=900 | @task.md\n' "$1" "$2" > "$tmp/row"; echo "look at it" > "$tmp/task.md"
  bash "$src/fcc-cloud" swarm -f "$tmp/row" 2> "$tmp/err" || fail "start: $(cat "$tmp/err")"
}
look() { bash "$src/fcc-cloud" status > "$tmp/out" 2>&1; }
state() { cat "$cloud/$1/state" 2> /dev/null || echo open; }
why() { cat "$cloud/$1/why" 2> /dev/null || true; }
session() { rm -rf "$tmp/$1" "$tmp/$1-tmp"; git clone -q -b "fcc-cloud/$2-start" "$hub" "$tmp/$1"; mkdir "$tmp/$1-tmp"; }  # VM ID: its machine
work() { git -C "$tmp/$1" fetch -q origin "$2" && git -C "$tmp/$1" worktree add -q -B "fcc-cloud/$3" job "$2"; }  # VM COMMIT ID
call() { echo '{"tool_use_id": "toolu_1"}' | TMPDIR="$tmp/$1-tmp" CLAUDE_PROJECT_DIR="$tmp/$1" bash "$tmp/$1/.claude/steps.sh" ${2:-}; }  # VM: a tool call ended
beaten() { session "$1" "$2"; call "$1" > /dev/null; soon '[[ -n $(on_hub "'"$2"'-beat") ]]' || fail "no beat of $2"; look; }  # VM ID
push() {  # VM ID SUBJECT [FILE]
  [[ -z ${4:-} ]] || { echo "$4" > "$tmp/$1/job/$4"; git -C "$tmp/$1/job" add -A; }
  git -C "$tmp/$1/job" commit -q --allow-empty -m "$3" -m "${5:-the body}" && git -C "$tmp/$1/job" push -q ${6:-} origin "HEAD:refs/heads/fcc-cloud/$2" 2> /dev/null
}

ended() {  # VM ID [MESSAGES CACHE_READ]: it works, pushes its report and is seen to be done
  push "$1" "$2" "FCC-CLOUD $2 done" "$2" "the report

USAGE messages=${3:-10} output=100 input=5 cache_write=1000 cache_read=${4:-200000}"; look
  [[ $(state "$2") == done ]] || fail "$2 is not done: $(state "$2")"
}
opened() { wc -l < "$tmp/opened"; }
sed -i 's/^echo "View/echo x >> "$FAKE\/opened"; &/' "$tmp/claude"


export FCC_CLOUD_SESSIONS=1
hook() {  # AGENT TEXT [begins|asked]: a tool call on the machine; no agent: the leader
  printf '{"tool_use_id": "toolu_%s", %s"tool_name": "Bash", "tool_input": {"command": "%s"}}\n' "$RANDOM" "${1:+\"agent_id\": \"$1\", }" "$2" |
    TMPDIR="$tmp/vm-tmp" CLAUDE_PROJECT_DIR="$tmp/vm" bash "$tmp/vm/.claude/steps.sh" ${3:-}
}
steps() { stat -c %s "$tmp/vm-tmp/fcc-cloud-steps-$1" 2> /dev/null || echo 0; }

# One place: the first job has it, three wait. When it is over, one session takes all three.
a=$(start first write); beaten old "$a"; work old "$(last "$a" base)" "$a"
b=$(start second write); c=$(start third write); d=$(start fourth write)
printf 'other | write,model=opus,time=900 | @task.md\n' > "$tmp/row"; e=$(bash "$src/fcc-cloud" swarm -f "$tmp/row" 2> /dev/null)
printf 'long | write,time=3600 | @task.md\n' > "$tmp/row"; f=$(bash "$src/fcc-cloud" swarm -f "$tmp/row" 2> /dev/null)
[[ -e $cloud/$b/queued && -e $cloud/$d/queued && $(opened) == 1 ]] || fail "they do not wait"
export FCC_CLOUD_REUSE=0; pkill -f "$src/fcc-cloud _pump" || true; sleep .3
ended old "$a"; soon '[[ -n $(last "$b" session) && -n $(last "$c" session) && -n $(last "$d" session) ]]' || fail "no crew: $(tail -n 4 "$cloud/$b/job" "$cloud/$c/job" "$cloud/$d/job")"
one=$(last "$b" crew); chat=$(last "$b" session)
[[ -n $one && $(last "$c" crew) == "$one" && $(last "$d" crew) == "$one" && $(last "$c" session) == "$chat" && $(last "$d" session) == "$chat" && $(opened) == 2 ]] || fail "not one session for the three"
[[ -e $cloud/$e/queued && -e $cloud/$f/queued ]] || fail "another model or a long job went along"
[[ $(wc -w <<< "$(last "$one" mates)") == 2 ]] || fail "mates: $(last "$one" mates)"
sleep 1.5; [[ -e $cloud/$e/queued ]] || fail "a crew takes no place"
[[ $(bash "$src/fcc-cloud" max) == *"1 of 30 cloud jobs run, and 2 more on their machines"* ]] || fail "the count: $(bash "$src/fcc-cloud" max)"
echo "ok: three that wait share one session, and only those that fit"

# Its machine: settings with helpers for this one only, a folder and a task for each.
git clone -q -b "fcc-cloud/$one-start" "$hub" "$tmp/vm"; mkdir -p "$tmp/vm-tmp" "$tmp/log/projects/p/s/subagents"
python3 -I -c 'import json, sys
for path, yes in ((sys.argv[1], True), (sys.argv[2], False)):
    assert ("Agent" not in json.load(open(path))["permissions"]["deny"]) == yes, path' "$tmp/vm/.claude/settings.json" "$tmp/old/.claude/settings.json" || fail "who may start helpers"
python3 -I -c 'import json, sys; print(json.dumps({"type": "user", "message": {"role": "user", "content": open(sys.argv[1]).read()}}))' "$tmp/brief" > "$tmp/log/projects/p/s.jsonl"
run=$(sed -n 's/^ *\(python3 .claude\/crew.py [0-9a-f]* .*\)$/\1/p' "$tmp/brief" | head -n 1)
( cd "$tmp/vm" && CLAUDE_CONFIG_DIR=$tmp/log bash -c "$run" ) > "$tmp/out" || fail "its first command: $run"
[[ $(wc -l < "$tmp/out") == 3 ]] || fail "the folders: $(cat "$tmp/out")"
for id in "$b" "$c" "$d"; do
  t=$tmp/vm/crew/$id.md; grep -q "FCC-CLOUD $id done" "$t" && grep -q '^look at it$' "$t" && ! grep -q '@FOLDER@\|@TOP@\|<<<<' "$t" || fail "the task of $id"
  for other in "$b" "$c" "$d"; do [[ $other == "$id" ]] || ! grep -q "$other" "$t" || [[ $(grep "$other" "$t" | grep -vc "crew/$id") == 0 ]] || fail "$id reads of $other"; done
done
mates=($(last "$one" mates)); m=${mates[0]} n=${mates[1]}
[[ $(git -C "$tmp/vm/crew/$m" rev-parse HEAD) == "$(on_hub "$m-start")" && -f $tmp/vm/crew/$m/.claude/steps.sh && -z $(git -C "$tmp/vm" status --porcelain) ]] || fail "the folder of $m"
echo "ok: a folder and a task for each job"

# Calls count for the job of the helper that made them, and so do the signs of life.
hook "" "the leader"; hook h1 "cat $tmp/vm/crew/$one.md"; hook h2 "cat $tmp/vm/crew/$m.md"; hook h2 "ls"; hook h2 "ls"; hook h3 "cat $tmp/vm/crew/$n.md"
hook h4 "cat $tmp/vm/crew/$m.md then /crew/$one and /crew/$n"; hook h5 "cat $tmp/vm/crew/$n.md then /crew/$one and /crew/$m"
[[ $(cat "$tmp/vm-tmp"/*.agent-h4) == "$m" && $(cat "$tmp/vm-tmp"/*.agent-h5) == "$n" ]] || fail "a helper counts for a job that its task names"
rm "$tmp/vm-tmp"/*.agent-h[45]; printf '%3s' "" > "$tmp/vm-tmp/fcc-cloud-steps-$m"; printf '%1s' "" > "$tmp/vm-tmp/fcc-cloud-steps-$n"
[[ $(steps "$one") == 2 && $(steps "$m") == 3 && $(steps "$n") == 1 ]] || fail "steps: $(steps "$one") $(steps "$m") $(steps "$n")"
soon '[[ -n $(on_hub "$one-beat") && -n $(on_hub "$m-beat") && -n $(on_hub "$n-beat") ]]' || fail "not each gives signs of life"
hook h2 "rm x" asked | grep -q '"behavior":"deny"' || fail "a request for permission of a helper"
printf '%40s' "" > "$tmp/vm-tmp/fcc-cloud-steps-$m"; printf '%44s' "" > "$tmp/vm-tmp/fcc-cloud-steps-$m"
hook h2 "ls" | grep -q "STEP LIMIT.*$m more" || fail "the step limit of a helper"
[[ -z $(hook h3 "ls") ]] || fail "the step limit of another one"
printf '%39s' "" > "$tmp/vm-tmp/fcc-cloud-steps-$one"; [[ -z $(hook "" "ls") ]] || fail "the leader is told to end"
echo "ok: steps and signs of life are those of each job"

# What each has used, from the log of its own helper.
say_used() { printf '{"message": {"id": "%s", "usage": {"output_tokens": %s}}}\n' "$1" "$2"; }
say_used m0 5 >> "$tmp/log/projects/p/s.jsonl"; say_used m1 10 > "$tmp/log/projects/p/s/subagents/agent-h1.jsonl"; say_used m2 20 > "$tmp/log/projects/p/s/subagents/agent-h2.jsonl"
used() { TMPDIR=$tmp/vm-tmp CLAUDE_CONFIG_DIR=$tmp/log python3 "$tmp/vm/.claude/crew.py" usage "$1"; }
[[ $(used "$one") == "USAGE messages=2 output=15 "* && $(used "$m") == "USAGE messages=1 output=20 "* ]] || fail "usage: $(used "$one") / $(used "$m")"

# One is stopped: no word to the session, its helper alone is told. Messages are refused.
look; : > "$tmp/messages"; ! bash "$src/fcc-cloud" msg "$n" <<< "hello" 2> /dev/null || fail "a message to a shared machine"
bash "$src/fcc-cloud" stop "$n" || fail "stop"; [[ $(state "$n") == stopped && ! -s $tmp/messages ]] || fail "the whole session was told to stop"
touch -d '-6 minutes' "$tmp/vm-tmp/fcc-cloud-steps-$n.beat"; hook h3 "ls" > /dev/null; soon '[[ -e $tmp/vm-tmp/fcc-cloud-steps-$n.over ]]' || fail "the stopped one does not learn it"
hook h3 "ls" | grep -q STOP || fail "its helper is not told"; [[ -z $(hook h2 "pwd") ]] || fail "another helper is told too"
# One that was stopped before its helper began learns it at the first look.
cp -r "$tmp/vm-tmp" "$tmp/early-tmp"; rm -f "$tmp/early-tmp/fcc-cloud-steps-$n"*
early() { printf '{"tool_use_id": "toolu_9", "agent_id": "h9", "tool_input": {"command": "cat %s"}}' "$tmp/vm/crew/$n.md" | TMPDIR=$tmp/early-tmp CLAUDE_PROJECT_DIR=$tmp/vm bash "$tmp/vm/.claude/steps.sh"; }
early > /dev/null; soon '[[ -e $tmp/early-tmp/fcc-cloud-steps-$n.over ]]' || fail "one stopped before its first sign does not learn it"
early | grep -q STOP || fail "it is not told"
# The first is done, the other goes on: the session still holds its place.
git -C "$tmp/vm" fetch -q origin "$(last "$one" base)"; git -C "$tmp/vm" worktree add -q -B "fcc-cloud/$one" job "$(last "$one" base)"; ended vm "$one"
sleep 1.5; [[ $(state "$m") == open && -e $cloud/$e/queued && $(opened) == 2 ]] || fail "the place was given away"
git -C "$tmp/vm/crew/$m" worktree add -q -B "fcc-cloud/$m" job "$(last "$m" base)"; ln -s "$tmp/vm/crew/$m" "$tmp/mate"; ended mate "$m"
soon '[[ -n $(last "$e" session)$(last "$f" session) ]]' || fail "the next one does not start"
echo "ok: each ends by itself, and the place is free after the last"

# The start fails: each is back in the line, and nothing of the crew is left.
pkill -f "$src/fcc-cloud _pump" || true; sleep .3
for id in "$e" "$f"; do [[ ! -e $cloud/$id/queued ]] || bash "$src/fcc-cloud" stop "$id"; done   # first the one that waits, else it starts
for id in "$e" "$f"; do bash "$src/fcc-cloud" stop "$id" || fail "stop of $id"; done
g=$(start hold write); h=$(start six write); i=$(start seven write); [[ -e $cloud/$h/queued && -e $cloud/$i/queued ]] || fail "six and seven do not wait"
pkill -f "$src/fcc-cloud _pump" || true; sleep .3; : > "$tmp/refuse"; bash "$src/fcc-cloud" stop "$g" > /dev/null; look
soon '[[ $(state "$h") == failed && -n $(last "$i" session) ]] || [[ $(state "$i") == failed && -n $(last "$h" session) ]]' || fail "after a start that failed: $(state "$h") $(state "$i")"
[[ -z $(last "$h" crew) && -z $(last "$i" crew) ]] || fail "a crew is left"
echo "ok: a crew that cannot start comes apart"

# How many share is kept, and the variable goes before it.
[[ $(bash "$src/fcc-cloud" crew) == "up to 8 (auto"* && $(bash "$src/fcc-cloud" crew 2) == "up to 2 jobs"* && $(bash "$src/fcc-cloud" crew) == "up to 2 jobs"* ]] || fail "the number is not kept"
[[ $(FCC_CLOUD_CREW=6 bash "$src/fcc-cloud" crew) == "up to 6 jobs"* ]] || fail "the variable"
[[ $(FCC_CLOUD_CREW=1 bash "$src/fcc-cloud" crew) == "each job gets a machine"* ]] || fail "one"
for n in 0 9 x; do ! bash "$src/fcc-cloud" crew "$n" > /dev/null 2>&1 || fail "crew $n"; done
bash "$src/fcc-cloud" crew auto > /dev/null
# One whose start cannot be made does not hold up the others.
pkill -f "$src/fcc-cloud _pump" || true; sleep .3
for id in "$h" "$i"; do bash "$src/fcc-cloud" stop "$id" > /dev/null || fail "stop of $id"; done
g=$(start hold2 write); h=$(start eight write); i=$(start nine write); k=$(start ten write)
pkill -f "$src/fcc-cloud _pump" || true; sleep .3; [[ -e $cloud/$h/queued && -e $cloud/$i/queued && -e $cloud/$k/queued ]] || fail "they do not wait"
echo "store=$tmp/gone" >> "$cloud/$i/job"; bash "$src/fcc-cloud" stop "$g" > /dev/null; look
soon '[[ -n $(last "$h" session) && -n $(last "$k" session) && $(last "$h" session) == "$(last "$k" session)" ]]' || fail "a broken one holds up the others: $(cat "$cloud/$h/start.log")"
[[ $(last "$i" solo) == 1 && -z $(last "$i" crew) && -z $(last "$i" session) && " $(last "$h" mates)$(last "$k" mates) " != *"$i"* ]] || fail "the broken one: $(tail -n 5 "$cloud/$i/job")"
echo "ok: a broken one stands aside"
