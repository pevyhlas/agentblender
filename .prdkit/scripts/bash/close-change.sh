#!/usr/bin/env bash
# close-change.sh — Close a reviewed change with one commit: refuse unless
# check-review.sh passes at HEAD, then write the change's log entry and delete its record.
# Run it once the current head is approved and before the final push, so required checks
# run once on the closed head. It commits in the current checkout only; it never pushes, merges
# or removes a worktree (cleanup-change.sh does that after merge, or --closed for every closed change).
# The closing commit uses the checkout's ambient Git identity. To use an agent identity, set
# GIT_AUTHOR_NAME, GIT_AUTHOR_EMAIL, GIT_COMMITTER_NAME and GIT_COMMITTER_EMAIL for this invocation.
#
# Usage: close-change.sh [--pr <locator>] [--base <rev>] [--date YYYY-MM-DD] [-m <message>] <change-id> "<log text>"
#        close-change.sh --before-review --pr <url> [--date YYYY-MM-DD] [-m <message>] <change-id> "<log text>"
#        close-change.sh --ride-along --pr <url> [--date YYYY-MM-DD] [-m <message>] <record-id> "<log text>"
#   In GitHub mode --pr is required. Local mode appends the reviewed commit to the row.
#   --before-review closes a single-PR change before its final review: the same preflight and
#   structural pass, without the host approval requirement. The gate reads the closed record at
#   the close's parent. The final head must pass CI and review; later fixes may need fresh
#   approvals or a higher tier. Do not combine with --ride-along.
#   --ride-along closes an unchanged record from the trusted default inside the PR for
#   the carrier change named by the current branch. A same-repo record must no longer be
#   specified; a distributed record must be specified and every listed PR merged or dropped.
#   <log text> follows "- <date> <id>: " on the entry: "<intent> — <IDs and parts> — <disposition> — <PR>".
#   The entire row is at most 200 characters. Omit **Tags**: the helper appends valid header tags.
#   The entry is its own file, .prdkit/history/log/<id>.md, so two branches that
#   each close a change never conflict; compaction folds entries into .prdkit/history/log.md (compact.md).
#   Exit 0 closed locally; rerun the gate on the new head, 1 refused or failing, 2 usage.
#
# Invariants:
# Require a host pass in GitHub mode or a structural pass in local mode before writing;
# --before-review requires the structural pass in both modes.
# Closing does not grant host authority or approve the new head.
# Refuse a dirty record, pre-existing staged changes and symlinked close paths at preflight.
# Publish a complete per-change log entry without replacing an existing entry. An entry
# write failure stops before staging, deleting the record or committing.
#
# Threat model:
# Include competing entry creation and interrupted closes; entry publication is not a
# transaction with the Git index and commit. Failure after publication can leave the entry,
# staged edits or a closing commit. No protection against a hostile checkout writer.
set -euo pipefail
SCRIPT_DIR="$(CDPATH="" cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/common.sh"
source "$SCRIPT_DIR/spec-lib.sh"
source "$SCRIPT_DIR/manifest-host-lib.sh"
source "$SCRIPT_DIR/review-policy-lib.sh"
usage="Usage: close-change.sh [--ride-along|--before-review] [--pr <locator>] [--base <rev>] [--date YYYY-MM-DD] [-m <message>] <change-id> \"<log text>\" (whole row at most $SPEC_CLOSE_ROW_MAX characters; --pr required for GitHub)"
github_usage="Usage: close-change.sh --pr <url> [--base <rev>] [--date YYYY-MM-DD] [-m <message>] <change-id> \"<intent> — <IDs and parts> — <disposition> — <PR>\" (whole row at most $SPEC_CLOSE_ROW_MAX characters)"
base_args=(); base=""; pr=""; day=""; message=""; id=""; text=""; options=true; ride_along=false; before_review=false
while [ "$#" -gt 0 ]; do
    if $options; then
        case "$1" in
            --pr|--base|--date|-m|--message)
                [ "$#" -gt 1 ] || { echo "$usage" >&2; exit 2; }
                case "$1" in --pr) pr="$2" ;; --base) base="$2"; base_args=(--base "$2") ;; --date) day="$2" ;; *) message="$2" ;; esac
                shift 2; continue ;;
            --ride-along) ride_along=true; shift; continue ;;
            --before-review) before_review=true; shift; continue ;;
            --help|-h)
                printf '%s\n' "$usage" \
                    "--before-review closes before the final review: structural pass only, no host approval requirement." \
                    "--ride-along closes a merged non-specified record or a ready distributed record in another change's PR." \
                    "Omit **Tags** from the description; the helper appends header tags." \
                    "Publishing the entry requires hard-link support in .prdkit/history/log/." \
                    "The closing commit uses the checkout's ambient Git identity." \
                    "For an agent identity, set GIT_AUTHOR_NAME, GIT_AUTHOR_EMAIL, GIT_COMMITTER_NAME and GIT_COMMITTER_EMAIL for this invocation." \
                    "Example: GIT_AUTHOR_NAME='Agent' GIT_AUTHOR_EMAIL=agent@example.com GIT_COMMITTER_NAME='Agent' GIT_COMMITTER_EMAIL=agent@example.com bash .prdkit/scripts/bash/close-change.sh --pr https://github.com/owner/repo/pull/1 001-example 'Update behavior — R-01 — complete — #1'"
                exit 0 ;;
            --) options=false; shift; continue ;;
            -*) echo "Unknown option: $1" >&2; exit 2 ;;
        esac
    fi
    if [ -z "$id" ]; then id="$1"; elif [ -z "$text" ]; then text="$1"; else echo "$usage" >&2; exit 2; fi
    shift
