#!/usr/bin/env bash
# GitHub mode reads policy from origin/HEAD. Local mode reads committed local policy.
#
# Invariants:
# Use committed policy from the trusted default branch, even for other PR targets.
# In GitHub mode exit 0 requires host authority; a would-pass preview exits 3.
# In local mode exit 0 certifies structure only and grants no review authority.
# Require the exact PR head, its effective tier's approvals and no eligible open objection.
# Independent publisher and lens approvals can carry from the parent of a validated close commit,
# or with an unchanged PR diff under trusted diff-carry policy.
# Only trusted policy (per-PR or that owner's opt-in) lets a T3 owner approval carry from an ancestor. Net
# changes on the policy surface must match the head's single merge base with the trusted target.
# With lenses, only a mapped independent publisher covers an area; T3 requires design.
# Trusted path policy raises the tier from the bound net diff; explicitly required lenses need exact-head approval.
# Trusted path-check bindings require the named App on the exact head and reject ambiguous required names.
# PR-authored record text does not grant approval.
#
# Threat model:
# Include candidate-controlled content and review text, unavailable or partial host reads,
# and revisions moving between runs. Trust the executing code and local Git context;
# this script does not authenticate its own invocation or exclude a hostile checkout writer.
set -euo pipefail
SCRIPT_DIR="$(CDPATH="" cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/common.sh"
source "$SCRIPT_DIR/spec-lib.sh"
source "$SCRIPT_DIR/review-policy-lib.sh"
source "$SCRIPT_DIR/manifest-host-lib.sh"
cross_repo_read_token="${PRDKIT_CROSS_REPO_READ_TOKEN:-}"
unset PRDKIT_CROSS_REPO_READ_TOKEN
json=false; diagnostics=false; head_ref=HEAD; base_ref=""; repo=.; id=""
pr_url=""; online=false; owner_scope=false
usage='Usage: check-review.sh [--json [--diagnostics]] [--head <rev>] [--base <rev>] [--repo <dir>] [--pr <url> [--owner-scope]] [<change-id>]'
while [ "$#" -gt 0 ]; do
    case "$1" in
        --json) json=true ;;
        --diagnostics) diagnostics=true ;;
        --owner-scope) owner_scope=true ;;
        --pr) shift; [ "$#" -gt 0 ] || { echo "$usage" >&2; exit 2; }; pr_url="$1"; online=true ;;
        --head) shift; [ "$#" -gt 0 ] || { echo "$usage" >&2; exit 2; }; head_ref="$1" ;;
        --base) shift; [ "$#" -gt 0 ] || { echo "$usage" >&2; exit 2; }; base_ref="$1" ;;
        --repo) shift; [ "$#" -gt 0 ] || { echo "$usage" >&2; exit 2; }; repo="$1" ;;
        --help|-h) echo "$usage"; exit 0 ;;
        -*) echo "Unknown option: $1" >&2; exit 2 ;;
        *) [ -z "$id" ] || { echo "$usage" >&2; exit 2; }; id="$1" ;;
    esac
    shift
done
root="$(git -C "$repo" rev-parse --show-toplevel 2>/dev/null)" || { echo "Not inside a Git checkout: $repo" >&2; exit 2; }
host="$(install_manifest_host "$root/.prdkit/.manifest")" || exit 2
constitution=.prdkit/memory/constitution.md
if kit_source_mode "$root"; then
    constitution=memory/constitution.md
fi
policy_config="${constitution%/*}/config.md"
if [ -n "${PRDKIT_CLOSE_EXPECT_HOST:-}" ] && [ "$PRDKIT_CLOSE_EXPECT_HOST" != "$host" ]; then
    echo 'Product-Kit host changed during close; retry with the intended installation.' >&2
    exit 2
fi
[ -n "$id" ] || id="$(git -C "$root" symbolic-ref --quiet --short HEAD 2>/dev/null || true)"
# External carriers use an unpadded positive number for legacy records, the full ID for coded ones.
is_external_carrier() {
    local LC_ALL=C key="${1#*:}"
    [[ "$1" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+:.+$ ]] || return 1
    [[ "$key" =~ ^[1-9][0-9]*$ ]] || [ "$(change_key "$key")" = "$key" ]
}
external=false
if is_external_carrier "$id"; then
    external=true
    if [ "$host" != github ] || ! $online; then
        echo "An external carrier ($id) needs host: github and --pr <the receiving PR URL>" >&2; exit 2
    fi
else
    is_change_id "$id" || { echo "Expected a change id such as 004-export-csv (got: ${id:-none}); pass it explicitly" >&2; exit 2; }
fi
if [ "$host" = none ]; then
    spec_objects_local "$root" || { echo 'Local Git cannot read missing objects offline; make the required objects available locally.' >&2; exit 2; }
    export GIT_NO_REPLACE_OBJECTS=1 GIT_NO_LAZY_FETCH=1 GIT_ALLOW_PROTOCOL=""
else
    source "$SCRIPT_DIR/github-reviews-lib.sh"
fi
head="$(git -C "$root" rev-parse --verify --quiet "$head_ref^{commit}")" || { echo "Not a commit here: $head_ref" >&2; exit 2; }
work="$(mktemp -d)" || exit 1
trap 'rm -rf "$work"' EXIT

probe_path_policy() {
    path_route=absent
    [ -n "$policy_at" ] || return 0
    if ! review_path_config "$root" "$policy_at" "$work"; then
        path_route=unreadable
    elif [ -s "$work/path-lines" ]; then
        path_route=active
    fi
}

if [ "$host" = none ]; then
    binding="$(spec_local_integration "$root" "$base_ref")" ||
        { echo 'No readable local integration branch: commit main or master, pass --base <local-integration-branch>, or make the required objects available locally.' >&2; exit 2; }
    IFS=$'\t' read -r base_canonical import_base <<< "$binding"
    if [ -n "${PRDKIT_CLOSE_EXPECT_BASE:-}" ] && [ "$import_base" != "$PRDKIT_CLOSE_EXPECT_BASE" ]; then
        echo 'The local integration tip moved during close; rerun close against the current policy.' >&2
        exit 2
    fi
    change_ref="$(git -C "$root" rev-parse --symbolic-full-name "$head_ref")" || exit 2
    if [ "$base_canonical" = "refs/heads/$id" ] || [ "$base_canonical" = "$change_ref" ]; then
        echo 'The local integration branch cannot be the change branch.' >&2
        exit 2
    fi
    base_ref="$base_canonical"
    trusted_default="$base_canonical"
    policy_at="$import_base"
    probe_path_policy
    base_trusted=true # a usable range for structure only; not host trust
    online=false
else
# Policy comes from the trusted default branch, never from the change or the caller. The policy
# snapshot is origin/HEAD's current tip: Rigor, eligible GitHub accounts and the T0 paths are read
# there, whatever --base says, so neither a branch nor the choice of base changes the rules, and a
# revoked privilege is not kept by an old merge base. --base only says where the change starts: it
# must be origin/HEAD's target or one of the review-integration-branches its committed config
# lists; any other --base is refused.
if [ -n "$base_ref" ]; then
    git -C "$root" rev-parse --verify --quiet "$base_ref^{commit}" >/dev/null || { echo "Not a commit here: $base_ref" >&2; exit 2; }
elif git -C "$root" rev-parse --verify --quiet "origin/HEAD^{commit}" >/dev/null; then
    base_ref=origin/HEAD
