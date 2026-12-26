import SwiftUI

private struct ProviderModelSelection: Identifiable {
    let provider: LLMProvider
    let model: ModelConfig
    var id: UUID { model.id }
}

/// 模型槽位能力过滤口径（[S185/S186] 三种语音概念严格区分）：
/// - speechRecognition = 语音识别（ASR/STT）：模型详情可显式标 speechRecognition（如 DeepSeek 的 ASR 接口）；
///   旧数据未标时仍按纯 audio→text 推导（inputAudio && outputText && !inputText）；
/// - speechOutput = 语音输出（TTS）：文字进→音频出；
/// - realtimeVoice = 实时语音：音频进 + 音频出的模型。
/// 「语音输入」不是槽位：它是主模型自己的能力（ModelConfig.inputAudio）。
enum ModelSlotFilter {
    case chat
    case speechRecognition
    case speechOutput
    case realtimeVoice

    func accepts(_ model: ModelConfig) -> Bool {
        switch self {
        case .chat:
            return model.inputText && model.outputText
        case .speechRecognition:
            if SystemSpeechCatalog.isSystemVoice(model) { return true }
            // [S233] 显式语音识别能力优先（允许同时是文本对话模型）；旧数据按纯 audio→text 兜底。
            return model.supportsSpeechRecognition
        case .speechOutput:
            if SystemSpeechCatalog.isSystemVoice(model) { return true }
            return model.inputText && model.outputAudio
        case .realtimeVoice:
            if SystemSpeechCatalog.isSystemVoice(model) { return false }
            return model.inputAudio && model.outputAudio
        }
    }
}

/// [S198] 模型列表快照的"上次刷新"时间：持久化在 LLMProvider.lastModelRefreshAt，
/// 标签放在模型刷新按钮左侧。格式固定 `yyyy-MM-dd HH:mm`（本地时区）。
enum ModelRefreshTimestamp {
    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f
    }()

    static func formatted(_ date: Date) -> String {
        formatter.string(from: date)
    }

    static func text(for date: Date?) -> String {
        guard let date else { return String(localized: "model_options_not_refreshed_yet") }
        return String(format: String(localized: "model_options_last_refresh_at"), formatted(date))
    }
}

struct ModelRefreshTimestampLabel: View {
    let date: Date?

    var body: some View {
        Text(ModelRefreshTimestamp.text(for: date))
            .font(.caption)
            .foregroundStyle(.secondary)
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .accessibilityLabel(ModelRefreshTimestamp.text(for: date))
    }
}

/// [S195] 模型能力图标：文字/图片/音频/视频（看输入输出方向）+ 语音识别/语音合成/实时语音。
enum ModelCapabilityKind: CaseIterable {
    case text, image, audio, video, document, speechRecognition, speechSynthesis, realtimeVoice

    var symbol: String {
        switch self {
        case .text: return "t.square"
        case .image: return "photo"
        case .audio: return "waveform"
        case .video: return "video"
        case .document: return "doc.text"
        case .speechRecognition: return "mic"
        case .speechSynthesis: return "speaker.wave.2"
        case .realtimeVoice: return "phone.connection"
        }
    }
}

enum ModelCapabilityLevel: Equatable {
    case both   // 输入+输出 → 绿色
    case single // 仅输入或仅输出 → 黄色
}

struct ModelCapabilityBadge: Equatable {
    let kind: ModelCapabilityKind
    let level: ModelCapabilityLevel
}

enum ModelCapabilitySummary {
    static func badges(for model: ModelConfig) -> [ModelCapabilityBadge] {
        var result: [ModelCapabilityBadge] = []
        func add(_ kind: ModelCapabilityKind, _ input: Bool, _ output: Bool) {
            if input && output {
                result.append(ModelCapabilityBadge(kind: kind, level: .both))
            } else if input || output {
                result.append(ModelCapabilityBadge(kind: kind, level: .single))
            }
        }
        add(.text, model.inputText, model.outputText)
        add(.image, model.inputImage, model.outputImage)
        add(.audio, model.inputAudio, model.outputAudio)
        add(.video, model.inputVideo, model.supportsVideoOutput)
        add(.document, model.supportsDocumentInput, false)
        if ModelSlotFilter.speechRecognition.accepts(model) {
            result.append(ModelCapabilityBadge(kind: .speechRecognition, level: .both))
        }
        if ModelSlotFilter.speechOutput.accepts(model) {
            result.append(ModelCapabilityBadge(kind: .speechSynthesis, level: .both))
        }
        if ModelSlotFilter.realtimeVoice.accepts(model) {
            result.append(ModelCapabilityBadge(kind: .realtimeVoice, level: .both))
        }
        return result
    }
}

/// [S195] 模型卡副标题：一行能力图标。支持双向→绿，仅输入或仅输出→黄，不支持→不显示。
struct ModelCapabilityIconRow: View {
    let model: ModelConfig
    private static let iconSide: CGFloat = 14
    private static let iconSpacing: CGFloat = 5

    var body: some View {
        let badges = ModelCapabilitySummary.badges(for: model)
        if !badges.isEmpty {
            HStack(spacing: Self.iconSpacing) {
                ForEach(Array(badges.enumerated()), id: \.offset) { _, badge in
                    // [S196] 统一 14×14 槽位 + resizable/scaledToFit：不拉伸变形，
                    // 所有 SF 图标的占位和间距一致。
                    Image(systemName: badge.kind.symbol)
                        .resizable()
                        .scaledToFit()
                        .foregroundStyle(badge.level == .both
                                         ? Color(uiColor: .systemGreen)
                                         : Color(uiColor: .systemYellow))
                        .frame(width: Self.iconSide, height: Self.iconSide)
                }
            }
            .accessibilityHidden(true)
        }
    }
}

