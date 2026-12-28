# MCL（MiniClawLink）App 侧模块

本目录是 MiniClawLink 在 MiniClaw App 内的独立模块。当前已包含 **M1 门控骨架 + 首页壳、M2/M3 配对/发现/连接/远程只读首页，以及 M4 远程会话（历史分页、发送、停止、实时流式复用渲染）**；唐唐尚未验收，不能标 done。

## 开关

- 唯一开关：`UserDefaults` / `@AppStorage` key `dev.mcl.enabled`，**默认 false**。
- 入口：设置 → 关于 → 开发者选项 → **MCL 计划**（`MCLPlanView`）。
- 关闭时首页/设置/本地会话/模型 API 全部走原有路径。
- 不要在其他设置页面增加 MCL 入口；后续所有 MCL 控制与设置都放 `MCLPlanView`。

## 文件

- `MCLFeature.swift`：门控 key、`MCLHomeTab`、远程展示模型与 `MCLRuntimeState`（与 `ChatSession` 隔离）。
- `MCLHomeUI.swift`：四按钮液态玻璃 Dock（创建会话｜本机、远程｜搜索）、远程首页空态壳、远程顶栏胶囊。
- `MCLPlanView.swift`：开发者选项 → MCL 计划页面。
- `MCLPairing.swift`：一次性 `MCLPairingInvitation` + `mcl://pair?d=...` 二维码 codec + 120s TTL 校验（一键/扫码共用）。
- `MCLCache.swift`：独立 Application Support/MCL 快照仓库（按 hostID SHA256 分文件；不写本地 ChatSession）。
- `MCLProtocol.swift`：MCL wire envelope（req/res/event）+ 事件序号门（重复/缺口检测）。
- `MCLPairKeyAgreement.swift`：X25519 ECDH + HKDF-SHA256 PairKey 派生（Host/设备对称）。
- `MCLPairRecord.swift`：传输无关 PairRecord、PairingRequest、一次性配对窗口。
- `MCLPairingClient.swift`：设备侧配对逻辑（用邀请构造请求；Host/设备产出同一 PairRecord）。
- `MCLPairRecordStore.swift`：PairRecord 的 Keychain 存储（generic password，按 hostID 清）。
- `MCLDSHSnapshot.swift`：DSH snapshot JSON → `MCLSnapshot` 解码/映射（工作区、未分组、running、pendingApproval、相对时间）。
- `MCLClientTransport.swift`：M2 LAN 客户端传输（TLS 证书指纹 pin、配对 HTTP、WSS PairKey HMAC 挑战、请求/响应）；未接 UI。
- `MCLSnapshotSync.swift`：M3 只读同步桥（认证快照 → DTO → `MCLSnapshot` → 独立缓存 → 远程首页 runtime；离线恢复缓存）；未接远程首页 UI。
- `MCLConnectionController.swift`：M2/M3 连接控制器（粘贴/一键邀请 → 配对 → Keychain → WSS 认证 → 快照同步；定时心跳/刷新、断线重连、断开/离线缓存恢复）。`activateFromStorage()` 统一执行“恢复离线缓存 → 启动已配对设备自动重连 → 刷新配对列表”：App 冷启动在 `MiniClawApp.init` 中调用一次（总开关开启时），全局配对浮层在启动/回前台/开启开关时调用，MCL 开发者页也复用；不能只在进入 MCL 页才恢复。`reconnectIfOffline()` 允许从 offline/idle/failed 进入重连。
- `MCLDiscovery.swift`：M2 客户端 mDNS 发现（`NWBrowser` 浏览 `_mcl._tcp`，解析 TXT 中的 Host 名/电脑名/设备型号/Harness/端点/指纹/配对窗口到期时间与窗口期一次性邀请字段；弹窗名称拆为 harness 名 + 电脑名两行，旧广播回退从 `- ` 拆分；按设备型号映射 SF Symbols 图标；手动 `start()/stop()` 与全局自动发现租约相互独立；`MCLPairingDismissalStore` 暂时保留但 UI 不调用 10 分钟忽略）。
- `MCLQRScanner.swift`：M2 扫码入口（`AVCaptureSession` 识别 `mcl://pair?...` 二维码，扫到后填入/发起配对；真机相机未验收）。
- `MCLDeviceManagementView.swift`：远程首页右上菜单 →「设备管理」：手机端已配对设备列表与忽略配对确认。
- `MCLEasyPairSheet.swift`：仿系统 AirPods 的底部浮动配对卡片：55pt 连续四角圆角、400pt 高、6pt 横向边距与 6pt 底边距（按 420×912pt 系统截图实测 1:1：高 1198px/3≈399pt、侧边 19px/3≈6.3pt、底边 20px/3≈6.7pt、圆角拟合 164.8px/3≈55pt）、`secondarySystemBackground` 实底、55% 遮罩、右上 36pt 关闭按钮、顶部两行居中标题（第一行 harness 名 26pt 粗体，第二行电脑名 20pt 中等字重）、中间大号设备图标（122pt，frame 高 150pt）、图标下方靠底部的 WSS 地址、底部仅一个较小「连接」按钮（16pt 字、minHeight 44pt、controlSize regular、左右内缩 32pt）。覆盖层和卡片承载 hosting controller 设置 `safeAreaRegions=[]`，避免底部安全区把卡片抬高。弹出动画不依赖 SwiftUI 每帧重排：`MCLAnimatedCardContainer` 用 `UIViewControllerRepresentable` 承载卡片，通过 UIKit `UIView.animate(withDuration:0.45, usingSpringWithDamping:0.82, options:[.beginFromCurrentState])` 在合成层 transform 上从屏幕底部升入（隐藏时 y+520），收起滑回屏幕外；卡片移除大阴影，MCLDiscovery 每秒 prune 仅在数组变化时发布，避免无谓重刷。遮罩淡入淡出保持独立。点击连接直接用 mDNS TXT 中的短期邀请完成配对，无需粘贴 JSON/扫码。TEMP(2026-12-27)：关闭/下拉只隐藏当前 pairingNonce，不做 Host 级 10 分钟忽略，下一轮新广播会重新弹出；后期恢复忽略机制。
- `MCLGlobalPairingOverlay.swift`：全局配对浮层与覆盖窗口。挂在根视图的窗口层级高于首页/全屏设置等 App 页面但低于系统弹窗；总开关开启且本机无已配对设备时自动发现并在任意 App 界面弹出卡片；工具确认或 ask_user 授权弹窗出现时让位，结束后恢复；广播关闭才自动收起（用户未关闭时不会因超时自关）。临时停用 10 分钟忽略：隐藏状态仅按当前 pairingNonce 记忆，不持久化，新广播窗口会再次展示；后续恢复 Host 级忽略。
- `MCLRemoteSession.swift`：M4 远程会话 DTO 与 `MCLRemoteConversationModel`。Host 只返回用户可见文本/思考/工具过程；模型把历史页与 follow 帧合并到内存中的合成 `ChatSession`（确定性 UUID，不写 `SessionManager`），处理分页、实时文本/思考、刷新去重、错误、运行态、工具 pending 与注入过程组。`MCLHistoryTool.pending` 标记尚无 `tool/result` 的运行中工具；收尾回复的 `usage`/`modelName`/`finishedAt` 映射到 `ChatMessage.replyUsage/replyModelName/replyFinishedAt`，供本机完成状态「回复详情」菜单显示真实本轮用量。纯过程组标记 `suppressesStatusIndicator`，回复流结束到最终历史到达前保持 `isStreaming`（不提前显示已完成）。
- 状态行规则（最新）：只有 Host 标记 `finalReply=true` 的已完成 turn 收尾文字回复才显示「已完成」；过程组和中间文字回复都隐藏状态行。流式临时气泡也使用 agent 名称/头像（不再出现 MiniClaw）。
- `MCLRemoteSessionStore.swift`：M4 反馈新增的共享远程会话仓库。远程首页/搜索激活后创建全部可见会话模型，经控制器独立的背景历史 WSS 预取最新页；运行中/待审批会话每 2 秒刷新，已加载会话每 10 秒后台刷新，重连/切换电脑强制全量刷新。交互发送/取消仍走主 socket，不与应用操作抢队列。
- `MCLRemoteConversationView.swift`：M4 远程会话页，改用 NavigationStack 从右推入、系统返回/侧滑关闭；复用本机 `ChatHeaderBackdrop`、`AppHeaderTitlePills`、`ChatListRepresentable → ChatListController/RowProjection/ChatRowCell`、`ChatInputBar`（含附件栏/斜杠指令面板/语音位）、附件面板与选择器；顶部胶囊显示 agent 状态（空闲/运行中/等待电脑端），不接本地设置。远程助手身份头使用连接电脑的 agent 名与头像（如 DeepSeek + 🐋），不再显示本机 MiniClaw。远程斜杠指令提供 `/stop`、`/refresh`、`/loadolder`；附件 UI 复用但远程 v1 仍只发送文字，选附件会明确提示暂不可发送。
- `MCLRemoteSession.swift` 的远程消息语义依赖 Host 新 DTO：真实用户消息只来自 `source.kind == "user"` 的 append 事件；harness 注入（runtime-context/agent-instructions/skill-catalog/time-context 等）映射为 `context:<label>` 过程工具；工具/思考按 turn 过程组合并，避免每 step 重复气泡。
- `MCLRemoteInteractions.swift`：M5 远程工具审批与 `ask_user` DTO、根视图全局审批/提问浮层。审批只提供「允许一次/拒绝」；提问支持选项（含多选）和自定义回答。连接控制器每 0.9s 轮询 Host 待处理交互；Host 在手机不在线/15 秒未响应时回落电脑端。
- `MCLRemoteLog.swift`：远程诊断日志入口；通过 `AppLogger.remoteLog` 写入 `logs/Remote/Remote-YYYY-MM-DD.log`，格式与运行日志相同。设置 → 日志新增「远程日志」分区，复用 `LogDetailView` 查看/导出/删除，并包含在导出全部日志中。
- `MCLHomeUI` 工作区诊断：Host snapshot 的 `hiddenCount`/`hiddenReasons` 映射到 `MCLWorkspaceGroup`。同步失败、离线缓存、空工作区/被过滤会话都渲染成与正常会话同尺寸、同宽度的行（38pt 图标 + 主标题 + 副标题 + 同一卡片修饰符）。同步失败行使用红底白色 `exclamationmark.triangle.fill`；离线/过滤原因使用灰底图标。Host 现在同步未归档的 fork/seeded 分支会话，已归档会话仍排除；子代理/side/rewind/blank 仍不显示。
- `MCLRemoteHeaderPills`：远程首页顶部第一行显示状态圆点（任一当前电脑会话运行/待审批，或存在待处理审批/提问时显示忙碌色）+ harness/agent 名（如 DeepSeek）；第二行显示设备名（如 MacBook Air）。`MCLConnectionController` 收到 `sessions.changed` 后立即合并刷新快照（约 150ms 防抖），不再等 15 秒心跳。
- 配对端点自愈：`MCLConnectionController` 在有已配对记录时浏览 Host 常驻的 `_mcl._tcp` discovery-only presence（TXT `discoveryOnly=1`，无 secret），只接受 `hostID` 与已存 TLS 指纹都匹配的记录；地址变化时用 `MCLPairRecord.updatingLanEndpoint` 仅更新 Keychain 中的 LAN endpoint 并立即重连。新配对优先存 Host 的稳定 `*.local` 地址。
- `MCL/README.md`：本文件（移除清单/维护入口）。

