#!/usr/bin/env python3
"""Verify the independently bound spec for a Product-Kit topology."""

import hashlib
import importlib.util
import json
import os
import re
import shutil
import sys
from dataclasses import dataclass
from pathlib import Path

# Isolated Python deliberately excludes the script directory from sys.path.
HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
try:
    from record_signals import CHANGE_ID, receiving_pr, repository_slug as slug
finally:
    sys.path.pop(0)
spec = importlib.util.spec_from_file_location("multi_repo_github", HERE / "multi_repo_github.py")
transport = importlib.util.module_from_spec(spec)
spec.loader.exec_module(transport)

Github = transport.GitHub
Unavailable = transport.Unavailable
bounded = transport.bounded
text = transport.text
safe_path = transport.safe_path
SEP = "\x1f"
MANIFEST = ".prdkit/.manifest"
SUMMARIES = ("specs/product.md", "specs/architecture.md")
L01 = (*SUMMARIES, "specs/product", "specs/architecture", "specs/decisions", "specs/design.md", "specs/SPEC.md")
PARTS = "specs/parts"
LOCATOR = re.compile(r"`(specs/parts/[A-Za-z0-9][A-Za-z0-9._-]*\.md)`")
COMPONENT = re.compile(rf"{PARTS}/[^/]+/[^/]+\.md")
DIVIDER = re.compile(r":?-{1,}:?")
CHANGES = "specs/changes"
HISTORY = ".prdkit/history/log"
# An external carrier: one unindented whole line in the receiving PR's live body.
RESERVED = re.compile(r"[ \t]*Change:")
LENS = re.compile(r"[a-z0-9][a-z0-9_.-]*")
# An owner's drop of one task: one whole line in a host-authenticated comment on the closed, unmerged PR.
DROPS = re.compile(r"Drops: ([^\s:]+):([1-9][0-9]*) (T[0-9]{3})")
COMMENTS = 100


def beneath(path, prefixes, *, fold=False):
    if fold:
        path, prefixes = path.lower(), [prefix.lower() for prefix in prefixes]
    return any(path == prefix or path.startswith(prefix + "/") for prefix in prefixes)


def nul_records(raw):
    if raw and not raw.endswith(b"\0"):
        raise Unavailable("Incomplete local Git inventory.")
    return raw.decode("utf-8").split("\0")[:-1]


def portable(code, *args, cap=transport.SPEC_BYTES):
    env = transport.local_env()
    env.pop("BASH_ENV", None)
    env.pop("ENV", None)
    return bounded(
        ["bash", "--noprofile", "--norc", "-euc", code, "_", str(HERE), *map(str, args)],
        env=env, cap=cap,
    )


def canon_paths(work, inventory):
    payload = "".join(path + "\n" for path in sorted(inventory) if beneath(path, L01))
    path_list = write_file(work, "canon-paths", payload.encode("utf-8"))
    raw = portable(
        'source "$1/spec-lib.sh"; while IFS= read -r path; do '
        'if [ "$path" = specs/design.md ] || spec_file_path "$path"; then printf "%s\\n" "$path"; fi; done < "$2"',
        path_list,
    )
    return raw.decode("utf-8").split("\n")[:-1]


def write_file(root, path, data):
    destination = root / path
    destination.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    destination.write_bytes(data)
    return destination


class Local:
    def __init__(self, repo, budget):
        self.repo = repo
        self.trees = {}
        self.blobs = {}
        self.budget = budget

    def git(self, *args, cap=transport.SPEC_BYTES):
        env = transport.local_env()
        env.update(GIT_NO_REPLACE_OBJECTS="1", GIT_NO_LAZY_FETCH="1", GIT_ALLOW_PROTOCOL="")
        return bounded(["git", "-C", self.repo, *args], env=env, cap=cap)

    def tree(self, rev):
        if rev not in self.trees:
            paths = {}
            for entry in nul_records(self.git("ls-tree", "-r", "-t", "-z", rev, "--", "specs")):
                meta, path = entry.split("\t", 1)
                mode, kind, oid = meta.split(" ")
                if not safe_path(path) or path in paths:
                    raise Unavailable("Unsafe or duplicate path in local spec inventory.")
                paths[path] = (mode, kind, oid)
            for path in ("specs", PARTS):
                if path in paths and paths[path][:2] != ("040000", "tree"):
                    raise Unavailable(f"Unsafe spec directory: {path}.")
            self.trees[rev] = paths
        return self.trees[rev]

    def blob(self, rev, path):
        entry = self.tree(rev).get(path)
        if not entry or entry[0] not in transport.REGULAR or entry[1] != "blob":
            raise Unavailable(f"Missing or unsafe required local file: {path}.")
        key = entry[2]
        if key not in self.blobs:
            data = self.git("cat-file", "blob", key, cap=self.budget.remaining)
            text(data)
            self.budget.charge(len(data))
            self.blobs[key] = data
        return self.blobs[key]

    def changed(self, start, head):
        return nul_records(self.git("diff", "--name-only", "--no-renames", "--no-ext-diff",
                                    "--no-textconv", "--ignore-submodules=none", "-z", start, head, "--"))

    def repository(self):
        try:
            url = self.git("config", "--local", "--get", "remote.origin.url").decode("utf-8").rstrip("\n")
        except Unavailable:
            return ""
        match = re.fullmatch(r"(?:https://github\.com/|git@github\.com:|ssh://git@github\.com/)([^/]+/[^/]+)", url)
        name = match[1].removesuffix(".git") if match else ""
        return name if slug(name) else ""


def manifest_selector(work, data, name):
    """The committed spec-root of a GitHub installation, or a refusal."""
    path = write_file(work, name, data)
    return portable(
        'source "$1/common.sh"; source "$1/manifest-host-lib.sh"; '
        'host="$(install_manifest_host "$2")"; [ "$host" = github ]; install_manifest_spec_root "$2" "$host"',
        path,
    )


def root_manifest(work, data):
    if manifest_selector(work, data, "remote-manifest") != b"self\n":
        raise Unavailable("The configured root must commit spec-root: self and select GitHub.")


def coded_change(name):
    # A legacy number takes precedence even when the last word looks like a code.
    return not re.match(r"[0-9]{3,}-", name) and CHANGE_ID.fullmatch(name) is not None


def valid_carrier(locator):
    source, _, key = locator.partition(":")
    return slug(source) and (re.fullmatch(r"[1-9][0-9]*", key) is not None or coded_change(key))


def carrier_line(pr_path, repo, number, head):
    """Read the external carrier line from a PR record bound to repo, number and head."""
    with open(pr_path, "rb") as source:
        data = source.read(transport.SPEC_BYTES + 1)
    if len(data) > transport.SPEC_BYTES:
        return "invalid", "The pull request record exceeds the text budget."
    try:
        pr = json.loads(data)
    except ValueError:
        return "invalid", "The pull request record is not JSON."
    base = pr.get("base") if isinstance(pr, dict) else None
    name = base.get("repo", {}).get("full_name") if isinstance(base, dict) and isinstance(base.get("repo"), dict) else None
    head_sha = pr.get("head", {}).get("sha") if isinstance(pr, dict) and isinstance(pr.get("head"), dict) else None
    if (type(pr.get("number") if isinstance(pr, dict) else None) is not int or str(pr["number"]) != number
            or not isinstance(name, str) or name.lower() != repo.lower() or head_sha != head):
        return "invalid", f"The pull request record does not bind to {repo} #{number} at {head}."
    body = pr.get("body")
    if body is None:
        body = ""
    if not isinstance(body, str):
        return "invalid", "The pull request body is not text."
    # GitHub stores web edits with CRLF line ends; one CR before LF is not part of a line.
    lines = [line.removesuffix("\r") for line in body.split("\n")]
    reserved = [line for line in lines if RESERVED.match(line)]
    if not reserved:
        return "none", ""
    if len(reserved) > 1:
        return "invalid", "The pull request body has more than one Change: line."
    locator = reserved[0].removeprefix("Change: ")
    if not valid_carrier(locator):
        return "invalid", "Malformed Change: line: expected exactly Change: org/repo:N or Change: org/repo:export-csv-k4m."
    return "external", locator


