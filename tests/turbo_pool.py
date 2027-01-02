"""Warm dependency cache of the cloud tests, on a temporary cache folder. No network."""
import base64
import fcntl
import gzip
import hashlib
import json
import os
import random
import subprocess
import sys
import tempfile
from pathlib import Path
from unittest import TestCase

TOOL = Path(__file__).resolve().parents[1] / "bin/fcc_turbo_pool.py"
sys.path.insert(0, str(TOOL.parent))
import fcc_turbo_pool as turbo

check = TestCase()
SOURCE = "https://registry.npmjs.org/a/-/a-1.0.0.tgz"
temporary = tempfile.TemporaryDirectory()
tmp = Path(temporary.name)
cache = tmp / "cache"
cache.mkdir()
cache.chmod(0o1777)
env = {k: v for k, v in os.environ.items() if not k.startswith("FCC_")} | {"FCC_CLOUD_CACHE": str(cache)}
pool = cache / f"{turbo.POOL}-{os.geteuid()}"


def package(seed, size=1000):
    return gzip.compress(random.Random(seed).randbytes(size), mtime=0)


def sri(data):
    return "sha512-" + base64.b64encode(hashlib.sha512(data).digest()).decode()


def sha(data):
    return "sha256:" + hashlib.sha256(data).hexdigest()


def save(name, data):
    (tmp / name).write_bytes(data)
    return str(tmp / name)


packages = [package(n) for n in range(8)]
script, key = b"#!/bin/sh\nexit 0\n", b"-----BEGIN PRIVATE KEY-----\n"


def url(name):
    return f"https://registry.npmjs.org/{name}/-/{name}-1.0.0.tgz"


def npm_lock(entries):
    """A package-lock.json of (name, integrity, resolved)."""
    return json.dumps({"name": "app", "lockfileVersion": 3, "packages": {"": {"name": "app"}} | {
        f"node_modules/{n}": {"version": "1.0.0", "resolved": r, "integrity": i} for n, i, r in entries}}).encode()


contents = {**{f"p{n}": data for n, data in enumerate(packages)}, "script": script, "key": key}
SOURCES = {}
for name, data in contents.items():
    SOURCES[sri(data)] = SOURCES[sha(data)] = SOURCES["sha512:" + hashlib.sha512(data).hexdigest()] = url(name)
lock = save("package-lock.json", npm_lock(
    (name, f"{sri(data)} sha256-{base64.b64encode(hashlib.sha256(data).digest()).decode()}", url(name))
    for name, data in contents.items()))
files = [save(f"p{n}", data) for n, data in enumerate(packages)]


def command(name, *rest, repo="github.com/o/r", lock=lock, runtime="node-22.1.0", trust="main"):
    return [sys.executable, str(TOOL), name, "--repo", repo, "--lock", lock, "--runtime", runtime, "--trust", trust, *rest]


def run(*args, extra=None, **scope):
    done = subprocess.run(command(*args, **scope), env={**env, **(extra or {})}, capture_output=True, text=True)
    assert "Traceback" not in done.stderr, done.stderr
    return done


def put(digest, path, source=None, **more):
    return run("put", digest, path, "--source", source or SOURCES.get(digest, SOURCE), **more).returncode


def get(digest, out=tmp / "out", **more):
    return run("get", digest, str(out), **more).returncode


def stats(**extra):
    done = subprocess.run([sys.executable, str(TOOL), "stats"], env={**env, **extra}, capture_output=True, text=True, check=True)
    return json.loads(done.stdout)


def blobs():
    return {p.name for p in pool.glob("*/sha*")}


def blob(data, algo="sha256"):
    return next(pool.glob(f"*/{algo}-{hashlib.new(algo, data).hexdigest()}"))


assert subprocess.run([sys.executable, str(TOOL), "--help"], capture_output=True).returncode == 0
assert stats()["files"] == 0 and not list(cache.iterdir())  # looking makes nothing

