#!/usr/bin/env python3
"""Warm cache of public dependency packages for the tests of one cloud machine.

Opt-in: nothing happens until a test command calls it. It lives in $FCC_CLOUD_CACHE, the one folder
those tests share, and keeps only packages whose digest stands in an integrity field of the lockfile,
from the public address that the lockfile binds to it. It never unpacks or runs one. Every test can write to that
folder, so a package is trusted only after its digest was checked again, last on OUT itself. Tests of one machine are
one user: what another test does to OUT after this program has ended, it cannot see.
"""
import argparse
import base64
import binascii
import contextlib
import fcntl
import hashlib
import json
import os
import platform
import re
import secrets
import stat
import sys
import time
from urllib.parse import urlsplit

POOL = "fcc-turbo-pool-v1"
FILL = ".fill"  # only the holder of the pool lock writes it
COUNTS = ("hits", "misses", "corrupt", "fills")
LOCKFILE_BYTES = 64 << 20
LOCK_SECONDS = 30
LIMITS = {"FCC_TURBO_POOL_BYTES": 2 << 30, "FCC_TURBO_POOL_BLOB_BYTES": 256 << 20, "FCC_TURBO_POOL_FILES": 20000}
PUBLIC = {
    "registry.npmjs.org", "registry.yarnpkg.com", "files.pythonhosted.org", "crates.io", "static.crates.io",
    "rubygems.org", "proxy.golang.org", "repo1.maven.org", "repo.maven.apache.org",
}
DIR = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_CLOEXEC
READ = os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC
NEW = os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW | os.O_CLOEXEC


class Refused(ValueError):
    """Wrong or unsafe input: the caller has to change something."""


class Unavailable(Exception):
    """The cache cannot help now: the caller goes on without it."""


def limits():
    found = []
    for name, default in LIMITS.items():
        value = os.getenv(name) or str(default)
        if not re.fullmatch(r"[1-9][0-9]{0,15}", value):
            raise Refused(f"{name} must be a positive whole number")
        found.append(int(value))
    return found


def parse_digest(text):
    """sha256/sha512 as ALGO:HEX or as ALGO-BASE64 (npm integrity) -> (algo, hex)."""
    match = re.fullmatch(r"(sha256|sha512)(?::([0-9a-fA-F]+)|-([A-Za-z0-9+/]+={0,2}))", text)
    if match:
        algo, plain, encoded = match.groups()
        try:
            raw = bytes.fromhex(plain) if plain else base64.b64decode(encoded, validate=True)
        except (ValueError, binascii.Error):
            raw = b""
        if len(raw) == hashlib.new(algo).digest_size:
            return algo, raw.hex()
    raise Refused("the digest must be sha256:HEX, sha512:HEX, sha256-BASE64 or sha512-BASE64")


def repo_identity(text):
    """One name for the ssh and https address of a repository, without the credentials in it."""
    match = re.fullmatch(r"(?:(?:https?|ssh|git)://)?(?:[^/@\s]+@)?([A-Za-z0-9.-]+)(?::[0-9]+(?=/))?[:/]/*(\S+)", text)
    path = re.sub(r"(\.git)?/*$", "", match[2]) if match else ""
    if not re.fullmatch(r"[A-Za-z0-9._~-]+(/[A-Za-z0-9._~-]+)*", path):
        raise Refused("--repo must be HOST/OWNER/NAME or the address of the repository")
    return f"{match[1].lower()}/{path}"


def this_platform():
    return "-".join((sys.platform, platform.machine(), *platform.libc_ver()))


def namespace(repo, lock, runtime, trust, system=None):
    for name, value in (("runtime", runtime), ("trust", trust)):
        if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._+-]{0,63}", value):
            raise Refused(f"--{name} must be 1 to 64 letters, digits, dots, dashes, _ or +")
    parts = {"lock": hashlib.sha256(lock).hexdigest(), "platform": system or this_platform(),
             "repo": repo_identity(repo), "runtime": runtime, "trust": trust}
    return hashlib.sha256(json.dumps(parts, sort_keys=True).encode()).hexdigest()


def is_public(url):
    try:
        parts = urlsplit(url)
        return bool(parts.scheme == "https" and parts.netloc.lower() in PUBLIC and parts.path.strip("/")
                    and not parts.query and not parts.fragment)
    except ValueError:
        return False


