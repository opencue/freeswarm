#!/usr/bin/env bash
# Remove free-swarm. Keeps ~/.fcc (keys, worker logs) unless --purge.
set -euo pipefail
BIN=${FCC_BIN_DIR:-${FREESWARM_BIN:-$HOME/.local/bin}}; CLAUDE_DIR=${CLAUDE_CONFIG_DIR:-$HOME/.claude}
HERE=$(cd "$(dirname "$0")" && pwd)
case ${1:-} in ""|--link-only|--purge) ;; *) echo "usage: ./uninstall.sh [--link-only|--purge]" >&2; exit 2 ;; esac
source "$HERE/scripts/commands.sh"
lock_commands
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
