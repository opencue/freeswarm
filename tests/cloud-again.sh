#!/usr/bin/env bash
# A start that broke on the way to GitHub or to Claude is made again by itself, a real no is not; and a login that cannot be renewed is
# told when it is the last one of its account. Claude is a fake, GitHub a local repository, the clock stands still: no network, no model.
set -euo pipefail
src=$(realpath "$(dirname "$0")/../bin")
tmp=$(mktemp -d)
cp -r "$src" "$tmp/bin"; src=$tmp/bin   # so that only the loops of this test are found and ended
trap 'rm -f "$tmp/jobs/.cloud"/*/queued; pkill -f "$src/fcc-cloud _pump" || true; sleep .3; rm -rf -- "$tmp"' EXIT
export FCC_GALLERY=off; unset FCC_GALLERY_DIR FCC_HOME FCC_LOOP_ID FCC_HUD_ALL FCC_CLOUD_STUCK FCC_CLOUD_BEGIN FCC_CLOUD_STARTS FCC_CLOUD_END FCC_CLOUD_RESTART FCC_CLOUD_REUSE FCC_CLOUD_CREW FCC_CLOUD_HELPER FCC_CLOUD_ACCOUNT FCC_CLAUDE_PROFILES FCC_CLOUD_START CLAUDE_PROJECT_DIR
real_git=$(command -v git) real_date=$(command -v date) real_sleep=$(command -v sleep)
export PATH="$tmp:$(getconf PATH)" HOME=$tmp FCC_WORKER_DIR="$tmp/jobs" FCC_BIN_DIR="$src" FCC_SESSION_ID=test FCC_SERVER_POLL=0 FCC_LANG=en
export GIT_CONFIG_GLOBAL="$tmp/gitconfig" FCC_CLAUDE_BIN="$tmp/claude" FCC_CLOUD_ANY_REMOTE=1 FCC_CLOUD_PUMP=1 FCC_CLOUD_CREW=1 FAKE=$tmp
unset CLAUDE_CONFIG_DIR TMUX TMUX_PANE FCC_CLOUD_SESSIONS FCC_CLOUD_MODEL FCC_CLOUD_MAX FCC_CLOUD_LEAN FCC_CLOUD_STEPS FCC_CLOUD_ROUNDS CODEX_THREAD_ID
printf '[user]\n name = t\n email = t@t\n[init]\n defaultBranch = main\n' > "$tmp/gitconfig"
cloud=$tmp/jobs/.cloud; mkdir -p "$cloud"; echo 30 > "$cloud/.max"
fail() { echo "FAIL: $*"; exit 1; }
soon() { for _ in $(seq 100); do ! eval "$1" || return 0; sleep .1; done; return 1; }

# The push of a start branch breaks as long as $FAKE/push_says is there, with the code in $FAKE/push_code; claude fails as long as $FAKE/claude_says is there.
cat > "$tmp/git" <<STUB
#!/usr/bin/env bash
[[ ! -e $tmp/push_says || " \$* " != *" push "* || " \$* " != *" +"*"-start "* ]] || { cat "$tmp/push_says" >&2; exit "\$(cat "$tmp/push_code" 2> /dev/null || echo 128)"; }
exec "$real_git" "\$@"
STUB
cat > "$tmp/flock" <<STUB
#!/usr/bin/env bash
[[ ! -e $tmp/locked || " \$* " != *" -E 124 "*" worktree add "* ]] || exit 124
exec "$(command -v flock)" "\$@"
STUB
cat > "$tmp/date" <<STUB
#!/usr/bin/env bash
[[ "\$*" != +%s || ! -s $tmp/clock ]] || exec cat "$tmp/clock"
exec "$real_date" "\$@"
STUB
cat > "$tmp/sleep" <<STUB
#!/usr/bin/env bash
[[ "\$*" != 1 ]] || echo x >> "$tmp/naps"
exec "$real_sleep" "\$@"
STUB
cat > "$tmp/claude" <<'STUB'
#!/usr/bin/env bash
echo x >> "$FAKE/starts"
[[ ! -e $FAKE/hangs ]] || exec sleep 20
[[ ! -e $FAKE/claude_silent ]] || exit 1
[[ ! -e $FAKE/claude_says ]] || { cat "$FAKE/claude_says"; exit 1; }
echo "View: https://claude.ai/code/session_01Fake$RANDOM$RANDOM?from=cli"
STUB
chmod +x "$tmp/git" "$tmp/flock" "$tmp/date" "$tmp/sleep" "$tmp/claude"
# Later than the real time, which `fcc-worker status` goes by.
now=$(($("$real_date" +%s) + 100000))
clock() { now=$((now + $1)); echo "$now" > "$tmp/clock"; }
clock 0

