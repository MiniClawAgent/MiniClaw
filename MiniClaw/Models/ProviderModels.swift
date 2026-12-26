import Foundation

struct SoulConfig: Codable {
    ///     /// 并与 SOUL.md 种子文件、appState.agentName 对齐（见 SettingsStore 迁移兜底）。
    var name: String = "MiniClaw"
    var style: String = ""
    /// 响应语言：auto / zh / en — 对齐 spec 9.2.3
    var lang: String = "auto"
    var body: String = ""
    /// 当前生效的 soul 插件（manifest.name）：nil = 内置灵魂生效；
    /// 非 nil = 该第三方 soul 插件生效（memory/SOUL.md 由其提供，内置草稿 SOUL.builtin.md 暂存用户修改）。
    var activePlugin: String? = nil
}

/// model 插件包 providers.json 的宽松声明结构（外部 JSON 铁律：全字段 decodeIfPresent）。
/// 供 AppState 幂等合并与 AddProviderView 模板列表共用。
struct ModelPluginProviderDecl: Codable {
    var label: String = ""
    var providerType: String? = nil
    var customBaseURL: String? = nil
    var apiFormat: String? = nil
    var appendV1Suffix: Bool? = nil
    var organizationId: String? = nil
    var projectId: String? = nil
    var customUserAgent: String? = nil
    var customHeaders: [String: String]? = nil
    var models: [ModelPluginModelDecl]? = nil
    /// 厂商行为声明（2026-09-01）：能力标志/思考参数映射/采样约束。
    /// 缺省 = OpenAI 兼容基类默认行为；这是行为级差异（原厂商薄壳适配器的覆写点）
    /// 的声明化承载，插件作者可完整定制 OpenAI 兼容族的请求行为。
    var behavior: ProviderBehaviorDecl? = nil
}

/// 厂商行为声明（OpenAI 兼容族）。全部字段可选，nil = 基类默认。
struct ProviderBehaviorDecl: Codable {
    /// 能力标志（对齐 ProviderCapabilities）。
    var capabilities: ProviderCapabilitiesDecl? = nil
    // ── 思考开关参数映射（原 extraBodyFields 的条件分支）──
    var thinkingParam: ThinkingParamDecl? = nil
    // ── 无条件附加的请求体字段 ──
    // ⚠️ 示例已更正（2026-09-14，按 xAI 官方文档核对）：**不要**拿 Grok 的 `store:false` 当例子 ——
    // `store` **不在 Chat Completions 的 OpenAPI `ChatRequest` 里**（它属 Responses API），
    // 在 Chat Completions 上发这个字段是错的。本字段只应放**该厂商在 Chat Completions
    // 官方文档里明确要求/必须的无条件请求体字段**。
    var extraBody: [String: JSONSchemaValue]? = nil
    // ── 采样参数约束（原 clampSampling）──
    var samplingRules: SamplingRulesDecl? = nil
}

/// 能力标志声明（behavior.capabilities）。
struct ProviderCapabilitiesDecl: Codable {
    /// 支持 response_format(JSON 输出)。默认 true。
    var responseFormat: Bool? = nil
    /// 支持并行工具调用。不支持并行调用的厂商**必须**显式 false（引擎退化单工具循环）。
    var parallelToolCalls: Bool? = nil
    /// 支持 seed 参数。默认 true。
    var seed: Bool? = nil
    /// 支持服务端提示词缓存。默认 false。
    var promptCaching: Bool? = nil
    /// 支持推理/思考输出。默认 true。
    var reasoning: Bool? = nil
    /// 支持的输入模态（默认 ["text","image","audio"]）。
    var supportedInputModalities: [String]? = nil
    /// 带 tools 的后续请求保留 assistant 消息的 reasoning_content
    /// （DeepSeek 官方硬性要求，否则 400）。默认 false。
    var preserveReasoningContent: Bool? = nil
}

