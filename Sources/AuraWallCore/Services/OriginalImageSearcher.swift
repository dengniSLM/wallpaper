import Foundation
import AppKit
import ImageIO
import CryptoKit

// MARK: - 本地图片真实画质摘要与下载前多维画质对比模型

public struct LocalImageQualitySummary: Equatable, Sendable {
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let fileSizeBytes: Int64
    public let encoding: ImageEncodingQuality

    public init(
        pixelWidth: Int,
        pixelHeight: Int,
        fileSizeBytes: Int64,
        encoding: ImageEncodingQuality
    ) {
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.fileSizeBytes = fileSizeBytes
        self.encoding = encoding
    }

    public static func from(wallpaper: WallpaperItem) -> LocalImageQualitySummary {
        let detected = StorageService.inspectLocalImageEncoding(at: wallpaper.fileURL)
        return LocalImageQualitySummary(
            pixelWidth: wallpaper.pixelWidth,
            pixelHeight: wallpaper.pixelHeight,
            fileSizeBytes: wallpaper.fileSizeBytes,
            encoding: detected
        )
    }

    public var totalPixels: Int {
        max(1, pixelWidth * pixelHeight)
    }

    /// 每像素比特密度 (Bits Per Pixel)，用于辅助识别同尺寸有损图像是否经历过社交平台重度二次有损压缩
    public var bitsPerPixel: Double {
        guard fileSizeBytes > 0 else { return 0 }
        return Double(fileSizeBytes * 8) / Double(totalPixels)
    }
}

public struct MatchQualityAssessment: Equatable, Sendable {
    public enum Recommendation: Equatable, Sendable {
        /// 来源图画质显著高于本地（分辨率更高 / 未裁切完整画幅 / 原站无损编码取代本地有损压缩 / 首发高保真母版取代二次高损糊图）
        case upgradeRecommended
        /// 来源图画质不如本地或与本地已达同等最高画质 -> 明确提示无需下载
        case skipDownload
        /// 远端无直链或暂未公开规格信息 -> 中性可选
        case neutralOptional
    }

    public let recommendation: Recommendation
    public let badgeText: String
    public let reasonDetail: String

    public init(recommendation: Recommendation, badgeText: String, reasonDetail: String) {
        self.recommendation = recommendation
        self.badgeText = badgeText
        self.reasonDetail = reasonDetail
    }
}

/// 单项画质维度量化对比胶囊模型（用于在 UI 上直观呈现「本地 vs 候选源」的分辨率、无损格式与码率胜负）
public struct QualityMetricChip: Equatable, Sendable, Identifiable {
    public enum Tone: Equatable, Sendable {
        case better   // 显著优于本地（绿色高亮）
        case equal    // 与本地持平（中性）
        case worse    // 低于本地（次要/弱化）
        case neutral  // 规格展示
    }

    public let id: String
    public let iconName: String
    public let text: String
    public let tone: Tone

    public init(id: String, iconName: String, text: String, tone: Tone) {
        self.id = id
        self.iconName = iconName
        self.text = text
        self.tone = tone
    }
}

/// 全网搜原图持久化缓存条目（内存同步直出 + 磁盘 JSON 持久化）
public struct OriginalSearchCacheEntry: Codable, Equatable, Sendable {
    public let cacheKey: String
    public let matches: [OriginalSearchMatch]
    public let searchedAt: Date
    public let authFingerprint: String

    public init(
        cacheKey: String,
        matches: [OriginalSearchMatch],
        searchedAt: Date = Date(),
        authFingerprint: String = ""
    ) {
        self.cacheKey = cacheKey
        self.matches = matches
        self.searchedAt = searchedAt
        self.authFingerprint = authFingerprint
    }

    /// 判断缓存是否仍在有效期内（有命中结果保留 30 天，0 命中空结果保留 24 小时）
    public func isValid(forAuthFingerprint expectedFingerprint: String, now: Date = Date()) -> Bool {
        if !expectedFingerprint.isEmpty && !authFingerprint.isEmpty && authFingerprint != expectedFingerprint {
            return false
        }
        let ttl: TimeInterval = matches.isEmpty ? (24 * 3600) : (30 * 24 * 3600)
        return now.timeIntervalSince(searchedAt) < ttl
    }
}

// MARK: - 全网逆向「搜原图」匹配结果模型

