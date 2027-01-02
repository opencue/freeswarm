#!/usr/bin/env bash
# Shared install and uninstall logic, sourced by install.sh with errexit and pipefail enabled.
# Keep the lock in the calling shell through service and config changes.
COMMANDS=(fcc fcc-worker fcc-codex-cloud fcc-testdoor fcc-bughunter fcc-diag fcc-accounts fcc-learn fcc-split fcc-flow fcc_graph.py fcc_quality.py fcc_board.py
          fcc_mission.py fcc_control.py fcc_notes.py fcc_waves.py fcc-left
          fcc_capacity.py fcc_conflicts.py fcc_lessons.py fcc_visual.py
          fcc_living.py fcc_team.py fcc_queue.py fcc_ram.py fcc_gx.py fcc_resources.py
          fcc_storage2.py fcc_governor2.py fcc_registry2.py fcc_drafts2.py fcc_context2.py
          fcc_recovery2.py fcc_cost2.py fcc_dashboard2.py fcc_autopilot2.py
          fcc_turbo_matrix.py fcc_turbo_pool.py fcc_turbo_critic.py fcc_turbo_control.py
          fcc_turbo_coordinator.py fcc_turbo_efficiency.py fcc_turbo_visual.mjs fcc_turbo_video.mjs
          claude-fcc-hud fcc-serverstate fcc-cloud fcc-model fcc-sites fcc-gather fcc-tidy fcc-today fcc-loop fcc-ship fcc-check fcc-apart fcc-red fcc-cue fcc-statusline codex-free-swarm fcc-gallery fcc-swarm-page fcc-asks fcc-prs)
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

link_signature() {
  # lstat: the link itself, not the file it points to. Renames preserve it.
  stat -c 'link:%d:%i:%w' -- "$1" && readlink -- "$1" | sha256sum
}

owns_link() {
  local dest=$1 receipt=$2 signature
  [[ -L $dest && -f $receipt && ! -L $receipt ]] || return 1
  signature=$(link_signature "$dest") || return 1
  [[ $(cat "$receipt") == "$signature" ]]
}

