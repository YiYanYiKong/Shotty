#!/bin/zsh
# 构建并安装 Shotty.app 到 ~/Applications。
# 用钥匙串里的自签名证书 "Shotty Local Signing" 签名，这样重新构建后屏幕录制授权不会失效；
# 找不到证书时退回 ad-hoc 签名（每次构建都要重新授权）。
# - 本机只有 Command Line Tools，SwiftPM 链接清单会失败，所以直接用 swiftc。
# - 项目在 iCloud 同步的 Documents 里，iCloud 会给 .app 加 FinderInfo 导致签名失败，
#   所以 .app 生成在 ~/Applications（不同步）。
set -e
cd "$(dirname "$0")"
APP="$HOME/Applications/Shotty.app"
pkill -x Shotty 2>/dev/null || true
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
swiftc -O -target arm64-apple-macosx14.0 \
  -framework AppKit -framework Carbon -framework ServiceManagement \
  -o "$APP/Contents/MacOS/Shotty" Sources/Shotty/*.swift
cp Info.plist "$APP/Contents/Info.plist"
cp Icon/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"   # 图标由 Icon/make_icon.swift 生成
xattr -cr "$APP"
IDENTITY="Shotty Local Signing"
if security find-certificate -c "$IDENTITY" >/dev/null 2>&1; then
  codesign --force --sign "$IDENTITY" --identifier io.github.yiyanyikong.shotty "$APP"
else
  echo "⚠️ 没找到证书「$IDENTITY」，改用 ad-hoc 签名"
  codesign --force --sign - --identifier io.github.yiyanyikong.shotty "$APP"
fi
echo "已安装 $APP"
