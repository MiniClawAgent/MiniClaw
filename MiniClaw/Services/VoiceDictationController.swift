import Foundation
import Speech
import AVFoundation
import Combine

/// 长按输入框的语音听写（S166，开发选项 `dev.voiceInput` 控制入口）。
///
/// 它与 `apple_speech` 工具是两条路：工具给模型用，录完再返回一段字符串；
/// 这里是输入框自己的流式听写，负责权限 → 录音 → partial/final 转写 → 交回文本。
/// 本轮先把 Apple 系统识别作为唯一后端；云端语音模型接进来时复用同一个 Request/Result 接口。
@MainActor
final class VoiceDictationController: ObservableObject {
    enum Phase: Equatable {
        case idle
        case requestingPermission
        case listening
        case finishing
        case failed(String)
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var transcript: String = ""
    @Published private(set) var startedAt: Date?
    /// [S176] 最近 12 个 50ms 采样的真实麦克风电平（0...1），驱动语音面板的声波条。
    @Published private(set) var audioLevels: [CGFloat] = Array(repeating: 0, count: VoiceDictationController.audioLevelBarCount)

    var isActive: Bool { phase != .idle }
    /// [S180] 当前这一轮是直接录音（原生音频）而非 Apple 听写：不请求 speech 权限。
    var isRecordingRawAudio: Bool { rawAudioURL != nil }

    private var audioEngine: AVAudioEngine?
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var finalizeTask: Task<Void, Never>?
    private var onFinal: ((String) -> Void)?
    // [S180] 原生音频模式：直接录 WAV 文件，完成时把 URL 交回 ChatView 走附件通道。
    private var onAudioFinal: ((URL) -> Void)?
    private var rawAudioURL: URL?
    private var audioRecorder: AVAudioRecorder?
    // [S190] speechRecognitionModel 选了 API 模型时的云端转写状态；nil → 系统 Apple Speech。
    private var apiRecognitionEndpoint: SpeechModelEndpoint?
    private var apiRecognitionURL: URL?
    private var apiRecognitionTask: Task<Void, Never>?
    private var tapInstalled = false
    /// 抬手直发模式：长按刚满 0.35s 就松手时，finish() 可能发生在权限/引擎尚未 ready 的
    /// requestingPermission 阶段。这里记下待结束请求，startListening 一进入 listening 就立刻 finish。
    private var finishWhenReady = false
    /// 异步权限请求期间用户可能取消/重新开始。用 generation 丢掉上一代回调，
    /// 防止旧 Task 回来时把新一代的 listening 会话当成自己的继续跑。
    private var generation = 0
    private static let audioLevelBarCount = 12
    private var audioLevelMeter: VoiceAudioLevelMeter?
    private var audioLevelTask: Task<Void, Never>?

    // MARK: - 对外入口

    /// 长按识别（或点完成）后开始。成功时把 final 文本交回调用方。
    /// 进入前不要求已聚焦：调用方会先收键盘。
    func begin(onFinal: @escaping (String) -> Void) {
        guard phase == .idle else { return }
        generation &+= 1
        let token = generation
        self.onFinal = onFinal
        self.onAudioFinal = nil
        self.rawAudioURL = nil
        self.apiRecognitionEndpoint = SpeechModelRouting.endpoint(for: .speechRecognition)
        self.apiRecognitionURL = nil
        transcript = ""
        startedAt = Date()
        finishWhenReady = false
        resetAudioLevels()
        phase = .requestingPermission
        AppLogger.shared.info("[Voice] begin token=\(token)", category: "Voice")
        Task { @MainActor [weak self] in
            guard let self, self.generation == token else { return }
            await self.askPermissionsThenStart(token: token)
        }
    }

    /// [S180] 开发者语音选项「发送原生音频」：不调用 Apple 语音识别，
    /// 直接把麦克风录成 WAV（16kHz/16-bit/mono，input_audio 通用），完成时交回 URL。
    func beginRawAudio(destinationURL: URL, onFinal: @escaping (URL) -> Void) {
        guard phase == .idle else { return }
        generation &+= 1
        let token = generation
        self.onFinal = nil
        self.onAudioFinal = onFinal
        self.rawAudioURL = destinationURL
        self.apiRecognitionEndpoint = nil
        self.apiRecognitionURL = nil
        transcript = ""
        startedAt = Date()
        finishWhenReady = false
        resetAudioLevels()
        phase = .requestingPermission
        AppLogger.shared.info("[Voice] begin raw audio token=\(token)", category: "Voice")
        Task { @MainActor [weak self] in
            guard let self, self.generation == token else { return }
            await self.askPermissionsThenStart(token: token)
        }
    }

    /// 结束收音，等识别器给最终结果（自动发送模式由 onFinal 收到非空文本后发送）。
    func finish() {
        if phase == .requestingPermission {
            finishWhenReady = true
            AppLogger.shared.info("[Voice] finish queued (starting)", category: "Voice")
            return
        }
        guard phase == .listening else { return }
        phase = .finishing
        AppLogger.shared.info("[Voice] finish requested", category: "Voice")
        if rawAudioURL != nil {
            finishRawAudioRecording(token: generation)
            return
        }
        if apiRecognitionURL != nil {
            finishAPIRecognition(token: generation)
            return
        }
        stopCapture()
        recognitionRequest?.endAudio()
        scheduleFinalWatchdog()
    }

    /// 取消本次听写：不回调、不发送、不保留转写。
    func cancel() {
        AppLogger.shared.info("[Voice] cancel active=\(isActive)", category: "Voice")
        generation &+= 1
        finalizeTask?.cancel()
        finalizeTask = nil
        stopCapture()
        recognitionTask?.cancel()
        recognitionTask = nil
        recognitionRequest = nil
        apiRecognitionTask?.cancel()
        apiRecognitionTask = nil
        apiRecognitionEndpoint = nil
        discardAPIRecognitionFile()
        onFinal = nil
        onAudioFinal = nil
        finishWhenReady = false
        discardRawAudioFile()
        phase = .idle
        transcript = ""
        startedAt = nil
        resetAudioLevels()
    }

    // MARK: - 权限 / 启动

