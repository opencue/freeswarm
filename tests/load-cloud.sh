#!/usr/bin/env bash
# A `claude` row of a swarm goes to the cloud when this computer is overloaded, and the HUD says why.
# Claude is a fake and GitHub a local repository: no network, no model.
set -euo pipefail
export FCC_CLOUD_CREW=1   # a session for each job; those that share a machine: cloud-crew.sh
bin=$(realpath "$(dirname "$0")/../bin"); worker=$bin/fcc-worker
tmp=$(mktemp -d)
cleanup() { FCC_WORKER_DIR="$tmp/jobs" "$worker" stop all > /dev/null 2>&1 || :; rm -rf -- "$tmp"; }
trap cleanup EXIT
export FCC_GALLERY=off; unset FCC_GALLERY_DIR FCC_HOME FCC_HUD_ALL FCC_LOAD_CLOUD FCC_CLAUDE_MODEL FCC_CLOUD_MODEL FCC_MAX_LOAD_PER_CPU FCC_SERVER_WORKER
export PATH="$tmp:$(getconf PATH)" HOME=$tmp FCC_WORKER_DIR="$tmp/jobs" FCC_BIN_DIR="$bin" FCC_SESSION_ID=test FCC_SERVER_POLL=0 FCC_LANG=en
export GIT_CONFIG_GLOBAL="$tmp/gitconfig" FCC_CLAUDE_BIN="$tmp/claude" FCC_CLOUD_ANY_REMOTE=1 FCC_CLOUD_PUMP=1 FAKE=$tmp
export FCC_PROC_LOADAVG="$tmp/loadavg" FCC_NPROC=4 FCC_PROC_MEMINFO="$tmp/meminfo" FCC_LOAD_WAIT_MAX=1
unset CLAUDE_CONFIG_DIR TMUX TMUX_PANE CODEX_THREAD_ID FCC_CLOUD_MAX FCC_CLOUD_LEAN ANTHROPIC_API_KEY
mkdir -p "$tmp/jobs/.cloud" "$tmp/.claude-accounts/work"; echo 9 > "$tmp/jobs/.cloud/.max"
echo x > "$tmp/.claude-accounts/work/.credentials.json"
ln -s /bin/true "$tmp/systemctl"; ln -s /bin/false "$tmp/systemd-run"; ln -s /bin/true "$tmp/tmux"
printf '[user]\n name = t\n email = t@t\n[init]\n defaultBranch = main\n' > "$tmp/gitconfig"
fail() { echo "FAIL: $*"; exit 1; }
busy() { echo '40.0 40.0 40.0 1/1 1' > "$tmp/loadavg"; }
calm() { echo '0.1 0.1 0.1 1/1 1' > "$tmp/loadavg"; }
ram() { echo "MemAvailable: $(($1 * 1024)) kB" > "$tmp/meminfo"; }
calm; ram 64000

cat > "$tmp/claude" <<'STUB'
#!/usr/bin/env bash
if [ "$1" = -p ]; then cat > /dev/null; echo '{"type":"result","subtype":"success","is_error":false,"result":"ok"}'; exit; fi
printf '%s\n' "$*" >> "$FAKE/briefs"
echo "View: https://claude.ai/code/session_01Fake$RANDOM?from=cli"
STUB
chmod +x "$tmp/claude"
# Only asked whether it can: no check is run here.
printf '#!/bin/sh\necho --ro-bind-fd\n' > "$tmp/bwrap"; chmod +x "$tmp/bwrap"
git init -q --bare "$tmp/hub.git"
repo=$tmp/repo; git init -q "$repo"; cd "$repo"
echo one > file; git add -A; git commit -qm first; git remote add origin "$tmp/hub.git"; git push -q origin main
trust() { printf '{"hasCompletedOnboarding":true,"oauthAccount":{"accountUuid":"a"},"projects":{"%s":{"hasTrustDialogAccepted":%s}}}' "$repo" "$1" > "$tmp/.claude.json"; }
trust true

swarm() { rc=0; "$worker" swarm -f "$tmp/tasks" "$@" > "$tmp/out" 2> "$tmp/err" || rc=$?; }
row() { echo "$1 | $2 | $repo | ${3:-read} | look it up" > "$tmp/tasks"; }
went() {  # KIND NAME WHAT: the swarm started the row as KIND
  [[ $rc == 0 ]] && grep -Eq "^$1 +$2 " "$tmp/out" || fail "$3 ($rc): $(cat "$tmp/out" "$tmp/err")"
}
record() { cat "$tmp/jobs/.server/"*"-$1-"????; }
model() { record "$1" | sed -n 's/^model=//p'; }

row claude calm; swarm; went claude calm "not overloaded"; ! grep -q overloaded "$tmp/err" || fail "a note without overload"

