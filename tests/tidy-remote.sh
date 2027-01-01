#!/usr/bin/env bash
# fcc-worker tidy --apply on GitHub: batches, leases, open pull requests, the log to restore from, a killed run; the memory of the look and
# --timer. GitHub is a local repository, gh a script: no Claude, no network, no model.
set -euo pipefail
bin=$(realpath "$(dirname "$0")/../bin")
tmp=$(mktemp -d); trap 'rm -rf -- "$tmp"' EXIT
real=$(command -v git)
export HOME=$tmp FCC_HOME=$tmp/fcc FCC_BIN_DIR=$bin FCC_LANG=en FCC_GALLERY=off LC_ALL=C.UTF-8 GIT_CONFIG_GLOBAL="$tmp/gitconfig" TMPDIR=$tmp/t PATH="$tmp/bin:$PATH"
unset FCC_WORKER_DIR FCC_SESSION_ID CLAUDE_CONFIG_DIR CLAUDE_CODE_SESSION_ID CODEX_THREAD_ID TMUX TMUX_PANE
url=https://github.com/o/r.git
printf '[user]\n name = t\n email = t@t\n[init]\n defaultBranch = main\n[url "%s/o/r.git"]\n insteadOf = %s\n' "$tmp" "$url" > "$tmp/gitconfig"
root=$FCC_HOME/workers/.cloud list=$FCC_HOME/workers/.server; mkdir -p "$root" "$list" "$TMPDIR" "$tmp/bin"
printf '#!/bin/sh\necho "$*" >> "%s/gh-calls"\n[ ! -e "%s/gh-down" ] || exit 1\ncat "%s/pulls"\n' "$tmp" "$tmp" "$tmp" > "$tmp/bin/gh"
cat > "$tmp/bin/git" <<EOF
#!/bin/bash
# before-push runs once, before the push of fcc-tidy; with kill-after-push that one dies right after it
if [[ " \$* " == *" push --porcelain "* ]]; then
  echo push >> "$tmp/pushes"
  [[ ! -e $tmp/before-push ]] || { mv "$tmp/before-push" "$tmp/now"; bash "$tmp/now"; }
  "$real" "\$@"; rc=\$?
  [[ ! -e $tmp/kill-after-push ]] || { rm "$tmp/kill-after-push"; kill -9 \$PPID; }
  exit \$rc
fi
[[ " \$* " != *" apply --3way "* ]] || echo apply >> "$tmp/applies"
exec "$real" "\$@"
EOF
chmod +x "$tmp/bin/gh" "$tmp/bin/git"; echo '[]' > "$tmp/pulls"
fail() { echo "FAIL: $*; exit $rc: $(cat "$tmp/out")"; exit 1; }
tidy() { rc=0; "$bin/fcc-worker" tidy "$@" > "$tmp/out" 2>&1 || rc=$?; }
says() { grep -qE -- "$1" "$tmp/out"; }
old=$(($(date +%s) - 4 * 86400)) rc=0
git init -q --bare "$tmp/o/r.git"; repo=$tmp/repo; git init -q "$repo"; cd "$repo"
seq 1 40 > file; git add -A; git commit -qm first; git remote add origin "$url"; git push -q origin main; git remote set-head origin main
base=$(git rev-parse HEAD); git clone -q "$url" "$tmp/vm"
job() {  # NAME COMMAND-IN-A-CLONE → sets id
  echo >> "$tmp/n"; local n; n=$(wc -l < "$tmp/n"); id=$(printf '0101-0000%02d-%s-00%02d' "$n" "$1" "$n"); mkdir "$root/$id"
  printf 'name=%s\nurl=%s\nstore=%s\nbase=%s\nsession=session_x\n' "$1" "$url" "$repo/.git" "$base" > "$root/$id/job"
  printf 'name=%s\nsession=\nstate=done\n' "$1" > "$list/$id"
  echo done > "$root/$id/state"; touch -d "@$old" "$root/$id/state"
  push "$id" "$2"; git fetch -q "$url" "refs/heads/fcc-cloud/$id:refs/fcc-cloud/$id"
}
push() { ( cd "$tmp/vm"; git checkout -q --detach "$base"; eval "$2"; git add -A; git commit -q --allow-empty -m "$1"; git push -q -f origin "HEAD:refs/heads/fcc-cloud/$1" ); }   # BRANCH COMMAND
start() {  # ID: its start branch and folder, and a beat that only GitHub has
  local s; s=$(git commit-tree -m "start $1" "$(printf '100644 blob %s\t.gitignore\n' "$(echo /job/ | git hash-object -w --stdin)" | git mktree)")
  echo "start=$s" >> "$root/$1/job"; git push -q origin "$s:refs/heads/fcc-cloud/$1-start"; push "$1-beat" true
  git worktree add -q -b "fcc-cloud/$1-start" "$repo/.git/fcc-cloud/$1-start" "$s"
}
heads() { git ls-remote origin "refs/heads/fcc-cloud/$1*" | sort; }
here() { [[ -d $root/$1 && -n $(heads "$1") ]] && git rev-parse -q --verify "refs/fcc-cloud/$1" > /dev/null; }
gone() { [[ ! -e $root/$1 && ! -e $list/$1 && ! -d $repo/.git/fcc-cloud/$1-start && -z $(heads "$1") ]] && ! git for-each-ref | grep -q "$1"; }

