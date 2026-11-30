#!/bin/zsh
# Build the Mac app and its access-controlled helper.
set -euo pipefail
cd "${0:A:h}"

mkdir -p .build
if [[ ${1:-} == --local ]]; then
  config=local
  registry=(Tools/access/LocalRegistry.swift)
else
  config=licensed
  registry=(Sources/AutomatonGUI/Registry.swift .build/RegistryConfig.swift)
  python3 - "${AUTOMATON_REGISTRY_URL:-}" <<'PYCONFIG'
import base64, sys
from pathlib import Path
from urllib.parse import urlsplit
url = sys.argv[1]
if urlsplit(url).scheme != "https" or not urlsplit(url).hostname or urlsplit(url).path != "/v1/verify":
    sys.exit("Set AUTOMATON_REGISTRY_URL to your deployed HTTPS /v1/verify endpoint")
encoded = base64.b64encode(url.encode()).decode()
Path(".build/RegistryConfig.swift").write_text('import Foundation\nlet remoteRegistry = String(decoding: Data(base64Encoded: "' + encoded + '")!, as: UTF8.self)\n')
PYCONFIG
fi
./build.sh $config

vfs=()
[[ -f .build/vfs.yaml ]] && vfs=(-vfsoverlay .build/vfs.yaml)
common=(-O $vfs -swift-version 5 -target arm64-apple-macosx14.0 -module-cache-path .build/module-cache)

swiftc $common -parse-as-library -module-name AutomatonGUI Sources/AutomatonGUI/{AutomatonApp,Runner,Settings,QuickStart,AccessSession}.swift $registry \
  -framework AppKit -framework SwiftUI -framework IOKit -o .build/AutomatonApp

app=../EZGame.app
rm -rf $app
mkdir -p $app/Contents/MacOS $app/Contents/Resources
cp docs/logo.jpeg $app/Contents/Resources/logo.jpeg
cp .build/AutomatonApp $app/Contents/MacOS/AutomatonApp
cp .build/automaton-licensed $app/Contents/MacOS/automaton
cat > $app/Contents/Info.plist <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleLocalizations</key><array><string>en</string></array>
  <key>CFBundleName</key><string>EZGame</string>
  <key>CFBundleDisplayName</key><string>EZGame</string>
  <key>CFBundleIdentifier</key><string>local.ezgame.app</string>
  <key>CFBundleExecutable</key><string>AutomatonApp</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
# Ad-hoc signature, so the Accessibility / Screen Recording permissions stick to the app.
codesign --force --deep --sign - $app

echo "built $(pwd)/$app"

