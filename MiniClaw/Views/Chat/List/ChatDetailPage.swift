import SwiftUI
import UIKit
import WebKit

extension IndicatorBadge.Tone {
    /// 指示器与 live sheet 共用的唯一颜色口径。
    var uiColor: UIColor {
        switch self {
        case .success: return .systemGreen
        case .running: return ChatLayoutMetrics.accentColor
        case .interrupted: return .systemOrange
        case .neutral: return .secondaryLabel
        case .failure: return .systemRed
        }
    }
}

// MARK: - 页面模型 / 自动跟随滚动

private enum LiveSheetPage: Identifiable {
    case thinking(id: UUID, text: String)
    case tool(ToolDetail)
    /// [S203] 消息状态屏幕（已完成/暂停/失败等）→ 回复快照页。
    case replyStatus(messageID: UUID, status: RowStatus)

    var id: UUID {
        switch self {
        case .thinking(let id, _): return id
        case .tool(let detail): return detail.id
        case .replyStatus(let messageID, _): return messageID
        }
    }
}

/// live 内容只会往更长跑：version 变一次，如果用户没主动上滑就自动跟到尾部；
/// 用户一上滑（followTail=false）不再拉回，点右下角箭头才回到底部。
private struct LiveTailScroll<Content: View, Version: Equatable>: View {
    let version: Version
    @Binding var followTail: Bool
    let content: Content

    init(version: Version, followTail: Binding<Bool>, @ViewBuilder content: () -> Content) {
        self.version = version
        self._followTail = followTail
        self.content = content()
    }

    var body: some View {
        GeometryReader { outer in
            ScrollViewReader { proxy in
                ScrollView {
                    content
                    Color.clear.frame(height: 1)
                        .id("liveTail")
                        .background(GeometryReader { marker in
                            Color.clear.preference(key: LiveBottomYKey.self,
                                                   value: marker.frame(in: .named("liveTailSpace")).maxY)
                        })
                }
                .coordinateSpace(name: "liveTailSpace")
                .simultaneousGesture(DragGesture(minimumDistance: 8).onChanged { value in
                    // [S87] 只有纵向拖动才暂停跟底；横向拖动交给整卡换页。
                    guard abs(value.translation.height) > abs(value.translation.width) else { return }
                    followTail = false
                })
                .onChange(of: version) { _ in
                    guard followTail else { return }
                    proxy.scrollTo("liveTail", anchor: .bottom)
                }
                .onPreferenceChange(LiveBottomYKey.self) { bottomY in
                    // 用户滚回底部附近 → 恢复自动跟随；上滑后不再拉回。
                    if !followTail, bottomY > 0, bottomY <= outer.size.height + 12 {
                        followTail = true
                    }
                }
            }
        }
    }
}

private struct LiveBottomYKey: PreferenceKey {
    static let defaultValue: CGFloat = .greatestFiniteMagnitude
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

/// 工具/思考 live sheet 与 ask_user 授权弹窗共用的**唯一**卡片外观。
/// [S128] 唐唐要求 ask 的弹框复用其他工具指示器的样式：不另立一套白底材质，
/// 统一 systemGray5 + 20 圆角 + separator 描边 + 黑 0.3 阴影。
private struct ToolIndicatorCardChrome: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(Color(uiColor: .systemGray5))
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(Color(uiColor: .separator).opacity(0.8), lineWidth: 1))
            .shadow(color: .black.opacity(0.3), radius: 10)
    }
}

private extension View {
    func toolIndicatorCardChrome() -> some View {
        modifier(ToolIndicatorCardChrome())
    }
}

/// 工具/思考 live sheet 与 ask_user 共用的头部：30×30 图标 + 标题(17 semibold)
/// + 可选副标题(12 secondary) + 右上进度;i/N。只传入内容，不另画样式。
private struct ToolIndicatorSheetHeader: View {
    let symbol: String
    let title: String
    let subtitle: String?
    let tone: IndicatorBadge.Tone
    let index: Int
    let total: Int

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(Color(uiColor: tone.uiColor))
                .frame(width: 30, height: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 17, weight: .semibold))
                    .lineLimit(1)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 6)
            if total > 1 {
                Text("\(index + 1)/\(total)")
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 10)
    }
}

/// [S203] 结果框的唯一实现：工具结果、思考结果、错误详情与回复快照共用同一卡片格式。
private struct ToolResultCard: View {
    let title: String
    let symbol: String
    let content: String
    let mono: Bool
    let fontSize: CGFloat

    init(title: String, symbol: String, content: String, mono: Bool = false, fontSize: CGFloat = 14) {
        self.title = title
        self.symbol = symbol
        self.content = content
        self.mono = mono
        self.fontSize = fontSize
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 12))
                    .foregroundStyle(.secondary)
                Text(title)
                    .font(.system(size: 13, weight: .medium))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(Color(uiColor: .tertiarySystemFill))
            Divider()
            Text(content)
                .font(mono ? .system(size: fontSize, design: .monospaced) : .system(size: fontSize))
                .foregroundStyle(Color(uiColor: .label))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
        }
        .background(Color(uiColor: .secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .stroke(Color(uiColor: .separator).opacity(0.5), lineWidth: 0.5))
    }
}

// MARK: - Live Sheet 根视图

struct ChatLiveSheetView: View {
    @ObservedObject var model: ChatLiveSheetModel
    @Environment(\.dismiss) private var dismiss
    @State private var page = 0
    @State private var dragOffset: CGFloat = 0
    @State private var isDragging = false
    @State private var followTail = true
    @State private var appeared = false

    init(model: ChatLiveSheetModel) {
        self.model = model
        // [S159] 点非第一张工具卡时，page 必须从初始化就是 anchor；否则首帧先显示第0张，
        // onAppear 才 spring 过去，看起来像截图/内容慢了约0.2秒。
        _page = State(initialValue: model.initialPageIndex)
    }

    private var pages: [LiveSheetPage] {
        switch model.content {
        case .thinking(let id, let text):
            return [.thinking(id: id, text: text)]
        case .tools(let details):
            return details.map { .tool($0) }
        case .replyStatus(let messageID, let status):
            return [.replyStatus(messageID: messageID, status: status)]
        }
    }