# The namespace: the same for the same, another one for each part that differs.
base = run("key").stdout
for address in ("git@github.com:o/r.git", "https://user:secret@GitHub.com/o/r.git", "ssh://git@github.com:22/o/r/"):
    assert run("key", repo=address).stdout == base, address
(tmp / "two").mkdir()
other = save("two/package-lock.json", Path(lock).read_bytes() + b"\n")
keys = [base, *(run("key", **scope).stdout for scope in (
    {"repo": "github.com/o/r2"}, {"lock": other}, {"runtime": "node-23"}, {"trust": "fork"}))]
keys.append(turbo.namespace("github.com/o/r", Path(lock).read_bytes(), "node-22.1.0", "main", "other-platform"))
assert len(set(keys)) == len(keys)
for scope in ({"repo": "/home/me/r"}, {"trust": "../x"}, {"runtime": ""}, {"lock": str(tmp / "none")}, {"lock": str(tmp)}):
    assert run("key", **scope).returncode == 2, scope

# Fill and read, in each spelling of the digest; scopes see nothing of each other.
data, digest = packages[0], sri(packages[0])
assert get(digest) == 1 and not (tmp / "out").exists()
assert put(digest, files[0]) == 0 and get(digest) == 0 and (tmp / "out").read_bytes() == data
assert get("sha512:" + hashlib.sha512(data).hexdigest().upper()) == 0
for scope in ({"trust": "fork"}, {"repo": "github.com/o/r2"}, {"lock": other}, {"runtime": "node-23"}):
    assert get(digest, **scope) == 1, scope
assert not blob(data, "sha512").stat().st_mode & 0o133
assert {k: stats()[k] for k in turbo.COUNTS} == {"hits": 2, "misses": 5, "corrupt": 0, "fills": 1}

# What is refused leaves nothing behind.
before = blobs()
assert put(sha(packages[1]), files[2]) == 2  # another file than its digest says
assert put(sha(package(99)), save("p99", package(99))) == 2  # not in the lockfile
assert put(sha(script), save("script", script)) == 2 and put(sha(key), save("key", key)) == 2
(tmp / "link").symlink_to(files[1])
os.mkfifo(tmp / "pipe")
for path in ("link", "pipe", "none", "."):
    assert put(sha(packages[1]), str(tmp / path)) == 2, path
for wrong in ("sha1:" + "0" * 40, "sha256:00", "sha256:" + "0" * 65, "sha512-!!", "../../x", ""):
    assert put(wrong, files[1]) == 2 and get(wrong) == 2, wrong
(tmp / "unsafe").mkdir()
for source in ("http://registry.npmjs.org/a", "https://npm.corp.example/a", "https://me:secret@registry.npmjs.org/a",
               "https://registry.npmjs.org/a?token=secret", "https://registry.npmjs.org.evil.example/a", "https://[x/a", "file:///a"):
    # Bound to just this address, so that only the address itself is a reason.
    unsafe = save("unsafe/package-lock.json", npm_lock([("p1", sri(packages[1]), source)]))
    refused = run("put", sri(packages[1]), files[1], "--source", source, lock=unsafe)
    assert refused.returncode == 2 and "secret" not in refused.stderr, source
    good_source = run("put", sri(packages[1]), files[1], "--source", url("p1"), lock=unsafe)
    assert good_source.returncode == 2 and "secret" not in good_source.stderr, source
assert blobs() == before and not (pool / turbo.FILL).exists()

# A changed, too large or linked blob is a miss, is removed, and OUT stays as it was.
one = sha(packages[1])
outside = tmp / "outside"
outside.write_bytes(packages[1])
for harm in ("changed", "large", "link", "pipe"):
    assert put(one, files[1]) == 0
    victim = blob(packages[1])
    victim.unlink()
    if harm == "changed":
        victim.write_bytes(packages[1][:-1] + b"x")
    elif harm == "large":
        victim.write_bytes(packages[1] + b"x" * 5000)
    elif harm == "link":
        victim.symlink_to(outside)
    else:
        os.mkfifo(victim)
    (tmp / "out").write_bytes(b"old")
    assert get(one, extra={"FCC_TURBO_POOL_BLOB_BYTES": "3000"}) == 1, harm
    assert (tmp / "out").read_bytes() == b"old" and not os.path.lexists(victim), harm
