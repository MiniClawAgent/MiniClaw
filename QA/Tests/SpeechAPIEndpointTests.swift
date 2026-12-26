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


/// [S235] 语音输出页参数换算：UI 语速倍率映射到 AVSpeechUtterance rate，auto 语言交给系统。
final class SpeechOutputOptionsTests: XCTestCase {
    func testRateMultiplierMapsToAppleRateAndClamps() {
        XCTAssertEqual(SpeechOutputOptions.appleSpeechRate(1.0), 0.5, accuracy: 0.0001)
        XCTAssertEqual(SpeechOutputOptions.appleSpeechRate(0.5), 0.25, accuracy: 0.0001)
        XCTAssertEqual(SpeechOutputOptions.appleSpeechRate(1.5), 0.75, accuracy: 0.0001)
        XCTAssertEqual(SpeechOutputOptions.appleSpeechRate(0.0), 0.25, accuracy: 0.0001)
        XCTAssertEqual(SpeechOutputOptions.appleSpeechRate(9.0), 0.75, accuracy: 0.0001)
    }

    func testSpeechOutputTemplateTextUsesFallbackWhenInputBlank() {
        XCTAssertEqual(SpeechOutputTemplatePolicy.playbackText(" 自定义内容 "), "自定义内容")
        XCTAssertEqual(SpeechOutputTemplatePolicy.playbackText(""), SpeechOutputTemplatePolicy.defaultText)
        XCTAssertEqual(SpeechOutputTemplatePolicy.playbackText("  \n "), SpeechOutputTemplatePolicy.defaultText)
        XCTAssertEqual(SpeechOutputTemplatePolicy.defaultText, "你好，我是MiniClaw你的智能助手。")
    }

    func testSystemVoiceLanguageFilterUsesBaseLanguageCode() {
        let voices = [
            SpeechSystemVoiceOption(id: "zh-cn", title: "zh-CN", language: "zh-CN"),
            SpeechSystemVoiceOption(id: "zh-tw", title: "zh-TW", language: "zh-TW"),
            SpeechSystemVoiceOption(id: "en-us", title: "en-US", language: "en-US"),
            SpeechSystemVoiceOption(id: "ja-jp", title: "ja-JP", language: "ja-JP"),
        ]
        XCTAssertEqual(SpeechOutputOptions.filterSystemVoices(voices, languagePreference: "zh-CN").map(\.id),
                       ["zh-cn", "zh-tw"])
        XCTAssertEqual(SpeechOutputOptions.filterSystemVoices(voices, languagePreference: "en-US").map(\.id),
                       ["en-us"])
        XCTAssertEqual(SpeechOutputOptions.systemVoiceLanguageBase("zh-Hans-CN"), "zh")
        XCTAssertEqual(SpeechOutputOptions.systemVoiceLanguageBase("en_GB"), "en")
    }

    func testSystemVoiceLanguageFilterDefaultsOn() {
        XCTAssertTrue(SpeechSettings().filtersSystemVoicesByLanguage)
        var settings = SpeechSettings()
        settings.filterSystemVoicesByLanguage = false
        XCTAssertFalse(settings.filtersSystemVoicesByLanguage)
    }

    func testSystemPitchVolumeDelayClampAndWAVWrapper() {
        XCTAssertEqual(SpeechOutputOptions.normalizedPitch(0.1), 0.5)
        XCTAssertEqual(SpeechOutputOptions.normalizedPitch(9), 2.0)
        XCTAssertEqual(SpeechOutputOptions.normalizedVolume(-1), 0.0)
        XCTAssertEqual(SpeechOutputOptions.normalizedVolume(2), 1.0)
        XCTAssertEqual(SpeechOutputOptions.normalizedDelay(3), 2.0)
        let wav = SpeechOutputOptions.wrapPCM16MonoAsWAV(Data([1, 2, 3, 4]))
        XCTAssertEqual(wav.count, 48)
        XCTAssertEqual(String(data: wav.prefix(4), encoding: .ascii), "RIFF")
        XCTAssertEqual(String(data: wav.subdata(in: 8..<12), encoding: .ascii), "WAVE")
        XCTAssertEqual(wav[24], 0xC0)
        XCTAssertEqual(wav[25], 0x5D) // 24000 = 0x5DC0 little-endian
        XCTAssertEqual(wav[40], 4)
        XCTAssertEqual(Array(wav.suffix(4)), [1, 2, 3, 4])
    }

