#!/usr/bin/env bash
# new-change.sh — Open a change: allocate its ID, create specs/changes/<id>.md from the change
# template, and (by default) put its branch in an isolated worktree under .worktrees/.
#
# Usage: new-change.sh [--json] [--short-name <name>] [--number N] [--programme] [--no-worktree|--no-branch] <intent>
#
# --no-worktree (or an already linked worktree) branches in place, carrying
# existing local edits onto the new branch.
#
# Invariants:
# Refuse to overwrite an existing change record. In Git, serialize ID selection
# and record creation across kit runs; no explicit allocation at or below the allocated high-water mark.
# Prefer an isolated worktree. Warn before automatic fallback and refuse if the status
# check reports tracked or non-ignored untracked work. Never prune stale registrations.
#
# Threat model:
# Include competing kit invocations and stale locks from ended runs. Branch/worktree
# creation and record creation are not transactional: interruption can leave partial
# state. A hostile writer modifying the checkout or Git directory is out of scope.
set -e
export LC_ALL=C

# shellcheck source=/dev/null
source "$(CDPATH="" cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/common.sh"
# shellcheck source=/dev/null
source "$(CDPATH="" cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/spec-lib.sh"
source "$(dirname "${BASH_SOURCE[0]}")/manifest-host-lib.sh"

usage() {
    local command="$0"
    if kit_source_mode "$(get_repo_root)"; then command="bash scripts/maintainer/dev.sh new-change"; fi
    echo "Usage: $command [--json] [--short-name <name>] [--number N] [--programme] [--no-worktree|--no-branch] <intent>"
}

decimal_number() {
    [[ "$1" =~ ^[0-9]{1,9}$ ]] || return 1
    printf '%d\n' "$((10#$1))"
}

JSON_MODE=false
NO_WORKTREE=false
NO_BRANCH=false
PROGRAMME=false
SHORT_NAME=""
CHANGE_NUMBER=
ARGS=()
while [ "$#" -gt 0 ]; do
    case "$1" in
        --json) JSON_MODE=true ;;
        --no-worktree) NO_WORKTREE=true ;;
        --no-branch) NO_BRANCH=true ;;
        --programme) PROGRAMME=true ;;
        --) shift; ARGS+=("$@"); break ;;
        --short-name|--number)
            if [ "$#" -lt 2 ] || [[ "$2" == --* ]]; then echo "Error: $1 requires a value" >&2; exit 1; fi
            if [ "$1" = --short-name ]; then SHORT_NAME="$2"; else
                CHANGE_NUMBER="$(decimal_number "$2")" ||
                    { echo '[prdkit] Error: --number expects one to nine ASCII decimal digits' >&2; exit 1; }
            fi
            shift ;;
        --help|-h)
            usage
            echo "  --json              Output in JSON format"
            echo "  --short-name <name> Short name (2-4 words) for the change id and branch"
            echo "  --number N          One to nine decimal digits (must exceed the allocated high-water mark)"
            echo "  --programme         Include the outcome checkpoint scaffold for a programme or continuing queue"
            echo "  --no-worktree       Create and switch to the branch in the current checkout"
            echo "                      instead of an isolated worktree; existing edits carry over"
            echo "  --no-branch         Create only the change record in the current checkout"
            echo "                      without creating/switching branches or creating a worktree"
            exit 0 ;;
        -*) echo "Error: unknown option: $1 (use -- before intent text starting with '-')" >&2; exit 2 ;;
        *) ARGS+=("$1") ;;
    esac
    shift
done
if $NO_BRANCH && $NO_WORKTREE; then
    echo "Error: --no-branch and --no-worktree are mutually exclusive" >&2; exit 2
fi

INTENT="${ARGS[*]-}"
if [ -z "$INTENT" ]; then usage >&2; exit 1; fi
if git rev-parse --show-toplevel >/dev/null 2>&1; then
    REPO_ROOT="$(git rev-parse --show-toplevel)"
    HAS_GIT=true
else
    REPO_ROOT="$(get_repo_root)"
    HAS_GIT=false
fi
cd "$REPO_ROOT"
host="$(install_manifest_writer_host "$REPO_ROOT/.prdkit/.manifest")" || exit 2
if [ "$host" = none ] && $HAS_GIT; then
    spec_objects_local "$REPO_ROOT" || { echo 'Local Git cannot read missing objects offline' >&2; exit 1; }
    export GIT_NO_REPLACE_OBJECTS=1 GIT_NO_LAZY_FETCH=1 GIT_ALLOW_PROTOCOL=""
fi

slugify() {
    printf '%s' "$1" | tr '[:upper:]' '[:lower:]' | sed 's/[^a-z0-9]/-/g; s/--*/-/g; s/^-//; s/-$//'
}

