"""Read a complete, stable default-branch settings inventory through GitHub CLI."""

from collections import Counter, defaultdict
from contextlib import nullcontext
from datetime import datetime, timezone
import json
import os
import re
import selectors
import shutil
import subprocess
import tempfile
import time
from urllib.parse import parse_qs, quote, urlsplit

from review_check_map import positive_id, require, unique_object, valid_app_id, valid_name
from review_onboarding import OPT_IN, REPO, canonical, digest
from review_path_policy import invalid_constant


PAGE_SIZE = 100
MAX_PAGES = 10
MAX_CALLS = 100
MAX_BYTES = 4 * 1024 * 1024
CLASSIC = "classic"
NUMBERED_ACTORS = ("Integration", "RepositoryRole", "Team", "User")
GITHUB_SHA = re.compile(r"[0-9a-f]{40}")
QUEUE_METHODS = ("MERGE", "SQUASH", "REBASE")
QUEUE_STRATEGIES = ("ALLGREEN", "HEADGREEN")
QUEUE_MAX_MEMBERS = 100
PR_FLAGS = ("dismiss_stale_reviews_on_push", "require_code_owner_review",
            "require_last_push_approval", "required_review_thread_resolution")
NO_PARAMETERS = ("creation", "deletion", "non_fast_forward", "required_linear_history", "required_signatures")
PATTERNS = ("branch_name_pattern", "commit_author_email_pattern", "commit_message_pattern",
            "committer_email_pattern")
CLASSIC_STATUS_FIELDS = ("contexts", "checks", "strict", "url", "contexts_url", "enforcement_level")
CLASSIC_PR_FIELDS = ("dismiss_stale_reviews", "require_code_owner_reviews", "required_approving_review_count")
CLASSIC_BOOL_SECTIONS = ("required_signatures", "required_linear_history", "required_conversation_resolution",
                         "block_creations", "lock_branch", "allow_force_pushes", "allow_deletions", "allow_fork_syncing")
CLASSIC_FIELDS = ("required_status_checks", "required_pull_request_reviews", "enforce_admins", "restrictions",
                  *CLASSIC_BOOL_SECTIONS, "url", "enabled", "name", "protection_url")
CLASSIC_ACTORS = {"users": "User", "teams": "Team", "apps": "Integration"}
RULESET_IDENTITY = ("id", "source_type", "source", "enforcement")
RULESET_METADATA = ("name", "target", "bypass_actors", "current_user_can_bypass", "node_id", "_links", "conditions",
                    "rules", "created_at", "updated_at")


class Unverifiable(Exception):
    def __init__(self, source, message, code="incomplete-evidence"):
        super().__init__(message)
        self.finding = dict(code=code, source=source, message=message)


class PolicyTipChanged(Unverifiable):
    """The bound default branch no longer matches the local policy observation."""


def evidence(condition, source, message):
    if not condition:
        raise Unverifiable(source, message)


def fields(obj, required, optional=()):
    return isinstance(obj, dict) and set(required) <= obj.keys() <= set(required) | set(optional)


def flag(obj, name):
    return type(obj.get(name)) is bool


def text_fields(obj, *keys):
    return all(isinstance(obj[key], str) for key in keys if key in obj)


def count(value, maximum):
    return type(value) is int and 0 <= value <= maximum


def sorted_rows(rows):
    return sorted(rows, key=canonical)


def observed_at():
    return datetime.now(timezone.utc).isoformat(timespec="seconds")


def immutable_pin(value):
    return isinstance(value, str) and GITHUB_SHA.fullmatch(value) and len(set(value)) > 1


class GhTransport:
    def __init__(self, executable, budget=120):
        self.executable = executable
        self.deadline = time.monotonic() + budget

    def __call__(self, method, endpoint, payload=None):
        # An absolute URL bypasses gh's configured api_host override for relative endpoints.
        argv = [self.executable, "api", "--hostname", "github.com", "--method", method, "--include",
                "-H", "Accept: application/vnd.github+json", "-H", "X-GitHub-Api-Version: 2022-11-28",
                f"https://api.github.com{endpoint}"]
        if payload is not None:
            argv += ["--input", "-"]
        env = dict(os.environ, GH_PROMPT_DISABLED="1", GH_PAGER="cat", PAGER="cat", NO_COLOR="1",
                   GH_NO_UPDATE_NOTIFIER="1", GH_NO_EXTENSION_UPDATE_NOTIFIER="1", CLICOLOR_FORCE="0")
        for key in ("GH_DEBUG", "DEBUG", "GH_FORCE_TTY"):
            env.pop(key, None)
        deadline = min(self.deadline, time.monotonic() + 15)
        try:
            with (tempfile.TemporaryFile() if payload is not None else nullcontext(subprocess.DEVNULL)) as stdin:
                if payload is not None:
                    stdin.write(payload)
                    stdin.seek(0)
                return self.exchange(argv, env, stdin, deadline, endpoint)
        except subprocess.TimeoutExpired as exc:
            raise Unverifiable(endpoint, "GitHub request timed out", "transport-failed") from exc
        except OSError as exc:
            raise Unverifiable(endpoint, "Cannot run GitHub CLI", "transport-failed") from exc

    @staticmethod
    def exchange(argv, env, stdin, deadline, endpoint):
        with subprocess.Popen(argv, env=env, stdin=stdin, stdout=subprocess.PIPE,
                              stderr=subprocess.DEVNULL) as process, selectors.DefaultSelector() as selector:
            try:
                selector.register(process.stdout, selectors.EVENT_READ)
                raw = bytearray()
                while True:
                    remaining = deadline - time.monotonic()
                    if remaining <= 0 or not selector.select(remaining):
                        raise subprocess.TimeoutExpired(argv, 15)
                    chunk = os.read(process.stdout.fileno(), min(65536, MAX_BYTES + 1 - len(raw)))
                    if not chunk:
                        break
                    raw.extend(chunk)
                    if len(raw) > MAX_BYTES:
                        raise Unverifiable(endpoint, "GitHub response exceeds the read limit", "transport-failed")
                return process.wait(timeout=max(0, deadline - time.monotonic())), bytes(raw)
            finally:
                if process.returncode is None:
                    process.kill()


def http_response(raw, endpoint, process_status):
    parts = re.split(rb"\r?\n\r?\n", raw, maxsplit=1)
    if len(parts) != 2:
        raise Unverifiable(endpoint, "GitHub CLI did not return a complete HTTP response", "transport-failed")
    head, body = parts
    status_line, *lines = head.split(b"\n")
    status_line = status_line.removesuffix(b"\r")
    status = re.fullmatch(rb"HTTP/(?:1\.[01]|2(?:\.0)?|3(?:\.0)?) ([1-5][0-9]{2})(?: [ -~]*)?", status_line)
    if not status:
        raise Unverifiable(endpoint, "Invalid HTTP status from GitHub CLI", "invalid-response")
    headers = defaultdict(list)
    for line in lines:
        key, sep, value = line.partition(b":")
        if not sep or not re.fullmatch(rb"[A-Za-z0-9_-]+", key):
            raise Unverifiable(endpoint, "Invalid HTTP headers from GitHub CLI", "invalid-response")
        headers[key.lower()].append(value.strip())
    code = int(status[1])
    if code == 200 and process_status:
        raise Unverifiable(endpoint, "GitHub CLI failed while reading a successful HTTP response", "transport-failed")
    return code, headers, body


def json_response(headers, body, endpoint):
    try:
        media, = headers[b"content-type"]
        if media.split(b";")[0].strip().lower() not in (b"application/json", b"application/vnd.github+json"):
            raise ValueError("unexpected media type")
        return json.loads(body.decode("utf-8"), parse_constant=invalid_constant, object_pairs_hook=unique_object)
    except (ValueError, RecursionError) as exc:
        raise Unverifiable(endpoint, "GitHub did not return valid JSON evidence", "invalid-response") from exc


def page_links(headers, endpoint, number):
    """Read advertised page numbers without following response URLs."""
    seen = {}
    for header in headers[b"link"]:
        for entry in re.split(rb",\s*(?=<)", header):
            match = re.fullmatch(rb'\s*<([^<>]+)>;\s*rel="(next|prev|first|last)"\s*', entry)
            evidence(match, endpoint, "Unrecognized pagination link")
            relation = match[2].decode("ascii")
            evidence(relation not in seen, endpoint, "Repeated pagination link")
            try:
                query = parse_qs(urlsplit(match[1].decode("ascii")).query, keep_blank_values=True)
                page, = query.get("page", ())
                evidence(re.fullmatch(r"[1-9][0-9]{0,8}", page) and query.get("per_page") == [str(PAGE_SIZE)],
                         endpoint, "Pagination link has unexpected page parameters")
            except ValueError as exc:
                raise Unverifiable(endpoint, "Invalid pagination link") from exc
            seen[relation] = int(page)
    for relation, expected in (("first", 1), ("prev", number - 1), ("next", number + 1)):
        evidence(relation not in seen or seen[relation] == expected, endpoint, "Nonconsecutive pagination link")
    return seen