def check_source(url):
    if not is_public(url):  # not repeated here: it may hold a token
        raise Refused("--source must be a plain https address, without login or query, at " + ", ".join(sorted(PUBLIC)))


# The parsers below yield (integrity, binding) for each integrity field of a lockfile. The binding says which
# address is that package: ("url", address), (kind, name, version), ("file", name) or None for no public one.


def unique(pairs):
    found = dict(pairs)
    if len(found) != len(pairs):
        raise ValueError("a key stands twice")
    return found


def npm_records(text):
    lock = json.loads(text, object_pairs_hook=unique)
    if lock["lockfileVersion"] not in (1, 2, 3):
        raise ValueError("unknown version")
    old = lock["lockfileVersion"] == 1
    todo = list(lock["dependencies" if old else "packages"].values())
    while todo:
        entry = todo.pop()
        if old:
            todo += entry.get("dependencies", {}).values()
        url = entry.get("resolved")
        for integrity in entry.get("integrity", "").split():
            yield integrity, ("url", url.partition("#")[0]) if url else None


def yarn_records(text):
    if "\n# yarn lockfile v1\n" not in "\n" + text:
        raise ValueError("only yarn lockfile v1")
    for block in re.split(r"\n(?=\S)", text):
        fields = unique(re.findall(r'^  (resolved|integrity) "?([^"\n]*)"?$', block, re.M))
        url = fields.get("resolved", "").partition("#")[0]
        for integrity in fields.get("integrity", "").split():
            yield integrity, ("url", url) if url else None


def pnpm_records(text):
    if not re.search(r"^lockfileVersion: '?[69]\.0'?$", text, re.M):
        raise ValueError("only pnpm lockfile 6 and 9")
    inside, package, resolved, seen = False, None, False, set()
    for line in text.split("\n"):
        key = re.sub(r"['\"\s]", "", line)  # one key can be written in several ways
        if re.match(r"\S", line):
            inside, package = line == "packages:", None
            if key.startswith("packages:"):
                if not inside or "packages" in seen:
                    raise ValueError("the packages stand twice or in an unknown form")
                seen.add("packages")
        elif inside and re.match(r"  \S", line):
            if key in seen:
                raise ValueError("a package stands twice")
            seen.add(key)
            resolved = False
            package = re.fullmatch(r"  '?/?((?:@[a-z0-9._~-]+/)?[A-Za-z0-9._~-]+)@"
                                   r"([0-9]+\.[0-9]+\.[0-9]+[A-Za-z0-9.+-]*)(?:\(.*\))?'?:", line)
        elif inside and re.match(r"    \S", line) and key.startswith(("resolution:", "?", "<<:")):
            if resolved:
                raise ValueError("a resolution stands twice")
            resolved = True
            found = package and re.fullmatch(r"    resolution: \{integrity: ([^\s,}]+)(?:, tarball: ([^\s,}]+))?\}", line)
            if found:
                yield found[1], ("url", found[2]) if found[2] else ("npm", package[1], package[2])


def toml_packages(text):
    try:
        import tomllib
    except ImportError:
        raise Refused("this lockfile needs Python 3.11 or newer") from None
    return tomllib.loads(text).get("package", [])


def cargo_records(text):
    public = ("registry+https://github.com/rust-lang/crates.io-index", "sparse+https://index.crates.io/")
    for entry in toml_packages(text):
        if "checksum" in entry:
            binding = ("crate", entry["name"], entry["version"]) if entry.get("source") in public else None
            yield "sha256:" + entry["checksum"], binding


def uv_records(text):
    for entry in toml_packages(text):
        for file in (*entry.get("wheels", []), entry.get("sdist", {})):
            if "hash" in file:
                yield file["hash"], ("url", file["url"]) if "url" in file else None


def poetry_records(text):
    for entry in toml_packages(text):
        for file in entry.get("files", []):
            yield file["hash"], None if "source" in entry else ("file", file["file"])