    var body: some View {
        GeometryReader { geo in
            let list = pages
            let cardWidth = max(0, geo.size.width - 36)
            let cardHeight = max(260, geo.size.height * 0.6)
            // [S89] 相邻卡之间要有 24pt 间隙；步长必须 > 卡宽，否则静止时旁边那张
            // 会刚好贴在当前卡边上（只露出一条 18pt 的边）。用 step=卡宽+24 后，
            // 静止时邻卡起点在屏幕外（18+390>402），拖动时才从屏幕外进入。
            let cardStep = cardWidth + 24
            ZStack {
                Color.black.opacity(ChatGlass.scrimOpacity).ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture { dismiss() }
                VStack(spacing: 12) {
                    cardPager(list: list, width: cardWidth, step: cardStep)
                        .frame(width: cardWidth, height: cardHeight)
                    // [S87] 卡片下面：左右按钮 + 页码指示器（Minis 的底部导航口径）。
                    if list.count > 1 {
                        pageNavigator(count: list.count)
                            .frame(width: cardWidth)
                    }
                }
                .scaleEffect(appeared ? 1 : 0.95)
                .opacity(appeared ? 1 : 0)
                // [S88] 拖动时实时偏移（跟手），松手才按 predictedEnd 吸附到上一张/下一张。
                .simultaneousGesture(horizontalSwipe(count: list.count, width: cardWidth, step: cardStep))
            }
            .onChange(of: list.count) { count in
                if page >= count { page = max(0, count - 1) }
                dragOffset = 0
            }
            .onAppear {
                withAnimation(.spring(response: 0.28, dampingFraction: 0.9)) { appeared = true }
            }
        }
        .ignoresSafeArea()
    }

    /// [S88] 跟手整卡翻页：当前卡 + 相邻卡按 `dragOffset` 实时错位，
    /// 所有 page 不包 TabView，手指拖到哪卡就停在哪；松手由 `goToPage` 用 spring 吸附。
    @ViewBuilder
    private func cardPager(list: [LiveSheetPage], width: CGFloat, step: CGFloat) -> some View {
        let indices = [page - 1, page, page + 1].filter { list.indices.contains($0) }
        ZStack {
            ForEach(indices, id: \.self) { idx in
                pageView(list[idx], index: idx, total: list.count)
                    .toolIndicatorCardChrome()
                    .frame(width: width)
                    .offset(x: CGFloat(idx - page) * step + dragOffset)
            }
        }
    }

    private func pageNavigator(count: Int) -> some View {
        HStack(spacing: 18) {
            Button {
                goToPage(page - 1, count: count)
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 14, weight: .semibold))
                    .frame(width: 34, height: 34)
            }
            .disabled(page <= 0)
            .foregroundStyle(page > 0 ? Color.white.opacity(0.9) : Color.white.opacity(0.25))

            Spacer(minLength: 0)
            Text("\(min(page + 1, count)) / \(count)")
                .font(.system(size: 13, weight: .medium, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(Color.white.opacity(0.85))
            Spacer(minLength: 0)

            Button {
                goToPage(page + 1, count: count)
            } label: {
                Image(systemName: "chevron.right")
                    .font(.system(size: 14, weight: .semibold))
                    .frame(width: 34, height: 34)
            }
            .disabled(page >= count - 1)
            .foregroundStyle(page < count - 1 ? Color.white.opacity(0.9) : Color.white.opacity(0.25))
        }
        .buttonStyle(.plain)
    }