def table(material, receiving, root, architecture=None):
    raw = portable('source "$1/spec-lib.sh"; spec_parts_projection "$2"', architecture or material / SUMMARIES[1])
    header = None
    have_divider = False
    sections = 0
    parts = {}
    locators = set()
    projection = []
    for row in raw.decode("utf-8").split("\n")[:-1]:
        kind, line, *data = row.split(SEP)
        where = f"specs/architecture.md:{line}"
        if kind == "section":
            sections += 1
            continue
        if len(data) < 4 or data[2] or data[-1]:
            raise Unavailable(f"{where}: malformed parts-table row.")
        candidate, part, _, *cells, _end = data
        if kind == "header":
            folded = [cell.lower() for cell in cells]
            if header is not None or any(folded.count(name) != 1 for name in ("repository", "spec")):
                raise Unavailable(f"{where}: expected one Repository and one Spec column in one parts table.")
            if "" in folded or len(set(folded)) != len(folded):
                raise Unavailable(f"{where}: missing or duplicate column name.")
            header = folded
            owner_column, file_column = (header.index(name) for name in ("repository", "spec"))
            continue
        if kind != "row" or header is None or len(cells) != len(header):
            raise Unavailable(f"{where}: ambiguous parts table or wrong cell count.")
        if not have_divider:
            if not all(DIVIDER.fullmatch(cell) for cell in cells):
                raise Unavailable(f"{where}: missing parts-table divider.")
            have_divider = True
            continue
        if not part or part in parts:
            raise Unavailable(f"{where}: malformed, over-depth or duplicate part ID {candidate}.")
        owner = cells[owner_column]
        locator = LOCATOR.fullmatch(cells[file_column])
        if not slug(owner) or not locator:
            raise Unavailable(f"{where}: expected a bare Repository and a backtick-delimited Spec locator.")
        path = locator[1]
        key = (owner.lower(), path.lower())
        if key in locators:
            raise Unavailable(f"{where}: duplicate part ownership locator.")
        locators.add(key)
        parts[part] = (owner, path)
        values = (cell for idx, cell in enumerate(cells) if idx not in {owner_column, file_column})
        projection.append(part + SEP + " | ".join(values) + "\n")
    if sections != 1 or not have_divider:
        raise Unavailable("Expected exactly one parts table under ## Parts.")
    if receiving and receiving.lower() != root.lower() and not any(owner.lower() == receiving.lower() for owner, _ in parts.values()):
        raise Unavailable(f"{receiving}: repository is not registered in the root parts table.")
    write_file(material, "checked-parts", "".join(projection).encode("utf-8"))
    return parts


@dataclass(frozen=True)
class Scope:
    ids: frozenset[str]
    all_bounds: bool


def scope_list(field, value, pattern, known):
    """Interpret a field from the shared record reader as IDs and ranges."""
    if value == "none":
        return set()
    token = rf"(?:`{pattern}`|{pattern})"
    term = re.compile(rf"(?P<first>{token})(?:[ \t]*(?:to\b|through\b|–|—|-|\.\.)[ \t]*(?P<last>{token}))?")
    separator = re.compile(r"[ \t]*,[ \t]*|[ \t]+")
    ids = set()
    while True:
        match = term.match(value)
        if not match:
            break
        first = match["first"].strip("`")
        last = (match["last"] or "").strip("`")
        ids.add(first)
        if last:
            ids.add(last)
            # Only top-level parts and journeys have numeric interiors.
            if "." not in first and "." not in last:
                prefix = "P" if field == "Parts" else "J-"
                ids.update(scope_between(first, last, prefix, known))
        value = value[match.end():]
        if not value:
            return ids
        gap = separator.match(value)
        if not gap:
            break
        value = value[gap.end():]
    raise Unavailable(f"Malformed {field} scope: expected IDs, ranges, or none.")


def scope_between(first, last, prefix, known):
    def number(digits):
        digits = digits.lstrip("0")
        return len(digits), digits

    width = len(first.removeprefix(prefix)) if prefix == "J-" else 0
    low, high = sorted(number(item.removeprefix(prefix)) for item in (first, last))
    for item in known:
        digits = item.removeprefix(prefix)
        if item.startswith(prefix) and digits.isascii() and digits.isdigit():
            if digits == (digits.lstrip("0") or "0").zfill(width) and low < number(digits) < high:
                yield item


def checked_scope(record, affected, *inventories):
    named_parts, named_journeys = set(), set()
    if record:
        with open(record, "rb") as source:
            data = source.read(transport.SPEC_BYTES + 1)
        if len(data) > transport.SPEC_BYTES:
            raise Unavailable("Change record byte budget exceeded.")
        text(data)
        raw = portable(
            'source "$1/spec-lib.sh"; printf "%s\\037%s\\n" "$SPEC_PART_RE" "$SPEC_JOURNEY_RE"; '
            'spec_change_metadata "$2" scope', record,
        )
        grammar, *fields = text(raw).split("\n")[:-1]
        part_re, journey_re = grammar.split(SEP)
        parts = set().union(*(allocation.keys() for _, allocation, _ in inventories))
        journeys = set()
        if any(row.startswith("scope" + SEP + "Journeys" + SEP) for row in fields):
            for material, _, _ in inventories:
                raw = portable('source "$1/spec-lib.sh"; spec_items "$2"', material)
                journeys.update(row.split(SEP, 1)[0] for row in raw.decode("utf-8").split("\n")[:-1] if row.startswith("J-"))
        for row in fields:
            kind, field, value = row.split(SEP, 2)
            if kind == "duplicate":
                raise Unavailable(f"Duplicate {field} field in change scope.")
            if kind == "scope" and field == "Parts":
                named_parts = scope_list(field, value, part_re, parts)
            elif kind == "scope" and field == "Journeys":
                named_journeys = scope_list(field, value, journey_re, journeys)
        if unknown := (named_parts - parts) | (named_journeys - journeys):
            raise Unavailable("Unknown spec scope: " + ", ".join(sorted(unknown)) + ".")

    scoped_parts = named_parts | affected
    scope = scoped_parts | named_journeys
    if scope:
        for projection in dict.fromkeys(projection for _, _, projection in inventories):
            raw = portable('source "$1/bounds.sh"; bounds_journey_refs "$2"', projection)
            for row in raw.decode("utf-8").split("\n")[:-1]:
                part, journey = row.split(SEP)
                if part in scoped_parts:
                    scope.add(journey)
                if journey in named_journeys:
                    scope.add(part)
    return Scope(frozenset(scope), not (named_parts or named_journeys))


def bounds(material, projection, change, scope):
    return portable(
        'source "$1/bounds.sh"; bounds_for_root "$2" "$3" false "" "" "$4" "$5"',
        material, change, projection, "" if scope.all_bounds else " ".join(sorted(scope.ids)),
    )


def headers(directory, path, data):
    write_file(directory, path, data)
    raw = portable('source "$1/spec-lib.sh"; spec_part_headings "$2"', directory)
    rows = [row.split(SEP) for row in text(raw).split("\n")[:-1]]
    for file, part, parent, line, problem in rows:
        if file != path:
            continue
        if problem or not part:
            raise Unavailable(f"{path}:{line}: {problem or 'missing part heading'}.")
        return part, parent, SEP.join([file, part, parent, line, problem])
    raise Unavailable(f"{path}: missing checked part header.")


