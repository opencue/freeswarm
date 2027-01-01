"""For fcc-swarm-page: the pull request of a swarm with its state now, and a worker's answer taken apart for a page to draw.

Nothing here writes: git and gh are only asked. What they and the workers say is data; the page escapes it."""
import json, os, re, subprocess

REPO = re.compile(r"github\.com[:/]([\w.-]{1,100}/[\w.-]{1,100}?)(?:\.git)?/?$")
LINK = re.compile(r"https://github\.com/([\w.-]{1,100}/[\w.-]{1,100})/pull/(\d{1,9})\b")
TRUNK = {"", "HEAD", "main", "master", "dev"}
FIELDS = "number,title,url,state,isDraft,mergeable,reviewDecision,statusCheckRollup,additions,deletions,changedFiles,headRefName,baseRefName,isCrossRepository"
FINAL = {"merged", "closed"}


# ---- the pull request -----------------------------------------------------------------
def ask(*words, cwd=None):
    """What a command prints; None when it failed."""
    try:
        done = subprocess.run(words, cwd=cwd, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                              text=True, errors="replace", timeout=40)
    except (OSError, subprocess.SubprocessError):
        return None
    return done.stdout if done.returncode == 0 else None


def home_of(folder):
    """(owner/name, branch) of the folder a worker worked in; empty where there is none."""
    if not folder or not os.path.isdir(folder):
        return "", ""
    repo = REPO.search((ask("git", "-C", folder, "remote", "get-url", "origin") or "").strip())
    branch = (ask("git", "-C", folder, "rev-parse", "--abbrev-ref", "HEAD") or "").strip()
    return (repo[1], branch) if repo and branch not in TRUNK else (repo[1] if repo else "", "")


def checks_of(rollup):
    """(green, red, running). A status named …/gate is the repository's own verdict: then only that one counts."""
    rollup = [c for c in rollup or [] if isinstance(c, dict)]
    gates = [c for c in rollup if str(c.get("context") or "").endswith("/gate")]
    green = red = running = 0
    for check in gates or rollup:
        says = str(check.get("conclusion") or check.get("state") or "").upper()
        if says in ("SUCCESS", "NEUTRAL", "SKIPPED"):
            green += 1
        elif says in ("FAILURE", "ERROR", "TIMED_OUT", "CANCELLED", "ACTION_REQUIRED", "STARTUP_FAILURE"):
            red += 1
        else:
            running += 1
    return green, red, running


def standing(pull):
    """One word for where a pull request is: merged, closed, conflict, red, changes, running, draft, ready or open."""
    if pull.get("state") in ("MERGED", "CLOSED"):
        return pull["state"].lower()
    green, red, running = checks_of(pull.get("statusCheckRollup"))
    if pull.get("mergeable") == "CONFLICTING":
        return "conflict"
    if red:
        return "red"
    if pull.get("reviewDecision") == "CHANGES_REQUESTED":
        return "changes"
    if running:
        return "running"
    if pull.get("isDraft"):
        return "draft"
    return "ready" if green and pull.get("mergeable") == "MERGEABLE" else "open"


def told(pull, repo):
    green, red, running = checks_of(pull.get("statusCheckRollup"))
    return {"repo": repo, "number": int(pull["number"]), "title": str(pull.get("title") or ""), "branch": str(pull.get("headRefName") or ""),
            "base": str(pull.get("baseRefName") or ""), "url": f"https://github.com/{repo}/pull/{int(pull['number'])}", "is": standing(pull),
            "green": green, "red": red, "running": running, "draft": bool(pull.get("isDraft")),
            # GitHub works it out after every push: until then this look is no news.
            "sure": pull.get("state") != "OPEN" or pull.get("mergeable") != "UNKNOWN",
            **{k: int(pull.get(k) or 0) for k in ("additions", "deletions", "changedFiles")}}


def one(text):
    try:
        found = json.loads(text or "")
    except ValueError:
        return None
    return found


