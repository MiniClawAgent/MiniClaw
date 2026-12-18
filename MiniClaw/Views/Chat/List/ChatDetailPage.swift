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
        }
    }
}

// MARK: - 页面模型 / 自动跟随滚动

private enum LiveSheetPage: Identifiable {
    case thinking(id: UUID, text: String)
    case tool(ToolDetail)

    var id: UUID {
        switch self {
        case .thinking(let id, _): return id
        case .tool(let detail): return detail.id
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

// MARK: - Live Sheet 根视图

struct ChatLiveSheetView: View {
    @ObservedObject var model: ChatLiveSheetModel
    @Environment(\.dismiss) private var dismiss
    @State private var page = 0
    @State private var dragOffset: CGFloat = 0
    @State private var isDragging = false
    @State private var followTail = true
    @State private var appeared = false

    private var pages: [LiveSheetPage] {
        switch model.content {
        case .thinking(let id, let text):
            return [.thinking(id: id, text: text)]
        case .tools(let details):
            return details.map { .tool($0) }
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
                Color.black.opacity(0.42).ignoresSafeArea()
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
                page = model.initialPageIndex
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
                    .background(Color(uiColor: .systemGray5))
                    .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .stroke(Color(uiColor: .separator).opacity(0.8), lineWidth: 1))
                    .shadow(color: .black.opacity(0.3), radius: 10)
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
                header(symbol: "wand.and.stars",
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
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "wand.and.stars").font(.system(size: 12))
                    .foregroundStyle(.secondary)
                Text(String(localized: "tool_detail_result"))
                    .font(.system(size: 13, weight: .medium))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .background(Color(uiColor: .tertiarySystemFill))
            Divider()
            Text(text)
                .font(.system(size: 15))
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

    private func header(symbol: String, title: String, subtitle: String?,
                        tone: IndicatorBadge.Tone, index: Int, total: Int) -> some View {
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

// MARK: - 工具 live 页面（按工具类型）

private struct ToolLivePageView: View {
    let detail: ToolDetail
    @ObservedObject var model: ChatLiveSheetModel
    let index: Int
    let total: Int
    @Binding var followTail: Bool

    @State private var browserSnapshot: UIImage?
    @State private var browserURL: String?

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
            header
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
            guard (note.userInfo?["sessionID"] as? UUID) == model.sessionID else { return }
            Task { @MainActor in
                // navigate/click 等返回后 DOM/画面一拍才稳定；稍等 0.35s 再抓，别拿到上一帧。
                try? await Task.sleep(nanoseconds: 350_000_000)
                await captureBrowserSnapshot()
            }
        }
    }

    /// [S75] browser 进行中：和旧 ToolLiveSheet 一样每 3s 从当前会话的浏览器池抓一次快照。
    @MainActor
    private func watchBrowserSnapshots() async {
        guard case .browserTool = kind else { return }
        while !Task.isCancelled {
            await captureBrowserSnapshot()
            try? await Task.sleep(nanoseconds: 3_000_000_000)
        }
    }

    @MainActor
    private func captureBrowserSnapshot() async {
        guard case .browserTool = kind, !isLive || status != nil else { return }
        let pool = BrowserEngineAdapter.shared.pool(for: model.sessionID)
        guard let manager = pool.activeManager else { return }
        browserURL = manager.webView.url?.absoluteString
        if let image = try? await manager.webView.takeSnapshot(configuration: WKSnapshotConfiguration()) {
            browserSnapshot = image
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: IndicatorPresentation.symbol(for: detail.name))
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(Color(uiColor: statusTone.uiColor))
                .frame(width: 30, height: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(detail.name)
                    .font(.system(size: 17, weight: .semibold))
                    .lineLimit(1)
                if let activity = detail.activity, !activity.isEmpty {
                    Text(activity)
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
        case .subagentTool(let action):
            if !action.isEmpty { section("Subagent", action, mono: false) }
            section(String(localized: "tool_detail_result"), outputText, mono: false)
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
        if let browserSnapshot {
            LiveImageFrame(image: browserSnapshot)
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
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 12))
                    .foregroundStyle(.secondary)
                Text(String(localized: "tool_detail_result"))
                    .font(.system(size: 13, weight: .medium))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .background(Color(uiColor: .tertiarySystemFill))
            Divider()
            Text(body)
                .font(mono ? .system(size: 12, design: .monospaced) : .system(size: 14))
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
                LiveImageFrame(image: image)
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
private struct LiveImageFrame: View {
    let image: UIImage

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
    }
}
