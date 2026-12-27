#!/bin/bash
# Finish a release bundle built by Make. No publishing or repository writes here.
set -euo pipefail

: "${RUNNER_TEMP:?}" "${TAG:?}" "${GITHUB_REPOSITORY:?}" "${SPARKLE_PRIVATE_KEY:?}" "${SPARKLE_PUBLIC_KEY:?}"
[[ $TAG =~ ^v?[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "Expected a stable tag like v1.2.3" >&2; exit 1; }
[[ $GITHUB_REPOSITORY =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || exit 1

version=${TAG#v}
home="https://github.com/$GITHUB_REPOSITORY"
archive="Sauce-$version-arm64.zip"
app="$RUNNER_TEMP/build/Sauce.app"
plist="$app/Contents/Info.plist"
sign="$RUNNER_TEMP/tools/sparkle/bin/sign_update"
out="$RUNNER_TEMP/release"
mkdir -p "$out"
cd "$out"
private=$SPARKLE_PRIVATE_KEY
unset SPARKLE_PRIVATE_KEY

plutil -replace CFBundleShortVersionString -string "$version" "$plist"
plutil -replace CFBundleVersion -string "$version" "$plist"
plutil -replace SUFeedURL -string "$home/releases/latest/download/appcast.xml" "$plist"
plutil -replace SUPublicEDKey -string "$SPARKLE_PUBLIC_KEY" "$plist"
plutil -replace SUEnableAutomaticChecks -bool NO "$plist"
plutil -replace SUAllowsAutomaticUpdates -bool NO "$plist"
plutil -replace SUVerifyUpdateBeforeExtraction -bool YES "$plist"
plutil -replace SURequireSignedFeed -bool YES "$plist"
plutil -replace SURequireFeedBundleIdentifier -bool YES "$plist"
plutil -lint "$plist"

if [[ -n ${DEVELOPER_ID:-} ]]; then
    : "${APPLE_ID:?}" "${APPLE_TEAM_ID:?}" "${APPLE_APP_PASSWORD:?}"
    framework="$app/Contents/Frameworks/Sparkle.framework"
    for component in "$framework"/Versions/B/XPCServices/*.xpc "$framework"/Versions/B/{Autoupdate,Updater.app} "$framework" "$app"; do
        codesign --force --options runtime --timestamp --preserve-metadata=entitlements --sign "$DEVELOPER_ID" "$component"
    done
    ditto -c -k --keepParent "$app" "$RUNNER_TEMP/notarize.zip"
    xcrun notarytool submit "$RUNNER_TEMP/notarize.zip" --wait --apple-id "$APPLE_ID" \
        --team-id "$APPLE_TEAM_ID" --password "$APPLE_APP_PASSWORD"
    xcrun stapler staple "$app"
    xcrun stapler validate "$app"
else
    echo "No Developer ID configured. This app will have an ad hoc signature and no notarization."
    codesign --force --sign - --timestamp=none "$app"
fi
codesign --verify --deep --strict "$app"
ditto -c -k --keepParent "$app" "$archive"
shasum -a 256 "$archive" > "$archive.sha256"
signature=$(printf '%s\n' "$private" | "$sign" --ed-key-file - -p "$archive")
# Check with the actual public key embedded in Sauce before publishing.
swift - "$SPARKLE_PUBLIC_KEY" "$signature" "$archive" <<'SWIFT'
import Foundation
import CryptoKit
let args = CommandLine.arguments
guard let raw = Data(base64Encoded: args[1]), let signature = Data(base64Encoded: args[2]),
      let key = try? Curve25519.Signing.PublicKey(rawRepresentation: raw),
      let archive = try? Data(contentsOf: URL(fileURLWithPath: args[3])),
      key.isValidSignature(signature, for: archive) else {
    print("The archive signature does not match the embedded Sparkle public key.")
    exit(1)
}
SWIFT
cat >appcast.xml <<XML
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Sauce</title>
    <sparkle:bundleIdentifier>$(plutil -extract CFBundleIdentifier raw "$plist")</sparkle:bundleIdentifier>
    <item>
      <title>Sauce $version</title>
      <sparkle:version>$version</sparkle:version>
      <sparkle:shortVersionString>$version</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>$(plutil -extract LSMinimumSystemVersion raw "$plist")</sparkle:minimumSystemVersion>
      <enclosure url="$home/releases/download/$TAG/$archive" type="application/octet-stream"
                 sparkle:edSignature="$signature" length="$(stat -f %z "$archive")"/>
    </item>
  </channel>
</rss>
XML
printf '%s\n' "$private" | "$sign" --ed-key-file - appcast.xml
printf '%s\n' "$private" | "$sign" --ed-key-file - --verify appcast.xml
unset private
xmllint --noout appcast.xml
cat >sauce.rb <<RUBY
cask "sauce" do
  version "$version"
  sha256 "$(awk '{print $1}' "$archive.sha256")"

  url "$home/releases/download/${TAG%"$version"}#{version}/Sauce-#{version}-arm64.zip"
  name "Sauce"
  desc "Menu bar organizer and system monitor"
  homepage "$home"

  auto_updates true
  depends_on arch: :arm64
  depends_on macos: :golden_gate

  app "Sauce.app"
end
RUBY
ruby -c sauce.rb
