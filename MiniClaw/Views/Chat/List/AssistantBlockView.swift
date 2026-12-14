import SwiftUI
import Combine


// [B3 · 2026-11-24] 这里原有 `ChatInlineToolBadges` 回退开关（"关掉就回到每个工具一行"）。
// 用户已定（§11-2）：工具只留圆点簇 + 点开详情，胶囊代码删除 ⇒ 回退目标已经不存在，
// 开关留着就是"一个能切到真空档位的按钮"，连同开发选项里那一项一起删（记入暂定决策 D3）。

/// 取「本思考块之后、下一个思考块之前」的工具块。
/// 未使用 timelineOrder：历史数据里它可能全是默认值，按数组顺序（planTimeline 已排好）更稳。
func toolsAfterThinking(_ thinking: AssistantBlock, in message: RenderMessage) -> [AssistantBlock] {
    guard let idx = message.blocks.firstIndex(where: { $0.id == thinking.id }) else { return [] }
    var result: [AssistantBlock] = []
    for b in message.blocks[(idx + 1)...] {
        if case .thinking = b.kind { break }
        if b.toolStatus != nil { result.append(b) }
    }
    return result
}

/// 叠在思考指示器后面的工具圆点：最多 3 个，其余折成 +N；点任意一点打开工具详情卡片。
struct ToolBadgeCluster: View {
    enum Mode {
        /// 思考折叠时：工具平铺成一排，每个圆点代表一个工具。
        case flat
        /// 思考展开时：只留一个球，点开看本段全部工具。
        case single
    }

    let blocks: [AssistantBlock]
    let mode: Mode
    @Binding var detailBlock: AssistantBlock?

    /// 与思考胶囊同高（胶囊 = 13pt 字 + 上下各 10 内边距 ≈ 36）。
    private let diameter: CGFloat = 36
    /// 平铺时最多展示的个数；超出的部分折成一个**数字球**（不占用额外宽度）。
    private let flatLimit = 3

    private var shown: [AssistantBlock] {
        mode == .single ? Array(blocks.prefix(1)) : Array(blocks.prefix(flatLimit))
    }

    var body: some View {
        HStack(spacing: 6) {
            if mode == .single {
                singleBall
            } else {
                ForEach(shown) { b in
                    badge(b, opens: b)
                }
                if blocks.count > flatLimit {
                    overflowBall
                }
            }
        }
        .accessibilityLabel(Text("\(blocks.count) 个工具"))
    }

    /// 溢出球：与工具球同尺寸，用数字表示还有几个；点开定位到第 4 个工具起。
    private var overflowBall: some View {
        let remaining = blocks.count - flatLimit
        let target = blocks[flatLimit]
        return Circle()
            .fill(Color(uiColor: .secondarySystemBackground))
            .frame(width: diameter, height: diameter)
            .overlay(
                Text("+\(remaining)")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            )
            .overlay(Circle().strokeBorder(Color.secondary.opacity(0.35), lineWidth: 1))
            .contentShape(Circle())
            .onTapGesture { detailBlock = target }
    }

