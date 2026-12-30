"""Shared changed-path inventory and component matching."""

from fnmatch import fnmatchcase
import json
import os
import re
import subprocess


CONFIG = ".prdkit/memory/review-checks.json"


def changed_paths(root, start, head, *, context):
    """Return the raw path bytes of the net diff, with renames split into both sides."""
    reason = f"Cannot read the net diff for {context} from a single trusted merge base"
    require(bool(start), reason)
    git_env = dict(os.environ, GIT_NO_REPLACE_OBJECTS="1", GIT_NO_LAZY_FETCH="1", GIT_ALLOW_PROTOCOL="")
    diff = subprocess.run(
        ["git", "-C", root, "diff", "--name-status", "-z", "--no-renames", "--no-ext-diff",
         "--no-textconv", "--no-relative", "--ignore-submodules=none", start, head, "--"],
        env=git_env, stdin=subprocess.DEVNULL, capture_output=True, check=False,
    )
    require(diff.returncode == 0 and (not diff.stdout or diff.stdout.endswith(b"\0")), reason)
    fields = diff.stdout.split(b"\0")[:-1]
    require(len(fields) % 2 == 0 and all(fields[1::2]), reason)
    require(all(status in {b"A", b"D", b"M", b"T"} for status in fields[::2]),
            f"Unknown Git path status in the net diff for {context}")
    return sorted(set(fields[1::2]))


def require(condition, reason):
    if not condition:
        raise ValueError(reason)


def unique_object(pairs):
    obj = {}
    for key, value in pairs:
        require(key not in obj, f"duplicate JSON key: {key!r}")
        obj[key] = value
    return obj


def valid_name(name):
    return isinstance(name, str) and name.isprintable() and bool(name.strip())


def positive_id(value):
    return type(value) is int and value > 0


def valid_app_id(value):
    # App.databaseId is a GraphQL Int (32-bit); check-run IDs are parsed at full width elsewhere.
    return positive_id(value) and value <= 2_147_483_647


def parse_bindings(bindings):
    """Validate exact, case-unambiguous names bound to GitHub App database IDs."""
    apps = {}
    folded = set()
    for name, publisher in bindings.items():
        require(valid_name(name), f"invalid check name {name!r}")
        require(name.casefold() not in folded, f"ambiguous check name {name!r} (case variant)")
        require(isinstance(publisher, str) and re.fullmatch(r"app:[1-9][0-9]*", publisher),
                f"{name!r}: expected a positive GitHub App id (app:<id>)")
        app = int(publisher[4:])
        require(valid_app_id(app), f"{name!r}: GitHub App id is out of range")
        apps[name] = app
        folded.add(name.casefold())
    return apps


def parse_map(raw):
    """Return rules and App bindings (None for the original, evidence-only map)."""
    try:
        rules = json.loads(raw.decode("utf-8"), object_pairs_hook=unique_object)
        require(isinstance(rules, dict), "expected a JSON object")
        apps = None
        # All-list objects remain legacy maps, even if a literal glob is named "version".
        if {"version", "checks", "paths"} & rules.keys() and not all(
            isinstance(value, list) for value in rules.values()
        ):
            require(set(rules) == {"version", "checks", "paths"}, "expected only version, checks and paths")
            require(type(rules["version"]) is int and rules["version"] == 2, "expected version 2")
            bindings, rules = rules["checks"], rules["paths"]
            require(isinstance(bindings, dict) and isinstance(rules, dict), "checks and paths must be objects")
            apps = parse_bindings(bindings)

        for pattern, checks in rules.items():
            require(pattern.isprintable() and "\\" not in pattern and all(
                part not in {"", ".", ".."} and ("**" not in part or part == "**")
                for part in pattern.split("/")), f"invalid repository-relative glob {pattern!r}")
            require(isinstance(checks, list) and checks and all(map(valid_name, checks))
                    and len(set(checks)) == len(checks), f"{pattern!r}: expected distinct nonempty check names")
            for name in checks:
                require(apps is None or name in apps, f"{pattern!r}: unbound check name {name!r}")
        return {key: sorted(rules[key]) for key in sorted(rules)}, apps
    except (ValueError, RecursionError) as exc:
        raise ValueError(f"{CONFIG}: {exc}") from exc


def glob_matches(pattern, path):
    # Match slash-separated components. Only an entire ** component crosses directories.
    names = path.split("/")
    positions = {0}
    for part in pattern.split("/"):
        if not positions:
            return False
        if part == "**":
            positions = set(range(min(positions), len(names) + 1))
        else:
            positions = {i + 1 for i in positions if i < len(names) and fnmatchcase(names[i], part)}
    return len(names) in positions


def names_for_path(rules, path):
    return sorted({name for pattern, checks in rules.items() if glob_matches(pattern, path) for name in checks})