public struct OriginalSearchMatch: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let engineBadge: String          // 例如 "Pixiv 原始出处" / "Danbooru 无损源" / "Yande.re 高清源" / "Trace.moe 动漫溯源"
    public let similarityPercent: Int       // 相似度百分比 (0...100)
    public let title: String                // 作品原始标题
    public let authorName: String?          // 画师 / 作者
    public let authorId: String?            // 画师 / 作者原站唯一标识（如 Pixiv 数字 UID 或 Danbooru 画师 Tag）
    public let platform: WallpaperSourcePlatform
    public let artworkId: String?
    public let sourcePageUrl: String        // 原始出处网页
    public let hdImageUrl: String?          // 可直接一键下载的无损高清原图直链
    public let previewImageUrl: String?     // 卡片可视化预览缩略图地址
    public let fallbackPreviewUrl: String?  // 备选免防盗链预览缩略图地址（如 IQDB / SauceNAO 缓存缩略图）
    public let referer: String?             // 防盗链 Referer
    public let pixelWidth: Int?
    public let pixelHeight: Int?
    public let fileSizeBytes: Int64?
    public let remoteEncoding: ImageEncodingQuality
    public let tags: [String]               // 原站标签

    public init(
        id: UUID = UUID(),
        engineBadge: String,
        similarityPercent: Int,
        title: String,
        authorName: String? = nil,
        authorId: String? = nil,
        platform: WallpaperSourcePlatform,
        artworkId: String? = nil,
        sourcePageUrl: String,
        hdImageUrl: String? = nil,
        previewImageUrl: String? = nil,
        fallbackPreviewUrl: String? = nil,
        referer: String? = nil,
        pixelWidth: Int? = nil,
        pixelHeight: Int? = nil,
        fileSizeBytes: Int64? = nil,
        remoteEncoding: ImageEncodingQuality? = nil,
        tags: [String] = []
    ) {
        self.id = id
        self.engineBadge = engineBadge
        self.similarityPercent = similarityPercent
        self.title = title
        self.authorName = authorName
        self.authorId = authorId
        self.platform = platform
        self.artworkId = artworkId
        self.sourcePageUrl = sourcePageUrl
        self.hdImageUrl = hdImageUrl
        self.previewImageUrl = previewImageUrl ?? fallbackPreviewUrl
        self.fallbackPreviewUrl = fallbackPreviewUrl
        self.referer = referer
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.fileSizeBytes = fileSizeBytes
        if let explicitEncoding = remoteEncoding, explicitEncoding != .unknown {
            self.remoteEncoding = explicitEncoding
        } else {
            let urlExt = hdImageUrl.flatMap { URL(string: $0)?.pathExtension }
            self.remoteEncoding = StorageService.detectImageEncodingQuality(from: Data(), fallbackExtension: urlExt)
        }
        self.tags = tags
    }

    public var formattedDimensions: String? {
        guard let w = pixelWidth, let h = pixelHeight, w > 0, h > 0 else {
            if remoteEncoding != .unknown {
                return remoteEncoding.badgeLabel
            }
            return nil
        }
        let fmtPart = remoteEncoding != .unknown ? " · \(remoteEncoding.badgeLabel)" : ""
        let sizePart = fileSizeBytes.map { " · " + ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? ""
        return "\(w)×\(h)\(fmtPart)\(sizePart)"
    }

    /// 判断找到的原图分辨率是否显著高于当前本地壁纸
    public func isHigherResolution(than localWidth: Int, localHeight: Int) -> Bool {
        guard let w = pixelWidth, let h = pixelHeight else { return false }
        return (w * h) > Int(Double(localWidth * localHeight) * 1.06)
    }

    /// 下载前多维画质对比评估（综合像素分辨率、未裁切完整度、无损 vs 有损编码格式及抗二次高损重压缩指标，绝非盲目比较文件体积大小）
    public func assessQuality(against local: LocalImageQualitySummary) -> MatchQualityAssessment {
        guard let hd = hdImageUrl, !hd.isEmpty else {
            return MatchQualityAssessment(
                recommendation: .neutralOptional,
                badgeText: "网页溯源匹配",
                reasonDetail: "该条目仅提供出处页面链接，可一键采纳原站标题标签或打开网页查看"
            )
        }

        let lw = max(1, local.pixelWidth)
        let lh = max(1, local.pixelHeight)

        guard let rw = pixelWidth, let rh = pixelHeight, rw > 0, rh > 0 else {
            if local.encoding.isLossy && remoteEncoding.isLossless {
                return MatchQualityAssessment(
                    recommendation: .upgradeRecommended,
                    badgeText: "✦ 原站\(remoteEncoding.badgeLabel)源 · 建议覆盖",
                    reasonDetail: "来源为\(remoteEncoding.badgeLabel)母版（本地为\(local.encoding.badgeLabel)），可消除有损压缩损耗"
                )
            }
            return MatchQualityAssessment(
                recommendation: .neutralOptional,
                badgeText: "可下载原图直链",
                reasonDetail: "远端未公开精确像素尺寸，可按需下载覆盖本地图片"
            )
        }

        let localPixels = Double(lw * lh)
        let remotePixels = Double(rw * rh)
        let pixelRatio = remotePixels / localPixels
        let widthRatio = Double(rw) / Double(lw)
        let heightRatio = Double(rh) / Double(lh)
        let fmtSuffix = remoteEncoding != .unknown ? " \(remoteEncoding.badgeLabel)" : ""

        // 1. 来源分辨率显著低于本地（如图站仅收录了缩略采样版，或本地已是更高清版本）-> 无需下载
        if pixelRatio < 0.94 || (widthRatio < 0.94 && heightRatio <= 1.02) || (heightRatio < 0.94 && widthRatio <= 1.02) {
            return MatchQualityAssessment(
                recommendation: .skipDownload,
                badgeText: "画质不如本地 · 无需下载",
                reasonDetail: "该源分辨率 (\(rw)×\(rh)) 低于当前本地图片 (\(lw)×\(lh))，无需下载替换"
            )
        }

        // 2. 来源分辨率全面更高，或属于未被二次裁切的完整原画 -> 强烈建议下载覆盖
        if pixelRatio >= 1.06 && widthRatio >= 0.96 && heightRatio >= 0.96 {
            let isUncropped = (widthRatio >= 1.06 && heightRatio < 1.04) || (heightRatio >= 1.06 && widthRatio < 1.04)
            if isUncropped {
                return MatchQualityAssessment(
                    recommendation: .upgradeRecommended,
                    badgeText: "✦ 未裁切原画 · 建议覆盖",
                    reasonDetail: "来源保留了更完整的未裁切画幅 (\(rw)×\(rh)\(fmtSuffix) vs 本地 \(lw)×\(lh))"
                )
            }
            let multText = String(format: "%.1f×", pixelRatio)
            return MatchQualityAssessment(
                recommendation: .upgradeRecommended,
                badgeText: "✦ 画质更高 · 建议覆盖",
                reasonDetail: "像素清晰度提升 \(multText)（来源 \(rw)×\(rh)\(fmtSuffix) > 本地 \(lw)×\(lh)）"
            )
        }

        if pixelRatio >= 1.18 {
            return MatchQualityAssessment(
                recommendation: .upgradeRecommended,
                badgeText: "✦ 画质更高 · 建议覆盖",
                reasonDetail: "来源总像素清晰度显著高于本地（\(rw)×\(rh)\(fmtSuffix) vs 本地 \(lw)×\(lh)）"
            )
        }

        // 3. 分辨率处于同一量级（0.94x ~ 1.06x），比拼无损编码世代与二次重压缩损耗（而非盲比文件 MB 大小）
        // 3a. 本地为有损压缩（如 JPG），来源为原站真无损编码（如 PNG / 无损 WebP）-> 画质升级！
        if local.encoding.isLossy && remoteEncoding.isLossless {
            return MatchQualityAssessment(
                recommendation: .upgradeRecommended,
                badgeText: "✦ 无损原画 · 建议覆盖",
                reasonDetail: "同分辨率下来源为\(remoteEncoding.badgeLabel)，可消除本地\(local.encoding.badgeLabel)的块效应与色度抽样噪点"
            )
        }

        // 3b. 本地已经是真无损编码（如 PNG），而该镜像源是有损压缩版（如 JPG）-> 本地画质更优，无需下载！
        if local.encoding.isLossless && remoteEncoding.isLossy {
            return MatchQualityAssessment(
                recommendation: .skipDownload,
                badgeText: "本地画质更优 · 无需下载",
                reasonDetail: "本地已是\(local.encoding.badgeLabel) (\(lw)×\(lh))，该源为\(remoteEncoding.badgeLabel)，无需降级下载"
            )
        }

        // 3c. 双方同尺寸且均为真无损编码（如双方都是 3840×2160 无损 PNG，像素 100% 无损等价，无视压缩率导致的体积微差）-> 无需下载！
        if local.encoding.isLossless && remoteEncoding.isLossless {
            return MatchQualityAssessment(
                recommendation: .skipDownload,
                badgeText: "✓ 已是最高画质 · 无需下载",
                reasonDetail: "本地已是同等尺寸的\(local.encoding.badgeLabel)原图，画质已达最优，仅同步标签即可"
            )
        }

        // 3d. 双方同尺寸且均为有损编码（如均为 JPG）：识别门户网站/社交平台二次压缩（如 1080P 仅 500KB）vs 原站高码率母版
        if local.encoding.isLossy, let remoteBytes = fileSizeBytes, remoteBytes > 0 {
            let localBPP = local.bitsPerPixel
            let remoteBPP = Double(remoteBytes * 8) / remotePixels
            let localSizeStr = ByteCountFormatter.string(fromByteCount: local.fileSizeBytes, countStyle: .file)
            let remoteSizeStr = ByteCountFormatter.string(fromByteCount: remoteBytes, countStyle: .file)

            if localBPP > 0 && localBPP < 3.4 &&
               remoteBPP >= max(1.10, localBPP * 1.35) &&
               (local.fileSizeBytes == 0 || (remoteBytes - local.fileSizeBytes) >= 85_000) {
                return MatchQualityAssessment(
                    recommendation: .upgradeRecommended,
                    badgeText: "✦ 高保真母版 · 建议覆盖",
                    reasonDetail: "同分辨率下该源码率显著更高（\(remoteSizeStr) vs 本地 \(localSizeStr)），保留了更丰富的高频纹理与更少压缩噪点"
                )
            }

            if local.fileSizeBytes > 0 && remoteBPP > 0 && remoteBPP <= localBPP * 0.72 {
                return MatchQualityAssessment(
                    recommendation: .skipDownload,
                    badgeText: "压缩损耗更重 · 无需下载",
                    reasonDetail: "该源有损压缩率更高（\(remoteSizeStr) < 本地 \(localSizeStr)），当前本地图片细节保留更佳"
                )
            }
        }

        return MatchQualityAssessment(
            recommendation: .skipDownload,
            badgeText: "✓ 画质已持平 · 无需下载",
            reasonDetail: "来源分辨率与编码品质 (\(rw)×\(rh)\(fmtSuffix)) 与本地图片相当，无需重复下载"
        )
    }

    /// 生成面向卡片直观展示的「本地 vs 该源」多维量化画质对比胶囊列表（分辨率 / 编码无损度 / 体积与码率）
    public func qualityComparisonChips(against local: LocalImageQualitySummary) -> [QualityMetricChip] {
        var chips: [QualityMetricChip] = []
        let lw = max(1, local.pixelWidth)
        let lh = max(1, local.pixelHeight)
        let localPixels = Double(lw * lh)

        // 1. 分辨率与画幅完整度对比
        if let rw = pixelWidth, let rh = pixelHeight, rw > 0, rh > 0 {
            let remotePixels = Double(rw * rh)
            let pixelRatio = remotePixels / localPixels
            let widthRatio = Double(rw) / Double(lw)
            let heightRatio = Double(rh) / Double(lh)

            if pixelRatio < 0.94 || (widthRatio < 0.94 && heightRatio <= 1.02) || (heightRatio < 0.94 && widthRatio <= 1.02) {
                chips.append(QualityMetricChip(
                    id: "res",
                    iconName: "arrow.down.right.and.arrow.up.left",
                    text: "\(rw)×\(rh) (低于本地 \(lw)×\(lh))",
                    tone: .worse
                ))
            } else if pixelRatio >= 1.06 && widthRatio >= 0.96 && heightRatio >= 0.96 {
                let isUncropped = (widthRatio >= 1.06 && heightRatio < 1.04) || (heightRatio >= 1.06 && widthRatio < 1.04)
                let label = isUncropped
                    ? "\(rw)×\(rh) (↑ 未裁切完整画幅)"
                    : String(format: "%d×%d (↑ %.1f× 像素提升)", rw, rh, pixelRatio)
                chips.append(QualityMetricChip(
                    id: "res",
                    iconName: "arrow.up.left.and.arrow.down.right",
                    text: label,
                    tone: .better
                ))
            } else if pixelRatio >= 1.18 {
                chips.append(QualityMetricChip(
                    id: "res",
                    iconName: "arrow.up.left.and.arrow.down.right",
                    text: String(format: "%d×%d (↑ %.1f× 像素提升)", rw, rh, pixelRatio),
                    tone: .better
                ))
            } else {
                chips.append(QualityMetricChip(
                    id: "res",
                    iconName: "aspectratio",
                    text: "\(rw)×\(rh) (分辨率同级)",
                    tone: .equal
                ))
            }
        }

        // 2. 编码无损世代对比
        if remoteEncoding != .unknown {
            if local.encoding.isLossy && remoteEncoding.isLossless {
                chips.append(QualityMetricChip(
                    id: "fmt",
                    iconName: "sparkles",
                    text: "\(remoteEncoding.badgeLabel) (↑ 优于本地\(local.encoding.badgeLabel))",
                    tone: .better
                ))
            } else if local.encoding.isLossless && remoteEncoding.isLossy {
                chips.append(QualityMetricChip(
                    id: "fmt",
                    iconName: "exclamationmark.triangle",
                    text: "\(remoteEncoding.badgeLabel) (↓ 不如本地\(local.encoding.badgeLabel))",
                    tone: .worse
                ))
            } else if local.encoding.isLossless && remoteEncoding.isLossless {
                chips.append(QualityMetricChip(
                    id: "fmt",
                    iconName: "checkmark.seal",
                    text: "\(remoteEncoding.badgeLabel) (同为真无损)",
                    tone: .equal
                ))
            } else {
                chips.append(QualityMetricChip(
                    id: "fmt",
                    iconName: "doc.richtext",
                    text: remoteEncoding.badgeLabel,
                    tone: .neutral
                ))
            }
        }

        // 3. 文件体积与有损码率密度对比
        if let remoteBytes = fileSizeBytes, remoteBytes > 0 {
            let remoteSizeStr = ByteCountFormatter.string(fromByteCount: remoteBytes, countStyle: .file)
            let localSizeStr = ByteCountFormatter.string(fromByteCount: local.fileSizeBytes, countStyle: .file)
            let rw = pixelWidth ?? 0
            let rh = pixelHeight ?? 0
            let sameScale = rw > 0 && rh > 0 && abs(Double(rw * rh) / localPixels - 1.0) <= 0.06

            if sameScale && local.encoding.isLossy && remoteEncoding.isLossy && local.fileSizeBytes > 0 {
                let ratio = Double(remoteBytes) / Double(local.fileSizeBytes)
                if local.bitsPerPixel < 3.4 && ratio >= 1.35 && (remoteBytes - local.fileSizeBytes) >= 85_000 {
                    chips.append(QualityMetricChip(
                        id: "size",
                        iconName: "waveform.path.ecg",
                        text: "\(remoteSizeStr) (↑ 高码率 > 本地 \(localSizeStr))",
                        tone: .better
                    ))
                } else if ratio <= 0.72 {
                    chips.append(QualityMetricChip(
                        id: "size",
                        iconName: "arrow.down.circle",
                        text: "\(remoteSizeStr) (↓ 低于本地 \(localSizeStr))",
                        tone: .worse
                    ))
                } else {
                    chips.append(QualityMetricChip(
                        id: "size",
                        iconName: "internaldrive",
                        text: "\(remoteSizeStr) (本地 \(localSizeStr))",
                        tone: .neutral
                    ))
                }
            } else {
                chips.append(QualityMetricChip(
                    id: "size",
                    iconName: "internaldrive",
                    text: "文件 \(remoteSizeStr)",
                    tone: .neutral
                ))
            }
        }

        return chips
    }
}