# Derive a short slug from the intent: drop stop words and words under three letters
# unless the intent spells them as an uppercase acronym; keep three (or all four) words.
generate_slug() {
    local stop="^(i|a|an|the|to|for|of|in|on|at|by|with|from|is|are|was|were|be|been|being|have|has|had|do|does|did|will|would|should|could|can|may|might|must|shall|this|that|these|those|my|your|our|their|want|need|add|get|set)$"
    local words=() word upper result="" count=0 max=3
    for word in $(printf '%s' "$1" | tr '[:upper:]' '[:lower:]' | sed 's/[^a-z0-9]/ /g'); do
        printf '%s' "$word" | grep -qiE "$stop" && continue
        if [ ${#word} -ge 3 ]; then words+=("$word"); continue; fi
        upper="$(printf '%s' "$word" | tr '[:lower:]' '[:upper:]')"
        if printf '%s' "$1" | grep -qE "(^|[^[:alnum:]_])${upper}([^[:alnum:]_]|$)"; then words+=("$word"); fi
    done
    if [ ${#words[@]} -eq 0 ]; then
        slugify "$1" | tr '-' '\n' | grep -v '^$' | head -3 | tr '\n' '-' | sed 's/-$//'
        return
    fi
    [ ${#words[@]} -eq 4 ] && max=4
    for word in "${words[@]}"; do
        [ "$count" -lt "$max" ] || break
        result="${result:+$result-}$word"
        count=$((count + 1))
    done
    printf '%s\n' "$result"
}

# An installation with no mapped default has no opt-in. Never infer one from
# HEAD, an arbitrary fetched tip, or an edit in this checkout.
allocation_policy_tip() {
    local binding ref
    if [ "$host" = none ]; then
        if binding="$(spec_local_integration "$REPO_ROOT")"; then
            printf '%s\n' "${binding#*$'\t'}"
        else
            [ "$?" -eq 2 ]
        fi
        return
    fi
    if ref="$(git symbolic-ref --quiet refs/remotes/origin/HEAD)"; then
        case "$ref" in refs/remotes/origin/*) ;; *) return 1 ;; esac
        _spec_archive_git show-ref --verify --hash "$ref"
    else
        [ "$?" -eq 1 ] || return 1
        # A non-symbolic origin/HEAD is not an absent mapping.
        if git show-ref --verify --quiet refs/remotes/origin/HEAD; then return 1; else [ "$?" -eq 1 ]; fi
    fi
}

change_code_length() ( # pinned default commit -> blank for legacy numbering
    set -o pipefail
    _spec_trusted_integration_policy "$REPO_ROOT" "$1" | review_text_stream | spec_review_config_section |
        awk "$SPEC_REVIEW_SPACES_AWK$SPEC_REVIEW_KEY_LABEL_AWK"'
            key_label($0) ~ /^change-code-length[ *_]*([[:space:]:=]|$)/ {
                if (++seen > 1 || $0 !~ /^- change-code-length:[ \t]*[2-6][ \t]*\r?$/) exit 1
                sub(/^[^:]*:[ \t]*/, ""); print substr($0,1,1)
            }'
)

require_claim_directory() {
    [ -e "$1" ] || [ -L "$1" ] || return 0
    [ -d "$1" ] && [ -r "$1" ] && [ -x "$1" ] ||
        { printf '%s: expected a readable and searchable directory\n' "$1" >&2; return 1; }
}

# Every checkout that can hold a claimed number: this one, worktrees under
# .worktrees/, and every worktree git knows about. Paths may repeat or not exist.
list_checkouts() {
    local wt line worktrees checkout="" bare=false
    echo "$REPO_ROOT"
    # An unlistable parent looks like an empty glob even with searchable children.
    if [ -n "$CODE_LENGTH" ]; then require_claim_directory "$REPO_ROOT/.worktrees" || return 1; fi
    for wt in "$REPO_ROOT/.worktrees"/*; do
        [ -d "$wt" ] || continue
        # An alias of a registered worktree is the same numbering source.
        (cd "$wt" && pwd -P) || return 1
    done
    if [ "$HAS_GIT" = true ]; then
        worktrees="$(spec_worktrees "$REPO_ROOT")" || return 1
        while IFS= read -r line; do
            case "$line" in
                "worktree "*) checkout="${line#worktree }"; bare=false ;;
                bare) bare=true ;;
                "") if [ -n "$checkout" ] && ! $bare; then printf '%s\n' "$checkout"; fi ;;
            esac
        done <<< "$worktrees"$'\n'
    fi
    return 0
}

# Claims: open and closed records, planned markers and branches. Archive indexes and
# integration-tip records/logs are loaded separately under the lock. Each row may end with a
# tab and where it was found; that location only names the claim in warnings.
list_claimed() {
    list_spec_claims || return 1
    if [ "$HAS_GIT" = true ]; then
        git for-each-ref --format='local branch %(refname:strip=2)%09at %(refname)' refs/heads || return 1
        git for-each-ref --format='remote branch %(refname:strip=3)%09at %(refname)' refs/remotes || return 1
    fi
    return 0
}

# This checkout's claims, then those of every other checkout, old-layout ones last. The refresh
# under the lock reads the current-layout ones again, quietly: the first read showed the warnings.
REREAD_FOREIGN=false
list_spec_claims() {
    local rows checkout
    rows="$(checkout_claims "$REPO_ROOT")" || return 1
    [ -z "$rows" ] || printf '%s\n' "$rows" || return 1
    if [ "$REREAD_FOREIGN" = true ]; then
        # This runs in a command substitution: the globals it rebuilds are discarded.
        FOREIGN_CLAIMS=""
        while IFS= read -r checkout; do
            [ -n "$checkout" ] || continue
            rows="$(foreign_rows "$checkout" 2>/dev/null)" ||
                { checkout_notice Error 'cannot read numbering inputs in' "$checkout"; return 1; }
            add_foreign_rows "$rows" "$checkout"
        done <<< "$CURRENT_CHECKOUTS"
    fi
    [ -z "$FOREIGN_CLAIMS" ] || printf '%s\n' "$FOREIGN_CLAIMS" || return 1
    [ -z "$LEGACY_CLAIMS" ] || printf '%s\n' "$LEGACY_CLAIMS" || return 1
    return 0
}

# Another checkout's rows, read by the same readers as this checkout's (old layout: as
# spec_legacy_numbering reads it). An entry there that does not parse is skipped with a warning
# naming the checkout and leaves a "skipped entry" row; any other failure stops, as it does here.
foreign_rows() { # checkout [old-layout checkout-mode]
    (
        # shellcheck disable=SC2034 # read by the spec-lib.sh readers
        SPEC_NUMBERING_TOLERANT="$1"
        if [ -n "${2:-}" ]; then spec_legacy_numbering "$1" "$3"; else checkout_claims "$1" archive; fi
    ) 3>&1
}

checkout_claims() { # current-layout checkout [archive] -> claim rows, then optionally its "legacy archive" row
    local checkout="$1" path name entries planned details
    spec_require_layout "$checkout" || return 1
    for path in "$checkout"/specs/changes/[0-9]*.md; do
        [ -f "$path" ] || continue
        name="${path##*/}"
        printf 'change record %s\tin %s\n' "${name%.md}" "$checkout" || return 1
    done
    entries="$(spec_log_entries "$checkout")" || return 1
    spec_log_claim_ids <<< "$entries" |
        while IFS= read -r name; do printf 'closed change %s\tin %s\n' "$name" "$checkout"; done || return 1
    planned="$(spec_planned_changes "$checkout")" || return 1
    while IFS= read -r name; do
        [ -z "$name" ] || printf 'planned in the spec %s\n' "$name" || return 1
    done <<< "$planned"
    [ "${2:-}" = archive ] || return 0
    details="$(spec_archive_log_details "$checkout" "$checkout/.prdkit/history/archive.md")" || return 1
    printf 'legacy archive %s\n' "$details"
}

checkout_notice() { # severity message path
    local quoted="${3//\'/\'\\\'\'}"
    printf "[prdkit] %s: %s '%s'; use git worktree remove '%s' or cleanup-change.sh --closed.\n" \
        "$1" "$2" "$quoted" "$quoted" >&2
}

# Rows read from another checkout: claims carry the checkout as their location. Archive rows
# join the archive details: current-layout ones in sorted checkout order (keyed by checkout),
# then old-layout ones in checkout order.
add_foreign_rows() { # rows checkout [old]
    local row
    while IFS= read -r row; do
        case "$row" in
            'legacy archive '*)
                if [ -n "${3:-}" ]; then
                    FOREIGN_ARCHIVES="${FOREIGN_ARCHIVES:+$FOREIGN_ARCHIVES$'\n'}${row#legacy archive }"
                else
                    CURRENT_ARCHIVES="${CURRENT_ARCHIVES:+$CURRENT_ARCHIVES$'\n'}$2$ARCHIVE_KEY${row#legacy archive }"
                fi
                continue ;;
            'planned in the spec '*|'old-layout plan '*) ;;
            ?*) row="${row%%$'\t'*}"$'\t'"in $2" ;;
            *) continue ;;
        esac
        if [ -n "${3:-}" ]; then
            LEGACY_CLAIMS="${LEGACY_CLAIMS:+$LEGACY_CLAIMS$'\n'}$row"
        else
            FOREIGN_CLAIMS="${FOREIGN_CLAIMS:+$FOREIGN_CLAIMS$'\n'}$row"
        fi
    done <<< "$1"
}

ARCHIVE_KEY="$(printf '\036')"
list_archive_details() {
    local checkouts checkout row
    checkouts="$(sort -u <<< "$CHECKOUTS")" || return 1
    while IFS= read -r checkout; do
        if [ "$checkout" = "$REPO_ROOT" ]; then
            spec_archive_log_details "$checkout" "$checkout/.prdkit/history/archive.md" || return 1
            continue
        fi
        while IFS= read -r row; do
            case "$row" in "$checkout$ARCHIVE_KEY"*) printf '%s\n' "${row#"$checkout$ARCHIVE_KEY"}" || return 1 ;; esac
        done <<< "$CURRENT_ARCHIVES"
    done <<< "$checkouts"
    [ -z "$FOREIGN_ARCHIVES" ] || printf '%s\n' "$FOREIGN_ARCHIVES" || return 1
    [ "$HAS_GIT" = true ] || return 0
    spec_archive_log_integration "$REPO_ROOT" "$INTEGRATION_TIPS" details
}

list_committed_claims() {
    local rev rows
    while IFS= read -r rev; do
        [ -n "$rev" ] || continue
        rows="$(spec_number_claims_at "$REPO_ROOT" "$rev")" || return 1
        [ -z "$rows" ] || printf '%s\n' "$rows" | sed "s/\$/$(printf '\t')in commit $rev/" || return 1
    done <<< "$INTEGRATION_TIPS"
}

