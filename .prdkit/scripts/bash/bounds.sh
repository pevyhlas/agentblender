#!/usr/bin/env bash
# bounds.sh — The constraints, non-goals and qualities a change must respect. Read-only.
#
# Usage: bounds.sh <change-id> | bounds.sh --all
#
# Scope starts from the change record's header (`**Parts**: P2 · **Journeys**: J-01`) in
# specs/changes/<change-id>.md, widened through the parts table: a named part adds the journeys
# its row cites, a named journey adds the parts whose rows cite it. In scope: every live
# non-goal; a live constraint whose Scope field names a part or journey in scope, makes an
# exception, says all or every of something unnamed, or names none; a live quality that cites one in scope, or cites none. A
# record naming no parts or journeys gets everything, as does --all. Items marked for a stage
# after the current one (`from: ga`; lifecycle.md, Now) are listed apart: built only on the
# owner's direction (spec.md, Lifecycle). Over-inclusion is the safe side: the agent marks each item in the
# record's Bounds section and the reviewer checks the diff against this list.
SCRIPT_DIR="$(CDPATH="" cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/common.sh"
source "$SCRIPT_DIR/spec-lib.sh"
# shellcheck disable=SC2016 # awk source; only the shared journey regex is expanded.
SPEC_BOUNDS_REFERENCES_AWK="$SPEC_PART_AWK"'
    BEGIN {
        scope_id_re = "(" part_candidate_re "|'"$SPEC_JOURNEY_RE"')"
    }
    # IDs in text, with word boundaries: a part counts only when the parts table defines it (so
    # P95 or HTTP2 never does), and a part behavior (P2.B-07) cites its part. A range
    # (`J-01 to J-05`, `P1–P3`) cites every ID in it.
    # Whether one character continues a word. index(), never a regex: macOS awk counts bytes, and
    # a regex over the lone byte of a multibyte character (the en dash in P1–P3) aborts it.
    function wordch(c) { return c != "" && index("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_", c) > 0 }
    function ids(text,   out, tok, pre, post, end, k, lo, hi, id, rng, pad) {
        out = " "
        while (match(text, scope_id_re)) {
            tok = substr(text, RSTART, RLENGTH)
            pre = RSTART > 1 ? substr(text, RSTART - 1, 1) : ""
            post = substr(text, RSTART + RLENGTH, 1)
            text = substr(text, RSTART + RLENGTH)
            if (wordch(pre) || wordch(post)) continue
            rng = ""
            if (match(text, ("^[[:space:]]*(to|through|-|–|—|[.][.])[[:space:]]*" scope_id_re))) {
                end = substr(text, RSTART, RLENGTH); match(end, scope_id_re "$"); end = substr(end, RSTART)
                if (!index(tok, ".") && !index(end, ".") && substr(end, 1, 1) == substr(tok, 1, 1)) {
                    lo = tok; sub(/^[^0-9]*/, "", lo); hi = end; sub(/^[^0-9]*/, "", hi)
                    pad = length(lo); if (lo + 0 > hi + 0) { k = lo; lo = hi; hi = k }
                    for (k = lo + 1; k < hi + 0 && k <= lo + 99; k++) {
                        id = (tok ~ /^J/) ? sprintf("J-%0" pad "d", k) : "P" k
                        if (id ~ /^J/ || (id in part)) rng = rng id " "
                    }
                }
            }
            if (tok ~ /^P/ && !(tok in part)) { out = out rng; continue }
            out = out tok " " rng
        }
        return out
    }'

bounds_journey_refs() { # checked part rows -> part ID and its referenced journeys
    awk -F '\037' "$SPEC_BOUNDS_REFERENCES_AWK"'
        {
            n = split(ids($2), tokens, " ")
            for (i = 1; i <= n; i++) if (tokens[i] ~ /^J-/) print $1 FS tokens[i]
        }' "$1"
}

bounds_for_root() { # root, scope, [allow empty], [state output], [scope file], [checked part rows], [checked scope IDs]
local root="$1" allow_empty="${3:-false}" state_file="${4:-}" scope_file="${5:-}" part_projection="${6:-}" checked_scope="${7:-}"; shift
usage='Usage: bounds.sh <change-id> | bounds.sh --all'
case "${1:-}" in
    -h|--help) echo "$usage"; exit 0 ;;
    '') echo "$usage" >&2; exit 2 ;;