    /// 展开态的唯一球：图标取"多工具"语义，点开定位到第一个工具，可左右翻。
    private var singleBall: some View {
        Circle()
            .fill(Color(uiColor: .secondarySystemBackground))
            .frame(width: diameter, height: diameter)
            .overlay(
                Image(systemName: "square.stack.3d.up.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.secondary)
            )
            .overlay(Circle().strokeBorder(Color.secondary.opacity(0.35), lineWidth: 1))
            .overlay(alignment: .topTrailing) {
                if blocks.contains(where: Self.isLive) {
                    Circle().fill(Color.accentColor)
                        .frame(width: 8, height: 8)
                        .offset(x: 1, y: -1)
                }
            }
            .contentShape(Circle())
            .onTapGesture { detailBlock = blocks.first }
    }

    @ViewBuilder
    private func badge(_ b: AssistantBlock, opens: AssistantBlock) -> some View {
        let tint = color(for: b)
        let isLive = Self.isLive(b)
        Circle()
            .fill(Color(uiColor: .secondarySystemBackground))
            .frame(width: diameter, height: diameter)
            .overlay(
                Image(systemName: Self.icon(for: b.kind))
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(tint)
            )
            .overlay(Circle().strokeBorder(tint.opacity(0.45), lineWidth: 1))
            .overlay(alignment: .topTrailing) {
                if isLive {
                    Circle().fill(Color.accentColor)
                        .frame(width: 8, height: 8)
                        .offset(x: 1, y: -1)
                }
            }
            .contentShape(Circle())
            .onTapGesture { detailBlock = opens }
    }

    private static func isLive(_ b: AssistantBlock) -> Bool {
        switch b.toolStatus {
        case .running, .streaming: return true
        default: return false
        }
    }

    /// 工具圆点的图标（圆点簇与详情卡共用这一张表）。
    static func icon(for kind: AssistantBlockKind) -> String {
        switch kind {
        case .question: return "questionmark.circle"
        case .shellTool: return "terminal"
        case .fileReadTool: return "doc.text"
        case .fileWriteTool: return "doc.text.fill"
        case .fileEditTool: return "square.and.pencil"
        case .browserTool: return "globe"
        case .readImageTool: return "photo"
        case .subagentTool: return "person.2.fill"
        case .memoryTool: return "brain.head.profile"
        default: return "wrench.and.screwdriver"
        }
    }

    private func color(for b: AssistantBlock) -> Color {
        switch b.toolStatus {
        case .running, .streaming: return .accentColor
        case .failed: return .red
        case .cancelled: return .orange
        case .success: return .green
        default: return .secondary
        }
    }
}



/// 三点弹跳指示器（2026-09-08 性能修复）：自持动画状态。
/// 此前 `dotsOn` 挂在 AssistantBlockView（含 MarkdownView）上——repeatForever
/// 每帧修改会重算包含富文本的整个块视图 body；抽成独立小 View 后动画只失效自身。
struct BouncingDots: View {
    @State private var dotsOn = false

