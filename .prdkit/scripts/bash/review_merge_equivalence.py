"""Shared Git deltas and local merge evidence. No review or build verdict."""

import os
from pathlib import Path
import re
import subprocess
from tempfile import TemporaryDirectory
import time

# Queue workers load these readers beside the pinned launcher. Only the local
# proof needs the installed Git adapter, imported at its points of use.
EMPTY_TREE = "4b825dc642cb6eb9a060e54bf8d69288fbee4904"
PROTECTED = (".prdkit", ".product-kit", ".github/workflows")
CHANGE_ID = re.compile(
    rb"[0-9]{3,}-[a-z0-9]+(?:-[a-z0-9]+)*|"
    rb"[a-z0-9]+(?:-[a-z0-9]+)*-(?=[a-z0-9]*[0-9])(?=[a-z0-9]*[a-z])[0-9a-hjkmnp-tv-z]{2,6}"
)
HISTORY_LIMIT = 256
READ_LIMIT = 8 * 1024 * 1024
PACK_LIMIT = 128 * 1024 * 1024
DIFF = ("--no-renames", "--no-ext-diff", "--no-textconv", "--ignore-submodules=none")
RAW = ("--raw", "-r", "-t", "-z", "--no-abbrev", *DIFF)


def require(condition, reason):
    if not condition:
        raise ValueError(reason)


def oid(value):
    return isinstance(value, str) and re.fullmatch(r"[0-9a-f]{40}", value) is not None


def parents(path):
    while b"/" in path:
        path = path.rsplit(b"/", 1)[0]
        yield path


def parse_delta(raw):
    chunks = raw.split(b"\0")
    require(chunks.pop() == b"" and len(chunks) % 2 == 0, "Incomplete delta")
    records = {}
    for meta, path in zip(chunks[::2], chunks[1::2]):
        match = re.fullmatch(rb":([0-7]{6}) ([0-7]{6}) ([0-9a-f]{40}) ([0-9a-f]{40}) ([ADMT])", meta)
        require(match and path not in records and not set(path.split(b"/")) & {b"", b".", b".."},
                "Invalid delta entry")
        old_mode, new_mode, old_oid, new_oid, status = match.groups()
        missing = b"0" * 40
        require((old_mode == b"000000") == (old_oid == missing) == (status == b"A")
                and (new_mode == b"000000") == (new_oid == missing) == (status == b"D"),
                "Inconsistent delta entry")
        records[path] = old_mode, new_mode, old_oid, new_oid
    return records


def collisions(own, context):
    return (any(path in context or any(p in context for p in parents(path)) for path in own)
            or any(any(p in own for p in parents(path)) for path in context))