def pip_records(text):
    elsewhere, found = False, []
    for line in re.sub(r"\\\r?\n", " ", text).splitlines():
        line = re.sub(r"(^|\s)#.*", "", line).strip()
        if line.startswith("-"):  # another index, or another file that may name one
            elsewhere |= not re.fullmatch(r"--require-hashes|--prefer-binary|--(only|no)-binary[ =]\S+"
                                          r"|(-i |--index-url[ =])https://pypi\.org/simple/?", line)
        entry = re.fullmatch(r"([A-Za-z0-9][A-Za-z0-9._-]*)(?:\[[^\]]*\])?\s*==\s*([A-Za-z0-9.!+_]+)\s*(?:;.*?)?"
                             r"((?:\s+--hash=sha(?:256|512):[0-9a-fA-F]+)+)", line)
        if entry:
            found += [(h, ("pypi", entry[1], entry[2])) for h in re.findall(r"--hash=(\S+)", entry[3])]
    for integrity, binding in found:
        yield integrity, None if elsewhere else binding


LOCKFILES = {"package-lock.json": npm_records, "npm-shrinkwrap.json": npm_records, "yarn.lock": yarn_records,
             "pnpm-lock.yaml": pnpm_records, "Cargo.lock": cargo_records, "uv.lock": uv_records,
             "poetry.lock": poetry_records, "requirements.txt": pip_records}


def bindings(path, lock, algo, digest):
    """What the integrity fields with this digest belong to; empty when there is none."""
    parse = LOCKFILES.get(os.path.basename(path))
    if not parse:
        raise Refused("--lock must be named " + ", ".join(LOCKFILES))
    found = set()
    try:
        for integrity, binding in parse(lock.decode().replace("\r\n", "\n")):
            try:
                same = parse_digest(integrity) == (algo, digest)
            except Refused:  # a weaker or unknown kind of digest
                continue
            if same:
                found.add(binding)
    except Refused:
        raise
    except (ValueError, TypeError, KeyError, AttributeError, RecursionError):
        raise Refused("the lockfile has a format that is not supported or is ambiguous") from None
    return found


def pypi_name(name):
    return re.sub(r"[-_.]+", "-", name).lower()


def belongs(url, binding):
    """True when the public address `url` is that of the package in `binding`."""
    if not binding:
        return False
    kind, name, *version = binding
    if kind == "url":
        return url == name
    parts = urlsplit(url)
    host, path = parts.netloc.lower(), parts.path
    file = path.rsplit("/", 1)[-1]
    if kind == "file":
        return host == "files.pythonhosted.org" and file == name
    version = version[0]
    if kind == "npm":
        return (host in ("registry.npmjs.org", "registry.yarnpkg.com")
                and path == f"/{name}/-/{name.rsplit('/', 1)[-1]}-{version}.tgz")
    if kind == "crate":
        return ((host, path) == ("static.crates.io", f"/crates/{name}/{name}-{version}.crate")
                or (host, path) == ("crates.io", f"/api/v1/crates/{name}/{version}/download"))
    if file.endswith(".whl"):
        found = file.split("-")[:2]
    else:
        found = re.sub(r"\.(tar\.(gz|bz2|xz)|zip)$", "", file).rsplit("-", 1)
    return (host == "files.pythonhosted.org" and len(found) == 2
            and (pypi_name(found[0]), found[1]) == (pypi_name(name), version))


def is_package(head):
    """gzip, zip, xz, bzip2 or tar. Programs, scripts, keys and settings begin in another way."""
    return head.startswith((b"\x1f\x8b", b"PK\x03\x04", b"\xfd7zXZ\0", b"BZh")) or head[257:262] == b"ustar"


@contextlib.contextmanager
def opened(path, limit):
    """A regular file of the caller, never through a link."""
    try:
        fd = os.open(path, READ)
    except OSError as error:
        raise Refused(f"cannot open {path}: {error.strerror}") from None
    info = os.fstat(fd)
    if not stat.S_ISREG(info.st_mode):
        os.close(fd)
        raise Refused(f"{path} is not a regular file")
    with os.fdopen(fd, "rb") as file:
        if info.st_size > limit:
            raise Refused(f"{path} is larger than {limit} bytes")
        yield file


@contextlib.contextmanager
def directory(name, parent, create):
    """A folder of the pool, opened without following links; nobody else may own or write it."""
    if create:
        with contextlib.suppress(FileExistsError):
            os.mkdir(name, 0o700, dir_fd=parent)
    try:
        fd = os.open(name, DIR, dir_fd=parent)
    except FileNotFoundError:
        raise
    except OSError:
        raise Refused("a folder of the cache is a link or not a folder") from None
    try:
        info = os.fstat(fd)
        if info.st_uid != os.geteuid() or info.st_mode & 0o022:
            raise Refused("a folder of the cache belongs to somebody else or others can write to it")
        yield fd
    finally:
        os.close(fd)