def local_part_paths(tree):
    return [
        path for path in tree
        if beneath(path, [PARTS]) and not any(piece.startswith(".") for piece in path.split("/"))
        and (path.count("/") == 2 and path.endswith(".md") or COMPONENT.fullmatch(path))
    ]


def main_part_path(path):
    return path.rsplit("/", 1)[0] + ".md" if COMPONENT.fullmatch(path) else path


def graph(work, parts, needed, receiving, local, revision, api, new_remote=()):
    seen = set()
    read_headers = []
    pending = sorted(needed, reverse=True)
    while pending:
        part = pending.pop()
        if part in seen:
            continue
        if part not in parts:
            raise Unavailable(f"Unknown part or parent {part}.")
        seen.add(part)
        owner, path = parts[part]
        if owner.lower() == receiving.lower():
            data = local.blob(revision, path)
        else:
            binding = api.bind(owner)
            owner = binding["repository"]
            if part in new_remote and path not in api.tree(binding):
                continue
            data = api.blob(binding, path)
        directory = work / f"part-{len(seen)}"
        actual, parent, row = headers(directory, path, data)
        if actual != part:
            raise Unavailable(f"{owner}:{path}: heading {actual} does not match part {part}.")
        read_headers.append(row)
        if parent:
            pending.append(parent)
    # Only resolved parts are active inputs to the existing graph reader.
    # A declaration for a not-yet-created file has no Parent edge.
    if read_headers:
        result = portable(
            'source "$1/spec-lib.sh"; spec_part_graph "" "$(cat "$2")"',
            write_file(work, "checked-headers", ("\n".join(read_headers) + "\n").encode("utf-8")),
        )
        for line in text(result).split("\n"):
            if line.startswith("error" + SEP):
                raise Unavailable(line.split(SEP, 1)[1])


def canon_material(material, inventory, blob):
    paths = canon_paths(material, inventory)
    for path in ("specs/product", "specs/architecture", "specs/decisions"):
        if path in inventory and inventory[path] != "tree":
            raise Unavailable(f"Unsafe canonical spec directory: {path}.")
    if any(path not in paths for path in SUMMARIES) or "specs/SPEC.md" in paths:
        raise Unavailable("The spec root needs readable split product and architecture summaries.")
    for path in paths:
        write_file(material, path, blob(path))
    # Local Markdown links in canon may refer to another piece of canon. The
    # root's part locators are resolved by repository separately.
    links = portable('source "$1/spec-lib.sh"; root=$2; shift 2; spec_links "$root" "$@"', material, *paths)
    targets = {line.split(SEP)[-1] for line in links.decode("utf-8").splitlines()}
    needed = canon_paths(material, targets)
    if missing := set(needed) - set(paths):
        raise Unavailable("Missing referenced canonical file: " + ", ".join(sorted(missing)) + ".")


def stage_owned(work, material, local, rev, parts, receiving, touched):
    paths = local.tree(rev)
    main = {path: part for part, (owner, path) in parts.items() if owner.lower() == receiving.lower()}
    needed = set()
    candidates = set(local_part_paths(paths))
    for path in sorted(candidates):
        if path not in main and not COMPONENT.fullmatch(path):
            raise Unavailable(f"{receiving}:{path}: main part file is not allocated to this repository.")
        main_path = main_part_path(path)
        if main_path not in main or main_path not in paths:
            raise Unavailable(f"{receiving}:{path}: component does not belong to an owned part file.")
        expected = main[main_path]
        data = local.blob(rev, path)
        write_file(material, path, data)
        if path in touched:
            actual, _, _ = headers(work / "changed" / path, path, data)
            if actual != expected:
                raise Unavailable(f"{receiving}:{path}: heading {actual} does not match part {expected}.")
            needed.add(actual)
    for path in touched:
        if beneath(path, [PARTS], fold=True) and path in paths and path not in candidates:
            # Directories appear in the inventory; only files are diff entries.
            if paths[path][1] != "tree":
                raise Unavailable(f"{receiving}:{path}: unsupported part file path.")
    return needed


READER = 'source "$1/common.sh"; source "$1/spec-lib.sh"; source "$1/review-policy-lib.sh"; '


def read_distributed(record, label, where, declared=None, visit=None):
    """Check one distributed record with the shared readers: tier, specified state, metadata and tasks.

    Returns (tier, lenses, tasks) where each task is (key, part, checked, line, issue, repo, pr).
    visit(task) runs right after each task's own locator check, so receiver checks keep their order.
    """
    tiers = text(portable(READER + 'record_tiers < "$2"', record)).split("\n")[:-1]
    if len(tiers) != 1 or not re.fullmatch(r"T[0-3]", tiers[0]):
        raise Unavailable(f"{label}: expected exactly one **Tier**: T0–T3.")
    if text(portable(READER + 'spec_specified_tasks "$2"', record)) == "-\n":
        raise Unavailable(f"{label}: the record is not an active specified record.")
    rows = text(portable(READER + 'spec_change_metadata "$2" carrier', record)).split("\n")[:-1]
    fields, rows_of_tasks = {}, []
    for row in rows:
        kind, *values = row.split(SEP)
        if kind == "duplicate":
            raise Unavailable(f"{label}: duplicate {values[0]} field.")
        if kind == "scope":
            fields[values[0]] = values[1]
        elif kind == "task":
            rows_of_tasks.append(values)
    if fields.get("Delivery") != "cross-repo":
        raise Unavailable(f"{label}: expected **Delivery**: cross-repo.")
    lenses = fields.get("Lenses")
    names = [] if lenses == "none" else [name.strip() for name in (lenses or "").split(",")]
    if lenses is None or not all(LENS.fullmatch(name) for name in names) or len(set(names)) != len(names):
        raise Unavailable(f"{label}: expected **Lenses**: none or unique lens names.")
    if "Parts" not in fields:
        raise Unavailable(f"{label}: expected a **Parts** field.")
    if declared is not None:
        declared.update(re.split(r"[\s,]+", fields["Parts"].strip()))
    keys, tasks = set(), []
    for part, checked, line, issue, body in rows_of_tasks:
        match = receiving_pr(body)
        if not match or match[1] in keys:
            raise Unavailable(f"{where}:{line}: expected a unique task key and a receiving PR locator.")
        keys.add(match[1])
        task = (match[1], part, checked, line, issue, match[2], match[3])
        if visit:
            visit(*task)
        tasks.append(task)
    return tiers[0], names, tasks


