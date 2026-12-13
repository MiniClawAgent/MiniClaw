#if DEBUG
import CryptoKit
import UIKit

/// [T1 · 验证基建] 确定性会话夹具 + 像素采集（**仅 DEBUG**，无哨兵时完全不生效）
///
/// 为什么需要它：像素基线要求「同一会话 × 同一滚动位置」两次采集**逐位相同**。
/// 手势驱动的滚动（鼠标拖动 / 滚轮）停不到同一个 offset 上（惯性、加速度、帧合并），
/// 方案 §9.11/§9.12 实测两次采集差异 0.85% / 1.22% 且**贯穿整屏**，就是"整体位移几像素"。
/// 故把「打开哪个会话、滚到哪个位置、何时截图」全部搬进 App 内部，由**文件哨兵**驱动：
/// 位置由 `setContentOffset` 精确给定，与手势无关 ⇒ 可重复；截图由 App 自己落盘，
/// 不依赖 iPhone 镜像（镜像断线时也能取到证据）。
///
/// 开关：`Documents/MiniClaw/logs/.fixture` 存在且内容不是 `off` 即生效（JSON，见 `Config`）。
/// 删掉该文件即完全回到日常行为；本文件没有任何自动触发点会绕过哨兵。
///
/// 边界：只做「选会话 / 设 offset / 展开思考 / 截一张图」四件事，
/// **不写高度缓存、不改布局参数、不动滚动标志**（与 `LayoutHarness` 同一安全口径）。
@MainActor
enum FixtureHarness {
    static let category = "Fixture"

    /// 哨兵 JSON。全部可选：缺什么就少做什么。
    struct Config: Decodable {
        /// 播种两套固定夹具会话（固定 UUID、固定内容、固定时间戳）
        var seed: Bool?
        /// 删除夹具会话（与 seed 互斥，先 clean 再 seed 可得到干净状态）
        var clean: Bool?
        /// 打开哪个会话：`text-long` / `thinking-tools` / 直接给 UUID
        var open: String?
        /// 滚动位置：`top` / `mid` / `bottom` / `0..1` 的小数
        var scroll: String?
        /// 展开所有「思考过程」块（T1 的第四个采集点）
        var expandThinking: Bool?
        /// 输出文件名（不含扩展名），写到 `logs/fixture/<shot>.png`
        var shot: String?
        /// 截图前额外等待（秒），默认 1.0
        var shotDelay: Double?
        /// 强制外观：`light` / `dark`（跨构建比较必须一致，否则颜色差异会把布局差异淹掉）
        var appearance: String?
        /// 生命周期动作（验证删除/清空用，**只对 `[FIXTURE]` 会话生效**）：
        /// `delete:text-long` / `clear:thinking-tools`
        var lifecycle: String?
        /// 首页模式：列表只显示夹具会话（首页像素基线的确定性前提）
        var home: Bool?
        /// [B0] 矩阵夹具：写入 13 种块 × 可表达状态（正常/流式/中断/错误/空）的会话。
        /// "暂停"格目前无法落盘（详见方案 §2 脚注），等暂停/错误态收口后补。
        var matrix: Bool?
        /// [B4] 子代理页夹具：打开会话后自动弹出子代理详情页，用于该页的像素基线。
        var subagent: Bool?
        /// [C1] 渲染诊断页夹具：打开会话后自动弹出「渲染诊断」页，用于验收"页面与 JSON 同源"。
        var diagnostics: Bool?
        /// [C4] 假流式驱动：不依赖网络，用真实 `StreamPipeline` 跑一段可控流，验证代际单调 /
        /// 陈旧帧被丢后内容仍连续（"丢帧不停更"）。
        var fakeStream: Bool?
        /// [P1] 长会话夹具：造 `longCount`（默认 220）条消息，用于长会话滚动性能基线。
        var longSession: Bool?
        /// [H1 · 2026-11-28] 混合语料（长短/代码/列表/中英混排），只用于影子采样，**不是性能基线**。
        var mixedCorpus: Bool?
        /// [D1] 纯文本基准夹具：N 条消息，每条一段 80~150 字纯文本（唯一可测形状）
        var textOnly: Bool?
        var textOnlyCount: Int?
        var mixedCount: Int?
        /// 只保留指定下标的语料变体（二分块类型用：4=代码块 5/6=列表 7=表格 8=引用）
        var mixedVariants: [Int]?
        /// [R7] 暂停态夹具（写一条 `paused` 消息，验证往返）。
        var pausedSession: Bool?
        /// [R8] 自动发送一条消息（走真实 sendMessage 链路），用于触发真实 run。
        var sendText: String?
        /// [R8] 让下一次 run 立刻失败（故障注入，仅 DEBUG），用于验证错误态落盘/渲染。
        var failRun: Bool?
        /// [R7] 自动点一次「继续」（真实 resumeGeneration）。
        var resume: Bool?
        /// [R8] 注入失败时用的文案（默认"网络中断"），用于触发不同分类（401/超时）。
        var failRunText: String?
        /// [R8] 自动点一次「停止」（验证"停止不是错误"）。
        var stopAfterSend: Bool?
        var longCount: Int?
        /// [P1] 程序化滚动测量窗口：按 runloop 节拍滚 `perfSteps` 步（默认 120 步 × 24pt），
        /// 用 `FramePacer` 采帧，然后截图。**只测不改**：不调整任何布局/滚动参数。
        var perfScroll: Bool?
        var perfSteps: Int?
        /// [F25] 视口**上方**增长：滚到中间后，每 0.5s 往最前面那条消息的文本块追加 20 字 ×10 次。
        var growthAbove: Bool?
        /// [F18] 静置后的测量对照：打开会话 8s 后跑 A（同块连测 10 次）/ B（整表连建两遍）。
        var bench: Bool?
        /// [F15] 流式增长：打开会话后每 0.5s 往最后一条文本块的 `content` 追加 20 字，共 10 次。
        var growth: Bool?
        /// [F11] 稳定态扫描：等布局稳定后逐屏滚动，每屏静止 0.7s 做一次**只读**几何探针
        /// （`[Stable]`），用来统计「稳定态仍被裁」的块数。
        var stableProbe: Bool?
        /// [F49] 校验尾行 patch：同时做一遍整表重建并比对
        var fullCheck: Bool?
        /// [F51] 导出 height-corpus.json（离线复算用）
        var dumpCorpus: Bool?
        /// [F57] 设备内纯函数复算（读 height-corpus.json 再算一遍）
        var recompute: Bool?
        /// [2026-12-13] 思考卡片开合测试：打开/关闭卡片，验证列表 offset 不变。
        var thinkingCardTest: Bool?
        /// [P1] 纯帧采集窗口（秒）：启动后开 `FramePacer`，到点自动停并落日志 + 截图。
        /// 用于**人手拖动**期间采帧（夹具自己不会拖动，真手势只能人来做）。
        var frameWindowSec: Int?
    }

    private static var config: Config?
    /// 首页模式开关（HomeView 读它）。只在哨兵带 `home:true` 时为真。
    private(set) static var homeMode = false
    /// 首页基线里冻结的相对时间文本（见 SessionRowView 注释）。
    /// 长度与真实相对时间一致，避免挤动右侧消息角标。
    static var frozenRelativeTime: String? { homeMode ? "11个月5天" : nil }
    private static var bootstrapped = false
    private static var scrollScheduled = false
    private static var captureDone = false
    private static var blackRetries = 0

    static var sentinelURL: URL {
        FileSystemManager.shared.miniClawRoot
            .appendingPathComponent("logs", isDirectory: true)
            .appendingPathComponent(".fixture")
    }

    static var shotDir: URL {
        FileSystemManager.shared.miniClawRoot
            .appendingPathComponent("logs", isDirectory: true)
            .appendingPathComponent("fixture", isDirectory: true)
    }

    /// 固定 UUID：跨构建不变，脚本可硬编码；与用户会话互不干扰（标题带 `[FIXTURE]`）。
    static let textLongSessionID = UUID(uuidString: "F1C00000-0000-4000-8000-000000000001")!
    static let thinkingToolsSessionID = UUID(uuidString: "F1C00000-0000-4000-8000-000000000002")!
    /// 置顶夹具：让首页基线覆盖「置顶」分组与置顶徽标。
    static let pinnedSessionID = UUID(uuidString: "F1C00000-0000-4000-8000-000000000003")!
    /// [P1] 长会话夹具（≥200 条消息），性能基线专用。
    static let longSessionID = UUID(uuidString: "F1C00000-0000-4000-8000-000000000004")!
    /// [R7] 暂停态夹具：最后一条助手消息落成 `Phase.paused`（走真实写投影），
    /// 用于"暂停 → 杀进程 → 重进是否还显示已暂停"的回归。
    static let pausedSessionID = UUID(uuidString: "F1C00000-0000-4000-8000-000000000005")!
    /// 固定时间基准：夹具消息时间戳全部基于此，保证「同一内容 × 任意时刻采集」都一致。
    static let epoch = Date(timeIntervalSince1970: 1_766_000_000)

    // MARK: - 启动入口

    /// 由 `MiniClawApp` 在 `appState` 就绪后调用一次。
    /// 哨兵是否生效（夹具模式下，配置相关的 UI 需被固定住，否则像素基线会随"有没有配密钥"漂移）
    static var isActive: Bool { config != nil }

    /// 夹具模式下标题区固定显示的模型名（基线采集时的值）。
    /// 为什么不读真实配置：重装 App 会丢配置，基线就会假红——2026-11-24 实测踩到。
    static let fixedModelName = "Deepseek V4.1 Flash 1017"

    nonisolated(unsafe) private static var openRetry = 0

