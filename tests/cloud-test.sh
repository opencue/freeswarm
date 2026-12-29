#!/usr/bin/env bash
# fcc-worker test: one command in a cloud session, its output and exit code back. Claude is a fake that does what the brief
# says in a clone of its own, GitHub a local repository: no network, no model.
set -euo pipefail
bin=$(realpath "$(dirname "$0")/../bin") worker=$(realpath "$(dirname "$0")/../bin/fcc-worker")
tmp=$(mktemp -d)
# The script of a job works below /tmp, as it does on a real machine.
trap 'grep -ohE "/tmp/[0-9]{4}-[0-9]{6}-test-[0-9a-f]{4}" "$tmp/briefs" 2>/dev/null | sort -u | while read -r d; do rm -rf -- "$d" "$d.sh"; done; rm -rf -- "$tmp"' EXIT
export PATH="$tmp:$(getconf PATH)" HOME=$tmp FCC_WORKER_DIR="$tmp/jobs" FCC_BIN_DIR="$bin" FCC_SESSION_ID=test FAKE=$tmp
export GIT_CONFIG_GLOBAL="$tmp/gitconfig" FCC_CLAUDE_BIN="$tmp/claude" FCC_CLOUD_ANY_REMOTE=1 FCC_CLOUD_TEST_POLL=1 FCC_CLOUD_TEST_GONE=1
unset TMUX TMUX_PANE FCC_CLOUD_TESTS FCC_CLOUD_TESTS_DAY FCC_CLOUD_TEST_MODEL CODEX_THREAD_ID CLAUDE_CONFIG_DIR
printf '[user]\n name = t\n email = t@t\n[init]\n defaultBranch = main\n' > "$tmp/gitconfig"
fail() { echo "FAIL: $*"; exit 1; }
branches() { git ls-remote origin 'refs/heads/fcc-cloud/*'; }
run() { rc=0; "$worker" test "$@" > "$tmp/out" 2> "$tmp/err" || rc=$?; }

git init -q --bare "$tmp/hub.git"; git -C "$tmp/hub.git" config uploadpack.allowAnySHA1InWant true
repo=$tmp/repo; git init -q "$repo"; cd "$repo"
echo one > file; git add -A; git commit -qm first; git remote add origin "$tmp/hub.git"; git push -q origin main
cat > "$tmp/claude" <<'STUB'
#!/usr/bin/env bash
[ ! -e "$FAKE/refuse" ] || { echo "Error: not signed in"; exit 1; }
[ ! -e "$FAKE/theme" ] || { echo "Choose the text style"; sleep 15; exit 1; }
[ ! -e "$FAKE/trust" ] || { echo "trust this folder"; sleep 15; exit 1; }
[ ! -e "$FAKE/full" ] || { echo 'claudeXai/code/session_fake claude.ai/code/session_'; exit 75; }
[ ! -e "$FAKE/interrupted" ] || exit 143
[ ! -e "$FAKE/no-receipt" ] || exit 0
printf '%s\n' "$*" >> "$FAKE/briefs"; echo "${CLAUDE_CONFIG_DIR:-none}" > "$FAKE/profile"
line=$(grep -m1 '^  cp run.sh /tmp/' <<< "$*")
if [ ! -e "$FAKE/silent" ]; then
  trap '' HUP   # the end of this terminal
  vm=$(mktemp -d "$FAKE/vm.XXXX"); git clone -q --depth 1 -b "$(git branch --show-current)" "file://$FAKE/hub.git" "$vm"
  (cd "$vm" && CLAUDE_CODE_REMOTE=true setsid bash -c "$line" > "$vm.said" 2>&1 < /dev/null &)
fi
echo "View: https://claude.ai/code/session_01Fake$RANDOM?from=cli"
STUB
chmod +x "$tmp/claude"
if "$bin/codex-free-swarm" doctor > "$tmp/doctor"; then fail 'doctor accepted missing setup'; fi
grep -q onboarding "$tmp/doctor" && [[ ! -e $tmp/briefs && ! -e $HOME/.claude.json ]] || fail 'doctor side effects'
printf '{"hasCompletedOnboarding":true,"oauthAccount":{"accountUuid":"private-id"},"projects":{"%s":{"hasTrustDialogAccepted":true}}}' "$repo" > "$HOME/.claude.json"
"$bin/codex-free-swarm" doctor > "$tmp/doctor" || fail 'local preflight'
for foreign in 'https://notgithub.com/org/repo' 'https://example.org?@github.com/org/repo' 'https://example.org#@github.com/org/repo'; do
  git remote set-url origin "$foreign"
  if FCC_CLOUD_ANY_REMOTE= "$bin/codex-free-swarm" doctor > "$tmp/doctor"; then fail 'false github origin'; fi
