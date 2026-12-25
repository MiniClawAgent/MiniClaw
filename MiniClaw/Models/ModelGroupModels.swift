import Foundation

// MARK: - 统一配置域（对齐 spec 9.1：Swift 原生配置存储）

/// 模型组中的精确模型条目。
/// [ModelEntry 重构] 使用 compositeKey("{providerId}/{modelId}") 替代 providerId+modelConfigId(UUID)。
/// compositeKey 跨设备稳定，为 iCloud 同步奠定基础。对齐 ModelGroup.memberEntryIds。
struct ModelGroupEntry: Codable, Equatable, Hashable, Identifiable {
    /// compositeKey = "{providerInstanceId}/{modelId}"，与 ModelEntry.compositeKey 一致。
    var compositeKey: String

    /// 用于 ForEach($entries) 绑定重排。
    var id: String { compositeKey }
}

/// 模型组（groups）
struct ModelGroup: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var name: String
    var modelIds: [String] = []   // 旧版兼容字段；新数据使用 entries
    var entries: [ModelGroupEntry] = []
    /// 路由策略：fallback（按序尝试）/ loadBalance（分发）— 对齐 spec 9.2.2
    var strategy: String = "fallback"
    /// 降级策略：limited（仅 provider 拒绝时）/ always（短暂错误也降级）— 对齐 spec 9.2.2
    var fallbackStrategy: String = "limited"
    /// 上下文上限（词元），0 = 使用模型原生窗口 — 对齐 spec 9.2.2
    var contextLimitTokens: Int = 0
    /// 默认思考等级：off/low/medium/high/xhigh/max/ultra — 对齐 spec 9.2.2
    var defaultThinkingLevel: String = "off"

    private enum CodingKeys: String, CodingKey {
        case id, name, modelIds, entries, strategy, fallbackStrategy, contextLimitTokens, defaultThinkingLevel
    }

    init(
        id: UUID = UUID(),
        name: String,
        modelIds: [String] = [],
        entries: [ModelGroupEntry] = [],
        strategy: String = "fallback",
        fallbackStrategy: String = "limited",
        contextLimitTokens: Int = 0,
        defaultThinkingLevel: String = "off"
    ) {
        self.id = id
        self.name = name
        self.modelIds = modelIds
        self.entries = entries
        self.strategy = strategy
        self.fallbackStrategy = fallbackStrategy
        self.contextLimitTokens = contextLimitTokens
        self.defaultThinkingLevel = defaultThinkingLevel
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        modelIds = try container.decodeIfPresent([String].self, forKey: .modelIds) ?? []
        entries = try container.decodeIfPresent([ModelGroupEntry].self, forKey: .entries) ?? []
        strategy = try container.decodeIfPresent(String.self, forKey: .strategy) ?? "fallback"
        fallbackStrategy = try container.decodeIfPresent(String.self, forKey: .fallbackStrategy) ?? "limited"
        contextLimitTokens = try container.decodeIfPresent(Int.self, forKey: .contextLimitTokens) ?? 0
        defaultThinkingLevel = try container.decodeIfPresent(String.self, forKey: .defaultThinkingLevel) ?? "off"
    }
}

/// 模型槽位选择：主/副/语音输出/语音识别/实时语音可指向"模型组"或"单个模型"，也可不指定。
/// 「语音输入」不是槽位，是主模型自己的能力（ModelConfig.inputAudio）。
/// [ModelEntry 重构] 单模型用 compositeKey("{providerId}/{modelId}") 定位，跨设备稳定。
/// 对齐 SessionModelSource（directEntry + group）。
enum ModelSelection: Codable, Equatable, Hashable {
    case none
    case group(id: UUID)
    case model(compositeKey: String)

    private enum CodingKeys: String, CodingKey {
        case kind, groupId, compositeKey
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try container.decodeIfPresent(String.self, forKey: .kind) ?? "none"
        switch kind {
        case "group":
            if let id = try container.decodeIfPresent(UUID.self, forKey: .groupId) {
                self = .group(id: id)
            } else {
                self = .none
            }
        case "model":
            if let key = try container.decodeIfPresent(String.self, forKey: .compositeKey) {
                self = .model(compositeKey: key)
            } else {
                self = .none
            }
        default:
            self = .none
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .none:
            try container.encode("none", forKey: .kind)
        case .group(let id):
            try container.encode("group", forKey: .kind)
            try container.encode(id, forKey: .groupId)
        case .model(let compositeKey):
            try container.encode("model", forKey: .kind)
            try container.encode(compositeKey, forKey: .compositeKey)
        }
    }

