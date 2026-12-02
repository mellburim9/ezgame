#!/bin/zsh
set -eu
cd "${0:A:h}"
./build-gui.sh
open "../EZGame Preview.app"
