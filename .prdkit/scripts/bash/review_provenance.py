"""Worker independence for one change. Publishing identity and role checks are separate."""

from collections import defaultdict
from dataclasses import dataclass
from tempfile import TemporaryDirectory

from review_check_map import require, valid_name
from review_merge import governance, local_reader
from review_merge_equivalence import EMPTY_TREE, _Objects, oid, prove


@dataclass(frozen=True)
class Commit:
    sha: str
    subject: str
    merge: bool


def _metadata(git, sha, fmt):
    raw = git("show", "-s", "--no-show-signature", "--no-notes", "--encoding=UTF-8",
              "--format=format:" + fmt, sha, "--")
    return raw.decode("utf-8", "surrogateescape")


def _patch_ids(root, shas):
    """Use one bounded proof reader and one binary-inclusive diff per distinct commit."""
    patches = {}
    try:
        with TemporaryDirectory(prefix="review-patches-") as scratch:
            store = _Objects(root, scratch)
            for sha in dict.fromkeys(shas):
                raw = store.git("patch history", "log", "--first-parent", "-2", "--format=%H %T", sha, "--")
                fields = raw.decode("ascii").split()
                require(len(fields) in (2, 4) and fields[0] == sha and all(map(oid, fields)),
                        f"Expected a local commit for {sha[:8]}")
                tree = fields[1]
                before = fields[3] if len(fields) == 4 else EMPTY_TREE
                if before == tree:
                    store.git("empty patch tree", "cat-file", "-e", tree + "^{tree}")
                    patches[sha] = None
                else:
                    patches[sha] = store.patch_id(f"Patch {sha[:8]}", before, tree)
    except OSError as exc:
        raise ValueError("Cannot prepare the local patch inventory") from exc
    return patches


def maker_row(root, change, sha, worker, coauthors):
    """Build the ledger row plus a separate report-only patch_id."""
    require(oid(sha), "Expected a full maker commit ID")
    fmt = "%an%x00%ae%x00%(trailers:key=Co-authored-by,valueonly,unfold)"
    name, email, trailers = _metadata(local_reader(root), sha, fmt).split("\0")
    require(valid_name(name) and valid_name(email), f"Invalid author identity for {sha[:8]}")
    require(isinstance(coauthors, dict) and all(map(valid_name, coauthors))
            and all(map(_valid_worker, coauthors.values())) and coauthors.keys() == set(trailers.split("\n")[:-1]),
            f"Match the exact Co-authored-by trailers for {sha[:8]} to trusted workers")
    return dict(kind="maker", change=change, sha=sha, worker=worker, name=name, email=email,
                coauthors=dict(coauthors), patch_id=_patch_ids(root, [sha])[sha])


def check_overlap(root, commits, own):
    """Compare every PR-side commit with the worker's complete local commit inventory."""
    require(isinstance(commits, (list, tuple)) and commits
            and all(isinstance(c, Commit) and oid(c.sha) for c in commits)
            and isinstance(own, (list, tuple)) and all(map(oid, own)),
            "Expected PR commits and full worker commit IDs")
    review = [c.sha for c in commits]
    shared = set(review).intersection(own)
    if shared:
        raise ValueError(f"Worker commit overlap: {min(shared)[:8]}")
    patches = _patch_ids(root, [*review, *own])
    by_patch = {patches[sha]: sha for sha in own if patches[sha] is not None}
    for sha in review:
        match = by_patch.get(patches[sha])
        if match:
            raise ValueError(f"Worker patch overlap: {match[:8]} matches PR commit {sha[:8]}")


def _inspect_pr_commit(git, sha, rows, problems):
    fmt = "%an%x00%ae%x00%s%x00%(trailers:key=Co-authored-by,valueonly,unfold)"
    name, email, subject, trailers = _metadata(git, sha, fmt).split("\0")
    for row in rows:
        if (row["name"], row["email"]) != (name, email):
            problems.append(f"Author name or email mismatch for PR commit {sha[:8]}")
    for value in trailers.split("\n")[:-1]:
        if not rows or any(value not in row.get("coauthors", ()) for row in rows):
            problems.append(f"Unaccounted Co-authored-by trailer at {sha[:8]}: {ascii(value)[:256]}")
    return subject


def _base_merges(root, git, candidates, target, policy, makers, problems):
    protected, governed, _ = governance(git, policy)
    proven = {}
    imported = set()
    for merge, first in candidates:
        try:
            proof = prove(root, first, merge, target, protected, governed)
        except ValueError:
            continue  # No confirmation evidence; require full review.
        proven[merge] = proof
        # Exactly the second-parent history not already reachable from the first.
        ids = git("rev-list", proof["second_parent"], "^" + first, "--").decode("ascii").splitlines()
        if len(ids) != proof["imported_commits"]:
            raise ValueError("Incomplete imported history")
        imported.update(ids)
    for sha in sorted(imported.intersection(makers)):
        email = _metadata(git, sha, "%ae")
        if any(row["email"] != email for row in makers[sha]):
            problems.append(f"Author email mismatch for imported commit {sha[:8]}")
    return proven