def carrier_record(work, api, carrier, number, receiving, root, parts):
    """Resolve an external carrier at its repository's pinned default branch."""
    source, wanted = carrier.split(":")
    owners = {owner.lower() for owner, _ in parts.values()} | {root.lower()}
    if source.lower() not in owners:
        raise Unavailable(f"External carrier {carrier}: {source} is not in the trusted spec topology.")
    snapshot = api.bind(source)
    source = snapshot["repository"]
    expected = "self" if source.lower() == root.lower() else root.lower()
    configured = text(manifest_selector(work, api.blob(snapshot, MANIFEST), "carrier-manifest"))
    if configured.removesuffix("\n").lower() != expected:
        raise Unavailable(f"External carrier {carrier}: {source} does not commit the same spec topology.")
    tree = api.tree(snapshot)

    def candidates(prefix):
        if not wanted.isdigit():
            path = f"{prefix}/{wanted}.md"
            return [path] if path in tree else []
        found = []
        for path in tree:
            name = path[len(prefix) + 1:]
            if not path.startswith(prefix + "/") or "/" in name:
                continue
            digits = re.match(r"[0-9]*", name)[0]
            if digits.lstrip("0") != wanted:
                continue
            # Keep malformed numeric candidates visible for refusal. Only a
            # valid coded ID (e.g. 1-x2 or 123b-x1) owns a different key.
            if name.endswith(".md") and coded_change(name[:-3]):
                continue
            found.append(path)
        return found

    found = candidates(CHANGES)
    if not found:
        state = "is closed" if candidates(HISTORY) else "has no record"
        raise Unavailable(f"External carrier {carrier} {state} on the {source} default branch.")
    path = found[0]
    change = path[len(CHANGES) + 1:].removesuffix(".md")
    if len(found) != 1 or not path.endswith(".md") or tree[path].get("type") != "blob":
        raise Unavailable(f"External carrier {carrier}: expected one regular change record in {source}.")
    try:
        portable('source "$1/common.sh"; is_change_id "$2"', change)
    except Unavailable:
        raise Unavailable(f"External carrier {carrier}: {path} is not a change record name.") from None
    data = api.blob(snapshot, path)
    record = write_file(work, "carrier-record", data)
    mine, numbers, declared = [], set(), set()

    def receiving_task(key, part, checked, line, issue, repo, pr):
        if repo.lower() != receiving.lower():
            return
        numbers.add(pr)
        if (checked != "0" or issue or part not in declared or part not in parts
                or parts[part][0].lower() != receiving.lower()):
            raise Unavailable(f"{source}:{path}:{line}: a receiving task must be open and name a part of "
                              f"the record's Parts allocated to {receiving}.")
        mine.append((key, part))

    tier, names, _ = read_distributed(record, f"External carrier {carrier}", f"{source}:{path}",
                                      declared, receiving_task)
    if numbers != {number}:
        raise Unavailable(f"External carrier {carrier}: its tasks for {receiving} must name this PR, #{number}.")
    evidence = {
        "locator": carrier, "source": snapshot, "record": path, "blob": tree[path]["sha"],
        "tier": tier, "lenses": names,
        "receiving": {"repository": receiving, "pr": int(number),
                      "tasks": [key for key, _ in mine], "parts": sorted({part for _, part in mine})},
    }
    write_file(work, "carrier-tier", (tier + "\n").encode("ascii"))
    write_file(work, "carrier-lenses", "".join(name + "\n" for name in names).encode("ascii"))
    return record, evidence


def owners(repo, rev, work):
    """Numeric review-owner IDs from the record repository's trusted policy at rev."""
    scratch = work / "close-owners"
    scratch.mkdir(mode=0o700, parents=True, exist_ok=True)
    try:
        raw = text(portable(
            READER + 'review_path_config "$2" "$3" "$4" && '
            'review_read_fields path "$2" "$3" "$4" < "$4/path-section" && '
            '! grep -q "^review-owner" "$4/path-issuers" && printf "%s\\n" "$REVIEW_OWNERS"',
            repo, rev, scratch,
        ))
    except Unavailable:
        raw = ""
    ids = raw.removesuffix("\n")
    if not re.fullmatch(r"[1-9][0-9]*(,[1-9][0-9]*)*", ids):
        raise Unavailable("A dropped task needs a numeric review-owner in the record repository's trusted policy.")
    return set(ids.split(","))


def pull_state(pr, repository, identity, number):
    """Classify one pull request read: merged, closed (unmerged) or open; anything else is unavailable."""
    base = pr.get("base")
    repo = base.get("repo") if isinstance(base, dict) else None
    if (type(pr.get("number")) is not int or pr["number"] != number or not isinstance(repo, dict)
            or repo.get("id") != identity or not isinstance(repo.get("full_name"), str)
            or repo["full_name"].lower() != repository.lower()):
        raise Unavailable(f"{repository}#{number}: the pull request does not bind to the repository.")
    state, merged, merged_at = pr.get("state"), pr.get("merged"), pr.get("merged_at")
    if state == "closed" and merged is True and isinstance(merged_at, str) and merged_at:
        return "merged", merged_at
    if state in ("closed", "open") and merged is False and merged_at is None:
        return state, None
    raise Unavailable(f"{repository}#{number}: inconsistent merge state.")


def owner_comment(comment, repository, number, owner_ids):
    """The comment's (id, author id, body) when an owner wrote it unedited on this PR, else None."""
    user = comment.get("user") if isinstance(comment, dict) else None
    if (not isinstance(user, dict) or type(comment.get("id")) is not int or comment["id"] < 1
            or not isinstance(comment.get("body"), str)
            or not isinstance(comment.get("issue_url"), str)
            or not comment["issue_url"].lower().endswith(f"/repos/{repository.lower()}/issues/{number}")):
        raise Unavailable(f"{repository}#{number}: malformed pull request comment.")
    author = user.get("id")
    if (user.get("type") != "User" or type(author) is not int or str(author) not in owner_ids
            or comment.get("performed_via_github_app") is not None
            or not isinstance(comment.get("created_at"), str) or comment.get("updated_at") != comment["created_at"]):
        return None
    return comment["id"], author, comment["body"]


def body_digest(body):
    return hashlib.sha256(body.encode("utf-8", "surrogatepass")).hexdigest()


def drops(api, repository, number, tasks, owner_ids):
    """Each task's single owner drop line on a closed, unmerged PR, or unavailable."""
    comments = api.read(repository, f"/issues/{number}/comments?per_page={COMMENTS}", array=True)
    if len(comments) >= COMMENTS:
        raise Unavailable(f"{repository}#{number}: more comments than one page; drop evidence is incomplete.")
    found = {}
    for comment in comments:
        owned = owner_comment(comment, repository, number, owner_ids)
        if not owned:
            continue
        for line in owned[2].split("\n"):
            match = DROPS.fullmatch(line.removesuffix("\r"))
            if not match or match[1].lower() != repository.lower() or match[2] != str(number):
                continue
            if match[3] not in tasks or match[3] in found:
                raise Unavailable(f"{repository}#{number}: conflicting drop evidence for {match[3]}.")
            found[match[3]] = {"task": match[3], "comment": owned[0], "author": owned[1],
                               "sha256": body_digest(owned[2])}
    if set(found) != set(tasks):
        missing = ", ".join(sorted(set(tasks) - set(found)))
        return None, f"{repository}#{number} is closed unmerged without an owner's Drops: line for {missing}"
    return [found[task] for task in tasks], ""


def readiness(api, tasks, owner_ids, participants=None):
    """Terminal state of every listed PR: (ready, PR evidence, pending reasons)."""
    grouped = {}
    for key, _, _, _, _, repo, number in tasks:
        grouped.setdefault((repo.lower(), int(number)), (repo, []))[1].append(key)
    prs, pending = [], []
    for (folded, number), (repo, keys) in sorted(grouped.items()):
        if participants is not None and folded not in participants:
            raise Unavailable(f"{repo}#{number}: the repository is not in the trusted spec topology.")
        snapshot = api.bind(repo)
        repository = snapshot["repository"]
        state, merged_at = pull_state(api.read(repository, f"/pulls/{number}"), repository, snapshot["id"], number)
        evidence = {"repository": repository, "id": snapshot["id"], "pr": number, "tasks": keys}
        if state == "merged":
            evidence.update(state="merged", merged_at=merged_at)
        elif state == "open":
            pending.append(f"{repository}#{number} is open")
            continue
        else:
            if callable(owner_ids):
                owner_ids = owner_ids()
            dropped, why = drops(api, repository, number, keys, owner_ids)
            if dropped is None:
                pending.append(why)
                continue
            evidence.update(state="dropped", drops=dropped)
        prs.append(evidence)
    return not pending, prs, pending


