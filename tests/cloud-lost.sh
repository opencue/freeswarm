#!/usr/bin/env bash
# When a cloud job is given up and when not: one that works goes on past its time, a session that never started gets another one, a dead
# one is started again once from the work it has pushed, each `lost` says why, and a late end still counts. Claude is a fake and GitHub a
# local repository: no network, no model.
set -euo pipefail
export FCC_CLOUD_CREW=1   # a session for each job; those that share a machine: cloud-crew.sh
src=$(realpath "$(dirname "$0")/../bin")
tmp=$(mktemp -d)
cp -r "$src" "$tmp/bin"; src=$tmp/bin   # so that only the loops of this test are found and ended
trap 'rm -f "$tmp/jobs/.cloud"/*/queued; pkill -f "$src/fcc-cloud _pump" || true; sleep .3; rm -rf -- "$tmp"' EXIT
export FCC_GALLERY=off; unset FCC_GALLERY_DIR FCC_HOME FCC_LOOP_ID FCC_HUD_ALL FCC_CLOUD_STUCK FCC_CLOUD_BEGIN FCC_CLOUD_STARTS FCC_CLOUD_END FCC_CLOUD_RESTART FCC_CLOUD_HELPER CLAUDE_PROJECT_DIR
export PATH="$tmp:$(getconf PATH)" HOME=$tmp FCC_WORKER_DIR="$tmp/jobs" FCC_BIN_DIR="$src" FCC_SESSION_ID=test FCC_SERVER_POLL=0 FCC_LANG=en
export GIT_CONFIG_GLOBAL="$tmp/gitconfig" FCC_CLAUDE_BIN="$tmp/claude" FCC_CLOUD_ANY_REMOTE=1 FCC_CLOUD_PUMP=1 FAKE=$tmp
unset CLAUDE_CONFIG_DIR TMUX TMUX_PANE FCC_CLOUD_MODEL FCC_CLOUD_MAX FCC_CLOUD_LEAN FCC_CLOUD_STEPS FCC_CLOUD_ROUNDS CODEX_THREAD_ID
printf '[user]\n name = t\n email = t@t\n[init]\n defaultBranch = main\n' > "$tmp/gitconfig"
cloud=$tmp/jobs/.cloud; mkdir -p "$cloud"; echo 9 > "$cloud/.max"
fail() { echo "FAIL: $*"; exit 1; }
soon() { for _ in $(seq 100); do ! eval "$1" || return 0; sleep .1; done; return 1; }
cat > "$tmp/claude" <<'STUB'
#!/usr/bin/env bash
if [[ $1 == -p ]]; then echo "$*" >> "$FAKE/messages"; [[ ! -e $FAKE/deaf ]] || exit 1; echo '{"ok": true}'; exit; fi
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
quiet_for() { sed -i "s/^looked=.*/looked=$(($(date +%s) - $2))/" "$cloud/$1/beat"; }  # ID SECONDS since the last look
value() { sed -n "s/^$2=//p" "$cloud/$1/beat"; }
state() { cat "$cloud/$1/state" 2> /dev/null || echo open; }
why() { cat "$cloud/$1/why" 2> /dev/null || true; }
session() { rm -rf "$tmp/$1" "$tmp/$1-tmp"; git clone -q -b "fcc-cloud/$2-start" "$hub" "$tmp/$1"; mkdir "$tmp/$1-tmp"; }  # VM ID: its machine
work() { git -C "$tmp/$1" fetch -q origin "$2" && git -C "$tmp/$1" worktree add -q -B "fcc-cloud/$3" job "$2"; }  # VM COMMIT ID
call() { echo '{"tool_use_id": "toolu_1"}' | TMPDIR="$tmp/$1-tmp" CLAUDE_PROJECT_DIR="$tmp/$1" bash "$tmp/$1/.claude/steps.sh" ${2:-}; }  # VM: a tool call ended
over() { touch -d '-301 seconds' "$tmp/$1-tmp"/*.beat; }   # five minutes later
beaten() { session "$1" "$2"; call "$1" > /dev/null; soon '[[ -n $(on_hub "'"$2"'-beat") ]]' || fail "no beat of $2"; look; }  # VM ID
push() {  # VM ID SUBJECT [FILE]
  [[ -z ${4:-} ]] || { echo "$4" > "$tmp/$1/job/$4"; git -C "$tmp/$1/job" add -A; }
  git -C "$tmp/$1/job" commit -q --allow-empty -m "$3" -m "${5:-the body}" && git -C "$tmp/$1/job" push -q ${6:-} origin "HEAD:refs/heads/fcc-cloud/$2" 2> /dev/null
}
aged() { sed -i "s/^began=.*/began=$(($(date +%s) - $2))/" "$cloud/$1/beat"; }   # ID SECONDS since its first sign
renewed() {  # ID OLD TEXT. Looked at again and again, as in life: one look may fall on a message that is still on its way.
  local _ now
  for _ in $(seq 60); do now=$(last "$1" session); [[ -z $now || $now == "$2" ]] || return 0; look; sleep .2; done
  fail "$3: $(cat "$cloud/$1/job" "$cloud/$1/restart.log")"
}
told() { grep -c -- "$2.*--cloud $1 " "$tmp/messages" 2> /dev/null || true; }   # SESSION TEXT

# 1. Past its time a job that gives signs goes on; its hard end comes all the same. The time runs from the first sign.
a=$(start alive write); beaten alive "$a"; work alive "$(last "$a" base)" "$a"
grep -q 'up to 120 minutes' "$tmp/briefs" && ! grep -q 'finish within' "$tmp/briefs" || fail "the brief tells a time that ends the work"
sed -i "s/^started=.*/started=$(($(date +%s) - 7100))/" "$cloud/$a/job"; aged "$a" 7000
over alive; call alive; look; [[ $(state "$a") == open ]] || fail "given up though it works: $(why "$a")"
aged "$a" 7300; FCC_CLOUD_END=9000 look; [[ $(state "$a") == open ]] || fail "FCC_CLOUD_END"
look; [[ $(state "$a") == lost && $(why "$a") == "over its hard end, was still working [last sign "*"; not started anew; "*" others of its account lost within 15 minutes]" ]] || fail "no hard end: $(state "$a") $(why "$a")"
grep -q "^$a"$'\tlost\t.*\tover its hard end' "$tmp/out" || fail "status: $(cat "$tmp/out")"
"$src/fcc-worker" _server_refresh; "$src/fcc-worker" status > "$tmp/seen"; grep -q "^$a .*lost .*(over its hard end" "$tmp/seen" || fail "worker status: $(cat "$tmp/seen")"
bash "$src/fcc-cloud" result "$a" > "$tmp/out"; grep -qx '(lost: over its hard end, was still working \[last sign .* others of its account lost within 15 minutes\])' "$tmp/out" || fail "result: $(cat "$tmp/out")"
echo "ok: one that works goes on past its time, up to its hard end, and says why"

# 5. It ends later: done, in both records, and looked at once for each commit.
push alive "$a" "half of it" one; look; [[ $(state "$a") == lost ]] || fail "work on the way counts as an end"
push alive "$a" "FCC-CLOUD $a done" two "the late report"; look
[[ $(state "$a") == done && -z $(why "$a") ]] && grep -qx state=done "$tmp/jobs/.server/$a" || fail "a late end is not taken: $(state "$a")"
"$src/fcc-worker" result "$a" > "$tmp/out"; grep -q "the late report" "$tmp/out" && grep -q '^+two' "$cloud/$a/patch" || fail "late result: $(cat "$tmp/out")"
old=$(start older write); beaten older "$old"; work older "$(last "$old" base)" "$old"; echo lost > "$cloud/$old/state"; touch -d '-7 hours' "$cloud/$old/state"
push older "$old" "FCC-CLOUD $old done"; look; [[ $(state "$old") == lost ]] || fail "one that was given up long ago is looked at"
bash "$src/fcc-cloud" result "$old" > /dev/null; [[ $(state "$old") == done ]] || fail "result does not take it"
echo "ok: a late end counts"

# A long command: signs while it runs, none once it has hung for 25 minutes.
b=$(start long write); session long "$b"; sed -i 's/while sleep 30/while sleep .2/' "$tmp/long/.claude/steps.sh"
call long begins; soon '[[ -n $(on_hub "$b-beat") ]]' || fail "no sign during the first command"
one=$(on_hub "$b-beat"); soon '[[ -e $(echo "$tmp"/long-tmp/*.arrived) ]]'; over long
soon '[[ $(on_hub "$b-beat") != "$one" ]]' || fail "no second sign while the command runs"
one=$(on_hub "$b-beat"); sleep .5; touch -d '-26 minutes' "$tmp"/long-tmp/*.open-*; over long; sleep .8
[[ $(on_hub "$b-beat") == "$one" ]] || fail "a command that hangs is taken for work"
call long begins; call long; [[ -z $(compgen -G "$tmp/long-tmp/*.open-*") ]] || fail "the end of a command is not noted"
# A command that is refused never ends. Another tool's refusal does not touch a command that runs.
call long begins; echo '{"tool_name":"Write"}' | TMPDIR=$tmp/long-tmp CLAUDE_PROJECT_DIR=$tmp/long bash "$tmp/long/.claude/steps.sh" asked > /dev/null
[[ -n $(compgen -G "$tmp/long-tmp/*.open-*") ]] || fail "a command that runs lost its mark"
echo '{"tool_name":"Bash"}' | TMPDIR=$tmp/long-tmp CLAUDE_PROJECT_DIR=$tmp/long bash "$tmp/long/.claude/steps.sh" asked | grep -q '"behavior":"deny"' || fail "a command is not refused"
[[ -z $(compgen -G "$tmp/long-tmp/*.open-*") ]] || fail "a refused command seems to run"
echo "ok: signs of life during a long command"

# 2 and 3. A dead writer is started again once, from what it had pushed, and is told of it.
d=$(start dead write); beaten dead "$d"; work dead "$(last "$d" base)" "$d"; was=$(last "$d" session)
push dead "$d" "first half, tests are missing" half; saved=$(on_hub "$d"); look
quiet_for "$d" 950; look; soon '[[ -e $cloud/$d/.ask-$was ]]' || fail "not asked"; sleep .3; look; sleep .3; [[ ! -e $cloud/$d/restarted ]] || fail "it has no time to answer"
touch -d '-301 seconds' "$cloud/$d/.ask-$was"
sed -i 's/^signs=1$/signs=/' "$cloud/$d/job"; look; sleep .3; [[ ! -e $cloud/$d/restarted ]] || fail "a writer from before the signs is started again"
sed -i 's/^signs=$/signs=1/' "$cloud/$d/job"; look; renewed "$d" "$was" "a dead writer is not started again"
[[ $(told "$was" "no sign of life") == 1 && $(told "$was" "Stop now") == 1 ]] || fail "messages: $(cat "$tmp/messages")"
again=$(last "$d" again); [[ $(git -C "$hub" rev-parse "$again^") == "$saved" ]] || fail "it does not start from the saved work"
grep -q '^- first half, tests are missing' "$cloud/$d/brief" && grep -q "worktree add -B fcc-cloud/$d job $again" "$cloud/$d/brief" || fail "the next session is not told"
! push dead "$d" "FCC-CLOUD $d done" || fail "GitHub took the push of the dead one"
over dead; call dead > /dev/null; soon '[[ -e $(echo "$tmp"/dead-tmp/*.over) ]]' || fail "the old session does not notice"
[[ $(call dead) == *'given to another session'* && -z $(on_hub "$d-beat") ]] || fail "the old session goes on"
beaten dead2 "$d"; work dead2 "$again" "$d"; was=$(last "$d" session); quiet_for "$d" 1600; touch -d '-1 hour' "$cloud/$d/restarted"; look
[[ $(state "$d") == lost && $(why "$d") == "silent for 26 minutes, it was started again once ["*"; started anew 1 time(s); "*" others of its account lost within 15 minutes]" && $(last "$d" session) == "$was" ]] || fail "twice: $(state "$d") $(why "$d")"
bash "$src/fcc-cloud" result "$d" > "$tmp/out"; grep -q "partial work is on the branch" "$tmp/out" || fail "its saved work is not named: $(cat "$tmp/out")"
push dead2 "$d" "FCC-CLOUD $d done" rest; look; bash "$src/fcc-cloud" fetch "$d" > /dev/null
[[ $(state "$d") == done ]] && grep -q '^+half' "$cloud/$d/patch" && grep -q '^+rest' "$cloud/$d/patch" || fail "the patch does not hold both halves"
echo "ok: a dead writer is started again once, from its saved work"

# A session that gives no first sign: told once to begin, then another one in the same place; the old one can neither push nor beat for it.
sed 's/^case ${1:-} in$/not_started() { echo "$1" >> "$FAKE\/unstarted"; }\n&/' "$src/fcc-cloud" > "$tmp/fcc-cloud"; mv "$tmp/fcc-cloud" "$src/fcc-cloud"
n=$(start never write); was=$(last "$n" session); look; quiet_for "$n" 200; look; sleep .3
[[ ! -e $cloud/$n/why && $(told "$was" Begin) == 0 ]] || fail "too early"
session never "$n"; work never "$(last "$n" base)" "$n"
quiet_for "$n" 60; look; soon '[[ -e $cloud/$n/.begin-$was ]]' || fail "not told to begin"; look; look
[[ $(grep -c "^$n$" "$tmp/unstarted") == 1 && $(told "$was" "Begin now") == 1 && $(state "$n") == open ]] || fail "not told once: $(cat "$tmp/unstarted" "$tmp/messages")"
grep -q "^$n"$'\trunning\t.*\tdid not start: too many at once' "$tmp/out" || fail "status: $(cat "$tmp/out")"
"$src/fcc-worker" _server_refresh; "$src/fcc-worker" status > "$tmp/seen"; grep -q "^$n .*running .*did not start: too many at once" "$tmp/seen" || fail "worker status: $(cat "$tmp/seen")"
quiet_for "$n" 200; look; renewed "$n" "$was" "no other session"
[[ $(last "$n" unstarted) == 1 && $(last "$n" rounds) == 4 && ! -e $cloud/$n/restarted ]] || fail "what it costs: $(cat "$cloud/$n/job")"
soon '[[ $(told "'"$was"'" "Stop now") == 1 ]]' || fail "the old session is not told"
! push never "$n" "FCC-CLOUD $n done" || fail "GitHub took the push of the session that woke up late"
call never > /dev/null; soon '[[ -e $(echo "$tmp"/never-tmp/*.over) ]]' && [[ -z $(on_hub "$n-beat") ]] || fail "it beats for the new one"
session late "$n"; work late "$(last "$n" base)" "$n"; call late > /dev/null   # cloned only now, with the old brief
soon '[[ -e $(echo "$tmp"/late-tmp/*.over) ]]' && [[ -z $(on_hub "$n-beat") ]] || fail "cloned late, it beats for the new one"
push never "$n" "FCC-CLOUD $n done" "" "" -f; look; [[ $(state "$n") == open ]] || fail "its forced answer was taken"
git -C "$hub" update-ref "refs/heads/fcc-cloud/$n" "$(last "$n" again)"
rm "$cloud/$n/beat"; echo unstarted=1 >> "$cloud/$n/job"   # the forced commit was taken for a sign
# Each try has more patience: at 240 + 180 seconds the second one still waits.
look; was=$(last "$n" session); quiet_for "$n" 450; look; soon '[[ -e $cloud/$n/.begin-$was ]]'; sleep .3; look; sleep .3; [[ $(last "$n" session) == "$was" ]] || fail "no growing pause"
beaten ok "$n"; [[ $(last "$n" unstarted) == 0 && ! -e $cloud/$n/why ]] || fail "it has started, and the tries are still counted"
echo "ok: a session that did not start gets another one, and can never answer for it"

# The tries end.
echo unstarted=3 >> "$cloud/$n/job"; g=$(start gone read); look; echo unstarted=3 >> "$cloud/$g/job"; was=$(last "$g" session)
quiet_for "$g" 1500; look; sleep .3; [[ $(state "$g") == open && $(last "$g" session) == "$was" ]] || fail "the last try has less patience"
quiet_for "$g" 300; look; [[ $(state "$g") == lost && $(why "$g") == "did not start: too many at once [never gave a sign"*"; not started anew; "*" others of its account lost within 15 minutes]" ]] || fail "no end: $(state "$g") $(why "$g")"
echo "ok: the tries end"

# The jobs whose newest commit was an old handover: the next round left no sign, and nobody noticed.
h=$(start hand write); beaten hand "$h"; work hand "$(last "$h" base)" "$h"; was=$(last "$h" session); push hand "$h" "FCC-CLOUD $h more" part "left: the rest"
look; renewed "$h" "$was" "no next round"; was=$(last "$h" session); look; quiet_for "$h" 250; look; soon '[[ -e $cloud/$h/.begin-$was ]]' || fail "not told"
sleep .3; [[ $(why "$h") == "the next round did not start: too many at once" ]] || fail "why: $(why "$h")"
quiet_for "$h" 200; look; renewed "$h" "$was" "a next round that did not start is not tried again"
grep -q 'left: the rest' "$cloud/$h/brief" || fail "the handover is lost"
# The start was cut off after the job had left the line: no session at all.
printf 'session=\nstarted=%s\n' "$(($(date +%s) - 1500))" >> "$cloud/$h/job"; look; quiet_for "$h" 550; look; sleep .3; [[ -z $(last "$h" session) ]] || fail "a start that is under way is doubled"
quiet_for "$h" 900; look; renewed "$h" "" "a start that was cut off is not made up for"
echo "ok: a next round that did not start is tried again"

# A fix of what a given-up session forced onto the branch: its answer holds no restart, and still counts.
f=$(start fixed write); beaten fixed "$f"; work fixed "$(last "$f" base)" "$f"; push fixed "$f" "FCC-CLOUD $f done" x; look
echo "again=$(git -C "$hub" rev-parse main)0" >> "$cloud/$f/job"; was=$(last "$f" session)
echo "a finding" | bash "$src/fcc-cloud" fix "$f" > "$tmp/out" 2>&1 || fail "fix: $(cat "$tmp/out")"; renewed "$f" "$was" "no fix"
beaten fixed2 "$f"; work fixed2 "$(on_hub "$f")" "$f"; push fixed2 "$f" "FCC-CLOUD $f done" y; look; [[ $(state "$f") == done ]] || fail "the answer of the fix was thrown away"
echo "ok: the answer of a fix is not thrown away"

# The worker said it failed, GitHub did not answer, no time in the line.
w=$(start bad read); beaten bad "$w"; work bad "$(last "$w" base)" "$w"; push bad "$w" "FCC-CLOUD $w failed"; look
[[ $(state "$w") == failed ]] && grep -q "^$w"$'\tfailed\t.*\tits worker reported it as failed' "$tmp/out" || fail "failed: $(cat "$tmp/out")"
q=$(start quiet read); beaten quiet "$q"; aged "$q" 7300; mv "$hub" "$hub.away"; look || true; mv "$hub.away" "$hub"
[[ $(state "$q") == lost && $(why "$q") == "GitHub did not answer ["*" others of its account lost within 15 minutes]" ]] || fail "no GitHub: $(state "$q") $(why "$q")"
# One who asks for one job only notices it, too.
s=$(start single read); beaten single "$s"; : > "$cloud/$s/restarted"; touch -d '-1 hour' "$cloud/$s/restarted"; quiet_for "$s" 1600
bash "$src/fcc-cloud" _state "$s" > "$tmp/out"; [[ $(cat "$tmp/out") == lost ]] || fail "alone: $(cat "$tmp/out")"
# A record without a time, as a hand-made one: it is no error, and its hard end is that of all.
t=$(start timeless read); beaten timeless "$t"; sed -i '/^time=/d' "$cloud/$t/job"
[[ $(bash "$src/fcc-cloud" _state "$t" 2>&1) == running ]] || fail "no time: $(bash "$src/fcc-cloud" _state "$t" 2>&1)"
echo "ok: each end has its reason"

# A write job that is lost with saved work is started again from it, once: here the computer slept over its hard end.
rm -f "$tmp/deaf"; echo 30 > "$cloud/.max"
dozed() {  # NAME VM [FILE] → id: with FILE it has pushed half of its work; it has been silent since
  local id; id=$(start "$1" write); beaten "$2" "$id" >&2; work "$2" "$(last "$id" base)" "$id" >&2
  [[ -z ${3:-} ]] || push "$2" "$id" "half of it, tests are missing" "$3" >&2
  look; echo "$id"
}
slept() { aged "$1" 9000; quiet_for "$1" 1600; }
r=$(dozed revived vm-r part); was=$(last "$r" session); saved=$(on_hub "$r"); slept "$r"; look
renewed "$r" "$was" "a lost writer with saved work is not started again"
again=$(last "$r" again); [[ $(git -C "$hub" rev-parse "$again^") == "$saved" && $(state "$r") == open && -e $cloud/$r/restarted && ! -e $cloud/$r/revive ]] || fail "not from the saved work: $(state "$r")"
grep -q 'given up as lost.*saved work: .* half of it, tests are missing' "$cloud/$r/brief" && grep -q '^- half of it, tests are missing' "$cloud/$r/brief" || fail "it is not told what was done"
[[ $(told "$was" "Stop now") == 1 ]] || fail "the old session is not told to stop: $(cat "$tmp/messages")"
! grep -qx state=lost "$tmp/jobs/.server/$r" || fail "the record still says lost"
echo "ok: a lost writer goes on from its saved work"
# Only once: lost again, it stays so.
was=$(last "$r" session); beaten vm-r2 "$r"; work vm-r2 "$again" "$r"; push vm-r2 "$r" "more of it" more; look; slept "$r"; look
for _ in 1 2 3 4; do sleep 1; look; done
[[ $(state "$r") == lost && $(last "$r" session) == "$was" && ! -e $cloud/$r/revive ]] || fail "started again twice: $(state "$r")"
echo "ok: never twice"
# Not one that may be at work (the word does not reach it), not one without saved work, not one that was stopped.
touch "$tmp/deaf"; m=$(dozed deafone vm-m part); mw=$(last "$m" session); slept "$m"; look
soon '[[ -e $cloud/$m/restarted ]]' || fail "never tried: $(cat "$cloud/$m/job")"; sleep 2; rm "$tmp/deaf"
[[ $(state "$m") == lost && $(last "$m" session) == "$mw" && -z $(last "$m" again) ]] || fail "started beside one that may work"
e=$(dozed empty vm-e); ew=$(last "$e" session); slept "$e"; look
soon '[[ $(state "$e") == lost && ! -e $cloud/$e/revive ]]' || fail "the mark stays on one without saved work"
[[ $(last "$e" session) == "$ew" && ! -e $cloud/$e/restarted ]] || fail "started again without saved work"
t=$(dozed ended vm-t part); tw=$(last "$t" session); aged "$t" 9000; look
[[ $(state "$t") == lost && -e $cloud/$t/revive ]] || fail "one that still works is not lost and marked: $(state "$t")"
bash "$src/fcc-cloud" stop "$t" > "$tmp/out" 2>&1 || fail "stop: $(cat "$tmp/out")"
quiet_for "$t" 1600; look; sleep 2
[[ $(state "$t") == stopped && $(last "$t" session) == "$tw" && ! -e $cloud/$t/restarted ]] || fail "a stopped one is started again"
echo "ok: not one that may work, that has saved nothing, or that was stopped"

# GitHub fails after the one revival is claimed. Only the program that starts a lost job again names itself the author of git: its fetch
# of the job in `no-fetch` fails once, its push of the job in `no-push` every time.
export REAL_GIT; REAL_GIT=$(command -v git)
cat > "$tmp/git" <<'STUB'
#!/usr/bin/env bash
if [[ ${GIT_AUTHOR_NAME:-} == fcc-cloud ]]; then
  for op in fetch push; do
    # The job's own ref and no other: its beat branch is removed by a push too.
    [[ -s $FAKE/no-$op && " $* " == *" $op "*"fcc-cloud/$(cat "$FAKE/no-$op") "* ]] || continue
    echo "$op" >> "$FAKE/refused-$op"; [[ $op == push ]] || rm "$FAKE/no-$op"
    echo "error: failed to $op some refs" >&2; exit 1
  done
fi
exec "$REAL_GIT" "$@"
STUB
chmod +x "$tmp/git"
u=$(dozed unanswered vm-u part); uw=$(last "$u" session); saved=$(on_hub "$u"); echo "$u" > "$tmp/no-fetch"; slept "$u"; look
renewed "$u" "$uw" "one fetch that failed used up the only revival"
[[ -e $tmp/refused-fetch && $(git -C "$hub" rev-parse "$(last "$u" again)^") == "$saved" && $(grep -c '^again=.' "$cloud/$u/job") == 1 ]] || fail "not once from the saved work: $(cat "$cloud/$u/job")"
echo "ok: one fetch that fails does not use up the revival"
v=$(dozed unpushed vm-v part); vw=$(last "$v" session); saved=$(on_hub "$v"); echo "$v" > "$tmp/no-push"; slept "$v"; look
for _ in $(seq 300); do [[ $(cat "$tmp/refused-push" 2> /dev/null | wc -l) -lt 5 ]] || break; sleep .1; done
soon 'flock -n "$cloud/$v/.restarting" true' || fail "the restart does not end"
rm "$tmp/no-push"; for _ in 1 2 3; do sleep 1; look; done
[[ $(wc -l < "$tmp/refused-push") == 5 && $(state "$v") == lost && $(last "$v" session) == "$vw" && -z $(last "$v" again) && -e $cloud/$v/restarted && ! -e $cloud/$v/revive && ! -e $cloud/$v/queued && $(on_hub "$v") == "$saved" ]] || fail "after five failed pushes: $(state "$v"), refused $(wc -l < "$tmp/refused-push"), session $(last "$v" session) of $vw, again $(last "$v" again), hub $(on_hub "$v") of $saved, marks $(cd "$cloud/$v" && ls -d restarted revive queued 2> /dev/null | tr '\n' ' ')"
rm "$cloud/$v/why"; bash "$src/fcc-cloud" result "$v" > "$tmp/out"
grep -q 'the last message to it arrived' "$tmp/out" && ! grep -q 'failed to push' "$tmp/out" || fail "a push error is taken for the last message: $(cat "$tmp/out")"
echo "ok: five failed pushes leave it lost, with nothing in the line, and are not told as its last message"

# One that waited 12 hours in the line has no session: with saved work it is put into the line again, once, without it stays lost.
holder=$(start holder write)   # it takes the one place there will be
handed() {  # NAME VM [FILE] → id: it has handed over, and there is no place for its next session
  local id; echo 30 > "$cloud/.max"; id=$(start "$1" write); beaten "$2" "$id" >&2; work "$2" "$(last "$id" base)" "$id" >&2
  [[ -z ${3:-} ]] || push "$2" "$id" "half of it, tests are missing" "$3" >&2
  echo 1 > "$cloud/.max"; push "$2" "$id" "FCC-CLOUD $id more" "" "left: the rest" >&2; look
  [[ -e $cloud/$id/queued && -z $(last "$id" session) ]] || fail "not in the line: $(state "$id")" >&2
  echo "$id"
}
waited() { echo "queued_at=$(($(date +%s) - 43300))" >> "$cloud/$1/job"; look; }  # ID
x=$(handed longwait vm-x part); saved=$(on_hub "$x"); waited "$x"
for _ in $(seq 100); do [[ -z $(last "$x" again) || ! -e $cloud/$x/queued ]] || break; sleep .1; look; done
again=$(last "$x" again)
[[ -n $again && $(git -C "$hub" rev-parse "$again^") == "$saved" && $(on_hub "$x") == "$again" && $(state "$x") == open && -e $cloud/$x/queued && -e $cloud/$x/restarted && ! -e $cloud/$x/revive ]] || fail "not queued again from the saved work: $(state "$x") $(why "$x")"
grep -q 'given up as lost: waited 12 hours in the line' "$cloud/$x/brief" && grep -q '^- half of it, tests are missing' "$cloud/$x/brief" || fail "it is not told what was done"
git -C "$hub" log -1 --format=%B "$again" | grep 'given up as lost' | grep -qF '[' && fail "what was seen of it here stands on GitHub too"
waited "$x"; for _ in 1 2 3; do sleep 1; look; done
[[ $(state "$x") == lost && $(on_hub "$x") == "$again" && $(grep -c '^again=.' "$cloud/$x/job") == 1 && ! -e $cloud/$x/queued ]] || fail "queued again twice: $(state "$x")"
grep -q '^waited 12 hours in the line' "$cloud/$x/why" || fail "the second loss has the reason of the restart: $(cat "$cloud/$x/why")"
y=$(handed nothing vm-y); saved=$(on_hub "$y"); waited "$y"
soon '[[ ! -e $cloud/$y/revive ]]' || fail "the mark stays on one without saved work"
for _ in 1 2 3; do sleep 1; look; done
[[ $(state "$y") == lost && -z $(last "$y" again) && ! -e $cloud/$y/restarted && ! -e $cloud/$y/queued && $(on_hub "$y") == "$saved" ]] || fail "queued again without saved work: $(state "$y")"
echo 30 > "$cloud/.max"
echo "ok: 12 hours in the line: once from saved work, not without it"
