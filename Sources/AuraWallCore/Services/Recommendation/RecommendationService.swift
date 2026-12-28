import Foundation

// MARK: - 本地图库已拥有壁纸 O(1) 去重指纹快照

public struct LocalLibraryOwnershipIndex: Sendable {
    public let ownedPlatformArtworkKeys: Set<String>
    public let ownedPixivIds: Set<String>
    public let ownedWallhavenIds: Set<String>
    public let ownedOriginalURLs: Set<String>

    public init(wallpapers: [WallpaperItem]) {
        var platformKeys = Set<String>()
        var pixivIds = Set<String>()
        var wallhavenIds = Set<String>()
        var urls = Set<String>()

        for wp in wallpapers {
            if let artId = wp.artworkId?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
               !artId.isEmpty {
                platformKeys.insert("\(wp.sourcePlatform.rawValue):\(artId)")
                if wp.sourcePlatform == .pixiv || artId.allSatisfy(\.isNumber) {
                    if wp.sourcePlatform == .pixiv {
                        pixivIds.insert(artId)
                    }
                }
                if wp.sourcePlatform == .wallhaven {
                    wallhavenIds.insert(artId)
                }
            }
            if let page = wp.sourcePageUrl,
               let pxId = PlatformMetadataFetcher.extractPixivIdFromSourceURL(page) {
                pixivIds.insert(pxId)
                platformKeys.insert("pixiv:\(pxId)")
            }
            if let inferredPx = StorageService.inferPixivMetadataFromFilename(wp.localFileName) {
                pixivIds.insert(inferredPx.artworkId)
                platformKeys.insert("pixiv:\(inferredPx.artworkId)")
            }
            if let origURL = wp.originalImageUrl?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
               !origURL.isEmpty {
                urls.insert(origURL)
            }
        }

        self.ownedPlatformArtworkKeys = platformKeys
        self.ownedPixivIds = pixivIds
        self.ownedWallhavenIds = wallhavenIds
        self.ownedOriginalURLs = urls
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
        let origLower = candidate.originalImageUrl.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !origLower.isEmpty && ownedOriginalURLs.contains(origLower) {
            return true
        }
        return false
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

    private init() {}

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

    public func generateDailyDigest(
        profile: UserTasteProfile,
        ownership: LocalLibraryOwnershipIndex,
        feedback: RecommendationFeedbackStore,
        auth: SiteAuthBundle,
        filterAI: Bool,
        strictScreenAspect: Bool,
        targetCount: Int = 18,
        pageOffset: Int = 0
    ) async -> [RecommendationCandidate] {
        let rawPool = await recallMultiChannelCandidates(
            profile: profile,
            auth: auth,
            pageOffset: pageOffset,
            includeSerendipity: true
        )

        return Self.filterScoreAndDiversify(
            candidates: rawPool,
            profile: profile,
            ownership: ownership,
            feedback: feedback,
            filterAI: filterAI,
            strictScreenAspect: strictScreenAspect,
            excludeRecentDailyExposures: pageOffset == 0,
            maxPerArtist: 2,
            maxResults: targetCount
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
        page: Int = 1,
        targetCount: Int = 28
    ) async -> [RecommendationCandidate] {
        let rawPool = await recallMultiChannelCandidates(
            profile: profile,
            auth: auth,
            focusedClusterId: focusedClusterId,
            pageOffset: max(0, page - 1),
            includeSerendipity: focusedClusterId == nil
        )

        return Self.filterScoreAndDiversify(
            candidates: rawPool,
            profile: profile,
            ownership: ownership,
            feedback: feedback,
            filterAI: filterAI,
            strictScreenAspect: strictScreenAspect,
            excludeRecentDailyExposures: false,
            maxPerArtist: 3,
            maxResults: targetCount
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
        targetCount: Int = 24
    ) async -> [RecommendationCandidate] {
        var gathered: [RecommendationCandidate] = []

        // 1. 若有 Pixiv 作品 ID 且已配置 Pixiv Cookie -> 优先调用官方协同相似推荐 + 同画师其他佳作
        if let pxId = seed.resolvedPixivId, auth.pixivCookieHeader != nil {
            let pxCollab = await fetchPixivCollaborativeSimilar(
                seedIllustId: pxId,
                seedTitle: seed.title,
                seedHex: seed.primaryHex,
                auth: auth,
                limit: 20,
                isDirectSeedMode: true
            )
            gathered.append(contentsOf: pxCollab)

            if let uid = seed.authorId, uid.allSatisfy(\.isNumber), !uid.isEmpty {
                let artistWorks = await fetchPixivArtistWorks(
                    authorId: uid,
                    authorName: seed.authorName ?? "同画师",
                    auth: auth,
                    limit: 8
                )
                gathered.append(contentsOf: artistWorks)
            }
        }

        // 2. 若是 Wallhaven 作品 -> 调用官方 like:<id> 视觉风格相似搜索
        if seed.platform == .wallhaven,
           let whId = seed.artworkId?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !whId.isEmpty {
            let whSimilar = await fetchWallhavenSimilar(
                wallhavenId: whId,
                seedTitle: seed.title,
                styleHint: seed.styleCategory,
                auth: auth
            )
            gathered.append(contentsOf: whSimilar)
        }

        // 3. 提取种子图的核心角色/IP/画风标签，跨源向 Danbooru + Konachan + Wallhaven 补充同风格作品
        let sortedSeedTags = seed.tags
            .filter { AnimeTagKnowledgeBase.structuralGenericPenaltyFactor(for: $0.name) > 0.3 }
            .sorted {
                UserTasteProfileBuilder.sourceConfidenceWeight(for: $0.source) >
                UserTasteProfileBuilder.sourceConfidenceWeight(for: $1.source)
            }

        let topBooruTags = sortedSeedTags
            .compactMap { entry -> (display: String, booru: String)? in
                guard let b = AnimeTagKnowledgeBase.reverseCanonicalBooruTag(for: entry.name) else { return nil }
                return (entry.name, b)
            }

        if seed.styleCategory == .anime || !topBooruTags.isEmpty {
            for pair in topBooruTags.prefix(2) {
                let reason = RecommendationReason(
                    kind: .similarToSeed,
                    badgeText: "相似元素 · #\(pair.display)",
                    detailText: "与《\(seed.title)》共享核心特征 #\(pair.display)",
                    anchorTag: pair.display
                )
                let dan = await fetchDanbooruByTag(
                    booruTag: pair.booru,
                    displayTag: pair.display,
                    reason: reason,
                    primaryHexHint: seed.primaryHex,
                    clusterId: nil,
                    page: 1,
                    auth: auth
                )
                gathered.append(contentsOf: dan)

                let kona = await fetchKonachanByTag(
                    booruTag: pair.booru,
                    displayTag: pair.display,
                    reason: reason,
                    primaryHexHint: seed.primaryHex,
                    clusterId: nil,
                    page: 1,
                    auth: auth
                )
                gathered.append(contentsOf: kona)
            }
        }

        // 4. Wallhaven 同题材 + 同主色调氛围检索保底（确保纯本地无出处风景/插画也一定能召回丰富相似图）
        let whKeyword = sortedSeedTags.compactMap { AnimeTagKnowledgeBase.reverseWallhavenQueryTerm(for: $0.name) }.first
        let whColor = Self.closestWallhavenColorHex(to: seed.standardColor)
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
            reason: whFallbackReason,
            clusterId: nil,
            page: 1,
            auth: auth
        )
        gathered.append(contentsOf: whMood)

        return Self.filterScoreAndDiversify(
            candidates: gathered,
            profile: profile,
            ownership: ownership,
            feedback: feedback,
            filterAI: filterAI,
            strictScreenAspect: strictScreenAspect,
            excludeRecentDailyExposures: false,
            maxPerArtist: 4,
            maxResults: targetCount
        )
    }

    // MARK: - 多通道并发联邦召回调度器

    private func recallMultiChannelCandidates(
        profile: UserTasteProfile,
        auth: SiteAuthBundle,
        focusedClusterId: String? = nil,
        pageOffset: Int = 0,
        includeSerendipity: Bool = true
    ) async -> [RecommendationCandidate] {
        let activeClusters: [TasteInterestCluster] = {
            if let focusId = focusedClusterId,
               let matched = profile.clusters.first(where: { $0.id == focusId }) {
                return [matched]
            }
            return Array(profile.clusters.prefix(3))
        }()

        let hasPixivAuth = (auth.pixivCookieHeader != nil)
        let page = pageOffset + 1

        return await withTaskGroup(of: [RecommendationCandidate].self) { group in
            // 通道 A：单图协同过滤同画风裂变（Pixiv Recommend / Wallhaven like:）
            if focusedClusterId == nil || focusedClusterId == "collab_style" {
                let pixivSeeds = profile.seedAnchors.filter { $0.platform == .pixiv }
                if hasPixivAuth, !pixivSeeds.isEmpty {
                    let startIdx = (pageOffset * 2) % max(1, pixivSeeds.count)
                    let rotatedSeeds = Array((pixivSeeds + pixivSeeds).dropFirst(startIdx).prefix(2))
                    for seed in rotatedSeeds {
                        group.addTask {
                            await self.fetchPixivCollaborativeSimilar(
                                seedIllustId: seed.artworkId,
                                seedTitle: seed.title,
                                seedHex: seed.primaryHex,
                                auth: auth,
                                limit: 16,
                                isDirectSeedMode: false
                            )
                        }
                    }
                }

                let whSeeds = profile.seedAnchors.filter { $0.platform == .wallhaven }
                if let whSeed = whSeeds.dropFirst(pageOffset % max(1, whSeeds.count)).first {
                    group.addTask {
                        await self.fetchWallhavenSimilar(
                            wallhavenId: whSeed.artworkId,
                            seedTitle: whSeed.title,
                            styleHint: whSeed.styleCategory,
                            auth: auth
                        )
                    }
                }
            }

            // 通道 B：喜爱画师未入库新作追踪（Pixiv 画师主页 / Danbooru 画师 Tag）
            if focusedClusterId == nil || focusedClusterId == "fav_artists" {
                for artist in profile.topArtists.prefix(2) {
                    if hasPixivAuth, artist.platform == .pixiv,
                       let uid = artist.authorId, uid.allSatisfy(\.isNumber), !uid.isEmpty {
                        group.addTask {
                            await self.fetchPixivArtistWorks(
                                authorId: uid,
                                authorName: artist.authorName,
                                auth: auth,
                                limit: 8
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
                                reason: reason,
                                primaryHexHint: "#313D5A",
                                clusterId: "fav_artists",
                                page: page,
                                auth: auth
                            )
                        }
                    }
                }
            }

            // 通道 C & D：按独立审美兴趣子簇分发（二次元走 Danbooru + Konachan + Wallhaven Anime；通用题材走 Wallhaven 4K）
            for cluster in activeClusters {
                let firstTag = cluster.coreTags.first
                let booruTag = firstTag?.booruQueryTag
                let whTerm = firstTag?.wallhavenQueryTerm
                let tagLabel = firstTag?.displayName ?? cluster.styleCategory.rawValue

                let isCharacterOrIP = (firstTag?.dominantSource == .character || firstTag?.dominantSource == .copyright)
                let clusterReason = RecommendationReason(
                    kind: isCharacterOrIP ? .characterOrIP : .aestheticCluster,
                    badgeText: isCharacterOrIP ? "挚爱角色/IP · #\(tagLabel)" : "同频审美 · \(cluster.title)",
                    detailText: "契合你偏好的「\(cluster.title)」与\(cluster.dominantColor.displayName)调特征",
                    anchorTag: firstTag?.displayName
                )

                if cluster.styleCategory == .anime || isCharacterOrIP {
                    if let bt = booruTag {
                        group.addTask {
                            await self.fetchDanbooruByTag(
                                booruTag: bt,
                                displayTag: tagLabel,
                                reason: clusterReason,
                                primaryHexHint: cluster.dominantHex,
                                clusterId: cluster.id,
                                page: page,
                                auth: auth
                            )
                        }
                        group.addTask {
                            await self.fetchKonachanByTag(
                                booruTag: bt,
                                displayTag: tagLabel,
                                reason: clusterReason,
                                primaryHexHint: cluster.dominantHex,
                                clusterId: cluster.id,
                                page: page,
                                auth: auth
                            )
                        }
                    }
                }

                // Wallhaven 高清宽屏检索（同时覆盖二次元 categories=010 与自然风景/星空/赛博 categories=100）
                let colorParam = Self.closestWallhavenColorHex(to: cluster.dominantColor)
                group.addTask {
                    await self.fetchWallhavenByQuery(
                        keyword: whTerm,
                        style: cluster.styleCategory,
                        colorHexParam: pageOffset % 2 == 0 ? colorParam : nil,
                        targetAspects: profile.targetAspectCategories,
                        reason: clusterReason,
                        clusterId: cluster.id,
                        page: page,
                        auth: auth
                    )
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

    /// 1A. Pixiv 官方单图协同相似推荐接口 (/ajax/illust/{id}/recommend/init)
    private func fetchPixivCollaborativeSimilar(
        seedIllustId: String,
        seedTitle: String,
        seedHex: String,
        auth: SiteAuthBundle,
        limit: Int,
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

        return Self.parsePixivIllustSummaries(
            fromRecommendJSON: data,
            reason: reason,
            primaryHexHint: seedHex,
            clusterId: "collab_style"
        )
    }

    /// 1B. Pixiv 喜爱画师未入库作品直拉 (/ajax/user/{uid}/profile/all + /profile/illusts)
    private func fetchPixivArtistWorks(
        authorId: String,
        authorName: String,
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

        // 按数字 ID 降序取该画师最新发布的插画 ID
        let sortedIds = illustDict.keys
            .filter { $0.allSatisfy(\.isNumber) }
            .sorted { (Int64($0) ?? 0) > (Int64($1) ?? 0) }
            .prefix(max(4, min(14, limit)))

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

    /// 2. Danbooru 角色 / 作品 IP / 视觉标签高赞直搜 (严格遵守匿名 2-tag 限制)
    private func fetchDanbooruByTag(
        booruTag: String,
        displayTag: String,
        reason: RecommendationReason,
        primaryHexHint: String,
        clusterId: String?,
        page: Int,
        auth: SiteAuthBundle
    ) async -> [RecommendationCandidate] {
        let cleanTag = booruTag.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTag.isEmpty, !cleanTag.contains(" ") else { return [] }

        // 匿名限制最多 2 个 tag：使用 "<tag> order:favcount"，在客户端执行 rating=="g"/"s" 与横竖比例过滤
        let rawTags = "\(cleanTag) order:favcount"
        var comps = URLComponents(string: "https://danbooru.donmai.us/posts.json")
        comps?.queryItems = [
            URLQueryItem(name: "tags", value: rawTags),
            URLQueryItem(name: "limit", value: "28"),
            URLQueryItem(name: "page", value: String(max(1, page)))
        ]
        guard let url = comps?.url else { return [] }

        await waitPoliteSlot(forDomain: "donmai.us")
        var req = URLRequest(url: url)
        req.timeoutInterval = 12.0
        auth.applyDanbooruHeaders(to: &req)

        struct DanPost: Decodable {
            let id: Int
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

        var results: [RecommendationCandidate] = []
        let allowedExts: Set<String> = ["jpg", "jpeg", "png", "webp"]

        for post in posts {
            // 安全合规门控：默认仅接纳 General ("g") 与 Sensitive-Safe ("s" 轻度常规插画)，严格剔除 Questionable/Explicit 与动图视频
            let rating = (post.rating ?? "").lowercased()
            guard rating == "g" || rating == "s" else { continue }
            if let ext = post.file_ext?.lowercased(), !allowedExts.contains(ext) {
                continue
            }
            guard let w = post.image_width, let h = post.image_height, w >= 1400, h >= 900 else {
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

            let postIdStr = String(post.id)
            results.append(
                RecommendationCandidate(
                    uniqueKey: "danbooru:\(postIdStr)",
                    platform: .web,
                    siteBadge: "Danbooru",
                    artworkId: postIdStr,
                    upstreamPixivId: upstreamPx,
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
                    popularityCount: max(post.fav_count ?? 0, post.score ?? 0),
                    isAIGenerated: isAI,
                    reason: reason,
                    matchedClusterId: clusterId
                )
            )
        }
        return results
    }

    /// 3. Konachan 宽屏二次元桌面壁纸直搜 (原生专注 16:9 / 21:9 高清桌面横图)
    private func fetchKonachanByTag(
        booruTag: String,
        displayTag: String,
        reason: RecommendationReason,
        primaryHexHint: String,
        clusterId: String?,
        page: Int,
        auth: SiteAuthBundle
    ) async -> [RecommendationCandidate] {
        let cleanTag = booruTag.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTag.isEmpty else { return [] }

        var comps = URLComponents(string: "https://konachan.com/post.json")
        comps?.queryItems = [
            URLQueryItem(name: "limit", value: "22"),
            URLQueryItem(name: "page", value: String(max(1, page))),
            URLQueryItem(name: "tags", value: "order:score rating:safe \(cleanTag)")
        ]
        guard let url = comps?.url else { return [] }

        await waitPoliteSlot(forDomain: "konachan.com")
        var req = URLRequest(url: url)
        req.timeoutInterval = 12.0
        auth.applyMoebooruHeaders(to: &req, host: "konachan.com")

        struct KonaPost: Decodable {
            let id: Int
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

        var results: [RecommendationCandidate] = []
        for post in posts {
            guard (post.rating ?? "s").lowercased() == "s" else { continue }
            guard let w = post.width, let h = post.height, w >= 1600, h >= 900 else { continue }
            guard let origURL = post.file_url,
                  let prevURL = post.sample_url ?? post.preview_url ?? post.file_url else {
                continue
            }

            let rawTokens = (post.tags ?? "").split(separator: " ").map(String.init)
            let lowerSet = Set(rawTokens.map { $0.lowercased() })
            let isAI = lowerSet.contains("ai-generated") || lowerSet.contains("ai_generated")

            var friendlyTags: [String] = []
            for tok in rawTokens {
                let lower = tok.lowercased()
                if let spec = AnimeTagKnowledgeBase.curatedGeneralTags[lower],
                   !friendlyTags.contains(spec.chineseName) {
                    friendlyTags.append(spec.chineseName)
                } else if let cop = AnimeTagKnowledgeBase.CompressedCopyrightTranslationIfExact(lower),
                          !friendlyTags.contains(cop) {
                    friendlyTags.append(cop)
                }
                if friendlyTags.count >= 6 { break }
            }
            if friendlyTags.isEmpty {
                friendlyTags = rawTokens.prefix(5).map { $0.replacingOccurrences(of: "_", with: " ") }
            }

            let titleText = friendlyTags.prefix(2).joined(separator: " · ")
            let upstreamPx = post.source.flatMap { PlatformMetadataFetcher.extractPixivIdFromSourceURL($0) }
            let postIdStr = String(post.id)

            results.append(
                RecommendationCandidate(
                    uniqueKey: "konachan:\(postIdStr)",
                    platform: .konachan,
                    siteBadge: "Konachan",
                    artworkId: postIdStr,
                    upstreamPixivId: upstreamPx,
                    title: titleText.isEmpty ? "\(displayTag) (#\(postIdStr))" : titleText,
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
                    popularityCount: (post.score ?? 0) * 15,
                    isAIGenerated: isAI,
                    reason: reason,
                    matchedClusterId: clusterId
                )
            )
        }
        return results
    }

    /// 4A. Wallhaven `like:<id>` 官方视觉风格相似检索
    private func fetchWallhavenSimilar(
        wallhavenId: String,
        seedTitle: String,
        styleHint: WallpaperStyleCategory,
        auth: SiteAuthBundle
    ) async -> [RecommendationCandidate] {
        var comps = URLComponents(string: "https://wallhaven.cc/api/v1/search")
        comps?.queryItems = [
            URLQueryItem(name: "q", value: "like:\(wallhavenId)"),
            URLQueryItem(name: "purity", value: "100"),
            URLQueryItem(name: "page", value: "1")
        ]
        guard let url = comps?.url else { return [] }

        let shortSeed = seedTitle.count > 12 ? String(seedTitle.prefix(12)) + "…" : seedTitle
        let reason = RecommendationReason(
            kind: .collaborativeStyle,
            badgeText: "相似视觉风格 · 源自《\(shortSeed)》",
            detailText: "基于《\(seedTitle)》的构图与色彩特征检索的同风格高清壁纸"
        )
        return await executeWallhavenSearch(url: url, styleHint: styleHint, reason: reason, clusterId: "collab_style", auth: auth)
    }

    /// 4B. Wallhaven 主题 + 色调 + 屏幕比例精准检索
    private func fetchWallhavenByQuery(
        keyword: String?,
        style: WallpaperStyleCategory,
        colorHexParam: String?,
        targetAspects: Set<AspectCategory>,
        reason: RecommendationReason,
        clusterId: String?,
        page: Int,
        auth: SiteAuthBundle
    ) async -> [RecommendationCandidate] {
        var comps = URLComponents(string: "https://wallhaven.cc/api/v1/search")
        let categoryBits = (style == .anime) ? "010" : "100"
        let ratioParam: String = {
            if targetAspects == [.ultrawide] { return "21x9,32x9" }
            if targetAspects == [.portrait] { return "9x16,10x16" }
            if targetAspects.contains(.ultrawide) { return "16x9,16x10,21x9" }
            return "16x9,16x10"
        }()

        var items: [URLQueryItem] = [
            URLQueryItem(name: "categories", value: categoryBits),
            URLQueryItem(name: "purity", value: "100"),
            URLQueryItem(name: "ratios", value: ratioParam),
            URLQueryItem(name: "atleast", value: "1920x1080"),
            URLQueryItem(name: "sorting", value: "favorites"),
            URLQueryItem(name: "page", value: String(max(1, page)))
        ]
        if let kw = keyword?.trimmingCharacters(in: .whitespacesAndNewlines), !kw.isEmpty {
            items.append(URLQueryItem(name: "q", value: kw))
        }
        if let c = colorHexParam, !c.isEmpty {
            items.append(URLQueryItem(name: "colors", value: c))
        }
        comps?.queryItems = items
        guard let url = comps?.url else { return [] }

        return await executeWallhavenSearch(url: url, styleHint: style, reason: reason, clusterId: clusterId, auth: auth)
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
            auth: auth
        )
        return Array(list.prefix(6))
    }

    private func executeWallhavenSearch(
        url: URL,
        styleHint: WallpaperStyleCategory,
        reason: RecommendationReason,
        clusterId: String?,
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

        var results: [RecommendationCandidate] = []
        for item in items {
            guard let origURL = item.path,
                  let w = item.dimension_x,
                  let h = item.dimension_y else { continue }
            let prev = item.thumbs?.large ?? item.thumbs?.original ?? item.thumbs?.small ?? origURL
            let hexHint = item.colors?.first ?? "#273347"
            let resolvedStyle: WallpaperStyleCategory = (item.category?.lowercased() == "anime") ? .anime : styleHint
            let resLabel = ResolutionTier.classify(width: w, height: h).rawValue

            results.append(
                RecommendationCandidate(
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
                    popularityCount: (item.favorites ?? 0) * 12,
                    isAIGenerated: false,
                    reason: reason,
                    matchedClusterId: clusterId
                )
            )
        }
        return results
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
        clusterId: String?
    ) -> [RecommendationCandidate] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (root["error"] as? Bool) == false,
              let body = root["body"] as? [String: Any],
              let illusts = body["illusts"] as? [[String: Any]] else {
            return []
        }
        return extractPixivCandidatesFromDicts(
            illusts,
            fallbackAuthorName: nil,
            fallbackAuthorId: nil,
            reason: reason,
            primaryHexHint: primaryHexHint,
            clusterId: clusterId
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

    private static func extractPixivCandidatesFromDicts(
        _ dicts: [[String: Any]],
        fallbackAuthorName: String?,
        fallbackAuthorId: String?,
        reason: RecommendationReason,
        primaryHexHint: String,
        clusterId: String?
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

            guard let w = flexibleInt(dict["width"]),
                  let h = flexibleInt(dict["height"]),
                  w >= 1200, h >= 800 else { continue }

            let title = (dict["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "Pixiv #\(illustId)"
            let rawTags = (dict["tags"] as? [String]) ?? []

            // 过滤漫画、四格及多图涂鸦合集（ログ）
            let hasNoiseMarker = rejectedTagSubstrings.contains { marker in
                title.contains(marker) || rawTags.contains(where: { $0.contains(marker) })
            }
            if hasNoiseMarker { continue }

            guard let thumbURL = (dict["url"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !thumbURL.isEmpty else { continue }

            let upgradedPreview = upgradePixivMasterPreviewURL(from: thumbURL)
            let authorName = ((dict["userName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? fallbackAuthorName
            let authorId = flexibleString(dict["userId"]) ?? fallbackAuthorId
            let aiType = flexibleInt(dict["aiType"]) ?? 0
            let isAI = (aiType == 2) || rawTags.contains(where: { $0.lowercased().contains("ai生成") || $0.lowercased() == "aiイラスト" })

            let cleanTags = rawTags
                .filter { $0.range(of: #"\d+users入り$"#, options: .regularExpression) == nil && $0 != "R-18" }
                .prefix(8)
                .map { $0 }

            let pageUrl = "https://www.pixiv.net/artworks/\(illustId)"
            output.append(
                RecommendationCandidate(
                    uniqueKey: "pixiv:\(illustId)",
                    platform: .pixiv,
                    siteBadge: "Pixiv",
                    artworkId: illustId,
                    upstreamPixivId: illustId,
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
                    styleHint: .anime,
                    popularityCount: 1500,
                    isAIGenerated: isAI,
                    reason: reason,
                    matchedClusterId: clusterId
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

    // MARK: - 4. 纯函数：端侧硬门控、三重去重、多目标融合打分与 MMR 多样性打散

    public static func filterScoreAndDiversify(
        candidates: [RecommendationCandidate],
        profile: UserTasteProfile,
        ownership: LocalLibraryOwnershipIndex,
        feedback: RecommendationFeedbackStore,
        filterAI: Bool,
        strictScreenAspect: Bool,
        excludeRecentDailyExposures: Bool,
        maxPerArtist: Int = 2,
        maxResults: Int = 18
    ) -> [RecommendationCandidate] {
        var seenUniqueKeys = Set<String>()
        var seenUpstreamPixivIds = Set<String>()
        var scoredPool: [RecommendationCandidate] = []

        let preferredTagWeights: [String: Double] = {
            var dict: [String: Double] = [:]
            for t in (profile.topCharactersAndIPs + profile.topAestheticTags) {
                dict[t.displayName.lowercased()] = t.weight
                if let b = t.booruQueryTag { dict[b.lowercased()] = t.weight }
                if let w = t.wallhavenQueryTerm { dict[w.lowercased()] = t.weight }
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

            // 2. 极端异常长宽比硬剔除（杜绝长条漫或横幅广告条）
            let ratio = item.aspectRatioValue
            if ratio < 0.48 || ratio > 3.80 {
                continue
            }

            // 3. 严格屏幕比例适配开关
            if strictScreenAspect && !profile.targetAspectCategories.isEmpty {
                let matchesTarget: Bool = {
                    if profile.targetAspectCategories.contains(item.aspectCategory) {
                        return true
                    }
                    // 超宽屏与标准横屏之间在非单一竖屏下允许柔和兼容，但开启严格开关时排除竖图上横屏
                    if !profile.targetAspectCategories.contains(.portrait) && item.aspectCategory == .portrait {
                        return false
                    }
                    return profile.targetAspectCategories.contains(item.aspectCategory)
                }()
                if !matchesTarget { continue }
            }

            // 4. 本地图库已拥有壁纸 & 跨站同源 Pixiv ID 去重
            if ownership.alreadyOwns(item) {
                continue
            }
            let normKey = item.uniqueKey.lowercased()
            if !seenUniqueKeys.insert(normKey).inserted {
                continue
            }
            if let upPx = item.upstreamPixivId?.lowercased(), !upPx.isEmpty {
                if !seenUpstreamPixivIds.insert(upPx).inserted {
                    continue
                }
            }

            // 5. 负反馈硬屏蔽（已点不感兴趣的单图、已屏蔽的画师）
            if feedback.dismissedCandidateKeys.contains(item.uniqueKey) {
                continue
            }
            if excludeRecentDailyExposures && feedback.recentDailyExposedAt[item.uniqueKey] != nil {
                continue
            }
            if let ak = item.normalizedArtistKey, feedback.blockedArtists.contains(ak) {
                continue
            }
            if let aname = item.authorName?.lowercased(), feedback.blockedArtists.contains(aname) {
                continue
            }

            // 6. 多维融合打分 (0...100)
            // (a) 语义标签契合分 (0...35)
            var matchedTagWeightSum: Double = 0
            var dislikedHitCount = 0
            for rawTag in item.tags {
                let lower = rawTag.lowercased()
                if feedback.dislikedTags.contains(lower) {
                    dislikedHitCount += 1
                }
                if let w = preferredTagWeights[lower] {
                    matchedTagWeightSum += w
                } else if let booru = AnimeTagKnowledgeBase.reverseCanonicalBooruTag(for: lower),
                          let w = preferredTagWeights[booru] {
                    matchedTagWeightSum += w * 0.9
                }
            }
            if dislikedHitCount >= 2 { continue }

            let semanticBase: Double = (item.reason.kind == .collaborativeStyle || item.reason.kind == .similarToSeed) ? 24.0 : 14.0
            let semanticScore = min(35.0, semanticBase + (matchedTagWeightSum / maxTagRefWeight) * 21.0)

            // (b) 画师与协同通道置信分 (0...24)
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

            // (c) 显示器比例与超高清画质契合分 (0...22)
            var screenFitScore: Double = 0
            if profile.targetAspectCategories.contains(item.aspectCategory) {
                screenFitScore += 13.0
            } else if item.aspectCategory == .standardLandscape || item.aspectCategory == .ultrawide {
                screenFitScore += 8.5 // 桌面横屏友好加权
            } else {
                screenFitScore += 2.0
            }
            switch item.resolutionTier {
            case .uhd5K: screenFitScore += 9.0
            case .uhd4K: screenFitScore += 8.0
            case .qhd: screenFitScore += 6.5
            case .fhd: screenFitScore += 4.5
            case .sd: screenFitScore += 1.0
            }

            // (d) 社区口碑热度分 (0...12)
            let popScore = min(12.0, log10(Double(max(10, item.popularityCount))) * 3.2)

            // (e) 题材匹配与负反馈惩罚 (0...7)
            let styleMatchBonus: Double = (profile.prefersAnimeFocus && item.styleHint == .anime) ? 7.0 : 4.5
            let dislikePenalty: Double = Double(dislikedHitCount) * 18.0

            item.score = max(1.0, min(99.5, semanticScore + artistCollabScore + screenFitScore + popScore + styleMatchBonus - dislikePenalty))
            scoredPool.append(item)
        }

        guard !scoredPool.isEmpty else { return [] }
        scoredPool.sort { $0.score > $1.score }

        // 7. MMR (Maximal Marginal Relevance) 贪心多样性打散重排
        let lambda = 0.74
        var selected: [RecommendationCandidate] = []
        var remaining = scoredPool
        var countByArtist: [String: Int] = [:]

        while selected.count < maxResults && !remaining.isEmpty {
            var bestIndex: Int? = nil
            var bestMMRScore: Double = -.infinity

            for (idx, cand) in remaining.enumerated() {
                if let ak = cand.normalizedArtistKey,
                   (countByArtist[ak] ?? 0) >= maxPerArtist {
                    continue
                }

                // 计算与已入选集合的最大相似度惩罚（同画师、同锚点标签、同平台连续扎堆）
                var maxSimilarity: Double = 0.0
                for picked in selected {
                    var sim: Double = 0.0
                    if let ak1 = cand.normalizedArtistKey, let ak2 = picked.normalizedArtistKey, ak1 == ak2 {
                        sim += 0.65
                    }
                    if let t1 = cand.reason.anchorTag, let t2 = picked.reason.anchorTag, t1 == t2 {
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
            selected.append(winner)
        }

        return selected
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
}