def inventory(root, base, head, target, policy, makers):
    """Read verified base..head and check trusted maker rows against Git.

    Always run check_provenance on the returned commits and all change-wide
    worker rows, even when problems block dispatch. Trusted coauthor strings
    account for trailers only; supply their workers via independent exclusions.
    """
    if not all(map(oid, (base, head, target, policy))):
        return [], {}, ["Expected full commit IDs for the review inventory"]
    git = local_reader(root)
    try:
        if git("rev-parse", "--is-shallow-repository") != b"false\n":
            return [], {}, ["Review inventory requires complete local history"]
        history = git("rev-list", "--reverse", "--topo-order", "--parents", head, "^" + base, "--")
    except ValueError:
        return [], {}, ["Cannot read the complete PR commit inventory"]

    by_sha = defaultdict(list)
    for row in makers:
        by_sha[row["sha"]].append(row)
    commits, candidates, problems = [], [], []
    for line in history.decode("ascii").splitlines():
        sha, *parents = line.split()
        try:
            subject = _inspect_pr_commit(git, sha, by_sha.get(sha, ()), problems)
        except ValueError:
            problems.append(f"Cannot read author, subject and trailers for PR commit {sha[:8]}")
            subject = "(unavailable)"
        commits.append(Commit(sha, subject, len(parents) > 1))
        if len(parents) == 2:
            candidates.append((sha, parents[0]))
    proven = {}
    if candidates:
        try:
            proven = _base_merges(root, git, candidates, target, policy, by_sha, problems)
        except ValueError:
            problems.append("Cannot verify merge policy or imported commit attribution")
    return commits, proven, problems


@dataclass(frozen=True)
class Decision:
    excluded: frozenset[str]
    diagnostics: tuple[str, ...]
    refusals: tuple[str, ...]

    @property
    def eligible(self):
        return not self.refusals


def _valid_worker(value):
    return isinstance(value, str) and bool(value) and value.isprintable() and value == value.strip()


def _index_makers(makers, diagnostics, refusals):
    by_commit = defaultdict(set)
    excluded = set()
    for sha, worker in makers:
        if not _valid_worker(worker):
            refusals.append(f"Invalid maker identity for {sha[:8]}")
            by_commit[sha].add(None)
            continue
        if worker in by_commit[sha]:
            refusals.append(f"Duplicate maker row for {sha[:8]}")
        by_commit[sha].add(worker)
        excluded.add(worker)
        diagnostics.append(f"EXCLUDED: {worker} (maker {sha[:8]})")
    if len(excluded) > 1:
        diagnostics.append("Multiple makers: " + ", ".join(sorted(excluded)))
    return by_commit, excluded


def _check_commits(commits, by_commit, diagnostics, refusals):
    if not commits:
        refusals.append("Missing PR-side commit inventory")
    for commit in commits:
        workers = by_commit.pop(commit.sha, set())
        if len(workers) == 1 and None not in workers:
            continue
        short = commit.sha[:8]
        subject = repr(commit.subject)[1:-1]
        diagnostics.append(f"UNATTRIBUTED: {short} {subject}")
        reason = "Ambiguous" if len(workers) > 1 else "Missing"
        kind = "merge commit" if commit.merge else "commit"
        refusals.append(f"{reason} maker for {kind} {short}")
    for sha, workers in by_commit.items():
        if len(workers) > 1:
            refusals.append(f"Ambiguous maker for earlier commit {sha[:8]}")


def _declared_exclusions(exclusions, diagnostics, refusals):
    excluded = set()
    if not exclusions:
        diagnostics.append("WARNING: No reviewer exclusions declared")
    for worker, kind in exclusions:
        if not _valid_worker(worker):
            refusals.append("Invalid excluded worker identity")
            continue
        excluded.add(worker)
        if kind not in ("patch-only", "read-only-prep", "input-author"):
            refusals.append(f"Unknown exclusion kind for {worker}")
            kind = "unknown"
        diagnostics.append(f"EXCLUDED: {worker} ({kind})")
    return excluded


def check_provenance(commits, makers, exclusions, reviewer, *others):
    """Check a resolved reviewer worker against trusted, change-wide evidence.

    Supply the verified PR-side Commit sequence (including merges), (full SHA,
    worker) maker rows including earlier revisions, and all append-only (worker,
    kind) exclusions. Worker IDs must be canonical, never publishing App IDs.
    """
    diagnostics, refusals = [], []
    by_commit, excluded = _index_makers(makers, diagnostics, refusals)
    _check_commits(tuple(commits), by_commit, diagnostics, refusals)
    excluded.update(_declared_exclusions(tuple(exclusions), diagnostics, refusals))

    for identity in (reviewer, *others):
        if not _valid_worker(identity):
            refusals.append("Missing or invalid reviewer worker identity")
        elif identity in excluded:
            refusals.append(f"Reviewer {identity} is excluded")
    return Decision(frozenset(excluded), tuple(diagnostics), tuple(refusals))