job plain true; plain=$id; start "$id"
job moved true; moved=$id
job dirty true; dirty=$id; start "$id"; echo mine > "$repo/.git/fcc-cloud/$id-start/notes"
job committed true; committed=$id; start "$id"; git -C "$repo/.git/fcc-cloud/$id-start" commit -q --allow-empty -m mine
job nested true; nested=$id; start "$id"; mkdir "$repo/.git/fcc-cloud/$id-start/job"; echo mine > "$repo/.git/fcc-cloud/$id-start/job/work"   # ignored by git
job opened true; opened=$id
job viapull true; viapull=$id; echo "link=https://github.com/o/r/pull/12" > "$root/$id/gathered"
job tested true; tested=$id
job young true; young=$id; touch -d '2 days ago' "$root/$id/state"
job unknown 'echo x > x'; unknown=$id; sed -i "s/^base=.*/base=$(printf 'ab%.0s' {1..20})/" "$root/$id/job"   # its patch cannot be made
job clash 'sed -i s/^9$/nine/ file'; clash=$id
job merged 'echo m > m'; merged=$id
mkdir "$root/0101-000099-run-0099"; printf 'kind=test\nbase=%s\nstore=%s\n' "$(git rev-parse "refs/fcc-cloud/$tested")" "$repo/.git" > "$root/0101-000099-run-0099/job"
push 0202-000000-foreign-00ff true; push door-1 true; git push -q origin "$base:refs/heads/other" "$base:refs/heads/fcc-cloudy"
( cd "$tmp/vm"; git checkout -q main; echo m > m; sed -i s/^9$/9.0/ file; git add -A; git commit -qm "main goes on"; git push -q origin main )
git fetch -q origin
printf '[{"number":11,"headRefName":"fcc-cloud/%s","baseRefName":"main","headRefOid":"x"},{"number":12,"headRefName":"swarm/y","baseRefName":"main","headRefOid":"y"}]' "$opened" > "$tmp/pulls"

tidy; [[ $rc == 0 && $(wc -l < "$tmp/applies") == 1 ]] && says '^merged 1 · useful 0 · stale 1 · empty 9 · unknown 1$' && says 'without a record of their job: 2$' && [[ ! -e $tmp/gh-calls ]] || fail "the look"
echo -n "$clash 12" >> "$FCC_HOME"/tidy/seen-*    # a run that was killed here
tidy --all; [[ $rc == 0 && $(wc -l < "$tmp/applies") == 1 ]] && says 'fcc-cloud/0202-000000-foreign-00ff' || fail "a commit is judged twice"
( cd "$tmp/vm"; sed -i s/^9.0$/nine/ file; git commit -qam "it is there now"; git push -q origin main ); git fetch -q origin
tidy; says '^merged 2 · useful 0 · stale 0 ' || fail "an old answer for a new main"
( cd "$tmp/vm"; git revert --no-edit HEAD > /dev/null; git push -q origin main ); git fetch -q origin
tidy; says '^merged 1 · useful 0 · stale 1 ' || fail "remembered as merged, though it was taken back"
echo "ok: the look remembers by commit, and only as long as it is true"

all=$(git ls-remote origin)
touch "$tmp/gh-down"; tidy --apply; rm "$tmp/gh-down"
[[ $rc == 1 && $(git ls-remote origin) == "$all" && ! -e $tmp/pushes ]] && says "$merged.*did not say which pull requests" || fail "without an answer about pull requests"
was=$(heads "$plain")$'\n'$(heads "$merged")
cat > "$tmp/before-push" <<EOF
cd "$tmp/vm"; git checkout -q --detach $base; echo late > late; git add -A; git commit -qm late; git push -q -f origin HEAD:refs/heads/fcc-cloud/$moved
EOF
tidy --apply; [[ $rc == 1 ]] || fail "a branch that moved during the push"
gone "$plain" && gone "$merged" || fail "the finished ones"
for j in $moved $dirty $committed $nested $opened $viapull $tested $young $unknown $clash; do here "$j" && says "^left: .*$j" || fail "$j is gone or not named"; done
says "$moved.*changed meanwhile" && git cat-file -e "refs/fcc-cloud/$moved:late" || fail "the moved branch"
says "$dirty.*changes of its own" && says "$committed.*changes of its own" && says "$nested.*changes of its own" && says "$young.*not older than 3 days" || fail "why: folders and age"
says "$opened.*pull request uses it: #11" && says "$viapull.*pull request uses it: #12" && says "$tested.*running job uses it: run" && says "$unknown.*cannot be told" || fail "why: used or unknown"
[[ $(cat "$repo/.git/fcc-cloud/$dirty-start/notes" "$repo/.git/fcc-cloud/$nested-start/job/work") == $'mine\nmine' ]] || fail "a dirty folder"
says 'left: fcc-cloud/0202-000000-foreign-00ff: there is no record' && says 'left: fcc-cloud/door-1: ' && ! says 'fcc-cloudy|heads/other' || fail "branches without a job"
[[ -n $(git ls-remote origin refs/heads/other) && -n $(git ls-remote origin refs/heads/fcc-cloudy) && -n $(heads door-1) && -n $(heads 0202) ]] || fail "a branch that is no job's"
echo "ok: only what is proven finished goes, and the rest is named with the reason"

