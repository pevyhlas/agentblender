"""Prove a GitHub merge group's live membership for reviews and CI producers."""

import argparse
import base64
from dataclasses import dataclass, field, replace
from datetime import datetime
from hashlib import sha256
import json
import math
import os
from pathlib import Path
import re
import selectors
import shutil
import signal
import subprocess
import sys
import tempfile
import time
from urllib.parse import quote

if __name__ == "__main__":
    sys.path.insert(0, str(Path(__file__).resolve().parent))

from review_merge_equivalence import CHANGE_ID, EMPTY_TREE, PROTECTED, collisions, oid, parse_delta as read_delta


LIMIT = 4 * 1024 * 1024
PAGE = 50
MEMBERS = 8
ACTIVE = {"AWAITING_CHECKS", "MERGEABLE"}
INCOMPLETE = "queue-incomplete"
UNPROVEN = "queue-group-unproven"
HEAD_MOVED = "queue-member-head-moved"
LEFT = "queue-member-left"
CONTEXT = "queue-member-context"
DELTA = "queue-delta-unproven"

QUEUE_QUERY = """
query ProductKitMergeQueue($owner: String!, $name: String!, $branch: String!,
                           $cursor: String, $size: Int!) {
  repository(owner: $owner, name: $name) {
    id nameWithOwner
    mergeQueue(branch: $branch) {
      id repository { id nameWithOwner }
      entries(first: $size, after: $cursor) {
        totalCount
        pageInfo { startCursor endCursor hasNextPage hasPreviousPage }
        edges {
          cursor
          node {
            id position enqueuedAt state
            mergeQueue { id }
            pullRequest { id number headRefOid isInMergeQueue mergeQueueEntry { id } }
          }
        }
      }
    }
  }
}
"""


class Refusal(Exception):
    def __init__(self, stage, code):
        self.stage, self.code = stage, code


class OperationLimit(Exception):
    pass


def require(condition, code, stage="binding"):
    if not condition:
        raise Refusal(stage, code)


def positive(value):
    return type(value) is int and value > 0


def text(value):
    return (isinstance(value, str) and bool(value)
            and not re.search(r"[\x00-\x1f\x7f\ud800-\udfff]", value))


def unique_object(pairs):
    result = dict(pairs)
    if len(result) != len(pairs):
        raise ValueError("duplicate key")
    return result


def finite(value):
    number = float(value)
    if not math.isfinite(number):
        raise ValueError("nonfinite number")
    return number


def read_json(raw, code, stage="binding"):
    try:
        result = json.loads(raw.decode("utf-8"), object_pairs_hook=unique_object,
                            parse_float=finite, parse_constant=finite)
    except (ValueError, RecursionError):
        raise Refusal(stage, code) from None
    require(isinstance(result, dict), code, stage)
    return result


@dataclass(frozen=True)
class Entry:
    entry_id: str
    number: int
    node_id: str
    head: str
    enqueued: str
    position: int
    state: str
    live: bool
    current_entry: str | None


@dataclass(frozen=True)
class Member:
    entry: Entry
    head_repo: int
    head_branch: str
    step: str = ""
    pr: dict | None = field(default=None, compare=False, repr=False)

    @property
    def pull_ref(self):
        return f"refs/pull/{self.entry.number}/head"