/// 思考开关 → 请求体字段映射：用户选择思考档位时注入。
/// 仅当 thinkingLevel 非 nil 时生效（与原适配器条件一致）；`off` 档用 `off` 值（未提供则不发）。
struct ThinkingParamDecl: Codable {
    /// 请求体顶层键（如 "thinking"）。
    var body: String = ""
    /// 非 off 档位注入的值（如 {"type": "enabled"} 或 true）。
    var on: JSONSchemaValue? = nil
    /// off 档位注入的值（如 {"type": "disabled"}；未提供则 off 时不发该字段）。
    var off: JSONSchemaValue? = nil
}

/// 采样参数约束。
struct SamplingRulesDecl: Codable {
    /// 思考开启时（thinkingLevel 非 nil 且非 "off"）置 nil 的采样参数名：
    /// "temperature" / "top_p" / "frequency_penalty" / "presence_penalty"。
    var disableWhenThinking: [String]? = nil
    /// temperature 数值范围钳制 [min, max]（如智谱 [0, 1]）。
    var temperatureRange: [Double]? = nil
    /// top_p 数值范围钳制 [min, max]。
    var topPRange: [Double]? = nil
}

struct ModelPluginModelDecl: Codable {
    var modelId: String = ""
    var displayName: String? = nil
    var contextLimit: Int? = nil
    var deepThinking: Bool? = nil
    var maxOutputTokens: Int? = nil
    var inputText: Bool? = nil
    var inputImage: Bool? = nil
    var inputAudio: Bool? = nil
    var inputVideo: Bool? = nil
    var outputText: Bool? = nil
    var outputImage: Bool? = nil
    var outputAudio: Bool? = nil
    /// 以下资料字段自 2026-09-01 起由 model 插件包承载（原嵌在厂商适配器
    /// builtinModels 中；适配器已瘦身仅保留请求行为）。
    /// 支持的 API 格式（如 ["chat/completions", "responses", "anthropic"]）。
    var apiFormats: [String]? = nil
    /// 模型级是否支持 Responses API。
    var responsesSupported: Bool? = nil
    /// 特殊参数约束（思考模式禁用参数、回传要求等，文本说明）。
    var specialConstraints: String? = nil
    /// 该模型支持的思考档位子集（如 ["low","high","max"]）；nil = UI 用默认
    /// [low, medium, high]。**只在此声明不会生效**：必须同时经
    /// `PluginModelCatalog.info(from:)` 透传到 `BuiltinModelInfo.thinkingLevels`，
    /// 那才是 `ChatView.availableThinkingLevels` 读取的数据。
    var thinkingLevels: [String]? = nil
    /// 定价说明（每百万 token，官网公布时填写）。
    var pricing: String? = nil
}

extension ProviderType {
    /// model 插件包内 providerType 字段的宽容映射（小写 id 优先，兼容清单 rawValue）。
    init?(flexibleID raw: String?) {
        guard let raw, !raw.isEmpty else { return nil }
        switch raw.lowercased() {
        case "openai": self = .openai
        case "anthropic": self = .anthropic
        case "google", "gemini": self = .google
        case "openrouter": self = .openRouter
        case "custom", "openai-compatible", "openai兼容": self = .custom
        case "grok": self = .grok
        case "deepseek": self = .deepSeek
        case "qwen": self = .qwen
        case "xiaomi": self = .xiaomi
        case "zhipu": self = .zhipu
        default:
            guard let v = ProviderType(rawValue: raw) else { return nil }
            self = v
        }
    }
}

extension APIFormat {
    /// model 插件包内 apiFormat 字段的宽容映射。
    init?(flexibleID raw: String?) {
        guard let raw, !raw.isEmpty else { return nil }
        switch raw.lowercased().replacingOccurrences(of: " ", with: "") {
        case "chatcompletions", "chat/completions": self = .chatCompletions
        case "responsesapi", "responses": self = .responsesAPI
        default:
            guard let v = APIFormat(rawValue: raw) else { return nil }
            self = v
        }
    }
}