class _Objects:
    def __init__(self, root, scratch):
        from record_signals import GIT_SECONDS

        self.deadline = time.monotonic() + GIT_SECONDS
        self.env = dict(PATH=os.environ.get("PATH", os.defpath), HOME=scratch, LC_ALL="C",
                        GIT_CONFIG_NOSYSTEM="1", GIT_CONFIG_GLOBAL=os.devnull, GIT_ATTR_NOSYSTEM="1",
                        GIT_NO_REPLACE_OBJECTS="1", GIT_NO_LAZY_FETCH="1", GIT_ALLOW_PROTOCOL="",
                        GIT_TERMINAL_PROMPT="0", GIT_OPTIONAL_LOCKS="0")
        self.repo = root
        info = self.git("local objects", "rev-parse", "--is-shallow-repository", "--show-object-format",
                        "--path-format=absolute", "--git-path", "objects").splitlines()
        require(len(info) == 3 and info[:2] == [b"false", b"sha1"] and os.path.isabs(info[2]),
                "Local objects: provide a complete, non-shallow SHA-1 repository.")
        self.repo = scratch
        self.git("private object store", "init", "--quiet", "--bare", "--template=")
        self.alternate = Path(scratch) / "objects/info/alternates"
        self.alternate.write_bytes(info[2] + b"\n")
        self.env["GIT_ATTR_SOURCE"] = EMPTY_TREE

    def git(self, check, *args, data=None):
        from record_signals import read_git

        try:
            if data is None:
                return read_git(self.repo, args, env=self.env, cap=READ_LIMIT, deadline=self.deadline)
            # Only fixed-size answers per bounded input record (size, pack ID or patch ID).
            result = subprocess.run(["git", "-C", self.repo, *args], input=data, env=self.env,
                                    timeout=self.deadline - time.monotonic(), stdout=subprocess.PIPE,
                                    stderr=subprocess.DEVNULL, check=True)
            return result.stdout
        except subprocess.TimeoutExpired:
            raise ValueError(f"{check}: Git read deadline exceeded.") from None
        except subprocess.CalledProcessError:
            raise ValueError(f"{check}: Git failed; verify local objects.") from None
        except ValueError as exc:
            raise ValueError(f"{check}: {exc}") from exc

    def isolate(self, head, second, snapshots):
        # Both remerge and merge-tree can freshen even an alternate's loose objects.
        # Copy commit ancestry and only the inspected snapshots, then disconnect.
        commits = self.git("commit ancestry", "rev-list", head, second)
        objects = self.git("snapshot objects", "rev-list", "--objects", "--no-object-names",
                           "--missing=error", "--no-walk=unsorted", *snapshots)
        inventory = commits + objects
        sizes = self.git("object sizes", "cat-file", "--batch-check=%(objectsize)", data=inventory).splitlines()
        require(len(sizes) == inventory.count(b"\n") and all(size.isdigit() for size in sizes),
                "Missing local objects; provide complete history.")
        require(sum(map(int, sizes)) <= PACK_LIMIT, f"Snapshot exceeds {PACK_LIMIT} bytes; request fresh review.")
        self.git("private snapshot", "pack-objects", "--quiet", "--threads=1", "--window=0",
                 "objects/pack/pack", data=inventory)
        self.alternate.unlink()

    def delta(self, check, start, end):
        raw = self.git(check, "diff-tree", "--no-commit-id", *RAW, start, end, "--")
        return _delta(check, raw)

    def patch_id(self, check, start, end):
        patch = self.git(check, "diff", "--binary", "--full-index", *DIFF, start, end, "--")
        result = self.git(check, "patch-id", "--stable", data=patch)
        match = re.fullmatch(rb"([0-9a-f]{40}) 0{40}\n", result)
        require(match, f"{check}: expected one nonempty stable patch ID; request fresh review.")
        return match[1].decode("ascii")


def _delta(check, raw):
    try:
        return parse_delta(raw)
    except ValueError:
        raise ValueError(f"{check}: invalid path inventory or unsupported file/directory transition; "
                         "request fresh review.") from None


def _files(delta):
    # -r -t includes every changed ancestor. Drop only intermediate entries:
    # siblings are disjoint, but a terminal empty tree is a changed path too.
    return delta.keys() - {path.rpartition(b"/")[0] for path in delta}


def _policy_changed(delta, protected):
    # Also refuse a file or symlink replacing an ancestor of a policy path.
    return not protected.isdisjoint(delta) or collisions(_files(delta), protected)


def _refuse(reason, paths, action="request fresh review"):
    # Emit one bounded, escaped witness. A file/directory prefix collision need
    # not have an exact common entry in the two leaf inventories.
    path = min(paths, default=None)
    detail = f": {ascii(os.fsdecode(path))[:160]}" if path else " (path prefix)"
    raise ValueError(f"{reason}{detail}; {action}.")


def _imported(store, head, second, own, protected, *, stale=False):
    rows = store.git("imported history", "rev-list", "--parents", f"--max-count={HISTORY_LIMIT + 1}",
                     second, "^" + head).decode("ascii").splitlines()
    require(len(rows) <= HISTORY_LIMIT, f"Imported history exceeds {HISTORY_LIMIT} commits; request fresh review.")
    commits = [row.split() for row in rows]
    require(commits and all(row and all(map(oid, row)) for row in commits), "Missing imported commit history.")
    require(sum(max(1, len(row) - 1) for row in commits) <= 2 * HISTORY_LIMIT,
            "Imported parent-edge budget exceeded; request fresh review.")
    # One diff per parent, including side histories and roots. Two consecutive
    # NULs cannot occur inside a raw delta, even for arbitrary byte paths.
    tips = [row[0] for row in commits]
    raw = store.git("imported paths", "log", "--no-walk=unsorted", "-m", "--root",
                    "--format=%x00%x00edge%H", *RAW, *tips, "--")
    prefix, *edges = raw.split(b"\0\0edge")
    seen = set()
    for edge in edges:
        tip, sep, delta = edge.partition(b"\0")
        require(sep and (not delta or delta.startswith(b"\n")), "Incomplete imported path inventory.")
        tip = tip.decode("ascii")
        seen.add(tip)
        paths = _delta("imported paths", delta.removeprefix(b"\n"))
        files = _files(paths)
        action = "update the branch" if stale else "request fresh review"
        if collisions(files, own):
            _refuse(f"Imported path overlap at {tip}", files & own, action)
        if _policy_changed(paths, protected):
            label = "trust" if stale else "policy"
            _refuse(f"Imported {label} drift at {tip}", protected.intersection(paths), action)
    require(not prefix and seen == set(tips), "Incomplete imported history; verify local objects.")
    return len(tips), {commit for row in commits for commit in row}


