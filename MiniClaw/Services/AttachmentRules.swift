import Foundation

/// 附件去向的唯一判定结果（与 OpenAI 输入模态 / DeepSeek 适配口径一致）。
enum AttachmentDisposition: Equatable {
    case nativeImage
    case nativeAudio
    case nativeVideo
    /// 端点不支持或文档类：不进原生请求体，改走路径提示让工具读取。
    case hints

    var isNative: Bool { self != .hints }
}

/// 附件规则的**唯一来源**：模态去向、落盘命名、落盘目录。
/// 判定只做一次，供 filterAttachments、发送管线与 UI 预览共同派生。
enum AttachmentRules {
    /// 落盘名前缀长度（8 位 UUID + "_"），显示名反推同源。
    static let storedNamePrefixLength = 9

    static func disposition(for path: String, endpoint: ModelRouteEndpoint) -> AttachmentDisposition {
        switch AttachmentKind.from(ext: (path as NSString).pathExtension) {
        case .image:
            // OpenAI: image_url / DeepSeek: data URL、外链或 file_id（现役 buildUserContent 走 data URL）。
            return endpoint.supportsImageInput ? .nativeImage : .hints
        case .audio:
            // OpenAI: input_audio；DeepSeek 无原生音频 part，端点未开能力即走 ASR/提示。
            return endpoint.supportsAudioInput ? .nativeAudio : .hints
        case .video:
            return endpoint.supportsVideoInput ? .nativeVideo : .hints
        case .document:
            // 两家都不把文档当原生 content part：DeepSeek 需 Files API 的 file_id，
            // OpenAI Responses 用 input_file；现役统一走 read_document 工具提示。
            return .hints
        }
    }

    /// [S200] 本轮附件是否至少有一个会以原生音频（input_audio）送达模型。
    /// 用于同轮隐藏 apple_speech：已被原生理解的音频不应再走 STT 工具。
    static func containsNativeAudio(_ paths: [String], endpoint: ModelRouteEndpoint) -> Bool {
        paths.contains { disposition(for: $0, endpoint: endpoint) == .nativeAudio }
    }

    static func storedName(for fileName: String) -> String {
        "\(UUID().uuidString.prefix(8))_\(fileName.replacingOccurrences(of: "/", with: "_"))"
    }

    static func directory(for sessionID: UUID) -> URL {
        SessionFileRouter.shared.sessionHostDirectory(for: sessionID)
            .appendingPathComponent("attachments", isDirectory: true)
    }

    /// 落盘名 → 用户看到的原始文件名。
    static func displayName(forStoredName name: String) -> String {
        name.count >= storedNamePrefixLength ? String(name.dropFirst(storedNamePrefixLength)) : name
    }
}
