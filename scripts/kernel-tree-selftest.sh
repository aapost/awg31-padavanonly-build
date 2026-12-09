#!/usr/bin/env bash
set -Eeuo pipefail
HERE=$(cd -- "$(dirname -- "$0")" && pwd)
D=$(mktemp -d)
trap 'rm -rf "$D"' EXIT
SRC="$D/src"
OUT="$D/output"
T="$SRC/build_dir/target-aarch64_cortex-a53_musl/linux-mediatek_filogic/linux-6.6.95"
C="$SRC/build_dir/toolchain-aarch64_cortex-a53_gcc-13.3.0_musl/linux-6.6.95"
mkdir -p "$T/drivers/net/wireguard" "$C" "$OUT"
printf 'CONFIG_MODULES=y\nCONFIG_WIREGUARD=m\n' > "$T/.config.set"
cp "$T/.config.set" "$T/.config"
grep '=[ym]' "$T/.config.set" | LC_ALL=C sort | md5sum | cut -d ' ' -f1 > "$T/.vermagic"
printf 'fixture symvers\n' > "$T/Module.symvers"
printf 'fixture module\n' > "$T/drivers/net/wireguard/wireguard.ko"
# Toolchain deliberately has identically named kernel directory and different config.
printf 'CONFIG_TOOLCHAIN=y\n' > "$C/.config"
[[ $(bash "$HERE/select-kernel.sh" "$SRC" "$OUT") == "$T" ]]
cmp "$OUT/kernel.config" "$T/.config"
cmp "$OUT/reference-build-wireguard.ko" "$T/drivers/net/wireguard/wireguard.ko"
grep -q 'toolchain-aarch64' "$OUT/kernel-tree-selection.log"
grep -q 'target-aarch64' "$OUT/kernel-tree-selection.log"
echo 'PASS: target selected even with duplicate toolchain kernel'
# Missing outputs fail, but available config and ABI are retained.
rm "$T/Module.symvers"
if bash "$HERE/select-kernel.sh" "$SRC" "$OUT" > /dev/null 2>&1; then exit 1; fi
grep -q 'MISSING Module.symvers' "$OUT/kernel-tree-selection.log"
cmp "$OUT/kernel.vermagic" "$T/.vermagic"
printf 'fixture symvers\n' > "$T/Module.symvers"
echo 'PASS: missing required output rejected, available diagnostics kept'
printf '%032d\n' 0 > "$T/.vermagic"
if bash "$HERE/select-kernel.sh" "$SRC" "$OUT" > /dev/null 2>&1; then exit 1; fi
grep -q 'Computed ABI differs' "$OUT/kernel-tree-selection.log"
echo 'PASS: inconsistent ABI rejected'
mv "$T" "$D/removed-target"
if bash "$HERE/select-kernel.sh" "$SRC" "$OUT" > /dev/null 2>&1; then exit 1; fi
grep -q 'Expected target kernel directory missing' "$OUT/kernel-tree-selection.log"
echo 'PASS: toolchain never accepted as target'
