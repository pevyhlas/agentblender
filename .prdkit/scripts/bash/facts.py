"""Collect exact-head review evidence without making a gate decision."""

import argparse
from datetime import UTC, datetime
from difflib import unified_diff
import fcntl
from hashlib import file_digest, new as hash_new, sha256
import json
import os
from pathlib import Path
import re
import shlex
import shutil
import signal
import stat
import subprocess
import sys
from tempfile import NamedTemporaryFile, TemporaryDirectory, TemporaryFile

# The wrapper starts Python in isolated mode; explicitly load installed siblings.
sys.path.insert(0, str(Path(__file__).resolve().parent))
import record_signals
import review_check_map
sys.path.pop(0)


VERSION = 5
SUMMARY_LIMIT = 60
SNAPSHOT_MAX_BYTES = 256 * 1024 * 1024
CONFIG = review_check_map.CONFIG
CACHE = ".prdkit/cache/evidence"
SCRIPTS = ".prdkit/scripts/bash"
MANIFEST = ".prdkit/.manifest"
FILES = ("index.json", "summary.md")
FACT_NAMES = ("doctor", "bounds", "diff_check", "adoption", "ci", "path_checks")
BOUNDS_TOOLS = ("review-bounds-lib.sh", "bounds.sh", "review-policy-lib.sh",
                "spec-lib.sh", "spec-navigation-lib.sh", "common.sh")
DIFF = ("git", "diff", "--no-ext-diff", "--no-textconv", "--ignore-submodules=none",
        "--no-relative", "--no-color")
BOUNDS_RESULTS = {"absent": "No spec bounds apply at this revision.",
                  "collected": "applicable bounds listed below and in index.json"}


class Refusal(Exception):
    pass


class SnapshotMismatch(Exception):
    """The filesystem could not represent the frozen tree one-to-one."""

    def __init__(self, path, message):
        self.path = path
        super().__init__(message)


def require(condition, reason):
    if not condition:
        raise Refusal(reason)


def digest(data):
    return sha256(data).hexdigest()


def json_bytes(value):
    return (json.dumps(value, sort_keys=True, indent=2, allow_nan=False) + "\n").encode("ascii")


def one_line(text, limit=220):
    text = " ".join(text.split())
    text = "".join(c if c.isprintable() else ascii(c)[1:-1] for c in text)
    return text if len(text) <= limit else text[:limit - 1] + "…"


def mode(path):
    try:
        return path.lstat().st_mode
    except (FileNotFoundError, NotADirectoryError):
        return 0


def load_map(snapshot, head):
    entry = snapshot.git("ls-tree", "-z", head, "--", f":(literal){CONFIG}")
    if not entry:
        return None, {"kind": "absent"}
    metadata, name = entry.removesuffix(b"\0").split(b"\t", 1)
    perms, kind, oid = metadata.split()
    require(name == os.fsencode(CONFIG) and kind == b"blob" and perms in {b"100644", b"100755"},
            f"{CONFIG}: expected a regular JSON file")
    raw = snapshot.git("cat-file", "blob", oid.decode())
    try:
        rules, _ = review_check_map.parse_map(raw)
        return rules, {"kind": "file", "sha256": digest(raw)}
    except ValueError as exc:
        raise Refusal(str(exc)) from exc


class Collector:
    def __init__(self):
        self.scripts = Path(__file__).parent.resolve()
        self.env = dict(os.environ)
        for name in ("GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_COMMON_DIR",
                     "GIT_OBJECT_DIRECTORY", "GIT_ALTERNATE_OBJECT_DIRECTORIES", "GIT_NAMESPACE",
                     "GIT_GRAFT_FILE", "GIT_SHALLOW_FILE", "GIT_PREFIX", "GIT_CONFIG",
                     "GIT_QUARANTINE_PATH", "GIT_ATTR_SOURCE", "BASH_ENV", "ENV", "CDPATH"):
            self.env.pop(name, None)
        self.env.update(GIT_NO_LAZY_FETCH="1", GIT_NO_REPLACE_OBJECTS="1", GIT_OPTIONAL_LOCKS="0",
                         GIT_ATTR_NOSYSTEM="1", GIT_GRAFT_FILE=os.devnull,
                        GIT_ALLOW_PROTOCOL="", GIT_TERMINAL_PROMPT="0", LC_ALL="C", TZ="UTC",
                        PRDKIT_TODAY=self.env.get("PRDKIT_TODAY") or datetime.now(UTC).date().isoformat())
        self.root = self.scripts
        self.root = Path(os.fsdecode(self.git("rev-parse", "--show-toplevel").removesuffix(b"\n"))).resolve()
        require(self.scripts == self.root / SCRIPTS,
                "run the installed copy under the consumer Git root: .prdkit/scripts/bash/facts.sh")

    def run(self, command, *, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE):
        return subprocess.run(command, cwd=self.root, env=self.env, stdin=stdin,
                              stdout=stdout, stderr=subprocess.PIPE, check=False)

    def git(self, *args, allowed=(0,), **streams):
        proc = self.run(("git", *args), **streams)
        require(proc.returncode in allowed, f"git {shlex.join(args)}: {one_line(self.text(proc.stderr)) or 'failed'}")
        return proc.stdout

    def rev(self, ref):
        return self.git("rev-parse", "--verify", "--end-of-options", f"{ref}^{{commit}}").decode().strip()

    def check_head(self, head):
        require(self.rev("HEAD") == head, "checkout HEAD moved or does not match --head")

    def check_snapshot_size(self, head, budget):
        # Long ls-tree reports expanded sizes without copying blobs; count each path.
        entries = self.git("ls-tree", "-rlz", head).split(b"\0")
        require(not entries[-1], "incomplete snapshot size inventory")
        total = 0
        for entry in entries[:-1]:
            _, kind, oid, size = entry.split(b"\t", 1)[0].split()
            if kind == b"blob":
                require(size.isdigit(), f"snapshot blob unavailable: {oid.decode()}")
                total += int(size)
        require(total <= budget, "not collected: snapshot over budget")

    def normalize(self, text):
        return text.replace(f"{self.root}/", "")

    def text(self, raw):
        return self.normalize(raw.decode("utf-8", "backslashreplace")).rstrip("\n")

    def git_path(self, name):
        return self.root / os.fsdecode(self.git("rev-parse", "--git-path", name).removesuffix(b"\n"))

    def capture(self, command, *, argv=None, diagnostics=None):
        diagnostics = diagnostics or self
        try:
            proc = self.run(argv or command)
        except OSError as exc:
            return {"command": command, "exit_status": None, "result": f"could not start: {exc.strerror}"}, None
        return ({"command": command, "exit_status": proc.returncode, "result": f"exit {proc.returncode}",
                 "stderr": self.normalize(diagnostics.text(proc.stderr))}, proc.stdout)

    def fact(self, command):
        fact, raw = self.capture(command)
        return {**fact, "details": self.text(raw) if raw is not None else None}


