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
        case .similarSeed: return "以图寻觅"
        }
    }

    public var iconName: String {
        switch self {
        case .dailyDigest: return "sparkles"
        case .forYou: return "wand.and.stars"
        case .similarSeed: return "point.3.connected.trianglepath.dotted"
        }
    }

    /// 各推荐模式的本地持久化保留天数（每日特辑 30 天 · 猜你喜欢 7 天 · 以图寻觅 1 天）
    public var persistenceTTLDays: Int {
        switch self {
        case .dailyDigest: return 30
        case .forYou: return 7
        case .similarSeed: return 1
        }
    }

    public var persistenceTTLSeconds: TimeInterval {
        TimeInterval(persistenceTTLDays) * 86400.0
    }
}

// MARK: - 「以图寻觅」单图探索维度与种子溯源状态模型

public enum SimilarExploreFocusMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case comprehensive = "comprehensive" // 综合同画风（默认）：协同图谱 + 核心角色/美学标签 + Vision 视觉重排
    case sameArtist = "sameArtist"       // 同画师佳作：聚焦种子画师未入库高收藏桌面壁纸
    case colorAndMood = "colorAndMood"   // 同色调搭子：弱化角色限制，匹配主色系、明暗冷暖与构图氛围（适合双屏配对）

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .comprehensive: return "综合同画风"
        case .sameArtist: return "同画师佳作"
        case .colorAndMood: return "同色调搭子"
        }
    }

    public var subtitle: String {
        switch self {
        case .comprehensive: return "融合原站协同图谱、核心元素标签与端侧神经视觉相似度综合寻觅"
        case .sameArtist: return "专注挖掘该作品画师的其他高分辨率、高收藏桌面壁纸"
        case .colorAndMood: return "弱化具体角色绑定，重点匹配相近主色、光影明暗与氛围（适合双屏搭配）"
        }
    }

    public var iconName: String {
        switch self {
        case .comprehensive: return "sparkles"
        case .sameArtist: return "paintbrush.pointed.fill"
        case .colorAndMood: return "swatchpalette.fill"
        }
    }
}

public enum SeedOriginKind: Codable, Equatable, Sendable {
    case libraryWallpaper(UUID)
    case discoverCandidate(String)
    case externalImage
    case originalSearchMatch

    public var badgeLabel: String {
        switch self {
        case .libraryWallpaper: return "图库种子"
        case .discoverCandidate: return "推荐接力"
        case .externalImage: return "外部识图"
        case .originalSearchMatch: return "原图衍生"
        }
    }
}

public enum SeedSourceBridgeStatus: Codable, Equatable, Sendable {
    case notNeeded
    case bridging
    case bridged(String)
    case localFeaturesOnly
}

// MARK: - 灵感推荐原站热度与品质召回策略

