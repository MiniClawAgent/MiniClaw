# INVARIANTS · 必须始终成立的 5 条

> 只读盘点；“闸门”= 有代码在违反时报警/失败；“缺口”= 现在只能靠人看日志。

## 1. 表格高度 == 渲染高度（逐行，≤0.5pt）

- **闸门：没有。**
- 现状证据：
  - `HeightSelfCheck.swift:425` `let perItemProbe = false` —— 唯一逐行 built-vs-actual 的检查被关掉。
  - `HeightSelfCheck.swift:272 runRecompute()` 比的是 **corpus JSON 里的引擎值 vs 引擎再算一次**，
    两边都不是“屏幕上真实渲染高度”，所以它只能证明函数是纯的，不能证明表格==渲染。
  - `preferredLayoutAttributesFitting` 路径里没有与 `HeightTable.heights[i]` 的断言。
- **缺口**：没有任何代码在 cell 上屏后读 `tv.sizeThatFits/cell.frame.height` 与表值对比。
  今天“三项验收全绿但系统坏”正是这条缺失导致的：验收测的是表 vs 引擎，不是表 vs 渲染。

## 2. contentSize == 表格 total（任何时刻只有一套总量）

- **闸门：只有日志。**
- 位置：`HeightSelfCheck.swift:141` `[SizeAtomic] pre: cvH=… total=… gap=…`；
  `MessageListLayout.applyPublishedTable`（`MessageListLayout.swift:391`）里重算 `totalHeight`。
- 缺口：没有 `assert(abs(cv.contentSize.height - table.total) < 0.5)`，
  也没有在 gap≠0 时的自我修复（此前 `[SizeGap]` 重试已随精简移除）。只会在日志里看到 `BAD`。

## 3. 流式期间只有最后一行可变高

- **闸门：没有（数据结构反而允许任意多段）。**
- 位置：`MessageListLayout.swift:238` `public var streamingCellRanges: [Range<Int>]`，是**数组**；
  只有 `isStreamingCell(index)` 用于“补偿要不要做”，没有任何断言限制“只有最后一行/最后一段高度变化”。
- 缺口：需要一条不变式检查——每帧发布新表时，除 `streamingCellRanges` 覆盖的最后一段外，
  其余行 `heights` 必须逐行相等（同 key）。

## 4. 收起/展开是布局输入，必须进高度键

- **闸门：没有；而且现在有两套键。**
- 新链路：`HeightParams.swift:18-25` `HeightKeyGen.text` 只由 `UUID` 组成，**不含展开态**。
- 旧 memo：`MessageCollectionCoordinator+Snapshot.swift:1436` 的键带 `:e0/:e1`。
- 缺口：同一段思考块展开/收起后，`HeightKeyGen` 的键不变 ⇒ Store/表可能命中旧高度。
  当前靠“切换时 invalidate + 重新测量”兜，但没有键级隔离，也没有测试断言。

## 5. 冷启动读盘后的布局 == 流式结束时的布局（逐行）

- **闸门：只有哈希，没有对比。**
- 位置：`HeightSelfCheck.swift:173` `[TableHash] rows/total/h`、`:536 firstFrameTotal`、`:174 first/final`。
- 缺口：冷启动与“流式结束态”是两次独立运行的哈希，没有自动比对；
  今天 f57/f58 的“两次冷启动 maxdiff=0”是人工截图比出来的，不是代码保证。

## 汇总

| 不变式 | 有闸门？ | 缺口一句话 |
|---|---|---|
| 1 表高==渲染高 | 否 | 逐行检查被 `perItemProbe=false` 关掉，Recompute 不碰渲染 |
| 2 contentSize==total | 仅日志 | 无 assert、无自愈 |
| 3 只有最后一行变高 | 否 | `streamingCellRanges` 是数组，无逐行相等检查 |
| 4 展开态进键 | 否 | 新旧两套键，新键不含 `e0/e1` |
| 5 冷启动==流式终态 | 仅哈希 | 没有跨运行自动比对 |
