#!/usr/bin/env bash
# No account or network needed.
set -euo pipefail
tool=$(realpath "$(dirname "$0")/../bin/fcc-codex-cloud")
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cd "$tmp"
export PATH="$tmp:$PATH" FCC_WORKER_DIR="$tmp/jobs" CODEX_HOME="$tmp/home"
export OPENAI_API_KEY=no OPENAI_BASE_URL=no FCC_CODEX_CLOUD_MAX=1
unset FCC_CODEX
git init -q --bare origin
git clone -q origin repo
cd repo
git config user.name test
git config user.email test@example.org
echo old > file
git add file
git commit -qm base
git push -q origin HEAD
base=$(git rev-parse HEAD)
export base
echo new > added
printf 'a\0b' > binary
git add .
git diff --cached --binary HEAD > ../good
git commit -qm newer
cd ..
echo 'change this' > task
cat > codex <<'EOF'
#!/usr/bin/env bash
set -eu
[[ ! -v OPENAI_API_KEY && ! -v OPENAI_BASE_URL ]]
[[ $1 == exec && $2 == --cloud ]]
if [[ $3 == --env ]]; then [[ $4 == env_1 ]]; : > ../env-used; set -- "$1" "$2" "${@:5}"; fi
if [[ ${6:-} == resume ]]; then
  [[ $mode == lost && $7 == abc ]]
  echo x >> ../again
  if [[ $(wc -l < ../again) == 1 ]]; then echo 'Error: remote thread already has an active turn' >&2; exit 1; fi
  set -- "${@:1:5}" "$(<../asked)"
  mode=good
fi
if [[ $3 == resume ]]; then [[ $4 == abc && $5 == 'more work' ]]; exit; fi
[[ $3 == --json && $4 == -o && $6 == *"$base"* && $6 == *'change this'* ]]
echo '{"type":"thread.started","thread_id":"abc"}'
case $mode in
  denied) echo 'thread/start failed: permission code: 7' >&2; exit 1 ;;
  lost) echo "$6" > ../asked; echo 'Error: app-server stream disconnected: Cloud stream ended.' >&2; exit 1 ;;
  quota) echo 'rate limit reached' >&2; exit 1 ;;
  slow)
    trap 'wait; exit 143' TERM
    sleep 30 &
    echo $! > ../pid
    wait ;;
  read) [[ $6 != *BEGIN* ]]; echo reviewed > "$5"; exit ;;
esac
mark=$(awk '$2=="BEGIN"{print $1}' <<< "$6")
patch=../good
case $mode in
  empty) patch=/dev/null ;;
  bad) patch=../task ;;
  head) base=wrong ;;
esac
sum=$(sha256sum < "$patch")
[[ $mode != sum ]] || sum=wrong
{
  echo report
  echo "HEAD=$base"
  echo "SHA256=${sum%% *}"
  echo "$mark BEGIN"
  gzip -9 < "$patch" | base64 -w 76
  if [[ $mode != cut ]]; then echo "$mark END"; fi
} > "$5"
echo '{"type":"turn.completed"}'
EOF
chmod +x codex
run() {
  local mode=$1 want=$2 state=$3 rc=0
  shift 3
  mode=$mode "$tool" run -d repo -o out "$@" task 2>err || rc=$?
  [[ $rc == "$want" && $(<out/state) == "$state" ]] || { cat err; echo "$mode got $rc"; exit 1; }
  if ((rc)); then [[ ! -e out/patch && -s err ]]; fi
}
run local 1 failed
git -C repo push -q origin HEAD
git -C repo checkout -q --detach "$base"
touch repo/dirty
run dirty 1 failed
rm repo/dirty
cp repo/.git/index index
run good 0 done -a write -n sample
cmp good out/patch
[[ $(<out/report.md) == report && $(<out/thread) == abc ]]
FCC_CODEX_CLOUD_AGAIN=.1 run lost 0 done
cmp good out/patch
[[ $(wc -l < again) == 2 && $(<out/thread) == abc ]]
for m in sum cut head bad; do run "$m" 1 failed; done
run empty 0 done
[[ -f out/patch && ! -s out/patch ]]
run read 0 done -a read
[[ $(<out/report.md) == reviewed && ! -e out/patch ]]
[[ ! -e env-used ]]
git -C repo config fcc.codexEnv env_1
run read 0 done -a read
[[ -e env-used ]]
git -C repo config --unset fcc.codexEnv
run denied 77 blocked
grep -q 'Settings, Codex' err
run quota 75 blocked
run slow 124 lost -t 1
if kill -0 "$(<pid)" 2>/dev/null; then exit 1; fi
rm pid
mode=slow "$tool" run -d repo -o first task &
first=$!
for ((i=0;i<100;i++)); do [[ ! -s pid ]] || break; sleep .05; done
child=$(<pid)
mode=read "$tool" run -d repo -a read -o second task &
second=$!
sleep .5
[[ $(<second/state) == running && ! -s second/log ]]
kill "$first"
rc=0
wait "$first" || rc=$?
[[ $(<first/thread) == abc && $rc == 143 && $(<first/state) == lost ]]
if kill -0 "$child" 2>/dev/null; then exit 1; fi
wait "$second"
[[ $(<second/state) == done ]]
cmp index repo/.git/index
[[ $(git -C repo rev-parse HEAD) == "$base" && ! $(git -C repo status --porcelain) ]]
"$tool" say abc 'more work'
[[ $("$tool" quota) == 'not known' ]]
mkdir -p home/sessions/day
echo '{"payload":{"rate_limits":{"primary":{"used_percent":42,"resets_at":1700000000}}}}' > home/sessions/day/a.jsonl
[[ $("$tool" quota) == '42 % used, until 2023-'* ]]
# A worker that ran later in the home of its account knows the newer figure.
account=${FCC_WORKER_DIR:-${FCC_HOME:-$HOME/.fcc}/workers}/.codex-accounts/one/sessions/day
mkdir -p "$account"
echo '{"payload":{"rate_limits":{"primary":{"used_percent":57,"resets_at":1700000000}}}}' > "$account/b.jsonl"
touch -d '1 hour ago' home/sessions/day/a.jsonl
[[ $("$tool" quota) == '57 % used, until 2023-'* ]]
# Many newer sessions that tell nothing do not hide it.
for i in {1..40}; do echo '{}' > "$account/empty$i.jsonl"; done
[[ $("$tool" quota) == '57 % used, until 2023-'* ]]
echo ok