/// LLM 服务商配置
struct LLMProvider: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var label: String = ""
    var providerType: ProviderType = .openai
    /// 运行时密钥（仅内存，不落盘）。落盘由 APIKeyStore(Keychain) 负责。
    /// 仍保留在 CodingKeys 以兼容旧版明文文件迁移，但 encode 不写出。
    var apiKey: String = ""
    var customBaseURL: String = ""
    var apiFormat: APIFormat = .chatCompletions
    var azureEnabled: Bool = false
    var isEnabled: Bool = true
    /// OpenAI Organization ID（用于多组织计费/权限）
    var organizationId: String = ""
    /// OpenAI Project ID
    var projectId: String = ""
    /// 凭证类型（只读语义：apiKey / oauth）— 对齐 spec 9.2.1
    var credentialType: String = "apiKey"
    /// 自定义 User-Agent 头 — 对齐 spec 9.2.1
    var customUserAgent: String = ""
    /// 是否自动追加 /v1 到 base URL — 对齐 spec 9.2.1
    var appendV1Suffix: Bool = false
    /// 图片生成端点模式：auto / images_generations / chat_completions — 对齐 spec 9.2.1
    var imageEndpointMode: String = "auto"
    /// 运行时模型列表（不落盘——由 ProvidersContainer.modelEntries 在加载时填充）。
    /// 同步层用 ModelEntry(compositeKey + baseModel + overrides) 作为同步格式。
    var models: [ModelConfig] = []
    /// 是否已配置密钥（落盘标记，对应 Keychain 中的存在性）— 对齐 spec 9.2 / 12.2
    var hasApiKey: Bool = false
    /// 用户自定义请求头（键值对），运行时合并进 LLM 请求，对接不同中转网关时附加任意头。
    var customHeaders: [String: String] = [:]
    /// 模型列表拉取失败信息（可持久化）。非空时，在「模型」位置提示用户检查密钥 / API 地址。
    var modelFetchError: String? = nil
    /// 模型列表拉取的非阻断提示（可持久化）。如实时列表不可用已回退内置目录等。
    var modelFetchNotice: String? = nil
    /// [S198] 最近一次成功拉取/刷新模型列表的时间（持久化快照时间，UI 在刷新按钮左侧显示）。
    var lastModelRefreshAt: Date? = nil
    /// 来源插件（manifest.id）：由 model 配置包导入的供应商记录来源，
    /// 删除该插件时连带删除其导入的供应商；手动添加的为 nil。
    var sourcePlugin: String? = nil

    /// API Key 是否已配置（基于落盘标记；运行时密钥由内存 apiKey 提供）
    var keyAdded: Bool {
        hasApiKey
    }
}