def check_rows(rows, app_key, source, *, optional_app=False):
    evidence(isinstance(rows, list), source, "Expected an array of structured status checks")
    checks = []
    for row in rows:
        required = ("context",) if optional_app else ("context", app_key)
        evidence(fields(row, required, (app_key,)) and valid_name(row["context"]),
                 source, "Status check is missing a valid context or App identity")
        app = row.get(app_key)
        unbound = type(app) is int and app == -1 or app is None and (not optional_app or app_key not in row)
        evidence(unbound or valid_app_id(app), source, "Status check has an invalid GitHub App ID")
        checks.append((row["context"], None if unbound else app))
    return sorted_rows(checks)


def classic_status(section, source, *, summary):
    evidence(fields(section, () if summary else ("contexts",), CLASSIC_STATUS_FIELDS) and
             text_fields(section, "url", "contexts_url"), source, "Classic status settings are incomplete")
    contexts = section.get("contexts", [])
    evidence(isinstance(contexts, list) and all(map(valid_name, contexts)), source,
             "Classic status contexts are incomplete")
    checks = check_rows(section.get("checks", []), "app_id", source)
    level = section.get("enforcement_level")
    evidence("enforcement_level" not in section or level in ("off", "non_admins", "everyone"),
             source, "Unrecognized classic status enforcement level")
    evidence("strict" not in section or flag(section, "strict"), source, "Malformed classic strict setting")
    evidence(not (level == "off" and (checks or contexts)) and (summary or checks or contexts or level == "off"),
             source, "Classic status enforcement is contradictory")
    facts = {key: section[key] for key in ("strict", "enforcement_level") if key in section}
    facts.update({key: value for key, value in (("contexts", sorted(contexts)), ("checks", checks)) if key in section})
    return facts


def classic_checks(status):
    checks = list(status.get("checks", []))
    contexts = status.get("contexts", [])
    structured = dict(checks)
    aliases = Counter(contexts)
    checks.extend((name, None) for name in contexts if name not in structured)
    # A compatibility alias is consumed once. Repeating it within this declaration is ambiguous.
    checks.extend((name, app) for name, app in structured.items() if aliases[name] > 1)
    return sorted_rows(checks)


def classic_actor_section(section, source, *urls):
    evidence(fields(section, (), (*CLASSIC_ACTORS, *urls)) and text_fields(section, *urls), source,
             "Unrecognized classic actor section")
    groups = {}
    for name in CLASSIC_ACTORS.keys() & section.keys():
        rows = section[name]
        evidence(isinstance(rows, list) and all(isinstance(row, dict) and positive_id(row.get("id")) for row in rows),
                 source, "Malformed classic actors")
        ids = [row["id"] for row in rows]
        groups[name] = sorted(ids)
    return groups


def classic_review(section, source, *, summary=False, v2=False):
    optional = ("require_last_push_approval", "url", "dismissal_restrictions", "bypass_pull_request_allowances")
    required = CLASSIC_PR_FIELDS
    if summary:
        optional += (required[-1],)
        required = required[:-1]
    evidence(fields(section, required, optional) and text_fields(section, "url") and
             flag(section, "dismiss_stale_reviews") and
             flag(section, "require_code_owner_reviews") and
             ("required_approving_review_count" not in section or count(section["required_approving_review_count"], 6)) and
             ("require_last_push_approval" not in section or flag(section, "require_last_push_approval")),
             source, "Classic PR review settings are incomplete")
    review = dict(flags={key: section[key] for key in (*CLASSIC_PR_FIELDS, "require_last_push_approval")
                         if key in section})
    if "dismissal_restrictions" in section:
        groups = classic_actor_section(section["dismissal_restrictions"], source, "url", "users_url", "teams_url")
        if v2:
            review["dismissal_restrictions"] = groups
    if "bypass_pull_request_allowances" in section:
        groups = classic_actor_section(section["bypass_pull_request_allowances"], source)
        evidence(all(len(ids) == len(set(ids)) for ids in groups.values()), source, "Repeated classic PR bypass actor")
        review["bypass"] = groups
    return review


def classic_protection(document, source, *, summary=False, v2=False):
    required = () if summary else ("enforce_admins",)
    evidence(fields(document, required, CLASSIC_FIELDS) and text_fields(document, "url", "name", "protection_url") and
             ("enabled" not in document or flag(document, "enabled")), source, "Unrecognized classic protection")
    facts = {key: document[key] for key in ("enabled",) if key in document}
    for key in (*CLASSIC_BOOL_SECTIONS, "enforce_admins"):
        if key in document:
            section = document[key]
            evidence(fields(section, ("enabled",), ("url",)) and flag(section, "enabled") and
                     text_fields(section, "url"), source, "Malformed classic protection setting")
            facts[key] = section["enabled"]
    if "restrictions" in document:
        groups = classic_actor_section(document["restrictions"], source, "url", "users_url", "teams_url", "apps_url")
        facts["restrictions"] = groups if v2 else True
    if "required_status_checks" in document:
        facts["status"] = classic_status(document["required_status_checks"], source, summary=summary)
    if "required_pull_request_reviews" in document:
        facts["review"] = classic_review(document["required_pull_request_reviews"], source, summary=summary, v2=v2)
    return facts


def ruleset_bypass(rows, source, owner_type):
    evidence(isinstance(rows, list), source, "Ruleset bypass actors are not visible as an array")
    actors = []
    for row in rows:
        evidence(fields(row, ("actor_type", "bypass_mode"), ("actor_id",)), source, "Incomplete ruleset bypass actor")
        kind, mode, actor_id = row["actor_type"], row["bypass_mode"], row.get("actor_id")
        identified = (
            (kind in NUMBERED_ACTORS and positive_id(actor_id))
            or (kind == "OrganizationAdmin" and owner_type in (None, "Organization")
                and (actor_id is None or type(actor_id) is int and actor_id >= 0))
            or (kind == "DeployKey" and "actor_id" in row and actor_id is None and mode != "pull_request")
        )
        evidence(identified and mode in ("always", "pull_request", "exempt"), source,
                 "Unrecognized ruleset bypass actor or mode")
        actors.append(dict(actor_type=kind, actor_id=None if kind == "OrganizationAdmin" else actor_id,
                           bypass_mode=mode))
    evidence(len({canonical(row) for row in actors}) == len(actors), source, "Repeated ruleset bypass actor")
    return sorted_rows(actors)


def app_workflows(params, source):
    evidence(fields(params, ("workflows",), ("do_not_enforce_on_create",)) and
             ("do_not_enforce_on_create" not in params or flag(params, "do_not_enforce_on_create")) and
             isinstance(params["workflows"], list) and params["workflows"], source,
             "Incomplete workflow rule")
    for row in params["workflows"]:
        evidence(fields(row, ("path", "repository_id"), ("ref", "sha")) and
                 valid_name(row["path"]) and positive_id(row["repository_id"]) and
                 ("ref" not in row or valid_name(row["ref"])) and
                 ("sha" not in row or isinstance(row["sha"], str) and GITHUB_SHA.fullmatch(row["sha"])),
                 source, "Incomplete workflow file reference")
    return dict(params, workflows=sorted_rows(params["workflows"]))


def other_branch_rule(kind, params):
    """Recognize documented unrelated shapes without interpreting their policy."""
    if kind in NO_PARAMETERS:
        return params is None
    if kind == "update":
        return params is None or (fields(params, ("update_allows_fetch_and_merge",)) and
                                  flag(params, "update_allows_fetch_and_merge"))
    if kind in PATTERNS:
        return (fields(params, ("operator", "pattern"), ("name", "negate")) and
                params["operator"] in ("starts_with", "ends_with", "contains", "regex") and
                all(isinstance(params[key], str) for key in ("name", "pattern") if key in params) and
                ("negate" not in params or flag(params, "negate")))
    if kind == "required_deployments":
        return (fields(params, ("required_deployment_environments",)) and
                isinstance(params["required_deployment_environments"], list) and
                all(map(valid_name, params["required_deployment_environments"])))
    if kind == "code_scanning":
        keys = ("tool", "alerts_threshold", "security_alerts_threshold")
        return (fields(params, ("code_scanning_tools",)) and isinstance(params["code_scanning_tools"], list) and
                bool(params["code_scanning_tools"]) and
                all(fields(tool, keys) and valid_name(tool["tool"]) and
                    tool["alerts_threshold"] in ("none", "errors", "errors_and_warnings", "all") and
                    tool["security_alerts_threshold"] in ("none", "critical", "high_or_higher", "medium_or_higher", "all")
                    for tool in params["code_scanning_tools"]))
    if kind == "merge_queue":
        limits = dict(check_response_timeout_minutes=360, max_entries_to_build=100, max_entries_to_merge=QUEUE_MAX_MEMBERS,
                      min_entries_to_merge=100, min_entries_to_merge_wait_minutes=360)
        return (fields(params, (*limits, "grouping_strategy", "merge_method")) and
                all(count(params[key], maximum) for key, maximum in limits.items()) and
                params["check_response_timeout_minutes"] > 0 and
                params["grouping_strategy"] in QUEUE_STRATEGIES and params["merge_method"] in QUEUE_METHODS)
    return False


