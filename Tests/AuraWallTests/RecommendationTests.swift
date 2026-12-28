import XCTest
import SwiftData
@testable import AuraWallCore

final class RecommendationTests: XCTestCase {

    // MARK: - 1. 跨语种逆向权威检索词桥与泛化结构词先验降权测试

    func testCrossLanguageReverseTagTranslationAndGenericSuppression() {
        // 中文二次元角色名 -> 标准 Danbooru 英文 snake_case 标签（且优选主角色名而非冗长皮肤标签）
        let frierenTag = AnimeTagKnowledgeBase.reverseCanonicalBooruTag(for: "芙莉莲")
        XCTAssertNotNil(frierenTag)
        XCTAssertTrue(frierenTag?.contains("frieren") == true)

        // 中文作品 IP -> 标准 Danbooru copyright 标签
        XCTAssertEqual(AnimeTagKnowledgeBase.reverseCanonicalBooruTag(for: "蔚蓝档案"), "blue_archive")
        XCTAssertEqual(AnimeTagKnowledgeBase.reverseCanonicalBooruTag(for: "碧蓝航线"), "azur_lane")

        // 中文高审美通用视觉标签 -> Danbooru & Wallhaven 查询词
        XCTAssertEqual(AnimeTagKnowledgeBase.reverseCanonicalBooruTag(for: "璀璨星空"), "starry_sky")
        XCTAssertEqual(AnimeTagKnowledgeBase.reverseWallhavenQueryTerm(for: "璀璨星空"), "starry sky")
        XCTAssertEqual(AnimeTagKnowledgeBase.reverseWallhavenQueryTerm(for: "赛博朋克"), "cyberpunk")

        // 泛化结构词先验降权因子
        XCTAssertLessThan(AnimeTagKnowledgeBase.structuralGenericPenaltyFactor(for: "1girl"), 0.25)
        XCTAssertLessThan(AnimeTagKnowledgeBase.structuralGenericPenaltyFactor(for: "少女"), 0.25)
        XCTAssertLessThan(AnimeTagKnowledgeBase.structuralGenericPenaltyFactor(for: "长发"), 0.25)
        XCTAssertEqual(AnimeTagKnowledgeBase.structuralGenericPenaltyFactor(for: "璀璨星空"), 1.0)
        XCTAssertEqual(AnimeTagKnowledgeBase.structuralGenericPenaltyFactor(for: "芙莉莲"), 1.0)
    }

    // MARK: - 2. 端侧审美画像引擎（喜爱加权、TF-IDF 泛词压制、分簇与种子提取）测试

