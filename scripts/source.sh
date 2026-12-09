#!/usr/bin/env bash
# Sourced by build.sh. Resolve abbreviated commits through GitHub API or branch history.
BASE_URL=${BASE_URL:-https://github.com/padavanonly/immortalwrt-mt798x-6.6.git}
FORK_URL=https://github.com/Yuzhii0718/immortalwrt-mt798x-6.6-padavanonly.git
AWG_URL=https://github.com/2Grey/awg-openwrt.git
AWG_REF=${AWG_REF:-d47144d8be1cb8cd387464d46461cfa87f2127d5}
BASE_REF=${BASE_REF:-auto}
[[ $BASE_URL =~ ^https://github\.com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+(\.git)?$ ]] || { echo "Use a GitHub HTTPS repository URL"; exit 1; }
resolve_commit() {
  local url=$1 ref=$2 slug sha
  if [[ $ref =~ ^[0-9a-f]{40}$ ]]; then printf '%s\n' "$ref"; return; fi
  [[ $ref =~ ^[0-9a-f]{7,39}$ ]] || return 1
  slug=${url#https://github.com/}; slug=${slug%.git}
  sha=$(curl -fsSL --retry 2 --max-time 40 "https://api.github.com/repos/$slug/commits/$ref" | python3 -c 'import json,sys; print(json.load(sys.stdin)["sha"])') || return 1
  [[ $sha =~ ^[0-9a-f]{40}$ && $sha == "$ref"* ]] || return 1
  printf '%s\n' "$sha"
}
checkout_ref() {
  local url=$1 ref=$2 dest=$3 sha
  sha=$(resolve_commit "$url" "$ref") || return 1
  git init -q "$dest" || return 1
  git -C "$dest" remote add origin "$url" || return 1
  git -C "$dest" fetch --depth=1 origin "$sha" || return 1
  git -C "$dest" checkout -q --detach FETCH_HEAD || return 1
  [[ $(git -C "$dest" rev-parse HEAD) == "$sha" ]]
}
source_check() {
  local tree=$1
  grep -Eq '^KERNEL_PATCHVER[[:space:]]*:?=[[:space:]]*6\.6([[:space:]]|$)' "$tree/target/linux/mediatek/Makefile" || return 1
  grep -Eq '^LINUX_VERSION-6\.6[[:space:]]*:?=[[:space:]]*(6\.6)?\.95([[:space:]]|$)' "$tree/include/kernel-6.6" || return 1
  grep -q '^define Device/glinet_gl-mt6000$' "$tree/target/linux/mediatek/image/filogic.mk" || return 1
  # Reject a plain upstream tree without the MediaTek proprietary package set.
  git -C "$tree" ls-files | grep -E '(^|/)(mt_wifi|mtwifi-cfg|luci-app-mtwifi-cfg)(/|\.)' > "$OUT/mtk-source-paths.txt" || return 1
  test -s "$OUT/mtk-source-paths.txt"
}
select_source() {
  if [[ $BASE_REF != auto ]]; then
    checkout_ref "$BASE_URL" "$BASE_REF" "$WORK/src" && source_check "$WORK/src" || { echo 'Explicit source unavailable or wrong kernel/profile'; return 1; }
    SELECTED_URL=$BASE_URL
  else
    # The firmware revision is tried first. Fork 120a736 is a published MT7986 / 6.6.95 candidate, NOT proven original.
    if checkout_ref "$BASE_URL" 2806544a5a "$WORK/exact" && source_check "$WORK/exact"; then
      mv "$WORK/exact" "$WORK/src"; SELECTED_URL=$BASE_URL
    elif checkout_ref "$FORK_URL" 2806544a5a "$WORK/exact-fork" && source_check "$WORK/exact-fork"; then
      mv "$WORK/exact-fork" "$WORK/src"; SELECTED_URL=$FORK_URL
    elif checkout_ref "$FORK_URL" 120a736 "$WORK/src" && source_check "$WORK/src"; then
      SELECTED_URL=$FORK_URL
    else
      echo 'No validated source candidate. Supply full SHA and repository URL.'; return 1
    fi
  fi
  printf 'base_url=%s\nbase_ref=%s\n' "$SELECTED_URL" "$(git -C "$WORK/src" rev-parse HEAD)" | tee "$OUT/base.lock"
  cp "$WORK/src/include/kernel-6.6" "$OUT/kernel-version-source.txt"
  cp "$WORK/src/target/linux/mediatek/Makefile" "$OUT/mediatek-Makefile.txt"
  cp "$WORK/src/feeds.conf.default" "$OUT/feeds.conf.default"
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
