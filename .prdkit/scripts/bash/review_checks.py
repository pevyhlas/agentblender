"""GitHub exact-head check acquisition and enforcement for the native gate."""

import json
import os
from pathlib import Path
import re
import subprocess
import sys


# The gate starts Python in isolated mode; explicitly load the installed sibling.
sys.path.insert(0, str(Path(__file__).resolve().parent))
from review_check_map import changed_paths, names_for_path, parse_map, positive_id, require, unique_object, valid_app_id, valid_name
sys.path.pop(0)


ACTIONS_APP = 15368
STATUS = {"REQUESTED", "QUEUED", "IN_PROGRESS", "COMPLETED", "WAITING", "PENDING"}
SHA = re.compile(r"[0-9a-f]{40}")
PAGES_ERROR = "Incomplete or inconsistent GitHub check pages"
SUITES = """query PrdkitPathCheckSuites($owner:String!, $name:String!, $head:GitObjectID!, $endCursor:String) {
  repository(owner:$owner,name:$name) { nameWithOwner object(oid:$head) { ... on Commit {
    oid checkSuites(first:100,after:$endCursor) { totalCount nodes { id app { databaseId } }
      pageInfo { hasNextPage endCursor } }
  } } }
}"""
RUNS = """query PrdkitPathCheckRuns($suite:ID!, $endCursor:String) {
  node(id:$suite) { ... on CheckSuite {
    id app { databaseId } commit { oid } repository { nameWithOwner }
    checkRuns(first:100,after:$endCursor,filterBy:{checkType:ALL}) {
      totalCount nodes { id databaseId name status conclusion } pageInfo { hasNextPage endCursor }
    }
  } }
}"""
WORKFLOW = """query PrdkitPathCheckWorkflow($suite:ID!) {
  node(id:$suite) { ... on CheckSuite { id workflowRun { resourcePath } } }
}"""


def github_api(*args):
    command = ["gh", "api", "--hostname", "github.com", *args]
    page = subprocess.run(command, stdin=subprocess.DEVNULL, capture_output=True, check=False, timeout=30)
    require(page.returncode == 0, "GitHub API request failed")
    return json.loads(page.stdout.decode("utf-8"), object_pairs_hook=unique_object)


def graphql(query, fields, api=github_api):
    args = ["graphql", "-f", f"query={query}"]
    for name, value in fields.items():
        args.extend(("-f", f"{name}={value}"))
    response = api(*args)
    require(isinstance(response, dict) and response.get("errors", []) == [], "GitHub API returned errors")
    return response["data"]


def check_head(oid, head):
    require(isinstance(oid, str) and SHA.fullmatch(oid), "missing commit identity")
    require(oid == head, "stale head in GitHub check evidence")


def pages(get_page):
    """Read one connection, rejecting count changes, repeated nodes and non-advancing cursors."""
    cursor = None
    total = None
    seen_cursors = set()
    seen_nodes = set()
    while True:
        page = get_page({"endCursor": cursor} if cursor is not None else {})
        count, nodes, info = page["totalCount"], page["nodes"], page["pageInfo"]
        more, cursor = info["hasNextPage"], info["endCursor"]
        require(type(count) is int and count >= 0 and (total is None or total == count), "bad page count")
        total = count
        require(isinstance(nodes, list) and len(nodes) <= 100 and type(more) is bool, "malformed page")
        require(cursor is None or (valid_name(cursor) and cursor not in seen_cursors), "bad page cursor")
        if cursor is not None:
            seen_cursors.add(cursor)
        for node in nodes:
            identity = node["id"]
            require(valid_name(identity) and identity not in seen_nodes, "missing or repeated node")
            seen_nodes.add(identity)
            yield node
        if not more:
            require(len(seen_nodes) == total, "truncated connection")
            return
        require(nodes and cursor is not None and len(seen_nodes) < total, "non-advancing page")


def check_runs(repo, head, api=github_api):
    owner, name = repo.split("/")

    def suites_page(cursor):
        repository = graphql(SUITES, dict(owner=owner, name=name, head=head, **cursor), api)["repository"]
        require(repository["nameWithOwner"].lower() == repo.lower(), "repository changed")
        commit = repository["object"]
        check_head(commit["oid"], head)
        return commit["checkSuites"]

    def runs_page(suite, app, cursor):
        node = graphql(RUNS, dict(suite=suite, **cursor), api)["node"]
        check_head(node["commit"]["oid"], head)
        require(node["id"] == suite and node["repository"]["nameWithOwner"].lower() == repo.lower()
                and valid_app_id(node["app"]["databaseId"]) and node["app"]["databaseId"] == app,
                "check suite identity or publisher changed")
        return node["checkRuns"]

    node_ids = set()
    run_ids = set()
    try:
        for suite in pages(suites_page):
            app = suite["app"]["databaseId"]
            require(valid_app_id(app), "missing or invalid check suite publisher")
            for run in pages(lambda cursor: runs_page(suite["id"], app, cursor)):
                node_id, run_id = run["id"], run["databaseId"]
                require(positive_id(run_id) and run_id not in run_ids and node_id not in node_ids,
                        "missing or repeated check run identity")
                require(valid_name(run["name"]) and run["status"] in STATUS and
                        (run["conclusion"] is None or valid_name(run["conclusion"])), "malformed check run")
                run_ids.add(run_id)
                node_ids.add(node_id)
                yield suite["id"], app, run
    except (KeyError, TypeError, AttributeError, OSError, RecursionError, subprocess.TimeoutExpired) as exc:
        raise ValueError(PAGES_ERROR) from exc
    except ValueError as exc:
        raise ValueError(f"{PAGES_ERROR}: {exc}") from exc


