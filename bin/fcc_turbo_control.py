#!/usr/bin/env python3
"""Cloud Turbo mission control: a read-only snapshot of the cloud jobs, tests and gallery of this computer.

It reads only what fcc-cloud and fcc-gallery keep locally; it asks GitHub and the dispatcher nothing, so a state is
the last one that was recorded here. Tasks, briefs, configs and URLs are never put out. What cannot be read is
"unknown" (null in JSON), never 0.
"""
import argparse
import datetime
import html
import json
import os
from pathlib import Path
import re
import stat
import sys
import tempfile
import time

MAX_ENTRIES = 2000   # job folders, gallery items or manifest pages that one snapshot reads
MAX_ROWS = 50        # jobs listed by name
MAX_BYTES = 1 << 16  # of one record
MAX_MANIFEST = 1 << 20
STATES = ("queued", "running", "done", "failed", "lost", "stopped", "unknown")
GEOMETRY = ("overflowPx", "brokenImages", "smallControls", "clippedControls")
SUMS = ("maxOverflowPx",) + GEOMETRY[1:]


def read(path, limit=MAX_BYTES):
    """The text of a small regular file, or None. Links and pipes are not followed or waited for."""
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
        with os.fdopen(fd, "rb") as f:
            if not stat.S_ISREG(os.fstat(f.fileno()).st_mode):
                return None
            data = f.read(limit + 1)
    except OSError:
        return None
    return None if len(data) > limit else data.decode("utf-8", "replace")


def label(value):
    """A job or model name as fcc-cloud writes them; anything else (a path, a URL, a sentence) is not repeated."""
    return value if value and re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._-]{0,79}", value) else "unknown"


def number(value):
    return int(value) if value and re.fullmatch(r"[0-9]{1,12}", value) else None


def provider(model):
    return "claude" if re.match(r"(claude-|sonnet|opus|haiku|fable)", model) else "unknown"


def job_of(folder, now):
    """One job folder of fcc-cloud, or None if it has no readable record."""
    text = read(folder / "job")
    if text is None:
        return None
    # Records are appended to: the last value of a key counts.
    record = dict(line.split("=", 1) for line in text.split("\n") if "=" in line)
    started, limit = number(record.get("started")), number(record.get("time"))
    final = folder / "state"
    state = (read(final) or "").strip() if os.path.lexists(final) else ""
    if state:
        state = state if state in STATES else "unknown"
    elif os.path.lexists(final):
        state = "unknown"
    elif os.path.lexists(folder / "queued"):
        state = "queued"
    elif started is not None and limit is not None and now <= started + limit + 900:
        state = "running"
    else:
        state = "unknown"   # over its time with no result here: the dispatcher has not looked since
    model = label(record.get("model"))
    return {"name": label(record.get("name")), "kind": record.get("kind") or "job", "state": state,
            "model": model, "provider": provider(model), "started": started}


def listing(folder):
    """The entries of a folder, or None if it cannot be listed."""
    try:
        with os.scandir(folder) as found:
            return list(found)
    except OSError:
        return None


def cloud(root, now):
    found = listing(root)
    if found is None:
        return {"jobs": None, "tests": None, "providers": None, "recent": None, "truncated": False, "unreadable": None}
    folders = []
    for entry in found:
        try:   # `clean` may take a folder away meanwhile
            if not entry.name.startswith(".") and entry.is_dir(follow_symlinks=False):
                folders.append((entry.stat(follow_symlinks=False).st_mtime, entry.path))
        except OSError:
            pass
    folders.sort(reverse=True)   # newest first, so that the bound leaves out the oldest
    jobs, tests, providers, recent, unreadable = dict.fromkeys(STATES, 0), dict.fromkeys(STATES, 0), {}, [], 0
    for _, path in folders[:MAX_ENTRIES]:
        job = job_of(Path(path), now)
        if job is None:
            unreadable += os.path.lexists(os.path.join(path, "job"))   # without one it is still being made
        elif job["kind"] == "test":
            tests[job["state"]] += 1
        elif job["kind"] == "job":   # a `host` is a machine that tests share, not a job
            jobs[job["state"]] += 1
            providers[job["provider"]] = providers.get(job["provider"], 0) + 1
            recent.append(job)
    # Open jobs first, so that the bound of the list does not hide them.
    recent.sort(key=lambda j: (j["state"] not in ("running", "queued"), -(j["started"] or 0)))
    rows = [{key: job[key] for key in ("name", "state", "model", "provider")} |
            {"ageSeconds": None if job["started"] is None else max(0, int(now) - job["started"])}
            for job in recent[:MAX_ROWS]]
    book = read(root / f".tests-{datetime.date.fromtimestamp(now).isoformat()}", MAX_MANIFEST)
    tests["startedToday"] = None if book is None else len(book.splitlines())
    return {"jobs": jobs, "tests": tests, "providers": providers, "recent": rows,
            "truncated": len(folders) > MAX_ENTRIES, "unreadable": unreadable}


