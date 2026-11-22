import Foundation
import Combine

// MARK: - 审计日志条目

/// 单条配置变更审计记录（before/after 为该域变更前后的 JSON 快照）
struct AuditEntry: Codable, Identifiable {
    var id: UUID
    var timestamp: Date
    var domain: String        // SettingsDomain.rawValue
    var summary: String
    var before: Data?         // 变更前该域 JSON 快照
    var after: Data?          // 变更后该域 JSON 快照
}

// MARK: - 统一配置存储（对齐 spec 9.1：Swift 原生配置存储 + 审计日志，1000 条可回滚）

/// 管理除 providers 外的 13 个配置域，每次变更写入审计日志（环形 1000 条），支持回滚。
///
/// 线程模型（2026-11-21 治本，审计 D2）：`settings` 改为**锁保护的快照属性**，不再直接暴露
/// `@Published` 存储。读取任何线程都安全（返回副本，写时复制只增加引用计数）；写入走同一把锁
/// 并发送 `objectWillChange`。历史上后台工具线程裸读 `@Published` 存储会与主线程写入竞争
/// 引用类型字段的 COW 计数 → 悬垂对象 → 随机 EXC_BAD_ACCESS（2026-08-13 真机事故）。
/// 写入仍应在主线程（设置页/引擎主线程回调）。
final class SettingsStore: ObservableObject {
    nonisolated(unsafe) static let shared = SettingsStore()

    private let stateLock = NSLock()
    private var storage: AppSettings

    /// 手动实现 ObservableObject 发布：`settings` 变为计算属性后不再有 @Published 包装。
    let objectWillChange = ObservableObjectPublisher()

    /// 当前配置（线程安全副本，落盘见 save）。
    var settings: AppSettings {
        get {
            stateLock.lock()
            defer { stateLock.unlock() }
            return storage
        }
        set {
            // 先发变更通知再换值（与 @Published 的 willSet 语义一致），锁外发送避免重入。
            objectWillChange.send()
            stateLock.lock()
            storage = newValue
            stateLock.unlock()
        }
    }

    private let fileURL: URL
    private let auditURL: URL
    private let maxAuditEntries = 1000

    /// 主线程配置快照：后台线程（工具执行 / 记忆整理 / 复盘）读设置统一走这里。
    /// 直接读 `settings` 会与主线程写（设置页改动）竞争——`@Published var` 无锁，
    /// 数组等引用类型字段的写时复制计数竞争可产生悬垂对象（2026-08-13 真机
    /// EXC_BAD_ACCESS：offloadIfLarge → writeFile 崩溃，根因即后台线程裸读 envvars）。
    /// 标记 @MainActor：调用方 await 时自动 hop 到主线程执行，避免闭包捕获 self。
    /// 兼容入口：与直接读 `settings` 等价——读取本身就是加锁副本，任何线程都可调用。
    func snapshot() -> AppSettings { settings }

    /// 落盘串行队列（线程治理 2026-08-09）：编码+写盘移后台，主线程只做内存态变更。
    private let ioQueue = DispatchQueue(label: "settings-store-io")

    private var auditLog: [AuditEntry] = []

    private init() {
        let configDir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MiniClaw/config", isDirectory: true)
        self.fileURL = configDir.appendingPathComponent("settings.json")
        self.auditURL = configDir.appendingPathComponent("settings_audit.json")
        self.storage = SettingsStore.loadSettings(from: fileURL)
        self.auditLog = SettingsStore.loadAudit(from: auditURL)
        // [2026-11-21 审计 D5] 旧版本把机密环境变量明文存在 settings.json：启动时搬进 Keychain。
        migrateSecretEnvVarsIfNeeded()
        // 历史审计条目里同样的明文快照也要就地脱敏（审计文件曾是"密钥历史版本库"）。
        sanitizeEnvvarAuditEntries()
    }

    // MARK: - 读写配置

    private static func loadSettings(from url: URL) -> AppSettings {
        guard let data = try? Data(contentsOf: url),
              let s = try? JSONDecoder().decode(AppSettings.self, from: data) else {
            return AppSettings()
        }
        return s
    }

