#!/usr/bin/env bash
# No provider, real user config or running service needed.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
socket="$tmp/tmux.sock"
cleanup() {
  if [[ -S $socket ]]; then tmux -S "$socket" kill-server 2>/dev/null || :; fi
  rm -rf -- "$tmp"
}
trap cleanup EXIT
export HOME=$tmp FCC_BIN_DIR="$tmp/bin" CLAUDE_CONFIG_DIR="$tmp/claude" FCC_CLAUDE_BIN=/bin/true
unset FCC_SESSION_ID CLAUDE_CODE_SESSION_ID CODEX_THREAD_ID TMUX TMUX_PANE OMX_SESSION_ID
unset FCC_WORKER_DIR FCC_DIAG_CACHE FCC_URL FCC_HOME FREESWARM_BIN FCC_HUD_CLIENT_PID
export FCC_LANG=en
skill="$HOME/.agents/skills/free-swarm"
mkdir -p "$FCC_BIN_DIR" "$skill"
echo keep > "$skill/SKILL.md"
echo original > "$FCC_BIN_DIR/fcc-worker"
if ./install.sh --link-only --codex >"$tmp/install" 2>&1; then exit 1; fi
grep -qx keep "$skill/SKILL.md"
grep -qx original "$FCC_BIN_DIR/fcc-worker"
mv "$skill" "$tmp/preserved"
mkdir "$FCC_BIN_DIR/codex-free-swarm"
if ./install.sh --link-only --codex >"$tmp/install" 2>&1; then exit 1; fi
[[ ! -L $FCC_BIN_DIR/fcc-worker && ! -e $FCC_BIN_DIR/fcc-diag && ! -e $skill ]]
rmdir "$FCC_BIN_DIR/codex-free-swarm"
# A late link failure must restore the pre-existing command as well.
mkdir "$tmp/fault"
cat > "$tmp/fault/mv" <<'STUB'
#!/usr/bin/env bash
if [[ ${!#} == "$FCC_BIN_DIR/codex-free-swarm" ]]; then
  if flock -n "$FCC_BIN_DIR" true; then touch "$HOME/unlocked"; fi
  [[ ! -L $FCC_BIN_DIR/fcc-worker ]] || touch "$HOME/replaced"
  exit 1
fi
exec /bin/mv "$@"
STUB
chmod +x "$tmp/fault/mv"
if PATH="$tmp/fault:$PATH" ./install.sh --link-only --codex >"$tmp/install" 2>&1; then exit 1; fi
[[ -f $HOME/replaced ]]
grep -qx original "$FCC_BIN_DIR/fcc-worker"
[[ ! -L $FCC_BIN_DIR/fcc-worker && ! -e $FCC_BIN_DIR/fcc-diag && ! -e $skill ]]
./install.sh --link-only --codex >"$tmp/concurrent" & install_pid=$!
./install.sh --link-only --codex
wait "$install_pid"
[[ $skill -ef skills/free-swarm && $FCC_BIN_DIR/codex-free-swarm -ef bin/codex-free-swarm ]]
grep -qx original "$FCC_BIN_DIR"/fcc-worker.bak-*
[[ ! -e $HOME/.fcc && ! -e $HOME/.config/systemd && ! -e $CLAUDE_CONFIG_DIR ]]

# Test the installed launcher's own argument handling, not a copy from PATH.
file="$tmp/tasks file"
echo "free | first | $PWD | read | example" > "$file"
if "$FCC_BIN_DIR/codex-free-swarm" "$file" 2>"$tmp/error"; then exit 1; fi
grep -q FCC_SESSION_ID "$tmp/error"
export CODEX_THREAD_ID=thread-one CLAUDE_CODE_SESSION_ID=wrong FCC_SESSION_ID=wrong
echo "claude | paid | $PWD | read | example" >> "$file"
if "$FCC_BIN_DIR/codex-free-swarm" "$file" 2>"$tmp/error"; then exit 1; fi
grep -q 'claude is not allowed' "$tmp/error"
! compgen -G "$HOME/.fcc/workers/*-first-*" >/dev/null || exit 1

# Give a private test copy a stub sibling, exercising CLI quoting and HUD lifetime.
mkdir "$tmp/cli"
cp bin/codex-free-swarm "$tmp/cli/"
cat > "$tmp/cli/fcc-worker" <<'STUB'
#!/usr/bin/env bash
set -eu
if [[ $1 == hud ]]; then
  [[ $2 == --watch && $FCC_SESSION_ID == thread-one ]] || exit 1
  echo 'FCC swarm'; touch "$HOME/watching"; exec sleep 15
fi
[[ $FCC_SESSION_ID == thread-one && $1 == swarm && $2 == --lean && $# == 6 ]]
[[ $3 == -f && $4 == "$HOME/tasks file" && $5 == -c && $6 == 'echo "hello world"' ]]
if [[ -n ${TMUX:-} ]]; then
  for _ in {1..50}; do [[ -f $HOME/watching ]] && break; sleep .1; done
  [[ -f $HOME/watching ]]
  leader=$(tmux display-message -pt "$TMUX_PANE" '#{pane_bottom}')
  hud=$(tmux list-panes -F '#{pane_top} #{pane_start_command}' | awk '/fcc-worker hud --watch/{print $1}')
  [[ -n $hud && $hud -gt $leader ]]
fi
exit 3
STUB
chmod +x "$tmp/cli/fcc-worker"
run_check() {
  local rv=0
  "$tmp/cli/codex-free-swarm" -c 'echo "hello world"' "$file" || rv=$?
  [[ $rv == 3 ]]
}
run_check
if command -v tmux >/dev/null; then
  export PATH="$(getconf PATH):$PATH"
  TMUX_PANE=$(tmux -S "$socket" -f /dev/null new-session -dP -x 120 -y 80 -F '#{pane_id}' 'sleep 60')
  export TMUX_PANE TMUX="$socket,1,0"
  cli="$tmp/cli/codex-free-swarm"
  before=$(tmux list-panes -F '#{pane_id} #{pane_height} #{pane_active}')
  run_check
  # A failed batch must not tear down the pane. Re-opening reuses it.
  monitor=$("$cli" hud status)
  [[ $monitor == %* && $("$cli" hud) == "$monitor" ]]
  run_check
  [[ $("$cli" hud status) == "$monitor" ]]
  "$cli" hud close
  [[ $(tmux list-panes -F '#{pane_id} #{pane_height} #{pane_active}') == "$before" ]]
  # With another session below us, keep the OMX strip immediately after
  # Codex and put the monitor below both, without resizing that neighbour.
  export OMX_SESSION_ID=test
  other=$(tmux split-window -d -v -l 38 -t "$TMUX_PANE" -P -F '#{pane_id}' 'sleep 60')
  tmux split-window -d -v -l 2 -t "$TMUX_PANE" 'sleep 60 # omx hud'
  tmux split-window -d -v -l 2 -t "$other" 'sleep 60 # omx hud'
  before=$(tmux list-panes -F '#{pane_id} #{pane_height} #{pane_active}')
  rm "$HOME/watching"
  run_check
  "$cli" hud close
  [[ $(tmux list-panes -F '#{pane_id} #{pane_height} #{pane_active}') == "$before" ]]
  # Two Codex panes in a single window, including concurrent opens, idle
  # redraws, independent session filters and loss of one watcher.
  export FCC_WORKER_DIR=$tmp/workers
  # A previous global monitor must not widen a new private display.
  tmux set-environment -g FCC_HUD_ALL 1
  tmux set-environment -g FCC_HUD_FORCE_ALIVE 1
  live=$FCC_BIN_DIR/codex-free-swarm
  other_hud() { TMUX_PANE=$other CODEX_THREAD_ID=thread-two "$live" hud "$@"; }
  "$live" hud > "$tmp/a" & a=$!
  FCC_SESSION_ID=thread-one "$FCC_BIN_DIR/fcc-worker" hud --open > "$tmp/b" & b=$!
  other_hud > "$tmp/c" & c=$!
  wait "$a"; wait "$b"; wait "$c"
  cmp "$tmp/a" "$tmp/b"
  [[ $(tmux list-windows | wc -l) == 1 ]]
  one=$(cat "$tmp/a"); two=$(cat "$tmp/c")
  [[ $one != "$two" && $(tmux list-panes | wc -l) == 6 ]]
  owner=$(tmux show-options -pqv -t "$one" @fcc_codex_owner)
  tmux set-option -p -t "$one" @fcc_codex_owner "$TMUX_PANE:0"
  if "$live" hud status; then exit 1; fi
  "$live" hud close
  tmux set-option -p -t "$one" @fcc_codex_owner "$owner"
  top() { tmux display-message -pt "$1" '#{pane_top}'; }
  (( $(top "$TMUX_PANE") < $(top "$one") && $(top "$one") < $(top "$other") && $(top "$other") < $(top "$two") ))
  wait_text() {
    local content
    for _ in {1..75}; do
      content=$(tmux capture-pane -pt "$1")
      if [[ $content == *"$2"* && $content != *"$3"* ]]; then return; fi
      sleep .1
    done
    echo "Missing $2 in $1" >&2; return 1
  }
  wait_text "$one" 'waiting for workers' thread-two
  alt=$(FCC_WORKER_DIR="$tmp/alt" "$live" hud)
  [[ $alt != "$one" && $("$live" hud status) == "$one" ]]
  FCC_WORKER_DIR="$tmp/alt" "$live" hud close
  [[ $("$live" hud status) == "$one" ]]
  for thread in thread-one thread-two; do
    dir=$FCC_WORKER_DIR/$thread
    mkdir "$dir"; echo $$ > "$dir/pid"
    printf 'session=%s\nname=%s\n' "$thread" "$thread" > "$dir/meta"
  done
  wait_text "$one" thread-one thread-two
  wait_text "$two" thread-two thread-one
  # A crashed watcher returns in the same split, with the original session
  # filter. No second batch (or external watchdog) is needed.
  prior=$(tmux display-message -pt "$one" '#{pane_pid}')
  kill -TERM "$prior"
  for _ in {1..50}; do
    pid=$(tmux display-message -pt "$one" '#{pane_pid}' 2>/dev/null || :)
    [[ -n $pid && $pid != "$prior" ]] && break
    sleep .1
  done
  [[ -n $pid && $pid != "$prior" && $("$live" hud status) == "$one" ]]
  wait_text "$one" thread-one thread-two
  [[ $(other_hud status) == "$two" ]]
  # /new and /resume can change the thread without restarting the client.
  # Rebind the existing pane; old-thread status and close cannot affect it.
  dir=$FCC_WORKER_DIR/thread-three
  mkdir "$dir"; echo $$ > "$dir/pid"
  printf 'session=thread-three\nname=thread-three\n' > "$dir/meta"
  tmux resize-pane -Z -t "$TMUX_PANE"
  if CODEX_THREAD_ID=thread-three "$live" hud 2>/dev/null; then exit 1; fi
  tmux resize-pane -Z -t "$TMUX_PANE"
  [[ $("$live" hud status) == "$one" ]]
  [[ $(CODEX_THREAD_ID=thread-three "$live" hud) == "$one" ]]
  wait_text "$one" thread-three thread-one
  if "$live" hud status; then exit 1; fi
  "$live" hud close
  [[ $(CODEX_THREAD_ID=thread-three "$live" hud status) == "$one" ]]
  [[ $("$live" hud) == "$one" && $(tmux list-panes | wc -l) == 6 ]]
  wait_text "$one" thread-one thread-three
  wait_text "$two" thread-two thread-three
  # A full six-worker wave must not scroll the HUD header out of view.
  for i in {2..6}; do
    dir=$FCC_WORKER_DIR/job-$i
    mkdir "$dir"; echo $$ > "$dir/pid"
    printf 'session=thread-one\nname=worker-%s\nkind=lean\n' "$i" > "$dir/meta"
  done
  wait_text "$one" worker-6 thread-two
  [[ $(tmux capture-pane -pt "$one") == *'FCC swarm · 6 running'* ]]
  # A split terminal shouldn't wrap a long Codex model onto a second row.
  tmux resize-window -t "$TMUX_PANE" -x 42
  for i in {2..6}; do
    printf 'engine=codex\nmodel=sample/really-very-long-model-name\n' >> "$FCC_WORKER_DIR/job-$i/meta"
  done
  wait_text "$one" 'Codex' thread-two
  [[ $(tmux capture-pane -pt "$one") == *'FCC swarm · 6 running'* ]]
  wait_text "$one" worker-6 thread-two
  tmux resize-window -t "$TMUX_PANE" -x 120
  tmux resize-pane -t "$one" -y 3
  wait_text "$one" '5 more' thread-two
  [[ $(tmux capture-pane -pt "$one") == *'FCC swarm · 6 running'* ]]
  tmux resize-pane -t "$one" -y 12
  for i in {2..6}; do touch "$FCC_WORKER_DIR/job-$i/exit"; done
  touch "$FCC_WORKER_DIR/thread-one/exit"
  wait_text "$one" 'waiting for workers' thread-one
  tmux select-pane -t "$other"
  "$live" hud close
  [[ $(other_hud status) == "$two" ]]
  [[ $(tmux display-message -pt "$other" '#{pane_active}') == 1 ]]
  other_hud close
  tmux select-pane -t "$TMUX_PANE"
  [[ $(tmux list-panes -F '#{pane_id} #{pane_height} #{pane_active}') == "$before" ]]
  one=$("$live" hud)
  tmux kill-pane -t "$one"
  [[ $("$live" hud) != "$one" ]]
  "$live" hud close
  # With a 12-row leader the first split leaves just 7 rows. Rebinding
  # must not require another split or leave the old thread on display.
  tmux resize-pane -t "$TMUX_PANE" -y 12
  one=$("$live" hud)
  [[ $(CODEX_THREAD_ID=thread-three "$live" hud) == "$one" ]]
  wait_text "$one" thread-three thread-two
  CODEX_THREAD_ID=thread-three "$live" hud close
fi
# An absent link should not strand its backup. A replacement must survive.
(
  root=$PWD
  mkdir "$tmp/failed-resolution"
  cd "$tmp/failed-resolution"
  ln -s /bin/false realpath
  printf '#!/bin/sh\ntouch invoked-worker\n' > fcc-worker
  chmod +x fcc-worker
  if PATH="$PWD:$PATH" "$root/bin/codex-free-swarm" "$file"; then exit 1; fi
  [[ ! -e invoked-worker ]]
  echo 'touch invoked-in-cwd' > install.sh
  mkdir scripts
  echo 'touch sourced-in-cwd; exit 1' > scripts/commands.sh
  if PATH="$PWD:$PATH" "$root/uninstall.sh" --link-only; then exit 1; fi
  if PATH="$PWD:$PATH" "$root/install.sh" --link-only; then exit 1; fi
  [[ ! -e invoked-in-cwd && ! -e sourced-in-cwd ]]
)
rm "$FCC_BIN_DIR/fcc-worker" "$FCC_BIN_DIR/fcc-diag"
echo replacement > "$FCC_BIN_DIR/fcc-diag"
[[ ! -e $HOME/unlocked ]]
ln -s /bin/false "$tmp/fault/sha256sum"
if ./uninstall.sh --link-only extra > /dev/null 2>&1; then exit 1; fi
if PATH="$tmp/fault:$PATH" ./uninstall.sh --link-only > /dev/null 2>&1; then exit 1; fi
[[ -L $skill && -L $FCC_BIN_DIR/codex-free-swarm ]]
./uninstall.sh --link-only
grep -qx replacement "$FCC_BIN_DIR/fcc-diag"
[[ ! -L $skill && ! -L $FCC_BIN_DIR/codex-free-swarm && -f $tmp/preserved/SKILL.md ]]
[[ ! -L $FCC_BIN_DIR/fcc-worker ]]
grep -qx original "$FCC_BIN_DIR/fcc-worker"

# A predictable backup name is not proof of installation or ownership.
(
  export HOME=$tmp/restore FCC_BIN_DIR=$tmp/restore/bin
  mkdir -p "$FCC_BIN_DIR"
  stamp=freeswarm-$(realpath -- "$PWD" | sha256sum | cut -c1-16)
  cmd=$FCC_BIN_DIR/fcc-worker
  echo forged > "$cmd.bak-$stamp"
  ./uninstall.sh --link-only
  [[ ! -e $cmd && -f $cmd.bak-$stamp ]]
  rm "$cmd.bak-$stamp"
  echo original > "$cmd"
  ln -s "$HOME/custom" "$FCC_BIN_DIR/fcc-diag"
  ./install.sh --link-only > /dev/null
  echo replaced > "$cmd.bak-$stamp"
  ./uninstall.sh --link-only
  [[ -L $cmd && $(readlink "$FCC_BIN_DIR/fcc-diag") == "$HOME/custom" ]]
  grep -qx replaced "$cmd.bak-$stamp"
  echo original > "$cmd.bak-$stamp"
  ./uninstall.sh --link-only
  grep -qx original "$cmd"
  [[ ! -L $cmd && ! -e $cmd.bak-$stamp ]]
)

# Pre-existing links and user-replaced links belong to the user, even
# when their targets are identical to the ones the installer would use.
(
  export HOME=$tmp/prelinked FCC_BIN_DIR=$tmp/prelinked/bin
  skill=$HOME/.agents/skills/free-swarm
  mkdir -p "$FCC_BIN_DIR" "$(dirname "$skill")"
  ln -s "$PWD/skills/free-swarm" "$skill"
  ln -s "$PWD/bin/fcc-worker" "$FCC_BIN_DIR/fcc-worker"
  ./install.sh --link-only --codex > /dev/null
  ln -s "$PWD/bin/fcc-diag" "$FCC_BIN_DIR/replaced"
  mv -T "$FCC_BIN_DIR/replaced" "$FCC_BIN_DIR/fcc-diag"
  ./uninstall.sh --link-only
  [[ -L $skill && -L $FCC_BIN_DIR/fcc-worker && -L $FCC_BIN_DIR/fcc-diag ]]
  [[ ! -e $FCC_BIN_DIR/codex-free-swarm ]]
)

# A full install must replace owned links with real copies. Fake uv and
# the credentials inside an empty environment; never touch services or APIs.
# Isolate the worker data created by the CLI tests above. The later
# foreign-unit purge test must pass the data ownership check first.
if [[ -d $tmp/.fcc ]]; then mv "$tmp/.fcc" "$tmp/cli-profile"; fi
mkdir -p "$tmp/full" "$tmp/free-claude-code"
cat > "$tmp/full/uv" <<'STUB'
#!/usr/bin/env bash
case "$*" in
  --version) echo 'uv fixture' ;;
  'tool list') echo 'free-claude-code fixture' ;;
  'tool dir') echo "$HOME" ;;
  'tool upgrade '*) ;;
  *) exit 2 ;;