    func testUserTasteProfileBuilderWeightingAndClustering() {
        let now = Date()
        let wp1 = WallpaperItem(
            title: "108452310_p0",
            filePath: "/tmp/108452310_p0.png",
            fileHash: "hash_px_1",
            pixelWidth: 3840,
            pixelHeight: 2160,
            primaryHex: "#1F3B73",
            standardColor: .blue,
            brightness: .dark,
            styleCategory: .anime,
            tags: [
                WallpaperTagEntry(name: "少女", source: .vision),
                WallpaperTagEntry(name: "长发", source: .vision),
                WallpaperTagEntry(name: "芙莉莲", source: .character),
                WallpaperTagEntry(name: "璀璨星空", source: .manual)
            ],
            isFavorite: true,
            sourcePlatform: .local,
            authorName: "ASK",
            authorId: "1980643",
            createdAt: now.addingTimeInterval(-3 * 86400)
        )
        wp1.lastUsedAt = now.addingTimeInterval(-1 * 3600)

        let wp2 = WallpaperItem(
            title: "星夜之旅",
            filePath: "/tmp/px2.png",
            fileHash: "hash_px_2",
            pixelWidth: 3840,
            pixelHeight: 2160,
            primaryHex: "#244280",
            standardColor: .blue,
            brightness: .dark,
            styleCategory: .anime,
            tags: [
                WallpaperTagEntry(name: "少女", source: .vision),
                WallpaperTagEntry(name: "芙莉莲", source: .character),
                WallpaperTagEntry(name: "蔚蓝档案", source: .copyright)
            ],
            isFavorite: true,
            sourcePlatform: .pixiv,
            sourcePageUrl: "https://www.pixiv.net/artworks/99887766",
            authorName: "ASK",
            authorId: "1980643",
            artworkId: "99887766",
            createdAt: now.addingTimeInterval(-10 * 86400)
        )

        let wp3 = WallpaperItem(
            title: "极光雪山",
            filePath: "/tmp/wh3.jpg",
            fileHash: "hash_wh_3",
            pixelWidth: 3440,
            pixelHeight: 1440,
            primaryHex: "#16384C",
            standardColor: .cyan,
            brightness: .dark,
            styleCategory: .nature,
            tags: [
                WallpaperTagEntry(name: "皑皑雪山", source: .vision),
                WallpaperTagEntry(name: "极光夜空", source: .vision)
            ],
            isFavorite: false,
            sourcePlatform: .wallhaven,
            artworkId: "we7x8p",
            createdAt: now.addingTimeInterval(-40 * 86400)
        )

        let env = EnvironmentSnapshot(
            appearance: .dark,
            screens: [
                ConnectedScreenInfo(id: "sc1", localizedName: "Studio Display", pixelWidth: 5120, pixelHeight: 2880, isBuiltIn: false)
            ]
        )

        let profile = UserTasteProfileBuilder.buildProfile(
            wallpapers: [wp1, wp2, wp3],
            activeDesktopIds: [wp1.id],
            environment: env,
            now: now
        )

        XCTAssertFalse(profile.isColdStart)
        XCTAssertTrue(profile.prefersAnimeFocus)
        XCTAssertEqual(profile.topArtists.first?.authorName, "ASK")
        XCTAssertEqual(profile.topArtists.first?.wallpaperCount, 2)

        // 验证结构泛词「少女」「长发」已被压制剔除，高价值角色「芙莉莲」与手动标签「璀璨星空」脱颖而出
        let topCharNames = profile.topCharactersAndIPs.map(\.displayName)
        XCTAssertTrue(topCharNames.contains("芙莉莲"))
        let topAestheticNames = profile.topAestheticTags.map(\.displayName)
        XCTAssertEqual(topAestheticNames.first, "璀璨星空")
        XCTAssertFalse(topAestheticNames.contains("少女"))
        XCTAssertFalse(topAestheticNames.contains("长发"))

        // 验证从本地文件名 "108452310_p0.png" 及显式 Pixiv/Wallhaven 条目自动提取出全部 3 个协同种子
        let seedIds = Set(profile.seedAnchors.map(\.artworkId))
        XCTAssertTrue(seedIds.contains("108452310"))
        XCTAssertTrue(seedIds.contains("99887766"))
        XCTAssertTrue(seedIds.contains("we7x8p"))

        // 验证分簇建模互不混拼（同时包含动漫角色子簇与自然风景子簇）
        XCTAssertTrue(profile.clusters.contains(where: { $0.styleCategory == .anime }))
        XCTAssertTrue(profile.clusters.contains(where: { $0.styleCategory == .nature }))
    }

    // MARK: - 3. Pixiv 方形缩略图升级与漫画/动图/AI 标记解析测试