class Snapshot(Collector):
    """Private Git metadata and raw HEAD blobs; never register a consumer worktree."""

    def __init__(self, source, directory, base, head):
        self.root = directory / "head"
        self.root.mkdir()
        scratch = directory / "tmp"
        scratch.mkdir()
        self.env = {key: source.env[key] for key in (
            "LC_ALL", "TZ", "PRDKIT_TODAY", "GIT_ALLOW_PROTOCOL", "GIT_TERMINAL_PROMPT",
            "GIT_NO_LAZY_FETCH", "GIT_NO_REPLACE_OBJECTS", "GIT_OPTIONAL_LOCKS", "GIT_ATTR_NOSYSTEM",
        )}
        paths = source.env.get("PATH", os.defpath).split(os.pathsep)
        self.env.update(GIT_CONFIG_NOSYSTEM="1", GIT_CONFIG_GLOBAL=os.devnull, HOME=str(directory),
                        PATH=os.pathsep.join(path for path in paths if os.path.isabs(path)) or os.defpath,
                        TMPDIR=str(scratch))
        self.object_format = source.git("rev-parse", "--show-object-format").decode().strip()
        self.git("init", "--quiet", "--template=", f"--object-format={self.object_format}")
        self.shallow = read_optional(source.git_path("shallow"))
        if self.shallow is not None:
            (self.root / ".git/shallow").write_bytes(self.shallow)
        (self.root / ".git/HEAD").write_text(f"{head}\n", encoding="ascii")
        self.freeze_objects(source, scratch, head)
        require(self.run(("git", "merge-base", "--is-ancestor", base, head)).returncode == 0,
                "base is not in the snapshot's available HEAD history")

    def freeze_objects(self, source, scratch, head):
        # Use the consumer store only to build a self-contained pack. In particular,
        # doctor's abbreviation lookup must never see unrelated or newly hydrated objects.
        objects = os.fsencode(source.git_path("objects").resolve())
        require(b"\n" not in objects, "Git object store path contains a newline")
        alternate = self.root / ".git/objects/info/alternates"
        alternate.write_bytes(objects + b"\n")
        try:
            with TemporaryFile(dir=scratch) as inventory:
                self.git("rev-list", "--objects", "--no-object-names", "--missing=error", head, stdout=inventory)
                inventory.seek(0)
                # Use a non-thin pack: fresh deltas can only use bases in the explicit inventory.
                self.git("pack-objects", "--quiet", "--no-reuse-delta",
                         ".git/objects/pack/pack", stdin=inventory)
        finally:
            alternate.unlink()

    def normalize(self, text):
        return super().normalize(text).replace(str(self.root), ".").replace(self.env["TMPDIR"], "<scratch>")

    def inputs(self, base, head):
        # These are the external utilities used by the shipped local collectors.
        tools = {}
        for name in ("awk", "basename", "bash", "cat", "cksum", "cmp", "cut", "date", "dd",
                     "dirname", "find", "git", "grep", "head", "mkdir", "mktemp", "od", "python3", "readlink",
                     "rm", "sed", "sha256sum", "shasum", "sort", "stat", "tail", "tr", "uniq", "wc"):
            path = shutil.which(name, path=self.env.get("PATH"))
            if path:
                with open(path, "rb") as stream:
                    tools[name] = file_digest(stream, "sha256").hexdigest()
            else:
                tools[name] = None
        return {"base_tree": self.git("rev-parse", f"{base}^{{tree}}").decode().strip(),
                "head_tree": self.git("rev-parse", f"{head}^{{tree}}").decode().strip(),
                "collector_sha256": digest(Path(__file__).read_bytes() + Path(review_check_map.__file__).read_bytes()
                                           + Path(record_signals.__file__).read_bytes()),
                "shallow_sha256": digest(self.shallow) if self.shallow is not None else None,
                "local_tools_sha256": digest(json_bytes(tools)),
                "doctor_date_sha256": digest(self.env["PRDKIT_TODAY"].encode())}

    def materialize(self, head):
        try:
            self.write_tree(head)
        except (FileExistsError, NotADirectoryError, IsADirectoryError) as exc:
            path = Path(exc.filename).relative_to(self.root)
            raise SnapshotMismatch(path, f"snapshot materialization collision: {str(path)!r}") from exc
        self.git("read-tree", head)

    def write_tree(self, head):
        inventory = []
        blobs, links = [], []
        for entry in self.git("ls-tree", "-rtz", head).split(b"\0")[:-1]:
            metadata, name = entry.split(b"\t", 1)
            perms, kind, oid = metadata.split()
            parts = os.fsdecode(name).split("/")
            require(all(part.casefold() not in {"", ".", "..", ".git"} for part in parts),
                    f"unsupported snapshot path: {name!r}")
            path = self.root.joinpath(*parts)
            if (perms, kind) in {(b"040000", b"tree"), (b"160000", b"commit")}:
                path.mkdir()
            else:
                require(kind == b"blob" and perms in {b"100644", b"100755", b"120000"},
                        f"unsupported snapshot entry: {name!r}")
                blobs.append((path, perms, oid))
            inventory.append((path, perms, kind, oid))
        # Stream raw blobs rather than checkout filters, EOL conversion or archive attributes.
        # Materialize symlinks last, so no blob write can follow one.
        with TemporaryFile() as requests:
            requests.writelines(oid + b"\n" for _, _, oid in blobs)
            requests.seek(0)
            with subprocess.Popen(["git", "cat-file", "--batch"], cwd=self.root, env=self.env,
                                  stdin=requests, stdout=subprocess.PIPE) as proc:
                try:
                    stream = proc.stdout
                    for path, perms, oid in blobs:
                        header = stream.readline().split()
                        require(len(header) == 3 and header[:2] == [oid, b"blob"] and header[2].isdigit(),
                                f"snapshot blob unavailable: {oid.decode()}")
                        size = int(header[2])
                        if perms == b"120000":
                            require(0 < size < 4096, f"unsupported symlink: {path.relative_to(self.root)}")
                            links.append((path, os.fsdecode(stream.read(size))))
                        else:
                            with path.open("xb") as output:
                                while size:
                                    chunk = stream.read(min(size, 1024 * 1024))
                                    require(chunk, "incomplete snapshot blob")
                                    output.write(chunk)
                                    size -= len(chunk)
                            path.chmod(0o755 if perms == b"100755" else 0o644)
                        require(stream.read(1) == b"\n", "incomplete snapshot blob")
                    require(proc.wait() == 0, "could not read snapshot blobs")
                except BaseException:
                    if proc.poll() is None:
                        proc.kill()
                    raise
        for path, target in links:
            level = len(path.parent.relative_to(self.root).parts)
            require(not os.path.isabs(target), f"snapshot symlink leaves HEAD: {path.relative_to(self.root)}")
            for part in target.split("/"):
                level += -1 if part == ".." else int(part not in {"", "."})
                require(level >= 0, f"snapshot symlink leaves HEAD: {path.relative_to(self.root)}")
            path.symlink_to(target)
        self.verify_tree(inventory)
        for path, _ in links:
            try:
                resolved = path.resolve()
            except RuntimeError as exc:
                raise Refusal(f"snapshot symlink cycle: {path.relative_to(self.root)}") from exc
            require(resolved.is_relative_to(self.root) and not resolved.is_relative_to(self.root / ".git"),
                    f"snapshot symlink leaves HEAD: {path.relative_to(self.root)}")

    def verify_tree(self, inventory):
        identities = set()
        for path, perms, kind, oid in inventory:
            try:
                info = path.lstat()
                identity = (info.st_dev, info.st_ino)
                if identity in identities:
                    raise ValueError("duplicate file identity")
                if info.st_ino:
                    identities.add(identity)
                if kind != b"blob":
                    if not stat.S_ISDIR(info.st_mode):
                        raise ValueError("not a directory")
                    continue
                h = hash_new(self.object_format, usedforsecurity=False)
                if perms == b"120000" and stat.S_ISLNK(info.st_mode):
                    target = os.fsencode(os.readlink(path))
                    h.update(f"blob {len(target)}\0".encode())
                    h.update(target)
                elif perms != b"120000" and stat.S_ISREG(info.st_mode):
                    h.update(f"blob {info.st_size}\0".encode())
                    with path.open("rb") as stream:
                        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
                            h.update(chunk)
                else:
                    raise ValueError("wrong file type")
                if h.hexdigest().encode() != oid:
                    raise ValueError("wrong blob hash")
            except (OSError, ValueError) as exc:
                relative = path.relative_to(self.root)
                raise SnapshotMismatch(relative, f"snapshot verification mismatch: {str(relative)!r}: {exc}") from exc