class QueueRun:
    def __init__(self, root, repo, policy_branch, event, allowance):
        self.root = Path(root)
        self.objects = self.root / "objects"
        self.repo = repo
        self.policy_branch = policy_branch
        self.policy_ref = f"refs/heads/{policy_branch}"
        self.policy_slot = f"refs/remotes/origin/{policy_branch}"
        self.event = Path(event)
        self.deadline = time.monotonic() + int(allowance)
        self.url = f"https://github.com/{repo}.git"
        self.group = None
        self.env = os.environ.copy()
        self.cross_repo_token = self.env.pop("PRDKIT_CROSS_REPO_READ_TOKEN", "")
        self.env.pop("GIT_ATTR_SOURCE", None)  # It would outrank the empty attr.tree below.

    def command(self, *args, cap=120, env=None, cwd=None, interrupted_capture=None):
        """Bound both pipes without a separate process group or silent truncation."""
        end = min(self.deadline, time.monotonic() + cap)
        timeout_code = "overall-timeout" if end == self.deadline else "timeout"
        if end <= time.monotonic():
            raise OperationLimit(timeout_code)
        stdout = bytearray()
        with subprocess.Popen(args, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                              stderr=subprocess.PIPE, env=self.env if env is None else env, cwd=cwd) as child:
            try:
                with selectors.DefaultSelector() as streams:
                    streams.register(child.stdout, selectors.EVENT_READ)
                    streams.register(child.stderr, selectors.EVENT_READ)
                    stderr_size = 0
                    while streams.get_map():
                        remaining = end - time.monotonic()
                        if remaining <= 0:
                            raise OperationLimit(timeout_code)
                        for key, _ in streams.select(remaining):
                            chunk = os.read(key.fd, 65536)
                            if not chunk:
                                streams.unregister(key.fileobj)
                                continue
                            if key.fileobj is child.stdout:
                                stdout.extend(chunk)
                            else:
                                stderr_size += len(chunk)
                            if len(stdout) >= LIMIT or stderr_size >= LIMIT:
                                raise OperationLimit("overflow")
                return child.wait(timeout=max(0, end - time.monotonic())), bytes(stdout)
            except subprocess.TimeoutExpired:
                if interrupted_capture is not None:
                    interrupted_capture(bytes(stdout))
                raise OperationLimit(timeout_code) from None
            except OperationLimit as error:
                if interrupted_capture is not None and str(error) != "overflow":
                    # The group may be interrupted before this reader handles a ready pipe.
                    os.set_blocking(child.stdout.fileno(), False)
                    while len(stdout) < LIMIT:
                        try:
                            chunk = os.read(child.stdout.fileno(), min(LIMIT - len(stdout), 65536))
                        except BlockingIOError:
                            break
                        if not chunk:
                            break
                        stdout.extend(chunk)
                    if len(stdout) < LIMIT:
                        interrupted_capture(bytes(stdout))
                raise
            finally:
                if child.poll() is None:
                    child.kill()
                # The launcher's guard also retires any descendants before accepting output.

    def checked(self, args, stage, code):
        try:
            rc, raw = self.command(*args)
        except OperationLimit as error:
            raise Refusal(stage, "overall-timeout" if str(error) == "overall-timeout" else code) from None
        except OSError:
            raise Refusal(stage, code) from None
        require(rc == 0, code, stage)
        return raw

    def git_args(self, *args):
        return ("git", "-C", str(self.objects), *args)

    def git(self, *args, code, stage="binding"):
        return self.checked(self.git_args(*args), stage, code)

    def worker_args(self, action, *args):
        return ("/bin/bash", "--noprofile", "--norc", str(self.root / "queue-worker"),
                action, str(self.root), self.repo, *map(str, args))

    def worker(self, action, *args, stage, code):
        result_file = self.root / "worker-refusal"
        result_file.unlink(missing_ok=True)
        try:
            rc, raw = self.command(*self.worker_args(action, *args))
        except OperationLimit as error:
            raise Refusal(stage, "overall-timeout" if str(error) == "overall-timeout" else code) from None
        except OSError:
            raise Refusal(stage, code) from None
        if rc != 0 and result_file.exists():
            fields = result_file.read_text().split()
            if len(fields) == 2:
                raise Refusal(*fields)
        require(rc == 0, code, stage)
        return raw

    def api(self, endpoint, *form, code="host-json"):
        raw = self.checked(("gh", "api", "--hostname", "github.com", endpoint, *form),
                           "binding", INCOMPLETE if code == INCOMPLETE else "host-unavailable")
        return read_json(raw, code)

    def branch(self, ref, code):
        require(text(ref) and ref.startswith("refs/heads/") and ref != "refs/heads/HEAD", code)
        self.checked(("git", "check-ref-format", ref), "binding", code)

    def read_event(self):
        try:
            with self.event.open("rb") as stream:
                raw = stream.read(LIMIT)
        except OSError:
            raise Refusal("binding", "queue-event") from None
        require(len(raw) < LIMIT, "queue-event")
        event = read_json(raw, "queue-event")
        repository, group = event.get("repository"), event.get("merge_group")
        require(event.get("action") == "checks_requested" and isinstance(repository, dict)
                and isinstance(group, dict), "queue-event")
        self.repo_id = repository.get("id")
        require(positive(self.repo_id) and str(self.repo_id) == self.env.get("GITHUB_REPOSITORY_ID")
                and repository.get("full_name") == self.repo == self.env.get("GITHUB_REPOSITORY"),
                "queue-event")
        self.base_ref, self.event_base = group.get("base_ref"), group.get("base_sha")
        self.head_ref, self.head = group.get("head_ref"), group.get("head_sha")
        self.branch(self.base_ref, "queue-event")
        require(oid(self.event_base) and oid(self.head), "queue-event")
        require("head_ref" in group, "queue-ref-missing")
        self.branch(self.head_ref, "queue-ref-invalid")
        self.target_branch = self.base_ref.removeprefix("refs/heads/")
        prefix = f"refs/heads/gh-readonly-queue/{self.target_branch}/"
        tail = re.fullmatch(r"pr-([1-9][0-9]{0,9})-[0-9a-f]+", self.head_ref.removeprefix(prefix))
        require(self.head_ref.startswith(prefix) and tail is not None, "queue-ref-invalid")
        self.tail = int(tail[1])
        require(self.tail <= 2147483647, "queue-ref-invalid")
        require(self.head_ref == self.env.get("GITHUB_REF") and self.head == self.env.get("GITHUB_SHA"),
                "queue-event")
        self.target_slot = f"refs/remotes/origin/{self.target_branch}"

    def advertise(self, ref, *, queue=False):
        try:
            rc, raw = self.command(*self.git_args("ls-remote", "--refs", "--exit-code", self.url, ref))
        except OperationLimit as error:
            raise Refusal("binding", "overall-timeout" if str(error) == "overall-timeout"
                          else "host-unavailable") from None
        except OSError:
            raise Refusal("binding", "host-unavailable") from None
        if rc == 2 and not raw:
            raise Refusal("binding", "queue-ref-missing" if queue else HEAD_MOVED)
        require(rc == 0, "host-unavailable")
        code = "queue-ref-invalid" if queue else HEAD_MOVED
        fields = raw.removesuffix(b"\n").split(b"\t")
        require(raw.endswith(b"\n") and len(fields) == 2 and fields[1] == ref.encode() and
                re.fullmatch(rb"[0-9a-f]{40}", fields[0]), code)
        return fields[0].decode("ascii")

    def context(self):
        require(self.advertise(self.head_ref, queue=True) == self.head, "context-moved")
        repo = self.api(f"repos/{self.repo}")
        require(repo.get("full_name") == self.repo and type(repo.get("id")) is int
                and repo["id"] == self.repo_id and text(repo.get("node_id")), "repository")
        require(repo.get("default_branch") == self.policy_branch, "policy-ref-mismatch")
        tips = []
        for label, ref in (("policy", self.policy_ref), ("target", self.base_ref)):
            branch = ref.removeprefix("refs/heads/")
            value = self.api(f"repos/{self.repo}/git/ref/heads/{quote(branch, safe='')}")
            obj = value.get("object")
            require(value.get("ref") == ref and isinstance(obj, dict)
                    and obj.get("type") == "commit" and oid(obj.get("sha")), label)
            tips.append(obj["sha"])
        return repo["node_id"], *tips

    def entries(self, repo_node):
        owner, name = self.repo.split("/")
        entries = []
        seen_cursors = set()
        after = None
        queue_id, total = None, None
        identities = (set(), set(), set(), set())
        for _ in range(2):
            response = self.api("graphql", "-f", f"query={QUEUE_QUERY}", "-f", f"owner={owner}",
                                "-f", f"name={name}", "-f", f"branch={self.target_branch}",
                                "-F", f"size={PAGE}", "-f", "operationName=ProductKitMergeQueue",
                                *(() if after is None else ("-f", f"cursor={after}")), code=INCOMPLETE)
            try:
                require("errors" not in response, INCOMPLETE)
                repo = response["data"]["repository"]
                queue = repo["mergeQueue"]
                require((repo["id"], repo["nameWithOwner"]) == (repo_node, self.repo)
                        and queue["repository"] == {"id": repo_node, "nameWithOwner": self.repo}
                        and text(queue["id"]), INCOMPLETE)
                connection = queue["entries"]
                page_total, edges = connection["totalCount"], connection["edges"]
                require(type(page_total) is int and page_total >= 0, INCOMPLETE)
                require(page_total <= 2 * PAGE, UNPROVEN)
                if after is None:
                    queue_id, total = queue["id"], page_total
                require(queue["id"] == queue_id and page_total == total and isinstance(edges, list)
                        and len(edges) == min(PAGE, total - len(entries)), INCOMPLETE)
                info = connection["pageInfo"]
                require(type(info["hasPreviousPage"]) is bool and
                        (after is not None or not info["hasPreviousPage"]), INCOMPLETE)
                for edge in edges:
                    cursor, node = edge["cursor"], edge["node"]
                    require(text(cursor) and cursor not in seen_cursors, INCOMPLETE)
                    seen_cursors.add(cursor)
                    entry = self.entry(node, queue_id)
                    for seen, value in zip(identities, (entry.entry_id, entry.number,
                                                       entry.node_id, entry.position)):
                        require(value not in seen, INCOMPLETE)
                        seen.add(value)
                    entries.append(entry)
                require(info["startCursor"] == (edges[0]["cursor"] if edges else None)
                        and info["endCursor"] == (edges[-1]["cursor"] if edges else None)
                        and info["hasNextPage"] is (len(entries) < total), INCOMPLETE)
                if not info["hasNextPage"]:
                    ordered = sorted(entries, key=lambda entry: entry.position)
                    if ordered:
                        first = ordered[0].position
                        require(first in (0, 1) and all(e.position == first + i
                                                      for i, e in enumerate(ordered)), INCOMPLETE)
                    return queue_id, ordered
                after = info["endCursor"]
            except (TypeError, KeyError):
                raise Refusal("binding", INCOMPLETE) from None
        raise Refusal("binding", INCOMPLETE)

    @staticmethod
    def entry(node, queue_id):
        pr = node["pullRequest"]
        entry_id, node_id = node["id"], pr["id"]
        position, number, enqueued = node["position"], pr["number"], node["enqueuedAt"]
        state, head = node["state"], pr["headRefOid"]
        live, current = pr["isInMergeQueue"], pr["mergeQueueEntry"]
        current_id = current["id"] if current is not None else None
        require(text(entry_id) and text(node_id) and type(position) is int and position >= 0
                and positive(number) and number <= 2147483647 and text(enqueued)
                and text(state) and re.fullmatch(r"[A-Z][A-Z0-9_]*", state)
                and oid(head) and type(live) is bool
                and (current is None or text(current_id)) and node["mergeQueue"]["id"] == queue_id,
                INCOMPLETE)
        try:
            require(datetime.fromisoformat(enqueued).utcoffset() is not None, INCOMPLETE)
        except ValueError:
            raise Refusal("binding", INCOMPLETE) from None
        return Entry(entry_id, number, node_id, head, enqueued, position, state, live, current_id)

    def prefix(self, entries, before=()):
        by_number = {entry.number: entry for entry in entries}
        require(self.tail in by_number, LEFT)
        for member in before:
            old = member.entry
            new = by_number.get(old.number)
            require(new is not None and (new.entry_id, new.enqueued) == (old.entry_id, old.enqueued), LEFT)
            require(new.head == old.head, HEAD_MOVED)
            require(new.node_id == old.node_id, INCOMPLETE)
        prefix = entries[:entries.index(by_number[self.tail]) + 1]
        if before:
            require([(e.number, e.position) for e in prefix] ==
                    [(m.entry.number, m.entry.position) for m in before], "context-moved")
        require(len(prefix) <= MEMBERS and len({e.head for e in entries}) == len(entries), UNPROVEN)
        return prefix

    def members(self, prefix, before=()):
        members = []
        for i, entry in enumerate(prefix):
            if before:
                require(entry.live and entry.current_entry == entry.entry_id, LEFT)
            require(entry.live and entry.current_entry == entry.entry_id, INCOMPLETE)
            require(entry.state in ACTIVE, CONTEXT)
            pr = self.api(f"repos/{self.repo}/pulls/{entry.number}", code=INCOMPLETE)
            try:
                base, head = pr["base"], pr["head"]
                base_repo, head_repo = base["repo"], head["repo"]
                merged_at = pr["merged_at"]
                require(type(pr["number"]) is int and pr["number"] == entry.number
                        and pr["node_id"] == entry.node_id and pr["state"] in ("open", "closed")
                        and type(pr["draft"]) is bool and type(pr["merged"]) is bool
                        and (merged_at is None or text(merged_at)) and oid(head["sha"])
                        and text(base["ref"]) and text(base_repo["full_name"])
                        and positive(base_repo["id"]) and text(head["ref"])
                        and (head_repo is None or positive(head_repo["id"])), INCOMPLETE)
                require(pr["state"] == "open" and not pr["draft"] and not pr["merged"]
                        and merged_at is None and base["ref"] == self.target_branch
                        and base_repo["full_name"] == self.repo and base_repo["id"] == self.repo_id
                        and head_repo is not None, CONTEXT)
                self.branch(f'refs/heads/{head["ref"]}', INCOMPLETE)
                require(head["sha"] == entry.head, HEAD_MOVED)
                member = Member(entry, head_repo["id"], head["ref"], pr=pr)
            except (KeyError, TypeError):
                raise Refusal("binding", INCOMPLETE) from None
            if before:
                require((member.head_repo, member.head_branch) ==
                        (before[i].head_repo, before[i].head_branch), CONTEXT)
            require(self.advertise(member.pull_ref) == entry.head, HEAD_MOVED)
            members.append(member)
        return members

    def fetch(self, members, target, policy):
        refs = {self.target_slot: (self.base_ref, target, "context-moved"),
                self.policy_slot: (self.policy_ref, policy, "policy-commit-mismatch"),
                "refs/prdkit/group": (self.head_ref, self.head, "context-moved")}
        if self.target_slot == self.policy_slot:
            require(target == policy, "context-moved")
        for i, member in enumerate(members):
            refs[f"refs/prdkit/queue/{i}"] = (member.pull_ref, member.entry.head, HEAD_MOVED)
        try:
            self.git("fetch", "--no-tags", "--no-recurse-submodules", "--no-auto-maintenance", self.url,
                     *(f"+{source}:{dest}" for dest, (source, _, _) in refs.items()),
                     code="acquisition", stage="fetch")
        except Refusal as error:
            if error.code == "overall-timeout":
                raise
            require(self.advertise(self.head_ref, queue=True) == self.head, "context-moved")
            for member in members:
                require(self.advertise(member.pull_ref) == member.entry.head, HEAD_MOVED)
            raise
        for dest, (_, sha, code) in refs.items():
            require(self.git("rev-parse", "--verify", dest, code=code) == sha.encode() + b"\n", code)
            self.require_commit(sha)
        metadata = self.objects / ".git"
        require(self.git("rev-parse", "--is-shallow-repository", code="incomplete", stage="fetch")
                == b"false\n" and not (metadata / "objects/info/alternates").exists()
                and not (metadata / "shallow").exists(), "incomplete", "fetch")
        self.git("symbolic-ref", "refs/remotes/origin/HEAD", self.policy_slot, code="incomplete", stage="fetch")
        self.git("fsck", "--full", "--no-reflogs", *(sha for _, sha, _ in refs.values()),
                 code="incomplete", stage="fetch")

    def require_commit(self, sha):
        require(self.git("cat-file", "-t", sha, code="incomplete", stage="fetch") == b"commit\n",
                "incomplete", "fetch")

    def prove(self, members, target, entries):
        # The event base is evidence, never the stopping point for the walk. A MERGE queue
        # builds one two-parent step per member, a SQUASH queue one single-parent step; a
        # group uses one method. REBASE steps with several commits per member fail the count.
        current = self.head
        backward = []
        while current != target and len(backward) < MEMBERS:
            raw = self.git("rev-list", "--parents", "--max-count=1", current, code=UNPROVEN)
            ids = raw.decode("ascii").split()
            require(len(ids) in (2, 3) and ids[0] == current and all(map(oid, ids)), UNPROVEN)
            backward.append((current, ids[1], ids[2] if len(ids) == 3 else None))
            current = ids[1]
        require(current == target and len(backward) == len(members) and self.event_base == target, UNPROVEN)
        ordered = list(reversed(backward))
        require(len({parent is None for *_, parent in ordered}) == 1, UNPROVEN)
        if ordered[0][2] is None:
            for member, (step, predecessor, _) in zip(members, ordered):
                require(self.squashed(predecessor, member.entry.head) ==
                        self.git("rev-parse", "--verify", f"{step}^{{tree}}", code=UNPROVEN), UNPROVEN)
            return [replace(member, step=step) for member, (step, _, _) in zip(members, ordered)]
        heads = {entry.head: i for i, entry in enumerate(entries)}
        require(len({parent for *_, parent in ordered}) == len(ordered)
                and all(heads.get(parent, i) == i for i, (*_, parent) in enumerate(ordered)), UNPROVEN)
        require(all(member.entry.head == parent for member, (*_, parent) in zip(members, ordered)), HEAD_MOVED)
        return [replace(member, step=step) for member, (step, _, _) in zip(members, ordered)]

    def squashed(self, predecessor, head):
        """The tree of a clean merge of a fetched member head onto its predecessor (Git 2.38+).

        Attributes never come from a fetched tree, the store or the caller: no merge driver,
        renormalization filter or union merge may run or shape the result.
        """
        require(not (self.objects / ".git/info/attributes").exists(), UNPROVEN)
        raw = self.git("-c", "core.attributesFile=/dev/null", "-c", f"attr.tree={EMPTY_TREE}",
                       "merge-tree", "--write-tree", "--no-messages", predecessor, head, code=UNPROVEN)
        require(re.fullmatch(rb"[0-9a-f]{40}\n", raw) is not None, UNPROVEN)
        return raw

    def delta(self, start, end):
        raw = self.git("diff-tree", "-r", "--no-commit-id", "--raw", "--no-abbrev",
                       "--no-renames", "--no-ext-diff", "--no-textconv", "--ignore-submodules=none",
                       "-z", start, end, "--", code=DELTA)
        return parse_delta(raw)

    def start(self, member, target):
        bases = self.git("merge-base", "--all", target, member.entry.head, code=DELTA)
        start = bases.decode("ascii").removesuffix("\n")
        require(oid(start), DELTA)
        return start

    def member_deltas(self, members, target, starts):
        prev = target
        for member, start in zip(members, starts):
            yield self.delta(start, member.entry.head), self.delta(prev, member.step)
            prev = member.step

    def select(self, members, target, topology):
        selections = []
        for member, evidence in zip(members, self.group["members"]):
            start = self.start(member, target)
            work = self.root / f"member-{member.entry.number}"
            work.mkdir()
            pr = work / "pr.json"
            pr.write_text(json.dumps(member.pr), encoding="utf-8")
            raw = self.worker("select", target, member.entry.head, member.head_branch, topology, work,
                              pr, member.entry.number, stage="select", code="assignment")
            change = raw.removesuffix(b"\n")
            require(CHANGE_ID.fullmatch(change), "assignment", "select")
            evidence["change"] = change.decode("ascii")
            self.save_group()
            selections.append((evidence["change"], start, work))
        return selections

    def prove_deltas(self, members, selections, target, path_policy):
        # Import only the enumerated regular blobs from the protected policy commit.
        sys.path.insert(0, str(self.root / "trusted"))
        try:
            from review_check_map import glob_matches
            from review_path_policy import parse_policy
        except ImportError:
            raise Refusal("extract", "closure") from None
        finally:
            sys.path.pop(0)
        rules = []
        if path_policy:
            work = self.root / "path-routing"
            try:
                config = read_limited(work / "path-config")
                section = read_limited(work / "path-section").split(b"\n")
                lines = read_limited(work / "path-lines").splitlines()
                require(len(lines) == 1 and re.fullmatch(rb"[1-9][0-9]*", lines[0])
                        and not (work / "path-section-error").stat().st_size
                        and b"\r" not in config and b"\0" not in config and config.endswith(b"\n"),
                        "invalid-policy")
                label = b"- review-path-policy: "
                assignment = section[int(lines[0]) - 1]
                require(assignment.startswith(label), "invalid-policy")
                rules, _ = parse_policy(assignment.removeprefix(label))
            except (OSError, ValueError, IndexError, OperationLimit):
                raise Refusal("binding", "invalid-policy") from None
        protected_globs = [row["glob"] for row in rules if row.get("min_tier") in ("T1", "T2", "T3")
                           or "require" in row]

        earlier = []
        overlap, protected, unequal = False, False, False
        deltas = self.member_deltas(members, target, (start for _, start, _ in selections))
        for (change, start, _), (own, applied) in zip(selections, deltas):
            for context in [self.delta(start, target), *earlier]:
                overlap |= collisions(own, context)
                protected |= any(protected_path(path, modes, change) or
                                 any(glob_matches(glob, path.decode("utf-8", "surrogateescape"))
                                     for glob in protected_globs)
                                 for path, modes in context.items())
            unequal |= not own or own != applied
            earlier.append(applied)
        require(not overlap, "queue-overlap")
        require(not protected, "queue-protected-context")
        require(not unequal, DELTA)

    def save_group(self):
        try:
            raw = json.dumps(self.group, separators=(",", ":"), allow_nan=False).encode("ascii")
        except (ValueError, RecursionError):
            raise Refusal("native", "invalid-json") from None
        require(len(raw) < LIMIT - 1024, "capture-limit", "native")
        temp = self.root / "group.tmp"
        temp.write_bytes(raw)
        temp.replace(self.root / "group.json")

    def save_phase(self, phase):
        (self.root / "queue-phase").write_text(phase + "\n", encoding="ascii")

    def evaluate(self, members, selections, target, policy, path_policy, topology):
        self.save_phase("native")
        all_passed = True
        for member, (change, _, work), evidence in zip(members, selections, self.group["members"]):
            args = (self.target_slot, member.entry.head, member.entry.number, change, topology)
            env = self.env.copy()
            env.pop("GIT_ASKPASS", None)
            if topology:
                env["PRDKIT_CROSS_REPO_READ_TOKEN"] = self.cross_repo_token
            def diagnostic(raw):
                # The process may have written a complete diagnostic before the supervisor
                # interrupted it. Without a trusted exit it carries no verdict.
                try:
                    native = native_object(raw)
                    evidence["native"] = native
                    self.save_group()
                except Refusal:
                    pass

            old_handler = signal.signal(signal.SIGTERM, native_interrupted)
            try:
                rc, raw = self.command(*self.worker_args("native", *args), cap=180, env=env,
                                       interrupted_capture=diagnostic)
            except OperationLimit as error:
                code = {"timeout": "execution-limit", "overall-timeout": "overall-timeout",
                        "overflow": "capture-limit", "interrupted": "interrupted"}
                raise Refusal("native", code[str(error)]) from None
            except OSError:
                raise Refusal("native", "command-failed") from None
            finally:
                signal.signal(signal.SIGTERM, old_handler)
            rc = 128 - rc if rc < 0 else rc
            evidence["native_exit"] = rc
            self.save_group()
            native = native_object(raw)
            capture = work / "native.json"
            capture.write_bytes(raw)
            self.worker("validate", *args, policy, self.policy_ref, self.policy_slot, target,
                        str(path_policy).lower(), rc, capture, work, stage="native", code="inconsistent-result")
            evidence["native"] = native
            self.save_group()
            all_passed &= rc == 0
        return all_passed

    def bind(self):
        repo_node, policy, target = self.context()
        self.group = dict(base_ref=self.base_ref, event_base=self.event_base, head_ref=self.head_ref,
                          head=self.head, target_at=target, policy_at=policy, members=[])
        self.save_group()
        queue_id, entries = self.entries(repo_node)
        members = self.members(self.prefix(entries))
        self.save_phase("fetch")
        self.fetch(members, target, policy)
        self.save_phase("binding")
        return (repo_node, policy, target), queue_id, self.prove(members, target, entries)

    def rebind(self, context, queue_id, members):
        repo_node, _, target = context
        require(self.context() == context, "context-moved")
        new_queue_id, live = self.entries(repo_node)
        require(new_queue_id == queue_id, LEFT)
        fresh = self.members(self.prefix(live, members), members)
        self.prove(fresh, target, live)

    def prove_producers(self, members, selections, target, policy):
        if not (self.root / "onboarding").is_file():
            return
        subject = self.root / "producer-subject.json"
        subject.write_text(json.dumps(dict(
            head_branch=self.head_ref.removeprefix("refs/heads/"),
            members=[dict(head=member.entry.head, start=start, step=member.step, reviewed=True, change=change)
                     for member, (change, start, _) in zip(members, selections)],
        )), encoding="ascii")
        try:
            rc, raw = self.command(*self.worker_args("producers", self.policy_branch, policy,
                                                   self.base_ref, target, self.head, "group", subject), cap=180)
        except (OSError, OperationLimit):
            raise Refusal("native", "producer-proof") from None
        if raw:
            self.group["producers"] = read_json(raw, "producer-proof", "native")
            self.save_group()
        require(rc == 0, "producer-proof", "native")

    def run(self):
        self.read_event()
        self.save_phase("fetch")
        self.worker("init", stage="fetch", code="init")
        self.save_phase("binding")
        self.env["GIT_ASKPASS"] = str(self.root / "askpass")
        context, queue_id, members = self.bind()
        _, policy, target = context
        self.group["members"] = [
            dict(pr=f"https://github.com/{self.repo}/pull/{member.entry.number}",
                 pr_head=member.entry.head, entry_id=member.entry.entry_id, step_head=member.step,
                 change=None, native_exit=None, native=None)
            for member in members
        ]
        self.save_group()
        self.save_phase("extract")
        route = self.worker("policy", policy, self.target_slot, stage="extract", code="closure")
        try:
            active, topology = route.decode("utf-8").splitlines()
        except ValueError:
            raise Refusal("binding", "invalid-policy") from None
        require(active in ("true", "false"), "invalid-policy")
        path_policy = active == "true"
        self.save_phase("select")
        selections = self.select(members, target, topology)
        self.save_phase("binding")
        self.prove_deltas(members, selections, target, path_policy)
        passed = self.evaluate(members, selections, target, policy, path_policy, topology)
        if passed:
            self.prove_producers(members, selections, target, policy)
        self.save_phase("binding")
        self.rebind(context, queue_id, members)
        return passed