fi
trusted_default="$(git -C "$root" symbolic-ref --quiet refs/remotes/origin/HEAD 2>/dev/null || true)"
policy_at=""
case "$trusted_default" in
    refs/remotes/*) policy_at="$(git -C "$root" rev-parse --verify --quiet "$trusted_default^{commit}" || true)" ;;
esac
probe_path_policy
if [ "$path_route" = active ]; then
    approved_refs="$trusted_default"
    if [ ! -s "$work/path-section-error" ] && verify_lf_file "$work/path-config"; then
        approved_refs="$(printf '%s\n' "$trusted_default"; spec_configured_integration_refs < "$work/path-section")"
    fi
else
    probed_at="$policy_at"
    approved_refs="$(spec_trusted_refs "$root")"
    trusted_default="$(printf '%s\n' "$approved_refs" | sed -n 1p)"
    policy_at=""
    [ -z "$trusted_default" ] || policy_at="$(git -C "$root" rev-parse --verify --quiet "$trusted_default^{commit}" || true)"
    if [ "$policy_at" != "$probed_at" ]; then
        probe_path_policy
        # A moving default must not authorize a target from a different policy snapshot.
        if [ "$path_route" = active ]; then approved_refs="$trusted_default"; fi
    fi
fi
import_base=""
base_trusted=false
base_canonical=""
[ -z "$base_ref" ] || base_canonical="$(git -C "$root" rev-parse --symbolic-full-name "$base_ref" 2>/dev/null || true)"
if [ -n "$base_canonical" ] && printf '%s\n' "$approved_refs" | grep -qxF -- "$base_canonical"; then
    import_base="$(git -C "$root" rev-parse "$base_ref^{commit}")"; base_trusted=true
fi
if [ "${PRDKIT_CLOSE_CHECK_HISTORY:-}" = 1 ] && $base_trusted; then
    spec_require_history_tips "$root" "$import_base" || exit 1
fi
$base_trusted || import_base=""
fi
if [ "${PRDKIT_CLOSE_CHECK_HISTORY:-}" = 1 ] && [ "$host" = none ]; then
    spec_require_history_tips "$root" "$import_base" || exit 1
fi

problems=(); warnings=(); tier=""; record_at=""; record_only=false; start=""
authority=none; pr_head=""; approvals='[]'; blocking='[]'; head_is_pr_head=false
lenses=""; areas='[]'; reviews_fetched=false; host_policy_known=false
owner_evidence=""; rejected_owner_commits='[]'; repointed='[]'
publisher_approval=""; reviews_carried='[]'; close_parent=""; closes=false
owner_policy_change=""; path_checks=""; path_policy=""
declared_tier=""; floor=""; floor_at=""; floor_kind=""; legacy_known=false; carrier_declared=""
topology=""; topology_evidence=""; topology_summary=""; topology_status=""; topology_invalid=false
if [ -n "$policy_at" ]; then
    if ! topology="$(install_spec_root_at "$root" "$policy_at" 2>&1)"; then
        problems+=("${topology:-Cannot read the committed Product-Kit manifest at $policy_at.}")
        topology=""; topology_invalid=true
    elif [ -n "$topology" ] && [ "$host" = none ]; then
        install_spec_root_host_error
        exit 2
    fi
fi

# Without a committed spec-root, an external carrier is not a change id, as before.
if $external && [ -z "$topology" ] && ! $topology_invalid; then
    echo "Expected a change id such as 004-export-csv (got: $id); pass it explicitly" >&2; exit 2
fi

read_topology_result() {
    local status evidence summary
    IFS= read -r status < "$work/topology-status" &&
        IFS= read -r evidence < "$work/topology-evidence" &&
        IFS= read -r summary < "$work/topology-summary" &&
        [ -n "$evidence" ] && [ -n "$summary" ] || return 1
    case "$status" in
        unavailable) problems+=("$summary") ;;
        verified) ;;
        *) return 1 ;;
    esac
    topology_status="$status"; topology_evidence="$evidence"; topology_summary="$summary"
}

run_topology() {
    rm -f "$work/topology-status" || return 1
    PRDKIT_CROSS_REPO_READ_TOKEN="$cross_repo_read_token" \
        python3 -I -B -X utf8 "$SCRIPT_DIR/spec_topology.py" "$1" "$work" "${@:2}" \
        2> "$work/topology-error" && read_topology_result
}

topology_runtime() {
    [ -f "$SCRIPT_DIR/bounds.sh" ] && review_topology_runtime "$SCRIPT_DIR"
}

# The receiving PR's live body selects the carrier: none, external <locator> or invalid <why>.
# It is read with the receiving credential and bound to the same repository, PR number and head.
# shellcheck disable=SC2154 # review_repo and review_number are set by github_review_bind_pr.
carrier_selector() {
    (exec gh api --hostname github.com "repos/$review_repo/pulls/$review_number") > "$work/live-pr" 2>/dev/null &&
        python3 -I -B -X utf8 "$SCRIPT_DIR/spec_topology.py" selector "$work/live-pr" \
            "$review_repo" "$review_number" "$head" 2>/dev/null
}

check_carrier_selector() { # [first selector result to recheck against]
    local declared
    declared="$(carrier_selector)" || declared=""
    if [ "$#" -gt 0 ]; then
        [ "$declared" = "$1" ] ||
            problems+=("The PR body's Change: line changed while checking $head; rerun the review check.")
        return 0
    fi
    carrier_declared="$declared"
    case "$declared" in
        none) if $external; then problems+=("The PR body does not declare Change: $id; add that line to the receiving PR body."); fi ;;
        "external $id") $external || problems+=("The PR body declares an external carrier (Change: $id) but $id is a local record; keep one carrier per PR.") ;;
        external\ *)
            if $external; then problems+=("The PR body declares ${declared#external } but the check names $id; check the declared carrier.")
            else problems+=("The PR body declares an external carrier (Change: ${declared#external }), which competes with the local record $id; keep one carrier per PR."); fi ;;
        invalid\ *) problems+=("${declared#invalid }") ;;
        *) problems+=("Cannot read the live PR body to select its carrier.") ;;
    esac
}

evaluate_topology() {
    local receiving="" policy_ref="${trusted_default#refs/remotes/origin/}" carrier="" carrier_pr=""
    if ! topology_runtime; then
        problems+=("Cannot evaluate spec topology: upgrade the trusted Product-Kit installation and use Python 3.11 or newer.")
    elif [ -z "$start" ] || [ "$start" = "$head" ]; then
        problems+=("Cannot evaluate spec topology without a bound change range.")
    elif $online && { [ "${pr_head:-}" != "$head" ] || [ -z "${review_repo:-}" ]; }; then
        problems+=("Cannot evaluate spec topology without a bound receiving PR.")
    else
        if $online; then receiving="$review_repo"; fi
        if $external; then carrier="$id"; carrier_pr="$review_number"; fi
        if ! run_topology evaluate "$root" "$topology" "$receiving" "refs/heads/$policy_ref" \
            "$policy_at" "$start" "$head" "$work/selected-record" "$id" "$carrier" "$carrier_pr"; then
            problems+=("Cannot read a complete spec topology result for $head.")
        fi
    fi
}

layer_floors=off; layer_policy_known=true; layer_floor_path=""; decision_status=""; decision_reason=""
decision_text=""; decision_parent=""; decision_task=""; decision_blob=""; exempt_parent=""
decision_evaluated=false

if [ -s "$work/layer-lines" ]; then
    layer_line="$(cat "$work/layer-lines")"
    if [[ "$layer_line" =~ ^[1-9][0-9]*$ ]] && [ ! -s "$work/path-section-error" ] &&
        verify_lf_file "$work/path-config" &&
        layer_assignment="$(sed -n "${layer_line}p" "$work/path-section")" &&
        [[ "$layer_assignment" =~ ^-\ review-layer-floors:[[:blank:]]*(off|on)[[:blank:]]*$ ]]; then
        layer_floors="${BASH_REMATCH[1]}"
    else
        layer_policy_known=false
        problems+=("Trusted $policy_config must assign review-layer-floors once in ## Configuration: off or on")
    fi
fi

path_policy_refuse() { # status code entry message; route failure before Python can render
    local issuer=not-checked declared=null
    [ "$host" != none ] || issuer=not-applicable
    [ -z "$declared_tier" ] || declared="\"$declared_tier\""
    problems+=("$4")
    path_policy="$(printf '{"status":"%s","declared_tier":%s,"effective_tier":null,"floor":null,"required_lenses":[],"issuer_policy":{"state":"%s","entries":[]},"warnings":[],"errors":[{"code":"%s","entry":"%s","message":"%s"}]}' \
        "$1" "$declared" "$issuer" "$2" "$3" "$(json_escape "$4")")"
}

if [ "$path_route" = active ]; then
    export GIT_NO_REPLACE_OBJECTS=1 GIT_NO_LAZY_FETCH=1 GIT_ALLOW_PROTOCOL=""
elif [ "$path_route" = unreadable ] && [ "$host" = none ]; then
    problems+=("Cannot read trusted $policy_config at $policy_at to check review-path-policy")
fi
if [ -z "$policy_at" ]; then
    problems+=("No trusted integration base: origin/HEAD does not resolve here, so there is no policy to check against; establish it (git remote set-head origin --auto) with its history fetched")
elif [ -z "$base_ref" ]; then
    problems+=("No base to find the change's start; pass --base <a trusted integration branch>")
elif ! $base_trusted; then
    problems+=("--base $base_ref is not a trusted integration branch (origin/HEAD's target, or one named by review-integration-branches in its committed config); pass the branch this change merges into")
fi
# Rigor: exactly one Rigor line, an empty one included, whose value is light or full followed by
# nothing or a space; anything else (none, two, light/full, light1) is unknown, which fails.
rigor=unknown
trusted_bindings=""
if [ -n "$policy_at" ]; then
    policy_label='The trusted base'
    if [ "$host" = none ]; then
        policy_label="The local integration branch ($base_ref)"
        if constitution_blob="$(_spec_regular_blob_at "$root" "$policy_at" "$constitution")" &&
            [ -n "$constitution_blob" ] &&
            git -C "$root" cat-file blob "$constitution_blob" > "$work/constitution" 2>/dev/null &&
            verify_lf_file "$work/constitution"; then
            rigor="$(read_rigor_text < "$work/constitution")"
        fi
    else rigor="$(read_rigor "$policy_at")"; fi
    [ "$rigor" != unknown ] ||
        problems+=("$policy_label's constitution must name exactly one Rigor, light or full (- **Rigor**: light); fix $constitution on the integration branch")
    if ! trusted_bindings="$(binding_documents "$root" "$policy_at" "$constitution" 2>&1)"; then
        problems+=("$policy_label: ${trusted_bindings:-cannot verify binding policies}")
        trusted_bindings=""
    fi
fi
# HEAD must be internally consistent, but cannot supply the rules for this review.
if ! candidate_bindings="$(binding_documents "$root" "$head" "$constitution" 2>&1)"; then
    problems+=("Candidate: ${candidate_bindings:-cannot verify binding policies}")
    candidate_bindings=""
fi
if [ "$host" = none ]; then authority=structural
elif $topology_invalid; then
    if $online; then authority=unavailable; fi
elif [ "$path_route" != active ]; then
    host_review_prepare "$root" "$policy_at" "$base_canonical" "$import_base" "$head" "$pr_url" "$work" "$online"
elif $online; then
    authority=unavailable
    if [ -n "$topology" ] && [ -z "${problems[*]:-}" ]; then
        if ! review_read_fields path "$root" "$policy_at" "$work" < "$work/path-section" ||
            ! github_review_bind_pr "$pr_url" "$work" "$head" "${base_canonical#refs/remotes/origin/}"; then
            problems+=("$RC_ERROR"); pr_head=""
        elif topology_runtime; then check_carrier_selector
        fi
    fi
fi
if $external && [ "$path_route" != active ]; then
    problems+=("External carrier $id needs a review-path-policy in the trusted configuration, so the receiving PR's own path obligations apply.")
fi
record_history_available=false
record_history_clean=false
if $base_trusted; then
    history_status=0
    record_problem="$(review_record_history "$root" "$id" "$import_base" "$head" "$work")" || history_status=$?
    case "$history_status" in
        0) record_history_available=true; record_history_clean=true ;;
        2) record_history_available=true; problems+=("$record_problem") ;;
        *)
            if [ "$host" = none ]; then
                problems+=("Cannot validate the change record history: make the required commits, trees and record blobs available locally")
            else
                problems+=("Cannot validate the change record format: fetch the complete local history, trees and record blobs")
            fi ;;
    esac
fi
tier_expected() { # malformed parse result -> diagnostic hint
    printf '%s' 'expected **Tier**: T0–T3 (for example **Tier**: T1 — reason)'
    if [[ "$1" == '? '* ]]; then
        printf '; the reason names a different tier (%s)' "${1:2}"
    fi
}
highest_tier() { grep -x 'T[0-3]' | sort | tail -n 1; } # tiers on stdin -> the highest
tier_floor_of() { # rev -> the highest tier the record names there, if any
    local blob tiers entry
    if [ "$host" = none ] || [ "$path_route" = active ]; then
        blob="$(_spec_regular_blob_at "$root" "$1" "$path")" || return 1
        [ -n "$blob" ] || return 0
        tiers="$(_spec_history_git "$root" cat-file blob "$blob" | record_tiers --floor)" || return 1
    elif ! tiers="$(_spec_history_git "$root" show "$1:$path" 2>/dev/null | record_tiers --floor)"; then
        # A deletion or gitlink supplies no tier; an unreadable record is not a deletion.
        entry="$(verify_lines _spec_history_git "$root" ls-tree "$1" -- "$path")" || return 1
        case "$entry" in ""|'160000 commit '*) return 0 ;; *) return 1 ;; esac
    fi
    highest_tier <<< "$tiers" || true
}
raise_floor() { # tier where [kind]
    if [ -n "$1" ] && { [ -z "$floor" ] || [[ "$1" > "$floor" ]]; }; then
        floor="$1"; floor_at="$2"; floor_kind="${3:-record}"
    fi
}
trusted_floor() { # rev where file: absent records give no floor; unknown tiers in LF-valid blobs give T3
    local entry named shown blob
    if ! entry="$(GIT_NO_REPLACE_OBJECTS=1 GIT_NO_LAZY_FETCH=1 git --literal-pathspecs -C "$root" \
        -c core.quotePath=true ls-tree --full-tree "$1" -- "$3" 2>/dev/null)"; then
        problems+=("Cannot read $(LC_ALL=C printf '%q' "$3") at $2: fetch the complete local history, trees and record blobs")
        return 0
    fi
    [ -n "$entry" ] || return 0
    shown="${entry#*$'\t'}"
    case "$entry" in
        '100644 blob '*|'100755 blob '*)
            blob="${entry%%$'\t'*}"; blob="${blob##* }"
            if ! GIT_NO_REPLACE_OBJECTS=1 GIT_NO_LAZY_FETCH=1 git -C "$root" cat-file blob "$blob" > "$work/floor-record" 2>/dev/null; then
                problems+=("Cannot read $shown at $2: fetch the complete local history, trees and record blobs")
                return 0
            fi
            if verify_lf_file "$work/floor-record" && named="$(record_tiers < "$work/floor-record")"; then
                if [[ "$named" == T[0-3] ]]; then
                    raise_floor "$named" "$2 ($shown)"
                else
                    raise_floor T3 "$2 ($shown)"
                    warnings+=("The record at $2 names no readable tier ($shown); floor raised to T3")
                fi
                return 0
            fi ;;
    esac
    problems+=("The record at $2 names no readable tier ($shown), so the trusted minimum is unknown; fix it there first")
}
trusted_floors() { # file
    [ -z "$policy_at" ] || trusted_floor "$policy_at" "the trusted base (${trusted_default#refs/remotes/})" "$1"
    if [ -n "$import_base" ] && [ "$import_base" != "$policy_at" ]; then
        trusted_floor "$import_base" "the base ($base_ref)" "$1"
    fi
    if [ -n "$start" ] && [ "$start" != "$policy_at" ] && [ "$start" != "$import_base" ]; then
        trusted_floor "$start" "the change's start ${start:0:12}" "$1"
    fi
}
touched_record_floors() {
    local file found revision shown
    if ! verify_lf_file "$work/tier-paths" allow-empty ||
        ! review_record_floors "$work" "$exempt_parent" > "$work/record-floors" ||
        ! verify_lf_file "$work/record-floors" allow-empty; then
        problems+=("Cannot determine which records changed: fetch the complete local history and trees")
        return 0
    fi
    while IFS= read -r file; do
        file="${file//%0D/$'\r'}"
        file="${file//%0A/$'\n'}"
        file="${file//%25/%}"
        if [ "$file" != "$path" ]; then
            # The exact branch may select a numbered carrier alongside other
            # records. Check every distinct touched identity, even an exempt parent.
            if [ "$start" != "$head" ]; then check_coded_identity "$file"; fi
            [ "$file" = "$exempt_parent" ] || trusted_floors "$file"
        fi
    done < "$work/tier-paths"
    while IFS=' ' read -r found revision shown; do
        raise_floor "$found" "commit ${revision:0:12} ($shown)"
    done < "$work/record-floors"
}

review_path_python() {
    python3 -I -B -X utf8 "$SCRIPT_DIR/review_path_policy.py" "$1" "$work" "${@:2}" 2> "$work/path-python-error"
}

layer_changes() {
    local file="" count seen=0
    GIT_ALLOW_PROTOCOL="" GIT_NO_REPLACE_OBJECTS=1 GIT_NO_LAZY_FETCH=1 git --literal-pathspecs -C "$root" \
        diff --name-only -z --no-renames --no-ext-diff --no-textconv --no-relative --ignore-submodules=none \
        "$start" "$head" -- specs/architecture.md specs/architecture specs/design.md specs/decisions specs/parts specs/SPEC.md \
        > "$work/layer-paths" || return 1
    [ -s "$work/layer-paths" ] || return 0
    count="$(verify_nul_count "$work/layer-paths")" || return 1
    while IFS= read -r -d '' file; do
        [ -n "$file" ] || return 1
        seen=$((seen + 1))
        case "$(review_path_class "$file")" in
            L1) [ -n "$layer_floor_path" ] || layer_floor_path="$file" ;;
            L2|mixed) [ -n "$layer_link_path" ] || layer_link_path="$file" ;;
        esac
    done < "$work/layer-paths"
    [ -z "$file" ] && [ "$seen" -eq "$count" ]
}

decision_refuse() {
    decision_status=refused; decision_reason="$1"
    decision_text="Decision delivery refused ($1): $2"
    problems+=("$decision_text")
}

decision_json_value() {
    if [ -n "$1" ]; then printf '"%s"' "$(json_escape "$1")"; else printf null; fi
}

review_refs_bound() {
    [ "$(_spec_history_git "$root" rev-parse --verify --quiet "$trusted_default^{commit}")" = "$policy_at" ] &&
        [ "$(_spec_history_git "$root" rev-parse --verify --quiet "$base_canonical^{commit}")" = "$import_base" ] &&
        [ "$(_spec_history_git "$root" rev-parse --verify --quiet "$head_ref^{commit}")" = "$head" ] &&
        { [ "$host" = none ] ||
            [ "$(git -C "$root" symbolic-ref --quiet refs/remotes/origin/HEAD)" = "$trusted_default" ]; }
}

check_decision_delivery() {
    local link="" row kind field line area link_line="" claim parent_id="" code blob detail extra selected odd at
    local layer_link_path="" layer_read=true link_read=true
    local syntax='expected **Implements**: specs/changes/<change-id>.md#Tasks T### in the carrier header; claim **Tier**: T3 for a deviation'
    local runtime="Cannot verify decision delivery for $path: install or upgrade Product-Kit (review_path_policy.py, review_check_map.py and record_signals.py) and use Python 3.11 or newer"
    case "$tier" in
        T0|T1|T2) ;;
        T3) decision_evaluated=true; return 0 ;;
        *) return 0 ;;
    esac
    if LC_ALL=C grep -q 'Implements' "$work/selected-record"; then
        link="$(spec_change_metadata "$work/selected-record" link)" || link_read=false
    elif [ "$?" -ne 1 ]; then
        link_read=false
    fi
    if [ "$layer_floors" = on ] && [ -n "$start" ] && [ "$start" != "$head" ]; then
        layer_changes || layer_read=false
    fi
    if [ -z "$link" ] && [ -z "$layer_link_path" ] && $layer_read && $link_read; then
        decision_evaluated=true
        return 0
    fi

    # Even a misplaced link can name the task for diagnostics. Never infer one
    # from ambiguous or nonlocal text.
    if [[ -n "$link" && "$link" != *$'\n'* ]]; then
        IFS="$SPEC_SEP" read -r kind field line area <<< "$link"
        if [ "$kind:$field" = 'field:Implements' ] && [[ "$line" =~ ^[1-9][0-9]*$ ]]; then
            claim="$(sed -n "${line}p" "$work/selected-record")"
            if [[ "$claim" =~ ^\*\*Implements\*\*:\ specs/changes/([^[:space:]/]+)\.md#Tasks\ (T[0-9][0-9][0-9])$ ]]; then
                parent_id="${BASH_REMATCH[1]}"; decision_task="${BASH_REMATCH[2]}"
                if is_change_id "$parent_id"; then
                    decision_parent="specs/changes/$parent_id.md"
                    if [ "$area" = header ] && [ "$path" != "$decision_parent" ]; then link_line="$line"; fi
                else decision_task=""; fi
            fi
        fi
    fi
    if ! $base_trusted || ! $record_history_available || [ -z "$start" ] || [ "$start" = "$head" ] ||
        ! review_refs_bound; then
        decision_refuse unbound-range "Cannot bind $path to a single trusted target range at $head; fetch complete history and recheck"
    elif ! $selected_checks_ok; then
        # A normal format or close refusal already explains why the carrier cannot be used.
        return 0
    elif ! review_record_format "$work/selected-record"; then
        if $record_history_clean; then problems+=("$path at $record_at must use the current change record format"); fi
        return 0
    elif ! selected="$(GIT_ALLOW_PROTOCOL="" GIT_NO_REPLACE_OBJECTS=1 GIT_NO_LAZY_FETCH=1 git -C "$root" \
        ls-tree --full-tree "$record_at" -- ":(literal)$path")" || [[ "$selected" != '100644 blob '* ]]; then
        problems+=("$path at $record_at must be a regular, non-executable change record")
        return 0
    fi
    [ -z "$decision_status" ] || return 0
    for at in "$start" "$head"; do
        # The ordinary metadata check reports the precise mode/read failure.
        if ! odd="$(metadata_mode_problems "$at")" || [ -n "$odd" ]; then return 0; fi
    done
    if $link_read && [ -z "$link" ] && [ -n "$layer_link_path" ]; then
        decision_refuse link-required "$(LC_ALL=C printf '%q' "$layer_link_path"): ${path}: $syntax"
    elif [ -n "$link" ] && [ -z "$link_line" ]; then
        row="${link%%$'\n'*}"; IFS="$SPEC_SEP" read -r kind field line area <<< "$row"
        decision_refuse invalid-link "$path:$line: $syntax"
    elif [ -n "$link_line" ] && [ "$tier" = T0 ]; then
        decision_refuse unsupported-tier "$path:$link_line: use T1 or T2 for decision delivery"
    elif ! $layer_read || ! $link_read; then
        decision_refuse proof-unavailable "Cannot read the layer diff or link for $path at $head"
    elif ! { [ -f "$SCRIPT_DIR/review_path_policy.py" ] && [ -f "$SCRIPT_DIR/review_check_map.py" ] &&
        [ -f "$SCRIPT_DIR/record_signals.py" ] && command -v python3 >/dev/null &&
        review_path_python decision "$BASH" "$root" "$policy_at" "$import_base" "$start" "$head" \
            "$path" "$decision_parent" "$decision_task" "$close_entry_path" "$last" "$link_line" &&
        verify_lf_file "$work/decision-result" &&
        { IFS="$SPEC_SEP" read -r code blob detail extra && [ -n "$detail" ] && [ -z "$extra" ] &&
            ! IFS= read -r extra; } < "$work/decision-result" &&
        { [ -z "$blob" ] || { [[ "$blob" =~ ^[0-9a-f]+$ ]] && [ "${#blob}" -eq "${#head}" ]; }; }; }; then
        decision_refuse proof-unavailable "$runtime"
    else
        decision_blob="$blob"
        case "$code" in
            verified)
                if [ -z "$blob" ]; then decision_refuse proof-unavailable "$runtime"
                elif ! $record_history_clean; then
                    decision_refuse proof-unavailable "Cannot exempt $decision_parent with invalid change record history"
                else
                    exempt_parent="$decision_parent"
                    decision_status=verified; decision_text="$detail"
                fi ;;
            invalid-link|proof-unavailable|parent-missing|parent-unreadable|parent-baseline|parent-ineligible|\
            task-not-open|invalid-bounds|parent-edit|protected-path|outside-bounds|no-delivery-path)
                decision_refuse "$code" "$detail" ;;
            *) decision_refuse proof-unavailable "$runtime" ;;
        esac
    fi
    decision_evaluated=true
}
# The receiver's layer floors bind an external carrier as they bind a local record without an
# **Implements** link (a carrier cannot link a local decision): an L1 edit raises T3, and an L2 edit
# at T0-T2 refuses as link-required with a T3 floor.
external_layer_floors() {
    local layer_link_path=""
    case "$tier" in T0|T1|T2) ;; *) return 0 ;; esac
    [ "$layer_floors" = on ] && [ -n "$start" ] && [ "$start" != "$head" ] || return 0
    if ! layer_changes; then
        decision_refuse proof-unavailable "Cannot read the layer diff for $id at $head"
    elif [ -n "$layer_link_path" ]; then
        decision_refuse link-required "$(LC_ALL=C printf '%q' "$layer_link_path"): external carrier $id cannot link a decision; claim **Tier**: T3 in its source record for a deviation"
    fi
}
# T0 is docs only: every changed path outside the record and closing metadata must be a regular,
# non-executable file under a path the trusted config lists in review-t0-paths (literal paths;
# a trailing / names a directory), and never the kit's policy, another change record or the L0/L1
# spec. Prints the paths that do not qualify; fails when the diff cannot be read.
t0_paths() { # rev -> configured entries, one per line
    if [ "$path_route" = active ]; then cat "$work/path-section"
    elif [ "$host" = none ]; then cat "$work/t0-config"
    else { git -C "$root" show "$1:.prdkit/memory/config.md" 2>/dev/null || true; } | spec_review_config_section 2>/dev/null; fi | awk '
        /^- review-t0-paths:/ {
            n++; value = $0; sub(/^- review-t0-paths:[[:space:]]*/, "", value)
        }
        END { if (n == 1) print value }' |
        if kit_source_mode "$root"; then
            # Only commas separate source paths. An internal space must never
            # turn the tail of a directory name into another T0 exemption.
            tr ',' '\n' | LC_ALL=C sed 's/^[[:blank:]]*//;s/[[:blank:]]*$//'
        else
            # Preserve the installed check's legacy whitespace separators.
            tr -s ', \t\r' '\n'
        fi |
        grep -v -e '^$' -e '^/' -e '[][*?\\"]' -e '^\.\./' -e '/\.\./' -e '/\.\.$' -e '^\.\.$' || true
}
metadata_mode_problems() { # rev -> the record or log path when it is there but not a regular file
    local file entry
    for file in "$path" .prdkit/history/log.md "$close_entry_path"; do
        entry="$(GIT_NO_REPLACE_OBJECTS=1 git -C "$root" ls-tree "$1" -- "$file")" || return 1
        case "$entry" in ""|"100644 blob "*) ;; *) printf '%s\n' "$file" ;; esac
    done
}
# Until the cross-repo close exists, a committed distributed record (**Delivery**: cross-repo)
# keeps its file and its delivery markup: deleting either would orphan its receiving tasks.
protect_distributed_records() {
    local file at
    if ! git -C "$root" diff --name-only -z --no-renames --ignore-submodules=none "$start" "$head" -- specs/changes \
        > "$work/distributed-paths" 2>/dev/null; then
        problems+=("Cannot read the change's record paths; make the required objects available locally"); return 0
    fi
    while IFS= read -r -d '' file; do
        case "$file" in specs/changes/*/*) continue ;; specs/changes/*.md) ;; *) continue ;; esac
        # A validated ride-along close of another change (spec_topology.py) may delete its record.
        if [ "$file" != "$path" ] && [ "$topology_status" = verified ] && [ -s "$work/topology-closes" ] &&
            LC_ALL=C grep -Fqx -- "$(basename "$file" .md)" "$work/topology-closes"; then continue; fi
        for at in "$start" "$head"; do
            if ! GIT_NO_REPLACE_OBJECTS=1 GIT_NO_LAZY_FETCH=1 git -C "$root" cat-file blob "$at:$file" > "$work/distributed-$at" 2>/dev/null; then
                [ "$at" = "$head" ] || continue 2
                : > "$work/distributed-$at"
            fi
            if ! LC_ALL=C grep -q 'Delivery' "$work/distributed-$at"; then
                [ "$at" = "$head" ] || continue 2
            elif ! spec_change_metadata "$work/distributed-$at" carrier > "$work/distributed-rows" 2>/dev/null; then
                problems+=("Cannot read the delivery markup of $file at ${at:0:12}"); continue 2
            elif LC_ALL=C grep -qx "scope${SPEC_SEP}Delivery${SPEC_SEP}cross-repo" "$work/distributed-rows"; then
                continue
            elif [ "$at" = "$start" ]; then continue 2; fi
            if [ "$file" = "$path" ] && [ ! -s "$work/distributed-$head" ]; then
                problems+=("$file is a distributed record (**Delivery**: cross-repo); its close rides along with a PR for another change (close-change.sh --ride-along), never one named after it")
                continue 2
            fi
            problems+=("$file is a distributed record (**Delivery**: cross-repo); keep the file and its delivery markup until the cross-repo close")
        done
    done < "$work/distributed-paths"
}
# Each validated ride-along close raises the floor to its record's tier and adds its lenses; the
# PR still needs its own change apart from close metadata.
ride_along_closes() {
    local close close_tier rest
    closes=false
    [ "$topology_status" = verified ] && [ -s "$work/topology-closes" ] || return 0
    closes=true
    if [ "$path_route" != active ]; then
        problems+=("A ride-along close needs a review-path-policy in the trusted configuration, so the closed record's lenses apply.")
    fi
    while read -r close close_tier rest; do
        [[ "$close_tier" =~ ^T[0-3]$ ]] && [ -z "$rest" ] || { problems+=("Cannot read the ride-along close tiers."); return 0; }
        raise_floor "$close_tier" "ride-along close $close (specs/changes/$close.md)"
    done < "$work/close-tiers"
    set -- . ":(exclude)$path" ":(exclude)$close_entry_path"
    while IFS= read -r close; do
        set -- "$@" ":(exclude)specs/changes/$close.md" ":(exclude).prdkit/history/log/$close.md"
    done < "$work/topology-closes"
    if ! rest="$(changed_since "$start" "$@")"; then
        problems+=("Cannot read the change's diff; make the required objects available locally")
    elif [ -z "$rest" ]; then
        problems+=("A ride-along close needs a carrier PR with its own change apart from close metadata")
    fi
}
check_carrier_closes() {
    local detail
    # The committed record diff supplies net deletions and any earlier deletion commits.
    # The selected record's ordinary close is checked separately.
    if [ -s "$work/ancillary-deletions" ] || [ -s "$work/ancillary-deletion-commits" ]; then
        if ! review_topology_runtime "$SCRIPT_DIR"; then
            problems+=("Cannot verify change record deletions: upgrade the trusted Product-Kit installation and use Python 3.11 or newer.")
        elif ! detail="$(python3 -I -B -X utf8 "$SCRIPT_DIR/spec_topology.py" carrier-closes "$work" \
            "$root" "$policy_at" "$start" "$head" "$id" "$topology_status" 2>&1)"; then
            problems+=("${detail:-Cannot verify the carrier closes for $head}")
        elif [ -s "$work/carrier-closes" ]; then
            carrier_close_summary="$detail"
        fi
    fi
}
review_raw_diff() { # Git diff command, then options/revisions/pathspecs
    local command="$1"; shift
    LC_ALL=C GIT_NO_REPLACE_OBJECTS=1 git -C "$root" -c core.quotepath=true "$command" --raw --no-abbrev \
        --no-renames --no-ext-diff --no-textconv --no-color --no-relative --ignore-submodules=none "$@"
}
review_close_parent() { # the validated closing head -> parent if only the two close paths changed
    local parents parent raw meta file deleted=false added=false
    local GIT_NO_REPLACE_OBJECTS=1 GIT_NO_LAZY_FETCH=1
    export GIT_NO_REPLACE_OBJECTS GIT_NO_LAZY_FETCH
    parents="$(git -C "$root" rev-list --parents -n 1 "$head" --)" || return 1
    parent="${parents#"$head "}"
    [[ "$parents" == "$head "* && "$parent" =~ ^[0-9a-f]{40}([0-9a-f]{24})?$ ]] || return 1
    raw="$(review_raw_diff diff "$parent" "$head" --)" || return 1
    while IFS=$'\t' read -r meta file; do
        case "$meta" in
            ':100644 000000 '*" D") [ "$file" = "$path" ] && ! $deleted || return 1; deleted=true ;;
            ':000000 100644 '*" A") [ "$file" = "$close_entry_path" ] && ! $added || return 1; added=true ;;
            *) return 1 ;;
        esac
    done <<< "$raw"
    $deleted && $added && printf '%s\n' "$parent"
}
kit_policy_path() { # raw path; a quoted path cannot be classified safely
    case "$1" in .prdkit|.prdkit/*|.product-kit|.product-kit/*|\"*) return 0 ;; *) return 1 ;; esac
}
t0_violations() { # from to
    local allowed raw meta file old new entry ok close from="$1" to="$2"
    allowed="$(t0_paths "$policy_at")"
    set -- . ":(top,literal,exclude)$path" ":(top,literal,exclude)$close_entry_path"
    if [ -n "${carrier_close_summary:-}" ]; then
        while IFS= read -r close; do
            set -- "$@" ":(top,literal,exclude)specs/changes/$close.md" \
                ":(top,literal,exclude).prdkit/history/log/$close.md"
        done < "$work/carrier-closes"
    fi
    raw="$(review_raw_diff diff "$from" "$to" -- "$@")" || return 1
    while IFS="$(printf '\t')" read -r meta file; do
        [ -n "$meta" ] || continue
        old="${meta%% *}"; old="${old#:}"; new="${meta#* }"; new="${new%% *}"
        ok=false
        case "$old:$new" in 000000:100644|100644:100644|100644:000000) ok=true ;; esac
        if kit_policy_path "$file" || review_is_record_path "$file"; then ok=false; fi
        if kit_source_mode "$root"; then
            case "$file" in memory/*|scripts/*|templates/*|workflows/*|commands/*|.github/*|AGENTS.md|CLAUDE.md) ok=false ;; esac
        fi
        for entry in "${spec_l01[@]}"; do
            case "$file" in "$entry"|"$entry"/*) ok=false ;; esac
        done
        if $ok; then
            ok=false
            while IFS= read -r entry; do
                [ -n "$entry" ] || continue
                case "$entry" in
                    */) case "$file" in "$entry"*) ok=true ;; esac ;;
                    *) [ "$file" != "$entry" ] || ok=true ;;
                esac
            done <<< "$allowed"
        fi
        $ok || printf '%s\n' "$file"
    done <<< "$raw"
}
path="specs/changes/$id.md"
close_entry_path=".prdkit/history/log/$id.md"
spec_l01=(specs/product.md specs/product specs/architecture.md specs/architecture specs/design.md specs/SPEC.md specs/decisions)
changed_since() { # sha [pathspec...] -> paths changed from sha to head, including edits to the folded log
    local sha="$1"; shift
    [ "$#" -gt 0 ] || set -- . ":(exclude)$path" ":(exclude)$close_entry_path"
    git -C "$root" diff --name-only --no-renames --ignore-submodules=none "$sha" "$head" -- "$@" | tr '\n' ' ' | sed 's/ $//'
}

