"""Refresh an immutable required review or make one operator-authorized squash request."""

import argparse
import base64
from datetime import datetime
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

if __name__ == "__main__":
    sys.path.insert(0, str(Path(__file__).absolute().parent))

from review_onboarding import (CommittedPolicy, Invalid, NotConfigured, build_plan, canonical,
                               options as onboarding_options)
from review_onboarding_github import (GhTransport, GitHub, PolicyTipChanged, Unverifiable, evidence, http_response,
                                      immutable_pin, json_response, readback, workflow_matches)
from review_check_map import positive_id, unique_object
from review_path_policy import invalid_constant
from spec_topology import Unavailable, pull_state


SIGNAL_PATH = ".github/workflows/prdkit-review-signal.yml"
RUN_FILE_QUERY = """query RunFiles($ids: [ID!]!, $owner: String!, $name: String!, $number: Int!) {
  nodes(ids: $ids) {
    ... on WorkflowRun { id resourcePath createdAt runAttempt file { path repositoryFileUrl } }
  }
  repository(owner: $owner, name: $name) {
    nameWithOwner
    pullRequest(number: $number) {
      number headRefOid baseRefName createdAt
      timelineItems(itemTypes: [BASE_REF_CHANGED_EVENT], first: 1) {
        nodes { __typename }
        pageInfo { hasNextPage hasPreviousPage }
      }
    }
  }
}"""
ATTEMPT_LIMIT = 3
RUN_LIMIT = 30
WRITE_BUDGET = 60
REFUSALS = (400, 401, 403, 404, 405, 409, 422, 429)


def object_at(row, key):
    child = row.get(key) if isinstance(row, dict) else None
    return child if isinstance(child, dict) else {}


def oid(value):
    return bool(immutable_pin(value))


def stamp(value, label="run"):
    if isinstance(value, str) and re.fullmatch(r"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ", value):
        try:
            return datetime.fromisoformat(value)
        except ValueError:
            pass
    raise Unverifiable("GitHub", f"Missing or invalid {label} timestamp; use the manual review procedure.")


def same_repo(row, identity, name=None):
    return (positive_id(row.get("id")) and row["id"] == identity and
            (name is None or isinstance(row.get("full_name"), str) and row["full_name"].lower() == name))


def refusal_detail(code, reply):
    message = reply.get("message") if isinstance(reply, dict) else None
    return f"HTTP {code}: {message[:400]}" if isinstance(message, str) and message else f"HTTP {code}"


def access_or_validation_action(code, detail, operation):
    lowered = detail.lower()
    if code == 429 or "rate limit" in lowered:
        return "Check the GitHub API rate limit before proceeding."
    denied = ("resource not accessible", "insufficient permission", "permission denied", "must have write access")
    if code in (401, 404) or (code == 403 and any(reason in lowered for reason in denied)):
        return f"Verify GitHub access for {operation} on this repository."
    if code in (400, 422):
        return f"Inspect GitHub's validation message for {operation}."
    return None


def refresh_policy_ref(reader, policy):
    # Validate the policy branch and origin before a single-ref fetch. The worker keeps
    # running the initial checkout; only the committed policy reader sees the new objects.
    _, tracking, _ = reader.select(policy)
    repo = reader.repo(policy.repo)
    token = os.environ.get("GH_TOKEN")
    evidence(token, "workflow", "The worker token is unavailable; use the manual review procedure.")
    auth = base64.b64encode(f"x-access-token:{token}".encode()).decode("ascii")
    env = dict(PATH=os.defpath, HOME=str(reader.work), GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_NOSYSTEM="1",
               GIT_ALLOW_PROTOCOL="https", GIT_TERMINAL_PROMPT="0", GIT_CONFIG_COUNT="1",
               GIT_CONFIG_KEY_0="http.https://github.com/.extraheader", GIT_CONFIG_VALUE_0=f"Authorization: Basic {auth}")
    try:
        subprocess.run(["git", "-C", reader.root, "-c", "credential.helper=", "-c", "http.followRedirects=false",
                        "-c", f"core.hooksPath={os.devnull}", "fetch", "--quiet", "--depth=1", "--no-tags",
                        "--no-recurse-submodules", "--no-auto-maintenance", "--no-write-fetch-head", "--refmap=",
                        "--", f"https://github.com/{repo}.git", f"+refs/heads/{policy.policy_ref}:{tracking}"],
                       env=env, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                       timeout=15, check=True)
    except (OSError, subprocess.SubprocessError) as exc:
        raise Unverifiable(tracking, "Cannot read the protected policy ref; verify the worker's read access "
                           "or use the manual review procedure on the same head.") from exc


