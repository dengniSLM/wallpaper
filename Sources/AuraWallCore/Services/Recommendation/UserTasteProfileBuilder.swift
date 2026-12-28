import Foundation

// MARK: - 纯端侧多维用户审美画像引擎（行为加权 + 60 天半衰期衰减 + TF-IDF 泛词抑制 + 分簇建模）

public enum UserTasteProfileBuilder {

    /// 标签来源置信度先验系数（手动标签与精准角色/IP 权重显著高于泛化 AI 标签）
    public static func sourceConfidenceWeight(for source: TagSourceType) -> Double {
        switch source {
        case .manual: return 1.65
        case .character: return 1.50
        case .copyright: return 1.45
        case .web: return 1.25
        case .folder: return 1.15
        case .vision: return 1.00
        }
    }

    /// 计算单张本地壁纸的综合喜爱度权重
    public static func computeWallpaperPreferenceWeight(
        item: WallpaperItem,
        albumMemberIds: Set<UUID>,
        activeDesktopIds: Set<UUID>,
        now: Date = Date()
    ) -> Double {
        guard !item.isGlobalBlocked else { return 0.0 }

        var signal: Double = 1.0
        if item.isFavorite {
            signal += 3.5
        }
        if albumMemberIds.contains(item.id) {
            signal += 1.8
        }
        if activeDesktopIds.contains(item.id) {
            signal += 2.5
        }
        if let lastUsed = item.lastUsedAt {
            let daysSinceUsed = max(0.0, now.timeIntervalSince(lastUsed) / 86400.0)
            signal += 1.5 * exp(-daysSinceUsed / 14.0)
        }

        // 60 天时间半衰期衰减：既敏锐响应最近 1~2 个月的新审美兴趣，又保留 40% 的长期收藏底色
        let anchorDate = item.lastUsedAt ?? item.createdAt
        let daysSinceAnchor = max(0.0, now.timeIntervalSince(anchorDate) / 86400.0)
        let decay = 0.40 + 0.60 * exp(-daysSinceAnchor / 60.0)

        return signal * decay
    }