    func testLanguageAutoMapsToSystemVoice() {
        XCTAssertNil(SpeechOutputOptions.appleLanguage("auto"))
        XCTAssertNil(SpeechOutputOptions.appleLanguage(""))
        XCTAssertEqual(SpeechOutputOptions.appleLanguage("zh-CN"), "zh-CN")
        XCTAssertEqual(SpeechOutputOptions.appleLanguage("en-US"), "en-US")
    }
}


/// [S236] 语音输出选项对照 OpenAI / DeepSeek 语音合成文档。
final class SpeechTTSSynthesisOptionsTests: XCTestCase {
    private func endpoint(_ type: ProviderType, _ model: String) -> SpeechModelEndpoint {
        SpeechModelEndpoint(providerType: type, baseURL: "https://api.example.com", apiKey: "k",
                            modelId: model, customHeaders: [:], azureEnabled: false)
    }

    func testDeepSeekSpeechPayloadFollowsDoc() {
        let p = SpeechAPIClient.speechPayload(
            text: " 你好 ",
            endpoint: endpoint(.deepSeek, "deepseek-chat"),
            options: SpeechSynthesisOptions(voice: "tide", speed: 4.0, instructions: "x", filterMarkdown: false)
        )
        XCTAssertEqual(p["text"] as? String, "你好")
        XCTAssertEqual(p["voice_id"] as? String, "tide")
        XCTAssertEqual(p["format"] as? String, "wav")
        XCTAssertEqual(p["filter_markdown"] as? Bool, false)
        XCTAssertNil(p["speed"])
        XCTAssertNil(p["instructions"])
    }

    func testOpenAISpeechPayloadFollowsDoc() {
        let p = SpeechAPIClient.speechPayload(
            text: "hello",
            endpoint: endpoint(.openai, "gpt-4o-mini-tts"),
            options: SpeechSynthesisOptions(voice: "coral", speed: 2.0, instructions: " cheerful ", filterMarkdown: true)
        )
        XCTAssertEqual(p["model"] as? String, "gpt-4o-mini-tts")
        XCTAssertEqual(p["input"] as? String, "hello")
        XCTAssertEqual(p["voice"] as? String, "coral")
        XCTAssertEqual(p["response_format"] as? String, "wav")
        XCTAssertEqual(p["speed"] as? Double, 2.0)
        XCTAssertEqual(p["instructions"] as? String, "cheerful")

        let tts1 = SpeechAPIClient.speechPayload(
            text: "hello", endpoint: endpoint(.openai, "tts-1"),
            options: SpeechSynthesisOptions(instructions: "cheerful")
        )
        XCTAssertNil(tts1["instructions"], "tts-1/tts-1-hd 不支持 instructions")
    }

    func testOutputFormatsFollowEndpointAndPayload() {
        let ds = endpoint(.deepSeek, "deepseek-chat")
        let oa = endpoint(.openai, "gpt-4o-mini-tts")
        XCTAssertEqual(SpeechTTSVoiceCatalog.formats(for: ds), ["wav", "pcm"])
        XCTAssertEqual(SpeechTTSVoiceCatalog.effectiveFormat(stored: "mp3", endpoint: ds), "wav")
        XCTAssertEqual(SpeechTTSVoiceCatalog.effectiveFormat(stored: "mp3", endpoint: oa), "mp3")
        let p = SpeechAPIClient.speechPayload(text: "hi", endpoint: oa,
            options: SpeechSynthesisOptions(format: "mp3"))
        XCTAssertEqual(p["response_format"] as? String, "mp3")
        let dsP = SpeechAPIClient.speechPayload(text: "hi", endpoint: ds,
            options: SpeechSynthesisOptions(format: "pcm"))
        XCTAssertEqual(dsP["format"] as? String, "pcm")
    }

    func testVoiceCatalogAndSpeedClamp() {
        let ds = endpoint(.deepSeek, "deepseek-chat")
        let oa = endpoint(.openai, "gpt-4o-mini-tts")
        XCTAssertEqual(SpeechTTSVoiceCatalog.voices(for: ds).map(\.id), ["stella", "tide"])
        XCTAssertTrue(SpeechTTSVoiceCatalog.voices(for: oa).map(\.id).contains("alloy"))
        XCTAssertEqual(SpeechTTSVoiceCatalog.effectiveVoice(stored: "tide", endpoint: ds), "tide")
        XCTAssertEqual(SpeechTTSVoiceCatalog.effectiveVoice(stored: "alloy", endpoint: ds), "stella")
        XCTAssertEqual(SpeechTTSVoiceCatalog.normalizedSpeed(0.1), 0.25)
        XCTAssertEqual(SpeechTTSVoiceCatalog.normalizedSpeed(9.0), 4.0)
        XCTAssertEqual(SpeechTTSVoiceCatalog.normalizedSpeed(1.0), 1.0)
    }
}