def recheck_readiness(api, prs):
    """Re-read every terminal observation; a moved PR or comment is unavailable."""
    for pr in prs:
        repository, number = pr["repository"], pr["pr"]
        state, merged_at = pull_state(api.read(repository, f"/pulls/{number}"), repository, pr["id"], number)
        if state != {"dropped": "closed"}.get(pr["state"], pr["state"]) or merged_at != pr.get("merged_at"):
            raise Unavailable(f"{repository}#{number}: the pull request state moved.")
        for drop in pr.get("drops", ()):
            comment = api.read(repository, f"/issues/comments/{drop['comment']}")
            owned = owner_comment(comment, repository, number, {str(drop["author"])})
            if (not owned or owned[0] != drop["comment"] or owned[1] != drop["author"]
                    or body_digest(owned[2]) != drop["sha256"]):
                raise Unavailable(f"{repository}#{number}: drop evidence comment {drop['comment']} moved.")


def close_text(prs):
    def one(pr):
        if pr["state"] == "merged":
            return f"{pr['repository']}#{pr['pr']} merged"
        return f"{pr['repository']}#{pr['pr']} dropped {', '.join(d['task'] for d in pr['drops'])}"
    return ", ".join(one(pr) for pr in prs)


CLOSE_CARRIER = "Prdkit-Close-Carrier"


def close_paths(name):
    return f"{CHANGES}/{name}.md", f"{HISTORY}/{name}.md"


def close_commit(work, local, start, head, name, record_blob, label):
    """Prove that the unchanged record and its new log entry move in one isolated commit."""
    path, log = close_paths(name)
    paths = ("--", path, log)
    span = f"{start}..{head}"
    commits = local.git("rev-list", "--full-history", "--no-merges", span, *paths).decode("ascii").split()
    if len(commits) != 1:
        raise Unavailable(f"{label}: expected exactly one branch commit that deletes {path} and adds {log}; "
                          "it must have exactly one parent, with no other branch edit to either path.")
    commit = commits[0]
    parents = local.git("rev-list", "--parents", "-n", "1", commit).decode("ascii").split()
    if len(parents) != 2:
        raise Unavailable(f"{label}: the close commit {commit[:12]} must have exactly one parent.")
    raw = nul_records(local.git("diff-tree", "-r", "-z", "--raw", "--no-abbrev", "--no-renames",
                                "--ignore-submodules=none", parents[1], commit))
    entries = dict(zip(raw[1::2], raw[0::2]))
    zero = "0" * len(record_blob)
    log_meta = entries.get(log, "").split(" ")
    if (len(raw) != 4 or entries.get(path) != f":100644 000000 {record_blob} {zero} D"
            or len(log_meta) != 5 or log_meta[:3] != [":000000", "100644", zero] or log_meta[4] != "A"):
        raise Unavailable(f"{label}: the close commit {commit[:12]} must hold exactly the deletion of the "
                          f"unchanged {path} and the addition of a regular {log}.")
    log_blob = log_meta[3]
    if local.git("ls-tree", "--full-tree", start, "--", log):
        raise Unavailable(f"{label}: {log} must be a new entry from the close commit.")
    at_start = local.git("ls-tree", "--full-tree", "-z", start, *paths)
    at_close = local.git("ls-tree", "--full-tree", "-z", commit, *paths)
    if local.git("ls-tree", "--full-tree", "-z", head, *paths) != at_close:
        raise Unavailable(f"{label}: {path} must stay absent and {log} must match the close commit at HEAD, "
                          "with no other branch edit to either path.")
    # A default-branch sync can appear in the path history even when it preserves the close.
    # Compare both paths in each merge to the state for its side of the close, including
    # merges since reverted at HEAD. Ancestry is computed without a path filter.
    merges = local.git("rev-list", "--full-history", "--merges", span, *paths).decode("ascii").split()
    if merges:
        after = set(local.git("rev-list", "--ancestry-path", "--merges", f"{commit}..{head}").decode("ascii").split())
        for merge in merges:
            expected = at_close if merge in after else at_start
            if local.git("ls-tree", "--full-tree", "-z", merge, *paths) != expected:
                raise Unavailable(f"{label}: merge {merge[:12]} changes {path} or {log}; "
                                  "no other branch edit to either path is allowed.")
    entry = write_file(work, "checked-close-log", local.git("cat-file", "blob", log_blob, cap=4096))
    try:
        portable(READER + 'spec_log_entry_valid "$2" "$3"', entry, name)
    except Unavailable:
        raise Unavailable(f"{label}: {log} must hold one line, '- <date> {name}: <what changed>'.") from None
    return commit, log_blob


def same_repo_close_record(work, local, policy, start, name, label):
    path, _ = close_paths(name)
    baseline = local.tree(policy).get(path)
    if not baseline or baseline[:2] != ("100644", "blob") or local.tree(start).get(path) != baseline:
        raise Unavailable(f"{label}: {path} must be on the trusted default and unchanged on the carrier branch.")
    record = write_file(work, "checked-close-record", local.blob(policy, path))
    delivery = text(portable(READER + 'spec_change_metadata "$2" carrier', record)).split("\n")
    if any(row.startswith(f"duplicate{SEP}Delivery{SEP}") for row in delivery):
        raise Unavailable(f"{label}: {path} has duplicate Delivery fields; resolve them on the default branch.")
    if f"scope{SEP}Delivery{SEP}cross-repo" in delivery:
        raise Unavailable(f"{label}: distributed records need the cross-repo readiness check.")
    if portable(READER + 'spec_specified_tasks "$2"', record) != b"-\n":
        raise Unavailable(f"{label}: {path} is specified; close it through its own change.")
    return baseline, record


def carrier_range(local, start, head):
    if not local.git("diff", "--name-only", "-z", "--no-renames", "--no-ext-diff", "--no-textconv",
                     "--ignore-submodules=none", start, head, "--", ".",
                     ":(exclude)specs/changes", ":(exclude).prdkit/history"):
        raise Unavailable("A carrier close needs a PR with its own change apart from records and history.")


def carrier_preflight(work, repo, policy, head, carrier, name):
    local = Local(repo, transport.SpecBudget())
    bases = local.git("merge-base", "--all", policy, head).decode("ascii").split()
    if len(bases) != 1 or local.git("rev-parse", "--is-shallow-repository") != b"false\n":
        raise Unavailable("A carrier close needs one complete merge base with the trusted default.")
    start = bases[0]
    label = f"Carrier close {name}"
    path, log = close_paths(name)
    baseline, record = same_repo_close_record(work, local, policy, start, name, label)
    carrier_path, _ = close_paths(carrier)
    carrier_entry = local.tree(head).get(carrier_path)
    if not carrier_entry or carrier_entry[:2] != ("100644", "blob"):
        raise Unavailable(f"{label}: no open carrier record for {carrier} at HEAD.")
    if local.tree(head).get(path) != baseline or local.git(
            "rev-list", "--full-history", f"{start}..{head}", "--", path, log):
        raise Unavailable(f"{label}: {path} and its history entry must have no edits on the carrier branch.")
    carrier_range(local, start, head)
    carrier_record = write_file(work, "checked-carrier-record", local.blob(head, carrier_path))
    tier = text(portable(READER + 'record_tiers < "$2"', carrier_record)).removesuffix("\n")
    if not re.fullmatch(r"T[0-3]", tier):
        raise Unavailable(f"{label}: carrier {carrier} must name exactly one **Tier**: T0–T3.")
    floor = portable(READER + 'record_tiers < "$2"', record).decode("ascii").removesuffix("\n")
    # Match the review gate's conservative floor for unreadable tier markup on the default.
    if not re.fullmatch(r"T[0-3]", floor):
        floor = "T3"
    if tier < floor:
        raise Unavailable(f"{label}: the trusted record requires {floor}, but carrier {carrier} claims {tier}; "
                          f"raise its tier to at least {floor} and review that head before closing.")