esac
scope=""
if [ "$1" != "--all" ] && [ -z "$part_projection" ]; then
    record="${scope_file:-$root/specs/changes/$1.md}"
    [ -f "$record" ] || { echo "No change record at specs/changes/$1.md" >&2; exit 2; }
    # Keep the standalone reader's permissive header syntax.
    spec_change_metadata "$record" tags >/dev/null || return 1
    scope="$(set -o pipefail; awk "$SPEC_CHANGE_TAG_AWK"'
        { $0 = change_without_tags($0) }
        /^## /{exit} {
        s = $0; while (match(s, /\*\*(Parts|Journeys)\*\*:[^*]*/)) { print substr(s, RSTART, RLENGTH); s = substr(s, RSTART + RLENGTH) }
    }' "$record" | tr '\n' ' ')" || return 1
fi
spec_lifecycle_require "$root" || return
now="$SPEC_STAGE_NOW"

files=()
listed="$(verify_lines spec_files "$root")" || return 1
while IFS= read -r file; do [ -z "$file" ] || files+=("$file"); done <<< "$listed"
if [ "${#files[@]}" -eq 0 ]; then
    if [ "$allow_empty" = true ]; then
        if [ -n "$state_file" ]; then printf 'absent\n' > "$state_file" || return 1; fi
        printf 'No spec bounds apply at this revision.\n'
        return
    fi
    echo "No spec files under specs/" >&2
    exit 2
fi