check_crossed_pins() { # declarations at one tip, that tip, opposite tip
    # A new or updated declaration on one side must not pick up a different
    # document edit from the other. Unchanged pins permit intentional removal
    # or a coherent re-pin on the opposite side.
    local file pin
    while read -r file pin; do
        [ -n "$file" ] || continue
        case $'\n'"$start_bindings"$'\n' in *$'\n'"$file $pin"$'\n'*) continue ;; esac
        if _spec_history_git "$root" diff --quiet --no-ext-diff --no-textconv --ignore-submodules=none \
            "$start" "$3" -- ":(top,literal)$file"; then continue
        elif [ "$?" -ne 1 ]; then problems+=("Cannot check binding policy changes: $file"); continue; fi
        if ! _spec_history_git "$root" diff --quiet --no-ext-diff --no-textconv --ignore-submodules=none \
            "$2" "$3" -- ":(top,literal)$file"; then
            problems+=("Reconcile binding policy $file: its pin and document changed on different branches")
        fi
    done <<< "$1"
}

check_binding_edits() {
    local file changed target_bindings="$trusted_bindings" start_bindings
    if [ "$import_base" != "$policy_at" ] &&
        ! target_bindings="$(binding_documents "$root" "$import_base" "$constitution" 2>&1)"; then
        problems+=("Integration target: ${target_bindings:-cannot verify binding policies}"); return
    fi
    [ -n "$trusted_bindings$target_bindings$candidate_bindings" ] || return 0
    if [ "$start" != "$import_base" ]; then
        if ! start_bindings="$(binding_documents "$root" "$start" "$constitution" 2>&1)"; then
            problems+=("Merge base: ${start_bindings:-cannot verify binding policies}"); return
        fi
        check_crossed_pins "$target_bindings" "$import_base" "$head"
        check_crossed_pins "$candidate_bindings" "$head" "$import_base"
    fi
    # Even a mode-only edit or a document protected only on the trusted
    # default must go through the constitution's path rules.
    if ! changed="$(changed_since "$start" "$constitution")"; then
        problems+=("Cannot check changes to $constitution"); return
    fi
    [ -z "$changed" ] || return 0
    set --
    while read -r file _; do
        [ -z "$file" ] || set -- "$@" ":(top,literal)$file"
    done <<< "$trusted_bindings
$target_bindings
$candidate_bindings"
    if ! changed="$(changed_since "$start" "$@")"; then
        problems+=("Cannot check changes to binding policies")
    elif [ -n "$changed" ]; then
        problems+=("Binding policy changes ($changed) require a reviewed pin update in $constitution")
    fi
}

