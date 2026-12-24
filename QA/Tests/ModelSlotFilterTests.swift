import XCTest
@testable import MiniClaw

/// S170 模型管理语音槽位候选过滤：语音输入=audio in + text out；语音输出=text in + audio out。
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
}