def caller_bypass_mode(document, source):
    if "current_user_can_bypass" not in document:
        return None
    mode = document["current_user_can_bypass"]
    evidence(mode in ("always", "pull_requests_only", "exempt", "never"), source,
             "Unrecognized caller ruleset bypass mode")
    return mode


def bypass_consistent(actors, mode, source):
    evidence(actors or mode in (None, "never"), source,
             "Caller bypass contradicts the empty ruleset bypass actor list")


def reviewer_requirements(rows, source):
    evidence(isinstance(rows, list), source, "Expected an array of required PR reviewers")
    reviewers = []
    for row in rows:
        evidence(fields(row, ("reviewer", "file_patterns", "minimum_approvals")) and
                 fields(row["reviewer"], ("type", "id")) and row["reviewer"]["type"] == "Team" and
                 positive_id(row["reviewer"]["id"]) and
                 isinstance(row["file_patterns"], list) and all(map(valid_name, row["file_patterns"])) and
                 type(row["minimum_approvals"]) is int and row["minimum_approvals"] >= 0,
                 source, "Unrecognized required PR reviewer")
        reviewers.append(dict(row, file_patterns=sorted(row["file_patterns"])))
    return sorted_rows(reviewers)


def branch_rule(row, source, *, applied=False, v2=False):
    required = ("type", "ruleset_id", "ruleset_source_type", "ruleset_source") if applied else ("type",)
    evidence(fields(row, required, ("parameters",)) and
             valid_name(row["type"]), source, "Expected an identifiable branch rule")
    kind, params = row["type"], row.get("parameters")
    if kind == "required_status_checks":
        evidence(fields(params, ("required_status_checks", "strict_required_status_checks_policy"),
                        ("do_not_enforce_on_create",)) and flag(params, "strict_required_status_checks_policy") and
                 ("do_not_enforce_on_create" not in params or flag(params, "do_not_enforce_on_create")),
                 source, "Incomplete ruleset status-check parameters")
        checks = check_rows(params["required_status_checks"], "integration_id", source, optional_app=True)
        evidence(checks, source, "Active status-check rule has no checks")
        params = dict(params, required_status_checks=checks)
    elif kind == "pull_request":
        optional = ("allowed_merge_methods", "require_extra_approval_for_unattributed_changes")
        if v2:
            optional += ("required_reviewers",)
        evidence(fields(params, (*PR_FLAGS, "required_approving_review_count"), optional) and
                 all(flag(params, key) for key in PR_FLAGS) and count(params["required_approving_review_count"], 10) and
                 ("require_extra_approval_for_unattributed_changes" not in params or
                  flag(params, "require_extra_approval_for_unattributed_changes")),
                 source, "Incomplete or unsupported pull request rule")
        if "allowed_merge_methods" in params:
            methods = params["allowed_merge_methods"]
            evidence(isinstance(methods, list) and methods and
                     all(method in ("merge", "squash", "rebase") for method in methods) and
                     len(set(methods)) == len(methods), source, "Unrecognized allowed merge methods")
            params = dict(params, allowed_merge_methods=sorted(methods))
        if "required_reviewers" in params:
            params = dict(params)
            reviewers = reviewer_requirements(params.pop("required_reviewers"), source)
            if reviewers:
                params["required_reviewers"] = reviewers
    elif kind == "workflows":
        params = app_workflows(params, source)
    else:
        evidence(other_branch_rule(kind, params) and (params is not None or "parameters" not in row),
                 source, "Unrecognized or incomplete active branch rule")
        if v2 and kind == "required_deployments":
            params = dict(params, required_deployment_environments=sorted(params["required_deployment_environments"]))
        elif v2 and kind == "code_scanning":
            params = dict(params, code_scanning_tools=sorted_rows(params["code_scanning_tools"]))
    return dict(type=kind, parameters=params)


