#!/usr/bin/env bash
# Builds "uv GitLab Auth.app" into build/, ad-hoc signed.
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
</dict>
</plist>
EOF

# The daily renewal. AssociatedBundleIdentifiers makes Login Items show it under the app's name.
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
echo "$APP"
