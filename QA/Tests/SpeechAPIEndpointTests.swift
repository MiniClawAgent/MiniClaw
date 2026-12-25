import XCTest
@testable import MiniClaw

/// [S190] 语音 API 适配分流：DeepSeek 走通用 tools 端点，其它 OpenAI 兼容走 audio 端点。
final class SpeechAPIEndpointTests: XCTestCase {
    private func endpoint(_ provider: ProviderType, _ base: String) -> SpeechModelEndpoint {
        SpeechModelEndpoint(providerType: provider, baseURL: base, apiKey: "k",
                            modelId: "m", customHeaders: [:], azureEnabled: false)
    }

    func testDeepSeekUsesToolsEndpoints() {
        let deepSeek = endpoint(.deepSeek, "https://api.deepseek.com")
        XCTAssertTrue(deepSeek.usesDeepSeekToolsAPI)
        XCTAssertEqual(SpeechAPIClient.transcriptionPath(for: deepSeek), "v1/tools/asr")
        XCTAssertEqual(SpeechAPIClient.speechPath(for: deepSeek), "v1/tools/tts")
        XCTAssertEqual(deepSeek.url(SpeechAPIClient.speechPath(for: deepSeek))?.absoluteString,
                       "https://api.deepseek.com/v1/tools/tts")
    }

    func testTranscribeModelIdIsHeuristicallyPureASR() {
        var m = ModelConfig()
        m.modelId = "gpt-4o-transcribe"
        BuiltinModelInfo.applyVoiceModelHeuristic(modelId: m.modelId, to: &m)
        XCTAssertTrue(m.inputAudio)
        XCTAssertTrue(m.outputText)
        XCTAssertFalse(m.inputText)
    }

    func testOpenAICompatibleUsesAudioEndpoints() {
        let openAI = endpoint(.openai, "https://api.openai.com")
        XCTAssertFalse(openAI.usesDeepSeekToolsAPI)
        XCTAssertEqual(SpeechAPIClient.transcriptionPath(for: openAI), "v1/audio/transcriptions")
        XCTAssertEqual(SpeechAPIClient.speechPath(for: openAI), "v1/audio/speech")
        XCTAssertEqual(openAI.url(SpeechAPIClient.transcriptionPath(for: openAI))?.absoluteString,
                       "https://api.openai.com/v1/audio/transcriptions")
    }
}