def pulls(workers):
    """The pull requests of these workers, newest first. A branch without one comes as {"is": "none"}; one that could not be asked as "unknown"."""
    found, without = {}, []
    for repo, branch in dict.fromkeys((w.get("repo") or "", w.get("branch") or "") for w in workers):
        if not repo or branch in TRUNK:
            continue
        answer = one(ask("gh", "pr", "list", "--repo", repo, "--head", branch, "--state", "all", "--limit", "5", "--json", FIELDS))
        bare = {"repo": repo, "branch": branch, "url": f"https://github.com/{repo}/pulls?q=is%3Apr+head%3A{branch.replace('/', '%2F')}"}
        # A fork may have a branch of the same name: that one is a stranger's.
        answer = [p for p in answer if not p.get("isCrossRepository")] if isinstance(answer, list) else answer
        if not isinstance(answer, list):
            without.append({**bare, "is": "unknown", "sure": False})
        elif not answer:
            without.append({**bare, "is": "none", "sure": True})
        else:
            best = max(answer, key=lambda p: (p.get("state") == "OPEN", int(p.get("number") or 0)))
            found[repo, int(best["number"])] = told(best, repo)
    if not found:   # a worker that looked at somebody else's pull request names it
        named = [(m[1], int(m[2])) for w in workers for m in LINK.finditer(w.get("answer") or "") if not w.get("repo") or m[1] == w["repo"]]
        for repo, number in list(dict.fromkeys(named))[:3]:
            answer = one(ask("gh", "pr", "view", str(number), "--repo", repo, "--json", FIELDS))
            if isinstance(answer, dict) and answer.get("number"):
                found[repo, number] = told(answer, repo)
    if not found:
        return without[:3]
    # One that could not be asked stays in sight, or the page would seem to be over without it.
    return sorted(found.values(), key=lambda p: -p["number"]) + [p for p in without if p["is"] == "unknown"][:3]


def mark(found):
    """What a page showed of its pull requests, to tell later whether it is out of date. None: nobody knows now."""
    if not all(p.get("sure") for p in found):
        return None
    return [[p["repo"], p.get("number") or p["branch"], p["is"], p.get("green", 0), p.get("red", 0)] for p in found]


def is_over(marked):
    return not marked or all(row[2] in FINAL for row in marked)


# ---- what a worker changed ------------------------------------------------------------
def changed(patch):
    """[(path, added, removed)] of a patch."""
    files, body = [], False
    for line in patch.splitlines():
        if line.startswith("diff --git "):
            files.append([line.rpartition(" b/")[2], 0, 0])
            body = False
        elif line.startswith("@@"):
            body = True
        elif files and body and line[:1] in "+-" and line:
            files[-1][1 if line[0] == "+" else 2] += 1
    return [tuple(f) for f in files]


# ---- what a worker answered -----------------------------------------------------------
KINDS = (   # the first that fits
    ("better", r"mi lett jobb|what (?:got|is) better"),
    ("ask", r"(?:open )?questions?\b|kérdés"),
    ("warn", r"warnings?\b|keep in mind|watch out|attention|risks?\b|erre figyelj|figyelem|figyelmeztet|kockázat"),
    ("open", r"not (?:checked|tested|done|verified|run)|unsure|limits?\b|open points|(?:nem|nincs) (?:ellenőr|próbál|tesztel|futott)|bizonytalan|korlát|nyitott"),
    ("checks", r"checks?\b|tests?\b|verif|ellenőrz|teszt"),
    ("files", r"files?\b|fájl"),
    ("why", r"assumptions?|decisions?|choices|feltevés|döntés|feltételez"),
    ("what", r"what\b|done\b|result|summary|changes?\b|mit\b|eredmény|összefogl|változ"),
)
SHOUTED = re.compile(r"[A-ZÁÉÍÓÖŐÚÜŰ][A-ZÁÉÍÓÖŐÚÜŰ /&-]{2,50}(?:\s*\([^\n]{1,160}\))?:?")
TITLED = re.compile(r"[A-ZÁÉÍÓÖŐÚÜŰ][^.!?:`]{1,70}:")
INLINE = re.compile(r"((?i:warnings?|risks?|keep in mind|watch out|attention|(?:open )?questions?(?: for (?:the owner|you))?|figyelem|figyelmeztetés(?:ek)?|kockázat(?:ok)?|erre figyelj|kérdés(?:ek)?(?: hozzád)?)"
                    r"|Not (?:checked|tested|done|verified)|Limits?|Unsure|Assumptions?|Checks?|Tests?|Nem ellenőriztem|Korlátok?): +(?=\S)")