extension LLMProvider {
    private enum CodingKeys: String, CodingKey {
        case id, label, providerType, apiKey, customBaseURL, apiFormat
        case azureEnabled, isEnabled, credentialType, customUserAgent
        case appendV1Suffix, imageEndpointMode, hasApiKey
        case organizationId, projectId, customHeaders, modelFetchError, modelFetchNotice
        case lastModelRefreshAt
        case sourcePlugin
        // models 不在 CodingKeys 中——它是运行时属性，不落盘。
        // 加载时由 ProviderFileStore 从 ProvidersContainer.modelEntries 填充。
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        label = try container.decodeIfPresent(String.self, forKey: .label) ?? ""
        providerType = try container.decodeIfPresent(ProviderType.self, forKey: .providerType) ?? .openai
        // 兼容旧版明文 apiKey：解码后由 ProviderFileStore 迁移至 Keychain（此处仅暂存内存态）
        apiKey = try container.decodeIfPresent(String.self, forKey: .apiKey) ?? ""
        customBaseURL = try container.decodeIfPresent(String.self, forKey: .customBaseURL) ?? ""
        apiFormat = try container.decodeIfPresent(APIFormat.self, forKey: .apiFormat) ?? .chatCompletions
        azureEnabled = try container.decodeIfPresent(Bool.self, forKey: .azureEnabled) ?? false
        isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        credentialType = try container.decodeIfPresent(String.self, forKey: .credentialType) ?? "apiKey"
        customUserAgent = try container.decodeIfPresent(String.self, forKey: .customUserAgent) ?? ""
        appendV1Suffix = try container.decodeIfPresent(Bool.self, forKey: .appendV1Suffix) ?? false
        imageEndpointMode = try container.decodeIfPresent(String.self, forKey: .imageEndpointMode) ?? "auto"
        // models 是运行时属性，不从 JSON 解码。由 ProviderFileStore 在加载后填充。
        hasApiKey = try container.decodeIfPresent(Bool.self, forKey: .hasApiKey) ?? !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        organizationId = try container.decodeIfPresent(String.self, forKey: .organizationId) ?? ""
        projectId = try container.decodeIfPresent(String.self, forKey: .projectId) ?? ""
        customHeaders = try container.decodeIfPresent([String: String].self, forKey: .customHeaders) ?? [:]
        modelFetchError = try container.decodeIfPresent(String.self, forKey: .modelFetchError) ?? nil
        modelFetchNotice = try container.decodeIfPresent(String.self, forKey: .modelFetchNotice) ?? nil
        lastModelRefreshAt = try container.decodeIfPresent(Date.self, forKey: .lastModelRefreshAt)
        sourcePlugin = try container.decodeIfPresent(String.self, forKey: .sourcePlugin)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(label, forKey: .label)
        try container.encode(providerType, forKey: .providerType)
        // 注意：apiKey 明文不写出，密钥已存入 Keychain。
        try container.encode(customBaseURL, forKey: .customBaseURL)
        try container.encode(apiFormat, forKey: .apiFormat)
        try container.encode(azureEnabled, forKey: .azureEnabled)
        try container.encode(isEnabled, forKey: .isEnabled)
        try container.encode(credentialType, forKey: .credentialType)
        try container.encode(customUserAgent, forKey: .customUserAgent)
        try container.encode(appendV1Suffix, forKey: .appendV1Suffix)
        try container.encode(imageEndpointMode, forKey: .imageEndpointMode)
        // models 不编码——它是运行时属性，落盘由 ProvidersContainer.modelEntries 负责。
        try container.encode(hasApiKey, forKey: .hasApiKey)
        try container.encode(organizationId, forKey: .organizationId)
        try container.encode(projectId, forKey: .projectId)
        try container.encode(customHeaders, forKey: .customHeaders)
        try container.encode(modelFetchError, forKey: .modelFetchError)
        try container.encode(modelFetchNotice, forKey: .modelFetchNotice)
        try container.encodeIfPresent(lastModelRefreshAt, forKey: .lastModelRefreshAt)
        try container.encodeIfPresent(sourcePlugin, forKey: .sourcePlugin)
    }
}

/// API 调用格式
enum APIFormat: String, Codable, CaseIterable, Identifiable {
    case chatCompletions = "Chat Completions"
    case responsesAPI = "Responses API"
    var id: String { rawValue }
}

enum ProviderType: String, Codable, CaseIterable {
    case openai = "OpenAI"
    case anthropic = "Anthropic"
    case google = "Google Gemini"
    case openRouter = "OpenRouter"
    case custom = "OpenAI Compatible"
    case grok = "xAI Grok"
    case deepSeek = "DeepSeek"
    case qwen = "Qwen 千问"
    case xiaomi = "Xiaomi MiMo"
    case zhipu = "Zhipu 智谱"

    var defaultBaseURL: String {
        switch self {
        case .openai: return "https://api.openai.com"
        case .anthropic: return "https://api.anthropic.com"
        case .google: return "https://generativelanguage.googleapis.com"
        case .openRouter: return "https://openrouter.ai/api"
        case .custom: return ""
        case .grok: return "https://api.x.ai"
        case .deepSeek: return "https://api.deepseek.com"
        case .qwen: return "https://dashscope.aliyuncs.com/compatible-mode"
        case .xiaomi: return "https://api.xiaomimimo.com"
        case .zhipu: return "https://open.bigmodel.cn/api/paas/v4"
        }
    }

    /// 按兼容格式分类（用于设置列表分组与匹配，英文语义 key；显示走 String(localized:)）
    var compatFormat: String {
        switch self {
        case .openai, .openRouter, .custom, .grok, .deepSeek, .qwen, .xiaomi, .zhipu: return "openai_compatible"
        case .anthropic: return "anthropic_compatible"
        case .google: return "google_gemini"
        }
    }

