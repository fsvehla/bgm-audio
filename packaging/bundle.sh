#!/bin/sh
# Builds target/<profile>/Ambience.app around the SwiftPM binary and signs it.
# Release builds are universal (arm64 + x86_64), debug builds are for this Mac only.
#
# Usage: packaging/bundle.sh [debug|release]
#
# Signing:
#   SIGN_IDENTITY=<sha1|name>  identity to sign with; default: the newest valid
#                              "Developer ID Application" certificate in the keychain,
#                              or ad-hoc ("-") if there is none.
#   SIGN_IDENTITY=-            force ad-hoc signing (local use only).
# Notarization (release only, needs a Developer ID signature):
#   NOTARIZE=1                 submit to Apple, wait, staple the ticket.
#   NOTARY_PROFILE=<name>      notarytool keychain profile (default: notary). Create once:
#                              xcrun notarytool store-credentials notary --apple-id <id> --team-id <team>
set -eu
profile="${1:-release}"
cd "$(dirname "$0")/.."

# Newest valid Developer ID Application identity, by certificate start date.
newest_developer_id() {
  tmp=$(mktemp -d)
  valid=$(security find-identity -v -p codesigning | awk '/"Developer ID Application/ {print $2}')
  security find-certificate -a -p -c "Developer ID Application" 2>/dev/null |
    awk -v dir="$tmp" '/BEGIN CERTIFICATE/ {n++} {print > (dir "/c" n ".pem")}'
  best="" best_start=0
  for pem in "$tmp"/c*.pem; do
    [ -f "$pem" ] || continue
    sha=$(openssl x509 -in "$pem" -noout -fingerprint -sha1 | sed 's/.*=//; s/://g')
    echo "$valid" | grep -qx "$sha" || continue
    start=$(openssl x509 -in "$pem" -noout -startdate | sed 's/notBefore=//')
    start=$(date -j -f "%b %e %T %Y %Z" "$start" +%s)
    if [ "$start" -gt "$best_start" ]; then best="$sha" best_start="$start"; fi
  done
  rm -rf "$tmp"
  echo "$best"
}

case "$profile" in
  release) config=release archs="arm64 x86_64" ;;
  debug) config=debug archs=$(uname -m) ;;
  *) echo "usage: $0 [debug|release]" >&2; exit 1 ;;
esac

# Sparkle (updates): pinned download, see packaging/sparkle/fetch.sh. The app links
# against it (Package.swift), so it has to be there before the build.
packaging/sparkle/fetch.sh

# Builds one architecture and prints the binary's path. The deployment target comes
# from Package.swift (the same as LSMinimumSystemVersion). SwiftPM records it as the
# SDK version too; the linker flag puts the real SDK version there, which is what
# AppKit looks at to decide how current the app's look and behaviour may be.
min_os=$(/usr/libexec/PlistBuddy -c "Print :LSMinimumSystemVersion" packaging/Info.plist)
sdk=$(xcrun --sdk macosx --show-sdk-version)
build() {
  set -- -c "$config" --triple "$1-apple-macosx$min_os" --product Ambience \
    -Xlinker -platform_version -Xlinker macos -Xlinker "$min_os" -Xlinker "$sdk"
  swift build "$@" >&2
  echo "$(swift build "$@" --show-bin-path)/Ambience"
}

app="target/$profile/Ambience.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$app/Contents/Frameworks"
cp packaging/Info.plist "$app/Contents/Info.plist"
# Icon is rendered from packaging/icon/icon.html by packaging/icon/render.sh.
cp packaging/icon/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"
# swift build puts the product of every --triple in the same folder (.build/out/Products/
# <Config>), so each architecture's binary is copied aside before the next build.
slices=$(mktemp -d)
trap 'rm -rf "$slices"' EXIT
for arch in $archs; do
  cp "$(build "$arch")" "$slices/$arch"
done
lipo -create "$slices"/* -output "$app/Contents/MacOS/Ambience"

# The XPC services are only needed by sandboxed apps; this one isn't, so leave them out.
sparkle="$app/Contents/Frameworks/Sparkle.framework"
ditto packaging/sparkle/dist/Sparkle.framework "$sparkle"
rm -rf "$sparkle/Versions/B/XPCServices" "$sparkle/XPCServices"

identity="${SIGN_IDENTITY:-$(newest_developer_id)}"
identity="${identity:--}"
# Sign nested code first, the app last (no --deep: it signs in the wrong order).
sign() {
  if [ "$identity" = - ]; then
    codesign --force --sign - "$@"
  else
    codesign --force --options runtime --timestamp --sign "$identity" "$@"
  fi
}
sign "$sparkle/Versions/B/Autoupdate"
sign "$sparkle/Versions/B/Updater.app"
sign "$sparkle"

if [ "$identity" = - ]; then
  codesign --force --sign - "$app"
  echo "signed ad-hoc (local use only)" >&2
else
  # Hardened runtime + secure timestamp: required for notarization.
  codesign --force --options runtime --timestamp --sign "$identity" "$app"
  codesign --verify --strict --verbose=1 "$app" >&2
  echo "signed with $(codesign -dvv "$app" 2>&1 | sed -n 's/^Authority=//p' | head -1)" >&2
fi

if [ "${NOTARIZE:-0}" = 1 ]; then
  [ "$identity" != - ] || { echo "notarization needs a Developer ID signature" >&2; exit 1; }
  zip="target/$profile/Ambience.zip"
  ditto -c -k --keepParent "$app" "$zip"
  xcrun notarytool submit "$zip" --keychain-profile "${NOTARY_PROFILE:-notary}" --wait
  xcrun stapler staple "$app"
  rm -f "$zip"
  spctl --assess --type execute --verbose=2 "$app" >&2
fi
echo "$app"