@contextlib.contextmanager
def pool(create=True):
    base = os.getenv("FCC_CLOUD_CACHE")
    if not base:
        raise Unavailable("FCC_CLOUD_CACHE is not set: no cache here")
    if not os.path.isabs(base):
        raise Refused("FCC_CLOUD_CACHE must be an absolute path")
    try:
        parent = os.open(base, DIR)
    except OSError as error:
        raise Unavailable(f"FCC_CLOUD_CACHE cannot be opened: {error.strerror}") from None
    try:
        # The shared folder is open to every user of the machine: each has a pool of its own.
        with directory(f"{POOL}-{os.geteuid()}", parent, create) as fd:
            yield fd
    finally:
        os.close(parent)


@contextlib.contextmanager
def locked(root):
    end = time.monotonic() + LOCK_SECONDS
    while True:
        try:
            fcntl.flock(root, fcntl.LOCK_EX | fcntl.LOCK_NB)
            break
        except BlockingIOError:
            if time.monotonic() > end:
                raise Unavailable("another test keeps the cache busy") from None
            time.sleep(0.05)
    try:
        yield
    finally:
        fcntl.flock(root, fcntl.LOCK_UN)


def count(root, name):
    """One byte for each event: appending needs no lock."""
    with contextlib.suppress(OSError):
        fd = os.open(name, os.O_WRONLY | os.O_CREAT | os.O_APPEND | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC,
                     0o600, dir_fd=root)
        try:
            info = os.fstat(fd)
            if stat.S_ISREG(info.st_mode) and info.st_nlink == 1:  # never into a file that has another name too
                os.write(fd, b".")
        finally:
            os.close(fd)


def copy(source, target, algo, limit):
    """Copies at most `limit` bytes; the digest is that of the bytes written. (size, None) when there are more."""
    digest, size = hashlib.new(algo), 0
    while chunk := source.read(1 << 20):
        size += len(chunk)
        if size > limit:
            return size, None
        digest.update(chunk)
        target.write(chunk)
    return size, digest.hexdigest()


def discard(root, space, name, judged):
    """Counts a bad entry and removes it, unless a fill has put another file there since it was judged."""
    count(root, "corrupt")
    with contextlib.suppress(OSError, Unavailable), locked(root):  # a fill renames only under this lock
        now = os.stat(name, dir_fd=space, follow_symlinks=False)
        # `judged` is still open, so no new file can have got its inode.
        if (not stat.S_ISREG(now.st_mode) if judged is None else os.path.samestat(now, os.fstat(judged.fileno()))):
            os.unlink(name, dir_fd=space)


def damaged(source, algo, digest):
    """For a blob over this reader's size limit: a fill with a higher limit may have left it, and rightly."""
    source.seek(0)
    with open(os.devnull, "wb") as sink:
        actual = copy(source, sink, algo, max(limits()[0], LIMITS["FCC_TURBO_POOL_BYTES"]))[1]
    return actual is not None and actual != digest  # too large to check: left alone


def inventory(root, clean=False):
    """[(last use, size, namespace, name)]. `clean`, under the lock, removes what a killed fill or a stranger left."""
    found = []
    for space in os.listdir(root):
        if not re.fullmatch(r"[0-9a-f]{64}", space):
            continue
        with contextlib.suppress(FileNotFoundError, Refused), directory(space, root, False) as fd:
            for name in os.listdir(fd):
                with contextlib.suppress(FileNotFoundError):
                    info = os.stat(name, dir_fd=fd, follow_symlinks=False)
                    if stat.S_ISREG(info.st_mode) and re.fullmatch(r"sha(256|512)-[0-9a-f]+", name):
                        found.append((info.st_mtime_ns, info.st_size, space, name))
                    elif clean and not stat.S_ISDIR(info.st_mode):
                        os.unlink(name, dir_fd=fd)
    return found


