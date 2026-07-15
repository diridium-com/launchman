#!/bin/sh
# Assemble dist/launchman.app from the release binary. No Xcode project is
# involved; the bundle is built by hand so the repo stays a plain Swift
# package.
set -eu
cd "$(dirname "$0")/.."

VERSION=$(cat VERSION)

swift build -c release
BIN_PATH="$(swift build -c release --show-bin-path)/launchman"

if [ ! -x "$BIN_PATH" ]; then
	echo "error: release binary missing or not executable: $BIN_PATH" >&2
	exit 1
fi

APP=dist/launchman.app

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_PATH" "$APP/Contents/MacOS/launchman"
# Drop debug-map (OSO) and local symbols; must happen before codesign.
strip -Sx "$APP/Contents/MacOS/launchman"

cat > "$APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleDevelopmentRegion</key>
	<string>en</string>
	<key>CFBundleExecutable</key>
	<string>launchman</string>
	<key>CFBundleIdentifier</key>
	<string>com.diridium.launchman</string>
	<key>CFBundleInfoDictionaryVersion</key>
	<string>6.0</string>
	<key>CFBundleName</key>
	<string>launchman</string>
	<key>CFBundleDisplayName</key>
	<string>launchman</string>
	<key>CFBundlePackageType</key>
	<string>APPL</string>
	<key>CFBundleShortVersionString</key>
	<string>${VERSION}</string>
	<key>CFBundleVersion</key>
	<string>${VERSION}</string>
	<key>LSMinimumSystemVersion</key>
	<string>14.0</string>
	<key>LSApplicationCategoryType</key>
	<string>public.app-category.utilities</string>
	<key>NSPrincipalClass</key>
	<string>NSApplication</string>
	<key>NSHumanReadableCopyright</key>
	<string>MPL-2.0. A Diridium project.</string>
	<key>NSHighResolutionCapable</key>
	<true/>
</dict>
</plist>
EOF

printf 'APPL????' > "$APP/Contents/PkgInfo"

codesign --force --sign - "$APP"
echo "Assembled $APP (version $VERSION)"