done
is_change_id "$id" && [ -n "$text" ] || { echo "$usage" >&2; exit 2; }
[ -n "$day" ] || day="$(spec_today)"
spec_is_date "$day" || { echo "--date takes YYYY-MM-DD (got: $day)" >&2; exit 2; }
refuse() { echo "close-change.sh: $*" >&2; exit 1; }
case "$text" in
    *$'\n'*|*$'\r'*) refuse "the log text is one line" ;;
    *'**Tags**:'*) refuse "omit **Tags** from the description; it is reserved for header tags" ;;
esac
[[ "$text" =~ [^[:space:]] ]] || refuse "the log text must contain a description"
root="$(git rev-parse --show-toplevel 2>/dev/null)" || refuse "not inside a Git checkout"
host="$(install_manifest_writer_host "$root/.prdkit/.manifest")" || exit 2
if [ "$host" = github ] && [ -z "$pr" ]; then echo "$github_usage" >&2; exit 2; fi
carrier="$id"
if $before_review && $ride_along; then refuse "--before-review closes this change's own record; it cannot combine with --ride-along"; fi
if $before_review && [ "$host" = github ]; then
    # The structural preview below deliberately omits --pr.
    source "$SCRIPT_DIR/github-reviews-lib.sh"
    github_review_parse_pr "$pr" || { echo "$RC_ERROR" >&2; exit 2; }
fi
distributed=false; carrier_tip=""
if $ride_along; then
    [ "$host" = github ] || refuse "--ride-along needs host: github"
    [ -z "$base" ] || refuse "--ride-along reads the trusted default; omit --base"
    carrier="$(git -C "$root" symbolic-ref --quiet --short HEAD 2>/dev/null)" || carrier=""
    is_change_id "$carrier" && [ "$carrier" != "$id" ] ||
        refuse "--ride-along runs on the branch of another change (the carrier); never on a branch named after $id"
fi
spec_require_history_layout "$root" || exit 1
spec_objects_local "$root" || refuse "local Git cannot guarantee reads without fetching missing objects"
export GIT_NO_LAZY_FETCH=1 GIT_NO_REPLACE_OBJECTS=1
if [ "$host" = none ]; then export GIT_ALLOW_PROTOCOL=""; fi
reviewed="$(git -C "$root" rev-parse --verify 'HEAD^{commit}')" || refuse "cannot identify the reviewed commit"
pr_args=()
if [ -n "$pr" ]; then pr_args=(--pr "$pr"); fi
if [ "$host" = none ]; then
    case "$pr" in
        *[[:cntrl:]]*|*'**Tags**:'*) refuse "--pr must be a single-line locator without controls or reserved tag markup" ;;
    esac
    binding="$(spec_local_integration "$root" "$base")" ||
        refuse "no readable local integration branch; commit main or master, pass --base <local-integration-branch>, or make the required objects available locally"
    local_tip="${binding#*$'\t'}"
    text="$text — commit $reviewed${pr:+ — PR $pr}"
