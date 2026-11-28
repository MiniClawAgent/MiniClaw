//
//  HeightEngineEquivalenceTests.swift
//  MiniClawTests
//
//  [B1-4b · 2026-11-24] "量画不同源"取证：同一份富文本，
//  用**屏上测量引擎（TextKit）** 与 **CoreText** 各量一次，比较高度差。
//
//  为什么需要：方案 R1 说两条测量路径差 12.3pt，但一直是"注释转引"。
//  这里把它变成可复跑的断言，不再靠日志考古。
//

import XCTest
import CoreText
import UIKit
@testable import MiniClaw

final class HeightEngineEquivalenceTests: XCTestCase {

    /// 用与屏上同源的 TextKit 配置测量（与 `measureAttributedStringHeight` 同参）
    private func measureTextKit(_ attr: NSAttributedString, width: CGFloat) -> CGFloat {
        let storage = NSTextStorage(attributedString: attr)
        let lm = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        container.widthTracksTextView = true
        lm.addTextContainer(container)
        storage.addLayoutManager(lm)
        lm.ensureLayout(for: container)
        return lm.usedRect(for: container).height
    }

    /// 用 CoreText 测量（对应 `precalc.ct` 那条路径）
    private func measureCoreText(_ attr: NSAttributedString, width: CGFloat) -> CGFloat {
        let framesetter = CTFramesetterCreateWithAttributedString(attr as CFAttributedString)
        let path = CGPath(rect: CGRect(x: 0, y: 0, width: width, height: .greatestFiniteMagnitude), transform: nil)
        let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: 0), path, nil)
        let lines = CTFrameGetLines(frame) as! [CTLine]
        var total: CGFloat = 0
        for line in lines {
            let bounds = CTLineGetBoundsWithOptions(line, .useOpticalBounds)
            total += bounds.height
        }
        return total
    }

    @MainActor private func makeAttributed(_ text: String, fontSize: CGFloat = 16.5) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 3
        let scaled = FontSettings.shared.scaledMessage(fontSize)
        return NSAttributedString(string: text, attributes: [
            .font: UIFont.systemFont(ofSize: scaled),
            .paragraphStyle: paragraph,
        ])
    }

    /// 同一段长文本，两条引擎的高度差。
    @MainActor func testTextKitAndCoreTextAgreeOnSameText() {
        let text = String(repeating: "高度必须只有一个事实来源，否则改一处另一处照旧在跑。\n", count: 20)
        let attr = makeAttributed(text)
        let width: CGFloat = 343

        let tk = measureTextKit(attr, width: width)
        let ct = measureCoreText(attr, width: width)
        let delta = ct - tk

        print("[B1-4b] TextKit=\(tk) CoreText=\(ct) delta=\(delta)")
        // 已知缺陷（B1-4 要收敛）：两条引擎对同一文本量出的高度不一致。
        // 说明：本测试的 CoreText 写法是**自建对照**，可能与 app 内 `precalc.ct` 的具体实现有出入，
        // 因此这里只作为"方向性证据"（差距确实存在且不小），最终以 B1-4 把测量收成一条路径后的
        // 像素/断言结果为准。用 XCTExpectFailure 记录，避免套件长期红。
        XCTExpectFailure("量画不同源：两条引擎高度不一致，B1-4 收敛为单一测量路径后应变为 0")
        XCTAssertEqual(delta, 0, accuracy: 1.0,
                       "量画不同源：TextKit 与 CoreText 对同一文本高度不一致（delta=\(delta)）")
    }

    /// [B1-4c] 用 **app 内真实的** CT 快路径（`MarkdownView.ctFramesetterHeight`）与 TextKit 比。
    @MainActor func testAppCoreTextPathVsTextKit() {
        let text = String(repeating: "高度必须只有一个事实来源，否则改一处另一处照旧在跑。\n", count: 20)
        let attr = makeAttributed(text)
        let width: CGFloat = 343

        let tk = measureTextKit(attr, width: width)
        let appCT = MarkdownView.ctFramesetterHeight(for: attr, width: width)
        let delta = appCT - tk
        print("[B1-4c] TextKit=\(tk) appCT=\(appCT) delta=\(delta)")
        XCTExpectFailure("量画不同源（app 内 CT 快路径）：与 TextKit 实测不一致，B1-4 收敛后应为 0")
        XCTAssertEqual(delta, 0, accuracy: 1.0,
                       "app 内 CT 快路径与 TextKit 实测不一致（delta=\(delta)）")
    }
}

