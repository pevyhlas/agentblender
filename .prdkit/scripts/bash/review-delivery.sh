#!/usr/bin/env bash
# Route trusted GitHub review refresh and explicit direct landing.
dir="$(CDPATH='' cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)" || exit 2
source "$dir/pr-facts-runtime.sh" || exit 2
pr_facts_python review-delivery review_delivery.py "$BASH" "$@"
