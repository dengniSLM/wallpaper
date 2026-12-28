import Foundation
import AppKit
import Vision

// MARK: - 本地图库已拥有壁纸 O(1) 去重指纹快照

public struct LocalLibraryOwnershipIndex: Sendable {
    public let ownedPlatformArtworkKeys: Set<String>
    public let ownedPixivIds: Set<String>
    public let ownedWallhavenIds: Set<String>
    public let ownedOriginalURLs: Set<String>
    public let ownedMD5Set: Set<String>
    public let ownedCanonicalSources: Set<String>
    public let localFileRefsForVisualCheck: [(fileURL: URL, fileHash: String, aspectRatio: Double)]

    public init(wallpapers: [WallpaperItem]) {
        var platformKeys = Set<String>()
        var pixivIds = Set<String>()
        var wallhavenIds = Set<String>()
        var urls = Set<String>()
        var md5s = Set<String>()
        var canonicalSources = Set<String>()
        var visualRefs: [(fileURL: URL, fileHash: String, aspectRatio: Double)] = []
        visualRefs.reserveCapacity(wallpapers.count)

        func registerPlatformId(platform: WallpaperSourcePlatform, rawId: String, hintURL: String? = nil) {
            let cleanId = rawId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !cleanId.isEmpty else { return }
            if cleanId.hasPrefix("md5:"), cleanId.count == 36 {
                md5s.insert(String(cleanId.dropFirst(4)))
                return
            }
            platformKeys.insert("\(platform.rawValue):\(cleanId)")
            let lowerHint = (hintURL ?? "").lowercased()
            if platform == .pixiv || lowerHint.contains("pixiv.net") || lowerHint.contains("pximg.net") {
                pixivIds.insert(cleanId)
                platformKeys.insert("pixiv:\(cleanId)")
                canonicalSources.insert("pixiv:\(cleanId)")
            }
            if platform == .wallhaven || lowerHint.contains("wallhaven.cc") {
                wallhavenIds.insert(cleanId)
                platformKeys.insert("wallhaven:\(cleanId)")
            }
            if platform == .konachan || lowerHint.contains("konachan.") {
                platformKeys.insert("konachan:\(cleanId)")
            }
            if lowerHint.contains("donmai.us") || (platform == .web && cleanId.allSatisfy(\.isNumber)) {
                platformKeys.insert("danbooru:\(cleanId)")
                platformKeys.insert("web:\(cleanId)")
            }
        }

        for wp in wallpapers {
            visualRefs.append((wp.fileURL, wp.fileHash, wp.aspectRatioValue))

            if let artId = wp.artworkId {
                registerPlatformId(platform: wp.sourcePlatform, rawId: artId, hintURL: wp.sourcePageUrl ?? wp.originalImageUrl)
            }

            // 从本地原始文件名与标题中纯内存全平台推断（覆盖未同步过元数据的本地 Pixiv / Konachan / Wallhaven / Danbooru 图片）
            let stem = wp.fileURL.deletingPathExtension().lastPathComponent
            for nameCandidate in [stem, wp.title] {
                if let inferred = StorageService.inferPlatformMetadataFromFilename(nameCandidate) {
                    registerPlatformId(platform: inferred.platform, rawId: inferred.artworkId, hintURL: inferred.pageUrl)
                }
                if let fileMD5 = RecommendationService.extract32HexMD5(from: nameCandidate) {
                    md5s.insert(fileMD5)
                }
            }

            for urlText in [wp.sourcePageUrl, wp.originalImageUrl].compactMap({ $0 }) {
                let lowerURL = urlText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                guard !lowerURL.isEmpty else { continue }
                urls.insert(lowerURL)
                if let pxId = PlatformMetadataFetcher.extractPixivIdFromSourceURL(urlText) {
                    registerPlatformId(platform: .pixiv, rawId: pxId, hintURL: urlText)
                }
                if let urlObj = URL(string: urlText),
                   let byURL = StorageService.inferPlatformMetadata(fromURL: urlObj) {
                    registerPlatformId(platform: byURL.platform, rawId: byURL.artworkId, hintURL: byURL.pageUrl)
                }
                if let urlMD5 = RecommendationService.extract32HexMD5(from: urlText) {
                    md5s.insert(urlMD5)
                }
                if let srcKey = RecommendationService.normalizeCanonicalSourceKey(urlText) {
                    canonicalSources.insert(srcKey)
                }
            }
        }

        self.ownedPlatformArtworkKeys = platformKeys
        self.ownedPixivIds = pixivIds
        self.ownedWallhavenIds = wallhavenIds
        self.ownedOriginalURLs = urls
        self.ownedMD5Set = md5s
        self.ownedCanonicalSources = canonicalSources
        self.localFileRefsForVisualCheck = visualRefs
    }

    public func alreadyOwns(_ candidate: RecommendationCandidate) -> Bool {
        let lowerKey = candidate.uniqueKey.lowercased()
        if ownedPlatformArtworkKeys.contains(lowerKey) {
            return true
        }
        let cleanArt = candidate.artworkId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if candidate.platform == .pixiv && ownedPixivIds.contains(cleanArt) {
            return true
        }
        if candidate.platform == .wallhaven && ownedWallhavenIds.contains(cleanArt) {
            return true
        }
        if let upPx = candidate.upstreamPixivId?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !upPx.isEmpty,
           ownedPixivIds.contains(upPx) {
            return true
        }
        if let md5 = candidate.remoteMD5?.lowercased(), !md5.isEmpty, ownedMD5Set.contains(md5) {
            return true
        }
        if let src = candidate.canonicalSourceKey?.lowercased(), !src.isEmpty, ownedCanonicalSources.contains(src) {
            return true
        }
        let origLower = candidate.originalImageUrl.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !origLower.isEmpty && ownedOriginalURLs.contains(origLower) {
            return true
        }
        return false
    }

    /// 构建本地可用图库的跨平台同源指纹 -> `WallpaperItem.id` O(1) 反向查找字典（支持重启后持久识别推荐卡片「已入库」状态）
    public static func buildOwnedWallpaperIdLookup(wallpapers: [WallpaperItem]) -> [String: UUID] {
        var lookup: [String: UUID] = [:]
        lookup.reserveCapacity(wallpapers.count * 4)

        func insertIfAbsent(_ key: String, id: UUID) {
            if lookup[key] == nil {
                lookup[key] = id
            }
        }

        func registerPlatformId(platform: WallpaperSourcePlatform, rawId: String, hintURL: String? = nil, wallpaperId: UUID) {
            let cleanId = rawId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !cleanId.isEmpty else { return }
            if cleanId.hasPrefix("md5:"), cleanId.count == 36 {
                insertIfAbsent("md5:\(cleanId.dropFirst(4))", id: wallpaperId)
                return
            }
            insertIfAbsent("\(platform.rawValue):\(cleanId)", id: wallpaperId)
            let lowerHint = (hintURL ?? "").lowercased()
            if platform == .pixiv || lowerHint.contains("pixiv.net") || lowerHint.contains("pximg.net") {
                insertIfAbsent("pixiv:\(cleanId)", id: wallpaperId)
                insertIfAbsent("src:pixiv:\(cleanId)", id: wallpaperId)
            }
            if platform == .wallhaven || lowerHint.contains("wallhaven.cc") {
                insertIfAbsent("wallhaven:\(cleanId)", id: wallpaperId)
            }
            if platform == .konachan || lowerHint.contains("konachan.") {
                insertIfAbsent("konachan:\(cleanId)", id: wallpaperId)
            }
            if lowerHint.contains("donmai.us") || (platform == .web && cleanId.allSatisfy(\.isNumber)) {
                insertIfAbsent("danbooru:\(cleanId)", id: wallpaperId)
                insertIfAbsent("web:\(cleanId)", id: wallpaperId)
            }
        }

        for wp in wallpapers where !wp.isGlobalBlocked {
            let wpId = wp.id
            if let artId = wp.artworkId {
                registerPlatformId(
                    platform: wp.sourcePlatform,
                    rawId: artId,
                    hintURL: wp.sourcePageUrl ?? wp.originalImageUrl,
                    wallpaperId: wpId
                )
            }

            let stem = wp.fileURL.deletingPathExtension().lastPathComponent
            for nameCandidate in [stem, wp.title] {
                if let inferred = StorageService.inferPlatformMetadataFromFilename(nameCandidate) {
                    registerPlatformId(
                        platform: inferred.platform,
                        rawId: inferred.artworkId,
                        hintURL: inferred.pageUrl,
                        wallpaperId: wpId
                    )
                }
                if let fileMD5 = RecommendationService.extract32HexMD5(from: nameCandidate) {
                    insertIfAbsent("md5:\(fileMD5)", id: wpId)
                }
            }

            for urlText in [wp.sourcePageUrl, wp.originalImageUrl].compactMap({ $0 }) {
                let lowerURL = urlText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                guard !lowerURL.isEmpty else { continue }
                insertIfAbsent("url:\(lowerURL)", id: wpId)
                if let pxId = PlatformMetadataFetcher.extractPixivIdFromSourceURL(urlText) {
                    registerPlatformId(platform: .pixiv, rawId: pxId, hintURL: urlText, wallpaperId: wpId)
                }
                if let urlObj = URL(string: urlText),
                   let byURL = StorageService.inferPlatformMetadata(fromURL: urlObj) {
                    registerPlatformId(
                        platform: byURL.platform,
                        rawId: byURL.artworkId,
                        hintURL: byURL.pageUrl,
                        wallpaperId: wpId
                    )
                }
                if let urlMD5 = RecommendationService.extract32HexMD5(from: urlText) {
                    insertIfAbsent("md5:\(urlMD5)", id: wpId)
                }
                if let srcKey = RecommendationService.normalizeCanonicalSourceKey(urlText) {
                    insertIfAbsent("src:\(srcKey.lowercased())", id: wpId)
                }
            }
        }

        return lookup
    }

    /// 在反向查找字典中 O(1) 匹配推荐候选对应的本地已入库 `WallpaperItem.id`
    public static func matchExistingWallpaperId(
        for candidate: RecommendationCandidate,
        in lookup: [String: UUID]
    ) -> UUID? {
        if lookup.isEmpty { return nil }

        let lowerKey = candidate.uniqueKey.lowercased()
        if let hit = lookup[lowerKey] {
            return hit
        }

        let cleanArt = candidate.artworkId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !cleanArt.isEmpty {
            if let hit = lookup["\(candidate.platform.rawValue):\(cleanArt)"] {
                return hit
            }
            if candidate.siteBadge.lowercased() == "danbooru",
               let hit = lookup["danbooru:\(cleanArt)"] ?? lookup["web:\(cleanArt)"] {
                return hit
            }
        }

        if let upPx = candidate.upstreamPixivId?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !upPx.isEmpty,
           let hit = lookup["pixiv:\(upPx)"] {
            return hit
        }

        if let md5 = candidate.remoteMD5?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !md5.isEmpty,
           let hit = lookup["md5:\(md5)"] {
            return hit
        }

        if let src = candidate.canonicalSourceKey?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !src.isEmpty {
            if let hit = lookup["src:\(src)"] ?? lookup[src] {
                return hit
            }
        }

        let origLower = candidate.originalImageUrl.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !origLower.isEmpty, let hit = lookup["url:\(origLower)"] {
            return hit
        }

        let pageLower = candidate.sourcePageUrl.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !pageLower.isEmpty, let hit = lookup["url:\(pageLower)"] {
            return hit
        }

        return nil
    }
}

// MARK: - 单张本地种子壁纸快照（跨 Actor 安全传递）

public struct SeedWallpaperDescriptor: Sendable, Equatable, Identifiable {
    public let id: UUID
    public let title: String
    public let platform: WallpaperSourcePlatform
    public let artworkId: String?
    public let resolvedPixivId: String?
    public let authorName: String?
    public let authorId: String?
    public let styleCategory: WallpaperStyleCategory
    public let standardColor: StandardColorCategory
    public let primaryHex: String
    public let tags: [WallpaperTagEntry]

    public init(from item: WallpaperItem) {
        self.id = item.id
        self.title = item.displayTitle
        self.platform = item.sourcePlatform
        self.artworkId = item.artworkId
        if item.sourcePlatform == .pixiv, let aid = item.artworkId, aid.allSatisfy(\.isNumber), !aid.isEmpty {
            self.resolvedPixivId = aid
        } else if let page = item.sourcePageUrl, let px = PlatformMetadataFetcher.extractPixivIdFromSourceURL(page) {
            self.resolvedPixivId = px
        } else if let inferred = StorageService.inferPixivMetadataFromFilename(item.localFileName) {
            self.resolvedPixivId = inferred.artworkId
        } else {
            self.resolvedPixivId = nil
        }
        self.authorName = item.authorName
        self.authorId = item.authorId
        self.styleCategory = item.styleCategory
        self.standardColor = item.standardColor
        self.primaryHex = item.primaryHex
        self.tags = item.tags
    }
}

// MARK: - 多源同画风联邦召回、端侧去重与 MMR 多样性重排核心服务