NOTHING = re.compile(r"(?i)[\s*_.–—-]*(?:none|nothing|no|n/a|nincs(?:en|enek)?|nem volt)?[\s*_.–—-]*")   # "Questions: none" asks nothing
BULLET = re.compile(r"(\s*)(?:[-*•]|\d{1,2}[.)])\s+")
EXIT = re.compile(r"\bexit(?: code)?[ :=]+(\d{1,3})\b", re.I)


def kind_of(title):
    return next((kind for kind, words in KINDS if re.match(rf"(?i)(?:{words})", title)), "other")


def verdict(text):
    """ok, bad, none (it gave no result) or "" (it does not say) of one line about a check."""
    if re.search(r"(?i)\bno result\b|nincs eredmény|\bnot run\b|nem futott", text):
        return "none"
    codes = [int(n) for n in EXIT.findall(text)]
    if codes:
        return "bad" if any(codes) else "ok"
    if re.search(r"(?i)\b[1-9]\d* (?:tests? )?(?:failed|failures?|errors?)\b|\bfailed\b|elbukott|piros", text):
        return "bad"
    return "ok" if re.search(r"(?i)\bpass(?:ed|es)?\b|\bgreen\b|zöld|sikeres", text) else ""


def sections(answer):
    """[{kind, title, blocks}]; a block is ("p" | "li" | "pre", text). Lines that were only broken for width are joined again."""
    parts = [{"kind": "what", "title": "", "blocks": []}]
    fence, gap = False, True

    def open_part(title):
        parts.append({"kind": kind_of(title), "title": title, "blocks": []})

    for line in answer.splitlines():
        blocks, bare = parts[-1]["blocks"], line.strip()
        if bare.startswith("```"):
            fence = not fence
            if fence:
                blocks.append(["pre", ""])
            gap = True
            continue
        if fence:
            blocks[-1][1] += line + "\n"
            continue
        if not bare or re.fullmatch(r"[-=_*]{3,}", bare):
            gap = True
            continue
        if re.match(r"USAGE messages=\d+", bare):
            continue
        heading = re.fullmatch(r"#{1,6}\s+(.+?)\s*#*", bare) or re.fullmatch(r"\*\*([^*]{2,80})\*\*:?", bare)
        if heading or SHOUTED.fullmatch(bare) or gap and TITLED.fullmatch(bare):
            open_part((heading[1] if heading else bare).rstrip(":").strip())
            gap = True
            continue
        inline = INLINE.match(bare)
        # A question or a warning written in one line ends with its paragraph: what follows it asks nothing.
        if not inline and gap and blocks and parts[-1].get("inline") and parts[-1]["kind"] in ("ask", "warn") and (not BULLET.match(line) or NOTHING.fullmatch(blocks[0][1])):
            open_part("")
            parts[-1]["kind"], blocks = "what", parts[-1]["blocks"]
        if inline:
            open_part(inline[1])
            parts[-1]["inline"] = True
            parts[-1]["blocks"].append(["p", bare[inline.end():]])
        elif bare.startswith("|"):
            if gap or not blocks or blocks[-1][0] != "pre":
                blocks.append(["pre", ""])
            blocks[-1][1] += bare + "\n"
        elif BULLET.match(line):
            blocks.append(["li", line[BULLET.match(line).end():].strip()])
        elif blocks and blocks[-1][0] == "li" and (not gap or line[:1].isspace()) or blocks and blocks[-1][0] == "p" and not gap:
            blocks[-1][1] += " " + bare
        else:
            blocks.append(["p", bare])
        gap = False
    return [p for p in parts if p["blocks"]]
