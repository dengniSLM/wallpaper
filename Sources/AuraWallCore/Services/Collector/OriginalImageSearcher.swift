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

/// 单个检索通道的执行状态与诊断摘要（用于在面板透明呈现各引擎命中、未配密钥或限流情况）
public struct OriginalSearchChannelReport: Codable, Equatable, Sendable, Identifiable {
    public enum Status: String, Codable, Equatable, Sendable {
        case hit            // 成功命中候选结果
        case empty          // 正常完成检索但未命中
        case skippedNoKey   // 未配置 API Key 跳过
        case rateLimited    // 触发远端频率或日配额限制
        case authError      // 密钥无效或鉴权失败
        case unavailable    // 网络超时、503 或站点护盾临时不可达
    }

    public let id: String
    public let channelName: String
    public let status: Status
    public let hitCount: Int
    public let message: String?

    public init(
        id: String,
        channelName: String,
        status: Status,
        hitCount: Int = 0,
        message: String? = nil
    ) {
        self.id = id
        self.channelName = channelName
        self.status = status
        self.hitCount = hitCount
        self.message = message
    }

    public var isTransientError: Bool {
        status == .rateLimited || status == .unavailable
    }
}

/// 发起搜原图时可附带的本地已知上下文线索（避免丢失条目已绑定的作品 ID 或题材分类）
public struct OriginalSearchLocalHints: Equatable, Sendable {
    public let knownPlatform: WallpaperSourcePlatform?
    public let knownArtworkId: String?
    public let knownSourcePageUrl: String?
    public let styleCategory: WallpaperStyleCategory?

    public init(
        knownPlatform: WallpaperSourcePlatform? = nil,
        knownArtworkId: String? = nil,
        knownSourcePageUrl: String? = nil,
        styleCategory: WallpaperStyleCategory? = nil
    ) {
        self.knownPlatform = knownPlatform
        self.knownArtworkId = knownArtworkId
        self.knownSourcePageUrl = knownSourcePageUrl
        self.styleCategory = styleCategory
    }
}

/// 全网搜原图持久化缓存条目（内存同步直出 + 磁盘 JSON 持久化 + 通道级异常防锁死）
public struct OriginalSearchCacheEntry: Codable, Equatable, Sendable {
    public static let currentSchemaVersion: Int = 2
    /// 搜原图命中结果本地持久化有效期：统一为 1 天（24 小时）
    public static let hitPersistenceTTL: TimeInterval = 24 * 3600

    public let cacheKey: String
    public let matches: [OriginalSearchMatch]
    public let searchedAt: Date
    public let authFingerprint: String
    public let schemaVersion: Int
    public let channelReports: [OriginalSearchChannelReport]
    public let hasTransientFailure: Bool

    public init(
        cacheKey: String,
        matches: [OriginalSearchMatch],
        searchedAt: Date = Date(),
        authFingerprint: String = "",
        schemaVersion: Int = Self.currentSchemaVersion,
        channelReports: [OriginalSearchChannelReport] = [],
        hasTransientFailure: Bool = false
    ) {
        self.cacheKey = cacheKey
        self.matches = matches
        self.searchedAt = searchedAt
        self.authFingerprint = authFingerprint
        self.schemaVersion = schemaVersion
        self.channelReports = channelReports
        self.hasTransientFailure = hasTransientFailure
    }

    private enum CodingKeys: String, CodingKey {
        case cacheKey, matches, searchedAt, authFingerprint, schemaVersion, channelReports, hasTransientFailure
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.cacheKey = try c.decode(String.self, forKey: .cacheKey)
        self.matches = try c.decode([OriginalSearchMatch].self, forKey: .matches)
        self.searchedAt = try c.decode(Date.self, forKey: .searchedAt)
        self.authFingerprint = try c.decodeIfPresent(String.self, forKey: .authFingerprint) ?? ""
        self.schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        self.channelReports = try c.decodeIfPresent([OriginalSearchChannelReport].self, forKey: .channelReports) ?? []
        self.hasTransientFailure = try c.decodeIfPresent(Bool.self, forKey: .hasTransientFailure) ?? false
    }

    /// 判断缓存是否仍在有效期内：
    /// - 旧版 (schemaVersion < 2) 的 0 命中负缓存自动失效重搜，解锁新溯源通道；
    /// - 遭遇网络超时或 429 限流的 0 命中条目仅在内存暂留 90 秒，绝不锁死 24 小时；
    /// - 健康检索 0 命中保留 2 小时，有命中结果持久化保留 1 天（24 小时）。
    public func isValid(forAuthFingerprint expectedFingerprint: String, now: Date = Date()) -> Bool {
        if !expectedFingerprint.isEmpty && !authFingerprint.isEmpty && authFingerprint != expectedFingerprint {
            return false
        }
        if matches.isEmpty {
            if schemaVersion < Self.currentSchemaVersion {
                return false
            }
            let emptyTTL: TimeInterval = hasTransientFailure ? 90 : (2 * 3600)
            return now.timeIntervalSince(searchedAt) < emptyTTL
        }
        return now.timeIntervalSince(searchedAt) < Self.hitPersistenceTTL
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
    /// 是否为低相似度（55%~69%）疑似局部裁剪或近似构图候选（仅在无高置信命中时展示，不自动推荐覆盖）
    public let isLowConfidenceCandidate: Bool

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
        tags: [String] = [],
        isLowConfidenceCandidate: Bool = false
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
        self.isLowConfidenceCandidate = isLowConfidenceCandidate
    }

    private enum CodingKeys: String, CodingKey {
        case id, engineBadge, similarityPercent, title, authorName, authorId, platform, artworkId
        case sourcePageUrl, hdImageUrl, previewImageUrl, fallbackPreviewUrl, referer
        case pixelWidth, pixelHeight, fileSizeBytes, remoteEncoding, tags, isLowConfidenceCandidate
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        self.engineBadge = try c.decode(String.self, forKey: .engineBadge)
        self.similarityPercent = try c.decode(Int.self, forKey: .similarityPercent)
        self.title = try c.decode(String.self, forKey: .title)
        self.authorName = try c.decodeIfPresent(String.self, forKey: .authorName)
        self.authorId = try c.decodeIfPresent(String.self, forKey: .authorId)
        self.platform = try c.decode(WallpaperSourcePlatform.self, forKey: .platform)
        self.artworkId = try c.decodeIfPresent(String.self, forKey: .artworkId)
        self.sourcePageUrl = try c.decode(String.self, forKey: .sourcePageUrl)
        let hd = try c.decodeIfPresent(String.self, forKey: .hdImageUrl)
        self.hdImageUrl = hd
        let fb = try c.decodeIfPresent(String.self, forKey: .fallbackPreviewUrl)
        self.fallbackPreviewUrl = fb
        self.previewImageUrl = (try c.decodeIfPresent(String.self, forKey: .previewImageUrl)) ?? fb
        self.referer = try c.decodeIfPresent(String.self, forKey: .referer)
        self.pixelWidth = try c.decodeIfPresent(Int.self, forKey: .pixelWidth)
        self.pixelHeight = try c.decodeIfPresent(Int.self, forKey: .pixelHeight)
        self.fileSizeBytes = try c.decodeIfPresent(Int64.self, forKey: .fileSizeBytes)
        if let decodedEnc = try? c.decodeIfPresent(ImageEncodingQuality.self, forKey: .remoteEncoding),
           decodedEnc != .unknown {
            self.remoteEncoding = decodedEnc
        } else {
            let urlExt = hd.flatMap { URL(string: $0)?.pathExtension }
            self.remoteEncoding = StorageService.detectImageEncodingQuality(from: Data(), fallbackExtension: urlExt)
        }
        self.tags = try c.decodeIfPresent([String].self, forKey: .tags) ?? []
        self.isLowConfidenceCandidate = try c.decodeIfPresent(Bool.self, forKey: .isLowConfidenceCandidate) ?? false
    }

