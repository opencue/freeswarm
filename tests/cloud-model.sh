#!/usr/bin/env bash
# Rows that ask for Opus are read once more before they start: what Sonnet can do goes to Sonnet. Claude is a fake that judges by a word in
# the task, GitHub a local repository: no network, no model.
set -euo pipefail
bin=$(realpath "$(dirname "$0")/../bin") worker=$bin/fcc-worker tmp=$(mktemp -d)
trap 'rm -f "$tmp"/jobs/.cloud/*/queued; sleep 2; rm -rf -- "$tmp"' EXIT
export FCC_GALLERY=off; unset FCC_GALLERY_DIR FCC_HOME FCC_OPUS_JUDGE FCC_JUDGE_MODEL FCC_OPUS_REASON
export PATH="$tmp:$(getconf PATH)" HOME=$tmp FCC_WORKER_DIR="$tmp/jobs" FCC_BIN_DIR="$bin" FCC_SESSION_ID=test FCC_SERVER_POLL=0 FCC_LANG=en FCC_CLOUD_CREW=1
export GIT_CONFIG_GLOBAL="$tmp/gitconfig" FCC_CLAUDE_BIN="$tmp/claude" FCC_CLOUD_ANY_REMOTE=1 FCC_CLOUD_PUMP=1 FCC_CLOUD_SESSIONS=90 FAKE=$tmp
unset CLAUDE_CONFIG_DIR TMUX TMUX_PANE FCC_CLOUD_MODEL FCC_CLOUD_MAX FCC_CLOUD_LEAN CODEX_THREAD_ID
printf '[user]\n name = t\n email = t@t\n[init]\n defaultBranch = main\n' > "$tmp/gitconfig"
fail() { echo "FAIL: $*"; exit 1; }
cat > "$tmp/claude" <<'STUB'
#!/usr/bin/env bash
if [ "$1" = -p ]; then
  echo "$*" | head -n 1 >> "$FAKE/asked"; [ ! -e "$FAKE/mute" ] || { echo "Not signed in"; exit 1; }
  python3 -I -c 'import re, sys
for n, text in re.findall(r"<job number=(\d+) access=\w+>\n(.*?)\n</job>", sys.stdin.read(), re.S):
    word = re.search(r"SAY-(\w+)", text)
    if word: print(f"{n}: {word[1]}; the part that decides \033[31m{n}")'
  exit
fi
echo "View: https://claude.ai/code/session_01Fake$RANDOM$RANDOM?from=cli"
STUB
chmod +x "$tmp/claude"
git init -q --bare "$tmp/hub.git"; repo=$tmp/repo; git init -q "$repo"; cd "$repo"
echo one > file; git add -A; git commit -qm first; git remote add origin "$tmp/hub.git"; git push -q origin main
printf '{"hasCompletedOnboarding":true,"oauthAccount":{"accountUuid":"a"},"projects":{"%s":{"hasTrustDialogAccepted":true}}}' "$repo" > "$tmp/.claude.json"
model() { sed -n 's/^model=//p' "$tmp"/jobs/.cloud/*-"$1"-*/job | tail -n 1; }   # NAME
swarm() {  # NAME:TEXT...
  local one; for one in "$@"; do printf 'cloud:opus | %s | %s | write | do it %s. MODEL: opus, because %s. Test it\n' "${one%%:*}" "$repo" "${one#*:}" "${WHY:-of money}"; done > "$tmp/rows"
  "$worker" swarm -f "$tmp/rows" > "$tmp/out" 2>&1 || fail "the swarm: $(cat "$tmp/out")"
}
is() { [[ $(model "$1") == "$2" ]] || fail "$1 runs with $(model "$1"), not $2: $(cat "$tmp/out")"; }

