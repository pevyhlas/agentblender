"""Verify the history component of publisher carry, never approval or CI itself."""

import argparse
import json
import os
from pathlib import Path
import re
import subprocess
import sys
from tempfile import TemporaryDirectory
import time

if __name__ == "__main__":
    if sys.version_info < (3, 11):
        sys.exit("Install Python 3.11+ to check merge history.")
    sys.path.insert(0, str(Path(__file__).resolve().parent))

from multi_repo_github import safe_path
from record_signals import GIT_SECONDS, read_git
from review_check_map import require, unique_object
from review_merge_equivalence import CHANGE_ID, HISTORY_LIMIT, PROTECTED, compare_target, oid, prove


POLICY = ".prdkit/memory/review-merge.json"
CONFIG = ".prdkit/memory/config.md"
TRUST = (".product-kit", ".prdkit/.manifest", ".prdkit/scripts", POLICY,
         CONFIG, ".prdkit/memory/review-checks.json",
         ".prdkit/memory/review-onboarding.json", ".github/workflows/prdkit-review.yml")
POLICY_ROOTS = (".prdkit", ".github/workflows", ".agents", ".claude", ".opencode", ".codex", ".github/skills",
                "AGENTS.md", "CLAUDE.md")


def local_reader(root):
    env = dict(PATH=os.environ.get("PATH", os.defpath), LC_ALL="C", GIT_NO_REPLACE_OBJECTS="1",
               GIT_GRAFT_FILE=os.devnull, GIT_NO_LAZY_FETCH="1", GIT_ALLOW_PROTOCOL="",
               GIT_OPTIONAL_LOCKS="0", GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_NOSYSTEM="1")
    deadline = time.monotonic() + GIT_SECONDS

    def git(*args):
        return read_git(root, args, env=env, cap=65536, deadline=deadline)

    return git


def governance(git, commit):
    """Only trusted, committed policy can extend the built-in governance roots."""
    require(oid(commit), "Expected a full trusted policy commit ID.")

    def read(path):
        entry = git("ls-tree", "--full-tree", "-z", commit, "--", path)
        if not entry:
            return None
        match = re.fullmatch(rb"100(?:644|755) blob ([a-f0-9]{40})\t" + re.escape(path.encode()) + b"\0", entry)
        require(match, f"Expected a regular file at {path}.")
        return git("cat-file", "blob", match[1].decode("ascii"))

    return parse_governance(read)


def kit_source(raw):
    """Match install_config_value's adoption-source sections and normalized paths."""
    if raw is None:
        return ".product-kit"
    require(len(raw) <= 65536 and raw.endswith(b"\n") and b"\0" not in raw and b"\r" not in raw,
            f"Expected LF-terminated text up to 64 KiB at {CONFIG}.")
    active, paths = False, []
    for line in raw.split(b"\n"):
        if re.match(rb"^##\s*Configuration", line):
            active = True
        elif re.match(rb"^##\s", line):
            active = False
        elif active and (match := re.match(rb"^-?\s*adoption-source:\s*(.*)$", line)):
            paths.append(match[1].decode("ascii"))
    source = (paths[0] if paths else "") or ".product-kit"
    require(len(paths) <= 1 and re.fullmatch(r"[A-Za-z0-9_.-]+(?:/[A-Za-z0-9_.-]+)*", source)
            and safe_path(source), f"Invalid or duplicate adoption-source at {CONFIG}.")
    return source


