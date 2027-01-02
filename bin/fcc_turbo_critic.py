#!/usr/bin/env python3
"""Offline visual critic for a geometry report and before/after screenshots.

It only reads the report and the pictures and prints JSON. It starts no worker,
paid job or network request; the only program it may run is ImageMagick (--diff).

Report: {"pages":[{"name","width","theme","phase","overflowPx","brokenImages",
"smallControls","clippedControls"}]}, phase "before" or "after", one entry each.
Pictures: NAME-THEME-PHASE-WIDTH.png (1x, 2x or 3x of WIDTH).
"""
import argparse
import json
import os
import re
import shutil
import stat
import struct
import subprocess
import sys
import tempfile
import time
import zlib

MAX_ROUNDS = 3
MAX_REPORT = 256 * 1024
MAX_PAGES = 12 * 8 * 2  # visual: states × widths × themes per phase
MAX_PNG = 8 * 1024 * 1024
MAX_PIXELS = 20_000_000
MAX_RAW = 96 * 1024 * 1024  # inflated scanlines: MAX_PIXELS of 8-bit RGBA fit
# PNG colour type: (samples a pixel, allowed bit depths); Adam7 pass: (x0, y0, dx, dy)
COLOURS = {0: (1, (1, 2, 4, 8, 16)), 2: (3, (8, 16)), 3: (1, (1, 2, 4, 8)), 4: (2, (8, 16)), 6: (4, (8, 16))}
ADAM7 = ((0, 0, 8, 8), (4, 0, 8, 8), (0, 4, 4, 8), (2, 0, 4, 4), (0, 2, 2, 4), (1, 0, 2, 2), (0, 1, 1, 2))
MAX_FILES = 1000
DIFF_SECONDS, DIFF_TOTAL_SECONDS = 20, 60
NAME = r"[a-z0-9](?:[a-z0-9_-]{0,62}[a-z0-9])?"
THEME = r"[a-z0-9]{1,16}"
PICTURE = re.compile(rf"{NAME}-{THEME}-(?:before|after)-[1-9][0-9]{{2,3}}\.png")
PHASES = ("before", "after")
DEFECTS = {
    "overflowPx": ("overflow", "Remove the horizontal overflow: let the widest element wrap, shrink or scroll inside its own box."),
    "clippedControls": ("clipped_controls", "Keep every control fully visible: remove the fixed size or hidden overflow that cuts it off."),
    "brokenImages": ("broken_images", "Fix the image source or asset so that every image loads."),
    "smallControls": ("small_controls", "Give controls a touch target of at least 24x24 px, or record why one is exempt."),
}


def read_bounded(path, limit):
    """Read a regular file, never through a final symlink and never a pipe."""
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    with os.fdopen(fd, "rb") as handle:
        if not stat.S_ISREG(os.fstat(handle.fileno()).st_mode):
            raise ValueError("not a regular file")
        data = handle.read(limit + 1)
    if len(data) > limit:
        raise ValueError("file too large")
    return data


