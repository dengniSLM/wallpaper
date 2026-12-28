import Foundation

// MARK: - 灵感推荐工作台浏览模式

public enum DiscoverFeedMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case dailyDigest = "dailyDigest"
    case forYou = "forYou"
    case similarSeed = "similarSeed"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .dailyDigest: return "每日特辑"
        case .forYou: return "猜你喜欢"
        case .similarSeed: return "相似画风"
        }
    }

    public var iconName: String {
        switch self {
        case .dailyDigest: return "sparkles"
        case .forYou: return "wand.and.stars"
        case .similarSeed: return "point.3.connected.trianglepath.dotted"
        }
    }
}

// MARK: - 可解释推荐理由模型

public enum RecommendationReasonKind: String, Codable, Equatable, Sendable {
    case collaborativeStyle = "collaborativeStyle" // 原站协同过滤同画风衍生
    case favoriteArtist = "favoriteArtist"         // 源自本地喜爱的画师其他佳作
    case characterOrIP = "characterOrIP"           // 命中高偏好角色或游戏/番剧 IP
    case aestheticCluster = "aestheticCluster"     // 命中审美兴趣簇与色调偏好
    case similarToSeed = "similarToSeed"           // 单图「找相似画风」锚点衍生
    case serendipity4K = "serendipity4K"           // 破茧奇遇 4K 视野或冷启动精选
}

public struct RecommendationReason: Codable, Equatable, Hashable, Sendable {
    public let kind: RecommendationReasonKind
    public let badgeText: String
    public let detailText: String
    public let anchorTag: String?
    public let anchorArtist: String?

    public init(
        kind: RecommendationReasonKind,
        badgeText: String,
        detailText: String,
        anchorTag: String? = nil,
        anchorArtist: String? = nil
    ) {
        self.kind = kind
        self.badgeText = badgeText
        self.detailText = detailText
        self.anchorTag = anchorTag
        self.anchorArtist = anchorArtist
    }

    public var iconName: String {
        switch kind {
        case .collaborativeStyle: return "sparkles"
        case .favoriteArtist: return "paintbrush.pointed.fill"
        case .characterOrIP: return "person.crop.rectangle.stack.fill"
        case .aestheticCluster: return "swatchpalette.fill"
        case .similarToSeed: return "point.3.connected.trianglepath.dotted"
        case .serendipity4K: return "safari.fill"
        }
    }
}

// MARK: - 跨平台统一推荐候选壁纸模型

public struct RecommendationCandidate: Codable, Identifiable, Equatable, Sendable {
    /// 跨站全局唯一标识（如 "pixiv:11223344", "danbooru:7654321", "konachan:365432", "wallhaven:we7x8p"）
    public let uniqueKey: String
    public let platform: WallpaperSourcePlatform
    public let siteBadge: String
    public let artworkId: String
    /// 若来自 Danbooru / Konachan 且记录了上游 Pixiv 作品 ID，用于与本地/Pixiv 通道跨站精准去重
    public let upstreamPixivId: String?

    public var title: String
    public var authorName: String?
    public var authorId: String?
    public var tags: [String]

    public var previewImageUrl: String
    public var fallbackPreviewUrl: String?
    public var originalImageUrl: String
    public var sourcePageUrl: String
    public var refererUrl: String?

    public var pixelWidth: Int
    public var pixelHeight: Int
    public var primaryHexHint: String
    public var styleHint: WallpaperStyleCategory
    public var popularityCount: Int
    public var isAIGenerated: Bool

    public var score: Double
    public var reason: RecommendationReason
    /// 所属动态兴趣簇标识（用于顶部兴趣胶囊瞬时局部筛选）
    public var matchedClusterId: String?

    public var id: String { uniqueKey }