    /// 是否携带可直接下载的远端原图直链（即使系统画质评估判定无需升级，用户仍可凭肉眼细节对比手动触发下载覆盖）
    public var hasDownloadableOriginal: Bool {
        guard let hd = hdImageUrl?.trimmingCharacters(in: .whitespacesAndNewlines) else { return false }
        return !hd.isEmpty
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

    /// 返回带有低置信（疑似局部裁剪/近似构图）标记的副本
    public func markingLowConfidence(_ flag: Bool) -> OriginalSearchMatch {
        guard flag != isLowConfidenceCandidate else { return self }
        return OriginalSearchMatch(
            id: id,
            engineBadge: flag && !engineBadge.contains("疑似") ? "疑似裁剪 · \(engineBadge)" : engineBadge,
            similarityPercent: similarityPercent,
            title: title,
            authorName: authorName,
            authorId: authorId,
            platform: platform,
            artworkId: artworkId,
            sourcePageUrl: sourcePageUrl,
            hdImageUrl: hdImageUrl,
            previewImageUrl: previewImageUrl,
            fallbackPreviewUrl: fallbackPreviewUrl,
            referer: referer,
            pixelWidth: pixelWidth,
            pixelHeight: pixelHeight,
            fileSizeBytes: fileSizeBytes,
            remoteEncoding: remoteEncoding,
            tags: tags,
            isLowConfidenceCandidate: flag
        )
    }

    /// 判断找到的原图分辨率是否显著高于当前本地壁纸
    public func isHigherResolution(than localWidth: Int, localHeight: Int) -> Bool {
        guard let w = pixelWidth, let h = pixelHeight else { return false }
        return (w * h) > Int(Double(localWidth * localHeight) * 1.06)
    }

    /// 下载前多维画质对比评估（综合像素分辨率、未裁切完整度、无损 vs 有损编码格式及抗二次高损重压缩指标，绝非盲目比较文件体积大小）
    public func assessQuality(against local: LocalImageQualitySummary) -> MatchQualityAssessment {
        if isLowConfidenceCandidate {
            return MatchQualityAssessment(
                recommendation: .neutralOptional,
                badgeText: "疑似局部裁剪 / 近似构图",
                reasonDetail: "相似度 \(similarityPercent)% 处于局部裁剪或近似构图区间，建议先点击左侧预览「大图对比」核实是否为同幅作品后再决定是否覆盖"
            )
        }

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
                reasonDetail: "本地已是同等尺寸的\(local.encoding.badgeLabel)原图，规格已达最优（若对比发现细节或差分不同仍可手动下载）"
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

/// 六大全球外部视觉搜索引擎（支持多图床自动容灾上传特征并在浏览器一键直达结果页，无需手动选文件）
public enum ExternalVisualSearchEngine: String, CaseIterable, Identifiable, Sendable {
    case yandexMaxRes = "Yandex 搜全网最大尺寸"
    case googleLens = "Google Lens 找原始出处"
    case sauceNAOWeb = "SauceNAO 网页搜源"
    case ascii2dWeb = "Ascii2d 局部裁剪搜源"
    case bingVisual = "Bing 视觉搜高清大图"
    case tinEye = "TinEye 查最早发布源"

    public var id: String { rawValue }

    public var iconName: String {
        switch self {
        case .yandexMaxRes: return "arrow.up.left.and.arrow.down.right.circle.fill"
        case .googleLens: return "camera.viewfinder"
        case .sauceNAOWeb: return "sparkle.magnifyingglass"
        case .ascii2dWeb: return "crop"
        case .bingVisual: return "globe"
        case .tinEye: return "clock.arrow.circlepath"
        }
    }

    public var subtitle: String {
        switch self {
        case .yandexMaxRes: return "寻找 4K/8K 无水印最高分辨率版本极强"
        case .googleLens: return "摄影、自然风景、设计作品与网页溯源首选"
        case .sauceNAOWeb: return "亿级 Pixiv / Twitter / ArtStation 插画数据库"
        case .ascii2dWeb: return "抗局部裁剪极强，专搜 Pixiv 与 X/Twitter 原帖"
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

    func pruneExpired(now: Date = Date()) {
        lock.lock()
        defer { lock.unlock() }
        storage = storage.filter { $0.value.isValid(forAuthFingerprint: "", now: now) }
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
            // 若因超过 1 天持久化有效期过期（而非仅凭证不匹配），顺手清理磁盘陈旧 JSON
            if !decoded.isValid(forAuthFingerprint: "") {
                try? FileManager.default.removeItem(at: diskURL)
            }
            return nil
        }
        memoryCache.set(decoded, forKey: resolvedKey)
        return decoded
    }

    /// 写入搜原图结果至内存与磁盘双级缓存（若 0 命中且伴随临时网络/限流失败，仅驻留短期内存而不污染长期磁盘缓存）
    public func storeSearchCacheEntry(_ entry: OriginalSearchCacheEntry) {
        let key = entry.cacheKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        memoryCache.set(entry, forKey: key)
        if entry.matches.isEmpty && entry.hasTransientFailure {
            return
        }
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
                authFingerprint: sourceEntry.authFingerprint,
                schemaVersion: sourceEntry.schemaVersion,
                channelReports: sourceEntry.channelReports,
                hasTransientFailure: sourceEntry.hasTransientFailure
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

    /// 后台维护任务：自动清理所有超过 1 天（24 小时）有效期的搜原图内存与磁盘持久化缓存
    @discardableResult
    public func pruneExpiredDiskCaches(now: Date = Date()) -> Int {
        memoryCache.pruneExpired(now: now)
        let cbirCutoff = now.addingTimeInterval(-OriginalSearchCacheEntry.hitPersistenceTTL)
        yandexCBIRCache = yandexCBIRCache.filter { $0.value.uploadedAt >= cbirCutoff }

        let dir = StorageService.shared.originalSearchCacheDirectory
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }

        let decoder = JSONDecoder()
        var removedCount = 0
        for file in files where file.pathExtension.lowercased() == "json" {
            if let data = try? Data(contentsOf: file),
               let entry = try? decoder.decode(OriginalSearchCacheEntry.self, from: data) {
                if !entry.isValid(forAuthFingerprint: "", now: now) {
                    try? FileManager.default.removeItem(at: file)
                    removedCount += 1
                }
            } else {
                let mod = (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                if mod < cbirCutoff {
                    try? FileManager.default.removeItem(at: file)
                    removedCount += 1
                }
            }
        }
        return removedCount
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

    /// 带双级缓存与在途并发合并的原图检索接口（返回完整缓存条目与各检索通道状态）
    public func searchOriginalSourcesWithCache(
        for localFileURL: URL,
        cacheKey: String? = nil,
        forceRefresh: Bool = false,
        sauceNAOApiKey: String? = nil,
        pixivCookie: String? = nil,
        auth: SiteAuthBundle? = nil,
        hints: OriginalSearchLocalHints? = nil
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
            let outcome = try await self.executeLiveOriginalSearch(
                for: localFileURL,
                auth: resolvedAuth,
                hints: hints
            )
            let newEntry = OriginalSearchCacheEntry(
                cacheKey: resolvedKey,
                matches: outcome.matches,
                searchedAt: Date(),
                authFingerprint: authFp,
                schemaVersion: OriginalSearchCacheEntry.currentSchemaVersion,
                channelReports: outcome.reports,
                hasTransientFailure: outcome.hasTransientFailure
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
        auth: SiteAuthBundle? = nil,
        hints: OriginalSearchLocalHints? = nil
    ) async throws -> [OriginalSearchMatch] {
        let result = try await searchOriginalSourcesWithCache(
            for: localFileURL,
            cacheKey: cacheKey,
            forceRefresh: forceRefresh,
            sauceNAOApiKey: sauceNAOApiKey,
            pixivCookie: pixivCookie,
            auth: auth,
            hints: hints
        )
        return result.entry.matches
    }

    private struct LiveSearchExecutionOutcome: Sendable {
        let matches: [OriginalSearchMatch]
        let reports: [OriginalSearchChannelReport]
        let hasTransientFailure: Bool
    }

    private func executeLiveOriginalSearch(
        for localFileURL: URL,
        auth: SiteAuthBundle,
        hints: OriginalSearchLocalHints? = nil
    ) async throws -> LiveSearchExecutionOutcome {
        guard let queryJPEG = Self.makeAdaptiveSearchJPEG(at: localFileURL) else {
            throw NSError(domain: "OriginalImageSearcher", code: -1, userInfo: [
                NSLocalizedDescriptionKey: "无法读取本地图片生成搜索指纹"
            ])
        }

        let include3DIQDB = (hints?.styleCategory == .portraitArt)

        async let localExactTask = searchViaLocalExactProvenance(
            for: localFileURL,
            hints: hints,
            auth: auth
        )
        async let iqdbTask = searchViaIQDBChannel(
            jpegData: queryJPEG,
            include3DBoard: include3DIQDB,
            auth: auth
        )
        async let sauceTask = searchViaSauceNAOChannel(jpegData: queryJPEG, auth: auth)
        async let ascii2dTask = searchViaAscii2dChannel(jpegData: queryJPEG, auth: auth)
        async let traceTask = searchViaTraceMoeChannel(jpegData: queryJPEG)

        let localOutcome = await localExactTask
        let sauceOutcome = await sauceTask
        let iqdbOutcome = await iqdbTask
        let ascii2dOutcome = await ascii2dTask
        let traceOutcome = await traceTask

        let allRawMatches = localOutcome.matches
            + sauceOutcome.matches
            + iqdbOutcome.matches
            + ascii2dOutcome.matches
            + traceOutcome.matches

        // 1. 强化多维去重（同一原图直链、同一站点帖子 ID 或规范化出处 URL 合并保留高置信且信息更完整的一条）
        let deduplicated = Self.deduplicateMatches(allRawMatches)

        // 2. 分级置信度裁决：存在高确信匹配（≥70% / 精确线索）时自动剔除低置信噪声；无高确信命中时保留前 5 条 55%~69% 疑似裁剪候选
        let confidenceSelected = Self.selectConfidenceTieredMatches(deduplicated)

        // 3. 并发执行超轻量 32KB 文件头预检，在排序前补全每个可下载源的精确像素尺寸、真无损魔数编码与字节密度
        let enriched = await enrichMatchesWithRemoteSpecs(confidenceSelected, auth: auth)

        // 4. 按「高确信优先 -> 真实画质硬指标优先（分辨率 > 无损编码世代 > 有损码率密度 > 原始画师首发平台 > 相似度）」拍定最优顺序
        let sorted = Self.sortMatchesByQuality(enriched)

        var reports: [OriginalSearchChannelReport] = [
            localOutcome.report,
            sauceOutcome.report,
            iqdbOutcome.report
        ]
        // Ascii2d 仅在命中或未遭站点护盾静默跳过时展示于状态栏，保持面板清爽不报错
        if ascii2dOutcome.report.status == .hit || ascii2dOutcome.report.status == .empty {
            reports.append(ascii2dOutcome.report)
        }
        if traceOutcome.report.status == .hit {
            reports.append(traceOutcome.report)
        }

        let transientFailed = sauceOutcome.report.isTransientError || iqdbOutcome.report.isTransientError
        return LiveSearchExecutionOutcome(
            matches: sorted,
            reports: reports,
            hasTransientFailure: transientFailed
        )
    }

    /// 分级置信度筛选：当存在高确信匹配时剔除低置信疑似项；仅在 0 高确信命中时保留最多 5 条疑似局部裁剪候选
    public static func selectConfidenceTieredMatches(_ matches: [OriginalSearchMatch]) -> [OriginalSearchMatch] {
        let highConfidence = matches.filter { !$0.isLowConfidenceCandidate }
        if !highConfidence.isEmpty {
            return highConfidence
        }
        let lowConfidence = matches
            .filter { $0.isLowConfidenceCandidate }
            .sorted { $0.similarityPercent > $1.similarityPercent }
        return Array(lowConfidence.prefix(5))
    }

    /// 候选结果规范化去重：若两条记录指向同一原图或同一图站帖子，保留高确信且含高清直链/规格信息更完整的一条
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
            var score = item.isLowConfidenceCandidate ? 0 : 200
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
            // 0. 高确信匹配始终优先于低相似度疑似裁剪候选
            if lhs.isLowConfidenceCandidate != rhs.isLowConfidenceCandidate {
                return !lhs.isLowConfidenceCandidate
            }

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
                tags: match.tags,
                isLowConfidenceCandidate: match.isLowConfidenceCandidate
            )
        } catch {
            return match
        }
    }

    // MARK: - 浏览器六大视觉引擎一键免选文件直达（Yandex CBIR 主通道 + 匿名临时图床自动容灾 + 30 分钟特征缓存）

    /// 规范化公网临时图片 URL（修复 Yandex 返回 "//avatars.mds.yandex.net/..." 或相对路径导致外部引擎拉图失败）
    public static func normalizePublicImageURL(_ rawPath: String?) -> String? {
        guard var trimmed = rawPath?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        if trimmed.hasPrefix("//") {
            trimmed = "https:" + trimmed
        } else if trimmed.hasPrefix("/") {
            trimmed = "https://avatars.mds.yandex.net" + trimmed
        } else if trimmed.lowercased().hasPrefix("http://") {
            trimmed = "https://" + trimmed.dropFirst(7)
        }
        guard let url = URL(string: trimmed),
              url.scheme?.lowercased() == "https",
              let host = url.host, host.contains(".") else {
            return nil
        }
        return url.absoluteString
    }

    public func buildExternalEngineSearchURL(
        engine: ExternalVisualSearchEngine,
        for localFileURL: URL,
        cacheKey: String? = nil
    ) async throws -> URL {
        let resolvedKey = Self.resolveCacheKey(explicitKey: cacheKey, fileURL: localFileURL) ?? localFileURL.standardizedFileURL.path
        let token: CachedYandexCBIRToken

        if let cachedToken = yandexCBIRCache[resolvedKey],
           Date().timeIntervalSince(cachedToken.uploadedAt) < 1800,
           (cachedToken.publicImgPath != nil || (engine == .yandexMaxRes && cachedToken.cbirId != nil)) {
            token = cachedToken
        } else {
            guard let uploadJPEG = Self.makeAdaptiveSearchJPEG(at: localFileURL, preferredMaxEdge: 1200) else {
                throw URLError(.cannotDecodeContentData)
            }

            var resolvedCBIRId: String? = nil
            var resolvedPublicURL: String? = nil

            // 主通道：Yandex 官方 CBIR 极速通道
            if let yandexRes = await Self.tryUploadViaYandexCBIR(jpegData: uploadJPEG) {
                resolvedCBIRId = yandexRes.cbirId
                resolvedPublicURL = yandexRes.publicURL
            }

            // 容灾通道 A：若 Yandex 被拦截/超时或未返回可跨站访问的 https 图片直链，自动故障转移至 Litterbox 1h 临时存储
            if resolvedPublicURL == nil && !(engine == .yandexMaxRes && resolvedCBIRId != nil) {
                resolvedPublicURL = await Self.tryUploadViaLitterboxTemporary(jpegData: uploadJPEG)
            }

            // 容灾通道 B：二次兜底 Tmpfiles 临时直链
            if resolvedPublicURL == nil && !(engine == .yandexMaxRes && resolvedCBIRId != nil) {
                resolvedPublicURL = await Self.tryUploadViaTmpfilesTemporary(jpegData: uploadJPEG)
            }

            guard resolvedPublicURL != nil || (engine == .yandexMaxRes && resolvedCBIRId != nil) else {
                throw NSError(domain: "OriginalImageSearcher", code: -503, userInfo: [
                    NSLocalizedDescriptionKey: "所有临时传图通道均响应超时，请检查当前网络连接后重试"
                ])
            }

            let freshToken = CachedYandexCBIRToken(
                cbirId: resolvedCBIRId,
                publicImgPath: resolvedPublicURL,
                uploadedAt: Date()
            )
            yandexCBIRCache[resolvedKey] = freshToken
            token = freshToken
        }

        if engine == .yandexMaxRes, let cbirId = token.cbirId,
           let directYandex = URL(string: "https://yandex.com/images/search?rpt=imageview&cbir_id=\(cbirId)") {
            return directYandex
        }

        let queryAllowed = CharacterSet.urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&+=?#"))
        guard let publicImgPath = token.publicImgPath,
              let encoded = publicImgPath.addingPercentEncoding(withAllowedCharacters: queryAllowed) else {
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
        case .ascii2dWeb:
            urlStr = "https://ascii2d.net/search/url/\(encoded)"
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

    private static func tryUploadViaYandexCBIR(jpegData: Data) async -> (cbirId: String?, publicURL: String?)? {
        guard let endpoint = URL(string: "https://yandex.com/images-apphost/image-download?cbird=111&images_avatars_size=preview&images_avatars_namespace=images-cbir") else {
            return nil
        }
        var req = URLRequest(url: endpoint)
        req.httpMethod = "POST"
        req.timeoutInterval = 10.0
        req.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("image/jpeg", forHTTPHeaderField: "Content-Type")
        req.httpBody = jpegData

        struct YandexCBIRResp: Decodable {
            struct Sizes: Decodable {
                struct Node: Decodable { let path: String? }
                let orig: Node?
            }
            let cbir_id: String?
            let url: String?
            let sizes: Sizes?
        }

        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let parsed = try? JSONDecoder().decode(YandexCBIRResp.self, from: data) else {
            return nil
        }
        let publicURL = normalizePublicImageURL(parsed.sizes?.orig?.path) ?? normalizePublicImageURL(parsed.url)
        let cleanCbir = parsed.cbir_id?.trimmingCharacters(in: .whitespacesAndNewlines)
        if (cleanCbir?.isEmpty != false) && publicURL == nil {
            return nil
        }
        return (cleanCbir, publicURL)
    }

    private static func tryUploadViaLitterboxTemporary(jpegData: Data) async -> String? {
        guard let endpoint = URL(string: "https://litterbox.catbox.moe/resources/internals/api.php") else {
            return nil
        }
        let boundary = "----AuraWallTempHost\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))"
        var body = Data()
        for (name, val) in [("reqtype", "fileupload"), ("time", "1h")] {
            body.append("--\(boundary)\r\n".data(using: .utf8)!)
            body.append("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".data(using: .utf8)!)
            body.append("\(val)\r\n".data(using: .utf8)!)
        }
        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"fileToUpload\"; filename=\"query.jpg\"\r\n".data(using: .utf8)!)
        body.append("Content-Type: image/jpeg\r\n\r\n".data(using: .utf8)!)
        body.append(jpegData)
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)

        var req = URLRequest(url: endpoint)
        req.httpMethod = "POST"
        req.timeoutInterval = 12.0
        req.setValue(SiteCredentialService.apiClientUserAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        req.httpBody = body

        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let rawText = String(data: data, encoding: .utf8) else {
            return nil
        }
        return normalizePublicImageURL(rawText)
    }

    private static func tryUploadViaTmpfilesTemporary(jpegData: Data) async -> String? {
        guard let endpoint = URL(string: "https://tmpfiles.org/api/v1/upload") else {
            return nil
        }
        let boundary = "----AuraWallTmpfiles\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))"
        var body = Data()
        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"file\"; filename=\"query.jpg\"\r\n".data(using: .utf8)!)
        body.append("Content-Type: image/jpeg\r\n\r\n".data(using: .utf8)!)
        body.append(jpegData)
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)

        var req = URLRequest(url: endpoint)
        req.httpMethod = "POST"
        req.timeoutInterval = 12.0
        req.setValue(SiteCredentialService.apiClientUserAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        req.httpBody = body

        struct TmpResp: Decodable {
            struct DataBody: Decodable { let url: String? }
            let data: DataBody?
        }
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let decoded = try? JSONDecoder().decode(TmpResp.self, from: data),
              let landing = normalizePublicImageURL(decoded.data?.url) else {
            return nil
        }
        // https://tmpfiles.org/12345/query.jpg -> https://tmpfiles.org/dl/12345/query.jpg
        return landing.replacingOccurrences(of: "https://tmpfiles.org/", with: "https://tmpfiles.org/dl/")
    }

    // MARK: - 通道 0（第 1 层）：本地精确线索（kMDItemWhereFroms / EXIF / 文件名 / 已知 ID）+ 全文件精确 MD5 跨库直查

    private struct ChannelExecutionResult: Sendable {
        let matches: [OriginalSearchMatch]
        let report: OriginalSearchChannelReport
    }

    private func searchViaLocalExactProvenance(
        for localFileURL: URL,
        hints: OriginalSearchLocalHints?,
        auth: SiteAuthBundle
    ) async -> ChannelExecutionResult {
        var collectedMatches: [OriginalSearchMatch] = []
        let embeddedURLs = StorageService.extractEmbeddedProvenanceURLs(at: localFileURL)
        let inferredByFile = StorageService.inferPlatformMetadata(forFileURL: localFileURL)

        // 收集候选 MD5（原文件精确 MD5 + 文件名/内嵌 URL 中提取的 MD5）
        var candidateMD5s: [String] = []
        if let exactMD5 = StorageService.computeExactFileMD5(at: localFileURL) {
            candidateMD5s.append(exactMD5)
        }
        if let filenameMD5 = inferredByFile?.extractedMD5, !candidateMD5s.contains(filenameMD5) {
            candidateMD5s.append(filenameMD5)
        }
        for u in embeddedURLs {
            if let urlMD5 = Self.extract32HexMD5(from: u.absoluteString), !candidateMD5s.contains(urlMD5) {
                candidateMD5s.append(urlMD5)
            }
        }

        // 收集候选平台线索（合并外部传入 hints、文件名推断与所有内嵌来源 URL）
        var candidateInferences: [StorageService.InferredPlatformMeta] = []
        if let h = hints,
           let knownArt = h.knownArtworkId?.trimmingCharacters(in: .whitespacesAndNewlines),
           !knownArt.isEmpty {
            let p = h.knownPlatform ?? .web
            let page = h.knownSourcePageUrl ?? {
                switch p {
                case .pixiv: return "https://www.pixiv.net/artworks/\(knownArt)"
                case .wallhaven: return "https://wallhaven.cc/w/\(knownArt)"
                case .konachan: return "https://konachan.com/post/show/\(knownArt)"
                default: return ""
                }
            }()
            candidateInferences.append(StorageService.InferredPlatformMeta(
                platform: p,
                artworkId: knownArt,
                pageUrl: page
            ))
        } else if let knownPage = hints?.knownSourcePageUrl,
                  let knownURL = URL(string: knownPage),
                  let parsedKnown = StorageService.inferPlatformMetadata(fromURL: knownURL) {
            candidateInferences.append(parsedKnown)
        }

        if let inf = inferredByFile {
            candidateInferences.append(inf)
        }
        for u in embeddedURLs {
            if let byURL = StorageService.inferPlatformMetadata(fromURL: u) {
                candidateInferences.append(byURL)
            }
        }

        // 1. 并发按精确 MD5 直查 Danbooru / Yande.re / Konachan（抗新图未进视觉索引、100% 零误差）
        let md5Targets = Array(candidateMD5s.prefix(2))
        if !md5Targets.isEmpty {
            await withTaskGroup(of: [OriginalSearchMatch].self) { group in
                for md5 in md5Targets {
                    group.addTask {
                        if let dan = await self.resolveViaDanbooruMD5Lookup(
                            md5: md5,
                            similarity: 100,
                            fallbackThumb: nil,
                            auth: auth
                        ) {
                            return [dan.upstreamPixiv, dan.booruMatch].compactMap { $0 }
                        }
                        return []
                    }
                    group.addTask {
                        if let yan = await self.resolveViaMoebooruMD5Lookup(
                            host: "yande.re",
                            md5: md5,
                            similarity: 100,
                            auth: auth
                        ) {
                            return [yan.upstreamPixiv, yan.booruMatch].compactMap { $0 }
                        }
                        return []
                    }
                    group.addTask {
                        if let kona = await self.resolveViaMoebooruMD5Lookup(
                            host: "konachan.com",
                            md5: md5,
                            similarity: 100,
                            auth: auth
                        ) {
                            return [kona.upstreamPixiv, kona.booruMatch].compactMap { $0 }
                        }
                        return []
                    }
                }
                for await list in group {
                    collectedMatches.append(contentsOf: list)
                }
            }
        }

        // 2. 按提取出的确定性平台 ID / 来源网址反查原站无损母版
        var visitedClues = Set<String>()
        for clue in candidateInferences {
            let clueKey = "\(clue.platform.rawValue)#\(clue.artworkId)#\(clue.pageUrl)"
            guard !visitedClues.contains(clueKey) else { continue }
            visitedClues.insert(clueKey)

            let lowerPage = clue.pageUrl.lowercased()
            if clue.platform == .pixiv && !clue.artworkId.isEmpty {
                if let pxMeta = try? await PlatformMetadataFetcher.shared.fetchPixivMetadata(illustId: clue.artworkId, auth: auth) {
                    collectedMatches.append(OriginalSearchMatch(
                        engineBadge: "✦ 本地线索 · Pixiv 原始出处",
                        similarityPercent: 100,
                        title: pxMeta.originalTitle ?? clue.extractedOriginalTitle ?? "Pixiv #\(clue.artworkId)",
                        authorName: pxMeta.authorName,
                        authorId: pxMeta.authorId,
                        platform: .pixiv,
                        artworkId: clue.artworkId,
                        sourcePageUrl: pxMeta.sourcePageUrl,
                        hdImageUrl: pxMeta.originalImageUrl,
                        previewImageUrl: pxMeta.previewImageUrl,
                        referer: "https://www.pixiv.net/",
                        pixelWidth: pxMeta.pixelWidth,
                        pixelHeight: pxMeta.pixelHeight,
                        tags: pxMeta.tags
                    ))
                } else if let rescued = await resolveViaDanbooruPixivIdLookup(pixivId: clue.artworkId, similarity: 100, auth: auth) {
                    if let px = rescued.upstreamPixiv { collectedMatches.append(px) }
                    collectedMatches.append(rescued.booruMatch)
                }
            } else if clue.platform == .wallhaven && !clue.artworkId.isEmpty {
                if let whMeta = try? await PlatformMetadataFetcher.shared.fetchWallhavenMetadata(wallhavenId: clue.artworkId, auth: auth) {
                    collectedMatches.append(OriginalSearchMatch(
                        engineBadge: "✦ 本地线索 · Wallhaven 原图源",
                        similarityPercent: 100,
                        title: whMeta.originalTitle ?? "Wallhaven #\(clue.artworkId)",
                        authorName: whMeta.authorName,
                        authorId: whMeta.authorId,
                        platform: .wallhaven,
                        artworkId: clue.artworkId,
                        sourcePageUrl: whMeta.sourcePageUrl,
                        hdImageUrl: whMeta.originalImageUrl,
                        previewImageUrl: whMeta.previewImageUrl,
                        referer: "https://wallhaven.cc/",
                        pixelWidth: whMeta.pixelWidth,
                        pixelHeight: whMeta.pixelHeight,
                        tags: whMeta.tags
                    ))
                }
            } else if clue.platform == .konachan && !clue.artworkId.isEmpty {
                let host = lowerPage.contains("yande.re") ? "yande.re" : "konachan.com"
                if let resolved = await resolveMoebooruPost(host: host, postId: clue.artworkId, similarity: 100, fallbackThumb: nil, auth: auth) {
                    if let px = resolved.upstreamPixiv { collectedMatches.append(px) }
                    collectedMatches.append(resolved.booruMatch)
                }
            } else if lowerPage.contains("donmai.us") && !clue.artworkId.isEmpty && !clue.artworkId.hasPrefix("md5:") {
                if let resolved = await resolveDanbooruPost(postId: clue.artworkId, similarity: 100, fallbackThumb: nil, auth: auth) {
                    if let px = resolved.upstreamPixiv { collectedMatches.append(px) }
                    collectedMatches.append(resolved.booruMatch)
                }
            } else if lowerPage.contains("zerochan.net") && !clue.artworkId.isEmpty {
                if let resolved = await resolveZerochanPost(postId: clue.artworkId, similarity: 100, fallbackThumb: nil) {
                    collectedMatches.append(resolved)
                }
            } else if lowerPage.contains("x.com/") || lowerPage.contains("twitter.com/") {
                let fallbackTwimg = embeddedURLs.first { ($0.host ?? "").lowercased().contains("twimg.com") }
                if let twMatch = await resolveTwitterStatusURL(clue.pageUrl, fallbackMediaURL: fallbackTwimg, similarity: 100) {
                    collectedMatches.append(twMatch)
                }
            } else if !clue.pageUrl.isEmpty, let pageURL = URL(string: clue.pageUrl) {
                if let payloads = try? await SiteURLParser.shared.resolveOriginalPayloads(from: pageURL, auth: auth),
                   let firstPayload = payloads.first {
                    collectedMatches.append(OriginalSearchMatch(
                        engineBadge: "✦ 下载元数据 · 原始出处",
                        similarityPercent: 100,
                        title: firstPayload.title ?? clue.extractedOriginalTitle ?? "原始下载出处",
                        authorName: firstPayload.author ?? clue.extractedAuthorName,
                        authorId: firstPayload.authorId,
                        platform: WallpaperSourcePlatform(rawValue: firstPayload.platform ?? "") ?? clue.platform,
                        artworkId: firstPayload.artworkId,
                        sourcePageUrl: firstPayload.pageUrl ?? clue.pageUrl,
                        hdImageUrl: firstPayload.imageUrl,
                        previewImageUrl: firstPayload.imageUrl,
                        referer: firstPayload.referer,
                        tags: firstPayload.tags ?? clue.inlineTags
                    ))
                }
            }
        }

        // 3. 若 kMDItemWhereFroms 直接包含 pbs.twimg.com 或 images.unsplash.com 等高清 CDN 直链但无作品详情页
        if collectedMatches.isEmpty {
            for rawURL in embeddedURLs {
                let host = (rawURL.host ?? "").lowercased()
                if host.contains("twimg.com") && rawURL.absoluteString.contains("/media/") {
                    let upgraded = SiteURLParser.upgradeTwitterImageURL(rawURL)
                    let pageLink = embeddedURLs.first {
                        let h = ($0.host ?? "").lowercased()
                        return h.contains("x.com") || h.contains("twitter.com")
                    }?.absoluteString ?? upgraded
                    collectedMatches.append(OriginalSearchMatch(
                        engineBadge: "✦ 下载元数据 · X/Twitter 原图",
                        similarityPercent: 100,
                        title: rawURL.deletingPathExtension().lastPathComponent,
                        platform: .web,
                        sourcePageUrl: pageLink,
                        hdImageUrl: upgraded,
                        previewImageUrl: upgraded,
                        referer: "https://x.com/",
                        tags: ["Twitter原图"]
                    ))
                    break
                }
            }
        }

        let deduped = Self.deduplicateMatches(collectedMatches)
        let report = OriginalSearchChannelReport(
            id: "local_exact",
            channelName: "本地线索/MD5",
            status: deduped.isEmpty ? .empty : .hit,
            hitCount: deduped.count,
            message: deduped.isEmpty ? "无精确指纹匹配" : "精确直击 \(deduped.count) 个源"
        )
        return ChannelExecutionResult(matches: deduped, report: report)
    }

    // MARK: - 通道 1：IQDB (+ 3D IQDB) 多图站聚合 + 分级抗裁剪召回 + 四级穿透

    private func searchViaIQDBChannel(
        jpegData: Data,
        include3DBoard: Bool,
        auth: SiteAuthBundle
    ) async -> ChannelExecutionResult {
        async let mainBoardTask = fetchAndResolveSingleIQDBBoard(
            endpointURL: URL(string: "https://iqdb.org/")!,
            jpegData: jpegData,
            auth: auth
        )
        if include3DBoard {
            async let board3DTask = fetchAndResolveSingleIQDBBoard(
                endpointURL: URL(string: "https://3d.iqdb.org/")!,
                jpegData: jpegData,
                auth: auth
            )
            let mainRes = await mainBoardTask
            let res3D = await board3DTask
            let combined = Self.deduplicateMatches(mainRes.matches + res3D.matches)
            if !combined.isEmpty {
                let highCount = combined.filter { !$0.isLowConfidenceCandidate }.count
                let msg = highCount > 0 ? "命中 \(highCount) 个源" : "疑似裁剪 \(combined.count) 条"
                return ChannelExecutionResult(
                    matches: combined,
                    report: OriginalSearchChannelReport(id: "iqdb", channelName: "IQDB 多库", status: .hit, hitCount: combined.count, message: msg)
                )
            }
            return mainRes
        } else {
            return await mainBoardTask
        }
    }

    private func fetchAndResolveSingleIQDBBoard(
        endpointURL: URL,
        jpegData: Data,
        auth: SiteAuthBundle
    ) async -> ChannelExecutionResult {
        let boundary = "----AuraWallIQDBBoundary\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))"
        var body = Data()
        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"file\"; filename=\"query.jpg\"\r\n".data(using: .utf8)!)
        body.append("Content-Type: image/jpeg\r\n\r\n".data(using: .utf8)!)
        body.append(jpegData)
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)

        var req = URLRequest(url: endpointURL)
        req.httpMethod = "POST"
        req.timeoutInterval = 18.0
        req.setValue(auth.effectiveUserAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        req.httpBody = body

        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            if let http = resp as? HTTPURLResponse {
                if http.statusCode == 429 {
                    return ChannelExecutionResult(
                        matches: [],
                        report: OriginalSearchChannelReport(id: "iqdb", channelName: "IQDB 多库", status: .rateLimited, message: "请求排队繁忙 (429)")
                    )
                }
                if !(200...299).contains(http.statusCode) {
                    return ChannelExecutionResult(
                        matches: [],
                        report: OriginalSearchChannelReport(id: "iqdb", channelName: "IQDB 多库", status: .unavailable, message: "HTTP \(http.statusCode)")
                    )
                }
            }
            guard let html = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .ascii) else {
                return ChannelExecutionResult(
                    matches: [],
                    report: OriginalSearchChannelReport(id: "iqdb", channelName: "IQDB 多库", status: .empty)
                )
            }

            // 采纳 55% 作为下限以捕获局部裁剪壁纸，≥70% 为高确信匹配，55%..<70% 标记为疑似局部裁剪候选
            let baseOrigin = "\(endpointURL.scheme ?? "https")://\(endpointURL.host ?? "iqdb.org")"
            let rawHits = Self.parseIQDBHTMLMatches(html, minimumSimilarity: 55, baseOrigin: baseOrigin)
            guard !rawHits.isEmpty else {
                return ChannelExecutionResult(
                    matches: [],
                    report: OriginalSearchChannelReport(id: "iqdb", channelName: "IQDB 多库", status: .empty, message: "无匹配")
                )
            }

            let targetHits = Array(rawHits.prefix(7))
            var indexedGroups: [(Int, [OriginalSearchMatch])] = []

            await withTaskGroup(of: (Int, [OriginalSearchMatch]).self) { group in
                for (index, hit) in targetHits.enumerated() {
                    let isLowConf = hit.similarity < 70
                    group.addTask {
                        let resolvedList = await self.resolveSingleIQDBHit(hit, auth: auth)
                            .map { $0.markingLowConfidence(isLowConf) }
                        return (index, resolvedList)
                    }
                }
                for await pair in group {
                    indexedGroups.append(pair)
                }
            }

            indexedGroups.sort { $0.0 < $1.0 }
            let flattened = indexedGroups.flatMap(\.1)
            let highCount = flattened.filter { !$0.isLowConfidenceCandidate }.count
            let msg = highCount > 0 ? "命中 \(highCount) 个源" : "疑似裁剪 \(flattened.count) 条"
            return ChannelExecutionResult(
                matches: flattened,
                report: OriginalSearchChannelReport(
                    id: "iqdb",
                    channelName: "IQDB 多库",
                    status: flattened.isEmpty ? .empty : .hit,
                    hitCount: flattened.count,
                    message: msg
                )
            )
        } catch {
            return ChannelExecutionResult(
                matches: [],
                report: OriginalSearchChannelReport(id: "iqdb", channelName: "IQDB 多库", status: .unavailable, message: "连接超时")
            )
        }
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

    public static func parseIQDBHTMLMatches(
        _ html: String,
        minimumSimilarity: Int = 70,
        baseOrigin: String = "https://iqdb.org"
    ) -> [IQDBRawHit] {
        let tablePattern = #"<th\b[^>]*>\s*(?:Best match|Additional match|Possible match|Other[^\n<]*)\s*</th>.*?</table>"#
        guard let tableRegex = try? NSRegularExpression(pattern: tablePattern, options: [.dotMatchesLineSeparators, .caseInsensitive]) else {
            return []
        }

        let nsRange = NSRange(html.startIndex..., in: html)
        let matches = tableRegex.matches(in: html, range: nsRange)
        var hits: [IQDBRawHit] = []

        for m in matches {
            guard let r = Range(m.range, in: html) else { continue }
            let block = String(html[r])

            guard let simStr = firstRegexCapture(#"(\d+)%\s*similarity"#, in: block),
                  let sim = Int(simStr), sim >= minimumSimilarity else { continue }

            guard var href = firstRegexCapture(#"<a\b[^>]*\bhref=["']([^"']+)["']"#, in: block) else { continue }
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
            if var rawSrc = firstRegexCapture(#"<img\b[^>]*\bsrc=["']([^"']+)["']"#, in: block) {
                if rawSrc.hasPrefix("//") {
                    rawSrc = "https:" + rawSrc
                } else if rawSrc.hasPrefix("/") {
                    thumbUrl = baseOrigin + rawSrc
                }
                if thumbUrl == nil {
                    thumbUrl = rawSrc
                }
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
        return hits.sorted { $0.similarity > $1.similarity }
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

    /// 通过 Pixiv 作品 ID 跨查 Danbooru 镜像备份（当画师在 Pixiv 已删帖或受限时，自动从 Danbooru 救回幸存无损原图！）
    private func resolveViaDanbooruPixivIdLookup(
        pixivId: String,
        similarity: Int,
        fallbackThumb: String? = nil,
        auth: SiteAuthBundle
    ) async -> (booruMatch: OriginalSearchMatch, upstreamPixiv: OriginalSearchMatch?)? {
        let cleanId = pixivId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleanId.allSatisfy(\.isNumber), !cleanId.isEmpty,
              let url = URL(string: "https://danbooru.donmai.us/posts.json?tags=pixiv:\(cleanId)&limit=1") else {
            return nil
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 8.0
        auth.applyDanbooruHeaders(to: &req)

        struct HitItem: Decodable { let id: Int }
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let first = (try? JSONDecoder().decode([HitItem].self, from: data))?.first else {
            return nil
        }
        return await resolveDanbooruPost(
            postId: String(first.id),
            similarity: similarity,
            fallbackThumb: fallbackThumb,
            auth: auth
        )
    }

    /// 通过 32 位精确文件 MD5 直查 Yande.re / Konachan 获取无损原图与上游 Pixiv 出处
    private func resolveViaMoebooruMD5Lookup(
        host: String,
        md5: String,
        similarity: Int,
        auth: SiteAuthBundle
    ) async -> (booruMatch: OriginalSearchMatch, upstreamPixiv: OriginalSearchMatch?)? {
        guard let url = URL(string: "https://\(host)/post.json?tags=md5:\(md5)") else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = 8.0
        auth.applyMoebooruHeaders(to: &req, host: host)

        struct HitItem: Decodable { let id: Int }
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let first = (try? JSONDecoder().decode([HitItem].self, from: data))?.first else {
            return nil
        }
        return await resolveMoebooruPost(
            host: host,
            postId: String(first.id),
            similarity: similarity,
            fallbackThumb: nil,
            auth: auth
        )
    }

    /// 深度解析 X / Twitter 推文出处，通过公开接口提取推主昵称与 name=orig 无损最高清原图直链
    private func resolveTwitterStatusURL(
        _ rawStatusURL: String,
        fallbackMediaURL: URL? = nil,
        fallbackThumb: String? = nil,
        similarity: Int
    ) async -> OriginalSearchMatch? {
        guard let regex = try? NSRegularExpression(pattern: #"(?:twitter|x)\.com/([A-Za-z0-9_]{1,30})/status/(\d{10,24})"#, options: .caseInsensitive),
              let m = regex.firstMatch(in: rawStatusURL, range: NSRange(rawStatusURL.startIndex..., in: rawStatusURL)),
              let userR = Range(m.range(at: 1), in: rawStatusURL),
              let idR = Range(m.range(at: 2), in: rawStatusURL) else {
            return nil
        }
        let handle = String(rawStatusURL[userR])
        let tweetId = String(rawStatusURL[idR])
        let canonicalPage = "https://x.com/\(handle)/status/\(tweetId)"

        if let apiURL = URL(string: "https://api.fxtwitter.com/\(handle)/status/\(tweetId)") {
            var req = URLRequest(url: apiURL)
            req.timeoutInterval = 8.0
            req.setValue(SiteCredentialService.apiClientUserAgent, forHTTPHeaderField: "User-Agent")

            struct FxTweetResp: Decodable {
                struct Tweet: Decodable {
                    struct Author: Decodable {
                        let name: String?
                        let screen_name: String?
                    }
                    struct Media: Decodable {
                        struct Photo: Decodable {
                            let url: String?
                            let width: Int?
                            let height: Int?
                        }
                        let photos: [Photo]?
                    }
                    let text: String?
                    let author: Author?
                    let media: Media?
                }
                let tweet: Tweet?
            }

            if let (data, resp) = try? await URLSession.shared.data(for: req),
               let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
               let decoded = try? JSONDecoder().decode(FxTweetResp.self, from: data),
               let tweet = decoded.tweet {
                let bestPhoto = tweet.media?.photos?.max {
                    (($0.width ?? 0) * ($0.height ?? 0)) < (($1.width ?? 0) * ($1.height ?? 0))
                }
                let upgradedMedia = bestPhoto?.url.flatMap { URL(string: $0) }.map { SiteURLParser.upgradeTwitterImageURL($0) }
                    ?? fallbackMediaURL.map { SiteURLParser.upgradeTwitterImageURL($0) }

                let cleanSnippet = tweet.text?
                    .components(separatedBy: .newlines).first?
                    .replacingOccurrences(of: #"https?://\S+"#, with: "", options: .regularExpression)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let title = (cleanSnippet?.isEmpty == false)
                    ? String(cleanSnippet!.prefix(42))
                    : "X / Twitter 原帖 (@\(tweet.author?.screen_name ?? handle))"

                return OriginalSearchMatch(
                    engineBadge: "✦ X / Twitter 画师原帖",
                    similarityPercent: similarity,
                    title: title,
                    authorName: tweet.author?.name ?? "@\(handle)",
                    authorId: tweet.author?.screen_name ?? handle,
                    platform: .web,
                    artworkId: tweetId,
                    sourcePageUrl: canonicalPage,
                    hdImageUrl: upgradedMedia,
                    previewImageUrl: bestPhoto?.url ?? upgradedMedia ?? fallbackThumb,
                    fallbackPreviewUrl: fallbackThumb,
                    referer: "https://x.com/",
                    pixelWidth: bestPhoto?.width,
                    pixelHeight: bestPhoto?.height,
                    tags: ["X", "Twitter原图"]
                )
            }
        }

        let fallbackUpgraded = fallbackMediaURL.map { SiteURLParser.upgradeTwitterImageURL($0) }
        return OriginalSearchMatch(
            engineBadge: "X / Twitter 出处",
            similarityPercent: similarity,
            title: "X 原帖 (@\(handle))",
            authorName: "@\(handle)",
            authorId: handle,
            platform: .web,
            artworkId: tweetId,
            sourcePageUrl: canonicalPage,
            hdImageUrl: fallbackUpgraded,
            previewImageUrl: fallbackUpgraded ?? fallbackThumb,
            fallbackPreviewUrl: fallbackThumb,
            referer: "https://x.com/",
            tags: ["X"]
        )
    }

    // MARK: - 通道 2：SauceNAO 弹性容错 JSON API（逐条隔离解码，彻底消除 creator 数组 / 字符串 ID 导致的整包崩溃）

    /// SauceNAO 单条弹性解析记录（供主链路与单元测试直接验证多索引异构 JSON 兼容性）
    public struct SauceNAOParsedItem: Equatable, Sendable {
        public let similarity: Int
        public let indexName: String?
        public let thumbnail: String?
        public let title: String?
        public let pixivId: String?
        public let memberId: String?
        public let memberName: String?
        public let creators: [String]
        public let authorName: String?
        public let danbooruId: String?
        public let yandereId: String?
        public let konachanId: String?
        public let gelbooruId: String?
        public let seigaId: String?
        public let tweetId: String?
        public let twitterUserHandle: String?
        public let source: String?
        public let extUrls: [String]
    }

    public struct ParsedSauceNAOResponse: Equatable, Sendable {
        public let status: Int
        public let serverMessage: String?
        public let shortRemaining: Int?
        public let longRemaining: Int?
        public let items: [SauceNAOParsedItem]
    }

    /// 弹性解析 SauceNAO JSON 响应：兼容 String / [String] / Int / Double 动态弱类型字段，且单条畸形绝不波及同批其余命中项
    public static func parseSauceNAOResponseData(_ data: Data) -> ParsedSauceNAOResponse? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return nil
        }

        func flexString(_ any: Any?) -> String? {
            guard let any else { return nil }
            if let s = any as? String {
                let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
                return t.isEmpty ? nil : t
            }
            if let n = any as? NSNumber {
                return n.stringValue
            }
            return nil
        }

        func flexInt(_ any: Any?) -> Int? {
            if let i = any as? Int { return i }
            if let n = any as? NSNumber { return n.intValue }
            if let s = any as? String {
                return Int(s.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            return nil
        }

        func flexStringArray(_ any: Any?) -> [String] {
            guard let any else { return [] }
            if let arr = any as? [Any] {
                return arr.compactMap { flexString($0) }
            }
            if let single = flexString(any) {
                return [single]
            }
            return []
        }

        let topHeader = root["header"] as? [String: Any]
        let status = flexInt(topHeader?["status"]) ?? 0
        let message = flexString(topHeader?["message"])
        let shortRem = flexInt(topHeader?["short_remaining"])
        let longRem = flexInt(topHeader?["long_remaining"])

        let rawResults = (root["results"] as? [Any]) ?? []
        var parsedItems: [SauceNAOParsedItem] = []
        parsedItems.reserveCapacity(rawResults.count)

        for rawElem in rawResults {
            guard let dict = rawElem as? [String: Any] else { continue }
            let itemHeader = (dict["header"] as? [String: Any]) ?? [:]
            let itemData = (dict["data"] as? [String: Any]) ?? [:]

            let simDouble: Double = {
                if let s = itemHeader["similarity"] as? String, let d = Double(s) { return d }
                if let n = itemHeader["similarity"] as? NSNumber { return n.doubleValue }
                return 0
            }()
            let sim = Int(round(simDouble))

            parsedItems.append(SauceNAOParsedItem(
                similarity: sim,
                indexName: flexString(itemHeader["index_name"]),
                thumbnail: flexString(itemHeader["thumbnail"]),
                title: flexString(itemData["title"]) ?? flexString(itemData["eng_name"]) ?? flexString(itemData["jp_name"]) ?? flexString(itemData["material"]),
                pixivId: flexString(itemData["pixiv_id"]),
                memberId: flexString(itemData["member_id"]) ?? flexString(itemData["author_id"]) ?? flexString(itemData["pawoo_user_acct"]),
                memberName: flexString(itemData["member_name"]),
                creators: flexStringArray(itemData["creator"]),
                authorName: flexString(itemData["author_name"]) ?? flexString(itemData["twitter_user_handle"]) ?? flexString(itemData["pawoo_user_display_name"]),
                danbooruId: flexString(itemData["danbooru_id"]),
                yandereId: flexString(itemData["yandere_id"]),
                konachanId: flexString(itemData["konachan_id"]),
                gelbooruId: flexString(itemData["gelbooru_id"]),
                seigaId: flexString(itemData["seiga_id"]),
                tweetId: flexString(itemData["tweet_id"]),
                twitterUserHandle: flexString(itemData["twitter_user_handle"]),
                source: flexString(itemData["source"]),
                extUrls: flexStringArray(itemData["ext_urls"])
            ))
        }

        return ParsedSauceNAOResponse(
            status: status,
            serverMessage: message,
            shortRemaining: shortRem,
            longRemaining: longRem,
            items: parsedItems
        )
    }

    private func searchViaSauceNAOChannel(
        jpegData: Data,
        auth: SiteAuthBundle
    ) async -> ChannelExecutionResult {
        guard let key = auth.effectiveSauceNAOApiKey?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else {
            return ChannelExecutionResult(
                matches: [],
                report: OriginalSearchChannelReport(
                    id: "saucenao",
                    channelName: "SauceNAO",
                    status: .skippedNoKey,
                    message: "未配置免费密钥"
                )
            )
        }

        let boundary = "----AuraWallSauceBoundary\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))"
        var body = Data()
        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"file\"; filename=\"query.jpg\"\r\n".data(using: .utf8)!)
        body.append("Content-Type: image/jpeg\r\n\r\n".data(using: .utf8)!)
        body.append(jpegData)
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)

        let encodedKey = key.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? key
        guard let url = URL(string: "https://saucenao.com/search.php?output_type=2&numres=10&api_key=\(encodedKey)") else {
            return ChannelExecutionResult(
                matches: [],
                report: OriginalSearchChannelReport(id: "saucenao", channelName: "SauceNAO", status: .authError, message: "密钥格式异常")
            )
        }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 15.0
        req.setValue(auth.effectiveUserAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        req.httpBody = body

        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            let statusCode = (resp as? HTTPURLResponse)?.statusCode ?? 200
            if statusCode == 429 {
                return ChannelExecutionResult(
                    matches: [],
                    report: OriginalSearchChannelReport(id: "saucenao", channelName: "SauceNAO", status: .rateLimited, message: "触发频率/配额限制 (429)")
                )
            }
            if statusCode == 403 || statusCode == 401 {
                return ChannelExecutionResult(
                    matches: [],
                    report: OriginalSearchChannelReport(id: "saucenao", channelName: "SauceNAO", status: .authError, message: "API Key 无效或被拒")
                )
            }

            guard let parsed = Self.parseSauceNAOResponseData(data) else {
                return ChannelExecutionResult(
                    matches: [],
                    report: OriginalSearchChannelReport(id: "saucenao", channelName: "SauceNAO", status: .unavailable, message: "响应解析异常")
                )
            }

            if parsed.status < 0 && parsed.items.isEmpty {
                let lowerMsg = (parsed.serverMessage ?? "").lowercased()
                if parsed.status == -2 || lowerMsg.contains("limit") || lowerMsg.contains("too many") || (parsed.longRemaining == 0) {
                    return ChannelExecutionResult(
                        matches: [],
                        report: OriginalSearchChannelReport(
                            id: "saucenao",
                            channelName: "SauceNAO",
                            status: .rateLimited,
                            message: (parsed.longRemaining == 0) ? "今日免费额度已用完" : "30秒检索频次超限"
                        )
                    )
                }
                return ChannelExecutionResult(
                    matches: [],
                    report: OriginalSearchChannelReport(
                        id: "saucenao",
                        channelName: "SauceNAO",
                        status: .authError,
                        message: parsed.serverMessage ?? "API Key 校验失败"
                    )
                )
            }

            var matches: [OriginalSearchMatch] = []
            for item in parsed.items {
                guard item.similarity >= 55 else { continue }
                let isLowConf = item.similarity < 68
                let sauceThumb = item.thumbnail
                let bestAuthor = item.memberName ?? item.authorName ?? item.creators.first
                var matchedForThisItem = false

                // 1. Pixiv 索引穿透（若原帖已被画师删除 404，自动向 Danbooru 按 pixiv:<id> 救援幸存无损备份！）
                if let pxIdStr = item.pixivId {
                    if let pxMeta = try? await PlatformMetadataFetcher.shared.fetchPixivMetadata(illustId: pxIdStr, auth: auth) {
                        matches.append(OriginalSearchMatch(
                            engineBadge: "SauceNAO · Pixiv 真原图",
                            similarityPercent: item.similarity,
                            title: pxMeta.originalTitle ?? item.title ?? "Pixiv #\(pxIdStr)",
                            authorName: pxMeta.authorName ?? bestAuthor,
                            authorId: pxMeta.authorId ?? item.memberId,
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
                        ).markingLowConfidence(isLowConf))
                        matchedForThisItem = true
                    } else if let rescued = await resolveViaDanbooruPixivIdLookup(
                        pixivId: pxIdStr,
                        similarity: item.similarity,
                        fallbackThumb: sauceThumb,
                        auth: auth
                    ) {
                        if let px = rescued.upstreamPixiv {
                            matches.append(px.markingLowConfidence(isLowConf))
                        }
                        let enrichedBooru = OriginalSearchMatch(
                            id: rescued.booruMatch.id,
                            engineBadge: "Danbooru 无损备份 (Pixiv 原帖已删)",
                            similarityPercent: item.similarity,
                            title: item.title ?? rescued.booruMatch.title,
                            authorName: bestAuthor ?? rescued.booruMatch.authorName,
                            authorId: item.memberId ?? rescued.booruMatch.authorId,
                            platform: rescued.booruMatch.platform,
                            artworkId: rescued.booruMatch.artworkId,
                            sourcePageUrl: rescued.booruMatch.sourcePageUrl,
                            hdImageUrl: rescued.booruMatch.hdImageUrl,
                            previewImageUrl: rescued.booruMatch.previewImageUrl,
                            fallbackPreviewUrl: sauceThumb,
                            referer: rescued.booruMatch.referer,
                            pixelWidth: rescued.booruMatch.pixelWidth,
                            pixelHeight: rescued.booruMatch.pixelHeight,
                            fileSizeBytes: rescued.booruMatch.fileSizeBytes,
                            remoteEncoding: rescued.booruMatch.remoteEncoding,
                            tags: rescued.booruMatch.tags,
                            isLowConfidenceCandidate: isLowConf
                        )
                        matches.append(enrichedBooru)
                        matchedForThisItem = true
                    }
                }

                // 2. Danbooru / Yande.re / Konachan / Gelbooru 无损图站穿透
                if !matchedForThisItem, let danId = item.danbooruId,
                   let resolved = await resolveDanbooruPost(postId: danId, similarity: item.similarity, fallbackThumb: sauceThumb, auth: auth) {
                    if let px = resolved.upstreamPixiv { matches.append(px.markingLowConfidence(isLowConf)) }
                    matches.append(resolved.booruMatch.markingLowConfidence(isLowConf))
                    matchedForThisItem = true
                }

                if !matchedForThisItem, let yanId = item.yandereId,
                   let resolved = await resolveMoebooruPost(host: "yande.re", postId: yanId, similarity: item.similarity, fallbackThumb: sauceThumb, auth: auth) {
                    if let px = resolved.upstreamPixiv { matches.append(px.markingLowConfidence(isLowConf)) }
                    matches.append(resolved.booruMatch.markingLowConfidence(isLowConf))
                    matchedForThisItem = true
                }

                if !matchedForThisItem, let konaId = item.konachanId,
                   let resolved = await resolveMoebooruPost(host: "konachan.com", postId: konaId, similarity: item.similarity, fallbackThumb: sauceThumb, auth: auth) {
                    if let px = resolved.upstreamPixiv { matches.append(px.markingLowConfidence(isLowConf)) }
                    matches.append(resolved.booruMatch.markingLowConfidence(isLowConf))
                    matchedForThisItem = true
                }

                if !matchedForThisItem, let gelId = item.gelbooruId {
                    let gelStub = IQDBRawHit(
                        href: "https://gelbooru.com/index.php?page=post&s=view&id=\(gelId)",
                        siteName: "gelbooru.com",
                        similarity: item.similarity,
                        width: nil,
                        height: nil,
                        thumbnailUrl: sauceThumb,
                        altTags: []
                    )
                    if let resolved = await resolveGelbooruHit(hit: gelStub, auth: auth) {
                        if let px = resolved.upstreamPixiv { matches.append(px.markingLowConfidence(isLowConf)) }
                        matches.append(resolved.booruMatch.markingLowConfidence(isLowConf))
                        matchedForThisItem = true
                    }
                }

                // 3. X / Twitter 推文索引穿透（提取推主信息与 :orig 无损大图直链）
                if !matchedForThisItem {
                    let twitterURL: String? = {
                        if let u = item.extUrls.first(where: { $0.contains("twitter.com/") || $0.contains("x.com/") }) {
                            return u
                        }
                        if let s = item.source, (s.contains("twitter.com/") || s.contains("x.com/")) {
                            return s
                        }
                        if let tid = item.tweetId {
                            let handle = item.twitterUserHandle ?? "i"
                            return "https://x.com/\(handle)/status/\(tid)"
                        }
                        return nil
                    }()

                    if let twURL = twitterURL,
                       let twMatch = await resolveTwitterStatusURL(twURL, fallbackThumb: sauceThumb, similarity: item.similarity) {
                        matches.append(twMatch.markingLowConfidence(isLowConf))
                        matchedForThisItem = true
                    }
                }

                // 4. 其余平台（ArtStation / DeviantArt / Nico Seiga / Skeb / Kemono / 已删帖 Pixiv 存档）兜底卡片
                if !matchedForThisItem {
                    let fallbackPage: String? = item.extUrls.first
                        ?? ((item.source?.hasPrefix("http") == true) ? item.source : nil)
                        ?? item.pixivId.map { "https://www.pixiv.net/artworks/\($0)" }
                        ?? item.seigaId.map { "https://seiga.nicovideo.jp/seiga/im\($0)" }

                    if let pageUrl = fallbackPage {
                        let siteLabel = PlatformMetadataFetcher.inferredAuthorSiteName(
                            platform: pageUrl.contains("pixiv") ? .pixiv : .web,
                            sourcePageUrl: pageUrl
                        )
                        let badge = (item.pixivId != nil)
                            ? "SauceNAO · Pixiv 历史存档"
                            : "SauceNAO · \(siteLabel) 出处"
                        matches.append(OriginalSearchMatch(
                            engineBadge: badge,
                            similarityPercent: item.similarity,
                            title: item.title ?? "\(siteLabel) 原始作品",
                            authorName: bestAuthor,
                            authorId: item.memberId ?? item.twitterUserHandle,
                            platform: pageUrl.contains("pixiv") ? .pixiv : .web,
                            artworkId: item.pixivId ?? item.seigaId,
                            sourcePageUrl: pageUrl,
                            previewImageUrl: sauceThumb,
                            fallbackPreviewUrl: sauceThumb
                        ).markingLowConfidence(isLowConf))
                    }
                }
            }

            let highCount = matches.filter { !$0.isLowConfidenceCandidate }.count
            let msg = matches.isEmpty ? "无匹配" : (highCount > 0 ? "命中 \(highCount) 个源" : "疑似近似 \(matches.count) 条")
            return ChannelExecutionResult(
                matches: matches,
                report: OriginalSearchChannelReport(
                    id: "saucenao",
                    channelName: "SauceNAO",
                    status: matches.isEmpty ? .empty : .hit,
                    hitCount: matches.count,
                    message: msg
                )
            )
        } catch {
            return ChannelExecutionResult(
                matches: [],
                report: OriginalSearchChannelReport(id: "saucenao", channelName: "SauceNAO", status: .unavailable, message: "请求超时")
            )
        }
    }

    // MARK: - 通道 3：Ascii2d 色彩与局部特征检索（专攻 Pixiv / X 未搬运新作与裁剪图，遇护盾自动无感降级）

    public struct Ascii2dRawHit: Equatable, Sendable {
        public let sourceURL: String
        public let title: String?
        public let authorName: String?
        public let authorURL: String?
        public let thumbnailURL: String?
    }

    public static func parseAscii2dHTMLMatches(_ html: String) -> [Ascii2dRawHit] {
        let boxPattern = #"<div\s+class=["'][^"']*item-box[^"']*["'][^>]*>.*?(?=<div\s+class=["'][^"']*item-box|$)"#
        guard let boxRegex = try? NSRegularExpression(pattern: boxPattern, options: [.dotMatchesLineSeparators, .caseInsensitive]) else {
            return []
        }

        let nsRange = NSRange(html.startIndex..., in: html)
        var hits: [Ascii2dRawHit] = []

        for m in boxRegex.matches(in: html, range: nsRange) {
            guard let r = Range(m.range, in: html) else { continue }
            let block = String(html[r])

            // 查找块内的外部出处链接（Pixiv / Twitter / X / Nico Seiga / DeviantArt）
            guard let linkRegex = try? NSRegularExpression(
                pattern: #"<a\b[^>]*\bhref=["'](https?://(?:www\.)?(?:pixiv\.net/artworks/\d+|pixiv\.net/member_illust\.php\?[^"']*illust_id=\d+|twitter\.com/[^"'/]+/status/\d+|x\.com/[^"'/]+/status/\d+|seiga\.nicovideo\.jp/seiga/im\d+)[^"']*)["'][^>]*>([^<]*)</a>"#,
                options: [.caseInsensitive]
            ) else { continue }

            let blockNS = NSRange(block.startIndex..., in: block)
            guard let firstLink = linkRegex.firstMatch(in: block, range: blockNS),
                  let hrefR = Range(firstLink.range(at: 1), in: block) else {
                continue
            }
            let srcURL = String(block[hrefR])
            let rawTitle = Range(firstLink.range(at: 2), in: block).map {
                String(block[$0]).trimmingCharacters(in: .whitespacesAndNewlines)
            }

            // 提取画师链接（通常是紧随其后的 users / twitter 主页 a 标签）
            var authorName: String? = nil
            var authorURL: String? = nil
            if let authorMatch = try? NSRegularExpression(
                pattern: #"<a\b[^>]*\bhref=["'](https?://(?:www\.)?(?:pixiv\.net/users/\d+|pixiv\.net/member\.php\?id=\d+|twitter\.com/[A-Za-z0-9_]+|x\.com/[A-Za-z0-9_]+))["'][^>]*>([^<]+)</a>"#,
                options: [.caseInsensitive]
            ).firstMatch(in: block, range: blockNS) {
                if let auR = Range(authorMatch.range(at: 1), in: block) { authorURL = String(block[auR]) }
                if let anR = Range(authorMatch.range(at: 2), in: block) {
                    authorName = String(block[anR]).trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }

            var thumb: String? = nil
            if var rawImg = firstRegexCapture(#"<img\b[^>]*\bsrc=["']([^"']+)["']"#, in: block) {
                if rawImg.hasPrefix("/") {
                    rawImg = "https://ascii2d.net" + rawImg
                }
                thumb = rawImg
            }

            hits.append(Ascii2dRawHit(
                sourceURL: srcURL,
                title: (rawTitle?.isEmpty == false) ? rawTitle : nil,
                authorName: (authorName?.isEmpty == false) ? authorName : nil,
                authorURL: authorURL,
                thumbnailURL: thumb
            ))
            if hits.count >= 4 { break }
        }
        return hits
    }

    private func searchViaAscii2dChannel(
        jpegData: Data,
        auth: SiteAuthBundle
    ) async -> ChannelExecutionResult {
        guard let url = URL(string: "https://ascii2d.net/search/multi") else {
            return ChannelExecutionResult(matches: [], report: OriginalSearchChannelReport(id: "ascii2d", channelName: "Ascii2d", status: .unavailable))
        }
        let boundary = "----AuraWallAscii2d\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))"
        var body = Data()
        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"file\"; filename=\"query.jpg\"\r\n".data(using: .utf8)!)
        body.append("Content-Type: image/jpeg\r\n\r\n".data(using: .utf8)!)
        body.append(jpegData)
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 8.5
        req.setValue(auth.effectiveUserAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("https://ascii2d.net/", forHTTPHeaderField: "Referer")
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        req.httpBody = body

        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            let http = resp as? HTTPURLResponse
            if let code = http?.statusCode, !(200...299).contains(code) {
                return ChannelExecutionResult(
                    matches: [],
                    report: OriginalSearchChannelReport(id: "ascii2d", channelName: "Ascii2d", status: .unavailable)
                )
            }

            guard var html = String(data: data, encoding: .utf8) else {
                return ChannelExecutionResult(matches: [], report: OriginalSearchChannelReport(id: "ascii2d", channelName: "Ascii2d", status: .empty))
            }

            var rawHits = Self.parseAscii2dHTMLMatches(html)
            // 若成功重定向至 /search/color/<hash>，顺手并发拉取 /search/bovw/<hash> 局部特征抗裁剪页！
            if let finalPath = http?.url?.path,
               finalPath.contains("/search/color/"),
               let bovwURL = URL(string: "https://ascii2d.net" + finalPath.replacingOccurrences(of: "/search/color/", with: "/search/bovw/")) {
                var bovwReq = URLRequest(url: bovwURL)
                bovwReq.timeoutInterval = 6.0
                bovwReq.setValue(auth.effectiveUserAgent, forHTTPHeaderField: "User-Agent")
                if let (bData, bResp) = try? await URLSession.shared.data(for: bovwReq),
                   (bResp as? HTTPURLResponse)?.statusCode == 200,
                   let bHtml = String(data: bData, encoding: .utf8) {
                    html += bHtml
                    let bovwHits = Self.parseAscii2dHTMLMatches(bHtml)
                    for bh in bovwHits where !rawHits.contains(where: { $0.sourceURL == bh.sourceURL }) {
                        rawHits.append(bh)
                    }
                }
            }

            var resolved: [OriginalSearchMatch] = []
            for hit in rawHits.prefix(4) {
                if let pxId = PlatformMetadataFetcher.extractPixivIdFromSourceURL(hit.sourceURL) {
                    if let pxMeta = try? await PlatformMetadataFetcher.shared.fetchPixivMetadata(illustId: pxId, auth: auth) {
                        resolved.append(OriginalSearchMatch(
                            engineBadge: "Ascii2d · Pixiv 出处",
                            similarityPercent: 88,
                            title: pxMeta.originalTitle ?? hit.title ?? "Pixiv #\(pxId)",
                            authorName: pxMeta.authorName ?? hit.authorName,
                            authorId: pxMeta.authorId,
                            platform: .pixiv,
                            artworkId: pxId,
                            sourcePageUrl: pxMeta.sourcePageUrl,
                            hdImageUrl: pxMeta.originalImageUrl,
                            previewImageUrl: pxMeta.previewImageUrl ?? hit.thumbnailURL,
                            fallbackPreviewUrl: hit.thumbnailURL,
                            referer: "https://www.pixiv.net/",
                            pixelWidth: pxMeta.pixelWidth,
                            pixelHeight: pxMeta.pixelHeight,
                            tags: pxMeta.tags
                        ))
                    } else if let rescued = await resolveViaDanbooruPixivIdLookup(pixivId: pxId, similarity: 86, fallbackThumb: hit.thumbnailURL, auth: auth) {
                        resolved.append(rescued.booruMatch)
                    }
                } else if hit.sourceURL.contains("twitter.com/") || hit.sourceURL.contains("x.com/") {
                    if let tw = await resolveTwitterStatusURL(hit.sourceURL, fallbackThumb: hit.thumbnailURL, similarity: 88) {
                        resolved.append(tw)
                    }
                }
            }

            return ChannelExecutionResult(
                matches: resolved,
                report: OriginalSearchChannelReport(
                    id: "ascii2d",
                    channelName: "Ascii2d 抗裁剪",
                    status: resolved.isEmpty ? .empty : .hit,
                    hitCount: resolved.count,
                    message: resolved.isEmpty ? "无匹配" : "命中 \(resolved.count) 个源"
                )
            )
        } catch {
            return ChannelExecutionResult(
                matches: [],
                report: OriginalSearchChannelReport(id: "ascii2d", channelName: "Ascii2d", status: .unavailable)
            )
        }
    }

    // MARK: - 通道 4：Trace.moe 动漫番剧截图溯源（免 API Key）

    private func searchViaTraceMoeChannel(jpegData: Data) async -> ChannelExecutionResult {
        guard let url = URL(string: "https://api.trace.moe/search?anilistInfo") else {
            return ChannelExecutionResult(matches: [], report: OriginalSearchChannelReport(id: "tracemoe", channelName: "Trace.moe", status: .unavailable))
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 10.0
        req.setValue("AuraWall/1.0", forHTTPHeaderField: "User-Agent")
        req.setValue("image/jpeg", forHTTPHeaderField: "Content-Type")
        req.httpBody = jpegData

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

        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let parsed = try? JSONDecoder().decode(TraceResp.self, from: data),
              let best = parsed.result?.first,
              let simVal = best.similarity,
              simVal >= 0.89 else {
            return ChannelExecutionResult(
                matches: [],
                report: OriginalSearchChannelReport(id: "tracemoe", channelName: "Trace.moe", status: .empty)
            )
        }

        let simPct = Int(round(simVal * 100))
        let aniTitle = best.anilist?.title?.native ?? best.anilist?.title?.romaji ?? "动漫番剧画面"
        let epText = best.episode.map { "第 \($0) 话" } ?? "剧场版/OVA"
        let sec = Int(best.from ?? 0)
        let timeText = String(format: "%02d:%02d", sec / 60, sec % 60)
        let aniId = best.anilist?.id ?? 0
        let pageLink = aniId > 0 ? "https://anilist.co/anime/\(aniId)" : "https://trace.moe/"

        let match = OriginalSearchMatch(
            engineBadge: "Trace.moe 动画番剧帧",
            similarityPercent: simPct,
            title: "\(aniTitle) (\(epText) \(timeText))",
            platform: .web,
            sourcePageUrl: pageLink,
            previewImageUrl: best.image,
            fallbackPreviewUrl: best.image,
            tags: [aniTitle, "动漫截图"]
        )
        return ChannelExecutionResult(
            matches: [match],
            report: OriginalSearchChannelReport(id: "tracemoe", channelName: "Trace.moe", status: .hit, hitCount: 1, message: "番剧画面命中")
        )
    }

    // MARK: - 辅助：自适应长宽比高清 JPEG 搜索特征图（保障 21:9 超宽带鱼屏与长竖图短边 ≥ 380px 不糊成马赛克）

    public static func computeAdaptiveSearchMaxPixel(width: Int, height: Int, preferredMaxEdge: Int = 960) -> Int {
        guard width > 0, height > 0 else { return preferredMaxEdge }
        let shortEdge = min(width, height)
        let longEdge = max(width, height)
        if longEdge <= preferredMaxEdge {
            return max(128, longEdge)
        }
        let aspect = Double(longEdge) / Double(max(1, shortEdge))
        let minShortTarget = 380.0
        let desiredLong = Int(ceil(minShortTarget * aspect))
        let adaptiveCap = min(1440, max(preferredMaxEdge, desiredLong))
        return min(longEdge, adaptiveCap)
    }

    private static func makeAdaptiveSearchJPEG(at url: URL, preferredMaxEdge: Int = 960, quality: CGFloat = 0.90) -> Data? {
        let dims = StorageService.shared.readImageDimensions(at: url)
        let targetMax = computeAdaptiveSearchMaxPixel(
            width: dims?.width ?? 0,
            height: dims?.height ?? 0,
            preferredMaxEdge: preferredMaxEdge
        )
        return makeSearchThumbnailJPEG(at: url, maxPixel: targetMax, quality: quality)
    }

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
