#!/usr/bin/env bash
# Shared installation selector. Source common.sh first.

install_manifest_value() { # file key [optional or present (exit 3 when absent)]
    LC_ALL=C awk -v key="$2" -v optional="${3:-}" '
        BEGIN { prefix = key ": "; spelling = "^[[:space:]]*" key "([[:space:]]|:|=|$)" }
        index($0, prefix) == 1 { count++; value = substr($0, length(prefix)+1); next }
        optional && $0 ~ spelling { bad = 1 }
        key == "spec-root" && tolower($0) ~ spelling { bad = 1 }
        END {
            if (optional == "present") exit ((bad || count) ? 0 : 3)
            if (optional && !bad && !count) exit 0
            if (bad || count != 1 || value == "") exit 1
            print value
        }' "$1"
}

install_host_validate() {
    case "$1" in github|none) return 0 ;; esac
    printf 'Unsupported Product-Kit host %q. Supported values: none, github. To request another adapter: https://github.com/pevyhlas/product-kit/issues\n' "$1" >&2
    return 1
}

install_manifest_host() { # manifest path; missing is the legacy GitHub install
    local host
    # The source driver uses the offline lifecycle, including status and allocation.
    # Its checkout must never acquire a consumer manifest.
    if [ -n "${dev_root:-}" ] && [ "$1" = "$dev_root/.prdkit/.manifest" ] && kit_source_mode "$dev_root"; then
        [ ! -e "$1" ] && [ ! -L "$1" ] || return 1
        printf 'none\n'
        return 0
    fi
    if [ ! -e "$1" ] && [ ! -L "$1" ]; then
        printf 'github\n'
        return 0
    fi
    if ! [ -f "$1" ] || ! review_file_without_nul "$1" ||
        ! host="$(install_manifest_value "$1" host optional)"; then
        install_host_validate 'invalid host header'
        return 1
    fi
    if [ -n "$host" ] && ! verify_lf_file "$1"; then
        install_host_validate 'invalid host header'
        return 1
    fi
    install_host_validate "${host:-github}" && printf '%s\n' "${host:-github}"
}

install_spec_root_validate() {
    local LC_ALL=C owner="${1%/*}" repo="${1#*/}"
    case "$1" in self) return 0 ;; esac
    [[ "$1" == */* && "$owner" =~ ^[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?$ &&
        "$repo" =~ ^[A-Za-z0-9_.-]+$ && "${#owner}" -le 39 && "${#repo}" -le 100 ]] || return 1
    case "$repo" in .|..|*.[gG][iI][tT]) return 1 ;; esac
}

install_manifest_spec_root() { # manifest path, [known host], [state or probe]
    local value host="${2:-}" mode="${3:-}"
    # Only topology reads add validation here. Callers with a legacy host or
    # installation check still run that check in its original place.
    if ! [ -f "$1" ] || ! [ -r "$1" ]; then
        [ "$mode" != probe ]
        return
    fi
    if install_manifest_value "$1" spec-root present 2>/dev/null; then
        # Help and option parsing only need to know whether a selector was attempted.
        [ "$mode" != probe ] || return 0
        if verify_lf_file "$1" && LC_ALL=C iconv -f UTF-8 -t UTF-8 "$1" >/dev/null 2>&1 &&
            value="$(install_manifest_value "$1" spec-root optional)" &&
            { install_spec_root_validate "$value" || { [ "$mode" = state ] && [ "$value" = none ]; }; }; then
            if [ "$value" != none ]; then
                [ -n "$host" ] || host="$(install_manifest_host "$1")" || return 1
                [ "$host" = github ] || { install_spec_root_host_error; return 1; }
            fi
            printf '%s\n' "$value"
            return
        fi
    elif [ "$?" -eq 3 ]; then
        [ "$mode" != probe ]
        return
    fi
    [ "$mode" != probe ] || return 1
    printf 'Invalid spec-root header: expected a unique spec-root: self or spec-root: owner/repo.\n' >&2
    return 1
}

install_spec_root_host_error() {
    # shellcheck disable=SC2016 # Literal Markdown code spans.
    printf '%s\n' 'Multi-repository spec mode requires `host: github`; remove `spec-root` to use the offline single-repository lifecycle.' >&2
}

install_manifest_writer_host() {
    local host
    host="$(install_manifest_host "$1")" || return 1
    if [ "$host" = none ]; then
        install_manifest_spec_root "$1" "$host" >/dev/null || return 1
    fi
    printf '%s\n' "$host"
}

install_spec_root_at() ( # checkout, trusted commit; requires spec-lib.sh
    set -o pipefail
    local path=.prdkit/.manifest entry mode kind blob resolved manifest value
    export GIT_NO_REPLACE_OBJECTS=1 GIT_NO_LAZY_FETCH=1 GIT_ALLOW_PROTOCOL=""
    entry="$(verify_lines _spec_history_git "$1" ls-tree "$2" -- ":(literal)$path")" || return 1
    [ -n "$entry" ] || return 0
    read -r mode kind blob _ <<< "$entry"
    case "$mode:$kind" in
        100644:blob|100755:blob) ;;
        120000:blob)
            # Inspect only the target in this commit. A symlink can be a
            # standalone manifest, but cannot supply an opted-in selector.
            resolved="$(printf '%s:%s\n' "$2" "$path" |
                _spec_history_git "$1" cat-file --batch-check='%(objecttype) %(objectname)' --follow-symlinks |
                sed -n '1p')" || return 1
            case "$resolved" in
                'blob '*) blob="${resolved#blob }" ;;
                'tree '*|'commit '*|'symlink '*|'dangling '*|'loop '*|'notdir '*) return 0 ;;
                *) return 1 ;;
            esac ;;
        040000:tree|160000:commit) return 0 ;;
        *) return 1 ;;
    esac
    manifest="$(mktemp)" || return 1
    trap 'rm -f "$manifest"' EXIT
    _spec_history_git "$1" cat-file blob "$blob" > "$manifest" || return 1
    value="$(install_manifest_spec_root "$manifest")" || return 1
    [ -n "$value" ] || return 0
    if [ "$mode" = 120000 ]; then
        printf '%s at %s: expected a regular file\n' "$path" "$2" >&2
        return 1
    fi
    printf '%s\n' "$value"
)