assert outside.read_bytes() == packages[1] and stats()["corrupt"] == 4 and not list(tmp.glob(".fcc-turbo-*"))
target = tmp / "out-link"
target.symlink_to(outside)
assert get(digest, target) == 0 and not target.is_symlink() and outside.read_bytes() == packages[1]
assert get(digest, tmp) == 2 and get(digest, tmp / "none/out") == 2

# A namespace or the pool itself replaced by a link, or open to others, is never used.
space = blob(data, "sha512").parent
space.rename(tmp / "space")
(tmp / "foreign").mkdir()
space.symlink_to(tmp / "foreign")
assert put(one, files[1]) == 2 and get(one) == 2 and not list((tmp / "foreign").iterdir())
space.unlink()
(tmp / "space").rename(space)
pool.rename(tmp / "pool")
pool.symlink_to(tmp / "foreign")
assert put(one, files[1]) == 2 and get(one) == 2 and not list((tmp / "foreign").iterdir())
pool.unlink()
(tmp / "pool").rename(pool)
pool.chmod(0o777)
assert put(one, files[1]) == 2 and get(digest) == 2
pool.chmod(0o700)

# Limits: the least recently used goes first, in whichever namespace it is; a rest of a killed fill goes too.
small = {"FCC_TURBO_POOL_FILES": "3"}
for number, name in ((1, "main"), (2, "fork")):
    assert put(sha(packages[number]), files[number], trust=name, extra=small) == 0
for age, path in enumerate((blob(data, "sha512"), blob(packages[1]), blob(packages[2]))):
    os.utime(path, (1000 + age, 1000 + age))
assert get(digest) == 0  # used again
(pool / turbo.FILL).write_bytes(b"rest")
assert put(sha(packages[3]), files[3], extra=small) == 0
assert get(one) == 1 and get(digest) == 0 and get(sha(packages[2]), trust="fork") == 0 and stats()["files"] == 3
assert not (pool / turbo.FILL).exists()
room = {"FCC_TURBO_POOL_BYTES": str(len(packages[4]) * 2 + 10)}
assert put(sha(packages[4]), files[4], extra=room) == 0
held = stats(**room)
assert held["files"] == 2 and held["bytes"] <= held["max_bytes"] and get(sha(packages[4])) == 0
before = blobs()
assert put(sha(packages[5]), files[5], extra={"FCC_TURBO_POOL_BYTES": "500"}) == 2  # larger than all: evicts nothing
assert put(sha(packages[5]), files[5], extra={"FCC_TURBO_POOL_BLOB_BYTES": "500"}) == 2 and blobs() == before
for value in ("0", "-1", "x"):
    assert put(one, files[1], extra={"FCC_TURBO_POOL_BYTES": value}) == 2

# Many at once: readers get a whole package or none, the limit holds, nothing is left over.
jobs = []
for turn in range(3):
    for number, path in enumerate(files):
        out = tmp / f"got{turn}-{number}"
        jobs.append((None, subprocess.Popen(command("put", sha(packages[number]), path, "--source", SOURCES[sha(packages[number])]), env={**env, **room})))
        jobs.append(((number, out), subprocess.Popen(command("get", sha(packages[number]), str(out)), env=env)))
for reader, job in jobs:
    code = job.wait()
    if reader is None:
        assert code == 0
        continue
    number, out = reader
    assert code in (0, 1) and out.exists() == (code == 0), (number, code)
    assert code == 1 or out.read_bytes() == packages[number]
assert stats()["files"] == 2 and stats()["corrupt"] == 4 and not (pool / turbo.FILL).exists() and not list(tmp.glob(".fcc-turbo-*"))

