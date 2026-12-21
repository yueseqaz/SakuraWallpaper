#!/bin/bash

APP_NAME="SakuraWallpaper"
BUILD_DIR="${BUILD_DIR:-build}"
APP_DIR="$BUILD_DIR/$APP_NAME.app"
DEFAULT_APP_VERSION="2.1.3"
APP_VERSION="${APP_VERSION:-$DEFAULT_APP_VERSION}"

# 只清理本次构建的应用，保留构建目录中的其他版本。
rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS"
mkdir -p "$APP_DIR/Contents/Resources"

# 编译为通用二进制 (Universal Binary)
# 同时支持 Apple Silicon (arm64) 和 Intel (x86_64) Mac
# 使用 -target + -sdk 而不是 -arch，因为 -arch 需要完整 Xcode，
# 而 -target 在仅有 Command Line Tools 的环境下也能交叉编译

SOURCES=(
    # Core library
    Sources/SakuraWallpaperCore/Screen_Config.swift
    Sources/SakuraWallpaperCore/SettingsManager.swift
    Sources/SakuraWallpaperCore/WallpaperBehavior.swift
    Sources/SakuraWallpaperCore/MediaType.swift
    Sources/SakuraWallpaperCore/PlaylistBuilder.swift
    Sources/SakuraWallpaperCore/AsyncWorkLimiter.swift
    Sources/SakuraWallpaperCore/Localization.swift
    Sources/SakuraWallpaperCore/PerformanceMonitor.swift
    Sources/SakuraWallpaperCore/ScreenPlayer.swift
    Sources/SakuraWallpaperCore/WallpaperManager.swift
    Sources/SakuraWallpaperCore/ThumbnailItem.swift
    Sources/SakuraWallpaperCore/ThumbnailProvider.swift
    Sources/SakuraWallpaperCore/LegacyWallpaperSelection.swift
    Sources/SakuraWallpaperCore/FeaturedWallpaperCatalog.swift
    Sources/SakuraWallpaperCore/FeaturedWallpaperFile.swift
    # App target
    Sources/SakuraWallpaper/LucideIcon.swift
    Sources/SakuraWallpaper/MainWindowController.swift
    Sources/SakuraWallpaper/WallpaperStudioView.swift
    Sources/SakuraWallpaper/StudioPreviewSurface.swift
    Sources/SakuraWallpaper/FeaturedWallpaperBrowser.swift
    Sources/SakuraWallpaper/WebPEncoder.swift
    Sources/SakuraWallpaper/UpdateChecker.swift
    Sources/SakuraWallpaper/WallpaperUploaderView.swift
    Sources/SakuraWallpaper/AboutWindowController.swift
    Sources/SakuraWallpaper/AppDelegate.swift
    Sources/SakuraWallpaper/main.swift
)

FRAMEWORKS=(
    -framework Cocoa
    -framework AVKit
    -framework AVFoundation
    -framework ServiceManagement
    -framework ImageIO
    -framework IOKit
)

SDK_PATH=$(xcrun --show-sdk-path)
DEPLOYMENT_TARGET="12.0"
BINARY="$APP_DIR/Contents/MacOS/$APP_NAME"

echo "Compiling for arm64 (Apple Silicon)..."
swiftc -target arm64-apple-macosx"$DEPLOYMENT_TARGET" -sdk "$SDK_PATH" \
    -o "${BINARY}_arm64" \
    "${SOURCES[@]}" \
    "${FRAMEWORKS[@]}"
if [ ! -f "${BINARY}_arm64" ]; then
  echo "arm64 app compilation failed" >&2
  exit 1
fi

echo "Compiling for x86_64 (Intel)..."
SWIFTC_PATH=$(xcrun --find swiftc)
SWIFT_COMPAT_TOOLCHAIN=$(cd "$(dirname "$SWIFTC_PATH")/.." && pwd)/lib/swift/macosx/libswiftCompatibility56.a
SWIFT_COMPAT_SDK="$SDK_PATH/usr/lib/swift/macosx/libswiftCompatibility56.a"
CAN_BUILD_X86=0
for compat in "$SWIFT_COMPAT_TOOLCHAIN" "$SWIFT_COMPAT_SDK"; do
  if [ -f "$compat" ] && lipo -info "$compat" 2>/dev/null | grep -q "x86_64"; then
    CAN_BUILD_X86=1
    break
  fi
done
if [ "$CAN_BUILD_X86" = "1" ]; then
  if ! swiftc -target x86_64-apple-macosx"$DEPLOYMENT_TARGET" -sdk "$SDK_PATH" \
      -o "${BINARY}_x86_64" \
      "${SOURCES[@]}" \
      "${FRAMEWORKS[@]}"; then
    echo "x86_64 compilation failed" >&2
    if [ "${REQUIRE_UNIVERSAL:-0}" = "1" ]; then exit 1; fi
    rm -f "${BINARY}_x86_64"
  fi
