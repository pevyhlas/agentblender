"""Replay native producer evidence for a bound PR head or merge group."""

from datetime import datetime
import json
import os
from pathlib import Path
import re
import sys
import time


if __name__ == "__main__":
    # The group helper sits beside the pinned launcher; the other dependencies
    # are enumerated and extracted from protected policy.
    sys.path.insert(0, str(Path(__file__).resolve().parent))
    sys.path.insert(0, str(Path(sys.argv[1]) / "trusted"))

from review_check_map import names_for_path, positive_id, require, unique_object
from review_onboarding import conditional_checks, onboarding_declaration
from review_path_policy import invalid_constant


OID = re.compile(r"[a-f0-9]{40}")
GITHUB_TIMESTAMP = re.compile(r"[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z")
REGULAR = {"100644", "100755"}
HISTORY_LIMIT = 256
UPDATE = "A declared producer path changed on the target; update the branch and re-run."


def sources(row):
    return (row["workflow"], *row.get("paths", ()))


def all_sources(policy):
    return sorted({path for row in policy["producers"].values() for path in sources(row)})


def needed_checks(policy, subject, evidence):
    from review_checks import ACTIONS_APP

    paths = evidence["changed_paths"]
    declared = policy["producers"]
    conditional = {name for path in paths for name in names_for_path(policy["paths"], path)}
    app_bound = {name for name, app in (policy["apps"] | policy["required_checks"]).items()
                 if app == ACTIONS_APP}
    required = (conditional | policy["required_checks"].keys()) & (declared.keys() | app_bound)
    required |= {name for name, row in declared.items() if set(sources(row)) & paths}
    coverage = evidence.get("coverage")
    if coverage is not None:
        # Only a trusted collector may supply this observation. The stock launcher
        # never reads adapter output from Git, artifacts, check outputs or the candidate.
        require(policy.get("coverage_adapter") is not None
                and coverage["adapter"] == policy["coverage_adapter"]
                and coverage["subject"] == subject and isinstance(coverage["checks"], list)
                and set(coverage["checks"]) <= declared.keys(), "Unverified input coverage adapter.")
        # An adapter can add input-dependent checks. It cannot waive an old-policy
        # required check, a path-map obligation or a producer edited by the candidate.
        required.update(coverage["checks"])
    return sorted(required)


def require_pr_run_creation(pr_created_at, run_created_at):
    """Reject runs older than the PR, even if GitHub now lists that PR on the run."""
    timestamps = (pr_created_at, run_created_at)
    invalid = "Missing or invalid PR or workflow run created_at."
    require(all(isinstance(value, str) and GITHUB_TIMESTAMP.fullmatch(value) for value in timestamps), invalid)
    try:
        opened, created = map(datetime.fromisoformat, timestamps)
    except ValueError as exc:
        raise ValueError(invalid) from exc
    require(created >= opened, "The workflow run was created before this PR opened.")