    public init(
        uniqueKey: String,
        platform: WallpaperSourcePlatform,
        siteBadge: String,
        artworkId: String,
        upstreamPixivId: String? = nil,
        title: String,
        authorName: String? = nil,
        authorId: String? = nil,
        tags: [String] = [],
        previewImageUrl: String,
        fallbackPreviewUrl: String? = nil,
        originalImageUrl: String,
        sourcePageUrl: String,
        refererUrl: String? = nil,
        pixelWidth: Int,
        pixelHeight: Int,
        primaryHexHint: String = "#273147",
        styleHint: WallpaperStyleCategory = .anime,
        popularityCount: Int = 0,
        isAIGenerated: Bool = false,
        score: Double = 75.0,
        reason: RecommendationReason,
        matchedClusterId: String? = nil
    ) {
        self.uniqueKey = uniqueKey
        self.platform = platform
        self.siteBadge = siteBadge
        self.artworkId = artworkId
        self.upstreamPixivId = upstreamPixivId
        self.title = title
        self.authorName = authorName
        self.authorId = authorId
        self.tags = tags
        self.previewImageUrl = previewImageUrl
        self.fallbackPreviewUrl = fallbackPreviewUrl
        self.originalImageUrl = originalImageUrl
        self.sourcePageUrl = sourcePageUrl
        self.refererUrl = refererUrl
        self.pixelWidth = max(1, pixelWidth)
        self.pixelHeight = max(1, pixelHeight)
        self.primaryHexHint = primaryHexHint
        self.styleHint = styleHint
        self.popularityCount = max(0, popularityCount)
        self.isAIGenerated = isAIGenerated
        self.score = score
        self.reason = reason
        self.matchedClusterId = matchedClusterId
    }

    public var aspectCategory: AspectCategory {
        AspectCategory.classify(width: pixelWidth, height: pixelHeight)
    }

    public var resolutionTier: ResolutionTier {
        ResolutionTier.classify(width: pixelWidth, height: pixelHeight)
    }

    public var aspectRatioValue: Double {
        Double(pixelWidth) / Double(max(1, pixelHeight))
    }

    public var formattedDimensions: String {
        "\(pixelWidth) × \(pixelHeight)"
    }

    /// 转换为网页原图采集请求载荷，无缝对接现有无损下载、提色、离线 AI 打标与元数据中心管线
    public func toWebCollectPayload() -> WebCollectRequestPayload {
        WebCollectRequestPayload(
            imageUrl: originalImageUrl,
            pageUrl: sourcePageUrl,
            referer: refererUrl,
            title: title,
            author: authorName,
            authorId: authorId,
            artworkId: upstreamPixivId ?? artworkId,
            platform: (upstreamPixivId != nil && platform == .web) ? WallpaperSourcePlatform.pixiv.rawValue : platform.rawValue,
            tags: tags
        )
    }

    /// 规范化画师标识键（用于 MMR 同画师限流与负反馈屏蔽）
    public var normalizedArtistKey: String? {
        if let aid = authorId?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !aid.isEmpty {
            return "\(platform.rawValue):\(aid)"
        }
        if let name = authorName?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !name.isEmpty {
            return "name:\(name)"
        }
        return nil
    }
}

// MARK: - 端侧用户审美画像结构（Taste DNA）

public struct TagAffinity: Codable, Equatable, Identifiable, Sendable {
    public let displayName: String
    public let booruQueryTag: String?
    public let wallhavenQueryTerm: String?
    public let dominantSource: TagSourceType
    public let weight: Double
    public let wallpaperCount: Int

    public var id: String { displayName.lowercased() }

    public init(
        displayName: String,
        booruQueryTag: String?,
        wallhavenQueryTerm: String?,
        dominantSource: TagSourceType,
        weight: Double,
        wallpaperCount: Int
    ) {
        self.displayName = displayName
        self.booruQueryTag = booruQueryTag
        self.wallhavenQueryTerm = wallhavenQueryTerm
        self.dominantSource = dominantSource
        self.weight = weight
        self.wallpaperCount = wallpaperCount
    }
}

public struct ArtistAffinity: Codable, Equatable, Identifiable, Sendable {
    public let artistKey: String
    public let authorName: String
    public let authorId: String?
    public let platform: WallpaperSourcePlatform
    public let weight: Double
    public let wallpaperCount: Int
    public let favoriteCount: Int

    public var id: String { artistKey }

    public init(
        artistKey: String,
        authorName: String,
        authorId: String?,
        platform: WallpaperSourcePlatform,
        weight: Double,
        wallpaperCount: Int,
        favoriteCount: Int
    ) {
        self.artistKey = artistKey
        self.authorName = authorName
        self.authorId = authorId
        self.platform = platform
        self.weight = weight
        self.wallpaperCount = wallpaperCount
        self.favoriteCount = favoriteCount
    }
}