/// 五大全球外部视觉搜索引擎（支持自动上传搜图特征并在浏览器一键直达结果页，无需手动选文件）
public enum ExternalVisualSearchEngine: String, CaseIterable, Identifiable, Sendable {
    case yandexMaxRes = "Yandex 搜全网最大尺寸"
    case googleLens = "Google Lens 找原始出处"
    case sauceNAOWeb = "SauceNAO 网页搜源"
    case bingVisual = "Bing 视觉搜高清大图"
    case tinEye = "TinEye 查最早发布源"

    public var id: String { rawValue }

    public var iconName: String {
        switch self {
        case .yandexMaxRes: return "arrow.up.left.and.arrow.down.right.circle.fill"
        case .googleLens: return "camera.viewfinder"
        case .sauceNAOWeb: return "sparkle.magnifyingglass"
        case .bingVisual: return "globe"
        case .tinEye: return "clock.arrow.circlepath"
        }
    }

    public var subtitle: String {
        switch self {
        case .yandexMaxRes: return "寻找 4K/8K 无水印最高分辨率版本极强"
        case .googleLens: return "摄影、自然风景、设计作品与网页溯源首选"
        case .sauceNAOWeb: return "亿级 Pixiv / Twitter / ArtStation 插画数据库"
        case .bingVisual: return "综合壁纸站与高清多尺寸聚合检索"
        case .tinEye: return "精确追溯该图在互联网最早出现的原始页面"
        }
    }
}

// MARK: - 线程安全一级内存缓存容器（支持 SwiftUI 弹窗第 0 帧零闪烁同步命中）

private final class ThreadSafeSearchMemoryCache: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: OriginalSearchCacheEntry] = [:]
    private let maxEntries: Int = 500

    func get(_ key: String) -> OriginalSearchCacheEntry? {
        lock.lock()
        defer { lock.unlock() }
        return storage[key]
    }

    func set(_ entry: OriginalSearchCacheEntry, forKey key: String) {
        lock.lock()
        defer { lock.unlock() }
        if storage.count >= maxEntries && storage[key] == nil {
            if let oldestKey = storage.min(by: { $0.value.searchedAt < $1.value.searchedAt })?.key {
                storage.removeValue(forKey: oldestKey)
            }
        }
        storage[key] = entry
    }

    func remove(_ key: String) {
        lock.lock()
        defer { lock.unlock() }
        storage.removeValue(forKey: key)
    }

    func removeAll() {
        lock.lock()
        defer { lock.unlock() }
        storage.removeAll()
    }
}

// MARK: - 全网多引擎逆向搜原图核心服务

