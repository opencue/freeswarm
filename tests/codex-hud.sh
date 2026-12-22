#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
FCC_WORKER_DIR=$(mktemp -d)
export FCC_WORKER_DIR FCC_LANG=en CODEX_THREAD_ID=thread-one FCC_MIN_FREE_MB=0
trap 'rm -rf -- "$FCC_WORKER_DIR"' EXIT
unset FCC_SESSION_ID CLAUDE_CODE_SESSION_ID FCC_URL FCC_HOME FCC_BIN_DIR FREESWARM_BIN TMUX TMUX_PANE
export HOME="$FCC_WORKER_DIR/home" PATH="$(getconf PATH):$PATH"
mkdir "$HOME"
for id in thread-one thread-two; do
  dir="$FCC_WORKER_DIR/$id"
  mkdir "$dir"
  printf 'session=%s\nname=%s\nstarted=%s\n' "$id" "$id" "$(date +%s)" > "$dir/meta"
  echo $$ > "$dir/pid"
done
out=$(FCC_HUD_ALL=1 bin/fcc-worker hud)
[[ "$out" == *thread-one* && "$out" != *thread-two* ]]
out=$(CLAUDE_CODE_SESSION_ID=thread-two bin/fcc-worker hud)
[[ "$out" == *thread-two* && "$out" != *thread-one* ]]
out=$(FCC_SESSION_ID=thread-one CLAUDE_CODE_SESSION_ID=thread-two bin/fcc-worker hud)
[[ "$out" == *thread-one* && "$out" != *thread-two* ]]
# A persistent pane can monitor two endpoints, regardless of tmux's environment.
remote=abc123abc123abc123abc123
mkdir -p "$HOME/.fcc/endpoints/$remote"
printf 'kind=lean\nmodel=a/test\nendpoint=%s\n' "$remote" >> "$FCC_WORKER_DIR/thread-one/meta"
printf 'kind=lean\nmodel=a/test\nendpoint=local\n' >> "$FCC_WORKER_DIR/thread-two/meta"
for id in thread-one thread-two; do echo '{"type":"turn.started"}' > "$FCC_WORKER_DIR/$id/out.json"; done
echo '{"providers":{"a":{"last":"429","retry":"15s"}}}' > "$HOME/.fcc/endpoints/$remote/serverstate.json"
echo '{"providers":{"a":{"last":"200"}}}' > "$HOME/.fcc/serverstate.json"
out=$(bin/fcc-worker hud)
[[ "$out" == *'a 429'* && "$out" == *'retry in 15.0s'* && "$out" != *'a ok'* ]]
out=$(FCC_URL=https://unused.invalid FCC_SESSION_ID=thread-two bin/fcc-worker hud)
[[ "$out" == *'a ok'* && "$out" != *'a 429'* ]]
touch "$FCC_WORKER_DIR/thread-one/exit"
out=$(FCC_HUD_FORCE_ALIVE=1 bin/fcc-worker hud)
[[ -z "$out" ]]
if env -u CODEX_THREAD_ID bin/fcc-worker hud 2>/dev/null; then exit 1; fi
if bin/fcc-worker hud --open --watch 2>/dev/null; then exit 1; fi

# Exercise real registration, without ever starting a provider or health probe.
export PATH="$FCC_WORKER_DIR:$PATH" FCC_DIAG_CACHE="$FCC_WORKER_DIR/cache"
export FCC_CLAUDE_BIN=/bin/true
echo '{}' > "$FCC_DIAG_CACHE"
for cmd in setsid systemctl systemd-run fcc-codex codex; do ln -s /bin/true "$FCC_WORKER_DIR/$cmd"; done
missing=$FCC_WORKER_DIR/missing
mkdir "$missing"
printf 'dir=%s\nkind=task\n' "$HOME/not-found" > "$missing/meta"
bin/fcc-worker _exec "$missing" 2>/dev/null
# Jobs without a launch receipt fail before directory checks.
grep -qx 3 "$missing/exit"
mkdir "$HOME/temporary"
missing="$FCC_WORKER_DIR/$(bin/fcc-worker run -F off -n missing-target -d "$HOME/temporary" example)"
rmdir "$HOME/temporary"
bin/fcc-worker _exec "$missing" 2>/dev/null
grep -qx 2 "$missing/exit"
grep -qx 'reason=task-directory' "$missing/meta"
if grep -q '^check_result=' "$missing/meta"; then exit 1; fi
if FCC_SESSION_ID=$'bad\nsession=other' bin/fcc-worker run -n invalid -d "$PWD" example 2>/dev/null; then exit 1; fi
if CODEX_THREAD_ID=$'bad\rvalue' bin/fcc-worker hud 2>/dev/null; then exit 1; fi
# A symlink can hide a trailing newline; command substitution must never
# silently select a sibling tree of the intended target.
mkdir "$HOME/tree" "$HOME/tree"$'\n'
ln -s "$HOME/tree"$'\n' "$HOME/alias"
if bin/fcc-worker run -F off -d "$HOME/alias" example 2>/dev/null; then exit 1; fi
if bin/fcc-worker run -F off -d "$PWD" -x "$HOME/alias" example 2>/dev/null; then exit 1; fi
echo "free | first | $PWD | read | example" > "$FCC_WORKER_DIR/tasks"
echo "free | bad | $HOME/alias | read | example" >> "$FCC_WORKER_DIR/tasks"
if bin/fcc-worker swarm -F off -f "$FCC_WORKER_DIR/tasks" 2>/dev/null; then exit 1; fi
! compgen -G "$FCC_WORKER_DIR/*-first-*" >/dev/null || exit 1
echo "free | first | $PWD | read | example" > "$FCC_WORKER_DIR/tasks"
echo "claude | paid | $PWD | read | example" >> "$FCC_WORKER_DIR/tasks"
if bin/fcc-worker swarm -F off -f "$FCC_WORKER_DIR/tasks" 2>"$FCC_WORKER_DIR/error"; then exit 1; fi
grep -q 'claude is not allowed' "$FCC_WORKER_DIR/error"
if bin/fcc-worker swarm -f "$FCC_WORKER_DIR/tasks" extra -F off 2>/dev/null; then exit 1; fi
! compgen -G "$FCC_WORKER_DIR/*-first-*" >/dev/null || exit 1
echo "free | first | $PWD | read | example" > "$FCC_WORKER_DIR/tasks"
echo "free | unsafe | $HOME | write | example" >> "$FCC_WORKER_DIR/tasks"
if bin/fcc-worker swarm -F off -c true -f "$FCC_WORKER_DIR/tasks" 2>"$FCC_WORKER_DIR/error"; then exit 1; fi
! compgen -G "$FCC_WORKER_DIR/*-first-*" >/dev/null || exit 1
echo "free | first | $PWD | read | example" > "$FCC_WORKER_DIR/tasks"
echo "codex | absent | $PWD | write | example" >> "$FCC_WORKER_DIR/tasks"
mv "$FCC_WORKER_DIR/fcc-codex" "$FCC_WORKER_DIR/hidden-codex"
if PATH="$FCC_WORKER_DIR:$(getconf PATH)" bin/fcc-worker swarm -F off -f "$FCC_WORKER_DIR/tasks" 2>/dev/null; then exit 1; fi
mv "$FCC_WORKER_DIR/hidden-codex" "$FCC_WORKER_DIR/fcc-codex"
! compgen -G "$FCC_WORKER_DIR/*-first-*" >/dev/null || exit 1
printf 'free | first | %s | read | example\ncodex | malformed | %s | Re\rad | example\n' "$PWD" "$PWD" > "$FCC_WORKER_DIR/tasks"
if bin/fcc-worker swarm -F off -f "$FCC_WORKER_DIR/tasks" 2>/dev/null; then exit 1; fi
! compgen -G "$FCC_WORKER_DIR/*-first-*" >/dev/null || exit 1
echo "free | second | $PWD | read | -Fon" > "$FCC_WORKER_DIR/tasks"
echo "codex | third | $PWD | Read,Glob,Grep | example" >> "$FCC_WORKER_DIR/tasks"
bin/fcc-worker swarm -F off -f "$FCC_WORKER_DIR/tasks"
grep -qx 'takeover=off' "$FCC_WORKER_DIR"/*-third-*/meta
grep -qx 'engine=codex' "$FCC_WORKER_DIR"/*-third-*/meta
grep -qx -- '-Fon' "$FCC_WORKER_DIR"/*-second-*/prompt.txt
grep -qx 'takeover=off' "$FCC_WORKER_DIR"/*-second-*/meta
grep -qx 'session=thread-one' "$FCC_WORKER_DIR"/*-second-*/meta
second=("$FCC_WORKER_DIR"/*-second-*/meta)
if bin/fcc-worker retry "$(basename "$(dirname "$second")")" -m claude 2>/dev/null; then exit 1; fi
if bin/fcc-worker run -F off -m claude -d "$PWD" example 2>/dev/null; then exit 1; fi
if bin/fcc-worker run -c '' -d "$PWD" example 2>/dev/null; then exit 1; fi
if bin/fcc-worker swarm -c ' ' -f "$FCC_WORKER_DIR/tasks" 2>/dev/null; then exit 1; fi
echo "free | default | $PWD | read | example" > "$FCC_WORKER_DIR/tasks"
echo "claude | explicit | $PWD | read | example" >> "$FCC_WORKER_DIR/tasks"
bin/fcc-worker swarm -f "$FCC_WORKER_DIR/tasks"
grep -qx 'takeover=on' "$FCC_WORKER_DIR"/*-default-*/meta
grep -qx 'model=claude' "$FCC_WORKER_DIR"/*-explicit-*/meta
explicit=("$FCC_WORKER_DIR"/*-explicit-*/)
grep -qx 'pinned=1' "$explicit/meta"
echo 1 > "$explicit/exit"
echo 'model=other/free' >> "$explicit/meta"
check_explicit_retry() {
  local paid_retry
  paid_retry=$(bin/fcc-worker retry "$(basename "$explicit")")
  [[ $(sed -n 's/^model=//p' "$FCC_WORKER_DIR/$paid_retry/meta") == claude ]]
  grep -qx 'pinned=1' "$FCC_WORKER_DIR/.checks/$paid_retry.policy"
  grep -qx 'engine=claude' "$FCC_WORKER_DIR/.checks/$paid_retry.policy"
}
check_explicit_retry
# A receipt from before explicit Claude launches were marked as pinned.
sed -i '/^pinned=/d' "$explicit/meta" "$FCC_WORKER_DIR/.checks/$(basename "$explicit").policy"
check_explicit_retry

# Retry must preserve the evidence and validator, not just the prompt.
echo diff > "$HOME/example.patch"
id=$(bin/fcc-worker run -n original -d "$PWD" -k review -x "$HOME" -R bughunter-truncated -D "$HOME/example.patch" example)
echo 1 > "$FCC_WORKER_DIR/$id/exit"
retry=$(bin/fcc-worker retry "$id")
grep -qx 'role=bughunter-truncated' "$FCC_WORKER_DIR/$retry/meta"
grep -Fxq "adddir=$HOME" "$FCC_WORKER_DIR/$retry/meta"
cmp "$HOME/example.patch" "$FCC_WORKER_DIR/$retry/diff.patch"
# Refuse changed contents, even at the same inode, and also same-byte
# replacements, symlinks, missing inputs and an injected review diff.
cannot_retry() {
  local before=("$FCC_WORKER_DIR"/*/) after
  if bin/fcc-worker retry "$1" >/dev/null 2>&1; then echo "accepted altered input" >&2; exit 1; fi
  after=("$FCC_WORKER_DIR"/*/)
  [[ ${#before[@]} == "${#after[@]}" ]]
}
untrusted=$(bin/fcc-worker run -n tampered-paid -d "$PWD" example)
echo model=claude >> "$FCC_WORKER_DIR/$untrusted/meta"
bin/fcc-worker _exec "$FCC_WORKER_DIR/$untrusted"
grep -qx 3 "$FCC_WORKER_DIR/$untrusted/exit"
[[ ! -e $FCC_WORKER_DIR/$untrusted/attempts.log ]]
cannot_retry "$untrusted"
for file in prompt.txt diff.patch; do
  input="$FCC_WORKER_DIR/$id/$file"
  cp "$input" "$HOME/copy"
  echo changed > "$input"
  cannot_retry "$id"
  cat "$HOME/copy" > "$input"
  mv "$input" "$HOME/saved"
  cannot_retry "$id"
  ln -s "$HOME/saved" "$input"
  cannot_retry "$id"
  unlink "$input"
  mv "$HOME/copy" "$input"
  cannot_retry "$id"
  mv "$HOME/saved" "$input"
done
echo diff > "$explicit/diff.patch"
cannot_retry "$(basename "$explicit")"

# A queued stop has no model output, but wait still reports every job.
rm "$FCC_WORKER_DIR/setsid"
cat > "$FCC_WORKER_DIR/setsid" <<'STUB'
#!/usr/bin/env bash
echo 130 > "${!#}/exit"
STUB
chmod +x "$FCC_WORKER_DIR/setsid"
if bin/fcc-worker swarm -w -f "$FCC_WORKER_DIR/tasks" > "$HOME/stopped"; then exit 1; fi
[[ $(grep -c '^=== ' "$HOME/stopped") == 2 ]]

# --no-systemd installations may serve FCC directly on loopback.
ln -sfn /bin/false "$FCC_WORKER_DIR/systemctl"
printf '#!/usr/bin/env bash\n[[ ${!#} == http://127.0.0.1:9999/v1/models ]]\n' > "$FCC_WORKER_DIR/curl"
chmod +x "$FCC_WORKER_DIR/curl"
printf '{"ts":%s,"endpoint":"local","healthy":[],"states":{"wrong/route":{"state":"ok"}}}\n' "$(date +%s)" > "$FCC_DIAG_CACHE"
echo MODEL=wrong/default > "$HOME/.fcc/.env"
remote=$(FCC_URL=http://127.0.0.1:9999/ bin/fcc-worker run -F off -d "$PWD" example)
if FCC_URL=http://127.0.0.1:9999 bin/fcc-worker run -F off -e codex -d "$PWD" example 2>/dev/null; then exit 1; fi
grep -qx 'model=' "$FCC_WORKER_DIR/$remote/meta"
grep -Eq '^endpoint=[a-f0-9]{24}$' "$FCC_WORKER_DIR/$remote/meta"
if bin/fcc-worker retry "$remote" 2>/dev/null; then exit 1; fi
echo '{}' > "$FCC_DIAG_CACHE"
ln -sfn /bin/false "$FCC_WORKER_DIR/curl"
if bin/fcc-worker run -F off -d "$PWD" example 2>/dev/null; then exit 1; fi

if command -v tmux >/dev/null; then
  rm "$FCC_WORKER_DIR/thread-one/exit"
  socket="$FCC_WORKER_DIR/tmux.sock"
  trap 'tmux -S "$socket" kill-server 2>/dev/null || :; rm -rf -- "$FCC_WORKER_DIR"' EXIT
  TMUX_PANE=$(tmux -S "$socket" -f /dev/null new-session -dP -F '#{pane_id}' 'sleep 20')
  export TMUX_PANE TMUX="$socket,1,0"
  # Old Codex skills use the low-level commands, not the launcher. Each
  # entry point must open the inline monitor itself without changing focus.
  ln -sfn /bin/true "$FCC_WORKER_DIR/systemctl"
  echo "free | solo | $PWD | read | example" > "$FCC_WORKER_DIR/tasks"
  strip=$(tmux split-window -d -v -l 2 -t "$TMUX_PANE" -P -F '#{pane_id}' 'sleep 20 # omx hud')
  before=$(tmux list-panes -F '#{pane_id} #{pane_height} #{pane_active}')
  echo intact > "$FCC_WORKER_DIR/unrelated"
  ln -s unrelated "$FCC_WORKER_DIR/.codex-hud.lock"
  for cmd in open run swarm; do
    case $cmd in
      open) bin/fcc-worker hud --open >/dev/null ;;
      run) bin/fcc-worker run -F off -d "$PWD" example >/dev/null ;;
      swarm) bin/fcc-worker swarm -F off -f "$FCC_WORKER_DIR/tasks" >/dev/null ;;
    esac
    [[ $(tmux list-windows | wc -l) == 1 && $(tmux list-panes | wc -l) == 3 ]]
    pane=$(bin/codex-free-swarm hud status)
    [[ $(bin/fcc-worker hud --open) == "$pane" ]]
    [[ $(tmux display-message -pt "$pane" '#{pane_start_path}') == / ]]
    [[ $(tmux display-message -pt "$pane" '#{pane_top}') -gt $(tmux display-message -pt "$strip" '#{pane_bottom}') ]]
    bin/codex-free-swarm hud close
    grep -qx intact "$FCC_WORKER_DIR/unrelated"
    [[ $(tmux list-panes -F '#{pane_id} #{pane_height} #{pane_active}') == "$before" ]]
  done
  # Outside Codex retain the separately managed window and its return format.
  unset CODEX_THREAD_ID
  export FCC_SESSION_ID=thread-two
  # Opening a window may lock the worker directory, never truncate a name in it.
  legacy="FCC-$(printf '%s\0%s' "$FCC_SESSION_ID" "$(realpath "$FCC_WORKER_DIR")" | sha256sum | cut -c1-12)"
  ln -s "$FCC_WORKER_DIR/unrelated" "$FCC_WORKER_DIR/.$legacy.lock"
  FCC_WORKER_DIR=$(realpath --relative-to="$PWD" "$FCC_WORKER_DIR") bin/fcc-worker hud --open >"$FCC_WORKER_DIR/a" & a=$!
  bin/fcc-worker hud --open >"$FCC_WORKER_DIR/b" & b=$!
  wait "$a"; wait "$b"
  cmp "$FCC_WORKER_DIR/a" "$FCC_WORKER_DIR/b"
  grep -qx intact "$FCC_WORKER_DIR/unrelated"
  read -r window name < "$FCC_WORKER_DIR/a"
  for _ in {1..30}; do
    out=$(tmux capture-pane -pt "$window")
    [[ "$out" == *thread-two* ]] && break
    sleep .1
  done
  [[ "$out" == *thread-two* && "$out" != *thread-one* ]]
  tmux send-keys -t "$window" C-c
  for _ in {1..30}; do
    if ! tmux list-windows -F '#{window_id}' | grep -Fxq "$window"; then break; fi
    sleep .1
  done
  [[ $(tmux list-windows -F '#{window_id}' | wc -l) == 1 ]]
fi
echo 'Session HUD and free-only checks passed'