    var isNone: Bool {
        if case .none = self { return true }
        return false
    }

    /// 指向的模型组 ID（仅 .group 时非 nil）。
    var groupId: UUID? {
        if case .group(let id) = self { return id }
        return nil
    }
}

// MARK: - [S193] 内置系统语音（虚拟 provider / model，不落盘）

/// 借 Minis 的 SystemVoiceProvider/SystemVoiceCatalog 做法：把 Apple 系统语音识别
/// 与系统语音合成包装成内置虚拟 provider + 虚拟 ModelConfig，模型管理下拉里与
/// API 模型同样可选；它们永不写进 providers.json / iCloud。
enum SystemSpeechCatalog {
    static let providerId = UUID(uuidString: "A1B2C3D4-E5F6-47A8-9B0C-0D1E2F3A4B5C")!
    /// [S196] 一个系统语音模型同时承载「语音识别 + 语音合成」两个能力；
    /// 旧 S193 的两个模型 id 只用于迁移（见 isLegacySystemSelection）。
    static let voiceModelId = "system-voice"
    static let legacyASRModelId = "system-asr"
    static let legacyTTSModelId = "system-tts"

    private static let voiceConfigId = UUID(uuidString: "B1B2C3D4-E5F6-47A8-9B0C-0D1E2F3A4B5C")!

    /// 模态位不是它的能力表达（输入输出文本/音频都关闭）；语音识别/合成能力由
    /// ModelSlotFilter 的 systemVoice 特判提供，这样同一个模型可同时通过两个槽。
    static let voiceModel: ModelConfig = {
        var m = ModelConfig()
        m.id = voiceConfigId
        m.modelId = voiceModelId
        m.displayName = String(localized: "system_speech")
        m.inputText = false
        m.outputText = false
        m.inputImage = false
        m.outputImage = false
        m.inputAudio = false
        m.outputAudio = false
        m.inputVideo = false
        return m
    }()

    static let models: [ModelConfig] = [voiceModel]

    static let provider: LLMProvider = {
        var p = LLMProvider()
        p.id = providerId
        p.label = String(localized: "system_speech")
        p.providerType = .custom
        p.isEnabled = true
        p.hasApiKey = true
        p.models = models
        return p
    }()

    static let voiceSelection = ModelSelection.model(compositeKey: "\(providerId.uuidString)/\(voiceModelId)")
    static let recognitionSelection = voiceSelection
    static let synthesisSelection = voiceSelection

    static func isSystemVoice(_ model: ModelConfig) -> Bool {
        model.modelId == voiceModelId
    }

    /// 兼容 S193 旧值：旧 system-asr/system-tts 仍视为系统语音（待 normalize 迁到 voiceSelection）。
    static func isLegacySystemSelection(_ selection: ModelSelection) -> Bool {
        guard case .model(let key) = selection,
              let id = key.split(separator: "/", maxSplits: 1).last else { return false }
        return id == legacyASRModelId || id == legacyTTSModelId
    }

    static func resolve(_ compositeKey: String) -> (provider: LLMProvider, model: ModelConfig)? {
        let parts = compositeKey.split(separator: "/", maxSplits: 1)
        guard parts.count == 2,
              let pid = UUID(uuidString: String(parts[0])), pid == providerId else { return nil }
        let modelId = String(parts[1])
        guard modelId == voiceModelId || modelId == legacyASRModelId || modelId == legacyTTSModelId else { return nil }
        return (provider, voiceModel)
    }

    static func isSystemSelection(_ selection: ModelSelection) -> Bool {
        if case .model(let key) = selection { return resolve(key) != nil }
        return false
    }
}

/// 会话默认设置（session）
struct SessionSettings: Codable, Equatable {
    var autoGenerateTitle: Bool = true
    var defaultModelId: String = ""
    /// 历史防御硬上限（条）。2026-08-31 起语义变更：不再是每轮裁剪窗口——
    /// 上下文长度由 token 分档压缩唯一管理；此值仅在压缩链路整体失效、
    /// 历史异常膨胀时兜底裁剪（保护服务端前缀缓存的字节稳定前缀）。
    var maxContextMessages: Int = 400
    var streamResponses: Bool = true
    /// 模型槽位分配：可选模型组或单个模型；.none 表示"无"。
    /// 解码兼容旧版 settings.json 的 mainModelGroupId 等 UUID 字段（自动迁移为 .group）。
    var mainModel: ModelSelection = .none
    var secondaryModel: ModelSelection = .none
    var speechOutputModel: ModelSelection = SystemSpeechCatalog.synthesisSelection
    /// [S185] 只做语音转文字（ASR/STT）的模型，独立于对话/音频输入模型。
    var speechRecognitionModel: ModelSelection = SystemSpeechCatalog.recognitionSelection
    /// [S185] 实时语音对话（音频进 + 音频出）模型。
    var realtimeVoiceModel: ModelSelection = .none

