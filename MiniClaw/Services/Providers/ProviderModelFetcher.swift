import Foundation

/// [S158] 供应商模型列表的共享拉取流程。
/// ProviderDetailView 的模型刷新与 GroupsSettingsView「模型选项」的全局刷新都走这里：
/// /models 请求（含 Anthropic 双鉴权重试）→ 响应解析 → BuiltinModelInfo 校准 →
/// OpenRouterCatalog 补全空缺字段 → 调用方用 ProviderModelMerge.merge 与已有模型并集匹配。
/// 失败文案沿用旧的 localized keys，不另造第二套错误口径。
enum ProviderModelFetcher {
    struct Failure: Error {
        let message: String
    }

    static func fetchModels(for provider: LLMProvider) async throws -> [ModelConfig] {
        // 鉴权策略序列：
        // - Anthropic 兼容：先试 Bearer（很多网关实际是 OpenAI 后端 + /v1/models），
        //   失败后再试 Anthropic 原生 x-api-key + anthropic-version。
        // - 其他类型：仅默认策略（Bearer / Gemini key query）。
        let strategies: [Bool] = (provider.providerType == .anthropic) ? [true, false] : [false]
        var data = Data()
        var response: URLResponse?
        var lastNetworkError: String?

        for forceBearer in strategies {
            guard let req = makeModelsRequest(for: provider, forceBearer: forceBearer) else { continue }
            do {
                (data, response) = try await URLSession.shared.data(for: req)
            } catch {
                lastNetworkError = String(format: String(localized: "failed_to_fetch_models_network_or_request_error"), error.localizedDescription)
                continue
            }
            // 2xx 即视为成功，停止尝试后续策略
            if let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) { break }
        }