def read_optional(path):
    try:
        return path.read_bytes()
    except FileNotFoundError:
        return None


def local_result(data, exit_status, doctor):
    result, findings = data["result"], data["findings"]
    advisories = data["advisories"] if doctor else []
    require((result, exit_status) in {("pass", 0), ("fail", 1)} and
            all(isinstance(rows, list) and all(isinstance(line, str) for line in rows)
                for rows in (findings, advisories)) and bool(findings) == (result == "fail"),
            "inconsistent collector result")
    suffix = f", {len(advisories)} advisory item(s)" if doctor else " (default installation checks)"
    return f"{result}: {len(findings)} finding(s){suffix}"


def local_json(snapshot, command, *, doctor):
    fact, raw = snapshot.capture(command)
    try:
        data = json.loads(raw, object_pairs_hook=review_check_map.unique_object)
        result = local_result(data, fact["exit_status"], doctor)
        # Check that the full payload is safe to serialize, not just the fields summarized.
        json_bytes(data)
        for rows in (data["findings"], data["advisories"] if doctor else []):
            rows[:] = map(snapshot.normalize, rows)
        fact["details"] = data
        fact["result"] = result
    except (ValueError, TypeError, AttributeError, KeyError, Refusal, RecursionError):
        fact["result"] += ": no valid collector report"
        fact["details"] = snapshot.text(raw) if raw is not None else None
    return fact


def ci_result(checks):
    require(isinstance(checks, list) and
            all(isinstance(check[key], str) for check in checks for key in ("name", "status")) and
            all(check[key] is None or isinstance(check[key], str)
                for check in checks for key in ("conclusion", "link")), "invalid required check")
    require(len({check["name"] for check in checks}) == len(checks), "duplicate required check")
    green = sum(check["status"] == "COMPLETED" and check["conclusion"] == "SUCCESS" for check in checks)
    return f"{green}/{len(checks)} required check(s) green" if checks else "no required checks reported"


