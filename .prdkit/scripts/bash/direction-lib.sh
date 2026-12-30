#!/usr/bin/env bash
# Shared, read-only direction diagnostics. Requires spec-lib.sh and the loaded lifecycle.

DIRECTION_HEADING_AWK="$SPEC_HEADING_AWK"'
    function direction_slug(title) {
        if (title ~ /[^ -~]/) return ""
        gsub(/[^a-zA-Z0-9 _-]/,"",title); gsub(/ /,"-",title)
        return tolower(title)
    }'

# Keep identity independent of source line numbers, questions, stage and unrelated edits.
# Distinctive labels let projects reuse an existing heading without claiming legacy Aim/Basis prose.
direction_fields() { # summary on stdin; signature mode emits only the five values
    LC_ALL=C awk -v mode="$1" -v now="$SPEC_STAGE_NOW" -v upcoming="$SPEC_STAGE_NEXT" \
        -v stage_order="$SPEC_STAGE_ORDER" -v stage_custom="$SPEC_STAGE_CUSTOM" \
        "$SPEC_SKIP_AWK $DIRECTION_HEADING_AWK $SPEC_STAGE_AWK"'
        function issue(s) {
            # A malformed earlier block cannot establish a valid current baseline.
            if (mode != "signature" || !checking_stage) print (checking_stage ? "stage" : "error") "\037" s
        }
        function stage_label(s) {
            s=stage_trim(s)
            if (s ~ /^\[[^][]+\]\([^)]+\)/) {
                sub(/^\[/,"",s); sub(/\]\([^)]+\)/,"",s)
            }
            s=stage_name(s)
            sub(/\.$/,"",s)
            return s
        }
        function flush(   i,k,durable,stage) {
            if (!section || !("Basis" in fields)) return
            durable=("Optimize for" in fields || "Core bets" in fields || "Hard boundaries" in fields)
            if (!durable && !("Next proof" in fields)) return
            if (++blocks > 1) { issue("multiple direction sections"); return }
            stage=("Now" in fields || "Why" in fields || "Next proof" in fields || "Later" in fields)
            if (stage && (durable || "Aim" in fields)) issue("mixed stage and durable direction fields")
            target=anchor
            if (mode != "signature") {
                print "heading\037" anchor
                print "lines\037" lines
            }
            for (i=1; i<=6; i++) {
                k=(durable ? enduring[i] : scoped[i])
                if (i == 6 && (mode == "signature" || !(k in fields))) continue
                if (!length(fields[k]) || counts[k] != 1) issue("expected one " k " field")
                print k "\037" fields[k]
            }
        }
        BEGIN {
            split("Now|Why|Next proof|Later|Basis|Question",scoped,/\|/)
            split("Aim|Optimize for|Core bets|Hard boundaries|Basis|Question",enduring,/\|/)
            for (i=1; i<=6; i++) known[scoped[i]]=known[enduring[i]]=1
        }
        {
            blank=($0=="")
            gsub(/\037/," ")
            if (spec_skip($0)) next
            depth=spec_heading($0)
            if (depth) {
                flush()
                for (key in fields) delete fields[key]
                for (key in counts) delete counts[key]
                section=(depth==2)
                lines=last=NR
                anchor=direction_slug(heading_title)
                seen[anchor]++
                if (depth>=2) body=1
                next
            }
            if (!body && sub(/^\*\*Stage\*\*:[ \t]*/,"")) {
                stages++; split($0,parts,/·/)
                current=stage_label(parts[1])
                if (sub(/^[ \t]*next:[ \t]*/,"",parts[2])) {
                    after=stage_label(parts[2]); has_next=1
                }
            }
            if (section && blank && NR==last+1) lines=lines " " NR
            if (!section || !sub(/^(- )?\*\*/,"")) next
            if (!match($0, /\*\*:[ \t]*|:\*\*[ \t]*/)) next
            key=substr($0,1,RSTART-1); value=substr($0,RSTART+RLENGTH)
            if (!(key in known)) next
            sub(/[ \t]+$/,"",value); fields[key]=value; counts[key]++
            lines=lines " " NR; last=NR
        }
        END {
            flush()
            if (!blocks) exit
            if (!length(target) || seen[target]!=1) issue("missing or ambiguous direction heading")
            checking_stage=1
            if (stages>1) issue("duplicate Stage")
            if (stages && now!="") {
                if (stage_rank(current)!=stage_rank(now)) issue("Stage " current " conflicts with Lifecycle Now: " now)
                if (has_next && (upcoming=="" || stage_rank(after)!=stage_rank(upcoming)))
                    issue("next " after " conflicts with Lifecycle Next: " upcoming)
            }
        }'
}

