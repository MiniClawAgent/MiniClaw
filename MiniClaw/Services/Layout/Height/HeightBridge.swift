//
//  HeightBridge.swift
//  MiniClaw
//
//  [H2 · 2026-11-28] 旧系统 ↔ 新 store 的桥。
//
//  H2 只做一件事：让 store 里的值与 legacy **完全一致**（镜像），再把读路径切过去，
//  用「切换前后 contentSize / frame.minY 不变」来证明读切换无害。
//  口径差异不在这里比——那是 H1 影子的职责。
//
//  开关：`HeightReadSwitch.enabled`（DEBUG 下可用 UserDefaults 键 `height.read.store` 切换），
//  Release 恒为 false，直到 H3 完成。
//

import UIKit

enum HeightReadSwitch {
    /// 哨兵文件：`Documents/MiniClaw/logs/.height-read`，内容 `on` 即开启。
    /// 用文件而不是 UserDefaults，是为了能通过 devicectl 直接切换、无需重编。
    static var enabled: Bool {
        #if DEBUG
        let url = FileSystemManager.shared.miniClawRoot
            .appendingPathComponent("logs", isDirectory: true)
            .appendingPathComponent(".height-read")
        guard let s = try? String(contentsOf: url, encoding: .utf8) else { return false }
        return s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "on"
        #else
        return false
        #endif
    }
}

enum HeightBridge {
    /// 镜像一次 legacy 写入。key 用 layout 的内容键（同一行内容变化时键也变，符合指纹语义）。
    static func mirror(itemKey: String, width: CGFloat, height: CGFloat,
                       source: RowHeightSource, cause: HeightCause, contentKey: String) {
        let key = HeightItemKey(item: itemKey, widthKey: Int(width.rounded()))
        let fp = HeightFingerprint(contentHash: HeightFingerprint.hash(contentKey),
                                   layoutSignature: HeightLayoutParams().signature,
                                   attachmentShape: "0")
        RowHeightStore.shared.seed(key: key, height: height, source: source, cause: cause, fingerprint: fp)
    }

    /// H2 等价性探针：切换开关时，同时取 legacy 与新 store，记录差异（不改变行为）。
    static func noteEquivalence(itemKey: String, width: CGFloat, legacy: CGFloat, stored: CGFloat) {
        let d = stored - legacy
        guard abs(d) > 0.01 else { return }
        #if DEBUG
        AppLogger.shared.info(
            String(format: "[HeightMirror] key=%@/%d legacy=%.1f store=%.1f d=%+.2f",
                   String(itemKey.prefix(24)), Int(width.rounded()), legacy, stored, d),
            category: "Cache", subsystem: "Height")
        #endif
    }
}
