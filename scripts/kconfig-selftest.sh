#!/usr/bin/env bash
set -Eeuo pipefail
HERE=$(cd -- "$(dirname -- "$0")" && pwd)
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/package/feeds/luci" "$T/feeds/luci/applications"
for p in luci-app-homeproxy luci-app-ipsec-vpnd luci-app-passwall luci-proto-amneziawg; do
    mkdir -p "$T/feeds/luci/applications/$p"
    touch "$T/feeds/luci/applications/$p/Makefile"
    ln -s "../../../feeds/luci/applications/$p" "$T/package/feeds/luci/$p"
done
bash "$HERE/isolate-kconfig.sh" "$T" "$T/report"
for p in luci-app-homeproxy luci-app-ipsec-vpnd luci-app-passwall; do
    [[ ! -L "$T/package/feeds/luci/$p" && -f "$T/feeds/luci/applications/$p/Makefile" ]]
done
[[ -L "$T/package/feeds/luci/luci-proto-amneziawg" ]]
bash "$HERE/isolate-kconfig.sh" "$T" "$T/report"
mkdir "$T/package/feeds/luci/luci-app-homeproxy"
if bash "$HERE/isolate-kconfig.sh" "$T" "$T/report"; then exit 1; fi
[[ -d "$T/package/feeds/luci/luci-app-homeproxy" ]]
echo 'PASS: targeted feed isolation, source preservation, idempotency, non-link rejection'
