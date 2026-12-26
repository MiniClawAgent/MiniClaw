import XCTest
@testable import MiniClaw

/// [S193/S196] 借 Minis 的虚拟 SystemVoiceProvider 做法：系统语音是模型管理里
/// 与 API 模型同级的可选虚拟模型；S196 合并为一个模型，同时具备识别与合成两个能力。
final class SystemSpeechCatalogTests: XCTestCase {
    func testDefaultSpeechSlotsSelectSameSystemVoiceModel() {
        let settings = SessionSettings()
        XCTAssertEqual(settings.speechRecognitionModel, SystemSpeechCatalog.voiceSelection)
        XCTAssertEqual(settings.speechOutputModel, SystemSpeechCatalog.voiceSelection)
        XCTAssertTrue(SystemSpeechCatalog.isSystemSelection(settings.speechRecognitionModel))
        XCTAssertTrue(SystemSpeechCatalog.isSystemSelection(settings.speechOutputModel))
        XCTAssertFalse(settings.speechRecognitionModel.isNone)
    }

    func testSystemVoiceModelPassesBothSpeechFiltersButNotOthers() {
        let model = SystemSpeechCatalog.voiceModel
        XCTAssertTrue(ModelSlotFilter.speechRecognition.accepts(model))
        XCTAssertTrue(ModelSlotFilter.speechOutput.accepts(model))
        XCTAssertFalse(ModelSlotFilter.chat.accepts(model))
        XCTAssertFalse(ModelSlotFilter.realtimeVoice.accepts(model))

        let badges = ModelCapabilitySummary.badges(for: model)
        XCTAssertEqual(badges.map(\.kind), [.speechRecognition, .speechSynthesis])
        XCTAssertEqual(badges.map(\.level), [.both, .both])
    }

    func testSystemVoiceSelectionsResolveToSystemSpeechForBothSlots() {
        let voiceKey = "\(SystemSpeechCatalog.providerId.uuidString)/\(SystemSpeechCatalog.voiceModelId)"
        let oldASRKey = "\(SystemSpeechCatalog.providerId.uuidString)/\(SystemSpeechCatalog.legacyASRModelId)"
        let oldTTSKey = "\(SystemSpeechCatalog.providerId.uuidString)/\(SystemSpeechCatalog.legacyTTSModelId)"
        XCTAssertTrue(SpeechModelRouting.usesSystemSpeech(SystemSpeechCatalog.voiceSelection))
        XCTAssertTrue(SpeechModelRouting.usesSystemSpeech(.model(compositeKey: voiceKey)))
        XCTAssertTrue(SpeechModelRouting.usesSystemSpeech(.model(compositeKey: oldASRKey)))
        XCTAssertTrue(SpeechModelRouting.usesSystemSpeech(.model(compositeKey: oldTTSKey)))
        XCTAssertTrue(SpeechModelRouting.usesSystemSpeech(.none))
        XCTAssertFalse(SpeechModelRouting.usesSystemSpeech(.model(compositeKey: "provider/deepseek-v4.1-flash-1214")))
    }

    func testSystemVoiceResolvesVoiceAndLegacyCompositeKeysWithoutPersistedProvider() {
        let voiceKey = "\(SystemSpeechCatalog.providerId.uuidString)/\(SystemSpeechCatalog.voiceModelId)"
        let oldASRKey = "\(SystemSpeechCatalog.providerId.uuidString)/\(SystemSpeechCatalog.legacyASRModelId)"
        let oldTTSKey = "\(SystemSpeechCatalog.providerId.uuidString)/\(SystemSpeechCatalog.legacyTTSModelId)"
        XCTAssertEqual(resolveCompositeKey(voiceKey, in: [])?.model.modelId, SystemSpeechCatalog.voiceModelId)
        XCTAssertEqual(resolveCompositeKey(oldASRKey, in: [])?.model.modelId, SystemSpeechCatalog.voiceModelId)
        XCTAssertEqual(resolveCompositeKey(oldTTSKey, in: [])?.model.modelId, SystemSpeechCatalog.voiceModelId)
        XCTAssertTrue(SystemSpeechCatalog.isLegacySystemSelection(.model(compositeKey: oldASRKey)))
        XCTAssertTrue(SystemSpeechCatalog.isLegacySystemSelection(.model(compositeKey: oldTTSKey)))
        XCTAssertFalse(SystemSpeechCatalog.isLegacySystemSelection(SystemSpeechCatalog.voiceSelection))
    }
}