def make_room(root, space, name, size, most_bytes, most_files):
    entries = sorted(e for e in inventory(root, clean=True) if e[2:] != (space, name))
    total, files = size + sum(e[1] for e in entries), 1 + len(entries)
    for _, old, where, what in entries:
        if total <= most_bytes and files <= most_files:
            break
        with directory(where, root, False) as fd:
            os.unlink(what, dir_fd=fd)
        total, files = total - old, files - 1
        if where != space:
            with contextlib.suppress(OSError):  # still holds others
                os.rmdir(where, dir_fd=root)


def put(space, algo, digest, path):
    most_bytes, most_blob, most_files = limits()
    most_blob = min(most_blob, most_bytes)
    with opened(path, most_blob) as source, pool() as root, locked(root):
        with contextlib.suppress(FileNotFoundError):
            os.unlink(FILL, dir_fd=root)  # of a fill that was killed
        try:
            with os.fdopen(os.open(FILL, NEW, 0o400, dir_fd=root), "wb") as target:
                if not is_package(source.read(512)):
                    raise Refused("not a package: only gzip, zip, xz, bzip2 and tar files are kept")
                source.seek(0)
                size, actual = copy(source, target, algo, most_blob)
            if actual != digest:
                raise Refused("the file does not have this digest")
            name = f"{algo}-{digest}"
            make_room(root, space, name, size, most_bytes, most_files)
            with directory(space, root, True) as fd:
                os.rename(FILL, name, src_dir_fd=root, dst_dir_fd=fd)
        finally:
            with contextlib.suppress(FileNotFoundError):
                os.unlink(FILL, dir_fd=root)
        count(root, "fills")


@contextlib.contextmanager
def destination(path):
    """The folder of OUT, held open. No other user may be able to swap a file in it, or a folder above it."""
    given, real = os.path.abspath(path), os.path.realpath(path)
    for folder in {given, real}:
        while True:
            info = os.stat(folder)
            # In a sticky folder only the owner of a file, of the folder or root can rename or remove it.
            if info.st_uid not in (0, os.geteuid()) or (info.st_mode & 0o022 and not info.st_mode & stat.S_ISVTX):
                raise Refused("the folder of OUT, or one above it, belongs to somebody else or others can write to it")
            if folder == os.path.dirname(folder):
                break
            folder = os.path.dirname(folder)
    fd = os.open(real, DIR)
    try:
        yield fd
    finally:
        os.close(fd)


def published(out, target, algo, digest):
    """True when the path OUT leads to the file `target` and that still has the digest: another test may have
    exchanged or changed it under its name."""
    try:
        with os.fdopen(os.open(out, READ), "rb") as shown, open(os.devnull, "wb") as sink:
            info = os.fstat(shown.fileno())
            return (os.path.samestat(info, os.fstat(target.fileno()))
                    and copy(shown, sink, algo, info.st_size)[1] == digest
                    and os.path.samestat(info, after := os.stat(out))  # still, and not written to during the reading
                    and (info.st_size, info.st_ctime_ns) == (after.st_size, after.st_ctime_ns))
    except OSError:
        return False


def get(space, algo, digest, out):
    """True when `out` now holds the package with exactly this digest; otherwise `out` is as it was,
    gone, or what another program has put there meanwhile."""
    if os.path.isdir(out) or not os.path.isdir(os.path.dirname(out) or "."):
        raise Refused("OUT must be a file in a folder that exists")
    name, most_blob = f"{algo}-{digest}", limits()[1]
    draft = f".fcc-turbo-{secrets.token_hex(8)}"
    with destination(os.path.dirname(out) or ".") as folder, pool() as root:
        try:
            with directory(space, root, False) as fd:
                if not stat.S_ISREG(os.stat(name, dir_fd=fd, follow_symlinks=False).st_mode):
                    discard(root, fd, name, None)
                    raise FileNotFoundError
                with os.fdopen(os.open(name, READ, dir_fd=fd), "rb") as source, \
                        os.fdopen(os.open(draft, NEW, 0o644, dir_fd=folder), "wb") as target:
                    actual = copy(source, target, algo, most_blob)[1]
                    target.flush()
                    if actual != digest:
                        if actual is not None or damaged(source, algo, digest):
                            discard(root, fd, name, source)
                        raise FileNotFoundError
                    os.utime(source.fileno())  # the least recently used goes first
                    with locked(root):  # two lookups for one OUT: the second publishes after the first has checked
                        os.replace(draft, os.path.basename(out), src_dir_fd=folder, dst_dir_fd=folder)
                        if not published(out, target, algo, digest):
                            # What another program has put there meanwhile is not ours to remove.
                            if os.path.samestat(os.stat(os.path.basename(out), dir_fd=folder, follow_symlinks=False),
                                                os.fstat(target.fileno())):
                                os.unlink(os.path.basename(out), dir_fd=folder)
                            raise FileNotFoundError
        except FileNotFoundError:
            count(root, "misses")
            return False
        finally:
            with contextlib.suppress(FileNotFoundError):
                os.unlink(draft, dir_fd=folder)
        count(root, "hits")
        return True


