#!/usr/bin/env bash
# fcc-worker tidy: what became of old cloud jobs, and what goes. GitHub is a local repository: no Claude, no network, no model.
set -euo pipefail
bin=$(realpath "$(dirname "$0")/../bin")
tmp=$(mktemp -d); trap 'rm -rf -- "$tmp"' EXIT
export HOME=$tmp FCC_WORKER_DIR="$tmp/jobs" FCC_BIN_DIR=$bin FCC_LANG=en FCC_GALLERY=off FCC_SESSION_ID=me LC_ALL=C.UTF-8
export GIT_CONFIG_GLOBAL="$tmp/gitconfig" FCC_CLAUDE_BIN="$tmp/claude" TMPDIR=$tmp/t PATH="$tmp:$PATH"
unset FCC_HOME CLAUDE_CONFIG_DIR CLAUDE_CODE_SESSION_ID CODEX_THREAD_ID TMUX TMUX_PANE
printf '[user]\n name = t\n email = t@t\n[init]\n defaultBranch = main\n' > "$tmp/gitconfig"
printf '#!/bin/sh\ntouch "%s/called"\nexit 1\n' "$tmp" | tee "$tmp/claude" > "$tmp/gh"; chmod +x "$tmp/claude" "$tmp/gh"
root=$tmp/jobs/.cloud list=$tmp/jobs/.server beats=$tmp/jobs/.windows; mkdir -p "$root" "$list" "$beats" "$TMPDIR"
fail() { echo "FAIL: $*; exit $rc: $(cat "$tmp/out")"; exit 1; }
tidy() { rc=0; "$bin/fcc-worker" tidy "$@" > "$tmp/out" 2>&1 || rc=$?; }
says() { grep -qE -- "$1" "$tmp/out"; }
beat() { touch -d "$2 seconds ago" "$beats/$(printf %s "$1" | sha256sum | cut -c1-32)"; }   # WINDOW AGE
old=$(($(date +%s) - 3 * 86400)) rc=0
export GIT_AUTHOR_DATE="@$((old - 100)) +0000" GIT_COMMITTER_DATE="@$((old - 100)) +0000"
git init -q --bare "$tmp/o/r.git"; repo=$tmp/repo; git init -q "$repo"; cd "$repo"
seq 1 40 > file; echo keep > other; git add -A; git commit -qm first; git remote add origin "$tmp/o/r.git"; git push -q origin main
base=$(git rev-parse HEAD); git clone -q "$tmp/o/r.git" "$tmp/vm"
job() {  # NAME SESSION STATE COMMAND-IN-A-CLONE → sets id
  echo >> "$tmp/n"; local n; n=$(wc -l < "$tmp/n"); id=$(printf '0101-0000%02d-%s-00%02d' "$n" "$1" "$n"); mkdir "$root/$id"
  printf 'name=%s\nurl=%s\nstore=%s\nbase=%s\naccess=write\nstarted=%s\ntime=60\nsession=session_x\n' "$1" "$tmp/o/r.git" "$repo/.git" "$base" "$old" > "$root/$id/job"
  printf 'script=%s\nname=%s\nsession=%s\nstate=%s\n' "$bin/fcc-cloud" "$1" "$2" "$3" > "$list/$id"
  echo "$3" > "$root/$id/state"; touch -d "@$old" "$root/$id/state"
  [[ -n $4 ]] || return 0
  ( cd "$tmp/vm"; git checkout -q --detach "$base"; eval "$4"; git add -A; git commit -q --allow-empty -m "FCC-CLOUD $id $3"
    git push -q origin "HEAD:refs/heads/fcc-cloud/$id"; git push -q "$repo" "HEAD:refs/fcc-cloud/$id" )
}
start() {  # ID: its start branch and folder, as fcc-cloud makes them
  local s; s=$(git commit-tree -m start "$(printf '100644 blob %s\t.gitignore\n' "$(echo /job/ | git hash-object -w --stdin)" | git mktree)")
  echo "start=$s" >> "$root/$1/job"; git push -q origin "$s:refs/heads/fcc-cloud/$1-start"
  git worktree add -q -b "fcc-cloud/$1-start" "$repo/.git/fcc-cloud/$1-start" "$s"
}
gathered() { printf 'branch=swarm/x\nlink=%s\nnext=\n' "$2" > "$root/$1/gathered"; touch -d "@$((old + 100))" "$root/$1/gathered"; }   # ID LINK
land() {  # MESSAGE COMMAND: one commit on main of origin, a day after the jobs
  ( cd "$tmp/vm"; git checkout -q main; eval "$2"; git add -A
    GIT_COMMITTER_DATE="@$((old + 86400)) +0000" git commit -q --allow-empty -m "$1"; git push -q origin main )
}
is() { says "^  [a-z-]+ \($1\) .*" && [[ $(awk -v id="($1)" '/^[a-z]+: /{ g = $1 } index($0, id) { print g }' "$tmp/out") == "$2:" ]] || fail "$1 is not $2"; }   # ID GROUP
here() { [[ -d $root/$1 && -f $list/$1 ]] && git rev-parse -q --verify "refs/fcc-cloud/$1" > /dev/null && [[ -n $(git ls-remote origin "refs/heads/fcc-cloud/$1") ]]; }
gone() { [[ ! -e $root/$1 && ! -e $list/$1 && ! -d $repo/.git/fcc-cloud/$1-start && -z $(git ls-remote origin "refs/heads/fcc-cloud/$1*") ]] && ! git for-each-ref | grep -q "$1"; }
state() { git --no-optional-locks status --porcelain; git for-each-ref; git worktree list; git count-objects -v; ls -A "$TMPDIR"; git ls-remote origin
  # By time too, but for git's objects: git renews the time of one that it finds again.
  find "$repo" "$tmp/jobs" -path "$repo/.git/objects" -prune -o -printf '%p %m %s %T@\n' | sort; find "$repo" "$tmp/jobs" -type f -exec sha256sum {} + | sort; }

