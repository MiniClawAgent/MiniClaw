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
    /// [S181] 原生语音输入：输入框里按「语音条」展示（属于输入，不是普通附件 tile）。
    /// 发送时仍放进 attachments 通道，由 AttachmentRules 决定原生 input_audio 或附件降级。
    var isVoiceInput: Bool = false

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
        // [S116] 唐唐：快捷选中的 HEIC 进输入框只显文件名、没有图。HEIC/HEIF 原来
        // 落到 default→.document，ChatInputBar 的缩略图分支判断 kind==.image 不成立。
        // 补 heic/heif/bmp，与 LLMClient.buildUserContent 的图片后缀集合对齐（那
        // 里早就把 heic/heif 归 image，只是 kind 先把它判成文档拦住了）。
        case "png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "bmp": return .image
        case "mp4", "mov", "m4v":                            return .video
        case "mp3", "m4a", "wav":                            return .audio
        default:                                            return .document
        }
    }
}

extension AttachmentKind {
    /// [S216] 用户消息里的图片/视频附件走缩略图（与附件面板快捷选图一致），其他仍是文件 chip。
    var isVisualMedia: Bool { self == .image || self == .video }
}

enum UserAttachmentMediaPolicy {
    static func isVisualOnly(_ paths: [String]) -> Bool {
        !paths.isEmpty && paths.allSatisfy {
            AttachmentKind.from(ext: ($0 as NSString).pathExtension).isVisualMedia
        }
    }
}
