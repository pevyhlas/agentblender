"""Paused direct setup: compare owner-approved intent and write evidence, never host settings."""

from copy import deepcopy
from datetime import datetime
import hashlib
import json
from pathlib import Path
import re
import tempfile

from review_check_map import positive_id, unique_object, valid_name
from review_checks import ACTIONS_APP
from review_onboarding import (CommittedPolicy, Invalid, NotConfigured, Once, Parser,
                               build_plan, canonical, digest, options, require)
from review_onboarding_github import (MAX_BYTES, GitHub, Unverifiable, evidence, fields, github_transport,
                                      immutable_pin, observed_at, protection_diff, sorted_rows, stable_snapshot)
from review_path_policy import invalid_constant


ARTIFACTS = {
    "hold": ("id", "repository", "branch", "writers_held", "open_cohort"),
    "plan": ("policy", "hold", "operation", "prestate", "prior", "intended", "instructions"),
    "applied": ("approved_plan", "poststate", "rule_id", "observed_at"),
    "pilot": ("pr", "head", "outcome", "review", "checks"),
    "receipt": ("approved_plan", "prestate", "poststate", "hold", "subject", "source", "rulesets",
                "consumed", "host", "observed_at"),
}
ARTIFACT_VERSIONS = {"pilot": 2, "receipt": 2}
SHA256 = re.compile(r"[0-9a-f]{64}")
INSTRUCTIONS = {
    "activate": "In GitHub, switch only the indicated ruleset to Active; preserve its other settings.",
    "create": "In GitHub, create exactly one repository ruleset matching the intended settings and unique name.",
    "repin": "In GitHub, change only the indicated required workflow's commit pin; keep enforcement active.",
    "before": "Keep the hold and check before; record the approved intent durably before any owner write.",
    "after": "Check after by readback only, even after a timeout; keep the hold on any uncertainty. Do not retry.",
    "restore": "With separate owner approval, check restore against the saved applied snapshot; restore only "
               "the indicated rule to its prior setting, or remove only the uniquely identified created rule.",
    "restored": "Check restored by readback only. Only the owner can release the admission hold.",
}


def artifact(kind, **facts):
    document = dict(version=ARTIFACT_VERSIONS.get(kind, 1), kind=kind, **facts)
    if kind == "receipt":
        validate_receipt(document)
    return document


def encoding(document):
    return (canonical(document) + "\n").encode("ascii")


def artifact_digest(document):
    return hashlib.sha256(encoding(document)).hexdigest()


def is_digest(value):
    return isinstance(value, str) and SHA256.fullmatch(value)


def valid_producer(name, row):
    return (fields(row, ("name", "app", "workflow", "workflow_id", "job", "job_name", "suite", "run",
                         "attempt", "event", "check", "sha", "sources"))
            and row["name"] == name and row["app"] == ACTIONS_APP and row["event"] == "pull_request"
            and immutable_pin(row["sha"])
            and all(positive_id(row[key]) for key in ("workflow_id", "job", "run", "attempt", "check"))
            and all(valid_name(row[key]) for key in ("workflow", "job_name", "suite"))
            and isinstance(row["sources"], dict) and row["workflow"] in row["sources"]
            and all(valid_name(path) and isinstance(entry, (tuple, list)) and len(entry) == 2
                    and entry[0] in ("100644", "100755") and immutable_pin(entry[1])
                    for path, entry in row["sources"].items()))