hub=$tmp/hub.git; git init -q --bare "$hub"; repo=$tmp/repo; git init -q "$repo"; cd "$repo"
echo one > file; git add -A; git commit -qm first; git remote add origin "$hub"; git push -q origin main
printf '{"hasCompletedOnboarding":true,"oauthAccount":{"accountUuid":"a"},"projects":{"%s":{"hasTrustDialogAccepted":true}}}' "$repo" > "$tmp/.claude.json"

last() { sed -n "s/^$2=//p" "$cloud/$1/job" | tail -n 1; }
state() { cat "$cloud/$1/state" 2> /dev/null || echo open; }
starts() { cat "$tmp/starts" 2> /dev/null | wc -l; }
naps() { cat "$tmp/naps" 2> /dev/null | wc -l; }
swarm() {  # NAME → id in $id, what it said in $tmp/err
  printf '%s | write,time=900 | @task.md\n' "$1" > "$tmp/row"; echo "look at it" > "$tmp/task.md"
  id=$(bash "$src/fcc-cloud" swarm -f "$tmp/row" 2> "$tmp/err")
}
waits() {  # TRIES SECONDS WHAT: it stands in the line until then
  soon '[[ $(last "$id" tries) == '"$1"' && -e $cloud/$id/queued ]]' || fail "$3: $(cat "$cloud/$id/job" "$cloud/$id/start.log" 2>&1)"
  [[ $(last "$id" retry) == $((now + $2)) && $(state "$id") == open && -z $(last "$id" session) ]] || fail "$3: $(cat "$cloud/$id/job")"
}
broken='send-pack: unexpected disconnect while reading sideband packet'

# The push breaks at the first start: it waits, blocks nobody, and `status` says when.
echo "$broken" > "$tmp/push_says"; born=$now
swarm broken || fail "a passing break ends the swarm: $(cat "$tmp/err")"
grep -q "tries again at $("$real_date" -d "@$((now + 60))" +%H:%M)" "$tmp/err" || fail "swarm does not say when: $(cat "$tmp/err")"
waits 1 60 "first break"; [[ $(last "$id" queued_at) == "$born" && $(starts) == 0 ]] || fail "its age or claude: $(cat "$cloud/$id/job")"
bash "$src/fcc-cloud" status > "$tmp/out" 2> /dev/null
grep -q "^$id	queued	.*	tries again at $("$real_date" -d "@$((now + 60))" +%H:%M)\$" "$tmp/out" || fail "status: $(cat "$tmp/out")"
bash "$src/fcc-worker" status > "$tmp/out" 2>&1 || true
grep -q "$id.*tries again at" "$tmp/out" || fail "fcc-worker status: $(cat "$tmp/out")"
first=$id; rm "$tmp/push_says"; swarm other; [[ -n $(last "$id" session) ]] || fail "the waiting one holds up another: $(cat "$tmp/err")"; id=$first
echo "$broken" > "$tmp/push_says"
echo "ok: a broken push waits in the line and holds up nobody"

# The loop stays for it, sleeps between its looks, and starts it when the time has come: 1, 3 and 9 minutes, then it is failed.
soon 'pgrep -f "$src/fcc-cloud _pump" > /dev/null' || fail "no loop stays for it"
n=$(naps); "$real_sleep" 3; n=$(($(naps) - n))
(( n >= 1 && n <= 5 )) && pgrep -f "$src/fcc-cloud _pump" > /dev/null || fail "the loop spins or is gone: $n naps in 3 s"
[[ $(last "$id" tries) == 1 ]] || fail "tried before its time"
clock 60; waits 2 180 "second break"
clock 180; waits 3 540 "third break"
clock 540; soon '[[ $(state "$id") == failed ]]' || fail "not given up: $(cat "$cloud/$id/job")"
[[ $(cat "$cloud/$id/why") == "never started: the push to GitHub broke (exit code 128): $broken (tried 3 times)" ]] || fail "reason: $(cat "$cloud/$id/why")"
echo "ok: three more tries, then failed with the reason"

# One that breaks once starts by itself.
swarm once; waits 1 60 "one break"; rm "$tmp/push_says"; clock 60
soon '[[ -n $(last "$id" session) ]]' || fail "not started again: $(cat "$cloud/$id/job" "$cloud/$id/start.log")"
[[ -z $(last "$id" tries) && -z $(last "$id" retry) && $(state "$id") == open && ! -e $cloud/$id/queued ]] || fail "record: $(cat "$cloud/$id/job")"
echo "ok: started again by itself"