    /// 默认显示标签
    var defaultLabel: String {
        switch self {
        case .openai: return "OpenAI"
        case .anthropic: return "Anthropic"
        case .google: return "Google Gemini"
        case .openRouter: return "OpenRouter"
        case .custom: return String(localized: "provider_kind_custom")
        case .grok: return "xAI Grok"
        case .deepSeek: return "DeepSeek"
        case .qwen: return String(localized: "provider_qwen")
        case .xiaomi: return "Xiaomi MiMo"
        case .zhipu: return String(localized: "provider_zhipu")
        }
    }

    /// 是否支持 OAuth 认证（添加服务商时展示「认证方式选择」）。
    /// 已适配 OAuth 登录的服务商：Anthropic / OpenAI（见 AppState.oauthManager）。
    var supportsOAuth: Bool {
        switch self {
        case .anthropic, .openai: return true
        default: return false
        }
    }

    // MARK: - Responses API 厂商能力表（单一事实来源，禁止散落 if 判断）

    /// Responses API 端点路径（相对 base URL 根；nil = 该供应商不支持 Responses API）。
    /// 依据各厂商官方文档 2026-08 核对：
    /// - DeepSeek 官方端点无 /v1 前缀（api-docs.deepseek.com/zh-cn/guides/responses_api）；
    /// - 智谱官方 OpenAPI spec 无任何 responses 路径（仅 chat/completions）；
    /// - Anthropic / Gemini 为独立协议，不适用 Responses。
    /// 标记为 nil（不支持）的供应商在请求时自动回落 Chat Completions。
    var responsesPath: String? {
        switch self {
        case .deepSeek: return "responses"
        case .zhipu, .anthropic, .google: return nil
        case .openai, .openRouter, .custom, .grok, .qwen, .xiaomi: return "v1/responses"
        }
    }

    /// Responses API 的 reasoning.effort 是否接受 "none"（官方枚举未列出的供应商省略该字段，
    /// 避免 400）：OpenAI / 小米官方接受；**DeepSeek 官方 thinking_mode 页明确 Responses 格式
    /// effort 接受 none/low/high/max**（none=关闭思考，2026-08 核对）；OpenRouter 官方枚举未列。
    var supportsReasoningNone: Bool {
        switch self {
        case .openai, .xiaomi, .deepSeek: return true
        default: return false
        }
    }

    /// [2026-09-15 OpenAI 官方合规] 是否发送 `prompt_cache_key`。
    ///
    /// 官方依据（OpenAI Cookbook《Prompt Caching 201》§4.4「Use `prompt_cache_key` to Improve
    /// Routing Stickiness」）：「Requests are routed to inference engines based on a hash of the
    /// first ~256 tokens of the prompt. When you provide a `prompt_cache_key`, it is combined with
    /// that hash to increase routing stickiness」；官方实测某编码客户命中率 **60% → 87%**。
    ///
    /// **只对官方明确写出的供应商开启**：DeepSeek / 智谱 / 千问 / Grok / OpenRouter / custom 的
    /// 官方文档均未收录该字段，按仓库纪律（官方负向依据缺失时不发明参数）保持不发送，
    /// 避免未知字段被严格网关判 400。
    var supportsPromptCacheKey: Bool {
        switch self {
        case .openai: return true
        default: return false
        }
    }