def gallery(root):
    found = listing(root / "items")
    if found is None:
        return None
    names = sorted((e.name for e in found if e.name.endswith(".json")), reverse=True)
    out = {"cards": 0, "pictures": 0, "unseen": 0, "cloudPictures": 0, "unreadable": 0,
           "truncated": len(names) > MAX_ENTRIES}
    for name in names[:MAX_ENTRIES]:
        try:
            item = json.loads(read(root / "items" / name))
            picture = bool(item["file"])
            out["unseen"] += not item.get("seen")
            out["cards"] += 1
            out["pictures"] += picture
            out["cloudPictures"] += picture and item.get("source") == "cloud"
        except (ValueError, TypeError, KeyError, AttributeError, RecursionError):
            out["unreadable"] += 1
    return out


def geometry(path):
    """Sums over a geometry manifest. A metric that any page lacks or has wrong is unknown, not a partial sum."""
    out = {"pages": None, "truncated": False} | dict.fromkeys(SUMS)
    try:
        pages = json.loads(read(path, MAX_MANIFEST))["pages"]
        if not isinstance(pages, list):
            return out
    except (ValueError, TypeError, KeyError, RecursionError):
        return out
    out["pages"], out["truncated"] = len(pages), len(pages) > MAX_ENTRIES
    if not pages or out["truncated"]:
        return out
    for key, name in zip(GEOMETRY, SUMS):
        values = [page.get(key) if isinstance(page, dict) else None for page in pages]
        if all(type(v) in (int, float) and 0 <= v < 1e12 for v in values):
            # Pixels of overflow do not add up across pages: the worst page is told.
            out[name] = max(values) if key == "overflowPx" else sum(values)
    return out


def roots():
    home = os.environ.get("FCC_HOME") or os.path.expanduser("~/.fcc")
    workers = os.environ.get("FCC_WORKER_DIR") or os.path.join(home, "workers")
    return Path(workers) / ".cloud", Path(os.environ.get("FCC_GALLERY_DIR") or os.path.join(home, "gallery"))


def snapshot(manifest=None, now=None):
    now = time.time() if now is None else now
    workers, pictures = roots()
    return {"generatedAt": int(now)} | cloud(workers, now) | {
        "gallery": gallery(pictures), "geometry": geometry(manifest) if manifest else None}


def shown(value):
    return "unknown" if value is None else str(value)


def sections(data):
    """[(title, [(label, value)])], for both the text and the page."""
    tiles = [("Jobs", data["jobs"], STATES), ("Tests", data["tests"], STATES + ("startedToday",))]
    out = [(title, [(key, shown(values and values[key])) for key in keys]) for title, values, keys in tiles]
    providers = data["providers"]
    out.append(("Providers", [("all", "unknown")] if providers is None else
                [(key, str(count)) for key, count in sorted(providers.items())] or [("jobs", "0")]))
    for title, values, keys in (("Gallery", data["gallery"], ("cards", "pictures", "unseen", "cloudPictures", "unreadable")),
                                ("Geometry", data["geometry"], ("pages",) + SUMS)):
        out.append((title, [(key, shown(values and values[key])) for key in keys]))
    rows = data["recent"]
    out.append(("Recent jobs", [("list", "unknown")] if rows is None else
                [(row["name"], f"{row['state']} · {row['model']}") for row in rows] or [("jobs", "none")]))
    return out


def notes(data):
    out = ["States are the last ones recorded on this computer; GitHub is not asked."]
    if data["unreadable"]:
        out.append(f"{data['unreadable']} job records could not be read.")
    if data["truncated"] or any((data[k] or {}).get("truncated") for k in ("gallery", "geometry")):
        out.append("Truncated: not everything was read, so counts are partial.")
    return out


def stamp(data):
    return datetime.datetime.fromtimestamp(data["generatedAt"], datetime.timezone.utc).strftime("%Y-%m-%d %H:%M:%S UTC")


def as_text(data):
    lines = [f"Cloud Turbo mission control · {stamp(data)}"]
    for title, pairs in sections(data):
        lines.append(title)
        lines += [f"  {key}: {value}" for key, value in pairs]
    return "\n".join(lines + notes(data)) + "\n"


