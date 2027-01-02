#!/usr/bin/env bash
id=0102-131031-fcc-ido-review-8178 from=72fef715b4baad0e19715bdc4680d9849452178e base=72fef715b4baad0e19715bdc4680d9849452178e crew='' max=40
black_out=$'SECRETS = [\n    re.compile(r"-----BEGIN [A-Z ]{0,40}PRIVATE KEY-----.*?(?:-----END [A-Z ]{0,40}PRIVATE KEY-----|\\Z)", re.S),\n    re.compile(r"(?<![\\w-])(?:(?:whsec|re|vcp|gh[oprsu]|github_pat|npm|hf|sb[ps]|dop_v1|haszno|hszn?|hk|[srp]k_(?:live|test))_|(?:sk|glpat|nvapi|xox[abprs])-|AIza)(?=[\\w-]{0,80}\\d)[\\w-]{16,}"),\n    re.compile(r"\\bAKIA[A-Z0-9]{16}\\b"),\n    re.compile(r"(?<![\\w-])eyJ[\\w-]{8,}\\.[\\w-]{8,}(?:\\.[\\w-]+)?"),\n    re.compile(r"(?i)(?<=bearer )[\\w.~+/=:-]{8,}"),\n    re.compile(r"(?i)(?<=basic )(?=[a-z+/]{0,80}[\\d=])[a-z0-9+/=]{12,}"),\n    re.compile(r"(?<=://)[^\\s/:@]{0,200}:[^\\s/@]{1,300}(?=@)"),\n    re.compile(r"(?<![\\w.+-])[\\w.+-]{1,80}@[\\w-]{1,80}(?:\\.[\\w-]{1,40}){1,6}"),\n]\n# NAME=value, "name": value, | name | value | and --name value, wherever the telling word stands in the name.\nNAMED = re.compile(r"""(?ix)\n    ( (?<![\\w-]) (?=[\\w-]{0,60}?(?:passw(?:or)?d|passphrase|pwd|jelsz[oóa]|secret|token|cookie|api[_-]?key|access[_-]?key|private[_-]?key|credential|_basic|_auth))\n      [\\w-]{3,100} (?:[ ]key)? ["\'`*]{0,4}\n      (?: \\s{0,9}[:=|]["\'`*]{0,4}\\s{0,9}["\'`*]{0,4} | [ ]{1,4}(?:is[ ])?(?=["\'`]?[^\\s"\'`]{0,80}\\d)["\'`]? ) )\n    (?!•) ( (?<=")[^"\\n]{4,} | (?<=\')[^\'\\n]{4,} | [^\\s"\'`|]{6,} )""")\n\n\ndef black_out(text):\n    text = str(text or "")\n    for pattern in SECRETS:   # first: "token: Bearer abc" must lose abc, not the word Bearer\n        text = pattern.sub("•••", text)\n    return NAMED.sub(r"\\1•••", text)'
# A hook after each tool call: at the limit it asks the worker to hand over, and every 5 calls again. It never fails a call.
# With `asked` it answers a request for permission: always no, never yes. Nobody clicks there, and the session would stand until its end.
count=${TMPDIR:-/tmp}/fcc-cloud-steps-$id
# On the machine of a crew a helper names its folder in its first call; from then on its calls are those of that job, with that job's
# own copy of this script. What nobody has named is the first job's, which works in the top folder.
if [[ -d ${CLAUDE_PROJECT_DIR:-/nowhere}/crew && ${1:-} != beat && ${1:-} != during ]]; then
  told=$(cat); agent=$(grep -oE '"agent_id": *"[A-Za-z0-9_-]+"' <<< "$told" | head -n 1); agent=${agent%\"} agent=${agent##*\"}
  if [[ -n $agent ]]; then
    # The first folder in the text, for a task may name that of another job.
    one=$(grep -oE '/crew/[0-9]{4}-[0-9]{6}-[a-z0-9-]+' <<< "$told" | head -n 1); one=${one#/crew/}
    [[ -s $count.agent-$agent || -z $one || ! -e $CLAUDE_PROJECT_DIR/crew/$one.md ]] || echo "$one" > "$count.agent-$agent"
    one=$(cat "$count.agent-$agent" 2> /dev/null)
    if [[ -n $one && $one != "$id" && -f $CLAUDE_PROJECT_DIR/crew/$one/.claude/steps.sh ]]; then
      export CLAUDE_PROJECT_DIR=$CLAUDE_PROJECT_DIR/crew/$one; exec bash "$CLAUDE_PROJECT_DIR/.claude/steps.sh" "$@" <<< "$told"
    fi
  fi
  exec <<< "$told"
  lead=${agent:+no}; lead=${lead:-yes}
fi
later() { touch -d '-240 seconds' "$count.beat"; }   # GitHub did not take it: once more in a minute, not in five
rested() { (( $(date +%s) - $(stat -c %Y "$count.beat" 2>/dev/null || echo 0) >= 300 )); }
# A sign of life for the computer that waits: a commit without files of the repository on a branch of its own. What it has sent is kept in .sent, for
# when the branch is gone or another session's, this one's job is over or was given to that one, and it stays silent. Each session has
# a start commit of its own, and a commit to begin from: another one on GitHub, or job/ made from another one, means the same, also for
# a session that wakes up only then, has sent nothing yet, and may even have been cloned from the start branch of the one after it.
beat() {  # STEP
  local ref=refs/heads/fcc-cloud/$id-beat there new all start saved note tree
  cd -- "${CLAUDE_PROJECT_DIR:?}" && exec 9>> "$count.lock" && flock -n 9 && rested && touch "$count.beat" || return
  all=$(timeout 30 git ls-remote origin "$ref" "refs/heads/fcc-cloud/$id-start") || { later; return; }
  there=$(awk -v ref="$ref" '$2 == ref { print $1 }' <<< "$all") start=$(awk -v ref="$ref" '$2 != ref { print $1 }' <<< "$all")
  # Its start is gone: the job was stopped or is over. A helper of a crew is told so, for no message reaches it alone.
  [[ -n $start ]] || { [[ -z $crew ]] || touch "$count.over"; return; }
  [[ $start == "$(cat "$count.start")" ]] || { touch "$count.over"; return; }
  if [[ -n $from && -e job/.git ]] && ! git -C job merge-base --is-ancestor "$from" HEAD 2> /dev/null &&
    ! git -C job rev-list -g HEAD 2> /dev/null | grep -xF "$from" > /dev/null; then touch "$count.over"; return; fi
  if [[ -z $there ]]; then [[ ! -e $count.arrived ]] || return
  elif [[ -s $count.sent ]]; then grep -qxF "$there" "$count.sent" || return; fi
  # Where it stands, for who waits: its commits so far, and the line it wrote itself (the brief asks for it).
  saved=$(git -C job rev-list --count --first-parent --no-merges "$base..HEAD" 2> /dev/null) || saved=
  # An ordinary file with one name only: what a link points to would be published, and a pipe would hold this up for ever. It is looked at
  # after it was opened, so that nothing can be put in its place in between. Without the filter nothing is sent.
  note=$(black_out=$black_out timeout 5 python3 -I -c '
import os, re, stat
exec(os.environ["black_out"])
f = os.open("progress", os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
s = os.fstat(f)
if stat.S_ISREG(s.st_mode) and s.st_nlink == 1:
    raw = os.read(f, 4000)
    line, end, _ = raw.decode().partition("\n")
    # In this order: a control character inside a name, or a cut inside a password, would hide it from the filter.
    if end or len(raw) < 4000:
        os.write(1, black_out(re.sub(r"[\x00-\x1f\x7f-\x9f]", "", line))[:200].encode())
' 2> /dev/null)
  # Its one file tells Vercel not to build it (no_deploy).
  tree=$(printf '100644 blob %s\tvercel.json\n' "$(printf '{"git": {"deploymentEnabled": false}}\n' | git hash-object -w --stdin)" | git mktree) || return
  new=$(GIT_AUTHOR_NAME=fcc-cloud GIT_AUTHOR_EMAIL=fcc-cloud@localhost GIT_COMMITTER_NAME=fcc-cloud GIT_COMMITTER_EMAIL=fcc-cloud@localhost \
    git commit-tree $([[ -z $there || ! -s $count.sent ]] || echo "-p $there") -m "beat $1${saved:+$'\n\n'saved=$saved}${note:+$'\n\n'note=$note}" "$tree") || return
  echo "$new" >> "$count.sent"
  timeout 30 git push -q --no-verify --force-with-lease="$ref:$there" origin "$new:$ref" && touch "$count.arrived" || later
}
export GIT_TERMINAL_PROMPT=0
[[ -s $count.start ]] || git -C "${CLAUDE_PROJECT_DIR:-.}" rev-parse HEAD > "$count.start" 2> /dev/null
if [[ ${1:-} == beat ]]; then beat "$2"; exit 0; fi
# One command may run for 20 minutes, and no call ends meanwhile: one loop beats while a command runs, but for 25 minutes at most, so
# that one that hangs is not taken for work.
if [[ ${1:-} == during ]]; then
  exec 8>> "$count.during"; flock -w 2 8 || exit 0
  while sleep 30; do
    [[ -n $(find "${count%/*}" -maxdepth 1 -name "${count##*/}.open-*" -mmin -25 2> /dev/null) ]] || exit 0
    ! rested || ( beat "$(stat -c %s "$count" 2> /dev/null || echo 0)" ) > /dev/null 2>&1
  done
  exit 0
fi
if [[ ${1:-} == asked ]]; then
  # The refused command never ran, and no hook tells its end. It is the one that began last.
  ! grep -qE '"tool_name": *"Bash"' 2> /dev/null || rm -f -- "$(ls -t "$count".open-* 2> /dev/null | head -n 1)"
  echo '{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"deny","message":"Refused by itself: this call needs a permission, and nobody is here to give it. Do not send it again as it is, and do not get the same risky effect by a detour. If only its form was the trouble, write it so that it is plainly safe: files with the Write and Edit tools instead of a heredoc, rm only with a literal path inside job/ or /tmp, one plain command in each call. If the action itself needs permission, leave it out, go on with the rest, and name it in your report."}}}'
  exit 0
fi
# Of what the hook is told only the number of the call is used.
call=$(grep -oE '"tool_use_id": *"[A-Za-z0-9_-]+"' 2> /dev/null | tail -n 1); call=${call%\"}; call=$count.open-${call##*\"}
if [[ ${1:-} == begins ]]; then
  : > "$call"; setsid -f bash "$0" during > /dev/null 2>&1 < /dev/null; exit 0
fi
rm -f -- "$call"
[[ ${1:-} == failed ]] || printf . >> "$count" 2>/dev/null   # a byte for each call: calls that end together do not lose one
n=$(stat -c %s "$count" 2>/dev/null)
! rested || setsid -f bash "$0" beat "${n:-0}" > /dev/null 2>&1 < /dev/null
# The leader of a crew works for all of them: what ends the first job, or its steps, does not end the machine.
[[ ${lead:-no} == no ]] || exit 0
if [[ -e $count.over ]]; then
  printf '{"hookSpecificOutput":{"hookEventName":"%s","additionalContext":"STOP: this job was stopped or given to another session. Do nothing more, push nothing, end your turn."}}\n' \
    "$([[ ${1:-} == failed ]] && echo PostToolUseFailure || echo PostToolUse)"
  exit 0
fi
[[ ${1:-} != failed && -n $n ]] && (( max > 0 )) 2>/dev/null || exit 0
(( n >= max && (n - max) % 5 == 0 )) || exit 0
printf '{"hookSpecificOutput":{"hookEventName":"PostToolUse","additionalContext":"STEP LIMIT: %d tool calls are used. Unless you are done within a few more calls, finish now: commit what you have in job/, then end as the brief says, but with FCC-CLOUD %s more as the first line and a handover as the body (what is done, what is left, where things are), the USAGE line last, and push. Another session goes on from there."}}\n' "$n" "$id"
exit 0
