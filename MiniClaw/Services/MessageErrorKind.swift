//
//  MessageErrorKind.swift
//  MiniClaw
//
//  [R8 · 2026-11-25] 失败分类：把"出错了"从一个字符串拆成**可判定、可渲染**的几档。
//
//  为什么需要：错误态此前只是一行拼进正文的中文文案（`⚠️ 请求失败：<原因>`），
//  UI 无法据此换图标/换颜色，也无法把"用户主动停止"从错误里排除。
//
//  口径（四类，不多不少）：
//   · `auth`           鉴权失败（401/403/密钥无效）—— 要引导去设置页；
//   · `timeout`        超时（URLError.timedOut / 文案含"超时"）—— 可重试；
//   · `network`        网络/连接/服务端 5xx —— 可重试；
//   · `cancelledByUser` 取消（含 NSURLErrorCancelled）—— **不是错误**，走 stopped 语义。
//  未识别 ⇒ `unknown`（仍然算错误，但不猜原因）。
//

import Foundation

enum MessageErrorKind: String, Sendable, CaseIterable {
    case auth
    case timeout
    case network
    case cancelledByUser
    case unknown

    /// 从任意 Error 分类。判据优先级：取消 > 超时 > 鉴权 > 网络 > 未知。
    static func classify(_ error: Error) -> MessageErrorKind {
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain {
            switch ns.code {
            case NSURLErrorCancelled: return .cancelledByUser
            case NSURLErrorTimedOut: return .timeout
            default: return .network
            }
        }
        let text = (ns.localizedDescription + " " + String(describing: error)).lowercased()
        if text.contains("cancelled") || text.contains("cancell") { return .cancelledByUser }
        if text.contains("timed out") || text.contains("timeout") || text.contains("超时") { return .timeout }
        if text.contains("401") || text.contains("403") || text.contains("unauthorized")
            || text.contains("invalid api key") || text.contains("鉴权") || text.contains("密钥") {
            return .auth
        }
        if text.contains("网络") || text.contains("connection") || text.contains("offline")
            || text.contains("http 5") || text.contains("502") || text.contains("503") {
            return .network
        }
        return .unknown
    }

    /// 展示文案（沿用现有中文措辞，不新造词）。
    func message(underlying error: Error) -> String {
        switch self {
        case .auth: return "鉴权失败，请检查模型密钥或权限设置"
        case .timeout: return "请求超时，可稍后重试"
        case .network: return "网络异常，请检查连接后重试"
        case .cancelledByUser: return "已取消"
        case .unknown: return "本轮执行失败：\(error.localizedDescription)"
        }
    }

    /// footer 图标（沿用既有 SF Symbols 风格）。
    var symbolName: String {
        switch self {
        case .auth: return "key.slash"
        case .timeout: return "clock.badge.exclamationmark"
        case .network: return "wifi.exclamationmark"
        case .cancelledByUser: return "stop.circle"
        case .unknown: return "exclamationmark.triangle.fill"
        }
    }
}
