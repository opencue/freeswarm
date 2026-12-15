#!/usr/bin/env bash
# Remove free-swarm. Keeps ~/.fcc (keys, worker logs) unless --purge.
set -u
BIN=${FCC_BIN_DIR:-${FREESWARM_BIN:-$HOME/.local/bin}}; CLAUDE_DIR=${CLAUDE_CONFIG_DIR:-$HOME/.claude}
HERE=$(cd "$(dirname "$0")" && pwd)
stamp=freeswarm-$(realpath "$HERE" | sha256sum | cut -c1-16)
if [[ -d $BIN ]]; then
  exec 8< "$BIN" && flock -w 120 8 || { echo "Another installer is using $BIN" >&2; exit 1; }
fi
skill=$HOME/.agents/skills/free-swarm
if [[ -L $skill && $skill -ef $HERE/skills/free-swarm ]]; then rm -- "$skill"; fi
for f in fcc-worker fcc-bughunter fcc-diag claude-fcc-hud fcc-serverstate fcc-statusline codex-free-swarm; do
  dest=$BIN/$f
  backup=$dest.bak-$stamp
  receipt=$BIN/.$stamp-$f.sha256
  if [[ -L $dest ]]; then
    [[ $dest -ef $HERE/bin/$f || $(readlink -- "$dest") == "$HERE/bin/$f" ]] || continue
  elif [[ -e $dest ]]; then
    [[ ${1:-} != --link-only ]] || continue
    [[ -f $dest && ! $dest -ef $HERE/bin/$f && -f $receipt && ! -L $receipt &&
       $(cat "$receipt") == "$(stat -c '%d:%i' -- "$dest"; sha256sum < "$dest")" ]] || continue
  fi
  if [[ -f $backup || -L $backup ]]; then
    mv -T -- "$backup" "$dest" || exit 1
  else
    rm -f -- "$dest" || exit 1
  fi
  if [[ -f $receipt && ! -L $receipt ]]; then rm -- "$receipt" || exit 1; fi
done
exec 8<&-
[[ ${1:-} == --link-only ]] && exit 0
systemctl --user disable --now fcc-server 2>/dev/null; rm -f "$HOME/.config/systemd/user/fcc-server.service"
systemctl --user daemon-reload 2>/dev/null
rm -rf "$CLAUDE_DIR/skills/free-swarm"
python3 - "$CLAUDE_DIR/CLAUDE.md" "$HOME/.tmux.conf" <<'PY'
import os, re, sys
for path in sys.argv[1:]:
    if not os.path.exists(path): continue
    t = open(path).read()
    t = re.sub(r"\n?(<!-- free-swarm:start -->|# >>> free-swarm >>>).*?(<!-- free-swarm:end -->|# <<< free-swarm <<<)\n?", "\n", t, flags=re.S)
    open(path, "w").write(t)
PY
echo "If your Claude status line points at fcc-statusline, change it in $CLAUDE_DIR/settings.json."
[ "${1:-}" = --purge ] && rm -rf "$HOME/.fcc" && echo "removed ~/.fcc"
echo "Free Claude Code itself: uv tool uninstall free-claude-code"