class GitHub:
    def __init__(self, plan, transport):
        self.plan = plan
        self.v2 = "github" in plan
        self.repo = plan["repo"]
        self.owner = self.repo.split("/")[0]
        self.repo_endpoint = f"/repos/{self.repo}"
        branch = quote(plan["branch"], safe="")
        self.branch_endpoint = f"{self.repo_endpoint}/branches/{branch}"
        self.protection = f"{self.branch_endpoint}/protection"
        self.branch_rules = f"{self.repo_endpoint}/rules/branches/{branch}"
        self.index = f"{self.repo_endpoint}/rulesets"
        self.transport = transport
        self.calls = 0

    def get(self, endpoint, *, classic_absence=False):
        self.calls += 1
        if self.calls > MAX_CALLS:
            raise Unverifiable(endpoint, "GitHub read exhausted its total call budget", "transport-failed")
        process_status, raw = self.transport("GET", endpoint)
        if len(raw) > MAX_BYTES:
            raise Unverifiable(endpoint, "GitHub response exceeds the read limit", "transport-failed")
        code, headers, body = http_response(raw, endpoint, process_status)
        if code != 200 and not (code == 404 and classic_absence):
            raise Unverifiable(endpoint, f"GitHub returned HTTP {code}; check read access and retry", "http-status")
        value = json_response(headers, body, endpoint)
        if code == 404:
            if isinstance(value, dict) and value.get("message") == "Branch not protected":
                return None, headers
            raise Unverifiable(endpoint, "HTTP 404 did not establish classic protection absence", "http-status")
        evidence(value is not None, endpoint, "GitHub returned null instead of evidence")
        return value, headers

    def record(self, endpoint, view, **facts):
        # Omitted keys stay omitted: a fallback can complete an inventory without having the same visibility.
        self.records[endpoint] = dict(view=view, facts=facts)
        return facts

    def paged(self, endpoint, normalize, parent_query=""):
        seen = set()
        inventory = []
        last_page = None
        advertised_through = 0
        for number in range(1, MAX_PAGES + 1):
            page_path = f"{endpoint}?{parent_query}per_page={PAGE_SIZE}&page={number}"
            rows, headers = self.get(page_path)
            evidence(isinstance(rows, list) and len(rows) <= PAGE_SIZE and
                     all(isinstance(row, dict) for row in rows), page_path, "Expected a bounded array of objects")
            try:
                entries = {canonical(row) for row in rows}
            except (ValueError, RecursionError) as exc:
                raise Unverifiable(page_path, "Cannot normalize paged evidence") from exc
            evidence(len(entries) == len(rows) and seen.isdisjoint(entries), page_path, "Repeated paged entries")
            seen.update(entries)
            links = page_links(headers, page_path, number)
            last = links.get("last")
            next_page = links.get("next", 0)
            evidence(last is None or last_page is None or last == last_page, page_path, "Last page changed")
            if last is not None:
                last_page = last
            advertised_through = max(advertised_through, next_page, last or 0)
            evidence(last_page is None or
                     (advertised_through <= last_page and (number <= last_page or
                                                           (number == last_page + 1 and not rows))),
                     page_path, "Pages contradicted the reported last page")
            evidence(rows or number > advertised_through, page_path, "An advertised page is empty")
            evidence(len(rows) == PAGE_SIZE or number >= advertised_through, page_path,
                     "A short page contradicts the pagination links")
            facts = [normalize(row, page_path) for row in rows]
            inventory.extend(facts)
            yield from facts
            if len(rows) < PAGE_SIZE:
                # Page boundaries and links validate the scan, not its inventory.
                self.record(endpoint, "repository", rows=sorted_rows(inventory))
                return
        raise Unverifiable(endpoint, "No short page confirmed the end of the inventory within the page budget")

    def binding(self, bound_repo_id):
        repo, _ = self.get(self.repo_endpoint)
        owner = repo.get("owner") if isinstance(repo, dict) else None
        if not (isinstance(owner, dict) and valid_name(owner.get("login")) and
                owner["login"].lower() == self.owner and owner.get("type") in ("User", "Organization") and
                positive_id(repo.get("id")) and valid_name(repo.get("full_name")) and
                repo["full_name"].lower() == self.repo and repo.get("default_branch") == self.plan["branch"]):
            raise Unverifiable(self.repo_endpoint, "Live repository or default branch does not bind to the plan",
                               "live-binding")
        if bound_repo_id is not None and repo["id"] != bound_repo_id:
            raise Unverifiable(self.repo_endpoint, "GitHub repository ID changed during readback; retry",
                               "snapshot-changed")
        if self.v2 and repo["id"] != self.plan["github"]["repository_id"]:
            raise Unverifiable(self.repo_endpoint, "Live repository ID does not bind to the plan", "live-binding")
        repository = self.record(self.repo_endpoint, "repository", id=repo["id"], full_name=repo["full_name"].lower(),
                                  default_branch=repo["default_branch"], owner=owner["login"].lower(),
                                  owner_type=owner["type"])
        if getattr(self, "owner_readback", False):
            evidence(repo.get("allow_auto_merge") is False, self.repo_endpoint,
                     "Admission hold requires GitHub auto-merge to be off")
        branch, _ = self.get(self.branch_endpoint)
        if not (isinstance(branch, dict) and branch.get("name") == self.plan["branch"]):
            raise Unverifiable(self.branch_endpoint, "Live branch name does not bind to the plan", "live-binding")
        commit = branch.get("commit")
        tip = commit.get("sha") if isinstance(commit, dict) else None
        if tip != self.plan["policy_sha"]:
            error = PolicyTipChanged if immutable_pin(tip) else Unverifiable
            raise error(self.branch_endpoint, "Live default-branch tip differs; update and review a new plan",
                        "live-binding")
        key = "required_approving_review_count"
        evidence(flag(branch, "protected") and (key not in branch or count(branch[key], 6)),
                  self.branch_endpoint, "Branch protection facts are incomplete")
        summary = classic_protection(branch.get("protection"), self.branch_endpoint, summary=True, v2=self.v2)
        facts = {key: branch[key]} if key in branch else {}
        branch_facts = self.record(self.branch_endpoint, "branch", name=branch["name"], tip=branch["commit"]["sha"],
                                   protected=branch["protected"], classic=summary, **facts)
        return repository, branch_facts

    def classic(self, owner_type, branch):
        document, _ = self.get(self.protection, classic_absence=True)
        summary = branch["classic"]
        approval_count = branch.get("required_approving_review_count")
        summary_status = summary.get("status", {})
        summary_level = summary_status.get("enforcement_level")
        contexts = summary_status.get("contexts", [])
        summary_checks = summary_status.get("checks", [])
        if document is None:
            positive = (summary.get("enabled") or approval_count or contexts or summary_checks or
                        summary_level in ("non_admins", "everyone") or
                        {"review", "restrictions", "enforce_admins"} & summary.keys() or
                        any(summary.get(key) for key in CLASSIC_BOOL_SECTIONS))
            evidence(not positive, self.protection, "Classic absence contradicts the branch protection summary")
            self.record(self.protection, "classic-root", present=False)
            return None
        settings = classic_protection(document, self.protection, v2=self.v2)
        self.record(self.protection, "classic-root", present=True, settings=settings)
        evidence(branch["protected"] and summary.get("enabled", True) and settings.get("enabled", True) and
                 all(summary[key] == settings[key] for key in (*CLASSIC_BOOL_SECTIONS, "enforce_admins")
                      if key in summary and key in settings), self.protection,
                 "Classic protection contradicts the branch protection summary")
        if self.v2 and "restrictions" in summary and "restrictions" in settings:
            evidence(all(settings["restrictions"].get(key) == ids for key, ids in summary["restrictions"].items()),
                     self.protection, "Classic push restrictions contradict the branch protection summary")
        status = settings.get("status", {})
        checks = classic_checks(status)
        evidence(set(contexts) <= {name for name, _ in checks} and set(summary_checks) <= set(checks) and
                 (summary_level is None or bool(checks) == (summary_level != "off")) and
                 all(summary_status[key] == status[key] for key in ("strict", "enforcement_level")
                     if key in summary_status and key in status),
                 self.protection, "Classic status requirements contradict the branch protection summary")
        review = settings.get("review")
        pr_summary = summary.get("review", {})
        evidence((review is not None or not pr_summary) and
                 (approval_count is None or
                  approval_count == (review["flags"]["required_approving_review_count"] if review else 0)),
                 self.protection, "Classic PR reviews contradict the branch protection summary")
        actors = []
        if review is not None:
            groups = review.get("bypass", {})
            dismissal = review.get("dismissal_restrictions", {})
            review_flags = {"require_last_push_approval": False} | review["flags"]
            if groups.keys() != CLASSIC_ACTORS.keys():
                endpoint = f"{self.protection}/required_pull_request_reviews"
                detail, _ = self.get(endpoint)
                subresource = self.record(endpoint, "classic-review", **classic_review(detail, endpoint, v2=self.v2))
                expanded = subresource.get("bypass", {})
                confirmed = {"require_last_push_approval": False} | subresource["flags"]
                other = subresource.get("dismissal_restrictions", {})
                evidence(review_flags == confirmed and all(expanded.get(key) == value for key, value in groups.items())
                         and all(other[key] == ids for key, ids in dismissal.items() if key in other),
                          endpoint, "Classic PR review responses disagree")
                personal_absence = owner_type == "User" and "bypass" not in review and "bypass" not in subresource
                evidence(expanded.keys() == CLASSIC_ACTORS.keys() or personal_absence, endpoint,
                         "Classic PR bypass allowances are incomplete")
                groups = expanded
                dismissal = dismissal | other
            evidence(all(review_flags.get(key) == value for key, value in pr_summary.get("flags", {}).items()) and
                     all(groups.get(key) == ids for key, ids in pr_summary.get("bypass", {}).items()) and
                     all(dismissal.get(key) == ids for key, ids in pr_summary.get("dismissal_restrictions", {}).items()),
                     self.protection, "Classic PR review settings contradict the branch protection summary")
            actors = [dict(actor_type=kind, actor_id=actor_id, bypass_mode="pull_request")
                      for key, kind in CLASSIC_ACTORS.items()
                      for actor_id in groups.get(key, ())]
        if not settings["enforce_admins"]:
            actors.append(dict(actor_type="ImplicitAdmin", actor_id=None, bypass_mode="always"))
        return dict(checks=checks, review=review, bypass=sorted_rows(actors))

    def provenance(self, row, endpoint, branch_rule_row=False):
        prefix = "ruleset_" if branch_rule_row else ""
        ruleset_id, kind, name = (row.get(prefix + field) for field in ("id", "source_type", "source"))
        evidence(positive_id(ruleset_id) and kind in ("Repository", "Organization", "Enterprise") and
                 valid_name(name), endpoint, "Ruleset provenance is incomplete")
        name = name.lower()
        evidence((kind == "Repository" and name == self.repo) or
                 kind == "Organization" and name == self.owner or kind == "Enterprise",
                 endpoint, "Ruleset provenance does not bind to this repository")
        return ruleset_id, kind, name

    def ruleset_document(self, document, endpoint, owner_type, *, detail=False):
        required = (*RULESET_IDENTITY, "target", "rules") if detail else RULESET_IDENTITY
        evidence(fields(document, required, RULESET_METADATA) and
                 document["enforcement"] in ("active", "disabled", "evaluate") and
                 ("target" not in document or document["target"] in ("branch", "tag", "push", "repository")) and
                 text_fields(document, "name", "node_id", "created_at", "updated_at") and
                 (document.get("conditions") is None or isinstance(document["conditions"], dict)),
                 endpoint, "Ruleset evidence is incomplete or malformed")
        if "_links" in document:
            links = document["_links"]
            evidence(fields(links, (), ("self", "html")) and
                     all((key == "html" and item is None) or
                         (fields(item, (), ("href",)) and text_fields(item, "href")) for key, item in links.items()),
                     endpoint, "Malformed ruleset links")
        facts = dict(identity=self.provenance(document, endpoint), enforcement=document["enforcement"])
        if "target" in document:
            facts["target"] = document["target"]
        mode = caller_bypass_mode(document, endpoint)
        if mode is not None:
            facts["caller_bypass"] = mode
        if "bypass_actors" in document:
            facts["bypass"] = ruleset_bypass(document["bypass_actors"], endpoint, owner_type)
            bypass_consistent(facts["bypass"], mode, endpoint)
        if "rules" in document:
            rows = document["rules"]
            evidence(isinstance(rows, list) and all(isinstance(row, dict) and valid_name(row.get("type")) for row in rows),
                     endpoint, "Ruleset rule inventory is malformed")
        return facts

    def ruleset_facts(self, document, endpoint, owner_type, *, applicable, detail=False):
        facts = self.ruleset_document(document, endpoint, owner_type, detail=detail)
        if "rules" in document:
            rows = document["rules"]
            facts["rules"] = sorted_rows(branch_rule(row, endpoint) for row in rows) if applicable else sorted_rows(rows)
        return facts

    def applied_rules(self):

        def applied_facts(row, endpoint):
            provenance = self.provenance(row, endpoint, branch_rule_row=True)
            evidence(provenance[1] != "Enterprise", endpoint, "Cannot inventory an enterprise ruleset")
            return provenance, branch_rule(row, endpoint, applied=True, v2=self.v2)

        applied = defaultdict(list)
        seen = set()
        for provenance, rule in self.paged(self.branch_rules, applied_facts):
            identity = provenance, canonical(rule)
            evidence(identity not in seen, self.branch_rules, "Repeated normalized branch rule")
            seen.add(identity)
            applied[provenance].append(rule)
        return applied

    def rulesets_v1(self, owner_type):
        applied = self.applied_rules()
        applied_ids = {identity[0] for identity in applied}

        def index_facts(row, endpoint):
            ruleset_id = row.get("id")
            return self.ruleset_facts(row, endpoint, owner_type, applicable=positive_id(ruleset_id)
                                      and ruleset_id in applied_ids)

        index = {}
        for row in self.paged(self.index, index_facts, parent_query="includes_parents=true&"):
            ruleset_id = row["identity"][0]
            evidence(ruleset_id not in index, self.index, "Ruleset index has a repeated identity")
            index[ruleset_id] = row

        rulesets = {}
        for identity, rules in sorted(applied.items()):
            ruleset_id, kind, name = identity
            summary = index.get(ruleset_id, {})
            evidence(summary.get("identity") == identity and summary["enforcement"] == "active" and
                     summary.get("target", "branch") == "branch" and
                     (kind != "Organization" or owner_type == "Organization"), self.index,
                     "Applied branch rules did not reconcile with the inherited ruleset index")
            rules = sorted_rows(rules)
            evidence("rules" not in summary or summary["rules"] == rules, self.index,
                     "Ruleset index and applied branch rules disagree")
            endpoint = f"{self.index}/{ruleset_id}?includes_parents=true"
            detail = self.ruleset_detail(endpoint, "repository", owner_type, identity, rules)
            views = [summary, detail]
            if kind == "Organization" and "bypass" not in detail:
                endpoint = f"/orgs/{name}/rulesets/{ruleset_id}"
                views.append(self.ruleset_detail(endpoint, "organization", owner_type, identity, rules))
            actors = views[-1].get("bypass", detail.get("bypass"))
            evidence(actors is not None, endpoint, "Ruleset bypass actors are not visible as an array")
            modes = {view["caller_bypass"] for view in views if "caller_bypass" in view}
            evidence(all(view.get("bypass", actors) == actors for view in views) and
                     len(modes) <= 1 and (actors or modes <= {"never"}), endpoint,
                     "Ruleset views disagree about bypass actors or caller bypass mode")
            label = f"ruleset:{kind}:{name}:{ruleset_id}"
            rulesets[label] = dict(rules=rules, bypass=actors)
        return rulesets

    def ruleset_detail(self, endpoint, view, owner_type, identity, rules):
        document, _ = self.get(endpoint)
        facts = self.ruleset_facts(document, endpoint, owner_type, applicable=True, detail=True)
        evidence(facts["identity"] == identity and facts["enforcement"] == "active" and
                 facts["target"] == "branch" and facts["rules"] == rules,
                 endpoint, "Ruleset detail did not reconcile with applied branch rules")
        return self.record(endpoint, view, **facts)

    def rulesets_v2(self, owner_type):
        # GitHub's applied rules are the inventory; source details supply only bypass actors.
        applied = self.applied_rules()
        evidence(len({identity[0] for identity in applied}) == len(applied), self.branch_rules,
                 "Applied branch rules disagree on the source of a ruleset")
        rulesets = {}
        for (ruleset_id, kind, name), rules in sorted(applied.items()):
            evidence(kind != "Organization" or owner_type == "Organization", self.branch_rules,
                     "Applied organization ruleset does not bind to the repository owner")
            root = f"/orgs/{name}/rulesets" if kind == "Organization" else self.index
            endpoint = f"{root}/{ruleset_id}"
            detail, _ = self.get(endpoint)
            evidence(isinstance(detail, dict) and positive_id(detail.get("id")) and detail["id"] == ruleset_id,
                     endpoint, "Ruleset detail ID does not match the applied ruleset")
            evidence(detail.get("enforcement") == "active", endpoint, "Applied ruleset detail is not active")
            mode = caller_bypass_mode(detail, endpoint)
            actors = ruleset_bypass(detail.get("bypass_actors"), endpoint, owner_type)
            bypass_consistent(actors, mode, endpoint)
            if getattr(self, "owner_readback", False):
                settings = self.owner_rule(detail, endpoint, owner_type)
                evidence(settings["identity"] == (ruleset_id, kind, name) and
                         settings["target"] == "branch" and settings["rules"] == sorted_rows(rules),
                         endpoint, "Ruleset settings disagree with its applied branch rules")
                self.owner_rules[ruleset_id] = settings
            self.record(endpoint, kind.lower(), bypass=actors)
            label = f"ruleset:{kind}:{name}:{ruleset_id}"
            rulesets[label] = dict(id=ruleset_id, scope=kind, rules=sorted_rows(rules), bypass=actors)
        return rulesets

    def workflow_source(self, repository):
        desired = self.plan["github"]["recorded_review"]
        name = desired["source_repository"]
        if name == self.repo:
            return repository["id"]
        endpoint = f"/repos/{name}"
        obj, _ = self.get(endpoint)
        evidence(isinstance(obj, dict) and positive_id(obj.get("id")) and
                 valid_name(obj.get("full_name")) and obj["full_name"].lower() == name,
                 endpoint, "Cannot bind the workflow source to the declared repository")
        self.record(endpoint, "workflow-source", id=obj["id"], full_name=name)
        return obj["id"]

    def owner_rule(self, document, endpoint, owner_type):
        facts = self.ruleset_document(document, endpoint, owner_type, detail=True)
        evidence(valid_name(document.get("name")) and isinstance(document.get("conditions"), dict)
                 and valid_name(document.get("updated_at")) and "bypass" in facts,
                 endpoint, "Ruleset name, targeting, generation or bypass actors are unavailable")
        # Caller access is not part of the ruleset generation.
        facts.pop("caller_bypass", None)
        return dict(facts, name=document["name"], conditions=document["conditions"],
                    updated_at=document["updated_at"],
                    rules=sorted_rows(branch_rule(row, endpoint, v2=True) for row in document["rules"]))

    def pinned_workflow(self, desired, *, store=True):
        def git_object(endpoint):
            if endpoint not in self.git_objects:
                self.git_objects[endpoint], _ = self.get(endpoint)
            return self.git_objects[endpoint]

        root = f"/repos/{desired['source_repository']}/git"
        pin = desired["sha"]
        endpoint = f"{root}/commits/{pin}"
        commit = git_object(endpoint)
        tree = commit.get("tree") if isinstance(commit, dict) else None
        evidence(isinstance(tree, dict) and immutable_pin(tree.get("sha")) and commit.get("sha") == pin,
                 endpoint, "Cannot bind the declared workflow pin to a commit and tree")
        if store:
            self.record(endpoint, "workflow-commit", sha=pin, tree=tree["sha"])
        oid = tree["sha"]
        parts = desired["path"].split("/")
        for i, part in enumerate(parts):
            endpoint = f"{root}/trees/{oid}"
            tree = git_object(endpoint)
            evidence(isinstance(tree, dict) and tree.get("sha") == oid and tree.get("truncated") is False and
                     isinstance(tree.get("tree"), list) and all(isinstance(row, dict) for row in tree["tree"]),
                     endpoint, "Cannot read the complete pinned workflow tree")
            rows = [row for row in tree["tree"] if row.get("path") == part]
            modes = ("040000",) if i < len(parts) - 1 else ("100644", "100755")
            kind = "tree" if i < len(parts) - 1 else "blob"
            evidence(len(rows) == 1 and rows[0].get("type") == kind and rows[0].get("mode") in modes and
                     immutable_pin(rows[0].get("sha")), endpoint, "Pin does not establish a regular workflow file")
            oid = rows[0]["sha"]
            if store:
                self.record(endpoint, "workflow-tree", path=part, sha=oid, mode=rows[0]["mode"])
        return oid

    def producer_pins(self):
        pins = {}
        for name, row in self.plan["producers"].items():
            if "sha" not in row:
                continue
            desired = dict(source_repository=self.repo, path=row["workflow"], sha=row["sha"])
            blob = self.pinned_workflow(desired, store=False)
            current = (blob if row["sha"] == self.plan["policy_sha"] else
                       self.pinned_workflow(dict(desired, sha=self.plan["policy_sha"]), store=False))
            pins[name] = dict(sha=row["sha"], path=row["workflow"], expected_blob=blob, policy_blob=current)
        if pins:
            self.record(self.repo_endpoint + "#producer-pins", "producer-pins", pins=pins)
        return pins

    def snapshot(self, bound_repo_id=None):
        self.records = {}
        self.owner_rules = {}
        self.git_objects = {}
        repository, branch = self.binding(bound_repo_id)
        owner_type = repository["owner_type"]
        classic = self.classic(owner_type, branch)
        if self.v2:
            rulesets = self.rulesets_v2(owner_type)
        else:
            rulesets = self.rulesets_v1(owner_type)
            evidence(branch["protected"] == (classic is not None or bool(rulesets)), self.branch_endpoint,
                     "Branch protection flag does not reconcile with classic and applied ruleset evidence")
        snapshot = dict(repo_id=repository["id"], owner_type=owner_type, classic=classic, rulesets=rulesets,
                        records=self.records)
        if self.v2:
            github = self.plan["github"]
            desired = github["recorded_review"]
            snapshot["classic_settings"] = self.records[self.protection]["facts"].get("settings")
            source_id = self.workflow_source(repository)
            snapshot["workflow_source_id"] = source_id
            for ruleset in rulesets.values():
                if ruleset["id"] == github["rulesets"]["recorded_review"] and ruleset["scope"] == "Organization":
                    workflows = [row for rule in ruleset["rules"] if rule["type"] == "workflows"
                                 for row in rule["parameters"]["workflows"]]
                    if any(workflow_matches(row, desired, source_id) for row in workflows):
                        snapshot["workflow_blob"] = self.pinned_workflow(desired)
            snapshot["producer_pins"] = self.producer_pins()
        return snapshot

    def owner_snapshot(self, operation, *, pilot=None, producer_collector=None, bound_repo_id=None):
        self.owner_readback = True
        snapshot = self.snapshot(bound_repo_id)
        preview = digest(snapshot["records"])
        evidence(not any(rule["type"] == "merge_queue" for rs in snapshot["rulesets"].values()
                         for rule in rs["rules"]), self.branch_rules, "Admission hold requires merge queue off")
        # Inventory repository rulesets including inactive and off-target creates. Never infer absence from 404.
        def index_rule(document, endpoint):
            row = self.ruleset_document(document, endpoint, snapshot["owner_type"])
            evidence(valid_name(document.get("name")) and "target" in row, endpoint,
                     "Repository ruleset index is missing a name or target")
            row.pop("caller_bypass", None)
            return dict(row, name=document["name"], updated_at=document.get("updated_at"))

        index = {}
        for row in self.paged(self.index, index_rule, parent_query="includes_parents=false&"):
            rule_id, scope, _ = row["identity"]
            evidence(scope == "Repository" and rule_id not in index, self.index, "Ambiguous repository ruleset index")
            index[rule_id] = row
        role = operation["role"]
        rule_id = self.plan["github"]["rulesets"][role]
        if operation["change"] == "create":
            # Names are also read for inactive and non-applying rules; the applied rules alone cannot prove uniqueness.
            matches = [row["identity"][0] for row in index.values()
                       if row["name"].casefold() == operation["name"].casefold()]
            evidence(len(matches) <= 1, self.index, "Ambiguous create: more than one ruleset has the operation name")
            rule_id = matches[0] if matches else None
        present = role == "recorded_review" or rule_id in index
        if present and rule_id not in self.owner_rules:
            root = f"/orgs/{self.owner}/rulesets" if role == "recorded_review" else self.index
            endpoint = f"{root}/{rule_id}"
            detail, _ = self.get(endpoint)
            self.owner_rules[rule_id] = self.owner_rule(detail, endpoint, snapshot["owner_type"])
        target = self.owner_rules.get(rule_id) if present else None
        if role == "branch" and target is not None:
            row = index[rule_id]
            evidence(all(row[key] == target.get(key) for key in ("identity", "name", "target", "enforcement")),
                     self.index, "Repository ruleset index and detail disagree")
        if operation["change"] == "create" and target is not None:
            evidence(target["name"] == operation["name"], self.index, "Create marker does not bind to its ruleset")

        review = self.plan["github"]["recorded_review"]
        pins = {review["sha"]: self.pinned_workflow(review, store=False)}
        if operation["change"] == "repin":
            pin = operation["sha"]
            pins[pin] = self.pinned_workflow(dict(review, sha=pin), store=False)
        self.record(self.repo_endpoint + "#owner", "owner", allow_auto_merge=False,
                    rulesets=list(self.owner_rules.values()), review_pins=pins)
        state = dict(preview_sha256=preview, repository=snapshot["repo_id"], source=snapshot["workflow_source_id"],
                     classic=snapshot["classic_settings"], effective=snapshot["rulesets"],
                     rules=[self.owner_rules[key] for key in sorted(self.owner_rules)],
                     index=[index[key] for key in sorted(index)], target=target,
                     review_pins=pins, producer_pins=snapshot["producer_pins"], allow_auto_merge=False)

        def pr_number(row, endpoint):
            base = row.get("base")
            number = row.get("number")
            evidence(isinstance(base, dict) and base.get("ref") == self.plan["branch"]
                     and row.get("state") == "open" and positive_id(number), endpoint,
                     "Open pull request does not bind to the target")
            return number

        endpoint = self.repo_endpoint + "/pulls"
        branch = quote(self.plan["branch"], safe="")
        cohort = list(self.paged(endpoint, pr_number, parent_query=f"state=open&base={branch}&"))
        evidence(len(cohort) == len(set(cohort)), endpoint, "Repeated open pull request")
        evidence(cohort == ([] if pilot is None else [pilot["pr"]]), endpoint,
                 "An open cohort remains; only the selected pilot may be open during receipt collection")
        snapshot.update(owner=state, target_id=rule_id)
        if pilot is not None:
            snapshot["pilot"] = self.pilot_observation(pilot, state, producer_collector)
        return snapshot

    def pilot_observation(self, pilot, state, producer_collector):
        from review_producers import require_pr_run_creation

        pr_path = f"{self.repo_endpoint}/pulls/{pilot['pr']}"
        pr, _ = self.get(pr_path)
        evidence(isinstance(pr, dict) and isinstance(pr.get("base"), dict) and
                 isinstance(pr.get("head"), dict) and positive_id(pr.get("number"))
                 and pr["number"] == pilot["pr"] and pr.get("state") == "open"
                 and pr.get("draft") is False and "auto_merge" in pr and pr["auto_merge"] is None,
                 pr_path, "Pilot is not an open, non-draft PR with auto-merge off")
        base, head = pr["base"], pr["head"]
        base_repo, head_repo = base.get("repo"), head.get("repo")
        evidence(base.get("sha") == self.plan["policy_sha"] and base.get("ref") == self.plan["branch"]
                 and isinstance(base_repo, dict) and positive_id(base_repo.get("id"))
                 and base_repo["id"] == state["repository"]
                 and head.get("sha") == pilot["head"] and valid_name(head.get("ref")) and isinstance(head_repo, dict)
                 and isinstance(head_repo.get("full_name"), str) and re.fullmatch(REPO, head_repo["full_name"])
                 and head_repo["full_name"].split("/")[1] not in {".", ".."} and positive_id(head_repo.get("id")),
                 pr_path, "Pilot head, target or repository differs")
        pass_expected = pilot["outcome"] == "pass"
        merge_state = "clean" if pass_expected else "blocked"
        evidence(pr.get("mergeable") is True and pr.get("mergeable_state") == merge_state, pr_path,
                 "GitHub PR merge state does not establish the reported pilot outcome")
        review = pilot["review"]
        run_path = f"{self.repo_endpoint}/actions/runs/{review['run']}"
        run, _ = self.get(run_path)
        evidence(isinstance(run, dict) and positive_id(run.get("id")) and run["id"] == review["run"]
                 and positive_id(run.get("run_attempt")) and run["run_attempt"] == review["attempt"]
                 and run.get("event") == "pull_request"
                 and run.get("path") in (review["path"], f"{review['repository']}/{review['path']}@{review['sha']}")
                 and run.get("head_sha") == pilot["head"] and run.get("status") == "completed"
                 and run.get("conclusion") == ("success" if pass_expected else "failure")
                 and valid_name(run.get("run_started_at")), run_path,
                 "GitHub's latest review attempt does not bind to the reported consumed attempt and outcome")
        linked = run.get("pull_requests")
        evidence(isinstance(linked, list) and (not linked or
                 len(linked) == 1 and isinstance(linked[0], dict) and positive_id(linked[0].get("number"))
                 and linked[0]["number"] == pilot["pr"]),
                 run_path, "Review run is associated with a different or ambiguous PR")
        pr_created_at, run_created_at = pr.get("created_at"), run.get("created_at")
        try:
            require_pr_run_creation(pr_created_at, run_created_at)
        except ValueError as exc:
            raise Unverifiable(run_path, str(exc)) from exc
        producers = self.pilot_producers(pr_path, pilot, pr, state, producer_collector)
        facts = dict(pr=pilot["pr"], head=pilot["head"], head_repo_id=head_repo["id"], target=base["sha"],
                     merge_state=merge_state, run=run["id"], attempt=run["run_attempt"], conclusion=run["conclusion"],
                     pr_created_at=pr_created_at, run_created_at=run_created_at,
                     run_started_at=run["run_started_at"], producers=producers)
        return self.record(pr_path, "pilot", **facts)

    def pilot_producers(self, pr_path, pilot, pr, state, collector):
        from review_producers import bind_producers

        evidence(collector is not None, pr_path, "Pilot producer proof requires local Git history")
        target = self.plan["policy_sha"]
        conditional = self.plan["conditional_checks"]
        policy = dict(self.plan, paths=conditional["paths"], apps=conditional["checks"])
        head = pr["head"]
        subject = dict(kind="head", repo=self.repo, repo_id=state["repository"], head=pilot["head"],
                       head_branch=head["ref"], members=[dict(head=pilot["head"], pr=pilot["pr"],
                                                               head_repo=head["repo"]["id"], created_at=pr.get("created_at"))],
                       policy=target, target=target, target_ref=self.plan["github"]["target"])
        try:
            evidence(collector.git("rev-parse", "--is-shallow-repository") == b"false\n", pr_path,
                     "Pilot producer proof requires a non-shallow local Git repository")
            for commit in (pilot["head"], target):
                evidence(collector.git("cat-file", "-t", commit) == b"commit\n", pr_path,
                         "Pilot heads and protected policy must be local Git commits")
            observations = collector.collect(policy, subject)
        except ValueError as exc:
            raise Unverifiable(pr_path, f"Cannot collect pilot producer evidence: {exc}") from exc
        # A blocked pilot has no native approval. Independently prove that its
        # aggregates succeeded from the protected source and exact attempts.
        binding = bind_producers(policy, subject, observations)
        evidence(binding["result"] == "pass", pr_path, binding.get("reason"))
        producers = {row["name"]: row for row in binding["checks"]}
        proven = {name: row["check"] for name, row in producers.items()}
        evidence(proven == pilot["checks"], pr_path,
                 f"Selected check runs do not match the proven Actions checks applicable to the pilot: {canonical(proven)}")
        for name, row in producers.items():
            pin = state["producer_pins"][name]
            sources = row["sources"]
            evidence(sources[pin["path"]][1] == pin["expected_blob"], pr_path,
                     f"Pilot workflow for {name} differs from its aggregate pin")
            evidence(all(entry == observations["trees"][target][path] for path, entry in sources.items()),
                     pr_path, f"Pilot producer sources for {name} differ from the approved policy commit")
            row["sha"] = pin["sha"]
        return producers