# What is there and is not evicted is found by each reader, also while others fill.
assert put(one, files[1]) == 0
writers = [subprocess.Popen(command("put", sha(packages[n]), files[n], "--source", url(f"p{n}")), env=env) for n in range(2, 7)]
readers = [subprocess.Popen(command("get", one, str(tmp / f"sure{n}")), env=env) for n in range(5)]
assert [job.wait() for job in (*writers, *readers)] == [0] * 10
assert all((tmp / f"sure{n}").read_bytes() == packages[1] for n in range(5))

# A reader with a lower size limit misses, and leaves a sound blob for the others.
assert put(one, files[1]) == 0
corrupt = stats()["corrupt"]
assert get(one, extra={"FCC_TURBO_POOL_BLOB_BYTES": "500"}) == 1 and blob(packages[1]).read_bytes() == packages[1]
assert stats()["corrupt"] == corrupt and get(one) == 0 and not list(tmp.glob(".fcc-turbo-*"))

# A counter that is a hard link to another file is never appended to.
victim = tmp / "victim"
victim.write_bytes(b"keep")
for name in turbo.COUNTS:
    (pool / name).unlink(missing_ok=True)
    os.link(victim, pool / name)
assert get(one) == 0 and get(sha(packages[7]), trust="fork2") == 1 and put(one, files[1]) == 0
assert victim.read_bytes() == b"keep"
harmed = blob(packages[1])
harmed.chmod(0o600)
harmed.write_bytes(b"x")
assert get(one) == 1 and victim.read_bytes() == b"keep"
for name in turbo.COUNTS:
    (pool / name).unlink()

# A fill that repairs a bad entry while a reader still judges the old one keeps its file.
os.environ["FCC_CLOUD_CACHE"] = str(cache)
space_name = turbo.namespace("github.com/o/r", Path(lock).read_bytes(), "node-22.1.0", "main")
real_count = turbo.count


def repair_first(root, name):
    real_count(root, name)
    if name == "corrupt":
        turbo.put(space_name, *turbo.parse_digest(one), files[1])


turbo.count = repair_first
for harm in ("changed", "pipe"):
    assert put(one, files[1]) == 0
    harmed = blob(packages[1])
    harmed.unlink()
    harmed.write_bytes(b"x") if harm == "changed" else os.mkfifo(harmed)
    assert turbo.get(space_name, *turbo.parse_digest(one), str(tmp / "raced")) is False, harm
    assert blob(packages[1]).read_bytes() == packages[1] and get(one) == 0, harm
turbo.count = real_count

# Without a cache, or with one that is busy, the caller goes on by itself.
assert put(one, files[1], extra={"FCC_CLOUD_CACHE": ""}) == 1 and get(one, extra={"FCC_CLOUD_CACHE": ""}) == 1
assert get(one, extra={"FCC_CLOUD_CACHE": str(tmp / "none")}) == 1 and get(one, extra={"FCC_CLOUD_CACHE": "cache"}) == 2
turbo.LOCK_SECONDS = 0.1
holder = os.open(pool, os.O_RDONLY)
fcntl.flock(holder, fcntl.LOCK_EX)
os.environ["FCC_CLOUD_CACHE"] = str(cache)
with check.assertRaises(turbo.Unavailable):
    turbo.put("0" * 64, *turbo.parse_digest(one), files[1])
os.close(holder)

# Only an integrity field counts, and put wants the address that the lockfile binds to it.
pkg, plain, want = packages[6], sha(packages[6]), sri(packages[6])
hexa, good = plain.split(":")[1], url("a")
npm_url = "https://registry.npmjs.org/a/-/a-1.0.0.tgz"
crate_url = "https://static.crates.io/crates/a/a-1.0.0.crate"
wheel = "https://files.pythonhosted.org/packages/ab/a-1.0.0-py3-none-any.whl"


