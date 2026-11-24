//
//  RenderTextProjectionTests.swift
//  MiniClawTests
//
//  [B2 · 2026-11-24] "内容投影只有一份"的取证。
//
//  背景（改名前的事実）：绘制路径读清洗后的串，而预构建（`cacheRenderedContent`
//  的 `cachedMarkdown` / 统一缓存 key）读**原始 content** ⇒ 带协议标记的块
//  "先按脏串预构建、再按净串绘制"，同一个块存在两份渲染输入。
//
//  这里把三件事钉成断言：
//   ① `renderText` 确实剔掉了协议标记；
//   ② 清洗是幂等的（再洗一次不变，避免"洗两遍掉字"）；
//   ③ 预构建的缓存 key 用的是 `renderText`，不是原始串。
//

import XCTest
import UIKit
@testable import MiniClaw

final class RenderTextProjectionTests: XCTestCase {

    /// 协议标记混在正文里（NeoHorse 真机泄漏形态的最小复现）
    private let tagged = "前缀\n</tool_call>\n后缀"

    @MainActor
    func testRenderTextStripsProtocolMarkup() {
        let block = AssistantBlock(kind: .text, content: tagged)
        XCTAssertFalse(block.renderText.contains("tool_call"), "协议标记必须被剔除：\(block.renderText)")
        XCTAssertTrue(block.renderText.contains("前缀"))
        XCTAssertTrue(block.renderText.contains("后缀"))
        XCTAssertEqual(block.content, tagged, "原始 content 必须保持不动（历史/复制仍可追溯）")
        XCTAssertNotEqual(block.renderText, block.content, "本用例的前提是清洗确实改变了串")
    }

    @MainActor
    func testSanitizeIsIdempotent() {
        let once = ProtocolMarkupSanitizer.sanitize(tagged)
        let twice = ProtocolMarkupSanitizer.sanitize(once)
        XCTAssertEqual(once, twice, "二次清洗不得再掉字")
    }

    /// 预构建必须按 `renderText` 建 key / 存产物；原始串不该再有缓存条目。
    /// 用唯一后缀避免与其它用例/真实会话的条目串味。
    @MainActor
    func testPrebuildKeysOnRenderText() {
        let raw = "<|endoftext|>\(UUID().uuidString)"
        let block = AssistantBlock(kind: .text, content: raw)
        XCTAssertNotEqual(block.renderText, raw, "前提：该内容会被清洗改写")

        block.cacheRenderedContent()

        let fontSize = FontSettings.shared.scaledMessage(16.5)
        let textKey = MarkdownRenderCache.key(for: block.renderText, fontSize: fontSize)
        let rawKey = MarkdownRenderCache.key(for: raw, fontSize: fontSize)
        XCTAssertNotEqual(textKey, rawKey, "前提：两个串的 key 不同")

        XCTAssertNotNil(MarkdownRenderCache.shared.cachedAttributed(for: textKey),
                        "预构建应按 renderText 写入统一缓存")
        XCTAssertNil(MarkdownRenderCache.shared.cachedAttributed(for: rawKey),
                     "原始串（含协议标记）不该再产生渲染产物")
    }
}