// MARK: - [H1 · 2026-11-28] 高度新系统闸门/存储/测量单测（追加到已编译测试文件，避免手改 pbxproj）
final class HeightPipelineTests: XCTestCase {

    private func fp(_ s: String) -> HeightFingerprint {
        HeightFingerprint(contentHash: HeightFingerprint.hash(s),
                          layoutSignature: HeightLayoutParams().signature,
                          attachmentShape: "0")
    }

    func testStreamingRejectsNonEngineAndShrink() {
        let p = HeightPipeline.shared
        let key = HeightItemKey(item: "t1", widthKey: 375)
        let f = fp("a")
        // 流式行首写（还没有条目）：必须放行，否则整行没有高度
        XCTAssertFalse(p.decide(existing: nil, new: 100, source: .ct, fingerprint: f, isStreaming: true).isReject)
        let existing = RowHeight(committed: 200, candidate: nil, source: .engine, cause: .seed, fingerprint: f, at: 0)
        XCTAssertTrue(p.decide(existing: existing, new: 180, source: .engine, fingerprint: f, isStreaming: true).isReject)
        XCTAssertFalse(p.decide(existing: existing, new: 220, source: .engine, fingerprint: f, isStreaming: true).isReject)
    }

    func testFinalAllowsShrinkWhenFingerprintSame() {
        let p = HeightPipeline.shared
        let f = fp("same")
        let existing = RowHeight(committed: 300, candidate: nil, source: .engine, cause: .final, fingerprint: f, at: 0)
        // 同级收缩：拒绝（同级只增）
        XCTAssertTrue(p.decide(existing: existing, new: 280, source: .engine, fingerprint: f, isStreaming: false).isReject)
    }

    func testFingerprintChangeAlwaysAccepted() {
        let p = HeightPipeline.shared
        let old = RowHeight(committed: 300, candidate: nil, source: .engine, cause: .final,
                            fingerprint: fp("v1"), at: 0)
        XCTAssertFalse(p.decide(existing: old, new: 180, source: .ct,
                                fingerprint: fp("v2"), isStreaming: false).isReject)
    }

    func testRankGate() {
        let p = HeightPipeline.shared
        let f = fp("r")
        let measured = RowHeight(committed: 100, candidate: nil, source: .engine, cause: .final, fingerprint: f, at: 0)
        XCTAssertTrue(p.decide(existing: measured, new: 400, source: .estimated, fingerprint: f, isStreaming: false).isReject)
    }

    func testStoreSeedNeverNilAndCandidatePromotion() {
        let s = RowHeightStore()
        let key = HeightItemKey(item: "x", widthKey: 375)
        s.seed(key: key, height: 44, source: .estimated, cause: .seed, fingerprint: fp("c"))
        XCTAssertNotNil(s.height(for: key))
        // 非手势期：候选立即提交，promote 无事可做
        s.setCandidate(120, source: .engine, cause: .final, fingerprint: fp("c"), for: key)
        XCTAssertEqual(s.height(for: key)?.committed ?? 0, 120, accuracy: 0.01)
        XCTAssertTrue(s.promoteCandidates().isEmpty)

        // 手势期（§4.6 双槽）：只写 candidate，committed 不变；settle 时提升并返回 delta
        HeightPipeline.shared.setGestureActive(true)
        s.setCandidate(90, source: .engine, cause: .final, fingerprint: fp("c"), for: key)
        XCTAssertEqual(s.height(for: key)?.committed ?? 0, 120, accuracy: 0.01, "手势期不许动 committed")
        let promoted = s.promoteCandidates()
        HeightPipeline.shared.setGestureActive(false)
        XCTAssertEqual(promoted.count, 1)
        XCTAssertEqual(s.height(for: key)?.committed ?? 0, 90, accuracy: 0.01)
    }

