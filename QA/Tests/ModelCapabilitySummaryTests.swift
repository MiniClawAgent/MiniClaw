import XCTest
@testable import MiniClaw

/// [S195] 模型选项能力图标状态：输入+输出=both(绿)，仅输入或仅输出=single(黄)，不支持=不生成。
final class ModelCapabilitySummaryTests: XCTestCase {
    private func blank() -> ModelConfig {
        var m = ModelConfig()
        m.inputText = false; m.outputText = false
        m.inputImage = false; m.outputImage = false
        m.inputAudio = false; m.outputAudio = false
        m.inputVideo = false
        return m
    }

    func testTextImageAudioVideoDirectionalStates() {
        var m = blank()
        m.inputText = true; m.outputText = true      // both → 绿
        m.inputImage = true                          // only input → 黄
        m.inputAudio = true                          // only input → 黄
        m.inputVideo = true                          // only input (ModelConfig has no outputVideo) → 黄
        let badges = ModelCapabilitySummary.badges(for: m)
        XCTAssertEqual(badges, [
            ModelCapabilityBadge(kind: .text, level: .both),
            ModelCapabilityBadge(kind: .image, level: .single),
            ModelCapabilityBadge(kind: .audio, level: .single),
            ModelCapabilityBadge(kind: .video, level: .single),
        ])
    }

    func testSpeechRecognitionAndSynthesisCapabilities() {
        var asr = blank()
        asr.inputAudio = true; asr.outputText = true
        let asrKinds = ModelCapabilitySummary.badges(for: asr).map(\.kind)
        XCTAssertTrue(asrKinds.contains(.speechRecognition))
        XCTAssertFalse(asrKinds.contains(.speechSynthesis))

        var tts = blank()
        tts.inputText = true; tts.outputAudio = true
        let ttsKinds = ModelCapabilitySummary.badges(for: tts).map(\.kind)
        XCTAssertTrue(ttsKinds.contains(.speechSynthesis))
        XCTAssertFalse(ttsKinds.contains(.speechRecognition))
    }

    // MARK: [S234] 文档输入 / 视频输出能力

    func testDocumentInputAndVideoOutputCapabilities() {
        var m = blank()
        m.inputDocument = true
        m.outputText = true
        let docBadges = ModelCapabilitySummary.badges(for: m)
        XCTAssertEqual(docBadges.first(where: { $0.kind == .document })?.level, .single)

        m = blank()
        m.inputVideo = true
        m.outputVideo = true
        m.outputText = true
        let videoBadge = ModelCapabilitySummary.badges(for: m).first(where: { $0.kind == .video })
        XCTAssertEqual(videoBadge?.level, .both, "有视频输入+视频输出时视频能力图标应为绿色")
        XCTAssertFalse(ModelCapabilitySummary.badges(for: m).map(\.kind).contains(.document))
    }

    func testUnsupportedCapabilitiesAreHidden() {
        XCTAssertTrue(ModelCapabilitySummary.badges(for: blank()).isEmpty)
    }
}