def parse_governance(read):
    raw = read(POLICY)
    if raw is None:
        return PROTECTED, (), None
    require(len(raw) <= 65536, f"Expected at most 64 KiB at {POLICY}.")
    try:
        config = json.loads(raw.decode("utf-8"), object_pairs_hook=unique_object)
    except (ValueError, RecursionError):
        raise ValueError(f"Expected UTF-8 JSON with unique keys at {POLICY}.") from None
    require(isinstance(config, dict) and type(config.get("version")) is int and config["version"] in (1, 2),
            f"Expected version 1 or 2 at {POLICY}.")

    def paths(key):
        items = config.get(key, [])
        require(isinstance(items, list) and len(items) <= 128 and
                all(safe_path(p) and p.isprintable() and not set("*?[]").intersection(p) for p in items)
                and len(set(items)) == len(items), f"Expected up to 128 distinct literal {key} at {POLICY}.")
        return tuple(items)

    if config["version"] == 1:
        require(set(config) <= {"version", "protected_paths", "agent"}, f"Unknown version 1 key at {POLICY}.")
        trust, policy = PROTECTED + paths("protected_paths"), ()
    else:
        require(set(config) <= {"version", "trust_paths", "policy_paths", "agent"},
                f"Unknown version 2 key at {POLICY}.")
        trust = tuple(dict.fromkeys((*TRUST, kit_source(read(CONFIG)), *paths("trust_paths"))))
        extra = paths("policy_paths")
        require(set(trust).isdisjoint(extra), f"Duplicate trust and policy path at {POLICY}.")
        policy = tuple(p for p in dict.fromkeys(POLICY_ROOTS + extra) if p not in trust)
    agent = config.get("agent")
    if "agent" in config:
        require(isinstance(agent, dict) and agent.keys() == {"name", "email"} and
                all(isinstance(s, str) and s.isprintable() and s == s.strip() and
                    0 < len(s) <= 254 and not set("<>").intersection(s) for s in agent.values())
                and re.fullmatch(r"[^\s@]+@[^\s@]+", agent["email"]),
                f"Expected an explicit agent name and email at {POLICY}.")
    return trust, policy, agent


def governance_command(args):
    require(len(args) in (2, 4), "Expected governance ROOT POLICY [TARGET HEAD].")
    root, commit = args[:2]
    trust, policy, _ = governance(local_reader(root), commit)
    result = dict(policy_at=commit, trust_paths=trust, policy_paths=policy)
    if len(args) == 4:
        target, head = args[2:]
        result.update(compare_target(root, target, head, trust))
    print(json.dumps(result))


def check_carry(root, policy, target, reviewed, head):
    """Supplement the gate's endpoint and submission checks for a nonempty range."""
    require(all(map(oid, (reviewed, head, target, policy))), "Expected full commit IDs for publisher carry.")
    git = local_reader(root)
    trust, governed, _ = governance(git, policy)
    require(git("rev-parse", "--is-shallow-repository") == b"false\n", "Publisher carry needs complete history.")
    # A range that includes a merge never gets the ordinary linear exception,
    # even if a subsequent empty commit leaves both endpoint patches identical.
    history = git("rev-list", "--first-parent", "--parents", f"--max-count={HISTORY_LIMIT + 1}",
                  head, "^" + reviewed, "--").decode("ascii").splitlines()
    require(0 < len(history) <= HISTORY_LIMIT, "Publisher range empty or too long; request fresh review.")
    expected = head
    for row in history:
        child, *parents = row.split()
        require(child == expected and parents and all(map(oid, parents)), "Incomplete publisher history.")
        if len(parents) > 1:
            require(child == head and parents[0] == reviewed,
                    "Only one direct base merge can carry publisher review; request fresh review.")
            return prove(root, reviewed, head, target, trust, governed)
        expected = parents[0]
    require(expected == reviewed, "Reviewed commit is not the first-parent ancestor; request fresh review.")


def run_git(*args, env=None, timeout=30):
    """Operator commands run only from an operator-controlled checkout of origin."""
    try:
        return subprocess.check_output(["git", *args], env=env, stdin=subprocess.DEVNULL,
                                       stderr=subprocess.DEVNULL, timeout=timeout)
    except (subprocess.SubprocessError, OSError):
        raise ValueError(f"Git {args[0]} failed; check the trusted checkout and origin.") from None


def branch(name):
    require(name and name != "HEAD" and not name.startswith(("-", "refs/")) and name.isprintable()
            and len(name) <= 255, "Expected a short branch name.")
    ref = "refs/heads/" + name
    run_git("check-ref-format", ref)
    return ref


