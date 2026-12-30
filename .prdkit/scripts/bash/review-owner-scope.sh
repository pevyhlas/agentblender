#!/usr/bin/env bash
# Optional, read-only decision trace for direct deliveries on the protected default.
#
# Invariants:
# Only an explicit owner review of the admitted tree plus independent exact-head
# fit for each removal can explain coverage. Never issue or modify a gate verdict.
#
# Threat model:
# Trust the running adapter, Git, gh and project protection setup. Treat candidate
# text, PR descriptions, incomplete observations and prior structural passes as
# insufficient. Reviewers, not this adapter, judge meaning and off-host restrictions.
set -euo pipefail
# Keep the established installer mapping. Only the trusted adapter directory
# supplies modules and the report linter. FD 3 holds the native approval replay.
scripts="$(CDPATH='' cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
exec python3 -IB -X utf8 - "$scripts" "$@" 3<&0 <<'PY'

from datetime import date, datetime, timezone
import json
from pathlib import Path
import re
import subprocess
import sys

SCRIPTS = Path(sys.argv.pop(1))
sys.path.insert(0, str(SCRIPTS))
import record_signals
from review_check_map import changed_paths, glob_matches, positive_id, unique_object
from review_merge import governance, local_reader
from review_merge_equivalence import CHANGE_ID
from review_path_policy import (decision_bounds, decision_parent, decision_scope,
                                decision_shell, decision_tasks)


class Gap(ValueError):
    pass


def need(condition, reason):
    if not condition:
        raise Gap(reason)


# One bounded snapshot, repeated after verification. Never infer absence from a
# truncated connection. Commit aliases come only from full local object IDs.
QUERY = """
query PrdkitOwnerScope($owner:String!, $name:String!, $number:Int!, $branch:String!) {
  repository(owner:$owner,name:$name) {
    nameWithOwner defaultBranchRef { name target { oid }
      branchProtectionRule { requiresApprovingReviews isAdminEnforced allowsForcePushes
        allowsDeletions bypassPullRequestAllowances(first:1) { totalCount } } }
    current:pullRequest(number:$number) { ...Proof }
    open:pullRequests(states:OPEN,baseRefName:$branch,first:20) {
      totalCount nodes { number headRefOid files(first:100) { totalCount nodes { path changeType } } } }
    HISTORY
  }
}
fragment Proof on PullRequest {
  number state body baseRefName headRefName headRefOid headRepository { nameWithOwner }
  mergedAt mergeCommit { oid } author { ...ActorID }
  commits(first:25) { totalCount nodes { commit { oid tree { oid }
    authors(first:5) { totalCount nodes { user { databaseId } } } } } }
  reviews(first:50) { totalCount nodes { fullDatabaseId state submittedAt lastEditedAt
    body commit { oid } author { ...ActorID } } }
}
fragment ActorID on Actor { __typename ... on User { databaseId } ... on Bot { databaseId } }
"""


def snapshot(repo, number, branch, history):
    aliases = [f'm{i}:object(oid:"{oid}")' + """ { ... on Commit {
        oid associatedPullRequests(first:2) { totalCount nodes { ...Proof } } } }"""
               for i, oid in enumerate(history)]
    owner, name = repo.split("/")
    response = subprocess.run(
        ["gh", "api", "graphql", "--hostname", "github.com",
         "-f", "query=" + QUERY.replace("HISTORY", "\n".join(aliases)),
         "-f", f"owner={owner}", "-f", f"name={name}", "-F", f"number={number}",
         "-f", f"branch={branch}"], check=True, stdout=subprocess.PIPE, timeout=20)
    data = json.loads(response.stdout, object_pairs_hook=unique_object)
    need(data.get("errors", []) == [], "host-query-errors")
    return data["data"]["repository"]


def nodes(connection):
    items = connection["nodes"]
    need(isinstance(items, list) and type(connection["totalCount"]) is int
         and len(items) == connection["totalCount"], "incomplete-host-inventory")
    return items


def identity(actor):
    kind, number = actor["__typename"].lower(), actor["databaseId"]
    need(kind in ("bot", "user") and positive_id(number), "unidentified-account")
    return f"{kind}:{number}"


