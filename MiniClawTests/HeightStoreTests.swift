import XCTest
@testable import MiniClaw

/// 高度存储 / 生产者 / 对账的不变式。
///
/// 这组测试守的不是"实现细节"，而是重构要根治的四条病：
///  I1 低等级不得覆盖高等级（旧 `setEntry` 的"低不覆盖高"是对的，必须保住）；
///  I2 measured 必须能覆盖任何来源（否则错一次永远错）；
///  I3 `invalidate` 是**真删除**，不是降级（降级条目仍会被读成真值）；
///  I4 指纹不同 = 不同条目（字号/宽度变了，旧高度不可复用）。
@MainActor
final class HeightStoreTests: XCTestCase {

    private func fingerprint(font: String = "17", width: Int = 370) -> HeightFingerprint {
        HeightFingerprint(contentKey: "b:abc", width: width, fontSignature: font, rendererVersion: 1)
    }

    private func plan(_ h: CGFloat, _ source: HeightSource,
                      provisional: Bool = false,
                      font: String = "17",
                      width: Int = 370) -> HeightPlan {
        HeightPlan(fingerprint: fingerprint(font: font, width: width),
                   height: h, source: source, provisional: provisional)
    }

    // MARK: - I2：measured 覆盖任何来源

    func testMeasuredOverridesEstimated() {
        let store = HeightStore()
        let item = AnyHashable("item-1")
        store.commit(plan(200, .estimated), for: item)
        XCTAssertEqual(store.plan(for: item, fingerprint: fingerprint())?.height, 200)

        store.commit(plan(137.5, .measured), for: item)
        let got = store.plan(for: item, fingerprint: fingerprint())
        XCTAssertEqual(got?.height, 137.5, "实测必须能覆盖估算")
        XCTAssertEqual(got?.source, HeightSource.measured)
    }

    func testMeasuredOverridesAuthored() {
        let store = HeightStore()
        let item = AnyHashable("item-2")
        store.commit(plan(36, .authored), for: item)
        store.recordMeasured(item: item, fingerprint: fingerprint(), height: 35.5)
        XCTAssertEqual(store.plan(for: item, fingerprint: fingerprint())?.height, 35.5,
                       "声明高度也可以被实测纠正（字体/动态字号会改变真实高度）")
    }

    // MARK: - I1：低等级不得覆盖高等级

    func testEstimatedCannotOverrideMeasured() {
        let store = HeightStore()
        let item = AnyHashable("item-3")
        store.commit(plan(120, .measured), for: item)
        store.commit(plan(999, .estimated), for: item)

        XCTAssertEqual(store.plan(for: item, fingerprint: fingerprint())?.height, 120,
                       "估算不得覆盖实测")
        XCTAssertEqual(store.plan(for: item, fingerprint: fingerprint())?.source, .measured)
        XCTAssertEqual(store.rejectedCommitCount, 1, "被拒绝要计数，便于诊断")
    }

    func testPrecalcCannotOverrideAuthored() {
        let store = HeightStore()
        let item = AnyHashable("item-4")
        store.commit(plan(36, .authored), for: item)
        store.commit(plan(70, .precalc), for: item)
        XCTAssertEqual(store.plan(for: item, fingerprint: fingerprint())?.height, 36)
    }

    func testSameRankRefreshAllowed() {
        let store = HeightStore()
        let item = AnyHashable("item-5")
        store.commit(plan(100, .precalc), for: item)
        store.commit(plan(104, .precalc), for: item)
        XCTAssertEqual(store.plan(for: item, fingerprint: fingerprint())?.height, 104,
                       "同级新值是对同一来源的刷新，必须接受")
    }

    // MARK: - I3：invalidate = 真删除

    func testInvalidateRemovesAllPlansForItem() {
        let store = HeightStore()
        let item = AnyHashable("item-6")
        store.commit(plan(120, .measured), for: item)
        store.commit(plan(90, .precalc, font: "20"), for: item)
        XCTAssertEqual(store.planCount(for: item), 2)

        store.invalidate(item: item)

        XCTAssertNil(store.plan(for: item, fingerprint: fingerprint()), "失效后必须查不到")
        XCTAssertNil(store.plan(for: item, fingerprint: fingerprint(font: "20")),
                     "该 item 的**所有**指纹一起失效")
        XCTAssertEqual(store.planCount(for: item), 0)
        XCTAssertFalse(store.hasPlan(for: item))
    }