class Delivery(GitHub):
    def __init__(self, plan, transport, write_transport=None):
        super().__init__(plan, transport)
        self.write_transport = write_transport or (lambda: transport)
        self.repo_id = plan["github"]["repository_id"]
        self.runs = f"{self.repo_endpoint}/actions/runs"

    def pull(self, number, expected=None, pr_id=None):
        endpoint = f"{self.repo_endpoint}/pulls/{number}"
        row, _ = self.get(endpoint)
        evidence(isinstance(row, dict) and positive_id(row.get("id")) and
                 same_repo(object_at(object_at(row, "base"), "repo"), self.repo_id, self.repo) and
                 (pr_id is None or row["id"] == pr_id), endpoint, "PR identity is unavailable; open the PR in GitHub.")
        state, _ = pull_state(row, self.repo, self.repo_id, number)
        evidence(row["base"].get("ref") == self.plan["branch"], endpoint,
                 "PR targets a different branch; obtain a new review binding for that target.")
        head = object_at(row, "head").get("sha")
        evidence(oid(head) and (expected is None or head == expected), endpoint,
                 f"PR head no longer binds to {expected}; obtain evidence for the current head.")
        return endpoint, row, state

    def tip(self):
        row, _ = self.get(self.branch_endpoint)
        tip = object_at(row, "commit").get("sha")
        evidence(isinstance(row, dict) and row.get("name") == self.plan["branch"] and oid(tip),
                 self.branch_endpoint, "Live target tip is unavailable; read the branch in GitHub.")
        return tip

    def request(self, method, endpoint, payload=None):
        # A call is issued once. An absent, malformed or failed response is reconciled by reads.
        if payload is None:
            status, raw = self.transport(method, endpoint)
        else:
            status, raw = self.transport(method, endpoint, canonical(payload).encode("ascii"))
        code, headers, body = http_response(raw, endpoint, status)
        evidence(not (200 <= code < 300 and status), endpoint, "GitHub response was interrupted.")
        return code, json_response(headers, body, endpoint) if body else {}

    def submit(self, method, endpoint, payload=None):
        # A fresh phase has its own total budget; a 15-second write timeout still
        # leaves time for readback. The submission itself is issued once.
        self.transport = self.write_transport()
        self.calls = 0
        try:
            return self.request(method, endpoint, payload)
        except Unverifiable:
            return None, {}

    def registration(self):
        """Only identify W here; the Actions worker has no ruleset-administration permission."""
        self.records = {}
        repository, branch = self.binding(None)
        applied = self.applied_rules()
        desired = self.plan["github"]["recorded_review"]
        rule_id = self.plan["github"]["rulesets"]["recorded_review"]
        source_id = self.workflow_source(repository)
        identity = (rule_id, "Organization", self.owner)
        workflow_rules = [rule["parameters"] for rule in applied.get(identity, ()) if rule["type"] == "workflows"]
        evidence(len(workflow_rules) == 1, self.branch_rules,
                 "Expected one active recorded-review workflow rule; inspect the effective review registration.")
        files = workflow_rules[0]["workflows"]
        evidence(len(files) == 1 and workflow_matches(files[0], desired, source_id), self.branch_rules,
                 "Recorded-review registration changed; inspect the active source, path and pin.")
        return branch["tip"], identity, source_id

    def association(self, run, endpoint):
        rows = run.get("pull_requests") if isinstance(run, dict) else None
        evidence(isinstance(rows, list) and len(rows) == 1, endpoint,
                 "Run has no unique PR association; select the registered run manually.")
        row = rows[0]
        head, base = object_at(row, "head"), object_at(row, "base")
        # Host associations can change after the run. Its own head SHA must still agree.
        evidence(same_repo(object_at(run, "repository"), self.repo_id, self.repo) and
                 same_repo(object_at(base, "repo"), self.repo_id) and
                 same_repo(object_at(head, "repo"), self.repo_id) and
                 same_repo(object_at(run, "head_repository"), self.repo_id, self.repo), endpoint,
                 "Fork or unavailable run repository binding; use the manual review procedure.")
        evidence(positive_id(row.get("id")) and positive_id(row.get("number")) and
                 oid(head.get("sha")) and oid(base.get("sha")) and
                 run.get("head_sha") == head["sha"] and run.get("head_branch") == head.get("ref") and
                 isinstance(head.get("ref"), str) and isinstance(base.get("ref"), str),
                 endpoint, "Run has no exact PR/head/branch binding; select the registered run manually.")
        return row["number"], row["id"], head["sha"], head["ref"], base["ref"]

    def signal(self, wake):
        run_id = wake.get("id")
        evidence(positive_id(run_id), "workflow", "Review wake has no host run ID.")
        endpoint = f"{self.runs}/{run_id}"
        row, _ = self.get(endpoint)
        evidence(isinstance(row, dict) and positive_id(row.get("id")) and row["id"] == run_id and
                 row.get("event") == "pull_request_review" and row.get("path") == SIGNAL_PATH and
                 row.get("status") == "completed" and row.get("conclusion") == "success", endpoint,
                 "No completed review signal at the installed path; use the manual review procedure.")
        subject = self.association(row, endpoint)
        evidence(self.association(wake, "workflow_run") == subject, endpoint,
                 "Review wake and live signal differ; inspect the current PR.")
        received = stamp(row.get("created_at"), "signal creation")
        evidence(stamp(wake.get("created_at"), "signal creation") == received, endpoint,
                 "Review signal creation timestamps disagree; use the manual review procedure.")
        return subject, received

    def review_runs(self, subject, opened, run_creation):
        number, pr_id, head, _, target = subject
        endpoint = f"{self.runs}?event=pull_request&head_sha={head}&per_page={RUN_LIMIT}"
        found, headers = self.get(endpoint)
        rows = found.get("workflow_runs") if isinstance(found, dict) else None
        total = found.get("total_count") if isinstance(found, dict) else None
        evidence(isinstance(rows, list) and type(total) is int and len(rows) == total < RUN_LIMIT and
                 not headers.get(b"link") and all(isinstance(row, dict) and positive_id(row.get("id")) and
                     isinstance(row.get("node_id"), str) and row["node_id"] and
                     row.get("event") == "pull_request" and row.get("head_sha") == head for row in rows) and
                 len({row["id"] for row in rows}) == total and len({row["node_id"] for row in rows}) == total,
                 endpoint, "Incomplete or inconsistent exact-head run inventory; inspect GitHub Actions.")
        evidence(rows, endpoint, f"No review run found on {head}; inspect the PR's required workflows.")
        owner, name = self.repo.split("/")
        variables = dict(ids=[row["node_id"] for row in rows], owner=owner, name=name, number=number)
        code, data = self.request("POST", "/graphql", dict(query=RUN_FILE_QUERY, variables=variables))
        result = object_at(data, "data")
        nodes = result.get("nodes")
        evidence(code == 200 and isinstance(data, dict) and "errors" not in data and
                 isinstance(nodes, list) and len(nodes) == len(rows),
                 endpoint, "Cannot read executed workflow files; select the registered run manually.")
        repository = object_at(result, "repository")
        pr = object_at(repository, "pullRequest")
        evidence(isinstance(repository.get("nameWithOwner"), str) and repository["nameWithOwner"].lower() == self.repo and
                 positive_id(pr.get("number")) and pr["number"] == number and
                 pr.get("headRefOid") == head and pr.get("baseRefName") == target, endpoint,
                 "GraphQL PR, head or target does not bind to the review signal; use the manual review procedure.")
        evidence(stamp(pr.get("createdAt"), "PR creation") == opened, endpoint,
                 "PR creation timestamps disagree; use the manual review procedure.")
        # A retarget can rewrite even a matching Actions association. Only an empty
        # filtered page with no continuation establishes that no retarget was observed.
        timeline = object_at(pr, "timelineItems")
        changes, page = timeline.get("nodes"), object_at(timeline, "pageInfo")
        if isinstance(changes, list) and changes:
            raise Unverifiable(endpoint, f"PR #{number} was retargeted; use the manual review procedure.")
        evidence(changes == [] and page.get("hasNextPage") is False and page.get("hasPreviousPage") is False,
                 endpoint, f"PR #{number} retarget history is unavailable; use the manual review procedure.")
        desired = self.plan["github"]["recorded_review"]
        prefix = f"https://github.com/{desired['source_repository']}/"
        suffix = f"blob/{desired['sha']}/{desired['path']}"
        bound = []
        for row, node in zip(rows, nodes, strict=True):
            evidence(isinstance(node, dict) and node.get("id") == row["node_id"] and
                     isinstance(node.get("resourcePath"), str) and
                     node["resourcePath"].lower() == f"/{self.repo}/actions/runs/{row['id']}", endpoint,
                     "Cannot identify an executed workflow; select the registered run manually.")
            created = stamp(row.get("created_at"), "run creation")
            evidence(stamp(node.get("createdAt"), "run creation") == created, endpoint,
                     "Workflow run creation timestamps disagree; use the manual review procedure.")
            evidence(run_creation.setdefault(row["id"], created) == created, endpoint,
                     "Workflow run creation timestamp changed; use the manual review procedure.")
            # Associations can be rewritten onto a new PR reusing this head and branch.
            # An attempt started later does not change the original run's creation time.
            if created <= opened:
                continue
            file = object_at(node, "file")
            evidence(isinstance(file.get("path"), str), endpoint,
                     "Cannot identify an executed workflow; select the registered run manually.")
            if file["path"] != desired["path"]:
                continue
            link = file.get("repositoryFileUrl")
            evidence(isinstance(link, str) and link[:len(prefix)].lower() == prefix and link[len(prefix):] == suffix,
                     endpoint,
                     "Cannot prove the executed review workflow's immutable source; select the registered run manually.")
            evidence(self.association(row, endpoint) == subject and positive_id(row.get("run_number")) and
                     positive_id(row.get("workflow_id")) and positive_id(row.get("run_attempt")), endpoint,
                     f"Review run does not bind uniquely to PR #{number} (ID {pr_id}); inspect the PR's required workflow.")
            if not positive_id(node.get("runAttempt")) or node["runAttempt"] != row["run_attempt"]:
                raise Unverifiable(endpoint, "Review attempt changed during the read; inspect the latest attempt.",
                                   "snapshot-changed")
            bound.append(row)
        evidence(bound, endpoint, f"No registered review run created after PR #{number}; "
                 "use the manual review procedure.")
        evidence(len({row["workflow_id"] for row in bound}) == 1 and
                 len({row["run_number"] for row in bound}) == len(bound), endpoint,
                 "No unique registered review workflow history; inspect the PR's required workflow.")
        latest = max(bound, key=lambda row: row["run_number"])
        return {key: latest.get(key) for key in
                ("id", "run_attempt", "run_started_at", "status", "conclusion")}

    def refresh_pull(self, subject, opened):
        number, pr_id, head, head_ref, target = subject
        endpoint, row, state = self.pull(number, head, pr_id)
        evidence(target == self.plan["branch"], endpoint,
                 "The review signal targets a different branch; obtain evidence for the current target.")
        evidence(same_repo(object_at(row["head"], "repo"), self.repo_id, self.repo) and
                 row["head"].get("ref") == head_ref, endpoint,
                 "Fork or changed head branch; use the manual review procedure on the current PR.")
        evidence(state == "open" and type(row.get("draft")) is bool, endpoint,
                 "PR is closed or readiness is unavailable; inspect the PR.")
        evidence(not row["draft"], endpoint, f"PR #{number} is a draft; ask the owner whether to mark it ready.")
        created = stamp(row.get("created_at"), "PR creation")
        evidence(opened is None or created == opened, endpoint,
                 "PR creation timestamp changed; use the manual review procedure.")
        return created

    def covered(self, run, received):
        if run.get("status") != "completed" or stamp(run.get("run_started_at")) <= received:
            return False
        run_id, attempt = run["id"], run["run_attempt"]
        # A successful run can carry jobs from prior attempts. Require this attempt's own
        # one-job recipe before treating it as coverage.
        jobs, headers = self.get(f"{self.runs}/{run_id}/attempts/{attempt}/jobs?per_page=2")
        rows = jobs.get("jobs") if isinstance(jobs, dict) else None
        job = rows[0] if isinstance(rows, list) and len(rows) == 1 and isinstance(rows[0], dict) else {}
        return (run.get("conclusion") == "success" and bool(job) and jobs.get("total_count") == 1 and
                not headers.get(b"link") and job.get("run_id") == run_id and job.get("run_attempt") == attempt and
                job.get("name") == "review" and job.get("status") == "completed" and job.get("conclusion") == "success" and
                stamp(job.get("started_at")) > received)


