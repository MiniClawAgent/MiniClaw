import Foundation

/// [MCL] 远程连接状态（M2 心跳/重连的最小状态语义；由 MCLConnectionController 驱动）。
enum MCLConnectionState: Equatable, Sendable {
    case disconnected
    case connecting
    case connected
    case reconnecting(attempt: Int)
    case offline
}

/// [MCL] 断线重连退避：指数增长 + 上限 + ±jitter；测试用 deterministic randomUnit。
struct MCLBackoffPolicy: Equatable, Sendable {
    let initialDelay: TimeInterval
    let multiplier: Double
    let maximumDelay: TimeInterval
    let jitterFraction: Double

    init(initialDelay: TimeInterval = 0.5,
         multiplier: Double = 2,
         maximumDelay: TimeInterval = 30,
         jitterFraction: Double = 0.2) {
        self.initialDelay = max(0, initialDelay)
        self.multiplier = max(1, multiplier)
        self.maximumDelay = max(maximumDelay, initialDelay)
        self.jitterFraction = min(max(0, jitterFraction), 1)
    }

    /// attempt 从 1 开始；randomUnit ∈ [0,1] 传入 0.5 得到无偏移基准值。
    func delay(forAttempt attempt: Int, randomUnit: Double = 0.5) -> TimeInterval {
        guard attempt > 0 else { return 0 }
        let exponent = min(attempt - 1, 40)
        let base = min(maximumDelay, initialDelay * pow(multiplier, Double(exponent)))
        let clampedRandom = min(max(randomUnit, 0), 1)
        let offset = base * jitterFraction * (clampedRandom * 2 - 1)
        return max(0, base + offset)
    }
}

/// [MCL] 心跳策略：定期 ping，连续丢失达到阈值判离线；由 MCLConnectionController 定时驱动。
struct MCLHeartbeatPolicy: Equatable, Sendable {
    let interval: TimeInterval
    let missedPongLimit: Int

    init(interval: TimeInterval = 15, missedPongLimit: Int = 2) {
        self.interval = max(1, interval)
        self.missedPongLimit = max(1, missedPongLimit)
    }

    func isOffline(afterMissedPongs missed: Int) -> Bool {
        missed >= missedPongLimit
    }
}