def tips(pr, base):
    """Read the default, PR and target together and require up-to-date local evidence."""
    source = run_git("remote", "get-url", "--all", "origin")
    require(source.count(b"\n") == 1 and source == run_git("remote", "get-url", "--push", "--all", "origin"),
            "Use one origin with the same fetch and push URL.")
    default_ref = run_git("symbolic-ref", "--no-recurse", "refs/remotes/origin/HEAD").decode().rstrip("\n")
    require(default_ref.startswith("refs/remotes/origin/"), "Set the trusted origin default branch.")
    default = default_ref.removeprefix("refs/remotes/origin/")
    target = default if base is None else base
    require(pr not in (default, target), "The PR branch must differ from the default and target branches.")
    refs = {branch(name): name for name in (default, target, pr)}
    rows = run_git("ls-remote", "--symref", "origin", "HEAD", *refs).decode().splitlines()
    require(f"ref: refs/heads/{default}\tHEAD" in rows, "Origin default branch changed; refresh its tracking ref.")
    result = {}
    for ref, name in refs.items():
        try:
            local = run_git("show-ref", "--hash", "--verify", "refs/remotes/origin/" + name).decode().strip()
        except ValueError:
            raise ValueError(f"Missing origin/{name}; fetch origin and recheck without changing the PR.") from None
        require(oid(local) and [r for r in rows if r.endswith("\t" + ref)] == [f"{local}\t{ref}"],
                f"Stale or missing origin/{name}; fetch origin and recheck without changing the PR.")
        result[name] = local
    return source, result[default], target, result[target], result[pr]


def build(change, pr, head, base, tip, agent):
    require(agent, f"Configure an agent name and email in trusted {POLICY}.")
    require(CHANGE_ID.fullmatch(change.encode()), "Expected a change ID such as 001-example.")
    try:
        tree = run_git("merge-tree", "--write-tree", head, tip).decode().strip()
    except ValueError:
        raise ValueError("Cannot merge cleanly; check for conflicts and missing objects before updating.") from None
    require(oid(tree), "Expected one clean merge tree.")
    subject = f"{change}: Merge {base} {tip[:8]} into {pr}"
    env = dict(os.environ, GIT_AUTHOR_NAME=agent["name"], GIT_COMMITTER_NAME=agent["name"],
               GIT_AUTHOR_EMAIL=agent["email"], GIT_COMMITTER_EMAIL=agent["email"])
    commit = run_git("commit-tree", tree, "-p", head, "-p", tip, "-m", subject, env=env).decode().strip()
    require(oid(commit), "Expected one merge commit.")
    actual = run_git("show", "-s", "--format=%an%n%ae%n%cn%n%ce%n%B", commit).decode()
    identity = f"{agent['name']}\n{agent['email']}\n"
    require(actual == identity * 2 + subject + "\n\n", "Git changed the configured identity or merge subject.")
    return commit


# A fast-forward alone can replace a different ancestor. Check Git's negotiated
# old value as well, before it sends its own compare-and-update to the server.
GUARD = """#!/bin/sh
set -eu
IFS= read -r line || exit 1
[ "$line" = "$PK_UPDATE" ] || exit 1
if IFS= read -r extra; then exit 1; fi
"""


def publish(pr, head, commit):
    # A push to a named remote can update its local tracking ref too.
    for name in ("pre-push", "reference-transaction"):
        hook = run_git("rev-parse", "--path-format=absolute", "--git-path", "hooks/" + name)
        require(not os.path.lexists(os.fsdecode(hook[:-1])),
                f"Existing {name} hook; use the project's normal guarded update procedure.")
    ref = branch(pr)
    with TemporaryDirectory(prefix="review-push-") as directory:
        guard = Path(directory) / "pre-push"
        guard.write_text(GUARD, encoding="ascii")
        guard.chmod(0o700)
        require(os.access(guard, os.X_OK), "Use executable private temporary storage for the expected-head check.")
        env = dict(os.environ, PK_UPDATE=f"{commit} {commit} {ref} {head}")
        try:
            reply = run_git("-c", f"core.hooksPath={directory}", "-c", "remote.origin.mirror=false", "push",
                            "--porcelain", "--no-follow-tags", "--recurse-submodules=no", "origin",
                            f"{commit}:{ref}", env=env, timeout=90)
        except ValueError:
            # The remote may have accepted the update despite a lost response.
            reply = b""
    try:
        observed = run_git("ls-remote", "--refs", "origin", ref)
    except ValueError:
        raise ValueError(f"Unknown push outcome; read {ref} on origin and compare with {commit} before any retry.") from None
    require(observed == f"{commit}\t{ref}\n".encode(),
            f"Cannot confirm {commit} at {ref}; inspect the remote tip and branch rules before any retry.")
    # Only the space flag denotes an ordinary fast-forward, not an already-current ref.
    require(any(row.startswith(f" \t{commit}:{ref}\t".encode()) for row in reply.splitlines()),
            f"Observed {commit} at {ref}, push attribution unknown; do not retry. Check the live PR.")