    /// 基于本地图库、相册、当前屏幕环境与历史负反馈构建用户审美画像（耗时 < 15ms，100% 端侧隐私计算）
    public static func buildProfile(
        wallpapers: [WallpaperItem],
        albums: [AlbumItem] = [],
        activeDesktopIds: Set<UUID> = [],
        environment: EnvironmentSnapshot = EnvironmentSnapshot(),
        feedback: RecommendationFeedbackStore = RecommendationFeedbackStore(),
        now: Date = Date()
    ) -> UserTasteProfile {
        let validItems = wallpapers.filter { !$0.isGlobalBlocked }
        let favoriteCount = validItems.filter(\.isFavorite).count

        // 解析当前硬件屏幕目标比例与最大分辨率
        var targetAspects = Set(environment.screens.map(\.aspectCategory))
        if targetAspects.isEmpty {
            targetAspects = [.standardLandscape]
        }
        let maxW = max(1920, environment.screens.map(\.pixelWidth).max() ?? 2560)
        let maxH = max(1080, environment.screens.map(\.pixelHeight).max() ?? 1440)

        // 冷启动判定（有效壁纸不足 3 张）
        if validItems.count < 3 {
            return buildColdStartProfile(
                validItems: validItems,
                favoriteCount: favoriteCount,
                environment: environment,
                feedback: feedback,
                targetAspects: targetAspects,
                maxW: maxW,
                maxH: maxH,
                now: now
            )
        }

        var albumMemberIds = Set<UUID>()
        for album in albums {
            albumMemberIds.formUnion(album.wallpaperIds)
        }

        let totalDocs = Double(validItems.count)

        // 1. 统计各维累加器
        var styleWeightSum: [WallpaperStyleCategory: Double] = [:]
        var styleCounts: [WallpaperStyleCategory: Int] = [:]
        var colorWeightSum: [StandardColorCategory: Double] = [:]
        var brightnessWeightSum: [BrightnessLevel: Double] = [:]

        struct TagAccumulator {
            var displayName: String
            var rawWeightSum: Double = 0
            var docCount: Int = 0
            var bestSource: TagSourceType = .vision
            var bestSourcePriority: Double = 0
            var styleVotes: [WallpaperStyleCategory: Double] = [:]
        }
        var tagStats: [String: TagAccumulator] = [:]

        struct ArtistAccumulator {
            var artistKey: String
            var authorName: String
            var authorId: String?
            var platform: WallpaperSourcePlatform
            var weightSum: Double = 0
            var count: Int = 0
            var favCount: Int = 0
        }
        var artistStats: [String: ArtistAccumulator] = [:]

        var seedCandidates: [SeedArtworkAnchor] = []
        var styleBestHex: [WallpaperStyleCategory: (hex: String, weight: Double)] = [:]

        // 统计本地图库中各规范概念键与画师的真实壁纸数量证据质量 M_pos (普通*1.0 + 收藏*3.0)，驱动连续贝叶斯数量惯性护盾
        var tagPositiveEvidence: [String: Double] = [:]
        var artistPositiveEvidence: [String: Double] = [:]

        for item in validItems {
            let itemEvidenceMass: Double = item.isFavorite ? 3.0 : 1.0
            let w = computeWallpaperPreferenceWeight(
                item: item,
                albumMemberIds: albumMemberIds,
                activeDesktopIds: activeDesktopIds,
                now: now
            )
            guard w > 0 else { continue }

            let style = item.styleCategory
            styleWeightSum[style, default: 0] += w
            styleCounts[style, default: 0] += 1
            colorWeightSum[item.standardColor, default: 0] += w
            brightnessWeightSum[item.brightnessLevel, default: 0] += w

            if w > (styleBestHex[style]?.weight ?? -1) {
                styleBestHex[style] = (item.primaryHex, w)
            }

            // 提取可用于协同过滤裂变的原站种子锚点（支持显式 artworkId、来源 URL 穿透及本地文件名推断）
            let resolvedSeed = extractSeedAnchor(from: item, weight: w)
            if let resolvedSeed {
                seedCandidates.append(resolvedSeed)
            }

            // 聚合画师偏好（排除已屏蔽画师；对纯数字 UID 或关联了 Pixiv 种子的条目统一归一化至 .pixiv，避免跨目录/图站割裂同一画师权重）
            if let authorName = item.authorName?.trimmingCharacters(in: .whitespacesAndNewlines),
               !authorName.isEmpty {
                let cleanAuthorId = item.authorId?.trimmingCharacters(in: .whitespacesAndNewlines)
                let isNumericPixivUID = (cleanAuthorId?.isEmpty == false && cleanAuthorId?.allSatisfy(\.isNumber) == true)
                let platformForArtist: WallpaperSourcePlatform = {
                    if item.sourcePlatform == .pixiv
                        || (item.sourcePageUrl?.contains("pixiv.net") == true)
                        || resolvedSeed?.platform == .pixiv
                        || isNumericPixivUID {
                        return .pixiv
                    }
                    return item.sourcePlatform
                }()
                let artistKey: String
                if let aid = cleanAuthorId, !aid.isEmpty {
                    artistKey = "\(platformForArtist.rawValue):\(aid.lowercased())"
                } else {
                    artistKey = "name:\(authorName.lowercased())"
                }

                let isBlocked = feedback.blockedArtists.contains(artistKey)
                    || feedback.blockedArtists.contains(authorName.lowercased())
                if !isBlocked {
                    artistPositiveEvidence[artistKey, default: 0] += itemEvidenceMass
                    let softArtistNeg = feedback.softDislikedArtists[artistKey]?.effectiveNegativeMass(at: now) ?? 0
                    let artistShield = DislikeSteeringEngine.bayesianPriorShield(positiveMass: artistPositiveEvidence[artistKey] ?? 1.0)
                    let artistDamping = max(0.25, 1.0 - 0.55 * (softArtistNeg / max(0.8, artistShield)))

                    var acc = artistStats[artistKey] ?? ArtistAccumulator(
                        artistKey: artistKey,
                        authorName: authorName,
                        authorId: (cleanAuthorId?.isEmpty == false) ? cleanAuthorId : nil,
                        platform: platformForArtist
                    )
                    acc.weightSum += w * (item.isFavorite ? 1.25 : 1.0) * artistDamping
                    acc.count += 1
                    if item.isFavorite { acc.favCount += 1 }
                    if acc.authorId == nil, let aid = cleanAuthorId, !aid.isEmpty {
                        acc.authorId = aid
                    }
                    artistStats[artistKey] = acc
                }
            }

            // 聚合标签统计与贝叶斯数量证据质量
            var seenTagKeysInItem = Set<String>()
            var seenCanonicalInItem = Set<String>()
            for entry in item.tags {
                let trimmed = entry.name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard trimmed.count >= 2 else { continue }
                let key = trimmed.lowercased()
                guard !seenTagKeysInItem.contains(key) else { continue }
                seenTagKeysInItem.insert(key)

                tagPositiveEvidence[key, default: 0] += itemEvidenceMass
                if let resolvedConcept = AnimeTagKnowledgeBase.resolveCanonicalDislikeConcept(for: trimmed),
                   seenCanonicalInItem.insert(resolvedConcept.conceptKey).inserted {
                    tagPositiveEvidence[resolvedConcept.conceptKey, default: 0] += itemEvidenceMass
                }

                // 跳过用户显式硬降权的旧版标签
                if feedback.dislikedTags.contains(key) { continue }

                let srcWeight = sourceConfidenceWeight(for: entry.source)
                var acc = tagStats[key] ?? TagAccumulator(displayName: trimmed)
                acc.rawWeightSum += w * srcWeight
                acc.docCount += 1
                if srcWeight > acc.bestSourcePriority {
                    acc.bestSourcePriority = srcWeight
                    acc.bestSource = entry.source
                    acc.displayName = trimmed
                }
                acc.styleVotes[style, default: 0] += w
                tagStats[key] = acc
            }
        }

        // 2. 计算 TF-IDF 加权后的标签亲和度
        var allAffinities: [(affinity: TagAffinity, primaryStyle: WallpaperStyleCategory)] = []
        allAffinities.reserveCapacity(tagStats.count)

        for (_, acc) in tagStats {
            let priorPenalty = AnimeTagKnowledgeBase.structuralGenericPenaltyFactor(for: acc.displayName)
            guard priorPenalty > 0.2 else { continue }

            // 平滑本地 IDF：既适度压制全库刷屏泛词，又不会过度惩罚用户专一喜爱的核心角色/主题
            let idf = log(1.0 + (totalDocs + 2.0) / (Double(acc.docCount) + 1.0))

            let booruTag = AnimeTagKnowledgeBase.reverseCanonicalBooruTag(for: acc.displayName)
            let wallhavenTerm = AnimeTagKnowledgeBase.reverseWallhavenQueryTerm(for: acc.displayName)
            let pixivTag = AnimeTagKnowledgeBase.reversePixivQueryTag(for: acc.displayName, booruTag: booruTag)
            let conceptLookupKey = (booruTag ?? acc.displayName).lowercased()

            // 融合软负向账本与贝叶斯数量惯性护盾：陌生或少量图标签被点不喜欢后权重显著收缩，大量收藏的本命词稳固抗抖动
            let softNeg = feedback.softDislikedConcepts[conceptLookupKey]?.effectiveNegativeMass(at: now) ?? 0
            let posMass = tagPositiveEvidence[conceptLookupKey] ?? Double(acc.docCount)
            let shield = DislikeSteeringEngine.bayesianPriorShield(positiveMass: posMass)
            let dislikeDamping = max(0.15, 1.0 - 0.65 * (softNeg / max(0.8, shield)))

            let finalWeight = acc.rawWeightSum * max(0.55, idf) * priorPenalty * dislikeDamping

            let primaryStyle = acc.styleVotes.max(by: { $0.value < $1.value })?.key ?? .anime
            let affinity = TagAffinity(
                displayName: acc.displayName,
                booruQueryTag: booruTag,
                wallhavenQueryTerm: wallhavenTerm,
                pixivQueryTag: pixivTag,
                dominantSource: acc.bestSource,
                weight: finalWeight,
                wallpaperCount: acc.docCount
            )
            allAffinities.append((affinity, primaryStyle))
        }

        allAffinities.sort { $0.affinity.weight > $1.affinity.weight }

        let topCharactersAndIPs = allAffinities
            .map(\.affinity)
            .filter { $0.dominantSource == .character || $0.dominantSource == .copyright }
            .prefix(12)
            .map { $0 }

        let topAestheticTags = allAffinities
            .map(\.affinity)
            .filter { $0.dominantSource != .character && $0.dominantSource != .copyright }
            .prefix(16)
            .map { $0 }

        // 3. 排序题材占比与喜爱画师
        let totalStyleWeight = max(0.001, styleWeightSum.values.reduce(0, +))
        let styleShares: [StyleShareEntry] = styleWeightSum
            .map { (style, wSum) in
                StyleShareEntry(
                    style: style,
                    share: wSum / totalStyleWeight,
                    count: styleCounts[style] ?? 0
                )
            }
            .sorted { $0.share > $1.share }

        let animeShare = styleShares.first(where: { $0.style == .anime })?.share ?? 0
        let prefersAnimeFocus = animeShare >= 0.25 || !topCharactersAndIPs.isEmpty

        let topArtists = artistStats.values
            .map {
                ArtistAffinity(
                    artistKey: $0.artistKey,
                    authorName: $0.authorName,
                    authorId: $0.authorId,
                    platform: $0.platform,
                    weight: $0.weightSum,
                    wallpaperCount: $0.count,
                    favoriteCount: $0.favCount
                )
            }
            .sorted { a, b in
                if abs(a.weight - b.weight) > 0.01 { return a.weight > b.weight }
                return a.favoriteCount > b.favoriteCount
            }
            .prefix(12)
            .map { $0 }

        let preferredColors = colorWeightSum
            .sorted { $0.value > $1.value }
            .prefix(4)
            .map(\.key)

        let preferredBrightness: BrightnessLevel = {
            if environment.appearance == .dark,
               (brightnessWeightSum[.dark] ?? 0) >= (brightnessWeightSum[.light] ?? 0) * 0.65 {
                return .dark
            }
            return brightnessWeightSum.max(by: { $0.value < $1.value })?.key ?? .neutral
        }()

        // 4. 构建独立审美兴趣子簇（按主导题材与核心角色/主题拆分，避免跨题材标签混拼）
        var clusters: [TasteInterestCluster] = []
        let dominantColorFallback = preferredColors.first ?? .blue

        // 优先为排名前 4 的高频角色/作品 IP 建立专属二次元子簇（保障单标签限流 2 张后跨角色多样性充足）
        for charTag in topCharactersAndIPs.prefix(4) where (charTag.booruQueryTag != nil || charTag.pixivQueryTag != nil) {
            let companionTags = topAestheticTags
                .filter { $0.booruQueryTag != nil || $0.pixivQueryTag != nil }
                .prefix(3)
            let clusterId = "char_\(charTag.displayName.lowercased())"
            clusters.append(
                TasteInterestCluster(
                    id: clusterId,
                    title: "#\(charTag.displayName)",
                    iconName: charTag.dominantSource == .character ? "sparkles" : "tv.fill",
                    styleCategory: .anime,
                    weightShare: min(0.45, max(0.16, animeShare * 0.6)),
                    coreTags: [charTag] + companionTags,
                    dominantColor: dominantColorFallback,
                    dominantHex: styleBestHex[.anime]?.hex ?? "#3A4E7A"
                )
            )
        }

        // 为排名前 3 的主导题材大类生成主题簇（保留占比 >= 4% 的真实兴趣题材，方便用户随时跨流派探索）
        for entry in styleShares.prefix(3) where entry.share >= 0.04 {
            let styleTags = allAffinities
                .filter { $0.primaryStyle == entry.style && ($0.affinity.booruQueryTag != nil || $0.affinity.wallhavenQueryTerm != nil || $0.affinity.pixivQueryTag != nil) }
                .map(\.affinity)
                .prefix(6)
                .map { $0 }

            let clusterTitle: String
            if let firstTag = styleTags.first {
                clusterTitle = "\(entry.style.rawValue) · \(firstTag.displayName)"
            } else {
                clusterTitle = entry.style.rawValue
            }
            let clusterId = "style_\(entry.style.rawValue)"
            clusters.append(
                TasteInterestCluster(
                    id: clusterId,
                    title: clusterTitle,
                    iconName: entry.style.iconName,
                    styleCategory: entry.style,
                    weightShare: entry.share,
                    coreTags: styleTags,
                    dominantColor: dominantColorFallback,
                    dominantHex: styleBestHex[entry.style]?.hex ?? "#2B3548"
                )
            )
        }

        // 从本地「已屏蔽 (isGlobalBlocked)」壁纸提取非核心异类标签的弱排斥先验
        var blockedPriorConceptWeights: [String: Double] = [:]
        for blockedItem in wallpapers where blockedItem.isGlobalBlocked {
            for entry in blockedItem.tags {
                guard let concept = AnimeTagKnowledgeBase.resolveCanonicalDislikeConcept(for: entry.name) else { continue }
                let posMass = tagPositiveEvidence[concept.conceptKey] ?? 0
                // 仅对在正常图库中几乎未出现过的异类特征提取弱排斥先验，绝不污染正常收藏标签
                if posMass < 1.5 {
                    blockedPriorConceptWeights[concept.conceptKey, default: 0] += 0.45
                }
            }
        }

        // 结合多臂老虎机转化信誉对子簇权重进行动态微调排序
        clusters = clusters.map { cluster in
            let mult = feedback.clusterBanditStats[cluster.id]?.trustMultiplier(at: now) ?? 1.0
            return TasteInterestCluster(
                id: cluster.id,
                title: cluster.title,
                iconName: cluster.iconName,
                styleCategory: cluster.styleCategory,
                weightShare: cluster.weightShare * mult,
                coreTags: cluster.coreTags,
                dominantColor: cluster.dominantColor,
                dominantHex: cluster.dominantHex
            )
        }
        .sorted { $0.weightShare > $1.weightShare }

        // 去重并结合种子 Beta 老虎机信誉分动态排序种子作品锚点（被连续点「不喜欢」的画风种子自动退居队尾，让位给高信誉种子！）
        var seenSeedKeys = Set<String>()
        let deduplicatedSeeds = seedCandidates
            .map { seed -> SeedArtworkAnchor in
                let banditTrust = feedback.seedBanditStats[seed.id]?.trustMultiplier(at: now) ?? 1.0
                return SeedArtworkAnchor(
                    wallpaperId: seed.wallpaperId,
                    title: seed.title,
                    platform: seed.platform,
                    artworkId: seed.artworkId,
                    authorName: seed.authorName,
                    authorId: seed.authorId,
                    primaryHex: seed.primaryHex,
                    styleCategory: seed.styleCategory,
                    weight: seed.weight * banditTrust,
                    isFavorite: seed.isFavorite
                )
            }
            .sorted { a, b in
                let trustA = feedback.seedBanditStats[a.id]?.trustMultiplier(at: now) ?? 1.0
                let trustB = feedback.seedBanditStats[b.id]?.trustMultiplier(at: now) ?? 1.0
                // 若某收藏种子的推荐结果已被明显排斥 (trust < 0.72)，不再享受收藏硬置顶特权，立即向健康种子让位
                let effectiveFavA = a.isFavorite && trustA >= 0.72
                let effectiveFavB = b.isFavorite && trustB >= 0.72
                if effectiveFavA != effectiveFavB { return effectiveFavA && !effectiveFavB }
                return a.weight > b.weight
            }
            .filter { seed in
                seenSeedKeys.insert(seed.id).inserted
            }
            .prefix(18)
            .map { $0 }

        return UserTasteProfile(
            builtAt: now,
            totalLibraryCount: validItems.count,
            favoriteCount: favoriteCount,
            isColdStart: false,
            styleShares: styleShares,
            topArtists: topArtists,
            topCharactersAndIPs: topCharactersAndIPs,
            topAestheticTags: topAestheticTags,
            preferredColors: preferredColors.isEmpty ? [.blue, .cyan] : preferredColors,
            preferredBrightness: preferredBrightness,
            clusters: clusters,
            seedAnchors: deduplicatedSeeds,
            targetAspectCategories: targetAspects,
            maxScreenWidth: maxW,
            maxScreenHeight: maxH,
            prefersAnimeFocus: prefersAnimeFocus,
            tagPositiveEvidence: tagPositiveEvidence,
            artistPositiveEvidence: artistPositiveEvidence,
            blockedPriorConceptWeights: blockedPriorConceptWeights
        )
    }