def stats():
    most_bytes, most_blob, most_files = limits()
    entries, counts = [], dict.fromkeys(COUNTS, 0)
    with contextlib.suppress(FileNotFoundError), pool(create=False) as root:
        entries = inventory(root)
        for name in COUNTS:
            with contextlib.suppress(FileNotFoundError):
                counts[name] = os.stat(name, dir_fd=root, follow_symlinks=False).st_size
    return {"namespaces": len({e[2] for e in entries}), "files": len(entries), "bytes": sum(e[1] for e in entries),
            "max_files": most_files, "max_bytes": most_bytes, "max_blob_bytes": most_blob, **counts}


def main(argv=None):
    parser = argparse.ArgumentParser(
        prog="fcc_turbo_pool.py", description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter,
        epilog="exit: 0 done; 1 not in the cache, or no cache now: download it as usual; 2 refused, wrong or unsafe input\n"
               "limits, by environment: " + ", ".join(f"{k} ({v})" for k, v in LIMITS.items()))
    commands = parser.add_subparsers(dest="command", required=True)
    common = argparse.ArgumentParser(add_help=False)
    common.add_argument("--repo", required=True, help="HOST/OWNER/NAME or the address of the repository")
    common.add_argument("--lock", required=True, metavar="FILE", help="the lockfile, under its usual name; another content is another namespace")
    common.add_argument("--runtime", required=True, help="with its version, such as node-22.12.0")
    common.add_argument("--trust", required=True, help="who wrote the code under test, such as main or fork; never shared")
    one = argparse.ArgumentParser(add_help=False)
    one.add_argument("digest", help="as in the lockfile: sha256:HEX, sha512:HEX, sha256-BASE64 or sha512-BASE64")
    commands.add_parser("key", parents=[common], help="print the namespace")
    command = commands.add_parser("get", parents=[common, one], help="copy a package to OUT, its digest checked")
    command.add_argument("out")
    command = commands.add_parser("put", parents=[common, one], help="keep a package that was just downloaded")
    command.add_argument("file")
    command.add_argument("--source", required=True, metavar="URL",
                         help="its address at a public registry; never give a private package of that registry")
    commands.add_parser("stats", help="print what the cache holds and how often it helped, as JSON")
    args = parser.parse_args(argv)
    try:
        if args.command == "stats":
            print(json.dumps(stats(), sort_keys=True))
            return 0
        with opened(args.lock, LOCKFILE_BYTES) as file:
            lock = file.read(LOCKFILE_BYTES)
        space = namespace(args.repo, lock, args.runtime, args.trust)
        if args.command == "key":
            print(space)
            return 0
        algo, digest = parse_digest(args.digest)
        found = bindings(args.lock, lock, algo, digest)
        if not found:
            raise Refused("this digest does not stand in an integrity field of the lockfile")
        # Also for get: another test can have put into the cache what `put` refuses.
        binding = next(iter(found)) if len(found) == 1 else None
        if not binding or binding[0] == "url" and not is_public(binding[1]):
            raise Refused("the lockfile binds this digest to no public address, or to more than one package")
        if args.command == "get":
            return 0 if get(space, algo, digest, args.out) else 1
        check_source(args.source)
        if not belongs(args.source, binding):
            raise Refused("the lockfile does not bind this digest to this --source")
        put(space, algo, digest, args.file)
        return 0
    except Refused as error:
        print(f"fcc_turbo_pool: refused: {error}", file=sys.stderr)
        return 2
    except Unavailable as error:
        print(f"fcc_turbo_pool: {error}", file=sys.stderr)
    except OSError as error:
        print(f"fcc_turbo_pool: the cache cannot be used: {error.strerror or error}", file=sys.stderr)
    return 1


if __name__ == "__main__":
    sys.exit(main())
