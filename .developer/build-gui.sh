#!/bin/zsh
# Build the Mac app and its scan helper.
set -euo pipefail
cd "${0:A:h}"

mkdir -p .build
./build.sh release

vfs=()
[[ -f .build/vfs.yaml ]] && vfs=(-vfsoverlay .build/vfs.yaml)
common=(-O $vfs -swift-version 5 -target arm64-apple-macosx14.0 -module-cache-path .build/module-cache)

swiftc $common -parse-as-library -module-name AutomatonGUI Sources/Automaton/{AppError,ClaudeCode,Elements,ScanActivity}.swift Sources/AutomatonGUI/{AutomatonApp,Runner,Settings,QuickStart,WrittenAnswers}.swift \
  -framework AppKit -framework SwiftUI -framework IOKit -o .build/AutomatonApp

app="../EZGame Preview.app"
rm -rf $app
mkdir -p $app/Contents/MacOS $app/Contents/Resources
cp docs/logo.jpeg $app/Contents/Resources/logo.jpeg
cp .build/AutomatonApp $app/Contents/MacOS/AutomatonApp
cp .build/automaton $app/Contents/MacOS/automaton
cat > $app/Contents/Info.plist <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleLocalizations</key><array><string>en</string></array>
  <key>CFBundleName</key><string>EZGame Preview</string>
  <key>CFBundleDisplayName</key><string>EZGame Preview</string>
  <key>CFBundleIdentifier</key><string>local.ezgame.designpreview</string>
  <key>CFBundleExecutable</key><string>AutomatonApp</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSUIElement</key><true/>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
# Ad-hoc signature, so the Accessibility / Screen Recording permissions stick to the app.
codesign --force --deep --sign - $app

echo "built $(pwd)/$app"