    /// 厂商 embedding 支持登记（单一事实来源，2026-08 官网核对）。
    /// 适配新厂商 / 厂商能力变化时**必须**更新本表（「模型适配资料完整」纪律的组成部分）：
    /// 记忆嵌入设置的端点解析（AppState.resolveEmbeddingEndpoint）与运行时探测均以此为准，
    /// 未登记的厂商一律按「不支持」处理，自动回退全文注入。
    var embeddingSupport: EmbeddingSupport? {
        switch self {
        case .openai:
            return EmbeddingSupport(openAICompatPath: "v1/embeddings",
                                    models: ["text-embedding-3-small", "text-embedding-3-large"])
        case .openRouter:
            return EmbeddingSupport(openAICompatPath: "v1/embeddings",
                                    models: [],
                                    note: String(localized: "embed_note_openrouter"))
        case .qwen:
            return EmbeddingSupport(openAICompatPath: "embeddings",
                                    models: ["text-embedding-v4", "text-embedding-v3"],
                                    note: String(localized: "embed_note_bailian"))
        case .zhipu:
            return EmbeddingSupport(openAICompatPath: "embeddings",
                                    models: ["embedding-3"],
                                    note: String(localized: "embed_note_zhipu"))
        case .google:
            return EmbeddingSupport(openAICompatPath: nil,
                                    models: ["embedding-001"],
                                    note: String(localized: "embed_note_gemini"))
        case .grok:
            return EmbeddingSupport(openAICompatPath: nil,
                                    models: [],
                                    note: String(localized: "embed_note_unknown"))
        case .anthropic, .deepSeek, .xiaomi, .custom:
            // 官方无 embedding（Anthropic 明示不提供；DeepSeek API 参考无；小米模型矩阵无）；
            // custom 端点由用户自填，不预登记。
            return nil
        }
    }
}

/// 厂商 embedding 支持登记（模型适配资料之一；nil 表示不支持 / 未登记）。
struct EmbeddingSupport: Equatable {
    /// OpenAI 兼容 `/embeddings` 端点相对路径（相对厂商默认 baseURL；nil=无 OpenAI 兼容端点）。
    var openAICompatPath: String?
    /// 官方 embedding 模型 ID（OpenAI 兼容格式；空=不限定）。
    var models: [String]
    /// 补充说明（原生格式 / 未验证等）。
    var note: String?
}

struct ModelConfig: Identifiable, Codable, Equatable, Hashable {
    var id: UUID = UUID()
    /// 模型 ID（必需）
    var modelId: String = ""
    /// 显示名称（可选，留空则使用模型 ID）
    var displayName: String = ""
    /// 用户是否已手动修改显示名；为 true 时重新拉取模型不再覆盖 displayName。
    /// Optional 用于兼容旧数据（缺失时等价于 false）。
    var userRenamed: Bool?
    /// 上下文窗口（0 表示使用默认值）
    var contextLimit: Int = 0
    /// 深度思考支持状态
    var deepThinking: Bool = false
    /// 服务商返回的最大输出 词元；nil 表示服务商未提供。
    var maxOutputTokens: Int?
    /// 隐藏后不在模型组模型选项和添加列表中出现。Optional 用于兼容旧 providers.json。
    var isHidden: Bool?
    /// 用户是否手动编辑过该模型的**能力字段**（上下文/输出上限/模态）。
    ///
    /// 用于两处覆盖保护：
    /// - `reconcileModelModalities` 不再用厂商目录把用户勾的模态拍平；
    /// - 刷新模型时不拿接口值覆盖用户手填的上下文/输出上限。
    /// Optional 兼容旧数据（缺失 ≡ 未编辑）。
    var userEdited: Bool?

    /// 用户手动添加的自定义模型（不是服务商 `/v1/models` 返回的）。
    ///
    /// 存在的理由：刷新模型时接口只返回它自己认识的模型，用户手填的模型必然缺席。
    /// 没有这个标记，刷新就只能按 modelId 求交集 ⇒ 自定义模型被整表替换掉；
    /// 持久层 `syncModelEntries` 的 `!entry.isCustom` 保护也会因为标记恒为 false 而失效。
    /// Optional 用于兼容旧 providers.json（缺失 ≡ false）。
    var isCustom: Bool?
    /// 输入模态
    /// 文本输入：LLM 的通用基线能力，默认开启（以 `text` 作为文本输入的标准模态，
    /// 厂商 API 一般不单独暴露 `document` 作为输入模态类型）。
    var inputText: Bool = true
    var inputImage: Bool = false
    var inputAudio: Bool = false
    var inputVideo: Bool = false
    /// [S234] 文档输入能力（Optional 兼容旧 JSON；可在模型详情手动标注）
    var inputDocument: Bool? = nil
    /// 输出模态
    /// 文本输出：LLM 的通用基线能力，默认开启（以 `text` 作为文本输出的标准模态）。
    var outputText: Bool = true
    var outputImage: Bool = false
    var outputAudio: Bool = false
    /// [S234] 视频输出能力（Optional 兼容旧 JSON；可在模型详情手动标注）
    var outputVideo: Bool? = nil