def refresh(load, wake):
    host = load()
    subject, received = host.signal(wake)
    if subject[4] != host.plan["branch"]:
        raise Unverifiable(host.repo_endpoint, "Signal is for another target branch; inspect the current PR.")
    unsettled = Unverifiable(host.branch_endpoint,
                             f"Target, registration or attempt did not settle; re-read the PR on head {subject[2]}.")
    race = unsettled
    moved = False
    opened = None
    run_creation = {}
    for _ in range(ATTEMPT_LIMIT):
        host = load(moved)
        moved = False
        try:
            opened = host.refresh_pull(subject, opened)
            evidence(received > opened, host.repo_endpoint,
                     f"Review signal was not created after PR #{subject[0]}; use the manual review procedure.")
            before = host.registration()
            run = host.review_runs(subject, opened, run_creation)
            covered = host.covered(run, received)
            after = host.registration()
            latest = host.review_runs(subject, opened, run_creation)
            host.refresh_pull(subject, opened)
            if before == after and run == latest:
                moved = host.tip() != before[0]
                if not moved:
                    break
                race = unsettled
        except Unverifiable as exc:
            if exc.finding["code"] not in ("snapshot-changed", "live-binding"):
                raise
            moved = isinstance(exc, PolicyTipChanged)
            race = unsettled if moved else exc
    else:
        raise race
    run_id, attempt = run["id"], run["run_attempt"]
    link = f"https://github.com/{host.repo}/actions/runs/{run_id}/attempts/{attempt}"
    evidence(run.get("status") == "completed", link,
             f"Review attempt {attempt} is still active; wait for it, then check whether it covers the review change.")
    if stamp(run.get("run_started_at")) > received:
        evidence(covered, link,
                 f"Newer review attempt {attempt} has no verified pass; inspect its required review job.")
        return f"COVERED: review attempt {link} started after the review signal."

    code, reply = host.submit("POST", f"{host.runs}/{run_id}/rerun")
    detail = refusal_detail(code, reply) if code in REFUSALS else None
    try:
        latest = host.review_runs(subject, opened, run_creation)
        host.refresh_pull(subject, opened)
        evidence(host.registration() == before, link, "Target or registration changed after the request.")
    except (Unverifiable, Unavailable):
        latest = None
    if detail and latest == run:
        if "too old" in detail.lower():
            action = "Look for a newer registered review run on the same head."
        else:
            action = (access_or_validation_action(code, detail, "review refresh")
                      or "Inspect the refusal in the registered run's Actions page.")
        raise Unverifiable(link, f"GitHub refused review refresh ({detail}). {action}")
    if not detail and latest and latest["id"] == run_id and latest["run_attempt"] == attempt + 1:
        return f"REFRESH OBSERVED: check {link.rsplit('/', 1)[0]}/{attempt + 1} for the current verdict."
    reason = f" ({detail})" if detail else ""
    raise Unverifiable(link, f"Refresh outcome unknown{reason}; read the latest attempt in GitHub before proceeding.")