    func testPixivMasterURLUpgradeAndSummaryParsing() throws {
        let rawSquare = "https://i.pximg.net/c/250x250_80_a2/img-master/img/2026/05/12/00/15/30/118765432_p0_square1200.jpg"
        let upgraded = RecommendationService.upgradePixivMasterPreviewURL(from: rawSquare)
        XCTAssertEqual(upgraded, "https://i.pximg.net/img-master/img/2026/05/12/00/15/30/118765432_p0_master1200.jpg")

        let mockJSON = """
        {
          "error": false,
          "body": {
            "illusts": [
              {
                "id": "118765432",
                "title": "星降る夜のフリーレン",
                "illustType": 0,
                "xRestrict": 0,
                "url": "\(rawSquare)",
                "tags": ["葬送のフリーレン", "星空", "10000users入り"],
                "userId": "1980643",
                "userName": "ASK",
                "width": 3840,
                "height": 2160,
                "aiType": 1
              },
              {
                "id": "118765433",
                "title": "AI 量产测试图",
                "illustType": 0,
                "xRestrict": 0,
                "url": "\(rawSquare)",
                "tags": ["風景"],
                "userId": "99999",
                "userName": "BotUser",
                "width": 2560,
                "height": 1440,
                "aiType": 2
              },
              {
                "id": "118765434",
                "title": "四格条漫ログ合集",
                "illustType": 1,
                "xRestrict": 0,
                "url": "\(rawSquare)",
                "tags": ["4コマ", "漫画"],
                "userId": "88888",
                "userName": "MangaAuthor",
                "width": 1600,
                "height": 2400,
                "aiType": 1
              },
              {
                "isAdContainer": true
              }
            ]
          }
        }
        """.data(using: .utf8)!

        let reason = RecommendationReason(kind: .collaborativeStyle, badgeText: "同画风推荐", detailText: "测试")
        let parsed = RecommendationService.parsePixivIllustSummaries(
            fromRecommendJSON: mockJSON,
            reason: reason,
            primaryHexHint: "#223344",
            clusterId: "collab_style"
        )

        // 条漫与广告占位符应被硬剔除，仅剩 2 张纯插画
        XCTAssertEqual(parsed.count, 2)
        XCTAssertEqual(parsed[0].artworkId, "118765432")
        XCTAssertFalse(parsed[0].isAIGenerated)
        XCTAssertFalse(parsed[0].tags.contains("10000users入り"))
        XCTAssertTrue(parsed[1].isAIGenerated)
    }

    // MARK: - 4. 本地三重去重、AI 过滤与 MMR 同画师多样性打散测试

    func testDeduplicationAIFilterAndMMRDiversification() {
        let ownedWP = WallpaperItem(
            title: "本地已有 Pixiv 壁纸",
            filePath: "/tmp/owned.png",
            fileHash: "h_owned",
            sourcePlatform: .pixiv,
            artworkId: "111111"
        )
        let ownership = LocalLibraryOwnershipIndex(wallpapers: [ownedWP])
        let profile = UserTasteProfileBuilder.buildProfile(wallpapers: [])
        let reason = RecommendationReason(kind: .favoriteArtist, badgeText: "喜爱画师", detailText: "测试")

        func makeCand(key: String, artId: String, upstreamPx: String? = nil, artist: String, isAI: Bool = false, width: Int = 3840, height: Int = 2160) -> RecommendationCandidate {
            RecommendationCandidate(
                uniqueKey: key,
                platform: .pixiv,
                siteBadge: "Pixiv",
                artworkId: artId,
                upstreamPixivId: upstreamPx,
                title: "作品 \(artId)",
                authorName: artist,
                authorId: artist,
                tags: ["星空"],
                previewImageUrl: "https://example.com/\(artId)_prev.jpg",
                originalImageUrl: "https://example.com/\(artId)_orig.png",
                sourcePageUrl: "https://example.com/\(artId)",
                pixelWidth: width,
                pixelHeight: height,
                isAIGenerated: isAI,
                reason: reason
            )
        }

        let rawCandidates: [RecommendationCandidate] = [
            // 1. 本地已拥有 Pixiv 111111 -> 应被去重过滤
            makeCand(key: "pixiv:111111", artId: "111111", artist: "ArtistA"),
            // 2. 来自 Danbooru 但上游指向本地已拥有的 Pixiv 111111 -> 应被跨站穿透去重过滤！
            makeCand(key: "danbooru:9001", artId: "9001", upstreamPx: "111111", artist: "ArtistA"),
            // 3. AI 量产图 -> 开启 filterAI 时应被过滤
            makeCand(key: "pixiv:222222", artId: "222222", artist: "ArtistB", isAI: true),
            // 4~7. 同一个画师 ArtistC 连续 4 张图 -> maxPerArtist=2 应最多保留 2 张！
            makeCand(key: "pixiv:3001", artId: "3001", artist: "ArtistC"),
            makeCand(key: "pixiv:3002", artId: "3002", artist: "ArtistC"),
            makeCand(key: "pixiv:3003", artId: "3003", artist: "ArtistC"),
            makeCand(key: "pixiv:3004", artId: "3004", artist: "ArtistC"),
            // 8. 另一位画师 ArtistD 的横屏佳作 -> 应顺利入选
            makeCand(key: "pixiv:4001", artId: "4001", artist: "ArtistD")
        ]

        let ranked = RecommendationService.filterScoreAndDiversify(
            candidates: rawCandidates,
            profile: profile,
            ownership: ownership,
            feedback: RecommendationFeedbackStore(),
            filterAI: true,
            strictScreenAspect: true,
            excludeRecentDailyExposures: false,
            maxPerArtist: 2,
            maxResults: 10
        )

        let rankedKeys = ranked.map(\.uniqueKey)
        XCTAssertFalse(rankedKeys.contains("pixiv:111111"))
        XCTAssertFalse(rankedKeys.contains("danbooru:9001"))
        XCTAssertFalse(rankedKeys.contains("pixiv:222222"))
        XCTAssertTrue(rankedKeys.contains("pixiv:4001"))

        let artistCCount = ranked.filter { $0.authorName == "ArtistC" }.count
        XCTAssertEqual(artistCCount, 2)
    }

