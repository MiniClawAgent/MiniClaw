import XCTest
@testable import MiniClaw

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
        XCTAssertEqual(p.decide(existing: nil, new: 100, source: .precalc, fingerprint: f, isStreaming: true).isReject, true)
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
        XCTAssertFalse(p.decide(existing: old, new: 180, source: .precalc,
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
        s.setCandidate(120, source: .engine, cause: .final, fingerprint: fp("c"), for: key)
        let promoted = s.promoteCandidates()
        XCTAssertEqual(s.height(for: key)?.committed ?? 0, 120, accuracy: 0.01)
        XCTAssertEqual(promoted.count, 1)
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
}

private extension HeightPipeline.Decision {
    var isReject: Bool { if case .reject = self { return true }; return false }
}