fi
tips="$(spec_integration_tips "$root")" || refuse "could not identify integration tips"
if [ "$host" = none ]; then tips="$tips"$'\n'"$local_tip"; fi
spec_require_history_tips "$root" "$tips" || exit 1
path="specs/changes/$id.md"; history=".prdkit/history"; log="$history/log.md"; entry="$history/log/$id.md"
check_paths() {
    local component
    for component in specs specs/changes "$path" .prdkit "$history" "$history/log" "$entry" "$log" "$history/archive.md"; do
        [ ! -L "$root/$component" ] || refuse "symlinked close path: $component"
    done
}
check_paths
working_index="$(spec_archive_log_index "$root")" || refuse "could not read the condensed log index"
committed_indexes="$(spec_archive_log_integration "$root" "$tips")" || refuse "could not read the condensed log index"
while IFS= read -r index; do
    if [ -n "$index" ] && spec_archive_log_covers "$index" "$id"; then
        refuse "$id is already closed: its number is condensed in .prdkit/history/archive.md"
    fi
done <<< "$working_index"$'\n'"$committed_indexes"
GIT_OPTIONAL_LOCKS=0 git -C "$root" diff --quiet "$reviewed" -- "$path" ||
    refuse "$path has uncommitted edits: commit the record edits first; the check reads committed state"
verify_lf_file "$root/$path" || refuse "invalid record $path: expected non-empty LF-terminated text"
record_oid="$(verify_lines git -C "$root" rev-parse --verify "$reviewed:$path")" ||
    refuse "cannot identify record $path at HEAD"
tag_row="$(verify_lines spec_change_metadata "$root/$path" tags)" ||
    refuse "cannot read tags from $path"
IFS="$SPEC_SEP" read -r tag_kind tags tag_line tag_issue <<< "$tag_row"
[ "$tag_kind" = tags ] || refuse "incomplete tag metadata from $path"
[ -z "$tag_issue" ] || refuse "$path:$tag_line: $tag_issue"
# Escape emphasis and the GFM bare-link prefix in otherwise safe, literal tag values.
tags="${tags//_/\\_}"; tags="${tags//www./www\\.}"
row="- $day $id: $text${tags:+ · **Tags**: $tags}"
length="$(LC_ALL=C awk "$SPEC_CLOSE_LENGTH_AWK"'{ print close_length($0) }' <<< "$row")"
if [ "$length" -gt "$SPEC_CLOSE_ROW_MAX" ]; then
    if [ "$host" = none ]; then
        refuse "the log row is $length characters, over $SPEC_CLOSE_ROW_MAX: shorten the description or omit the optional PR locator; the reviewed commit is recorded automatically"
    fi
    refuse "the log row is $length characters, over $SPEC_CLOSE_ROW_MAX: keep \"<intent> — <IDs and parts> — <disposition> — <PR>\"; details stay in the PR"
fi
record_hash="$(verify_lines git -C "$root" hash-object --no-filters -- "$root/$path")" ||
    refuse "cannot hash record $path"
[[ "$record_oid" =~ ^[0-9a-f]{40}([0-9a-f]{24})?$ && "$record_hash" = "$record_oid" ]] ||
    refuse "record $path does not match the bytes at HEAD"
git -C "$root" diff --cached --quiet || refuse "other changes are staged; commit or unstage them, so this commit holds only the record and its log entry"
existing="$(verify_lines git -C "$root" ls-tree --name-only "$reviewed" -- ":(literal)$entry")" ||
    refuse "could not check for $entry at HEAD"
if [ -e "$root/$entry" ] || [ -n "$existing" ]; then
    refuse "the log already has an entry for $id"
fi
if git -C "$root" check-ignore -q -- "$entry"; then
    refuse "$entry is ignored by Git; track .prdkit/history/ and ignore only local state such as .prdkit/cache/"
elif [ "$?" -ne 1 ]; then
    refuse "could not check ignore rules for $entry"
fi
check_folded_log() {
    if [ ! -f "$1" ] || ! verify_lf_file "$1"; then
        refuse "invalid $log: expected non-empty LF-terminated text"
    fi
    # Do not use grep -q: finding a match early can mask a later read failure.
    if grep "^- [0-9-]* $id:" "$1" >/dev/null; then
        refuse "the log already has an entry for $id"
    elif [ "$?" -ne 1 ]; then
        refuse "could not check $log for an existing entry"
    fi
}
if [ -e "$root/$log" ]; then check_folded_log "$root/$log"; fi
# Only a successful literal tree lookup with no row means absent. The file
# can be committed and deliberately not materialized in a sparse checkout.
folded="$(verify_lines git -C "$root" ls-tree "$reviewed" -- ":(literal)$log")" ||
    refuse "could not check for $log at HEAD"