# A step that is cut says nothing itself: it is tried again all the same, and the reason names it.
says() { [[ $(bash -c 'tail -n 1 "$1"' _ "$cloud/$id/start.log") == "$1" ]] || fail "the reason: $(cat "$cloud/$id/start.log")"; }
: > "$tmp/push_says"
for code in 124 143; do
  echo "$code" > "$tmp/push_code"; n=$(starts); swarm silent || fail "a silent cut ends the swarm: $(cat "$tmp/err")"; waits 1 60 "silent push $code"
  [[ $(starts) == "$n" ]] || fail "claude ran"
  [[ $code == 124 ]] && says 'the push to GitHub was cut after 60 s (exit code 124)' || says 'the push to GitHub broke (exit code 143)'
  grep -q "did not start (the push to GitHub" "$tmp/err" || fail "swarm does not say why: $(cat "$tmp/err")"; rm "$cloud/$id/queued"
done
rm "$tmp/push_says" "$tmp/push_code"
touch "$tmp/locked"; swarm locked || fail "a busy clone ends the swarm: $(cat "$tmp/err")"; waits 1 60 "a busy clone"; rm "$tmp/locked"
says 'making the start folder was cut after 120 s (exit code 124)'; rm "$cloud/$id/queued"
echo "ok: a cut that says nothing is tried again, with its reason"

# The push of a test and its machine, too: the caller comes again later, and reads why.
cat > "$tmp/git.new" <<STUB
#!/usr/bin/env bash
[[ " \$* " != *" push "*":refs/heads/fcc-cloud/"*"-host-"* ]] || exit 124
exec "$real_git" "\$@"
STUB
chmod +x "$tmp/git.new"; cp "$tmp/git" "$tmp/git.old"; mv "$tmp/git.new" "$tmp/git"
rc=0; FCC_CLOUD_PUSH_WAIT=0 bash "$src/fcc-cloud" test true > "$tmp/out" 2> "$tmp/err" || rc=$?; mv "$tmp/git.old" "$tmp/git"
(( rc )) && grep -q 'the push to GitHub was cut after 120 s (exit code 124)' "$tmp/err" || fail "a test whose push is cut: $rc $(cat "$tmp/err")"
echo "ok: a test whose push is cut says so"

# The same when claude reached nothing at all, or was turned away.
for said in 'API Error: 429 too many requests' 'getaddrinfo ENOTFOUND api.anthropic.com' 'Could not resolve host: claude.ai' 'API Error: Unable to connect to API (ECONNREFUSED)' \
  'TypeError: fetch failed: connect ETIMEDOUT 1.2.3.4:443' 'curl: (28) Failed to connect to claude.ai port 443 after 9 ms: Connection timed out'; do
  echo "$said" > "$tmp/claude_says"; swarm claude || fail "$said ends the swarm: $(cat "$tmp/err")"; waits 1 60 "$said"; rm "$cloud/$id/queued"
done
rm "$tmp/claude_says"
echo "ok: claude's passing breaks wait too"

