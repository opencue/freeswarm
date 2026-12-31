#!/usr/bin/env bash
# The line of cloud jobs: free places are filled three at a time, before the running jobs are looked at, and GitHub is asked once for
# all open jobs, not once or twice for each. Claude is a fake and GitHub a local repository: no network, no model.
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


# A start takes a second; `peak` holds how many were under way together.
cat > "$tmp/claude" <<'STUB'
#!/usr/bin/env bash
[[ $1 != -p ]] || { echo '{"ok": true}'; exit; }
: > "$FAKE/now.$$"; ls "$FAKE" | grep -c '^now\.' >> "$FAKE/peak"; sleep 1; rm -f "$FAKE/now.$$"
[[ ! -e $FAKE/refuse ]] || { echo "Error: not signed in"; exit 1; }
echo "View: https://claude.ai/code/session_01Fake$RANDOM?from=cli"
STUB
real=$(command -v git)
cat > "$tmp/git" <<STUB
#!/usr/bin/env bash
case " \$* " in *' ls-remote '*) echo ls >> "$tmp/asked" ;; *' fetch '*) echo fetch >> "$tmp/asked" ;; esac
exec "$real" "\$@"
STUB
chmod +x "$tmp/claude" "$tmp/git"
worker=$src/fcc-worker
mkdir "$tmp/o"; git init -q --bare "$tmp/o/r.git"; repo=$tmp/repo; git init -q "$repo"; cd "$repo"
seq 1 9 > file; git add -A; git commit -qm first; git remote add origin "$tmp/o/r.git"; git push -q origin main; base=$(git rev-parse HEAD)
git -C "$tmp/o/r.git" symbolic-ref HEAD refs/heads/main
git init -q "$tmp/two"; ( cd "$tmp/two"; echo x > x; git add -A; git commit -qm x; git init -q --bare "$tmp/o/two.git"; git remote add origin "$tmp/o/two.git"; git push -q origin main )
printf '{"hasCompletedOnboarding":true,"oauthAccount":{"accountUuid":"a"},"projects":{"%s":{"hasTrustDialogAccepted":true},"%s":{"hasTrustDialogAccepted":true}}}' "$repo" "$tmp/two" > "$tmp/.claude.json"

swarm() { rc=0; "$worker" swarm -f "$tmp/tasks" > "$tmp/out" 2> "$tmp/err" || rc=$?; }
began() { grep -l '^session=' "$cloud"/*/job 2>/dev/null | wc -l; }
queued() { ls "$cloud"/*/queued 2>/dev/null | wc -l; }
idle() { pkill -f "$src/fcc-cloud _pump" || true; sleep .3; }

# One place: one runs, six wait. Then there is room for all.
echo 1 > "$cloud/.max"
for n in 1 2 3 4 5 6 7; do printf 'cloud | j%s | %s | read | look\n' "$n" "$repo"; done > "$tmp/tasks"
swarm; [[ $rc == 0 ]] || fail "the start ($rc)"
soon '[[ $(began) == 1 && $(queued) == 6 ]]' || fail "one place: $(began) began, $(queued) wait"
sleep 2; [[ $(began) == 1 ]] || fail "more than there is room for"
: > "$tmp/peak"; bash "$src/fcc-cloud" max 6 > /dev/null
soon '[[ $(began) == 6 && $(queued) == 1 ]]' || fail "six places: $(began) began, $(queued) wait"
[[ $(sort -n "$tmp/peak" | tail -n 1) == 3 ]] || fail "starts under way together: $(tr '\n' ' ' < "$tmp/peak")"
echo "ok: free places are filled three at a time, and never more than there are"

# Six are open and nothing is new: one question. An answer is still seen at once.
idle; : > "$tmp/asked"; bash "$src/fcc-cloud" status > "$tmp/out"
idle; [[ $(grep -c running "$tmp/out") == 6 ]] || fail "status: $(cat "$tmp/out")"
(( $(grep -c ls "$tmp/asked") <= 2 )) && ! grep -q fetch "$tmp/asked" || fail "asked GitHub too often: $(sort "$tmp/asked" | uniq -c)"
one=$(basename "$(dirname "$(grep -l '^session=' "$cloud"/*/job | head -n 1)")")
( git clone -q "$tmp/o/r.git" "$tmp/vm" && cd "$tmp/vm" && git checkout -qb "fcc-cloud/$one" && git commit -q --allow-empty -m "FCC-CLOUD $one done" -m report && git push -q origin HEAD ) || fail "the answer"
bash "$src/fcc-cloud" status > "$tmp/out"; [[ $(cat "$cloud/$one/state") == done ]] || fail "the answer is not seen: $(cat "$tmp/out")"
soon '[[ $(began) == 7 && $(queued) == 0 ]]' || fail "the last one did not get the place"
echo "ok: one question for all, and an answer is seen"

# A start that is refused ends its own job only.
: > "$tmp/refuse"; bash "$src/fcc-cloud" max 1 > /dev/null; printf 'cloud | bad | %s | read | look\n' "$repo" > "$tmp/tasks"; swarm
bash "$src/fcc-cloud" max 20 > /dev/null
soon 'grep -qx failed "$cloud"/*-bad-*/state 2>/dev/null' || fail "a refused start: $(cat "$cloud"/*-bad-*/state 2>/dev/null)"
[[ $(cat "$cloud"/*/state | sort | uniq -c | tr -s ' \n' ' ') == ' 1 done 1 failed ' ]] || fail "others were touched"
echo "ok: a refused start"