    // MARK: - 种子锚点提取与冷启动画像构造

    /// 从本地壁纸提取可用于同画风裂变的 Pixiv / Wallhaven 作品种子（自动穿透 Booru URL 或本地文件名）
    public static func extractSeedAnchor(from item: WallpaperItem, weight: Double) -> SeedArtworkAnchor? {
        if item.sourcePlatform == .pixiv,
           let artId = item.artworkId?.trimmingCharacters(in: .whitespacesAndNewlines),
           artId.allSatisfy(\.isNumber), !artId.isEmpty {
            return SeedArtworkAnchor(
                wallpaperId: item.id,
                title: item.displayTitle,
                platform: .pixiv,
                artworkId: artId,
                authorName: item.authorName,
                authorId: item.authorId,
                primaryHex: item.primaryHex,
                styleCategory: item.styleCategory,
                weight: weight,
                isFavorite: item.isFavorite
            )
        }

        if let pageUrl = item.sourcePageUrl,
           let pxId = PlatformMetadataFetcher.extractPixivIdFromSourceURL(pageUrl) {
            return SeedArtworkAnchor(
                wallpaperId: item.id,
                title: item.displayTitle,
                platform: .pixiv,
                artworkId: pxId,
                authorName: item.authorName,
                authorId: item.authorId,
                primaryHex: item.primaryHex,
                styleCategory: item.styleCategory,
                weight: weight,
                isFavorite: item.isFavorite
            )
        }

        if let inferredPx = StorageService.inferPixivMetadataFromFilename(item.localFileName) {
            return SeedArtworkAnchor(
                wallpaperId: item.id,
                title: item.displayTitle,
                platform: .pixiv,
                artworkId: inferredPx.artworkId,
                authorName: item.authorName,
                authorId: item.authorId,
                primaryHex: item.primaryHex,
                styleCategory: item.styleCategory,
                weight: weight,
                isFavorite: item.isFavorite
            )
        }

        if item.sourcePlatform == .wallhaven,
           let whId = item.artworkId?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !whId.isEmpty {
            return SeedArtworkAnchor(
                wallpaperId: item.id,
                title: item.displayTitle,
                platform: .wallhaven,
                artworkId: whId,
                authorName: item.authorName,
                authorId: item.authorId,
                primaryHex: item.primaryHex,
                styleCategory: item.styleCategory,
                weight: weight,
                isFavorite: item.isFavorite
            )
        }

        return nil
    }

