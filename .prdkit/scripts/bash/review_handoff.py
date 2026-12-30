"""Verify worker inputs or seal a returned report for an exact-head poster."""

import argparse
import os
from pathlib import Path
import subprocess
import sys
import tempfile

if __name__ == "__main__":
    if sys.version_info < (3, 11):
        sys.exit("Review handoff requires Python 3.11 or newer.")
    sys.path.insert(0, str(Path(__file__).resolve().parent))

from review_merge_equivalence import CHANGE_ID, oid
from review_check_map import positive_id, require, valid_name
from review_dispatch import (SCRIPTS, Once, canonical, confirm, decode, fresh, obligations, package_digest,
                             parse_inputs, read_inputs, seal, sha256, snapshot, visible, worker)
from review_merge import local_reader, run_git
from review_provenance import check_overlap, inventory, maker_row


def maker_brief(source, destination):
    """A coordinator's scoped instruction for work on an existing PR, never a write grant."""
    root = Path.cwd()
    require((root / ".git").exists() and not source.resolve().is_relative_to(root)
            and not destination.resolve().is_relative_to(root) and source.is_file()
            and not source.is_symlink() and source.stat().st_size <= 65536,
            "Use a private maker assignment and output outside the trusted checkout.")
    raw = source.read_bytes()
    plan = decode(raw)
    fields = {"change", "worker", "repo", "number", "pr_id", "head", "target", "policy",
              "kind", "task", "runner", "valid_until"}
    require(isinstance(plan, dict) and plan.keys() == fields and worker(plan["worker"])
            and positive_id(plan["number"]) and all(valid_name(plan[k]) for k in fields - {"number"})
            and CHANGE_ID.fullmatch(plan["change"].encode()) and plan["kind"] in ("implementation", "base-update"),
            "Expected one implementation or base-update assignment with a worker, runner, task and pinned PR.")
    fresh({"maker": plan})
    live = snapshot(plan["repo"], plan["number"])
    require(all(live[k] == plan[k] for k in ("repo", "number", "pr_id", "head", "target", "policy")),
            "PR binding changed. Reassess the task at the current tips.")
    policy, _, rigor = obligations(plan["change"], live, {})
    instruction = "Implement only the assigned task. Return verification evidence and a maker row for each commit."
    if plan["kind"] == "base-update":
        base = local_reader(root)("merge-base", "--all", live["head"], live["target"]).decode().strip()
        require(oid(base) and base not in (live["head"], live["target"]), "A base update requires diverged tips.")
        instruction = ("Confirm the named blocker still requires an update. Preserve an eligible head. "
                       "Only the authorized lead may use review_merge.py lead-merge-main. Verify the resulting "
                       "merge with merge-main-equivalence and record its maker. Never carry CI to a new SHA.")
    lines = [f"Maker task: {canonical(plan)}", f"PR branch: {live['branch']}  Target: {live['base_ref']}",
             f"Read specs/changes/{plan['change']}.md at {live['head']} and its binding obligations.",
             f"Effective tier: {policy['effective_tier']}; rigor: {rigor}.", instruction,
             "This brief grants no write or review authority. Do not review this change."]

    def recheck():
        confirm(live)
        require(source.read_bytes() == raw, "Maker assignment changed.")
        fresh({"maker": plan})

    digests = seal(destination, {"maker.txt": ("\n".join(lines) + "\n").encode()}, recheck)
    return dict(head=live["head"], brief=str(destination / "maker.txt"), sha256=digests["maker.txt"])