def scanlines(header):
    """[(bytes a row with its filter byte, rows)] of the IHDR data; raise ValueError if it is not allowed."""
    width, height, depth, colour, compression, method, interlace = struct.unpack(">IIBBBBB", header)
    if not (width and height) or width * height > MAX_PIXELS:
        raise ValueError("picture dimensions out of bounds")
    samples, depths = COLOURS.get(colour, (0, ()))
    if depth not in depths or compression or method or interlace > 1:
        raise ValueError("unsupported PNG header")
    passes = []
    for x, y, dx, dy in ADAM7 if interlace else ((0, 0, 1, 1),):
        columns, rows = (width - x + dx - 1) // dx, (height - y + dy - 1) // dy
        if columns and rows:
            passes.append(((columns * samples * depth + 7) // 8 + 1, rows))
    if sum(row * rows for row, rows in passes) > MAX_RAW:
        raise ValueError("picture too large to verify")
    return passes


def check_pixels(compressed, passes):
    """Inflate exactly the expected scanlines and check every filter byte."""
    expected = sum(row * rows for row, rows in passes)
    inflate = zlib.decompressobj()
    try:  # never more than one byte past what the header promises
        raw = inflate.decompress(compressed, expected + 1)
    except zlib.error:
        raise ValueError("damaged PNG") from None
    if not inflate.eof or inflate.unused_data or len(raw) != expected:
        raise ValueError("damaged PNG")
    start = 0
    for row, rows in passes:
        if max(raw[start:start + row * rows:row]) > 4:
            raise ValueError("damaged PNG")
        start += row * rows


def png_size(data):
    """Return (width, height) of a complete PNG; raise ValueError otherwise."""
    if data[:8] != b"\x89PNG\r\n\x1a\n":
        raise ValueError("not a PNG")
    offset, size, pixels, previous, palette = 8, None, [], None, False
    while offset + 12 <= len(data):
        length, kind = struct.unpack_from(">I4s", data, offset)
        end = offset + 12 + length
        if end > len(data) or zlib.crc32(data[offset + 4:end - 4]) != struct.unpack_from(">I", data, end - 4)[0]:
            break
        if size is None:
            if kind != b"IHDR" or length != 13:
                break
            header = data[offset + 8:end - 4]
            passes, size = scanlines(header), struct.unpack_from(">II", header)
        elif kind == b"IHDR" or (kind == b"IDAT" and pixels and previous != b"IDAT"):
            break
        elif kind == b"PLTE":
            # At most one, before the pixels, and none in a greyscale picture.
            if palette or pixels or header[9] in (0, 4) or not 0 < length <= 768 or length % 3:
                break
            palette = True
        elif kind == b"IDAT":
            if header[9] == 3 and not palette:
                break
            pixels.append(data[offset + 8:end - 4])
        elif kind == b"IEND":
            if length or end != len(data):
                break
            check_pixels(b"".join(pixels), passes)
            return size
        elif not (kind.isalpha() and kind[:1].islower()):
            break  # a critical chunk nobody knows: a decoder has to refuse the file
        offset, previous = end, kind
    raise ValueError("damaged PNG")


def unique(pairs):
    result = dict(pairs)
    if len(result) != len(pairs):
        raise ValueError("duplicate JSON key")
    return result


def load_pages(path, limit):
    report = json.loads(read_bounded(path, MAX_REPORT).decode("utf-8"), object_pairs_hook=unique)
    pages = report.get("pages") if isinstance(report, dict) else None
    if not isinstance(pages, list) or not 0 < len(pages) <= limit:
        raise ValueError("pages must be a list of 1 to %d entries" % limit)
    return pages


def count(value):
    return value if type(value) is int and 0 <= value <= 1_000_000 else None


def pixel_diff(before, after, pixels, timeout):
    """Count changed pixels of two validated, equally sized PNG byte strings."""
    magick, compare = shutil.which("magick"), shutil.which("compare")
    if not magick and not compare:
        raise ValueError("ImageMagick is not installed")
    with tempfile.TemporaryDirectory(prefix="fcc-critic-") as tmp:
        for name, data in (("before.png", before), ("after.png", after)):
            with open(os.path.join(tmp, name), "wb") as handle:
                handle.write(data)
        command = [magick, "compare"] if magick else [compare]
        for resource, limit in (("memory", "256MiB"), ("map", "512MiB"), ("disk", "1GiB")):
            command += ["-limit", resource, limit]
        result = subprocess.run(command + ["-metric", "AE", "png:before.png", "png:after.png", "null:"],
                                cwd=tmp, capture_output=True, text=True, errors="replace", timeout=timeout)
    if result.returncode not in (0, 1):
        raise ValueError("ImageMagick could not compare the pictures")
    changed = float(result.stderr.split()[0])
    if not 0 <= changed <= pixels:
        raise ValueError("unexpected ImageMagick result")
    return int(changed)


def critique(report, shots, round_number=1, diff=False, before=None):
    if round_number not in range(1, MAX_ROUNDS + 1):
        raise ValueError("round must be 1 to %d" % MAX_ROUNDS)
    findings, diffs, views = [], [], {}

    def add(status, kind, repair, key=None, **extra):
        where = {} if key is None else {"page": key[0], "theme": key[1], "viewport": key[2]}
        findings.append({"status": status, "kind": kind, **where, **extra, "repair": repair})

    try:
        pages = load_pages(report, MAX_PAGES if before is not None else 2 * MAX_PAGES)  # alone it holds both phases
        if before is not None:
            baseline = load_pages(before, MAX_PAGES)
            for entries, phase in ((baseline, "before"), (pages, "after")):
                if any(not isinstance(page, dict) or page.get("phase") != phase for page in entries):
                    raise ValueError("unexpected capture phase")
            pages = baseline + pages
    except (OSError, ValueError, RecursionError):
        pages = []
        add("unknown", "report_unreadable",
            "Write the geometry report as bounded JSON: a regular file with 1 to %d pages a phase." % MAX_PAGES)
    for index, page in enumerate(pages):
        fields = page if isinstance(page, dict) else {}
        name, theme, width, phase = (fields.get(k) for k in ("name", "theme", "width", "phase"))
        if not (isinstance(name, str) and re.fullmatch(NAME, name)
                and isinstance(theme, str) and re.fullmatch(THEME, theme)
                and type(width) is int and 100 <= width <= 4096 and phase in PHASES):
            add("unknown", "invalid_entry", "Correct name, theme, width and phase of this report entry.", entry=index)
            continue
        view = views.setdefault((name, theme, width), {})
        view[phase] = None if phase in view else fields  # a repeated entry is not trusted

    try:
        root = os.path.realpath(shots)
        with os.scandir(root) as entries:
            present = []
            for number, entry in enumerate(entries):
                if number >= MAX_FILES:
                    add("unknown", "too_many_files", "Keep only this review's pictures in the folder.")
                    break
                if PICTURE.fullmatch(entry.name):
                    present.append(entry.name)
    except OSError:
        root, present = None, []
        add("unknown", "shots_unreadable", "Provide the folder with the before and after pictures.")

    listed, deadline = set(), time.monotonic() + DIFF_TOTAL_SECONDS
    for key, view in sorted(views.items()):
        name, theme, width = key
        metrics, pictures = {}, {}
        for phase in PHASES:
            filename = f"{name}-{theme}-{phase}-{width}.png"
            listed.add(filename)
            fields = view.get(phase)
            if fields is None:
                add("unknown", "missing_measurement",
                    f"Measure the {phase} page once and add exactly one report entry.", key, phase=phase)
            else:
                metrics[phase] = {metric: count(fields.get(metric)) for metric in DEFECTS}
                bad = [metric for metric, value in metrics[phase].items() if value is None]
                if bad:
                    add("unknown", "invalid_measurement", "Report nonnegative whole numbers for: "
                        + ", ".join(bad) + ".", key, phase=phase)
            try:
                if root is None:
                    raise ValueError("no folder")
                data = read_bounded(os.path.join(root, filename), MAX_PNG)
                size = png_size(data)
                if size[0] not in (width, width * 2, width * 3):
                    raise ValueError("wrong viewport")
                pictures[phase] = (data, size)
            except (OSError, ValueError):
                add("unknown", "untrusted_picture",
                    f"Capture {filename} again: a complete PNG, {width} CSS px wide, at most 8 MiB.", key, phase=phase)
        for metric, (kind, repair) in DEFECTS.items():
            after = metrics.get("after", {}).get(metric)
            if not after:
                continue
            before = metrics.get("before", {}).get(metric)
            regression = None if before is None else after > before
            add("fail", kind, repair, key, before=before, after=after, regression=regression)
        if diff and len(pictures) == 2:
            (old, old_size), (new, new_size) = pictures["before"], pictures["after"]
            result = {"page": name, "theme": theme, "viewport": width,
                      "beforeSize": list(old_size), "afterSize": list(new_size)}
            try:
                if old_size == new_size:
                    left = deadline - time.monotonic()
                    if left <= 0:
                        raise ValueError("no time left")
                    result["changedPixels"] = pixel_diff(old, new, new_size[0] * new_size[1],
                                                         min(left, DIFF_SECONDS))
                else:
                    add("unknown", "diff_dimensions",
                        "Capture before and after at the same size, or run without --diff.", key)
                diffs.append(result)
            except (OSError, ValueError, IndexError, subprocess.SubprocessError):
                add("unknown", "diff_unavailable",
                    "Make ImageMagick able to compare this pair, or run without --diff.", key)
    for filename in sorted(set(present) - listed):
        add("unknown", "unmeasured_picture", "Add the report entries for this picture or remove it.", file=filename)

    statuses = {finding["status"] for finding in findings}
    verdict = "fail" if "fail" in statuses else "unknown" if statuses or not views else "pass"
    return {"verdict": verdict, "round": round_number, "maxRounds": MAX_ROUNDS,
            "nextRound": round_number + 1 if verdict != "pass" and round_number < MAX_ROUNDS else None,
            "findings": findings, "diffs": diffs}


def main(argv=None):
    parser = argparse.ArgumentParser(
        prog="fcc_turbo_critic.py", description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter,
        epilog="Exit: 0 pass, 1 fail, 3 unknown (missing or untrusted evidence), 2 wrong usage.\n"
               "nextRound null on a fail or unknown means the rounds are used up: stop repairing.")
    parser.add_argument("report", help="geometry report (JSON)")
    parser.add_argument("--before", help="separate visual baseline JSON; report must then contain after pages only")
    parser.add_argument("--shots", default="fcc-shots", help="picture folder (default: %(default)s)")
    parser.add_argument("--round", type=int, default=1, choices=range(1, MAX_ROUNDS + 1),
                        help="review round (default: %(default)s)")
    parser.add_argument("--diff", action="store_true", help="count changed pixels with ImageMagick")
    args = parser.parse_args(argv)
    result = critique(args.report, args.shots, args.round, args.diff, args.before)
    print(json.dumps(result, indent=2))
    return {"pass": 0, "fail": 1, "unknown": 3}[result["verdict"]]


if __name__ == "__main__":
    sys.exit(main())
