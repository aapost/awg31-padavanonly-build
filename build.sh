#!/usr/bin/env bash
set -Eeuo pipefail
export LC_ALL=C
HERE=$(cd -- "$(dirname -- "$0")" && pwd)
WORK=${WORK_DIR:-$HERE/work}; OUT=${OUT_DIR:-$HERE/output}; MODE=${MODE:-discover}; PHASE=${PHASE:-prepare}; JOBS=${JOBS:-$(nproc)}
mkdir -p "$WORK" "$OUT"; WORK=$(realpath "$WORK"); OUT=$(realpath "$OUT"); REF=$HERE/reference
SRC=$WORK/src
export AWG_KCONFIG_FIX_LOG="$OUT/kconfig-selfselect.log"
BASE_URL=https://github.com/padavanonly/immortalwrt-mt798x-6.6.git
BASE_REF=2806544a5a38283c6e778fa0a91e955e27e9987e
AWG_URL=https://github.com/2Grey/awg-openwrt.git
AWG_REF=d47144d8be1cb8cd387464d46461cfa87f2127d5
exec > >(tee -a "$OUT/build.log") 2>&1
trap 'rc=$?; printf "FAILED line %s, exit %s: %s\n" "$LINENO" "$rc" "$BASH_COMMAND" >&2; exit "$rc"' ERR
[[ $EUID -ne 0 && $(uname -m) == x86_64 ]]
[[ $MODE =~ ^(discover|prepare|build)$ && $PHASE =~ ^(prepare|baseline|candidate)$ && $JOBS =~ ^[1-9][0-9]*$ ]]
source "$HERE/scripts/source.sh"
# v0.5 uses only the exact original base and feeds. No restore-config.py hook.
verify_base() {
  [[ $(git -C "$SRC" rev-parse HEAD) == "$BASE_REF" ]]
  [[ $(git -C "$SRC" remote get-url origin) == "$BASE_URL" ]]
  source_check "$SRC"
  printf 'base_url=%s\nbase_ref=%s\n' "$BASE_URL" "$BASE_REF" > "$OUT/base.lock"
  cp "$SRC/include/kernel-6.6" "$OUT/kernel-version-source.txt"
  cp "$SRC/target/linux/mediatek/Makefile" "$OUT/mediatek-Makefile.txt"
  cmp "$REF/build.feeds" "$SRC/feeds.conf"
  cp "$SRC/feeds.conf" "$OUT/feeds.conf"
  (cd "$SRC"; bash "$HERE/scripts/locked-feeds.sh" "$REF/build.feeds" "$OUT" verify)
}
check_original_recipe() {
  local p=$SRC/package/feeds/awgopenwrt/kmod-amneziawg
  [[ -f $p/Makefile && $(readlink -f "$p") == "$SRC/feeds/awgopenwrt/"* ]]
  [[ $(recipe_version "$p/Makefile") == 1.0.20251005 ]]
  cp "$p/Makefile" "$OUT/original-kmod-amneziawg.Makefile"
}
fetch_candidate_recipes() {
  [[ ! -e "$WORK/awg-new" ]]
  checkout_ref "$AWG_URL" "$AWG_REF" "$WORK/awg-new"
  [[ $(recipe_version "$WORK/awg-new/kmod-amneziawg/Makefile") == 3.1.20261113.02 ]]
  [[ $(recipe_version "$WORK/awg-new/amneziawg-tools/Makefile") == 3.1.20260812 ]]
  [[ $(recipe_version "$WORK/awg-new/luci-proto-amneziawg/Makefile") == 3.1.1 ]]
  printf 'new=%s\n' "$AWG_REF" > "$OUT/awg.lock"
  for p in kmod-amneziawg amneziawg-tools luci-proto-amneziawg; do cp "$WORK/awg-new/$p/Makefile" "$OUT/new-$p.Makefile"; done
}
resolve_original_config() {
  cp "$REF/build.config" .config
  cp .config "$OUT/requested.config"
  set +e
  make defconfig V=s 2>&1 | tee "$OUT/defconfig.log"
  local status=${PIPESTATUS[0]}
  set -e
  [[ ! -f .config ]] || cp .config "$OUT/resolved.config"
  [[ ! -f tmp/.config-package.in ]] || cp tmp/.config-package.in "$OUT/resolved-package-kconfig.in"
  if (( status != 0 )) || grep -Eiq 'recursive dependency detected|(^|[[:space:]:])error:' "$OUT/defconfig.log"; then
    # Only the three previously identified, unrelated LuCI recipes may be isolated;
    # only if they were not selected in the actual original build.config.
    if ! grep -qi 'recursive dependency detected' "$OUT/defconfig.log"; then return 1; fi
    if ! grep -Eq "PACKAGE_luci-app-(homeproxy|ipsec-vpnd|passwall)" "$OUT/defconfig.log"; then echo "Unexpected Kconfig cycle; inspect diagnostics"; return 1; fi
    for p in luci-app-homeproxy luci-app-ipsec-vpnd luci-app-passwall; do
      if grep -Eq "^CONFIG_PACKAGE_$p=[ym]$" "$REF/build.config"; then echo "Refusing to isolate selected original package $p"; return 1; fi
    done
    mv "$OUT/defconfig.log" "$OUT/defconfig-first.log"
    bash "$HERE/scripts/isolate-kconfig.sh" "$SRC" "$OUT/kconfig-isolation.log"
    rm -rf tmp
    cp "$REF/build.config" .config
    set +e
    make defconfig V=s 2>&1 | tee "$OUT/defconfig.log"
    status=${PIPESTATUS[0]}
    set -e
    [[ ! -f .config ]] || cp .config "$OUT/resolved.config"
  [[ ! -f tmp/.config-package.in ]] || cp tmp/.config-package.in "$OUT/resolved-package-kconfig.in"
    (( status == 0 ))
    if grep -Eiq 'recursive dependency detected|(^|[[:space:]:])error:' "$OUT/defconfig.log"; then echo 'Unresolved Kconfig error'; return 1; fi
  fi
  python3 "$HERE/scripts/original-config.py" "$REF/build.config" .config "$OUT/original-config-audit.json"
  cp tmp/.config-package.in "$OUT/resolved-package-kconfig.in"
  grep -q '^CONFIG_GCC_VERSION="13.3.0"$' .config
  grep -q '^CONFIG_BINUTILS_VERSION="2.42"$' .config
}
verify_compiler() {
  local cc
  mapfile -t cc < <(find staging_dir/toolchain-*/bin -maxdepth 1 -name 'aarch64-openwrt-linux-musl-gcc')
  [[ ${#cc[@]} == 1 ]]; "${cc[0]}" --version | tee "$OUT/compiler.txt"
  [[ $("${cc[0]}" -dumpfullversion) == 13.3.0 ]]
  "${cc[0]%gcc}ld" --version | tee "$OUT/linker.txt"
  grep -Eq 'GNU ld.*2\.42([[:space:]]|$)' "$OUT/linker.txt"
}
# Path is known from the original kernel build and verified by select-kernel.sh.
KREL=build_dir/target-aarch64_cortex-a53_musl/linux-mediatek_filogic/linux-6.6.95
K=$SRC/$KREL
write_snapshot() {
  bash "$HERE/scripts/prepared-snapshot.sh" write "$SRC"
}
validate_snapshot() {
  bash "$HERE/scripts/prepared-snapshot.sh" verify "$SRC"
  cp .awg-v05-SHA256SUMS "$OUT/prepared-SHA256SUMS"
}
collect_prepared() {
  verify_base
  check_original_recipe
  cp .config "$OUT/resolved.config"
  cp "$REF/build.config" "$OUT/requested.config"
  python3 "$HERE/scripts/original-config.py" "$REF/build.config" .config "$OUT/original-config-audit.json"
  verify_compiler
  K=$(bash "$HERE/scripts/select-kernel.sh" "$SRC" "$OUT")
  python3 "$HERE/scripts/audit.py" prepare "$REF" "$K" "$OUT"
}
if [[ $PHASE == prepare ]]; then
  if [[ ${CACHE_HIT:-false} == true ]]; then
    [[ $MODE != discover ]]
    cd "$SRC"
    validate_snapshot
    echo 'Exact prepared cache restored and validated; no kernel recompilation.' | tee "$OUT/cache-status.txt"
    collect_prepared
    exit 0
  fi
  [[ ! -e "$SRC" && ! -e "$WORK/awg-new" ]]
  echo 'No exact cache; fresh source and build environment.' | tee "$OUT/cache-status.txt"
  checkout_ref "$BASE_URL" "$BASE_REF" "$SRC"
  source_check "$SRC"
  cd "$SRC"
  cp "$REF/build.feeds" feeds.conf
  mkdir -p feeds
  bash "$HERE/scripts/locked-feeds.sh" "$REF/build.feeds" "$OUT" fetch
  verify_base
  ./scripts/feeds update -a -i
  ./scripts/feeds install -a
  check_original_recipe
  # Preserve original metadata script; only filter tautological Kconfig selects.
  [[ -f scripts/package-metadata.pl && ! -e scripts/package-metadata.awg-original.pl ]]
  cp -p scripts/package-metadata.pl scripts/package-metadata.awg-original.pl
  install -m 755 "$HERE/scripts/kconfig-selfselect.pl" scripts/package-metadata.pl
  sha256sum scripts/package-metadata{,.awg-original}.pl > "$OUT/metadata-generator-SHA256SUMS"
  resolve_original_config
  if [[ $MODE == discover ]]; then
    fetch_candidate_recipes
    echo 'Pinned sources and original Kconfig validated; no kernel compile.'
    exit 0
  fi
  make -j"$JOBS" tools/install V=s
  make -j"$JOBS" toolchain/install V=s
  verify_compiler
  make -j"$JOBS" target/linux/compile V=s
  K=$(bash "$HERE/scripts/select-kernel.sh" "$SRC" "$OUT")
  # Cache the complete original kernel environment BEFORE building external AWG.
  write_snapshot
  validate_snapshot
  collect_prepared
  du -sh "$SRC" "$SRC/dl" "$SRC/staging_dir" "$SRC/build_dir" 2>/dev/null | tee "$OUT/cache-size.txt" || true
  echo 'Prepared kernel environment complete; cache may be saved before baseline build.'
  exit 0
fi
if [[ $PHASE == baseline ]]; then
  [[ $MODE != discover ]]
  cd "$SRC"
  validate_snapshot
  verify_base
  check_original_recipe
  make -j"$JOBS" package/feeds/awgopenwrt/kmod-amneziawg/compile V=s
  python3 "$HERE/scripts/collect-ipk.py" baseline "$SRC/bin" "$OUT/baseline-amneziawg.ko" "$OUT/baseline-amneziawg.control.json"
  cmp "$K/.config" "$OUT/kernel.config"
  cmp "$K/.config.set" "$OUT/kernel.config.set"
  cmp "$K/.vermagic" "$OUT/kernel.vermagic"
  cmp "$K/Module.symvers" "$OUT/Module.symvers"
  cmp "$K/drivers/net/wireguard/wireguard.ko" "$OUT/reference-build-wireguard.ko"
  python3 "$HERE/scripts/audit.py" prepare "$REF" "$K" "$OUT"
  exit 0
fi
# Candidate build is separate from cached preparation. No ABI or vermagic rewrite.
[[ $MODE == build ]]
cd "$SRC"
# Same job as baseline; verify the actual kernel and resolved original requirements.
python3 "$HERE/scripts/original-config.py" "$REF/build.config" .config "$OUT/post-baseline-config-audit.json"
cmp "$K/.config" "$OUT/kernel.config"
cmp "$K/.config.set" "$OUT/kernel.config.set"
cmp "$K/.vermagic" "$OUT/kernel.vermagic"
cmp "$K/Module.symvers" "$OUT/Module.symvers"
cmp "$K/drivers/net/wireguard/wireguard.ko" "$OUT/reference-build-wireguard.ko"
verify_base
check_original_recipe
python3 "$HERE/scripts/audit.py" prepare "$REF" "$K" "$OUT"
python3 - "$OUT/audit.json" "${RESEARCH_BUILD:-false}" <<'PY'
import json,sys
r=json.load(open(sys.argv[1])); research=sys.argv[2]=='true'
if not r['prepare_gate'] and not research:
    raise SystemExit('Prepare gate failed; review diagnostics first. No candidate build. Research only requires explicit opt-in.')
PY
fetch_candidate_recipes
mkdir -p package/custom
for p in kmod-amneziawg amneziawg-tools luci-proto-amneziawg; do
  for f in package/feeds/*/"$p"; do [[ ! -L "$f" ]] || rm -- "$f"; done
  [[ ! -e package/custom/$p ]]
  cp -a "$WORK/awg-new/$p" package/custom/
done
# Keep the already compiled kernel configuration. Check it again after package compilation.
rm -rf tmp/info tmp/.packageinfo tmp/.packagedeps tmp/.packageauxvars tmp/.config-package.in
make prepare-tmpinfo V=s
make -j"$JOBS" package/custom/kmod-amneziawg/compile V=s
mkdir -p "$OUT/candidate-ipk"
python3 "$HERE/scripts/collect-ipk.py" candidate "$SRC/bin" "$OUT/candidate-ipk" kmod-amneziawg
make -j"$JOBS" package/custom/amneziawg-tools/compile V=s
python3 "$HERE/scripts/collect-ipk.py" candidate "$SRC/bin" "$OUT/candidate-ipk" amneziawg-tools
if [[ ! -x staging_dir/hostpkg/bin/po2lmo ]]; then
  make -j"$JOBS" package/feeds/luci/luci-base/host/compile V=s
fi
make -j"$JOBS" package/custom/luci-proto-amneziawg/compile V=s
python3 "$HERE/scripts/collect-ipk.py" candidate "$SRC/bin" "$OUT/candidate-ipk" luci-proto-amneziawg luci-i18n-amneziawg-ru
# Baseline build can stay in bin, but only exact desired versions are collected.
# Package metadata may legitimately change .config; never accept a changed kernel.
cp .config "$OUT/candidate-resolved.config"
cmp "$K/.config" "$OUT/kernel.config"
cmp "$K/.config.set" "$OUT/kernel.config.set"
cmp "$K/.vermagic" "$OUT/kernel.vermagic"
cmp "$K/Module.symvers" "$OUT/Module.symvers"
cmp "$K/drivers/net/wireguard/wireguard.ko" "$OUT/reference-build-wireguard.ko"
python3 "$HERE/scripts/audit.py" build "$REF" "$K" "$OUT"
echo 'Static gate passed; all packages still require manual review and hardware testing.'