(cd "$root" && SPEC_BOUNDS_PARTS="$part_projection" SPEC_BOUNDS_SCOPE="$checked_scope" \
    awk -v header="$scope" -v now="$now" -v what="${1/--all/every change}" \
    -v stage_order="$SPEC_STAGE_ORDER" -v stage_custom="$SPEC_STAGE_CUSTOM" "$SPEC_SKIP_AWK $SPEC_STAGE_AWK $SPEC_BOUNDS_REFERENCES_AWK"'
    BEGIN {
        projection = ENVIRON["SPEC_BOUNDS_PARTS"]
        if (projection != "") {
            while ((read_status = (getline line < projection)) > 0) {
                sep = index(line, "\037"); id = substr(line, 1, sep - 1)
                if (!sep || !spec_part_id(id) || id in part) { bad_projection = 1; exit 1 }
                part[id] = 1
            }
            if (read_status < 0) { bad_projection = 1; exit 1 }
            close(projection)
            # A checked ID can come from the other side of a root allocation edit.
            n = split(ENVIRON["SPEC_BOUNDS_SCOPE"], checked, " ")
            for (i = 1; i <= n; i++) if (spec_part_id(checked[i])) part[checked[i]] = 1
        }
    }
    # The Scope field runs to the next `Label:` field, inline or as a sub-bullet.
    function scope_field(body,   s) {
        if (!match(body, /Scope:/)) return ""
        s = substr(body, RSTART + 6)
        sub(/([.;][[:space:]]+|[[:space:]][-*+][[:space:]]+)[A-Z][A-Za-z ]*:.*/, "", s)
        return s
    }
    # A Scope binds everywhere when it makes an exception (`all parts but P3`) or uses all, every
    # or any without an ID right after it (`P4 and all journeys`, not `every P2 endpoint`).
    function everywhere(s,   t, w, n, i, j, part_token) {
        t = tolower(s)
        if (t ~ /(^|[^a-z])(except|excluding|other than|outside|but|apart from|besides)([^a-z]|$)/) return 1
        gsub(/\.+([[:space:]]|$)/, " ", t); gsub(/[^a-z0-9.-]+/, " ", t); n = split(t, w, " ")
        for (i = 1; i <= n; i++) {
            if (w[i] != "all" && w[i] != "every" && w[i] != "any") continue
            j = i + 1; if (w[j] == "of") j++; if (w[j] == "the") j++
            if ((w[j] == "it" || w[j] == "them") && i > 1 && (w[i-1] ~ /^j-[0-9][0-9]+$/ || (toupper(w[i-1]) in part))) continue
            part_token = toupper(w[j]); sub(/\.[BI]-[0-9]+$/, "", part_token)
            if (!(w[j] ~ /^j-[0-9][0-9]+$/ || (part_token in part))) return 1
        }
        return 0
    }
    function binds(k, body,   s, n, i, t, cited) {
        if (wide == " " || k == "N") return 1
        s = (k == "C") ? scope_field(body) : body
        if (k == "C" && everywhere(s)) return 1
        n = split(ids(s), t, " "); cited = 0
        for (i = 1; i <= n; i++) { cited = 1; if (index(wide, " " t[i] " ")) return 1 }
        return !cited
    }
    FNR == 1 { fence = 0; comment = 0; cur = 0; gap = 0 }
    { if (spec_skip($0)) next }
    projection == "" && (id = spec_part_row($0)) != "" { part[id] = 1; row[id] = $0 }
    # An item runs from its bullet to the next heading, table row, or bullet no deeper than its
    # own; after a blank line, a paragraph no deeper than its bullet ends it too.
    /^[[:space:]]*$/ { gap = 1; next }
    cur && gap && !/^[[:space:]]*[-*+][[:space:]]/ { match($0, /^[[:space:]]*/); if (RLENGTH <= indent[cur]) cur = 0 }
    { gap = 0 }
    /^(#|\|)/ { cur = 0 }
    cur && /^[[:space:]]*[-*+][[:space:]]/ { match($0, /^[[:space:]]*/); if (RLENGTH <= indent[cur]) cur = 0 }
    /^[[:space:]]*[-*+][[:space:]]+\*\*[CNQ]-[0-9][0-9]+[[:space:]*]/ {
        match($0, /^[[:space:]]*/); n_items++; cur = n_items; indent[cur] = RLENGTH
        line = $0; sub(/^[[:space:]]*[-*+][[:space:]]+\*\*/, "", line)
        iid[cur] = line; sub(/[[:space:]*].*/, "", iid[cur])
        ititle[cur] = line; sub(/^[^[:space:]*]+[[:space:]]*/, "", ititle[cur]); sub(/\*\*.*/, "", ititle[cur])
        rest = $0; sub(/^[^*]*\*\*[^*]*\*\*/, "", rest); istage[cur] = ""
        if (match(rest, /^[[:space:]]*\([^)]*\)/)) istage[cur] = stage_from(substr(rest, RSTART, RLENGTH))
        iretired[cur] = (tolower($0) ~ /retired:/); ibody[cur] = $0; ifile[cur] = FILENAME
        next
    }
    cur { ibody[cur] = ibody[cur] " " $0 }
    function standalone_scope(    n, t, named, h, tok, pre, post, p, i) {
        n = split(ids(header), t, " "); named = " "
        for (i = 1; i <= n; i++) if (!index(named, " " t[i] " ")) named = named t[i] " "
        h = header; unknown = ""
        while (match(h, part_candidate_re)) {
            tok = substr(h, RSTART, RLENGTH); pre = RSTART > 1 ? substr(h, RSTART - 1, 1) : ""
            post = substr(h, RSTART + RLENGTH, 1); h = substr(h, RSTART + RLENGTH)
            if (!wordch(pre) && !wordch(post) && !(tok in part) && !index(unknown " ", " " tok " ")) unknown = unknown " " tok
        }
        wide = named " "
        if (named != " ") for (p in part) {
            if (index(named " ", " " p " ")) {
                n = split(ids(row[p]), t, " ")
                for (i = 1; i <= n; i++) if (!index(wide, " " t[i] " ")) wide = wide t[i] " "
            } else {
                n = split(named, t, " ")
                for (i = 1; i <= n; i++) if (t[i] ~ /^J/ && index(ids(row[p]), " " t[i] " ") && !index(wide, " " p " ")) wide = wide p " "
            }
        }
        if (named == " ") wide = " "
    }
    END {
        if (bad_projection) exit 1
        if (projection == "") standalone_scope()
        else wide = ENVIRON["SPEC_BOUNDS_SCOPE"] == "" ? " " : " " ENVIRON["SPEC_BOUNDS_SCOPE"] " "
        nowrank = stage_rank(now)
        for (c = 1; c <= n_items; c++) {
            if (iretired[c]) continue
            k = substr(iid[c], 1, 1)
            if (!binds(k, ibody[c])) continue
            if (nowrank && stage_rank(istage[c]) > nowrank) later = later "- " iid[c] " " ititle[c] " (from: " istage[c] "; " ifile[c] ")\n"
            else out[k] = out[k] "- " iid[c] " " ititle[c] " (" ifile[c] ")\n"
        }
        label = wide; gsub(/^ +| +$/, "", label); gsub(/ +/, " ", label)
        printf "Bounds for %s (in scope: %s)\n", what, (label == "" ? "everything" : label)
        if (unknown != "") printf "Not in the parts table, so not in scope:%s\n", unknown
        if (now != "") printf "Stage now: %s\n", now
        printf "Constraints:\n%s", (out["C"] != "" ? out["C"] : "- none\n")
        printf "Non-goals:\n%s", (out["N"] != "" ? out["N"] : "- none\n")
        printf "Qualities:\n%s", (out["Q"] != "" ? out["Q"] : "- none\n")
        if (later != "") printf "Later stages (built only on owner direction; spec.md, Lifecycle):\n%s", later
    }
' "${files[@]}") || return 1
echo "Mark each in the record's Bounds: holds (how), or conflict (to the owner inbox; never resolved by the agent)." || return 1
if [ -n "$state_file" ]; then printf 'collected\n' > "$state_file"; fi
}

