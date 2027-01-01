#!/usr/bin/env bash
# A small cloud job takes over the chat of one that has just ended, and when it does not. Claude is a fake and GitHub a local repository:
# no network, no model.
set -euo pipefail
export FCC_CLOUD_CREW=1   # a session for each job; those that share a machine: cloud-crew.sh
src=$(realpath "$(dirname "$0")/../bin")
tmp=$(mktemp -d)
cp -r "$src" "$tmp/bin"; src=$tmp/bin   # so that only the loops of this test are found and ended
trap 'rm -f "$tmp/jobs/.cloud"/*/queued; pkill -f "$src/fcc-cloud _pump" || true; sleep .3; rm -rf -- "$tmp"' EXIT
export FCC_GALLERY=off; unset FCC_GALLERY_DIR FCC_HOME FCC_LOOP_ID FCC_HUD_ALL FCC_CLOUD_STUCK FCC_CLOUD_BEGIN FCC_CLOUD_STARTS FCC_CLOUD_END FCC_CLOUD_RESTART FCC_CLOUD_REUSE FCC_CLOUD_HELPER CLAUDE_PROJECT_DIR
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
printf '%s\n' "$*" >> "$FAKE/briefs"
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

# The next small one goes into the chat of the first; its machine is made ready for it, and its signs and its answer are its own.
a=$(start first write); beaten vm "$a"; work vm "$(last "$a" base)" "$a"; chat=$(last "$a" session); ended vm "$a"
b=$(start second write); soon '[[ -n $(last "$b" session) ]]'
[[ $(last "$b" session) == "$chat" && $(opened) == 1 && $(last "$b" chat_of) == "$a" && $(last "$b" chat) == 2 ]] || fail "no takeover: $(cat "$cloud/$b/job")"
grep -q "FCC-CLOUD $b done" "$tmp/said" && grep -q '^look at it$' "$tmp/said" || fail "the chat did not get the task"
turn=$(grep '^  cd "\$(git rev-parse' "$tmp/said"); ( cd "$tmp/vm/job" && bash -c "$turn" ) || fail "its first command: $turn"
[[ $(git -C "$tmp/vm" rev-parse HEAD) == "$(on_hub "$b-start")" && ! -e $tmp/vm/job ]] || fail "the machine is not ready for the new job"
call vm > /dev/null; soon '[[ -n $(on_hub "$b-beat") ]]' || fail "it beats not for the new job"
work vm "$(last "$b" base)" "$b"; look; ended vm "$b" 16 500000
[[ $(cat "$cloud/$b/usage") == "USAGE messages=6 output=0 input=0 cache_write=0 cache_read=300000" ]] || fail "what it used is counted twice: $(cat "$cloud/$b/usage")"
bash "$src/fcc-cloud" fetch "$b" > /dev/null; grep -q "^+$b" "$cloud/$b/patch" && ! grep -q "^+$a" "$cloud/$b/patch" || fail "the patch holds the work before"
echo "ok: the next small job takes over the chat"

# Each of these gets a chat of its own; the last check shows that the free one was there all the time.
fresh() {  # WHAT ID
  soon '[[ -n $(last "'"$2"'" session) ]]'; [[ -z $(last "$2" chat_of) && $(last "$2" session) != "$chat" ]] || fail "$1 took over a chat"
}
fresh "one that only reads" "$(start reader read)"
fresh "a switched off one" "$(FCC_CLOUD_REUSE=0 start off write)"
printf 'big | write,time=3600 | @task.md\n' > "$tmp/row"; fresh "a big one" "$(bash "$src/fcc-cloud" swarm -f "$tmp/row" 2> /dev/null)"
printf 'opus | write,model=opus,time=900 | @task.md\n' > "$tmp/row"; fresh "one for another model" "$(bash "$src/fcc-cloud" swarm -f "$tmp/row" 2> /dev/null)"
cp "$cloud/$b/chat-used" "$tmp/used"; sed -i 's/cache_read=[0-9]*/cache_read=2000000/' "$cloud/$b/chat-used"; fresh "after a long talk" "$(start long write)"; cp "$tmp/used" "$cloud/$b/chat-used"
touch -d '-11 minutes' "$cloud/$b/state"; fresh "after a pause" "$(start late write)"; touch "$cloud/$b/state"
echo chat=4 >> "$cloud/$b/job"; fresh "a fifth one" "$(start fifth write)"; echo chat=2 >> "$cloud/$b/job"
# Two at once: one gets it.
start one write > "$tmp/one" & one=$!; printf 'two | write,time=900 | @task2.md\n' > "$tmp/row2"; echo "look at it" > "$tmp/task2.md"; bash "$src/fcc-cloud" swarm -f "$tmp/row2" > "$tmp/two" 2> /dev/null; wait $one
c=$(cat "$tmp/one") d=$(cat "$tmp/two"); soon '[[ -n $(last "$c" session) && -n $(last "$d" session) ]]'
[[ $(grep -l "^chat_of=$b" "$cloud"/*/job | wc -l) == 1 && $(last "$c" session) != "$(last "$d" session)" ]] || fail "two in one chat, or none: $(cat "$cloud/$c/job" "$cloud/$d/job")"
echo "ok: only when it fits, and one at a time"

# The chat cannot be reached: a new one, with a start of its own, so that the old chat sees that the job is not its.
e=$(start base write); soon '[[ -n $(last "$e" session) ]]' || fail "no start: $(cat "$cloud/$e/job")"; beaten vm2 "$e"; work vm2 "$(last "$e" base)" "$e"; chat=$(last "$e" session); ended vm2 "$e"
: > "$tmp/deaf"; f=$(start deaf write); soon '[[ -n $(last "$f" session) ]]' || fail "no new chat: $(cat "$cloud/$f/job" "$cloud/$f/start.log")"; rm "$tmp/deaf"
fresh "after a message that was not confirmed" "$f"; told=$(sed -n 's/.*checkout -q -f --detach \([0-9a-f]*\);.*/\1/p' "$tmp/said")
[[ -n $told && $told != "$(on_hub "$f-start")" && $(last "$f" start) == "$(on_hub "$f-start")" && ! -e $cloud/$f/chat-before ]] || fail "both chats would take the job for theirs"
echo "ok: a chat that does not answer is left alone"
