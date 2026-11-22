//
//  SchemaMigrations.swift
//  MiniClaw
//
//  [2026-11-23 会话系统重构 P1] 版本化迁移骨架。
//
//  为什么要它：会话系统从「sessions/messages 旧表」迁到「会话 + 消息 + 块」
//  新结构，需要一组**有序、可重放、幂等**的 schema 步骤：
//    v1 = ensureColumns（补齐新列 / 新表，可空、不破坏旧读）
//    v2 = v2 回填（旧 sessions/messages 数据回填进新结构）
//
//  为什么不用 UserDefaults 记版本：版本标记必须与 schema 变更在同一个事务域里
//  （真库接线时是同一张表 / 同一个 write txn），否则「标记写了但列没建」会出现
//  版本前移、结构未就绪的半迁移态。UserDefaults 与本进程生命周期绑定，
//  卸载/清缓存即失忆，正是半迁移态的高发来源。
//
//  协议与实现分离：`MigrationRunning` 是调用方唯一依赖；真库接线时只把
//  `InMemoryMigrationRunner` 换成往 schema_migrations 表读写的实现，
//  **调用方一行不改**。
//

import Foundation

/// 一条已应用的迁移记录。
struct MigrationRecord: Sendable, Hashable {
    let version: Int
    let appliedAt: Date

    init(version: Int, appliedAt: Date = Date()) {
        self.version = version
        self.appliedAt = appliedAt
    }
}

/// 迁移清单（唯一权威的版本 → 含义映射）。
enum SchemaMigration: Int, CaseIterable, Sendable {
    /// v1：补齐新结构所需列 / 表，可空写入，不破坏旧链路读取。
    case ensureColumns = 1
    /// v2：旧数据回填（sessions/messages → conversation/message/block）。
    case backfill = 2

    var title: String {
        switch self {
        case .ensureColumns: return "ensureColumns"
        case .backfill: return "v2 回填"
        }
    }
}

/// 迁移执行器端口。调用方只认这个协议。
///
/// `markApplied` 是非 mutating 的：实现可以是 struct（内存盒）、class（SQLite），
/// 调用方写法不变。
protocol MigrationRunning: Sendable {
    /// 已应用版本（升序）。
    func appliedVersions() -> [Int]
    /// 标记某版本已应用（幂等：重复标记不覆盖首次时间）。未知版本忽略。
    func markApplied(_ version: Int)
    /// 待应用版本（升序）：清单减去已应用。
    func pending() -> [Int]
}

extension MigrationRunning {
    /// 逐个应用全部待迁移版本，返回本次实际应用的版本（升序）。
    /// 调用方通常只在启动装配时调用一次。
    @discardableResult
    func runPending() -> [Int] {
        let versions = pending()
        for version in versions { markApplied(version) }
        return versions
    }

    /// 是否已追平清单（用于启动断言 / 诊断面板）。
    var isUpToDate: Bool { pending().isEmpty }
}

/// 内存实现：不碰真库，供 P1 单测与装配演练使用。
///
/// 用「引用盒 + 锁」而不是 `mutating`，是为了让调用方持 `let` 也能标记，
/// 并且将来换成数据库实现时调用点完全一致。
struct InMemoryMigrationRunner: MigrationRunning {
    /// 内部存储盒。加锁保证跨线程标记安全（Swift 6 严格并发下无隔离告警）。
    final class Storage: @unchecked Sendable {
        private let lock = NSLock()
        private var records: [Int: MigrationRecord] = [:]
        private let clock: @Sendable () -> Date

        init(clock: @escaping @Sendable () -> Date) {
            self.clock = clock
        }

        func mark(_ version: Int) {
            lock.lock()
            defer { lock.unlock() }
            guard records[version] == nil else { return }
            records[version] = MigrationRecord(version: version, appliedAt: clock())
        }

        func all() -> [MigrationRecord] {
            lock.lock()
            defer { lock.unlock() }
            return records.values.sorted { $0.version < $1.version }
        }
    }

    private let storage: Storage

    /// - Parameter clock: 注入时钟，测试可固定 `appliedAt`。
    init(clock: @escaping @Sendable () -> Date = { Date() }) {
        storage = Storage(clock: clock)
    }

    /// 以「已应用记录」起步，模拟真实库中已迁移过一部分的状态。
    init(applied records: [MigrationRecord]) {
        let fixed = records
        storage = Storage(clock: { Date() })
        for record in fixed { storage.mark(record.version) }
    }

    func appliedVersions() -> [Int] {
        storage.all().map(\.version)
    }

    func markApplied(_ version: Int) {
        guard SchemaMigration(rawValue: version) != nil else { return }
        storage.mark(version)
    }

    func pending() -> [Int] {
        let applied = Set(appliedVersions())
        return SchemaMigration.allCases.map(\.rawValue).filter { !applied.contains($0) }
    }

    /// 带时间的已应用记录（诊断 / 单测用）。
    func records() -> [MigrationRecord] {
        storage.all()
    }
}