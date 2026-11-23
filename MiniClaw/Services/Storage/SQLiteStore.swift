import Foundation
import SQLite3

/// 会话数据 SQLite 存储层(2026-08-12,由「每会话 JSON 文件」迁移而来)。
///
/// 存储范围(用户拍板):会话主数据(sessions/messages 两表)+ 会话附属数据
/// (session_blobs 统一表,存原始 JSON 字节保真);其余(文件产物/记忆/配置/缓存日志)
/// 保持文件系统不变。
///
/// 库位置:`Documents/MiniClaw/sessions/miniclaw.db`(WAL 模式)。备份 = 复制单个 db 文件
/// (注意 WAL 一致性:备份前先 checkpoint 或连同 -wal/-shm 一起复制)。
///
/// 线程模型:单句柄 + 串行队列,所有读写经 queue 串行执行;对外暴露同步方法,
/// 高频写由上层各自的串行队列合并提交(与原有「JSON 文件读同步/写异步」语义对齐)。
final class SQLiteStore: @unchecked Sendable {
    static let shared = SQLiteStore()

    /// 附属 blob 的类别(按会话聚合,每会话每类一行)。
    enum BlobKind: String {
        case subagentStore = "subagent_store"
        case runtimeRecords = "runtime_records"
        case agentTask = "agent_task"
        case pendingQueue = "pending_queue"
        case pendingDraft = "pending_draft"
    }

    /// 会话持久化行快照(纯值类型,可在主线程提取后跨线程传送到存储队列落库,
    /// 避免把非 Sendable 的 ChatSession 对象带进 DispatchQueue.async 闭包)。
    struct SessionPersistRows: Sendable {
        struct MessageRow: Sendable, Equatable {
            var id: UUID
            var roleRaw: String
            var content: String
            var createdAt: Date
            var isStreaming: Bool
            /// 2026-08-12 治本:消息级暂停标志(暂停即落盘,重启后指示器/内容可恢复)。
            var isPaused: Bool
            var wasStopped: Bool?
            var wasInterrupted: Bool
            var taskElapsedSeconds: Double?
            var toolCallName: String?
            var toolCallResult: String?
            var toolCallsData: Data?
            var attachmentsData: Data?
            var reasoning: String?
            var previewText: String?
            var reasoningSegmentsData: Data?
            /// [2026-09-15 缓存治本] API 请求体里 content 之后必须逐字重放的后缀（易变段快照）。
            var apiContextSuffix: String?
            /// [2026-11-20] 本轮完成时的输出速度快照（tok/s），终态写一次不再变动。
            var outputSpeedTPS: Double?
        }
        var id: UUID
        var title: String
        var titleIsPlaceholder: Bool
        var createdAt: Date
        var updatedAt: Date
        var modelName: String
        var agentName: String
        var source: String
        var statusRaw: String
        var isPinned: Bool
        var reviewedMessageCount: Int
        var icon: String?
        var iconColor: String?
        var iconBackgroundColor: String?
        var thinkingLevel: String?
        var summary: String?
        var compactAnchorID: UUID?
        var compactSummary: String?
        var disabledMCPServerIDs: [UUID]?
        var messages: [MessageRow]

        /// 主线程调用:把 ChatSession(含消息)提取为值类型快照。
        static func extract(from session: ChatSession) -> SessionPersistRows {
            SessionPersistRows(
                id: session.id, title: session.title, titleIsPlaceholder: session.titleIsPlaceholder,
                createdAt: session.createdAt, updatedAt: session.updatedAt,
                modelName: session.modelName, agentName: session.agentName, source: session.source,
                statusRaw: session.statusRaw, isPinned: session.isPinned,
                reviewedMessageCount: session.reviewedMessageCount, icon: session.icon,
                iconColor: session.iconColor, iconBackgroundColor: session.iconBackgroundColor,
                thinkingLevel: session.thinkingLevel, summary: session.summary,
                compactAnchorID: session.compactAnchorID, compactSummary: session.compactSummary,
                disabledMCPServerIDs: session.disabledMCPServerIDs,
                messages: session.messages.map {
                    MessageRow(id: $0.id, roleRaw: $0.roleRaw, content: $0.content, createdAt: $0.createdAt,
                               isStreaming: $0.isStreaming, isPaused: $0.isPaused, wasStopped: $0.wasStopped,
                               wasInterrupted: $0.wasInterrupted, taskElapsedSeconds: $0.taskElapsedSeconds,
                               toolCallName: $0.toolCallName, toolCallResult: $0.toolCallResult,
                               toolCallsData: $0.toolCallsData, attachmentsData: $0.attachmentsData,
                               reasoning: $0.reasoning, previewText: $0.previewText,
                               reasoningSegmentsData: $0.reasoningSegmentsData,
                               apiContextSuffix: $0.apiContextSuffix,
                               outputSpeedTPS: $0.outputSpeedTPS)
                }
            )
        }
    }

    private let queue = DispatchQueue(label: "MiniClaw.SQLiteStore")
    private var db: OpaquePointer?
    private var opened = false

    private init() {}

    /// 库文件路径:Documents/MiniClaw/sessions/miniclaw.db
    /// (虚拟路径 /var/MiniClaw/sessions/miniclaw.db,2026-08-13 一步到位迁入子目录,
    /// 未上线不做旧库迁移)。
    private var dbURL: URL {
        FileSystemManager.shared.miniClawRoot.appendingPathComponent("sessions/miniclaw.db")
    }

    /// 打开(或已打开则跳过)+ PRAGMA + 建表。仅内部调用。
    private func openIfNeeded() {
        guard !opened else { return }
        let fm = FileManager.default
        try? fm.createDirectory(at: dbURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let rc = sqlite3_open(dbURL.path, &db)
        guard rc == SQLITE_OK, db != nil else {
            AppLogger.shared.error("SQLiteStore.open 失败: rc=\(rc)", category: "Session", subsystem: "SQLite")
            return
        }
        _ = exec("PRAGMA journal_mode=WAL")
        _ = exec("PRAGMA foreign_keys=ON")
        _ = exec("PRAGMA busy_timeout=5000")
        // createTables 失败绝不置 opened：否则表缺失时后续 prepare 全部失败且被静默忽略,
        // 会话写入永久丢失(2026-08-12 回归修复)。
        guard createTables() else {
            AppLogger.shared.error("SQLiteStore.createTables 失败,存储不可用(本次会话数据不落盘)",
                                   category: "Session", subsystem: "SQLite")
            if let db { sqlite3_close(db) }
            db = nil
            return
        }
        // [2026-11-21 阶段 1] Domain v2 镜像表（影子存储，旧表仍是读路径）
        if let db, !createDomainTablesLocked(db: db) {
            AppLogger.shared.error("SQLiteStore.createDomainTables 失败（影子存储不可用，旧链路不受影响）",
                                   category: "Session", subsystem: "SQLite")
        }
        // 2026-08-12 紧急修复:旧库迁移——messages 表新增 is_paused 列时,
        // CREATE TABLE IF NOT EXISTS 不会给已存在的旧表加列;旧库 SELECT/INSERT
        // 带 is_paused 会报 no such column → 重启后所有会话读不出来(首页全空)。
        migrateSchemaIfNeeded()
        opened = true
    }

    /// 列级迁移:检查指定表是否缺列,缺则 ALTER TABLE 补上。
    /// PRAGMA table_info 列序: cid, name, type, notnull, dflt_value, pk。
    private func ensureColumn(table: String, column: String, definition: String) {
        var stmt: OpaquePointer?
        let rc = sqlite3_prepare_v2(db, "PRAGMA table_info(\(table))", -1, &stmt, nil)
        guard rc == SQLITE_OK, stmt != nil else {
            AppLogger.shared.error("SQLiteStore 迁移:PRAGMA table_info(\(table)) 失败 rc=\(rc)",
                                   category: "Session", subsystem: "SQLite")
            return
        }
        defer { sqlite3_finalize(stmt) }
        var hasColumn = false
        while sqlite3_step(stmt) == SQLITE_ROW {
            if colText(stmt, 1) == column { hasColumn = true; break }
        }
        if !hasColumn {
            if exec("ALTER TABLE \(table) ADD COLUMN \(definition)") {
                AppLogger.shared.info("SQLiteStore 迁移:\(table) 表已补 \(column) 列", category: "Session", subsystem: "SQLite")
            } else {
                AppLogger.shared.error("SQLiteStore 迁移:ALTER TABLE \(table) ADD \(column) 失败",
                                       category: "Session", subsystem: "SQLite")
            }
        }
    }

    /// 列级迁移集合:messages.is_paused + messages.api_context_suffix
    /// + sessions.compact_anchor_id/compact_summary。
    private func migrateSchemaIfNeeded() {
        // [T5/P8 · 2026-11-23] v1 表退场：读写都已切到 v2（conversations/conversation_messages），
        // v1 只剩冻结副本。整库备份见 MiniClaw-internal-docs/backups/miniclaw.db.pre-p8-delete。
        dropLegacyV1TablesIfNeeded()
        // v1 表已删（v3）后这些补列不再需要，也不该再碰这两张表。
        guard userVersionLocked() < 3 else { return }
        ensureColumn(table: "messages", column: "is_paused", definition: "is_paused INTEGER NOT NULL DEFAULT 0")
        // [2026-09-15 缓存治本] 易变段快照后缀:旧库缺列时补上,否则带该列的 SELECT/INSERT 会报
        // no such column → 所有会话读不出来(与 is_paused 同款事故)。
        ensureColumn(table: "messages", column: "api_context_suffix", definition: "api_context_suffix TEXT")
        // [2026-11-20] 终态速度快照：旧库缺列时补上（同 is_paused 事故教训——不带迁移会 no such column）。
        ensureColumn(table: "messages", column: "output_speed_tps", definition: "output_speed_tps REAL")
        ensureColumn(table: "sessions", column: "compact_anchor_id", definition: "compact_anchor_id TEXT")
        ensureColumn(table: "sessions", column: "compact_summary", definition: "compact_summary TEXT")
    }

    /// 当前队列内的 `PRAGMA user_version` 直读（不 queue.sync，供迁移逻辑复用）。
    private func userVersionLocked() -> Int {
        guard let db else { return -1 }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "PRAGMA user_version", -1, &stmt, nil) == SQLITE_OK else { return -1 }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW else { return -1 }
        return Int(sqlite3_column_int64(stmt, 0))
    }

    /// [T5/P8] 删除 v1 表（sessions / messages 及其索引）。
    ///
    /// 为什么用 `user_version` 当迁移标记而不是 UserDefaults：版本标记必须与 DDL 同库同事务，
    /// 否则会出现「标记写了但表没删」的半迁移态；`user_version` 天然满足。
    /// 幂等：版本判断 + DROP IF EXISTS，重复启动无副作用。
    private func dropLegacyV1TablesIfNeeded() {
        // 注意：本函数在 `openIfNeeded()` 的 queue.sync 内部执行，
        // **不能**调用 `schemaUserVersion()`（它也 queue.sync）——同队列重入会
        // 触发 libdispatch 断言 SIGTRAP。用当前队列内的直读版本代替。
        guard userVersionLocked() < 3 else { return }
        AppLogger.shared.warn("[P8] 删除 v1 表（sessions/messages）——数据已在 v2",
                              category: "Session", subsystem: "SQLite")
        _ = exec("BEGIN TRANSACTION")
        _ = exec("DROP INDEX IF EXISTS idx_messages_session_sort")
        _ = exec("DROP INDEX IF EXISTS idx_messages_session")
        let dropped1 = exec("DROP TABLE IF EXISTS messages")
        let dropped2 = exec("DROP TABLE IF EXISTS sessions")
        if dropped1 && dropped2 {
            _ = exec("PRAGMA user_version = 3")
            _ = exec("COMMIT")
        } else {
            _ = exec("ROLLBACK")
            AppLogger.shared.error("[P8] 删除 v1 表失败（下次启动重试）", category: "Session", subsystem: "SQLite")
        }
    }

    /// 无参 SQL 执行(DDL/DML)。返回是否成功。
    @discardableResult
    private func exec(_ sql: String) -> Bool {
        var errMsg: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(db, sql, nil, nil, &errMsg)
        if rc != SQLITE_OK {
            if let errMsg {
                AppLogger.shared.error("SQLiteStore.exec 失败: \(String(cString: errMsg)) SQL=\(String(sql.prefix(100)))",
                                       category: "Session", subsystem: "SQLite")
                sqlite3_free(errMsg)
            }
            return false
        }
        return true
    }