/// [S235] 会话右上角「语音输出」菜单打开的合成页。
/// 文字合成/播放 + 语音输出模型 + 语言/语速选项；复用 SpeechOutputService（系统或 API）。
private struct SpeechOutputModelChoice: Identifiable {
    let selection: ModelSelection
    let title: String
    var id: ModelSelection { selection }
}

/// [S236] 语音输出页：顶部总开关控制 AI 回复完成后自动 TTS 播报；
/// 下方选项按实际 API 协议展示——DeepSeek 用 voice_id/filter_markdown，
/// OpenAI 兼容用 voice/speed/instructions，系统语音用语言/语速。
struct SpeechOutputView: View {
    @EnvironmentObject private var appState: AppState
    @ObservedObject private var settingsStore = SettingsStore.shared
    @Environment(\.dismiss) private var dismiss

    @State private var systemLanguage = "auto"
    @State private var systemRate = SpeechOutputOptions.defaultRateMultiplier
    @State private var systemPitch = 1.0
    @State private var systemVolume = 1.0
    @State private var systemPreDelay = 0.0
    @State private var systemPostDelay = 0.0
    @State private var apiSpeed = 1.0
    @State private var apiInstructions = ""
    @State private var templateText = ""
    @State private var templateError: String?
    /// [S241] 系统音色先取缓存/后台加载，避免打开页面时主线程反复枚举。
    @State private var systemVoiceUniverse: [SpeechSystemVoiceOption] = []
    @State private var systemVoiceListLoaded = false

