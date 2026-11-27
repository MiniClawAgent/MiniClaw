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
    func note(key: String, width: CGFloat, attr: NSAttributedString, legacy: CGFloat,
              legacySource: String, isStreaming: Bool) {
        guard width > 1, attr.length > 0 else { return }
        let dedupe = "\(key)@\(Int(width.rounded()))"
        lock.lock()
        guard !seen.contains(dedupe) else { lock.unlock(); return }
        if pending >= 200 { dropped += 1; lock.unlock(); return }
        // 前 30 条全采，之后 1/5
        if sampled >= fullSampleCount && sampled % throttleEvery != 0 { lock.unlock(); return }
        seen.insert(dedupe)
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
                                                  legacySource: legacySource)
            self.lock.lock(); self.pending -= 1; self.lock.unlock()
            _ = seq
        }
    }

    var stats: String {
        lock.lock(); defer { lock.unlock() }
        return "sampled=\(sampled) dropped=\(dropped) pending=\(pending)"
    }
}
