#!/usr/bin/env bash
# Remove free-swarm. Keeps ~/.fcc (keys, worker logs) unless --purge.
set -euo pipefail
BIN=${FCC_BIN_DIR:-${FREESWARM_BIN:-$HOME/.local/bin}}; CLAUDE_DIR=${CLAUDE_CONFIG_DIR:-$HOME/.claude}
HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
(( $# <= 1 )) || { echo "usage: ./uninstall.sh [--link-only|--purge]" >&2; exit 2; }
case ${1:-} in ""|--link-only|--purge) ;; *) echo "usage: ./uninstall.sh [--link-only|--purge]" >&2; exit 2 ;; esac
source "$HERE/scripts/commands.sh"
lock_commands

uninstall_commands() {
  local f dest backup receipt
  if [[ -L $CODEX_SKILL && $CODEX_SKILL -ef $HERE/skills/free-swarm ]]; then rm -- "$CODEX_SKILL"; fi
  for f in "${COMMANDS[@]}"; do
    dest=$BIN/$f
    backup=$dest.bak-$stamp
    receipt=$BIN/.$stamp-$f.sha256
    if [[ -L $dest ]]; then
      [[ $dest -ef $HERE/bin/$f || $(readlink -- "$dest") == "$HERE/bin/$f" ]] || continue
    elif [[ -e $dest ]]; then
      [[ ${1:-} != --link-only && ! $dest -ef $HERE/bin/$f ]] && owns_copy "$dest" "$receipt" || continue
    elif [[ ${1:-} == --link-only && ( -e $receipt || -L $receipt ) ]]; then
      # An absent full copy is not a missing symlink. Leave its backup alone.
      continue
    fi
    if [[ -f $backup || -L $backup ]]; then
      mv -T -- "$backup" "$dest"
    else
      rm -f -- "$dest"
    fi
    if [[ -f $receipt && ! -L $receipt ]]; then rm -- "$receipt"; fi
  done
}

uninstall_commands "$@"
[[ ${1:-} == --link-only ]] && exit 0
systemctl --user disable --now fcc-server 2>/dev/null || :
rm -f "$HOME/.config/systemd/user/fcc-server.service"
systemctl --user daemon-reload 2>/dev/null || :
rm -rf "$CLAUDE_DIR/skills/free-swarm"
python3 -I - "$CLAUDE_DIR/CLAUDE.md" "$HOME/.tmux.conf" <<'PY'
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