esac
STUB
chmod +x "$tmp/full/uv"
export FCC_BIN_DIR="$tmp/full"
./install.sh --link-only > /dev/null
rm "$tmp/full/codex-free-swarm"
echo original > "$tmp/full/codex-free-swarm"
cat > "$tmp/full/systemctl" <<'STUB'
#!/usr/bin/env bash
if flock -n "$FCC_BIN_DIR" true; then touch "$HOME/released-too-soon"; fi
[[ ! -e $HOME/no-bus ]] || exit 1
if [[ $2 == is-active ]]; then exit 3; fi
if [[ $2 == disable ]]; then touch "$HOME/disabled"; fi
[[ $2 != disable || ! -e $HOME/fail-stop ]] || exit 1
case "$*" in
  *FragmentPath*) echo "$HOME/.config/systemd/user/fcc-server.service" ;;
  *DropInPaths*) echo "" ;;
  *ActiveState*) echo inactive ;;
esac
STUB
chmod +x "$tmp/full/systemctl"
printf '#!/bin/sh\n[ ! -e "$HOME/listening" ] || echo LISTEN\n' > "$tmp/full/ss"
printf '#!/bin/sh\n[ -e "$HOME/manual-server" ]\n' > "$tmp/full/pgrep"
chmod +x "$tmp/full/ss" "$tmp/full/pgrep"
ln -s /bin/true "$tmp/full/curl"
ln -s /bin/false "$tmp/full/loginctl"
isolated() {
  env -i HOME="$tmp" USER=fixture PATH="$tmp/full:$(getconf PATH)" FCC_BIN_DIR="$tmp/full" FCC_CLAUDE_BIN=/bin/true \
    NVIDIA_NIM_API_KEY=fixture "$@" >> "$tmp/full-log"
}
for _ in 1 2; do
  isolated ./install.sh --no-systemd --no-route --no-claude --yes --no-test --no-tmux