    private func askPermissionsThenStart(token: Int) async {
        let permissions = PermissionManager.shared
        let mic = await permissions.requestPermission("microphone")
        guard generation == token, phase == .requestingPermission else { return }
        AppLogger.shared.info("[Voice] mic permission=\(mic.rawValue) token=\(token)", category: "Voice")
        guard mic == .authorized else {
            fail(String(localized: "speech_mic_denied"))
            return
        }
        if rawAudioURL == nil && apiRecognitionEndpoint == nil {
            // 原生音频与 API ASR 模式不请求也不使用 Apple speech，只申请麦克风权限。
            let speech = await permissions.requestPermission("speech")
            guard generation == token, phase == .requestingPermission else { return }
            AppLogger.shared.info("[Voice] speech permission=\(speech.rawValue) token=\(token)", category: "Voice")
            guard speech == .authorized else {
                fail(String(localized: "voice_input_speech_denied"))
                return
            }
        }
        startListening(token: token)
    }

    private func startListening(token: Int) {
        guard generation == token, phase == .requestingPermission else { return }
        if let url = rawAudioURL {
            startRawAudioRecording(token: token, url: url)
            return
        }
        if let endpoint = apiRecognitionEndpoint {
            startAPIRecognition(token: token, endpoint: endpoint)
            return
        }
        guard let recognizer = SFSpeechRecognizer() ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US")),
              recognizer.isAvailable else {
            fail(String(localized: "speech_unavailable"))
            return
        }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.taskHint = .dictation
        request.addsPunctuation = true
        request.requiresOnDeviceRecognition = false // 先用 Apple 系统识别；on-device 以后作为能力参数
        recognitionRequest = request
        AppLogger.shared.info("[Voice] recognizer available, task created token=\(token)", category: "Voice")

        recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
            Task { @MainActor [weak self] in
                guard let self, self.generation == token else { return }
                self.handleRecognition(result: result, error: error)
            }
        }

        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            recognitionTask?.cancel()
            recognitionTask = nil
            recognitionRequest = nil
            fail(String(localized: "speech_unavailable"))
            return
        }
        // 不能在这里直接写闭包：写在 @MainActor 方法里的 tap 闭包会被 Swift 6 推断为
        // MainActor，而 Core Audio 在实时线程调用它，首个 buffer 到达即触发隔离断言。
        let meter = VoiceAudioLevelMeter()
        audioLevelMeter = meter
        let tapSink = SpeechAudioTapSink(request, onLevel: { level in meter.store(level) })
        input.installTap(onBus: 0, bufferSize: 1024, format: format,
                         block: SpeechAudioTap.block(for: tapSink))
        tapInstalled = true
        audioEngine = engine

        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.record, mode: .measurement, options: .duckOthers)
            try session.setActive(true, options: .notifyOthersOnDeactivation)
            engine.prepare()
            try engine.start()
            AppLogger.shared.info("[Voice] audio engine started token=\(token)", category: "Voice")
            guard generation == token, phase == .requestingPermission else {
                stopCapture()
                return
            }
            phase = .listening
            AppLogger.shared.info("[Voice] listening token=\(token)", category: "Voice")
            startAudioLevelSampling(meter: meter)
            if finishWhenReady {
                finishWhenReady = false
                finish()
            }
        } catch {
            fail(String(localized: "speech_failed") + error.localizedDescription)
        }
    }

    // MARK: - 识别回调

    private func handleRecognition(result: SFSpeechRecognitionResult?, error: Error?) {
        if let result {
            let text = result.bestTranscription.formattedString
            if text != transcript { transcript = text }
            if result.isFinal {
                AppLogger.shared.info("[Voice] final result chars=\(text.count) token=\(generation)", category: "Voice")
                complete(with: text)
                return
            }
        }
        guard let error else { return }
        AppLogger.shared.warn("[Voice] recognition error phase=\(String(describing: phase)) error=\(error.localizedDescription) token=\(generation)", category: "Voice")
        // 点完成后，识别器有时先给一个错误（如无语音/取消类错误）而不给 isFinal。
        // 已有 partial 文本时接受它，别把用户已经说出的内容丢掉。
        if phase == .finishing {
            let text = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty {
                fail(String(localized: "speech_no_speech"))
            } else {
                complete(with: text)
            }
        } else if phase == .listening {
            fail(String(localized: "speech_failed") + error.localizedDescription)
        }
    }

    private func scheduleFinalWatchdog() {
        finalizeTask?.cancel()
        finalizeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard !Task.isCancelled, let self, self.phase == .finishing else { return }
            let text = self.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty {
                self.fail(String(localized: "speech_no_speech"))
            } else {
                self.complete(with: text)
            }
        }
    }

    private func complete(with raw: String) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        AppLogger.shared.info("[Voice] complete chars=\(text.count) phase=\(String(describing: phase))", category: "Voice")
        guard !text.isEmpty else {
            fail(String(localized: "speech_no_speech"))
            return
        }
        guard phase != .idle, phase != .requestingPermission else { return }
        generation &+= 1 // 忽略识别器随后可能补发的回调
        finalizeTask?.cancel()
        finalizeTask = nil
        stopCapture()
        recognitionTask = nil
        recognitionRequest = nil
        apiRecognitionTask?.cancel()
        apiRecognitionTask = nil
        apiRecognitionEndpoint = nil
        discardAPIRecognitionFile()
        transcript = text
        startedAt = nil
        finishWhenReady = false
        phase = .idle
        resetAudioLevels()
        let callback = onFinal
        onFinal = nil
        callback?(text)
    }

    private func fail(_ message: String) {
        guard phase != .idle else { return }
        AppLogger.shared.warn("[Voice] fail \(message)", category: "Voice")
        generation &+= 1
        finalizeTask?.cancel()
        finalizeTask = nil
        stopCapture()
        recognitionTask?.cancel()
        recognitionTask = nil
        recognitionRequest = nil
        apiRecognitionTask?.cancel()
        apiRecognitionTask = nil
        apiRecognitionEndpoint = nil
        discardAPIRecognitionFile()
        onFinal = nil
        onAudioFinal = nil
        discardRawAudioFile()
        startedAt = nil
        finishWhenReady = false
        phase = .failed(message)
        resetAudioLevels()
    }

    // MARK: - [S180] 原生音频录音

    private func startRawAudioRecording(token: Int, url: URL) {
        guard generation == token, phase == .requestingPermission else { return }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.record, mode: .measurement, options: .duckOthers)
            try session.setActive(true, options: .notifyOthersOnDeactivation)
            let settings: [String: Any] = [
                AVFormatIDKey: Int(kAudioFormatLinearPCM),
                AVSampleRateKey: 16_000.0,
                AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false
            ]
            let recorder = try AVAudioRecorder(url: url, settings: settings)
            recorder.isMeteringEnabled = true
            guard recorder.record() else {
                fail(String(localized: "speech_failed"))
                return
            }
            audioRecorder = recorder
            phase = .listening
            AppLogger.shared.info("[Voice] raw audio recording token=\(token)", category: "Voice")
            startRawAudioLevelSampling(recorder)
            if finishWhenReady {
                finishWhenReady = false
                finish()
            }
        } catch {
            fail(String(localized: "speech_failed") + error.localizedDescription)
        }
    }

    private func finishRawAudioRecording(token: Int) {
        guard generation == token, let url = rawAudioURL else { return }
        let duration = audioRecorder?.currentTime ?? 0
        stopCapture()
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue ?? 0
        guard duration > 0.05, size > 44 else {
            discardRawAudioFile()
            fail(String(localized: "speech_no_speech"))
            return
        }
        AppLogger.shared.info("[Voice] raw audio ready duration=\(String(format: "%.1f", duration)) size=\(size) token=\(token)", category: "Voice")
        generation &+= 1
        finalizeTask?.cancel()
        finalizeTask = nil
        transcript = ""
        startedAt = nil
        finishWhenReady = false
        rawAudioURL = nil
        phase = .idle
        resetAudioLevels()
        let callback = onAudioFinal
        onAudioFinal = nil
        callback?(url)
    }

    // MARK: - [S190] API 语音识别（speechRecognitionModel 非 .none）

    private func startAPIRecognition(token: Int, endpoint: SpeechModelEndpoint) {
        guard generation == token, phase == .requestingPermission else { return }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("miniclaw-asr-\(UUID().uuidString).wav")
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.record, mode: .measurement, options: .duckOthers)
            try session.setActive(true, options: .notifyOthersOnDeactivation)
            let settings: [String: Any] = [
                AVFormatIDKey: Int(kAudioFormatLinearPCM),
                AVSampleRateKey: 16_000.0,
                AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false
            ]
            let recorder = try AVAudioRecorder(url: url, settings: settings)
            recorder.isMeteringEnabled = true
            guard recorder.record() else {
                try? FileManager.default.removeItem(at: url)
                fail(String(localized: "speech_failed"))
                return
            }
            audioRecorder = recorder
            apiRecognitionURL = url
            phase = .listening
            AppLogger.shared.info("[Voice] api asr recording token=\(token) provider=\(endpoint.providerType.rawValue) model=\(endpoint.modelId)", category: "Voice")
            startRawAudioLevelSampling(recorder)
            if finishWhenReady {
                finishWhenReady = false
                finish()
            }
        } catch {
            try? FileManager.default.removeItem(at: url)
            fail(String(localized: "speech_failed") + error.localizedDescription)
        }
    }

    private func finishAPIRecognition(token: Int) {
        guard generation == token, let url = apiRecognitionURL,
              let endpoint = apiRecognitionEndpoint else { return }
        let duration = audioRecorder?.currentTime ?? 0
        stopCapture()
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue ?? 0
        guard duration > 0.05, size > 44 else {
            discardAPIRecognitionFile()
            fail(String(localized: "speech_no_speech"))
            return
        }
        AppLogger.shared.info("[Voice] api asr request duration=\(String(format: "%.1f", duration)) size=\(size) token=\(token)", category: "Voice")
        finalizeTask?.cancel()
        finalizeTask = nil
        phase = .finishing
        apiRecognitionTask = Task { @MainActor [weak self] in
            do {
                let text = try await SpeechAPIClient.transcribe(fileURL: url, endpoint: endpoint)
                guard let self, self.generation == token, self.phase == .finishing else { return }
                self.apiRecognitionTask = nil
                self.discardAPIRecognitionFile()
                self.complete(with: text)
            } catch {
                guard let self, self.generation == token, self.phase == .finishing else { return }
                self.apiRecognitionTask = nil
                self.fail(String(localized: "speech_failed") + error.localizedDescription)
            }
        }
    }

    private func discardAPIRecognitionFile() {
        if let url = apiRecognitionURL {
            try? FileManager.default.removeItem(at: url)
        }
        apiRecognitionURL = nil
    }

    private func startRawAudioLevelSampling(_ recorder: AVAudioRecorder) {
        audioLevelTask?.cancel()
        audioLevelTask = Task { @MainActor [weak self, weak recorder] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 50_000_000)
                guard !Task.isCancelled, let self, let recorder else { return }
                guard self.phase == .listening else { return }
                recorder.updateMeters()
                let db = recorder.averagePower(forChannel: 0)
                self.pushAudioLevel(CGFloat(max(0, min(1, (db + 55) / 55))))
            }
        }
    }

    private func discardRawAudioFile() {
        if let url = rawAudioURL {
            try? FileManager.default.removeItem(at: url)
            AppLogger.shared.info("[Voice] raw audio discarded", category: "Voice")
        }
        rawAudioURL = nil
    }

    private func pushAudioLevel(_ raw: CGFloat) {
        var next = audioLevels
        if next.count != Self.audioLevelBarCount {
            next = Array(repeating: 0, count: Self.audioLevelBarCount)
        }
        next.removeFirst()
        next.append(max(0, min(1, raw)))
        audioLevels = next
    }

    private func startAudioLevelSampling(meter: VoiceAudioLevelMeter) {
        audioLevelTask?.cancel()
        audioLevelTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 50_000_000)
                guard !Task.isCancelled, let self else { return }
                guard self.phase == .listening else { return }
                self.pushAudioLevel(meter.current())
            }
        }
    }

    private func resetAudioLevels() {
        audioLevels = Array(repeating: 0, count: Self.audioLevelBarCount)
    }

    private func stopCapture() {
        audioLevelTask?.cancel()
        audioLevelTask = nil
        audioLevelMeter = nil
        if tapInstalled, let engine = audioEngine {
            engine.inputNode.removeTap(onBus: 0)
            tapInstalled = false
        }
        audioRecorder?.stop()
        audioRecorder = nil
        audioEngine?.stop()
        audioEngine = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}

