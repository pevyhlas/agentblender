"""Trusted path floors and review lens obligations, independent of the code host."""

import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile


if __name__ == "__main__":
    # The installed entry point runs with Python's isolated module search path.
    sys.path.insert(0, str(Path(__file__).resolve().parent))
from review_check_map import changed_paths, glob_matches, unique_object
if __name__ == "__main__":
    sys.path.pop(0)


TIERS = ("T0", "T1", "T2", "T3")
KEY = "review-path-policy"
CONFIG = ".prdkit/memory/config.md"
LENS = re.compile(r"[a-z0-9][a-z0-9_.-]*")


class PolicyError(ValueError):
    def __init__(self, entry, reason):
        super().__init__(reason)
        self.entry = entry


def require(condition, entry, reason):
    if not condition:
        raise PolicyError(entry, reason)


def validate_glob(pattern, entry="glob"):
    require(isinstance(pattern, str) and pattern.isprintable() and pattern
            and not pattern.startswith("!") and not any(c in pattern for c in "\\[]"),
            entry, f"invalid repository-relative glob {pattern!r}")
    parts = pattern.split("/")
    require(all(p not in {"", ".", ".."} and ("**" not in p or p == "**") for p in parts)
            and ("**", "**") not in zip(parts, parts[1:]),
            entry, f"invalid repository-relative glob {pattern!r}")
    return pattern


class ObjectPairs(list):
    """Keep member locations until duplicate keys have been checked."""


def json_members(value, entry):
    if isinstance(value, ObjectPairs):
        result = {}
        for key, child in value:
            require(key not in result, entry, f"duplicate JSON key {key!r}")
            child_entry = f"{entry}.{key}" if entry else key
            result[key] = json_members(child, child_entry)
        return result
    if isinstance(value, list):
        return [json_members(child, f"{entry}[{i}]") for i, child in enumerate(value)]
    return value


def names(value, entry):
    require(isinstance(value, list) and value, entry, "expected a nonempty array of lens names")
    seen = set()
    for i, lens in enumerate(value):
        require(isinstance(lens, str) and LENS.fullmatch(lens), f"{entry}[{i}]", f"invalid lens {lens!r}")
        require(lens not in seen, f"{entry}[{i}]", f"repeated lens {lens!r}")
        seen.add(lens)
    return value


def invalid_constant(value):
    raise PolicyError("", f"invalid JSON constant {value}")


def parse_policy(raw):
    """Return validated path rules in configuration order and optional tier requirements."""
    require(b"\r" not in raw and b"\n" not in raw, "", "expected one line of JSON")
    try:
        policy = json_members(json.loads(raw.decode("utf-8"), object_pairs_hook=ObjectPairs,
                                         parse_constant=invalid_constant), "")
    except PolicyError:
        raise
    except (ValueError, RecursionError) as exc:
        raise PolicyError("", f"expected a one-line UTF-8 JSON object: {exc}") from exc
    require(isinstance(policy, dict), "", "expected a JSON object")
    unknown = policy.keys() - {"paths", "tiers"}
    require(not unknown, "", f"unknown member {min(unknown, default='')!r}")
    paths = policy.get("paths")
    require(isinstance(paths, list) and paths, "paths", "expected a nonempty array")
    seen = set()
    for i, row in enumerate(paths):
        entry = f"paths[{i}]"
        require(isinstance(row, dict), entry, "expected an object")
        unknown = row.keys() - {"glob", "min_tier", "require"}
        require(not unknown, entry, f"unknown member {min(unknown, default='')!r}")
        glob = validate_glob(row.get("glob"), f"{entry}.glob")
        require(glob not in seen, f"{entry}.glob", f"duplicate glob {glob!r}")
        seen.add(glob)
        require("min_tier" in row or "require" in row, entry, "expected min_tier or require")
        if "min_tier" in row:
            require(row["min_tier"] in TIERS, f"{entry}.min_tier", f"invalid tier {row['min_tier']!r}")
        if "require" in row:
            names(row["require"], f"{entry}.require")
    require(any("min_tier" in row for row in paths), "paths", "expected at least one floor-bearing row")
    tiers = policy.get("tiers", {})
    if "tiers" in policy:
        require(isinstance(tiers, dict) and tiers, "tiers", "expected a nonempty object")
    for tier, value in tiers.items():
        require(tier in TIERS, "tiers", f"invalid tier {tier!r}")
        names(value, f"tiers.{tier}")
    return paths, tiers


