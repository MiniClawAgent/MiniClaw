#!/usr/bin/env bash
# 把整个 QA 套件从主工程摘干净：移除测试 target/共享 scheme，删 QA/ 目录。
# 这是破坏性操作；给不需要 QA 套件时用。它不会动 MiniClaw App target / App 源码。
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
ruby -rxcodeproj -e '
p = Xcodeproj::Project.open("MiniClaw.xcodeproj")
qa = p.targets.find { |t| t.name == "MiniClawQATests" }
if qa
  qa.remove_from_project
  puts "removed target MiniClawQATests"
else
  puts "target MiniClawQATests 已不存在"
end
g = p.root_object.main_group.children.find { |c| c.respond_to?(:path) && c.path == "QA/Tests" }
if g
  g.remove_from_project
  puts "removed QA/Tests group"
end
p.save
'
rm -f "$ROOT/MiniClaw.xcodeproj/xcshareddata/xcschemes/MiniClawQA.xcscheme"
# 只删解析后确认在仓库根下的 QA 目录
QA_DIR="$(cd "$ROOT" && pwd)/QA"
case "$QA_DIR" in
  "$ROOT"/QA) ;;
  *) echo "unexpected QA path: $QA_DIR" >&2; exit 1;;
esac
rm -rf "$QA_DIR"
echo "QA kit removed; App target and app sources untouched."
echo "建议：xcodebuild -list -project MiniClaw.xcodeproj 应不再出现 MiniClawQATests / MiniClawQA。"
