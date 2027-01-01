#!/usr/bin/env bash
# Real worker and helper, local origin, no account.
set -euo pipefail
worker=$(realpath "$(dirname "$0")/../bin/fcc-worker")
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cd "$tmp"
export HOME=$tmp PATH="$tmp:$(getconf PATH)" FCC_WORKER_DIR=$tmp/jobs FCC_LANG=en
export FCC_PROC_MEMINFO=$tmp/mem FCC_MIN_FREE_MB=3072 FCC_SESSION_ID=test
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
case $6 in
  *slow-test*) sleep 30 ;;
  *place-test*) sleep 4; echo reviewed > "$5"; exit ;;
  *quota-test*) echo 429; exit 1 ;;
  *login-test*) echo 'thread/start failed code: 7'; exit 1 ;;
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
grep -q '^waiting_reason=low memory' "$FCC_WORKER_DIR/$held/meta"
[[ -f $FCC_WORKER_DIR/$held/queued ]]
"$worker" stop "$held"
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
