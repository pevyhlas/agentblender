#!/usr/bin/env bash
# Internal to check-adoption and the focused package builder.
# Invariants:
# Compare whole verified policy files only. No selection affects required reads.
# Threat model:
# Trust the caller's verified pins and private package, never candidate settings,
# prior verdicts or working-tree names. Effect assessment still needs a reviewer.
exec python3 -IB -X utf8 - "$@" <<'PY'
import hashlib, json, re, subprocess, sys
from pathlib import Path

if sys.version_info < (3, 11):
    sys.exit("Policy comparison requires Python 3.11 or newer.")

def require(ok, message):
    if not ok:
        raise ValueError(message)

def unique(pairs):
    require(len(dict(pairs)) == len(pairs), "duplicate map key")
    return dict(pairs)

def names(values, empty=False):
    return (isinstance(values, list) and (empty or values) and
            all(isinstance(v, str) and re.fullmatch(r"[a-z0-9][a-z0-9_.-]{0,63}", v)
                and v not in ("unknown", "unclassified", "policy") for v in values))

def parse(data, pins, path):
    require(data.startswith(b"```json\n") and data.endswith(b"\n```\n"), "expected one JSON fence")
    m = json.loads(data[8:-5].decode(), object_pairs_hook=unique)
    require(isinstance(m, dict) and set(m) == {"version", "lenses", "effects", "paths", "policies"}
            and type(m["version"]) is int and m["version"] == 1, "expected reading map version 1")
    effects, paths, rules = m["effects"], m["paths"], m["policies"]
    require(names(m["lenses"]) and isinstance(effects, dict) and names(list(effects))
            and all(names(v, True) for v in effects.values()), "invalid lenses, effects or interfaces")
    require(isinstance(paths, dict) and paths and all(
        re.fullmatch(r"[\w./ -]+", p, re.ASCII) and
        not {"", ".", ".."}.intersection(p.removesuffix("/").split("/")) and
        names(v) and set(v) <= effects.keys() for p, v in paths.items()), "invalid path coverage")
    require(isinstance(rules, dict) and rules.keys() == pins.keys() - {path},
            "classify every other binding policy exactly once")
    valid = {"operation:review", "operation:follow-up"}
    valid.update("lens:" + v for v in m["lenses"])
    valid.update("effect:" + v for v in effects)
    valid.update("interface:" + v for group in effects.values() for v in group)
    valid.update("path:" + v for v in paths)
    for rule in rules.values():
        require(rule == "always" or (isinstance(rule, list) and
                all(isinstance(t, str) and t in valid for t in rule) and
                any(not t.startswith("lens:") for t in rule)), "invalid or lens-only procedure triggers")
    return m

def verified(data, pin):
    if hashlib.sha256(data).hexdigest() != pin:
        sys.exit("Binding policy hash drift during comparison")
    return data

def triggers(m, requested, lenses, changed, since):
    require(set(lenses) <= set(m["lenses"]), "unknown assignment")
    effects = set(requested)
    require(effects <= m["effects"].keys(), "unclassified effect")
    active = {"operation:review", *("lens:" + lens for lens in lenses)}
    if since:
        active.add("operation:follow-up")
    for path in changed:
        matches = [p for p in m["paths"] if path.startswith(p) and (p.endswith("/") or path == p)]
        require(matches, f"uncovered path: {path!r}")
        for p in matches:
            active.add("path:" + p)
            effects.update(m["paths"][p])
    for effect in effects:
        active.add("effect:" + effect)
        active.update("interface:" + v for v in m["effects"][effect])
    return active

def governance_roots(scripts, root, git, policy):
    # Local installs omit the hosted classifier. Never assume a declaration
    # we cannot evaluate adds no paths.
    try:
        if not git("ls-tree", "-z", policy, "--", ".prdkit/memory/review-merge.json"):
            return ()
        sys.path.insert(0, scripts)
        from review_merge import governance, local_reader
        trust, governed, _ = governance(local_reader(root), policy)
        return trust + governed
    except (ImportError, ValueError, OSError, subprocess.SubprocessError) as exc:
        raise ValueError(f"uncertain governance coverage: {exc}") from exc

