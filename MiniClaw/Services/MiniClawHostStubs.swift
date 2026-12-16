import SwiftUI

// [并发标注 2026-09-10] 本文件由独立模块迁入主工程。迁入前该模块以 Swift 5 语言模式编译，
// 不受严格并发检查；主工程为 Swift 6，故对既有共享态显式标注 nonisolated(unsafe) 以**保持迁入前行为**。
// 后续如确需治本（改 @MainActor 并调整调用点），应作为独立重构批次处理。
import UIKit
import Combine
import WebKit
import AVFoundation
import AVKit

// ============================================================
// 移植组件宿主设施适配桩(MiniClaw 2026-08-09)
// 移植组件依赖的宿主类型在此提供最小可用实现;
// 各桩按需扩展,业务接入见对应 TODO。
// ============================================================

/// 终端视图(桩;接入 MiniClaw 终端时替换)

/// 后台保活(桩)

// MARK: - 通知名补(原 SoulStore 通知)
public enum RawMessage {
    static func isInternalBridgeText(_ text: String) -> Bool { false }
}

// MARK: - 深链协调桩(接入 MiniClaw 深链时替换)

// MARK: - 三件套依赖桩(2026-08-09 第三批)


extension Notification.Name {
}

/// 媒体文件引用(原版 ChatStore.MediaRef)


/// 媒体文件引用(原 ChatStore.MediaRef)

/// 缩放大图查看器(桩)

public struct LLMUsage: Sendable {
    let inputTokens: Int
    let outputTokens: Int
    let cacheCreationInputTokens: Int?
    let cacheReadInputTokens: Int?
}

// MARK: - 浏览器标签池桩(接入 MiniClaw BrowserController 时替换)
/// 浏览器管理器(桩;接入 MiniClaw BrowserController 时替换)

/// markdown 链接处理器(桩)

// MARK: - 语音输出桩(TTS;当前 no-op,接入 MiniClaw TTS 时替换)
public enum ChatColors {
    static let background = Color(UIColor.systemBackground)
    static let secondaryBg = Color(UIColor.secondarySystemBackground)
    static let inputIconBg = Color(UIColor.secondarySystemBackground)
    static let inputIconBorder = Color(UIColor.separator)
    static let inputBg = Color(UIColor.systemBackground)
    static let inputBorder = Color(UIColor.separator)
    static let primaryText = Color(UIColor.label)
    static let secondaryText = Color(UIColor.secondaryLabel)
    static let tertiaryText = Color(UIColor.tertiaryLabel)
    static let userBubble = Color(UIColor.tertiarySystemFill)
    static let toolBg = Color(UIColor.tertiarySystemGroupedBackground)
    static let toolBorder = Color(UIColor.separator).opacity(0.5)
    static let accent = Color(UIColor.label)
    static let sendButton = Color(UIColor.label)
    static let sendButtonDisabled = Color(UIColor.quaternaryLabel)
}

/// 链接打开代理(桩:内部链接走系统)



// MARK: - 三件套依赖桩(2026-08-09 第四批)

/// 调色板(原 ChatView.ChatColors)

/// ObjC 异常捕获辅助(原移植 C 辅助;桩版用 Swift do-catch)
/// 流式显示赋值观测（2026-09-10 接线，此前是空 stub → 渲染层在日志里零观测，
/// 「loop 期间正文块是否被渲染」无法从设备日志判真伪）。
/// 防刷屏策略：每条消息只记 ①首次赋值（storage 从无到有）②流式期长度增量（≥1s 一条）
/// ③终态一行。三者在设备日志里构成「每条消息的渲染时间线」。


// MARK: - VM 契约(MessageListModel 精简版,2026-08-10 重建)
// 列表组件消费的视图模型契约:宿主(MiniClawChatBridge)持有并驱动。
// 按参考实现 MessageListModel 的列表相关接口裁剪,依赖宿主设施
// (SQLite/语音/图片压缩)的部分不在此。

import Combine

@MainActor
/// 仅保留浏览器桥接还在用的路径/URL helper 静态方法；旧的可观察 VM 类已随重写无人构造。
enum MessageListModel {}

// MARK: - 路径/会话静态成员(宿主桥接:主工程 Documents/MiniClaw-Sessions)
extension MessageListModel {
    /// 当前活跃会话 id(宿主在 attach 时设置)
    nonisolated(unsafe) public static var activeSessionId: String?