def visible(text):
    return "".join(char if char.isprintable() else ascii(char)[1:-1] for char in text)


def path_evidence(raw, path):
    if any("\udc80" <= char <= "\udcff" for char in path):
        return dict(path=visible(path), path_bytes_hex=raw.hex())
    return dict(path=path)


def reason_text(reason):
    kind = reason["kind"]
    if kind == "path":
        return f'path {json.dumps(visible(reason["path"]), ensure_ascii=False)} matched {json.dumps(reason["glob"], ensure_ascii=False)}'
    if kind == "tier":
        return f'effective tier {reason["tier"]}'
    if kind == "builtin-tier":
        return f'{reason["tier"]} requires design when review-lenses is in use'
    return visible(reason["detail"])


def add_error(report, code, entry, message, **evidence):
    report["errors"].append(dict(code=code, entry=entry, message=visible(message), **evidence))


def binding_errors(paths, tiers, mapping, line, report):
    requirements = [(f"paths[{i}].require", row.get("require", [])) for i, row in enumerate(paths)]
    requirements += [(f"tiers.{tier}", lenses) for tier, lenses in tiers.items()]
    for entry, lenses in requirements:
        for i, lens in enumerate(lenses):
            if lens not in mapping:
                loc = f"{entry}[{i}]"
                add_error(report, "unmapped-lens", loc,
                          f"{CONFIG} line {line}: {loc}: lens {lens!r} has no eligible review-lenses mapping")


def evaluate(paths, tiers, inventory, declared, legacy_floor, legacy_source, mapping, line, report, carrier=()):
    floor = legacy_floor or "T0"
    sources = [legacy_source] if legacy_floor else []
    reasons = {}
    rules = sorted(paths, key=lambda rule: rule["glob"])
    for raw in inventory:
        path = raw.decode("utf-8", "surrogateescape")
        evidence = path_evidence(raw, path)
        covered = False
        for row in rules:
            if not glob_matches(row["glob"], path):
                continue
            reason = dict(kind="path", glob=row["glob"], **evidence)
            if "min_tier" in row:
                covered = True
                tier = row["min_tier"]
                if tier > floor:
                    floor, sources = tier, []
                if tier == floor:
                    sources.append(reason)
            for lens in row.get("require", []):
                reasons.setdefault(lens, []).append((row["glob"], raw, reason))
        if not covered:
            shown = json.dumps(visible(evidence["path"]), ensure_ascii=False)
            add_error(report, "uncovered-path", "paths",
                      f"{CONFIG} line {line}: paths: {shown} must match a floor-bearing row", **evidence)
    if report["errors"]:
        report["status"] = "invalid"
        return
    effective = max(declared, floor)
    report.update(status="evaluated", floor=dict(tier=floor, sources=sources), effective_tier=effective)
    required = {lens: [reason for _, _, reason in sorted(rows)] for lens, rows in reasons.items()}
    for lens in tiers.get(effective, []):
        required.setdefault(lens, []).append(dict(kind="tier", tier=effective))
    if effective == "T3" and mapping:
        required.setdefault("design", []).insert(0, dict(kind="builtin-tier", tier="T3"))
        if "design" not in mapping:
            report["status"] = "invalid"
            add_error(report, "unmapped-lens", "review-lenses",
                      f"{CONFIG} line {line}: T3 requires a review-lenses mapping for design")
    # An external carrier's or a ride-along closed record's lenses are a minimum the PR meets
    # with its own approvals.
    for lens, kind, detail, source in carrier:
        required.setdefault(lens, []).append(dict(kind=kind, detail=detail))
        if lens not in mapping:
            report["status"] = "invalid"
            add_error(report, "unmapped-lens", "review-lenses",
                      f"{CONFIG} line {line}: {source} requires lens {lens!r}, which has no review-lenses mapping")
    report["required_lenses"] = [
        dict(lens=lens, reasons=rows, state="not-checked", approval=None)
        for lens, rows in sorted(required.items())
    ]


