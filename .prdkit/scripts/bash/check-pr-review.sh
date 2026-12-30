#!/bin/bash
# Trusted all-PR transport for the ONE native review gate. See docs/ci-gates.md.
# SECURITY: the registered immutable workflow must sanitize BEFORE starting this shell.
# This script cannot authenticate its own workflow registration or repair startup injection.
#
# Invariants:
# Bind the event and fetched objects to the live repository, PR head, target and the
# workflow-pinned policy ref's tip. Run the native gate and helpers from that tip alone.
# Accept only a consistent host pass for the exact checked head and unchanged final
# bindings. Invalid output, timeout, cancellation or cleanup failure cannot pass.
#
# Threat model:
# Include untrusted candidate PR contents (forks included), changes to the live default
# branch or other host refs, and interrupted work. The default setting can veto but never
# select policy. Bound execution and clean up owned processes and scratch.
# Trust the registered launcher, pre-shell setup and runner. A hostile writer on the
# runner or a caller controlling shell startup is outside this script's boundary.
# shellcheck disable=SC2329,SC2016 # trap/callbacks; positional arguments expanded in the bounded Bash.

# Shared with the installed dispatch command. Sourcing exposes only the local
# selector, never the workflow entry point, a host verdict or a network read.
sha() { [[ "$1" =~ ^[0-9a-f]{40}$ ]]; } # GitHub's native SHA-1 commit format
capture_file() { # destination command... (selector data, not Git object storage)
    local destination="$1" rc; shift
    if "$@" | head -c 4194304 > "$destination"; then rc=0; else rc=$?; fi
    [ "$(wc -c < "$destination")" -lt 4194304 ] || return 1
    return "$rc"
}
select_carrier() { # trusted policy directory
    local trusted_dir="$1"
    local start path id bases introduced_count modified="" blob tasks named="" at
    bases="$(git -C "$objects" merge-base --all "$target" "$head")" || return 1
    sha "$bases" || return 1 # exactly one complete merge base; embedded newline is invalid
    start="$bases"
    if [ -n "$topology" ]; then printf '%s\n' "$start" > "$root/selected-start" || return 1; fi
    # A change-ID branch selects its own record when that record is at H or S, or S..H adds it
    # (closed on the branch). Without one the name grants nothing: select as for any branch.
    if is_change_id "$head_branch"; then
        named="specs/changes/$head_branch.md"
        for at in "$head" "$start"; do
            capture_file "$root/named" git -C "$objects" ls-tree -z --name-only "$at" -- "$named" || return 1
            if [ -s "$root/named" ]; then printf '%s\n' "$head_branch"; return 0; fi
        done
    fi
    # Capability failure is fatal. --full-history includes side branches; combined diffs include
    # merge-created additions, but not imports from a parent. NUL paths never enter line parsing.
    capture_file "$root/net" git -C "$objects" diff --no-renames --no-ext-diff --no-textconv --diff-filter=A \
        --name-only -z "$start" "$head" -- specs/changes/ || return 1
    capture_file "$root/history" git -C "$objects" log --full-history --diff-merges=combined --no-renames --no-ext-diff \
        --no-textconv --diff-filter=A --name-only -z --format= "$start..$head" \
        -- specs/changes/ || return 1
    capture_file "$root/baseline" git -C "$objects" ls-tree -r -z --name-only "$start" -- specs/changes/ || return 1
    : > "$root/existing"; : > "$root/introduced"
    while IFS= read -r -d '' path; do
        case "$path" in specs/changes/*.md)
            id="${path#specs/changes/}"; id="${id%.md}"
            if is_change_id "$id"; then printf '%s\n' "$id" >> "$root/existing"; fi ;;
        esac
    done < "$root/baseline"
    cat "$root/net" "$root/history" > "$root/additions" || return 1
    while IFS= read -r -d '' path; do
        if [ -n "$named" ] && [ "$path" = "$named" ]; then printf '%s\n' "$head_branch"; return 0; fi
        case "$path" in specs/changes/*.md)
            id="${path#specs/changes/}"; id="${id%.md}"
            if is_change_id "$id" && ! grep -qxF "$id" "$root/existing"; then
                printf '%s\n' "$id" >> "$root/introduced"
            fi ;;
        esac
    done < "$root/additions"
    sort -u "$root/introduced" > "$root/unique" || return 1
    introduced_count="$(wc -l < "$root/unique")" || return 1
    if [ "$introduced_count" -eq 1 ]; then cat "$root/unique"; return; fi

    # With renames reported as additions and deletions, M selects only same-path changes;
    # a mode-only change keeps its blob and is not a modification.
    capture_file "$root/modified" git -C "$objects" diff --no-renames --no-ext-diff --no-textconv --diff-filter=M \
        --raw --no-abbrev -z "$start" "$head" -- specs/changes/ || return 1
    while IFS= read -r -d '' meta && IFS= read -r -d '' path; do
        read -r _ _ old_blob new_blob _ <<< "$meta" || return 1
        [ "$old_blob" != "$new_blob" ] || continue
        case "$path" in specs/changes/*.md)
            id="${path#specs/changes/}"; id="${id%.md}"
            if is_change_id "$id"; then
                [ -z "$modified" ] || return 1
                modified="$id"
            fi ;;
        esac
    done < "$root/modified"
    [ -n "$modified" ] || return 1
    # Use the policy-bound reader on the committed merge-base record, within the selection budget.
    source "$trusted_dir/spec-lib.sh" || return 1
    blob="$(_spec_regular_blob_at "$objects" "$start" "specs/changes/$modified.md")" || return 1
    [ -n "$blob" ] || return 1
    git -C "$objects" cat-file blob "$blob" > "$root/record" || return 1
    tasks="$(spec_specified_tasks "$root/record")" || return 1
    [ "$tasks" != - ] || return 1
    printf '%s\n' "$modified"
}
if [ "${BASH_SOURCE[0]}" != "$0" ]; then return 0; fi
set -euo pipefail

# Fixed fresh-host tool locations, never the workspace/caller's PATH. Test transports instrument
# a disposable copy, not a production flag, environment switch, or alternate source argument.
PATH=/usr/bin:/bin:/usr/sbin:/sbin:/usr/local/bin:/opt/homebrew/bin
export PATH LC_ALL=C LANG=C
umask 077
phase=bootstrap; error_code=""; root=""; operation=""
work=""; reader_out=""; reader_err=""
guarded_pgids=(); probe_pgids=(); probe_attempt=0
finishing=false; pending_signal=""; groups_verified=true
native=null; native_exit=null; transport=refused; status=1; policy_error=""
producer_field=""
capture_error=""
deadline=$((SECONDS+600))
queue=false; group=null; owner_scope=false
[ "${GITHUB_EVENT_NAME:-}" != merge_group ] || queue=true

# All output is buffered until owned processes are gone and private scratch is deleted.
check_signal() {
    if ! $finishing; then
        [ -z "$pending_signal" ] || refuse "$phase" "$pending_signal"
        [ "$SECONDS" -lt "$deadline" ] || refuse "$phase" overall-timeout
    fi
    return 0
}
request_signal() {
    [ -n "$pending_signal" ] || pending_signal="$1"
    # Never exit from a signal trap, including the entry to an EXIT trap before finish has
    # set its flags. Explicit safe checkpoints handle cancellation after ownership is known.
    return 0
}
groups_empty() {
    local pgid diagnostic
    # A ps inventory can miss a fork/exit handoff. Probe the kernel directly;
    # signal 0 cannot harm a reused group, but it must prevent deletion.
    for pgid in "$@"; do
        # Bash reports ESRCH and EPERM with the same exit status. Only the
        # C-locale ESRCH diagnostic proves the group no longer exists.
        builtin kill -0 -- "-$pgid" 2>"$root/group-check.err" && return 1
        [ "$?" -eq 1 ] && IFS= read -r diagnostic < "$root/group-check.err" &&
            [[ "$diagnostic" == *"kill: (-$pgid) - No such process" ]] || return 1
    done
}
remove_scratch() {
    groups_empty ${guarded_pgids[@]+"${guarded_pgids[@]}"} ${probe_pgids[@]+"${probe_pgids[@]}"} || return 1
    if [ -n "$root" ] && { ! rm -rf -- "$root" || [ -e "$root" ]; }; then return 1; fi
}
finish() {
    finishing=true
    # refuse records every deliberate classification. Any other exit is errexit or a fatal
    # shell error: a failed command, unless a signal trap already queued a cancellation.
    [ -n "$error_code" ] || error_code="${pending_signal:-command-failed}"
    trap - EXIT ERR
    # Queue, rather than default or exit on, repeated catchable signals during teardown.
    trap 'request_signal interrupted' INT TERM HUP
    trap 'request_signal overall-timeout' USR1
    [ -z "$operation" ] || collect_operation || groups_verified=false
    # Cancellation can arrive after the native gate produced complete JSON.
    # Keep that diagnostic after verified cleanup without inventing a native exit.
    if [ -n "$capture_error" ]; then
        native=null; native_exit=null; transport=refused; status=1
    elif ! $queue && $groups_verified && [ "$native" = null ] && [ -n "$root" ] && [ -f "$root/native.json" ]; then
        if one_object "$root/native.json"; then native="$(cat "$root/native.json")"; fi
    fi
    if $queue && $groups_verified && [ -n "$root" ]; then
        if [ -f "$root/group.json" ]; then
            if ! one_object "$root/group.json" || ! group="$(cat "$root/group.json")"; then
                group=null; phase=native; error_code=capture-failed; transport=refused; status=1
            fi
        elif [ "$transport" = complete ]; then
            group=null; phase=native; error_code=capture-failed; transport=refused; status=1
        fi
    fi
    if $queue && [ "$phase" = binding ] && [ -n "$root" ] && [ -f "$root/queue-phase" ]; then
        case "$error_code" in
            interrupted|overall-timeout)
                if read -r queue_phase < "$root/queue-phase"; then
                    case "$queue_phase" in fetch|extract|select|native) phase="$queue_phase" ;; esac
                fi ;;
        esac
    fi
    # Cleanup itself can turn a complete result into a refusal. Buffer both
    # variants while jq's private diagnostics and TMPDIR are still available.
    local refused_native=null
    if $owner_scope && [ "$native" != null ]; then
        refused_native="$(jq -c '.owner_decision={advisory:true,status:"unproven",reason:"launcher-refused"}' <<< "$native")" || refused_native=null
    fi
    if ! $groups_verified || ! remove_scratch; then
        phase=cleanup; error_code=cleanup-failed; transport=refused; status=1
    fi
    # Teardown is now complete. Close the catchable-signal window before the final decision
    # and buffered emission; signals queued during teardown must still prevent success.
    trap '' INT TERM HUP USR1
    if [ "$transport" = complete ]; then
        if [ "$SECONDS" -ge "$deadline" ] && [ -z "$pending_signal" ]; then pending_signal=overall-timeout; fi
        if [ -n "$pending_signal" ]; then
            phase=cleanup; error_code="$pending_signal"; transport=refused; status=1
        fi
    fi
    if [ "$transport" = refused ]; then
        case "$error_code" in
            queue-*) printf 'check-pr-review: %s %s\n' "$phase" "$error_code" >&2 ;;
            context-moved)
                if $queue; then printf 'check-pr-review: %s %s\n' "$phase" "$error_code" >&2
                else printf 'check-pr-review: %s/%s\n' "$phase" "$error_code" >&2; fi ;;
            *) printf 'check-pr-review: %s/%s\n' "$phase" "$error_code" >&2 ;;
        esac
        if [ "$error_code" = policy-ref-required ]; then
            printf '%s\n' 'Product-Kit 3.1 requires --policy-ref <protected branch> in the registered required workflow.' >&2
        fi
        if ! $queue && [ "$error_code" = invalid-policy ] && [ -n "$policy_error" ]; then printf '%s\n' "$policy_error" >&2; fi
    fi
    if $queue; then
        if [ "$transport" = complete ]; then
            printf '{"launcher":"complete","error":null,"native_exit":null,"native":null,"group":%s}\n' "$group"
        else
            printf '{"launcher":"refused","error":{"stage":"%s","code":"%s"},"native_exit":null,"native":null,"group":%s}\n' \
                "$phase" "$error_code" "$group"
        fi
    elif [ "$transport" = complete ]; then
        printf '{"launcher":"complete","error":null,"native_exit":%s,"native":%s%s}\n' \
            "$native_exit" "$native" "$producer_field"
    else
        if $owner_scope; then native="$refused_native"; fi
        printf '{"launcher":"refused","error":{"stage":"%s","code":"%s"},"native_exit":%s,"native":%s%s}\n' \
            "$phase" "$error_code" "$native_exit" "$native" "$producer_field"
    fi
    exit "$status"
}
refuse() { phase="$1"; error_code="$2"; status="${3:-1}"; exit "$status"; }
trap finish EXIT
trap 'request_signal interrupted' INT TERM HUP
trap 'request_signal overall-timeout' USR1
trap 'refuse "$phase" command-failed' ERR

repository=""; event=""; policy_ref=""
while [ "$#" -gt 0 ]; do
    case "$1" in
        --owner-scope) $queue && refuse bootstrap usage 2; owner_scope=true ;;
        --repository) [ "$#" -ge 2 ] && [ -z "$repository" ] || refuse bootstrap usage 2; repository="$2"; shift ;;
        --event) [ "$#" -ge 2 ] && [ -z "$event" ] || refuse bootstrap usage 2; event="$2"; shift ;;
        --policy-ref)
            [ "$#" -ge 2 ] && [ -n "$2" ] || refuse bootstrap policy-ref-required 2
            case "$2" in -*) refuse bootstrap policy-ref-required 2 ;; esac # omitted value before a flag
            [ -z "$policy_ref" ] || refuse bootstrap invalid-policy-ref 2
            policy_ref="$2"; shift ;;
        *) refuse bootstrap usage 2 ;;
    esac
    shift
done
[ -n "$policy_ref" ] || refuse bootstrap policy-ref-required 2
[[ "$repository" =~ ^[A-Za-z0-9][A-Za-z0-9-]*/[A-Za-z0-9_.-]+$ ]] || refuse bootstrap usage 2
case "${repository#*/}" in .|..|*.git) refuse bootstrap usage 2 ;; esac
[ -n "$event" ] && [ -f "$event" ] && [ ! -L "$event" ] || refuse bootstrap usage 2
case "$event" in /*) ;; *) event="$PWD/$event" ;; esac
case "${GITHUB_EVENT_NAME:-}" in pull_request|pull_request_review|merge_group) ;; *) refuse bootstrap context ;; esac
launcher_dir="${BASH_SOURCE[0]%/*}"
case "${BASH_SOURCE[0]}" in /*) ;; */*) launcher_dir="$PWD/$launcher_dir" ;; *) launcher_dir="$PWD" ;; esac
if ! $queue; then
    [ "${GITHUB_REPOSITORY:-}" = "$repository" ] &&
        [[ "${GITHUB_REPOSITORY_ID:-}" =~ ^[1-9][0-9]*$ ]] || refuse bootstrap context
