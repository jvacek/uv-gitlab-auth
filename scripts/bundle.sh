#!/usr/bin/env bash
# Builds "uv GitLab Auth.app" into build/, ad-hoc signed, and zips it to build/uv-gitlab-auth.zip.
# Usage: scripts/bundle.sh <version>
set -euo pipefail

VERSION=${1:?usage: scripts/bundle.sh <version>}
ID=io.github.jvacek.uv-gitlab-auth
EXECUTABLE=uv-gitlab-auth
cd "$(dirname "$0")/.."

swift build -c release --arch arm64 --arch x86_64
PRODUCTS=$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)

APP="build/uv GitLab Auth.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Frameworks" "$APP/Contents/Library/LaunchAgents" "$APP/Contents/Resources"
cp "$PRODUCTS/UVGitLabAuth" "$APP/Contents/MacOS/$EXECUTABLE"
# SwiftPM leaves the build machine's toolchain folders in the library search path, ahead of
# Frameworks. On a user's Mac those are folders anyone could fill, so only the two the app needs stay.
otool -l "$APP/Contents/MacOS/$EXECUTABLE" | sed -n 's/^ *path \(.*\) (offset [0-9]*)$/\1/p' | sort -u |
  while IFS= read -r rpath; do
    case "$rpath" in
      /usr/lib/swift | @executable_path/../Frameworks) ;;
      *) install_name_tool -delete_rpath "$rpath" "$APP/Contents/MacOS/$EXECUTABLE" ;;
    esac
  done
cp -R "$PRODUCTS/Sparkle.framework" "$APP/Contents/Frameworks/"

# Liquid Glass icon (Assets.car) for macOS 26 and later, AppIcon.icns for earlier versions.
# actool reports errors on stdout, so show its output when it fails.
if ! icon_log=$(xcrun actool AppIcon.icon --compile "$APP/Contents/Resources" --platform macosx \
    --minimum-deployment-target 13.0 --app-icon AppIcon \
    --output-partial-info-plist build/icon-info.plist --output-format human-readable-text 2>&1); then
    echo "$icon_log" >&2
    exit 1
fi

cat > "$APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>$ID</string>
    <key>CFBundleName</key><string>uv GitLab Auth</string>
    <key>CFBundleDisplayName</key><string>uv GitLab Auth</string>
    <key>CFBundleExecutable</key><string>$EXECUTABLE</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundleIconName</key><string>AppIcon</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$VERSION</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>SUFeedURL</key><string>https://github.com/jvacek/uv-gitlab-auth/releases/latest/download/appcast.xml</string>
    <key>SUPublicEDKey</key><string>$(cat sparkle-public-key)</string>
    <key>SUEnableAutomaticChecks</key><true/>
    <key>SUScheduledCheckInterval</key><integer>604800</integer>
    <key>SUAutomaticallyUpdate</key><true/>
    <!-- The app is only ad-hoc signed, so the EdDSA signature is all that vouches for an update.
         Check it before unpacking anything, and sign the feed too. generate_appcast signs the feed
         by itself once an update asks for it here. -->
    <key>SUVerifyUpdateBeforeExtraction</key><true/>
    <key>SURequireSignedFeed</key><true/>
</dict>
</plist>
EOF

# The SMAppService agent versions before 0.4 used for the daily renewal. The app now writes a plain
# launch agent to ~/Library/LaunchAgents instead, but needs this file to unregister the old one.
# Remove once nobody upgrades from 0.3 or earlier.
cat > "$APP/Contents/Library/LaunchAgents/$ID.renew.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key><string>$ID.renew</string>
    <key>BundleProgram</key><string>Contents/MacOS/$EXECUTABLE</string>
    <key>ProgramArguments</key><array><string>$EXECUTABLE</string><string>--renew</string></array>
    <key>AssociatedBundleIdentifiers</key><array><string>$ID</string></array>
    <key>StartCalendarInterval</key><dict><key>Hour</key><integer>10</integer><key>Minute</key><integer>0</integer></dict>
    <key>RunAtLoad</key><true/>
</dict>
</plist>
EOF

codesign --force --deep --sign - "$APP"
# ditto, as zip and upload-artifact would flatten the symlinks in Sparkle.framework.
ditto -c -k --keepParent "$APP" build/uv-gitlab-auth.zip
echo "$APP"