    var body: some View {
        Form {
            Section {
                Toggle(String(localized: "speech_output_auto_read_title"), isOn: autoReadRepliesBinding)
            } footer: {
                Text(String(localized: "speech_output_auto_read_desc"))
            }

            // [S239/S244] 模板试听：输入内容后播放；留空则播放固定默认模板；按当前全部语音输出设置。
            Section {
                TextField("", text: $templateText,
                          prompt: Text(SpeechOutputTemplatePolicy.defaultText),
                          axis: .vertical)
                    .lineLimit(1...5)
                Button {
                    playSpeechTemplate()
                } label: {
                    Label(String(localized: "speech_output_template_play"), systemImage: "play.circle.fill")
                }
                if let templateError {
                    Text(templateError)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            } header: {
                Text(String(localized: "speech_output_template_play"))
            } footer: {
                Text(String(localized: "speech_output_template_hint"))
            }

            Section {
                Picker(String(localized: "speech_output_model"), selection: speechOutputModelBinding) {
                    ForEach(modelChoices) { choice in
                        Text(choice.title).tag(choice.selection)
                    }
                }
                if let endpoint = currentEndpoint {
                    if endpoint.usesDeepSeekToolsAPI {
                        deepSeekOptions(endpoint)
                    } else {
                        openAIOptions(endpoint)
                    }
                } else {
                    systemOptions
                }
            } header: {
                Text(String(localized: "speech_output_options"))
            } footer: {
                Text(optionsFooter)
            }
        }
        .scrollContentBackground(.hidden)
        // [S241] 与其他功能页统一：沿用设置域的 ThemeBackground（原先漏了背景，页面像系统白底 Form）。
        .background(ThemeBackground(slot: .settings))
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle(String(localized: "voice_output"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(String(localized: "done")) { dismiss() }
            }
        }
        .onAppear { loadSpeechOptions() }
        .task {
            if systemVoiceUniverse.isEmpty {
                let voices = await Task.detached(priority: .userInitiated) {
                    SpeechOutputOptions.allSystemVoices()
                }.value
                systemVoiceUniverse = voices
            }
            systemVoiceListLoaded = true
            reconcileSystemVoiceSelection()
        }
        .onChange(of: systemLanguage) { _ in reconcileSystemVoiceSelection() }
        .onDisappear { saveSpeechOptions() }
    }

    // MARK: 顶部开关：自动朗读 AI 回复

    private var autoReadRepliesBinding: Binding<Bool> {
        Binding(
            get: { settingsStore.settings.speech.autoReadRepliesEnabled },
            set: { enabled in
                settingsStore.update(domain: .speech, summary: String(localized: "speech_output_auto_read_changed")) {
                    (speech: inout SpeechSettings) in
                    speech.autoReadReplies = enabled
                }
                if !enabled { SpeechOutputService.shared.stop() }
            }
        )
    }

    // MARK: 语音输出模型

    private var currentEndpoint: SpeechModelEndpoint? {
        SpeechModelRouting.endpoint(for: .speechOutput)
    }

    private var speechOutputModelBinding: Binding<ModelSelection> {
        Binding(
            get: { settingsStore.settings.session.speechOutputModel },
            set: { newValue in
                settingsStore.update(domain: .session, summary: String(localized: "speech_output_model_changed")) {
                    (settings: inout SessionSettings) in
                    settings.speechOutputModel = newValue
                }
            }
        )
    }

    private var modelChoices: [SpeechOutputModelChoice] {
        var choices: [SpeechOutputModelChoice] = []
        for model in SystemSpeechCatalog.models where ModelSlotFilter.speechOutput.accepts(model) {
            choices.append(SpeechOutputModelChoice(
                selection: .model(compositeKey: "\(SystemSpeechCatalog.providerId.uuidString)/\(model.modelId)"),
                title: model.resolvedName
            ))
        }
        let enabledProviders = appState.providers.filter { $0.isEnabled }
        let showProviderLabel = enabledProviders.count > 1
        for provider in enabledProviders {
            let providerLabel = provider.label.isEmpty ? provider.providerType.defaultLabel : provider.label
            for model in provider.models where !model.hidden && ModelSlotFilter.speechOutput.accepts(model) {
                let title = showProviderLabel ? "\(model.resolvedName)（\(providerLabel)）" : model.resolvedName
                choices.append(SpeechOutputModelChoice(
                    selection: .model(compositeKey: "\(provider.id.uuidString)/\(model.modelId)"),
                    title: title
                ))
            }
        }
        for group in settingsStore.settings.groups where speechOutputGroupSupports(group) {
            choices.append(SpeechOutputModelChoice(
                selection: .group(id: group.id),
                title: group.name.isEmpty ? String(localized: "unnamed_group") : group.name
            ))
        }
        let current = settingsStore.settings.session.speechOutputModel
        if !choices.contains(where: { $0.selection == current }) {
            choices.append(SpeechOutputModelChoice(selection: current, title: currentSelectionTitle(current)))
        }
        return choices
    }

    private func speechOutputGroupSupports(_ group: ModelGroup) -> Bool {
        let keys: [String]
        if !group.entries.isEmpty {
            keys = group.entries.map(\.compositeKey)
        } else {
            keys = group.modelIds.compactMap { modelId in
                for provider in appState.providers {
                    if provider.models.contains(where: { $0.modelId == modelId }) {
                        return "\(provider.id.uuidString)/\(modelId)"
                    }
                }
                return nil
            }
        }
        guard !keys.isEmpty else { return false }
        return keys.allSatisfy { key in
            guard let pair = resolveCompositeKey(key, in: appState.providers) else { return false }
            return ModelSlotFilter.speechOutput.accepts(pair.model)
        }
    }

    private func currentSelectionTitle(_ selection: ModelSelection) -> String {
        switch selection {
        case .none:
            return String(localized: "none")
        case .group(let id):
            return settingsStore.settings.groups.first(where: { $0.id == id })?.name
                ?? String(localized: "speech_output_current_selection")
        case .model(let key):
            if let pair = resolveCompositeKey(key, in: appState.providers) {
                return pair.model.resolvedName
            }
            if SystemSpeechCatalog.isLegacySystemSelection(selection) {
                return SystemSpeechCatalog.voiceModel.resolvedName
            }
            return key
        }
    }

    // MARK: 协议相关选项

    @ViewBuilder
    private var systemOptions: some View {
        // [S240] 系统音色过滤：默认开启，只显示当前语言的音色（可关闭显示全部）。
        Toggle(String(localized: "speech_output_filter_system_voices_by_language"),
               isOn: systemVoiceLanguageFilterBinding)
        // [S238] AVSpeechUtterance 全套可调项：音色/语言/语速/音高/音量/前后停顿。
        Picker(String(localized: "speech_output_voice"), selection: systemVoiceBinding) {
            Text(String(localized: "speech_output_default_voice")).tag("")
            ForEach(systemVoiceChoices) { voice in
                Text(voice.title).tag(voice.id)
            }
        }
        Picker(String(localized: "speech_output_language"), selection: $systemLanguage) {
            ForEach(systemLanguageCodes, id: \.self) { code in
                Text(languageLabel(code)).tag(code)
            }
        }
        optionSlider(String(localized: "speech_rate"), value: $systemRate,
                     range: SpeechOutputOptions.rateMultiplierRange, step: 0.1,
                     valueText: String(format: "%.1f×", systemRate))
        optionSlider(String(localized: "speech_output_pitch"), value: $systemPitch,
                     range: SpeechOutputOptions.pitchRange, step: 0.05,
                     valueText: String(format: "%.2f×", systemPitch))
        optionSlider(String(localized: "speech_output_volume"), value: $systemVolume,
                     range: SpeechOutputOptions.volumeRange, step: 0.05,
                     valueText: String(format: "%.0f%%", systemVolume * 100))
        optionSlider(String(localized: "speech_output_pre_delay"), value: $systemPreDelay,
                     range: SpeechOutputOptions.delayRange, step: 0.1,
                     valueText: String(format: "%.1fs", systemPreDelay))
        optionSlider(String(localized: "speech_output_post_delay"), value: $systemPostDelay,
                     range: SpeechOutputOptions.delayRange, step: 0.1,
                     valueText: String(format: "%.1fs", systemPostDelay))
    }

    @ViewBuilder
    private func deepSeekOptions(_ endpoint: SpeechModelEndpoint) -> some View {
        Picker(String(localized: "speech_output_voice"), selection: apiVoiceBinding(endpoint)) {
            ForEach(SpeechTTSVoiceCatalog.voices(for: endpoint)) { voice in
                Text(voice.title).tag(voice.id)
            }
        }
        formatPicker(endpoint)
        Toggle(String(localized: "speech_output_filter_markdown"), isOn: filterMarkdownBinding)
    }

    @ViewBuilder
    private func openAIOptions(_ endpoint: SpeechModelEndpoint) -> some View {
        Picker(String(localized: "speech_output_voice"), selection: apiVoiceBinding(endpoint)) {
            ForEach(SpeechTTSVoiceCatalog.voices(for: endpoint)) { voice in
                Text(voice.title).tag(voice.id)
            }
        }
        optionSlider(String(localized: "speech_rate"), value: $apiSpeed,
                     range: SpeechTTSVoiceCatalog.speedRange, step: 0.05,
                     valueText: String(format: "%.2g×", apiSpeed))
        formatPicker(endpoint)
        if SpeechTTSVoiceCatalog.supportsInstructions(endpoint) {
            TextField(String(localized: "speech_output_instructions_placeholder"), text: $apiInstructions, axis: .vertical)
                .lineLimit(2...4)
        }
    }

    private func optionSlider(_ title: String, value: Binding<Double>,
                              range: ClosedRange<Double>, step: Double, valueText: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title)
                Spacer()
                Text(valueText)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            Slider(value: value, in: range, step: step)
        }
    }

    private func formatPicker(_ endpoint: SpeechModelEndpoint) -> some View {
        Picker(String(localized: "speech_output_format"), selection: ttsFormatBinding(endpoint)) {
            ForEach(SpeechTTSVoiceCatalog.formats(for: endpoint), id: \.self) { format in
                Text(format.uppercased()).tag(format)
            }
        }
    }

    private var optionsFooter: String {
        if let endpoint = currentEndpoint {
            return endpoint.usesDeepSeekToolsAPI
                ? String(localized: "speech_output_deepseek_footer")
                : String(localized: "speech_output_openai_footer")
        }
        return String(localized: "speech_output_system_footer")
    }

    private var systemVoiceLanguageFilterBinding: Binding<Bool> {
        Binding(
            get: { settingsStore.settings.speech.filtersSystemVoicesByLanguage },
            set: { enabled in
                settingsStore.update(domain: .speech, summary: String(localized: "speech_output_options_changed")) {
                    (speech: inout SpeechSettings) in
                    speech.filterSystemVoicesByLanguage = enabled
                }
                if enabled { reconcileSystemVoiceSelection() }
            }
        )
    }

    private var systemVoiceBinding: Binding<String> {
        Binding(
            get: {
                let current = settingsStore.settings.speech.voiceIdentifier
                return systemVoiceChoices.contains(where: { $0.id == current }) ? current : ""
            },
            set: { voice in
                settingsStore.update(domain: .speech, summary: String(localized: "speech_output_options_changed")) {
                    (speech: inout SpeechSettings) in
                    speech.voiceIdentifier = voice
                }
            }
        )
    }

    private var systemVoiceChoices: [SpeechSystemVoiceOption] {
        let filterOn = settingsStore.settings.speech.filtersSystemVoicesByLanguage
        var voices = filterOn
            ? SpeechOutputOptions.filterSystemVoices(systemVoiceUniverse, languagePreference: systemLanguage)
            : systemVoiceUniverse
        if !filterOn {
            let current = settingsStore.settings.speech.voiceIdentifier
            if !current.isEmpty, !voices.contains(where: { $0.id == current }) {
                voices.append(SpeechSystemVoiceOption(id: current, title: current, language: ""))
            }
        }
        return voices
    }

    /// [S240] 过滤开启时，已选音色若不属于当前语言，回到「默认音色」避免保留越界选项。
    private func reconcileSystemVoiceSelection() {
        guard systemVoiceListLoaded else { return }
        let speech = settingsStore.settings.speech
        guard speech.filtersSystemVoicesByLanguage, !speech.voiceIdentifier.isEmpty else { return }
        if !systemVoiceChoices.contains(where: { $0.id == speech.voiceIdentifier }) {
            settingsStore.update(domain: .speech, summary: String(localized: "speech_output_options_changed")) {
                (speech: inout SpeechSettings) in
                speech.voiceIdentifier = ""
            }
        }
    }

    private func ttsFormatBinding(_ endpoint: SpeechModelEndpoint) -> Binding<String> {
        Binding(
            get: {
                SpeechTTSVoiceCatalog.effectiveFormat(
                    stored: settingsStore.settings.speech.ttsFormat,
                    endpoint: endpoint
                )
            },
            set: { format in
                settingsStore.update(domain: .speech, summary: String(localized: "speech_output_options_changed")) {
                    (speech: inout SpeechSettings) in
                    speech.ttsFormat = format
                }
            }
        )
    }

    private func apiVoiceBinding(_ endpoint: SpeechModelEndpoint) -> Binding<String> {
        Binding(
            get: {
                SpeechTTSVoiceCatalog.effectiveVoice(
                    stored: settingsStore.settings.speech.ttsVoiceID,
                    endpoint: endpoint
                )
            },
            set: { voice in
                settingsStore.update(domain: .speech, summary: String(localized: "speech_output_options_changed")) {
                    (speech: inout SpeechSettings) in
                    speech.ttsVoiceID = voice
                }
            }
        )
    }

    private var filterMarkdownBinding: Binding<Bool> {
        Binding(
            get: { settingsStore.settings.speech.ttsFilterMarkdown ?? true },
            set: { enabled in
                settingsStore.update(domain: .speech, summary: String(localized: "speech_output_options_changed")) {
                    (speech: inout SpeechSettings) in
                    speech.ttsFilterMarkdown = enabled
                }
            }
        )
    }

    private var systemLanguageCodes: [String] {
        var codes = ["auto", "zh-CN", "en-US"]
        if !codes.contains(systemLanguage) { codes.append(systemLanguage) }
        return codes
    }

    private func languageLabel(_ code: String) -> String {
        if code == "auto" { return String(localized: "speech_output_follow_system") }
        return Locale.current.localizedString(forIdentifier: code) ?? code
    }

    private func playSpeechTemplate() {
        templateError = nil
        saveSpeechOptions()
        let speech = settingsStore.settings.speech
        let language = SpeechOutputOptions.appleLanguage(speech.preferredLanguage)
        let rate = SpeechOutputOptions.appleSpeechRate(speech.speechRate)
        let text = SpeechOutputTemplatePolicy.playbackText(templateText)
        Task { @MainActor in
            do {
                try await SpeechOutputService.shared.speak(text: text, language: language, rate: rate)
            } catch is CancellationError {
            } catch {
                templateError = String(format: String(localized: "speech_output_play_failed"), error.localizedDescription)
                AppLogger.shared.warn("[Voice] tts template failed error=\(error.localizedDescription)", category: "Voice")
            }
        }
    }

    // MARK: 读写语音输出选项

    private func loadSpeechOptions() {
        let speech = settingsStore.settings.speech
        systemLanguage = speech.preferredLanguage
        systemRate = SpeechOutputOptions.normalizedRateMultiplier(speech.speechRate)
        systemPitch = SpeechOutputOptions.normalizedPitch(speech.speechPitch ?? 1.0)
        systemVolume = SpeechOutputOptions.normalizedVolume(speech.speechVolume ?? 1.0)
        systemPreDelay = SpeechOutputOptions.normalizedDelay(speech.speechPreDelay ?? 0.0)
        systemPostDelay = SpeechOutputOptions.normalizedDelay(speech.speechPostDelay ?? 0.0)
        apiSpeed = SpeechTTSVoiceCatalog.normalizedSpeed(speech.ttsSpeed ?? 1.0)
        apiInstructions = speech.ttsInstructions ?? ""
    }

    private func saveSpeechOptions() {
        settingsStore.update(domain: .speech, summary: String(localized: "speech_output_options_changed")) {
            (speech: inout SpeechSettings) in
            speech.preferredLanguage = systemLanguage
            speech.speechRate = SpeechOutputOptions.normalizedRateMultiplier(systemRate)
            speech.speechPitch = SpeechOutputOptions.normalizedPitch(systemPitch)
            speech.speechVolume = SpeechOutputOptions.normalizedVolume(systemVolume)
            speech.speechPreDelay = SpeechOutputOptions.normalizedDelay(systemPreDelay)
            speech.speechPostDelay = SpeechOutputOptions.normalizedDelay(systemPostDelay)
            speech.ttsSpeed = SpeechTTSVoiceCatalog.normalizedSpeed(apiSpeed)
            speech.ttsInstructions = apiInstructions
        }
    }
}