# Compare complete sections, including nested examples. Literal headings and proof
# markers inside examples/comments cannot supply anchors or claim completion.
direction_section() { # heading anchor, today; Markdown on stdin
    spec_navigation - prose |
    LC_ALL=C awk -v anchor="$1" -v today="$2" "$SPEC_SKIP_AWK $DIRECTION_HEADING_AWK"'
        {
            raw=$0; hidden=spec_skip($0)
            if (!hidden && (depth=spec_heading($0))) {
                if (depth<=level) level=0
                if (direction_slug(heading_title)==anchor) { matches++; level=depth }
            }
            if (!level) next
            if (raw ~ /[^ \t]/) print "line " raw
            if (hidden) next
            if (/^(- )?\*\*Proof status\*\*: complete[ \t]*$/) print "signal proof complete"
            if (sub(/^(- )?\*\*Proof expires\*\*: /,"")) {
                sub(/[ \t]+$/,"")
                if ($0 !~ /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]$/) exit 1
                if ($0<=today) print "signal proof expired " $0
            }
        }
        END { if (matches!=1) exit 1 }'
}

direction_blob() { # root commit path [--summary]
    local blob
    blob="$(_spec_regular_blob_at "$1" "$2" "$3")" || return 1
    # A verified deletion ends the preceding summary history. A missing basis
    # at the selected revision, or a failed tree lookup, is still unknown.
    if [ -z "$blob" ]; then [ "${4:-}" = --summary ]; return; fi
    verify_lines _spec_history_git "$1" cat-file blob "$blob"
}

direction_baseline() { # root summary current fields
    local revisions rev prior candidate="" signature
    signature="$(awk -F "$SPEC_SEP" '$1!="heading" && $1!="lines" && $1!="Question" && $1!="error"' <<< "$3")" || return 1
    # Walk versions of the summary, not every commit. Bound cost on long histories;
    # never take a shallow boundary or the search limit as confirmation.
    [ "$(verify_lines _spec_history_git "$1" rev-parse --is-shallow-repository)" = false ] || return 1
    revisions="$(verify_lines _spec_history_git "$1" log --first-parent --format=%H -51 HEAD -- "$2")" || return 1
    local count=0
    while IFS= read -r rev; do
        [[ "$rev" =~ ^[0-9a-f]{40}([0-9a-f]{24})?$ ]] || return 1
        prior="$(direction_blob "$1" "$rev" "$2" --summary | direction_fields signature)" || return 1
        [ "$prior" = "$signature" ] || break
        candidate="$rev"; count=$((count+1))
    done <<< "$revisions"
    [ -n "$candidate" ] && [ "$count" -le 50 ] && printf '%s\n' "$candidate"
}