# One that may have a session fails at once too, but it keeps its record and the owner is told to look.
doubtful() {  # WHAT
  ! swarm "maybe" || fail "$1: it did not fail"
  grep -q 'nobody knows whether a cloud session was started' "$tmp/err" && ! grep -q 'tries again' "$tmp/err" || fail "$1: $(cat "$tmp/err")"
  [[ $(cat "$cloud"/*-maybe-*/state) == failed ]] || fail "$1: no record of it"; rm -rf "$cloud"/*-maybe-*
}
# A real no fails at once, as ever.
refused() {  # WHAT
  ! swarm "no" || fail "$1: it did not fail"
  grep -q 'no cloud session was started' "$tmp/err" && ! grep -q 'tries again' "$tmp/err" || fail "$1: $(cat "$tmp/err")"
}
for said in ' ! [remote rejected] x -> x (push declined due to repository rule violations)' 'remote: Permission to o/r.git denied to u.' 'ERROR: Repository not found.' \
  "fatal: unable to access 'https://github.com/o/r/': The requested URL returned error: 403"; do
  echo "$said" > "$tmp/push_says"; refused "$said"
done
rm "$tmp/push_says"
echo 'Not logged in. Please run /login' > "$tmp/claude_says"; refused "not signed in"; rm "$tmp/claude_says"
echo "ok: a real no fails at once"

# claude ended by the time limit may have made a session: never a second one.
touch "$tmp/hangs"; n=$(starts); FCC_CLOUD_START=1 doubtful "time limit"; rm "$tmp/hangs"
[[ $(($(starts) - n)) == 1 ]] || fail "started $(($(starts) - n)) times"
grep -q 'claude was cut after 1 s (exit code 124) and gave no session address (there may be a session' "$tmp/err" || fail "the reason: $(cat "$tmp/err")"
# Nor one whose line broke on the way, or that says nothing: only the answer may be lost.
for said in 'API Error: 500 internal server error' 'API Error: 503' 'socket hang up' 'read ECONNRESET' 'Connection reset by peer' 'fatal: early EOF' 'API Error: Unable to connect to API (ECONNRESET)' \
  'OpenSSL SSL_connect: SSL_ERROR_SYSCALL in connection to claude.ai:443' 'Empty reply from server' 'gnutls_handshake() failed: The TLS connection was non-properly terminated.' \
  $'read ECONNRESET\ngetaddrinfo ENOTFOUND api.anthropic.com' ''; do
  echo "$said" > "$tmp/claude_says"; [[ -n $said ]] || touch "$tmp/claude_silent"; n=$(starts); doubtful "${said:-silence}"
  [[ $(($(starts) - n)) == 1 ]] || fail "$said: started $(($(starts) - n)) times"
  grep -q 'claude broke (exit code 1) and gave no session address (there may be a session, so it is not started again)' "$tmp/err" || fail "$said: $(cat "$tmp/err")"
done
rm "$tmp/claude_says" "$tmp/claude_silent"
echo "ok: what may have a session is not started again"

# A fix of a job that had used all its tries counts them anew.
swarm spent; git -C "$repo" push -q origin "+main:refs/heads/fcc-cloud/$id"; git -C "$repo" update-ref "refs/fcc-cloud/$id" main
printf 'tries=3\nretry=%s\n' "$((now - 9))" >> "$cloud/$id/job"; echo failed > "$cloud/$id/state"
echo "$broken" > "$tmp/push_says"; echo "repair it" | bash "$src/fcc-cloud" fix "$id" > "$tmp/out" 2>&1 || fail "fix: $(cat "$tmp/out")"
waits 1 60 "a fix after three tries"; rm "$tmp/push_says" "$cloud/$id/queued"
echo "ok: a fix has three tries of its own"

# A login without a refresh token is told when it is the only one of its account, by the name of its folder.
signed() {  # FOLDER UUID SECONDS [refresh]: SECONDS from now until the login ends
  mkdir -p "$1"
  printf '{"claudeAiOauth":{"accessToken":"private-token","expiresAt":%s000%s}}' "$((now + $3))" "${4:+,\"refreshToken\":\"private-refresh\"}" > "$1/.credentials.json"
  printf '{"oauthAccount":{"accountUuid":"%s","emailAddress":"me@example.org"}}' "$2" > "$1/.claude.json"
}
accounts=$tmp/.claude-accounts
signed "$accounts/over" u1 -100
signed "$accounts/soon" u2 3600
signed "$accounts/fine" u3 3600 refresh
signed "$accounts/spare-old" u4 -100; signed "$accounts/spare-new" u4 3600 refresh
signed "$accounts/me@example.org" u5 -100
signed "$accounts/twice-a" u6 -100; signed "$accounts/twice-b" u6 7200
bash "$src/fcc-cloud" accounts > "$tmp/out" 2>&1 || fail "accounts: $(cat "$tmp/out")"
told() { grep "cannot be renewed" "$tmp/out" | grep -q "^$1: .*is $2,"; }
told over 'over already' || fail "one that is over: $(cat "$tmp/out")"
told soon "over at $("$real_date" -d "@$((now + 3600))" +%H:%M)" || fail "one that ends: $(cat "$tmp/out")"
told redacted 'over already' || fail "a folder named like an address: $(cat "$tmp/out")"
told twice-b "over at $("$real_date" -d "@$((now + 7200))" +%H:%M)" || fail "two that end: the longest counts: $(cat "$tmp/out")"
[[ $(grep -c 'cannot be renewed' "$tmp/out") == 4 ]] || fail "too many or too few: $(cat "$tmp/out")"
! grep -qE 'example\.org|private-' "$tmp/out" || fail "a secret or an address: $(cat "$tmp/out")"
# Also when no account is left that could be listed.
rm -rf "$accounts" "$tmp/.claude.json"; signed "$accounts/over" u1 -100
bash "$src/fcc-cloud" accounts > "$tmp/out" 2>&1 || fail "accounts: $(cat "$tmp/out")"
told over 'over already' || fail "the only one: $(cat "$tmp/out")"
echo "ok: a login that ends for good is told in time"