    // MARK: - 5. AppCoordinator 未读徽章、负反馈屏蔽恢复与单图相似画风跳转测试

    @MainActor
    func testCoordinatorDiscoverUnreadBadgeFeedbackAndSimilarSeedJump() {
        let coord = AppCoordinator(inMemoryOnly: true)
        let wp = WallpaperItem(
            title: "夏夜花火",
            filePath: "/tmp/fireworks.png",
            fileHash: "hash_fw",
            styleCategory: .anime,
            tags: [WallpaperTagEntry(name: "璀璨星空", source: .vision)],
            isFavorite: true,
            sourcePlatform: .pixiv,
            authorName: "MikaPikazo",
            authorId: "1039353",
            artworkId: "87654321"
        )
        coord.modelContext.insert(wp)
        try? coord.modelContext.save()
        coord.reloadAllDataFromStore()

        let reason = RecommendationReason(kind: .collaborativeStyle, badgeText: "同画风推荐", detailText: "测试")
        let cand1 = RecommendationCandidate(
            uniqueKey: "pixiv:55501",
            platform: .pixiv,
            siteBadge: "Pixiv",
            artworkId: "55501",
            title: "星海列车",
            authorName: "TestArtist",
            authorId: "7788",
            tags: ["星空", "列车"],
            previewImageUrl: "file:///tmp/prev1.jpg",
            originalImageUrl: "file:///tmp/orig1.png",
            sourcePageUrl: "https://www.pixiv.net/artworks/55501",
            pixelWidth: 3840,
            pixelHeight: 2160,
            reason: reason
        )
        let cand2 = RecommendationCandidate(
            uniqueKey: "wallhaven:abc123",
            platform: .wallhaven,
            siteBadge: "Wallhaven",
            artworkId: "abc123",
            title: "霓虹雨夜",
            authorName: "CyberAuthor",
            tags: ["赛博朋克"],
            previewImageUrl: "file:///tmp/prev2.jpg",
            originalImageUrl: "file:///tmp/orig2.png",
            sourcePageUrl: "https://wallhaven.cc/w/abc123",
            pixelWidth: 3840,
            pixelHeight: 2160,
            reason: reason
        )

        coord.injectDiscoverStateForTesting(dailyCandidates: [cand1, cand2], isRead: false)
        XCTAssertEqual(coord.unreadDailyDiscoverBadgeCount, 2)

        // 切入灵感推荐分区后自动标记已读，未读数清零
        coord.selectedSection = .discover
        XCTAssertEqual(coord.unreadDailyDiscoverBadgeCount, 0)
        XCTAssertEqual(coord.activeDiscoverCandidates.count, 2)

        // 屏蔽画师后即时从可见列表滤除，恢复后重新出现
        coord.blockRecommendationArtist(from: cand1)
        XCTAssertEqual(coord.activeDiscoverCandidates.map(\.uniqueKey), ["wallhaven:abc123"])

        // 单图「探索相似风格壁纸」联动跳转
        coord.selectedSection = .allWallpapers
        coord.exploreSimilarStyle(for: wp)
        XCTAssertEqual(coord.selectedSection, .discover)
        XCTAssertEqual(coord.discoverFeedMode, .similarSeed)
        XCTAssertEqual(coord.similarSeedDescriptor?.resolvedPixivId, "87654321")
    }

