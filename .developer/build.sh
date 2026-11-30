#!/bin/zsh
# Builds .build/automaton with swiftc + clang directly (no SwiftPM needed).
set -euo pipefail
cd "${0:A:h}"
mkdir -p .build/obj
config=${1:-release}
if [[ $config == debug ]]; then copt=(-O0 -g); sopt=(-Onone -g); else copt=(-O2); sopt=(-O); fi

# Some Command Line Tools upgrades leave a stale usr/include/swift/module.modulemap next to
# bridging.modulemap; both define SwiftBridging and every import fails. Mask the stale one.
vfs=()
toolinc="$(dirname "$(dirname "$(xcrun -f swiftc)")")/include/swift"
if [[ -f $toolinc/module.modulemap && -f $toolinc/bridging.modulemap ]]; then
  : > .build/empty.modulemap
  cat > .build/vfs.yaml <<YAML
{"version": 0, "case-sensitive": "false", "roots": [{"type": "directory", "name": "$toolinc",
  "contents": [{"type": "file", "name": "module.modulemap", "external-contents": "$PWD/.build/empty.modulemap"}]}]}
YAML
  vfs=(-vfsoverlay .build/vfs.yaml)
fi

object=.build/obj/CMultitouch-${config}.o
clang $copt -c Sources/CMultitouch/CMultitouch.c -I Sources/CMultitouch/include \
  -mmacosx-version-min=14.0 -o "$object"

extra=()
output=.build/automaton
if [[ $config == local ]]; then
  extra=(-D LICENSED Tools/access/LocalRegistry.swift)
  output=.build/automaton-licensed
elif [[ $config == licensed ]]; then
  extra=(-D LICENSED Sources/AutomatonGUI/Registry.swift .build/RegistryConfig.swift)
  output=.build/automaton-licensed
fi
swiftc $extra $sopt $vfs -swift-version 5 -target arm64-apple-macosx14.0 \
  -module-name Automaton -I Sources/CMultitouch/include \
  -module-cache-path .build/module-cache \
  Sources/Automaton/*.swift "$object" \
  -framework AppKit -framework Vision -framework ScreenCaptureKit -framework IOKit -framework CoreText \
  -o $output

echo "built $PWD/$output"
