#!/bin/bash
# swift test с swift-testing из Command Line Tools (полный Xcode не нужен).
cd "$(dirname "$0")" || exit 1
F=/Library/Developer/CommandLineTools/Library/Developer/Frameworks
U=/Library/Developer/CommandLineTools/Library/Developer/usr/lib
exec swift test -Xswiftc -F"$F" -Xlinker -F"$F" -Xlinker -rpath -Xlinker "$F" -Xlinker -rpath -Xlinker "$U" "$@"