    var supportsDocumentInput: Bool { inputDocument ?? false }
    var supportsVideoOutput: Bool { outputVideo ?? false }

    /// [S233] 显式语音识别（ASR/STT）能力：独立于普通输入/输出模态。
    /// nil = 未手动设置，兼容旧数据并沿用旧推导（纯 audio→text：inputAudio && outputText && !inputText）。
    /// true 时即使模型同时支持文本输入（如提供 /v1/tools/asr 的 DeepSeek），也可进入语音识别槽。
    var speechRecognition: Bool? = nil

    /// 语音识别槽候选判定；显式开关优先，nil 走旧推导。
    var supportsSpeechRecognition: Bool {
        speechRecognition ?? (inputAudio && outputText && !inputText)
    }

    /// 解析后的显示名：留空则用模型 ID
    var resolvedName: String {
        displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? modelId : displayName
    }

    var hidden: Bool {
        isHidden ?? false
    }

    /// 是否用户自定义模型（缺省非自定义）。
    var custom: Bool {
        isCustom ?? false
    }

    /// 是否被用户手动编辑过（缺省未编辑）。
    var edited: Bool {
        userEdited ?? false
    }

    /// 将模型 ID 规整为「每个单词首字母大写」的显示名。
    /// 例如 deepseek-v4-flash → Deepseek V4 Flash，gpt-4o-mini → Gpt 4o Mini。
    /// 注意：小数点（版本号分隔符，如 4.5）保留，不转成空格，避免 `Gpt-4.5` 变成 `Gpt 4 5`。
    static func titleCasedModelId(_ raw: String) -> String {
        let normalized = raw
            .replacingOccurrences(of: "-", with: " ")
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "/", with: " ")
        let collapsed = normalized
            .components(separatedBy: .whitespaces)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return collapsed.capitalized
    }
}

/// 技能包配置
struct SkillPackage: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var name: String
    var description: String
    var version: String
    var isEnabled: Bool = true
    /// 技能在 skills/ 下的目录名（即插件 id，用于删除/查看正文，不在 UI 展示）
    var directoryName: String = ""
    /// 来源：`builtin`（App 内置）/ `imported`（本地导入）
    var source: String = "imported"
    /// 安装/首次记录时间
    var installDate: Date = Date()
    /// 插件图标（SF Symbols 名）；空字符串时由 category 取默认图标
    var icon: String = ""
    /// 插件分类（用于默认图标与分组展示）
    var category: String = "skill"
    /// 插件类型（对应 plugin.json 的 type）
    var type: String = "skill"

    /// 是否显示「启用」开关——**单一事实源**：插件列表行与插件详情页共用此判定，
    /// 杜绝两处各自写条件而漂移（2026-09-07：详情页已排除 model，列表页漏排 →
    /// model 插件在列表有开关、详情没有，且该开关无任何消费点）。
    ///
    /// 无启停语义的类型不显示开关：
    /// - `theme`：启用＝外观页选用，唯一入口在外观页
    /// - `mcp`：默认启用、无启停语义（关闭请到 MCP 列表按 server 关——插件级开关
    ///   对 servers 无消费点）
    /// - `model`：配置分发包（模型模板声明层，导入即合并；真正发请求在各 provider
    ///   adapter，开关无消费点）
    /// - 内置 `soul`：恒可用底座（装第三方人格自动应用，开关已移除）
    var showsEnableToggle: Bool {
        switch type {
        case "theme", "mcp", "model": return false
        case "soul": return source != "builtin"
        default: return true
        }
    }
}

/// 远端 MCP 服务配置。Bearer 令牌 只存入 Keychain，永不编码进此模型。
