import XCTest
@testable import MiniClaw

/// S170/S185 模型管理语音槽位候选过滤：语音识别=纯 audio→text；语音输入=audio in + text in/out；
/// 语音输出=text in + audio out；实时语音=audio in + audio out。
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
        XCTAssertFalse(ModelSlotFilter.chat.accepts(model(inputText: true, outputText: false)))
        XCTAssertFalse(ModelSlotFilter.chat.accepts(model(inputText: false, outputText: true)))
    }

    func testSpeechInputRequiresAudioInputAndTextOutput() {
        XCTAssertTrue(ModelSlotFilter.speechInput.accepts(model(outputText: true, inputAudio: true)))
        XCTAssertFalse(ModelSlotFilter.speechInput.accepts(model(outputText: false, inputAudio: true)))
        XCTAssertFalse(ModelSlotFilter.speechInput.accepts(model(outputText: true, inputAudio: false)))
        // [S185] 纯 ASR（inputText=false）不是语音输入对话模型。
        XCTAssertFalse(ModelSlotFilter.speechInput.accepts(model(inputText: false, outputText: true, inputAudio: true)))
    }

    func testSpeechOutputRequiresTextInputAndAudioOutput() {
        XCTAssertTrue(ModelSlotFilter.speechOutput.accepts(model(inputText: true, outputAudio: true)))
        XCTAssertFalse(ModelSlotFilter.speechOutput.accepts(model(inputText: false, outputAudio: true)))
        XCTAssertFalse(ModelSlotFilter.speechOutput.accepts(model(inputText: true, outputAudio: false)))
    }

    func testPlainTextModelDoesNotEnterEitherSpeechSlot() {
        let deepSeekLike = model(inputText: true, outputText: true, inputAudio: false, outputAudio: false)
        XCTAssertFalse(ModelSlotFilter.speechInput.accepts(deepSeekLike))
        XCTAssertFalse(ModelSlotFilter.speechOutput.accepts(deepSeekLike))
    }

    func testAudioModelWithBothTextModalitiesPassesBothSpeechSlots() {
        let audioModel = model(inputText: true, outputText: true, inputAudio: true, outputAudio: true)
        XCTAssertTrue(ModelSlotFilter.speechInput.accepts(audioModel))
        XCTAssertTrue(ModelSlotFilter.speechOutput.accepts(audioModel))
        XCTAssertTrue(ModelSlotFilter.chat.accepts(audioModel))
    }

    // MARK: [S185] 三种语音概念互相独立

    func testSpeechRecognitionIsAudioInTextOutWithoutTextInput() {
        let whisperLike = model(inputText: false, outputText: true, inputAudio: true, outputAudio: false)
        XCTAssertTrue(ModelSlotFilter.speechRecognition.accepts(whisperLike))
        XCTAssertFalse(ModelSlotFilter.speechInput.accepts(whisperLike))
        XCTAssertFalse(ModelSlotFilter.chat.accepts(whisperLike))
        XCTAssertFalse(ModelSlotFilter.realtimeVoice.accepts(whisperLike))
    }

    func testNativeAudioChatModelIsSpeechInputNotSpeechRecognition() {
        let audioLLM = model(inputText: true, outputText: true, inputAudio: true, outputAudio: false)
        XCTAssertFalse(ModelSlotFilter.speechRecognition.accepts(audioLLM))
        XCTAssertTrue(ModelSlotFilter.speechInput.accepts(audioLLM))
        XCTAssertFalse(ModelSlotFilter.realtimeVoice.accepts(audioLLM))
    }

    func testRealtimeVoiceRequiresBothAudioInputAndOutput() {
        let realtime = model(inputText: false, outputText: false, inputAudio: true, outputAudio: true)
        XCTAssertTrue(ModelSlotFilter.realtimeVoice.accepts(realtime))
        XCTAssertFalse(ModelSlotFilter.realtimeVoice.accepts(model(inputAudio: true, outputAudio: false)))
        XCTAssertFalse(ModelSlotFilter.realtimeVoice.accepts(model(inputAudio: false, outputAudio: true)))
        XCTAssertFalse(ModelSlotFilter.realtimeVoice.accepts(model()))
    }
}
