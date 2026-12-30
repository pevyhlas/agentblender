#!/usr/bin/env bash
# spec-lib.sh — read-only parsers for the 1.0 spec layout, shared by status.sh, doctor.sh,
# bounds.sh, check-review.sh, close-change.sh, new-change.sh and init.sh. Every function prints
# rows separated by the unit separator (\037, SPEC_SEP) — a tab would let `read` collapse empty
# fields — and never writes. Bash 3.2 and POSIX awk only.
# shellcheck disable=SC2034 # used by the scripts that source this library
SPEC_SEP="$(printf '\037')"
# Only new-change.sh sets this, for one reader call; never inherit it (see _spec_unparsed).
SPEC_NUMBERING_TOLERANT=""
if ! declare -F verify_lf_file >/dev/null; then
    source "$(CDPATH="" cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/common.sh"
fi

# Text carried in row fields must never introduce a field or record boundary.
spec_field() { printf '%s' "$1" | tr '\037\t\r\n' '    '; }

# Use optional groups rather than ERE intervals (legacy awk). Scan whole candidate IDs so
# diagnostics can name an over-depth ID without a reader mistaking it for a shorter part.
# SPEC_PART_RE is written out, one optional step per level below the root: keep it in step
# with SPEC_PART_MAX_DEPTH. A self-referencing assignment would stall the script-safety scan.
SPEC_PART_MAX_DEPTH=3
SPEC_PART_ROOT_RE='P[0-9]+'
SPEC_PART_STEP_RE='([.][0-9]+)'
SPEC_PART_RE='P[0-9]+([.][0-9]+)?([.][0-9]+)?'
SPEC_JOURNEY_RE='J-[0-9][0-9]+'

SPEC_PART_AWK='
    BEGIN {
        part_id_re = "'"$SPEC_PART_RE"'"
        part_candidate_re = "'"$SPEC_PART_ROOT_RE$SPEC_PART_STEP_RE"'*"
        part_depth_limit = '"$SPEC_PART_MAX_DEPTH"'
        item_prefix_re = "(" part_id_re "[.][BI]|[JRQCDN])"
    }
    function spec_part_id(s) { return s ~ ("^" part_id_re "$") }
    function spec_part_candidate(s) { return s ~ ("^" part_candidate_re "$") }
    function spec_part_depth_error(id) { return "Part nesting exceeds " part_depth_limit " levels for " id }
    function spec_part_header(s) { return s ~ /^\|[[:space:]]*[Pp]art[[:space:]]*\|/ }
    function spec_part_cells(s, cells) { return split(s, cells, "|") }
    function spec_part_row_candidate(s) {
        if (!sub(/^\|[[:space:]]*/, "", s) || !match(s, /^[^[:space:]|]+[[:space:]]/)) return ""
        s = substr(s, 1, RLENGTH - 1)
        return spec_part_candidate(s) ? s : ""
    }
    # A part row continues a table whose first line is a Part header (spec_skip tracks tables).
    function spec_part_table() { return spec_table_row && spec_part_header(spec_table) }
    function spec_part_row(s,   id) {
        if (!spec_part_table()) return ""
        id = spec_part_row_candidate(s)
        return spec_part_id(id) ? id : ""
    }
    function spec_retired_part(s,   id) {
        if (!sub(/^[[:space:]]*[-*][[:space:]]+(\*\*)?/, "", s) ||
            !match(s, /^[^[:space:]|]+[[:space:]]/) || s !~ /^[^|]*retired:/) return ""
        id = substr(s, 1, RLENGTH - 1)
        return spec_part_id(id) ? id : ""
    }'

# IDs: J-, R-, Q-, C-, N- (product), D- (decisions), <part>.B- and <part>.I-, two or more digits.
# A neighbouring character is tested with index(), never a regex: macOS awk counts bytes, and a
# regex over the lone byte of a multibyte character (an em dash after an ID) aborts it in a UTF-8
# locale. tests/test_script_safety.sh guards this for every script.
SPEC_ID_AWK="$SPEC_PART_AWK "'function spec_ids(s, where,   pre, post, tok, w) {
    w = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_"
    while (match(s, item_prefix_re "-[0-9][0-9]+")) {
        pre = RSTART > 1 ? substr(s, RSTART - 1, 1) : ""
        tok = substr(s, RSTART, RLENGTH)
        post = substr(s, RSTART + RLENGTH, 1)
        if (!(pre != "" && index(w ".", pre)) && !(post != "" && index(w, post))) print tok "\037" where
        s = substr(s, RSTART + RLENGTH)
    }
}'

# Legacy definition prefix used by spec_items.
SPEC_BULLET_ID_AWK='function spec_bullet_id(s) {
    if (!sub(/^[[:space:]]*[-*][[:space:]]+\*\*/, "", s) ||
        s !~ ("^" item_prefix_re "-[0-9]")) return ""
    sub(/[[:space:]*].*/, "", s)
    return s
}'

