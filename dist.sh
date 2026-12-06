#!/bin/zsh
# Builds "Churchfront Video.app" signed with your Developer ID and notarized by Apple, so it
# opens on any Mac (Apple silicon or Intel) without a warning. Makes "Churchfront Video.zip" to copy to the other Mac.
#
# One-time setup on this Mac:
#   1. A "Developer ID Application" certificate in your keychain (Xcode > Settings > Accounts >
#      Manage Certificates > + > Developer ID Application). Check with:
#        security find-identity -v -p codesigning
#   2. Save your notarization login once (an app-specific password from appleid.apple.com):
#        xcrun notarytool store-credentials churchfront --apple-id YOUR_APPLE_ID --team-id YOUR_TEAM_ID
#
# Then:  ./dist.sh                 (uses the first Developer ID Application identity it finds)
#    or: SIGN_ID="Developer ID Application: Name (TEAMID)" ./dist.sh
set -e
cd "$(dirname "$0")"
PROFILE=${NOTARY_PROFILE:-churchfront}
SIGN_ID=${SIGN_ID:-$(security find-identity -v -p codesigning | grep "Developer ID Application" | head -1 | sed -E 's/.*"(.*)"/\1/')}
[ -z "$SIGN_ID" ] && { echo "No Developer ID Application certificate found. See the notes at the top of dist.sh."; exit 1; }
echo "Signing as: $SIGN_ID"

# One app for both Apple silicon and Intel Macs.
UNIVERSAL=1 ./build.sh release
APP="Churchfront Video.app"
echo "Built for: $(lipo -archs "$APP/Contents/MacOS/CueVideo")"

# Sign the inside first, then the app, with the hardened runtime and a secure timestamp (both
# required for notarization).
codesign --force --options runtime --timestamp --sign "$SIGN_ID" "$APP/Contents/MacOS/cuevideo-mcp"
codesign --force --options runtime --timestamp --entitlements CueVideo.entitlements --sign "$SIGN_ID" "$APP"
codesign --verify --strict --verbose=2 "$APP"

ZIP="Churchfront Video.zip"
rm -f "$ZIP"
ditto -c -k --keepParent "$APP" "$ZIP"
echo "Sending to Apple for notarization (usually a few minutes)…"
xcrun notarytool submit "$ZIP" --keychain-profile "$PROFILE" --wait
xcrun stapler staple "$APP"
rm -f "$ZIP"
ditto -c -k --keepParent "$APP" "$ZIP"
spctl --assess --type execute --verbose "$APP"
echo "Done: $(pwd)/$ZIP"