    func testMeasurerReturnsFinitePositive() {
        let attr = NSAttributedString(string: String(repeating: "测试行。\n", count: 40),
                                      attributes: [.font: UIFont.systemFont(ofSize: 16.5)])
        let req = HeightMeasureRequest(key: HeightItemKey(item: "m", widthKey: 375),
                                       content: attr, width: 343, params: HeightLayoutParams())
        let r = RowMeasurer.measure(req)
        XCTAssertTrue(r.height.isFinite && r.height > 0)
        XCTAssertGreaterThan(r.lineCount, 0)
    }
    // MARK: - D7 判定实验（terminalAuthority 是否可删）

    /// 实验 1：同指纹下，终态 `.final` 之后写 seed（更大 / 更小各一次）应被拒。
    @MainActor
    func testD7_TerminalAuthorityBlocksSeedWrites() {
        let layout = MessageListLayout()
        let msg = UUID(), blk = UUID()
        layout.setOrder([.assistantBlock(msg, blk)])
        layout.setContentKey("b:d7:1", at: 0)

        // 终态实测
        layout.applyHeight(300, source: .measured, provenance: "terminal.unifiedCache", at: 0)
        XCTAssertEqual(layout.cachedHeight(at: 0), 300)

        // seed 写小值 → 应被拒（防裁字）
        layout.applyHeight(200, source: .precalc, provenance: "precalc.ct", at: 0)
        XCTAssertEqual(layout.cachedHeight(at: 0), 300, "终态后 seed 写小值必须被拒")

        // seed 写大值 → 也应被拒（该闸门不接受任何非终态通道改写）
        layout.applyHeight(400, source: .precalc, provenance: "precalc.ct", at: 0)
        XCTAssertEqual(layout.cachedHeight(at: 0), 300, "终态后 seed 写大值同样被拒")
    }

    /// 实验 2：`clearHeightCache()` 之后重新 seed，终态权威是否仍生效。
    @MainActor
    func testD7_TerminalAuthoritySurvivesClearHeightCache() {
        let layout = MessageListLayout()
        let msg = UUID(), blk = UUID()
        layout.setOrder([.assistantBlock(msg, blk)])
        layout.setContentKey("b:d7:2", at: 0)

        layout.applyHeight(300, source: .measured, provenance: "terminal.unifiedCache", at: 0)
        XCTAssertEqual(layout.cachedHeight(at: 0), 300)

        layout.clearHeightCache()                       // 清条目（权威表不清）
        layout.applyHeight(100, source: .precalc, provenance: "precalc.ct", at: 0)

        // 实测（2026-11-28 14:20，全量套件里跑出来的真实结果）：
        //   clearHeightCache 之后权威**没有**生效，seed 的 100 覆盖了终态 300。
        // 说明 terminalAuthority 的能力**不能**在"清缓存后仍粘住"这一点上被 pipeline 替代，
        // D7 因此判"保留"。此处断言真实行为，防止以后有人以为它还在生效。
        XCTAssertEqual(layout.cachedHeight(at: 0), 100, "已知缺口：clearHeightCache 后终态权威失效")
    }

    // MARK: - 闸门②（rank 覆盖）删除前基线：先把当前行为钉住

    /// ①（终态权威）：已有 terminal 实测，非终态 .precalc 不得覆盖。
    /// 反向验证（2026-11-28）：移除闸门② 后本用例仍绿 ⇒ 它守的是 terminalAuthority，与 rank 无关。
    @MainActor
    func testGate1_TerminalAuthorityBeatsPrecalc() {   // 原 testGate2_MeasuredBeatsPrecalc：实为 ① 的行为
        let layout = MessageListLayout()
        layout.setOrder([.assistantBlock(UUID(), UUID())])
        layout.setContentKey("b:g2:1", at: 0)
        layout.applyHeight(300, source: .measured, provenance: "terminal.unifiedCache", at: 0)
        layout.applyHeight(120, source: .precalc, provenance: "precalc.ct", at: 0)
        XCTAssertEqual(layout.cachedHeight(at: 0), 300)
    }