if [ "${BASH_SOURCE[0]}" = "$0" ] || { [ "${dev_command:-}" = bounds ] && kit_source_mode "$(get_repo_root)"; }; then
    set -euo pipefail
    root="$(get_repo_root)"
    require_consumer_root "$root" bounds.sh
    cross_repo_read_token="${PRDKIT_CROSS_REPO_READ_TOKEN:-}"
    unset PRDKIT_CROSS_REPO_READ_TOKEN
    # The CLI scopes live changes. Review packaging calls bounds_for_root directly and
    # can intentionally use a historical record to reconstruct its bounds.
    if is_change_id "${1:-}"; then
        archive_index="$(spec_archive_log_index "$root")" || exit "$?"
        if spec_archive_log_covers "$archive_index" "$1"; then
            printf '%s is closed: its number is condensed in .prdkit/history/archive.md\n' "$1" >&2
            exit 2
        fi
    fi
    source "$SCRIPT_DIR/manifest-host-lib.sh"
    topology="$(install_manifest_spec_root "$root/.prdkit/.manifest")" || exit 2
    if [ -z "$topology" ] || [ "$#" -eq 0 ] || [[ "$1" == -* && "$1" != --all ]]; then
        bounds_for_root "$root" "${1:-}"
        exit $?
    fi
    if ! { command -v python3 >/dev/null && [ -f "$SCRIPT_DIR/spec_topology.py" ] &&
        [ -f "$SCRIPT_DIR/multi_repo_github.py" ] &&
        python3 -I -B -X utf8 -c 'import sys; sys.exit(sys.version_info < (3, 11))' 2>/dev/null; }; then
        echo 'Spec topology requires an upgraded Product-Kit and Python 3.11 or newer.' >&2
        exit 1
    fi
    topology_work="$(mktemp -d)"
    trap 'rm -rf "$topology_work"' EXIT
    if [ "$topology" != self ] && [ -z "$cross_repo_read_token" ]; then
        echo 'Linked bounds unavailable: set PRDKIT_CROSS_REPO_READ_TOKEN to read the spec root.' >&2
        exit 1
    fi
    record=""
    if [ "$1" != --all ]; then
        is_change_id "$1" || { echo 'Expected a change ID or --all.' >&2; exit 2; }
        record="$root/specs/changes/$1.md"
        if [ "$topology" = self ] && [ ! -f "$record" ]; then
            echo "No change record at specs/changes/$1.md" >&2
            exit 2
        fi
    fi
    PRDKIT_CROSS_REPO_READ_TOKEN="$cross_repo_read_token" \
        python3 -I -B -X utf8 "$SCRIPT_DIR/spec_topology.py" bounds "$topology_work" "$root" "$topology" "$1" "$record"
    if ! grep -Fxq verified "$topology_work/topology-status"; then
        label=Linked; [ "$topology" != self ] || label=Root
        printf '%s bounds unavailable: %s\n' "$label" "$(cat "$topology_work/topology-summary")" >&2
        exit 1
    fi
    if [ "$topology" != self ]; then cat "$topology_work/topology-summary"; fi
    cat "$topology_work/topology-bounds"
fi