fi
[ -n "${GH_TOKEN:-}" ] || refuse bootstrap credential
cross_repo_read_token="${PRDKIT_CROSS_REPO_READ_TOKEN:-}"
unset PRDKIT_CROSS_REPO_READ_TOKEN

# Defense in depth AFTER the mandatory pre-shell constructor. Do not inherit Git configuration,
# caller credential helpers, proxies or language/loader options into any child.
for variable in $(compgen -v); do
    case "$variable" in
        GIT_*|GH_*|GITHUB_TOKEN|BASH_ENV|ENV|CDPATH|LD_*|DYLD_*|PYTHON*|PERL*|RUBY*|NODE_*|\
        http_proxy|https_proxy|all_proxy|no_proxy|HTTP_PROXY|HTTPS_PROXY|ALL_PROXY|NO_PROXY)
            [ "$variable" = GH_TOKEN ] || unset "$variable" ;;
    esac
done
root="$(mktemp -d /tmp/prdkit-pr.XXXXXXXX)" || refuse bootstrap scratch
check_signal
HOME="$root/home"; GH_CONFIG_DIR="$root/gh"; XDG_CONFIG_HOME="$root/xdg"; TMPDIR="$root/tmp"
export HOME GH_CONFIG_DIR XDG_CONFIG_HOME TMPDIR
mkdir -p "$HOME" "$GH_CONFIG_DIR" "$XDG_CONFIG_HOME" "$TMPDIR" "$root/template" "$root/trusted"
cd "$root"
export GH_HOST=github.com GH_PROMPT_DISABLED=1 GH_PAGER=cat PAGER=cat
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_SYSTEM=/dev/null GIT_CONFIG_GLOBAL=/dev/null
export GIT_NO_REPLACE_OBJECTS=1 GIT_NO_LAZY_FETCH=1 GIT_TERMINAL_PROMPT=0
export GIT_ATTR_NOSYSTEM=1 GIT_OPTIONAL_LOCKS=0
for tool in git gh jq; do command -v "$tool" >/dev/null || refuse bootstrap tools; done
# Parser diagnostics may quote input. Keep them private too; public stderr is phase/code only.
jq() { command jq "$@" 2>>"$root/json.err"; }