if [ -n "$folded" ]; then
    meta="${folded%%$'\t'*}"
    [[ "${folded#*$'\t'}" = "$log" && "$meta" =~ ^100(644|755)\ blob\ [0-9a-f]{40}([0-9a-f]{24})?$ ]] ||
        refuse "invalid $log at HEAD"
    snapshot="$(mktemp)" || refuse "cannot allocate preflight scratch"
    trap 'rm -f "$snapshot"' EXIT
    git -C "$root" cat-file blob "${meta##* }" > "$snapshot" ||
        refuse "could not read $log at HEAD"
    check_folded_log "$snapshot"
    rm -f "$snapshot"
    trap - EXIT
fi
if [ "$host" = none ]; then default="$local_tip"
else default="$(spec_default_branch "$root")" || refuse "could not identify the default branch"; fi
if $ride_along; then
    # The closed record is the trusted default copy, unchanged on this branch.
    [ -n "$default" ] || refuse "--ride-along needs the trusted default branch"
    existing="$(verify_lines git -C "$root" ls-tree "$default" -- ":(literal)$path")" ||
        refuse "could not check for $path on $default"
    [ "$existing" = "100644 blob $record_oid"$'\t'"$path" ] ||
        refuse "$path must be on $default and unchanged on this branch to ride along"
    delivery="$(spec_change_metadata "$root/$path" carrier 2>/dev/null)" ||
        refuse "cannot read the delivery markup of $path"
    if LC_ALL=C grep -qx "scope${SPEC_SEP}Delivery${SPEC_SEP}cross-repo" <<< "$delivery"; then
        distributed=true
        topology="$(install_manifest_spec_root "$root/.prdkit/.manifest")" || exit 2
        [ -n "$topology" ] || refuse "--ride-along needs a committed spec-root (multi-repository spec mode)"
        ride_tasks="$(spec_specified_tasks "$root/$path")" && [ -n "$ride_tasks" ] && [ "$ride_tasks" != - ] ||
            refuse "$path is not specified; only a specified distributed record rides along"
    else
        review_topology_runtime "$SCRIPT_DIR" ||
            refuse "cannot prepare a carrier close: install or upgrade Product-Kit and use Python 3.11 or newer"
        carrier_tip="$(git -C "$root" rev-parse --verify 'refs/remotes/origin/HEAD^{commit}')" ||
            refuse "--ride-along needs the trusted default at origin/HEAD"
        carrier_work="$(mktemp -d)" || refuse "cannot allocate carrier close scratch"
        trap 'rm -rf "$carrier_work"' EXIT
        python3 -I -B -X utf8 "$SCRIPT_DIR/spec_topology.py" carrier-preflight "$carrier_work" \
            "$root" "$carrier_tip" "$reviewed" "$carrier" "$id" ||
            refuse "cannot prepare a carrier close for $id"
        rm -rf "$carrier_work"; trap - EXIT
    fi
elif [ -n "$default" ]; then
    existing="$(verify_lines git -C "$root" ls-tree "$default" -- ":(literal)$path")" ||
        refuse "could not check for $path on $default"
    if [ -n "$existing" ]; then
        meta="${existing%%$'\t'*}"
        if ! [[ "${existing#*$'\t'}" = "$path" && "$meta" =~ ^100(644|755)\ blob\ [0-9a-f]{40}([0-9a-f]{24})?$ ]] ||
            ! default_record="$(verify_lines git -C "$root" cat-file blob "${meta##* }" 2>/dev/null)" ||
            ! default_tasks="$(spec_specified_tasks <<< "$default_record" 2>/dev/null)" || [ "$default_tasks" = - ]; then
            if [ "$host" = none ]; then
                refuse "$path is already on ${binding%%$'\t'*}: close a previously integrated record as part of the next relevant change"
            fi
            refuse "$path is already on $default: a change merged with its record closes inside the next relevant PR, before that PR's final review (close-change.sh --ride-along; review.md, Closing)"
        fi
    fi
fi
open_tasks="$(spec_specified_tasks "$root/$path")" || refuse "could not check the Step and Tasks in $path at HEAD"
# A distributed record's tasks close by their PRs' terminal state (readiness below), not checkboxes.
if $distributed; then open_tasks=0; fi
case "$open_tasks" in
    -|0) ;;
    *) refuse "$path is specified and still has open tasks: finish or delete its tasks, or change Step for an owner disposition, first" ;;
esac