def timestamp(value):
    parsed = datetime.strptime(value, "%Y-%m-%dT%H:%M:%SZ")
    need(parsed.strftime("%Y-%m-%dT%H:%M:%SZ") == value, "invalid-time")
    return parsed.replace(tzinfo=timezone.utc)


def check_fit(body, verdict, bash, work, rigor, target, head):
    """Lint the actual report, then reconcile its verdict and scope with the marker."""
    need("\r" not in body and "\0" not in body and body, "invalid-fit-report")
    report = Path(work) / "scope-fit.md"
    report.write_bytes((body if body.endswith("\n") else body + "\n").encode())
    lint = subprocess.run([bash, SCRIPTS / "review-report.sh", "lint", "--strict", "--rigor", rigor, report],
                          stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, timeout=10)
    need(lint.returncode == 0 and not lint.stdout, "invalid-fit-report")
    lines = body.removesuffix("\n").split("\n")
    if lines[0] == "# Review report":
        need(lines[2:5] == ["Reviewer: spec-fit", f"Base: {target}", f"Head: {head}"], "wrong-fit-stamps")
        lines = lines[9:]
    positive = verdict == "covered"
    need(lines[0] == "Lens: spec-fit" and lines[-2] == ("Verdict: PASS" if positive else "Verdict: FAIL"),
         "inconsistent-fit-verdict")
    fields = ("Lens:", "Mapped share:", "Acceptance evidence:", "Deviations:", "Unmapped change:",
              "Unsupported claim:", "Verdict:", "Counts:")
    if positive:
        need(all(sum(line.startswith(label) for line in lines) == 1 for label in fields)
             and {"Mapped share: 100%", "Deviations: 0", "Unmapped change: none",
                  "Unsupported claim: none"}.issubset(lines)
             and any(re.fullmatch(r"Acceptance evidence: ([0-9]+)/\1", line) for line in lines),
             "incomplete-fit")


def review(pr, eligible, owners, kind, expected, merged, *, after=None, fit_context=None):
    """Only one unambiguous, unedited attestation, still its author's latest."""
    excluded = {pr["author"]["databaseId"]}
    identity(pr["author"])
    commits = nodes(pr["commits"])
    for row in commits:
        authors = nodes(row["commit"]["authors"])
        need(authors and all(positive_id(a["user"]["databaseId"]) for a in authors),
             "unattributed-contributor")
        excluded.update(a["user"]["databaseId"] for a in authors)
    need(commits[-1]["commit"]["oid"] == pr["headRefOid"], "stale-head")
    matches, seen, latest = [], set(), {}
    for row in nodes(pr["reviews"]):
        key = str(row["fullDatabaseId"])
        need(re.fullmatch("[1-9][0-9]*", key) and key not in seen, "ambiguous-review")
        seen.add(key)
        actor = identity(row["author"])
        when = timestamp(row["submittedAt"])
        need(row["state"] in ("APPROVED", "COMMENTED", "DISMISSED", "CHANGES_REQUESTED")
             and when <= datetime.now(timezone.utc), "unknown-review")
        if actor in owners and row["state"] in ("CHANGES_REQUESTED", "DISMISSED"):
            raise Gap("owner-objection-or-revocation")
        if actor not in eligible:
            need(row["state"] != "CHANGES_REQUESTED", "other-objection")
            continue
        latest[actor] = max(when, latest.get(actor, when))
        line, _, body = row["body"].replace("\r\n", "\n").partition("\n")
        marker = f"Product-Kit {kind}: "
        if not line.startswith(marker):
            need(row["state"] != "CHANGES_REQUESTED", "other-objection")
            continue
        need(not any(extra.startswith(marker) for extra in body.splitlines()) and
             row["lastEditedAt"] is None and row["author"]["databaseId"] not in excluded
             and row["commit"]["oid"] == pr["headRefOid"]
             and (not merged or when < timestamp(pr["mergedAt"]) <= datetime.now(timezone.utc)),
             f"stale-or-ineligible-{kind}")
        match = re.fullmatch(expected, line[len(marker):])
        need(match, f"wrong-{kind}-binding")
        value = match[1]
        if kind == "fit":
            need(when > after, "fit-before-admission")
            check_fit(body, value, *fit_context)
        positive = kind == "decision" or value == "covered"
        need(row["state"] == ("APPROVED" if positive else "CHANGES_REQUESTED"), f"inactive-{kind}")
        matches.append((actor, when, key, value))
    need(len(matches) == 1, f"missing-or-conflicting-{kind}")
    actor, when, key, value = matches[0]
    need(latest[actor] == when and sum(identity(r["author"]) == actor and
         timestamp(r["submittedAt"]) == when for r in nodes(pr["reviews"])) == 1, f"superseded-{kind}")
    return dict(pr=pr["number"], head=pr["headRefOid"], actor=actor, review=key), value


