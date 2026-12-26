import UIKit
import ImageIO
import AVFoundation

/// 图片 attachment 的**唯一加载器**：源地址解析 + 内存缓存 + 降采样解码，异步产出后交给视图刷新。
/// 不改 attachment 尺寸/高度权威，只负责「视图里显示什么」。
enum ChatImageLoader {
    nonisolated(unsafe) private static let cache = NSCache<NSString, UIImage>()
    nonisolated(unsafe) private static let pixelSizes = NSCache<NSString, NSValue>()
    nonisolated(unsafe) private static let videoSizes = NSCache<NSString, NSValue>()
    nonisolated(unsafe) private static let videoThumbnails = NSCache<NSString, UIImage>()
    private static let maxPixel: CGFloat = 2048

    /// Markdown 图片源 → 实际可读 URL 的**唯一解析入口**。
    /// - http(s)/file 直通；
    /// - `miniclaw://host/…`（以及模型常写的 `/var/MiniClaw/…`、裸相对路径）走
    ///   `MiniClawResource` 的 `displayFallback` 统一映射；会话独享目录（workspace/attachments/
    ///   browser/offloads）必须带当前 sessionID，绝不跨会话扫。
    static func url(for source: String, sessionID: UUID?) -> URL? {
        let trimmed = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("miniclaw://") || trimmed.hasPrefix("/var/MiniClaw/") {
            if let resolved = FileSystemManager.shared.resolveMiniClawResourceURL(
                trimmed, sessionID: sessionID) { return resolved }
            // 模型偶尔把中文/空格原样写进 URL：按段幂等编码后再试一次统一解析。
            if trimmed.hasPrefix("miniclaw://"), let encoded = normalizedMiniClawURL(trimmed),
               encoded != trimmed,
               let resolved = FileSystemManager.shared.resolveMiniClawResourceURL(
                encoded, sessionID: sessionID) { return resolved }
            return nil
        }
        if let url = URL(string: trimmed), let scheme = url.scheme?.lowercased() {
            if scheme == "http" || scheme == "https" || scheme == "file" { return url }
            return nil
        }
        if trimmed.hasPrefix("/") {
            let url = URL(fileURLWithPath: trimmed)
            return FileManager.default.fileExists(atPath: url.path) ? url : nil
        }
        // 裸相对路径按当前会话 workspace 解析（与旧 canonicalizeMarkdownImageSource 同规则）。
        let raw = "miniclaw://workspace/" + trimmed
        if let resolved = FileSystemManager.shared.resolveMiniClawResourceURL(
            raw, sessionID: sessionID) { return resolved }
        if let encoded = normalizedMiniClawURL(raw),
           let resolved = FileSystemManager.shared.resolveMiniClawResourceURL(
            encoded, sessionID: sessionID) { return resolved }
        return nil
    }

    /// 解码 → 按段编码的幂等 URL 归一（中文路径、未转义空格）。
    private static func normalizedMiniClawURL(_ raw: String) -> String? {
        guard raw.hasPrefix("miniclaw://") else { return nil }
        let rest = raw.dropFirst("miniclaw://".count)
        let encoded = rest.split(separator: "/", omittingEmptySubsequences: false)
            .map { segment -> String in
                let text = String(segment)
                let decoded = text.removingPercentEncoding ?? text
                return decoded.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? text
            }
            .joined(separator: "/")
        return "miniclaw://" + encoded
    }

    static func cached(_ url: URL) -> UIImage? {
        cache.object(forKey: url.absoluteString as NSString)
    }

    /// 已有缓存同步返回；否则后台取数据、主线程降采样解码后回调一次。
    static func load(_ url: URL, completion: @escaping @Sendable (UIImage?) -> Void) {
        if let hit = cache.object(forKey: url.absoluteString as NSString) {
            completion(hit)
            return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let data = fetch(url)
            DispatchQueue.main.async {
                let image = data.flatMap(downsample)
                if let image { cache.setObject(image, forKey: url.absoluteString as NSString) }
                completion(image)
            }
        }
    }

    private static func fetch(_ url: URL) -> Data? {
        if url.isFileURL { return try? Data(contentsOf: url) }
        if url.scheme == "http" || url.scheme == "https" {
            return try? Data(contentsOf: url)  // 后台线程同步取，避免回调生命周期
        }
        return nil
    }

    // MARK: - 尺寸探测（只读文件头，不解码像素）

    /// 图片像素尺寸；按 EXIF 方向校正。远端源（http）不走这条，避免测量时等网络。
    static func pixelSize(for url: URL) -> CGSize? {
        let key = url.path as NSString
        if let hit = pixelSizes.object(forKey: key) { return hit.cgSizeValue }
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, options),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, options) as? [CFString: Any],
              let width = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
              let height = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue,
              width > 0, height > 0 else { return nil }
        var size = CGSize(width: width, height: height)
        if let orientation = (props[kCGImagePropertyOrientation] as? NSNumber)?.uint32Value,
           (5...8).contains(orientation) {
            size = CGSize(width: height, height: width)
        }
        pixelSizes.setObject(NSValue(cgSize: size), forKey: key)
        return size
    }

    /// 视频显示尺寸（naturalSize 应用 preferredTransform，竖拍视频方向也正确）。
    static func videoPixelSize(for url: URL) -> CGSize? {
        let key = url.path as NSString
        if let hit = videoSizes.object(forKey: key) { return hit.cgSizeValue }
        let asset = AVURLAsset(url: url)
        guard let track = asset.tracks(withMediaType: .video).first else { return nil }
        let rect = CGRect(origin: .zero, size: track.naturalSize).applying(track.preferredTransform)
        let size = CGSize(width: abs(rect.width), height: abs(rect.height))
        guard size.width > 0, size.height > 0 else { return nil }
        videoSizes.setObject(NSValue(cgSize: size), forKey: key)
        return size
    }

    static func cachedVideoThumbnail(_ url: URL) -> UIImage? {
        videoThumbnails.object(forKey: url.absoluteString as NSString)
    }

    /// 视频首帧缩略图（AVAssetImageGenerator，异步）；点击后统一进 FilePreviewView 播放。
    static func loadVideoThumbnail(_ url: URL,
                                   completion: @escaping @Sendable (UIImage?) -> Void) {
        if let hit = videoThumbnails.object(forKey: url.absoluteString as NSString) {
            completion(hit)
            return
        }
        Task.detached(priority: .userInitiated) {
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 800, height: 800)
            var image: UIImage?
            if let result = try? await generator.image(at: .zero) {
                image = UIImage(cgImage: result.image)
            }
            await MainActor.run {
                if let image {
                    videoThumbnails.setObject(image, forKey: url.absoluteString as NSString)
                }
                completion(image)
            }
        }
    }

    /// ImageIO 降采样：避免大图按原尺寸解码吃掉内存。
    private static func downsample(_ data: Data) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return UIImage(data: data)
        }
        let options: [CFString: Any] = [
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            // [S217] HEIC 的 EXIF/irot 方向在缩小后不能丢；没有这行 UIImage(cgImage:) 是 .up，缩略图会横转。
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return UIImage(data: data)
        }
        return UIImage(cgImage: cg)
    }
}
