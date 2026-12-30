#!/usr/bin/env bash
# Read GitHub PR evidence, including reviews and merged PR attribution.
#
# Invariants:
# Only the latest exact-head submission per eligible non-author account can grant approval by default.
# Push activity can rebind a moved review to the branch tip at submission, but cannot turn a
# review reported on another commit into an exact-head review.
# A publisher's latest submission can also grant approval from the parent of a validated close head.
# Under trusted diff-carry policy, a publisher's latest submission can grant approval from a
# verified submission-time tip with a byte-identical PR diff against its own trusted-target merge base.
# A non-linear range also requires a proven direct base merge onto that tip.
# Carry needs an unambiguous tip from the last push before submission and a continuous chain from
# that event to the current head: each later push must start at the previous push's resulting tip.
# A T3 owner under per-PR policy (or with an active opt-in) needs a latest deciding approval
# on a verified ancestor or the head. Opt-in markers apply only to their host-identified owner.
# Undismissed objections on any PR commit require a later eligible approval by that account.
# Report open objections separately from approvals after complete, consistent pagination.
# With lenses, publisher eligibility is the union of accounts mapped to trusted reviewers.
# Only the single raw Configuration section can establish policy.
#
# Threat model:
# Candidate policy and arbitrary review text cannot grant approval. Trust the authenticated GitHub
# response for account identity and read only the exact marker lines for opt-in.
# Unavailable, malformed or mismatched pages cannot grant approval or opt-in.
# shellcheck disable=SC2034,SC2016 # Public outputs; jq/GraphQL variables are literal.

github_merged_pull_requests() { # root; raw paginated merged PR inventory
    local url repo query LC_ALL=C
    local github_origin='^(https://github\.com/|git@github\.com:|ssh://git@github\.com/)([A-Za-z0-9][A-Za-z0-9-]*/[A-Za-z0-9_.-]+)$'
    url="$(git -C "$1" remote get-url --all origin)" || return 1
    [[ "$url" =~ $github_origin ]] || return 1
    repo="${BASH_REMATCH[2]%.git}"
    case "$repo/" in *'/./'*|*'/../'*|*'//'*) return 1 ;; esac
    query='query PrdkitMergedChangePRs($owner:String!, $name:String!, $endCursor:String) {
      repository(owner:$owner,name:$name) { nameWithOwner
        pullRequests(states:MERGED, first:100, after:$endCursor, orderBy:{field:CREATED_AT,direction:ASC}) {
          totalCount nodes { number headRefName } pageInfo { hasNextPage endCursor }
        }
      }
    }'
    printf '%s\n' "$repo"
    GH_PROMPT_DISABLED=1 GH_NO_UPDATE_NOTIFIER=1 exec gh api graphql --hostname github.com --paginate --slurp \
        -f query="$query" -f owner="${repo%/*}" -f name="${repo#*/}"
}

github_review_policy() {
    local root="$1" at="$2" config
    RC_ERROR="Cannot read trusted review policy at ${at:-origin/HEAD}"
    [ -n "$at" ] || return 1
    config="$(git -C "$root" show "$at:.prdkit/memory/config.md" | review_text_stream)" || return 1
    config="$(printf '%s\n' "$config" | spec_review_config_section 2>&1)" || { RC_ERROR="$config"; return 1; }
    review_read_fields legacy "$root" "$at" <<< "$config"
}

github_review_page() { # repo number cursor [connection [owner-approval mode]]; exec in a dedicated process
    local repo="$1" number="$2" cursor="$3" connection="${4:-reviews}" query actor_type="" args=()
    if [ "${5:-}" = exact-head-opt-in ] || [ "${owner_scope:-false}" = true ]; then
        actor_type='__typename '
    fi
    query='query PrdkitReviews($owner:String!, $name:String!, $number:Int!, $endCursor:String) {
      repository(owner:$owner,name:$name) { nameWithOwner pullRequest(number:$number) {
        number state headRefOid baseRefName headRefName headRepository { nameWithOwner }
        author { ... on User { databaseId } ... on Bot { databaseId } }
        reviews(first:100,after:$endCursor) { totalCount nodes {
          fullDatabaseId state submittedAt commit { oid } author { '"$actor_type"'... on User { databaseId } ... on Bot { databaseId } }
        } pageInfo { hasNextPage endCursor } }
      } }
    }'
    if [ "$connection" = comments ]; then
        query='query PrdkitOwnerComments($owner:String!, $name:String!, $number:Int!, $endCursor:String) {
          repository(owner:$owner,name:$name) { nameWithOwner pullRequest(number:$number) {
            number state headRefOid baseRefName author { ... on User { databaseId } ... on Bot { databaseId } }
            comments(first:100,after:$endCursor) { totalCount nodes {
              fullDatabaseId body createdAt updatedAt lastEditedAt url author { __typename ... on User { databaseId } }
            } pageInfo { hasNextPage endCursor } }
          } }
        }'
    fi
    [ -z "$cursor" ] || args=(-f "endCursor=$cursor")
    exec gh api graphql --hostname github.com -f query="$query" -f owner="${repo%/*}" -f name="${repo#*/}" \
        -F number="$number" ${args[@]+"${args[@]}"}
}

# Evidence only. Input is validated account<TAB>submittedAt<TAB>JSON records
# in GitHub page order. Full ISO seconds sort lexically; a tie goes to the
# later submission in host order, as in the policy replay below.
github_review_latest() {
    LC_ALL=C awk -F '\t' '
        {
            account="id:" $1
            if (!(account in time) || $2 >= time[account]) {
                time[account]=$2
                latest[account]=$3
            }
        }
        END { for (account in latest) print latest[account] }'
}