    // MARK: - 6. 本地全平台文件名/Danbooru 穿透去重、同批跨帖择优合并与「换一批」跨批次防重测试

    func testFullPlatformOwnershipCrossPostDedupAndNextBatchExclusion() {
        // 1. 本地未同步元数据的 Konachan 文件名、Wallhaven 文件名与 Danbooru (.web) 条目均应被 100% 识别为本地已有
        let localKona = WallpaperItem(
            title: "Konachan.com - 368912 miku",
            filePath: "/tmp/Konachan.com - 368912 miku.jpg",
            fileHash: "h_kona",
            sourcePlatform: .local
        )
        let localWH = WallpaperItem(
            title: "未命名",
            filePath: "/tmp/wallhaven-jerok5.png",
            fileHash: "h_wh",
            sourcePlatform: .local
        )
        let localDan = WallpaperItem(
            title: "Danbooru 收录",
            filePath: "/tmp/dan.png",
            fileHash: "h_dan",
            sourcePlatform: .web,
            sourcePageUrl: "https://danbooru.donmai.us/posts/7845120",
            artworkId: "7845120"
        )

        let ownership = LocalLibraryOwnershipIndex(wallpapers: [localKona, localWH, localDan])
        let reason = RecommendationReason(kind: .characterOrIP, badgeText: "测试", detailText: "测试")

        let candKonaOwned = RecommendationCandidate(
            uniqueKey: "konachan:368912",
            platform: .konachan,
            siteBadge: "Konachan",
            artworkId: "368912",
            title: "Kona",
            previewImageUrl: "https://example.com/1.jpg",
            originalImageUrl: "https://example.com/1.png",
            sourcePageUrl: "https://konachan.com/post/show/368912",
            pixelWidth: 3840,
            pixelHeight: 2160,
            reason: reason
        )
        let candWHOwned = RecommendationCandidate(
            uniqueKey: "wallhaven:jerok5",
            platform: .wallhaven,
            siteBadge: "Wallhaven",
            artworkId: "jerok5",
            title: "WH",
            previewImageUrl: "https://example.com/2.jpg",
            originalImageUrl: "https://example.com/2.png",
            sourcePageUrl: "https://wallhaven.cc/w/jerok5",
            pixelWidth: 3840,
            pixelHeight: 2160,
            reason: reason
        )
        let candDanOwned = RecommendationCandidate(
            uniqueKey: "danbooru:7845120",
            platform: .web,
            siteBadge: "Danbooru",
            artworkId: "7845120",
            title: "Dan",
            previewImageUrl: "https://example.com/3.jpg",
            originalImageUrl: "https://example.com/3.png",
            sourcePageUrl: "https://danbooru.donmai.us/posts/7845120",
            pixelWidth: 3840,
            pixelHeight: 2160,
            reason: reason
        )

        XCTAssertTrue(ownership.alreadyOwns(candKonaOwned))
        XCTAssertTrue(ownership.alreadyOwns(candWHOwned))
        XCTAssertTrue(ownership.alreadyOwns(candDanOwned))

        // 2. 同一批次内不同上传者重发同一张图（共享规范化 Source / MD5，3447x2398 4K vs 4054x2819 5K+）应自动合并保留 5K+，且剔除 1200x834 SD 糊图
        let twin4K = RecommendationCandidate(
            uniqueKey: "konachan:5001",
            platform: .konachan,
            siteBadge: "Konachan",
            artworkId: "5001",
            canonicalSourceKey: "twitter_status:179888999000",
            title: "阳光海滩 · 4K版",
            authorName: "Wiresetc",
            previewImageUrl: "https://example.com/t4k.jpg",
            originalImageUrl: "https://example.com/t4k.png",
            sourcePageUrl: "https://konachan.com/post/show/5001",
            pixelWidth: 3447,
            pixelHeight: 2398,
            reason: reason
        )
        let twin5K = RecommendationCandidate(
            uniqueKey: "konachan:5002",
            platform: .konachan,
            siteBadge: "Konachan",
            artworkId: "5002",
            canonicalSourceKey: "twitter_status:179888999000",
            title: "阳光海滩 · 5K+超清版",
            authorName: "BattlequeenYume",
            previewImageUrl: "https://example.com/t5k.jpg",
            originalImageUrl: "https://example.com/t5k.png",
            sourcePageUrl: "https://konachan.com/post/show/5002",
            pixelWidth: 4054,
            pixelHeight: 2819,
            reason: reason
        )
        let blurrySD = RecommendationCandidate(
            uniqueKey: "pixiv:6001",
            platform: .pixiv,
            siteBadge: "Pixiv",
            artworkId: "6001",
            title: "淚雨 (低清 SD)",
            previewImageUrl: "https://example.com/sd.jpg",
            originalImageUrl: "https://example.com/sd.jpg",
            sourcePageUrl: "https://www.pixiv.net/artworks/6001",
            pixelWidth: 1200,
            pixelHeight: 834,
            reason: reason
        )

        let profile = UserTasteProfileBuilder.buildProfile(wallpapers: [])
        var feedback = RecommendationFeedbackStore()

        let firstBatch = RecommendationService.filterScoreAndDiversify(
            candidates: [candKonaOwned, candWHOwned, candDanOwned, twin4K, twin5K, blurrySD],
            profile: profile,
            ownership: ownership,
            feedback: feedback,
            filterAI: true,
            strictScreenAspect: false,
            excludeRecentDailyExposures: true,
            maxPerArtist: 3,
            maxResults: 18
        )

        // 本地已有 3 张 + SD 1 张 + 双胞胎淘汰低清 1 张 -> 仅保留唯一 5K+ 优胜版本！
        XCTAssertEqual(firstBatch.count, 1)
        XCTAssertEqual(firstBatch.first?.uniqueKey, "konachan:5002")

        // 3. 记录第一批曝光后，点击「换一批」（包括另一图站携带相同同源指纹的副本）必须 100% 不再出现！
        feedback.recordExposedBatch(firstBatch)
        let crossSiteRepostOfFirstBatch = RecommendationCandidate(
            uniqueKey: "danbooru:999123",
            platform: .web,
            siteBadge: "Danbooru",
            artworkId: "999123",
            canonicalSourceKey: "twitter_status:179888999000",
            title: "跨站同源搬运帖",
            previewImageUrl: "https://example.com/repost.jpg",
            originalImageUrl: "https://example.com/repost.png",
            sourcePageUrl: "https://danbooru.donmai.us/posts/999123",
            pixelWidth: 4054,
            pixelHeight: 2819,
            reason: reason
        )
        let brandNewWork = RecommendationCandidate(
            uniqueKey: "pixiv:880099",
            platform: .pixiv,
            siteBadge: "Pixiv",
            artworkId: "880099",
            upstreamPixivId: "880099",
            title: "全新未曝光插画",
            previewImageUrl: "https://example.com/new.jpg",
            originalImageUrl: "https://example.com/new.png",
            sourcePageUrl: "https://www.pixiv.net/artworks/880099",
            pixelWidth: 3840,
            pixelHeight: 2160,
            reason: reason
        )

        let secondBatch = RecommendationService.filterScoreAndDiversify(
            candidates: [twin5K, crossSiteRepostOfFirstBatch, brandNewWork],
            profile: profile,
            ownership: ownership,
            feedback: feedback,
            filterAI: true,
            strictScreenAspect: false,
            excludeRecentDailyExposures: true,
            maxPerArtist: 3,
            maxResults: 18
        )
        XCTAssertEqual(secondBatch.map(\.uniqueKey), ["pixiv:880099"])
    }