## 现有主工程触点（可移除范围）

目前只在以下位置有 MCL 引用：

1. `Views/Settings/AboutSettingsView.swift` 的 `DeveloperOptionsView`：一个 NavigationLink → `MCLPlanView`。
2. `Views/Home/HomeView.swift`：`mclEnabled` / `mclHomeTab` 状态、`isMCLRemote`、mainContent 远程分支、toolbar 远程标题/选项、Dock 替换、MCL 提示 alert 与辅助方法。
3. `Resources/Localizable.xcstrings`：所有 `mcl_*` keys。
4. `MiniClaw.xcodeproj`：`MiniClaw/MCL` 组及其中的全部 Swift 文件引用。
5. `MiniClaw/MCL/` 本目录（全部 MCL App 侧代码）。
6. `App/ContentView.swift`：`.background(MCLPairingOverlayWindowAnchor())`（全局配对卡片窗口锚点）与 `.overlay { MCLRemoteInteractionOverlay() }`（M5 远程审批/提问浮层）。
7. `App/MiniClawApp.swift`：启动时按 MCL 总开关调用 `MCLConnectionController.shared.activateFromStorage()`（冷启动恢复缓存/自动重连）。
8. `Views/Chat/ChatInputBar.swift`：为本机输入栏增加的可选远程运行态（`ChatInputRunPhase` / `runPhase` / `ChatPhasePrimaryButton`）；默认值保持本机原有行为。
9. `Views/Chat/ChatGlassStyle.swift`：`AppHeaderTitlePills.isInteractive` 可选参数（远程会话隐藏本机设置胶囊的点击提示）；默认 `true` 与本机原行为一致。
10. `Views/Chat/ChatView.swift`：`ChatListRepresentable` 与 `IgnoreKeyboardSafeAreaForAttachmentPanel` 从 `private` 放宽为模块内可见，供远程会话页复用；无行为变化，移除时可恢复 `private`。
11. `Services/AppLogger.swift`：`remoteLog` / `listRemoteLogFiles` / `remoteLogsDirectory` 与 `logs/Remote` 目录（MCL 远程日志写入）。
12. `Views/Settings/LogsSettingsViews.swift`：日志页新增的「远程日志」Section 与 `remoteFiles` 状态。

