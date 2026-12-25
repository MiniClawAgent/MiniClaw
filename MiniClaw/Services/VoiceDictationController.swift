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

    private var audioEngine: AVAudioEngine?
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var finalizeTask: Task<Void, Never>?
    private var onFinal: ((String) -> Void)?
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
        onFinal = nil
        finishWhenReady = false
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
        let speech = await permissions.requestPermission("speech")
        guard generation == token, phase == .requestingPermission else { return }
        AppLogger.shared.info("[Voice] speech permission=\(speech.rawValue) token=\(token)", category: "Voice")
        guard speech == .authorized else {
            fail(String(localized: "voice_input_speech_denied"))
            return
        }
        startListening(token: token)
    }

    private func startListening(token: Int) {
        guard generation == token, phase == .requestingPermission else { return }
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
        onFinal = nil
        startedAt = nil
        finishWhenReady = false
        phase = .failed(message)
        resetAudioLevels()
    }

    private func startAudioLevelSampling(meter: VoiceAudioLevelMeter) {
        audioLevelTask?.cancel()
        audioLevelTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 50_000_000)
                guard !Task.isCancelled, let self else { return }
                guard self.phase == .listening else { return }
                var next = self.audioLevels
                if next.count != Self.audioLevelBarCount {
                    next = Array(repeating: 0, count: Self.audioLevelBarCount)
                }
                next.removeFirst()
                next.append(max(0, min(1, meter.current())))
                self.audioLevels = next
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
