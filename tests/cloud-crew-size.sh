#!/usr/bin/env bash
# How many jobs share a machine is decided at each start: by the line, the free places, the length of the jobs and the plan. Claude is a fake
# and GitHub a local repository: no network, no model.
set -euo pipefail
src=$(realpath "$(dirname "$0")/../bin")
tmp=$(mktemp -d)
cp -r "$src" "$tmp/bin"; src=$tmp/bin
# With nothing left in the line, the loops of this test end by themselves.
trap 'rm -f "$tmp"/jobs*/.cloud/*/queued; sleep 3; rm -rf -- "$tmp"' EXIT
export FCC_GALLERY=off; unset FCC_GALLERY_DIR FCC_HOME FCC_LOOP_ID FCC_HUD_ALL FCC_CLOUD_STUCK FCC_CLOUD_BEGIN FCC_CLOUD_STARTS FCC_CLOUD_END FCC_CLOUD_RESTART FCC_CLOUD_REUSE FCC_CLOUD_CREW FCC_CLOUD_HELPER CLAUDE_PROJECT_DIR
export PATH="$tmp:$(getconf PATH)" HOME=$tmp FCC_BIN_DIR="$src" FCC_SESSION_ID=test FCC_SERVER_POLL=0 FCC_LANG=en
export GIT_CONFIG_GLOBAL="$tmp/gitconfig" FCC_CLAUDE_BIN="$tmp/claude" FCC_CLOUD_ANY_REMOTE=1 FCC_CLOUD_PUMP=1 FCC_CLOUD_SESSIONS=30 FAKE=$tmp
unset CLAUDE_CONFIG_DIR TMUX TMUX_PANE FCC_CLOUD_MODEL FCC_CLOUD_MAX FCC_CLOUD_LEAN FCC_CLOUD_STEPS FCC_CLOUD_ROUNDS CODEX_THREAD_ID
printf '[user]\n name = t\n email = t@t\n[init]\n defaultBranch = main\n' > "$tmp/gitconfig"
fail() { echo "FAIL: $*"; exit 1; }
soon() { for _ in $(seq 200); do ! eval "$1" || return 0; sleep .1; done; return 1; }
cat > "$tmp/claude" <<'STUB'
#!/usr/bin/env bash
if [[ $1 == -p ]]; then echo '{"ok": true}'; exit; fi
echo x >> "$FAKE/opened"
echo "View: https://claude.ai/code/session_01Fake$RANDOM$RANDOM?from=cli"
STUB
chmod +x "$tmp/claude"
hub=$tmp/hub.git; git init -q --bare "$hub"; repo=$tmp/repo; git init -q "$repo"; cd "$repo"
echo one > file; git add -A; git commit -qm first; git remote add origin "$hub"; git push -q origin main
printf '{"hasCompletedOnboarding":true,"oauthAccount":{"accountUuid":"a"},"projects":{"%s":{"hasTrustDialogAccepted":true}}}' "$repo" > "$tmp/.claude.json"
echo "look at it" > "$tmp/task.md"

last() { sed -n "s/^$2=//p" "$cloud/$1/job" | tail -n 1; }
start() {  # NAME SECONDS → id
  printf '%s | write,time=%s | @task.md\n' "$1" "$2" > "$tmp/row"
  bash "$src/fcc-cloud" swarm -f "$tmp/row" 2> "$tmp/err" || fail "start: $(cat "$tmp/err")"
}
places() { echo "$1" > "$cloud/.max.new"; mv "$cloud/.max.new" "$cloud/.max"; }  # JOBS that may run at once
started() { local id n=0; for id in "${ids[@]}"; do [[ -z $(last "$id" session) ]] || n=$((n + 1)); done; echo "$n"; }
# One job holds the only place while WAITING others line up. Then FREE places open: SIZES are the jobs of each new machine, the largest first,
# and LEFT of them still wait. WEEK: the percent of the plan's week that is used, as .plan/ACCOUNT says.
check() {  # NAME WAITING SECONDS FREE SIZES LEFT [WEEK]
  local name=$1 waiting=$2 secs=$3 free=$4 sizes=$5 left=$6 week=${7:-} id n first other crew got="" queued=0
  export FCC_WORKER_DIR="$tmp/jobs-$name"; cloud=$FCC_WORKER_DIR/.cloud; mkdir -p "$cloud"; places 1; : > "$tmp/opened"
  first=$(start hold 900); [[ -n $(last "$first" session) ]] || fail "$name: the first job did not start"
  ids=(); for n in $(seq "$waiting"); do id=$(start "j$n" "$secs"); ids+=("$id"); done
  for id in "${ids[@]}"; do [[ -e $cloud/$id/queued ]] || fail "$name: $id does not wait"; done
  if [[ -n $week ]]; then
    mkdir -p "$cloud/.plan"; echo "0 $(($(date +%s) + 3600)) $week $(($(date +%s) + 86400))" > "$cloud/.plan/$(last "$first" account)"
  fi
  places $((1 + free)); bash "$src/fcc-cloud" status > /dev/null 2>&1
  soon '(( $(started) == waiting - left ))' || fail "$name: $(started) of $waiting started, not $((waiting - left))"
  sleep 2.5   # two more rounds of the loop: nothing else may start
  # A line for each job that started: its session and the crew it is noted in.
  got=$(for id in "${ids[@]}"; do [[ -z $(last "$id" session) ]] || echo "$(last "$id" session) $(last "$id" crew)"; done | sort | uniq -c | awk '{ print $1 }' | sort -rn | xargs)
  for id in "${ids[@]}"; do [[ ! -e $cloud/$id/queued ]] || queued=$((queued + 1)); done
  [[ $got == "$sizes" && $queued == "$left" ]] || fail "$name: machines of '$got' jobs, not '$sizes'; $queued wait, not $left"
  [[ $(wc -l < "$tmp/opened") == $((1 + $(wc -w <<< "$sizes"))) ]] || fail "$name: $(wc -l < "$tmp/opened") sessions opened"
  # A job alone is noted in no crew; those that share are noted in the crew of one of them, who lists the others.
  for id in "${ids[@]}"; do
    [[ -n $(last "$id" session) ]] || continue
    crew=$(last "$id" crew); n=0
    for other in "${ids[@]}"; do [[ $(last "$other" session) != "$(last "$id" session)" ]] || n=$((n + 1)); done
    if (( n == 1 )); then [[ -z $crew ]] || fail "$name: $id is alone and noted in a crew"
    else [[ -n $crew && $(last "$crew" session) == "$(last "$id" session)" && $(wc -w <<< "$(last "$crew" mates)") == $((n - 1)) ]] || fail "$name: the crew of $id"; fi
  done
  rm -f "$cloud"/*/queued
  echo "ok: $name"
}

#     NAME   WAITING SECONDS FREE SIZES     LEFT WEEK
check short        9     900    1 "8"          1
check long         5    5400    1 "4"          1
check week         9     900    1 "3"          6   85
check even         6     900    3 "2 2 2"      0
check room         6     900    6 "1 1 1 1 1 1" 0