git reflog expire --expire=now --all; git gc -q --prune=now
log=$(ls "$FCC_HOME"/tidy/removed-*.log); restore=$(sed -n 's/^  all of them: //p' "$tmp/out"); [[ $restore == *"$log"* ]] || fail "no command to restore"
bash -c "$restore" 2> "$tmp/err" || { [[ $(grep -c '\[rejected' "$tmp/err") == 1 ]] && grep -q "\[rejected.*$moved" "$tmp/err"; } || fail "restoring: $(cat "$tmp/err")"
[[ $(heads "$moved") == "$(git rev-parse "refs/fcc-cloud/$moved")"* ]] || fail "restoring went over a branch that had moved on"
[[ $(heads "$plain")$'\n'$(heads "$merged") == "$was" && $(wc -l <<< "$was") == 4 ]] || fail "not as it was"
echo "ok: each branch can be brought back, also after git has cleaned up"

rm "$tmp/pushes"; for n in 1 2 3; do job "many$n" true; eval "many$n=$id"; done; start "$many3"
tidy --apply --limit 2; [[ $rc == 0 ]] && gone "$many3" && gone "$many2" && here "$moved" || fail "--limit"
[[ $(grep -c '^removed: many' "$tmp/out") == 2 && $(wc -l < "$tmp/pushes") == 2 ]] && here "$many1" && says "$many1.*at most 2" || fail "--limit 2 in one push for starts, one for jobs"
job killed true; killed=$id; was=$(heads "$killed"); touch "$tmp/kill-after-push"
tidy --apply; [[ $rc != 0 && -d $root/$killed && -z $(heads "$killed") ]] || fail "the run was not killed there"
grep -qxF "${was%%$'\t'*}:refs/heads/fcc-cloud/$killed" "$FCC_HOME"/tidy/removed-*.log && says 'bring one back' || fail "killed, and nothing is written down"
tidy --apply; gone "$killed" && gone "$many1" && [[ $rc == 0 ]] || fail "the next run ends what the killed one began"
rm "$tmp/pushes"; ids=(); for n in {1..27}; do job bulk true; ids+=("$id"); done
tidy --apply; [[ $rc == 0 && $(wc -l < "$tmp/pushes") == 2 ]] && says '^removed: 27, ' || fail "27 jobs in two pushes"
for j in "${ids[@]}"; do [[ ! -e $root/$j ]] || fail "$j is still here"; done; [[ -z $(git ls-remote origin 'refs/heads/fcc-cloud/*-bulk-*') ]] || fail "branches are left"
[[ -z $(ls -A "$TMPDIR" | grep -v '^tmp\.' ) ]] || fail "something is left in the temporary folder"
echo "ok: at most N in one run, in batches, and a killed run loses nothing"

for words in "--limit 3" "--apply --limit 0" "--apply --limit x" "--apply --limit" "--all --limit 3" "--timer --apply"; do tidy $words; [[ $rc == 2 ]] && says usage || fail "wrong use: $words"; done
tidy --timer; [[ $rc == 0 ]] && says '^Nice=19$' && says '^OnCalendar=' && says "^WorkingDirectory=$repo$" && says 'tidy --apply$' && [[ ! -e $HOME/.config ]] || fail "--timer"
if command -v systemd-analyze > /dev/null; then
  mkdir "$tmp/units"; awk -v dir="$tmp/units/" '/^# ~\/\.config/ { n = split($2, p, "/"); file = dir p[n]; next } file { print > file }' "$tmp/out"
  systemd-analyze verify --user "$tmp"/units/*.timer "$tmp"/units/*.service > "$tmp/err" 2>&1 || true
  ! grep -F "$tmp/units" "$tmp/err" || fail "systemd does not take it"
fi
FCC_LANG=hu tidy --timer; says 'semmi sem települt' || fail "Hungarian"
echo "ok: --timer prints a unit that systemd takes"