/// Core Audio 线程写、主线程每 50ms 读的实时电平盒子。
private final class VoiceAudioLevelMeter: @unchecked Sendable {
    private let lock = NSLock()
    private var latest: CGFloat = 0

    func store(_ level: Float) {
        lock.lock()
        latest = CGFloat(max(0, min(1, level)))
        lock.unlock()
    }

    func current() -> CGFloat {
        lock.lock()
        let value = latest
        lock.unlock()
        return value
    }
}


/// 听写结果并入输入框的纯规则（QA 可复算，不依赖麦克风）。
enum VoiceTranscriptComposer {
    /// 已有草稿留着；语音转写追加在后面。空草稿直接等于转写，草稿末尾已有空白就不再加空格。
    static func append(_ transcript: String, to draft: String) -> String {
        let spoken = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !spoken.isEmpty else { return draft }
        if draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return spoken }
        if draft.hasSuffix(" ") || draft.hasSuffix("\n") { return draft + spoken }
        return draft + " " + spoken
    }
}


/// 输入框「长按进入语音」的唯一入口条件（QA 可测）：
/// 只在语音开关开、**输入框未展开**（无键盘、无附件面板、非双行编辑态）且当前不在语音会话时允许。
/// 展开态长按必须留给系统文本选择/复制粘贴菜单，不能抢成语音。
enum VoiceInputEntryPolicy {
    static func allowsLongPress(voiceInputEnabled: Bool, isInputExpanded: Bool, voiceIsActive: Bool) -> Bool {
        voiceInputEnabled && !isInputExpanded && !voiceIsActive
    }
}

