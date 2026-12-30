"""Bounded GitHub reads for opted-in spec topology."""

import hashlib
import json
import os
import re
import selectors
import subprocess
import time
from pathlib import Path
from urllib.parse import quote

REQUEST_BYTES = 4 * 1024 * 1024
SPEC_BYTES = 8 * 1024 * 1024
REQUESTS = 128
OID = re.compile(r"[0-9a-f]{40}")
REGULAR = {"100644", "100755"}
SECRET_KEYS = {"PRDKIT_CROSS_REPO_READ_TOKEN", "GH_TOKEN", "GITHUB_TOKEN"}


class Unavailable(Exception):
    pass


def local_env():
    return {key: value for key, value in os.environ.items() if key not in SECRET_KEYS}


class SpecBudget:
    def __init__(self):
        self.remaining = SPEC_BYTES

    def charge(self, size):
        if size > self.remaining:
            raise Unavailable("Aggregate spec byte budget exceeded.")
        self.remaining -= size


def bounded(argv, *, env=None, cap=REQUEST_BYTES, deadline=15):
    """Keep stderr private and stop the actual command on timeout or overflow."""
    end = time.monotonic() + deadline
    with subprocess.Popen(argv, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, env=env) as proc:
        try:
            data = bytearray()
            with selectors.DefaultSelector() as selector:
                selector.register(proc.stdout, selectors.EVENT_READ)
                while True:
                    remaining = end - time.monotonic()
                    if remaining <= 0 or not selector.select(remaining):
                        raise Unavailable("Read deadline exceeded.")
                    chunk = os.read(proc.stdout.fileno(), min(65536, cap - len(data) + 1))
                    if not chunk:
                        break
                    data.extend(chunk)
                    if len(data) > cap:
                        raise Unavailable("Read byte budget exceeded.")
            if proc.wait(timeout=max(0, end - time.monotonic())) != 0:
                raise Unavailable("Required read unavailable.")
            return bytes(data)
        except subprocess.TimeoutExpired as exc:
            raise Unavailable("Read deadline exceeded.") from exc
        finally:
            if proc.poll() is None:
                proc.kill()


def text(data):
    if not data.endswith(b"\n") or b"\r" in data or b"\0" in data:
        raise Unavailable("Expected NUL-free, CR-free, LF-terminated verification text.")
    try:
        return data.decode("utf-8")
    except UnicodeError as exc:
        raise Unavailable("Expected UTF-8 verification text.") from exc