def validate_receipt(document):
    subject, source, consumed = (document[key] for key in ("subject", "source", "consumed"))
    require(all(is_digest(document[key]) for key in ("approved_plan", "prestate", "poststate"))
            and valid_name(document["hold"]) and valid_name(document["observed_at"])
            and fields(subject, ("repository", "repository_id", "branch", "policy_sha", "pr", "head", "outcome"))
            and positive_id(subject["repository_id"]) and positive_id(subject["pr"])
            and immutable_pin(subject["policy_sha"]) and immutable_pin(subject["head"])
            and subject["outcome"] in ("pass", "blocked")
            and fields(document["rulesets"], ("branch", "recorded_review"))
            and all(map(positive_id, document["rulesets"].values()))
            and fields(consumed, ("run", "attempt")) and all(map(positive_id, consumed.values()))
             and fields(source, ("review", "producers"))
            and fields(source["review"], ("repository", "repository_id", "path", "sha", "blob", "run", "attempt"))
            and positive_id(source["review"]["repository_id"])
            and all(immutable_pin(source["review"][key]) for key in ("sha", "blob"))
            and all(source["review"][key] == value for key, value in consumed.items())
             and isinstance(source["producers"], dict) and source["producers"]
             and all(valid_producer(name, row) for name, row in source["producers"].items())
             and len({row["check"] for row in source["producers"].values()}) == len(source["producers"])
            and fields(document["host"], ("pilot", "protection")),
            "invalid-receipt", "Receipt lacks bound subject, source, rules, consumed attempt or host evidence")


def read_artifact(path, kind, expected=None):
    with path.open("rb") as stream:
        raw = stream.read(MAX_BYTES + 1)
    require(len(raw) <= MAX_BYTES, "invalid-artifact", f"{kind} exceeds the byte limit")
    document = json.loads(raw.decode("ascii"), object_pairs_hook=unique_object, parse_constant=invalid_constant)
    version = ARTIFACT_VERSIONS.get(kind, 1)
    require(fields(document, ("kind", "version", *ARTIFACTS[kind])) and document["kind"] == kind
            and type(document["version"]) is int and document["version"] == version and raw == encoding(document),
            "invalid-artifact", f"Expected canonical version {version} {kind} JSON")
    require(expected is None or expected == artifact_digest(document), "digest-mismatch",
            f"The {kind} digest does not match the reviewed bytes")
    if kind == "receipt":
        validate_receipt(document)
    return document


def owner_hold(plan, hold):
    evidence(valid_name(hold["id"]) and hold["repository"] == plan["repo"] and hold["branch"] == plan["branch"]
             and hold["writers_held"] is True and hold["open_cohort"] is False, "admission",
             "An owner hold on all writers and a closed cohort are required")


def operation_valid(operation, plan):
    change = operation.get("change") if isinstance(operation, dict) else None
    expected = {"activate": (), "create": ("name",), "repin": ("sha",)}
    require(isinstance(change, str) and change in expected and fields(operation, ("change", "role", *expected[change]))
            and operation["role"] in ("branch", "recorded_review"), "invalid-operation", "Select one ruleset change")
    if change == "create":
        require(operation["role"] == "branch" and valid_name(operation["name"])
                and plan["github"]["rulesets"]["branch"] is None, "invalid-operation",
                "Create requires an unallocated branch ruleset ID and a unique repository ruleset name")
    else:
        require(positive_id(plan["github"]["rulesets"]["branch"]), "invalid-operation",
                "Activation and re-pin require an allocated branch ruleset ID")
    if change == "repin":
        require(operation["role"] == "recorded_review" and immutable_pin(operation["sha"])
                and operation["sha"] != plan["github"]["recorded_review"]["sha"], "invalid-operation",
                "Re-pin requires a different, non-sentinel review workflow commit")


