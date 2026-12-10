#!/usr/bin/env bash
set -Eeuo pipefail
HERE=$(cd -- "$(dirname -- "$0")" && pwd)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
R=$T/src
K=$R/build_dir/target-aarch64_cortex-a53_musl/linux-mediatek_filogic/linux-6.6.95
mkdir -p "$K/drivers/net/wireguard" "$R/scripts"
for f in "$R/.config" "$R/feeds.conf" "$R/scripts/package-metadata.pl" "$R/scripts/package-metadata.awg-original.pl" "$K/.config" "$K/.config.set" "$K/.vermagic" "$K/Module.symvers" "$K/drivers/net/wireguard/wireguard.ko"; do printf '%s\n' "$f" > "$f"; done
bash "$HERE/prepared-snapshot.sh" write "$R"
bash "$HERE/prepared-snapshot.sh" verify "$R"
printf 'tampered\n' >> "$K/.config"
if bash "$HERE/prepared-snapshot.sh" verify "$R" >/dev/null 2>&1; then exit 1; fi
printf '%s\n' "$K/.config" > "$K/.config"
bash "$HERE/prepared-snapshot.sh" verify "$R"
cp "$R/.awg-v05-SHA256SUMS" "$T/manifest"
sed -i '$d' "$R/.awg-v05-SHA256SUMS"
if bash "$HERE/prepared-snapshot.sh" verify "$R" >/dev/null 2>&1; then exit 1; fi
cp "$T/manifest" "$R/.awg-v05-SHA256SUMS"
rm "$K/Module.symvers"
if bash "$HERE/prepared-snapshot.sh" verify "$R" >/dev/null 2>&1; then exit 1; fi
printf '%s\n' "$K/Module.symvers" > "$K/Module.symvers"
bash "$HERE/prepared-snapshot.sh" verify "$R"
mv "$R" "$T/moved"
if bash "$HERE/prepared-snapshot.sh" verify "$T/moved" >/dev/null 2>&1; then exit 1; fi
echo 'PASS: intact cache, tampered kernel, truncated manifest, missing symbol table, relocated tree'