def ci_fact(collector, snapshot, pr, head, snapshot_gap):
    command = ["bash", f"{SCRIPTS}/pr-state.sh", *([str(pr)] if pr else [])]
    if not pr or not shutil.which("gh", path=collector.env.get("PATH")):
        reason = "no --pr supplied" if not pr else "gh not available on PATH"
        return {"command": command, "exit_status": None, "result": f"not collected: {reason}", "details": None}
    if snapshot_gap:
        return {"command": command, "exit_status": None, "result": f"not collected: {snapshot_gap}", "details": None}
    script = snapshot.root / command[1]
    fact, raw = collector.capture(command, argv=["bash", str(script), *command[2:]], diagnostics=snapshot)
    fact["details"] = None
    if fact["exit_status"] != 0:
        reason = one_line(fact.get("stderr", "")) or fact["result"]
    else:
        try:
            data = json.loads(raw, object_pairs_hook=review_check_map.unique_object)
            observed = data["head_sha"]
            require(observed == head, f"PR head {observed!r} does not match the checkout head")
            require(data["number"] == pr, "PR number differs")
            require(isinstance(data["required_checks"], list), "missing required check inventory")
            checks = [{key: check[key] for key in ("name", "status", "conclusion", "link")}
                      for check in data["required_checks"]]
            result = ci_result(checks)
            checks.sort(key=lambda check: check["name"])
            # Keep only the binding and required-check inventory, not fetched_at or reviews.
            observed = {key: data[key] for key in ("repo", "number", "head_sha", "base_ref", "base_sha")}
            observed["required_checks"] = checks
            json_bytes(observed)
            fact["details"] = observed
            fact["result"] = result
            return fact
        except (ValueError, TypeError, KeyError, Refusal, RecursionError) as exc:
            reason = f"unusable pr-state report ({one_line(str(exc))})"
    fact["result"] = f"not collected: {reason}"
    return fact


def bounds_tools_read(collector):
    paths = (collector.scripts / name for name in BOUNDS_TOOLS)
    return {path.name: read_optional(path) if path.is_file() else None for path in paths}


def bounds_tools_pin(snapshot, head):
    entry = snapshot.git("ls-tree", "-z", head, "--", f":(literal){MANIFEST}")
    match = re.fullmatch(rb"100644 blob ([0-9a-f]{40}|[0-9a-f]{64})\t" +
                         re.escape(MANIFEST.encode()) + b"\0", entry)
    require(match, "expected a committed regular install manifest")
    oid = match[1].decode()
    raw = snapshot.git("cat-file", "blob", oid)
    require(raw.endswith(b"\n") and b"\r" not in raw and b"\0" not in raw,
            "expected LF-terminated install manifest text")
    paths = {f"{SCRIPTS}/{name}".encode(): name for name in BOUNDS_TOOLS}
    hashes = {}
    for row in raw.split(b"\n"):
        checksum, _, path = row.partition(b"  ")
        if path in paths:
            name = paths[path]
            require(name not in hashes and re.fullmatch(rb"[0-9a-f]{64}", checksum),
                    f"invalid or duplicate install manifest hash for {name}")
            hashes[name] = checksum.decode()
    require(len(hashes) == len(paths), "install manifest is missing bounds tool hashes")
    return oid, hashes


def bounds_topology_state(collector):
    """Local-only facts cannot stand in for a topology snapshot."""
    try:
        policy = collector.rev("refs/remotes/origin/HEAD")
    except Refusal:
        return ""
    try:
        entry = collector.git("ls-tree", "-z", policy, "--", f":(literal){MANIFEST}")
        if not entry:
            return ""
        if not entry.startswith((b"100644 blob ", b"100755 blob ")):
            return "trusted install manifest unavailable"
        raw = collector.git("cat-file", "blob", f"{policy}:{MANIFEST}")
        if re.search(rb"(?m)^[ \t]*spec-root([ \t\r:=]|$)", raw):
            return "composite spec bounds unavailable from local-only capture"
    except Refusal:
        return "trusted install manifest unavailable"
    return ""


def bounds_fact(snapshot, change_id, base, head, unsafe_path, tools, stamps, topology_problem):
    # Use the package builder's implementation, but with the frozen BASE and HEAD objects.
    command = ["bash", f"{SCRIPTS}/{BOUNDS_TOOLS[0]}", ".", base, head, change_id]
    unavailable = {"command": command, "exit_status": None, "details": None, "state": "unavailable",
                   "scope_revision": None}
    if topology_problem:
        return {**unavailable, "helper_pin": {"matches": None}, "result": topology_problem}
    try:
        oid, expected = bounds_tools_pin(snapshot, head)
    except Refusal as exc:
        return {**unavailable, "helper_pin": {"matches": None},
                "result": f"bounds not collected: helper pin unavailable ({exc})"}
    different = [name for name in BOUNDS_TOOLS if stamps[name] != expected[name]]
    pin = {"manifest_blob": oid, "sha256": expected, "matches": not different}
    if different:
        return {**unavailable, "helper_pin": pin,
                "result": f"bounds not collected: helper differs from pin ({', '.join(different)})"}
    # Execute the checked bytes, including sourced dependencies, from private scratch.
    with TemporaryDirectory(dir=snapshot.env["TMPDIR"], prefix="bounds-tools-") as scratch:
        directory = Path(scratch)
        for name, data in tools.items():
            (directory / name).write_bytes(data)
        bounds, raw = snapshot.capture(command, argv=[
            command[0], str(directory / BOUNDS_TOOLS[0]), *command[2:], str(unsafe_path)])
    bounds["helper_pin"] = pin
    bounds["details"] = snapshot.text(raw) if raw is not None else None
    state, _, payload = (bounds["details"] or "").partition("\n")
    scope, _, details = payload.partition("\n")
    bounds["scope_revision"] = scope if re.fullmatch(r"[0-9a-f]{40}|[0-9a-f]{64}", scope) else None
    if bounds["exit_status"] == 0 and state in BOUNDS_RESULTS and bounds["scope_revision"] and details:
        bounds.update(state=state, details=details, result=BOUNDS_RESULTS[state])
    else:
        bounds.update(state="unavailable", details=None,
                      result=f"bounds not collected ({bounds['result']})")
    return bounds