    /// 原子写入当前配置到 settings.json
    func save() {
        // [2026-11-21 审计 D5] 落盘前的最后一道闸：任何路径写进 settings 的机密明文都先搬进
        // Keychain 并清空，保证 settings.json 里永远没有密钥（迁移/同步导入也覆盖）。
        absorbPlaintextSecrets()
        // 线程治理（2026-08-09）：settings 值快照后编码+原子写盘移 ioQueue，
        // 高频设置变更不再阻塞主线程（写盘为毫秒级 IO）。
        let snapshot = settings
        let url = fileURL
        ioQueue.async {
            let dir = url.deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            guard let data = try? JSONEncoder().encode(snapshot) else { return }
            try? data.write(to: url, options: [.atomic])
        }
    }

    // MARK: - 审计日志

    private static func loadAudit(from url: URL) -> [AuditEntry] {
        guard let data = try? Data(contentsOf: url),
              let arr = try? JSONDecoder().decode([AuditEntry].self, from: data) else { return [] }
        return arr
    }

    private func persistAudit() {
        // 线程治理（2026-08-09）：审计日志快照后编码+写盘移 ioQueue。
        let snapshot = auditLog
        let url = auditURL
        ioQueue.async {
            guard let data = try? JSONEncoder().encode(snapshot) else { return }
            try? data.write(to: url, options: [.atomic])
        }
    }

    /// 最近审计记录（按时间倒序，便于 UI 展示）
    var auditEntries: [AuditEntry] {
        auditLog.sorted { $0.timestamp > $1.timestamp }
    }

    // MARK: - 带审计的更新

    /// 更新某个配置域，并记录 before/after 快照到审计日志
    func update<T: Codable>(domain: SettingsDomain, summary: String, mutate: (inout T) -> Void) {
        guard let current = getDomain(T.self, domain: domain) else { return }
        // [2026-11-21 审计 D5] envvars 审计快照脱敏：否则审计文件等于"密钥历史版本库"。
        let before = auditSafeData(current, domain: domain)

        var newValue = current
        mutate(&newValue)
        setDomain(newValue, domain: domain)

        let after = auditSafeData(newValue, domain: domain)
        save()

        let entry = AuditEntry(
            id: UUID(),
            timestamp: Date(),
            domain: domain.rawValue,
            summary: summary,
            before: before,
            after: after
        )
        appendAudit(entry)
    }

    /// 直接替换整个配置域
    func set<T: Codable>(_ value: T, domain: SettingsDomain, summary: String) {
        update(domain: domain, summary: summary) { $0 = value }
    }

    // MARK: - envvars 域级隐私模式（spec 9.2.4）

    /// 读写环境变量隐私模式：开启后 shell / 记忆输出中的变量值自动掩码。
    /// 变更记审计。
    func setEnvvarsPrivacyMode(_ value: Bool) {
        let before = settings.envvarsPrivacyMode
        settings.envvarsPrivacyMode = value
        save()
        let entry = AuditEntry(
            id: UUID(),
            timestamp: Date(),
            domain: SettingsDomain.envvars.rawValue,
            summary: String(format: String(localized: "audit_privacy_mode"), String(describing: value)),
            before: try? JSONEncoder().encode(before),
            after: try? JSONEncoder().encode(value)
        )
        appendAudit(entry)
    }

    private func appendAudit(_ entry: AuditEntry) {
        auditLog.append(entry)
        if auditLog.count > maxAuditEntries {
            auditLog.removeFirst(auditLog.count - maxAuditEntries)
        }
        persistAudit()
    }

    // MARK: - 回滚

    /// 回滚到某条审计记录：恢复该记录变更前（before）的域快照。
    /// 成功返回 true。
    func rollback(to entryId: UUID) -> Bool {
        guard let entry = auditLog.first(where: { $0.id == entryId }),
              let before = entry.before,
              let type = domainType(entry.domain) else { return false }

        guard applySnapshot(before, rawDomain: entry.domain, type: type) else { return false }
        save()

        let rollbackEntry = AuditEntry(
            id: UUID(),
            timestamp: Date(),
            domain: entry.domain,
            summary: String(format: String(localized: "audit_rollback"), String(entry.id.uuidString.prefix(8))),
            before: nil,
            after: before
        )
        appendAudit(rollbackEntry)
        return true
    }

    // MARK: - 机密环境变量（审计 D5）

