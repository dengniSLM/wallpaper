import Foundation
import AppKit
import ImageIO
import CryptoKit

// MARK: - 双级极速硬件降采样缩略图缓存（内存 NSCache + 磁盘 JPEG 缓存）

public actor ThumbnailCache {
    public static let shared = ThumbnailCache()

    public enum Tier: String, Sendable {
        case grid = "grid"       // 画廊瀑布流与菜单栏卡片：最大边 680px（兼顾 Retina @2x 锐度与内存常驻密度）
        case preview = "preview" // 详情面板高清检视：最大边 1600px

        public var maxPixelSize: Int {
            switch self {
            case .grid: return 680
            case .preview: return 1600
            }
        }
    }

    /// 后台静默预生成磁盘缩略图的轻量输入描述符
    public struct PrewarmItem: Sendable {
        public let fileURL: URL
        public let fileHash: String

        public init(fileURL: URL, fileHash: String) {
            self.fileURL = fileURL
            self.fileHash = fileHash
        }
    }

    private struct InFlightJob {
        let jobId: UUID
        let task: Task<NSImage?, Never>
        var subscribers: Set<UUID>
    }

    private nonisolated(unsafe) let memoryCache = NSCache<NSString, NSImage>()
    private var inFlightJobs: [String: InFlightJob] = [:]
    private var remoteInFlightTasks: [String: Task<NSImage?, Never>] = [:]

    // 前景滚动解码有界并发信号槽（LIFO 后进先出调度，优先渲染最新滚入视口的卡片）
    private let maxForegroundDecodeConcurrency: Int = 6
    private var activeDecodeCount: Int = 0
    private var foregroundWaitQueue: [(id: UUID, continuation: CheckedContinuation<Bool, Never>)] = []

    // 后台低优先级全库磁盘缩略图预热任务句柄
    private var backgroundPrewarmTask: Task<Int, Never>?

    private init() {
        // 扩容一级内存缩略图池至 360 MB / 1000 张（可常驻约 330~400 张预光栅化缩略图，往返滚动零重读）
        memoryCache.totalCostLimit = 360 * 1024 * 1024
        memoryCache.countLimit = 1000
    }

    /// 同步快速查询一级内存缓存（NSCache 线程安全，命中耗时 < 0.005ms，实现画廊滚动零闪烁直出）
    nonisolated public func cachedInMemory(fileHash: String, tier: Tier = .grid) -> NSImage? {
        let cacheKey = "\(fileHash)_\(tier.rawValue)" as NSString
        return memoryCache.object(forKey: cacheKey)
    }

    /// 同步查询远程搜图预览缩略图内存缓存
    nonisolated public func cachedRemotePreview(url: String, maxPixel: Int = 720) -> NSImage? {
        let cacheKey = "remote_prev_\(maxPixel)_\(url)" as NSString
        return memoryCache.object(forKey: cacheKey)
    }

    /// 零网络等待快速导出已缓存的远程预览图供 Quick Look 瞬时垫底秒开（优先高分辨率内存缓存 -> 磁盘 JPEG 缓存 -> 网格内存缓存）
    nonisolated public func exportFastStagedPreviewFileIfAvailable(
        urls: [String?],
        destinationURL: URL,
        candidateMaxPixels: [Int] = [1600, 840, 720, 480, 360]
    ) -> URL? {
        let cleanURLs = urls
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !cleanURLs.isEmpty else { return nil }

        // 0. 若传入 URL 本身指向本地已存在文件（如 file:// 测试桩或临时文件），直接原位返回
        for urlStr in cleanURLs {
            if let parsed = URL(string: urlStr), parsed.isFileURL,
               FileManager.default.fileExists(atPath: parsed.path) {
                return parsed
            }
        }

        // 1. 优先检查高清档位（>= 1200px，例如详情弹窗刚渲染过的 1600px 大图）内存缓存
        for px in candidateMaxPixels where px >= 1200 {
            for urlStr in cleanURLs {
                if let memImg = cachedRemotePreview(url: urlStr, maxPixel: px) {
                    Self.writeJPEGToDisk(image: memImg, destination: destinationURL)
                    if FileManager.default.fileExists(atPath: destinationURL.path) {
                        return destinationURL
                    }
                }
            }
        }

        // 2. 零编码开销直接复用二级磁盘缩略图缓存文件（耗时 < 0.05ms）
        for px in candidateMaxPixels {
            for urlStr in cleanURLs {
                let cacheKey = "remote_prev_\(px)_\(urlStr)"
                let diskURL = Self.remoteDiskCacheURL(for: cacheKey)
                if FileManager.default.fileExists(atPath: diskURL.path) {
                    return diskURL
                }
            }
        }

        // 3. 若此前已写出过垫底临时文件则直接复用
        if FileManager.default.fileExists(atPath: destinationURL.path) {
            return destinationURL
        }

        // 4. 回退导出网格档位内存缓存图片
        for px in candidateMaxPixels where px < 1200 {
            for urlStr in cleanURLs {
                if let memImg = cachedRemotePreview(url: urlStr, maxPixel: px) {
                    Self.writeJPEGToDisk(image: memImg, destination: destinationURL)
                    if FileManager.default.fileExists(atPath: destinationURL.path) {
                        return destinationURL
                    }
                }
            }
        }
        return nil
    }

    /// 精确失效单张壁纸在内存与磁盘中的旧缩略图缓存（供原位覆盖升级原图后立即刷新画面）
    public func invalidateCache(for fileHash: String) {
        for tier in [Tier.grid, Tier.preview] {
            let cacheKey = "\(fileHash)_\(tier.rawValue)"
            inFlightJobs[cacheKey]?.task.cancel()
            inFlightJobs.removeValue(forKey: cacheKey)
            memoryCache.removeObject(forKey: cacheKey as NSString)
            let diskURL = Self.diskCacheURL(for: cacheKey)
            try? FileManager.default.removeItem(at: diskURL)
        }
    }

    /// 携带防盗链 Referer 异步加载并硬件降采样远程搜图预览缩略图（支持主/备预览 URL 无缝回退 + 二级磁盘缓存）
    public func remotePreviewImage(
        primaryURL: String?,
        fallbackURL: String? = nil,
        referer: String? = nil,
        maxPixel: Int = 720
    ) async -> NSImage? {
        let candidates = [primaryURL, fallbackURL]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard let firstKeyURL = candidates.first else { return nil }

        let cacheKey = "remote_prev_\(maxPixel)_\(firstKeyURL)"
        let nsKey = cacheKey as NSString
        if let cached = memoryCache.object(forKey: nsKey) {
            return cached
        }
        if let existing = remoteInFlightTasks[cacheKey] {
            return await existing.value
        }

        let shouldPersistDisk = (maxPixel <= 840 && !firstKeyURL.hasPrefix("file://"))
        let remoteDiskURL = Self.remoteDiskCacheURL(for: cacheKey)

        let task = Task.detached(priority: .userInitiated) { () -> NSImage? in
            if shouldPersistDisk,
               FileManager.default.fileExists(atPath: remoteDiskURL.path),
               let diskImg = Self.decodeDiskCachedThumbnail(at: remoteDiskURL, maxPixel: maxPixel) {
                return diskImg
            }

            for urlStr in candidates {
                if Task.isCancelled { return nil }
                guard let url = URL(string: urlStr) else { continue }

                // 兼容 file:// 本地文件 URL（用于离线预览与 UI 快照测试）
                if url.isFileURL {
                    if let localImg = Self.downsampleFromOriginal(at: url, maxPixel: maxPixel) {
                        return localImg
                    }
                    continue
                }

                var req = URLRequest(url: url)
                req.timeoutInterval = 12.0
                if urlStr.contains("donmai.us") {
                    req.setValue(SiteCredentialService.apiClientUserAgent, forHTTPHeaderField: "User-Agent")
                } else {
                    req.setValue(
                        "Mozilla/5.0 (Macintosh; Intel Mac OS X 14_5) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Safari/605.1.15",
                        forHTTPHeaderField: "User-Agent"
                    )
                }
                if let ref = referer, !ref.isEmpty {
                    req.setValue(ref, forHTTPHeaderField: "Referer")
                } else if urlStr.contains("pximg.net") {
                    req.setValue("https://www.pixiv.net/", forHTTPHeaderField: "Referer")
                } else if urlStr.contains("donmai.us") {
                    req.setValue("https://danbooru.donmai.us/", forHTTPHeaderField: "Referer")
                } else if urlStr.contains("wallhaven.cc") {
                    req.setValue("https://wallhaven.cc/", forHTTPHeaderField: "Referer")
                } else if urlStr.contains("gelbooru.com") {
                    req.setValue("https://gelbooru.com/", forHTTPHeaderField: "Referer")
                } else if urlStr.contains("zerochan.net") {
                    req.setValue("https://www.zerochan.net/", forHTTPHeaderField: "Referer")
                } else if urlStr.contains("e-shuushuu.net") {
                    req.setValue("https://e-shuushuu.net/", forHTTPHeaderField: "Referer")
                }

                guard let (data, resp) = try? await URLSession.shared.data(for: req),
                      let http = resp as? HTTPURLResponse,
                      (200...299).contains(http.statusCode),
                      data.count > 128,
                      let img = Self.downsampleFromData(data, maxPixel: maxPixel) else {
                    continue
                }
                if shouldPersistDisk {
                    Self.writeJPEGToDisk(image: img, destination: remoteDiskURL)
                }
                return img
            }
            return nil
        }

        remoteInFlightTasks[cacheKey] = task
        let result = await task.value
        remoteInFlightTasks.removeValue(forKey: cacheKey)

        if let img = result {
            let approxBytes = Int(img.size.width * img.size.height * 4)
            memoryCache.setObject(img, forKey: nsKey, cost: max(1024, approxBytes))
        }
        return result
    }

    /// 异步获取指定壁纸的降采样缩略图（LIFO 并发限流 + 引用计数滚动离屏即时取消 + BGRA 预光栅化）
    public func thumbnail(for fileURL: URL, fileHash: String, tier: Tier = .grid) async -> NSImage? {
        let cacheKey = "\(fileHash)_\(tier.rawValue)"
        let nsKey = cacheKey as NSString

        // 1. 命中一级内存缓存（耗时 < 0.01ms）
        if let cached = memoryCache.object(forKey: nsKey) {
            return cached
        }
        if Task.isCancelled {
            return nil
        }

        let subscriberId = UUID()
        let jobTask: Task<NSImage?, Never>
        let currentJobId: UUID

        // 2. 合并同一张图正在解码中的并发请求，并登记订阅者引用计数
        if var existingJob = inFlightJobs[cacheKey] {
            existingJob.subscribers.insert(subscriberId)
            inFlightJobs[cacheKey] = existingJob
            jobTask = existingJob.task
            currentJobId = existingJob.jobId
        } else {
            let newJobId = UUID()
            currentJobId = newJobId
            let maxPixel = tier.maxPixelSize
            let task = Task.detached(priority: .userInitiated) { () -> NSImage? in
                guard await ThumbnailCache.shared.acquireDecodeSlot() else {
                    return nil
                }
                defer {
                    Task { await ThumbnailCache.shared.releaseDecodeSlot() }
                }
                if Task.isCancelled { return nil }

                let diskURL = Self.diskCacheURL(for: cacheKey)

                // 2a. 优先读取二级磁盘缩略图缓存并预解码为 GPU 就绪 BGRA 位图
                if FileManager.default.fileExists(atPath: diskURL.path),
                   let diskImg = Self.decodeDiskCachedThumbnail(at: diskURL, maxPixel: maxPixel) {
                    return diskImg
                }
                if Task.isCancelled { return nil }

                // 2b. 从原图通过 ImageIO 硬件一步降采样解码（不加载原图全量像素！）
                guard let downsampledCG = Self.downsampleCGImage(at: fileURL, maxPixel: maxPixel) else {
                    return nil
                }

                // 落盘保存二级磁盘缓存（仅对 grid 档位持久化；即便后续取消也顺手留存避免下次重压原图）
                if tier == .grid {
                    Self.writeCGImageJPEGToDisk(cgImage: downsampledCG, destination: diskURL)
                }
                if Task.isCancelled { return nil }

                return Self.predecodeCGImageForDisplay(downsampledCG)
            }
            inFlightJobs[cacheKey] = InFlightJob(jobId: newJobId, task: task, subscribers: [subscriberId])
            jobTask = task
        }

        let result = await withTaskCancellationHandler {
            await jobTask.value
        } onCancel: {
            Task {
                await ThumbnailCache.shared.unsubscribeInFlight(cacheKey: cacheKey, subscriberId: subscriberId)
            }
        }

        if inFlightJobs[cacheKey]?.jobId == currentJobId {
            inFlightJobs.removeValue(forKey: cacheKey)
        }

        if let img = result {
            let approxBytes = Int(img.size.width * img.size.height * 4)
            memoryCache.setObject(img, forKey: nsKey, cost: max(1024, approxBytes))
        }
        return result
    }

    // MARK: - LIFO 并发解码限流与离屏取消调度

    private func unsubscribeInFlight(cacheKey: String, subscriberId: UUID) {
        guard var job = inFlightJobs[cacheKey] else { return }
        job.subscribers.remove(subscriberId)
        if job.subscribers.isEmpty {
            job.task.cancel()
            inFlightJobs.removeValue(forKey: cacheKey)
        } else {
            inFlightJobs[cacheKey] = job
        }
    }

    private func acquireDecodeSlot() async -> Bool {
        if Task.isCancelled { return false }
        if activeDecodeCount < maxForegroundDecodeConcurrency {
            activeDecodeCount += 1
            return true
        }

        let waiterId = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                if Task.isCancelled {
                    continuation.resume(returning: false)
                    return
                }
                if activeDecodeCount < maxForegroundDecodeConcurrency {
                    activeDecodeCount += 1
                    continuation.resume(returning: true)
                    return
                }
                foregroundWaitQueue.append((id: waiterId, continuation: continuation))
            }
        } onCancel: {
            Task {
                await ThumbnailCache.shared.cancelWaitingDecodeSlot(waiterId: waiterId)
            }
        }
    }

    private func cancelWaitingDecodeSlot(waiterId: UUID) {
        if let idx = foregroundWaitQueue.firstIndex(where: { $0.id == waiterId }) {
            let entry = foregroundWaitQueue.remove(at: idx)
            entry.continuation.resume(returning: false)
        }
    }

    private func releaseDecodeSlot() {
        // LIFO 唤醒：优先把槽位交给最新滚入当前视口的那张卡片
        if let next = foregroundWaitQueue.popLast() {
            next.continuation.resume(returning: true)
        } else {
            activeDecodeCount = max(0, activeDecodeCount - 1)
        }
    }

    private func hasActiveForegroundDecodes() -> Bool {
        activeDecodeCount > 0 || !foregroundWaitQueue.isEmpty
    }

    // MARK: - 全库磁盘缩略图后台静默预生成管线（不污染内存池、前景滚动时自动礼貌让路）

    /// 统计当前磁盘已生成的网格缩略图文件数量
    public func cachedGridThumbnailCount() -> Int {
        let dir = StorageService.shared.thumbnailCacheDirectory
        guard let files = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else {
            return 0
        }
        return files.filter { $0.hasSuffix("_grid.jpg") }.count
    }

    /// 取消正在运行中的后台缩略图预热任务
    public func cancelBackgroundPrewarm() {
        backgroundPrewarmTask?.cancel()
        backgroundPrewarmTask = nil
    }

    /// 后台低优先级批量补齐所有缺失的磁盘网格缩略图，确保后续浏览任意位置均 100% 命中现成小图
    @discardableResult
    public func prewarmDiskThumbnails(
        for items: [PrewarmItem],
        onProgress: (@Sendable (_ remaining: Int, _ totalMissing: Int) -> Void)? = nil
    ) async -> Int {
        backgroundPrewarmTask?.cancel()

        let dir = StorageService.shared.thumbnailCacheDirectory
        let existingNames = Set((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])

        var seenHashes = Set<String>()
        var missing: [PrewarmItem] = []
        missing.reserveCapacity(items.count)
        for item in items where !item.fileHash.isEmpty {
            guard seenHashes.insert(item.fileHash).inserted else { continue }
            let fileName = "\(item.fileHash)_\(Tier.grid.rawValue).jpg"
            if !existingNames.contains(fileName) {
                missing.append(item)
            }
        }

        guard !missing.isEmpty else {
            onProgress?(0, 0)
            return 0
        }

        let totalMissing = missing.count
        onProgress?(totalMissing, totalMissing)
        let maxPixel = Tier.grid.maxPixelSize

        let task = Task.detached(priority: .utility) { () -> Int in
            let batchConcurrency = 2
            var cursor = 0
            var generatedCount = 0

            while cursor < missing.count {
                if Task.isCancelled { break }

                // 若用户此刻正在快速滚动列表解码前景图片，主动短暂休眠让出全部磁盘 I/O 与 CPU
                while !Task.isCancelled {
                    let isForegroundBusy = await ThumbnailCache.shared.hasActiveForegroundDecodes()
                    if !isForegroundBusy { break }
                    try? await Task.sleep(nanoseconds: 75_000_000)
                }
                if Task.isCancelled { break }

                let end = min(cursor + batchConcurrency, missing.count)
                let slice = Array(missing[cursor..<end])
                cursor = end

                let batchGenerated = await withTaskGroup(of: Int.self) { group in
                    for entry in slice {
                        group.addTask(priority: .utility) {
                            if Task.isCancelled { return 0 }
                            let cacheKey = "\(entry.fileHash)_\(Tier.grid.rawValue)"
                            let diskURL = Self.diskCacheURL(for: cacheKey)
                            if FileManager.default.fileExists(atPath: diskURL.path) {
                                return 0
                            }
                            // 严格跳过云盘仅在线未下载占位文件 (SF_DATALESS)
                            guard StorageService.shared.isSupportedImageFile(entry.fileURL),
                                  let cg = Self.downsampleCGImage(at: entry.fileURL, maxPixel: maxPixel) else {
                                return 0
                            }
                            Self.writeCGImageJPEGToDisk(cgImage: cg, destination: diskURL)
                            return 1
                        }
                    }
                    var count = 0
                    for await delta in group {
                        count += delta
                    }
                    return count
                }

                generatedCount += batchGenerated
                let remaining = max(0, totalMissing - cursor)
                if remaining == 0 || cursor % 20 == 0 {
                    onProgress?(remaining, totalMissing)
                }
            }

            if !Task.isCancelled {
                onProgress?(0, totalMissing)
            }
            return generatedCount
        }

        backgroundPrewarmTask = task
        let generated = await task.value
        return generated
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
        backgroundPrewarmTask?.cancel()
        backgroundPrewarmTask = nil
        for (_, job) in inFlightJobs {
            job.task.cancel()
        }
        inFlightJobs.removeAll()
        memoryCache.removeAllObjects()
        let dir = StorageService.shared.thumbnailCacheDirectory
        try? FileManager.default.removeItem(at: dir)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    // MARK: - ImageIO 底层硬件降采样与 GPU 对齐预光栅化辅助函数

    private static func diskCacheURL(for cacheKey: String) -> URL {
        StorageService.shared.thumbnailCacheDirectory.appendingPathComponent("\(cacheKey).jpg")
    }

    private static func remoteDiskCacheURL(for cacheKey: String) -> URL {
        let digest = SHA256.hash(data: Data(cacheKey.utf8))
        let hex = digest.prefix(16).map { String(format: "%02x", $0) }.joined()
        return StorageService.shared.thumbnailCacheDirectory.appendingPathComponent("remote_\(hex).jpg")
    }

    /// 计算推荐候选或种子的远程预览 URL 对应的全部可能磁盘缩略图缓存文件名（供后台持久化过期 GC 精确保护活跃引用）
    nonisolated public static func expectedRemoteDiskFilenames(
        primaryURL: String?,
        fallbackURL: String? = nil
    ) -> Set<String> {
        let urls = [primaryURL, fallbackURL]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !$0.hasPrefix("file://") }
        guard let firstKeyURL = urls.first else { return [] }
        var names = Set<String>()
        for px in [360, 480, 720, 768, 840] {
            let cacheKey = "remote_prev_\(px)_\(firstKeyURL)"
            names.insert(remoteDiskCacheURL(for: cacheKey).lastPathComponent)
        }
        return names
    }

    /// 后台静默清理已过期或已从推荐历史删除且不再被任何活跃推荐批次引用的远程预览磁盘缓存
    public func pruneOrphanRemotePreviewDiskCache(
        referencedFilenames: Set<String>,
        orphanGraceHours: Double = 24,
        maxAbsoluteAgeDays: Double = 32,
        now: Date = Date()
    ) -> Int {
        let dir = StorageService.shared.thumbnailCacheDirectory
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }
        let orphanCutoff = now.addingTimeInterval(-max(1, orphanGraceHours) * 3600)
        let absoluteCutoff = now.addingTimeInterval(-max(1, maxAbsoluteAgeDays) * 86400)
        var removedCount = 0
        for file in files {
            let name = file.lastPathComponent
            guard name.hasPrefix("remote_"), name.hasSuffix(".jpg") else { continue }
            let modDate = (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            if modDate < absoluteCutoff {
                try? FileManager.default.removeItem(at: file)
                removedCount += 1
            } else if !referencedFilenames.contains(name) && modDate < orphanCutoff {
                try? FileManager.default.removeItem(at: file)
                removedCount += 1
            }
        }
        return removedCount
    }

    private static func downsampleCGImage(at url: URL, maxPixel: Int) -> CGImage? {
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
        return CGImageSourceCreateThumbnailAtIndex(source, 0, downsampleOptions as CFDictionary)
    }

    private static func downsampleFromOriginal(at url: URL, maxPixel: Int) -> NSImage? {
        guard let cgImage = downsampleCGImage(at: url, maxPixel: maxPixel) else {
            return nil
        }
        return predecodeCGImageForDisplay(cgImage)
    }

    private static func downsampleFromData(_ data: Data, maxPixel: Int) -> NSImage? {
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) else {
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
        return predecodeCGImageForDisplay(cgImage)
    }

    private static func decodeDiskCachedThumbnail(at url: URL, maxPixel: Int) -> NSImage? {
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions as CFDictionary) else {
            return nil
        }
        // 若磁盘缓存图尺寸已 <= 目标像素上限，直接解码免除二次缩放滤波；若为旧版较大缓存图则顺便硬件 DCT 缩放
        if let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let w = props[kCGImagePropertyPixelWidth] as? Int,
           let h = props[kCGImagePropertyPixelHeight] as? Int,
           max(w, h) <= maxPixel {
            let decodeOpts: [CFString: Any] = [
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceShouldCache: false
            ]
            if let cg = CGImageSourceCreateImageAtIndex(source, 0, decodeOpts as CFDictionary) {
                return predecodeCGImageForDisplay(cg)
            }
        }
        guard let cgImage = downsampleCGImage(at: url, maxPixel: maxPixel) else {
            return nil
        }
        return predecodeCGImageForDisplay(cgImage)
    }

    /// 在后台线程将 CGImage 强制解压并对齐为标准 sRGB 32-bit BGRA 位图，彻底消除主线程首次绘制时的隐式解码卡顿
    private static func predecodeCGImageForDisplay(_ cgImage: CGImage) -> NSImage {
        let width = cgImage.width
        let height = cgImage.height
        guard width > 0, height > 0,
              let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                  data: nil,
                  width: width,
                  height: height,
                  bitsPerComponent: 8,
                  bytesPerRow: 0,
                  space: colorSpace,
                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
              ) else {
            return NSImage(cgImage: cgImage, size: NSSize(width: width, height: height))
        }
        ctx.interpolationQuality = .medium
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        let rasterized = ctx.makeImage() ?? cgImage
        return NSImage(cgImage: rasterized, size: NSSize(width: width, height: height))
    }

    private static func writeCGImageJPEGToDisk(cgImage: CGImage, destination: URL) {
        let rep = NSBitmapImageRep(cgImage: cgImage)
        if let data = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.84]) {
            try? data.write(to: destination, options: .atomic)
        }
    }

    private static func writeJPEGToDisk(image: NSImage, destination: URL) {
        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let data = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.84]) else {
            return
        }
        try? data.write(to: destination, options: .atomic)
    }
}