class ProducerRun(QueueRun):
    def __init__(self, root, repo, policy_branch):
        host = os.environ
        require(host.get("GITHUB_EVENT_NAME") == "merge_group", "queue-event")
        require(re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9-]*/[A-Za-z0-9_.-]+", repo)
                and repo.split("/")[1] not in (".", "..") and not repo.endswith(".git"), "repository")
        require(host.get("GITHUB_EVENT_PATH") and host.get("GH_TOKEN"), "queue-runtime", "bootstrap")
        super().__init__(root, repo, policy_branch, host["GITHUB_EVENT_PATH"], 600)
        self.env = {name: host[name] for name in (
            "PATH", "GH_TOKEN", "GITHUB_REPOSITORY", "GITHUB_REPOSITORY_ID", "GITHUB_SHA", "GITHUB_REF"
        ) if name in host}
        self.env.update(HOME=str(self.root), XDG_CONFIG_HOME=str(self.root), GH_CONFIG_DIR=str(self.root),
                        GH_HOST="github.com", GH_PROMPT_DISABLED="1", LC_ALL="C", GIT_TERMINAL_PROMPT="0",
                        GIT_CONFIG_NOSYSTEM="1", GIT_CONFIG_GLOBAL=os.devnull, GIT_ATTR_NOSYSTEM="1",
                        GIT_NO_REPLACE_OBJECTS="1", GIT_NO_LAZY_FETCH="1")
        self.branch(self.policy_ref, "policy-ref-mismatch")
        self.read_event()
        run, attempt = host.get("GITHUB_RUN_ID", ""), host.get("GITHUB_RUN_ATTEMPT", "")
        require(all(re.fullmatch(r"[1-9][0-9]*", value) for value in (run, attempt)), "queue-run")
        self.identity = dict(version=1, repository=repo, repository_id=self.repo_id, run_id=run,
                             attempt=attempt, policy_ref=self.policy_ref, base_ref=self.base_ref,
                             target=self.event_base, head_ref=self.head_ref, head=self.head)

    def git_args(self, *args):
        return super().git_args("-c", "protocol.allow=never", "-c", "protocol.https.allow=always",
                                "-c", "http.followRedirects=false", "-c", "credential.helper=", *args)

    def command(self, *args, **kwargs):
        env = self.env
        if args[0] == "git":
            # Only the exact GitHub origin gets the read-only credential; the isolated store
            # never records it. gh gets its token through GH_TOKEN.
            auth = base64.b64encode(f"x-access-token:{self.env['GH_TOKEN']}".encode()).decode("ascii")
            env = dict(self.env, GIT_CONFIG_COUNT="1", GIT_CONFIG_KEY_0="http.https://github.com/.extraheader",
                       GIT_CONFIG_VALUE_0=f"Authorization: Basic {auth}")
        return super().command(*args, env=env, cwd=self.root, **kwargs)

    def init_store(self, path):
        self.objects = path
        self.git("init", "--quiet", "--template=", code="init", stage="fetch")

    def receipt(self):
        self.objects.mkdir()
        self.init_store(self.objects)
        context, queue_id, members = self.bind()
        repo_node, policy, target = context
        starts = [self.start(member, target) for member in members]
        for own, applied in self.member_deltas(members, target, starts):
            require(own and own == applied, DELTA)
        self.rebind(context, queue_id, members)
        return dict(self.identity, repository_node=repo_node, queue_id=queue_id, policy=policy,
                    members=[dict(number=m.entry.number, entry_id=m.entry.entry_id, pr_node=m.entry.node_id,
                                  enqueued=m.entry.enqueued, position=m.entry.position, head=m.entry.head,
                                  head_repo=m.head_repo, head_branch=m.head_branch, start=start, step=m.step)
                             for m, start in zip(members, starts)])

    def read_receipt(self):
        raw = os.environ.get("PRDKIT_QUEUE_BINDING", "")
        data = raw.encode()
        require(len(data) < LIMIT, "queue-receipt")
        # The trusted bind job supplies both outputs. A digest alone does not establish provenance.
        require(sha256(data).hexdigest() == os.environ.get("PRDKIT_QUEUE_BINDING_DIGEST"),
                "queue-receipt-digest")
        receipt = read_json(data, "queue-receipt")
        require(all(type(receipt.get(key)) is type(value) and receipt[key] == value
                     for key, value in self.identity.items()), "queue-receipt-mismatch")
        return raw

    def materialize(self, binding, path):
        shas = {binding["policy"], binding["target"]}
        shas.update(member[key] for member in binding["members"] for key in ("head", "start", "step"))
        commits = sorted(shas)
        path.mkdir(mode=0o700)
        try:
            self.init_store(path)
            self.git("fetch", "--no-tags", "--no-recurse-submodules", "--no-auto-maintenance",
                     "--no-write-fetch-head", self.url, *commits, code="acquisition", stage="fetch")
            for commit in commits:
                self.require_commit(commit)
            self.git("fsck", "--full", "--no-reflogs", *commits, code="incomplete", stage="fetch")
        except (Refusal, OSError):
            shutil.rmtree(path)
            raise