def land(load, number, head):
    for _ in range(ATTEMPT_LIMIT):
        host = load()
        state, findings, observed = readback(host.plan, host.transport)
        if state != "match":
            detail = "; ".join(f"{row.get('source', 'registration')}: {row['message']}" for row in findings)
            if findings and all(row["code"] == "snapshot-changed" or
                                row["code"] == "live-binding" and row.get("source") == host.branch_endpoint
                                for row in findings):
                continue
            raise Unverifiable(host.branch_rules, f"Required direct gates are not verified ({detail}); inspect "
                               "the registration preview and use the manual pre-merge procedure.")
        evidence(observed["workflow_blob"] and not observed["bypass_actors"] and host.plan["github"]["queue"] is None,
                 host.branch_rules, "Direct landing needs a pinned required workflow, no bypass and no queue; "
                 "use the registered landing procedure.")
        endpoint, before, state = host.pull(number, head)
        if host.tip() == observed["policy_sha"]:
            break
    else:
        if findings and all(row["code"] == "snapshot-changed" for row in findings):
            raise Unverifiable(host.branch_rules, "Registration settings changed during readback; wait for them "
                               f"to settle and re-read the same PR head {head}.")
        raise Unverifiable(host.branch_endpoint, "Check the protected branch binding; if its tip moved, fetch the "
                           f"trusted policy ref and re-read the same PR head {head}.")

    evidence(state == "open", endpoint, "PR is already closed; inspect its landing in GitHub.")
    title, body = before.get("title"), before.get("body")
    evidence(isinstance(title, str) and title and "body" in before and (body is None or isinstance(body, str)),
             endpoint, "PR title or body is unavailable; inspect the PR.")
    code, reply = host.submit("PUT", endpoint + "/merge",
                              dict(sha=head, merge_method="squash", commit_title=title, commit_message=body or ""))
    detail = refusal_detail(code, reply) if code in REFUSALS else None

    next_read = f"Read https://github.com/{host.repo}/pull/{number} before taking further action."
    try:
        _, after, state = host.pull(number, None, before["id"])
        if state == "merged":
            sha = after.get("merge_commit_sha")
            evidence(after["head"]["sha"] == head and oid(sha) and
                     (code != 200 or isinstance(reply, dict) and reply.get("sha") == sha),
                     endpoint, "Merged PR does not match the requested head or returned merge SHA.")
            commit, _ = host.get(f"{host.repo_endpoint}/git/commits/{sha}")
            parents = commit.get("parents") if isinstance(commit, dict) else None
            evidence(isinstance(parents, list) and len(parents) == 1 and commit.get("sha") == sha and
                     isinstance(parents[0], dict) and oid(parents[0].get("sha")) and parents[0]["sha"] != sha,
                     endpoint, "Landing commit does not have one verified parent.")
            return f"LANDED: PR #{number} at {sha}; parent {parents[0]['sha']}."
    except (Unverifiable, Unavailable) as exc:
        reason = f" ({detail})" if detail else ""
        raise Unverifiable(endpoint, f"Landing outcome ambiguous{reason}: {exc} {next_read}") from exc

    if detail:
        if after.get("draft") is True:
            action = "Ask the owner whether to mark this draft ready."
        elif after["head"]["sha"] != head:
            action = f"Check reviews and required evidence on the new head {after['head']['sha']}."
        elif after.get("mergeable") is False and after.get("mergeable_state") == "dirty":
            action = "Resolve the merge conflicts shown in the PR."
        else:
            action = (access_or_validation_action(code, detail, "direct squash")
                      or "Inspect the failing requirement in the PR merge box.")
        raise Unverifiable(endpoint, f"GitHub refused landing ({detail}). {action}")
    raise Unverifiable(endpoint, f"Landing outcome ambiguous. {next_read}")


