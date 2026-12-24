#!/usr/bin/env bash
# 渲染/滚动单一权威门禁（QA 精简版）。
# 退出码 0 = 干净；1 = 有违规或检查本身失效（不静默假绿）。
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT" || exit 1
SRC="MiniClaw"
FAIL=0

hits() {
  grep -rnE "$1" --include='*.swift' "$SRC" 2>/dev/null || true
}
without_comments() {
  grep -vE '^[^:]+:[0-9]+:[[:space:]]*(//|/\*)' || true
}
fail() { printf '  ✗ %s\n' "$1"; [ -n "${2:-}" ] && printf '%s\n' "$2" | sed 's/^/      /' | head -12; FAIL=1; }
ok() { printf '  ✓ %s\n' "$1"; }

echo "== 1. 聊天列表的滚动写点只能留在 ChatScrollAuthority =="
# 允许例外：ChatViewComponents.swift 里的 PreviewZoomImageScrollView 是图片双指缩放的
# 局部 UIScrollView（不是聊天列表，不共享消息高度/滚动语义）。
pat='(^|[^A-Za-z0-9_])(setContentOffset[[:space:]]*\(|contentOffset[[:space:]]*=|contentInset[[:space:]]*=|scrollIndicatorInsets[[:space:]]*=|contentOffsetAdjustment[[:space:]]*=)'
all="$(hits "$pat" | without_comments)"
bad="$(printf '%s\n' "$all" \
  | grep -v '^MiniClaw/Views/Chat/List/ChatScrollAuthority.swift:' \
  | grep -v '^MiniClaw/Views/Chat/ChatViewComponents.swift:' || true)"
if [ -z "$all" ]; then
  fail "找不到任何滚动写点（门禁目标失效，拒绝 PASS）"
elif [ -n "$bad" ]; then
  fail "在唯一滚动权威之外写了 contentOffset/contentInset" "$bad"
else
  ok "滚动写点只存在于 ChatScrollAuthority 与图片缩放局部 view（$(printf '%s\n' "$all" | wc -l | tr -d ' ') 处）"
fi
if ! printf '%s\n' "$all" | grep -q '^MiniClaw/Views/Chat/List/ChatScrollAuthority.swift:'; then
  fail "ChatScrollAuthority 没有任何滚动写点命中；滚动 API 可能改名了，请更新门禁"
fi

echo "== 2. usedRect(for:) 只能由 TextKitLayout 的单一测量实现使用 =="
all="$(hits 'usedRect\(for:' | without_comments)"
bad="$(printf '%s\n' "$all" | grep -v '^MiniClaw/Services/Layout/TextKitLayout.swift:' || true)"
if [ -z "$all" ]; then
  fail "找不到 usedRect(for:)（门禁目标失效，拒绝 PASS）"
elif [ -n "$bad" ]; then
  fail "在 TextKitLayout 之外直接使用了 usedRect(for:)（第二套测量）" "$bad"
else
  ok "usedRect(for:) 只在 TextKitLayout（$(printf '%s\n' "$all" | wc -l | tr -d ' ') 处）"
fi

echo "== 3. 行投影 RowProjection.rows 只能有现行两处调用入口 =="
all="$(hits 'RowProjection\.rows\(' | without_comments)"
bad="$(printf '%s\n' "$all" | grep -v '^MiniClaw/Views/Chat/List/ChatListController.swift:' \
  | grep -v '^MiniClaw/Views/Chat/List/ChatDetailFactory.swift:' || true)"
if [ -z "$all" ]; then
  fail "找不到任何 RowProjection.rows 调用（门禁目标失效，拒绝 PASS）"
elif [ -n "$bad" ]; then
  fail "新增了 RowProjection.rows 调用点：先确认是唯一投影路径再用它，否则走已存在的快照入口" "$bad"
else
  ok "RowProjection.rows 只在 ChatListController / ChatDetailFactory（$(printf '%s\n' "$all" | wc -l | tr -d ' ') 处）"
fi

echo
if [ "$FAIL" -eq 0 ]; then echo "render_gate: PASS"; else echo "render_gate: FAIL"; fi
exit "$FAIL"
