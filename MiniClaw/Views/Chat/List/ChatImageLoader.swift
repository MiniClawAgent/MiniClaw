import UIKit
import ImageIO

/// 图片 attachment 的**唯一加载器**：内存缓存 + 降采样解码，异步产出后交给视图刷新。
/// 不改 attachment 尺寸/高度权威，只负责「视图里显示什么」。
enum ChatImageLoader {
    nonisolated(unsafe) private static let cache = NSCache<NSString, UIImage>()
    private static let maxPixel: CGFloat = 2048

    static func cached(_ source: String) -> UIImage? {
        cache.object(forKey: source as NSString)
    }

    /// 已有缓存同步返回；否则后台取数据、主线程降采样解码后回调一次。
    static func load(_ source: String, completion: @escaping @Sendable (UIImage?) -> Void) {
        if let hit = cache.object(forKey: source as NSString) {
            completion(hit)
            return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let data = fetch(source)
            DispatchQueue.main.async {
                let image = data.flatMap(downsample)
                if let image { cache.setObject(image, forKey: source as NSString) }
                completion(image)
            }
        }
    }

    private static func fetch(_ source: String) -> Data? {
        guard let url = URL(string: source) else { return nil }
        if url.isFileURL { return try? Data(contentsOf: url) }
        if url.scheme == "http" || url.scheme == "https" {
            return try? Data(contentsOf: url)  // 后台线程同步取，避免回调生命周期
        }
        return nil
    }

    /// ImageIO 降采样：避免大图按原尺寸解码吃掉内存。
    private static func downsample(_ data: Data) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return UIImage(data: data)
        }
        let options: [CFString: Any] = [
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return UIImage(data: data)
        }
        return UIImage(cgImage: cg)
    }
}