    var body: some View {
        HStack(spacing: 0) {
            ForEach(0..<3,id: \.self) { i in
                Text(".")
                    .font(.system(size: 13,weight: .medium))
                    .foregroundStyle(ChatColors.primaryText)
                    .offset(y: dotsOn ? -2 : 1)
                    .animation(
                        Animation.easeInOut(duration: 0.35)
                            .repeatForever(autoreverses: true)
                            .delay(Double(i)*0.12),
                        value: dotsOn
                    )
            }
        }
        .onAppear { dotsOn = true }
    }
}

// [B6 · 2026-11-24] 原有 `TypingIndicator`（"正在思考…"三点动画）。
// 证据：全库零构造点（`git grep TypingIndicator` 只命中定义与本注释）——
// 状态行早已由 footer 承担，这个视图从没被挂进任何 body。
// [B6 · 2026-11-24] 原有 `ChatInputAppendListener`（监听注入文本 → 聚焦输入框）。
// 证据：全库零 `.modifier(ChatInputAppendListener(`；同功能的监听已由 `ChatViewComponents`
// 内的 `ChatMenuListeners` 承载（直接订阅同名通知）。本类是同期重构留下的空壳。
extension Notification.Name {
    static let thinkingBlockToggled = Notification.Name("thinkingBlockToggled")
    /// chat's ChatView listens and forwards to `vm.appendToInputText`.
    static let chatInputAppendRequested = Notification.Name("chatInputAppendRequested")
    static let miniClawAttachmentSizeChanged = Notification.Name("miniClawAttachmentSizeChanged")
    /// tool_use. The active ChatView listens, maps the block to its
    /// re-runs the agent loop from there.
    static let rerunFromToolBlock = Notification.Name("rerunFromToolBlock")
}

/// its own ViewModifier (like ChatInputAppendListener) to keep ChatView's
/// body within the Swift type-checker budget.
///
// [B6 · 2026-11-24] 原有 `RerunFromToolBlockListener`（监听重跑 → 调 vm.retryFromToolBlock）。
// 证据：全库零 `.modifier(RerunFromToolBlockListener(`；实际监听在 `ChatViewComponents`。
/// Extracted out of ChatView.body because that body sits at the Swift
/// view's clear method. Extracted into its own modifier so ChatView's
/// 文件引用块(块级 SwiftUI):灰底圆角 + 图标 + 文件名,点击打开系统预览。
/// 块级渲染不受正文 lineSpacing 影响,无黑边(替代行内 FileAttachment 的展示路径)。
private struct FileBlockView: View {
    let url: String
    let fileName: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "doc.fill")
                .font(.system(size: 15))
                .foregroundStyle(.secondary)
            Text(fileName.isEmpty ? "file" : fileName)
                .font(.system(size: 13, weight: .medium))
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .padding(.horizontal, 12)
        .frame(height: 40)
        .background(Color(UIColor.secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .contentShape(RoundedRectangle(cornerRadius: 8))
        .onTapGesture {
            // [2026-09-12 修复·勿再整串编码] **禁止**对整串做
            // `addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)`：
            // 实测 `miniclaw://shared/今日科技新闻-20260912.md` →
            // `miniclaw%3A//shared/…`，**scheme 被毁**（scheme=nil）⇒ 统一解析器接不到 ⇒ 点击无反应。
            // 中文 `URL(string:)` 本来就能正确解析（scheme/host/path 均正确）；
            // 只有**空格**会让它返回 nil —— 此时仅把空格替换为 %20 再试。
            let constructed = URL(string: url)
                ?? URL(string: url.replacingOccurrences(of: " ", with: "%20"))
            AppLogger.shared.info("[FileOpen] tap raw=\"\(url)\" constructed=\(constructed?.absoluteString ?? "nil") scheme=\(constructed?.scheme ?? "nil") host=\(constructed?.host ?? "nil")", category: "FileOpen")
            if let constructed {
                NotificationCenter.default.post(name: .miniClawOpenURLRequested, object: constructed)
            }
        }
    }
}

/// 思考指示器固定高度：屏上实测胶囊高（44pt），与高度表的常量同源。
enum ThinkingRowMetrics {
    static let height: CGFloat = 36
}

struct AssistantBlockView: View {
    @State private var showThinkingCard = false
    @ObservedObject var block: AssistantBlock
    @ObservedObject var message: RenderMessage
    let isActiveMessage: Bool
    var commandStartTime: Date?
    var onStop: (() -> Void)?
    var onTapBlank: ((CGPoint) -> Void)?
    var onCopyScreenshot: (() -> Void)?
    /// Selection-menu read-aloud hooks, plumbed
    /// down to MarkdownView (nil for non-text or streaming contexts).
    var onReadAloud: (() -> Void)?
    var onSpeakText: ((String) -> Void)?
    var browserPool: MiniClawTabPool?
    var toolSnapshots: [ToolSnapshotItem] = []
    /// 快照桥（主会话 cell 传入）：透传给浮层，结果快照更新时浮层实时刷新。
    var snapshotBridge: CellStateBridge? = nil
    /// [2026-09-12 裁尾修复] 本块可用的**真实内容宽度**（= cell 宽 − 2×块内边距），由
    /// `BridgedAssistantBlock` 传入并透传给 `MarkdownView.sizeThatFits`。nil（非列表场景）时
    /// MarkdownView 退回自解析链。见 MarkdownView.contentWidth 的完整根因说明。
    var contentWidth: CGFloat? = nil
    @Binding var highlightedBlockId: UUID?
    @Binding var detailBlock: AssistantBlock?
    private var isHighlighted: Bool { highlightedBlockId == block.id }
    /// 本块是否仍在流式输出（与 ThinkingBlockView 的构造口径一致：`:731`）。
    /// 传给 MarkdownView 作为**显式终态信号**——终态回写富文本缓存不能再靠
    /// 「缓存是否已存在」反推（自依赖，缓存缺失时永远打不开）。
    private var isStreamingBlock: Bool {
        isActiveMessage && message.blocks.last?.id == block.id
    }

    var body: some View {
        if block.toolStatus != nil {
            // 工具已折叠成思考行后面的圆点；本行只保留零高度占位（高度侧也已归零）。
            EmptyView()
        } else {
            blockBody
        }
    }