def as_html(data, refresh=None):
    meta = f'<meta http-equiv="refresh" content="{int(refresh)}">' if refresh else ""
    cards = "".join(
        f"<section><h2>{html.escape(title)}</h2><dl>" +
        "".join(f"<div><dt>{html.escape(key)}</dt><dd>{html.escape(value)}</dd></div>" for key, value in pairs) +
        "</dl></section>" for title, pairs in sections(data))
    footer = "".join(f"<p>{html.escape(note)}</p>" for note in notes(data))
    return f"""<!doctype html>
<html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'">{meta}
<title>Cloud Turbo mission control</title>
<style>
:root{{color-scheme:light dark}}
body{{font:16px/1.4 system-ui,sans-serif;margin:0 auto;padding:16px;max-width:1200px}}
h1{{font-size:1.3rem;margin:0}}h2{{font-size:1rem;margin:0 0 8px}}
main{{display:grid;gap:12px;grid-template-columns:minmax(0,1fr)}}
section{{border:1px solid #8886;border-radius:8px;padding:12px}}
dl{{margin:0}}dl div{{display:flex;flex-wrap:wrap;justify-content:space-between;gap:4px 12px}}
dt,dd{{margin:0;overflow-wrap:anywhere;min-width:0}}dd{{font-variant-numeric:tabular-nums}}
@media(min-width:640px){{main{{grid-template-columns:repeat(2,minmax(0,1fr))}}}}
@media(min-width:1000px){{main{{grid-template-columns:repeat(3,minmax(0,1fr))}}}}
</style></head><body>
<h1>Cloud Turbo mission control</h1><p>Snapshot of {html.escape(stamp(data))}</p>
<main>{cards}</main>{footer}
</body></html>
"""


def write(path, text):
    """Replace a file as a whole, readable by its owner only."""
    fd, temp = tempfile.mkstemp(dir=path.parent, prefix=f".{path.name}.")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            f.write(text)
        os.replace(temp, path)
    finally:
        if os.path.exists(temp):
            os.unlink(temp)


def overwrites(out, source):
    """Whether writing into out replaces source, a link on the way to it, or another name of the same file."""
    folder = os.path.realpath(out)
    targets = [os.path.join(folder, name) for name in ("snapshot.json", "index.html")]
    if any(os.path.exists(t) and os.path.exists(source) and os.path.samefile(t, source) for t in targets):
        return True
    path = os.fspath(source)
    for _ in range(40):  # as many links as the kernel follows
        entry = os.path.join(os.path.realpath(os.path.dirname(path)), os.path.basename(path))
        if entry in targets:
            return True
        if not os.path.islink(entry):
            break
        path = os.path.join(os.path.dirname(entry), os.readlink(entry))
    return False


def main(argv=None):
    parser = argparse.ArgumentParser(prog="fcc_turbo_control.py", description="Read-only snapshot of cloud jobs, "
                                     "tests and gallery pictures on this computer. No network, no server.")
    parser.add_argument("--json", action="store_true", help="print JSON instead of text")
    parser.add_argument("--out", metavar="DIR", type=Path, help="write DIR/index.html and DIR/snapshot.json instead")
    parser.add_argument("--geometry", metavar="FILE", type=Path, help="geometry manifest to sum up")
    parser.add_argument("--watch", metavar="SECONDS", type=int, help="again every SECONDS (2-3600), until Ctrl-C")
    args = parser.parse_args(argv)
    if args.watch is not None and not 2 <= args.watch <= 3600:
        parser.error("--watch takes 2 to 3600 seconds")
    if args.out:
        out = args.out.resolve()
        if any(out == root.resolve() or root.resolve() in out.parents for root in roots()):
            parser.error("--out must not be inside the folders that are read")
        if args.geometry and overwrites(out, args.geometry):
            parser.error("--out must not overwrite the --geometry file")
    try:
        while True:
            data = snapshot(args.geometry)
            encoded = json.dumps(data, indent=None if args.watch and not args.out else 2) + "\n"
            if args.out:
                args.out.mkdir(mode=0o700, parents=True, exist_ok=True)
                write(args.out / "snapshot.json", encoded)
                write(args.out / "index.html", as_html(data, args.watch))
            else:
                sys.stdout.write(encoded if args.json else as_text(data))
                sys.stdout.flush()
            if not args.watch:
                return 0
            time.sleep(args.watch)
    except KeyboardInterrupt:
        return 0
    except OSError as error:
        print(f"fcc_turbo_control: cannot write: {error.strerror}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