/// 解析 compositeKey（"{providerId}/{modelId}"）为对应的 provider 与 model。
func resolveCompositeKey(
    _ compositeKey: String,
    in providers: [LLMProvider]
) -> (provider: LLMProvider, model: ModelConfig)? {
    // [S193] 内置系统语音是虚拟 provider/model，不在 providers.json 里；先解析。
    if let system = SystemSpeechCatalog.resolve(compositeKey) { return system }
    let parts = compositeKey.split(separator: "/", maxSplits: 1)
    guard parts.count == 2,
          let providerId = UUID(uuidString: String(parts[0])) else { return nil }
    let modelId = String(parts[1])
    guard let provider = providers.first(where: { $0.id == providerId }),
          let model = provider.models.first(where: { $0.modelId == modelId }) else { return nil }
    return (provider, model)
}

/// 从 compositeKey（"{providerId}/{modelId}"）中提取 modelId 部分。
func modelIdFromCompositeKey(_ compositeKey: String) -> String {
    let parts = compositeKey.split(separator: "/", maxSplits: 1)
    return parts.count == 2 ? String(parts[1]) : compositeKey
}

// MARK: - 模型组 (groups)

struct GroupsSettingsView: View {
    @EnvironmentObject private var appState: AppState
    /// 关闭回调：仅当以全屏封面（如会话页点击模型名）弹出时由调用方传入；
    /// 在「设置」页通过 NavigationLink 进入时为 nil，沿用系统返回按钮。
    var dismissAction: (() -> Void)? = nil
    @State private var groups: [ModelGroup] = SettingsStore.shared.settings.groups
    @State private var sessionSettings: SessionSettings = SettingsStore.shared.settings.session
    @State private var expandedProviderIds: Set<UUID> = []
    @State private var editingProviderModel: ProviderModelSelection?
    @State private var newName: String = ""
    @FocusState private var newNameFocused: Bool
    /// [S158] 「模型选项」标题栏的全局刷新：从各启用供应商的 /models 端点拉取并合并。
    @State private var isRefreshingModels = false
    @State private var modelRefreshError: String?

