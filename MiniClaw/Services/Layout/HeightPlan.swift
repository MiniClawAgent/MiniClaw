//
//  HeightPlan.swift
//  MiniClaw
//
//  [2026-11-23 会话系统重构 P2 · 高度服务 第 1/3 层：纯数据]
//
//  高度服务的**数据类型**。本文件不含存储、不含生产、不含对账，只有值语义与来源等级。
//
//  设计约束（P2 硬约束）：
//   · 高度必须**可归因**：每一个数都带 `HeightSource`，禁止"同一个标签下藏着多个生产者"
//     （旧 `MessageListLayout.HeightSource` 的病根，见 MessageListLayout.swift:74-78）。
//   · 指纹（`HeightFingerprint`）是键的一部分：内容、宽度、字号、渲染口径任一变化即为**不同条目**，
//     不做"宽度变了但高度照用"的隐式复用。
//   · 全部值类型 Sendable（Swift 6 并发），不跨 actor 传递引用。
//
//  等级：measured > engine > authored > precalc > estimated。
//  文字行**不允许** estimated 兜底 —— 见 HeightProducers.swift 的硬约束说明。
//

import CoreGraphics

/// 高度指纹：决定「这份高度到底对哪份内容、哪种排版口径成立」。
///
/// 四个分量缺一不可：
///  · `contentKey`：内容版本（含块类型 / 文本 hash / 展开态等，由调用方编码）；
///  · `width`：**内容宽度**（已扣除左右内边距，取整避免亚像素抖动造成假 miss）；
///  · `fontSignature`：字号口径（含动态字体缩放后的磅值），字号变了高度就不同；
///  · `rendererVersion`：渲染口径版本，视图常量/测量算法变化时递增，旧条目自然不再命中。
public struct HeightFingerprint: Hashable, Sendable {
    public let contentKey: String
    public let width: Int
    public let fontSignature: String
    public let rendererVersion: Int

    public init(contentKey: String, width: Int, fontSignature: String, rendererVersion: Int) {
        self.contentKey = contentKey
        self.width = width
        self.fontSignature = fontSignature
        self.rendererVersion = rendererVersion
    }

    /// `width` 是磅值但按整型存：`Int(width.rounded())`。
    /// 理由：`collectionView.bounds.width` 会出现 402.0 / 401.99997 交替，按浮点做键会产生假 miss。
    public init(contentKey: String, widthPoints: CGFloat, fontSignature: String, rendererVersion: Int) {
        self.init(contentKey: contentKey,
                  width: Int(widthPoints.rounded()),
                  fontSignature: fontSignature,
                  rendererVersion: rendererVersion)
    }
}

/// 高度来源。**声明顺序即优先级顺序**（`rawValue` 的字典序不参与比较，只用 `rank`）。
///
/// · `measured`：屏幕上真实渲染出来的高度（cell 自 sizing / 视图实测）。**唯一权威来源**。
/// · `engine`：由布局引擎按与视图同源的公式算出来的（如 thinking 块）。
/// · `authored`：视图自己声明的固定高度（工具胶囊 36 / 文件 40 / footer 24），不是估计。
/// · `precalc`：冷启动预排版（文本排版缓存命中）得到的高度。
/// · `estimated`：兜底猜测。**文字行禁止产生本等级**（见 HeightProducers.swift）。
public enum HeightSource: String, Sendable, CaseIterable {
    case measured
    case engine
    case authored
    case precalc
    case estimated

    /// 越大越强。measured 永远最高 ⇒ "低等级不得覆盖高等级"只需比较 `rank`。
    public var rank: Int {
        switch self {
        case .measured: return 5
        case .engine: return 4
        case .authored: return 3
        case .precalc: return 2
        case .estimated: return 1
        }
    }

    /// 是否权威（只有实测权威；权威值只能被新的实测替换）。
    public var isAuthoritative: Bool { self == .measured }
}

/// 渲染口径版本。
///
/// **递增时机**：`BlockStyle` 里任何一个数值改动、测量公式改动、字号口径改动。
/// 递增后所有旧指纹不再命中 ⇒ 表现是"全部重新测量一次"，而不是"用旧口径算错的高度"。
public enum HeightRendererVersion {
    /// P2 初版口径。与 `BlockStyle` 的常量集一一对应。
    public static let current = 1
}

/// 一条高度计划：**高度 + 来源 + 是否临时**，并绑定产生它的指纹。
///
/// `provisional == true` 的含义：这个数**还会变**（流式正文仍在增长、思考块还在追加），
/// 因此可以被**同级或更高级**来源覆盖；非 provisional 的值只允许更高级（或同级新实测）覆盖。
public struct HeightPlan: Sendable, Equatable {
    public let fingerprint: HeightFingerprint
    public let height: CGFloat
    public let source: HeightSource
    public let provisional: Bool

    public init(fingerprint: HeightFingerprint,
                height: CGFloat,
                source: HeightSource,
                provisional: Bool = false) {
        self.fingerprint = fingerprint
        self.height = height
        self.source = source
        self.provisional = provisional
    }

    /// 同指纹换高度（对账时用）。
    public func replacing(height: CGFloat, source: HeightSource, provisional: Bool = false) -> HeightPlan {
        HeightPlan(fingerprint: fingerprint, height: height, source: source, provisional: provisional)
    }
}

/// 高度存储协议。
///
/// **语义要点**：`invalidate(item:)` = 下次查不到（真删除），**不是降级**。
/// 旧 `MessageHeightCache` 的「降级」写法（保留条目、只把 source 调低）是本次重构要根除的病：
/// 降级后的条目仍然会被 `prepare()` 读到并当真值，于是"内容变了"这件事在高度侧看不见。
@MainActor
public protocol HeightStoring: AnyObject {
    /// 查：item + 指纹都命中才返回。
    func plan(for item: AnyHashable, fingerprint: HeightFingerprint) -> HeightPlan?

    /// 写：幂等。等级闸门在实现里（低等级不得覆盖高等级，除 measured）。
    func commit(_ plan: HeightPlan, for item: AnyHashable)

    /// 失效：移除该 item **所有** plan（下次查必定 nil）。
    func invalidate(item: AnyHashable)
}