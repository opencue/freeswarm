#!/usr/bin/env bash
# Sourced by both checkout entry points with errexit and pipefail enabled.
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
