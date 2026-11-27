//
//  HeightSampler.swift
//  MiniClaw
//
//  [H1 · 2026-11-28] 纯观测采样器：把"新口径 vs 当前写入值"的偏差做成可统计的分布。
//
//  三条硬约束（验收要求）：
//   1. 测量只在后台串行队列执行——`setEntry` 在主线程布局里，同步测量会改变被观测行为；
//   2. 去重（key+width 只采一次）+ 限流（前 30 条全采，之后 1/5）+ 队列深度上限 200；
//   3. 只采文本块，且 `cachedAttributedString` 非空（头/脚/工具/附件一律不采）。
//

import UIKit

final class HeightSampler: @unchecked Sendable {
    static let shared = HeightSampler()

    private let queue = DispatchQueue(label: "miniclaw.height-sampler", qos: .utility)
    private let lock = NSLock()
    private var seen: Set<String> = []
    private var pending = 0
    private(set) var sampled = 0
    private(set) var dropped = 0
    private let fullSampleCount = 30
    private let throttleEvery = 5

    /// 主线程调用。只做拷贝 + 入队，不做测量。
    func note(key: String, identity: String, width: CGFloat, attr: NSAttributedString, legacy: CGFloat,
              legacySource: String, isStreaming: Bool, trigger: String) {
        guard width > 1, attr.length > 0 else { return }
        // 去重键 = 稳定身份 + 宽度 + **基线口径**：
        // 身份相同但口径不同（ct vs measured_trimmed）必须各留一条——它们回答不同问题：
        // ct 档用于 D2 复评，trim 档用于 H1 判据。只按身份去重会把 trim 样本整条吞掉（已踩过）。
        // 去重 = 身份 + 宽度 + 口径 + **触发源**：同块同 trigger 只留最后一次（覆盖写）。
        // `trigger` 必须由调用方显式传入（无默认值）：禁止在 sampler 内部靠启发式猜——
        // 猜出来的 trigger 比没有更糟，它会把"猜的值"伪装成"量过的值"。
        // 五档：seed(首次播种，不进判据) / font / width / terminal / plaf / settle。
        let dedupe = "\(identity)@\(Int(width.rounded()))@\(legacySource)@\(trigger)"
        lock.lock()
        guard !seen.contains(dedupe) else { lock.unlock(); return }
        if pending >= 200 { dropped += 1; lock.unlock(); return }
        // 前 30 条全采，之后 1/5
        if sampled >= fullSampleCount && sampled % throttleEvery != 0 { lock.unlock(); return }
        _ = seen.insert(dedupe)
        pending += 1
        sampled += 1
        let seq = sampled
        lock.unlock()

        let fp = HeightFingerprint(contentHash: HeightFingerprint.hash(key),
                                   layoutSignature: HeightLayoutParams().signature,
                                   attachmentShape: "0")
        let keyObj = HeightItemKey(item: key, widthKey: Int(width.rounded()))
        queue.async { [weak self] in
            guard let self else { return }
            let req = HeightMeasureRequest(key: keyObj, content: attr, width: width,
                                           params: HeightLayoutParams())
            let r = RowMeasurer.measure(req)
            HeightDiagnostics.shared.recordShadow(key: keyObj, fingerprint: fp,
                                                  old: legacy, new: r.height,
                                                  isStreaming: isStreaming, ms: r.ms,
                                                  legacySource: legacySource,
                                                  chars: attr.length,
                                                  lines: attr.string.reduce(1) { $1 == "\n" ? $0 + 1 : $0 },
                                                  trigger: trigger)
            self.lock.lock(); self.pending -= 1; self.lock.unlock()
            _ = seq
        }
    }

    var stats: String {
        lock.lock(); defer { lock.unlock() }
        return "sampled=\(sampled) dropped=\(dropped) pending=\(pending)"
    }
}
