#!/usr/bin/env python3
"""Mission Control: a live FCC dashboard on this computer only (127.0.0.1), with scheduler controls.

Shows counters and fixed words only, never prompts, paths, account names or log text. Writes no files."""
import argparse
from collections import Counter, deque
import hashlib
import hmac
import importlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import math
import os
from pathlib import Path
import re
import secrets
import subprocess
import sys
import threading
import time

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
MODES = ("eco", "balanced", "turbo", "cloud-first", "night", "emergency")
QUEUE_ID = re.compile(r"[A-Za-z0-9_][A-Za-z0-9_.:-]{0,127}")
WORD = re.compile(r"(?!.*\.\.)[A-Za-z0-9_][\w.:+-]{0,47}(/[A-Za-z0-9_][\w.:+-]{0,47}){0,2}", re.ASCII)


def optional(name):
    try:
        return importlib.import_module(name)
    except (Exception, SystemExit):
        return None


board, scheduler, insights = map(optional, ("fcc_board", "fcc_scheduler", "fcc_insights"))


def word(value):
    return value if isinstance(value, str) and WORD.fullmatch(value) else "?"


def number(value):
    return value if type(value) in (int, float) and math.isfinite(value) else None


def whole(value):
    return value if type(value) is int else None


def short(name):
    return hashlib.sha256(os.fsencode(name)).hexdigest()[:8]


def label(value):
    if isinstance(value, str) and value in {
        *MODES, "read", "write", "task", "lean", "simple", "quality", "visual", "auto",
        "review", "test", "lookup", "cloud", "free", "claude", "codex", "economy", "turbo-max"
    }:
        return value
    return short(value) if isinstance(value, str) and value else "?"


def workers():
    home = Path(os.environ.get("FCC_HOME") or Path.home() / ".fcc")
    return Path(os.environ.get("FCC_WORKER_DIR") or home / "workers").resolve()


def pairs(path):
    return dict(line.split("=", 1) for line in board.read(path).splitlines() if "=" in line)


def reason(text):
    """Free text from a job record becomes one of a few fixed reasons."""
    if not text:
        return "waiting for a start slot"
    if "host-load" in text:
        return "computer too busy"
    if "memory" in text or "swap" in text:
        return "low memory"
    if "slot" in text or "provider" in text:
        return "waiting for a provider slot"
    return "other"


def since(stamp):
    return max(0, int(time.time() - stamp))


def jobs():
    """Open jobs on this computer and in Claude Cloud: (rows, cloud counts)."""
    rows, cloud = [], Counter()
    root = workers()
    for job in board.latest(root, 256):
        state = board.status(job)
        if state not in ("running", "queued"):
            continue
        meta = pairs(job / "meta")
        try:
            age = since((job / ("start.mark" if state == "running" else "queued")).stat().st_mtime)
        except OSError:
            age = None
        why = reason(meta.get("waiting_reason", ""))
        rows.append(dict(id=short(job.name), where="local", kind=label(meta.get("kind")), state=state, seconds=age,
                         wait=why if state == "queued" or meta.get("waiting_reason") else ""))
    for job in board.latest(root / ".cloud", 256):
        meta = pairs(job / "job")
        if not meta:
            continue
        done = board.read(job / "state", 16)
        state = (done if done in ("done", "failed", "lost", "stopped", "more") else "other") if done else \
            "queued" if (job / "queued").exists() else "running"
        cloud[state] += 1
        if state not in ("running", "queued"):
            continue
        started = meta.get("started", "")
        wait = "" if state == "running" else "waiting for another job" if meta.get("after") else "waiting for a cloud place"
        rows.append(dict(id=short(job.name), where="cloud", kind=label(meta.get("kind") or meta.get("access")),
                         state=state, seconds=since(int(started)) if started.isdecimal() else None, wait=wait))
    return rows, dict(cloud)


def scheduled():
    data = scheduler.snapshot()
    queue = [dict(id=r["id"], priority=r["priority"], state=word(r.get("state")), kind=label(r.get("kind")))
             for r in data["queue"]
             if isinstance(r.get("id"), str) and QUEUE_ID.fullmatch(r["id"]) and type(r.get("priority")) is int]
    history = [dict(time=r["time"], free_mb=r["free_mb"], load=r["load"]) for r in data["history"][-360:]
               if all(number(r.get(k)) is not None for k in ("time", "free_mb", "load"))]
    return dict(mode=data["mode"] if data["mode"] in MODES else "?", paused=data["paused"] is True,
                queue=sorted(queue, key=lambda r: r["state"] != "queued"), history=history)