if [ "$host" = none ]; then
    # Validate the object reads before distinguishing absent metadata from malformed metadata.
    if ! git -C "$root" ls-tree "$head" -- .prdkit/history/log.md "$close_entry_path" > "$work/head-log-tree"; then
        problems+=("Cannot read the history tree at $head; make the required objects available locally")
    fi
    if ! log="$(spec_local_log_for_change "$root" "$head" "$id")"; then
        problems+=("Cannot read the history log at $head; make the required objects available locally")
    fi
fi
last=""; before_selected="${#problems[@]}"; record_read=false
if $external; then :
elif GIT_NO_REPLACE_OBJECTS=1 GIT_NO_LAZY_FETCH=1 git -C "$root" cat-file -e "$head:$path" 2>/dev/null; then
    record_at="$head"
elif last="$(GIT_NO_REPLACE_OBJECTS=1 GIT_NO_LAZY_FETCH=1 git -C "$root" log -1 --format=%H "$head" -- "$path" 2>/dev/null)" &&
    [ -n "$last" ] && GIT_NO_REPLACE_OBJECTS=1 GIT_NO_LAZY_FETCH=1 git -C "$root" cat-file -e "$last^:$path" 2>/dev/null; then
    record_at="$last^"
fi
if $external; then :
elif [ -z "$record_at" ]; then
    hint=" (a shallow clone needs the branch history)"
    problems+=("No change record $path at $head or in its history$hint")