def active_rule(plan, operation, snapshot):
    change, role = operation["change"], operation["role"]
    prior = snapshot["owner"]["target"]
    scope, source = ("Repository", plan["repo"]) if role == "branch" else ("Organization", plan["repo"].split("/")[0])
    conditions = {"ref_name": {"include": [plan["github"]["target"]], "exclude": []}}
    if scope == "Organization":
        conditions["repository_id"] = {"repository_ids": [plan["github"]["repository_id"]]}
    if change == "create":
        evidence(prior is None, "ruleset", "Create requires confirmed absence of the designated ID and name")
        # GitHub assigns the ID; this rule must be the only newly observed identity with the approved name.
        rules = [
            dict(type="pull_request", parameters=dict(dismiss_stale_reviews_on_push=False,
                 require_code_owner_review=False, require_last_push_approval=False,
                 required_review_thread_resolution=False, required_approving_review_count=0)),
            dict(type="required_status_checks", parameters=dict(strict_required_status_checks_policy=False,
                 required_status_checks=sorted_rows(plan["required_checks"].items()))),
        ]
        return dict(identity=[None, scope, source], enforcement="active", target="branch",
                    name=operation["name"], conditions=conditions, bypass=[], rules=sorted_rows(rules))
    evidence(prior is not None and prior["identity"][1:] == (scope, source)
             and prior["target"] == "branch" and prior["conditions"] == conditions,
             "ruleset", "The affected ruleset must target only this repository and branch")
    intended = deepcopy(prior)
    del intended["updated_at"]
    if change == "activate":
        evidence(prior["enforcement"] in ("disabled", "evaluate"), "ruleset",
                 "Activation requires a staged ruleset")
        intended["enforcement"] = "active"
    else:
        row, = intended["rules"][0]["parameters"]["workflows"]
        row["sha"] = operation["sha"]
        if "ref" in row:
            row["ref"] = operation["sha"]
    return intended


def path_actions(plan):
    conditional = plan["conditional_checks"]
    return {name for checks in conditional["paths"].values() for name in checks
            if conditional["checks"][name] == ACTIONS_APP}


def require_producer_policy(plan):
    required = plan["required_checks"]
    producers = plan["producers"]
    apps = plan["conditional_checks"]["checks"]
    unsupported = {name for name, app in required.items() if app != ACTIONS_APP}
    unsupported.update(name for name in producers if apps.get(name) != ACTIONS_APP)
    require(not unsupported, "invalid-policy",
            "Owner setup requires GitHub Actions for aggregate checks and declared producers: "
            + ", ".join(sorted(unsupported)))
    expected = required.keys() | path_actions(plan)
    missing, extra = expected - producers.keys(), producers.keys() - expected
    require(not missing, "invalid-policy",
            f"Missing producer declaration for required or path-routed Actions checks: {', '.join(sorted(missing))}")
    require(not extra, "invalid-policy",
            f"Owner setup producers must be required or path-routed: {', '.join(sorted(extra))}")
    for name, row in producers.items():
        require("head" in row["subjects"] and "sha" in row, "invalid-policy",
                f"{name!r} needs a head producer pin (sha) for owner setup")


def require_protection(plan, snapshot, target=None, operation=None):
    """Compare GitHub's effective inventory, or project the one intended change."""
    if target is not None:
        plan = deepcopy(plan)
        snapshot = dict(snapshot, rulesets=dict(snapshot["rulesets"]))
        rule_id, scope, source = target["identity"]
        if operation["change"] == "repin":
            plan["github"]["recorded_review"]["sha"] = operation["sha"]
        if operation["change"] == "create":
            plan["github"]["rulesets"]["branch"] = rule_id
        snapshot["rulesets"][f"ruleset:{scope}:{source}:{rule_id}"] = dict(
            id=rule_id, scope=scope, rules=target["rules"], bypass=target["bypass"])
    _, findings, _ = protection_diff(plan, snapshot)
    # Branch rules cannot represent path routing. The pilot proves each
    # applicable Actions producer with the same routing as the landing gate.
    conditional = path_actions(plan)
    findings = [row for row in findings
                if row["code"] != "producer-binding-unobservable" or row["source"] not in conditional]
    if findings:
        raise Unverifiable("effective-protection", canonical(findings), "protection-drift")


def without_generation(rule):
    return {key: value for key, value in rule.items() if key != "updated_at"}


