#!/usr/bin/env bash
# Offline index comparison only. Never open locators, infer scope or issue approval.
set -eu
exec python3 -IB -X utf8 - "$@" <<'PY'
import argparse
import datetime as dt
import hashlib
import json
import re
import sys
from pathlib import Path


def require(condition, message):
    if not condition:
        raise ValueError(message)


def unique(pairs):
    result = {}
    for key, value in pairs:
        require(key not in result, "duplicate JSON key")
        result[key] = value
    return result


def read(path):
    raw = Path(path).read_bytes()
    require(raw.endswith(b"\n") and b"\r" not in raw, "expected LF-terminated JSON")
    obj = json.loads(raw.decode("utf-8"), object_pairs_hook=unique)
    require(type(obj) is dict, "expected a JSON object")
    return obj, hashlib.sha256(raw).hexdigest()


def identifier(value):
    require(isinstance(value, str) and re.fullmatch(r"[a-zA-Z0-9][a-zA-Z0-9_.:-]{0,127}", value),
            "expected a literal identifier")
    return value


def revision(value):
    require(isinstance(value, str) and re.fullmatch(r"[a-f0-9]{40}", value) and value != "0"*40,
            "expected a non-null full revision")
    return value


def date(value):
    require(isinstance(value, str) and re.fullmatch(r"[0-9]{4}-[0-9]{2}-[0-9]{2}", value),
            "expected a YYYY-MM-DD date")
    return dt.date.fromisoformat(value)


def compare(args):
    scope, head = identifier(args.scope), revision(args.head)
    today = date(args.as_of) if args.as_of is not None else dt.datetime.now(dt.timezone.utc).date()
    rules, digest = read(args.policy)
    index, _ = read(args.index)
    require(rules and set(index) == {"policy_sha256", "scope", "head", "controls"}, "invalid inputs")
    for name, controls in rules.items():
        identifier(name)
        require(type(controls) is dict and controls, "empty or invalid scope")
        for control, duties in controls.items():
            identifier(control)
            require(type(duties) is list and duties, "expected obligations")
            require(len({identifier(d) for d in duties}) == len(duties), "repeated obligation")
    require(isinstance(index["policy_sha256"], str) and re.fullmatch(r"[0-9a-f]{64}", index["policy_sha256"]),
            "expected policy SHA-256")
    records = index["controls"]
    require(type(records) is dict, "expected indexed controls")
    for key, item in records.items():
        identifier(key)
        require(type(item) is dict and set(item) == {"source", "result", "observed", "expires"},
                "invalid control entry")
        require(item["result"] in ("pass", "fail", "unknown"), "invalid result")
        source = item["source"]
        require(isinstance(source, str) and source.strip() and source.isprintable(), "invalid source")
        require(date(item["observed"]) < date(item["expires"]), "invalid evidence interval")

    gaps = []
    if scope not in rules:
        gaps.append("unknown-scope")
    if identifier(index["scope"]) != scope:
        gaps.append("different-scope")
    if revision(index["head"]) != head:
        gaps.append("different-head")
    if index["policy_sha256"] != digest:
        gaps.append("changed-policy")
    rows = []
    if not gaps:
        for control, duties in rules[scope].items():
            row = {"control": control, "obligations": duties}
            item = records.get(control)
            if item is None:
                row["state"] = "missing"
            else:
                row.update(item)
                if today < date(item["observed"]):
                    row["state"] = "future"
                elif today >= date(item["expires"]):
                    row["state"] = "expired"
                elif item["result"] != "pass":
                    row["state"] = item["result"]
                else:
                    row["state"] = "inspect-source"
            rows.append(row)
    print(json.dumps(dict(authority="none", scope=scope, head=head, as_of=str(today),
                          policy_sha256=digest, gaps=gaps, controls=rows)))
    return 1 if gaps or any(r["state"] != "inspect-source" for r in rows) else 0


parser = argparse.ArgumentParser(prog="evidence-scope.sh", allow_abbrev=False,
                                 description="Find gaps in exported control evidence")
parser.add_argument("policy")
parser.add_argument("index")
for option in ("--scope", "--head", "--as-of"):
    parser.add_argument(option, action="append", required=option != "--as-of",
                        help="UTC replay date (default: today)" if option == "--as-of" else None)
args = parser.parse_args()
for key in ("scope", "head", "as_of"):
    values = getattr(args, key)
    if values:
        if len(values) != 1:
            parser.error("repeated option: " + key)
        setattr(args, key, values[0])
try:
    sys.exit(compare(args))
except (OSError, ValueError, RecursionError) as error:
    parser.error(str(error))
PY
