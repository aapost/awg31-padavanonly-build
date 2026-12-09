#!/usr/bin/env bash
# Sourced by build.sh. Resolve abbreviated commits through GitHub API or branch history.
BASE_URL=${BASE_URL:-https://github.com/padavanonly/immortalwrt-mt798x-6.6.git}
FORK_URL=https://github.com/Yuzhii0718/immortalwrt-mt798x-6.6-padavanonly.git
AWG_URL=https://github.com/2Grey/awg-openwrt.git
AWG_REF=${AWG_REF:-d47144d8be1cb8cd387464d46461cfa87f2127d5}
BASE_REF=${BASE_REF:-auto}
[[ $BASE_URL =~ ^https://github\.com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+(\.git)?$ ]] || { echo "Use a GitHub HTTPS repository URL"; exit 1; }
# Strip only leading/trailing whitespace accidentally copied from the UI.
trim_input() { local v=$1; v="${v#"${v%%[![:space:]]*}"}"; v="${v%"${v##*[![:space:]]}"}"; printf '%s' "$v"; }
BASE_REF=$(trim_input "$BASE_REF")
source_log() { printf '[source] %s\n' "$*" >&2; }
resolve_commit() {
  local url=$1 ref=$2 slug sha
  if [[ $ref =~ ^[0-9a-f]{40}$ ]]; then printf '%s\n' "$ref"; return 0; fi
  if [[ ! $ref =~ ^[0-9a-f]{7,39}$ ]]; then
    printf '[source] Invalid commit reference %q (length %s); expected 7-40 lowercase hex digits.\n' "$ref" "${#ref}" >&2
    return 1
  fi
  slug=${url#https://github.com/}; slug=${slug%.git}
  source_log "Resolve $ref via GitHub API: $slug"
  sha=$(curl -fsSL --retry 2 --max-time 40 "https://api.github.com/repos/$slug/commits/$ref" | python3 -c 'import json,sys; print(json.load(sys.stdin)["sha"])') || { source_log "API resolution failed: $url $ref"; return 1; }
  if [[ ! $sha =~ ^[0-9a-f]{40}$ || $sha != "$ref"* ]]; then source_log "Unexpected SHA from API: $sha for $ref"; return 1; fi
  printf '%s\n' "$sha"
}
checkout_ref() {
  local url=$1 ref=$2 dest=$3 sha actual
  printf '[source] Checkout url=%q ref=%q (length %s)\n' "$url" "$ref" "${#ref}" >&2
  sha=$(resolve_commit "$url" "$ref") || return 1
  source_log "Resolved SHA: $sha"
  git init -q "$dest" || { source_log "git init failed: $dest"; return 1; }
  git -C "$dest" remote add origin "$url" || { source_log "git remote add failed"; return 1; }
  source_log "Fetching exact SHA $sha"
  git -C "$dest" fetch --depth=1 origin "$sha" || { source_log "git fetch failed: $url $sha"; return 1; }
  git -C "$dest" checkout -q --detach FETCH_HEAD || { source_log "git checkout failed: $sha"; return 1; }
  actual=$(git -C "$dest" rev-parse HEAD) || return 1
  if [[ $actual != "$sha" ]]; then source_log "HEAD mismatch: $actual != $sha"; return 1; fi
  source_log "Checkout OK: $actual"
}
source_check() {
  local tree=$1
  source_log "Checking MediaTek kernel, version, device profile and proprietary driver paths"
  for f in target/linux/mediatek/Makefile include/kernel-6.6 target/linux/mediatek/image/filogic.mk; do
    if [[ ! -f "$tree/$f" ]]; then source_log "Missing source file: $f"; return 1; fi
  done
  if ! grep -Eq '^KERNEL_PATCHVER[[:space:]]*:?=[[:space:]]*6\.6([[:space:]]|$)' "$tree/target/linux/mediatek/Makefile"; then
    source_log 'Wrong MediaTek KERNEL_PATCHVER; actual:'; grep -n 'KERNEL_PATCHVER' "$tree/target/linux/mediatek/Makefile" >&2 || true; return 1
  fi
  if ! grep -Eq '^LINUX_VERSION-6\.6[[:space:]]*:?=[[:space:]]*(6\.6)?\.95([[:space:]]|$)' "$tree/include/kernel-6.6"; then
    source_log 'Wrong Linux version; actual:'; grep -n 'LINUX_VERSION-6.6' "$tree/include/kernel-6.6" >&2 || true; return 1
  fi
  if ! grep -q '^define Device/glinet_gl-mt6000$' "$tree/target/linux/mediatek/image/filogic.mk"; then
    source_log 'GL-MT6000 profile not found'; grep -in 'mt6000' "$tree/target/linux/mediatek/image/filogic.mk" >&2 || true; return 1
  fi
  if ! git -C "$tree" ls-files | grep -E '(^|/)(mt_wifi|mtwifi-cfg|luci-app-mtwifi-cfg)(/|\.)' > "$OUT/mtk-source-paths.txt"; then
    source_log 'Proprietary MediaTek recipe paths not found'; return 1
  fi
  source_log 'Source checks passed (Linux 6.6.95, GL-MT6000, MediaTek paths)'
}
select_source() {
  if [[ $BASE_REF != auto ]]; then
    checkout_ref "$BASE_URL" "$BASE_REF" "$WORK/src" || { source_log 'Explicit source checkout failed'; return 1; }
    source_check "$WORK/src" || { source_log 'Explicit source validation failed'; return 1; }
    SELECTED_URL=$BASE_URL
  else
    if checkout_ref "$BASE_URL" 2806544a5a "$WORK/exact" && source_check "$WORK/exact"; then
      mv "$WORK/exact" "$WORK/src"; SELECTED_URL=$BASE_URL
    elif checkout_ref "$FORK_URL" 2806544a5a "$WORK/exact-fork" && source_check "$WORK/exact-fork"; then
      mv "$WORK/exact-fork" "$WORK/src"; SELECTED_URL=$FORK_URL
    elif checkout_ref "$FORK_URL" 120a736 "$WORK/src" && source_check "$WORK/src"; then
      SELECTED_URL=$FORK_URL
    else
      source_log 'No validated source candidate. Supply reviewed SHA and URL.'; return 1
    fi
  fi
  printf 'base_url=%s\nbase_ref=%s\n' "$SELECTED_URL" "$(git -C "$WORK/src" rev-parse HEAD)" | tee "$OUT/base.lock"
  cp "$WORK/src/include/kernel-6.6" "$OUT/kernel-version-source.txt"
  cp "$WORK/src/target/linux/mediatek/Makefile" "$OUT/mediatek-Makefile.txt"
  cp "$WORK/src/feeds.conf.default" "$OUT/feeds.conf.default"
  # Auto may find the fallback, but never start an expensive compile of it silently.
  if [[ ${MODE:-discover} != discover && $BASE_REF == auto && $(git -C "$WORK/src" rev-parse HEAD) != 2806544a5a* ]]; then
    source_log 'Auto selected a different revision. Review base.lock and use explicit ref before compiling.'; return 1
  fi
}
recipe_version() { sed -nE 's/^PKG_VERSION[[:space:]]*:?=[[:space:]]*([^[:space:]]+).*/\1/p' "$1" | head -n1; }
select_awg() {
  checkout_ref "$AWG_URL" "$AWG_REF" "$WORK/awg"
  [[ $(recipe_version "$WORK/awg/kmod-amneziawg/Makefile") == 3.1.20261113.02 ]]
  [[ $(recipe_version "$WORK/awg/amneziawg-tools/Makefile") == 3.1.20260812 ]]
  [[ $(recipe_version "$WORK/awg/luci-proto-amneziawg/Makefile") == 3.1.1 ]]
  # Find baseline recipe from ancestry, never use a moving tag as a fallback.
  git -C "$WORK/awg" fetch --unshallow origin "$(git -C "$WORK/awg" rev-parse HEAD)"
  local old='' rev tmp="$WORK/old-makefile"
  while read -r rev; do
    git -C "$WORK/awg" show "$rev:kmod-amneziawg/Makefile" > "$tmp" 2>/dev/null || continue
    if [[ $(recipe_version "$tmp") == 3.1.20260906 ]]; then old=$rev; break; fi
  done < <(git -C "$WORK/awg" log --format=%H -- kmod-amneziawg/Makefile)
  [[ -n $old ]] || { echo 'Baseline AWG recipe not found'; return 1; }
  git -C "$WORK/awg" worktree add --detach "$WORK/awg-old" "$old"
  printf 'new=%s\nold=%s\n' "$(git -C "$WORK/awg" rev-parse HEAD)" "$old" | tee "$OUT/awg.lock"
  for p in kmod-amneziawg amneziawg-tools luci-proto-amneziawg; do cp "$WORK/awg/$p/Makefile" "$OUT/$p.Makefile"; done
  cp "$WORK/awg-old/kmod-amneziawg/Makefile" "$OUT/old-kmod.Makefile"
}