def created_rule(rule):
    """GitHub may echo its defaults for the two parameters the create leaves unset."""
    settings = deepcopy(without_generation(rule))
    for row in settings["rules"]:
        params = row["parameters"]
        if row["type"] == "pull_request" and params.get("allowed_merge_methods") == ["merge", "rebase", "squash"]:
            del params["allowed_merge_methods"]
        if row["type"] == "required_status_checks" and params.get("do_not_enforce_on_create") is False:
            del params["do_not_enforce_on_create"]
    settings["rules"] = sorted_rows(settings["rules"])
    return settings


def unaffected(state, rule_id):
    return dict(repository=state["repository"], source=state["source"], classic=state["classic"],
                rules=[row for row in state["rules"] if row["identity"][0] != rule_id],
                index=[row for row in state["index"] if row["identity"][0] != rule_id],
                effective={key: row for key, row in state["effective"].items() if row["id"] != rule_id},
                review_pins=state["review_pins"], producer_pins=state["producer_pins"],
                allow_auto_merge=state["allow_auto_merge"])


def compare(plan, approved, snapshot, phase, applied=None):
    now = snapshot["owner"]
    before = approved["prior"]
    operation = approved["operation"]
    rule_id = snapshot["target_id"]
    target = now["target"]
    baseline = digest(before)
    if phase == "before":
        evidence(digest(now) == baseline, "prestate", "The exact approved prestate has changed")
        return
    if phase == "restored":
        expected = before["target"]
        same = target is None if expected is None else (
            target is not None and digest(without_generation(target)) == digest(without_generation(expected)))
        evidence(applied["approved_plan"] == artifact_digest(approved) and same
                 and digest(now["effective"]) == digest(before["effective"])
                 and digest(unaffected(now, rule_id)) == digest(unaffected(before, rule_id)),
                 "restore", "Restored settings differ from the approved snapshot")
        return
    if digest(now) == baseline:
        raise Unverifiable("readback", "Only the prior state is visible; keep the hold and reconcile. Do not retry.",
                           "unknown-after-mutation")
    expected = deepcopy(approved["intended"])
    if operation["change"] == "create":
        expected["identity"][0] = rule_id
        evidence(rule_id != plan["github"]["rulesets"]["recorded_review"] and
                 all(row["identity"][0] != rule_id for row in before["index"]), "ruleset",
                 "Create did not establish a new ruleset identity")
    settings = None if target is None else (
        created_rule(target) if operation["change"] == "create" else without_generation(target))
    evidence(digest(settings) == digest(expected)
             and (before["target"] is None or target["updated_at"] != before["target"]["updated_at"])
             and digest(unaffected(now, rule_id)) == digest(unaffected(before, rule_id)),
             "readback", "The approved rule change is missing, ambiguous, or accompanied by drift")
    evidence(any(row["id"] == rule_id for row in now["effective"].values()), "readback",
             "The changed ruleset is not effective for this branch")
    require_protection(plan, snapshot, target, operation)
    if applied is not None:
        evidence(applied["approved_plan"] == artifact_digest(approved) and applied["rule_id"] == rule_id
                 and applied["poststate"] == digest(now), "poststate", "The accepted applied generation is stale")


def pilot_valid(plan, approved, pilot):
    review = dict(plan["github"]["recorded_review"])
    if approved["operation"]["change"] == "repin":
        review["sha"] = approved["operation"]["sha"]
    review["repository"] = review.pop("source_repository")
    consumed = pilot["review"]
    require(positive_id(pilot["pr"]) and immutable_pin(pilot["head"]) and pilot["outcome"] in ("pass", "blocked")
            and fields(consumed, (*review, "run", "attempt")) and positive_id(consumed["run"])
            and positive_id(consumed["attempt"]) and all(consumed[key] == value for key, value in review.items()),
            "invalid-pilot", "Pilot must identify the exact head, outcome and consumed review source, run and attempt")
    checks = pilot["checks"]
    require(fields(checks, plan["required_checks"], plan["producers"]) and all(map(positive_id, checks.values()))
            and len(set(checks.values())) == len(checks),
            "invalid-pilot", "Identify each required aggregate check and any applicable path checks by distinct check-run ID")