elif ! GIT_NO_REPLACE_OBJECTS=1 GIT_NO_LAZY_FETCH=1 git -C "$root" cat-file blob "$record_at:$path" > "$work/selected-record" ||
    ! verify_lf_file "$work/selected-record"; then
    problems+=("$path at $record_at must be readable LF-terminated Markdown")
else
    # Closing a change deletes its record; the same history must add its log entry.
    if [ "$record_at" = "$head" ]; then :
    elif [ "$host" = github ] && ! log="$(spec_log_entries_at "$root" "$head" "$id")"; then
        problems+=("$id is closed (its record is deleted), but the log at $head cannot be read without fetching from the promisor remote (a partial clone with Git older than 2.45): fetch the branch's blobs or use Git 2.45+")
    elif ! grep -q "^- [0-9-]* $id:" <<< "$log"; then
        problems+=("$id is closed (its record is deleted) but the log at $head has no '- <date> $id: <what changed>' entry (.prdkit/history/log/$id.md, as close-change.sh writes it, or its compacted line in .prdkit/history/log.md)")
    elif ! log_mode="$(GIT_NO_REPLACE_OBJECTS=1 GIT_NO_LAZY_FETCH=1 git -C "$root" ls-tree "$last" -- "$close_entry_path")" ||
        [[ "$log_mode" != '100644 blob '* ]] ||
        ! GIT_NO_REPLACE_OBJECTS=1 GIT_NO_LAZY_FETCH=1 git -C "$root" cat-file blob "$last:$close_entry_path" > "$work/close-entry" ||
        ! spec_log_entry_valid "$work/close-entry" "$id"; then
        problems+=("$id was closed without .prdkit/history/log/$id.md at the closing commit; use the current per-change entry format from close-change.sh, not a direct edit to .prdkit/history/log.md")
    elif [ "$host" = github ] && ! close_binding="$(_spec_history_git "$root" show -s \
        --format='%(trailers:key=Prdkit-Close-Carrier,valueonly)' "$last")"; then
        problems+=("Cannot read the close binding for $id at $last")
    elif [ "$host" = github ] && [ -n "${close_binding:-}" ]; then
        problems+=("$id was closed under a carrier binding; run the gate for its carrier")
    fi
    # Each log path must be a plain file. The per-change entry is exactly one line.
    while read -r log_mode log_type log_sha log_path; do
        case "$log_mode $log_type" in
            "100644 blob"|"100755 blob")
                [ "$log_path" != .prdkit/history/log.md ] || continue
                if ! spec_objects_local "$root"; then
                    problems+=("$log_path at $head cannot be checked without fetching from the promisor remote (a partial clone with Git older than 2.45): fetch the branch's blobs or use Git 2.45+")
                    continue
                fi
                if ! GIT_NO_LAZY_FETCH=1 git -C "$root" cat-file blob "$log_sha" > "$work/head-close-entry" 2>/dev/null ||
                    ! spec_log_entry_valid "$work/head-close-entry" "$id"; then
                    problems+=("$log_path at $head must hold one line, '- <date> $id: <what changed>', ending in LF")
                fi ;;
            *) problems+=("$log_path at $head is not a regular file; the log and the change's entry are plain files") ;;
        esac
    done < <(if [ "$host" = none ]; then cat "$work/head-log-tree"
        else GIT_NO_LAZY_FETCH=1 git -C "$root" ls-tree "$head" -- .prdkit/history/log.md "$close_entry_path" 2>/dev/null; fi)
    # The tier is the record's single **Tier** field; a second one, even in a comment, is refused.
    claims="$(record_tiers < "$work/selected-record")"
    case "$claims" in
        T[0-3]) tier="$claims" ;;
        *$'\n'*) problems+=("The record names more than one review tier ($(printf '%s' "$claims" | tr '\n' ' ')); keep exactly one **Tier** field") ;;
        \?*) problems+=("The record has a malformed **Tier** value: $(tier_expected "$claims")") ;;
        *) problems+=("The record names no review tier (**Tier**: T0–T3)") ;;
    esac
    declared_tier="$tier"
    selected_checks_ok=false
    if [ "${#problems[@]}" -eq "$before_selected" ]; then selected_checks_ok=true; fi
    record_read=true