beat open 5; beat closed 601
job squash closed done 'sed -i s/^2$/two/ file; echo s > new-s'; squash=$id
job later "" done 'sed -i s/^5$/five/ file'; later=$id           # merged, then main changed the same line
job edited me done 'sed -i s/^8$/eight/ file'; edited=$id; gathered "$id" https://github.com/o/r/pull/7
job line closed done 'sed -i s/^11$/eleven/ file'; line=$id; gathered "$id" ""
job useful closed done 'sed -i s/^14$/fourteen/ file; echo u > new-u'; useful=$id; start "$id"
job stale closed failed 'sed -i s/^17$/seventeen/ file'; stale=$id
job back closed done 'sed -i s/^20$/twenty/ file'; back=$id; gathered "$id" https://github.com/o/r/pull/8
job refixed closed done 'sed -i s/^23$/twenty-three/ file'; refixed=$id; gathered "$id" https://github.com/o/r/pull/9; touch "$root/$id/gathered"   # gathered again, after that merge
job part closed done 'sed -i s/^26$/twenty-six/ file; echo p > new-p'; part=$id; gathered "$id" https://github.com/o/r/pull/9
job empty "" done true; empty=$id; start "$id"
job unseen "" stopped ""; unseen=$id
job never "" failed ""; sed -i /^session=/d "$root/$id/job"; never=$id
job isopen open done true; isopen=$id; start "$id"
job unsure codex done true; unsure=$id
job lost "" lost true; lost=$id
job young "" done true; young=$id; touch "$root/$id/state"
job before "" done true; before=$id
job waits "" "" true; waits=$id; rm "$root/$id/state"; touch "$root/$id/queued"; echo "after=$useful $before" >> "$root/$id/job"
job dirty "" done true; dirty=$id; start "$id"; echo mine > "$repo/.git/fcc-cloud/$id-start/notes"
job looped "" done true; looped=$id
job pushed "" stopped true; pushed=$id
job listed "" done true; listed=$id; sed -i s/^state=.*/state=running/ "$list/$id"
job else "" done true; else=$id; sed -i "s|^store=.*|store=$tmp/else/.git|" "$root/$id/job"
job atest "" done true; atest=$id; echo kind=test >> "$root/$id/job"
land "squash (#5)" 'sed -i s/^2$/two/ file; echo s > new-s'
land $'swarm later (#6)\n\n* later\n\nJob: '"$later" 'sed -i s/^5$/five/ file'
land "main goes on" 'sed -i s/^five$/5.0/ file'
land "swarm edited (#7)" 'sed -i s/^8$/Eight./ file'
land "line"$'\n\n'"Job: $line" 'sed -i s/^11$/Eleven./ file'
land "main goes its way" 'sed -i s/^17$/17.0/ file'
land "back (#8)" 'sed -i s/^20$/Twenty./ file'
land $'Revert "back (#8)"\n\nThis reverts commit '"$(git -C "$tmp/vm" rev-parse main)." 'sed -i s/^Twenty.$/20.0/ file'
land "others (#9)" 'sed -i "s/^23$/23.0/; s/^26$/26.0/" file'
git fetch -q origin; echo dirty >> other; echo staged > staged; git add staged