def issuer_policy(host, work, state):
    if host == "none":
        return dict(state="not-applicable", entries=[])
    if state != "read":
        return dict(state="not-checked", entries=[])
    entries = [dict(zip(("key", "state"), line.split("\t"), strict=True))
               for line in (work / "path-issuers").read_text().splitlines()]
    if any(row["state"] in {"invalid", "duplicate"} for row in entries):
        state = "invalid"
    else:
        state = "missing" if entries else "configured"
    return dict(state=state, entries=entries)


def obligations(root, target, start, head, declared, floor, floor_kind, floor_detail, host, work,
                line, mapping_state, issuer_state, legacy_known):
    report = dict(status="unavailable", declared_tier=declared or None, effective_tier=None, floor=None,
                  required_lenses=[], issuer_policy=issuer_policy(host, work, issuer_state),
                  warnings=[], errors=[])
    mapping = {}
    try:
        paths, tiers = parse_policy((work / "path-value").read_bytes())
    except PolicyError as exc:
        report["status"] = "invalid"
        entry = visible(exc.entry or KEY)
        add_error(report, "invalid-policy", entry, f"{CONFIG} line {line}: {entry}: {exc}")
        return report, mapping
    if mapping_state != "valid":
        report["status"] = mapping_state
        detail = visible((work / "path-mapping-error").read_bytes().decode("utf-8", "surrogateescape").rstrip("\n"))
        add_error(report, "lens-mapping", "review-lenses", f"{CONFIG} line {line}: {detail}")
        return report, mapping
    lenses = (work / "path-mapping").read_text().strip()
    for entry in lenses.split(",") if lenses else []:
        lens, ids = entry.split("=")
        mapping[lens] = ids.split("|")
    binding_errors(paths, tiers, mapping, line, report)
    if report["errors"]:
        report["status"] = "invalid"
        return report, mapping
    try:
        inventory = changed_paths(root, start if target else "", head, context="review-path-policy")
    except (ValueError, OSError) as exc:
        add_error(report, "unavailable-range", "paths", f"{CONFIG} line {line}: {exc}")
        return report, mapping
    if legacy_known != "true" or declared not in TIERS:
        add_error(report, "unavailable-tier", "tier",
                  f"{CONFIG} line {line}: cannot determine the declared tier and legacy floor")
        return report, mapping
    floor_detail = floor_detail.encode("utf-8", "surrogateescape").decode("utf-8", "backslashreplace")
    carrier = []
    for name, kind, detail, source in (
        ("carrier-lenses", "carrier", "the external carrier record requires it", "the external carrier"),
        ("close-lenses", "close", "a ride-along closed record requires it", "a ride-along closed record"),
    ):
        lenses = work / name
        if lenses.is_file():
            carrier += [(lens, kind, detail, source) for lens in lenses.read_text(encoding="ascii").splitlines()]
    evaluate(paths, tiers, inventory, declared, floor, dict(kind=floor_kind, detail=floor_detail),
             mapping, line, report, carrier)
    return report, mapping


def load_json(path):
    return json.loads(path.read_text(encoding="utf-8"), object_pairs_hook=unique_object)


def write_json(path, value):
    path.write_text(json.dumps(value, separators=(",", ":"), ensure_ascii=True) + "\n", encoding="ascii")


def write_lines(path, lines):
    path.write_text("".join(line + "\n" for line in lines), encoding="utf-8")


class DecisionRefused(ValueError):
    def __init__(self, reason, detail):
        super().__init__(detail)
        self.reason = reason


def prove(condition, reason, detail):
    if not condition:
        raise DecisionRefused(reason, detail)


def decision_shell(bash, command, *args, data=b""):
    scripts = Path(__file__).resolve().parent
    env = dict(os.environ, BASH_ENV="", GIT_NO_REPLACE_OBJECTS="1", GIT_NO_LAZY_FETCH="1",
               GIT_ALLOW_PROTOCOL="")
    load = 'set -euo pipefail; source "$1/spec-lib.sh"; source "$1/review-policy-lib.sh"; shift; '
    return subprocess.run([bash, "--noprofile", "--norc", "-c", load + command, "_", scripts, *args],
                          input=data, capture_output=True, check=True, env=env).stdout


def decision_entry(bash, root, revision, path, reason):
    try:
        return decision_shell(bash, 'review_record_tree_entry "$@"', root, revision, path).split()
    except (OSError, subprocess.SubprocessError) as exc:
        raise DecisionRefused(reason, f"Cannot read {path} at {revision}; make its objects available") from exc