def carrier_closes(work, repo, policy, start, head, carrier, topology_status):
    local = Local(repo, transport.SpecBudget())
    verified = work / "topology-closes"
    distributed = set(text(verified.read_bytes()).splitlines()) if topology_status == "verified" and verified.is_file() else set()
    deleted = set()
    for path in nul_records((work / "ancillary-deletions").read_bytes()):
        name = path.removeprefix(CHANGES + "/").removesuffix(".md")
        if not CHANGE_ID.fullmatch(name):
            raise Unavailable(f"Cannot prove a close for deleted change record {path!r}: invalid change ID.")
        deleted.add(name)
    # A bound close still needs proof if it was later reverted and fell out of the net diff.
    bindings = {}
    for commit in dict.fromkeys(nul_records((work / "ancillary-deletion-commits").read_bytes())):
        if not local.git("rev-list", "-n", "1", commit, f"^{policy}"):
            continue
        binding = local.git("show", "-s", f"--format=%(trailers:key={CLOSE_CARRIER},valueonly)", commit)
        if binding == b"\n":
            continue
        fields = binding.decode("ascii").split()
        if (len(fields) != 2 or fields[0] != carrier or not CHANGE_ID.fullmatch(fields[1])
                or fields[1] == carrier or fields[1] in bindings):
            raise Unavailable(f"Carrier close {commit[:12]} does not bind to the selected record {carrier}.")
        bindings[fields[1]] = commit
    closes = []
    for name in sorted(deleted | bindings.keys()):
        if name in distributed and name not in bindings:
            continue
        path, _ = close_paths(name)
        label = f"Carrier close {name}"
        if name not in bindings:
            raise Unavailable(f"{label}: deleted {path} without a carrier binding or a verified distributed close.")
        baseline, _ = same_repo_close_record(work, local, policy, start, name, label)
        commit, _ = close_commit(work, local, start, head, name, baseline[2], label)
        if commit != bindings[name]:
            raise Unavailable(f"{label}: the bound commit must close {path} on this branch.")
        closes.append(name)
        print(f"Carrier close {name}: verified against {carrier}.")
    if closes:
        carrier_range(local, start, head)
        write_file(work, "carrier-closes", "".join(name + "\n" for name in closes).encode("ascii"))


def ride_along(work, api, local, repo, receiving, change, start, head, policy, changed, head_tree, participants):
    """Validate each ancillary close of a distributed record in this PR; never the carrier itself."""
    closes = []
    for path in sorted(changed):
        name = path[len(CHANGES) + 1:].removesuffix(".md")
        if (not path.startswith(CHANGES + "/") or "/" in name or not path.endswith(".md")
                or not CHANGE_ID.fullmatch(name) or name == change or path in head_tree):
            continue
        start_entry = local.tree(start).get(path)
        if not start_entry or start_entry[:2] != ("100644", "blob"):
            continue
        if b"Delivery" not in local.blob(start, path):
            continue
        record = write_file(work, f"close-{len(closes)}-start", local.blob(start, path))
        rows = text(portable(READER + 'spec_change_metadata "$2" carrier', record)).split("\n")[:-1]
        if f"scope{SEP}Delivery{SEP}cross-repo" not in rows:
            continue
        label = f"Ride-along close {name}"
        _, log = close_paths(name)
        if ".prdkit/history/log.md" in changed:
            raise Unavailable(f"{label}: a ride-along close adds {log}; the PR cannot also edit .prdkit/history/log.md.")
        record_blob = start_entry[2]
        commit, log_blob = close_commit(work, local, start, head, name, record_blob, label)
        if local.tree(policy).get(path) != start_entry:
            raise Unavailable(f"{label}: {path} differs from the trusted default copy; update the branch first.")
        tier, lenses, tasks = read_distributed(record, label, f"{receiving}:{path}")
        ready, prs, pending = readiness(api, tasks, lambda: owners(repo, policy, work), participants)
        if not ready:
            raise Unavailable(f"{label}: not ready to close: {'; '.join(pending)}.")
        closes.append({"change": name, "record": path, "blob": record_blob, "commit": commit,
                       "log": log_blob, "tier": tier, "lenses": lenses, "prs": prs})
    if closes:
        write_file(work, "topology-closes", "".join(c["change"] + "\n" for c in closes).encode("ascii"))
        write_file(work, "close-tiers", "".join(f"{c['change']} {c['tier']}\n" for c in closes).encode("ascii"))
        write_file(work, "close-lenses", "".join(
            lens + "\n" for lens in sorted({lens for c in closes for lens in c["lenses"]})).encode("ascii"))
    return closes


def snapshots(work, repo, selector, receiving, policy_ref, policy, start, head, record, change, carrier="", number=""):
    api = Github(work)
    local = Local(repo, api.budget)
    if not receiving:
        receiving = local.repository()
    if not slug(receiving):
        raise Unavailable("Cannot establish the receiving GitHub repository identity.")
    if carrier and (not valid_carrier(carrier) or not re.fullmatch(r"[1-9][0-9]*", number)):
        raise Unavailable(f"Malformed external carrier {carrier}.")
    if carrier and carrier.rsplit(":", 1)[0].lower() == receiving.lower():
        raise Unavailable(f"External carrier {carrier} names the receiving repository; use its local record.")
    root = receiving if selector == "self" else selector
    if selector != "self" and root.lower() == receiving.lower():
        raise Unavailable("A linked repository cannot name itself as the spec root.")
    old_material = work / "trusted-canon"
    new_material = work / "candidate-canon"
    changed = set(local.changed(start, head))
    head_tree = local.tree(head)
    if selector == "self":
        old_tree = local.tree(policy)
        root_snapshot = {"repository": receiving, "ref": policy_ref, "sha": policy}
        canon_material(old_material, {path: entry[1] for path, entry in old_tree.items()},
                       lambda path: local.blob(policy, path))
        overlay = {path: policy for path in old_tree}
        for path in (path for path in changed if beneath(path, L01)):
            if path in head_tree:
                overlay[path] = head
            else:
                overlay.pop(path, None)
            for ancestor in Path(path).parents:
                ancestor = ancestor.as_posix()
                if ancestor in head_tree:
                    overlay[ancestor] = head
        canon_material(new_material, {path: local.tree(rev)[path][1] for path, rev in overlay.items()},
                       lambda path: local.blob(overlay[path], path))
    else:
        if any(beneath(path, L01, fold=True) for path in changed | set(head_tree)):
            raise Unavailable("Linked repositories cannot supply or edit root L0/L1 files.")
        root_snapshot = api.bind(root)
        root = root_snapshot["repository"]
        root_manifest(work, api.blob(root_snapshot, MANIFEST))
        canon_material(old_material, {path: entry.get("type") for path, entry in api.tree(root_snapshot).items()},
                       lambda path: api.blob(root_snapshot, path))
        shutil.copytree(old_material, new_material)
    old_parts = table(old_material, receiving, root)
    old_rows = old_material / "checked-parts"
    if selector == "self":
        new_parts = table(new_material, receiving, root)
        new_rows = new_material / "checked-parts"
    else:
        new_parts, new_rows = old_parts, old_rows
    external = None
    if carrier:
        record, external = carrier_record(work, api, carrier, number, receiving, root, old_parts)
        change = carrier
    closes = []
    if not external:
        participants = {root.lower()} | {owner.lower() for owner, _ in old_parts.values()}
        closes = ride_along(work, api, local, repo, receiving, change, start, head, policy, changed, head_tree,
                            participants)
    prior = stage_owned(work / "prior", old_material, local, start, old_parts, receiving, changed)
    current = stage_owned(work / "current", new_material, local, head, new_parts, receiving, changed)
    scope = checked_scope(record, prior | current, (old_material, old_parts, old_rows), (new_material, new_parts, new_rows))
    # Use the S side of deletions, and the H side of additions and edits.
    graph(work / "prior", old_parts, prior | (scope.ids & (old_parts.keys() - new_parts.keys())),
          receiving, local, start, api)
    removed = {part for part in prior - current if part in new_parts
               and new_parts[part][0].lower() == receiving.lower() and new_parts[part][1] not in head_tree}
    new_remote = {part for part in new_parts.keys() - old_parts.keys() if new_parts[part][0].lower() != receiving.lower()}
    graph(work / "current", new_parts, current | ((scope.ids & new_parts.keys()) - removed),
          receiving, local, head, api, new_remote)
    evidence = {
        "status": "verified",
        "mode": "root" if selector == "self" else "linked",
        "root": root_snapshot,
        "local": {"repository": receiving, "start": start, "head": head},
        "bounds": {
            "baseline": text(bounds(old_material, old_rows, change, scope)),
            "candidate": text(bounds(new_material, new_rows, change, scope)),
        },
        "scope": sorted(scope.ids),
        "owned_scope": sorted(
            part for part in scope.ids
            if any(part in parts and parts[part][0].lower() == receiving.lower() for parts in (new_parts, old_parts))
        ),
    }
    if external:
        evidence["carrier"] = external
    if closes:
        evidence["closes"] = closes
    return evidence, api


