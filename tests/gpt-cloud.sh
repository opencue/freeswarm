#!/usr/bin/env bash
# Real worker and helper, local origin, no account.
set -euo pipefail
worker=$(realpath "$(dirname "$0")/../bin/fcc-worker")
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cd "$tmp"
export HOME=$tmp PATH="$tmp:$(getconf PATH)" FCC_WORKER_DIR=$tmp/jobs FCC_LANG=en
export FCC_PROC_MEMINFO=$tmp/mem FCC_MIN_FREE_MB=3072 FCC_SESSION_ID=test CLAUDE_CODE_SESSION_ID=window
unset FCC_HOME FCC_BIN_DIR FREESWARM_BIN FCC_CODEX CODEX_HOME TMUX CODEX_THREAD_ID
echo 'MemAvailable: 1024 kB' > mem
ln -s /bin/false systemd-run
git init -q origin
echo old > origin/file
mkdir origin/sub
echo sub > origin/sub/file
git -C origin add .
git -C origin -c user.name=test -c user.email=test@example.org commit -qm base
git clone -q origin repo
echo new > repo/file
git -C repo diff > change
git -C repo restore file
cat > codex <<'EOF'
#!/usr/bin/env bash
set -eu
[[ $1 == exec && $2 == --cloud && $4 == -o ]]
[[ ! ${CLAUDE_CODE_SESSION_ID:-} ]]  # else the Codex HUD shows the same job a second time
case $6 in
  *slow-test*) sleep 30 ;;
  *place-test*) sleep 4; echo reviewed > "$5"; exit ;;
  *quota-test*) echo 429; exit 1 ;;
  *begun-test*) echo '{"type":"thread.started","thread_id":"a"}'; echo '{"type":"item.completed","text":"thread/start failed code: 7"}'; echo 429; exit 1 ;;
  *login-test*) echo 'Error: thread/start failed: gRPC failed; request outcome may be unknown: RpcStatus { code: 7, .. } (code -32000)'; exit 1 ;;
  *read-test*) [[ $6 != *BEGIN* ]]; echo reviewed > "$5"; exit ;;
  *dirty-test*) touch untracked ;;
  *move-test*) git -c user.name=test -c user.email=test@example.org commit -qm moved --allow-empty ;;
esac
mark=$(awk '$2=="BEGIN"{print $1}' <<< "$6")
{
  echo changed
  grep '^HEAD=' <<< "$6"
  echo "SHA256=$(sha256sum < ../change | cut -d' ' -f1)"
  echo "$mark BEGIN"
  gzip -9 < ../change | base64
  echo "$mark END"
} > "$5"
EOF
chmod +x codex
echo 'gpt-cloud | writer | repo | write | update' > tasks
for opt in --lean --codex '-F off'; do
  if "$worker" swarm -f tasks $opt; then exit 1; fi
