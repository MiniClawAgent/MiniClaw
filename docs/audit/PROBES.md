# PROBES · 观测代码清单

> 只读盘点；数字来自命令，未运行 App。

## 总量

```bash
grep -rl "#if DEBUG" --include=*.swift MiniClaw | wc -l          # 30
grep -rho "#if DEBUG" --include=*.swift MiniClaw | wc -l         # 131（含同行/嵌套）
# 脚本按块配平统计：
# files 29 / blocks 113 / DEBUG-only 内层行 3,077
grep -rho "AppLogger\.shared\.\(info\|warn\|warning\|error\|debug\)" --include=*.swift MiniClaw | wc -l   # 522
grep -rniE "TODO|FIXME|HACK|临时" --include=*.swift MiniClaw | wc -l                                      # 48
```

## DEBUG 最密的前 8 个文件

| 文件 | `#if DEBUG` |
|---|---|
| Views/Chat/Render/MarkdownView.swift | 18 |
| Views/Chat/List/MessageListLayout.swift | 17 |
| Views/Chat/List/MessageCollectionCoordinator+Scrolling.swift | 15 |
| Views/Chat/List/MessageCollectionCoordinator+Snapshot.swift | 14 |
| Views/Chat/List/MessageListInfrastructure.swift | 11 |
| Views/Chat/ChatView.swift | 6 |
| Views/Home/HomeView.swift | 5 |
| Views/Chat/List/MessageCollectionView.swift | 5 |

## 按用途分组（保留 / 删除）

| 组 | 代表标签/位置 | 作用 | 处置 |
|---|---|---|---|
| 启动与建表 | `[Launch]`、`[TableHash]`、`[TableHashFull]`、`[TableAsync]`、`[Table]`、`[SkipPlaceholder]` | 冷启动身份、两路径同表、构建耗时 | **保留 `[Launch]`/`[TableHash]`**；`[TableHashFull]` 改为受 `fullCheck` 开关（已在 fixture），其余删 |
| 锚点/补偿 | `[AnchorReal]`、`[Adj]`、`[Inset]`、`[SizeAtomic]`、`[OffSet]`、`[FirstTick]`、`[ManualOffset]` | 布局后实测、偏移来源、gap | **保留 `[AnchorReal]`（含 bottomGap 字段）**；其余降为按需（哨兵文件开）或删 |
| Store | `[TableStore]`、`[HeightStore]`、`[HeightTotal]`、`[CsBreakdown]`、`[StoreDiff]`、`[HeightLayout]` | 读表命中、总量拆分 | 保留 `[TableStore] read/hit` 一行；其余删 |
| 流式/增长 | `[Growth]`、`[KVO]`、`[LSub2]`、`[SettleAnchor]`、`[Anchor]`（旧） | 流式跟随/冻结 | 夹具相关保留在 FixtureHarness；布局内的删 |
| 夹具 | FixtureHarness 内 54 处 AppLogger、`[Fixture]`、`[SHOT]`、`[CorpusDump]`、`[Recompute]` | 可复现采集 | FixtureHarness 整文件 DEBUG；**保留 `[Recompute]`**（验收③） |
| 自检 | `[SelfCheck]`、`[Order]`、`[KeyDup]`、`[RowY]`、`[RowLen]`、`[TableW]` | 逐行对账/诊断 | 删（`perItemProbe=false`，已不跑） |
| 性能 | `[Frame]`、`[EngineT]`、`[SlowItem]`、`[Rep]`/`[Pass]` | fps/耗时 | 留 `[Frame]`（按需），其余删 |
| 键盘/滚动 | `[Keyboard]`、`[Scroll]`、`[KVO]`、`[PinToBottom]` | 键盘与贴底 | 保留 `[Keyboard]` 一行，其余删 |

## 长期只留 4 个

```
[Launch]      pid/t，冷启动身份
[TableHash]   rows/total/hash，两次冷启动/两路径同表
[Recompute]   corpus vs 纯函数复算（验收③）
[AnchorReal]  expected/actual/dRowY/offset/bottomGap（bottomGap 是字段，不是独立探针）
```

## 预计减少

- 现状 DEBUG-only 内层 3,077 行；保留 4 个探针 + FixtureHarness 骨架，估计 **~200–300 行**。
- 删除量 **≈2,700–2,850 行**（另：非 DEBUG 的 `AppLogger` 522 处中约 350 处属同类诊断，可再省 ~200 行）。
- 口径：按块统计，不含保留的 `#if DEBUG` 空壳（FixtureHarness/HeightSelfCheck 整文件）。
