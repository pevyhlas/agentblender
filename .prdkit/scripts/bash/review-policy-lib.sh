#!/usr/bin/env bash
# Project policy and reviewer eligibility. Source spec-lib.sh first. No network/dependencies.
# Only the constitution can declare documents. Parse visible Markdown, never
# resolve links, expand globs or treat policy prose as additional configuration.
binding_rows() { # constitution snapshot -> path SHA-256, in declaration order
    LC_ALL=C awk -v root_file="$2" "$SPEC_SKIP_AWK"'
        function invalid() { bad=1; exit 1 }
        { raw=$0; if (spec_skip($0)) next }
        /^ ? ? ?##?[ \t]+/ {
            active=0
            if (tolower($0) ~ /^ ? ? ?##[ \t]+binding[ \t]+policies[ \t#]*$/) {
                if (seen++ || raw != "## Binding policies") invalid()
                active=1
            }
            next
        }
        active && /[^ \t]/ {
            if (raw != $0 || !/^- [^ ]+ sha256:[0-9a-f]+$/ || length($3)!=71) invalid()
            path=$2; name=tolower(path)
            if (used[name]++ || ++count>16 || path !~ /[.]md$/ || name==tolower(root_file)) invalid()
            sub(/^[.]prdkit\/memory\/policies\//, "", path)
            n=split(path, parts, "/")
            for (i=1;i<=n;i++) if (parts[i] !~ /^[A-Za-z0-9_][A-Za-z0-9_.-]*$/) invalid()
            print $2, substr($3,8)
        }
        END { if (bad || (seen && !count)) exit 1 }
    ' "$1"
}