    func testInvalidateDoesNotAffectOtherItems() {
        let store = HeightStore()
        let a = AnyHashable("item-7a")
        let b = AnyHashable("item-7b")
        store.commit(plan(120, .measured), for: a)
        store.commit(plan(80, .measured), for: b)

        store.invalidate(item: a)

        XCTAssertNil(store.plan(for: a, fingerprint: fingerprint()))
        XCTAssertEqual(store.plan(for: b, fingerprint: fingerprint())?.height, 80)
    }

    // MARK: - I4：指纹不同 = 不同条目

    func testDifferentFontSignatureIsDifferentEntry() {
        let store = HeightStore()
        let item = AnyHashable("item-8")
        store.commit(plan(120, .measured, font: "17"), for: item)

        XCTAssertNil(store.plan(for: item, fingerprint: fingerprint(font: "22")),
                     "字号口径变了就是另一份高度，不许复用")

        store.commit(plan(158, .measured, font: "22"), for: item)
        XCTAssertEqual(store.plan(for: item, fingerprint: fingerprint(font: "22"))?.height, 158)
        XCTAssertEqual(store.plan(for: item, fingerprint: fingerprint(font: "17"))?.height, 120,
                       "两个口径各自独立")
    }

    func testDifferentWidthIsDifferentEntry() {
        let store = HeightStore()
        let item = AnyHashable("item-9")
        store.commit(plan(120, .measured, width: 370), for: item)
        XCTAssertNil(store.plan(for: item, fingerprint: fingerprint(width: 402)))
    }

    // MARK: - 临时值（provisional）规则

    func testProvisionalPlanCanBeReplacedBySameRank() {
        let store = HeightStore()
        let item = AnyHashable("item-10")
        store.commit(plan(60, .engine, provisional: true), for: item)
        store.commit(plan(95, .engine), for: item)

        let got = store.plan(for: item, fingerprint: fingerprint())
        XCTAssertEqual(got?.height, 95, "流式临时值必须能被同级的终态值覆盖")
        XCTAssertEqual(got?.provisional, false, "终态值不再是临时值")
    }

    func testProvisionalMeasuredIsOverwritableByNewMeasured() {
        let store = HeightStore()
        let item = AnyHashable("item-11")
        store.commit(HeightPlan(fingerprint: fingerprint(), height: 60,
                                source: .measured, provisional: true), for: item)
        store.commit(plan(100, .measured), for: item)
        XCTAssertEqual(store.plan(for: item, fingerprint: fingerprint())?.height, 100)
    }

    func testProvisionalDoesNotLetLowerRankOverride() {
        let store = HeightStore()
        let item = AnyHashable("item-12")
        store.commit(plan(60, .measured, provisional: true), for: item)
        store.commit(plan(300, .estimated), for: item)
        XCTAssertEqual(store.plan(for: item, fingerprint: fingerprint())?.height, 60,
                       "provisional 只是允许被覆盖，不改变等级闸门")
    }

    func testClearAll() {
        let store = HeightStore()
        store.commit(plan(120, .measured), for: AnyHashable("x"))
        store.clearAll()
        XCTAssertEqual(store.snapshot().count, 0)
        XCTAssertEqual(store.rejectedCommitCount, 0)
    }
}

/// 生产者 / 对账的不变式。
final class HeightServiceTests: XCTestCase {

    private func ctx(_ kind: HeightRowKind,
                     width: CGFloat = 370,
                     expanded: Bool = false,
                     streaming: Bool = false,
                     body: String? = nil,
                     contentKey: String = "k1") -> HeightProducerContext {
        HeightProducerContext(contentKey: contentKey,
                              width: width,
                              fontSignature: "17",
                              rowKind: kind,
                              isThinkingExpanded: expanded,
                              isStreaming: streaming,
                              bodyText: body)
    }

    // MARK: - 硬约束：文字行不许估算

    func testTextProducerNeverProducesHeight() {
        let producer = TextHeightProducer()
        let c = ctx(.text, body: "一段会被渲染成三行的正文……")
        XCTAssertNil(producer.plan(for: c), "文字行必须留给实测，禁止估算兜底")
        XCTAssertNil(HeightProducerRegistry.plan(for: c))
    }

