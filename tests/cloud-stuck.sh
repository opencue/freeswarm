#!/usr/bin/env bash
# A cloud job that makes no progress: its session gives signs of life (beats), one without them for 10 minutes is marked and asked, and
# one that stays silent is started again once. What is given up, and why: cloud-lost.sh. Claude is a fake and GitHub a local repository: no network, no model.
set -euo pipefail
export FCC_CLOUD_CREW=1   # a session for each job; those that share a machine: cloud-crew.sh
src=$(realpath "$(dirname "$0")/../bin")
tmp=$(mktemp -d)
cp -r "$src" "$tmp/bin"; src=$tmp/bin   # so that only the loops of this test are found and ended
trap 'rm -f "$tmp/jobs/.cloud"/*/queued; pkill -f "$src/fcc-cloud _pump" || true; sleep .3; rm -rf -- "$tmp"' EXIT
export FCC_GALLERY=off; unset FCC_GALLERY_DIR FCC_HOME FCC_LOOP_ID FCC_HUD_ALL FCC_CLOUD_STUCK FCC_CLOUD_BEGIN FCC_CLOUD_STARTS FCC_CLOUD_END FCC_CLOUD_RESTART FCC_CLOUD_HELPER CLAUDE_PROJECT_DIR
export PATH="$tmp:$(getconf PATH)" HOME=$tmp FCC_WORKER_DIR="$tmp/jobs" FCC_BIN_DIR="$src" FCC_SESSION_ID=test FCC_SERVER_POLL=0 FCC_LANG=en
export GIT_CONFIG_GLOBAL="$tmp/gitconfig" FCC_CLAUDE_BIN="$tmp/claude" FCC_CLOUD_ANY_REMOTE=1 FCC_CLOUD_PUMP=1 FAKE=$tmp
export FCC_STATUS_TTL=0   # the records are changed by hand here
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
  printf '%s | %s,time=9000 | @task.md\n' "$1" "$2" > "$tmp/row"; echo "look at it" > "$tmp/task.md"
  bash "$src/fcc-cloud" swarm -f "$tmp/row" 2> "$tmp/err" || fail "start: $(cat "$tmp/err")"
}
session() { rm -rf "$tmp/$1"; git clone -q -b "fcc-cloud/$2-start" "$hub" "$tmp/$1"; mkdir "$tmp/$1-tmp"; }  # VM ID: its machine
call() { echo '{}' | TMPDIR="$tmp/$1-tmp" CLAUDE_PROJECT_DIR="$tmp/$1" bash "$tmp/$1/.claude/steps.sh" ${2:-}; }  # VM: a tool call ended
over() { touch -d '-301 seconds' "$tmp/$1-tmp"/*.beat; }   # five minutes later
status() { "$src/fcc-worker" _server_refresh; "$src/fcc-worker" status > "$tmp/seen"; }
look() { bash "$src/fcc-cloud" status > "$tmp/out" 2>&1; }
quiet_for() { sed -i "s/^looked=.*/looked=$(($(date +%s) - $2))/" "$cloud/$1/beat"; }  # ID SECONDS since the last look
stuck() { sed -n 's/^stuck=//p' "$cloud/$1/beat"; }

# The hook, for real, in a clone.
w=$(start writer write); session vm "$w"
git -C "$tmp/vm" show HEAD:.claude/settings.json | python3 -I -c 'import json, sys; h = json.load(sys.stdin)["hooks"]; assert h["PostToolUseFailure"][0]["hooks"][0]["command"].endswith(" failed")'
# A request for permission is refused, whatever it is, and is no step: nobody clicks in the cloud.
git -C "$tmp/vm" show HEAD:.claude/settings.json | python3 -I -c 'import json, sys; g = json.load(sys.stdin)["hooks"]["PermissionRequest"][0]; assert "matcher" not in g and g["hooks"][0]["command"].endswith(" asked")'

echo mine > "$tmp/vm/staged"; git -C "$tmp/vm" add staged; before=$(git -C "$tmp/vm" status --porcelain; git -C "$tmp/vm" rev-parse HEAD)
look; quiet_for "$w" 200; look; [[ $(stuck "$w") == 0 ]] || fail "marked before its first beat is due: $(cat "$cloud/$w/beat")"
[[ -z $(call vm) ]] || fail "the hook says something"
soon '[[ -n $(on_hub "$w-beat") ]]' || fail "no beat"
one=$(on_hub "$w-beat")
[[ $(git -C "$hub" log -1 --format=%s%b "$one") == 'beat 1' && $(git -C "$hub" ls-tree --name-only "$one") == vercel.json && -z $(on_hub "$w") ]] || fail "what the beat holds"
# Vercel reads the file from the commit itself: without it every beat and every start stood there as a blocked deployment.
for at in "$one" "fcc-cloud/$w-start"; do
  [[ $(git -C "$hub" show "$at:vercel.json") == '{"git": {"deploymentEnabled": false}}' ]] || fail "Vercel would build $at"
done
[[ $before == "$(git -C "$tmp/vm" status --porcelain; git -C "$tmp/vm" rev-parse HEAD)" ]] || fail "the beat touched the clone"
call vm; call vm failed; sleep .7; [[ $(on_hub "$w-beat") == "$one" ]] || fail "a beat before five minutes are over"
soon '[[ -e $(echo "$tmp"/vm-tmp/*.arrived) ]]'; over vm; call vm failed
soon '[[ $(on_hub "$w-beat") != "$one" ]]' || fail "no second beat"
[[ $(git -C "$hub" log -1 --format=%s "fcc-cloud/$w-beat") == 'beat 2' ]] || fail "a failed call counts as a step"
echo "ok: a beat, every five minutes at most"

# Where it stands: its line, its commits and its steps come with the beat, and are shown. Nothing of it is a file of the repository.
shows() { echo '{"session_id":"test"}' | NO_COLOR=1 COLUMNS=200 LC_ALL=C.UTF-8 XDG_STATE_HOME="$tmp/state" "$src/claude-fcc-hud"; }
p=$(start places write); look; quiet_for "$p" 130; look; "$src/fcc-worker" _server_refresh
[[ $(shows) == *'not begun yet · waiting for 2 min'* ]] || fail "HUD before the first sign: $(shows)"
"$src/fcc-worker" status > "$tmp/seen"; grep -q "^$p .*not begun yet, waiting for 2 min" "$tmp/seen" || fail "status before the first sign: $(cat "$tmp/seen")"
# `status` and the HUD look in the background too, and would write over what is set here by hand: not from here to the end of this part.
export FCC_SERVER_POLL=600; flock "$tmp/jobs/.server/.asking" true
session at "$p"; git -C "$tmp/at" fetch -q origin main; git -C "$tmp/at" worktree add -q --detach job origin/main
git -C "$tmp/at/job" commit -q --allow-empty -m "part one"; printf '2/5 writes the \033[31mtest\nstep=999\n' > "$tmp/at/progress"
[[ -z $(git -C "$tmp/at" status --porcelain) ]] || fail "progress is no ignored file: $(git -C "$tmp/at" status --porcelain)"
call at; soon '[[ -n $(on_hub "$p-beat") ]]' || fail "no beat with a line"; look
[[ $(grep -v '^at=' "$cloud/$p/progress") == $'step=1\nsaved=1\nnote=2/5 writes the [31mtest' ]] || fail "progress: $(cat -v "$cloud/$p/progress")"
[[ $(shows) == *'2/5 writes the [31mtest · step 1 · 1 saved · sign just now'* ]] || fail "HUD at work: $(shows)"
"$src/fcc-worker" status > "$tmp/seen"; grep -qF '· 2/5 writes the [31mtest, step 1, 1 saved' "$tmp/seen" || fail "status at work: $(cat "$tmp/seen")"
was=$(cat "$cloud/$p/progress"); grep -qF '1 saved, sign 0 min ago' "$tmp/seen" || fail "status tells no age: $(cat "$tmp/seen")"
mv "$hub" "$hub.away"; look || true; mv "$hub.away" "$hub"; [[ $(cat "$cloud/$p/progress") == "$was" ]] || fail "without GitHub the last line is gone"
[[ $(shows) == *'2/5 writes the [31mtest · step 1 · 1 saved'* && $(shows) != *'sign '* ]] || fail "HUD without an answer of GitHub: $(shows)"; look
echo "started=$(($(date +%s) - 26000))" >> "$cloud/$p/job"; [[ $(shows) == *'min left at most · 2/5 writes'* ]] || fail "HUD near its end: $(shows)"
sed -i 's/^at=.*/at=0123/' "$cloud/$p/progress"; "$src/fcc-worker" status > "$tmp/seen"
grep -q "^$p " "$tmp/seen" || fail "status does not show the job: $(cat "$tmp/seen")"
[[ $(shows) != *'2/5 writes'* ]] && ! grep -q '2/5 writes' "$tmp/seen" || fail "the line of another beat is shown"
look; [[ $(cat "$cloud/$p/progress") == "$was" && $(shows) == *'2/5 writes'* ]] || fail "the line is not read again"
echo secret-thing > "$tmp/secret"; ln -sf "$tmp/secret" "$tmp/at/progress"; over at; call at
soon '[[ $(git -C "$hub" log -1 --format=%s "fcc-cloud/$p-beat") == "beat 2" ]]' || fail "no beat beside a link"
[[ $(git -C "$hub" log --format=%B "fcc-cloud/$p-beat") != *secret-thing* ]] || fail "what a link points to was published"
sleep .5; rm "$tmp/at/progress"; ln "$tmp/secret" "$tmp/at/progress"; soon '[[ -e $(echo "$tmp"/at-tmp/*.arrived) ]]'; over at; call at
soon '[[ $(git -C "$hub" log -1 --format=%s "fcc-cloud/$p-beat") == "beat 3" ]]' || fail "no beat beside a second name"
[[ $(git -C "$hub" log --format=%B "fcc-cloud/$p-beat") != *secret-thing* ]] || fail "a file with a second name was published"
sleep .5; rm "$tmp/at/progress"; mkfifo "$tmp/at/progress"; soon '[[ -e $(echo "$tmp"/at-tmp/*.arrived) ]]'; over at; call at
soon '[[ $(git -C "$hub" log -1 --format=%s "fcc-cloud/$p-beat") == "beat 4" ]]' || fail "a pipe holds the beat up"
sleep .5; rm "$tmp/at/progress"; printf 'sends API_\001TOK\033EN=abcdef123456 to me@example.com%0150d https://me:QQ%0280d@host/x\n' 0 0 > "$tmp/at/progress"; soon '[[ -e $(echo "$tmp"/at-tmp/*.arrived) ]]'; over at; call at
soon '[[ $(git -C "$hub" log -1 --format=%s "fcc-cloud/$p-beat") == "beat 5" ]]' || fail "no beat with a secret in the line"
[[ $(git -C "$hub" log -1 --format=%b "fcc-cloud/$p-beat") == *'note=sends API_TOKEN=••• to •••'* && $(git -C "$hub" log -1 --format=%b "fcc-cloud/$p-beat") != *QQ* ]] || fail "a secret in the line: $(git -C "$hub" log -1 --format=%b "fcc-cloud/$p-beat")"
sleep .5; printf 'sends \377 https://me:QQ%04000d@host/x\n' 0 > "$tmp/at/progress"; soon '[[ -e $(echo "$tmp"/at-tmp/*.arrived) ]]'; over at; call at
soon '[[ $(git -C "$hub" log -1 --format=%s "fcc-cloud/$p-beat") == "beat 6" ]]' || fail "no beat with a line that is no text"
[[ $(git -C "$hub" log -1 --format=%B "fcc-cloud/$p-beat") != *note=* ]] || fail "a line that is no text was sent"
git -C "$hub" update-ref "refs/heads/fcc-cloud/$p-beat" "$(sed -n 's/^at=//p' <<< "$was")"; look
[[ $(shows) == *'2/5 writes'* ]] || fail "the first beat is not shown again: $(shows)"
# A new session: the sign of the one before is taken off GitHub, its line is still noted here.
git -C "$hub" update-ref -d "refs/heads/fcc-cloud/$p-beat"; echo "session=another" >> "$cloud/$p/job"; "$src/fcc-worker" status > "$tmp/seen"
[[ $(shows) != *'2/5 writes'* ]] && ! grep -q '2/5 writes' "$tmp/seen" || fail "the line of the session before is shown for the new one"
printf 'round=2\nrounds=3\n' >> "$cloud/$p/job"; sed -i 's/^state=.*/state=queued/' "$tmp/jobs/.server/$p"
[[ $(shows) == *'round 2 of 3 is next'* ]] || fail "HUD between two rounds: $(shows)"
echo stopped > "$cloud/$p/state"; sed -i 's/^state=.*/state=stopped/' "$tmp/jobs/.server/$p"
export FCC_SERVER_POLL=0
echo "ok: where a job stands is shown"

# A push that is refused, or a slow one, is no matter of the session.
session refused "$w"; git -C "$tmp/refused" remote set-url origin "$tmp/nowhere"
call refused > "$tmp/out" 2>&1 && [[ ! -s $tmp/out ]] || fail "a refused push reaches the session: $(cat "$tmp/out")"
soon '(( $(date +%s) - $(stat -c %Y "$tmp"/refused-tmp/*.beat) >= 230 ))' || fail "after a refused push the next try comes only in five minutes"
session slow "$w"; printf '#!/bin/sh\nsleep 3\n' > "$tmp/ssh"; chmod +x "$tmp/ssh"; git -C "$tmp/slow" remote set-url origin ssh://nobody/x
t=$(date +%s%N); GIT_SSH="$tmp/ssh" call slow; (( ($(date +%s%N) - t) / 1000000 < 1500 )) || fail "the session waits for the push"
echo "ok: a refused or slow push does not reach the session"

# The mark, by the clock of this computer.
look; quiet_for "$w" 500; look; [[ $(stuck "$w") == 0 ]] || fail "marked too early"
mv "$hub" "$hub.away"; quiet_for "$w" 4000; look || true; mv "$hub.away" "$hub"
grep -qx looked=0 "$cloud/$w/beat" || fail "the time until the next answer would count"
look; [[ $(stuck "$w") == 0 ]] || fail "the time without GitHub counts: $(cat "$cloud/$w/beat")"
quiet_for "$w" 290; look; (( $(stuck "$w") >= 780 )) || fail "no mark: $(cat "$cloud/$w/beat")"
status; grep -q "$w .*running .*⚠ no progress for 13 min" "$tmp/seen" || fail "status: $(cat "$tmp/seen")"
FCC_LANG=hu "$src/fcc-worker" status > "$tmp/seen"; grep -q '⚠ 13 perce nem halad' "$tmp/seen" || fail "status in Hungarian: $(cat "$tmp/seen")"
hud() { echo '{"session_id":"test"}' | NO_COLOR=1 COLUMNS=160 LC_ALL=C.UTF-8 XDG_STATE_HOME="$tmp/state" "$src/claude-fcc-hud"; }
echo '{"sonnet write": [20, 10, 0.1]}' > "$cloud/.usual"   # so that this job is an unusually long one, too
[[ $(hud) == *'⚠ no progress for 13 min'* && $(hud) != *'the usual time'* && $(FCC_LANG=hu hud) == *'⚠ 13 perce nem halad'* ]] || fail "HUD: $(hud)"
FCC_CLOUD_STUCK=0 look; [[ $(stuck "$w") == 0 ]] || fail "FCC_CLOUD_STUCK=0"
[[ $(hud) == *'the usual time'* && $(hud) != *'no progress'* ]] || fail "the other mark is gone: $(hud)"
echo '{}' > "$cloud/$w/question"; now=$(date +%s); printf '{"id":"a","at":%s,"text":"q","until":%s}\n' "$now" $((now + 300)) > "$cloud/$w/question"
look; [[ $(stuck "$w") == 0 ]] || fail "a job that waits for an answer is marked"; rm "$cloud/$w/question"
quiet_for "$w" 800; look; (( $(stuck "$w") >= 800 )) || fail "no mark after the question"
soon '[[ -s $tmp/messages ]]' || fail "a silent job is not asked"; look; sleep .5
[[ ! -e $cloud/$w/restarted && $(grep -c "no sign of life" "$tmp/messages") == 1 ]] || fail "not asked once: $(cat "$tmp/messages")"
git -C "$tmp/vm" push -q origin "origin/main:refs/heads/fcc-cloud/$w"; look; [[ $(stuck "$w") == 0 ]] || fail "a commit is no sign of life"
echo "ok: marked after its time, not without a beat, an answer of GitHub or while it asks, and asked once"

# Started again: once, also when two ask, and the old session cannot answer for the new one.
beaten() { session "$1" "$2"; call "$1"; soon '[[ -n $(on_hub "'"$2"'-beat") ]]' || fail "no beat of $2"; look; }  # VM ID
briefs() { grep -c "FCC-CLOUD $1 done" "$tmp/briefs"; }
r=$(start reader read); beaten old "$r"; was=$(last "$r" session)
git -C "$tmp/old" worktree add -q --detach job origin/main
quiet_for "$r" 800; look; soon '[[ -e $cloud/$r/.ask-$was ]]'; sleep .5; [[ $(stuck "$r") != 0 && ! -e $cloud/$r/restarted ]] || fail "started again before 15 minutes"
quiet_for "$r" 400; touch -d '-400 seconds' "$cloud/$r/.ask-$was"; look; bash "$src/fcc-cloud" _restart "$r" & a=$!; bash "$src/fcc-cloud" _restart "$r" & b=$!; wait "$a" "$b"
soon 'now=$(last "$r" session); [[ -n $now && $now != "$was" ]]' || fail "not started again: $(cat "$cloud/$r/job" "$cloud/$r/restart.log")"
[[ $(grep -c -- "Stop now.*--cloud $was " "$tmp/messages") == 1 && $(grep -c '^again=' "$cloud/$r/job") == 1 && $(briefs "$r") == 2 ]] || fail "more than once: $(cat "$tmp/messages")"
again=$(last "$r" again); [[ $(on_hub "$r") == "$again" ]] || fail "its start commit is not on GitHub"
grep -q "git fetch origin $again && git worktree add -B fcc-cloud/$r" "$tmp/briefs" || fail "it does not start from that commit"
over old; call old; sleep .7; [[ -z $(on_hub "$r-beat") ]] || fail "the old session beats for the new one"
git -C "$tmp/old/job" commit -q --allow-empty -m "FCC-CLOUD $r done" -m "old answer"
! git -C "$tmp/old/job" push -q origin "HEAD:refs/heads/fcc-cloud/$r" 2> /dev/null || fail "GitHub took the late push"
git -C "$tmp/old/job" push -qf origin "HEAD:refs/heads/fcc-cloud/$r"; look
[[ ! -s $cloud/$r/state ]] || fail "the answer of the old session was taken"
bash "$src/fcc-cloud" result "$r" > "$tmp/out"; grep -q 'from its first session' "$tmp/out" || fail "result: $(cat "$tmp/out")"
beaten new "$r"; quiet_for "$r" 1300; look; sleep .7
(( $(stuck "$r") > 1200 )) && [[ $(briefs "$r") == 2 ]] || fail "a second time: $(cat "$cloud/$r/beat")"
git -C "$tmp/new" fetch -q "$repo" "$again"; git -C "$tmp/new" worktree add -q --detach job "$again"
git -C "$tmp/new/job" commit -q --allow-empty -m "FCC-CLOUD $r done" -m "new answer"; git -C "$tmp/new/job" push -qf origin "HEAD:refs/heads/fcc-cloud/$r"
look; [[ $(cat "$cloud/$r/state") == done ]] || fail "the answer of the new session was not taken"
bash "$src/fcc-cloud" result "$r" > "$tmp/out"; grep -q 'new answer' "$tmp/out" && ! grep -q 'first session' "$tmp/out" || fail "result: $(cat "$tmp/out")"
soon '[[ -z $(on_hub "$r-beat") ]]' || fail "the beat of a job that is over stays"
echo "ok: a job that reads is started again once, and the old session cannot answer for it"

# Not told to stop, switched off, a review of a loop: only the mark. An answer that comes at the last moment stays.
: > "$tmp/deaf"; d=$(start deaf read); beaten d "$d"; quiet_for "$d" 800; look; soon '[[ -e $cloud/$d/.ask-$(last "$d" session) ]]'; sleep .3; quiet_for "$d" 310; touch -d '-310 seconds' "$cloud/$d"/.ask-*; look
soon '[[ -e $cloud/$d/restarted ]]' || fail "nobody tried"; sleep 1; look
[[ $(briefs "$d") == 1 && -z $(last "$d" again) && $(stuck "$d") != 0 ]] || fail "started again beside a session that was not told"
rm "$tmp/deaf"; off=$(FCC_CLOUD_RESTART=0 start off read); review=$(FCC_CLOUD_HELPER=1 start review read)
beaten off "$off"; beaten review "$review"; quiet_for "$off" 1200; quiet_for "$review" 1200; look; sleep 1
[[ $(stuck "$off") != 0 && $(stuck "$review") != 0 && $(briefs "$off") == 1 && $(briefs "$review") == 1 ]] || fail "started again though it is off, or a review"
l=$(start late read); beaten late "$l"; git -C "$tmp/late" worktree add -q --detach job origin/main; git -C "$tmp/late/job" commit -q --allow-empty -m "FCC-CLOUD $l done" -m "just in time"
git -C "$tmp/late/job" push -q origin "HEAD:refs/heads/fcc-cloud/$l"; bash "$src/fcc-cloud" _restart "$l"
[[ $(cat "$cloud/$l/state") == done && $(briefs "$l") == 1 ]] || fail "an answer was thrown away"
echo "ok: only the mark when it cannot be told, is switched off or is a review"

bash "$src/fcc-cloud" stop "$w"; [[ -z $(on_hub "$w-beat") ]] || fail "stop leaves the beat"
for id in "$off" "$r"; do bash "$src/fcc-cloud" clean "$id"; [[ ! -e $cloud/$id && -z $(git -C "$hub" for-each-ref "refs/heads/fcc-cloud/$id*") ]] || fail "clean leaves: $(git -C "$hub" for-each-ref "refs/heads/fcc-cloud/$id*")"; done
over off; call off; sleep .7; [[ -z $(on_hub "$off-beat") ]] || fail "a beat after clean"
echo "ok: stop and clean remove the beat"

# Five sessions without a first sign in one look. Hold the pump and advance its clock by hand.
echo 30 > "$cloud/.max"
exec 7>> "$cloud/.pump2"; flock -w 10 7 || fail "the line did not empty"
sed '/^case ${1:-} in$/,$d' "$src/fcc-cloud" > "$tmp/lib.sh"
due() { bash -c '. "$1"; revivals' _ "$tmp/lib.sh"; }
batch=()
for i in 1 2 3 4 5; do batch+=("$(start "batch$i" read)"); done
look
for id in "${batch[@]}"; do quiet_for "$id" 500; done
look
for id in "${batch[@]}"; do
  [[ $(cat "$cloud/$id/state") == lost && $(cat "$cloud/$id/revive") == event && ! -e $cloud/$id/restarted ]] || fail "no event for $id"
done
[[ -z $(due) ]] || fail "no time for the account to recover"
id=${batch[0]}; was=$(last "$id" session); account=$(last "$id" account)
mkdir -p "$cloud/.plan"; echo "100 $(($(date +%s) + 3600)) 0 0" > "$cloud/.plan/$account"
for one in "${batch[@]}"; do quiet_for "$one" 1600; touch -d '-16 minutes' "$cloud/$one/revive"; done
[[ -z $(due) ]] || fail "tried while the plan was used up"
rm "$cloud/.plan/$account"
[[ $(due | wc -l) == 2 ]] || fail "not two at a time"
touch "$tmp/deaf"; bash "$src/fcc-cloud" _restart "$id"; rm "$tmp/deaf"
[[ -z $(last "$id" again) && $(last "$id" session) == "$was" && ! -e $cloud/$id/restarted ]] || fail "started beside a live session"
touch -d '-16 minutes' "$cloud/$id/revive"; bash "$src/fcc-cloud" _restart "$id"
[[ -n $(last "$id" again) && -e $cloud/$id/queued && ! -e $cloud/$id/restarted && ! -e $cloud/$id/revive ]] || fail "the event spent the restart"
echo "ok: five together wait, then go back in pairs without spending a restart"