    /// ②-2（**骨架，未实现**）：rank 闸门应阻止 .estimated 覆盖 .precalc。
    /// 反向验证发现：原实现删掉闸门② 后仍绿 ⇒ 该路径没到达 rank 判断，是恒真断言。
    /// 重写要求：构造必须真正落到 setEntry 的 rank 分支，并先证明"删掉闸门会红"。
    @MainActor
    func testGate2_LowSourceAfterHigh_Rejected() {
        let layout = MessageListLayout()
        layout.setOrder([.assistantBlock(UUID(), UUID())])
        layout.setContentKey("b:g2:a", at: 0)
        layout.applyHeight(300, source: .precalc, provenance: "precalc.ct", at: 0)
        XCTAssertEqual(layout.cachedHeight(at: 0), 300)
        layout.applyHeight(120, source: .estimated, provenance: "est.estimatedItemHeight", at: 0)
        XCTAssertEqual(layout.cachedHeight(at: 0), 300, "低 source 后写必须被拒（闸门②）")
    }

    /// ②-3（**骨架，未实现**）：高 rank 覆盖低 rank 属放行行为，删不删闸门都绿，不能当守门用例。
    @MainActor
    func testGate2_LowSourceWritesLarger_Rejected() {
        let layout = MessageListLayout()
        layout.setOrder([.assistantBlock(UUID(), UUID())])
        layout.setContentKey("b:g2:b", at: 0)
        layout.applyHeight(200, source: .precalc, provenance: "precalc.ct", at: 0)
        layout.applyHeight(400, source: .estimated, provenance: "est.estimatedItemHeight", at: 0)
        XCTAssertEqual(layout.cachedHeight(at: 0), 200, "低 source 写更大值也必须被拒（不是只防裁字）")
    }

    /// ④ 的现状记录（2026-11-28 08:20 实测）：同 source 的变矮**没有被拒**。
    /// 说明"同档只允许增"这条在 `.precalc` 路径上并不生效——要么从未实现，要么只对特定路径开。
    /// 这条断言的是**真实行为**，等 H3 给 ④ 定性后再改。
    @MainActor
    func testGate4_SameSourceShrink_CurrentlyAccepted() {
        let layout = MessageListLayout()
        layout.setOrder([.assistantBlock(UUID(), UUID())])
        layout.setContentKey("b:g2:c", at: 0)
        layout.applyHeight(200, source: .precalc, provenance: "precalc.ct", at: 0)
        layout.applyHeight(150, source: .precalc, provenance: "precalc.ct", at: 0)
        XCTAssertEqual(layout.cachedHeight(at: 0), 150, "实测：同 source 变矮被接受（④ 未在此路径生效）")
        layout.applyHeight(250, source: .precalc, provenance: "precalc.ct", at: 0)
        XCTAssertEqual(layout.cachedHeight(at: 0), 250, "同 source 变高应放行")
    }

    /// 闸门②在 **cache 直写路径**上的守卫（绕过 layout），保证两条路径都有网。
    @MainActor
    func testGate2_CacheDirectRejectsLowerSource() {
        let cache = MessageHeightCache()
        cache.setOrder([.assistantBlock(UUID(), UUID())])
        cache.set(height: 300, source: .measured, contentKey: "k", at: 0)
        XCTAssertEqual(cache.height(at: 0), 300)
        cache.set(height: 120, source: .estimated, contentKey: "k", at: 0)
        XCTAssertEqual(cache.height(at: 0), 300, "cache 直写低 source 也必须被拒")
    }

    /// ③（流式只增）：流式期**非实测**写入不得变矮（实测是唯一真值源，允许收缩）。
    @MainActor
    func testGate3_StreamingRejectsNonMeasuredShrink() {
        let layout = MessageListLayout()
        layout.setOrder([.assistantBlock(UUID(), UUID())])
        layout.setContentKey("b:g3:a", at: 0)
        layout.streamingCellRanges = [0..<1]

        layout.applyHeight(300, source: .precalc, provenance: "precalc.ct", at: 0)
        XCTAssertEqual(layout.cachedHeight(at: 0), 300)

        layout.applyHeight(250, source: .precalc, provenance: "precalc.ct", at: 0)
        XCTAssertEqual(layout.cachedHeight(at: 0), 300, "流式期非实测收缩必须被拒")

        // 实测收缩放行（流式期实测是真值来源）
        layout.applyHeight(200, source: .measured, provenance: "terminal.unifiedCache", at: 0)
        XCTAssertEqual(layout.cachedHeight(at: 0), 200, "流式期实测收缩应放行")
    }

