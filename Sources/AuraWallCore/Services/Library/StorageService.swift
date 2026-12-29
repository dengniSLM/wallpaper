import Foundation
import CryptoKit
import ImageIO
import AppKit
import CoreGraphics

// MARK: - 图像编码无损度与品质分类（用于画质对比，基于文件魔数而非盲信后缀名）

public enum ImageEncodingQuality: Codable, Equatable, Sendable {
    case lossless(formatName: String)    // PNG, 无损 WebP (VP8L), TIFF, BMP
    case lossyModern(formatName: String) // HEIC/HEIF, 有损高效率 WebP
    case lossyLegacy(formatName: String) // JPEG (存在 DCT 块效应与色度抽样有损压缩)
    case unknown

    public var isLossless: Bool {
        if case .lossless = self { return true }
        return false
    }

    public var isLossy: Bool {
        switch self {
        case .lossyModern, .lossyLegacy: return true
        case .lossless, .unknown: return false
        }
    }

    /// 编码世代画质权重（真无损 > 现代高效有损 > 传统有损 > 未知）
    public var qualityRankWeight: Int {
        switch self {
        case .lossless: return 3
        case .lossyModern: return 2
        case .lossyLegacy: return 1
        case .unknown: return 0
        }
    }

    public var badgeLabel: String {
        switch self {
        case .lossless(let fmt): return "无损 \(fmt)"
        case .lossyModern(let fmt): return fmt
        case .lossyLegacy(let fmt): return "有损 \(fmt)"
        case .unknown: return "未知编码"
        }
    }
}

// MARK: - 「全网搜原图」原位覆盖无损撤回备份快照

/// 原位覆盖前的完整本地原图备份与全量元数据回滚快照（支持跨弹窗关闭、跨重启与连续覆盖多步撤回）
public struct OriginalOverwriteUndoSnapshot: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let wallpaperId: UUID
    public let createdAt: Date
    public let overwrittenByTitle: String
    public let backupFileName: String
    public let replacedFilePath: String

    // 覆盖前本地文件、指纹与存储归属
    public let previousTitle: String
    public let previousFilePath: String
    public let previousFileHash: String
    public let previousContentHash: String?
    public let previousFileSizeBytes: Int64
    public let previousStorageTypeRaw: String
    public let previousSourceFolderId: UUID?
    public let previousEncodingBadge: String

    // 覆盖前尺寸、比例与色彩基因
    public let previousPixelWidth: Int
    public let previousPixelHeight: Int
    public let previousAspectCategoryRaw: String
    public let previousResolutionTierRaw: String
    public let previousPrimaryHex: String
    public let previousPaletteHexList: [String]
    public let previousStandardColorRaw: String
    public let previousBrightnessRaw: String
    public let previousWarmthRaw: String

    // 覆盖前题材、标签与原站溯源元数据
    public let previousStyleCategoryRaw: String
    public let previousTags: [WallpaperTagEntry]
    public let previousIsAnalyzed: Bool
    public let previousSourcePlatformRaw: String
    public let previousSourcePageUrl: String?
    public let previousOriginalImageUrl: String?
    public let previousOriginalTitle: String?
    public let previousAuthorName: String?
    public let previousAuthorId: String?
    public let previousArtworkId: String?
    public let previousMetadataFetched: Bool

    public init(
        id: UUID = UUID(),
        wallpaperId: UUID,
        createdAt: Date = Date(),
        overwrittenByTitle: String,
        backupFileName: String,
        replacedFilePath: String,
        previousTitle: String,
        previousFilePath: String,
        previousFileHash: String,
        previousContentHash: String?,
        previousFileSizeBytes: Int64,
        previousStorageTypeRaw: String,
        previousSourceFolderId: UUID?,
        previousEncodingBadge: String,
        previousPixelWidth: Int,
        previousPixelHeight: Int,
        previousAspectCategoryRaw: String,
        previousResolutionTierRaw: String,
        previousPrimaryHex: String,
        previousPaletteHexList: [String],
        previousStandardColorRaw: String,
        previousBrightnessRaw: String,
        previousWarmthRaw: String,
        previousStyleCategoryRaw: String,
        previousTags: [WallpaperTagEntry],
        previousIsAnalyzed: Bool,
        previousSourcePlatformRaw: String,
        previousSourcePageUrl: String?,
        previousOriginalImageUrl: String?,
        previousOriginalTitle: String?,
        previousAuthorName: String?,
        previousAuthorId: String?,
        previousArtworkId: String?,
        previousMetadataFetched: Bool
    ) {
        self.id = id
        self.wallpaperId = wallpaperId
        self.createdAt = createdAt
        self.overwrittenByTitle = overwrittenByTitle
        self.backupFileName = backupFileName
        self.replacedFilePath = replacedFilePath
        self.previousTitle = previousTitle
        self.previousFilePath = previousFilePath
        self.previousFileHash = previousFileHash
        self.previousContentHash = previousContentHash
        self.previousFileSizeBytes = previousFileSizeBytes
        self.previousStorageTypeRaw = previousStorageTypeRaw
        self.previousSourceFolderId = previousSourceFolderId
        self.previousEncodingBadge = previousEncodingBadge
        self.previousPixelWidth = previousPixelWidth
        self.previousPixelHeight = previousPixelHeight
        self.previousAspectCategoryRaw = previousAspectCategoryRaw
        self.previousResolutionTierRaw = previousResolutionTierRaw
        self.previousPrimaryHex = previousPrimaryHex
        self.previousPaletteHexList = previousPaletteHexList
        self.previousStandardColorRaw = previousStandardColorRaw
        self.previousBrightnessRaw = previousBrightnessRaw
        self.previousWarmthRaw = previousWarmthRaw
        self.previousStyleCategoryRaw = previousStyleCategoryRaw
        self.previousTags = previousTags
        self.previousIsAnalyzed = previousIsAnalyzed
        self.previousSourcePlatformRaw = previousSourcePlatformRaw
        self.previousSourcePageUrl = previousSourcePageUrl
        self.previousOriginalImageUrl = previousOriginalImageUrl
        self.previousOriginalTitle = previousOriginalTitle
        self.previousAuthorName = previousAuthorName
        self.previousAuthorId = previousAuthorId
        self.previousArtworkId = previousArtworkId
        self.previousMetadataFetched = previousMetadataFetched
    }

    public var previousDisplayFileName: String {
        let name = URL(fileURLWithPath: previousFilePath).lastPathComponent
        return name.isEmpty ? previousTitle : name
    }

    public var previousDisplayTitle: String {
        if let orig = previousOriginalTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !orig.isEmpty {
            return orig
        }
        return previousTitle
    }

    public var formattedPreviousDimensions: String {
        "\(previousPixelWidth) × \(previousPixelHeight)"
    }

    public var formattedPreviousFileSize: String {
        ByteCountFormatter.string(fromByteCount: previousFileSizeBytes, countStyle: .file)
    }
}

// MARK: - 混合存储与文件操作服务

public final class StorageService: Sendable {
    public static let shared = StorageService()

    /// 支持的静态高清壁纸文件扩展名
    public static let supportedExtensions: Set<String> = [
        "jpg", "jpeg", "png", "webp", "heic", "heif", "tiff", "tif", "bmp"
    ]

    private static let customManagedPathKey = "AuraWall.CustomManagedLibraryPath"

    private init() {}

    // MARK: - 目录管理