    // MARK: - 7. 128-bit 视觉感知签名轻度桌面裁边同图判定测试

    func testVisualDuplicateSignatureWithMildCropTolerance() {
        let sigA = PerceptualImageSignature(
            dHashH: 0xF0F0_AAAA_5555_0F0F,
            dHashV: 0x1234_5678_9ABC_DEF0,
            avgR: 120, avgG: 145, avgB: 190,
            lumaStdDev: 42
        )
        // 仅翻转 4 个 bit（汉明距离 = 4），模拟原画 3:2 (1.50) 与本地 16:9 (1.777) 轻度裁边重压缩版
        let sigB = PerceptualImageSignature(
            dHashH: 0xF0F0_AAAA_5555_0F00,
            dHashV: 0x1234_5678_9ABC_DEF0,
            avgR: 123, avgG: 142, avgB: 188,
            lumaStdDev: 40
        )

        XCTAssertTrue(
            DuplicateDetectionService.isVisuallyDuplicateImage(
                sigA, aspectRatioA: 1.50,
                sigB, aspectRatioB: 1.777
            )
        )

        // 完全不同的画面（汉明距离大）绝不误判
        let sigDifferent = PerceptualImageSignature(
            dHashH: ~sigA.dHashH,
            dHashV: sigA.dHashV,
            avgR: 120, avgG: 145, avgB: 190,
            lumaStdDev: 42
        )
        XCTAssertFalse(
            DuplicateDetectionService.isVisuallyDuplicateImage(
                sigA, aspectRatioA: 1.777,
                sigDifferent, aspectRatioB: 1.777
            )
        )
    }