def read_bounds(work, repo, selector, change, record):
    local = Local(repo, transport.SpecBudget())
    head = local.git("rev-parse", "--verify", "HEAD^{commit}").decode("ascii").strip()
    start = head
    if change != "--all":
        try:
            tip = local.git("rev-parse", "--verify", "refs/remotes/origin/HEAD^{commit}").decode("ascii").strip()
        except Unavailable:
            if selector != "self":
                raise Unavailable("Cannot establish the linked bounds range from origin/HEAD.")
        else:
            bases = local.git("merge-base", "--all", tip, head).decode("ascii").splitlines()
            if len(bases) != 1:
                raise Unavailable("Cannot establish a unique bounds merge base with origin/HEAD.")
            start = bases[0]
    if selector != "self":
        evidence, api = snapshots(work, repo, selector, "", "", "", start, head, record, change)
        api.rebind(api.snapshots.values())
        write_file(work, "topology-bounds", evidence["bounds"]["candidate"].encode("utf-8"))
        return {"status": "verified", "mode": "linked", "configured_root": selector, "root": evidence["root"]}

    root = Path(repo)
    architecture = root / SUMMARIES[1]
    if architecture.is_symlink() or architecture.parent.is_symlink() or not architecture.is_file():
        raise Unavailable("The root architecture summary must be a regular file.")
    with architecture.open("rb") as source:
        data = source.read(transport.SPEC_BYTES + 1)
    local.budget.charge(len(data))
    text(data)
    checked = write_file(work, "local-architecture", data)
    parts = table(work, "", "", checked)
    affected = set()
    if change != "--all":
        # Local root bounds retain the working spec view, including unstaged and new files.
        changed = local.git("diff", "--name-only", "--no-renames", "--no-ext-diff",
                            "--no-textconv", "-z", start, "--", PARTS)
        untracked = local.git("ls-files", "--others", "--exclude-standard", "-z", "--", PARTS)
        paths = {main_part_path(path) for path in nul_records(changed) + nul_records(untracked)}
        receiving = local.repository()
        if not receiving and any(path in paths for _, path in parts.values()):
            raise Unavailable("Cannot establish ownership of changed root part files without a GitHub origin.")
        affected = {part for part, (owner, path) in parts.items() if owner.lower() == receiving.lower() and path in paths}
    projection = work / "checked-parts"
    scope = checked_scope(record, affected, (root, parts, projection))
    write_file(work, "topology-bounds", bounds(root, projection, change, scope))
    return {"status": "verified", "mode": "root", "configured_root": selector}


def close_rows(work, api, local, live, receiving, root, parts, only=""):
    """Distributed specified records on the trusted default and whether each is ready to close."""
    try:
        default = local.git("rev-parse", "--verify", "-q", "refs/remotes/origin/HEAD^{commit}").decode("ascii").strip()
    except Unavailable:
        return []
    rows = []
    for path in sorted(local.tree(default)):
        name = path[len(CHANGES) + 1:].removesuffix(".md")
        if (not path.startswith(CHANGES + "/") or "/" in name or not path.endswith(".md")
                or (only and name != only) or local.tree(default)[path][:2] != ("100644", "blob")):
            continue
        data = local.blob(default, path)
        if b"Delivery" not in data:
            continue
        record = write_file(work, f"close-row-{len(rows)}", data)
        try:
            listed = text(portable(READER + 'spec_change_metadata "$2" carrier', record)).split("\n")[:-1]
        except Unavailable:
            listed = []
        if f"scope{SEP}Delivery{SEP}cross-repo" not in listed:
            continue
        row = {"change": name, "record": path, "state": "unavailable", "prs": []}
        rows.append(row)
        try:
            _, _, tasks = read_distributed(record, f"{name}", f"{path}")
            if not live:
                row["state"] = "not-checked"
                continue
            snapshot = api.bind(receiving)
            if snapshot["sha"] != default:
                raise Unavailable(f"origin/HEAD is not {snapshot['repository']} {snapshot['ref']}; fetch first")
            participants = {root.lower()} | {owner.lower() for owner, _ in parts.values()}
            ready, prs, pending = readiness(api, tasks, lambda: owners(local.repo, default, work), participants)
            row["prs"] = prs
            row["state"] = "ready" if ready else "not-ready"
            if pending:
                row["pending"] = pending
        except Unavailable as exc:
            row["message"] = str(exc).rstrip(".")
    return rows


def close_row_text(row):
    if row["state"] == "not-checked":
        return f"{row['change']}: distributed record; terminal state not checked (use --resolve-linked)"
    if row["state"] == "ready":
        return f"{row['change']}: ready to close — include in the next PR ({close_text(row['prs'])})"
    if row["state"] == "not-ready":
        return f"{row['change']}: not ready to close ({'; '.join(row['pending'])})"
    return f"{row['change']}: ready-to-close state unknown/unavailable ({row.get('message', 'unreadable')})"


