#!/bin/bash
# Build the drag-to-install disk image from the exact signed release ZIP.
set -euo pipefail

usage() {
  echo 'Usage: build-dmg.sh Luma-X.Y.Z-macOS-arm64.zip [output.dmg]' >&2
  echo '       build-dmg.sh --verify Luma-X.Y.Z-macOS-arm64.dmg [--require-notarization]' >&2
  exit 2
}

fail() { echo "$*" >&2; exit 1; }

notarization=false
archive=
case "${1:-}" in
  --verify)
    [[ $# == 2 || ( $# == 3 && $3 == --require-notarization ) ]] || usage
    [[ $# != 3 ]] || notarization=true
    image=$2
    ;;
  *)
    [[ $# == 1 || $# == 2 ]] || usage
    archive=$1
    image=${2:-${archive%.zip}.dmg}
    [[ -f "$archive" ]] || fail "Cannot read archive: $archive"
    [[ ${archive##*/} == "$(basename "$image" .dmg).zip" ]] || usage
    [[ ! -e "$image" && ! -L "$image" ]] || fail "Output already exists: $image"
    ;;
esac
name=${image##*/}
[[ $name =~ ^Luma-([0-9]+\.[0-9]+\.[0-9]+)-macOS-arm64\.dmg$ ]] || usage
version=${BASH_REMATCH[1]}
workspace=$(mktemp -d)
mountpoint="$workspace/volume"
delivery=

cleanup() {
  local status=$?
  if [[ -d $mountpoint && $(stat -f %d "$mountpoint") != "$(stat -f %d "$workspace")" ]]; then
    hdiutil detach "$mountpoint" -quiet || { echo "Could not detach $mountpoint" >&2; exit 1; }
  fi
  rm -rf -- "$workspace"
  [[ -z $delivery ]] || rm -rf -- "$delivery"
  exit "$status"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

if [[ -n ${archive:-} ]]; then
  python3 "$(dirname "$0")/release-asset.py" --verify-only "$archive"
  mkdir "$workspace/source" "$workspace/contents"
  ditto -x -k "$archive" "$workspace/source"
  mv "$workspace/source/Luma.app" "$workspace/contents/Luma.app"
  ln -s /Applications "$workspace/contents/Applications"
  # Compare modes, regular file contents and symlink destinations after mounting.
  /usr/sbin/mtree -c -k type,mode,link,sha256digest -p "$workspace/contents/Luma.app" > "$workspace/files"
  delivery=$(mktemp -d "$(dirname "$image")/.luma-dmg.XXXXXXXX")
  artifact="$delivery/$name"
  hdiutil create -quiet -volname "Luma $version" -fs HFS+ -format UDZO \
    -nospotlight -srcfolder "$workspace/contents" "$artifact"
else
  artifact=$image
fi

hdiutil verify -quiet "$artifact"
mkdir "$mountpoint"
hdiutil attach -readonly -nobrowse -noautoopen -quiet -mountpoint "$mountpoint" "$artifact"
visible=("$mountpoint"/*)
[[ ${#visible[@]} == 2 && $(readlink "$mountpoint/Applications") == /Applications ]] || fail 'Unexpected installer layout'
app="$mountpoint/Luma.app"
[[ -d $app && ! -L $app ]] || fail 'Missing Luma.app'
plist="$app/Contents/Info.plist"
[[ $(plutil -extract CFBundleIdentifier raw "$plist") == org.lumaworkbench.DailyMac ]] || fail 'Unexpected bundle identifier'
[[ $(plutil -extract CFBundleShortVersionString raw "$plist") == "$version" ]] || fail 'Unexpected application version'
lipo -verify_arch arm64 "$app/Contents/MacOS/Luma"
codesign --verify --all-architectures --deep --strict "$app"
if $notarization; then
  xcrun stapler validate "$app"
  /usr/sbin/spctl --assess --type execute "$app"
fi

if [[ -n $delivery ]]; then
  /usr/sbin/mtree -f "$workspace/files" -p "$app"
  hdiutil detach -quiet "$mountpoint"
  mv -n "$artifact" "$image"
  [[ ! -e $artifact ]] || fail "Output already exists: $image"
fi
shasum -a 256 "$image"
