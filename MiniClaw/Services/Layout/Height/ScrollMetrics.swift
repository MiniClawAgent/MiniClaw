import Foundation
import UIKit

#if DEBUG
/// scroll — per-frame contentOffset/contentSize sample (a=offset, b=csHeight)
/// measure — every SelfSizingCell self-size (a=est, b=fit)
/// inv — every invalidationContext height correction (a=old, b=new)
/// flush — each deferred height applied at settle (a=old, b=new)
/// settle — settle anchor shift (a=screenDelta)
/// prepare — full layout re-flow (a=itemCount, b=totalHeight)
/// [并发] 内部状态（环形缓冲 + head/count）全部由 `lock`（NSLock）保护，`isEnabled` 是纯 Bool
/// 热路径读（最坏情况漏记/多记一条，对诊断无影响）⇒ 用 `@unchecked Sendable` 标注。
/// 此前因为工程从未定义 `DEBUG`，这个类型从未参与编译，故 Swift 6 的并发检查也从未跑到它。
final class ScrollMetricsRecorder: @unchecked Sendable {
    static let shared = ScrollMetricsRecorder()

    private(set) var isEnabled = false

    func setEnabled(_ on: Bool) {
        lock.lock()
        isEnabled = on
        if !on { head = 0; count = 0 }
        lock.unlock()
    }

    struct Event {
        let t: Double // CACurrentMediaTime
        let kind: String
        let idx: Int
        let a: Double
        let b: Double
        let key: String // content key prefix ("b:", "w:", "f:", "h:") or ""
        let src: String // estimate source (pre/est/cache/def) or phase tag
        let pos: String // above/inside/below viewport, or scroll phase
        let offset: Double // contentOffset.y at event time
        let note: String
        let tag: String // stable content-hash cell identity — survives
    }

    private var buf: [Event?]
    private var head = 0 // next write slot
    private var count = 0
    private let capacity = 20000
    private let lock = NSLock()

    private init() {
        buf = Array(repeating: nil,count: capacity)
    }

    /// [2026-09-12] 一次性哨兵检查标志。
    ///
    /// 为什么放在 `record` 里：先前把它挂在「场景相位变化」与「进入会话（attach）」两处，
    /// 真机两次都**一条日志都没有** —— 相位回调对初始值不触发，而 `attach` 已不是活路径。
    /// 改挂在这里：**只要发生任何一次记录尝试，就必然检查一次**，且不依赖任何生命周期钩子。
    /// `isEnabled` 为 false 时 record 每帧都会走到这里，所以必须用标志位保证只做一次文件 stat。
    private var sentinelChecked = false

    /// [2026-09-13 P0 降噪] 把「一次性哨兵检查」抽成方法：既供本类 `record`，
    /// 也供**不走 record 的热路径探针**（`traceSet`/`tracePLAF`）复用同一个开关。
    /// 若各写一份，那些探针会永远等不到开关（`refreshFromSentinel` 原本只在 `record` 里跑）。
    /// 仍然只做**一次**文件 stat（`sentinelChecked` 标志），此后热路径只剩一次 Bool 读。
    func ensureEnabledChecked() {
        if !sentinelChecked {
            sentinelChecked = true
            refreshFromSentinel()
        }
    }

    func record(kind: String,idx: Int = -1,a: Double = 0,b: Double = 0,
                key: String = "", src: String = "", pos: String = "",
                offset: Double = 0, note: String = "", tag: String = "") {
        ensureEnabledChecked()
        guard isEnabled else { return }
        let e = Event(t: CACurrentMediaTime(),kind: kind,idx: idx,a: a,b: b,
                      key: key,src: src,pos: pos,offset: offset,note: note,tag: tag)
        lock.lock()
        buf[head] = e
        head = (head+1)%capacity
        if count<capacity { count += 1 }
        lock.unlock()
    }