# Check the actual resolved base inside the gate as well as the frozen preflight tips.
# --before-review runs the gate without --pr: the same record and history checks, no host approvals.
check_args=(${pr_args[@]+"${pr_args[@]}"})
if $before_review; then check_args=(); fi
check() {
    local checker=("$SCRIPT_DIR/check-review.sh")
    if kit_source_mode "$root"; then
        checker=("$SCRIPT_DIR/maintainer/dev.sh" check-review)
    else
        checker+=(--repo "$root")
    fi
    PRDKIT_CLOSE_CHECK_HISTORY=1 PRDKIT_CLOSE_EXPECT_HOST="$host" PRDKIT_CLOSE_EXPECT_BASE="${local_tip:-}" \
        bash "${checker[@]}" \
        ${check_args[@]+"${check_args[@]}"} --head "$reviewed" ${base_args[@]+"${base_args[@]}"} "$carrier" 2>&1
}
check_structural() { check || [ "$?" -eq 3 ]; } # exit 3 is a passing preview without host authority
if [ "$host" = none ] || $before_review; then
    if ! out="$(check_structural)" || [ -z "$out" ]; then
        printf '%s\n' "$out" >&2
        refuse "check-review.sh did not pass structurally at $reviewed"
    fi
# Hosted checks can return complete problem lines with a failing status.
# Validate the stream separately; pipefail still refuses either failure.
elif ! out="$(check | verify_lines cat)" || [ -z "$out" ]; then
    printf '%s\n' "$out" >&2
    refuse "check-review.sh does not pass at HEAD; resolve its problems and meet the tier's approval minimum first"
fi
if $distributed; then
    # Every PR the record lists is merged, or closed unmerged with owner drops, now.
    ready_work="$(mktemp -d)" || refuse "cannot allocate readiness scratch"
    trap 'rm -rf "$ready_work"' EXIT
    ready_status=""; ready_summary=""
    if command -v python3 >/dev/null && [ -f "$SCRIPT_DIR/spec_topology.py" ] &&
        python3 -I -B -X utf8 "$SCRIPT_DIR/spec_topology.py" readiness "$ready_work" "$root" "$topology" "$id" \
            2>/dev/null; then
        IFS= read -r ready_status < "$ready_work/topology-status" || ready_status=""
        IFS= read -r ready_summary < "$ready_work/topology-summary" || ready_summary=""
    fi
    rm -rf "$ready_work"; trap - EXIT
    [ "$ready_status" = verified ] ||
        refuse "cannot ride along: ${ready_summary:-$id: cannot read its PR states}"
    printf '%s\n' "$ready_summary"
