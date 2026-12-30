#!/usr/bin/env bash
# AFTER: in a swarm file: cloud write jobs that wait for others and start from their changes, and the plan that is shown
# before. Claude is a fake and GitHub a local repository: no network, no model.
set -euo pipefail
src=$(realpath "$(dirname "$0")/../bin")
tmp=$(mktemp -d)
cp -r "$src" "$tmp/bin"; src=$tmp/bin   # so that only the loops of this test are found and ended
trap 'rm -f "$tmp/jobs/.cloud"/*/queued; sleep .3; rm -rf -- "$tmp"' EXIT
export FCC_GALLERY=off; unset FCC_GALLERY_DIR FCC_HOME FCC_LOOP_ID
export PATH="$tmp:$(getconf PATH)" HOME=$tmp FCC_WORKER_DIR="$tmp/jobs" FCC_BIN_DIR="$src" FCC_SESSION_ID=test FCC_SERVER_POLL=0 FCC_LANG=en
export GIT_CONFIG_GLOBAL="$tmp/gitconfig" FCC_CLAUDE_BIN="$tmp/claude" FCC_CLOUD_ANY_REMOTE=1 FCC_CLOUD_PUMP=1 FAKE=$tmp
unset CLAUDE_CONFIG_DIR TMUX TMUX_PANE FCC_CLOUD_MODEL FCC_CLOUD_MAX FCC_CLOUD_LEAN FCC_CLOUD_STEPS FCC_CLOUD_ROUNDS CODEX_THREAD_ID
printf '[user]\n name = t\n email = t@t\n[init]\n defaultBranch = main\n' > "$tmp/gitconfig"
cloud=$tmp/jobs/.cloud; mkdir -p "$cloud"; echo 9 > "$cloud/.max"
fail() { echo "FAIL: $*"; tail -n 20 "$tmp/err" "$tmp/out" 2>/dev/null || true; exit 1; }
soon() { for _ in $(seq 100); do ! eval "$1" || return 0; sleep .2; done; return 1; }