def decision_blob(bash, root, entry):
    return decision_shell(bash, 'git -C "$1" cat-file blob "$2"', root, entry[2])


def decision_rows(data):
    rows = []
    for row in data.decode("utf-8").split("\n")[:-1]:
        kind, label, number, *detail = row.split("\x1f")
        rows.append((kind, label, int(number), *detail))
    return rows


def decision_projection(bash, work, lines, signals):
    shown = dict(signals.visible_lines(line + "\n" for line in lines))
    masked = [shown.get(number, "") for number in range(1, len(lines) + 1)]
    (work / "decision-visible").write_bytes(
        "".join(line + "\n" for line in masked).encode("utf-8", "surrogateescape"))
    rows = decision_rows(decision_shell(
        bash, 'spec_change_metadata "$1" decision-visible', work / "decision-visible"))
    return masked, rows


def decision_parent(bash, work, source, lines, signals, location, *, open_required):
    issues, state_line, evidence, rows, raw_tasks, masked = decision_parent_issues(
        bash, work, source, lines, signals, open_required=open_required)
    if issues:
        line, message = min(issues, key=lambda issue: issue[0])
        where = f"{location}:{line}" if line else location
        raise DecisionRefused("parent-ineligible", f"{where}: {message}")
    return state_line, int(evidence), rows, raw_tasks, masked


def decision_parent_issues(bash, work, source, lines, signals, *, open_required):
    masked, rows = decision_projection(bash, work, lines, signals)
    evidence = decision_shell(bash, '''
        record_tiers < "$1" > "$3/raw-tiers"
        record_tiers < "$2" > "$3/visible-tiers"
        spec_change_metadata "$1" decision > "$3/raw-projection"
        spec_specified_tasks "$1"
    ''', source, work / "decision-visible", work)
    raw_tasks = {row[2]: row[1:] for row in decision_rows((work / "raw-projection").read_bytes())
                 if row[0] == "decision-task"}
    sections = {section: [row[2] for row in rows if row[:2] == ("section", section)]
                for section in ("Bounds", "Stays owner", "Escalate if", "Tasks", "State")}
    issues = []
    if any((work / name).read_bytes() != b"T3\n" for name in ("raw-tiers", "visible-tiers")):
        issues.append((0, "expected exactly one visible **Tier**: T3"))
    for section, matches in sections.items():
        first = next(iter(matches), 0)
        if not first or lines[first - 1] != f"## {section}" or lines[first - 1] != masked[first - 1]:
            issues.append((first, f"expected one exact ## {section} section"))
        elif len(matches) > 1:
            issues.append((matches[1], f"duplicate ## {section} section"))
    issues.extend((row[2], "the decision cannot have **Implements**")
                  for row in rows if row[:2] == ("field", "Implements"))
    steps = [row for row in rows if row[:2] == ("field", "Step")]
    step_line = steps[0][2] if steps else 0
    if (evidence == b"-\n" or len(steps) != 1 or steps[0][3] != "State"
            or lines[step_line - 1] != "**Step**: specified"
            or lines[step_line - 1] != masked[step_line - 1]):
        issues.append((step_line or next(iter(sections["State"]), 0),
                        "expected one visible **Step**: specified directly in ## State"))
    statuses = [row for row in rows if row[:2] == ("field", "Feature status")]
    state_line = 0
    if not statuses:
        issues.append((next(iter(sections["State"]), 0), "expected one **Feature status** in ## State"))
    else:
        _, _, state_line, area = statuses[0]
        states = {f"**Feature status**: {state}": state
                  for state in ("pending", "in-progress", "complete", "dropped")}
        state = states.get(lines[state_line - 1])
        if not state or area != "State" or lines[state_line - 1] != masked[state_line - 1]:
            issues.append((state_line, "expected an exact standalone **Feature status** in ## State"))
        elif open_required and state in {"complete", "dropped"}:
            issues.append((state_line, f"decision status {state} cannot authorize delivery"))
        if len(statuses) > 1:
            issues.append((statuses[1][2], "duplicate **Feature status** field"))
    for section in ("Stays owner", "Escalate if"):
        if sections[section] and not any(row[:2] == ("owner", section) for row in rows):
            issues.append((sections[section][0], f"## {section} needs a nonempty prose bullet"))
    return issues, state_line, evidence, rows, raw_tasks, masked