    // MARK: - 8. 每日定时后台预热时间推算与睡眠唤醒补跑（Catch-up）测试

    func testDailyScheduledRefreshTimingAndSleepWakeCatchUp() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!

        // 基准时间：2026-12-28 08:00，设定每天 08:30 (510) 执行 -> 下次应在今日 08:30
        let morning8 = cal.date(from: DateComponents(year: 2026, month: 12, day: 28, hour: 8, minute: 0, second: 0))!
        let nextFrom8 = AppCoordinator.nextScheduledDiscoverRefreshDate(minuteOfDay: 510, after: morning8, calendar: cal)
        let comps1 = cal.dateComponents([.day, .hour, .minute], from: nextFrom8)
        XCTAssertEqual(comps1.day, 28)
        XCTAssertEqual(comps1.hour, 8)
        XCTAssertEqual(comps1.minute, 30)

        // 基准时间：2026-12-28 09:20（已过今日 08:30） -> 下次定时应顺延至明日 (29日) 08:30
        let morning920 = cal.date(from: DateComponents(year: 2026, month: 12, day: 28, hour: 9, minute: 20, second: 0))!
        let nextFrom920 = AppCoordinator.nextScheduledDiscoverRefreshDate(minuteOfDay: 510, after: morning920, calendar: cal)
        let comps2 = cal.dateComponents([.day, .hour, .minute], from: nextFrom920)
        XCTAssertEqual(comps2.day, 29)
        XCTAssertEqual(comps2.hour, 8)
        XCTAssertEqual(comps2.minute, 30)

        // 睡眠唤醒补跑判定：09:20 唤醒时若本地仅存有昨天的快照 -> 立即补跑 (true)
        let dummyCand = RecommendationCandidate(
            uniqueKey: "pixiv:101",
            platform: .pixiv,
            siteBadge: "Pixiv",
            artworkId: "101",
            title: "Test",
            previewImageUrl: "file:///tmp/a.jpg",
            originalImageUrl: "file:///tmp/a.png",
            sourcePageUrl: "https://www.pixiv.net/artworks/101",
            pixelWidth: 3840,
            pixelHeight: 2160,
            reason: RecommendationReason(kind: .collaborativeStyle, badgeText: "测试", detailText: "测试")
        )
        let yesterdaySnap = DailyDigestSnapshot(
            dateKey: "2026-12-27",
            generatedAt: morning8.addingTimeInterval(-86400),
            isRead: true,
            candidates: [dummyCand]
        )
        XCTAssertTrue(
            AppCoordinator.shouldCatchUpScheduledDailyDigest(
                autoRefreshEnabled: true,
                scheduledMinuteOfDay: 510,
                existingSnapshot: yesterdaySnap,
                isColdStart: false,
                now: morning920,
                calendar: cal
            )
        )

