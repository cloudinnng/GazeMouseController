#!/bin/zsh
set -eu
cd "${0:A:h}"
app="build/眼控鼠标.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" build/ModuleCache
if [[ ! -f Assets/AppIcon.icns || Assets/AppIcon.png -nt Assets/AppIcon.icns ]]; then
    icons="build/AppIcon.iconset"
    mkdir -p "$icons"
    for points in 16 32 128 256 512; do
        sips -z "$points" "$points" Assets/AppIcon.png --out "$icons/icon_${points}x${points}.png" >/dev/null
        pixels=$((points * 2))
        sips -z "$pixels" "$pixels" Assets/AppIcon.png --out "$icons/icon_${points}x${points}@2x.png" >/dev/null
    done
    iconutil -c icns "$icons" -o Assets/AppIcon.icns
fi
cp Assets/AppIcon.icns "$app/Contents/Resources/"
swiftc -module-cache-path build/ModuleCache -O Sources/*.swift -o "$app/Contents/MacOS/GazeMouseController"
plutil -lint Info.plist
cp Info.plist "$app/Contents/Info.plist"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
echo "构建完成：$PWD/$app"