claim_remedy() { # raw claim row -> how to clear it where it is read
    local name short ref
    case "$1" in
        'remote branch '*)
            name="${1#remote branch }"
            # The row keeps only the branch name; name each remote that still holds it.
            git for-each-ref --format='%(refname:strip=3) %(refname:strip=2)' refs/remotes |
                while read -r short ref; do
                    [ "$short" = "$name" ] || continue
                    printf "Rename or delete it on remote '%s' if it is still there, then run git fetch --prune '%s'.\n" \
                        "${ref%/"$name"}" "${ref%/"$name"}"
                done
            return ;;
    esac
    case "$1" in
        'change record '*) echo 'Rename or delete that record in the checkout or linked worktree that holds it.' ;;
        'closed change '*) echo 'Correct that entry in the .prdkit/history log of the checkout that holds it.' ;;
        'local branch '*) echo 'Rename or delete that local branch.' ;;
        'committed '*) echo 'Commit the rename or removal on the current branch and each integration branch that carries it, then update the local refs.' ;;
        *) echo 'Rename it with a valid number prefix, or remove it.' ;;
    esac
}

# Raw claim rows -> decimal number and source, separated by a tab. A name with three or more
# leading digits and a hyphen claims a number. If its prefix is not three to nine ASCII decimal
# digits, it is skipped with a warning, and its leading digits, when they fit a change number,
# stay reserved as an "unparsed" row. Rows also present in the second argument are not warned
# about again.
claimed_numbers() { # rows [rows already warned about]
    local raw line name number where lead reserve warned=$'\n'"${2:-}"$'\n'
    while IFS= read -r raw; do
        line="$raw" where=""
        case "$line" in *$'\t'*) where=" ${line#*$'\t'}"; line="${line%%$'\t'*}" ;; esac
        case "$line" in
            'skipped entry '*)
                # Another checkout's entry that does not parse, already warned about where it
                # was read: its leading digits, when they fit a change number, stay reserved.
                name="${line#skipped entry }"
                case "$name" in [0-9][0-9][0-9]*) ;; *) continue ;; esac
                if [[ ! "${name%%-*}" =~ ^[0-9]+$ ]] && is_change_id "$name"; then continue; fi
                lead="${name%%[!0-9]*}"
                while [ "${lead#0}" != "$lead" ]; do lead="${lead#0}"; done
                [ "${#lead}" -gt 9 ] || printf '%s\tunparsed %s%s\n' "$((10#${lead:-0}))" "$line" "$where" || return 1
                continue ;;
            'committed '*) name="${line#committed }"; name="${name#* }" ;;
            'planned in the spec '*) name="${line#planned in the spec }" ;;
            'old-layout plan '*) name="${line#old-layout plan }" ;;
            'change record '*|'closed change '*|'local branch '*|'remote branch '*)
                name="${line#* * }" ;;
            *) continue ;;
        esac
        case "$name" in [0-9][0-9][0-9]*-*) ;; *) continue ;; esac
        # 123b-x1 is a coded ID; 123b-x is still a malformed numeric claim.
        if [[ ! "${name%%-*}" =~ ^[0-9]+$ ]] && is_change_id "$name"; then continue; fi
        if number="$(decimal_number "${name%%-*}")"; then
            printf '%s\t%s\n' "$number" "$line" || return 1
            continue
        fi
        lead="${name%%[!0-9]*}"
        while [ "${lead#0}" != "$lead" ]; do lead="${lead#0}"; done
        number=""
        if [ "${#lead}" -le 9 ]; then
            number="$((10#${lead:-0}))"
            printf '%s\tunparsed %s\n' "$number" "$line" || return 1
            reserve="$(printf 'change number %03d stays reserved' "$number")"
        else
            reserve='it reserves no change number'
        fi
        case "$warned" in *$'\n'"$raw"$'\n'*) continue ;; esac
        printf '[prdkit] Warning: skipped %s%s: invalid change number (expected three to nine ASCII decimal digits before the hyphen); %s. %s\n' \
            "$line" "$where" "$reserve" "$(claim_remedy "$line")" >&2
    done <<< "$1"
}

allocated_high_water() {
    local highest=0 line name number index floor
    while IFS="$SPEC_SEP" read -r index _ _ floor _; do
        name="${index##* }"; number="${name##*-}"
        [ "$number" -gt "$highest" ] && highest="$number"
        if [ -n "$floor" ] && [ "$floor" != - ] && [ "$floor" -gt "$highest" ]; then highest="$floor"; fi
    done <<< "$ARCHIVE_DETAILS"
    while IFS=$'\t' read -r number line; do
        case "$line" in
            "change record "*|"closed change "*|"committed "*) ;;
            *) continue ;;
        esac
        [ "$number" -gt "$highest" ] && highest=$number
    done <<< "$CLAIMS"
    echo "$highest"
}

next_number() {
    local highest="$HIGH_WATER" number line
    while IFS=$'\t' read -r number line; do
        [ -n "$number" ] || continue
        # A skipped claim reserves only its own number.
        case "$line" in 'unparsed '*) continue ;; esac
        [ "$number" -gt "$highest" ] && highest=$number
    done <<< "$CLAIMS"
    number_after "$highest"
}

number_after() {
    [ "$1" -lt 999999999 ] || { echo '[prdkit] Error: no automatic change number remains (maximum 999999999)' >&2; return 1; }
    printf '%d\n' "$(($1 + 1))"
}

number_owner() { # decimal number; prints the claiming source
    local number line
    while IFS=$'\t' read -r number line; do
        if [ "$number" = "$1" ]; then printf '%s\n' "${line#unparsed }"; return 0; fi
    done <<< "$CLAIMS"
    return 1
}

