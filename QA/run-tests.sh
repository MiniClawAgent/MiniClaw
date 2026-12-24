#!/usr/bin/env bash
# 真机运行 MiniClawQA 纯逻辑测试（App 作 test host，数据不卸装）。
# 用法：
#   QA/run-tests.sh 'platform=iOS,id=你的设备UDID'
# 或先 export QA_DESTINATION='platform=iOS,id=...'。
# 可选环境：QA_DERIVED=/tmp/ml-qa；QA_ONLY=HeightAuthorityTests/testBuildTableIsDeterministicAndOffsetsFollowGaps
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DST="${1:-${QA_DESTINATION:-}}"
if [ -z "$DST" ]; then
  echo "用法：QA/run-tests.sh 'platform=iOS,id=<真机UDID>'" >&2
  echo "先看设备：xcrun devicectl list devices" >&2
  exit 2
fi
DD="${QA_DERIVED:-/tmp/ml-qa}"
ARGS=(-project "$ROOT/MiniClaw.xcodeproj" -scheme MiniClawQA -configuration Debug
      -destination "$DST" -derivedDataPath "$DD" -allowProvisioningUpdates
      OTHER_SWIFT_FLAGS='$(inherited) -Xfrontend -disable-sandbox')
if [ -n "${QA_ONLY:-}" ]; then ARGS+=(-only-testing:"$QA_ONLY"); fi
xcodebuild "${ARGS[@]}" test