fi
# A sync moves the merge base past an independent opening, even for
# identical blobs. Walk every branch-side history. Combined merge status
# is all A only when the record was absent from every parent.
branch_created_record() { # path -> 1 if independently added, 0 otherwise
    GIT_ALLOW_PROTOCOL="" _spec_history_git "$root" log --full-history --root -c \
        --no-renames --no-color --no-ext-diff --no-textconv --format= --name-status \
        "$start..$head" -- "$1" |
        LC_ALL=C awk -F '\t' -v path="$1" '
            NF == 0 { next }
            NF != 2 || $2 != path || $1 !~ /^[AMDT]+$/ { exit 1 }
            $1 ~ /^A+$/ { added = 1 }
            END { print added + 0 }'
}

# Two clones can draw the same full ID before either sees the other's
# work. Continuing a shared open record is fine; adopting another branch's
# independent creation or reusing an already closed ID is not.
check_coded_identity() { # path from the validated record inventory
    local path="$1" id="${1#specs/changes/}" inherited current history added=0 open
    id="${id%.md}"
    is_change_id "$id" || return 0
    [[ "${id%%-*}" =~ ^[0-9]{3,}$ ]] && return 0
    if ! inherited="$(_spec_regular_blob_at "$root" "$start" "$path")" ||
        ! current="$(_spec_regular_blob_at "$root" "$import_base" "$path")" ||
        ! history="$(spec_local_log_for_change "$root" "$import_base" "$id")" ||
        { [ -n "$inherited" ] && [ -n "$current" ] && ! added="$(branch_created_record "$path")"; }; then
        problems+=("Cannot check $id against the target's records and history; make the committed files available locally")
    elif { [ -n "$current" ] && { [ -z "$inherited" ] || [ "$added" = 1 ]; }; } ||
         grep -q "^- [0-9-]* $id:" <<< "$history"; then
        problems+=("$id is already in use on $base_ref; reconcile the records and use a fresh full ID for independent work")
    elif ! open="$(_spec_regular_blob_at "$root" "$head" "$path")" ||
        { [ -n "$open" ] && ! history="$(spec_local_log_for_change "$root" "$head" "$id")"; }; then
        problems+=("Cannot check $id against the candidate's records and history; make the committed files available locally")
    elif [ -n "$open" ] && grep -q "^- [0-9-]* $id:" <<< "$history"; then
        problems+=("$id is both open and closed at $head; reconcile the record and history before review")
    fi
}

# An external carrier's tier comes from its verified source record; the receiving PR's own floors still apply.
if $external || $record_read; then
    # Use the same pinned import commit as the history scan for the effective tier and path checks.
    if [ "$path_route" = active ]; then
        bases=""
        if $base_trusted && [ "$(_spec_history_git "$root" rev-parse --is-shallow-repository)" = false ]; then
            bases="$(GIT_ALLOW_PROTOCOL="" _spec_history_git "$root" merge-base --all "$import_base" "$head" 2>/dev/null)" || bases=""
        fi
    elif [ -n "$base_ref" ]; then
        bases="$(GIT_NO_REPLACE_OBJECTS=1 git -C "$root" merge-base --all "${import_base:-$base_ref}" "$head" 2>/dev/null)" || bases=""
    else bases=""; fi
    if [ -n "$bases" ]; then
        if [[ "$bases" == *$'\n'* ]]; then
            problems+=("$base_ref and $head have multiple merge bases; merge the target into the branch to establish one change start")
        elif [[ "$bases" =~ ^([0-9a-f]{40}|[0-9a-f]{64})$ ]]; then
            start="$bases"
        fi
    fi
    if $base_trusted && [ -n "$start" ] && [ "$start" != "$head" ]; then
        check_binding_edits
    fi
    if ! $external && $base_trusted && [ -n "$start" ] && [ "$start" != "$head" ]; then
        check_coded_identity "$path"
    fi
    if $external && [ -n "$start" ] && [ "$start" != "$head" ]; then
        if ! touched="$(changed_since "$start" specs/changes .prdkit/history/log .prdkit/history/log.md)"; then
            problems+=("Cannot read the change's record paths; make the required objects available locally")
        elif [ -n "$touched" ]; then
            problems+=("External carrier $id competes with local record changes ($touched); keep one carrier per PR")
        fi
    fi
    if [ -n "$topology" ] && [ "${#problems[@]}" -eq 0 ]; then evaluate_topology; fi
    if $external && [ "$topology_status" = verified ]; then
        if IFS= read -r tier < "$work/carrier-tier" && [[ "$tier" =~ ^T[0-3]$ ]]; then declared_tier="$tier"
        else tier=""; problems+=("Cannot read the external carrier's verified tier."); fi
    fi
    if [ -n "$topology" ] && [ -n "$start" ] && [ "$start" != "$head" ] && ! $external; then
        protect_distributed_records
    fi
    ride_along_closes
    if [ "$host" = github ] && ! $external && $record_history_available && [ -n "$start" ] && [ "$start" != "$head" ]; then
        check_carrier_closes
    fi
    if ! $external && ! $topology_invalid && { [ -z "$topology" ] || [ "$topology_status" = verified ]; }; then
        check_decision_delivery
    elif $external && [ "$topology_status" = verified ]; then
        external_layer_floors
        decision_evaluated=true
    fi
    # A branch may raise its tier, never lower it. Check touched records at the trusted default,
    # import base, change start and branch revisions. An L0 edit (specs/product.md, specs/product/) is T3.
    before_floors="${#problems[@]}"
    $external || trusted_floors "$path"
    if [ -n "$start" ]; then
        if $record_history_available && ! $external; then
            # Keep the carrier's full history: it can follow a target-side version through a merge
            # even when the branch-side inventory does not select that path in the merge diff.
            if ! GIT_ALLOW_PROTOCOL="" _spec_history_git "$root" rev-list --full-history "$start..$head" -- "$path" > "$work/carrier-commits" ||
                ! verify_lf_file "$work/carrier-commits" allow-empty; then
                problems+=("Cannot read the change record's commit history; make the required objects available locally")
            else
                while IFS= read -r commit; do
                    if commit_floor="$(tier_floor_of "$commit")"; then
                        raise_floor "$commit_floor" "commit ${commit:0:12} ($path)"
                    else
                        problems+=("Cannot read $path at $commit; make the required objects available locally")
                    fi
                done < "$work/carrier-commits"
            fi
            touched_record_floors
        fi
        if [ "$start" != "$head" ]; then
            if ! changed_l0="$(changed_since "$start" specs/product.md specs/product)" &&
                { [ "$host" = none ] || [ "$path_route" = active ]; }; then
                problems+=("Cannot determine L0 changes; make the required objects available locally")
            elif [ -n "$changed_l0" ]; then raise_floor T3 "its L0 edit ($changed_l0)" l0; fi
        fi
    fi
    if [ -n "$layer_floor_path" ]; then
        raise_floor T3 "its L1 edit ($(LC_ALL=C printf '%q' "$layer_floor_path"))" layer
    fi
    if [ "$decision_status" = refused ]; then
        raise_floor T3 "decision delivery ($decision_reason)" decision
    fi
    if $record_history_available && [ "${#problems[@]}" -eq "$before_floors" ]; then legacy_known=true; fi
    if [ -n "$tier" ] && [ -n "$floor" ] && [[ "$tier" < "$floor" ]]; then
        problems+=("The record claims $tier, but its floor is $floor, from $floor_at: a branch may raise its tier, never lower it; claim **Tier**: $floor")
        tier="$floor"
    fi
    # The record and the log are valid only as regular, non-executable files, where
    # the change starts and at its head: a directory there would exempt everything inside it, and
    # converting or deleting an unsafe entry would hide that transition.
    metadata_ends=("$head"); [ -z "$start" ] || [ "$start" = "$head" ] || metadata_ends=("$start" "$head")
    for at in "${metadata_ends[@]}"; do
        where="$head"; [ "$at" = "$head" ] || where="the change's start ${start:0:12}"
        if ! odd="$(metadata_mode_problems "$at")"; then
            problems+=("The tree at $where cannot be read to check the record and the log")
        elif [ -n "$odd" ] && [ "$at" = "$head" ]; then
            problems+=("$(printf '%s' "$odd" | tr '\n' ' ' | sed 's/ $//') must stay a regular, non-executable file")
        elif [ -n "$odd" ]; then
            problems+=("$(printf '%s' "$odd" | tr '\n' ' ' | sed 's/ $//') is not a regular, non-executable file at $where, so changing it cannot be exempt from review; fix it on the base first")
        fi
    done
    if $base_trusted && [ -n "$start" ] && [ "$start" != "$head" ]; then
        if ! changed="$(changed_since "$start")" && [ "$host" = none ]; then
            problems+=("Cannot read the change's diff; make the required objects available locally")
        elif [ -z "$changed" ]; then record_only=true; fi
    fi
    if [ "$tier" = T0 ] && ! $record_only && [ -n "$policy_at" ] && [ -n "$start" ]; then
        # The tier is checked, not taken as the record's claim.
        t0_policy_ok=true
        if [ "$host" = none ] && [ "$path_route" != active ]; then
            if ! config_blob="$(_spec_regular_blob_at "$root" "$policy_at" "$policy_config")" ||
                { [ -n "$config_blob" ] &&
                    ! { git -C "$root" cat-file blob "$config_blob" > "$work/config" &&
                        verify_lf_file "$work/config" allow-empty &&
                        spec_review_config_section < "$work/config" > "$work/t0-config"; }; }; then
                t0_policy_ok=false
                problems+=("Cannot read the committed T0 policy on $base_ref; make its config and objects available locally")
            elif [ -z "$config_blob" ]; then : > "$work/t0-config"; fi
        fi
        if ! $t0_policy_ok; then :
        elif ! t0_bad="$(t0_violations "$start" "$head")"; then
            problems+=("T0: the change's diff from ${start:0:12} cannot be read, so it cannot be shown to be docs only")
        elif [ -n "$t0_bad" ]; then
            n_bad="$(printf '%s\n' "$t0_bad" | wc -l | tr -d ' ')"
            shown="$(printf '%s\n' "$t0_bad" | head -n 10 | tr '\n' ' ' | sed 's/ $//')"
            [ "$n_bad" -le 10 ] || shown="$shown and $((n_bad - 10)) more"
            if [ -z "$(t0_paths "$policy_at")" ]; then
                problems+=("T0 is docs only, and the trusted base's $policy_config lists no review-t0-paths, so T0 covers only the record and its validated closing metadata; this change also touches: $shown. Claim T1 or higher")
            else
                problems+=("T0 is docs only: these changed paths are not regular files under the trusted base's review-t0-paths (or are policy, another change record or the L0/L1 spec): $shown. Claim T1 or higher")
            fi
        fi
    fi
    if [ -z "$start" ] || [ "$start" = "$head" ]; then
        problems+=("No change range from $base_ref to $head")
    fi