def compare(pins, ctx, scripts, folder, root, policy, base, head, since, delta, fallback, assessment, *lenses):
    pkg = Path(folder)
    sources, proposed, mandatory = {}, {}, set()
    for line in (pkg / "context-manifest.tsv").read_text().split("\n")[1:]:
        if not line:
            continue
        artifact, rev, path, _, _, _, kind, reason = line.split("\t")
        if kind not in ("policy", "policy-proposed"):
            if artifact != "-":
                mandatory.add(path)
            continue
        data = (pkg / artifact).read_bytes()
        if kind == "policy-proposed":
            proposed[path] = artifact
            continue
        if rev != policy or not data.endswith(b"\n") or b"\r" in data or b"\0" in data:
            sys.exit("Invalid mandatory policy: " + path)
        data.decode()
        if path in pins:
            verified(data, pins[path])
        if reason == "trusted default-branch policy":
            mandatory.add(path)
        sources[path] = dict(artifact=artifact, bytes=len(data))
    if not pins.keys() <= sources.keys():
        sys.exit("Missing mandatory policy in package")
    memory = "memory" if "memory/constitution.md" in sources.keys() - pins.keys() else ".prdkit/memory"
    key = memory + "/policies/review-reading.md"
    mandatory.add(key)
    report = dict(required="Read ALL policies. Shadow only; no approval.", base=base, head=head,
                  since=since or None, policy_at=policy, lenses=lenses, assessment=assessment.split(","),
                  sources=sources, proposed=proposed, full_bytes=sum(x["bytes"] for x in sources.values()))

    def git(*args):
        return subprocess.check_output(["git", "-C", root, *args])

    try:
        require(key in pins, "no trusted reading map")
        m = parse((pkg / sources[key]["artifact"]).read_bytes(), pins, key)
        require(git("merge-base", "--all", policy, head).strip() == base.encode(),
                "uncertain integration range")
        require(not since or delta != "full", "uncertain follow-up range")
        # Always include the full net change, plus reversals in a follow-up.
        changed = {p.decode() for p in (ctx / "changed-paths").read_bytes().split(b"\0") if p}
        if since:
            raw = git("diff", "--no-renames", "--ignore-submodules=none", "--name-only", "-z", since, head)
            changed.update(p.decode() for p in raw.split(b"\0") if p)
        protected = [".prdkit", ".product-kit", ".github", "AGENTS.md", "CLAUDE.md",
                     "specs/authority.md", "specs/records.md", *pins, *governance_roots(scripts, root, git, policy)]
        if memory == "memory":
            protected += ["memory", "workflows", "templates"]
        # Compare literal names, including a file replacing a governed directory.
        drift = git("diff", "--no-renames", "--name-only", "-z", "--ignore-submodules=none", policy, base)
        affected = changed | {p.decode() for p in drift.split(b"\0") if p}
        require(not proposed and not any(p == q or p.startswith(q + "/") or q.startswith(p + "/")
                                         for p in affected for q in protected), "policy changed")
        require(fallback == "False" and changed, "uncertain context coverage")
        active = triggers(m, report["assessment"], lenses, sorted(changed), since)
        report["triggers"] = sorted(active)
        for path, item in sources.items():
            rule = m["policies"].get(path, "always")
            if path in mandatory or rule == "always":
                item.update(preview="include", reason="always or independently required")
            elif hits := sorted(active.intersection(rule)):
                item.update(preview="include", reason=hits)
            else:
                item.update(preview="defer", reason={"no_match": rule})
    except (ValueError, RecursionError) as exc:
        report["fallback"] = str(exc) or "invalid map"
        for item in sources.values():
            item.update(preview="include", reason="full fallback")
    report["preview_bytes"] = sum(x["bytes"] for x in sources.values() if x["preview"] == "include")
    (pkg / "focus/policy.json").write_text(json.dumps(report, indent=2) + "\n")

mode, filename, *args = sys.argv[1:]
pinfile = Path(filename)
pins = dict(line.split() for line in pinfile.read_text().splitlines() if line)
if mode == "compare":
    compare(pins, pinfile.parent, *args)
else:
    key, file = args
    try:
        require(key in pins, "pin the reading map in the constitution")
        parse(verified(Path(file).read_bytes(), pins[key]), pins, key)
    except (ValueError, RecursionError) as exc:
        sys.exit(f"Invalid reading map: {exc}")
    print("Reading map covers the verified binding list. Read all policies.")
PY