def arguments(argv):
    parser = Parser(prog="review-onboarding.sh owner", allow_abbrev=False)
    commands = parser.add_subparsers(dest="command", required=True, parser_class=Parser)
    for command in ("plan", "check", "receipt"):
        sub = commands.add_parser(command, allow_abbrev=False)
        for flag in ("--repo", "--policy-ref"):
            sub.add_argument(flag, required=True, action=Once)
        sub.add_argument("--hold", type=Path, required=True, action=Once)
        if command == "plan":
            sub.add_argument("--prestate", required=True, action=Once)
            choice = sub.add_mutually_exclusive_group(required=True)
            choice.add_argument("--activate", choices=("branch", "recorded_review"), action=Once)
            choice.add_argument("--create", metavar="NAME", action=Once)
            choice.add_argument("--repin", metavar="COMMIT", action=Once)
        else:
            sub.add_argument("--plan", type=Path, required=True, action=Once)
            sub.add_argument("--approved", required=True, action=Once)
            sub.add_argument("--applied", type=Path, required=command == "receipt", action=Once)
            sub.add_argument("--post-approved", required=command == "receipt", action=Once)
            if command == "check":
                sub.add_argument("--phase", choices=("before", "after", "restore", "restored"),
                                 required=True, action=Once)
            else:
                sub.add_argument("--pilot", type=Path, required=True, action=Once)
    verify = commands.add_parser("verify-receipt", allow_abbrev=False)
    verify.add_argument("receipt", type=Path)
    verify.add_argument("--sha256", required=True, action=Once)
    return parser.parse_args(argv)


def run(args, policy, transport=None, *, producer_collector=None):
    require("github" in policy and policy["github"]["queue"] is None and not policy["expected_bypass_actors"]
            and policy["github"]["rulesets"]["branch"] != policy["github"]["rulesets"]["recorded_review"],
            "invalid-policy", "Owner setup requires a direct v2 policy with distinct rulesets and no bypass")
    phase = getattr(args, "phase", "after")
    # Recovery still checks the exact approved operation and observed settings.
    if args.command in ("plan", "receipt") or phase == "before":
        require_producer_policy(policy)
    hold = read_artifact(args.hold, "hold")
    owner_hold(policy, hold)
    applied = pilot = None
    if args.command == "plan":
        operation = (dict(change="activate", role=args.activate) if args.activate else
                     dict(change="repin", role="recorded_review", sha=args.repin) if args.repin is not None else
                     dict(change="create", role="branch", name=args.create))
    else:
        approved = read_artifact(args.plan, "plan", args.approved)
        operation = approved["operation"]
        require(approved["policy"] == digest(policy) and approved["hold"] == hold["id"], "expired-plan",
                "The approved plan no longer binds to the committed policy and owner hold")
        needs_applied = phase in ("restore", "restored") or args.command == "receipt"
        require((args.applied is not None) == (args.post_approved is not None) == needs_applied, "invalid-options",
                "Restore and receipt checks require the saved applied artifact and its separately retained digest")
        if needs_applied:
            applied = read_artifact(args.applied, "applied", args.post_approved)
        if args.command == "receipt":
            pilot = read_artifact(args.pilot, "pilot")
            pilot_valid(policy, approved, pilot)
    operation_valid(operation, policy)
    transport = transport if transport is not None else github_transport()
    require(transport is not None, "missing-runtime", "Install GitHub CLI for owner readback")
    host = GitHub(policy, transport)
    snapshot = stable_snapshot(host, lambda bound_repo_id=None: host.owner_snapshot(
        operation, pilot=pilot, producer_collector=producer_collector, bound_repo_id=bound_repo_id))
    evidence(snapshot["owner_type"] == "Organization", host.repo_endpoint,
             "Direct setup requires organization-scoped workflow enforcement")
    evidence(all(row["policy_blob"] == row["expected_blob"] for row in snapshot["owner"]["producer_pins"].values()),
             "aggregate-pins", "A trusted policy workflow differs from its declared producer pin")
    if operation["change"] == "repin" and (args.command == "plan" or phase == "before"):
        require_protection(policy, snapshot)
    if args.command == "plan":
        prior = snapshot["owner"]
        evidence(prior["preview_sha256"] == args.prestate, "prestate", "The v2 preview snapshot changed")
        intended = active_rule(policy, operation, snapshot)
        require_protection(policy, snapshot, intended, operation)
        return artifact("plan", policy=digest(policy), hold=hold["id"], operation=operation,
                        prestate=prior["preview_sha256"], prior=prior, intended=intended,
                        instructions={**{key: INSTRUCTIONS[key] for key in ("before", "after", "restore", "restored")},
                                      "apply": INSTRUCTIONS[operation["change"]]})
    compare(policy, approved, snapshot, phase, applied)
    if pilot is not None:
        live = snapshot["pilot"]
        evidence(datetime.fromisoformat(live["run_started_at"]) >= datetime.fromisoformat(applied["observed_at"]),
                 "pilot", "Pilot did not run after the accepted active registration")
        rulesets = dict(policy["github"]["rulesets"])
        rulesets[operation["role"]] = snapshot["target_id"]
        return artifact("receipt", approved_plan=args.approved, prestate=approved["prestate"],
                        poststate=applied["poststate"], hold=hold["id"], rulesets=rulesets,
                        subject=dict(repository=policy["repo"], repository_id=snapshot["repo_id"],
                                     branch=policy["branch"], policy_sha=policy["policy_sha"],
                                     pr=pilot["pr"], head=pilot["head"], outcome=pilot["outcome"]),
                          source=dict(review=dict(pilot["review"], repository_id=snapshot["workflow_source_id"],
                                                  blob=snapshot["owner"]["review_pins"][pilot["review"]["sha"]]),
                                      producers=live["producers"]),
                         consumed=dict(run=live["run"], attempt=live["attempt"]),
                         host=dict(pilot={key: value for key, value in live.items() if key != "producers"},
                                   protection=snapshot["owner"]), observed_at=observed_at())
    if phase == "after":
        return artifact("applied", approved_plan=args.approved, poststate=digest(snapshot["owner"]),
                        rule_id=snapshot["target_id"], observed_at=observed_at())
    return dict(state=phase, hold="keep", observed_at=observed_at())