SPEC_HEADING_AWK='function spec_heading(line,   depth) {
    if (!match(line, /^#+/) || RLENGTH > 6) return 0
    depth = RLENGTH; heading_title = substr(line, RLENGTH + 1)
    if (heading_title !~ /^([ \t]|$)/) return 0
    sub(/[ \t]+#+[ \t]*$/, "", heading_title)
    gsub(/^[ \t]+|[ \t]+$/, "", heading_title)
    return depth
}'

# Parse a record row without consulting authority files. Return a diagnostic or fill row.
SPEC_RECORD_ROW_AWK='
    function spec_record_date(s) { return s ~ /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]$/ }
    function spec_record_row(line, row,   n, f, type, name, kv, need, date, until, who, i, k, stray, m, req, missing, reason) {
        if (line !~ /^(HOLD|WAIVER|ATTEST|DEPLOY)([[:space:]]|$)/) return "not a HOLD, WAIVER, ATTEST or DEPLOY record"
        if (match(line, /[[:space:]]—([[:space:]]|$)/)) {
            reason = substr(line, RSTART + RLENGTH); line = substr(line, 1, RSTART - 1)
            sub(/^[[:space:]]+/, "", reason)
        }
        gsub(/\t/, " ", reason)
        n = split(line, f, /[[:space:]]+/)
        type = f[1]; name = f[2]
        if (name !~ /^[A-Za-z0-9][A-Za-z0-9._-]*$/) return type " needs an id or app name first"
        # A word without "=" continues the preceding value, except when it is a date.
        for (i = 3; i <= n; i++)
            if (index(f[i], "=")) { k = substr(f[i], 1, index(f[i], "=") - 1); kv[k] = substr(f[i], index(f[i], "=") + 1) }
            else if (f[i] != "" && k != "") { if (!spec_record_date(kv[k])) kv[k] = kv[k] " " f[i] }
            else if (f[i] != "" && stray == "") stray = f[i]
        if ((type == "HOLD" || type == "WAIVER") && ("ref" in kv))
            return type " " name ": put ref= after the reason separator ( — )"
        if (type == "HOLD") { need = "owner scope since until"; date = kv["since"]; until = kv["until"]; who = kv["owner"] }
        else if (type == "WAIVER") { need = "owner check scope expires"; until = kv["expires"]; who = kv["owner"] }
        else if (type == "ATTEST") { need = "by what env version date"; date = kv["date"]; who = kv["by"] }
        else { need = "env rev date by"; date = kv["date"]; who = kv["by"] }
        if (stray != "") return type " " name ": \"" stray "\" comes before any key=value"
        m = split(need, req, " ")
        for (i = 1; i <= m; i++) if (kv[req[i]] == "") missing = missing " " req[i] "="
        if (missing != "") return type " " name " is missing" missing
        if (date != "" && !spec_record_date(date)) return type " " name " date must be YYYY-MM-DD"
        if (type == "WAIVER" && !spec_record_date(until)) return "WAIVER " name " expires= must be YYYY-MM-DD"
        row["type"] = type; row["name"] = name; row["owner"] = who
        row["scope"] = kv["scope"]; row["env"] = kv["env"]; row["date"] = date; row["until"] = until
        row["rev"] = (type == "ATTEST") ? kv["version"] : kv["rev"]
        row["check"] = (type == "ATTEST") ? kv["what"] : kv["check"]; row["reason"] = reason
        return ""
    }'

source "$(CDPATH="" cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/spec-navigation-lib.sh"

# Metadata readers ignore both kinds of Markdown fences, including shorter inner fences.
# shellcheck disable=SC2016 # awk expressions are literal
SPEC_METADATA_SKIP_AWK='function metadata_skip(line, context,    marker, ending) {
    marker = line; sub(/^ ? ? ?/, "", marker)
    if (context == "decision") sub(/^[ \t]*/, "", marker)
    if (metadata_code[context] != "") {
        ending = marker; sub(/[[:space:]]+$/, "", ending)
        if (index(ending, metadata_code[context]) == 1 && (ending ~ /^`+$/ || ending ~ /^~+$/))
            metadata_code[context] = ""
        return 1
    }
    if (metadata_comment[context] || line ~ /^[[:space:]]*<!--/) {
        metadata_comment[context] = !index(line, "-->")
        if (context == "decision") {
            # A closing delimiter followed by another opener still hides the next line.
            ending = line
            while (match(ending, /<!--|-->/)) {
                metadata_comment[context] = (substr(ending, RSTART, RLENGTH) == "<!--")
                ending = substr(ending, RSTART + RLENGTH)
            }
        }
        return 1
    }
    if (match(marker, /^```+|^~~~+/)) { metadata_code[context] = substr(marker, 1, RLENGTH); return 1 }
    return 0
}
function metadata_visible(line,    rest, pos, token, ending, size, visible) {
    if (metadata_skip(line, "decision")) {
        if (metadata_code["decision"] || line ~ /^[ \t]*(```|~~~|<!--)/) metadata_paragraph = 0
        return ""
    }
    if (!metadata_paragraph && line ~ /^(    |(   |  | )?\t)/) return ""
    rest = line
    # Keep code spans and escaped openers literal while stripping inline comments.
    while (match(rest, /\\[\\`<]|`+|<!--/)) {
        pos = RSTART; size = RLENGTH; token = substr(rest, pos, size)
        if (token == "<!--") {
            visible = visible substr(rest, 1, pos - 1)
            rest = substr(rest, pos + size); ending = index(rest, "-->")
            if (!ending) { metadata_comment["decision"] = 1; return visible }
            rest = substr(rest, ending + 3)
            continue
        }
        ending = pos + size - 1
        if (substr(token, 1, 1) == "`") {
            line = substr(rest, ending + 1); pos = ending
            while (match(line, /`+/)) {
                pos += RSTART + RLENGTH - 1
                if (RLENGTH == size) { ending = pos; break }
                line = substr(line, RSTART + RLENGTH)
            }
        }
        visible = visible substr(rest, 1, ending)
        rest = substr(rest, ending + 1)
    }
    return visible rest
}'

# Read metadata only at the start of a field, never inside its prose. For readers of the
# other fields, remove only Tags and leave their delimiters intact.
SPEC_HEADER_AWK='function metadata_trim(s) { gsub(/^[[:space:]]+|[[:space:]]+$/, "", s); return s }
function metadata_header(s, project,   label, value, rest, field, kept, original, has_tags, indent, sep, nextsep, gap) {
    original = s
    match(s, /^ ? ? ?/); indent = substr(s, 1, RLENGTH); s = substr(s, RLENGTH + 1)
    while (match(s, /^\*\*[^*]+\*\*:/) ||
           (project && match(s, /^\*\*(Implements|Feature status)\*\*/))) {
        if (project && substr(s, RLENGTH, 1) != ":") {
            projected[substr(s, 3, RLENGTH - 4)]++
            break
        }
        field = substr(s, 1, RLENGTH); label = substr(s, 3, RLENGTH - 5); s = substr(s, RLENGTH + 1)
        value = s; rest = ""; nextsep = ""
        if (match(s, /[[:space:]]*·[[:space:]]*\*\*[^*]+\*\*:/) ||
            (project && match(s, /[[:space:]]*·[[:space:]]*\*\*(Implements|Feature status)\*\*/))) {
            value = substr(s, 1, RSTART - 1); rest = substr(s, RSTART)
            match(rest, /^[[:space:]]*·[[:space:]]*/)
            nextsep = substr(rest, 1, RLENGTH); rest = substr(rest, RLENGTH + 1)
        }
        if (project) {
            if (label ~ /^(Parts|Implements|Step|Feature status)$/) projected[label]++
            if (label == "Parts") projected_parts = metadata_trim(value)
            s = rest
            continue
        }
        header[label] = metadata_trim(value); fields[label]++; field_line[label] = NR
        if (label != "Tags") {
            # Only normalize newly joined boundaries: other readers split on a spaced dot.
            if (gap) sep = " · "
            kept = kept (kept != "" ? sep : indent) field value
            sep = nextsep; gap = 0
        } else {
            has_tags = 1; gap = 1
        }
        s = rest
    }
    if (has_tags) return kept
    return original
}'

# Additive input hook: no change to any line without a header Tags field.
SPEC_CHANGE_TAG_AWK="$SPEC_METADATA_SKIP_AWK $SPEC_HEADER_AWK"'function change_without_tags(line) {
    if (tag_section || metadata_skip(line)) return line
    if (line ~ /^##+[[:space:]]/) { tag_section = 1; return line }
    return metadata_header(line)
}'

# The header reader has counted complete fields outside examples and Tags.
# Never recover a parent by extracting a plausible ID from a malformed value.
# shellcheck disable=SC2016 # literal Markdown backticks in awk
SPEC_CHANGE_PARENT_AWK="$SPEC_CHANGE_TAG_AWK $CHANGE_ID_AWK"'
    function change_parent(   v, label) {
        if (fields["Parent"] != 1) return ""
        v = header["Parent"]
        if (v ~ /^`[^`]+`$/) v = substr(v, 2, length(v)-2)
        else if (v ~ /^\[[a-z0-9-]+\]\(/) {
            label = substr(v, 2, index(v, "]")-2)
            if (v != "[" label "](" label ".md)" && v != "[" label "](./" label ".md)") return ""
            v = label
        }
        return change_key(v) != "" ? v : ""
    }'

# What Markdown renders as an example is never content: fenced and indented code, and HTML
# comments. spec_skip returns 1 for a hidden line and strips a comment closed on its own line
# from a live $0; it also tracks tables for part rows. spec_open is the line that opened a fence
# or comment still open. workflows/spec.md states the supported Markdown subset.
# shellcheck disable=SC2016 # awk expressions are literal
SPEC_SKIP_AWK='function spec_hidden() { spec_para = spec_blank = 0; spec_table = ""; return 1 }
function spec_skip(line,    t, rest, visible, pos, size, token, ending) {
    if (FILENAME != spec_file || FNR < spec_fnr) {
        fence = comment = spec_code = spec_list = spec_para = spec_blank = 0; spec_table = ""; spec_file = FILENAME
    }
    spec_fnr = FNR; spec_table_row = 0
    if (fence) {
        t = line; sub(/^[ \t]+/, "", t)
        if (index(t, fence) == 1) {
            if (substr(fence, 1, 1) == "~") sub(/^~+/, "", t); else sub(/^`+/, "", t)
            if (t !~ /[^ \t]/) fence = ""
        }
        return spec_hidden()
    }
    if (!comment) {
        if (spec_code && (line !~ /[^ \t]/ || line ~ /^(    | ? ? ?\t)/)) return spec_hidden()
        spec_code = 0
        if (line !~ /[^ \t]/) { spec_para = 0; spec_blank = 1; spec_table = ""; return 0 }
        if (line ~ /^ ? ? ?([-+*]|[0-9]+[.)])([ \t]|$)/) spec_list = 1
        else if (line ~ /^[^ \t]/ && (spec_blank || line ~ /^(#+([ \t]|$)|```|~~~|<!--)/)) spec_list = 0
        if (!spec_list && !spec_para && line ~ /^(    | ? ? ?\t)/) { spec_code = 1; return spec_hidden() }
        t = line; sub(/^[ \t]+/, "", t)
        if (match(t, /^(```+|~~~+)/) && (substr(t, 1, 1) == "~" || !index(substr(t, RLENGTH + 1), "`"))) {
            fence = substr(t, 1, RLENGTH); spec_open = FNR; return spec_hidden()
        }
        if (index(t, "<!--") == 1) { comment = 1; spec_open = FNR; line = substr(t, 5) }
    }
    # A comment that starts a line hides each line through the first one with "-->".
    if (comment) {
        if (index(line, "-->")) comment = 0
        return spec_hidden()
    }
    rest = line
    # After prose, a comment hides text only up to a "-->" on the same line; an opener without
    # one, in a code span or escaped stays literal.
    while (index(rest, "<!--") && match(rest, /\\[\\`<]|`+|<!--/)) {
        pos = RSTART; size = RLENGTH; token = substr(rest, pos, size)
        if (token == "<!--") {
            visible = visible substr(rest, 1, pos - 1)
            rest = substr(rest, pos + size)
            if (!(ending = index(rest, "-->"))) { visible = visible "<!--"; continue }
            rest = substr(rest, ending + 3)
            continue
        }
        ending = pos + size - 1
        if (substr(token, 1, 1) == "`") {
            t = substr(rest, ending + 1); pos = ending
            while (match(t, /`+/)) {
                pos += RSTART + RLENGTH - 1
                if (RLENGTH == size) { ending = pos; break }
                t = substr(t, RSTART + RLENGTH)
            }
        }
        visible = visible substr(rest, 1, ending)
        rest = substr(rest, ending + 1)
    }
    visible = visible rest
    if (visible !~ /[^ \t]/) return spec_hidden()
    if (visible != $0) $0 = visible
    spec_blank = 0
    # A table runs while lines start with a pipe or, after its header, contain one. A Part header
    # starts its own table even directly under another (a legacy layout GFM would merge).
    if (visible ~ /^[ \t]*\|/ || (spec_table != "" && index(visible, "|"))) {
        spec_para = 0
        if (spec_table == "" || visible ~ /^\|[ \t]*[Pp]art[ \t]*\|/) spec_table = visible; else spec_table_row = 1
    }
    else { spec_table = ""; spec_para = (visible !~ /^ ? ? ?#+([ \t]|$)/) }
    return 0
}'

SPEC_CHANGE_TASK_AWK='function change_task(line) {
    return line ~ /^[[:space:]]*[-*+][[:blank:]]+\[[ xX]\][[:blank:]]+[^[:blank:]]/
}
function change_task_fields(line, scoped, result,    s, part, issue) {
    s = line
    sub(/^[[:space:]]*[-*+][[:blank:]]+\[/, "", s)
    result["checked"] = (substr(s, 1, 1) != " ")
    s = substr(s, 3); sub(/^[[:blank:]]+/, "", s)
    # Only an ID-like prefix is reserved. A task starting "(optional)" is ordinary prose.
    if (s ~ /^\(P([0-9]|[[:punct:][:space:]]|$)/ || s ~ /^\(p[0-9]/) {
        if (match(s, ("^[(]" part_id_re "[)][[:blank:]]+"))) {
            part = substr(s, 2); sub(/\).*/, "", part)
            s = substr(s, RLENGTH + 1)
            if (!(part in scoped)) issue = "outside"
        } else {
            part = substr(s, 2); sub(/[[:space:])].*/, "", part); gsub(/[[:cntrl:]]/, " ", part)
            issue = "malformed"
        }
    }
    result["part"] = part; result["issue"] = issue; result["body"] = s
}
function change_task_scope(parts, scoped,    n, i, ids) {
    n = split(parts, ids, /[[:space:],]+/)
    for (i = 1; i <= n; i++) scoped[ids[i]] = 1
}'

# shellcheck disable=SC2016 # the awk program uses $0
SPEC_DECISION_AWK='
function decision_field(label,    value, i) {
    if (mode == "decision" || mode == "decision-visible" || (mode == "link" && label == "Implements"))
        for (i = 0; i < projected[label]; i++) print "field\037" label "\037" NR "\037" decision_area
    if (label == "Step" && projected[label] && decision_area == "State" && $0 == "**Step**: specified") state_step = NR
    if (label != "Feature status" || !projected[label]) return
    status_count += projected[label]
    if (!status_line) status_line = NR
    if (status_issue) return
    value = $0; sub(/^\*\*Feature status\*\*: /, "", value)
    if (status_count > 1) { status_line = NR; status_issue = "Duplicate Feature status" }
    else if (value !~ /^(pending|in-progress|complete|dropped)$/) status_issue = "Malformed Feature status"
    else if (decision_area != "State") status_issue = "Feature status must be directly in ## State"
    else status_value = value
}
function decision_task(line, fields) {
    if (line !~ /^[-+*]/ || !change_task(line)) return "expected an open top-level task"
    change_task_fields(line, decision_scoped, fields)
    if (fields["checked"]) return "checked task"
    if (fields["issue"] != "") return fields["issue"] " task part"
    if (fields["body"] !~ /^T[0-9][0-9][0-9][ \t]+[^ \t]/) return "expected T### and an outcome"
    fields["key"] = substr(fields["body"], 1, 4)
    return ""
}
function decision_scan(line,    s, depth, details, key, issue, task, raw_task) {
    s = line; sub(/^(   |  | )/, "", s)
    depth = spec_heading(s)
    metadata_paragraph = !depth && line ~ /[^ \t]/
    details = (mode == "decision" || mode == "decision-visible")
    # The title is part of the header; the first section ends it.
    if (depth && (depth >= 2 || decision_title || decision_heading)) {
        if (!decision_heading && decision_parts == 1) change_task_scope(decision_parts_value, decision_scoped)
        decision_heading = 1
        if (depth <= 2) {
            if (mode == "readiness")
                print "section\037" (depth == 2 && heading_title ~ /^(Intent|Spec edits)$/ ? heading_title : "") "\037" NR
            decision_area = decision_section = ""
            if (depth == 2 && heading_title ~ /^(Bounds|Stays owner|Escalate if|Tasks|State)$/) {
                decision_area = decision_section = heading_title
                if (details) print "section\037" decision_area "\037" NR
            }
        } else decision_area = ""
    } else if (depth) decision_title = 1
    if (line ~ /^[ \t]*([-+*][ \t]+)?(\*\*)?Delivery paths(\*\*)?([ \t]*[:=]|[ \t]*$)/) {
        if (!bounds_line) bounds_line = NR
        if (details) print "bound\037Delivery paths\037" NR "\037" decision_area
    }
    if (details && decision_area ~ /^(Stays owner|Escalate if)$/ &&
        line ~ /^[-+*][ \t]+[^ \t]/ && line !~ /^[-+*][ \t]+\[[ xX]\]/)
        print "owner\037" decision_area "\037" NR
    delete projected["Parts"]; delete projected["Implements"]; delete projected["Step"]; delete projected["Feature status"]
    sub(/^[ \t]*([-+*][ \t]+|>[ \t]*)/, "", s)
    metadata_header(s, 1)
    if (!decision_heading && projected["Parts"]) {
        decision_parts += projected["Parts"]; decision_parts_value = projected_parts
    }
    if (!decision_heading) decision_area = "header"
    decision_field("Implements"); decision_field("Step"); decision_field("Feature status")
    if (!details || decision_section != "Tasks" || line !~ /[^ \t]/ ||
        (depth == 2 && heading_title == "Tasks")) return
    issue = decision_task(line, task)
    if (!issue) {
        key = task["key"]
        if ($0 != line && (decision_task($0, raw_task) || raw_task["key"] != key))
            issue = "task syntax must be visible in the source line"
    }
    print "decision-task\037" key "\037" NR "\037" issue
}
function decision_status(open,    line) {
    if (!status_count && !bounds_line) return
    line = status_line ? status_line : bounds_line
    if (!status_count) status_issue = "Missing Feature status for decision delivery"
    else if (!status_issue && (open == "-" || !state_step)) status_issue = "Feature status requires **Step**: specified in ## State"
    else if (!status_issue && ((status_value ~ /^(complete|dropped)$/) != (open == 0)))
        status_issue = "Feature status is inconsistent with the open task count"
    print "feature-status\037" (status_issue ? "unknown" : status_value) "\037" line "\037" status_issue
}'

# These literal rules see every raw line, including examples. They deliberately
# ignore Markdown structure and the legacy display Step.
SPEC_SPECIFIED_LINES_AWK='
function specified_line(line) {
    if (line ~ /^[[:space:]]*\*\*Step\*\*:/) specified_steps++
    if (line == "**Step**: specified") specified_literal = 1
    if (line ~ /^[[:space:]]*[-*+][[:blank:]]+\[ \][[:blank:]]+[^[:blank:]]/) specified_open++
}
function specified_tasks() {
    return (specified_steps == 1 && specified_literal) ? specified_open + 0 : "-"
}'

# A checked count, or "-" when the record does not opt in. With no file
# argument, the caller supplies an already checked committed blob on stdin.
# shellcheck disable=SC2120 # doctor and close-change pass a file
spec_specified_tasks() {
    local expected="" tasks
    if [ "$#" -gt 0 ]; then
        verify_lf_file "$1" || return 1
        expected="$(wc -l < "$1")" || return 1
    fi
    # shellcheck disable=SC2016 # awk fields
    tasks="$(verify_lines awk -v expected="$expected" "$SPEC_SPECIFIED_LINES_AWK"'
        { specified_line($0) }
        END { if (expected != "" && NR != expected) exit 1; print specified_tasks() }
    ' "$@")" || return 1
    [[ "$tasks" =~ ^(-|0|[1-9][0-9]*)$ ]] || return 1
    printf '%s\n' "$tasks"
}

# The default order; a canonical lifecycle header can replace it with **Stages**: A > B > C.
# Load once per consumer invocation, then pass stage_order and stage_custom to ranking awk.
SPEC_STAGE_DEFAULT='idea>demo>mvp>private preview>public preview>paid preview>ga>sunset>retired'
# shellcheck disable=SC2016 # awk code: its $ is awk's, never the shell's
SPEC_STAGE_AWK='function stage_trim(s) {
    gsub(/^[[:space:]]+|[[:space:]]+$/, "", s); gsub(/[[:space:]]+/, " ", s); return s
}
function stage_rank(s,   i, n, a) {
    if (!stage_loaded) {
        stage_loaded = 1
        n = split(stage_order, a, ">")
        for (i = 1; i <= n; i++) stage_ranks[tolower(stage_trim(a[i]))] = i
    }
    s = tolower(stage_trim(s))
    if (!stage_custom && s == "general availability") s = "ga"
    return (s in stage_ranks) ? stage_ranks[s] : 0
}
function stage_name(t) {
    if (stage_rank(t)) return t
    # Notes have an explicit delimiter; never accept a known prefix of an unknown name.
    if (match(tolower(t), /[[:space:]]+since[[:space:]]|[[:space:]]*\(|[[:space:]]*;/)) t = substr(t, 1, RSTART - 1)
    return stage_trim(t)
}
# The stage named by a `from: <stage>` marker in text (the parenthetical of an item heading or
# bullet, or a parts-table Maturity cell), lowercased; blank when there is none.
function stage_from(text,   t) {
    t = tolower(text)
    if (!match(t, /(^|[[:space:],;(])from:[[:space:]]*/)) return ""
    t = substr(t, RSTART + RLENGTH); sub(/[,;)|].*/, "", t); t = stage_trim(t)
    return t == "" ? "(empty)" : t
}'

spec_today() { printf '%s\n' "${PRDKIT_TODAY:-$(date +%Y-%m-%d)}"; }

spec_is_date() { [[ "$1" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]]; }

# Days from $1 to $2 (both YYYY-MM-DD), without relying on GNU or BSD date options.
spec_days_between() {
    awk -v a="$1" -v b="$2" '
        function days(s,   y, m, d, era, yoe, doy) {
            y = substr(s, 1, 4) + 0; m = substr(s, 6, 2) + 0; d = substr(s, 9, 2) + 0
            if (m <= 2) y--
            era = int(y / 400); yoe = y - era * 400
            doy = int((153 * (m > 2 ? m - 3 : m + 9) + 2) / 5) + d - 1
            return era * 146097 + yoe * 365 + int(yoe / 4) - int(yoe / 100) + doy
        }
        BEGIN { print days(b) - days(a) }'
}

# A retired spec directory is in use when it holds anything besides a .gitkeep. In a Git work tree
# only files Git does not ignore count: an ignored leftover never reaches main.
_spec_dir_used() {
    local entry listed
    [ -d "$1" ] || return 1
    if listed="$(git -C "$1" ls-files --cached --others --exclude-standard -- . 2>/dev/null)"; then
        while IFS= read -r entry; do
            case "$entry" in ''|.gitkeep|*/.gitkeep) ;; *) return 0 ;; esac
        done <<< "$listed"
        return 1
    fi
    for entry in "$1"/* "$1"/.[!.]*; do
        { [ -e "$entry" ] || [ -L "$entry" ]; } || continue
        [ "${entry##*/}" = .gitkeep ] || return 0
    done
    return 1
}

_spec_has_canon() { [ -f "$1/specs/product.md" ] || [ -f "$1/specs/architecture.md" ] || [ -f "$1/specs/SPEC.md" ]; }

_spec_history_move_required() {
    printf '%s\n' "Old history paths remain ($1). Move any that exist, then commit the move (see CHANGELOG):" \
        '  mkdir -p .prdkit/history' \
        '  git mv specs/log.md .prdkit/history/log.md' \
        '  git mv specs/log .prdkit/history/log' \
        '  git mv specs/archive.md .prdkit/history/archive.md' >&2
    return 1
}
spec_require_history_layout() { # root [--head] -> physical paths, index (including sparse entries), optionally HEAD
    local old
    old="$(spec_old_history_checkout "$@")" || return "$?"
    [ -z "$old" ] || _spec_history_move_required "$old"
}

spec_old_history_checkout() { # root [--head|--filesystem] -> diagnostic context when old paths exist
    local path old head
    for path in specs/log.md specs/log specs/archive.md; do
        if [ -e "$1/$path" ] || [ -L "$1/$path" ]; then
            printf '%s\n' "$1"; return
        fi
    done
    [ "${2:-}" != --filesystem ] || return 0
    if [ "$(git -C "$1" rev-parse --is-inside-work-tree 2>/dev/null)" = true ]; then
        old="$(verify_lines git -C "$1" ls-files -- ':(top)specs/log.md' ':(top)specs/log' ':(top)specs/archive.md')" ||
            { echo "Cannot check the Git index for old history paths at $1" >&2; return 1; }
        if [ -n "$old" ]; then printf '%s\n' "$1"; return; fi
        [ "${2:-}" = --head ] || return 0
        # A staged deletion does not establish that the history has moved.
        if head="$(_spec_archive_git -C "$1" rev-parse --verify --quiet HEAD)"; then
            old="$(spec_old_history_head "$1" "$head")" || return "$?"
            if [ -n "$old" ]; then printf 'HEAD of %s; restore any staged deletions before moving\n' "$1"; fi
        elif [ "$?" -ne 1 ]; then
            echo "Cannot identify HEAD for the history check at $1" >&2
            return 1
        fi
    fi
}
spec_old_history_head() ( # root, frozen HEAD -> old paths
    if [ "${SPEC_HISTORY_VIEW_ROOT:-}" != "$1" ]; then
        spec_open_history_view "$1" || return 1
        trap spec_close_history_view EXIT
    fi
    spec_old_history_at "$1" "$2"
)
spec_old_history_at() { # root, commit -> old paths
    if ! verify_lines _spec_history_git "$1" ls-tree --name-only "$2" -- specs/log.md specs/log specs/archive.md; then
        if [ "${SPEC_HISTORY_VIEW_ROOT:-}" = "$1" ] && [ -n "$SPEC_HISTORY_VIEW" ]; then
            echo "Legacy history layout unchecked at $2: the local object store could not supply the tree on this partial clone's older Git" >&2
            return 2
        fi
        echo "Cannot check $2 for old history paths" >&2
        return 1
    fi
}
spec_require_history_tips() { # root, frozen tips [diagnostic context]
    local rev old
    while IFS= read -r rev; do
        [ -n "$rev" ] || continue
        old="$(spec_old_history_at "$1" "$rev")" || return "$?"
        [ -z "$old" ] || { _spec_history_move_required "${3:-commit $rev; update stale branches and refs after moving}"; return 1; }
    done <<< "$2"
}

spec_require_layout() { # root
    local name
    for name in product-spec targets features archive; do
        if _spec_dir_used "$1/specs/$name"; then
            _spec_unparsed "Unsupported specs/$name/ layout: expected specs/SPEC.md or split specs/product.md and specs/architecture.md, specs/changes/<id>.md records and .prdkit/history/archive.md history." ||
                return 1
        fi
    done
    _spec_reject_feature_counter "$1/.prdkit/history/archive.md" .prdkit/history/archive.md
}

# For another checkout's numbering, a retired feature counter whose value parses is that
# checkout's allocation floor: a "legacy archive" row with no condensed log.
_spec_reject_feature_counter() { # file diagnostic-path
    local counter value
    counter="$(_spec_feature_counter "$1")" || return 1
    [ -n "$counter" ] || return 0
    value="${counter#* }"
    if [ -n "${SPEC_NUMBERING_TOLERANT:-}" ] && [ -n "$value" ]; then
        printf "[prdkit] Warning: read the retired feature counter at %s:%s in '%s' as allocation floor %03d\n" \
            "$2" "${counter%% *}" "$SPEC_NUMBERING_TOLERANT" "$value" >&2
        printf 'legacy archive 0%s-%s0%s%s%s%s\n' "$SPEC_SEP" "$SPEC_SEP" "$SPEC_SEP" "$value" "$SPEC_SEP" "${counter%% *}"
        return 0
    fi
    _spec_unparsed "Unsupported feature counter in $2:${counter%% *}: current archives reserve change numbers with **Log condensed through**: <number>."
}

# The first retired "Last 0.x feature" line: its line number, a space, then its value as a
# decimal number (none is 0), or nothing after the space when the value is not one to nine digits.
_spec_feature_counter() { # file
    local line nr=0 digits token key
    [ -f "$1" ] || return 0
    while IFS= read -r line || [ -n "$line" ]; do
        nr=$((nr + 1))
        _spec_trim "${line//[*_\`#|>]/}"
        case "$_spec_t" in
            [Ll][Aa][Ss][Tt]' '0.[Xx]' '[Ff][Ee][Aa][Tt][Uu][Rr][Ee]*)
                _spec_trim "${_spec_t:16}"
                case "$_spec_t" in
                    [Nn][Oo][Nn][Ee]|[Nn][Oo][Nn][Ee][!A-Za-z0-9]*) digits=0 ;;
                    *)
                        digits="${_spec_t%%[!0-9]*}"
                        # The retired counter accepts trailing annotations, but a
                        # coded name such as 123b-x1 is never an allocation floor.
                        token="${_spec_t%%[[:space:],.;:]*}"
                        if [ -n "$digits" ] && key="$(change_key "$token")" && [ "$key" = "$token" ]; then digits=""; fi ;;
                esac
                if [ -n "$digits" ] && [ "${#digits}" -le 9 ]; then
                    printf '%s %d\n' "$nr" "$((10#$digits))"
                else
                    printf '%s \n' "$nr"
                fi
                return 0 ;;
        esac
    done < "$1" || return 1
}

# Current spec files present, or none yet.
spec_layout() { # root
    if _spec_has_canon "$1"; then echo 1.0; else echo none; fi
}

# The split spec files that sit beside a single-file specs/SPEC.md, space-separated relative
# paths; empty when only one form is in use. Both at once means two competing 1.0 specs.
spec_mixed_forms() { # root
    local root="$1" path found=""
    [ -f "$root/specs/SPEC.md" ] || return 0
    for path in "$root"/specs/product.md "$root"/specs/product/*.md "$root"/specs/architecture.md \
                "$root"/specs/parts/*.md; do
        [ -f "$path" ] && found="$found${found:+ }${path#"$root"/}"
    done
    printf '%s' "$found"
}

_spec_trim() { # text -> $_spec_t without leading blanks, colons, equals signs and dashes
    _spec_t="$1"
    while :; do
        case "$_spec_t" in
            [[:space:]:=-]*) _spec_t="${_spec_t#?}" ;;
            —*) _spec_t="${_spec_t#—}" ;;
            –*) _spec_t="${_spec_t#–}" ;;
            *) return 0 ;;
        esac
    done
}
# One normalized row: cutoff (0 for none), then sparse lo-hi pairs, without expanding
# ranges. Details also carry the sparse pointer and the independent allocation floor,
# each with its source line. The floor does not imply a close.
spec_archive_log_index() { # root [diagnostic-path]
    local row
    row="$(spec_archive_log_details "$@")" || return 1
    printf '%s\n' "${row%%"$SPEC_SEP"*}"
}
spec_archive_log_details() ( # root [diagnostic-path]
    local path=.prdkit/history/archive.md entries tmp diagnostic="${2:-.prdkit/history/archive.md}"
    if [ ! -e "$1/$path" ] && [ ! -L "$1/$path" ] &&
        _spec_archive_git -C "$1" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
        entries="$(verify_lines _spec_archive_git -C "$1" ls-files -t -- "$path")" || return 1
        # An absent skip-worktree path is not a deletion. Read the index, not HEAD:
        # a staged archive may differ even if Git leaves the file out of the checkout.
        if [ "$entries" = "S $path" ]; then
            if ! spec_objects_local "$1" || ! tmp="$(mktemp)"; then
                printf '%s: condensed log index unavailable from the Git index\n' "$diagnostic" >&2
                return 1
            fi
            trap 'rm -f "$tmp"' EXIT
            if ! _spec_archive_git -C "$1" show ":./$path" > "$tmp" 2>/dev/null; then
                printf '%s: condensed log index unavailable from the Git index\n' "$diagnostic" >&2
                return 1
            fi
            _spec_archive_log_file "$tmp" "$diagnostic" " (in the Git index)"
            return
        fi
    fi
    _spec_archive_log_file "$1/$path" "$diagnostic"
)

# An archive whose fields do not parse is one entry: another checkout's numbering skips it (as if
# absent). An archive that is not valid text is not one entry, and stops everywhere.
_spec_archive_log_file() { # file diagnostic-path [diagnostic-context [folded-log-path]]
    local parsed expected end index pointer line floor floor_line context="${3:-}" status
    if [ ! -e "$1" ] && [ ! -L "$1" ]; then echo 0; return 0; fi
    if [ ! -f "$1" ] || ! review_file_without_nul "$1"; then
        printf '%s: cannot read condensed log index (expected text)%s\n' "$2" "$context" >&2
        return 1
    fi
    expected="$(wc -l < "$1")" || return 1
    if [ -s "$1" ]; then
        end="$(tail -c 1 "$1" && printf x)" || return 1
        [ "$end" = $'\nx' ] || expected=$((expected + 1))
    fi
    parsed="$(LC_ALL=C awk -v expected="$expected" -v log_path="${4:-.prdkit/history/log.md}" "$SPEC_METADATA_SKIP_AWK $CHANGE_ID_AWK"'
        function trim(s) { gsub(/^[[:space:]]+|[[:space:]]+$/, "", s); return s }
        function number(s) { return s ~ /^[0-9]+$/ && length(s) <= 9 }
        function fail(why) { print NR ": " why; bad = 1; exit 1 }
        # Parse only at the field boundary. Ordinary prose after the code span is not a set.
        function git_pointer(s,    sha, tail) {
            if (!match(s, /^;[ \t]*those entries:[ \t]*`git show [0-9a-fA-F]+:[^`]+`/)) return ""
            sha = substr(s, 1, RLENGTH); sub(/^.*`git show /, "", sha)
            if (substr(sha, index(sha, ":") + 1) != log_path "`") return ""
            tail = trim(substr(s, RLENGTH + 1))
            if (tail != "" && tail != "." && tail !~ /^[.;][ \t]+[^[:space:];,]/) return ""
            if (continuation(sub_tail(tail))) return ""
            sub(/:.*/, "", sha)
            if (length(sha) < 7 || length(sha) > 64) return ""
            return sha
        }
        function sub_tail(s) { sub(/^[.;]/, "", s); return s }
        function old_pointer(s) {
            if (s !~ /^(—|–|-) entries at `git show [0-9a-fA-F]+:/) return 0
            sub(/^[^:]+:/, "", s); sub(/\.$/, "", s)
            return s == log_path "`"
        }
        function value(s,    lead, rest, raw, semi, list, fields, n, i, bounds, pair, lo, hi, prev) {
            s = trim(s)
            # Older archives also used a bare value, an "as of" date, or a dash and
            # "entries at" annotation. Do not accept arbitrary text in the metadata lane.
            if (s == "<NNN, or none>; those entries: `git show <sha>:" log_path "`." || s ~ /^through [0-9]+$/) return
            raw = s; sub(/[ \t;].*$/, "", raw)
            rest = trim(substr(s, length(raw) + 1))
            lead = tolower(raw); gsub(/[*_`]/, "", lead)
            if (match(lead, /^([0-9]+|none|n\/a)/) && RLENGTH < length(lead)) {
                rest = substr(lead, RLENGTH + 1) (rest == "" ? "" : " " rest)
                lead = substr(lead, 1, RLENGTH)
            }
            if (lead ~ /^[0-9]/ && !number(lead)) fail("invalid cutoff number")
            if (lead != "none" && lead != "n/a" && !number(lead)) fail("expected a cutoff number or none")
            cutoff = lead + 0; prev = cutoff
            if (rest == "" || rest == "." || rest == "|" || git_pointer(rest) != "" ||
                rest ~ /^as of [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]\.?$/ || old_pointer(rest)) return
            if (!match(rest, /^;[ \t]*also[ \t]+/)) fail("expected ; also <IDs and ranges>; or ; those entries: `git show <sha>:" log_path "`")
            if (NR != label_line || lead == "n/a" || tolower(raw) != lead)
                fail("keep the sparse field on the cutoff line and use a plain number or none")
            rest = substr(rest, RLENGTH + 1); semi = index(rest, ";")
            if (!semi || (pointer = git_pointer(substr(rest, semi))) == "") fail("expected ; those entries: `git show <sha>:" log_path "` after the sparse set")
            list = trim(substr(rest, 1, semi - 1))
            if (list == "" || list ~ /,$/) fail("empty ID or range")
            n = split(list, fields, ",")
            for (i = 1; i <= n; i++) {
                pair = split(trim(fields[i]), bounds, "-")
                if (pair < 1 || pair > 2 || !number(trim(bounds[1])) || (pair == 2 && !number(trim(bounds[2]))))
                    fail("expected a numeric ID or closed range")
                lo = trim(bounds[1]) + 0; hi = pair == 2 ? trim(bounds[2]) + 0 : lo
                if (hi < lo) fail("descending range")
                if (lo <= prev) fail("IDs and ranges must be above the cutoff, ascending and non-overlapping")
                ranges = ranges " " lo "-" hi; prev = hi
            }
        }
        function continuation(s,    low, id) {
            s = trim(s); low = tolower(s)
            # A summary starting with a coded ID is not a split numeric range.
            if (s ~ /^[0-9]+-/) {
                id = s; sub(/[: \t].*/, "", id)
                if (change_key(id) == id) return 0
            }
            return low ~ /^[;,]|^als[o]?[ \t]*([0-9]|[-,;:]|$)|^those entries:|^[0-9]+([-,;]|$)/
        }
        {
            if (metadata_skip($0)) next
            s = $0; sub(/\r$/, "", s)
            if (after && trim(s) != "") {
                rest = trim(s); sub(/^([>#*]+|-)[ \t]+/, "", rest)
                if (continuation(rest) || tolower(rest) ~ /^als[o]?([ \t]|$)/)
                    fail("keep the condensed log fields on one line")
                after = 0
            }
            sub(/^([-[:space:]*_`#|>:=]|—|–)+/, "", s)
            if (!pending && tolower(s) ~ /^allocated through([[:space:]*_:=-]|$)/) {
                if (floor_line) fail("duplicate Allocated through field")
                s = substr(s, 18)
                if (!sub(/^[ \t*_]*:[ \t]*/, "", s) || !number(trim(s)))
                    fail("expected Allocated through: followed by one to nine decimal digits")
                floor = trim(s) + 0; floor_line = NR
                next
            }
            if (tolower(s) ~ /^log condensed through([-[:space:]*_`#|>:=]|—|–|$)/) {
                if (seen++) fail("duplicate Log condensed through field")
                label_line = NR
                s = substr(s, 22)
                if (!sub(/^[[:space:]*_`#|>]*:[[:space:]]*/, "", s))
                    sub(/^([-[:space:]*_`#|>:=]|—|–)+/, "", s)
                pending = 1
            }
            if (pending && trim(s) != "") {
                value(s); value_line = NR; after = 1; pending = 0
            }
        }
        END {
            if (bad) exit 1
            # A read failure, not a parse failure.
            if (NR != expected) { print NR ": incomplete archive read (expected " expected + 0 " lines, checked " NR ")"; exit 3 }
            if (pending) { print label_line ": expected a cutoff number or none"; exit 1 }
            print cutoff + 0 ranges "\037" (pointer != "" ? pointer : "-") "\037" value_line + 0 \
                  "\037" (floor_line ? floor : "-") "\037" floor_line + 0
        }
    ' "$1")" || {
        status="$?"
        if [ "$status" -eq 1 ] && [ -n "$parsed" ]; then
            _spec_unparsed "$2:$parsed$context" || return 1
            echo 0; return 0
        fi
        printf '%s:%s%s\n' "$2" "${parsed:- cannot read condensed log index}" "$context" >&2
        return 1
    }
    IFS="$SPEC_SEP" read -r index pointer line floor floor_line <<< "$parsed"
    if ! [[ "$index" =~ ^[0-9]+(\ [0-9]+-[0-9]+)*$ && "$line" =~ ^[0-9]+$ &&
        "$floor" =~ ^(-|[0-9]+)$ && "$floor_line" =~ ^[0-9]+$ ]]; then
        _spec_unparsed "$2: incomplete condensed log index$context" || return 1
        echo 0; return 0
    fi
    if [ "$pointer" != - ] && ! verify_lf_file "$1"; then
        printf '%s:%s: sparse condensed log index requires LF-terminated text%s\n' "$2" "$line" "$context" >&2
        return 1
    fi
    printf '%s\n' "$parsed"
}

_spec_archive_git() {
    GIT_NO_LAZY_FETCH=1 GIT_NO_REPLACE_OBJECTS=1 git "$@"
}

# Older Git has no no-lazy-fetch switch. Read frozen IDs through an empty repo
# with the original object store as an alternate, but no promisor remotes.
SPEC_HISTORY_VIEW=""; SPEC_HISTORY_VIEW_ROOT=""
_spec_history_view_git() (
    unset GIT_DIR GIT_COMMON_DIR GIT_WORK_TREE GIT_OBJECT_DIRECTORY GIT_CONFIG GIT_CONFIG_PARAMETERS
    GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_COUNT=0 GIT_ALLOW_PROTOCOL='' _spec_archive_git "$@"
)
spec_open_history_view() { # root; caller owns the lifetime of the optional view
    local objects format
    SPEC_HISTORY_VIEW=""; SPEC_HISTORY_VIEW_ROOT=""
    if spec_objects_local "$1"; then
        SPEC_HISTORY_VIEW_ROOT="$1"
        return 0
    elif [ "$?" -ne 2 ]; then return 1; fi
    objects="$(git -C "$1" rev-parse --path-format=absolute --git-path objects)" || return 1
    format="$(git -C "$1" rev-parse --show-object-format)" || return 1
    SPEC_HISTORY_VIEW="$(mktemp -d)" || return 1
    if ! _spec_history_view_git init --quiet --bare --template= --object-format="$format" "$SPEC_HISTORY_VIEW" ||
        ! printf '%s\n' "$objects" > "$SPEC_HISTORY_VIEW/objects/info/alternates"; then
        spec_close_history_view
        return 1
    fi
    SPEC_HISTORY_VIEW_ROOT="$1"
}
spec_close_history_view() {
    [ -z "${SPEC_HISTORY_VIEW:-}" ] || rm -rf -- "$SPEC_HISTORY_VIEW"
    SPEC_HISTORY_VIEW=""; SPEC_HISTORY_VIEW_ROOT=""
}
_spec_history_git() { # root command ...
    local root="$1"; shift
    if [ "${SPEC_HISTORY_VIEW_ROOT:-}" = "$root" ]; then
        if [ -n "$SPEC_HISTORY_VIEW" ]; then
            _spec_history_view_git --git-dir="$SPEC_HISTORY_VIEW" "$@"
            return
        fi
    else
        spec_objects_local "$root" || return 1
    fi
    _spec_archive_git -C "$root" "$@"
}

_spec_regular_blob_at() { # root rev path -> blob ID, empty when absent
    local path="$3" row meta
    row="$(verify_lines _spec_history_git "$1" ls-tree "$2" -- ":(literal)$path")" || return 1
    [ -n "$row" ] || return 0
    meta="${row%%$'\t'*}"
    if [ "${4:-}" = --skip-symlink ] &&
        [[ "${row#*$'\t'}" = "$path" && "$meta" =~ ^120000\ blob\ [0-9a-f]{40}([0-9a-f]{24})?$ ]]; then
        return 0
    fi
    if ! [[ "${row#*$'\t'}" = "$path" && "$meta" =~ ^100(644|755)\ blob\ [0-9a-f]{40}([0-9a-f]{24})?$ ]]; then
        printf '%s at %s: expected a regular file\n' "$path" "$2" >&2
        return 1
    fi
    printf '%s\n' "${meta##* }"
}

spec_archive_log_details_at() ( # root commit
    local path=.prdkit/history/archive.md blob tmp
    blob="$(_spec_regular_blob_at "$1" "$2" "$path")" || return 1
    if [ -z "$blob" ]; then echo 0; return 0; fi
    tmp="$(mktemp)" || return 1
    trap 'rm -f "$tmp"' EXIT
    _spec_history_git "$1" cat-file blob "$blob" > "$tmp" || return 1
    _spec_archive_log_file "$tmp" "$path" " (at $2)"
)

spec_archive_log_previous() { # root -> at most one earlier committed archive
    local rev=HEAD
    spec_objects_local "$1" || return 0
    # Compare working edits to HEAD, or a clean checkout to the first parent.
    if _spec_archive_git -C "$1" diff --quiet HEAD -- .prdkit/history/archive.md 2>/dev/null; then rev=HEAD^; fi
    _spec_archive_git -C "$1" rev-parse --verify --quiet "$rev^{commit}" >/dev/null 2>&1 || return 0
    spec_archive_log_details_at "$1" "$rev" 2>/dev/null || return 0
}

spec_integration_tips() ( # root -> distinct local commit IDs, no fetch
    local root="$1" target refs rev ref refname default="" configured seen=" " candidates=()
    target="$(_spec_archive_git -C "$root" symbolic-ref --quiet refs/remotes/origin/HEAD)" ||
        { [ "$?" -eq 1 ] || return 1; }
    case "$target" in
        refs/remotes/*/*)
            ref="${target#refs/remotes/}"
            candidates+=("$target" "refs/heads/${ref#*/}") ;;
        refs/heads/*) candidates+=("$target") ;;
    esac
    candidates+=(refs/remotes/origin/main refs/remotes/origin/master refs/heads/main refs/heads/master)
    refs="$(verify_lines _spec_archive_git -C "$root" for-each-ref --format='%(objectname) %(refname)' "${candidates[@]}")" || return 1
    if rev="$(_spec_archive_git -C "$root" rev-parse --verify --quiet HEAD)"; then
        seen="$seen$rev "; printf '%s\n' "$rev" || return 1
    elif [ "$?" -ne 1 ]; then return 1
    fi
    while read -r rev ref; do
        case " ${candidates[*]} " in *" $ref "*) ;; *) continue ;; esac
        if [ "$ref" = "$target" ]; then default="$rev"; fi
        case "$seen" in *" $rev "*) continue ;; esac
        seen="$seen$rev "; printf '%s\n' "$rev" || return 1
    done <<< "$refs"
    # Source mode inventories the history tips above, but only local policy
    # applies. It supports no additional review-integration-branches setting.
    if kit_source_mode "$root"; then return 0; fi
    # Use the same committed policy as review. Read it at the frozen origin/HEAD
    # tip, never from the checkout or from a configured branch itself.
    case "$target" in refs/remotes/*) ;; *) return 0 ;; esac
    [ -n "$default" ] || return 0
    configured="$(spec_trusted_refs "$root" --at "$target" "$default")" || return 1
    while IFS= read -r ref; do
        [ -n "$ref" ] || continue
        # Do not re-read refs already frozen above.
        case " ${candidates[*]} " in *" $ref "*) continue ;; esac
        refs="$(verify_lines _spec_archive_git -C "$root" for-each-ref --format='%(objectname) %(refname)' "$ref")" || return 1
        while read -r rev refname; do
            # A configured ref can be absent; a match beneath it is not a match.
            [ "$refname" = "$ref" ] || continue
            rev="$(_spec_history_git "$root" rev-parse --verify "$rev^{commit}")" || return 1
            case "$seen" in *" $rev "*) continue ;; esac
            seen="$seen$rev "; printf '%s\n' "$rev" || return 1
        done <<< "$refs"
    done <<< "$configured"
    return 0
)

spec_archive_log_integration() { # root [frozen tips [details]] -> distinct commit rows
    local tips rev row
    if [ "$#" -ge 2 ]; then tips="$2"; else tips="$(spec_integration_tips "$1")" || return 1; fi
    while IFS= read -r rev; do
        [ -n "$rev" ] || continue
        row="$(spec_archive_log_details_at "$1" "$rev")" || return 1
        if [ "${3:-}" != details ]; then row="${row%%"$SPEC_SEP"*}"; fi
        printf '%s\n' "$row" || return 1
    done <<< "$tips"
}

spec_number_claims_at() ( # root commit -> full log and record claim names, no fetch
    local paths blob
    paths="$(verify_lines _spec_history_git "$1" -c core.quotePath=false ls-tree "$2" -- specs/changes/ .prdkit/history/log/)" || return 1
    # Keep the original reservation patterns alongside valid IDs. The allocator
    # needs the whole name to distinguish a coded ID from a malformed number.
    LC_ALL=C awk "$CHANGE_ID_AWK"'
        $1 ~ /^100(644|755)$/ && $2 == "blob" && NF == 4 &&
        $4 ~ /^(specs\/changes|\.prdkit\/history\/log)\/[^\/]+\.md$/ {
            n = split($4, path, "/"); id = path[n]; sub(/\.md$/, "", id)
            if (change_key(id) != "" || id ~ /^[0-9][0-9][0-9]+(-[a-z0-9-]+|[^0-9-].*-.*)$/)
                print "committed", path[n-1], id
        }
    ' <<< "$paths" || return 1
    blob="$(_spec_regular_blob_at "$1" "$2" .prdkit/history/log.md)" || return 1
    [ -n "$blob" ] || return 0
    set -o pipefail
    _spec_history_git "$1" cat-file blob "$blob" |
        spec_log_claim_ids | sed 's/^/committed log /'
)

# Preserve the loose folded-log scan (including examples and malformed numeric
# reservations). Return full names, never a code alone or a normalized number.
spec_log_claim_ids() {
    LC_ALL=C awk "$CHANGE_ID_AWK"'
        /^- [0-9-]* [^ :]+:/ {
            id = $0; sub(/^- [0-9-]* /, "", id); sub(/:.*/, "", id)
            if (change_key(id) != "" || id ~ /^[0-9][0-9]+-[a-z0-9-]*$/ || id ~ /^[0-9][0-9][0-9]+[^0-9-].*-.*$/)
                print id
        }'
}

# Include coded files without losing any digit-leading malformed reservations
# or turning unrelated Markdown into claims.
_spec_claim_file() {
    local name="${1##*/}"
    [[ "$name" = [0-9]* ]] || is_change_id "${name%.md}"
}

# Numbering only: combine the working, staged and committed claims of an unrelated
# old-layout checkout. A sparse or staged-away path must not hide an allocation.
# Use a private scratch view for the existing planned-marker reader; never populate
# sparse paths, refresh the index, or fetch objects in the other checkout.
spec_legacy_numbering() ( # checkout [--git] -> claim rows and "legacy archive <details>" rows
    local root="$1" mode="${2:-}" tmp dir file head
    shopt -s nullglob
    set -o pipefail
    tmp="$(mktemp -d)" || return 1
    trap 'rm -rf -- "$tmp"' EXIT
    cd "$root" || return 1
    for dir in specs specs/log specs/changes specs/product specs/architecture specs/parts specs/decisions \
               specs/product/*/ specs/architecture/*/ specs/parts/*/ .prdkit .prdkit/history .prdkit/history/log; do
        dir="${dir%/}"
        if [ -e "$dir" ] || [ -L "$dir" ]; then
            [ -d "$dir" ] && [ -r "$dir" ] && [ -x "$dir" ] && [ ! -L "$dir" ] || {
                printf '%s: expected a readable directory\n' "$root/$dir" >&2
                return 1
            }
        fi
    done
    for file in specs/log.md specs/log/*.md specs/archive.md specs/changes/*.md \
                .prdkit/history/log.md .prdkit/history/log/*.md .prdkit/history/archive.md; do
        [ -e "$file" ] || [ -L "$file" ] || continue
        _spec_legacy_numbering_path "$file" || continue
        [ -f "$file" ] && [ -r "$file" ] && [ ! -L "$file" ] || {
            printf '%s: expected a readable regular file\n' "$root/$file" >&2
            return 1
        }
        _spec_legacy_numbering_file "$file" "$file" "$root/$file" || return 1
    done
    spec_planned_changes "$root" | _spec_legacy_plan_claims || return 1
    [ "$mode" = --git ] || return 0

    spec_open_history_view "$root" || return 1
    trap 'spec_close_history_view; rm -rf -- "$tmp"' EXIT
    _spec_archive_git -C "$root" ls-files -z --stage -- specs .prdkit > "$tmp/paths" || return 1
    _spec_legacy_numbering_snapshot "$root" "$tmp/paths" "$tmp/index" 'Git index' || return 1
    if head="$(_spec_archive_git -C "$root" rev-parse --verify --quiet HEAD)"; then
        _spec_history_git "$root" ls-tree -r -t -z "$head" -- specs .prdkit > "$tmp/paths" || return 1
        _spec_legacy_numbering_snapshot "$root" "$tmp/paths" "$tmp/head" HEAD
    else
        # No committed tree in an unborn checkout.
        [ "$?" -eq 1 ]
    fi
)

_spec_legacy_numbering_snapshot() { # root, NUL-delimited inventory, scratch directory, source
    local root="$1" scratch="$3" source="$4" path entry meta oid count=0 expected
    local index_re='^100(644|755) ([0-9a-f]{40}([0-9a-f]{24})?) 0$'
    local tree_re='^100(644|755) blob ([0-9a-f]{40}([0-9a-f]{24})?)$'
    expected="$(verify_nul_count "$2")" || return 1
    mkdir "$scratch" || return 1
    while IFS= read -r -d '' entry; do
        count=$((count + 1))
        meta="${entry%%$'\t'*}"; path="${entry#*$'\t'}"
        _spec_legacy_numbering_path "$path" || continue
        case "$path" in
            specs|specs/log|specs/changes|specs/product|specs/architecture|specs/parts|specs/decisions|\
            .prdkit|.prdkit/history|.prdkit/history/log)
                if [[ "$meta" = '040000 tree '* ]]; then continue; fi
                printf '%s: expected a directory in %s\n' "$root/$path" "$source" >&2
                return 1 ;;
        esac
        if [[ "$source" = HEAD && "$meta" =~ $tree_re || "$source" = 'Git index' && "$meta" =~ $index_re ]]; then
            oid="${BASH_REMATCH[2]}"
        else
            printf '%s: expected a regular, unambiguous file in %s\n' "$root/$path" "$source" >&2
            return 1
        fi
        _spec_legacy_numbering_blob "$root" "$path" "$oid" "$scratch" "$source" || return 1
    done < "$2"
    [ "$count" -eq "$expected" ] || return 1
    spec_planned_changes "$scratch" | _spec_legacy_plan_claims
}

_spec_legacy_numbering_path() { # Git path -> relevant numbering input or its container
    local tail
    case "$1" in
        specs|specs/log|specs/changes|specs/product|specs/architecture|specs/parts|specs/decisions|\
        .prdkit|.prdkit/history|.prdkit/history/log|specs/log.md|specs/archive.md|\
        .prdkit/history/log.md|.prdkit/history/archive.md) return 0 ;;
        specs/log/*.md|specs/changes/*.md|.prdkit/history/log/*.md)
            tail="${1#specs/}"; tail="${tail#.prdkit/history/}"; tail="${tail#*/}"
            [[ "$tail" != */* ]] && _spec_claim_file "$tail"
            return ;;
    esac
    spec_file_path "$1"
}

_spec_legacy_numbering_blob() { # root path oid scratch-tree context
    local root="$1" path="$2" oid="$3" scratch="$4" diag="$1/$2 ($5)"
    if spec_file_path "$path"; then
        mkdir -p "$scratch/${path%/*}" || return 1
        _spec_history_git "$root" cat-file blob "$oid" > "$scratch/$path" || return 1
    elif [[ "$path" = specs/changes/* ]]; then
        # Records claim by name; their contents are not numbering inputs.
        _spec_legacy_numbering_file /dev/null "$path" "$diag"
    else
        _spec_history_git "$root" cat-file blob "$oid" > "$scratch/history-input" &&
            _spec_legacy_numbering_file "$scratch/history-input" "$path" "$diag"
    fi
}

# Numbering of another checkout runs the same readers with SPEC_NUMBERING_TOLERANT set to that
# checkout and file descriptor 3 open to the caller. An entry that does not parse then becomes a
# warning naming the checkout instead of a stop, and a "skipped entry <name>" row on descriptor 3
# (past any reader that captures standard output) keeps the number its name starts with reserved.
# Read, permission, identification and whole-file text failures still stop. Unset, the message is the error.
_spec_unparsed() { # message [entry name] -> 0 when skipped, 1 to stop
    if [ -z "${SPEC_NUMBERING_TOLERANT:-}" ]; then
        printf '%s\n' "$1" >&2
        return 1
    fi
    printf "[prdkit] Warning: skipped what does not parse in '%s': %s\n" "$SPEC_NUMBERING_TOLERANT" "$1" >&2
    [ -z "${2:-}" ] || printf 'skipped entry %s\n' "$2" >&3
}

_spec_legacy_numbering_file() { # file relative-path diagnostic-path
    local id row log_path=.prdkit/history/log.md
    case "$2" in
        specs/changes/*)
            # Records claim by name; the numbering reader decides whether the name parses.
            id="${2##*/}"; id="${id%.md}"
            printf 'change record %s\n' "$id" ;;
        */archive.md)
            [ "$2" != specs/archive.md ] || log_path=specs/log.md
            _spec_reject_feature_counter "$1" "$3" || return 1
            row="$(_spec_archive_log_file "$1" "$3" '' "$log_path")" || return 1
            printf 'legacy archive %s%s%s\n' "$row" "$SPEC_SEP" "$2" ;;
        */log.md)
            # Not one entry: a bare CR or a NUL can join or hide rows, so this stops everywhere.
            verify_lf_file "$1" allow-empty || { printf '%s: incomplete or unreadable folded log\n' "$3" >&2; return 1; }
            # Prose and compaction rows are not claims. A date and an ID-like
            # field, however, must conform to the closed-row format.
            LC_ALL=C awk -v path="$3" -v tolerant="${SPEC_NUMBERING_TOLERANT:-}" "$SPEC_METADATA_SKIP_AWK $CHANGE_ID_AWK"'
                { if (metadata_skip($0)) next }
                /^- [0-9-]+ [a-z0-9]/ {
                    id = $3; sub(/:.*/, "", id); key = change_key(id)
                    if (key == "" && $0 !~ /^- [0-9-]+ [0-9]/) next
                    if (key == "" || (key ~ /^[0-9]+$/ && length(key) > 9) ||
                        $0 !~ /^- [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9] [a-z0-9-]+: [[:space:]]*[^[:space:]]/) {
                        if (tolerant == "") {
                            print path ":" NR ": ambiguous closed-change row" > "/dev/stderr"
                            exit 1
                        }
                        # As _spec_unparsed does, but on standard output, which reaches the caller.
                        print "[prdkit] Warning: skipped what does not parse in \047" tolerant "\047: " path ":" NR ": ambiguous closed-change row" > "/dev/stderr"
                        print "skipped entry", id
                        next
                    }
                    print "closed change", id
                }
            ' "$1" || return 1 ;;
        */log/*)
            id="${2##*/}"; id="${id%.md}"; row="${id%%-*}"
            if [[ "$row" =~ ^[0-9]{10,}$ ]] || ! spec_log_entry_valid "$1" "$id"; then
                [ -r "$1" ] || { printf '%s: malformed log entry\n' "$3" >&2; return 1; }
                _spec_unparsed "$3: malformed log entry" "$id"
                return
            fi
            printf 'closed change %s\n' "$id" ;;
    esac
    return 0
}

_spec_legacy_plan_claims() {
    local id
    while IFS= read -r id; do
        [ -z "$id" ] || printf 'old-layout plan %s\n' "$id" || return 1
    done
}

spec_archive_log_covers() { # normalized index, change ID (or just its number)
    local cutoff="${1%% *}" n="${2%%-*}" range
    case "$n" in ''|*[!0-9]*) return 1 ;; esac
    # Bare decimal locators may be short. A short first segment in an ID is a slug.
    [ "$n" = "$2" ] || [ "${#n}" -ge 3 ] || return 1
    n="${n#"${n%%[!0]*}"}"; n="${n:-0}"
    [ "${#n}" -le 9 ] || return 1
    if [ "$cutoff" -gt 0 ] && [ "$n" -le "$cutoff" ]; then return 0; fi
    for range in ${1#"$cutoff"}; do
        [ "$n" -ge "${range%-*}" ] || return 1
        [ "$n" -gt "${range#*-}" ] || return 0
    done
    return 1
}

# Sparse proof only. A shallow clone without the commit returns 2 (explicitly
# unverified); an available commit must prove every range in its folded regular log.
spec_archive_log_proof() ( # root index pointer
    local root="$1" index="$2" pointer="$3" commit blob tmp numbers missing expected
    spec_objects_local "$root" || { echo "cannot verify snapshot $pointer without local Git objects"; return 1; }
    commit="$(verify_lines _spec_archive_git -C "$root" rev-parse --disambiguate="$pointer")" ||
        { echo "cannot look up sparse snapshot $pointer in local Git objects"; return 1; }
    if [ -z "$commit" ]; then
        if [ "$(_spec_archive_git -C "$root" rev-parse --is-shallow-repository 2>/dev/null)" = true ]; then
            echo "history unavailable in this shallow clone: cannot verify sparse snapshot $pointer; fetch the history and rerun doctor"
            return 2
        fi
        echo "cannot resolve sparse snapshot $pointer to a commit"
        return 1
    fi
    if ! [[ "$commit" =~ ^[0-9a-f]{40}([0-9a-f]{24})?$ ]] ||
        [ "$(_spec_archive_git -C "$root" cat-file -t "$commit")" != commit ]; then
        echo "sparse snapshot $pointer does not identify a unique commit"
        return 1
    fi
    blob="$(_spec_regular_blob_at "$root" "$commit" .prdkit/history/log.md 2>/dev/null)" &&
        [ -n "$blob" ] || { echo "sparse snapshot $pointer has no readable regular .prdkit/history/log.md"; return 1; }
    tmp="$(mktemp)" || return 1
    trap 'rm -f "$tmp"' EXIT
    if ! _spec_archive_git -C "$root" cat-file blob "$blob" > "$tmp" || ! verify_lf_file "$tmp"; then
        echo "cannot read complete LF text at $pointer:.prdkit/history/log.md"
        return 1
    fi
    expected="$(wc -l < "$tmp")" || return 1
    set -o pipefail
    numbers="$(LC_ALL=C awk -v expected="$expected" "$SPEC_METADATA_SKIP_AWK"'
        { if (metadata_skip($0)) next }
        /^- [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9] [0-9][0-9][0-9]+-[a-z0-9]+(-[a-z0-9]+)*: [[:space:]]*[^[:space:]]/ {
            n = $3; sub(/-.*/, "", n); sub(/^0+/, "", n)
            if (length(n) <= 9) print n + 0
        }
        END { if (NR != expected) exit 1 }
    ' "$tmp" | LC_ALL=C sort -nu)" || { echo "incomplete read of $pointer:.prdkit/history/log.md"; return 1; }
    # Walk sorted evidence and interval endpoints; report the first missing run.
    missing="$(LC_ALL=C awk -v index_row="$index" '
        function advance(   endpoints) {
            if (++i > n) return 0
            split(ranges[i], endpoints, "-"); lo = endpoints[1] + 0; hi = endpoints[2] + 0
            return 1
        }
        function gap(a, b) {
            if (!found) printf "%03d%s\n", a, (a == b ? "" : sprintf("-%03d", b))
            found = 1
        }
        BEGIN { n = split(index_row, ranges, " "); i = 1; advance() }
        NF && i <= n {
            id = $1 + 0
            if (id > hi) { gap(lo, hi); exit }
            if (id < lo) next
            if (id > lo) { gap(lo, id - 1); exit }
            if (++lo > hi) advance()
        }
        END { if (!found && i <= n) gap(lo, hi) }
    ' <<< "$numbers")" || return 1
    if [ -n "$missing" ]; then
        printf 'sparse snapshot %s:.prdkit/history/log.md is missing closed number(s) %s\n' "$pointer" "$missing"
        return 1
    fi
)

# The closed-change log: the lines of .prdkit/history/log.md, then each entry file .prdkit/history/log/<id>.md, one
# "- <date> <id>: <text>" line that close-change.sh writes, so two branches that each close a
# change touch different files and never conflict. Compaction folds the entry files into
# .prdkit/history/log.md (compact.md). Callers match the dated lines they need; awk ends every line.
spec_log_entries() { # root
    if [ -f "$1/.prdkit/history/log.md" ]; then
        # Not one entry: a bare CR or a NUL can join or hide rows, so this stops everywhere.
        verify_lf_file "$1/.prdkit/history/log.md" || { echo 'Invalid text in .prdkit/history/log.md: expected LF-terminated Markdown' >&2; return 1; }
        awk 1 "$1/.prdkit/history/log.md" || return 1
    fi
    spec_log_files "$@"
}
spec_log_files() { # root -> the entry files' lines only
    local file id malformed
    for file in "$1"/.prdkit/history/log/*.md; do
        [ -f "$file" ] && [ ! -L "$file" ] || continue
        _spec_claim_file "$file" || continue
        id="${file##*/}"; id="${id%.md}"
        if ! spec_log_entry_valid "$file" "$id"; then
            malformed="Malformed log entry: $file; expected one LF-terminated line: - <date> <id>: <what changed>"
            # Another checkout's numbering skips the entry, keeping its number reserved.
            [ -r "$file" ] || { printf '%s\n' "$malformed" >&2; return 1; }
            _spec_unparsed "$malformed" "$id" || return 1
            continue
        fi
        awk 1 "$file" || return 1
    done
    return 0
}

spec_log_entry_valid() { # file change-id
    local lines
    is_change_id "$2" && verify_lf_file "$1" &&
        lines="$(wc -l < "$1")" && [ "$lines" -eq 1 ] &&
        grep "^- [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9] $2: [[:space:]]*[^[:space:]]" "$1" >/dev/null
}

SPEC_CLOSE_ROW_MAX=200
# Under LC_ALL=C, dropping UTF-8 continuation bytes counts characters on BSD awk
# and on mawk alike. Apply this to the entire dated row, including header tags.
SPEC_CLOSE_LENGTH_AWK='function close_length(s) { gsub(/[\200-\277]/, "", s); return length(s) }'

# The same at a commit, for a gate that reads a ref and never the checkout. Only regular files
# count (a blob of mode 100644 or 100755): a tree, symlink or submodule at .prdkit/history/log.md or
# .prdkit/history/log/<id>.md is no entry. Fails, reading nothing, where an object read could fetch from a
# promisor remote (spec_objects_local); a missing object reads as nothing.
# Read only the folded log and the matching file, regardless of how many
# unrelated changes have closed since compaction.
spec_log_entries_at() ( # root rev change-id
    local mode type sha path snapshot
    set -o pipefail
    is_change_id "$3" || return 1
    spec_objects_local "$1" || return 1
    snapshot="$(mktemp)" || return 1
    trap 'rm -f "$snapshot"' EXIT
    _spec_history_git "$1" ls-tree "$2" -- .prdkit/history/log.md ".prdkit/history/log/$3.md" |
        while read -r mode type sha path; do
            case "$mode $type" in "100644 blob"|"100755 blob") ;; *) continue ;; esac
            case "$path" in
                .prdkit/history/log.md|".prdkit/history/log/$3.md") ;;
                *) continue ;;
            esac
            _spec_history_git "$1" cat-file blob "$sha" > "$snapshot" || return 1
            if [ "$path" != .prdkit/history/log.md ]; then
                spec_log_entry_valid "$snapshot" "$3" || continue
            fi
            awk 1 "$snapshot" || return 1
        done
)

spec_local_log_for_change() ( # root commit change-id
    local file blob snapshot
    snapshot="$(mktemp)" || return 1
    trap 'rm -f "$snapshot"' EXIT
    for file in .prdkit/history/log.md ".prdkit/history/log/$3.md"; do
        blob="$(_spec_regular_blob_at "$1" "$2" "$file")" || return 1
        [ -n "$blob" ] || continue
        _spec_history_git "$1" cat-file blob "$blob" > "$snapshot" || return 1
        if [ "$file" = .prdkit/history/log.md ]; then
            verify_lf_file "$snapshot" ||
                { printf '%s at %s must be non-empty LF-terminated Markdown\n' "$file" "$2" >&2; return 1; }
        elif ! spec_log_entry_valid "$snapshot" "$3"; then
            printf "%s at %s must hold one line, '- <date> %s: <what changed>', ending in LF\n" "$file" "$2" "$3" >&2
            return 1
        fi
        cat "$snapshot" || return 1
    done
)

# Compaction is due every ten closed changes (compact.md). Return "<count> [<date>]":
# entries newer than the latest compaction line, or all entries if no pass is recorded.
# Within log.md position counts, not dates, in either log order. Every entry file is
# newer: compaction folds them all. Keep status and doctor on this same accounting.
# A failed folded-log read must not be mistaken for an absent log. Archive
# duplicates do not count, but still mark dates used to recognize log order.
SPEC_ARCHIVE_COUNT_AWK="$CHANGE_ID_AWK"'
    BEGIN {
        n_ranges = split(archive_index, archive_ranges, " "); cutoff = archive_ranges[1] + 0
        for (i = 2; i <= n_ranges; i++) {
            split(archive_ranges[i], endpoints, "-"); lo[i] = endpoints[1] + 0; hi[i] = endpoints[2] + 0
        }
    }
    function live_close(field,   key) {
        sub(/:.*/, "", field)
        key = change_key(field)
        # Folded numeric rows historically allow a loose slug, even an empty one.
        if (key == "") {
            if (field !~ /^[0-9][0-9][0-9]+-/) return 0
            sub(/-.*/, "", field); key = field
        }
        return key !~ /^[0-9]+$/ || !archived(key + 0)
    }
    function archived(id,   a, b, m) {
        if (cutoff > 0 && id <= cutoff) return 1
        a = 2; b = n_ranges
        while (a <= b) {
            m = int((a + b) / 2)
            if (id < lo[m]) b = m - 1
            else if (id > hi[m]) a = m + 1
            else return 1
        }
        return 0
    }'
spec_compaction() { # root, normalized archive index
    local root="$1" compaction='0 0' closed_since last_pass pending expected checked
    if [ -f "$root/.prdkit/history/log.md" ]; then
        # Read order and counts together. Equal first/last dates mean newest-first.
        compaction="$(LC_ALL=C awk -v archive_index="$2" "$SPEC_ARCHIVE_COUNT_AWK"'
            /^- [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9] / {
                date = substr($0, 3, 10); if (!n++) first_date = date; last_date = date
            }
            /^- [0-9-]+ compaction:/ { if (!seen++) { above = c; top = $2 }; c = 0; last = $2; next }
            /^- [0-9-]+ [a-z0-9-]+:/ && live_close($3) { c++ }
            END {
                printf "%d ", NR
                if (!seen) print c + 0
                else if (n && first_date >= last_date) print above + 0, top
                else print c + 0, last
            }' "$root/.prdkit/history/log.md")" || return "$?"
        verify_lf_file "$root/.prdkit/history/log.md" || { echo 'Invalid text in .prdkit/history/log.md' >&2; return 1; }
        expected="$(wc -l < "$root/.prdkit/history/log.md")" || return 1
        if ! [ "${compaction%% *}" -eq "$expected" ]; then
            printf 'Incomplete .prdkit/history/log.md: expected %s lines, checked %s\n' "$expected" "${compaction%% *}" >&2
            return 1
        fi
    fi
    read -r checked closed_since last_pass <<< "$compaction"
    pending="$(set -o pipefail; spec_log_files "$root" | LC_ALL=C awk -v archive_index="$2" "$SPEC_ARCHIVE_COUNT_AWK"'
        /^- [0-9-]+ [a-z0-9-]+:/ && live_close($3) { c++ }
        END { print c + 0 }')" || return "$?"
    [[ "$closed_since" =~ ^[0-9]+$ && "$pending" =~ ^[0-9]+$ ]] || return 1
    printf '%s %s\n' "$((closed_since + pending))" "$last_pass"
}

# Reading length: a line counts once per 100 characters, rounded up, and at least once, so a
# long table row or paragraph cannot dodge a line budget. Only a validated generated-navigation
# footer is exempt, through the same recognizer as read-spec.sh. Physical lines remain raw.
spec_reading_lines() { # file [line-budgets]
    spec_navigation "$1" "${2:-budget}"
}

# Ordered filesystem globs for spec files that define IDs.
SPEC_FILE_GLOBS=('specs/SPEC.md' 'specs/product.md' 'specs/product/*.md' 'specs/product/*/*.md'
                 'specs/architecture.md' 'specs/architecture/*.md' 'specs/architecture/*/*.md'
                 'specs/parts/*.md' 'specs/parts/*/*.md' 'specs/decisions/*.md')

spec_file_path() { # does a tree path match a spec glob, regardless of its entry type?
    local path="$1" pattern slashes="${1//[^\/]/}"
    if [[ "$path" = */.* ]] && ! shopt -q dotglob; then return 1; fi
    for pattern in "${SPEC_FILE_GLOBS[@]}"; do
        # Each literal slash in the pattern consumes a slash; none are left for '*' to match.
        # shellcheck disable=SC2053 # Match the shared glob, not its literal spelling.
        [[ "$slashes" = "${pattern//[^\/]/}" && "$path" = $pattern ]] && return 0
    done
    return 1
}

spec_files() { # root
    local root="$1" path pattern
    for pattern in "${SPEC_FILE_GLOBS[@]}"; do
        # shellcheck disable=SC2086 # Expand the fixed, whitespace-free spec glob.
        for path in "$root"/$pattern; do
            [ -f "$path" ] || continue
            case "$path" in *$'\n'*|*$'\r'*|*"$SPEC_SEP"*) printf 'Unsupported record separator in spec path: %s\n' "$path" >&2; return 1 ;; esac
            printf '%s\n' "${path#"$root"/}" || return 1
        done
    done
    return 0
}

# CommonMark link-label folding, independent of awk's locale/Unicode support. Unicode 16.0
# CaseFolding.txt (C and F entries): non-ASCII code points with a one-to-one mapping are
# compressed into start:end:step:delta ranges; the remainder are source:output[:output...].
#
# UNICODE LICENSE V3 — COPYRIGHT AND PERMISSION NOTICE
# Copyright © 1991-2026 Unicode, Inc.
#
# NOTICE TO USER: Carefully read the following legal agreement. BY
# DOWNLOADING, INSTALLING, COPYING OR OTHERWISE USING DATA FILES, AND/OR
# SOFTWARE, YOU UNEQUIVOCALLY ACCEPT, AND AGREE TO BE BOUND BY, ALL OF THE
# TERMS AND CONDITIONS OF THIS AGREEMENT. IF YOU DO NOT AGREE, DO NOT
# DOWNLOAD, INSTALL, COPY, DISTRIBUTE OR USE THE DATA FILES OR SOFTWARE.
#
# Permission is hereby granted, free of charge, to any person obtaining a
# copy of data files and any associated documentation (the "Data Files") or
# software and any associated documentation (the "Software") to deal in the
# Data Files or Software without restriction, including without limitation
# the rights to use, copy, modify, merge, publish, distribute, and/or sell
# copies of the Data Files or Software, and to permit persons to whom the
# Data Files or Software are furnished to do so, provided that either (a)
# this copyright and permission notice appear with all copies of the Data
# Files or Software, or (b) this copyright and permission notice appear in
# associated Documentation.
#
# THE DATA FILES AND SOFTWARE ARE PROVIDED "AS IS", WITHOUT WARRANTY OF ANY
# KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF
# MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT OF
# THIRD PARTY RIGHTS.
#
# IN NO EVENT SHALL THE COPYRIGHT HOLDER OR HOLDERS INCLUDED IN THIS NOTICE
# BE LIABLE FOR ANY CLAIM, OR ANY SPECIAL INDIRECT OR CONSEQUENTIAL DAMAGES,
# OR ANY DAMAGES WHATSOEVER RESULTING FROM LOSS OF USE, DATA OR PROFITS,
# WHETHER IN AN ACTION OF CONTRACT, NEGLIGENCE OR OTHER TORTIOUS ACTION,
# ARISING OUT OF OR IN CONNECTION WITH THE USE OR PERFORMANCE OF THE DATA
# FILES OR SOFTWARE.
#
# Except as contained in this notice, the name of a copyright holder shall
# not be used in advertising or otherwise to promote the sale, use or other
# dealings in these Data Files or Software without prior written
# authorization of the copyright holder.
SPEC_LINK_FOLD_AWK='
function link_fold_init(    ranges,singles,a,b,i,j,n,k,code) {
    for (i=128; i<256; i++) byte[sprintf("%c", i)]=i
    ranges = "192:214:1:32 216:222:1:32 256:302:2:1 306:310:2:1 313:327:2:1 330:374:2:1 377:381:2:1 386:388:2:1"
    ranges = ranges " 393:394:1:205 416:420:2:1 433:434:1:217 435:437:2:1 459:475:2:1 478:494:2:1 498:500:2:1 504:542:2:1"
    ranges = ranges " 546:562:2:1 582:590:2:1 880:882:2:1 904:906:1:37 910:911:1:63 913:929:1:32 931:939:1:32 984:1006:2:1"
    ranges = ranges " 1021:1023:1:-130 1024:1039:1:80 1040:1071:1:32 1120:1152:2:1 1162:1214:2:1 1217:1229:2:1 1232:1326:2:1"
    ranges = ranges " 1329:1366:1:48 4256:4293:1:7264 5112:5117:1:-8 7299:7300:1:-6210 7312:7354:1:-3008 7357:7359:1:-3008"
    ranges = ranges " 7680:7828:2:1 7840:7934:2:1 7944:7951:1:-8 7960:7965:1:-8 7976:7983:1:-8 7992:7999:1:-8 8008:8013:1:-8"
    ranges = ranges " 8025:8031:2:-8 8040:8047:1:-8 8120:8121:1:-8 8122:8123:1:-74 8136:8139:1:-86 8152:8153:1:-8"
    ranges = ranges " 8154:8155:1:-100 8168:8169:1:-8 8170:8171:1:-112 8184:8185:1:-128 8186:8187:1:-126 8544:8559:1:16"
    ranges = ranges " 9398:9423:1:26 11264:11311:1:48 11367:11371:2:1 11390:11391:1:-10815 11392:11490:2:1 11499:11501:2:1"
    ranges = ranges " 42560:42604:2:1 42624:42650:2:1 42786:42798:2:1 42802:42862:2:1 42873:42875:2:1 42878:42886:2:1"
    ranges = ranges " 42896:42898:2:1 42902:42920:2:1 42932:42946:2:1 42951:42953:2:1 42966:42970:2:1 43888:43967:1:-38864"
    ranges = ranges " 65313:65338:1:32 66560:66599:1:40 66736:66771:1:40 66928:66938:1:39 66940:66954:1:39 66956:66962:1:39"
    ranges = ranges " 66964:66965:1:39 68736:68786:1:64 68944:68965:1:32 71840:71871:1:32 93760:93791:1:32 125184:125217:1:34"
    singles = "181:956 223:115:115 304:105:775 329:700:110 376:255 383:115 385:595 390:596 391:392 395:396 398:477"
    singles = singles " 399:601 400:603 401:402 403:608 404:611 406:617 407:616 408:409 412:623 413:626 415:629 422:640 423:424"
    singles = singles " 425:643 428:429 430:648 431:432 439:658 440:441 444:445 452:454 453:454 455:457 456:457 458:460"
    singles = singles " 496:106:780 497:499 502:405 503:447 544:414 570:11365 571:572 573:410 574:11366 577:578 579:384 580:649"
    singles = singles " 581:652 837:953 886:887 895:1011 902:940 908:972 912:953:776:769 944:965:776:769 962:963 975:983 976:946"
    singles = singles " 977:952 981:966 982:960 1008:954 1009:961 1012:952 1013:949 1015:1016 1017:1010 1018:1019 1216:1231"
    singles = singles " 1415:1381:1410 4295:11559 4301:11565 7296:1074 7297:1076 7298:1086 7301:1090 7302:1098 7303:1123"
    singles = singles " 7304:42571 7305:7306 7830:104:817 7831:116:776 7832:119:778 7833:121:778 7834:97:702 7835:7777"
    singles = singles " 7838:115:115 8016:965:787 8018:965:787:768 8020:965:787:769 8022:965:787:834 8064:7936:953 8065:7937:953"
    singles = singles " 8066:7938:953 8067:7939:953 8068:7940:953 8069:7941:953 8070:7942:953 8071:7943:953 8072:7936:953"
    singles = singles " 8073:7937:953 8074:7938:953 8075:7939:953 8076:7940:953 8077:7941:953 8078:7942:953 8079:7943:953"
    singles = singles " 8080:7968:953 8081:7969:953 8082:7970:953 8083:7971:953 8084:7972:953 8085:7973:953 8086:7974:953"
    singles = singles " 8087:7975:953 8088:7968:953 8089:7969:953 8090:7970:953 8091:7971:953 8092:7972:953 8093:7973:953"
    singles = singles " 8094:7974:953 8095:7975:953 8096:8032:953 8097:8033:953 8098:8034:953 8099:8035:953 8100:8036:953"
    singles = singles " 8101:8037:953 8102:8038:953 8103:8039:953 8104:8032:953 8105:8033:953 8106:8034:953 8107:8035:953"
    singles = singles " 8108:8036:953 8109:8037:953 8110:8038:953 8111:8039:953 8114:8048:953 8115:945:953 8116:940:953"
    singles = singles " 8118:945:834 8119:945:834:953 8124:945:953 8126:953 8130:8052:953 8131:951:953 8132:942:953 8134:951:834"
    singles = singles " 8135:951:834:953 8140:951:953 8146:953:776:768 8147:953:776:769 8150:953:834 8151:953:776:834"
    singles = singles " 8162:965:776:768 8163:965:776:769 8164:961:787 8166:965:834 8167:965:776:834 8172:8165 8178:8060:953"
    singles = singles " 8179:969:953 8180:974:953 8182:969:834 8183:969:834:953 8188:969:953 8486:969 8490:107 8491:229 8498:8526"
    singles = singles " 8579:8580 11360:11361 11362:619 11363:7549 11364:637 11373:593 11374:625 11375:592 11376:594 11378:11379"
    singles = singles " 11381:11382 11506:11507 42877:7545 42891:42892 42893:613 42922:614 42923:604 42924:609 42925:620"
    singles = singles " 42926:618 42928:670 42929:647 42930:669 42931:43859 42948:42900 42949:642 42950:7566 42955:612"
    singles = singles " 42956:42957 42960:42961 42972:411 42997:42998 64256:102:102 64257:102:105 64258:102:108 64259:102:102:105"
    singles = singles " 64260:102:102:108 64261:115:116 64262:115:116 64275:1396:1398 64276:1396:1381 64277:1396:1387"
    singles = singles " 64278:1406:1398 64279:1396:1389"
    n=split(ranges,a," ")
    for (i=1; i<=n; i++) {
        split(a[i],b,":")
        for (j=b[1]+0; j<=b[2]+0; j+=b[3]) fold[j]=link_utf8(j+b[4])
    }
    n=split(singles,a," ")
    for (i=1; i<=n; i++) {
        k=split(a[i],b,":"); code=b[1]+0
        for (j=2; j<=k; j++) fold[code]=fold[code] link_utf8(b[j]+0)
    }
    fold_ready=1
}
function link_utf8(n,    rest) {
    if (n<128) return sprintf("%c",n)
    rest=sprintf("%c",128+n%64); n=int(n/64)
    if (n<32) return sprintf("%c",192+n) rest
    rest=sprintf("%c",128+n%64) rest; n=int(n/64)
    if (n<16) return sprintf("%c",224+n) rest
    rest=sprintf("%c",128+n%64) rest; return sprintf("%c",240+int(n/64)) rest
}
function link_label(s,    out,i,c,b,n,k,v) {
    gsub(/[ \t\r\n]+/, " ", s); sub(/^ /,"",s); sub(/ $/,"",s)
    if (s !~ /[\200-\377]/) return tolower(s)
    if (!fold_ready) link_fold_init()
    for (i=1; i<=length(s); i++) {
        c=substr(s,i,1); b=byte[c]
        if (!b) { out=out tolower(c); continue } # awk-bytes-ok: the byte table contains every non-ASCII byte
        if (b>=194 && b<=223) { n=2; v=b-192 }
        else if (b>=224 && b<=239) { n=3; v=b-224 }
        else if (b>=240 && b<=244) { n=4; v=b-240 }
        else { out=out c; continue }
        for (k=1; k<n; k++) {
            b=byte[substr(s,i+k,1)]; if (b<128 || b>191) break
            v=64*v+b-128
        }
        if (k==n) { out=out ((v in fold) ? fold[v] : substr(s,i,n)); i+=n-1 }
        else out=out c
    }
    return out
}'

# Relative links in spec files (or the files given): file, line, target, resolved from the
# repository root without its #anchor. A target in <...> runs to ">", otherwise to whitespace or
# an unbalanced ")", so a title is dropped; %20 is a space; a leading / starts at the repository
# root. Inline code, fenced blocks and comments are skipped; reference definitions (`[x]: path`)
# count when the destination looks like a path, footnotes never. URLs (`//host` too) and targets
# leaving the repository are not printed by default. --with-destinations reports links at the
# usage (not definition) line, followed by target, status, and destination including fragment.
# It keeps local anchors and emits undefined full or collapsed references with empty target and
# status "undefined". Bare brackets without a definition and task-list markers are literal text.
spec_links() { # root [--with-destinations] [file...]
    local root="$1" files=() file listed destinations=0; shift
    if [ "${1:-}" = --with-destinations ]; then destinations=1; shift; fi
    if [ "$#" -gt 0 ]; then files=("$@")
    else
        listed="$(verify_lines spec_files "$root")" || return 1
        while IFS= read -r file; do [ -z "$file" ] || files+=("$file"); done <<< "$listed"
    fi
    [ "${#files[@]}" -gt 0 ] || return 0
    # Parse ASCII Markdown delimiters and decode UTF-8 case folding explicitly in the byte locale.
    (cd "$root" && LC_ALL=C awk -v destinations="$destinations" "$SPEC_SKIP_AWK $SPEC_LINK_FOLD_AWK"'
        function norm(p,   n, a, i, k, st, out) {
            n = split(p, a, "/"); k = 0
            for (i = 1; i <= n; i++) {
                if (a[i] == "" || a[i] == ".") continue
                if (a[i] == "..") { if (k == 0) return ""; k--; continue }
                st[++k] = a[i]
            }
            out = st[1]; for (i = 2; i <= k; i++) out = out "/" st[i]
            return out
        }
        function target(s,   t, c, i, d, part) {
            sub(/^[[:space:]]+/, "", s)
            if (substr(s, 1, 1) == "<") { t = substr(s, 2); sub(/>.*/, "", t); return t } # awk-bytes-ok: remove the verified ASCII angle bracket
            # Cut at the first space by a regex over the whole string, not over one character
            # (see SPEC_ID_AWK); split(), unlike match(), leaves the caller its RSTART.
            if (split(s, part, /[[:space:]]/) > 1) s = part[1]
            t = ""; d = 0
            for (i = 1; i <= length(s); i++) {
                c = substr(s, i, 1)
                if (c == "(") d++
                else if (c == ")") { if (d == 0) break; d-- }
                t = t c  # awk-bytes-ok: t is s up to an unmatched ")", so it ends on a whole character
            }
            return t
        }
        function emit(t, file, row,   r, base, raw) {
            raw = t; r = ""
            if (t !~ /^[A-Za-z][A-Za-z+.-]*:/ && t !~ /^\/\//) {
                sub(/[#?].*/, "", t); gsub(/%20/, " ", t)
                base = (substr(t, 1, 1) == "/") ? "" : dir
                if (t != "") r = norm(base t)
                else if (destinations && raw ~ /^#/) r = file
            }
            if (destinations) print file "\037" row "\037" r "\037resolved\037" raw
            else if (r != "") print file "\037" row "\037" r
        }
        # Code spans close with a run of the same length. Return 0 for a literal backtick.
        function code_end(s, at,   rest,n) {
            rest=substr(s,at); match(rest,/^`+/); n=RLENGTH; at+=n
            rest=substr(s,at)
            while (match(rest,/`+/)) {
                if (RLENGTH==n) return at+RSTART+RLENGTH-2
                at+=RSTART+RLENGTH-1; rest=substr(s,at)
            }
            return 0
        }
        function link_punct(c) {
            return c != "" && index("!\042#$%&\047()*+,-./:;<=>?@[\\]^_`{|}~",c)
        }
        function link_close(s, start, open, close_ch, nested,   i,c,n,skip) {
            for (i=start+1; i<=length(s); i++) {
                c=substr(s,i,1)
                if (c=="\\" && link_punct(substr(s,i+1,1))) { i++; continue }
                if (nested && c=="`" && (skip=code_end(s,i))) { i=skip; continue }
                if (c==open) { if (!nested) return 0; n++ }
                if (c==close_ch) { if (!n) return i; n-- }
            }
            return 0
        }
        function unquote(s) {
            while (s ~ /^ ? ? ?>/) sub(/^ ? ? ?>[ \t]?/,"",s)
            return s
        }
        function link_definition(i,    s,j,k,label,tail,t,rest) {
            s=unquote(src[i]); sub(/^ ? ? ?([-+*]|[0-9]+[.)])[ \t]+/,"",s)
            if (s !~ /^ ? ? ?\[/) return i-1
            sub(/^ */,"",s); if (s ~ /^\[\^/) return i-1
            j=i
            while (!(k=link_close(s,1,"[","]",0)) && length(s)<4000 && src[j+1] ~ /[^[:space:]]/) {
                s=s "\n" unquote(src[++j])
            }
            if (!k || substr(s,k+1,1)!=":") return i-1
            label=link_label(substr(s,2,k-2)); if (label=="") return i-1 # awk-bytes-ok: between verified ASCII brackets
            tail=substr(s,k+2); sub(/^[[:space:]]+/,"",tail)
            if (tail=="" && src[j+1] ~ /[^[:space:]]/) { tail=unquote(src[++j]); sub(/^[[:space:]]+/,"",tail) }
            t=target(tail); if (t=="") return i-1
            rest=substr(tail,length(t)+(substr(tail,1,1)=="<" ? 3 : 1))
            sub(/^[[:space:]]+/,"",rest); sub(/[[:space:]]+$/,"",rest)
            if (rest!="" && rest !~ /^(".*"|\(.*\))$/ &&
                (substr(rest,1,1)!=sprintf("%c",39) || substr(rest,length(rest),1)!=sprintf("%c",39))) return i-1
            if (!(label in definition)) definition[label]=t
            return j
        }
        function link_scan(s, row,    i,j,k,c,next_ch,skip,text,label,raw,line,lead,explicit) {
            for (i=1; i<=length(s); i++) {
                c=substr(s,i,1)
                if (c=="\\" && link_punct(substr(s,i+1,1))) { i++; continue }
                if (c=="`" && (skip=code_end(s,i))) { i=skip; continue }
                if (c!="[" || substr(s,i+1,1)=="^") continue
                j=link_close(s,i,"[","]",1); if (!j) continue
                text=substr(s,i+1,j-i-1) # awk-bytes-ok: between verified ASCII brackets
                next_ch=substr(s,j+1,1)
                lead=substr(s,1,i-1) # awk-bytes-ok: prefix ending before the ASCII opening bracket
                if (j==i+2 && (text==" " || text=="\t" || text=="x" || text=="X") &&
                    (next_ch=="" || index(" \t\r\n",next_ch)) &&
                    lead ~ /(^|\n)[ \t]*([-+*]|[0-9]+[.)])[ \t]+$/) { i=j; continue }
                line=row+gsub(/\n/,"",lead)
                if (next_ch=="(" && (k=link_close(s,j+1,"(",")",1))) {
                    emit(target(substr(s,j+2,k-j-2)),doc,line); i=k; continue # awk-bytes-ok: between verified ASCII parentheses
                }
                explicit=(next_ch=="[" && (k=link_close(s,j+1,"[","]",0)))
                if (explicit) {
                    raw=(k==j+2 ? text : substr(s,j+2,k-j-2)); j=k # awk-bytes-ok: between verified ASCII brackets
                } else {
                    # A shortcut uses a label, not arbitrary nested link text.
                    if (link_close(s,i,"[","]",0)!=j) continue
                    raw=text
                }
                label=link_label(raw); if (label=="") continue
                if (label in definition) emit(definition[label],doc,line)
                else if (explicit) print doc "\037" line "\037\037undefined\037" label
                i=j
            }
        }
        function link_document(    i,j,k,s,label) {
            for (i=1; i<=last; i++) if (index(src[i],"[")) {
                j=link_definition(i)
                for (k=i; k<=j; k++) delete src[k]
                if (j>=i) i=j
            }
            for (i=1; i<=last; i++) if (src[i] ~ /[^[:space:]]/) {
                j=i; s=unquote(src[i])
                while (unquote(src[j+1]) ~ /[^[:space:]]/) s=s "\n" unquote(src[++j])
                if (index(s,"[")) link_scan(s,i)
                i=j
            }
            for (i in src) delete src[i]
            for (label in definition) delete definition[label]
        }
        FNR == 1 {
            if (destinations && doc!="") link_document()
            doc=FILENAME; last=0; fence=0; comment=0; fence_len=0; dir=FILENAME; sub(/[^\/]*$/, "", dir)
        }
        destinations && !comment {
            logical=unquote($0)
            if (match(logical,/^ ? ? ?(```+|~~~+)/)) {
                marker=substr(logical,1,RLENGTH); sub(/^ */,"",marker)
                if (!fence_len) { fence_len=length(marker); fence_ch=substr(marker,1,1) }
                else if (substr(marker,1,1)==fence_ch && length(marker)>=fence_len &&
                    substr(logical,RLENGTH+1) ~ /^[ \t]*$/) fence_len=0
                next
            }
            if (fence_len) next
        }
        { if (spec_skip($0)) next }
        destinations { src[FNR]=$0; last=FNR; next }
        {
            line = $0; gsub(/`[^`]*`/, "", line)
            if (match(line, /^[[:space:]]*\[[^]]+\]:[[:space:]]*/)) {
                # A footnote or a label over prose is no link: a destination looks like a path.
                t = target(substr(line, RSTART + RLENGTH))
                if (line !~ /^[[:space:]]*\[\^/ && (t ~ /[\/.]/ || substr(line, RSTART + RLENGTH, 1) == "<")) emit(t,FILENAME,FNR)
            }
            else while ((at = index(line, "](")) > 0) { line = substr(line, at + 2); emit(target(line),FILENAME,FNR) }
        }
        END { if (destinations && doc!="") link_document() }
    ' "${files[@]}")
}

# Defined items: id, title, maturity, planned change, retired (yes/no), unenforced (yes/no),
# file:line. Parts come from the architecture (or SPEC.md) parts table, its Maturity column found
# by the header; everything else from bold bullets (`- **R-01 Title** ...`), a journey file
# heading (`# J-01 Title (hypothesis)`) or a decision heading (`# D-01 Title`, or `## D-01 Title`
# as a section of architecture/decisions.md). An `Enforced by:` label anywhere in an item's block,
# sub-bullets included, decides by its own value, which runs to the end of its bullet; without
# one, a live Q or I is unenforced, and any item that says `unenforced` is.
spec_parts_projection() { # architecture file -> kind, source line, candidate, validated ID, cells
    local file="$1" expected
    verify_lf_file "$file" || return 1
    expected="$(wc -l < "$file")" || return 1
    LC_ALL=C awk -v expected="$expected" "$SPEC_SKIP_AWK $SPEC_PART_AWK"'
        function emit(kind, candidate,   n, i, cell) {
            n = spec_part_cells($0, cell)
            printf "%s\037%d\037%s\037%s", kind, NR, candidate, spec_part_id(candidate) ? candidate : ""
            for (i = 1; i <= n; i++) {
                sub(/^[ \t]*/, "", cell[i]); sub(/[ \t]*$/, "", cell[i])
                printf "\037%s", cell[i]
            }
            printf "\n"
        }
        index($0, "\037") { exit 1 }
        { if (spec_skip($0)) next }
        /^(#|##)[[:space:]]/ { parts = ($0 ~ /^##[ \t]+Parts[ \t]*$/); table = 0 }
        /^##[ \t]+Parts[ \t]*$/ { printf "section\037%d\n", NR; next }
        spec_part_header($0) && !spec_table_row { emit(parts ? "header" : "outside", ""); table = parts; next }
        table && spec_table_row { emit("row", spec_part_row_candidate($0)); next }
        { table = 0 }
        (candidate = spec_part_row_candidate($0)) != "" && parts { emit("detached", candidate) }
        END { if (NR != expected) exit 1 }
    ' "$file"
}

spec_items() { # root [--skip-invalid-journey-ids] [file...]: the spec files when none are given
    local root="$1" files=() file listed expected strict_journeys=1; shift
    # Doctor reports malformed IDs in a separate pass. Never emit them as items.
    if [ "${1:-}" = --skip-invalid-journey-ids ]; then strict_journeys=0; shift; fi
    if [ "$#" -gt 0 ]; then files=("$@")
    else
        listed="$(verify_lines spec_files "$root")" || return 1
        while IFS= read -r file; do [ -z "$file" ] || files+=("$file"); done <<< "$listed"
    fi
    for file in ${files[@]+"${files[@]}"}; do
        verify_lf_file "$root/$file" || { printf 'Invalid spec text: %s (expected non-empty LF-terminated text)\n' "$file" >&2; return 1; }
        expected="$(wc -l < "$root/$file")" || return 1
        SPEC_ITEM_FILE="$(spec_field "$file")" awk -v expected="$expected" -v strict_journeys="$strict_journeys" "$SPEC_SKIP_AWK $SPEC_BULLET_ID_AWK $SPEC_PART_AWK"'
            BEGIN { file = ENVIRON["SPEC_ITEM_FILE"] }
            function indent(s) { sub(/[^[:space:]].*/, "", s); return length(s) }
            function flags(line, id, block,   m, p, t, b, v, i, u) {
                m = ""
                if (match(line, /\((hypothesis|validated)[,)]/)) m = substr(line, RSTART + 1, RLENGTH - 2)
                p = ""
                if (match(line, /planned:[[:space:]]*[^ .;,)|]+/)) { p = substr(line, RSTART, RLENGTH); sub(/planned:[[:space:]]*/, "", p) }
                t = tolower(line); b = tolower(block)
                if (match(b, /enforced[[:space:]]+by[[:space:]]*:?/)) {
                    v = substr(b, RSTART + RLENGTH); sub(/^[[:space:]]+/, "", v)
                    if ((i = index(v, "\n")) > 0) v = substr(v, 1, i - 1)
                    u = (v ~ /unenforced/)
                } else u = (t ~ /unenforced/ || (id ~ ("^(Q|" part_id_re "[.]I)-") && t !~ /retired:/))
                return m "\037" p "\037" (t ~ /retired:/ ? "yes" : "no") "\037" (u ? "yes" : "no")
            }
            # A bullet item runs on to the next bullet, heading, table row or blank line; its deeper
            # sub-bullets (not items themselves; each starts a line of subs) count only for enforcement.
            function flush() { if (pend != "") print pend_id "\037" pend_title "\037" flags(pend, pend_id, pend " " subs) "\037" file ":" pend_nr; pend = ""; subs = ""; insub = 0 }
            { gsub(/\037/, " "); if (spec_skip($0)) { flush(); next } }
            pend != "" && $0 !~ /^[[:space:]]*$/ && $0 !~ /^[[:space:]]*([-*+]|[0-9]+\.)[[:space:]]/ && $0 !~ /^(#|\|)/ { if (insub) subs = subs " " $0; else pend = pend " " $0; next }
            pend != "" && /^[[:space:]]*([-*+]|[0-9]+\.)[[:space:]]/ && !spec_bullet_id($0) && indent($0) > pend_ind { insub = 1; subs = subs "\n" $0; next }
            { flush() }
            /^#/ { retired_list = ($0 ~ /^#+[[:space:]]+Retired[[:space:]]*$/) }
            spec_part_header($0) {
                matcol = 4; n = spec_part_cells($0, cell)
                for (i = 2; i <= n; i++) { h = cell[i]; gsub(/^[[:space:]]+|[[:space:]]+$/, "", h); if (tolower(h) == "maturity") matcol = i }
                next
            }
            (id = spec_part_row($0)) != "" {
                n = spec_part_cells($0, cell); title = cell[2]
                gsub(/^[[:space:]]+|[[:space:]]+$/, "", title); sub(/^[^[:space:]]+[[:space:]]+/, "", title)
                # Maturity and planned come from the Maturity cell (`hypothesis, planned: 012-x`), so
                # "planned:" elsewhere in the row does not mark the part.
                mc = cell[matcol ? matcol : 4]; mat = mc; gsub(/^[[:space:]]+|[[:space:]]+$/, "", mat); sub(/[,;( ].*/, "", mat)
                if (mat != "hypothesis" && mat != "validated") mat = ""
                f = flags(mc); split(f, mfl, "\037"); f = flags($0); split(f, fl, "\037")
                print id "\037" title "\037" mat "\037" mfl[2] "\037" fl[3] "\037" fl[4] "\037" file ":" NR
                next
            }
            # A part on the Retired list: `- P3 Store: retired: <where>`, only under `## Retired`.
            retired_list && (id = spec_retired_part($0)) != "" {
                title = $0; sub(/^[[:space:]]*[-*][[:space:]]+(\*\*)?[^[:space:]]+[[:space:]]+/, "", title)
                sub(/[*:].*/, "", title)
                print id "\037" title "\037\037\037yes\037no\037" file ":" NR; next
            }
            /^##?#?[[:space:]]+D-[0-9][0-9]+[[:space:]]/ {
                id = $2; title = $0; sub(/^#+[[:space:]]+D-[0-9]+[[:space:]]+/, "", title); sub(/[[:space:]]*\((hypothesis|validated|retired|planned)[^)]*\)[[:space:]]*$/, "", title)
                f = flags($0); split(f, fl, "\037")
                print id "\037" title "\037\037\037" fl[3] "\037no\037" file ":" NR; next
            }
            /^#[[:space:]]+J-[0-9][0-9]+[[:space:]]/ {
                id = $2; title = $0; sub(/^#[[:space:]]+J-[0-9]+[[:space:]]+/, "", title); sub(/[[:space:]]*\((hypothesis|validated|retired|planned)[^)]*\)[[:space:]]*$/, "", title)
                print id "\037" title "\037" flags($0) "\037" file ":" NR; next
            }
            (id = spec_bullet_id($0)) != "" {
                body = $0; sub(/^[[:space:]]*[-*][[:space:]]+\*\*/, "", body)
                if (id ~ /^J-[0-9]$/) {
                    if (!strict_journeys) next
                    print "Unsupported journey ID at " file ":" NR ": use a journey ID with two or more digits, e.g. J-01." > "/dev/stderr"
                    exit 1
                }
                title = body; sub(/^[^[:space:]*]+[[:space:]]*/, "", title); sub(/\*\*.*/, "", title)
                pend = $0; pend_id = id; pend_title = title; pend_nr = NR; pend_ind = indent($0)
            }
            END {
                if (NR != expected) { print "Incomplete spec " file ": expected " expected + 0 " lines, checked " NR; exit 1 }
                flush()
            }
        ' "$root/$file" || { printf 'Spec item reader failed: %s\n' "$file" >&2; return 1; }
    done
}

# The items of spec files, read as spec_items does: an item runs on to the next bullet, heading,
# table row or blank line (a paragraph too), so a marker that wraps is read whole. Prints
# file:line where the item starts, then its lines joined by \036. Comments and fences are skipped.
_spec_paragraphs() { # root
    local root="$1" files=() file listed
    listed="$(verify_lines spec_files "$root")" || return 1
    while IFS= read -r file; do [ -z "$file" ] || files+=("$file"); done <<< "$listed"
    [ "${#files[@]}" -gt 0 ] || return 0
    (cd "$root" && awk "$SPEC_SKIP_AWK"'
        function flush() { if (item != "") print where "\037" item; item = "" }
        FNR == 1 { flush(); fence = 0; comment = 0; file = FILENAME; gsub(/[\037\r\n]/, " ", file) }
        { gsub(/[\036\037]/, " "); if (spec_skip($0)) { flush(); next } }
        /^[[:space:]]*$/ { flush(); next }
        /^[[:space:]]*([-*+]|[0-9]+\.)[[:space:]]/ || /^(#|\|)/ { flush() }
        { line = $0; sub(/^[[:space:]]+/, "", line); if (item == "") where = file ":" FNR; item = (item == "" ? line : item "\036" line) }
        END { flush() }
    ' "${files[@]}")
}

# Shared with doctor's check for plans naming another repository.
SPEC_PLANNED_REPO_RE='^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+(#[0-9]+)?$'

# Change IDs that `planned: <change>` markers name (spec.md, Planned) in spec files, outside
# comments and fenced blocks, even a marker that wraps inside `planned:` or its code span; an
# ID without a slug ends in "-". spec_planned_at adds the file:line of the item that holds it;
# new-change.sh reserves them.
spec_planned_at() { # root
    _spec_paragraphs "$1" | LC_ALL=C awk -F '\037' -v repo="$SPEC_PLANNED_REPO_RE" "$CHANGE_ID_AWK"'{
        t = $2; gsub(/\036/, " ", t)
        # A leading _* can make mawk skip a plain marker before an emphasized one.
        # Locate the literal marker first, then include its opening emphasis.
        while (match(t, /planned[[:space:]]*:[[:space:]]*[`*_]*[[:space:]]*[A-Za-z0-9-]+/)) {
            first = RSTART
            while (first > 1 && substr(t, first - 1, 1) == "_") first--
            marker = substr(t, first, RSTART + RLENGTH - first); t = substr(t, RSTART + RLENGTH)
            m = marker; sub(/^_*planned[[:space:]]*:[[:space:]]*[`*_]*[[:space:]]*/, "", m)
            slash = (t ~ /^[._a-zA-Z0-9-]*\//)
            if (slash) {
                locator = m t
                sub(/[[:space:]`*),;:|].*$/, "", locator)
                sub(/\.$/, "", locator)
                # Underscores can also be the repository name. Remove only
                # matching emphasis around the marker or its value.
                wrap = marker
                sub(/planned[[:space:]]*:[[:space:]]*/, "", wrap)
                sub(/[[:space:]]*[A-Za-z0-9-]+$/, "", wrap)
                sub(/^.*[`*]/, "", wrap)
                if (wrap != "") sub(wrap "$", "", locator)
                if (locator ~ repo) continue
            }
            if (slash || t ~ /^_+[a-zA-Z0-9-]/) {
                # This is a malformed local name, not a trailing emphasis
                # delimiter. Keep its old number without claiming a partial ID.
                if (match(m, /^[0-9][0-9][0-9]+/) && RLENGTH <= 9)
                    print substr(m, 1, RLENGTH) "-\037" $1
            } else if (m ~ /^[0-9][0-9][0-9]+(-|$)/) {
                num = m; sub(/-.*/, "", num)
                if (length(num) <= 9) print (index(m, "-") ? m : m "-") "\037" $1
            } else if (change_key(m) != "") print m "\037" $1
            else if (match(m, /^[0-9][0-9][0-9]+/) && RLENGTH <= 9)
                print substr(m, 1, RLENGTH) "-\037" $1
        }
    }'
}
spec_planned_changes() { # root
    spec_planned_at "$1" | cut -d "$SPEC_SEP" -f1 | sort -u
}

# Paths named after a `Code:` label (`**Code**: <paths>` in a part file, `Code: <path>` in a
# topic), up to the end of its item or the next ` · **` label: kind, path, file:line. The label
# opens a line or bullet, a ` · ` field or a sentence, never mid-phrase ("Status Code:"). Kind
# "span" is a code span; "word" is a bare word holding a "/". The caller decides what is a path.
spec_code_paths() { # root
    _spec_paragraphs "$1" | awk -F '\037' '{
        t = $2
        if (!match(t, /(^|\036|[.;] |· )([-*+] )?(\*\*|`)?Code(\*\*|`)?:/)) next
        t = substr(t, RSTART + RLENGTH); gsub(/\036/, " ", t)
        if ((i = index(t, " · **")) > 0) t = substr(t, 1, i - 1)
        bare = t; gsub(/`[^`]*`/, " ", bare)
        while (match(t, /`[^`]*`/)) { print "span\037" substr(t, RSTART + 1, RLENGTH - 2) "\037" $1; t = substr(t, RSTART + RLENGTH) }
        n = split(bare, w, /[[:space:],;()]+/)
        for (i = 1; i <= n; i++) if (index(w[i], "/")) print "word\037" w[i] "\037" $1
    }'
}

# Shared lifecycle configuration. Fields belong before the first stage heading, either in
# lifecycle.md or under ## Lifecycle in the single-file form. Never infer order from prose.
# Emits tagged rows, including errors; loader keeps errors available to doctor without
# terminating its other diagnostics. Names are plain ASCII words, digits, spaces and hyphens.
spec_lifecycle() { # root
    local file="specs/product/lifecycle.md" single=0 expected
    if [ -f "$1/specs/SPEC.md" ]; then file="specs/SPEC.md"; single=1; fi
    if [ ! -f "$1/$file" ]; then printf 'order\037%s\ncustom\0370\n' "$SPEC_STAGE_DEFAULT"; return 0; fi
    verify_lf_file "$1/$file" || return 1
    expected="$(wc -l < "$1/$file")" || return 1
    LC_ALL=C awk -v source="$file" -v single="$single" -v default_order="$SPEC_STAGE_DEFAULT" -v expected="$expected" "$SPEC_SKIP_AWK $SPEC_STAGE_AWK"'
        function problem(s) { print "error\037Lifecycle: " source " " s }
        function field(name,   t, mark) {
            mark = "**" name "**:"
            t = substr($0, index($0, mark) + length(mark))
            if (index(t, mark)) problem("declares " name " more than once")
            sub(/\*\*.*/, "", t); sub(/·.*/, "", t)
            return stage_trim(t)
        }
        BEGIN { active = !single; present = !single; stage_order = default_order }
        {
            sub(/\r$/, "")
            if (spec_skip($0)) next
            line = $0
            if (single && tolower(stage_trim(line)) == "## lifecycle") {
                if (present++) problem("has more than one Lifecycle section")
                active = 1; next
            }
            if (line ~ /^##+[[:space:]]/) active = 0
            if (!active) next
            if (line ~ /^[[:space:]]*\*\*Stages\*\*/) {
                stage_custom = 1
                if (orders++) problem("declares Stages more than once")
                if (line !~ /^[[:space:]]*\*\*Stages\*\*:/) { problem("needs **Stages**: A > B > C"); stage_order = ""; next }
                stage_order = line; sub(/^[^:]*:[[:space:]]*/, "", stage_order)
                n = split(stage_order, a, ">"); order = ""
                if (!n) problem("has an empty Stages declaration")
                for (i = 1; i <= n; i++) {
                    name = stage_trim(a[i]); key = tolower(name)
                    if (name !~ /^[A-Za-z]([A-Za-z0-9 -]*[A-Za-z0-9])?$/) problem("has an invalid stage name: \"" name "\"")
                    if (key in seen) problem("has a duplicate stage: \"" name "\"")
                    seen[key] = 1; order = order (i > 1 ? ">" : "") name
                }
                stage_order = order
                next
            }
            if (index(line, "**Now**:")) { if (nows++) problem("declares Now more than once"); now = field("Now") }
            if (index(line, "**Next**:")) { if (nexts++) problem("declares Next more than once"); next_ = field("Next") }
            if (index(line, "**Next**") && !index(line, "**Next**:")) problem("needs **Next**: <stage>")
        }
        END {
            if (NR != expected) exit 1
            list = stage_order; gsub(/>/, ", ", list)
            now = stage_name(now); next_ = stage_name(next_)
            if (present && !stage_rank(now)) problem("needs '\''**Now**: <stage>'\'', one of: " list)
            if (nexts && !stage_rank(next_)) problem("has an unknown Next stage: \"" next_ "\"; stages: " list)
            if (stage_rank(now) && stage_rank(next_) && stage_rank(next_) <= stage_rank(now)) problem("needs Next to follow Now in the stage order")
            print "order\037" stage_order
            print "custom\037" (stage_custom ? 1 : 0)
            print "now\037" now
            print "next\037" next_
        }
    ' "$1/$file"
}

spec_lifecycle_load() { # root -> SPEC_STAGE_{ORDER,LIST,CUSTOM,NOW,NEXT,ERRORS}
    local rows key value seen=' ' expected=4 checked=0
    rows="$(verify_lines spec_lifecycle "$1")" || return
    [ -f "$1/specs/SPEC.md" ] || [ -f "$1/specs/product/lifecycle.md" ] || expected=2
    SPEC_STAGE_ORDER=""; SPEC_STAGE_CUSTOM=0; SPEC_STAGE_NOW=""; SPEC_STAGE_NEXT=""; SPEC_STAGE_ERRORS=""
    while IFS="$SPEC_SEP" read -r key value; do
        case "$key" in
            order|custom|now|next)
                case "$seen" in *" $key "*) return 1 ;; esac
                seen="$seen$key "; checked=$((checked + 1)) ;;
            error) ;;
            *) return 1 ;;
        esac
        case "$key" in
            order) SPEC_STAGE_ORDER="$value" ;;
            custom) SPEC_STAGE_CUSTOM="$value" ;;
            now) SPEC_STAGE_NOW="$value" ;;
            next) SPEC_STAGE_NEXT="$value" ;;
            error) SPEC_STAGE_ERRORS="${SPEC_STAGE_ERRORS}${SPEC_STAGE_ERRORS:+$'\n'}$value" ;;
        esac
    done <<< "$rows"
    if [ "$checked" -ne "$expected" ] || { [ -z "$SPEC_STAGE_ORDER" ] && [ -z "$SPEC_STAGE_ERRORS" ]; }; then
        printf 'Incomplete lifecycle inventory: expected %s fields, checked %s\n' "$expected" "$checked" >&2
        return 1
    fi
    SPEC_STAGE_LIST="${SPEC_STAGE_ORDER//>/, }"
}

spec_stage_now() { # root -> current, next; invalid configuration fails without a classification
    spec_lifecycle_load "$1" || return
    if [ -n "$SPEC_STAGE_ERRORS" ]; then printf '%s\n' "$SPEC_STAGE_ERRORS" >&2; return 1; fi
    printf '%s\037%s\n' "$SPEC_STAGE_NOW" "$SPEC_STAGE_NEXT"
}

# The caller has loaded configuration. Unknown from: markers may be source notes in old specs,
# but cannot support a successful current/later classification.
spec_stage_problems() { # stage rows on stdin
    awk -F "$SPEC_SEP" -v stage_order="$SPEC_STAGE_ORDER" -v stage_custom="$SPEC_STAGE_CUSTOM" \
        -v list="$SPEC_STAGE_LIST" "$SPEC_STAGE_AWK"'
        NF && !stage_rank($2) { print "Lifecycle: \"from: " $2 "\" in " $1 " at " $3 " names no stage; stages: " list }'
}

spec_lifecycle_require() { # root -> load configuration and reject unclassifiable data
    local problems
    spec_lifecycle_load "$1" || return
    problems="$(spec_stages "$1" | spec_stage_problems)" || return
    if [ -n "$SPEC_STAGE_ERRORS$problems" ]; then
        [ -z "$SPEC_STAGE_ERRORS" ] || printf '%s\n' "$SPEC_STAGE_ERRORS" >&2
        [ -z "$problems" ] || printf '%s\n' "$problems" >&2
        echo 'Lifecycle classification unavailable; correct the lifecycle fields/markers first.' >&2
        return 1
    fi
}

# Items marked for a later stage: id, stage (lowercased), file:line. The marker sits in a
# heading's or bullet's parenthetical (`(hypothesis, from: ga)`) or a part's Maturity cell.
spec_stages() { # root
    local root="$1" file listed
    listed="$(verify_lines spec_files "$root")" || return 1
    while IFS= read -r file; do
        [ -n "$file" ] || continue
        awk -v file="$(spec_field "$file")" "$SPEC_SKIP_AWK $SPEC_STAGE_AWK $SPEC_PART_AWK"'
            BEGIN { gsub(/[\037\r\n]/, " ", file) }
            function emit(id, text,   s) { s = stage_from(text); if (s != "") print id "\037" s "\037" file ":" NR }
            { gsub(/\037/, " "); if (spec_skip($0)) next }
            spec_part_header($0) {
                matcol = 4; n = split($0, cell, "|")
                for (i = 2; i <= n; i++) { h = cell[i]; gsub(/^[[:space:]]+|[[:space:]]+$/, "", h); if (tolower(h) == "maturity") matcol = i }
                next
            }
            (id = spec_part_row($0)) != "" {
                n = split($0, cell, "|")
                emit(id, cell[matcol ? matcol : 4]); next
            }
            /^#+[[:space:]]+[JD]-[0-9][0-9]+[[:space:]]/ { if (match($0, /\([^)]*\)[[:space:]]*$/)) emit($2, substr($0, RSTART, RLENGTH)); next }
            $0 ~ ("^[[:space:]]*[-*+][[:space:]]+\\*\\*(" part_id_re "[.][BI]|[JRQCN])-[0-9][0-9]+") {
                id = $0; sub(/^[[:space:]]*[-*+][[:space:]]+\*\*/, "", id); sub(/[[:space:]*].*/, "", id)
                rest = $0; sub(/^[^*]*\*\*[^*]*\*\*/, "", rest)
                if (match(rest, /^[[:space:]]*\([^)]*\)/)) emit(id, substr(rest, RSTART, RLENGTH))
            }
        ' "$root/$file" || return 1
    done <<< "$listed"
}

# Part file headers: file, ID (blank if none), Parent, source line, and any header error.
# Component files repeat the part ID but do not declare a Parent or Kind.
spec_part_headings() { # root
    local root="$1" path file expected component row part parent line issue id="$SPEC_PART_RE" shape
    shape="^($id)?$SPEC_SEP($id)?$SPEC_SEP([1-9][0-9]*)?${SPEC_SEP}[^[:cntrl:]]*$"
    for path in "$root"/specs/parts/*.md "$root"/specs/parts/*/*.md; do
        [ -f "$path" ] || continue
        file="${path#"$root"/}"
        case "$file" in *$'\n'*|*$'\r'*|*"$SPEC_SEP"*) return 1 ;; esac
        verify_lf_file "$path" || return 1
        expected="$(wc -l < "$path")" || return 1
        component=0; case "$file" in specs/parts/*/*) component=1 ;; esac
        # shellcheck disable=SC2016 # the single-quoted program uses awk fields
        row="$(cd "$root" && verify_lines awk -v expected="$expected" -v component="$component" \
            "$SPEC_PART_AWK $SPEC_METADATA_SKIP_AWK $SPEC_HEADER_AWK"'
            { if (metadata_skip($0)) next }
            /^#[[:space:]]/ && !heading && spec_part_candidate($2) { heading = $2; heading_line = NR }
            !section && /^##+[[:space:]]/ { section = 1 }
            !section { metadata_header($0) }
            END {
                if (NR != expected) exit 1
                part = spec_part_id(heading) ? heading : ""
                parent = header["Parent"]; line = heading_line
                if (heading && !part) error = spec_part_depth_error(heading)
                else if (fields["Parent"]) {
                    line = field_line["Parent"]
                    if (fields["Parent"] > 1) error = "Duplicate part Parent field"
                    else if (!part || component) error = "Parent belongs in a main part file header"
                    else if (parent != "" && !spec_part_id(parent))
                        error = spec_part_candidate(parent) ? spec_part_depth_error(parent) " (Parent)" : "Malformed part Parent (expected a part ID)"
                }
                if (!error && fields["Kind"]) {
                    if (fields["Kind"] > 1) error = "Duplicate part Kind field"
                    else if (!part || component) error = "Kind belongs in a main part file header"
                    else if (header["Kind"] != "tooling") error = "Unknown part Kind (use tooling or omit Kind)"
                    if (error) line = field_line["Kind"]
                }
                printf "%s\037%s\037%s\037%s\037%s\n", FILENAME, part, (error ? "" : parent), line, error
            }' "$file" && printf x)" || return 1
        row="${row%$'\n'x}"
        if [[ "$row" != "$file$SPEC_SEP"* || ! "${row#*"$SPEC_SEP"}" =~ $shape ]]; then
            printf 'Invalid part metadata row: %s\n' "$file" >&2; return 1
        fi
        IFS="$SPEC_SEP" read -r _ part parent line issue <<< "$row"
        if { [ -n "$parent$issue" ] && [ -z "$line" ]; } ||
           { [ -n "$parent" ] && { [ -z "$part" ] || [ -n "$issue" ]; }; }; then
            printf 'Invalid part metadata row: %s\n' "$file" >&2; return 1
        fi
        printf '%s\n' "$row" || return 1
    done
    return 0
}

# Part inventory and validated edges from complete item and header rows already read by the caller.
# Emits part, ID; edge, child, parent; or error, diagnostic. IDs are explicit: dots do not infer
# ancestry. A second edge from the same child is ambiguous, even if it repeats the first one.
spec_part_graph() { # items part-headings [partial]
    { printf '%s\n' "$1" | awk 'NF { print "item\037" $0 }' || return 1
      printf '%s\n' "$2" | awk 'NF { print "header\037" $0 }'; } |
    awk -F "$SPEC_SEP" -v partial="${3:-}" "$SPEC_PART_AWK"'
        function add(id) { if (!(id in known)) { known[id] = 1; order[++n] = id } }
        $1 == "item" && spec_part_id($2) {
            add($2)
            if ($6 != "yes" && partial == "") at[$2] = $8
            next
        }
        $1 == "header" {
            file = $2; child = $3
            main = (file ~ /^specs\/parts\/[^\/]+\.md$/ && child != "")
            if (main) {
                add(child)
                if (!(child in parent)) at[child] = file ":" $5
            }
            if ($6 != "") {
                print "error\037" file ":" $5 ": " $6
                if (main) bad[child] = 1
            }
            if ($4 == "") next
            if (child in parent) { bad[child] = 1; print "error\037" file ":" $5 ": Multiple Parents declared for " child; next }
            parent[child] = $4; at[child] = file ":" $5
        }
        function parent_problem(child,   p, prefix, a, hops) {
            if (!(child in parent)) {
                if ((child in at) && index(child, ".")) return "Missing Parent for " child
                return ""
            }
            p = parent[child]
            if (!(p in known) && partial == "") return "Unknown parent " p " for " child
            prefix = child
            if (sub(/[.][^.]+$/, "", prefix) && prefix == p) return ""
            # Only a malformed edge can close a loop, because matching prefixes shorten.
            for (a = p; a in parent && hops++ < n; a = parent[a])
                if (a == child) return "Part parent cycle from " child
            return "Part ID " child " must extend its Parent " p " by one numeric segment"
        }
        END {
            for (i = 1; i <= n; i++) {
                child = order[i]
                if (bad[child]) continue
                problem = parent_problem(child)
                if (problem != "") { bad[child] = 1; print "error\037" at[child] ": " problem }
            }
            for (i = 1; i <= n; i++) {
                child = order[i]; print "part\037" child
                if (!(child in parent) || bad[child] || (partial != "" && !(parent[child] in known))) continue
                for (a = child; a in parent && !bad[a]; a = parent[a]) {}
                if (!bad[a] && !index(a, ".")) print "edge\037" child "\037" parent[child]
                else if (!bad[a] && partial == "") print "error\037" at[child] ": Parent chain for " child " does not reach a top-level part"
            }
        }'
}

# Cited IDs: id, file:line, for every ID mentioned in the given files (relative to root).
spec_citations() { # root file...
    local root="$1" source_tests=0; shift
    [ "$#" -gt 0 ] || return 0
    if kit_source_mode "$root"; then source_tests=1; fi
    (cd "$root" && awk -v source_tests="$source_tests" "$SPEC_SKIP_AWK $SPEC_ID_AWK"'
        # Source tests embed whole example products. Only explicit coverage
        # comments cite the toolkit itself; spec files always use normal rules.
        source_tests && FILENAME !~ /^specs\// {
            if ($0 ~ /^[[:space:]]*# Product-Kit covers: /) spec_ids($0, FILENAME ":" FNR)
            next
        }
        FNR == 1 { fence = 0; comment = 0 }
        { if (spec_skip($0)) next; spec_ids($0, FILENAME ":" FNR) }
    ' "$@")
}

# Tracked test files (path names that look like tests), relative to root, excluding specs/.
spec_test_files() { # root
    git -C "$1" rev-parse --is-inside-work-tree >/dev/null 2>&1 || return 0
    git -C "$1" ls-files 2>/dev/null | awk '
        /^specs\// || /^\.prdkit\// || /^\.product-kit\// { next }
        {
            p = tolower($0); b = p; sub(/.*\//, "", b)
            if (p ~ /(^|\/)(tests?|__tests__|e2e)\// || b ~ /^test[_-]|_test\.|\.test\.|^tests?\.|tests?\.[a-z]+$|[._]spec\./) print
        }'
}

# Owner inbox items: line, date, who, state, words, id, kind, tags, revision, answer, problems,
# Blocks target (if valid), last line.
# State: open|processing|folded|declined|deferred|unknown|unparsed. Processing is inferred from
# owner direction or an answer field, never completion.
# An item is a `### <title>` heading followed by its meta line `*<date> · <owner|agent> ·
# <disposition>*` (words: the title; line: the heading). A heading without a meta
# line prints state "unparsed" with its title as words; so does prose outside an item, except in
# an inbox of headed items, where it is ordinary text (such as "Nothing open.").
spec_inbox() { # root
    local file="$1/specs/inbox.md" headed=0 expected
    [ -f "$file" ] || return 0
    verify_lf_file "$file" allow-empty || { echo 'Invalid text in specs/inbox.md' >&2; return 1; }
    if grep -E '^###([[:space:]]|$)' "$file" >/dev/null; then headed=1
    elif [ "$?" -ne 1 ]; then return 1; fi
    expected="$(wc -l < "$file")" || return 1
    awk -v headed="$headed" -v expected="$expected" "$SPEC_SKIP_AWK $CHANGE_ID_AWK"'
        function trim(s) { gsub(/^[[:space:]]+|[[:space:]]+$/, "", s); return s }
        function problem(s) { problems = problems (problems == "" ? "" : "; ") s }
        function flush(last,   state, stale) {
            if (!item) return
            state = want ? "unparsed" : meta_state
            # A known stale answer needs a fresh owner clarification, rather than another pass
            # at incorporating the old selection. Preserve the original answer as evidence.
            stale = answer != "" && revision ~ /^[1-9][0-9]*$/ && answer_revision ~ /^[1-9][0-9]*$/ &&
                ("r" revision != "r" answer_revision)
            if (kind == "escalation" && state ~ /^(open|processing|folded|declined|deferred)$/) {
                if (stale || answer == "") state = "open"
                else if (state == "open") state = "processing"
            } else if (state == "open" || state == "processing") {
                if (kind == "direction") {
                    if (state == "open") problem("direction belongs in processing")
                    if (answer == "") problem("direction needs an Answer")
                    state = "processing"
                } else if (stale && (who == "agent" || kind ~ /^(decision|clarification|feedback)$/)) state = "open"
                else if (state == "open" && (who == "owner" || answer != "")) state = "processing"
            }
            if (id != "" && seen[id]++) problem("duplicate ID " id)
            if (state == "open" || state == "processing" || state == "unknown") {
                if (title == "") problem("missing title")
                if (id == "") problem("missing ID")
                else if (length(id) != 15 || id !~ /^IN-[0123456789abcdef]+$/) problem("invalid ID; expected IN- followed by 12 lowercase hexadecimal characters")
                if (revision !~ /^[1-9][0-9]*$/) problem("missing or invalid Revision")
                if (kind !~ /^(decision|clarification|feedback|direction|escalation)$/) problem("missing or invalid Kind")
                if (kind == "escalation") {
                    if (fields["Blocks"] > 1) { problem("ambiguous Blocks; name one change and task"); blocks = "" }
                    else if (blocks !~ /^[a-z0-9-]+ T-?[0-9]+$/ || change_key(substr(blocks, 1, index(blocks, " ") - 1)) == "") {
                        problem("missing or invalid Blocks; name a change and task as <record> T###"); blocks = ""
                    }
                }
                if (tags == "") problem("missing Tags")
                else if (tags !~ /^[a-z][a-z0-9-]*(, [a-z][a-z0-9-]*)*$/) problem("invalid Tags; use comma-separated lowercase topics")
                if (kind == "decision" && (options < 2 || keyed != options)) problem("decision needs at least two options with stable keys")
                if (answer != "") {
                    if (!isdate(answer_date)) problem("missing or invalid Answer date")
                    if (answer_source == "") problem("missing Answer source")
                    if (answer_revision !~ /^[1-9][0-9]*$/) problem("missing or invalid Answer revision")
                    else if (revision != "" && ("r" answer_revision != "r" revision)) problem("answer revision mismatch; clarify before incorporation")
                }
            }
            print head "\037" date "\037" who "\037" state "\037" title "\037" id "\037" kind "\037" tags "\037" revision "\037" answer "\037" problems "\037" (kind == "escalation" ? blocks : "") "\037" last
            item = 0; want = 0
        }
        function start() {
            date = ""; who = ""; meta_state = "unparsed"; id = ""; kind = ""; tags = ""; revision = ""
            answer = ""; answer_date = ""; answer_source = ""; answer_revision = ""; problems = ""; blocks = ""
            options = 0; keyed = 0; answering = 0; split("", keys); split("", fields)
        }
        function add_answer(s) { s = trim(s); sub(/^>[[:space:]]?/, "", s); if (s != "") answer = answer (answer == "" ? "" : " ") s }
        function isdate(s,    y, m, d, limit) {
            if (s !~ /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9](T([01][0-9]|2[0-3]):[0-5][0-9](:[0-5][0-9])?Z?)?$/) return 0
            y = substr(s, 1, 4) + 0; m = substr(s, 6, 2) + 0; d = substr(s, 9, 2) + 0
            if (!y || m < 1 || m > 12) return 0
            limit = (m == 4 || m == 6 || m == 9 || m == 11) ? 30 : 31
            if (m == 2) limit = 28 + (y % 4 == 0 && (y % 100 != 0 || y % 400 == 0))
            return d >= 1 && d <= limit
        }
        { gsub(/[\037\t\r]/, " "); if (spec_skip($0)) next }
        /^###([[:space:]]|$)/ {
            flush(NR - 1); start(); head = NR; title = trim(substr($0, 4))
            gsub(/\t/, " ", title); want = 1; item = 1; next
        }
        /^#[[:space:]]/ || /^##[[:space:]]/ { flush(NR - 1); next }
        /^[[:space:]]*$/ { next }
        {
            line = $0; sub(/^[[:space:]]*[-*][[:space:]]+/, "", line)
            # A quoted item can appear in the body. At the metadata position, also
            # reject an unquoted item with an explicit old disposition. A date and
            # actor alone can be plain prose in a structured Answer.
            if (line ~ /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9](T[0-9][0-9]:[0-9][0-9](:[0-9][0-9])?Z?)?[[:space:]]+(owner|agent)[[:space:]]+/ &&
                (!item || line ~ /^[^[:space:]]+[[:space:]]+(owner|agent)[[:space:]]+"/ ||
                 (want && line ~ /(→|->)[[:space:]]*(open|processing|folded|declined|deferred)([:[:space:]]|$)/))) {
                unsupported = NR; exit 1
            }
            if ($0 ~ /^(\*\*Owner answer\*\*:|Owner answer[,:])/) { unsupported = NR; exit 1 }
        }
        want {
            want = 0; meta = $0
            sub(/^[[:space:]]*[*_]+/, "", meta); sub(/[*_]+[[:space:]]*$/, "", meta)
            n = split(meta, f, /[[:space:]]*(·|\|)[[:space:]]*/)
            if (n >= 2 && (f[2] == "owner" || f[2] == "agent")) {
                # Bad dates prevent age calculation, not escalation or answer checks.
                if (isdate(f[1])) date = substr(f[1], 1, 10)
                else problem("invalid inbox date")
                meta_state = "unknown"; who = f[2]
                if (n >= 3) { st = f[3]; sub(/[:[:space:]].*/, "", st); if (st ~ /^(open|processing|folded|declined|deferred)$/) meta_state = st }
            }
            next
        }
        /^#/ { next }
        {
            if (item) {
                if (match($0, /^\*\*[^*]+\*\*:/)) {
                    label = substr($0, 3, RLENGTH - 5); value = trim(substr($0, RLENGTH + 1)); answering = 0
                    if (label ~ /^(ID|Revision|Kind|Tags|Answer|Answer date|Answer source|Answer revision)$/ && fields[label]++) problem("duplicate field " label)
                    if (label == "ID") id = value
                    else if (label == "Revision") revision = value
                    else if (label == "Kind") kind = value
                    else if (label == "Blocks") { blocks = value; gsub(/[[:space:]]+/, " ", blocks); fields[label]++ }
                    else if (label == "Tags") { tags = value; gsub(/[[:space:]]*,[[:space:]]*/, ", ", tags) }
                    else if (label == "Answer") { add_answer(value); answering = 1 }
                    else if (label == "Answer date") answer_date = value
                    else if (label == "Answer source") answer_source = value
                    else if (label == "Answer revision") answer_revision = value
                } else if (answering) add_answer($0)
                if ($0 ~ /^[0-9]+\.[[:space:]]+\*\*/) {
                    options++; key = $0; sub(/^[0-9]+\.[[:space:]]+\*\*/, "", key)
                    if (key ~ /^[a-z][a-z0-9-]* — /) {
                        sub(/ .*/, "", key); keyed++
                        if (keys[key]++) problem("duplicate option key " key)
                    }
                }
                next
            }
            if (headed && line !~ /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]/) next
            print NR "\037\037\037unparsed\037" line "\037\037\037\037\037\037\037" NR
        }
        END {
            if (unsupported) print "Unsupported inbox entry at specs/inbox.md:" unsupported > "/dev/stderr"
            if (NR != expected || unsupported) exit 1
            flush(NR)
        }' "$file" || {
            echo 'Invalid specs/inbox.md: expected headed items with *<date> · <owner|agent> · <disposition>* and structured **Answer** fields (inbox-template.md).' >&2
            return 1
        }
}

# Print the checked reference for one authority entry, or a diagnostic on stderr. Only ATX
# headings outside comments and fences delimit entries; the bytes inside them are left alone.
spec_authority_ref() { # root anchor
    local file="$1/specs/authority.md" anchor="$2" entry digest="" target
    target="specs/authority.md#$anchor"
    if ! [[ "$anchor" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]]; then
        echo 'invalid authority anchor (expected a single ASCII ID)' >&2
        return 1
    fi
    if [ -L "$1/specs" ] || [ -L "$file" ] || { [ -e "$file" ] && [ ! -f "$file" ]; }; then
        echo 'specs/authority.md must be a regular file under specs/ (no symlinks)' >&2
        return 1
    fi
    [ -f "$file" ] || { echo 'missing authority file specs/authority.md' >&2; return 1; }
    review_file_without_nul "$file" 2>/dev/null ||
        { echo 'cannot read specs/authority.md as LF text' >&2; return 1; }
    if entry="$(LC_ALL=C awk -v anchor="$anchor" "$SPEC_METADATA_SKIP_AWK"'
        index($0, "\r") { problem = 12; exit }
        !metadata_skip($0) {
            h = $0; sub(/^ ? ? ?/, "", h)
            if (match(h, /^#+/) && RLENGTH <= 6 && substr(h, RLENGTH + 1) ~ /^([ \t]|$)/) {
                depth = RLENGTH
                if (level && depth <= level) level = 0
                h = substr(h, depth + 1)
                sub(/[ \t]+#+[ \t]*$/, "", h)
                gsub(/^[ \t]+|[ \t]+$/, "", h)
                if ("x" h == "x" anchor) {
                    if (++found > 1) { problem = 11; exit }
                    level = depth
                }
            }
        }
        level { print }
        END { if (problem) exit problem; if (!found) exit 10 }
    ' "$file" 2>/dev/null)"; then
        # awk prints each line; substitution strips all trailing LF bytes. Put exactly one back.
        if command -v sha256sum >/dev/null 2>&1; then
            digest="$(printf '%s\n' "$entry" | sha256sum 2>/dev/null)" || digest=""
        elif command -v shasum >/dev/null 2>&1; then
            digest="$(printf '%s\n' "$entry" | shasum -a 256 2>/dev/null)" || digest=""
        fi
        digest="${digest%%[[:space:]]*}"
        if [[ "$digest" =~ ^[0-9a-f]{64}$ ]]; then
            printf 'ref=%s@%s\n' "$target" "${digest:0:12}"
            return
        fi
        echo 'could not compute SHA-256 (requires sha256sum or shasum)' >&2
    else
        case "$?" in
            10) printf 'missing authority anchor %s\n' "$target" >&2 ;;
            11) printf 'duplicate authority anchor %s\n' "$target" >&2 ;;
            *) echo 'cannot read specs/authority.md as LF text' >&2 ;;
        esac
    fi
    return 1
}

# Records: line, type, name, owner, scope, env, rev, date, until, check, reason. A line that
# is not a valid record prints type INVALID and the problem as its reason.
spec_records() { # root
    local root="$1" file="$1/specs/records.md" expected rows row line type reason checked error
    local ref_format='^ref=specs/authority\.md#([A-Za-z0-9][A-Za-z0-9._-]*)@[0-9a-f]{12}$'
    [ -f "$file" ] || return 0
    verify_lf_file "$file" allow-empty || { echo 'Invalid text in specs/records.md' >&2; return 1; }
    expected="$(wc -l < "$file")" || return 1
    rows="$(awk -v expected="$expected" "$SPEC_SKIP_AWK $SPEC_RECORD_ROW_AWK"'
        function bad(why) { print NR "\037INVALID\037\037\037\037\037\037\037\037\037" why; }
        { gsub(/\037/, " "); if (spec_skip($0)) next }
        /^[[:space:]]*$/ || /^#/ { next }
        {
            error = spec_record_row($0, row)
            if (error != "") { bad(error); next }
            print NR "\037" row["type"] "\037" row["name"] "\037" row["owner"] "\037" row["scope"] "\037" row["env"] \
                "\037" row["rev"] "\037" row["date"] "\037" row["until"] "\037" row["check"] "\037" row["reason"]
        }
        END { if (NR != expected) exit 1 }' "$file")" || return 1
    while IFS= read -r row; do
        [ -n "$row" ] || continue
        IFS="$SPEC_SEP" read -r line type _ _ _ _ _ _ _ _ reason <<< "$row"
        error=""
        case "$type:$reason" in
            HOLD:ref=*|WAIVER:ref=*)
                if ! [[ "$reason" =~ $ref_format ]]; then
                    error='invalid authority reference (expected ref=specs/authority.md#<anchor>@<12 lowercase hex digits>)'
                elif ! checked="$(spec_authority_ref "$root" "${BASH_REMATCH[1]}" 2>&1)"; then
                    error="${checked:-authority reference could not be verified}"
                elif [ "$checked" != "$reason" ]; then
                    error="authority digest mismatch for ${reason#ref=}"
                fi ;;
        esac
        if [ -n "$error" ]; then
            printf '%s\037INVALID\037\037\037\037\037\037\037\037\037%s\n' "$line" "$error" || return 1
        else
            printf '%s\n' "$row" || return 1
        fi
    done <<< "$rows"
}

# Open changes: id, title, opened, step, waiting on, next, parent, acceptance total, passed,
# failed or blocked, highest attempts, stalled items (not passed, and attempts >= 3 or BLOCKED;
# comma-separated), Waiting on and Next field status. Focus also flags records
# that may need the full readers even when they are not the requested change.
spec_changes() { # root [current checkout] [scope]
    local root="$1" path expected name
    for path in "$root"/specs/changes/*.md; do
        [ -f "$path" ] || continue
        if [ "$root" != "${2:-$root}" ]; then
            name="${path##*/}"
            # A local copy shadows the sibling even when the latter is unreadable.
            [ ! -f "$2/specs/changes/$name" ] || continue
            if [ "${3:-}" = references ]; then
                # Doctor resolves explicit inbox links across checkouts but does
                # not diagnose another checkout's record contents or Waiting on.
                is_change_id "${name%.md}" || continue
                printf '%s\n' "${name%.md}" || return 1
                continue
            fi
        fi
        verify_lf_file "$path" || { printf 'Invalid change record text: %s\n' "$path" >&2; return 1; }
        expected="$(wc -l < "$path")" || return 1
        awk -v expected="$expected" -v id="$(spec_field "$(basename "$path" .md)")" -v scope="${3:-}" \
            "$SPEC_SKIP_AWK $SPEC_CHANGE_PARENT_AWK $SPEC_SPECIFIED_LINES_AWK"'
            BEGIN { gsub(/[\037\r\n]/, " ", id) }
            function trim(s) { gsub(/^[[:space:]]+|[[:space:]]+$/, "", s); return s }
            function field(line, name,   v) {
                v = line; sub("^.*\\*\\*" name "\\*\\*:[[:space:]]*", "", v); sub(/[[:space:]]+·.*/, "", v); return trim(v)
            }
            function presence(n,v) { return !n ? "missing" : n>1 ? "duplicate" : v=="" ? "blank" : "present" }
            scope == "focus" {
                # Ambiguity reports use the same literal Step override as status.
                specified_line($0)
                # Duplicate headers fail status. Count even examples and inline
                # fields here; only the full metadata reader decides validity.
                s = $0
                parts += gsub(/\*\*Parts\*\*:/, "", s)
                journeys += gsub(/\*\*Journeys\*\*:/, "", s)
                tags += gsub(/\*\*Tags\*\*:/, "", s)
                if (index($0, "(P")) assignment = 1
                # Row encoding can change Markdown visibility. In that case
                # defer the whole record to the unmodified progress reader.
                if (index($0, "\037")) checkpoint = 1
            }
            {
                gsub(/\037/, " "); sub(/\r$/, "")
                # Only visible Markdown can declare a parent. Inline comments
                # in State values are literal field text, as before.
                raw = $0
                if (spec_skip($0)) next
                # Match visible keys, including words split by inline comments.
                if (scope == "focus" && /^\*\*(Outcome|No-progress changes|Progress limit)\*\*:/) checkpoint = 1
                $0 = change_without_tags($0)
                if (sec == "State" && raw ~ /^\*\*(Step|Waiting on|Next)\*\*:/) $0 = raw
            }
            FNR == 1 && /^# / { title = $0; sub(/^#[[:space:]]+(Change:[[:space:]]*)?/, "", title) }
            /\*\*Opened\*\*:/ { opened = field($0, "Opened") }
            # Legacy status also shows a numbered parent on its own line
            # below the header. Never override an actual or ambiguous header.
            tag_section && /^\*\*Parent\*\*:/ {
                note = $0; sub(/^\*\*Parent\*\*:/, "", note); note = trim(note)
                if (change_key(note) ~ /^[0-9]+$/) { note_parent = note; note_count++ }
            }
            /^\*\*Step\*\*:/ { step = field($0, "Step") }
            sec == "State" && /^\*\*Waiting on\*\*:/ { nw++; waiting = field($0, "Waiting on") }
            sec == "State" && /^\*\*Next\*\*:/ { nn++; nxt = field($0, "Next") }
            /^# / { sec = ""; next }
            /^## / { sec = $0; sub(/^##[[:space:]]+/, "", sec); sec = trim(sec); next }
            sec == "Acceptance" && /^\|/ {
                n = split($0, c, "|"); item = trim(c[2])
                if (item == "" || item == "Item" || item ~ /^-+$/) next
                att = trim(c[5]) + 0; res = toupper(trim(c[6]))
                total++; if (res == "PASS" || res == "NOT_APPLICABLE") passed++
                if (res == "FAIL" || res == "BLOCKED") failed++
                if (att > maxatt) maxatt = att
                if (res != "PASS" && res != "NOT_APPLICABLE" && (att >= 3 || res == "BLOCKED"))
                    stalled = stalled (stalled == "" ? "" : ",") item
            }
            END {
                if (NR != expected) exit 1
                parent = change_parent()
                if (fields["Parent"] == 1 && header["Parent"] == "none") parent = "none"
                if (note_count == 1 && (!fields["Parent"] || parent == "none")) parent = note_parent
                gsub(/\t/, " ", title); gsub(/\t/, " ", waiting); gsub(/\t/, " ", nxt)
                if (scope == "focus") {
                    if (specified_tasks() != "-") step = "specified"
                    checks = "\037" (parts > 1 || journeys > 1 || tags > 1 ? "header" : "") \
                        (assignment ? "part" : "") (checkpoint ? "progress" : "")
                }
                print id "\037" title "\037" opened "\037" step "\037" (nw==1 ? waiting : "") "\037" (nn==1 ? nxt : "") "\037" parent "\037" total + 0 "\037" passed + 0 "\037" failed + 0 "\037" maxatt + 0 "\037" stalled "\037" presence(nw,waiting) "\037" presence(nn,nxt) checks
            }' "$path" || { printf 'Change record reader failed: %s (expected %s lines)\n' "$path" "$expected" >&2; return 1; }
    done
    return 0
}

# Optional change metadata. Only doctor receives legacy duplicate-field diagnostics as rows.
# Header-only mode emits no task rows (for bounds and close). Create checks only Tags.
# task, part (empty for unassigned), checked (0/1), source line, issue (malformed/outside);
# tags, normalized value, source line, issue. Status also emits the open task count
# for specified records and the optional feature-status row. Decision emits source
# locations and task keys, never untrusted prose; decision-visible takes visibility
# already projected by record_signals. Link and feature select only their own rows.
# Readiness takes the same projected input and emits each section boundary, naming only
# Intent and Spec edits, for doctor's decision-readiness advice.
# Scope emits the explicit field values for topology validation. Carrier adds the Delivery and
# Lenses fields and each task row's text after its part, for an external carrier record.
spec_change_metadata() { # file [tags|status|create|scope|carrier|decision|decision-visible|readiness|link|feature]
    local file="$1" expected rows mode="${2:-}" kind label line projection=false
    verify_lf_file "$file" || return 1
    expected="$(wc -l < "$file")" || return 1
    case "$mode" in
        decision|decision-visible|readiness|link|feature) projection=true ;;
        status) if LC_ALL=C grep -Eq 'Feature status|Delivery paths' "$file"; then projection=true; fi ;;
    esac
    # shellcheck disable=SC2016 # the single-quoted program uses awk fields
    rows="$(verify_lines awk -v expected="$expected" -v mode="$mode" -v projection="$projection" \
        "$SPEC_METADATA_SKIP_AWK $SPEC_HEADER_AWK $SPEC_CHANGE_TASK_AWK $SPEC_SPECIFIED_LINES_AWK
        $SPEC_PART_AWK $SPEC_HEADING_AWK $SPEC_DECISION_AWK"'
        function tag_list(value,   a, i, n, tag, out) {
            n = split(value, a, ",")
            for (i = 1; i <= n; i++) {
                tag = metadata_trim(a[i])
                if (tag !~ /^[abcdefghijklmnopqrstuvwxyz0123456789 _.-]+$/) return ""
                out = out (i > 1 ? ", " : "") tag
            }
            return out
        }
        {
            if (mode == "status" || projection == "true") specified_line($0)
            if (projection == "true")
                decision_scan(mode ~ /^(decision-visible|readiness)$/ ? $0 : metadata_visible($0))
            if (mode ~ /^(decision|decision-visible|readiness|feature|link)$/ || metadata_skip($0)) next
        }
        /^##+[[:space:]]/ {
            if (!section) {
                section = 1
                if (fields["Parts"] == 1) change_task_scope(header["Parts"], scoped)
            }
            if ($0 ~ /^##[[:space:]]/) tasks = (metadata_trim(substr($0, 3)) == "Tasks")
            next
        }
        !section { metadata_header($0); next }
        (mode == "" || mode == "status" || mode == "carrier") && tasks && change_task($0) {
            change_task_fields($0, scoped, task)
            body = task["body"]; gsub(/\037/, " ", body)
            print "task\037" task["part"] "\037" (task["checked"] ? 1 : 0) "\037" NR "\037" task["issue"] \
                (mode == "carrier" ? "\037" body : "")
        }
        END {
            if (NR != expected) exit 1
            if (projection == "true" && mode !~ /^(link|readiness)$/) decision_status(specified_tasks())
            if (mode ~ /^(decision|decision-visible|readiness|feature|link)$/) exit
            if (mode == "status" && (open = specified_tasks()) != "-") print "specified\037" open
            n = split(mode == "create" ? "Tags" : mode == "carrier" ? "Parts Journeys Delivery Lenses Tags" : \
                "Parts Journeys Tags", labels, " ")
            for (i = 1; i <= n; i++) {
                label = labels[i]
                if (fields[label] > 1) print "duplicate\037" label "\037" field_line[label]
                else if ((mode == "scope" || mode == "carrier") && label != "Tags" && fields[label] == 1)
                    print "scope\037" label "\037" header[label]
            }
            value = header["Tags"]; tags = tag_list(value)
            issue = value != "" && tags == "" ? "Malformed Tags (use comma-separated lowercase letters, digits, spaces, hyphens, underscores or periods)" : ""
            print "tags\037" (issue == "" ? tags : "") "\037" field_line["Tags"] "\037" issue
        }' "$file")" || return 1
    case "$mode" in
        decision|decision-visible|readiness|feature|link)
            [ -z "$rows" ] || printf '%s\n' "$rows"
            return $? ;;
    esac
    if [ -n "$mode" ] && [ "$mode" != scope ] && [ "$mode" != carrier ]; then
        while IFS="$SPEC_SEP" read -r kind label line; do
            if [ "$kind" = duplicate ]; then
                printf '%s:%s: Duplicate %s field\n' "$file" "$line" "$label" >&2; return 1
            fi
        done <<< "$rows"
    fi
    case "${rows##*$'\n'}" in "tags$SPEC_SEP"*"$SPEC_SEP"*"$SPEC_SEP"*) ;; *) return 1 ;; esac
    printf '%s\n' "$rows"
}

spec_change_progress() { # file [required=true] [advisories] -> outcome, milestone, critical path, allocation, progress,
    # selection, no-progress count (number|null), limit (number|null), count signal.
    # Project recorded State only; no inference from acceptance, PR totals or dates in prose.
    local file="$1" expected=0
    if [ "$file" != /dev/null ]; then
        [ -f "$file" ] && verify_lf_file "$file" || return 1
        expected="$(wc -l < "$file")" || return 1
    fi
    awk -v expected="$expected" -v required="${2:-false}" -v report="${3:-}" "$SPEC_SKIP_AWK"'
        function trim(s) { gsub(/^[[:space:]]+|[[:space:]]+$/, "", s); return s }
        function uint(s) { return s ~ /^(0|[1-9][0-9]*)$/ }
        # Compare decimal strings without machine-integer overflow or floating-point rounding.
        function reached(a, b) { return length(a) > length(b) || (length(a) == length(b) && "x" a >= "x" b) }
        { if (spec_skip($0)) next }
        /^## / { sec = $0; block = 0; next }
        sec == "## State" && /^### / {
            block = ($0 == "### Outcome checkpoint")
            if (block) blocks++
            next
        }
        sec == "## State" && /^\*\*[^*]+\*\*:/ {
            key = $0; sub(/^\*\*/, "", key); sub(/\*\*:.*/, "", key)
            if (key !~ /^(Outcome|Milestone|Critical path|Allocation|Progress|Selection|No-progress changes|Progress limit)$/) next
            value = $0; sub(/^\*\*[^*]+\*\*:[[:space:]]*/, "", value)
            gsub(/\037/, " ", value)
            data[block, key] = trim(value)
            counts[block, key]++
            if (!block) outside = 1
        }
        END {
            if (NR != expected) exit 1
            unscoped = counts[0, "No-progress changes"] || counts[0, "Progress limit"] ||
                (counts[0, "Outcome"] && counts[0, "Milestone"] &&
                 (counts[0, "Critical path"] || counts[0, "Allocation"] || counts[0, "Progress"] || counts[0, "Selection"]))
            if (report == "advisories") {
                if (outside) print "Checkpoint keys outside ### Outcome checkpoint in State; " \
                    (blocks ? "unscoped keys are ignored" : "ordinary State text is not a programme checkpoint")
                exit
            }
            if (!blocks && unscoped) exit 2
            if (!blocks && required != "true") exit
            n = split("Outcome|Milestone|Critical path|Allocation|Progress|Selection|No-progress changes|Progress limit", keys, "|")
            for (i = 1; i <= n; i++) {
                key = keys[i]; seen[key] = counts[1, key]
                # A referenced parent without a checkpoint remains unknown, not generic prose.
                values[key] = data[1, key]
                if (seen[key] > 1) invalid = 1
            }
            if (blocks > 1) invalid = 1
            count = values["No-progress changes"]; limit = seen["Progress limit"] ? values["Progress limit"] : "3"
            if (seen["No-progress changes"] && count != "unknown" && !uint(count)) invalid = 1
            if (!uint(limit) || limit == "0") invalid = 1
            signal = "unknown"
            if (invalid) signal = "invalid"
            else if (uint(count)) signal = reached(count, limit) ? "reassess" : "below-limit"
            if (!uint(count) || seen["No-progress changes"] > 1) count = "null"
            if (!uint(limit) || limit == "0" || seen["Progress limit"] > 1) limit = "null"
            print values["Outcome"] "\037" values["Milestone"] "\037" values["Critical path"] "\037" values["Allocation"] "\037" values["Progress"] "\037" values["Selection"] "\037" count "\037" limit "\037" signal
        }' "$file" || {
            printf '%s: expected programme checkpoint fields under ### Outcome checkpoint in ## State\n' "$file" >&2
            return 1
        }
}

# Checkouts that can hold open change records, as path, branch and location (relative to root,
# "." for root itself): root first, then every other registered worktree whose directory exists
# (new-change.sh creates the record in one). Local git metadata only.
spec_worktrees() { # root -> Git porcelain, checked before exposing any rows
    local input
    input="$(verify_lines git -C "$1" worktree list --porcelain && printf x)" || return 1
    case "$input" in worktree\ *$'\n\nx') ;; *) echo 'Incomplete Git worktree inventory' >&2; return 1 ;; esac
    printf '%s' "${input%x}" | LC_ALL=C awk '
        /^worktree / { if (open || length($0) == 9 || substr($0,10,1) == "\"") bad=1; open=1; expected++; next }
        /^HEAD [0-9a-f]+$/ { if (!open || head || (length($2) != 40 && length($2) != 64)) bad=1; head=1; next }
        /^bare$/ { if (!open || head) bad=1; head=kind=1; next }
        /^branch refs\/heads\/.+|^detached$/ { if (!head || kind) bad=1; kind=1; next }
        /^$/ { if (!open || !head || !kind) bad=1; open=head=kind=0; checked++; next }
        !open || !/^(locked( |$)|prunable( |$))/ { bad=1 }
        END {
            if (bad || open || !expected || checked != expected) exit 1
        }' || { echo 'Invalid or incomplete Git worktree records' >&2; return 1; }
    printf '%s' "${input%x}"
}

spec_checkouts() { # root [checkout to skip sibling discovery]
    local root="$1" top line path="" branch="" real rows
    case "$root" in *"$SPEC_SEP"*|*$'\n'*|*$'\r'*) printf 'Cannot read status rows from a checkout path containing a record separator\n' >&2; return 1 ;; esac
    if ! git -C "$root" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
        printf '%s\037\037.\n' "$root"
        return
    fi
    branch="$(git -C "$root" symbolic-ref --quiet HEAD 2>/dev/null)" || { [ "$?" -eq 1 ] || return 1; }
    branch="${branch#refs/heads/}"
    if [ "${2:-}" = checkout ]; then
        printf '%s\037%s\037.\n' "$root" "$branch"
        return
    fi
    top="$(CDPATH="" cd "$root" && pwd -P)" || return 1
    rows="$(spec_worktrees "$root")" || return 1
    printf '%s\037%s\037.\n' "$root" "$branch"
    while IFS= read -r line; do
        case "$line" in
            "worktree "*) path="${line#worktree }"; branch="" ;;
            "branch refs/heads/"*) branch="${line#branch refs/heads/}" ;;
            "")
                real=""
                [ -z "$path" ] || [ ! -d "$path" ] || real="$(CDPATH="" cd "$path" && pwd -P)" || return 1
                if [ -n "$real" ] && [ "$real" != "$top" ]; then
                    case "$real" in *"$SPEC_SEP"*|*$'\n'*|*$'\r'*) printf 'Cannot read status rows from a checkout path containing a record separator\n' >&2; return 1 ;; esac
                    printf '%s\037%s\037%s\n' "$real" "$branch" "${real#"$top"/}"
                fi
                path="" ;;
        esac
    done <<< "$rows"$'\n'
    return 0
}