def inventory(plan, snapshot):
    checks = defaultdict(set)
    declarations = set()
    actors, workflows, pr_sources = [], [], []

    def collect(rows, source):
        counts = Counter(rows)
        for pair, n in counts.items():
            if n > 1 or source in checks[pair]:
                declarations.add(pair[0])
            checks[pair].add(source)

    classic = snapshot["classic"]
    if classic is not None:
        collect(classic["checks"], CLASSIC)
        actors.extend(dict(row, source=CLASSIC) for row in classic["bypass"])
        if classic["review"] is not None:
            pr_sources.append(CLASSIC)
    for source, ruleset in snapshot["rulesets"].items():
        actors.extend(dict(row, source=source) for row in ruleset["bypass"])
        for rule in ruleset["rules"]:
            kind, params = rule["type"], rule["parameters"]
            if kind == "required_status_checks":
                collect(params["required_status_checks"], source)
            elif kind == "pull_request":
                pr_sources.append(source)
            elif kind == "workflows":
                workflows.append(dict(params, source=source))

    findings = []
    by_name = defaultdict(list)
    for pair in checks:
        by_name[pair[0].casefold()].append(pair)
    expected = plan["required_checks"]
    handled = set()
    for identities in by_name.values():
        pairs = sorted_rows(identities)
        names = {name for name, _ in pairs}
        handled.update(names)
        sources = ", ".join(sorted(set().union(*(checks[pair] for pair in pairs))))
        if len(pairs) > 1 or names & declarations:
            findings.append(dict(code="ambiguous-check", source=sources,
                                 message=f"Ambiguous required check identities: {canonical(pairs)}"))
            continue
        name, app = pairs[0]
        if app is None:
            findings.append(dict(code="unbound-check", source=sources,
                                 message=f"{name!r} is required without a pinned GitHub App"))
        elif name not in expected:
            findings.append(dict(code="extra-check", source=sources,
                                 message=f"Unexpected required check {name!r} from app:{app}"))
        elif app != expected[name]:
            findings.append(dict(code="wrong-app", source=sources,
                                 message=f"{name!r} requires app:{app}; the plan requires app:{expected[name]}"))
    for name in expected.keys() - handled:
        findings.append(dict(code="missing-check", message=f"Require {name!r} from app:{expected[name]} in GitHub"))
    for actor in actors:
        label = actor["actor_type"]
        if actor["actor_id"] is not None:
            label += f" {actor['actor_id']}"
        findings.append(dict(code="unexpected-bypass", source=actor["source"],
                             message=f"Unexpected {label} bypass ({actor['bypass_mode']})"))
    if not pr_sources:
        findings.append(dict(code="missing-pr-requirement", message="Enable an active PR requirement for this branch"))
    observed = dict(repo=plan["repo"], branch=plan["branch"], policy_sha=plan["policy_sha"],
                    repo_id=snapshot["repo_id"], owner_type=snapshot["owner_type"],
                    checks=sorted_rows(dict(context=name, app_id=app, sources=sorted(sources))
                                       for (name, app), sources in checks.items()),
                    require_pull_request=bool(pr_sources), pull_request_sources=sorted(pr_sources),
                    bypass_actors=sorted_rows(actors), workflow_rules=sorted_rows(workflows),
                     observed_at=observed_at())
    return ("mismatch" if findings else "match"), sorted_rows(findings), observed