def decision_tasks(rows, raw_tasks, masked, count, signals, location, task):
    tasks = {}
    for _, key, number, issue in (row for row in rows if row[0] == "decision-task"):
        reason = "task-not-open"
        where = f"{location}:{number}: cannot verify {task}: "
        prove(not issue, reason, where + issue)
        prove(raw_tasks.get(number) == (key, number, ""), reason, where + "task is not an exact source row")
        bullet, text, checkbox, outcome = signals.task_line(masked[number - 1].rstrip())
        issue = signals.task_advisory(text, checkbox, outcome) if bullet else None
        prove(not issue, reason, where + (issue or ""))
        prove(key not in tasks, reason, where + f"duplicate task {key}")
        tasks[key] = number
    prove(len(tasks) == count, "task-not-open",
          f"{location}: {task}: ## Tasks does not account for every raw open checkbox")
    return tasks


def decision_bounds(rows, lines, masked, location):
    bounds = [row for row in rows if row[0] == "bound"]
    number = bounds[min(1, len(bounds) - 1)][2] if bounds else None
    where = f"{location}:{number}" if number else location
    prefix = "- Delivery paths: "
    reason = "invalid-bounds"
    prove(len(bounds) == 1 and bounds[0][3] == "Bounds"
          and lines[number - 1].startswith(prefix) and lines[number - 1] == masked[number - 1],
          reason, f"{where}: expected one standalone - Delivery paths: <JSON> directly in ## Bounds")
    raw = lines[number - 1][len(prefix):]
    prove("<!--" not in raw and "-->" not in raw, reason,
          f"{where}: use JSON Unicode escapes for Markdown comment delimiters")
    try:
        value = json.loads(raw, parse_constant=invalid_constant)
        require(isinstance(value, list) and value, "", "expected a nonempty JSON array")
        patterns = set()
        for i, pattern in enumerate(value):
            entry = f"Delivery paths[{i}]"
            validate_glob(pattern, entry)
            require(pattern not in patterns, entry, f"duplicate glob {pattern!r}")
            patterns.add(pattern)
    except (ValueError, RecursionError) as exc:
        entry = exc.entry if isinstance(exc, PolicyError) and exc.entry else "Delivery paths"
        raise DecisionRefused(reason, f"{where}: {entry}: {exc}") from exc
    return patterns


def decision_versions(work, parent, original, final, head):
    raw = (work / "record-versions").read_bytes()
    fields = raw.split(b"\0")[:-1]
    prove(raw.endswith(b"\0") and len(fields) % 2 == 0, "proof-unavailable",
          "Cannot read the complete branch and net record inventory")
    seen = False
    for path, meta in zip(fields[::2], fields[1::2]):
        if path != parent.encode("ascii"):
            continue
        seen = True
        mode, blob, revision = meta.split(b" ")
        prove(mode == b"100644" and blob in {original, final} and revision, "parent-edit",
              f"{parent} at {revision.decode('ascii') or head}: the branch contains another version or mode")
    prove(seen, "proof-unavailable", f"{parent} is missing from the branch and net record inventory")


def decision_close(bash, root, start, head, last, log):
    if not last:
        return False
    before_close = decision_shell(bash, 'git -C "$1" rev-parse --verify "$2^"', root, last).strip()
    entry = decision_entry(bash, root, last, log, "proof-unavailable")
    return (entry[:2] == [b"100644", b"blob"]
            and entry == decision_entry(bash, root, head, log, "proof-unavailable")
            and not decision_entry(bash, root, start, log, "proof-unavailable")
            and not decision_entry(bash, root, before_close.decode("ascii"), log, "proof-unavailable"))


def decision_scope(bash, root, inventory, patterns, child, parent, log, start, head, last):
    exempt = {child.encode("ascii"), parent.encode("ascii")}
    if log.encode("ascii") in inventory and decision_close(bash, root, start, head, last, log):
        exempt.add(log.encode("ascii"))
    delivery = [raw for raw in inventory if raw not in exempt]
    prove(delivery, "no-delivery-path", "The diff has no delivery path outside the record and close metadata")
    classes = decision_shell(bash, "review_classify_paths", data=b"\0".join(delivery) + b"\0").splitlines()
    paths = [raw.decode("utf-8", "surrogateescape") for raw in delivery]
    for path, layer in zip(paths, classes, strict=True):
        prove(layer in {b"L2", b"other"}, "protected-path",
              f'{json.dumps(visible(path), ensure_ascii=False)} is a protected path; claim **Tier**: T3')
    for path in paths:
        prove(any(glob_matches(pattern, path) for pattern in patterns), "outside-bounds",
              f'{json.dumps(visible(path), ensure_ascii=False)} is outside the trusted target decision’s Delivery paths')