    @ViewBuilder
    private var blockBody: some View {
        switch block.kind {
        case .text:
            if block.hasVisibleText {
                textBlockView
                    .padding(.vertical,2)
                    .background(
                        RoundedRectangle(cornerRadius: 8)
                            .fill(ChatColors.accent.opacity(isHighlighted ? 0.10 : 0))
                    )
            }
        case .thinking:
            // [2026-12-13] 思考块 = 固定高度指示器：内容只进卡片，不参与高度。
            // 高度是常量（ThinkingRowMetrics.height），流式只更新字数，不触发重排。
            let toolBlocks = toolsAfterThinking(block, in: message)
            HStack(spacing: 8) {
                Button { showThinkingCard = true } label: {
                    // [2026-12-14] 回到改造前的胶囊规格：13pt 半粗文字 + wand.and.stars 图标
                    // + 11pt 等宽字数 + 11pt 下箭头；高度 36 与工具圆点同径。
                    HStack(spacing: 6) {
                        Image(systemName: "wand.and.stars")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(ChatColors.primaryText)
                        Text("deep_thinking")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(ChatColors.primaryText)
                        if block.content.count > 0 {
                            let c = block.content.count
                            Text(c > 1000 ? "\(c / 1000)K" : "\(c)")
                                .font(.system(size: 11, weight: .medium, design: .monospaced))
                                .foregroundStyle(ChatColors.tertiaryText)
                        }
                        if isActiveMessage && message.blocks.last?.id == block.id {
                            ProgressView().controlSize(.mini).tint(.blue)
                        } else {
                            Image(systemName: "chevron.down")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(ChatColors.tertiaryText)
                        }
                    }
                    .lineLimit(1)
                    .padding(.horizontal, 12)
                    .frame(height: ThinkingRowMetrics.height)
                    .background(RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(Color.secondary.opacity(0.12)))
                }
                .buttonStyle(.plain)
                if !toolBlocks.isEmpty {
                    ToolBadgeCluster(blocks: toolBlocks, mode: .flat, detailBlock: $detailBlock)
                        .fixedSize(horizontal: true, vertical: false)
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: ThinkingRowMetrics.height)
            #if DEBUG
            .onAppear {
                AppLogger.shared.warn("[ThinkRow] h=\(ThinkingRowMetrics.height) chars=\(block.content.count) streaming=\(isActiveMessage && message.blocks.last?.id == block.id)", category: "ChatList.Thinking")
            }
            .onChange(of: block.content.count) { _ in
                AppLogger.shared.warn("[ThinkRow] h=\(ThinkingRowMetrics.height) chars=\(block.content.count) streaming=\(isActiveMessage && message.blocks.last?.id == block.id)", category: "ChatList.Thinking")
            }
            #endif
            .sheet(isPresented: $showThinkingCard) {
                ThinkingCardView(content: block.content)
            }
            #if DEBUG
            .onReceive(NotificationCenter.default.publisher(for: FixtureHarness.openThinkingCardNotification)) { _ in
                showThinkingCard = true
            }
            .onReceive(NotificationCenter.default.publisher(for: FixtureHarness.closeThinkingCardNotification)) { _ in
                showThinkingCard = false
            }
            #endif
        case .question, .shellTool, .fileReadTool, .fileWriteTool, .fileEditTool,
             .browserTool, .readImageTool, .subagentTool, .memoryTool:
            // [B3 · 2026-11-24] 工具块**不再有第二种画法**。
            //
            // 改造前这里挂着 9 个 `ToolCapsuleView`（每个工具一张胶囊卡），而 `body` 里
            // 「工具已折叠成圆点」的早退让它们**运行期不可达**（开发选项关掉圆点折叠才看得到）。
            // 两套画法各自维护图标/配色/停表时间，`icon(for:)` 甚至因此与胶囊耦合。
            // 用户已定（§11-2）：只留圆点簇 + 点开详情 ⇒ 胶囊整型删除，这里保留零高度占位。
            //
            // 为什么是 EmptyView 而不是"再画一个圆点"：本行的圆点由**它所属的思考行**
            // （`ToolBadgeCluster`）统一画，工具块自己再画一个就会出现两个球。
            // 无思考块的工具由 header 的簇负责（见 `BridgedAssistantHeader`）。
            EmptyView()
        case .info:
            // [治本 2026-09-17] **原处有一份"哪些行会被渲染"的私有实现**，而播种侧另有一份
            // "按原始行数外推"的猜测 —— 两者必然漂移（真机：播种 148 / 真值 20.3）。
            // 现统一读 `AssistantBlockKind` 上的唯一实现：视图怎么显示，播种就怎么算。
            let displayReasons = AssistantBlockKind.infoDisplayedLines(block.content)
            let switchedLine = AssistantBlockKind.infoSwitchedLine(block.content)
            VStack(alignment: .leading,spacing: 3) {
                ForEach(Array(displayReasons.enumerated()),id: \.offset) { _,line in
                    Text(line)
                        .font(.system(size: 10))
                        .foregroundStyle(ChatColors.primaryText.opacity(0.45))
                        .lineLimit(2)
                }
                if let switchedLine {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .font(.system(size: 10,weight: .semibold))
                            .foregroundStyle(.orange.opacity(0.8))
                        Text(switchedLine)
                            .font(.system(size: 11,weight: .medium))
                            .foregroundStyle(ChatColors.primaryText.opacity(0.75))
                            .lineLimit(2)
                    }
                }
            }
            .frame(maxWidth: .infinity,alignment: .leading)
            .padding(.horizontal,10)
            .padding(.vertical,7)
            .background(Color.orange.opacity(0.08))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.orange.opacity(0.14),lineWidth: 0.5))
            .contextMenu {
                Button {
                    UIPasteboard.general.string = block.content
                } label: {
                    Label(String(localized: "Copy Error"), systemImage: "doc.on.doc")
                }
            }
        case .file(let url):
            FileBlockView(url: url, fileName: block.content)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 2)
        }
    }

    @ViewBuilder
    private var textBlockView: some View {
        // [2026-09-13 清理定论] 曾评估一条「自绘 TextKit1 承载视图」的替代渲染路线
        //（2026-09-08 阶段 1/2 建立，同日 17:00 因「与 collection 自 sizing 的交互存在
        // 未解回归（滑动排版叠加）」止血下线）。方法级复核结论：该路线的高度算法
        //（裸 NSLayoutManager usedRect+8）与已被真机证伪的测量口径同款（矮 12.3pt →
        // 尾部半行被裁），且未接 MessageListLayout.deferSelfSizing —— 回归根因即在此。
        // 故**不采用该路线**，其实现已移除；唯一列入 backlog 的是它的「后台渲染
        // attributed」能力（本路径正文渲染在主线程，仅靠后台高度预热规避长会话阻塞）。
        // 保留的确定性修复：流式渲染节流、统一缓存 LRU 1024、
        // mtv 测量赋值绕 UITextView setter、MCP 预热/超时/负缓存、userBubbleMemo。
        markdownView
    }

    private var markdownView: some View {
        MarkdownView(
            markdown: block.renderText,
            cachedContent: block.cachedMarkdown,
            cachedAttributedString: block.cachedAttributedString,
            isStreaming: isStreamingBlock,
            messageId: message.id,
            blockId: block.id,
            onTapBlank: onTapBlank,
            onCopyScreenshot: onCopyScreenshot,
            onReadAloud: onReadAloud,
            onSpeakText: onSpeakText,
            // 终态渲染结果回写块缓存（2026-09-08）：cacheRenderedContent() 从未
            // 被接线 → cachedAttributedString 恒 nil → 同块在每个 cell 实例上反复
            // 全量渲染（真机 RenderTrace 实证）。复用首次渲染写回，后续 cell 实例/
            // 重进会话直接命中。
            // [2026-09-09 截短锁死修复] 回写从「判 nil 防覆盖」改为**覆盖式**：
            // 工具挂载会让块提前被判终态（isStreamingBlock 只认 blocks.last），
            // 此时回写的是**缺尾包的中间态**；内容随后增长，若仍判 nil 防覆盖，
            // 旧短版会被 prebuilt 采用点永久锁死（真机 IMG_4605 正文截短）。
            // 改为「缓存缺失或指纹≠当前内容」即覆盖，缓存永远追赶内容；
            // 内容稳定后指纹相等，自然收敛为不再覆盖。
            // [2026-09-09 指纹同源修复] 指纹取**渲染输入**的 renderedFingerprint，不取
            // 回调时刻的 block.content.count——后者在 body 求值之后可能已被 Bridge
            // 改写（流式 ~100ms/次），会让指纹指向新内容而 att 是旧内容的渲染结果，
            // prebuilt 长度校验恰好通过 → 正文被钉在旧版本（回复中工具挂载后正文
            // 截短，滑动/复用均不恢复，只有重进会话才恢复）。
            onRendered: { att, renderedFingerprint in
                // 空产物不入缓存：空 att 回写后会被 MarkdownView 的
                // prebuilt 路径反复采用 → attrText=0 死循环（配合使用点 length>0
                // 校验，双保险）。
                if att.length > 0,
                   block.cachedAttributedString == nil
                    || block.cachedAttrFingerprint != renderedFingerprint {
                    // [2026-09-09 诊断] 覆盖式回写发生 = 缓存曾落后于内容（工具挂载
                    // 时被当终态回写过缺尾包中间态）。低频，打 info 定位锁死源头。
                    if block.cachedAttributedString != nil {
                        AppLogger.shared.info("[Prebuilt] OVERWRITE block=\(block.id.uuidString.prefix(8)) cachedFp=\(block.cachedAttrFingerprint.map(String.init) ?? "nil")→\(renderedFingerprint) — 缓存追赶内容", category: "MarkdownSTF")
                    }
                    block.cachedAttributedString = att
                    block.cachedAttrFingerprint = renderedFingerprint
                }
            },
            // [2026-09-09 截短锁死修复] prebuilt 内容指纹：采用点据此校验缓存是否
            // 对应当前内容（nil=缓存尚未建立，同样放行走渲染路径）。
            prebuiltFingerprint: block.cachedAttrFingerprint,
            // [2026-09-12 裁尾修复] 透传真实内容宽度：让首次（理想尺寸）pass 也按内容宽排版，
            // 避免按边界宽测出偏矮高度被 fixedSize(vertical:) 钉死 → 尾部行被裁。
            contentWidth: contentWidth
        )
        .fixedSize(horizontal: false,vertical: true)
        .modifier(MiniClawOpenURLHandler())
    }
}

