#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
root="$PWD/.local"
mkdir -p "$root"/{home,tmp,cache,modules}
export HOME="$root/home" CFFIXED_USER_HOME="$root/home" TMPDIR="$root/tmp/"
export XDG_CACHE_HOME="$root/cache" CLANG_MODULE_CACHE_PATH="$root/modules" SWIFT_MODULECACHE_PATH="$root/modules"
flags=(-swift-version 5 -module-cache-path "$root/modules" -j 1 -target "$(uname -m)-apple-macosx13.0")
swiftc "${flags[@]}" -module-name Wallpaper -enable-library-evolution -emit-module Bridge/Wallpaper.swift -emit-module-path "$root/Wallpaper.swiftmodule"
clang -fobjc-arc -mmacosx-version-min=13.0 -c Bridge/Clock.m -o "$root/Clock.o"
bridge=(-I "$root" -import-objc-header Bridge/Clock.h "$root/Clock.o"
        -F "$(xcrun --show-sdk-path)/System/Library/PrivateFrameworks" -Xlinker -weak_framework -Xlinker Wallpaper)
if [[ ${1:-} == test ]]; then
    swiftc "${flags[@]}" "${bridge[@]}" Sources/{Display,Control,Panel,Store,Glyph,Frame,Brightness}.swift Tests/main.swift -o "$root/check"
    "$root/check"
    exit
fi
app="$PWD/Best Display.app"
swiftc "${flags[@]}" "${bridge[@]}" Sources/*.swift -o "$root/BestDisplay"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$root/BestDisplay.iconset"
swiftc "${flags[@]}" Sources/Glyph.swift script/Icon.swift -o "$root/icon"
"$root/icon"
iconutil -c icns "$root/BestDisplay.iconset" -o "$app/Contents/Resources/BestDisplay.icns"
cp Info.plist "$app/Contents/"
cp "$root/BestDisplay" "$app/Contents/MacOS/BestDisplay.new"
mv -f "$app/Contents/MacOS/BestDisplay.new" "$app/Contents/MacOS/BestDisplay"
codesign --force --sign - --identifier local.bestdisplay.menubar "$app"
codesign --verify --strict "$app"
echo "$app"
