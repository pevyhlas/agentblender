#!/usr/bin/env bash
# Python is optional and only used by the review evidence helpers.
pr_facts_python() {
    local tool="$1" script="$2"
    shift 2
    local dir
    dir="$(CDPATH='' cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)" || exit 2
    if ! python3 -I -B -c 'import sys; sys.exit(sys.version_info < (3, 11))' 2>/dev/null; then
        printf '%s.sh: install Python 3.11 or newer\n' "$tool" >&2
        exit 2
    fi
    exec python3 -I -B -X utf8 "$dir/$script" "$@"
}

pr_facts_exec() {
    local dir root host
    dir="$(CDPATH='' cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)" || exit 2
    source "$dir/common.sh"
    source "$dir/manifest-host-lib.sh"
    root="$(git -C "$dir" rev-parse --show-toplevel 2>/dev/null || true)"
    host="$(install_manifest_host "${root:-$dir}/.prdkit/.manifest")" || exit 2
    if [ "$host" = none ]; then
        printf '%s.sh: unavailable when Product-Kit host is none\n' "$1" >&2
        exit 2
    fi
    pr_facts_python "$1" pr-facts.py "$@"
}
