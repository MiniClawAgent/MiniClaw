import XCTest
@testable import MiniClaw

private struct DummyMetadataTool: AgentTool {
    let name = "dummy_metadata_tool"
    let schema = ToolSchema(type: "function", function: ToolSchema.FunctionDef(
        name: "dummy_metadata_tool", description: "原描述", parameters: JSONSchema(type: "object")
    ))
    func execute(_ parameters: [String: Any]) async throws -> ToolResult {
        ToolResult(success: true, text: "ok")
    }
}

/// [S200] 工具 JSON 的 purpose/rules 元数据：全量覆盖、规则进入模型 schema、
/// 原生音频同轮可以通过 ToolRouter.unregister 隐藏 apple_speech。
final class ToolMetadataTests: XCTestCase {
    func testAllBundledToolsHavePurposeAndRules() throws {
        let mpks = Bundle.main.urls(forResourcesWithExtension: "mpk", subdirectory: nil) ?? []
        XCTAssertFalse(mpks.isEmpty, "BundledPlugins mpk 应随 app bundle 打包")
        var definitions: [ToolDefinition] = []
        for mpk in mpks {
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("s200-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: tmp) }
            try ZipArchive.extract(at: mpk, into: tmp)
            guard let enumerator = FileManager.default.enumerator(at: tmp, includingPropertiesForKeys: nil) else { continue }
            for case let url as URL in enumerator {
                guard url.pathComponents.contains("tools"), url.pathExtension.lowercased() == "json",
                      let data = try? Data(contentsOf: url),
                      let def = try? JSONDecoder().decode(ToolDefinition.self, from: data) else { continue }
                definitions.append(def)
            }
        }
        XCTAssertEqual(definitions.count, 40)
        for def in definitions {
            XCTAssertFalse(def.purpose.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                           "tool \(def.name) 缺 purpose")
            XCTAssertFalse(def.rules.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                           "tool \(def.name) 缺 rules")
        }
        let speech = definitions.first(where: { $0.name == "apple-speech" })
        XCTAssertNotNil(speech)
        XCTAssertTrue(speech?.rules.contains("input_audio") ?? false)
        XCTAssertTrue(speech?.rules.contains("list_dir") ?? false)
        XCTAssertTrue(speech?.rules.contains("apple_speech") ?? false)
    }

    func testPluginCreatorSkillMandatesPurposeAndRules() throws {
        let mpks = Bundle.main.urls(forResourcesWithExtension: "mpk", subdirectory: nil) ?? []
        guard let mpk = mpks.first(where: { $0.lastPathComponent.contains("plugin-creator") }) else {
            return XCTFail("缺少内置 plugin-creator mpk")
        }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("s201-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        try ZipArchive.extract(at: mpk, into: tmp)
        let skillURL = try XCTUnwrap(
            FileManager.default.enumerator(at: tmp, includingPropertiesForKeys: nil)?
                .compactMap { $0 as? URL }
                .first(where: { $0.lastPathComponent == "SKILL.md" })
        )
        let text = try String(contentsOf: skillURL, encoding: .utf8)
        XCTAssertTrue(text.contains("purpose"))
        XCTAssertTrue(text.contains("rules"))
        XCTAssertTrue(text.contains("缺任一项视为不合格"))
        XCTAssertTrue(text.contains("plugin.json"))
    }

    func testRulesAreAppendedToModelVisibleSchemaAndRouterCanHideTool() {
        let wrapped = ToolWithPluginRules(base: DummyMetadataTool(), rules: "仅当用户明确要求时调用。")
        let router = ToolRouter()
        router.register(wrapped)
        let schema = router.allSchemas().first(where: { $0.function.name == "dummy_metadata_tool" })
        XCTAssertTrue(schema?.function.description.contains("原描述") ?? false)
        XCTAssertTrue(schema?.function.description.contains("使用规则") ?? false)
        XCTAssertTrue(schema?.function.description.contains("仅当用户明确要求时调用。") ?? false)
        XCTAssertTrue(router.contains("dummy_metadata_tool"))
        XCTAssertTrue(router.unregister("dummy_metadata_tool"))
        XCTAssertFalse(router.contains("dummy_metadata_tool"))
        XCTAssertFalse(router.unregister("dummy_metadata_tool"))
    }

    func testNativeAudioAttachmentDetection() {
        let endpoint = ModelRouteEndpoint(
            providerId: UUID(), modelConfigId: UUID(), url: "", apiKey: "",
            format: .chatCompletions, usesAzureAPIKey: false, modelId: "m", modelName: "m",
            groupName: nil, fallbackStrategy: "fallback", contextLimitTokens: 0,
            thinkingLevel: "off", supportsDeepThinking: false, maxOutputTokens: nil,
            supportsImageInput: false, supportsAudioInput: true, supportsVideoInput: false,
            organizationId: "", projectId: "", providerType: .custom, customHeaders: [:]
        )
        XCTAssertTrue(AttachmentRules.containsNativeAudio(["attachments/w.wav"], endpoint: endpoint))
        XCTAssertFalse(AttachmentRules.containsNativeAudio(["attachments/p.png"], endpoint: endpoint))
        XCTAssertFalse(AttachmentRules.containsNativeAudio(["attachments/w.wav"], endpoint: ModelRouteEndpoint(
            providerId: endpoint.providerId, modelConfigId: endpoint.modelConfigId, url: "", apiKey: "",
            format: .chatCompletions, usesAzureAPIKey: false, modelId: "m", modelName: "m",
            groupName: nil, fallbackStrategy: "fallback", contextLimitTokens: 0,
            thinkingLevel: "off", supportsDeepThinking: false, maxOutputTokens: nil,
            supportsImageInput: false, supportsAudioInput: false, supportsVideoInput: false,
            organizationId: "", projectId: "", providerType: .custom, customHeaders: [:]
        )))
    }
}
