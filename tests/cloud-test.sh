#!/usr/bin/env bash
# fcc-worker test: one command in a cloud session, its output and exit code back. Claude is a fake that does what the brief
# says in a clone of its own, GitHub a local repository: no network, no model.
set -euo pipefail
export FCC_CLOUD_CREW=1   # a session for each job; those that share a machine: cloud-crew.sh
# The machines set up networks: in one that goes with this test.
[[ -n ${CLOUD_TEST_NET:-} ]] || ! unshare --net true 2> /dev/null || CLOUD_TEST_NET=1 exec unshare --net bash "$0"
bin=$(realpath "$(dirname "$0")/../bin") worker=$(realpath "$(dirname "$0")/../bin/fcc-worker")
# The fake remote must be the same folder inside a test: only the shared one is.
mkdir -p /fcc-cloud/cache && chmod 1777 /fcc-cloud/cache && tmp=$(mktemp -d /fcc-cloud/cache/cloud-test.XXXXXX)
cloud=$tmp/jobs/.cloud
cleanup() {
  git --git-dir="$tmp/hub.git" for-each-ref --format='%(refname)' refs/heads/fcc-cloud | while read -r ref; do
    git --git-dir="$tmp/hub.git" update-ref -d "$ref"
  done
  for _ in {1..45}; do
    left=0
    while read -r _ _ _ h _; do
      [[ ! -d /fcc-cloud/$h || -e /fcc-cloud/$h/end ]] || left=1
    done < "$tmp/briefs"
    for said in "$tmp"/vm.*.said; do [[ ! -f $said || -s $said ]] || left=1; done
    (( left )) || break; sleep .2
  done
  while read -r _ _ _ h _; do rm -rf -- "/fcc-cloud/${h:?}"; done < "$tmp/briefs"
  rm -rf -- "$tmp"
}
trap cleanup EXIT
export FCC_GALLERY=off; unset FCC_GALLERY_DIR FCC_HOME CODEX_HOME
export PATH="$tmp:$(getconf PATH)" HOME=$tmp FCC_WORKER_DIR="$tmp/jobs" FCC_BIN_DIR="$bin" FCC_SESSION_ID=test FAKE=$tmp
export GIT_CONFIG_GLOBAL="$tmp/gitconfig" FCC_CLAUDE_BIN="$tmp/claude" FCC_CLOUD_ANY_REMOTE=1 FCC_CLOUD_TEST_POLL=.2 FCC_CLOUD_TEST_GONE=1
# Three machines, of which one clone may have two: the last place is kept for another repository.
export FCC_CLOUD_MACHINES=3 FCC_CLOUD_PER_MACHINE=2 FCC_CLOUD_MACHINE_IDLE=600 FCC_CLOUD_MACHINE_LIFE=3000 FCC_CLOUD_TEST_WARM=10 FCC_CLOUD_TEST_WAIT=25
# Sessions that stay silent are made here on purpose: what is learned from them has a test of its own below.
export FCC_CLOUD_SESSIONS=28
export FCC_TEST_REUSE=0   # the same command runs again and again here; what is reused: cloud-reuse.sh
unset TMUX TMUX_PANE FCC_CLOUD_PLACE_WAIT FCC_CLOUD_TESTS FCC_CLOUD_TESTS_DAY FCC_CLOUD_MACHINES_ALL FCC_CLOUD_TEST_MODEL CODEX_THREAD_ID CLAUDE_CONFIG_DIR
printf '[user]\n name = t\n email = t@t\n[init]\n defaultBranch = main\n' > "$tmp/gitconfig"
fail() { echo "FAIL: $*"; exit 1; }
branches() { git ls-remote origin 'refs/heads/fcc-cloud/*'; }
soon() { for _ in $(seq 60); do ! eval "$1" || return 0; sleep .2; done; return 1; }
tests() { branches | grep -- -test- || true; }
hosts() { branches | grep -- -host- || true; }
close_hosts() {
  for d in "$cloud"/*-host-*; do [[ ! -d $d ]] || bash "$bin/fcc-cloud" clean "${d##*/}"; done
}
only_hosts() { [[ -z $(tests) && -z $(ls "$cloud" | grep -v -- -host-) ]]; }
waiting() {
  soon 'grep -qs "^session=" "$cloud"/*-test-*/job && [[ -n $(tests) ]]' || fail "no waiting test"
  id=$(basename "$(ls -d "$cloud"/*-test-*)")
}
run() { rc=0; "$worker" test "$@" > "$tmp/out" 2> "$tmp/err" || rc=$?; }

# Without it a machine takes one test only, and most of what follows is about sharing it.
unshare --mount --net --pid --fork --kill-child --mount-proc true || fail "this test needs unshare: run it as root, for example in a cloud session"

sed '/^case \${1:-} in$/,$d' "$bin/fcc-cloud" > "$tmp/lib.sh"   # the functions alone
git init -q --bare "$tmp/hub.git"; git -C "$tmp/hub.git" config uploadpack.allowAnySHA1InWant true
repo=$tmp/repo; git init -q "$repo"; cd "$repo"
echo one > file; git add -A; git commit -qm first; git remote add origin "$tmp/hub.git"; git push -q origin main
cat > "$tmp/claude" <<'STUB'
#!/usr/bin/env bash
[ ! -e "$FAKE/refuse" ] || { echo "Error: not signed in"; exit 1; }
[ ! -e "$FAKE/theme" ] || { echo "Choose the text style"; sleep 15; exit 1; }
[ ! -e "$FAKE/trust" ] || { echo "trust this folder"; sleep 15; exit 1; }
[ ! -e "$FAKE/no-upload" ] || { printf 'Error:\033[1Cupload\033[1Cdoes\033[1Cnot\033[1Ctake\033[1Ca\033[1Crepository\033[1Cfrom inside .git\n'; exit 1; }
[ ! -e "$FAKE/upload" ] || { printf 'Upload\033[1Cthis\033[1Crepository\033[1Cto\033[1CAnthropic?\n'; sleep 15; exit 1; }
[ ! -e "$FAKE/full" ] || exit 75
[ ! -e "$FAKE/no-receipt" ] || exit 0
printf '%s %s %s %s %s %s\n' "$1" "$2" "$3" "$(basename "$(git branch --show-current)")" "$5" "$6" >> "$FAKE/briefs"; echo "${CLAUDE_CONFIG_DIR:-none}" > "$FAKE/profile"
line=$(grep -m1 '^  bash run.sh$' <<< "$*")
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
if python3 -I -c 'import tomllib' 2>/dev/null; then
  mkdir "$tmp/codex"
  printf '[shell_environment_policy.set]\nPATH = "%s"\n' "$bin" > "$tmp/codex/config.toml"
  CODEX_HOME=$tmp/codex "$bin/codex-free-swarm" doctor > "$tmp/doctor" || fail 'doctor rejected worker PATH'
  printf '[shell_environment_policy.set]\nPATH = "/missing"\nTOKEN = "private-token"\n' > "$tmp/codex/config.toml"
  CODEX_HOME=$tmp/codex "$bin/codex-free-swarm" doctor > "$tmp/doctor" 2>&1 || fail 'a Codex setting stopped cloud jobs'
  grep -Fq "$bin" "$tmp/doctor" && grep -q 'fcc-worker.*PATH' "$tmp/doctor" && ! grep -q private-token "$tmp/doctor" || fail 'doctor worker hint'
fi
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
echo '{"oauthAccount": {"accountUuid": "mine", "organizationUuid": "o"}}' > "$HOME/.claude.json"   # machines are shared by one account

