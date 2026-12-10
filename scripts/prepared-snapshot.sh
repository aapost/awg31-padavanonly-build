#!/usr/bin/env bash
# Prepared tree identity and critical-file checks; never repairs a mismatched cache.
set -Eeuo pipefail
export LC_ALL=C
ACTION=${1:?}; SRC=$(realpath "${2:?}")
KREL=build_dir/target-aarch64_cortex-a53_musl/linux-mediatek_filogic/linux-6.6.95
paths=(.config feeds.conf scripts/package-metadata.pl scripts/package-metadata.awg-original.pl "$KREL/.config" "$KREL/.config.set" "$KREL/.vermagic" "$KREL/Module.symvers" "$KREL/drivers/net/wireguard/wireguard.ko")
cd "$SRC"
case $ACTION in
  write)
    printf '%s\n' "$SRC" > .awg-v05-path
    sha256sum "${paths[@]}" > .awg-v05-SHA256SUMS
    ;;
  verify)
    [[ -f .awg-v05-SHA256SUMS && -f .awg-v05-path && $(cat .awg-v05-path) == "$SRC" ]]
    sha256sum "${paths[@]}" | diff -u .awg-v05-SHA256SUMS -
    ;;
  *) echo 'Expected write or verify' >&2; exit 2;;
esac
