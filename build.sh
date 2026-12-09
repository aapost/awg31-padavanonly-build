#!/usr/bin/env bash
set -Eeuo pipefail
export LC_ALL=C
HERE=$(cd -- "$(dirname -- "$0")" && pwd)
WORK=${WORK_DIR:-$HERE/work}; OUT=${OUT_DIR:-$HERE/output}; MODE=${MODE:-discover}; CONFIG_MODE=${CONFIG_MODE:-native}; JOBS=${JOBS:-$(nproc)}
mkdir -p "$WORK" "$OUT"; WORK=$(realpath "$WORK"); OUT=$(realpath "$OUT"); REF=$HERE/reference
exec > >(tee "$OUT/build.log") 2>&1
trap 'echo "FAILED line $LINENO; inspect diagnostics."' ERR
[[ $EUID -ne 0 && $(uname -m) == x86_64 ]]
[[ $MODE =~ ^(discover|prepare|build)$ && $CONFIG_MODE =~ ^(native|reference)$ && $JOBS =~ ^[1-9][0-9]*$ ]]
[[ ! -e "$WORK/src" && ! -e "$WORK/awg" && ! -e "$OUT/candidate-ipk" ]]
source "$HERE/scripts/source.sh"
select_source
select_awg
if [[ $MODE == discover ]]; then echo 'Source candidate found; review base.lock before prepare/build.'; exit 0; fi
# GitHub runner already has git/curl/python. Only install expensive build deps after source validation.
if [[ ${CI_INSTALL_DEPS:-0} == 1 ]]; then
  df -h > "$OUT/disk-before.txt"
  sudo rm -rf /usr/share/dotnet /usr/local/lib/android /opt/ghc /usr/local/share/boost
  sudo apt-get clean
  bash "$HERE/scripts/install-deps.sh" 2>&1 | tee "$OUT/deps.log"
  df -h > "$OUT/disk-after.txt"
fi
cd "$WORK/src"
# Pin feeds to the most recent commit at or before the selected base date (not proven original).
FEED_DATE=${FEED_DATE:-$(git show -s --format=%cI HEAD)}
./scripts/feeds update -a
for d in feeds/*; do
  [[ -d "$d/.git" ]] || continue
  if [[ $(git -C "$d" rev-parse --is-shallow-repository) == true ]]; then git -C "$d" fetch --unshallow origin; fi
  sha=$(git -C "$d" rev-list -1 --before="$FEED_DATE" HEAD)
  [[ $sha =~ ^[0-9a-f]{40}$ ]]
  git -C "$d" checkout -q --detach "$sha"
  printf '%s %s\n' "$d" "$sha" >> "$OUT/feeds.lock"
done
./scripts/feeds update -a -i
./scripts/feeds install -a
bash "$HERE/scripts/isolate-kconfig.sh" "$PWD" "$OUT/kconfig-isolation.log"
mkdir -p package/custom
for p in kmod-amneziawg amneziawg-tools luci-proto-amneziawg; do
  cp -a "$WORK/awg/$p" package/custom/
  for f in package/feeds/*/"$p"; do [[ ! -L "$f" ]] || rm -- "$f"; done
done
# Compile the old kernel module first; tools and LuCI remain the desired new recipes.
rm -rf package/custom/kmod-amneziawg
cp -a "$WORK/awg-old/kmod-amneziawg" package/custom/
rm -rf tmp
make prepare-tmpinfo V=s
python3 "$HERE/scripts/configure.py" "$REF" tmp/.packageinfo "$OUT"
cp "$OUT/requested.config" .config
set +e
make defconfig 2>&1 | tee "$OUT/defconfig.log"
status=${PIPESTATUS[0]}
set -e
[[ ! -f .config ]] || cp .config "$OUT/resolved.config"
if (( status != 0 )); then echo "make defconfig exited $status"; exit "$status"; fi
if grep -Ei 'recursive dependency detected|(^|[[:space:]:])error:' "$OUT/defconfig.log"; then echo 'Kconfig error; inspect logs'; exit 1; fi
grep -q '^CONFIG_TARGET_DEVICE_mediatek_filogic_DEVICE_glinet_gl-mt6000=y$' .config
for p in kmod-wireguard kmod-amneziawg amneziawg-tools luci-proto-amneziawg; do grep -Eq "^CONFIG_PACKAGE_$p=[ym]$" .config; done
python3 - "$OUT" <<'PYCONFIG'
import json, pathlib, re, sys
p=pathlib.Path(sys.argv[1])
requested=json.loads((p/'package-selection.json').read_text())['selected']
resolved=set(re.findall(r'^CONFIG_PACKAGE_(.+)=[ym]$', (p/'resolved.config').read_text(), re.M))
(p/'resolved-selection.json').write_text(json.dumps({'requested_count':len(requested),'requested_not_selected':sorted(set(requested)-resolved),'resolved_count':len(resolved)},indent=2)+'\\n')
PYCONFIG
# Enforce the historical compiler family; if source has different defaults, stop rather than fake it.
grep -q '^CONFIG_GCC_VERSION="13.3.0"$' .config
grep -q '^CONFIG_BINUTILS_VERSION="2.42"$' .config
if [[ $CONFIG_MODE == reference ]]; then
  python3 "$HERE/scripts/restore-config.py" "$PWD" "$REF/kernel.config"
  git diff -- include/kernel-defaults.mk > "$OUT/reference-config-hook.patch"