    /// settings 里若还留着机密明文（旧数据 / 同步导入 / 直接赋值），搬进 Keychain 并清空。
    /// 只扫描 envvars（数量个位数），每次 save 调用的成本可忽略。
    private func absorbPlaintextSecrets() {
        var vars = settings.envvars
        var changed = false
        for i in vars.indices where vars[i].isSecret && !vars[i].value.isEmpty {
            // 审计回滚/配置读取回来的掩码不是真值，不能当成新密钥写进 Keychain。
            if vars[i].value == "***" {
                vars[i].value = ""
                changed = true
                continue
            }
            EnvVarSecrets.set(vars[i].value, for: vars[i].id)
            vars[i].value = ""
            changed = true
        }
        if changed { settings.envvars = vars }
    }

    /// 首次迁移：把旧版本明文机密搬进 Keychain（并在落盘时清空）。
    private func migrateSecretEnvVarsIfNeeded() {
        let vars = settings.envvars
        guard vars.contains(where: { $0.isSecret && !$0.value.isEmpty }) else { return }
        absorbPlaintextSecrets()
        save()
        AppLogger.shared.info("已把机密环境变量迁移进 Keychain（明文从 settings.json 移除）",
                              category: "Settings", subsystem: "Keychain")
    }

    /// 历史审计脱敏：把已落盘的 envvars before/after 中的机密明文替换为 `***`。
    private func sanitizeEnvvarAuditEntries() {
        var changed = false
        for i in auditLog.indices where auditLog[i].domain == SettingsDomain.envvars.rawValue {
            if let before = auditLog[i].before, let masked = maskedEnvvarAudit(before) {
                auditLog[i].before = masked
                changed = true
            }
            if let after = auditLog[i].after, let masked = maskedEnvvarAudit(after) {
                auditLog[i].after = masked
                changed = true
            }
        }
        if changed { persistAudit() }
    }

    /// 返回脱敏后的 JSON；本来就没有明文机密时返回 nil（避免无谓重写）。
    private func maskedEnvvarAudit(_ data: Data) -> Data? {
        guard var vars = try? JSONDecoder().decode([EnvVariable].self, from: data) else { return nil }
        var changed = false
        for i in vars.indices where vars[i].isSecret && !vars[i].value.isEmpty {
            vars[i].value = "***"
            changed = true
        }
        guard changed else { return nil }
        return try? JSONEncoder().encode(vars)
    }

    /// 审计快照脱敏：envvars 域的机密值不落审计文件（保留 key/id/isSecret 以便回滚结构）。
    private func auditSafeData<T: Codable>(_ value: T, domain: SettingsDomain) -> Data? {
        if domain == .envvars, let vars = value as? [EnvVariable] {
            let masked = vars.map { v -> EnvVariable in
                var c = v
                if c.isSecret { c.value = c.value.isEmpty ? "" : "***" }
                return c
            }
            return try? JSONEncoder().encode(masked)
        }
        return try? JSONEncoder().encode(value)
    }

    // MARK: - 域读写辅助

    private func getDomain<T: Codable>(_ type: T.Type, domain: SettingsDomain) -> T? {
        switch domain {
        case .groups:      return settings.groups as? T
        case .envvars:     return settings.envvars as? T
        case .soul:        return settings.soul as? T
        case .session:     return settings.session as? T
        case .chat:        return settings.chat as? T
        case .speech:      return settings.speech as? T
        case .memory:      return settings.memory as? T
        case .browser:     return settings.browser as? T
        case .appearance:  return settings.appearance as? T
        case .background:  return settings.background as? T
        case .files:       return settings.files as? T
        case .permissions: return settings.permissions as? T
        case .defaults:    return settings.defaults as? T
        case .sync:        return settings.sync as? T
        case .subagent:    return settings.subagent as? T
        case .webSearch:   return settings.webSearch as? T
        }
    }

