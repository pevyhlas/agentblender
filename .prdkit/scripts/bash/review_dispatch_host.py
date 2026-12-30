"""Read-only GitHub observations for dispatch from a trusted, complete checkout."""

import json
import os
from pathlib import Path
import subprocess

import review_merge
from review_merge_equivalence import oid
from multi_repo_github import Unavailable, bounded
from review_check_map import CONFIG, changed_paths, parse_map, positive_id, require, unique_object, valid_name
from review_checks import evaluate, github_api
from review_onboarding import CommittedPolicy, ORIGIN
from review_path_policy import invalid_constant
from spec_topology import slug


SCRIPTS = Path(__file__).resolve().parent
QUERY = """query Dispatch($owner:String!, $name:String!, $number:Int!) {
  repository(owner:$owner, name:$name) {
    id nameWithOwner defaultBranchRef { name target { oid } }
    pullRequest(number:$number) {
      id number state title isCrossRepository headRepository { id nameWithOwner }
      author { ... on User { databaseId } ... on Bot { databaseId } }
      headRefName headRefOid headRef { name target { oid } }
      baseRefName baseRefOid baseRef { name target { oid } }
      labels(first:100) { totalCount nodes { name } pageInfo { hasNextPage } }
    }
  }
}"""


def _pull(repo, number):
    owner, name = repo.split("/")
    try:
        reply = github_api("graphql", "-f", f"query={QUERY}", "-f", f"owner={owner}",
                           "-f", f"name={name}", "-F", f"number={number}")
    except (OSError, subprocess.SubprocessError, ValueError, RecursionError) as exc:
        raise ValueError(f"Cannot read {repo}#{number}; check gh access and retry.") from exc
    require(isinstance(reply, dict) and "errors" not in reply, "GitHub query failed; check PR read access.")
    project = reply["data"]["repository"]
    pr = project["pullRequest"]
    source = pr["headRepository"]
    require(valid_name(project["id"]) and slug(project["nameWithOwner"])
            and project["nameWithOwner"].lower() == repo.lower()
            and pr["isCrossRepository"] is False and source["id"] == project["id"]
            and source["nameWithOwner"] == project["nameWithOwner"],
            "Dispatch requires a same-repository PR on the requested GitHub repository.")
    require(valid_name(pr["id"]) and positive_id(pr["number"]) and pr["number"] == number
            and pr["state"] == "OPEN", f"Verify that {repo}#{number} is the requested open PR.")
    author = pr.get("author")
    require(isinstance(author, dict) and author.keys() == {"databaseId"}
            and positive_id(author["databaseId"]) and author["databaseId"] < 2**53,
            "Cannot identify one PR author account; verify the GitHub user or bot database ID.")
    default = project["defaultBranchRef"]
    require(valid_name(default["name"]) and oid(default["target"]["oid"]) and valid_name(pr["title"]),
            "Cannot bind the default branch or PR title; verify both in GitHub.")
    # GitHub can retain the PR's stored names and OIDs after a branch is deleted.
    for key in ("headRef", "baseRef"):
        ref = pr[key]
        require(isinstance(ref, dict) and valid_name(ref["name"]) and ref["name"] == pr[key + "Name"]
                and oid(ref["target"]["oid"]) and ref["target"]["oid"] == pr[key + "Oid"],
                f"Missing or changed GitHub {key}; verify the live branch and retry.")
    page = pr["labels"]
    require(isinstance(page["nodes"], list) and type(page["totalCount"]) is int
            and len(page["nodes"]) == page["totalCount"] <= 100 and page["pageInfo"]["hasNextPage"] is False,
            "Incomplete GitHub labels; dispatch needs all labels in one page (up to 100).")
    labels = [node["name"] for node in page["nodes"]]
    require(all(map(valid_name, labels)) and len({label.casefold() for label in labels}) == len(labels),
            "Malformed or ambiguous labels; verify the PR labels in GitHub.")
    return default["name"], dict(repo=repo, number=number, pr_id=pr["id"], author_id=author["databaseId"],
                                 branch=pr["headRefName"], head=pr["headRefOid"],
                                 base_ref=pr["baseRefName"], target=pr["baseRefOid"],
                                 policy=default["target"]["oid"], title=pr["title"], labels=sorted(labels))