        guard let httpResponse = response as? HTTPURLResponse else {
            throw Failure(message: lastNetworkError ?? String(localized: "model_fetch_failed_no_valid_http_response_received"))
        }
        guard (200...299).contains(httpResponse.statusCode) else {
            var serverMsg = ""
            if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                if let err = json["error"] as? [String: Any], let m = err["message"] as? String { serverMsg = m }
                else if let m = json["error"] as? String { serverMsg = m }
                else if let m = json["message"] as? String { serverMsg = m }
            }
            let msg = String(format: String(localized: "failed_to_fetch_models_http_1_2"), String(httpResponse.statusCode), serverMsg.isEmpty ? "" : "： \(serverMsg)")
            throw Failure(message: msg)
        }
        guard let models = parseModels(from: data, providerType: provider.providerType), !models.isEmpty else {
            throw Failure(message: String(localized: "failed_to_fetch_models_empty_response_please_confirm_the_provider_supports_the_v1_models_list_endpoint"))
        }
        // 供应商接口通常只给 id，缺上下文/最大输出/模态。用 OpenRouter 公开目录补空缺
        // （匿名可拉、24h 缓存；失败静默降级，不影响刷新主流程）。只填空字段，不覆盖供应商值。
        return await OpenRouterCatalog.shared.enrich(models, providerType: provider.providerType)
    }

    private static func makeModelsRequest(for provider: LLMProvider, forceBearer: Bool = false) -> URLRequest? {
        let customBase = provider.customBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = customBase.isEmpty ? provider.providerType.defaultBaseURL : customBase
        guard !base.isEmpty, provider.keyAdded else { return nil }

        let endpoint: String
        switch provider.providerType {
        case .google:
            endpoint = appendingPath("v1beta/models", to: base)
        case .openai, .anthropic, .openRouter, .custom, .grok, .deepSeek, .qwen, .xiaomi, .zhipu:
            endpoint = appendingPath("v1/models", to: base)
        }

        guard var components = URLComponents(string: endpoint) else { return nil }
        if provider.providerType == .google {
            var queryItems = components.queryItems ?? []
            queryItems.removeAll { $0.name == "key" }
            queryItems.append(URLQueryItem(name: "key", value: provider.apiKey))
            components.queryItems = queryItems
        }
        guard let url = components.url else { return nil }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        switch provider.providerType {
        case .anthropic:
            if forceBearer {
                request.setValue("Bearer \(provider.apiKey)", forHTTPHeaderField: "Authorization")
            } else {
                request.setValue(provider.apiKey, forHTTPHeaderField: "x-api-key")
                request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            }
        case .google:
            break
        case .openai, .openRouter, .custom, .grok, .deepSeek, .qwen, .xiaomi, .zhipu:
            request.setValue("Bearer \(provider.apiKey)", forHTTPHeaderField: "Authorization")
        }
        return request
    }

    private static func appendingPath(_ path: String, to base: String) -> String {
        var normalizedBase = base.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if normalizedBase.hasSuffix("/v1") {
            normalizedBase.removeLast(3)
            normalizedBase = normalizedBase.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        } else if normalizedBase.hasSuffix("/v1beta") {
            normalizedBase.removeLast(7)
            normalizedBase = normalizedBase.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        }
        return normalizedBase + "/" + path
    }

    private static func parseModels(from data: Data, providerType: ProviderType) -> [ModelConfig]? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        let rawModels: [[String: Any]]
        if let dataModels = json["data"] as? [[String: Any]] {
            rawModels = dataModels
        } else if let googleModels = json["models"] as? [[String: Any]] {
            rawModels = googleModels
        } else {
            return nil
        }

        var seen = Set<String>()
        return rawModels.compactMap { item in
            let rawID = (item["id"] as? String) ?? (item["name"] as? String) ?? ""
            let modelID = rawID.hasPrefix("models/")
                ? String(rawID.dropFirst("models/".count))
                : rawID
            guard !modelID.isEmpty, seen.insert(modelID).inserted else { return nil }

            // —— 显示名称：API 优先，其次目录，最后 title-case 兜底 ——
            var displayName: String = {
                if let dn = (item["display_name"] as? String) ?? (item["displayName"] as? String),
                   !dn.isEmpty { return dn }
                // OpenRouter 的 name 是漂亮显示名（如 "GPT-4o"）；Gemini 的 name 是资源名 "models/..."，跳过
                if let nm = item["name"] as? String,
                   !nm.isEmpty, !nm.contains("/"), !nm.hasPrefix("models/") { return nm }
                return ""
            }()

            // —— 上下文窗口 ——
            let contextLimit: Int = {
                if let c = integerValue(item["context_window"] ?? item["contextWindow"] ?? item["inputTokenLimit"]) { return c }
                if let cl = item["context_length"] as? Int, cl > 0 { return cl }
                if let tp = item["top_provider"] as? [String: Any],
                   let tcl = tp["context_length"] as? Int, tcl > 0 { return tcl }
                return 0
            }()

            // —— 最大输出 词元 ——
            let maxOutputTokens: Int? = {
                if let m = integerValue(item["max_output_tokens"] ?? item["maxOutputTokens"] ?? item["outputTokenLimit"]) { return m }
                if let tp = item["top_provider"] as? [String: Any],
                   let mt = tp["max_completion_tokens"] as? Int { return mt }
                return nil
            }()

            // —— 深度思考 ——
            let deepThinking: Bool = {
                if let t = item["thinking"] as? Bool, t { return true }
                if let _ = item["reasoning"] as? [String: Any] { return true }
                if let dt = booleanValue(item["deep_thinking"] ?? item["deepThinking"] ?? item["reasoning"]) { return dt }
                let lower = modelID.lowercased()
                return lower.contains("reasoning") || lower.contains("think")
                    || lower.contains("o1") || lower.contains("o3") || lower.contains("o4")
                    || lower.contains("r1") || lower.contains("qwq")
            }()

            // —— 模态（输入 / 输出）由下方 BuiltinModelInfo.reconcile 统一处理
            // (目录为准 + 语音启发式),API 的 architecture 字段仅作参考 ——

            // —— 合并内置目录兜底（B）：API 缺失字段回退到厂商适配器内置目录 ——
            var fallbackContext = contextLimit
            var fallbackMax = maxOutputTokens
            var fallbackDeep = deepThinking
            let catalogEntry = LLMProviderFactory.modelCapabilities(providerType: providerType, modelID: modelID)
            if let catalog = catalogEntry {
                if displayName.isEmpty, let dn = catalog.displayName { displayName = dn }
                if fallbackContext == 0, let cw = catalog.contextWindow, cw > 0 { fallbackContext = cw }
                if fallbackMax == nil, let mo = catalog.maxOutputTokens, mo > 0 { fallbackMax = mo }
                if !fallbackDeep, catalog.deepThinking == true { fallbackDeep = true }
            }

            // 仍为空则回退 title-case
            if displayName.isEmpty { displayName = ModelConfig.titleCasedModelId(modelID) }

            var config = ModelConfig(
                modelId: modelID,
                displayName: displayName,
                contextLimit: fallbackContext,
                deepThinking: fallbackDeep,
                maxOutputTokens: fallbackMax
            )
            // 模态统一交给 BuiltinModelInfo.reconcile（厂商目录为准 + 语音启发式兜底）。
            BuiltinModelInfo.reconcile(catalogEntry, modelId: modelID, config: &config)

            return config
        }
    }

    private static func integerValue(_ value: Any?) -> Int? {
        if let value = value as? Int { return value }
        if let value = value as? NSNumber { return value.intValue }
        if let value = value as? String { return Int(value) }
        return nil
    }

    private static func booleanValue(_ value: Any?) -> Bool? {
        if let value = value as? Bool { return value }
        if let value = value as? NSNumber { return value.boolValue }
        if let value = value as? String {
            switch value.lowercased() {
            case "true", "supported", "yes", "1": return true
            case "false", "unsupported", "no", "0": return false
            default: return nil
            }
        }
        return nil
    }
}