def compare_target(root, target, head, trust):
    """Only stale-head evidence. No approval, mergeability or producer verdict."""
    require(oid(target) and oid(head), "Supply full target and PR commit IDs.")
    with TemporaryDirectory(prefix="review-target-") as scratch:
        store = _Objects(root, scratch)
        bases = store.git("unique merge base", "merge-base", "--all", head, target).decode("ascii").splitlines()
        require(len(bases) == 1 and oid(bases[0]), "Ambiguous merge base; inspect the target.")
        base = bases[0]
        if base != target:
            own = _files(store.delta("PR paths", base, head))
            _imported(store, head, target, own, {os.fsencode(p) for p in trust}, stale=True)
        return dict(head=head, target=target, merge_base=base, result="disjoint")


def prove(root, reviewed, merge, target, protected_paths, policy_paths=()):
    """Prove a single ordered merge or raise ValueError. Caller verifies target and policy.

    protected_paths are literal repository-relative file or directory names. The
    returned merge_base is a graph fact, never evidence of a review-time target.
    """
    from multi_repo_github import safe_path

    require(all(map(oid, (reviewed, merge, target))), "Supply full reviewed, merge and verified target commit IDs.")
    require(isinstance(protected_paths, (list, tuple, set, frozenset)) and protected_paths
            and all(map(safe_path, protected_paths)), "Supply trusted literal protected paths.")
    protected = {os.fsencode(path) for path in protected_paths}
    try:
        with TemporaryDirectory(prefix="review-merge-") as scratch:
            store = _Objects(root, scratch)
            return _prove(store, reviewed, merge, target, protected, {os.fsencode(p) for p in policy_paths})
    except OSError as exc:
        raise ValueError("Cannot read local objects or prepare the private Git store.") from exc


def _prove(store, head, merge, target, protected, policy):
    git = store.git
    ids = git("merge parents", "log", "-1", "--format=%H %T %P", merge, "--").decode("ascii").split()
    require(len(ids) == 4 and all(map(oid, ids)) and ids[0] == merge and ids[2] == head,
            "Expected exactly two merge parents with the reviewed head first; request fresh review.")
    _, tree, _, second = ids
    chain = git("verified target", "rev-list", "--first-parent", f"--max-count={HISTORY_LIMIT + 1}",
                target).decode("ascii").splitlines()
    require(chain and chain[0] == target, "Verified target must be a local commit.")
    if second not in chain[:HISTORY_LIMIT]:
        require(len(chain) <= HISTORY_LIMIT, f"Target first-parent walk exceeds {HISTORY_LIMIT} commits; "
                "request fresh review.")
        raise ValueError("Second parent is off the verified target first-parent chain; request fresh review.")
    bases = git("unique merge base", "merge-base", "--all", head, second).decode("ascii").splitlines()
    require(len(bases) == 1 and oid(bases[0]), "Ambiguous merge base; request fresh review.")
    base = bases[0]
    require(base not in (head, second), "Expected divergent merge parents; request fresh review.")
    own = _files(store.delta("reviewed paths", base, head))
    incoming = _files(store.delta("target paths", base, second))
    if collisions(own, incoming):
        _refuse("Reviewed and target paths overlap", own & incoming)
    applied = store.delta("merged policy", second, merge)
    if _policy_changed(applied, protected | policy):
        _refuse("Merged protected paths differ from the second parent", (protected | policy).intersection(applied))
    count, history = _imported(store, head, second, own, protected)
    store.isolate(head, second, history | {head, merge, base, target})
    require(not git("remerge diff", "show", "--format=", "--remerge-diff", *DIFF, merge, "--"),
            "Nonempty remerge diff; request fresh review.")
    actual = git("clean merge-tree", "merge-tree", "--write-tree", head, second)
    require(actual == (tree + "\n").encode("ascii"), "Merge tree differs from clean merge-tree; request fresh review.")
    patch_id = store.patch_id("incoming patch", base, second)
    require(store.patch_id("applied patch", head, merge) == patch_id,
            "Stable patch IDs differ; request fresh review.")
    return dict(reviewed=head, merge=merge, target=target, second_parent=second, merge_base=base,
                tree=tree, patch_id=patch_id, imported_commits=count)
