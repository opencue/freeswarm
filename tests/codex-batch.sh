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
export HOME=$tmp FCC_BIN_DIR="$tmp/bin" CLAUDE_CONFIG_DIR="$tmp/claude"
unset FCC_SESSION_ID CLAUDE_CODE_SESSION_ID CODEX_THREAD_ID TMUX TMUX_PANE OMX_SESSION_ID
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
cat > "$tmp/fault/ln" <<'STUB'
#!/usr/bin/env bash
[[ ${!#} != */codex-free-swarm ]] || exit 1
exec /bin/ln "$@"
STUB
chmod +x "$tmp/fault/ln"
if PATH="$tmp/fault:$PATH" ./install.sh --link-only --codex >"$tmp/install" 2>&1; then exit 1; fi
grep -qx original "$FCC_BIN_DIR/fcc-worker"
[[ ! -L $FCC_BIN_DIR/fcc-worker && ! -e $FCC_BIN_DIR/fcc-diag && ! -e $skill ]]
./install.sh --link-only --codex
./install.sh --link-only --codex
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

# Give a private test copy a stub sibling, exercising CLI quoting and HUD cleanup.
mkdir "$tmp/cli"
cp bin/codex-free-swarm "$tmp/cli/"
cat > "$tmp/cli/fcc-worker" <<'STUB'
#!/usr/bin/env bash
set -eu
if [[ $1 == hud ]]; then
  [[ $2 == --watch && $FCC_SESSION_ID == thread-one ]] || exit 1
  echo 'FCC swarm (free)'; touch "$HOME/watching"; exec sleep 15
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
  TMUX_PANE=$(tmux -S "$socket" -f /dev/null new-session -dP -x 120 -y 48 -F '#{pane_id}' 'sleep 30')
  export TMUX_PANE TMUX="$socket,1,0"
  before=$(tmux list-panes -F '#{pane_id} #{pane_height} #{pane_active}')
  run_check
  [[ $(tmux list-panes -F '#{pane_id} #{pane_height} #{pane_active}') == "$before" ]]
  # With another session below us, keep the OMX strip immediately after
  # Codex and put the monitor below both, without resizing that neighbour.
  export OMX_SESSION_ID=test
  tmux split-window -d -v -l 14 -t "$TMUX_PANE" 'sleep 30'
  tmux split-window -d -v -l 2 -t "$TMUX_PANE" 'sleep 30 # omx hud'
  before=$(tmux list-panes -F '#{pane_id} #{pane_height} #{pane_active}')
  rm "$HOME/watching"
  run_check
  [[ $(tmux list-panes -F '#{pane_id} #{pane_height} #{pane_active}') == "$before" ]]
fi
./uninstall.sh --link-only
[[ ! -L $skill && ! -L $FCC_BIN_DIR/codex-free-swarm && -f $tmp/preserved/SKILL.md ]]
echo 'codex batch: ok'