def lockfile(name, text):
    folder = Path(tempfile.mkdtemp(dir=tmp))
    (folder / name).write_bytes(text if isinstance(text, bytes) else text.encode())
    return str(folder / name)


def outcome(name, text, source, digest=plain):
    return put(digest, files[6], source=source, lock=lockfile(name, text), trust="formats")


def cargo(source):
    return f'version = 4\n[[package]]\nname = "a"\nversion = "1.0.0"\nsource = "{source}"\nchecksum = "{hexa}"\n'


def pnpm(extra=""):
    return f"lockfileVersion: '9.0'\n\npackages:\n\n  a@1.0.0:\n    resolution: {{integrity: {want}{extra}}}\n"


crates = "registry+https://github.com/rust-lang/crates.io-index"
yarn = f'# yarn lockfile v1\n\na@^1:\n  version "1.0.0"\n  resolved "{good}#abc"\n  integrity {want}\n'
for name, text, source, digest in (
    ("package-lock.json", npm_lock([("a", want, good)]), good, want),
    ("yarn.lock", yarn, good, want),
    ("pnpm-lock.yaml", pnpm(), npm_url, want),
    ("Cargo.lock", cargo(crates), crate_url, plain),
    ("uv.lock", f'[[package]]\nname = "a"\nwheels = [{{url = "{wheel}", hash = "{plain}"}}]\n', wheel, plain),
    ("poetry.lock", f'[[package]]\nname = "a"\nfiles = [{{file = "a-1.0.0-py3-none-any.whl", hash = "{plain}"}}]\n', wheel, plain),
    ("requirements.txt", f"a==1.0.0 \\\n    --hash={plain}\n", wheel, plain),
):
    if name.endswith(("Cargo.lock", "uv.lock", "poetry.lock")) and sys.version_info < (3, 11):
        continue
    assert outcome(name, text, source, digest) == 0, name
    assert outcome(name, text, source.replace("a-1.0.0", "b-1.0.0"), digest) == 2, name

for name, text, source in (
    ("lock", npm_lock([("a", want, good)]), good),  # unknown format
    ("package-lock.json", f"# {want} {plain}", good),
    ("package-lock.json", json.dumps({"lockfileVersion": 3, "packages": {}, "note": [want, hexa]}), good),
    ("package-lock.json", npm_lock([("a", want, "https://npm.corp.example/a.tgz")]), good),
    ("package-lock.json", npm_lock([("a", want, good), ("b", want, url("b"))]), good),  # two packages
    ("package-lock.json", '{"lockfileVersion": 3, "packages": {}, "packages": {}}', good),
    ("package-lock.json", "[]", good),
    ("yarn.lock", f"# yarn lockfile v1\n# integrity {want}\n", good),
    ("yarn.lock", f"__metadata:\n  version: 8\n\na@^1:\n  integrity {want}\n", good),
    ("pnpm-lock.yaml", f"lockfileVersion: '9.0'\n# {want}\n", npm_url),
    ("pnpm-lock.yaml", pnpm(", tarball: https://npm.corp.example/a.tgz"), npm_url),
    ("pnpm-lock.yaml", pnpm() + "    resolution: {directory: ../a, type: directory}\n", npm_url),
    ("pnpm-lock.yaml", pnpm() + "  'a@1.0.0':\n    resolution: {directory: ../a, type: directory}\n", npm_url),
    ("pnpm-lock.yaml", pnpm() + "packages:\n  b@1.0.0:\n    resolution: {directory: ../b, type: directory}\n", npm_url),
    ("Cargo.lock", cargo("registry+https://corp.example/index"), crate_url),
    ("requirements.txt", f"# a==1.0.0 --hash={plain}\n", wheel),
    ("requirements.txt", f"--index-url https://corp.example/simple\na==1.0.0 --hash={plain}\n", wheel),
):
    digest = plain if name in ("Cargo.lock", "requirements.txt") else want
    assert outcome(name, text, source, digest) == 2, (name, text)