# Embedded in W's validated launcher, never loaded from a checkout.
cat > "$root/group-guard" <<'GUARD'
set -eu
set +m
op=$1 role=$2; shift 2
step="pgid-lookup"
trap 'printf "role=%s step=%s status=%s op=%s\n" "$role" "$step" "$?" "${op##*/}" >&2' EXIT
pgid="$(exec 6<&- 9>&-; ps -o pgid= -p "$$")"
step="pgid-check"
[[ ${pgid//[[:space:]]/} == "$$" ]] || exit 1
# The inherited duplex FD prevents either side blocking during open. Close it
# after obtaining a read-only FD: only the launcher keeps the write side.
step="control-open"
exec 7<"$op/$role.control"
exec 6<&-

record() {
    printf '%s\n' "$1" > "$op/$role.tmp" && mv "$op/$role.tmp" "$op/$role.status"
}
step="worker-launch"
if [ "$role" = work ]; then
    (
        exec 7<&-
        # Keep the status relay through TERM, without passing SIG_IGN to the
        # actual command. KILL may prevent a status from being recorded.
        trap ':' TERM
        # Bash 3.2 can save an inline-closed FD on a new number across exec.
        # Permanently close the failure writer in each child that must not own it.
        rc=0; (exec 9>&-; exec "$@") || rc=$?
        # Report a failed status write even if scratch cannot hold another
        # file. Only this relay writes to the private failure FIFO.
        if ! (exec 9>&-; record "$rc"); then
            printf 'failed\n' >&9
            # The marker wakes the normal fast poll; the FIFO remains the
            # failure record if scratch cannot accept the marker.
            : > "$op/work.failed"
        fi
    ) >"$op/out.pipe" 2>"$op/err.pipe" &
    exec 9>&-
else
    (
        exec 7<&-
        rc=0
        head -c 4194304 < "$op/$role.pipe" > "$1" || rc=$?
        if [ "$rc" -eq 0 ]; then
            size="$(wc -c < "$1")" || rc=$?
            if [ "$rc" -eq 0 ] && [ "$size" -ge 4194304 ]; then : > "$op/overflow"; fi
        fi
        record "$rc"
    ) &
fi
trap '' TERM HUP INT USR1
step="ready-write"
: > "$op/$role.ready"
trap - EXIT

# This is the only group signaler. This fresh Bash is the actual, live group
# leader; $$ is not a remembered child PID (nor a Bash subshell's inherited $$).
# A late FIFO message cannot make a dead guard signal a recycled group.
sent_term=false
while IFS= read -r request <&7; do
    case "$request" in
        release) exit 0 ;;
        term)
            if ! $sent_term; then
                [ ! -e "$op/$role.sealed" ] || exit 1
                sent_term=true
                kill -TERM -- "-$$" || exit 1
                # Relative kernel timer, independent of changes to wall clock.
                if IFS= read -r -t 5 request <&7; then
                    [ "$request" = release ] && exit 0
                    exit 1
                fi
                # Bash 3.2 does not distinguish timeout from EOF in $?. On EOF
                # the next read exits without any signal, even with grace set.
                : > "$op/$role.grace"
            fi ;;
        kill)
            [ -f "$op/$role.grace" ] && [ ! -e "$op/$role.sealed" ] || exit 1
            kill -KILL -- "-$$"
            exit 1 ;; # no retry, even if the syscall failed
        *) exit 1 ;;
    esac
done
GUARD

# A leader row must disappear (Bash reaps its own children asynchronously).
# Plain, unambiguously dead non-child zombies do not hold files. In particular
# Linux Zl can contain a live thread; unusual or exiting states never pass.
group_view() {
    ps -axo pid=,pgid=,stat= | awk -v group="$1" '
        NF != 3 || $1 !~ /^[0-9]+$/ || $2 !~ /^[0-9]+$/ { bad=1 }
        $1 == group {
            if (leader || $2 != group) bad=1
            leader=1
            if ($3 ~ /^[IRS][+<NsLl]*$/) guard=1
        }
        $2 == group && $1 != group && $3 !~ /^Z[+<NsL]*$/ { other=1 }
        END {
            if (!NR || bad) exit 1
            if (!leader && !other) print "gone"
            else if (guard) print other ? "busy" : "alone"
            else print "unconfirmed"
        }
    '
}
probe_group() { # pid timeout
    local reply pgid answer answered=false
    probe_attempt=$((probe_attempt+1))
    reply="$root/probe.$probe_attempt"
    # Each attempt in this operation gets a distinct FIFO. Open both ends
    # so opening and reading it cannot wait for the child's startup or exit.
    [ -p "$reply" ] && exec 8<>"$reply" || return 1
    set -m
    (
        exec 3<&- 4<&- 5<&- 6>&- 7<&- 8<&- 9>&-
        set +m # All descendants, including the inventory pipeline, stay in this group.
        # Publish only a completed inventory. Both the scan and the reply open
        # run in the background job and can stall without blocking the launcher.
        if answer="$(group_view "$1")"; then
            printf '%s\n' "$answer" > "$reply"
        else
            printf 'unconfirmed\n' > "$reply"
        fi
        # No writer opens this FIFO. Keep the leader (and its PGID) owned
        # through retirement even if the inventory has already replied.
        : < "$root/probe.hold"
    ) </dev/null >/dev/null 2>/dev/null &
    pgid=$!
    # Catchable traps only queue cancellation, including between spawn and registration.
    probe_pgids+=("$pgid")
    set +m
    if IFS= read -r -t "$2" state <&8; then answered=true; fi
    builtin kill -KILL -- "-$pgid" 2>/dev/null || :
    exec 8>&-
    $answered
}
guard_request() {
    # Linux and Darwin let a FIFO opened read/write hold both endpoints. Only
    # two tiny messages per group are possible, so writing cannot fill the pipe
    # or block waiting for a reader, even if the guard is already gone.
    printf '%s\n' "$1" >&"$2"
}
stop_guard() { # role pid control-fd
    local role="$1" pid="$2" fd="$3" state="" sent="" i end ready grace remaining gone=false
    [ -n "$pid" ] || return 0
    end=$((SECONDS+8))
    for ((i=0; i<80 && SECONDS<end; i++)); do
        # Observe readiness and grace before the snapshot. A file that appears
        # mid-scan cannot authorize release or KILL based on an earlier state.
        ready=false
        if [ -f "$operation/$role.ready" ]; then ready=true; fi
        remaining=$((end-SECONDS))
        [ "$remaining" -gt 0 ] || break
        # A full three-second probe could consume everything left after the
        # five-second TERM grace. Leave time for a fresh inventory if one stalls.
        grace=false
        if [ "$sent" = term ]; then
            remaining=1
            if [ -f "$operation/$role.grace" ]; then grace=true; fi
        elif [ "$remaining" -gt 3 ]; then remaining=3; fi
        probe_group "$pid" "$remaining" || state=unconfirmed
        [ "$SECONDS" -lt "$end" ] || break
        case "$state:$sent" in
            gone:*) gone=true; break ;;
            alone:|alone:term)
                if $ready; then
                    guard_request release "$fd" || break
                    break
                fi ;;
            busy:)
                if $ready; then
                    guard_request term "$fd" || break
                    sent=term
                fi ;;
            busy:term)
                if $grace; then
                    guard_request kill "$fd" || break
                    break
                fi ;;
        esac
        sleep 0.1
    done
    # After release or KILL, there are no more signal requests. Require a
    # fresh gone and kernel confirmation that every probe group has retired.
    # After gone, let Bash reap without launching any more inventory jobs.
    end=$((SECONDS+5))
    for ((i=0; i<50 && SECONDS<end; i++)); do
        if ! $gone; then
            remaining=$((end-SECONDS))
            [ "$remaining" -gt 0 ] || break
            if [ "$remaining" -gt 3 ]; then remaining=3; fi
            if probe_group "$pid" "$remaining" && [ "$SECONDS" -lt "$end" ] &&
                [ "$state" = gone ]; then gone=true; fi
        fi
        if $gone && groups_empty ${probe_pgids[@]+"${probe_pgids[@]}"}; then
            probe_pgids=()
            return 0
        fi
        sleep 0.1
    done
    # Preserve the unverified IDs and refuse this cleanup even if other roles
    # subsequently verify. Still give those roles their own shutdown budgets.
    guarded_pgids+=(${probe_pgids[@]+"${probe_pgids[@]}"})
    probe_pgids=()
    : > "$operation/$role.sealed"
    return 1
}