def verify(brief, expected, identity, directory):
    """Only the independently retained digest can authenticate the binding."""
    data = brief.read_bytes()
    require(sha256(data) == expected and not brief.is_symlink() and not brief.stat().st_mode & 0o222,
            "The brief changed or is writable. Request the original sealed brief.")
    require(brief.with_suffix(".txt.sha256").read_bytes() == f"{expected}  {brief.name}\n".encode(),
            "Brief sidecar mismatch; verify the original dispatch.")
    binding = decode(data.splitlines()[-1].removeprefix(b"Binding: "))
    require(brief.name == binding["lens"] + ".txt" and identity == binding["assignment"]["worker"],
            "Use the assigned worker and lens.")
    require(not directory.resolve().is_relative_to(Path.cwd()), "Use protected inputs outside the checkout.")
    require(package_digest(brief.parent.parent) == binding["package"], "Review package changed; request a fresh copy.")
    confirm(binding["live"])
    inputs = read_inputs(directory, binding["change"])
    require(list(map(sha256, inputs)) == binding["inputs"],
            "Worker records or assignments changed; reassess independence.")
    fresh({binding["lens"]: binding["assignment"]})
    return binding, inputs


def independent(binding, inputs, own):
    """Recheck previous work even for reviewers receiving artifacts without a shell."""
    live, base = binding["live"], binding["base"]
    require(isinstance(own, dict) and own.keys() == {"worker", "commits"}
            and own["worker"] == binding["assignment"]["worker"] and isinstance(own["commits"], list)
            and all(map(oid, own["commits"])), "Supply the assigned worker's verified commit inventory.")
    _, makers, _ = parse_inputs(inputs, binding["change"], live)
    commits, _, problems = inventory(Path.cwd(), base, live["head"], live["target"], live["policy"], makers)
    require(commits and not problems, "Cannot verify the PR commit inventory.")
    check_overlap(Path.cwd(), commits, own["commits"])


def setup(binding, inputs, own, destination):
    live, base = binding["live"], binding["base"]
    head = live["head"]
    run_git("fetch", "--no-tags", "--no-recurse-submodules", "--refmap=", "origin", head, timeout=90)
    git = local_reader(Path.cwd())
    require(git("rev-parse", "--verify", "FETCH_HEAD") == f"{head}\n".encode()
            and git("merge-base", "--all", head, live["target"]) == f"{base}\n".encode(),
            "Fetched head or merge base changed; refresh the dispatch.")
    independent(binding, inputs, own)
    require(not os.path.lexists(destination) and not destination.resolve().is_relative_to(Path.cwd()),
            "Choose a new private worktree directory outside the trusted checkout.")
    run_git("worktree", "add", "--detach", "--", str(destination.absolute()), head, timeout=90)
    entries = run_git("-C", str(destination), "ls-files", "-t", "-z")
    require(entries.endswith(b"\0") and all(row.startswith(b"H ") for row in entries[:-1].split(b"\0")),
            "Incomplete or sparse review worktree; discard it and use a full checkout.")
    require(run_git("-C", str(destination), "rev-parse", "HEAD") == f"{head}\n".encode()
            and not run_git("-C", str(destination), "status", "--porcelain", "--untracked-files=all"),
            "Unexpected worktree content; discard the private worktree.")
    # Permission bits protect against accidental edits. Enforce the worker's
    # access boundary separately, including the shared Git directory.
    for path in [*destination.rglob("*"), destination]:
        if not path.is_symlink():
            path.chmod(path.stat().st_mode & 0o555)
    return dict(directory=str(destination), head=head)


def deliver(binding, report, scaffold, destination, recheck):
    live, lens = binding["live"], binding["lens"]
    rigor = binding["rigor"]
    require(rigor in ("light", "full"), "Resolve trusted constitution rigor before delivering a report.")
    require(report.is_file() and not report.is_symlink() and report.stat().st_size <= 1024 * 1024,
            "Expected a regular report up to 1 MiB.")
    body = report.read_bytes()
    body.decode("utf-8")
    original = scaffold.read_bytes()
    header = original.split(b"\n")
    reviewer = binding["assignment"].get("reviewer", binding["assignment"]["worker"])
    require(header[2:6] == [f"Reviewer: {reviewer}".encode(), f"Base: {binding['base']}".encode(),
                             f"Head: {live['head']}".encode(), f"Since: {binding['since'] or 'initial'}".encode()]
            and header[7:8] == [f"Model: {binding['assignment']['runner']}".encode()]
            and body.split(b"\n", 10)[9:10] == [f"Lens: {lens}".encode()],
            "Expected the original scaffold for this range, assigned model and Lens on line 10.")
    with tempfile.TemporaryDirectory() as work:
        temp = Path(work)
        (temp / "original").write_bytes(original)
        (temp / "report").write_bytes(body)
        result = subprocess.run(["bash", SCRIPTS / "review-report.sh", "lint", "--strict", "--rigor", rigor,
                                 "--scaffold", temp / "original", temp / "report"],
                                capture_output=True, stdin=subprocess.DEVNULL, timeout=30)
        require(result.returncode == 0, "Review report lint failed: " +
                visible((result.stdout + result.stderr)[:600].decode("utf-8", "replace")))
    digest = seal(destination, {"report.md": body}, recheck)["report.md"]
    return dict(repo=live["repo"], number=live["number"], pr_id=live["pr_id"], commit_id=live["head"],
                lens=lens, publisher=binding["assignment"]["publisher"], report=str(destination / "report.md"),
                sha256=digest)


