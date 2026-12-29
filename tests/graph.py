"""Offline graph fixtures: only temporary directories, never a worker or account."""
from pathlib import Path
import runpy
import tempfile

graph = runpy.run_path(str(Path(__file__).resolve().parents[1] / "bin/fcc_graph.py"))
validate, ready, blocked = (graph[k] for k in ("validate", "ready", "blocked"))
table = [("1:1", Path("/"), Path("/")), ("1:1", Path("/work/lib"), Path("/mirror/lib"))]
regions = graph["regions"]
assert graph["overlaps"](regions(Path("/work"), table), regions(Path("/mirror/lib/src"), table))
assert graph["overlaps"](regions(Path("/work/lib"), table), regions(Path("/mirror"), table))
assert not graph["overlaps"](regions(Path("/work/docs"), table), regions(Path("/mirror"), table))


def job(name, **options):
    return {"name": name, "task": "inspect | summarize\nreport findings", **options}


def states(specs, **updates):
    return {name: {"status": updates.get(name, "pending")} for name in specs}


with tempfile.TemporaryDirectory() as tmp:
    root = Path(tmp).resolve()
    (root / "app/src").mkdir(parents=True)
    (root / "apple").mkdir()
    (root / "alias").symlink_to(root / "app", target_is_directory=True)
    (root / "file").touch()

    def reject(manifest):
        try:
            validate(manifest, root)
        except ValueError:
            return
        raise AssertionError(manifest)

    for manifest in (None, {}, {"jobs": []}, {"jobs": "x"}, {"jobs": [job("x")], "check": "no"}):
        reject(manifest)
    split = validate({"jobs": [job("audit", task=["inspect", "count"]), job("end", after=["audit"])]}, root)
    assert split["end"]["after"] == ["audit-1", "audit-2"]
    assert ready(split, states(split, **{"audit-1": "done"})) == ["audit-2"]
    reject({"jobs": [job("audit", task=["a", "b"]), job("audit-1")]})
    for invalid in (
        job("x", task=["task"]), job("x", task=["a", "a"]), job("x", task=["a", "b"], route="free"),
        job("x", task=["a", "b"], access="write", files=["README.md"]),
        None, {"name": "a"}, {"task": "x"}, job("x", task=" "), job("x", task="a\0b"),
        job("../x"), job("-a"), job("x" * 33), job("x", check="anything"), job("x", dir="missing"),
        job("x", dir="file"), job("x", dir="." + "\n"), job("x", after="a"), job("x", after=[[]]),
        job("x", access="full"), job("x", route="paid"), job("x", after=["missing"]),
        job("x", after=["x"]), *(job("x", priority=p) for p in (True, 1.0, -1, 4, "0")),
    ):
        reject({"jobs": [invalid]})
    for pair in (
        [job("x"), job("x")],
        [job("x"), job("y", after=["x", "x"])],
        [job("x", after=["y"]), job("y", after=["x"])],
        [job("x", access="write"), job("y")],
        [job("x", dir="alias/src"), job("y", dir="app", access="write")],
        [job("x", dir="app", access="write"), job("y", dir="alias", access="write")],
    ):
        reject({"jobs": pair})

    specs = validate({"jobs": [
        job("end", after=["middle"], priority=0, dir="alias/src", route="claude"),
        job("tie", priority=0, dir="apple", access="write"),
        job("normal", dir="app/src", after=["start"]),
        job("middle", after=["start"], priority=3, dir="app", route="codex"),
        job("start", priority=3, dir="app", access="write", route="free"),
    ]}, root)
    assert specs["end"]["dir"] == str(root / "app/src")
    assert ready(specs, states(specs, start="done")) == ["tie", "middle", "normal"]
    assert ready(specs, states(specs, start="running")) == ["tie"]
    for status in ("failed", "blocked", "uncertain"):
        assert blocked(specs, states(specs, start=status)) == ["end", "normal", "middle"]

    specs = validate({"jobs": [job("normal"), job("urgent", priority=0, after=["b"]),
                              job("b", after=["a"], priority=3), job("a", priority=3)]}, root)
    assert specs["normal"] == dict(job("normal"), dir=str(root), access="read", after=[], priority=1, route="auto")
    assert ready(specs, states(specs)) == ["a", "normal"]
    assert ready(specs, states(specs, a="starting")) == ["normal"]
    assert ready(specs, states(specs, a="done", b="done")) == ["urgent", "normal"]
    assert ready(specs, states(specs, urgent="blocked")) == ["normal", "a"]
