#!/usr/bin/env bash
set -Eeuo pipefail
ROOT=$(cd -- "$(dirname -- "$0")/.." && pwd)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
export OUT="$T/out" WORK="$T/work" MODE=discover BASE_REF=auto
mkdir -p "$OUT" "$WORK"
source "$ROOT/scripts/source.sh"
[[ $(trim_input $' \t2806544a5a\r\n') == 2806544a5a ]]
if resolve_commit "$BASE_URL" 'bad-sha' > "$T/invalid.out" 2> "$T/invalid.err"; then exit 1; fi
grep -q 'Invalid commit reference' "$T/invalid.err"
mkdir -p "$T/repo/target/linux/mediatek/image" "$T/repo/include" "$T/repo/package/mt_wifi"
printf 'KERNEL_PATCHVER:=6.6\n' > "$T/repo/target/linux/mediatek/Makefile"
printf 'LINUX_VERSION-6.6 = .95\n' > "$T/repo/include/kernel-6.6"
printf 'define Device/glinet_gl-mt6000\nendef\n' > "$T/repo/target/linux/mediatek/image/filogic.mk"
touch "$T/repo/package/mt_wifi/Makefile" "$T/repo/feeds.conf.default"
git init -q "$T/repo"
git -C "$T/repo" add .
git -C "$T/repo" -c user.name=Fixture -c user.email=fixture@example.invalid commit -qm fixture
SHA=$(git -C "$T/repo" rev-parse HEAD)
[[ $(resolve_commit "$BASE_URL" "$SHA") == "$SHA" ]]
checkout_ref "$T/repo" "$SHA" "$T/checkout"
source_check "$T/checkout"
printf 'LINUX_VERSION-6.6 = .100\n' > "$T/checkout/include/kernel-6.6"
if source_check "$T/checkout" 2> "$T/wrong.err"; then exit 1; fi
grep -q 'Wrong Linux version' "$T/wrong.err"
printf 'LINUX_VERSION-6.6 = .95\n' > "$T/checkout/include/kernel-6.6"
rm "$T/checkout/target/linux/mediatek/image/filogic.mk"
if source_check "$T/checkout" 2> "$T/missing.err"; then exit 1; fi
grep -q 'Missing source file' "$T/missing.err"
if checkout_ref "$T/repo" 0000000000000000000000000000000000000000 "$T/unavailable" 2> "$T/fetch.err"; then exit 1; fi
grep -q 'git fetch failed' "$T/fetch.err"
echo 'PASS: input trim, invalid SHA, exact checkout, valid source, wrong kernel, missing profile file, unavailable commit'
