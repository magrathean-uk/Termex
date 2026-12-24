#!/usr/bin/env bash
# Puts the complete corresponding source of the shipped Mosh library into one archive for a
# GitHub release of this repository. Fetches the commits in sources.txt, changes nothing in them.
#
# Usage: make-archive.sh OUTPUT_FOLDER
# Needs: git, tar, gzip, shasum and access to github.com.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
[[ $# -eq 1 ]] || { echo "usage: $0 OUTPUT_FOLDER" >&2; exit 2; }
mkdir -p "$1"
output="$(cd "$1" && pwd)"

# The version comes from the binary that the app links, so that the two cannot differ.
version="$(sed -n 's|.*blinksh/mosh-apple/releases/download/v\([^/]*\)/.*|\1|p' "$here/../Package.swift")"
[[ -n "$version" ]] || { echo "no mosh-apple release found in Package.swift" >&2; exit 1; }
name="mosh-source-$version"

work="$(mktemp -d "${TMPDIR:-/tmp}/mosh-source.XXXXXX")"
trap 'rm -rf "$work"' EXIT
stage="$work/$name"
mkdir -p "$stage"

while read -r folder url commit _; do
  [[ -z "$folder" || "$folder" == \#* ]] && continue
  echo "==> $folder $commit"
  git init -q "$work/git-$folder"
  git -C "$work/git-$folder" fetch -q --depth 1 "$url" "$commit"
  [[ "$(git -C "$work/git-$folder" rev-parse FETCH_HEAD)" == "$commit" ]] || {
    echo "$folder: the fetched commit is not $commit" >&2; exit 1; }
  mkdir "$stage/$folder"
  git -C "$work/git-$folder" archive "$commit" | tar -xf - -C "$stage/$folder"
done < "$here/sources.txt"

# The wrapper must name the Mosh commit that is packed here.
pinned="$(sed -n 's/.*moshSHA *= *"\([0-9a-f]*\)".*/\1/p' "$stage/mosh-apple/Sources/build/main.swift")"
grep -q "^mosh  *[^ ]*  *$pinned " "$here/sources.txt" || {
  echo "mosh-apple builds Mosh $pinned, which is not the commit in sources.txt" >&2; exit 1; }

cp "$here/README.md" "$here/sources.txt" "$here/build.sh" "$stage/"
cp "$stage/mosh/COPYING" "$stage/COPYING"

# Fixed order, owner, modes and times: the same commits give the same archive.
chmod -R u=rwX,go=rX "$stage"
find "$stage" -exec touch -h -t 202001010000 {} +
(cd "$work" && find "$name" ! -type d | LC_ALL=C sort > files.txt &&
  COPYFILE_DISABLE=1 tar --format ustar --uid 0 --gid 0 --uname root --gname wheel -cf - -T files.txt |
  gzip -9 -n > "$output/$name.tar.gz")
cp "$stage/COPYING" "$output/COPYING.txt"
(cd "$output" && shasum -a 256 "$name.tar.gz" COPYING.txt > SHA256SUMS.txt)

echo "==> $output/$name.tar.gz"
cat "$output/SHA256SUMS.txt"