def read_record(git, commit, path):
    item = git("ls-tree", "--full-tree", "-z", commit, "--", path)
    match = re.fullmatch(rb"100644 blob ([0-9a-f]{40})\t" + re.escape(path.encode()) + b"\0", item)
    need(match, "missing-or-reverted-record")
    blob = match[1].decode()
    raw = git("cat-file", "blob", blob)
    need(raw.endswith(b"\n") and b"\r" not in raw and b"\0" not in raw, "invalid-record")
    return blob, raw


def trace(bash, root, work, target, head, parent, carrier, bindings):
    git = local_reader(root)
    need(git("rev-parse", "--is-shallow-repository") == b"false\n", "shallow-history")
    history = git("rev-list", "--first-parent", "--max-count=9", target, "--", parent).decode().splitlines()[::-1]
    need(0 < len(history) <= 8 and all(re.fullmatch("[0-9a-f]{40}", c) for c in history),
         "decision-history-unavailable-or-too-long")
    origin = history[0]
    need(not git("ls-tree", f"{origin}^", "--", parent), "ambiguous-introduction")
    if git("ls-tree", target, "--", "specs/records.md"):
        (work / "specs").mkdir()
        (work / "specs/records.md").write_bytes(read_record(git, target, "specs/records.md")[1])
        rows = decision_shell(bash, 'spec_records "$1"', work)
        need(not re.search(rb"\x1f(HOLD|INVALID)\x1f", rows), "hold-or-invalid-records")
    trust, policy, _ = governance(git, target)
    governed = (*trust, *policy, *(line.rsplit(" ", 1)[0] for line in bindings.splitlines()))
    # Inspect each target transition, including edits later reverted. Only the
    # original decision can change the contract. Fail on other concurrent specs.
    chain = git("rev-list", "--first-parent", "--max-count=65", f"{origin}^..{target}").decode().splitlines()[::-1]
    need(chain and chain[0] == origin and len(chain) <= 64, "target-history-too-long")
    previous = git("rev-parse", f"{origin}^").decode().strip()
    records, patterns = [], set()
    for commit in [*chain, head]:
        inventory = changed_paths(root, previous, commit, context="owner scope")
        delivery = commit != origin and (commit in history or commit == head)
        need((parent.encode() in inventory) == (commit in history or commit == head), "incomplete-history")
        other = []
        for raw in inventory:
            path = raw.decode()
            if not delivery and commit != origin:
                need(not any(glob_matches(pattern, path) for pattern in patterns), "intervening-delivery-edit")
            if delivery and path != parent and re.fullmatch(
                    r"(?:specs/changes|\.prdkit/history/log)/[^/]+\.md", path):
                other.append(path)
                continue
            need(not any(path == p or path.startswith(p + "/") or p.startswith(path + "/")
                         for p in governed), "changed-policy")
            need(commit == origin or not path.startswith("specs/") or
                 (delivery and (path == parent or path.startswith("specs/parts/"))), "changed-contract")
        if delivery:
            need(len(other) == 1 and CHANGE_ID.fullmatch(Path(other[0]).stem.encode())
                 and not git("ls-tree", previous, "--", other[0]), "ambiguous-carrier")
            child = other[0]
            need(commit != head or Path(child).stem == carrier, "wrong-carrier")
            decision_scope(bash, root, inventory, patterns, child, parent, "", previous, commit, "")
        if commit in history:
            blob, raw = read_record(git, commit, parent)
            source = work / "scope-record"
            source.write_bytes(raw)
            lines = raw.decode().split("\n")[:-1]
            state, count, rows, tasks, masked = decision_parent(
                bash, work, source, lines, record_signals, parent, open_required=True)
            keys = decision_tasks(rows, tasks, masked, count, record_signals, parent, "scope")
            patterns = decision_bounds(rows, lines, masked, parent)
            if not records:
                need(lines[state - 1] == "**Feature status**: pending" and keys, "not-original-scope")
                approved = list(keys)
            else:
                removed = old_keys.keys() - keys.keys()
                need(len(removed) == 1, "ambiguous-task-removal")
                key = removed.pop()
                old_lines[old_state - 1] = "**Feature status**: in-progress"
                del old_lines[old_keys[key] - 1]
                need(old_lines == lines and list(keys) == [k for k in old_keys if k != key], "changed-scope")
            records.append(dict(merge=commit, target=previous, tree=git("rev-parse", commit+"^{tree}").decode().strip(),
                                blob=blob, task=key if delivery else None))
            old_lines, old_keys, old_state = lines, keys, state
        previous = commit
    return history, records, approved, list(keys)