install_commands() (
  local f dest stage receipt backup_receipt skill_receipt=$BIN/.$stamp-codex-skill.sha256
  local changed=()
  local -A previous=()
  # One backup per checkout. A copy belongs to us only while both its inode
  # and contents match the receipt. Links need their own receipts too.
  stage=$(mktemp -d "$BIN/.freeswarm.XXXXXXXX")
  rollback() {
    if owns_link "$CODEX_SKILL" "$stage/skill.sha256"; then rm -- "$CODEX_SKILL"; fi
    for f in "${changed[@]}"; do
      dest=$BIN/$f
      receipt=$BIN/.$stamp-$f.sha256
      if [[ -n ${previous[$f]:-} ]]; then
        mv -T -- "${previous[$f]}" "$dest" || return 1
        if [[ ${previous[$f]} == "$dest.bak-$stamp" && ! -e $stage/$f.backup ]]; then
          rm -f -- "$BIN/.$stamp-$f.backup"
        fi
      else
        rm -f -- "$dest"
      fi
      if [[ -e $stage/old-$f.sha256 ]]; then
        mv -T -- "$stage/old-$f.sha256" "$receipt"
      elif [[ ! -e $stage/$f.sha256 ]]; then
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
    if [[ $dest -ef $HERE/bin/$f && ( ! -L $dest || $LINK_ONLY == 1 ) ]]; then
      continue
    elif owns_copy "$dest" "$receipt" || { [[ $dest -ef $HERE/bin/$f ]] && owns_link "$dest" "$receipt"; }; then
      previous[$f]=$stage/old-$f
    elif [[ -e $dest || -L $dest ]]; then
      backup_receipt=$BIN/.$stamp-$f.backup
      [[ ! -e $dest.bak-$stamp && ! -L $dest.bak-$stamp && ! -e $backup_receipt && ! -L $backup_receipt ]] ||
        die "Backup already exists for $f"
      if [[ -L $dest ]]; then
        link_signature "$dest" > "$stage/$f.backup"
      else
        [[ -f $dest ]] || die "Not backing up a special file: $dest"
        { stat -c '%d:%i' -- "$dest"; sha256sum < "$dest"; } > "$stage/$f.backup"
      fi
      previous[$f]=$dest.bak-$stamp
    fi
    if (( LINK_ONLY )); then
      ln -sT -- "$HERE/bin/$f" "$stage/$f"
      link_signature "$stage/$f" > "$stage/$f.sha256"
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
    if [[ -f $stage/$f.backup ]]; then
      mv -T -- "$stage/$f.backup" "$BIN/.$stamp-$f.backup"
    fi
    if [[ -f $receipt ]]; then mv -T -- "$receipt" "$stage/old-$f.sha256"; fi
    mv -T -- "$stage/$f" "$dest"
    mv -T -- "$stage/$f.sha256" "$receipt"
    if [[ ${previous[$f]:-} == "$dest.bak-$stamp" ]]; then ok "backed up $dest.bak-$stamp"; fi
  done
  ok "${COMMANDS[*]}"
  if (( CODEX )); then
    mkdir -p "$(dirname "$CODEX_SKILL")"
    if [[ ! $CODEX_SKILL -ef $HERE/skills/free-swarm ]]; then
      [[ ! -L $skill_receipt && ( ! -e $skill_receipt || -f $skill_receipt ) ]] || die "Unsafe skill receipt"
      ln -sT -- "$HERE/skills/free-swarm" "$CODEX_SKILL"
      link_signature "$CODEX_SKILL" > "$stage/skill.sha256"
      mv -T -- "$stage/skill.sha256" "$skill_receipt"
    fi
    ok "Codex: start a new thread and use \$free-swarm"
  fi
  trap - EXIT
  rm -rf -- "$stage"
)

uninstall_commands() {
  local f dest backup backup_receipt receipt=$BIN/.$stamp-codex-skill.sha256
  if [[ $CODEX_SKILL -ef $HERE/skills/free-swarm ]] && owns_link "$CODEX_SKILL" "$receipt"; then
    rm -- "$CODEX_SKILL" "$receipt"
  fi
  for f in "${COMMANDS[@]}"; do
    dest=$BIN/$f
    backup=$dest.bak-$stamp
    receipt=$BIN/.$stamp-$f.sha256
    backup_receipt=$BIN/.$stamp-$f.backup
    [[ -s $receipt && -f $receipt && ! -L $receipt ]] || continue
    if [[ -L $dest ]]; then
      [[ $dest -ef $HERE/bin/$f || $(readlink -- "$dest") == "$HERE/bin/$f" ]] || continue
      owns_link "$dest" "$receipt" || continue
    elif [[ -e $dest ]]; then
      [[ ${1:-} != --link-only && ! $dest -ef $HERE/bin/$f ]] && owns_copy "$dest" "$receipt" || continue
    elif [[ ${1:-} == --link-only ]]; then
      # An absent full copy is not a missing symlink. Leave its backup alone.
      [[ $(cat "$receipt") == link:* ]] || continue
    fi
    if [[ -e $backup || -L $backup || -e $backup_receipt || -L $backup_receipt ]]; then
      if ! owns_link "$backup" "$backup_receipt" && ! owns_copy "$backup" "$backup_receipt"; then
        echo "Leaving unverified backup and command alone: $backup" >&2
        continue
      fi
      mv -T -- "$backup" "$dest"
      rm -- "$backup_receipt"
    else
      rm -f -- "$dest"
    fi
    rm -- "$receipt"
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
import json, os, re, secrets, shutil, subprocess, sys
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
        json.dump({"path":str(data), "owner":token, "device":data.stat().st_dev, "inode":data.stat().st_ino}, out)
else:
    if (not data.is_dir() or data.stat().st_uid != os.getuid() or marker.is_symlink()
            or data.stat().st_dev != record.get("device") or data.stat().st_ino != record.get("inode")
            or not marker.is_file() or marker.read_text() != record["owner"]):
        refuse()
    if op in ("idle", "purge"):
        # A manual server need not have a unit. Check for both the process
        # and a listener on the data directory's port; unknown is not idle.
        env = data / ".env"
        if env.is_symlink() or not env.is_file():
            refuse()
        ports = {8082}
        for line in env.read_text().splitlines():
            if re.match(r"\s*(?:export\s+)?PORT\b", line, re.I):
                match = re.fullmatch(r"""\s*(?:export\s+)?PORT\s*=\s*(['"]?)(\d{1,5})\1\s*(?:#.*)?""", line, re.I)
                if not match or not 1 <= int(match[2]) <= 65535:
                    refuse()
                ports.add(int(match[2]))
        try:
            if subprocess.run(["pgrep", "-u", str(os.getuid()), "-x", "fcc-server"], stdout=subprocess.DEVNULL, timeout=5).returncode != 1:
                refuse()
            for port in ports:
                if subprocess.check_output(["ss", "-H", "-ltn", f"sport = :{port}"], timeout=5).strip():
                    refuse()
        except (OSError, subprocess.SubprocessError):
            refuse()
    if op == "purge":
        shutil.rmtree(data)
        receipt.unlink()
        print("Removed", data)
PY
}

# Record only what we wrote. Never adopt someone else's identical skill or
# marker. A changed or replaced file is left to its owner, even on reinstall.
integration() {
  python3 -I - "$1" "$2" "$3" "$BIN/.$stamp-$2.receipt" "${4:-}" <<'PY'
import hashlib, json, os, sys, tempfile
from pathlib import Path
action, kind, path, receipt, source = sys.argv[1:]
path, receipt = Path(path).absolute(), Path(receipt)
def skip():
    print(f"Leaving existing or modified {path} alone.", file=sys.stderr)
    sys.exit(0)
if action == "remove" and not receipt.exists():
    sys.exit(0)
if path.parent.is_symlink() or any(
        p.is_symlink() or (p.exists() and (not p.is_file() or p.stat().st_nlink != 1))
        for p in (path, receipt)):
    skip()

def signature(data):
    st = path.stat()
    return [str(path), st.st_dev, st.st_ino, hashlib.sha256(data).hexdigest()]

exists = path.exists()
data = path.read_bytes() if exists else b""
original = signature(data) if exists else None
owned = receipt.exists()
if owned:
    record = json.loads(receipt.read_bytes())
    if not exists or signature(data) != record["signature"]:
        skip()
    # We only append marked blocks; preserve every original byte on removal.
    if kind in ("claude", "tmux"):
        data = data[:record["offset"]]
elif exists and kind == "skill":
    skip()

if kind == "status":
    settings = json.loads(data or b"{}")
    if owned:
        settings.pop("statusLine", None)
    elif "statusLine" in settings:
        skip()
    if action == "install":
        settings["statusLine"] = {"type": "command", "command": source, "refreshInterval": 30}
    result = (json.dumps(settings, indent=2) + "\n").encode()
elif kind == "skill":
    result = Path(source).read_bytes() if action == "install" else None
else:
    start, end = b"# >>> free-swarm >>>", b"# <<< free-swarm <<<"
    if kind == "claude":
        start, end = b"<!-- free-swarm:start -->", b"<!-- free-swarm:end -->"
    if start in data or end in data:
        skip()
    result = data
    if action == "install":
        body = Path(source).read_bytes().rstrip()
        if kind == "tmux":
            body = b"\n".join(line for line in body.splitlines() if not line.startswith(b"#"))
        result += (b"\n" if data and not data.endswith(b"\n") else b"") + b"\n".join([start, body, end, b""])

def unchanged():
    if path.is_symlink() or not path.is_file() or path.stat().st_nlink != 1 or signature(path.read_bytes()) != original:
        skip()

if result is None:
    unchanged()
    path.unlink()
else:
    path.parent.mkdir(parents=True, exist_ok=True)
    out = tempfile.NamedTemporaryFile(dir=path.parent, delete=False)
    pending = Path(out.name)
    try:
        with out:
            out.write(result)
        if exists:
            unchanged()
            pending.chmod(path.stat().st_mode & 0o777)
            os.replace(pending, path)
        else:
            # Do not replace a file another installer created in between.
            os.link(pending, path)
    finally:
        pending.unlink(missing_ok=True)
if action == "remove":
    receipt.unlink()
else:
    with tempfile.NamedTemporaryFile(dir=receipt.parent, mode="w", delete=False) as out:
        json.dump({"signature": signature(result), "offset": len(data)}, out)
    os.replace(out.name, receipt)
print("Updated", path)
PY
}

require_stopped() {
  local state
  state=$(systemctl --user show -p ActiveState --value fcc-server.service) &&
    [[ $state == inactive || $state == failed ]] ||
    { echo "Cannot confirm fcc-server is stopped; leaving data in place." >&2; exit 1; }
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
  if [[ ${1:-} == --purge ]]; then manage_data check; fi
  if [[ ! -e $unit_receipt && ! -L $unit_receipt && ${1:-} != --purge ]]; then
    : # --no-systemd: leave even an active external service alone.
  elif [[ -e $unit || -L $unit ]]; then
    if ! owns_service; then
      echo "Not removing an unowned or modified service: $unit" >&2
      exit 1
    fi
    systemctl --user disable --now fcc-server.service
    require_stopped
    if [[ ${1:-} == --purge ]]; then manage_data idle; fi
    rm -- "$unit" "$unit_receipt"
    systemctl --user daemon-reload
  else
    require_stopped
    if [[ ${1:-} == --purge ]]; then manage_data idle; fi
  fi
  uninstall_commands
  integration remove skill "$CLAUDE_DIR/skills/free-swarm/SKILL.md"
  integration remove claude "$CLAUDE_DIR/CLAUDE.md"
  integration remove status "$CLAUDE_DIR/settings.json"
  integration remove tmux "$HOME/.tmux.conf"
  if [[ ${1:-} == --purge ]]; then
    require_stopped
    manage_data purge
  fi
  echo "Free Claude Code itself: uv tool uninstall free-claude-code"
}