state > "$tmp/before"; tidy --all; [[ $rc == 0 ]] || fail "tidy --all"
for j in $squash $later $edited $line; do is "$j" merged; done
for j in $stale $back $refixed $part; do is "$j" stale; done
is "$useful" useful; is "$unseen" unknown
for j in $empty $never $isopen $unsure $lost $young $before $dirty $looped $pushed $listed; do is "$j" empty; done
! says "$waits|$else|$atest" || fail "a job that waits, of another repository, or a test"
says "^  useful \($useful\)  3d  2 file" && says '^merged 4 · useful 1 · stale 4 · empty 11 · unknown 1$' && says 'no longer needed: 4$' || fail "the line and the counts"
tidy; [[ $rc == 0 ]] && says "$useful" && says "$stale" && says "$unseen" && ! says "$squash|$empty" && says '^merged 4 ' || fail "without --all"
state > "$tmp/after"; diff "$tmp/before" "$tmp/after" > "$tmp/out" || fail "the plain call changed something"
FCC_LANG=hu tidy; says 'nincs benne' || fail "Hungarian"
for words in --apply\ --all --no x; do tidy $words; [[ $rc == 2 ]] && says usage || fail "wrong use: $words"; done
[[ $("$bin/fcc-worker" help) == *"tidy ["* ]] || fail "not in the help"
echo "ok: each job in its group, and nothing is changed"

tidy > /dev/null; git update-ref refs/fcc-cloud/keep "$base"; exec 9>> "$root/.gather.lock"; flock 9
tidy --apply; [[ $rc == 0 ]] && says "left: squash .*a gather is at work" && here "$squash" || fail "while a gather is at work"
exec 9>&-
exec 8>> "$root/$looped/.loop"; flock 8
( cd "$tmp/vm"; git checkout -q --detach "$base"; echo late > late; git add -A; git commit -qm late; git push -q -f origin "HEAD:refs/heads/fcc-cloud/$pushed" )
work=$(git status --porcelain; git rev-parse HEAD; git diff; git diff --cached)
tidy --apply; [[ $rc == 1 ]] || fail "--apply: one could not be removed"
for j in $squash $later $edited $line $empty; do gone "$j" && says "^removed: .*$j" || fail "$j is still here"; done
[[ ! -e $root/$never ]] && says "^removed: never" || fail "never started"
for j in $stale $back $refixed $part $isopen $unsure $lost $young $before $dirty $looped $listed $useful; do here "$j" && says "^left: .*$j" || fail "$j is gone or not named"; done
[[ -d $root/$unseen && -d $root/$waits && -d $root/$else && -d $root/$atest ]] || fail "one that was not meant"
says "$isopen.*a window that is open" && says "$unsure.*nobody can tell" && says "$lost.*still be at work" && says "$young.*not older" || fail "why: windows and age"
says "$before.*waited for by: waits" && says "$dirty.*changes of its own" && says "$looped.*a loop" && says "$listed.*still shows it" || fail "why: at work"
here "$pushed" && says "$pushed.*has changed meanwhile" && git cat-file -e "refs/fcc-cloud/$pushed:late" || fail "work that was pushed later"
[[ ! -d $repo/.git/fcc-cloud/$useful-start && -z $(git ls-remote origin "refs/heads/fcc-cloud/$useful-start") ]] || fail "a start folder nobody needs"
[[ -d $repo/.git/fcc-cloud/$isopen-start && $(cat "$repo/.git/fcc-cloud/$dirty-start/notes") == mine ]] || fail "a start folder that had to stay"
[[ $(git status --porcelain; git rev-parse HEAD; git diff; git diff --cached) == "$work" ]] || fail "the working tree changed"
echo "ok: --apply removes the merged and the empty ones, and says why the others stay"

exec 8>&-; tidy; is "$pushed" useful
tidy --apply; [[ $rc == 0 ]] && gone "$looped" && here "$pushed" || fail "the loop is over"
echo done > "$root/$waits/state"; touch -d "@$old" "$root/$waits/state"; rm "$root/$waits/queued"
tidy --apply; [[ $rc == 0 ]] && gone "$waits" && gone "$before" && here "$useful" || fail "nobody waits any more"
[[ -z $(ls -A "$TMPDIR") && ! -e $tmp/called ]] || fail "something is left in the temporary folder, or claude or gh was called"
cd "$tmp"; tidy; [[ $rc == 2 ]] || fail "outside a repository"
git init -q "$tmp/new"; cd "$tmp/new"; tidy; [[ $rc == 1 ]] && says 'not here: origin/main' || fail "without origin/main"
echo "ok: what is left goes when its reason does"
