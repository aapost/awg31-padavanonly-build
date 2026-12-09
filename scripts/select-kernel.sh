#!/usr/bin/env bash
# Called with the OpenWrt source root and diagnostics directory.
set -Eeuo pipefail
SRC=$(realpath "$1")
OUT=$(realpath "$2")
cd "$SRC"
mkdir -p "$OUT"
{
    echo 'All Linux 6.6.95 directories (including toolchain):'
    find build_dir -type d -name linux-6.6.95 -print
} > "$OUT/kernel-tree-selection.log"
# The exact target path is observed in the successful v0.3 build log.
K="$SRC/build_dir/target-aarch64_cortex-a53_musl/linux-mediatek_filogic/linux-6.6.95"
printf 'Expected target kernel: %s\n' "$K" >> "$OUT/kernel-tree-selection.log"
if [[ ! -d "$K" ]]; then
    echo 'Expected target kernel directory missing' | tee -a "$OUT/kernel-tree-selection.log" >&2
    exit 1
fi
missing=0
copy_required() {
    local src=$1 dest=$2
    if [[ -s "$K/$src" ]]; then
        cp -- "$K/$src" "$OUT/$dest"
        printf 'OK %s -> %s\n' "$src" "$dest" >> "$OUT/kernel-tree-selection.log"
    else
        printf 'MISSING %s\n' "$src" >> "$OUT/kernel-tree-selection.log"
        missing=1
    fi
}
copy_required .config kernel.config
copy_required .config.set kernel.config.set
copy_required .vermagic kernel.vermagic
copy_required Module.symvers Module.symvers
copy_required drivers/net/wireguard/wireguard.ko reference-build-wireguard.ko
if [[ -f "$K/.config.native-before-reference" ]]; then
    cp -- "$K/.config.native-before-reference" "$OUT/kernel-native-before-reference.config"
fi
if (( missing )); then
    echo 'Target kernel outputs incomplete; inspect kernel-tree-selection.log' >&2
    exit 1
fi
if ! grep -Eq '^[0-9a-f]{32}$' "$OUT/kernel.vermagic"; then
    echo 'Unexpected kernel .vermagic format' | tee -a "$OUT/kernel-tree-selection.log" >&2
    exit 1
fi
# Independent check of the actual OpenWrt ABI formula seen in v0.3.
actual=$(grep '=[ym]' "$OUT/kernel.config.set" | LC_ALL=C sort | md5sum | cut -d ' ' -f1)
printf 'Computed ABI from .config.set: %s\n' "$actual" >> "$OUT/kernel-tree-selection.log"
if [[ $actual != "$(cat "$OUT/kernel.vermagic")" ]]; then
    echo 'Computed ABI differs from stored .vermagic; inspect diagnostics' | tee -a "$OUT/kernel-tree-selection.log" >&2
    exit 1
fi
printf '%s\n' "$K"