# A session starts from the commit its brief names; it says so in brief.NAME, and works only when `work` is called.
cat > "$tmp/claude" <<'STUB'
#!/usr/bin/env bash
[[ $1 != -p ]] || { echo '{"ok": true}'; exit; }
[[ ! -e $FAKE/refuse ]] || { echo "Error: not signed in"; exit 1; }
id=$(grep -oE 'worktree add -B fcc-cloud/[^ ]+' <<< "$*" | head -n 1); id=${id##*/}
printf '%s\n' "$*" > "$FAKE/brief.$id"
echo "View: https://claude.ai/code/session_01Fake$RANDOM?from=cli"
STUB
chmod +x "$tmp/claude"
start_of() { grep -oE 'job [0-9a-f]{40} && cd job' "$tmp/brief.$1" | cut -d' ' -f2; }
work() {  # ID STATE COMMAND: what a session does in its clone, from the commit it was given
  local vm; vm=$(mktemp -d "$tmp/vm.XXXX")
  ( git clone -q "$tmp/o/r.git" "$vm" && cd "$vm" && git checkout -qB "fcc-cloud/$1" "$(start_of "$1")" && eval "$3" && git add -A
    git commit -q --allow-empty -m work; git commit -q --allow-empty -m "FCC-CLOUD $1 $2" -m "report of $1"; git push -q origin "HEAD:refs/heads/fcc-cloud/$1" ) || fail "work $1"
}
worker=$src/fcc-worker
mkdir "$tmp/o"; git init -q --bare "$tmp/o/r.git"; repo=$tmp/repo; git init -q "$repo"; cd "$repo"
seq 1 9 > file; git add -A; git commit -qm first; git remote add origin "$tmp/o/r.git"; git push -q origin main; base=$(git rev-parse HEAD)
git -C "$tmp/o/r.git" symbolic-ref HEAD refs/heads/main
git init -q "$tmp/two"; ( cd "$tmp/two"; echo x > x; git add -A; git commit -qm x; git init -q --bare "$tmp/o/two.git"; git remote add origin "$tmp/o/two.git"; git push -q origin main )
printf '{"hasCompletedOnboarding":true,"oauthAccount":{"accountUuid":"a"},"projects":{"%s":{"hasTrustDialogAccepted":true},"%s":{"hasTrustDialogAccepted":true}}}' "$repo" "$tmp/two" > "$tmp/.claude.json"
brief() { printf '%b\n' "$2" > "$tmp/$1.md"; printf 'cloud | %s | %s | write | @%s\n' "$1" "$repo" "$tmp/$1.md"; }  # NAME TASK → its row
swarm() { rc=0; "$worker" swarm -f "$tmp/tasks" "$@" > "$tmp/out" 2> "$tmp/err" || rc=$?; }
id() { grep -oE "[0-9]{4}-[0-9]{6}-$1-[0-9a-f]{4}" "$tmp/out" | tail -n 1; }
began() { [[ -n $(sed -n 's/^session=//p' "$cloud/$1/job" | tail -n 1) ]]; }
state() { cat "$cloud/$1/state" 2>/dev/null || true; }
records() { ls "$cloud" "$tmp/jobs/.server" 2>/dev/null | grep -c '^[0-9]' || true; }
ask() { bash "$src/fcc-cloud" status > /dev/null; }   # with an empty line nobody else looks
refresh() { "$worker" _server_refresh; }
look() { "$worker" status > "$tmp/status"; }
before=$(git status --porcelain; git rev-parse HEAD; git for-each-ref refs/heads; git ls-files -s)

# Whatever is wrong with AFTER is said with its line, and nothing starts.
refused() {  # LINE WORDS
  swarm; [[ $rc == 2 ]] && grep -qE "line $1: AFTER.*$2" "$tmp/err" && [[ $(records) == 0 ]] || fail "not refused: $2 ($rc)"
}
{ brief a x; brief b 'AFTER: nobody\ny'; } > "$tmp/tasks"; refused 2 'no row of this file: nobody'
{ brief a x; brief a x; brief b 'AFTER: a\ny'; } > "$tmp/tasks"; refused 3 'several rows \(lines 1, 2\)'
{ brief a 'AFTER: a\nx'; } > "$tmp/tasks"; refused 1 'the row itself'
{ brief a 'AFTER: c\nx'; brief b 'AFTER: a\ny'; brief c 'AFTER: b\nz'; } > "$tmp/tasks"; refused '[123]' 'circle: . after . after . after .'
{ printf 'cloud | r | %s | read | q\n' "$repo"; brief b 'AFTER: r\ny'; } > "$tmp/tasks"; refused 2 'r only reads \(line 1\)'
{ brief a x; printf 'cloud | r | %s | read | AFTER: a look\n' "$repo"; } > "$tmp/tasks"; refused 2 'only for a cloud row that writes'
{ printf 'free | f | %s | write | x\n' "$repo"; brief b 'AFTER: f\ny'; } > "$tmp/tasks"; refused 2 'f does not run in the cloud'
{ brief a x; printf 'free | f | %s | write | AFTER: a do\n' "$repo"; } > "$tmp/tasks"; refused 2 'only for a cloud row that writes'
{ printf 'cloud | t | %s | write | x\n' "$tmp/two"; brief b 'AFTER: t\ny'; } > "$tmp/tasks"; refused 2 'another repository'
{ brief a x; brief b 'AFTER: a,\ny'; } > "$tmp/tasks"; refused 2 'without a name'
{ brief a x; brief b 'AFTER: a b\ny'; } > "$tmp/tasks"; refused 2 'no row of this file: a b'
{ brief a x; brief b 'AFTER: \033[31mz\ny'; } > "$tmp/tasks"; refused 2 'no row'; ! grep -q $'\033' "$tmp/err" || fail "a control character in the reason"
inline() { printf 'cloud | %s | %s | write | %s\n' "$1" "$repo" "$2"; }
{ brief a x; inline b 'OWNS: b.txt AFTER: a do it'; } > "$tmp/tasks"; refused 2 'must be the first word'
{ brief a x; brief c x; inline b 'AFTER: a AFTER: c do it'; } > "$tmp/tasks"; refused 3 'must be the first word'
{ brief a x; inline b 'AFTER: a do it'; } > "$tmp/tasks"; swarm --plan; [[ $rc == 0 ]] && grep -qx 'plan: waits: b after a' "$tmp/err" || fail "AFTER in an inline row ($rc)"
echo "ok: a wrong AFTER starts nothing"

# The same file twice: only when one comes after the other, also through others.
{ brief a 'OWNS: ./file'; brief b 'AFTER: a\nOWNS: b.txt'; brief c 'AFTER: b\nOWNS: ./file'; } > "$tmp/tasks"; swarm --plan; [[ $rc == 0 ]] || fail "an overlap in a row ($rc)"
grep -qx 'plan: starts at once: a' "$tmp/err" && grep -qx 'plan: waits: b after a' "$tmp/err" && grep -qx 'plan: waits: c after b' "$tmp/err" &&
  grep -qx 'plan: c owns file' "$tmp/err" && grep -q 'nothing was started' "$tmp/err" && [[ ! -s $tmp/out ]] || fail "the plan"
{ brief a 'OWNS: ./file'; brief b 'AFTER: a\nOWNS: ./file'; brief c 'AFTER: a\nOWNS: ./file'; } > "$tmp/tasks"; swarm --plan
[[ $rc == 2 ]] && grep -q 'line 2 and line 3 both own' "$tmp/out" || fail "an overlap of two that run together ($rc)"
{ brief a 'OWNS: ./file'; brief b y; } > "$tmp/tasks"; swarm --plan
[[ $rc == 0 && $(grep -c '^warning' "$tmp/err") == 1 ]] && grep -q '^warning: line 2 (b) writes without OWNS' "$tmp/err" || fail "no single warning"
brief b y > "$tmp/tasks"; swarm --plan; ! grep -q '^warning' "$tmp/err" || fail "a warning for a row alone"
printf 'cloud | r | %s | read | q\n' "$repo" > "$tmp/tasks"; swarm --plan; [[ $rc == 0 ]] || fail "--plan of a read row"
[[ $(records) == 0 && ! -e $tmp/jobs/.server/.asked ]] && ! ls "$tmp" | grep -q '^brief\.' && [[ -z $(git ls-remote origin 'refs/heads/fcc-cloud/*') ]] || fail "--plan started something"
echo "ok: overlap only in order, and --plan starts nothing"

# A chain of three (named backwards in the file) and a second one after the first. One place: who waits does not hold up d.
echo 1 > "$cloud/.max"
{ brief c 'AFTER: b\nOWNS: ./file\nTASK-C'; brief b 'AFTER: a\nOWNS: ./file'; brief a 'OWNS: ./file'; brief b2 'AFTER: a\nOWNS: b2.txt'; brief d 'OWNS: d.txt'; } > "$tmp/tasks"
swarm; [[ $rc == 0 ]] || fail "the start ($rc)"; a=$(id a) b=$(id b) c=$(id c) b2=$(id b2) d=$(id d)
began "$a" || fail "a did not start"; [[ $(start_of "$a") == "$base" ]] || fail "the start of a"
refresh; look; grep -q "^$b .*queued.*(waiting for: a)" "$tmp/status" && grep -q "^$c .*queued.*(waiting for: b)" "$tmp/status" && grep -q "^$d .*queued.*(0 before it)" "$tmp/status" || fail "status: $(cat "$tmp/status")"
echo '{"session_id":"test"}' | NO_COLOR=1 COLUMNS=200 python3 "$src/claude-fcc-hud" > "$tmp/hud" 2>&1 || true
grep -q 'queued, waiting for a' "$tmp/hud" || fail "the HUD: $(cat "$tmp/hud")"
rc=0; "$worker" loop "$b" > "$tmp/out" 2>&1 < /dev/null || rc=$?; [[ $rc == 2 ]] && grep -q 'waits for a' "$tmp/out" || fail "a loop on one that waits ($rc)"
rc=0; "$worker" fix "$b" <<< x > "$tmp/out" 2>&1 || rc=$?; [[ $rc == 2 ]] && grep -q 'is queued' "$tmp/out" || fail "a fix of one that waits ($rc)"
# The window is gone, and with it the loop of the line. More than twelve hours pass: that time does not count.
pkill -f "$src/fcc-cloud _pump" || true; sed -i "s/^started=.*/started=1000/" "$cloud/$b/job" "$cloud/$c/job" "$cloud/$b2/job"
bash "$src/fcc-cloud" status > /dev/null; [[ -z $(state "$b") ]] || fail "the time of waiting counts"
# From here on the line works by itself.
work "$a" done 'sed -i s/^2$/two/ file; mkdir fcc-shots; echo p > fcc-shots/p.png'
soon 'began "$b"' || fail "b did not start by itself"
[[ -z $(state "$c") && ! -e $tmp/brief.$c ]] || fail "c did not wait for b"
sb=$(start_of "$b"); [[ $(git show "$sb:file" | sed -n 2p) == two && $(git rev-parse "$sb^") == "$base" ]] && ! git cat-file -e "$sb:fcc-shots" 2>/dev/null || fail "the base of b"
grep -qF "git diff $sb" "$tmp/brief.$b" || fail "the brief of b"
work "$b" done 'sed -i s/^two$/TWO/ file; echo b > new-b'
# Whoever has the only place does its work, until all are done.
left=("$c" "$b2" "$d")
for _ in $(seq 100); do
  for n in "${!left[@]}"; do
    x=${left[$n]}; [[ -e $tmp/brief.$x ]] && began "$x" || continue
    if [[ $x == "$c" ]]; then work "$x" done 'sed -i s/^3$/three/ file'; else work "$x" done "echo x > $(cut -d- -f3 <<< "$x").txt"; fi
    unset "left[$n]"
  done
  (( ${#left[@]} )) || break; sleep .2
done
soon 'ask; [[ $(state "$c")$(state "$b2")$(state "$d") == donedonedone ]]' || fail "not all are done: ${left[*]:-}"
sc=$(start_of "$c"); [[ $(git show "$sc:file" | sed -n 2,3p) == $'TWO\n3' && $(git show "$sc:new-b") == b && $(git rev-list --count "$base..$sc") == 2 ]] || fail "the base of c: $(git log --format='%h %s' "$base..$sc"; git show "$sc:file" | head -n 3)"
[[ $(git show "$(start_of "$b2"):file" | sed -n 2p) == two ]] || fail "the base of b2"
grep -q TASK-C "$tmp/brief.$c" || fail "the task of c"
"$worker" result "$c" > "$tmp/out"; grep -q "report of $c" "$tmp/out" && ! grep -q TWO <(grep '^[+]' "$cloud/$c/patch") && [[ $(grep -c '^diff' "$cloud/$c/patch") == 1 ]] || fail "the patch of c holds more than its own"
"$worker" gather "$c" "$b" "$a" "$b2" "$d" --no-pr -b swarm/all > "$tmp/out" 2>&1 || fail "gather"
[[ $(git log --format=%s "main..swarm/all" | sort | tr '\n' ' ') == 'a b b2 c d ' && $(git log --format=%s main..swarm/all | grep -x '[abc]' | tr -d '\n') == cba ]] || fail "the order of gather"
[[ $(git show swarm/all:file | sed -n 2,3p) == $'TWO\nthree' && $(git show swarm/all:new-b) == b ]] || fail "what was gathered"
git branch -qD swarm/all
echo "ok: a chain with the right bases, with one place and without a window, and gather of it"

# A fix goes on from the job's own base, and the findings do not make it wait again.
touch "$tmp/none"; rm -f "$tmp/brief.$c"; "$worker" fix "$c" --again <<< 'FINDING-1' > "$tmp/out" 2>&1 || fail "fix of c"
soon '[[ -e $tmp/brief.$c ]]' || fail "the fix did not start"
grep -qF "git diff $sc" "$tmp/brief.$c" && grep -q FINDING-1 "$tmp/brief.$c" || fail "the base of a fix"
soon 'began "$c"'; work "$c" done 'echo more > more'; soon 'ask; [[ $(state "$c") == done ]]' || fail "the end of the fix"
"$worker" result "$c" > "$tmp/out"; [[ $(grep '^diff' "$cloud/$c/patch" | wc -l) == 2 ]] || fail "the patch after a fix"
echo "ok: a fix keeps the base"

# Two that were done come together in one; the start of the chain is cleaned meanwhile.
echo 9 > "$cloud/.max"
{ brief a x; brief b 'AFTER: a\ny'; brief e x; brief c 'AFTER: b, e\nz'; } > "$tmp/tasks"; swarm; a=$(id a) b=$(id b) c=$(id c) e=$(id e)
work "$a" done 'echo a > new-a'; soon 'began "$b"' || fail "b"; "$worker" result "$a" > /dev/null; bash "$src/fcc-cloud" clean "$a" || fail "clean"
work "$b" done 'echo b > new-b'; work "$e" done 'echo e > new-e'; soon 'began "$c"' || fail "c after two"
s=$(start_of "$c"); [[ $(git show "$s:new-a" "$s:new-b" "$s:new-e") == $'a\nb\ne' ]] || fail "the base after two"
work "$c" done true; echo "ok: two before one"

# A predecessor that fails: those behind it fail too, with the reason. After its fix they can be sent into the line again.
{ brief a x; brief b 'AFTER: a\ny'; brief c 'AFTER: b\nz'; } > "$tmp/tasks"; swarm; a=$(id a) b=$(id b) c=$(id c)
work "$a" failed true; soon '[[ $(state "$c") == failed ]]' || fail "c does not fail"
[[ $(state "$b") == failed && ! -e $tmp/brief.$b ]] || fail "b"
refresh; "$worker" result "$b" > "$tmp/out" 2>&1 || true; grep -q "^not started: a ($a), which it waited for, is failed" "$tmp/out" || fail "the reason"
rm "$tmp/brief.$a"; "$worker" fix "$a" <<< 'do it' > "$tmp/out" 2>&1 || fail "fix of a"
"$worker" fix "$b" <<< 'FINDING-2' > "$tmp/out" 2>&1 || fail "b again"
soon 'began "$a"' && [[ -z $(state "$b") ]] || fail "b does not wait"
rm -rf "$tmp"/vm.*; soon '[[ -e $tmp/brief.$a ]]'; work "$a" done 'echo a2 > new-a'; soon 'began "$b"' || fail "b after the fix of a"
[[ $(git show "$(start_of "$b"):new-a") == a2 ]] && grep -q FINDING-2 "$tmp/brief.$b" || fail "the base after the fix of a"
work "$b" done true
echo "ok: a predecessor that fails, and its fix"

# The same job recorded twice, before and after its repair: its present commit counts, and the newest known one while it is at work again.
again() { rm "$tmp/brief.$a"; "$worker" fix "$a" <<< 'do it' > "$tmp/out" 2>&1 && soon '[[ -e $tmp/brief.$a ]] && began "$a"' || fail "fix of a"; }
{ brief a x; brief b 'AFTER: a\ny'; brief g x; brief h x; brief c 'AFTER: a, g\nz'; brief d 'AFTER: b, c\nz'; brief e 'AFTER: b, c, h\nz'; brief f 'AFTER: c, b, h\nz'; } > "$tmp/tasks"
swarm; a=$(id a) b=$(id b) c=$(id c) d=$(id d) e=$(id e) f=$(id f) g=$(id g) h=$(id h)
work "$a" done 'echo OLD > new-a'; soon 'began "$b"' || fail "b before the repair of a"
again; work "$a" done 'echo NEW > new-a'; soon 'ask; [[ $(state "$a") == done ]]'; work "$g" done true; soon 'began "$c"' || fail "c after the repair of a"
again; work "$a" done 'echo NEWEST > new-a'; soon 'ask; [[ $(state "$a") == done ]]'; work "$b" done 'echo b > new-b'; work "$c" done true; soon 'began "$d"' || fail "d after the repair of a"
again; work "$h" done true; soon 'began "$e" && began "$f"' || fail "e and f while a is at work"
got=$(for n in "$b" "$c" "$d" "$e" "$f"; do git show "$(start_of "$n"):new-a"; done | tr '\n' ' ')
[[ $got == 'OLD NEW NEWEST NEW NEW ' ]] || fail "the versions of a that b, c, d, e and f start from: $got"
for n in "$a" "$d" "$e" "$f"; do work "$n" done true; done
echo "ok: the repaired version of an indirect predecessor"

# Changes that do not fit together, a stop, and a predecessor that was stopped.
{ brief a x; brief b x; brief c 'AFTER: a, b\nz'; } > "$tmp/tasks"; swarm; a=$(id a) b=$(id b) c=$(id c)
work "$a" done 'sed -i s/^5$/A/ file'; work "$b" done 'sed -i s/^5$/B/ file'
soon '[[ $(state "$c") == failed ]]' || fail "a conflict"; refresh; "$worker" result "$c" > "$tmp/out" 2>&1 || true; grep -q "not started: the changes of b ($b) do not apply" "$tmp/out" || fail "the reason of a conflict"
{ brief a x; brief b 'AFTER: a\ny'; brief c 'AFTER: b\nz'; } > "$tmp/tasks"; swarm; a=$(id a) b=$(id b) c=$(id c)
"$worker" stop "$b" > "$tmp/out" 2>&1 || fail "stop of one that waits"; [[ $(state "$b") == stopped ]] || fail "not stopped"
soon '[[ $(state "$c") == failed ]]' || fail "after a stopped one"
"$worker" fix "$b" <<< again > "$tmp/out" 2>&1 || fail "fix after a stop"; work "$a" done true; soon 'began "$b"' || fail "b after its stop"; work "$b" done true
[[ -z $(find "$cloud" -name brief.new) ]] || fail "a half brief"
echo "ok: a conflict and a stop"

# GitHub refuses the start commit: nothing of it is kept, and after some tries the job fails with the reason.
cat > "$tmp/o/r.git/hooks/update" <<'HOOK'
#!/usr/bin/env bash
[[ $1 == refs/heads/fcc-cloud/*-b-???? ]] || exit 0
[[ ! -e $FAKE/deny ]] || { echo "not today, see https://me:SECRET@x.test/why" >&2; exit 1; }
[[ ! -e $FAKE/hold ]] || { touch "$FAKE/held"; for _ in $(seq 100); do [[ -e $FAKE/hold ]] || break; sleep .2; done; }
HOOK
chmod +x "$tmp/o/r.git/hooks/update"; touch "$tmp/deny"
{ brief a x; brief b 'AFTER: a\ny'; } > "$tmp/tasks"; swarm; a=$(id a) b=$(id b)
work "$a" done 'echo a3 > new-a'; soon '[[ -s $cloud/$b/tries ]]' || fail "no try"
[[ -z $(state "$b") ]] && ! grep -q '^took=' "$cloud/$b/job" && ! git rev-parse -q --verify "refs/fcc-cloud/$b" > /dev/null || fail "a refused start commit is kept"
# Its predecessor is done, but the base it will get is not there yet.
rc=0; "$worker" loop "$b" > "$tmp/out" 2>&1 < /dev/null || rc=$?; [[ $rc == 2 ]] && grep -q 'waits for a and has not started yet' "$tmp/out" || fail "a loop before the base is known ($rc)"
soon '[[ $(state "$b") == failed ]]' || soon '[[ $(state "$b") == failed ]]' || fail "a push that keeps failing"
refresh; "$worker" result "$b" > "$tmp/out" 2>&1 || true
grep -q '^not started: GitHub did not take its start commit: .*(tried 20 times)' "$tmp/out" && ! grep -q SECRET "$tmp/out" "$cloud/$b/job" || fail "the reason of a refused push"
rm "$tmp/deny"; "$worker" fix "$b" <<< again > "$tmp/out" 2>&1 && soon 'began "$b"' || fail "b after the refusal"
work "$b" done 'echo b3 > new-b'; soon 'ask; [[ $(state "$b") == done ]]' || fail "the end of b"
"$worker" result "$b" > /dev/null; [[ $(grep -c '^diff' "$cloud/$b/patch") == 1 ]] || fail "the patch of b"
echo "ok: a start commit that GitHub refuses"

# A follower without its predecessor: one warning here and in the pull request, none when that one is gathered already.
printf '#!/bin/sh\necho https://github.com/o/r/pull/1\n' > "$tmp/gh"; chmod +x "$tmp/gh"
"$worker" gather "$b" -b swarm/alone > "$tmp/out" 2>&1 || fail "gather of b alone"
[[ $(grep -c '^warning' "$tmp/out") == 1 ]] && grep -q "^warning: built on work .*: b builds on a ($a)" "$tmp/out" && grep -q "b.* builds on .a. (.$a.)" "$cloud/$b/pr-body.md" || fail "no warning of gather"
"$worker" gather "$a" --no-pr -b swarm/first > "$tmp/out" 2>&1 && "$worker" gather "$b" --no-pr -b swarm/second > "$tmp/out" 2>&1 && ! grep -q '^warning' "$tmp/out" || fail "a warning for nothing"
git branch -qD swarm/alone swarm/first swarm/second
echo "ok: gather names a predecessor that is missing"

# Other jobs that start meanwhile bring no try forward: only the time does.
touch "$tmp/deny"; { brief a x; brief b 'AFTER: a\ny'; brief d x; brief e x; brief f x; } > "$tmp/tasks"; echo 1 > "$cloud/.max"; swarm; a=$(id a) b=$(id b) d=$(id d) e=$(id e) f=$(id f)
pkill -f "$src/fcc-cloud _pump" || true; work "$a" done true; echo 9 > "$cloud/.max"; FCC_CLOUD_PUMP=30 ask
soon 'began "$d" && began "$e" && began "$f"' || fail "the others do not start"; sleep 1
[[ $(cat "$cloud/$b/tries") == 1 ]] || fail "$(cat "$cloud/$b/tries") tries at once"
pkill -f "$src/fcc-cloud _pump" || true; rm "$tmp/deny"; ask; soon 'began "$b"' || fail "b after the others"
for n in "$b" "$d" "$e" "$f"; do work "$n" done true; done
echo "ok: the tries go by the clock"

# A record that cannot be written is no success: it is tried again, with a count.
printf '#!/usr/bin/env bash\n[[ ! -e $FAKE/full || ${*: -1} != */brief ]] || exit 1\nPATH=%q exec mv "$@"\n' "$(getconf PATH)" > "$tmp/mv"; chmod +x "$tmp/mv"
touch "$tmp/full"; { brief a x; brief b 'AFTER: a\ny'; } > "$tmp/tasks"; swarm; a=$(id a) b=$(id b); work "$a" done true
soon '[[ -s $cloud/$b/tries ]]' || fail "a record that cannot be written counts as success"
[[ -z $(state "$b") ]] && ! grep -q '^took=' "$cloud/$b/job" || fail "half a record"
rm "$tmp/full"; soon 'began "$b"' && [[ ! -e $cloud/$b/tries ]] || fail "b after the full disk"; work "$b" done true; rm "$tmp/mv"
echo "ok: a record that cannot be written"

# The same when only git refuses its ref, also with a pause that is no whole number.
printf '#!/usr/bin/env bash\nPATH=%q\n[[ ! -e $FAKE/noref || " $* " != *" update-ref refs/fcc-cloud/"*-b-* ]] || exit 1\nexec git "$@"\n' "$(getconf PATH)" > "$tmp/git"; chmod +x "$tmp/git"
touch "$tmp/noref"; { brief a x; brief b 'AFTER: a\ny'; } > "$tmp/tasks"; swarm; a=$(id a) b=$(id b); pkill -f "$src/fcc-cloud _pump" || true
work "$a" done true; FCC_CLOUD_PUMP=0.5 ask; soon '[[ -s $cloud/$b/tries ]]' || fail "a ref that cannot be written counts as success, or a pause of 0.5 stops the line"
[[ -z $(state "$b") ]] && ! grep -q '^took=' "$cloud/$b/job" && ! began "$b" || fail "it started without its ref"
pkill -f "$src/fcc-cloud _pump" || true; rm "$tmp/noref" "$tmp/git"; ask; soon 'began "$b"' && [[ ! -e $cloud/$b/tries ]] && git rev-parse -q --verify "refs/fcc-cloud/$b" > /dev/null || fail "b after the refused ref"; work "$b" done true
echo "ok: a ref that cannot be written"

# An address in git's own reason is shown without its password, also one that holds a slash.
printf '#!/usr/bin/env bash\nPATH=%q\n[[ " $* " != *" push "* ]] || { echo "fatal: no access to '"'https://me:ONESECRET@x.test/r' or 'https://me:T/WOSECRET@y.test/r'"'" >&2; exit 1; }\nexec git "$@"\n' "$(getconf PATH)" > "$tmp/git.new"; chmod +x "$tmp/git.new"
{ brief a x; brief b 'AFTER: a\ny'; } > "$tmp/tasks"; swarm; a=$(id a) b=$(id b); pkill -f "$src/fcc-cloud _pump" || true
work "$a" done true; echo 19 > "$cloud/$b/tries"; mv "$tmp/git.new" "$tmp/git"; ask; soon '[[ $(state "$b") == failed ]]' || fail "a push that git refuses"; rm "$tmp/git"
grep -qF "no access to 'https://x.test/r' or 'https://y.test/r' (tried 20 times)" "$cloud/$b/job" || fail "the address in the reason: $(grep ^reason= "$cloud/$b/job")"
echo "ok: no password in a reason"

# Stopped while its start commit is on the way: what the others did is not shown as its work.
touch "$tmp/hold"; { brief a x; brief b 'AFTER: a\ny'; } > "$tmp/tasks"; swarm; a=$(id a) b=$(id b)
work "$a" done 'echo a4 > new-a'; soon '[[ -e $tmp/held ]]' || fail "nothing was sent"
"$worker" stop "$b" > "$tmp/out" 2>&1 || fail "stop while it is sent"
rc=0; bash "$src/fcc-cloud" clean "$b" > "$tmp/out" 2>&1 || rc=$?; [[ $rc == 1 && -f $cloud/$b/job ]] && grep -q 'on its way' "$tmp/out" || fail "cleaned while its start commit is on the way ($rc)"
rm "$tmp/hold"
soon '[[ -n $(git ls-remote origin "refs/heads/fcc-cloud/$b") ]]' || fail "the push was not over"
sleep 1; [[ $(state "$b") == stopped ]] && ! grep -q '^took=' "$cloud/$b/job" || fail "a stopped one goes on"
"$worker" result "$b" > "$tmp/out" 2>&1 || true
grep -q 'no answer came back' "$tmp/out" && [[ ! -s $cloud/$b/patch ]] && ! git rev-parse -q --verify "refs/fcc-cloud/$b" > /dev/null || fail "the work of a is shown as that of b"
bash "$src/fcc-cloud" clean "$b" && [[ ! -e $cloud/$b && -z $(git ls-remote origin "refs/heads/fcc-cloud/$b") ]] || fail "clean after the push"
rm "$tmp/o/r.git/hooks/update"
echo "ok: a stop while the start commit is on the way"

# In the line: two hours of waiting for others are no two hours in the line, and one that only reads goes before.
echo 1 > "$cloud/.max"
{ brief x x; brief d y; brief z 'AFTER: x\ny'; printf 'cloud | r | %s | read | q\n' "$repo"; } > "$tmp/tasks"; swarm; x=$(id x) d=$(id d) z=$(id z) r=$(id r)
began "$x" || fail "x"; printf 'took=%s:%s\nqueued_at=%s\n' "$x" "$base" "$(date +%s)" >> "$cloud/$z/job"   # as if it could start since now
sed -i 's/^since=.*/since=1000/' "$tmp/jobs/.server/$z"; refresh; look
grep -q "^$r .*(0 before it)" "$tmp/status" && grep -q "^$d .*(1 before it)" "$tmp/status" && grep -q "^$z .*(2 before it)" "$tmp/status" || fail "the order of the line: $(cat "$tmp/status")"
sed -i '/^took=/d' "$cloud/$z/job"; refresh; look; grep -q "^$z .*(waiting for: x)" "$tmp/status" || fail "z does not wait"
sed -i 's/^queued_at=.*/queued_at=1000/' "$cloud/$z/job"   # and one that waits is never chosen, however old
work "$x" failed true; soon 'began "$r"' && ! began "$d" || fail "the one that reads was not first"
work "$r" done true; soon 'began "$d"' || fail "d"; work "$d" done true; soon '[[ $(state "$z") == failed ]]' || fail "z"
echo 9 > "$cloud/.max"; echo "ok: the order of the line"

# A plan only looks, also when it is refused: the line stands still and nobody is asked.
echo 1 > "$cloud/.max"; { brief x x; brief y 'OWNS: y.txt'; } > "$tmp/tasks"; swarm; x=$(id x) y=$(id y); soon 'began "$x"' || fail "x before the plan"
pkill -f "$src/fcc-cloud _pump" || true; work "$x" done true
brief n 'OWNS: y.txt' > "$tmp/tasks"; touch -d @1000 "$tmp/jobs/.server/.asked"; swarm --plan --strict-owns
[[ $rc == 2 ]] && grep -q "queued worker y " "$tmp/err" || fail "a plan with an overlap ($rc)"
sleep 2; [[ $(stat -c %Y "$tmp/jobs/.server/.asked") == 1000 && -e $cloud/$y/queued ]] && ! began "$y" || fail "--plan started a job that waited"
ask; soon 'began "$y"' || fail "y"; work "$y" done true; echo 9 > "$cloud/.max"
echo "ok: a refused plan starts nothing"

# A predecessor whose session did not start: what waits for it is not sent off.
{ brief a x; brief b 'AFTER: a\ny'; } > "$tmp/tasks"; touch "$tmp/refuse"; swarm; rm "$tmp/refuse"
[[ $rc != 0 && -z $(id b) ]] && grep -q 'b FAILED-TO-START (a, which it waits for' "$tmp/err" || fail "a refused predecessor ($rc)"
# A record from before this version, and a swarm without AFTER: as ever.
brief old x > "$tmp/tasks"; swarm; o=$(id old); [[ $rc == 0 ]] && ! grep -qE '^(after|took|reason)=' "$cloud/$o/job" || fail "a plain record"
work "$o" done 'echo o > new-o'; refresh; "$worker" result "$o" > "$tmp/out"; grep -q "report of $o" "$tmp/out" && grep -q new-o "$cloud/$o/patch" || fail "a plain job"
[[ $before == "$(git status --porcelain; git rev-parse HEAD; git for-each-ref refs/heads | grep -v refs/heads/fcc-cloud/; git ls-files -s)" ]] || fail "the repository of the user was touched"
soon '! pgrep -f "$src/fcc-cloud _pump" > /dev/null' || fail "the loop of the line does not end"
echo "ok: nothing else changes"