busy
row claude moved; swarm; went cloud moved "CPU overload"
grep -qx 'note: moved: this computer is overloaded (CPU load), so it goes to the cloud' "$tmp/err" || fail "note: $(cat "$tmp/err")"
record moved | grep -qx moved=load || fail "record: $(record moved)"
[[ $(model moved) == sonnet ]] || fail "model: $(model moved)"
row claude haiku; FCC_CLAUDE_MODEL=haiku FCC_CLOUD_MODEL=opus swarm; went cloud haiku "model"
[[ $(model haiku) == haiku ]] || fail "not the model of a local claude row: $(model haiku)"
row cloud asked; swarm; ! record asked | grep -q '^moved=' || fail "a cloud row is not a moved one"

calm; ram 100
row claude memory; swarm; went cloud memory "memory overload"
grep -q '(memory)' "$tmp/err" || fail "cause: $(cat "$tmp/err")"
ram 64000; busy
echo 'ok: an overloaded computer sends a claude row to the cloud'

echo new > "$repo/untracked"; row claude dirty; swarm; went claude dirty "dirty tree"; rm "$repo/untracked"
trust false; row claude refused; swarm; went claude refused "doctor refuses"; trust true
row claude checked write; swarm -c true; went claude checked "a row with a check"
row claude writes write; swarm; went claude writes "a row that writes: its changes would stay a patch"
for what in 'sum up /etc/hostname' 'read ~/notes.txt' 'open ./secret' 'look at http://localhost:3000'; do
  printf 'claude | local | %s | read | %s\n' "$repo" "$what" > "$tmp/tasks"; swarm; went claude local "a task that needs this computer: $what"
done
printf 'claude | inside | %s | read | compare src/a.ts and/or docs\n' "$repo" > "$tmp/tasks"; swarm; went cloud inside "paths of the repository"
row claude reads; swarm -c true; went cloud reads "a read row loses no check"
! grep -q -- '-c is not used' "$tmp/err" || fail "a note about -c for a read row"
row claude off; FCC_LOAD_CLOUD=0 swarm; went claude off "switched off"; ! grep -q overloaded "$tmp/err" || fail "a note although off"
printf 'claude | after | %s | read | say what AFTER: means\n' "$repo" > "$tmp/tasks"; swarm; went claude after "a task that names AFTER:"
echo 'ok: what cannot go stays here'

printf 'claude | one | %s | read | q\nwork | two | %s | read | q\nfree | three | %s | read | q\ndesign | four | %s | read | q\n' \
  "$repo" "$repo" "$repo" "$repo" > "$tmp/tasks"
before=$(ls "$tmp/jobs" "$tmp/jobs/.server")
swarm --plan; [[ $rc == 0 ]] || fail "--plan ($rc): $(cat "$tmp/err")"
[[ $(grep -c 'overloaded' "$tmp/err") == 1 ]] && grep -qx 'note: one: this computer is overloaded (CPU load), so it would go to the cloud' "$tmp/err" ||
  fail "only the claude row moves: $(cat "$tmp/err")"
[[ $(ls "$tmp/jobs" "$tmp/jobs/.server") == "$before" ]] || fail "--plan started something"
echo 'ok: --plan shows it; account, free and design rows stay'

# `any` without the cloud: an overloaded CPU is no room here either.
( source <(sed -n '/^host_busy() {/,/^}/p; /^room_here() {/,/^}/p' "$worker"); adaptive_ram() { return 1; }
  if room_here 0; then fail "room on an overloaded CPU"; fi
  calm; room_here 0 || fail "no room on a calm computer" )

hud() { echo '{"session_id":"test"}' | FCC_LANG=$1 COLUMNS=200 "$bin/claude-fcc-hud"; }
hud en > "$tmp/hud"; grep -q 'this computer is overloaded, so in the cloud · ' "$tmp/hud" || fail "HUD: $(cat "$tmp/hud")"
hud hu > "$tmp/hud"; grep -q 'a gép túlterhelt, ezért a felhőben · ' "$tmp/hud" || fail "HUD in Hungarian: $(cat "$tmp/hud")"
# A worker of this computer that waits for the load says so.
wait=$tmp/jobs/0101-000000-waits-0001; mkdir "$wait"; date +%s > "$wait/queued"; echo $$ > "$wait/pid"
printf 'name=waits\nsession=test\nkind=task\nmodel=claude\nstarted=%s\nwaiting_reason=host-load\n' "$(date +%s)" > "$wait/meta"
hud en > "$tmp/hud"; grep -q 'CPU load' "$tmp/hud" || fail "HUD of a waiting worker: $(cat "$tmp/hud")"
rm -rf -- "$wait"
echo 'ok: the HUD says why'