guard_status() {
    local rc
    read -r rc < "$operation/$1.status" &&
        [[ "$rc" =~ ^[0-9]{1,3}$ ]] && [ "$rc" -le 255 ] || return 1
    printf '%s\n' "$rc"
}
guard_exited_before_ready() { # role pid
    local role="$1" pid="$2" diagnostic rc
    [ ! -f "$operation/$role.ready" ] || return 1
    if builtin kill -0 -- "$pid" 2>/dev/null; then return 1; fi
    # Probe the child PID, not its group. EPERM is not proof of exit, and a
    # readiness file may have appeared between the first check and the probe.
    if diagnostic="$(builtin kill -0 -- "$pid" 2>&1)"; then return 1; else rc=$?; fi
    [ "$rc" -eq 1 ] && [[ "$diagnostic" == *"kill: ($pid) - No such process" ]] &&
        [ ! -f "$operation/$role.ready" ] || return 1
    # Do not wait on a PID. The guard's EXIT trap records the actual status
    # when possible; this line also covers exits before that trap was installed.
    printf 'role=%s step=pre-ready-exit op=%s\n' "$role" "${operation##*/}" >>"$root/guard.err" || :
    return 0
}
collect_operation() {
    local i pgid role shutdown_ok=true out_status err_status notice
    # A function-scoped redirect lets Bash save the public stderr on an
    # arbitrary fd inherited by subshells. Use an explicit fd the probe closes.
    exec 6>&2 2>>"$root/guard.err" || return 1
    for pgid in "$work" "$reader_out" "$reader_err"; do
        if [ -n "$pgid" ]; then guarded_pgids+=("$pgid"); fi
    done
    stop_guard work "$work" 3 || shutdown_ok=false
    # A signal or deadline may have stopped the main loop before it saw the
    # notice. Check again before classifying the result. EOF alone does not
    # mean the relay attempted a write; supervised KILL can interrupt it.
    # The sole writer closes on relay exit; the read normally returns data
    # or EOF immediately. Bound it if work shutdown is unverified.
    if [ -f "$operation/work.failed" ] ||
        { [ -n "$work" ] && IFS= read -r -t 1 notice <&7 && [ "$notice" = failed ]; }; then
        capture_error="${capture_error:-capture-failed}"
    fi
    if [ -f "$operation/work.status" ]; then
        bounded_exit="$(guard_status work)" || capture_error="${capture_error:-capture-failed}"
        if ! $queue && [ "$phase" = native ] && [ "$native_exit" = null ]; then native_exit="$bounded_exit"; fi
    fi
    # Writers are gone (or unverified). Let readers drain ordinary EOF, then
    # retire their own groups even when workload shutdown could not be proved.
    if $shutdown_ok && [ -z "$capture_error" ]; then
        for ((i=0; i<50; i++)); do
            if [ -f "$operation/out.status" ] && [ -f "$operation/err.status" ]; then break; fi
            sleep 0.1
        done
    fi
    stop_guard out "$reader_out" 4 || shutdown_ok=false
    stop_guard err "$reader_err" 5 || shutdown_ok=false
    for role in work out err; do
        if [ ! -f "$operation/$role.ready" ]; then capture_error="${capture_error:-guard-startup}"; fi
    done
    out_status="$(guard_status out 2>/dev/null)" || out_status=missing
    err_status="$(guard_status err 2>/dev/null)" || err_status=missing
    if [ "$out_status:$err_status" != 0:0 ]; then capture_error="${capture_error:-capture-failed}"; fi
    if [ -e "$operation/overflow" ]; then bounded_limit=overflow; fi
    exec 2>&6 3>&- 4>&- 5>&- 6>&- 7<&- 8>&- 9>&-
    operation=""; work=""; reader_out=""; reader_err=""
    $shutdown_ok && $groups_verified
}

# No inherited file-size limit constrains Git packs or native working files.
start_guard() { # launched asynchronously; exec preserves the job's leader PID
    local control="$1"; shift
    # Only the selected control FD and (for work) the failure writer cross exec.
    exec 6<&"$control"
    exec 3<&- 4<&- 5<&- 7<&- 8<&-
    if [ "$1" != work ]; then exec 9>&-; fi
    exec 2>>"$root/guard.err" </dev/null >/dev/null
    exec /bin/bash --noprofile "$root/group-guard" "$operation" "$@"
}
bounded() { # seconds output error command...
    local seconds="$1" out="$2" err="$3" end guards_ready=false
    shift 3
    check_signal
    bounded_exit=null; bounded_limit=""
    # Provision all reply paths before starting guarded work: three guards,
    # each with at most 80 stop and 50 verification attempts. A subsequent
    # operation can reuse these paths only after all prior groups and their
    # open pipe endpoints are gone.
    if [ ! -p "$root/probe.hold" ]; then
        mkfifo "$root/probe.hold" "$root"/probe.{1..390} || refuse cleanup cleanup-failed
    fi
    probe_attempt=0
    operation="$(mktemp -d "$root/op.XXXXXXXX")" || refuse cleanup cleanup-failed
    mkfifo "$operation/work.control" "$operation/out.control" "$operation/err.control" \
        "$operation/out.pipe" "$operation/err.pipe" "$operation/work.failure" ||
        refuse cleanup cleanup-failed
    exec 3<>"$operation/work.control" 4<>"$operation/out.control" 5<>"$operation/err.control" \
        9<>"$operation/work.failure"
    exec 7<"$operation/work.failure" # the duplex opener above holds the write end during setup
    # Bash can diagnose setpgid before start_guard runs. Redirect in the parent
    # before forking; each guard replaces FD 6 with its control pipe before exec.
    exec 6>&2 2>>"$root/guard.err" || refuse "$phase" guard-startup
    # Traps only queue cancellation. They cannot retire partially registered groups.
    set -m # give each async guard its own PGID (also on Bash 3.2)
    start_guard 4 out "$out" &
    reader_out=$!
    start_guard 5 err "$err" &
    reader_err=$!
    start_guard 3 work "$@" &
    work=$!
    exec 9>&-
    set +m
    exec 2>&6 6>&- || refuse "$phase" guard-startup
    end=$((SECONDS+seconds))
    while [ ! -f "$operation/work.status" ] || ! $guards_ready; do
        if [ -f "$operation/work.failed" ]; then break; fi
        if [ -e "$operation/overflow" ]; then bounded_limit=overflow; break; fi
        if [ -n "$pending_signal" ] || [ "$SECONDS" -ge "$deadline" ]; then break; fi
        if ! $guards_ready; then
            if [ -f "$operation/work.ready" ] && [ -f "$operation/out.ready" ] && [ -f "$operation/err.ready" ]; then
                guards_ready=true
                [ ! -f "$operation/work.status" ] || break
            elif guard_exited_before_ready work "$work" ||
                guard_exited_before_ready out "$reader_out" ||
                guard_exited_before_ready err "$reader_err"; then
                capture_error=guard-startup
                break
            fi
        fi
        if [ "$SECONDS" -ge "$end" ]; then bounded_limit=timeout; break; fi
        sleep 0.05
    done
    collect_operation || { groups_verified=false; refuse cleanup cleanup-failed; }
    [ -z "$capture_error" ] || refuse "$phase" "$capture_error"
    check_signal
    case "$bounded_limit" in overflow) return 125 ;; timeout) return 124 ;; esac
    if [ "$bounded_exit" = null ]; then
        capture_error=capture-failed
        refuse "$phase" "$capture_error"
    fi
    return "$bounded_exit"
}
one_object() {
    local size kept
    [ -f "$1" ] || return 1
    size="$(wc -c < "$1")"
    kept="$(tr -d '\000' < "$1" | wc -c)"
    [ "$size" = "$kept" ] || return 1
    jq -e -s 'length == 1 and (.[0] | type == "object")' "$1" >/dev/null
}
api() { # endpoint output
    bounded 120 "$2" "$root/api.err" gh api --hostname github.com "$1" || refuse binding host-unavailable
    one_object "$2" || refuse binding host-json
}
branch() {
    [[ "$1" != *[[:cntrl:]]* ]] && [ "$1" != HEAD ] &&
        git check-ref-format "refs/heads/$1" >/dev/null 2>&1
}
branch "$policy_ref" || refuse bootstrap invalid-policy-ref 2
policy_source="refs/heads/$policy_ref"
policy_tracking="refs/remotes/origin/$policy_ref"
policy_encoded="$(printf '%s' "$policy_ref" | jq -sRr @uri)"