    // MARK: 模型采样参数（nil = 不设置，使用 API 默认值）

    /// 核采样（0…2），nil = 不发送
    var topP: Double?
    /// 重复惩罚（-2…2），nil = 不发送
    var frequencyPenalty: Double?
    /// 话题多样性惩罚（-2…2），nil = 不发送
    var presencePenalty: Double?
    /// 确定性种子（可复现输出），nil = 不发送
    var seed: Int?
    /// 是否允许并行工具调用，nil = 不发送（API 默认 true）
    var parallelToolCalls: Bool?
    /// 输出模式："text" / "json_object" / "json_schema"
    var responseFormat: String = "text"

    private enum CodingKeys: String, CodingKey {
        case autoGenerateTitle, defaultModelId, maxContextMessages, streamResponses
        case mainModel, secondaryModel, speechOutputModel
        case speechRecognitionModel, realtimeVoiceModel
        case topP, frequencyPenalty, presencePenalty, seed, parallelToolCalls, responseFormat
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        autoGenerateTitle = try c.decodeIfPresent(Bool.self, forKey: .autoGenerateTitle) ?? true
        defaultModelId = try c.decodeIfPresent(String.self, forKey: .defaultModelId) ?? ""
        maxContextMessages = try c.decodeIfPresent(Int.self, forKey: .maxContextMessages) ?? 400
        streamResponses = try c.decodeIfPresent(Bool.self, forKey: .streamResponses) ?? true
        // 无旧数据兼容：缺 key 直接解码失败（需删 App + 清 Derived Data 重装）。
        mainModel = (try? c.decodeIfPresent(ModelSelection.self, forKey: .mainModel)) ?? .none
        secondaryModel = (try? c.decodeIfPresent(ModelSelection.self, forKey: .secondaryModel)) ?? .none
        speechOutputModel = (try? c.decodeIfPresent(ModelSelection.self, forKey: .speechOutputModel)) ?? SystemSpeechCatalog.synthesisSelection
        speechRecognitionModel = (try? c.decodeIfPresent(ModelSelection.self, forKey: .speechRecognitionModel)) ?? SystemSpeechCatalog.recognitionSelection
        realtimeVoiceModel = (try? c.decodeIfPresent(ModelSelection.self, forKey: .realtimeVoiceModel)) ?? .none

        topP = try c.decodeIfPresent(Double.self, forKey: .topP)
        frequencyPenalty = try c.decodeIfPresent(Double.self, forKey: .frequencyPenalty)
        presencePenalty = try c.decodeIfPresent(Double.self, forKey: .presencePenalty)
        seed = try c.decodeIfPresent(Int.self, forKey: .seed)
        parallelToolCalls = try c.decodeIfPresent(Bool.self, forKey: .parallelToolCalls)
        responseFormat = try c.decodeIfPresent(String.self, forKey: .responseFormat) ?? "text"
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(autoGenerateTitle, forKey: .autoGenerateTitle)
        try c.encode(defaultModelId, forKey: .defaultModelId)
        try c.encode(maxContextMessages, forKey: .maxContextMessages)
        try c.encode(streamResponses, forKey: .streamResponses)
        try c.encode(mainModel, forKey: .mainModel)
        try c.encode(secondaryModel, forKey: .secondaryModel)
        try c.encode(speechOutputModel, forKey: .speechOutputModel)
        try c.encode(speechRecognitionModel, forKey: .speechRecognitionModel)
        try c.encode(realtimeVoiceModel, forKey: .realtimeVoiceModel)
        try c.encodeIfPresent(topP, forKey: .topP)
        try c.encodeIfPresent(frequencyPenalty, forKey: .frequencyPenalty)
        try c.encodeIfPresent(presencePenalty, forKey: .presencePenalty)
        try c.encodeIfPresent(seed, forKey: .seed)
        try c.encodeIfPresent(parallelToolCalls, forKey: .parallelToolCalls)
        try c.encode(responseFormat, forKey: .responseFormat)
    }
}

/// 聊天 UI 设置（chat）
