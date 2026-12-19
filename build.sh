#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_DIR="$SCRIPT_DIR/build/DisplayToggle.app"
MACOS_DIR="$APP_DIR/Contents/MacOS"
BIN_PATH="$MACOS_DIR/DisplayToggle"

rm -rf "$APP_DIR"
mkdir -p "$MACOS_DIR"

echo "正在編譯 DisplayToggle..."
swiftc \
  -O \
  -framework AppKit \
  -framework CoreGraphics \
  -framework Foundation \
  -framework IOKit \
  "$SCRIPT_DIR/DisplayManager.swift" \
  "$SCRIPT_DIR/MenuBarApp.swift" \
  "$SCRIPT_DIR/main.swift" \
  -o "$BIN_PATH"

cp "$SCRIPT_DIR/Info.plist" "$APP_DIR/Contents/Info.plist"

if command -v codesign >/dev/null 2>&1; then
  codesign --force --deep --sign - "$APP_DIR" >/dev/null 2>&1 || true
fi

echo "編譯完成: $APP_DIR"
echo ""
echo "啟動選單列 App:"
echo "  open \"$APP_DIR\""
echo ""
echo "安裝 CLI 指令（二選一）:"
echo "  mkdir -p ~/.local/bin && ln -sf \"$BIN_PATH\" ~/.local/bin/displaytoggle"
echo "  # 或"
echo "  sudo ln -sf \"$BIN_PATH\" /usr/local/bin/displaytoggle"