# shellcheck disable=SC2034 # direction_load populates the calling status/doctor view.
direction_load() { # root mode (doctor, focus or overview) today
    local root="$1" mode="$2" summary=specs/product.md fields key value rest ref path part anchor current old row
    local stage_errors=0
    local GIT_ALLOW_PROTOCOL='' GIT_NO_LAZY_FETCH=1 GIT_NO_REPLACE_OBJECTS=1
    export GIT_ALLOW_PROTOCOL GIT_NO_LAZY_FETCH GIT_NO_REPLACE_OBJECTS
    direction_errors=(); direction_signals=()
    direction_commit=""
    [ ! -f "$root/specs/SPEC.md" ] || summary=specs/SPEC.md
    [ -f "$root/$summary" ] || return 0
    fields="$(direction_fields read < "$root/$summary")" || return 1
    [ -n "$fields" ] || return 0
    while IFS="$SPEC_SEP" read -r key value; do
        case "$key" in
            heading) direction_source="$summary#$value" ;;
            lines) direction_lines="$value" ;;
            Now) direction_now="$value" ;;
            Why) direction_why="$value" ;;
            'Next proof') direction_proof="$value" ;;
            Later) direction_later="$value" ;;
            Aim) direction_durable=true; direction_aim="$value" ;;
            'Optimize for') direction_optimize="$value" ;;
            'Core bets') direction_bets="$value" ;;
            'Hard boundaries') direction_boundaries="$value" ;;
            Basis) direction_basis="$value" ;;
            Question) direction_question="$value" ;;
            stage) direction_errors+=("$value"); stage_errors=$((stage_errors+1)) ;;
            error) direction_errors+=("$value") ;;
        esac
    done <<< "$fields"
    [ "$mode" != focus ] || return 0
    if [ "$mode" = overview ] && [ "${#direction_errors[@]}" -eq 0 ] &&
        git -C "$root" rev-parse --verify --quiet HEAD >/dev/null &&
        direction_commit="$(direction_baseline "$root" "$summary" "$fields")"; then
        direction_freshness=unchanged
    fi
    # Only plain inline links to spec headings. Never resolve arbitrary paths,
    # symlinks, remote objects or repository names from project-authored prose.
    local link='^[[:blank:]]*\[[^][]+\]\((([a-zA-Z0-9_-]+/)*[a-zA-Z0-9_.-]+\.md)?#([a-z0-9_-]+)\)'
    rest="$direction_basis"
    while [ -n "$rest" ]; do
        if ! [[ "$rest" =~ $link ]]; then
            direction_errors+=("Basis needs local Markdown links with heading anchors: $rest")
            break
        fi
        ref="${BASH_REMATCH[1]:-}"; anchor="${BASH_REMATCH[3]}"; rest="${rest#"${BASH_REMATCH[0]}"}"
        path="$summary"; [ -z "$ref" ] || path="specs/$ref"
        part="$path"
        while [ ! -L "$root/$part" ] && [[ "$part" = */* ]]; do part="${part%/*}"; done
        if [ -L "$root/$part" ] || [ ! -f "$root/$path" ] || ! verify_lf_file "$root/$path" ||
            ! current="$(direction_section "$anchor" "$3" < "$root/$path")"; then
            direction_errors+=("missing, ambiguous or invalid basis: $path#$anchor")
            continue
        fi
        [ "$mode" = overview ] || continue
        while IFS= read -r row; do
            case "$row" in 'signal '*) direction_signals+=("${row#signal }: $path#$anchor") ;; esac
        done <<< "$current"
        [ -n "$direction_commit" ] || continue
        if ! old="$(direction_blob "$root" "$direction_commit" "$path" | direction_section "$anchor" "$3")"; then
            direction_errors+=("basis unavailable at $direction_commit: $path#$anchor")
        elif [ "$old" != "$current" ]; then
            direction_freshness=changed
            direction_signals+=("changed: $path#$anchor")
        fi
    done
    if [ "${#direction_errors[@]}" -gt 0 ]; then
        direction_freshness=unknown
        # A conflicting stage outside the block does not change its reading size.
        [ "${#direction_errors[@]}" -eq "$stage_errors" ] || direction_lines=""
        direction_signals+=("${direction_errors[@]}")
    fi
}

# Only the recognized heading, fields and their separating blanks earn extra room.
# Use the same weights (Unicode, wraps, navigation) as the whole-file measurement.
direction_allowance() { # path physical-lines reading-lines
    verify_lines spec_reading_lines "$1" line-budgets |
        awk -v rows="$direction_lines" -v physical="$2" -v reading="$3" '
            BEGIN { n=split(rows,a," "); for (i=1;i<=n;i++) include[a[i]]=1 }
            NF!=2 || $1!=NR || $2 !~ /^[0-9]+$/ { exit 1 }
            { total+=$2; if (NR in include) credit+=$2 }
            END {
                if (NR!=physical || total!=reading) exit 1
                print (credit>20 ? 20 : credit+0)
            }'
}