public actor OriginalImageSearcher {
    public static let shared = OriginalImageSearcher()

    /// SauceNAO 官方免费注册/登录并获取 api_key 的直达页面
    public static let sauceNAOApiKeyObtainURL = URL(string: "https://saucenao.com/user.php?page=search-api")!

    private static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 14_5) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Safari/605.1.15"

    private nonisolated let memoryCache = ThreadSafeSearchMemoryCache()
    private var inFlightSearchTasks: [String: Task<OriginalSearchCacheEntry, Error>] = [:]

    private struct CachedYandexCBIRToken: Sendable {
        let cbirId: String?
        let publicImgPath: String?
        let uploadedAt: Date
    }
    private var yandexCBIRCache: [String: CachedYandexCBIRToken] = [:]

    private init() {}

    // MARK: - 双级持久化搜原图缓存（一级同步内存 + 二级磁盘 JSON）

    /// 同步读取一级内存缓存（耗时 < 0.005ms，供弹窗初始化第 0 帧零闪烁直出）
    nonisolated public func cachedSearchEntryInMemory(
        cacheKey: String,
        auth: SiteAuthBundle = .empty
    ) -> OriginalSearchCacheEntry? {
        let normalizedKey = cacheKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedKey.isEmpty,
              let entry = memoryCache.get(normalizedKey),
              entry.isValid(forAuthFingerprint: auth.searchCacheAuthFingerprint) else {
            return nil
        }
        return entry
    }

    /// 读取有效搜原图缓存（先查内存，未命中则查本地磁盘缓存并自动回填内存）
    public func cachedSearchEntry(
        for localFileURL: URL? = nil,
        cacheKey: String? = nil,
        auth: SiteAuthBundle = .empty
    ) -> OriginalSearchCacheEntry? {
        guard let resolvedKey = Self.resolveCacheKey(explicitKey: cacheKey, fileURL: localFileURL) else {
            return nil
        }
        let expectedAuth = auth.searchCacheAuthFingerprint
        if let mem = memoryCache.get(resolvedKey), mem.isValid(forAuthFingerprint: expectedAuth) {
            return mem
        }
        let diskURL = Self.diskCacheFileURL(forKey: resolvedKey)
        guard FileManager.default.fileExists(atPath: diskURL.path),
              let data = try? Data(contentsOf: diskURL),
              let decoded = try? JSONDecoder().decode(OriginalSearchCacheEntry.self, from: data) else {
            return nil
        }
        guard decoded.isValid(forAuthFingerprint: expectedAuth) else {
            return nil
        }
        memoryCache.set(decoded, forKey: resolvedKey)
        return decoded
    }

    /// 写入搜原图结果至内存与磁盘双级缓存
    public func storeSearchCacheEntry(_ entry: OriginalSearchCacheEntry) {
        let key = entry.cacheKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        memoryCache.set(entry, forKey: key)
        let diskURL = Self.diskCacheFileURL(forKey: key)
        if let encoded = try? JSONEncoder().encode(entry) {
            try? encoded.write(to: diskURL, options: .atomic)
        }
    }

    /// 原位覆盖升级原图后，将旧文件哈希下的搜原图缓存平滑迁移至新文件哈希（避免升级后关掉再打开重复检索）
    public func migrateCache(fromKey oldKey: String, toKey newKey: String) {
        let cleanOld = oldKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanNew = newKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanOld.isEmpty, !cleanNew.isEmpty, cleanOld != cleanNew else { return }

        var existing = memoryCache.get(cleanOld)
        if existing == nil {
            let oldDiskURL = Self.diskCacheFileURL(forKey: cleanOld)
            if let data = try? Data(contentsOf: oldDiskURL),
               let decoded = try? JSONDecoder().decode(OriginalSearchCacheEntry.self, from: data) {
                existing = decoded
            }
        }
        if let sourceEntry = existing {
            let migrated = OriginalSearchCacheEntry(
                cacheKey: cleanNew,
                matches: sourceEntry.matches,
                searchedAt: sourceEntry.searchedAt,
                authFingerprint: sourceEntry.authFingerprint
            )
            storeSearchCacheEntry(migrated)
        }
        if let cbir = yandexCBIRCache[cleanOld] {
            yandexCBIRCache[cleanNew] = cbir
        }
        invalidateCache(forKey: cleanOld)
    }

    /// 精确清理单张壁纸对应的搜原图缓存
    public func invalidateCache(forKey cacheKey: String) {
        let clean = cacheKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        memoryCache.remove(clean)
        yandexCBIRCache.removeValue(forKey: clean)
        let diskURL = Self.diskCacheFileURL(forKey: clean)
        try? FileManager.default.removeItem(at: diskURL)
    }

    /// 统计当前搜原图磁盘缓存占用字节数
    public func diskCacheSizeBytes() -> Int64 {
        let dir = StorageService.shared.originalSearchCacheDirectory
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

    /// 清空全部搜原图内存与磁盘缓存
    public func clearAllCaches() {
        memoryCache.removeAll()
        yandexCBIRCache.removeAll()
        let dir = StorageService.shared.originalSearchCacheDirectory
        try? FileManager.default.removeItem(at: dir)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    private static func resolveCacheKey(explicitKey: String?, fileURL: URL?) -> String? {
        if let explicit = explicitKey?.trimmingCharacters(in: .whitespacesAndNewlines), !explicit.isEmpty {
            return explicit
        }
        if let url = fileURL,
           let extFp = StorageService.shared.computeExternalReferenceFingerprint(for: url) {
            return extFp.fingerprint
        }
        return fileURL?.standardizedFileURL.path
    }

    private static func diskCacheFileURL(forKey cacheKey: String) -> URL {
        let digest = SHA256.hash(data: Data(cacheKey.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return StorageService.shared.originalSearchCacheDirectory.appendingPathComponent("\(hex).json")
    }

    // MARK: - 多通道搜原图执行与画质优先智能排序

    /// 带双级缓存与在途并发合并的原图检索接口（返回完整缓存条目与检索时间戳）
    public func searchOriginalSourcesWithCache(
        for localFileURL: URL,
        cacheKey: String? = nil,
        forceRefresh: Bool = false,
        sauceNAOApiKey: String? = nil,
        pixivCookie: String? = nil,
        auth: SiteAuthBundle? = nil
    ) async throws -> (entry: OriginalSearchCacheEntry, hitCache: Bool) {
        let resolvedAuth = auth ?? SiteAuthBundle(
            pixivRaw: pixivCookie ?? "",
            sauceNAORaw: sauceNAOApiKey ?? ""
        )
        let resolvedKey = Self.resolveCacheKey(explicitKey: cacheKey, fileURL: localFileURL) ?? localFileURL.standardizedFileURL.path
        let authFp = resolvedAuth.searchCacheAuthFingerprint

        if !forceRefresh,
           let cached = cachedSearchEntry(for: localFileURL, cacheKey: resolvedKey, auth: resolvedAuth) {
            return (cached, true)
        }

        let inFlightKey = "\(resolvedKey)|\(authFp)"
        if forceRefresh {
            inFlightSearchTasks[inFlightKey]?.cancel()
            inFlightSearchTasks.removeValue(forKey: inFlightKey)
        } else if let runningTask = inFlightSearchTasks[inFlightKey] {
            let entry = try await runningTask.value
            return (entry, false)
        }

        let task = Task<OriginalSearchCacheEntry, Error> {
            let found = try await self.executeLiveOriginalSearch(for: localFileURL, auth: resolvedAuth)
            let newEntry = OriginalSearchCacheEntry(
                cacheKey: resolvedKey,
                matches: found,
                searchedAt: Date(),
                authFingerprint: authFp
            )
            self.storeSearchCacheEntry(newEntry)
            return newEntry
        }

        inFlightSearchTasks[inFlightKey] = task
        do {
            let entry = try await task.value
            inFlightSearchTasks.removeValue(forKey: inFlightKey)
            return (entry, false)
        } catch {
            inFlightSearchTasks.removeValue(forKey: inFlightKey)
            throw error
        }
    }

    /// 在 App 内并发执行多通道原图搜索（默认自动启用双级缓存，传 forceRefresh: true 可强制重搜）
    public func searchOriginalSources(
        for localFileURL: URL,
        cacheKey: String? = nil,
        forceRefresh: Bool = false,
        sauceNAOApiKey: String? = nil,
        pixivCookie: String? = nil,
        auth: SiteAuthBundle? = nil
    ) async throws -> [OriginalSearchMatch] {
        let result = try await searchOriginalSourcesWithCache(
            for: localFileURL,
            cacheKey: cacheKey,
            forceRefresh: forceRefresh,
            sauceNAOApiKey: sauceNAOApiKey,
            pixivCookie: pixivCookie,
            auth: auth
        )
        return result.entry.matches
    }

    private func executeLiveOriginalSearch(
        for localFileURL: URL,
        auth: SiteAuthBundle
    ) async throws -> [OriginalSearchMatch] {
        guard let queryJPEG = Self.makeSearchThumbnailJPEG(at: localFileURL, maxPixel: 400, quality: 0.85) else {
            throw NSError(domain: "OriginalImageSearcher", code: -1, userInfo: [
                NSLocalizedDescriptionKey: "无法读取本地图片生成搜索指纹"
            ])
        }

        async let iqdbTask = searchViaIQDBAndDeepResolve(jpegData: queryJPEG, auth: auth)
        async let sauceTask = searchViaSauceNAOAPI(jpegData: queryJPEG, auth: auth)
        async let traceTask = searchViaTraceMoe(jpegData: queryJPEG)

        let iqdbResults = (try? await iqdbTask) ?? []
        let sauceResults = (try? await sauceTask) ?? []
        let traceResults = (try? await traceTask) ?? []

        // 1. 强化多维去重（同一原图直链、同一站点帖子 ID 或规范化出处 URL 合并保留信息更完整的一条）
        let deduplicated = Self.deduplicateMatches(sauceResults + iqdbResults + traceResults)

        // 2. 并发执行超轻量 32KB 文件头预检，在排序前补全每个可下载源的精确像素尺寸、真无损魔数编码与字节密度
        let enriched = await enrichMatchesWithRemoteSpecs(deduplicated, auth: auth)

        // 3. 按「真实画质硬指标优先（分辨率 > 无损编码世代 > 有损码率密度 > 原始画师首发平台 > 相似度）」拍定最优顺序
        return Self.sortMatchesByQuality(enriched)
    }

    /// 候选结果规范化去重：若两条记录指向同一原图或同一图站帖子，保留含高清直链/规格信息更完整的一条
    public static func deduplicateMatches(_ rawMatches: [OriginalSearchMatch]) -> [OriginalSearchMatch] {
        var result: [OriginalSearchMatch] = []
        var keyToIndex: [String: Int] = [:]

        func normalizeURLKey(_ urlStr: String) -> String {
            var s = urlStr.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if s.hasPrefix("https://") { s.removeFirst(8) }
            else if s.hasPrefix("http://") { s.removeFirst(7) }
            if s.hasPrefix("www.") { s.removeFirst(4) }
            while s.hasSuffix("/") { s.removeLast() }
            return s
        }

        func completenessScore(_ item: OriginalSearchMatch) -> Int {
            var score = 0
            if item.hdImageUrl != nil { score += 100 }
            if item.pixelWidth != nil && item.pixelHeight != nil { score += 30 }
            if item.fileSizeBytes != nil { score += 20 }
            if item.remoteEncoding != .unknown { score += 15 }
            if item.authorName?.isEmpty == false { score += 10 }
            if item.authorId?.isEmpty == false { score += 5 }
            score += min(item.tags.count, 10)
            return score
        }

        for item in rawMatches {
            var candidateKeys: [String] = []
            if let hd = item.hdImageUrl, !hd.isEmpty {
                candidateKeys.append("hd:" + normalizeURLKey(hd))
            }
            candidateKeys.append("page:" + normalizeURLKey(item.sourcePageUrl))
            if let artId = item.artworkId, !artId.isEmpty {
                let hostKey = URL(string: item.sourcePageUrl)?.host?.lowercased().replacingOccurrences(of: "www.", with: "") ?? item.platform.rawValue
                candidateKeys.append("art:\(hostKey)#\(artId.lowercased())")
            }

            if let existingIdx = candidateKeys.compactMap({ keyToIndex[$0] }).first {
                if completenessScore(item) > completenessScore(result[existingIdx]) {
                    result[existingIdx] = item
                }
                for k in candidateKeys { keyToIndex[k] = existingIdx }
            } else {
                let newIdx = result.count
                result.append(item)
                for k in candidateKeys { keyToIndex[k] = newIdx }
            }
        }
        return result
    }

    /// 按「哪个画质更好排最前」的多维画质智能排序算法
    public static func sortMatchesByQuality(_ matches: [OriginalSearchMatch]) -> [OriginalSearchMatch] {
        matches.sorted { lhs, rhs in
            let lhsHasHD = (lhs.hdImageUrl?.isEmpty == false)
            let rhsHasHD = (rhs.hdImageUrl?.isEmpty == false)

            // 1. 优先可信同图可下载梯队（具备高清原图直链且相似度 >= 80%）> 普通可下载直链 > 仅网页溯源链接
            let lhsTier = lhsHasHD ? (lhs.similarityPercent >= 80 ? 2 : 1) : 0
            let rhsTier = rhsHasHD ? (rhs.similarityPercent >= 80 ? 2 : 1) : 0
            if lhsTier != rhsTier {
                return lhsTier > rhsTier
            }

            // 2. 在同一梯队内，若双方相似度相差悬殊（> 14%，可能其一是低相关近似构图），高相似优先
            if abs(lhs.similarityPercent - rhs.similarityPercent) > 14 {
                return lhs.similarityPercent > rhs.similarityPercent
            }

            // 3. 分辨率总像素比拼（相差超过 4% 即视为更高清晰度/未裁切版本，绝对优先！）
            let lhsPixels = Int64(lhs.pixelWidth ?? 0) * Int64(lhs.pixelHeight ?? 0)
            let rhsPixels = Int64(rhs.pixelWidth ?? 0) * Int64(rhs.pixelHeight ?? 0)
            if lhsPixels != rhsPixels {
                let maxPx = max(lhsPixels, rhsPixels)
                if lhsPixels == 0 || rhsPixels == 0 || abs(lhsPixels - rhsPixels) > (maxPx * 4 / 100) {
                    return lhsPixels > rhsPixels
                }
            }

            // 4. 同分辨率量级下，比拼编码无损度世代（真无损 PNG/WebP > 现代有损 > 传统有损 JPG > 未知）
            if lhs.remoteEncoding.qualityRankWeight != rhs.remoteEncoding.qualityRankWeight {
                return lhs.remoteEncoding.qualityRankWeight > rhs.remoteEncoding.qualityRankWeight
            }

            // 5. 同分辨率且均为有损编码（如两个 JPG 源）时，码率/字节体积显著更高（高出 12% 以上）的高保真母版优先
            if lhs.remoteEncoding.isLossy && rhs.remoteEncoding.isLossy,
               let lBytes = lhs.fileSizeBytes, let rBytes = rhs.fileSizeBytes,
               lBytes > 0, rBytes > 0 {
                let maxBytes = max(lBytes, rBytes)
                if abs(lBytes - rBytes) > (maxBytes * 12 / 100) {
                    return lBytes > rBytes
                }
            }

            // 6. 画质指标相当（如均为 4K 真无损 PNG）时，Pixiv 原始画师首发站优先于二传镜像站
            let lhsPixiv = (lhs.platform == .pixiv) ? 1 : 0
            let rhsPixiv = (rhs.platform == .pixiv) ? 1 : 0
            if lhsPixiv != rhsPixiv {
                return lhsPixiv > rhsPixiv
            }

            // 7. 最后按相似度与已知字节数决胜
            if lhs.similarityPercent != rhs.similarityPercent {
                return lhs.similarityPercent > rhs.similarityPercent
            }
            return (lhs.fileSizeBytes ?? 0) > (rhs.fileSizeBytes ?? 0)
        }
    }

    /// 并发对前 8 条含有原图直链的候选结果做 32KB 头部流式嗅探（不跑整图流量，3.2s 超时静默兜底）
    private func enrichMatchesWithRemoteSpecs(_ matches: [OriginalSearchMatch], auth: SiteAuthBundle) async -> [OriginalSearchMatch] {
        guard !matches.isEmpty else { return [] }
        var output = matches
        let probeIndices = matches.indices.filter { matches[$0].hdImageUrl != nil }.prefix(8)
        guard !probeIndices.isEmpty else { return output }

        await withTaskGroup(of: (Int, OriginalSearchMatch).self) { group in
            for idx in probeIndices {
                let item = matches[idx]
                group.addTask {
                    let probed = await Self.probeSingleMatchRemoteHeader(item, auth: auth)
                    return (idx, probed)
                }
            }
            for await (idx, updated) in group {
                output[idx] = updated
            }
        }
        return output
    }

    private static func probeSingleMatchRemoteHeader(_ match: OriginalSearchMatch, auth: SiteAuthBundle) async -> OriginalSearchMatch {
        guard let hdStr = match.hdImageUrl, let url = URL(string: hdStr) else {
            return match
        }
        // 若已知精确宽高、真实编码且已知文件字节数，则无需额外网络请求
        if match.pixelWidth != nil, match.pixelHeight != nil,
           match.fileSizeBytes != nil, match.remoteEncoding != .unknown {
            return match
        }

        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 3.2
        auth.applyScopedDownloadAuth(to: &req, targetURL: url)
        req.setValue("bytes=0-32767", forHTTPHeaderField: "Range")
        if let ref = match.referer, !ref.isEmpty {
            req.setValue(ref, forHTTPHeaderField: "Referer")
        } else if hdStr.contains("pximg.net") {
            req.setValue("https://www.pixiv.net/", forHTTPHeaderField: "Referer")
        }

        do {
            let (asyncBytes, resp) = try await URLSession.shared.bytes(for: req)
            guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                return match
            }

            var headerBuffer = Data()
            headerBuffer.reserveCapacity(32768)
            for try await byte in asyncBytes {
                headerBuffer.append(byte)
                if headerBuffer.count >= 32768 {
                    break
                }
            }

            var detectedTotalBytes = match.fileSizeBytes
            if detectedTotalBytes == nil {
                if let contentRange = http.value(forHTTPHeaderField: "Content-Range"),
                   let totalStr = contentRange.split(separator: "/").last,
                   let totalVal = Int64(totalStr.trimmingCharacters(in: .whitespaces)),
                   totalVal > 0 {
                    detectedTotalBytes = totalVal
                } else if http.statusCode == 200 && http.expectedContentLength > 0 {
                    detectedTotalBytes = http.expectedContentLength
                }
            }

            let detectedEncoding = StorageService.detectImageEncodingQuality(
                from: headerBuffer,
                fallbackExtension: url.pathExtension
            )

            var detectedW = match.pixelWidth
            var detectedH = match.pixelHeight
            if (detectedW == nil || detectedH == nil) && !headerBuffer.isEmpty {
                let incSrc = CGImageSourceCreateIncremental(nil)
                CGImageSourceUpdateData(incSrc, headerBuffer as CFData, false)
                if let props = CGImageSourceCopyPropertiesAtIndex(incSrc, 0, nil) as? [CFString: Any],
                   let w = props[kCGImagePropertyPixelWidth] as? Int,
                   let h = props[kCGImagePropertyPixelHeight] as? Int,
                   w > 0, h > 0 {
                    detectedW = w
                    detectedH = h
                }
            }

            return OriginalSearchMatch(
                id: match.id,
                engineBadge: match.engineBadge,
                similarityPercent: match.similarityPercent,
                title: match.title,
                authorName: match.authorName,
                authorId: match.authorId,
                platform: match.platform,
                artworkId: match.artworkId,
                sourcePageUrl: match.sourcePageUrl,
                hdImageUrl: match.hdImageUrl,
                previewImageUrl: match.previewImageUrl,
                fallbackPreviewUrl: match.fallbackPreviewUrl,
                referer: match.referer,
                pixelWidth: detectedW,
                pixelHeight: detectedH,
                fileSizeBytes: detectedTotalBytes,
                remoteEncoding: detectedEncoding != .unknown ? detectedEncoding : match.remoteEncoding,
                tags: match.tags
            )
        } catch {
            return match
        }
    }

    // MARK: - 浏览器五大视觉引擎一键免选文件直达（基于 Yandex 官方 CBIR 通道 + 30 分钟特征复用缓存）

    public func buildExternalEngineSearchURL(
        engine: ExternalVisualSearchEngine,
        for localFileURL: URL,
        cacheKey: String? = nil
    ) async throws -> URL {
        let resolvedKey = Self.resolveCacheKey(explicitKey: cacheKey, fileURL: localFileURL) ?? localFileURL.standardizedFileURL.path
        let token: CachedYandexCBIRToken

        if let cachedToken = yandexCBIRCache[resolvedKey],
           Date().timeIntervalSince(cachedToken.uploadedAt) < 1800 {
            token = cachedToken
        } else {
            guard let uploadJPEG = Self.makeSearchThumbnailJPEG(at: localFileURL, maxPixel: 1080, quality: 0.88) else {
                throw URLError(.cannotDecodeContentData)
            }

            let endpoint = URL(string: "https://yandex.com/images-apphost/image-download?cbird=111&images_avatars_size=preview&images_avatars_namespace=images-cbir")!
            var req = URLRequest(url: endpoint)
            req.httpMethod = "POST"
            req.timeoutInterval = 15.0
            req.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
            req.setValue("image/jpeg", forHTTPHeaderField: "Content-Type")
            req.httpBody = uploadJPEG

            let (data, _) = try await URLSession.shared.data(for: req)

            struct YandexCBIRResp: Decodable {
                struct Sizes: Decodable {
                    struct Node: Decodable { let path: String? }
                    let orig: Node?
                }
                let cbir_id: String?
                let url: String?
                let sizes: Sizes?
            }

            let parsed = try JSONDecoder().decode(YandexCBIRResp.self, from: data)
            let freshToken = CachedYandexCBIRToken(
                cbirId: parsed.cbir_id,
                publicImgPath: parsed.sizes?.orig?.path ?? parsed.url,
                uploadedAt: Date()
            )
            yandexCBIRCache[resolvedKey] = freshToken
            token = freshToken
        }

        if engine == .yandexMaxRes, let cbirId = token.cbirId,
           let directYandex = URL(string: "https://yandex.com/images/search?rpt=imageview&cbir_id=\(cbirId)") {
            return directYandex
        }

        guard let publicImgPath = token.publicImgPath,
              let encoded = publicImgPath.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)?.replacingOccurrences(of: "&", with: "%26") else {
            throw URLError(.badServerResponse)
        }

        let urlStr: String
        switch engine {
        case .yandexMaxRes:
            urlStr = "https://yandex.com/images/search?rpt=imageview&url=\(encoded)"
        case .googleLens:
            urlStr = "https://lens.google.com/uploadbyurl?url=\(encoded)"
        case .sauceNAOWeb:
            urlStr = "https://saucenao.com/search.php?url=\(encoded)"
        case .bingVisual:
            urlStr = "https://www.bing.com/images/search?view=detailv2&iss=sbi&q=imgurl:\(encoded)"
        case .tinEye:
            urlStr = "https://tineye.com/search?url=\(encoded)"
        }

        guard let finalURL = URL(string: urlStr) else {
            throw URLError(.badURL)
        }
        return finalURL
    }

    // MARK: - 通道 1：IQDB 多图站聚合 + Danbooru / Yande.re / Konachan / Pixiv 四级穿透

    private func searchViaIQDBAndDeepResolve(jpegData: Data, auth: SiteAuthBundle) async throws -> [OriginalSearchMatch] {
        let boundary = "----AuraWallIQDBBoundary\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))"
        var body = Data()
        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"file\"; filename=\"query.jpg\"\r\n".data(using: .utf8)!)
        body.append("Content-Type: image/jpeg\r\n\r\n".data(using: .utf8)!)
        body.append(jpegData)
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)

        var req = URLRequest(url: URL(string: "https://iqdb.org/")!)
        req.httpMethod = "POST"
        req.timeoutInterval = 18.0
        req.setValue(auth.effectiveUserAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        req.httpBody = body

        let (data, _) = try await URLSession.shared.data(for: req)
        guard let html = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .ascii) else {
            return []
        }

        let rawHits = Self.parseIQDBHTMLMatches(html)
        guard !rawHits.isEmpty else { return [] }

        let targetHits = Array(rawHits.prefix(6))
        var indexedGroups: [(Int, [OriginalSearchMatch])] = []

        await withTaskGroup(of: (Int, [OriginalSearchMatch]).self) { group in
            for (index, hit) in targetHits.enumerated() {
                group.addTask {
                    let resolvedList = await self.resolveSingleIQDBHit(hit, auth: auth)
                    return (index, resolvedList)
                }
            }
            for await pair in group {
                indexedGroups.append(pair)
            }
        }

        indexedGroups.sort { $0.0 < $1.0 }
        return indexedGroups.flatMap(\.1)
    }

    private func resolveSingleIQDBHit(_ hit: IQDBRawHit, auth: SiteAuthBundle) async -> [OriginalSearchMatch] {
        // 1a. 深度解析 Danbooru 帖子无损原图与上游 Pixiv ID（兼容 /posts/<id> 与旧版 /post/show/<id>）
        if hit.href.contains("danbooru.donmai.us/"),
           let postId = Self.firstRegexCapture(#"/post(?:s|/show)/(\d+)"#, in: hit.href),
           let resolved = await resolveDanbooruPost(
               postId: postId,
               similarity: hit.similarity,
               fallbackThumb: hit.thumbnailUrl,
               auth: auth
           ) {
            return [resolved.upstreamPixiv, resolved.booruMatch].compactMap { $0 }
        }

        // 1b. 深度解析 Yande.re / Konachan 帖子无损原图与上游 Pixiv 出处
        if (hit.href.contains("yande.re/post/show/") || hit.href.contains("konachan.com/post/show/") || hit.href.contains("konachan.net/post/show/")),
           let postId = Self.firstRegexCapture(#"/post/show/(\d+)"#, in: hit.href) {
            let host = hit.href.contains("yande.re") ? "yande.re" : "konachan.com"
            if let resolved = await resolveMoebooruPost(
                host: host,
                postId: postId,
                similarity: hit.similarity,
                fallbackThumb: hit.thumbnailUrl,
                auth: auth
            ) {
                return [resolved.upstreamPixiv, resolved.booruMatch].compactMap { $0 }
            }
        }

        // 1c. 深度解析 Zerochan 官方公开 JSON 原图直链与精确体积
        if hit.href.contains("zerochan.net/"),
           let zcId = Self.firstRegexCapture(#"zerochan\.net/(?:full/)?(\d+)"#, in: hit.href),
           let resolved = await resolveZerochanPost(
               postId: zcId,
               similarity: hit.similarity,
               fallbackThumb: hit.thumbnailUrl
           ) {
            return [resolved]
        }

        // 1d. 深度解析 E-Shuushuu 官方 v1 JSON API 无损原图与上游出处
        if hit.href.contains("e-shuushuu.net/"),
           let esId = Self.firstRegexCapture(#"e-shuushuu\.net/images?/(\d+)"#, in: hit.href),
           let resolved = await resolveEShuushuuPost(
               imageId: esId,
               similarity: hit.similarity,
               fallbackThumb: hit.thumbnailUrl,
               auth: auth
           ) {
            return [resolved.upstreamPixiv, resolved.booruMatch].compactMap { $0 }
        }

        // 1e. 深度解析 Gelbooru 原图直链与上游 Pixiv 出处（支持 s=view&id=<id> 页面提取及 md5 跨库反查）
        if hit.href.contains("gelbooru.com/"),
           let resolved = await resolveGelbooruHit(hit: hit, auth: auth) {
            return [resolved.upstreamPixiv, resolved.booruMatch].compactMap { $0 }
        }

        // 1f. 其他无公开免鉴权接口图站（如 Sankaku / Anime-Pictures）尝试按缩略图 MD5 跨查 Danbooru 无损源，失败再回退为网页溯源卡片
        if let md5 = Self.extract32HexMD5(from: hit.href) ?? hit.thumbnailUrl.flatMap({ Self.extract32HexMD5(from: $0) }),
           let crossResolved = await resolveViaDanbooruMD5Lookup(
               md5: md5,
               similarity: hit.similarity,
               fallbackThumb: hit.thumbnailUrl,
               auth: auth
           ) {
            return [crossResolved.upstreamPixiv, crossResolved.booruMatch].compactMap { $0 }
        }

        return [OriginalSearchMatch(
            engineBadge: "IQDB · \(hit.siteName)",
            similarityPercent: hit.similarity,
            title: "\(hit.siteName) 匹配原帖",
            platform: .web,
            sourcePageUrl: hit.href,
            previewImageUrl: hit.thumbnailUrl,
            fallbackPreviewUrl: hit.thumbnailUrl,
            pixelWidth: hit.width,
            pixelHeight: hit.height,
            tags: hit.altTags
        )]
    }

    public struct IQDBRawHit: Sendable {
        public let href: String
        public let siteName: String
        public let similarity: Int
        public let width: Int?
        public let height: Int?
        public let thumbnailUrl: String?
        public let altTags: [String]
    }

    public static func parseIQDBHTMLMatches(_ html: String) -> [IQDBRawHit] {
        let tablePattern = #"<th>(?:Best match|Additional match|Possible match)</th>.*?</table>"#
        guard let tableRegex = try? NSRegularExpression(pattern: tablePattern, options: [.dotMatchesLineSeparators]) else {
            return []
        }

        let nsRange = NSRange(html.startIndex..., in: html)
        let matches = tableRegex.matches(in: html, range: nsRange)
        var hits: [IQDBRawHit] = []

        for m in matches {
            guard let r = Range(m.range, in: html) else { continue }
            let block = String(html[r])

            guard let simStr = firstRegexCapture(#"(\d+)%\s*similarity"#, in: block),
                  let sim = Int(simStr), sim >= 70 else { continue }

            guard var href = firstRegexCapture(#"<a\s+href=["']([^"']+)["']"#, in: block) else { continue }
            if href.hasPrefix("//") { href = "https:" + href }

            var width: Int? = nil
            var height: Int? = nil
            if let regex = try? NSRegularExpression(pattern: #"(\d+)\s*[×x]\s*(\d+)"#),
               let dm = regex.firstMatch(in: block, range: NSRange(block.startIndex..., in: block)),
               let wr = Range(dm.range(at: 1), in: block),
               let hr = Range(dm.range(at: 2), in: block) {
                width = Int(block[wr])
                height = Int(block[hr])
            }

            let host = URL(string: href)?.host?.replacingOccurrences(of: "www.", with: "") ?? "ImageBoard"
            var thumbUrl: String? = nil
            if var rawSrc = firstRegexCapture(#"<img[^>]+src=["']([^"']+)["']"#, in: block) {
                if rawSrc.hasPrefix("//") {
                    rawSrc = "https:" + rawSrc
                } else if rawSrc.hasPrefix("/") {
                    rawSrc = "https://iqdb.org" + rawSrc
                }
                thumbUrl = rawSrc
            }

            var altTags: [String] = []
            if let tagsPart = firstRegexCapture(#"Tags:\s*([^"']+)"#, in: block) {
                altTags = tagsPart.split(separator: " ").prefix(10).map { String($0).replacingOccurrences(of: "_", with: " ") }
            }

            hits.append(IQDBRawHit(
                href: href,
                siteName: host,
                similarity: sim,
                width: width,
                height: height,
                thumbnailUrl: thumbUrl,
                altTags: altTags
            ))
        }
        return hits
    }

    private func resolveDanbooruPost(
        postId: String,
        similarity: Int,
        fallbackThumb: String?,
        auth: SiteAuthBundle
    ) async -> (booruMatch: OriginalSearchMatch, upstreamPixiv: OriginalSearchMatch?)? {
        guard let url = URL(string: "https://danbooru.donmai.us/posts/\(postId).json") else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = 10.0
        auth.applyDanbooruHeaders(to: &req)

        guard let (data, _) = try? await URLSession.shared.data(for: req) else { return nil }

        struct DanbooruPost: Decodable {
            let id: Int
            let image_width: Int?
            let image_height: Int?
            let file_size: Int64?
            let file_ext: String?
            let file_url: String?
            let large_file_url: String?
            let preview_file_url: String?
            let pixiv_id: Int?
            let source: String?
            let tag_string_artist: String?
            let tag_string_character: String?
            let tag_string_copyright: String?
            let tag_string_general: String?
        }

        guard let post = try? JSONDecoder().decode(DanbooruPost.self, from: data) else { return nil }

        let rawFirstArtistTag = post.tag_string_artist?.split(separator: " ").first.map(String.init)
        let artist = post.tag_string_artist?.replacingOccurrences(of: "_", with: " ")
        let charTag = post.tag_string_character?.split(separator: " ").first.map { String($0).replacingOccurrences(of: "_", with: " ") }
        let copyTag = post.tag_string_copyright?.split(separator: " ").first.map { String($0).replacingOccurrences(of: "_", with: " ") }

        var tags: [String] = []
        for rawGroup in [post.tag_string_copyright, post.tag_string_character, post.tag_string_general] {
            if let g = rawGroup {
                for tok in g.split(separator: " ").prefix(5) {
                    let clean = String(tok).replacingOccurrences(of: "_", with: " ")
                    if !clean.isEmpty && !tags.contains(clean) { tags.append(clean) }
                }
            }
        }

        let titleParts = [charTag, copyTag].compactMap { $0 }.filter { !$0.isEmpty }
        let booruTitle = titleParts.isEmpty ? "Danbooru #\(postId)" : titleParts.joined(separator: " · ").capitalized

        // 若存在上游 Pixiv ID，自动追查 Pixiv 原始画师命名、无损 img-original 直链与官方中文标签！
        let booruPreview = post.large_file_url ?? post.preview_file_url ?? fallbackThumb ?? post.file_url
        let booruFallback = post.preview_file_url ?? fallbackThumb
        var upstreamPixiv: OriginalSearchMatch? = nil
        let pxIdStr = post.pixiv_id.map(String.init) ?? post.source.flatMap { PlatformMetadataFetcher.extractPixivIdFromSourceURL($0) }
        if let pxId = pxIdStr,
           let pxMeta = try? await PlatformMetadataFetcher.shared.fetchPixivMetadata(illustId: pxId, auth: auth) {
            upstreamPixiv = OriginalSearchMatch(
                engineBadge: "✦ Pixiv 原始画师出处",
                similarityPercent: similarity,
                title: pxMeta.originalTitle ?? booruTitle,
                authorName: pxMeta.authorName ?? artist,
                authorId: pxMeta.authorId,
                platform: .pixiv,
                artworkId: pxId,
                sourcePageUrl: pxMeta.sourcePageUrl,
                hdImageUrl: pxMeta.originalImageUrl,
                previewImageUrl: pxMeta.previewImageUrl ?? booruPreview,
                fallbackPreviewUrl: booruFallback,
                referer: "https://www.pixiv.net/",
                pixelWidth: pxMeta.pixelWidth,
                pixelHeight: pxMeta.pixelHeight,
                tags: pxMeta.tags
            )
        }

        let rawExt = (post.file_ext ?? (post.file_url as NSString?)?.pathExtension ?? "").lowercased()
        let isStaticOriginal = StorageService.supportedExtensions.contains(rawExt)
        let candidateHD: String? = {
            if isStaticOriginal, let f = post.file_url { return f }
            if let large = post.large_file_url,
               StorageService.supportedExtensions.contains((large as NSString).pathExtension.lowercased()) {
                return large
            }
            return nil
        }()

        let booruEncoding = StorageService.detectImageEncodingQuality(
            from: Data(),
            fallbackExtension: isStaticOriginal ? rawExt : (candidateHD as NSString?)?.pathExtension
        )
        let booruMatch = OriginalSearchMatch(
            engineBadge: "Danbooru 无损高清源",
            similarityPercent: similarity,
            title: upstreamPixiv?.title ?? booruTitle,
            authorName: upstreamPixiv?.authorName ?? artist,
            authorId: rawFirstArtistTag,
            platform: .web,
            artworkId: postId,
            sourcePageUrl: "https://danbooru.donmai.us/posts/\(postId)",
            hdImageUrl: candidateHD,
            previewImageUrl: booruPreview,
            fallbackPreviewUrl: booruFallback,
            referer: "https://danbooru.donmai.us/",
            pixelWidth: post.image_width,
            pixelHeight: post.image_height,
            fileSizeBytes: isStaticOriginal ? post.file_size : nil,
            remoteEncoding: booruEncoding,
            tags: upstreamPixiv?.tags.isEmpty == false ? upstreamPixiv!.tags : tags
        )
        return (booruMatch, upstreamPixiv)
    }

    /// 通过 32 位图片 MD5 跨查 Danbooru 公开 API 获取无损原图直链与上游 Pixiv 出处
    private func resolveViaDanbooruMD5Lookup(
        md5: String,
        similarity: Int,
        fallbackThumb: String?,
        auth: SiteAuthBundle
    ) async -> (booruMatch: OriginalSearchMatch, upstreamPixiv: OriginalSearchMatch?)? {
        guard let url = URL(string: "https://danbooru.donmai.us/posts.json?tags=md5:\(md5)&limit=1") else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = 8.0
        auth.applyDanbooruHeaders(to: &req)

        struct MD5HitItem: Decodable { let id: Int }
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let first = (try? JSONDecoder().decode([MD5HitItem].self, from: data))?.first else {
            return nil
        }
        return await resolveDanbooruPost(
            postId: String(first.id),
            similarity: similarity,
            fallbackThumb: fallbackThumb,
            auth: auth
        )
    }

    /// 深度解析 Zerochan 公开 JSON 接口（获取 full 原图直链、精确字节体积与标签）
    private func resolveZerochanPost(
        postId: String,
        similarity: Int,
        fallbackThumb: String?
    ) async -> OriginalSearchMatch? {
        guard let url = URL(string: "https://www.zerochan.net/\(postId)?json") else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = 10.0
        req.setValue(SiteCredentialService.apiClientUserAgent, forHTTPHeaderField: "User-Agent")

        struct ZerochanPost: Decodable {
            let id: Int
            let small: String?
            let large: String?
            let full: String?
            let width: Int?
            let height: Int?
            let size: Int64?
            let primary: String?
            let tags: [String]?
        }

        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let post = try? JSONDecoder().decode(ZerochanPost.self, from: data),
              let fullURL = post.full, !fullURL.isEmpty else {
            return nil
        }

        let cleanTags = Array((post.tags ?? []).prefix(12))
        let title = (post.primary?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            ?? "Zerochan #\(postId)"
        let encoding = StorageService.detectImageEncodingQuality(
            from: Data(),
            fallbackExtension: (fullURL as NSString).pathExtension
        )

        return OriginalSearchMatch(
            engineBadge: "Zerochan 高清原图库",
            similarityPercent: similarity,
            title: title,
            platform: .web,
            artworkId: postId,
            sourcePageUrl: "https://www.zerochan.net/\(postId)",
            hdImageUrl: fullURL,
            previewImageUrl: post.large ?? post.small ?? fallbackThumb,
            fallbackPreviewUrl: fallbackThumb ?? post.small,
            referer: "https://www.zerochan.net/",
            pixelWidth: post.width,
            pixelHeight: post.height,
            fileSizeBytes: post.size,
            remoteEncoding: encoding,
            tags: cleanTags
        )
    }

    /// 深度解析 E-Shuushuu 官方 v1 JSON API（获取无损原图直链、精确体积、画师与角色标签）
    private func resolveEShuushuuPost(
        imageId: String,
        similarity: Int,
        fallbackThumb: String?,
        auth: SiteAuthBundle
    ) async -> (booruMatch: OriginalSearchMatch, upstreamPixiv: OriginalSearchMatch?)? {
        guard let url = URL(string: "https://e-shuushuu.net/api/v1/images/\(imageId)") else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = 10.0
        req.setValue(SiteCredentialService.apiClientUserAgent, forHTTPHeaderField: "User-Agent")

        struct EShuushuuTag: Decodable {
            let title: String
            let type_name: String?
        }
        struct EShuushuuPost: Decodable {
            let image_id: Int
            let ext: String?
            let filesize: Int64?
            let width: Int?
            let height: Int?
            let source_url: String?
            let url: String?
            let thumbnail_url: String?
            let medium_url: String?
            let tags: [EShuushuuTag]?
        }

        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let post = try? JSONDecoder().decode(EShuushuuPost.self, from: data),
              let fullURL = post.url, !fullURL.isEmpty else {
            return nil
        }

        let tagItems = post.tags ?? []
        let artist = tagItems.first(where: { $0.type_name?.lowercased() == "artist" })?.title
        let charName = tagItems.first(where: { $0.type_name?.lowercased() == "character" })?.title
        let srcWork = tagItems.first(where: { $0.type_name?.lowercased() == "source" })?.title
        let cleanTags = Array(tagItems.map(\.title).prefix(12))

        let titleParts = [charName, srcWork].compactMap { $0 }.filter { !$0.isEmpty }
        let baseTitle = titleParts.isEmpty ? "e-shuushuu #\(imageId)" : titleParts.joined(separator: " · ")
        let preview = post.medium_url ?? post.thumbnail_url ?? fallbackThumb ?? fullURL

        var upstreamPixiv: OriginalSearchMatch? = nil
        if let src = post.source_url,
           let pxId = PlatformMetadataFetcher.extractPixivIdFromSourceURL(src),
           let pxMeta = try? await PlatformMetadataFetcher.shared.fetchPixivMetadata(illustId: pxId, auth: auth) {
            upstreamPixiv = OriginalSearchMatch(
                engineBadge: "✦ Pixiv 原始画师出处",
                similarityPercent: similarity,
                title: pxMeta.originalTitle ?? baseTitle,
                authorName: pxMeta.authorName ?? artist,
                authorId: pxMeta.authorId,
                platform: .pixiv,
                artworkId: pxId,
                sourcePageUrl: pxMeta.sourcePageUrl,
                hdImageUrl: pxMeta.originalImageUrl,
                previewImageUrl: pxMeta.previewImageUrl ?? preview,
                fallbackPreviewUrl: fallbackThumb,
                referer: "https://www.pixiv.net/",
                pixelWidth: pxMeta.pixelWidth,
                pixelHeight: pxMeta.pixelHeight,
                tags: pxMeta.tags
            )
        }

        let encoding = StorageService.detectImageEncodingQuality(
            from: Data(),
            fallbackExtension: post.ext ?? (fullURL as NSString).pathExtension
        )
        let match = OriginalSearchMatch(
            engineBadge: "e-shuushuu 原图库",
            similarityPercent: similarity,
            title: upstreamPixiv?.title ?? baseTitle,
            authorName: upstreamPixiv?.authorName ?? artist,
            authorId: artist,
            platform: .web,
            artworkId: imageId,
            sourcePageUrl: "https://e-shuushuu.net/images/\(imageId)",
            hdImageUrl: fullURL,
            previewImageUrl: preview,
            fallbackPreviewUrl: fallbackThumb,
            referer: "https://e-shuushuu.net/",
            pixelWidth: post.width,
            pixelHeight: post.height,
            fileSizeBytes: post.filesize,
            remoteEncoding: encoding,
            tags: upstreamPixiv?.tags.isEmpty == false ? upstreamPixiv!.tags : cleanTags
        )
        return (match, upstreamPixiv)
    }

    /// 深度解析 Gelbooru 命中项（支持详情页 Original image 提取 + Pixiv 穿透 + MD5 跨查回退）
    private func resolveGelbooruHit(
        hit: IQDBRawHit,
        auth: SiteAuthBundle
    ) async -> (booruMatch: OriginalSearchMatch, upstreamPixiv: OriginalSearchMatch?)? {
        if let postId = Self.firstRegexCapture(#"[?&]id=(\d+)"#, in: hit.href),
           let pageURL = URL(string: "https://gelbooru.com/index.php?page=post&s=view&id=\(postId)") {
            var req = URLRequest(url: pageURL)
            req.timeoutInterval = 10.0
            req.setValue(SiteCredentialService.apiClientUserAgent, forHTTPHeaderField: "User-Agent")

            if let (data, _) = try? await URLSession.shared.data(for: req),
               let html = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .ascii) {
                let rawOriginal = Self.firstRegexCapture(#"<a\s+href=["']([^"']+)["'][^>]*>\s*Original image\s*</a>"#, in: html)
                    ?? Self.firstRegexCapture(#"<meta\s+property=["']og:image["']\s+content=["']([^"']+)["']"#, in: html)

                if var origURL = rawOriginal?.replacingOccurrences(of: "&amp;", with: "&") {
                    if origURL.hasPrefix("//") { origURL = "https:" + origURL }
                    // 修正部分 og:image 中双斜杠路径（如 gelbooru.com//images/...）
                    origURL = origURL.replacingOccurrences(of: ".com//images/", with: ".com/images/")

                    var parsedW = hit.width
                    var parsedH = hit.height
                    if let dimMatch = try? NSRegularExpression(pattern: #"Size:\s*(\d+)\s*[x×]\s*(\d+)"#, options: .caseInsensitive)
                        .firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
                       let wr = Range(dimMatch.range(at: 1), in: html),
                       let hr = Range(dimMatch.range(at: 2), in: html) {
                        parsedW = Int(html[wr]) ?? parsedW
                        parsedH = Int(html[hr]) ?? parsedH
                    }

                    var upstreamPixiv: OriginalSearchMatch? = nil
                    if let srcHref = Self.firstRegexCapture(#"Source:\s*<a\s+href=["']([^"']+)["']"#, in: html),
                       let pxId = PlatformMetadataFetcher.extractPixivIdFromSourceURL(srcHref),
                       let pxMeta = try? await PlatformMetadataFetcher.shared.fetchPixivMetadata(illustId: pxId, auth: auth) {
                        upstreamPixiv = OriginalSearchMatch(
                            engineBadge: "✦ Pixiv 原始画师出处",
                            similarityPercent: hit.similarity,
                            title: pxMeta.originalTitle ?? "Gelbooru #\(postId)",
                            authorName: pxMeta.authorName,
                            authorId: pxMeta.authorId,
                            platform: .pixiv,
                            artworkId: pxId,
                            sourcePageUrl: pxMeta.sourcePageUrl,
                            hdImageUrl: pxMeta.originalImageUrl,
                            previewImageUrl: pxMeta.previewImageUrl ?? hit.thumbnailUrl,
                            fallbackPreviewUrl: hit.thumbnailUrl,
                            referer: "https://www.pixiv.net/",
                            pixelWidth: pxMeta.pixelWidth,
                            pixelHeight: pxMeta.pixelHeight,
                            tags: pxMeta.tags
                        )
                    }

                    let encoding = StorageService.detectImageEncodingQuality(
                        from: Data(),
                        fallbackExtension: (origURL as NSString).pathExtension
                    )
                    let defaultTitle = hit.altTags.prefix(3).map(\.capitalized).joined(separator: " · ")
                    let gelMatch = OriginalSearchMatch(
                        engineBadge: "Gelbooru 原图源",
                        similarityPercent: hit.similarity,
                        title: upstreamPixiv?.title ?? (defaultTitle.isEmpty ? "Gelbooru #\(postId)" : defaultTitle),
                        authorName: upstreamPixiv?.authorName,
                        platform: .web,
                        artworkId: postId,
                        sourcePageUrl: pageURL.absoluteString,
                        hdImageUrl: origURL,
                        previewImageUrl: hit.thumbnailUrl ?? origURL,
                        fallbackPreviewUrl: hit.thumbnailUrl,
                        referer: "https://gelbooru.com/",
                        pixelWidth: parsedW,
                        pixelHeight: parsedH,
                        remoteEncoding: encoding,
                        tags: upstreamPixiv?.tags.isEmpty == false ? upstreamPixiv!.tags : hit.altTags
                    )
                    return (gelMatch, upstreamPixiv)
                }
            }
        }

        if let md5 = Self.extract32HexMD5(from: hit.href) ?? hit.thumbnailUrl.flatMap({ Self.extract32HexMD5(from: $0) }) {
            return await resolveViaDanbooruMD5Lookup(
                md5: md5,
                similarity: hit.similarity,
                fallbackThumb: hit.thumbnailUrl,
                auth: auth
            )
        }
        return nil
    }

    private static func extract32HexMD5(from text: String) -> String? {
        firstRegexCapture(#"(?:md5=|/)([0-9a-f]{32})(?:\.|&|$)"#, in: text.lowercased())
    }

    private func resolveMoebooruPost(
        host: String,
        postId: String,
        similarity: Int,
        fallbackThumb: String?,
        auth: SiteAuthBundle
    ) async -> (booruMatch: OriginalSearchMatch, upstreamPixiv: OriginalSearchMatch?)? {
        guard let url = URL(string: "https://\(host)/post.json?tags=id:\(postId)") else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = 10.0
        auth.applyMoebooruHeaders(to: &req, host: host)

        guard let (data, _) = try? await URLSession.shared.data(for: req) else { return nil }

        struct MoePost: Decodable {
            let id: Int
            let width: Int?
            let height: Int?
            let file_size: Int64?
            let file_ext: String?
            let file_url: String?
            let sample_url: String?
            let preview_url: String?
            let source: String?
            let author: String?
            let tags: String?
        }

        guard let post = (try? JSONDecoder().decode([MoePost].self, from: data))?.first else { return nil }
        let tags = (post.tags ?? "").split(separator: " ").prefix(12).map { String($0).replacingOccurrences(of: "_", with: " ") }
        let defaultTitle = tags.prefix(3).map(\.capitalized).joined(separator: " · ")

        let moePreview = post.sample_url ?? post.preview_url ?? fallbackThumb ?? post.file_url
        let moeFallback = post.preview_url ?? fallbackThumb

        var upstreamPixiv: OriginalSearchMatch? = nil
        if let src = post.source,
           let pxId = PlatformMetadataFetcher.extractPixivIdFromSourceURL(src),
           let pxMeta = try? await PlatformMetadataFetcher.shared.fetchPixivMetadata(illustId: pxId, auth: auth) {
            upstreamPixiv = OriginalSearchMatch(
                engineBadge: "✦ Pixiv 原始画师出处",
                similarityPercent: similarity,
                title: pxMeta.originalTitle ?? defaultTitle,
                authorName: pxMeta.authorName,
                authorId: pxMeta.authorId,
                platform: .pixiv,
                artworkId: pxId,
                sourcePageUrl: pxMeta.sourcePageUrl,
                hdImageUrl: pxMeta.originalImageUrl,
                previewImageUrl: pxMeta.previewImageUrl ?? moePreview,
                fallbackPreviewUrl: moeFallback,
                referer: "https://www.pixiv.net/",
                pixelWidth: pxMeta.pixelWidth,
                pixelHeight: pxMeta.pixelHeight,
                tags: pxMeta.tags
            )
        }

        let sourceLink = (post.source?.hasPrefix("http") == true) ? post.source! : "https://\(host)/post/show/\(postId)"
        let label = host.contains("yande") ? "Yande.re 无损原图库" : "Konachan 无损原图库"
        let moeEncoding = StorageService.detectImageEncodingQuality(
            from: Data(),
            fallbackExtension: post.file_ext ?? (post.file_url as NSString?)?.pathExtension
        )

        let booruAuthorId = (sourceLink.contains("pixiv.net") ? upstreamPixiv?.authorId : nil) ?? post.author
        let booruMatch = OriginalSearchMatch(
            engineBadge: label,
            similarityPercent: similarity,
            title: upstreamPixiv?.title ?? (defaultTitle.isEmpty ? "\(host) #\(postId)" : defaultTitle),
            authorName: upstreamPixiv?.authorName ?? post.author,
            authorId: booruAuthorId,
            platform: .konachan,
            artworkId: postId,
            sourcePageUrl: sourceLink,
            hdImageUrl: post.file_url,
            previewImageUrl: moePreview,
            fallbackPreviewUrl: moeFallback,
            referer: "https://\(host)/",
            pixelWidth: post.width,
            pixelHeight: post.height,
            fileSizeBytes: post.file_size,
            remoteEncoding: moeEncoding,
            tags: upstreamPixiv?.tags.isEmpty == false ? upstreamPixiv!.tags : tags
        )
        return (booruMatch, upstreamPixiv)
    }

    // MARK: - 通道 2：SauceNAO 官方 JSON API（填入免费 API Key 后激活亿级 Pixiv 直搜）

    private func searchViaSauceNAOAPI(jpegData: Data, auth: SiteAuthBundle) async throws -> [OriginalSearchMatch] {
        guard let key = auth.effectiveSauceNAOApiKey?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else {
            return []
        }

        let boundary = "----AuraWallSauceBoundary\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))"
        var body = Data()
        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"file\"; filename=\"query.jpg\"\r\n".data(using: .utf8)!)
        body.append("Content-Type: image/jpeg\r\n\r\n".data(using: .utf8)!)
        body.append(jpegData)
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)

        let encodedKey = key.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? key
        guard let url = URL(string: "https://saucenao.com/search.php?output_type=2&numres=5&api_key=\(encodedKey)") else {
            return []
        }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 15.0
        req.setValue(auth.effectiveUserAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        req.httpBody = body

        let (data, _) = try await URLSession.shared.data(for: req)

        struct SauceResp: Decodable {
            struct ResultItem: Decodable {
                struct Header: Decodable {
                    let similarity: String?
                    let index_name: String?
                    let thumbnail: String?
                }
                struct DataNode: Decodable {
                    let title: String?
                    let pixiv_id: Int?
                    let member_id: Int?
                    let danbooru_id: Int?
                    let yandere_id: Int?
                    let konachan_id: Int?
                    let member_name: String?
                    let creator: String?
                    let ext_urls: [String]?
                }
                let header: Header
                let data: DataNode
            }
            let results: [ResultItem]?
        }

        guard let parsed = try? JSONDecoder().decode(SauceResp.self, from: data),
              let list = parsed.results else { return [] }

        var matches: [OriginalSearchMatch] = []
        for item in list {
            let simDouble = Double(item.header.similarity ?? "0") ?? 0
            let sim = Int(round(simDouble))
            guard sim >= 68 else { continue }
            let sauceThumb = item.header.thumbnail

            if let pxId = item.data.pixiv_id {
                let pxIdStr = String(pxId)
                if let pxMeta = try? await PlatformMetadataFetcher.shared.fetchPixivMetadata(illustId: pxIdStr, auth: auth) {
                    matches.append(OriginalSearchMatch(
                        engineBadge: "SauceNAO · Pixiv 真原图",
                        similarityPercent: sim,
                        title: pxMeta.originalTitle ?? item.data.title ?? "Pixiv #\(pxIdStr)",
                        authorName: pxMeta.authorName ?? item.data.member_name,
                        authorId: pxMeta.authorId ?? item.data.member_id.map(String.init),
                        platform: .pixiv,
                        artworkId: pxIdStr,
                        sourcePageUrl: pxMeta.sourcePageUrl,
                        hdImageUrl: pxMeta.originalImageUrl,
                        previewImageUrl: pxMeta.previewImageUrl ?? sauceThumb,
                        fallbackPreviewUrl: sauceThumb,
                        referer: "https://www.pixiv.net/",
                        pixelWidth: pxMeta.pixelWidth,
                        pixelHeight: pxMeta.pixelHeight,
                        tags: pxMeta.tags
                    ))
                    continue
                }
            }

            if let danId = item.data.danbooru_id,
               let resolved = await resolveDanbooruPost(postId: String(danId), similarity: sim, fallbackThumb: sauceThumb, auth: auth) {
                if let px = resolved.upstreamPixiv { matches.append(px) }
                matches.append(resolved.booruMatch)
                continue
            }

            if let yanId = item.data.yandere_id,
               let resolved = await resolveMoebooruPost(host: "yande.re", postId: String(yanId), similarity: sim, fallbackThumb: sauceThumb, auth: auth) {
                if let px = resolved.upstreamPixiv { matches.append(px) }
                matches.append(resolved.booruMatch)
                continue
            }

            if let firstUrl = item.data.ext_urls?.first {
                matches.append(OriginalSearchMatch(
                    engineBadge: "SauceNAO 溯源",
                    similarityPercent: sim,
                    title: item.data.title ?? "原始画作匹配",
                    authorName: item.data.member_name ?? item.data.creator,
                    authorId: item.data.member_id.map(String.init),
                    platform: firstUrl.contains("pixiv") ? .pixiv : .web,
                    sourcePageUrl: firstUrl,
                    previewImageUrl: sauceThumb,
                    fallbackPreviewUrl: sauceThumb
                ))
            }
        }
        return matches
    }

    // MARK: - 通道 3：Trace.moe 动漫番剧截图溯源（免 API Key）

    private func searchViaTraceMoe(jpegData: Data) async throws -> [OriginalSearchMatch] {
        guard let url = URL(string: "https://api.trace.moe/search?anilistInfo") else { return [] }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 10.0
        req.setValue("AuraWall/1.0", forHTTPHeaderField: "User-Agent")
        req.setValue("image/jpeg", forHTTPHeaderField: "Content-Type")
        req.httpBody = jpegData

        let (data, _) = try await URLSession.shared.data(for: req)

        struct TraceResp: Decodable {
            struct Doc: Decodable {
                struct Anilist: Decodable {
                    struct TitleNode: Decodable {
                        let native: String?
                        let romaji: String?
                    }
                    let id: Int?
                    let title: TitleNode?
                    let synonyms: [String]?
                }
                let anilist: Anilist?
                let episode: Int?
                let from: Double?
                let similarity: Double?
                let image: String?
            }
            let result: [Doc]?
        }

        guard let parsed = try? JSONDecoder().decode(TraceResp.self, from: data),
              let best = parsed.result?.first,
              let simVal = best.similarity,
              simVal >= 0.89 else {
            return []
        }

        let simPct = Int(round(simVal * 100))
        let aniTitle = best.anilist?.title?.native ?? best.anilist?.title?.romaji ?? "动漫番剧画面"
        let epText = best.episode.map { "第 \($0) 话" } ?? "剧场版/OVA"
        let sec = Int(best.from ?? 0)
        let timeText = String(format: "%02d:%02d", sec / 60, sec % 60)
        let aniId = best.anilist?.id ?? 0
        let pageLink = aniId > 0 ? "https://anilist.co/anime/\(aniId)" : "https://trace.moe/"

        return [OriginalSearchMatch(
            engineBadge: "Trace.moe 动画番剧帧",
            similarityPercent: simPct,
            title: "\(aniTitle) (\(epText) \(timeText))",
            platform: .web,
            sourcePageUrl: pageLink,
            previewImageUrl: best.image,
            fallbackPreviewUrl: best.image,
            tags: [aniTitle, "动漫截图"]
        )]
    }

    // MARK: - 辅助：生成轻量 JPEG 搜索特征图

    private static func makeSearchThumbnailJPEG(at url: URL, maxPixel: Int, quality: CGFloat) -> Data? {
        let opts: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let src = CGImageSourceCreateWithURL(url as CFURL, opts as CFDictionary) else { return nil }
        let thumbOpts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, thumbOpts as CFDictionary) else { return nil }
        let rep = NSBitmapImageRep(cgImage: cg)
        return rep.representation(using: .jpeg, properties: [.compressionFactor: quality])
    }

    private static func firstRegexCapture(_ pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let m = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              m.numberOfRanges >= 2,
              let r = Range(m.range(at: 1), in: text) else {
            return nil
        }
        return String(text[r])
    }
}