def record_signals():
    # Keep the optional decision dependency out of the ordinary path-policy route.
    sys.path.insert(0, str(Path(__file__).resolve().parent))
    try:
        import record_signals as signals
    finally:
        sys.path.pop(0)
    return signals


def decision(work, bash, root, policy, target, start, head, child, parent, task, log, last, link_line):
    signals = record_signals()
    blob = ""
    try:
        carrier = work / "selected-record"
        lines = carrier.read_bytes().decode("utf-8", "surrogateescape").split("\n")[:-1]
        masked, rows = decision_projection(bash, work, lines, signals)
        links = [row for row in rows if row[:2] == ("field", "Implements")]
        prove(links == [("field", "Implements", int(link_line), "header")]
              and masked[int(link_line) - 1] == lines[int(link_line) - 1],
              "invalid-link", f"{child}:{link_line}: expected one visible standalone **Implements** in the header")
        try:
            inventory = changed_paths(root, start, head, context="decision delivery")
        except (ValueError, OSError) as exc:
            raise DecisionRefused("proof-unavailable", str(exc)) from exc
        location = f"{parent} at {target}"
        original = decision_entry(bash, root, target, parent, "parent-unreadable")
        prove(original, "parent-missing", f"{location}: no open decision record on the trusted target")
        prove(original[:2] == [b"100644", b"blob"], "parent-unreadable",
              f"{location}: expected a regular non-executable decision record")
        try:
            raw = decision_blob(bash, root, original)
            blob = original[2].decode("ascii")
            lines = raw.decode("utf-8").split("\n")[:-1]
        except (UnicodeError, OSError, subprocess.SubprocessError) as exc:
            raise DecisionRefused("parent-unreadable", f"{location}: cannot read UTF-8 decision text") from exc
        prove(raw.endswith(b"\n") and b"\0" not in raw and b"\r" not in raw,
              "parent-unreadable", f"{location}: expected NUL-free, CR-free, LF-terminated text")
        for revision, label in ((start, "change start"), (policy, "trusted policy tip")):
            if revision != target:
                entry = decision_entry(bash, root, revision, parent, "parent-baseline")
                prove(entry == original or (label == "trusted policy tip" and not entry), "parent-baseline",
                      f"{parent} at the {label} {revision} differs from {target}; sync or review at T3")
        source = work / "decision-parent"
        source.write_bytes(raw)
        state_line, count, rows, raw_tasks, masked = decision_parent(
            bash, work, source, lines, signals, location, open_required=True)
        tasks = decision_tasks(rows, raw_tasks, masked, count, signals, location, task)
        prove(task in tasks, "task-not-open", f"{location}: {task} is not open in ## Tasks")
        patterns = decision_bounds(rows, lines, masked, location)
        final = decision_entry(bash, root, head, parent, "parent-edit")
        next_state = "**Feature status**: " + ("in-progress" if len(tasks) > 1 else "complete")
        lines[state_line - 1] = masked[state_line - 1] = next_state
        del lines[tasks[task] - 1]
        del masked[tasks[task] - 1]
        expected = "".join(line + "\n" for line in lines).encode("utf-8")
        try:
            exact = final[:2] == [b"100644", b"blob"] and decision_blob(bash, root, final) == expected
        except (OSError, subprocess.SubprocessError) as exc:
            raise DecisionRefused("parent-edit", f"{parent} at {head}: cannot read the proposed decision") from exc
        prove(exact, "parent-edit", f"{parent} at {head}: delete only {task} and set {next_state}")
        source.write_bytes(expected)
        try:
            _, count, rows, raw_tasks, final_masked = decision_parent(
                bash, work, source, lines, signals, f"{parent} at {head}", open_required=False)
            remaining = decision_tasks(rows, raw_tasks, final_masked, count, signals, f"{parent} at {head}", task)
        except DecisionRefused as exc:
            raise DecisionRefused("parent-edit", str(exc)) from exc
        prove(masked == final_masked and list(remaining) == [key for key in tasks if key != task],
              "parent-edit", f"{parent} at {head}: deleting {task} changes other visible decision text")
        decision_versions(work, parent, original[2], final[2], head)
        decision_scope(bash, root, inventory, patterns, child, parent, log, start, head, last)
    except DecisionRefused as exc:
        return exc.reason, blob, visible(str(exc))
    except (OSError, ValueError, subprocess.SubprocessError):
        return "proof-unavailable", blob, f"Cannot read the complete decision proof for {parent} at {target}"
    return "verified", blob, f"Decision delivery: {task} in trusted target decision {parent} at {target}"