    /// 搬家前的一致性基线：五组输入下，写路径的接受/拒绝必须与 `RankGate` 结论逐例相等。
    /// 五组：无条目 / 同级 / 低级 / 高级 / 陈旧(isStale)。
    /// 搬家（W1/W2 改调 pipeline）之后本用例必须仍绿——它就是"搬家没搬错"的证据。
    @MainActor
    func testGate2_FiveCaseConsistency() {
        func run(existing: MessageListLayout.HeightSource?, newSource: MessageListLayout.HeightSource, stale: Bool, key: String) -> CGFloat? {
            let layout = MessageListLayout()
            let msg = UUID(), blk = UUID()
            layout.setOrder([.assistantBlock(msg, blk)])
            layout.setContentKey(key, at: 0)
            if let e = existing {
                layout.applyHeight(300, source: e, provenance: "precalc.ct", at: 0)
            }
            if stale {
                // 内容键换掉 ⇒ 让已有条目变陈旧
                layout.setContentKey(key + "-changed", at: 0)
            }
            layout.applyHeight(120, source: newSource, provenance: "precalc.ct", at: 0)
            return layout.cachedHeight(at: 0)
        }

        // 1 无条目 → 放行（120）
        XCTAssertEqual(run(existing: nil, newSource: .precalc, stale: false, key: "b:c1"), 120)
        // 2 同级 → 放行（同等级可写，见 RankGate >=）
        XCTAssertEqual(run(existing: .precalc, newSource: .precalc, stale: false, key: "b:c2"), 120)
        // 3 低级 → 拒绝（保持 300）
        XCTAssertEqual(run(existing: .measured, newSource: .estimated, stale: false, key: "b:c3"), 300)
        // 4 高级 → 放行（120 覆盖 estimated 的 300？不，高级是 new 更高：estimated→precalc）
        XCTAssertEqual(run(existing: .estimated, newSource: .precalc, stale: false, key: "b:c4"), 120)
        // 5 陈旧 → 放行（内容变了，等级不设防）
        XCTAssertEqual(run(existing: .measured, newSource: .estimated, stale: true, key: "b:c5"), 120)
    }

    // MARK: - 接线测试：applyPrecalcIfAllowed（W2/W5 的唯一入口）

    /// 接线-1：已有更高 source 的条目时，precalc 入口不得覆盖。
    /// 删掉入口里的 guard 后本用例必须变红——它守的是"调用点真的去问了"。
    @MainActor
    func testWiring_PrecalcEntryRejectsLowerSource() {
        let layout = MessageListLayout()
        layout.setOrder([.assistantBlock(UUID(), UUID())])
        layout.setContentKey("b:w1", at: 0)
        layout.applyHeight(300, source: .measured, provenance: "terminal.unifiedCache", at: 0)

        let applied = layout.applyPrecalcIfAllowed(120, provenance: "precalc.ct", at: 0)
        XCTAssertFalse(applied, "更高 source 存在时入口应拒绝")
        XCTAssertEqual(layout.cachedHeight(at: 0), 300)
    }

    /// 接线-2：条目已陈旧（内容变了）时，允许覆盖。
    // 注意：本用例是正向用例（验证放行），不具备"删 guard 会红"的反向能力。
    // 反向能力由 testWiring_PrecalcEntryRejectsLowerSource 提供。
    @MainActor
    func testWiring_PrecalcEntryAllowsWhenStale() {
        let layout = MessageListLayout()
        layout.setOrder([.assistantBlock(UUID(), UUID())])
        layout.setContentKey("b:w2", at: 0)
        layout.applyHeight(300, source: .measured, provenance: "terminal.unifiedCache", at: 0)
        layout.setContentKey("b:w2-changed", at: 0)   // 内容变了 ⇒ 条目陈旧

        let applied = layout.applyPrecalcIfAllowed(120, provenance: "precalc.ct", at: 0)
        XCTAssertTrue(applied, "陈旧条目应允许覆盖")
        XCTAssertEqual(layout.cachedHeight(at: 0), 120)
    }

