#!/bin/zsh
# 打包发布版：Apple 芯片 + Intel 通用二进制，ad-hoc 签名，输出 dist/Shotty-<版本>.zip
# 本机日常用 build.sh（用自签证书签名，屏幕录制授权不会因重新构建失效）。
set -e
cd "$(dirname "$0")"
VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" Info.plist)
OUT=dist
APP="$OUT/Shotty.app"
rm -rf "$OUT"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$OUT/tmp"
for arch in arm64 x86_64; do
  swiftc -O -target $arch-apple-macosx14.0 \
    -framework AppKit -framework Carbon -framework ServiceManagement \
    -o "$OUT/tmp/Shotty-$arch" Sources/Shotty/*.swift
done
lipo -create "$OUT/tmp/Shotty-arm64" "$OUT/tmp/Shotty-x86_64" -output "$APP/Contents/MacOS/Shotty"
rm -rf "$OUT/tmp"
cp Info.plist "$APP/Contents/Info.plist"
cp Icon/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
xattr -cr "$APP"
codesign --force --sign - --identifier io.github.yiyanyikong.shotty "$APP"
(cd "$OUT" && ditto -c -k --keepParent Shotty.app "Shotty-$VERSION.zip")
lipo -info "$APP/Contents/MacOS/Shotty"
echo "已打包 $OUT/Shotty-$VERSION.zip"
