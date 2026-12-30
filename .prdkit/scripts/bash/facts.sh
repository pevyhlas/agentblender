#!/usr/bin/env bash
set -euo pipefail
dir="$(CDPATH='' cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)" || exit 2
source "$dir/common.sh"
source "$dir/manifest-host-lib.sh"
source "$dir/pr-facts-runtime.sh"
root="$(git -C "$dir" rev-parse --show-toplevel 2>/dev/null || true)"
PRDKIT_FACTS_HOST="$(install_manifest_writer_host "${root:-$dir}/.prdkit/.manifest")" || exit 2
PRDKIT_FACTS_LOCAL_TIP=""
if [ "$PRDKIT_FACTS_HOST" = none ]; then
    source "$dir/spec-lib.sh"
    spec_objects_local "$root" ||
        { echo 'facts.sh: local Git cannot read missing objects offline' >&2; exit 2; }
    if binding="$(spec_local_integration "$root" 2>/dev/null)"; then
        PRDKIT_FACTS_LOCAL_TIP="${binding#*$'\t'}"
    fi
fi
export PRDKIT_FACTS_HOST PRDKIT_FACTS_LOCAL_TIP
pr_facts_python facts facts.py "$@"