// MARK: - [S190] 语音识别 / 语音输出 API 适配

/// 从模型槽位解析出的语音 API 端点（provider 决定走 DeepSeek tools 还是 OpenAI 标准音频端点）。
struct SpeechModelEndpoint: Sendable {
    let providerType: ProviderType
    let baseURL: String
    let apiKey: String
    let modelId: String
    let customHeaders: [String: String]
    let azureEnabled: Bool

    var usesDeepSeekToolsAPI: Bool {
        providerType == .deepSeek || baseURL.lowercased().contains("deepseek.com")
    }

    func url(_ path: String) -> URL? {
        URL(string: baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/" + path)
    }
}

extension SpeechModelRouting {
    /// [S237] 语音槽映射的唯一判定：未指定或系统虚拟模型（含 S193 旧 key）→ 系统 Apple；
    /// 其余选择才进入 API endpoint 解析。
    nonisolated static func usesSystemSpeech(_ selection: ModelSelection) -> Bool {
        selection.isNone || SystemSpeechCatalog.isSystemSelection(selection)
    }
}

@MainActor
enum SpeechModelRouting {
    /// 语音识别/输出槽为 .none 时返回 nil → 调用方走系统 Apple Speech / AVSpeechSynthesizer。
    static func endpoint(for purpose: ModelGroupPurpose) -> SpeechModelEndpoint? {
        let session = SettingsStore.shared.settings.session
        let selection: ModelSelection
        switch purpose {
        case .speechRecognition: selection = session.speechRecognitionModel
        case .speechOutput: selection = session.speechOutputModel
        default: return nil
        }
        // [S193/S237] .none 或显式选中的系统虚拟模型（system-voice / 旧 system-asr/tts）都走系统 Apple；
        // 不要把它送进 resolveModelRoutingPlan（虚拟 provider 不在 providers 数组里，会误回落主模型）。
        guard !usesSystemSpeech(selection) else { return nil }
        guard let appState = AppState.shared,
              let plan = appState.resolveModelRoutingPlan(for: purpose),
              let route = plan.endpoints.first,
              let provider = appState.providers.first(where: { $0.id == route.providerId }) else {
            return nil
        }
        let raw = provider.customBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let configured = raw.isEmpty ? provider.providerType.defaultBaseURL : raw
        var base = configured.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        if base.hasSuffix("/v1") { base.removeLast(3) }
        while base.hasSuffix("/") { base.removeLast() }
        guard !base.isEmpty else { return nil }
        return SpeechModelEndpoint(providerType: provider.providerType,
                                   baseURL: base,
                                   apiKey: route.apiKey,
                                   modelId: route.modelId,
                                   customHeaders: provider.customHeaders,
                                   azureEnabled: provider.azureEnabled)
    }
}

enum SpeechAPIClientError: LocalizedError {
    case invalidConfiguration
    case invalidResponse
    case http(status: Int, message: String)
    case emptyText

    var errorDescription: String? {
        switch self {
        case .invalidConfiguration: return "语音服务未配置或供应商不支持"
        case .invalidResponse: return "语音服务返回格式异常"
        case .http(let status, let message): return "语音服务请求失败 HTTP \(status): \(message)"
        case .emptyText: return "语音转写结果为空"
        }
    }
}

enum SpeechAPIClient {
    private static func standardHeaders(for endpoint: SpeechModelEndpoint, request: inout URLRequest) {
        request.setValue("Bearer \(endpoint.apiKey)", forHTTPHeaderField: "Authorization")
        if endpoint.azureEnabled {
            request.setValue(endpoint.apiKey, forHTTPHeaderField: "api-key")
        }
        for (key, value) in endpoint.customHeaders {
            request.setValue(value, forHTTPHeaderField: key)
        }
    }

    private static func errorText(from data: Data, status: Int) -> String {
        if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let error = object["error"] as? [String: Any],
               let message = error["message"] as? String { return message }
            if let message = object["message"] as? String { return message }
        }
        let text = String(data: data, encoding: .utf8) ?? ""
        return String(text.prefix(300))
    }