def workflow_run_id(repo, suite, api=github_api):
    node = graphql(WORKFLOW, {"suite": suite}, api)["node"]
    require(node["id"] == suite, "check suite identity changed")
    # WorkflowRun.databaseId is a GraphQL Int; current workflow run IDs exceed its range.
    repo_path = re.escape(repo.lower())
    workflow = re.fullmatch(rf"/{repo_path}/actions/runs/([1-9][0-9]*)",
                            node["workflowRun"]["resourcePath"].lower())
    require(workflow is not None, "invalid workflow run path")
    return int(workflow[1])


def workflow_jobs(repo, run_id, api=github_api):
    endpoint = f"repos/{repo}/actions/runs/{run_id}/jobs?filter=all&per_page=100"
    job_pages = api("--paginate", "--slurp", endpoint)
    require(isinstance(job_pages, list) and job_pages, "missing jobs pages")
    total = job_pages[0]["total_count"]
    require(type(total) is int and total >= 0, "invalid jobs count")
    repo_path = re.escape(repo.lower())
    check_url = re.compile(rf"https://api\.github\.com/repos/{repo_path}/check-runs/([1-9][0-9]*)")
    job_ids = set()
    jobs = {}
    for page in job_pages:
        require(type(page["total_count"]) is int and page["total_count"] == total
                and isinstance(page["jobs"], list), "inconsistent jobs page")
        for job in page["jobs"]:
            job_id, attempt = job["id"], job["run_attempt"]
            require(positive_id(job["run_id"]) and job["run_id"] == run_id
                    and positive_id(job_id) and job_id not in job_ids
                    and positive_id(attempt), "inconsistent job identity or attempt")
            check = check_url.fullmatch(job["check_run_url"].lower())
            require(check is not None and int(check[1]) not in jobs, "invalid or repeated check run URL")
            job_ids.add(job_id)
            jobs[int(check[1])] = job
    require(len(jobs) == total, "incomplete jobs listing")
    return jobs


def workflow_attempts(repo, suite):
    """Map check-run IDs to attempts using the complete jobs listing, or return no evidence."""
    try:
        return {check: job["run_attempt"] for check, job in workflow_jobs(repo, workflow_run_id(repo, suite)).items()}
    except (ValueError, KeyError, TypeError, AttributeError, OSError, RecursionError, subprocess.TimeoutExpired):
        return {}


def evaluate(rules, apps, paths, repo, head):
    needed = {}
    for path in paths:
        for name in names_for_path(rules, path):
            # Keep JSON valid even for Git paths whose bytes are not UTF-8.
            shown = path.encode("utf-8", "backslashreplace").decode("utf-8")
            needed.setdefault(name, []).append(shown)

    seen = set()
    latest = {}
    required_runs = {name: {} for name in needed}
    if repo and apps:
        for suite, app, run in check_runs(repo, head):
            name = run["name"]
            if name not in apps:
                continue
            seen.add(name)
            if app == apps[name]:
                if name in required_runs:
                    required_runs[name].setdefault(suite, []).append(run)
                # GitHub assigns each created run its own increasing database ID.
                if name not in latest or run["databaseId"] > latest[name]["databaseId"]:
                    latest[name] = run
    attempts_by_suite = {}
    for name in sorted(needed.keys() | latest.keys()):
        run = latest.get(name)
        suites = required_runs.get(name, {})
        ambiguous = len(suites) > 1
        if len(suites) == 1:
            suite, matches = next(iter(suites.items()))
            if len(matches) > 1:
                ambiguous = True
                if apps[name] == ACTIONS_APP:
                    if suite not in attempts_by_suite:
                        attempts_by_suite[suite] = workflow_attempts(repo, suite)
                    attempts = attempts_by_suite[suite]
                    by_attempt = {attempts.get(match["databaseId"]): match for match in matches}
                    if None not in by_attempt and len(by_attempt) == len(matches):
                        run = by_attempt[max(by_attempt)]
                        ambiguous = False
        detail = ""
        if not repo:
            state = "not checked"
        elif ambiguous:
            state = "ambiguous binding"
            count = sum(map(len, suites.values()))
            scope = "in one check suite" if len(suites) == 1 else f"across {len(suites)} check suites"
            detail = f" ({count} check runs {scope})"
        elif run is None:
            state = "wrong publisher" if name in seen else "not started"
        elif run["status"] != "COMPLETED":
            state = "not finished"
        else:
            state = "success" if run["conclusion"] == "SUCCESS" else "failed"
        yield dict(name=name, app=apps[name], state=state, paths=needed.get(name, [])), detail


def gate(root, start, head, repo, work):
    rules, apps = parse_map((work / "path-check-config").read_bytes())
    if apps is None:
        return
    rows = []
    lines = []
    problems = []
    paths = sorted(map(os.fsdecode, changed_paths(root, start, head, context="path checks")))
    for row, detail in evaluate(rules, apps, paths, repo, head):
        rows.append(row)
        label = "Path check {name} (app:{app}): {state}".format(**row) + detail
        lines.append(f"{label} — paths: {json.dumps(row['paths'])}")
        if row["state"] not in {"success", "not checked"}:
            problems.append(f"{label} on {head}")
    (work / "path-checks.json").write_text(json.dumps(rows, separators=(",", ":")) + "\n", encoding="ascii")
    (work / "path-checks-text").write_text("".join(f"{line}\n" for line in lines), encoding="utf-8")
    (work / "path-checks-problems").write_text("".join(f"{line}\n" for line in problems), encoding="utf-8")


if __name__ == "__main__":
    if sys.version_info < (3, 11):
        sys.exit("Path checks require Python 3.11 or newer")
    root, start, head, repo, directory = sys.argv[1:]
    try:
        gate(root, start, head, repo, Path(directory))
    except (ValueError, OSError) as exc:
        sys.exit(str(exc))