done
for remote in git@github.com:org/repo.git ssh://git@ssh.github.com:443/org/repo.git; do
  git remote set-url origin "$remote"
  FCC_CLOUD_ANY_REMOTE= "$bin/codex-free-swarm" doctor > "$tmp/doctor" || fail 'ssh github origin'
done
git remote set-url origin "$tmp/hub.git"
if grep -q private-id "$tmp/doctor"; then fail 'doctor exposed account'; fi
rm "$HOME/.claude.json"

run -d "$repo" 'cat file; echo "it'\''s \"quoted\" $CLAUDE_CODE_REMOTE"; printf "\033[31mred\n"; git status --porcelain'
[[ $rc == 0 && $(cat "$tmp/out") == $'one\nit\'s "quoted" true\n[31mred' ]] || fail "a pass: $rc $(cat "$tmp/out" "$tmp/err")"
grep -q -- '--model haiku --cloud' "$tmp/briefs" && grep -q 'exit=0 (.* s in the cloud' "$tmp/err" &&
  [[ $(ls -A "$tmp"/vm.*/ | grep -v '^\.git$' | tr '\n' ' ') == ".claude run.sh " ]] || fail "model or note: $(cat "$tmp/err")"
[[ -z $(branches) && -z $(git for-each-ref | grep fcc-cloud) && $(git worktree list | wc -l) == 1 && -z $(ls "$FCC_WORKER_DIR/.cloud") && -z $(ls .git/fcc-cloud) ]] || fail "something was left"
run 'echo no >&2; exit 7'; [[ $rc == 7 && $(cat "$tmp/out") == no ]] || fail "its own exit code: $rc"
echo "ok: output and exit code come back, nothing is left"

echo two > file; run true; [[ $rc == 96 ]] && grep -q 'commit first' "$tmp/err" || fail "uncommitted: $rc"
git commit -qam second; run true; [[ $rc == 96 ]] && grep -q 'push first' "$tmp/err" || fail "unpushed: $rc"
git push -q origin main; echo three > file
run -s HEAD~1 'cat file'; [[ $rc == 0 && $(cat "$tmp/out") == one ]] || fail "-s: $rc $(cat "$tmp/out" "$tmp/err")"
run -s nothing true; [[ $rc == 96 ]] || fail "no such commit: $rc"
git checkout -q file; git checkout -qb side; echo four > file; git commit -qam four; old=$(git rev-parse HEAD); git commit -q --allow-empty -m five; git push -q origin side; git checkout -q main
run -s "$old" 'cat file'; [[ $rc == 0 && $(cat "$tmp/out") == four ]] || fail "an older commit of another branch: $rc $(cat "$tmp/err")"
run; [[ $rc == 96 ]] || fail "no command: $rc"
run -t; [[ $rc == 96 ]] && grep -q '^fcc-cloud: usage' "$tmp/err" || fail "no value: $rc"
run --help; [[ $rc == 96 ]] && grep -q '^fcc-cloud: usage' "$tmp/err" || fail "help is no command: $rc"
git checkout -q file
echo "ok: only commits that are on GitHub"