INTENT_PLACEHOLDER = "<Why now, for whom?>"
TABLE_DELIMITER = re.compile(r"\|?[ \t]*:?-+:?[ \t]*(?:\|[ \t]*:?-+:?[ \t]*)*\|?")
TASK_KEY = re.compile(r"T[0-9]{3}[ \t]+")


def table_rows(text):
    """Count table body rows (below a delimiter row) with a nonblank cell."""
    count, body = 0, False
    for line in text:
        row = line.strip(" \t")
        if not row.startswith("|"):
            body = False
        elif TABLE_DELIMITER.fullmatch(row):
            body = True
        elif body and row.strip("| \t"):
            count += 1
    return count


def task_check(text):
    """The check a task names: the text after its last semicolon (outcome; dependency; check)."""
    outcome = TASK_KEY.sub("", text, count=1)
    return outcome.rpartition(";")[2].strip(" \t.") if ";" in outcome else ""


def receiving_checks(bash, source, signals):
    """Use the carrier's header and task bodies, including its part-prefix handling."""
    rows = decision_shell(bash, 'spec_change_metadata "$1" carrier', source).decode("utf-8").split("\n")
    if "scope\x1fDelivery\x1fcross-repo" not in rows:
        return None
    checks = set()
    for row in rows:
        if row.startswith("task\x1f"):
            _, _, _, line, _, body = row.split("\x1f")
            if signals.receiving_pr(body):
                checks.add(int(line))
    return checks


def readiness(record, location, bash):
    """Advise, read-only, what a maker would miss in an open decision before delegated delivery.

    The gate's own projection and checks decide sections and tasks; a refusal keeps its reason."""
    signals = record_signals()
    raw = Path(record).read_bytes()
    if not raw.endswith(b"\n") or b"\0" in raw or b"\r" in raw:
        raise ValueError(f"{location}: expected NUL-free, CR-free, LF-terminated text")
    lines = raw.decode("utf-8", "surrogateescape").split("\n")[:-1]
    found = []
    with tempfile.TemporaryDirectory() as directory:
        work = Path(directory)
        source = work / "decision-parent"
        source.write_bytes(raw)
        issues, _, count, rows, raw_tasks, masked = decision_parent_issues(
            bash, work, source, lines, signals, open_required=True)
        found.extend((line, f"the delivery gate refuses it (parent-ineligible): {message}")
                     for line, message in issues)
        checks = [lambda: decision_bounds(rows, lines, masked, location)]
        if count.strip().isdigit():
            checks.insert(0, lambda: decision_tasks(rows, raw_tasks, masked, int(count), signals,
                                                    location, "a task"))
        for check in checks:
            try:
                check()
            except DecisionRefused as exc:
                where = re.match(rf"{re.escape(location)}(?::([0-9]+))?: (.*)", str(exc), re.S)
                line, message = (int(where[1] or 0), where[2]) if where else (0, str(exc))
                found.append((line, f"the delivery gate refuses it ({exc.reason}): {message}"))
        sections = [row for row in decision_rows(decision_shell(
            bash, 'spec_change_metadata "$1" readiness', work / "decision-visible")) if row[0] == "section"]
        receiving = receiving_checks(bash, source, signals) if b"cross-repo" in raw else None
    def body(name):
        start = next((row[2] for row in sections if row[1] == name), 0)
        end = next((row[2] for row in sections if row[2] > start), len(lines) + 1)
        return start, [masked[number - 1] for number in range(start + 1, end)] if start else []
    start, text = body("Intent")
    if not start:
        found.append((0, "no ## Intent section (the L0/L1 summary)"))
    elif not any(line.strip(" \t") not in ("", INTENT_PLACEHOLDER) for line in text):
        found.append((start, "## Intent is empty or the template placeholder (the L0/L1 summary)"))
    start, text = body("Spec edits")
    if not start:
        found.append((0, "no ## Spec edits section"))
    elif not table_rows(text):
        found.append((start, "## Spec edits has no table row"))
    for _, key, number, issue in (row for row in rows if row[0] == "decision-task"):
        if issue:
            continue
        if receiving is not None:
            if number not in receiving:
                found.append((number, f"task {key} must end with — PR: <receiving PR URL>"))
        elif not task_check(signals.task_line(masked[number - 1].rstrip())[3]):
            found.append((number, f"task {key} names no check (end it with ; <check name>)"))
    for line, message in sorted(found, key=lambda item: item[0]):
        where = f"{location}:{line}" if line else location
        print(visible(f"{where}: Decision readiness: {message}"))