def diff_result(status):
    """Derive the public result from the process status, never from diagnostic text."""
    if status is None:
        return "diff check failed (could not start)"
    require(-255 <= status <= 255, "invalid diff check exit status")
    return {0: "clean", 2: "whitespace or conflict-marker findings"}.get(
        status, f"diff check failed (exit {status})")


def collect(collector, snapshot, change_id, base, head, pr, host="github"):
    inputs = snapshot.inputs(base, head)
    tools = bounds_tools_read(collector)
    bounds_tools = {name: digest(data) if data is not None else None for name, data in tools.items()}
    unsafe_path = Path(snapshot.env["TMPDIR"]) / "unsafe-spec-capture"
    bounds = bounds_fact(snapshot, change_id, base, head, unsafe_path, tools, bounds_tools,
                         bounds_topology_state(collector) if host == "github" else "")
    snapshot_gap = None
    if unsafe_path.is_file():
        snapshot_gap = "BASE or HEAD spec inputs could not be verified"
    else:
        try:
            snapshot.materialize(head)
        except SnapshotMismatch as exc:
            snapshot_gap = snapshot.normalize(str(exc))
            # A failure outside the ASCII spec namespace cannot invalidate checked bounds.
            if os.fsencode(exc.path.parts[0]).lower() == b"specs":
                stderr = (bounds.get("stderr", "").rstrip() + "\n" + snapshot_gap).lstrip("\n")
                bounds.update(state="unavailable", details=None, stderr=stderr,
                              result="bounds not collected (snapshot materialization failed)")
    rules, config_stamp = load_map(snapshot, head)
    span = f"{base}..{head}"

    def worktree_fact(script, *, doctor):
        command = ["bash", f"{SCRIPTS}/{script}", "--json"]
        if snapshot_gap:
            return {"command": command, "exit_status": None, "details": None,
                    "result": f"not collected: {snapshot_gap}"}
        return local_json(snapshot, command, doctor=doctor)

    facts = {"doctor": worktree_fact("doctor.sh", doctor=True), "bounds": bounds}
    diff = snapshot.fact([*DIFF, "--check", span, "--"])
    if diff["exit_status"] is None:
        diff["stderr"] = diff["result"]
    diff["result"] = diff_result(diff["exit_status"])
    facts["diff_check"] = diff
    facts["adoption"] = worktree_fact("check-adoption.sh", doctor=False)
    if host == "none":
        facts["ci"] = {"command": None, "exit_status": None, "details": None, "result": "not collected: host is none"}
    else:
        facts["ci"] = ci_fact(collector, snapshot, pr, head, snapshot_gap)
    facts["path_checks"] = map_paths(snapshot, span, rules, facts["ci"])
    # Commands record collection provenance, not steps for the reviewer to execute.
    for fact in facts.values():
        fact["audience"] = "maintainer-rerun-only"
    require(snapshot.inputs(base, head) == inputs and bounds_tools_read(collector) == tools,
            "runtime inputs changed while collecting facts; retry")
    inputs["installed_bounds_tools_sha256"] = bounds_tools
    return {"change_id": change_id, "key": {"version": VERSION, "base": base, "head": head},
            "inputs": {**inputs, "config": config_stamp, "ci_sha256": digest(json_bytes(facts["ci"]))},
            "facts": facts}


def map_paths(collector, span, rules, ci):
    command = [*DIFF, "--name-only", "-z", "--no-renames", span, "--"]
    proc = collector.run(command)
    paths = []
    complete = proc.returncode == 0 and (not proc.stdout or proc.stdout.endswith(b"\0"))
    if complete:
        paths = sorted(set(os.fsdecode(name) for name in proc.stdout.split(b"\0")[:-1]))
    mapped, result = project_paths(paths, rules, ci, complete)
    return {"command": command, "exit_status": proc.returncode, "result": result,
            "stderr": collector.text(proc.stderr), "config": CONFIG, "rules": rules, "paths": mapped}


def project_paths(paths, rules, ci, complete):
    """Derive the path observations from the captured inventory, without Git or a host read."""
    mapped = {}
    reported = {check["name"]: check for check in (ci["details"] or {}).get("required_checks", [])}
    for path in paths:
        names = review_check_map.names_for_path(rules or {}, path)
        mapped[path] = [{"name": name, "state": ("reported" if name in reported else
                         "not reported as required" if ci["details"] is not None else "not collected"),
                         "status": reported.get(name, {}).get("status"),
                         "conclusion": reported.get(name, {}).get("conclusion")} for name in names]
    configuration = "absent" if rules is None else "present"
    result = (f"configuration {configuration}; {sum(map(bool, mapped.values()))}/{len(paths)} changed paths matched"
              if complete else f"configuration {configuration}; changed paths not collected")
    return mapped, result