def learned():
    rows = []
    options = {"samples": insights.groups()} if hasattr(insights, "groups") else {}
    for row in insights.report(**options)[:100]:
        engine, kind = row.get("engine"), word(row.get("kind"))
        if engine not in ("free", "cloud"):
            continue
        values = {word(k): number(v) for k, v in row.items() if k not in ("engine", "kind") and number(v) is not None}
        values.pop("?", None)
        try:
            values.update(estimate_mib=whole(insights.estimate(kind, engine, **options)),
                          score=number(insights.score(kind, engine, **options)))
        except Exception:
            pass
        rows.append(dict(engine=engine, kind=label(kind), values=values))
    return rows


def machine():
    out = dict(cpus=os.cpu_count(), load=round(os.getloadavg()[0], 2))
    try:
        text = (Path(os.environ.get("FCC_PROC", "/proc")) / "meminfo").read_text()
        mem = {k: int(v) // 1024 for k, v in re.findall(r"^(\w+):\s+(\d+)", text, re.M)}
        out.update(free_mb=mem["MemAvailable"], total_mb=mem["MemTotal"],
                   swap_mb=mem["SwapTotal"] - mem["SwapFree"], swap_total_mb=mem["SwapTotal"])
    except (OSError, KeyError, ValueError):
        pass
    return out


class Mission:
    def __init__(self):
        self.lock, self.control_lock = threading.Lock(), threading.Lock()
        self.pending_control = None
        self.events, self.samples = deque(maxlen=50), deque(maxlen=360)
        self.seen, self.cached, self.at = None, None, 0.0
        self.learned, self.next_report = None, 0.0

    def event(self, text):
        self.events.appendleft(dict(time=int(time.time()), text=text))

    def state(self):
        with self.lock:
            if self.cached is None or time.monotonic() - self.at >= 2:
                self.cached, self.at = self.collect(), time.monotonic()
            return dict(self.cached, events=list(self.events))

    def collect(self):
        def attempt(module, call):
            try:
                return call() if module else None
            except (Exception, SystemExit):
                return None

        now = machine()
        self.samples.append(dict(now, time=int(time.time())))
        found = attempt(board, jobs)
        summary = attempt(board, lambda: board.snapshot(workers()))
        plan = attempt(scheduler, scheduled)
        if time.monotonic() >= self.next_report:
            self.learned = attempt(insights, learned)
            self.next_report = time.monotonic() + 60
        data = dict(machine=now, samples=list(self.samples), scheduler=plan, insights=self.learned,
                    jobs=found and found[0], cloud=found and found[1], board=None)
        if summary:
            data["board"] = dict(
                total=dict(summary["total"]),
                flows=[dict(id=short(f["id"]), mode=label(f.get("mode")), progress=f.get("progress_pct"),
                            eta=f.get("eta_seconds"), counts=f.get("counts", {})) for f in summary["flows"]],
                rankings=[dict(task=label(r["task_class"]), model=label(r["model"]), jobs=r["jobs"],
                               success=r["success_pct"], seconds=r["mean_seconds"], retries=r["retries"])
                          for r in summary["rankings"]])
        self.observe(data)
        return data

    def observe(self, data):
        """The event log holds only changes seen by this server, in fixed wording."""
        now = {}
        if data["scheduler"]:
            now["scheduler mode"] = data["scheduler"]["mode"]
            now["scheduler"] = "paused" if data["scheduler"]["paused"] else "active"
            now.update({f"queue item {short(r['id'])}": r["state"] for r in data["scheduler"]["queue"]})
        now.update({f"{r['where']} job {r['id']}": r["state"] for r in data["jobs"] or []})
        if self.seen is not None:
            for key, value in now.items():
                if self.seen.get(key) != value:
                    self.event(f"{key}: {value}")
            for key in self.seen.keys() - now.keys():
                if " job " in key or key.startswith("queue item "):
                    self.event(f"{key}: no longer listed")
        self.seen = now

    def control(self, body):
        """(HTTP status, message). Only these argument lists ever reach the scheduler."""
        action = body.get("action") if isinstance(body, dict) else None
        if action in ("pause", "resume") and body.keys() == {"action"}:
            args, done = [action], f"{action} requested"
        elif action == "mode" and body.keys() == {"action", "value"} and body["value"] in MODES:
            args, done = ["mode", body["value"]], f"mode {body['value']} requested"
        elif (action == "priority" and body.keys() == {"action", "id", "value"} and isinstance(body["id"], str)
              and QUEUE_ID.fullmatch(body["id"]) and type(body["value"]) is int and -100 <= body["value"] <= 100):
            args = ["priority", body["id"], str(body["value"])]
            done = f"priority {body['value']} requested for queue item {short(body['id'])}"
        else:
            return 400, "invalid control"
        script = HERE / "fcc_scheduler.py"
        if not scheduler or not script.is_file():
            return 503, "scheduler unavailable"
        with self.control_lock:
            if self.pending_control is not None and self.pending_control.poll() is None:
                return 409, "previous request is still in progress"
            if action == "priority":
                try:
                    known = any(r["id"] == body["id"] and r["state"] == "queued" for r in scheduled()["queue"])
                except (Exception, SystemExit):
                    return 503, "scheduler unavailable"
                if not known:
                    return 404, "no such queue item"
            try:
                child = subprocess.Popen([sys.executable, "-I", str(script), *args], stdin=subprocess.DEVNULL,
                                         stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
                # Not killed on timeout: a write cut in half is worse than a late one. Never retried.
                code = child.wait(timeout=10)
            except subprocess.TimeoutExpired:
                self.pending_control = child
                status, message = 504, "no answer yet, outcome unknown: check the state before trying again"
            except OSError:
                status, message = 502, "scheduler could not be started"
            else:
                status, message = (200, "done") if code == 0 else (502, "scheduler refused the command")
        with self.lock:
            self.event(done if status == 200 else f"{done}: {message}")
            self.cached = None
        return status, message


PAGE = """<!doctype html>
<html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>FCC Mission Control</title>
<style nonce="NONCE">
:root{color-scheme:light dark;--bg:#f4f5f7;--card:#fff;--ink:#17202a;--dim:#526071;--line:#d5dae1;--hi:#1456c4}
@media(prefers-color-scheme:dark){:root{--bg:#0e1217;--card:#171d25;--ink:#e8edf3;--dim:#a8b4c2;--line:#303a47;--hi:#7db0ff}}
*{box-sizing:border-box}body{margin:0;font:16px/1.45 system-ui,sans-serif;background:var(--bg);color:var(--ink)}
header,main{max-width:74rem;margin:auto;padding:.75rem}h1{font-size:1.4rem;margin:.25rem 0}h2{font-size:1.05rem;margin:0 0 .5rem}
main{display:grid;gap:.75rem;grid-template-columns:repeat(auto-fit,minmax(min(30rem,100%),1fr))}
section{background:var(--card);border:1px solid var(--line);border-radius:.75rem;padding:.9rem;min-width:0}
.wide{grid-column:1/-1}.dim,caption,th{color:var(--dim)}.scroll{overflow-x:auto}
table{border-collapse:collapse;width:100%;font-size:.92rem}caption{text-align:left}
th,td{text-align:left;padding:.35rem .3rem;border-bottom:1px solid var(--line);overflow-wrap:anywhere}
@media(max-width:40rem){table,tbody,tr,td,caption{display:block}tr:first-of-type{display:none}tr{border-bottom:1px solid var(--line);padding:.3rem 0}
td{display:flex;justify-content:space-between;gap:1rem;border:0;text-align:right}td::before{content:attr(data-label);color:var(--dim);text-align:left}}
button,select,input{font:inherit;min-height:2.75rem;padding:.4rem .8rem;border:1px solid var(--line);border-radius:.5rem;background:var(--card);color:var(--ink)}
button{cursor:pointer;color:var(--hi);font-weight:600}button:disabled,select:disabled{opacity:.5;cursor:default}
input{width:6rem}:focus-visible{outline:3px solid var(--hi);outline-offset:2px}
.row{display:flex;flex-wrap:wrap;gap:.5rem;align-items:center}
svg{width:100%;height:3.5rem}polyline{fill:none;stroke:var(--hi);stroke-width:2;vector-effect:non-scaling-stroke}
progress{width:100%;accent-color:var(--hi)}ol{margin:0;padding-left:1.2rem;max-height:18rem;overflow:auto}
</style></head><body>
<header><h1>FCC Mission Control</h1><p id="status" role="status" class="dim">Connecting…</p></header>
<main>
<section><h2>Scheduler</h2><p id="sched">—</p>
<div class="row"><button id="pause">Pause</button><button id="resume">Resume</button>
<label>Mode <select id="mode"></select></label></div></section>
<section><h2>Computer</h2><div id="machine"></div></section>
<section class="wide"><h2>History</h2><div id="history"></div></section>
<section><h2>Local and cloud</h2><div id="places"></div></section>
<section><h2>Mission progress</h2><div id="flows"></div></section>
<section class="wide"><h2>Open jobs and wait reasons</h2><div id="jobs" class="scroll"></div></section>
<section class="wide"><h2>Queue</h2><div id="queue" class="scroll"></div></section>
<section class="wide"><h2>Performance</h2><div id="perf" class="scroll"></div></section>
<section class="wide"><h2>Events since this console started</h2><ol id="events"></ol></section>
</main>
<script nonce="NONCE">
"use strict";
const key = location.hash.slice(1), $ = id => document.getElementById(id), drawn = {};
const el = (tag, text, attrs) => {
  const node = document.createElement(tag);
  if (text !== undefined && text !== null) node.textContent = text;
  for (const name in attrs || {}) node.setAttribute(name, attrs[name]);
  return node;
};
const show = v => v === null || v === undefined || v === "" ? "—" : v;
// Redraw only what changed, and never under the reader's cursor in a field.
const draw = (id, data, make) => {
  const text = JSON.stringify(data), box = $(id);
  if (drawn[id] === text || (box.contains(document.activeElement) && document.activeElement.tagName === "INPUT")) return;
  drawn[id] = text;
  box.replaceChildren(...[make()].flat());
};
const table = (caption, heads, rows, none) => {
  if (!rows.length) return el("p", none, {class: "dim"});
  const t = el("table"), head = el("tr");
  t.append(el("caption", caption));
  heads.forEach(h => head.append(el("th", h, {scope: "col"})));
  t.append(head);
  rows.forEach(cells => {
    const tr = el("tr");
    cells.forEach((c, i) => {
      const td = el("td", null, {"data-label": heads[i]});
      td.append(c instanceof Node ? c : String(show(c)));
      tr.append(td);
    });
    t.append(tr);
  });
  return t;
};
const chart = (label, values, unit) => {
  const box = el("div"), ns = "http://www.w3.org/2000/svg";
  if (!values.length) return el("p", label + ": no data", {class: "dim"});
  const top = Math.max(1, ...values), last = values[values.length - 1];
  const text = `${label}: ${last}${unit} now, ${Math.max(...values)}${unit} peak`;
  const svg = document.createElementNS(ns, "svg"), line = document.createElementNS(ns, "polyline");
  svg.setAttribute("viewBox", "0 0 100 40");
  svg.setAttribute("preserveAspectRatio", "none");
  svg.setAttribute("role", "img");
  svg.setAttribute("aria-label", text);
  const many = values.length > 1 ? values : [last, last];
  line.setAttribute("points", many.map((v, i) => `${i * 100 / (many.length - 1)},${39 - 38 * v / top}`).join(" "));
  svg.append(line);
  box.append(el("p", text), svg);
  return box;
};
const gauge = (label, used, total, text) => {
  const box = el("div");
  box.append(el("p", `${label}: ${text}`));
  if (total > 0) box.append(el("progress", null, {max: total, value: used, "aria-label": label}));
  return box;
};
async function api(path, body) {
  const options = {headers: {"X-FCC-Token": key}, cache: "no-store"};
  if (body) {
    options.method = "POST";
    options.headers["Content-Type"] = "application/json";
    options.body = JSON.stringify(body);
  }
  const reply = await fetch(path, options), data = await reply.json();
  if (!reply.ok) throw new Error(data.message);
  return data;
}
let notice = "", noticeUntil = 0;
async function send(body) {
  try { notice = "Scheduler: " + (await api("/api/control", body)).message; }
  catch (e) { notice = "Check state: " + e.message; }
  delete drawn.queue;
  noticeUntil = Date.now() + 8000;
  if (document.activeElement) document.activeElement.blur();
  await refresh();
}
function render(d) {
  const s = d.scheduler, m = d.machine;
  $("sched").textContent = s ? `${s.paused ? "Paused" : "Running"} · mode ${s.mode}` : "Scheduler unavailable — controls are off.";
  $("pause").disabled = !s || s.paused;
  $("resume").disabled = !s || !s.paused;
  $("mode").disabled = !s;
  if (s && document.activeElement !== $("mode")) $("mode").value = s.mode;
  draw("machine", m, () => [
    gauge("CPU load (1 min)", m.load, m.cpus, `${m.load} on ${m.cpus} CPUs`),
    gauge("RAM used", m.total_mb - m.free_mb, m.total_mb, m.total_mb ? `${m.total_mb - m.free_mb} of ${m.total_mb} MiB` : "unavailable"),
    gauge("Swap used", m.swap_mb, m.swap_total_mb, m.swap_total_mb === undefined ? "unavailable" : `${m.swap_mb} of ${m.swap_total_mb} MiB`)]);
  const past = (s ? s.history.filter(r => r.time < d.samples[0].time) : []).concat(d.samples);
  const series = (rows, name) => rows.map(r => r[name]).filter(v => v !== undefined);
  draw("history", [past, d.samples], () => [chart("Free RAM", series(past, "free_mb"), " MiB"),
    chart("Load", series(past, "load"), ""), chart("Swap used", series(d.samples, "swap_mb"), " MiB")]);
  const open = d.jobs || [];
  const counts = c => Object.entries(c || {}).map(([k, v]) => `${k} ${v}`).join(", ") || "none";
  draw("places", [d.jobs, d.cloud, d.board && d.board.total], () => d.jobs === null ? el("p", "Job records unavailable.", {class: "dim"}) :
    [table("Open jobs by place", ["Place", "Running", "Queued"], ["local", "cloud"].map(w => [w,
      open.filter(j => j.where === w && j.state === "running").length,
      open.filter(j => j.where === w && j.state === "queued").length]), ""),
    el("p", "Latest local records: " + counts(d.board && d.board.total)), el("p", "Latest cloud records: " + counts(d.cloud))]);
  draw("flows", d.board && d.board.flows, () => !d.board ? el("p", "Mission data unavailable.", {class: "dim"}) :
    !d.board.flows.length ? el("p", "No missions.", {class: "dim"}) : d.board.flows.map(f =>
      gauge(`${f.id} (${f.mode})`, f.progress, f.progress === null ? 0 : 100,
        `${f.progress === null ? "unknown" : f.progress + "%"}${f.eta === null ? "" : ", about " + f.eta + " s left"}`)));
  draw("jobs", d.jobs, () => table("Running and queued", ["Job", "Place", "Kind", "State", "Seconds", "Waiting because"],
    open.map(j => [j.id, j.where, j.kind, j.state, j.seconds, j.wait]), d.jobs === null ? "Job records unavailable." : "No open jobs."));
  draw("queue", s && s.queue, () => table("Higher priority starts first (-100 to 100)", ["Item", "Kind", "State", "Priority"],
    (s ? s.queue : []).map(r => {
      if (r.state !== "queued") return [r.id, r.kind, r.state, r.priority];
      const form = el("form", null, {class: "row"});
      const input = el("input", null, {type: "number", min: -100, max: 100, step: 1, required: "", value: r.priority,
        "aria-label": "Priority of " + r.id});
      form.append(input, el("button", "Set", {type: "submit"}));
      form.addEventListener("submit", e => {
        e.preventDefault();
        send({action: "priority", id: r.id, value: input.valueAsNumber});
      });
      return [r.id, r.kind, r.state, form];
    }), s ? "The queue is empty." : "Queue unavailable."));
  draw("perf", [d.board && d.board.rankings, d.insights], () => [
    table("Finished local jobs", ["Task", "Model", "Jobs", "Success %", "Mean seconds", "Retries"],
      d.board ? d.board.rankings.map(r => [r.task, r.model, r.jobs, r.success, r.seconds, r.retries]) : [],
      d.board ? "No finished jobs." : "Job metrics unavailable."),
    table("Learned by engine", ["Engine", "Kind", "Measures"],
      (d.insights || []).map(r => [r.engine, r.kind, Object.entries(r.values).map(([k, v]) => `${k} ${show(v)}`).join(", ")]),
      d.insights ? "Nothing learned yet." : "Insights unavailable.")]);
  draw("events", d.events, () => d.events.length ?
    d.events.map(e => el("li", `${new Date(e.time * 1000).toLocaleTimeString()} — ${e.text}`)) : el("li", "No changes yet."));
}
let busy = false;
async function refresh() {
  if (busy) return;
  busy = true;
  try {
    render(await api("/api/state"));
    $("status").textContent = Date.now() < noticeUntil ? notice : "Live · updated " + new Date().toLocaleTimeString();
  } catch (e) {
    $("status").textContent = key ? "Not connected: " + e.message + ". Shown values may be old." :
      "Open the full address printed by the server, including the part after #.";
  }
  busy = false;
}
["eco","balanced","turbo","cloud-first","night","emergency"].forEach(v => $("mode").append(el("option", v)));
$("pause").onclick = () => send({action: "pause"});
$("resume").onclick = () => send({action: "resume"});
$("mode").onchange = () => send({action: "mode", value: $("mode").value});
window.onhashchange = () => location.reload();
refresh();
setInterval(refresh, 3000);
</script></body></html>
"""


class Handler(BaseHTTPRequestHandler):
    timeout = 10  # a silent client does not hold its thread

    def log_message(self, *args):
        pass

    def reply(self, status, body, kind="application/json", nonce=""):
        data = body.encode() if isinstance(body, str) else json.dumps(body).encode()
        policy = "default-src 'none'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'"
        if nonce:
            policy += f"; script-src 'nonce-{nonce}'; style-src 'nonce-{nonce}'; connect-src 'self'"
        self.send_response(status)
        for name, value in (("Content-Type", kind + "; charset=utf-8"), ("Content-Length", str(len(data))),
                            ("Content-Security-Policy", policy), ("X-Content-Type-Options", "nosniff"),
                            ("X-Frame-Options", "DENY"), ("Referrer-Policy", "no-referrer"),
                            ("Cache-Control", "no-store"), ("Cross-Origin-Resource-Policy", "same-origin")):
            self.send_header(name, value)
        self.end_headers()
        self.wfile.write(data)

    def local(self):
        # Refuses DNS rebinding: a foreign name that points at 127.0.0.1 keeps its own Host.
        port = self.server.server_address[1]
        hosts = self.headers.get_all("Host") or []
        return len(hosts) == 1 and hosts[0] in (f"127.0.0.1:{port}", f"localhost:{port}")

    def keyed(self):
        return hmac.compare_digest(self.headers.get("X-FCC-Token", "").encode(), self.server.token.encode())

    def do_GET(self):
        if not self.local():
            self.reply(403, dict(message="forbidden host"))
        elif self.path == "/":
            nonce = secrets.token_urlsafe(16)
            self.reply(200, PAGE.replace("NONCE", nonce), "text/html", nonce)
        elif self.path != "/api/state":
            self.reply(404, dict(message="not found"))
        elif not self.keyed():
            self.reply(403, dict(message="wrong or missing key"))
        else:
            self.reply(200, self.server.mission.state())

    def do_POST(self):
        length = self.headers.get("Content-Length", "")
        if not re.fullmatch(r"[0-9]{1,3}", length) or self.headers.get("Transfer-Encoding"):
            return self.reply(413, dict(message="bad length"))
        raw = self.rfile.read(int(length))
        if (not self.local() or not self.keyed()
                or self.headers.get("Origin") != "http://" + self.headers.get("Host", "")
                or self.headers.get("Sec-Fetch-Site", "same-origin") != "same-origin"):
            return self.reply(403, dict(message="forbidden"))
        if self.path != "/api/control":
            return self.reply(404, dict(message="not found"))
        if self.headers.get("Content-Type") != "application/json":
            return self.reply(415, dict(message="JSON only"))
        try:
            body = json.loads(raw)
        except (ValueError, RecursionError):
            return self.reply(400, dict(message="bad JSON"))
        status, message = self.server.mission.control(body)
        self.reply(status, dict(message=message))


def main():
    parser = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter,
        epilog="examples:\n  python3 -I /path/to/fcc_console.py serve\n  python3 -I /path/to/fcc_console.py serve --port 0"
               "\n\nOpen the printed address (its part after # is this run's key). Ctrl-C stops the server."
               "\nFrom a phone or another computer, forward the same port over SSH: ssh -L 8765:127.0.0.1:8765 HOST")
    commands = parser.add_subparsers(dest="command", required=True)
    serve = commands.add_parser("serve", help="serve the dashboard on 127.0.0.1")
    serve.add_argument("--port", type=int, default=8765, help="0 picks a free port (default 8765)")
    args = parser.parse_args()
    if not 0 <= args.port <= 65535:
        parser.error("port must be 0 to 65535")
    try:
        server = ThreadingHTTPServer(("127.0.0.1", args.port), Handler)
    except OSError as error:
        parser.exit(1, f"cannot listen on 127.0.0.1:{args.port}: {error.strerror}\n")
    server.mission, server.token = Mission(), secrets.token_urlsafe(32)
    print(f"Mission Control: http://127.0.0.1:{server.server_address[1]}/#{server.token}", flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()


if __name__ == "__main__":
    main()