fi
check_reviewed_head() {
    [ "$(git -C "$root" rev-parse --verify HEAD)" = "$reviewed" ] ||
        refuse "HEAD moved after the review check; rerun close for the intended commit"
}
check_reviewed_inputs() {
    check_reviewed_head
    git -C "$root" diff --cached --quiet "$reviewed" -- &&
        git -C "$root" diff --quiet "$reviewed" -- "$path" &&
        [ "$(git -C "$root" hash-object --no-filters -- "$root/$path")" = "$record_oid" ] ||
        refuse "the record or staged inputs changed during review; rerun close from committed inputs"
    if [ "$host" = none ]; then
        [ "$(install_manifest_writer_host "$root/.prdkit/.manifest")" = "$host" ] &&
            [ "$(spec_local_integration "$root" "$base")" = "$binding" ] ||
            refuse "the local integration policy or installation mode changed during review; rerun close"
    fi
    if [ -n "$carrier_tip" ]; then
        [ "$(git -C "$root" rev-parse --verify 'refs/remotes/origin/HEAD^{commit}')" = "$carrier_tip" ] &&
            [ "$(git -C "$root" symbolic-ref --quiet HEAD)" = "refs/heads/$carrier" ] ||
            refuse "the trusted default or carrier branch moved during review; rerun close"
    fi
}
check_paths
check_reviewed_inputs
# The process cwd pins a directory just like a directory descriptor. Verify
# its physical identity *after* entering it, before any relative write.
publish_entry() (
    cd -P "$root/$history" && [ "$(pwd -P)" = "$root/$history" ] || exit 1
    created_log=false
    if [ ! -d ./log ]; then mkdir ./log || exit 1; created_log=true; fi
    [ ! -L ./log ] && cd -P ./log && [ "$(pwd -P)" = "$root/.prdkit/history/log" ] || exit 1
    if $created_log; then
        # Restore an initially absent log on refusal. rmdir preserves concurrent entries.
        trap 'if [ "$?" -ne 0 ] && [[ . -ef "$root/.prdkit/history/log" ]]; then rmdir "$root/.prdkit/history/log" 2>/dev/null || :; fi' EXIT
    fi
    stage="$(mktemp -d .close-XXXXXXXX)" || exit 1
    (
        cd -P "./$stage" && [ "$(pwd -P)" = "$root/.prdkit/history/log/$stage" ] || exit 1
        # Keep cleanup in the private cwd even if that directory gets moved.
        # shellcheck disable=SC2329 # called by the EXIT trap
        cleanup_stage() {
            rm -f "./$id.md"
            if [[ . -ef "$root/.prdkit/history/log/$stage" ]]; then rmdir "$root/.prdkit/history/log/$stage"; fi
        }
        trap cleanup_stage EXIT
        set -C
        cat <<< "$row" > "./$id.md" || exit 1
        # Pin the publishing cwd separately. A moved stage can make its source
        # disappear, but can never redirect the destination to its new parent.
        (
            cd -P "$root/.prdkit/history/log" && [ "$(pwd -P)" = "$root/.prdkit/history/log" ] || exit 1
            if [ "$host" = none ] || [ -n "$carrier_tip" ]; then check_reviewed_inputs; fi
            if ! ln "./$stage/$id.md" .; then
                if [ -e "./$id.md" ] || [ -L "./$id.md" ]; then exit 3; fi
                exit 4
            fi
        ) || exit "$?"
        [[ ! -L "$root/$entry" && "./$id.md" -ef "$root/$entry" ]]
    )
)
(
    if kit_source_mode "$root" && [ ! -e "$root/.prdkit" ]; then mkdir "$root/.prdkit" || exit 1; fi
    cd -P "$root/.prdkit" && [ "$(pwd -P)" = "$root/.prdkit" ] || exit 1
    if [ ! -d ./history ]; then
        mkdir ./history || exit 1
        trap 'if [ "$?" -ne 0 ] && [ ! -L ./history ]; then rmdir ./history 2>/dev/null || :; fi' EXIT
    fi
    publish_entry
) || {
    case $? in
        3) refuse "the log already has an entry for $id; nothing was deleted or committed" ;;
        4) refuse "could not create the hard link for $entry; nothing was deleted or committed. Closing requires hard-link support in .prdkit/history/log/" ;;
        *) refuse "could not write $entry; nothing was deleted or committed" ;;
    esac
}
check_paths
check_reviewed_inputs
git -C "$root" add -- "$entry"
git -C "$root" rm -q -- "$path"
commit_args=()
if [ -n "$carrier_tip" ]; then
    commit_args=(--trailer "Prdkit-Close-Carrier: $carrier $id" --only -- "$entry" "$path")
fi
if [ "$host" = none ]; then
    check_reviewed_head
    # Commit only the close paths even if another path was staged after preflight.
    commit_args=(--only -- "$entry" "$path")
fi
git -C "$root" commit -q -m "${message:-$id: close (log entry, record deleted)}" \
    ${commit_args[@]+"${commit_args[@]}"} ||
    refuse "the commit failed; the record deletion and the log entry are staged"

head="$(git -C "$root" rev-parse HEAD)"
if [ "$host" = none ]; then
    [ "$(git -C "$root" rev-parse --verify "$head^")" = "$reviewed" ] ||
        refuse "the closing commit $head is not based on the reviewed commit $reviewed"
    printf '%s\n' "$out"
    printf 'Closed %s in %s (reviewed commit %s).\n' "$id" "$head" "$reviewed"
    exit 0
fi
if $distributed; then
    printf 'Closed %s in %s, riding along with %s. Push this commit and rerun check-review.sh for %s; a ride-along close needs fresh approvals on the final head from every role.\n' "$id" "$head" "$carrier" "$carrier"
    exit 0
fi
if $ride_along; then
    printf 'Closed %s in %s, carried by %s. Push this commit and rerun check-review.sh for %s on the final head.\n' "$id" "$head" "$carrier" "$carrier"
    exit 0
fi
if $before_review; then
    printf 'Closed %s in %s before review. Push this commit. The final head must pass CI and the review gate; obtain any fresh approvals it requires.\n' "$id" "$head"
    exit 0
fi
printf 'Closed %s in %s. Push this commit and rerun check-review.sh before merging; obtain any fresh approvals it requires.\n' "$id" "$head"