        // 若今日 08:35 已生成过快照，09:20 再次唤醒则无需重复请求 (false)
        let todayFreshSnap = DailyDigestSnapshot(
            dateKey: "2026-12-28",
            generatedAt: cal.date(from: DateComponents(year: 2026, month: 12, day: 28, hour: 8, minute: 35, second: 0))!,
            isRead: false,
            candidates: [dummyCand]
        )
        XCTAssertFalse(
            AppCoordinator.shouldCatchUpScheduledDailyDigest(
                autoRefreshEnabled: true,
                scheduledMinuteOfDay: 510,
                existingSnapshot: todayFreshSnap,
                isColdStart: false,
                now: morning920,
                calendar: cal
            )
        )
    }

    // MARK: - 9. 全局 Sheet 弹窗点击外部空白遮罩收起裁决与 AppKit 遮罩子窗口家族树测试

    @MainActor
    func testSheetOutsideClickDismissEvaluation() {
        let parentWindowRect = CGRect(x: 100, y: 100, width: 1200, height: 740)
        let sheetRect = CGRect(x: 290, y: 160, width: 820, height: 580)

        // 1. 点击父窗口左侧/右侧/顶部工具栏灰白遮罩空白处 -> 自动收起 (true)
        XCTAssertTrue(
            SheetOutsideClickEvaluator.isOutsideClickEligibleForDismiss(
                mouseScreenLocation: CGPoint(x: 180, y: 450),
                sheetFrame: sheetRect,
                rootParentWindowFrame: parentWindowRect,
                hasAttachedChildSheet: false,
                hasAttachedChildPopover: false
            )
        )
        XCTAssertTrue(
            SheetOutsideClickEvaluator.isOutsideClickEligibleForDismiss(
                mouseScreenLocation: CGPoint(x: 600, y: 820),
                sheetFrame: sheetRect,
                rootParentWindowFrame: parentWindowRect,
                hasAttachedChildSheet: false,
                hasAttachedChildPopover: false
            )
        )

        // 2. 点击弹窗内部按钮或图片区 -> 绝不误关 (false)
        XCTAssertFalse(
            SheetOutsideClickEvaluator.isOutsideClickEligibleForDismiss(
                mouseScreenLocation: CGPoint(x: 600, y: 450),
                sheetFrame: sheetRect,
                rootParentWindowFrame: parentWindowRect,
                hasAttachedChildSheet: false,
                hasAttachedChildPopover: false
            )
        )

        // 3. 点击父窗口左上角系统红黄绿窗口按钮区 -> 绝不误关 (false)
        XCTAssertFalse(
            SheetOutsideClickEvaluator.isOutsideClickEligibleForDismiss(
                mouseScreenLocation: CGPoint(x: 120, y: 825),
                sheetFrame: sheetRect,
                rootParentWindowFrame: parentWindowRect,
                hasAttachedChildSheet: false,
                hasAttachedChildPopover: false
            )
        )

        // 4. 当前挂载着二级子弹窗或展开了 Popover 子窗口 -> 绝不误关父弹窗 (false)
        XCTAssertFalse(
            SheetOutsideClickEvaluator.isOutsideClickEligibleForDismiss(
                mouseScreenLocation: CGPoint(x: 180, y: 450),
                sheetFrame: sheetRect,
                rootParentWindowFrame: parentWindowRect,
                hasAttachedChildSheet: true,
                hasAttachedChildPopover: false
            )
        )
        XCTAssertFalse(
            SheetOutsideClickEvaluator.isOutsideClickEligibleForDismiss(
                mouseScreenLocation: CGPoint(x: 180, y: 450),
                sheetFrame: sheetRect,
                rootParentWindowFrame: parentWindowRect,
                hasAttachedChildSheet: false,
                hasAttachedChildPopover: true
            )
        )

        // 5. 验证 AppKit 真实窗口树归属：主窗口挂载的 _NSSheetDimmingWindow 子窗口属于家族树，而顶部状态栏常驻窗口不属于家族树
        let rootWin = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: true)
        let dimmingChildWin = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.borderless], backing: .buffered, defer: true)
        let menuBarExtraWin = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 32, height: 24), styleMask: [.borderless], backing: .buffered, defer: true)
        menuBarExtraWin.level = .statusBar
        rootWin.addChildWindow(dimmingChildWin, ordered: .above)

        XCTAssertTrue(SheetOutsideClickEvaluator.belongsToWindowFamily(target: rootWin, rootParent: rootWin))
        XCTAssertTrue(SheetOutsideClickEvaluator.belongsToWindowFamily(target: dimmingChildWin, rootParent: rootWin))
        XCTAssertFalse(SheetOutsideClickEvaluator.belongsToWindowFamily(target: menuBarExtraWin, rootParent: rootWin))

        rootWin.removeChildWindow(dimmingChildWin)
    }
}
