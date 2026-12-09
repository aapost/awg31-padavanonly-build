#!/usr/bin/env bash
# Remove only the installed feed links for the three unrelated LuCI recipes
# implicated in the actual v0.2 Kconfig log. Never modify feed sources.
set -Eeuo pipefail
ROOT=$(realpath "$1")
REPORT=$2
: > "$REPORT"
for pkg in luci-app-homeproxy luci-app-ipsec-vpnd luci-app-passwall; do
    p="$ROOT/package/feeds/luci/$pkg"
    if [[ -L "$p" ]]; then
        target=$(readlink -f -- "$p")
        [[ "$target" == "$ROOT/feeds/luci/"* && -f "$target/Makefile" ]] || {
            echo "Unexpected feed link: $p -> $target" | tee -a "$REPORT" >&2
            exit 1
        }
        printf 'isolated %s -> %s\n' "$pkg" "$target" | tee -a "$REPORT"
        rm -- "$p"
    elif [[ -e "$p" ]]; then
        echo "Refusing to remove non-symlink: $p" | tee -a "$REPORT" >&2
        exit 1
    else
        printf 'not installed: %s\n' "$pkg" | tee -a "$REPORT"
    fi
done
