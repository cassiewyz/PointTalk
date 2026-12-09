#!/bin/zsh
# 编译 PointTalk 并装到 ~/Applications/PointTalk.app
set -e
cd "$(dirname "$0")"
APP=build/PointTalk.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

swiftc -O -target arm64-apple-macosx14.0 \
  -framework Cocoa -framework AVFoundation -framework Speech -framework ScreenCaptureKit -framework Vision \
  Sources/*.swift -o "$APP/Contents/MacOS/PointTalk"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>local.pointtalk</string>
  <key>CFBundleName</key><string>PointTalk</string>
  <key>CFBundleExecutable</key><string>PointTalk</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.2.0</string>
  <key>CFBundleVersion</key><string>2</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSMicrophoneUsageDescription</key><string>按住右 Option 说话时录下你的声音，在本机转成文字。</string>
  <key>NSSpeechRecognitionUsageDescription</key><string>用 Mac 自带的离线语音识别把你说的话转成文字，并得到每个词的时间点。</string>
</dict></plist>
PLIST

# 用固定的本机证书签名（单独的钥匙串 ~/Library/Keychains/pointtalk.keychain-db），这样重新编译后系统权限不会失效
KC=~/Library/Keychains/pointtalk.keychain-db
if [ -f "$KC" ]; then
  security unlock-keychain -p pointtalk "$KC"
  # codesign 只在钥匙串搜索列表里找证书，确保这个钥匙串在列表中（保留原有的）
  if ! security list-keychains -d user | grep -q pointtalk.keychain-db; then
    security list-keychains -d user -s $(security list-keychains -d user | tr -d '"') "$KC"
  fi
  ID=$(security find-identity -p codesigning "$KC" | awk '/PointTalk Local Signing/{print $2; exit}')
  codesign --force --sign "$ID" --identifier local.pointtalk "$APP"
else
  echo "警告：没有找到本机签名证书，改用临时签名（重新编译后需要重新授权）"
  codesign --force --sign - --identifier local.pointtalk "$APP"
fi
mkdir -p ~/Applications
rm -rf ~/Applications/PointTalk.app
cp -R "$APP" ~/Applications/PointTalk.app
echo "已安装到 ~/Applications/PointTalk.app"