def summary(pack, index):
    key, facts = pack["key"], pack["facts"]
    lines = [
        f"# Review facts: {pack['change_id']}", "",
        f"Authoritative evidence for base `{key['base']}` and head `{key['head']}` only.",
        "Answers: What did doctor and adoption report? Is the range free of `git diff --check` findings?",
        "Also reports the HEAD bounds, the path-to-check map, and the exact-head CI observation.",
        "Use these captured facts; do not rerun the collectors or reread the spec to derive these answers.",
        "Does not answer design fit, correctness, or spec fit, including whether the diff respects the listed bounds. Those are the reviewer's job.",
        "Evidence only — not a gate decision, approval, or merge authorization.", "",
        f"Key: facts v{key['version']} · `{key['base']}..{key['head']}`.",
        f"Full facts and input stamps: [index.json](index.json) (SHA-256 `{digest(index)}`).", "",
    ]
    labels = {"doctor": "Doctor", "bounds": "Bounds", "diff_check": "Diff whitespace",
              "adoption": "Adoption", "ci": "Exact-head CI", "path_checks": "Path → required checks"}
    for name, label in labels.items():
        lines.append(f"- **{label}:** {one_line(facts[name]['result'])}")

    detail = []
    for name in ("ci", "bounds", "path_checks", "doctor", "diff_check", "adoption"):
        label = labels[name]
        fact = facts[name]
        data = fact.get("details")
        if name in {"doctor", "adoption"} and isinstance(data, dict):
            rows = data["findings"] + [f"Advisory: {line}" for line in data.get("advisories", [])]
        elif name == "ci":
            # Missing CI and its reason are already reported once above. Full diagnostics stay in JSON.
            if data is None:
                continue
            rows = [f"{row['name']}: {row['conclusion'] or row['status']}" for row in data["required_checks"]]
        elif name == "bounds" and data == fact["result"]:
            continue
        elif name == "path_checks":
            rows = [f"{path} → " + ", ".join(
                row["name"] if row["state"] == "not collected" else
                f"{row['name']}: {row['conclusion'] or row['status'] or row['state']}" for row in checks)
                    for path, checks in fact["paths"].items() if checks]
        else:
            rows = data.splitlines() if isinstance(data, str) else []
        rows.extend(f"Diagnostic: {line}" for line in fact.get("stderr", "").splitlines())
        detail.extend(f"    {label}: {one_line(line)}" for line in rows if line.strip())
    if detail:
        lines.extend(("", "## Captured details", ""))
        room = SUMMARY_LIMIT - len(lines)
        if len(detail) > room:
            shown = room - 2
            lines.extend(detail[:shown])
            lines.extend(("", f"{len(detail) - shown} more detail line(s): see [index.json](index.json)."))
        else:
            lines.extend(detail)
    # Every short rendering has a full indexed counterpart; clipping per line is explicit.
    text = "\n".join(lines) + "\n"
    require(len(text.splitlines()) <= SUMMARY_LIMIT, "internal error: summary exceeded line limit")
    return text.encode("utf-8")


def check_bounds(fact, tools, oid_pattern):
    state, pin, scope = fact["state"], fact["helper_pin"], fact["scope_revision"]
    if scope is not None:
        # Closing can recover a record from a historical revision.
        require(re.fullmatch(oid_pattern, scope), "invalid bounds scope revision")
    if pin["matches"] is not None:
        expected = pin["sha256"]
        require(re.fullmatch(oid_pattern, pin["manifest_blob"]) and set(expected) == set(BOUNDS_TOOLS)
                and all(re.fullmatch(r"[a-f0-9]{64}", value) for value in expected.values())
                and pin["matches"] is (expected == tools), "inconsistent bounds helper pin")
    if state == "unavailable":
        require(fact["details"] is None and (fact["result"].startswith("bounds not collected")
                or fact["result"] in {"trusted install manifest unavailable",
                                       "composite spec bounds unavailable from local-only capture"}),
                "bounds claim without observation")
        return
    require(state in BOUNDS_RESULTS and fact["exit_status"] == 0 and pin["matches"] is True and scope
            and fact["result"] == BOUNDS_RESULTS[state] and isinstance(fact["details"], str)
            and fact["details"].strip() and (fact["details"] == BOUNDS_RESULTS["absent"]) == (state == "absent"),
            "inconsistent bounds evidence")


def check_paths(fact, config, ci):
    paths, rules = fact["paths"], fact["rules"]
    require(isinstance(paths, dict) and fact["config"] == CONFIG
            and (rules is None) == (config["kind"] == "absent"), "invalid path inventory")
    if rules is not None:
        require(review_check_map.parse_map(json_bytes(rules))[0] == rules, "invalid path rules")
    complete = fact["exit_status"] == 0
    # A truncated NUL inventory has no paths even when Git exited successfully.
    if not paths and fact["result"].endswith("; changed paths not collected"):
        complete = False
    require(type(fact["exit_status"]) is int and (complete or not paths)
            and project_paths(paths, rules, ci, complete) == (paths, fact["result"]),
            "inconsistent mapped checks")