# Unlike loose numbering claims, these rows come from the validated folded log.
_spec_closed_ids() {
    LC_ALL=C sed -n -e 's/^- [0-9-]* \([a-z0-9-][a-z0-9-]*\):.*/\1/p'
}

# Current records win. For sibling-only IDs, prefer the branch named after
# the change. In references mode sibling rows contain just ID and location.
spec_open_changes() ( # root, validated archive log index [overview|checkout|references|focus] [checked inventory]
    local root="$1" path branch loc row checkouts changes
    set -o pipefail
    # A worktree branched before a close may still carry the record: the current log and
    # archive have the final word. Doctor checks for a conflicting record in the current checkout.
    if [ "$#" -ge 4 ]; then checkouts="$4"
    else checkouts="$(verify_lines spec_checkouts "$root" "${3:-overview}")" || return 1; fi
    [ -n "$checkouts" ] || return 1
    {
        # Folded history can exceed argv limits. Feed one field per close before
        # the multi-field open rows and do exact lookups in the same awk process.
        spec_log_entries "$root" | _spec_closed_ids || return 1
        while IFS="$SPEC_SEP" read -r path branch loc; do
            [ -n "$path" ] || continue
            changes="$(verify_lines spec_changes "$path" "$root" "${3:-overview}")" || return 1
            while IFS= read -r row; do
                [ -n "$row" ] || continue
                if spec_archive_log_covers "$2" "${row%%"$SPEC_SEP"*}"; then continue; fi
                printf '%s\037%s\037%s\n' "$row" "$loc" "$([ "${row%%"$SPEC_SEP"*}" = "$branch" ] && echo 1 || echo 0)"
            done <<< "$changes"
        done <<< "$checkouts"
    } | awk -F '\037' 'NF == 1 { closed[$1] = 1; next }
        NF {
            own = $NF; r = $0; sub("\037[01]$", "", r)
            if ($(NF - 1) != "." && $1 in closed) next
            if (!($1 in row)) order[++n] = $1
            else if (!own || mine[$1]) next
            row[$1] = r; mine[$1] = own
        }
        END { for (i = 1; i <= n; i++) print row[order[i]] }'
)

