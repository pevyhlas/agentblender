#!/usr/bin/env bash
# Invariants:
# Rank navigation only. Keep both revisions, required sources and the full patch.
# Write only in the builder's new round. Events go to stdout, outside sealed evidence.
# Threat model:
# Repository text and earlier reports are data. Trust the builder's staged objects
# and private scratch, never the candidate checkout or a report as proof of approval.

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    exec python3 -IB -X utf8 - "$@" <<'PY'
import datetime, json, re, sys
from pathlib import Path

if sys.version_info < (3, 11):
    sys.exit("Review focus requires Python 3.11 or newer.")
if len(sys.argv) not in (4, 5):
    sys.exit("Usage: review-focus.sh PACKAGE LENS {start|written|posted|request 'path#section'|expand POLICY}")
folder, lens, phase, *section = sys.argv[1:]
if (phase not in ("start", "written", "posted", "request", "expand") or
        (phase in ("request", "expand")) != bool(section) or
        (phase == "request" and not re.fullmatch(r"[^#\r\n]+#[^\r\n]+", section[0]))):
    sys.exit("Expected start, written, posted, request 'path#section' or expand POLICY")
pkg = Path(folder)
meta = json.loads((pkg / "focus/round.json").read_bytes())
if lens not in meta.pop("lenses") or not (pkg / "completed.tsv").is_file():
    sys.exit("Expected a packaged lens in a completed round")
if phase == "expand":
    shadow = json.loads((pkg / "focus/policy.json").read_bytes())
    item = shadow["sources"].get(section[0])
    if not item or item["preview"] != "defer":
        sys.exit("Expected a deferred policy path")
    meta.update(bytes=item["bytes"], policy_at=shadow["policy_at"])
print(json.dumps(dict(meta, lens=lens, phase=phase, section=section[0] if section else None,
                      at=datetime.datetime.now(datetime.timezone.utc).isoformat())))
PY
fi