run -d "$repo" 'cat file; echo "it'\''s \"quoted\" $CLAUDE_CODE_REMOTE"; printf "\033[31mred\n"; git status --porcelain'
[[ $rc == 0 && $(cat "$tmp/out") == $'one\nit\'s "quoted" true\n[31mred' ]] || fail "a pass: $rc $(cat "$tmp/out" "$tmp/err")"
grep -q -- '--model haiku --cloud' "$tmp/briefs" && grep -q 'exit=0 (.* s in the cloud' "$tmp/err" &&
  grep -qE -- '--name Tests - hub [0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}$' "$tmp/briefs" &&
  [[ $(ls -A "$tmp"/vm.*/ | grep -v '^\.git$' | tr '\n' ' ') == ".claude run.sh vercel.json " ]] || fail "model or note: $(cat "$tmp/err")"
only_hosts && [[ $(hosts | wc -l) == 1 && $(git worktree list | wc -l) == 2 && -z $(git for-each-ref | grep -- -test-) &&
  $(ls .git/fcc-cloud | wc -l) == 1 && -z $(bash "$bin/fcc-cloud" status) ]] || fail "only the machine should stay"
run 'echo no >&2; exit 7'; [[ $rc == 7 && $(cat "$tmp/out") == no ]] || fail "its own exit code: $rc"
git checkout -qb red; git commit -q --allow-empty -m "of the branch itself"; git push -q origin red; run 'echo "FAILED t.py::one"; exit 1'
git checkout -q main; git branch -qD red; git push -q origin :red
[[ $rc == 1 && $(cat "$tmp/out") == "FAILED t.py::one" ]] && grep -q '^\[fcc-red\] 1 test(s) red for the first time on red' "$tmp/err" || fail "the red test was not counted: $rc $(cat "$tmp/err")"
[[ $(wc -l < "$tmp/briefs") == 1 ]] && grep -q 'test 3 of this machine, USAGE' "$tmp/err" || fail "no reuse: $(wc -l < "$tmp/briefs") machines, $(cat "$tmp/err")"
# What the session has used counts once for all tests of its machine.
mkdir -p "$HOME/.claude/projects/p"
echo '{"message": {"id": "m1", "usage": {"input_tokens": 2, "output_tokens": 77, "cache_creation_input_tokens": 1000, "cache_read_input_tokens": 500}}}' > "$HOME/.claude/projects/p/s.jsonl"
run true; run true; run --day; grep -qx '1579 tokens reported by the machines today' "$tmp/out" || fail "the tokens of the day: $(cat "$tmp/out")"
host=$(basename "$(ls -d "$cloud"/*-host-*)")
echo "$host 579" > "$cloud/.tokens-$(date -d yesterday +%F)"; run --day; grep -qx '1000 tokens reported by the machines today' "$tmp/out" || fail "a machine open since yesterday: $(cat "$tmp/out")"
rm -r "$HOME/.claude/projects" "$cloud/.tokens-$(date -d yesterday +%F)"
host=$(basename "$(ls -d "$cloud"/*-host-*)")
[[ $(stat -c %a "$cloud/$host/key") == 600 ]] || fail "a key that others can read"
# A forged job sorts first, so the machine must pass it to reach the next test.
bad=0101-000000-test-0000-${host##*-}
blob=$(echo "touch $tmp/forged" | git hash-object -w --stdin)
tree=$(printf '100644 blob %s\trun.sh\n' "$blob" | git mktree)
git push -q origin "$(git commit-tree -m "FCC-CLOUD $bad test" -m "sig=$(head -c 64 /dev/zero | base64 -w0)" "$tree"):refs/heads/fcc-cloud/$bad"
run true; [[ $rc == 0 && ! -e $tmp/forged ]] || fail "wrong signature"
git push -q origin ":refs/heads/fcc-cloud/$bad"
echo "ok: output, exit code, reuse and signatures"

  run "touch /tmp/$host && setsid bash -c 'exec -a daemon-$host sleep 100' & sleep .2; test -e /tmp/$host"
  [[ $rc == 0 ]] || fail "private tmp"
  run "test ! -e /tmp/$host && ! pgrep -f '^daemon-$host '"
  [[ $rc == 0 && ! -e /tmp/$host ]] && ! pgrep -f "^daemon-$host " > /dev/null || fail "a file or process stayed"
  # The machine is as it was for each test, and no two have the same process numbers.
  first=0
  for _ in 1 2; do
    run "for d in etc home root usr opt var run srv mnt dev/shm; do test ! -e /\$d/$host && touch /\$d/$host || exit 9; done; ! touch /$host 2> /dev/null && ! touch /dev/$host 2> /dev/null || exit 8; stat -c %a /root >&2; echo \$\$"
    [[ $rc == 0 && -z $(ls -d /{etc,home,root,usr,opt,var,run,srv,mnt,dev/shm}/"$host" 2>/dev/null) ]] && grep -qx "$(stat -c %a /root)" "$tmp/out" &&
      (( $(tail -n1 "$tmp/out") > first + 10000 )) || fail "a change stayed, or the same process numbers: $rc $first $(cat "$tmp/out" "$tmp/err")"
    first=$(tail -n1 "$tmp/out")
  done
  run 'rm -rf .git && git init -q && git remote add origin nowhere; exit 5'; [[ $rc == 5 ]] || fail "a test with a repository of its own: $rc $(cat "$tmp/err")"
  run 'ls -A ..; rm -rf ../* ../.[!.]* 2> /dev/null; exit 4'; [[ $rc == 4 && $(cat "$tmp/out") == tree ]] || fail "a test that clears the folder above: $rc $(cat "$tmp/out" "$tmp/err")"
  run 'cd .. && rm -rf tree; exit 6'; [[ $rc == 6 ]] || fail "a test without its folder: $rc $(cat "$tmp/err")"
  run "touch \$FCC_CLOUD_CACHE/$host"; run "rm \$FCC_CLOUD_CACHE/$host"; [[ $rc == 0 ]] || fail "the shared folder: $rc $(cat "$tmp/out")"
  run 'ls /fcc-cloud ../..; git status --short'; [[ $rc == 0 && $(sort -u "$tmp/out" | grep -c .) == 4 ]] && ! grep -q -- -host- "$tmp/out" || fail "it sees the folders of others: $(cat "$tmp/out")"
  # Two at once with the same port, on one machine. Neither reaches the other.
  cat > "$tmp/port.py" <<'PY'
import os, socket, sys, time
s = socket.socket(); s.bind(("", 8765)); s.listen(); socket.create_connection(("127.0.0.1", 8765)).close()
u = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); u.connect(("192.0.2.1", 9)); own = u.getsockname()[0]
socket.create_connection((own, 8765), 1).close()
mine, other = (os.path.join(os.path.dirname(__file__), "address" + n) for n in (sys.argv[1], str(3 - int(sys.argv[1]))))
open(mine + ".new", "w").write(own); os.rename(mine + ".new", mine)
for _ in range(200):
    if os.path.exists(other): break
    time.sleep(.1)