    static func transcriptionPath(for endpoint: SpeechModelEndpoint) -> String {
        endpoint.usesDeepSeekToolsAPI ? "v1/tools/asr" : "v1/audio/transcriptions"
    }

    static func speechPath(for endpoint: SpeechModelEndpoint) -> String {
        endpoint.usesDeepSeekToolsAPI ? "v1/tools/tts" : "v1/audio/speech"
    }

    /// 语音转文字：DeepSeek 用 /v1/tools/asr（multipart 只带 file）；
    /// 其它 OpenAI 兼容供应商用 /v1/audio/transcriptions（额外带 model）。
    static func transcribe(fileURL: URL, endpoint: SpeechModelEndpoint) async throws -> String {
        let fileData = try Data(contentsOf: fileURL)
        guard !fileData.isEmpty else { throw SpeechAPIClientError.emptyText }
        let boundary = "Boundary-\(UUID().uuidString)"
        var body = Data()
        func append(_ string: String) { body.append(Data(string.utf8)) }
        append("--\(boundary)\r\n")
        append("Content-Disposition: form-data; name=\"file\"; filename=\"audio.wav\"\r\n")
        append("Content-Type: audio/wav\r\n\r\n")
        body.append(fileData)
        append("\r\n")
        if !endpoint.usesDeepSeekToolsAPI {
            append("--\(boundary)\r\n")
            append("Content-Disposition: form-data; name=\"model\"\r\n\r\n")
            append(endpoint.modelId)
            append("\r\n")
            append("--\(boundary)\r\n")
            append("Content-Disposition: form-data; name=\"response_format\"\r\n\r\njson\r\n")
        }
        append("--\(boundary)--\r\n")

        let path = transcriptionPath(for: endpoint)
        guard let url = endpoint.url(path) else { throw SpeechAPIClientError.invalidConfiguration }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 180
        request.httpBody = body
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        standardHeaders(for: endpoint, request: &request)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw SpeechAPIClientError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else {
            throw SpeechAPIClientError.http(status: http.statusCode, message: errorText(from: data, status: http.statusCode))
        }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let text = object["text"] as? String else {
            throw SpeechAPIClientError.invalidResponse
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw SpeechAPIClientError.emptyText }
        return trimmed
    }

    /// 文字转语音：DeepSeek 用 /v1/tools/tts（无 model 字段，voice_id=stella，wav）；
    /// 其它 OpenAI 兼容供应商用 /v1/audio/speech（model/input/voice=alloy/response_format=wav）。
    /// [S236] 按 OpenAI 语音合成 / DeepSeek 语音合成文档组装请求体。
    /// DeepSeek: text + voice_id(stella/tide) + format(wav) + filter_markdown(默认 true)，无 speed/语言参数。
    /// OpenAI 兼容: model + input + voice + response_format(wav) + speed(0.25–4.0)；
    /// instructions 仅对 gpt-4o-mini-tts 系列发送（tts-1/tts-1-hd 不支持）。
    static func speechPayload(
        text: String,
        endpoint: SpeechModelEndpoint,
        options: SpeechSynthesisOptions = SpeechSynthesisOptions()
    ) -> [String: Any] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if endpoint.usesDeepSeekToolsAPI {
            return [
                "text": trimmed,
                "voice_id": options.voice ?? SpeechTTSVoiceCatalog.defaultDeepSeekVoice,
                "format": options.format ?? "wav",
                "filter_markdown": options.filterMarkdown ?? true,
            ]
        }
        var payload: [String: Any] = [
            "model": endpoint.modelId,
            "input": trimmed,
            "voice": options.voice ?? SpeechTTSVoiceCatalog.defaultOpenAIVoice,
            "response_format": options.format ?? "wav",
            "speed": SpeechTTSVoiceCatalog.normalizedSpeed(options.speed ?? SpeechTTSVoiceCatalog.defaultSpeed),
        ]
        if let instructions = options.instructions?.trimmingCharacters(in: .whitespacesAndNewlines),
           !instructions.isEmpty,
           SpeechTTSVoiceCatalog.supportsInstructions(endpoint) {
            payload["instructions"] = instructions
        }
        return payload
    }

    static func synthesize(
        text: String,
        endpoint: SpeechModelEndpoint,
        options: SpeechSynthesisOptions = SpeechSynthesisOptions()
    ) async throws -> Data {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw SpeechAPIClientError.emptyText }
        let payload = speechPayload(text: trimmed, endpoint: endpoint, options: options)
        let path = speechPath(for: endpoint)
        guard let url = endpoint.url(path) else { throw SpeechAPIClientError.invalidConfiguration }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 180
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        standardHeaders(for: endpoint, request: &request)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw SpeechAPIClientError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else {
            throw SpeechAPIClientError.http(status: http.statusCode, message: errorText(from: data, status: http.statusCode))
        }
        guard !data.isEmpty else { throw SpeechAPIClientError.invalidResponse }
        return data
    }
}

/// [S190] 语音输出：speechOutputModel 为 .none 时走系统 AVSpeechSynthesizer；
/// 选择了 API 模型时按 provider 适配 DeepSeek/OpenAI TTS 并播放返回的音频。
@MainActor
final class SpeechOutputService {
    static let shared = SpeechOutputService()
    private let synthesizer = AVSpeechSynthesizer()
    private var audioPlayer: AVAudioPlayer?
    /// [S236] stop()/新 speak 使上一笔在途 API 请求的结果失效，避免关闭开关/离开会话后延迟出声。
    private var playbackGeneration = 0
    /// [S239] 流式正文朗读：API 路径按块串行合成播放；系统路径直接向 synthesizer 排队。
    private var streamingQueue: [String] = []
    private var streamingTask: Task<Void, Never>?

    private init() {}