struct ShimmerOverlay: View {
    @Environment(\.colorScheme) private var colorScheme

    private var peakOpacity: CGFloat {
        colorScheme == .light ? 0.75 : 0.25
    }

    private func bell(_ x: CGFloat) -> CGFloat {
        exp(-4.5*x*x)
    }

    private var stableStops: [Gradient.Stop] {
        let stepCount = 12
        let bandRadiusVal: CGFloat = 0.40
        let center: CGFloat = 0.5
        var stops: [Gradient.Stop] = []
        stops.append(.init(color: .white.opacity(0),location: 0))
        for i in 0...stepCount {
            let frac = CGFloat(i)/CGFloat(stepCount)
            let pos = center-bandRadiusVal+frac*bandRadiusVal*2.0
            let dist = (pos-center)/bandRadiusVal
            let alpha = bell(dist)*peakOpacity
            stops.append(.init(color: .white.opacity(Double(alpha)),location: pos))
        }
        stops.append(.init(color: .white.opacity(0),location: 1))
        return stops
    }

    var body: some View {
        // [2026-11-21 审计 P11] 渐变 stops 只依赖 colorScheme，与时间无关：
        // 提到 TimelineView 外面算一次，避免每帧（30fps）重建 14 个 Gradient.Stop。
        let stops = stableStops
        GeometryReader { geo in
            let diag = geo.size.width+geo.size.height
            // 2026-09-05 修复：repeatForever 动画在 Collection cell 离屏时被系统
            // 暂停、回屏不恢复——手机上 pill 一旦离屏过，流光即永久消失（Mac 窗口
            // 大 pill 常驻可见，故 Mac 上一直正常）。改为 TimelineView 按墙钟时间
            // 计算光带位置：不依赖动画状态存活，任何时刻回屏自动继续。
            TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
                let period = 2.8
                let phase = context.date.timeIntervalSinceReferenceDate
                    .truncatingRemainder(dividingBy: period) / period
                Rectangle()
                    .fill(
                        LinearGradient(
                            stops: stops,
                            startPoint: UnitPoint(x: 0,y: 1),
                            endPoint: UnitPoint(x: 1,y: 0)
                        )
                    )
                    .frame(width: diag,height: geo.size.height)
                    .offset(x: (-1.0 + phase * 2.0) * geo.size.width)
            }
        }
        .clipped()
    }
}



/// 思考全文卡片：只读，不触碰列表布局。
struct ThinkingCardView: View {
    let content: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                Text(content)
                    .font(.callout)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
            }
            .navigationTitle("深度思考")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}
