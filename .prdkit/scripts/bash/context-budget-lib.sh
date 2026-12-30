#!/usr/bin/env bash
# Shared, dependency-free agent-context budget helpers used by doctor.sh. Agent context files
# (CLAUDE.md, AGENTS.md, ...) are loaded on every turn and by every subagent, so their size is
# a recurring token cost. These helpers only observe and report; callers decide whether a
# finding is advisory or failing.
#
# Optional key in the ## Configuration section of .prdkit/memory/config.md:
#   - context-budget-bytes: 16384          agent context file budget; 0 disables the check

CONTEXT_DEFAULT_BUDGET_BYTES=16384
# Root-level agent context files harnesses load on every turn.
CONTEXT_AGENT_FILES="CLAUDE.md AGENTS.md GEMINI.md QWEN.md CODEBUDDY.md QODER.md SHAI.md"

# A snapshot lists only positive per-file excess, ordered by repository path.
# A header distinguishes a verified zero from empty or missing output.
reading_budget_snapshot() {
    printf 'prdkit-reading-excess-v1\n' || return 1
    [ "$#" -gt 0 ] || return 0
    printf '%s\n' "$@" | LC_ALL=C sort -t $'\t' -k2,2
}

# Read the baseline as data, never as a list of files to open. Compare by
# path; a deletion cannot buy an increase in another file.
reading_budget_deltas() ( # baseline file; snapshot on stdin
    local file="$1"
    case "$file" in /*) ;; *) file="$PWD/$file" ;; esac
    [ -f "$file" ] && [ ! -L "$file" ] || return 1
    # shellcheck disable=SC2016 # awk fields
    { verify_lines cat "$file" && cat; } | LC_ALL=C awk -F '\t' '
        $0 == "prdkit-reading-excess-v1" {
            if ((++block == 1 && NR != 1) || block > 2) exit 1
            next
        }
        NF != 2 || $1 !~ /^[1-9][0-9]*$/ || length($1) > 9 ||
        $2 !~ /^(specs|\.prdkit)\/.+\.md$/ || $2 ~ /[[:cntrl:]]|\/(\.\.?)?\// ||
        seen[block,$2]++ { exit 1 }
        {
            if (!known[$2]++) path[++n]=$2
            value[block,$2]=$1
        }
        END {
            if (block != 2) exit 1
            for (i=1; i<=n; i++) {
                p=path[i]; old=value[1,p]+0; now=value[2,p]+0
                if (old != now)
                    printf "%+d\t%s: %+d reading line%s over budget (%d -> %d)\n", now-old, p,
                        now-old, (now-old == 1 || old-now == 1 ? "" : "s"), old, now
            }
        }'
)

# Section-scoped lookup: only the ## Configuration section is configuration, so
# documented examples elsewhere in the file never shadow the real values.
prdkit_config_value() { # root key
    local config="$1/.prdkit/memory/config.md" key="$2" expected
    [ -f "$config" ] || return 0
    verify_lf_file "$config" || { printf 'Invalid configuration text: %s (expected non-empty LF-terminated text)\n' "$config" >&2; return 1; }
    expected="$(wc -l < "$config")" || return 1
    awk -v key="$key" -v expected="$expected" '
        /^##[[:space:]]*Configuration/ { section=1; next }
        /^##[[:space:]]/ { section=0; next }
        section && !found {
            sub(/^-?[[:space:]]*/, "")
            if (index($0,key ":") == 1) {
                sub(/^[^:]*:[[:space:]]*/, ""); sub(/[[:space:]]*$/, ""); print; found=1
            }
        }
        END { if (NR != expected) exit 1 }' "$config"
}

context_file_bytes() { wc -c < "$1" | tr -d '[:space:]'; }

# Prints one advisory per line for the agent context files under root. Never modifies
# anything; an empty output means within budget.
context_budget_advisories() { # root
    local root="$1" raw budget name file size
    raw="$(prdkit_config_value "$root" context-budget-bytes)" || return 1
    budget="$CONTEXT_DEFAULT_BUDGET_BYTES"
    if [ -n "$raw" ]; then
        if [[ "$raw" =~ ^[0-9]{1,9}$ ]]; then
            budget=$((10#$raw))
        else
            printf "Context budget: invalid context-budget-bytes '%s' in .prdkit/memory/config.md; using %s\n" "$raw" "$budget"
        fi
    fi
    [ "$budget" -gt 0 ] || return 0
    for name in $CONTEXT_AGENT_FILES; do
        file="$root/$name"
        [ -f "$file" ] || continue
        size="$(context_file_bytes "$file")" || return 1
        [[ "$size" =~ ^[0-9]+$ ]] || return 1
        if [ "$size" -gt "$budget" ]; then
            printf 'Context budget: %s is %s bytes, over context-budget-bytes %s; keep stable orientation and pointers, move change narrative to the spec or git\n' \
                "$name" "$size" "$budget"
        fi
    done
    return 0
}