public enum DiscoverPopularityStrategy: String, Codable, CaseIterable, Identifiable, Sendable {
    case hallOfFame = "hallOfFame"       // 殿堂高赞（默认）：优先万藏/五千藏、全站高收藏与高评分经典佳作
    case risingPopular = "risingPopular" // 近期热门：优先近期突破千藏/高赞的飙升新作，翻页新鲜感更强
    case balanced = "balanced"           // 均衡探索：高赞精选为主，兼顾潜力画师与高浏览壁纸

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .hallOfFame: return "殿堂高赞"
        case .risingPopular: return "近期热门"
        case .balanced: return "均衡探索"
        }
    }

    public var subtitle: String {
        switch self {
        case .hallOfFame: return "优先高收藏、万藏殿堂与社区高分经典"
        case .risingPopular: return "侧重近期高人气飙升佳作，新鲜感更强"
        case .balanced: return "兼顾高收藏精品与高浏览潜力作品"
        }
    }

    public var iconName: String {
        switch self {
        case .hallOfFame: return "flame.fill"
        case .risingPopular: return "chart.line.uptrend.xyaxis"
        case .balanced: return "safari"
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
    /// 原站或文件 URL 携带的 32 位十六进制 MD5 内容摘要（用于跨图站精确去重）
    public var remoteMD5: String?
    /// 规范化后的上游原始出处指纹（如 "pixiv:12345"、"twitter_status:98765"、"seiga:im1234" 或规范化来源 URL）
    public var canonicalSourceKey: String?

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
    /// 原站真实收藏数 / 红心数 / 评分里程碑（如 Pixiv users入り 档位、Danbooru fav_count、Wallhaven favorites、Konachan score）
    public var rawFavoritesCount: Int?
    /// 原站真实浏览量（如 Wallhaven views）
    public var rawViewsCount: Int?
    /// 原站精确热度展示短标（如 "★ 5000+ 收藏"、"🔥 热门殿堂"）
    public var popularityBadgeLabel: String?
    public var isAIGenerated: Bool
    /// 是否属于 R-18 / Explicit 成人分级作品（向后兼容旧版 JSON 快照采用可选布尔，nil 等价于 false）
    public var isNSFW: Bool?

    public var score: Double
    public var reason: RecommendationReason
    /// 所属动态兴趣簇标识（用于顶部兴趣胶囊瞬时局部筛选）
    public var matchedClusterId: String?
    /// 产出该候选的协同裂变源种子标识（如 "pixiv:108452310" 或 "wallhaven:we7x8p"，供「不喜欢」画风血统溯源转向）
    public var sourceSeedId: String?
    /// 原站协同图谱内部亲和度得分（如 Pixiv `recommend/init` 返回的 `body.details[id].score`）
    public var collaborativeAffinityScore: Double?
    /// 原站精细场景/官方原画/景深光影等画功构图先验奖励提示分
    public var craftBonusHint: Double?

    public var id: String { uniqueKey }

    public init(
        uniqueKey: String,
        platform: WallpaperSourcePlatform,
        siteBadge: String,
        artworkId: String,
        upstreamPixivId: String? = nil,
        remoteMD5: String? = nil,
        canonicalSourceKey: String? = nil,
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
        rawFavoritesCount: Int? = nil,
        rawViewsCount: Int? = nil,
        popularityBadgeLabel: String? = nil,
        isAIGenerated: Bool = false,
        isNSFW: Bool? = nil,
        score: Double = 75.0,
        reason: RecommendationReason,
        matchedClusterId: String? = nil,
        sourceSeedId: String? = nil,
        collaborativeAffinityScore: Double? = nil,
        craftBonusHint: Double? = nil
    ) {
        self.uniqueKey = uniqueKey
        self.platform = platform
        self.siteBadge = siteBadge
        self.artworkId = artworkId
        self.upstreamPixivId = upstreamPixivId
        self.remoteMD5 = remoteMD5?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self.canonicalSourceKey = canonicalSourceKey?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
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
        self.rawFavoritesCount = rawFavoritesCount
        self.rawViewsCount = rawViewsCount
        self.popularityBadgeLabel = popularityBadgeLabel
        self.isAIGenerated = isAIGenerated
        self.isNSFW = isNSFW
        self.score = score
        self.reason = reason
        self.matchedClusterId = matchedClusterId
        self.sourceSeedId = sourceSeedId
        self.collaborativeAffinityScore = collaborativeAffinityScore
        self.craftBonusHint = craftBonusHint
    }

    /// 格式化紧凑数字（如 850 -> "850", 2450 -> "2.5k", 23800 -> "2.4w"）
    public static func formatCompactMetric(_ value: Int) -> String {
        if value >= 10_000 {
            let wan = Double(value) / 10_000.0
            if wan >= 10.0 || abs(wan.rounded() - wan) < 0.06 {
                return "\(Int(wan.rounded()))w"
            }
            return String(format: "%.1fw", wan)
        }
        if value >= 1_000 {
            let k = Double(value) / 1_000.0
            if abs(k.rounded() - k) < 0.06 {
                return "\(Int(k.rounded()))k"
            }
            return String(format: "%.1fk", k)
        }
        return "\(value)"
    }

    /// 是否标记为 R-18 / Explicit 受限分级作品
    public var isRestrictedNSFW: Bool {
        isNSFW == true
    }

    /// 供推荐卡片紧凑展示的原站热度短标签（零截断、一目了然）
    public var compactPopularityLabel: String? {
        if let badge = popularityBadgeLabel?.trimmingCharacters(in: .whitespacesAndNewlines), !badge.isEmpty {
            return badge
        }
        if platform == .pixiv {
            if let favs = rawFavoritesCount, favs >= 500 {
                if favs >= 10_000 && favs % 5_000 == 0 {
                    return "★ \(favs / 10_000)w+ 收藏"
                }
                if favs % 500 == 0 {
                    return "★ \(favs)+ 收藏"
                }
                return "★ \(Self.formatCompactMetric(favs)) 收藏"
            }
            return nil
        }
        if platform == .konachan {
            if let score = rawFavoritesCount, score >= 8 {
                return "★ \(Self.formatCompactMetric(score)) 赞"
            }
            return nil
        }
        if platform == .wallhaven {
            if let favs = rawFavoritesCount, favs > 0, let views = rawViewsCount, views >= 1_000 {
                return "♥ \(Self.formatCompactMetric(favs)) · \(Self.formatCompactMetric(views))"
            }
            if let favs = rawFavoritesCount, favs > 0 {
                return "♥ \(Self.formatCompactMetric(favs))"
            }
            if let views = rawViewsCount, views >= 1_000 {
                return "👁 \(Self.formatCompactMetric(views))"
            }
            return nil
        }
        if let favs = rawFavoritesCount, favs > 0 {
            return "♥ \(Self.formatCompactMetric(favs))"
        }
        return nil
    }

    /// 供高清详情弹窗与悬停提示展示的完整原站热度说明
    public var detailedPopularityLabel: String? {
        if platform == .wallhaven {
            var parts: [String] = []
            if let favs = rawFavoritesCount, favs > 0 {
                parts.append("♥ \(Self.formatCompactMetric(favs)) 收藏")
            }
            if let views = rawViewsCount, views > 0 {
                parts.append("👁 \(Self.formatCompactMetric(views)) 浏览")
            }
            if !parts.isEmpty {
                return parts.joined(separator: " · ")
            }
        }
        if let badge = popularityBadgeLabel?.trimmingCharacters(in: .whitespacesAndNewlines), !badge.isEmpty {
            return badge
        }
        if platform == .konachan, let score = rawFavoritesCount, score > 0 {
            return "★ 原站评分 \(score)"
        }
        if let favs = rawFavoritesCount, favs > 0 {
            return "♥ \(Self.formatCompactMetric(favs)) 收藏"
        }
        return compactPopularityLabel
    }

    /// 提取该候选用于跨批次「换一批」与同批防重的全部同源标识键集合
    public var allDeduplicationIdentityKeys: Set<String> {
        var keys: Set<String> = [uniqueKey.lowercased()]
        if let upPx = upstreamPixivId?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !upPx.isEmpty {
            keys.insert("pixiv:\(upPx)")
        }
        if platform == .pixiv {
            let cleanArt = artworkId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !cleanArt.isEmpty { keys.insert("pixiv:\(cleanArt)") }
        }
        if let md5 = remoteMD5?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), md5.count == 32 {
            keys.insert("md5:\(md5)")
        }
        if let src = canonicalSourceKey?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !src.isEmpty {
            keys.insert("src:\(src)")
        }
        return keys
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

    /// 提取供右上角更多反馈菜单展示的高价值可降权具体标签（优先纳入推荐理由锚点词，严格剔除 1080P/4K 等分辨率伪标签与大类泛名）
    public func meaningfulDislikeMenuTags(maxCount: Int = 3) -> [String] {
        guard maxCount > 0 else { return [] }

        var ignoredTokens: Set<String> = [
            "sd", "hd", "fhd", "qhd", "uhd", "720p", "1080p", "2k", "4k", "5k", "5k+", "8k",
            "4k超清", "2k高清", "超清", "高清", "每日精选", "同画风推荐", "喜爱画师",
            "wallpaper", "wallpapers", "anime", "highres", "absurdres", "original", "オリジナル"
        ]
        for tier in ResolutionTier.allCases {
            ignoredTokens.insert(tier.rawValue.lowercased())
        }
        for style in WallpaperStyleCategory.allCases {
            ignoredTokens.insert(style.rawValue.lowercased())
        }

        var rawPool: [String] = []
        if let anchor = reason.anchorTag {
            rawPool.append(anchor)
        }
        rawPool.append(contentsOf: tags)

        var seenLower = Set<String>()
        var result: [String] = []
        for raw in rawPool {
            var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            while cleaned.hasPrefix("#") {
                cleaned.removeFirst()
                cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            guard cleaned.count >= 2 else { continue }
            let lower = cleaned.lowercased()
            guard !ignoredTokens.contains(lower), !seenLower.contains(lower) else { continue }
            seenLower.insert(lower)
            result.append(cleaned)
            if result.count >= maxCount {
                break
            }
        }
        return result
    }
}

// MARK: - 端侧用户审美画像结构（Taste DNA）

public struct TagAffinity: Codable, Equatable, Identifiable, Sendable {
    public let displayName: String
    public let booruQueryTag: String?
    public let wallhavenQueryTerm: String?
    public let pixivQueryTag: String?
    public let dominantSource: TagSourceType
    public let weight: Double
    public let wallpaperCount: Int

    public var id: String { displayName.lowercased() }

    public init(
        displayName: String,
        booruQueryTag: String?,
        wallhavenQueryTerm: String?,
        pixivQueryTag: String? = nil,
        dominantSource: TagSourceType,
        weight: Double,
        wallpaperCount: Int
    ) {
        self.displayName = displayName
        self.booruQueryTag = booruQueryTag
        self.wallhavenQueryTerm = wallhavenQueryTerm
        self.pixivQueryTag = pixivQueryTag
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

    /// 本地图库各规范概念键 / 小写标签名的真实正证据质量 (normal*1.0 + favorite*3.0，驱动贝叶斯数量惯性护盾)
    public let tagPositiveEvidence: [String: Double]
    /// 本地图库各规范化画师键的真实正证据质量
    public let artistPositiveEvidence: [String: Double]
    /// 从本地「已屏蔽 (isGlobalBlocked)」壁纸自动提取的弱先验排斥概念权重
    public let blockedPriorConceptWeights: [String: Double]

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
        prefersAnimeFocus: Bool,
        tagPositiveEvidence: [String: Double] = [:],
        artistPositiveEvidence: [String: Double] = [:],
        blockedPriorConceptWeights: [String: Double] = [:]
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
        self.tagPositiveEvidence = tagPositiveEvidence
        self.artistPositiveEvidence = artistPositiveEvidence
        self.blockedPriorConceptWeights = blockedPriorConceptWeights
    }
}

// MARK: - 推荐负反馈（贝叶斯软账本 · 三维画风原型池 · 老虎机种子信誉 · 事务级无损点回撤销）

/// 跨语种对齐后的软负向概念账本条目（支持 21 天半衰期遗忘与正向入库自愈）
public struct SoftDislikeConceptEntry: Codable, Equatable, Identifiable, Sendable {
    public let conceptKey: String
    public var displayName: String
    public var booruNegativeTag: String?
    public var wallhavenNegativeTerm: String?
    public var isArtStyleMedium: Bool
    public var rawNegativeMass: Double
    public var hitCount: Int
    public var updatedAt: Date

    public var id: String { conceptKey }

    public init(
        conceptKey: String,
        displayName: String,
        booruNegativeTag: String?,
        wallhavenNegativeTerm: String?,
        isArtStyleMedium: Bool,
        rawNegativeMass: Double,
        hitCount: Int = 1,
        updatedAt: Date = Date()
    ) {
        self.conceptKey = conceptKey
        self.displayName = displayName
        self.booruNegativeTag = booruNegativeTag
        self.wallhavenNegativeTerm = wallhavenNegativeTerm
        self.isArtStyleMedium = isArtStyleMedium
        self.rawNegativeMass = max(0, rawNegativeMass)
        self.hitCount = max(0, hitCount)
        self.updatedAt = updatedAt
    }

    /// 按 21 天时间半衰期衰减后的当前有效负证据质量
    public func effectiveNegativeMass(at now: Date = Date(), halfLifeDays: Double = 21.0) -> Double {
        guard rawNegativeMass > 0 else { return 0 }
        let days = max(0.0, now.timeIntervalSince(updatedAt) / 86400.0)
        return rawNegativeMass * pow(0.5, days / max(1.0, halfLifeDays))
    }
}

/// 软负向画师降权账本条目
public struct SoftDislikeArtistEntry: Codable, Equatable, Identifiable, Sendable {
    public let artistKey: String
    public var authorName: String
    public var rawNegativeMass: Double
    public var hitCount: Int
    public var updatedAt: Date

    public var id: String { artistKey }

    public init(
        artistKey: String,
        authorName: String,
        rawNegativeMass: Double,
        hitCount: Int = 1,
        updatedAt: Date = Date()
    ) {
        self.artistKey = artistKey
        self.authorName = authorName
        self.rawNegativeMass = max(0, rawNegativeMass)
        self.hitCount = max(0, hitCount)
        self.updatedAt = updatedAt
    }

    public func effectiveNegativeMass(at now: Date = Date(), halfLifeDays: Double = 21.0) -> Double {
        guard rawNegativeMass > 0 else { return 0 }
        let days = max(0.0, now.timeIntervalSince(updatedAt) / 86400.0)
        return rawNegativeMass * pow(0.5, days / max(1.0, halfLifeDays))
    }
}

/// 协同裂变种子或审美子簇的 Beta 多臂老虎机转化信誉参数
public struct BanditArmStats: Codable, Equatable, Sendable {
    public var alphaAccept: Double
    public var betaDislike: Double
    public var updatedAt: Date

    public init(
        alphaAccept: Double = 0,
        betaDislike: Double = 0,
        updatedAt: Date = Date()
    ) {
        self.alphaAccept = max(0, alphaAccept)
        self.betaDislike = max(0, betaDislike)
        self.updatedAt = updatedAt
    }

    /// 动态信誉乘数：初始无反馈时为 1.0；入库转化越高趋向 1.6+，连续被点不喜欢则平滑衰减至 0.15~0.6 迫使切换其他种子
    public func trustMultiplier(at now: Date = Date(), halfLifeDays: Double = 28.0) -> Double {
        let days = max(0.0, now.timeIntervalSince(updatedAt) / 86400.0)
        let decay = pow(0.5, days / max(1.0, halfLifeDays))
        let effAlpha = alphaAccept * decay
        let effBeta = betaDislike * decay
        let ratio = 2.0 * (effAlpha + 2.0) / (effAlpha + effBeta + 4.0)
        return max(0.12, min(1.75, ratio))
    }
}

/// 端侧排斥画风纯视觉原型（保存 macOS Vision 神经视觉 FeaturePrint 归档与色彩影调指纹，捕捉无标签可描述的画风排斥）
public struct NegativeVisualStylePrototype: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let candidateKey: String
    public let featurePrintArchive: Data?
    public let standardColor: StandardColorCategory
    public let brightness: BrightnessLevel
    public let warmth: WarmthLevel
    public let isLowComplexityOrFlat: Bool
    public let styleAmplification: Double
    public let createdAt: Date

    public init(
        id: UUID = UUID(),
        candidateKey: String,
        featurePrintArchive: Data?,
        standardColor: StandardColorCategory,
        brightness: BrightnessLevel,
        warmth: WarmthLevel,
        isLowComplexityOrFlat: Bool,
        styleAmplification: Double = 1.0,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.candidateKey = candidateKey
        self.featurePrintArchive = featurePrintArchive
        self.standardColor = standardColor
        self.brightness = brightness
        self.warmth = warmth
        self.isLowComplexityOrFlat = isLowComplexityOrFlat
        self.styleAmplification = max(0.4, min(2.2, styleAmplification))
        self.createdAt = createdAt
    }

    public func effectiveStrength(at now: Date = Date(), halfLifeDays: Double = 21.0) -> Double {
        let days = max(0.0, now.timeIntervalSince(createdAt) / 86400.0)
        return styleAmplification * pow(0.5, days / max(1.0, halfLifeDays))
    }
}

/// 单次点击「不喜欢」产生的完整增量事务快照（支持用户在高斯模糊蒙版上随时再点回来时 100% 零误差逆向回滚）
public struct DislikeReversalTransaction: Codable, Equatable, Sendable {
    public let candidateKey: String
    public let createdAt: Date
    public var conceptMassDeltas: [String: Double]
    public var conceptPreviousTimestamps: [String: Date]
    public var newlyCreatedConceptKeys: Set<String>
    public var artistKey: String?
    public var artistMassDelta: Double
    public var wasArtistNewlyCreated: Bool
    public var seedId: String?
    public var seedBetaDelta: Double
    public var clusterId: String?
    public var clusterBetaDelta: Double
    public var colorCategory: StandardColorCategory?
    public var colorPenaltyDelta: Double
    public var brightnessLevel: BrightnessLevel?
    public var brightnessPenaltyDelta: Double
    public var visualPrototypeId: UUID?

    public init(
        candidateKey: String,
        createdAt: Date = Date(),
        conceptMassDeltas: [String: Double] = [:],
        conceptPreviousTimestamps: [String: Date] = [:],
        newlyCreatedConceptKeys: Set<String> = [],
        artistKey: String? = nil,
        artistMassDelta: Double = 0,
        wasArtistNewlyCreated: Bool = false,
        seedId: String? = nil,
        seedBetaDelta: Double = 0,
        clusterId: String? = nil,
        clusterBetaDelta: Double = 0,
        colorCategory: StandardColorCategory? = nil,
        colorPenaltyDelta: Double = 0,
        brightnessLevel: BrightnessLevel? = nil,
        brightnessPenaltyDelta: Double = 0,
        visualPrototypeId: UUID? = nil
    ) {
        self.candidateKey = candidateKey
        self.createdAt = createdAt
        self.conceptMassDeltas = conceptMassDeltas
        self.conceptPreviousTimestamps = conceptPreviousTimestamps
        self.newlyCreatedConceptKeys = newlyCreatedConceptKeys
        self.artistKey = artistKey
        self.artistMassDelta = artistMassDelta
        self.wasArtistNewlyCreated = wasArtistNewlyCreated
        self.seedId = seedId
        self.seedBetaDelta = seedBetaDelta
        self.clusterId = clusterId
        self.clusterBetaDelta = clusterBetaDelta
        self.colorCategory = colorCategory
        self.colorPenaltyDelta = colorPenaltyDelta
        self.brightnessLevel = brightnessLevel
        self.brightnessPenaltyDelta = brightnessPenaltyDelta
        self.visualPrototypeId = visualPrototypeId
    }
}

public struct ExposedVisualSignatureRecord: Codable, Equatable, Sendable {
    public let candidateKey: String
    public let anchor: DuplicateDetectionService.VisualDedupAnchor
    public let exposedAt: Date

    public init(
        candidateKey: String,
        anchor: DuplicateDetectionService.VisualDedupAnchor,
        exposedAt: Date = Date()
    ) {
        self.candidateKey = candidateKey
        self.anchor = anchor
        self.exposedAt = exposedAt
    }
}

public struct RecommendationFeedbackStore: Codable, Equatable, Sendable {
    /// 用户显式点过「不再推荐此图」的候选 uniqueKey
    public var dismissedCandidateKeys: Set<String>
    /// 用户显式选择「减少该标签推荐」的标签名（小写）
    public var dislikedTags: Set<String>
    /// 用户显式选择「屏蔽该画师推荐」的规范化画师标识或画师名（小写）
    public var blockedArtists: Set<String>
    /// 近期在任意推荐模式（每日特辑 / 猜你喜欢 / 换一批）已展示过的全部同源标识键及其曝光时间（保留 30 天对齐每日特辑完整周期防重）
    public var recentDailyExposedAt: [String: Date]
    /// 近期已展示推荐图片的视觉感知签名（防止跨图站推出同一张画的无 ID 搬运副本，上限滚动保留 1200 条覆盖 30 天全模式推荐）
    public var recentExposedVisualRecords: [ExposedVisualSignatureRecord]
    /// 0 图冷启动时用户点选的偏好题材流派
    public var coldStartPreferredStyles: Set<WallpaperStyleCategory>
    /// 0 图冷启动时用户点选的明暗倾向
    public var coldStartBrightness: BrightnessLevel?

    // --- V2 贝叶斯软负反馈、多臂老虎机信誉与三维画风排斥持久化账本 ---
    /// 当前页面上已覆盖高斯模糊蒙版（标记为不喜欢，但保留在原网格位置允许随时再点回来恢复）的候选 uniqueKey 集合
    public var softDislikedCandidateKeys: Set<String>
    /// 跨语种对齐后的软负向概念账本（Key: conceptKey）
    public var softDislikedConcepts: [String: SoftDislikeConceptEntry]
    /// 软负向画师降权账本（Key: normalizedArtistKey）
    public var softDislikedArtists: [String: SoftDislikeArtistEntry]
    /// 协同裂变种子 Beta 老虎机转化信誉表（Key: SeedArtworkAnchor.id）
    public var seedBanditStats: [String: BanditArmStats]
    /// 审美兴趣子簇 Beta 老虎机转化信誉表（Key: TasteInterestCluster.id）
    public var clusterBanditStats: [String: BanditArmStats]
    /// 色彩与明暗影调软排斥累加分
    public var softColorPenalties: [StandardColorCategory: Double]
    public var softBrightnessPenalties: [BrightnessLevel: Double]
    /// 端侧纯视觉排斥画风原型池（上限滚动保留 32 条）
    public var negativeVisualPrototypes: [NegativeVisualStylePrototype]
    /// 支持防手抖随时点回取消的精确回滚事务表（Key: candidate.uniqueKey）
    public var reversalTransactions: [String: DislikeReversalTransaction]

    public init(
        dismissedCandidateKeys: Set<String> = [],
        dislikedTags: Set<String> = [],
        blockedArtists: Set<String> = [],
        recentDailyExposedAt: [String: Date] = [:],
        recentExposedVisualRecords: [ExposedVisualSignatureRecord] = [],
        coldStartPreferredStyles: Set<WallpaperStyleCategory> = [],
        coldStartBrightness: BrightnessLevel? = nil,
        softDislikedCandidateKeys: Set<String> = [],
        softDislikedConcepts: [String: SoftDislikeConceptEntry] = [:],
        softDislikedArtists: [String: SoftDislikeArtistEntry] = [:],
        seedBanditStats: [String: BanditArmStats] = [:],
        clusterBanditStats: [String: BanditArmStats] = [:],
        softColorPenalties: [StandardColorCategory: Double] = [:],
        softBrightnessPenalties: [BrightnessLevel: Double] = [:],
        negativeVisualPrototypes: [NegativeVisualStylePrototype] = [],
        reversalTransactions: [String: DislikeReversalTransaction] = [:]
    ) {
        self.dismissedCandidateKeys = dismissedCandidateKeys
        self.dislikedTags = dislikedTags
        self.blockedArtists = blockedArtists
        self.recentDailyExposedAt = recentDailyExposedAt
        self.recentExposedVisualRecords = recentExposedVisualRecords
        self.coldStartPreferredStyles = coldStartPreferredStyles
        self.coldStartBrightness = coldStartBrightness
        self.softDislikedCandidateKeys = softDislikedCandidateKeys
        self.softDislikedConcepts = softDislikedConcepts
        self.softDislikedArtists = softDislikedArtists
        self.seedBanditStats = seedBanditStats
        self.clusterBanditStats = clusterBanditStats
        self.softColorPenalties = softColorPenalties
        self.softBrightnessPenalties = softBrightnessPenalties
        self.negativeVisualPrototypes = negativeVisualPrototypes
        self.reversalTransactions = reversalTransactions
    }

    private enum CodingKeys: String, CodingKey {
        case dismissedCandidateKeys
        case dislikedTags
        case blockedArtists
        case recentDailyExposedAt
        case recentExposedVisualRecords
        case coldStartPreferredStyles
        case coldStartBrightness
        case softDislikedCandidateKeys
        case softDislikedConcepts
        case softDislikedArtists
        case seedBanditStats
        case clusterBanditStats
        case softColorPenalties
        case softBrightnessPenalties
        case negativeVisualPrototypes
        case reversalTransactions
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.dismissedCandidateKeys = try c.decodeIfPresent(Set<String>.self, forKey: .dismissedCandidateKeys) ?? []
        self.dislikedTags = try c.decodeIfPresent(Set<String>.self, forKey: .dislikedTags) ?? []
        self.blockedArtists = try c.decodeIfPresent(Set<String>.self, forKey: .blockedArtists) ?? []
        self.recentDailyExposedAt = try c.decodeIfPresent([String: Date].self, forKey: .recentDailyExposedAt) ?? [:]
        self.recentExposedVisualRecords = try c.decodeIfPresent([ExposedVisualSignatureRecord].self, forKey: .recentExposedVisualRecords) ?? []
        self.coldStartPreferredStyles = try c.decodeIfPresent(Set<WallpaperStyleCategory>.self, forKey: .coldStartPreferredStyles) ?? []
        self.coldStartBrightness = try c.decodeIfPresent(BrightnessLevel.self, forKey: .coldStartBrightness)
        self.softDislikedCandidateKeys = try c.decodeIfPresent(Set<String>.self, forKey: .softDislikedCandidateKeys) ?? []
        self.softDislikedConcepts = try c.decodeIfPresent([String: SoftDislikeConceptEntry].self, forKey: .softDislikedConcepts) ?? [:]
        self.softDislikedArtists = try c.decodeIfPresent([String: SoftDislikeArtistEntry].self, forKey: .softDislikedArtists) ?? [:]
        self.seedBanditStats = try c.decodeIfPresent([String: BanditArmStats].self, forKey: .seedBanditStats) ?? [:]
        self.clusterBanditStats = try c.decodeIfPresent([String: BanditArmStats].self, forKey: .clusterBanditStats) ?? [:]
        self.softColorPenalties = try c.decodeIfPresent([StandardColorCategory: Double].self, forKey: .softColorPenalties) ?? [:]
        self.softBrightnessPenalties = try c.decodeIfPresent([BrightnessLevel: Double].self, forKey: .softBrightnessPenalties) ?? [:]
        self.negativeVisualPrototypes = try c.decodeIfPresent([NegativeVisualStylePrototype].self, forKey: .negativeVisualPrototypes) ?? []
        self.reversalTransactions = try c.decodeIfPresent([String: DislikeReversalTransaction].self, forKey: .reversalTransactions) ?? [:]
    }

    /// 当前是否有任何已学习到的软负反馈或画风排斥记录
    public var hasActiveSoftDislikeLearning: Bool {
        !softDislikedCandidateKeys.isEmpty ||
        !softDislikedConcepts.isEmpty ||
        !softDislikedArtists.isEmpty ||
        !negativeVisualPrototypes.isEmpty ||
        seedBanditStats.values.contains(where: { $0.betaDislike > 0 })
    }

    /// 一键清空所有软负反馈与画风排斥学习记忆（保留显式永久屏蔽画师、曝光防重与冷启动设置）
    public mutating func resetSoftDislikeLearning() {
        softDislikedCandidateKeys.removeAll()
        softDislikedConcepts.removeAll()
        softDislikedArtists.removeAll()
        for key in seedBanditStats.keys {
            seedBanditStats[key]?.betaDislike = 0
        }
        for key in clusterBanditStats.keys {
            clusterBanditStats[key]?.betaDislike = 0
        }
        softColorPenalties.removeAll()
        softBrightnessPenalties.removeAll()
        negativeVisualPrototypes.removeAll()
        reversalTransactions.removeAll()
    }

    /// 判断某个候选是否已在近期批次中推荐展示过（同时检查 uniqueKey、pixivId、MD5 与规范化来源键）
    public func hasRecentlyExposed(_ candidate: RecommendationCandidate) -> Bool {
        for key in candidate.allDeduplicationIdentityKeys {
            if recentDailyExposedAt[key] != nil {
                return true
            }
        }
        if recentDailyExposedAt[candidate.uniqueKey] != nil {
            return true
        }
        return false
    }

    /// 将一批已展示的推荐候选及其视觉感知签名写入防重记忆库
    public mutating func recordExposedBatch(
        _ candidates: [RecommendationCandidate],
        visualAnchorsByKey: [String: DuplicateDetectionService.VisualDedupAnchor] = [:],
        now: Date = Date()
    ) {
        for item in candidates {
            recentDailyExposedAt[item.uniqueKey] = now
            for idKey in item.allDeduplicationIdentityKeys {
                recentDailyExposedAt[idKey] = now
            }
            if let anchor = visualAnchorsByKey[item.uniqueKey] {
                recentExposedVisualRecords.removeAll { $0.candidateKey == item.uniqueKey }
                recentExposedVisualRecords.append(
                    ExposedVisualSignatureRecord(
                        candidateKey: item.uniqueKey,
                        anchor: anchor,
                        exposedAt: now
                    )
                )
            }
        }
        if recentExposedVisualRecords.count > 1200 {
            recentExposedVisualRecords = Array(recentExposedVisualRecords.suffix(1200))
        }
    }

    /// 融合持久化历史库中仍在有效期内的推荐候选同源标识键，构建供新一轮召回使用的零重复反馈快照
    public func mergingActivePersistedIdentityKeys(
        _ persistedKeys: Set<String>,
        now: Date = Date()
    ) -> RecommendationFeedbackStore {
        guard !persistedKeys.isEmpty else { return self }
        var copy = self
        for key in persistedKeys where copy.recentDailyExposedAt[key] == nil {
            copy.recentDailyExposedAt[key] = now
        }
        return copy
    }

    /// 清理超过 30 天的陈旧曝光记录及过期软负反馈快照，既覆盖 30 天持久化防重又防止 JSON 无限增长
    public mutating func pruneExpiredExposures(now: Date = Date(), retentionDays: Double = 30) {
        let cutoff = now.addingTimeInterval(-retentionDays * 86400)
        recentDailyExposedAt = recentDailyExposedAt.filter { $0.value >= cutoff }
        recentExposedVisualRecords = recentExposedVisualRecords.filter { $0.exposedAt >= cutoff }

        let txCutoff = now.addingTimeInterval(-7 * 86400)
        reversalTransactions = reversalTransactions.filter { $0.value.createdAt >= txCutoff }
        softDislikedConcepts = softDislikedConcepts.filter { $0.value.effectiveNegativeMass(at: now) >= 0.05 }
        softDislikedArtists = softDislikedArtists.filter { $0.value.effectiveNegativeMass(at: now) >= 0.05 }
        negativeVisualPrototypes = Array(
            negativeVisualPrototypes
                .filter { $0.effectiveStrength(at: now) >= 0.08 }
                .suffix(32)
        )
    }
}

// MARK: - 每日灵感特辑本地磁盘快照

public struct DailyDigestSnapshot: Codable, Equatable, Sendable {
    public static let currentSchemaVersion: Int = 6

    public let schemaVersion: Int
    public let dateKey: String
    public let generatedAt: Date
    public var isRead: Bool
    public var candidates: [RecommendationCandidate]
    /// 已通过端侧抠脸质检的多页候选列表（支持打开即翻页浏览）
    public var pages: [[RecommendationCandidate]]?

    public init(
        schemaVersion: Int = Self.currentSchemaVersion,
        dateKey: String,
        generatedAt: Date = Date(),
        isRead: Bool = false,
        candidates: [RecommendationCandidate],
        pages: [[RecommendationCandidate]]? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.dateKey = dateKey
        self.generatedAt = generatedAt
        self.isRead = isRead
        self.candidates = candidates
        self.pages = pages
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, dateKey, generatedAt, isRead, candidates, pages
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        self.dateKey = try c.decode(String.self, forKey: .dateKey)
        self.generatedAt = try c.decode(Date.self, forKey: .generatedAt)
        self.isRead = try c.decode(Bool.self, forKey: .isRead)
        self.candidates = try c.decode([RecommendationCandidate].self, forKey: .candidates)
        self.pages = try c.decodeIfPresent([[RecommendationCandidate]].self, forKey: .pages)
    }

    public static func makeDateKey(for date: Date = Date(), calendar: Calendar = .current) -> String {
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", comps.year ?? 2026, comps.month ?? 1, comps.day ?? 1)
    }
}

// MARK: - 三模式统一推荐历史持久化批次模型（每日特辑 30 天 · 猜你喜欢 7 天 · 以图寻觅 1 天）

public enum DiscoverBatchTriggerSource: String, Codable, Equatable, Sendable {
    case scheduledDaily = "scheduledDaily"   // 每日固定时间自动生成（及同步更新猜你喜欢）
    case manualRefresh = "manualRefresh"     // 用户手动点击「换一批」或首次冷启动生成
    case seedSearch = "seedSearch"           // 「以图寻觅」种子检索
    case legacyMigrated = "legacyMigrated"   // 旧版 daily_*.json 自动迁移

    public var shortBadgeText: String {
        switch self {
        case .scheduledDaily: return "每日定时"
        case .manualRefresh: return "手动换批"
        case .seedSearch: return "以图寻觅"
        case .legacyMigrated: return "历史特辑"
        }
    }
}

public struct PersistedDiscoverBatch: Codable, Identifiable, Equatable, Sendable {
    public static let fixedPageSize: Int = 20

    public let id: String
    public let mode: DiscoverFeedMode
    public let dateKey: String
    public var seedLookupKey: String?
    public var titleLabel: String
    public let triggerSource: DiscoverBatchTriggerSource
    public let createdAt: Date
    public var updatedAt: Date
    public var expiresAt: Date
    public var isRead: Bool
    public var focusedClusterId: String?
    public var seedDescriptor: SeedWallpaperDescriptor?
    public var similarFocusMode: SimilarExploreFocusMode?
    public var activeAnchorTags: [String]?
    /// 已通过质检的有序推荐候选列表（落盘前已剔除所有不喜欢与已屏蔽项，展示时按每页固定 20 张自动向前补齐切片）
    public var verifiedCandidates: [RecommendationCandidate]
    /// 尚未执行端侧抠脸质检的储备池候选（供翻页或当前页不足 20 张时自动精审补位）
    public var pendingUnverifiedPool: [RecommendationCandidate]

    public init(
        id: String,
        mode: DiscoverFeedMode,
        dateKey: String,
        seedLookupKey: String? = nil,
        titleLabel: String,
        triggerSource: DiscoverBatchTriggerSource,
        createdAt: Date = Date(),
        updatedAt: Date? = nil,
        expiresAt: Date? = nil,
        isRead: Bool = false,
        focusedClusterId: String? = nil,
        seedDescriptor: SeedWallpaperDescriptor? = nil,
        similarFocusMode: SimilarExploreFocusMode? = nil,
        activeAnchorTags: [String]? = nil,
        verifiedCandidates: [RecommendationCandidate],
        pendingUnverifiedPool: [RecommendationCandidate] = []
    ) {
        self.id = id
        self.mode = mode
        self.dateKey = dateKey
        self.seedLookupKey = seedLookupKey
        self.titleLabel = titleLabel
        self.triggerSource = triggerSource
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
        self.expiresAt = expiresAt ?? createdAt.addingTimeInterval(mode.persistenceTTLSeconds)
        self.isRead = isRead
        self.focusedClusterId = focusedClusterId
        self.seedDescriptor = seedDescriptor
        self.similarFocusMode = similarFocusMode
        self.activeAnchorTags = activeAnchorTags
        self.verifiedCandidates = Self.deduplicateOrderedCandidates(verifiedCandidates)
        let verifiedKeys = Set(self.verifiedCandidates.map(\.uniqueKey))
        self.pendingUnverifiedPool = Self.deduplicateOrderedCandidates(
            pendingUnverifiedPool.filter { !verifiedKeys.contains($0.uniqueKey) }
        )
    }

    public static func makeDailyBatchId(for dateKey: String) -> String {
        "daily:\(dateKey)"
    }

    public static func makeForYouBatchId(at date: Date = Date()) -> String {
        let ms = Int64(date.timeIntervalSince1970 * 1000)
        let short = UUID().uuidString.prefix(6).lowercased()
        return "foryou:\(ms)_\(short)"
    }

    public static func makeSimilarBatchId(lookupKey: String) -> String {
        "similar:\(lookupKey)"
    }

    public func isExpired(at now: Date = Date()) -> Bool {
        expiresAt <= now
    }

    /// 格式化剩余有效时间标签（如 "剩余 29 天"、"剩余 6 天"、"剩余 21 小时"）
    public func remainingValidityLabel(at now: Date = Date()) -> String {
        let remaining = max(0, expiresAt.timeIntervalSince(now))
        if remaining >= 86400 * 1.5 {
            let days = Int(ceil(remaining / 86400.0))
            return "剩余 \(days) 天"
        } else if remaining >= 3600 {
            let hours = max(1, Int(ceil(remaining / 3600.0)))
            return "剩余 \(hours) 小时"
        } else {
            let mins = max(1, Int(ceil(remaining / 60.0)))
            return "剩余 \(mins) 分钟"
        }
    }

    /// 按固定每页 20 张将任意有序候选数组切片（不足 20 张自动由后续元素向前紧密补齐）
    public static func sliceIntoFixedPages(
        _ orderedCandidates: [RecommendationCandidate],
        pageSize: Int = Self.fixedPageSize
    ) -> [[RecommendationCandidate]] {
        let step = max(1, pageSize)
        guard !orderedCandidates.isEmpty else { return [] }
        var pages: [[RecommendationCandidate]] = []
        pages.reserveCapacity((orderedCandidates.count + step - 1) / step)
        var offset = 0
        while offset < orderedCandidates.count {
            let end = min(offset + step, orderedCandidates.count)
            pages.append(Array(orderedCandidates[offset..<end]))
            offset = end
        }
        return pages
    }

    public static func deduplicateOrderedCandidates(
        _ raw: [RecommendationCandidate]
    ) -> [RecommendationCandidate] {
        var seen = Set<String>()
        var out: [RecommendationCandidate] = []
        out.reserveCapacity(raw.count)
        for item in raw {
            if seen.insert(item.uniqueKey).inserted {
                out.append(item)
            }
        }
        return out
    }

    /// 返回剔除所有已标记「不喜欢 / 已隐藏 / 已屏蔽画师」图片后的纯净持久化副本（确保不喜欢的图片绝不落盘保存）
    public func sanitizedForPersistence(using feedback: RecommendationFeedbackStore) -> PersistedDiscoverBatch {
        let filterFn: (RecommendationCandidate) -> Bool = { item in
            if feedback.softDislikedCandidateKeys.contains(item.uniqueKey) {
                return false
            }
            if feedback.dismissedCandidateKeys.contains(item.uniqueKey) {
                return false
            }
            if let ak = item.normalizedArtistKey, feedback.blockedArtists.contains(ak) {
                return false
            }
            if let aname = item.authorName?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
               !aname.isEmpty,
               feedback.blockedArtists.contains(aname) {
                return false
            }
            return true
        }
        var copy = self
        copy.verifiedCandidates = Self.deduplicateOrderedCandidates(copy.verifiedCandidates.filter(filterFn))
        let vKeys = Set(copy.verifiedCandidates.map(\.uniqueKey))
        copy.pendingUnverifiedPool = Self.deduplicateOrderedCandidates(
            copy.pendingUnverifiedPool.filter { !vKeys.contains($0.uniqueKey) && filterFn($0) }
        )
        if var seed = copy.seedDescriptor, case .bridging = seed.bridgeStatus {
            seed.bridgeStatus = seed.hasUpstreamPlatformIdentity ? .notNeeded : .localFeaturesOnly
            copy.seedDescriptor = seed
        }
        return copy
    }

    public func toDailyDigestSnapshot() -> DailyDigestSnapshot {
        let sliced = Self.sliceIntoFixedPages(verifiedCandidates, pageSize: Self.fixedPageSize)
        return DailyDigestSnapshot(
            dateKey: dateKey,
            generatedAt: createdAt,
            isRead: isRead,
            candidates: sliced.first ?? [],
            pages: sliced
        )
    }
}

// MARK: - 零污染「桌面一键试映」会话快照

public struct DesktopTrialSession: Equatable, Sendable {
    public let candidate: RecommendationCandidate
    public let tempFileURL: URL
    public let startedAt: Date
    public let savedActiveScreenWallpapers: [String: UUID]
    public let savedActiveScreenScalingModes: [String: WallpaperScalingMode]
    public let savedActiveSpaceWallpapers: [String: UUID]
    public let savedActiveSpaceScalingModes: [String: WallpaperScalingMode]
    public let savedSystemDesktopURLsByScreenId: [String: URL]
    public let wasEnginePausedBeforeTrial: Bool

    public init(
        candidate: RecommendationCandidate,
        tempFileURL: URL,
        startedAt: Date = Date(),
        savedActiveScreenWallpapers: [String: UUID],
        savedActiveScreenScalingModes: [String: WallpaperScalingMode],
        savedActiveSpaceWallpapers: [String: UUID] = [:],
        savedActiveSpaceScalingModes: [String: WallpaperScalingMode] = [:],
        savedSystemDesktopURLsByScreenId: [String: URL],
        wasEnginePausedBeforeTrial: Bool
    ) {
        self.candidate = candidate
        self.tempFileURL = tempFileURL
        self.startedAt = startedAt
        self.savedActiveScreenWallpapers = savedActiveScreenWallpapers
        self.savedActiveScreenScalingModes = savedActiveScreenScalingModes
        self.savedActiveSpaceWallpapers = savedActiveSpaceWallpapers
        self.savedActiveSpaceScalingModes = savedActiveSpaceScalingModes
        self.savedSystemDesktopURLsByScreenId = savedSystemDesktopURLsByScreenId
        self.wasEnginePausedBeforeTrial = wasEnginePausedBeforeTrial
    }
}