    var body: some View {
        List {
            Section {
                ForEach($groups) { $g in
                    NavigationLink {
                        ModelGroupEditView(group: $g)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(g.name.isEmpty ? String(localized: "unnamed_group") : g.name)
                                .font(.headline)
                            Text(groupSummary(g))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
                .onDelete { idx in
                    let deletedIds = Set(idx.map { groups[$0].id })
                    groups.remove(atOffsets: idx)
                    clearDeletedAssignments(deletedIds)
                    saveGroups(summary: String(localized: "delete_model_group"))
                    saveAssignments(summary: String(localized: "clear_deleted_model_group_assignments"))
                }

                if groups.isEmpty {
                    Button {
                        newNameFocused = true
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "plus.circle.fill")
                            Text(String(localized: "tap_to_create_model_group"))
                        }
                        .font(.headline)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 9)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                }
            } header: {
                Text(String(localized: "model_group"))
            }

            Section {
                HStack {
                    TextField(String(localized: "new_model_group"), text: $newName)
                        .focused($newNameFocused)
                    Button(String(localized: "add")) {
                        let name = newName.trimmingCharacters(in: .whitespaces)
                        guard !name.isEmpty else { return }
                        groups.append(ModelGroup(name: name, modelIds: []))
                        newName = ""
                        saveGroups(summary: String(localized: "new_model_group"))
                    }
                    .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            } footer: {
                Text(String(localized: "a_model_group_is_saved_immediately_even_if_no_models_are_linked_yet"))
            }

            groupAssignmentsContent
            configuredModelsContent
        }
        .scrollContentBackground(.hidden)
        .background(ThemeBackground(slot: .settings))
        .navigationTitle(String(localized: "model_management"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            // 弹出场景（首页/会话页顶部点击）：保存由 onChange/onDisappear 自动完成，
            // 右上「勾」= 保存并退出；设置页内嵌场景保留系统返回，不显示勾。
            if dismissAction != nil {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        dismissAction?()
                    } label: {
                        Image(systemName: "checkmark")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.primary)
                            .padding(6)
                            .background(.ultraThinMaterial, in: Circle())
                    }
                    .accessibilityLabel(String(localized: "save"))
                }
            }
        }
        .onAppear {
            groups = SettingsStore.shared.settings.groups
            sessionSettings = SettingsStore.shared.settings.session
            normalizeAssignments()
        }
        .onChange(of: groups) { _ in
            saveGroups(summary: String(localized: "edit_model_group"))
        }
        .onChange(of: sessionSettings) { _ in
            saveAssignments(summary: String(localized: "edit_model_group_assignment"))
        }
        .onDisappear {
            saveGroups(summary: String(localized: "save_model_group"))
            saveAssignments(summary: String(localized: "save_model_group_assignment"))
        }
        .sheet(item: $editingProviderModel) { selection in
            NavigationStack {
                CustomModelEditorView(
                    initial: selection.model,
                    provider: selection.provider,
                    isNew: false
                ) { updated in
                    appState.updateProviders { providers in
                        guard let providerIndex = providers.firstIndex(where: { $0.id == selection.provider.id }),
                              let modelIndex = providers[providerIndex].models.firstIndex(where: { $0.id == updated.id }) else {
                            return
                        }
                        providers[providerIndex].models[modelIndex] = updated
                    }
                }
            }
        }
        .alert(String(localized: "model_fetch_failed"), isPresented: Binding(
            get: { modelRefreshError != nil },
            set: { if !$0 { modelRefreshError = nil } }
        )) {
            Button(String(localized: "done"), role: .cancel) { modelRefreshError = nil }
        } message: {
            Text(modelRefreshError ?? "")
        }
    }

    @ViewBuilder
    private var groupAssignmentsContent: some View {
        Section {
            modelSlotPicker(String(localized: "primary_model"), selection: $sessionSettings.mainModel, filter: .chat)
            modelSlotPicker(String(localized: "sub_model"), selection: $sessionSettings.secondaryModel, filter: .chat)
            modelSlotPicker(String(localized: "speech_recognition_model"), selection: $sessionSettings.speechRecognitionModel,
                            filter: .speechRecognition, showsNone: false)
            modelSlotPicker(String(localized: "voice_output"), selection: $sessionSettings.speechOutputModel,
                            filter: .speechOutput, showsNone: false)
            modelSlotPicker(String(localized: "realtime_voice_model"), selection: $sessionSettings.realtimeVoiceModel, filter: .realtimeVoice)
        } header: {
            Text(String(localized: "settings_group"))
        } footer: {
            Text(String(localized: "choose_a_model_group_or_a_single_model_per_purpose_none_means_unspecified_the_secondary_model_also_handles_all_background_tasks_titles_memory_subagents_embedding_etc_subagents_automatically_use_the_secondary_model_no_separate_setup_needed"))
        }
    }

    /// 槽位选择器：模型组优先展示，其后为拉取到的单模型（按名称排序）。
    /// `filter` 决定这个槽位能选什么：主/副=文本输入+输出（主模型多模态 audio input 由能力字段控制）；
    /// 语音识别=纯音频转文字；语音输出=文字进、音频出；实时语音=音频进+音频出。
    /// 语音槽不会出现 DeepSeek 这类只有文本能力的模型；
    /// 模型组也只有“全部成员都满足该能力”时才出现在语音槽里，避免运行时组内回退到不支持语音的模型。
    private func modelSlotPicker(_ title: String, selection: Binding<ModelSelection>, filter: ModelSlotFilter,
                                 showsNone: Bool = true) -> some View {
        Picker(title, selection: selection) {
            if showsNone {
                Text(String(localized: "none")).tag(ModelSelection.none)
            }
            let visibleGroups = groups.filter { groupSupports($0, filter: filter) }
            if !visibleGroups.isEmpty {
                Section(String(localized: "model_groups")) {
                    ForEach(visibleGroups) { group in
                        Text(group.name.isEmpty ? String(localized: "unnamed_group") : group.name)
                            .tag(ModelSelection.group(id: group.id))
                    }
                }
            }
            let models = modelOptions(for: filter)
            if !models.isEmpty {
                Section(String(localized: "individual_models")) {
                    ForEach(models, id: \.tag) { option in
                        Text(option.title).tag(option.tag)
                    }
                }
            }
        }
    }

    /// 所有启用服务商下、满足槽位能力（`ModelSlotFilter`）的可见单模型，按名称排序。
    private func modelOptions(for filter: ModelSlotFilter) -> [(title: String, tag: ModelSelection)] {
        var options: [(title: String, tag: ModelSelection)] = []
        // [S193] 系统 ASR/TTS 虚拟模型与 API 模型同列进候选；filter 决定它们进哪个槽。
        for model in SystemSpeechCatalog.models where filter.accepts(model) {
            options.append((model.resolvedName,
                            .model(compositeKey: "\(SystemSpeechCatalog.providerId.uuidString)/\(model.modelId)")))
        }
        let enabledProviders = appState.providers.filter { $0.isEnabled }
        let showProviderLabel = enabledProviders.count > 1
        for provider in enabledProviders {
            let providerLabel = provider.label.isEmpty ? provider.providerType.defaultLabel : provider.label
            for model in provider.models where !model.hidden && filter.accepts(model) {
                let title = showProviderLabel
                    ? "\(model.resolvedName)（\(providerLabel)）"
                    : model.resolvedName
                options.append((title, .model(compositeKey: "\(provider.id.uuidString)/\(model.modelId)")))
            }
        }
        return options.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    /// 模型组的成员是否全部满足槽位能力。文本槽保持旧行为（所有组合格）；
    /// 语音槽要求至少一个成员，且每个成员都可解析并 capability.accepts。旧 modelIds-only 组兼容回退。
    private func groupSupports(_ group: ModelGroup, filter: ModelSlotFilter) -> Bool {
        if case .chat = filter { return true }
        let keys = groupMemberKeys(group)
        guard !keys.isEmpty else { return false }
        return keys.allSatisfy { key in
            guard let resolved = resolveCompositeKey(key, in: appState.providers) else { return false }
            return filter.accepts(resolved.model)
        }
    }

    private func groupMemberKeys(_ group: ModelGroup) -> [String] {
        if !group.entries.isEmpty { return group.entries.map(\.compositeKey) }
        // 旧数据只有 modelIds：与 ModelGroupEditView 的迁移口径一致，按当前 providers 找回 compositeKey。
        return group.modelIds.compactMap { modelId in
            for provider in appState.providers {
                if let model = provider.models.first(where: { $0.modelId == modelId }) {
                    return "\(provider.id.uuidString)/\(model.modelId)"
                }
            }
            return nil
        }
    }

    @ViewBuilder
    private var configuredModelsContent: some View {
        let enabledProviders = appState.providers.filter { $0.isEnabled }
        let providersWithModels = enabledProviders.filter { provider in
            provider.models.contains(where: { !$0.hidden })
        }

        // [S194] 与 Minis 的 SystemVoiceProvider section 对齐：模型选项里也能看到
        // 内置系统语音的两个虚拟模型（不在 providers.json、不可编辑/不刷 API）。
        Section {
            ForEach(SystemSpeechCatalog.models) { model in
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(model.resolvedName)
                            .font(.body)
                            .foregroundStyle(.primary)
                        ModelCapabilityIconRow(model: model)
                    }
                    Spacer()
                }
            }
        } header: {
            Text(String(localized: "system_speech"))
        }

        Section {
            if enabledProviders.isEmpty {
                Text(String(localized: "no_enabled_providers_yet"))
                    .foregroundStyle(.secondary)
            } else if providersWithModels.isEmpty {
                Text(String(localized: "enabled_providers_have_not_fetched_models_yet"))
                    .foregroundStyle(.secondary)
            } else {
                ForEach(providersWithModels) { provider in
                    DisclosureGroup(
                        isExpanded: providerExpansionBinding(provider.id)
                    ) {
                        let visibleModels = provider.models.filter { !$0.hidden }
                            .sorted { $0.resolvedName.localizedStandardCompare($1.resolvedName) == .orderedAscending }
                        ForEach(visibleModels) { model in
                            Button {
                                editingProviderModel = ProviderModelSelection(
                                    provider: provider,
                                    model: model
                                )
                            } label: {
                                HStack(spacing: 12) {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(model.resolvedName)
                                            .font(.body)
                                            .foregroundStyle(.primary)
                                        // [S195] 副标题模型 ID 行改为模型能力图标（文字/图片/
                                        // 音频/视频/语音识别/语音合成/实时语音）。
                                        ModelCapabilityIconRow(model: model)
                                    }
                                    Spacer()
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(String(format: String(localized: "adjust_model"), model.resolvedName))
                        }
                    } label: {
                        HStack {
                            Text(provider.label.isEmpty ? provider.providerType.defaultLabel : provider.label)
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                            Text("\(provider.models.filter { !$0.hidden }.count) " + String(localized: "model_count_suffix"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        } header: {
            HStack(spacing: 8) {
                Text(String(localized: "model_options"))
                Spacer()
                ModelRefreshTimestampLabel(date: modelSnapshotDate)
                Button {
                    Task { await refreshAllProviderModels() }
                } label: {
                    if isRefreshingModels {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "arrow.clockwise")
                    }
                }
                .buttonStyle(.borderless)
                .disabled(isRefreshingModels || refreshableModelProviders.isEmpty)
                .accessibilityLabel(String(localized: "refresh_label"))
            }
        } footer: {
            Text(String(localized: "tap_a_model_to_open_its_detail_page_and_adjust_parameters_set_the_default_inference_model_as_the_main_model_in_model_groups"))
        }
    }

    private var refreshableModelProviders: [LLMProvider] {
        appState.providers.filter { $0.isEnabled && $0.keyAdded }
    }

    /// 模型选项 header 展示的最近一次成功刷新时间（所有启用 provider 中最新的一次）。
    private var modelSnapshotDate: Date? {
        appState.providers.filter(\.isEnabled).compactMap(\.lastModelRefreshAt).max()
    }

    /// [S158] 与添加/编辑供应商页的刷新共用 ProviderModelFetcher（/models 请求 + 解析 + OpenRouter 补全），
    /// 每个 provider 继续用 ProviderModelMerge.merge 与已有模型并集匹配（不删自定义/旧模型，更新同名模型）。
    /// 不触碰主/副模型槽位与当前默认模型，只更新模型列表。
    @MainActor
    private func refreshAllProviderModels() async {
        guard !isRefreshingModels else { return }
        let targets = refreshableModelProviders
        guard !targets.isEmpty else { return }
        isRefreshingModels = true
        defer { isRefreshingModels = false }
        var failures: [String] = []
        for provider in targets {
            do {
                let fetched = try await ProviderModelFetcher.fetchModels(for: provider)
                appState.updateProviders { providers in
                    guard let i = providers.firstIndex(where: { $0.id == provider.id }) else { return }
                    providers[i].models = ProviderModelMerge.merge(existing: providers[i].models,
                                                                    fetched: fetched,
                                                                    providerType: providers[i].providerType)
                    providers[i].modelFetchError = nil
                    providers[i].modelFetchNotice = nil
                    providers[i].lastModelRefreshAt = Date()
                }
            } catch let failure as ProviderModelFetcher.Failure {
                appState.updateProviders { providers in
                    guard let i = providers.firstIndex(where: { $0.id == provider.id }) else { return }
                    providers[i].modelFetchError = failure.message
                }
                let label = provider.label.isEmpty ? provider.providerType.defaultLabel : provider.label
                failures.append("\(label): \(failure.message)")
            } catch {
                let message = String(format: String(localized: "failed_to_fetch_models_network_or_request_error"),
                                     error.localizedDescription)
                appState.updateProviders { providers in
                    guard let i = providers.firstIndex(where: { $0.id == provider.id }) else { return }
                    providers[i].modelFetchError = message
                }
                let label = provider.label.isEmpty ? provider.providerType.defaultLabel : provider.label
                failures.append("\(label): \(message)")
            }
        }
        modelRefreshError = failures.isEmpty ? nil : failures.joined(separator: "\n")
    }

    private func groupSummary(_ group: ModelGroup) -> String {
        if !group.entries.isEmpty {
            let names = group.entries.map { entry in
                resolveCompositeKey(entry.compositeKey, in: appState.providers)?.model.resolvedName
                    ?? modelIdFromCompositeKey(entry.compositeKey)
            }
            return names.isEmpty ? String(localized: "no_associated_model") : names.joined(separator: ", ")
        }
        return group.modelIds.isEmpty ? String(localized: "no_associated_model") : group.modelIds.joined(separator: ", ")
    }

    private func providerExpansionBinding(_ providerId: UUID) -> Binding<Bool> {
        Binding(
            get: { expandedProviderIds.contains(providerId) },
            set: { isExpanded in
                if isExpanded {
                    expandedProviderIds.insert(providerId)
                } else {
                    expandedProviderIds.remove(providerId)
                }
            }
        )
    }

    private func clearDeletedAssignments(_ deletedIds: Set<UUID>) {
        func clear(_ selection: inout ModelSelection) {
            if let id = selection.groupId, deletedIds.contains(id) {
                selection = .none
            }
        }
        clear(&sessionSettings.mainModel)
        clear(&sessionSettings.secondaryModel)
        clear(&sessionSettings.speechOutputModel)
        clear(&sessionSettings.speechRecognitionModel)
        clear(&sessionSettings.realtimeVoiceModel)
    }

    private func normalizeAssignments() {
        let validGroupIds = Set(groups.map(\.id))
        func normalize(_ selection: inout ModelSelection) {
            switch selection {
            case .none:
                break
            case .group(let id):
                if !validGroupIds.contains(id) { selection = .none }
            case .model(let compositeKey):
                let exists = resolveCompositeKey(compositeKey, in: appState.providers) != nil
                if !exists { selection = .none }
            }
        }
        normalize(&sessionSettings.mainModel)
        normalize(&sessionSettings.secondaryModel)

        // [S193] S189 之前语音识别/输出用 .none 代表系统；现在系统是显式虚拟模型，
        // 老值一次性迁移到 SystemSpeechCatalog（之后这两个槽不再有“无”选项）。
        if sessionSettings.speechRecognitionModel.isNone
            || SystemSpeechCatalog.isLegacySystemSelection(sessionSettings.speechRecognitionModel) {
            sessionSettings.speechRecognitionModel = SystemSpeechCatalog.voiceSelection
        }
        if sessionSettings.speechOutputModel.isNone
            || SystemSpeechCatalog.isLegacySystemSelection(sessionSettings.speechOutputModel) {
            sessionSettings.speechOutputModel = SystemSpeechCatalog.voiceSelection
        }

        // S170：语音槽能力过滤收紧后，旧设置里选的纯文本模型/混合模型组不再允许保留。
        // 不静默留一个“列表里已经不存在的值”，否则 Picker 会显示旧模型名却看不到它。
        func normalizeSpeech(_ selection: inout ModelSelection, filter: ModelSlotFilter) {
            switch selection {
            case .none:
                break
            case .group(let id):
                if let group = groups.first(where: { $0.id == id }), groupSupports(group, filter: filter) {
                    break
                }
                selection = .none
            case .model(let compositeKey):
                if let resolved = resolveCompositeKey(compositeKey, in: appState.providers),
                   filter.accepts(resolved.model) {
                    break
                }
                selection = .none
            }
        }
        normalizeSpeech(&sessionSettings.speechOutputModel, filter: .speechOutput)
        normalizeSpeech(&sessionSettings.speechRecognitionModel, filter: .speechRecognition)
        normalizeSpeech(&sessionSettings.realtimeVoiceModel, filter: .realtimeVoice)
    }

    private func saveGroups(summary: String) {
        guard SettingsStore.shared.settings.groups != groups else { return }
        SettingsStore.shared.set(
            groups,
            domain: .groups,
            summary: summary
        )
    }

    private func saveAssignments(summary: String) {
        let current = SettingsStore.shared.settings.session
        guard current.mainModel != sessionSettings.mainModel ||
                current.secondaryModel != sessionSettings.secondaryModel ||
                current.speechOutputModel != sessionSettings.speechOutputModel ||
                current.speechRecognitionModel != sessionSettings.speechRecognitionModel ||
                current.realtimeVoiceModel != sessionSettings.realtimeVoiceModel else {
            return
        }
        SettingsStore.shared.update(
            domain: .session,
            summary: summary
        ) { (settings: inout SessionSettings) in
            settings.mainModel = sessionSettings.mainModel
            settings.secondaryModel = sessionSettings.secondaryModel
            settings.speechOutputModel = sessionSettings.speechOutputModel
            settings.speechRecognitionModel = sessionSettings.speechRecognitionModel
            settings.realtimeVoiceModel = sessionSettings.realtimeVoiceModel
        }
    }
}
// MARK: - 会话设置 / 语音（入口已从设置主页移除，相关结构体删除；数据域 session/speech 仍保留由 ConfigTool 等使用）

// (DefaultsSettingsView 已并入 通用设置 GeneralSettingsView 的「默认行为」段)
