import Foundation
import Security

enum MCLPairRecordStoreError: Error {
    case keychain(OSStatus)
    case encoding
    case decoding
}

/// [MCL] Pair Record 的 Keychain 存储（generic password，一 hostID 一条）。
/// pairKey 不落普通文件/UserDefaults；删除时按 hostID 精确清。
final class MCLPairRecordStore {
    static let defaultService = "com.neartop.miniclaw.mcl.pair"
    let service: String

    init(service: String = MCLPairRecordStore.defaultService) {
        self.service = service
    }

    func save(_ record: MCLPairRecord) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(record) else { throw MCLPairRecordStoreError.encoding }
        let query = baseQuery(hostID: record.hostID)
        SecItemDelete(query as CFDictionary)
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else { throw MCLPairRecordStoreError.keychain(status) }
    }

    func load(hostID: String) throws -> MCLPairRecord? {
        var query = baseQuery(hostID: hostID)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else {
            throw MCLPairRecordStoreError.keychain(status)
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let record = try? decoder.decode(MCLPairRecord.self, from: data) else {
            throw MCLPairRecordStoreError.decoding
        }
        return record
    }

    /// [MCL] 供开发者选项设备列表使用：读取全部已配对记录（按创建时间倒序）。
    func loadAll() throws -> [MCLPairRecord] {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess, let rows = item as? [Data] else {
            throw MCLPairRecordStoreError.keychain(status)
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let records = try rows.map { data -> MCLPairRecord in
            guard let record = try? decoder.decode(MCLPairRecord.self, from: data) else {
                throw MCLPairRecordStoreError.decoding
            }
            return record
        }
        return records.sorted { $0.createdAt > $1.createdAt }
    }

    func remove(hostID: String) throws {
        let status = SecItemDelete(baseQuery(hostID: hostID) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw MCLPairRecordStoreError.keychain(status)
        }
    }

    func removeAll() throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw MCLPairRecordStoreError.keychain(status)
        }
    }

    private func baseQuery(hostID: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: hostID
        ]
    }
}
