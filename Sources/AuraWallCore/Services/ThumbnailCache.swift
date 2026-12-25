import Foundation
import AppKit
import ImageIO

// MARK: - 双级极速硬件降采样缩略图缓存（内存 NSCache + 磁盘 JPEG 缓存）

public actor ThumbnailCache {
    public static let shared = ThumbnailCache()

    public enum Tier: String, Sendable {
        case grid = "grid"       // 画廊瀑布流与菜单栏卡片：最大边 840px（兼顾 21:9 超宽与竖屏修长卡片 Retina 锐度）
        case preview = "preview" // 详情面板高清检视：最大边 1600px

        public var maxPixelSize: Int {
            switch self {
            case .grid: return 840
            case .preview: return 1600
            }
        }
    }

    private nonisolated(unsafe) let memoryCache = NSCache<NSString, NSImage>()
    private var inFlightTasks: [String: Task<NSImage?, Never>] = [:]

    private init() {
        // 限制内存缩略图池最大占用约 160 MB，防止海量高清图库撑爆内存
        memoryCache.totalCostLimit = 160 * 1024 * 1024
        memoryCache.countLimit = 600
    }

    /// 同步快速查询一级内存缓存（NSCache 线程安全，命中耗时 < 0.005ms，实现画廊滚动零闪烁直出）
    nonisolated public func cachedInMemory(fileHash: String, tier: Tier = .grid) -> NSImage? {
        let cacheKey = "\(fileHash)_\(tier.rawValue)" as NSString
        return memoryCache.object(forKey: cacheKey)
    }

    /// 异步获取指定壁纸的降采样缩略图（合并并发相同请求，滚动取消友好）
    public func thumbnail(for fileURL: URL, fileHash: String, tier: Tier = .grid) async -> NSImage? {
        let cacheKey = "\(fileHash)_\(tier.rawValue)"
        let nsKey = cacheKey as NSString

        // 1. 命中一级内存缓存（耗时 < 0.01ms）
        if let cached = memoryCache.object(forKey: nsKey) {
            return cached
        }

        // 2. 合并同一张图正在解码中的并发请求
        if let existingTask = inFlightTasks[cacheKey] {
            return await existingTask.value
        }

        let task = Task.detached(priority: .userInitiated) { () -> NSImage? in
            let diskURL = Self.diskCacheURL(for: cacheKey)

            // 2a. 尝试读取二级磁盘缩略图缓存
            if FileManager.default.fileExists(atPath: diskURL.path),
               let diskImg = Self.decodeCGImageDirectly(at: diskURL, maxPixel: tier.maxPixelSize) {
                return diskImg
            }

            // 2b. 从原图通过 ImageIO 硬件一步降采样解码（不加载原图全量像素！）
            guard let downsampled = Self.downsampleFromOriginal(at: fileURL, maxPixel: tier.maxPixelSize) else {
                return nil
            }

            // 异步落盘保存二级磁盘缓存（仅对 grid 档位持久化以节省缓存体积）
            if tier == .grid {
                Self.writeJPEGToDisk(image: downsampled, destination: diskURL)
            }
            return downsampled
        }

        inFlightTasks[cacheKey] = task
        let result = await task.value
        inFlightTasks.removeValue(forKey: cacheKey)

        if let img = result {
            let approxBytes = Int(img.size.width * img.size.height * 4)
            memoryCache.setObject(img, forKey: nsKey, cost: max(1024, approxBytes))
        }
        return result
    }

    /// 统计当前磁盘缩略图缓存总字节数
    public func diskCacheSizeBytes() -> Int64 {
        let dir = StorageService.shared.thumbnailCacheDirectory
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }

        var total: Int64 = 0
        for file in files {
            if let size = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize {
                total += Int64(size)
            }
        }
        return total
    }

    /// 清空内存与磁盘缩略图缓存
    public func clearAllCaches() {
        memoryCache.removeAllObjects()
        let dir = StorageService.shared.thumbnailCacheDirectory
        try? FileManager.default.removeItem(at: dir)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    // MARK: - ImageIO 底层硬件降采样辅助函数

    private static func diskCacheURL(for cacheKey: String) -> URL {
        StorageService.shared.thumbnailCacheDirectory.appendingPathComponent("\(cacheKey).jpg")
    }

    private static func downsampleFromOriginal(at url: URL, maxPixel: Int) -> NSImage? {
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions as CFDictionary) else {
            return nil
        }
        let downsampleOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, downsampleOptions as CFDictionary) else {
            return nil
        }
        return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
    }

    private static func decodeCGImageDirectly(at url: URL, maxPixel: Int) -> NSImage? {
        downsampleFromOriginal(at: url, maxPixel: maxPixel)
    }

    private static func writeJPEGToDisk(image: NSImage, destination: URL) {
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
        let rep = NSBitmapImageRep(cgImage: cgImage)
        if let data = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.84]) {
            try? data.write(to: destination, options: .atomic)
        }
    }
}