def verify_check(subject, name, producer, app, host):
    from review_checks import ACTIONS_APP

    head, repo = subject["head"], subject["repo"]
    matches = [(suite, check) for suite, publisher, check in host["checks"]
               if publisher == app and check["name"] == name]
    require(app == ACTIONS_APP and matches, f"Missing required Actions check: {name}.")
    suites = {suite for suite, _ in matches}
    require(len(suites) == 1, f"Ambiguous check suites for {name}.")
    run_id, latest, attempt, jobs, last = host["runs"][next(iter(suites))]
    number = attempt["run_attempt"]
    event = "pull_request" if subject["kind"] == "head" else "merge_group"
    workflow_id = attempt["workflow_id"]
    require(positive_id(number) and positive_id(workflow_id)
            and all(record["id"] == run_id and record["head_sha"] == head
                    and record["repository"]["id"] == subject["repo_id"]
                    and record["repository"]["full_name"].lower() == repo.lower()
                    and record["event"] == event and record["head_branch"] == subject["head_branch"]
                    and record["check_suite_node_id"] in suites and record["run_attempt"] == number
                    and record["path"] == producer["workflow"] and record["workflow_id"] == workflow_id
                    for record in (latest, attempt, last))
            and attempt["status"] == "completed", f"Unproven workflow source or attempt for {name}.")
    if event == "pull_request":
        member = subject["members"][0]
        associations = attempt.get("pull_requests")
        require(associations is not None and associations != [],
                f"GitHub did not report a PR association for {name}; this can occur on forks.")
        require(isinstance(associations, list) and len(associations) == 1,
                f"GitHub reported an ambiguous PR association for {name}.")
        association = associations[0]
        # GitHub's nested association head/base SHAs are mutable. The attempt's
        # recorded head above is the only revision used from the run record.
        require(association["number"] == member["pr"]
                and (attempt.get("head_repository") or {}).get("id") == member["head_repo"]
                and association["head"]["repo"]["id"] == member["head_repo"]
                and association["head"]["ref"] == subject["head_branch"]
                and association["base"]["repo"]["id"] == subject["repo_id"]
                and f"refs/heads/{association['base']['ref']}" == subject["target_ref"],
                f"The recorded attempt for {name} is not associated with this PR.")
        created_at = latest.get("created_at")
        require(created_at == last.get("created_at"), f"Workflow run creation time changed for {name}.")
        require_pr_run_creation(member.get("created_at"), created_at)

    require(all(check["databaseId"] in jobs for _, check in matches),
            f"Cannot match the check run to an Actions job for {name}.")
    current = [check for _, check in matches if jobs[check["databaseId"]]["run_attempt"] == number]
    require(len(current) == 1, f"Missing or ambiguous current check run for {name}.")
    check = current[0]
    job = jobs[check["databaseId"]]
    same_job = [peer["id"] for peer in jobs.values()
                if peer["run_attempt"] == number and peer["name"] == producer["job"]]
    require(same_job == [job["id"]] and job["head_sha"] == head and job["run_id"] == run_id
            and job["status"] == "completed" and job["conclusion"] == "success"
            and check["status"] == "COMPLETED" and check["conclusion"] == "SUCCESS",
            f"Missing, substituted or unsuccessful required job for {name}.")
    return dict(name=name, app=app, workflow=producer["workflow"], workflow_id=workflow_id,
                job=job["id"], job_name=job["name"],
                suite=next(iter(suites)), run=run_id, attempt=number, event=event, check=check["databaseId"])


def evaluate(policy, subject, evidence):
    """Return the landing gate's producer verdict after native old-policy approval."""
    try:
        require(all(member["reviewed"] is True for member in subject["members"]),
                "Missing protected policy or old-policy approval evidence.")
    except (ValueError, KeyError, TypeError):
        return dict(version=1, result="hold", reason="Missing protected policy or old-policy approval evidence.")
    return bind_producers(policy, subject, evidence)


def bind_producers(policy, subject, evidence):
    """Replay Git and host producer provenance for a bound subject, without judging approvals."""
    try:
        kind, head, target = (subject[key] for key in ("kind", "head", "target"))
        members, trees = subject["members"], evidence["trees"]
        require(evidence["version"] == 1 and members
                and policy["github"]["repository_id"] == subject["repo_id"]
                and policy["github"]["target"] == subject["target_ref"], "Missing protected policy evidence.")
        paths = all_sources(policy)
        if kind == "head":
            require(len(members) == 1 and members[0]["head"] == head and OID.fullmatch(evidence["base"]),
                     "Cannot bind the recorded head to this PR and a unique target merge base.")
            base = trees[evidence["base"]]
            require(trees[target] == base and all(trees[commit] == base for commit in evidence["history"]),
                     UPDATE)
            if evidence["rename_overlap"] is not None:
                path, other = evidence["rename_overlap"]
                raise ValueError(f"A Git rename may affect {path} via changes to {other!r}.")
            expected = trees[head]
        else:
            from merge_queue import protected_path

            require(kind == "group" and members[-1]["step"] == head, "Unbound merge group.")
            deltas = evidence["deltas"]
            require(len(deltas) == len(members) and all(own and own == applied for own, applied in deltas),
                    "A reviewed delta differs from the delta applied to the merge group.")
            if len(members) > 1:
                governs = bool(set(paths) & evidence["changed_paths"]) or any(
                    protected_path(path, modes, member["change"])
                    for member, (own, _) in zip(members, deltas) for path, modes in own.items())
                require(not governs, "Land a producer or policy edit in its own merge group.")
            expected = dict(trees[target])
            for member in members:
                before, after = trees[member["start"]], trees[member["head"]]
                for path in paths:
                    if before[path] != after[path]:
                        require(expected[path] == before[path], "A group producer has an unreviewed preimage.")
                        expected[path] = after[path]
                require(trees[member["step"]] == expected, "The group producer differs from the reviewed delta.")

        checks = []
        for name in needed_checks(policy, subject, evidence):
            require(name in policy["producers"], f"Missing producer declaration for required Actions check {name}.")
            producer = policy["producers"][name]
            require(kind in producer["subjects"], f"Missing {kind} producer for required check {name}.")
            require(all(expected[path] and expected[path][0] in REGULAR for path in sources(producer)),
                     f"Missing or nonregular producer source for {name}.")
            host = evidence["host"]
            require("error" not in host, host.get("error"))
            check = verify_check(subject, name, producer, policy["apps"][name], host)
            checks.append(dict(check, sources={path: expected[path] for path in sources(producer)}))
        return dict(version=1, result="pass", subject=head, policy=subject["policy"], target=target, checks=checks)
    except ValueError as exc:
        return dict(version=1, result="hold", reason=str(exc))
    except (KeyError, TypeError, AttributeError):
        return dict(version=1, result="hold", reason="Incomplete producer binding evidence.")