def producer_main(args):
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    parser.add_argument("phase", choices=("bind", "materialize", "recheck"))
    parser.add_argument("--repository", required=True)
    parser.add_argument("--policy-ref", required=True)
    parser.add_argument("--objects", type=Path, help="new Git repository directory for materialize")
    options = parser.parse_args(args)
    if (options.objects is not None) != (options.phase == "materialize"):
        parser.error("--objects is required for materialize and only accepted by materialize")
    try:
        with tempfile.TemporaryDirectory(prefix="prdkit-queue-") as root:
            run = ProducerRun(root, options.repository, options.policy_ref)
            initial = run.read_receipt() if options.phase != "bind" else None
            binding = run.receipt()
            raw = json.dumps(binding, sort_keys=True, separators=(",", ":"), allow_nan=False)
            require(initial is None or initial == raw, "queue-receipt-mismatch")
            if options.phase == "materialize":
                run.materialize(binding, options.objects.absolute())
        if options.phase != "materialize":
            require(os.environ.get("GITHUB_OUTPUT"), "queue-runtime", "bootstrap")
            with open(os.environ["GITHUB_OUTPUT"], "a", encoding="ascii") as output:
                digest = sha256(raw.encode("ascii")).hexdigest()
                output.write(f"binding={raw}\nbinding_digest={digest}\nattempt={binding['attempt']}\n")
    except Refusal as error:
        print(f"merge-queue: {error.stage} {error.code}", file=sys.stderr)
        return 1
    except (OSError, ValueError):
        print("merge-queue: binding queue-runtime", file=sys.stderr)
        return 1
    return 0