touch "$tmp/refuse"; run true; [[ $rc == 96 ]] && grep -q 'not signed in' "$tmp/err" || fail "refused: $rc"; rm "$tmp/refuse"
touch "$tmp/theme"; run true; [[ $rc == 96 ]] && grep -q onboarding "$tmp/err" || fail "theme: $rc"; rm "$tmp/theme"
touch "$tmp/trust"; run true; [[ $rc == 96 ]] && grep -q 'original repository' "$tmp/err" || fail "trust: $rc"; rm "$tmp/trust"
touch "$tmp/full"; run true; [[ $rc == 75 ]] || fail "no memory for the start: $rc"; rm "$tmp/full"
book=$(ls "$FCC_WORKER_DIR"/.cloud/.tests-20*); mv "$book" "$tmp/book"; mkdir "$book"; run --day; [[ $rc == 96 && ! -s $tmp/out ]] || fail "a count that cannot be read: $rc $(cat "$tmp/out")"
run true; rmdir "$book"; mv "$tmp/book" "$book"
[[ $rc == 96 ]] && grep -q 'cannot count' "$tmp/err" || fail "the day's count cannot be read: $rc $(cat "$tmp/err")"
before=$SECONDS; run -t 2 'echo begun; sleep 60'; [[ $rc == 96 && $(cat "$tmp/out") == begun*"stopped after 2 s"* ]] && ! grep -q 'exit=' "$tmp/err" && (( SECONDS - before < 40 )) || fail "over its time: $rc $(cat "$tmp/out")"
run 'head -c 5000100 /dev/zero | tr "\0" x; echo'; [[ $rc == 0 && $(head -n 1 "$tmp/out") == "[fcc-cloud] the first 101 bytes of the output are left out" ]] || fail "a long output: $rc $(head -c 200 "$tmp/out")"
run 'exit 124'; [[ $rc == 124 ]] || fail "a 124 of its own: $rc"
touch "$tmp/silent"; FCC_CLOUD_TEST_WAIT=2 run true; [[ $rc == 96 ]] && grep -q 'no answer from' "$tmp/err" || fail "silence: $rc"
[[ -z $(branches) && -z $(ls "$FCC_WORKER_DIR/.cloud") ]] || fail "a test without a result left something"
"$worker" test true > "$tmp/out" 2> "$tmp/err" & pid=$!
for _ in $(seq 50); do id=$(ls "$FCC_WORKER_DIR/.cloud" 2>/dev/null | head -n 1); [[ -n $id && -n $(branches) ]] && grep -q '^session=' "$FCC_WORKER_DIR/.cloud/$id/job" && break; sleep .2; done
bash "$bin/fcc-cloud" clean "$id" || fail "clean"; rc=0; wait "$pid" || rc=$?; [[ $rc == 96 && -z $(branches) ]] || fail "cleaned by somebody else: $rc $(cat "$tmp/err")"
# An answer that the script did not write, or that contradicts itself, counts for nothing.
sha=$(git rev-parse HEAD) good="done:exit=0"$'\n'"head=$(git rev-parse HEAD)" n=0
log=$(printf '100644 blob %s\tlog\n' "$(echo said | git hash-object -w --stdin)" | git mktree)
for told in "done:all tests passed" "failed:exit=0"$'\n'"head=$sha" "failed:exit=256"$'\n'"head=$sha" "done:exit=0"$'\n'"head=${sha//[0-9]/0}" "$good" "$good" "$good" "$good"; do
  "$worker" test true > "$tmp/out" 2> "$tmp/err" & pid=$! n=$((n + 1))
  for _ in $(seq 50); do id=$(ls "$FCC_WORKER_DIR/.cloud" 2>/dev/null | head -n 1); [[ -n $id && -n $(branches) ]] && grep -q '^session=' "$FCC_WORKER_DIR/.cloud/$id/job" && break; sleep .2; done
  git fetch -q origin "fcc-cloud/$id"; by=$(git rev-parse FETCH_HEAD) tree=$log
  [[ $n != 5 ]] || tree=$by^{tree}   # the fifth brings no output, the sixth never began, the seventh says something else, the eighth is right
  [[ $n == 6 ]] || by=$(git commit-tree -p "$by" -m "FCC-CLOUD $id $([[ $n == 7 ]] && echo prepared || echo started)" "$log")
  git push -q origin "$(git commit-tree -p "$by" -m "FCC-CLOUD $id ${told%%:*}" -m "${told#*:}" "$tree"):refs/heads/fcc-cloud/$id"
  rc=0; wait "$pid" || rc=$?; [[ $rc == $([[ $n == 8 ]] && echo 0 || echo 96) ]] || fail "answer $n: $told: $rc $(cat "$tmp/out" "$tmp/err")"
done
rm "$tmp/silent"
echo "ok: no result is never a pass"

"$worker" test "touch $tmp/began; until [ -e $tmp/go-on ]; do sleep .2; done; touch $tmp/ended" > /dev/null 2> "$tmp/began.err" & pid=$!
for _ in $(seq 100); do [[ ! -e $tmp/began ]] || break; sleep .2; done; [[ -e $tmp/began ]] || fail "it did not begin"
FCC_CLOUD_TESTS=1 run true; [[ $rc == 75 ]] && grep -q 'no place now: 1 tests' "$tmp/err" || fail "no place: $rc"
used=$(cat "$FCC_WORKER_DIR"/.cloud/.tests-20* | wc -l); starts=$(grep -c -- '--cloud' "$tmp/briefs")
FCC_CLOUD_TESTS_DAY=$used run true; [[ $rc == 75 && $(grep -c -- '--cloud' "$tmp/briefs") == "$starts" ]] && grep -q "no more tests today: all $used" "$tmp/err" || fail "the end of the day: $rc $(cat "$tmp/err")"
run --day; [[ $rc == 0 && $(cat "$tmp/out") == "$used of 1000 tests started today" ]] || fail "the day: $rc $(cat "$tmp/out" "$tmp/err")"
run --day "0$used"; [[ $rc == 0 && $(cat "$tmp/out") == "$used of $used tests started today" ]] || fail "a new limit: $rc $(cat "$tmp/out" "$tmp/err")"
run true; [[ $rc == 75 ]] && grep -q "all $used are used up" "$tmp/err" || fail "the kept limit: $rc $(cat "$tmp/err")"
FCC_CLOUD_TESTS_DAY=many run true; [[ $rc == 75 ]] || fail "a wrong variable lifts the kept limit: $rc $(cat "$tmp/err")"
run --day many; [[ $rc == 96 ]] || fail "no number: $rc"
echo many > "$FCC_WORKER_DIR/.cloud/.day"; run --day; [[ $(cat "$tmp/out") == "$used of 1000 tests started today" ]] || fail "an unreadable limit: $(cat "$tmp/out")"
FCC_CLOUD_TESTS=2 FCC_CLOUD_TESTS_DAY=$((used + 1)) run 'echo beside'; [[ $rc == 0 ]] || fail "a second place: $rc"
id=$(basename "$(ls -d "$FCC_WORKER_DIR"/.cloud/*-test-*)")
for _ in $(seq 100); do ! grep -q 'has begun there$' "$tmp/began.err" || break; sleep .2; done
grep -q 'has begun there$' "$tmp/began.err" || fail "nobody was told that it began"
kill "$pid"; wait "$pid" 2>/dev/null || true
for _ in $(seq 50); do [[ -n $(ls "$FCC_WORKER_DIR/.cloud") ]] || break; sleep .2; done
[[ -z $(branches) && -z $(ls "$FCC_WORKER_DIR/.cloud") ]] || fail "a stopped test left something"
for _ in $(seq 50); do ! grep -qs 'stopped: nobody waits' "/tmp/$id/end" || break; sleep .2; done
grep -q 'stopped: nobody waits' "/tmp/$id/end" || fail "it goes on in the cloud"
touch "$tmp/go-on"; sleep 1; [[ ! -e $tmp/ended && -z $(branches) ]] || fail "the session brought the branch back, or the command went on"
echo "ok: places, and a stopped test"

# Its branch is deleted by somebody: nothing can come any more, so the caller does not wait until its time is over.
for word in 'has begun there' 'runs in https'; do   # also before anything was heard from it
  : > "$tmp/gone.err"; "$worker" test 'sleep 60' > /dev/null 2> "$tmp/gone.err" & pid=$!
  for _ in $(seq 150); do ! grep -q "$word" "$tmp/gone.err" || break; sleep .2; done
  grep -q "$word" "$tmp/gone.err" && [[ -n $(branches) ]] || fail "it did not start: $(cat "$tmp/gone.err")"
  before=$SECONDS; git push -q origin ":$(branches | cut -f2)"; rc=0; wait "$pid" || rc=$?
  [[ $rc == 96 ]] && (( SECONDS - before < 20 )) || fail "a branch that is gone: $rc after $((SECONDS - before)) s"
  touch "$tmp/silent"
done; rm "$tmp/silent"
echo "ok: a deleted branch ends the test"

# A profile that does not know the repository: another one of the same account starts it, never one of another account.
profile() { mkdir -p "$tmp/p/$1/claude"; echo x > "$tmp/p/$1/claude/.credentials.json"
  printf '{"oauthAccount": {"accountUuid": "%s", "organizationUuid": "o"}, "projects": {"%s": {"hasTrustDialogAccepted": %s}}}' "$2" "$3" "$4" > "$tmp/p/$1/claude/.claude.json"; }
export FCC_CLAUDE_PROFILES="$tmp/p/*/claude"
profile a other "$repo" true; profile b me "$repo" false; profile c me "$tmp" true; profile now me "$repo" false
CLAUDE_CONFIG_DIR=$tmp/p/now/claude run true; [[ $rc == 0 && $(cat "$tmp/profile") == "$tmp/p/now/claude" ]] && ! grep -q 'does not know' "$tmp/err" || fail "nobody said yes: $(cat "$tmp/profile")"
profile d me "$repo" true
CLAUDE_CONFIG_DIR=$tmp/p/now/claude run true; [[ $rc == 0 && $(cat "$tmp/profile") == "$tmp/p/d/claude" ]] && grep -q 'does not know' "$tmp/err" || fail "the same account: $(cat "$tmp/profile" "$tmp/err")"
profile b me "$repo" true
CLAUDE_CONFIG_DIR=$tmp/p/b/claude run true; [[ $rc == 0 && $(cat "$tmp/profile") == "$tmp/p/b/claude" ]] || fail "its own yes: $(cat "$tmp/profile")"
run true; [[ $rc == 0 && $(cat "$tmp/profile") == none ]] || fail "no profile: $(cat "$tmp/profile")"
echo "ok: the profile that knows the repository"

# Codex names no account: the one with which authmux opened Claude Code last, if possible in a session that still runs.
account() { mkdir -p "$tmp/.claude-accounts/$1" "$tmp/.claude-accounts-sessions/$1/$3"; echo x > "$tmp/.claude-accounts/$1/.credentials.json"
  printf '{"oauthAccount": {"accountUuid": "%s", "organizationUuid": "o"}}' "$2" > "$tmp/.claude-accounts/$1/.claude.json"; }
sleep 100 & running=$!; ( : ) & over=$!; wait "$over"
at() { date -u -d "$1" +%Y%m%dT%H%M%S000Z; }
account one other "$(at '1 minute')-$running"; account two me "$(at '2 minutes')-$over"
account two me "$(at '3 hours ago')-$running"   # its number belongs to another program by now
run true; [[ $rc == 0 && $(cat "$tmp/profile") == "$tmp/p/a/claude" ]] && grep -q 'on the account one,' "$tmp/err" || fail "a running session first: $(cat "$tmp/profile" "$tmp/err")"
account two me "$(at '3 minutes')-$running"
run true; [[ $rc == 0 && $(cat "$tmp/profile") == "$tmp/p/b/claude" ]] && grep -q 'on the account two,' "$tmp/err" || fail "the last one opened: $(cat "$tmp/profile" "$tmp/err")"
CLAUDE_CONFIG_DIR=$tmp/p/a/claude run true; [[ $(cat "$tmp/profile") == "$tmp/p/a/claude" ]] || fail "a Claude session keeps its own account: $(cat "$tmp/profile")"
kill "$running"; rm -rf "$tmp/.claude-accounts" "$tmp/.claude-accounts-sessions"
echo "ok: the account with which authmux opened Claude Code"

soon() { for _ in $(seq 50); do ! eval "$1" || return 0; sleep .2; done; return 1; }   # it is cleaned beside the next test
# The caller was killed without a chance to clean up: the next test does it.
soon '[[ -z $(ls "$FCC_WORKER_DIR/.cloud") ]]' || fail "a record stays"
touch "$tmp/silent"; "$worker" test true > /dev/null 2>&1 & pid=$!
for _ in $(seq 50); do ! grep -qs '^session=' "$FCC_WORKER_DIR"/.cloud/*/job || break; sleep .2; done; kill -9 "$pid"; wait "$pid" 2>/dev/null || true
rm "$tmp/silent"; FCC_CLOUD_TESTS=1 run 'echo free'; [[ $rc == 0 ]] && soon '[[ -z $(branches)$(ls "$FCC_WORKER_DIR/.cloud") ]]' || fail "a dead caller holds its place: $rc $(cat "$tmp/err")"
git clone -q "$tmp/hub.git" "$tmp/gone"; touch "$tmp/silent"; "$worker" test -d "$tmp/gone" true > /dev/null 2>&1 & pid=$!
for _ in $(seq 50); do ! grep -qs '^session=' "$FCC_WORKER_DIR"/.cloud/*/job || break; sleep .2; done; kill -9 "$pid"; wait "$pid" 2>/dev/null || true
sed -i "s/^caller=.*/caller=$$/" "$FCC_WORKER_DIR"/.cloud/*/job   # its number belongs to another program now
rm "$tmp/silent"; rm -rf "$tmp/gone"; FCC_CLOUD_TESTS=1 run 'echo free'; [[ $rc == 0 ]] && soon '[[ -z $(branches)$(ls "$FCC_WORKER_DIR/.cloud") ]]' || fail "a clone that is gone: $rc $(branches) $(cat "$tmp/err")"
# Killed during the start: its branch may still arrive, so its record stays for a while, without a place.
early=$FCC_WORKER_DIR/.cloud/0101-000000-test-0001; mkdir -p "$early"
printf 'kind=test\ncaller=1\nsince=0\nurl=%s\nstore=%s\nstarted=%s\n' "$tmp/hub.git" "$tmp/gone" "$(date +%s)" > "$early/job"
FCC_CLOUD_TESTS=1 run 'echo free'; [[ $rc == 0 ]] && ! bash "$bin/fcc-cloud" clean "${early##*/}" 2> /dev/null && ! bash "$bin/fcc-cloud" fetch "${early##*/}" 2> /dev/null &&
  [[ -d $early ]] || fail "a record of a start is gone too early, or holds a place: $rc"
echo "started=1" >> "$early/job"; FCC_CLOUD_TESTS=1 run 'echo free'; [[ $rc == 0 ]] && soon '[[ ! -d $early ]]' || fail "an old start stays: $rc"
echo "ok: a dead caller holds no place"

touch "$tmp/full"; run --detach true
[[ $rc == 75 && ! -s $tmp/out && -z $(branches) ]] || fail 'detached rejection left a job'
rm "$tmp/full"
touch "$tmp/refuse"; run --detach true; rm "$tmp/refuse"
[[ $rc == 96 && -z $(branches) ]] && grep -q 'not signed in' "$tmp/err" || fail 'detached login refusal retained'
touch "$tmp/silent"
rc=0
"$worker" test --detach true 2>"$tmp/broken" | head -c0 || rc=${PIPESTATUS[0]}
[[ $rc == 96 ]] && grep -q 'receipt not delivered; inspect' "$tmp/broken" || fail 'lost receipt on closed pipe'
lost=$(sed -n 's/.*receipt not delivered; inspect \([^ ]*\) before.*/\1/p' "$tmp/broken")
bash "$bin/fcc-cloud" clean "$lost" || fail 'cannot recover lost receipt'
run --detach -s "$(git rev-parse HEAD)" 'echo detached'
read -r mode id head url < "$tmp/out"
[[ $rc == 0 && $mode == detached && $head == "$(git rev-parse HEAD)" && $url == https://claude.ai/code/session_* ]] || fail 'missing handoff receipt'
FCC_CLOUD_TESTS=1 run true; [[ $rc == 75 ]] || fail 'detached job lost its slot'
bash "$bin/fcc-cloud" status | grep -q "^$id[[:space:]]running" || fail 'detached job lost its branch'
expired=$FCC_WORKER_DIR/.cloud/$id
sed -i "s/^started=.*/started=$(($(date +%s) - 3600))/" "$expired/job"
echo 0 > "$expired/.polled"
rm "$tmp/silent"
for pair in '0 done' '7 failed'; do
  read -r code expected <<< "$pair"
  FCC_CLOUD_TESTS=1 run --detach "exit $code"
  [[ $rc == 0 ]] || fail "expired detached session holds its slot: $rc"
  read -r mode id head url < "$tmp/out"
  soon 'bash "$bin/fcc-cloud" status | grep -q "^$id[[:space:]]$expected"' || fail "missing detached result: $expected"
  [[ -f $FCC_WORKER_DIR/.cloud/$id/state ]] || fail 'detached result not retained'
  bash "$bin/fcc-cloud" clean "$id" || fail 'explicit detached cleanup'
done
echo "ok: detached sessions outlive the caller and still count toward capacity"
[[ -f $expired/job ]] || fail 'expired receipt lost before retention ended'
[[ $(cat "$expired/.polled") == 0 ]] || fail 'expired session was polled again'
sed -i 's/^started=.*/started=1/' "$expired/job"
run true
soon '[[ ! -d $expired ]]' || fail 'old detached receipt never cleaned'
touch "$tmp/no-receipt"; run --detach true; rm "$tmp/no-receipt"
[[ $rc == 96 && ! -s $tmp/out && -n $(branches) ]] || fail 'missing receipt discarded a possible launch'
lost=$(sed -n 's/.*launch uncertain; inspect \([^ ]*\) before.*/\1/p' "$tmp/err")
FCC_CLOUD_TESTS=1 run true; [[ $rc == 75 ]] || fail 'missing receipt lost its slot'
bash "$bin/fcc-cloud" clean "$lost" || fail 'cannot recover unconfirmed job'
touch "$tmp/interrupted"; run --detach true; rm "$tmp/interrupted"
[[ $rc == 96 && ! -s $tmp/out && -n $(branches) ]] || fail 'uncertain launch was forgotten'
FCC_CLOUD_TESTS=1 run true; [[ $rc == 75 ]] || fail 'uncertain launch lost its slot'