/// [S236] 自动朗读只在正常完成的 assistant 回复上触发。
final class AutoReadReplyPolicyTests: XCTestCase {
    func testAutoReadUsesFinalReplyText() {
        let m = ChatMessage(role: .assistant, content: "过程叙述\n最终正文")
        m.previewText = " 最终正文 "
        XCTAssertEqual(AutoReadReplyPolicy.readableText(from: m), "最终正文")
        m.previewText = "   "
        XCTAssertEqual(AutoReadReplyPolicy.readableText(from: m), "过程叙述\n最终正文")
        let empty = ChatMessage(role: .assistant, content: "  ")
        XCTAssertNil(AutoReadReplyPolicy.readableText(from: empty))
    }

    func testAutoReadRejectsNonNormalReplies() {
        let stopped = ChatMessage(role: .assistant, content: "x")
        stopped.wasStopped = true
        XCTAssertNil(AutoReadReplyPolicy.readableText(from: stopped))

        let interrupted = ChatMessage(role: .assistant, content: "x")
        interrupted.wasInterrupted = true
        XCTAssertNil(AutoReadReplyPolicy.readableText(from: interrupted))

        let failed = ChatMessage(role: .assistant, content: "x")
        failed.errorText = "boom"
        XCTAssertNil(AutoReadReplyPolicy.readableText(from: failed))

        let streaming = ChatMessage(role: .assistant, content: "x")
        streaming.setPhase(.streaming)
        XCTAssertNil(AutoReadReplyPolicy.readableText(from: streaming))

        let user = ChatMessage(role: .user, content: "hello")
        XCTAssertNil(AutoReadReplyPolicy.readableText(from: user))
    }
}


/// [S239] 流式正文切块：句末立即切、无标点 40 字切、完成时 flush 尾巴。
final class SpeechStreamChunkerTests: XCTestCase {
    func testSplitsAtSentenceBoundaries() {
        let r = SpeechStreamChunker.split("你好。世界！还没完", isFinal: false)
        XCTAssertEqual(r.chunks, ["你好。", "世界！"])
        XCTAssertEqual(r.remainder, "还没完")
    }

    func testLongTextSplitsAtFortyCharacters() {
        let text = String(repeating: "字", count: 85)
        let r = SpeechStreamChunker.split(text, isFinal: false)
        XCTAssertEqual(r.chunks.map(\.count), [40, 40])
        XCTAssertEqual(r.remainder.count, 5)
        XCTAssertEqual(r.chunks.joined() + r.remainder, text)
    }

    func testFinalFlushesRemainderAndDropsWhitespace() {
        let r = SpeechStreamChunker.split("最后一句", isFinal: true)
        XCTAssertEqual(r.chunks, ["最后一句"])
        XCTAssertEqual(r.remainder, "")
        let blank = SpeechStreamChunker.split("   \n  ", isFinal: true)
        XCTAssertTrue(blank.chunks.isEmpty)
    }
}

/// [S243] 纯图片/语音首条消息延迟到 AI 回复后生成标题的纯策略。
final class AutoTitlePolicyTests: XCTestCase {
    func testAttachmentOnlyFirstMessageNeedsReplyTitle() {
        XCTAssertTrue(AutoTitlePolicy.needsReplyTitle(firstUserText: "  \n", attachmentCount: 1))
        XCTAssertFalse(AutoTitlePolicy.needsReplyTitle(firstUserText: "看看这张图", attachmentCount: 1))
        XCTAssertFalse(AutoTitlePolicy.needsReplyTitle(firstUserText: "", attachmentCount: 0))
    }

    func testReplyTitleSourcePrefersFinalPreviewThenContent() {
        XCTAssertEqual(AutoTitlePolicy.replyTitleSource(preview: " 最终回复 ", content: "完整内容"), "最终回复")
        XCTAssertEqual(AutoTitlePolicy.replyTitleSource(preview: "   ", content: " 完整内容 "), "完整内容")
        XCTAssertNil(AutoTitlePolicy.replyTitleSource(preview: nil, content: " \n "))
    }
}