fi

evaluate_path_policy() {
    local line duplicate="" assignment mode=path mapping_state=valid issuer_state=read read_status=0
    local label='.prdkit/memory/config.md' runtime
    runtime="Cannot evaluate review-path-policy: install or upgrade Product-Kit (review_path_policy.py and review_check_map.py) and use Python 3.11 or newer"
    {
        IFS= read -r line && [[ "$line" =~ ^[1-9][0-9]*$ ]] || return 1
        IFS= read -r duplicate || duplicate=""
    } < "$work/path-lines"
    if [ -n "$duplicate" ]; then
        path_policy_refuse invalid duplicate-assignment review-path-policy \
            "Duplicate review-path-policy assignments at $label lines $line and $duplicate"
    elif ! verify_lf_file "$work/path-config"; then
        path_policy_refuse invalid invalid-framing review-path-policy \
            "$label line $line: review-path-policy requires NUL-free, CR-free, LF-terminated policy text"
    elif [ -s "$work/path-section-error" ]; then
        path_policy_refuse invalid invalid-section review-path-policy \
            "$label line $line: review-path-policy: $(cat "$work/path-section-error")"
    elif ! assignment="$(sed -n "${line}p" "$work/path-section")" || [[ "$assignment" != '- review-path-policy: '* ]]; then
        path_policy_refuse invalid invalid-assignment review-path-policy \
            "$label line $line: expected - review-path-policy: <one-line JSON object> in ## Configuration"
    elif ! { [ -f "$SCRIPT_DIR/review_path_policy.py" ] && [ -f "$SCRIPT_DIR/review_check_map.py" ] &&
        command -v python3 >/dev/null &&
        python3 -I -B -c 'import sys; sys.exit(sys.version_info < (3, 11))' 2>/dev/null; }; then
        path_policy_refuse unavailable unavailable-runtime review-path-policy "$runtime"
    else
        [ "$host" != none ] || mode=local
        : > "$work/path-issuers" || return 1
        review_read_fields "$mode" "$root" "$policy_at" "$work" < "$work/path-section" || read_status=$?
        if [ "$read_status" -eq 0 ]; then
            printf '%s\n' "$REVIEW_LENSES" > "$work/path-mapping" || return 1
        else
            mapping_state=invalid
            [ "$read_status" -ne 2 ] || mapping_state=unavailable
            printf '%s\n' "$RC_ERROR" > "$work/path-mapping-error" || return 1
        fi
        printf '%s' "${assignment#- review-path-policy: }" > "$work/path-value" || return 1
        if ! review_path_python evaluate "$root" "$import_base" "$start" "$head" "$declared_tier" \
            "$floor" "$floor_kind" "$floor_at" "$host" "$line" "$mapping_state" "$issuer_state" "$legacy_known" ||
            [ ! -s "$work/path-obligations" ] || ! IFS=' ' read -r effective path_state < "$work/path-tier"; then
            path_policy_refuse unavailable unavailable-runtime review-path-policy "$runtime"
            return 0
        fi
        case "$effective:$path_state" in
            T[0-3]:evaluated|T[0-3]:invalid) tier="$effective" ;;
            unknown:invalid|unknown:unavailable) ;;
            *) return 1 ;;
        esac
        path_evaluated=true
    fi
}

path_evaluated=false; path_state=""
if [ "$path_route" = active ]; then
    if ! evaluate_path_policy; then
        path_policy_refuse unavailable unavailable-result review-path-policy "Cannot read the review-path-policy evaluation for $head"
    fi
    if $closes; then
        # A ride-along close is reviewed at the exact head by every role: no carry, no close parent.
        # shellcheck disable=SC2034 # read by host_review_prepare in github-reviews-lib.sh
        REVIEW_OWNER_APPROVAL=exact-head
        [ "$REVIEW_PUBLISHER_APPROVAL" != diff-carry ] || REVIEW_PUBLISHER_APPROVAL=exact-head
    fi
    if [ "$host" = github ] && [ "$path_state" = evaluated ] && [ ! -s "$work/path-issuers" ]; then
        host_review_prepare "$root" "$policy_at" "$base_canonical" "$import_base" "$head" "$pr_url" "$work" "$online"
    fi
fi
if $reviews_fetched; then
    # The record lookup uses <deletion commit>^ for a closed record.
    if [ "$record_at" = "$head^" ] && [ "${#problems[@]}" -eq 0 ] && ! $closes; then
        close_parent="$(review_close_parent 2>/dev/null)" || close_parent=""
    fi
fi
if [ "$host" = none ]; then
    case "$tier" in T[1-3]) warnings+=("$tier review minimum was not host-verified.") ;; esac
else
    host_review_finish "$root" "$policy_at" "$import_base" "$start" "$head" "$tier" "$close_parent" "$work" "$close_entry_path"
fi
if $path_evaluated; then
    if review_path_python render "$host" "$head" "$authority" &&
        [ -f "$work/path-policy-problems" ] && [ -f "$work/path-policy-text" ] &&
        [ -f "$work/path-policy-warnings" ] &&
        IFS= read -r path_policy < "$work/path-policy.json" && [ -n "$path_policy" ]; then
        while IFS= read -r problem; do problems+=("$problem"); done < "$work/path-policy-problems"
        while IFS= read -r advisory; do warnings+=("$advisory"); done < "$work/path-policy-warnings"
    else
        path_policy_refuse unavailable unavailable-result review-path-policy "Cannot render the review-path-policy result for $head"
    fi
fi
if [ "$topology_status" = verified ] && [ "${#problems[@]}" -eq 0 ] && ! run_topology finish; then
    problems+=("Cannot rebind the spec topology for $head.")
    topology_status=unavailable
fi
if [ -n "$carrier_declared" ] && [ "${#problems[@]}" -eq 0 ]; then check_carrier_selector "$carrier_declared"; fi
if [ -n "${carrier_close_summary:-}" ] && ! review_refs_bound; then
    problems+=("The bound target, policy or head moved while verifying the carrier close; recheck")
    decision_evaluated=false
fi
if [ "$decision_status" = verified ] && [ -n "$topology" ] && [ "$topology_status" != verified ]; then
    decision_status=""
    tier=T3
elif [ "$decision_status" = verified ] && ! review_refs_bound; then
    decision_refuse unbound-range "The bound target, policy or head moved while verifying $path; recheck"
    tier=T3
fi
result=pass; [ "${#problems[@]}" -eq 0 ] || result=fail
# Advisory: a reviewed PR-scoped record still at this head would merge open (review.md, Closing).
record_open=false
if [ "$result" = pass ] && [ "$record_at" = "$head" ]; then
    if ! open_changes="$(spec_unclosed_changes "$root" "$head")" && [ "$host" = none ]; then
        problems+=("Cannot determine which records remain open at $head; make the required objects available locally")
        result=fail
    else
        case $'\n'"$open_changes"$'\n' in *$'\n'"$id"$'\n'*) record_open=true ;; esac
    fi
fi
# Explain the already-final verdict. No advice feeds tier, problems, approvals or exit.
owner_status=unproven; owner_reason=no-delegated-decision
owner_proof=""; required_lenses='[]'; requires_owner=false
reported_tier="$tier"
if [ "$tier" = T3 ]; then
    requires_owner=true
    if [ -n "$lenses" ]; then required_lenses='["design"]'; fi
