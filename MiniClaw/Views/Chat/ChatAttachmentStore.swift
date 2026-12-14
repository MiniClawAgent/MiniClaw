import Foundation

/// 附件落盘的**唯一写点**：选择器给的临时 URL 在这里复制进会话目录并生成 InputAttachment。
/// 命名/目录口径全部派生自 AttachmentRules，不写第二套。
@MainActor
enum ChatAttachmentStore {
    static func importFiles(_ urls: [URL], sessionID: UUID) -> [InputAttachment] {
        let directory = AttachmentRules.directory(for: sessionID)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var result: [InputAttachment] = []
        for url in urls {
            let name = AttachmentRules.storedName(for: url.lastPathComponent)
            let destination = directory.appendingPathComponent(name)
            do {
                try FileManager.default.copyItem(at: url, to: destination)
                result.append(InputAttachment(id: UUID(), url: destination,
                                              fileName: url.lastPathComponent,
                                              kind: .from(ext: destination.pathExtension)))
            } catch {
                AppLogger.shared.warn("[Attach] 落盘失败: \(error.localizedDescription)", category: "Attach")
            }
        }
        return result
    }

    /// 取消选择时清掉副本，不留孤儿文件。
    static func remove(_ attachment: InputAttachment) {
        try? FileManager.default.removeItem(at: attachment.url)
    }
}
