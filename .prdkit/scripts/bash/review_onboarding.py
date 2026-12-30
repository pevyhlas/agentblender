"""Render the committed review plan and compare it with read-only host evidence."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile


if __name__ == "__main__":
    sys.path.insert(0, str(Path(__file__).absolute().parent))


OPT_IN = ".prdkit/memory/review-onboarding.json"
MANIFEST = ".prdkit/.manifest"
REPO = r"[A-Za-z0-9][A-Za-z0-9-]*/[A-Za-z0-9_.-]+"
ORIGIN = re.compile(r"(?:https://github\.com/|git@github\.com:|ssh://git@github\.com/)(" + REPO + r")",
                    re.IGNORECASE | re.ASCII)
OID = re.compile(r"[0-9a-f]{40}(?:[0-9a-f]{24})?")
EXITS = {"not-requested": 0, "match": 0, "mismatch": 1, "invalid": 2, "cannot-verify": 3,
         "unavailable-no-host": 4, "not-configured": 5}
PATH_SEMANTICS = (
    "The effective tier is the maximum of the declared tier, legacy floor and all matching path floors. "
    "A T3 path raises the whole change; an overlapping lower floor is not an exemption. "
    "Use disjoint positive floors for narrow exemptions. An uncovered path fails. "
    "All applicable path and effective-tier lenses are required together, regardless of row order."
)


class Invalid(ValueError):
    def __init__(self, code, message, source=None):
        super().__init__(message)
        self.finding = dict(code=code, message=message)
        if source:
            self.finding["source"] = source


class NotConfigured(Exception):
    pass


def canonical(value):
    return json.dumps(value, sort_keys=True, separators=(",", ":"), ensure_ascii=True, allow_nan=False)


def digest(plan):
    return hashlib.sha256(canonical(plan).encode("utf-8")).hexdigest()


def require(condition, code, message, source=None):
    if not condition:
        raise Invalid(code, message, source)


class Parser(argparse.ArgumentParser):
    def error(self, message):
        raise Invalid("invalid-options", message)


class Once(argparse.Action):
    def __call__(self, parser, namespace, values, option_string=None):
        if getattr(namespace, self.dest) is not None:
            parser.error(f"{option_string} can only be used once")
        setattr(namespace, self.dest, values)


def options(argv):
    parser = Parser(prog="review-onboarding.sh", allow_abbrev=False)
    parser.add_argument("--policy-ref", metavar="BRANCH", required=True, action=Once)
    parser.add_argument("--repo", metavar="OWNER/NAME", action=Once)
    parser.add_argument("--readback", metavar="REVIEWED_PLAN_SHA256", action=Once)
    parser.add_argument("--require-v2", action="store_true",
                        help="require a committed v2 protection policy for GitHub")
    parser.add_argument("--json", action="store_true")
    args = parser.parse_args(argv)
    require(args.policy_ref and not args.policy_ref.startswith("refs/"),
            "invalid-options", "--policy-ref requires a literal short branch name")
    require(args.repo is None or (re.fullmatch(REPO, args.repo) and args.repo.split("/")[1] not in {".", ".."}),
            "invalid-options", "--repo requires OWNER/NAME on github.com")
    require(args.readback is None or re.fullmatch(r"[a-f0-9]{64}", args.readback),
            "invalid-options", "--readback requires a lowercase SHA-256 plan digest")
    return args


class CommittedPolicy:
    def __init__(self, bash, directory, work):
        self.bash = bash
        self.directory = directory
        self.work = work
        self.env = dict(os.environ, GIT_NO_REPLACE_OBJECTS="1", GIT_NO_LAZY_FETCH="1",
                        GIT_ALLOW_PROTOCOL="", GIT_OPTIONAL_LOCKS="0", GIT_TERMINAL_PROMPT="0")
        self.root = self.git("rev-parse", "--show-toplevel").stdout.rstrip(b"\n").decode(
            sys.getfilesystemencoding(), "surrogateescape")
        self.helper("objects")

    def git(self, *args, allow=()):
        command = ["git"]
        if hasattr(self, "root"):
            command += ["-C", self.root]
        result = subprocess.run(command + list(args), env=self.env, stdin=subprocess.DEVNULL,
                                capture_output=True, check=False)
        require(result.returncode in (0, *allow), "trusted-ref",
                f"Cannot establish committed policy with git {args[0]}")
        return result

    def helper(self, action, *args, allow=()):
        result = subprocess.run(
            [self.bash, "-c", 'source "$1/review-onboarding.sh" && onboarding_policy_io "$@"',
             "review-onboarding", str(self.directory), action, self.root, *map(str, args)],
            env=self.env, stdin=subprocess.DEVNULL, capture_output=True, check=False)
        if result.returncode not in (0, *allow):
            message = result.stderr.decode("utf-8", "backslashreplace").strip()
            raise Invalid("invalid-host" if action == "host" else "trusted-policy",
                          message or f"Cannot read trusted policy ({action}); check local Git objects and policy files")
        return result

    def blob(self, sha, path):
        result = self.helper("blob", sha, path, allow=(5,))
        return None if result.returncode == 5 else result.stdout

    def host(self, sha):
        manifest = self.blob(sha, MANIFEST)
        file = self.work / "manifest"
        file.unlink(missing_ok=True)
        if manifest is not None:
            file.write_bytes(manifest)
        return self.helper("host", file).stdout.decode("ascii").strip()

    def local(self, branch):
        result = self.helper("local-ref", branch, allow=(2,))
        if result.returncode:
            return None
        ref, sha = result.stdout.decode("utf-8", "surrogateescape").rstrip("\n").split("\t")
        require(ref == f"refs/heads/{branch}" and OID.fullmatch(sha), "trusted-ref",
                "Expected a direct, committed local integration branch")
        require(self.git("show-ref", "--hash", "--verify", ref).stdout == f"{sha}\n".encode(),
                "trusted-ref", "Local integration ref must directly name its commit")
        return ref, sha

    def remote(self, branch):
        ref = f"refs/remotes/origin/{branch}"
        head = self.git("symbolic-ref", "--no-recurse", "--quiet", "refs/remotes/origin/HEAD")
        require(head.stdout == os.fsencode(ref) + b"\n", "trusted-ref",
                "The policy branch must be the one named by refs/remotes/origin/HEAD")
        symbolic = self.git("symbolic-ref", "--no-recurse", "--quiet", ref, allow=(1,))
        require(symbolic.returncode == 1, "trusted-ref", "The remote policy branch must be a direct ref")
        sha = self.git("show-ref", "--hash", "--verify", ref).stdout.decode("ascii").strip()
        require(OID.fullmatch(sha) and self.git("cat-file", "-t", sha).stdout == b"commit\n",
                "trusted-ref", "The remote policy branch must directly name a readable commit")
        return ref, sha

    def repo(self, expected):
        require(expected is not None, "invalid-options", "An opted-in GitHub plan requires --repo OWNER/NAME")

        def name(url):
            match = ORIGIN.fullmatch(url)
            require(match, "origin-binding", "Use a single github.com HTTPS or Git SSH origin fetch URL")
            return match[1].removesuffix(".git").lower()

        raw = self.git("config", "--null", "--get-all", "remote.origin.url", allow=(1,)).stdout
        effective = self.git("remote", "get-url", "--all", "origin", allow=(2,)).stdout
        require(raw.count(b"\0") == 1 and raw.endswith(b"\0") and effective.count(b"\n") == 1,
                "origin-binding", "Use a single github.com origin fetch URL")
        repo = name(raw[:-1].decode("utf-8", "surrogateescape"))
        require(repo == name(effective[:-1].decode("utf-8", "surrogateescape")) == expected.lower(),
                "origin-binding", "--repo must agree with the configured and effective origin fetch URL")
        return repo

    def select(self, args):
        branch = args.policy_ref
        require(self.git("check-ref-format", f"refs/heads/{branch}", allow=(1,)).returncode == 0,
                "invalid-options", "--policy-ref must be a valid literal branch name")
        if args.repo is None:
            local = self.local(branch)
            if local and self.host(local[1]) == "none":
                return "none", *local
        ref, sha = self.remote(branch)
        return "github", ref, sha


def onboarding_declaration(raw, *, hosted, require_v2):
    from review_check_map import parse_bindings, unique_object
    from review_path_policy import invalid_constant

    try:
        obj = json.loads(raw.decode("utf-8"), object_pairs_hook=unique_object, parse_constant=invalid_constant)
        version = obj.get("version") if isinstance(obj, dict) else None
        if type(version) is int and version == 2:
            if hosted:
                missing = {"required_checks", "github", "producers"} - obj.keys()
                require(not missing, "invalid-declaration",
                        f"Version 2 is missing required fields: {', '.join(sorted(missing))}", OPT_IN)
                require(set(obj) <= {"version", "required_checks", "github", "producers", "coverage_adapter"},
                        "invalid-declaration", "Version 2 has unknown fields", OPT_IN)
                require(raw == (canonical(obj) + "\n").encode("ascii"), "invalid-declaration",
                        "Version 2 requires canonical JSON (sorted keys, compact, ASCII escapes, one final LF)", OPT_IN)
        else:
            require(not (hosted and require_v2), "invalid-declaration",
                    f"Version {version!r} cannot supply the v2 fields github and producers; expected integer 2", OPT_IN)
            require(type(version) is int and version == 1 and set(obj) == {"version", "required_checks"},
                    "invalid-declaration", "Expected only version (integer 1) and required_checks", OPT_IN)
        require(isinstance(obj.get("required_checks"), dict) and obj["required_checks"],
                "invalid-declaration", "required_checks must be a nonempty object", OPT_IN)
        return obj, parse_bindings(obj["required_checks"])
    except Invalid:
        raise
    except (ValueError, RecursionError) as exc:
        raise Invalid("invalid-declaration", str(exc), OPT_IN) from exc


def review_policy(reader, sha, host):
    from review_path_policy import CONFIG, KEY, PolicyError, binding_errors, issuer_policy, parse_policy

    work = reader.work
    reader.helper("section", sha, work)
    error = (work / "path-section-error").read_text(encoding="utf-8").strip()
    require(not error, "invalid-policy", error, CONFIG)
    lines = (work / "path-lines").read_text(encoding="ascii").splitlines()
    require(len(lines) <= 1, "invalid-policy", f"Duplicate {KEY} assignments on lines {', '.join(lines)}", CONFIG)
    require(lines or host == "none", "invalid-policy", f"GitHub onboarding requires {KEY}", CONFIG)
    paths, tiers = [], {}
    if lines:
        line = int(lines[0])
        assignment = (work / "path-section").read_bytes().split(b"\n")[line - 1]
        prefix = f"- {KEY}: ".encode()
        require(assignment.startswith(prefix), "invalid-policy", f"Line {line}: expected - {KEY}: <one-line JSON>", CONFIG)
        try:
            paths, tiers = parse_policy(assignment[len(prefix):])
        except PolicyError as exc:
            raise Invalid("invalid-policy", f"Line {line}: {exc.entry or KEY}: {exc}", CONFIG) from exc

    mode = "path" if host == "github" else "local"
    fields = reader.helper("fields", sha, work, mode).stdout.decode("utf-8").rstrip("\n").split(";")
    require(len(fields) == 5, "invalid-policy", "Cannot read validated reviewer policy fields", CONFIG)
    publishers, owners, lenses, owner_mode, publisher_mode = fields
    issuers = issuer_policy(host, work, "read")
    issue = ", ".join(f"{row['key']} ({row['state']})" for row in issuers["entries"])
    require(not issue, "invalid-issuers", f"Review issuer policy: {issue}", CONFIG)
    mapping = {}
    for entry in lenses.split(",") if lenses else ():
        lens, ids = entry.split("=")
        mapping[lens] = sorted(set(ids.split("|")))
    report = {"errors": []}
    binding_errors(paths, tiers, mapping, lines[0] if lines else "", report)
    if report["errors"]:
        raise Invalid("unmapped-lens", report["errors"][0]["message"], CONFIG)
    require(not paths or not mapping or "design" in mapping, "unmapped-lens",
            "T3 requires an eligible design mapping when review-lenses is in use", CONFIG)
    for row in paths:
        if "require" in row:
            row["require"] = sorted(row["require"])
    return dict(paths=sorted(paths, key=lambda row: row["glob"]),
                tier_lenses={tier: sorted(names) for tier, names in tiers.items()},
                t3_builtin_lenses=["design"] if mapping else [],
                lens_publishers=mapping,
                owners=sorted(set(owners.split(","))) if host == "github" else [],
                publishers=sorted(set(publishers.split(","))) if host == "github" else [],
                owner_approval=owner_mode if host == "github" else None,
                publisher_approval=(publisher_mode or "exact-head") if host == "github" else None,
                approval_authority="github" if host == "github" else "project")


def conditional_checks(reader, sha, expected):
    from review_check_map import CONFIG, parse_map

    raw = reader.blob(sha, CONFIG)
    if raw is None:
        return None
    try:
        rules, apps = parse_map(raw)
    except ValueError as exc:
        raise Invalid("invalid-check-map", str(exc), CONFIG) from exc
    if apps is not None:
        unconditional = {name.casefold(): (name, app) for name, app in expected.items()}
        for name, app in apps.items():
            peer = unconditional.get(name.casefold())
            require(peer is None or peer == (name, app), "conflicting-check-binding",
                    f"{name!r} must use the same case and App ID in both check maps", CONFIG)
    return dict(kind="app-bound" if apps is not None else "evidence-only", paths=rules, checks=apps)


def build_plan(reader, args):
    host, ref, sha = reader.select(args)
    raw = reader.blob(sha, OPT_IN)
    if raw is None:
        require(host != "github" or not args.require_v2, "invalid-declaration",
                "No committed version; v2 requires github and producers", OPT_IN)
        raise NotConfigured
    require(reader.host(sha) == host, "invalid-host",
            "Use the committed local branch without --repo for host: none, or the origin default branch for GitHub")
    repo = reader.repo(args.repo) if host == "github" else None
    declaration, expected = onboarding_declaration(raw, hosted=host == "github", require_v2=args.require_v2)
    plan = dict(host=host, repo=repo, branch=args.policy_ref, policy_ref=ref, policy_sha=sha,
                review_policy=review_policy(reader, sha, host),
                conditional_checks=conditional_checks(reader, sha, expected),
                required_checks=expected, require_pull_request=True, expected_bypass_actors=[])
    if host == "github" and declaration["version"] == 2:
        from review_onboarding_github import project_protection

        checks = plan["conditional_checks"] or {}
        try:
            plan.update(project_protection(declaration, repo, args.policy_ref, checks.get("checks")))
        except ValueError as exc:
            raise Invalid("invalid-declaration", f"Version 2: {exc}", OPT_IN) from exc
    return plan


def result(plan, state, findings=(), observed=None):
    return dict(version=1, plan=plan, plan_sha256=digest(plan) if plan is not None else None,
                readback=dict(state=state, findings=list(findings), observed=observed))


def run(args, bash, directory):
    with tempfile.TemporaryDirectory(prefix="prdkit-review-onboarding-") as work:
        plan = build_plan(CommittedPolicy(bash, directory, Path(work)), args)
    if args.readback is not None and args.readback != digest(plan):
        return result(plan, "invalid", [dict(code="digest-mismatch",
                      message="The plan digest changed; review the printed plan before requesting readback.")])
    if plan["host"] == "none":
        return result(plan, "unavailable-no-host", [dict(code="no-host",
                      message="Project policy applies; approvals and settings are not host-verified.")])
    if args.readback is None:
        return result(plan, "not-requested")

    try:
        from review_onboarding_github import readback
    except ImportError:
        return result(plan, "invalid", [dict(code="missing-runtime",
                      message="Install or upgrade Product-Kit to get the GitHub onboarding adapter.")])
    state, findings, observed = readback(plan)
    return result(plan, state, findings, observed)


def print_result(report, as_json):
    if as_json:
        print(canonical(report))
        return
    def visible(text):
        return "".join(char if char.isprintable() else ascii(char)[1:-1] for char in text)

    plan = report["plan"]
    if plan:
        print(f"Target: {plan['repo'] or 'local (host: none)'} — {visible(plan['branch'])}")
        print(f"Policy: {visible(plan['policy_ref'])} at {plan['policy_sha']}")
        review = plan["review_policy"]
        print(f"Path policy rows: {canonical(review['paths'])}")
        print(f"Tier lens requirements: {canonical(review['tier_lenses'])}")
        print(f"Built-in T3 lenses: {canonical(review['t3_builtin_lenses'])}")
        if review["paths"]:
            print(PATH_SEMANTICS)
        print(f"Owner accounts: {canonical(review['owners'])}")
        print(f"Publisher accounts: {canonical(review['publishers'])}")
        print(f"Lens publisher accounts: {canonical(review['lens_publishers'])}")
        print(f"Owner approval: {review['owner_approval'] or 'project policy'}")
        print(f"Publisher approval: {review['publisher_approval'] or 'project policy'}")
        if plan["host"] == "none":
            print("Local obligations are enforced by the project; approvals are not host-verified.")
        checks = plan["conditional_checks"]
        print(f"Path-conditional check policy: {canonical(checks) if checks is not None else 'absent'}")
        print(f"Expected unconditional GitHub status checks (App IDs): {canonical(plan['required_checks'])}")
        if "github" in plan:
            print(f"GitHub protection policy: {canonical(plan['github'])}")
            print(f"Check producers: {canonical(plan['producers'])}")
        print(f"Expected PR requirement: active; expected bypass actors: {canonical(plan['expected_bypass_actors'])}")
        print(f"Plan SHA-256: {report['plan_sha256']}")
    readback = report["readback"]
    if readback["observed"] is not None:
        observed = readback["observed"]
        print(f"Observed at {observed['observed_at']}: {canonical(observed['checks'])}")
        print(f"Observed PR sources: {canonical(observed['pull_request_sources'])}")
        print(f"Observed bypass actors: {canonical(observed['bypass_actors'])}")
        print(f"Separate workflow-rule evidence: {canonical(observed['workflow_rules'])}")
        if "snapshot_sha256" in observed:
            print(f"Snapshot SHA-256: {observed['snapshot_sha256']}")
            print(f"Effective rulesets: {canonical(observed['effective_rulesets'])}")
            print(f"Observed producer bindings: {canonical(observed['producers'])}")
            print(f"Workflow source ID: {observed['workflow_source_id']}; pinned blob: "
                  f"{observed['workflow_blob'] or 'unverified'}")
    for finding in readback["findings"]:
        source = f" ({finding['source']})" if "source" in finding else ""
        dated = f" at {finding['observed_at']}" if "observed_at" in finding else ""
        print(visible(f"[{finding['code']}]{source}{dated} {finding['message']}"))
        if "expected" in finding:
            print(f"  Expected: {canonical(finding['expected'])}")
            print(f"  Observed: {canonical(finding['actual'])}")
    print(readback["state"].replace("-", " ").upper())


def main(bash, argv):
    directory = Path(__file__).absolute().parent
    try:
        if argv[:1] == ["owner"]:
            from review_onboarding_owner import main as owner_main

            return owner_main(bash, directory, argv[1:])
        args = options(argv)
        report = run(args, bash, directory)
    except NotConfigured:
        report = result(None, "not-configured")
    except Invalid as exc:
        report = result(None, "invalid", [exc.finding])
    except ImportError:
        report = result(None, "invalid", [dict(code="missing-runtime", message="Install or upgrade Product-Kit.")])
    except (OSError, ValueError, RecursionError) as exc:
        report = result(None, "invalid", [dict(code="trusted-policy", message=str(exc))])
    print_result(report, "--json" in argv)
    return EXITS[report["readback"]["state"]]


if __name__ == "__main__":
    sys.exit(main(sys.argv[1], sys.argv[2:]))