def review_key(row):
    return (str(row["fullDatabaseId"]), identity(row["author"]), row["state"],
            row["submittedAt"], row["commit"]["oid"])


def verify(report, bash, root, work, repo, number, branch, target, head, parent, task, carrier,
           accounts, bindings, result, rigor):
    _, owner_list, lenses, _, _ = accounts.split(";")
    owners = set(owner_list.split(","))
    fit = set(dict(pair.split("=") for pair in lenses.split(",") if pair).get("spec-fit", "").split("|"))
    fit = {account for account in fit if account and "user:" + account.split(":")[1] not in owners}
    need(fit, "map-independent-spec-fit")
    decision = Path(parent).stem
    report.update(repository=repo, decision=decision, task=task, target=target, head=head)
    history, records, approved, remaining = trace(bash, root, Path(work), target, head, parent, carrier, bindings)
    data = snapshot(repo, number, branch, history)
    ref = data["defaultBranchRef"]
    need(data["nameWithOwner"] == repo and ref["name"] == branch and ref["target"]["oid"] == target,
         "repository-or-target-moved")
    rule = ref["branchProtectionRule"]
    need(rule and rule["requiresApprovingReviews"] is True and rule["isAdminEnforced"] is True
         and rule["allowsForcePushes"] is False and rule["allowsDeletions"] is False
         and rule["bypassPullRequestAllowances"]["totalCount"] == 0, "protected-target-required")
    active = nodes(data["open"])
    need(all(positive_id(p["number"]) for p in active) and len({p["number"] for p in active}) == len(active),
         "invalid-open-inventory")
    touching = []
    for candidate in active:
        files = nodes(candidate["files"])
        if candidate["number"] == int(number):
            need(candidate["headRefOid"] == head, "implementation-moved")
        else:
            # GraphQL exposes only the destination of a rename. Without its
            # old path we cannot exclude a competing removal of this parent.
            need(all(item.get("changeType") in ("ADDED", "DELETED", "MODIFIED") for item in files),
                 "uncertain-competing-paths")
        paths = [item["path"] for item in files]
        need(all(isinstance(p, str) and p for p in paths) and len(paths) == len(set(paths)),
             "invalid-open-paths")
        if parent in paths:
            touching.append(candidate["number"])
    need(touching == [int(number)], "competing-or-missing-delivery")
    prs = []
    for i, record in enumerate(records):
        obj = data[f"m{i}"]
        linked = nodes(obj["associatedPullRequests"])
        need(obj["oid"] == record["merge"] and len(linked) == 1, "ambiguous-merge")
        pr = linked[0]
        need(pr["state"] == "MERGED" and pr["mergeCommit"]["oid"] == record["merge"]
             and nodes(pr["commits"])[-1]["commit"]["tree"]["oid"] == record["tree"], "merged-tree-mismatch")
        prs.append(pr)
    current = data["current"]
    need(current["number"] == int(number) and current["state"] == "OPEN" and current["headRefOid"] == head
         and nodes(current["commits"])[-1]["commit"]["tree"]["oid"] ==
         local_reader(root)("rev-parse", head+"^{tree}").decode().strip(),
         "implementation-moved")
    prs.append(current)
    need(len({p["number"] for p in prs}) == len(prs), "repeated-pr")
    for pr in prs:
        need(positive_id(pr["number"]) and pr["baseRefName"] == branch
             and pr["headRepository"]["nameWithOwner"] == repo and re.fullmatch("[0-9a-f]{40}", pr["headRefOid"]),
             "unbound-pr")
        need(isinstance(pr["body"], str) and not re.search(r"(?im)^\s*drops\s*:", pr["body"]), "dropped-task")
    owner, expiry = review(prs[0], owners, owners, "decision",
                           rf"{decision} {prs[0]['headRefOid']} expires=(\d{{4}}-\d{{2}}-\d{{2}})", True)
    report.update(owner={**owner, **records[0], "expires": expiry}, approved=approved, deliveries=[])
    need(date.fromisoformat(expiry) > datetime.now(timezone.utc).date(), "expired-decision")
    admitted = timestamp(prs[0]["mergedAt"])
    for pr, record in zip(prs[1:], [*records[1:], dict(task=task, target=target)], strict=True):
        marker = f"{decision} {record['task']} {record['target']} {pr['headRefOid']}"
        proof, verdict = review(pr, fit, owners, "fit", r"(covered|new-decision|reserved) " + marker,
                                pr is not current, after=admitted,
                                fit_context=(bash, work, rigor, record["target"], pr["headRefOid"]))
        if pr is not current:
            need(verdict == "covered", "prior-delivery-not-covered")
            admitted = timestamp(pr["mergedAt"])
            report["deliveries"].append({**proof, **record})
    # Match the native gate's push-bound review, not a second view of a carried
    # or repointed approval. Negative fit can explain a blocked implementation.
    pages = [json.loads(line) for line in (Path(work) / "pages").read_text().splitlines()]
    # Native replay covers every required publisher, not just spec-fit. Keep
    # host order (the tiebreaker for equal timestamps) and reject any drift.
    native = [row for page in pages for row in page["reviews"]["nodes"]]
    need(list(map(review_key, native)) == list(map(review_key, nodes(current["reviews"]))),
         "native-reviews-moved")
    actor = int(proof["actor"].split(":")[1])
    need(pages[0]["author"]["databaseId"] == current["author"]["databaseId"]
         and pages[0]["headRefName"] == current["headRefName"]
         and pages[0]["headRepository"]["nameWithOwner"] == repo
         and any(str(row["fullDatabaseId"]) == proof["review"] and row["author"]["databaseId"] == actor
                 and row["commit"]["oid"] == head and row["at_tip"] is True
                 and row["state"] == ("APPROVED" if verdict == "covered" else "CHANGES_REQUESTED")
                 for row in native), "unbound-fit")
    if verdict == "covered":
        with open(3, encoding="utf-8") as approvals:
            need(result == "pass" and dict(role="publisher", reviewer=actor, review=proof["review"]) in json.load(approvals),
                 "gate-or-publisher-unresolved")
    need(snapshot(repo, number, branch, history) == data, "host-evidence-moved")
    need(date.fromisoformat(expiry) > datetime.now(timezone.utc).date(), "expired-decision")
    report.update(status=verdict, reason="independent-fit", fit=proof, remaining=remaining)


if __name__ == "__main__":
    report = dict(advisory=True, status="unproven")
    try:
        verify(report, *sys.argv[1:])
    except Gap as exc:
        report["reason"] = str(exc)
    except (OSError, ValueError, TypeError, IndexError, KeyError, AttributeError, RecursionError,
            subprocess.SubprocessError) as exc:
        report["reason"] = "missing-or-invalid-evidence"
        print(f"Owner scope: {type(exc).__name__}", file=sys.stderr)
    print(json.dumps(report, separators=(",", ":")))
PY
