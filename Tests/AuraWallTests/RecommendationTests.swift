import XCTest
import AppKit
import SwiftUI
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

        func makeCand(key: String, artId: String, upstreamPx: String? = nil, artist: String, tags: [String] = ["星空"], isAI: Bool = false, width: Int = 3840, height: Int = 2160) -> RecommendationCandidate {
            RecommendationCandidate(
                uniqueKey: key,
                platform: .pixiv,
                siteBadge: "Pixiv",
                artworkId: artId,
                upstreamPixivId: upstreamPx,
                title: "作品 \(artId)",
                authorName: artist,
                authorId: artist,
                tags: tags,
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
            // 4~7. 同一个画师 ArtistC 连续 4 张不同主题的图 -> maxPerArtist=2 应最多保留 2 张！
            makeCand(key: "pixiv:3001", artId: "3001", artist: "ArtistC", tags: ["星空"]),
            makeCand(key: "pixiv:3002", artId: "3002", artist: "ArtistC", tags: ["桜"]),
            makeCand(key: "pixiv:3003", artId: "3003", artist: "ArtistC", tags: ["海"]),
            makeCand(key: "pixiv:3004", artId: "3004", artist: "ArtistC", tags: ["雪山"]),
            // 8. 另一位画师 ArtistD 的横屏佳作 -> 应顺利入选
            makeCand(key: "pixiv:4001", artId: "4001", artist: "ArtistD", tags: ["オーロラ"])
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

        // 早于今日设定时刻（如 08:00 < 08:30）打开应用且本地已有昨日特辑时，严格不抢跑，保留展示昨日特辑 (false)
        XCTAssertFalse(
            AppCoordinator.shouldCatchUpScheduledDailyDigest(
                autoRefreshEnabled: true,
                scheduledMinuteOfDay: 510,
                existingSnapshot: yesterdaySnap,
                isColdStart: false,
                now: morning8,
                calendar: cal
            ),
            "早于每日固定设定时间打开应用时不得抢跑生成今日特辑"
        )

        // 若今日已有特辑（哪怕是在首次安装早于 08:30 生成），当天彻底锁定一天只跑一次，09:20 不得再刷第二次
        let todayEarlyFirstLaunchSnap = DailyDigestSnapshot(
            dateKey: "2026-12-28",
            generatedAt: morning8,
            isRead: true,
            candidates: [dummyCand]
        )
        XCTAssertFalse(
            AppCoordinator.shouldCatchUpScheduledDailyDigest(
                autoRefreshEnabled: true,
                scheduledMinuteOfDay: 510,
                existingSnapshot: todayEarlyFirstLaunchSnap,
                isColdStart: false,
                now: morning920,
                calendar: cal
            ),
            "今日特辑一旦生成必须全天锁定，一天固定一次不再重刷"
        )

        // 验证猜你喜欢每日同步补跑判定
        XCTAssertTrue(
            AppCoordinator.shouldCatchUpDailySyncedForYou(
                autoRefreshEnabled: true,
                hasTodayDailyDigest: true,
                existingForYouBatches: [],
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

    // MARK: - 10. 贝叶斯本地壁纸数量惯性护盾、画风词解耦与多站点负向搜索制导语法测试

    func testBayesianVolumeInertiaShieldProtectsCoreFavoritesAndSteersArtStyle() {
        var library: [WallpaperItem] = []
        // 模拟本地图库重度拥有 22 张「芙莉莲」（其中 12 张红心收藏），0 张「Q版」或「像素风」
        for i in 0..<22 {
            library.append(
                WallpaperItem(
                    title: "Frieren_\(i)",
                    filePath: "/tmp/frieren_\(i).png",
                    fileHash: "hash_fr_\(i)",
                    styleCategory: .anime,
                    tags: [
                        WallpaperTagEntry(name: "芙莉莲", source: .character),
                        WallpaperTagEntry(name: "璀璨星空", source: .vision)
                    ],
                    isFavorite: i < 12
                )
            )
        }

        var feedback = RecommendationFeedbackStore()
        let profile = UserTasteProfileBuilder.buildProfile(wallpapers: library, feedback: feedback)

        // 用户在推荐流遇到一张「芙莉莲 + Q版 + 像素风」的候选图并点了 2 次同画风不喜欢
        let reason = RecommendationReason(kind: .characterOrIP, badgeText: "测试", detailText: "测试")
        for idx in 1...2 {
            let dislikedCand = RecommendationCandidate(
                uniqueKey: "danbooru:bad_style_\(idx)",
                platform: .web,
                siteBadge: "Danbooru",
                artworkId: "9900\(idx)",
                title: "粗糙画风测试 \(idx)",
                authorName: "UnknownSketcher",
                tags: ["芙莉莲", "Q版", "像素风"],
                previewImageUrl: "file:///tmp/bad_\(idx).jpg",
                originalImageUrl: "file:///tmp/bad_\(idx).png",
                sourcePageUrl: "https://danbooru.donmai.us/posts/9900\(idx)",
                pixelWidth: 2560,
                pixelHeight: 1440,
                reason: reason,
                sourceSeedId: "pixiv:1001"
            )
            DislikeSteeringEngine.recordDislike(
                into: &feedback,
                candidate: dislikedCand,
                profile: profile
            )
        }

        let steered = DislikeSteeringEngine.activeSteeredConcepts(profile: profile, feedback: feedback)
        let steeredKeys = Set(steered.map(\.entry.conceptKey))

        // 1. 本地拥有 22 张（含 12 收藏）的铁杆本命「芙莉莲」稳受贝叶斯数量惯性护盾保护，绝不被误判入上游负向排除词！
        let frierenCanonical = AnimeTagKnowledgeBase.resolveCanonicalDislikeConcept(for: "芙莉莲")?.conceptKey ?? "frieren"
        XCTAssertFalse(steeredKeys.contains(frierenCanonical))

        // 2. 本地 0 张的画风媒介词「Q版 (chibi)」与「像素风 (pixel_art)」迅速突破低先验门槛晋升为上游排除方向
        XCTAssertTrue(steeredKeys.contains("chibi"))
        XCTAssertTrue(steeredKeys.contains("pixel_art"))

        // 3. Konachan 自动生成 Top 2 "-tag" 排除词
        let konaNeg = DislikeSteeringEngine.buildKonachanNegativeTokens(
            positiveBooruTag: frierenCanonical,
            profile: profile,
            feedback: feedback,
            maxTokens: 2
        )
        XCTAssertTrue(konaNeg.contains("-chibi"))
        XCTAssertTrue(konaNeg.contains("-pixel_art"))

        // 4. Wallhaven 对带空格的多词短语严格包裹双引号 `-"pixel art"`，严防空格后单词反转成正向搜索词！
        let whNeg = DislikeSteeringEngine.buildWallhavenNegativeTokens(
            positiveKeyword: "frieren",
            profile: profile,
            feedback: feedback,
            maxTokens: 3
        )
        XCTAssertTrue(whNeg.contains("-chibi"))
        XCTAssertTrue(whNeg.contains("-\"pixel art\""))

        // 5. Danbooru 匿名态严格输出空数组（严守 2-tag 上限），配置有效凭证后自动解锁注入 "-tag"
        let anonDanNeg = DislikeSteeringEngine.buildDanbooruNegativeTokens(
            positiveBooruTag: frierenCanonical,
            profile: profile,
            feedback: feedback,
            auth: .empty
        )
        XCTAssertTrue(anonDanNeg.isEmpty)

        let authedBundle = SiteAuthBundle(danbooruRaw: "demo_user:abcdefghijklmnop123456")
        let authedDanNeg = DislikeSteeringEngine.buildDanbooruNegativeTokens(
            positiveBooruTag: frierenCanonical,
            profile: profile,
            feedback: feedback,
            auth: authedBundle
        )
        XCTAssertEqual(authedDanNeg, konaNeg)
    }

    // MARK: - 11. 原位高斯模糊蒙版保留不跳动、防手抖点回 100% 零误差回滚、21 天衰减与入库自愈测试

    @MainActor
    func testFrostedMaskToggleReversalZeroDriftAndSelfHealing() {
        let coord = AppCoordinator(inMemoryOnly: true)
        for i in 0..<4 {
            coord.modelContext.insert(
                WallpaperItem(
                    title: "Starry_\(i)",
                    filePath: "/tmp/st_\(i).png",
                    fileHash: "h_st_\(i)",
                    styleCategory: .anime,
                    tags: [WallpaperTagEntry(name: "璀璨星空", source: .vision)],
                    isFavorite: true
                )
            )
        }
        try? coord.modelContext.save()
        coord.reloadAllDataFromStore()

        let reason = RecommendationReason(kind: .collaborativeStyle, badgeText: "同画风", detailText: "测试")
        let candA = RecommendationCandidate(
            uniqueKey: "pixiv:77001",
            platform: .pixiv,
            siteBadge: "Pixiv",
            artworkId: "77001",
            title: "黑白草图测试",
            authorName: "DraftArtist",
            authorId: "9090",
            tags: ["璀璨星空", "黑白单色", "草图线稿"],
            previewImageUrl: "file:///tmp/nonexistent_a.jpg",
            originalImageUrl: "file:///tmp/nonexistent_a.png",
            sourcePageUrl: "https://www.pixiv.net/artworks/77001",
            pixelWidth: 3840,
            pixelHeight: 2160,
            reason: reason,
            matchedClusterId: "collab_style",
            sourceSeedId: "pixiv:12345"
        )
        let candB = RecommendationCandidate(
            uniqueKey: "pixiv:77002",
            platform: .pixiv,
            siteBadge: "Pixiv",
            artworkId: "77002",
            title: "星海彼岸",
            authorName: "GoodArtist",
            authorId: "9091",
            tags: ["璀璨星空"],
            previewImageUrl: "file:///tmp/nonexistent_b.jpg",
            originalImageUrl: "file:///tmp/nonexistent_b.png",
            sourcePageUrl: "https://www.pixiv.net/artworks/77002",
            pixelWidth: 3840,
            pixelHeight: 2160,
            reason: reason
        )

        coord.injectDiscoverStateForTesting(dailyCandidates: [candA, candB], isRead: true)

        // 1. 首次点击「不喜欢」：卡片必须保留在 activeDiscoverCandidates 原网格位置（覆盖高斯模糊蒙版，绝不突兀消失引发误触）
        coord.toggleSoftDislikeCandidate(candA, silentToast: true)
        XCTAssertTrue(coord.isCandidateSoftDisliked(candA))
        XCTAssertEqual(coord.activeDiscoverCandidates.count, 2)
        XCTAssertTrue(coord.recommendationFeedback.hasActiveSoftDislikeLearning)
        XCTAssertNotNil(coord.recommendationFeedback.softDislikedConcepts["monochrome"])
        XCTAssertGreaterThan(coord.recommendationFeedback.seedBanditStats["pixiv:12345"]?.betaDislike ?? 0, 0)

        // 2. 手抖再次点击「点回来恢复」：蒙版解除，所有刚写入的概念账本、画师负分、种子 beta 与视觉原型 100% 精确清零回滚！
        coord.toggleSoftDislikeCandidate(candA, silentToast: true)
        XCTAssertFalse(coord.isCandidateSoftDisliked(candA))
        XCTAssertTrue(coord.recommendationFeedback.softDislikedConcepts.isEmpty)
        XCTAssertTrue(coord.recommendationFeedback.softDislikedArtists.isEmpty)
        XCTAssertTrue(coord.recommendationFeedback.seedBanditStats.isEmpty)
        XCTAssertTrue(coord.recommendationFeedback.negativeVisualPrototypes.isEmpty)
        XCTAssertFalse(coord.recommendationFeedback.hasActiveSoftDislikeLearning)

        // 3. 验证 21 天时间半衰期衰减与正向入库自愈
        let t0 = Date()
        let entry = SoftDislikeConceptEntry(
            conceptKey: "monochrome",
            displayName: "黑白单色",
            booruNegativeTag: "monochrome",
            wallhavenNegativeTerm: "monochrome",
            isArtStyleMedium: true,
            rawNegativeMass: 2.0,
            updatedAt: t0
        )
        let after21Days = t0.addingTimeInterval(21 * 86400)
        XCTAssertEqual(entry.effectiveNegativeMass(at: after21Days), 1.0, accuracy: 0.01)

        var store = RecommendationFeedbackStore()
        store.softDislikedConcepts["monochrome"] = entry
        DislikeSteeringEngine.recordPositiveSaveAndSelfHeal(in: &store, candidate: candA, isFavorite: true, now: t0)
        XCTAssertLessThan(store.softDislikedConcepts["monochrome"]?.rawNegativeMass ?? 0, 0.8)
    }

    // MARK: - 12. 协同种子多臂老虎机信誉转向与 Vision 纯视觉画风距离排斥测试

    func testSeedBanditSteeringAndVisionVisualStylePrototypePenalty() {
        let now = Date()
        // 两个同等权重的收藏 Pixiv 种子：Seed 11111 与 Seed 22222
        let seedWP1 = WallpaperItem(
            title: "SeedOne",
            filePath: "/tmp/s1.png",
            fileHash: "hs1",
            styleCategory: .anime,
            isFavorite: true,
            sourcePlatform: .pixiv,
            artworkId: "11111",
            createdAt: now
        )
        let seedWP2 = WallpaperItem(
            title: "SeedTwo",
            filePath: "/tmp/s2.png",
            fileHash: "hs2",
            styleCategory: .anime,
            isFavorite: true,
            sourcePlatform: .pixiv,
            artworkId: "22222",
            createdAt: now.addingTimeInterval(-60)
        )
        let dummyWP3 = WallpaperItem(
            title: "Dummy3",
            filePath: "/tmp/s3.png",
            fileHash: "hs3",
            styleCategory: .anime,
            isFavorite: false,
            createdAt: now.addingTimeInterval(-120)
        )

        var feedback = RecommendationFeedbackStore()
        let initialProfile = UserTasteProfileBuilder.buildProfile(wallpapers: [seedWP1, seedWP2, dummyWP3], feedback: feedback, now: now)
        XCTAssertEqual(initialProfile.seedAnchors.first?.artworkId, "11111")

        // 当 Seed 11111 裂变出的画风连续被点 2 次不喜欢后，Seed 22222 必须在画像种子榜中自动反超跃居第一！
        feedback.seedBanditStats["pixiv:11111"] = BanditArmStats(alphaAccept: 0, betaDislike: 3.2, updatedAt: now)
        let steeredProfile = UserTasteProfileBuilder.buildProfile(wallpapers: [seedWP1, seedWP2, dummyWP3], feedback: feedback, now: now)
        XCTAssertEqual(steeredProfile.seedAnchors.first?.artworkId, "22222")

        // 验证 Vision 神经视觉画风特征距离：构造两类截然不同的图像纹理（高频亮白条纹网格 vs 深邃静谧暗蓝渐变）
        func renderSyntheticCGImage(isHighFreqBrightGrid: Bool, phaseOffset: Int = 0) -> CGImage {
            let w = 128, h = 128
            let cs = CGColorSpace(name: CGColorSpace.sRGB)!
            let ctx = CGContext(
                data: nil, width: w, height: h,
                bitsPerComponent: 8, bytesPerRow: w * 4,
                space: cs,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )!
            if isHighFreqBrightGrid {
                ctx.setFillColor(CGColor(srgbRed: 0.96, green: 0.95, blue: 0.92, alpha: 1.0))
                ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
                ctx.setFillColor(CGColor(srgbRed: 0.15, green: 0.15, blue: 0.15, alpha: 1.0))
                for x in stride(from: phaseOffset, to: w, by: 12) {
                    ctx.fill(CGRect(x: x, y: 0, width: 5, height: h))
                }
                for y in stride(from: phaseOffset, to: h, by: 12) {
                    ctx.fill(CGRect(x: 0, y: y, width: w, height: 5))
                }
            } else {
                let colors = [
                    CGColor(srgbRed: 0.04, green: 0.09, blue: 0.24, alpha: 1.0),
                    CGColor(srgbRed: 0.08, green: 0.22, blue: 0.45, alpha: 1.0)
                ] as CFArray
                let grad = CGGradient(colorsSpace: cs, colors: colors, locations: [0.0, 1.0])!
                ctx.drawLinearGradient(grad, start: .zero, end: CGPoint(x: w, y: h), options: [])
            }
            return ctx.makeImage()!
        }

        let dislikedGridImg = renderSyntheticCGImage(isHighFreqBrightGrid: true, phaseOffset: 0)
        let similarGridCandidateImg = renderSyntheticCGImage(isHighFreqBrightGrid: true, phaseOffset: 3)
        let sereneNightCandidateImg = renderSyntheticCGImage(isHighFreqBrightGrid: false)

        let proto = DislikeSteeringEngine.extractVisualStylePrototype(
            candidateKey: "disliked_proto",
            cgImage: dislikedGridImg,
            fallbackHex: "#F2F2EC",
            styleAmplification: 1.4,
            now: now
        )
        let printObs = proto.featurePrintArchive.flatMap { DislikeSteeringEngine.unarchiveFeaturePrint(from: $0) }
        let protoList = [(proto: proto, print: printObs, strength: proto.effectiveStrength(at: now))]

        let penaltyForSimilarStyle = DislikeSteeringEngine.computeVisualStylePrototypePenalty(
            for: similarGridCandidateImg,
            deserializedPrototypes: protoList
        )
        let penaltyForSereneNight = DislikeSteeringEngine.computeVisualStylePrototypePenalty(
            for: sereneNightCandidateImg,
            deserializedPrototypes: protoList
        )

        XCTAssertGreaterThan(penaltyForSimilarStyle, penaltyForSereneNight + 5.0)
    }

    // MARK: - 13. 推荐候选「已入库」跨会话持久识别、删图即时解绑与菜单伪标签清洗测试

    @MainActor
    func testPersistentLibrarySavedBadgeRecognitionAndDislikeMenuTagFiltering() {
        let coord = AppCoordinator(inMemoryOnly: true)

        let pxWallpaper = WallpaperItem(
            title: "星夜回响",
            filePath: "/tmp/11920451_p0.png",
            fileHash: "hash_px_saved",
            sourcePlatform: .pixiv,
            sourcePageUrl: "https://www.pixiv.net/artworks/11920451",
            artworkId: "11920451"
        )
        let konaLocalFileWallpaper = WallpaperItem(
            title: "Konachan.com - 368912 frieren",
            filePath: "/tmp/Konachan.com - 368912 frieren.jpg",
            fileHash: "hash_kona_saved",
            sourcePlatform: .local
        )
        let whWallpaper = WallpaperItem(
            title: "Wallhaven 本地收藏",
            filePath: "/tmp/wallhaven-x1vpjl.jpg",
            fileHash: "hash_wh_saved",
            sourcePlatform: .local
        )
        coord.modelContext.insert(pxWallpaper)
        coord.modelContext.insert(konaLocalFileWallpaper)
        coord.modelContext.insert(whWallpaper)

        let album = AlbumItem(name: "东方与芙莉莲精选", wallpaperIds: [konaLocalFileWallpaper.id])
        coord.modelContext.insert(album)
        try? coord.modelContext.save()
        coord.reloadAllDataFromStore()

        // 模拟应用重启后，内存临时字典 collectedWallpaperIdByCandidateKey 完全为空
        XCTAssertTrue(coord.collectedWallpaperIdByCandidateKey.isEmpty)

        let reasonTouhou = RecommendationReason(
            kind: .characterOrIP,
            badgeText: "挚爱角色/IP · #东方 Project",
            detailText: "基于本地角色偏好召回",
            anchorTag: "东方 Project"
        )
        let candPixiv = RecommendationCandidate(
            uniqueKey: "pixiv:11920451",
            platform: .pixiv,
            siteBadge: "Pixiv",
            artworkId: "11920451",
            title: "星夜回响",
            tags: ["星空", "少女"],
            previewImageUrl: "https://example.com/px_prev.jpg",
            originalImageUrl: "https://example.com/px_orig.png",
            sourcePageUrl: "https://www.pixiv.net/artworks/11920451",
            pixelWidth: 3840,
            pixelHeight: 2160,
            reason: reasonTouhou
        )
        let candCrossSiteRepost = RecommendationCandidate(
            uniqueKey: "danbooru:908070",
            platform: .web,
            siteBadge: "Danbooru",
            artworkId: "908070",
            upstreamPixivId: "11920451",
            title: "Cross-site Pixiv Repost",
            previewImageUrl: "https://example.com/dan_prev.jpg",
            originalImageUrl: "https://example.com/dan_orig.png",
            sourcePageUrl: "https://danbooru.donmai.us/posts/908070",
            pixelWidth: 3840,
            pixelHeight: 2160,
            reason: reasonTouhou
        )
        let candKonachan = RecommendationCandidate(
            uniqueKey: "konachan:368912",
            platform: .konachan,
            siteBadge: "Konachan",
            artworkId: "368912",
            title: "Frieren Starry",
            previewImageUrl: "https://example.com/kona_prev.jpg",
            originalImageUrl: "https://example.com/kona_orig.jpg",
            sourcePageUrl: "https://konachan.com/post/show/368912",
            pixelWidth: 3840,
            pixelHeight: 2160,
            reason: reasonTouhou
        )
        let candWallhaven = RecommendationCandidate(
            uniqueKey: "wallhaven:x1vpjl",
            platform: .wallhaven,
            siteBadge: "Wallhaven",
            artworkId: "x1vpjl",
            title: "动漫插画 · 1080P (#x1vpjl)",
            tags: ["动漫插画", "1080P"],
            previewImageUrl: "https://example.com/wh_prev.jpg",
            originalImageUrl: "https://example.com/wh_orig.jpg",
            sourcePageUrl: "https://wallhaven.cc/w/x1vpjl",
            pixelWidth: 1920,
            pixelHeight: 1080,
            reason: reasonTouhou
        )
        let candUnsaved = RecommendationCandidate(
            uniqueKey: "pixiv:99999999",
            platform: .pixiv,
            siteBadge: "Pixiv",
            artworkId: "99999999",
            title: "尚未入库作品",
            previewImageUrl: "https://example.com/new_prev.jpg",
            originalImageUrl: "https://example.com/new_orig.png",
            sourcePageUrl: "https://www.pixiv.net/artworks/99999999",
            pixelWidth: 3840,
            pixelHeight: 2160,
            reason: reasonTouhou
        )

        // 1. 即使跨重启清空了会话字典，Pixiv 直连、跨站上游 Pixiv ID、本地文件名推断的 Konachan 与 Wallhaven 均能 100% 持久匹配到图库实体
        XCTAssertEqual(coord.existingLibraryWallpaperId(for: candPixiv), pxWallpaper.id)
        XCTAssertEqual(coord.existingLibraryWallpaperId(for: candCrossSiteRepost), pxWallpaper.id)
        XCTAssertEqual(coord.existingLibraryWallpaperId(for: candKonachan), konaLocalFileWallpaper.id)
        XCTAssertEqual(coord.existingLibraryWallpaperId(for: candWallhaven), whWallpaper.id)
        XCTAssertNil(coord.existingLibraryWallpaperId(for: candUnsaved))
        XCTAssertEqual(coord.containingAlbumNames(for: konaLocalFileWallpaper.id), ["东方与芙莉莲精选"])

        // 2. 当用户将某张已入库壁纸移入全局屏蔽或从图库删除后，「已入库」标记必须自动即时解除，绝不残留幽灵状态
        whWallpaper.isGlobalBlocked = true
        try? coord.modelContext.save()
        coord.reloadAllDataFromStore()
        XCTAssertNil(coord.existingLibraryWallpaperId(for: candWallhaven))

        coord.modelContext.delete(pxWallpaper)
        try? coord.modelContext.save()
        coord.reloadAllDataFromStore()
        XCTAssertNil(coord.existingLibraryWallpaperId(for: candPixiv))

        // 3. 验证右上角菜单可降权标签提取：彻底过滤 "1080P" 与 "动漫插画" 伪标签，精准置顶 anchorTag "东方 Project"
        XCTAssertEqual(candWallhaven.meaningfulDislikeMenuTags(), ["东方 Project"])
        XCTAssertEqual(candPixiv.meaningfulDislikeMenuTags(maxCount: 3), ["东方 Project", "星空", "少女"])
    }

    // MARK: - 14. 高并发 Vision 画风排斥特征提取零死锁回归压力测试（防 Cooperative Thread Pool 耗尽自锁）

    func testHighConcurrencyVisionStylePenaltyZeroDeadlock() async throws {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctxA = CGContext(
            data: nil,
            width: 128,
            height: 128,
            bitsPerComponent: 8,
            bytesPerRow: 128 * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ), let ctxB = CGContext(
            data: nil,
            width: 128,
            height: 128,
            bitsPerComponent: 8,
            bytesPerRow: 128 * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            XCTFail("无法创建测试位图上下文")
            return
        }

        ctxA.setFillColor(red: 0.15, green: 0.25, blue: 0.55, alpha: 1.0)
        ctxA.fill(CGRect(x: 0, y: 0, width: 128, height: 128))
        ctxA.setFillColor(red: 0.90, green: 0.70, blue: 0.30, alpha: 1.0)
        ctxA.fillEllipse(in: CGRect(x: 24, y: 24, width: 80, height: 80))

        ctxB.setFillColor(red: 0.16, green: 0.26, blue: 0.54, alpha: 1.0)
        ctxB.fill(CGRect(x: 0, y: 0, width: 128, height: 128))
        ctxB.setFillColor(red: 0.88, green: 0.68, blue: 0.32, alpha: 1.0)
        ctxB.fillEllipse(in: CGRect(x: 26, y: 26, width: 76, height: 76))

        let protoCG = try XCTUnwrap(ctxA.makeImage())
        let candidateCG = try XCTUnwrap(ctxB.makeImage())

        let archive = DislikeSteeringEngine.computeArchivedFeaturePrint(from: protoCG)
        let unarchived = archive.flatMap { DislikeSteeringEngine.unarchiveFeaturePrint(from: $0) }
        let protoModel = NegativeVisualStylePrototype(
            candidateKey: "pixiv:proto_deadlock_test",
            featurePrintArchive: archive,
            standardColor: .blue,
            brightness: .dark,
            warmth: .cool,
            isLowComplexityOrFlat: false,
            styleAmplification: 1.2
        )
        let resolvedList = [
            DislikeSteeringEngine.ResolvedVisualPrototype(proto: protoModel, print: unarchived, strength: 1.0)
        ]

        // 并发扇出 48 个远超 CPU 核心数的 Vision 画风距离任务，同时夹杂普通 Swift async 任务，验证协作式线程池 100% 畅通无死锁
        let scores: [Double] = await withTaskGroup(of: Double.self) { group in
            for _ in 0..<48 {
                group.addTask {
                    await DislikeSteeringEngine.computeVisualStylePrototypePenaltyAsync(
                        for: candidateCG,
                        resolvedPrototypes: resolvedList
                    )
                }
            }
            var results: [Double] = []
            for await val in group {
                results.append(val)
            }
            return results
        }

        XCTAssertEqual(scores.count, 48)
        XCTAssertTrue(scores.allSatisfy { $0 > 0.0 && $0 <= 28.0 })
    }

    // MARK: - 15. Pixiv 高收藏日文标签桥、搜索响应解析、多平台热度徽章与轻提示点击关闭测试

    @MainActor
    func testPixivHighBookmarkTagBridgePopularityBadgesAndToastDismissal() throws {
        // 1. 验证本地中/英/日标签 -> Pixiv 权威日文主标签映射桥
        XCTAssertEqual(AnimeTagKnowledgeBase.reversePixivQueryTag(for: "东方Project"), "東方Project")
        XCTAssertEqual(AnimeTagKnowledgeBase.reversePixivQueryTag(for: "touhou"), "東方Project")
        XCTAssertEqual(AnimeTagKnowledgeBase.reversePixivQueryTag(for: "蔚蓝档案"), "ブルーアーカイブ")
        XCTAssertEqual(AnimeTagKnowledgeBase.reversePixivQueryTag(for: "芙莉莲"), "フリーレン")
        XCTAssertEqual(AnimeTagKnowledgeBase.reversePixivQueryTag(for: "初音未来"), "初音ミク")
        XCTAssertEqual(AnimeTagKnowledgeBase.reversePixivQueryTag(for: "璀璨星空"), "星空")
        XCTAssertEqual(AnimeTagKnowledgeBase.reversePixivQueryTag(for: "ブルーアーカイブ"), "ブルーアーカイブ")

        // 2. 验证 Danbooru Wiki other_names 动态遴选纯净日文主名（剔除韩文、生诞祭噪音与超短缩略词干扰）
        let baNames = ["ブルアカ", "ブルーアーカイブ", "블루아카이브", "BlueArchive", "ブルアカイラスト部"]
        XCTAssertEqual(RecommendationService.selectBestPixivJapaneseTag(fromOtherNames: baNames), "ブルーアーカイブ")

        let furinaNames = ["芙宁娜", "Furina", "푸리나", "フリーナ", "フリーナ生誕祭2025"]
        XCTAssertEqual(RecommendationService.selectBestPixivJapaneseTag(fromOtherNames: furinaNames), "フリーナ")

        // 3. 验证 Pixiv `/ajax/search/illustrations` 响应解析（合并 body.popular 殿堂榜 + body.illust.data 与 users入り 里程碑提取）
        let rawThumb = "https://i.pximg.net/c/250x250_80_a2/img-master/img/2026/08/10/00/00/00/12345001_p0_square1200.jpg"
        let searchJSON = """
        {
          "error": false,
          "body": {
            "popular": {
              "permanent": [
                {
                  "id": "12345001",
                  "title": "幻想郷の夜空",
                  "illustType": 0,
                  "xRestrict": 0,
                  "url": "\(rawThumb)",
                  "tags": ["東方Project", "博麗霊夢", "10000users入り"],
                  "userId": "1001",
                  "userName": "TohoMaster",
                  "width": 3840,
                  "height": 2160,
                  "aiType": 1
                }
              ],
              "recent": []
            },
            "illust": {
              "total": 93,
              "data": [
                {
                  "id": "12345002",
                  "title": "星降るミク",
                  "illustType": 0,
                  "xRestrict": 0,
                  "url": "\(rawThumb)",
                  "tags": ["VOCALOID", "初音ミク", "5000users入り"],
                  "userId": "1002",
                  "userName": "MikuPainter",
                  "width": 2560,
                  "height": 1440,
                  "aiType": 1
                }
              ]
            }
          }
        }
        """.data(using: .utf8)!

        let reason = RecommendationReason(kind: .characterOrIP, badgeText: "挚爱角色/IP", detailText: "测试")
        let parsedSearch = RecommendationService.parsePixivSearchResponse(
            fromJSON: searchJSON,
            milestoneHint: 5000,
            reason: reason,
            primaryHexHint: "#203050",
            clusterId: "char_touhou"
        )
        XCTAssertEqual(parsedSearch.count, 2)
        XCTAssertEqual(parsedSearch[0].rawFavoritesCount, 10_000)
        XCTAssertEqual(parsedSearch[0].compactPopularityLabel, "★ 1w+ 收藏")
        XCTAssertEqual(parsedSearch[1].rawFavoritesCount, 5_000)
        XCTAssertEqual(parsedSearch[1].compactPopularityLabel, "★ 5000+ 收藏")

        // 4. 验证 Wallhaven / Danbooru / Konachan 原站热度徽章格式化与殿堂高赞打分区分度
        let highPopWH = RecommendationCandidate(
            uniqueKey: "wallhaven:high01",
            platform: .wallhaven,
            siteBadge: "Wallhaven",
            artworkId: "high01",
            title: "高赞风景",
            previewImageUrl: "https://example.com/h1.jpg",
            originalImageUrl: "https://example.com/h1.png",
            sourcePageUrl: "https://wallhaven.cc/w/high01",
            pixelWidth: 3840,
            pixelHeight: 2160,
            popularityCount: 344 * 14,
            rawFavoritesCount: 344,
            rawViewsCount: 22_885,
            reason: reason
        )
        XCTAssertEqual(highPopWH.compactPopularityLabel, "♥ 344 · 2.3w")
        XCTAssertEqual(highPopWH.detailedPopularityLabel, "♥ 344 收藏 · 👁 2.3w 浏览")

        let lowPopWH = RecommendationCandidate(
            uniqueKey: "wallhaven:low02",
            platform: .wallhaven,
            siteBadge: "Wallhaven",
            artworkId: "low02",
            title: "冷门旧图",
            previewImageUrl: "https://example.com/l2.jpg",
            originalImageUrl: "https://example.com/l2.png",
            sourcePageUrl: "https://wallhaven.cc/w/low02",
            pixelWidth: 3840,
            pixelHeight: 2160,
            popularityCount: 15,
            rawFavoritesCount: 12,
            rawViewsCount: 300,
            reason: reason
        )

        let profile = UserTasteProfileBuilder.buildProfile(wallpapers: [])
        let ranked = RecommendationService.filterScoreAndDiversify(
            candidates: [lowPopWH, parsedSearch[0], highPopWH],
            profile: profile,
            ownership: LocalLibraryOwnershipIndex(wallpapers: []),
            feedback: RecommendationFeedbackStore(),
            filterAI: true,
            strictScreenAspect: false,
            popularityStrategy: .hallOfFame,
            excludeRecentDailyExposures: false
        )
        XCTAssertEqual(ranked.first?.uniqueKey, "pixiv:12345001")
        XCTAssertEqual(ranked.last?.uniqueKey, "wallhaven:low02")
        XCTAssertGreaterThan((ranked.first?.score ?? 0) - (ranked.last?.score ?? 0), 12.0)

        // 5. 验证轻提示 Toast 单击即刻关闭 & 单卡点「👎 不喜欢 / 恢复」默认零重复底部提示条遮挡
        let coord = AppCoordinator(inMemoryOnly: true)
        coord.injectDiscoverStateForTesting(dailyCandidates: parsedSearch, isRead: true)
        XCTAssertNil(coord.toastMessage)

        coord.toggleSoftDislikeCandidate(parsedSearch[0])
        XCTAssertTrue(coord.isCandidateSoftDisliked(parsedSearch[0]))
        XCTAssertNil(coord.toastMessage, "单卡已显示原位毛玻璃蒙版，默认不应重复弹出底部 Toast 阻挡连点")

        coord.showToast("已无损存入本地图库")
        XCTAssertEqual(coord.toastMessage, "已无损存入本地图库")
        coord.dismissToast()
        XCTAssertNil(coord.toastMessage, "点击提示条后应立即收起消失")
    }

    // MARK: - 16. 同一标签单次推荐最多 2 张硬上限（跨中/英/日同义标签对齐 + 泛词/外貌辅助词零误杀）测试

    func testMaxTwoRecommendationsPerTagAcrossLanguagesAndGenericExemption() {
        // 1. 验证中 / 英 / 日同义角色、作品 IP 与场景主题词全部对齐到完全相同的配额键
        let frierenZh = AnimeTagKnowledgeBase.canonicalRecommendationQuotaTagKey(for: "芙莉莲")
        let frierenJp = AnimeTagKnowledgeBase.canonicalRecommendationQuotaTagKey(for: "フリーレン")
        let frierenEnShort = AnimeTagKnowledgeBase.canonicalRecommendationQuotaTagKey(for: "frieren")
        let frierenEnFull = AnimeTagKnowledgeBase.canonicalRecommendationQuotaTagKey(for: "frieren_(sousou_no_frieren)")
        let frierenAnchor = AnimeTagKnowledgeBase.canonicalRecommendationQuotaTagKey(for: "#芙莉莲", isExplicitAnchor: true)
        XCTAssertNotNil(frierenZh)
        XCTAssertEqual(frierenZh, frierenJp)
        XCTAssertEqual(frierenZh, frierenEnShort)
        XCTAssertEqual(frierenZh, frierenEnFull)
        XCTAssertEqual(frierenZh, frierenAnchor)

        let baZh = AnimeTagKnowledgeBase.canonicalRecommendationQuotaTagKey(for: "蔚蓝档案")
        let baJp = AnimeTagKnowledgeBase.canonicalRecommendationQuotaTagKey(for: "ブルーアーカイブ")
        let baEn = AnimeTagKnowledgeBase.canonicalRecommendationQuotaTagKey(for: "blue_archive")
        XCTAssertNotNil(baZh)
        XCTAssertEqual(baZh, baJp)
        XCTAssertEqual(baZh, baEn)

        let starZh = AnimeTagKnowledgeBase.canonicalRecommendationQuotaTagKey(for: "璀璨星空")
        let starJp = AnimeTagKnowledgeBase.canonicalRecommendationQuotaTagKey(for: "星空")
        let starEn = AnimeTagKnowledgeBase.canonicalRecommendationQuotaTagKey(for: "starry_sky")
        XCTAssertNotNil(starZh)
        XCTAssertEqual(starZh, starJp)
        XCTAssertEqual(starZh, starEn)

        // 2. 验证分辨率伪标签、顶层题材分类大词、结构泛词与非锚点外貌修饰词自动豁免
        XCTAssertNil(AnimeTagKnowledgeBase.canonicalRecommendationQuotaTagKey(for: "4K"))
        XCTAssertNil(AnimeTagKnowledgeBase.canonicalRecommendationQuotaTagKey(for: "动漫插画", isExplicitAnchor: false))
        XCTAssertNil(AnimeTagKnowledgeBase.canonicalRecommendationQuotaTagKey(for: "少女", isExplicitAnchor: false))
        XCTAssertNil(AnimeTagKnowledgeBase.canonicalRecommendationQuotaTagKey(for: "女の子", isExplicitAnchor: false))
        XCTAssertNil(AnimeTagKnowledgeBase.canonicalRecommendationQuotaTagKey(for: "白发", isExplicitAnchor: false))
        // 当「白发」被显式作为推荐锚点标签（isExplicitAnchor == true）时，仍受配额管理
        XCTAssertNotNil(AnimeTagKnowledgeBase.canonicalRecommendationQuotaTagKey(for: "白发", isExplicitAnchor: true))

        // 3. 验证跨 5 位不同画师、不同图站的多语种「芙莉莲」候选在单次推荐中最多只保留最高分 2 张！
        let profile = UserTasteProfileBuilder.buildProfile(wallpapers: [])
        let ownership = LocalLibraryOwnershipIndex(wallpapers: [])
        let feedback = RecommendationFeedbackStore()

        let reasonFrieren = RecommendationReason(
            kind: .characterOrIP,
            badgeText: "挚爱角色/IP · #芙莉莲",
            detailText: "测试",
            anchorTag: "芙莉莲"
        )
        let reasonCollab = RecommendationReason(
            kind: .collaborativeStyle,
            badgeText: "同画风推荐",
            detailText: "测试"
        )

        func makeCandidate(
            id: String,
            platform: WallpaperSourcePlatform,
            badge: String,
            artist: String,
            tags: [String],
            pop: Int,
            reason: RecommendationReason
        ) -> RecommendationCandidate {
            RecommendationCandidate(
                uniqueKey: "\(badge.lowercased()):\(id)",
                platform: platform,
                siteBadge: badge,
                artworkId: id,
                title: "Test_\(id)",
                authorName: artist,
                authorId: artist,
                tags: tags,
                previewImageUrl: "https://example.com/\(id)_p.jpg",
                originalImageUrl: "https://example.com/\(id)_o.png",
                sourcePageUrl: "https://example.com/\(id)",
                pixelWidth: 3840,
                pixelHeight: 2160,
                popularityCount: pop,
                reason: reason
            )
        }

        let multiSiteSameTagPool: [RecommendationCandidate] = [
            makeCandidate(id: "f1", platform: .pixiv, badge: "Pixiv", artist: "Artist_1", tags: ["フリーレン", "女の子"], pop: 30_000, reason: reasonCollab),
            makeCandidate(id: "f2", platform: .web, badge: "Danbooru", artist: "Artist_2", tags: ["芙莉莲", "少女"], pop: 18_000, reason: reasonFrieren),
            makeCandidate(id: "f3", platform: .konachan, badge: "Konachan", artist: "Artist_3", tags: ["frieren_(sousou_no_frieren)"], pop: 9_000, reason: reasonFrieren),
            makeCandidate(id: "f4", platform: .pixiv, badge: "Pixiv", artist: "Artist_4", tags: ["フリーレン"], pop: 5_000, reason: reasonFrieren),
            makeCandidate(id: "f5", platform: .wallhaven, badge: "Wallhaven", artist: "Artist_5", tags: ["动漫插画", "4K"], pop: 4_000, reason: reasonFrieren),
            // 其他不同角色的候选（即使共享非锚点辅助外貌标签「白发」，也不应误杀不同作品角色）
            makeCandidate(id: "s1", platform: .web, badge: "Danbooru", artist: "Artist_6", tags: ["砂狼白子", "白发", "少女"], pop: 12_000, reason: reasonCollab),
            makeCandidate(id: "n1", platform: .web, badge: "Danbooru", artist: "Artist_7", tags: ["2B (尼尔)", "白发", "少女"], pop: 11_000, reason: reasonCollab),
            // Wallhaven 破茧探索候选（共享大类词「动漫插画」与分辨率词「4K」，绝不应被误判限流）
            makeCandidate(id: "w1", platform: .wallhaven, badge: "Wallhaven", artist: "WH_1", tags: ["动漫插画", "4K"], pop: 6_000, reason: reasonCollab),
            makeCandidate(id: "w2", platform: .wallhaven, badge: "Wallhaven", artist: "WH_2", tags: ["动漫插画", "4K"], pop: 5_800, reason: reasonCollab),
            makeCandidate(id: "w3", platform: .wallhaven, badge: "Wallhaven", artist: "WH_3", tags: ["动漫插画", "4K"], pop: 5_500, reason: reasonCollab)
        ]

        let diversified = RecommendationService.filterScoreAndDiversify(
            candidates: multiSiteSameTagPool,
            profile: profile,
            ownership: ownership,
            feedback: feedback,
            filterAI: true,
            strictScreenAspect: false,
            excludeRecentDailyExposures: false,
            maxPerArtist: 3,
            maxPerTag: 2,
            maxResults: 18
        )

        // 5 张跨站跨语种的芙莉莲作品严格只保留最高分的 2 张（f1 与 f2）
        let frierenPicked = diversified.filter { $0.artworkId.hasPrefix("f") }
        XCTAssertEqual(frierenPicked.count, 2)
        XCTAssertEqual(Set(frierenPicked.map(\.artworkId)), Set(["f1", "f2"]))

        // 即使算上已入选的芙莉莲，另外 2 位同样带「白发」辅助词的不同 IP 角色（砂狼白子、2B）及 3 张 Wallhaven 大类图全部正常保留
        let pickedIds = Set(diversified.map(\.artworkId))
        XCTAssertTrue(pickedIds.contains("s1"))
        XCTAssertTrue(pickedIds.contains("n1"))
        XCTAssertTrue(pickedIds.contains("w1"))
        XCTAssertTrue(pickedIds.contains("w2"))
        XCTAssertTrue(pickedIds.contains("w3"))
    }

    // MARK: - 17. 「以图寻觅」全源种子构建、接力历史回退栈、静默逆向溯源融合与显式标签锁定配额豁免测试

    @MainActor
    func testAllSourceSeedDescriptorsHistoryChainAndBridgeProvenanceMerge() async throws {
        let coord = AppCoordinator(inMemoryOnly: true)

        // 1. 纯本地无 ID 壁纸作为初始种子 -> 模拟后台逆向识图命中 Pixiv 原作后无损融合血统
        let rawLocalWP = WallpaperItem(
            title: "IMG_9021",
            filePath: "/tmp/img_9021.png",
            fileHash: "hash_local_9021",
            fileSizeBytes: 5_200_000,
            storageType: .managed,
            pixelWidth: 3840,
            pixelHeight: 2160,
            primaryHex: "#243B6B",
            standardColor: .blue,
            brightness: .dark,
            warmth: .cool,
            styleCategory: .anime,
            tags: [
                WallpaperTagEntry(name: "璀璨星空", source: .vision),
                WallpaperTagEntry(name: "4K", source: .manual)
            ],
            isAnalyzed: true,
            sourcePlatform: .local
        )
        let initialSeed = SeedWallpaperDescriptor(from: rawLocalWP)
        XCTAssertFalse(initialSeed.hasUpstreamPlatformIdentity)
        XCTAssertFalse(initialSeed.hasArtistIdentity)
        // 分辨率伪标签 "4K" 自动从可交互特征芯片中剔除
        XCTAssertEqual(initialSeed.selectableAnchorTags().map(\.name), ["璀璨星空"])

        let bridgedMatch = OriginalSearchMatch(
            engineBadge: "Pixiv 原始出处",
            similarityPercent: 96,
            title: "葬送の星空",
            authorName: "星海画师",
            authorId: "889900",
            platform: .pixiv,
            artworkId: "11882233",
            sourcePageUrl: "https://www.pixiv.net/artworks/11882233",
            tags: ["frieren", "sousou_no_frieren", "starry_sky"]
        )
        let enrichedSeed = initialSeed.mergingBridgedProvenance(
            from: bridgedMatch,
            extraTags: ["魔法少女"],
            bridgedTitle: "葬送の星空"
        )
        XCTAssertEqual(enrichedSeed.resolvedPixivId, "11882233")
        XCTAssertEqual(enrichedSeed.authorName, "星海画师")
        XCTAssertEqual(enrichedSeed.authorId, "889900")
        XCTAssertEqual(enrichedSeed.title, "葬送の星空")
        XCTAssertTrue(enrichedSeed.hasUpstreamPlatformIdentity)
        XCTAssertTrue(enrichedSeed.hasArtistIdentity)
        XCTAssertEqual(enrichedSeed.bridgeStatus, .bridged("已自动关联 Pixiv #11882233"))
        let enrichedChipNames = enrichedSeed.selectableAnchorTags().map(\.name)
        XCTAssertTrue(enrichedChipNames.contains("芙莉莲"))

        // 2. 验证推荐卡片「顺藤摸瓜」连续接力探索与历史栈回退
        coord.activateSimilarSeed(enrichedSeed, pushCurrentToHistory: false)
        XCTAssertEqual(coord.discoverFeedMode, .similarSeed)
        XCTAssertFalse(coord.canGoBackSimilarSeedHistory)

        let relayCandidate = RecommendationCandidate(
            uniqueKey: "pixiv:22334455",
            platform: .pixiv,
            siteBadge: "Pixiv",
            artworkId: "22334455",
            title: "苍月下的旅途",
            authorName: "月影画师",
            authorId: "776655",
            tags: ["芙莉莲", "璀璨星空", "水彩"],
            previewImageUrl: "https://example.com/22334455_p.jpg",
            originalImageUrl: "https://example.com/22334455_o.png",
            sourcePageUrl: "https://www.pixiv.net/artworks/22334455",
            pixelWidth: 3840,
            pixelHeight: 2160,
            primaryHexHint: "#1E3058",
            reason: RecommendationReason(kind: .similarToSeed, badgeText: "同画风", detailText: "测试")
        )
        coord.exploreSimilarStyle(for: relayCandidate)
        XCTAssertTrue(coord.canGoBackSimilarSeedHistory)
        XCTAssertEqual(coord.similarSeedDescriptor?.resolvedPixivId, "22334455")
        XCTAssertEqual(coord.similarSeedDescriptor?.originKind, .discoverCandidate("pixiv:22334455"))

        // 切换特征标签胶囊开关与恢复全选
        XCTAssertTrue(coord.isSeedAnchorTagActive("芙莉莲"))
        coord.toggleSeedAnchorTag("芙莉莲")
        XCTAssertFalse(coord.isSeedAnchorTagActive("芙莉莲"))
        XCTAssertTrue(coord.isSeedAnchorTagActive("璀璨星空"))
        coord.resetSeedAnchorTagsToAll()
        XCTAssertNil(coord.similarActiveAnchorTags)

        // 回退至上一张种子
        coord.popPreviousSimilarSeed()
        XCTAssertEqual(coord.similarSeedDescriptor?.resolvedPixivId, "11882233")
        XCTAssertFalse(coord.canGoBackSimilarSeedHistory)

        // 3. 验证剪贴板位图粘贴生成零污染外部种子
        let testPB = NSPasteboard.withUniqueName()
        testPB.clearContents()
        let testImg = NSImage(size: NSSize(width: 160, height: 90), flipped: false) { rect in
            NSColor(calibratedRed: 0.14, green: 0.28, blue: 0.62, alpha: 1.0).setFill()
            rect.fill()
            return true
        }
        if let tiff = testImg.tiffRepresentation,
           let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            testPB.setData(png, forType: .png)
        }
        let pasted = coord.exploreSimilarFromPasteboard(testPB)
        XCTAssertTrue(pasted)
        for _ in 0..<25 {
            if coord.similarSeedDescriptor?.originKind == .externalImage { break }
            try? await Task.sleep(nanoseconds: 40_000_000)
        }
        XCTAssertEqual(coord.similarSeedDescriptor?.originKind, .externalImage)
        XCTAssertEqual(coord.wallpapers.count, 0, "粘贴外部图片寻觅相似推荐绝不能污染本地图库")

        // 4. 验证当用户显式锁定唯一角色锚点芯片时，豁免该显式锚点自身 2 张上限，同时其余伴随子标签继续严格限制 <= 2 张
        let profile = UserTasteProfileBuilder.buildProfile(wallpapers: [])
        let ownership = LocalLibraryOwnershipIndex(wallpapers: [])
        let feedback = RecommendationFeedbackStore()
        let reason = RecommendationReason(kind: .similarToSeed, badgeText: "相似元素", detailText: "测试", anchorTag: "芙莉莲")
        let explicitKey = try XCTUnwrap(AnimeTagKnowledgeBase.canonicalRecommendationQuotaTagKey(for: "芙莉莲", isExplicitAnchor: true))

        let lockedPool: [RecommendationCandidate] = (1...5).map { idx in
            // 前 3 张同时带伴随子标签「璀璨星空」，后 2 张带伴随子标签「花海」
            let subTag = idx <= 3 ? "璀璨星空" : "花海"
            return RecommendationCandidate(
                uniqueKey: "pixiv:lock_\(idx)",
                platform: .pixiv,
                siteBadge: "Pixiv",
                artworkId: "9000\(idx)",
                title: "Locked_\(idx)",
                authorName: "Artist_\(idx)",
                authorId: "u\(idx)",
                tags: ["芙莉莲", subTag],
                previewImageUrl: "https://example.com/\(idx).jpg",
                originalImageUrl: "https://example.com/\(idx).png",
                sourcePageUrl: "https://www.pixiv.net/artworks/9000\(idx)",
                pixelWidth: 3840,
                pixelHeight: 2160,
                popularityCount: 10_000 - idx * 500,
                reason: reason
            )
        }

        let seedCtx = SeedScoringContext(seed: enrichedSeed, focusMode: .comprehensive, activeAnchorTags: ["芙莉莲"])
        let rankedLocked = RecommendationService.filterScoreAndDiversify(
            candidates: lockedPool,
            profile: profile,
            ownership: ownership,
            feedback: feedback,
            filterAI: true,
            strictScreenAspect: false,
            excludeRecentDailyExposures: false,
            maxPerArtist: 3,
            maxPerTag: 2,
            maxResults: 10,
            seedContext: seedCtx,
            exemptQuotaTagKeys: [explicitKey]
        )
        // 主锁定词「芙莉莲」突破 2 张（共入选 4 张），而伴随子标签「璀璨星空」（3 张候选）严格被卡在最多 2 张！
        XCTAssertEqual(rankedLocked.count, 4)
        let starryCount = rankedLocked.filter { $0.tags.contains("璀璨星空") }.count
        XCTAssertEqual(starryCount, 2)
    }

    // MARK: - 18. 端侧 Vision 神经视觉与色板精排评估 + 本地图库相似存量壁纸多视角配对测试

    @MainActor
    func testSeedCentricVisualEvaluationAndLocalSimilarWallpaperMatching() async throws {
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        func makeTestCGImage(r: CGFloat, g: CGFloat, b: CGFloat, drawGrid: Bool) -> CGImage? {
            guard let ctx = CGContext(
                data: nil,
                width: 128,
                height: 128,
                bitsPerComponent: 8,
                bytesPerRow: 128 * 4,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return nil }
            ctx.setFillColor(red: r, green: g, blue: b, alpha: 1.0)
            ctx.fill(CGRect(x: 0, y: 0, width: 128, height: 128))
            if drawGrid {
                ctx.setFillColor(red: min(1.0, r + 0.35), green: min(1.0, g + 0.35), blue: min(1.0, b + 0.25), alpha: 1.0)
                for i in stride(from: 8, to: 120, by: 24) {
                    ctx.fillEllipse(in: CGRect(x: i, y: i, width: 18, height: 18))
                }
            } else {
                ctx.setFillColor(red: 0.95, green: 0.85, blue: 0.15, alpha: 1.0)
                ctx.fill(CGRect(x: 4, y: 56, width: 120, height: 16))
            }
            return ctx.makeImage()
        }

        let seedCG = try XCTUnwrap(makeTestCGImage(r: 0.12, g: 0.25, b: 0.58, drawGrid: true))
        let closeBlueCG = try XCTUnwrap(makeTestCGImage(r: 0.14, g: 0.27, b: 0.60, drawGrid: true))
        let distantRedCG = try XCTUnwrap(makeTestCGImage(r: 0.78, g: 0.15, b: 0.12, drawGrid: false))

        let rawSeedArchive = await DislikeSteeringEngine.computeArchivedFeaturePrintAsync(from: seedCG)
        let unwrappedArchive = try XCTUnwrap(rawSeedArchive)
        let seedPrint = try XCTUnwrap(DislikeSteeringEngine.unarchiveFeaturePrint(from: unwrappedArchive))

        let closeEval = await DislikeSteeringEngine.evaluateCandidateVisualsAsync(
            for: closeBlueCG,
            resolvedPrototypes: [],
            seedPrint: seedPrint,
            seedColor: .blue,
            seedBrightness: .dark,
            seedWarmth: .cool,
            seedPrimaryHex: "#1F4094"
        )
        let distantEval = await DislikeSteeringEngine.evaluateCandidateVisualsAsync(
            for: distantRedCG,
            resolvedPrototypes: [],
            seedPrint: seedPrint,
            seedColor: .blue,
            seedBrightness: .dark,
            seedWarmth: .cool,
            seedPrimaryHex: "#1F4094"
        )

        XCTAssertGreaterThan(closeEval.seedVisualSimilarity, distantEval.seedVisualSimilarity)
        XCTAssertGreaterThan(closeEval.colorMoodSimilarity, 0.80)
        XCTAssertLessThan(distantEval.colorMoodSimilarity, 0.35)

        // 验证本地图库相似存量匹配器（排除种子自身及同源副本，支持综合/同画师/同色调三视角切换）
        let seedWP = WallpaperItem(
            title: "夜空基准图",
            filePath: "/tmp/seed.png",
            fileHash: "seed_hash_01",
            fileSizeBytes: 4_000_000,
            storageType: .managed,
            pixelWidth: 3840,
            pixelHeight: 2160,
            primaryHex: "#1E3A7A",
            standardColor: .blue,
            brightness: .dark,
            warmth: .cool,
            styleCategory: .anime,
            tags: [
                WallpaperTagEntry(name: "芙莉莲", source: .character),
                WallpaperTagEntry(name: "璀璨星空", source: .vision)
            ],
            isAnalyzed: true,
            sourcePlatform: .pixiv,
            authorName: "画师A",
            authorId: "501",
            artworkId: "100001"
        )
        let dupCopyWP = WallpaperItem(
            title: "同源重复副本",
            filePath: "/tmp/seed_dup.png",
            fileHash: "seed_hash_dup",
            fileSizeBytes: 3_000_000,
            storageType: .external,
            pixelWidth: 1920,
            pixelHeight: 1080,
            primaryHex: "#1E3A7A",
            standardColor: .blue,
            brightness: .dark,
            warmth: .cool,
            styleCategory: .anime,
            isAnalyzed: true,
            sourcePlatform: .pixiv,
            authorName: "画师A",
            authorId: "501",
            artworkId: "100001"
        )
        let sameArtistWP = WallpaperItem(
            title: "画师A的暖阳新作",
            filePath: "/tmp/artist_a2.png",
            fileHash: "hash_a2",
            fileSizeBytes: 5_000_000,
            storageType: .managed,
            pixelWidth: 3840,
            pixelHeight: 2160,
            primaryHex: "#D97A36",
            standardColor: .orange,
            brightness: .light,
            warmth: .warm,
            styleCategory: .anime,
            tags: [WallpaperTagEntry(name: "夕阳", source: .vision)],
            isAnalyzed: true,
            sourcePlatform: .pixiv,
            authorName: "画师A",
            authorId: "501",
            artworkId: "100002"
        )
        let colorTwinWP = WallpaperItem(
            title: "深蓝星海双屏副图",
            filePath: "/tmp/blue_twin.png",
            fileHash: "hash_blue",
            fileSizeBytes: 5_000_000,
            storageType: .managed,
            pixelWidth: 3840,
            pixelHeight: 2160,
            primaryHex: "#203D7E",
            standardColor: .blue,
            brightness: .dark,
            warmth: .cool,
            styleCategory: .anime,
            tags: [WallpaperTagEntry(name: "璀璨星空", source: .vision)],
            isAnalyzed: true,
            sourcePlatform: .pixiv,
            authorName: "画师B",
            authorId: "602",
            artworkId: "200099"
        )
        let unrelatedWP = WallpaperItem(
            title: "极简纯白几何",
            filePath: "/tmp/white_min.png",
            fileHash: "hash_white",
            fileSizeBytes: 1_000_000,
            storageType: .managed,
            pixelWidth: 2560,
            pixelHeight: 1440,
            primaryHex: "#F5F5F5",
            standardColor: .white,
            brightness: .light,
            warmth: .neutral,
            styleCategory: .minimalist,
            isAnalyzed: true
        )

        let seedDesc = SeedWallpaperDescriptor(from: seedWP)
        let library = [seedWP, dupCopyWP, sameArtistWP, colorTwinWP, unrelatedWP]

        let artistMatches = RecommendationService.findLocalSimilarWallpapers(
            for: seedDesc,
            in: library,
            focusMode: .sameArtist
        )
        XCTAssertEqual(artistMatches.map(\.wallpaperId), [sameArtistWP.id], "同画师模式应排除种子自身与同 Pixiv ID 重复副本，仅命中同画师其他作品")

        let moodMatches = RecommendationService.findLocalSimilarWallpapers(
            for: seedDesc,
            in: library,
            focusMode: .colorAndMood
        )
        XCTAssertEqual(moodMatches.first?.wallpaperId, colorTwinWP.id, "同色调搭子模式应将深蓝冷调星空副屏壁纸排在榜首")
        XCTAssertFalse(moodMatches.contains(where: { $0.wallpaperId == unrelatedWP.id }))
    }

    // MARK: - 13. 反稚嫩草稿门控、畸形人体比例精准拦截（不误伤协调性感）与端侧纯画风流形测试

    func testCraftsmanshipGatesExtremeProportionFilterAndPureStyleManifold() throws {
        // 1. 验证畸形夸张身体比例精准拦截，且绝不误伤正常协调的游戏原生性感比例
        XCTAssertTrue(
            RecommendationService.containsDiscomfortingExtremeProportion(
                title: "Atago Hyper",
                tags: ["アズールレーン", "超乳"]
            )
        )
        XCTAssertTrue(
            RecommendationService.containsDiscomfortingExtremeProportion(
                title: "Overblown",
                tags: [],
                rawGeneralTokens: ["1girl", "gigantic_breasts", "bikini"]
            )
        )
        XCTAssertTrue(
            RecommendationService.containsDiscomfortingExtremeProportion(
                title: "Headless Closeup",
                tags: [],
                rawGeneralTokens: ["ass_focus", "close-up", "out_of_frame"]
            )
        )
        XCTAssertTrue(
            RecommendationService.containsDiscomfortingExtremeProportion(
                title: "Broken Pose",
                tags: [],
                rawGeneralTokens: ["1girl", "bad_proportions"]
            )
        )

        // 协调唯美性感元素（如光辉原生丰满身材、泳装、丝袜、乳沟）必须 100% 正常放行，零误伤！
        XCTAssertFalse(
            RecommendationService.containsDiscomfortingExtremeProportion(
                title: "光辉大师姐",
                tags: ["碧蓝航线", "光辉", "水着", "巨乳", "魅惑の谷間"],
                rawGeneralTokens: ["1girl", "large_breasts", "cleavage", "swimsuit", "thighhighs", "looking_at_viewer", "smile"]
            )
        )

        // 2. 验证稚嫩速涂、1小时限时草稿、白底立绘与练习稿全链路封杀
        for noisyTitleOrTag in ["夜空落書き", "光辉 rkgk", "ワンドロ練習", "ラフ画", "フリー立ち絵"] {
            XCTAssertTrue(
                RecommendationService.isAmateurSketchOrNonWallpaperDraft(title: noisyTitleOrTag, tags: []),
                "应当拦截草稿或白底立绘标识: \(noisyTitleOrTag)"
            )
        }
        XCTAssertTrue(
            RecommendationService.isAmateurSketchOrNonWallpaperDraft(
                title: "Alabama",
                tags: [],
                rawGeneralTokens: ["1girl", "simple_background", "grey_background"]
            )
        )
        XCTAssertFalse(
            RecommendationService.isAmateurSketchOrNonWallpaperDraft(
                title: "星降る夜のイラストリアス",
                tags: ["アズールレーン", "イラストリアス", "風景"],
                rawGeneralTokens: ["1girl", "scenery", "detailed_background", "depth_of_field"]
            )
        )

        // 3. 验证 Pixiv `/recommend/init` 真实 bookmarkCount、details.score 解析与低收藏新手作淘汰，以及「以图寻觅」原站协同防泛标签配额误杀
        let rawSquare = "https://i.pximg.net/c/250x250_80_a2/img-master/img/2026/08/01/00/00/00/130000001_p0_square1200.jpg"
        let recommendJSON = """
        {
          "error": false,
          "body": {
            "illusts": [
              {
                "id": "130000001",
                "title": "清透光影协同佳作 A",
                "illustType": 0,
                "xRestrict": 0,
                "url": "\(rawSquare)",
                "tags": ["アズールレーン", "イラストリアス"],
                "userId": "2001",
                "userName": "MasterA",
                "width": 3840,
                "height": 2160,
                "bookmarkCount": 6400,
                "viewCount": 42000,
                "aiType": 1
              },
              {
                "id": "130000002",
                "title": "清透光影协同佳作 B",
                "illustType": 0,
                "xRestrict": 0,
                "url": "\(rawSquare)",
                "tags": ["アズールレーン", "フォーミダブル"],
                "userId": "2002",
                "userName": "MasterB",
                "width": 3840,
                "height": 2160,
                "bookmarkCount": 5100,
                "viewCount": 36000,
                "aiType": 1
              },
              {
                "id": "130000003",
                "title": "清透光影协同佳作 C",
                "illustType": 0,
                "xRestrict": 0,
                "url": "\(rawSquare)",
                "tags": ["アズールレーン", "ユニコーン"],
                "userId": "2003",
                "userName": "MasterC",
                "width": 3840,
                "height": 2160,
                "bookmarkCount": 4800,
                "viewCount": 31000,
                "aiType": 1
              },
              {
                "id": "130000004",
                "title": "新手冷门涂鸦",
                "illustType": 0,
                "xRestrict": 0,
                "url": "\(rawSquare)",
                "tags": ["アズールレーン"],
                "userId": "2004",
                "userName": "Newbie",
                "width": 2400,
                "height": 1400,
                "bookmarkCount": 28,
                "viewCount": 900,
                "aiType": 1
              },
              {
                "id": "130000005",
                "title": "畸形比例测试",
                "illustType": 0,
                "xRestrict": 0,
                "url": "\(rawSquare)",
                "tags": ["アズールレーン", "超乳"],
                "userId": "2005",
                "userName": "FetishBot",
                "width": 3840,
                "height": 2160,
                "bookmarkCount": 8200,
                "viewCount": 95000,
                "aiType": 1
              }
            ],
            "details": {
              "130000001": { "score": 18.6, "methods": "user_collaborative" },
              "130000002": { "score": 15.2, "methods": "user_collaborative" },
              "130000003": { "score": 13.9, "methods": "user_collaborative" }
            }
          }
        }
        """.data(using: .utf8)!

        let collabReason = RecommendationReason(kind: .similarToSeed, badgeText: "同画风推荐", detailText: "协同")
        let parsedCollab = RecommendationService.parsePixivIllustSummaries(
            fromRecommendJSON: recommendJSON,
            reason: collabReason,
            primaryHexHint: "#2C4270",
            clusterId: "collab_style",
            sourceSeedId: "pixiv:132303364"
        )
        // 低收藏新手作 (#130000004) 与超乳畸形比例作 (#130000005) 必须被直接剔除，仅保留 3 张高画功协同佳作
        XCTAssertEqual(parsedCollab.map(\.artworkId), ["130000001", "130000002", "130000003"])
        XCTAssertEqual(parsedCollab[0].rawFavoritesCount, 6400)
        XCTAssertEqual(parsedCollab[0].collaborativeAffinityScore ?? 0, 18.6, accuracy: 0.01)

        // 当以《碧蓝航线》图片作种子寻觅相似时，上述 3 张原站协同佳作不应被 #碧蓝航线 的 maxPerTag=2 截断误杀，而泛标签直搜最多仅补 2 张
        let tagReason = RecommendationReason(kind: .similarToSeed, badgeText: "相似元素 · #碧蓝航线", detailText: "标签", anchorTag: "碧蓝航线")
        let tagFallbacks: [RecommendationCandidate] = (1...4).map { idx in
            RecommendationCandidate(
                uniqueKey: "pixiv:9900\(idx)",
                platform: .pixiv,
                siteBadge: "Pixiv",
                artworkId: "9900\(idx)",
                title: "泛标签作品 \(idx)",
                authorName: "TagArtist\(idx)",
                authorId: "80\(idx)",
                tags: ["碧蓝航线"],
                previewImageUrl: rawSquare,
                originalImageUrl: "https://www.pixiv.net/artworks/9900\(idx)",
                sourcePageUrl: "https://www.pixiv.net/artworks/9900\(idx)",
                pixelWidth: 2560,
                pixelHeight: 1440,
                popularityCount: 15_000,
                reason: tagReason
            )
        }

        let seedWP = WallpaperItem(
            title: "光辉大师姐",
            filePath: "/tmp/illustrious_seed.png",
            fileHash: "seed_illustrious",
            pixelWidth: 3840,
            pixelHeight: 2160,
            primaryHex: "#2C4270",
            standardColor: .blue,
            styleCategory: .anime,
            tags: [
                WallpaperTagEntry(name: "碧蓝航线", source: .copyright),
                WallpaperTagEntry(name: "光辉", source: .character)
            ],
            sourcePlatform: .pixiv,
            authorName: "Banshuel",
            authorId: "777",
            artworkId: "132303364"
        )
        let seedDesc = SeedWallpaperDescriptor(from: seedWP)
        let seedCtx = SeedScoringContext(seed: seedDesc, focusMode: .comprehensive, activeAnchorTags: nil)
        let profile = UserTasteProfileBuilder.buildProfile(wallpapers: [seedWP])

        let diversified = RecommendationService.filterScoreAndDiversify(
            candidates: tagFallbacks + parsedCollab,
            profile: profile,
            ownership: LocalLibraryOwnershipIndex(wallpapers: [seedWP]),
            feedback: RecommendationFeedbackStore(),
            filterAI: true,
            strictScreenAspect: true,
            excludeRecentDailyExposures: false,
            maxPerArtist: 2,
            maxPerTag: 2,
            maxResults: 10,
            seedContext: seedCtx
        )
        let keptCollabIds = diversified.filter { $0.sourceSeedId != nil }.map(\.artworkId)
        let keptTagFallbackIds = diversified.filter { $0.sourceSeedId == nil }.map(\.artworkId)
        XCTAssertEqual(keptCollabIds.count, 3, "原站协同相似产出的 3 张同画风佳作应全部保留，不被种子自身 IP 标签配额误杀")
        XCTAssertLessThanOrEqual(keptTagFallbackIds.count, 2, "泛标签直搜通道产出的候选仍须严格遵守单标签最多 2 张上限")

        // 4. 验证像素级纯白背景单人立绘检测 vs 全幅细腻渐变场景，以及 256 维纯画风流形余弦对齐
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        func makeStandeeImage() -> CGImage? {
            let w = 128, h = 128
            guard let ctx = CGContext(
                data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return nil }
            // 四周死白纯色背景 + 中央孤立深色人物块
            ctx.setFillColor(red: 0.98, green: 0.98, blue: 0.98, alpha: 1.0)
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            ctx.setFillColor(red: 0.18, green: 0.22, blue: 0.35, alpha: 1.0)
            ctx.fill(CGRect(x: 42, y: 20, width: 44, height: 88))
            return ctx.makeImage()
        }

        func makeRichShadedSceneImage() -> CGImage? {
            let w = 128, h = 128
            var pixels = [UInt8](repeating: 255, count: w * h * 4)
            for y in 0..<h {
                for x in 0..<w {
                    let fx = Double(x) / Double(w - 1)
                    let fy = Double(y) / Double(h - 1)
                    let wave = 0.14 * sin(fx * 6.28) * cos(fy * 4.71)
                    let r = max(0, min(1, 0.16 + 0.52 * fx + wave))
                    let g = max(0, min(1, 0.24 + 0.48 * fy - wave * 0.5))
                    let b = max(0, min(1, 0.42 + 0.45 * (1.0 - fy * 0.6) + wave * 0.4))
                    let off = (y * w + x) * 4
                    pixels[off] = UInt8(r * 255)
                    pixels[off + 1] = UInt8(g * 255)
                    pixels[off + 2] = UInt8(b * 255)
                    pixels[off + 3] = 255
                }
            }
            guard let ctx = CGContext(
                data: &pixels, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return nil }
            return ctx.makeImage()
        }

        let standeeCG = try XCTUnwrap(makeStandeeImage())
        let richSceneCG = try XCTUnwrap(makeRichShadedSceneImage())
        let standeeMetrics = AnimeQualityAndStyleService.analyzePixelCraftAndStandee(from: standeeCG)
        let richMetrics = AnimeQualityAndStyleService.analyzePixelCraftAndStandee(from: richSceneCG)

        XCTAssertGreaterThan(standeeMetrics.standeeMonotoneRisk, 0.65, "白底孤立人物立绘应被检出高单调立绘风险")
        XCTAssertLessThan(richMetrics.standeeMonotoneRisk, 0.15, "全幅丰富渐变光影插画不应误判为白底立绘")
        XCTAssertGreaterThan(richMetrics.pixelRichnessScore, standeeMetrics.pixelRichnessScore)

        // 验证 256 维 Kaloscope 纯画风向量余弦点积与自体审美流形对齐
        var rawStyleA = [Float](repeating: 0, count: 256)
        var rawStyleAClose = [Float](repeating: 0, count: 256)
        var rawStyleOpposite = [Float](repeating: 0, count: 256)
        for i in 0..<256 {
            rawStyleA[i] = (i < 64) ? 1.0 : 0.05
            rawStyleAClose[i] = (i < 64) ? 0.95 : 0.08
            rawStyleOpposite[i] = (i >= 192) ? 1.0 : -0.12
        }
        let vecA = try XCTUnwrap(AnimeQualityAndStyleService.l2Normalize(rawStyleA))
        let vecClose = try XCTUnwrap(AnimeQualityAndStyleService.l2Normalize(rawStyleAClose))
        let vecOpp = try XCTUnwrap(AnimeQualityAndStyleService.l2Normalize(rawStyleOpposite))

        XCTAssertGreaterThan(AnimeQualityAndStyleService.cosineSimilarity256(vecA, vecClose), 0.95)
        XCTAssertLessThan(AnimeQualityAndStyleService.cosineSimilarity256(vecA, vecOpp), 0.05)

        let baseline = PersonalAestheticBaseline(
            animeCraftHardFloor: 0.54,
            libraryMedianAesthetic: 0.72,
            styleCentroids256: AnimeQualityAndStyleService.selectDiverseStyleCentroids(from: [vecA], maxCentroids: 4),
            sampledCount: 12
        )
        let matchingRec = VisualQualityAndStyleRecord(
            aestheticScore: 0.78,
            hasDedicatedAestheticModel: true,
            amateurOrStandeeRisk: 0.05,
            extremeProportionRisk: 0.02,
            styleVector256: vecClose
        )
        let alienRec = VisualQualityAndStyleRecord(
            aestheticScore: 0.36,
            hasDedicatedAestheticModel: true,
            amateurOrStandeeRisk: 0.45,
            extremeProportionRisk: 0.05,
            styleVector256: vecOpp
        )
        XCTAssertGreaterThan(try XCTUnwrap(baseline.bestStyleAlignment(with: matchingRec)), 0.90)
        XCTAssertLessThan(try XCTUnwrap(baseline.bestStyleAlignment(with: alienRec)), 0.25)
        XCTAssertLessThan(alienRec.effectiveCraftQuality, baseline.animeCraftHardFloor)
    }

    func testLiveONNXAestheticAndKaloscopeStyleInferenceIfInstalled() async throws {
        guard AnimeQualityAndStyleService.isSuiteInstalledOnDisk else { return }

        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        let w = 256, h = 256
        var pixels = [UInt8](repeating: 255, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let fx = Double(x) / Double(w - 1)
                let fy = Double(y) / Double(h - 1)
                let off = (y * w + x) * 4
                pixels[off] = UInt8(max(0, min(255, (0.25 + 0.55 * fx) * 255)))
                pixels[off + 1] = UInt8(max(0, min(255, (0.30 + 0.45 * fy) * 255)))
                pixels[off + 2] = UInt8(max(0, min(255, (0.55 + 0.35 * (1.0 - fy)) * 255)))
                pixels[off + 3] = 255
            }
        }
        let ctx = try XCTUnwrap(CGContext(
            data: &pixels, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
            space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        let testCG = try XCTUnwrap(ctx.makeImage())

        let eval = await AnimeQualityAndStyleService.shared.evaluateImage(
            cgImage: testCG,
            cacheKey: nil,
            runCamieProportionCheck: false
        )
        XCTAssertTrue(eval.hasDedicatedAestheticModel, "已安装的 CaFormer-S36 七档美学模型必须成功加载并产出真实分数")
        XCTAssertTrue(eval.hasFaceAuditCompleted, "已安装的二次元人脸检测模型必须完成人脸扫描标记")
        XCTAssertTrue(eval.aestheticScore.isFinite && eval.aestheticScore >= 0.0 && eval.aestheticScore <= 1.0)
        XCTAssertTrue(eval.fullTierScore >= 0.0 && eval.fullTierScore <= 6.0)

        let styleVec = try XCTUnwrap(eval.styleVector256, "已安装的 Kaloscope 3.0 ONNX 模型必须成功产出 256 维纯画风向量")
        XCTAssertEqual(styleVec.count, 256)
        let normSelf = AnimeQualityAndStyleService.cosineSimilarity256(styleVec, styleVec)
        XCTAssertEqual(normSelf, 1.0, accuracy: 0.002, "256 维纯画风嵌入必须为 L2 单位向量")

        let inferredMasters = await AnimeQualityAndStyleService.shared.inferStyleMatchedMasterArtists(
            from: testCG,
            maxCount: 8
        )
        XCTAssertFalse(inferredMasters.isEmpty, "双输出 Kaloscope 3.0 推理必须成功返回同流派名家标签")
    }

    func testFaceCropGateAndKaloscopeMasterArtistSelection() throws {
        // 1. 验证 CaFormer 7 档 logits 加权档位与崩坏概率计算
        let masterpieceLogits: [Float] = [4.2, 2.8, 0.5, -1.2, -2.5, -4.0, -5.0]
        let masterTier = AnimeQualityAndStyleService.computeCaFormerTierScore(fromLogits: masterpieceLogits)
        XCTAssertGreaterThan(masterTier.tierScore, 5.4)
        XCTAssertLessThan(masterTier.lowWorstProb, 0.01)

        let collapsedLogits: [Float] = [-3.0, -2.5, -1.5, -0.5, 1.2, 2.6, 2.1]
        let collapsedTier = AnimeQualityAndStyleService.computeCaFormerTierScore(fromLogits: collapsedLogits)
        XCTAssertLessThan(collapsedTier.tierScore, 1.5)
        XCTAssertGreaterThan(collapsedTier.lowWorstProb, 0.70)

        // 2. 验证二次元抠脸放大神态铁血门控（拦截特效伪装下的“唐脸”并对竖屏施加更高门槛）
        let refinedAnimeRec = VisualQualityAndStyleRecord(
            aestheticScore: 4.68 / 6.0,
            hasDedicatedAestheticModel: true,
            amateurOrStandeeRisk: 0.04,
            extremeProportionRisk: 0.01,
            fullTierScore: 4.68,
            minFaceTierScore: 4.25,
            detectedFaceCount: 1,
            worstLowProbability: 0.02,
            hasFaceAuditCompleted: true
        )
        XCTAssertTrue(refinedAnimeRec.passesStrictFaceAndCraftGate(isPortrait: false, isAnime: true))
        XCTAssertTrue(refinedAnimeRec.passesStrictFaceAndCraftGate(isPortrait: true, isAnime: true))

        // 全图靠特效拿 4.72 高分，但抠出 1.35x 头肩人脸后暴跌至 2.15 的典型“特效诈骗唐脸” -> 一击拦截
        let flashyBadFaceRec = VisualQualityAndStyleRecord(
            aestheticScore: 4.72 / 6.0,
            hasDedicatedAestheticModel: true,
            amateurOrStandeeRisk: 0.05,
            extremeProportionRisk: 0.02,
            fullTierScore: 4.72,
            minFaceTierScore: 2.15,
            detectedFaceCount: 1,
            worstLowProbability: 0.14,
            hasFaceAuditCompleted: true
        )
        XCTAssertFalse(flashyBadFaceRec.passesStrictFaceAndCraftGate(isPortrait: false, isAnime: true))

        // 临界中等偏上竖版图（full=3.52, face=3.43）：横屏可擦线通过，但作为竖版推荐因未达竖版精品线 (3.60/3.48) 被拦截
        let borderlinePortraitRec = VisualQualityAndStyleRecord(
            aestheticScore: 3.52 / 6.0,
            hasDedicatedAestheticModel: true,
            amateurOrStandeeRisk: 0.04,
            extremeProportionRisk: 0.0,
            fullTierScore: 3.52,
            minFaceTierScore: 3.43,
            detectedFaceCount: 1,
            worstLowProbability: 0.05,
            hasFaceAuditCompleted: true
        )
        XCTAssertTrue(borderlinePortraitRec.passesStrictFaceAndCraftGate(isPortrait: false, isAnime: true))
        XCTAssertFalse(borderlinePortraitRec.passesStrictFaceAndCraftGate(isPortrait: true, isAnime: true))

        // 3. 验证 YOLOv8 二次元人脸解码 NMS 与 1.35x 头肩框左上原点裁切方向 100% 准确无颠倒
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        let imgW = 400, imgH = 300
        var rgba = [UInt8](repeating: 0, count: imgW * imgH * 4)
        for y in 0..<imgH {
            for x in 0..<imgW {
                let off = (y * imgW + x) * 4
                // 上半部 (y < 120) 填充亮青色 (R=20, G=230, B=240)，下半部填充深暗红 (R=160, G=15, B=20)
                if y < 120 {
                    rgba[off] = 20; rgba[off + 1] = 230; rgba[off + 2] = 240; rgba[off + 3] = 255
                } else {
                    rgba[off] = 160; rgba[off + 1] = 15; rgba[off + 2] = 20; rgba[off + 3] = 255
                }
            }
        }
        let ctx = try XCTUnwrap(CGContext(
            data: &rgba, width: imgW, height: imgH, bitsPerComponent: 8, bytesPerRow: imgW * 4,
            space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        let splitCG = try XCTUnwrap(ctx.makeImage())
        let lb = try XCTUnwrap(AnimeQualityAndStyleService.renderFaceDetectLetterbox640(from: splitCG))

        var fakeDet = [Float](repeating: 0, count: 5 * 10)
        // 模拟位于原图上部 (cx=200, cy=50, w=44, h=44) 的主脸与一个重叠冗余框
        let cx640 = Float(200.0 * lb.scale + lb.padX)
        let cy640 = Float(50.0 * lb.scale + lb.padY)
        let w640 = Float(44.0 * lb.scale)
        fakeDet[0] = cx640; fakeDet[10] = cy640; fakeDet[20] = w640; fakeDet[30] = w640; fakeDet[40] = 0.88
        fakeDet[1] = cx640 + 3; fakeDet[11] = cy640 + 2; fakeDet[21] = w640; fakeDet[31] = w640; fakeDet[41] = 0.62

        let faces = AnimeQualityAndStyleService.decodeAndNMSAnimeFaces(
            rawOutput: fakeDet,
            anchorsCount: 10,
            scale: lb.scale,
            padX: lb.padX,
            padY: lb.padY,
            imageWidth: imgW,
            imageHeight: imgH
        )
        XCTAssertEqual(faces.count, 1, "高重叠人脸候选框必须经 NMS 合并为 1 张主脸")
        let croppedFace = try XCTUnwrap(AnimeQualityAndStyleService.cropExpandedFacePatch(from: splitCG, box: faces[0], radiusMultiplier: 1.35))
        // 读取裁切中心像素，验证切出的是上半部亮青色而非下半部深红色
        var samplePx = [UInt8](repeating: 0, count: 4)
        let sampleCtx = try XCTUnwrap(CGContext(
            data: &samplePx, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        sampleCtx.draw(croppedFace, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        XCTAssertGreaterThan(samplePx[1], 180, "1.35x 头肩抠图必须精确命中原图上半部人脸坐标区")

        // 4. 验证 Kaloscope logits 名家遴选（Top 直出 + 高产名家交集）
        let mockLabels = ["amateur_a", "loundraw", "obscure_b", "csyday", "sheya", "blocked_one"]
        let mockLogits: [Float] = [5.1, 4.8, 4.5, 3.9, 3.6, 6.0]
        let masters = AnimeQualityAndStyleService.selectMasterArtistsFromKaloscopeLogits(
            logits: mockLogits,
            labels: mockLabels,
            prolificSet: ["csyday", "sheya"],
            excludedArtists: ["blocked_one"],
            topWindow: 6,
            directTopCount: 2,
            maxCount: 4
        )
        XCTAssertTrue(masters.contains("loundraw"))
        XCTAssertTrue(masters.contains("csyday"))
        XCTAssertTrue(masters.contains("sheya"))
        XCTAssertFalse(masters.contains("blocked_one"))
    }

    @MainActor
    func testFilenameExtensionStrippingAndDiscoverPagination() async throws {
        // 1. 验证含 .jpg / .png 扩展名的本地文件名 100% 穿透识别出 Pixiv ID（即使曾被标记为 .web 出处）
        let inferredWithExt = try XCTUnwrap(
            StorageService.inferPlatformMetadataFromFilename("Sheya_无题_104060648_p0.jpg")
        )
        XCTAssertEqual(inferredWithExt.platform, .pixiv)
        XCTAssertEqual(inferredWithExt.artworkId, "104060648")

        let wp = WallpaperItem(
            title: "Sheya_无题",
            filePath: "/tmp/Sheya_无题_104060648_p0.jpg",
            fileHash: "hash_sheya_104060648",
            fileSizeBytes: 2_048_000,
            storageType: .external,
            pixelWidth: 3840,
            pixelHeight: 2160,
            primaryHex: "#392F5A",
            paletteHexList: ["#392F5A"],
            standardColor: .purple,
            brightness: .dark,
            warmth: .cool,
            styleCategory: .anime,
            tags: [WallpaperTagEntry(name: "雷电将军", source: .character)],
            isFavorite: true,
            isAnalyzed: true,
            sourcePlatform: .web,
            sourcePageUrl: "https://e-shuushuu.net/image/1099123/"
        )
        let seedDesc = SeedWallpaperDescriptor(from: wp)
        XCTAssertEqual(seedDesc.resolvedPixivId, "104060648", "含扩展名文件名必须成功为 SeedWallpaperDescriptor 恢复 Pixiv 协同 ID")
        let anchor = try XCTUnwrap(UserTasteProfileBuilder.extractSeedAnchor(from: wp, weight: 3.0))
        XCTAssertEqual(anchor.platform, .pixiv)
        XCTAssertEqual(anchor.artworkId, "104060648")

        // 2. 验证多页翻页懒审、翻回 0ms 缓存与「仅限横屏」对竖版佳作的即时过滤
        let coord = AppCoordinator(inMemoryOnly: true)
        XCTAssertFalse(coord.discoverMatchScreenAspect, "默认应允许高质量竖版佳作入场展示")

        func makeCand(_ idx: Int, isPortrait: Bool = false) -> RecommendationCandidate {
            RecommendationCandidate(
                uniqueKey: "pixiv:\(900000 + idx)",
                platform: .pixiv,
                siteBadge: "Pixiv",
                artworkId: "\(900000 + idx)",
                title: "精选插画 #\(idx)",
                authorName: "Master_\(idx)",
                authorId: "\(5000 + idx)",
                tags: ["tag_\(idx)"],
                previewImageUrl: "https://i.pximg.net/img-master/\(900000 + idx).jpg",
                originalImageUrl: "https://www.pixiv.net/artworks/\(900000 + idx)",
                sourcePageUrl: "https://www.pixiv.net/artworks/\(900000 + idx)",
                pixelWidth: isPortrait ? 1800 : 3840,
                pixelHeight: isPortrait ? 2880 : 2160,
                primaryHexHint: "#314266",
                styleHint: .anime,
                popularityCount: 6000,
                reason: RecommendationReason(kind: .collaborativeStyle, badgeText: "同流派名家", detailText: "测试")
            )
        }

        let page1 = (0..<20).map { makeCand($0, isPortrait: $0 == 1 || $0 == 4) }
        let unverifiedTail = (20..<45).map { makeCand($0, isPortrait: $0 == 22) }
        coord.injectDiscoverStateForTesting(
            dailyCandidates: page1,
            dailyPages: [page1],
            dailyPendingPool: unverifiedTail,
            isRead: true
        )
        coord.discoverFeedMode = .dailyDigest

        XCTAssertEqual(PersistedDiscoverBatch.fixedPageSize, 20, "每页推荐容量应固定锁定为 20 张")
        XCTAssertEqual(coord.currentDiscoverPageNumber, 1)
        XCTAssertTrue(coord.canGoNextDiscoverPage)
        XCTAssertFalse(coord.canGoPreviousDiscoverPage)
        XCTAssertEqual(coord.activeDiscoverCandidates.count, 20)

        // 点击下一页：从储备池懒审生成第 2 页（固定 20 张），剩余 5 张保留在储备池供第 3 页
        coord.nextDiscoverPage()
        for _ in 0..<40 where coord.isAuditingNextDiscoverPage {
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        XCTAssertEqual(coord.currentDiscoverPageNumber, 2)
        XCTAssertEqual(coord.verifiedDiscoverPageCount, 2)
        XCTAssertEqual(coord.activeDiscoverCandidates.count, 20)
        XCTAssertEqual(coord.pendingUnverifiedDiscoverCount, 5)
        XCTAssertEqual(coord.activeDiscoverCandidates.first?.artworkId, "900020")

        // 点击上一页：0ms 纯内存回到第 1 页
        coord.previousDiscoverPage()
        XCTAssertEqual(coord.currentDiscoverPageNumber, 1)
        XCTAssertEqual(coord.activeDiscoverCandidates.count, 20)
        XCTAssertEqual(coord.activeDiscoverCandidates.first?.artworkId, "900000")

        // 开启「仅限横屏」后，第 1 页被过滤掉的 2 张竖版佳作空位应立即由第 2 页横屏卡片 0ms 自动向前补齐满 20 张！
        coord.discoverMatchScreenAspect = true
        XCTAssertEqual(coord.activeDiscoverCandidates.count, 20, "开启筛选导致第 1 页不足 20 张时，后续已审页图片必须自动向前补齐满 20 张")
        XCTAssertFalse(coord.activeDiscoverCandidates.contains(where: { $0.aspectCategory == .portrait }))
        coord.discoverMatchScreenAspect = false
        XCTAssertEqual(coord.activeDiscoverCandidates.count, 20)

        // 从第 1 页删除单张持久化推荐图后，第 2 页首张图应立即自动向前补齐使第 1 页保持 20 张！
        coord.deletePersistedDiscoverCandidate(page1[0])
        XCTAssertEqual(coord.activeDiscoverCandidates.count, 20, "删除单张推荐图后，当前页不足 20 张应自动由后续卡片向前补齐")
        XCTAssertEqual(coord.activeDiscoverCandidates.first?.artworkId, "900001")
        XCTAssertEqual(coord.activeDiscoverCandidates.last?.artworkId, "900020")
    }

    // MARK: - 25. Pixiv Premium 会员状态、Danbooru 等级标签配额、Yande.re 隔离去重与系统设置 R-18 分级开关测试

    @MainActor
    func testPixivPremiumTierDanbooruQuotaYandereOwnershipAndNSFWGate() throws {
        // 1. 验证 SiteAuthBundle 的会员与 Danbooru 账号等级普通标签配额计算
        let memberAuth = SiteAuthBundle(
            pixivRaw: "PHPSESSID=17447933_demo",
            isPixivPremium: true,
            danbooruRaw: "evyla:demo_api_key",
            danbooruAccountTier: "Member"
        )
        XCTAssertEqual(memberAuth.isPixivPremium, true)
        XCTAssertEqual(memberAuth.danbooruMaxRegularTags, 2, "Danbooru Member 等级必须严格锁定最多 2 个普通标签以防 HTTP 422")

        let goldAuth = SiteAuthBundle(
            danbooruRaw: "evyla:demo_api_key",
            danbooruAccountTier: "Gold"
        )
        XCTAssertEqual(goldAuth.danbooruMaxRegularTags, 6)

        let platAuth = SiteAuthBundle(
            danbooruRaw: "evyla:demo_api_key",
            danbooruAccountTier: "Platinum"
        )
        XCTAssertEqual(platAuth.danbooruMaxRegularTags, 12)

        // 2. 验证 Pixiv 解析层对 xRestrict=0/1/2 及猎奇标签的分级控制
        let mockPixivSearchJSON = """
        {
          "error": false,
          "body": {
            "illust": {
              "data": [
                {
                  "id": "110001",
                  "title": "全年龄大海",
                  "illustType": 0,
                  "xRestrict": 0,
                  "width": 3840,
                  "height": 2160,
                  "userId": "9901",
                  "userName": "Sheya",
                  "url": "https://i.pximg.net/c/250x250_80_a2/img-master/img/2025/01/01/00/00/00/110001_p0_square1200.jpg",
                  "tags": ["アズールレーン", "海"]
                },
                {
                  "id": "110002",
                  "title": "泳装晚礼服特典",
                  "illustType": 0,
                  "xRestrict": 1,
                  "width": 3200,
                  "height": 1800,
                  "userId": "9902",
                  "userName": "ATDAN",
                  "url": "https://i.pximg.net/c/250x250_80_a2/img-master/img/2025/01/01/00/00/00/110002_p0_square1200.jpg",
                  "tags": ["R-18", "アズールレーン", "水着"]
                },
                {
                  "id": "110003",
                  "title": "重口违规猎奇",
                  "illustType": 0,
                  "xRestrict": 2,
                  "width": 3200,
                  "height": 1800,
                  "userId": "9903",
                  "userName": "BadAuthor",
                  "url": "https://i.pximg.net/c/250x250_80_a2/img-master/img/2025/01/01/00/00/00/110003_p0_square1200.jpg",
                  "tags": ["R-18G"]
                },
                {
                  "id": "110004",
                  "title": "猎奇标签伪装",
                  "illustType": 0,
                  "xRestrict": 1,
                  "width": 3200,
                  "height": 1800,
                  "userId": "9904",
                  "userName": "BadAuthor2",
                  "url": "https://i.pximg.net/c/250x250_80_a2/img-master/img/2025/01/01/00/00/00/110004_p0_square1200.jpg",
                  "tags": ["R-18", "guro"]
                }
              ]
            }
          }
        }
        """.data(using: .utf8)!

        let testReason = RecommendationReason(kind: .characterOrIP, badgeText: "测试", detailText: "测试")
        let nsfwAllowedParsed = RecommendationService.parsePixivSearchResponse(
            fromJSON: mockPixivSearchJSON,
            milestoneHint: 3000,
            allowNSFW: true,
            reason: testReason,
            primaryHexHint: "#223344",
            clusterId: nil
        )
        // xRestrict=0 与 xRestrict=1 正常作品保留，xRestrict=2 (R-18G) 与 guro 永远封禁
        XCTAssertEqual(nsfwAllowedParsed.map(\.artworkId), ["110001", "110002"])
        XCTAssertFalse(nsfwAllowedParsed[0].isRestrictedNSFW)
        XCTAssertTrue(nsfwAllowedParsed[1].isRestrictedNSFW)
        XCTAssertEqual(nsfwAllowedParsed[1].compactPopularityLabel, "★ 3000+ 收藏")

        let safeOnlyParsed = RecommendationService.parsePixivSearchResponse(
            fromJSON: mockPixivSearchJSON,
            milestoneHint: 3000,
            allowNSFW: false,
            reason: testReason,
            primaryHexHint: "#223344",
            clusterId: nil
        )
        XCTAssertEqual(safeOnlyParsed.map(\.artworkId), ["110001"])

        // 3. 验证 Yande.re 与 Konachan 相同数字 ID 的拥有权精准隔离
        let yandeOwnedWP = WallpaperItem(
            title: "Yande 画集原图",
            filePath: "/tmp/yande_778899.jpg",
            fileHash: "yande_hash_778899",
            fileSizeBytes: 5_000_000,
            storageType: .managed,
            pixelWidth: 3840,
            pixelHeight: 2160,
            sourcePlatform: .konachan,
            sourcePageUrl: "https://yande.re/post/show/778899",
            artworkId: "778899"
        )
        let ownership = LocalLibraryOwnershipIndex(wallpapers: [yandeOwnedWP])
        let lookup = LocalLibraryOwnershipIndex.buildOwnedWallpaperIdLookup(wallpapers: [yandeOwnedWP])

        let yandeCand = RecommendationCandidate(
            uniqueKey: "yandere:778899",
            platform: .konachan,
            siteBadge: "Yande.re",
            artworkId: "778899",
            title: "Yande #778899",
            previewImageUrl: "https://files.yande.re/sample/778899.jpg",
            originalImageUrl: "https://files.yande.re/image/778899.jpg",
            sourcePageUrl: "https://yande.re/post/show/778899",
            pixelWidth: 3840,
            pixelHeight: 2160,
            rawFavoritesCount: 680,
            reason: testReason
        )
        let konaSameNumberCand = RecommendationCandidate(
            uniqueKey: "konachan:778899",
            platform: .konachan,
            siteBadge: "Konachan",
            artworkId: "778899",
            title: "Konachan #778899",
            previewImageUrl: "https://konachan.com/sample/778899.jpg",
            originalImageUrl: "https://konachan.com/image/778899.jpg",
            sourcePageUrl: "https://konachan.com/post/show/778899",
            pixelWidth: 3840,
            pixelHeight: 2160,
            rawFavoritesCount: 92,
            reason: testReason
        )
        XCTAssertTrue(ownership.alreadyOwns(yandeCand))
        XCTAssertEqual(LocalLibraryOwnershipIndex.matchExistingWallpaperId(for: yandeCand, in: lookup), yandeOwnedWP.id)
        XCTAssertFalse(ownership.alreadyOwns(konaSameNumberCand), "Yande.re 已入库 ID 不应误伤 Konachan 同号不同图作品")

        // 4. 验证系统设置「允许性感与 R-18 分级作品」开关默认开启，关闭时 0ms 瞬时隐藏受限卡片
        let coord = AppCoordinator(inMemoryOnly: true)
        XCTAssertTrue(coord.discoverAllowNSFW, "系统设置中的性感/R-18 分级开关平时应默认开启")
        coord.injectDiscoverStateForTesting(
            dailyCandidates: nsfwAllowedParsed,
            dailyPages: [nsfwAllowedParsed],
            isRead: true
        )
        coord.discoverFeedMode = .dailyDigest
        XCTAssertEqual(coord.activeDiscoverCandidates.count, 2)

        coord.discoverAllowNSFW = false
        XCTAssertEqual(coord.activeDiscoverCandidates.map(\.artworkId), ["110001"], "关闭开关后应立即隐藏 R-18 卡片")
        coord.discoverAllowNSFW = true
        XCTAssertEqual(coord.activeDiscoverCandidates.count, 2)
    }

    @MainActor
    func testActiveRefreshImmediatelyClearsStaleCandidatesAndPreservesSilentPrewarm() async {
        let coord = AppCoordinator(inMemoryOnly: true)
        let reason = RecommendationReason(
            kind: .collaborativeStyle,
            badgeText: "同画风推荐",
            detailText: "测试推荐理由"
        )
        let staleCandidate = RecommendationCandidate(
            uniqueKey: "pixiv:10001",
            platform: .pixiv,
            siteBadge: "Pixiv",
            artworkId: "10001",
            title: "上一轮旧推荐壁纸",
            previewImageUrl: "https://i.pximg.net/c/540x540_70/img-master/10001.jpg",
            originalImageUrl: "https://i.pximg.net/img-original/10001.png",
            sourcePageUrl: "https://www.pixiv.net/artworks/10001",
            pixelWidth: 3840,
            pixelHeight: 2160,
            reason: reason
        )
        let freshCandidate = RecommendationCandidate(
            uniqueKey: "pixiv:20002",
            platform: .pixiv,
            siteBadge: "Pixiv",
            artworkId: "20002",
            title: "新一轮检索壁纸",
            previewImageUrl: "https://i.pximg.net/c/540x540_70/img-master/20002.jpg",
            originalImageUrl: "https://i.pximg.net/img-original/20002.png",
            sourcePageUrl: "https://www.pixiv.net/artworks/20002",
            pixelWidth: 3840,
            pixelHeight: 2160,
            reason: reason
        )

        coord.injectDiscoverStateForTesting(
            dailyCandidates: [staleCandidate],
            dailyPages: [[staleCandidate]],
            dailyPendingPool: [freshCandidate],
            isRead: true
        )
        coord.discoverFeedMode = .dailyDigest
        coord.selectDiscoverCandidateForPreview(staleCandidate)
        coord.inspectingDiscoverCandidate = staleCandidate
        XCTAssertEqual(coord.activeDiscoverCandidates.map(\.uniqueKey), ["pixiv:10001"])

        // 1. 主动触发「换一批」重新检索：第 0 毫秒立即清空旧候选、旧分页会话与旧焦点，绝不残留上一轮旧图
        var resumeContinuation: CheckedContinuation<Void, Never>?
        coord.discoverRecallOverrideForTesting = { _ in
            await withCheckedContinuation { cont in
                resumeContinuation = cont
            }
            return RecommendationService.FinalizedRecommendationBatch(
                candidates: [freshCandidate],
                visualAnchorsByKey: [:]
            )
        }

        coord.refreshCurrentDiscoverFeed(forceNextBatch: true)
        XCTAssertTrue(coord.isDiscoverLoading)
        XCTAssertFalse(coord.isSilentDiscoverPrewarming)
        XCTAssertTrue(coord.activeDiscoverCandidates.isEmpty, "主动重新检索期间应立即清空旧候选列表")
        XCTAssertNil(coord.currentDiscoverPaginationSession, "主动重新检索期间应清空旧分页会话")
        XCTAssertNil(coord.discoverPreviewSelection, "主动重新检索期间应清除指向已清空旧卡片的预览焦点")
        XCTAssertNil(coord.inspectingDiscoverCandidate)

        // 让受控异步任务推进至挂起点后放行完成
        while resumeContinuation == nil {
            await Task.yield()
        }
        resumeContinuation?.resume()
        await coord.discoverFetchTask?.value

        XCTAssertFalse(coord.isDiscoverLoading)
        XCTAssertEqual(coord.activeDiscoverCandidates.map(\.uniqueKey), ["pixiv:20002"])

        // 2. 后台每日定时静默自动预热（manual: false）：已有可读快照时不清空当前视图，同时后台串行接力更新「猜你喜欢」
        let syncedForYouCandidate = RecommendationCandidate(
            uniqueKey: "pixiv:30003",
            platform: .pixiv,
            siteBadge: "Pixiv",
            artworkId: "30003",
            title: "每日同步猜你喜欢壁纸",
            previewImageUrl: "https://i.pximg.net/c/540x540_70/img-master/30003.jpg",
            originalImageUrl: "https://i.pximg.net/img-original/30003.png",
            sourcePageUrl: "https://www.pixiv.net/artworks/30003",
            pixelWidth: 3840,
            pixelHeight: 2160,
            reason: reason
        )
        var silentContinuation: CheckedContinuation<Void, Never>?
        coord.discoverRecallOverrideForTesting = { mode in
            if mode == .dailyDigest {
                await withCheckedContinuation { cont in
                    silentContinuation = cont
                }
                return RecommendationService.FinalizedRecommendationBatch(
                    candidates: [staleCandidate],
                    visualAnchorsByKey: [:]
                )
            }
            return RecommendationService.FinalizedRecommendationBatch(
                candidates: [syncedForYouCandidate],
                visualAnchorsByKey: [:]
            )
        }
        coord.triggerBackgroundDailyDigestPrewarm(manual: false)
        XCTAssertTrue(coord.isDiscoverLoading)
        XCTAssertTrue(coord.isSilentDiscoverPrewarming, "后台自动静默预热在已有快照时应标记为静默态")
        XCTAssertEqual(coord.activeDiscoverCandidates.map(\.uniqueKey), ["pixiv:20002"], "后台自动静默预热不应突然清空用户正在浏览的列表")

        while silentContinuation == nil {
            await Task.yield()
        }
        silentContinuation?.resume()
        await coord.discoverFetchTask?.value
        XCTAssertFalse(coord.isSilentDiscoverPrewarming)
        XCTAssertEqual(coord.activeDiscoverCandidates.map(\.uniqueKey), ["pixiv:10001"])
        XCTAssertEqual(coord.forYouCandidates.map(\.uniqueKey), ["pixiv:30003"], "每日特辑后台更新时应同步串行更新猜你喜欢批次")

        // 3. 手动点击立即刷新今日特辑（manual: true）且返回空结果：立即清空旧快照，失败后呈现错误提示而不残留旧图
        coord.discoverRecallOverrideForTesting = { _ in
            RecommendationService.FinalizedRecommendationBatch(candidates: [], visualAnchorsByKey: [:])
        }
        coord.triggerBackgroundDailyDigestPrewarm(manual: true)
        XCTAssertTrue(coord.activeDiscoverCandidates.isEmpty, "手动立即刷新应立即清空旧特辑列表")
        await coord.discoverFetchTask?.value
        XCTAssertTrue(coord.activeDiscoverCandidates.isEmpty)
        XCTAssertNotNil(coord.discoverErrorMessage)
    }

    // MARK: - 27. 三模式 SQLite 分级持久化（30天/7天/1天）、不喜欢离开剔除、历史回看删除与跨期全局防重测试

    @MainActor
    func testThreeModeSQLitePersistenceTTLsDislikeExclusionDeletionAndCrossBatchDedup() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("AuraWallDiscoverSQLiteTest_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let dbURL = tempRoot.appendingPathComponent("DiscoverHistory.sqlite")
        let reason = RecommendationReason(kind: .collaborativeStyle, badgeText: "同画风推荐", detailText: "测试")

        func makeTestCand(_ id: Int) -> RecommendationCandidate {
            RecommendationCandidate(
                uniqueKey: "pixiv:\(880000 + id)",
                platform: .pixiv,
                siteBadge: "Pixiv",
                artworkId: "\(880000 + id)",
                title: "持久化测试佳作 #\(id)",
                authorName: "Artist_\(id)",
                authorId: "\(7000 + id)",
                tags: ["tag_\(id)"],
                previewImageUrl: "file:///tmp/mock_\(id).jpg",
                originalImageUrl: "file:///tmp/mock_\(id).png",
                sourcePageUrl: "https://www.pixiv.net/artworks/\(880000 + id)",
                pixelWidth: 3840,
                pixelHeight: 2160,
                reason: reason
            )
        }

        // 1. 验证旧版 daily_YYYY-MM-DD.json 无损迁移至 SQLite 与 30 天 / 7 天 / 1 天精确过期清理
        let baseNow = Date()
        let legacySnap = DailyDigestSnapshot(
            dateKey: "2026-12-20",
            generatedAt: baseNow.addingTimeInterval(-9 * 86400),
            isRead: true,
            candidates: [makeTestCand(1), makeTestCand(2)]
        )
        let legacyFile = tempRoot.appendingPathComponent("daily_2026-12-20.json")
        try JSONEncoder().encode(legacySnap).write(to: legacyFile)

        let persistence = DiscoverPersistenceService(
            databaseURL: dbURL,
            legacyRecommendationsDirectory: tempRoot
        )
        let emptyFeedback = RecommendationFeedbackStore()
        await persistence.migrateLegacyDailyFilesIfNeeded(feedback: emptyFeedback, now: baseNow)
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacyFile.path), "迁移后应自动清理旧散落 JSON")

        let migratedDaily = await persistence.loadValidBatches(for: .dailyDigest, now: baseNow)
        XCTAssertEqual(migratedDaily.count, 1)
        XCTAssertEqual(migratedDaily.first?.dateKey, "2026-12-20")

        // 写入 29 天前与 31 天前的每日特辑（验证 30 天 TTL）
        let daily29d = PersistedDiscoverBatch(
            id: "daily:2026-11-30",
            mode: .dailyDigest,
            dateKey: "2026-11-30",
            titleLabel: "29天前特辑",
            triggerSource: .scheduledDaily,
            createdAt: baseNow.addingTimeInterval(-29 * 86400),
            verifiedCandidates: [makeTestCand(3)]
        )
        let daily31dExpired = PersistedDiscoverBatch(
            id: "daily:2026-11-28",
            mode: .dailyDigest,
            dateKey: "2026-11-28",
            titleLabel: "31天前过期特辑",
            triggerSource: .scheduledDaily,
            createdAt: baseNow.addingTimeInterval(-31 * 86400),
            verifiedCandidates: [makeTestCand(4)]
        )
        // 写入 6 天前与 8 天前的猜你喜欢（验证 7 天 TTL）
        let fy6d = PersistedDiscoverBatch(
            id: "foryou:6d",
            mode: .forYou,
            dateKey: "2026-12-23",
            titleLabel: "6天前猜你喜欢",
            triggerSource: .manualRefresh,
            createdAt: baseNow.addingTimeInterval(-6 * 86400),
            verifiedCandidates: [makeTestCand(5)]
        )
        let fy8dExpired = PersistedDiscoverBatch(
            id: "foryou:8d",
            mode: .forYou,
            dateKey: "2026-12-21",
            titleLabel: "8天前过期猜你喜欢",
            triggerSource: .manualRefresh,
            createdAt: baseNow.addingTimeInterval(-8 * 86400),
            verifiedCandidates: [makeTestCand(6)]
        )
        // 写入 20 小时前与 26 小时前的以图寻觅（验证 1 天 = 24h TTL）
        let seedDesc = SeedWallpaperDescriptor(from: makeTestCand(99))
        let simLookup = seedDesc.persistenceLookupKey(focusMode: .comprehensive, activeAnchorTags: nil)
        let sim20h = PersistedDiscoverBatch(
            id: PersistedDiscoverBatch.makeSimilarBatchId(lookupKey: simLookup),
            mode: .similarSeed,
            dateKey: "2026-12-29",
            seedLookupKey: simLookup,
            titleLabel: "20小时前寻觅",
            triggerSource: .seedSearch,
            createdAt: baseNow.addingTimeInterval(-20 * 3600),
            seedDescriptor: seedDesc,
            similarFocusMode: .comprehensive,
            verifiedCandidates: [makeTestCand(7)]
        )
        let sim26hExpired = PersistedDiscoverBatch(
            id: "similar:expired_26h",
            mode: .similarSeed,
            dateKey: "2026-12-28",
            seedLookupKey: "expired_key",
            titleLabel: "26小时前过期寻觅",
            triggerSource: .seedSearch,
            createdAt: baseNow.addingTimeInterval(-26 * 3600),
            verifiedCandidates: [makeTestCand(8)]
        )

        _ = await persistence.upsertBatch(daily29d, feedback: emptyFeedback, now: baseNow)
        _ = await persistence.upsertBatch(daily31dExpired, feedback: emptyFeedback, now: baseNow)
        _ = await persistence.upsertBatch(fy6d, feedback: emptyFeedback, now: baseNow)
        _ = await persistence.upsertBatch(fy8dExpired, feedback: emptyFeedback, now: baseNow)
        _ = await persistence.upsertBatch(sim20h, feedback: emptyFeedback, now: baseNow)
        _ = await persistence.upsertBatch(sim26hExpired, feedback: emptyFeedback, now: baseNow)
        _ = await persistence.pruneExpiredAndOrphanCaches(now: baseNow)

        let validDailyIds = await persistence.loadValidBatches(for: .dailyDigest, now: baseNow).map(\.id)
        let validForYouIds = await persistence.loadValidBatches(for: .forYou, now: baseNow).map(\.id)
        let validSimIds = await persistence.loadValidBatches(for: .similarSeed, now: baseNow).map(\.id)

        XCTAssertTrue(validDailyIds.contains("daily:2026-12-20") && validDailyIds.contains("daily:2026-11-30"))
        XCTAssertFalse(validDailyIds.contains("daily:2026-11-28"), "超过 30 天的每日特辑应自动过期清理")
        XCTAssertEqual(validForYouIds, ["foryou:6d"], "猜你喜欢应保留 7 天内记录并清理超过 7 天记录")
        XCTAssertEqual(validSimIds, [sim20h.id], "以图寻觅应保留 1 天（24h）内记录并清理超过 24h 记录")

        // 2. 验证跨期全局防重标识集合提取
        let activePersistedKeys = await persistence.collectAllActivePersistedIdentityKeys(now: baseNow)
        XCTAssertTrue(activePersistedKeys.contains("pixiv:880001"))
        XCTAssertTrue(activePersistedKeys.contains("pixiv:880005"))
        XCTAssertFalse(activePersistedKeys.contains("pixiv:880006"), "已过期清理的批次不应留在活跃持久化池中")

        // 3. 验证协调器：当次点「不喜欢」原位保留模糊蒙版但数据库绝不持久化，切换模式离开后自动剔除且后续卡片向前补齐满 20 张
        let coord = AppCoordinator(inMemoryOnly: true, customDiscoverPersistence: persistence)
        for i in 0..<3 {
            coord.modelContext.insert(
                WallpaperItem(
                    title: "Anchor_\(i)",
                    filePath: "/tmp/anc_\(i).png",
                    fileHash: "h_anc_\(i)",
                    styleCategory: .anime,
                    tags: [WallpaperTagEntry(name: "星空", source: .vision)],
                    isFavorite: true
                )
            )
        }
        try? coord.modelContext.save()
        coord.reloadAllDataFromStore()
        await coord.runBackgroundPersistenceMaintenance(now: baseNow)

        let fullBatch22 = (100..<122).map { makeTestCand($0) }
        let todayKey = DailyDigestSnapshot.makeDateKey(for: baseNow)
        let todayBatch = PersistedDiscoverBatch(
            id: PersistedDiscoverBatch.makeDailyBatchId(for: todayKey),
            mode: .dailyDigest,
            dateKey: todayKey,
            titleLabel: "今日特辑",
            triggerSource: .scheduledDaily,
            createdAt: baseNow,
            isRead: true,
            verifiedCandidates: fullBatch22
        )
        coord.registerAndActivatePersistedBatch(todayBatch, auditContext: nil, makeActiveInUI: true)
        coord.discoverFeedMode = .dailyDigest
        XCTAssertTrue(coord.hasLockedTodayDailyDigest, "生成今日特辑后当天必须处于锁定态")
        XCTAssertEqual(coord.activeDiscoverCandidates.count, 20)

        // 对第 1 张卡片点击「不喜欢」：当次留在当前页显示模糊蒙版，但后台 SQLite 持久化记录中立即剔除！
        let dislikedTarget = fullBatch22[0]
        coord.toggleSoftDislikeCandidate(dislikedTarget, silentToast: true)
        XCTAssertTrue(coord.isCandidateSoftDisliked(dislikedTarget))
        XCTAssertEqual(coord.activeDiscoverCandidates.first?.uniqueKey, dislikedTarget.uniqueKey, "未离开当前页时保留原位模糊蒙版防手抖")
        try? await Task.sleep(nanoseconds: 40_000_000)
        let persistedOnDiskWhileBlurred = await persistence.loadBatch(id: todayBatch.id, now: baseNow)
        XCTAssertFalse(
            persistedOnDiskWhileBlurred?.verifiedCandidates.contains(where: { $0.uniqueKey == dislikedTarget.uniqueKey }) ?? true,
            "标记为不喜欢的图片绝不能写入持久化数据库"
        )

        // 切换到「猜你喜欢」再切回「每日特辑」：不喜欢的模糊卡片已自动剔除，且第 21 张图片自动向前补齐填满第 1 页至 20 张！
        coord.selectDiscoverFeedMode(.forYou)
        coord.selectDiscoverFeedMode(.dailyDigest)
        XCTAssertFalse(coord.activeDiscoverCandidates.contains(where: { $0.uniqueKey == dislikedTarget.uniqueKey }))
        XCTAssertEqual(coord.activeDiscoverCandidates.count, 20, "离开剔除不喜欢卡片后后续图片必须自动向前补齐满 20 张")

        // 4. 验证回看历史期数与删除历史批次
        coord.selectPersistedDiscoverBatch("daily:2026-12-20", in: .dailyDigest)
        XCTAssertTrue(coord.isViewingHistoricalBatch)
        XCTAssertEqual(coord.activeDiscoverCandidates.count, 2)
        coord.deletePersistedDiscoverBatch(id: "daily:2026-12-20", mode: .dailyDigest)
        XCTAssertFalse(coord.isViewingHistoricalBatch, "删除正在查看的历史批次后应自动切回最新一期")
        XCTAssertEqual(coord.currentActivePersistedBatch?.id, todayBatch.id)

        // 5. 验证「以图寻觅」24 小时内再次激活同一张种子时 0ms 直接命中持久化记录，免发网络请求
        coord.activateSimilarSeed(seedDesc)
        XCTAssertFalse(coord.isDiscoverLoading, "24 小时内已持久化的种子应 0ms 直接恢复而不发起网络加载")
        XCTAssertEqual(coord.activeDiscoverCandidates.map(\.uniqueKey), ["pixiv:880007"])
    }

    // MARK: - 25. 灵感推荐全卡片区域（图片区 / 下半标题理由区 / 投放台快选卡片）双击热区与前景按钮零冲突回归测试

    @MainActor
    func testDiscoverFullCardDoubleClickRegionsAndButtonIsolation() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("aurawall_discover_dblclick_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let img = NSImage(size: NSSize(width: 1920, height: 1080))
        img.lockFocus()
        NSColor.systemIndigo.setFill()
        NSBezierPath.fill(NSRect(x: 0, y: 0, width: 1920, height: 1080))
        img.unlockFocus()
        let imgURL = tempDir.appendingPathComponent("card_sample.png")
        let tiff = try XCTUnwrap(img.tiffRepresentation)
        let rep = try XCTUnwrap(NSBitmapImageRep(data: tiff))
        let pngData = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        try pngData.write(to: imgURL)

        let coord = AppCoordinator(inMemoryOnly: true)
        coord.discoverRecallOverrideForTesting = { (_: DiscoverFeedMode) in
            RecommendationService.FinalizedRecommendationBatch(candidates: [], visualAnchorsByKey: [:])
        }

        let localWP = WallpaperItem(
            title: "本地收藏种子壁纸",
            filePath: imgURL.path,
            fileHash: "dblclick_seed_hash_1",
            fileSizeBytes: Int64(pngData.count),
            pixelWidth: 1920,
            pixelHeight: 1080,
            isFavorite: true,
            isAnalyzed: true
        )
        coord.modelContext.insert(localWP)
        try coord.modelContext.save()
        coord.reloadAllDataFromStore()

        let cand1 = RecommendationCandidate(
            uniqueKey: "pixiv:910001",
            platform: .pixiv,
            siteBadge: "Pixiv",
            artworkId: "910001",
            title: "月下苍穹的约定长标题覆盖整行文本热区测试",
            authorName: "TestArtistLongName",
            tags: ["星空", "少女"],
            previewImageUrl: imgURL.absoluteString,
            originalImageUrl: imgURL.absoluteString,
            sourcePageUrl: "https://www.pixiv.net/artworks/910001",
            pixelWidth: 3840,
            pixelHeight: 2160,
            popularityBadgeLabel: "★ 1w+ 收藏",
            reason: RecommendationReason(kind: .collaborativeStyle, badgeText: "同画风推荐 · 源自《夏空》", detailText: "端侧审美匹配")
        )
        coord.injectDiscoverStateForTesting(dailyCandidates: [cand1], isRead: true)
        coord.selectedSection = .discover

        let hosting = NSHostingView(rootView: MainWindowView(coordinator: coord))
        hosting.frame = NSRect(x: 0, y: 0, width: 1200, height: 760)
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1200, height: 760),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        win.contentView = hosting
        win.makeKeyAndOrderFront(nil)
        defer { win.orderOut(nil) }
        hosting.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.2))

        func findAnchorRect(in root: NSView) -> NSRect? {
            if let probe = root as? QuickLookSelectedCardAnchor.AnchorProbeNSView {
                return probe.convert(probe.bounds, to: nil)
            }
            for sub in root.subviews {
                if let hit = findAnchorRect(in: sub) {
                    return hit
                }
            }
            return nil
        }

        func findContainingCardRect(for anchorRect: NSRect, in root: NSView) -> NSRect? {
            if let clickProbe = root as? NativeCardClickProbeNSView {
                let r = clickProbe.convert(clickProbe.bounds, to: nil)
                if r.insetBy(dx: -2, dy: -2).contains(anchorRect) {
                    return r
                }
            }
            for sub in root.subviews {
                if let hit = findContainingCardRect(for: anchorRect, in: sub) {
                    return hit
                }
            }
            return nil
        }

        var eventCounter = 100
        func sendClicks(
            at pt: NSPoint,
            count: Int,
            interClickDelay: TimeInterval = 0.08,
            secondClickJitter: NSPoint = .zero,
            forceClickCountOne: Bool = false
        ) {
            for c in 1...count {
                eventCounter += 1
                let ts = ProcessInfo.processInfo.systemUptime
                let targetPt = (c == 2) ? NSPoint(x: pt.x + secondClickJitter.x, y: pt.y + secondClickJitter.y) : pt
                let reportedCount = forceClickCountOne ? 1 : c
                if let down = NSEvent.mouseEvent(
                    with: .leftMouseDown,
                    location: targetPt,
                    modifierFlags: [],
                    timestamp: ts,
                    windowNumber: win.windowNumber,
                    context: nil,
                    eventNumber: eventCounter,
                    clickCount: reportedCount,
                    pressure: 1.0
                ) {
                    NativeCardClickCoordinator.shared.processMouseEvent(down)
                    win.sendEvent(down)
                }
                if let up = NSEvent.mouseEvent(
                    with: .leftMouseUp,
                    location: targetPt,
                    modifierFlags: [],
                    timestamp: ts + 0.012,
                    windowNumber: win.windowNumber,
                    context: nil,
                    eventNumber: eventCounter,
                    clickCount: reportedCount,
                    pressure: 0.0
                ) {
                    NativeCardClickCoordinator.shared.processMouseEvent(up)
                    win.sendEvent(up)
                }
                if c < count {
                    RunLoop.current.run(until: Date().addingTimeInterval(interClickDelay))
                }
            }
        }

        func resetSheetAndSelection(keepSelected: Bool = false) {
            if let sheet = win.attachedSheet { win.endSheet(sheet) }
            coord.inspectingDiscoverCandidate = nil
            coord.discoverPreviewSelection = keepSelected ? .candidate(cand1.uniqueKey) : nil
            // 等待超过系统 0.52s 双击时间窗，避免相邻测试用例首尾连击串台
            RunLoop.current.run(until: Date().addingTimeInterval(0.56))
        }

        // 通过锚点探针验证 Quick Look 缩放锚点严格绑定在顶部 172pt 图片预览框，并通过外层点击探针获取整张卡片几何矩形
        coord.selectDiscoverCandidateForPreview(cand1)
        hosting.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.08))
        let imageAnchorRect = try XCTUnwrap(findAnchorRect(in: hosting), "应能定位推荐候选卡片顶部图片预览框锚点")
        let cardRect = try XCTUnwrap(findContainingCardRect(for: imageAnchorRect, in: hosting), "应能定位整张推荐候选卡片几何矩形")
        XCTAssertEqual(imageAnchorRect.height, 172.0, accuracy: 1.5, "推荐卡片 Quick Look 缩放锚点必须严格对齐顶部 172pt 图片框")
        XCTAssertLessThan(
            imageAnchorRect.height,
            cardRect.height - 90.0,
            "缩放锚点绝不能包含卡片下半截标题文字与操作按钮区，防止空格关闭缩回时比例压扁与遮挡跳闪"
        )
        let imageCenterPt = NSPoint(x: imageAnchorRect.midX, y: imageAnchorRect.midY)

        // 验证生成的 .aspectFill 裁剪圆角过渡图像尺寸与顶部图片框 1:1 严格对齐
        let qlItem = WallpaperQuickLookItem(
            anchorKey: "discover:\(cand1.uniqueKey)",
            logicalIdentityKey: "discover:\(cand1.uniqueKey)",
            fileURL: imgURL,
            titleText: cand1.title,
            pixelSizeHint: CGSize(width: cand1.pixelWidth, height: cand1.pixelHeight)
        )
        let builtTransition = try XCTUnwrap(QuickLookPreviewCoordinator.shared.buildTransitionImage(for: qlItem))
        XCTAssertEqual(builtTransition.image.size.width, imageAnchorRect.width, accuracy: 0.5)
        XCTAssertEqual(builtTransition.image.size.height, imageAnchorRect.height, accuracy: 0.5)
        XCTAssertEqual(builtTransition.contentRect, NSRect(origin: .zero, size: builtTransition.image.size))

        // 0. 验证单击 0ms 零延迟立即聚焦选中（彻底消除 SwiftUI 355ms 双击消歧等待粘滞）
        resetSheetAndSelection(keepSelected: false)
        sendClicks(at: imageCenterPt, count: 1)
        XCTAssertEqual(
            coord.discoverPreviewSelection,
            .candidate(cand1.uniqueKey),
            "单击推荐卡片应在松开瞬间 0ms 立即亮起蓝色预览焦点框，支持紧接着按空格秒开预览"
        )
        XCTAssertNil(coord.inspectingDiscoverCandidate)

        // 1. 验证全卡片各个前景元素区域（图片、推荐理由胶囊、热度胶囊、长标题文字、画师尺寸文字）在未选中与已选中态下双击均 100% 弹出详情弹窗
        let cardRegions: [(String, NSPoint, Bool)] = [
            ("上半截缩略图中央（未预选中）", imageCenterPt, false),
            ("上半截缩略图中央（已预选中）", imageCenterPt, true),
            ("推荐理由胶囊文字（带 .help 提示）", NSPoint(x: cardRect.minX + 60, y: cardRect.minY + 92), false),
            ("原站热度胶囊文字（带 .help 提示）", NSPoint(x: cardRect.maxX - 45, y: cardRect.minY + 92), false),
            ("作品标题文字行", NSPoint(x: cardRect.minX + 60, y: cardRect.minY + 66), false),
            ("画师与分辨率文字行", NSPoint(x: cardRect.minX + 60, y: cardRect.minY + 48), true)
        ]
        for (regionName, pt, preSelected) in cardRegions {
            resetSheetAndSelection(keepSelected: preSelected)
            sendClicks(at: pt, count: 2)
            XCTAssertEqual(coord.discoverPreviewSelection, .candidate(cand1.uniqueKey))
            XCTAssertEqual(
                coord.inspectingDiscoverCandidate?.uniqueKey,
                cand1.uniqueKey,
                "双击推荐卡片[\(regionName)]必须稳定打开高清详情弹窗"
            )
        }

        // 2. 验证开启「三指拖移 + 轻点来点按」触控板场景：430ms 较长间隔 + 6pt 指腹微移 + 系统仅报两次 clickCount=1 时依然稳定识别双击
        resetSheetAndSelection(keepSelected: false)
        sendClicks(
            at: NSPoint(x: cardRect.minX + 60, y: cardRect.minY + 66),
            count: 2,
            interClickDelay: 0.43,
            secondClickJitter: NSPoint(x: 5, y: -3),
            forceClickCountOne: true
        )
        XCTAssertEqual(
            coord.inspectingDiscoverCandidate?.uniqueKey,
            cand1.uniqueKey,
            "触控板三指拖移消歧延迟（430ms 间隔 + 轻微指腹漂移）下双击同样必须稳定打开详情弹窗"
        )

        // 3. 验证前景动作按钮单击 0ms 生效、快速连点按钮绝不误触发卡片双击弹窗，且不喜欢模糊蒙版单击可恢复
        resetSheetAndSelection(keepSelected: false)

        func collectCardButtons(in root: NSView, within box: NSRect) -> [NSRect] {
            var rects: [NSRect] = []
            let cls = String(describing: type(of: root))
            if cls.contains("FocusRingView") {
                let r = root.convert(root.bounds, to: nil)
                if box.insetBy(dx: -2, dy: -2).contains(r) && r.midY < box.minY + 48 {
                    rects.append(r)
                }
            }
            for sub in root.subviews {
                rects.append(contentsOf: collectCardButtons(in: sub, within: box))
            }
            return rects
        }
        let bottomBtnRects = collectCardButtons(in: hosting, within: cardRect)
            .sorted { $0.minX < $1.minX }
        XCTAssertGreaterThanOrEqual(bottomBtnRects.count, 4)
        let dislikeBtnRect = bottomBtnRects[2]
        let dislikeBtnCenter = NSPoint(x: dislikeBtnRect.midX, y: dislikeBtnRect.midY)

        // 快速双击「👎 不喜欢」按钮（点下标记不喜欢、再点一下取消不喜欢）：两次都应走按钮动作，绝不弹出详情弹窗
        sendClicks(at: dislikeBtnCenter, count: 2)
        RunLoop.current.run(until: Date().addingTimeInterval(0.08))
        XCTAssertNil(coord.inspectingDiscoverCandidate, "快速连点卡片内部动作按钮绝不能误触发卡片详情弹窗")
        XCTAssertFalse(coord.isCandidateSoftDisliked(cand1), "连点两次不喜欢开关应开关抵消恢复原态")

        // 单击「👎 不喜欢」进入模糊蒙版态，再单击图片区蒙版验证正常恢复
        RunLoop.current.run(until: Date().addingTimeInterval(0.56))
        sendClicks(at: dislikeBtnCenter, count: 1)
        RunLoop.current.run(until: Date().addingTimeInterval(0.06))
        XCTAssertTrue(coord.isCandidateSoftDisliked(cand1))
        sendClicks(at: imageCenterPt, count: 1)
        RunLoop.current.run(until: Date().addingTimeInterval(0.08))
        XCTAssertFalse(coord.isCandidateSoftDisliked(cand1), "单击不喜欢模糊蒙版应立即撤销并恢复原图")

        // 4. 验证「以图寻觅」投放台底部的本地图库快选卡片：底部左侧标题文字区 0ms 单击聚焦空格预览、双击激活以图寻觅
        coord.clearSimilarSeedToDropzone()
        coord.selectDiscoverFeedMode(.similarSeed)
        coord.discoverPreviewSelection = .dropzoneQuickSeed(localWP.id)
        hosting.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.12))

        let quickSeedImageAnchorRect = try XCTUnwrap(findAnchorRect(in: hosting), "应能定位投放台快选种子图片框锚点")
        let quickSeedRect = try XCTUnwrap(findContainingCardRect(for: quickSeedImageAnchorRect, in: hosting), "应能定位投放台快选种子整卡矩形")
        XCTAssertEqual(quickSeedImageAnchorRect.height, 104.0, accuracy: 1.5, "快选卡片缩放锚点应精确对齐 104pt 缩略图框")
        coord.discoverPreviewSelection = nil
        RunLoop.current.run(until: Date().addingTimeInterval(0.56))

        let quickSeedTitlePt = NSPoint(x: quickSeedRect.minX + 45, y: quickSeedRect.minY + 14)
        sendClicks(at: quickSeedTitlePt, count: 1)
        XCTAssertEqual(
            coord.discoverPreviewSelection,
            .dropzoneQuickSeed(localWP.id),
            "单击快选卡片底部标题文字区应 0ms 选中聚焦该卡片以支持空格预览，而非直接跳走"
        )
        XCTAssertNil(coord.similarSeedDescriptor)

        RunLoop.current.run(until: Date().addingTimeInterval(0.56))
        sendClicks(at: quickSeedTitlePt, count: 2)
        RunLoop.current.run(until: Date().addingTimeInterval(0.12))
        XCTAssertEqual(
            coord.similarSeedDescriptor?.originKind,
            .libraryWallpaper(localWP.id),
            "双击快选卡片任意非按钮位置（含底部标题文字区）应立即激活以此图为种子的相似寻觅"
        )
    }

    // MARK: - 26. Quick Look 关闭/打开缩放几何对位（详情弹窗 .aspectFit 留白扣除 + 滚动边缘防压扁淡出）单元测试

    @MainActor
    func testQuickLookZoomAnchorAspectFitAndScrollClipThreshold() {
        // 1. 复现视频场景：详情弹窗容器 820 x 440（四周 padding 14），展示 1878 x 1280 作品
        let sheetContainer = NSRect(x: 100, y: 120, width: 820, height: 440)
        let imageAspect: CGFloat = 1878.0 / 1280.0
        let fitted = QuickLookPreviewCoordinator.computeTargetAnchorRectInWindow(
            anchorBoundsInWindow: sheetContainer,
            visibleClipInWindow: nil,
            layout: .aspectFit(horizontalInset: 14, verticalInset: 14, cornerRadius: 0),
            imageAspectRatio: imageAspect
        )

        // 可用区为 792 x 412，图像高占满 412，宽应为 412 * (1878 / 1280) ≈ 604.48，左右各留白 ~107.76pt
        XCTAssertEqual(fitted.height, 412.0, accuracy: 0.05)
        XCTAssertEqual(fitted.width, 412.0 * imageAspect, accuracy: 0.05)
        XCTAssertEqual(fitted.midX, sheetContainer.midX, accuracy: 0.05)
        XCTAssertEqual(fitted.midY, sheetContainer.midY, accuracy: 0.05)
        XCTAssertGreaterThan(fitted.minX - sheetContainer.minX, 100.0, "详情弹窗缩回目标框必须扣除左右衬底留白，消除结尾猛缩跳变")

        // 2. 竖版佳作卡片（300 x 172 容器，内边距水平 8 / 垂直 5，展示 1600 x 2800 竖图）
        let portraitCardBox = NSRect(x: 255, y: 460, width: 300, height: 172)
        let portraitAspect: CGFloat = 1600.0 / 2800.0
        let portraitFit = QuickLookPreviewCoordinator.computeTargetAnchorRectInWindow(
            anchorBoundsInWindow: portraitCardBox,
            visibleClipInWindow: nil,
            layout: .aspectFit(horizontalInset: 8, verticalInset: 5, cornerRadius: 6),
            imageAspectRatio: portraitAspect
        )
        XCTAssertEqual(portraitFit.height, 162.0, accuracy: 0.05)
        XCTAssertEqual(portraitFit.width, 162.0 * portraitAspect, accuracy: 0.05)
        XCTAssertEqual(portraitFit.midX, portraitCardBox.midX, accuracy: 0.05)

        // 3. 当卡片在 ScrollView 中超过 45% 面积已滚出视口（仅剩 50pt 细条可见）时，应返回 .zero 走系统居中淡出防面条压扁
        let cardImgBox = NSRect(x: 255, y: 550, width: 300, height: 172)
        let mostlyScrolledOutClip = NSRect(x: 237, y: 0, width: 963, height: 600) // 仅交集 y in [550, 600] 高 50pt (29% < 55%)
        let fadedOut = QuickLookPreviewCoordinator.computeTargetAnchorRectInWindow(
            anchorBoundsInWindow: cardImgBox,
            visibleClipInWindow: mostlyScrolledOutClip,
            layout: .aspectFill(topCornerRadius: 13, bottomCornerRadius: 0),
            imageAspectRatio: 16.0 / 9.0
        )
        XCTAssertEqual(fadedOut, .zero, "大部分滚出视口的卡片按空格关闭应优雅居中淡出，绝不缩向残缺窄条")
    }
}
