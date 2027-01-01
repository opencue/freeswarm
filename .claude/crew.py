#!/usr/bin/env python3
# The machine of a crew. `crew.py MARK [ID:COMMIT...]` makes the folders and takes the task of each job out of the session's first
# message, which stands in its log: the tasks are not on GitHub. `crew.py usage ID` counts what the helpers of one job have used.
import glob, json, os, re, subprocess, sys
top = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
logs = sorted(glob.glob((os.environ.get("CLAUDE_CONFIG_DIR") or os.path.expanduser("~/.claude")) + "/projects/**/*.jsonl", recursive=True))
def lines(path):
    with open(path, encoding="utf-8", errors="replace") as f:
        for line in f:
            try: yield json.loads(line)
            except ValueError: pass
def strings(x):
    if isinstance(x, str): yield x
    elif isinstance(x, dict):
        for v in x.values(): yield from strings(v)
    elif isinstance(x, list):
        for v in x: yield from strings(v)
first = re.search(r"^id=(\S+)", open(top + "/.claude/steps.sh").read(), re.M).group(1)
if sys.argv[1] == "usage":
    who = {}
    for f in glob.glob(os.path.join(os.environ.get("TMPDIR") or "/tmp", "fcc-cloud-steps-" + first + ".agent-*")):
        who[f.rsplit(".agent-", 1)[1]] = open(f).read().strip()
    seen = {}
    for f in logs:
        m = re.fullmatch(r"agent-(.+)\.jsonl", os.path.basename(f))
        if (who.get(m.group(1), first) if m else first) != sys.argv[2]: continue
        for d in lines(f):
            m = d.get("message") if isinstance(d, dict) else None
            if isinstance(m, dict) and m.get("usage") and m.get("id"): seen[m["id"]] = m["usage"]
    s = lambda k: sum(u.get(k) or 0 for u in seen.values())
    print("USAGE messages=%d output=%d input=%d cache_write=%d cache_read=%d" % (len(seen), s("output_tokens"), s("input_tokens"),
          s("cache_creation_input_tokens"), s("cache_read_input_tokens")))
    sys.exit()
mark, jobs = sys.argv[1], [(first, None)] + [tuple(a.split(":")) for a in sys.argv[2:]]
text = next((t for f in logs for d in lines(f) for t in strings(d) if "\n<<<< %s %s\n" % (mark, first) in t), None)
if text is None: sys.exit("the tasks are not in the log of this session")
os.makedirs(top + "/crew", exist_ok=True)
for job, commit in jobs:
    folder = top if commit is None else top + "/crew/" + job
    if commit and not os.path.exists(folder):
        if any(subprocess.run(["git", "-C", top] + a).returncode for a in (["fetch", "-q", "origin", commit], ["worktree", "add", "-q", "--detach", folder, commit])):
            print(job, "was stopped meanwhile: start no helper for it"); continue
    task = text.split("\n<<<< %s %s\n" % (mark, job), 1)[1].split("\n>>>> %s %s\n" % (mark, job), 1)[0]
    head, _, task = task.partition("\n\n")   # only what stands before the task itself is filled in
    with open(top + "/crew/" + job + ".md", "w") as f: f.write(head.replace("@FOLDER@", folder).replace("@TOP@", top) + "\n\n" + task + "\n")
    print(job, top + "/crew/" + job + ".md")