class Collector:
    def __init__(self, objects, repo, *, pinned_api=False):
        from multi_repo_github import local_env

        self.git_env = dict(local_env(), GIT_NO_REPLACE_OBJECTS="1", GIT_NO_LAZY_FETCH="1",
                            GIT_ALLOW_PROTOCOL="", GIT_GRAFT_FILE=os.devnull)
        self.git_env.pop("GIT_SHALLOW_FILE", None)
        self.pinned_api = pinned_api
        self.objects, self.repo = objects, repo
        self.deadline = time.monotonic() + 150
        self.requests = 0

    def read_command(self, command, env=None):
        from multi_repo_github import Unavailable, bounded

        remaining = self.deadline - time.monotonic()
        require(remaining > 0, "Producer proof deadline exceeded.")
        try:
            return bounded(command, env=env, deadline=min(15, remaining))
        except Unavailable as exc:
            raise ValueError(str(exc)) from exc

    def git(self, *args):
        return self.read_command(("git", "-C", self.objects, *args), self.git_env)

    def api(self, *args):
        self.requests += 1
        require(self.requests <= 80, "Producer proof GitHub call limit exceeded.")
        command = ("gh", "api", "--hostname", "github.com")
        if self.pinned_api and args[0] == "graphql":
            from tempfile import NamedTemporaryFile

            # gh only groups GraphQL variables automatically for the relative
            # "graphql" endpoint. Supply the same query to an absolute URL.
            fields = dict(field.split("=", 1) for field in args[2::2])
            query = fields.pop("query")
            with NamedTemporaryFile() as body:
                body.write(json.dumps(dict(query=query, variables=fields)).encode("ascii"))
                body.flush()
                raw = self.read_command((*command, "https://api.github.com/graphql", "--method", "POST",
                                         "--input", body.name))
        else:
            if self.pinned_api:
                args = (*args[:-1], f"https://api.github.com/{args[-1]}")
            raw = self.read_command((*command, *args))
        try:
            return json.loads(raw, object_pairs_hook=unique_object, parse_constant=invalid_constant)
        except (ValueError, RecursionError) as exc:
            raise ValueError("Malformed GitHub producer response.") from exc

    def tree(self, commit, paths):
        require(isinstance(commit, str) and OID.fullmatch(commit), "Invalid producer proof commit.")
        entries = dict.fromkeys(paths)
        if paths:
            raw = self.git("--literal-pathspecs", "ls-tree", "-z", "--full-tree", commit, "--", *paths)
            for record in raw.split(b"\0")[:-1]:
                meta, path = record.decode("utf-8").split("\t", 1)
                mode, _, blob = meta.split(" ")
                require(path in entries and OID.fullmatch(blob), "Invalid producer tree entry.")
                entries[path] = (mode, blob)
        return entries

    def blob(self, commit, path):
        entry = self.tree(commit, [path])[path]
        if entry is None:
            return None
        mode, blob = entry
        require(mode in REGULAR, "Expected a regular protected policy blob.")
        return self.git("cat-file", "blob", blob)

    def policy(self, declaration, required, commit, branch):
        from review_onboarding_github import project_protection

        conditional = conditional_checks(self, commit, required)
        apps = conditional["checks"] if conditional else None
        policy = project_protection(declaration, self.repo.lower(), branch, apps)
        return dict(policy, required_checks=required, paths=conditional["paths"], apps=apps)

    def merge_base(self, head, target):
        try:
            bases = self.git("merge-base", "--all", head, target).decode("ascii").splitlines()
        except ValueError as exc:
            raise ValueError("Cannot compute a unique target merge base.") from exc
        require(len(bases) == 1 and OID.fullmatch(bases[0]), "Cannot compute a unique target merge base.")
        return bases[0]

    def history(self, head, target):
        base = self.merge_base(head, target)
        rows = self.git("rev-list", "--topo-order", "--parents", f"--max-count={HISTORY_LIMIT + 1}",
                         target, f"^{base}").decode("ascii").splitlines()
        require(len(rows) <= HISTORY_LIMIT, f"Producer target history exceeds the {HISTORY_LIMIT}-commit proof limit.")
        # A previous target tip may have diverged before B. Resolve its actual
        # merge base instead of assuming B applies to that tip. Ancestors of B
        # themselves were already in H and would merge trivially.
        bases = {base: base}
        for row in reversed(rows):
            tip, *parents = row.split()
            bases[tip] = base if any(bases.get(parent) == base for parent in parents) else self.merge_base(head, tip)
        return base, bases

    def diff(self, start, end, *options):
        require(all(isinstance(commit, str) and OID.fullmatch(commit) for commit in (start, end)),
                 "Invalid producer delta range.")
        return self.git("diff-tree", "-r", "--no-commit-id", *options, "--no-abbrev", "--no-renames",
                         "--no-ext-diff", "--no-textconv", "--ignore-submodules=none", "-z", start, end, "--")

    def changed(self, start, end, statuses=""):
        filters = [f"--diff-filter={statuses}"] if statuses else []
        raw = self.diff(start, end, "--name-only", *filters)
        return {os.fsdecode(path) for path in raw.split(b"\0")[:-1]}

    def rename_overlap(self, head, base, bases, trees):
        # Called after all possible base and target source entries agree. An
        # existing regular file on both sides cannot be a rename destination or
        # be moved by a directory rename. Only newly added/retyped sources need
        # the additional proof.
        added = [path for path, entry in trees[head].items() if entry and entry[0] in REGULAR
                 and (not trees[base][path] or trees[base][path][0] not in REGULAR)]
        if not added:
            return None

        removed = {}
        for tip, start in bases.items():
            if tip == start:
                continue
            if start not in removed:
                removed[start] = self.changed(start, head, "DT")
            target_changes = self.changed(start, tip)
            # A rename on H could bring a target edit from its old path into
            # any of the new sources. Do not rely on a similarity threshold.
            if overlap := removed[start] & target_changes:
                return added[0], min(overlap)
            arrivals = None
            for path in added:
                directory, _, _ = path.rpartition("/")
                while directory:
                    # A directory rename on the target could relocate the new
                    # source. Git does not infer a rename of a directory that
                    # still exists on the target, or relocate another file onto
                    # an occupied path in a clean merge.
                    if any(changed.startswith(directory + "/") for changed in target_changes):
                        entry = self.tree(tip, [directory])[directory]
                        if not entry or entry[0] != "040000":
                            if arrivals is None:
                                arrivals = bool(self.changed(start, tip, "AT"))
                            if arrivals:
                                return path, directory
                    directory, _, _ = directory.rpartition("/")
        return None

    def git_evidence(self, policy, subject):
        members = subject["members"]
        paths = all_sources(policy)
        head, target = subject["head"], subject["target"]
        commits = {head, target}
        changed = set()
        evidence = dict(version=1, deltas=[], changed_paths=changed, trees={})
        if subject["kind"] == "head":
            base, bases = self.history(head, target)
            history = sorted(set(bases) | set(bases.values()))
            evidence.update(base=base, history=history, rename_overlap=None)
            commits.update(history)
            changed.update(self.changed(base, head))
        else:
            from merge_queue import Refusal, parse_delta

            previous = target
            for member in members:
                start, member_head, step = (member[key] for key in ("start", "head", "step"))
                commits.update((start, member_head, step))
                try:
                    own = parse_delta(self.diff(start, member_head, "--raw"))
                    applied = parse_delta(self.diff(previous, step, "--raw"))
                except Refusal as exc:
                    raise ValueError("Cannot read an exact merge-group producer delta.") from exc
                changed.update(map(os.fsdecode, own))
                evidence["deltas"].append((own, applied))
                previous = step
        trees = {commit: self.tree(commit, paths) for commit in sorted(commits)}
        evidence["trees"] = trees
        if subject["kind"] == "head" and all(trees[commit] == trees[base] for commit in history):
            evidence["rename_overlap"] = self.rename_overlap(head, base, bases, trees)
        return evidence

    def host_evidence(self, subject, policy, evidence):
        from review_checks import ACTIONS_APP, check_runs, workflow_jobs, workflow_run_id

        needed = set(needed_checks(policy, subject, evidence))
        needed &= policy["producers"].keys()
        checks = []
        runs = {}
        if needed:
            checks = [(suite, app, check) for suite, app, check in check_runs(self.repo, subject["head"], self.api)
                      if check["name"] in needed and app == policy["apps"][check["name"]]]
        for suite in sorted({suite for suite, app, _ in checks if app == ACTIONS_APP}):
            run = workflow_run_id(self.repo, suite, self.api)
            endpoint = f"repos/{self.repo}/actions/runs/{run}"
            latest = self.api(endpoint)
            number = latest["run_attempt"]
            require(positive_id(number), "Invalid current workflow attempt.")
            attempt = self.api(f"{endpoint}/attempts/{number}")
            jobs = workflow_jobs(self.repo, run, self.api)
            runs[suite] = (run, latest, attempt, jobs, self.api(endpoint))
        return dict(checks=checks, runs=runs)

    def collect(self, policy, subject):
        evidence = self.git_evidence(policy, subject)
        try:
            evidence["host"] = self.host_evidence(subject, policy, evidence)
        except ValueError as exc:
            evidence["host"] = dict(error=f"Cannot collect GitHub producer evidence: {exc}")
        except (OSError, KeyError, TypeError, AttributeError, RecursionError, ImportError):
            evidence["host"] = dict(error="Cannot collect GitHub producer evidence: unavailable or incomplete response.")
        return evidence