# Materialize each checkout's uncached text blobs in one offline Git call.
# Git appends a separator LF to each payload, even when it already ends in LF.
# Count bytes in the C locale and refuse missing, truncated or binary input.
coded_blobs() { # checkout, expected responses
    [ "$2" -gt 0 ] || return 0
    _spec_history_git "$1" cat-file --buffer --batch='%(objecttype) %(objectsize) %(rest)' < "$scratch/requests" |
        review_text_stream |
        (cd "$scratch" && awk -v expected="$2" '
            !file {
                if ($1 != "blob" || $2 !~ /^[0-9]+$/ || NF != 3 ||
                    $3 !~ /^(specs\/parts\/[a-f0-9]+\.md|log\/[a-f0-9]+)$/) exit 1
                left = $2; file = $3; next
            }
            {
                left -= length($0)
                if (left < 0) exit 1
                if (left) { print $0 > file; left--; next }
                printf "%s", $0 > file
                if (close(file)) exit 1
                file = ""; checked++
            }
            END { if (file || checked != expected) exit 1 }')
}

# Read the index even in sparse checkouts. For the main repository, list one
# complete base and compare each distinct tip directly to it, never its history.
# The union needs only additions and changed versions, not deletions.
coded_snapshot() { # checkout [base or separate worktree HEAD]
    local root="$1" entry mode second third path oid file other expected count=0 requests=0
    local paths=(specs .prdkit/history/log .prdkit/history/log.md)
    _spec_archive_git -C "$root" ls-files --stage -z -- "${paths[@]}" > "$scratch/rows" || return 1
    if [ -n "${2:-}" ]; then
        _spec_history_git "$root" ls-tree -r -z "$2" -- "${paths[@]}" >> "$scratch/rows" || return 1
    fi
    if [ "$root" = "$REPO_ROOT" ]; then
        # Explicit parent pairs avoid walking even merge or shallow histories.
        # --stdin can silently skip a missing commit: require a marker for each.
        : > "$scratch/checked" || return 1
        awk -v base="$2" '{ print $0, base }' "$scratch/tips" |
            _spec_history_git "$root" diff-tree --stdin --always --raw --no-abbrev --no-renames \
                --diff-filter=AMT -r -z -- "${paths[@]}" >> "$scratch/rows" || return 1
    fi
    expected="$(verify_nul_count "$scratch/rows")" || return 1
    : > "$scratch/requests" || return 1
    while IFS= read -r -d '' entry; do
        count=$((count + 1))
        case "$entry" in
            :*) # raw diff: old mode, new mode, old oid, new oid, status; path follows
                read -r _ mode _ oid _ <<< "$entry"
                IFS= read -r -d '' path || return 1
                count=$((count + 1)) ;;
            *$'\t'*)
                path="${entry#*$'\t'}"
                read -r mode second third <<< "${entry%%$'\t'*}"
                # ls-tree: mode type oid; ls-files: mode oid stage.
                case "$second" in blob|commit) oid="$third" ;; *) oid="$second" ;; esac ;;
            *) printf '%s\n' "$entry" >> "$scratch/checked" || return 1; continue ;;
        esac
        case "$path" in
            .prdkit/history/log.md|specs/log.md) file="log/$oid"; other="specs/parts/$oid.md" ;;
            specs/changes/*/*|.prdkit/history/log/*/*|specs/log/*/*) continue ;;
            specs/changes/"$SLUG"-*.md|.prdkit/history/log/"$SLUG"-*.md|specs/log/"$SLUG"-*.md)
                path="${path##*/}"; printf '%s\n' "${path%.md}" || return 1; continue ;;
            specs/changes/*|specs/log/*|.prdkit/*) continue ;;
            *) spec_file_path "$path" || continue
                # One synthetic spec per distinct content, so different versions
                # of the same path coexist and the shared reader resets per file.
                file="specs/parts/$oid.md"; other="log/$oid" ;;
        esac
        [[ "$mode" = 100644 || "$mode" = 100755 ]] ||
            { printf '%s: expected a regular file in the Git snapshot\n' "$path" >&2; return 1; }
        [[ "$oid" =~ ^[0-9a-f]{40}([0-9a-f]{24})?$ ]] || return 1
        [ ! -f "$scratch/$file" ] || continue
        if [ -f "$scratch/$other" ]; then
            ln "$scratch/$other" "$scratch/$file" || return 1
        else
            : > "$scratch/$file" || return 1
            printf '%s %s\n' "$oid" "$file" >> "$scratch/requests" || return 1
            requests=$((requests + 1))
        fi
    done < "$scratch/rows"
    [ "$count" -eq "$expected" ] || return 1
    if [ "$root" = "$REPO_ROOT" ]; then
        cmp -s "$scratch/tips" "$scratch/checked" ||
            { echo '[prdkit] Error: incomplete local branch tip inventory.' >&2; return 1; }
    fi
    coded_blobs "$root" "$requests"
}

coded_checkout_claims() (
    local root="$1" dir path head=""
    set -o pipefail
    # Check parents first: a child under an unsearchable directory looks absent.
    for dir in "$root"/{.prdkit,.prdkit/history,.prdkit/history/log,specs,specs/changes,specs/log} \
               "$root"/specs/{product,architecture,parts,decisions} "$root"/specs/{product,architecture,parts}/*/; do
        dir="${dir%/}"
        require_claim_directory "$dir" || return 1
    done
    spec_planned_changes "$root" || return 1
    for dir in specs/changes .prdkit/history/log specs/log; do
        for path in "$root/$dir/$SLUG"-*.md; do
            [ -e "$path" ] || [ -L "$path" ] || continue
            path="${path##*/}"; printf '%s\n' "${path%.md}" || return 1
        done
    done
    for path in "$root/.prdkit/history/log.md" "$root/specs/log.md"; do
        [ -e "$path" ] || [ -L "$path" ] || continue
        [ -f "$path" ] && [ ! -L "$path" ] && verify_lf_file "$path" allow-empty && spec_log_claim_ids < "$path" || return 1
    done
    if [ "$root" = "$REPO_ROOT" ]; then
        head="$POLICY_TIP"
    else
        [ -e "$root/.git" ] || return 0
        spec_open_history_view "$root" || return 1
        trap spec_close_history_view EXIT
        if head="$(_spec_archive_git -C "$root" rev-parse --verify --quiet HEAD)"; then
            # A detached or independently registered HEAD may not be a branch.
            if [ "$head" = "$POLICY_TIP" ] || grep -Fx "$head" "$scratch/tips" >/dev/null; then head=""; fi
        elif [ "$?" -ne 1 ]; then return 1; fi
    fi
    coded_snapshot "$root" "$head"
)

