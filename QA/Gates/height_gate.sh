#!/usr/bin/env bash
# 高度/排版单一权威门禁（QA 精简版）。
# 退出码 0 = 干净；1 = 有违规或检查本身失效（不静默假绿）。
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT" || exit 1
SRC="MiniClaw"
FAIL=0

hits() { # $1 = ERE，输出带文件:行:内容
  grep -rnE "$1" --include='*.swift' "$SRC" 2>/dev/null || true
}
without_comments() { # 去掉整行注释命中（保留代码行）
  grep -vE '^[^:]+:[0-9]+:[[:space:]]*(//|/\*)' || true
}
fail() { printf '  ✗ %s\n' "$1"; [ -n "${2:-}" ] && printf '%s\n' "$2" | sed 's/^/      /' | head -12; FAIL=1; }
ok() { printf '  ✓ %s\n' "$1"; }

echo "== 1. HeightAuthority.buildTable/patch 只能由 ChatListController 调用 =="
all="$(hits 'HeightAuthority\.(buildTable|patch)\(' | without_comments)"
bad="$(printf '%s\n' "$all" | grep -v '^MiniClaw/Views/Chat/List/ChatListController.swift:' || true)"
if [ -z "$all" ]; then
  fail "找不到任何 HeightAuthority.buildTable/patch 调用（门禁目标失效，拒绝 PASS）"
elif [ -n "$bad" ]; then
  fail "在 ChatListController 之外新增了高度建表入口" "$bad"
else
  ok "高度建表统一走 HeightAuthority（$(printf '%s\n' "$all" | wc -l | tr -d ' ') 处调用均在 ChatListController）"
fi
# buildTable 和 patch 都要各自至少出现一次，防 API 改名后 grep 空跑
for f in buildTable patch; do
  if ! printf '%s\n' "$all" | grep -q "\.$f("; then
    fail "本门禁没有找到 HeightAuthority.$f 调用；API 可能改名了，请更新门禁"
  fi
done

echo "== 2. TextKitLayout 排版实例只能在 RowTable 内创建 =="
all="$(hits 'TextKitLayout\(' | without_comments)"
bad="$(printf '%s\n' "$all" | grep -v '^MiniClaw/Services/Layout/RowTable.swift:' || true)"
if [ -z "$all" ]; then
  fail "找不到任何 TextKitLayout 构造（门禁目标失效，拒绝 PASS）"
elif [ -n "$bad" ]; then
  fail "在 RowTable 之外创建了 TextKitLayout（第二套测量）" "$bad"
else
  ok "TextKitLayout 只在 RowTable 内构造（$(printf '%s\n' "$all" | wc -l | tr -d ' ') 处）"
fi

echo "== 3. RowTable 的高度/位置字段不得改成可写缓存 =="
# 只看 struct RowTable 本体的顶层声明（assemble() 里的局部 var heights/offsets 是正常临时数组）。
DECL="$(awk '/^struct RowTable \{/{inside=1} inside{print} inside && /^}/{exit}' "$SRC/Services/Layout/RowTable.swift")"
for f in heights offsets total; do
  if printf '%s\n' "$DECL" | grep -qE '^[[:space:]]*(private |fileprivate |internal )?var[[:space:]]+'"$f"'[[:space:]]*:'; then
    fail "RowTable.$f 被改成了 var（布局只读表被破坏）"
  fi
done
if ! printf '%s\n' "$DECL" | grep -qE '^[[:space:]]*let heights:' || \
   ! printf '%s\n' "$DECL" | grep -qE '^[[:space:]]*let offsets:'; then
  fail "RowTable 缺少不可变 heights/offsets 定义（门禁目标失效）"
else
  ok "RowTable.heights/offsets/total 保持不可变"
fi

echo
if [ "$FAIL" -eq 0 ]; then echo "height_gate: PASS"; else echo "height_gate: FAIL"; fi
exit "$FAIL"
