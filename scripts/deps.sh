#!/usr/bin/env bash
# Export the pinned revs in deps.lock into build/deps/<name> (a clean tree, whatever branch the sibling
# checkout is on). A sibling checkout is used if present; otherwise the rev is fetched from GitHub.
set -euo pipefail
cd "$(dirname "$0")/.."
while read -r name path rev; do
  case "$name" in ''|'#'*) continue ;; esac
  dst="build/deps/$name"
  if [ -f "$dst/.rev" ] && [ "$(cat "$dst/.rev")" = "$rev" ]; then continue; fi
  rm -rf "$dst"; mkdir -p "$dst"
  # -m: the files are as new as this export, not as old as the commit, so that a build made with the old rev is redone
  if git -C "$path" cat-file -e "$rev^{commit}" 2>/dev/null; then
    git -C "$path" archive "$rev" | tar -xm -C "$dst"
  else
    git clone -q "https://github.com/Hundo1018/$name" "$dst.git" && git -C "$dst.git" archive "$rev" | tar -xm -C "$dst" && rm -rf "$dst.git"
  fi
  echo "$rev" > "$dst/.rev"
  echo "deps: $name @ $rev"
done < deps.lock