# REST resources are singular, not lists: there is no pagination to silently truncate here.
# The native adapter owns complete review pagination.
read_bindings() {
    local prefix="$1" target_encoded
    api "repos/$repository" "$root/$prefix.repo"
    jq -e --arg repo "$repository" --arg rid "$GITHUB_REPOSITORY_ID" \
        '.full_name == $repo and (.id|tostring) == $rid' \
        "$root/$prefix.repo" >/dev/null || refuse binding repository
    jq -e --arg branch "$policy_ref" '.default_branch == $branch' \
        "$root/$prefix.repo" >/dev/null || refuse binding policy-ref-mismatch
    api "repos/$repository/pulls/$pr" "$root/$prefix.pr"
    jq -e --arg repo "$repository" --arg rid "$GITHUB_REPOSITORY_ID" --argjson pr "$pr" \
        '.number == $pr and .state == "open" and .merged_at == null and
         .base.repo.full_name == $repo and (.base.repo.id|tostring) == $rid and
         (.head.ref|type) == "string" and (.base.ref|type) == "string" and
         (.head.ref|test("[\u0000-\u001f\u007f]")|not) and
         (.base.ref|test("[\u0000-\u001f\u007f]")|not) and
         (.head.sha|test("^[0-9a-f]{40}$")) and
         (.head.repo.id|type) == "number" and .head.repo.id > 0 and
         (.head.repo.id|floor) == .head.repo.id' \
        "$root/$prefix.pr" >/dev/null || refuse binding pr
    target_branch="$(jq -r .base.ref "$root/$prefix.pr")"
    head_branch="$(jq -r .head.ref "$root/$prefix.pr")"
    head="$(jq -r .head.sha "$root/$prefix.pr")"
    if ! branch "$target_branch" || ! branch "$head_branch" || ! sha "$head"; then
        refuse binding ref
    fi
    target_encoded="$(printf '%s' "$target_branch" | jq -sRr @uri)"
    api "repos/$repository/git/ref/heads/$policy_encoded" "$root/$prefix.policy"
    api "repos/$repository/git/ref/heads/$target_encoded" "$root/$prefix.target"
    jq -e --arg ref "$policy_source" \
        '.ref == $ref and .object.type == "commit" and (.object.sha|test("^[0-9a-f]{40}$"))' \
        "$root/$prefix.policy" >/dev/null || refuse binding policy
    jq -e --arg ref "refs/heads/$target_branch" \
        '.ref == $ref and .object.type == "commit" and (.object.sha|test("^[0-9a-f]{40}$"))' \
        "$root/$prefix.target" >/dev/null || refuse binding target
    policy="$(jq -r .object.sha "$root/$prefix.policy")"
    target="$(jq -r .object.sha "$root/$prefix.target")"
    if ! sha "$policy" || ! sha "$target"; then refuse binding commit; fi
    # Compare identity/ref/object fields, not irrelevant mutable title/body or review metadata.
    jq -cn --arg policy_ref "$policy_source" --arg target "$target_branch" --arg head "$head" \
        --arg policy "$policy" --arg tip "$target" --slurpfile p "$root/$prefix.pr" \
        '[$policy_ref,$target,$head,$policy,$tip,$p[0].head.ref,$p[0].head.repo.id]' > "$root/$prefix.binding"
}
bind_pr() {
phase=binding
bounded 120 "$root/event" "$root/event.err" cat -- "$event" || refuse binding event-read
one_object "$root/event" || refuse binding event-json
jq -e --arg repo "$repository" --arg rid "$GITHUB_REPOSITORY_ID" --arg event "$GITHUB_EVENT_NAME" '
    (if $event == "pull_request" then
        (.action | IN("opened","reopened","synchronize","edited","ready_for_review","converted_to_draft")) and
        .number == .pull_request.number
     else
        (.action | IN("submitted","dismissed")) and
        (has("number") == false or .number == .pull_request.number)
     end) and
    (.pull_request.number | type == "number" and . > 0 and floor == .) and .repository.full_name == $repo and
    (.repository.id|tostring) == $rid and .pull_request.base.repo.full_name == $repo and
    (.pull_request.base.repo.id|tostring) == $rid and
    (.pull_request.head.ref|type) == "string" and (.pull_request.base.ref|type) == "string" and
    (.pull_request.head.ref|test("[\u0000-\u001f\u007f]")|not) and
    (.pull_request.base.ref|test("[\u0000-\u001f\u007f]")|not) and
    (.pull_request.head.sha|test("^[0-9a-f]{40}$")) and
    (.pull_request.base.sha|test("^[0-9a-f]{40}$"))
' "$root/event" >/dev/null || refuse binding event
pr="$(jq -r .pull_request.number "$root/event")"
[[ "$pr" =~ ^[1-9][0-9]*$ ]] || refuse binding pr
sha "$(jq -r .pull_request.base.sha "$root/event")" || refuse binding event-base
read_bindings before
jq -e --slurpfile p "$root/before.pr" '
    .pull_request.head.sha == $p[0].head.sha and .pull_request.head.ref == $p[0].head.ref and
    .pull_request.head.repo.id == $p[0].head.repo.id and .pull_request.base.ref == $p[0].base.ref
' "$root/event" >/dev/null || refuse binding event-mismatch
}

init_objects() {
git init -q --template="$root/template" "$objects" >/dev/null 2>"$root/git.err" || refuse fetch init
# No caller config/template, object store, alternates, hooks, attributes, worktree or remotes.
git -C "$objects" config core.hooksPath "$root/template"
git -C "$objects" config credential.helper ''
git -C "$objects" config protocol.allow never
git -C "$objects" config protocol.https.allow always
git -C "$objects" config http.followRedirects false
git -C "$objects" config fetch.recurseSubmodules false
git -C "$objects" config maintenance.auto false
git -C "$objects" config gc.auto 0
cat > "$root/askpass" <<'ASKPASS'
#!/bin/bash
case "$1" in
    *Username*) printf '%s\n' x-access-token ;;
    *Password*) printf '%s\n' "$GH_TOKEN" ;;
    *) exit 1 ;;
esac
ASKPASS
chmod 700 "$root/askpass"
export GIT_ASKPASS="$root/askpass"
}

fetch_pr() {
phase=fetch
init_objects
canonical="refs/remotes/origin/$target_branch"
bounded 120 "$root/fetch.out" "$root/fetch.err" git -C "$objects" fetch --no-tags --no-recurse-submodules \
    --no-auto-maintenance "$url" \
    "+refs/pull/$pr/head:refs/prdkit/head" \
    "+refs/heads/$target_branch:$canonical" \
    "+$policy_source:$policy_tracking" || refuse fetch acquisition
[ "$(git -C "$objects" rev-parse --verify --quiet "$policy_tracking")" = "$policy" ] ||
    refuse binding policy-commit-mismatch
[ "$(git -C "$objects" rev-parse refs/prdkit/head)" = "$head" ] &&
    [ "$(git -C "$objects" rev-parse "$canonical")" = "$target" ] || refuse binding fetched-commit
[ "$(git -C "$objects" rev-parse --is-shallow-repository)" = false ] &&
    [ ! -e "$objects/.git/objects/info/alternates" ] &&
    [ ! -e "$objects/.git/shallow" ] || refuse fetch incomplete
git -C "$objects" symbolic-ref refs/remotes/origin/HEAD "$policy_tracking"
# No URL/remote remains from which a native object read could implicitly acquire objects.
unset GIT_ASKPASS
rm "$root/askpass"
bounded 120 "$root/fsck.out" "$root/fsck.err" git -C "$objects" fsck --full --no-reflogs \
    "$head" "$target" "$policy" || refuse fetch incomplete
}