coded_claims() (
    local scratch refs checkout log
    set -o pipefail
    scratch="$(mktemp -d)" || return 1
    trap 'rm -rf -- "$scratch"' EXIT
    mkdir -p "$scratch/specs/parts" "$scratch/log" || return 1
    # Delivery branches can have names unrelated to the change. Freeze names
    # and tips together; include the previously pinned integration tips and HEAD.
    refs="$(verify_lines _spec_archive_git for-each-ref --format='%(objectname) %(refname)' refs/heads refs/remotes)" || return 1
    awk '{ sub(/^refs\/(heads\/|remotes\/[^\/]+\/)/, "", $2); print $2 }' <<< "$refs" || return 1
    awk -v base="$POLICY_TIP" 'NF && $1 != base && !seen[$1]++ { print $1 }' \
        <<< "$INTEGRATION_TIPS"$'\n'"$refs" > "$scratch/tips" || return 1
    while IFS= read -r checkout; do
        [ -d "$checkout" ] || continue
        coded_checkout_claims "$checkout" || return 1
    done <<< "$CHECKOUTS"
    for log in "$scratch"/log/*; do
        [ -f "$log" ] || continue
        spec_log_claim_ids < "$log" || return 1
    done
    spec_planned_changes "$scratch"
)

allocate_coded_id() {
    local alphabet=0123456789abcdefghjkmnpqrstvwxyz claims bytes byte code="" id
    claims="$(coded_claims)" || { echo '[prdkit] Error: cannot read change ID claims.' >&2; return 1; }
    # One bounded batch of 64 draws. Each byte maps evenly to 32 symbols;
    # reject whole codes without a letter or without a digit.
    bytes="$(od -An -v -tu1 -N "$((64 * CODE_LENGTH))" /dev/urandom)" ||
        { echo '[prdkit] Error: cannot draw a random change code.' >&2; return 1; }
    for byte in $bytes; do
        code="$code${alphabet:$((byte % 32)):1}"
        [ "${#code}" -eq "$CODE_LENGTH" ] || continue
        id="$SLUG-$code"; code=""
        is_change_id "$id" || continue
        case $'\n'"$claims"$'\n' in *$'\n'"$id"$'\n'*) continue ;; esac
        if [ -e ".worktrees/$id" ] || [ -L ".worktrees/$id" ]; then continue; fi
        printf '%s\n' "$id"
        return
    done
    echo "[prdkit] Error: could not allocate a free ID for '$SLUG' after 64 draws; retry or choose another --short-name." >&2
    return 1
}

# Automatic numbering reads the claims, then creates one. Concurrent runs, in this checkout or
# in linked worktrees of the same repository, serialize on one lock in the Git common directory
# (the project's .prdkit/ without Git), held from computing the number until the change's branch
# and record exist, so each run sees the claims made before it. The lock is a file the shell
# creates exclusively (noclobber opens it with O_EXCL), naming the holder's PID and host; mkdir
# is not used because some coreutils (uutils) report success when another run created the
# directory first. A lock whose holder is gone (a dead PID on this host, or no owner after a
# minute) is removed by one reaper at a time, which re-checks it first. PRDKIT_NUMBER_LOCK_WAIT
# bounds the wait in seconds (default 120).
NUMBER_LOCK=""
RECORD_TMP=""
HOST_NAME="$(uname -n)"
create_exclusive() { ( set -C; printf '%s %s\n' "$$" "$HOST_NAME" > "$1" ) 2>/dev/null; }
release_number_lock() { [ -z "$NUMBER_LOCK" ] || rm -f "$NUMBER_LOCK"; NUMBER_LOCK=""; }
cleanup_open() {
    release_number_lock
    spec_close_history_view
    if [ -n "$RECORD_TMP" ]; then
        rm -f "$RECORD_TMP"/{template,scaffold,record}
        rmdir "$RECORD_TMP"
    fi
}
number_lock_stale() { # lock file -> 0 when its holder is gone
    local owner pid
    owner="$(cat "$1" 2>/dev/null)" || owner=""
    if [ -z "$owner" ]; then
        [ -n "$(find "$1" -maxdepth 0 -mmin +1 2>/dev/null)" ]
        return
    fi
    pid="${owner%% *}"
    [ "${owner#* }" = "$HOST_NAME" ] && ! ps -p "$pid" >/dev/null 2>&1
}
acquire_number_lock() {
    local base lock waited=0 limit
    limit="$(decimal_number "${PRDKIT_NUMBER_LOCK_WAIT-120}")" ||
        { echo '[prdkit] Error: PRDKIT_NUMBER_LOCK_WAIT expects one to nine ASCII decimal digits' >&2; return 1; }
    if [ "$HAS_GIT" = true ]; then
        base="$(CDPATH="" cd "$(git rev-parse --git-common-dir)" && pwd -P)"
    elif [ -d "$REPO_ROOT/.prdkit" ]; then
        base="$REPO_ROOT/.prdkit"
    else
        base="$REPO_ROOT"
    fi
    lock="$base/prdkit-change-number.lock"
    while ! create_exclusive "$lock"; do
        if number_lock_stale "$lock" && create_exclusive "$lock.reap"; then
            if number_lock_stale "$lock"; then
                rm -f "$lock"
                echo "[prdkit] Notice: removed a stale change-number lock left by an ended run: $lock" >&2
            fi
            rm -f "$lock.reap"
            continue
        fi
        if [ "$waited" -ge "$limit" ]; then
            echo "[prdkit] Error: another run has held the change-number lock for over ${limit}s: $lock (holder: $(cat "$lock" 2>/dev/null || echo unknown)). If no new-change.sh run is in progress, remove it and retry." >&2
            exit 1
        fi
        sleep 1
        waited=$((waited + 1))
    done
    NUMBER_LOCK="$lock"
    trap cleanup_open EXIT
    trap 'exit 1' INT TERM HUP
}

if [ -n "$SHORT_NAME" ]; then SLUG="$(slugify "$SHORT_NAME")"; else SLUG="$(generate_slug "$INTENT")"; fi
SLUG="$(printf '%s' "$SLUG" | cut -c1-60 | sed 's/-$//')"
if [ -z "$SLUG" ]; then echo "Error: could not derive a short name; pass --short-name" >&2; exit 1; fi

AUTO_NUMBER=false
CODE_LENGTH=""
INTEGRATION_TIPS=""
# Hold the common lock through record creation in either allocation mode.
acquire_number_lock
if [ "$HAS_GIT" = true ]; then
    spec_open_history_view "$REPO_ROOT" ||
        { echo "[prdkit] Error: could not set up local integration history reads" >&2; exit 1; }
    POLICY_TIP="$(allocation_policy_tip)" ||
        { echo '[prdkit] Error: cannot resolve the integration ref for change-code-length; check origin/HEAD or the local main/master branch.' >&2; exit 1; }
    # Validate the shared policy source before interpreting allocation options.
    # A failed Git read must not be reported as a malformed code length.
    INTEGRATION_TIPS="$(spec_integration_tips "$REPO_ROOT")" ||
        { echo "[prdkit] Error: could not identify local integration tips" >&2; exit 1; }
    if [ -n "$POLICY_TIP" ]; then
        if ! CODE_LENGTH="$(change_code_length "$POLICY_TIP")"; then
            config=.prdkit/memory/config.md
            if kit_source_mode "$REPO_ROOT"; then config=memory/config.md; fi
            echo "[prdkit] Error: check committed $config; set change-code-length once to a digit from 2 to 6, or omit it." >&2
            exit 1
        fi
    elif kit_source_mode "$REPO_ROOT"; then
        echo '[prdkit] Error: source development requires a local integration branch (main or master).' >&2
        exit 1
    fi
fi
if [ -n "$CODE_LENGTH" ]; then
    [ -z "$CHANGE_NUMBER" ] ||
        { echo '[prdkit] Error: --number is for legacy numbering; omit it when change-code-length enables coded IDs.' >&2; exit 1; }
    if [[ "${SLUG%%-*}" =~ ^[0-9]{3,}$ ]]; then
        echo '[prdkit] Error: a first segment of three or more digits is reserved for legacy IDs; choose another --short-name.' >&2
        exit 1
    fi
    spec_require_layout "$REPO_ROOT" || exit 1
fi
CHECKOUTS="$(list_checkouts)" || exit 1
CHECKOUTS="$(awk '!seen[$0]++' <<< "$CHECKOUTS")" || exit 1
# The destination is this checkout or a new worktree from its HEAD. Neither
# may use the compatibility reader; the same applies to integration tips.
spec_require_history_layout "$REPO_ROOT" --head || exit 1
if [ "$HAS_GIT" = true ]; then
    spec_require_history_tips "$REPO_ROOT" "$INTEGRATION_TIPS" || exit 1
fi
# Another checkout is a read-only numbering source, read as this one is (see foreign_rows): an
# entry there that does not parse is skipped with a warning naming the checkout; a read,
# permission or identity problem still stops allocation, since its claims cannot be listed.
FOREIGN_CLAIMS="" LEGACY_CLAIMS="" FOREIGN_ARCHIVES="" CURRENT_ARCHIVES="" CURRENT_CHECKOUTS=""
while IFS= read -r checkout; do
    [ "$checkout" != "$REPO_ROOT" ] && [ -d "$checkout" ] || continue
    if [ ! -r "$checkout" ] || [ ! -x "$checkout" ]; then
        checkout_notice Error 'cannot read numbering inputs in' "$checkout"
        exit 1
    fi
    # The layout probe looks under specs/. An inaccessible parent can make old
    # paths look absent, especially in a checkout without a Git index or HEAD.
    specs_dir="$checkout/specs"
    if { [ -e "$specs_dir" ] || [ -L "$specs_dir" ]; } &&
        { [ ! -d "$specs_dir" ] || [ ! -r "$specs_dir" ] || [ ! -x "$specs_dir" ]; }; then
        printf '%s: expected a readable and searchable directory\n' "$specs_dir" >&2
        checkout_notice Error 'cannot read numbering inputs in' "$checkout"
        exit 1
    fi
    checkout_mode=--filesystem
    if [ -e "$checkout/.git" ] || [ -L "$checkout/.git" ]; then checkout_mode=--git; fi
    if [ "$checkout_mode" = --git ]; then
        actual_checkout="$(git -C "$checkout" rev-parse --show-toplevel)" &&
            [ "$checkout" = "$actual_checkout" ] ||
            { checkout_notice Error 'cannot identify numbering inputs in' "$checkout"; exit 1; }
        history_mode=--head
    else
        history_mode=--filesystem
    fi
    [ -z "$CODE_LENGTH" ] || continue
    if ! old="$(spec_old_history_checkout "$checkout" "$history_mode")"; then
        checkout_notice Error 'cannot check history layout in' "$checkout"
        exit 1
    fi
    if [ -n "$old" ]; then
        if ! rows="$(foreign_rows "$checkout" old "$checkout_mode")"; then
            checkout_notice Error 'cannot read old-layout numbering inputs in' "$checkout"
            exit 1
        fi
        printf "[prdkit] Warning: reading old history as a read-only numbering source; use git worktree remove '%s' or cleanup-change.sh --closed.\n" \
            "${checkout//\'/\'\\\'\'}" >&2
    else
        rows="$(foreign_rows "$checkout")" || { checkout_notice Error 'cannot read numbering inputs in' "$checkout"; exit 1; }
        CURRENT_CHECKOUTS="${CURRENT_CHECKOUTS:+$CURRENT_CHECKOUTS$'\n'}$checkout"
    fi
    add_foreign_rows "$rows" "$checkout" "$old"
done <<< "$CHECKOUTS"
if [ -n "$CODE_LENGTH" ]; then
    CHANGE_ID="$(allocate_coded_id)" || exit 1
else
    ARCHIVE_DETAILS="$(list_archive_details)"
    COMMITTED_CLAIMS="$(list_committed_claims)"
    RAW_CLAIMS="$(list_claimed)" || exit 1
    RAW_CLAIMS="$RAW_CLAIMS${COMMITTED_CLAIMS:+$'\n'$COMMITTED_CLAIMS}"
    CLAIMS="$(claimed_numbers "$RAW_CLAIMS")"
    HIGH_WATER="$(allocated_high_water)"
    if [ -z "$CHANGE_NUMBER" ]; then
        CHANGE_NUMBER="$(next_number)"; AUTO_NUMBER=true
    fi
    NUM="$(printf '%03d' "$CHANGE_NUMBER")"
    if [ "$AUTO_NUMBER" = true ]; then
        # Refresh branch claims in case a branch was created outside the numbering lock.
        REREAD_FOREIGN=true
        REFRESHED="$(list_claimed)" || exit 1
        CLAIMS="$(claimed_numbers "$REFRESHED${COMMITTED_CLAIMS:+$'\n'$COMMITTED_CLAIMS}" "$RAW_CLAIMS")"
        while OWNER="$(number_owner "$CHANGE_NUMBER")"; do
            CHANGE_NUMBER="$(number_after "$CHANGE_NUMBER")"
            NEXT="$(printf '%03d' "$CHANGE_NUMBER")"
            echo "[prdkit] Notice: change number $NUM taken by $OWNER, using $NEXT" >&2
            NUM="$NEXT"
        done
    fi
    CHANGE_ID="$NUM-$SLUG"
fi
is_change_id "$CHANGE_ID" || { echo "Error: '$CHANGE_ID' is not a valid change id" >&2; exit 1; }
if $HAS_GIT && { ! confirmed_tip="$(allocation_policy_tip)" || [ "$confirmed_tip" != "$POLICY_TIP" ]; }; then
    echo '[prdkit] Error: the integration tip moved during allocation; retry.' >&2
    exit 1
fi
BRANCH_NAME="$CHANGE_ID"

while IFS= read -r checkout; do
    if [ -e "$checkout/specs/changes/$CHANGE_ID.md" ] || [ -L "$checkout/specs/changes/$CHANGE_ID.md" ]; then
        echo "[prdkit] Error: $checkout/specs/changes/$CHANGE_ID.md already exists; it is never overwritten." >&2
        exit 1
    fi
done <<< "$CHECKOUTS"

if [ -z "$CODE_LENGTH" ] && [ "$AUTO_NUMBER" = false ]; then
    while IFS="$SPEC_SEP" read -r index _ _ _ _ source; do
        spec_archive_log_covers "$index" "$NUM" || continue
        cutoff="${index%% *}"
        source="${source:-.prdkit/history/archive.md}"
        if [ "$CHANGE_NUMBER" -le "$cutoff" ]; then
            printf '[prdkit] Error: change number %s is reserved: %s condenses the log through %03d; omit --number or use a number above %03d.\n' "$NUM" "$source" "$cutoff" "$HIGH_WATER" >&2
        else
            printf '[prdkit] Error: change number %s is reserved by the condensed log index in %s; omit --number or use a number above %03d.\n' "$NUM" "$source" "$HIGH_WATER" >&2
        fi
        exit 1
    done <<< "$ARCHIVE_DETAILS"
    if [ "$CHANGE_NUMBER" -le "$HIGH_WATER" ]; then
        printf '[prdkit] Error: change number %s is at or below the allocated high-water mark %03d; omit --number or use a number above %03d.\n' "$NUM" "$HIGH_WATER" "$HIGH_WATER" >&2
        exit 1
    fi
    # Branch and current-layout planned reservations can still be overridden.
    # An old-layout plan cannot be reassigned to a different change.
    HOLDERS=""
    while IFS=$'\t' read -r held_number held_line; do
        [ "$held_number" = "$CHANGE_NUMBER" ] || continue
        case "$held_line" in
            'unparsed skipped entry '*)
                printf '[prdkit] Error: change number %s is reserved by %s, which does not parse; omit --number or choose a different number.\n' \
                    "$NUM" "${held_line#unparsed }" >&2
                exit 1 ;;
            'unparsed '*)
                held_line="${held_line#unparsed }"
                printf '[prdkit] Error: invalid change number in %s (expected three to nine ASCII decimal digits before the hyphen). %s\n' \
                    "$held_line" "$(claim_remedy "$held_line")" >&2
                exit 1 ;;
        esac
        held="${held_line##* }"
        case "$held_line" in
            "planned in the spec "*)
                case "${held#*-}" in "$SLUG"|'') continue ;; esac ;;
        esac
        case "$held_line" in
            'old-layout plan '*)
                [ "${held#*-}" = "$SLUG" ] && continue
                printf '[prdkit] Error: change number %s is reserved by an old-layout plan: %s; choose a different number.\n' "$NUM" "$held" >&2
                exit 1 ;;
        esac
        case "; $HOLDERS; " in *"; $held_line; "*) continue ;; esac
        HOLDERS="${HOLDERS:+$HOLDERS; }$held_line"
    done <<< "$CLAIMS"
    [ -z "$HOLDERS" ] || echo "[prdkit] Notice: change number $NUM is also held by $HOLDERS; --number overrides it" >&2
fi

WORKTREE_PATH="$REPO_ROOT"
CREATED_WORKTREE=false
TEMPLATE=.prdkit/templates/change-template.md
SCAFFOLD=.prdkit/scripts/bash/outcome-checkpoint.md
POINTER='<!-- Outcome checkpoint format: .prdkit/scripts/bash/outcome-checkpoint.md -->'
if kit_source_mode "$REPO_ROOT"; then
    TEMPLATE=templates/change-template.md
    SCAFFOLD=scripts/outcome-checkpoint.md
fi
TODAY="${PRDKIT_TODAY:-$(date +%Y-%m-%d)}"
RECORD_TMP="$(mktemp -d)"
RENDERED_RECORD="$RECORD_TMP/record"
stage_record_input() { # project-relative path, temp path, pinned start commit
    local path="$1" staged="$2" rev="$3" entry oid type parent rows meta name
    local paths=("$path")
    entry="$(_spec_history_git "$REPO_ROOT" cat-file --batch-check --follow-symlinks <<< "$rev:$path")" || return 1
    read -r oid type _ <<< "$entry"
    case "$oid" in
        dangling|loop|notdir|symlink)
            # A link that cannot be followed. In a partial clone any link or target
            # along the chain may be an object that was never fetched, so only an
            # ordinary clone keeps the built-in fallback.
            ! partial_clone "$REPO_ROOT"
            return ;;
    esac
    [ "$type" != blob ] || { _spec_history_git "$REPO_ROOT" cat-file blob "$oid" > "$staged"; return; }
    [ "$type" = missing ] || return 0
    # Batch mode reports both absent paths and missing objects as "missing". Keep the
    # fallback only if the tree shows no entry for the path and no symlink on the path
    # itself or one of its exact ancestors.
    parent="$path"
    while [[ "$parent" = */* ]]; do
        parent="${parent%/*}"
        paths+=("$parent")
    done
    rows="$(verify_lines _spec_history_git "$REPO_ROOT" ls-tree -t "$rev" -- "${paths[@]}")" || return 1
    while IFS=$'\t' read -r meta name; do
        [ "$name" != "$path" ] || return 1
        [[ "$meta" = '120000 '* ]] || continue
        for parent in "${paths[@]}"; do [ "$name" != "$parent" ] || return 1; done
    done <<< "$rows"
}
partial_clone() { # root -> 0 when a promisor remote may hold objects not stored locally
    git -C "$1" config --get extensions.partialclone >/dev/null 2>&1 && return 0
    git -C "$1" config --name-only --get-regexp '^remote\..*\.partialclonefilter$' >/dev/null 2>&1 && return 0
    git -C "$1" config --bool --get-regexp '^remote\..*\.promisor$' 2>/dev/null | grep ' true$' >/dev/null
}
record_input() { # project-relative path, temp path, optional pinned start commit
    local path="$1" staged="$2"
    if [ -n "${3:-}" ]; then
        if ! stage_record_input "$path" "$staged" "$3"; then
            printf '[prdkit] Error: cannot read %s at %s from local Git objects; make the committed file available locally and retry.\n' "$path" "$3" >&2
            return 1
        fi
        [ ! -f "$staged" ] || path="$staged"
    fi
    printf '%s\n' "$path"
}
render_record() {
    local template="$1" scaffold="$2" snippet=""
    if $PROGRAMME && [ -f "$scaffold" ] && verify_lf_file "$scaffold"; then snippet="$scaffold"; fi
    if [ -f "$template" ]; then
        review_file_without_nul "$template" || return 1
        LC_ALL=C PK_INTENT="$INTENT" PK_TODAY="$TODAY" PK_SCAFFOLD="$snippet" PK_POINTER="$POINTER" \
            awk -v programme="$PROGRAMME" "$SPEC_SKIP_AWK"'
            function scaffold(    row, rc, n, file) {
                file = ENVIRON["PK_SCAFFOLD"]
                if (file == "") exit 1
                while ((rc = (getline row < file)) > 0) { print row; n++ }
                if (rc < 0 || !n) exit 1
                close(file)
            }
            {
                # Emit LF text even for CRLF templates or a missing final terminator.
                sub(/\r$/, "")
                lines[NR] = $0
                # Recognize the kit comments only when not already inside an example.
                outside = !fence && !comment
                hidden = spec_skip($0)
                if (outside && /^<!-- (A programme or continuing follow-up queue \(|For a programme\/continuing follow-up queue,)/)
                    obsolete = 1
                if (obsolete && !fence && $0 == "### Outcome checkpoint") unsupported = 1
                if (!comment) obsolete = 0
                if (outside && $0 == ENVIRON["PK_POINTER"]) {
                    if (state && !slot) slot = NR
                }
                if (!hidden && /^## /) state = ($0 == "## State")
                if (!hidden && state && $0 == "### Outcome checkpoint") has_block = 1
                # A safe slot follows a line that leaves neither a comment nor a fence open.
                if (!fence && !comment) {
                    safe = NR + 1
                    if (state) state_end = safe
                }
            }
            END {
                if (unsupported) exit 2
                # Use the stock pointer as the insertion slot; otherwise stay in State.
                at = slot ? slot : state_end ? state_end : safe ? safe : 1
                if (programme != "true" || has_block) at = 0
                for (i = 1; i <= NR + 1; i++) {
                    if (i == at) {
                        if (!state_end) print "\n## State\n"
                        scaffold()
                        if (i == slot) continue
                    }
                    if (i > NR) break
                    text = lines[i]
                    if (i == 1 && text ~ /^# Change:/) text = "# Change: " ENVIRON["PK_INTENT"]
                    if (text ~ /^\*\*Opened\*\*: <date>/) {
                        date_at = index(text, "<date>")
                        text = substr(text, 1, date_at - 1) ENVIRON["PK_TODAY"] substr(text, date_at + length("<date>"))
                    }
                    print text
                }
            }
        ' "$template"
    else
        printf '# Change: %s\n\n**Opened**: %s\n' "$INTENT" "$TODAY" || return 1
        if $PROGRAMME; then [ -n "$snippet" ] && printf '\n## State\n\n' && cat "$snippet"; fi
    fi
}
prepare_record() ( # optional pinned start commit for a fresh worktree
    set -o pipefail
    local template scaffold="" tag_row line issue render_status=0
    template="$(record_input "$TEMPLATE" "$RECORD_TMP/template" "${1:-}")" || exit 1
    if $PROGRAMME; then
        scaffold="$(record_input "$SCAFFOLD" "$RECORD_TMP/scaffold" "${1:-}")" || exit 1
    fi
    render_record "$template" "$scaffold" > "$RENDERED_RECORD" || render_status=$?
    if [ "$render_status" -eq 2 ]; then
        echo "[prdkit] Error: Unsupported change template scaffold; use the current outcome checkpoint pointer: $POINTER" >&2
        exit 1
    fi
    if [ "$render_status" -ne 0 ] || ! verify_lf_file "$RENDERED_RECORD"; then
        echo "[prdkit] Error: could not render the change record; check the change template and the installed outcome checkpoint snippet." >&2
        exit 1
    fi
    tag_row="$(spec_change_metadata "$RENDERED_RECORD" create)" || {
        echo "[prdkit] Error: could not validate Tags in the rendered record from $TEMPLATE." >&2
        exit 1
    }
    IFS="$SPEC_SEP" read -r _ _ line issue <<< "$tag_row"
    if [ -n "$issue" ]; then
        echo "[prdkit] Error: $TEMPLATE:$line: $issue." >&2
        exit 1
    fi
)
if $NO_BRANCH; then
    prepare_record
    BRANCH_NAME=""
    if $HAS_GIT; then BRANCH_NAME="$(git symbolic-ref --quiet --short HEAD 2>/dev/null || true)"; fi
elif [ "$HAS_GIT" = true ]; then
    if git show-ref --verify --quiet "refs/heads/$BRANCH_NAME"; then
        echo "[prdkit] Error: Branch '$BRANCH_NAME' already exists." >&2
        echo "[prdkit] To continue that change, run: git checkout $BRANCH_NAME" >&2
        echo "[prdkit] To open a different change, choose a unique short name." >&2
        exit 1
    fi
    # A linked worktree has a per-checkout git dir that differs from the common dir.
    IN_LINKED_WORKTREE=false
    GIT_DIR_ABS="$(CDPATH="" cd "$(git rev-parse --git-dir)" 2>/dev/null && pwd -P)" || GIT_DIR_ABS=""
    GIT_COMMON_ABS="$(CDPATH="" cd "$(git rev-parse --git-common-dir)" 2>/dev/null && pwd -P)" || GIT_COMMON_ABS=""
    if [ -n "$GIT_DIR_ABS" ] && [ -n "$GIT_COMMON_ABS" ] && [ "$GIT_DIR_ABS" != "$GIT_COMMON_ABS" ]; then
        IN_LINKED_WORKTREE=true
    fi
    if [ "$NO_WORKTREE" = true ] || [ "$IN_LINKED_WORKTREE" = true ]; then
        # Explicit opt-out, or already isolated: create the branch in place (no nesting).
        prepare_record
        git checkout -q -b "$BRANCH_NAME"
    else
        # Stage the record from the same committed template the new checkout will inherit.
        worktree_base="$(git rev-parse --verify HEAD)"
        prepare_record "$worktree_base"
        WORKTREE_DIR="$REPO_ROOT/.worktrees/$BRANCH_NAME"
        mkdir -p "$REPO_ROOT/.worktrees"
        if ! git check-ignore -q .worktrees 2>/dev/null; then
            if [ -s "$REPO_ROOT/.gitignore" ] && [ -n "$(tail -c 1 "$REPO_ROOT/.gitignore")" ]; then
                echo >> "$REPO_ROOT/.gitignore"
            fi
            echo ".worktrees/" >> "$REPO_ROOT/.gitignore"
            echo "[prdkit] Added '.worktrees/' to .gitignore so isolated worktrees stay untracked." >&2
        fi
        if WT_ERR="$(git worktree add "$WORKTREE_DIR" -b "$BRANCH_NAME" "$worktree_base" 2>&1 >/dev/null)"; then
            WORKTREE_PATH="$WORKTREE_DIR"
            CREATED_WORKTREE=true
        else
            echo "[prdkit] Warning: Could not create a worktree at $WORKTREE_DIR:" >&2
            echo "[prdkit]   ${WT_ERR:-unknown git error}" >&2
            if git worktree list --porcelain | grep '^prunable' >/dev/null; then
                echo "[prdkit] Inspect stale registrations with cleanup-change.sh --prune before retrying." >&2
                exit 1
            fi
            # Falling back switches the MAIN checkout onto the new branch; never do that
            # on top of uncommitted work.
            if [ -n "$(git status --porcelain --untracked-files=all 2>/dev/null)" ]; then
                echo "[prdkit] ERROR: The current checkout has uncommitted changes (tracked or untracked); refusing to fall back to 'git checkout -b' (it would carry your work onto the new branch)." >&2
                echo "[prdkit] Fix the worktree failure above, commit or stash first, or pass --no-worktree explicitly." >&2
                exit 1
            fi
            echo "[prdkit] Falling back to 'git checkout -b' in the current checkout." >&2
            prepare_record
            # A failed `worktree add -b` can leave the new branch behind. Never
            # adopt an ambiguous branch as a freshly minted coded change.
            if git show-ref --verify --quiet "refs/heads/$BRANCH_NAME"; then
                if [ -n "$CODE_LENGTH" ]; then
                    echo "[prdkit] Error: branch '$BRANCH_NAME' already exists; inspect it before retrying." >&2
                    exit 1
                fi
                git checkout -q "$BRANCH_NAME"
            else
                git checkout -q -b "$BRANCH_NAME"
            fi
        fi
    fi
else
    prepare_record
    echo "[prdkit] Warning: Git repository not detected; skipped branch creation for $BRANCH_NAME" >&2
fi

CHANGES_DIR="$WORKTREE_PATH/specs/changes"
CHANGE_FILE="$CHANGES_DIR/$CHANGE_ID.md"
mkdir -p "$CHANGES_DIR"
if [ -e "$CHANGE_FILE" ] || [ -L "$CHANGE_FILE" ]; then
    echo "[prdkit] Error: $CHANGE_FILE already exists; it is never overwritten." >&2
    exit 1
fi
# Refuse a file/symlink created after the existence check, including by an external writer.
if ! (set -C; cat "$RENDERED_RECORD" > "$CHANGE_FILE"); then
    echo "[prdkit] Error: could not create $CHANGE_FILE; existing records are never overwritten." >&2
    exit 1
fi
# The branch and record now claim the ID; the next run may allocate its own.
release_number_lock

# A new worktree starts from committed HEAD: owner context still uncommitted under specs/ in this
# checkout (a fresh inbox line, a spec edit) is not in it. Name it so the agent carries it over.
UNCARRIED=()
if [ "$CREATED_WORKTREE" = true ]; then
    while IFS= read -r -d '' entry; do
        UNCARRIED+=("${entry:3}")
    done < <(git -C "$REPO_ROOT" status --porcelain=v1 -z --untracked-files=all --no-renames -- specs 2>/dev/null)
fi
if [ "${#UNCARRIED[@]}" -gt 0 ]; then
    echo "[prdkit] Warning: uncommitted spec context in $REPO_ROOT is not in the new worktree, which starts from committed HEAD:" >&2
    for entry in "${UNCARRIED[@]}"; do echo "[prdkit]   $entry" >&2; done
    echo "[prdkit] Record what this change needs inside the worktree." >&2
fi

# Symlinked commands (init.sh --symlink) point into the kit checkout, which a new worktree lacks
# until its submodule is initialized there. Say so instead of handing over a worktree whose
# slash commands silently fail to load; never fetch anything here.
if [ "$CREATED_WORKTREE" = true ]; then
    DANGLING=0; KIT_DIR=""
    for link in "$WORKTREE_PATH"/.claude/commands/prdkit*.md "$WORKTREE_PATH"/.opencode/commands/prdkit*.md; do
        { [ -L "$link" ] && [ ! -e "$link" ]; } || continue
        DANGLING=$((DANGLING + 1))
        if [ -z "$KIT_DIR" ]; then
            case "$(readlink "$link")" in
                ../../*/commands/*) KIT_DIR="$(readlink "$link")"; KIT_DIR="${KIT_DIR#../../}"; KIT_DIR="${KIT_DIR%/commands/*}" ;;
            esac
        fi
    done
    if [ "$DANGLING" -gt 0 ]; then
        echo "[prdkit] Warning: $DANGLING slash-command link(s) in the new worktree do not resolve${KIT_DIR:+: they point into $KIT_DIR, which is not checked out there}." >&2
        if [ -n "$KIT_DIR" ] && [ "$(git -C "$WORKTREE_PATH" ls-files -s -- "$KIT_DIR" 2>/dev/null | cut -d' ' -f1)" = 160000 ]; then
            echo "[prdkit]   Fix: git -C $WORKTREE_PATH submodule update --init $KIT_DIR" >&2
        fi
        echo "[prdkit]   Or install command copies, which work in every checkout: bash ${KIT_DIR:-<kit>}/scripts/init.sh --upgrade --copy (in $REPO_ROOT, then commit)." >&2
    fi
fi

if $JSON_MODE; then
    uncarried_json=""
    for entry in ${UNCARRIED[@]+"${UNCARRIED[@]}"}; do
        uncarried_json="$uncarried_json${uncarried_json:+,}\"$(json_escape "$entry")\""
    done
    printf '{"CHANGE_ID":"%s","CHANGE_FILE":"%s","BRANCH_NAME":"%s","WORKTREE_PATH":"%s","UNCARRIED_SPECS":[%s]}\n' \
        "$CHANGE_ID" "$(json_escape "$CHANGE_FILE")" "$(json_escape "$BRANCH_NAME")" "$(json_escape "$WORKTREE_PATH")" "$uncarried_json"
else
    echo "CHANGE_ID: $CHANGE_ID"
    echo "CHANGE_FILE: $CHANGE_FILE"
    echo "BRANCH_NAME: $BRANCH_NAME"
    echo "WORKTREE_PATH: $WORKTREE_PATH"
fi
if [ "$CREATED_WORKTREE" = true ]; then
    echo "[prdkit] Change '$CHANGE_ID' lives in an isolated worktree." >&2
fi
echo "[prdkit] Continue all work for this change inside: $WORKTREE_PATH" >&2