    /// 会话持久化根:Documents/MiniClaw-Sessions(与主工程 SessionFileRouter 一致)
    nonisolated public static var miniClawPersistentBase: URL {
        let docs = FileManager.default.urls(for: .documentDirectory,in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return docs.appendingPathComponent("MiniClaw-Sessions", isDirectory: true)
    }

    /// 全局 skills 目录(Documents/MiniClaw/skills)
    nonisolated public static var miniClawSkillsPersistentDir: URL {
        let docs = FileManager.default.urls(for: .documentDirectory,in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return docs.appendingPathComponent("MiniClaw/skills", isDirectory: true)
    }

    /// 全局 memory 目录(Documents/MiniClaw/memory)
    nonisolated public static var miniClawMemoryPersistentDir: URL {
        let docs = FileManager.default.urls(for: .documentDirectory,in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return docs.appendingPathComponent("MiniClaw/memory", isDirectory: true)
    }
}

// MARK: - Soul/思考档契约(精简版,2026-08-10 重建)

/// 助手身份元数据(原 SoulStore.SoulMetadata,精简:仅列表需要的 name)
public struct SoulMetadata: Equatable {
    public var name: String
    public init(name: String) { self.name = name }
}

/// 助手身份存储(桩:读 MiniClaw 的 agentName;列表仅用 cachedMetadata.name)
public enum SoulStore {
    /// 缓存元数据(宿主在 MiniClawChatBridge.attach 时刷新)
    nonisolated(unsafe) public static var cachedMetadata = SoulMetadata(name: "MiniClaw")
}


// MARK: - ToolLiveSheet 依赖补全(2026-08-10)

/// 图片缩放查看(原版 ImagePreview.ZoomableImageView,原样搬入)

/// iSH 根文件系统访问(桩:dataPath 与主工程 LinuxShellRuntime 部署路径一致,
/// Application Support/MiniClaw/ish-rootfs)
public final class RootfsManager {
    nonisolated(unsafe) public static let shared = RootfsManager()
    // [2026-09-11 审计收敛] 统一走 ShellRuntimeSupport.deployedRootfsURL()（此前
    // 本地重拼 + tmp 回退，会让 rootfs 路径静默指向 tmp 与其它三处分裂）。
    public let dataPath: URL = RootfsMaintenance.deployedRootfsURL()
        ?? FileManager.default.temporaryDirectory.appendingPathComponent("MiniClaw/ish-rootfs", isDirectory: true)
    private init() {}
}

// MARK: - 图片/视频解析补充(2026-08-10,按原版语义桥接主工程路径)

/// miniclaw:// URL → 磁盘子路径候选(参考实现路径解码逻辑,原样搬入)
public enum MiniClawURLPathDecoding {
    /// Candidate subpaths for a miniclaw:// URL, in priority order.
    public static func subPathCandidates(for url: URL) -> [String] {
        let p = url.path
        let base = p.hasPrefix("/") ? String(p.dropFirst()) : p
        var candidates = [base]
        if let twice = base.removingPercentEncoding,twice != base {
            candidates.append(twice)
        }
        return candidates
    }
}

/// 媒体缓存指纹(简化版:miniclaw:// URL 解析到文件后取「绝对路径+修改时间」,
/// 非 miniclaw 协议返回原串)


// MARK: - 语音朗读状态(2026-08-10 重建,原版 VoiceOutputState 精简)



// MARK: - CompactSummarySheet(原版 ChatView 组件,简化 SelectableTextView)

// MARK: - UserAttachmentList / MiniClawOpenURLHandler(2026-08-10,精简版)

/// miniclaw:// 链接打开桥(转发宿主:ChatView 监听 NotificationCenter)
/// http/https 按「链接打开策略」分流:内置浏览器(默认,post 通知)或外部 Safari(.systemAction)
public struct MiniClawOpenURLHandler: ViewModifier {
    /// 链接打开策略存储 key(主工程设置「链接在内置浏览器打开」共用,单一事实来源)
    public static let openLinksInlineKey = "miniClaw.openLinksInline"

    /// 链接打开策略:true = 内置浏览器(默认),false = 外部 Safari
    public static func openLinksInline() -> Bool {
        if UserDefaults.standard.object(forKey: openLinksInlineKey) == nil { return true }
        return UserDefaults.standard.bool(forKey: openLinksInlineKey)
    }

    public init() {}
    public func body(content: Content) -> some View {
        content.environment(\.openURL, OpenURLAction { url in
            let scheme = url.scheme?.lowercased()
            if scheme == "miniclaw" {
                NotificationCenter.default.post(name: .miniClawOpenURLRequested, object: url)
                return .handled
            }
            // 2026-08-12 治本:miniclaw:// 文件型链接(浏览器/工作区等产物)归一为
            // miniclaw:// 进同一预览通道——此前无分支直接 .systemAction,点击文件链接无反应。
            if scheme == "http" || scheme == "https" {
                if Self.openLinksInline() {
                    NotificationCenter.default.post(name: .miniClawOpenURLRequested, object: url)
                    return .handled
                }
            }
            return .systemAction
        })
    }
}

extension Notification.Name {
    /// 宿主(ChatView)监听:miniclaw:// 链接请求打开(预览/浏览器/深链)
    public static let miniClawOpenURLRequested = Notification.Name("MiniClawOpenURLRequested")
}

/// 用户消息附件列表(精简版:图片缩略图 + 文件图标,点击打开/分享)

/// 附件缩略图(本地 miniclaw:// 文件)

// MARK: - 浏览器引擎依赖补充(2026-08-10)

/// VM 缓存(原版 ChatLifecycleSupport.ViewModelCache 的轻量版:桥接场景
/// 由 MiniClawChatBridge 持有 VM,此处仅提供 get 接口)

extension MessageListModel {
    /// 会话 workspace 目录(原版 miniclawWorkspacePersistentDir)
    nonisolated public static func miniClawWorkspacePersistentDir(for sid: String) -> URL {
        miniClawPersistentBase
            .appendingPathComponent(sid,isDirectory: true)
            .appendingPathComponent("workspace", isDirectory: true)
    }

    /// miniclaw:// URL → 磁盘文件(参考实现 miniclaw:// 解析语义,桥接主工程路径)
    /// [2026-09-12 文件块打不开修复] 把「裸路径」形式的文件引用解析到实际文件。
    ///
    /// 背景：`.file` 块（AI 在正文里写的 markdown 文件链接）此前只有两条通路 ——
    /// `url.isFileURL`（`file://` 绝对 URL）与 `resolveMiniClawURL`（`miniclaw://` 语义链接）。
    /// 而 AI 通常输出**相对路径或裸绝对路径**（如 `Mac-MCP…报告.md` / `/var/…/x.md`），
    /// 且 `MiniClawChatAdapter.canonicalFileURL` 目前是**空实现**（原样返回），
    /// 两条通路都不匹配 ⇒ 统一预览入口的 `guard fileExists` 直接 return ⇒ **点击无反应**。
    /// 解析顺序：绝对路径 → 依次按 `miniclaw://{workspace,mounts,attachments,shared,offloads}/<path>`
    /// **复用既有统一解析器**（不新增第二套机制），首个真实存在者胜出。

    nonisolated public static func resolveMiniClawURL(_ url: URL) -> URL? {
        guard url.scheme == "miniclaw", let host = url.host else { return nil }
        let subPaths = MiniClawURLPathDecoding.subPathCandidates(for: url)
        let fm = FileManager.default
        if let sid = activeSessionId {
            for sub in subPaths {
                let c = miniClawPersistentBase
                    .appendingPathComponent(sid,isDirectory: true)
                    .appendingPathComponent(host,isDirectory: true)
                    .appendingPathComponent(sub)
                if fm.fileExists(atPath: c.path) { return c }
            }
        }
        let globals: [(String,URL)] = [
            ("skills", miniClawSkillsPersistentDir),
            ("memory", miniClawMemoryPersistentDir),
        ]
        for (name,dir) in globals where host == name {
            for sub in subPaths {
                let c = dir.appendingPathComponent(sub)
                if fm.fileExists(atPath: c.path) { return c }
            }
        }
        return nil
    }
}

// MARK: - 浏览器接管弹层(引擎照搬版:直接展示引擎 webView,原版 MiniClawEngineWebView 逻辑)

/// 引擎 webView 薄壳(原版 MiniClawEngineWebView)

/// 浏览器接管 sheet(工具实时预览弹层内使用:标签切换 + 引擎 webView)
/// [2026-09-13 接线·修「加载失败空白页」] 引擎 webView + 加载失败浮层的宿主。
///
/// 为什么必须单独成一个视图：`MiniClawBrowserEngine` 是 `ObservableObject`，而 `BrowserSheetView`
/// 本身**不是观察者** —— 在那里直接读 `manager.loadError` 不会建立订阅，`@Published` 变更也不会
/// 触发重绘，浮层将永远不出现。`@ObservedObject` 放在本视图上即建立订阅。
///
/// 背景：引擎侧 `loadError` 早已算好并发布（含 title/message/systemImage），但**全库只写不读**
/// ⇒ 网页加载失败时用户看到的是**空白页**（无提示、无重试）。`MiniClawWebLoadErrorOverlay`
/// 一直是"更好的那一份"却零引用。此处把它接上，`onRetry` 直接调引擎的 `reload()`。