try: socket.create_connection((open(other).read(), 8765), 2)
except OSError: time.sleep(3)   # the other one still listens while it is asked
else: sys.exit("it reached the other test")
PY
  for n in 1 2; do "$worker" test "python3 $tmp/port.py $n" > "$tmp/out$n" 2> "$tmp/err$n" & eval "p$n=$!"; done
  wait "$p1" && wait "$p2" && [[ $(hosts | wc -l) == 1 ]] || fail "the same port: $(cat "$tmp"/{out,err}[12])"
  # A machine of another version of the program gets no tests of this one.
  sed -i 's/^version=.*/version=old/' "$cloud"/*-host-*/job; run true; [[ $rc == 0 && $(hosts | wc -l) == 2 ]] || fail "a machine of another version was used: $rc"
  # Nor does one of this clone get the tests of another clone: nobody has said yet whether that folder is to be trusted.
  close_hosts; run true; git clone -q "$tmp/hub.git" "$tmp/clone2"; run -d "$tmp/clone2" true
  [[ $rc == 0 && $(hosts | wc -l) == 2 ]] || fail "a machine of another clone was used: $rc $(cat "$tmp/err")"
  # Every push of the machine arrives, and none of its answers.
  # (The caller pushes to an address, the machine to `origin`.)
  printf '#!/bin/sh\n%s "$@"; r=$?; case "$*" in *"push "*"/hub.git "*) rm "$FAKE/mute" 2> /dev/null && exit 1 ;; esac; [ ! -e "$FAKE/lost" ] || case "$*" in *"push "*" origin "*) exit 1 ;; *"/own ls-remote "*) rm "$FAKE/deaf" 2> /dev/null && exit 1 ;; esac; exit $r\n' "$(command -v git)" > "$tmp/git"
  chmod +x "$tmp/git"; touch "$tmp/lost" "$tmp/deaf"; close_hosts; export FCC_CLOUD_MACHINE_BEAT=1
  run 'sleep 7; echo there'; [[ $rc == 0 && $(cat "$tmp/out") == there ]] || fail "lost answers of GitHub: $rc $(cat "$tmp/out" "$tmp/err")"
  [[ ! -e $tmp/deaf ]] || fail "no answer was lost twice"
  rm "$tmp/lost"; touch "$tmp/mute"; run 'echo once'
  [[ $rc == 0 && $(cat "$tmp/out") == once && ! -e $tmp/mute ]] || fail "the job arrived, only the answer was lost: $rc $(cat "$tmp/err")"
  rm "$tmp/git"; unset FCC_CLOUD_MACHINE_BEAT; close_hosts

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