def main(root, repo, repo_id, branch, policy_commit, target_ref, target, head, kind, input_path):
    try:
        work = Path(root)
        declaration, required = onboarding_declaration((work / "onboarding").read_bytes(),
                                                       hosted=True, require_v2=False)
        if declaration["version"] == 1:
            return 0
        collector = Collector(str(work / "objects"), repo)
        policy = collector.policy(declaration, required, policy_commit, branch)
        data = json.loads(Path(input_path).read_bytes(), object_pairs_hook=unique_object)
        if kind == "head":
            require(data["head"]["sha"] == head, "The recorded head is not on this PR.")
            head_branch = data["head"]["ref"]
            members = [dict(head=head, pr=data["number"], head_repo=data["head"]["repo"]["id"],
                            created_at=data.get("created_at"), reviewed=True)]
        else:
            require(kind == "group", "Invalid producer subject.")
            head_branch, members = data["head_branch"], data["members"]
        subject = dict(kind=kind, repo=repo, repo_id=int(repo_id), head=head, head_branch=head_branch,
                       members=members, policy=policy_commit, target_ref=target_ref, target=target)
        verdict = evaluate(policy, subject, collector.collect(policy, subject))
    except ValueError as exc:
        verdict = dict(version=1, result="hold", reason=str(exc))
    except (OSError, KeyError, TypeError, AttributeError, RecursionError, ImportError):
        verdict = dict(version=1, result="hold", reason="Cannot collect protected Git or GitHub producer evidence.")
    print(json.dumps(verdict, ensure_ascii=True, separators=(",", ":")))
    return int(verdict["result"] != "pass")


if __name__ == "__main__":
    sys.exit(main(*sys.argv[1:]))