public struct SeedArtworkAnchor: Codable, Equatable, Identifiable, Sendable {
    public let wallpaperId: UUID
    public let title: String
    public let platform: WallpaperSourcePlatform
    public let artworkId: String
    public let authorName: String?
    public let authorId: String?
    public let primaryHex: String
    public let styleCategory: WallpaperStyleCategory
    public let weight: Double
    public let isFavorite: Bool

    public var id: String { "\(platform.rawValue):\(artworkId)" }

    public init(
        wallpaperId: UUID,
        title: String,
        platform: WallpaperSourcePlatform,
        artworkId: String,
        authorName: String?,
        authorId: String?,
        primaryHex: String,
        styleCategory: WallpaperStyleCategory,
        weight: Double,
        isFavorite: Bool
    ) {
        self.wallpaperId = wallpaperId
        self.title = title
        self.platform = platform
        self.artworkId = artworkId
        self.authorName = authorName
        self.authorId = authorId
        self.primaryHex = primaryHex
        self.styleCategory = styleCategory
        self.weight = weight
        self.isFavorite = isFavorite
    }
}

/// 独立审美兴趣子簇（杜绝跨题材互斥标签硬拼）
public struct TasteInterestCluster: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let title: String
    public let iconName: String
    public let styleCategory: WallpaperStyleCategory
    public let weightShare: Double
    public let coreTags: [TagAffinity]
    public let dominantColor: StandardColorCategory
    public let dominantHex: String

    public init(
        id: String,
        title: String,
        iconName: String,
        styleCategory: WallpaperStyleCategory,
        weightShare: Double,
        coreTags: [TagAffinity],
        dominantColor: StandardColorCategory,
        dominantHex: String
    ) {
        self.id = id
        self.title = title
        self.iconName = iconName
        self.styleCategory = styleCategory
        self.weightShare = weightShare
        self.coreTags = coreTags
        self.dominantColor = dominantColor
        self.dominantHex = dominantHex
    }
}

public struct StyleShareEntry: Codable, Equatable, Identifiable, Sendable {
    public let style: WallpaperStyleCategory
    public let share: Double
    public let count: Int

    public var id: String { style.rawValue }

    public init(style: WallpaperStyleCategory, share: Double, count: Int) {
        self.style = style
        self.share = share
        self.count = count
    }
}

public struct UserTasteProfile: Codable, Equatable, Sendable {
    public let builtAt: Date
    public let totalLibraryCount: Int
    public let favoriteCount: Int
    public let isColdStart: Bool

    public let styleShares: [StyleShareEntry]
    public let topArtists: [ArtistAffinity]
    public let topCharactersAndIPs: [TagAffinity]
    public let topAestheticTags: [TagAffinity]
    public let preferredColors: [StandardColorCategory]
    public let preferredBrightness: BrightnessLevel
    public let clusters: [TasteInterestCluster]
    public let seedAnchors: [SeedArtworkAnchor]

    // 当前硬件屏幕推荐目标规格
    public let targetAspectCategories: Set<AspectCategory>
    public let maxScreenWidth: Int
    public let maxScreenHeight: Int
    public let prefersAnimeFocus: Bool

    public init(
        builtAt: Date = Date(),
        totalLibraryCount: Int,
        favoriteCount: Int,
        isColdStart: Bool,
        styleShares: [StyleShareEntry],
        topArtists: [ArtistAffinity],
        topCharactersAndIPs: [TagAffinity],
        topAestheticTags: [TagAffinity],
        preferredColors: [StandardColorCategory],
        preferredBrightness: BrightnessLevel,
        clusters: [TasteInterestCluster],
        seedAnchors: [SeedArtworkAnchor],
        targetAspectCategories: Set<AspectCategory>,
        maxScreenWidth: Int,
        maxScreenHeight: Int,
        prefersAnimeFocus: Bool
    ) {
        self.builtAt = builtAt
        self.totalLibraryCount = totalLibraryCount
        self.favoriteCount = favoriteCount
        self.isColdStart = isColdStart
        self.styleShares = styleShares
        self.topArtists = topArtists
        self.topCharactersAndIPs = topCharactersAndIPs
        self.topAestheticTags = topAestheticTags
        self.preferredColors = preferredColors
        self.preferredBrightness = preferredBrightness
        self.clusters = clusters
        self.seedAnchors = seedAnchors
        self.targetAspectCategories = targetAspectCategories
        self.maxScreenWidth = maxScreenWidth
        self.maxScreenHeight = maxScreenHeight
        self.prefersAnimeFocus = prefersAnimeFocus
    }
}