    private func createTables() -> Bool {
        exec("""
        CREATE TABLE IF NOT EXISTS session_blobs (
            session_id TEXT NOT NULL REFERENCES sessions(id) ON DELETE CASCADE,
            kind TEXT NOT NULL,
            payload BLOB,
            PRIMARY KEY (session_id, kind)
        );
        CREATE TABLE IF NOT EXISTS conversations (
            id TEXT PRIMARY KEY,
            kind TEXT NOT NULL DEFAULT 'main',
            parent_id TEXT,
            title TEXT NOT NULL DEFAULT '',
            title_is_placeholder INTEGER NOT NULL DEFAULT 0,
            model_name TEXT NOT NULL DEFAULT '',
            agent_name TEXT NOT NULL DEFAULT '',
            source TEXT NOT NULL DEFAULT 'app',
            run_state TEXT NOT NULL DEFAULT 'idle',
            is_pinned INTEGER NOT NULL DEFAULT 0,
            created_at REAL NOT NULL,
            updated_at REAL NOT NULL,
            metadata_json TEXT
        );
        CREATE TABLE IF NOT EXISTS conversation_messages (
            id TEXT PRIMARY KEY,
            session_id TEXT NOT NULL REFERENCES conversations(id) ON DELETE CASCADE,
            role TEXT NOT NULL,
            created_at REAL NOT NULL,
            seq INTEGER NOT NULL,
            blocks_json TEXT NOT NULL,
            api_replay_suffix TEXT,
            outcome TEXT,
            metrics_json TEXT
        );
        CREATE INDEX IF NOT EXISTS idx_cmsg_session_seq ON conversation_messages(session_id, seq);
        CREATE TABLE IF NOT EXISTS item_heights (
            item_key TEXT NOT NULL,
            width INTEGER NOT NULL,
            height REAL NOT NULL,
            updated_at REAL NOT NULL,
            PRIMARY KEY (item_key, width)
        );
        CREATE TABLE IF NOT EXISTS item_heights (
            item_key TEXT NOT NULL,
            width INTEGER NOT NULL,
            height REAL NOT NULL,
            updated_at REAL NOT NULL,
            PRIMARY KEY (item_key, width)
        );
        """)
    }

    // MARK: - Domain v2 镜像（[2026-11-21 阶段 1] Dual-Write 影子存储）
    //
    // 目标：新链路（Domain 值类型 + 预计算高度）在阶段 1~2 期间**并行**维护一份 v2 数据，
    // 旧链路继续读写旧表，行为不变。等阶段 3 切换读路径后，旧表降级为只读备份。
    //
    // 约束：
    //  · 所有方法必须在 `queue` 上调用（与旧表写同一事务）；
    //  · 镜像失败只记日志，不影响旧写结果（影子存储不阻塞主链路）；
    //  · `blocks_json` 在阶段 1 是**无损容器**（一个 text 块 + 一个 thinking 块 + N 个 tool 块），
    //    块的真实穿插顺序由阶段 2 的投影层从各块 payload 内的 position/order 重建。

    private static let domainMirrorFlagKey = "domain.v2.mirrored"

    private func createDomainTablesLocked(db: OpaquePointer) -> Bool {
        let ok = exec("""
        CREATE TABLE IF NOT EXISTS conversations (
            id TEXT PRIMARY KEY,
            kind TEXT NOT NULL DEFAULT 'main',
            parent_id TEXT,
            title TEXT NOT NULL DEFAULT '',
            title_is_placeholder INTEGER NOT NULL DEFAULT 0,
            model_name TEXT NOT NULL DEFAULT '',
            agent_name TEXT NOT NULL DEFAULT '',
            source TEXT NOT NULL DEFAULT 'app',
            run_state TEXT NOT NULL DEFAULT 'idle',
            is_pinned INTEGER NOT NULL DEFAULT 0,
            created_at REAL NOT NULL,
            updated_at REAL NOT NULL,
            metadata_json TEXT
        );
        CREATE TABLE IF NOT EXISTS conversation_messages (
            id TEXT PRIMARY KEY,
            session_id TEXT NOT NULL REFERENCES conversations(id) ON DELETE CASCADE,
            role TEXT NOT NULL,
            created_at REAL NOT NULL,
            seq INTEGER NOT NULL,
            blocks_json TEXT NOT NULL,
            api_replay_suffix TEXT,
            outcome TEXT,
            metrics_json TEXT
        );
        CREATE INDEX IF NOT EXISTS idx_cmsg_session_seq ON conversation_messages(session_id, seq);
        """)
        if ok {
            _ = exec("PRAGMA user_version = 2")
            // [2026-11-21] 清掉本轮回滚掉的高度缓存实验表（无代码引用，避免误导后续维护）
            _ = exec("DROP TABLE IF EXISTS height_cache")
        }
        return ok
    }

    /// 把 `Data` 里的 JSON 数组拆成逐元素 JSON 字符串（保留原始字段，不做语义解析）。
    private static func jsonArrayStrings(_ data: Data?) -> [String] {
        guard let data,
              let obj = try? JSONSerialization.jsonObject(with: data),
              let arr = obj as? [Any] else { return [] }
        return arr.compactMap { element -> String? in
            guard let d = try? JSONSerialization.data(withJSONObject: element, options: []) else { return nil }
            return String(data: d, encoding: .utf8)
        }
    }

    private static func mirrorOutcome(_ row: SessionPersistRows.MessageRow) -> MessageOutcome? {
        if row.isStreaming { return nil }
        if row.wasStopped == true { return .stopped }
        if row.wasInterrupted { return .interrupted }
        return .completed
    }

    private static func mirrorBlocks(_ row: SessionPersistRows.MessageRow) -> [DomainBlock] {
        var blocks: [DomainBlock] = []
        var seq = 0
        // 正文（阶段 1 先用整段 content；阶段 2 按 tool/reasoning 的 position 切分）
        let textPayload = (try? JSONSerialization.data(withJSONObject: ["text": row.content]))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "{\"text\":\"\"}"
        blocks.append(DomainBlock(seq: seq, kind: .text, payload: textPayload, order: 0))
        seq += 1
        // 思考分段
        for seg in jsonArrayStrings(row.reasoningSegmentsData) {
            blocks.append(DomainBlock(seq: seq, kind: .thinking, payload: seg, order: Double(seq)))
            seq += 1
        }
        // 工具事件
        for tool in jsonArrayStrings(row.toolCallsData) {
            blocks.append(DomainBlock(seq: seq, kind: .tool, payload: tool, order: Double(seq)))
            seq += 1
        }
        return blocks
    }

    private static func mirrorMetricsJSON(_ row: SessionPersistRows.MessageRow) -> String? {
        var dict: [String: Any] = [:]
        if let v = row.taskElapsedSeconds { dict["elapsedSeconds"] = v }
        if let v = row.outputSpeedTPS { dict["outputSpeedTPS"] = v }
        guard !dict.isEmpty, let d = try? JSONSerialization.data(withJSONObject: dict) else { return nil }
        return String(data: d, encoding: .utf8)
    }

    private static func mirrorMetadataJSON(_ rows: SessionPersistRows) -> String? {
        var dict: [String: Any] = [:]
        dict["reviewedMessageCount"] = rows.reviewedMessageCount
        if let v = rows.icon { dict["icon"] = v }
        if let v = rows.iconColor { dict["iconColor"] = v }
        if let v = rows.iconBackgroundColor { dict["iconBackgroundColor"] = v }
        if let v = rows.thinkingLevel { dict["thinkingLevel"] = v }
        if let v = rows.summary { dict["summary"] = v }
        if let v = rows.compactSummary { dict["compactSummary"] = v }
        if let v = rows.compactAnchorID { dict["compactAnchorID"] = v.uuidString }
        if let v = rows.disabledMCPServerIDs { dict["disabledMCPServerIDs"] = v.map(\.uuidString) }
        guard let d = try? JSONSerialization.data(withJSONObject: dict) else { return nil }
        return String(data: d, encoding: .utf8)
    }

    // MARK: - 高度缓存 v2（[2026-11-21 阶段 2] 测量服务落盘）

    /// [阶段 4/5] 清空 item 学习高度（口径变化时调用）。
    func clearItemHeights() {
        queue.sync {
            openIfNeeded()
            _ = exec("DELETE FROM item_heights")
        }
    }

    // MARK: - 阶段 4：子代理会话镜像（conversations.kind='subagent'）

    /// 子代理会话的镜像输入（值类型，避免存储层依赖 UI 模型）。
    struct DomainSubagentMirror {
        struct Message {
            let id: UUID
            let role: String
            let text: String
            let createdAt: Double
            /// [阶段 4] 完整消息 JSON（`SubagentMsg` 编码结果）；有值时镜像列存它，保证思考/工具块不丢失。
            /// nil 表示调用方只给了扁平文本（旧路径/兜底）。
            var messageJSON: String? = nil
        }
        let id: UUID
        let name: String
        let statusRaw: String
        let createdAt: Double
        let updatedAt: Double
        let messages: [Message]
    }

    /// [阶段 4] 行级镜像 → 子代理快照（读取切真源用；与 blob 解码结果可逐字段对比）。
    struct DomainSubagentSnapshot: Sendable {
        struct Message: Sendable {
            let id: UUID
            let role: String
            let createdAt: Double
            let text: String
            let messageJSON: String?
        }
        let id: UUID
        let name: String
        let runState: String
        let statusRaw: String
        let messages: [Message]
    }

    /// 从 `conversations`/`conversation_messages` 重建某主会话下的子代理快照。
    func loadSubagentSnapshots(parentID: UUID) -> [DomainSubagentSnapshot] {
        queue.sync {
            openIfNeeded()
            guard let db else { return [] }
            var order: [UUID] = []
            var convMap: [UUID: (name: String, runState: String, statusRaw: String)] = [:]
            var msgs: [UUID: [DomainSubagentSnapshot.Message]] = [:]

            var convStmt: OpaquePointer?
            let convSQL = """
            SELECT id, title, run_state, metadata_json FROM conversations
            WHERE kind = 'subagent' AND parent_id = ? ORDER BY updated_at DESC
            """
            if sqlite3_prepare_v2(db, convSQL, -1, &convStmt, nil) == SQLITE_OK {
                sqlite3_bind_text(convStmt, 1, utf8(parentID.uuidString), -1, transient)
                while sqlite3_step(convStmt) == SQLITE_ROW {
                    guard let idC = sqlite3_column_text(convStmt, 0) else { continue }
                    let id = UUID(uuidString: String(cString: idC)) ?? UUID()
                    let name = sqlite3_column_text(convStmt, 1).map { String(cString: $0) } ?? ""
                    let runState = sqlite3_column_text(convStmt, 2).map { String(cString: $0) } ?? "idle"
                    let meta = sqlite3_column_text(convStmt, 3).map { String(cString: $0) } ?? "{}"
                    let statusRaw = Self.parseStatusRaw(meta) ?? runState
                    order.append(id)
                    convMap[id] = (name, runState, statusRaw)
                }
            }
            sqlite3_finalize(convStmt)

            var msgStmt: OpaquePointer?
            let msgSQL = """
            SELECT m.session_id, m.id, m.role, m.created_at, m.blocks_json
            FROM conversation_messages m
            JOIN conversations c ON c.id = m.session_id
            WHERE c.kind = 'subagent' AND c.parent_id = ? ORDER BY m.session_id, m.seq ASC
            """
            if sqlite3_prepare_v2(db, msgSQL, -1, &msgStmt, nil) == SQLITE_OK {
                sqlite3_bind_text(msgStmt, 1, utf8(parentID.uuidString), -1, transient)
                while sqlite3_step(msgStmt) == SQLITE_ROW {
                    guard let sidC = sqlite3_column_text(msgStmt, 0),
                          let midC = sqlite3_column_text(msgStmt, 1) else { continue }
                    let sid = UUID(uuidString: String(cString: sidC)) ?? UUID()
                    let mid = UUID(uuidString: String(cString: midC)) ?? UUID()
                    let role = sqlite3_column_text(msgStmt, 2).map { String(cString: $0) } ?? "assistant"
                    let createdAt = sqlite3_column_double(msgStmt, 3)
                    let blocks = sqlite3_column_text(msgStmt, 4).map { String(cString: $0) } ?? "[]"
                    let parsed = Self.parseMirroredMessage(blocksJSON: blocks)
                    msgs[sid, default: []].append(
                        DomainSubagentSnapshot.Message(id: mid, role: role, createdAt: createdAt,
                                                       text: parsed.text, messageJSON: parsed.messageJSON)
                    )
                }
            }
            sqlite3_finalize(msgStmt)

            return order.compactMap { id in
                guard let meta = convMap[id] else { return nil }
                return DomainSubagentSnapshot(id: id, name: meta.name, runState: meta.runState,
                                              statusRaw: meta.statusRaw, messages: msgs[id] ?? [])
            }
        }
    }