    /// 应用数据支持目录 ~/Library/Application Support/AuraWall
    public var appSupportDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = base.appendingPathComponent("AuraWall", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// 托管壁纸图库根目录（默认 ~/Pictures/AuraWall Library，支持用户在设置中自定义）
    public var managedLibraryDirectory: URL {
        if let customPath = UserDefaults.standard.string(forKey: Self.customManagedPathKey),
           !customPath.isEmpty {
            let customURL = URL(fileURLWithPath: customPath, isDirectory: true)
            try? FileManager.default.createDirectory(at: customURL, withIntermediateDirectories: true)
            return customURL
        }
        let pictures = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first!
        let dir = pictures.appendingPathComponent("AuraWall Library", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// 更新自定义托管图库目录
    public func setCustomManagedLibraryDirectory(_ url: URL?) {
        if let url = url {
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            UserDefaults.standard.set(url.path, forKey: Self.customManagedPathKey)
        } else {
            UserDefaults.standard.removeObject(forKey: Self.customManagedPathKey)
        }
    }

    /// 缩略图磁盘缓存目录 ~/Library/Caches/AuraWall/Thumbnails
    public var thumbnailCacheDirectory: URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        let dir = caches
            .appendingPathComponent("AuraWall", isDirectory: true)
            .appendingPathComponent("Thumbnails", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// 全网搜原图结果磁盘缓存目录 ~/Library/Caches/AuraWall/OriginalSearch
    public var originalSearchCacheDirectory: URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        let dir = caches
            .appendingPathComponent("AuraWall", isDirectory: true)
            .appendingPathComponent("OriginalSearch", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// 灵感推荐持久化目录（存放每日特辑快照与推荐偏好反馈）~/Library/Application Support/AuraWall/Recommendations
    public var recommendationsDirectory: URL {
        let dir = appSupportDirectory.appendingPathComponent("Recommendations", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// 原位覆盖原图撤回安全备份目录（独立于 Caches，防止清理缩略图缓存时误删未过期的原图撤回备份）~/Library/Application Support/AuraWall/OverwriteBackups
    public var overwriteBackupDirectory: URL {
        let dir = appSupportDirectory.appendingPathComponent("OverwriteBackups", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// 零污染「桌面一键试映」临时原图缓存目录 ~/Library/Caches/AuraWall/TrialPreview
    public var trialPreviewCacheDirectory: URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        let dir = caches
            .appendingPathComponent("AuraWall", isDirectory: true)
            .appendingPathComponent("TrialPreview", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// 自动清理超过指定小时数的桌面试映临时图片文件（默认保留 36 小时）
    public func cleanupStaleTrialPreviewFiles(maxAgeHours: Double = 36, excluding activeURL: URL? = nil) {
        let dir = trialPreviewCacheDirectory
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        let cutoff = Date().addingTimeInterval(-maxAgeHours * 3600)
        let excludedStd = activeURL?.resolvingSymlinksInPath().standardizedFileURL
        for file in files {
            if let excludedStd, file.resolvingSymlinksInPath().standardizedFileURL == excludedStd {
                continue
            }
            let modDate = (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            if modDate < cutoff {
                try? fm.removeItem(at: file)
            }
        }
    }

    /// 独立运行 .app 时导出的包外浏览器扩展固定目录 ~/Library/Application Support/AuraWall/BrowserExtension
    public var exportedBrowserExtensionDirectory: URL {
        appSupportDirectory.appendingPathComponent("BrowserExtension", isDirectory: true)
    }

    /// 判断给定路径是否位于 macOS .app 封闭应用包内部（Finder 与 NSOpenPanel 无法直接展开选择包内子目录）
    public static func isInsideApplicationBundle(_ url: URL) -> Bool {
        url.standardizedFileURL.pathComponents.contains { $0.lowercased().hasSuffix(".app") }
    }

    /// 解析或导出可供 Finder 直接展开定位及 Chromium「加载已解压的扩展程序」读取的包外插件目录
    public func prepareAccessibleBrowserExtensionDirectory(
        bundleURL: URL = Bundle.main.bundleURL,
        resourceURL: URL? = Bundle.main.resourceURL,
        currentDirectoryPath: String = FileManager.default.currentDirectoryPath,
        exportDestination: URL? = nil
    ) -> URL? {
        let fm = FileManager.default

        // 1. 开发态优先定位工程根目录下的真实普通文件夹 extension/（兼容旧命名 BrowserExtension/，确保不在 .app 包内部）
        let baseRoot = URL(fileURLWithPath: currentDirectoryPath, isDirectory: true)
        var externalCandidates: [URL] = [
            baseRoot.appendingPathComponent("extension", isDirectory: true),
            baseRoot.appendingPathComponent("BrowserExtension", isDirectory: true)
        ]
        var cursor = bundleURL.standardizedFileURL
        for _ in 0..<5 {
            cursor.deleteLastPathComponent()
            if cursor.path.isEmpty || cursor.path == "/" { break }
            externalCandidates.append(cursor.appendingPathComponent("extension", isDirectory: true))
            externalCandidates.append(cursor.appendingPathComponent("BrowserExtension", isDirectory: true))
        }

        for candidate in externalCandidates where !Self.isInsideApplicationBundle(candidate) {
            let manifestPath = candidate.appendingPathComponent("manifest.json").path
            if fm.fileExists(atPath: manifestPath) {
                return candidate.standardizedFileURL
            }
        }

        // 2. 独立运行 .app 应用包时，将包内 Resources/BrowserExtension 增量同步至包外普通目录（保留 Chrome 生成的 _metadata）
        let bundledCandidates: [URL] = [
            resourceURL?.appendingPathComponent("BrowserExtension", isDirectory: true),
            bundleURL.appendingPathComponent("Contents/Resources/BrowserExtension", isDirectory: true)
        ].compactMap { $0 }

        let destination = (exportDestination ?? exportedBrowserExtensionDirectory).standardizedFileURL
        if let bundledSource = bundledCandidates.first(where: {
            fm.fileExists(atPath: $0.appendingPathComponent("manifest.json").path)
        }) {
            do {
                try fm.createDirectory(at: destination, withIntermediateDirectories: true)
                let sourceEntries = try fm.contentsOfDirectory(at: bundledSource, includingPropertiesForKeys: nil)
                var syncedNames = Set<String>()

                for srcItem in sourceEntries {
                    let name = srcItem.lastPathComponent
                    if name == ".DS_Store" || name == "_metadata" { continue }
                    syncedNames.insert(name)
                    let dstItem = destination.appendingPathComponent(name)
                    if fm.fileExists(atPath: dstItem.path) {
                        try fm.removeItem(at: dstItem)
                    }
                    try fm.copyItem(at: srcItem, to: dstItem)
                }

                // 清理包外目录中已废弃的旧文件，但保留浏览器扩展运行时生成的 _metadata 目录以防破坏已安装状态
                if let existingDstEntries = try? fm.contentsOfDirectory(at: destination, includingPropertiesForKeys: nil) {
                    for dstItem in existingDstEntries {
                        let name = dstItem.lastPathComponent
                        if name == "_metadata" || name == ".DS_Store" { continue }
                        if !syncedNames.contains(name) {
                            try? fm.removeItem(at: dstItem)
                        }
                    }
                }
                return destination
            } catch {
                // 若同步异常但目标位置已有先前导出的有效扩展，仍可回退使用
            }
        }

        if fm.fileExists(atPath: destination.appendingPathComponent("manifest.json").path) {
            return destination
        }
        return nil
    }

    // MARK: - 文件校验与极速哈希

    /// 判断 URL 是否为受支持的本地已就绪图像文件（自动跳过 OneDrive/iCloud 仅云端未下载的 SF_DATALESS 占位符，避免卡死 IO）
    public func isSupportedImageFile(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        guard Self.supportedExtensions.contains(ext) else { return false }
        let name = url.lastPathComponent
        guard !name.hasPrefix(".") else { return false }

        var st = stat()
        guard lstat(url.path, &st) == 0 else { return false }
        // 必须是常规文件
        guard (st.st_mode & S_IFMT) == S_IFREG else { return false }
        // 跳过 macOS CloudStorage 仅在线未下载占位文件 (SF_DATALESS = 0x40000000)
        if (st.st_flags & 0x40000000) != 0 {
            return false
        }
        return st.st_size > 256
    }

    /// 针对外部绑定监听目录的极速元数据指纹（基于规范路径 + 文件字节数 + 修改时间纳秒，无需重读 4GB 磁盘即可 0.01ms 完成指纹计算）
    public func computeExternalReferenceFingerprint(for url: URL) -> (fingerprint: String, fileSize: Int64)? {
        var st = stat()
        guard stat(url.path, &st) == 0 else { return nil }
        let size = Int64(st.st_size)
        let mtimeSec = st.st_mtimespec.tv_sec
        let mtimeNsec = st.st_mtimespec.tv_nsec
        let raw = "ext:\(url.standardizedFileURL.path)|\(size)|\(mtimeSec).\(mtimeNsec)"
        let digest = SHA256.hash(data: Data(raw.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return (hex, size)
    }

    /// 多平台本地文件名与系统元数据智能推断结果
    public struct InferredPlatformMeta: Equatable, Sendable {
        public let platform: WallpaperSourcePlatform
        public let artworkId: String
        public let pageUrl: String
        public let extractedOriginalTitle: String?
        public let inlineTags: [String]
        public let extractedAuthorName: String?
        public let extractedMD5: String?

        public init(
            platform: WallpaperSourcePlatform,
            artworkId: String,
            pageUrl: String,
            extractedOriginalTitle: String? = nil,
            inlineTags: [String] = [],
            extractedAuthorName: String? = nil,
            extractedMD5: String? = nil
        ) {
            self.platform = platform
            self.artworkId = artworkId
            self.pageUrl = pageUrl
            self.extractedOriginalTitle = extractedOriginalTitle
            self.inlineTags = inlineTags
            self.extractedAuthorName = extractedAuthorName
            self.extractedMD5 = extractedMD5
        }
    }

    /// 从本地文件名智能推断 Pixiv / Wallhaven / Konachan / Yande.re / Danbooru / Zerochan / Unsplash / Pexels 作品 ID、原始标题、作者、MD5 与溯源网址
    public static func inferPlatformMetadataFromFilename(_ filenameWithoutExt: String) -> InferredPlatformMeta? {
        var trimmed = filenameWithoutExt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // 自动剥离尾部常见图像文件扩展名（兼容调用方直接传入含 .jpg/.png/.webp 的 localFileName）
        if let dotRange = trimmed.range(of: ".", options: .backwards) {
            let extCandidate = String(trimmed[dotRange.upperBound...]).lowercased()
            let knownImageExts: Set<String> = [
                "jpg", "jpeg", "png", "webp", "heic", "heif", "gif", "bmp", "tiff", "tif", "avif", "jxl"
            ]
            if supportedExtensions.contains(extCandidate) || knownImageExts.contains(extCandidate) {
                let stemPart = String(trimmed[..<dotRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !stemPart.isEmpty {
                    trimmed = stemPart
                }
            }
        }

        // 1. Wallhaven 标准与简写命名格式: "wallhaven-5779j8" / "wh-5779j8"
        if let regex = try? NSRegularExpression(pattern: #"(?:wallhaven|^wh)[-_]([a-z0-9]{6})(?:$|[-_\s])"#, options: .caseInsensitive),
           let m = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
           let r = Range(m.range(at: 1), in: trimmed) {
            let whId = String(trimmed[r]).lowercased()
            return InferredPlatformMeta(
                platform: .wallhaven,
                artworkId: whId,
                pageUrl: "https://wallhaven.cc/w/\(whId)"
            )
        }

        // 2. Konachan / Yande.re 标准命名格式: "Konachan.com - 314632 tag1 tag2..." 或 "yande.re 665701 tag1 tag2..."
        if let regex = try? NSRegularExpression(pattern: #"^(konachan\.(?:com|net)|yande\.re)\s*[-_]?\s*(\d+)(?:\s+(.*))?$"#, options: .caseInsensitive),
           let m = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
           let hostR = Range(m.range(at: 1), in: trimmed),
           let idR = Range(m.range(at: 2), in: trimmed) {
            let host = String(trimmed[hostR]).lowercased()
            let postId = String(trimmed[idR])
            var inlineTags: [String] = []
            if m.range(at: 3).location != NSNotFound, let tagsR = Range(m.range(at: 3), in: trimmed) {
                inlineTags = String(trimmed[tagsR])
                    .split(separator: " ")
                    .prefix(12)
                    .map { String($0).replacingOccurrences(of: "_", with: " ") }
            }
            return InferredPlatformMeta(
                platform: .konachan,
                artworkId: postId,
                pageUrl: "https://\(host)/post/show/\(postId)",
                extractedOriginalTitle: "\(host == "yande.re" ? "Yande.re" : "Konachan") #\(postId)",
                inlineTags: inlineTags
            )
        }

        // 3. Danbooru 原生下载格式: "__frieren_sousou_no_frieren_drawn_by_artist__a1b2c3d4e5f60123456789abcdef0123"
        if let regex = try? NSRegularExpression(pattern: #"^__(.+?)_drawn_by_(.+?)__([0-9a-f]{32})(?:_.+)?$"#, options: .caseInsensitive),
           let m = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
           let subjR = Range(m.range(at: 1), in: trimmed),
           let artistR = Range(m.range(at: 2), in: trimmed),
           let md5R = Range(m.range(at: 3), in: trimmed) {
            let rawSubject = String(trimmed[subjR]).replacingOccurrences(of: "_", with: " ").trimmingCharacters(in: .whitespaces)
            let rawArtist = String(trimmed[artistR])
                .replacingOccurrences(of: "_and_", with: ", ")
                .replacingOccurrences(of: "_", with: " ")
                .trimmingCharacters(in: .whitespaces)
            let md5 = String(trimmed[md5R]).lowercased()
            let subjectTokens = rawSubject
                .components(separatedBy: " and ")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty && $0.lowercased() != "more" }
            return InferredPlatformMeta(
                platform: .web,
                artworkId: "md5:\(md5)",
                pageUrl: "https://danbooru.donmai.us/posts?tags=md5:\(md5)",
                extractedOriginalTitle: rawSubject.isEmpty ? nil : rawSubject.capitalized,
                inlineTags: Array(subjectTokens.prefix(8)),
                extractedAuthorName: rawArtist.isEmpty ? nil : rawArtist,
                extractedMD5: md5
            )
        }

        // 4. Booru / Gelbooru / Safebooru 纯 32 位十六进制 MD5 文件名 (含 sample_ 前缀)
        if let regex = try? NSRegularExpression(pattern: #"^(?:sample[_-])?([0-9a-f]{32})$"#, options: .caseInsensitive),
           let m = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
           let md5R = Range(m.range(at: 1), in: trimmed) {
            let md5 = String(trimmed[md5R]).lowercased()
            return InferredPlatformMeta(
                platform: .web,
                artworkId: "md5:\(md5)",
                pageUrl: "https://danbooru.donmai.us/posts?tags=md5:\(md5)",
                extractedMD5: md5
            )
        }

        // 5. Zerochan 官方原图命名格式: "Character.Name.full.4012345" 或 "Zerochan.4012345"
        if let regex = try? NSRegularExpression(pattern: #"^(?:(.+?)\.full|zerochan)\.(\d{5,9})$"#, options: .caseInsensitive),
           let m = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
           let idR = Range(m.range(at: 2), in: trimmed) {
            let zcId = String(trimmed[idR])
            var cleanTitle: String? = nil
            if m.range(at: 1).location != NSNotFound, let tr = Range(m.range(at: 1), in: trimmed) {
                let candidate = String(trimmed[tr]).replacingOccurrences(of: ".", with: " ").trimmingCharacters(in: .whitespaces)
                if !candidate.isEmpty { cleanTitle = candidate }
            }
            return InferredPlatformMeta(
                platform: .web,
                artworkId: zcId,
                pageUrl: "https://www.zerochan.net/\(zcId)",
                extractedOriginalTitle: cleanTitle
            )
        }

        // 6. Unsplash 官方下载格式: "marek-piwnicki-G_4p9x2aBcD-unsplash"
        if let regex = try? NSRegularExpression(pattern: #"^([a-z0-9-]+)-([A-Za-z0-9_-]{11})-unsplash$"#),
           let m = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
           let authorR = Range(m.range(at: 1), in: trimmed),
           let idR = Range(m.range(at: 2), in: trimmed) {
            let authorSlug = String(trimmed[authorR])
            let photoId = String(trimmed[idR])
            let readableAuthor = authorSlug.replacingOccurrences(of: "-", with: " ").capitalized
            return InferredPlatformMeta(
                platform: .unsplash,
                artworkId: "",
                pageUrl: "https://unsplash.com/photos/\(photoId)",
                extractedOriginalTitle: "Unsplash · \(readableAuthor) (#\(photoId))",
                inlineTags: ["Unsplash", "摄影"],
                extractedAuthorName: readableAuthor.isEmpty ? nil : readableAuthor
            )
        }

        // 7. Pexels 官方下载格式: "pexels-eberhard-grossgasteiger-1366919"
        if let regex = try? NSRegularExpression(pattern: #"^pexels-(?:([a-z0-9-]+)-)?(\d{5,10})$"#, options: .caseInsensitive),
           let m = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
           let idR = Range(m.range(at: 2), in: trimmed) {
            let photoId = String(trimmed[idR])
            var readableAuthor: String? = nil
            if m.range(at: 1).location != NSNotFound, let ar = Range(m.range(at: 1), in: trimmed) {
                let candidate = String(trimmed[ar]).replacingOccurrences(of: "-", with: " ").capitalized
                if !candidate.isEmpty { readableAuthor = candidate }
            }
            return InferredPlatformMeta(
                platform: .web,
                artworkId: "",
                pageUrl: "https://www.pexels.com/photo/\(photoId)/",
                extractedOriginalTitle: readableAuthor.map { "Pexels · \($0) (#\(photoId))" } ?? "Pexels #\(photoId)",
                inlineTags: ["Pexels", "摄影"],
                extractedAuthorName: readableAuthor
            )
        }

        // 8. Pixiv 采集器经典格式: "[画师UID]作品原标题-作品ID" (例如 "[2527]【C91】新刊表紙-60514264")
        if let regex = try? NSRegularExpression(pattern: #"^\[\d+\](.+?)[-_](\d{6,10})(?:_p\d+)?$"#, options: .caseInsensitive),
           let m = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
           let titleR = Range(m.range(at: 1), in: trimmed),
           let idR = Range(m.range(at: 2), in: trimmed) {
            let origTitle = String(trimmed[titleR]).trimmingCharacters(in: .whitespacesAndNewlines)
            let artId = String(trimmed[idR])
            return InferredPlatformMeta(
                platform: .pixiv,
                artworkId: artId,
                pageUrl: "https://www.pixiv.net/artworks/\(artId)",
                extractedOriginalTitle: origTitle.isEmpty ? nil : origTitle
            )
        }

        // 9. Pixiv 标准、移动端 App 保存与第三方采集格式:
        //    "70695030_p0" / "illust_108456789_20230601_123000" / "pixiv_81540026" / "pid-81540026" / "108456789" / "...-65608316"
        let lowerTrimmed = trimmed.lowercased()
        let nonPixivCameraPrefixes = ["img_", "dsc_", "pxl_", "mvimg_", "screenshot", "screen shot", "mmexport", "wx_camera", "微信图片"]
        let isLikelyCameraTimestamp = nonPixivCameraPrefixes.contains { lowerTrimmed.hasPrefix($0) }

        let explicitPixivPatterns = [
            #"^(\d{6,10})_p\d+"#,
            #"^illust_(\d{6,10})(?:_\d{6,8}_\d{4,6})?"#,
            #"illust_id[=_](\d{6,10})"#,
            #"\[pixiv\].*?(\d{6,10})"#,
            #"(?:^|[^a-z0-9])(?:pixiv|pid)[-_=\s]+(\d{6,10})"#
        ]
        for pat in explicitPixivPatterns {
            if let regex = try? NSRegularExpression(pattern: pat, options: .caseInsensitive),
               let m = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
               let r = Range(m.range(at: 1), in: trimmed) {
                let artId = String(trimmed[r])
                return InferredPlatformMeta(
                    platform: .pixiv,
                    artworkId: artId,
                    pageUrl: "https://www.pixiv.net/artworks/\(artId)"
                )
            }
        }

        if !isLikelyCameraTimestamp {
            let genericPixivPatterns = [
                #"^(\d{8,9})(?:[-_]\d{1,2})?$"#,
                #"[-_](\d{7,10})(?:_p\d+)?$"#
            ]
            for pat in genericPixivPatterns {
                if let regex = try? NSRegularExpression(pattern: pat, options: .caseInsensitive),
                   let m = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
                   let r = Range(m.range(at: 1), in: trimmed) {
                    let artId = String(trimmed[r])
                    // 过滤掉明显是日期的数字串（如 20200625 / 20261226）
                    if artId.count == 8 && (artId.hasPrefix("201") || artId.hasPrefix("202")) && !trimmed.contains("_p") && !trimmed.hasPrefix("[") {
                        continue
                    }
                    return InferredPlatformMeta(
                        platform: .pixiv,
                        artworkId: artId,
                        pageUrl: "https://www.pixiv.net/artworks/\(artId)"
                    )
                }
            }
        }

        return nil
    }

    /// 从单个外部 URL（如 macOS 下载扩展属性 kMDItemWhereFroms 或 EXIF 内嵌链接）静态推断平台元数据
    public static func inferPlatformMetadata(fromURL url: URL) -> InferredPlatformMeta? {
        let abs = url.absoluteString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let host = url.host?.lowercased(), !host.isEmpty else { return nil }

        // 1. Pixiv 网页或 pximg CDN
        if host.contains("pixiv.net") || host.contains("pximg.net") {
            let pxPatterns = [#"artworks/(\d{5,12})"#, #"illust_id=(\d{5,12})"#, #"/(\d{5,12})_p\d+"#]
            for pat in pxPatterns {
                if let regex = try? NSRegularExpression(pattern: pat, options: .caseInsensitive),
                   let m = regex.firstMatch(in: abs, range: NSRange(abs.startIndex..., in: abs)),
                   let r = Range(m.range(at: 1), in: abs) {
                    let pxId = String(abs[r])
                    return InferredPlatformMeta(
                        platform: .pixiv,
                        artworkId: pxId,
                        pageUrl: "https://www.pixiv.net/artworks/\(pxId)"
                    )
                }
            }
        }

        // 2. Wallhaven 详情页或原图 CDN
        if host.contains("wallhaven.cc"),
           let whId = SiteURLParser.extractWallhavenId(from: abs) {
            return InferredPlatformMeta(
                platform: .wallhaven,
                artworkId: whId,
                pageUrl: "https://wallhaven.cc/w/\(whId)"
            )
        }

        // 3. Konachan / Yande.re
        if host.contains("konachan.") || host.contains("yande.re") {
            let cleanHost = host.contains("yande.re") ? "yande.re" : (host.contains("konachan.net") ? "konachan.net" : "konachan.com")
            if let regex = try? NSRegularExpression(pattern: #"/post/show/(\d+)"#, options: .caseInsensitive),
               let m = regex.firstMatch(in: abs, range: NSRange(abs.startIndex..., in: abs)),
               let r = Range(m.range(at: 1), in: abs) {
                let postId = String(abs[r])
                return InferredPlatformMeta(
                    platform: .konachan,
                    artworkId: postId,
                    pageUrl: "https://\(cleanHost)/post/show/\(postId)"
                )
            }
        }

        // 4. Danbooru (帖子链接或 CDN 路径中的 32 位 MD5)
        if host.contains("donmai.us") {
            if let regex = try? NSRegularExpression(pattern: #"/post(?:s|/show)/(\d+)"#, options: .caseInsensitive),
               let m = regex.firstMatch(in: abs, range: NSRange(abs.startIndex..., in: abs)),
               let r = Range(m.range(at: 1), in: abs) {
                let postId = String(abs[r])
                return InferredPlatformMeta(
                    platform: .web,
                    artworkId: postId,
                    pageUrl: "https://danbooru.donmai.us/posts/\(postId)"
                )
            }
            if let regex = try? NSRegularExpression(pattern: #"(?:__|/)([0-9a-f]{32})\."#, options: .caseInsensitive),
               let m = regex.firstMatch(in: abs, range: NSRange(abs.startIndex..., in: abs)),
               let r = Range(m.range(at: 1), in: abs) {
                let md5 = String(abs[r]).lowercased()
                return InferredPlatformMeta(
                    platform: .web,
                    artworkId: "md5:\(md5)",
                    pageUrl: "https://danbooru.donmai.us/posts?tags=md5:\(md5)",
                    extractedMD5: md5
                )
            }
        }

        // 5. Zerochan
        if host.contains("zerochan.net"),
           let regex = try? NSRegularExpression(pattern: #"zerochan\.net/(?:full/)?(\d{5,10})"#, options: .caseInsensitive),
           let m = regex.firstMatch(in: abs, range: NSRange(abs.startIndex..., in: abs)),
           let r = Range(m.range(at: 1), in: abs) {
            let zcId = String(abs[r])
            return InferredPlatformMeta(
                platform: .web,
                artworkId: zcId,
                pageUrl: "https://www.zerochan.net/\(zcId)"
            )
        }

        // 6. Unsplash
        if host.contains("unsplash.com"),
           let regex = try? NSRegularExpression(pattern: #"unsplash\.com/photos/(?:[a-z0-9-]+-)?([A-Za-z0-9_-]{11})(?:$|[/?#])"#),
           let m = regex.firstMatch(in: abs, range: NSRange(abs.startIndex..., in: abs)),
           let r = Range(m.range(at: 1), in: abs) {
            let photoId = String(abs[r])
            return InferredPlatformMeta(
                platform: .unsplash,
                artworkId: "",
                pageUrl: "https://unsplash.com/photos/\(photoId)",
                inlineTags: ["Unsplash", "摄影"]
            )
        }

        // 7. X / Twitter 推文出处页
        if (host == "x.com" || host.hasSuffix(".x.com") || host == "twitter.com" || host.hasSuffix(".twitter.com")),
           let regex = try? NSRegularExpression(pattern: #"(?:twitter|x)\.com/([A-Za-z0-9_]{1,30})/status/(\d{10,24})"#, options: .caseInsensitive),
           let m = regex.firstMatch(in: abs, range: NSRange(abs.startIndex..., in: abs)),
           let userR = Range(m.range(at: 1), in: abs),
           let idR = Range(m.range(at: 2), in: abs) {
            let handle = String(abs[userR])
            let tweetId = String(abs[idR])
            return InferredPlatformMeta(
                platform: .web,
                artworkId: "",
                pageUrl: "https://x.com/\(handle)/status/\(tweetId)",
                extractedAuthorName: "@\(handle)"
            )
        }

        return nil
    }

    /// 综合本地文件名、macOS 浏览器下载扩展属性 (kMDItemWhereFroms) 与图像内嵌元数据推断出处（纯本地 < 0.4ms，零网络请求）
    public static func inferPlatformMetadata(forFileURL fileURL: URL) -> InferredPlatformMeta? {
        let stem = fileURL.deletingPathExtension().lastPathComponent
        if let byName = inferPlatformMetadataFromFilename(stem) {
            return byName
        }
        let embeddedURLs = extractEmbeddedProvenanceURLs(at: fileURL)
        // 优先匹配网页出处 URL（kMDItemWhereFroms 第 2 项通常为所在详情页，信息比纯图片 CDN 更完整）
        for u in embeddedURLs.reversed() {
            if let byURL = inferPlatformMetadata(fromURL: u) {
                return byURL
            }
        }
        return nil
    }

    /// 提取 macOS 文件系统下载溯源扩展属性 (com.apple.metadata:kMDItemWhereFroms) 及图片 EXIF/IPTC/PNG/TIFF 内嵌 URL（零像素解码）
    public static func extractEmbeddedProvenanceURLs(at fileURL: URL) -> [URL] {
        var collected: [URL] = []
        var seen = Set<String>()

        func appendIfValid(_ raw: String) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed.count < 2048,
                  let url = URL(string: trimmed),
                  let scheme = url.scheme?.lowercased(),
                  (scheme == "http" || scheme == "https"),
                  let host = url.host?.lowercased(),
                  host.contains(".") else { return }
            let key = url.absoluteString
            if !seen.contains(key) {
                seen.insert(key)
                collected.append(url)
            }
        }

        // 1. 读取 macOS 浏览器保存文件时自动写入的 com.apple.metadata:kMDItemWhereFroms 扩展属性
        let attrName = "com.apple.metadata:kMDItemWhereFroms"
        let path = fileURL.path
        let size = getxattr(path, attrName, nil, 0, 0, 0)
        if size > 0 && size <= 65_536 {
            var buffer = Data(count: size)
            let readBytes = buffer.withUnsafeMutableBytes { ptr -> Int in
                guard let base = ptr.baseAddress else { return -1 }
                return getxattr(path, attrName, base, size, 0, 0)
            }
            if readBytes > 0 {
                if let strings = (try? PropertyListSerialization.propertyList(from: buffer.prefix(readBytes), options: [], format: nil)) as? [String] {
                    for s in strings {
                        appendIfValid(s)
                    }
                }
            }
        }

        // 2. 零解码读取 CGImageSource 属性字典中的 TIFF / Exif / PNG / IPTC 文本链接
        let opts: [CFString: Any] = [kCGImageSourceShouldCache: false]
        if let src = CGImageSourceCreateWithURL(fileURL as CFURL, opts as CFDictionary),
           let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] {
            var candidateTexts: [String] = []
            if let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
                for key in [kCGImagePropertyTIFFImageDescription, kCGImagePropertyTIFFArtist, kCGImagePropertyTIFFCopyright, kCGImagePropertyTIFFSoftware] {
                    if let str = tiff[key] as? String, str.contains("http") { candidateTexts.append(str) }
                }
            }
            if let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any],
               let comment = exif[kCGImagePropertyExifUserComment] as? String, comment.contains("http") {
                candidateTexts.append(comment)
            }
            if let png = props[kCGImagePropertyPNGDictionary] as? [CFString: Any] {
                for key in [kCGImagePropertyPNGDescription, kCGImagePropertyPNGComment, kCGImagePropertyPNGAuthor, kCGImagePropertyPNGTitle, kCGImagePropertyPNGCopyright] {
                    if let str = png[key] as? String, str.contains("http") { candidateTexts.append(str) }
                }
            }
            if let iptc = props[kCGImagePropertyIPTCDictionary] as? [CFString: Any] {
                for key in [kCGImagePropertyIPTCCaptionAbstract, kCGImagePropertyIPTCCredit, kCGImagePropertyIPTCSource, kCGImagePropertyIPTCCopyrightNotice] {
                    if let str = iptc[key] as? String, str.contains("http") { candidateTexts.append(str) }
                }
            }

            if !candidateTexts.isEmpty,
               let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) {
                for text in candidateTexts {
                    let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
                    for match in detector.matches(in: text, options: [], range: nsRange) {
                        if let u = match.url {
                            appendIfValid(u.absoluteString)
                        }
                    }
                }
            }
        }

        return collected
    }

    /// 计算本地图像文件的全量精确 32 位十六进制 MD5（用于 Danbooru / Yande.re / Konachan 100% 零误差原图哈希直查）
    public static func computeExactFileMD5(at fileURL: URL, maxFileSizeBytes: Int64 = 45 * 1024 * 1024) -> String? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
              let size = (attrs[.size] as? NSNumber)?.int64Value,
              size > 0, size <= maxFileSizeBytes,
              let data = try? Data(contentsOf: fileURL, options: .mappedIfSafe) else {
            return nil
        }
        let digest = Insecure.MD5.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// 兼容旧接口
    public static func inferPixivMetadataFromFilename(_ filenameWithoutExt: String) -> (artworkId: String, pageUrl: String)? {
        guard let meta = inferPlatformMetadataFromFilename(filenameWithoutExt), meta.platform == .pixiv else {
            return nil
        }
        return (meta.artworkId, meta.pageUrl)
    }

    /// 极速文件指纹算法：≤ 4MB 全量计算 SHA-256；> 4MB 采样文件大小 + 首/中/尾各 1MB 数据块计算 SHA-256，兼顾零碰撞去重与亚毫秒级吞吐
    public func computeFastFileHash(for url: URL) throws -> (hash: String, fileSize: Int64) {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        let fileSize = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        let threshold: Int64 = 4 * 1024 * 1024
        let chunkSize = 1024 * 1024

        var hasher = SHA256()
        var sizeLE = fileSize.littleEndian
        withUnsafeBytes(of: &sizeLE) { hasher.update(bufferPointer: $0) }

        if fileSize <= threshold {
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            hasher.update(data: data)
        } else {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }

            if let head = try handle.read(upToCount: chunkSize) {
                hasher.update(data: head)
            }
            let midOffset = UInt64(max(0, fileSize / 2 - Int64(chunkSize / 2)))
            try handle.seek(toOffset: midOffset)
            if let mid = try handle.read(upToCount: chunkSize) {
                hasher.update(data: mid)
            }
            let tailOffset = UInt64(max(0, fileSize - Int64(chunkSize)))
            try handle.seek(toOffset: tailOffset)
            if let tail = try handle.read(upToCount: chunkSize) {
                hasher.update(data: tail)
            }
        }

        let digest = hasher.finalize()
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return (hex, fileSize)
    }

    /// 零像素解码读取图像精确像素宽高（自动修正 EXIF 旋转方向，耗时 < 0.2ms）
    public func readImageDimensions(at url: URL) -> (width: Int, height: Int)? {
        let options: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, options as CFDictionary),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int,
              w > 0, h > 0 else {
            return nil
        }

        // 若 EXIF Orientation 为 5, 6, 7, 8（旋转 90° 或 270°），交换宽高
        if let orientation = props[kCGImagePropertyOrientation] as? Int,
           (5...8).contains(orientation) {
            return (h, w)
        }
        return (w, h)
    }

    // MARK: - 托管文件复制与落盘

    /// 将外部散图复制到托管目录（避免重名冲突）
    public func copyToManagedLibrary(from sourceURL: URL, preferredSubfolder: String? = nil) throws -> URL {
        var targetDir = managedLibraryDirectory
        if let sub = preferredSubfolder, !sub.isEmpty {
            targetDir = targetDir.appendingPathComponent(sanitizeFilename(sub), isDirectory: true)
            try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)
        }

        let baseName = sanitizeFilename(sourceURL.deletingPathExtension().lastPathComponent)
        let ext = sourceURL.pathExtension.isEmpty ? "jpg" : sourceURL.pathExtension.lowercased()
        var candidate = targetDir.appendingPathComponent("\(baseName).\(ext)")
        var counter = 1
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = targetDir.appendingPathComponent("\(baseName)_\(counter).\(ext)")
            counter += 1
        }
        try FileManager.default.copyItem(at: sourceURL, to: candidate)
        return candidate
    }

    /// 将网络下载的图片二进制数据写入托管目录
    public func saveDownloadedDataToManagedLibrary(
        data: Data,
        suggestedName: String,
        fileExtension: String,
        platform: WallpaperSourcePlatform
    ) throws -> URL {
        let subDir = managedLibraryDirectory.appendingPathComponent(platform.displayName, isDirectory: true)
        try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)

        let cleanBase = sanitizeFilename(suggestedName.isEmpty ? "wallpaper_\(Int(Date().timeIntervalSince1970))" : suggestedName)
        let cleanExt = fileExtension.isEmpty ? Self.detectImageExtension(from: data) : fileExtension.lowercased()

        var candidate = subDir.appendingPathComponent("\(cleanBase).\(cleanExt)")
        var counter = 1
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = subDir.appendingPathComponent("\(cleanBase)_\(counter).\(cleanExt)")
            counter += 1
        }
        try data.write(to: candidate, options: .atomic)
        return candidate
    }

    /// 使用新下载的高清原图二进制数据直接原位覆盖旧壁纸文件（若格式从 .jpg 升级为无损 .png 则自动同目录更正扩展名并清理旧文件）
    public func overwriteWallpaperFile(
        existingURL: URL,
        newData: Data,
        detectedExtension: String,
        fallbackTitle: String,
        fallbackPlatform: WallpaperSourcePlatform
    ) throws -> (finalURL: URL, switchedToManaged: Bool) {
        // 先校验二进制数据确实是完整有效的图像，绝不在损坏数据时触碰用户原有图片
        let checkOpts: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let imgSrc = CGImageSourceCreateWithData(newData as CFData, checkOpts as CFDictionary),
              CGImageSourceGetCount(imgSrc) > 0,
              let props = CGImageSourceCopyPropertiesAtIndex(imgSrc, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int,
              w > 0, h > 0 else {
            throw NSError(domain: "StorageService", code: -2, userInfo: [
                NSLocalizedDescriptionKey: "下载的原图数据不完整或格式无效，已取消覆盖以保护本地原图"
            ])
        }

        let cleanExt = detectedExtension.isEmpty ? Self.detectImageExtension(from: newData) : detectedExtension.lowercased()
        let oldExt = existingURL.pathExtension.lowercased()
        let isSameExtFamily = (oldExt == cleanExt)
            || (oldExt == "jpeg" && cleanExt == "jpg")
            || (oldExt == "jpg" && cleanExt == "jpeg")
            || (oldExt == "tiff" && cleanExt == "tif")
            || (oldExt == "tif" && cleanExt == "tiff")

        let parentDir = existingURL.deletingLastPathComponent()
        let stem = existingURL.deletingPathExtension().lastPathComponent
        var candidate: URL

        if isSameExtFamily && !oldExt.isEmpty {
            candidate = existingURL
        } else {
            let cleanStem = stem.isEmpty ? sanitizeFilename(fallbackTitle) : stem
            candidate = parentDir.appendingPathComponent("\(cleanStem).\(cleanExt)")
            var counter = 1
            while FileManager.default.fileExists(atPath: candidate.path) &&
                  candidate.standardizedFileURL != existingURL.standardizedFileURL {
                let suffix = counter == 1 ? "_hd" : "_hd_\(counter)"
                candidate = parentDir.appendingPathComponent("\(cleanStem)\(suffix).\(cleanExt)")
                counter += 1
            }
        }

        do {
            try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)
            try newData.write(to: candidate, options: .atomic)
            if candidate.standardizedFileURL != existingURL.standardizedFileURL,
               FileManager.default.fileExists(atPath: existingURL.path) {
                try? FileManager.default.removeItem(at: existingURL)
            }
            return (candidate, false)
        } catch {
            // 若外部目录无写入权限，优雅回退至托管图库目录
            let managedURL = try saveDownloadedDataToManagedLibrary(
                data: newData,
                suggestedName: fallbackTitle,
                fileExtension: cleanExt,
                platform: fallbackPlatform
            )
            return (managedURL, true)
        }
    }

    /// 在执行原位覆盖前，将用户当前本地原图无损克隆备份至指定撤回目录（若备份失败则中止覆盖，100% 保护原图）
    public func backupWallpaperBeforeOverwrite(
        existingURL: URL,
        backupId: UUID,
        backupRootDirectory: URL
    ) throws -> String {
        let fm = FileManager.default
        guard fm.fileExists(atPath: existingURL.path) else {
            throw NSError(domain: "StorageService", code: -3, userInfo: [
                NSLocalizedDescriptionKey: "当前本地原图文件不存在或尚未下载到本地，无法创建安全撤回备份"
            ])
        }

        try fm.createDirectory(at: backupRootDirectory, withIntermediateDirectories: true)
        let rawExt = existingURL.pathExtension.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let resolvedExt: String = {
            if !rawExt.isEmpty { return rawExt }
            if let headerData = try? Data(contentsOf: existingURL, options: .mappedIfSafe) {
                return Self.detectImageExtension(from: headerData)
            }
            return "jpg"
        }()

        let backupFileName = "\(backupId.uuidString).\(resolvedExt)"
        let backupDestURL = backupRootDirectory.appendingPathComponent(backupFileName)
        if fm.fileExists(atPath: backupDestURL.path) {
            try? fm.removeItem(at: backupDestURL)
        }
        try fm.copyItem(at: existingURL, to: backupDestURL)

        let attrs = try fm.attributesOfItem(atPath: backupDestURL.path)
        let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        guard size > 0 else {
            try? fm.removeItem(at: backupDestURL)
            throw NSError(domain: "StorageService", code: -4, userInfo: [
                NSLocalizedDescriptionKey: "原图安全备份校验为空，已中止覆盖以保护原文件"
            ])
        }
        return backupFileName
    }

    /// 从覆盖撤回备份文件原子还原至覆盖前原路径，并按需清理覆盖产生的新后缀文件（如 .png 升级文件）
    public func restoreWallpaperFileFromBackup(
        backupURL: URL,
        targetRestoreURL: URL,
        currentOverwrittenURL: URL,
        shouldRemoveOverwrittenFileIfDifferent: Bool,
        fallbackTitle: String,
        fallbackPlatform: WallpaperSourcePlatform
    ) throws -> (finalURL: URL, switchedToManaged: Bool) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: backupURL.path) else {
            throw NSError(domain: "StorageService", code: -5, userInfo: [
                NSLocalizedDescriptionKey: "覆盖前的原图备份文件已不存在或已被系统清理，无法还原"
            ])
        }

        let backupData = try Data(contentsOf: backupURL)
        let checkOpts: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let imgSrc = CGImageSourceCreateWithData(backupData as CFData, checkOpts as CFDictionary),
              CGImageSourceGetCount(imgSrc) > 0 else {
            throw NSError(domain: "StorageService", code: -6, userInfo: [
                NSLocalizedDescriptionKey: "原图备份文件图像数据校验异常，已取消还原"
            ])
        }

        let parentDir = targetRestoreURL.deletingLastPathComponent()
        do {
            try fm.createDirectory(at: parentDir, withIntermediateDirectories: true)
            try backupData.write(to: targetRestoreURL, options: .atomic)
            if shouldRemoveOverwrittenFileIfDifferent,
               currentOverwrittenURL.standardizedFileURL != targetRestoreURL.standardizedFileURL,
               fm.fileExists(atPath: currentOverwrittenURL.path) {
                try? fm.removeItem(at: currentOverwrittenURL)
            }
            return (targetRestoreURL, false)
        } catch {
            let ext = targetRestoreURL.pathExtension.isEmpty
                ? Self.detectImageExtension(from: backupData)
                : targetRestoreURL.pathExtension.lowercased()
            let managedURL = try saveDownloadedDataToManagedLibrary(
                data: backupData,
                suggestedName: fallbackTitle,
                fileExtension: ext,
                platform: fallbackPlatform
            )
            if shouldRemoveOverwrittenFileIfDifferent,
               currentOverwrittenURL.standardizedFileURL != managedURL.standardizedFileURL,
               fm.fileExists(atPath: currentOverwrittenURL.path) {
                try? fm.removeItem(at: currentOverwrittenURL)
            }
            return (managedURL, true)
        }
    }

    /// 递归或单层扫描指定文件夹内的所有支持图片文件
    public func scanImageFiles(in folderURL: URL, includeSubfolders: Bool) -> [URL] {
        var results: [URL] = []
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.isRegularFileKey, .isHiddenKey]

        if includeSubfolders {
            guard let enumerator = fm.enumerator(
                at: folderURL,
                includingPropertiesForKeys: keys,
                options: [.skipsHiddenFiles, .skipsPackageDescendants]
            ) else { return [] }

            for case let fileURL as URL in enumerator {
                if isSupportedImageFile(fileURL) {
                    results.append(fileURL)
                }
            }
        } else {
            guard let contents = try? fm.contentsOfDirectory(
                at: folderURL,
                includingPropertiesForKeys: keys,
                options: [.skipsHiddenFiles]
            ) else { return [] }

            for fileURL in contents where isSupportedImageFile(fileURL) {
                results.append(fileURL)
            }
        }
        return results
    }

    /// 根据文件头魔数自动探测图片真实扩展名
    public static func detectImageExtension(from data: Data) -> String {
        guard data.count >= 12 else { return "jpg" }
        let bytes = [UInt8](data.prefix(16))
        if bytes[0] == 0x89 && bytes[1] == 0x50 && bytes[2] == 0x4E && bytes[3] == 0x47 {
            return "png"
        }
        if bytes[0] == 0xFF && bytes[1] == 0xD8 && bytes[2] == 0xFF {
            return "jpg"
        }
        if bytes[0] == 0x52 && bytes[1] == 0x49 && bytes[2] == 0x46 && bytes[3] == 0x46 &&
           bytes[8] == 0x57 && bytes[9] == 0x45 && bytes[10] == 0x42 && bytes[11] == 0x50 {
            return "webp"
        }
        if (bytes[0] == 0x49 && bytes[1] == 0x49 && bytes[2] == 0x2A && bytes[3] == 0x00) ||
           (bytes[0] == 0x4D && bytes[1] == 0x4D && bytes[2] == 0x00 && bytes[3] == 0x2A) {
            return "tiff"
        }
        if bytes[0] == 0x42 && bytes[1] == 0x4D {
            return "bmp"
        }
        if bytes.count >= 12 && bytes[4] == 0x66 && bytes[5] == 0x74 && bytes[6] == 0x79 && bytes[7] == 0x70 {
            return "heic"
        }
        return "jpg"
    }

    /// 基于文件前 64 字节魔数与备选扩展名精确判定图像真实编码无损度（区分无损 PNG / 无损 VP8L WebP / 有损 JPG）
    public static func detectImageEncodingQuality(from headerData: Data, fallbackExtension: String? = nil) -> ImageEncodingQuality {
        if headerData.count >= 12 {
            let bytes = [UInt8](headerData.prefix(64))
            // PNG: 89 50 4E 47
            if bytes[0] == 0x89 && bytes[1] == 0x50 && bytes[2] == 0x4E && bytes[3] == 0x47 {
                return .lossless(formatName: "PNG")
            }
            // JPEG: FF D8 FF
            if bytes[0] == 0xFF && bytes[1] == 0xD8 && bytes[2] == 0xFF {
                return .lossyLegacy(formatName: "JPG")
            }
            // RIFF....WEBP
            if bytes[0] == 0x52 && bytes[1] == 0x49 && bytes[2] == 0x46 && bytes[3] == 0x46 &&
               bytes[8] == 0x57 && bytes[9] == 0x45 && bytes[10] == 0x42 && bytes[11] == 0x50 {
                // 检查是否为 VP8L 真无损 WebP 块
                if headerData.prefix(64).range(of: Data("VP8L".utf8)) != nil {
                    return .lossless(formatName: "WebP")
                }
                return .lossyModern(formatName: "WebP")
            }
            // TIFF: II*\0 或 MM\0*
            if (bytes[0] == 0x49 && bytes[1] == 0x49 && bytes[2] == 0x2A && bytes[3] == 0x00) ||
               (bytes[0] == 0x4D && bytes[1] == 0x4D && bytes[2] == 0x00 && bytes[3] == 0x2A) {
                return .lossless(formatName: "TIFF")
            }
            // BMP: BM
            if bytes[0] == 0x42 && bytes[1] == 0x4D {
                return .lossless(formatName: "BMP")
            }
            // ISO BMFF (HEIC / HEIF / AVIF)
            if bytes[4] == 0x66 && bytes[5] == 0x74 && bytes[6] == 0x79 && bytes[7] == 0x70 {
                return .lossyModern(formatName: "HEIC")
            }
        }

        if let rawExt = fallbackExtension?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !rawExt.isEmpty {
            let cleanExt = rawExt.components(separatedBy: "?").first ?? rawExt
            switch cleanExt {
            case "png": return .lossless(formatName: "PNG")
            case "tiff", "tif": return .lossless(formatName: "TIFF")
            case "bmp": return .lossless(formatName: "BMP")
            case "jpg", "jpeg": return .lossyLegacy(formatName: "JPG")
            case "webp": return .lossyModern(formatName: "WebP")
            case "heic", "heif": return .lossyModern(formatName: "HEIC")
            default: break
            }
        }
        return .unknown
    }

    /// 仅读取本地文件头 64 字节极速识别真实编码格式（耗时 < 0.05ms，零全图读取）
    public static func inspectLocalImageEncoding(at url: URL) -> ImageEncodingQuality {
        var header = Data()
        if let handle = try? FileHandle(forReadingFrom: url) {
            header = (try? handle.read(upToCount: 64)) ?? Data()
            try? handle.close()
        }
        return detectImageEncodingQuality(from: header, fallbackExtension: url.pathExtension)
    }

    private func sanitizeFilename(_ raw: String) -> String {
        let invalid = CharacterSet(charactersIn: "/\\:*?\"<>|\n\r\t")
        let cleaned = raw
            .components(separatedBy: invalid)
            .joined(separator: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = String(cleaned.prefix(80))
        return prefix.isEmpty ? "Wallpaper" : prefix
    }

    // MARK: - 跨卷与 CloudStorage (OneDrive / iCloud FileProvider) 兼容的安全废纸篓移动

    /// 将本地或外部监听目录（包括 `~/Library/CloudStorage/OneDrive-...` 等 FileProvider 云盘域）中的图片文件安全移入 macOS 废纸篓。
    /// - 说明：FileProvider 云盘域下直接调用 `FileManager.trashItem` 会尝试写入对应云盘扩展的私有 Group Container 内部 Trash 容器并触发 `NSCocoaErrorDomain Code=513` 权限拒绝；此时自动无损回退为原子移动至用户主废纸篓 `~/.Trash`，并自带重名时间戳与递增序号防覆盖保护。
    @discardableResult
    public func moveItemToTrash(
        _ fileURL: URL,
        fallbackTrashDirectory: URL? = nil,
        primaryTrashAttempt: ((URL) throws -> URL?)? = nil
    ) throws -> URL {
        let fm = FileManager.default

        var st = stat()
        if lstat(fileURL.path, &st) == 0 && (st.st_flags & 0x40000000) != 0 {
            throw NSError(domain: "StorageService", code: -4, userInfo: [
                NSLocalizedDescriptionKey: "该云盘文件当前仅保存在云端未下载至本地，请先下载或在访达中删除"
            ])
        }

        do {
            if let primaryTrashAttempt {
                if let out = try primaryTrashAttempt(fileURL) {
                    return out
                }
                return fileURL
            } else {
                var resultingURL: NSURL? = nil
                try fm.trashItem(at: fileURL, resultingItemURL: &resultingURL)
                return (resultingURL as URL?) ?? fileURL
            }
        } catch let primaryError {
            let trashDir = fallbackTrashDirectory
                ?? fm.homeDirectoryForCurrentUser.appendingPathComponent(".Trash", isDirectory: true)

            if fileURL.deletingLastPathComponent().standardizedFileURL == trashDir.standardizedFileURL {
                throw primaryError
            }

            if !fm.fileExists(atPath: trashDir.path) {
                try fm.createDirectory(at: trashDir, withIntermediateDirectories: true)
            }

            let rawName = fileURL.lastPathComponent
            let ext = fileURL.pathExtension
            let stem = ext.isEmpty ? rawName : fileURL.deletingPathExtension().lastPathComponent

            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "HH-mm-ss-SSS"

            for attempt in 0..<64 {
                let candidateName: String
                if attempt == 0 {
                    candidateName = rawName
                } else if attempt == 1 {
                    let stamp = formatter.string(from: Date())
                    candidateName = ext.isEmpty ? "\(stem) \(stamp)" : "\(stem) \(stamp).\(ext)"
                } else {
                    let stamp = formatter.string(from: Date())
                    candidateName = ext.isEmpty ? "\(stem) \(stamp)-\(attempt)" : "\(stem) \(stamp)-\(attempt).\(ext)"
                }
                let destURL = trashDir.appendingPathComponent(candidateName, isDirectory: false)
                if fm.fileExists(atPath: destURL.path) {
                    continue
                }
                do {
                    try fm.moveItem(at: fileURL, to: destURL)
                    return destURL
                } catch let moveErr as NSError where moveErr.domain == NSCocoaErrorDomain && moveErr.code == NSFileWriteFileExistsError {
                    continue
                }
            }
            throw primaryError
        }
    }
}

// MARK: - 内置高颜值 4K 艺术演示壁纸集生成器

public enum DemoWallpaperGenerator {
    public struct DemoSpec: Sendable {
        public let filename: String
        public let title: String
        public let width: Int
        public let height: Int
        public let topColor: (CGFloat, CGFloat, CGFloat)
        public let midColor: (CGFloat, CGFloat, CGFloat)
        public let bottomColor: (CGFloat, CGFloat, CGFloat)
        public let accentColor: (CGFloat, CGFloat, CGFloat)
        public let presetStyle: WallpaperStyleCategory
        public let presetTags: [String]
        public let isStarry: Bool
        public let hasMountain: Bool
    }

    public static let specs: [DemoSpec] = [
        DemoSpec(
            filename: "aurora_midnight_4k.jpg",
            title: "极夜幽蓝星穹山脉",
            width: 3840, height: 2160,
            topColor: (0.03, 0.06, 0.16),
            midColor: (0.07, 0.18, 0.38),
            bottomColor: (0.04, 0.09, 0.18),
            accentColor: (0.20, 0.78, 0.92),
            presetStyle: .nightSky,
            presetTags: ["极光", "星空", "深色护眼", "雪山"],
            isStarry: true, hasMountain: true
        ),
        DemoSpec(
            filename: "golden_sunset_valley_4k.jpg",
            title: "落日熔金暮色山谷",
            width: 3840, height: 2160,
            topColor: (0.25, 0.12, 0.32),
            midColor: (0.88, 0.42, 0.22),
            bottomColor: (0.98, 0.72, 0.32),
            accentColor: (1.0, 0.88, 0.48),
            presetStyle: .nature,
            presetTags: ["日落", "暖阳", "晚霞", "山谷"],
            isStarry: false, hasMountain: true
        ),
        DemoSpec(
            filename: "misty_emerald_forest_4k.jpg",
            title: "晨雾翡翠森林秘境",
            width: 3840, height: 2160,
            topColor: (0.72, 0.88, 0.84),
            midColor: (0.24, 0.62, 0.48),
            bottomColor: (0.08, 0.26, 0.20),
            accentColor: (0.52, 0.92, 0.72),
            presetStyle: .floraFauna,
            presetTags: ["森林", "清晨", "护眼绿", "自然"],
            isStarry: false, hasMountain: true
        ),
        DemoSpec(
            filename: "minimal_nordic_daylight_4k.jpg",
            title: "北欧极简晨光几何",
            width: 3840, height: 2160,
            topColor: (0.94, 0.95, 0.98),
            midColor: (0.85, 0.89, 0.95),
            bottomColor: (0.74, 0.81, 0.90),
            accentColor: (0.38, 0.58, 0.88),
            presetStyle: .minimalist,
            presetTags: ["浅色模式", "极简", "几何", "清爽"],
            isStarry: false, hasMountain: false
        ),
        DemoSpec(
            filename: "cyber_neon_horizon_ultrawide.jpg",
            title: "霓虹紫电赛博天际线 (21:9)",
            width: 3440, height: 1440,
            topColor: (0.07, 0.03, 0.16),
            midColor: (0.36, 0.09, 0.48),
            bottomColor: (0.10, 0.05, 0.22),
            accentColor: (0.96, 0.24, 0.68),
            presetStyle: .sciFi,
            presetTags: ["赛博朋克", "带鱼屏", "霓虹", "暗色"],
            isStarry: true, hasMountain: false
        ),
        DemoSpec(
            filename: "sakura_breeze_illust_4k.jpg",
            title: "春日樱粉微风幻想",
            width: 3840, height: 2160,
            topColor: (0.98, 0.88, 0.93),
            midColor: (0.96, 0.68, 0.80),
            bottomColor: (0.85, 0.54, 0.74),
            accentColor: (1.0, 0.95, 0.97),
            presetStyle: .anime,
            presetTags: ["樱花", "治愈", "插画感", "亮色"],
            isStarry: false, hasMountain: false
        ),
        DemoSpec(
            filename: "obsidian_focus_studio_4k.jpg",
            title: "曜石暗夜沉浸编码空间",
            width: 3840, height: 2160,
            topColor: (0.07, 0.08, 0.10),
            midColor: (0.11, 0.12, 0.16),
            bottomColor: (0.05, 0.06, 0.08),
            accentColor: (0.28, 0.34, 0.46),
            presetStyle: .minimalist,
            presetTags: ["专注编码", "极暗低干扰", "工作模式"],
            isStarry: false, hasMountain: false
        ),
        DemoSpec(
            filename: "ocean_azure_vertical_portrait.jpg",
            title: "蔚蓝深海光影竖屏艺术",
            width: 2160, height: 3840,
            topColor: (0.12, 0.68, 0.86),
            midColor: (0.06, 0.38, 0.66),
            bottomColor: (0.03, 0.14, 0.32),
            accentColor: (0.45, 0.92, 0.98),
            presetStyle: .nature,
            presetTags: ["海洋", "竖屏副屏", "清凉青蓝"],
            isStarry: false, hasMountain: false
        )
    ]

    /// 使用 CoreGraphics 矢量绘制高清艺术壁纸并写入托管目录
    public static func generateDemoWallpapers() -> [(url: URL, spec: DemoSpec)] {
        let baseDir = StorageService.shared.managedLibraryDirectory
            .appendingPathComponent("精选艺术演示集", isDirectory: true)
        try? FileManager.default.createDirectory(at: baseDir, withIntermediateDirectories: true)

        var generated: [(URL, DemoSpec)] = []
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

        for (idx, spec) in specs.enumerated() {
            let targetURL = baseDir.appendingPathComponent(spec.filename)
            if FileManager.default.fileExists(atPath: targetURL.path) {
                generated.append((targetURL, spec))
                continue
            }

            guard let ctx = CGContext(
                data: nil,
                width: spec.width,
                height: spec.height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { continue }

            let w = CGFloat(spec.width)
            let h = CGFloat(spec.height)

            // 1. 绘制三段丝滑天空/背景渐变
            let colors = [
                CGColor(srgbRed: spec.bottomColor.0, green: spec.bottomColor.1, blue: spec.bottomColor.2, alpha: 1.0),
                CGColor(srgbRed: spec.midColor.0, green: spec.midColor.1, blue: spec.midColor.2, alpha: 1.0),
                CGColor(srgbRed: spec.topColor.0, green: spec.topColor.1, blue: spec.topColor.2, alpha: 1.0)
            ] as CFArray
            let locations: [CGFloat] = [0.0, 0.52, 1.0]
            if let gradient = CGGradient(colorsSpace: colorSpace, colors: colors, locations: locations) {
                ctx.drawLinearGradient(gradient, start: CGPoint(x: w * 0.5, y: 0), end: CGPoint(x: w * 0.5, y: h), options: [])
            }

            // 2. 绘制柔和发光日/月/光晕球体
            let orbCenter = CGPoint(x: w * (0.32 + CGFloat(idx % 3) * 0.18), y: h * 0.62)
            let orbRadius = min(w, h) * 0.24
            let orbColors = [
                CGColor(srgbRed: spec.accentColor.0, green: spec.accentColor.1, blue: spec.accentColor.2, alpha: 0.78),
                CGColor(srgbRed: spec.accentColor.0, green: spec.accentColor.1, blue: spec.accentColor.2, alpha: 0.0)
            ] as CFArray
            if let radial = CGGradient(colorsSpace: colorSpace, colors: orbColors, locations: [0.0, 1.0]) {
                ctx.drawRadialGradient(
                    radial,
                    startCenter: orbCenter, startRadius: 0,
                    endCenter: orbCenter, endRadius: orbRadius,
                    options: []
                )
            }

            // 3. 可选绘制星辰点缀
            if spec.isStarry {
                for starIdx in 0..<140 {
                    let seed = Double((starIdx * 97 + idx * 31) % 1000) / 1000.0
                    let seedY = Double((starIdx * 173 + idx * 53) % 1000) / 1000.0
                    let sx = CGFloat(seed) * w
                    let sy = h * (0.35 + CGFloat(seedY) * 0.62)
                    let r = CGFloat(1.2 + Double(starIdx % 4) * 0.8)
                    ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: CGFloat(0.35 + Double(starIdx % 5) * 0.13)))
                    ctx.fillEllipse(in: CGRect(x: sx, y: sy, width: r * 2, height: r * 2))
                }
            }

            // 4. 绘制层叠远山剪影或极简几何弧线
            if spec.hasMountain {
                for layer in 0..<3 {
                    let baseH = h * (0.34 - CGFloat(layer) * 0.09)
                    let darkness = CGFloat(layer + 1) * 0.26
                    ctx.setFillColor(CGColor(
                        srgbRed: spec.bottomColor.0 * (1.0 - darkness),
                        green: spec.bottomColor.1 * (1.0 - darkness),
                        blue: spec.bottomColor.2 * (1.0 - darkness),
                        alpha: 0.92
                    ))
                    ctx.beginPath()
                    ctx.move(to: CGPoint(x: 0, y: 0))
                    ctx.addLine(to: CGPoint(x: 0, y: baseH))
                    let steps = 8
                    for step in 1...steps {
                        let px = w * CGFloat(step) / CGFloat(steps)
                        let wave = sin(Double(step * 2 + layer * 3 + idx)) * Double(h * 0.07)
                        ctx.addLine(to: CGPoint(x: px, y: baseH + CGFloat(wave)))
                    }
                    ctx.addLine(to: CGPoint(x: w, y: 0))
                    ctx.closePath()
                    ctx.fillPath()
                }
            } else {
                // 极简流体几何装饰圆环
                ctx.setStrokeColor(CGColor(srgbRed: spec.accentColor.0, green: spec.accentColor.1, blue: spec.accentColor.2, alpha: 0.22))
                ctx.setLineWidth(3.0)
                let ringRect = CGRect(x: orbCenter.x - orbRadius * 0.65, y: orbCenter.y - orbRadius * 0.65, width: orbRadius * 1.3, height: orbRadius * 1.3)
                ctx.strokeEllipse(in: ringRect)
            }

            if let cgImage = ctx.makeImage() {
                let bitmapRep = NSBitmapImageRep(cgImage: cgImage)
                if let jpegData = bitmapRep.representation(using: .jpeg, properties: [.compressionFactor: 0.92]) {
                    try? jpegData.write(to: targetURL, options: .atomic)
                    generated.append((targetURL, spec))
                }
            }
        }
        return generated
    }
}