swarm need:SAY-opus plain:SAY-sonnet maybe:SAY-either odd:nothing
is need opus; is plain sonnet; is maybe opus; is odd opus
grep -q 'plain: Sonnet is enough, not Opus (the part that decides' "$tmp/out" && ! grep -q $'\033' "$tmp/out" && [[ $(grep -c 'Sonnet is enough' "$tmp/out") == 1 ]] || fail "what it says: $(cat "$tmp/out")"
[[ $(grep -c . "$tmp/asked") == 1 && $(grep -c ' sonnet plain' "$tmp/jobs/.models") == 1 ]] || fail "asked more than once, or not kept: $(cat "$tmp/jobs/.models")"
id=$(basename "$(ls -d "$tmp"/jobs/.cloud/*-plain-*)"); "$worker" result "$id" > "$tmp/out" 2>&1 || true
grep -q 'though Opus was asked for: .*because Sonnet failed on it' "$tmp/out" && ! grep -q 'model: opus' "$tmp/out" || fail "the way back: $(cat "$tmp/out")"
echo "ok: what Sonnet can do goes to Sonnet"

: > "$tmp/asked"; WHY='Sonnet failed on it' swarm again:SAY-sonnet; is again opus; WHY='the owner asked for Opus' swarm wish:SAY-sonnet; is wish opus
FCC_OPUS_JUDGE=0 swarm off:SAY-sonnet; is off opus; [[ ! -s $tmp/asked ]] || fail "asked for nothing"
"$worker" swarm --plan -f "$tmp/rows" > "$tmp/out" 2>&1 && grep -q "nothing was started" "$tmp/out" && [[ ! -s $tmp/asked ]] || fail "a plan alone asked: $(cat "$tmp/out")"
touch "$tmp/mute"; swarm quiet:SAY-sonnet; is quiet opus; grep -q "no answer to whether Opus is needed" "$tmp/out" || fail "nobody says that the judge is mute"; rm "$tmp/mute"
# A dangerous line in the middle of a long task is seen, and an answer without a reason takes nothing from the next one.
swarm long:"$(printf 'x%.0s' $(seq 9000)) SAY-opus $(printf 'y%.0s' $(seq 9000))"; is long opus; grep -q ' 3 opus long' "$tmp/jobs/.models" || fail "the middle was not read"
[[ $(stat -c %a "$tmp/jobs/.models") == 600 ]] || fail "others may read it"
# Options behind the access are options, not tools: the row still writes.
printf 'cloud | later | %s | write , time=777 , priority= low | do it\ncloud | now | %s | read | look\n' "$repo" "$repo" > "$tmp/rows"; "$worker" swarm -f "$tmp/rows" > "$tmp/out" 2>&1 || fail "options: $(cat "$tmp/out")"
for line in access=write time=777 priority=low; do grep -qx "$line" "$tmp"/jobs/.cloud/*-later-*/job || fail "not $line: $(cat "$tmp"/jobs/.cloud/*-later-*/job)"; done
sed -i 's/priority= low/priority=low soon/' "$tmp/rows"; ! "$worker" swarm -f "$tmp/rows" > "$tmp/out" 2>&1 && grep -q 'priority= takes' "$tmp/out" || fail "a wrong priority: $(cat "$tmp/out")"
echo "ok: what is decided stays, and so does a row without an answer"

# Three quarters of the week's plan used after half of it: also a mere design decision goes to Sonnet, and the swarm says when it will be used up.
account=$(sed -n 's/^account=//p' "$tmp/jobs/.cloud/$id/job" | tail -n 1); mkdir -p "$tmp/jobs/.cloud/.plan"
echo "5 $(($(date +%s) + 3600)) 75 $(($(date +%s) + 302400))" > "$tmp/jobs/.cloud/.plan/$account"
swarm tight:SAY-either hard:SAY-opus; is tight sonnet; is hard opus; grep -q '75% of the week.s plan is used; at this pace it is used up about' "$tmp/out" || fail "no word about the plan: $(cat "$tmp/out")"
echo "ok: a plan that runs out saves Opus"