def render(report, mapping, replay, host, head, work):
    problems = [error["message"] for error in report["errors"]]
    issuer = report["issuer_policy"]
    if issuer["entries"]:
        entries = ", ".join(f"{row['key']} ({row['state']})" for row in issuer["entries"])
        problems.append(f"{issuer['state'].capitalize()} issuer policy: {entries} in trusted {CONFIG}")
    text = []
    if report["floor"] is not None:
        floor = report["floor"]
        details = "; ".join(reason_text(reason) for reason in floor["sources"])
        trail = f" — {details}" if details else ""
        effective = report["effective_tier"]
        text.append(f"Review path policy: floor {floor['tier']}; effective tier {effective}{trail}")
        if (host == "none" and effective > report["declared_tier"]
                and all(reason["kind"] == "path" for reason in floor["sources"])):
            report["warnings"].append(f"Review path policy raises {report['declared_tier']} to {effective}{trail}.")
    for row in report["required_lenses"]:
        lens = row["lens"]
        exact = any(reason["kind"] != "builtin-tier" for reason in row["reasons"])
        why = "; ".join(map(reason_text, row["reasons"]))
        if replay is not None and report["status"] == "evaluated":
            matches = [approval for approval in replay if str(approval["reviewer"]) in mapping[lens] and
                       (not exact or (approval["kind"] == "exact-head" and approval["given_on"] == head))]
            if matches:
                row.update(state="satisfied", approval=min(matches, key=lambda approval: approval["reviewer"]))
            else:
                row["state"] = "missing"
                on = f"on {head}" if exact else f"counting at {head}"
                problems.append(f"Missing required lens {lens}: {why}; needs a mapped independent APPROVED review {on}")
        if host == "none":
            report["warnings"].append(f"Required lens {lens} was not host-verified: {why}.")
        elif row["state"] != "missing":
            text.append(f"Required lens {lens}: {row['state']} — {why}")
    write_json(work / "path-lens-names", [row["lens"] for row in report["required_lenses"]]
               if report["status"] == "evaluated" else None)
    write_json(work / "path-policy.json", report)
    write_lines(work / "path-policy-problems", problems)
    write_lines(work / "path-policy-text", text)
    write_lines(work / "path-policy-warnings", report["warnings"])


def main(action, directory, *args):
    if action == "readiness":
        return readiness(directory, *args)
    work = Path(directory)
    if action == "evaluate":
        report, mapping = obligations(*args[:9], work, *args[9:])
        write_json(work / "path-obligations", [report, mapping])
        write_lines(work / "path-tier", [f'{report["effective_tier"] or "unknown"} {report["status"]}'])
    elif action == "render":
        host, head, authority = args
        report, mapping = load_json(work / "path-obligations")
        replay = load_json(work / "path-replay") if authority == "host" else None
        render(report, mapping, replay, host, head, work)
    elif action == "decision":
        write_lines(work / "decision-result", ["\x1f".join(decision(work, *args))])
    else:
        raise ValueError(f"Unknown action {action!r}")


if __name__ == "__main__":
    if sys.version_info < (3, 11):
        sys.exit("Review path policy requires Python 3.11 or newer")
    try:
        main(*sys.argv[1:])
    except (OSError, ValueError, RecursionError) as exc:
        sys.exit(visible(str(exc)))