    func testMeasurementOnlyKindsProduceNothing() {
        for kind in [HeightRowKind.userBubble, .assistantHeader, .media, .math, .unknown] {
            XCTAssertNil(HeightProducerRegistry.plan(for: ctx(kind)),
                         "\(kind) 只能由实测提供高度")
        }
    }

    // MARK: - authored

    func testAuthoredHeightsMatchViewConstants() {
        XCTAssertEqual(HeightProducerRegistry.plan(for: ctx(.toolBadge))?.height,
                       BlockStyle.toolBadgeHeight)
        XCTAssertEqual(HeightProducerRegistry.plan(for: ctx(.file))?.height,
                       BlockStyle.fileRowHeight)
        XCTAssertEqual(HeightProducerRegistry.plan(for: ctx(.assistantFooter))?.height,
                       BlockStyle.assistantFooterHeight)
        XCTAssertEqual(HeightProducerRegistry.plan(for: ctx(.toolBadge))?.source, HeightSource.authored)
    }

    // MARK: - thinking engine

    func testThinkingCollapsedIsHeaderOnly() {
        let p = HeightProducerRegistry.plan(for: ctx(.thinking, expanded: false))
        XCTAssertEqual(p?.height, BlockStyle.thinkingHeaderHeight)
        XCTAssertEqual(p?.source, HeightSource.engine)
    }

    func testThinkingExpandedWithoutWidthProducesNothing() {
        let p = HeightProducerRegistry.plan(for: ctx(.thinking, width: 0, expanded: true, body: "很长"))
        XCTAssertNil(p, "没有内容宽就不许猜行数")
    }

    func testThinkingExpandedIsCappedAtMaxBodyHeight() {
        let long = String(repeating: "思考内容", count: 800)
        let p = HeightProducerRegistry.plan(for: ctx(.thinking, expanded: true, body: long))
        XCTAssertEqual(p?.height, BlockStyle.thinkingHeaderHeight + BlockStyle.thinkingMaxBodyHeight)
    }

    func testThinkingExpandedStreamingIsProvisional() {
        let p = HeightProducerRegistry.plan(for: ctx(.thinking, expanded: true,
                                                    streaming: true, body: "一点内容"))
        XCTAssertEqual(p?.provisional, true)
    }

    func testThinkingExpandStateChangesFingerprint() {
        let collapsed = ctx(.thinking, expanded: false)
        let expanded = ctx(.thinking, expanded: true)
        XCTAssertNotEqual(collapsed.fingerprint, expanded.fingerprint,
                          "展开态必须换指纹，否则折叠高度会污染展开态（历史裁切 bug）")
    }

    // MARK: - 对账

    private func plan(_ h: CGFloat, source: HeightSource = .engine,
                      provisional: Bool = false) -> HeightPlan {
        HeightPlan(fingerprint: HeightFingerprint(contentKey: "k", width: 370,
                                                  fontSignature: "17", rendererVersion: 1),
                   height: h, source: source, provisional: provisional)
    }

    func testReconcileWithinToleranceDoesNotCommit() {
        let r = HeightReconciler.reconcile(item: AnyHashable("i"), plan: plan(100), rendered: 100.6)
        XCTAssertFalse(r.shouldCommit)
        XCTAssertEqual(r.delta, 0.6, accuracy: 0.0001)
    }

    func testReconcileBeyondToleranceCommits() {
        let r = HeightReconciler.reconcile(item: AnyHashable("i"), plan: plan(100), rendered: 112)
        XCTAssertTrue(r.shouldCommit)
        XCTAssertEqual(r.delta, 12, accuracy: 0.0001)
    }

    func testReconcileProvisionalAlwaysCommits() {
        let r = HeightReconciler.reconcile(item: AnyHashable("i"),
                                           plan: plan(100, provisional: true), rendered: 100)
        XCTAssertTrue(r.shouldCommit, "临时值即使数值一致也要升级成实测")
    }

    func testReconcileToleranceIsConfigurable() {
        let r = HeightReconciler.reconcile(item: AnyHashable("i"), plan: plan(100),
                                           rendered: 103, tolerance: 4)
        XCTAssertFalse(r.shouldCommit)
    }

    func testReconcileThreeArgFormUsesFingerprintAsIdentity() {
        let p = plan(100)
        let r = HeightReconciler.reconcile(plan: p, rendered: 120)
        XCTAssertEqual(r.item, AnyHashable(p.fingerprint))
        XCTAssertTrue(r.shouldCommit)
    }
}