binding_snapshot() { # root revision-or-empty path output
    local dir="$1" rest="$3" blob
    if [ -n "$2" ]; then
        blob="$(_spec_regular_blob_at "$1" "$2" "$3")" && [ -n "$blob" ] &&
            _spec_history_git "$1" cat-file blob "$blob" > "$4" || return 1
    else
        while [[ "$rest" == */* ]]; do
            dir="$dir/${rest%%/*}"; rest="${rest#*/}"
            [ ! -L "$dir" ] && [ -d "$dir" ] || return 1
        done
        [ ! -L "$dir/$rest" ] && [ -f "$dir/$rest" ] &&
            cat "$dir/$rest" > "$4" && cmp -s "$dir/$rest" "$4" || return 1
    fi
}

binding_documents() ( # root revision-or-empty constitution [--legacy-link] -> verified path SHA-256 rows
    local tmp rows path pin digest mode resolved="$3"
    tmp="$(mktemp -d)" || return 1
    trap 'rm -rf "$tmp"' EXIT
    if ! binding_snapshot "$1" "$2" "$3" "$tmp/root" 2>"$tmp/error"; then
        # Adoption and doctor historically allow an inline constitution linked
        # inside the project. Resolve in the selected snapshot, never via HEAD's
        # working copy. A linked file cannot stand in for the reviewed pin list.
        # Legacy targets need not use the declaration path alphabet. Use the
        # installer's literal, NUL-delimited lookup even when Git quotes names.
        if [ "${4:-}" != --legacy-link ] || ! resolved="$(install_resolve_path "$1" "$2" "$3" "$tmp")" ||
            [ "$resolved" = "$3" ] || ! mode="$(install_candidate_mode "$1" "$2" "$resolved")" ||
            ! [[ "$mode" =~ ^100(644|755)$ ]] ||
            ! install_candidate_read "$1" "$2" "$resolved" "$tmp/root"; then
            echo "Cannot read binding policy root: $3" >&2; return 1
        fi
    fi
    # Legacy constitutions need no new text format, pin or hash utility.
    LC_ALL=C grep -ai 'binding[[:blank:]][[:blank:]]*policies' "$tmp/root" >/dev/null ||
        { [ "$?" -eq 1 ] && return 0; return 1; }
    if ! verify_lf_file "$tmp/root" || ! rows="$(verify_lines binding_rows "$tmp/root" "$3")"; then
        echo "Invalid ## Binding policies in $3: expected unique - path.md sha256:<64 lowercase hex> rows" >&2
        return 1
    fi
    [ -n "$rows" ] || return 0
    if [ "$resolved" != "$3" ]; then
        echo "Declare binding policies in a regular constitution: $3" >&2; return 1
    fi
    while read -r path pin; do
        if ! binding_snapshot "$1" "$2" "$path" "$tmp/document" || ! verify_lf_file "$tmp/document"; then
            echo "Missing or invalid binding policy: $path (expected regular LF-terminated text)" >&2; return 1
        fi
        if command -v sha256sum >/dev/null 2>&1; then
            digest="$(sha256sum < "$tmp/document")" || return 1
        else
            digest="$(shasum -a 256 < "$tmp/document")" || return 1
        fi
        if [ "${digest%% *}" != "$pin" ]; then
            echo "Binding policy hash drift: $path (review the change and its pin in $3)" >&2; return 1
        fi
    done <<< "$rows"
    printf '%s\n' "$rows"
)

# shellcheck disable=SC2154 # root is supplied by the gate.
read_rigor() { # rev -> light|full|unknown; caller supplies root
    { git -C "$root" show "$1:.prdkit/memory/constitution.md" 2>/dev/null || true; } | read_rigor_text
}

read_rigor_text() { # validated constitution bytes on stdin; the same strict grammar
    tr -d '\r' | awk '
        { line = $0 }
        sub(/^[-*[:space:]]*[Rr]igor\**:\**[[:space:]]*/, "", line) { n++; value = tolower(line) }
        END {
            if (n == 1 && value ~ /^(light|full)([[:space:]]|$)/) { sub(/[[:space:]].*/, "", value); print value }
            else print "unknown"
        }'
}

review_registry() { # agents.md on stdin -> identity, role, policy line
    awk "$SPEC_SKIP_AWK"'
        function trim(s) { gsub(/^[[:space:]`]+|[[:space:]`]+$/, "", s); return tolower(s) }
        { if (spec_skip($0)) next }
        /^## / { section = $0; identity = role = 0; next }
        /^\|/ {
            n = split($0, c, "|")
            if (section == "## Review registry" && trim(c[2]) == "identity" && trim(c[3]) == "role") {
                identity = 2; role = 3; next
            }
            if (!identity || c[2] ~ /^[[:space:]:-]+$/) next
            id = trim(c[identity]); kind = trim(c[role])
            if (id !~ /^[a-z0-9][a-z0-9_.-]*$/) next
            if (kind != "reviewer" && kind != "maker") kind = "invalid"
            print id "\037" kind "\037" NR
            next
        }
        /^[[:space:]]*$/ { next }
        { identity = role = 0 }
    '
}

review_eligibility() { # registry identity -> reviewer|maker|ambiguous|unregistered
    printf '%s\n' "$1" | awk -F '\037' -v id="$2" '
        # Registry identities are literal strings, including decimal-looking names.
        ("x" $1) == ("x" id) { n++; if ($2 == "maker") maker = 1; if ($2 != "reviewer") invalid = 1 }
        END {
            if (maker) print "maker"
            else if (n > 1 || invalid) print "ambiguous"
            else if (n == 1) print "reviewer"
            else print "unregistered"
        }'
}

review_policy_fields() { # mode [issuer results file]; section on stdin
    LC_ALL=C awk -v mode="$1" -v issuers="${2:-}" "$SPEC_REVIEW_SPACES_AWK$SPEC_REVIEW_KEY_LABEL_AWK"'
        function normalized(s) {
            gsub(/`/, "", s)
            gsub(/\305\277/, "s", s)
            return tolower(spaces(s))
        }
        function fail(reason, key) {
            print reason ((key in line) ? " (config.md line " line[key] ")" : "")
            exit 1
        }
        # Older mawk can reject three or more entries with a repeated group.
        function valid_accounts(value, owners_only,   ids,n,i) {
            n=split(value, ids, ",")
            for (i=1;i<=n;i++) {
                sub(/^[[:space:]]+/, "", ids[i]); sub(/[[:space:]]+$/, "", ids[i])
                if (owners_only ? ids[i]!~/^user:[1-9][0-9]*$/ : ids[i]!~/^(bot|user):[1-9][0-9]*$/)
                    return 0
            }
            return n>0
        }
        function issuer(key, valid, placeholder, optional,   state) {
            if (count[key]+mistyped[key]>1) state="duplicate"
            else if (mistyped[key]) state="invalid"
            else if (!count[key]) { if (!optional) state="missing" }
            else if (placeholder!="!" && values[key]==placeholder) state="placeholder"
            else if (!valid) state="invalid"
            if (state!="") print key "\t" state >> issuers
            return state==""
        }
        {
            if (mode!="legacy") {
                identified=key_label($0)
                if (identified ~ /^review-path-policy[ *_]*([:=]|$)/) next
                if (match(identified,/^review-(host|owner|publishers|lenses)/) &&
                    substr(identified,RLENGTH+1) ~ /^[ *_]*([:=]|$)/) {
                    key=substr(identified,1,RLENGTH)
                    if (index($0,"- " key ":")!=1) mistyped[key]++
                }
            }
            ntext=normalized($0)
            if (match(ntext,/review-(lenses|publishers)/) && substr(ntext,RSTART+RLENGTH) ~ /[:=]/) {
                key=substr(ntext,RSTART,RLENGTH)
                if (index($0,"- " key ":")!=1) {
                    message="Invalid " key " key at config.md line " NR ": expected - " key ": <value>"
                    if (mode=="legacy") malformed=message
                    else if (key=="review-lenses") malformed_lenses=message
                }
            }
            # Only the approval key label assigns its mode; suffixed keys or values of other
            # keys stay unrelated.
            label=ntext; sub(/^[-*+_ ]*/, "", label)
            if (match(label,/^(owner|publisher)-approval/) && substr(label,RLENGTH+1) ~ /^[*_ ]*[:=]/) {
                key=substr(label,1,RLENGTH)
                if (index($0,"- " key ":")!=1 && mode!="local")
                    malformed="Invalid " key " key at config.md line " NR ": expected - " key ": <value>"
            }
        }
        /^- (review-(host|publishers|owner|publisher-isolation|lenses)|(owner|publisher)-approval):/ {
            key=$0; sub(/:.*/, "", key); sub(/^- /,"",key)
            sub(/^[^:]*:[[:space:]]*/,""); sub(/[[:space:]]+$/,"")
            values[key]=$0; count[key]++; line[key]=NR
        }
        END {
            pub=values["review-publishers"]; lenses=values["review-lenses"]
            if (mode=="legacy") {
                if (malformed) fail(malformed)
                if (count["review-host"]!=1 || values["review-host"]!="github" ||
                    count["review-owner"]!=1 || !valid_accounts(values["review-owner"], 1)) {
                    if (count["review-lenses"]) fail("Trusted policy requires review-host: github and numeric review-owner")
                    fail("Trusted policy requires review-host: github, numeric review-publishers and numeric review-owner")
                }
                if (count["review-publishers"] || !count["review-lenses"]) {
                    if (count["review-publishers"]!=1 || !valid_accounts(pub, 0))
                        fail("Trusted policy requires review-host: github, numeric review-publishers and numeric review-owner", "review-publishers")
                }
            } else if (mode=="path") {
                issuer("review-host", values["review-host"]=="github", "!", 0)
                issuer("review-owner", valid_accounts(values["review-owner"], 1), "user:<numeric owner id>", 0)
                pub_ok=issuer("review-publishers", valid_accounts(pub, 0), "bot:<numeric account id>",
                    count["review-lenses"]+mistyped["review-lenses"])
            }
            if (malformed_lenses) fail(malformed_lenses)
            if (mistyped["review-lenses"]) fail("Invalid review-lenses key: expected - review-lenses: <value>")
            if (count["review-lenses"]) {
                if (count["review-lenses"]!=1 || !length(lenses)) fail("Expected one nonempty review-lenses mapping", "review-lenses")
                gsub(/[[:space:]]*,[[:space:]]*/, ",", lenses)
                n=split(lenses, entries, ",")
                for (i=1;i<=n;i++) {
                    if (entries[i]!~/^[a-z0-9][a-z0-9_.-]*=(bot|user):[1-9][0-9]*(\|(bot|user):[1-9][0-9]*)*$/)
                        fail("Invalid review-lenses entry: " entries[i], "review-lenses")
                    split(entries[i], pair, "=")
                    if (area[pair[1]]++) fail("Duplicate review-lenses area: " pair[1], "review-lenses")
                    m=split(pair[2], ids, "[|]")
                    for (j=1;j<=m;j++) {
                        id=ids[j]; num=id; sub(/^[^:]+:/,"",num)
                        if ((num in typed) && typed[num]!=id) fail("Conflicting review-lenses account types: " id, "review-lenses")
                        typed[num]=id
                        if (!(id in mapped)) union=union (length(union)?",":"") id
                        mapped[id]=1
                    }
                }
                if (count["review-publishers"] && (mode=="legacy" || pub_ok)) {
                    gsub(/[[:space:]]/, "", pub); n=split(pub, ids, ",")
                    for (i=1;i<=n;i++) {
                        if (!(ids[i] in mapped)) differs=1
                        listed[ids[i]]=1
                    }
                    for (id in mapped) if (!(id in listed)) differs=1
                    if (differs) {
                        if (mode=="legacy") fail("review-publishers differs from the review-lenses union", "review-publishers")
                        print "review-publishers\tinvalid" >> issuers
                    }
                }
                pub=union
            }
            if (mode!="local") {
                if (malformed) fail(malformed)
                if (count["review-publisher-isolation"]) fail("review-publisher-isolation is unsupported by the native review gate", "review-publisher-isolation")
                owner=values["owner-approval"]
                if (count["owner-approval"] && (count["owner-approval"]!=1 ||
                    (owner!="exact-head" && owner!="exact-head-opt-in" && owner!="per-pr")))
                    fail("Expected one owner-approval value: exact-head, exact-head-opt-in or per-pr", "owner-approval")
                publisher=values["publisher-approval"]
                if (count["publisher-approval"] && (count["publisher-approval"]!=1 ||
                    (publisher!="exact-head" && publisher!="diff-carry")))
                    fail("Expected one publisher-approval value: exact-head or diff-carry", "publisher-approval")
            }
            print pub ";" values["review-owner"] ";" lenses ";" (owner ? owner : "exact-head") ";" publisher
        }'
}

# shellcheck disable=SC2034 # Policy outputs consumed by the review gate and adapter.
review_read_fields() { # legacy|local|path root policy ref workspace; section on stdin
    local mode="$1" root="$2" at="$3" work="${4:-}" fields registry blob area entry
    RC_ERROR=""
    fields="$(review_policy_fields "$mode" "$work/path-issuers")" ||
        { RC_ERROR="${fields:-Cannot parse trusted review policy}"; return 1; }
    REVIEW_ACCOUNT_FIELDS="$(printf '%s' "$fields" | tr -d ' \t\r')" || return 1
    fields="$(printf '%s' "$REVIEW_ACCOUNT_FIELDS" | sed 's/bot://g;s/user://g')" || return 1
    IFS=';' read -r REVIEW_PUBLISHERS REVIEW_OWNERS REVIEW_LENSES REVIEW_OWNER_APPROVAL REVIEW_PUBLISHER_APPROVAL <<< "$fields"
    if [ -n "$REVIEW_LENSES" ]; then
        RC_ERROR="Cannot read trusted review-lenses registry in agents.md"
        if [ "$mode" = legacy ]; then
            registry="$(git -C "$root" show "$at:.prdkit/memory/agents.md" | review_text_stream | review_registry)" || return 1
        else
            blob="$(_spec_regular_blob_at "$root" "$at" .prdkit/memory/agents.md 2>/dev/null)" &&
                [ -n "$blob" ] &&
                _spec_history_git "$root" cat-file blob "$blob" > "$work/path-registry" 2>/dev/null &&
                verify_lf_file "$work/path-registry" allow-empty &&
                registry="$(review_registry < "$work/path-registry")" || return 2
        fi
        while IFS= read -r entry; do
            area="${entry%%=*}"
            RC_ERROR="review-lenses area '$area' must name one eligible reviewer in trusted agents.md"
            [ "$(review_eligibility "$registry" "$area")" = reviewer ] || return 1
        done <<< "${REVIEW_LENSES//,/$'\n'}"
    fi
    RC_ERROR=""
}

review_path_config() ( # root policy commit work; write section, attempted line numbers and any error
    local root="$1" at="$2" work="$3" blob
    export GIT_ALLOW_PROTOCOL=""
    : > "$work/path-config" && : > "$work/path-lines" && : > "$work/layer-lines" &&
        : > "$work/path-section-error" || return 1
    if kit_source_mode "$root"; then
        blob="$(dev_policy_blob "$at")" || return 1
    else
        blob="$(_spec_regular_blob_at "$root" "$at" .prdkit/memory/config.md 2>/dev/null)" || return 1
    fi
    if [ -n "$blob" ]; then
        _spec_history_git "$root" cat-file blob "$blob" > "$work/path-config" 2>/dev/null || return 1
    fi
    # Route even a malformed attempted key; only a verified raw blob can activate policy.
    LC_ALL=C tr -d '\000' < "$work/path-config" > "$work/path-scan" || return 1
    spec_review_config_section "$work/path-section-error" "$work/path-lines" "$work/layer-lines" \
        < "$work/path-scan" > "$work/path-section" || [ -s "$work/path-section-error" ]
)

review_path_class() { # literal path -> one built-in layer or policy class
    case "$1" in
        specs/product.md|specs/product|specs/product/*) printf 'L0\n' ;;
        specs/architecture.md|specs/architecture|specs/architecture/*|specs/design.md|specs/decisions|specs/decisions/*)
            printf 'L1\n' ;;
        specs/parts|specs/parts/*) printf 'L2\n' ;;
        specs/SPEC.md) printf 'mixed\n' ;;
        .prdkit|.prdkit/*|.product-kit|.product-kit/*|.github/workflows|.github/workflows/*)
            printf 'policy\n' ;;
        *) printf 'other\n' ;;
    esac
}

review_classify_paths() { # input: checked NUL-separated paths
    local file=""
    while IFS= read -r -d '' file; do
        [ -n "$file" ] && review_path_class "$file" || return 1
    done
    [ -z "$file" ]
}

record_tiers() { # stdin -> one line per **Tier** field; '?' for malformed, with any conflicting tier
    # Git blobs can contain invalid UTF-8. Match the tier syntax as bytes so
    # macOS awk does not abort and echo an invalid byte in its diagnostic.
    LC_ALL=C awk -v mode="${1:-}" "$SPEC_CHANGE_TAG_AWK"'
        BEGIN {
            token = "(`T[0-3]`|T[0-3])"
            separator = "([[:space:]:;(),.-]|—|–|·)"
        }
        function parse_tier(value,    tier, tail, other) {
            sub(/^[[:space:]]+/, "", value)
            if (!match(value, "^" token)) return "?"
            tier = substr(value, 1, RLENGTH); tail = substr(value, RLENGTH + 1)
            if (tail != "" && !sub("^" separator "+", "", tail)) return "?"
            gsub(/`/, "", tier)
            while (match(tail, /T[0-3]/)) {
                other = substr(tail, RSTART, RLENGTH)
                if (other != tier) return "? " other
                tail = substr(tail, RSTART + RLENGTH)
            }
            return tier
        }
        { s = change_without_tags($0); sub(/\r$/, "", s)
          while ((i = index(s, "**Tier**:")) > 0) {
              # The value ends where a "·" introduces another field; a "·" reason stays in it.
              s = substr(s, i + 9); v = s
              if (match(v, /·[[:space:]]*\*\*[^*]+\*\*:/)) v = substr(v, 1, RSTART - 1)
              if (mode != "--floor") print parse_tier(v)
              else {
                  # History keeps every tier it names, so no grammar can lower a later floor.
                  while (match(v, /T[0-3]/)) { print substr(v, RSTART, 2); v = substr(v, RSTART + 2) }
              }
          }
        }'
}

review_topology_runtime() { # installed helper directory
    [ -f "$1/spec_topology.py" ] && [ -f "$1/multi_repo_github.py" ] &&
        command -v python3 >/dev/null &&
        python3 -I -B -X utf8 -c 'import sys; sys.exit(sys.version_info < (3, 11))' 2>/dev/null
}

review_is_record_path() {
    case "$1" in
        specs/changes/*/*) return 1 ;;
        specs/changes/*.md) return 0 ;;
        *) return 1 ;;
    esac
}

# Keep the net diff and every branch-side commit. With a single merge base,
# boundary parents are exactly the parents also reachable from the target.
# Compare syncs to those parents only. For candidate-only merges, enumerate
# the differences from each parent so an edit matching one parent is visible.
review_record_diff() { # root start head work -> NUL-delimited raw diffs with revision markers
    local root="$1" start="$2" head="$3" work="$4"
    git -C "$root" rev-list --boundary --parents "$start..$head" > "$work/record-commits" &&
        verify_lf_file "$work/record-commits" allow-empty || return 1
    awk '
        FNR == NR { if ($1 ~ /^-/) boundary[substr($1, 2)] = 1; next }
        $1 !~ /^-/ {
            parents = ""
            if (NF > 2)
                for (i = 2; i <= NF; i++)
                    if ($i in boundary) parents = parents " " $i
            if (parents != "") print "all", $1 parents
            else if (NF <= 2) print "all", $0
            else {
                parents = substr($0, length($1) + 2)
                for (i = 2; i <= NF; i++) print "merge", $1, $i, parents
            }
        }
    ' "$work/record-commits" "$work/record-commits" > "$work/record-parent-diffs" || return 1
    awk '$1 == "merge" { print $2, $3; next } { sub(/^[^ ]+ /, ""); print }' "$work/record-parent-diffs" |
        git -C "$root" diff-tree --stdin --root --always --raw --no-abbrev --no-renames \
            --ignore-submodules=none -c -r -z -- specs/changes/ &&
        printf 'net\0' &&
        git -C "$root" diff-tree --no-commit-id --raw --no-abbrev --no-renames --ignore-submodules=none \
            -r -z "$start" "$head" -- specs/changes/
}

review_record_tree_entry() { # root revision path -> mode/type/object, empty when absent
    local root="$1" rev="$2" row meta
    row="$(git -C "$root" ls-tree --full-tree "$rev" -- ":(literal)$3")" || return 1
    [ -n "$row" ] || return 0
    meta="${row%%$'\t'*}"
    [[ "$row" = *$'\t'* && "$row" != *$'\n'* &&
        "$meta" =~ ^[0-7]{6}\ (blob|tree|commit)\ ([0-9a-f]+)$ &&
        "${#BASH_REMATCH[2]}" -eq "${#rev}" ]] || return 1
    # Gitlinks refer to commits in other repositories.
    case "${BASH_REMATCH[1]}" in
        blob|tree) git -C "$root" cat-file "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}" >/dev/null || return 1 ;;
    esac
    printf '%s\n' "$meta"
}

# Return 0 for an edit or conflict, 1 for unreadable history, 2 for an automatic result.
review_record_merge_edit() { # root path base result parents...
    local root="$1" path="$2" base result parent version automatic conflict=false
    base="$(review_record_tree_entry "$root" "$3" "$path")" &&
        result="$(review_record_tree_entry "$root" "$4" "$path")" || return 1
    shift 4
    automatic="$base"
    for parent; do
        version="$(review_record_tree_entry "$root" "$parent" "$path")" || return 1
        if [ "$version" = "$base" ]; then continue; fi
        if [ "$automatic" = "$base" ]; then automatic="$version"
        elif [ "$version" != "$automatic" ]; then conflict=true; fi
    done
    if $conflict || [ "$result" != "$automatic" ]; then return 0; fi
    return 2
}

# Review text in State is not an authority in the current record format.
review_record_format() { # record file -> 0 current, 1 unreadable, 2 unsupported review field
    verify_lf_file "$1" || return 1
    local found
    found="$(LC_ALL=C awk "$SPEC_SKIP_AWK"'
        { gsub(/[\035-\037]/, " "); if (spec_skip($0)) next }
        /^ ? ? ?##([[:space:]]|$)/ { state = ($0 ~ /^ ? ? ?##[[:space:]]+State([[:space:]]*|[[:space:]]+#+[[:space:]]*)$/) }
        state && /(^[[:space:]]*|·[[:space:]]*)\*\*Review\*\*:/ { print NR; exit }
    ' "$1")" || return 1
    [ -z "$found" ] || return 2
}

# Check the inherited carrier and all sides of records in the branch-side and
# net diffs. Deleting, moving or merging away a branch edit cannot hide it.
# Save touched paths, branch-side tiers and ancillary deletions for the caller.
# Return 0 for clean history, 1 for unreadable history, or 2 with the first format diagnostic.
review_record_history() ( # root id base head work
    local root="$1" id="$2" base="$3" head="$4" work="$5" start entry meta blob expected checked=0
    local parents statuses modes blobs revisions revision shown net=false scope tiers tier problem="" format i
    local merge="" merge_base merge_parents
    # Object-read settings are intentionally local to this scan.
    # shellcheck disable=SC2030
    export GIT_NO_REPLACE_OBJECTS=1 GIT_NO_LAZY_FETCH=1
    set -o pipefail
    spec_objects_local "$root" &&
        [ "$(git -C "$root" rev-parse --is-shallow-repository)" = false ] &&
        head="$(git -C "$root" rev-parse --verify "$head^{commit}")" &&
        start="$(git -C "$root" merge-base --all "$base" "$head")" &&
        [[ -n "$start" && "$start" != *$'\n'* ]] || return 1
    review_record_diff "$root" "$start" "$head" "$work" > "$work/record-diff" || return 1
    expected="$(verify_nul_count "$work/record-diff")" || return 1
    : > "$work/record-blobs" && : > "$work/record-paths" && : > "$work/record-versions" &&
        : > "$work/record-blob-tiers" && : > "$work/ancillary-deletions" &&
        : > "$work/ancillary-deletion-commits" || return 1
    revisions=("")
    while IFS= read -r -d '' meta; do
        checked=$((checked + 1))
        # --always emits an ID even for empty diffs. Match the input order so
        # a skipped commit cannot look like an empty diff.
        case "$meta" in
            net)
                $net && return 1
                if IFS= read -r entry <&3; then return 1; fi
                revisions=("$start" "$head"); net=true; scope=all; continue ;;
            :*) ;;
            *)
                ! $net && IFS=' ' read -r -a revisions <&3 && [ "${revisions[1]}" = "$meta" ] || return 1
                scope="${revisions[0]}"
                if [ "$scope" = merge ]; then
                    if [ "$meta" != "$merge" ]; then
                        merge="$meta"
                        merge_parents=("${revisions[@]:3}")
                        merge_base="$(git -C "$root" merge-base --octopus --all "${merge_parents[@]}")" &&
                            [[ -n "$merge_base" && "$merge_base" != *$'\n'* ]] || return 1
                    fi
                    revisions=("${revisions[2]}" "$meta")
                elif [ "${#revisions[@]}" -eq 2 ]; then revisions=("" "$meta")
                else revisions=("${revisions[@]:2}" "$meta"); fi
                continue ;;
        esac
        # Combined raw output has one colon and status per parent, followed by
        # one mode and one object ID per parent and one more for the result.
        [[ "$meta" =~ ^(:+)(([0-7]{6}\ )+)(([0-9a-f]+\ )+)([AMDT]+)$ ]] || return 1
        parents="${BASH_REMATCH[1]}"; statuses="${BASH_REMATCH[6]}"
        [ "${#parents}" -eq "${#statuses}" ] || return 1
        IFS=' ' read -r -a modes <<< "${BASH_REMATCH[2]}"
        IFS=' ' read -r -a blobs <<< "${BASH_REMATCH[4]}"
        [ "${#modes[@]}" -eq "$((${#parents} + 1))" ] &&
            [ "${#blobs[@]}" -eq "${#modes[@]}" ] &&
            [ "${#revisions[@]}" -eq "${#modes[@]}" ] || return 1
        IFS= read -r -d '' entry || return 1
        [ -n "$entry" ] || return 1
        checked=$((checked + 1))
        review_is_record_path "$entry" || continue
        if [ "$scope" = merge ]; then
            review_record_merge_edit "$root" "$entry" "$merge_base" "$merge" "${merge_parents[@]}" || {
                [ "$?" -eq 2 ] && continue
                return 1
            }
        fi
        if [ "$statuses" = D ] && [ "$entry" != "specs/changes/$id.md" ]; then
            if $net; then
                printf '%s\0' "$entry" >> "$work/ancillary-deletions" || return 1
            elif [ "$scope" = all ] && [ "${#revisions[@]}" -eq 2 ]; then
                printf '%s\0' "${revisions[1]}" >> "$work/ancillary-deletion-commits" || return 1
            fi
        fi
        printf '%s\0' "$entry" >> "$work/record-paths" || return 1
        shown="$(LC_ALL=C printf '%q' "$entry")" || return 1
        for ((i = 0; i < ${#modes[@]}; i++)); do
            [ "${#blobs[i]}" -eq "${#head}" ] &&
                printf '%s\0%s %s %s\0' "$entry" "${modes[i]}" "${blobs[i]}" "${revisions[i]}" \
                >> "$work/record-versions" || return 1
            case "${modes[i]}" in
                100644|100755)
                    [ -n "${revisions[i]}" ] &&
                        printf '%s %s %s\n' "${blobs[i]}" "${revisions[i]}" "$shown" >> "$work/record-blobs" || return 1 ;;
            esac
        done
    done < "$work/record-diff" 3< "$work/record-parent-diffs"
    $net && [ "$checked" -eq "$expected" ] || return 1
    review_encode_record_paths "$work/record-paths" | LC_ALL=C awk '!seen[$0]++' > "$work/tier-paths" || return 1

    # The inherited carrier needs a format check even if it did not change.
    entry="$(git -C "$root" ls-tree "$start" -- "specs/changes/$id.md")" || return 1
    case "$entry" in
        '100644 blob '*|'100755 blob '*)
            meta="${entry%%$'\t'*}"
            printf '%s\n' "${meta##* }" >> "$work/record-blobs" || return 1 ;;
    esac
    LC_ALL=C awk '!seen[$1]++' "$work/record-blobs" > "$work/record-unique" || return 1
    while IFS=' ' read -r blob revision shown; do
        git -C "$root" cat-file blob "$blob" > "$work/record-text" || return 1
        format=0
        review_record_format "$work/record-text" || format=$?
        case "$format" in
            1) problem="${problem:-Invalid change record text in history (blob $blob): expected LF-terminated Markdown.}"; continue ;;
            2) problem="${problem:-Unsupported **Review** field in change record history (blob $blob): current reviews are native GitHub reviews, not State text.}" ;;
        esac
        [ -n "$revision" ] || continue
        tiers="$(record_tiers --floor < "$work/record-text")" || return 1
        [ -n "$tiers" ] || continue
        while IFS= read -r tier; do
            printf '%s %s\n' "$blob" "$tier" >> "$work/record-blob-tiers" || return 1
        done <<< "$tiers"
    done < "$work/record-unique"
    if [ -n "$problem" ]; then
        printf '%s\n' "$problem" || return 1
        return 2
    fi
)

# Parse each distinct blob once, but choose the first source only after filtering
# by literal path. An identical blob at another path still supplies a floor.
review_record_floors() { # work [exempt path]
    local work="$1" exempt="${2:-}" file="" mode blob revision meta shown
    local sources="$work/record-blobs"
    if [ -n "$exempt" ]; then
        sources="$work/record-floor-sources"
        while IFS= read -r -d '' file; do
            IFS= read -r -d '' meta || return 1
            [ "$file" != "$exempt" ] || continue
            IFS=' ' read -r mode blob revision <<< "$meta"
            case "$mode" in
                100644|100755)
                    shown="$(LC_ALL=C printf '%q' "$file")" || return 1
                    printf '%s %s %s\n' "$blob" "$revision" "$shown" || return 1 ;;
            esac
        done < "$work/record-versions" > "$sources" || return 1
        [ -z "$file" ] || return 1
    fi
    LC_ALL=C awk '
        FILENAME == ARGV[1] { tiers[$1] = tiers[$1] $2; next }
        NF >= 3 && !seen[$1]++ && ($1 in tiers) {
            b = $1; revision = $2; sub(/^[^ ]+ [^ ]+ /, "")
            for (i = 1; i < length(tiers[b]); i += 2)
                print substr(tiers[b], i, 2), revision, $0
        }' "$work/record-blob-tiers" "$sources"
}

# Convert NUL-delimited Git paths to an injective line format for portable awk.
# Escape '%' first; tabs, spaces and non-ASCII bytes can be kept verbatim.
review_encode_record_paths() { # file -> paths with %, LF and CR escaped
    local file
    while IFS= read -r -d '' file; do
        [ -n "$file" ] || return 1
        review_is_record_path "$file" || continue
        file="${file//%/%25}"
        file="${file//$'\n'/%0A}"
        file="${file//$'\r'/%0D}"
        printf '%s\n' "$file" || return 1
    done < "$1" || return 1
    [ -z "$file" ]
}
