import Foundation
import Security

struct EnvVariable: Identifiable, Codable {
    var id: UUID = UUID()
    var key: String
    /// 机密变量在 settings.json 里恒为空串——真实值只在 Keychain（见 `EnvVarSecrets`）。
    var value: String
    var isSecret: Bool = false
}

/// 环境变量机密值的 Keychain 存储（2026-11-21 审计 D5，落实既有设计承诺）。
///
/// 设计标准与 `APIKeyStore` 一致：
/// - `isSecret == true` 的值只写 Keychain，settings.json / 审计日志 / 模型可读的
///   `miniclaw_config` 接口都只看到空串或掩码；
/// - 检索键：`变量 id`（UUID）作为 kSecAttrAccount，改名不影响取值；
/// - 可访问性：`kSecAttrAccessibleAfterFirstUnlock`（首次解锁后可用，不跨设备同步）。
enum EnvVarSecrets {
    private static let service = "com.neartop.miniclaw.envvar"

    private static func baseQuery(_ id: UUID) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: id.uuidString
        ]
    }

    /// 保存 / 更新；空串等同删除。
    static func set(_ value: String, for id: UUID) {
        guard !value.isEmpty else { remove(id); return }
        let data = Data(value.utf8)
        let query = baseQuery(id)
        let attrs: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock
        ]
        let status = SecItemUpdate(query as CFDictionary, attrs as CFDictionary)
        guard status == errSecItemNotFound else { return }
        var addQuery = query
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        if addStatus != errSecSuccess {
            AppLogger.shared.error("EnvVarSecrets 写入失败 status=\(addStatus) id=\(id.uuidString.prefix(8))",
                                   category: "Settings", subsystem: "Keychain")
        }
    }

    /// 读取机密值；不存在返回 nil。
    static func value(for id: UUID) -> String? {
        var query = baseQuery(id)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data,
              let s = String(data: data, encoding: .utf8) else { return nil }
        return s
    }

    static func remove(_ id: UUID) {
        SecItemDelete(baseQuery(id) as CFDictionary)
    }

    /// 删除已不存在的变量对应的 Keychain 项（删变量时同步清密钥）。
    static func retain(ids: Set<UUID>) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let items = result as? [[String: Any]] else { return }
        for item in items {
            guard let account = item[kSecAttrAccount as String] as? String,
                  let id = UUID(uuidString: account) else { continue }
            if !ids.contains(id) { remove(id) }
        }
    }
}

/// 环境变量引用展开（spec 12.2 安全设计：机密仅通过环境变量引用 `$VAR`，
/// 避免把 API Key / Token 明文粘贴进命令或配置）。
/// - 支持 `$VAR` 与 `${VAR}` 两种写法；
/// - `$VAR` 的变量名由「字母/下划线开头 + 字母/数字/下划线」组成；
/// - 未定义的变量保持原样（不吞掉、不报错），便于命令里含普通 `$`。
enum EnvVarStore {
    /// 用给定（或当前）环境变量表展开字符串中的 `$VAR` / `${VAR}` 引用。
    static func expand(_ input: String, using vars: [EnvVariable]? = nil) -> String {
        guard input.contains("$") else { return input }
        let table = vars ?? SettingsStore.shared.settings.envvars
        guard !table.isEmpty else { return input }

        var lookup: [String: String] = [:]
        for v in table where !v.key.isEmpty { lookup[v.key] = resolvedValue(v) }
        guard !lookup.isEmpty else { return input }

        let chars = Array(input)
        var result = ""
        result.reserveCapacity(input.count)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c == "$", i + 1 < chars.count {
                // ${VAR}
                if chars[i + 1] == "{",
                   let closeOffset = chars[(i + 2)...].firstIndex(of: "}") {
                    let name = String(chars[(i + 2)..<closeOffset])
                    if let val = lookup[name] {
                        result += val
                        i = closeOffset + 1
                        continue
                    }
                }
                // $VAR
                let next = chars[i + 1]
                if next.isLetter || next == "_" {
                    var j = i + 1
                    while j < chars.count, chars[j].isLetter || chars[j].isNumber || chars[j] == "_" {
                        j += 1
                    }
                    let name = String(chars[(i + 1)..<j])
                    if let val = lookup[name] {
                        result += val
                        i = j
                        continue
                    }
                }
            }
            result.append(c)
            i += 1
        }
        return result
    }

    /// 是否包含至少一个「可展开」的已定义变量引用（用于 UI 提示 / 契约说明）。
    static func containsReference(_ input: String, using vars: [EnvVariable]? = nil) -> Bool {
        expand(input, using: vars) != input
    }

    /// 当前已配置的环境变量表（key -> value），用于**真实注入进程环境**
    /// （而非字符串替换）。iSH 子进程（/bin/sh 及其后续 fork 的整条进程树）将
    /// 通过 getenv / os.environ / process.env 等读取到这些值。
    /// 参数版从传入快照构造（后台线程用，2026-08-13 竞争修复）。
    static func environmentDictionary(using vars: [EnvVariable]) -> [String: String] {
        var dict: [String: String] = [:]
        for v in vars where !v.key.isEmpty {
            dict[v.key] = resolvedValue(v)
        }
        return dict
    }

    /// 变量真实值：机密项从 Keychain 取（settings 里只有空串），普通项直接用 settings 值。
    /// 任何线程可调用（Keychain API 自身线程安全）。
    static func resolvedValue(_ v: EnvVariable) -> String {
        guard v.isSecret else { return v.value }
        return EnvVarSecrets.value(for: v.id) ?? ""
    }

    /// 主线程便捷入口：直接读 SettingsStore（仅主线程调用）。
    static var environmentDictionary: [String: String] {
        environmentDictionary(using: SettingsStore.shared.settings.envvars)
    }
}

/// 同步配置