    private func speechOptions(for endpoint: SpeechModelEndpoint) -> SpeechSynthesisOptions {
        let speech = SettingsStore.shared.settings.speech
        return SpeechSynthesisOptions(
            voice: SpeechTTSVoiceCatalog.effectiveVoice(stored: speech.ttsVoiceID, endpoint: endpoint),
            speed: SpeechTTSVoiceCatalog.normalizedSpeed(speech.ttsSpeed ?? SpeechTTSVoiceCatalog.defaultSpeed),
            instructions: speech.ttsInstructions,
            filterMarkdown: speech.ttsFilterMarkdown ?? true,
            format: SpeechTTSVoiceCatalog.effectiveFormat(stored: speech.ttsFormat, endpoint: endpoint)
        )
    }

    /// [S237/S238] 系统语音路径：ASR 录音后 audio session 可能是 record/inactive，播前切到 playback
    /// 并激活；否则 AVSpeechSynthesizer 在部分情况下会无声。同时套用音色/语速/音高/音量/前后停顿。
    private func makeSystemUtterance(text: String, language: String?, rate: Float) -> AVSpeechUtterance {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
        try? session.setActive(true)
        synthesizer.usesApplicationAudioSession = true
        let speech = SettingsStore.shared.settings.speech
        let utterance = AVSpeechUtterance(string: text)
        if !speech.voiceIdentifier.isEmpty, let chosen = AVSpeechSynthesisVoice(identifier: speech.voiceIdentifier) {
            utterance.voice = chosen
        } else if let language {
            utterance.voice = AVSpeechSynthesisVoice(language: language)
        }
        utterance.rate = max(0.0, min(1.0, rate))
        utterance.pitchMultiplier = Float(SpeechOutputOptions.normalizedPitch(speech.speechPitch ?? 1.0))
        utterance.volume = Float(SpeechOutputOptions.normalizedVolume(speech.speechVolume ?? 1.0))
        utterance.preUtteranceDelay = SpeechOutputOptions.normalizedDelay(speech.speechPreDelay ?? 0.0)
        utterance.postUtteranceDelay = SpeechOutputOptions.normalizedDelay(speech.speechPostDelay ?? 0.0)
        return utterance
    }

    private func activatePlaybackSession() {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, options: [])
        try? AVAudioSession.sharedInstance().setActive(true)
    }

    func speak(text: String, language: String?, rate: Float) async throws {
        // 语音输出页与工具可能连续触发：先停掉上一段，避免系统 TTS 排队或两个 API 音频重叠。
        stop()
        let generation = playbackGeneration
        if let endpoint = SpeechModelRouting.endpoint(for: .speechOutput) {
            let options = speechOptions(for: endpoint)
            let path = SpeechAPIClient.speechPath(for: endpoint)
            AppLogger.shared.info("[Voice] tts api request provider=\(endpoint.providerType.rawValue) model=\(endpoint.modelId) path=\(path) chars=\(text.count) voice=\(options.voice ?? "-") speed=\(String(format: "%.2f", options.speed ?? SpeechTTSVoiceCatalog.defaultSpeed)) format=\(options.format ?? "wav") filter_markdown=\(options.filterMarkdown ?? true)", category: "Voice")
            do {
                let data = try await SpeechAPIClient.synthesize(text: text, endpoint: endpoint, options: options)
                guard generation == playbackGeneration else { return }
                let playbackData = options.format == "pcm"
                    ? SpeechOutputOptions.wrapPCM16MonoAsWAV(data)
                    : data
                let player = try AVAudioPlayer(data: playbackData)
                activatePlaybackSession()
                player.prepareToPlay()
                audioPlayer = player
                player.play()
                AppLogger.shared.info("[Voice] tts api played bytes=\(data.count)", category: "Voice")
            } catch {
                if Task.isCancelled { throw CancellationError() }
                AppLogger.shared.warn("[Voice] tts api failed provider=\(endpoint.providerType.rawValue) model=\(endpoint.modelId) path=\(path) error=\(error.localizedDescription)", category: "Voice")
                throw error
            }
        } else {
            let utterance = makeSystemUtterance(text: text, language: language, rate: rate)
            synthesizer.speak(utterance)
            AppLogger.shared.info("[Voice] tts system chars=\(text.count) language=\(language ?? "auto") rate=\(String(format: "%.2f", utterance.rate)) pitch=\(String(format: "%.2f", utterance.pitchMultiplier)) volume=\(String(format: "%.2f", utterance.volume)) pre=\(String(format: "%.1f", utterance.preUtteranceDelay)) post=\(String(format: "%.1f", utterance.postUtteranceDelay))", category: "Voice")
        }
    }

    /// [S239] 流式正文朗读：不 stop 当前队列，把已经切好的正文块追加到播放端。
    /// 系统 TTS 由 AVSpeechSynthesizer 自己排队；API TTS 串行请求并等待每段时长后再播下一段。
    func enqueueStreamingSpeech(text: String, language: String?, rate: Float) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if SpeechModelRouting.endpoint(for: .speechOutput) == nil {
            let utterance = makeSystemUtterance(text: trimmed, language: language, rate: rate)
            synthesizer.speak(utterance)
            AppLogger.shared.info("[Voice] tts stream system enqueue chars=\(trimmed.count)", category: "Voice")
        } else {
            streamingQueue.append(trimmed)
            startStreamingQueueIfNeeded()
        }
    }

    private func startStreamingQueueIfNeeded() {
        guard streamingTask == nil else { return }
        let generation = playbackGeneration
        streamingTask = Task { @MainActor [weak self] in
            await self?.drainStreamingQueue(generation: generation)
        }
    }

    private func drainStreamingQueue(generation: Int) async {
        while generation == playbackGeneration, !Task.isCancelled {
            guard !streamingQueue.isEmpty else { break }
            let text = streamingQueue.removeFirst()
            guard let endpoint = SpeechModelRouting.endpoint(for: .speechOutput) else { break }
            let options = speechOptions(for: endpoint)
            do {
                let data = try await SpeechAPIClient.synthesize(text: text, endpoint: endpoint, options: options)
                guard generation == playbackGeneration, !Task.isCancelled else { return }
                let playbackData = options.format == "pcm"
                    ? SpeechOutputOptions.wrapPCM16MonoAsWAV(data)
                    : data
                let player = try AVAudioPlayer(data: playbackData)
                activatePlaybackSession()
                player.prepareToPlay()
                audioPlayer = player
                player.play()
                AppLogger.shared.info("[Voice] tts api stream played bytes=\(data.count) chars=\(text.count)", category: "Voice")
                let wait = max(0.05, player.duration + 0.05)
                try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            } catch is CancellationError {
                return
            } catch {
                if Task.isCancelled { return }
                AppLogger.shared.warn("[Voice] tts api stream failed provider=\(endpoint.providerType.rawValue) model=\(endpoint.modelId) error=\(error.localizedDescription)", category: "Voice")
            }
        }
        if generation == playbackGeneration { streamingTask = nil }
    }

    /// [S235-S239] 关闭自动朗读 / 离开会话 / 新一段开始前，停止当前系统朗读或 API 播放/队列。
    func stop() {
        playbackGeneration &+= 1
        streamingTask?.cancel()
        streamingTask = nil
        streamingQueue.removeAll()
        synthesizer.stopSpeaking(at: .immediate)
        audioPlayer?.stop()
        audioPlayer = nil
    }
}

