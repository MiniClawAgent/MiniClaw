import XCTest
@testable import MiniClaw

/// [S193] 借 Minis 的虚拟 SystemVoiceProvider 做法：系统 ASR/TTS 是模型管理里
/// 与 API 模型同级的可选虚拟模型，而不是特殊的“无”。
final class SystemSpeechCatalogTests: XCTestCase {
    func testDefaultSpeechSlotsSelectSystemVirtualModels() {
        let settings = SessionSettings()
        XCTAssertEqual(settings.speechRecognitionModel, SystemSpeechCatalog.recognitionSelection)
        XCTAssertEqual(settings.speechOutputModel, SystemSpeechCatalog.synthesisSelection)
        XCTAssertTrue(SystemSpeechCatalog.isSystemSelection(settings.speechRecognitionModel))
        XCTAssertTrue(SystemSpeechCatalog.isSystemSelection(settings.speechOutputModel))
        XCTAssertFalse(settings.speechRecognitionModel.isNone)
    }

    func testSystemVirtualModelsPassOnlyTheirOwnSpeechFilter() {
        XCTAssertTrue(ModelSlotFilter.speechRecognition.accepts(SystemSpeechCatalog.asrModel))
        XCTAssertFalse(ModelSlotFilter.chat.accepts(SystemSpeechCatalog.asrModel))
        XCTAssertFalse(ModelSlotFilter.speechOutput.accepts(SystemSpeechCatalog.asrModel))
        XCTAssertFalse(ModelSlotFilter.realtimeVoice.accepts(SystemSpeechCatalog.asrModel))

        XCTAssertTrue(ModelSlotFilter.speechOutput.accepts(SystemSpeechCatalog.ttsModel))
        XCTAssertFalse(ModelSlotFilter.chat.accepts(SystemSpeechCatalog.ttsModel))
        XCTAssertFalse(ModelSlotFilter.speechRecognition.accepts(SystemSpeechCatalog.ttsModel))
        XCTAssertFalse(ModelSlotFilter.realtimeVoice.accepts(SystemSpeechCatalog.ttsModel))
    }

    func testSystemVirtualModelsResolveCompositeKeysWithoutPersistedProvider() {
        let asrKey = "\(SystemSpeechCatalog.providerId.uuidString)/\(SystemSpeechCatalog.asrModelId)"
        let ttsKey = "\(SystemSpeechCatalog.providerId.uuidString)/\(SystemSpeechCatalog.ttsModelId)"
        XCTAssertEqual(resolveCompositeKey(asrKey, in: [])?.model.modelId, SystemSpeechCatalog.asrModelId)
        XCTAssertEqual(resolveCompositeKey(ttsKey, in: [])?.model.modelId, SystemSpeechCatalog.ttsModelId)
        XCTAssertNil(resolveCompositeKey("00000000-0000-0000-0000-000000000000/nope", in: []))
    }
}