    /// [S88] 跟手横向翻页：明显横向才接，纵向拖动留给 LiveTailScroll。
    /// onChanged 更新 dragOffset 让整卡跟着手指；onEnded 用 predictedEndTranslation
    /// 判断是甩去下一张还是弹回，然后 spring 吸附。
    private func horizontalSwipe(count: Int, width: CGFloat, step: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 20)
            .onChanged { value in
                guard count > 1, width > 0 else { return }
                let dx = value.translation.width
                let dy = value.translation.height
                if !isDragging {
                    guard abs(dx) > abs(dy) * 1.2, abs(dx) > 8 else { return }
                    isDragging = true
                }
                var offset = dx
                // 第一张继续往右 / 最后一张继续往左：阻尼，像系统 pager 一样回弹。
                if (page == 0 && offset > 0) || (page == count - 1 && offset < 0) {
                    offset *= 0.3
                }
                dragOffset = max(-step, min(step, offset))
            }
            .onEnded { value in
                guard isDragging else { return }
                isDragging = false
                let predicted = value.predictedEndTranslation.width
                let threshold = width * 0.28
                var target = page
                if predicted < -threshold || value.translation.width < -threshold {
                    target = page + 1
                } else if predicted > threshold || value.translation.width > threshold {
                    target = page - 1
                }
                target = min(max(target, 0), count - 1)
                if target == page {
                    withAnimation(.spring(response: 0.32, dampingFraction: 0.84)) {
                        dragOffset = 0
                    }
                } else {
                    goToPage(target, count: count)
                }
            }
    }

    private func goToPage(_ target: Int, count: Int) {
        let next = min(max(target, 0), count - 1)
        guard next != page, count > 0 else { return }
        followTail = true   // 换到新卡后从跟随底部开始
        withAnimation(.spring(response: 0.34, dampingFraction: 0.84)) {
            dragOffset = 0
            page = next
        }
    }

    @ViewBuilder
    private func pageView(_ item: LiveSheetPage, index: Int, total: Int) -> some View {
        VStack(spacing: 0) {
            switch item {
            case .thinking(let id, let text):
                ToolIndicatorSheetHeader(symbol: "wand.and.stars",
                                         title: String(localized: "deep_thinking"),
                                         subtitle: model.thinkingDescriptor.isEmpty ? nil : model.thinkingDescriptor,
                                         tone: .success, index: index, total: total)
                Divider()
                LiveTailScroll(version: text, followTail: $followTail) {
                    VStack(alignment: .leading, spacing: 12) {
                        thinkingStatusRow(id: id, textCount: text.count)
                        thinkingResultCard(text)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                }
            case .tool(let detail):
                ToolLivePageView(detail: detail, model: model, index: index,
                                 total: total, followTail: $followTail)
                    .id(detail.id)   // [S145] screenshot state per tool call, not per page slot
            case .replyStatus(_, let status):
                ReplyStatusLivePageView(status: status, index: index, total: total)
            }
        }
    }

    /// [S78] 思考状态行——与工具状态行同一套版式：圆点 + 状态 + 右侧耗时。
    /// 「思考中」判据 = 该段还在 runtime 流式思考里、所属 message 仍在 streaming，
    /// 且最后一次思考 token 距今 < 2s；否则已完成。
    private func thinkingStatusRow(id: UUID, textCount: Int) -> some View {
        let timing = model.thinkingTiming(for: id)
        return TimelineView(.periodic(from: .now, by: 1)) { context in
            let active = thinkingIsActive(timing, now: context.date)
            HStack(spacing: 7) {
                if active {
                    ProgressView()
                        .controlSize(.mini)
                        .frame(width: 14, height: 14)
                } else {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(Color.green)
                        .frame(width: 14, height: 14)
                }
                Text((active ? String(localized: "thinking") : String(localized: "completed"))
                     + " · " + String(format: String(localized: "char_count_format"), textCount))
                    .font(.system(size: 12, weight: .medium))
                Spacer()
                if let elapsed = thinkingElapsed(timing, active: active, now: context.date) {
                    HStack(spacing: 4) {
                        Text(String(localized: "tool_detail_duration"))
                        Text(thinkingDurationText(elapsed)).monospacedDigit()
                    }
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func thinkingIsActive(_ timing: ThinkingTiming, now: Date) -> Bool {
        guard timing.messageIsStreaming else { return false }
        guard let ended = timing.endedAt else { return true }
        return now.timeIntervalSince(ended) < 2
    }

    private func thinkingElapsed(_ timing: ThinkingTiming, active: Bool, now: Date) -> TimeInterval? {
        guard let start = timing.startedAt else { return nil }
        if active { return max(0, now.timeIntervalSince(start)) }
        if let ended = timing.endedAt { return max(0, ended.timeIntervalSince(start)) }
        return nil
    }

    private func thinkingDurationText(_ seconds: TimeInterval) -> String {
        if seconds < 60 { return String(format: "%.1fs", seconds) }
        let m = Int(seconds) / 60
        let s = Int(seconds) % 60
        return "\(m)m\(s)s"
    }

    /// 思考内容与工具结果共用同一个「结果框」样式。
    private func thinkingResultCard(_ text: String) -> some View {
        ToolResultCard(title: String(localized: "tool_detail_result"),
                       symbol: "wand.and.stars", content: text,
                       mono: false, fontSize: 15)
    }

}

// MARK: - [S203] 消息状态快照（回复详情）

private struct ReplyStatusLivePageView: View {
    let status: RowStatus
    let index: Int
    let total: Int

    private static let finishedDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale.current
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }()

    private var stateTitle: String {
        switch status.state {
        case .responding: return String(localized: "replying")
        case .paused: return String(localized: "paused")
        case .completed: return String(localized: "completed")
        case .stopped: return String(localized: "stopped")
        case .interrupted: return String(localized: "interrupted")
        case .error: return String(localized: "failed")
        }
    }

    private var stateSymbol: String {
        switch status.state {
        case .responding: return "arrow.triangle.2.circlepath"
        case .paused: return "pause.circle.fill"
        case .completed: return "checkmark.circle.fill"
        case .stopped: return "stop.circle.fill"
        case .interrupted, .error: return "exclamationmark.triangle.fill"
        }
    }

    private var stateTone: IndicatorBadge.Tone {
        switch status.state {
        case .responding: return .running
        case .paused, .stopped: return .interrupted
        case .completed: return .success
        case .interrupted, .error: return .failure
        }
    }

    private func tokenText(_ value: Int?) -> String {
        guard let value else { return "—" }
        return NumberFormatter.localizedString(from: NSNumber(value: max(0, value)), number: .decimal)
    }

    private var snapshotText: String {
        let usage = status.tokenUsage
        let model = status.modelName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let modelValue = (model?.isEmpty == false ? model! : "—")
        let timeValue = status.finishedAt.map { Self.finishedDateFormatter.string(from: $0) } ?? "—"
        let hitRate = usage?.cacheHitRate.map { String(format: "%.1f%%", $0 * 100) } ?? "—"
        return [
            "\(String(localized: "reply_model_used")): \(modelValue)",
            "\(String(localized: "reply_finished_at")): \(timeValue)",
            "\(String(localized: "reply_token_total")): \(tokenText(usage?.total))",
            "\(String(localized: "cache_hit_rate")): \(hitRate)",
            "\(String(localized: "cache_reads")): \(tokenText(usage?.cachedRead))",
            "\(String(localized: "reply_uncached_input")): \(tokenText(usage?.uncachedInput))",
            "\(String(localized: "output")): \(tokenText(usage?.output))",
        ].joined(separator: "\n")
    }

    var body: some View {
        VStack(spacing: 0) {
            ToolIndicatorSheetHeader(symbol: stateSymbol,
                                     title: stateTitle,
                                     subtitle: String(localized: "reply_snapshot_title"),
                                     tone: stateTone, index: index, total: total)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if case .error(let message, _) = status.state {
                        ToolResultCard(title: String(localized: "reply_error_detail"),
                                       symbol: "exclamationmark.triangle",
                                       content: message.isEmpty ? "—" : message, mono: false)
                    }
                    ToolResultCard(title: String(localized: "reply_snapshot_title"),
                                   symbol: "list.bullet.clipboard",
                                   content: snapshotText, mono: false)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
        }
    }
}

// MARK: - 工具 live 页面（按工具类型）

private struct ToolLivePageView: View {
    let detail: ToolDetail
    @ObservedObject var model: ChatLiveSheetModel
    let index: Int
    let total: Int
    @Binding var followTail: Bool

    @State private var browserSnapshot: UIImage?
    @State private var browserURL: String?
    /// [S145] browser 完成后已缓存/刚抓到的快照；打开 sheet 首帧即用，不再等 0.3s 抓图。
    private var visibleBrowserSnapshot: UIImage? {
        browserSnapshot ?? BrowserVisualSnapshotCache.shared.image(for: detail.callID)
    }

    private var kind: AssistantBlockKind {
        MiniClawChatAdapter.toolKind(detail.name, arguments: detail.arguments)
    }

    private var status: ToolBlockStatus? { model.liveStatus(for: detail) }

    private var isLive: Bool {
        switch status {
        case .streaming, .running: return true
        default: return false
        }
    }

    private var statusText: String {
        switch status {
        case .streaming: return String(localized: "generating_ellipsis")
        case .running: return String(localized: "running")
        case .success: return String(localized: "completed")
        case .failed: return String(localized: "failed")
        case .cancelled: return String(localized: "interrupted")
        case nil:
            if detail.wasInterrupted { return String(localized: "interrupted") }
            if detail.success { return String(localized: "completed") }
            // [S83] 完成后 success=false = 失败，不是一直回复中；只有 message 仍在流式时才叫回复中。
            return detail.isRunning ? String(localized: "replying") : String(localized: "failed")
        }
    }

    private var statusTone: IndicatorBadge.Tone {
        switch status {
        case .streaming, .running: return .running
        case .success: return .success
        case .failed: return .interrupted
        case .cancelled: return .interrupted
        case nil: return IndicatorPresentation.tone(of: detail)
        }
    }

    private func durationText(now: Date) -> String? {
        let seconds: TimeInterval
        if let d = detail.duration, d > 0 { seconds = d }
        else if isLive { seconds = max(0, now.timeIntervalSince(detail.startedAt)) }
        else { return nil }
        if seconds < 60 { return String(format: "%.1fs", seconds) }
        let m = Int(seconds) / 60
        let s = Int(seconds) % 60
        return "\(m)m\(s)s"
    }

    private var outputText: String {
        detail.resultText.isEmpty ? String(localized: "no_output") : detail.resultText
    }

    var body: some View {
        VStack(spacing: 0) {
            ToolIndicatorSheetHeader(symbol: IndicatorPresentation.symbol(for: detail.name),
                                     title: detail.name,
                                     subtitle: detail.activity?.isEmpty == false ? detail.activity : nil,
                                     tone: statusTone, index: index, total: total)
            Divider()
            LiveTailScroll(version: detail, followTail: $followTail) {
                VStack(alignment: .leading, spacing: 12) {
                    statusRow
                    if !(displayAction.isEmpty && (displayParam ?? "").isEmpty) {
                        pillsRow
                    }
                    payload
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
        }
        .task(id: detail.id) { await watchBrowserSnapshots() }
        .onReceive(NotificationCenter.default.publisher(for: .browserVisualActionDidFinish)) { note in
            guard (note.userInfo?["sessionID"] as? UUID) == model.sessionID,
                  let notifiedCallID = note.userInfo?["callID"] as? String,
                  notifiedCallID == detail.callID else { return }
            // [S159] 只让这张工具卡自己的通知刷新它；[S82] 的 DOM settle 已经先做过，
            // 不再额外等0.35s。拿通知里的 tabID，不抓 activeManager（避免全卡同一张）。
            let tabID = note.userInfo?["tabID"] as? Int
            Task { @MainActor in
                // 通知现在在 BrowserEngineAdapter 写完缓存之后才发：直接取这一 call 的图，
                // 不再为同一动作二次 takeSnapshot（之前会落后约0.2s）。
                if let cached = BrowserVisualSnapshotCache.shared.image(for: detail.callID) {
                    browserSnapshot = cached
                    if let cachedURL = BrowserVisualSnapshotCache.shared.url(for: detail.callID) {
                        browserURL = cachedURL
                    }
                    return
                }
                await captureBrowserSnapshot(tabID: tabID)
            }
        }
    }

    /// [S75] browser 进行中：和旧 ToolLiveSheet 一样每 3s 从当前会话的浏览器池抓一次快照。
    @MainActor
    private func watchBrowserSnapshots() async {
        guard case .browserTool = kind else { return }
        // [S145] BrowserEngineAdapter.run 完成时已按 callID 预抓过截图；打开 sheet
        // 第一帧就同步读它，不再先渲染结果、0.3s 后抓图插入造成位移。
        if let cached = BrowserVisualSnapshotCache.shared.image(for: detail.callID) {
            browserSnapshot = cached
            if let cachedURL = BrowserVisualSnapshotCache.shared.url(for: detail.callID) {
                browserURL = cachedURL
            }
        }
        while !Task.isCancelled {
            if !isLive, browserSnapshot != nil { break }
            await captureBrowserSnapshot()
            if !isLive { break }
            try? await Task.sleep(nanoseconds: 3_000_000_000)
        }
    }

    @MainActor
    private func captureBrowserSnapshot(tabID: Int? = nil) async {
        guard case .browserTool = kind, !isLive || status != nil else { return }
        let pool = BrowserEngineAdapter.shared.pool(for: model.sessionID)
        let requestedTabID = tabID ?? snapshotTabID
        let tab = requestedTabID.flatMap { id in pool.tabs.first(where: { $0.id == id }) }
        guard let manager = tab?.manager ?? (requestedTabID == nil ? pool.activeManager : nil) else { return }
        let resolvedTabID = tab?.id ?? pool.tabs.first(where: { $0.manager === manager })?.id
        browserURL = manager.webView.url?.absoluteString
        if let image = try? await manager.webView.takeSnapshot(configuration: WKSnapshotConfiguration()) {
            browserSnapshot = image
            BrowserVisualSnapshotCache.shared.store(image: image, url: browserURL,
                                                     callID: detail.callID, tabID: resolvedTabID)
        }
    }

    /// [S159] 抓这张工具卡自己操作的标签：优先持久缓存的 tabID / 模型参数 tab_id /
    /// 工具结果末尾的 `tab_id: N`（pool 的 stamp）。都没有才按「未指定 tab」用 activeManager。
    private var snapshotTabID: Int? {
        if let cached = BrowserVisualSnapshotCache.shared.tabID(for: detail.callID) { return cached }
        if let tabID = BrowserActionHelpers.resolveTabId(argumentDict) { return tabID }
        if let params = argumentDict["params"] as? [String: Any],
           let tabID = BrowserActionHelpers.resolveTabId(params) { return tabID }
        if let range = detail.resultText.range(of: #"tab_id:\s*\d+"#,
                                                options: [.regularExpression, .backwards]) {
            return Int(detail.resultText[range].filter(\.isNumber))
        }
        return nil
    }


    private var statusRow: some View {
        HStack(spacing: 7) {
            Circle()
                .fill(Color(uiColor: statusTone.uiColor))
                .frame(width: 7, height: 7)
            Text(statusText)
                .font(.system(size: 12, weight: .medium))
            Spacer()
            TimelineView(.periodic(from: .now, by: 1)) { context in
                if let text = durationText(now: context.date) {
                    HStack(spacing: 4) {
                        Text(String(localized: "tool_detail_duration"))
                        Text(text).monospacedDigit()
                    }
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: [S76] 布局：动作 / 参数 两粒胶囊（照 Minis 的 navigate + url）

    private var displayAction: String {
        switch kind {
        case .browserTool(let action): return action
        case .shellTool: return "shell"
        case .fileReadTool: return "read"
        case .fileWriteTool: return "write"
        case .fileEditTool: return "edit"
        case .readImageTool: return "image"
        case .memoryTool(let action):
            if !action.isEmpty { return action }
            return partialString("mode") ?? detail.name
        case .subagentTool: return "subagent"
        default: return detail.name
        }
    }

    private var displayParam: String? {
        switch kind {
        case .browserTool:
            if let browserURL, !browserURL.isEmpty { return browserURL }
            if let cached = BrowserVisualSnapshotCache.shared.url(for: detail.callID),
               !cached.isEmpty { return cached }
            if let arg = browserArgumentURL { return arg }
            return nil
        case .shellTool(let command): return command.isEmpty ? nil : command
        case .fileReadTool(let path), .fileWriteTool(let path), .fileEditTool(let path):
            if !path.isEmpty { return path }
            return partialString("path", "file_path", "file", "filename")
        case .readImageTool(let path): return path.isEmpty ? nil : path
        case .memoryTool:
            return partialString("target")
        case .subagentTool(let action):
            return action.isEmpty ? nil : action
        default:
            if let activity = detail.activity, !activity.isEmpty { return activity }
            return stringArgument("path", "command", "url", "query")
        }
    }

    private var browserArgumentURL: String? {
        if let top = stringArgument("url", "link", "href") { return top }
        guard let params = argumentDict["params"] else { return nil }
        if let dict = params as? [String: Any], let url = dict["url"] as? String, !url.isEmpty {
            return url
        }
        if let raw = params as? String, let data = raw.data(using: .utf8),
           let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let url = dict["url"] as? String, !url.isEmpty {
            return url
        }
        return nil
    }

    private var pillsRow: some View {
        HStack(spacing: 8) {
            if !displayAction.isEmpty {
                Text(displayAction)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color.blue)
                    .clipShape(Capsule())
                    .lineLimit(1)
            }
            if let param = displayParam, !param.isEmpty {
                Text(param)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(Color(uiColor: .label))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color(uiColor: .tertiarySystemFill))
                    .clipShape(Capsule())
            }
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder
    private var payload: some View {
        switch kind {
        case .shellTool(let command):
            TerminalPanelView(command: command, output: sanitized(outputText))
        case .fileEditTool(let path):
            // [S84] Minis 同款：参数还在流式生成时 JSON 还不完整，用 ToolStreamingParser
            // 取已到的 old_string/new_string，红减/绿加逐字长出来，不必等完整 JSON。
            let displayPath = path.isEmpty ? (partialString("path", "file_path", "file", "filename") ?? "") : path
            let old = partialString("old_string", "oldString", "old_str")
            let new = partialString("new_string", "newString", "new_str")
            if old != nil || new != nil {
                FileDiffView(path: displayPath, old: old ?? "", new: new ?? "")
                if !detail.resultText.isEmpty {
                    resultCard(sanitized(detail.resultText), mono: true)
                }
            } else if let pairs = editStrings {
                FileDiffView(path: displayPath, old: pairs.old, new: pairs.new)
                if !detail.resultText.isEmpty {
                    resultCard(sanitized(detail.resultText), mono: true)
                }
            } else {
                section(String(localized: "tool_detail_result"), sanitized(outputText), mono: true)
            }
        case .fileWriteTool(let path):
            // [S84] 流式中 content 用部分 JSON 提取（不再等参数完整才显示）。
            let displayPath = path.isEmpty ? (partialString("path", "file_path", "file", "filename") ?? "") : path
            let content = partialString("content", "new_string", "text") ?? stringArgument("content", "new_string", "text")
            if let content, !content.isEmpty {
                FileEditorView(path: displayPath, text: content)
            } else {
                section(String(localized: "tool_detail_result"), sanitized(outputText), mono: true)
            }
        case .fileReadTool(let path):
            let displayPath = path.isEmpty ? (partialString("path", "file_path", "file", "filename") ?? path) : path
            FileEditorView(path: displayPath, text: sanitized(outputText))
        case .browserTool(let action):
            browserPayload(action: action)
        case .readImageTool(let path):
            imagePayload(path: path)
        case .memoryTool:
            memoryPayload()
        case .question:
            // [S120] ask_user 在 live sheet 里只展示「问题 → 回答」摘要，不摊原始 JSON。
            AskUserSummaryView(detail: detail)
        case .subagentTool:
            // [S129] 唐唐：子代理工具指示器展开的卡片未按标准工具卡格式。旧版这里用
            // 自造的两个 section（标题 "Subagent" + 裸结果框），和别的工具 live sheet
            // 的「结果卡」（整宽标题栏+分隔线+可选文本+图标）不一致。改回同一 resultCard。
            resultCard(sanitized(outputText), mono: false, symbol: "person.2.fill")
        default:
            section(String(localized: "tool_detail_result"), outputText, mono: false)
        }
    }

    /// [S83] memory 专用视觉：edit = 旧串红减/新串绿加（和 file diff 同一套）；
    /// append = 新内容整段绿色加行；replace = 只显示新文件文本。
    @ViewBuilder
    private func memoryPayload() -> some View {
        // [S84] 流式参数期用 partial 解析：content / old_string / new_string / mode / target
        // 都能在 JSON 完整之前显示；append 绿色加行、edit 红减绿加，逐字长出来。
        let mode = partialString("mode") ?? ""
        let target = partialString("target") ?? "memory"
        let pathLabel = target.isEmpty ? "memory" : "memory/\(target)"
        let old = partialString("old_string", "oldString", "old_str")
        let new = partialString("new_string", "newString", "new_str")
        let content = partialString("content")
        if old != nil || new != nil {
            FileDiffView(path: pathLabel, old: old ?? "", new: new ?? "")
        } else if let content, !content.isEmpty {
            if mode == "replace" {
                FileEditorView(path: pathLabel, text: content)
            } else {
                FileDiffView(path: pathLabel, old: "", new: content)
            }
        }
        if !detail.resultText.isEmpty {
            resultCard(sanitized(detail.resultText), mono: false, symbol: "brain.head.profile")
        }
    }

    /// [S84] 从可能未闭合的 arguments 中提取某个字符串字段的已到达部分（完整 JSON 也可用）。
    private func partialString(_ keys: String...) -> String? {
        for key in keys {
            if let value = ToolStreamingParser.partialStringValue(key, from: detail.arguments) {
                return value
            }
        }
        return nil
    }

    @ViewBuilder
    private func browserPayload(action: String) -> some View {
        if let snapshot = visibleBrowserSnapshot {
            LiveImageFrame(image: snapshot)
        } else if let url = browserResultURL {
            LiveImagePreview(url: url)
        } else if isLive {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(String(localized: "generating_ellipsis"))
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 110)
        }
        if !detail.resultText.isEmpty {
            resultCard(sanitized(outputText), mono: true, symbol: "globe")
        }
    }

    private var browserResultURL: URL? {
        let text = detail.resultText
        guard let range = text.range(of: #"miniclaw://browser/[^\s)\]\u{3001}]+"#, options: .regularExpression) else { return nil }
        return ChatImageLoader.url(for: String(text[range]), sessionID: model.sessionID)
    }

    @ViewBuilder
    private func imagePayload(path: String) -> some View {
        section(String(localized: "image"), path.isEmpty ? "—" : path, mono: true)
        if let url = ChatImageLoader.url(for: path, sessionID: model.sessionID) {
            LiveImagePreview(url: url)
        }
        if !detail.resultText.isEmpty {
            resultCard(sanitized(outputText), mono: false)
        }
    }

    private var argumentDict: [String: Any] {
        guard let data = detail.arguments.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        return obj
    }

    private func stringArgument(_ keys: String...) -> String? {
        for key in keys {
            if let value = argumentDict[key] as? String, !value.isEmpty { return value }
        }
        return nil
    }

    private var editStrings: (old: String, new: String)? {
        guard let old = stringArgument("old_string", "oldString", "old_str"),
              let new = stringArgument("new_string", "newString", "new_str") else { return nil }
        return (old, new)
    }

    /// 终端输出里可能有 ANSI 颜色控制序列；显示前剥掉，避免把 ESC 原样画出来。
    private func sanitized(_ text: String) -> String {
        text.replacingOccurrences(of: #"\u{001B}\[[0-9;?]*[ -/]*[@-~]"#,
                                  with: "", options: .regularExpression)
    }

    /// Minis 同款「结果」块：整宽标题栏（图标+结果）+ 分隔线 + 等宽文本。
    private func resultCard(_ body: String, mono: Bool = true, symbol: String = "doc.text") -> some View {
        ToolResultCard(title: String(localized: "tool_detail_result"),
                       symbol: symbol, content: body, mono: mono)
    }

    private func section(_ title: String, _ body: String, mono: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
            Text(body)
                .font(mono ? .system(size: 12, design: .monospaced) : .system(size: 14))
                .foregroundStyle(Color(uiColor: .label))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(12)
        .background(Color(uiColor: .secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}


// MARK: - 按工具类型的专用视觉

/// 终端样式：深色底 + $ 命令 + 等宽输出（旧 ToolLiveSheet 的 shell 视觉）。
private struct TerminalPanelView: View {
    let command: String
    let output: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text("$ " + command)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(Color(white: 0.92))
                    .lineLimit(3)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(Color.black.opacity(0.92))
            Divider()
            Text(output)
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(Color(white: 0.88))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(Color.black.opacity(0.92))
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .stroke(Color(white: 0.25).opacity(0.7), lineWidth: 0.5))
    }
}

/// 文件文本编辑器样式（file_read / file_write）。
private struct FileEditorView: View {
    let path: String
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "doc.text")
                    .font(.system(size: 12))
                Text(URL(fileURLWithPath: path).lastPathComponent)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(Color(uiColor: .tertiarySystemFill))
            Divider()
            Text(text)
                .font(.system(size: 12, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .stroke(Color(uiColor: .separator).opacity(0.5), lineWidth: 0.5))
    }
}

/// 文件编辑 diff：旧版同款，老文本红减行、新文本绿加行（逐行前缀 -/+）。
private struct FileDiffView: View {
    let path: String
    let old: String
    let new: String

    private func lines(_ text: String) -> [String] {
        var list = text.components(separatedBy: "\n")
        if list.last == "" { list.removeLast() }
        return list
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "square.and.pencil").font(.system(size: 12))
                    .foregroundStyle(.orange)
                Text(URL(fileURLWithPath: path).lastPathComponent)
                    .font(.system(size: 13, weight: .medium)).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(Color(uiColor: .tertiarySystemFill))
            Divider()
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(lines(old).enumerated()), id: \.offset) { _, line in
                    diffLine("- " + line, added: false)
                }
                ForEach(Array(lines(new).enumerated()), id: \.offset) { _, line in
                    diffLine("+ " + line, added: true)
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .stroke(Color(uiColor: .separator).opacity(0.5), lineWidth: 0.5))
    }

    private func diffLine(_ text: String, added: Bool) -> some View {
        Text(text)
            .font(.system(size: 12, design: .monospaced))
            .foregroundStyle(added ? Color.green : Color.red)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.vertical, 2)
            .background((added ? Color.green : Color.red).opacity(0.1))
            .textSelection(.enabled)
    }
}

/// 图片预览：复用 ChatImageLoader 的同一套路径解析 + 降采样 + 缓存。
private struct LiveImagePreview: View {
    let url: URL?
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                LiveImageFrame(image: image, previewFileURL: url)
            } else {
                HStack(spacing: 8) {
                    Image(systemName: "photo").foregroundStyle(.secondary)
                    Text(String(localized: "no_output")).font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 100)
            }
        }
        .onAppear { load() }
        .onChange(of: url) { _ in load() }
    }

    private func load() {
        guard let url else { image = nil; return }
        ChatImageLoader.load(url) { loaded in
            DispatchQueue.main.async { image = loaded }
        }
    }
}


/// [S78] 图片固定展示框：宽:高 = 1.6:1。竖图宽度铺满、对齐顶部裁切（只看顶部这一段）；
/// 横图按同框填满。browser 截图与 apple_image 预览共用同一尺寸口径。
/// [S145] 点击复用全应用既有 FilePreviewView（图片/视频/文本同一入口），截图也可放大预览。
private struct LiveImageFrame: View {
    let image: UIImage
    /// 原始文件 URL（可选）；有就优先直接交给 FilePreviewView，没就落临时 JPEG 再预览。
    var previewFileURL: URL? = nil

    var body: some View {
        GeometryReader { geo in
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: geo.size.width, height: geo.size.height, alignment: .top)
                .clipped()
        }
        .aspectRatio(1.6, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .stroke(Color(uiColor: .separator).opacity(0.5), lineWidth: 0.5))
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .onTapGesture(perform: openPreview)
        .accessibilityAddTraits(.isButton)
    }

    /// 复用既有 FilePreviewView（[S148] 走 overFullScreen，42% 遮罩可见下层会话）。
    /// 内存中的 WK 截图没有文件地址时，先写一份临时 JPEG，预览关闭后删除。
    private func openPreview() {
        if let previewFileURL, previewFileURL.isFileURL {
            FilePreviewPresenter.present(fileURL: previewFileURL)
            return
        }
        let target = FileManager.default.temporaryDirectory
            .appendingPathComponent("miniclaw-live-image-\(UUID().uuidString).jpg")
        guard let data = image.jpegData(compressionQuality: 0.92),
              (try? data.write(to: target, options: .atomic)) != nil else { return }
        FilePreviewPresenter.present(fileURL: target) {
            try? FileManager.default.removeItem(at: target)
        }
    }
}


// MARK: - [S120] ask_user 授权式弹窗（待答）+ 工具详情摘要（历史/完成）

/// AI 提问的授权式弹窗：不占会话流，居中盖在会话页上。
/// - 一次一题、右上角进度；单选/多选；可自由输入；可「跳过」当前题；
/// - 点遮罩不关闭，必须显式提交或跳过；5 分钟不答由 AskUserBroker 超时按跳过处理；
/// - 所有答案都经 AskUserBroker.submit 回填给挂起的 ask_user 工具（之前这里没有调用方）。
struct AskUserDialog: View {
    @ObservedObject private var broker = AskUserBroker.shared
    let callId: String
    let request: UserQuestionRequest

    @State private var index = 0
    @State private var selected: [String: Set<String>] = [:]
    @State private var custom: [String: String] = [:]
    @State private var appeared = false
    @State private var customFieldFrame: CGRect = .zero
    @FocusState private var customFieldFocus: String?

    private var total: Int { max(1, request.questions.count) }
    private var current: UserQuestion { request.questions[min(index, total - 1)] }
    private var isLast: Bool { index >= total - 1 }
    private var isMulti: Bool { current.multiSelect ?? false }

    var body: some View {
        GeometryReader { geo in
            let cardWidth = max(0, geo.size.width - 36)
            let cardHeight = max(260, geo.size.height * 0.6)
            ZStack {
                Color.black.opacity(ChatGlass.scrimOpacity)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    // 遮罩不关闭弹窗（仍需显式提交/跳过），但点击空白必须能收键盘。
                    .onTapGesture { dismissKeyboard() }

                VStack(spacing: 0) {
                    header
                    Divider()
                    ScrollView(.vertical, showsIndicators: false) {
                        questionBlock
                            .padding(.horizontal, 16)
                            .padding(.vertical, 12)
                    }
                    .scrollDismissesKeyboard(.interactively)
                    Divider()
                    footer
                        .padding(.horizontal, 16)
                        .padding(.top, 12)
                        .padding(.bottom, 14)
                }
                .frame(width: cardWidth, height: cardHeight, alignment: .top)
                .coordinateSpace(name: "askUserCard")
                .toolIndicatorCardChrome()
                .scaleEffect(appeared ? 1 : 0.95)
                .opacity(appeared ? 1 : 0)
                // [S128] 卡片内除输入框外的任意位置（问题、选项、留白）都可收键盘。
                // 用 SpatialTapGesture + 输入框 frame 判断，避免点 TextField 本身时误收。
                .simultaneousGesture(
                    SpatialTapGesture(coordinateSpace: .named("askUserCard")).onEnded { value in
                        if !customFieldFrame.contains(value.location) { dismissKeyboard() }
                    }
                )
            }
        }
        .ignoresSafeArea()
        .onPreferenceChange(AskUserCustomFieldFrameKey.self) { customFieldFrame = $0 }
        .onAppear {
            withAnimation(.spring(response: 0.28, dampingFraction: 0.9)) { appeared = true }
            AppLogger.shared.info("[AskUser] dialog shown call=\(callId.suffix(12)) q=\(request.questions.count)", category: "AskUser")
        }
        .transition(.opacity.combined(with: .scale(scale: 0.96)))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ask_user_dialog")
    }

    private var header: some View {
        // 复用工具/思考 live sheet 的头部：同一个 30pt 图标、17pt 标题、12pt 进度。
        ToolIndicatorSheetHeader(
            symbol: "questionmark.bubble.fill",
            title: current.header?.isEmpty == false ? current.header! : String(localized: "ask_user_title"),
            subtitle: nil,
            tone: .running,
            index: index,
            total: total
        )
    }

    private var questionBlock: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(current.question)
                .font(.system(size: 15, weight: .medium))
                .fixedSize(horizontal: false, vertical: true)

            if let detail = current.detail, !detail.isEmpty {
                Text(detail)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let options = current.options, !options.isEmpty {
                VStack(spacing: 6) {
                    ForEach(options) { option in
                        optionRow(option)
                    }
                }
            }

            if current.allowCustom ?? true {
                TextField(String(localized: "ask_user_custom_placeholder"),
                          text: Binding(get: { custom[current.id] ?? "" },
                                        set: { newValue in
                                            let hadText = !(custom[current.id] ?? "")
                                                .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                            let hasText = !newValue
                                                .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                            custom[current.id] = newValue
                                            // [S130] 「也可以直接输入」= 输入自定义文本时，该题改为
                                            // 纯自定义答案（selected=[]）；不再带着默认勾选的推荐项
                                            // 一起提交，避免 AI 又去执行用户没选的选项。仅在
                                            // 空→非空时清一次，用户之后主动点选项仍可组合。
                                            if !hadText && hasText {
                                                selected[current.id] = []
                                            }
                                        }))
                    .textFieldStyle(.plain)
                    .font(.system(size: 14))
                    .focused($customFieldFocus, equals: current.id)
                    .modifier(AskUserChoiceChrome(isOn: false))
                    .background(
                        GeometryReader { geo in
                            Color.clear.preference(key: AskUserCustomFieldFrameKey.self,
                                                   value: geo.frame(in: .named("askUserCard")))
                        }
                    )
            }
        }
    }

    /// 题目里所有「可选行」共用的唯一表面：选项行与自定义文本输入框都用它。
    /// 同宽（撑满）、同最小高 44、同水平/垂直内距、同 10 圆角、同未选中底色。
    private struct AskUserChoiceChrome: ViewModifier {
        let isOn: Bool
        func body(content: Content) -> some View {
            content
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(isOn ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.05))
                )
        }
    }

    private func optionRow(_ option: UserQuestionOption) -> some View {
        let isOn = selected[current.id]?.contains(option.label) ?? false
        let symbol: String
        if isMulti {
            symbol = isOn ? "checkmark.square.fill" : "square"
        } else {
            symbol = isOn ? "largecircle.fill.circle" : "circle"
        }
        return Button {
            toggle(option.label)
        } label: {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: symbol)
                    .font(.system(size: 14))
                    .foregroundStyle(isOn ? Color.accentColor : Color.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(option.label)
                        .font(.system(size: 14))
                        .foregroundStyle(.primary)
                    if let d = option.description, !d.isEmpty {
                        Text(d)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
            }
            .modifier(AskUserChoiceChrome(isOn: isOn))
        }
        .buttonStyle(.plain)
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(String(localized: "ask_user_timeout_hint"))
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                Spacer()
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text(remainingText(now: context.date))
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
            }
            HStack {
                Button(String(localized: "ask_user_skip")) { skipCurrent() }
                    .buttonStyle(.borderless)
                    .font(.system(size: 14))
                Spacer()
                Button(isLast ? String(localized: "ask_user_submit")
                              : String(localized: "ask_user_next")) { advance() }
                    .buttonStyle(.borderedProminent)
                    .font(.system(size: 14, weight: .semibold))
                    .disabled(!hasAnswer)
            }
        }
    }

    private var hasAnswer: Bool {
        !(selected[current.id] ?? []).isEmpty
            || !(custom[current.id] ?? "").trimmingCharacters(in: .whitespaces).isEmpty
    }

    private func remainingText(now: Date) -> String {
        let deadline = request.createdAt.addingTimeInterval(request.effectiveTimeoutSeconds)
        let remain = max(0, Int(deadline.timeIntervalSince(now).rounded(.up)))
        return String(format: "%d:%02d", remain / 60, remain % 60)
    }

    private func dismissKeyboard() {
        customFieldFocus = nil
    }


    private func toggle(_ label: String) {
        var set = selected[current.id] ?? []
        if set.contains(label) {
            // [S130] 再点已选项 = 取消的选择（单选也要能取消），
            // 这样只填写自定义文字时 selected 可以为空，不误带默认推荐项。
            set.remove(label)
        } else if isMulti {
            set.insert(label)
        } else {
            set = [label]
        }
        selected[current.id] = set
    }

    /// 跳过当前题：清掉本题已选/已输入内容再前进；最后一题则提交全部已答内容。
    private func skipCurrent() {
        selected[current.id] = []
        custom[current.id] = ""
        advance()
    }

    private func advance() {
        dismissKeyboard()
        if !isLast {
            withAnimation(.easeInOut(duration: 0.15)) { index += 1 }
            return
        }
        let answers = collectAnswers()
        AppLogger.shared.info("[AskUser] submit call=\(callId.suffix(12)) answers=\(answers.count)", category: "AskUser")
        broker.submit(callId: callId, answers: answers)
    }

    private func collectAnswers() -> [UserQuestionAnswer] {
        request.questions.map { q in
            UserQuestionAnswer(
                id: q.id,
                selected: Array(selected[q.id] ?? []),
                custom: (custom[q.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }
    }
}

private struct AskUserCustomFieldFrameKey: PreferenceKey {
    static let defaultValue: CGRect = .zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) { value = nextValue() }
}

/// ask_user 工具详情（live sheet / 历史回看）的唯一摘要：只显示「问题 → 回答」，不摊原始 JSON。
/// - 运行中 resultText 是 pending `UserQuestionRequest` -> 直接解析；
/// - 完成后 resultText 是 modelFacingJSON(`answers`) 而问题在 arguments.questions ->
///   两边合并还原成可展示的请求。
struct AskUserSummaryView: View {
    let detail: ToolDetail

    var body: some View {
        let resolved = resolve()
        VStack(alignment: .leading, spacing: 12) {
            if let request = resolved.request {
                ForEach(Array(request.questions.enumerated()), id: \.element.id) { idx, q in
                    VStack(alignment: .leading, spacing: 6) {
                        Text("\(idx + 1). \(q.question)")
                            .font(.system(size: 15, weight: .medium))
                            .fixedSize(horizontal: false, vertical: true)
                        if let detail = q.detail, !detail.isEmpty {
                            Text(detail)
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        answerLine(request, q)
                        if let opts = q.options, !opts.isEmpty {
                            Text(opts.map(\.label).joined(separator: " · "))
                                .font(.system(size: 11))
                                .foregroundStyle(.tertiary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color(uiColor: .secondarySystemBackground))
                    )
                }
                if request.state != .answered && request.state != .skipped {
                    Text(stateLabel(request.state))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
            } else {
                Text(resolved.fallback ?? String(localized: "ask_user_failed"))
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        }
    }

    private func answerLine(_ request: UserQuestionRequest, _ q: UserQuestion) -> some View {
        let answer = request.answers?.first(where: { $0.id == q.id })
        let hasAnswer = !(answer?.selected.isEmpty ?? true)
            || !((answer?.custom ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        let pending = request.state == .pending
        let text: String
        if pending {
            text = String(localized: "ask_user_waiting")
        } else if hasAnswer {
            var parts = answer?.selected ?? []
            if let c = answer?.custom, !c.isEmpty { parts.append(c) }
            text = parts.joined(separator: " · ")
        } else {
            text = skippedLabel(request.state)
        }
        return HStack(alignment: .top, spacing: 6) {
            Image(systemName: pending ? "hourglass" : (hasAnswer ? "checkmark.circle.fill" : "arrow.turn.down.right"))
                .font(.system(size: 12))
                .foregroundStyle(pending ? Color.secondary : (hasAnswer ? Color.green : Color.secondary))
            Text(text)
                .font(.system(size: 14))
                .foregroundStyle((hasAnswer && !pending) ? Color.primary : Color.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func skippedLabel(_ state: UserQuestionState) -> String {
        switch state {
        case .cancelled: return String(localized: "ask_user_cancelled")
        case .expired: return String(localized: "ask_user_expired")
        case .failed: return String(localized: "ask_user_failed")
        case .pending: return String(localized: "ask_user_waiting")
        default: return String(localized: "ask_user_skipped")
        }
    }

    private func stateLabel(_ state: UserQuestionState) -> String {
        switch state {
        case .answered: return String(localized: "ask_user_answered")
        case .skipped: return String(localized: "ask_user_skipped")
        case .cancelled: return String(localized: "ask_user_cancelled")
        case .expired: return String(localized: "ask_user_expired")
        case .failed: return String(localized: "ask_user_failed")
        case .pending: return String(localized: "ask_user_waiting")
        }
    }

    /// 合并 resultText（pending request 或 最终 answers JSON）+ arguments（问题本体）。
    private func resolve() -> (request: UserQuestionRequest?, fallback: String?) {
        if let pending = UserQuestionRequest.decode(from: detail.resultText) {
            return (pending, nil)
        }
        guard let data = detail.arguments.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let qRaw = obj["questions"] else {
            return (nil, detail.resultText.isEmpty ? nil : detail.resultText)
        }
        let questions: [UserQuestion]
        if let qData = try? JSONSerialization.data(withJSONObject: qRaw),
           let decoded = try? JSONDecoder().decode([UserQuestion].self, from: qData) {
            questions = decoded
        } else if let rawList = qRaw as? [[String: Any]] {
            // 模型容错：options 若为纯字符串数组，JSONDecoder 的 UserQuestionOption 会失败，
            // 用同一份归一化结果重试。
            var normalized: [[String: Any]] = []
            for (i, raw) in rawList.enumerated() {
                var copy = raw
                if copy["id"] == nil { copy["id"] = "q\(i + 1)" }
                if let opts = raw["options"] as? [String] {
                    copy["options"] = opts.map { ["label": $0] }
                }
                normalized.append(copy)
            }
            if let nd = try? JSONSerialization.data(withJSONObject: normalized),
               let decoded = try? JSONDecoder().decode([UserQuestion].self, from: nd) {
                questions = decoded
            } else {
                return (nil, summaryFallback())
            }
        } else {
            return (nil, summaryFallback())
        }

        let parsed = parseResult()
        let request = UserQuestionRequest(
            callId: "",
            questions: questions,
            answers: parsed.answers,
            state: parsed.state,
            createdAt: detail.startedAt
        )
        return (request, nil)
    }

    private func summaryFallback() -> String? {
        detail.resultText.isEmpty ? nil : detail.resultText
    }

    /// 解析 ask_user 工具的 modelFacingJSON：`{"answers":[...],"skipped":N}` 或 `{"error":"..."}`。
    private func parseResult() -> (answers: [UserQuestionAnswer]?, state: UserQuestionState) {
        let text = detail.resultText
        guard let data = text.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            if detail.isRunning { return (nil, .pending) }
            return (nil, detail.wasInterrupted ? .cancelled : (detail.success ? .skipped : .failed))
        }
        if let err = obj["error"] as? String {
            switch err {
            case "no_answer": return (nil, .expired)
            case "cancelled": return (nil, .cancelled)
            default: return (nil, .failed)
            }
        }
        guard let arr = obj["answers"] as? [[String: Any]],
              let ad = try? JSONSerialization.data(withJSONObject: arr),
              let answers = try? JSONDecoder().decode([UserQuestionAnswer].self, from: ad) else {
            return (nil, detail.success ? .skipped : .failed)
        }
        let any = answers.contains { !$0.selected.isEmpty || !($0.custom ?? "").isEmpty }
        return (answers, any ? .answered : .skipped)
    }
}
