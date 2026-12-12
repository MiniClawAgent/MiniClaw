#!/bin/bash
# height-dump（Mac Catalyst 命令行）：复用 iOS 的 HeightEngine/AttributedStringFactory
# 用法：./build.sh && ./height-dump --input corpus.json --width 370
set -e
SDK=$(xcrun --sdk macosx --show-sdk-path)
APP="$(cd "$(dirname "$0")/../.." && pwd)/MiniClaw"
xcrun swiftc -target arm64-apple-ios15.0-macabi -sdk "$SDK" \
  -F "$SDK/System/iOSSupport/System/Library/Frameworks" \
  -I "$SDK/System/iOSSupport/usr/include" \
  main.swift stub.swift \
  "$APP/Services/Layout/Height/HeightEngine.swift" \
  "$APP/Services/Layout/Height/RowHeight.swift" \
  "$APP/Services/Layout/RowStyle.swift" \
  "$APP/Views/Chat/Render/RowTextHost.swift" \
  "$APP/Views/Chat/Render/MarkdownTextView.swift" \
  "$APP/Views/Chat/Render/AttributedStringFactory.swift" \
  -o height-dump