extract() {
    local file entry mode kind blob path
    for file in "$@"; do
        path=".prdkit/scripts/bash/$file"
        entry="$(git -C "$objects" ls-tree "$policy" -- "$path")" || return 1
        # Older trusted checkers may not have these modules.
        case "$file" in review_checks.py|review_check_map.py|review_path_policy.py|record_signals.py|manifest-host-lib.sh)
            if ! $queue && [ -z "$entry" ]; then continue; fi ;;
            spec_topology.py|multi_repo_github.py|review_onboarding.py|review_onboarding_github.py|\
            merge_queue.py|review_merge.py|review_merge_equivalence.py|review-owner-scope.sh|review-report.sh)
                [ -n "$entry" ] || continue ;;
        esac
        read -r mode kind blob path <<< "$entry"
        case "$mode:$kind:$path" in
            "100644:blob:.prdkit/scripts/bash/$file"|"100755:blob:.prdkit/scripts/bash/$file") ;;
            *) return 1 ;;
        esac
        git -C "$objects" cat-file blob "$blob" > "$root/trusted/$file" || return 1
    done
}
extract_manifest() {
    local entry mode kind blob path
    entry="$(git -C "$objects" ls-tree "$policy" -- .prdkit/.manifest)" || return 1
    if [ -n "$entry" ]; then
        read -r mode kind blob path <<< "$entry"
        case "$mode:$kind:$path" in 100644:blob:.prdkit/.manifest|100755:blob:.prdkit/.manifest) ;; *) return 1 ;; esac
        mkdir "$objects/.prdkit" &&
            git -C "$objects" cat-file blob "$blob" > "$objects/.prdkit/.manifest" || return 1
    fi
}
extract_onboarding() {
    local entry mode kind blob path size
    entry="$(git -C "$objects" ls-tree "$policy" -- .prdkit/memory/review-onboarding.json)" || return 1
    [ -n "$entry" ] || return 0
    read -r mode kind blob path <<< "$entry"
    case "$mode:$kind:$path" in
        100644:blob:.prdkit/memory/review-onboarding.json|100755:blob:.prdkit/memory/review-onboarding.json) ;;
        *) return 1 ;;
    esac
    size="$(git -C "$objects" cat-file -s "$blob")" || return 1
    [[ "$size" =~ ^[0-9]{1,7}$ ]] && [ "$size" -lt 4194304 ] || return 1
    git -C "$objects" cat-file blob "$blob" > "$root/onboarding" &&
        extract review_onboarding.py review_onboarding_github.py
}
extract_review_closure() {
    extract check-review.sh common.sh spec-lib.sh spec-navigation-lib.sh review-policy-lib.sh \
        github-reviews-lib.sh review_checks.py review_check_map.py review_path_policy.py record_signals.py \
        manifest-host-lib.sh spec_topology.py multi_repo_github.py merge_queue.py \
        review_merge.py review_merge_equivalence.py &&
        extract_manifest && extract_onboarding
}
extract_closure() {
    if $queue; then "$@"; return; fi
    bounded 120 "$root/extract.out" "$root/extract.err" /bin/bash --noprofile --norc -euc \
        "$(declare -f extract extract_manifest extract_onboarding extract_review_closure)"$'\n''queue=false; objects="$1"; policy="$2"; root="$3"; shift 3; "$@"' \
        _ "$objects" "$policy" "$root" "$@"
}
setup_policy() {
phase=extract
extract_closure extract_review_closure || refuse extract closure
# Source only enumerated, policy-bound native parsers; never adjacent caller files.
source "$root/trusted/common.sh"
source "$root/trusted/spec-lib.sh"
topology=""
if [ -f "$root/trusted/manifest-host-lib.sh" ]; then
    source "$root/trusted/manifest-host-lib.sh"
    if ! selected_host="$(install_manifest_host "$objects/.prdkit/.manifest" 2>&1)"; then
        policy_error="$selected_host"
        refuse binding invalid-policy
    fi
    if declare -F install_manifest_spec_root >/dev/null; then
        if ! topology="$(install_manifest_spec_root "$objects/.prdkit/.manifest" "$selected_host" 2>&1)"; then
            policy_error="$topology"
            refuse binding invalid-policy
        fi
    fi
    if [ "$selected_host" != github ]; then
        policy_error='Trusted Product-Kit policy selects host: none; the GitHub launcher requires host: github.'
        refuse binding invalid-policy
    fi
elif [ -f "$objects/.prdkit/.manifest" ]; then
    # Legacy closures can proceed only when P contains no explicit host selection.
    # This is a presence check; only the trusted reader can interpret a selection.
    if LC_ALL=C grep -E '^[[:space:]]*host([[:space:]:=]|$)' "$objects/.prdkit/.manifest" >/dev/null; then
        policy_error='Trusted Product-Kit policy has a host header but no trusted manifest reader.'
        refuse binding invalid-policy
    elif [ "$?" -ne 1 ]; then refuse binding invalid-policy; fi
fi
if [ -z "$topology" ] && [ -f "$objects/.prdkit/.manifest" ] &&
    ! declare -F install_manifest_spec_root >/dev/null; then
    if LC_ALL=C grep -E '^[[:space:]]*spec-root([[:space:]:=]|$)' "$objects/.prdkit/.manifest" >/dev/null; then
        policy_error='Trusted Product-Kit policy has a spec-root header but no trusted topology reader.'
        refuse extract closure
    elif [ "$?" -ne 1 ]; then refuse extract closure; fi
fi
if [ -n "$topology" ]; then
    if [ ! -f "$root/trusted/spec_topology.py" ] || [ ! -f "$root/trusted/multi_repo_github.py" ] ||
        ! extract_closure extract bounds.sh; then
        refuse extract closure
    fi
fi
if ! spec_trusted_refs "$objects" --policy-errors "$root/policy-error" > "$root/approved"; then
    # Only the trusted reader's line-numbered message, never raw tool stderr.
    [ ! -s "$root/policy-error" ] || policy_error="$(cat "$root/policy-error")"
    refuse binding invalid-policy
fi
grep -qxF "$canonical" "$root/approved" || refuse binding unapproved-target

path_policy_route() ( # the frozen policy workspace; print active or absent
    set -o pipefail
    source "$root/trusted/review-policy-lib.sh" || return 1
    mkdir "$root/path-routing" || return 1
    if declare -F review_path_config >/dev/null; then
        review_path_config "$objects" "$policy" "$root/path-routing" || return 1
    elif $queue; then
        return 2
    else
        # Before the native router existed, only an absent policy is supported.
        # The trusted section reader still owns section boundaries and validation.
        local blob spaces_awk='function spaces(s) { return s }'
        blob="$(_spec_regular_blob_at "$objects" "$policy" .prdkit/memory/config.md)" || return 1
        : > "$root/path-routing/path-lines" || return 1
        if [ -n "$blob" ]; then
            _spec_history_git "$objects" cat-file blob "$blob" |
                LC_ALL=C tr -d '\000' | spec_review_config_section |
                LC_ALL=C awk "${SPEC_REVIEW_SPACES_AWK:-$spaces_awk}"'
                    {
                        s=tolower(spaces($0)); gsub(/`/,"",s)
                        sub(/^[[:space:]]*([-+*][[:space:]]*|[0-9]+[.)][[:space:]]*)/, "", s)
                        sub(/^[[:space:]*_]+/, "", s)
                        if (s ~ /^review-path-policy[[:space:]*_]*([:=]|$)/) print NR
                    }' > "$root/path-routing/path-lines" || return 1
        fi
    fi
    if [ -s "$root/path-routing/path-lines" ]; then printf 'active\n'; else printf 'absent\n'; fi
)
path_route="$(path_policy_route 2> "$root/path-route.err")" || {
    route_status=$?
    if $queue && [ "$route_status" -eq 2 ]; then refuse extract closure; fi
    refuse binding invalid-policy
}
path_policy=false
case "$path_route" in
    active)
        path_policy=true
        if [ ! -f "$root/trusted/review_path_policy.py" ] || [ ! -f "$root/trusted/review_check_map.py" ]; then
            policy_error='Trusted review-path-policy requires upgraded Product-Kit review_path_policy.py and review_check_map.py.'
            refuse extract closure
        fi ;;
    absent) ;;
    *) refuse binding invalid-policy ;;
esac
}

# With a spec topology, one unindented `Change: org/repo:<number-or-coded-id>` line selects an
# external carrier. The trusted reader parses the body already read with the receiving credential.
carrier_declaration() { # before|after; sets declared to none or external <locator>
    declared=none
    [ -n "$topology" ] || return 0
    # Without Python 3.11+ the native topology gate refuses and names the runtime it needs.
    bounded 60 "$root/$1.python" "$root/$1.python.err" python3 -I -B \
        -c 'import sys; sys.exit(sys.version_info < (3, 11))' || return 0
    bounded 60 "$root/$1.carrier" "$root/$1.carrier.err" python3 -I -B -X utf8 \
        "$root/trusted/spec_topology.py" selector "$root/$1.pr" "$repository" "$pr" "$head" ||
        refuse select carrier-declaration
    declared="$(cat "$root/$1.carrier")"
    case "$declared" in none|external\ *) ;; *) refuse select carrier-declaration ;; esac
}
select_pr() {
phase=select
carrier_declaration before
if bounded 120 "$root/selected" "$root/select.err" /bin/bash --noprofile --norc -euc \
    "$(declare -f select_carrier capture_file sha is_change_id)"$'\n'\
'objects="$1"; root="$2"; target="$3"; head="$4"; head_branch="$5"; topology="$6"; set -o pipefail; select_carrier "$7"' \
    _ "$objects" "$root" "$target" "$head" "$head_branch" "$topology" "$trusted_dir"; then
    [ "$declared" = none ] || refuse select competing-carrier
elif [ "$declared" = none ] || [ -n "$bounded_limit" ]; then refuse select assignment
else
    # No local record carries this PR; the merge base still binds the receiving range.
    [ -s "$root/selected-start" ] || refuse select assignment
    printf '%s\n' "${declared#external }" > "$root/selected"
fi
selected="$(cat "$root/selected")"
if [ "$declared" = none ]; then is_change_id "$selected" || refuse select assignment
else [ "$selected" = "${declared#external }" ] || refuse select assignment; fi
}

native_arguments() {
    native_args=("$root/trusted/check-review.sh" --json --diagnostics --repo "$objects"
        --base "$canonical" --head "$head" --pr "https://github.com/$repository/pull/$pr" "$selected")
}

native_pr() {
local scope_supported=false
phase=native
if [ -n "$topology" ]; then
    export PRDKIT_CROSS_REPO_READ_TOKEN="$cross_repo_read_token"
fi
native_arguments
if $owner_scope && [ -f "$root/trusted/review-owner-scope.sh" ] && [ -f "$root/trusted/review-report.sh" ]; then
    scope_supported=true
    native_args+=(--owner-scope)
fi
if bounded 180 "$root/native.json" "$root/native.err" /bin/bash --noprofile --norc "${native_args[@]}"; then
    : # Keep the observed command exit, distinct from timeout/capture classification.
fi
unset PRDKIT_CROSS_REPO_READ_TOKEN
native_exit="$bounded_exit"
check_signal
if one_object "$root/native.json"; then native="$(cat "$root/native.json")"
elif [ -z "$bounded_limit" ]; then refuse native invalid-json; fi
case "$bounded_limit" in
    overflow) refuse native capture-limit ;;
    timeout) refuse native execution-limit ;;
esac
check_signal
validate_native
# Validate the unmodified native verdict first. Old trusted checkers know
# structural delegation but cannot attest owner scope, even on a passing PR.
if $owner_scope && { ! $scope_supported || ! jq -e '.owner_decision.advisory == true' "$native_file" >/dev/null; }; then
    native="$(jq -c '.owner_decision={advisory:true,status:"unproven",reason:"upgrade-trusted-owner-scope"}' "$native_file")"
fi
}

producer_arguments() {
    [ -f "$launcher_dir/review_producers.py" ] && [ ! -L "$launcher_dir/review_producers.py" ] || return 1
    producer_args=(python3 -I -B -X utf8 "$launcher_dir/review_producers.py"
        "$root" "$repository" "$GITHUB_REPOSITORY_ID" "$@")
}

producers_pr() {
    [ -f "$root/onboarding" ] && [ "$native_exit" -eq 0 ] || return 0
    producer_arguments "$policy_ref" "$policy" "refs/heads/$target_branch" "$target" "$head" \
        head "$root/before.pr" || refuse native producer-runtime
    if bounded 180 "$root/producers.json" "$root/producers.err" "${producer_args[@]}"; then
        :
    fi
    if [ -s "$root/producers.json" ]; then
        one_object "$root/producers.json" || refuse native producer-proof
        producer_field=",\"producers\":$(cat "$root/producers.json")"
    fi
    [ "$bounded_exit" -eq 0 ] || refuse native producer-proof
}

validate_native() {
    local close_id_pattern='\A(?:[0-9]{3,}-[a-z0-9]+(?:-[a-z0-9]+)*|[a-z0-9]+(?:-[a-z0-9]+)*-(?=[a-z0-9]*[0-9])(?=[a-z0-9]*[a-z])[0-9a-hjkmnp-tv-z]{2,6})\z'
jq -e '
    (.problems|type) == "array" and (.authority|type) == "string" and
    (.result == "pass" or .result == "fail" or .result == "preview")
' "$native_file" >/dev/null || refuse native result-shape
if [ "$native_exit" -eq 0 ]; then
    # Previously installed checkers bind policy_at but do not emit policy_ref.
    jq -e --arg id "$selected" --arg pr "https://github.com/$repository/pull/$pr" \
        --arg h "$head" --arg ref "$canonical" --arg p "$policy" --arg t "$target" \
        --arg policy_ref "$policy_tracking" --argjson path_policy "$path_policy" '
        def tier: IN("T0","T1","T2","T3");
        def oid: type=="string" and test("^[0-9a-f]{40}\\z");
        def path_reason: (.glob|type=="string" and length>0) and (.path|type=="string" and length>0);
        .result == "pass" and .authority == "host" and .problems == [] and .change == $id and
        .pr == $pr and .head == $h and .pr_head == $h and .head_is_pr_head == true and
        .base == $ref and .base_trusted == true and .policy_at == $p and
        .diagnostics.head == $h and .diagnostics.base_ref == $ref and .diagnostics.base_at == $t and
        .diagnostics.policy_at == $p and
        (.diagnostics | (has("policy_ref") | not) or .policy_ref == $policy_ref) and
        .blocking == [] and (.reviews | type == "array") and
        all(.reviews[]; (.reviewer|type=="number" and .>0 and floor==.) and (.role|IN("publisher","owner"))) and
        ([.reviews[].reviewer] | length == (unique|length)) and
        (if has("areas") then
            .reviews as $reviews | .tier as $tier |
            (.areas|type=="array" and length>0) and
            all(.areas[]; . as $a |
                (.area|type=="string") and
                ((.reviewer==null and .review==null) or
                 ((.review|type=="string") and any($reviews[]; .role=="publisher" and
                     .reviewer==$a.reviewer and .review==$a.review)))) and
            ($tier=="T0" or any(.areas[]; .review!=null and ($tier!="T3" or .area=="design")))
         else true end) and
        (if $path_policy then
            .tier as $tier | .reviews as $reviews | has("areas") as $mapped | .review_path_policy |
            .status == "evaluated" and (.declared_tier|tier) and .effective_tier == $tier and
            (.floor.tier|tier) and (.floor.sources|type=="array") and
            ([.floor.tier,.declared_tier]|max == $tier) and
            .errors == [] and (.warnings|type=="array") and
            .issuer_policy == {state:"configured",entries:[]} and
            (.required_lenses|type=="array") and
            (if $mapped and $tier=="T3" then any(.required_lenses[];
                .lens=="design" and any(.reasons[]; .kind=="builtin-tier"))
             else true end) and
            ([.required_lenses[].lens] | length == (unique|length)) and
            all(.required_lenses[];
                .lens as $lens | .approval as $a |
                all(.reasons[]; .kind=="builtin-tier") as $builtin_only |
                (.lens|type=="string" and test("^[a-z0-9][a-z0-9_.-]*\\z")) and
                .state=="satisfied" and
                (.reasons|type=="array" and length>0) and
                all(.reasons[]; (.kind=="path" and path_reason) or
                    (.kind=="tier" and .tier==$tier) or (.kind|IN("carrier","close") and (.detail|type=="string")) or
                    (.kind=="builtin-tier" and .tier=="T3" and $tier=="T3" and $lens=="design")) and
                ($a.review|type=="string" and test("^[1-9][0-9]*\\z")) and
                ($a.given_on|oid) and
                (($a.kind=="exact-head" and $a.given_on==$h) or
                 ($builtin_only and ($a.kind|IN("close-parent","diff-carry")) and $a.given_on!=$h)) and
                any($reviews[]; .role=="publisher" and .reviewer==$a.reviewer and .review==$a.review))
         else true end) and
        (.tier == "T0" or
         ((.tier | IN("T1","T2","T3")) and any(.reviews[]; .role=="publisher") and
          (.tier != "T3" or any(.reviews[]; .role=="owner"))))
    ' "$native_file" >/dev/null || refuse native inconsistent-result
    if [ -n "$topology" ]; then
        # A ride-along close is checked against live PR state the merge queue cannot rebind.
        if $queue && jq -e '.multi_repo | has("closes")' "$native_file" >/dev/null; then
            refuse native ride-along-close
        fi
        start="$(cat "$root/selected-start")" || refuse native inconsistent-result
        sha "$start" || refuse native inconsistent-result
        carrier="${declared:-none}"; carrier="${carrier#none}"
        jq -e --arg selector "$topology" --arg repo "$repository" --arg p "$policy" --arg ref "$policy_source" \
            --argjson local_id "$GITHUB_REPOSITORY_ID" --arg h "$head" --arg s "$start" \
            --arg carrier "${carrier#external }" --argjson pr "$pr" --arg close_id "$close_id_pattern" '
            .multi_repo |
            .status == "verified" and
            (if has("closes") then $carrier == "" and
                (.closes | type == "array" and length > 0 and all(.[];
                    (.change | type == "string" and test($close_id)) and
                    .record == "specs/changes/\(.change).md" and (.tier | IN("T0","T1","T2","T3")) and
                    (.commit | type == "string" and test("^[0-9a-f]{40}\\z")) and
                    (.prs | type == "array" and length > 0 and
                        all(.[]; .state | IN("merged","dropped")))))
             else true end) and
            (if $carrier == "" then has("carrier") | not
             else .carrier.locator == $carrier and .carrier.receiving.repository == $repo and
                .carrier.receiving.pr == $pr and (.carrier.tier | IN("T0","T1","T2","T3")) and
                (.carrier.source.sha | type == "string" and test("^[0-9a-f]{40}\\z"))
             end) and
            .local == {repository:$repo, head:$h, start:$s} and
            (.bounds | (.baseline | type == "string" and startswith("Bounds for ")) and
                        (.candidate | type == "string" and startswith("Bounds for "))) and
            (.scope | type == "array" and . == unique and
                all(.[]; type == "string" and test("^(P[0-9]+(\\.[0-9]+){0,2}|J-[0-9]{2,})\\z"))) and
            (.scope as $scope | .owned_scope | type == "array" and . == unique and
                all(.[]; . as $id | ($scope|index($id)) != null)) and
            (if $selector == "self" then
                .mode == "root" and .root == {repository:$repo, ref:$ref, sha:$p}
             else
                .mode == "linked" and (.root.repository | ascii_downcase) == ($selector | ascii_downcase) and
                (.root.id | type == "number" and . > 0 and . != $local_id and floor == .) and
                (.root.ref | type == "string" and test("^refs/heads/[^\\x00-\\x20\\x7f]+\\z")) and
                (.root.sha | type == "string" and test("^[0-9a-f]{40}\\z"))
             end)
        ' "$native_file" >/dev/null || refuse native inconsistent-result
    fi
else
    jq -e --argjson rc "$native_exit" '
        (.result == "fail" and .authority == "host" and (.problems|length) > 0 and $rc == 1) or
        (.result == "preview" and .authority != "host" and
            (($rc == 1) or ($rc == 3 and .problems == [])))
    ' "$native_file" >/dev/null || refuse native inconsistent-result
fi
}

objects="$root/objects"
trusted_dir="$root/trusted"
url="https://github.com/$repository.git"
native_file="$root/native.json"

if $queue; then
    # This private worker contains only functions from the registered launcher.
    # Its children stay in the Python operation's supervised process group.
    {
        printf 'trusted_dir=%q\n' "$trusted_dir"
        printf 'launcher_dir=%q\n' "$launcher_dir"
        declare -f init_objects setup_policy extract extract_manifest extract_onboarding extract_review_closure extract_closure \
            sha branch jq capture_file select_carrier native_arguments validate_native producer_arguments
        cat <<'QUEUE_WORKER'
set -euo pipefail
queue=true
refuse() { printf '%s %s\n' "$1" "$2" > "$worker_refusal"; exit "${3:-1}"; }
action="$1"; root="$2"; repository="$3"; shift 3
objects="$root/objects"
worker_refusal="$root/worker-refusal"
case "$action" in
    init) init_objects ;;
    policy)
        policy="$1"; canonical="$2"; setup_policy
        printf '%s\n%s\n' "$path_policy" "$topology" ;;
    select)
        target="$1"; head="$2"; head_branch="$3"; topology="$4"; root="$5"
        source "$trusted_dir/common.sh"
        if [ -n "$topology" ]; then
            # External carriers are not queue members yet: refuse any Change: declaration.
            declared="$(python3 -I -B -X utf8 "$trusted_dir/spec_topology.py" selector \
                "$6" "$repository" "$7" "$head")" || refuse select assignment
            [ "$declared" = none ] || refuse select external-carrier
        fi
        select_carrier "$trusted_dir" ;;
    native|validate)
        canonical="$1"; head="$2"; pr="$3"; selected="$4"; topology="$5"; shift 5
        if [ "$action" = native ]; then
            native_arguments
            exec /bin/bash --noprofile --norc "${native_args[@]}"
        else
            policy="$1"; policy_source="$2"; policy_tracking="$3"; target="$4"; path_policy="$5"
            native_exit="$6"; native_file="$7"; root="$8"
            validate_native
        fi ;;
    producers)
        producer_arguments "$@" || refuse native producer-runtime
        exec "${producer_args[@]}" ;;
    *) exit 1 ;;
esac
QUEUE_WORKER
    } > "$root/queue-worker"
    phase=bootstrap
    [ -f "$launcher_dir/merge_queue.py" ] && [ ! -L "$launcher_dir/merge_queue.py" ] ||
        refuse bootstrap queue-runtime
    bounded 120 "$root/python.out" "$root/python.err" python3 -I -B \
        -c 'import sys; sys.exit(sys.version_info < (3, 11))' || refuse bootstrap queue-runtime
    phase=binding
    export PRDKIT_CROSS_REPO_READ_TOKEN="$cross_repo_read_token"
    if bounded 600 "$root/queue.out" "$root/queue.err" python3 -I -B "$launcher_dir/merge_queue.py" \
        "$root" "$repository" "$policy_ref" "$event" "$((deadline-SECONDS))"; then
        :
    fi
    unset PRDKIT_CROSS_REPO_READ_TOKEN
    case "$bounded_limit" in
        timeout) refuse binding overall-timeout ;;
        overflow) refuse binding capture-limit ;;
    esac
    read -r queue_result queue_stage queue_code < "$root/queue.out" || refuse bootstrap queue-runtime
    case "$queue_result:$bounded_exit" in
        complete:0|complete:1) transport=complete; status="$bounded_exit"; exit "$status" ;;
        refused:1) refuse "$queue_stage" "$queue_code" ;;
        *) refuse bootstrap queue-runtime ;;
    esac
fi

bind_pr
fetch_pr
setup_policy
if $owner_scope; then extract_closure extract review-owner-scope.sh review-report.sh || refuse extract closure; fi
select_pr
native_pr
producers_pr
phase=binding
read_bindings after
cmp -s "$root/before.binding" "$root/after.binding" || refuse binding context-moved
before_declared="$declared"
carrier_declaration after
[ "$declared" = "$before_declared" ] || refuse binding context-moved
transport=complete; status=1
[ "$native_exit" -ne 0 ] || status=0
exit "$status"