def native_interrupted(_signum, _frame):
    raise OperationLimit("interrupted")


def native_object(raw):
    native = read_json(raw, "invalid-json", "native")
    require(isinstance(native.get("problems"), list) and isinstance(native.get("authority"), str)
            and native.get("result") in ("pass", "fail", "preview"), "result-shape", "native")
    return native


def read_limited(path):
    with path.open("rb") as stream:
        raw = stream.read(LIMIT)
    if len(raw) >= LIMIT:
        raise OperationLimit("overflow")
    return raw


def parse_delta(raw):
    try:
        return read_delta(raw)
    except ValueError:
        raise Refusal("binding", DELTA) from None


def protected_path(path, modes, change):
    log = b".prdkit/history/log/"
    if path.startswith(log) and path.endswith(b".md") and modes[:2] == (b"000000", b"100644"):
        close = path[len(log):-3]
        if close != change.encode("ascii") and CHANGE_ID.fullmatch(close):
            return False
    return any(path == prefix or path.startswith(prefix + b"/")
               for prefix in map(os.fsencode, PROTECTED))


def main(args):
    if args and args[0] in ("bind", "materialize", "recheck", "-h", "--help"):
        return producer_main(args)
    try:
        passed = QueueRun(*args).run()
    except Refusal as error:
        print("refused", error.stage, error.code)
        return 1
    print("complete")
    return 0 if passed else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