def workflow_path(value):
    return valid_name(value) and re.fullmatch(r"\.github/workflows/[^/\\]+\.ya?ml", value)


def project_protection(declaration, repo, branch, bound_checks):
    """Project committed GitHub expectations without consulting the host."""
    github = declaration["github"]
    keys = ("repository", "repository_id", "target", "rulesets", "recorded_review", "expected_bypass_actors")
    require(fields(github, keys, ("queue",)), "github requires " + ", ".join(keys))
    repository = github["repository"]
    target = f"refs/heads/{branch}"
    require(isinstance(repository, str) and re.fullmatch(REPO, repository)
            and repository.lower() == repo and github["target"] == target,
            "github.repository and github.target must match origin and the trusted policy branch")
    require(positive_id(github["repository_id"]), "github.repository_id must be a positive integer")
    rulesets = github["rulesets"]
    require(fields(rulesets, ("branch", "recorded_review")) and positive_id(rulesets["recorded_review"])
            and (rulesets["branch"] is None or positive_id(rulesets["branch"])),
            "github.rulesets requires positive integer IDs (branch may be null before owner-led creation)")

    review = github["recorded_review"]
    require(fields(review, ("source_repository", "path", "sha")),
            "github.recorded_review requires source_repository, path and sha")
    source = review["source_repository"]
    require(source == "self" or (isinstance(source, str) and re.fullmatch(REPO, source)
                                 and source.split("/")[1] not in {".", ".."}),
            "github.recorded_review.source_repository must be self or OWNER/NAME")
    require(workflow_path(review["path"]), "github.recorded_review.path must name a GitHub workflow file")
    pin = review["sha"]
    require(immutable_pin(pin),
            "github.recorded_review.sha must be a non-sentinel 40-digit lowercase hex pin")
    try:
        actors = ruleset_bypass(github["expected_bypass_actors"], OPT_IN, owner_type=None)
    except Unverifiable as exc:
        raise ValueError(f"github.expected_bypass_actors: {exc}") from exc

    queue = github.get("queue")
    if "queue" in github:
        require(fields(queue, ("method", "strategy", "max_members"))
                and queue["method"] in QUEUE_METHODS and queue["strategy"] in QUEUE_STRATEGIES
                and count(queue["max_members"], QUEUE_MAX_MEMBERS) and queue["max_members"] > 0,
                f"github.queue requires a supported method, strategy and max_members (1–{QUEUE_MAX_MEMBERS})")

    rows = declaration["producers"]
    require(isinstance(rows, dict) and rows, "producers must be a nonempty object")
    require(bound_checks is not None, "producers require App-bound checks in review-checks.json version 2")
    producers = {}
    for name, row in rows.items():
        require(name in bound_checks, f"producers[{name!r}] must name an exact check in review-checks.json")
        require(fields(row, ("workflow", "job", "subjects", "source"), ("sha", "paths"))
                and workflow_path(row["workflow"]) and valid_name(row["job"]) and row["source"] == "reviewed-delta",
                f"producers[{name!r}] requires a workflow, job, subjects and reviewed-delta source")
        require("sha" not in row or immutable_pin(row["sha"]),
                f"producers[{name!r}].sha must be a non-sentinel 40-digit lowercase hex pin")
        subjects = row["subjects"]
        require(isinstance(subjects, list) and subjects
                and all(subject in ("head", "group") for subject in subjects) and len(set(subjects)) == len(subjects),
                f"producers[{name!r}].subjects requires distinct head or group values")
        producers[name] = dict(row, subjects=sorted(subjects))
        if "paths" in row:
            paths = row["paths"]
            require(isinstance(paths, list) and paths and all(
                valid_name(path) and "\\" not in path and
                not ({"", ".", "..", ".git"} & set(path.lower().split("/"))) for path in paths
            ) and len(set(paths)) == len(paths) and row["workflow"] not in paths,
                f"producers[{name!r}].paths requires distinct repository-relative file paths")
            producers[name]["paths"] = sorted(paths)

    protection = {key: github[key] for key in ("repository_id", "rulesets")}
    protection.update(repository=repo, target=target, queue=queue,
                      recorded_review=dict(review, source_repository=repo if source == "self" else source.lower()))
    projected = dict(github=protection, producers=producers, expected_bypass_actors=actors)
    if "coverage_adapter" in declaration:
        adapter = declaration["coverage_adapter"]
        require(fields(adapter, ("version", "sha256")) and type(adapter["version"]) is int
                and adapter["version"] == 1 and isinstance(adapter["sha256"], str)
                and re.fullmatch(r"[a-f0-9]{64}", adapter["sha256"]) and len(set(adapter["sha256"])) > 1,
                "coverage_adapter requires version 1 and a non-sentinel SHA-256 pin")
        projected["coverage_adapter"] = adapter
    return projected


