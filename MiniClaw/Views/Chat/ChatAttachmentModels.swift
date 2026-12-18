import SwiftUI
import UIKit
import UniformTypeIdentifiers


// MARK: - 待发送附件（输入栏内选中、发送前展示）

/// 输入框里已选中的附件：复制进 attachments/ 目录后的本地副本 + 展示信息。
struct InputAttachment: Identifiable, Equatable {
    let id: UUID
    /// 已复制进会话 attachments/ 目录的本地 URL（文件名含 UUID 前缀；删除 chip 时一并清除副本）。
    let url: URL
    let fileName: String
    let kind: AttachmentKind
    /// 若来自底部面板的「最近照片」，记录对应 PHAsset.localIdentifier；
    /// 用来在面板里显示已选勾、并在再次点击时反选而不是重复添加。
    var sourcePhotoAssetID: String? = nil

    /// 落盘后的会话相对路径（消息与发送管线唯一认这个格式）。
    var relativePath: String { "attachments/\(url.lastPathComponent)" }
}

/// 附件类型，用于选择展示用的 SF 图标。
enum AttachmentKind: Equatable {
    case image, video, audio, document

    var icon: String {
        switch self {
        case .image:    return "photo"
        case .video:    return "film"
        case .audio:    return "music.note"
        case .document: return "doc"
        }
    }

    /// 由文件扩展名推断类型（图片/音频/视频见 FileSystemManager.attachmentExtensions）。
    static func from(ext: String) -> AttachmentKind {
        switch ext.lowercased() {
        case "png", "jpg", "jpeg", "gif", "webp":           return .image
        case "mp4", "mov", "m4v":                            return .video
        case "mp3", "m4a", "wav":                            return .audio
        default:                                            return .document
        }
    }
}