fi
make -j"$JOBS" tools/install V=s
make -j"$JOBS" toolchain/install V=s
mapfile -t cc < <(find staging_dir/toolchain-*/bin -maxdepth 1 -name 'aarch64-openwrt-linux-musl-gcc')
[[ ${#cc[@]} == 1 ]]; "${cc[0]}" --version | tee "$OUT/compiler.txt"
[[ $("${cc[0]}" -dumpfullversion) == 13.3.0 ]]
"${cc[0]%gcc}ld" --version | tee "$OUT/linker.txt"
grep -Eq 'GNU ld.*2\.42([[:space:]]|$)' "$OUT/linker.txt"
make -j"$JOBS" target/linux/compile V=s
mapfile -t kernels < <(find build_dir -type d -name linux-6.6.95)
[[ ${#kernels[@]} == 1 ]]; K=$(realpath "${kernels[0]}")
cp "$K/.config" "$OUT/kernel.config"
cp "$K/.config.set" "$OUT/kernel.config.set"
cp "$K/.vermagic" "$OUT/kernel.vermagic"
cp "$K/Module.symvers" "$OUT/Module.symvers"
[[ ! -f "$K/.config.native-before-reference" ]] || cp "$K/.config.native-before-reference" "$OUT/kernel-native-before-reference.config"
cp "$K/drivers/net/wireguard/wireguard.ko" "$OUT/reference-build-wireguard.ko"
python3 "$HERE/scripts/audit.py" prepare "$REF" "$K" "$OUT"
if [[ $MODE == prepare ]]; then exit 0; fi
# Build baseline package for independent import / vermagic / section comparison.
make -j"$JOBS" package/custom/kmod-amneziawg/compile V=s
mapfile -t oldko < <(find build_dir/target-* -path '*kmod-amneziawg-3.1.20260906*' -name amneziawg.ko -type f)
[[ ${#oldko[@]} -ge 1 ]]; cp "${oldko[0]}" "$OUT/baseline-amneziawg.ko"
make package/custom/kmod-amneziawg/clean V=s
rm -rf package/custom/kmod-amneziawg
cp -a "$WORK/awg/kmod-amneziawg" package/custom/
# Refresh package metadata without regenerating the kernel configuration.
rm -rf tmp/info tmp/.packageinfo tmp/.packagedeps tmp/.packageauxvars tmp/.config-package.in
make prepare-tmpinfo V=s
make -j"$JOBS" package/custom/kmod-amneziawg/compile V=s
make -j"$JOBS" package/custom/amneziawg-tools/compile V=s
make -j"$JOBS" package/custom/luci-proto-amneziawg/compile V=s
mkdir -p "$OUT/candidate-ipk"
for p in kmod-amneziawg amneziawg-tools luci-proto-amneziawg luci-i18n-amneziawg-ru; do
  while IFS= read -r -d '' f; do
    [[ $(basename "$f") != *3.1.20260906* ]] || continue
    if [[ -e "$OUT/candidate-ipk/$(basename "$f")" ]]; then cmp "$f" "$OUT/candidate-ipk/$(basename "$f")"; else cp "$f" "$OUT/candidate-ipk/"; fi
  done < <(find bin -type f -name "${p}_*.ipk" -print0)
done
# Ensure package compilation did not change the tested kernel.
cmp "$K/.config" "$OUT/kernel.config"; cmp "$K/.vermagic" "$OUT/kernel.vermagic"
(cd "$OUT/candidate-ipk"; sha256sum ./*.ipk > SHA256SUMS)
python3 "$HERE/scripts/audit.py" build "$REF" "$K" "$OUT"
echo 'Static gate passed; still UNVERIFIED until reviewed and tested on hardware.'