github_review_parse_pr() { # syntax only; no host lookup
    local re='^https://github\.com/([a-zA-Z0-9_.-]+/[a-zA-Z0-9_.-]+)/pull/([1-9][0-9]*)$'
    RC_ERROR='--pr must be a github.com pull request URL'
    [[ "$1" =~ $re ]] || return 1
    review_repo="${BASH_REMATCH[1]}"; review_number="${BASH_REMATCH[2]}"
}

github_review_bind_pr() { # URL private-work expected-head expected-base
    local work="$2" expected="$3" base="$4"
    github_review_parse_pr "$1" || return 1
    RC_ERROR='online review checks require gh and jq'
    command -v gh >/dev/null && command -v jq >/dev/null || return 1
    RC_ERROR='Incomplete, malformed or non-advancing GitHub review pages'
    github_review_fetch_pages "$work" reviews || return 1
    pr_head="$(jq -r '.headRefOid' "$work/validated")" || return 1
    RC_ERROR='The PR head or target differs from the checked head and trusted base'
    [ "$pr_head" = "$expected" ] && [ "$(jq -r .baseRefName "$work/validated")" = "$base" ]
}

github_review_fetch() { # URL private-work expected-head expected-base
    github_review_bind_pr "$@" && github_review_bind_pushes "$2" "$3"
}

