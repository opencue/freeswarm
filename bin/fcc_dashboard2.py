#!/usr/bin/env python3
"""Render JSON reports into one standalone, mobile-friendly HTML dashboard.

Each REPORT is a JSON object. Its keys are features: machine, agents, prs,
alerts, storage, costs. A feature is an object (name/value list), a list of
objects (table) or a list of values. A "status" field (ok, warn, critical, ...)
is shown as a labelled badge; the worst one is repeated on the section.
Several reports are shown together, each labelled with its file name.
Only the named files are read; no network, service or script is used.

  python3 -I bin/fcc_dashboard2.py machine.json agents.json -o dashboard.html
"""
import argparse
from html import escape
import json
import os
from pathlib import Path
import sys
import tempfile
import unicodedata

SECTIONS = (("machine", "Machine pressure"), ("agents", "Agents"), ("prs", "Pull requests"),
            ("alerts", "Alerts"), ("storage", "Storage"), ("costs", "Costs"))
LEVELS = {  # rank, badge symbol, badge word
    "crit": (3, "✖", "Critical"), "warn": (2, "▲", "Warning"),
    "unknown": (1, "?", "Unknown"), "ok": (0, "✔", "OK")}
WORDS = {"ok": "ok healthy pass passed success done merged running",
         "warn": "warn warning degraded pending queued starting blocked uncertain",
         "crit": "crit critical error fail failed failure down"}
MAX_BYTES, MAX_ROWS, MAX_COLUMNS, MAX_TEXT = 5 * 1024 * 1024, 500, 20, 500
STYLE = """:root{color-scheme:light dark}
body{font:16px/1.4 system-ui,sans-serif;margin:0 auto;max-width:72rem;padding:1rem}
h1{font-size:1.5rem}h2{font-size:1.2rem}h3{font-size:.85rem;font-weight:normal}
section{border:1px solid #8886;border-radius:.5rem;margin:1rem 0;padding:0 1rem 1rem}
nav a{display:inline-block;padding:.5rem .75rem .5rem 0}
.scroll{overflow-x:auto}table{border-collapse:collapse;width:100%}
th,td{border-bottom:1px solid #8886;padding:.4rem .6rem;text-align:left;vertical-align:top}
td{min-width:5rem;overflow-wrap:break-word}th{white-space:nowrap}
.badge{border:2px solid;border-radius:1rem;display:inline-block;font-size:.85rem;font-weight:bold;padding:0 .5rem;white-space:nowrap}
.crit{color:#b00020}.warn{color:#8a5300}.ok{color:#17692f}.unknown{color:#555}
@media(prefers-color-scheme:dark){.crit{color:#ff8a94}.warn{color:#ffc163}.ok{color:#7ddc93}.unknown{color:#bbb}}
@media(max-width:600px){table,tbody,tr,td{display:block}
thead{position:absolute;width:1px;height:1px;overflow:hidden;clip-path:inset(50%)}
tr{border-bottom:2px solid #8886;padding:.4rem 0}
td{border:0;display:flex;flex-wrap:wrap;gap:0 .6rem;padding:.15rem 0;overflow-wrap:anywhere}
td::before{content:attr(data-label);font-weight:bold}}"""


def clean(value):
    """Untrusted value -> escaped one-line text, without control or bidi characters."""
    if value is None:
        text = "—"
    elif isinstance(value, str):
        text = value
    else:
        text = json.dumps(value, ensure_ascii=False)
    if len(text) > MAX_TEXT:
        text = text[:MAX_TEXT] + "…"
    return escape("".join(" " if unicodedata.category(c) in ("Cc", "Cf", "Cs", "Zl", "Zp") else c for c in text))


def level(value):
    word = value.strip().lower() if isinstance(value, str) else ""
    return next((name for name, words in WORDS.items() if word in words.split()), "unknown")


def badge(name, detail=None):
    _, symbol, word = LEVELS[name]
    extra = "" if detail is None else f": {clean(detail)}"
    return f'<span class="badge {name}"><span aria-hidden="true">{symbol}</span> {word}{extra}</span>'


def cell(key, value):
    return badge(level(value), value) if key == "status" else clean(value)


def statuses(value):
    for row in value if isinstance(value, list) else [value]:
        if isinstance(row, dict) and "status" in row:
            yield level(row["status"])


