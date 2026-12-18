import SwiftUI
import UIKit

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
        ScrollViewReader { proxy in
            ZStack(alignment: .bottomTrailing) {
                ScrollView {
                    content
                    Color.clear.frame(height: 1).id("liveTail")
                }
                .simultaneousGesture(DragGesture(minimumDistance: 8).onChanged { _ in
                    followTail = false
                })
                .onChange(of: version) { _ in
                    guard followTail else { return }
                    proxy.scrollTo("liveTail", anchor: .bottom)
                }
                if !followTail {
                    Button {
                        followTail = true
                        withAnimation(.easeOut(duration: 0.2)) {
                            proxy.scrollTo("liveTail", anchor: .bottom)
                        }
                    } label: {
                        Image(systemName: "arrow.down.to.line")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.primary)
                            .frame(width: 34, height: 34)
                            .background(.thinMaterial, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .padding(12)
                }
            }
        }
    }
}

// MARK: - Live Sheet 根视图

struct ChatLiveSheetView: View {
    @ObservedObject var model: ChatLiveSheetModel
    @Environment(\.dismiss) private var dismiss
    @State private var page = 0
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
            let cardHeight = max(260, geo.size.height * 0.6)
            ZStack {
                Color.black.opacity(0.42).ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture { dismiss() }
                card(list: list)
                    .frame(width: max(0, geo.size.width - 36), height: cardHeight)
                    .scaleEffect(appeared ? 1 : 0.95)
                    .opacity(appeared ? 1 : 0)
            }
            .onAppear {
                withAnimation(.spring(response: 0.28, dampingFraction: 0.9)) { appeared = true }
            }
        }
        .ignoresSafeArea()
    }

    @ViewBuilder
    private func card(list: [LiveSheetPage]) -> some View {
        if list.count > 1 {
            TabView(selection: $page) {
                ForEach(Array(list.enumerated()), id: \.element.id) { index, item in
                    pageView(item, index: index, total: list.count).tag(index)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .background(Color(uiColor: .systemGray5))
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(Color(uiColor: .separator).opacity(0.8), lineWidth: 1))
            .shadow(color: .black.opacity(0.3), radius: 10)
            .onChange(of: list.count) { count in
                if page >= count { page = max(0, count - 1) }
            }
        } else if let first = list.first {
            pageView(first, index: 0, total: 1)
                .background(Color(uiColor: .systemGray5))
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .stroke(Color(uiColor: .separator).opacity(0.8), lineWidth: 1))
                .shadow(color: .black.opacity(0.3), radius: 10)
        }
    }

    @ViewBuilder
    private func pageView(_ item: LiveSheetPage, index: Int, total: Int) -> some View {
        VStack(spacing: 0) {
            switch item {
            case .thinking(let id, let text):
                let _ = id
                header(symbol: "wand.and.stars",
                       title: String(localized: "deep_thinking"),
                       subtitle: String(format: String(localized: "char_count_format"), text.count),
                       tone: .success, index: index, total: total)
                Divider()
                LiveTailScroll(version: text, followTail: $followTail) {
                    Text(text)
                        .font(.system(size: 15))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                }
            case .tool(let detail):
                ToolLivePageView(detail: detail, model: model, index: index,
                                 total: total, followTail: $followTail)
            }
        }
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
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 30, height: 30)
                    .background(Color(uiColor: .tertiarySystemFill), in: Circle())
            }
            .buttonStyle(.plain)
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
    @Environment(\.dismiss) private var dismiss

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
            return detail.success ? String(localized: "completed") : String(localized: "replying")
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

    private var argumentsText: String {
        detail.formattedArguments.isEmpty ? "—" : detail.formattedArguments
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
                    section(String(localized: "tool_detail_arguments"), argumentsText, mono: true)
                    payload
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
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
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 30, height: 30)
                    .background(Color(uiColor: .tertiarySystemFill), in: Circle())
            }
            .buttonStyle(.plain)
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

    @ViewBuilder
    private var payload: some View {
        switch kind {
        case .shellTool(let command):
            if !command.isEmpty {
                section("Shell", "$ " + command, mono: true)
            }
            section(String(localized: "tool_detail_result"), outputText, mono: true)
        case .fileReadTool(let path), .fileWriteTool(let path), .fileEditTool(let path):
            section(String(localized: "file"), path.isEmpty ? "—" : path, mono: true)
            section(String(localized: "tool_detail_result"), outputText, mono: true)
        case .browserTool(let action):
            if !action.isEmpty { section(String(localized: "browser"), action, mono: false) }
            section(String(localized: "tool_detail_result"), outputText, mono: false)
        case .readImageTool(let path):
            section(String(localized: "image"), path.isEmpty ? "—" : path, mono: true)
            section(String(localized: "tool_detail_result"), outputText, mono: false)
        case .memoryTool(let action):
            if !action.isEmpty { section(String(localized: "memory"), action, mono: false) }
            section(String(localized: "tool_detail_result"), outputText, mono: false)
        case .subagentTool(let action):
            if !action.isEmpty { section("Subagent", action, mono: false) }
            section(String(localized: "tool_detail_result"), outputText, mono: false)
        default:
            section(String(localized: "tool_detail_result"), outputText, mono: false)
        }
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