def check_provenance(pack, base, head):
    """Reject missing collector stamps and claims about a different revision."""
    inputs, facts = pack["inputs"], pack["facts"]
    oid_pattern = r"[a-f0-9]{%d}" % len(head)
    for key in ("base_tree", "head_tree"):
        require(re.fullmatch(oid_pattern, inputs[key]), f"invalid {key}")
    for key in ("collector_sha256", "local_tools_sha256", "doctor_date_sha256", "ci_sha256"):
        require(re.fullmatch(r"[a-f0-9]{64}", inputs[key]), f"invalid {key}")
    require(inputs["shallow_sha256"] is None or re.fullmatch(r"[a-f0-9]{64}", inputs["shallow_sha256"]),
            "invalid shallow stamp")
    config, tools = inputs["config"], inputs["installed_bounds_tools_sha256"]
    require(config == {"kind": "absent"} or
            (config["kind"] == "file" and re.fullmatch(r"[a-f0-9]{64}", config["sha256"])),
            "invalid configuration stamp")
    require(set(tools) == set(BOUNDS_TOOLS) and
            all(value is None or re.fullmatch(r"[a-f0-9]{64}", value) for value in tools.values()),
            "incomplete bounds stamps")
    for name in FACT_NAMES:
        fact = facts[name]
        command = fact["command"]
        require(fact["audience"] == "maintainer-rerun-only" and
                (fact["exit_status"] is None or type(fact["exit_status"]) is int) and
                ((name == "ci" and command is None) or
                 (isinstance(command, list) and command and all(isinstance(arg, str) for arg in command))),
                f"invalid {name} provenance")
    for name, script in (("doctor", "doctor.sh"), ("adoption", "check-adoption.sh")):
        fact = facts[name]
        require(fact["command"] == ["bash", f"{SCRIPTS}/{script}", "--json"], f"invalid {name} command")
        if isinstance(fact["details"], dict):
            require(fact["result"] == local_result(fact["details"], fact["exit_status"], name == "doctor"),
                    f"inconsistent {name} result")
        else:
            require(fact["result"].startswith("not collected:") or
                    fact["result"].endswith(": no valid collector report"), f"missing {name} report")
    span = f"{base}..{head}"
    require(facts["bounds"]["command"] == ["bash", f"{SCRIPTS}/{BOUNDS_TOOLS[0]}", ".", base, head, pack["change_id"]] and
            facts["diff_check"]["command"] == [*DIFF, "--check", span, "--"] and
            facts["path_checks"]["command"] == [*DIFF, "--name-only", "-z", "--no-renames", span, "--"],
            "facts commands do not match range")
    diff = facts["diff_check"]
    # Earlier v5 collectors included the OS error in the no-process result.
    require((diff["exit_status"] is None) == (diff["details"] is None), "inconsistent diff check output")
    legacy_error = (diff["exit_status"] is None and "stderr" not in diff
                    and re.fullmatch(r"diff check failed \(could not start: [^\r\n]+\)", diff["result"]))
    require(legacy_error or diff["result"] == diff_result(diff["exit_status"]), "inconsistent diff check")
    ci = facts["ci"]
    require(digest(json_bytes(ci)) == inputs["ci_sha256"], "CI input stamp mismatch")
    details = ci["details"]
    if details is None:
        require(ci["result"].startswith("not collected:"), "CI claim without observation")
    else:
        require(ci["exit_status"] == 0 and details["head_sha"] == head and
                ci["command"] == ["bash", f"{SCRIPTS}/pr-state.sh", str(details["number"])] and
                ci["result"] == ci_result(details["required_checks"]), "inconsistent exact-head CI evidence")
    check_bounds(facts["bounds"], tools, oid_pattern)
    check_paths(facts["path_checks"], config, ci)


def locators(pack, stamp):
    """Point back into the checked index without exporting paths, logs or host diagnostics."""
    entries = []
    for name in FACT_NAMES:
        fact = pack["facts"][name]
        if name == "bounds":
            result = fact["state"]
        elif name == "diff_check":
            result = diff_result(fact["exit_status"])
        elif name == "path_checks" or isinstance(fact["details"], dict):
            result = fact["result"]
        else:
            result = "not collected"
        entries.append({"id": name, "source": f"index.json#/facts/{name}", "result": result})
    return {"change_id": pack["change_id"], **pack["key"], "index_sha256": stamp,
            "role": "collector", "collector_sha256": pack["inputs"]["collector_sha256"],
            "policy_version": None, "expires_at": None, "authority": "none", "entries": entries}


def check_pair(directory, change_id, base, head, expected_index, export):
    """Check a freshly collected pair or its copy, without running any collectors."""
    require(re.fullmatch(r"[a-f0-9]{40}(?:[a-f0-9]{24})?", base or "")
            and re.fullmatch(r"[a-f0-9]{%d}" % len(base), head or ""),
            "--check-pair requires full --base and --head commit IDs")
    require(stat.S_ISDIR(mode(directory)) and
            all(stat.S_ISREG(mode(directory / name)) for name in FILES),
            "expected a facts directory with regular index.json and summary.md")
    index = (directory / "index.json").read_bytes()
    if expected_index is not None:
        require(expected_index == digest(index), "facts differ from the previously checked pair")
    try:
        pack = json.loads(index)
        require(json_bytes(pack) == index, "noncanonical facts index")
        require(pack["change_id"] == change_id and
                pack["key"] == {"version": VERSION, "base": base, "head": head},
                "facts do not match this change, version and range")
        check_provenance(pack, base, head)
        expected = summary(pack, index)
    except (AttributeError, KeyError, TypeError, ValueError, RecursionError) as exc:
        raise Refusal("malformed facts index") from exc
    require((directory / "summary.md").read_bytes() == expected,
            "facts summary does not match the index")
    stamp = digest(index)
    print(json.dumps(locators(pack, stamp)) if export else stamp)


def cache_dir(collector, change_id, verify):
    directory = collector.root
    rel = Path(CACHE) / change_id / "facts"
    for part in rel.parts:
        directory /= part
        if not mode(directory):
            if verify:
                return None
            directory.mkdir(exist_ok=True)
        require(stat.S_ISDIR(mode(directory)), f"unsafe cache directory: {directory.relative_to(collector.root)}")
    return directory


def compare(directory, new, pack):
    changed = [name for name in FILES if directory is None or not mode(directory / name)
               or (directory / name).read_bytes() != new[name]]
    if not changed:
        return 0
    print("facts drift: " + ", ".join(changed))
    if "index.json" in changed and directory is not None and mode(directory / "index.json"):
        try:
            old = json.loads((directory / "index.json").read_bytes())
            for name in ("key", "change_id", "inputs"):
                if old.get(name) != pack[name]:
                    if name == "key":
                        print(f"- key: {one_line(str(old.get(name)))}\n+ key: {one_line(str(pack[name]))}")
                    else:
                        print(f"  {name} changed")
            for name, fact in pack["facts"].items():
                prior = old.get("facts", {}).get(name, {})
                if prior == fact:
                    continue
                print(f"- {name}: {one_line(str(prior.get('result', '(missing)')))}")
                print(f"+ {name}: {one_line(fact['result'])}")
                if prior.get("result") == fact["result"]:
                    before = json_bytes(prior).decode().splitlines()
                    after = json_bytes(fact).decode().splitlines()
                    diff = unified_diff(before, after, n=0)
                    next(diff, None)  # file labels would repeat index.json
                    next(diff, None)
                    edits = [line for line in diff if line.startswith(("-", "+"))]
                    for line in edits[:4]:
                        print(f"  {one_line(line)}")
                    if len(edits) > 4:
                        print("  … more fact details differ")
        except (ValueError, AttributeError, RecursionError):
            print("  stored index is not a readable facts index")
    return 1


