#!/bin/zsh
# Builds a signed, notarized Sweep.dmg and publishes it as a GitHub release.
# Uses the Apple account signed in to Xcode, so no passwords are needed here.
#
# Usage: Tools/release.sh 1.1
set -euo pipefail

VERSION=${1:?Pass a version, like 1.1}
cd "$(dirname "$0")/.."

ARCHIVE=build/Sweep.xcarchive
rm -rf "$ARCHIVE" build/export build/notarized build/dmg build/Sweep-*.dmg

echo "Setting version $VERSION"
sed -i '' -E "s/MARKETING_VERSION: \".*\"/MARKETING_VERSION: \"$VERSION\"/" project.yml
BUILD=$(git rev-list --count HEAD)
sed -i '' -E "s/CURRENT_PROJECT_VERSION: .*/CURRENT_PROJECT_VERSION: $BUILD/" project.yml
xcodegen generate -q

echo "Archiving"
xcodebuild -project Sweep.xcodeproj -scheme Sweep -configuration Release \
  -archivePath "$ARCHIVE" -allowProvisioningUpdates archive -quiet

echo "Signing with Developer ID and sending to Apple for notarization"
xcodebuild -exportArchive -archivePath "$ARCHIVE" -exportOptionsPlist ExportOptions.plist \
  -exportPath build/export -allowProvisioningUpdates -quiet

echo "Waiting for Apple (usually a few minutes)"
until xcodebuild -exportNotarizedApp -archivePath "$ARCHIVE" -exportPath build/notarized >/dev/null 2>&1; do
  sleep 30
done

echo "Making the disk image"
mkdir -p build/dmg
cp -R build/notarized/Sweep.app build/dmg/
ln -s /Applications build/dmg/Applications
DMG=build/Sweep-$VERSION.dmg
hdiutil create -volname "Sweep $VERSION" -srcfolder build/dmg -ov -format UDZO "$DMG" -quiet
spctl -a -t exec -vv build/notarized/Sweep.app

echo "Publishing GitHub release v$VERSION"
git add project.yml Sweep.xcodeproj
git commit -q -m "Release $VERSION" || true
git push -q
gh release create "v$VERSION" "$DMG" --title "Sweep $VERSION" --notes "Download Sweep-$VERSION.dmg, open it, and drag Sweep to Applications."