fi
if $path_evaluated && [ -n "$path_policy" ]; then
    IFS= read -r required_lenses < "$work/path-lens-names" || required_lenses=null
elif [ "$path_route" != absent ]; then
    required_lenses=null
fi
# A skipped decision check can hide a T3 floor even when history is complete.
# Missing reviews alone do not make a resolved requirement unknown.
if ! $decision_evaluated || [ "$decision_reason" = unbound-range ] ||
    ! $layer_policy_known || { [ "$host" = github ] && ! $host_policy_known; } ||
    ! $legacy_known || ! $record_history_clean || [ -z "$declared_tier" ] || [ -z "$start" ] ||
    [ "$start" = "$head" ] || [ "$required_lenses" = null ] || $topology_invalid ||
    { [ -n "$topology" ] && [ "$topology_status" != verified ]; } ||
    { ! $external && ! "${selected_checks_ok:-false}"; }; then
    reported_tier=""
elif [ "$decision_status" = refused ]; then
    owner_reason="$decision_reason"
    case "$decision_reason" in outside-bounds|protected-path) owner_status="new-decision" ;; esac
elif [ "$requires_owner" = true ]; then
    owner_status=reserved; owner_reason=t3-owner-approval
elif [ "$decision_status" = verified ]; then
    if [ "$authority" != host ]; then owner_reason=live-review-required
    elif ! $owner_scope; then owner_reason=use-owner-scope
    elif [ -n "$topology" ] || [ "$trusted_default" != "$base_canonical" ] ||
        [ "$start" != "$import_base" ] || [ "$policy_at" != "$import_base" ]; then
        owner_reason=need-current-default-target
    elif github_review_scope; then
        owner_status="$(jq -er .status <<< "$owner_proof")"
        owner_reason="$(jq -er .reason <<< "$owner_proof")"
    else owner_reason=scope-proof-unavailable; owner_proof=""; fi
fi
# Bind the entire summary after the last read. A new range can change both
# path and tier requirements, so adding design to an old lens list is unsafe.
if [ -z "$reported_tier" ] || ! review_refs_bound; then
    reported_tier=""; required_lenses=null; requires_owner=null
    owner_proof=""; owner_status=unproven; owner_reason=unresolved-review-tier
fi
if $json; then
    json_result="$result"
    if [ "$host" = github ] && [ "$authority" != host ]; then json_result=preview; fi
    reported_trust="$base_trusted"
    [ "$host" != none ] || reported_trust=false
    printf '{"result":"%s","change":"%s","head":"%s","base":"%s","base_trusted":%s,"policy_at":"%s","record_only":%s,"record_open":%s,"tier":"%s","rigor":"%s","record_at":"%s","reviews":%s,' \
        "$json_result" "$id" "$head" "$(json_escape "$base_ref")" "$reported_trust" "$policy_at" "$record_only" "$record_open" "$tier" "$rigor" "$(json_escape "$record_at")" "$approvals"
    printf '"blocking":%s,"authority":"%s","pr":"%s","pr_head":"%s","head_is_pr_head":%s,"problems":%s' \
        "$blocking" "$authority" "$(json_escape "$pr_url")" "$pr_head" "$head_is_pr_head" "$(json_array ${problems[@]+"${problems[@]}"})"
    printf ',"review_tier":{"tier":%s,"required_lenses":%s,"owner_approval_required":%s}' \
        "$(decision_json_value "$reported_tier")" "$required_lenses" "$requires_owner"
    if [ -n "$owner_proof" ]; then printf ',"owner_decision":%s' "$owner_proof"
    else printf ',"owner_decision":{"advisory":true,"status":"%s","reason":"%s"}' "$owner_status" "$owner_reason"; fi
    if [ -n "$lenses" ]; then printf ',"areas":%s' "$areas"; fi
    if [ -n "$path_checks" ]; then printf ',"path_checks":%s' "$path_checks"; fi
    if [ -n "$owner_evidence" ]; then printf ',"owner_approval":%s' "$owner_evidence"; fi
    if [ -n "$owner_policy_change" ]; then printf ',"owner_approval_policy_change":%s' "$owner_policy_change"; fi
    if [ "$rejected_owner_commits" != '[]' ]; then
        printf ',"owner_approval_not_ancestors":%s' "$rejected_owner_commits"
    fi
    if [ "$repointed" != '[]' ]; then printf ',"reviews_repointed":%s' "$(jq -c 'map(del(.bound))' <<< "$repointed")"; fi
    if [ "$publisher_approval" = diff-carry ]; then
        printf ',"publisher_approval":{"mode":"%s"},"reviews_carried":%s' "$publisher_approval" "$reviews_carried"
    fi
    if [ "$host" = none ] || [ "${#warnings[@]}" -ne 0 ]; then
        printf ',"warnings":%s' "$(json_array ${warnings[@]+"${warnings[@]}"})"
    fi
    if [ -n "$path_policy" ]; then printf ',"review_path_policy":%s' "$path_policy"; fi
    if [ -n "$topology_evidence" ]; then printf ',"multi_repo":%s' "$topology_evidence"; fi
    if [ -n "$decision_status" ]; then
        printf ',"decision_delivery":{"status":"%s","reason":%s,"parent":%s,"task":%s,"target":%s,"head":"%s","parent_blob":%s}' \
            "$decision_status" "$(decision_json_value "$decision_reason")" "$(decision_json_value "$decision_parent")" \
            "$(decision_json_value "$decision_task")" "$(decision_json_value "$import_base")" "$head" \
            "$(decision_json_value "$decision_blob")"
    fi
    if $diagnostics; then
        printf ',"diagnostics":{"base_ref":"%s","base_at":"%s","policy_ref":"%s","policy_at":"%s","head":"%s"}' \
            "$(json_escape "$base_canonical")" "$import_base" "$(json_escape "$trusted_default")" "$policy_at" "$head"
        # Source adapters need the actual rule, not free-form problems containing PR paths.
        if kit_source_mode "$root"; then
            config_state="$path_route"
            if [ "$path_route" = absent ]; then
                if [ -s "$work/path-config" ]; then config_state=configured; else config_state=defaults; fi
            fi
            t0_violation=false
            if [ -n "${t0_bad:-}" ]; then t0_violation=true; fi
            printf ',"source_review":{"start":"%s","config":"%s","layers":"%s","declared":"%s","floor":"%s","rule":"%s","t0_violation":%s,"history_clean":%s}' \
                "$start" "$config_state" "$layer_floors" "$declared_tier" "$floor" "$floor_kind" \
                "$t0_violation" "$record_history_clean"
        fi
    fi
    printf '}\n'
elif [ "$result" = pass ]; then
    if [ "$host" = none ]; then
        printf "PASS %s: structural checks passed on %s. Approval is the project's responsibility and was not host-verified.\n" "$id" "$head"
    elif $online; then printf 'PASS %s: %s review minimum met on %s.\n' "$id" "$tier" "$head"
    else printf 'PREVIEW %s: local structure checked; use --pr for approval.\n' "$id"; fi
    ! $record_open || printf 'Note: %s is still at this head.\n' "$path"
else
    printf 'FAIL %s at %s:\n' "$id" "$head"
    printf '  %s\n' "${problems[@]}"
fi
if ! $json; then
    printf 'Review tier: %s; required lenses: %s. Owner decision (advisory): %s (%s).\n' \
        "${reported_tier:-unknown}" "$required_lenses" "$owner_status" "$owner_reason"
    if [ "$topology_status" = verified ]; then printf '%s\n' "$topology_summary"; fi
    if [ -n "${carrier_close_summary:-}" ]; then printf '%s\n' "$carrier_close_summary"; fi
    if [ "$decision_status" = verified ]; then printf '%s\n' "$decision_text"; fi
    for warning in ${warnings[@]+"${warnings[@]}"}; do printf 'Warning: %s\n' "$warning"; done
    if $path_evaluated && [ -s "$work/path-policy.json" ]; then
        cat "$work/path-policy-text"
    fi
    if [ -s "$work/path-checks-text" ]; then cat "$work/path-checks-text"; fi
    if [ -n "$owner_evidence" ]; then
        jq -r '(if .mode=="exact-head-opt-in" then
                    "T3 owner approval opted in via \(.opt_in.kind) \(.opt_in.url), given on \(.commit). Commits since approval:"
                else "T3 owner approval is per-PR, given on \(.commit). Commits since approval:" end),
            (.commits_since[] | "  " + .), (select(.more > 0) | "  +\(.more) more")' <<< "$owner_evidence"
    fi
    if [ "$rejected_owner_commits" != '[]' ]; then
        jq -r --arg head "$head" '.[] |
            "Per-PR owner approval on \(.) does not carry over: not a verified ancestor of \($head) (history may have been rewritten or be incomplete)."' \
            <<< "$rejected_owner_commits"
    fi
    if [ "$repointed" != '[]' ]; then
        jq -r --arg mode "$publisher_approval" '
            .[] | "GitHub reports review \(.review) by \(.reviewer) on \(.reported), which was pushed after the review; " +
            (if .given_on!="unknown" and .bound=="unknown" then "it was given on \(.given_on) but counts on no commit."
             elif $mode=="diff-carry" then
                if .given_on=="unknown" then "the commit it was given on is unknown." else "it was given on \(.given_on)." end
             elif .given_on=="unknown" then "it counts on no commit." else "it counts on \(.given_on)." end)' <<< "$repointed"
    fi
    if [ "$publisher_approval" = diff-carry ]; then
        printf 'Publisher approval mode: %s\n' "$publisher_approval"
        if [ "$reviews_carried" != '[]' ]; then
            jq -r '.[] | "Publisher review \(.review) by \(.reviewer), given on \(.given_on), counts at \(.head)."' <<< "$reviews_carried"
        fi
    fi
fi
[ "$result" = pass ] || exit 1
[ "$authority" = host ] || [ "$authority" = structural ] || exit 3