# The default integration branch: origin/HEAD, else a local main or master; blank without one.
spec_default_branch() { # root
    local base candidate
    base="$(git -C "$1" symbolic-ref --quiet --short refs/remotes/origin/HEAD 2>/dev/null)" ||
        { [ "$?" -eq 1 ] || return 1; }
    for candidate in main master; do
        [ -n "$base" ] && break
        if git -C "$1" show-ref --verify --quiet "refs/heads/$candidate"; then base="$candidate"
        elif [ "$?" -ne 1 ]; then return 1; fi
    done
    printf '%s\n' "$base"
}

# The local integration selector is independent of origin and hosted policy.
# Output canonical ref and pinned commit, tab separated; 2 means no local default.
spec_local_integration() (
    local root="$1" branch="${2:-}" ref oid
    local candidates=(main master)
    case "$branch" in
        refs/heads/*) candidates=("${branch#refs/heads/}") ;;
        refs/*) return 1 ;;
        ?*) candidates=("$branch") ;;
    esac
    spec_objects_local "$root" || return 1
    # shellcheck disable=SC2030 # local-only settings are intentionally scoped to the subshell.
    export GIT_NO_REPLACE_OBJECTS=1 GIT_NO_LAZY_FETCH=1 GIT_ALLOW_PROTOCOL=""
    cd "$root" || return 1
    for branch in "${candidates[@]}"; do
        ref="refs/heads/$branch"
        git check-ref-format "$ref" || return 1
        # A non-symbolic or absent ref (including a namespace) exits 1;
        # a malformed or unreadable ref errors even when show-ref reports it missing.
        if git symbolic-ref --quiet "$ref" >/dev/null 2>&1; then return 1
        elif [ "$?" -ne 1 ]; then return 1; fi
        if git show-ref --verify --quiet "$ref"; then
            oid="$(git rev-parse --verify "$ref^{commit}")" || return 1
            printf '%s\t%s\n' "$ref" "$oid"
            return
        elif [ "$?" -ne 1 ]; then return 1; fi
    done
    return 2
)

# Unicode White_Space in UTF-8; use in the C byte locale on BSD and older awk.
SPEC_REVIEW_SPACES_AWK='function spaces(s) {
    gsub(/[[:space:]]|\302[\205\240]|\341\232\200|\342\200[\200-\212\250\251\257]|\342\201\237|\343\200\200/, " ", s)
    return s
}'

SPEC_REVIEW_KEY_LABEL_AWK='function key_label(s) {
    gsub(/`/, "", s)
    gsub(/\305\277/, "s", s)
    s=tolower(spaces(s))
    sub(/^ *([-+*] *|[0-9]+[.)] *)/, "", s)
    sub(/^[ *_]+/, "", s)
    return s
}'

# Validate the whole raw config before emitting policy. Blank prefix lines preserve
# assignment line numbers. An absent level-two Configuration heading emits no policy.
# The optional routing files identify attempted review labels even if the
# section is invalid; it never supplies accepted policy.
spec_review_config_section() {
    LC_ALL=C awk -v diagnostic="${1:-/dev/stderr}" -v routing="${2:-}" -v layers="${3:-}" \
        "$SPEC_REVIEW_SPACES_AWK$SPEC_REVIEW_KEY_LABEL_AWK"'
        # Only the underline check exempts examples. Raw ATX duplicate and marker
        # checks below still see every line, including examples.
        function underline_check(s,   tail,mark,at) {
            if (fence != "") {
                tail=s; sub(/[ \t]+$/, "", tail)
                if (index(tail,fence)==1 && (tail ~ /^`+$/ || tail ~ /^~+$/)) fence=""
                return
            }
            if (!comment && match(s,/^```+|^~~~+/)) {
                mark=substr(s,1,RLENGTH); tail=substr(s,RLENGTH+1)
                if (substr(mark,1,1)=="~" || !index(tail,"`")) { fence=mark; return }
            }
            if (!comment && !underline && nonblank && s ~ /^(=+|-+)[ \t]*$/) underline=NR
            # Comments may open inline or close and reopen on the same line.
            # A literal opener in indented code, an escape or a code span must
            # not hide a later visible underline.
            if (!comment && s ~ /^[ \t]/) return
            while (length(s)) {
                if (comment) {
                    at=index(s,"-->"); if (!at) return
                    comment=0; s=substr(s,at+3)
                } else {
                    if (!match(s,/<!--|\\.|`+/)) return
                    mark=substr(s,RSTART,RLENGTH); s=substr(s,RSTART+RLENGTH)
                    if (mark=="<!--") comment=1
                    else if (substr(mark,1,1)=="`") {
                        tail=s
                        while (match(tail,/`+/)) {
                            at=RLENGTH; tail=substr(tail,RSTART+RLENGTH)
                            if (at==length(mark)) { s=tail; break }
                        }
                    }
                }
            }
        }
        # Routed keys share one grammar: the key, any emphasis or spaces key_label
        # leaves, then a boundary. A longer key such as key_notes stays distinct.
        function review_key(label, key, boundary) {
            return label ~ ("^" key "[ *_]*(" boundary "|$)")
        }
        function scan(raw,n,   s,title,level,in_example,is_config,label) {
            # Legacy mawk can collapse adjacent optional spaces to just one.
            s=raw; sub(/\r$/, "", s); sub(/^(   |  | )/, "", s)
            in_example=(fence != "" || comment)
            underline_check(s)
            nonblank=(spaces(raw) ~ /[^[:space:]]/)
            if (match(s,/^#+/) && RLENGTH<=6 && substr(s,RLENGTH+1) ~ /^([ \t]|$)/) {
                level=RLENGTH; title=substr(s,level+1)
            }
            if (level) {
                title=spaces(title)
                sub(/[[:space:]]+$/, "", title); sub(/#+$/, "", title)
                gsub(/^[[:space:]]+|[[:space:]]+$/, "", title)
                if (tolower(title)=="configuration") {
                    is_config=1
                    if (!first) first=n; else if (!duplicate) duplicate=n
                    if (level==2 && !start) start=n
                }
                if (start && !stop && n>start && level<=2) stop=n
            }
            if (!stop && !marker) {
                s=spaces(raw)
                if (s ~ /<!--|-->/ || s ~ /^[[:space:]]*(```|~~~)/) marker=n
            }
            if (start && !stop && n>start) body[n]=raw
            if (routing != "" || layers != "") {
                if (is_config) candidate=1
                else if (level && level<=2 && !in_example) candidate=0
                if (!in_example && s ~ /^(=+|-+)[ \t]*$/ &&
                    tolower(previous) ~ /^ *configuration *$/) candidate=1
                previous=spaces(raw)
                if (candidate) {
                    label=key_label(raw)
                    if (routing != "" && review_key(label, "review-path-policy", "[:=]")) print n > routing
                    # Route the layer key even when its assignment delimiter is missing.
                    if (layers != "" && review_key(label, "review-layer-floors", "[[:space:]:=]")) print n > layers
                }
            }
        }
        { scan($0,NR) }
        END {
            if (underline) {
                print "config.md line " underline ": underlined headings are unsupported; use #/## headings" > diagnostic; exit 1
            }
            if (duplicate) {
                print "Duplicate Configuration headings at config.md lines " first " and " duplicate > diagnostic; exit 1
            }
            if (!start) exit
            if (marker) {
                print "config.md line " marker ": comments and fenced blocks are not allowed before or within the policy section" > diagnostic; exit 1
            }
            for (i=1;i<(stop ? stop : NR+1);i++) print body[i]
        }'
}

# Full remote-tracking names from one committed configuration; read by both review
# and the local-only allocation/close preflight. Configuration is literal, not patterns.
spec_configured_integration_refs() {
    local configured candidate
    configured="$(awk '
        /^- review-integration-branches:/ {
            n++; value = $0; sub(/^- review-integration-branches:[[:space:]]*/, "", value)
        }
        END { if (n == 1) { gsub(/,/, " ", value); print value } }')" || return 1
    while IFS= read -r candidate; do
        [ -n "$candidate" ] || continue
        case "$candidate" in refs/remotes/*) ;; *) candidate="refs/remotes/$candidate" ;; esac
        git check-ref-format "$candidate" >/dev/null 2>&1 || continue
        printf '%s\n' "$candidate" || return 1
    done < <(printf '%s\n' "$configured" | tr ' \t\r' '\n')
}

# The trusted integration refs: origin/HEAD's target (a full refs/remotes/ name, always first),
# then each ref named by `review-integration-branches` in the committed config at that target,
# never the worktree's own. One full ref per line; blank when origin/HEAD does not resolve to a
# commit, in which case nothing is trusted.
spec_trusted_refs() { # root [--tips | --policy-errors FILE | --at <frozen-default-ref> <commit>]
    local root="$1" default sha policy configured candidate tip seen diagnostic=/dev/null
    if [ "${2:-}" = --policy-errors ]; then diagnostic="$3"; fi
    if [ "${2:-}" = --at ]; then
        default="$3"; sha="$4"
    else
        default="$(git -C "$root" symbolic-ref --quiet refs/remotes/origin/HEAD 2>/dev/null || true)"
        case "$default" in refs/remotes/*) ;; *) return 0 ;; esac
        sha="$(git -C "$root" rev-parse --verify --quiet "$default^{commit}" || true)"
        [ -n "$sha" ] || return 0
    fi
    if [ "${2:-}" = --tips ]; then printf '%s\t%s\n' "$default" "$sha"; else printf '%s\n' "$default"; fi
    seen="$default"
    if [ "${2:-}" = --at ]; then
        policy="$(_spec_trusted_integration_policy "$root" "$sha")" || return 1
    else
        policy="$(_spec_trusted_integration_policy "$root" "$sha" 2>/dev/null)" || policy=""
    fi
    if ! policy="$(spec_review_config_section "$diagnostic" <<< "$policy")"; then
        case "${2:-}" in --policy-errors|--at) return 1 ;; *) return 0 ;; esac
    fi
    configured="$(spec_configured_integration_refs <<< "$policy")" || return 1
    while IFS= read -r candidate; do
        [ -n "$candidate" ] || continue
        if [ "${2:-}" = --tips ]; then
            case $'\n'"$seen"$'\n' in *$'\n'"$candidate"$'\n'*) continue ;; esac
            seen="$seen"$'\n'"$candidate"
            tip="$(git -C "$root" rev-parse --verify --quiet "$candidate^{commit}")" || continue
            printf '%s\t%s\n' "$candidate" "$tip"
        else printf '%s\n' "$candidate"; fi
    done <<< "$configured"
}

_spec_trusted_integration_policy() ( # root frozen default commit
    local blob
    if [ "${SPEC_HISTORY_VIEW_ROOT:-}" != "$1" ]; then
        spec_open_history_view "$1" || return 1
        trap spec_close_history_view EXIT
    fi
    if kit_source_mode "$1"; then
        blob="$(dev_policy_blob "$2")" || return 1
    else
        # A symlink is customization, not policy. Neither follow it nor parse the link target.
        blob="$(_spec_regular_blob_at "$1" "$2" .prdkit/memory/config.md --skip-symlink)" || return 1
    fi
    [ -z "$blob" ] || _spec_history_git "$1" cat-file blob "$blob"
)

# Reading an object a partial clone lacks would fetch it from the promisor remote. Git 2.45+
# refuses under GIT_NO_LAZY_FETCH; with an older Git, callers skip object reads in a partial clone.
spec_objects_local() { # root -> 0 safe in place, 1 probe error, 2 old Git in a partial clone
    local value status entries partial=false version
    if value="$(git -C "$1" config --get extensions.partialclone 2>/dev/null)"; then
        [ -n "$value" ] || return 1
        partial=true
    else
        status=$?; [ "$status" -eq 1 ] || return 1
    fi
    if entries="$(git -C "$1" config --bool --get-regexp '^remote\..*\.promisor$' 2>/dev/null)"; then
        while IFS= read -r value; do
            case "$value" in *' true') partial=true ;; *' false') ;; *) return 1 ;; esac
        done <<< "$entries"
    else
        status=$?; [ "$status" -eq 1 ] || return 1
    fi
    # A remote filter alone registers a promisor remote, even without a Boolean flag.
    if git -C "$1" config --name-only --get-regexp '^remote\..*\.partialclonefilter$' >/dev/null 2>&1; then
        partial=true
    else
        status=$?; [ "$status" -eq 1 ] || return 1
    fi
    $partial || return 0
    version="$(git version 2>/dev/null)" || return 1
    [[ "$version" =~ ^git[[:space:]]version[[:space:]]([0-9]+)\.([0-9]+) ]] || return 1
    [ "$((10#${BASH_REMATCH[1]} * 1000 + 10#${BASH_REMATCH[2]}))" -ge 2045 ] || return 2
}

spec_git_unreplaced() { # git args -> checked lines, ignoring local replacement objects
    local GIT_NO_REPLACE_OBJECTS=1
    export GIT_NO_REPLACE_OBJECTS
    verify_lines git "$@"
}

# Committed objects only. Unclosed IDs have no child, explicit specified Step
# or outcome checkpoint. T0 and not-yet-reviewed records qualify too. Doctor's
# typed rows also include checkpoint-only and zero-task specified records.
spec_unclosed_changes() ( # root rev [--rows]
    set -o pipefail
    local root="$1" rev="$2" mode="${3:-}" path paths row record_text parsed tasks entry object pinned
    # Legacy reads keep honouring local replacements; only the opt-in is pinned without them.
    # shellcheck disable=SC2031 # set locally for this reader as well.
    export GIT_NO_LAZY_FETCH=1
    paths="$(verify_lines git -C "$root" ls-tree "$rev" -- specs/changes/)" || return 1
    while IFS= read -r row; do
        path="${row#*$'\t'}"
        case "$path" in specs/changes/*.md) ;; *) continue ;; esac
        # Local-only status already ignores replacements. Its checked tree row
        # pins both reads to one regular blob, even if the branch moves.
        object="$rev:$path"; pinned=0
        if [ "${GIT_NO_REPLACE_OBJECTS:-}" = 1 ] &&
            [[ "$row" =~ ^100(644|755)\ blob\ ([0-9a-f]{40}([0-9a-f]{24})?)$'\t' ]]; then
            object="${BASH_REMATCH[2]}"; pinned=1
        fi
        record_text="$(verify_lines git -C "$root" cat-file blob "$object")" || return 1
        [ -n "$record_text" ] || { printf 'Empty committed change record: %s\n' "$path" >&2; return 1; }
        parsed="$(printf '%s\n' "$record_text" |
            awk -v pinned="$pinned" -v id="$(spec_field "$(basename "$path" .md)")" \
                "$SPEC_SKIP_AWK $SPEC_CHANGE_PARENT_AWK $SPEC_SPECIFIED_LINES_AWK"'
            pinned { specified_line($0) }
            { gsub(/\037/, " "); if (spec_skip($0)) next; $0 = change_without_tags($0) }
            /^## / { sec = $0; next }
            sec != "## State" { next }
            /^### Outcome checkpoint[[:space:]]*$/ { checkpoint = 1 }
            END { print id "\037" change_parent() "\037" (checkpoint + 0) (pinned ? "\037" specified_tasks() : "") }')" || return 1
        if [ "$pinned" = 1 ]; then
            printf '%s\n' "$parsed" || return 1
            continue
        fi
        # The opt-in and its task count come only from the regular blob committed at
        # this path, ignoring replacements; anything else never opts in.
        tasks=-
        entry="$(spec_git_unreplaced -C "$root" ls-tree "$rev" -- ":(literal)$path")" || return 1
        if [[ "$entry" =~ ^100(644|755)\ blob\ ([0-9a-f]{40}([0-9a-f]{24})?)$'\t'(.*)$ ]] &&
            [ "${BASH_REMATCH[4]}" = "$path" ]; then
            # shellcheck disable=SC2119 # stdin form
            tasks="$(spec_git_unreplaced -C "$root" cat-file blob "${BASH_REMATCH[2]}" |
                spec_specified_tasks)" || return 1
        fi
        printf '%s\037%s\n' "$parsed" "$tasks"
    done <<< "$paths" | awk -F '\037' -v mode="$mode" '
        { id[++n] = $1; checkpoint[n] = $3; tasks[n] = $4; if ($2 != "") named[$2] = 1 }
        END {
            for (i = 1; i <= n; i++) {
                if (mode == "--rows" && tasks[i] == "0") print "specified-empty" FS id[i]
                if (tasks[i] != "-" || id[i] in named) continue
                if (!checkpoint[i]) print (mode == "--rows" ? "unclosed" FS : "") id[i]
                else if (mode == "--rows") print "checkpoint-only" FS id[i]
            }
        }'
)