    static func bootstrap(appState: AppState) {
        guard !bootstrapped else { return }
        bootstrapped = true
        // [F49] 冷启动标记：两次独立启动必须各有一条，验收②靠它区分进程
        AppLogger.shared.warn("[Launch] pid=\(ProcessInfo.processInfo.processIdentifier) t=\(Int(Date().timeIntervalSince1970))", category: category)
        guard let cfg = loadConfig() else { return }
        config = cfg
        if cfg.fullCheck == true { HeightSelfCheck.verifyFullTable = true }
        if cfg.dumpCorpus == true { HeightSelfCheck.dumpCorpus = true }
        if cfg.recompute == true {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) { HeightSelfCheck.runRecompute() }
        }
        homeMode = (cfg.home == true)
        AppLogger.shared.warn("[Fixture] 哨兵生效 \(summary(cfg))", category: category)
        Task { @MainActor in
            await SessionManager.shared.waitForLoaded()
            if cfg.clean == true { cleanFixtures() }
            if cfg.seed == true { seedFixtures() }
            if cfg.pausedSession == true {
                let paused = buildPausedSession()
                SessionManager.shared.insertFixtureSession(paused)
                // 检查点必须在会话行入库**之后**写：`session_blobs` 对 conversations 有外键，
                // 先写会被 FK 静默拒绝（第一次尝试就是这么失败的：重进时"无检查点"）。
                if let answer = paused.messages.last {
                    AgentTaskStore.shared.save(AgentTask(id: pausedSessionID,
                                                         sessionID: pausedSessionID,
                                                         status: .paused,
                                                         messages: [],
                                                         activeEndpointIndex: 0,
                                                         pendingUserInputs: [],
                                                         loopIteration: 1,
                                                         assistantMessageID: answer.id))
                }
                AppLogger.shared.warn("[Fixture] 暂停态夹具已播种（含暂停检查点）", category: category)
            }
            if cfg.longSession == true {
                let count = max(200, cfg.longCount ?? 220)
                SessionManager.shared.insertFixtureSession(buildLongSession(count: count))
                AppLogger.shared.warn("[Fixture] 长会话夹具已播种 count=\(count)", category: category)
            }
            if let v = cfg.mixedVariants { FixtureHarness.mixedVariantFilter = v }
            if cfg.textOnly == true {
                let n = max(20, cfg.textOnlyCount ?? 100)
                SessionManager.shared.insertFixtureSession(buildTextOnly(count: n))
                AppLogger.shared.warn("[Fixture] 纯文本夹具已播种 count=\(n)", category: category)
            }
            if cfg.mixedCorpus == true {
                let n = max(20, cfg.mixedCount ?? 100)
                SessionManager.shared.insertFixtureSession(buildMixedCorpus(count: n))
                AppLogger.shared.warn("[Fixture] 混合语料已播种 count=\(n)", category: category)
            }
            if cfg.matrix == true { seedMatrix() }
            // [B0 · 2026-11-24] 采集类夹具先清空"学出来的行高缓存"，把起点钉死：
            // 该缓存边跑边学，两次采集之间会差 1~2px 的滚动位移（实测 dy=2px、内容完全一致），
            // 会让像素门禁假红。清空后每次采集都从"冷缓存"状态开始，可复现。
            if cfg.shot != nil || cfg.scroll != nil {
                SQLiteStore.shared.clearItemHeights()
                AppLogger.shared.warn("[Fixture] 已清空 item_heights（采集起点归一）", category: category)
            }
            // 外观强制**尽早**做：导航栏的玻璃圆钮会对系统外观做背板采样，
            // 若等到快照后才覆盖，那一瞬间的材质已按深色渲染过（2026-11-23 实测：
            // 深色设备上 02/03 两点在导航圆环处差 135/1081 像素，内容区完全一致）。
            if let mode = cfg.appearance?.lowercased() {
                let style: UIUserInterfaceStyle = (mode == "dark") ? .dark : .light
                for scene in UIApplication.shared.connectedScenes {
                    (scene as? UIWindowScene)?.windows.forEach { $0.overrideUserInterfaceStyle = style }
                }
            }
            if let action = cfg.lifecycle { performLifecycle(action) }
            // 首页模式：不打开任何会话，等界面稳定后直接截首页。
            if cfg.home == true {
                DispatchQueue.main.asyncAfter(deadline: .now() + 4.0) {
                    captureWindow(reason: "home")
                }
                return
            }
            guard let key = cfg.open else { return }
            if let session = resolveSession(key) {
                appState.selectedSession = session
            } else {
                // 真实会话由 SessionManager 异步载入：轮询最多 2s，成功后补截屏。
                @MainActor
                func tryOpen(_ remaining: Int) {
                    if let s = resolveSession(key) {
                        appState.selectedSession = s
                        if let shot = cfg.shot {
                            let delay = cfg.shotDelay ?? 1.0
                            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                                captureWindow(reason: shot)
                            }
                        }
                    } else if remaining > 0 {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { tryOpen(remaining - 1) }
                    } else {
                        let list = SessionManager.shared.allSessions().prefix(6).map { "\($0.id.uuidString.prefix(8)):\($0.title)" }.joined(separator: " | ")
                        AppLogger.shared.warn("[Fixture] 未打开会话 open=\(key) sessions=\(SessionManager.shared.allSessions().count) [\(list)]", category: category)
                    }
                }
                let t0 = CFAbsoluteTimeGetCurrent()
                @MainActor
                func waitLoaded(_ then: @escaping @MainActor () -> Void) {
                    let dt = CFAbsoluteTimeGetCurrent() - t0
                    if SessionManager.shared.isLoaded || dt > 3.0 {
                        let ms = Int(dt * 1000)
                        AppLogger.shared.warn("[Fixture] waitLoaded ms=\(ms) loaded=\(SessionManager.shared.isLoaded)", category: category)
                        if !SessionManager.shared.isLoaded {
                            AppLogger.shared.warn("[Fixture] loadTimeout ms=\(ms)", category: category)
                        }
                        then()
                        return
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { waitLoaded(then) }
                }
                waitLoaded { tryOpen(20) }
                return
            }
            if cfg.fakeStream == true {
                FakeStreamProbe.run()
            }
            if cfg.stableProbe == true {
                DispatchQueue.main.asyncAfter(deadline: .now() + 6.0) { startStableSweep() }
            }
            if cfg.growth == true { startGrowth() }
            if cfg.growthAbove == true { startGrowthAboveWhenReady() }
            if cfg.bench == true {
                // 静置 8s（没有任何滚动/增长）再测，避免测到排队时间。
                DispatchQueue.main.asyncAfter(deadline: .now() + 8.0) { HeightSelfCheck.runBench() }
            }
            if let sec = cfg.frameWindowSec, sec > 0 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    FramePacer.shared.start(reason: "manualDrag.window")
                    DispatchQueue.main.asyncAfter(deadline: .now() + Double(sec)) {
                        FramePacer.shared.stop()
                        captureWindow(reason: "manualDrag")
                    }
                }
            }
            if cfg.perfScroll == true {
                let steps = cfg.perfSteps ?? 120
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                    guard let cv = FixtureHarness.currentCollectionView() else {
                        AppLogger.shared.warn("[Fixture] perfScroll 拿不到列表", category: category)
                        return
                    }
                    runPerfScroll(cv: cv, steps: steps)
                }
            }
            if cfg.resume == true {
                DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) {
                    NotificationCenter.default.post(name: resumeNotification, object: nil)
                    AppLogger.shared.warn("[Fixture] 已注入「继续」", category: category)
                }
            }
            if cfg.thinkingCardTest == true {
                let cv = { HeightTableProbe.collectionView }
                var before: CGFloat = -1
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.9) {
                    before = cv()?.contentOffset.y ?? -1
                    NotificationCenter.default.post(name: openThinkingCardNotification, object: nil)
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 5.0) {
                    NotificationCenter.default.post(name: closeThinkingCardNotification, object: nil)
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 6.0) {
                    let after = cv()?.contentOffset.y ?? -1
                    AppLogger.shared.warn(String(format: "[ThinkCard] offsetBefore=%.1f offsetAfter=%.1f delta=%.1f", before, after, after - before), category: category)
                    if let shot = cfg.shot {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { captureWindow(reason: shot) }
                    }
                }
            }
            if let text = cfg.sendText, !text.isEmpty {
                sendTextAcked = false
                let t0 = CFAbsoluteTimeGetCurrent()
                @MainActor
                func attemptSend(_ n: Int) {
                    if sendTextAcked {
                        AppLogger.shared.warn("[Fixture] sendReady ms=\(Int((CFAbsoluteTimeGetCurrent() - t0) * 1000)) text=\(text.prefix(20))", category: category)
                        return
                    }
                    if n >= 40 {
                        AppLogger.shared.warn("[Fixture] sendNotReady ms=\(Int((CFAbsoluteTimeGetCurrent() - t0) * 1000)) — ChatView 未挂载", category: category)
                        return
                    }
                    if cfg.failRun == true {
                        FaultInjection.pendingRunFailure = cfg.failRunText ?? "（注入）网络中断"
                    }
                    NotificationCenter.default.post(name: sendTextNotification, object: text)
                    if cfg.stopAfterSend == true {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                            NotificationCenter.default.post(name: stopRunNotification, object: nil)
                        }
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { attemptSend(n + 1) }
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { attemptSend(0) }
            }
            // [C1] 诊断页夹具：先让会话跑起来产生样本，再弹页并截窗口。
            if cfg.diagnostics == true {
                DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) {
                    NotificationCenter.default.post(name: presentDiagnosticsNotification, object: nil)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 4.0) { captureWindow(reason: "diagnostics") }
                }
            }
            // [B4] 子代理页夹具：等 ChatView 挂上 `onReceive` 再发通知，然后延时截图。
            if cfg.subagent == true {
                pendingSubagent = buildSubagentFixture()
                DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) {
                    NotificationCenter.default.post(name: presentSubagentNotification, object: nil)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 4.0) { captureWindow(reason: "subagent") }
                }
            }
            AppLogger.shared.warn("[Fixture] 已打开 sid=\(appState.selectedSession?.id.uuidString ?? "-") title=\(appState.selectedSession?.title ?? "-") msgs=\(appState.selectedSession?.messages.count ?? 0)",
                                  category: category)
        }
    }

    private static func loadConfig() -> Config? {
        let url = sentinelURL
        guard let data = try? Data(contentsOf: url) else { return nil }
        let raw = String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if raw == "off" { return nil }
        guard let cfg = try? JSONDecoder().decode(Config.self, from: data) else {
            AppLogger.shared.warn("[Fixture] 哨兵 JSON 解析失败 path=\(url.path)", category: category)
            return nil
        }
        return cfg
    }

    private static func summary(_ c: Config) -> String {
        "seed=\(c.seed ?? false) clean=\(c.clean ?? false) open=\(c.open ?? "-") "
            + "scroll=\(c.scroll ?? "top") expand=\(c.expandThinking ?? false) shot=\(c.shot ?? "-")"
    }

    private static func resolveSession(_ key: String) -> ChatSession? {
        let lower = key.lowercased()
        if lower == "text-long" { return SessionManager.shared.session(id: textLongSessionID) }
        if lower == "long" { return SessionManager.shared.session(id: longSessionID) }
        if lower == "paused" { return SessionManager.shared.session(id: pausedSessionID) }
        if lower == "mixed" { return SessionManager.shared.session(id: mixedSessionID) }
        if lower == "text-only" || lower == "textonly" {
            return SessionManager.shared.session(id: textOnlySessionID)
        }
        if lower == "thinking-tools" { return SessionManager.shared.session(id: thinkingToolsSessionID) }
        if let uuid = UUID(uuidString: key) {
            if let s = SessionManager.shared.session(id: uuid) { return s }
            // 真实会话可能尚未载入内存：显式触发一次加载再查（不靠“等它自己载入”）。
            SessionManager.shared.load()
            return SessionManager.shared.session(id: uuid)
        }
        return nil
    }

    // MARK: - 播种

    // MARK: - [C4] 假流式驱动（不依赖网络）

    /// 用**真实的** `StreamPipeline`（同一 0.1s 窗口、同一 `StreamCoalescer`）跑一段确定性流，
    /// 并在消费者侧模拟"陈旧帧丢弃"，验证两件事：
    ///  ① 代际单调不重复、`isFinal` 只出现一次；
    ///  ② 丢帧后内容**仍然连续增长**（不停更）——这正是 D6 接线前必须确认的前提。
    ///
    /// 边界（必须说清）：它驱动的是**调度层**，不是 UI。真机上"画面上是否停更"还需要
    /// 真实模型会话才能验；本探针只证明数据面不会因丢帧而倒退/断流。
    @MainActor enum FakeStreamProbe {
        private static let logger = AppLogger(category: "FakeStream")

        static func run() {
            var appliedGen: UInt64 = 0
            var appliedText = ""
            var droppedStale = 0
            var generations: [UInt64] = []
            var finals = 0

            let pipeline = StreamPipeline(window: 0.1) { snap in
                generations.append(snap.generation)
                if snap.isFinal { finals += 1 }
                // 消费者侧：只接受比已应用更"新"的代际（模拟未来 D6 的闸门）+
                // 人为丢掉每第 3 帧，模拟"陈旧/重复帧被闸门拒绝"的情形。
                if snap.generation <= appliedGen || snap.generation % 3 == 0 {
                    droppedStale += 1
                    logger.warn("[FakeStream] DROP gen=\(snap.generation)（模拟陈旧帧被拒）")
                    return
                }
                appliedGen = snap.generation
                appliedText += "块\(snap.generation)"
                let mono = generations == generations.sorted()
                logger.warn("[FakeStream] gen=\(snap.generation) final=\(snap.isFinal ? 1 : 0) len=\(appliedText.count) mono=\(mono ? 1 : 0) dropped=\(droppedStale)")
            }

            // 8 帧、每 150ms 一帧（> 100ms 合批窗口）⇒ 每帧各产一个代际，能看出单调性；
            // 其中每第 3 帧会被上面的人为闸门丢掉 ⇒ 验证"丢帧后内容仍连续"。
            for i in 0..<8 {
                DispatchQueue.main.asyncAfter(deadline: .now() + Double(i) * 0.15) {
                    pipeline.request()
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                pipeline.finish()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    let mono = generations == generations.sorted()
                    let unique = Set(generations).count == generations.count
                    logger.warn("[FakeStream] 汇总 n=\(generations.count) mono=\(mono ? 1 : 0) unique=\(unique ? 1 : 0) finals=\(finals) droppedStale=\(droppedStale) textLen=\(appliedText.count)")
                    RenderHealth.shared.noteGeneration(appliedGen)
                }
            }
        }
    }

    // MARK: - [B4] 子代理详情页夹具

    /// ChatView 取走待弹出的子代理会话（一次性）。
    private(set) static var pendingSubagent: SubagentConversation?
    /// [C1] 诊断页弹出通知（ChatView 监听）。
    static let presentDiagnosticsNotification = Notification.Name("fixture.presentDiagnostics")
    /// [R8] 让 ChatView 走真实 `sendMessage`（DEBUG 夹具专用）。
    static let sendTextNotification = Notification.Name("fixture.sendText")
    static let openThinkingCardNotification = Notification.Name("fixture.openThinkingCard")
    static let closeThinkingCardNotification = Notification.Name("fixture.closeThinkingCard")
    nonisolated(unsafe) static var sendTextAcked = false
    /// [R7 回归] 让 ChatView 触发一次真实「继续」（走 resumeGeneration）。
    static let resumeNotification = Notification.Name("fixture.resume")
    /// [R8] 让 ChatView 触发一次「停止」（验证 stopped ≠ error）。
    static let stopRunNotification = Notification.Name("fixture.stopRun")
    static let presentSubagentNotification = Notification.Name("fixture.presentSubagent")

    static func takePendingSubagent() -> SubagentConversation? {
        defer { pendingSubagent = nil }
        return pendingSubagent
    }

    /// 确定性文案（不读真实数据、不含随机串），保证同一构建两次采集逐位相同。
    private static func buildSubagentFixture() -> SubagentConversation {
        let conv = SubagentConversation(id: UUID(uuidString: "F1C00000-0000-4000-8000-0000000000A1")!,
                                        name: "子代理·渲染取证",
                                        status: .completed)
        conv.modelDisplay = fixedModelName
        conv.thinkingDisplay = "高"
        conv.messages.append(SubagentMsg(
            role: .task,
            text: "请把这段会话的渲染层检查一遍：先看正文与代码块的行高是否被裁，再看工具圆点是否能点开详情。",
            isStreaming: false))
        let reply = SubagentMsg(
            role: .response,
            text: """
            检查完成，结论如下：

            1. 正文块的测量与绘制已同源（`renderText` 唯一输入）；
            2. 工具行不再占高度，圆点由思考行统一绘制；
            3. 代码块在附件路径下走 TextKit 精测，不走 CT 快路径。

            ```swift
            let height = RowMeasure.textHeight(attrs, width: 343)
            ```
            """,
            isStreaming: false)
        conv.messages.append(reply)
        return conv
    }

    // MARK: - [B0] 覆盖矩阵夹具（块类型 × 状态）

    /// 矩阵会话固定 id（幂等：重复 seed 覆盖同一个会话）
    static let matrixSessionID = UUID(uuidString: "F1C00000-0000-0000-0000-00000000FF01")!
    /// [H1] 混合语料会话（与长会话基线完全独立，避免污染性能基线）
    /// 供 buildMixedSession 使用的变体过滤（由 seed 路径设置）
    static var mixedVariantFilter: [Int]?

    static let mixedSessionID = UUID(uuidString: "F1C00000-0000-0000-0000-00000000FF02")!
    static let textOnlySessionID = UUID(uuidString: "F1C00000-0000-0000-0000-00000000FF03")!

    /// 用工具名驱动块类型，确保走生产投影路径（而不是伪造 AssistantBlockKind）
    private static let matrixToolNames: [String] = [
        "ask_user", "dispatch_subagent", "shell_execute", "file_read", "file_write",
        "file_edit", "browser", "apple_image", "memory_write",
    ]

    /// 可表达的状态；`paused` 暂不可落盘，误差格留待状态机收口
    private static let matrixStates: [(name: String, outcome: Outcome?)] = [
        ("正常", .completed), ("流式", nil), ("暂停", .paused), ("中断", .interrupted),
        ("错误", .error), ("空", .completed),
    ]

    static func seedMatrix() {
        var conv = Conversation(id: matrixSessionID, kind: .main, runState: .idle)
        conv.title = "[FIXTURE] 覆盖矩阵"
        conv.createdAt = epoch
        conv.updatedAt = epoch
        var seq: Int64 = 0
        var count = 0

        func add(_ name: String, tool: String, state: (name: String, outcome: Outcome?), kind: Block.Kind) {
            seq += 1
            let isEmpty = (state.name == "空")
            var payload: String?
            if kind == .toolCall {
                // [矩阵修正 · 2026-11-24] **必须写全 `ToolCallEvent` 的字段**：
                // 投影侧用 `JSONDecoder().decode(ToolCallEvent.self)` 还原工具调用，
                // 缺任一必填字段（id/wasInterrupted/timestamp/position/timelineOrder）
                // 就整条 decode 失败 ⇒ `toolCalls` 为空 ⇒ 该消息**一个块都没有**，
                // 屏上只剩标题行和状态行。此前矩阵里那 9 类工具行全是这种空行，
                // 等于"数据有实例、渲染没被验到"。
                // 时间戳用 `timeIntervalSinceReferenceDate`：Codable 的 Date 默认按 2001 纪元编码。
                let dict: [String: Any] = [
                    "id": UUID().uuidString,
                    "name": tool,
                    "arguments": "{\"activity\": \"\(name)·\(state.name)\"}",
                    "resultText": isEmpty ? "" : "\(name)·\(state.name) 的结果",
                    "success": state.outcome != .error,
                    "callID": "call_\(seq)",
                    "wasInterrupted": state.outcome == .interrupted,
                    "timestamp": epoch.timeIntervalSinceReferenceDate,
                    "position": 0,
                    "duration": 1.0,
                    "timelineOrder": seq,
                ]
                payload = (try? JSONSerialization.data(withJSONObject: dict))
                    .flatMap { String(data: $0, encoding: .utf8) }
            }
            let text: String? = (kind == .text || kind == .thinking)
                ? (isEmpty ? "" : "\(name)·\(state.name)：覆盖矩阵固定文本。") : nil
            let block = Block(seq: 1, kind: kind, text: text, payloadJSON: payload)
            var msg = Message(id: UUID(), seq: seq, role: .assistant, blocks: [block], outcome: state.outcome)
            msg.createdAt = epoch
            conv.messages.append(msg)
            count += 1
        }

        // [C3] 附件格：域模型里的 `.attachment` 块会被投影成 `ChatMessage.attachments`
        // （用户气泡的附件条），**助手行不渲染它** ⇒ 之前矩阵里那一格永远是空白，
        // 看起来像"附件渲染坏了"，其实压根没进渲染分支。
        // 真正会出卡片的是「正文里的本地文件链接」→ 适配器切出 `.file` 块 → `FileBlockView`。
        // 故附件格改用**带文件链接的正文**，并真的落一个文件，让那一格有可点的实体。
        let attachDir = FileSystemManager.shared.miniClawRoot
            .appendingPathComponent("fixture", isDirectory: true)
        try? FileManager.default.createDirectory(at: attachDir, withIntermediateDirectories: true)
        let attachFile = attachDir.appendingPathComponent("matrix-attachment.txt")
        if !FileManager.default.fileExists(atPath: attachFile.path) {
            try? "覆盖矩阵附件样例\n".write(to: attachFile, atomically: true, encoding: .utf8)
        }
        let attachLink = "[matrix-attachment.txt](\(attachFile.path))"

        for state in matrixStates {
            add("正文", tool: "", state: state, kind: .text)
            add("思考", tool: "", state: state, kind: .thinking)
            for tool in matrixToolNames { add(tool, tool: tool, state: state, kind: .toolCall) }
            add("附件·\(state.name)：\(attachLink)", tool: "", state: state, kind: .text)
        }

        _ = SQLiteStore.shared.saveDomainConversation(conv)
        // [矩阵修正 · 2026-11-24] 落库之后**必须**再投影回内存会话列表。
        // 此前只写库：`SessionManager` 的会话在启动时已从库加载过一遍，本次新写入的
        // 消息不会自动出现在内存里 ⇒ 夹具打开的是**上一轮**的旧内容（旧的坏 payload），
        // 表现为"改了夹具但截图没变"。
        // `persist: false`：库已由 `saveDomainConversation` 写好，这里只刷新内存。
        // 再回写一次会走有损投影（error → completed），矩阵的"错误"列会被抹平（实测）。
        SessionManager.shared.insertFixtureSession(DomainProjection.session(from: conv), persist: false)
        AppLogger.shared.warn("[Fixture] 矩阵夹具写入 \(count) 条（\(matrixStates.count) 状态 × \(count / matrixStates.count) 块）session=\(matrixSessionID.uuidString.prefix(8))",
                              category: category)
    }

    static func seedFixtures() {
        let a = buildTextLong()
        let b = buildThinkingTools()
        let c = buildPinnedSample()
        SessionManager.shared.insertFixtureSession(a)
        SessionManager.shared.insertFixtureSession(b)
        SessionManager.shared.insertFixtureSession(c)
        AppLogger.shared.warn("[Fixture] 播种完成 text-long=\(a.messages.count) msgs / thinking-tools=\(b.messages.count) msgs",
                              category: category)
    }

    static func cleanFixtures() {
        for id in [textLongSessionID, thinkingToolsSessionID, pinnedSessionID,
                   longSessionID, pausedSessionID]
            where SessionManager.shared.session(id: id) != nil {
            SessionManager.shared.deleteSession(id: id)
        }
        AppLogger.shared.warn("[Fixture] 夹具会话已删除", category: category)
    }

    /// 固定 id + 固定时间戳地造一条消息（不经过 SessionManager.addMessage，避免"现在"混进内容）。
    private static func makeMessage(_ session: ChatSession, role: MessageRole, _ content: String,
                                    at offset: TimeInterval, idSeed: Int) -> ChatMessage {
        let m = ChatMessage(role: role, content: content)
        m.id = UUID(uuidString: String(format: "F1C0AAAA-0000-4000-8000-%012X", idSeed))!
        m.createdAt = epoch.addingTimeInterval(offset)
        m.session = session
        return m
    }

    // MARK: - [P1] 长会话夹具（≥200 条）与程序化滚动测量

    /// 造一条 ≥200 条消息的会话：一问一答成对，正文短（3~4 行）以保证 220 条也不会把
    /// 单条渲染成本放大到失真——基线要测的是**列表滚动**，不是单块排版。
    static func buildPausedSession() -> ChatSession {
        let s = ChatSession(id: pausedSessionID, title: "[FIXTURE] 暂停态",
                            modelName: "fixture", agentName: "MiniClaw", source: "fixture")
        s.createdAt = epoch
        s.updatedAt = epoch.addingTimeInterval(120)
        ConversationRuntimeStore.shared.set(s, to: .paused, reason: "fixture.paused")
        s.titleIsPlaceholder = false
        var msgs: [ChatMessage] = []
        msgs.append(makeMessage(s, role: .user, "把这一轮的结论列出来。", at: 0, idSeed: 0x700))
        let answer = makeMessage(s, role: .assistant,
                                 "我先说两点：\n\n1) 高度权威已经收口；\n2) 剩下的就是暂停态往返。\n\n（本轮被暂停，随时可以继续。）",
                                 at: 30, idSeed: 0x701)
        answer.setPhase(.paused)
        msgs.append(answer)
        s.attachMessages(msgs)
        // [R7 回归] 造一个**暂停检查点**：真实的"暂停"就是这样落盘的（AgentTaskStore）。
        // 重启后 `ChatView.restoreSessionState` 靠它重建 runtime 并置 isPaused ⇒ 输入栏「继续」可达。
        // 没有检查点时只能验到"气泡显示已暂停"，继续按钮永远是死的（这正是 §15.4 未验证项）。
        return s
    }

    /// [H1 · 2026-11-28] **混合语料**：长短句、代码块、列表、中英混排、表格、引用混合。
    /// 只服务影子采样（`source=synthetic`），**不参与性能基线**；`buildLongSession` 保持原样。
    static func buildMixedCorpus(count: Int = 100) -> ChatSession {
        let s = ChatSession(id: mixedSessionID, title: "[FIXTURE] 混合语料 \(count)",
                            modelName: "fixture", agentName: "MiniClaw", source: "fixture")
        s.createdAt = epoch
        s.updatedAt = epoch.addingTimeInterval(TimeInterval(count * 20))
        ConversationRuntimeStore.shared.set(s, to: .completed, reason: "fixture.mixed")
        s.titleIsPlaceholder = false

        let longText = """
        这是一段用于测量长文本布局的正文，长度约三百字。它包含中文全角标点、数字 1234567890，        以及英文 mixed English words 混排。行内代码 `let x = 42` 与加粗**重点**也会出现在这里，        用来覆盖行内样式的测量路径。段落之间会留出空行，模拟真实 Markdown 的段间距。
        """
        let variants: [String] = [
            "短句一条。",
            "两行文字，第二行也不长。\n第二行结束。",
            longText,
            longText + "\n\n" + longText,
            "```swift\nfunc measure(_ w: CGFloat) -> CGFloat {\n    usedRect(for: container).height\n}\n```",
            "- 列表项一\n- 列表项二\n- 列表项三，稍长一点，用来触发折行",
            "1. 有序一\n2. 有序二\n3. 有序三",
            "| 列 A | 列 B |\n|---|---|\n| 1 | 2 |\n| 3 | 4 |",
            "> 引用一段：这是一句被引用的话，用于覆盖引用块样式。",
            "Mixed 中英 sentence with numbers 42 and symbols `a+b`, **bold**, *italic*."
        ]
        let pool: [String] = {
            guard let f = mixedVariantFilter, !f.isEmpty else { return variants }
            let picked = f.compactMap { $0 < variants.count ? variants[$0] : nil }
            return picked.isEmpty ? variants : picked
        }()
        var msgs: [ChatMessage] = []
        var t: TimeInterval = 0
        for i in 0..<count {
            let body = pool[i % pool.count]
            if i % 2 == 0 {
                msgs.append(makeMessage(s, role: .user, "第 \(i / 2 + 1) 问：\(body)", at: t, idSeed: 0x700 + i))
            } else {
                msgs.append(makeMessage(s, role: .assistant, "第 \(i / 2 + 1) 答：\n\n\(body)", at: t, idSeed: 0x700 + i))
            }
            t += 20
        }
        for m in msgs { s.messages.append(m) }
        return s
    }

    /// [D1 · 基准夹具] N 条消息，每条一段 80~150 字纯文本。
    /// 形状固定：b: 行数 = 消息数，其余只有 header/footer，便于统计"覆盖率/跳变"。
    static func buildTextOnly(count: Int = 100) -> ChatSession {
        let s = ChatSession(id: textOnlySessionID, title: "[FIXTURE] 纯文本 \(count)",
                            modelName: "fixture", agentName: "MiniClaw", source: "fixture")
        s.createdAt = epoch
        s.updatedAt = epoch.addingTimeInterval(TimeInterval(count * 20))
        ConversationRuntimeStore.shared.set(s, to: .completed, reason: "fixture.textOnly")
        s.titleIsPlaceholder = false
        var msgs: [ChatMessage] = []
        var t: TimeInterval = 0
        let base = "这一段用于测量折行与行高，长度在八十到一百五十字之间浮动。它包含中文全角标点、数字 1234567890、以及少量英文 words 混排，用来覆盖行内样式的测量路径。段末不留空行，避免把\"末行不满\"算成额外一行。"
        for i in 0..<count {
            let extra = String(repeating: "补充一句让它更长一点。", count: i % 4)
            let body = "第 \(i / 2 + 1) 条：\(base)\(extra)"
            if i % 2 == 0 {
                msgs.append(makeMessage(s, role: .user, body, at: t, idSeed: 0x800 + i))
            } else {
                msgs.append(makeMessage(s, role: .assistant, body, at: t, idSeed: 0x800 + i))
            }
            t += 20
        }
        s.attachMessages(msgs)
        return s
    }

    static func buildLongSession(count: Int = 220) -> ChatSession {
        let s = ChatSession(id: longSessionID, title: "[FIXTURE] 长会话 220",
                            modelName: "fixture", agentName: "MiniClaw", source: "fixture")
        s.createdAt = epoch
        s.updatedAt = epoch.addingTimeInterval(TimeInterval(count * 20))
        ConversationRuntimeStore.shared.set(s, to: .completed, reason: "fixture.long")
        s.titleIsPlaceholder = false
        var msgs: [ChatMessage] = []
        var t: TimeInterval = 0
        var i = 0
        while msgs.count < count {
            let n = i / 2 + 1
            if i % 2 == 0 {
                msgs.append(makeMessage(s, role: .user,
                                        "第 \(n) 问：这一条用于长会话滚动基线，内容固定。",
                                        at: t, idSeed: 0x600 + i))
            } else {
                msgs.append(makeMessage(s, role: .assistant,
                                        "第 \(n) 答：固定三段文本，用于测量滚动时的布局与绘制开销。\n\n第二段保持同等长度，避免单条高度差过大影响基线。\n\n第三段结束。",
                                        at: t, idSeed: 0x600 + i))
            }
            t += 20
            i += 1
        }
        s.attachMessages(msgs)
        return s
    }

    /// 程序化滚动测量窗口：按 runloop 节拍逐步下移，`FramePacer` 采帧，结束后截图。
    /// 边界：它不是"真实拖动"——`setContentOffset` 不产生 decel/drag 事件，
    /// 因此只能代表"列表在有新内容进入视口时的布局+绘制开销"，不能替代手势期的表现。
    /// 程序化滚动测量窗口：**按 60Hz 节拍逐步下移**（每帧一步，≈ 一次快速滑动），
    /// `FramePacer` 同期采帧，滚完截图。
    ///
    /// 为什么不用 `DispatchQueue.main.async` 连发：那样 120 步会在**一个 runloop 里**跑完
    /// （实测 0.10s 就到底），等于"瞬移一次"，采不到任何滚动期的帧数据。
    /// [F34] 定位循环是否已收工 / 增长是否已开始（增长期间 tick 不许再写 offset）
    private static var positioningDone = false
    private static var growthActive = false
    private static var perfTimer: Timer?

    static func runPerfScroll(cv: UICollectionView, steps: Int) {
        // 从**当前贴底位置向上**滚：会话页在贴底时会把 offset 钉回底部（自动跟随），
        // 往下滚会被它拉回 ⇒ 实测 y 一直停在 25613、等于没滚。向上翻历史不会被钉，
        // 而且这正是用户最常见的动作（回看）。
        cv.layoutIfNeeded()
        // 关掉"自动贴底"：会话页在贴底时会把 offset 反复钉回底部（实测 120 步只走了 669pt，
        // 其余全被拉回）⇒ 采到的帧里混着回拉。测量窗口只要纯滚动的负载。
        (cv.collectionViewLayout as? MessageListLayout)?.isAutoScrollPinning = false
        AppLogger.shared.warn("[Fixture] perfScroll 开始 steps=\(steps) contentH=\(Int(cv.contentSize.height)) y=\(Int(cv.contentOffset.y))", category: category)
        let beginAt = CACurrentMediaTime()
        // 回顶后先静一帧再开始采：避免把"跳回顶部"那一次重排算进滚动窗口。
        while CACurrentMediaTime() - beginAt < 0.2 { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
        FramePacer.shared.start(reason: "perfScroll.60hz.\(steps)steps")
        var i = 0
        perfTimer?.invalidate()
        perfTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { t in
            guard i < steps else {
                t.invalidate()
                perfTimer = nil
                let w = FramePacer.shared.stop()
                AppLogger.shared.warn("[Fixture] perfScroll 结束 steps=\(steps) frames=\(w?.frames ?? -1) y=\(Int(cv.contentOffset.y))", category: category)
                // 若本次还要弹诊断页（`diagnostics:true`），截图交给诊断页那条路径：
                // 否则这里先截，`captureDone` 一置位，诊断页就再也截不到（实测踩过）。
                if config?.diagnostics != true {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                        captureWindow(reason: "perfScroll")
                    }
                }
                return
            }
            let maxY = max(0, cv.contentSize.height - cv.bounds.height + cv.adjustedContentInset.bottom)
            let floorY = -cv.adjustedContentInset.top
            let y = max(floorY, min(maxY, cv.contentOffset.y - 24))
            cv.setContentOffset(CGPoint(x: 0, y: y), animated: false)
            cv.layoutIfNeeded()
            i += 1
        }
    }

    // MARK: - 夹具 A：纯文本长文（≥6 屏，全部为正文段落 + 小标题 + 列表，无表格/无思考）

    static func buildTextLong() -> ChatSession {
        let s = ChatSession(id: textLongSessionID, title: "[FIXTURE] 长文本",
                            modelName: "fixture", agentName: "MiniClaw", source: "fixture")
        s.createdAt = epoch
        s.updatedAt = epoch.addingTimeInterval(900)
        ConversationRuntimeStore.shared.set(s, to: .completed, reason: "fixture.seed")
        s.titleIsPlaceholder = false
        var msgs: [ChatMessage] = []
        var t: TimeInterval = 0
        for i in 0..<8 {
            msgs.append(makeMessage(s, role: .user, textLongQuestion(i), at: t, idSeed: 0x101 + i * 2))
            t += 30
            msgs.append(makeMessage(s, role: .assistant, textLongAnswer(i), at: t, idSeed: 0x102 + i * 2))
            t += 30
        }
        s.attachMessages(msgs)
        return s
    }

    private static func textLongQuestion(_ i: Int) -> String {
        "第 \(i + 1) 个问题：用固定的段落长度和固定的行距，说明「高度缓存」为什么必须由单一来源负责。"
    }

    /// 4 段固定正文轮转组合 ⇒ 每次生成的内容逐字节一致，且足够长（约 20 行/条）。
    private static let prosePool: [String] = [
        "行高的唯一事实来源必须是布局本身，而不是任何一处「顺手记住的数字」。缓存一旦成为第二个事实来源，它就会在内容、宽度、字号、语言任何一项变化时与布局分叉，而分叉的第一现场永远在屏幕之外，等到用户滚到那里才被发现。",
        "对账的意义不在于把误差压到零，而在于让误差在可观测的窗口里出现。一旦误差只在「用户抱怨」这个窗口里出现，它就已经从工程问题退化为运气问题：既无法复现，也无法证伪，最后只能靠改阈值和加开关来掩盖。",
        "流式渲染把这个问题放大了一个量级。同一块内容在一次回复里会被测量几十上百次，每次测量都可能落在一个还没定型的中间态上；如果中间态被当成终态写进缓存，界面就会稳定地显示一个错误的答案，而且滚开再滚回也不会自愈。",
        "确定性不是测试的奢侈品，而是判据的前提。同一次采集如果换一个时刻重跑就得到另一张图，那么「改前 / 改后」的比较就不再指向代码差异，而是指向采集噪声；此时任何结论都不可信，包括「看起来没变」。",
    ]

    private static func textLongAnswer(_ i: Int) -> String {
        let a = prosePool[i % prosePool.count]
        let b = prosePool[(i + 1) % prosePool.count]
        let c = prosePool[(i + 2) % prosePool.count]
        return """
        ## 第 \(i + 1) 节 · 观测量与守恒

        \(a)

        \(b)

        ### 三条约束

        - 测量只能发生在终态：任何"计划值"都不允许冒充实测值，否则终态永远等不到校正。
        - 失效必须显式：宽度、字号、内容指纹三者任一变化都要让旧高度立即作废，而不是降级使用。
        - 缓存只做加速：把它整块删掉，界面应当变慢，但不应变错。

        \(c)

        > 第 \(i + 1) 节的结论：可观测性优先于性能，性能优先于"看起来对"。
        """
    }

    // MARK: - 夹具 C：置顶样本（首页基线要覆盖「置顶」分组与徽标）

    static func buildPinnedSample() -> ChatSession {
        let s = ChatSession(id: pinnedSessionID, title: "[FIXTURE] 置顶样本",
                            modelName: "fixture", agentName: "MiniClaw",
                            source: "fixture", status: .completed, isPinned: true)
        s.createdAt = epoch
        s.updatedAt = epoch.addingTimeInterval(1800)
        s.titleIsPlaceholder = false
        let ask = makeMessage(s, role: .user,
                              "这条会话用来占位置顶分组，验证首页在置顶与非置顶混合时的排版。",
                              at: 0, idSeed: 0x301)
        let answer = makeMessage(s, role: .assistant,
                                 "已置顶。列表里它的时间与消息条数都是固定的，因此可以当像素基线。",
                                 at: 20, idSeed: 0x302)
        answer.previewText = "已置顶。列表里它的时间与消息条数都是固定的，因此可以当像素基线。"
        s.attachMessages([ask, answer])
        return s
    }

    // MARK: - 夹具 B：含思考 / 工具 / 表格（T1 要求的第二套采集面）

    static func buildThinkingTools() -> ChatSession {
        let s = ChatSession(id: thinkingToolsSessionID, title: "[FIXTURE] 思考与工具",
                            modelName: "fixture", agentName: "MiniClaw", source: "fixture")
        s.createdAt = epoch
        s.updatedAt = epoch.addingTimeInterval(1200)
        ConversationRuntimeStore.shared.set(s, to: .completed, reason: "fixture.seed")
        s.titleIsPlaceholder = false
        var msgs: [ChatMessage] = []
        msgs.append(makeMessage(s, role: .user, thinkingToolsQuestion(0), at: 0, idSeed: 0x201))
        msgs.append(thinkingToolsAnswer(s, index: 0, at: 20, idSeed: 0x202))
        msgs.append(makeMessage(s, role: .user, thinkingToolsQuestion(1), at: 120, idSeed: 0x203))
        msgs.append(thinkingToolsAnswer(s, index: 1, at: 140, idSeed: 0x204))
        s.attachMessages(msgs)
        return s
    }

    private static func thinkingToolsQuestion(_ i: Int) -> String {
        i == 0
            ? "帮我统计这三个目录的文件数，并把结果整理成表格。"
            : "表格里第二行那个数字对不上，重新核对一遍，顺便给个能复现的命令。"
    }

    /// 一次完整回复：思考段 ×2 + 工具调用 ×2 + 正文（含表格与代码块）。
    private static func thinkingToolsAnswer(_ s: ChatSession, index: Int, at offset: TimeInterval,
                                            idSeed: Int) -> ChatMessage {
        let m = makeMessage(s, role: .assistant, thinkingToolsBody(index), at: offset, idSeed: idSeed)
        // 思考段：与 `reasoning` 同时写入，保证「单段兜底」与「分段」两条渲染路径都走得到。
        m.reasoning = "先确认目录是否存在，再分别统计；如果某个目录不存在，要在结果里显式说明，而不是当成 0。"
        m.reasoningSegments = [
            ReasoningSegment(index: 0, text: "先确认目录是否存在，再分别统计；如果某个目录不存在，要在结果里显式说明，而不是当成 0。",
                             position: 0, timelineOrder: 1),
            ReasoningSegment(index: 1, text: "数字对不上时，优先核对统计口径（是否包含隐藏文件），口径一致再怀疑数据。",
                             position: 0, timelineOrder: 3),
        ]
        let t0 = ToolCallEvent(name: "shell",
                               arguments: "{\"activity\":\"统计文件数\",\"command\":\"ls -1 | wc -l\"}",
                               resultText: "128", success: true,
                               timestamp: epoch.addingTimeInterval(offset + 4),
                               position: 0, duration: 1.4, timelineOrder: 2)
        let t1 = ToolCallEvent(name: "shell",
                               arguments: "{\"activity\":\"核对隐藏文件\",\"command\":\"ls -1a | wc -l\"}",
                               resultText: "131", success: true,
                               timestamp: epoch.addingTimeInterval(offset + 12),
                               position: 0, duration: 2.1, timelineOrder: 4)
        m.toolCalls = [t0, t1]
        m.previewText = "三个目录的文件数已整理成表格，第二行口径差异来自隐藏文件。"
        m.taskElapsedSeconds = 18.5
        m.outputSpeedTPS = 42.0
        return m
    }

    /// 正文：表格 + 代码块 + 短段落。表格和代码块是最容易受高度变化影响的两种块，必须进基线。
    private static func thinkingToolsBody(_ i: Int) -> String {
        let note = i == 0
            ? "下面是三个目录的统计结果（口径：不含隐藏文件）。"
            : "核对后差异来自 `ls -1` 不统计隐藏文件；第二行的 131 才是包含隐藏文件的数字。"
        return """
        \(note)

        | 目录 | 文件数 | 备注 |
        | --- | ---: | --- |
        | `/tmp/a` | 128 | 常规文件 |
        | `/tmp/b` | 131 | 含 3 个隐藏文件 |
        | `/tmp/c` | 64 | 空目录已跳过 |

        复现命令：

        ```sh
        for d in /tmp/a /tmp/b /tmp/c; do
          printf '%s\\t' "$d"
          ls -1a "$d" | wc -l
        done
        ```

        结论：口径写进命令里，结论才可复现；否则同一句话在两次核对之间就会自相矛盾。
        """
    }

    // MARK: - 生命周期动作（验证删除 / 清空）

    /// 只允许对两套夹具会话动手。故意不接受任意 UUID：
    /// 夹具是"能改真库"的调试工具，边界越窄越安全。
    private static func performLifecycle(_ action: String) {
        let parts = action.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2 else {
            AppLogger.shared.warn("[Fixture] lifecycle 参数非法 \(action)", category: category)
            return
        }
        let verb = parts[0].lowercased()
        let key = parts[1]
        guard key == "text-long" || key == "thinking-tools" else {
            AppLogger.shared.warn("[Fixture] lifecycle 只允许夹具会话 key，拒绝 \(key)", category: category)
            return
        }
        let id = (key == "text-long") ? textLongSessionID : thinkingToolsSessionID
        guard let session = SessionManager.shared.session(id: id) else {
            AppLogger.shared.warn("[Fixture] lifecycle 目标不存在 \(key)", category: category)
            return
        }
        switch verb {
        case "anchor":
            // 只设游标、不清空：与下一步的 clear 配对，才能证明"清空确实把它清了"。
            guard let anchor = session.messages.first?.id else { return }
            session.compactAnchorID = anchor
            session.compactSummary = "[FIXTURE] 压缩摘要（验证截断失效）"
            SessionManager.shared.persist(session)
            AppLogger.shared.warn("[Fixture] lifecycle 设游标 \(anchor.uuidString.prefix(8))", category: category)
        case "delete":
            SessionManager.shared.deleteSession(session)
            AppLogger.shared.warn("[Fixture] lifecycle delete 完成 \(key)", category: category)
        case "clear":
            // 先人为设一个压缩游标（并落盘），再清空：用来验证"截断必须让游标失效"。
            // 只在 lifecycle 动作里这么做，正常夹具不带锚点（否则会多出折叠横幅，污染像素基线）。
            if let anchor = session.messages.first?.id {
                session.compactAnchorID = anchor
                session.compactSummary = "[FIXTURE] 压缩摘要（验证截断失效）"
                SessionManager.shared.persist(session)
                AppLogger.shared.warn("[Fixture] lifecycle 预置游标 \(anchor.uuidString.prefix(8))", category: category)
            }
            ConversationLifecycle.shared.clear(conversationID: id)
            SessionManager.shared.removeAllMessages(from: session)
            ConversationRuntimeStore.shared.set(session, to: .completed, reason: "fixture.clear")
            AppLogger.shared.warn("[Fixture] lifecycle clear 完成 \(key)", category: category)
        default:
            AppLogger.shared.warn("[Fixture] lifecycle 未知动作 \(verb)", category: category)
        }
    }

    // MARK: - 滚动与截图

    /// 由 `applySnapshot` 在 `layoutIfNeeded()` 之后调用。只在配置了 `open` 时动作，且每次进程只跑一次。
    /// [P1] 最近一次被夹具用到的列表（性能测量窗口要用同一个实例）。
    private static weak var lastCollectionView: UICollectionView?
    static func currentCollectionView() -> UICollectionView? { lastCollectionView }
    /// [F15] 列表的视图模型：增长夹具要改的就是它 `messages[*].blocks[*].content`。
    private static weak var lastViewModel: MessageListModel?

    // MARK: - [F15] 流式增长夹具

    private static var growthTick = 0

    /// 每 0.5s 追加 20 字，共 10 次；每次 `invalidateLayout()` 让整表重建。
    /// 判据：`[Growth]` 10 行且 len 递增；`[Table] total` 单调不减且末次 > 首次；ms 中位 ≤ 8。
    static func startGrowth() {
        HeightTableProbe.inGrowthWindow = true
        growthTick = 0
        let timer = Timer(timeInterval: 0.5, repeats: true) { t in
            guard let cv = currentCollectionView(),
                  let msg = lastViewModel?.messages.last,
                  let blk = msg.blocks.last(where: { $0.kind == .text }) else {
                AppLogger.shared.warn("[Growth] skip（拿不到块）", category: "Height")
                return
            }
            growthTick += 1
            if growthTick > 10 { HeightTableProbe.inGrowthWindow = false; t.invalidate(); return }
            blk.content += String(repeating: "长", count: 20)
            cv.collectionViewLayout.invalidateLayout()
            AppLogger.shared.warn("[Growth] tick=\(growthTick) len=\(blk.content.count)", category: "Height")
        }
        RunLoop.main.add(timer, forMode: .common)
    }

    /// [F34] 等定位循环收工（positioningDone）+ 1.5s 稳定，再开始增长。
    static func startGrowthAboveWhenReady(depth: Int = 0) {
        guard depth < 40 else {
            AppLogger.shared.warn("[Growth] 等定位收工超时，直接开始", category: "Height")
            startGrowthAbove()
            return
        }
        if positioningDone {
            // [F47] 先收键盘，再等 1.5s 让 inset 过渡走完，避免第一拍撞上键盘高度变化
            currentCollectionView()?.window?.endEditing(true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { startGrowthAbove() }
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { startGrowthAboveWhenReady(depth: depth + 1) }
        }
    }

    /// [F25] 视口上方增长：改最前面那条消息的正文块 ⇒ 可见区域整体被往下推，用来验锚点补偿。
    static func startGrowthAbove() {
        HeightTableProbe.inGrowthWindow = true
        growthActive = true
        growthTick = 0
        let timer = Timer(timeInterval: 0.5, repeats: true) { t in
            guard let cv = currentCollectionView(),
                  let msgs = lastViewModel?.messages,
                  let msg = msgs.prefix(12).first(where: { m in
                      m.role != .user && m.blocks.contains { $0.kind == .text } }),
                  let blk = msg.blocks.last(where: { $0.kind == .text }) else {
                AppLogger.shared.warn("[Growth] skip（视口上方没有文本块）", category: "Height")
                return
            }
            growthTick += 1
            if growthTick > 15 { HeightTableProbe.inGrowthWindow = false; t.invalidate(); return }
            blk.content += String(repeating: "长", count: 20)
            cv.collectionViewLayout.invalidateLayout()
            AppLogger.shared.warn("[Growth] tick=\(growthTick) len=\(blk.content.count) above=1", category: "Height")
        }
        RunLoop.main.add(timer, forMode: .common)
    }

    // MARK: - [F11] 稳定态扫描（只读探针，不改任何几何）

    private static var stableSweepFinished = false

    /// 逐屏滚动 + 每屏静止后再探针。**探针只读**：不排期布局、不改 offset 之外的东西。
    static func startStableSweep() {
        guard !stableSweepFinished else { return }
        stableSweepFinished = true
        stableStep(index: 0)
    }

    private static func stableStep(index: Int) {
        guard let cv = currentCollectionView() else {
            AppLogger.shared.warn("[Stable] 拿不到列表", category: "RenderProbe")
            return
        }
        let maxY = max(0, cv.contentSize.height - cv.bounds.height)
        let y = min(maxY, CGFloat(index) * 700)
        cv.setContentOffset(CGPoint(x: 0, y: y), animated: false)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) {
            probeVisibleStable(y: y)
            if y < maxY - 1 {
                stableStep(index: index + 1)
            } else {
                AppLogger.shared.warn("[Stable] 扫描结束 steps=\(index + 1) contentH=\(Int(cv.contentSize.height))", category: "RenderProbe")
            }
        }
    }

    private static func probeVisibleStable(y: CGFloat) {
        guard let cv = currentCollectionView() else { return }
        var probed = 0
        for cell in cv.visibleCells {
            if let tv = firstMarkdownTextView(in: cell) {
                tv.emitStableProbe(offsetTag: y)
                probed += 1
            }
        }
        AppLogger.shared.warn("[Stable] off=\(Int(y)) cells=\(cv.visibleCells.count) probed=\(probed)", category: "RenderProbe")
        // [F11b] 3.3s 后同一位置再读一次（tag 带 .5）：区分「首帧瞬态会自愈」与「静止态真裁切」。
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.3) {
            guard let cv2 = currentCollectionView() else { return }
            for cell in cv2.visibleCells {
                if let tv = firstMarkdownTextView(in: cell) {
                    tv.emitStableProbe(offsetTag: y + 0.5)
                }
            }
            AppLogger.shared.warn("[Stable] late off=\(Int(y)) cells=\(cv2.visibleCells.count)", category: "RenderProbe")
        }
    }

    private static func firstMarkdownTextView(in view: UIView) -> MarkdownTextView? {
        if let tv = view as? MarkdownTextView { return tv }
        for sub in view.subviews {
            if let hit = firstMarkdownTextView(in: sub) { return hit }
        }
        return nil
    }

    static func noteSnapshotApplied(cv: UICollectionView, vm: MessageListModel?) {
        lastCollectionView = cv
        lastViewModel = vm
        guard let cfg = config, cfg.open != nil, !scrollScheduled else { return }
        scrollScheduled = true
        if cfg.expandThinking == true { expandThinking(vm) }
        // [P1] 性能测量窗口自己控制滚动与截图：这里若继续跑"定位到 scroll=top"的定型循环，
        // 会和测量驱动抢 offset（实测：滚到 2880 又被拉回 40），采到的帧就不是滚动的帧。
        if cfg.perfScroll == true { return }
        if let mode = cfg.appearance?.lowercased() {
            cv.window?.overrideUserInterfaceStyle = (mode == "dark") ? .dark : .light
            AppLogger.shared.warn("[Fixture] 强制外观 \(mode)", category: category)
        }
        AppLogger.shared.warn("[Fixture] 会话快照已应用，开始定位 scroll=\(cfg.scroll ?? "top")", category: category)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak cv] in
            guard let cv else {
                AppLogger.shared.warn("[Fixture] collectionView 已释放，放弃采集", category: category)
                return
            }
            tick(cv: cv, tries: 0, lastHeight: -1, stableTicks: 0)
        }
    }

    /// 每 0.25s 复述一次目标 offset（吸收迟到的内容高度校正），高度连续 6 次不变即认为定型。
    nonisolated(unsafe) private static var didRoundTrip = false

    private static func tick(cv: UICollectionView, tries: Int, lastHeight: CGFloat, stableTicks: Int) {
        // [F34] 增长开始后定位循环必须收工：它会把 offset 按旧内容高重算成中位（实测 3563→1782）
        guard !growthActive else { return }
        guard tries < 60 else {
            positioningDone = true
            AppLogger.shared.warn("[Fixture] 等待定型超时 tries=\(tries)，按当前状态截图", category: category)
            capture(cv)
            return
        }
        // [D1] 往返滚动：用 scrollToItem（锚定 item），并用"可见区间"当证据
        if (config?.scroll ?? "").lowercased() == "roundtrip", !didRoundTrip {
            didRoundTrip = true
            func vis(_ tag: String) {
                let idxs = cv.indexPathsForVisibleItems.sorted { $0.item < $1.item }.map(\.item)
                AppLogger.shared.warn(
                    "[Scroll] phase=\(tag) visibleFirst=\(idxs.first ?? -1) visibleLast=\(idxs.last ?? -1) total=\(cv.numberOfItems(inSection: 0))",
                    category: category)
            }
            vis("before")
            let last = max(0, cv.numberOfItems(inSection: 0) - 1)
            if last > 0 { cv.scrollToItem(at: IndexPath(item: last, section: 0), at: .bottom, animated: false) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                vis("bottom")
                cv.scrollToItem(at: IndexPath(item: 0, section: 0), at: .top, animated: false)
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { vis("top") }
            }
        }
        // 非前台（锁屏 / 切走 / 镜像断线）时 App 的窗口不参与合成，drawHierarchy 只能拿到黑帧。
        // 这种情况必须**等**，不能截：否则会产出一张全黑图并被当成"基线"（2026-11-23 实踩）。
        guard isForegroundActive(cv) else {
            if tries == 0 {
                AppLogger.shared.warn("[Fixture] 当前非前台，等待回到前台再定位", category: category)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak cv] in
                guard let cv else { return }
                tick(cv: cv, tries: tries, lastHeight: lastHeight, stableTicks: 0)
            }
            return
        }
        let target = targetOffset(cv)
        cv.setContentOffset(CGPoint(x: 0, y: target), animated: false)
        cv.layoutIfNeeded()
        let h = cv.contentSize.height
        // 定型判据：contentSize **连续 3.0s（12 tick）不动** 才算定型。
        // 实测 1.5s 不够：后台高度预排版会把总高再修 5–10pt（7502.5 → 7496.2 → 7492.5），
        // 若在中间态截图，mid 预置会因 offset=maxOff/2 随总高漂移而整屏错位（§T1 首次实测 10.8% 差异）。
        let stable = abs(h - lastHeight) < 0.5 ? stableTicks + 1 : 0
        if abs(h - lastHeight) >= 0.5 {
            AppLogger.shared.warn("[Fixture] contentH 变化 \(fmt(lastHeight)) → \(fmt(h)) tick=\(tries)", category: category)
        }
        if stable >= 12 && tries >= 12 {
            positioningDone = true
            AppLogger.shared.warn("[Fixture] 位置定型 offset=\(fmt(cv.contentOffset.y)) contentH=\(fmt(h)) "
                                  + "maxOff=\(fmt(maxOffset(cv))) ticks=\(tries)", category: category)
            let delay = config?.shotDelay ?? 1.0
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak cv] in
                guard let cv else { return }
                // [F34] 增长已开始时，这次「截图前再落位」不许再改 offset（它会在 shotDelay 后
                // 按当时内容高重算中位，正好落在 publish 前一刻，实测把 offset 从 3563 写成 1782）
                if !growthActive {
                    cv.setContentOffset(CGPoint(x: 0, y: targetOffset(cv)), animated: false)
                    cv.layoutIfNeeded()
                }
                capture(cv)
            }
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak cv] in
            guard let cv else { return }
            tick(cv: cv, tries: tries + 1, lastHeight: h, stableTicks: stable)
        }
    }

    private static func maxOffset(_ cv: UICollectionView) -> CGFloat {
        max(0, cv.contentSize.height - cv.bounds.height + cv.adjustedContentInset.bottom)
    }

    private static func targetOffset(_ cv: UICollectionView) -> CGFloat {
        let insetTop = cv.adjustedContentInset.top
        let maxOff = maxOffset(cv)
        return snapped(rawTargetOffset(cv, insetTop: insetTop, maxOff: maxOff))
    }

    /// 取整到整点：`maxOff` 与 item 帧都是小数（总高每次冷启会漂 ±6pt），
    /// 亚像素 offset 会让导航栏玻璃圆钮的边框采样跟着变 —— 2026-11-23 实测
    /// 两次基线在「返回/更多」按钮的圆环上出现 62~1064 个差异像素，内容区一模一样。
    /// 取整后位图不再依赖当次的浮点尾数。
    private static func snapped(_ value: CGFloat) -> CGFloat {
        value.rounded()
    }

    private static func rawTargetOffset(_ cv: UICollectionView, insetTop: CGFloat, maxOff: CGFloat) -> CGFloat {
        let preset = (config?.scroll ?? "top").lowercased()
        // `item:N` = 把第 N 个 item（0 基）的顶边对齐到视口顶(含 inset)。
        // 为什么需要它：**总内容高跨启动不可复现**（实测 7492.51 / 7498.84，稳定但每次不同），
        // 所以 `maxOff/2` 这类"按比例定位"会把高度漂移放大成整屏位移（§T1 实测 19.8% 差异）。
        // 按 item 锚定后，视口里的**内容**是同一段，高度漂移改为由 sidecar 里的 `contentH` 记录，
        // 不再污染像素判据。
        if preset.hasPrefix("item:") {
            let n = Int(preset.dropFirst(5)) ?? 0
            if let attrs = cv.layoutAttributesForItem(at: IndexPath(item: n, section: 0)) {
                return min(max(attrs.frame.minY - insetTop, -insetTop), maxOff)
            }
            return -insetTop
        }
        switch preset {
        case "top": return -insetTop
        case "bottom": return maxOff
        case "mid": return maxOff / 2
        default:
            if let f = Double(preset) { return maxOff * CGFloat(min(max(f, 0), 1)) }
            return -insetTop
        }
    }

    private static func fmt(_ v: CGFloat) -> String { String(format: "%.1f", v) }

    /// 展开所有思考块（只改渲染模型上的 UI 状态，不碰高度缓存；下一次快照自然按展开态投产）。
    private static func expandThinking(_ vm: MessageListModel?) {
        guard let vm else { return }
        var n = 0
        for msg in vm.messages {
            for blk in msg.blocks where blk.kind == .thinking {
                blk.isThinkingExpanded = true
                blk.thinkingUserToggled = true
                n += 1
            }
        }
        AppLogger.shared.warn("[Fixture] 展开思考块 n=\(n)", category: category)
    }

    /// 首页模式下列表只保留夹具会话（确定性前提）。
    /// 由 `HomeView.sessions` 读取；不在首页模式时返回 nil，调用方走正常路径。
    static var homeOnlySessions: [ChatSession]? {
        guard homeMode else { return nil }
        let ids = [pinnedSessionID, textLongSessionID, thinkingToolsSessionID]
        let all = SessionManager.shared.sessions
        let picked = ids.compactMap { id in all.first { $0.id == id } }
        return picked.isEmpty ? nil : picked
    }

    /// 首页模式的截图入口：没有 collectionView，直接抓 key window。
    private static func captureWindow(reason: String) {
        guard !captureDone else { return }
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first,
              let window = scene.windows.first(where: { $0.isKeyWindow }) ?? scene.windows.first else {
            AppLogger.shared.warn("[Fixture] captureWindow 拿不到窗口", category: category)
            return
        }
        // 外观强制必须在这里也做一次：首页没有 collectionView，`noteSnapshotApplied`
        // 那条路径根本不会跑；2026-11-23 就是因此把首页基线截成了**深色**（差 99.7%）。
        if let mode = config?.appearance?.lowercased() {
            window.overrideUserInterfaceStyle = (mode == "dark") ? .dark : .light
        }
        guard UIApplication.shared.applicationState == .active else {
            AppLogger.shared.warn("[Fixture] captureWindow 时前台不活跃，重试", category: category)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { captureWindow(reason: reason) }
            return
        }
        let bounds = window.bounds
        let fmtImage = UIGraphicsImageRendererFormat()
        fmtImage.scale = window.screen.scale
        fmtImage.opaque = true
        fmtImage.preferredRange = .standard
        let image = UIGraphicsImageRenderer(size: bounds.size, format: fmtImage).image { _ in
            window.drawHierarchy(in: bounds, afterScreenUpdates: true)
        }
        guard !isBlank(image) else {
            AppLogger.shared.warn("[Fixture] captureWindow 黑帧，重试", category: category)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { captureWindow(reason: reason) }
            return
        }
        captureDone = true
        writeImage(image, name: (config?.shot ?? "home"), scale: fmtImage.scale,
                   offset: 0, contentH: 0)
    }

    /// 把整个 App 窗口画进 PNG（`drawHierarchy` 走渲染服务器快照，blur/material 也在内）。
    /// 状态栏属于系统独立窗口，不在其中 ⇒ 系统时钟不会污染像素基线（这是刻意的）。
    private static func capture(_ cv: UICollectionView) {
        guard !captureDone else { return }
        captureDone = true
        guard let window = cv.window else {
            AppLogger.shared.warn("[Fixture] 窗口已释放，无法截图", category: category)
            return
        }
        let bounds = window.bounds
        let fmtImage = UIGraphicsImageRendererFormat()
        fmtImage.scale = window.screen.scale
        fmtImage.opaque = true
        fmtImage.preferredRange = .standard
        let renderer = UIGraphicsImageRenderer(size: bounds.size, format: fmtImage)
        guard isForegroundActive(cv) else {
            captureDone = false
            AppLogger.shared.warn("[Fixture] 截图时已不在前台，改为等待后重试", category: category)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak cv] in
                guard let cv else { return }
                tick(cv: cv, tries: 0, lastHeight: -1, stableTicks: 0)
            }
            return
        }
        let image = renderer.image { _ in
            window.drawHierarchy(in: bounds, afterScreenUpdates: true)
        }
        guard !isBlank(image) else {
            captureDone = false
            if blackRetries < 3 {
                blackRetries += 1
                let delay = 2.0
                AppLogger.shared.warn("[Fixture] 截图疑似黑帧（非前台/未合成），第 \(blackRetries) 次重试", category: category)
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak cv] in
                    guard let cv else { return }
                    tick(cv: cv, tries: 0, lastHeight: -1, stableTicks: 0)
                }
            } else {
                AppLogger.shared.warn("[Fixture] 连续黑帧，放弃本次采集（不要把这当成基线）", category: category)
            }
            return
        }
        writeImage(image, name: config?.shot ?? "shot", scale: fmtImage.scale,
                   offset: cv.contentOffset.y, contentH: cv.contentSize.height)
    }

    /// 统一的落盘出口（chat 截图与首页截图共用）。
    private static func writeImage(_ image: UIImage, name rawName: String, scale: CGFloat,
                                   offset: CGFloat, contentH: CGFloat) {
        guard let png = image.pngData() else {
            AppLogger.shared.warn("[Fixture] PNG 编码失败", category: category)
            return
        }
        let dir = shotDir
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let name = rawName.replacingOccurrences(of: "/", with: "_")
        let url = dir.appendingPathComponent("\(name).png")
        do {
            try png.write(to: url, options: .atomic)
            let sha = SHA256.hash(data: png).map { String(format: "%02x", $0) }.joined()
            writeSidecar(name: name, bytes: png.count, sha256: sha,
                         offset: offset, contentH: contentH,
                         size: "\(Int(image.size.width))x\(Int(image.size.height))", scale: scale)
            AppLogger.shared.warn("[Fixture] SHOT ok name=\(name) bytes=\(png.count) sha256=\(sha.prefix(12)) "
                                  + "size=\(Int(image.size.width))x\(Int(image.size.height))@\(Int(scale))x "
                                  + "offset=\(fmt(offset)) contentH=\(fmt(contentH))",
                                  category: category)
        } catch {
            AppLogger.shared.warn("[Fixture] SHOT 写入失败 \(error.localizedDescription)", category: category)
        }
    }

    /// 每次采集覆盖写 `logs/fixture/latest.json`：宿主机凭 `writtenAtEpoch` 判断"这一张是本次运行产生的"，
    /// 不需要依赖文件 mtime（`devicectl` 的 mtime 只到分钟，且没有删除能力，文件名会堆积）。
    private static func writeSidecar(name: String, bytes: Int, sha256: String,
                                     offset: CGFloat, contentH: CGFloat, size: String, scale: CGFloat) {
        let meta: [String: Any] = [
            "name": name, "file": "\(name).png", "bytes": bytes, "sha256": sha256,
            "offset": Double(offset), "contentH": Double(contentH),
            "size": size, "scale": Double(scale),
            "writtenAt": ISO8601DateFormatter().string(from: Date()),
            "writtenAtEpoch": Date().timeIntervalSince1970,
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: meta, options: [.prettyPrinted]) else { return }
        try? data.write(to: shotDir.appendingPathComponent("latest.json"), options: .atomic)
    }

    // MARK: - 可用性守卫

    /// App 必须处于**前台活跃**：锁屏 / 切走 / 镜像断线时，窗口不参与合成，
    /// `drawHierarchy` 只能取到黑帧。夹具在非前台时**等待**，绝不产出"黑基线"。
    private static func isForegroundActive(_ cv: UICollectionView) -> Bool {
        guard UIApplication.shared.applicationState == .active else { return false }
        guard let window = cv.window else { return false }
        return window.windowScene?.activationState == .foregroundActive
            && !window.isHidden && window.alpha > 0.01
    }

    /// 粗判"整张图几乎全黑"（采样步长 40pt，> 92% 采样点近黑即视为黑帧）。
    private static func isBlank(_ image: UIImage) -> Bool {
        guard let cg = image.cgImage,
              cg.bitsPerPixel >= 24,
              let data = cg.dataProvider?.data,
              let ptr = CFDataGetBytePtr(data) else {
            return false   // 判不了就当不是黑帧，交给人工看
        }
        let bpp = cg.bitsPerPixel / 8
        let stride = cg.bytesPerRow
        var dark = 0, samples = 0
        var y = 0
        while y < cg.height {
            let row = ptr.advanced(by: y * stride)
            var x = 0
            while x < cg.width {
                let p = row.advanced(by: x * bpp)
                if p[0] < 10 && p[1] < 10 && p[2] < 10 { dark += 1 }
                samples += 1
                x += 40
            }
            y += 40
        }
        return samples > 0 && dark * 100 / samples > 92
    }
}
#endif