def write_pack(directory, output):
    staged = {}
    try:
        for name, data in output.items():
            with NamedTemporaryFile(dir=directory, prefix=".facts-", delete=False) as tmp:
                staged[name] = Path(tmp.name)
                tmp.write(data)
                tmp.flush()
                os.fsync(tmp.fileno())
        for name in FILES:
            staged[name].replace(directory / name)
    finally:
        for path in staged.values():
            path.unlink(missing_ok=True)


def interrupted(signum, _frame):
    raise Refusal(f"interrupted by signal {signum}")


def main():
    host = os.environ.get("PRDKIT_FACTS_HOST", "github")
    parser = argparse.ArgumentParser(
        prog="facts.sh", allow_abbrev=False, description="Exact-head review facts; never a gate decision.",
        formatter_class=argparse.RawDescriptionHelpFormatter, epilog=(
            f"Output: {CACHE}/<change-id>/facts/{{summary.md,index.json}}\n"
            "Verify the pair for the change and range before attaching to evidence/facts/{summary.md,index.json}:\n"
            '  bash .prdkit/scripts/bash/build-review-package.sh "$id" "$base" "$head" --facts\n'
            "Recheck the copied pair before dispatch.\n"
            "Exit: 0 pack written or verified, 1 verification drift, 2 refusal."))
    parser.add_argument("change_id")
    default_base = "local main or master" if host == "none" else "origin/HEAD"
    parser.add_argument("--base", metavar="REV", help=f"base commit (default: unique merge base with {default_base})")
    parser.add_argument("--head", metavar="REV", help="require checkout HEAD to resolve to REV (default: HEAD)")
    parser.add_argument("--pr", metavar="N", help="collect required checks via pr-state.sh using gh")
    parser.add_argument("--verify", action="store_true", help="recompute and compare; do not write")
    parser.add_argument("--check-pair", type=Path, metavar="DIR",
                        help="check change, full --base/--head IDs and rendered pair; print index SHA-256 without recollecting")
    parser.add_argument("--expect-index", metavar="SHA256", help="require the same index on a copied pair")
    parser.add_argument("--locators", action="store_true",
                        help="with --check-pair, print compact evidence locators as JSON instead of the digest")
    args = parser.parse_args()
    try:
        require(record_signals.CHANGE_ID.fullmatch(args.change_id), "invalid change id")
        if args.check_pair is not None:
            require(not args.verify and args.pr is None, "--check-pair cannot collect or recompute")
            check_pair(args.check_pair, args.change_id, args.base, args.head, args.expect_index, args.locators)
            return 0
        require(not args.locators, "--locators requires --check-pair")
        require(args.expect_index is None, "--expect-index requires --check-pair")
        require(args.pr is None or re.fullmatch(r"[1-9][0-9]{0,8}", args.pr), "--pr expects a positive PR number")
        budget = os.environ.get("PRDKIT_FACTS_SNAPSHOT_MAX_BYTES", str(SNAPSHOT_MAX_BYTES))
        require(re.fullmatch(r"[1-9][0-9]{0,17}", budget),
                "PRDKIT_FACTS_SNAPSHOT_MAX_BYTES expects a positive byte count")
        collector = Collector()
        head = collector.rev("HEAD")
        if args.head is not None:
            require(collector.rev(args.head) == head, "checkout HEAD does not match --head")
        if args.base is None:
            if host == "none":
                tip = os.environ.get("PRDKIT_FACTS_LOCAL_TIP", "")
                require(re.fullmatch(r"[a-f0-9]{40}(?:[a-f0-9]{24})?", tip),
                        "no readable local main or master; pass --base with the review range's base commit")
            else:
                try:
                    tip = collector.rev("refs/remotes/origin/HEAD")
                except Refusal as exc:
                    raise Refusal("no local origin/HEAD; pass --base with the review range's base commit") from exc
            bases = collector.git("merge-base", "--all", tip, head, allowed=(0, 1)).decode().splitlines()
            require(len(bases) == 1, f"no unique merge base with {default_base}; pass --base")
            base = bases[0]
        else:
            base = collector.rev(args.base)
            require(collector.run(("git", "merge-base", "--is-ancestor", base, head)).returncode == 0,
                    "--base must be an ancestor of HEAD")
        def check_cache():
            collector.check_head(head)
            for name in FILES:
                require(collector.run(("git", "check-ignore", "-q", "--",
                                       f"{CACHE}/{args.change_id}/facts/{name}")).returncode == 0,
                        "facts cache must be gitignored and not tracked")

        check_cache()
        collector.check_snapshot_size(head, int(budget))
        for sig in (signal.SIGHUP, signal.SIGINT, signal.SIGTERM):
            signal.signal(sig, interrupted)
        with TemporaryDirectory(prefix="prdkit-facts-") as directory:
            snapshot = Snapshot(collector, Path(directory).resolve(), base, head)
            pack = collect(collector, snapshot, args.change_id, base, head, int(args.pr) if args.pr else None, host)

        index = json_bytes(pack)
        output = {"index.json": index, "summary.md": summary(pack, index)}
        directory = cache_dir(collector, args.change_id, args.verify)
        if directory is None:
            check_cache()
            return compare(None, output, pack)
        fd = os.open(directory, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
        try:
            fcntl.flock(fd, fcntl.LOCK_SH if args.verify else fcntl.LOCK_EX)
            check_cache()
            for name in FILES:
                kind = mode(directory / name)
                require(not kind or stat.S_ISREG(kind), f"unsafe facts file: {name}")
            if args.verify:
                return compare(directory, output, pack)
            write_pack(directory, output)
        finally:
            os.close(fd)
        print(directory.relative_to(collector.root))
        return 0
    except (Refusal, OSError, ValueError) as exc:
        print(f"facts.sh: {exc}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