def main(bash, directory, argv):
    try:
        args = arguments(argv)
        if args.command == "verify-receipt":
            require(SHA256.fullmatch(args.sha256), "invalid-options", "Expected a SHA-256 receipt digest")
            read_artifact(args.receipt, "receipt", args.sha256)
            result = dict(state="verified-bytes", sha256=args.sha256)
        else:
            for name in ("prestate", "approved", "post_approved"):
                sha = getattr(args, name, None)
                require(sha is None or SHA256.fullmatch(sha), "invalid-options", f"Expected a SHA-256 {name} digest")
            opts = options([f"--policy-ref={args.policy_ref}", f"--repo={args.repo}", "--require-v2"])
            with tempfile.TemporaryDirectory(prefix="prdkit-review-owner-") as work:
                reader = CommittedPolicy(bash, directory, Path(work))
                policy = build_plan(reader, opts)
            collector = None
            if args.command == "receipt":
                from review_producers import Collector

                collector = Collector(reader.root, policy["repo"], pinned_api=True)
            result = run(args, policy, producer_collector=collector)
        status = 0
    except Unverifiable as exc:
        result = dict(state="cannot-verify", hold="keep", finding=exc.finding, observed_at=observed_at())
        status = 3
    except (Invalid, NotConfigured, OSError, ValueError, RecursionError, KeyError, TypeError) as exc:
        finding = exc.finding if isinstance(exc, Invalid) else dict(code="invalid-owner-input", message=str(exc))
        result = dict(state="invalid", hold="keep", finding=finding)
        status = 2
    print(encoding(result).decode("ascii"), end="")
    return status