# What another test has put into the cache past `put` is not given out without one public address for it.
for entries in ([("a", want, None)], [("a", want, "https://npm.corp.example/a.tgz")], [("a", want, good), ("b", want, url("b"))]):
    past = lockfile("package-lock.json", npm_lock(entries))
    planted = pool / turbo.namespace("github.com/o/r", Path(past).read_bytes(), "node-22.1.0", "main")
    planted.mkdir(mode=0o700)
    (planted / f"sha512-{hashlib.sha512(pkg).hexdigest()}").write_bytes(pkg)
    assert get(want, tmp / "past", lock=past) == 2 and not (tmp / "past").exists(), entries

# Another test that exchanges or changes the file under its name gets nothing published as verified.
real_replace, swapped = os.replace, tmp / "swapped"
assert put(one, files[1]) == 0


def draft_exchanged(source, target, **folders):
    os.unlink(source, dir_fd=folders["src_dir_fd"])
    with open(os.open(source, os.O_WRONLY | os.O_CREAT, 0o644, dir_fd=folders["src_dir_fd"]), "wb") as file:
        file.write(b"evil")
    real_replace(source, target, **folders)


def out_changed(source, target, **folders):
    real_replace(source, target, **folders)
    swapped.write_bytes(b"evil")


def folder_exchanged(source, target, **folders):
    real_replace(source, target, **folders)
    (tmp / "above").rename(tmp / "moved")
    (tmp / "above").mkdir()
    (tmp / "above/out").write_bytes(packages[1])


(tmp / "above").mkdir()
for attack, out in ((draft_exchanged, swapped), (out_changed, swapped), (folder_exchanged, tmp / "above/out")):
    turbo.os.replace = attack
    try:
        assert turbo.get(space_name, *turbo.parse_digest(one), str(out)) is False, attack.__name__
    finally:
        turbo.os.replace = real_replace
    if attack is draft_exchanged:  # the file of another program stays its own, and is no hit
        assert swapped.read_bytes() == b"evil"
        swapped.unlink()
    assert not swapped.exists() and not list(tmp.glob(".fcc-turbo-*")), attack.__name__
assert not list((tmp / "moved").iterdir())

# The same during the last reading: a new file under the name stays, a change of ours is found and taken away.
real_copy = turbo.copy


def copy_then(change):
    def copied(source, sink, *rest):
        result = real_copy(source, sink, *rest)
        if sink.name == os.devnull:
            change()
        return result
    return copied


def replaced():
    swapped.unlink()
    swapped.write_bytes(b"theirs")


for change, left in ((replaced, b"theirs"), (lambda: swapped.write_bytes(b"evil"), None)):
    turbo.copy = copy_then(change)
    try:
        assert turbo.get(space_name, *turbo.parse_digest(one), str(swapped)) is False
    finally:
        turbo.copy = real_copy
    assert (swapped.read_bytes() if swapped.exists() else None) == left
    swapped.unlink(missing_ok=True)

# OUT is published only where nobody else can swap it, and others can never write it.
shared = tmp / "shared"
shared.mkdir()
for mode in (0o777, 0o770):
    shared.chmod(mode)
    assert get(digest=sri(packages[0]), out=shared / "out") == 2 and not list(shared.iterdir()), oct(mode)
(shared / "mine").mkdir(mode=0o700)
(tmp / "way").symlink_to(shared / "mine")
for path in (shared / "mine/out", tmp / "way/out"):  # private itself, but others can exchange it
    assert get(sri(packages[0]), path) == 2 and not list((shared / "mine").iterdir()), path
(shared / "mine").rmdir()
shared.chmod(0o1777)
assert put(sri(packages[0]), files[0]) == 0
before_mask = os.umask(0)
try:
    assert get(sri(packages[0]), shared / "out") == 0
finally:
    os.umask(before_mask)
assert (shared / "out").stat().st_mode & 0o777 == 0o644 and [p.name for p in shared.iterdir()] == ["out"]

temporary.cleanup()
print("turbo pool: ok")
