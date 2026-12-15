#!/usr/bin/env bash
# Shared install and uninstall logic, sourced by install.sh with errexit and pipefail enabled.
# Keep the lock in the calling shell through service and config changes.
COMMANDS=(fcc-worker fcc-bughunter fcc-diag claude-fcc-hud fcc-serverstate fcc-statusline codex-free-swarm)
CODEX_SKILL=$HOME/.agents/skills/free-swarm

lock_commands() {
  stamp=freeswarm-$(realpath -- "$HERE" | sha256sum | cut -c1-16)
  [[ $stamp =~ ^freeswarm-[0-9a-f]{16}$ ]] || { echo "Invalid checkout ID" >&2; exit 1; }
  mkdir -p -- "$BIN"
  unit="$HOME/.config/systemd/user/fcc-server.service"
  unit_receipt="$BIN/.$stamp-unit.sha256"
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

owns_service() {
  local fragment overrides
  owns_copy "$unit" "$unit_receipt" || return 1
  fragment=$(systemctl --user show -p FragmentPath --value fcc-server.service) || return 1
  overrides=$(systemctl --user show -p DropInPaths --value fcc-server.service) || return 1
  [[ $fragment == "$unit" && -z $overrides ]]
}

# Only a directory newly created by this installation can be purged. The
# checkout-specific receipt and a private marker must still agree. In
# particular, never infer what to delete from today's FCC_HOME or ~/.fcc.
manage_data() {
  python3 -I - "$1" "$BIN/.$stamp-data" "${FCC_HOME:-}" "$HERE" <<'PY'
import json, os, secrets, shutil, sys
from pathlib import Path
op, receipt, requested, checkout = sys.argv[1:]
receipt = Path(receipt)
def refuse():
    sys.exit("Unverified FCC data directory; leaving data in place.")
if receipt.is_symlink() or (receipt.exists() and not receipt.is_file()):
    refuse()
if op == "init":
    data = Path(requested).absolute()
else:
    if not receipt.is_file():
        refuse()
    record = json.loads(receipt.read_text())
    data = Path(record["path"])
    if requested and Path(requested).absolute() != data:
        refuse()
if (not data.is_absolute() or data.resolve() != data or data == Path("/")
        or any(p == data or data in p.parents for p in (Path.home().resolve(), receipt.resolve(), Path(checkout).resolve()))):
    refuse()
marker = data / ".freeswarm-owner"
if op == "init":
    if data.exists():
        env = data / ".env"
        if not data.is_dir() or env.is_symlink() or (env.exists() and (not env.is_file() or env.stat().st_nlink != 1)):
            refuse()
        # A reinstall pointing elsewhere must not leave the old purge target armed.
        if receipt.exists() and json.loads(receipt.read_text())["path"] != str(data):
            receipt.unlink()
        sys.exit(0)
    os.umask(0o077)
    data.mkdir(parents=True)
    token = secrets.token_hex(24)
    with marker.open("x") as owner:
        owner.write(token)
    receipt.unlink(missing_ok=True)
    with receipt.open("x") as out:
        json.dump({"path":str(data), "owner":token}, out)
else:
    if (not data.is_dir() or data.stat().st_uid != os.getuid() or marker.is_symlink()
            or not marker.is_file() or marker.read_text() != record["owner"]):
        refuse()
    if op == "purge":
        shutil.rmtree(data)
        receipt.unlink()
        print("Removed", data)
PY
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
  local state skill
  if [[ ${1:-} == --purge ]]; then manage_data check; fi
  if [[ -e $unit || -L $unit ]]; then
    if ! owns_service; then
      echo "Not removing an unowned or modified service: $unit" >&2
      exit 1
    fi
    systemctl --user disable --now fcc-server.service
    state=$(systemctl --user show -p ActiveState --value fcc-server.service)
    [[ $state == inactive || $state == failed ]] || { echo "fcc-server is not stopped" >&2; exit 1; }
    rm -- "$unit" "$unit_receipt"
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
    if os.path.islink(path) or not os.path.isfile(path): continue
    t = open(path).read()
    updated = re.sub(r"\n?(<!-- free-swarm:start -->|# >>> free-swarm >>>).*?(<!-- free-swarm:end -->|# <<< free-swarm <<<)\n?", "\n", t, flags=re.S)
    if updated != t:
        open(path, "w").write(updated)
PY
  echo "If your Claude status line points at fcc-statusline, change it in $CLAUDE_DIR/settings.json."
  if [[ ${1:-} == --purge ]]; then manage_data purge; fi
  echo "Free Claude Code itself: uv tool uninstall free-claude-code"
}
