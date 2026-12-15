#!/usr/bin/env bash
# Shared install and uninstall logic, sourced by install.sh with errexit and pipefail enabled.
# Keep the lock in the calling shell through service and config changes.
COMMANDS=(fcc-worker fcc-bughunter fcc-diag claude-fcc-hud fcc-serverstate fcc-statusline codex-free-swarm)
CODEX_SKILL=$HOME/.agents/skills/free-swarm

lock_commands() {
  stamp=freeswarm-$(realpath -- "$HERE" | sha256sum | cut -c1-16)
  [[ $stamp =~ ^freeswarm-[0-9a-f]{16}$ ]] || { echo "Invalid checkout ID" >&2; exit 1; }
  mkdir -p -- "$BIN"
  exec 8< "$BIN"
  flock -w 120 8 || { echo "Another installer is using $BIN" >&2; exit 1; }
}

owns_copy() {
  local dest=$1 receipt=$2 signature
  [[ -f $dest && ! -L $dest && -f $receipt && ! -L $receipt ]] || return 1
  signature=$(stat -c '%d:%i' -- "$dest" && sha256sum < "$dest") || return 1
  [[ $(cat "$receipt") == "$signature" ]]
}

install_commands() (
  local f dest stage receipt
  local changed=()
  local -A previous=()
  # One backup per checkout. A copy belongs to us only while both its inode
  # and contents match the receipt. A link belongs to us by target.
  stage=$(mktemp -d "$BIN/.freeswarm.XXXXXXXX")
  rollback() {
    for f in "${changed[@]}"; do
      dest=$BIN/$f
      receipt=$BIN/.$stamp-$f.sha256
      if [[ -n ${previous[$f]:-} ]]; then
        mv -T -- "${previous[$f]}" "$dest" || return 1
      else
        rm -f -- "$dest"
      fi
      if [[ -e $stage/old-$f.sha256 ]]; then
        mv -T -- "$stage/old-$f.sha256" "$receipt"
      elif [[ ! -e $stage/$f.sha256 && $LINK_ONLY == 0 ]]; then
        rm -f -- "$receipt"
      fi
    done
    rm -rf -- "$stage"
  }
  trap rollback EXIT
  for f in "${COMMANDS[@]}"; do
    dest=$BIN/$f
    receipt=$BIN/.$stamp-$f.sha256
    [[ -x $HERE/bin/$f ]] || die "Missing command: $f"
    [[ ! -d $dest && ! -L $receipt && ( ! -e $receipt || -f $receipt ) ]] || die "Unsafe destination: $dest"
    if [[ $dest -ef $HERE/bin/$f ]]; then
      [[ -L $dest && $LINK_ONLY == 0 ]] || continue
      previous[$f]=$stage/old-$f
    elif owns_copy "$dest" "$receipt"; then
      previous[$f]=$stage/old-$f
    elif [[ -e $dest || -L $dest ]]; then
      [[ ! -e $dest.bak-$stamp && ! -L $dest.bak-$stamp ]] || die "Backup already exists for $f"
      previous[$f]=$dest.bak-$stamp
    fi
    if (( LINK_ONLY )); then
      ln -sT -- "$HERE/bin/$f" "$stage/$f"
    else
      install -m 755 "$HERE/bin/$f" "$stage/$f"
      { stat -c '%d:%i' -- "$stage/$f"; sha256sum < "$stage/$f"; } > "$stage/$f.sha256"
    fi
  done
  for f in "${COMMANDS[@]}"; do
    [[ -e $stage/$f ]] || continue
    dest=$BIN/$f
    receipt=$BIN/.$stamp-$f.sha256
    if [[ -n ${previous[$f]:-} ]]; then
      mv -T -- "$dest" "${previous[$f]}"
    fi
    changed+=("$f")
    if [[ -f $receipt ]]; then mv -T -- "$receipt" "$stage/old-$f.sha256"; fi
    mv -T -- "$stage/$f" "$dest"
    if (( ! LINK_ONLY )); then mv -T -- "$stage/$f.sha256" "$receipt"; fi
    if [[ ${previous[$f]:-} == "$dest.bak-$stamp" ]]; then ok "backed up $dest.bak-$stamp"; fi
  done
  ok "${COMMANDS[*]}"
  if (( CODEX )); then
    mkdir -p "$(dirname "$CODEX_SKILL")"
    [[ $CODEX_SKILL -ef $HERE/skills/free-swarm ]] || ln -sT -- "$HERE/skills/free-swarm" "$CODEX_SKILL"
    ok "Codex: start a new thread and use \$free-swarm"
  fi
  trap - EXIT
  rm -rf -- "$stage"
)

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

# Both ./install.sh --uninstall and the legacy uninstall.sh wrapper enter
# here, before any installation steps, using the same lock and receipts.
uninstall_freeswarm() {
  (( $# <= 1 )) || { echo "usage: ./uninstall.sh [--link-only|--purge]" >&2; exit 2; }
  case ${1:-} in ""|--link-only|--purge) ;; *) echo "usage: ./uninstall.sh [--link-only|--purge]" >&2; exit 2 ;; esac
  lock_commands
  if [[ ${1:-} == --link-only ]]; then
    uninstall_commands --link-only
    return
  fi
  local unit="$HOME/.config/systemd/user/fcc-server.service" state skill
  if [[ -e $unit || -L $unit ]]; then
    if [[ -L $unit ]] || ! cmp -s -- "$HERE/systemd/fcc-server.service" "$unit"; then
      echo "Not removing a modified service: $unit" >&2
      exit 1
    fi
    systemctl --user disable --now fcc-server.service
    state=$(systemctl --user show -p ActiveState --value fcc-server.service)
    [[ $state == inactive || $state == failed ]] || { echo "fcc-server is not stopped" >&2; exit 1; }
    rm -- "$unit"
    systemctl --user daemon-reload
  elif systemctl --user is-active --quiet fcc-server.service 2>/dev/null; then
    echo 'Stop the externally managed fcc-server before uninstalling.' >&2
    exit 1
  fi
  uninstall_commands
  skill="$CLAUDE_DIR/skills/free-swarm"
  if [[ ! -L $skill && ! -L $skill/SKILL.md ]] && cmp -s -- "$HERE/claude/skills/free-swarm/SKILL.md" "$skill/SKILL.md"; then
    rm -- "$skill/SKILL.md"
    rmdir -- "$skill" 2>/dev/null || :
  fi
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
}