# GitHub moves an existing review to a new head when a base merge leaves the PR diff unchanged,
# and then reports the new head as the review's commit. Server-side push activity on the head ref
# shows when each commit arrived: a review reported on a commit that arrived only after the review
# was submitted was moved there, and was given on the tip the ref had at submission (or on an
# unknown commit when the activity does not show one). Do not rebind a moved approval to the PR head;
# a moved non-approval still binds there and clears that account's earlier head approval.
github_review_bind_pushes() { # private work directory and PR head
    local work="$1" head="$2" submitted repo ref encoded bound
    repointed='[]'
    submitted="$(jq -s '[.[].reviews.nodes[] | select(.state!="PENDING")] | length' "$work/pages")" || return 1
    [ "$submitted" -gt 0 ] || return 0
    repo="$(jq -r '.headRepository.nameWithOwner // ""' "$work/validated")" || return 1
    ref="$(jq -r '.headRefName' "$work/validated")" || return 1
    RC_ERROR="Cannot tell which commit each review was given on: the PR's head repository is unavailable"
    [[ "$repo" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || return 1
    encoded="$(printf 'refs/heads/%s' "$ref" | jq -sRr @uri)" || return 1
    RC_ERROR="Cannot read the push activity of $repo $ref, which shows which commit each review was given on"
    (exec gh api --hostname github.com --paginate --slurp "repos/$repo/activity?ref=$encoded&per_page=100") > "$work/activity" || return 1
    bound="$(jq -sc --slurpfile activity "$work/activity" --arg ref "refs/heads/$ref" --arg head "$head" \
        --arg mode "$REVIEW_PUBLISHER_APPROVAL" '
        def sha: type=="string" and test("^[0-9a-f]{40}\\z");
        def timestamp: type=="string" and test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z\\z") and
            (. as $at | try (fromdateiso8601 | todateiso8601 == $at) catch false);
        . as $reviews | ("0" * 40) as $none |
        if ($activity|length)!=1 or ($activity[0]|type)!="array" or any($activity[0][]; type!="array") then error("activity pages")
        else [$activity[0][][]] end |
        if any(.[]; (.id|type)!="number" or (.timestamp|timestamp|not) or .ref!=$ref or
            (.after|sha|not) or (.activity_type|type)!="string") then error("activity entry") else . end |
        . as $feed |
        sort_by([.timestamp, .id]) as $pushes |
        ($pushes | map(select(.after!=$none)) | group_by(.after) |
            map({key:.[0].after, value:(map(.timestamp)|min)}) | from_entries) as $arrived |
        if ($arrived|has($head)|not) then error("head arrival") else . end |
        # A push in the submission second leaves the tip at submission unknown.
        def tip($at): if any($pushes[]; .timestamp == $at) then "unknown" else
            [$pushes[] | select(.timestamp < $at)] | last | .after // $none |
            if .==$none then "unknown" else . end end;
        def carry_chain($at):
            ($pushes | map(select(.timestamp < $at)) | last | .timestamp) as $start |
            ($pushes | map(select(.timestamp >= $start))) as $chain |
            # Sorting must not hide an out-of-order newest-first feed.
            ($feed | reverse | map(.timestamp)) == ($pushes | map(.timestamp)) and
            $chain[-1].after == $head and all($chain[]; (.before|sha)) and
            all(range(1; $chain|length); . as $i |
                $chain[$i].timestamp > $chain[$i-1].timestamp and
                $chain[$i].before == $chain[$i-1].after);
        def moved: .state!="PENDING" and ($arrived[.commit.oid] // "") >= .submittedAt;
        # A SHA may have arrived earlier and then returned after submission. Keep the
        # existing binding for exact-head and owner decisions; require the tip for carry.
        def bind:
            tip(.submittedAt) as $tip |
            (if moved then .commit.oid = (if $tip==$head and .state=="APPROVED" then "unknown" else $tip end)
             else . end) |
            (if $mode=="diff-carry" and .state=="APPROVED" then
                .publisher_origin = (if .commit.oid!=$head and $tip!="unknown" and $tip==.commit.oid and
                    carry_chain(.submittedAt) then $tip else null end)
            else . end) |
            # The close exception also needs the commit to have been the tip at submission.
            .at_tip = ($tip!="unknown" and $tip==.commit.oid);
        {pages: ($reviews | map(.reviews.nodes |= map(bind))),
         repointed: [$reviews[].reviews.nodes[] | select(moved) |
            {review:(.fullDatabaseId|tostring), reviewer:.author.databaseId, reported:.commit.oid,
             given_on:tip(.submittedAt), bound:(bind|.commit.oid)}]}' "$work/pages")" || return 1
    jq -c '.pages[]' <<< "$bound" > "$work/pages" || return 1
    repointed="$(jq -c .repointed <<< "$bound")" || return 1
}

github_review_fetch_pages() { # private work directory and GitHub connection (reviews or comments)
    local work="$1" connection="$2" cursor="" next count=0 total="" page_total page_count
    : > "$work/pages" && : > "$work/cursors" || return 1
    while :; do
        (github_review_page "$review_repo" "$review_number" "$cursor" "$connection" "$REVIEW_OWNER_APPROVAL") > "$work/page" || return 1
        jq -esc --argjson number "$review_number" --arg connection "$connection" \
          --arg repo "${topology:+$review_repo}" '
          def id: type=="number" and .>0 and .==floor and .<9007199254740992;
          def sha: type=="string" and test("^[0-9a-f]{40}\\z");
          def timestamp: type=="string" and test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z\\z");
          if length==1 and (.[0].errors // [])==[] then .[0].data.repository |
            select($repo=="" or (.nameWithOwner | type=="string" and ascii_downcase==($repo|ascii_downcase))) |
            .pullRequest else null end |
          select(.number==$number and .state=="OPEN" and (.headRefOid|sha) and (.baseRefName|type=="string") and
            (if $connection=="reviews" then (.headRefName|type=="string" and length>0) and
                (.headRepository==null or (.headRepository.nameWithOwner|type=="string")) else true end) and
            (.author.databaseId|id) and (.[$connection] as $r |
              ($r.totalCount|type=="number" and .>=0 and .==floor) and
              ($r.nodes|type=="array" and length<=100) and
              ($r.pageInfo.hasNextPage|type=="boolean") and
              ($r.pageInfo|has("endCursor")) and
              ($r.pageInfo.endCursor==null or ($r.pageInfo.endCursor|type=="string" and length>0 and (test("[[:cntrl:]]")|not))) and
              (if $r.pageInfo.hasNextPage then ($r.nodes|length)>0 and $r.pageInfo.endCursor!=null else true end) and
              all($r.nodes[]; (.fullDatabaseId|tostring|test("^[1-9][0-9]*\\z")) and
                (if $connection=="comments" then
                    (.body|type=="string") and (.url|type=="string" and length>0) and
                    (has("author") and (.author==null or (.author.__typename|type=="string"))) and
                    (if .author.__typename=="User" then (.author.databaseId|id) else true end)
                 else
                    ((.state=="PENDING" and .submittedAt==null) or
                     ((.state|IN("APPROVED","COMMENTED","DISMISSED","CHANGES_REQUESTED")) and
                      (.submittedAt|timestamp) and (.author.databaseId|id) and (.commit.oid|sha)))
                 end))))' "$work/page" > "$work/validated" || return 1
        cat "$work/validated" >> "$work/pages" || return 1
        next="$(jq -r ".$connection.pageInfo.endCursor // \"\"" "$work/validated")" || return 1
        if [ -n "$next" ]; then
            if grep -Fxq -- "$next" "$work/cursors"; then return 1; fi
            printf '%s\n' "$next" >> "$work/cursors" || return 1
        fi
        page_total="$(jq -r ".$connection.totalCount" "$work/validated")" || return 1
        [ -z "$total" ] || [ "$total" = "$page_total" ] || return 1
        total="$page_total"
        page_count="$(jq ".$connection.nodes|length" "$work/validated")" || return 1
        count=$((count + page_count))
        if jq -e ".$connection.pageInfo.hasNextPage" "$work/validated" >/dev/null; then
            [ "$count" -lt "$total" ] || return 1
            cursor="$next"
        else break; fi
    done
    jq -se --arg connection "$connection" '
        ([.[] | del(.[$connection].nodes,.[$connection].pageInfo)] | unique | length)==1 and
        (.[0][$connection].totalCount as $n | [.[][$connection].nodes[].fullDatabaseId|tostring] |
         length==$n and (unique|length)==$n)' "$work/pages" >/dev/null || return 1
}

# A separate observation after replay. Never turn a carried approval, arbitrary
# publisher or candidate-authored report into an independent semantic fit verdict.
# shellcheck disable=SC2154 # Bound subject and result supplied by check-review.sh.
github_review_scope() {
    local helper="$SCRIPT_DIR/review-owner-scope.sh"
    [ -f "$helper" ] && [ -f "$SCRIPT_DIR/review-report.sh" ] && [ -n "$REVIEW_ACCOUNT_FIELDS" ] || return 1
    owner_proof="$("$BASH" "$helper" "$BASH" "$root" "$work" \
        "$review_repo" "$review_number" "${base_canonical#refs/remotes/origin/}" \
        "$import_base" "$head" "$decision_parent" "$decision_task" "$id" \
        "$REVIEW_ACCOUNT_FIELDS" "$trusted_bindings" "$result" "$rigor" <<< "$approvals")" &&
        jq -e '.advisory == true and (.status | IN("covered","new-decision","reserved","unproven"))
            and (.reason | type=="string" and length>0)' <<< "$owner_proof" >/dev/null
}

github_review_owner_opt_in() { # private work directory; output a map of owner IDs to active markers
    local work="$1" comments="$1/owner-comments"
    mkdir "$comments" && github_review_fetch_pages "$comments" comments || return 1
    jq -nce --arg owners "$REVIEW_OWNERS" --slurpfile reviews "$work/pages" --slurpfile comments "$comments/pages" '
        def binding: {number,state,headRefOid,baseRefName,author};
        def timestamp: type=="string" and test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z\\z") and
            (. as $at | try (fromdateiso8601 | todateiso8601 == $at) catch false);
        # A reported edit also disqualifies a comment when both timestamps have the same second.
        def carry_comment:
            select(.createdAt==.updatedAt and (.createdAt|timestamp) and .lastEditedAt==null) |
            select(.body | split("\n") | any(sub(" *\\r? *\\z"; "") == "owner-approval: carry")) |
            {kind:"comment", id:(.fullDatabaseId|tostring), url, author:.author.databaseId, at:.createdAt, revoke:false};
        ($reviews[0]|binding) as $pr |
        ($owners|split(",")) as $own |
        def owner: .author.__typename=="User" and .author.databaseId!=$pr.author.databaseId and
            ((.author.databaseId|tostring) as $id | $own|index($id)!=null);
        if ($comments[0]|binding)!=$pr then error("PR binding changed") else
            [$reviews[].reviews.nodes[]] as $all_reviews |
            if any($all_reviews[]; (has("author")|not) or
                (.author!=null and (.author.__typename|type!="string")) or
                (.author.__typename=="User" and (.author.databaseId|type!="number"))) then
                error("Malformed review author")
            else
                [($comments[].comments.nodes[] | select(owner) | carry_comment),
                 ($all_reviews[] | select(owner and (.state|IN("CHANGES_REQUESTED","DISMISSED"))) |
                     {author:.author.databaseId, at:.submittedAt, revoke:true})] |
                # A revocation wins when GitHub reports the same second for both actions.
                group_by(.author) | map(max_by([.at, .revoke]) | select(.revoke|not) |
                    {key:(.author|tostring), value:del(.revoke)}) | from_entries
            end
        end'
}

github_review_publisher_patch() { # root merge-base reviewed-commit
    # Include full raw IDs too: Git's patch omits the index line on a mode-only edit.
    LC_ALL=C git -C "$1" -c core.quotepath=true diff --no-renames --full-index --binary --raw --no-abbrev \
        --no-ext-diff --no-textconv --no-color --no-relative --ignore-submodules=none --submodule=short "$2" "$3" --
}

github_review_publisher_diffs() { # root private-work head trusted-target (empty if untrusted) trusted-policy
    [ "$REVIEW_PUBLISHER_APPROVAL" = diff-carry ] || return 0
    local root="$1" work="$2" head="$3" target_oid="$4" policy_at="$5" candidates commit base detail
    local runtime_error="Cannot verify history; reinstall the GitHub adapter with Python 3.11+ or request fresh review."
    RC_ERROR="Cannot evaluate publisher approval carry"
    : > "$work/publisher-diffs" || return 1
    [ -n "$target_oid" ] || return 0
    # Match the replay's latest submission per account; prove each distinct tip only once.
    candidates="$(jq -sr --arg publishers "$REVIEW_PUBLISHERS" --arg owners "$REVIEW_OWNERS" --arg head "$head" '
        .[0].author.databaseId as $maker | ($publishers|split(",")) as $pub | ($owners|split(",")) as $own |
        [.[].reviews.nodes[] | select(.state!="PENDING" and .author.databaseId!=$maker) |
         select((.author.databaseId|tostring) as $id | ($pub|index($id)!=null) and ($own|index($id)==null))] |
        group_by(.author.databaseId) | map(sort_by(.submittedAt) | last | select(.state=="APPROVED") |
            .publisher_origin // empty | select(.!=$head)) | unique[]' "$work/pages")" || return 1
    [ -n "$candidates" ] || return 0
    local GIT_NO_REPLACE_OBJECTS=1 GIT_NO_LAZY_FETCH=1 GIT_ALLOW_PROTOCOL=""
    export GIT_NO_REPLACE_OBJECTS GIT_NO_LAZY_FETCH GIT_ALLOW_PROTOCOL
    spec_objects_local "$root" &&
        [ "$(git -C "$root" rev-parse --is-shallow-repository 2>/dev/null)" = false ] || return 0
    base="$(git -C "$root" merge-base --all "$target_oid" "$head" 2>/dev/null)" &&
        [[ "$base" =~ ^[0-9a-f]{40}$ ]] &&
        github_review_publisher_patch "$root" "$base" "$head" > "$work/head-patch" 2>/dev/null || return 0
    while IFS= read -r commit; do
        git -C "$root" merge-base --is-ancestor "$commit" "$head" 2>/dev/null || continue
        base="$(git -C "$root" merge-base --all "$target_oid" "$commit" 2>/dev/null)" || continue
        [[ "$base" =~ ^[0-9a-f]{40}$ ]] || continue
        github_review_publisher_patch "$root" "$base" "$commit" > "$work/given-patch" 2>/dev/null || continue
        cmp -s "$work/given-patch" "$work/head-patch" || continue
        # Only the trusted entry can establish a linear range or prove the merge.
        # Failure denies this carry, not the host evidence or an independent approval.
        if [ ! -s "$SCRIPT_DIR/review_merge.py" ] || ! command -v python3 >/dev/null; then
            warnings+=("Publisher diff-carry unavailable: $runtime_error")
            return 0
        fi
        if detail="$(python3 -IB -X utf8 "$SCRIPT_DIR/review_merge.py" carry "$root" "$policy_at" "$target_oid" "$commit" "$head" 2>&1)" &&
            [ "$detail" = "history-ok $commit $head" ]; then
            printf '%s\n' "$commit" >> "$work/publisher-diffs" || return 1
        else
            case "$detail" in ''|*[[:cntrl:]]*) detail="$runtime_error" ;; esac
            warnings+=("Publisher diff-carry from $commit refused: $detail")
        fi
    done <<< "$candidates"
}

github_review_decide() { # private-work head close-parent [file of verified owner approval commits]
    local work="$1" expected="$2" close_parent="$3" ancestors="${4:-/dev/null}"
    local per_pr=false decisions publisher_diffs=/dev/null
    [ "$#" -eq 3 ] || per_pr=true
    if [ "$REVIEW_PUBLISHER_APPROVAL" = diff-carry ]; then publisher_diffs="$work/publisher-diffs"; fi
    # Replay each account's submissions in time order (host order breaks timestamp ties).
    # GitHub marks the original review DISMISSED, so only still-live requests open blockers.
    decisions="$(jq -sc --arg publishers "$REVIEW_PUBLISHERS" --arg owners "$REVIEW_OWNERS" --arg head "$expected" \
        --argjson per_pr "$per_pr" --arg mode "$REVIEW_OWNER_APPROVAL" --argjson opt_in "${owner_opt_in:-"{}"}" \
        --arg close_parent "$close_parent" --rawfile ancestors "$ancestors" --rawfile publisher_diffs "$publisher_diffs" '
        ($ancestors|split("\n")|map({key:.,value:true})|from_entries) as $verified |
        ($publisher_diffs|split("\n")|map({key:.,value:true})|from_entries) as $diff_verified |
        .[0].author.databaseId as $maker | ($publishers|split(",")) as $pub | ($owners|split(",")) as $own |
        [.[].reviews.nodes[] | select(.state!="PENDING" and .author.databaseId!=$maker) |
         (.author.databaseId|tostring) as $id |
         .role = (if $own|index($id)!=null then "owner" elif $pub|index($id)!=null then "publisher" else empty end)] |
        group_by(.author.databaseId) | map(sort_by(.submittedAt) as $submissions | reduce $submissions[] as $r
           ({approval:null,blocking:[]};
            ($r | {reviewer:.author.databaseId,review:(.fullDatabaseId|tostring),role}) as $entry |
            if $per_pr and $r.role=="owner" and
                ($mode!="exact-head-opt-in" or
                    ($r.author.__typename=="User" and ($opt_in | has($r.author.databaseId|tostring)))) then
                if $r.state=="APPROVED" then
                    if $r.commit.oid==$head then .approval=$entry | .blocking=[] | .rejected=null
                    elif $verified[$r.commit.oid] then
                        .approval=($entry + {commit:$r.commit.oid}) | .blocking=[] | .rejected=null
                    else .approval=null | .rejected=$r.commit.oid end
                elif $r.state=="CHANGES_REQUESTED" then
                    .approval=null | .rejected=null | .blocking += [$entry + {commit:$r.commit.oid}]
                elif $r.state=="DISMISSED" then .approval=null | .rejected=null
                else . end
             elif $r.commit.oid==$head and $r.state=="APPROVED" then
                .approval=(if $r.role=="publisher" then $entry + {given_on:$head,kind:"exact-head"} else $entry end) |
                .blocking=[]
             elif $r.role=="publisher" and $r.state=="APPROVED" and $r==$submissions[-1] and
                 (($r.commit.oid==$close_parent and $r.at_tip==true) or
                     $diff_verified[$r.publisher_origin // "unknown"]) then
                 .approval=(if $r.commit.oid==$close_parent and $r.at_tip==true then
                     $entry + {given_on:$close_parent,kind:"close-parent"}
                     else $entry + {given_on:$r.publisher_origin,kind:"diff-carry"} end) | .blocking=[]
           else
               (if $r.commit.oid==$head then .approval=null else . end) |
               if $r.state=="CHANGES_REQUESTED" then .blocking += [$entry + {commit:$r.commit.oid}] else . end
           end))' "$work/pages")" || return 1
     approvals="$(jq -c '[.[].approval | select(.!=null and .commit==null) | del(.given_on,.kind)]' <<< "$decisions")" || return 1
    blocking="$(jq -c '[.[].blocking[]]' <<< "$decisions")" || return 1
    if [ "$REVIEW_PUBLISHER_APPROVAL" = diff-carry ]; then
        reviews_carried="$(jq -c --arg head "$expected" '
             [.[].approval | select(.kind=="diff-carry") | {review,reviewer,given_on,$head}]' <<< "$decisions")" || return 1
     fi
     if [ "${path_route:-absent}" = active ]; then
         jq -c '[.[].approval | select(.role=="publisher") | del(.role)]' <<< "$decisions" > "$work/path-replay" || return 1
     fi
    if $per_pr; then
        # Prefer exact-head evidence. Only select a carried approval if it is needed.
        carried_owner="$(jq -c '[.[].approval | select(.role=="owner")] |
            if any(.[]; .commit==null) then null else .[0] end' <<< "$decisions")" || return 1
        rejected_owner_commits="$(jq -c '[.[].rejected | select(.!=null and .!="unknown")] | unique' <<< "$decisions")" || return 1
    fi
    RC_ERROR=""
}

github_review_per_pr_owners() { # root private-work head close-parent
    local root="$1" work="$2" head="$3" close_parent="$4" candidates commit
    # Use only this PR's validated pages; prove ancestry once per distinct approval SHA.
    candidates="$(jq -sr --arg owners "$REVIEW_OWNERS" --arg head "$head" --arg mode "$REVIEW_OWNER_APPROVAL" \
        --argjson opt_in "${owner_opt_in:-"{}"}" '
        .[0].author.databaseId as $maker |
        (if $mode=="exact-head-opt-in" then $opt_in|keys else $owners|split(",") end) as $own |
        [.[].reviews.nodes[] | select(.state=="APPROVED" and .author.databaseId!=$maker) |
         select($mode!="exact-head-opt-in" or .author.__typename=="User") |
         select((.author.databaseId|tostring) as $id | $own|index($id)!=null) |
         .commit.oid | select(.!=$head and .!="unknown")] | unique[]' "$work/pages")" || return 1
    : > "$work/owner-ancestors" || return 1
    if [ -n "$candidates" ] && spec_objects_local "$root"; then
        while IFS= read -r commit; do
            if GIT_NO_REPLACE_OBJECTS=1 GIT_NO_LAZY_FETCH=1 git -C "$root" merge-base --is-ancestor "$commit" "$head" 2>/dev/null; then
                printf '%s\n' "$commit" >> "$work/owner-ancestors" || return 1
            fi
        done <<< "$candidates"
    fi
    github_review_decide "$work" "$head" "$close_parent" "$work/owner-ancestors"
}

github_review_owner_evidence() { # root head carried-owner JSON
    local root="$1" head="$2" owner="$3" commit range commits count
    commit="$(jq -r .commit <<< "$owner")" || return 1
    range="$commit..$head"
    commits="$(GIT_NO_REPLACE_OBJECTS=1 GIT_NO_LAZY_FETCH=1 git -C "$root" log --no-notes --no-show-signature \
        --no-decorate --no-color --format='%h %s' --max-count=20 "$range" --)" || return 1
    count="$(GIT_NO_REPLACE_OBJECTS=1 GIT_NO_LAZY_FETCH=1 git -C "$root" rev-list --count "$range" --)" || return 1
    jq -cn --argjson owner "$owner" --arg commits "$commits" --argjson count "$count" \
        --arg mode "$REVIEW_OWNER_APPROVAL" --argjson opt_in "${owner_opt_in:-"{}"}" '
        ($commits|split("\n")) as $listed |
        $owner | del(.role) + {$mode, commits_since:$listed, more:($count - ($listed|length))} |
        if $mode=="exact-head-opt-in" then . + {opt_in:$opt_in[(.reviewer|tostring)]} else . end'
}

# True when the map cannot be version 2: a single object whose top-level values are all arrays,
# with no nested object. The evaluator reads any such map as the original evidence map, which sets
# no gate obligation. This only routes; it does not validate. Validation is the evaluator's job.
github_review_legacy_map() { # file
    LC_ALL=C awk '
        { text = text $0 "\n" }
        END {
            n = length(text)
            for (i = 1; i <= n; i++) {
                c = substr(text, i, 1)
                if (quoted) {
                    if (escaped) escaped = 0; else if (c == "\\") escaped = 1; else if (c == "\"") quoted = 0
                    continue
                }
                if (c == " " || c == "\t" || c == "\r" || c == "\n") continue
                if (value) { if (c != "[") exit 1; value = 0 }
                if (!opened) { if (c != "{") exit 1; opened = 1; depth = 1; continue }
                if (depth == 0 || c == "{") exit 1
                if (c == "\"") quoted = 1
                else if (c == ":" && depth == 1) value = 1
                else if (c == "[") depth++
                else if (c == "]") depth--
                else if (c == "}") { if (depth != 1) exit 1; depth = 0 }
            }
            exit !(opened && depth == 0 && !quoted)
        }' "$1"
}

github_review_path_checks() { # root trusted-policy merge-base head private-work base-trusted authority
    local root="$1" at="$2" start="$3" head="$4" work="$5" repo="" entry oid problem detail
    local config=.prdkit/memory/review-checks.json
    path_checks=""
    [ -n "$at" ] || return 0
    RC_ERROR="Cannot read trusted $config at $at"
    local GIT_NO_REPLACE_OBJECTS=1 GIT_NO_LAZY_FETCH=1 GIT_ALLOW_PROTOCOL=""
    export GIT_NO_REPLACE_OBJECTS GIT_NO_LAZY_FETCH GIT_ALLOW_PROTOCOL
    entry="$(git -C "$root" --literal-pathspecs ls-tree --full-tree "$at" -- "$config" 2>/dev/null)" || return 1
    [ -n "$entry" ] || return 0
    path_checks='[]'
    case "$entry" in
        '100644 blob '*|'100755 blob '*) ;;
        *) RC_ERROR="$RC_ERROR: expected a regular JSON file"; return 1 ;;
    esac
    oid="${entry%%$'\t'*}"; oid="${oid##* }"
    git -C "$root" cat-file blob "$oid" > "$work/path-check-config" 2>/dev/null || return 1

    [ "$6" = true ] || start=""
    [ "$7" != host ] || repo="$review_repo"
    RC_ERROR="Cannot evaluate trusted $config: requires the installed review_checks.py and Python 3.11 or newer"
    if ! { [ -f "$SCRIPT_DIR/review_checks.py" ] && command -v python3 >/dev/null &&
        python3 -I -B -c 'import sys; sys.exit(sys.version_info < (3, 11))' 2>/dev/null; }; then
        # Without the evaluator the gate reads no evidence map, as before version 2 existed.
        github_review_legacy_map "$work/path-check-config" || return 1
        path_checks=""; return 0
    fi
    if ! python3 -I -B -X utf8 "$SCRIPT_DIR/review_checks.py" "$root" "$start" "$head" "$repo" "$work" \
        2> "$work/path-checks-error"; then
        detail="$(cat "$work/path-checks-error")"
        [ -z "$detail" ] || RC_ERROR="$detail"
        return 1
    fi
    path_checks=""
    [ -f "$work/path-checks.json" ] || return 0 # legacy evidence map
    RC_ERROR="Cannot read path check results for $head"
    IFS= read -r path_checks < "$work/path-checks.json" || return 1
    [ -f "$work/path-checks-text" ] && [ -f "$work/path-checks-problems" ] || return 1
    while IFS= read -r problem; do problems+=("$problem"); done < "$work/path-checks-problems"
}

# The review gate owns the structural range and verdict. These two steps update its
# existing policy, review evidence and ordered problems in the same private workspace.
host_review_prepare() {
    local root="$1" policy_at="$2" target_ref="$3" target_oid="$4" head="$5" pr_url="$6" work="$7"
    local online="$8"
    owner_approval=exact-head
    if $online; then authority=unavailable; fi
    if [ ! -f "$SCRIPT_DIR/review_checks.py" ] || [ ! -f "$SCRIPT_DIR/review_check_map.py" ]; then
        problems+=("Incomplete GitHub adapter: reinstall review_checks.py and review_check_map.py")
        return 0
    fi
    if [ "${path_route:-absent}" = active ] || github_review_policy "$root" "$policy_at"; then
        if [ "${path_route:-absent}" = unreadable ]; then
            problems+=("Cannot read trusted .prdkit/memory/config.md at $policy_at to check review-path-policy")
            return 0
        fi
        lenses="$REVIEW_LENSES"
        owner_approval="$REVIEW_OWNER_APPROVAL"
        publisher_approval="$REVIEW_PUBLISHER_APPROVAL"
        host_policy_known=true
        if $online; then
            if { if [ -n "${topology:-}" ] && [ "$path_route" = active ] && [ "${pr_head:-}" = "$head" ]; then
                    github_review_bind_pushes "$work" "$head"
                 else
                    github_review_fetch "$pr_url" "$work" "$head" "${target_ref#refs/remotes/origin/}"
                 fi; } &&
                github_review_publisher_diffs "$root" "$work" "$head" "$target_oid" "$policy_at"; then
                reviews_fetched=true
            else problems+=("$RC_ERROR"); fi
        fi
    else problems+=("$RC_ERROR")
    fi
}

first_owner_policy_path() { # newline-delimited failing paths; raw diff on stdin
    local meta file
    while IFS=$'\t' read -r meta file; do
        [ -n "$meta" ] || continue
        if [[ "$1" == *$'\n'"$file"$'\n'* ]]; then
            printf '%s\n' "$file"
            return
        fi
    done
}
owner_policy_tree_entry() { # revision and literal path -> raw entry, or empty for absence
    GIT_NO_REPLACE_OBJECTS=1 git -C "$root" --literal-pathspecs ls-tree --full-tree "$1" -- "$2"
}
owner_policy_change_since() { # approved head merge-base (empty: no base) -> set owner_policy_change or owner_policy_base
    local approved="$1" tip="$2" merge_base="$3" raw commits commit meta file head_entry base_entry
    local close_entry_path="$4" roots prefix governed
    local policy_diff=false failing=$'\n'
    local GIT_NO_LAZY_FETCH=1
    export GIT_NO_LAZY_FETCH
    roots="$(python3 -IB -X utf8 "$SCRIPT_DIR/review_merge.py" governance "$root" "$policy_at" 2>/dev/null |
        jq -er --arg at "$policy_at" 'select(.policy_at==$at and (.trust_paths|length)>0) |
            (.trust_paths + .policy_paths)[]')" || {
        owner_policy_problem="Cannot determine trusted governance paths: check Python 3.11+, review_merge.py, .prdkit/memory/review-merge.json and config.md or obtain a fresh owner approval on the exact head $tip"
        return 1
    }
    raw="$(review_raw_diff diff "$approved" "$tip" --)" || return 1
    while IFS=$'\t' read -r meta file; do
        [ -n "$meta" ] || continue
        # The change's own log entry is bookkeeping the gate validates at the head, not policy.
        [ "$file" != "$close_entry_path" ] || continue
        governed=false
        if [[ "$file" == \"* ]]; then governed=true; fi
        while IFS= read -r prefix; do
            if [[ "$file" == "$prefix" || "$file" == "$prefix/"* || "$prefix" == "$file/"* ]]; then
                governed=true; break
            fi
        done <<< "$roots"
        if $governed; then
            policy_diff=true
            # Git-quoted paths are never exempt. For everything else, a failed read is
            # not absence; successful reads include the mode and object ID.
            if [[ "$file" == \"* ]] || [ -z "$merge_base" ] ||
                ! head_entry="$(owner_policy_tree_entry "$tip" "$file")" ||
                ! base_entry="$(owner_policy_tree_entry "$merge_base" "$file")" ||
                [ "$head_entry" != "$base_entry" ]; then
                failing+="$file"$'\n'
            fi
        fi
    done <<< "$raw"
    if ! $policy_diff; then
        # Even without a policy difference, the merge base tree must be available.
        GIT_NO_REPLACE_OBJECTS=1 git -C "$root" ls-tree "$merge_base" >/dev/null || return 1
        return 0
    elif [ "$failing" = $'\n' ]; then
        owner_policy_base="$merge_base"
        return 0
    fi

    # Only failing net paths count. Walk ancestors first for the diagnostic, including
    # merges (diff against each parent) and roots of merged unrelated history.
    commits="$(GIT_NO_REPLACE_OBJECTS=1 git -C "$root" rev-list --date-order --reverse "$approved..$tip" --)" || return 1
    while IFS= read -r commit; do
        [ -n "$commit" ] || continue
        raw="$(review_raw_diff diff-tree -r -m --root --no-commit-id "$commit" --)" || return 1
        file="$(first_owner_policy_path "$failing" <<< "$raw")"
        if [ -n "$file" ]; then
            owner_policy_change="$(jq -cn --arg commit "$commit" --arg path "$file" '{$commit,$path}')"
            return
        fi
    done <<< "$commits"
    return 1
}

host_review_finish() {
    local root="$1" policy_at="$2" start="$4" head="$5" tier="$6" close_parent="$7" work="$8"
    local close_entry_path="$9" carried_owner=null owner_policy_problem="" owner_policy_base=""
    local owner_opt_in='{}' owner_opt_in_unavailable=false
    local approved changed_at owner_required base_trusted=false
    [ -z "$3" ] || base_trusted=true
    # Apply the minimum to the effective tier, after trusted floor and path validation.
    if [ "${path_route:-absent}" != active ] && [ -n "$lenses" ] && [ "$tier" = T3 ] && [[ ",$lenses," != *,design=* ]]; then
        host_policy_known=false
        problems+=("T3 requires a review-lenses mapping for design")
    fi
    if $reviews_fetched; then
        [ "${#problems[@]}" -eq 0 ] || close_parent=""
        if [ "$tier" = T3 ] && [ "$owner_approval" = exact-head-opt-in ]; then
            if ! owner_opt_in="$(github_review_owner_opt_in "$work" 2>/dev/null)"; then
                owner_opt_in='{}'; owner_opt_in_unavailable=true
            fi
        fi
        if [ "$tier" = T3 ] && { [ "$owner_approval" = per-pr ] || [ "$owner_opt_in" != '{}' ]; }; then
            if github_review_per_pr_owners "$root" "$work" "$head" "$close_parent"; then
                authority=host; head_is_pr_head=true
                if [ "$carried_owner" != null ]; then
                    approved="$(jq -r .commit <<< "$carried_owner")"
                    if ! $base_trusted || [ -z "$start" ]; then
                        owner_policy_problem="Cannot establish a single trusted merge base for the carried T3 owner approval on $approved: obtain a fresh owner approval on the exact head $head"
                        # Without a base every net policy path fails; name the oldest one when readable.
                        if owner_policy_change_since "$approved" "$head" "" "$close_entry_path" 2>/dev/null && [ -n "$owner_policy_change" ]; then
                            changed_at="$(jq -r '"\(.commit) (\(.path))"' <<< "$owner_policy_change")"
                            owner_policy_problem="Cannot establish a single trusted merge base for the carried T3 owner approval on $approved, and $changed_at touches the policy surface: obtain a fresh owner approval on the exact head $head"
                        fi
                    elif ! owner_policy_change_since "$approved" "$head" "$start" "$close_entry_path"; then
                        if [ -z "$owner_policy_problem" ]; then
                            owner_policy_problem="Cannot read the policy diff for the carried T3 owner approval on $approved: fetch the complete local history and trees or obtain a fresh owner approval on the exact head $head"
                        fi
                    elif [ -n "$owner_policy_change" ]; then
                        changed_at="$(jq -r '"\(.commit) (\(.path))"' <<< "$owner_policy_change")"
                        owner_policy_problem="T3 owner approval on $approved does not carry over: $changed_at touches the policy surface; obtain a fresh owner approval on the exact head $head"
                    elif owner_evidence="$(github_review_owner_evidence "$root" "$head" "$carried_owner")" &&
                        { [ -z "$owner_policy_base" ] ||
                            owner_evidence="$(jq -c --arg base "$owner_policy_base" '. + {$base}' <<< "$owner_evidence")"; }; then
                        # Keep the reviews entry shape used by the trusted launcher.
                        approvals="$(jq -c --argjson owner "$carried_owner" '. + [$owner | del(.commit)] | sort_by(.reviewer)' <<< "$approvals")"
                    else
                        problems+=("Cannot list the commits since the per-PR owner approval: fetch the complete local history")
                    fi
                fi
            else problems+=("Cannot evaluate per-PR owner reviews"); fi
        elif github_review_decide "$work" "$head" "$close_parent"; then
            authority=host; head_is_pr_head=true
        else problems+=("$RC_ERROR")
        fi
    fi
    if [ "$authority" = host ]; then
        if [ -n "$lenses" ]; then
            areas="$(jq -c --arg lenses "$lenses" '
                [.[] | select(.role=="publisher")] as $pub |
                $lenses | split(",") | map(split("=") |
                    .[0] as $area | (.[1]|split("|")) as $ids |
                    (first($pub[] | select((.reviewer|tostring) as $r | $ids|index($r)!=null)) // {}) |
                    {area:$area, reviewer, review})' <<< "$approvals")"
        fi
        if [ "$blocking" != '[]' ]; then
            problems+=("Outstanding CHANGES_REQUESTED: $(jq -r 'map("\(.role) \(.reviewer) (review \(.review) on \(.commit))") | join(", ")' <<< "$blocking")")
        fi
        case "$tier" in T1|T2|T3)
            if [ -n "$lenses" ]; then
                case "$tier" in
                    T1|T2) jq -e 'any(.[]; .review!=null)' <<< "$areas" >/dev/null ||
                        problems+=("$tier requires an independent approval for at least one mapped area") ;;
                    T3) if [ "${path_route:-absent}" != active ] && [[ ",$lenses," == *,design=* ]]; then
                            jq -e 'any(.[]; .area=="design" and .review!=null)' <<< "$areas" >/dev/null ||
                                problems+=("T3 requires an independent approval for the design area")
                        fi ;;
                esac
            else jq -e 'any(.[]; .role=="publisher")' <<< "$approvals" >/dev/null ||
                problems+=("$tier requires an independent review-publishers APPROVED review on the exact PR head $head")
            fi
            if [ "$tier" = T3 ]; then
                if [ -n "$owner_policy_problem" ]; then
                    problems+=("$owner_policy_problem")
                elif ! jq -e 'any(.[]; .role=="owner")' <<< "$approvals" >/dev/null; then
                    if [ "$owner_approval" = per-pr ]; then
                        problems+=("T3 also requires a review-owner APPROVED review under per-PR policy (on $head or an ancestor)")
                    else
                        owner_required="T3 also requires a review-owner APPROVED review on the exact PR head $head"
                        if $owner_opt_in_unavailable; then
                            problems+=("$owner_required; the owner approval opt-in could not be read")
                        else
                            problems+=("$owner_required")
                            if [ "$owner_approval" = exact-head-opt-in ] && [ "$owner_opt_in" = '{}' ]; then
                                problems+=("This repository allows owner-approval: carry in a review-owner's unedited PR conversation comment")
                            fi
                        fi
                    fi
                fi
            fi ;;
        esac
    fi
    github_review_path_checks "$root" "$policy_at" "$start" "$head" "$work" "$base_trusted" "$authority" ||
        problems+=("$RC_ERROR")
}