def table(value, label):
    """One report's value for one feature."""
    if value in ([], {}, None):
        return "<p>Nothing reported.</p>"
    note = ""
    if isinstance(value, dict):
        rows = [[("Name", clean(k)), ("Value", cell(k, v))] for k, v in list(value.items())[:MAX_ROWS]]
        columns, total = ["Name", "Value"], len(value)
    else:
        items = value if isinstance(value, list) else [value]
        total, shown = len(items), items[:MAX_ROWS]
        keys = dict.fromkeys(k for row in shown if isinstance(row, dict) for k in row)
        # status goes first so that neither a narrow screen nor the column limit hides it
        keys = sorted(keys, key=lambda k: k != "status")
        if len(keys) > MAX_COLUMNS:
            note = f"<p>{len(keys) - MAX_COLUMNS} more columns not shown.</p>"
            keys = keys[:MAX_COLUMNS]
        plain = not keys or any(not isinstance(row, dict) for row in shown)
        columns = [clean(k) for k in keys] + (["Value"] if plain else [])
        rows = []
        for row in shown:
            isdict = isinstance(row, dict)
            cells = [(clean(k), cell(k, row[k]) if isdict and k in row else "—") for k in keys]
            if plain:
                cells.append(("Value", "—" if isdict else clean(row)))
            rows.append(cells)
    if total > MAX_ROWS:
        note += f"<p>{total - MAX_ROWS} more rows not shown.</p>"
    # explicit roles keep the table readable for screen readers when CSS stacks it
    head = "".join(f'<th role="columnheader" scope="col">{c}</th>' for c in columns)
    body = "".join('<tr role="row">' + "".join(f'<td role="cell" data-label="{c}"><span>{v}</span></td>' for c, v in row)
                   + "</tr>" for row in rows)
    return (f'<div class="scroll" role="region" tabindex="0" aria-label="{label} table">'
            f'<table role="table"><thead><tr role="row">{head}</tr></thead><tbody>{body}</tbody></table></div>{note}')


def render(reports, title="FCC dashboard"):
    """reports: [(source name, parsed JSON object)] -> complete HTML document."""
    parts, links = [], []
    for key, name in SECTIONS:
        found = [(source, data[key]) for source, data in reports if key in data]
        levels = [s for _, value in found for s in statuses(value)]
        if not found:
            mark, body = "", "<p>No data.</p>"
        else:
            mark = badge(max(levels, key=lambda s: LEVELS[s][0])) if levels else ""
            body = "".join(f"<h3>Source: {clean(source)}</h3>{table(value, name)}" for source, value in found)
        links.append(f'<a href="#{key}">{name}</a>')
        parts.append(f'<section id="{key}" aria-labelledby="{key}-title">'
                     f'<h2 id="{key}-title">{name} {mark}</h2>{body}</section>')
    known = {key for key, _ in SECTIONS}
    ignored = [f"<li>{clean(source)}: {clean(key)}</li>"
               for source, data in reports for key in data if key not in known]
    if ignored:
        parts.append(f"<section><h2>Ignored report keys</h2><ul>{''.join(ignored[:MAX_ROWS])}</ul></section>")
    return ('<!DOCTYPE html>\n<html lang="en"><head><meta charset="utf-8">'
            '<meta http-equiv="Content-Security-Policy" content="default-src \'none\'; style-src \'unsafe-inline\'">'
            '<meta name="viewport" content="width=device-width,initial-scale=1">'
            f"<title>{clean(title)}</title><style>{STYLE}</style></head><body>"
            f'<header><h1>{clean(title)}</h1><nav aria-label="Sections">{"".join(links)}</nav></header>'
            f"<main>{''.join(parts)}</main></body></html>\n")


def reject(constant):
    raise ValueError(f"{constant} is not valid JSON")


def load(path):
    with open(path, "rb") as f:
        raw = f.read(MAX_BYTES + 1)
    if len(raw) > MAX_BYTES:
        raise ValueError(f"larger than {MAX_BYTES} bytes")
    data = json.loads(raw.decode("utf-8-sig"), parse_constant=reject)
    if not isinstance(data, dict):
        raise ValueError("report must be a JSON object")
    return data


def write(path, content):
    """Replace path in one step, so a reader never sees half a page."""
    handle, temporary = tempfile.mkstemp(dir=path.parent, prefix=".dashboard-")
    try:
        with os.fdopen(handle, "wb") as f:
            f.write(content)
        os.replace(temporary, path)
    finally:
        if os.path.exists(temporary):
            os.unlink(temporary)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("reports", nargs="+", type=Path, metavar="REPORT", help="JSON report file")
    parser.add_argument("-o", "--output", type=Path, help="HTML file, owner-readable (default: stdout)")
    parser.add_argument("--title", default="FCC dashboard")
    args = parser.parse_args(argv)
    reports = []
    for path in args.reports:
        try:
            reports.append((path.name, load(path)))
        except (OSError, ValueError, RecursionError) as error:
            print(f"fcc-dashboard: {path}: {error}", file=sys.stderr)
            return 1
    try:
        content = render(reports, args.title).encode()
        if args.output is None:
            sys.stdout.buffer.write(content)
        elif args.output.exists() and any(args.output.samefile(p) for p in args.reports):
            print("fcc-dashboard: output would overwrite a report", file=sys.stderr)
            return 1
        else:
            write(args.output, content)
    except (OSError, ValueError, RecursionError) as error:
        print(f"fcc-dashboard: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