## 完全移除清单

1. 删除 `MiniClaw/MCL/` 整个目录（含本 README）。
2. 从 `MiniClaw.xcodeproj` 移除 `MCL` group 及其中全部 `MCL*.swift` 文件引用。
3. 删除 `DeveloperOptionsView` 中 `MCLPlanView()` 的 Section。
4. 在 `HomeView.swift` 搜索 `[MCL]` 与 `mclEnabled` / `mclHomeTab` / `mclState` / `mclNotice`，删除远程分支、Dock 替换、toolbar 条件、alert、onChange 与 `MARK: - [MCL]` 辅助方法；恢复为原始 `agentTitleView` / `optionsMenu` / `floatingButtons`。
5. 从 `Localizable.xcstrings` 删除所有以 `mcl_` 开头的 key。
6. 清掉 `UserDefaults` key `dev.mcl.enabled` 及后续 MCL 专属缓存/Keychain 项（届时在 `MCLStore` 统一清理）。
7. 删除 `App/ContentView.swift` 中的 `MCLPairingOverlayWindowAnchor` 背景与 `.overlay { MCLRemoteInteractionOverlay() }`，并移除 `MiniClawApp.swift` 中 `activateFromStorage()` 的 MCL 启动调用。
8. 可选：将 `ChatInputBar.swift` 的 `runPhase`/`ChatPhasePrimaryButton` 与 `ChatGlassStyle.swift` 的 `isInteractive` 收回为通用能力或移除；保留时默认路径与本机原行为一致，不含 MCL 网络/设置。
9. 删除 `LogsSettingsViews.swift` 的 `remoteSection` 与 `remoteFiles`，并移除 `AppLogger.swift` 的远程日志方法与 `logs/Remote` 目录；同步删除本机导出的 `Remote-*.log`。
10. 运行既有编译、QA 与门禁，确认首页/本地会话/模型 API 与移除前一致。

移除后不得留下 MCL 的 UI、设置、缓存或网络行为；无 MCL 数据不得影响 `SessionManager`、`ChatSession` 或本地模型配置。