    private func setDomain<T: Codable>(_ value: T, domain: SettingsDomain) {
        switch domain {
        case .groups:      if let v = value as? [ModelGroup] { settings.groups = v }
        case .envvars:
            if let v = value as? [EnvVariable] {
                settings.envvars = v
                // 机密值立即搬进 Keychain，并清理已删除变量残留的钥匙串项。
                absorbPlaintextSecrets()
                EnvVarSecrets.retain(ids: Set(settings.envvars.map(\.id)))
            }
        case .soul:        if let v = value as? SoulConfig { settings.soul = v }
        case .session:     if let v = value as? SessionSettings { settings.session = v }
        case .chat:        if let v = value as? ChatSettings { settings.chat = v }
        case .speech:      if let v = value as? SpeechSettings { settings.speech = v }
        case .memory:      if let v = value as? MemorySettings { settings.memory = v }
        case .browser:     if let v = value as? BrowserSettings { settings.browser = v }
        case .appearance:  if let v = value as? AppearanceSettings { settings.appearance = v }
        case .background:  if let v = value as? BackgroundSettings { settings.background = v }
        case .files:       if let v = value as? FileSettings { settings.files = v }
        case .permissions: if let v = value as? PermissionConfig { settings.permissions = v }
        case .defaults:    if let v = value as? DefaultSettings { settings.defaults = v }
        case .sync:        if let v = value as? SyncConfig { settings.sync = v }
        case .subagent:    if let v = value as? SubAgentSettings { settings.subagent = v }
        case .webSearch:   if let v = value as? WebSearchSettings { settings.webSearch = v }
        }
    }

    private func domainType(_ raw: String) -> Any.Type? {
        guard let d = SettingsDomain(rawValue: raw) else { return nil }
        switch d {
        case .groups:      return [ModelGroup].self
        case .envvars:     return [EnvVariable].self
        case .soul:        return SoulConfig.self
        case .session:     return SessionSettings.self
        case .chat:        return ChatSettings.self
        case .speech:      return SpeechSettings.self
        case .memory:      return MemorySettings.self
        case .browser:     return BrowserSettings.self
        case .appearance:  return AppearanceSettings.self
        case .background:  return BackgroundSettings.self
        case .files:       return FileSettings.self
        case .permissions: return PermissionConfig.self
        case .defaults:    return DefaultSettings.self
        case .sync:        return SyncConfig.self
        case .subagent:    return SubAgentSettings.self
        case .webSearch:   return WebSearchSettings.self
        }
    }

    private func applySnapshot(_ data: Data, rawDomain: String, type: Any.Type) -> Bool {
        guard let d = SettingsDomain(rawValue: rawDomain) else { return false }
        let decoder = JSONDecoder()
        switch d {
        case .groups:      if let v = try? decoder.decode([ModelGroup].self, from: data) { settings.groups = v; return true }
        case .envvars:
            if var v = try? decoder.decode([EnvVariable].self, from: data) {
                // 审计里机密值已脱敏成 ""/"***"：回滚只恢复 key/isSecret，真实值仍以 Keychain 为准。
                for i in v.indices where v[i].isSecret { v[i].value = "" }
                settings.envvars = v
                return true
            }
        case .soul:        if let v = try? decoder.decode(SoulConfig.self, from: data) { settings.soul = v; return true }
        case .session:     if let v = try? decoder.decode(SessionSettings.self, from: data) { settings.session = v; return true }
        case .chat:        if let v = try? decoder.decode(ChatSettings.self, from: data) { settings.chat = v; return true }
        case .speech:      if let v = try? decoder.decode(SpeechSettings.self, from: data) { settings.speech = v; return true }
        case .memory:      if let v = try? decoder.decode(MemorySettings.self, from: data) { settings.memory = v; return true }
        case .browser:     if let v = try? decoder.decode(BrowserSettings.self, from: data) { settings.browser = v; return true }
        case .appearance:  if let v = try? decoder.decode(AppearanceSettings.self, from: data) { settings.appearance = v; return true }
        case .background:  if let v = try? decoder.decode(BackgroundSettings.self, from: data) { settings.background = v; return true }
        case .files:       if let v = try? decoder.decode(FileSettings.self, from: data) { settings.files = v; return true }
        case .permissions: if let v = try? decoder.decode(PermissionConfig.self, from: data) { settings.permissions = v; return true }
        case .defaults:    if let v = try? decoder.decode(DefaultSettings.self, from: data) { settings.defaults = v; return true }
        case .sync:        if let v = try? decoder.decode(SyncConfig.self, from: data) { settings.sync = v; return true }
        case .subagent:    if let v = try? decoder.decode(SubAgentSettings.self, from: data) { settings.subagent = v; return true }
        case .webSearch:   if let v = try? decoder.decode(WebSearchSettings.self, from: data) { settings.webSearch = v; return true }
        }
        return false
    }
}