    /// 从 `conversations.metadata_json` 里取原始状态（旧行没有该字段时返回 nil，调用方回退 run_state）。
    private static func parseStatusRaw(_ metadataJSON: String) -> String? {
        guard let data = metadataJSON.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return obj["statusRaw"] as? String
    }

    /// 解析镜像 `blocks_json`：优先取 `subagentMsg` 的完整 JSON，退回旧的 `text` 形态。
    private static func parseMirroredMessage(blocksJSON: String) -> (text: String, messageJSON: String?) {
        guard let data = blocksJSON.data(using: .utf8),
              let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
              let first = arr.first else { return ("", nil) }
        let kind = first["kind"] as? String
        if kind == "subagentMsg",
           let payload = first["payload"] as? [String: Any],
           let payloadData = try? JSONSerialization.data(withJSONObject: payload),
           let json = String(data: payloadData, encoding: .utf8),
           let text = payload["text"] as? String {
            return (text, json)
        }
        if let payload = first["payload"] as? [String: Any], let text = payload["text"] as? String {
            return (text, nil)
        }
        return ("", nil)
    }

    /// 把某主会话下的子代理会话镜像进 v2 表（UPSERT + 剪枝）。
    /// 目的：让子代理与主会话共用同一套 `conversations/conversation_messages` 真源，
    /// 后续阶段 4 的读取/渲染/删除都走同一实现。
    func mirrorSubagentConversations(parentID: UUID, conversations: [DomainSubagentMirror]) {
        queue.sync {
            openIfNeeded()
            guard let db else { return }
            guard exec("BEGIN TRANSACTION") else { return }

            // 父会话行（若不存在则补一条最小记录，保证子代理可归属）
            var parentStmt: OpaquePointer?
            let parentSQL = """
            INSERT INTO conversations (id, kind, parent_id, title, title_is_placeholder, model_name,
                                      agent_name, source, run_state, is_pinned, created_at, updated_at, metadata_json)
            VALUES (?, 'main', NULL, '', 0, '', '', 'app', 'idle', 0, ?, ?, '{}')
            ON CONFLICT(id) DO NOTHING
            """
            if sqlite3_prepare_v2(db, parentSQL, -1, &parentStmt, nil) == SQLITE_OK {
                let now = Date().timeIntervalSince1970
                sqlite3_bind_text(parentStmt, 1, utf8(parentID.uuidString), -1, transient)
                sqlite3_bind_double(parentStmt, 2, now)
                sqlite3_bind_double(parentStmt, 3, now)
                _ = sqlite3_step(parentStmt)
            }
            sqlite3_finalize(parentStmt)

            var ok = true
            var convStmt: OpaquePointer?
            let convSQL = """
            INSERT INTO conversations (id, kind, parent_id, title, title_is_placeholder, model_name,
                                      agent_name, source, run_state, is_pinned, created_at, updated_at, metadata_json)
            VALUES (?, 'subagent', ?, ?, 0, '', '', 'app', ?, 0, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET parent_id=excluded.parent_id, title=excluded.title,
                run_state=excluded.run_state, updated_at=excluded.updated_at, metadata_json=excluded.metadata_json
            """
            if sqlite3_prepare_v2(db, convSQL, -1, &convStmt, nil) != SQLITE_OK { ok = false }
            var msgStmt: OpaquePointer?
            let msgSQL = """
            INSERT INTO conversation_messages (id, session_id, role, created_at, seq, blocks_json, api_replay_suffix, outcome, metrics_json)
            VALUES (?,?,?,?,?,?,NULL,?,NULL)
            ON CONFLICT(id) DO UPDATE SET role=excluded.role, created_at=excluded.created_at,
                seq=excluded.seq, blocks_json=excluded.blocks_json, outcome=excluded.outcome
            """
            if ok, sqlite3_prepare_v2(db, msgSQL, -1, &msgStmt, nil) != SQLITE_OK { ok = false }
            defer {
                sqlite3_finalize(convStmt)
                sqlite3_finalize(msgStmt)
            }

            for conv in conversations where ok {
                let runState = Self.subagentRunState(conv.statusRaw)
                sqlite3_reset(convStmt!)
                sqlite3_bind_text(convStmt, 1, utf8(conv.id.uuidString), -1, transient)
                sqlite3_bind_text(convStmt, 2, utf8(parentID.uuidString), -1, transient)
                sqlite3_bind_text(convStmt, 3, utf8(conv.name), -1, transient)
                sqlite3_bind_text(convStmt, 4, utf8(runState), -1, transient)
                sqlite3_bind_double(convStmt, 5, conv.createdAt)
                sqlite3_bind_double(convStmt, 6, conv.updatedAt)
                // [阶段 4] 原始状态存 metadata_json：run_state 是给 UI 的粗粒度映射（cancelled→idle 不可逆），
                // 读取切真源后要还原精确状态，必须留原始值。
                let meta = "{\"statusRaw\":\"\(conv.statusRaw)\"}"
                sqlite3_bind_text(convStmt, 7, utf8(meta), -1, transient)
                if sqlite3_step(convStmt) != SQLITE_DONE { ok = false; break }

                for (idx, message) in conv.messages.enumerated() {
                    let block: String
                    if let json = message.messageJSON, !json.isEmpty {
                        // [阶段 4] 行级真源：整条 SubagentMsg 原样落进 blocks_json，读取侧可无损还原。
                        block = "[{\"id\":\"\(UUID().uuidString)\",\"seq\":0,\"kind\":\"subagentMsg\",\"payload\":\(json),\"order\":0}]"
                    } else {
                        let payload = (try? JSONSerialization.data(withJSONObject: ["text": message.text]))
                            .flatMap { String(data: $0, encoding: .utf8) } ?? "{\"text\":\"\"}"
                        block = "[{\"id\":\"\(UUID().uuidString)\",\"seq\":0,\"kind\":\"text\",\"payload\":\(payload),\"order\":0}]"
                    }
                    sqlite3_reset(msgStmt!)
                    sqlite3_bind_text(msgStmt, 1, utf8(message.id.uuidString), -1, transient)
                    sqlite3_bind_text(msgStmt, 2, utf8(conv.id.uuidString), -1, transient)
                    let role = message.role == "task" ? "user" : "assistant"
                    sqlite3_bind_text(msgStmt, 3, utf8(role), -1, transient)
                    sqlite3_bind_double(msgStmt, 4, message.createdAt)
                    sqlite3_bind_int64(msgStmt, 5, Int64(idx))
                    sqlite3_bind_text(msgStmt, 6, utf8(block), -1, transient)
                    if runState == "running" {
                        sqlite3_bind_null(msgStmt, 7)
                    } else {
                        sqlite3_bind_text(msgStmt, 7, utf8(Self.subagentOutcome(conv.statusRaw)), -1, transient)
                    }
                    if sqlite3_step(msgStmt) != SQLITE_DONE { ok = false; break }
                }
            }

            // [阶段 4 · 剪枝] 本次快照里没有的子代理必须从镜像删除：
            // 否则「关闭子代理」后，去抖保存把空/较新快照写回时，旧行会永久残留
            // （真机实证：close_subagent 后 mirror 行仍在）。
            if ok {
                let keep = conversations.map { "\'\($0.id.uuidString)\'" }.joined(separator: ",")
                let pruneSQL = keep.isEmpty
                    ? "DELETE FROM conversations WHERE kind='subagent' AND parent_id='\(parentID.uuidString)'"
                    : "DELETE FROM conversations WHERE kind='subagent' AND parent_id='\(parentID.uuidString)' AND id NOT IN (\(keep))"
                _ = exec(pruneSQL)
            }
            if ok { _ = exec("COMMIT") } else { _ = exec("ROLLBACK") }
        }
    }

    /// 读取某主会话下的子代理会话（阶段 4 统一读路径）。
    /// [阶段 4] 清掉历史 `subagent_store` blob（迁移到行级之后调用；幂等）。
    func clearSubagentStoreBlobs() {
        queue.sync {
            openIfNeeded()
            guard let db else { return }
            exec("DELETE FROM session_blobs WHERE kind='subagent_store'")
            _ = db
        }
    }

