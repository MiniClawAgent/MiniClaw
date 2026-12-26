import XCTest
@testable import MiniClaw

/// S170/S185/S186 模型管理语音槽位候选过滤：语音识别=纯 audio→text；语音输出=text in + audio out；
/// 实时语音=audio in + audio out。「语音输入」不是槽位，是主模型的 inputAudio 能力。
final class ModelSlotFilterTests: XCTestCase {
    private func model(inputText: Bool = true, outputText: Bool = true,
                       inputAudio: Bool = false, outputAudio: Bool = false) -> ModelConfig {
        var m = ModelConfig()
        m.modelId = "test-model"
        m.inputText = inputText
        m.outputText = outputText
        m.inputAudio = inputAudio
        m.outputAudio = outputAudio
        return m
    }

    func testChatFilterStillRequiresTextInputAndOutput() {
        XCTAssertTrue(ModelSlotFilter.chat.accepts(model(inputText: true, outputText: true)))
        XCTAssertTrue(ModelSlotFilter.chat.accepts(model(inputText: true, outputText: true, inputAudio: true)))
        XCTAssertFalse(ModelSlotFilter.chat.accepts(model(inputText: true, outputText: false)))
        XCTAssertFalse(ModelSlotFilter.chat.accepts(model(inputText: false, outputText: true)))
    }

    func testSpeechOutputRequiresTextInputAndAudioOutput() {
        XCTAssertTrue(ModelSlotFilter.speechOutput.accepts(model(inputText: true, outputAudio: true)))
        XCTAssertFalse(ModelSlotFilter.speechOutput.accepts(model(inputText: false, outputAudio: true)))
        XCTAssertFalse(ModelSlotFilter.speechOutput.accepts(model(inputText: true, outputAudio: false)))
    }

    func testPlainTextModelIsChatButNotSpeechOutputOrRealtime() {
        let deepSeekLike = model(inputText: true, outputText: true, inputAudio: false, outputAudio: false)
        XCTAssertTrue(ModelSlotFilter.chat.accepts(deepSeekLike))
        XCTAssertFalse(ModelSlotFilter.speechOutput.accepts(deepSeekLike))
        XCTAssertFalse(ModelSlotFilter.speechRecognition.accepts(deepSeekLike))
        XCTAssertFalse(ModelSlotFilter.realtimeVoice.accepts(deepSeekLike))
    }

    func testAudioInOutModelIsChatAndRealtime() {
        let audioModel = model(inputText: true, outputText: true, inputAudio: true, outputAudio: true)
        XCTAssertTrue(ModelSlotFilter.chat.accepts(audioModel))
        XCTAssertTrue(ModelSlotFilter.speechOutput.accepts(audioModel))
        XCTAssertTrue(ModelSlotFilter.realtimeVoice.accepts(audioModel))
        XCTAssertFalse(ModelSlotFilter.speechRecognition.accepts(audioModel))
    }

    // MARK: [S185] 三种语音概念互相独立

    func testSpeechRecognitionIsAudioInTextOutWithoutTextInput() {
        let whisperLike = model(inputText: false, outputText: true, inputAudio: true, outputAudio: false)
        XCTAssertTrue(ModelSlotFilter.speechRecognition.accepts(whisperLike))
        XCTAssertFalse(ModelSlotFilter.chat.accepts(whisperLike))
        XCTAssertFalse(ModelSlotFilter.realtimeVoice.accepts(whisperLike))
    }

    func testNativeAudioChatModelIsMainChatModelNotSpeechRecognition() {
        let audioLLM = model(inputText: true, outputText: true, inputAudio: true, outputAudio: false)
        XCTAssertTrue(ModelSlotFilter.chat.accepts(audioLLM))
        XCTAssertFalse(ModelSlotFilter.speechRecognition.accepts(audioLLM))
        XCTAssertFalse(ModelSlotFilter.realtimeVoice.accepts(audioLLM))
    }

    // MARK: [S233] 显式语音识别能力

    func testExplicitSpeechRecognitionAllowsAChatModel() {
        // DeepSeek 这类同时支持文本输入的对话模型：手动开启语音识别能力后可选进 ASR 槽。
        var m = model(inputText: true, outputText: true, inputAudio: true, outputAudio: false)
        XCTAssertFalse(ModelSlotFilter.speechRecognition.accepts(m))
        m.speechRecognition = true
        XCTAssertTrue(m.supportsSpeechRecognition)
        XCTAssertTrue(ModelSlotFilter.speechRecognition.accepts(m))
        XCTAssertTrue(ModelCapabilitySummary.badges(for: m).map(\.kind).contains(.speechRecognition))
    }

    func testExplicitSpeechRecognitionFalseCanTurnOffLegacyASR() {
        var whisper = model(inputText: false, outputText: true, inputAudio: true, outputAudio: false)
        XCTAssertTrue(ModelSlotFilter.speechRecognition.accepts(whisper))
        whisper.speechRecognition = false
        XCTAssertFalse(whisper.supportsSpeechRecognition)
        XCTAssertFalse(ModelSlotFilter.speechRecognition.accepts(whisper))
    }

    func testRealtimeVoiceRequiresBothAudioInputAndOutput() {
        let realtime = model(inputText: false, outputText: false, inputAudio: true, outputAudio: true)
        XCTAssertTrue(ModelSlotFilter.realtimeVoice.accepts(realtime))
        XCTAssertFalse(ModelSlotFilter.realtimeVoice.accepts(model(inputAudio: true, outputAudio: false)))
        XCTAssertFalse(ModelSlotFilter.realtimeVoice.accepts(model(inputAudio: false, outputAudio: true)))
        XCTAssertFalse(ModelSlotFilter.realtimeVoice.accepts(model()))
    }
}