def main(argv):
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    commands = parser.add_subparsers(dest="action", required=True)
    brief = commands.add_parser("maker-brief", help="Prepare a scoped maker task for an existing PR.")
    brief.add_argument("assignment", type=Path)
    brief.add_argument("--out", type=Path, required=True, action=Once)
    maker = commands.add_parser("maker-row", help="Read one verified maker report as JSON and emit a worker record.")
    maker.add_argument("report", type=Path)
    prepare = commands.add_parser("review-setup")
    send = commands.add_parser("review-deliver")
    send.add_argument("report", type=Path)
    send.add_argument("--scaffold", type=Path, required=True, action=Once)
    for sub in (prepare, send):
        sub.add_argument("brief", type=Path)
        sub.add_argument("--own", required=True, type=Path, action=Once)
        sub.add_argument("--sha256", required=True, action=Once)
        sub.add_argument("--worker", required=True, action=Once)
        sub.add_argument("--inputs", type=Path, required=True, action=Once)
        sub.add_argument("--out", type=Path, required=True, action=Once)
    args = parser.parse_args(argv)
    if args.action == "maker-brief":
        return maker_brief(args.assignment, args.out)
    if args.action == "maker-row":
        row = decode(args.report.read_bytes())
        require(isinstance(row, dict) and set(row) <= {"change", "worker", "sha", "coauthors"}
                and worker(row.get("worker")) and oid(row.get("sha")) and isinstance(row.get("change"), str)
                and CHANGE_ID.fullmatch(row["change"].encode()) and isinstance(row.get("coauthors", {}), dict)
                and all(map(worker, row.get("coauthors", {}).values())), "Invalid maker report.")
        return maker_row(Path.cwd(), row["change"], row["sha"], row["worker"], row.get("coauthors", {}))
    binding, inputs = verify(args.brief, args.sha256, args.worker, args.inputs)
    require(args.own.is_file() and not args.own.is_symlink() and args.own.stat().st_size <= 1024 * 1024
            and not args.own.resolve().is_relative_to(Path.cwd()), "Use a private worker history outside the checkout.")
    raw = args.own.read_bytes()
    own = decode(raw)

    def recheck():
        verify(args.brief, args.sha256, args.worker, args.inputs)
        require(args.own.read_bytes() == raw, "Worker history changed; reassess independence.")

    if args.action == "review-setup":
        result = setup(binding, inputs, own, args.out)
        recheck()
        return result
    independent(binding, inputs, own)
    return deliver(binding, args.report, args.scaffold, args.out, recheck)


if __name__ == "__main__":
    os.environ.update(GIT_NO_REPLACE_OBJECTS="1", GIT_NO_LAZY_FETCH="1", GIT_GRAFT_FILE=os.devnull,
                      GIT_TERMINAL_PROMPT="0", GIT_OPTIONAL_LOCKS="0")
    try:
        print(canonical(main(sys.argv[1:])))
    except (OSError, ValueError, RecursionError, subprocess.SubprocessError) as exc:
        sys.exit(f"Review handoff refused: {visible(str(exc))}")