/// [S236/S239] 自动朗读的整段 fallback 规则（正文没有走过流式事件时使用）。
/// 只朗读正常完成的 assistant 回复：用户停止、异常中断、错误消息和流式中消息都不走整段 fallback；
/// 优先最终轮答复 previewText（不含工具过程叙述），缺失时回退 content。
enum AutoReadReplyPolicy {
    static func readableText(from message: ChatMessage) -> String? {
        guard message.role == .assistant,
              message.phase == .finished,
              message.wasStopped != true,
              !message.wasInterrupted,
              message.errorText == nil else { return nil }
        let preview = message.previewText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let fallback = message.content.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = preview.isEmpty ? fallback : preview
        return text.isEmpty ? nil : text
    }
}

/// [S239] 流式正文切块：句末标点/换行即切；无标点时攒到 40 字也切，避免等整段完成。
/// 最后一块在回复完成时 flush；空白块丢弃。
enum SpeechStreamChunker {
    static let maxChunkLength = 40
    private static let terminators: Set<Character> = ["。", "！", "？", "!", "?", ";", "；", "\n"]

    static func split(_ text: String, isFinal: Bool) -> (chunks: [String], remainder: String) {
        var chunks: [String] = []
        var buffer = ""
        for ch in text {
            buffer.append(ch)
            let trimmed = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
            if terminators.contains(ch) {
                if !trimmed.isEmpty { chunks.append(trimmed) }
                buffer = ""
            } else if buffer.count >= maxChunkLength {
                if !trimmed.isEmpty { chunks.append(trimmed) }
                buffer = ""
            }
        }
        if isFinal {
            let trimmed = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { chunks.append(trimmed) }
            return (chunks, "")
        }
        return (chunks, buffer)
    }
}

/// [S244] 语音输出模板试听：用户可输入自定义文字；空/全空白时回落到固定模板。
enum SpeechOutputTemplatePolicy {
    static let defaultText = "你好，我是MiniClaw你的智能助手。"

    static func playbackText(_ userInput: String) -> String {
        let trimmed = userInput.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? defaultText : trimmed
    }
}

/// [S235] 语音输出页的纯参数换算：UI 的语速倍率 1.0× = Apple 默认 0.5，范围 0.5×–1.5×。
enum SpeechOutputOptions {
    static let rateMultiplierRange: ClosedRange<Double> = 0.5...1.5
    static let defaultRateMultiplier: Double = 1.0

    static func normalizedRateMultiplier(_ value: Double) -> Double {
        min(rateMultiplierRange.upperBound, max(rateMultiplierRange.lowerBound, value))
    }

    static func appleSpeechRate(_ multiplier: Double) -> Float {
        Float(normalizedRateMultiplier(multiplier) * 0.5)
    }

    /// SpeechSettings.preferredLanguage 的 auto 表示跟随系统语音（传 nil 给 AVSpeechSynthesisVoice）。
    static func appleLanguage(_ preference: String) -> String? {
        let trimmed = preference.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "auto" else { return nil }
        return trimmed
    }

    /// [S238] AVSpeechUtterance 的可调范围（Apple 文档：pitchMultiplier 0.5–2.0，volume 0–1）。
    static let pitchRange: ClosedRange<Double> = 0.5...2.0
    static let volumeRange: ClosedRange<Double> = 0.0...1.0
    static let delayRange: ClosedRange<Double> = 0.0...2.0

    static func normalizedPitch(_ value: Double) -> Double {
        min(pitchRange.upperBound, max(pitchRange.lowerBound, value))
    }

    static func normalizedVolume(_ value: Double) -> Double {
        min(volumeRange.upperBound, max(volumeRange.lowerBound, value))
    }

    static func normalizedDelay(_ value: Double) -> Double {
        min(delayRange.upperBound, max(delayRange.lowerBound, value))
    }

    /// [S241] AVSpeechSynthesisVoice.speechVoices 枚举成本高：全进程只取一次并排序缓存。
    /// SpeechOutputView 不再在每次 body / Picker getter 里重新枚举它。
    private static let allSystemVoiceOptionsCache: [SpeechSystemVoiceOption] = {
        let started = CFAbsoluteTimeGetCurrent()
        let voices = AVSpeechSynthesisVoice.speechVoices()
            .map { SpeechSystemVoiceOption(id: $0.identifier,
                                            title: "\($0.name) · \($0.language)",
                                            language: $0.language) }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        let ms = (CFAbsoluteTimeGetCurrent() - started) * 1000
        AppLogger.shared.info("[Voice] system voice catalog loaded count=\(voices.count) ms=\(String(format: "%.0f", ms))", category: "Voice")
        return voices
    }()

    static func allSystemVoices() -> [SpeechSystemVoiceOption] {
        allSystemVoiceOptionsCache
    }

    static func systemVoices(languagePreference: String = "auto",
                             filterByLanguage: Bool = false) -> [SpeechSystemVoiceOption] {
        let all = allSystemVoices()
        guard filterByLanguage else { return all }
        return filterSystemVoices(all, languagePreference: languagePreference)
    }

