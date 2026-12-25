import XCTest
@testable import MiniClaw

/// S202：OpenRouter 公开目录只按完整模型 ID 匹配 `/models` 汇总层，
/// 不把 `:batch` / `:tee` 等同模型的 variant 合并求最大值。
final class OpenRouterCatalogTests: XCTestCase {
    private let sample = Data("""
    {"data":[
      {"id":"deepseek/deepseek-v4.1-flash-1214",
       "context_length":1048576,
       "top_provider":{"context_length":1048576,"max_completion_tokens":262144},
       "architecture":{"input_modalities":["text","image"],"output_modalities":["text"]},
       "supported_parameters":["tools","reasoning"]},
      {"id":"deepseek/deepseek-v4.1-flash-1214:batch",
       "context_length":1048576,
       "top_provider":{"context_length":1048576,"max_completion_tokens":943718},
       "architecture":{"input_modalities":["text","image"],"output_modalities":["text"]},
       "supported_parameters":["tools","reasoning"]},
      {"id":"z-ai/glm-5.3-flashx",
       "context_length":1048576,
       "top_provider":{"context_length":1048576,"max_completion_tokens":131072},
       "architecture":{"input_modalities":["text","image"],"output_modalities":["text"]},
       "supported_parameters":["tools","reasoning"]}
    ]}
    """.utf8)

    func testExactModelIDUsesSummaryNotVariantMaximum() {
        let entries = OpenRouterCatalog.parse(sample)
        let ds = entries["deepseek-v4.1-flash-1214"]
        XCTAssertEqual(ds?.maxCompletionTokens, 262144)
        XCTAssertEqual(ds?.contextLength, 1048576)
        let glm = entries["glm-5.3-flashx"]
        XCTAssertEqual(glm?.maxCompletionTokens, 131072)
        XCTAssertEqual(glm?.contextLength, 1048576)
    }

    func testVariantSuffixStaysSeparateAndIsNotFoldedIntoBaseID() {
        let entries = OpenRouterCatalog.parse(sample)
        XCTAssertEqual(entries["deepseek-v4.1-flash-1214"]?.maxCompletionTokens, 262144)
        XCTAssertEqual(entries["deepseek-v4.1-flash-1214:batch"]?.maxCompletionTokens, 943718)
        XCTAssertEqual(OpenRouterCatalog.modelKey("deepseek/deepseek-v4.1-flash-1214:batch"),
                       "deepseek-v4.1-flash-1214:batch")
        XCTAssertEqual(OpenRouterCatalog.modelKey("z-ai/glm-5.3-flashx"), "glm-5.3-flashx")
    }

    func testEnrichmentUsesSummaryOnlyWhenMaxOutputIsMissing() {
        let entries = OpenRouterCatalog.parse(sample)
        let ds = entries["deepseek-v4.1-flash-1214"]!

        var missing = ModelConfig()
        missing.modelId = "deepseek-v4.1-flash-1214"
        let filled = OpenRouterCatalog.apply(entry: ds, to: missing)
        XCTAssertEqual(filled.maxOutputTokens, 262144)

        var configured = ModelConfig()
        configured.modelId = "deepseek-v4.1-flash-1214"
        configured.maxOutputTokens = 393216
        let untouched = OpenRouterCatalog.apply(entry: ds, to: configured)
        XCTAssertEqual(untouched.maxOutputTokens, 393216)
    }
}