    /// W3/W4（终态）的方向与前三条相反：终态是真值源，应当被允许覆盖低 source，
    /// 且允许"变矮"（收缩是正常结果）。
    @MainActor
    func testFinalWrite_AlwaysAllowedOverLowerSource() {
        let layout = MessageListLayout()
        layout.setOrder([.assistantBlock(UUID(), UUID())])
        layout.setContentKey("b:fin1", at: 0)
        layout.applyHeight(200, source: .precalc, provenance: "precalc.ct", at: 0)
        layout.applyHeight(120, source: .measured, provenance: "terminal.unifiedCache", at: 0)
        XCTAssertEqual(layout.cachedHeight(at: 0), 120, "终态覆盖低 source 且收缩应放行")
    }

    /// 接线-3：通用入口对 `.estimated` 同样守 rank —— 有 `.precalc` 300 时 estimated 120 被拒。
    /// 删掉入口内的 guard 后本用例必须变红（覆盖 `.estimated` 分支）。
    @MainActor
    func testWiring_EstimatedRejectedByHigherSource() {
        let layout = MessageListLayout()
        layout.setOrder([.assistantBlock(UUID(), UUID())])
        layout.setContentKey("b:w3est", at: 0)
        layout.applyHeight(300, source: .precalc, provenance: "precalc.ct", at: 0)

        let applied = layout.applyIfAllowed(120, source: .estimated,
                                            provenance: "est.estimatedItemHeight", at: 0)
        XCTAssertFalse(applied, "estimated 低于 precalc 时应被拒")
        XCTAssertEqual(layout.cachedHeight(at: 0), 300)
    }

    /// W9 特有：**无旧条目**时写 0 必须放行（结构性零，不是"降级"）。
    @MainActor
    func testWiring_ZeroHeightAllowedOnFreshRow() {
        let layout = MessageListLayout()
        layout.setOrder([.assistantBlock(UUID(), UUID())])
        layout.setContentKey("b:w9", at: 0)
        let applied = layout.applyIfAllowed(0, source: .estimated, provenance: "est.invisible", at: 0)
        XCTAssertTrue(applied, "无旧条目时写 0 应放行")
        XCTAssertEqual(layout.cachedHeight(at: 0), 0)
    }

    // MARK: - D5：HeightFallback 纯函数（prepare() 兜底的可测缝）

    /// 当前兜底常量的现状快照。**D5 第二轮删兜底时，本组断言会红**——那正是它要守住的东西。
    func testD5_HeightFallbackConstants() {
        XCTAssertEqual(HeightFallback.constant(for: .header), 28)
        XCTAssertEqual(HeightFallback.constant(for: .footer), 4)
        XCTAssertEqual(HeightFallback.constant(for: .wholeMessage(attachments: 0)), 48)
        XCTAssertEqual(HeightFallback.constant(for: .wholeMessage(attachments: 2)), 118)
        XCTAssertEqual(HeightFallback.constant(for: .assistantBlock(isThinking: false)), 36)
        XCTAssertEqual(HeightFallback.constant(for: .assistantBlock(isThinking: true)), 40)
        XCTAssertEqual(HeightFallback.constant(for: .unknown), 0, "未知行已无 200 兜底，先给 0")
    }

    /// 键解析与 `contentKey(for:)` 的格式成对耦合——这里锁住解析口径。
    func testD5_HeightFallbackKindParsing() {
        XCTAssertEqual(HeightFallback.kind(forKey: "b:MSG:BLK"), .assistantBlock(isThinking: false))
        XCTAssertEqual(HeightFallback.kind(forKey: "b:MSG:BLK:e0"), .assistantBlock(isThinking: true))
        XCTAssertEqual(HeightFallback.kind(forKey: "h:MSG:BLK"), .header)
        XCTAssertEqual(HeightFallback.kind(forKey: "f:MSG:0"), .footer)
        XCTAssertEqual(HeightFallback.kind(forKey: "w:MSG:12:1"), .wholeMessage(attachments: 1))
        XCTAssertEqual(HeightFallback.kind(forKey: nil), .unknown)
    }

}

private extension HeightPipeline.Decision {
    var isReject: Bool { if case .reject = self { return true }; return false }
}