def _binding(repo, number):
    require(isinstance(repo, str) and slug(repo), "Supply an explicit github.com OWNER/NAME.")
    require(positive_id(number) and number <= 999999999, "Supply a positive PR number (1–999999999).")
    try:
        reader = CommittedPolicy("bash", SCRIPTS, None)
        reader.repo(repo)
        require(reader.git("rev-parse", "--is-shallow-repository").stdout == b"false\n",
                "Dispatch requires complete history; use a full checkout.")
        default, pr = _pull(repo, number)
        _, policy = reader.remote(default)
    except (KeyError, TypeError) as exc:
        raise ValueError("Incomplete GitHub response; verify the PR, repositories, refs and labels.") from exc
    except OSError as exc:
        raise ValueError("Cannot verify origin; check Git and Bash in the trusted checkout.") from exc
    url, live_policy, base, target, head = review_merge.tips(pr["branch"], pr["base_ref"])
    origin = ORIGIN.fullmatch(url.decode().removesuffix("\n"))
    require(origin and origin[1].removesuffix(".git").lower() == repo.lower(),
            "Origin changed; verify the checkout and retry.")
    require(policy == live_policy == pr["policy"], "Default policy tip changed; fetch origin and re-evaluate.")
    require((base, target, head) == (pr["base_ref"], pr["target"], pr["head"]),
            "PR head or target disagrees with origin; fetch origin and re-evaluate.")
    return pr


def snapshot(repo, number):
    """Bind the existing pr-state check inventory to the observed open PR and both tips."""
    pr = _binding(repo, number)
    command = ["bash", str(SCRIPTS / "pr-state.sh"), "--repo", repo, str(number)]
    try:
        state = json.loads(bounded(command, deadline=120).decode("utf-8"),
                           object_pairs_hook=unique_object, parse_constant=invalid_constant)
    except (Unavailable, OSError, ValueError, RecursionError) as exc:
        raise ValueError(f"Cannot read check evidence; run pr-state.sh --repo {repo} {number} and retry.") from exc
    require(isinstance(state, dict) and state.get("repo") == repo and positive_id(state.get("number"))
            and state["number"] == number and state.get("state") == "OPEN" and state.get("head_sha") == pr["head"]
            and state.get("base_ref") == pr["base_ref"] and state.get("base_sha") == pr["target"],
            "pr-state.sh observed a different PR, head or target; refresh and re-evaluate.")
    require(isinstance(state.get("required_checks"), list) and valid_name(state.get("fetched_at")),
            "Missing pr-state.sh checks or observation time; retry the snapshot.")
    return dict(pr, required_checks=state["required_checks"], fetched_at=state["fetched_at"])


def path_checks(live, base):
    """Observe v2 checks for the coordinator's unique merge base and exact PR head."""
    require(isinstance(live, dict) and isinstance(live.get("repo"), str) and slug(live["repo"])
            and all(map(oid, (base, live.get("head"), live.get("policy")))),
            "Path checks require a GitHub repository and pinned policy, merge base and head.")
    reader = CommittedPolicy("bash", SCRIPTS, None)
    raw = reader.blob(live["policy"], CONFIG)
    if raw is None:
        return []
    rules, apps = parse_map(raw)
    if apps is None:
        return []
    paths = changed_paths(reader.root, base, live["head"], context="path checks")
    observations = evaluate(rules, apps, sorted(map(os.fsdecode, paths)), live["repo"], live["head"])
    return [row for row, _ in observations]


def confirm(snapshot):
    """Raise on a raced binding before sealing; checks remain a timestamped observation."""
    require(isinstance(snapshot, dict), "Supply the original dispatch snapshot.")
    current = _binding(snapshot.get("repo"), snapshot.get("number"))
    for key, value in current.items():
        require(snapshot.get(key) == value, f"PR {key} changed; take a new snapshot and re-evaluate.")