    private static func buildColdStartProfile(
        validItems: [WallpaperItem],
        favoriteCount: Int,
        environment: EnvironmentSnapshot,
        feedback: RecommendationFeedbackStore,
        targetAspects: Set<AspectCategory>,
        maxW: Int,
        maxH: Int,
        now: Date
    ) -> UserTasteProfile {
        let chosenStyles: [WallpaperStyleCategory]
        if !feedback.coldStartPreferredStyles.isEmpty {
            chosenStyles = WallpaperStyleCategory.allCases.filter { feedback.coldStartPreferredStyles.contains($0) }
        } else {
            chosenStyles = [.anime, .nightSky, .nature]
        }

        let shareEach = 1.0 / Double(max(1, chosenStyles.count))
        let styleShares = chosenStyles.map {
            StyleShareEntry(style: $0, share: shareEach, count: 0)
        }

        var defaultClusters: [TasteInterestCluster] = []
        for style in chosenStyles {
            let defaultTags: [TagAffinity] = {
                switch style {
                case .anime:
                    return [
                        TagAffinity(displayName: "璀璨星空", booruQueryTag: "starry_sky", wallhavenQueryTerm: "anime scenery", pixivQueryTag: "星空", dominantSource: .vision, weight: 5.0, wallpaperCount: 0),
                        TagAffinity(displayName: "樱花烂漫", booruQueryTag: "cherry_blossoms", wallhavenQueryTerm: "cherry blossoms", pixivQueryTag: "桜", dominantSource: .vision, weight: 4.7, wallpaperCount: 0),
                        TagAffinity(displayName: "奇幻冒险", booruQueryTag: "fantasy", wallhavenQueryTerm: "fantasy", pixivQueryTag: "ファンタジー", dominantSource: .vision, weight: 4.4, wallpaperCount: 0),
                        TagAffinity(displayName: "日落晚霞", booruQueryTag: "sunset", wallhavenQueryTerm: "sunset", pixivQueryTag: "夕焼け", dominantSource: .vision, weight: 4.2, wallpaperCount: 0)
                    ]
                case .nightSky:
                    return [
                        TagAffinity(displayName: "银河星云", booruQueryTag: "milky_way", wallhavenQueryTerm: "milky way", pixivQueryTag: "天の川", dominantSource: .vision, weight: 4.6, wallpaperCount: 0),
                        TagAffinity(displayName: "极光夜空", booruQueryTag: "aurora", wallhavenQueryTerm: "aurora", pixivQueryTag: "オーロラ", dominantSource: .vision, weight: 4.4, wallpaperCount: 0),
                        TagAffinity(displayName: "流星夜空", booruQueryTag: "shooting_star", wallhavenQueryTerm: "shooting star", pixivQueryTag: "流れ星", dominantSource: .vision, weight: 4.1, wallpaperCount: 0)
                    ]
                case .sciFi:
                    return [
                        TagAffinity(displayName: "赛博朋克", booruQueryTag: "cyberpunk", wallhavenQueryTerm: "cyberpunk", pixivQueryTag: "サイバーパンク", dominantSource: .vision, weight: 4.6, wallpaperCount: 0),
                        TagAffinity(displayName: "星际飞船", booruQueryTag: "spacecraft", wallhavenQueryTerm: "spacecraft", pixivQueryTag: "SF", dominantSource: .vision, weight: 4.3, wallpaperCount: 0),
                        TagAffinity(displayName: "重装机甲", booruQueryTag: "mecha", wallhavenQueryTerm: "mecha", pixivQueryTag: "メカ", dominantSource: .vision, weight: 4.0, wallpaperCount: 0)
                    ]
                case .nature:
                    return [
                        TagAffinity(displayName: "远山天际", booruQueryTag: "mountainous_horizon", wallhavenQueryTerm: "mountain", pixivQueryTag: "風景", dominantSource: .vision, weight: 4.5, wallpaperCount: 0),
                        TagAffinity(displayName: "皑皑雪山", booruQueryTag: "snowy_mountain", wallhavenQueryTerm: "snowy mountain", pixivQueryTag: "雪山", dominantSource: .vision, weight: 4.3, wallpaperCount: 0),
                        TagAffinity(displayName: "蔚蓝海洋", booruQueryTag: "ocean", wallhavenQueryTerm: "ocean", pixivQueryTag: "海", dominantSource: .vision, weight: 4.1, wallpaperCount: 0)
                    ]
                case .architecture:
                    return [
                        TagAffinity(displayName: "城市天际线", booruQueryTag: "cityscape", wallhavenQueryTerm: "cityscape", pixivQueryTag: "街並み", dominantSource: .vision, weight: 4.3, wallpaperCount: 0),
                        TagAffinity(displayName: "古风神社", booruQueryTag: "shrine", wallhavenQueryTerm: "shrine", pixivQueryTag: "神社", dominantSource: .vision, weight: 4.1, wallpaperCount: 0),
                        TagAffinity(displayName: "都市华灯", booruQueryTag: "city_lights", wallhavenQueryTerm: "city lights", pixivQueryTag: "夜景", dominantSource: .vision, weight: 3.9, wallpaperCount: 0)
                    ]
                case .minimalist:
                    return [
                        TagAffinity(displayName: "极简主义", booruQueryTag: "minimalism", wallhavenQueryTerm: "minimalism", pixivQueryTag: nil, dominantSource: .vision, weight: 4.2, wallpaperCount: 0),
                        TagAffinity(displayName: "抽象艺术", booruQueryTag: "abstract", wallhavenQueryTerm: "abstract", pixivQueryTag: nil, dominantSource: .vision, weight: 3.9, wallpaperCount: 0)
                    ]
                case .floraFauna:
                    return [
                        TagAffinity(displayName: "喵星人", booruQueryTag: "cat", wallhavenQueryTerm: "cat", pixivQueryTag: "猫", dominantSource: .vision, weight: 4.4, wallpaperCount: 0),
                        TagAffinity(displayName: "柴犬", booruQueryTag: "shiba_inu", wallhavenQueryTerm: "shiba inu", pixivQueryTag: "柴犬", dominantSource: .vision, weight: 4.2, wallpaperCount: 0),
                        TagAffinity(displayName: "绚丽花海", booruQueryTag: "flower_field", wallhavenQueryTerm: "flower field", pixivQueryTag: "花畑", dominantSource: .vision, weight: 4.0, wallpaperCount: 0)
                    ]
                default:
                    return [
                        TagAffinity(displayName: style.rawValue, booruQueryTag: "scenery", wallhavenQueryTerm: "scenery", pixivQueryTag: "風景", dominantSource: .vision, weight: 3.5, wallpaperCount: 0)
                    ]
                }
            }()
            let leadTitle = defaultTags.first?.displayName ?? style.rawValue
            defaultClusters.append(
                TasteInterestCluster(
                    id: "cold_\(style.rawValue)",
                    title: "\(style.rawValue) · \(leadTitle)",
                    iconName: style.iconName,
                    styleCategory: style,
                    weightShare: shareEach,
                    coreTags: defaultTags,
                    dominantColor: .blue,
                    dominantHex: "#2B3B5E"
                )
            )
        }

        let brightness = feedback.coldStartBrightness ?? (environment.appearance == .dark ? .dark : .neutral)
        return UserTasteProfile(
            builtAt: now,
            totalLibraryCount: validItems.count,
            favoriteCount: favoriteCount,
            isColdStart: feedback.coldStartPreferredStyles.isEmpty && validItems.isEmpty,
            styleShares: styleShares,
            topArtists: [],
            topCharactersAndIPs: [],
            topAestheticTags: defaultClusters.flatMap(\.coreTags),
            preferredColors: [.blue, .cyan, .purple],
            preferredBrightness: brightness,
            clusters: defaultClusters,
            seedAnchors: [],
            targetAspectCategories: targetAspects,
            maxScreenWidth: maxW,
            maxScreenHeight: maxH,
            prefersAnimeFocus: chosenStyles.contains(.anime)
        )
    }
}
