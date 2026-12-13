//
//  URLPathEncoding.swift
//  MiniClaw
//
//  [F55] 从 MarkdownView.swift 原样搬出的纯字符串函数（供 CLI 复用，逻辑未改）。
//

import Foundation

/// Intended for one-shot rendering of completed messages (e.g. caching in MessageListModel).
func percentEncodePathSegmentIdempotent(_ seg: String) -> String {
    let decoded = seg.removingPercentEncoding ?? seg
    return decoded.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? seg
}