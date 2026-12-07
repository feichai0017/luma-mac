#!/bin/bash
# Publish an existing, verified artifact to its existing version tag.
set -euo pipefail
if [ "$#" -ne 2 ]; then
  echo "Usage: Scripts/publish-release.sh Luma-X.Y.Z-macOS-arm64.zip release-notes.md" >&2
  exit 2
fi

root="$(cd "$(dirname "$0")/.." && pwd)"
asset="$1"
notes="$2"
file="$(basename "$asset")"
version="${file#Luma-}"
version="${version%-macOS-arm64.zip}"
tag="v$version"
repo=feichai0017/luma-mac
test -s "$notes"
scratch="$(mktemp -d)"
trap 'rm -rf -- "$scratch"' EXIT
mkdir "$scratch/downloaded"
cp "$asset" "$scratch/$file"
asset="$scratch/$file"
python3 "$root/Scripts/release-asset.py" "$asset"
gh api --hostname github.com -H 'Accept: application/vnd.github.raw+json' \
  "repos/$repo/contents/Casks/luma-mac.rb?ref=$tag" > "$scratch/tagged-cask.rb"
if ! cmp -s "$scratch/tagged-cask.rb" "$root/Casks/luma-mac.rb"; then
  echo "The cask at the GitHub tag differs from the cask verified against the archive." >&2
  exit 1
fi

digest="$(shasum -a 256 < "$asset" | awk '{ print $1 }')"
printf '%s  %s\n' "$digest" "$file" > "$scratch/SHA256SUMS"
gh release create "$tag" "$asset" "$scratch/SHA256SUMS" --repo "$repo" --verify-tag \
  --title "Luma $version" --notes-file "$notes"

gh release download "$tag" --repo "$repo" --pattern "$file" --dir "$scratch/downloaded"
cmp "$asset" "$scratch/downloaded/$file"
echo "Verified the published asset byte-for-byte."