def main(bash, argv):
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    parser.add_argument("--repo", required=True)
    parser.add_argument("--policy-ref", required=True)
    modes = parser.add_subparsers(dest="mode", required=True)
    landing = modes.add_parser("land", help="explicitly submit one direct squash")
    landing.add_argument("pr", type=int)
    landing.add_argument("--head", required=True)
    modes.add_parser("refresh", help="trusted workflow_run entry point")
    args = parser.parse_args(argv)
    directory = Path(__file__).absolute().parent
    try:
        policy = onboarding_options(["--repo", args.repo, "--policy-ref", args.policy_ref, "--require-v2"])
        gh = shutil.which("gh")
        evidence(gh, "runtime", "Install GitHub CLI to read the host.")
        transport = GhTransport(gh)

        def load(moved=False):
            with tempfile.TemporaryDirectory(prefix="prdkit-review-delivery-") as work:
                reader = CommittedPolicy(bash, directory, Path(work))
                if moved:
                    refresh_policy_ref(reader, policy)
                return Delivery(build_plan(reader, policy), transport, lambda: GhTransport(gh, WRITE_BUDGET))

        if args.mode == "land":
            evidence(positive_id(args.pr) and oid(args.head), "options", "Pass a PR number and a full expected head SHA.")
            print(land(load, args.pr, args.head))
        else:
            evidence(os.environ.get("GITHUB_EVENT_NAME") == "workflow_run" and
                     os.environ.get("GITHUB_REPOSITORY", "").lower() == args.repo.lower() and
                     os.environ.get("GITHUB_REF") == f"refs/heads/{args.policy_ref}", "workflow",
                     "Run refresh only from the trusted default-branch workflow.")
            with Path(os.environ["GITHUB_EVENT_PATH"]).open("rb") as event:
                raw = event.read(1024 * 1024 + 1)
            evidence(len(raw) <= 1024 * 1024, "workflow", "Review wake exceeds the event size limit.")
            wake = json.loads(raw, object_pairs_hook=unique_object, parse_constant=invalid_constant)
            evidence(isinstance(wake, dict) and wake.get("action") == "completed",
                     "workflow", "No completed review wake; inspect workflow_run in GitHub.")
            print(refresh(load, object_at(wake, "workflow_run")))
        return 0
    except (Invalid, Unavailable, Unverifiable, OSError, ValueError, RecursionError, KeyError) as exc:
        source = exc.finding.get("source") if isinstance(exc, (Invalid, Unverifiable)) else None
        detail = f"{source}: {exc}" if source else str(exc)
        message = "".join(char if char.isprintable() else ascii(char)[1:-1] for char in detail)
        print(f"HOLD: {message}", file=sys.stderr)
    except NotConfigured:
        print("HOLD: No committed v2 onboarding declaration; use the manual review procedure.", file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1], sys.argv[2:]))
