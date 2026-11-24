//
//  MessageErrorKindTests.swift
//  MiniClawTests
//
//  [R8 · 2026-11-25] 失败分类的四档判据：网络 / 鉴权 / 超时 / 取消（取消不是错误）。
//

import XCTest
@testable import MiniClaw

final class MessageErrorKindTests: XCTestCase {

    func testURLErrorClassification() {
        let timeout = NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut)
        XCTAssertEqual(MessageErrorKind.classify(timeout), .timeout)

        let offline = NSError(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet)
        XCTAssertEqual(MessageErrorKind.classify(offline), .network)

        let cancelled = NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled)
        XCTAssertEqual(MessageErrorKind.classify(cancelled), .cancelledByUser)
    }

    func testTextHeuristicsForHTTPErrors() {
        let auth = NSError(domain: "HTTP", code: 401,
                           userInfo: [NSLocalizedDescriptionKey: "服务商返回 HTTP 401 Unauthorized"])
        XCTAssertEqual(MessageErrorKind.classify(auth), .auth)

        let timeout = NSError(domain: "HTTP", code: 504,
                              userInfo: [NSLocalizedDescriptionKey: "请求超时 (timed out)"])
        XCTAssertEqual(MessageErrorKind.classify(timeout), .timeout)

        let network = NSError(domain: "HTTP", code: 502,
                              userInfo: [NSLocalizedDescriptionKey: "服务商返回 HTTP 502"])
        XCTAssertEqual(MessageErrorKind.classify(network), .network)
    }

    /// 取消必须与错误分开：它走 stopped 语义，不能出现在错误卡上。
    func testCancellationIsNotAnError() {
        let cancelled = NSError(domain: "FaultInjection", code: -1,
                                userInfo: [NSLocalizedDescriptionKey: "cancelled by user"])
        XCTAssertEqual(MessageErrorKind.classify(cancelled), .cancelledByUser)
    }

    /// 四类各有独立文案与图标（不允许落回同一个"请求失败"）。
    func testDistinctMessagesAndSymbols() {
        let err = NSError(domain: "x", code: 1)
        let texts = Set(MessageErrorKind.allCases.map { $0.message(underlying: err) })
        XCTAssertEqual(texts.count, MessageErrorKind.allCases.count, "四类文案必须互不相同")
        let symbols = Set(MessageErrorKind.allCases.map(\.symbolName))
        XCTAssertEqual(symbols.count, MessageErrorKind.allCases.count, "四类图标必须互不相同")
    }
}