def operator(argv):
    parser = argparse.ArgumentParser(description="Check an existing base merge or explicitly request one.")
    commands = parser.add_subparsers(dest="action", required=True)
    check = commands.add_parser("merge-main-equivalence", help="Check the current remote PR merge without writing.")
    check.add_argument("reviewed")
    check.add_argument("merge")
    check.add_argument("--pr-branch", required=True)
    check.add_argument("--base")
    lead = commands.add_parser("lead-merge-main", help="Create and push one verified base merge.")
    lead.add_argument("change")
    lead.add_argument("pr_branch")
    lead.add_argument("reviewed")
    lead.add_argument("base", nargs="?")
    lead.add_argument("--reason", required=True, choices=["strict-base", "producer-input", "project-requirement"])
    args = parser.parse_args(argv)
    write = args.action == "lead-merge-main"
    require(oid(args.reviewed) and (write or oid(args.merge)), "Supply full lowercase commit IDs.")
    require(not any(k in os.environ for k in ("GIT_DIR", "GIT_WORK_TREE", "GIT_COMMON_DIR", "GIT_OBJECT_DIRECTORY",
                                             "GIT_ALTERNATE_OBJECT_DIRECTORIES", "GIT_NAMESPACE", "GIT_SHALLOW_FILE")),
            "Run from a trusted checkout without Git repository overrides.")
    os.environ.update(GIT_NO_REPLACE_OBJECTS="1", GIT_NO_LAZY_FETCH="1", GIT_GRAFT_FILE=os.devnull,
                      GIT_TERMINAL_PROMPT="0", GIT_OPTIONAL_LOCKS="0")
    root = os.fsdecode(run_git("rev-parse", "--show-toplevel")[:-1])
    initial = tips(args.pr_branch, args.base)
    _, policy, base, tip, remote = initial
    require(remote == (args.reviewed if write else args.merge),
            f"PR head changed to {remote}; read current review and check evidence before proceeding.")
    paths, governed, agent = governance(local_reader(root), policy)
    commit = build(args.change, args.pr_branch, remote, base, tip, agent) if write else args.merge
    evidence = prove(root, args.reviewed, commit, tip, paths, governed)
    require(tips(args.pr_branch, args.base) == initial, "Origin changed during proof; recheck current evidence.")
    if write:
        publish(args.pr_branch, remote, commit)
    print(f"PASS scope=merge-history target={tip} policy={policy} "
          f"reviewed={args.reviewed} merge={commit} second_parent={evidence['second_parent']} "
          f"imported_commits={evidence['imported_commits']} protected_roots={len(paths) + len(governed)}"
          + (f" reason={args.reason} pushed=true" if write else ""))


if __name__ == "__main__":
    try:
        if sys.argv[1:2] == ["governance"]:
            governance_command(sys.argv[2:])
        elif sys.argv[1:2] == ["validate"]:
            require(len(sys.argv) == 3, "Expected validate ROOT.")

            def proposed(name):
                path = Path(sys.argv[2]) / name
                require(path.is_file() and not path.is_symlink(), f"Expected a regular file at {name}.")
                with path.open("rb") as stream:
                    return stream.read(65537)

            parse_governance(proposed)
        elif sys.argv[1:2] == ["carry"]:
            require(len(sys.argv) == 7, "Expected carry ROOT POLICY TARGET REVIEWED HEAD.")
            check_carry(*sys.argv[2:])
            print("history-ok", sys.argv[5], sys.argv[6])
        else:
            operator(sys.argv[1:])
    except (ValueError, OSError) as exc:
        print(str(exc), file=sys.stderr)
        sys.exit(1)