    /// [S240] 音色语言过滤：按基础语言码匹配（zh-CN/zh-TW 都属中文，en-US/en-GB 都属英文）。
    /// auto/空 = 跟随系统首选语言；显式 zh-CN/en-US 时按其基础语言过滤。
    static func systemVoiceLanguageBase(_ preference: String) -> String {
        let trimmed = preference.trimmingCharacters(in: .whitespacesAndNewlines)
        let effective: String
        if trimmed.isEmpty || trimmed == "auto" {
            effective = Locale.preferredLanguages.first ?? Locale.current.identifier
        } else {
            effective = trimmed
        }
        let normalized = effective.replacingOccurrences(of: "_", with: "-")
        return normalized.split(separator: "-").first.map { String($0).lowercased() } ?? ""
    }

    static func filterSystemVoices(_ voices: [SpeechSystemVoiceOption],
                                   languagePreference: String) -> [SpeechSystemVoiceOption] {
        let base = systemVoiceLanguageBase(languagePreference)
        guard !base.isEmpty else { return voices }
        return voices.filter {
            $0.language.replacingOccurrences(of: "_", with: "-")
                .split(separator: "-").first.map { String($0).lowercased() } == base
        }
    }

    /// [S238] DeepSeek pcm 24kHz/16bit/mono 与 OpenAI pcm 24kHz PCM16 mono 都是无头裸流；
    /// AVAudioPlayer(data:) 需要容器，这里加 44 字节 WAV header 后再播放。
    static func wrapPCM16MonoAsWAV(_ pcm: Data, sampleRate: Int = 24000) -> Data {
        var out = Data()
        func le16(_ value: UInt16) {
            var v = value.littleEndian
            withUnsafeBytes(of: &v) { out.append(contentsOf: $0) }
        }
        func le32(_ value: UInt32) {
            var v = value.littleEndian
            withUnsafeBytes(of: &v) { out.append(contentsOf: $0) }
        }
        let dataSize = UInt32(pcm.count)
        let channels: UInt16 = 1
        let bits: UInt16 = 16
        let blockAlign = channels * (bits / 8)
        let byteRate = UInt32(sampleRate) * UInt32(blockAlign)
        out.append(contentsOf: Array("RIFF".utf8))
        le32(36 + dataSize)
        out.append(contentsOf: Array("WAVE".utf8))
        out.append(contentsOf: Array("fmt ".utf8))
        le32(16)
        le16(1) // PCM
        le16(channels)
        le32(UInt32(sampleRate))
        le32(byteRate)
        le16(blockAlign)
        le16(bits)
        out.append(contentsOf: Array("data".utf8))
        le32(dataSize)
        out.append(pcm)
        return out
    }
}

struct SpeechSystemVoiceOption: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let language: String
}


/// [S236] 语音合成音色/参数目录，按实际端点协议选择，来源：
/// OpenAI Audio speech（voice、speed 0.25–4.0、instructions 仅 gpt-4o-mini-tts）；
/// DeepSeek /v1/tools/tts（voice_id stella/tide、format wav/pcm、filter_markdown 默认 true）。
struct SpeechTTSVoiceOption: Identifiable, Equatable {
    let id: String
    let title: String
}

struct SpeechSynthesisOptions {
    var voice: String? = nil
    var speed: Double? = nil
    var instructions: String? = nil
    var filterMarkdown: Bool? = nil
    var format: String? = nil
}

enum SpeechTTSVoiceCatalog {
    static let defaultDeepSeekVoice = "stella"
    static let defaultOpenAIVoice = "alloy"
    static let defaultSpeed: Double = 1.0
    static let speedRange: ClosedRange<Double> = 0.25...4.0

    static func normalizedSpeed(_ value: Double) -> Double {
        min(speedRange.upperBound, max(speedRange.lowerBound, value))
    }

    static func voices(for endpoint: SpeechModelEndpoint) -> [SpeechTTSVoiceOption] {
        if endpoint.usesDeepSeekToolsAPI {
            return [
                SpeechTTSVoiceOption(id: "stella", title: String(localized: "tts_voice_stella")),
                SpeechTTSVoiceOption(id: "tide", title: String(localized: "tts_voice_tide")),
            ]
        }
        return ["alloy", "ash", "ballad", "coral", "echo", "fable", "onyx", "nova",
                "sage", "shimmer", "verse", "marin", "cedar"].map { id in
            SpeechTTSVoiceOption(id: id, title: id.capitalized)
        }
    }

    static func defaultVoice(for endpoint: SpeechModelEndpoint) -> String {
        endpoint.usesDeepSeekToolsAPI ? defaultDeepSeekVoice : defaultOpenAIVoice
    }

    static func effectiveVoice(stored: String?, endpoint: SpeechModelEndpoint) -> String {
        let options = voices(for: endpoint)
        if let stored, options.contains(where: { $0.id == stored }) { return stored }
        return defaultVoice(for: endpoint)
    }

    /// OpenAI 文档：instructions 仅适用于 gpt-4o-mini-tts 系列，不适用于 tts-1/tts-1-hd。
    static func supportsInstructions(_ endpoint: SpeechModelEndpoint) -> Bool {
        guard !endpoint.usesDeepSeekToolsAPI else { return false }
        return endpoint.modelId.lowercased().contains("gpt-4o-mini-tts")
    }

    /// [S238] 整段音频播放链路支持的输出格式：DeepSeek wav/pcm；OpenAI wav/mp3/aac/flac/pcm。
    /// OpenAI 的 opus 为 Ogg 容器，AVAudioPlayer 兼容性不确定，暂不暴露；不暴露流式 SSE 选项。
    static func formats(for endpoint: SpeechModelEndpoint) -> [String] {
        endpoint.usesDeepSeekToolsAPI ? ["wav", "pcm"] : ["wav", "mp3", "aac", "flac", "pcm"]
    }

    static func effectiveFormat(stored: String?, endpoint: SpeechModelEndpoint) -> String {
        let supported = formats(for: endpoint)
        if let stored, supported.contains(stored.lowercased()) { return stored.lowercased() }
        return "wav"
    }
}