// MARK: - 推荐负反馈、历史曝光去重与冷启动偏好持久化

public struct RecommendationFeedbackStore: Codable, Equatable, Sendable {
    /// 用户显式点过「不再推荐此图」的候选 uniqueKey
    public var dismissedCandidateKeys: Set<String>
    /// 用户显式选择「减少该标签推荐」的标签名（小写）
    public var dislikedTags: Set<String>
    /// 用户显式选择「屏蔽该画师推荐」的规范化画师标识或画师名（小写）
    public var blockedArtists: Set<String>
    /// 近期在「每日特辑」已展示过的候选 uniqueKey 及其曝光时间（保留 14 天防重）
    public var recentDailyExposedAt: [String: Date]
    /// 0 图冷启动时用户点选的偏好题材流派
    public var coldStartPreferredStyles: Set<WallpaperStyleCategory>
    /// 0 图冷启动时用户点选的明暗倾向
    public var coldStartBrightness: BrightnessLevel?

    public init(
        dismissedCandidateKeys: Set<String> = [],
        dislikedTags: Set<String> = [],
        blockedArtists: Set<String> = [],
        recentDailyExposedAt: [String: Date] = [:],
        coldStartPreferredStyles: Set<WallpaperStyleCategory> = [],
        coldStartBrightness: BrightnessLevel? = nil
    ) {
        self.dismissedCandidateKeys = dismissedCandidateKeys
        self.dislikedTags = dislikedTags
        self.blockedArtists = blockedArtists
        self.recentDailyExposedAt = recentDailyExposedAt
        self.coldStartPreferredStyles = coldStartPreferredStyles
        self.coldStartBrightness = coldStartBrightness
    }

    /// 清理超过 14 天的陈旧曝光记录，防止 JSON 无限增长
    public mutating func pruneExpiredExposures(now: Date = Date(), retentionDays: Double = 14) {
        let cutoff = now.addingTimeInterval(-retentionDays * 86400)
        recentDailyExposedAt = recentDailyExposedAt.filter { $0.value >= cutoff }
    }
}

// MARK: - 每日灵感特辑本地磁盘快照

public struct DailyDigestSnapshot: Codable, Equatable, Sendable {
    public let dateKey: String
    public let generatedAt: Date
    public var isRead: Bool
    public var candidates: [RecommendationCandidate]

    public init(
        dateKey: String,
        generatedAt: Date = Date(),
        isRead: Bool = false,
        candidates: [RecommendationCandidate]
    ) {
        self.dateKey = dateKey
        self.generatedAt = generatedAt
        self.isRead = isRead
        self.candidates = candidates
    }

    public static func makeDateKey(for date: Date = Date(), calendar: Calendar = .current) -> String {
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", comps.year ?? 2026, comps.month ?? 1, comps.day ?? 1)
    }
}

// MARK: - 零污染「桌面一键试映」会话快照

public struct DesktopTrialSession: Equatable, Sendable {
    public let candidate: RecommendationCandidate
    public let tempFileURL: URL
    public let startedAt: Date
    public let savedActiveScreenWallpapers: [String: UUID]
    public let savedActiveScreenScalingModes: [String: WallpaperScalingMode]
    public let savedSystemDesktopURLsByScreenId: [String: URL]
    public let wasEnginePausedBeforeTrial: Bool

    public init(
        candidate: RecommendationCandidate,
        tempFileURL: URL,
        startedAt: Date = Date(),
        savedActiveScreenWallpapers: [String: UUID],
        savedActiveScreenScalingModes: [String: WallpaperScalingMode],
        savedSystemDesktopURLsByScreenId: [String: URL],
        wasEnginePausedBeforeTrial: Bool
    ) {
        self.candidate = candidate
        self.tempFileURL = tempFileURL
        self.startedAt = startedAt
        self.savedActiveScreenWallpapers = savedActiveScreenWallpapers
        self.savedActiveScreenScalingModes = savedActiveScreenScalingModes
        self.savedSystemDesktopURLsByScreenId = savedSystemDesktopURLsByScreenId
        self.wasEnginePausedBeforeTrial = wasEnginePausedBeforeTrial
    }
}