    /// [阶段 4] 镜像里有子代理的主会话 id 列表。
    /// blob 停写后，新会话没有 blob 行；读取迭代必须以「镜像存在」为准，否则会整段漏加载。
    func subagentMirrorParentIDs() -> [UUID] {
        queue.sync {
            openIfNeeded()
            guard let db else { return [] }
            var out: [UUID] = []
            var stmt: OpaquePointer?
            let sql = "SELECT DISTINCT parent_id FROM conversations WHERE kind='subagent' AND parent_id IS NOT NULL"
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
            defer { sqlite3_finalize(stmt) }
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let c = sqlite3_column_text(stmt, 0), let id = UUID(uuidString: String(cString: c)) {
                    out.append(id)
                }
            }
            return out
        }
    }



    func loadSubagentConversations(parentID: UUID) -> [(id: UUID, name: String, statusRaw: String, messageCount: Int)] {
        queue.sync {
            openIfNeeded()
            guard let db else { return [] }
            var out: [(UUID, String, String, Int)] = []
            var stmt: OpaquePointer?
            let sql = """
            SELECT c.id, c.title, c.run_state,
                   (SELECT COUNT(*) FROM conversation_messages m WHERE m.session_id = c.id)
            FROM conversations c WHERE c.kind = 'subagent' AND c.parent_id = ? ORDER BY c.updated_at DESC
            """
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_text(stmt, 1, utf8(parentID.uuidString), -1, transient)
            while sqlite3_step(stmt) == SQLITE_ROW {
                guard let id = UUID(uuidString: colText(stmt, 0)) else { continue }
                out.append((id, colText(stmt, 1), colText(stmt, 2), Int(sqlite3_column_int64(stmt, 3))))
            }
            return out.map { (id: $0.0, name: $0.1, statusRaw: $0.2, messageCount: $0.3) }
        }
    }

    /// [V7] `PRAGMA foreign_key_check` 违例条数（0 = 外键一致）。诊断与单测用。
    func foreignKeyCheckViolations() -> Int {
        queue.sync {
            openIfNeeded()
            guard let db else { return -1 }
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, "PRAGMA foreign_key_check", -1, &stmt, nil) == SQLITE_OK else { return -1 }
            defer { sqlite3_finalize(stmt) }
            var count = 0
            while sqlite3_step(stmt) == SQLITE_ROW { count += 1 }
            return count
        }
    }

    /// [V7] 当前 schema `user_version`。
    func schemaUserVersion() -> Int {
        queue.sync {
            openIfNeeded()
            guard let db else { return -1 }
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, "PRAGMA user_version", -1, &stmt, nil) == SQLITE_OK else { return -1 }
            defer { sqlite3_finalize(stmt) }
            guard sqlite3_step(stmt) == SQLITE_ROW else { return -1 }
            return Int(sqlite3_column_int64(stmt, 0))
        }
    }

    /// [阶段 4] 删除**单个**子代理的镜像会话与消息（`close_subagent` / 长按删除时调用）。
    func deleteSubagentMirror(subagentID: UUID) {
        queue.sync {
            openIfNeeded()
            _ = exec("DELETE FROM conversations WHERE id = '\(subagentID.uuidString)' AND kind = 'subagent'")
        }
    }

    /// [阶段 4] 删除某主会话下的全部子代理镜像行（`/clear` 或删除会话时调用）。
    func deleteSubagentMirror(parentID: UUID) {
        queue.sync {
            openIfNeeded()
            guard let db else { return }
            for subID in subagentIDs(parentID: parentID, db: db) {
                _ = exec("DELETE FROM conversations WHERE id = '\(subID)'")
            }
            _ = exec("DELETE FROM conversations WHERE kind = 'subagent' AND parent_id = '\(parentID.uuidString)'")
        }
    }


    private func subagentIDs(parentID: UUID, db: OpaquePointer) -> [String] {
        var ids: [String] = []
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT id FROM conversations WHERE kind='subagent' AND parent_id = ?", -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, utf8(parentID.uuidString), -1, transient)
        while sqlite3_step(stmt) == SQLITE_ROW {
            ids.append(colText(stmt, 0))
        }
        return ids
    }

    static func subagentRunState(_ statusRaw: String) -> String {
        switch statusRaw {
        case "running": return "running"
        case "completed": return "completed"
        case "error": return "error"
        case "cancelled": return "idle"
        default: return "idle"
        }
    }

    private static func subagentOutcome(_ statusRaw: String) -> String {
        switch statusRaw {
        case "completed": return "completed"
        case "error": return "error"
        case "cancelled": return "stopped"
        default: return "completed"
        }
    }

    /// [阶段 3] 批量保存 item 实测高度（按 contentKey + 宽度）。
    func saveItemHeights(_ entries: [(key: String, width: Int, height: CGFloat)]) {
        guard !entries.isEmpty else { return }
        queue.sync {
            openIfNeeded()
            guard let db else { return }
            guard exec("BEGIN TRANSACTION") else { return }
            var ok = true
            var stmt: OpaquePointer?
            let sql = """
            INSERT INTO item_heights (item_key, width, height, updated_at) VALUES (?,?,?,?)
            ON CONFLICT(item_key, width) DO UPDATE SET height=excluded.height, updated_at=excluded.updated_at
            """
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) != SQLITE_OK { ok = false }
            if ok {
                let now = Date().timeIntervalSince1970
                for e in entries {
                    sqlite3_reset(stmt)
                    sqlite3_bind_text(stmt, 1, utf8(e.key), -1, transient)
                    sqlite3_bind_int64(stmt, 2, Int64(e.width))
                    sqlite3_bind_double(stmt, 3, Double(e.height))
                    sqlite3_bind_double(stmt, 4, now)
                    if sqlite3_step(stmt) != SQLITE_DONE { ok = false; break }
                }
            }
            sqlite3_finalize(stmt)
            if ok { _ = exec("COMMIT") } else { _ = exec("ROLLBACK") }
        }
    }

    /// [阶段 3] 读取 item 高度（冷启动预载）。
    func loadItemHeights() -> [(key: String, width: Int, height: CGFloat)] {
        queue.sync {
            openIfNeeded()
            guard let db else { return [] }
            var out: [(String, Int, CGFloat)] = []
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db,
                "SELECT item_key, width, height FROM item_heights ORDER BY updated_at DESC LIMIT 20000",
                -1, &stmt, nil) == SQLITE_OK else { return [] }
            defer { sqlite3_finalize(stmt) }
            while sqlite3_step(stmt) == SQLITE_ROW {
                out.append((colText(stmt, 0), Int(sqlite3_column_int64(stmt, 1)),
                            CGFloat(sqlite3_column_double(stmt, 2))))
            }
            return out.map { (key: $0.0, width: $0.1, height: $0.2) }
        }
    }

    // MARK: - Domain v2 读取接口（阶段 3 切换读路径时使用）

    /// 读全部会话的 Domain 快照（值类型，供主线程构造对象）。
    func loadDomainSessions() -> [DomainSessionSnapshot] {
        queue.sync {
            openIfNeeded()
            guard let db else { return [] }
            var sessions: [DomainSessionSnapshot] = []
            var stmt: OpaquePointer?
            let sql = """
            SELECT id, kind, parent_id, title, title_is_placeholder, model_name, agent_name,
                   source, run_state, is_pinned, created_at, updated_at, metadata_json
            FROM conversations ORDER BY updated_at DESC
            """
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                AppLogger.shared.error("loadDomainSessions: conversations prepare 失败", category: "Session", subsystem: "SQLite")
                return []
            }
            var bySession: [UUID: DomainSession] = [:]
            var order: [UUID] = []
            defer { sqlite3_finalize(stmt) }
            while sqlite3_step(stmt) == SQLITE_ROW {
                guard let sid = UUID(uuidString: colText(stmt, 0)) else { continue }
                let session = DomainSession(
                    id: sid,
                    kind: ConversationKind(rawValue: colText(stmt, 1)) ?? .main,
                    parentID: colOptText(stmt, 2).flatMap { UUID(uuidString: $0) },
                    title: colText(stmt, 3),
                    titleIsPlaceholder: Self.b(colInt64(stmt, 4)),
                    modelName: colText(stmt, 5),
                    agentName: colText(stmt, 6),
                    source: colText(stmt, 7),
                    runState: ConversationRunState(rawValue: colText(stmt, 8)) ?? .idle,
                    isPinned: Self.b(colInt64(stmt, 9)),
                    createdAt: Self.date(colDouble(stmt, 10)),
                    updatedAt: Self.date(colDouble(stmt, 11)),
                    metadataJSON: colOptText(stmt, 12)
                )
                bySession[sid] = session
                order.append(sid)
            }

            // 消息（一次查全量，按 session 归并；阶段 3 再按需分页）
            var msgStmt: OpaquePointer?
            let msgSQL = """
            SELECT id, session_id, role, created_at, seq, blocks_json, api_replay_suffix, outcome, metrics_json
            FROM conversation_messages ORDER BY session_id, seq ASC
            """
            guard sqlite3_prepare_v2(db, msgSQL, -1, &msgStmt, nil) == SQLITE_OK else {
                AppLogger.shared.error("loadDomainSessions: messages prepare 失败", category: "Session", subsystem: "SQLite")
                return order.compactMap { bySession[$0] }.map { DomainSessionSnapshot(session: $0, messages: []) }
            }
            defer { sqlite3_finalize(msgStmt) }
            var messagesBySession: [UUID: [DomainMessage]] = [:]
            let decoder = JSONDecoder()
            while sqlite3_step(msgStmt) == SQLITE_ROW {
                guard let sid = UUID(uuidString: colText(msgStmt, 1)),
                      let mid = UUID(uuidString: colText(msgStmt, 0)) else { continue }
                let blocksJSON = colText(msgStmt, 5)
                let blocks = (blocksJSON.data(using: .utf8)).flatMap { try? decoder.decode([DomainBlock].self, from: $0) } ?? []
                let message = DomainMessage(
                    id: mid,
                    sessionID: sid,
                    role: colText(msgStmt, 2),
                    createdAt: Self.date(colDouble(msgStmt, 3)),
                    seq: colInt64(msgStmt, 4),
                    blocks: blocks,
                    apiReplaySuffix: colOptText(msgStmt, 6),
                    outcome: colOptText(msgStmt, 7).flatMap { MessageOutcome(rawValue: $0) },
                    metricsJSON: colOptText(msgStmt, 8)
                )
                messagesBySession[sid, default: []].append(message)
            }

            sessions = order.compactMap { sid in
                guard let session = bySession[sid] else { return nil }
                return DomainSessionSnapshot(session: session, messages: messagesBySession[sid] ?? [])
            }
            return sessions
        }
    }

    /// 在**同一事务内**把一份会话快照镜像进 v2 表（UPSERT + 按 id 剪枝）。
    private func mirrorSessionLocked(db: OpaquePointer, rows: SessionPersistRows) -> Bool {
        // 会话行
        var stmt: OpaquePointer?
        let sql = """
        INSERT INTO conversations (id, kind, parent_id, title, title_is_placeholder, model_name,
                                   agent_name, source, run_state, is_pinned, created_at, updated_at, metadata_json)
        VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?)
        ON CONFLICT(id) DO UPDATE SET title=excluded.title,
            title_is_placeholder=excluded.title_is_placeholder,
            model_name=excluded.model_name, agent_name=excluded.agent_name,
            source=excluded.source, run_state=excluded.run_state, is_pinned=excluded.is_pinned,
            updated_at=excluded.updated_at, metadata_json=excluded.metadata_json
        """
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return false }
        let sid = rows.id.uuidString
        let runState = ConversationRunState(rawValue: rows.statusRaw) ?? .idle
        sqlite3_bind_text(stmt, 1, utf8(sid), -1, transient)
        sqlite3_bind_text(stmt, 2, utf8(ConversationKind.main.rawValue), -1, transient)
        sqlite3_bind_null(stmt, 3)
        sqlite3_bind_text(stmt, 4, utf8(rows.title), -1, transient)
        sqlite3_bind_int64(stmt, 5, Self.i(rows.titleIsPlaceholder))
        sqlite3_bind_text(stmt, 6, utf8(rows.modelName), -1, transient)
        sqlite3_bind_text(stmt, 7, utf8(rows.agentName), -1, transient)
        sqlite3_bind_text(stmt, 8, utf8(rows.source), -1, transient)
        sqlite3_bind_text(stmt, 9, utf8(runState.rawValue), -1, transient)
        sqlite3_bind_int64(stmt, 10, Self.i(rows.isPinned))
        sqlite3_bind_double(stmt, 11, Self.d(rows.createdAt))
        sqlite3_bind_double(stmt, 12, Self.d(rows.updatedAt))
        sqlite3_bind_text(stmt, 13, utf8(Self.mirrorMetadataJSON(rows) ?? "{}"), -1, transient)
        let sessionOK = sqlite3_step(stmt) == SQLITE_DONE
        sqlite3_finalize(stmt)
        guard sessionOK else { return false }

        // 消息行
        var msgStmt: OpaquePointer?
        let msgSQL = """
        INSERT INTO conversation_messages (id, session_id, role, created_at, seq, blocks_json, api_replay_suffix, outcome, metrics_json)
        VALUES (?,?,?,?,?,?,?,?,?)
        ON CONFLICT(id) DO UPDATE SET session_id=excluded.session_id, role=excluded.role,
            created_at=excluded.created_at, seq=excluded.seq, blocks_json=excluded.blocks_json,
            api_replay_suffix=excluded.api_replay_suffix, outcome=excluded.outcome, metrics_json=excluded.metrics_json
        """
        guard sqlite3_prepare_v2(db, msgSQL, -1, &msgStmt, nil) == SQLITE_OK else { return false }
        defer { sqlite3_finalize(msgStmt) }
        for (idx, row) in rows.messages.enumerated() {
            sqlite3_reset(msgStmt)
            let blocks = Self.mirrorBlocks(row)
            let blocksJSON = (try? JSONEncoder().encode(blocks)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
            sqlite3_bind_text(msgStmt, 1, utf8(row.id.uuidString), -1, transient)
            sqlite3_bind_text(msgStmt, 2, utf8(sid), -1, transient)
            sqlite3_bind_text(msgStmt, 3, utf8(row.roleRaw), -1, transient)
            sqlite3_bind_double(msgStmt, 4, Self.d(row.createdAt))
            sqlite3_bind_int64(msgStmt, 5, Int64(idx))
            sqlite3_bind_text(msgStmt, 6, utf8(blocksJSON), -1, transient)
            if let suffix = row.apiContextSuffix, !suffix.isEmpty {
                sqlite3_bind_text(msgStmt, 7, utf8(suffix), -1, transient)
            } else {
                sqlite3_bind_null(msgStmt, 7)
            }
            if let outcome = Self.mirrorOutcome(row) {
                sqlite3_bind_text(msgStmt, 8, utf8(outcome.rawValue), -1, transient)
            } else {
                sqlite3_bind_null(msgStmt, 8)
            }
            if let metrics = Self.mirrorMetricsJSON(row) {
                sqlite3_bind_text(msgStmt, 9, utf8(metrics), -1, transient)
            } else {
                sqlite3_bind_null(msgStmt, 9)
            }
            guard sqlite3_step(msgStmt) == SQLITE_DONE else { return false }
        }

        // 剪枝：v2 里存在、本次快照没有的消息（先查现有 id，再删差集）
        var existing: [String] = []
        var sel: OpaquePointer?
        if sqlite3_prepare_v2(db, "SELECT id FROM conversation_messages WHERE session_id = ?", -1, &sel, nil) == SQLITE_OK {
            sqlite3_bind_text(sel, 1, utf8(sid), -1, transient)
            while sqlite3_step(sel) == SQLITE_ROW {
                if let c = colOptText(sel, 0) { existing.append(c) }
            }
            sqlite3_finalize(sel)
        }
        let keep = Set(rows.messages.map { $0.id.uuidString })
        let removed = existing.filter { !keep.contains($0) }
        if !removed.isEmpty {
            let placeholders = Array(repeating: "?", count: removed.count).joined(separator: ",")
            var del: OpaquePointer?
            if sqlite3_prepare_v2(db, "DELETE FROM conversation_messages WHERE session_id = ? AND id IN (\(placeholders))", -1, &del, nil) == SQLITE_OK {
                sqlite3_bind_text(del, 1, utf8(sid), -1, transient)
                for (i, id) in removed.enumerated() {
                    sqlite3_bind_text(del, Int32(i + 2), utf8(id), -1, transient)
                }
                _ = sqlite3_step(del)
                sqlite3_finalize(del)
            }
        }
        return true
    }

    /// [2026-11-21 阶段 1] 影子一致性校验：只比计数与抽样消息，用于确认 Dual-Write 没漏写。
    /// 不一致时留 error 日志（不影响旧链路），阶段 2 把它升级成断言/单测。
    func verifyDomainMirror() {
        queue.sync {
            openIfNeeded()
            guard let db else { return }
            func count(_ sql: String) -> Int {
                var stmt: OpaquePointer?
                guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return -1 }
                defer { sqlite3_finalize(stmt) }
                guard sqlite3_step(stmt) == SQLITE_ROW else { return -1 }
                return Int(sqlite3_column_int64(stmt, 0))
            }
            let oldSessions = count("SELECT COUNT(*) FROM sessions")
            let newSessions = count("SELECT COUNT(*) FROM conversations")
            let oldMsgs = count("SELECT COUNT(*) FROM messages")
            let newMsgs = count("SELECT COUNT(*) FROM conversation_messages")
            if oldSessions == newSessions, oldMsgs == newMsgs {
                AppLogger.shared.info("[DomainV2] 影子一致 sessions=\(newSessions) messages=\(newMsgs)",
                                      category: "Session", subsystem: "SQLite")
            } else {
                AppLogger.shared.error("[DomainV2] 影子不一致 old=(sessions=\(oldSessions),messages=\(oldMsgs)) v2=(sessions=\(newSessions),messages=\(newMsgs))",
                                       category: "Session", subsystem: "SQLite")
            }
        }
    }

    /// 首次启动时把旧表数据整体回填进 v2（幂等，只跑一次）。
    func mirrorDomainIfNeeded(_ rowsList: [SessionPersistRows]) {
        guard !UserDefaults.standard.bool(forKey: Self.domainMirrorFlagKey) else { return }
        queue.sync {
            openIfNeeded()
            guard let db else { return }
            guard exec("BEGIN TRANSACTION") else { return }
            var ok = createDomainTablesLocked(db: db)
            if ok {
                for rows in rowsList {
                    if !mirrorSessionLocked(db: db, rows: rows) { ok = false; break }
                }
            }
            if ok { _ = exec("COMMIT") } else { _ = exec("ROLLBACK") }
            if ok {
                UserDefaults.standard.set(true, forKey: Self.domainMirrorFlagKey)
                AppLogger.shared.info("[DomainV2] 回填完成 sessions=\(rowsList.count)", category: "Session", subsystem: "SQLite")
            } else {
                AppLogger.shared.error("[DomainV2] 回填失败（下次启动重试）", category: "Session", subsystem: "SQLite")
            }
        }
    }

    // MARK: - 编码辅助

    private static func d(_ date: Date) -> Double { date.timeIntervalSince1970 }
    private static func date(_ v: Double) -> Date { Date(timeIntervalSince1970: v) }
    private static func i(_ b: Bool) -> Int64 { b ? 1 : 0 }
    private static func b(_ v: Int64) -> Bool { v != 0 }
    /// [UUID]? → JSON 文本或 nil。
    private static func mcpIDsJSON(_ ids: [UUID]?) -> String? {
        guard let ids else { return nil }
        guard let data = try? JSONEncoder().encode(ids.map(\.uuidString)) else { return nil }
        return String(data: data, encoding: .utf8)
    }
    private static func mcpIDs(_ json: String?) -> [UUID]? {
        guard let json, let data = json.data(using: .utf8),
              let arr = try? JSONDecoder().decode([String].self, from: data) else { return nil }
        return arr.compactMap { UUID(uuidString: $0) }
    }

    // MARK: - 会话主数据

    /// 持久化一个会话(便捷入口:内部提取行快照;迁移器等同步场景使用)。
    func saveSession(_ session: ChatSession) {
        saveSessionRows(SessionPersistRows.extract(from: session))
    }

    /// 持久化一个会话(含消息):事务内 upsert sessions 行 + 全量替换 messages 行。
    /// 返回是否成功;任何 prepare/bind/step/COMMIT 失败都会回滚并记录日志(不静默丢数据)。
    @discardableResult
    func saveSessionRows(_ rows: SessionPersistRows) -> Bool {
        queue.sync {
            openIfNeeded()
            guard let db else {
                AppLogger.shared.error("SQLiteStore.saveSessionRows: 数据库未打开,会话 \(rows.id) 未落盘",
                                       category: "Session", subsystem: "SQLite")
                return false
            }
            guard exec("BEGIN TRANSACTION") else {
                AppLogger.shared.error("SQLiteStore.saveSessionRows: BEGIN 失败 session=\(rows.id)",
                                       category: "Session", subsystem: "SQLite")
                return false
            }
            let sid = rows.id.uuidString
            var ok = upsertSessionRow(db, sid: sid, rows: rows)
            if ok { ok = upsertAllMessageRows(db, sid: sid, rows: rows.messages) }
            if ok { ok = pruneMessageRows(db, sid: sid, keep: rows.messages.map(\.id)) }
            if ok {
                // [2026-11-21 阶段 1] 同一事务内镜像进 v2（影子存储：失败只记日志，不影响旧写）
                // [T3] 双写切换后由 `SQLiteConversationPersistence` 用**新领域模型**写 v2：
                // 两套编码（旧 DomainBlock / 新 Block）不能同时写同一张表，故互斥。
                if !RewritePhase.domainDualWrite, !mirrorSessionLocked(db: db, rows: rows) {
                    AppLogger.shared.error("SQLiteStore.saveSessionRows: v2 镜像失败 session=\(rows.id)（旧表已写）",
                                           category: "Session", subsystem: "SQLite")
                }
                guard exec("COMMIT") else {
                    _ = exec("ROLLBACK")
                    AppLogger.shared.error("SQLiteStore.saveSessionRows: COMMIT 失败(已回滚) session=\(rows.id)",
                                           category: "Session", subsystem: "SQLite")
                    return false
                }
            } else {
                _ = exec("ROLLBACK")
                AppLogger.shared.error("SQLiteStore.saveSessionRows: 写入失败(已回滚) session=\(rows.id)",
                                       category: "Session", subsystem: "SQLite")
            }
            return ok
        }
    }

    private func upsertSessionRow(_ db: OpaquePointer, sid: String, rows: SessionPersistRows) -> Bool {
        let sql = """
        INSERT INTO sessions (id, title, title_is_placeholder, created_at, updated_at, model_name, agent_name,
                              source, status_raw, is_pinned, reviewed_message_count, icon, icon_color,
                              icon_background_color, thinking_level, summary, compact_anchor_id,
                              compact_summary, disabled_mcp_server_ids)
        VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
        ON CONFLICT(id) DO UPDATE SET
            title=excluded.title, title_is_placeholder=excluded.title_is_placeholder,
            created_at=excluded.created_at, updated_at=excluded.updated_at,
            model_name=excluded.model_name, agent_name=excluded.agent_name,
            source=excluded.source, status_raw=excluded.status_raw,
            is_pinned=excluded.is_pinned, reviewed_message_count=excluded.reviewed_message_count,
            icon=excluded.icon, icon_color=excluded.icon_color,
            icon_background_color=excluded.icon_background_color,
            thinking_level=excluded.thinking_level, summary=excluded.summary,
            compact_anchor_id=excluded.compact_anchor_id, compact_summary=excluded.compact_summary,
            disabled_mcp_server_ids=excluded.disabled_mcp_server_ids
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            AppLogger.shared.error("SQLiteStore.upsertSessionRow: prepare 失败 session=\(rows.id)",
                                   category: "Session", subsystem: "SQLite")
            return false
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, utf8(sid), -1, transient)
        sqlite3_bind_text(stmt, 2, utf8(rows.title), -1, transient)
        sqlite3_bind_int64(stmt, 3, Self.i(rows.titleIsPlaceholder))
        sqlite3_bind_double(stmt, 4, Self.d(rows.createdAt))
        sqlite3_bind_double(stmt, 5, Self.d(rows.updatedAt))
        sqlite3_bind_text(stmt, 6, utf8(rows.modelName), -1, transient)
        sqlite3_bind_text(stmt, 7, utf8(rows.agentName), -1, transient)
        sqlite3_bind_text(stmt, 8, utf8(rows.source), -1, transient)
        sqlite3_bind_text(stmt, 9, utf8(rows.statusRaw), -1, transient)
        sqlite3_bind_int64(stmt, 10, Self.i(rows.isPinned))
        sqlite3_bind_int64(stmt, 11, Int64(rows.reviewedMessageCount))
        bindOptText(stmt, 12, rows.icon)
        bindOptText(stmt, 13, rows.iconColor)
        bindOptText(stmt, 14, rows.iconBackgroundColor)
        bindOptText(stmt, 15, rows.thinkingLevel)
        bindOptText(stmt, 16, rows.summary)
        bindOptText(stmt, 17, rows.compactAnchorID?.uuidString)
        bindOptText(stmt, 18, rows.compactSummary)
        bindOptText(stmt, 19, Self.mcpIDsJSON(rows.disabledMCPServerIDs))
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            AppLogger.shared.error("SQLiteStore.upsertSessionRow: step 失败 session=\(rows.id) err=\(String(cString: sqlite3_errmsg(db)))",
                                   category: "Session", subsystem: "SQLite")
            return false
        }
        return true
    }

    /// [2026-11-21 审计 P6·重做] 幂等 UPSERT 整份消息快照。
    /// 内容未变的行由 SQLite 的 `WHERE ... IS NOT excluded...` 守卫跳过实际写入，
    /// 既避免"每次保存重写整会话"，也不在落盘线程上做哈希/字符串分配。
    private func upsertAllMessageRows(_ db: OpaquePointer, sid: String,
                                      rows: [SessionPersistRows.MessageRow]) -> Bool {
        let sql = """
        INSERT INTO messages (id, session_id, role_raw, content, created_at, is_streaming,
                              is_paused, was_stopped, was_interrupted, task_elapsed_seconds,
                              tool_call_name, tool_call_result, tool_calls_data, attachments_data,
                              reasoning, preview_text, reasoning_segments_data, api_context_suffix,
                              output_speed_tps, sort_order)
        VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
        ON CONFLICT(id) DO UPDATE SET
            role_raw=excluded.role_raw, content=excluded.content, created_at=excluded.created_at,
            is_streaming=excluded.is_streaming, is_paused=excluded.is_paused,
            was_stopped=excluded.was_stopped, was_interrupted=excluded.was_interrupted,
            task_elapsed_seconds=excluded.task_elapsed_seconds,
            tool_call_name=excluded.tool_call_name, tool_call_result=excluded.tool_call_result,
            tool_calls_data=excluded.tool_calls_data, attachments_data=excluded.attachments_data,
            reasoning=excluded.reasoning, preview_text=excluded.preview_text,
            reasoning_segments_data=excluded.reasoning_segments_data,
            api_context_suffix=excluded.api_context_suffix,
            output_speed_tps=excluded.output_speed_tps, sort_order=excluded.sort_order
        WHERE messages.role_raw IS NOT excluded.role_raw
           OR messages.content IS NOT excluded.content
           OR messages.created_at IS NOT excluded.created_at
           OR messages.is_streaming IS NOT excluded.is_streaming
           OR messages.is_paused IS NOT excluded.is_paused
           OR messages.was_stopped IS NOT excluded.was_stopped
           OR messages.was_interrupted IS NOT excluded.was_interrupted
           OR messages.task_elapsed_seconds IS NOT excluded.task_elapsed_seconds
           OR messages.tool_call_name IS NOT excluded.tool_call_name
           OR messages.tool_call_result IS NOT excluded.tool_call_result
           OR messages.tool_calls_data IS NOT excluded.tool_calls_data
           OR messages.attachments_data IS NOT excluded.attachments_data
           OR messages.reasoning IS NOT excluded.reasoning
           OR messages.preview_text IS NOT excluded.preview_text
           OR messages.reasoning_segments_data IS NOT excluded.reasoning_segments_data
           OR messages.api_context_suffix IS NOT excluded.api_context_suffix
           OR messages.output_speed_tps IS NOT excluded.output_speed_tps
           OR messages.sort_order IS NOT excluded.sort_order
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            AppLogger.shared.error("SQLiteStore.upsertAllMessageRows: prepare 失败 session=\(sid) err=\(String(cString: sqlite3_errmsg(db)))",
                                   category: "Session", subsystem: "SQLite")
            return false
        }
        defer { sqlite3_finalize(stmt) }
        for (idx, m) in rows.enumerated() {
            sqlite3_reset(stmt)
            bindMessageRow(stmt, m, sessionID: sid, sortOrder: Int64(idx))
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                AppLogger.shared.error("SQLiteStore.upsertAllMessageRows: step 失败 session=\(sid) idx=\(idx) err=\(String(cString: sqlite3_errmsg(db)))",
                                       category: "Session", subsystem: "SQLite")
                return false
            }
        }
        return true
    }

    /// 按 id 删除本次快照里已不存在的消息（会话内删除消息/清空）。
    private func pruneMessageRows(_ db: OpaquePointer, sid: String, keep: [UUID]) -> Bool {
        var existing: [UUID] = []
        var sel: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT id FROM messages WHERE session_id = ?", -1, &sel, nil) == SQLITE_OK else {
            AppLogger.shared.error("SQLiteStore.pruneMessageRows: SELECT prepare 失败 session=\(sid)",
                                   category: "Session", subsystem: "SQLite")
            return false
        }
        defer { sqlite3_finalize(sel) }
        sqlite3_bind_text(sel, 1, utf8(sid), -1, transient)
        while sqlite3_step(sel) == SQLITE_ROW {
            if let raw = colOptText(sel, 0), let id = UUID(uuidString: raw) { existing.append(id) }
        }
        let keepSet = Set(keep)
        let removed = existing.filter { !keepSet.contains($0) }
        guard !removed.isEmpty else { return true }

        let placeholders = Array(repeating: "?", count: removed.count).joined(separator: ",")
        var del: OpaquePointer?
        guard sqlite3_prepare_v2(db, "DELETE FROM messages WHERE session_id = ? AND id IN (\(placeholders))",
                                 -1, &del, nil) == SQLITE_OK else {
            AppLogger.shared.error("SQLiteStore.pruneMessageRows: DELETE prepare 失败 session=\(sid)",
                                   category: "Session", subsystem: "SQLite")
            return false
        }
        defer { sqlite3_finalize(del) }
        sqlite3_bind_text(del, 1, utf8(sid), -1, transient)
        for (i, id) in removed.enumerated() {
            sqlite3_bind_text(del, Int32(i + 2), utf8(id.uuidString), -1, transient)
        }
        guard sqlite3_step(del) == SQLITE_DONE else {
            AppLogger.shared.error("SQLiteStore.pruneMessageRows: DELETE step 失败 session=\(sid) err=\(String(cString: sqlite3_errmsg(db)))",
                                   category: "Session", subsystem: "SQLite")
            return false
        }
        return true
    }

    /// 绑定一行 messages 的 20 个参数（bindMessageRow 与 replaceMessageRows 共用，避免两处漂移）。
    private func bindMessageRow(_ stmt: OpaquePointer?, _ m: SessionPersistRows.MessageRow,
                                sessionID: String, sortOrder: Int64) {
        sqlite3_bind_text(stmt, 1, utf8(m.id.uuidString), -1, transient)
        sqlite3_bind_text(stmt, 2, utf8(sessionID), -1, transient)
        sqlite3_bind_text(stmt, 3, utf8(m.roleRaw), -1, transient)
        sqlite3_bind_text(stmt, 4, utf8(m.content), -1, transient)
        sqlite3_bind_double(stmt, 5, Self.d(m.createdAt))
        sqlite3_bind_int64(stmt, 6, Self.i(m.isStreaming))
        sqlite3_bind_int64(stmt, 7, Self.i(m.isPaused))
        bindOptInt64(stmt, 8, m.wasStopped.map { Self.i($0) })
        sqlite3_bind_int64(stmt, 9, Self.i(m.wasInterrupted))
        bindOptDouble(stmt, 10, m.taskElapsedSeconds)
        bindOptText(stmt, 11, m.toolCallName)
        bindOptText(stmt, 12, m.toolCallResult)
        bindOptBlob(stmt, 13, m.toolCallsData)
        bindOptBlob(stmt, 14, m.attachmentsData)
        bindOptText(stmt, 15, m.reasoning)
        bindOptText(stmt, 16, m.previewText)
        bindOptBlob(stmt, 17, m.reasoningSegmentsData)
        bindOptText(stmt, 18, m.apiContextSuffix)
        bindOptDouble(stmt, 19, m.outputSpeedTPS)
        sqlite3_bind_int64(stmt, 20, sortOrder)
    }

    /// [2026-11-21] 终态最小落盘（审计 D1/D8）：只更新会话状态 + 一条 assistant 消息行。
    /// 与 `replaceMessageRows` 的全量删插相比，这是一次小事务：调用方可以同步等待它完成
    /// （几毫秒），而不必在主线程重写整个会话，也不用担心"先删检查点、异步写还没跑"的丢数据窗口。
    ///
    /// - Returns: 是否提交成功。失败时调用方**不应**清理检查点（留给下次启动恢复）。
    @discardableResult
    func saveTerminalState(sessionID: UUID, statusRaw: String, updatedAt: Date,
                           message: SessionPersistRows.MessageRow, sortOrder: Int) -> Bool {
        queue.sync {
            openIfNeeded()
            guard let db else {
                AppLogger.shared.error(
                    "SQLiteStore.saveTerminalState: 数据库未打开，会话 \(sessionID.uuidString.prefix(8)) 终态未落盘",
                    category: "Session", subsystem: "SQLite")
                return false
            }
            guard exec("BEGIN IMMEDIATE TRANSACTION") else { return false }
            var ok = true

            var ustmt: OpaquePointer?
            if sqlite3_prepare_v2(db, "UPDATE sessions SET status_raw = ?, updated_at = ? WHERE id = ?",
                                  -1, &ustmt, nil) == SQLITE_OK {
                defer { sqlite3_finalize(ustmt) }
                sqlite3_bind_text(ustmt, 1, utf8(statusRaw), -1, transient)
                sqlite3_bind_double(ustmt, 2, Self.d(updatedAt))
                sqlite3_bind_text(ustmt, 3, utf8(sessionID.uuidString), -1, transient)
                ok = sqlite3_step(ustmt) == SQLITE_DONE
            } else {
                ok = false
            }

            if ok {
                var mstmt: OpaquePointer?
                let sql = """
                INSERT OR REPLACE INTO messages (id, session_id, role_raw, content, created_at, is_streaming,
                                                 is_paused, was_stopped, was_interrupted, task_elapsed_seconds,
                                                 tool_call_name, tool_call_result, tool_calls_data, attachments_data,
                                                 reasoning, preview_text, reasoning_segments_data, api_context_suffix,
                                                 output_speed_tps, sort_order)
                VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
                """
                if sqlite3_prepare_v2(db, sql, -1, &mstmt, nil) == SQLITE_OK {
                    defer { sqlite3_finalize(mstmt) }
                    bindMessageRow(mstmt, message, sessionID: sessionID.uuidString, sortOrder: Int64(sortOrder))
                    ok = sqlite3_step(mstmt) == SQLITE_DONE
                } else {
                    ok = false
                }
            }

            if ok {
                ok = exec("COMMIT")
            }
            if !ok {
                _ = exec("ROLLBACK")
                AppLogger.shared.error(
                    "SQLiteStore.saveTerminalState 失败 session=\(sessionID.uuidString.prefix(8)): \(String(cString: sqlite3_errmsg(db)))",
                    category: "Session", subsystem: "SQLite")
            }
            return ok
        }
    }

    /// 全量读取所有会话(含消息),按 updatedAt 降序。
    /// 读取全部会话的**值类型快照**（审计 D12）。
    /// 不再在后台队列里构造 `ChatSession`（ObservableObject，非 Sendable）再跨隔离域交给主线程；
    /// 由 `SessionManager` 在 MainActor 上根据快照构造对象，类型系统即可保证安全。
    func loadSessionRows() -> [SessionPersistRows] {
        queue.sync {
            openIfNeeded()
            guard let db else { return [] }
            var sessions: [SessionPersistRows] = []
            var sstmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, """
                SELECT id, title, title_is_placeholder, created_at, updated_at, model_name, agent_name,
                       source, status_raw, is_pinned, reviewed_message_count, icon, icon_color,
                       icon_background_color, thinking_level, summary, compact_anchor_id,
                       compact_summary, disabled_mcp_server_ids
                FROM sessions ORDER BY updated_at DESC
                """, -1, &sstmt, nil) == SQLITE_OK else {
                AppLogger.shared.error(
                    "SQLiteStore.loadSessionRows: sessions prepare 失败 \(String(cString: sqlite3_errmsg(db)))",
                    category: "Session", subsystem: "SQLite"
                )
                return []
            }
            defer { sqlite3_finalize(sstmt) }
            while sqlite3_step(sstmt) == SQLITE_ROW {
                sessions.append(SessionPersistRows(
                    id: UUID(uuidString: colText(sstmt, 0)) ?? UUID(),
                    title: colText(sstmt, 1),
                    titleIsPlaceholder: Self.b(colInt64(sstmt, 2)),
                    createdAt: Self.date(colDouble(sstmt, 3)),
                    updatedAt: Self.date(colDouble(sstmt, 4)),
                    modelName: colText(sstmt, 5),
                    agentName: colText(sstmt, 6),
                    source: colText(sstmt, 7),
                    statusRaw: colText(sstmt, 8),
                    isPinned: Self.b(colInt64(sstmt, 9)),
                    reviewedMessageCount: Int(colInt64(sstmt, 10)),
                    icon: colOptText(sstmt, 11),
                    iconColor: colOptText(sstmt, 12),
                    iconBackgroundColor: colOptText(sstmt, 13),
                    thinkingLevel: colOptText(sstmt, 14),
                    summary: colOptText(sstmt, 15),
                    compactAnchorID: colOptText(sstmt, 16).flatMap { UUID(uuidString: $0) },
                    compactSummary: colOptText(sstmt, 17),
                    disabledMCPServerIDs: Self.mcpIDs(colOptText(sstmt, 18)),
                    messages: []
                ))
            }

            var mstmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, """
                SELECT id, session_id, role_raw, content, created_at, is_streaming, is_paused,
                       was_stopped, was_interrupted, task_elapsed_seconds, tool_call_name,
                       tool_call_result, tool_calls_data, attachments_data, reasoning, preview_text,
                       reasoning_segments_data, api_context_suffix, output_speed_tps
                FROM messages ORDER BY session_id, sort_order ASC
                """, -1, &mstmt, nil) == SQLITE_OK else {
                AppLogger.shared.error(
                    "SQLiteStore.loadSessionRows: messages prepare 失败 \(String(cString: sqlite3_errmsg(db)))（返回 \(sessions.count) 个无消息会话）",
                    category: "Session", subsystem: "SQLite"
                )
                return sessions
            }
            defer { sqlite3_finalize(mstmt) }
            var bySession: [UUID: [SessionPersistRows.MessageRow]] = [:]
            while sqlite3_step(mstmt) == SQLITE_ROW {
                guard let sid = UUID(uuidString: colText(mstmt, 1)) else { continue }
                let row = SessionPersistRows.MessageRow(
                    id: UUID(uuidString: colText(mstmt, 0)) ?? UUID(),
                    roleRaw: colText(mstmt, 2),
                    content: colText(mstmt, 3),
                    createdAt: Self.date(colDouble(mstmt, 4)),
                    isStreaming: Self.b(colInt64(mstmt, 5)),
                    isPaused: Self.b(colInt64(mstmt, 6)),
                    wasStopped: colOptInt64(mstmt, 7).map { Self.b($0) },
                    wasInterrupted: Self.b(colInt64(mstmt, 8)),
                    taskElapsedSeconds: colOptDouble(mstmt, 9),
                    toolCallName: colOptText(mstmt, 10),
                    toolCallResult: colOptText(mstmt, 11),
                    toolCallsData: colOptBlob(mstmt, 12),
                    attachmentsData: colOptBlob(mstmt, 13),
                    reasoning: colOptText(mstmt, 14),
                    previewText: colOptText(mstmt, 15),
                    reasoningSegmentsData: colOptBlob(mstmt, 16),
                    apiContextSuffix: colOptText(mstmt, 17),
                    outputSpeedTPS: colOptDouble(mstmt, 18)
                )
                bySession[sid, default: []].append(row)
            }
            for i in sessions.indices {
                sessions[i].messages = bySession[sessions[i].id] ?? []
            }
            return sessions
        }
    }

    /// 删除一个会话的全部行(sessions + messages + session_blobs,外键 CASCADE)。
    func deleteSessionRows(id: UUID) {
        queue.sync {
            openIfNeeded()
            guard let db else { return }
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, "DELETE FROM sessions WHERE id = ?", -1, &stmt, nil) == SQLITE_OK else { return }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_text(stmt, 1, utf8(id.uuidString), -1, transient)
            stepChecked(stmt, "deleteSessionRows")
            // [2026-11-21 阶段 1] 同步清 v2 镜像（FK CASCADE 会删 conversation_messages）
            _ = exec("DELETE FROM conversations WHERE id = '\(id.uuidString)'")
            // [阶段 4] 级联清该主会话下的子代理会话与其消息
            let subIDs = subagentIDs(parentID: id, db: db)
            for subID in subIDs {
                _ = exec("DELETE FROM conversations WHERE id = '\(subID)'")
            }
            _ = exec("DELETE FROM conversations WHERE parent_id = '\(id.uuidString)'")
        }
    }

    /// 是否已有会话行(迁移器幂等判断用)。
    func sessionCount() -> Int {
        queue.sync {
            openIfNeeded()
            guard let db else { return 0 }
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, "SELECT COUNT(*) FROM sessions", -1, &stmt, nil) == SQLITE_OK else { return 0 }
            defer { sqlite3_finalize(stmt) }
            guard sqlite3_step(stmt) == SQLITE_ROW else { return 0 }
            return Int(colInt64(stmt, 0))
        }
    }

    // MARK: - 维护（审计 D10）

    /// WAL checkpoint：退后台时调用，把 -wal 内容并回主库并截断，避免 WAL 无限增长、
    /// 也让「复制单个 db 文件」的备份方式重新成立。
    func checkpoint() {
        queue.sync {
            openIfNeeded()
            guard db != nil else { return }
            _ = exec("PRAGMA wal_checkpoint(TRUNCATE)")
        }
    }

    /// 空闲页占比超过阈值时回收（VACUUM 会重建整库，因此只在碎片明显时做一次）。
    /// 启动后由后台低优先级调用，不在主线程、不在打开路径上。
    func vacuumIfFragmented(threshold: Double = 0.3) {
        queue.sync {
            openIfNeeded()
            guard let db else { return }
            func pragmaInt(_ sql: String) -> Int {
                var stmt: OpaquePointer?
                guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return 0 }
                defer { sqlite3_finalize(stmt) }
                guard sqlite3_step(stmt) == SQLITE_ROW else { return 0 }
                return Int(colInt64(stmt, 0))
            }
            let pages = pragmaInt("PRAGMA page_count")
            let free = pragmaInt("PRAGMA freelist_count")
            guard pages > 0, Double(free) / Double(pages) > threshold else { return }
            AppLogger.shared.info(
                "SQLite 空闲页 \(free)/\(pages)（\(Int(Double(free) / Double(pages) * 100))%）→ 执行 VACUUM",
                category: "Session", subsystem: "SQLite")
            _ = exec("VACUUM")
        }
    }

    // MARK: - 会话附属 blob

    func saveBlob(sessionID: UUID, kind: BlobKind, payload: Data?) {
        queue.sync {
            openIfNeeded()
            guard let db else { return }
            let sql = """
            INSERT INTO session_blobs (session_id, kind, payload) VALUES (?,?,?)
            ON CONFLICT(session_id, kind) DO UPDATE SET payload=excluded.payload
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_text(stmt, 1, utf8(sessionID.uuidString), -1, transient)
            sqlite3_bind_text(stmt, 2, utf8(kind.rawValue), -1, transient)
            if let payload {
                sqlite3_bind_blob(stmt, 3, (payload as NSData).bytes, Int32(payload.count), transient)
            } else {
                sqlite3_bind_null(stmt, 3)
            }
            stepChecked(stmt, "saveBlob(\(kind.rawValue))")
        }
    }

    /// 读取某类全部 blob:[sessionID: payload](nil payload 的行 = 已清空)。
    func loadBlobs(kind: BlobKind) -> [UUID: Data?] {
        queue.sync {
            openIfNeeded()
            guard let db else { return [:] }
            var result: [UUID: Data?] = [:]
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, "SELECT session_id, payload FROM session_blobs WHERE kind = ?",
                                     -1, &stmt, nil) == SQLITE_OK else { return [:] }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_text(stmt, 1, utf8(kind.rawValue), -1, transient)
            while sqlite3_step(stmt) == SQLITE_ROW {
                guard let sid = UUID(uuidString: colText(stmt, 0)) else { continue }
                result[sid] = colOptBlob(stmt, 1)
            }
            return result
        }
    }

    /// 读取某会话某类 blob(无行或 payload 为 NULL 返回 nil)。
    func loadBlob(sessionID: UUID, kind: BlobKind) -> Data? {
        queue.sync {
            openIfNeeded()
            guard let db else { return nil }
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, "SELECT payload FROM session_blobs WHERE session_id = ? AND kind = ?",
                                     -1, &stmt, nil) == SQLITE_OK else { return nil }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_text(stmt, 1, utf8(sessionID.uuidString), -1, transient)
            sqlite3_bind_text(stmt, 2, utf8(kind.rawValue), -1, transient)
            guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
            return colOptBlob(stmt, 0)
        }
    }

    /// 删除某会话某类 blob(nil payload 的等价操作)。
    func deleteBlob(sessionID: UUID, kind: BlobKind) {
        queue.sync {
            openIfNeeded()
            guard let db else { return }
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, "DELETE FROM session_blobs WHERE session_id = ? AND kind = ?",
                                     -1, &stmt, nil) == SQLITE_OK else { return }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_text(stmt, 1, utf8(sessionID.uuidString), -1, transient)
            sqlite3_bind_text(stmt, 2, utf8(kind.rawValue), -1, transient)
            stepChecked(stmt, "deleteBlob(\(kind.rawValue))")
        }
    }

    // MARK: - 绑定 / 读取辅助

    /// [2026-11-21] 执行已绑定语句并检查结果：失败时带 sqlite3_errmsg 记日志。
    /// 此前 saveBlob/deleteBlob/deleteSessionRows 丢弃返回值，磁盘满或外键失败时
    /// 调用方以为"保存成功"，排队消息/草稿/检查点静默丢失（审计 D3）。
    @discardableResult
    private func stepChecked(_ stmt: OpaquePointer?, _ action: String) -> Bool {
        guard let stmt else { return false }
        let rc = sqlite3_step(stmt)
        guard rc == SQLITE_DONE else {
            let msg = String(cString: sqlite3_errmsg(db))
            AppLogger.shared.error(
                "SQLiteStore.\(action) 失败 rc=\(rc): \(msg)",
                category: "Session", subsystem: "SQLite"
            )
            return false
        }
        return true
    }

    private var transient: sqlite3_destructor_type {
        unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    }

    private func utf8(_ s: String) -> UnsafePointer<CChar>? { (s as NSString).utf8String }

    private func bindOptText(_ stmt: OpaquePointer?, _ idx: Int32, _ v: String?) {
        if let v { sqlite3_bind_text(stmt, idx, utf8(v), -1, transient) } else { sqlite3_bind_null(stmt, idx) }
    }
    private func bindOptInt64(_ stmt: OpaquePointer?, _ idx: Int32, _ v: Int64?) {
        if let v { sqlite3_bind_int64(stmt, idx, v) } else { sqlite3_bind_null(stmt, idx) }
    }
    private func bindOptDouble(_ stmt: OpaquePointer?, _ idx: Int32, _ v: Double?) {
        if let v { sqlite3_bind_double(stmt, idx, v) } else { sqlite3_bind_null(stmt, idx) }
    }
    private func bindOptBlob(_ stmt: OpaquePointer?, _ idx: Int32, _ v: Data?) {
        if let v { sqlite3_bind_blob(stmt, idx, (v as NSData).bytes, Int32(v.count), transient) } else { sqlite3_bind_null(stmt, idx) }
    }

    private func colText(_ stmt: OpaquePointer?, _ idx: Int32) -> String {
        guard let c = sqlite3_column_text(stmt, idx) else { return "" }
        return String(cString: c)
    }
    private func colOptText(_ stmt: OpaquePointer?, _ idx: Int32) -> String? {
        guard sqlite3_column_type(stmt, idx) != SQLITE_NULL, let c = sqlite3_column_text(stmt, idx) else { return nil }
        return String(cString: c)
    }
    private func colDouble(_ stmt: OpaquePointer?, _ idx: Int32) -> Double { sqlite3_column_double(stmt, idx) }
    private func colOptDouble(_ stmt: OpaquePointer?, _ idx: Int32) -> Double? {
        sqlite3_column_type(stmt, idx) == SQLITE_NULL ? nil : sqlite3_column_double(stmt, idx)
    }
    private func colInt64(_ stmt: OpaquePointer?, _ idx: Int32) -> Int64 { sqlite3_column_int64(stmt, idx) }
    private func colOptInt64(_ stmt: OpaquePointer?, _ idx: Int32) -> Int64? {
        sqlite3_column_type(stmt, idx) == SQLITE_NULL ? nil : sqlite3_column_int64(stmt, idx)
    }
    private func colOptBlob(_ stmt: OpaquePointer?, _ idx: Int32) -> Data? {
        guard sqlite3_column_type(stmt, idx) != SQLITE_NULL,
              let bytes = sqlite3_column_blob(stmt, idx) else { return nil }
        let count = Int(sqlite3_column_bytes(stmt, idx))
        return Data(bytes: bytes, count: count)
    }
}

// MARK: - T3：新领域模型的 v2 读写（双写期的唯一写者）

/// 把 `Conversation`（新领域模型）写进 v2 表 / 从 v2 表读回。
///
/// 为什么放在同一文件：需要 `db` / `queue` / `exec` 等私有成员。
/// 与旧 `mirrorSessionLocked` 的关系：**互斥**（`RewritePhase.domainDualWrite`），
/// 因为两者对 `blocks_json` 的编码不同（旧 `DomainBlock` vs 新 `Block`）。
extension SQLiteStore {

    /// 整会话覆盖写：会话行 upsert + 消息行「先删后插」。
    ///
    /// 先删后插而不是逐条 upsert：v1 侧删消息（用户删单条）时，upsert 不会移除旧行，
    /// 会留下 v2 幽灵消息。整段替换让 v2 与传入快照**逐条对齐**，代价是每会话 N 次 INSERT
    /// （N≈3，可忽略）。
    @discardableResult
    func saveDomainConversation(_ conversation: Conversation) -> Bool {
        queue.sync {
            openIfNeeded()
            guard let db else { return false }
            guard exec("BEGIN TRANSACTION") else { return false }
            var ok = upsertDomainConversationRow(db, conversation)
            if ok { ok = replaceDomainMessageRows(db, conversation) }
            if ok {
                _ = exec("COMMIT")
            } else {
                _ = exec("ROLLBACK")
                AppLogger.shared.error("SQLiteStore.saveDomainConversation: 写入失败(已回滚) id=\(conversation.id)",
                                       category: "Session", subsystem: "SQLite")
            }
            return ok
        }
    }

    func removeDomainConversation(_ id: UUID) {
        queue.sync {
            openIfNeeded()
            guard let db else { return }
            let sid = id.uuidString
            _ = exec("BEGIN TRANSACTION")
            for sql in ["DELETE FROM conversation_messages WHERE session_id='\(sid)'",
                        "DELETE FROM conversations WHERE id='\(sid)'"] {
                var stmt: OpaquePointer?
                if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                    _ = sqlite3_step(stmt)
                    sqlite3_finalize(stmt)
                }
            }
            _ = exec("COMMIT")
        }
    }

    /// 删掉 v1 里已不存在的 v2 会话（启动对账用；防止历史回填留下的孤儿）。
    func pruneDomainConversations(keeping ids: Set<UUID>) -> Int {
        queue.sync {
            openIfNeeded()
            guard let db else { return 0 }
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, "SELECT id FROM conversations", -1, &stmt, nil) == SQLITE_OK else { return 0 }
            var stale: [String] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let c = sqlite3_column_text(stmt, 0) {
                    let text = String(cString: c)
                    if UUID(uuidString: text).map({ !ids.contains($0) }) ?? true { stale.append(text) }
                }
            }
            sqlite3_finalize(stmt)
            guard !stale.isEmpty else { return 0 }
            _ = exec("BEGIN TRANSACTION")
            for sid in stale {
                for sql in ["DELETE FROM conversation_messages WHERE session_id='\(sid)'",
                            "DELETE FROM conversations WHERE id='\(sid)'"] {
                    var del: OpaquePointer?
                    if sqlite3_prepare_v2(db, sql, -1, &del, nil) == SQLITE_OK {
                        _ = sqlite3_step(del)
                        sqlite3_finalize(del)
                    }
                }
            }
            _ = exec("COMMIT")
            return stale.count
        }
    }

    /// 读回全部会话（供往返校验与将来的切读）。
    func loadDomainConversations() -> [Conversation] {
        queue.sync {
            openIfNeeded()
            guard let db else { return [] }
            var result: [Conversation] = []
            var stmt: OpaquePointer?
            let sql = """
            SELECT id, kind, parent_id, title, title_is_placeholder, model_name, agent_name, source,
                   run_state, is_pinned, created_at, updated_at, metadata_json
            FROM conversations
            """
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
            while sqlite3_step(stmt) == SQLITE_ROW {
                guard let idText = colOptText(stmt, 0), let id = UUID(uuidString: idText) else { continue }
                let kind = Conversation.Kind(rawValue: colOptText(stmt, 1) ?? "main") ?? .main
                let parentID = colOptText(stmt, 2).flatMap { UUID(uuidString: $0) }
                var conversation = Conversation(id: id, kind: kind, rootID: id, parentID: parentID,
                                                depth: parentID == nil ? 0 : 1,
                                                runState: RunState(rawValue: colOptText(stmt, 8) ?? "idle") ?? .idle)
                conversation.title = colOptText(stmt, 3) ?? ""
                conversation.titleIsPlaceholder = colInt64(stmt, 4) != 0
                conversation.modelName = colOptText(stmt, 5) ?? ""
                conversation.agentName = colOptText(stmt, 6) ?? ""
                conversation.source = colOptText(stmt, 7) ?? "app"
                conversation.isPinned = colInt64(stmt, 9) != 0
                conversation.createdAt = Date(timeIntervalSince1970: colDouble(stmt, 10))
                conversation.updatedAt = Date(timeIntervalSince1970: colDouble(stmt, 11))
                Self.applyDomainMetadata(colOptText(stmt, 12), to: &conversation)
                conversation.messages = loadDomainMessages(db, sessionID: id)
                result.append(conversation)
            }
            sqlite3_finalize(stmt)
            return result
        }
    }

    // MARK: 行级实现

    private func upsertDomainConversationRow(_ db: OpaquePointer, _ c: Conversation) -> Bool {
        let sql = """
        INSERT INTO conversations (id, kind, parent_id, title, title_is_placeholder, model_name,
                                   agent_name, source, run_state, is_pinned, created_at, updated_at, metadata_json)
        VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?)
        ON CONFLICT(id) DO UPDATE SET kind=excluded.kind, parent_id=excluded.parent_id,
            title=excluded.title, title_is_placeholder=excluded.title_is_placeholder,
            model_name=excluded.model_name, agent_name=excluded.agent_name, source=excluded.source,
            run_state=excluded.run_state, is_pinned=excluded.is_pinned,
            created_at=excluded.created_at, updated_at=excluded.updated_at,
            metadata_json=excluded.metadata_json
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return false }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, utf8(c.id.uuidString), -1, transient)
        sqlite3_bind_text(stmt, 2, utf8(c.kind.rawValue), -1, transient)
        if let parent = c.parentID {
            sqlite3_bind_text(stmt, 3, utf8(parent.uuidString), -1, transient)
        } else {
            sqlite3_bind_null(stmt, 3)
        }
        sqlite3_bind_text(stmt, 4, utf8(c.title), -1, transient)
        sqlite3_bind_int64(stmt, 5, Self.i(c.titleIsPlaceholder))
        sqlite3_bind_text(stmt, 6, utf8(c.modelName), -1, transient)
        sqlite3_bind_text(stmt, 7, utf8(c.agentName), -1, transient)
        sqlite3_bind_text(stmt, 8, utf8(c.source), -1, transient)
        sqlite3_bind_text(stmt, 9, utf8(c.runState.rawValue), -1, transient)
        sqlite3_bind_int64(stmt, 10, Self.i(c.isPinned))
        sqlite3_bind_double(stmt, 11, c.createdAt.timeIntervalSince1970)
        sqlite3_bind_double(stmt, 12, c.updatedAt.timeIntervalSince1970)
        sqlite3_bind_text(stmt, 13, utf8(Self.domainMetadataJSON(c)), -1, transient)
        return sqlite3_step(stmt) == SQLITE_DONE
    }

    private func replaceDomainMessageRows(_ db: OpaquePointer, _ c: Conversation) -> Bool {
        let sid = c.id.uuidString
        var del: OpaquePointer?
        if sqlite3_prepare_v2(db, "DELETE FROM conversation_messages WHERE session_id=?", -1, &del, nil) == SQLITE_OK {
            sqlite3_bind_text(del, 1, utf8(sid), -1, transient)
            _ = sqlite3_step(del)
            sqlite3_finalize(del)
        }
        let sql = """
        INSERT INTO conversation_messages (id, session_id, role, created_at, seq, blocks_json,
                                           api_replay_suffix, outcome, metrics_json)
        VALUES (?,?,?,?,?,?,?,?,?)
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return false }
        defer { sqlite3_finalize(stmt) }
        for message in c.messages {
            sqlite3_reset(stmt)
            sqlite3_bind_text(stmt, 1, utf8(message.id.uuidString), -1, transient)
            sqlite3_bind_text(stmt, 2, utf8(sid), -1, transient)
            sqlite3_bind_text(stmt, 3, utf8(message.role.rawValue), -1, transient)
            sqlite3_bind_double(stmt, 4, message.createdAt.timeIntervalSince1970)
            sqlite3_bind_int64(stmt, 5, message.seq)
            sqlite3_bind_text(stmt, 6, utf8(Self.domainBlocksJSON(message.blocks)), -1, transient)
            if let suffix = message.apiContextSuffix, !suffix.isEmpty {
                sqlite3_bind_text(stmt, 7, utf8(suffix), -1, transient)
            } else {
                sqlite3_bind_null(stmt, 7)
            }
            if let outcome = message.outcome {
                sqlite3_bind_text(stmt, 8, utf8(outcome.rawValue), -1, transient)
            } else {
                sqlite3_bind_null(stmt, 8)
            }
            sqlite3_bind_text(stmt, 9, utf8(Self.domainMetricsJSON(message)), -1, transient)
            guard sqlite3_step(stmt) == SQLITE_DONE else { return false }
        }
        return true
    }

    private func loadDomainMessages(_ db: OpaquePointer, sessionID: UUID) -> [Message] {
        var result: [Message] = []
        var stmt: OpaquePointer?
        let sql = """
        SELECT id, role, created_at, seq, blocks_json, api_replay_suffix, outcome, metrics_json
        FROM conversation_messages WHERE session_id=? ORDER BY seq ASC
        """
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, utf8(sessionID.uuidString), -1, transient)
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let idText = colOptText(stmt, 0), let id = UUID(uuidString: idText) else { continue }
            let role = Message.Role(rawValue: colOptText(stmt, 1) ?? "user") ?? .user
            var message = Message(id: id,
                                  seq: colInt64(stmt, 3),
                                  role: role,
                                  blocks: Self.decodeDomainBlocks(colOptText(stmt, 4)),
                                  outcome: colOptText(stmt, 6).flatMap { Outcome(rawValue: $0) })
            message.createdAt = Date(timeIntervalSince1970: colDouble(stmt, 2))
            message.apiContextSuffix = colOptText(stmt, 5)
            Self.applyDomainMetrics(colOptText(stmt, 7), to: &message)
            result.append(message)
        }
        return result
    }

    // MARK: 列内 JSON 编解码

    static func domainMetadataJSON(_ c: Conversation) -> String {
        var dict: [String: Any] = ["reviewedMessageCount": c.reviewedMessageCount]
        if let v = c.icon { dict["icon"] = v }
        if let v = c.iconColor { dict["iconColor"] = v }
        if let v = c.thinkingLevel { dict["thinkingLevel"] = v }
        if let v = c.summary { dict["summary"] = v }
        if let v = c.compactAnchorID { dict["compactAnchorID"] = v.uuidString }
        if let v = c.compactSummary { dict["compactSummary"] = v }
        if let ids = c.disabledMCPServerIDs { dict["disabledMCPServerIDs"] = ids.map(\.uuidString) }
        guard let data = try? JSONSerialization.data(withJSONObject: dict) else { return "{}" }
        return String(data: data, encoding: .utf8) ?? "{}"
    }

    static func applyDomainMetadata(_ json: String?, to c: inout Conversation) {
        guard let json, let data = json.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        c.reviewedMessageCount = dict["reviewedMessageCount"] as? Int ?? 0
        c.icon = dict["icon"] as? String
        c.iconColor = dict["iconColor"] as? String
        c.thinkingLevel = dict["thinkingLevel"] as? String
        c.summary = dict["summary"] as? String
        c.compactAnchorID = (dict["compactAnchorID"] as? String).flatMap { UUID(uuidString: $0) }
        c.compactSummary = dict["compactSummary"] as? String
        c.disabledMCPServerIDs = (dict["disabledMCPServerIDs"] as? [String])?.compactMap { UUID(uuidString: $0) }
    }

    static func domainBlocksJSON(_ blocks: [Block]) -> String {
        let array: [[String: Any]] = blocks.map { b in
            var d: [String: Any] = ["id": b.id.uuidString, "seq": b.seq, "kind": b.kind.rawValue]
            if let t = b.text { d["text"] = t }
            if let p = b.payloadJSON { d["payload"] = p }
            return d
        }
        guard let data = try? JSONSerialization.data(withJSONObject: array) else { return "[]" }
        return String(data: data, encoding: .utf8) ?? "[]"
    }

    static func decodeDomainBlocks(_ json: String?) -> [Block] {
        guard let json, let data = json.data(using: .utf8),
              let array = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        return array.compactMap { d in
            guard let idText = d["id"] as? String, let id = UUID(uuidString: idText),
                  let kind = Block.Kind(rawValue: d["kind"] as? String ?? "text") else { return nil }
            return Block(id: id,
                         seq: d["seq"] as? Int64 ?? 0,
                         kind: kind,
                         text: d["text"] as? String,
                         payloadJSON: d["payload"] as? String)
        }
    }

    static func domainMetricsJSON(_ m: Message) -> String {
        var dict: [String: Any] = [:]
        if let v = m.previewText { dict["previewText"] = v }
        if let v = m.taskElapsedSeconds { dict["taskElapsedSeconds"] = v }
        if let v = m.outputSpeedTPS { dict["outputSpeedTPS"] = v }
        guard let data = try? JSONSerialization.data(withJSONObject: dict) else { return "{}" }
        return String(data: data, encoding: .utf8) ?? "{}"
    }

    static func applyDomainMetrics(_ json: String?, to m: inout Message) {
        guard let json, let data = json.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        m.previewText = dict["previewText"] as? String
        m.taskElapsedSeconds = dict["taskElapsedSeconds"] as? Double
        m.outputSpeedTPS = dict["outputSpeedTPS"] as? Double
    }
}