def unique_object(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise Unavailable("Duplicate GitHub metadata field.")
        result[key] = value
    return result


def sha(value):
    return isinstance(value, str) and OID.fullmatch(value) is not None


def safe_path(path):
    return (
        isinstance(path, str)
        and not any(ord(ch) < 32 or ord(ch) == 127 or ch == "\\" for ch in path)
        and all(part not in ("", ".", "..", ".git") for part in path.lower().split("/"))
    )


class GitHub:
    def __init__(self, work, requests=0, budget=None):
        self.work = Path(work)
        self.requests = requests
        self.budget = budget if budget is not None else SpecBudget()
        self.snapshots = {}
        self.trees = {}
        self.blobs = {}

    def read(self, repo, route="", *, raw=False, array=False):
        token = os.environ.get("PRDKIT_CROSS_REPO_READ_TOKEN")
        if not token:
            raise Unavailable("Set PRDKIT_CROSS_REPO_READ_TOKEN in the trusted invocation.")
        self.requests += 1
        if self.requests > REQUESTS:
            raise Unavailable("Remote request budget exceeded.")
        config = self.work / "topology-gh"
        config.mkdir(mode=0o700, exist_ok=True)
        # The receiving-PR credential and ambient gh/Git configuration cannot
        # supply authority for these reads. Preserve the trusted tool PATH.
        env = {
            key: value for key, value in os.environ.items()
            if not key.startswith(("GH_", "GIT_", "DYLD_", "LD_"))
            and key not in SECRET_KEYS
        }
        env.update(
            GH_TOKEN=token, GH_CONFIG_DIR=str(config), XDG_CONFIG_HOME=str(config),
            HOME=str(config), GH_PROMPT_DISABLED="1", GH_PAGER="cat",
        )
        endpoint = "repos/" + quote(repo, safe="/") + route
        argv = ["gh", "api", "--hostname", "github.com"]
        if raw:
            argv += ["-H", "Accept: application/vnd.github.raw+json"]
        try:
            data = bounded([*argv, endpoint], env=env)
        except (OSError, Unavailable) as exc:
            raise Unavailable(f"{repo}: {exc}" if isinstance(exc, Unavailable)
                              else f"{repo}: GitHub read unavailable.") from exc
        if raw:
            return data
        try:
            value = json.loads(data.decode("utf-8"), object_pairs_hook=unique_object)
        except (ValueError, RecursionError) as exc:
            raise Unavailable(f"{repo}: malformed GitHub metadata.") from exc
        if not isinstance(value, list if array else dict):
            raise Unavailable(f"{repo}: malformed GitHub metadata.")
        return value

    def binding(self, repo):
        metadata = self.read(repo)
        canonical = metadata.get("full_name")
        identity = metadata.get("id")
        branch = metadata.get("default_branch")
        if (
            not isinstance(canonical, str) or not canonical.isascii() or canonical.lower() != repo.lower()
            or type(identity) is not int or identity < 1
            or not isinstance(branch, str) or branch == "HEAD"
            or not safe_path(branch)
        ):
            raise Unavailable(f"{repo}: contradictory repository or default branch metadata.")
        ref = f"refs/heads/{branch}"
        try:
            bounded(["git", "check-ref-format", ref], env=local_env())
        except Unavailable as exc:
            raise Unavailable(f"{repo}: invalid default branch.") from exc
        target = self.read(canonical, "/git/ref/heads/" + quote(branch, safe=""))
        pointer = target.get("object")
        if (
            target.get("ref") != ref or not isinstance(pointer, dict)
            or pointer.get("type") != "commit" or not sha(pointer.get("sha"))
        ):
            raise Unavailable(f"{repo}: default ref is not bound to a commit.")
        return {"repository": canonical, "id": identity, "ref": ref, "sha": pointer["sha"]}

    def bind(self, repo):
        key = repo.lower()
        if key not in self.snapshots:
            snapshot = self.binding(repo)
            if any(other["id"] == snapshot["id"] for other in self.snapshots.values()):
                raise Unavailable(f"{repo}: repository identity conflicts with another participant.")
            self.snapshots[key] = snapshot
        return self.snapshots[key]

    def tree(self, snapshot):
        key = (snapshot["id"], snapshot["sha"])
        if key not in self.trees:
            repo = snapshot["repository"]
            commit = self.read(repo, f"/git/commits/{snapshot['sha']}")
            tree = commit.get("tree")
            if commit.get("sha") != snapshot["sha"] or not isinstance(tree, dict) or not sha(tree.get("sha")):
                raise Unavailable(f"{repo}: tree does not bind to the default commit.")
            data = self.read(repo, f"/git/trees/{tree['sha']}?recursive=1")
            entries = data.get("tree")
            if data.get("sha") != tree["sha"] or data.get("truncated") is not False or not isinstance(entries, list):
                raise Unavailable(f"{repo}: unavailable or truncated tree inventory.")
            paths = {}
            for entry in entries:
                if not isinstance(entry, dict):
                    raise Unavailable(f"{repo}: malformed tree inventory.")
                path = entry.get("path")
                if not safe_path(path) or path in paths or not sha(entry.get("sha")):
                    raise Unavailable(f"{repo}: unsafe or duplicate tree entry.")
                paths[path] = entry
            self.trees[key] = paths
        return self.trees[key]

    def blob(self, snapshot, path):
        key = (snapshot["id"], snapshot["sha"], path)
        if key not in self.blobs:
            repo = snapshot["repository"]
            tree = self.tree(snapshot)
            entry = tree.get(path, {})
            path_parts = path.split("/")
            for i in range(1, len(path_parts)):
                ancestor = tree.get("/".join(path_parts[:i]), {})
                if ancestor.get("type") != "tree" or ancestor.get("mode") != "040000":
                    raise Unavailable(f"{repo}: missing or unsafe spec directory.")
            size = entry.get("size")
            if entry.get("type") != "blob" or entry.get("mode") not in REGULAR or type(size) is not int or size < 0:
                raise Unavailable(f"{repo}: missing or unsafe required file: {path}.")
            self.budget.charge(size)
            data = self.read(repo, f"/contents/{quote(path, safe='/')}?ref={snapshot['sha']}", raw=True)
            actual_sha = hashlib.sha1(f"blob {len(data)}\0".encode("ascii") + data).hexdigest()
            if len(data) != size or actual_sha != entry["sha"]:
                raise Unavailable(f"{repo}: file bytes disagree with the tree: {path}.")
            text(data)
            self.blobs[key] = data
        return self.blobs[key]

    def rebind(self, snapshots):
        for snapshot in snapshots:
            if self.binding(snapshot["repository"]) != snapshot:
                raise Unavailable(f"{snapshot['repository']}: repository, default branch or commit moved.")