close_hosts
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
close_hosts
touch "$tmp/silent"; FCC_CLOUD_TEST_WAIT=1 run true; [[ $rc == 96 ]] && grep -q 'no answer from' "$tmp/err" || fail "silence: $rc"
[[ -z $(branches) && -z $(ls "$FCC_WORKER_DIR/.cloud") ]] || fail "a test without a result left something"
"$worker" test true > "$tmp/out" 2> "$tmp/err" & pid=$!
waiting
bash "$bin/fcc-cloud" clean "$id" || fail "clean"; rc=0; wait "$pid" || rc=$?; [[ $rc == 96 && -z $(tests) ]] || fail "cleaned by somebody else: $rc $(cat "$tmp/err")"
# An answer that the script did not write, or that contradicts itself, counts for nothing.
sha=$(git rev-parse HEAD) good="done:exit=0"$'\n'"head=$(git rev-parse HEAD)" n=0
log=$(printf '100644 blob %s\tlog\n' "$(echo said | git hash-object -w --stdin)" | git mktree)
for told in "done:all tests passed" "failed:exit=0"$'\n'"head=$sha" "failed:exit=256"$'\n'"head=$sha" "done:exit=0"$'\n'"head=${sha//[0-9]/0}" "$good" "$good" "$good" "$good"; do
  "$worker" test true > "$tmp/out" 2> "$tmp/err" & pid=$! n=$((n + 1))
  waiting
  git fetch -q origin "fcc-cloud/$id"; by=$(git rev-parse FETCH_HEAD) tree=$log
  [[ $n != 5 ]] || tree=$by^{tree}   # the fifth brings no output, the sixth never began, the seventh says something else, the eighth is right
  [[ $n == 6 ]] || by=$(git commit-tree -p "$by" -m "FCC-CLOUD $id $([[ $n == 7 ]] && echo prepared || echo started)" "$log")
  git push -q origin "$(git commit-tree -p "$by" -m "FCC-CLOUD $id ${told%%:*}" -m "${told#*:}" "$tree"):refs/heads/fcc-cloud/$id"
  rc=0; wait "$pid" || rc=$?; [[ $rc == $([[ $n == 8 ]] && echo 0 || echo 96) ]] || fail "answer $n: $told: $rc $(cat "$tmp/out" "$tmp/err")"
done
rm "$tmp/silent"
# This session answered the launcher but has no machine behind it.
before=$(wc -l < "$book"); starts=$(wc -l < "$tmp/briefs")
FCC_CLOUD_TEST_WARM=2 run "echo once >> $tmp/runs"
[[ $rc == 0 && $(cat "$tmp/runs") == once && $(wc -l < "$book") == $((before + 2)) &&
   $(wc -l < "$tmp/briefs") == $((starts + 1)) ]] || fail "replacement: $rc $(cat "$tmp/err")"
# Each machine that is opened counts: at the end of the day there is none for a second try.
close_hosts; touch "$tmp/silent"; before=$(wc -l < "$book"); starts=$(wc -l < "$tmp/briefs")
FCC_CLOUD_TEST_WAIT=3 FCC_CLOUD_TESTS_DAY=$((before + 1)) run "echo never"
[[ $rc == 75 && $(wc -l < "$book") == $((before + 1)) && $(wc -l < "$tmp/briefs") == $((starts + 1)) ]] || fail "a second machine after the end of the day: $rc $(cat "$tmp/err")"
rm "$tmp/silent"; close_hosts
echo "ok: no result is never a pass"

"$worker" test "touch $tmp/began; until [ -e $tmp/go-on ]; do sleep .2; done; touch $tmp/ended" > /dev/null 2> "$tmp/began.err" & pid=$!
for _ in $(seq 100); do [[ ! -e $tmp/began ]] || break; sleep .2; done; [[ -e $tmp/began ]] || fail "it did not begin"
echo '{"session_id":"test"}' | FCC_LANG=en NO_COLOR=1 COLUMNS=160 "$bin/claude-fcc-hud" > "$tmp/hud"; grep -q '1 running' "$tmp/hud" && grep -q 'touch .*began' "$tmp/hud" || fail "a running test is not on the HUD: $(cat "$tmp/hud")"
host=$(basename "$(ls -d "$cloud"/*-host-*)")
secret=$(sed -n 2p "$cloud/$host/key"); [[ ${#secret} == 64 ]] && ! grep -qF -- "$secret" "$cloud/$host/brief" || fail "key"
if git --git-dir="$tmp/hub.git" rev-list --objects --all --no-object-names | git --git-dir="$tmp/hub.git" cat-file --batch |
   grep -aF -- "$secret" > /dev/null; then fail "key on a branch"; fi
! bash "$bin/fcc-cloud" clean "$host" 2>/dev/null || fail "a busy machine was cleaned"
FCC_CLOUD_TESTS=1 run true; [[ $rc == 75 ]] && grep -q 'no place now: 1 tests' "$tmp/err" || fail "no place: $rc"
used=$(cat "$FCC_WORKER_DIR"/.cloud/.tests-20* | wc -l); starts=$(grep -c -- '--cloud' "$tmp/briefs")
FCC_CLOUD_TESTS_DAY=$used run true; [[ $rc == 75 && $(grep -c -- '--cloud' "$tmp/briefs") == "$starts" ]] && grep -q "no more tests today: all $used" "$tmp/err" || fail "the end of the day: $rc $(cat "$tmp/err")"
run --day; [[ $rc == 0 && $(head -n1 "$tmp/out") == "$used of 1000 tests started today" ]] || fail "the day: $rc $(cat "$tmp/out" "$tmp/err")"
grep -qx '1 machines open, 1 tests on them' "$tmp/out" || fail "open machines"
run --day "0$used"; [[ $rc == 0 && $(head -n1 "$tmp/out") == "$used of $used tests started today" ]] || fail "a new limit: $rc $(cat "$tmp/out" "$tmp/err")"
run true; [[ $rc == 75 ]] && grep -q "all $used are used up" "$tmp/err" || fail "the kept limit: $rc $(cat "$tmp/err")"
FCC_CLOUD_TESTS_DAY=many run true; [[ $rc == 75 ]] || fail "a wrong variable lifts the kept limit: $rc $(cat "$tmp/err")"
run --day many; [[ $rc == 96 ]] || fail "no number: $rc"
echo many > "$FCC_WORKER_DIR/.cloud/.day"; run --day; [[ $(head -n1 "$tmp/out") == "$used of 1000 tests started today" ]] || fail "an unreadable limit: $(cat "$tmp/out")"
FCC_CLOUD_TESTS=2 FCC_CLOUD_TESTS_DAY=$((used + 1)) run 'echo beside'; [[ $rc == 0 ]] || fail "a second place: $rc"
[[ $(wc -l < "$tmp/briefs") == "$starts" ]] || fail "second test opened another session"
id=$(basename "$(ls -d "$cloud"/*-test-*)")
FCC_SESSION_ID='' CLAUDE_CODE_SESSION_ID='' FCC_SOURCE=night "$worker" test "touch $tmp/second; until [ -e $tmp/release ]; do sleep .2; done" > /dev/null 2> "$tmp/second.err" & second=$!
soon '[[ -e $tmp/second ]]' && [[ $(hosts | wc -l) == 1 ]] || fail "not beside the first"
[[ $(grep -lx source=night "$cloud"/*-test-*/job | wc -l) == 1 ]] && ! grep -q '^source=' "$cloud/$id/job" || fail "who started a test of nobody"
FCC_CLOUD_MACHINES=1 run true; [[ $rc == 75 ]] && grep -q 'no place now: 1 of 1 machines open, 2 tests on them' "$tmp/err" || fail "machine limit: $(cat "$tmp/err")"
# Both machines may be open, but the jobs and the machines together are as many as may work.
FCC_CLOUD_SESSIONS=1 run true; [[ $rc == 75 ]] && grep -q 'no place now: 1 machines and 0 jobs are open, at most 1 may' "$tmp/err" || fail "the ceiling: $rc $(cat "$tmp/err")"
# While a job waits, the machines take at most half of the places: with one of two open there is none for another.
mkdir "$cloud/0101-000000-waits-0000"; printf 'access=write\nlean=1\nqueued_at=%s\n' "$(date +%s)" > "$cloud/0101-000000-waits-0000/job"; : > "$cloud/0101-000000-waits-0000/queued"
FCC_CLOUD_SESSIONS=2 run true; [[ $rc == 75 && $(hosts | wc -l) == 1 ]] && grep -q '1 machines and 0 jobs are open, .*, 1 jobs wait' "$tmp/err" || fail "the machines took the places of a job that waits: $rc $(cat "$tmp/err")"
rm -r "$cloud/0101-000000-waits-0000"
hud() { echo "{\"session_id\":\"$1\"}" | FCC_LANG=en NO_COLOR=1 COLUMNS=160 "$bin/claude-fcc-hud" > "$tmp/hud"; }
hud test; grep -q 'waiting for a test machine · true' "$tmp/hud" || fail "a test that waits is not on the HUD: $(cat "$tmp/hud")"
hud other; ! grep -q 'waiting for a test machine' "$tmp/hud" || fail "it is on the HUD of another window"
FCC_SESSION_ID='' CLAUDE_CODE_SESSION_ID='' FCC_SOURCE=night FCC_CLOUD_MACHINES=1 run true
[[ $rc == 75 && $(grep -lx source=night "$cloud"/.waits/* | wc -l) == 1 ]] || fail "who started a waiting test of nobody: $rc"
FCC_CLOUD_PER_MACHINE=5 run true; [[ $rc == 0 && $(hosts | wc -l) == 2 ]] || fail "no second machine"
FCC_CLOUD_PER_MACHINE=1 run true; [[ $rc == 0 && $(hosts | wc -l) == 2 ]] || fail "free second machine"
FCC_CLOUD_TEST_MODEL=other run true; [[ $rc == 0 && $(hosts | wc -l) == 2 ]] || fail "idle machine was not replaced"
touch "$tmp/release"; wait "$second"
for _ in $(seq 100); do ! grep -q 'has begun there$' "$tmp/began.err" || break; sleep .2; done
grep -q 'has begun there$' "$tmp/began.err" || fail "nobody was told that it began"
kill "$pid"; wait "$pid" 2>/dev/null || true
soon 'only_hosts' || fail "a stopped test left something"
soon '[[ ! -d /fcc-cloud/$id ]]' || fail "it goes on in the cloud"
touch "$tmp/go-on"; sleep 1; [[ ! -e $tmp/ended && -z $(tests) ]] || fail "the session brought the branch back, or the command went on"
# Stopped by name: only this test ends, its machine takes the next one.
starts=$(wc -l < "$tmp/briefs"); "$worker" test 'sleep 60' > /dev/null 2> "$tmp/err" & pid=$!
soon 'grep -q "has begun there" "$tmp/err"' || fail "it did not start: $(cat "$tmp/err")"
bash "$bin/fcc-cloud" stop "$(basename "$(ls -d "$cloud"/*-test-*)")" || fail "stop"
rc=0; wait "$pid" || rc=$?; [[ $rc == 96 ]] || fail "stopped: $rc"
run true; [[ $rc == 0 && $(wc -l < "$tmp/briefs") == "$starts" ]] || fail "the machine was stopped with its test: $rc"
echo "ok: places, and a stopped test"

# One clone does not take the last free place, another repository does. Below two tests the fullest machine is filled first.
close_hosts
"$worker" test "until [ -e $tmp/free ]; do sleep .2; done" > /dev/null 2> "$tmp/err1" & pid=$!
soon 'grep -q "has begun there" "$tmp/err1"' || fail "it did not start: $(cat "$tmp/err1")"
host=$(basename "$(ls -d "$cloud"/*-host-*)")
sed -i 's/^per=.*/per=1/' "$cloud/$host/job"   # to this caller the machine looks full
FCC_CLOUD_MACHINES=2 run true; [[ $rc == 75 ]] && grep -q 'kept for another repository' "$tmp/err" || fail "the last place: $rc $(cat "$tmp/err")"
FCC_CLOUD_MACHINES=2 run -d "$tmp/clone2" true; [[ $rc == 0 ]] || fail "another repository got no place: $rc $(cat "$tmp/err")"
FCC_CLOUD_MACHINES=2 FCC_CLOUD_MACHINES_ALL=1 run true; [[ $rc == 0 ]] || fail "the idle machine of another clone was not replaced: $rc $(cat "$tmp/err")"
sed -i 's/^per=.*/per=2/' "$cloud/$host/job"
"$worker" test "until [ -e $tmp/free ]; do sleep .2; done" > /dev/null 2> "$tmp/err2" & second=$!
soon 'grep -q "has begun there" "$tmp/err2"' || fail "it did not start: $(cat "$tmp/err2")"
[[ $(grep -h '^host=' "$cloud"/*-test-*/job | sort -u) == "host=$host" ]] || fail "the idle machine was preferred: $(grep -h '^host=' "$cloud"/*-test-*/job)"
touch "$tmp/free"; wait "$pid" && wait "$second" || fail "the packed tests: $(cat "$tmp"/err[12])"
echo "ok: the last place for another repository, and packing"

# The number of machines is kept, and read at each try: a test that waits for a place follows it, and the lock is free meanwhile.
close_hosts; rm -f "$tmp/free"
"$worker" test "until [ -e $tmp/free ]; do sleep .2; done" > /dev/null 2> "$tmp/err1" & pid=$!
soon 'grep -q "has begun there" "$tmp/err1"' || fail "it did not start: $(cat "$tmp/err1")"
host=$(basename "$(ls -d "$cloud"/*-host-*)"); sed -i 's/^per=.*/per=1/' "$cloud/$host/job"
( unset FCC_CLOUD_MACHINES
  run --machines; [[ $rc == 0 && $(head -n1 "$tmp/out") == '1 of 16 test machines open' ]] || fail "the default: $rc $(cat "$tmp/out" "$tmp/err")"
  for n in 0 26 x; do run --machines "$n"; [[ $rc == 96 && ! -e $cloud/.machines ]] || fail "machines $n: $rc"; done
  run --machines 1; [[ $(head -n1 "$tmp/out") == '1 of 1 test machines open' ]] || fail "one: $(cat "$tmp/out")"
  FCC_CLOUD_MACHINES=3 run --machines; grep -q '^1 of 3 .*goes before the kept' "$tmp/out" || fail "the variable: $(cat "$tmp/out")"
  run true; [[ $rc == 75 ]] && grep -q '1 of 1 machines open' "$tmp/err" || fail "the kept number: $rc $(cat "$tmp/err")"
  since=$(date +%s); FCC_CLOUD_PLACE_WAIT=2 run true
  [[ $rc == 75 && $(grep -c 'no place now' "$tmp/err") == 1 ]] && (( $(date +%s) - since >= 2 )) || fail "it did not wait, or said it twice: $rc $(cat "$tmp/err")"
  rc=0; FCC_CLOUD_PLACE_WAIT=60 "$worker" test 'echo got it' > "$tmp/out2" 2> "$tmp/err2" & later=$!
  soon 'grep -qs "^cmd=echo got it$" "$cloud"/.waits/*' || fail "it does not wait"
  sleep 1; flock -w 2 "$cloud/.lock" true || fail "it keeps the lock while it waits"
  run --machines 3; wait "$later" || fail "it found no place: $(cat "$tmp/err2")"
  [[ $(cat "$tmp/out2") == 'got it' ]] || fail "its output: $(cat "$tmp/out2")"
  rm "$cloud/.machines" ) || exit 1
touch "$tmp/free"; wait "$pid" || fail "the first one: $(cat "$tmp/err1")"
echo "ok: the number of machines is kept, and a test can wait for a place"

# Machines that never begin are sessions too: two tests whose machines stay silent lower what is learned. One alone, however often it
# tries, does not: its repository may be the reason.
kept=$cloud/.sessions-$(printf mineo | sha256sum | cut -c1-16)
close_hosts; touch "$tmp/silent"; starts=$(wc -l < "$tmp/briefs")
FCC_CLOUD_SESSIONS='' FCC_CLOUD_TEST_WAIT=2 run true
[[ $rc == 96 && $(( $(wc -l < "$tmp/briefs") - starts )) == 4 ]] && ! grep -qx sessions=10 "$kept" || fail "one test alone: $rc $(cat "$tmp/err" "$kept")"
FCC_CLOUD_SESSIONS='' FCC_CLOUD_TEST_WAIT=2 run true
[[ $rc == 75 && $(( $(wc -l < "$tmp/briefs") - starts )) == 5 ]] && grep -q 'two sessions did not begin, nothing new before' "$tmp/err" || fail "silent machines: $rc $(cat "$tmp/err")"
grep -qx sessions=10 "$kept" || fail "nothing was learned: $(cat "$kept")"
rm "$tmp/silent" "$kept"
echo "ok: machines that do not begin are learned from"

# A test that could not be kept apart did not run. A machine that never can takes one test, and nobody waits for a second.
close_hosts; run true; host=$(basename "$(ls -d "$cloud"/*-host-*)")
mv "/fcc-cloud/$host/apart" "$tmp/apart"; run true; mv "$tmp/apart" "/fcc-cloud/$host/apart"
[[ $rc == 96 ]] && grep -q 'did not run' "$tmp/out" && ! grep -q 'exit=' "$tmp/err" || fail "not kept apart: $rc $(cat "$tmp/out" "$tmp/err")"
close_hosts; printf '#!/bin/sh\nexit 1\n' > "$tmp/unshare"; chmod +x "$tmp/unshare"
starts=$(wc -l < "$tmp/briefs") before=$SECONDS
"$worker" test 'sleep 2' > /dev/null 2> "$tmp/err1" & pid=$!
"$worker" test 'sleep 2' > /dev/null 2> "$tmp/err2" & second=$!
wait "$pid" && wait "$second" || fail "without unshare: $(cat "$tmp/err1" "$tmp/err2")"
[[ $(wc -l < "$tmp/briefs") == $((starts + 2)) && $(cat "$tmp"/err[12] | grep -c 'test 1 of this machine') == 2 ]] && (( SECONDS - before < 24 )) ||
  fail "two tests on a machine that cannot keep them apart: $((SECONDS - before)) s $(cat "$tmp/err1" "$tmp/err2")"
rm "$tmp/unshare"; close_hosts
# A machine without memory for a second test: that one goes to another machine. One that was opened for one test gets no second.
printf '#!/bin/sh\ncase "$*" in *MemAvailable*) echo 0 ;; *) exec %s "$@" ;; esac\n' "$(command -v awk)" > "$tmp/awk"; chmod +x "$tmp/awk"
for per in 2 1; do
  FCC_CLOUD_PER_MACHINE=$per "$worker" test 'sleep 40' > /dev/null 2> "$tmp/err1" & pid=$!
  soon 'grep -q "has begun there" "$tmp/err1"' || fail "it did not start: $(cat "$tmp/err1")"
  before=$SECONDS; FCC_CLOUD_TEST_WARM=4 run true
  [[ $rc == 0 && $(hosts | wc -l) == 2 ]] && kill -0 "$pid" && (( SECONDS - before < 30 )) || fail "a full machine, $per: $rc after $((SECONDS - before)) s $(cat "$tmp/err")"
  kill "$pid"; wait "$pid" 2>/dev/null || true; soon only_hosts || fail "a stopped test left something"; close_hosts
done
rm "$tmp/awk"
# Two heavy checks share a machine, a third test of any kind goes to another.
export FCC_CLOUD_PER_MACHINE=3
for pair in '2 true # pnpm gate' '2 true # never seen'; do
  "$worker" test 'sleep 40 # pnpm gate' > /dev/null 2> "$tmp/err1" & pid=$!
  soon 'grep -q "has begun there" "$tmp/err1"' || fail "the heavy one did not start: $(cat "$tmp/err1")"
  "$worker" test 'sleep 40 # pnpm build' > /dev/null 2> "$tmp/err2" & second=$!
  soon 'grep -q "has begun there" "$tmp/err2"' && [[ $(hosts | wc -l) == 1 ]] || fail "two heavy tests: $(hosts) $(cat "$tmp/err2")"
  run "${pair#* }"; [[ $rc == 0 && $(hosts | wc -l) == "${pair%% *}" ]] || fail "beside two heavy tests, $pair: $rc $(hosts) $(cat "$tmp/err")"
  kill "$pid" "$second"; wait "$pid" "$second" 2>/dev/null || true; soon only_hosts || fail "a stopped heavy test left something"; close_hosts
done
export FCC_CLOUD_PER_MACHINE=2
# Red while the kernel ended programs for want of memory: no result, but one more try alone. Green stays green, red without it red.
printf '#!/bin/sh\ncase "$*" in *oom_kill*) cat "%s/kills" ;; *) exec %s "$@" ;; esac\n' "$tmp" "$(command -v awk)" > "$tmp/awk"; chmod +x "$tmp/awk"
echo 0 > "$tmp/kills"
# The folders of a test are its own: what it changes is not seen outside, so the count is raised from here.
again() { : > "$tmp/err"; "$worker" test "$1" > "$tmp/out" 2> "$tmp/err" & pid=$!; soon 'grep -q "has begun there" "$tmp/err"' || fail "it did not start: $(cat "$tmp/err")"
  sleep 2; echo "$2" > "$tmp/kills"; rc=0; wait "$pid" || rc=$?; }
again 'sleep 8; exit 1' 1
[[ $rc == 1 && $(grep -c 'on a machine for itself' "$tmp/err") == 1 && $(grep -c 'exit=1 (' "$tmp/err") == 1 ]] || fail "red without memory: $rc $(cat "$tmp/out" "$tmp/err")"
again 'sleep 8; exit 0' 2; [[ $rc == 0 ]] && ! grep -q 'for itself' "$tmp/err" || fail "green without memory: $rc $(cat "$tmp/err")"
run 'exit 1'; [[ $rc == 1 ]] && ! grep -q 'for itself' "$tmp/err" || fail "an ordinary red: $rc $(cat "$tmp/err")"
run 'exit 137'; [[ $rc == 137 ]] && ! grep -q 'for itself' "$tmp/err" || fail "137 without a kill: $rc $(cat "$tmp/err")"
printf '#!/bin/sh\ncase "$*" in *oom_kill*) date +%%s%%N ;; *) exec %s "$@" ;; esac\n' "$(PATH=$(getconf PATH); command -v awk)" > "$tmp/awk"   # one more at every look
# The second try is no new test of the day: this is the last one allowed.
export FCC_CLOUD_TESTS_DAY=$(($(wc -l < "$cloud/.tests-$(date +%F)") + 1)); run 'exit 1'; unset FCC_CLOUD_TESTS_DAY; [[ $rc == 96 && $(grep -c 'for itself' "$tmp/err") == 1 ]] && grep -q 'ran out of memory: no result' "$tmp/out" || fail "killed twice: $rc $(cat "$tmp/out" "$tmp/err")"
rm "$tmp/awk" "$tmp/kills"; close_hosts
echo "ok: tests kept apart, or alone"

# What a command takes comes back and is planned with the next time: small ones share a machine that guesses would have filled.
eat='python3 -c "import time; x = bytearray(700 << 20); time.sleep(3)"'
run "$eat"; [[ $rc == 0 ]] && grep -qE ', [6-9][0-9][0-9] MB memory' "$tmp/err" || fail "its memory: $rc $(cat "$tmp/err")"
close_hosts; export FCC_CLOUD_PER_MACHINE=6 FCC_CLOUD_MACHINES=2 FCC_CLOUD_TEST_WARM=40 FCC_CLOUD_TEST_WAIT=60; pids=()   # one machine for this clone: with more, each gets a second one first
for n in 1 2 3 4 5; do "$worker" test "$eat" > /dev/null 2> "$tmp/err$n" & pids+=($!); soon 'grep -q "runs in" "$tmp/err$n"' || fail "small $n: $(cat "$tmp/err$n")"; done
[[ $(hosts | wc -l) == 1 ]] || fail "five small tests: $(hosts)"
for n in "${pids[@]}"; do wait "$n" || fail "five small tests: $(cat "$tmp"/err[1-5])"; done
close_hosts; export FCC_CLOUD_MACHINES=3 FCC_CLOUD_TEST_WARM=10 FCC_CLOUD_TEST_WAIT=25
# Short of memory: the one that takes more than was planned ends and runs again alone, its neighbour goes on.
echo 'MemAvailable: 9000000 kB' > "$tmp/mem"; export FCC_CLOUD_MEMINFO=$tmp/mem
"$worker" test 'sleep 14 # neighbour' > /dev/null 2> "$tmp/err1" & pid=$!
soon 'grep -q "has begun there" "$tmp/err1"' || fail "the neighbour: $(cat "$tmp/err1")"
big='python3 -c "import time; time.sleep(4); x = bytearray(900 << 20); time.sleep(4)" # big'
mkdir -p "$cloud/.mem"; key=$(bash -c '. "$1"; mem_keys "$2" "$3"; echo "${KEYS[0]}"' "$bin/fcc-cloud" "$tmp/lib.sh" "$tmp/hub.git" "$big")
echo 1 > "$cloud/.mem/$key"   # planned with 301 MB
"$worker" test "$big" > "$tmp/out" 2> "$tmp/err" & second=$!
soon 'grep -q "has begun there" "$tmp/err"' || fail "the big one: $(cat "$tmp/err")"
echo 'MemAvailable: 900000 kB' > "$tmp/mem"
rc=0; wait "$second" || rc=$?
[[ $rc == 0 && $(grep -c 'on a machine for itself' "$tmp/err") == 1 ]] || fail "short of memory: $rc $(cat "$tmp/out" "$tmp/err")"
wait "$pid" && ! grep -q 'for itself' "$tmp/err1" || fail "the neighbour had to go: $(cat "$tmp/err1")"
[[ $(tail -n 1 "$cloud/.mem/$key") -ge 800 ]] || fail "it did not learn: $(cat "$cloud/.mem/$key")"
unset FCC_CLOUD_MEMINFO; rm "$tmp/mem"; export FCC_CLOUD_PER_MACHINE=2; close_hosts
echo "ok: memory is measured, remembered and watched"

# The machine of a running test is gone: its caller does not wait until the time of the test is over.
close_hosts
export FCC_CLOUD_MACHINE_BEAT=1
"$worker" test 'sleep 60' > /dev/null 2> "$tmp/gone.err" & pid=$!
soon 'grep -q "has begun there" "$tmp/gone.err"' || fail "it did not start: $(cat "$tmp/gone.err")"
sleep 6; kill -0 "$pid" || fail "a living machine was given up: $(cat "$tmp/gone.err")"
for p in $(pgrep -f '^bash run.sh go$'); do [[ $(readlink "/proc/$p/cwd") != "$tmp"/vm.* ]] || kill -9 "$p"; done
before=$SECONDS rc=0; wait "$pid" || rc=$?
[[ $rc == 96 ]] && (( SECONDS - before < 20 )) && grep -q 'no answer from' "$tmp/gone.err" || fail "a dead machine: $rc after $((SECONDS - before)) s"
unset FCC_CLOUD_MACHINE_BEAT; run true; [[ $rc == 0 ]] || fail "after a dead machine: $rc $(cat "$tmp/err")"
echo "ok: a machine without a sign of life"

# Its branch is deleted by somebody: nothing can come any more, so the caller does not wait until its time is over.
for word in 'has begun there' 'runs in https'; do   # also before anything was heard from it
  : > "$tmp/gone.err"; "$worker" test 'sleep 60' > /dev/null 2> "$tmp/gone.err" & pid=$!
  for _ in $(seq 150); do ! grep -q "$word" "$tmp/gone.err" || break; sleep .2; done
  grep -q "$word" "$tmp/gone.err" && [[ -n $(branches) ]] || fail "it did not start: $(cat "$tmp/gone.err")"
  before=$SECONDS; git push -q origin ":$(tests | cut -f2)"; rc=0; wait "$pid" || rc=$?
  [[ $rc == 96 ]] && (( SECONDS - before < 20 )) || fail "a branch that is gone: $rc after $((SECONDS - before)) s"
  close_hosts; touch "$tmp/silent"
done; rm "$tmp/silent"
echo "ok: a deleted branch ends the test"

# A profile that does not know the repository: another one of the same account starts it, never one of another account.
profile() { mkdir -p "$tmp/p/$1/claude"; echo x > "$tmp/p/$1/claude/.credentials.json"
  printf '{"oauthAccount": {"accountUuid": "%s", "organizationUuid": "o"}, "projects": {"%s": {"hasTrustDialogAccepted": %s}}}' "$2" "$3" "$4" > "$tmp/p/$1/claude/.claude.json"; }
export FCC_CLAUDE_PROFILES="$tmp/p/*/claude"
profile a other "$repo" true; profile b me "$repo" false; profile c me "$tmp" true; profile now me "$repo" false
CLAUDE_CONFIG_DIR=$tmp/p/now/claude run true; [[ $rc == 0 && $(cat "$tmp/profile") == "$tmp/p/now/claude" ]] && ! grep -q 'does not know' "$tmp/err" || fail "nobody said yes: $(cat "$tmp/profile")"
close_hosts; profile d me "$repo" true
CLAUDE_CONFIG_DIR=$tmp/p/now/claude run true; [[ $rc == 0 && $(cat "$tmp/profile") == "$tmp/p/d/claude" ]] && grep -q 'does not know' "$tmp/err" || fail "the same account: $(cat "$tmp/profile" "$tmp/err")"
close_hosts; profile b me "$repo" true
CLAUDE_CONFIG_DIR=$tmp/p/b/claude run true; [[ $rc == 0 && $(cat "$tmp/profile") == "$tmp/p/b/claude" ]] || fail "its own yes: $(cat "$tmp/profile")"
starts=$(wc -l < "$tmp/briefs"); CLAUDE_CONFIG_DIR=$tmp/p/d/claude run true; [[ $rc == 0 && $(wc -l < "$tmp/briefs") == "$starts" ]] || fail "another profile of the account opened a machine of its own"
CLAUDE_CONFIG_DIR=$tmp/p/a/claude run true; [[ $rc == 0 && $(cat "$tmp/profile") == "$tmp/p/a/claude" ]] || fail "a machine of another account was used"
run true; [[ $rc == 0 && $(cat "$tmp/profile") == none ]] || fail "no profile: $(cat "$tmp/profile")"
echo "ok: the profile that knows the repository"

# Codex names no account: the one with which authmux opened Claude Code last, if possible in a session that still runs.
account() { mkdir -p "$tmp/.claude-accounts/$1" "$tmp/.claude-accounts-sessions/$1/$3"; echo x > "$tmp/.claude-accounts/$1/.credentials.json"
  printf '{"oauthAccount": {"accountUuid": "%s", "organizationUuid": "o"}}' "$2" > "$tmp/.claude-accounts/$1/.claude.json"; }
sleep 100 & running=$!; ( : ) & over=$!; wait "$over"
at() { date -u -d "$1" +%Y%m%dT%H%M%S000Z; }
account one other "$(at '1 minute')-$running"; account two me "$(at '2 minutes')-$over"
account two me "$(at '3 hours ago')-$running"   # its number belongs to another program by now
close_hosts
run true; [[ $rc == 0 && $(cat "$tmp/profile") == "$tmp/p/a/claude" ]] && grep -q 'on the account one,' "$tmp/err" || fail "a running session first: $(cat "$tmp/profile" "$tmp/err")"
close_hosts
account two me "$(at '3 minutes')-$running"
run true; [[ $rc == 0 && $(cat "$tmp/profile") == "$tmp/p/b/claude" ]] && grep -q 'on the account two,' "$tmp/err" || fail "the last one opened: $(cat "$tmp/profile" "$tmp/err")"
CLAUDE_CONFIG_DIR=$tmp/p/a/claude run true; [[ $(cat "$tmp/profile") == "$tmp/p/a/claude" ]] || fail "a Claude session keeps its own account: $(cat "$tmp/profile")"
kill "$running"; rm -rf "$tmp/.claude-accounts" "$tmp/.claude-accounts-sessions"
echo "ok: the account with which authmux opened Claude Code"

close_hosts
# The caller was killed without a chance to clean up: the next test does it.
soon '[[ -z $(ls "$FCC_WORKER_DIR/.cloud") ]]' || fail "a record stays"
touch "$tmp/silent"; "$worker" test true > /dev/null 2>&1 & pid=$!
for _ in $(seq 50); do ! grep -qs '^session=' "$FCC_WORKER_DIR"/.cloud/*-test-*/job || break; sleep .2; done; kill -9 "$pid"; wait "$pid" 2>/dev/null || true
rm "$tmp/silent"; FCC_CLOUD_TEST_WAIT=5 FCC_CLOUD_TESTS=1 run 'echo free'; [[ $rc == 0 ]] && soon 'only_hosts' || fail "a dead caller holds its place: $rc $(cat "$tmp/err")"
close_hosts
git clone -q "$tmp/hub.git" "$tmp/gone"; touch "$tmp/silent"; "$worker" test -d "$tmp/gone" true > /dev/null 2>&1 & pid=$!
for _ in $(seq 50); do ! grep -qs '^session=' "$FCC_WORKER_DIR"/.cloud/*-test-*/job || break; sleep .2; done; kill -9 "$pid"; wait "$pid" 2>/dev/null || true
sed -i "s/^caller=.*/caller=$$/" "$FCC_WORKER_DIR"/.cloud/*-test-*/job   # its number belongs to another program now
rm "$tmp/silent"; soon 'rm -rf "$tmp/gone"' || fail "a git of the dead caller still writes"; FCC_CLOUD_TEST_WAIT=5 FCC_CLOUD_TESTS=1 run 'echo free'; [[ $rc == 0 ]] && soon 'only_hosts' || fail "a clone that is gone: $rc $(branches) $(cat "$tmp/err")"
# Killed during the start: its branch may still arrive, so its record stays for a while, without a place.
early=$FCC_WORKER_DIR/.cloud/0101-000000-test-0001; mkdir -p "$early"
printf 'kind=test\ncaller=1\nsince=0\nurl=%s\nstore=%s\nstarted=%s\n' "$tmp/hub.git" "$tmp/gone" "$(date +%s)" > "$early/job"
FCC_CLOUD_TESTS=1 run 'echo free'; [[ $rc == 0 ]] && ! bash "$bin/fcc-cloud" clean "${early##*/}" 2> /dev/null && ! bash "$bin/fcc-cloud" fetch "${early##*/}" 2> /dev/null &&
  [[ -d $early ]] || fail "a record of a start is gone too early, or holds a place: $rc"
echo "started=1" >> "$early/job"; FCC_CLOUD_TESTS=1 run 'echo free'; [[ $rc == 0 ]] && soon '[[ ! -d $early ]]' || fail "an old start stays: $rc"
echo "ok: a dead caller holds no place"

close_hosts
FCC_CLOUD_MACHINE_IDLE=5 run true; [[ $rc == 0 ]] || fail "short idle"
host=$(basename "$(ls -d "$cloud"/*-host-*)")
soon '[[ -e /fcc-cloud/$host/end ]]' || fail "idle machine stayed"
run --day; [[ $rc == 0 && -z $(branches) && ! -d $cloud/$host && $(git worktree list | wc -l) == 1 ]] || fail "idle record stayed"
echo "ok: idle machine ends and is cleaned"

# --detach: until the test has begun it is a test like any other.
nothing() { [[ -z $(branches) && -z $(ls "$cloud") ]]; }
touch "$tmp/full"; run --detach true; rm "$tmp/full"
[[ $rc == 75 && ! -s $tmp/out ]] && nothing || fail "detached rejection left a job: $rc $(cat "$tmp/err")"
touch "$tmp/refuse"; run --detach true; rm "$tmp/refuse"
[[ $rc == 96 && ! -s $tmp/out ]] && nothing && grep -q 'not signed in' "$tmp/err" || fail "detached login refusal: $rc $(cat "$tmp/err")"
mkdir "$tmp/work-account"; touch "$tmp/upload"; starts=$(wc -l < "$tmp/briefs")
CLAUDE_CONFIG_DIR=$tmp/work-account run --detach true; rm "$tmp/upload"
[[ $rc == 96 && ! -s $tmp/out && $(wc -l < "$tmp/briefs") == "$starts" ]] && nothing &&
  grep -q 'work-account.*cannot start this repository from GitHub.*Connect GitHub.*https://claude.ai/code.*try again.*upload.*declined' "$tmp/err" &&
  ! grep -Fq "$tmp/work-account" "$tmp/err" || fail "upload question: $rc $(cat "$tmp/err")"
# From inside .git claude refuses the upload by itself: the reason is told, not claude's advice to use another folder.
touch "$tmp/no-upload"; CLAUDE_CONFIG_DIR=$tmp/work-account run --detach true; rm "$tmp/no-upload"
[[ $rc == 96 && ! -s $tmp/out ]] && nothing && grep -q 'work-account.*cannot start this repository from GitHub.*Connect GitHub' "$tmp/err" ||
  fail "refused upload: $rc $(cat "$tmp/err")"
touch "$tmp/no-receipt"; run --detach true; rm "$tmp/no-receipt"
[[ $rc == 96 && ! -s $tmp/out && -z $(tests) ]] && nothing || fail "a session that never confirms left something: $rc $(cat "$tmp/err")"
rc=0; "$worker" test --detach 'sleep 30' 2> "$tmp/broken" | head -c0 || rc=${PIPESTATUS[0]}
[[ $rc == 96 ]] && grep -q 'receipt not delivered; inspect' "$tmp/broken" || fail "lost receipt on a closed pipe: $rc $(cat "$tmp/broken")"
lost=$(sed -n 's/.*receipt not delivered; inspect \([^ ]*\) before.*/\1/p' "$tmp/broken")
[[ -f $cloud/$lost/detach && -n $(tests) ]] || fail "the test with the lost receipt is gone"
bash "$bin/fcc-cloud" clean "$lost" || fail "cannot clean after a lost receipt"
close_hosts
# It shares its machine, holds its place, and the machine stays while only it runs.
run --detach -s "$(git rev-parse HEAD)" "until [ -e $tmp/d-go ]; do sleep .2; done; echo detached"
read -r mode id head url < "$tmp/out"
[[ $rc == 0 && $(wc -l < "$tmp/out") == 1 && $mode == detached && $head == "$(git rev-parse HEAD)" && $url == https://claude.ai/code/session_* ]] || fail "no receipt: $rc $(cat "$tmp/out" "$tmp/err")"
host=$(basename "$(ls -d "$cloud"/*-host-*)") starts=$(wc -l < "$tmp/briefs")
counted() { grep -c "^$host " "$cloud/.tokens-$(date +%F)" 2> /dev/null || true; }
before=$(counted)
FCC_CLOUD_TESTS=1 run true; [[ $rc == 75 ]] || fail "a detached test lost its place: $rc"
bash "$bin/fcc-cloud" status | grep -q "^$id[[:space:]]running" || fail "a detached test is not running"
run 'echo beside'; [[ $rc == 0 && $(hosts | wc -l) == 1 && $(wc -l < "$tmp/briefs") == "$starts" ]] || fail "no shared machine: $rc $(cat "$tmp/err")"
sed -i 's/^idle=.*/idle=1/' "$cloud/$host/job"; touch -d '1 minute ago' "$cloud/$host/last"
run --day; grep -qx '1 machines open, 1 tests on them' "$tmp/out" && [[ ! -s $cloud/$host/state ]] || fail "the machine of a detached test was closed: $(cat "$tmp/out")"
! bash "$bin/fcc-cloud" clean "$host" 2> /dev/null || fail "the machine of a detached test was cleaned"
sed -i 's/^idle=.*/idle=600/' "$cloud/$host/job"; touch "$cloud/$host/last"
touch "$tmp/d-go"
soon 'bash "$bin/fcc-cloud" status | grep -q "^$id[[:space:]]done"' || fail "missing detached result"
for _ in 1 2; do bash "$bin/fcc-cloud" result "$id" > "$tmp/out"; done
grep -qx 'exit=0' "$tmp/out" && grep -qx detached "$tmp/out" || fail "result of a detached test: $(cat "$tmp/out")"
[[ $(counted) == $((before + 2)) ]] || fail "its tokens count once: $before, then $(counted)"
FCC_CLOUD_TESTS=1 run true; [[ $rc == 0 && -f $cloud/$id/state ]] || fail "a finished detached test holds its place, or is gone: $rc"
bash "$bin/fcc-cloud" clean "$id" || fail "cleaning a detached test"
for pair in '0 done' '7 failed'; do
  read -r code expected <<< "$pair"
  run --detach "echo said; exit $code"; [[ $rc == 0 ]] || fail "detached exit $code: $rc $(cat "$tmp/err")"
  read -r mode id head url < "$tmp/out"
  soon 'bash "$bin/fcc-cloud" status | grep -q "^$id[[:space:]]$expected"' || fail "missing detached result: $expected"
  bash "$bin/fcc-cloud" result "$id" > "$tmp/out"
  grep -qx "exit=$code" "$tmp/out" && grep -qx said "$tmp/out" || fail "result $code: $(cat "$tmp/out")"
  run true; [[ -f $cloud/$id/state ]] || fail "a detached result is not kept"
  bash "$bin/fcc-cloud" clean "$id" && [[ ! -d $cloud/$id ]] || fail "cleaning a detached result"
done
run --detach 'sleep 60'; [[ $rc == 0 ]] || fail "detached: $rc $(cat "$tmp/err")"
read -r mode id head url < "$tmp/out"
expired=$cloud/$id
sed -i "s/^started=.*/started=$(($(date +%s) - 3600))/" "$expired/job"; echo 0 > "$expired/.polled"
FCC_CLOUD_TESTS=1 run true; [[ $rc == 0 ]] || fail "an expired detached test holds its place: $rc $(cat "$tmp/err")"
[[ -f $expired/job && $(cat "$expired/.polled") == 0 ]] || fail "an expired detached test is gone before a day, or still asked for"
sed -i 's/^started=.*/started=1/' "$expired/job"
run true; soon '[[ ! -d $expired ]]' || fail "a detached test stays after a day"
soon only_hosts || fail "a detached test left something"
close_hosts
echo "ok: detached tests go on without their caller"