done
[[ ! -L $tmp/full/fcc-worker ]]
cmp "$tmp/full/fcc-worker" bin/fcc-worker
grep -qx original "$tmp/full"/codex-free-swarm.bak-*
mv "$tmp/full/codex-free-swarm" "$tmp/missing-copy"
isolated ./uninstall.sh --link-only
[[ ! -e $tmp/full/codex-free-swarm && -e $tmp/full/fcc-worker ]]
mv "$tmp/missing-copy" "$tmp/full/codex-free-swarm"
unit="$tmp/.config/systemd/user/fcc-server.service"
mkdir -p "$(dirname "$unit")"
cp systemd/fcc-server.service "$unit"
# A matching template, even byte-for-byte, is not proof of ownership.
if isolated ./uninstall.sh --purge 2>"$tmp/refusal"; then exit 1; fi
grep -q 'Not removing an unowned or modified service' "$tmp/refusal"
[[ -f $unit && ! -e $tmp/disabled && -e $tmp/.fcc/.env ]]
rm "$unit"
isolated ./install.sh --no-route --no-claude --yes --no-test --no-tmux
[[ -f $unit ]]
echo replacement > "$tmp/full/fcc-worker"
touch "$tmp/fail-stop"
if isolated ./uninstall.sh; then exit 1; fi
[[ -f $unit && -x $tmp/full/fcc-diag && -e $tmp/.fcc/.env && -e $tmp/disabled ]]
rm "$tmp/fail-stop"
mkdir -p "$tmp/.claude/skills/free-swarm"
cp claude/skills/free-swarm/SKILL.md "$tmp/.claude/skills/free-swarm/SKILL.md"
printf '<!-- free-swarm:start -->\nkeep my rules\n<!-- free-swarm:end -->\n' > "$tmp/.claude/CLAUDE.md"
printf '# >>> free-swarm >>>\nkeep my binding\n# <<< free-swarm <<<\n' > "$tmp/.tmux.conf"
touch -d 'yesterday' "$tmp/.tmux.conf"
mtime=$(stat -c %Y "$tmp/.tmux.conf")
ln -s "$PWD/uninstall.sh" "$tmp/full/remove-fcc"
isolated "$tmp/full/remove-fcc"
[[ ! -e $unit ]]
grep -q 'keep my rules' "$tmp/.claude/CLAUDE.md"
cmp claude/skills/free-swarm/SKILL.md "$tmp/.claude/skills/free-swarm/SKILL.md"
grep -q 'keep my binding' "$tmp/.tmux.conf"
[[ $(stat -c %Y "$tmp/.tmux.conf") == "$mtime" ]]
[[ ! -e $tmp/released-too-soon ]]
grep -qx original "$tmp/full/codex-free-swarm"
grep -qx replacement "$tmp/full/fcc-worker"
[[ ! -e $tmp/full/fcc-diag ]]
# An installer owns only unchanged integrations it actually added.
mv "$tmp/.claude" "$tmp/previous-claude"
mv "$tmp/.tmux.conf" "$tmp/previous-tmux"
ln -s /bin/true "$tmp/full/tmux"
mkdir "$tmp/.claude"
printf '{"model":"fixture"}\n' > "$tmp/.claude/settings.json"
printf 'original' > "$tmp/.tmux.conf"
for _ in 1 2; do isolated ./install.sh --no-systemd --no-route --yes --no-test; done
[[ $(grep -c 'free-swarm >>>' "$tmp/.tmux.conf") == 1 ]]
grep -q fcc-statusline "$tmp/.claude/settings.json"
grep -q '"refreshInterval": 30' "$tmp/.claude/settings.json"   # else a resting window leaves no sign that it is open
grep -Fq 'free-swarm:start' "$tmp/.claude/CLAUDE.md"
sed -i '/free-swarm:start/a edited rules' "$tmp/.claude/CLAUDE.md"
cp systemd/fcc-server.service "$unit"
isolated ./install.sh --uninstall
[[ -f $unit ]]
rm "$unit"
grep -q 'edited rules' "$tmp/.claude/CLAUDE.md"
grep -q fixture "$tmp/.claude/settings.json"
! grep -q statusLine "$tmp/.claude/settings.json" || exit 1
[[ ! -e $tmp/.claude/skills/free-swarm/SKILL.md ]]
printf 'original' | cmp - "$tmp/.tmux.conf"
echo keep > "$tmp/.fcc/sentinel"
isolated FCC_HOME="$tmp/custom-data" ./install.sh --no-systemd --no-route --no-claude --yes --no-test --no-tmux
[[ -f $tmp/custom-data/.env ]]
isolated FCC_HOME="$tmp/custom-data" "$tmp/full/fcc-worker" status
[[ -d $tmp/custom-data/workers ]]
if isolated FCC_HOME="$tmp/.fcc" ./uninstall.sh --purge; then exit 1; fi
mv "$tmp/custom-data" "$tmp/owned"
mkdir "$tmp/custom-data"
if isolated ./uninstall.sh --purge; then exit 1; fi
rmdir "$tmp/custom-data"
ln -s "$tmp/owned" "$tmp/custom-data"
if isolated ./uninstall.sh --purge; then exit 1; fi
rm "$tmp/custom-data"
mv "$tmp/owned" "$tmp/custom-data"
for failure in no-bus manual-server listening; do
  touch "$tmp/$failure"
  if isolated ./uninstall.sh --purge; then exit 1; fi
  [[ -x $tmp/full/fcc-worker && -e $tmp/custom-data/.env ]]
  rm "$tmp/$failure"
done
isolated ./uninstall.sh --purge
[[ ! -e $tmp/custom-data && -e $tmp/.fcc/.env && -e $tmp/.fcc/sentinel ]]
echo 'codex batch: ok'
