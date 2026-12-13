# SHIT-INVENTORY · 屎山分级

> 只读盘点。行号来自 `grep -n` / `wc -l`，2026-12-13 18:1x。

## A. 同概念多实现：20 个 Height/RowHeight 类型

```bash
$REM grep -rhoE "(class|struct|enum|protocol|typealias|actor) +(Height|RowHeight)[A-Za-z0-9_]*" --include=*.swift MiniClaw | awk '{print $2}' | sort -u | wc -l
20
```

| 类型 | 位置 | 现在的职责 | 收敛归属 |
|---|---|---|---|
| HeightLayoutParams | HeightParams.swift:63 | 测量参数 | **保留（Params）** |
| HeightKeyGen | HeightParams.swift:17 | item→key | 并入 Params/Key |
| HeightFingerprint | HeightParams.swift:49 | 内容+排版指纹 | 并入 Params/Key |
| HeightItemKey | RowHeight.swift:11 | store 键 | 并入 Params/Key |
| HeightEngine | HeightEngine.swift:20 | 唯一 TextKit 量法 | **保留（Engine）** |
| HeightTable | HeightTable.swift:14 | 前缀和/二分 | **保留（Table）** |
| HeightBuildItem | HeightBuilder.build.swift:16 | 离线构建输入 | 移给离线校验器（app 无调用） |
| HeightBuilderCore | HeightBuilder.build.swift:26 | 整表纯函数 | 移给离线校验器 |
| HeightTableAsync | HeightSelfCheck.swift:15 | 后台建表/单飞/发布 | **保留（Channel）** |
| HeightTableProbe | HeightTableProbe.swift:14 | 发布通道全局 | 并入 Channel |
| RowHeightStore | RowHeightStore.swift:11 | 唯一落盘 | **保留（Store）** |
| RowHeight | RowHeight.swift:50 | 行高记录 | 并入 Store |
| RowHeightSource | RowHeight.swift:21 | 来源枚举 | 并入 Store |
| HeightCause | RowHeight.swift:46 | 写入原因 | 并入 Store |
| HeightDelta | RowHeight.swift:64 | promote 差值 | 并入 Store |
| HeightEntry | MessageListLayout.swift:82 | layout 内旧条目 | 并入 Layout 私有 |
| HeightSource | MessageListLayout.swift:61 | 来源枚举 | 并入 Layout 私有 |
| HeightGrade | MarkdownView.swift:38 | 私有高度缓存等级 | **删除（第二套缓存）** |
| HeightReading | MarkdownView.swift:45 | 私有高度缓存值 | **删除（第二套缓存）** |
| HeightSelfCheck | HeightSelfCheck.swift:199 | DEBUG 自检/Recompute | 只留 Recompute/离线复算 |

### 最终收敛（5 个）

```
HeightParams   （Params + Key + Fingerprint + ItemKey）
HeightEngine   （唯一测量）
HeightTable    （Table + Async + Probe 通道）
RowHeightStore （Store + RowHeight/Delta/Cause/Source）
MessageListLayout 私有 Entry/Source（不进公共层）
```

### 双缓存证据（最脏的一处）

- `MarkdownView.swift:60` `var heights: [Int: HeightReading]`，`174` 行 `heightGrade(for:)` —— 渲染层自己又记了一套高度。
- `MessageCollectionCoordinator+Snapshot.swift:1436` 的 memo 键带 `e0/e1`（展开态），
  而 `HeightParams.swift:18-25` 的 `HeightKeyGen` **不含展开态** —— 两套键，语义不一致。

## B. 死代码 / 半死代码

| 位置 | 是什么 | 证据 | 处置 |
|---|---|---|---|
| `HeightBuilder.swift`（22 行） | 只剩 `RankGate`（**仍在用**，MessageListLayout:295）+ 旧注释 | `grep -rn "\bRankGate\b"` = 4：两处在 Layout（真调用）、两处在文件内 | 把 `RankGate` 搬到 Store/Params，再删本文件 |
| `HeightBuildItem` / `HeightBuilderCore` | app 内只被自己文件用；真正调用方是 `tools/height-table-check` 与 CLI | 全仓引用 5 处，全在 `HeightBuilder.build.swift` + 校验器 | 移到 `MiniClawCLITools` 或标注 offline-only |
| `HeightGrade` / `HeightReading` | 上面那套私有缓存 | 仅 `MarkdownView.swift` 内 | 删，统一读 Store |
| `MarkdownView.swift:38-172` 的 `heights` 字典 | 第二套高度记忆 | 同上 | 删 |
| `MiniClaw/Services/FixtureHarness.swift` | 1,408 行夹具，Release 整文件不编译 | 文件首行 `#if DEBUG` | 保留（测试资产）但移出主 target 更好 |
| `HeightDiagnostics.swift` | 已于 F61 删除 | `grep -rn HeightDiagnostics` = 0 | 已清 |

> 全仓“仅本文件内引用”的类型共 315 个（脚本按声明名跨文件匹配）；多数是 `private`/嵌套 UI 类型，
> 不能一律判死。上面只列与高度链路相关的、有明确证据的。

## C. 巨型文件（>1500 行）

```bash
find MiniClaw -name '*.swift' -print0 | xargs -0 wc -l | sort -rn | awk '$1>1500'
# 9 个：2890 / 2529 / 2390 / 2024 / 2014 / 1946 / 1734 / 1715 / 1687
```

| 文件 | 行 | 按职责拆 |
|---|---|---|
| Services/AgentLoopEngine.swift | 2,890 | ①轮次与停止条件 ②工具分发/循环检测 ③流式解码 ④错误分类与重试 |
| Views/Chat/Render/MarkdownAttachments.swift | 2,529 | ①Image ②Audio ③Video ④Math ⑤Table ⑥CodeBlock，各自 `attachmentBounds` + 视图 |
| Services/Browser/MiniClawBrowserEngine.swift | 2,390 | ①导航 ②标签池 ③JS 桥 ④Cookie/登录 ⑤下载 |
| Views/Chat/ChatView.swift | 2,024 | ①列表宿主 ②输入条 ③浮层/工具卡 ④运行时绑定 |
| Views/Chat/Tools/ToolLiveSheet.swift | 2,014 | 按工具种类拆详情渲染器 + 通用壳 |
| Views/Chat/List/MessageListLayout.swift | 1,946 | ①prepare/attributes ②invalidation/锚点 ③流式/高度应用 ④探针 |
| Views/Chat/Render/MarkdownView.swift | 1,734 | ①SwiftUI 壳 ②渲染桥 ③私有高度缓存（删） |
| Views/Chat/Render/MarkdownTextView.swift | 1,715 | ①TextKit 栈 ②选择/菜单 ③自 sizing ④附件交互 |
| Views/Chat/List/MessageCollectionCoordinator+Snapshot.swift | 1,687 | ①seed ②applySnapshot ③高度播种 ④尾行重测 ⑤附件尺寸 |

> 用户清单里的 `MessageCollectionView(1471)`、`MarkdownSupport(1424)`、`FixtureHarness(1408)`
> 按 `wc -l` 均 **<1500**，不列入本表（1416/1424/1408 附近）。