def workflow_matches(row, desired, source_id):
    # GitHub's sha field selects a commit; a branch or tag spelling is mutable.
    return (row["repository_id"] == source_id and row["path"] == desired["path"] and
            row.get("sha") == desired["sha"] and row.get("ref", desired["sha"]) == desired["sha"])


def protection_diff(plan, snapshot):
    _, legacy_findings, observed = inventory(plan, snapshot)
    findings = [row for row in legacy_findings if row["code"] != "unexpected-bypass"]
    unknowns = []
    github = plan["github"]
    branch_id, review_id = (github["rulesets"][key] for key in ("branch", "recorded_review"))
    review = github["recorded_review"]
    source_id = snapshot["workflow_source_id"]
    queue = github["queue"]
    required_rules = defaultdict(set)
    required_rules[branch_id].update(("pull_request", "required_status_checks"))
    required_rules[review_id].add("workflows")
    if queue is not None:
        required_rules[branch_id].add("merge_queue")

    def diff(code, source, message, expected, actual):
        if expected != actual:
            findings.append(dict(code=code, source=source, message=message, expected=expected, actual=actual))

    diff("unexpected-classic", CLASSIC, "Classic branch protection also applies", None, snapshot["classic_settings"])

    applied_ids = {row["id"] for row in snapshot["rulesets"].values()}
    for ruleset_id in required_rules.keys() - applied_ids:
        diff("missing-ruleset", f"ruleset:{ruleset_id}", "Declared ruleset does not apply to the target",
             sorted(required_rules[ruleset_id]), None)

    for source, ruleset in snapshot["rulesets"].items():
        ruleset_id = ruleset["id"]
        kinds = [rule["type"] for rule in ruleset["rules"]]
        diff("rule-scope", source, "Effective rule types differ from those declared for this ruleset",
             sorted(required_rules.get(ruleset_id, ())), sorted(kinds))
        diff("bypass-drift", source, "Effective bypass actors differ",
             plan["expected_bypass_actors"] if ruleset_id in required_rules else [], ruleset["bypass"])
        for rule in ruleset["rules"]:
            kind, params = rule["type"], rule["parameters"]
            if kind == "pull_request":
                strict = {key: value for key, value in params.items() if
                          (key != "allowed_merge_methods" and value) or
                          (key == "allowed_merge_methods" and set(value) != {"merge", "squash", "rebase"})}
                diff("approval-strictness", source, "Additional native PR requirements apply", {}, strict)
            elif kind == "required_status_checks":
                diff("check-strictness", source, "Checks require an up-to-date branch", False,
                     params["strict_required_status_checks_policy"])
                diff("check-exemption", source, "Check enforcement differs on branch creation",
                     False, params.get("do_not_enforce_on_create", False))
            elif kind == "workflows" and ruleset_id == review_id:
                diff("workflow-scope", source, "Required review workflow must be organization-scoped",
                     "Organization", ruleset["scope"])
                expected = dict(path=review["path"], repository_id=source_id, sha=review["sha"])
                rows = params["workflows"]
                if len(rows) != 1 or not workflow_matches(rows[0], review, source_id):
                    diff("workflow-source", source, "Registered workflow source or immutable pin differs",
                         [expected], rows)
                diff("workflow-exemption", source, "Workflow enforcement differs on branch creation",
                     False, params.get("do_not_enforce_on_create", False))
            elif kind == "merge_queue" and ruleset_id == branch_id and queue is not None:
                actual = dict(method=params["merge_method"], strategy=params["grouping_strategy"],
                              max_members=params["max_entries_to_merge"])
                diff("queue-drift", source, "Effective merge queue settings differ", queue, actual)

    check_apps = plan["conditional_checks"]["checks"]
    observed["producers"] = {}
    for name in sorted(plan["producers"]):
        if name not in plan["required_checks"]:
            unknowns.append(dict(code="producer-binding-unobservable", source=name, observed_at=observed["observed_at"],
                                 message="GitHub branch rules cannot verify a path-conditional-only producer binding."))
        observed["producers"][name] = dict(
            expected_app=check_apps[name], checks=[row for row in observed["checks"] if row["context"] == name])
        pin = snapshot.get("producer_pins", {}).get(name)
        if pin:
            observed["producers"][name]["pin"] = pin
            diff("producer-pin", name, "Trusted policy workflow content differs from the declared producer pin",
                 pin["expected_blob"], pin["policy_blob"])
    observed.update(effective_rulesets=snapshot["rulesets"], snapshot_sha256=digest(snapshot["records"]),
                    workflow_source_id=source_id, workflow_blob=snapshot.get("workflow_blob"))
    state = "cannot-verify" if unknowns else "mismatch" if findings else "match"
    return state, sorted_rows(findings + unknowns), observed


def stable_snapshot(host, read):
    snapshot = read()
    if snapshot["records"] != read(snapshot["repo_id"])["records"]:
        raise Unverifiable(host.repo_endpoint, "GitHub settings or binding changed during readback; retry",
                           "snapshot-changed")
    return snapshot


def github_transport():
    executable = shutil.which("gh")
    return GhTransport(executable) if executable else None


def readback(plan, transport=None):
    version_two = "github" in plan
    transport = transport if transport is not None else github_transport()
    if transport is None:
        return "invalid", [dict(code="missing-runtime", message="Install GitHub CLI for GitHub readback.")], None
    host = GitHub(plan, transport)
    try:
        snapshot = stable_snapshot(host, host.snapshot)
        return protection_diff(plan, snapshot) if version_two else inventory(plan, snapshot)
    except Unverifiable as exc:
        if version_two:
            exc.finding["observed_at"] = observed_at()
        return "cannot-verify", [exc.finding], None