    func snapshot(clear: Bool) -> [[String: Any]] {
        lock.lock()
        var events: [Event] = []
        events.reserveCapacity(count)
        let start = (head-count+capacity)%capacity
        for i in 0..<count {
            if let e = buf[(start+i)%capacity] { events.append(e) }
        }
        if clear {
            buf = Array(repeating: nil,count: capacity)
            head = 0
            count = 0
        }
        lock.unlock()
        return events.map { e in
            [
                "t": (e.t*1000).rounded()/1000,
                "kind": e.kind, "idx": e.idx,
                "a": (e.a*10).rounded()/10, "b": (e.b*10).rounded()/10,
                "key": e.key, "src": e.src, "pos": e.pos,
                "offset": (e.offset*10).rounded()/10, "note": e.note,
                "tag": e.tag,
            ]
        }
    }
    /// [2026-09-12 出口] 把环内事件整体落盘为 JSON —— 让「滑一次 → 取全量」取代
    /// 「加探针 → 装机 → 人肉 grep 日志」。落盘位置与 AppLogger 同目录
    /// （`<miniClawRoot>/logs/scroll-metrics.json`），文件名固定、每次覆盖。
    ///
    /// 只读：`snapshot(clear: false)` 不清环，故可反复落盘。
    @discardableResult
    func dumpToFile() -> URL? {
        let events = snapshot(clear: false)
        guard !events.isEmpty,
              let data = try? JSONSerialization.data(withJSONObject: events, options: [.prettyPrinted])
        else { return nil }
        let dir = FileSystemManager.shared.miniClawRoot.appendingPathComponent("logs", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("scroll-metrics.json")
        let wrote = (try? data.write(to: url, options: .atomic)) != nil
        // [2026-09-12] 落盘之外**同时把分析结论写进主日志**：真机 `devicectl copy from` 对这份
        // JSON 会报 `Failed to retrieve the file node`（同一目录的主日志却能正常拉取），
        // 若结论只留在文件里就等于拿不到。分析器是纯函数，这里直接跑，把 kind 直方图与发现项打进日志。
        var byKind: [String: Int] = [:]
        for e in events { byKind[(e["kind"] as? String) ?? "?", default: 0] += 1 }
        let hist = byKind.sorted { $0.value > $1.value }.map { "\($0.key)=\($0.value)" }.joined(separator: " ")
        AppLogger.shared.info("[ScrollMetrics] dump n=\(events.count) wrote=\(wrote ? 1 : 0) \(hist)",
                              category: "ChatList.CellMetrics")
        let findings = ScrollMetricsAnalyzer.analyze(events: events)
        AppLogger.shared.info("[ScrollMetrics] findings=\(findings.count) kinds=\(Set(findings.map(\.kind)).sorted().joined(separator: ","))",
                              category: "ChatList.CellMetrics")
        for f in findings.prefix(24) {
            AppLogger.shared.info("[ScrollMetrics] \(f.kind): \(f.detail)", category: "ChatList.CellMetrics")
        }
        return wrote ? url : nil
    }

    /// [2026-09-12 开关] 容器内存在 `logs/.scroll-metrics-on` 时启用录制，文件消失即停。
    ///
    /// 用**哨兵文件**而不是 UI 或启动参数：真机上 `devicectl copy to` 即可开关，
    /// 不需要为它加任何界面；哨兵不存在时录制保持关闭，热路径只剩 `guard isEnabled`
    /// 一次 Bool 读（与改动前一致，故不影响性能与现有行为）。
    /// 哨兵最长有效期（秒）。见 `refreshFromSentinel` 的「可关闭化」说明。
    /// [降噪 2026-09-17] **72h → 2h**：真机实测这个开关被遗留了 25 小时（`age=25h` < 72h ⇒
    /// 一直"合法地"开着），期间 `[PLAF]`/`[PLAF-SET]` 按 cell×pass 打点，单轮 1864 行（占日志 30%）。
    /// 72h 的调试开关**等于没有过期机制**。诊断窗按"一次会话"计，2h 足够；要更久就重新放一次哨兵
    /// （`copy to` 会刷新 mtime，语义即"再续 2 小时"）。
    static let sentinelTTL: TimeInterval = 2 * 3600

    /// [2026-09-14 可关闭化] 实测发现 **`devicectl` 没有删除文件的能力**（只有 `copy to` / `copy from`）
    /// —— 于是"存在即开启"的判据意味着**一旦放上去就关不掉**，只能靠重装 App。
    /// 而它 gate 的 `[PLAF]`/`[PLAF-SET]`/`[JITTER]` 是高度热路径探针（实测占单日日志 1.1k 行），
    /// 忘掉一次就把日志长期放大 —— 与"减少日志"直接冲突。故补两条关闭途径：
    ///   ① **内容写 `off`**：`devicectl copy to` 覆盖同一路径即可关（不需要删除）；
    ///   ② **自动过期**（`sentinelTTL`，默认 72h）：重新 `copy to` 一次即刷新有效期。
    /// 日志里新增 `why=` 字段说明本次为何开/关，避免"到底哪条判据生效"再次要靠猜。
    func refreshFromSentinel() {
        let sentinel = FileSystemManager.shared.miniClawRoot
            .appendingPathComponent("logs", isDirectory: true)
            .appendingPathComponent(".scroll-metrics-on")
        let fm = FileManager.default
        var on = fm.fileExists(atPath: sentinel.path)
        var why = on ? "present" : "absent"
        if on {
            let mtime = (try? fm.attributesOfItem(atPath: sentinel.path))?[.modificationDate] as? Date
            let age = Date().timeIntervalSince(mtime ?? .distantPast)
            let cmd = ((try? String(contentsOf: sentinel,encoding: .utf8)) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if cmd == "off" {
                on = false
                why = "content=off"
            } else if age > Self.sentinelTTL {
                on = false
                why = "EXPIRED age=\(Int(age/3600))h>\(Int(Self.sentinelTTL/3600))h"
            } else {
                why = "age=\(Int(age/3600))h\(cmd.isEmpty ? "" : " content=\(cmd)")"
            }
        }
        // [2026-09-12] 每次调用都留证据（相位变化很少，一次会话几行）。原先只在状态变化时打，
        // 于是「文件没找到」与「函数没被调用」两种情况都表现为**没有任何日志**，无法区分 ——
        // 这正是上次导出拿不到数据却查不出原因的地方。这里把 on / isEnabled / 判定理由 /
        // 解析出的路径全部打出，一眼可对照文件到底该放哪。
        // [降噪修正 2026-09-17] 原先本行在 `setEnabled` **之前**打印 ⇒ 真机出现
        // `哨兵 on=1 isEnabled=0` 这种自相矛盾的行（读的是**赋值前**的旧值）。
        // 改为先应用再打印，且**只在状态真的变化时**才打（本行不需要每次调用都留证据：
        // `ensureEnabledChecked` 保证每进程只跑一次，而"没跑"与"没找到"已由本行的存在本身区分）。
        if on != isEnabled {
            setEnabled(on)
            AppLogger.shared.info(
                "[ScrollMetrics] 哨兵 on=\(on ? 1 : 0) → isEnabled=\(isEnabled ? 1 : 0) why=\(why) root=\(FileSystemManager.shared.miniClawRoot.path)",
                category: "ChatList.CellMetrics")
        }
    }
}

#endif