else
  echo "Skipping x86_64: installed Swift compatibility libraries are arm64-only."
  if [ "${REQUIRE_UNIVERSAL:-0}" = "1" ]; then
    echo "Universal binary is required, but x86_64 Swift compatibility libraries are unavailable." >&2
    exit 1
  fi
fi

echo "Creating universal binary..."
if [ -f "${BINARY}_x86_64" ]; then
  lipo -create -output "$BINARY" \
      "${BINARY}_arm64" \
      "${BINARY}_x86_64"
else
  # The Apple Command Line Tools installed on Apple Silicon may not ship the
  # Intel Swift compatibility libraries. Keep an arm64 app usable in that
  # environment instead of discarding the successful native build.
  cp "${BINARY}_arm64" "$BINARY"
fi

rm -f "${BINARY}_arm64" "${BINARY}_x86_64"

echo "Verifying universal binary..."
lipo -info "$BINARY"

# 复制资源
cp -R Resources "$APP_DIR/Contents/"

# 复制图标
cp Assets/AppIcon.icns "$APP_DIR/Contents/Resources/"

# 打包 libwebp 用于生成 WebP 浏览图（运行时 dlopen，缺失时自动回退 JPEG）
WEBP_PREFIX=""
if command -v brew >/dev/null 2>&1; then
    WEBP_PREFIX="$(brew --prefix webp 2>/dev/null || true)"
fi
for webp_dir in "$WEBP_PREFIX/lib" "/opt/homebrew/lib" "/usr/local/lib"; do
    if [ -f "$webp_dir/libwebp.7.dylib" ]; then
        mkdir -p "$APP_DIR/Contents/Frameworks"
        cp -L "$webp_dir/libwebp.7.dylib" "$APP_DIR/Contents/Frameworks/libwebp.7.dylib"
        if [ -f "$webp_dir/libsharpyuv.0.dylib" ]; then
            cp -L "$webp_dir/libsharpyuv.0.dylib" "$APP_DIR/Contents/Frameworks/libsharpyuv.0.dylib"
        fi
        install_name_tool -change @rpath/libsharpyuv.0.dylib @loader_path/libsharpyuv.0.dylib "$APP_DIR/Contents/Frameworks/libwebp.7.dylib" 2>/dev/null || true
        break
    fi
done

# 创建 Info.plist
cat > "$APP_DIR/Contents/Info.plist" << EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key>
    <string>$APP_NAME</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.sakura.wallpaper</string>
    <key>CFBundleName</key>
    <string>$APP_NAME</string>
    <key>CFBundleVersion</key>
    <string>$APP_VERSION</string>
    <key>CFBundleShortVersionString</key>
    <string>$APP_VERSION</string>
    <key>LSMinimumSystemVersion</key>
    <string>12.0</string>
    <key>LSUIElement</key>
    <true/>
</dict>
</plist>
EOF

# 资源和 Info.plist 写入完成后再签名，避免后续写入破坏签名封装。
echo "Code signing..."
codesign --sign - --entitlements SakuraWallpaper.entitlements --force --deep "$APP_DIR"

echo "Done! App: $APP_DIR"

# 打包 DMG（传入 dmg 参数）
if [ "$1" = "dmg" ]; then
    echo "Creating DMG..."
    DMG_TMP="dmg_tmp"
    rm -rf "$DMG_TMP" "$APP_NAME.dmg"

    # 压缩背景图
    python3 -c "
from PIL import Image
img = Image.open('Assets/bg.jpg')
img = img.resize((500, 320), Image.LANCZOS)
img.save('bg.png', optimize=True)
"

    # 准备内容
    mkdir -p "$DMG_TMP"
    cp -R "$APP_DIR" "$DMG_TMP/"

    # 用 create-dmg 打包（需 brew install create-dmg）
    create-dmg \
      --volname "$APP_NAME" \
      --volicon "Assets/AppIcon.icns" \
      --background "bg.png" \
      --window-pos 100 100 \
      --window-size 500 320 \
      --icon-size 80 \
      --icon "$APP_NAME.app" 130 160 \
      --hide-extension "$APP_NAME.app" \
      --app-drop-link 360 160 \
      "$APP_NAME.dmg" \
      "$DMG_TMP" 2>&1 | grep -v "hdiutil does not support"

    rm -f bg.png
    rm -rf "$DMG_TMP"
    echo "Done! DMG: $APP_NAME.dmg"
fi