# shellcheck disable=SC2154 # Bound by build-review-package.sh.
review_focus_build() {
    local delta=full
    if [ -n "$SINCE" ] && [ -n "${delta_from:-}" ] &&
        git -C "$REPO_ROOT" merge-base --is-ancestor "$SINCE" "$HEAD_SHA"; then
        if git -C "$REPO_ROOT" merge-base --is-ancestor "$SINCE" "$BASE_SHA"; then :
        elif [ "$?" -eq 1 ]; then delta="$delta_from"; fi
    fi
    SPEC_SKIP_AWK="$SPEC_SKIP_AWK" CONTEXT_SPANS_AWK="$CONTEXT_SPANS_AWK" \
        python3 -IB -X utf8 - "$PACKAGE_DIR" "$PACKAGE_SCRATCH" "$SCRIPT_DIR" \
        "$REPO_ROOT" "$CHANGE_ID" "$BASE_SHA" "$HEAD_SHA" "$SINCE" "$delta" "$obligation_status" \
        "$POLICY_SHADOW" "$POLICY_AT" "$@" <<'PY'
import datetime, functools, json, os, re, subprocess, sys
from pathlib import Path

if sys.version_info < (3, 11):
    sys.exit("Review focus requires Python 3.11 or newer.")
folder, scratch, scripts, root, change, base, head, since, delta, status, effects, policy, *names = sys.argv[1:]
pkg, tmp = Path(folder), Path(scratch)
ctx, out = tmp / "context", pkg / "focus"
out.mkdir()
lenses = sorted(set(names))
CAP = 8192
if not all(re.fullmatch(r"[a-z0-9][a-z0-9_.-]{0,63}", name) for name in lenses):
    sys.exit("Invalid lens name")

def rows(path):
    return [s.split("\t") for s in path.read_text().split("\n") if s]

def write(name, text):
    (out / name).write_bytes(text.encode())

def size(text):
    return len(text.encode())

def git(*args):
    return subprocess.check_output(["git", "-C", root, *args])

# A --since comparison can narrow the first read, never transfer approval.
old_base = git("merge-base", "--all", base, since).decode().strip() if delta != "full" else ""
prior = {}
for file, length, _, _ in rows(pkg / "manifest.tsv")[1:]:
    if not since or not file.startswith("evidence/") or int(length) > 1024 * 1024:
        continue
    text = (pkg / file).read_bytes()
    stamp = re.match(rb"# Review report\n\nReviewer: [^\n]+\nBase: ([0-9a-f]{40})\nHead: ([0-9a-f]{40})\n"
                     rb"Since: [^\n]+\nScope: [^\n]+\nModel: [^\n]+\n\nLens: ([a-z0-9_.-]+)\n", text)
    verdict = re.search(rb"\nVerdict: (PASS|FAIL)\nCounts: \d+ critical, \d+ high, \d+ medium, \d+ low\n\Z", text)
    if stamp and stamp[1].decode() == old_base and stamp[2].decode() == since and stamp[3].decode() in lenses:
        # Check structure only. Trusted policy, applicability and identity are coordinator checks.
        lint = subprocess.run(["bash", Path(scripts) / "review-report.sh", "lint", "--strict",
                               "--rigor", "light", pkg / file], capture_output=True)
        prior.setdefault(stamp[3].decode(), []).append(
            (file, verdict[1].decode()) if verdict and not lint.returncode else None)

# Only general overviews and whole-part discovery are demoted. Explicit citations,
# bounds, policy, child, parent and historical obligations stay required even when
# they point at the same artifact as an overview.
required, records, sources = {}, [], {}
for file, rev, path, blob, first, last, kind, reason in rows(pkg / "context-manifest.tsv")[1:]:
    if file == "-":
        continue
    broad = kind.startswith("reference-") and reason.startswith(("Canon (", "Part and cross-interface obligations ("))
    if broad or kind == "changed-spec":
        sources[rev, path] = (pkg / file).read_bytes()
    if (broad and kind == "reference-shared") or kind in ("bound-context", "changed-spec", "explicit-snapshot"):
        continue
    required.setdefault(file, f"{kind} {path}:{first}-{last}")
    if kind.startswith("child-"):
        records.append((pkg / file).read_text(errors="replace"))

gaps = (pkg / "context-gaps.txt").read_text(errors="replace")
fallback = (status not in ("0", "2") or not records or
            any(not line.startswith(("verification ", "worktree ")) for line in gaps.splitlines()))
core = (f"# {change} · {base}..{head}\n\n"
        "Open focus/lens-NAME.md for your assignment. Read diff.patch in full unless "
        "authorized to confirm. Check verified facts if supplied, context-gaps.txt, "
        "bounds*.txt with their input bindings and all required sources below. Paths are package-relative. "
        "Use context-manifest.tsv for provenance. BASE binds; proposals and historical "
        "scope cannot override it. Expand for interfaces, missing proof or uncertainty. "
        "Missing required context leaves review pending.\n\n")
if effects:
    core += ("Shadow only: focus/policy.json. Read ALL policies including deferred files. "
             "Report missed obligations and expand on uncertainty.\n\n")
# Keep the scope inline and consolidate small mandatory spans into one read.
# A large source (often the constitution) is a direct read, never a clipped rule.
links, inline, shared = "", "", ""
for file, label in required.items():
    item = f"{file} · {label}"
    data = (pkg / file).read_bytes()
    if re.search(rb"[\x00-\x08\x0b-\x1f\x7f]|\xc2[\x80-\x9f]", data):
        fallback = True
        break
    if len(data) <= CAP:
        try:
            excerpt = f"\n### {item}\n\n" + data.decode() + "\n"
        except UnicodeError:
            fallback = True
            break
        if "specs/changes/" in label and size(inline + excerpt) <= CAP // 2:
            inline += excerpt
            continue
        if not label.startswith("policy") and size(shared + excerpt) <= CAP:
            shared += excerpt
            continue
    links += f"- {item}\n"
if shared:
    links += "- focus/required.md · collected mandatory excerpts\n"
if size(core + links + inline) > CAP:
    fallback = True
if fallback:
    core += "**Full review required:** use index.md and its context instructions; resolve all gaps.\n"
else:
    core += links + inline
    if shared:
        write("required.md", shared)
write("core.md", core)

def paths(raw):
    return [p.decode(errors="backslashreplace") for p in raw.split(b"\0") if p]

def touches(start, path):
    diff = git("diff", "--no-ext-diff", "--no-textconv", "--no-color", "--no-renames",
               "--unified=0", start, head, "--", ":(literal)" + path)
    for a, b, c, d in re.findall(rb"^@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@", diff, re.M):
        for rev, line, count in ((start, a, b), (head, c, d)):
            if count != b"0":
                yield rev, int(line), int(line) + int(count or b"1") - 1

def awk(data, program, *args):
    return subprocess.check_output(["awk", *args, os.environ["SPEC_SKIP_AWK"] + program],
                                   input=data, env=dict(os.environ, LC_ALL="C"))

@functools.cache
def parse(data):
    # Exclude literal examples from ownership and citation discovery as well as headings.
    live = awk(data, '\n!spec_skip($0) {print NR, $0}')
    headings, visible = [], []
    for row in live.split(b"\n"):
        n, _, line = row.partition(b" ")
        if re.match(rb"^#+[ \t]+", line):
            headings.append(int(n))
        visible.append(line.decode())
    lines = data.split(b"\n")
    if not lines[-1]:
        lines.pop()
    edges = sorted({1, *headings, len(lines) + 1})
    return "\n".join(visible), [(a, end-1, b"\n".join(lines[a-1:end-1]).decode())
                                for a, end in zip(edges, edges[1:])]

def code_paths(text):
    for row in re.findall(r"\*\*Code\*\*:[ \t]*([^\n]+)", text):
        for token in re.findall(r"`([^`]+)`", row) or row.split(","):
            yield token.strip().removesuffix("**").rstrip("/")

inventories = {}
for rev, material, items in ((base, ctx / "base", ctx / "base-items"), (head, ctx / "material", ctx / "items")):
    if not items.exists():
        items = ctx / "items"
    ids = {}
    for row in items.read_text(errors="replace").split("\n"):
        fields = row.split("\x1f")
        if len(fields) == 7:
            ids.setdefault(fields[0], []).append(fields[-1])
    inventories[rev] = material, ids

@functools.cache
def citation(rev, key):
    material, ids = inventories[rev]
    location, = ids.get(key, [])
    path, _, line = location.rpartition(":")
    if not path.startswith("specs/") or ".." in Path(path).parts or not line.isdigit():
        raise ValueError
    data = (material / path).read_bytes()
    # A decision may own subheadings. Use the same whole ID span as mandatory citations.
    spans = awk(data, os.environ["CONTEXT_SPANS_AWK"], "-v", "at=" + line)
    a, b = map(int, spans.splitlines()[-1].split())
    return (rev, path, a, b), b"\n".join(data.split(b"\n")[a-1:b]).decode()

@functools.cache
def scope(start):
    # Index once per distinct reading range. A prior for one lens cannot narrow another.
    initial = start == base
    changed = paths((ctx / "changed-paths").read_bytes() if initial else
                    git("diff", "--no-renames", "--ignore-submodules=none", "--name-only", "-z", start, head))
    selected = set(re.findall(r"\bP\d+(?:\.\d+)*\b", "\n".join(records))) if initial else set()
    documents = sources.copy()
    if not initial:
        # A reverted spec may be absent from both BASE and HEAD captures. Read the
        # actual comparison objects, including the automatic merge tree for resolutions.
        for rev in (start, head):
            for entry in git("ls-tree", "-rz", rev, "--", "specs").split(b"\0"):
                if not entry:
                    continue
                meta, _, raw = entry.partition(b"\t")
                path = raw.decode(errors="backslashreplace")
                if path in changed and meta.startswith(b"100") and path.endswith(".md"):
                    documents[rev, path] = git("cat-file", "blob", meta.split()[2])
    docs, mappings, missing, changes = {}, {}, set(), {}
    for (rev, path), data in documents.items():
        part = re.match(r"specs/parts/p(\d+(?:\.\d+)*)\b", path)
        if not part and path not in changed:
            continue
        try:
            text, spans = parse(data)
        except UnicodeError:
            missing.add(path)
            continue
        key = "P" + part[1] if part else None
        docs[rev, path] = key, text, spans
        if part:
            if path in changed:
                selected.add(key)
            for prefix in code_paths(text):
                for p in changed:
                    if prefix and (p == prefix or p.startswith(prefix + "/")):
                        mappings.setdefault(p, set()).add(key)
                        selected.add(key)
        if path in changed and path not in changes:
            changes[path] = list(touches(start, path))

    citations, owners, candidates = set(), set(), {}
    for (rev, path), (key, text, spans) in docs.items():
        if key in selected:
            owners.add(path)
            citations.update(re.findall(r"\b[DC]-\d+\b", text))
        for a, b, body in spans:
            touched = any(side == rev and lo <= b and hi >= a for side, lo, hi in changes.get(path, []))
            if key in selected or touched:
                candidates[rev, path, a, b] = ("edited" if touched else "owner", body)
    for key in sorted(citations):
        for rev in inventories:
            try:
                span, body = citation(rev, key)
                candidates.setdefault(span, (key, body))
            except (FileNotFoundError, ValueError, subprocess.CalledProcessError):
                missing.add(f"{rev[:8]}:{key}")

    unmapped = [p for p in changed if p not in mappings and not p.startswith("specs/")]
    ambiguous = [p for p, keys in mappings.items() if len(keys) > 1]
    index = ["revision\tpath\tfirst\tlast\treason\tsection"]
    unique = {}
    for (rev, path, a, b), (why, body) in candidates.items():
        signature = path, a, b, body
        if signature not in unique or why == "edited":
            unique[signature] = rev, why
    for (path, a, b, body), (rev, why) in unique.items():
        title = body.partition("\n")[0].replace("\t", " ") if body.startswith("#") else ""
        index.append(f"{rev}\t{path}\t{a}\t{b}\t{why}\t{title}")
    for reason, items in (("unmapped", unmapped), ("ambiguous", ambiguous), ("unresolved", sorted(missing))):
        index.extend(f"-\t{ascii(p)[1:-1]}\t-\t-\t{reason}\t-" for p in items)
    name = "sections.tsv" if initial else "delta-sections.tsv"
    write(name, "\n".join(index) + "\n")
    summary = f"{len(unmapped)} unmapped paths, {len(ambiguous)} ambiguous, {len(missing)} unresolved sources."
    return name, changed, owners, unique, summary, bool(ambiguous or missing)

keywords = {"security": r"auth|storage|secur|privac|trust|access|encrypt|secret|permission",
            "test": r"test|verification|acceptance|check|failure",
            "architecture": r"interface|component|dependenc|invariant|decision",
            "design": r"design|journey|experience|decision|interface"}
for lens in lenses:
    reports = prior.get(lens, [])
    title = f"# {lens} · {head}\n\n"
    confirm = len(reports) == 1 and reports[0] is not None and not fallback
    index, changed, owners, unique, coverage, _ = scope(delta if confirm else base)
    if len(reports) == 1 and reports[0]:
        file, verdict = reports[0]
        title += f"Prior {old_base}..{since}: {verdict} ({file}); verify provenance and resolve every finding. No approval carry.\n"
    if confirm:
        title += ("Start at delta.patch including resolutions. Check index.md → Package bindings. "
                  "Only confirm with verified prior coverage and permission; otherwise read diff.patch in full. "
                  "Section hints cover the delta only; use the full sources for wider review.\n")
    else:
        title += "Full review: diff.patch. No verified shortcut; check all earlier findings.\n"
    title += ("Read focus/core.md. Request extra path#section by revision. "
              f"Use focus/{index} for omitted spans and gaps.\n")
    entries = []
    for path in sorted(owners):
        entries.append((1, "Owner: " + path))
    for path in changed:
        if lens == "test" and re.search(r"test|spec[./]|fixture", path, re.I):
            entries.append((0, "Test change: " + path))
    for (path, a, b, body), (rev, why) in unique.items():
        relevant = lens in keywords and re.search(keywords[lens], path + "\n" + body, re.I)
        if why == "edited" and relevant:
            rank = 0
        elif relevant:
            rank = 1
        elif why == "edited":
            rank = 2
        else:
            rank = 3 if why.startswith(("D-", "C-")) else 4
        if lens in ("test", "security") and rank == 4 and a != 1:
            continue
        entries.append((rank, f"{why} · {rev}:{path}:{a}-{b}\n{body}"))
    text = ""
    shown = 0
    for _, entry in sorted(entries):
        if size(title) + size(text) + size(entry) + 200 <= CAP:
            text += "\n" + entry + "\n"
            shown += 1
    summary = f"Showing {shown}/{len(entries)} ranked entries; {coverage} Check missing coverage before judging.\n"
    view = title + summary + text
    if size(view) > CAP:
        sys.exit("Focused view over budget")
    write(f"lens-{lens}.md", view)
if effects:
    # A prior report affects navigation only. Inspect both ranges regardless of stamps.
    uncertain = fallback | scope(base)[-1]
    if delta != "full":
        uncertain |= scope(delta)[-1]
    subprocess.run(["bash", Path(scripts) / "review-reading.sh", "compare", ctx / "trusted-pins", scripts,
                    pkg, root, policy, base, head, since, delta, str(uncertain), effects, *lenses], check=True)
write("round.json", json.dumps(dict(change=change, base=base, head=head, since=since or None,
      round=pkg.name, lenses=lenses, built=datetime.datetime.now(datetime.timezone.utc).isoformat())) + "\n")
PY
}
