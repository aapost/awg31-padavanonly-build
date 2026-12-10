#!/usr/bin/env bash
# Fetch all original feeds by full SHA; never choose a nearby date or current HEAD.
set -Eeuo pipefail
LOCK=${1:?}; OUT=${2:?}; ACTION=${3:-fetch}
[[ $ACTION == fetch || $ACTION == verify ]]
: > "$OUT/feeds.lock"
count=0
while read -r type name spec extra; do
  [[ $type == src-git && $name =~ ^[a-zA-Z0-9_-]+$ && -z ${extra:-} ]]
  [[ $spec =~ ^https://github\.com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+\.git\^[0-9a-f]{40}$ ]]
  url=${spec%\^*}; sha=${spec##*^}
  if [[ $ACTION == fetch ]]; then
    [[ ! -e feeds/$name ]]
    git init -q "feeds/$name"
    git -C "feeds/$name" remote add origin "$url"
    git -C "feeds/$name" fetch --depth=1 origin "$sha"
    git -C "feeds/$name" checkout -q --detach FETCH_HEAD
  fi
  actual=$(git -C "feeds/$name" rev-parse HEAD)
  [[ $actual == "$sha" && $(git -C "feeds/$name" remote get-url origin) == "$url" ]]
  printf '%s %s %s\n' "$name" "$actual" "$url" | tee -a "$OUT/feeds.lock"
  count=$((count+1))
done < "$LOCK"
[[ $count == 6 ]]