public actor RecommendationService {
    public static let shared = RecommendationService()

    /// 单站点最小礼貌请求间隔（400ms，严防触发 429 Too Many Requests）
    private let minDomainIntervalNanoseconds: UInt64 = 400_000_000
    private var lastRequestTimeByDomain: [String: UInt64] = [:]

    /// 长尾角色/作品 Danbooru Wiki `other_names` -> Pixiv 官方日文标签动态桥接持久缓存
    private var dynamicPixivTagBridgeCache: [String: String] = [:]
    private var hasLoadedPixivTagBridgeCache: Bool = false

    private init() {}

    private var pixivTagBridgeCacheFileURL: URL {
        StorageService.shared.recommendationsDirectory.appendingPathComponent("pixiv_tag_bridge_cache.json")
    }

    private func ensurePixivTagBridgeCacheLoaded() {
        guard !hasLoadedPixivTagBridgeCache else { return }
        hasLoadedPixivTagBridgeCache = true
        if let data = try? Data(contentsOf: pixivTagBridgeCacheFileURL),
           let decoded = try? JSONDecoder().decode([String: String].self, from: data) {
            dynamicPixivTagBridgeCache = decoded
        }
    }

    private func persistPixivTagBridgeCache() {
        guard let data = try? JSONEncoder().encode(dynamicPixivTagBridgeCache) else { return }
        try? data.write(to: pixivTagBridgeCacheFileURL, options: .atomic)
    }

    /// 从 Danbooru Wiki `other_names` 多语种别名列表中智能遴选最适合 Pixiv 搜索的纯净日文主标签（纯函数，可供单测检验）
    public static func selectBestPixivJapaneseTag(fromOtherNames otherNames: [String]) -> String? {
        let noisySubstrings = [
            "60分一本勝負", "イラコン", "誕生祭", "生誕祭", "周年記念",
            "フリー立ち絵", "MMD", "うごイラ", "4コマ", "漫画", "ヤンデレ", "夢女", "腐"
        ]

        func containsHangulOrExoticScript(_ text: String) -> Bool {
            text.unicodeScalars.contains { s in
                (0xAC00...0xD7A3).contains(s.value) ||
                (0x3130...0x318F).contains(s.value) ||
                (0x1100...0x11FF).contains(s.value) ||
                (0x0E00...0x0EFF).contains(s.value)
            }
        }

        func containsCJKIdeograph(_ text: String) -> Bool {
            text.unicodeScalars.contains { s in
                (0x4E00...0x9FFF).contains(s.value)
            }
        }

        var kanaCandidates: [String] = []
        var kanjiCandidates: [String] = []

        for raw in otherNames {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.count >= 2, trimmed.count <= 24 else { continue }
            guard !trimmed.contains(" "), !trimmed.contains("\t") else { continue }
            guard !containsHangulOrExoticScript(trimmed) else { continue }
            if noisySubstrings.contains(where: { trimmed.contains($0) }) { continue }
            if trimmed.uppercased().hasSuffix("FA") && trimmed.count > 3 { continue }

            if AnimeTagKnowledgeBase.containsJapaneseKana(trimmed) {
                kanaCandidates.append(trimmed)
            } else if containsCJKIdeograph(trimmed) {
                kanjiCandidates.append(trimmed)
            }
        }

        // 优先选择不含「イラスト」泛后缀的日文假名官方原名；若同时存在超短缩略词与完整正式名（如 ブルアカ vs ブルーアーカイブ），优选完整主标签
        let cleanKana = kanaCandidates.filter { !$0.contains("イラスト") }
        if !cleanKana.isEmpty {
            if cleanKana.count >= 2,
               cleanKana[0].count <= 4,
               cleanKana[1].count >= 5,
               cleanKana[1].count <= 14,
               !cleanKana[1].contains("(") {
                return cleanKana[1]
            }
            return cleanKana[0]
        }
        if let firstKana = kanaCandidates.first {
            return firstKana
        }
        if let firstKanji = kanjiCandidates.first {
            return firstKanji
        }
        return nil
    }

    /// 双层解析最佳 Pixiv 检索标签：第 1 层 0ms 内置高频词表 -> 第 2 层 Danbooru Wiki `other_names` 动态反查并持久缓存 -> 第 3 层中文汉字词直通
    private func resolveBestPixivSearchTag(
        displayName: String,
        booruTag: String?,
        staticPixivTag: String?,
        auth: SiteAuthBundle
    ) async -> String? {
        if let staticTag = staticPixivTag?.trimmingCharacters(in: .whitespacesAndNewlines), !staticTag.isEmpty {
            return staticTag
        }
        if let directHit = AnimeTagKnowledgeBase.reversePixivQueryTag(for: displayName, booruTag: booruTag) {
            return directHit
        }

        ensurePixivTagBridgeCacheLoaded()
        if let bt = booruTag?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !bt.isEmpty {
            if let cached = dynamicPixivTagBridgeCache[bt] {
                return cached.isEmpty ? nil : cached
            }

            // 向 Danbooru Wiki 查询一次该长尾角色/作品的官方日文原名并永久缓存
            var comps = URLComponents(string: "https://danbooru.donmai.us/wiki_pages.json")
            comps?.queryItems = [
                URLQueryItem(name: "search[title]", value: bt),
                URLQueryItem(name: "only", value: "title,other_names")
            ]
            if let wikiURL = comps?.url {
                await waitPoliteSlot(forDomain: "donmai.us")
                var req = URLRequest(url: wikiURL)
                req.timeoutInterval = 6.0
                auth.applyDanbooruHeaders(to: &req)

                struct WikiEntry: Decodable {
                    let title: String?
                    let other_names: [String]?
                }

                if let (data, resp) = try? await URLSession.shared.data(for: req),
                   let http = resp as? HTTPURLResponse,
                   (200...299).contains(http.statusCode),
                   let entries = try? JSONDecoder().decode([WikiEntry].self, from: data),
                   let otherNames = entries.first?.other_names,
                   let selectedJP = Self.selectBestPixivJapaneseTag(fromOtherNames: otherNames) {
                    dynamicPixivTagBridgeCache[bt] = selectedJP
                    persistPixivTagBridgeCache()
                    return selectedJP
                }
            }
        }

        // 兜底：若显示名本身是简练的中文/日文汉字名称（非泛化大类词），可直接在 Pixiv 检索
        let cleanDisplay = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let genericCategoryNames = Set(WallpaperStyleCategory.allCases.map(\.rawValue))
        if cleanDisplay.count >= 2, cleanDisplay.count <= 16,
           !genericCategoryNames.contains(cleanDisplay),
           cleanDisplay.unicodeScalars.contains(where: { (0x4E00...0x9FFF).contains($0.value) }) {
            return cleanDisplay
        }
        return nil
    }

    // MARK: - 礼貌限流门控

    private func waitPoliteSlot(forDomain domain: String) async {
        let now = DispatchTime.now().uptimeNanoseconds
        if let last = lastRequestTimeByDomain[domain] {
            let elapsed = now >= last ? (now - last) : minDomainIntervalNanoseconds
            if elapsed < minDomainIntervalNanoseconds {
                let waitNs = minDomainIntervalNanoseconds - elapsed
                lastRequestTimeByDomain[domain] = now + waitNs
                try? await Task.sleep(nanoseconds: waitNs)
                return
            }
        }
        lastRequestTimeByDomain[domain] = DispatchTime.now().uptimeNanoseconds
    }

    // MARK: - 1. 生成「每日灵感特辑」（60% 核心审美 + 25% 同画风/喜爱画师 + 15% 破茧奇遇）

    public struct FinalizedRecommendationBatch: Sendable {
        public let candidates: [RecommendationCandidate]
        public let visualAnchorsByKey: [String: DuplicateDetectionService.VisualDedupAnchor]
    }

    public func generateDailyDigest(
        profile: UserTasteProfile,
        ownership: LocalLibraryOwnershipIndex,
        feedback: RecommendationFeedbackStore,
        auth: SiteAuthBundle,
        filterAI: Bool,
        strictScreenAspect: Bool,
        popularityStrategy: DiscoverPopularityStrategy = .hallOfFame,
        prewarmThumbnails: Bool = true,
        targetCount: Int = 18,
        pageOffset: Int = 0
    ) async -> FinalizedRecommendationBatch {
        let rawPool = await recallMultiChannelCandidates(
            profile: profile,
            ownership: ownership,
            feedback: feedback,
            auth: auth,
            filterAI: filterAI,
            strictScreenAspect: strictScreenAspect,
            popularityStrategy: popularityStrategy,
            pageOffset: pageOffset,
            includeSerendipity: true
        )

        // 先保留约 2.2 倍高分打散余量，再执行 128-bit 视觉感知哈希跨帖去重（同图择优留高分辨率版）并递补填满 targetCount
        let overfetched = Self.filterScoreAndDiversify(
            candidates: rawPool,
            profile: profile,
            ownership: ownership,
            feedback: feedback,
            filterAI: filterAI,
            strictScreenAspect: strictScreenAspect,
            popularityStrategy: popularityStrategy,
            excludeRecentDailyExposures: true,
            maxPerArtist: 2,
            maxPerTag: 2,
            maxResults: max(targetCount * 2 + 4, 36)
        )

        return await finalizeWithVisualDedupAndPrewarm(
            rankedCandidates: overfetched,
            ownership: ownership,
            feedback: feedback,
            prewarmThumbnails: prewarmThumbnails,
            maxPerTag: 2,
            targetCount: targetCount
        )
    }

    // MARK: - 2. 生成「猜你喜欢」分簇探索流

    public func fetchForYouRecommendations(
        profile: UserTasteProfile,
        ownership: LocalLibraryOwnershipIndex,
        feedback: RecommendationFeedbackStore,
        auth: SiteAuthBundle,
        focusedClusterId: String? = nil,
        filterAI: Bool,
        strictScreenAspect: Bool,
        popularityStrategy: DiscoverPopularityStrategy = .hallOfFame,
        prewarmThumbnails: Bool = true,
        page: Int = 1,
        targetCount: Int = 24
    ) async -> FinalizedRecommendationBatch {
        let rawPool = await recallMultiChannelCandidates(
            profile: profile,
            ownership: ownership,
            feedback: feedback,
            auth: auth,
            focusedClusterId: focusedClusterId,
            filterAI: filterAI,
            strictScreenAspect: strictScreenAspect,
            popularityStrategy: popularityStrategy,
            pageOffset: max(0, page - 1),
            includeSerendipity: focusedClusterId == nil
        )

        let overfetched = Self.filterScoreAndDiversify(
            candidates: rawPool,
            profile: profile,
            ownership: ownership,
            feedback: feedback,
            filterAI: filterAI,
            strictScreenAspect: strictScreenAspect,
            popularityStrategy: popularityStrategy,
            excludeRecentDailyExposures: page > 1,
            maxPerArtist: 3,
            maxPerTag: 2,
            maxResults: max(targetCount * 2, 42)
        )

        return await finalizeWithVisualDedupAndPrewarm(
            rankedCandidates: overfetched,
            ownership: ownership,
            feedback: feedback,
            prewarmThumbnails: prewarmThumbnails,
            maxPerTag: 2,
            targetCount: targetCount
        )
    }

    // MARK: - 3. 单图种子「找相似画风」裂变召回

    public func fetchSimilarStyleRecommendations(
        for seed: SeedWallpaperDescriptor,
        profile: UserTasteProfile,
        ownership: LocalLibraryOwnershipIndex,
        feedback: RecommendationFeedbackStore,
        auth: SiteAuthBundle,
        filterAI: Bool,
        strictScreenAspect: Bool,
        popularityStrategy: DiscoverPopularityStrategy = .hallOfFame,
        pageOffset: Int = 0,
        prewarmThumbnails: Bool = true,
        targetCount: Int = 24
    ) async -> FinalizedRecommendationBatch {
        var gathered: [RecommendationCandidate] = []
        let page = pageOffset + 1

        // 1. 若有 Pixiv 作品 ID 且已配置 Pixiv Cookie -> 优先调用官方协同相似推荐 + 同画师其他佳作
        if let pxId = seed.resolvedPixivId, auth.pixivCookieHeader != nil {
            let pxCollab = await fetchPixivCollaborativeSimilar(
                seedIllustId: pxId,
                seedTitle: seed.title,
                seedHex: seed.primaryHex,
                auth: auth,
                limit: 20,
                pageOffset: pageOffset,
                isDirectSeedMode: true
            )
            gathered.append(contentsOf: pxCollab)

            if let uid = seed.authorId, uid.allSatisfy(\.isNumber), !uid.isEmpty {
                let artistWorks = await fetchPixivArtistWorks(
                    authorId: uid,
                    authorName: seed.authorName ?? "同画师",
                    ownership: ownership,
                    feedback: feedback,
                    pageOffset: pageOffset,
                    auth: auth,
                    limit: 8
                )
                gathered.append(contentsOf: artistWorks)
            }
        }

        // 2. 若是 Wallhaven 作品 -> 调用官方 like:<id> 视觉风格相似搜索（支持翻页）
        if seed.platform == .wallhaven,
           let whId = seed.artworkId?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !whId.isEmpty {
            let whSimilar = await fetchWallhavenSimilar(
                wallhavenId: whId,
                seedTitle: seed.title,
                styleHint: seed.styleCategory,
                page: page,
                auth: auth
            )
            gathered.append(contentsOf: whSimilar)
        }

        // 3. 提取种子图的核心角色/IP/画风标签，跨源向 Pixiv 高收藏 + Safebooru/Danbooru + Konachan 补充同风格作品
        let sortedSeedTags = seed.tags
            .filter { AnimeTagKnowledgeBase.structuralGenericPenaltyFactor(for: $0.name) > 0.3 }
            .sorted {
                UserTasteProfileBuilder.sourceConfidenceWeight(for: $0.source) >
                UserTasteProfileBuilder.sourceConfidenceWeight(for: $1.source)
            }

        var seenSeedQuotaKeys = Set<String>()
        var topSeedTagTriples: [(display: String, booru: String?, pixiv: String?)] = []
        for entry in sortedSeedTags {
            let qKey = AnimeTagKnowledgeBase.canonicalRecommendationQuotaTagKey(for: entry.name, isExplicitAnchor: true)
                ?? entry.name.lowercased()
            guard seenSeedQuotaKeys.insert(qKey).inserted else { continue }
            let b = AnimeTagKnowledgeBase.reverseCanonicalBooruTag(for: entry.name)
            let px = AnimeTagKnowledgeBase.reversePixivQueryTag(for: entry.name, booruTag: b)
            topSeedTagTriples.append((entry.name, b, px))
            if topSeedTagTriples.count >= 4 { break }
        }

        for (tagIdx, triple) in topSeedTagTriples.enumerated() {
            let isPrimarySeedTag = (tagIdx < 2)
            let reason = RecommendationReason(
                kind: .similarToSeed,
                badgeText: "相似元素 · #\(triple.display)",
                detailText: "与《\(seed.title)》共享核心特征 #\(triple.display)",
                anchorTag: triple.display
            )

            // Pixiv 高收藏标签直搜（前 2 个主力标签 + 奇数位补充标签，兼顾丰富度与礼貌限流）
            if seed.styleCategory != .minimalist && (isPrimarySeedTag || tagIdx % 2 == 0) {
                let pxByTag = await fetchPixivByTag(
                    displayName: triple.display,
                    booruTag: triple.booru,
                    staticPixivTag: triple.pixiv,
                    styleHint: seed.styleCategory,
                    profile: profile,
                    reason: reason,
                    primaryHexHint: seed.primaryHex,
                    clusterId: nil,
                    filterAI: filterAI,
                    strictScreenAspect: strictScreenAspect,
                    popularityStrategy: popularityStrategy,
                    page: page,
                    auth: auth
                )
                gathered.append(contentsOf: pxByTag)
            }

            if (seed.styleCategory == .anime || triple.booru != nil), let bt = triple.booru {
                let dan = await fetchDanbooruByTag(
                    booruTag: bt,
                    displayTag: triple.display,
                    profile: profile,
                    feedback: feedback,
                    reason: reason,
                    primaryHexHint: seed.primaryHex,
                    clusterId: nil,
                    popularityStrategy: popularityStrategy,
                    page: page,
                    auth: auth
                )
                gathered.append(contentsOf: dan)

                if isPrimarySeedTag {
                    let kona = await fetchKonachanByTag(
                        booruTag: bt,
                        displayTag: triple.display,
                        profile: profile,
                        feedback: feedback,
                        reason: reason,
                        primaryHexHint: seed.primaryHex,
                        clusterId: nil,
                        popularityStrategy: popularityStrategy,
                        page: page,
                        auth: auth
                    )
                    gathered.append(contentsOf: kona)
                }
            }
        }

        // 4. Wallhaven 同题材氛围检索保底（仅在无具体关键词时使用主色辅助，避免 colors 硬锁筛空高收藏作品）
        let whKeyword = sortedSeedTags.compactMap { AnimeTagKnowledgeBase.reverseWallhavenQueryTerm(for: $0.name) }.first
        let whColor = (whKeyword == nil && !DislikeSteeringEngine.isColorSoftPenalized(seed.standardColor, in: feedback))
            ? Self.closestWallhavenColorHex(to: seed.standardColor)
            : nil
        let whFallbackReason = RecommendationReason(
            kind: .similarToSeed,
            badgeText: "同氛围色调 · \(seed.styleCategory.rawValue)",
            detailText: "与《\(seed.title)》拥有相近的\(seed.standardColor.displayName)调与\(seed.styleCategory.rawValue)质感",
            anchorTag: whKeyword
        )
        let whMood = await fetchWallhavenByQuery(
            keyword: whKeyword,
            style: seed.styleCategory,
            colorHexParam: whColor,
            targetAspects: profile.targetAspectCategories,
            profile: profile,
            feedback: feedback,
            reason: whFallbackReason,
            clusterId: nil,
            popularityStrategy: popularityStrategy,
            page: page,
            auth: auth
        )
        gathered.append(contentsOf: whMood)

        let overfetched = Self.filterScoreAndDiversify(
            candidates: gathered,
            profile: profile,
            ownership: ownership,
            feedback: feedback,
            filterAI: filterAI,
            strictScreenAspect: strictScreenAspect,
            popularityStrategy: popularityStrategy,
            excludeRecentDailyExposures: pageOffset > 0,
            maxPerArtist: 4,
            maxPerTag: 2,
            maxResults: max(targetCount * 2, 40)
        )

        return await finalizeWithVisualDedupAndPrewarm(
            rankedCandidates: overfetched,
            ownership: ownership,
            feedback: feedback,
            prewarmThumbnails: prewarmThumbnails,
            maxPerTag: 2,
            targetCount: targetCount
        )
    }

    // MARK: - 多通道并发联邦召回调度器

    private struct TagRecallPlanSlot: Sendable {
        let tag: TagAffinity?
        let styleCategory: WallpaperStyleCategory
        let dominantColor: StandardColorCategory
        let dominantHex: String
        let clusterId: String
        let clusterTitle: String
        let tagPage: Int
        let slotIndex: Int
    }

    private func recallMultiChannelCandidates(
        profile: UserTasteProfile,
        ownership: LocalLibraryOwnershipIndex,
        feedback: RecommendationFeedbackStore,
        auth: SiteAuthBundle,
        focusedClusterId: String? = nil,
        filterAI: Bool = true,
        strictScreenAspect: Bool = true,
        popularityStrategy: DiscoverPopularityStrategy = .hallOfFame,
        pageOffset: Int = 0,
        includeSerendipity: Bool = true
    ) async -> [RecommendationCandidate] {
        let activeClusters: [TasteInterestCluster] = {
            if let focusId = focusedClusterId,
               let matched = profile.clusters.first(where: { $0.id == focusId }) {
                return [matched]
            }
            return Array(profile.clusters.prefix(5))
        }()

        // 构建去重后的多标签轮换扇出槽位（确保单标签限制最多 2 张后，单次召回拥有最多 8 个互不冲突的多元喜爱标签）
        let tagRecallSlots: [TagRecallPlanSlot] = {
            if focusedClusterId == "collab_style" || focusedClusterId == "fav_artists" {
                return []
            }
            let steeredKeys = Set(
                DislikeSteeringEngine.activeSteeredConcepts(profile: profile, feedback: feedback)
                    .map(\.entry.conceptKey)
            )
            var slots: [TagRecallPlanSlot] = []
            var usedQuotaKeys = Set<String>()

            func quotaKey(for affinity: TagAffinity) -> String {
                AnimeTagKnowledgeBase.canonicalRecommendationQuotaTagKey(
                    for: affinity.displayName,
                    isExplicitAnchor: true
                ) ?? (affinity.booruQueryTag ?? affinity.displayName).lowercased()
            }

            func isHealthy(_ affinity: TagAffinity) -> Bool {
                let ck = (affinity.booruQueryTag ?? affinity.displayName).lowercased()
                return !steeredKeys.contains(ck)
            }

            if let focusId = focusedClusterId,
               let focusCluster = activeClusters.first(where: { $0.id == focusId }) {
                // 单兴趣簇聚焦模式：优先铺开该子簇内全部健康核心标签，并补充同题材审美标签至最多 5 个不同标签槽位
                let healthyCore = focusCluster.coreTags.filter(isHealthy)
                let basePool = healthyCore.isEmpty ? focusCluster.coreTags : healthyCore
                let supplemental = (profile.topAestheticTags + profile.topCharactersAndIPs).filter(isHealthy)
                let mergedPool = basePool + supplemental

                if mergedPool.isEmpty {
                    slots.append(
                        TagRecallPlanSlot(
                            tag: nil,
                            styleCategory: focusCluster.styleCategory,
                            dominantColor: focusCluster.dominantColor,
                            dominantHex: focusCluster.dominantHex,
                            clusterId: focusCluster.id,
                            clusterTitle: focusCluster.title,
                            tagPage: pageOffset + 1,
                            slotIndex: 0
                        )
                    )
                } else {
                    let start = (pageOffset * 2) % max(1, basePool.count)
                    let rotatedBase = Array((basePool + basePool).dropFirst(start).prefix(basePool.count))
                    for candTag in (rotatedBase + supplemental) {
                        let qk = quotaKey(for: candTag)
                        guard usedQuotaKeys.insert(qk).inserted else { continue }
                        let effectivePage = (pageOffset / max(1, min(3, basePool.count))) + 1
                        slots.append(
                            TagRecallPlanSlot(
                                tag: candTag,
                                styleCategory: focusCluster.styleCategory,
                                dominantColor: focusCluster.dominantColor,
                                dominantHex: focusCluster.dominantHex,
                                clusterId: focusCluster.id,
                                clusterTitle: focusCluster.title,
                                tagPage: effectivePage,
                                slotIndex: slots.count
                            )
                        )
                        if slots.count >= 5 { break }
                    }
                }
                return slots
            }

            // 全局多元推荐模式：1) 先为每个活跃兴趣子簇选出互不重复的代表标签
            for cluster in activeClusters {
                let primaryChoice = DislikeSteeringEngine.selectSteeredPositiveTag(
                    for: cluster,
                    profile: profile,
                    feedback: feedback,
                    pageOffset: pageOffset
                )
                let candidatesInCluster: [TagAffinity] = {
                    var arr: [TagAffinity] = []
                    if let p = primaryChoice { arr.append(p) }
                    for t in cluster.coreTags where isHealthy(t) && !arr.contains(t) {
                        arr.append(t)
                    }
                    for t in cluster.coreTags where !arr.contains(t) {
                        arr.append(t)
                    }
                    return arr
                }()

                var pickedTag: TagAffinity? = nil
                for t in candidatesInCluster {
                    let qk = quotaKey(for: t)
                    if usedQuotaKeys.insert(qk).inserted {
                        pickedTag = t
                        break
                    }
                }
                if pickedTag == nil && !cluster.coreTags.isEmpty {
                    continue
                }

                let tPage = (cluster.coreTags.count > 1 && pageOffset > 0)
                    ? ((pageOffset / min(3, cluster.coreTags.count)) + 1)
                    : (pageOffset + 1)
                slots.append(
                    TagRecallPlanSlot(
                        tag: pickedTag,
                        styleCategory: cluster.styleCategory,
                        dominantColor: cluster.dominantColor,
                        dominantHex: cluster.dominantHex,
                        clusterId: cluster.id,
                        clusterTitle: cluster.title,
                        tagPage: tPage,
                        slotIndex: slots.count
                    )
                )
            }

            // 2) 再从全局喜爱角色/IP 与高分审美标签池中按翻页轮换补充其他未出场标签，凑齐最多 8 个不同标签槽位
            let fallbackColor = profile.preferredColors.first ?? .blue
            let fallbackStyle: WallpaperStyleCategory = profile.prefersAnimeFocus ? .anime : (profile.styleShares.first?.style ?? .nature)
            let extraCandidates = (profile.topCharactersAndIPs + profile.topAestheticTags + profile.clusters.flatMap(\.coreTags))
                .filter { isHealthy($0) && ($0.booruQueryTag != nil || $0.pixivQueryTag != nil || $0.wallhavenQueryTerm != nil) }

            if !extraCandidates.isEmpty && slots.count < 8 {
                let shift = (pageOffset * 3) % extraCandidates.count
                let rotatedExtras = Array((extraCandidates + extraCandidates).dropFirst(shift).prefix(extraCandidates.count))
                for extraTag in rotatedExtras {
                    let qk = quotaKey(for: extraTag)
                    guard usedQuotaKeys.insert(qk).inserted else { continue }
                    let isChar = (extraTag.dominantSource == .character || extraTag.dominantSource == .copyright)
                    let resolvedStyle: WallpaperStyleCategory = isChar ? .anime : fallbackStyle
                    let matchedCluster = profile.clusters.first(where: { $0.coreTags.contains(where: { $0.id == extraTag.id }) })
                        ?? profile.clusters.first(where: { $0.styleCategory == resolvedStyle })
                    let extraPage = (pageOffset / max(1, min(4, extraCandidates.count))) + 1
                    slots.append(
                        TagRecallPlanSlot(
                            tag: extraTag,
                            styleCategory: matchedCluster?.styleCategory ?? resolvedStyle,
                            dominantColor: matchedCluster?.dominantColor ?? fallbackColor,
                            dominantHex: matchedCluster?.dominantHex ?? "#2F3E63",
                            clusterId: matchedCluster?.id ?? "style_\(resolvedStyle.rawValue)",
                            clusterTitle: matchedCluster?.title ?? "\(resolvedStyle.rawValue) · \(extraTag.displayName)",
                            tagPage: extraPage,
                            slotIndex: slots.count
                        )
                    )
                    if slots.count >= 8 { break }
                }
            }

            return slots
        }()

        let hasPixivAuth = (auth.pixivCookieHeader != nil)
        let page = pageOffset + 1

        return await withTaskGroup(of: [RecommendationCandidate].self) { group in
            // 通道 A：单图协同过滤同画风裂变（Pixiv Recommend 支持 nextIds 深层切片 / Wallhaven like:）
            if focusedClusterId == nil || focusedClusterId == "collab_style" {
                let pixivSeeds = profile.seedAnchors.filter { $0.platform == .pixiv }
                if hasPixivAuth, !pixivSeeds.isEmpty {
                    let seedCycle = max(1, pixivSeeds.count)
                    let startIdx = (pageOffset * 2) % seedCycle
                    let deepBatchIndex = (pageOffset * 2) / seedCycle
                    let rotatedSeeds = Array((pixivSeeds + pixivSeeds).dropFirst(startIdx).prefix(2))
                    for seed in rotatedSeeds {
                        group.addTask {
                            await self.fetchPixivCollaborativeSimilar(
                                seedIllustId: seed.artworkId,
                                seedTitle: seed.title,
                                seedHex: seed.primaryHex,
                                auth: auth,
                                limit: 20,
                                pageOffset: deepBatchIndex,
                                isDirectSeedMode: false
                            )
                        }
                    }
                }

                let whSeeds = profile.seedAnchors.filter { $0.platform == .wallhaven }
                if !whSeeds.isEmpty {
                    let whIdx = pageOffset % whSeeds.count
                    let whPage = (pageOffset / whSeeds.count) + 1
                    let whSeed = whSeeds[whIdx]
                    group.addTask {
                        await self.fetchWallhavenSimilar(
                            wallhavenId: whSeed.artworkId,
                            seedTitle: whSeed.title,
                            styleHint: whSeed.styleCategory,
                            page: whPage,
                            auth: auth
                        )
                    }
                }
            }

            // 通道 B：喜爱画师未入库新作追踪（自动跳过已入库与已曝光 ID，随「换一批」向画师作品集深处轮换）
            if focusedClusterId == nil || focusedClusterId == "fav_artists" {
                let allArtists = profile.topArtists
                if !allArtists.isEmpty {
                    let artistStart = (pageOffset * 2) % allArtists.count
                    let artistDeepOffset = (pageOffset * 2) / allArtists.count
                    let rotatedArtists = Array((allArtists + allArtists).dropFirst(artistStart).prefix(min(2, allArtists.count)))
                    for artist in rotatedArtists {
                        if hasPixivAuth, artist.platform == .pixiv,
                           let uid = artist.authorId, uid.allSatisfy(\.isNumber), !uid.isEmpty {
                            group.addTask {
                                await self.fetchPixivArtistWorks(
                                    authorId: uid,
                                    authorName: artist.authorName,
                                    ownership: ownership,
                                    feedback: feedback,
                                    pageOffset: artistDeepOffset,
                                    auth: auth,
                                    limit: 10
                                )
                            }
                        } else if let booruArtist = AnimeTagKnowledgeBase.reverseCanonicalBooruTag(for: artist.authorId ?? artist.authorName) {
                            let reason = RecommendationReason(
                                kind: .favoriteArtist,
                                badgeText: "喜爱画师 · @\(artist.authorName)",
                                detailText: "你在本地图库收藏或收录了 \(artist.wallpaperCount) 张 @\(artist.authorName) 的作品",
                                anchorArtist: artist.authorName
                            )
                            group.addTask {
                                await self.fetchDanbooruByTag(
                                    booruTag: booruArtist,
                                    displayTag: artist.authorName,
                                    profile: profile,
                                    feedback: feedback,
                                    reason: reason,
                                    primaryHexHint: "#313D5A",
                                    clusterId: "fav_artists",
                                    popularityStrategy: popularityStrategy,
                                    page: artistDeepOffset + 1,
                                    auth: auth
                                )
                            }
                        }
                    }
                }
            }

            // 通道 C & D：按去重后的多元标签槽位跨站礼貌扇出（前 3 槽位走全通道，第 4~8 槽位跨图站交错分流，兼顾多样性与低延迟）
            for slot in tagRecallSlots {
                let chosenTag = slot.tag
                let tagPage = slot.tagPage
                let booruTag = chosenTag?.booruQueryTag
                let whTerm = chosenTag?.wallhavenQueryTerm
                let staticPixivTag = chosenTag?.pixivQueryTag
                let tagLabel = chosenTag?.displayName ?? slot.styleCategory.rawValue

                let isCharacterOrIP = (chosenTag?.dominantSource == .character || chosenTag?.dominantSource == .copyright)
                let aestheticBadgeTitle = chosenTag != nil
                    ? "同频审美 · #\(tagLabel)"
                    : "同频审美 · \(slot.clusterTitle)"
                let clusterReason = RecommendationReason(
                    kind: isCharacterOrIP ? .characterOrIP : .aestheticCluster,
                    badgeText: isCharacterOrIP ? "挚爱角色/IP · #\(tagLabel)" : aestheticBadgeTitle,
                    detailText: "契合你偏好的「\(slot.clusterTitle)」与\(slot.dominantColor.displayName)调特征",
                    anchorTag: chosenTag?.displayName
                )

                let isPrimarySlot = (slot.slotIndex < 3)
                let usePixivForSlot = slot.styleCategory != .minimalist && (isPrimarySlot || slot.slotIndex % 2 == 1)
                let useDanbooruForSlot = (slot.styleCategory == .anime || isCharacterOrIP) && (isPrimarySlot || slot.slotIndex % 2 == 0)
                let useKonachanForSlot = (slot.styleCategory == .anime || isCharacterOrIP) && (isPrimarySlot || slot.slotIndex == 4)
                let useWallhavenForSlot = isPrimarySlot || (!isCharacterOrIP && whTerm != nil)

                // Pixiv 高收藏 (`users入り` + `popular` 殿堂榜) 标签直搜主力通道
                if usePixivForSlot {
                    group.addTask {
                        await self.fetchPixivByTag(
                            displayName: tagLabel,
                            booruTag: booruTag,
                            staticPixivTag: staticPixivTag,
                            styleHint: slot.styleCategory,
                            profile: profile,
                            reason: clusterReason,
                            primaryHexHint: slot.dominantHex,
                            clusterId: slot.clusterId,
                            filterAI: filterAI,
                            strictScreenAspect: strictScreenAspect,
                            popularityStrategy: popularityStrategy,
                            page: tagPage,
                            auth: auth
                        )
                    }
                }

                if let bt = booruTag {
                    if useDanbooruForSlot {
                        group.addTask {
                            await self.fetchDanbooruByTag(
                                booruTag: bt,
                                displayTag: tagLabel,
                                profile: profile,
                                feedback: feedback,
                                reason: clusterReason,
                                primaryHexHint: slot.dominantHex,
                                clusterId: slot.clusterId,
                                popularityStrategy: popularityStrategy,
                                page: tagPage,
                                auth: auth
                            )
                        }
                    }
                    if useKonachanForSlot {
                        group.addTask {
                            await self.fetchKonachanByTag(
                                booruTag: bt,
                                displayTag: tagLabel,
                                profile: profile,
                                feedback: feedback,
                                reason: clusterReason,
                                primaryHexHint: slot.dominantHex,
                                clusterId: slot.clusterId,
                                popularityStrategy: popularityStrategy,
                                page: tagPage,
                                auth: auth
                            )
                        }
                    }
                }

                // Wallhaven 高清宽屏检索（仅当无具体关键词时才可选注入主色调，彻底避免 colors 硬锁筛空高收藏佳作）
                if useWallhavenForSlot {
                    let colorParam = (whTerm == nil && pageOffset % 2 == 1 && !DislikeSteeringEngine.isColorSoftPenalized(slot.dominantColor, in: feedback))
                        ? Self.closestWallhavenColorHex(to: slot.dominantColor)
                        : nil
                    group.addTask {
                        await self.fetchWallhavenByQuery(
                            keyword: whTerm,
                            style: slot.styleCategory,
                            colorHexParam: colorParam,
                            targetAspects: profile.targetAspectCategories,
                            profile: profile,
                            feedback: feedback,
                            reason: clusterReason,
                            clusterId: slot.clusterId,
                            popularityStrategy: popularityStrategy,
                            page: tagPage,
                            auth: auth
                        )
                    }
                }
            }

            // 通道 E：15% 破茧奇遇与冷启动 4K 精选（Wallhaven TopList + Bing 每日 4K UHD）
            if includeSerendipity {
                group.addTask {
                    await self.fetchSerendipityCandidates(
                        profile: profile,
                        page: page,
                        auth: auth
                    )
                }
                if page == 1 {
                    group.addTask {
                        await self.fetchBingDaily4KCandidates()
                    }
                }
            }

            var combined: [RecommendationCandidate] = []
            for await partial in group {
                combined.append(contentsOf: partial)
            }
            return combined
        }
    }

    // MARK: - 各站点具体协议实现

    /// 1A. Pixiv 官方单图协同相似推荐接口 (/ajax/illust/{id}/recommend/init + nextIds 深翻页支持)
    private func fetchPixivCollaborativeSimilar(
        seedIllustId: String,
        seedTitle: String,
        seedHex: String,
        auth: SiteAuthBundle,
        limit: Int,
        pageOffset: Int = 0,
        isDirectSeedMode: Bool
    ) async -> [RecommendationCandidate] {
        let cleanId = seedIllustId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanId.isEmpty,
              let url = URL(string: "https://www.pixiv.net/ajax/illust/\(cleanId)/recommend/init?limit=\(limit)&lang=zh") else {
            return []
        }

        await waitPoliteSlot(forDomain: "pixiv.net")

        var req = URLRequest(url: url)
        req.timeoutInterval = 12.0
        auth.applyPixivHeaders(to: &req, referer: "https://www.pixiv.net/artworks/\(cleanId)")
        req.setValue("zh-CN,zh;q=0.9,ja;q=0.8,en;q=0.7", forHTTPHeaderField: "Accept-Language")
        req.setValue("application/json", forHTTPHeaderField: "Accept")

        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse,
              (200...299).contains(http.statusCode) else {
            return []
        }

        let shortSeedTitle = seedTitle.count > 12 ? String(seedTitle.prefix(12)) + "…" : seedTitle
        let reason = RecommendationReason(
            kind: isDirectSeedMode ? .similarToSeed : .collaborativeStyle,
            badgeText: "同画风推荐 · 源自《\(shortSeedTitle)》",
            detailText: "基于你在图库中喜爱的《\(seedTitle)》经协同审美图谱发现的同画风佳作"
        )

        let seedKey = "pixiv:\(cleanId)"

        // 当处于深翻页（pageOffset > 0）时，从 nextIds 后续协同相似池中按偏移拉取全新批次
        if pageOffset > 0,
           let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let body = root["body"] as? [String: Any],
           let nextIds = (body["nextIds"] as? [Any])?.compactMap({ Self.flexibleString($0) }),
           !nextIds.isEmpty {
            let chunk = max(12, min(20, limit))
            let start = ((pageOffset - 1) * chunk) % nextIds.count
            let selectedIds = Array((nextIds + nextIds).dropFirst(start).prefix(chunk))
            var comps = URLComponents(string: "https://www.pixiv.net/ajax/illust/recommend/illusts")
            var qItems = selectedIds.map { URLQueryItem(name: "illustIds[]", value: $0) }
            qItems.append(URLQueryItem(name: "lang", value: "zh"))
            comps?.queryItems = qItems
            if let moreURL = comps?.url {
                await waitPoliteSlot(forDomain: "pixiv.net")
                var moreReq = URLRequest(url: moreURL)
                moreReq.timeoutInterval = 12.0
                auth.applyPixivHeaders(to: &moreReq, referer: "https://www.pixiv.net/artworks/\(cleanId)")
                moreReq.setValue("application/json", forHTTPHeaderField: "Accept")
                if let (moreData, moreResp) = try? await URLSession.shared.data(for: moreReq),
                   let moreHttp = moreResp as? HTTPURLResponse,
                   (200...299).contains(moreHttp.statusCode) {
                    let deepParsed = Self.parsePixivIllustSummaries(
                        fromRecommendJSON: moreData,
                        reason: reason,
                        primaryHexHint: seedHex,
                        clusterId: "collab_style",
                        sourceSeedId: seedKey
                    )
                    if !deepParsed.isEmpty {
                        return deepParsed
                    }
                }
            }
        }

        return Self.parsePixivIllustSummaries(
            fromRecommendJSON: data,
            reason: reason,
            primaryHexHint: seedHex,
            clusterId: "collab_style",
            sourceSeedId: seedKey
        )
    }

    /// 1B. Pixiv 喜爱画师未入库作品直拉（自动排除本地已拥有与近期已曝光 ID，随翻页深入挖掘画师作品集）
    private func fetchPixivArtistWorks(
        authorId: String,
        authorName: String,
        ownership: LocalLibraryOwnershipIndex,
        feedback: RecommendationFeedbackStore,
        pageOffset: Int = 0,
        auth: SiteAuthBundle,
        limit: Int
    ) async -> [RecommendationCandidate] {
        let cleanUid = authorId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleanUid.allSatisfy(\.isNumber), !cleanUid.isEmpty,
              let allURL = URL(string: "https://www.pixiv.net/ajax/user/\(cleanUid)/profile/all?lang=zh") else {
            return []
        }

        await waitPoliteSlot(forDomain: "pixiv.net")
        var allReq = URLRequest(url: allURL)
        allReq.timeoutInterval = 12.0
        auth.applyPixivHeaders(to: &allReq, referer: "https://www.pixiv.net/users/\(cleanUid)")
        allReq.setValue("application/json", forHTTPHeaderField: "Accept")

        guard let (allData, allResp) = try? await URLSession.shared.data(for: allReq),
              let http = allResp as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: allData) as? [String: Any],
              (json["error"] as? Bool) == false,
              let body = json["body"] as? [String: Any],
              let illustDict = body["illusts"] as? [String: Any] else {
            return []
        }

        // 先剔除本地已拥有及之前批次已推荐展示过的 Pixiv ID，确保每次「换一批」都拉取全新作品
        let unownedUnseenIds = illustDict.keys
            .filter { id in
                guard id.allSatisfy(\.isNumber) else { return false }
                if ownership.ownedPixivIds.contains(id) { return false }
                if feedback.recentDailyExposedAt["pixiv:\(id)"] != nil { return false }
                if feedback.dismissedCandidateKeys.contains("pixiv:\(id)") { return false }
                if feedback.softDislikedCandidateKeys.contains("pixiv:\(id)") { return false }
                return true
            }
            .sorted { (Int64($0) ?? 0) > (Int64($1) ?? 0) }

        guard !unownedUnseenIds.isEmpty else { return [] }
        let chunk = max(4, min(14, limit))
        let sliceStart = (pageOffset * chunk) % unownedUnseenIds.count
        let sortedIds = Array((unownedUnseenIds + unownedUnseenIds).dropFirst(sliceStart).prefix(min(chunk, unownedUnseenIds.count)))

        guard !sortedIds.isEmpty else { return [] }

        var comps = URLComponents(string: "https://www.pixiv.net/ajax/user/\(cleanUid)/profile/illusts")
        var queryItems = sortedIds.map { URLQueryItem(name: "ids[]", value: $0) }
        queryItems.append(URLQueryItem(name: "work_category", value: "illust"))
        queryItems.append(URLQueryItem(name: "is_first_page", value: "1"))
        queryItems.append(URLQueryItem(name: "lang", value: "zh"))
        comps?.queryItems = queryItems
        guard let worksURL = comps?.url else { return [] }

        await waitPoliteSlot(forDomain: "pixiv.net")
        var worksReq = URLRequest(url: worksURL)
        worksReq.timeoutInterval = 12.0
        auth.applyPixivHeaders(to: &worksReq, referer: "https://www.pixiv.net/users/\(cleanUid)/illustrations")
        worksReq.setValue("application/json", forHTTPHeaderField: "Accept")

        guard let (wData, wResp) = try? await URLSession.shared.data(for: worksReq),
              let wHttp = wResp as? HTTPURLResponse,
              (200...299).contains(wHttp.statusCode) else {
            return []
        }

        let reason = RecommendationReason(
            kind: .favoriteArtist,
            badgeText: "喜爱画师 · @\(authorName)",
            detailText: "来自你喜爱的 Pixiv 画师 @\(authorName) 的高分辨率插画作品",
            anchorArtist: authorName
        )

        return Self.parsePixivProfileWorks(
            fromJSON: wData,
            fallbackAuthorName: authorName,
            fallbackAuthorId: cleanUid,
            reason: reason
        )
    }

    /// 1C. Pixiv 标签高收藏直搜通道 (/ajax/search/illustrations/{word} + `users入り` 自适应阶梯 + `body.popular` 殿堂榜 + `wlt/hlt/ratio/ai_type` 原生过滤)
    private func fetchPixivByTag(
        displayName: String,
        booruTag: String?,
        staticPixivTag: String?,
        styleHint: WallpaperStyleCategory,
        profile: UserTasteProfile,
        reason: RecommendationReason,
        primaryHexHint: String,
        clusterId: String?,
        filterAI: Bool,
        strictScreenAspect: Bool,
        popularityStrategy: DiscoverPopularityStrategy,
        page: Int,
        auth: SiteAuthBundle
    ) async -> [RecommendationCandidate] {
        guard let jpTag = await resolveBestPixivSearchTag(
            displayName: displayName,
            booruTag: booruTag,
            staticPixivTag: staticPixivTag,
            auth: auth
        ) else {
            return []
        }

        // 按热度策略选择 Pixiv `users入り` 收藏里程碑阶梯（兼顾殿堂神作召回与小众角色防搜空自动降阶）
        let milestoneLadder: [Int?] = {
            switch popularityStrategy {
            case .hallOfFame:
                return [5000, 1000, 500]
            case .risingPopular:
                return [1000, 500, nil]
            case .balanced:
                return (page % 2 == 1) ? [1000, 500, nil] : [500, nil]
            }
        }()

        let prefersPortraitOnly = !profile.targetAspectCategories.isEmpty
            && profile.targetAspectCategories.isSubset(of: [.portrait])

        var accumulated: [RecommendationCandidate] = []
        var seenIds = Set<String>()

        for (stepIdx, milestone) in milestoneLadder.enumerated() {
            let queryWord: String
            if let m = milestone {
                queryWord = "\(jpTag) \(m)users入り"
            } else {
                queryWord = jpTag
            }

            let stepCandidates = await executePixivSearchQuery(
                queryWord: queryWord,
                milestoneHint: milestone,
                styleHint: styleHint,
                prefersPortraitOnly: prefersPortraitOnly,
                filterAI: filterAI,
                strictScreenAspect: strictScreenAspect,
                reason: reason,
                primaryHexHint: primaryHexHint,
                clusterId: clusterId,
                page: max(1, page),
                auth: auth
            )

            for item in stepCandidates where seenIds.insert(item.artworkId).inserted {
                accumulated.append(item)
            }

            // 首档已拿到充足高收藏高清候选（>= 6 张）或已降阶尝试 2 次时立即收手，严守礼貌请求配额
            if accumulated.count >= 6 || stepIdx >= 1 {
                break
            }
        }

        return accumulated
    }

    private func executePixivSearchQuery(
        queryWord: String,
        milestoneHint: Int?,
        styleHint: WallpaperStyleCategory,
        prefersPortraitOnly: Bool,
        filterAI: Bool,
        strictScreenAspect: Bool,
        reason: RecommendationReason,
        primaryHexHint: String,
        clusterId: String?,
        page: Int,
        auth: SiteAuthBundle
    ) async -> [RecommendationCandidate] {
        var allowedPathChars = CharacterSet.urlPathAllowed
        allowedPathChars.remove(charactersIn: "/?#[]@!$&'()*+,;=")
        guard let encodedWord = queryWord.addingPercentEncoding(withAllowedCharacters: allowedPathChars),
              var comps = URLComponents(string: "https://www.pixiv.net/ajax/search/illustrations/\(encodedWord)") else {
            return []
        }

        let sMode = (milestoneHint == nil && !queryWord.contains(" ")) ? "s_tag_full" : "s_tag"
        var qItems: [URLQueryItem] = [
            URLQueryItem(name: "word", value: queryWord),
            URLQueryItem(name: "order", value: "date_d"),
            URLQueryItem(name: "mode", value: "safe"),
            URLQueryItem(name: "p", value: String(max(1, page))),
            URLQueryItem(name: "s_mode", value: sMode),
            URLQueryItem(name: "type", value: "illust"),
            URLQueryItem(name: "wlt", value: prefersPortraitOnly ? "1080" : "1920"),
            URLQueryItem(name: "hlt", value: prefersPortraitOnly ? "1920" : "1080"),
            URLQueryItem(name: "lang", value: "zh")
        ]
        if strictScreenAspect {
            qItems.append(URLQueryItem(name: "ratio", value: prefersPortraitOnly ? "-0.5" : "0.5"))
        }
        if filterAI {
            // Pixiv 官方服务端原生过滤 AI 生成作品参数 (ai_type=1 表示仅显示非 AI 作品)
            qItems.append(URLQueryItem(name: "ai_type", value: "1"))
        }
        comps.queryItems = qItems
        guard let url = comps.url else { return [] }

        await waitPoliteSlot(forDomain: "pixiv.net")
        var req = URLRequest(url: url)
        req.timeoutInterval = 12.0
        auth.applyPixivHeaders(to: &req, referer: "https://www.pixiv.net/tags/\(encodedWord)/illustrations")
        req.setValue("zh-CN,zh;q=0.9,ja;q=0.8,en;q=0.7", forHTTPHeaderField: "Accept-Language")
        req.setValue("application/json", forHTTPHeaderField: "Accept")

        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse,
              (200...299).contains(http.statusCode) else {
            return []
        }

        return Self.parsePixivSearchResponse(
            fromJSON: data,
            milestoneHint: milestoneHint,
            styleHint: styleHint,
            reason: reason,
            primaryHexHint: primaryHexHint,
            clusterId: clusterId
        )
    }

    /// 2. Danbooru / Safebooru 角色 / 作品 IP / 视觉标签高收藏直搜
    /// - 匿名态自动路由至官方全年龄镜像域 `safebooru.donmai.us`（0 tag 配额消耗锁定安全分级，释放宝贵的 2-tag 配额给 `order:favcount` / `order:rank`）
    /// - 鉴权态路由至 `danbooru.donmai.us`，解锁安全排除、屏幕宽高比与负向 `-tag` 制导
    private func fetchDanbooruByTag(
        booruTag: String,
        displayTag: String,
        profile: UserTasteProfile,
        feedback: RecommendationFeedbackStore,
        reason: RecommendationReason,
        primaryHexHint: String,
        clusterId: String?,
        popularityStrategy: DiscoverPopularityStrategy = .hallOfFame,
        page: Int,
        auth: SiteAuthBundle
    ) async -> [RecommendationCandidate] {
        let cleanTag = booruTag.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTag.isEmpty, !cleanTag.contains(" ") else { return [] }

        let hasAuth = auth.danbooruParsed.hasUsablePayload
        let negTokens = DislikeSteeringEngine.buildDanbooruNegativeTokens(
            positiveBooruTag: cleanTag,
            profile: profile,
            feedback: feedback,
            auth: auth,
            maxTokensWhenAuthenticated: 2
        )

        let sortToken: String = {
            switch popularityStrategy {
            case .hallOfFame:
                return "order:favcount"
            case .risingPopular:
                return (page == 1) ? "order:rank" : "order:favcount"
            case .balanced:
                return (page % 2 == 1) ? "order:favcount" : "order:score"
            }
        }()

        let prefersLandscape = !profile.targetAspectCategories.isSubset(of: [.portrait])
        let authExtraTokens: [String] = hasAuth
            ? (["-rating:explicit", "-rating:questionable"] + (prefersLandscape ? ["ratio:>=1.25"] : []))
            : []

        let primaryQuery = ([cleanTag, sortToken] + authExtraTokens + negTokens).joined(separator: " ")
        let primaryResults = await executeDanbooruPostsQuery(
            rawTags: primaryQuery,
            useSafebooruMirror: !hasAuth,
            popularityStrategy: popularityStrategy,
            displayTag: displayTag,
            reason: reason,
            primaryHexHint: primaryHexHint,
            clusterId: clusterId,
            page: page,
            auth: auth
        )

        // 防搜空自动降级熔断：若 `order:rank` 或携带负向排除词后结果过窄 (< 3 条)，回退 `order:favcount` 无负词查询
        if primaryResults.count < 3 && (!negTokens.isEmpty || sortToken != "order:favcount") {
            let fallbackQuery = ([cleanTag, "order:favcount"] + authExtraTokens).joined(separator: " ")
            return await executeDanbooruPostsQuery(
                rawTags: fallbackQuery,
                useSafebooruMirror: !hasAuth,
                popularityStrategy: popularityStrategy,
                displayTag: displayTag,
                reason: reason,
                primaryHexHint: primaryHexHint,
                clusterId: clusterId,
                page: page,
                auth: auth
            )
        }
        return primaryResults
    }

    private func executeDanbooruPostsQuery(
        rawTags: String,
        useSafebooruMirror: Bool,
        popularityStrategy: DiscoverPopularityStrategy,
        displayTag: String,
        reason: RecommendationReason,
        primaryHexHint: String,
        clusterId: String?,
        page: Int,
        auth: SiteAuthBundle
    ) async -> [RecommendationCandidate] {
        let hostBase = useSafebooruMirror ? "https://safebooru.donmai.us/posts.json" : "https://danbooru.donmai.us/posts.json"
        var comps = URLComponents(string: hostBase)
        comps?.queryItems = [
            URLQueryItem(name: "tags", value: rawTags),
            URLQueryItem(name: "limit", value: "60"),
            URLQueryItem(name: "page", value: String(max(1, page)))
        ]
        guard let url = comps?.url else { return [] }

        await waitPoliteSlot(forDomain: "donmai.us")
        var req = URLRequest(url: url)
        req.timeoutInterval = 12.0
        auth.applyDanbooruHeaders(to: &req)

        struct DanPost: Decodable {
            let id: Int
            let md5: String?
            let image_width: Int?
            let image_height: Int?
            let file_url: String?
            let large_file_url: String?
            let preview_file_url: String?
            let file_ext: String?
            let rating: String?
            let fav_count: Int?
            let score: Int?
            let pixiv_id: Int?
            let source: String?
            let tag_string_artist: String?
            let tag_string_character: String?
            let tag_string_copyright: String?
            let tag_string_general: String?
            let tag_string_meta: String?
        }

        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let posts = try? JSONDecoder().decode([DanPost].self, from: data) else {
            return []
        }

        let minFavThreshold: Int = {
            switch popularityStrategy {
            case .hallOfFame: return 25
            case .risingPopular: return 10
            case .balanced: return 8
            }
        }()

        var qualifiedResults: [RecommendationCandidate] = []
        var fallbackResults: [RecommendationCandidate] = []
        let allowedExts: Set<String> = ["jpg", "jpeg", "png", "webp"]

        for post in posts {
            // 安全合规门控：默认仅接纳 General ("g") 与 Sensitive-Safe ("s" 轻度常规插画)，严格剔除 Questionable/Explicit 与动图视频
            let rating = (post.rating ?? "").lowercased()
            guard rating == "g" || rating == "s" else { continue }
            if let ext = post.file_ext?.lowercased(), !allowedExts.contains(ext) {
                continue
            }
            // 桌面高清门槛：长边 >= 1800 且短边 >= 1000（剔除低清 SD 糊图）
            guard let w = post.image_width, let h = post.image_height,
                  max(w, h) >= 1800, min(w, h) >= 1000 else {
                continue
            }
            guard let origURL = post.file_url ?? post.large_file_url,
                  let prevURL = post.large_file_url ?? post.preview_file_url ?? post.file_url else {
                continue
            }

            let generalTokens = Set((post.tag_string_general ?? "").split(separator: " ").map(String.init))
            let metaTokens = Set((post.tag_string_meta ?? "").split(separator: " ").map(String.init))
            // 剔除条漫、四格漫画、草稿合集
            if generalTokens.contains("comic") || generalTokens.contains("4koma") || generalTokens.contains("manga") || metaTokens.contains("animated") {
                continue
            }
            let isAI = metaTokens.contains("ai-generated") || generalTokens.contains("ai-generated")

            // 翻译角色、作品与精选视觉标签为友好中文
            var friendlyTags: [String] = []
            if let chars = post.tag_string_character {
                for tok in chars.split(separator: " ").prefix(2) {
                    let zh = AnimeTagKnowledgeBase.translateCharacterTag(String(tok))
                    if !zh.isEmpty && !friendlyTags.contains(zh) { friendlyTags.append(zh) }
                }
            }
            if let cops = post.tag_string_copyright {
                for tok in cops.split(separator: " ").prefix(2) {
                    if let zh = AnimeTagKnowledgeBase.translateCopyrightTag(String(tok)),
                       !zh.isEmpty, !friendlyTags.contains(zh) {
                        friendlyTags.append(zh)
                    }
                }
            }
            for tok in (post.tag_string_general ?? "").split(separator: " ") {
                let key = String(tok).lowercased()
                if let spec = AnimeTagKnowledgeBase.curatedGeneralTags[key],
                   !friendlyTags.contains(spec.chineseName) {
                    friendlyTags.append(spec.chineseName)
                }
                if friendlyTags.count >= 8 { break }
            }

            let rawArtist = post.tag_string_artist?.split(separator: " ").first.map(String.init)
            let cleanArtist = rawArtist?.replacingOccurrences(of: "_", with: " ")

            let titleParts = friendlyTags.prefix(2)
            let readableTitle: String
            if !titleParts.isEmpty {
                readableTitle = titleParts.joined(separator: " · ")
            } else {
                readableTitle = "\(displayTag) (#\(post.id))"
            }

            let upstreamPx = post.pixiv_id.map(String.init)
                ?? post.source.flatMap { PlatformMetadataFetcher.extractPixivIdFromSourceURL($0) }
            let resolvedMD5 = post.md5 ?? Self.extract32HexMD5(from: origURL)
            let canonicalSrc = upstreamPx.map { "pixiv:\($0)" }
                ?? post.source.flatMap { Self.normalizeCanonicalSourceKey($0) }

            let favs = post.fav_count ?? 0
            let sc = post.score ?? 0
            let postIdStr = String(post.id)
            let candidate = RecommendationCandidate(
                uniqueKey: "danbooru:\(postIdStr)",
                platform: .web,
                siteBadge: "Danbooru",
                artworkId: postIdStr,
                upstreamPixivId: upstreamPx,
                remoteMD5: resolvedMD5,
                canonicalSourceKey: canonicalSrc,
                title: readableTitle,
                authorName: cleanArtist,
                authorId: rawArtist,
                tags: friendlyTags,
                previewImageUrl: prevURL,
                fallbackPreviewUrl: post.preview_file_url,
                originalImageUrl: origURL,
                sourcePageUrl: "https://danbooru.donmai.us/posts/\(postIdStr)",
                refererUrl: "https://danbooru.donmai.us/",
                pixelWidth: w,
                pixelHeight: h,
                primaryHexHint: primaryHexHint,
                styleHint: .anime,
                popularityCount: max(favs * 3, sc * 4),
                rawFavoritesCount: favs > 0 ? favs : (sc > 0 ? sc : nil),
                isAIGenerated: isAI,
                reason: reason,
                matchedClusterId: clusterId
            )

            if favs >= minFavThreshold || sc >= max(8, minFavThreshold * 2 / 3) {
                qualifiedResults.append(candidate)
            } else if favs >= 5 || sc >= 5 {
                fallbackResults.append(candidate)
            }
        }
        return qualifiedResults.count >= 3 ? qualifiedResults : (qualifiedResults + fallbackResults.prefix(4))
    }

    /// 3. Konachan 宽屏二次元桌面壁纸直搜 (自动在 Moebooru 6 词元预算内注入高分/高收藏排序、横屏分辨率门槛与 Top 2 负向 -tag)
    private func fetchKonachanByTag(
        booruTag: String,
        displayTag: String,
        profile: UserTasteProfile,
        feedback: RecommendationFeedbackStore,
        reason: RecommendationReason,
        primaryHexHint: String,
        clusterId: String?,
        popularityStrategy: DiscoverPopularityStrategy = .hallOfFame,
        page: Int,
        auth: SiteAuthBundle
    ) async -> [RecommendationCandidate] {
        let cleanTag = booruTag.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTag.isEmpty else { return [] }

        let negTokens = DislikeSteeringEngine.buildKonachanNegativeTokens(
            positiveBooruTag: cleanTag,
            profile: profile,
            feedback: feedback,
            maxTokens: 2
        )
        let orderToken: String = {
            switch popularityStrategy {
            case .hallOfFame:
                return "order:score"
            case .risingPopular:
                return "order:fav"
            case .balanced:
                return (page % 2 == 1) ? "order:score" : "order:fav"
            }
        }()
        let prefersLandscape = !profile.targetAspectCategories.isSubset(of: [.portrait])
        var baseTokens = [orderToken, "rating:safe"]
        if prefersLandscape {
            baseTokens.append("width:>=1920")
        }
        baseTokens.append(cleanTag)

        // 严守 Moebooru 6 词元硬上限 (baseTokens 最多 4 词 + negTokens 最多 2 词 = 6 词)
        let steeredQuery = (baseTokens + negTokens.prefix(max(0, 6 - baseTokens.count))).joined(separator: " ")
        let primaryResults = await executeKonachanPostsQuery(
            tagsQuery: steeredQuery,
            popularityStrategy: popularityStrategy,
            displayTag: displayTag,
            reason: reason,
            primaryHexHint: primaryHexHint,
            clusterId: clusterId,
            page: page,
            auth: auth
        )
        if primaryResults.count < 3 && (!negTokens.isEmpty || orderToken != "order:score") {
            let fallbackBase = (["order:score", "rating:safe"] + (prefersLandscape ? ["width:>=1920"] : []) + [cleanTag]).joined(separator: " ")
            return await executeKonachanPostsQuery(
                tagsQuery: fallbackBase,
                popularityStrategy: popularityStrategy,
                displayTag: displayTag,
                reason: reason,
                primaryHexHint: primaryHexHint,
                clusterId: clusterId,
                page: page,
                auth: auth
            )
        }
        return primaryResults
    }

    private func executeKonachanPostsQuery(
        tagsQuery: String,
        popularityStrategy: DiscoverPopularityStrategy,
        displayTag: String,
        reason: RecommendationReason,
        primaryHexHint: String,
        clusterId: String?,
        page: Int,
        auth: SiteAuthBundle
    ) async -> [RecommendationCandidate] {
        var comps = URLComponents(string: "https://konachan.com/post.json")
        comps?.queryItems = [
            URLQueryItem(name: "limit", value: "30"),
            URLQueryItem(name: "page", value: String(max(1, page))),
            URLQueryItem(name: "tags", value: tagsQuery)
        ]
        guard let url = comps?.url else { return [] }

        await waitPoliteSlot(forDomain: "konachan.com")
        var req = URLRequest(url: url)
        req.timeoutInterval = 12.0
        auth.applyMoebooruHeaders(to: &req, host: "konachan.com")

        struct KonaPost: Decodable {
            let id: Int
            let md5: String?
            let author: String?
            let source: String?
            let file_url: String?
            let sample_url: String?
            let preview_url: String?
            let width: Int?
            let height: Int?
            let score: Int?
            let rating: String?
            let tags: String?
        }

        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let posts = try? JSONDecoder().decode([KonaPost].self, from: data) else {
            return []
        }

        let minScoreThreshold: Int = (popularityStrategy == .hallOfFame) ? 12 : 5
        var qualified: [RecommendationCandidate] = []
        var fallback: [RecommendationCandidate] = []

        for post in posts {
            guard (post.rating ?? "s").lowercased() == "s" else { continue }
            guard let w = post.width, let h = post.height,
                  max(w, h) >= 1800, min(w, h) >= 1000 else { continue }
            guard let origURL = post.file_url,
                  let prevURL = post.sample_url ?? post.preview_url ?? post.file_url else {
                continue
            }

            let rawTokens = (post.tags ?? "").split(separator: " ").map(String.init)
            let lowerSet = Set(rawTokens.map { $0.lowercased() })
            let isAI = lowerSet.contains("ai-generated") || lowerSet.contains("ai_generated")

            var friendlyTags: [String] = []
            // 优先从 Konachan 标签中识别具体角色与作品名，避免不同壁纸标题全部撞车为泛词组合
            for tok in rawTokens {
                let lower = tok.lowercased()
                if let cop = AnimeTagKnowledgeBase.CompressedCopyrightTranslationIfExact(lower),
                   !friendlyTags.contains(cop) {
                    friendlyTags.append(cop)
                } else if let charZh = AnimeTagKnowledgeBase.CompressedCharacterTranslationIfExact(lower),
                          !friendlyTags.contains(charZh) {
                    friendlyTags.append(charZh)
                }
                if friendlyTags.count >= 2 { break }
            }
            for tok in rawTokens {
                let lower = tok.lowercased()
                if let spec = AnimeTagKnowledgeBase.curatedGeneralTags[lower],
                   !friendlyTags.contains(spec.chineseName) {
                    friendlyTags.append(spec.chineseName)
                }
                if friendlyTags.count >= 7 { break }
            }
            if friendlyTags.isEmpty {
                friendlyTags = rawTokens.prefix(5).map { $0.replacingOccurrences(of: "_", with: " ") }
            }

            let postIdStr = String(post.id)
            let baseTitle = friendlyTags.prefix(2).joined(separator: " · ")
            let readableTitle = baseTitle.isEmpty ? "\(displayTag) (#\(postIdStr))" : "\(baseTitle) (#\(postIdStr))"
            let upstreamPx = post.source.flatMap { PlatformMetadataFetcher.extractPixivIdFromSourceURL($0) }
            let resolvedMD5 = post.md5 ?? Self.extract32HexMD5(from: origURL)
            let canonicalSrc = upstreamPx.map { "pixiv:\($0)" }
                ?? post.source.flatMap { Self.normalizeCanonicalSourceKey($0) }
            let sc = post.score ?? 0

            let candidate = RecommendationCandidate(
                uniqueKey: "konachan:\(postIdStr)",
                platform: .konachan,
                siteBadge: "Konachan",
                artworkId: postIdStr,
                upstreamPixivId: upstreamPx,
                remoteMD5: resolvedMD5,
                canonicalSourceKey: canonicalSrc,
                title: readableTitle,
                authorName: post.author,
                authorId: post.author,
                tags: friendlyTags,
                previewImageUrl: prevURL,
                fallbackPreviewUrl: post.preview_url,
                originalImageUrl: origURL,
                sourcePageUrl: "https://konachan.com/post/show/\(postIdStr)",
                refererUrl: "https://konachan.com/",
                pixelWidth: w,
                pixelHeight: h,
                primaryHexHint: primaryHexHint,
                styleHint: .anime,
                popularityCount: max(0, sc) * 18,
                rawFavoritesCount: sc > 0 ? sc : nil,
                isAIGenerated: isAI,
                reason: reason,
                matchedClusterId: clusterId
            )

            if sc >= minScoreThreshold {
                qualified.append(candidate)
            } else if sc >= 2 {
                fallback.append(candidate)
            }
        }
        return qualified.count >= 3 ? qualified : (qualified + fallback.prefix(3))
    }

    /// 4A. Wallhaven `like:<id>` 官方视觉风格相似检索
    private func fetchWallhavenSimilar(
        wallhavenId: String,
        seedTitle: String,
        styleHint: WallpaperStyleCategory,
        page: Int = 1,
        auth: SiteAuthBundle
    ) async -> [RecommendationCandidate] {
        var comps = URLComponents(string: "https://wallhaven.cc/api/v1/search")
        comps?.queryItems = [
            URLQueryItem(name: "q", value: "like:\(wallhavenId)"),
            URLQueryItem(name: "purity", value: "100"),
            URLQueryItem(name: "atleast", value: "1920x1080"),
            URLQueryItem(name: "page", value: String(max(1, page)))
        ]
        guard let url = comps?.url else { return [] }

        let shortSeed = seedTitle.count > 12 ? String(seedTitle.prefix(12)) + "…" : seedTitle
        let reason = RecommendationReason(
            kind: .collaborativeStyle,
            badgeText: "相似视觉风格 · 源自《\(shortSeed)》",
            detailText: "基于《\(seedTitle)》的构图与色彩特征检索的同风格高清壁纸"
        )
        return await executeWallhavenSearch(
            url: url,
            styleHint: styleHint,
            reason: reason,
            clusterId: "collab_style",
            sourceSeedId: "wallhaven:\(wallhavenId.lowercased())",
            popularityStrategy: .balanced,
            enforcePopularityFloor: false,
            auth: auth
        )
    }

    /// 4B. Wallhaven 主题 + 屏幕比例高收藏/高浏览精准检索（支持按热度策略切换 favorites / toplist / views 及最低收藏/浏览量准入门槛）
    private func fetchWallhavenByQuery(
        keyword: String?,
        style: WallpaperStyleCategory,
        colorHexParam: String?,
        targetAspects: Set<AspectCategory>,
        profile: UserTasteProfile,
        feedback: RecommendationFeedbackStore,
        reason: RecommendationReason,
        clusterId: String?,
        popularityStrategy: DiscoverPopularityStrategy = .hallOfFame,
        page: Int,
        auth: SiteAuthBundle
    ) async -> [RecommendationCandidate] {
        let categoryBits = (style == .anime) ? "010" : "100"
        let ratioParam: String = {
            if targetAspects == [.ultrawide] { return "21x9,32x9" }
            if targetAspects == [.portrait] { return "9x16,10x16" }
            if targetAspects.contains(.ultrawide) { return "16x9,16x10,21x9" }
            return "16x9,16x10"
        }()

        let negTokens = DislikeSteeringEngine.buildWallhavenNegativeTokens(
            positiveKeyword: keyword,
            profile: profile,
            feedback: feedback,
            maxTokens: 3
        )

        let cleanKeyword = keyword?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasKeyword = (cleanKeyword?.isEmpty == false)

        let (primarySorting, primaryTopRange): (String, String?) = {
            switch popularityStrategy {
            case .hallOfFame:
                return ("favorites", nil)
            case .risingPopular:
                return ("toplist", hasKeyword ? "6M" : "1M")
            case .balanced:
                return (page % 2 == 1) ? ("favorites", nil) : ("views", nil)
            }
        }()

        func buildURL(sorting: String, topRange: String?, includeNegatives: Bool) -> URL? {
            var comps = URLComponents(string: "https://wallhaven.cc/api/v1/search")
            var items: [URLQueryItem] = [
                URLQueryItem(name: "categories", value: categoryBits),
                URLQueryItem(name: "purity", value: "100"),
                URLQueryItem(name: "ratios", value: ratioParam),
                URLQueryItem(name: "atleast", value: "1920x1080"),
                URLQueryItem(name: "sorting", value: sorting),
                URLQueryItem(name: "page", value: String(max(1, page)))
            ]
            if sorting == "toplist", let tr = topRange {
                items.append(URLQueryItem(name: "topRange", value: tr))
            }
            var qParts: [String] = []
            if let kw = cleanKeyword, !kw.isEmpty {
                qParts.append(kw)
            }
            if includeNegatives && !negTokens.isEmpty {
                qParts.append(contentsOf: negTokens)
            }
            if !qParts.isEmpty {
                items.append(URLQueryItem(name: "q", value: qParts.joined(separator: " ")))
            }
            if let c = colorHexParam, !c.isEmpty {
                items.append(URLQueryItem(name: "colors", value: c))
            }
            comps?.queryItems = items
            return comps?.url
        }

        guard let primaryURL = buildURL(sorting: primarySorting, topRange: primaryTopRange, includeNegatives: true) else {
            return []
        }
        let primaryResults = await executeWallhavenSearch(
            url: primaryURL,
            styleHint: style,
            reason: reason,
            clusterId: clusterId,
            popularityStrategy: popularityStrategy,
            enforcePopularityFloor: true,
            auth: auth
        )
        if primaryResults.count < 3 && (!negTokens.isEmpty || primarySorting != "favorites"),
           let fallbackURL = buildURL(sorting: "favorites", topRange: nil, includeNegatives: false) {
            return await executeWallhavenSearch(
                url: fallbackURL,
                styleHint: style,
                reason: reason,
                clusterId: clusterId,
                popularityStrategy: popularityStrategy,
                enforcePopularityFloor: true,
                auth: auth
            )
        }
        return primaryResults
    }

    /// 5A. 破茧奇遇高赞 4K 视野通道
    private func fetchSerendipityCandidates(
        profile: UserTasteProfile,
        page: Int,
        auth: SiteAuthBundle
    ) async -> [RecommendationCandidate] {
        var comps = URLComponents(string: "https://wallhaven.cc/api/v1/search")
        let categories = profile.prefersAnimeFocus ? "110" : "100"
        let ratioParam = profile.targetAspectCategories.contains(.ultrawide) ? "21x9,16x9" : "16x9,16x10"
        comps?.queryItems = [
            URLQueryItem(name: "categories", value: categories),
            URLQueryItem(name: "purity", value: "100"),
            URLQueryItem(name: "atleast", value: "2560x1440"),
            URLQueryItem(name: "ratios", value: ratioParam),
            URLQueryItem(name: "sorting", value: "toplist"),
            URLQueryItem(name: "topRange", value: "1M"),
            URLQueryItem(name: "page", value: String(max(1, page)))
        ]
        guard let url = comps?.url else { return [] }

        let reason = RecommendationReason(
            kind: .serendipity4K,
            badgeText: "破茧探索 · 月度高赞精选",
            detailText: "跳出日常标签舒适区，契合你显示器比例的当月社区高赞壁纸"
        )
        let list = await executeWallhavenSearch(
            url: url,
            styleHint: profile.prefersAnimeFocus ? .anime : .nature,
            reason: reason,
            clusterId: "serendipity",
            popularityStrategy: .risingPopular,
            enforcePopularityFloor: false,
            auth: auth
        )
        return Array(list.prefix(6))
    }

    private func executeWallhavenSearch(
        url: URL,
        styleHint: WallpaperStyleCategory,
        reason: RecommendationReason,
        clusterId: String?,
        sourceSeedId: String? = nil,
        popularityStrategy: DiscoverPopularityStrategy = .hallOfFame,
        enforcePopularityFloor: Bool = true,
        auth: SiteAuthBundle
    ) async -> [RecommendationCandidate] {
        await waitPoliteSlot(forDomain: "wallhaven.cc")
        var req = URLRequest(url: url)
        req.timeoutInterval = 12.0
        auth.applyWallhavenHeaders(to: &req)

        struct WHSearchResp: Decodable {
            struct Item: Decodable {
                struct Thumbs: Decodable {
                    let large: String?
                    let original: String?
                    let small: String?
                }
                let id: String
                let url: String?
                let path: String?
                let category: String?
                let dimension_x: Int?
                let dimension_y: Int?
                let views: Int?
                let favorites: Int?
                let colors: [String]?
                let thumbs: Thumbs?
            }
            let data: [Item]?
        }

        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let decoded = try? JSONDecoder().decode(WHSearchResp.self, from: data),
              let items = decoded.data else {
            return []
        }

        let (minFavsFloor, minViewsFloor): (Int, Int) = {
            guard enforcePopularityFloor else { return (0, 0) }
            switch popularityStrategy {
            case .hallOfFame: return (45, 5000)
            case .risingPopular: return (18, 2200)
            case .balanced: return (16, 2000)
            }
        }()

        var qualified: [RecommendationCandidate] = []
        var fallback: [RecommendationCandidate] = []

        for item in items {
            guard let origURL = item.path,
                  let w = item.dimension_x,
                  let h = item.dimension_y else { continue }
            let prev = item.thumbs?.large ?? item.thumbs?.original ?? item.thumbs?.small ?? origURL
            let hexHint = item.colors?.first ?? "#273347"
            let resolvedStyle: WallpaperStyleCategory = (item.category?.lowercased() == "anime") ? .anime : styleHint
            let resLabel = ResolutionTier.classify(width: w, height: h).rawValue
            let favs = item.favorites ?? 0
            let views = item.views ?? 0
            // 综合考量收藏数与浏览量（避免冷门搬运低质图混入）
            let combinedPopularity = max(favs * 14, views / 8)

            let candidate = RecommendationCandidate(
                uniqueKey: "wallhaven:\(item.id.lowercased())",
                platform: .wallhaven,
                siteBadge: "Wallhaven",
                artworkId: item.id.lowercased(),
                title: "\(resolvedStyle.rawValue) · \(resLabel) (#\(item.id))",
                tags: [resolvedStyle.rawValue, resLabel],
                previewImageUrl: prev,
                fallbackPreviewUrl: item.thumbs?.small,
                originalImageUrl: origURL,
                sourcePageUrl: item.url ?? "https://wallhaven.cc/w/\(item.id)",
                refererUrl: "https://wallhaven.cc/",
                pixelWidth: w,
                pixelHeight: h,
                primaryHexHint: hexHint,
                styleHint: resolvedStyle,
                popularityCount: combinedPopularity,
                rawFavoritesCount: favs > 0 ? favs : nil,
                rawViewsCount: views > 0 ? views : nil,
                isAIGenerated: false,
                reason: reason,
                matchedClusterId: clusterId,
                sourceSeedId: sourceSeedId
            )

            if favs >= minFavsFloor || views >= minViewsFloor {
                qualified.append(candidate)
            } else if favs >= 12 || views >= 1500 {
                fallback.append(candidate)
            }
        }
        return qualified.count >= 4 ? qualified : (qualified + fallback.prefix(4))
    }

    /// 5B. Bing 官方零鉴权每日 4K UHD 精选归档
    private func fetchBingDaily4KCandidates() async -> [RecommendationCandidate] {
        guard let url = URL(string: "https://www.bing.com/HPImageArchive.aspx?format=js&idx=0&n=4&mkt=zh-CN") else {
            return []
        }
        await waitPoliteSlot(forDomain: "bing.com")
        var req = URLRequest(url: url)
        req.timeoutInterval = 10.0

        struct BingResp: Decodable {
            struct ImageNode: Decodable {
                let startdate: String?
                let urlbase: String?
                let title: String?
                let copyright: String?
                let copyrightlink: String?
            }
            let images: [ImageNode]?
        }

        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let decoded = try? JSONDecoder().decode(BingResp.self, from: data),
              let images = decoded.images else {
            return []
        }

        var list: [RecommendationCandidate] = []
        for node in images {
            guard let base = node.urlbase, !base.isEmpty else { continue }
            let artId = node.startdate ?? UUID().uuidString
            let uhdURL = "https://www.bing.com\(base)_UHD.jpg"
            let prevURL = "https://www.bing.com\(base)_1920x1080.jpg"
            let title = node.title?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty ?? "每日 4K 视野"

            // 提取括号内摄影师署名
            var photographer: String? = nil
            if let cp = node.copyright,
               let lParen = cp.range(of: "(©"),
               let rParen = cp.range(of: ")", options: .backwards),
               lParen.upperBound < rParen.lowerBound {
                photographer = String(cp[lParen.upperBound..<rParen.lowerBound]).trimmingCharacters(in: .whitespaces)
            }

            let reason = RecommendationReason(
                kind: .serendipity4K,
                badgeText: "每日视野 · 4K 超清摄影",
                detailText: node.copyright ?? "全球自然与人文 4K 超高清精选壁纸"
            )

            list.append(
                RecommendationCandidate(
                    uniqueKey: "bing:\(artId)",
                    platform: .web,
                    siteBadge: "4K 每日视野",
                    artworkId: artId,
                    title: title,
                    authorName: photographer,
                    tags: ["4K", "自然风景", "每日精选"],
                    previewImageUrl: prevURL,
                    fallbackPreviewUrl: uhdURL,
                    originalImageUrl: uhdURL,
                    sourcePageUrl: node.copyrightlink ?? "https://www.bing.com",
                    pixelWidth: 3840,
                    pixelHeight: 2160,
                    primaryHexHint: "#1E334A",
                    styleHint: .nature,
                    popularityCount: 800,
                    isAIGenerated: false,
                    reason: reason,
                    matchedClusterId: "serendipity"
                )
            )
        }
        return list
    }

    // MARK: - Pixiv 摘要 JSON 解析与完整画幅 1200px 预览图 URL 升级器

    /// 将 Pixiv 方形裁切小缩略图 URL 升级为保持原始宽高比的 1200px 高清预览图 URL（原方形 URL 保留作 fallback）
    public static func upgradePixivMasterPreviewURL(from rawThumbURL: String) -> String {
        guard rawThumbURL.contains("pximg.net") else { return rawThumbURL }
        var upgraded = rawThumbURL
        // 移除 /c/250x250_80_a2/ 或 /c/360x360_70/ 等裁切指令段
        if let regex = try? NSRegularExpression(pattern: #"/c/[0-9x_a-zA-Z]+/"#) {
            upgraded = regex.stringByReplacingMatches(
                in: upgraded,
                range: NSRange(upgraded.startIndex..., in: upgraded),
                withTemplate: "/"
            )
        }
        upgraded = upgraded
            .replacingOccurrences(of: "/custom-thumb/", with: "/img-master/")
            .replacingOccurrences(of: "_square1200.", with: "_master1200.")
            .replacingOccurrences(of: "_custom1200.", with: "_master1200.")
        return upgraded
    }

    public static func parsePixivIllustSummaries(
        fromRecommendJSON data: Data,
        reason: RecommendationReason,
        primaryHexHint: String,
        clusterId: String?,
        sourceSeedId: String? = nil
    ) -> [RecommendationCandidate] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (root["error"] as? Bool) == false,
              let body = root["body"] as? [String: Any] else {
            return []
        }
        let illusts = (body["illusts"] as? [[String: Any]]) ?? (root["body"] as? [[String: Any]]) ?? []
        guard !illusts.isEmpty else { return [] }
        return extractPixivCandidatesFromDicts(
            illusts,
            fallbackAuthorName: nil,
            fallbackAuthorId: nil,
            reason: reason,
            primaryHexHint: primaryHexHint,
            clusterId: clusterId,
            sourceSeedId: sourceSeedId
        )
    }

    public static func parsePixivProfileWorks(
        fromJSON data: Data,
        fallbackAuthorName: String,
        fallbackAuthorId: String,
        reason: RecommendationReason
    ) -> [RecommendationCandidate] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (root["error"] as? Bool) == false,
              let body = root["body"] as? [String: Any],
              let worksMap = body["works"] as? [String: [String: Any]] else {
            return []
        }
        let sortedDicts = worksMap.values.sorted { a, b in
            let idA = Int64(flexibleString(a["id"]) ?? "0") ?? 0
            let idB = Int64(flexibleString(b["id"]) ?? "0") ?? 0
            return idA > idB
        }
        return extractPixivCandidatesFromDicts(
            sortedDicts,
            fallbackAuthorName: fallbackAuthorName,
            fallbackAuthorId: fallbackAuthorId,
            reason: reason,
            primaryHexHint: "#2C3B59",
            clusterId: "fav_artists"
        )
    }

    /// 解析 Pixiv `/ajax/search/illustrations/{word}` 搜索响应（融合 `body.popular` 免费热门池与 `body.illust.data` 高收藏列表）
    public static func parsePixivSearchResponse(
        fromJSON data: Data,
        milestoneHint: Int?,
        styleHint: WallpaperStyleCategory = .anime,
        reason: RecommendationReason,
        primaryHexHint: String,
        clusterId: String?
    ) -> [RecommendationCandidate] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (root["error"] as? Bool) == false,
              let body = root["body"] as? [String: Any] else {
            return []
        }

        var combined: [RecommendationCandidate] = []
        var seenIds = Set<String>()

        // 1. 优先提取 Pixiv 官方赠送的高赞热门池 (body.popular.permanent + recent)
        if let popularObj = body["popular"] as? [String: Any] {
            let perm = (popularObj["permanent"] as? [[String: Any]]) ?? []
            let rec = (popularObj["recent"] as? [[String: Any]]) ?? []
            let popCandidates = extractPixivCandidatesFromDicts(
                perm + rec,
                fallbackAuthorName: nil,
                fallbackAuthorId: nil,
                milestoneHint: max(milestoneHint ?? 0, 5000),
                isOfficialPopularPick: true,
                styleHint: styleHint,
                reason: reason,
                primaryHexHint: primaryHexHint,
                clusterId: clusterId
            )
            for c in popCandidates where seenIds.insert(c.artworkId).inserted {
                combined.append(c)
            }
        }

        // 2. 提取主搜索列表 (body.illust.data 或 body.illustManga.data)
        let illustContainer = (body["illust"] as? [String: Any]) ?? (body["illustManga"] as? [String: Any])
        let dataList = (illustContainer?["data"] as? [[String: Any]]) ?? []
        if !dataList.isEmpty {
            let listCandidates = extractPixivCandidatesFromDicts(
                dataList,
                fallbackAuthorName: nil,
                fallbackAuthorId: nil,
                milestoneHint: milestoneHint,
                isOfficialPopularPick: false,
                styleHint: styleHint,
                reason: reason,
                primaryHexHint: primaryHexHint,
                clusterId: clusterId
            )
            for c in listCandidates where seenIds.insert(c.artworkId).inserted {
                combined.append(c)
            }
        }

        return combined
    }

    /// 从作品标签列表中提取 Pixiv `(\d+)users入り` 收藏里程碑数值（如 "10000users入り" -> 10000）
    public static func extractPixivUsersIriMilestone(from tags: [String], fallbackMilestone: Int? = nil) -> Int? {
        var best: Int = fallbackMilestone ?? 0
        let pattern = #"(\d+)users入り$"#
        let regex = try? NSRegularExpression(pattern: pattern)

        for tag in tags {
            guard let regex,
                  let match = regex.firstMatch(in: tag, range: NSRange(tag.startIndex..., in: tag)),
                  let numRange = Range(match.range(at: 1), in: tag),
                  let val = Int(tag[numRange]) else {
                continue
            }
            if val > best {
                best = val
            }
        }
        return best > 0 ? best : nil
    }

    private static func extractPixivCandidatesFromDicts(
        _ dicts: [[String: Any]],
        fallbackAuthorName: String?,
        fallbackAuthorId: String?,
        milestoneHint: Int? = nil,
        isOfficialPopularPick: Bool = false,
        styleHint: WallpaperStyleCategory = .anime,
        reason: RecommendationReason,
        primaryHexHint: String,
        clusterId: String?,
        sourceSeedId: String? = nil
    ) -> [RecommendationCandidate] {
        var output: [RecommendationCandidate] = []
        let rejectedTagSubstrings = ["漫画", "4コマ", "ログ", "講座", "メイキング"]

        for dict in dicts {
            if (dict["isAdContainer"] as? Bool) == true { continue }
            guard let illustId = flexibleString(dict["id"]),
                  illustId.allSatisfy(\.isNumber),
                  !illustId.isEmpty else { continue }

            // 仅保留纯插画 (illustType == 0) 且全年龄安全 (xRestrict == 0)
            let illustType = flexibleInt(dict["illustType"]) ?? 0
            let xRestrict = flexibleInt(dict["xRestrict"]) ?? 0
            guard illustType == 0, xRestrict == 0 else { continue }

            // 桌面高清门槛：长边 >= 1800 且短边 >= 1000（剔除 1200x834 等低清 SD 糊图）
            guard let w = flexibleInt(dict["width"]),
                  let h = flexibleInt(dict["height"]),
                  max(w, h) >= 1800, min(w, h) >= 1000 else { continue }

            let rawTitle = (dict["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "Pixiv #\(illustId)"
            let rawTags = (dict["tags"] as? [String]) ?? []

            // 过滤漫画、四格及多图涂鸦合集（ログ）
            let hasNoiseMarker = rejectedTagSubstrings.contains { marker in
                rawTitle.contains(marker) || rawTags.contains(where: { $0.contains(marker) })
            }
            if hasNoiseMarker { continue }

            guard let thumbURL = (dict["url"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !thumbURL.isEmpty else { continue }

            let upgradedPreview = upgradePixivMasterPreviewURL(from: thumbURL)
            let authorName = ((dict["userName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? fallbackAuthorName
            let authorId = flexibleString(dict["userId"]) ?? fallbackAuthorId
            let aiType = flexibleInt(dict["aiType"]) ?? 0
            let isAI = (aiType == 2) || rawTags.contains(where: { $0.lowercased().contains("ai生成") || $0.lowercased() == "aiイラスト" })

            let detectedMilestone = extractPixivUsersIriMilestone(from: rawTags, fallbackMilestone: milestoneHint)
            let resolvedPopCount: Int = {
                if let m = detectedMilestone {
                    return max(2200, m * 3)
                }
                if isOfficialPopularPick {
                    return 16_000
                }
                return 2_200
            }()
            let resolvedPopBadge: String? = {
                if let m = detectedMilestone {
                    if m >= 10_000 {
                        return "★ \(m / 10_000)w+ 收藏"
                    }
                    return "★ \(m)+ 收藏"
                }
                if isOfficialPopularPick {
                    return "🔥 热门殿堂"
                }
                return nil
            }()

            let cleanTags = rawTags
                .filter { $0.range(of: #"\d+users入り$"#, options: .regularExpression) == nil && $0 != "R-18" }
                .prefix(8)
                .map { $0 }

            // 美化无意义扩展名占位标题（如画师随便填写的 "png" / "jpg" / "無題"）
            let meaninglessTitles: Set<String> = ["png", "jpg", "jpeg", "illust", "untitled", "無題", "无题"]
            let title: String
            if meaninglessTitles.contains(rawTitle.lowercased()) {
                if let firstTag = cleanTags.first, let author = authorName {
                    title = "\(firstTag) · \(author)"
                } else if let author = authorName {
                    title = "无题插画 (\(author))"
                } else {
                    title = "Pixiv #\(illustId)"
                }
            } else {
                title = rawTitle
            }

            let pageUrl = "https://www.pixiv.net/artworks/\(illustId)"
            output.append(
                RecommendationCandidate(
                    uniqueKey: "pixiv:\(illustId)",
                    platform: .pixiv,
                    siteBadge: "Pixiv",
                    artworkId: illustId,
                    upstreamPixivId: illustId,
                    canonicalSourceKey: "pixiv:\(illustId)",
                    title: title,
                    authorName: authorName,
                    authorId: authorId,
                    tags: cleanTags,
                    previewImageUrl: upgradedPreview,
                    fallbackPreviewUrl: thumbURL,
                    // 入库或试映时将通过 PlatformMetadataFetcher 解析出 img-original 真无损原图直链
                    originalImageUrl: pageUrl,
                    sourcePageUrl: pageUrl,
                    refererUrl: "https://www.pixiv.net/",
                    pixelWidth: w,
                    pixelHeight: h,
                    primaryHexHint: primaryHexHint,
                    styleHint: styleHint,
                    popularityCount: resolvedPopCount,
                    rawFavoritesCount: detectedMilestone,
                    popularityBadgeLabel: resolvedPopBadge,
                    isAIGenerated: isAI,
                    reason: reason,
                    matchedClusterId: clusterId,
                    sourceSeedId: sourceSeedId
                )
            )
        }
        return output
    }

    private static func flexibleString(_ anyVal: Any?) -> String? {
        if let s = anyVal as? String, !s.isEmpty { return s }
        if let n = anyVal as? Int { return String(n) }
        if let n64 = anyVal as? Int64 { return String(n64) }
        if let num = anyVal as? NSNumber { return num.stringValue }
        return nil
    }

    private static func flexibleInt(_ anyVal: Any?) -> Int? {
        if let i = anyVal as? Int { return i }
        if let n = anyVal as? NSNumber { return n.intValue }
        if let s = anyVal as? String { return Int(s) }
        return nil
    }

    /// 将 AuraWall 12 标准色系映射至 Wallhaven API 支持的官方 6 位十六进制颜色参数
    public static func closestWallhavenColorHex(to category: StandardColorCategory) -> String {
        switch category {
        case .red: return "990000"
        case .orange: return "cc6633"
        case .yellow: return "ffcc33"
        case .green: return "77cc33"
        case .cyan: return "0099cc"
        case .blue: return "0066cc"
        case .purple: return "663399"
        case .pink: return "ea4c88"
        case .brown: return "663300"
        case .white: return "cccccc"
        case .gray: return "666666"
        case .black: return "000000"
        }
    }

    // MARK: - 4. 纯函数：端侧硬门控、三重去重、多目标融合打分与 MMR 多样性打散（含单画师与单标签硬配额）

    /// 提取单张候选壁纸用于「同一标签单次最多推荐 N 张」配额统计的跨语种规范化标签键集合
    public static func extractQuotaTagKeys(for candidate: RecommendationCandidate) -> Set<String> {
        var keys = Set<String>()
        if let anchor = candidate.reason.anchorTag,
           let anchorKey = AnimeTagKnowledgeBase.canonicalRecommendationQuotaTagKey(for: anchor, isExplicitAnchor: true) {
            keys.insert(anchorKey)
        }
        for rawTag in candidate.tags {
            if let tagKey = AnimeTagKnowledgeBase.canonicalRecommendationQuotaTagKey(for: rawTag, isExplicitAnchor: false) {
                keys.insert(tagKey)
            }
        }
        return keys
    }

    public static func filterScoreAndDiversify(
        candidates: [RecommendationCandidate],
        profile: UserTasteProfile,
        ownership: LocalLibraryOwnershipIndex,
        feedback: RecommendationFeedbackStore,
        filterAI: Bool,
        strictScreenAspect: Bool,
        popularityStrategy: DiscoverPopularityStrategy = .hallOfFame,
        excludeRecentDailyExposures: Bool,
        maxPerArtist: Int = 2,
        maxPerTag: Int = 2,
        maxResults: Int = 18
    ) -> [RecommendationCandidate] {
        var seenIdentityKeys = Set<String>()
        var dedupedPool: [RecommendationCandidate] = []
        var poolIndexByIdentityKey: [String: Int] = [:]

        let preferredTagWeights: [String: Double] = {
            var dict: [String: Double] = [:]
            for t in (profile.topCharactersAndIPs + profile.topAestheticTags) {
                dict[t.displayName.lowercased()] = t.weight
                if let b = t.booruQueryTag { dict[b.lowercased()] = t.weight }
                if let w = t.wallhavenQueryTerm { dict[w.lowercased()] = t.weight }
                if let px = t.pixivQueryTag { dict[px.lowercased()] = t.weight }
            }
            return dict
        }()
        let maxTagRefWeight = max(1.0, preferredTagWeights.values.max() ?? 5.0)
        let favArtistKeys = Set(profile.topArtists.map { $0.artistKey.lowercased() })
        let favArtistNames = Set(profile.topArtists.map { $0.authorName.lowercased() })

        for var item in candidates {
            // 1. AI 量产图过滤门控
            if filterAI && item.isAIGenerated {
                continue
            }

            // 2. 极端异常长宽比与 SD 低清门控
            let ratio = item.aspectRatioValue
            if ratio < 0.48 || ratio > 3.80 {
                continue
            }
            if item.resolutionTier == .sd {
                continue
            }

            // 3. 严格屏幕比例适配开关
            if strictScreenAspect && !profile.targetAspectCategories.isEmpty {
                let matchesTarget: Bool = {
                    if profile.targetAspectCategories.contains(item.aspectCategory) {
                        return true
                    }
                    if !profile.targetAspectCategories.contains(.portrait) && item.aspectCategory == .portrait {
                        return false
                    }
                    return profile.targetAspectCategories.contains(item.aspectCategory)
                }()
                if !matchesTarget { continue }
            }

            // 4. 本地图库已拥有壁纸去重（涵盖 uniqueKey / Pixiv ID / MD5 / 规范化 Source）
            if ownership.alreadyOwns(item) {
                continue
            }

            // 5. 负反馈与历史已推荐曝光硬屏蔽（确保点击「换一批」绝不出现上一批已推过或已点不喜欢的壁纸）
            if feedback.dismissedCandidateKeys.contains(item.uniqueKey) ||
               feedback.softDislikedCandidateKeys.contains(item.uniqueKey) {
                continue
            }
            if excludeRecentDailyExposures && feedback.hasRecentlyExposed(item) {
                continue
            }
            if let ak = item.normalizedArtistKey, feedback.blockedArtists.contains(ak) {
                continue
            }
            if let aname = item.authorName?.lowercased(), feedback.blockedArtists.contains(aname) {
                continue
            }

            // 6. 多维融合打分 (0...100) + Rocchio 贝叶斯数量惯性负向惩罚
            var matchedTagWeightSum: Double = 0
            for rawTag in item.tags {
                let lower = rawTag.lowercased()
                if let w = preferredTagWeights[lower] {
                    matchedTagWeightSum += w
                } else if let booru = AnimeTagKnowledgeBase.reverseCanonicalBooruTag(for: lower),
                          let w = preferredTagWeights[booru] {
                    matchedTagWeightSum += w * 0.9
                }
            }

            let semanticBase: Double = (item.reason.kind == .collaborativeStyle || item.reason.kind == .similarToSeed) ? 24.0 : 14.0
            let semanticScore = min(35.0, semanticBase + (matchedTagWeightSum / maxTagRefWeight) * 21.0)

            var artistCollabScore: Double = 0
            if item.reason.kind == .collaborativeStyle || item.reason.kind == .similarToSeed {
                artistCollabScore += 19.0
            } else if item.reason.kind == .favoriteArtist {
                artistCollabScore += 22.0
            } else if item.reason.kind == .characterOrIP {
                artistCollabScore += 16.0
            } else if item.reason.kind == .aestheticCluster {
                artistCollabScore += 12.0
            } else {
                artistCollabScore += 8.0
            }
            if let ak = item.normalizedArtistKey, favArtistKeys.contains(ak) {
                artistCollabScore = min(24.0, artistCollabScore + 6.0)
            } else if let aname = item.authorName?.lowercased(), favArtistNames.contains(aname) {
                artistCollabScore = min(24.0, artistCollabScore + 5.0)
            }

            var screenFitScore: Double = 0
            if profile.targetAspectCategories.contains(item.aspectCategory) {
                screenFitScore += 13.0
            } else if item.aspectCategory == .standardLandscape || item.aspectCategory == .ultrawide {
                screenFitScore += 8.5
            } else {
                screenFitScore += 2.0
            }
            switch item.resolutionTier {
            case .uhd5K: screenFitScore += 9.0
            case .uhd4K: screenFitScore += 8.0
            case .qhd: screenFitScore += 6.5
            case .fhd: screenFitScore += 4.5
            case .sd: screenFitScore += 0.0
            }

            let popCap: Double
            let popMultiplier: Double
            switch popularityStrategy {
            case .hallOfFame:
                popCap = 23.0
                popMultiplier = 5.4
            case .risingPopular:
                popCap = 18.0
                popMultiplier = 4.3
            case .balanced:
                popCap = 15.0
                popMultiplier = 3.6
            }
            let popScore = min(popCap, log10(Double(max(10, item.popularityCount))) * popMultiplier)
            let styleMatchBonus: Double = (profile.prefersAnimeFocus && item.styleHint == .anime) ? 7.0 : 4.5
            let dislikePenalty = DislikeSteeringEngine.computeMetadataRocchioDislikePenalty(
                for: item,
                profile: profile,
                feedback: feedback
            )
            // 若单张候选累积负向斥力已超过重度雷区阈值 (>= 48)，直接从召回池淘汰
            if dislikePenalty >= 48.0 {
                continue
            }

            item.score = max(1.0, min(99.5, semanticScore + artistCollabScore + screenFitScore + popScore + styleMatchBonus - dislikePenalty))

            // 同批次同源元数据合并择优（若两个通道返回了相同 Pixiv ID / MD5 / Source 的作品，保留分辨率更高者）
            let itemIdentityKeys = item.allDeduplicationIdentityKeys
            if let existingKey = itemIdentityKeys.first(where: { seenIdentityKeys.contains($0) }) {
                if let existingIdx = poolIndexByIdentityKey[existingKey] {
                    let oldPixels = dedupedPool[existingIdx].pixelWidth * dedupedPool[existingIdx].pixelHeight
                    let newPixels = item.pixelWidth * item.pixelHeight
                    if newPixels > oldPixels {
                        dedupedPool[existingIdx] = item
                        for k in itemIdentityKeys {
                            seenIdentityKeys.insert(k)
                            poolIndexByIdentityKey[k] = existingIdx
                        }
                    }
                }
                continue
            }

            let insertedIdx = dedupedPool.count
            dedupedPool.append(item)
            for k in itemIdentityKeys {
                seenIdentityKeys.insert(k)
                poolIndexByIdentityKey[k] = insertedIdx
            }
        }

        let scoredPool = dedupedPool.sorted { $0.score > $1.score }
        guard !scoredPool.isEmpty else { return [] }

        // 7. MMR (Maximal Marginal Relevance) 贪心多样性打散重排（严格限制同画师 <= maxPerArtist 且同一标签 <= maxPerTag）
        let lambda = 0.74
        var selected: [RecommendationCandidate] = []
        var remaining = scoredPool
        var countByArtist: [String: Int] = [:]
        var countByTag: [String: Int] = [:]

        var quotaTagKeysByUniqueKey: [String: Set<String>] = [:]
        quotaTagKeysByUniqueKey.reserveCapacity(scoredPool.count)
        for cand in scoredPool {
            quotaTagKeysByUniqueKey[cand.uniqueKey] = extractQuotaTagKeys(for: cand)
        }

        while selected.count < maxResults && !remaining.isEmpty {
            var bestIndex: Int? = nil
            var bestMMRScore: Double = -.infinity

            for (idx, cand) in remaining.enumerated() {
                if maxPerArtist > 0,
                   let ak = cand.normalizedArtistKey,
                   (countByArtist[ak] ?? 0) >= maxPerArtist {
                    continue
                }

                let candTagKeys = quotaTagKeysByUniqueKey[cand.uniqueKey] ?? []
                if maxPerTag > 0,
                   candTagKeys.contains(where: { (countByTag[$0] ?? 0) >= maxPerTag }) {
                    continue
                }

                // 计算与已入选集合的最大相似度惩罚（同画师、同规范标签/锚点、同平台连续扎堆）
                var maxSimilarity: Double = 0.0
                for picked in selected {
                    var sim: Double = 0.0
                    if let ak1 = cand.normalizedArtistKey, let ak2 = picked.normalizedArtistKey, ak1 == ak2 {
                        sim += 0.65
                    }
                    let pickedTagKeys = quotaTagKeysByUniqueKey[picked.uniqueKey] ?? []
                    if (cand.reason.anchorTag != nil && cand.reason.anchorTag == picked.reason.anchorTag)
                        || (!candTagKeys.isEmpty && !candTagKeys.isDisjoint(with: pickedTagKeys)) {
                        sim += 0.45
                    }
                    if cand.matchedClusterId != nil && cand.matchedClusterId == picked.matchedClusterId {
                        sim += 0.25
                    }
                    if cand.siteBadge == picked.siteBadge {
                        sim += 0.12
                    }
                    maxSimilarity = max(maxSimilarity, min(1.0, sim))
                }

                let mmr = lambda * (cand.score / 100.0) - (1.0 - lambda) * maxSimilarity
                if mmr > bestMMRScore {
                    bestMMRScore = mmr
                    bestIndex = idx
                }
            }

            guard let chosenIdx = bestIndex else { break }
            let winner = remaining.remove(at: chosenIdx)
            if let ak = winner.normalizedArtistKey {
                countByArtist[ak, default: 0] += 1
            }
            if let winnerTags = quotaTagKeysByUniqueKey[winner.uniqueKey] {
                for tk in winnerTags {
                    countByTag[tk, default: 0] += 1
                }
            }
            selected.append(winner)
        }

        return selected
    }

    // MARK: - 5. 128-bit 双向梯度视觉感知哈希终极去重（同图跨帖择优留最高清）与缩略图静默预热

    private func finalizeWithVisualDedupAndPrewarm(
        rankedCandidates: [RecommendationCandidate],
        ownership: LocalLibraryOwnershipIndex,
        feedback: RecommendationFeedbackStore,
        prewarmThumbnails: Bool,
        maxPerTag: Int = 2,
        targetCount: Int
    ) async -> FinalizedRecommendationBatch {
        guard !rankedCandidates.isEmpty else {
            return FinalizedRecommendationBatch(candidates: [], visualAnchorsByKey: [:])
        }

        // 1. 加载本地图库已拥有壁纸的视觉感知签名集合 + 近期已推荐曝光壁纸的视觉签名
        let libraryAnchors = await DuplicateDetectionService.shared.collectLibraryVisualAnchors(
            for: ownership.localFileRefsForVisualCheck
        )
        let exposedAnchors = feedback.recentExposedVisualRecords.map(\.anchor)

        // 2. 有界并发（滑动窗口上限 6）拉取候选缩略图预热缓存，并通过独立串行 Vision 队列异步计算画风排斥距离（零阻塞 Swift 协作式线程池）
        let now = Date()
        let activeVisualPrototypes: [DislikeSteeringEngine.ResolvedVisualPrototype] = feedback.negativeVisualPrototypes.compactMap { proto in
            let strength = proto.effectiveStrength(at: now)
            guard strength >= 0.08 else { return nil }
            let printObs = proto.featurePrintArchive.flatMap { DislikeSteeringEngine.unarchiveFeaturePrint(from: $0) }
            return DislikeSteeringEngine.ResolvedVisualPrototype(proto: proto, print: printObs, strength: strength)
        }

        let inspectSlice = Array(rankedCandidates.prefix(max(targetCount * 2 + 2, 36)))
        let maxVisualConcurrency = 6
        let computedVisuals: [(String, DuplicateDetectionService.VisualDedupAnchor?, Double)] = await withTaskGroup(
            of: (String, DuplicateDetectionService.VisualDedupAnchor?, Double).self
        ) { group in
            var nextIndex = 0
            let initialBatch = min(maxVisualConcurrency, inspectSlice.count)

            func enqueueCandidate(_ cand: RecommendationCandidate) {
                group.addTask {
                    guard prewarmThumbnails, !Task.isCancelled else { return (cand.uniqueKey, nil, 0.0) }
                    guard let nsImg = await ThumbnailCache.shared.remotePreviewImage(
                        primaryURL: cand.previewImageUrl,
                        fallbackURL: cand.fallbackPreviewUrl,
                        referer: cand.refererUrl,
                        maxPixel: 720
                    ), let cgImg = nsImg.cgImage(forProposedRect: nil, context: nil, hints: nil),
                       let sig = DuplicateDetectionService.computePerceptualSignature(from: cgImg) else {
                        return (cand.uniqueKey, nil, 0.0)
                    }
                    let decodedRatio = Double(cgImg.width) / Double(max(1, cgImg.height))
                    let visualPenalty = activeVisualPrototypes.isEmpty
                        ? 0.0
                        : await DislikeSteeringEngine.computeVisualStylePrototypePenaltyAsync(
                            for: cgImg,
                            resolvedPrototypes: activeVisualPrototypes
                        )
                    return (cand.uniqueKey, DuplicateDetectionService.VisualDedupAnchor(signature: sig, aspectRatio: decodedRatio), visualPenalty)
                }
            }

            while nextIndex < initialBatch {
                enqueueCandidate(inspectSlice[nextIndex])
                nextIndex += 1
            }

            var dictList: [(String, DuplicateDetectionService.VisualDedupAnchor?, Double)] = []
            dictList.reserveCapacity(inspectSlice.count)
            for await triple in group {
                dictList.append(triple)
                if nextIndex < inspectSlice.count {
                    enqueueCandidate(inspectSlice[nextIndex])
                    nextIndex += 1
                }
            }
            return dictList
        }

        var anchorByKey: [String: DuplicateDetectionService.VisualDedupAnchor] = [:]
        var visualPenaltyByKey: [String: Double] = [:]
        for (k, maybeAnchor, vPen) in computedVisuals {
            if let anchor = maybeAnchor {
                anchorByKey[k] = anchor
            }
            if vPen > 0.05 {
                visualPenaltyByKey[k] = vPen
            }
        }

        // 若存在活跃排斥画风原型，按扣减纯视觉画风惩罚后的净得分对候选二次重排（使同款讨厌画风自动退至队尾淘汰）
        let refinedSlice: [RecommendationCandidate]
        if visualPenaltyByKey.isEmpty {
            refinedSlice = inspectSlice
        } else {
            refinedSlice = inspectSlice
                .map { item -> RecommendationCandidate in
                    var copy = item
                    if let pen = visualPenaltyByKey[item.uniqueKey] {
                        copy.score = max(1.0, copy.score - pen)
                    }
                    return copy
                }
                .sorted { $0.score > $1.score }
        }

        // 3. 顺序执行视觉级三重查重（对比本地图库 -> 对比已推荐历史 -> 对比本批已入选同图择优替换）并守护单标签上限不变式
        var accepted: [RecommendationCandidate] = []
        var acceptedAnchors: [DuplicateDetectionService.VisualDedupAnchor?] = []
        var acceptedTagCounts: [String: Int] = [:]

        func wouldExceedTagQuota(_ tagKeys: Set<String>, subtracting removedKeys: Set<String> = []) -> Bool {
            guard maxPerTag > 0 else { return false }
            for tk in tagKeys {
                let base = acceptedTagCounts[tk] ?? 0
                let effective = removedKeys.contains(tk) ? max(0, base - 1) : base
                if effective >= maxPerTag {
                    return true
                }
            }
            return false
        }

        for cand in refinedSlice {
            let candTagKeys = Self.extractQuotaTagKeys(for: cand)

            if let anchor = anchorByKey[cand.uniqueKey] {
                // (a) 与本地图库任意存量壁纸视觉相同 -> 本地已拥有，直接过滤
                let matchesOwnedLocal = libraryAnchors.contains { lib in
                    DuplicateDetectionService.isVisuallyDuplicateImage(
                        anchor.signature, aspectRatioA: anchor.aspectRatio,
                        lib.signature, aspectRatioB: lib.aspectRatio
                    )
                }
                if matchesOwnedLocal { continue }

                // (b) 与之前批次已推荐展示过的壁纸视觉相同 -> 跨站重发副本，直接过滤
                let matchesExposedHistory = exposedAnchors.contains { hist in
                    DuplicateDetectionService.isVisuallyDuplicateImage(
                        anchor.signature, aspectRatioA: anchor.aspectRatio,
                        hist.signature, aspectRatioB: hist.aspectRatio
                    )
                }
                if matchesExposedHistory { continue }

                // (c) 与本批次已入选的某张候选壁纸视觉相同（如 Konachan 不同人上传的 4K vs 5K+ 双胞胎帖）-> 原地保留分辨率更高者！
                if let dupIdx = acceptedAnchors.firstIndex(where: { existing in
                    guard let existing else { return false }
                    return DuplicateDetectionService.isVisuallyDuplicateImage(
                        anchor.signature, aspectRatioA: anchor.aspectRatio,
                        existing.signature, aspectRatioB: existing.aspectRatio
                    )
                }) {
                    let oldPixels = accepted[dupIdx].pixelWidth * accepted[dupIdx].pixelHeight
                    let newPixels = cand.pixelWidth * cand.pixelHeight
                    let oldTagKeys = Self.extractQuotaTagKeys(for: accepted[dupIdx])
                    if newPixels > oldPixels && !wouldExceedTagQuota(candTagKeys, subtracting: oldTagKeys) {
                        for tk in oldTagKeys {
                            acceptedTagCounts[tk] = max(0, (acceptedTagCounts[tk] ?? 1) - 1)
                        }
                        for tk in candTagKeys {
                            acceptedTagCounts[tk, default: 0] += 1
                        }
                        accepted[dupIdx] = cand
                        acceptedAnchors[dupIdx] = anchor
                    }
                    continue
                }

                if accepted.count < targetCount && !wouldExceedTagQuota(candTagKeys) {
                    accepted.append(cand)
                    acceptedAnchors.append(anchor)
                    for tk in candTagKeys {
                        acceptedTagCounts[tk, default: 0] += 1
                    }
                }
            } else {
                // 离线或缩略图暂不可达时保留已通过元数据去重的候选
                if accepted.count < targetCount && !wouldExceedTagQuota(candTagKeys) {
                    accepted.append(cand)
                    acceptedAnchors.append(nil)
                    for tk in candTagKeys {
                        acceptedTagCounts[tk, default: 0] += 1
                    }
                }
            }
        }

        var finalAnchorsMap: [String: DuplicateDetectionService.VisualDedupAnchor] = [:]
        for item in accepted {
            if let a = anchorByKey[item.uniqueKey] {
                finalAnchorsMap[item.uniqueKey] = a
            }
        }
        return FinalizedRecommendationBatch(candidates: accepted, visualAnchorsByKey: finalAnchorsMap)
    }

    // MARK: - 同源 URL 与 MD5 规范化提取纯函数

    public static func extract32HexMD5(from rawText: String) -> String? {
        let pattern = #"(?:^|[^0-9a-fA-F])([0-9a-fA-F]{32})(?:[^0-9a-fA-F]|$)"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: rawText, range: NSRange(rawText.startIndex..., in: rawText)),
              let range = Range(match.range(at: 1), in: rawText) else {
            return nil
        }
        return String(rawText[range]).lowercased()
    }

    public static func normalizeCanonicalSourceKey(_ rawSource: String) -> String? {
        let trimmed = rawSource.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if let pxId = PlatformMetadataFetcher.extractPixivIdFromSourceURL(trimmed) {
            return "pixiv:\(pxId)"
        }
        // X / Twitter 推文 ID 归一
        if (trimmed.contains("twitter.com") || trimmed.contains("x.com")),
           let regex = try? NSRegularExpression(pattern: #"status/(\d{8,24})"#, options: .caseInsensitive),
           let m = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
           let r = Range(m.range(at: 1), in: trimmed) {
            return "twitter_status:\(trimmed[r])"
        }
        // Nico Seiga 静画 ID 归一
        if trimmed.contains("nicovideo.jp"),
           let regex = try? NSRegularExpression(pattern: #"(im\d{5,14})"#, options: .caseInsensitive),
           let m = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
           let r = Range(m.range(at: 1), in: trimmed) {
            return "seiga:\(trimmed[r].lowercased())"
        }
        if var comps = URLComponents(string: trimmed),
           let host = comps.host?.lowercased() {
            comps.scheme = "https"
            comps.query = nil
            comps.fragment = nil
            let cleanPath = comps.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
            if !cleanPath.isEmpty {
                return "\(host)/\(cleanPath)"
            }
        }
        return nil
    }
}

// MARK: - 辅助扩展

private extension String {
    var nonEmpty: String? {
        isEmpty ? nil : self
    }
}

private extension AnimeTagKnowledgeBase {
    static func CompressedCopyrightTranslationIfExact(_ normalizedKey: String) -> String? {
        AnimeTagCompressedLexicon.copyrights[normalizedKey]
    }

    static func CompressedCharacterTranslationIfExact(_ normalizedKey: String) -> String? {
        AnimeTagCompressedLexicon.characters[normalizedKey]
    }
}