def diagnostic(work, repo, selector, live, only=""):
    api = Github(work)
    local = Local(repo, api.budget)
    receiving = local.repository()
    root = receiving if selector == "self" else selector
    result = {"mode": "root" if selector == "self" else "linked",
              "configured_root": selector, "repository": receiving or None, "status": "unresolved", "parts": []}
    material = work / "diagnostic-spec"
    parts = {}
    if selector == "self" and not live:
        original = Path(repo) / SUMMARIES[1]
        if original.is_file() and not any(path.is_symlink() for path in (original, original.parent)):
            with original.open("rb") as source:
                data = source.read(api.budget.remaining + 1)
            api.budget.charge(len(data))
            text(data)
            write_file(material, SUMMARIES[1], data)
            parts = table(material, "", "")
    elif live:
        if not receiving:
            raise Unavailable("Cannot establish the receiving GitHub repository from origin.")
        if selector != "self" and receiving.lower() == root.lower():
            raise Unavailable("A linked repository cannot name itself as the spec root.")
        binding = api.bind(root)
        root = binding["repository"]
        root_manifest(work, api.blob(binding, MANIFEST))
        canon_material(material, {path: entry.get("type") for path, entry in api.tree(binding).items()},
                       lambda path: api.blob(binding, path))
        parts = table(material, receiving, root)
        result["root"] = binding
        result["status"] = "verified"
    observed = {}
    if live:
        head = local.git("rev-parse", "--verify", "HEAD^{commit}").decode("ascii").strip()
        tree = local.tree(head)
        if selector != "self" and any(beneath(path, L01, fold=True) for path in tree):
            raise Unavailable("Linked repositories cannot supply root L0/L1 files.")
        for path in local_part_paths(tree):
            if COMPONENT.fullmatch(path):
                continue
            part, _, _ = headers(work / f"local-{len(observed)}", path, local.blob(head, path))
            observed[path] = part
    else:
        raw = portable('source "$1/spec-lib.sh"; spec_part_headings "$2"', repo)
        for row in raw.decode("utf-8").split("\n")[:-1]:
            path, part, _, line, problem = row.split(SEP)
            if problem:
                raise Unavailable(f"{path}:{line}: {problem}.")
            if part and not COMPONENT.fullmatch(path):
                observed[path] = part
    verified = set()
    for part, (owner, path) in parts.items():
        state = "declared"
        if receiving and owner.lower() == receiving.lower() and path in observed:
            if observed[path] != part:
                raise Unavailable(f"{path}: heading {observed[path]} does not match part {part}.")
            state = "local"
            verified.add(part)
        if live and owner.lower() != receiving.lower():
            snap = api.bind(owner)
            owner = snap["repository"]
            # A newly allocated remote path without a file is still a declaration.
            if path in api.tree(snap):
                actual, _, _ = headers(work / f"remote-{len(result['parts'])}", path, api.blob(snap, path))
                if actual != part:
                    raise Unavailable(f"{owner}:{path}: heading {actual} does not match part {part}.")
                state = "remote"
                verified.add(part)
        result["parts"].append({"id": part, "repository": owner, "path": path, "state": state})
    for path, part in observed.items():
        if part not in parts or parts[part][1] != path or parts[part][0].lower() != receiving.lower():
            if live:
                raise Unavailable(f"{receiving}:{path}: main part file is not allocated to this repository.")
            result["parts"].append({"id": part, "repository": receiving or None, "path": path, "state": "locally observed"})
    closes = close_rows(work, api, local, live, receiving, root, parts, only)
    if closes:
        result["closes"] = closes
    if live:
        graph(work / "verified-parts", parts, verified, receiving, local, head, api)
        api.rebind(api.snapshots.values())
    write_file(work, "topology-closes", "".join(close_row_text(row) + "\n" for row in closes).encode("utf-8"))
    write_file(work, "topology-repository", (receiving + "\n").encode("ascii"))
    write_file(work, "topology-allocated-ids", (" ".join(parts) + "\n").encode("ascii"))
    write_file(work, "topology-local-parts", "".join(
        p["path"] + "\n" for p in result["parts"]
        if p["repository"] and p["repository"].lower() == receiving.lower() and p["state"] != "locally observed"
    ).encode("utf-8"))
    write_file(work, "topology-parts", "".join(
        f"  {p['id']}: {p['repository'] + ':' if p['repository'] else ''}{p['path']} ({p['state']})\n"
        for p in result["parts"]
    ).encode("utf-8"))
    return result


def publish(work, payload):
    evidence = payload["evidence"]
    tmp = write_file(work, "topology-result.tmp", (json.dumps(payload, ensure_ascii=True) + "\n").encode("ascii"))
    tmp.replace(work / "topology-result")
    write_file(work, "topology-evidence", (json.dumps(evidence, ensure_ascii=True) + "\n").encode("ascii"))
    if evidence["status"] == "verified" and "owned_scope" in evidence:
        root = evidence["root"]
        owned = ", ".join(evidence["owned_scope"]) or ("all bounds" if not evidence["scope"] else "no owned parts")
        summary = f"Spec root: {root['repository']} {root['ref']} at {root['sha']}; owned scope: {owned}."
        if carrier := evidence.get("carrier"):
            source = carrier["source"]
            summary += (f" External carrier {carrier['locator']}: {source['repository']}:{carrier['record']}"
                        f" at {source['sha']}; receiving tasks: {', '.join(carrier['receiving']['tasks'])}.")
        for close in evidence.get("closes", ()):
            summary += f" Ride-along close {close['change']}: {close_text(close['prs'])}."
    elif "message" in evidence:
        summary = evidence["message"]
    else:
        root = evidence.get("root")
        summary = f"Spec topology: {evidence['mode']} ({evidence['configured_root']}); "
        summary += f"{root['repository']} {root['ref']} at {root['sha']}." if root else "remote content unresolved."
    write_file(work, "topology-summary", (summary + "\n").encode("utf-8"))
    write_file(work, "topology-status", (evidence["status"] + "\n").encode("ascii"))


def main(argv):
    op, work, *args = argv
    if op == "selector":
        try:
            kind, detail = carrier_line(work, *args)
        except (OSError, ValueError, UnicodeError, TypeError, AttributeError):
            kind, detail = "invalid", "Cannot read the pull request record."
        print(f"{kind} {detail}".rstrip())
        return 0
    work = Path(work)
    os.umask(0o077)
    if op in ("carrier-preflight", "carrier-closes"):
        try:
            if op == "carrier-preflight":
                carrier_preflight(work, *args)
            else:
                carrier_closes(work, *args)
        except (Unavailable, OSError, ValueError) as exc:
            print(str(exc) if isinstance(exc, Unavailable) else "Cannot read complete carrier close evidence.",
                  file=sys.stderr)
            return 1
        return 0
    try:
        if op == "evaluate":
            evidence, api = snapshots(work, *args)
            publish(work, {"evidence": evidence, "requests": api.requests, "bindings": list(api.snapshots.values())})
        elif op == "finish":
            prepared = json.loads((work / "topology-result").read_text(encoding="ascii"))
            api = Github(work, prepared["requests"])
            for close in prepared["evidence"].get("closes", ()):
                recheck_readiness(api, close["prs"])
            api.rebind(prepared["bindings"])
            publish(work, {"evidence": prepared["evidence"]})
        elif op == "diagnostic":
            repo, selector, live = args
            publish(work, {"evidence": diagnostic(work, repo, selector, live == "true")})
        elif op == "readiness":
            repo, selector, change = args
            result = diagnostic(work, repo, selector, True, change)
            rows = result.get("closes", [])
            if len(rows) != 1 or rows[0]["state"] != "ready":
                reason = close_row_text(rows[0]) if len(rows) == 1 else (
                    f"{change}: no distributed record on the trusted default")
                raise Unavailable(reason + ".")
            publish(work, {"evidence": {"status": "verified", "message": close_row_text(rows[0]) + "."}})
        elif op == "bounds":
            publish(work, {"evidence": read_bounds(work, *args)})
        else:
            return 2
    except (Unavailable, OSError, ValueError, UnicodeError) as exc:
        message = str(exc) if isinstance(exc, Unavailable) else "Cannot read complete spec topology evidence."
        evidence = {"status": "unavailable", "message": message}
        if op == "diagnostic":
            evidence.update(mode="root" if selector == "self" else "linked", configured_root=selector)
            for name in ("topology-repository", "topology-allocated-ids", "topology-local-parts", "topology-parts"):
                write_file(work, name, b"\n")
        publish(work, {"evidence": evidence})
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
