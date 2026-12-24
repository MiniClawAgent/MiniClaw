#!/usr/bin/env bash
# 门禁自检：同一份临时源码副本上，干净时两条都必须 PASS；注入违规后必须 FAIL。
# 这不碰仓库文件，只证明门禁不是空跑假绿。
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
T="$(mktemp -d "${TMPDIR:-/tmp}/mc-qa-gate-selftest.XXXXXX")"
trap 'rm -rf "$T"' EXIT
cp -R "$ROOT/MiniClaw" "$T/MiniClaw"
mkdir -p "$T/QA/Gates"
cp "$ROOT/QA/Gates/height_gate.sh" "$ROOT/QA/Gates/render_gate.sh" "$T/QA/Gates/"
BAD_SWIFT="$T/MiniClaw/Views/Home/HomeView.swift"
rc=0
"$T/QA/Gates/height_gate.sh" >/dev/null || { echo '✗ clean height_gate 应 PASS'; rc=1; }
"$T/QA/Gates/render_gate.sh" >/dev/null || { echo '✗ clean render_gate 应 PASS'; rc=1; }
printf '\nlet qa_selftest_bad = HeightAuthority.buildTable(rows: [], textWidth: 1, style: style())\n' >> "$BAD_SWIFT"
printf '\nlet qa_selftest_bad_inset = self.contentInset = .zero\n' >> "$BAD_SWIFT"
if "$T/QA/Gates/height_gate.sh" >/dev/null; then echo '✗ 注入 HeightAuthority 旁路后 height_gate 仍 PASS'; rc=1; else echo '✓ height_gate 对违规 FAIL'; fi
if "$T/QA/Gates/render_gate.sh" >/dev/null; then echo '✗ 注入静默写 contentInset 后 render_gate 仍 PASS'; rc=1; else echo '✓ render_gate 对违规 FAIL'; fi
if [ "$rc" -eq 0 ]; then echo 'selftest: PASS'; else echo 'selftest: FAIL'; fi
exit "$rc"