done
if "$worker" run -e gpt-cloud -d repo -a Bash test; then exit 1; fi
[[ $("$worker" codex-quota) == 'not known' ]]
# A local worker stays queued for memory while the cloud writer finishes.
held=$(FCC_CLAUDE_BIN=/bin/false "$worker" run -m claude -d repo hold)
timeout 20 "$worker" swarm -w -f tasks
grep -qx new repo/file
# Nobody named a time: who writes gets 90 minutes, who reads 30. A named time stays.
seconds() { sed -n 's/^timeout=//p' "$FCC_WORKER_DIR"/*"-$1-"*/meta; }
[[ $(seconds writer) == 5400 && $(sed -n 's/^timeout=//p' "$FCC_WORKER_DIR/$held/meta") == 1800 ]]
named=$(FCC_CLAUDE_BIN=/bin/false "$worker" run -m claude -n named -a write -t 700 -d repo hold)
[[ $(sed -n 's/^timeout=//p' "$FCC_WORKER_DIR/$named/meta") == 700 ]]
grep -q '^waiting_reason=low memory' "$FCC_WORKER_DIR/$held/meta"
[[ -f $FCC_WORKER_DIR/$held/queued ]]
"$worker" stop "$held"; "$worker" stop "$named"
git -C repo diff --cached --exit-code
git -C repo restore file
run() {
  id=$("$worker" run -e gpt-cloud -d repo -a "$1" -t "${4:-30}" "$2-test")
  w=$FCC_WORKER_DIR/$id
  for _ in {1..100}; do [[ ! -s $w/exit ]] || break; sleep .1; done
  [[ $(cat "$w/exit") == "$3" ]]
}
run read read 0
"$worker" result "$id" | grep reviewed
run read slow 124 1
run read quota 75
run read login 77
"$worker" status | grep "quota or rate limit"
FCC_LANG=hu "$worker" status | grep kvóta
"$worker" status | grep GitHub
# With a saved Codex login the task goes on here. Other failures of the cloud do not.
mkdir -p saved/.codex
cat > accounts-stub <<'PY'
import os, sys
if sys.argv[1] == 'pick': print('ok codex:me 1')
elif sys.argv[1] == 'home': print(os.environ['HOME'] + '/saved/.codex')
PY
mkdir helpers
for file in "$(dirname "$worker")"/*; do ln -s "$file" helpers/; done
rm helpers/fcc-accounts
cp accounts-stub helpers/fcc-accounts
cat > local-codex <<'EOF'
#!/usr/bin/env bash
echo "$CODEX_HOME" > "$HOME/local-home"
echo '{"type":"item.completed","item":{"type":"command_execution","command":"true","exit_code":0,"status":"completed"}}'
echo '{"type":"item.completed","item":{"type":"agent_message","text":"done here"}}'
echo '{"type":"turn.completed","usage":{"input_tokens":1,"output_tokens":1}}'
while (( $# )); do [[ $1 != -o ]] || echo 'done here' > "$2"; shift; done
EOF
chmod +x local-codex
export FCC_BIN_DIR=$tmp/helpers FCC_CODEX_BIN=$tmp/local-codex FCC_CLAUDE_BIN=/bin/false
echo 'MemAvailable: 64000000 kB' > mem
run read login 0
grep -q 'saved/.codex' local-home
"$worker" result "$id" | grep 'done here'
# A retry of it starts here at once.
rm local-home
id=$("$worker" retry "$id")
w=$FCC_WORKER_DIR/$id
for _ in {1..100}; do [[ ! -s $w/exit ]] || break; sleep .1; done
[[ $(cat "$w/exit") == 0 && ! -e $w/cloud.json && -e local-home ]]
rm local-home
run read quota 75
run read begun 75
[[ ! -e local-home ]]
unset FCC_BIN_DIR FCC_CODEX_BIN FCC_CLAUDE_BIN
echo 'MemAvailable: 1024 kB' > mem
for mode in dirty move; do
  run write "$mode" 1
  cmp change "$w/patch"
  "$worker" result "$id" | grep -F "$w/patch"
  grep -qx old repo/file
  rm -f repo/untracked
done
# A patch of a task in a folder stays in that folder.
git -C repo reset -q --hard origin/HEAD   # the run before has committed
id=$("$worker" run -e gpt-cloud -d repo/sub -a write -t 30 outside)
w=$FCC_WORKER_DIR/$id
for _ in {1..100}; do [[ ! -s $w/exit ]] || break; sleep .1; done
[[ $(cat "$w/exit") == 1 ]]
grep -q '^outside sub/' "$w/stderr.log"
grep -qx old repo/file
sed 's#\([ab]\)/file#\1/sub/file#g; s/^-old/-sub/' change > inner
git -C repo apply --check ../inner
mv change outer
git -C repo apply ../inner
git -C repo diff > change
git -C repo restore .
id=$("$worker" run -e gpt-cloud -d repo/sub -a write -t 30 inside)
w=$FCC_WORKER_DIR/$id
for _ in {1..100}; do [[ ! -s $w/exit ]] || break; sleep .1; done
[[ $(cat "$w/exit") == 0 ]]
grep -qx new repo/sub/file
git -C repo restore .
# Waiting for a place takes nothing from the time of the task.
export FCC_CODEX_CLOUD_MAX=1
a=$("$worker" run -e gpt-cloud -d repo -a read -t 6 place-test)
b=$("$worker" run -e gpt-cloud -d repo -a read -t 6 place-test)
for id in "$a" "$b"; do
  w=$FCC_WORKER_DIR/$id
  for _ in {1..200}; do [[ ! -s $w/exit ]] || break; sleep .1; done
  [[ $(cat "$w/exit") == 0 ]]
done
echo ok
