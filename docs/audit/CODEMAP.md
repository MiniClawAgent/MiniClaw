# CODEMAP · MiniClaw 一页纸

> 数据来自 2026-12-13 18:0x 的只读命令，未改任何代码。

## 总量（命令）

```bash
find MiniClaw -name '*.swift' | wc -l                    # 293
find MiniClaw -name '*.swift' -print0 | xargs -0 wc -l | tail -1   # 95,951
ls MiniClaw/Views/Chat/List/*.swift | wc -l              # 14
wc -l MiniClaw/Views/Chat/List/*.swift | tail -1         # 10,196
```

| 目录 | 文件 | 行数 | 职责 | 允许依赖 |
|---|---|---|---|---|
| `MiniClaw/App` | 5 | 1,728 | 启动、AppState、深链、日程 | Views、Services、Models |
| `MiniClaw/Domain` | — | — | v2 会话值类型（Conversation/Session/Block） | 只依赖 Foundation |
| `MiniClaw/Models` | 20 | 3,510 | 会话/消息/供应商/设置的数据模型 | Domain、Foundation |
| `MiniClaw/Services` | 152 | 42,890 | 运行时、存储、网络、工具、浏览器、同步 | Models、Domain、Layout；**不得依赖 Views** |
| `MiniClaw/Services/Layout` | 15 | 1,685 | 行度量、RowStyle、TextKit 栈 | Height、UIKit、Render 的纯函数（见违规边） |
| `MiniClaw/Services/Layout/Height` | 10 | 1,307 | **唯一高度真值链**：Engine→Builder→Table→Store→Channel | Models(仅键生成)、Foundation/CoreGraphics |
| `MiniClaw/Views` | 84 | 38,004 | 全部 UI | Services、Models |
| `MiniClaw/Views/Chat/List` | 14 | 10,196 | 会话列表：CollectionView/Layout/Coordinator/高度消费 | Views/Render、Services、Models |
| `MiniClaw/Views/Chat/Render` | 11 | 9,067 | Markdown 解析/排版/附件/TextView | Services/Layout、Models |
| `MiniClaw/Views/Home` | 5 | 1,765 | 首页/会话列表 | Services、Models |
| `MiniClaw/Views/Settings` | 29 | 7,759 | 设置页 | Services、Models |
| `MiniClaw/Shared` | 1 | 172 | 跨 target 小工具 | Foundation |
| `MiniClawKit` | 2 | 298 | 日志/数学渲染（独立模块） | Foundation、UIKit |

## 会话页数据流（读这一页能复述）

```
SQLiteStore/ConversationStore
   → SessionManager（内存会话）
   → ChatView（@State 运行时，ChatSessionRuntime 提升状态）
   → MessageCollectionCoordinator（render 快照 / 绑定）
   → MessageListLayout.prepare（只查表：HeightTable.offsets）
   → MessageCollectionView（UICollectionView + DataSource）
   → AssistantBlockView / MarkdownTextView（渲染）

高度谁算：
   原文 → MarkdownSource → AttributedStringFactory(attr)
        → HeightBuilderCore.build（纯函数）
        → HeightTableAsync（后台串行队列测量、单飞）
        → HeightEngine.height（唯一 TextKit 量法）
        → HeightTable（前缀和/二分）
        → HeightTableProbe.lastTable（生产通道，非探针）
        → MessageListLayout.applyPublishedTable / prepare（只查表）
        → RowHeightStore（唯一落盘）
```

## 违规边（真实代码，非注释）

| # | 从 → 到 | 位置 | 说明 |
|---|---|---|---|
| 1 | Services/Layout/Height → Views/Chat/List | `HeightSelfCheck.swift:125` `as? MessageListLayout` | 高度层反向依赖列表布局（整文件 `#if DEBUG`，Release 不编译） |
| 2 | Services/Layout/Height → Views/Chat/List | `HeightParams.swift:18,30,35` `MessageListItem` | `HeightKeyGen` 需要模型枚举；CLI 用 `#if !MINICLAW_HEIGHT_CLI` 排除 |
| 3 | Services/Layout/Height → Views/Chat/Render | `HeightSelfCheck.swift:234,244,253,351,356,375,422,429` `RowStyle` / `AttributedStringFactory` | 高度层调用渲染层的字体/attr 工厂（整文件 DEBUG） |
| 4 | Services/Layout → Views/Chat/List | `RowStyle.swift:33` `SelfSizingCell.assistantBlockVerticalChrome` | 服务层直接读 cell 常量 |
| 5 | Views/Chat/Render → Views/Chat/List | `MarkdownSupport.swift:1399,1402`；`MarkdownTextView.swift:260,394,1351,1477` | 渲染层反向查列表布局（选中/裁剪） |
| 6 | Views/Chat/List → Views/Chat/Render | 多处 `AttributedStringFactory` / `MarkdownTextView` | 同层双向，列表消费渲染属正常，反查是违规边 |

> 备注：`FixtureHarness`/`AgentRunService` 等文件里出现 `ChatView`/`MessageListLayout` 字样多为注释
>（grep `-n` 已逐条看过），不计为依赖边。

## 结论

高度子系统本身 10 文件 1,307 行是清楚的；混乱在**边界**：高度层（Services）反向认识列表（Views），
且有两个入口（`prepare` 查表 + `applyPublishedTable` 发布）。其余目录结构基本健康。
