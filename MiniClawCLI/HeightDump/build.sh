#!/bin/bash
# height-dump（Mac Catalyst 命令行）：复用 iOS 的 HeightEngine + AttributedStringFactory
# 依赖：Kit/swift-cmark 用 cmake 编出 /tmp/cmark-macabi（见 HANDOVER-2026-12-13）
set -e
SDK=$(xcrun --sdk macosx --show-sdk-path)
APP="$(cd "$(dirname "$0")/../.." && pwd)/MiniClaw"
CM="$(cd "$(dirname "$0")/../../../Kit/swift-cmark" && pwd)"
xcrun swiftc -DMINICLAW_HEIGHT_CLI -target arm64-apple-ios15.0-macabi -sdk "$SDK" \
  -F "$SDK/System/iOSSupport/System/Library/Frameworks" \
  -I "$SDK/System/iOSSupport/usr/include" \
  -I /tmp/hdump -I "$CM/src/include" -I /tmp/cmark-macabi/src \
  main.swift stub.swift \
  "$APP/Services/Layout/Height/HeightParams.swift" \
  "$APP/Services/Layout/Height/HeightEngine.swift" \
  "$APP/Services/Layout/RowStyle.swift" \
  "$APP/Views/Chat/Render/RowTextHost.swift" \
  "$APP/Services/Layout/TextKit/MiniClawLayoutManager.swift" \
  "$APP/Views/Chat/Render/AttributedStringFactory.swift" \
  "$APP/Views/Chat/Render/MarkdownSupport.swift" \
  "$APP/Views/Chat/Render/MiniClawMarkdownParser.swift" \
  "$APP/Views/Chat/Render/MarkdownAttachments.swift" \
  "$APP/Views/Chat/Render/MarkdownView.swift" \
  -L /tmp/cmark-macabi/src -L /tmp/cmark-macabi/extensions \
  -lcmark-gfm -lcmark-gfm-extensions \
  -o height-dump
