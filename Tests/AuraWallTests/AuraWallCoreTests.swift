import XCTest
import CoreGraphics
import CoreLocation
import SwiftUI
import AppKit
@testable import AuraWallCore

final class AuraWallCoreTests: XCTestCase {

    // MARK: - 1. 尺寸比例与清晰度等级分类测试

    func testAspectAndResolutionClassification() {
        XCTAssertEqual(AspectCategory.classify(width: 3840, height: 2160), .standardLandscape)
        XCTAssertEqual(AspectCategory.classify(width: 3024, height: 1964), .standardLandscape)
        XCTAssertEqual(AspectCategory.classify(width: 3440, height: 1440), .ultrawide)
        XCTAssertEqual(AspectCategory.classify(width: 5120, height: 1440), .ultrawide)
        XCTAssertEqual(AspectCategory.classify(width: 1440, height: 2560), .portrait)
        XCTAssertEqual(AspectCategory.classify(width: 2000, height: 2000), .square)

        XCTAssertEqual(ResolutionTier.classify(width: 1920, height: 1080), .fhd)
        XCTAssertEqual(ResolutionTier.classify(width: 2560, height: 1440), .qhd)
        XCTAssertEqual(ResolutionTier.classify(width: 3840, height: 2160), .uhd4K)
        XCTAssertEqual(ResolutionTier.classify(width: 5120, height: 2880), .uhd5K)
    }

    // MARK: - 2. 离线 12 标准色系聚类、明暗度与冷暖调准确性测试

    func testStandardColorAndBrightnessExtraction() {
        func makeSolidCGImage(r: CGFloat, g: CGFloat, b: CGFloat) -> CGImage {
            let cs = CGColorSpace(name: CGColorSpace.sRGB)!
            let ctx = CGContext(
                data: nil, width: 80, height: 80,
                bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )!
            ctx.setFillColor(CGColor(srgbRed: r, green: g, blue: b, alpha: 1.0))
            ctx.fill(CGRect(x: 0, y: 0, width: 80, height: 80))
            return ctx.makeImage()!
        }

        // 深海蓝 -> 蓝色系 + 暗色/中性 + 冷色调
        let blueMetrics = ImageAnalyzer.extractColorMetrics(from: makeSolidCGImage(r: 0.10, g: 0.35, b: 0.88))
        XCTAssertEqual(blueMetrics.standardColor, .blue)
        XCTAssertEqual(blueMetrics.warmth, .cool)

        // 烈日暖橙 -> 橙色系 + 暖色调
        let orangeMetrics = ImageAnalyzer.extractColorMetrics(from: makeSolidCGImage(r: 0.95, g: 0.50, b: 0.12))
        XCTAssertEqual(orangeMetrics.standardColor, .orange)
        XCTAssertEqual(orangeMetrics.warmth, .warm)

        // 极简纯白 -> 白色系 + 亮色系
        let whiteMetrics = ImageAnalyzer.extractColorMetrics(from: makeSolidCGImage(r: 0.96, g: 0.96, b: 0.97))
        XCTAssertEqual(whiteMetrics.standardColor, .white)
        XCTAssertEqual(whiteMetrics.brightness, .light)

        // 曜石深黑 -> 黑色系 + 暗色系
        let blackMetrics = ImageAnalyzer.extractColorMetrics(from: makeSolidCGImage(r: 0.06, g: 0.07, b: 0.09))
        XCTAssertEqual(blackMetrics.standardColor, .black)
        XCTAssertEqual(blackMetrics.brightness, .dark)

        // 樱花粉 -> 粉色系
        let pinkMetrics = ImageAnalyzer.extractColorMetrics(from: makeSolidCGImage(r: 0.96, g: 0.58, b: 0.76))
        XCTAssertEqual(pinkMetrics.standardColor, .pink)

        // 木质棕 -> 棕色系
        let brownMetrics = ImageAnalyzer.extractColorMetrics(from: makeSolidCGImage(r: 0.48, g: 0.30, b: 0.16))
        XCTAssertEqual(brownMetrics.standardColor, .brown)

        // 回归测试：75% 翡翠绿渐变天空 + 底部 25% 接近纯黑的山峦剪影 -> 必须识别为绿色系而非黑色系
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let forestCtx = CGContext(
            data: nil, width: 120, height: 120,
            bitsPerComponent: 8, bytesPerRow: 0, space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        let gradColors = [
            CGColor(srgbRed: 0.10, green: 0.32, blue: 0.24, alpha: 1.0),
            CGColor(srgbRed: 0.24, green: 0.65, blue: 0.50, alpha: 1.0),
            CGColor(srgbRed: 0.68, green: 0.88, blue: 0.82, alpha: 1.0)
        ] as CFArray
        let grad = CGGradient(colorsSpace: cs, colors: gradColors, locations: [0.0, 0.5, 1.0])!
        forestCtx.drawLinearGradient(grad, start: CGPoint(x: 60, y: 30), end: CGPoint(x: 60, y: 120), options: [])
        forestCtx.setFillColor(CGColor(srgbRed: 0.02, green: 0.05, blue: 0.04, alpha: 1.0))
        forestCtx.fill(CGRect(x: 0, y: 0, width: 120, height: 32))
        let forestMetrics = ImageAnalyzer.extractColorMetrics(from: forestCtx.makeImage()!)
        XCTAssertEqual(forestMetrics.standardColor, .green)
        XCTAssertNotEqual(forestMetrics.primaryHex, "#050D0A")
    }

    // MARK: - 3. 跨午夜时间段与优先级规则冲突裁决及回退测试

    func testCrossMidnightTimeWindowAndPriorityFallback() {
        let nightWindow = TimeWindowCondition(startHour: 20, endHour: 7)
        XCTAssertTrue(nightWindow.matches(minuteOfDay: 22 * 60 + 30)) // 22:30 命中
        XCTAssertTrue(nightWindow.matches(minuteOfDay: 2 * 60 + 15))  // 凌晨 02:15 命中
        XCTAssertFalse(nightWindow.matches(minuteOfDay: 13 * 60))     // 下午 13:00 不命中

        // P1: 打开 Xcode 专注规则 (优先级 0)
        let codingRule = ScheduleRuleItem(
            name: "编码专注",
            priority: 0,
            conditions: RuleConditionSet(targetApps: ["Xcode", "Cursor"], appMatchMode: .frontmostActive)
        )
        // P2: 夜间深色规则 (优先级 10)
        let nightRule = ScheduleRuleItem(
            name: "夜间深色",
            priority: 10,
            conditions: RuleConditionSet(
                timeWindow: nightWindow,
                appearanceMode: .dark
            )
        )

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        let nightDate = calendar.date(from: DateComponents(year: 2026, month: 12, day: 25, hour: 23, minute: 0))!

        // 场景 A：深夜 + 深色模式 + 前台正在用 Xcode -> P1 编码专注胜出
        let codingEnv = EnvironmentSnapshot(
            timestamp: nightDate,
            appearance: .dark,
            frontmostAppName: "Xcode"
        )
        let winnerA = RuleEngine.evaluateWinningRule(rules: [nightRule, codingRule], snapshot: codingEnv, calendar: calendar)
        XCTAssertEqual(winnerA?.name, "编码专注")

        // 场景 B：退出 Xcode 切到 Safari，但依然是深夜 + 深色模式 -> 自动无缝回退到 P2 夜间深色
        let browsingEnv = EnvironmentSnapshot(
            timestamp: nightDate,
            appearance: .dark,
            frontmostAppName: "Safari"
        )
        let winnerB = RuleEngine.evaluateWinningRule(rules: [nightRule, codingRule], snapshot: browsingEnv, calendar: calendar)
        XCTAssertEqual(winnerB?.name, "夜间深色")

        // 场景 C：白天 14:00 + 浅色模式 + Safari -> 两条规则均不命中，返回 nil（由默认兜底壁纸池接管）
        let noonDate = calendar.date(from: DateComponents(year: 2026, month: 12, day: 25, hour: 14, minute: 0))!
        let dayEnv = EnvironmentSnapshot(
            timestamp: noonDate,
            appearance: .light,
            frontmostAppName: "Safari"
        )
        let winnerC = RuleEngine.evaluateWinningRule(rules: [nightRule, codingRule], snapshot: dayEnv, calendar: calendar)
        XCTAssertNil(winnerC)
    }

    // MARK: - 4. 多屏幕横竖比例智能过滤与规则级屏蔽测试

    func testMultiScreenAspectFilteringAndRuleExclusion() {
        let landscapeWP = WallpaperItem(
            title: "4K 横屏山脉",
            filePath: "/tmp/land.jpg",
            fileHash: "hash_land",
            pixelWidth: 3840,
            pixelHeight: 2160,
            standardColor: .blue,
            brightness: .dark,
            styleCategory: .nature
        )
        let portraitWP = WallpaperItem(
            title: "竖屏深海",
            filePath: "/tmp/port.jpg",
            fileHash: "hash_port",
            pixelWidth: 2160,
            pixelHeight: 3840,
            standardColor: .blue,
            brightness: .dark,
            styleCategory: .nature
        )

        let rule = ScheduleRuleItem(
            name: "蓝色暗调池",
            priority: 0,
            targetType: .smartFilter,
            smartFilter: SmartFilterCriteria(colorCategories: [.blue], brightnessLevels: [.dark]),
            enforceAspectMatch: true
        )

        let portraitScreen = ConnectedScreenInfo(
            id: "s_vertical",
            localizedName: "Dell Vertical",
            pixelWidth: 1440,
            pixelHeight: 2560,
            isBuiltIn: false
        )
        let landscapeScreen = ConnectedScreenInfo(
            id: "s_main",
            localizedName: "Built-in Retina",
            pixelWidth: 3024,
            pixelHeight: 1964,
            isBuiltIn: true
        )

        // 竖屏自动抽到竖版壁纸
        let portCandidates = RuleEngine.candidateWallpapers(
            for: rule,
            screen: portraitScreen,
            allWallpapers: [landscapeWP, portraitWP],
            albums: [],
            checkFileExistence: false
        )
        XCTAssertEqual(portCandidates.map(\.id), [portraitWP.id])

        // 横屏自动抽到横版壁纸
        let landCandidates = RuleEngine.candidateWallpapers(
            for: rule,
            screen: landscapeScreen,
            allWallpapers: [landscapeWP, portraitWP],
            albums: [],
            checkFileExistence: false
        )
        XCTAssertEqual(landCandidates.map(\.id), [landscapeWP.id])

        // 在当前规则中屏蔽 landscapeWP 后，候选池不再包含它
        rule.excludedWallpaperIds.append(landscapeWP.id)
        let afterExclude = RuleEngine.candidateWallpapers(
            for: rule,
            screen: nil,
            allWallpapers: [landscapeWP, portraitWP],
            albums: [],
            checkFileExistence: false
        )
        XCTAssertEqual(afterExclude.map(\.id), [portraitWP.id])
    }

    // MARK: - 5. Pixiv / Wallhaven / Twitter 原图 URL 穿透提取测试

    func testWebOriginalURLUpgraders() {
        // Pixiv 缩略图 -> img-original 真原图升级
        let pxThumb = "https://i.pximg.net/c/540x540_70/img-master/img/2025/08/15/19/30/12/121456789_p0_master1200.jpg"
        let pxOrig = SiteURLParser.upgradePixivThumbnailToOriginal(pxThumb)
        XCTAssertEqual(pxOrig, "https://i.pximg.net/img-original/img/2025/08/15/19/30/12/121456789_p0.png")

        // Wallhaven 短链与缩略图提取 6 位 ID
        XCTAssertEqual(SiteURLParser.extractWallhavenId(from: "https://wallhaven.cc/w/zy8x9w"), "zy8x9w")
        XCTAssertEqual(SiteURLParser.extractWallhavenId(from: "https://th.wallhaven.cc/small/zy/zy8x9w.jpg"), "zy8x9w")

        // Twitter 图片升级为 name=orig
        let twURL = URL(string: "https://pbs.twimg.com/media/GAbCdEfXgAA1234.jpg?name=medium")!
        let upgradedTw = SiteURLParser.upgradeTwitterImageURL(twURL)
        XCTAssertTrue(upgradedTw.contains("name=orig"))

        // 多平台本地文件名智能元数据推断（Pixiv 带原标题 / Wallhaven / Konachan 带内联标签）
        let pxInferred = StorageService.inferPlatformMetadataFromFilename("[2527]【C91】新刊表紙-60514264")
        XCTAssertEqual(pxInferred?.platform, .pixiv)
        XCTAssertEqual(pxInferred?.artworkId, "60514264")
        XCTAssertEqual(pxInferred?.extractedOriginalTitle, "【C91】新刊表紙")

        let whInferred = StorageService.inferPlatformMetadataFromFilename("wallhaven-5779j8")
        XCTAssertEqual(whInferred?.platform, .wallhaven)
        XCTAssertEqual(whInferred?.artworkId, "5779j8")

        let kcInferred = StorageService.inferPlatformMetadataFromFilename("Konachan.com - 314632 azur_lane dress")
        XCTAssertEqual(kcInferred?.platform, .konachan)
        XCTAssertEqual(kcInferred?.artworkId, "314632")
        XCTAssertEqual(kcInferred?.inlineTags, ["azur lane", "dress"])

        // IQDB 反向搜原图 HTML 解析验证（含相对路径缩略预览图提取）
        let mockIQDB = """
        <table><tr><th>Best match</th></tr><tr><td class='image'><a href="//danbooru.donmai.us/posts/3422402"><img src='/thu/thu_abc123.jpg' alt="Tags: furai scenery"></a></td></tr><tr><td>2000×1240 [Safe]</td></tr><tr><td>95% similarity</td></tr></table>
        """
        let hits = OriginalImageSearcher.parseIQDBHTMLMatches(mockIQDB)
        XCTAssertEqual(hits.count, 1)
        XCTAssertEqual(hits.first?.href, "https://danbooru.donmai.us/posts/3422402")
        XCTAssertEqual(hits.first?.thumbnailUrl, "https://iqdb.org/thu/thu_abc123.jpg")
        XCTAssertEqual(hits.first?.similarity, 95)
        XCTAssertEqual(hits.first?.width, 2000)
        XCTAssertEqual(hits.first?.height, 1240)
        XCTAssertEqual(OriginalImageSearcher.sauceNAOApiKeyObtainURL.absoluteString, "https://saucenao.com/user.php?page=search-api")
    }

    // MARK: - 5b. 下载前多维画质对比评估（非盲目比文件大小）与原位覆盖原图单元测试

    func testMultiDimensionalImageQualityAssessment() {
        // 1. 魔数真实编码格式识别（区分无损 PNG / 无损 VP8L WebP / 有损 VP8 WebP / 有损 JPG）
        let pngHeader = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 0])
        XCTAssertEqual(StorageService.detectImageEncodingQuality(from: pngHeader), .lossless(formatName: "PNG"))

        let jpgHeader = Data([0xFF, 0xD8, 0xFF, 0xE0, 0, 0x10, 0x4A, 0x46, 0x49, 0x46, 0, 1])
        XCTAssertEqual(StorageService.detectImageEncodingQuality(from: jpgHeader), .lossyLegacy(formatName: "JPG"))

        let losslessWebPHeader = Data("RIFF\0\0\0\0WEBPVP8L\0\0\0\0".utf8)
        XCTAssertEqual(StorageService.detectImageEncodingQuality(from: losslessWebPHeader), .lossless(formatName: "WebP"))

        let lossyWebPHeader = Data("RIFF\0\0\0\0WEBPVP8 \0\0\0\0".utf8)
        XCTAssertEqual(StorageService.detectImageEncodingQuality(from: lossyWebPHeader), .lossyModern(formatName: "WebP"))

        // 2. 场景 A：同分辨率下，本地是体积虚大的有损 JPG (4.2 MB)，来源是体积更紧凑的原站无损 PNG (3.1 MB)
        // 验证：算法看重无损编码品质而非文件 MB 大小，必须推荐升级覆盖！
        let bloatedLocalJPG = LocalImageQualitySummary(
            pixelWidth: 2560,
            pixelHeight: 1440,
            fileSizeBytes: 4_200_000,
            encoding: .lossyLegacy(formatName: "JPG")
        )
        let compactRemotePNG = OriginalSearchMatch(
            engineBadge: "Pixiv 原始画师出处",
            similarityPercent: 98,
            title: "星穹原画",
            platform: .pixiv,
            sourcePageUrl: "https://www.pixiv.net/artworks/10001",
            hdImageUrl: "https://i.pximg.net/img-original/img/10001_p0.png",
            pixelWidth: 2560,
            pixelHeight: 1440,
            fileSizeBytes: 3_100_000,
            remoteEncoding: .lossless(formatName: "PNG")
        )
        XCTAssertEqual(compactRemotePNG.assessQuality(against: bloatedLocalJPG).recommendation, .upgradeRecommended)

        // 3. 场景 B：同分辨率下，本地已是无损 PNG (6.0 MB)，来源也是同尺寸无损 PNG 但体积略大 (7.2 MB)
        // 验证：双方像素 100% 无损等价，绝不因体积差异误导下载，必须判定 skipDownload！
        let localLossless4K = LocalImageQualitySummary(
            pixelWidth: 3840,
            pixelHeight: 2160,
            fileSizeBytes: 6_000_000,
            encoding: .lossless(formatName: "PNG")
        )
        let largerFileSameLossless4K = OriginalSearchMatch(
            engineBadge: "Danbooru 无损源",
            similarityPercent: 99,
            title: "4K 原画",
            platform: .web,
            sourcePageUrl: "https://danbooru.donmai.us/posts/1",
            hdImageUrl: "https://cdn.donmai.us/original/test.png",
            pixelWidth: 3840,
            pixelHeight: 2160,
            fileSizeBytes: 7_200_000,
            remoteEncoding: .lossless(formatName: "PNG")
        )
        XCTAssertEqual(largerFileSameLossless4K.assessQuality(against: localLossless4K).recommendation, .skipDownload)
        XCTAssertTrue(
            largerFileSameLossless4K.hasDownloadableOriginal,
            "即使系统判定已达最优画质无需下载，只要携带有效原图直链就必须保留手动下载入口供肉眼细节/差分裁决"
        )

        // 4. 场景 C：来源图分辨率低于本地图 (1920x1080 < 3840x2160) -> 无需下载
        let lowerResMatch = OriginalSearchMatch(
            engineBadge: "镜像站采样版",
            similarityPercent: 96,
            title: "1080P 采样版",
            platform: .web,
            sourcePageUrl: "https://example.com/post/1",
            hdImageUrl: "https://example.com/sample.png",
            pixelWidth: 1920,
            pixelHeight: 1080
        )
        XCTAssertEqual(lowerResMatch.assessQuality(against: localLossless4K).recommendation, .skipDownload)
        XCTAssertTrue(lowerResMatch.hasDownloadableOriginal)

        let webPageOnlyMatch = OriginalSearchMatch(
            engineBadge: "纯网页溯源",
            similarityPercent: 92,
            title: "仅网页无原图直链",
            platform: .web,
            sourcePageUrl: "https://example.com/post/2",
            hdImageUrl: "   "
        )
        XCTAssertFalse(webPageOnlyMatch.hasDownloadableOriginal)

        // 5. 场景 D：本地图片被裁切过 (1920x1080)，来源保留了未裁切完整高度 (1920x1360) -> 推荐升级覆盖
        let croppedLocal = LocalImageQualitySummary(
            pixelWidth: 1920,
            pixelHeight: 1080,
            fileSizeBytes: 1_500_000,
            encoding: .lossless(formatName: "PNG")
        )
        let uncroppedRemote = OriginalSearchMatch(
            engineBadge: "Pixiv 原始出处",
            similarityPercent: 93,
            title: "完整构图版",
            platform: .pixiv,
            sourcePageUrl: "https://www.pixiv.net/artworks/10002",
            hdImageUrl: "https://i.pximg.net/img-original/img/10002_p0.png",
            pixelWidth: 1920,
            pixelHeight: 1360
        )
        XCTAssertEqual(uncroppedRemote.assessQuality(against: croppedLocal).recommendation, .upgradeRecommended)

        // 6. 场景 E：同尺寸均为有损 JPG，但本地遭受过重度二次压缩 (3840x2160 仅 280KB, BPP ≈ 0.27) vs 原站高保真母版 (2.6MB) -> 推荐升级
        let heavilyCompressedLocal = LocalImageQualitySummary(
            pixelWidth: 3840,
            pixelHeight: 2160,
            fileSizeBytes: 280_000,
            encoding: .lossyLegacy(formatName: "JPG")
        )
        let masterRemoteJPG = OriginalSearchMatch(
            engineBadge: "Pixiv 原始出处",
            similarityPercent: 97,
            title: "高码率首发原片",
            platform: .pixiv,
            sourcePageUrl: "https://www.pixiv.net/artworks/10003",
            hdImageUrl: "https://i.pximg.net/img-original/img/10003_p0.jpg",
            pixelWidth: 3840,
            pixelHeight: 2160,
            fileSizeBytes: 2_600_000,
            remoteEncoding: .lossyLegacy(formatName: "JPG")
        )
        XCTAssertEqual(masterRemoteJPG.assessQuality(against: heavilyCompressedLocal).recommendation, .upgradeRecommended)
    }

    @MainActor
    func testInPlaceOriginalOverwriteReplacesFileAndPreservesRelations() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("AuraWallOverwriteTest_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        func makeImageData(width: Int, height: Int, asPNG: Bool) -> Data {
            let cs = CGColorSpace(name: CGColorSpace.sRGB)!
            let ctx = CGContext(
                data: nil, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )!
            ctx.setFillColor(CGColor(srgbRed: 0.16, green: 0.42, blue: 0.86, alpha: 1.0))
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
            let cg = ctx.makeImage()!
            let rep = NSBitmapImageRep(cgImage: cg)
            if asPNG {
                return rep.representation(using: .png, properties: [:])!
            } else {
                return rep.representation(using: .jpeg, properties: [.compressionFactor: 0.72])!
            }
        }

        // 1. 先写入一张 640x360 的低清有损 .jpg 壁纸
        let oldJPGURL = tempDir.appendingPathComponent("artwork_889900.jpg")
        let lowResJPG = makeImageData(width: 640, height: 360, asPNG: false)
        try lowResJPG.write(to: oldJPGURL)

        let coord = AppCoordinator(inMemoryOnly: true)
        let (oldHash, oldSize) = try StorageService.shared.computeFastFileHash(for: oldJPGURL)
        let item = WallpaperItem(
            title: "artwork_889900",
            filePath: oldJPGURL.path,
            fileHash: oldHash,
            fileSizeBytes: oldSize,
            storageType: .managed,
            pixelWidth: 640,
            pixelHeight: 360,
            tags: [
                WallpaperTagEntry(name: "我的手动标签", source: .manual),
                WallpaperTagEntry(name: "横屏精选", source: .folder)
            ],
            isFavorite: true
        )
        let album = AlbumItem(name: "最爱插画集", wallpaperIds: [item.id])
        coord.modelContext.insert(item)
        coord.modelContext.insert(album)
        try coord.modelContext.save()
        coord.reloadAllDataFromStore()

        let originalId = item.id
        XCTAssertEqual(coord.wallpapers.count, 1)

        // 2. 模拟搜出 1920x1080 无损 PNG 真原图并执行原位覆盖
        let hdPNGData = makeImageData(width: 1920, height: 1080, asPNG: true)
        let match = OriginalSearchMatch(
            engineBadge: "✦ Pixiv 原始画师出处",
            similarityPercent: 98,
            title: "蒼穹の彼方",
            authorName: "TestPainter",
            platform: .pixiv,
            artworkId: "889900",
            sourcePageUrl: "https://www.pixiv.net/artworks/889900",
            hdImageUrl: "https://i.pximg.net/img-original/img/889900_p0.png",
            pixelWidth: 1920,
            pixelHeight: 1080,
            remoteEncoding: .lossless(formatName: "PNG"),
            tags: ["青空", "幻想风景"]
        )

        let upgraded = try await coord.applyInPlaceOriginalOverwrite(
            forWallpaperId: originalId,
            newData: hdPNGData,
            detectedExtension: "png",
            match: match
        )

        // 3. 验证没有产生多余重复条目，旧 .jpg 已清理且同目录自动升级为 .png，收藏/相册/自定义标签 100% 保留
        XCTAssertEqual(coord.wallpapers.count, 1)
        XCTAssertEqual(upgraded.id, originalId)
        XCTAssertFalse(FileManager.default.fileExists(atPath: oldJPGURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: upgraded.fileURL.path))
        XCTAssertEqual(upgraded.fileURL.pathExtension, "png")
        XCTAssertEqual(upgraded.pixelWidth, 1920)
        XCTAssertEqual(upgraded.pixelHeight, 1080)
        XCTAssertEqual(upgraded.originalTitle, "蒼穹の彼方")
        XCTAssertEqual(upgraded.authorName, "TestPainter")
        XCTAssertTrue(upgraded.isFavorite)
        XCTAssertEqual(coord.albums.first?.wallpaperIds, [originalId])

        let tagNames = Set(upgraded.tags.map(\.name))
        XCTAssertTrue(tagNames.contains("我的手动标签"))
        XCTAssertTrue(tagNames.contains("横屏精选"))
        XCTAssertTrue(tagNames.contains("青空"))

        // 4. 验证原位覆盖自动建立了安全撤回备份，点击撤回后 100% 无损还原为原 .jpg 文件、清理 .png 新文件并还原原始元数据
        XCTAssertTrue(coord.canUndoOriginalOverwrite(for: originalId))
        XCTAssertEqual(coord.overwriteUndoCount(for: originalId), 1)
        XCTAssertEqual(coord.latestOverwriteUndoSnapshot(for: originalId)?.previousDisplayFileName, "artwork_889900.jpg")

        let restored = try await coord.undoInPlaceOriginalOverwrite(forWallpaperId: originalId)
        XCTAssertEqual(restored.id, originalId)
        XCTAssertFalse(coord.canUndoOriginalOverwrite(for: originalId))
        XCTAssertTrue(FileManager.default.fileExists(atPath: oldJPGURL.path), "原 .jpg 路径必须已无损还原")
        XCTAssertFalse(FileManager.default.fileExists(atPath: tempDir.appendingPathComponent("artwork_889900.png").path), "覆盖产生的 .png 新后缀文件应在撤回后自动清理")
        XCTAssertEqual(try Data(contentsOf: oldJPGURL), lowResJPG, "撤回后的物理文件字节必须与覆盖前本地原图 100% 一致")
        XCTAssertEqual(restored.pixelWidth, 640)
        XCTAssertEqual(restored.pixelHeight, 360)
        XCTAssertNil(restored.originalTitle)
        XCTAssertNil(restored.authorName)
        XCTAssertEqual(restored.sourcePlatform, .local)
        XCTAssertTrue(restored.isFavorite)
        XCTAssertEqual(coord.albums.first?.wallpaperIds, [originalId])

        let restoredTags = Set(restored.tags.map(\.name))
        XCTAssertTrue(restoredTags.contains("我的手动标签"))
        XCTAssertTrue(restoredTags.contains("横屏精选"))
        XCTAssertFalse(restoredTags.contains("青空"), "撤回覆盖后应彻底清除覆盖引入的原站标签")
    }

    @MainActor
    func testMultiStepOverwriteUndoPersistenceAndMetadataAdoptionUndo() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("AuraWallUndoPersistTest_\(UUID().uuidString)", isDirectory: true)
        let backupDir = tempDir.appendingPathComponent("Backups", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        func makeColoredImageData(width: Int, height: Int, red: CGFloat, asPNG: Bool) -> Data {
            let cs = CGColorSpace(name: CGColorSpace.sRGB)!
            let ctx = CGContext(
                data: nil, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )!
            ctx.setFillColor(CGColor(srgbRed: red, green: 0.35, blue: 0.75, alpha: 1.0))
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
            let cg = ctx.makeImage()!
            let rep = NSBitmapImageRep(cgImage: cg)
            return asPNG
                ? rep.representation(using: .png, properties: [:])!
                : rep.representation(using: .jpeg, properties: [.compressionFactor: 0.8])!
        }

        // 1. 准备本地原始壁纸 V0 (1920x1080 JPG) 并预置搜原图缓存
        let localURL = tempDir.appendingPathComponent("gamersky_039origin_077.jpg")
        let v0Data = makeColoredImageData(width: 1920, height: 1080, red: 0.12, asPNG: false)
        try v0Data.write(to: localURL)

        let coordA = AppCoordinator(inMemoryOnly: true, customOverwriteBackupDirectory: backupDir)
        let (v0Hash, v0Size) = try StorageService.shared.computeFastFileHash(for: localURL)
        let wpId = UUID()
        let item = WallpaperItem(
            id: wpId,
            title: "gamersky_039origin_077",
            filePath: localURL.path,
            fileHash: v0Hash,
            fileSizeBytes: v0Size,
            storageType: .managed,
            pixelWidth: 1920,
            pixelHeight: 1080,
            tags: [WallpaperTagEntry(name: "东京塔夜景", source: .manual)]
        )
        coordA.modelContext.insert(item)
        try coordA.modelContext.save()
        coordA.reloadAllDataFromStore()

        let wrongMatch = OriginalSearchMatch(
            engineBadge: "SauceNAO · Pixiv 真原图",
            similarityPercent: 70,
            title: "Test",
            authorName: "水面",
            platform: .pixiv,
            artworkId: "12345001",
            sourcePageUrl: "https://www.pixiv.net/artworks/12345001",
            hdImageUrl: "https://i.pximg.net/img-original/img/12345001_p0.jpg",
            pixelWidth: 1920,
            pixelHeight: 1281,
            remoteEncoding: .lossyLegacy(formatName: "JPG"),
            tags: ["摹写"]
        )
        let trueMatch = OriginalSearchMatch(
            engineBadge: "✦ Pixiv 原始画师出处",
            similarityPercent: 97,
            title: "東京タワーの夜",
            authorName: "TrueArtist",
            platform: .pixiv,
            artworkId: "99887766",
            sourcePageUrl: "https://www.pixiv.net/artworks/99887766",
            hdImageUrl: "https://i.pximg.net/img-original/img/99887766_p0.png",
            pixelWidth: 2560,
            pixelHeight: 1440,
            remoteEncoding: .lossless(formatName: "PNG"),
            tags: ["東京タワー", "夜景"]
        )

        let cacheEntry = OriginalSearchCacheEntry(
            cacheKey: v0Hash,
            matches: [trueMatch, wrongMatch],
            searchedAt: Date(),
            authFingerprint: coordA.currentSiteAuthBundle.searchCacheAuthFingerprint
        )
        await OriginalImageSearcher.shared.storeSearchCacheEntry(cacheEntry)

        // 2. 先验证「采纳命名与标签」及通过 ToastAction 一键撤回
        coordA.adoptSearchMatchMetadata(wrongMatch, for: item)
        XCTAssertEqual(item.originalTitle, "Test")
        XCTAssertTrue(item.tags.contains(where: { $0.name == "摹写" }))
        XCTAssertEqual(coordA.toastAction?.title, "撤回")

        coordA.triggerToastAction()
        XCTAssertNil(item.originalTitle)
        XCTAssertNil(item.authorName)
        XCTAssertFalse(item.tags.contains(where: { $0.name == "摹写" }))
        XCTAssertEqual(item.tags.map(\.name), ["东京塔夜景"])

        // 3. 连续执行两次覆盖：V0 (1920x1080 JPG) -> V1 (1920x1281 误匹配 JPG) -> V2 (2560x1440 PNG)
        let v1Data = makeColoredImageData(width: 1920, height: 1281, red: 0.55, asPNG: false)
        _ = try await coordA.applyInPlaceOriginalOverwrite(
            forWallpaperId: wpId,
            newData: v1Data,
            detectedExtension: "jpg",
            match: wrongMatch
        )
        XCTAssertEqual(coordA.overwriteUndoCount(for: wpId), 1)

        // 验证损坏数据覆盖失败时绝不破坏已有撤回栈，也不会残留孤儿备份文件
        do {
            _ = try await coordA.applyInPlaceOriginalOverwrite(
                forWallpaperId: wpId,
                newData: Data("invalid_image_bytes".utf8),
                detectedExtension: "png",
                match: trueMatch
            )
            XCTFail("损坏的图像数据应当中止覆盖")
        } catch {
            XCTAssertEqual(coordA.overwriteUndoCount(for: wpId), 1)
        }

        let v2Data = makeColoredImageData(width: 2560, height: 1440, red: 0.82, asPNG: true)
        let v2Item = try await coordA.applyInPlaceOriginalOverwrite(
            forWallpaperId: wpId,
            newData: v2Data,
            detectedExtension: "png",
            match: trueMatch
        )
        XCTAssertEqual(coordA.overwriteUndoCount(for: wpId), 2)
        XCTAssertTrue(FileManager.default.fileExists(atPath: backupDir.appendingPathComponent("manifest.json").path))

        // 4. 模拟应用重启：清空内存撤回栈后，从磁盘 manifest.json 重新加载并校验两步撤回栈完整恢复，再连撤两步回到最初的 V0
        let rawManifestData = try Data(contentsOf: backupDir.appendingPathComponent("manifest.json"))
        let manifestDecoder = JSONDecoder()
        manifestDecoder.dateDecodingStrategy = .iso8601
        let decodedEntries = try manifestDecoder.decode([OriginalOverwriteUndoSnapshot].self, from: rawManifestData)
        XCTAssertEqual(decodedEntries.count, 2)

        coordA.loadAndPruneOverwriteUndoManifest()
        XCTAssertEqual(coordA.overwriteUndoCount(for: wpId), 2)

        let step1Restored = try await coordA.undoInPlaceOriginalOverwrite(forWallpaperId: v2Item.id)
        XCTAssertEqual(step1Restored.pixelWidth, 1920)
        XCTAssertEqual(step1Restored.pixelHeight, 1281)
        XCTAssertEqual(step1Restored.originalTitle, "Test")
        XCTAssertEqual(coordA.overwriteUndoCount(for: wpId), 1)

        // 第二次模拟重启恢复剩余的 1 步备份并撤回到底
        coordA.loadAndPruneOverwriteUndoManifest()
        XCTAssertEqual(coordA.overwriteUndoCount(for: wpId), 1)

        let step2Restored = try await coordA.undoInPlaceOriginalOverwrite(forWallpaperId: wpId)
        XCTAssertEqual(step2Restored.pixelWidth, 1920)
        XCTAssertEqual(step2Restored.pixelHeight, 1080)
        XCTAssertNil(step2Restored.originalTitle)
        XCTAssertEqual(try Data(contentsOf: localURL), v0Data)
        XCTAssertEqual(step2Restored.fileHash, v0Hash)
        XCTAssertEqual(coordA.overwriteUndoCount(for: wpId), 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: backupDir.appendingPathComponent("manifest.json").path), "全部撤回完毕后 manifest.json 应自动清理干净")

        // 验证搜原图缓存已随两次撤回无损迁回最初的 v0Hash，面板无需重新联网搜索
        let migratedCache = await OriginalImageSearcher.shared.cachedSearchEntry(
            cacheKey: v0Hash,
            auth: coordA.currentSiteAuthBundle
        )
        XCTAssertEqual(migratedCache?.matches.count, 2)
        await OriginalImageSearcher.shared.invalidateCache(forKey: v0Hash)
    }

    // MARK: - 5b. 多站点完整 Cookie / cURL / Headers / JSON / Netscape 智能解析测试

    func testSiteCredentialMultiFormatParsing() {
        // 1. Pixiv 完整浏览器请求头 Cookie 字符串（含前缀与多个字段）
        let rawPixivHeader = "Cookie: first_visit_datetime_pc=2025-01-01; p_ab_id=8; PHPSESSID=28491023_aBcDeFgHiJkLmNoPqRsTuVwXyZ; cf_clearance=cf_token_123; device_token=dev_tok_456"
        let pxParsed = SiteCredentialService.parse(rawInput: rawPixivHeader, for: .pixiv)
        XCTAssertFalse(pxParsed.isEmpty)
        XCTAssertEqual(pxParsed.cookieValue(for: "PHPSESSID"), "28491023_aBcDeFgHiJkLmNoPqRsTuVwXyZ")
        XCTAssertEqual(pxParsed.extractedUserId, "28491023")
        XCTAssertNil(pxParsed.localWarning)
        XCTAssertEqual(pxParsed.cookiePairs.count, 5)
        XCTAssertFalse(pxParsed.normalizedCookieHeader.lowercased().hasPrefix("cookie:"))

        // 2. Copy as cURL 多行命令（自动提取 Cookie 与匹配的浏览器 User-Agent）
        let curlText = """
        curl 'https://www.pixiv.net/artworks/118654321' \\
          -H 'accept: application/json' \\
          -H 'user-agent: Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) Chrome/128.0.0.0 Safari/537.36' \\
          -H 'cookie: PHPSESSID=99112233_secretSessionToken; __cf_bm=cf_bm_val'
        """
        let curlParsed = SiteCredentialService.parse(rawInput: curlText, for: .pixiv)
        XCTAssertEqual(curlParsed.detectedFormat, "cURL 请求命令")
        XCTAssertEqual(curlParsed.extractedUserId, "99112233")
        XCTAssertTrue(curlParsed.extractedUserAgent?.contains("Chrome/128.0.0.0") == true)
        XCTAssertEqual(curlParsed.cookieValue(for: "__cf_bm"), "cf_bm_val")

        // 3. 缺少 PHPSESSID 的残缺 Pixiv Cookie -> 必须生成静态诊断提醒
        let incompletePixiv = "first_visit_datetime_pc=2025-01-01; p_ab_id=4"
        let incompleteParsed = SiteCredentialService.parse(rawInput: incompletePixiv, for: .pixiv)
        XCTAssertNotNil(incompleteParsed.localWarning)

        // 4. Cookie-Editor 导出的多域名 JSON 数组 -> 自动筛选目标域名
        let jsonCookies = """
        [
          {"domain": ".google.com", "name": "NID", "value": "ignore_me"},
          {"domain": ".pixiv.net", "name": "PHPSESSID", "value": "776655_jsonToken"},
          {"domain": ".pixiv.net", "name": "cf_clearance", "value": "json_cf"}
        ]
        """
        let jsonParsed = SiteCredentialService.parse(rawInput: jsonCookies, for: .pixiv)
        XCTAssertEqual(jsonParsed.detectedFormat, "JSON Cookie 导出格式")
        XCTAssertEqual(jsonParsed.cookiePairs.count, 2)
        XCTAssertEqual(jsonParsed.extractedUserId, "776655")

        // 5. Netscape cookies.txt（验证 #HttpOnly_ 前缀行不会被当作普通注释丢弃）
        let netscapeTxt = """
        # Netscape HTTP Cookie File
        #HttpOnly_.pixiv.net\tTRUE\t/\tTRUE\t1893456000\tPHPSESSID\t554433_netscapeToken
        .pixiv.net\tTRUE\t/\tTRUE\t1893456000\tdevice_token\tdtok_999
        """
        let nsParsed = SiteCredentialService.parse(rawInput: netscapeTxt, for: .pixiv)
        XCTAssertEqual(nsParsed.detectedFormat, "Netscape cookies.txt")
        XCTAssertEqual(nsParsed.extractedUserId, "554433")
        XCTAssertEqual(nsParsed.cookieValue(for: "device_token"), "dtok_999")

        // 6. Wallhaven 32 位 API Key 与浏览器会话 Cookie 自动双模识别
        let whKeyParsed = SiteCredentialService.parse(rawInput: "AbCdEfGhIjKlMnOpQrStUvWxYz123456", for: .wallhaven)
        XCTAssertEqual(whKeyParsed.extractedApiKey, "AbCdEfGhIjKlMnOpQrStUvWxYz123456")
        let whCookieParsed = SiteCredentialService.parse(rawInput: "XSRF-TOKEN=xsrf1; wallhaven_session=wh_sess_abc", for: .wallhaven)
        XCTAssertNil(whCookieParsed.extractedApiKey)
        XCTAssertNil(whCookieParsed.localWarning)
        XCTAssertEqual(whCookieParsed.cookieValue(for: "wallhaven_session"), "wh_sess_abc")

        // 7. SauceNAO 含 api_key 参数的完整 URL 自动提取 & Danbooru 用户名:APIKey Basic 注入
        let sauceParsed = SiteCredentialService.parse(
            rawInput: "https://saucenao.com/search.php?output_type=2&api_key=0123456789abcdef0123456789abcdef01234567",
            for: .sauceNAO
        )
        XCTAssertEqual(sauceParsed.extractedApiKey, "0123456789abcdef0123456789abcdef01234567")

        let danParsed = SiteCredentialService.parse(rawInput: "aura_user:danbooruSecretKey12345", for: .danbooru)
        XCTAssertEqual(danParsed.extractedUsername, "aura_user")
        XCTAssertEqual(danParsed.extractedApiKey, "danbooruSecretKey12345")
    }

    @MainActor
    func testDynamicGalleryCardAspectRatioLinkage() {
        let coord = AppCoordinator(inMemoryOnly: true)
        XCTAssertEqual(coord.galleryCardAspectRatio, 16.0 / 10.0, accuracy: 0.001)

        coord.galleryFilter.aspectCategories = [.ultrawide]
        XCTAssertEqual(coord.galleryCardAspectRatio, 21.0 / 9.0, accuracy: 0.001)
        XCTAssertGreaterThan(coord.effectiveGridCardMinWidth, coord.gridCardMinWidth)

        coord.galleryFilter.aspectCategories = [.portrait]
        XCTAssertEqual(coord.galleryCardAspectRatio, 2.0 / 3.0, accuracy: 0.001)
        XCTAssertLessThan(coord.effectiveGridCardMinWidth, coord.gridCardMinWidth)

        coord.galleryFilter.aspectCategories = [.square]
        XCTAssertEqual(coord.galleryCardAspectRatio, 1.0, accuracy: 0.001)
    }

    // MARK: - 6. 本地 HTTP 采集服务 (LocalCollectorServer) 端到端协议测试

    func testLocalCollectorServerStatusAndCollectEndpoint() async throws {
        final class LockedBox: @unchecked Sendable {
            var title: String?
        }
        let testPort: UInt16 = 27189
        let expectation = XCTestExpectation(description: "收到浏览器插件提交的原图载荷")
        let box = LockedBox()

        let server = LocalCollectorServer { payloads in
            box.title = payloads.first?.title
            expectation.fulfill()
        }
        server.updateStatusSnapshot(wallpaperCount: 42, activeRuleName: "夜间深色护眼")
        server.start(port: testPort)
        defer { server.stop() }

        try await Task.sleep(nanoseconds: 250_000_000)

        // 1. 验证 GET /api/v1/status
        let statusURL = URL(string: "http://127.0.0.1:\(testPort)/api/v1/status")!
        let (statusData, statusResp) = try await URLSession.shared.data(from: statusURL)
        let httpStatus = statusResp as? HTTPURLResponse
        XCTAssertEqual(httpStatus?.statusCode, 200)
        XCTAssertEqual(httpStatus?.value(forHTTPHeaderField: "Access-Control-Allow-Private-Network"), "true")
        let statusStr = String(data: statusData, encoding: .utf8) ?? ""
        XCTAssertTrue(statusStr.contains("\"wallpaperCount\":42"))

        // 2. 验证 POST /api/v1/collect
        var postReq = URLRequest(url: URL(string: "http://127.0.0.1:\(testPort)/api/v1/collect")!)
        postReq.httpMethod = "POST"
        postReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let samplePayload = WebCollectRequestPayload(
            imageUrl: "https://i.pximg.net/img-original/img/2025/01/01/00/00/00/999999_p0.png",
            pageUrl: "https://www.pixiv.net/artworks/999999",
            referer: "https://www.pixiv.net/",
            title: "星夜幻想测试画作",
            author: "TestArtist",
            artworkId: "999999",
            platform: "pixiv",
            tags: ["星空", "少女"]
        )
        postReq.httpBody = try JSONEncoder().encode(samplePayload)

        let (_, postResp) = try await URLSession.shared.data(for: postReq)
        XCTAssertEqual((postResp as? HTTPURLResponse)?.statusCode, 202)

        await fulfillment(of: [expectation], timeout: 2.0)
        XCTAssertEqual(box.title, "星夜幻想测试画作")
    }

    // MARK: - 7. 全页面 AppKit 真实窗口布局与视觉渲染快照验证

    @MainActor
    func testRenderUISnapshotsIfNeeded() async throws {
        guard let outDirStr = ProcessInfo.processInfo.environment["AURAWALL_SNAPSHOT_DIR"],
              !outDirStr.isEmpty else {
            return
        }
        let outDir = URL(fileURLWithPath: outDirStr, isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        _ = NSApplication.shared
        let coord = AppCoordinator(inMemoryOnly: true)

        // 加载用户真实本地目录中的代表性壁纸进行真实渲染验证
        let realRoot = URL(fileURLWithPath: "/Users/eve/Library/CloudStorage/OneDrive-个人/图片")
        let folder = SourceFolderItem(displayName: "OneDrive · 图片库", folderPath: realRoot.path, indexedCount: 1926)
        coord.modelContext.insert(folder)

        for (idx, tpl) in RuleEngine.builtInRuleTemplates().prefix(3).enumerated() {
            coord.modelContext.insert(tpl.builder(idx * 10))
        }

        let subdirs = ["图片", "21：9", "竖版图片"]
        var sampleURLs: [(URL, String)] = []
        for sub in subdirs {
            let subURL = realRoot.appendingPathComponent(sub)
            let files = (try? FileManager.default.contentsOfDirectory(at: subURL, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
            for f in files.filter({ StorageService.shared.isSupportedImageFile($0) }).prefix(3) {
                sampleURLs.append((f, sub))
            }
        }

        for (fileURL, subName) in sampleURLs {
            guard let (fp, size) = StorageService.shared.computeExternalReferenceFingerprint(for: fileURL),
                  let res = ImageAnalyzer.performSyncAnalysis(at: fileURL) else { continue }
            var tags = [WallpaperTagEntry(name: subName, source: .folder)]
            tags.append(contentsOf: res.visionTags)
            let title = fileURL.deletingPathExtension().lastPathComponent
            let pixiv = StorageService.inferPixivMetadataFromFilename(title)
            let focal = await ImageAnalyzer.shared.evaluateFocalPointOnly(
                at: fileURL,
                styleCategory: res.styleCategory,
                hintTags: tags.map(\.name)
            )
            let item = WallpaperItem(
                title: title,
                filePath: fileURL.path,
                fileHash: fp,
                fileSizeBytes: size,
                storageType: .external,
                pixelWidth: res.pixelWidth,
                pixelHeight: res.pixelHeight,
                primaryHex: res.primaryHex,
                paletteHexList: res.paletteHexList,
                standardColor: res.standardColor,
                brightness: res.brightness,
                warmth: res.warmth,
                styleCategory: res.styleCategory,
                tags: tags,
                isAnalyzed: true,
                focalPointX: focal?.x ?? res.focalPointX,
                focalPointY: focal?.y ?? res.focalPointY,
                sourcePlatform: pixiv != nil ? .pixiv : .local,
                sourcePageUrl: pixiv?.pageUrl,
                artworkId: pixiv?.artworkId,
                sourceFolderId: folder.id
            )
            coord.modelContext.insert(item)
            _ = await ThumbnailCache.shared.thumbnail(for: fileURL, fileHash: fp, tier: .grid)
            _ = await ThumbnailCache.shared.thumbnail(for: fileURL, fileHash: fp, tier: .preview)
        }
        try? coord.modelContext.save()
        coord.reloadAllDataFromStore()
        coord.selectedWallpaperId = coord.wallpapers.first?.id

        func snapshotView<V: View>(_ view: V, width: CGFloat, height: CGFloat, filename: String) throws {
            let win = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: width, height: height),
                styleMask: [.titled, .closable, .resizable],
                backing: .buffered,
                defer: false
            )
            win.isReleasedWhenClosed = false
            win.appearance = NSAppearance(named: .aqua)
            let hosting = NSHostingView(rootView: view)
            hosting.frame = NSRect(x: 0, y: 0, width: width, height: height)
            win.contentView = hosting
            hosting.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.35))
            hosting.layoutSubtreeIfNeeded()

            guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { return }
            hosting.cacheDisplay(in: hosting.bounds, to: rep)
            if let png = rep.representation(using: .png, properties: [:]) {
                try png.write(to: outDir.appendingPathComponent(filename))
            }
            win.close()
        }

        // 1. 最小窗口尺寸边界测试 (1200 x 700) — 验证在允许的最小窗口宽度下 12 颗色点与所有胶囊均 100% 完整无切边
        coord.selectedSection = .allWallpapers
        try snapshotView(MainWindowView(coordinator: coord), width: 1200, height: 700, filename: "01_gallery_compact.png")

        // 2. 标准大窗口画廊测试 (1360 x 840)
        try snapshotView(MainWindowView(coordinator: coord), width: 1360, height: 840, filename: "02_gallery_standard.png")

        // 2b. 激活「未关联出处」来源筛选胶囊最小窗口渲染测试 (1200 x 700)
        coord.applySourcePlatformFilter([.local])
        try snapshotView(MainWindowView(coordinator: coord), width: 1200, height: 700, filename: "02b_gallery_unlinked_source_filter.png")
        coord.applySourcePlatformFilter([])

        // 2c. 临时解锁显示本地 R-18 时的最小窗口布局测试（验证顶栏 R-18 胶囊、隐藏按钮、卡片微章与检视器分级行零截断）
        if let sampleItem = coord.wallpapers.first {
            coord.setManualContentRating(.r18, for: sampleItem)
            coord.dismissToast()
            coord.setShowLocalR18InGallery(true, silentToast: true)
            coord.selectedWallpaperId = sampleItem.id
            try snapshotView(MainWindowView(coordinator: coord), width: 1200, height: 700, filename: "02c_gallery_r18_unlocked_compact.png")
            coord.setManualContentRating(.safe, for: sampleItem)
            sampleItem.isContentRatingLockedByUser = false
            sampleItem.contentRatingRaw = nil
            coord.setShowLocalR18InGallery(false, silentToast: true)
            coord.dismissToast()
        }

        // 2d. 选中竖屏壁纸并开启右侧检视栏「预览焦点可视化微调」（含横向取景亮窗、发光准星与手动锁定「自动/取消/完成」控制条）最小窗口测试
        if let portraitItem = coord.wallpapers.first(where: { $0.aspectCategory == .portrait }) ?? coord.wallpapers.first {
            let prevSelected = coord.selectedWallpaperId
            let prevX = portraitItem.focalPointX
            let prevY = portraitItem.focalPointY
            let prevLocked = portraitItem.isFocalPointManuallyOverridden
            coord.selectedWallpaperId = portraitItem.id
            coord.beginInspectorFocalPointEditing(for: portraitItem)
            coord.updateManualFocalPoint(
                for: portraitItem,
                x: prevX ?? 0.5,
                y: prevY ?? 0.24,
                saveImmediately: false
            )
            try snapshotView(MainWindowView(coordinator: coord), width: 1200, height: 700, filename: "02d_gallery_portrait_focal_editor.png")
            coord.cancelInspectorFocalPointEditing()

            // 2e. 检视栏「左上角 Finder + 右上角定焦 + 内容分级行 + 画师/作品 ID 内联超链接」平时常态 vs 鼠标悬停展开特写对比快照
            let prevPlatform = portraitItem.sourcePlatformRaw
            let prevOrigTitle = portraitItem.originalTitle
            let prevAuthor = portraitItem.authorName
            let prevAuthorId = portraitItem.authorId
            let prevArtId = portraitItem.artworkId
            let prevPageUrl = portraitItem.sourcePageUrl
            portraitItem.isFocalPointManuallyOverridden = nil
            portraitItem.sourcePlatform = .pixiv
            portraitItem.originalTitle = "调月莉音 · 蔚蓝档案"
            portraitItem.authorName = "hokori sakuni"
            portraitItem.authorId = "123456"
            portraitItem.artworkId = "8857525"
            portraitItem.sourcePageUrl = "https://www.pixiv.net/artworks/8857525"
            try snapshotView(
                HStack(spacing: 0) {
                    WallpaperInspectorView(
                        coordinator: coord,
                        forceHoverFocalButtonForPreview: false,
                        forceHoverFinderButtonForPreview: false,
                        forceHoverContentRatingForPreview: false
                    )
                    WallpaperInspectorView(
                        coordinator: coord,
                        forceHoverFocalButtonForPreview: true,
                        forceHoverFinderButtonForPreview: true,
                        forceHoverContentRatingForPreview: true
                    )
                },
                width: 592,
                height: 860,
                filename: "02e_inspector_focal_button_hover_states.png"
            )
            portraitItem.sourcePlatformRaw = prevPlatform
            portraitItem.originalTitle = prevOrigTitle
            portraitItem.authorName = prevAuthor
            portraitItem.authorId = prevAuthorId
            portraitItem.artworkId = prevArtId
            portraitItem.sourcePageUrl = prevPageUrl

            portraitItem.focalPointX = prevX
            portraitItem.focalPointY = prevY
            portraitItem.isFocalPointManuallyOverridden = prevLocked
            coord.selectedWallpaperId = prevSelected
        }

        // 3. 智能条件规则引擎页 + 规则编辑弹窗（验证 1200 最小宽度与 1240 标准宽度，以及「根据屏幕自适应」与手动指定「横屏/宽屏 + ≥4K」两种状态）
        coord.selectedSection = .rulesEngine
        try snapshotView(MainWindowView(coordinator: coord), width: 1200, height: 800, filename: "03_rules_engine_compact.png")
        try snapshotView(MainWindowView(coordinator: coord), width: 1240, height: 800, filename: "03_rules_engine.png")

        func snapshotRuleEditorScrolledToBottom(_ sheet: RuleEditorSheet, filename: String) throws {
            let width: CGFloat = 660
            let height: CGFloat = 680
            let win = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: width, height: height),
                styleMask: [.titled, .closable],
                backing: .buffered,
                defer: false
            )
            win.isReleasedWhenClosed = false
            win.appearance = NSAppearance(named: .aqua)
            let hosting = NSHostingView(rootView: sheet)
            hosting.frame = NSRect(x: 0, y: 0, width: width, height: height)
            win.contentView = hosting
            hosting.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.25))
            hosting.layoutSubtreeIfNeeded()

            func findFirstScrollView(in view: NSView) -> NSScrollView? {
                if let sv = view as? NSScrollView { return sv }
                for sub in view.subviews {
                    if let found = findFirstScrollView(in: sub) { return found }
                }
                return nil
            }
            if let sv = findFirstScrollView(in: hosting), let docView = sv.documentView {
                let targetY = max(0, docView.bounds.height - sv.contentView.bounds.height)
                let scrollPoint = docView.isFlipped ? NSPoint(x: 0, y: targetY) : NSPoint(x: 0, y: 0)
                sv.contentView.scroll(to: scrollPoint)
                sv.reflectScrolledClipView(sv.contentView)
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.15))
            hosting.layoutSubtreeIfNeeded()

            guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { return }
            hosting.cacheDisplay(in: hosting.bounds, to: rep)
            if let png = rep.representation(using: .png, properties: [:]) {
                try png.write(to: outDir.appendingPathComponent(filename))
            }
            win.close()
        }

        if let daytimeRule = coord.rules.first(where: { $0.name.contains("日间") }) ?? coord.rules.first {
            try snapshotRuleEditorScrolledToBottom(
                RuleEditorSheet(coordinator: coord, existingRule: daytimeRule),
                filename: "03b_rule_editor_adaptive.png"
            )
            var explicitFilter = daytimeRule.smartFilter
            explicitFilter.aspectCategories = [.standardLandscape, .ultrawide]
            explicitFilter.minimumResolution = .uhd4K
            let prevFilter = daytimeRule.smartFilter
            daytimeRule.smartFilter = explicitFilter
            try snapshotRuleEditorScrolledToBottom(
                RuleEditorSheet(coordinator: coord, existingRule: daytimeRule),
                filename: "03c_rule_editor_explicit_aspects.png"
            )
            daytimeRule.smartFilter = prevFilter
        }

        // 4. 网页原图采集页（含一条已入库记录缩略图与空格预览选中态检验）
        if let firstCollected = coord.wallpapers.first {
            let demoDoneTask = CollectDownloadTaskItem(
                title: firstCollected.displayTitle,
                sourceUrl: "https://www.pixiv.net/artworks/108452310",
                platform: .pixiv,
                status: .completed,
                resultingWallpaperId: firstCollected.id
            )
            coord.downloadTasks = [demoDoneTask]
            coord.selectedCollectorWallpaperId = firstCollected.id
        }
        coord.selectedSection = .webCollector
        try snapshotView(MainWindowView(coordinator: coord), width: 1240, height: 760, filename: "04_web_collector.png")
        coord.downloadTasks = []
        coord.selectedCollectorWallpaperId = nil

        // 5. 应用设置中心 — Tab 1: 通用与调度（含新增「隐私与内容分级」卡片与「浅色系品牌 Logo」切换预览） & Tab 2: AI 视觉与角色模型
        coord.openSettings(tab: .general)
        try snapshotView(MainWindowView(coordinator: coord), width: 1240, height: 980, filename: "05_settings.png")
        coord.appLogoStyle = .light
        try snapshotView(MainWindowView(coordinator: coord), width: 1200, height: 980, filename: "05_settings_light_logo_compact.png")
        coord.appLogoStyle = .dark

        // 5.0b 多桌面空间（Spaces）独立壁纸模式 UI 快照验证（1200 最小宽度设置页 + 轮播弹出面板 + 画廊检视器）
        if let firstSc = coord.environment.screens.first {
            coord.contextMonitor.simulatedSpacesOverride = [
                firstSc.id: [
                    DesktopSpaceInfo(spaceNumber: 1, spaceUUID: "", ordinalIndex: 1, isActive: true),
                    DesktopSpaceInfo(spaceNumber: 3, spaceUUID: "922E48C5-2C3C-49F1-97EB-4BCAD5BEC432", ordinalIndex: 2, isActive: false),
                    DesktopSpaceInfo(spaceNumber: 4, spaceUUID: "637821B7-29A7-4C0C-85F1-D2B8664AB085", ordinalIndex: 3, isActive: false)
                ]
            ]
            coord.desktopSpaceMode = .independentPerSpace
            coord.dismissToast()
            coord.openSettings(tab: .general)
            try snapshotView(MainWindowView(coordinator: coord), width: 1200, height: 980, filename: "05_settings_per_space.png")
            try snapshotView(RotationControlPopoverView(coordinator: coord), width: 344, height: 470, filename: "05_rotation_popover_per_space.png")
            coord.selectedSection = .allWallpapers
            try snapshotView(MainWindowView(coordinator: coord), width: 1200, height: 700, filename: "01b_gallery_per_space_compact.png")
            coord.desktopSpaceMode = .unifiedAcrossSpaces
            coord.contextMonitor.simulatedSpacesOverride = nil
            coord.dismissToast()
        }

        coord.openSettings(tab: .aiEngine)
        try snapshotView(MainWindowView(coordinator: coord), width: 1200, height: 860, filename: "05a_settings_ai_engine.png")

        // 5b. 应用设置中心 — Tab 2: 站点凭证与鉴权（展示自动解析徽章、在线可用绿色反馈与缺少字段静态提醒）
        coord.setRawCredential(
            "Cookie: first_visit_datetime_pc=2025-05-01; PHPSESSID=28491023_demoSessionTokenForSnapshot; cf_clearance=cf_ok_token; device_token=dev_ok",
            for: .pixiv
        )
        coord.setValidationResultForTesting(
            CredentialValidationResult(
                state: .valid,
                summary: "Pixiv Cookie 验证可用 · Premium 会员 · 灵境画师 (UID: 28491023)",
                detail: "已识别为 Pixiv Premium 高级会员：灵感推荐已自动解锁全站热度直排 (order=popular_d) 与真实高收藏筛选 (blt)，同时支持无损原图直下与受限作品中文标签。",
                accountLabel: "灵境画师 (UID: 28491023)",
                isPremiumAccount: true,
                accountTier: "Premium",
                checkedAt: Date()
            ),
            for: .pixiv
        )
        coord.setRawCredential("AbCdEfGhIjKlMnOpQrStUvWxYz123456", for: .wallhaven)
        coord.openSettings(tab: .credentials)
        try snapshotView(MainWindowView(coordinator: coord), width: 1260, height: 960, filename: "05b_settings_credentials.png")

        // 5c. 应用设置中心 — Tab 3 & Tab 4: 图库存储目录（含元数据中心默认本地态与外部自建服务端展开态） & 采集服务与缓存
        _ = await coord.captureAllLibraryMetadataToCenter()
        coord.openSettings(tab: .storage)
        try snapshotView(MainWindowView(coordinator: coord), width: 1240, height: 860, filename: "05c_settings_storage.png")

        coord.externalMetadataCenterEnabled = true
        coord.externalMetadataServerURL = "https://wall-sync.example.com"
        coord.externalMetadataAPIToken = "aw_live_token_demo_2026"
        coord.metadataCenterSyncState = .idle
        coord.metadataCenterRemoteTotalCount = 1926
        coord.metadataCenterLastSyncDate = Date()
        coord.metadataCenterFeedbackMessage = "连接正常（服务端 v1.0.0 · 已存储 1926 张图片元数据）"
        try snapshotView(MainWindowView(coordinator: coord), width: 1200, height: 980, filename: "05c2_settings_storage_external_sync.png")
        coord.externalMetadataCenterEnabled = false

        let tempHiddenExt = WallpaperItem(
            title: "hidden_ext_sample",
            filePath: "/tmp/aurawall_snapshot_hidden_ext.png",
            fileHash: "ext:snapshot_hidden_sample",
            storageType: .external
        )
        coord.modelContext.insert(tempHiddenExt)
        try? coord.modelContext.save()
        coord.reloadAllDataFromStore()
        coord.removeExternalWallpaperReference(tempHiddenExt)
        coord.dismissToast()
        try snapshotView(MainWindowView(coordinator: coord), width: 1200, height: 900, filename: "05c3_settings_storage_hidden_external.png")
        coord.resetMergedIgnoredExternalRecords()
        coord.dismissToast()

        coord.openSettings(tab: .services)
        try snapshotView(MainWindowView(coordinator: coord), width: 1240, height: 880, filename: "05d_settings_services.png")

        // 5d2. 最小窗口宽度 (1200 x 880) 下验证「自动定位 · 已授权」雨天实况状态
        coord.contextMonitor.configureMockWeatherForTesting(
            locationMode: .autoLocation,
            authState: .authorized,
            locationLabel: "上海 · 浦东新区",
            weather: .rainy,
            tempCelsius: 19.0,
            apparentTempCelsius: 18.0,
            humidityPercent: 82,
            isDaytime: true
        )
        try snapshotView(MainWindowView(coordinator: coord), width: 1200, height: 880, filename: "05d2_settings_weather_auto_authorized.png")

        // 5d3. 最小窗口宽度 (1200 x 900) 下验证「手动指定城市」与热门城市快选胶囊流布局
        coord.contextMonitor.configureMockWeatherForTesting(
            locationMode: .manualCity,
            authState: .denied,
            locationLabel: "北京",
            weather: .clear,
            tempCelsius: 16.0,
            apparentTempCelsius: 15.0,
            humidityPercent: 38,
            isDaytime: false
        )
        try snapshotView(MainWindowView(coordinator: coord), width: 1200, height: 900, filename: "05d3_settings_weather_manual_city.png")

        // 6. 顶部菜单栏快捷面板 (356 x 460)
        try snapshotView(MenuBarPopoverView(coordinator: coord, onOpenMainWindow: {}), width: 356, height: 460, filename: "06_menubar_popover.png")

        // 7. 模拟已同步 Pixiv 原始命名、画师与官方中文标签 + 点击顶部「竖屏」比例后的修长立绘卡片列表
        if let firstPortrait = coord.wallpapers.first(where: { $0.aspectCategory == .portrait }) {
            firstPortrait.originalTitle = "夏空と潮風のメモリー"
            firstPortrait.authorName = "超凶の狄璐卡"
            firstPortrait.authorId = "1039353"
            firstPortrait.sourcePlatform = .pixiv
            firstPortrait.artworkId = "94115694"
            firstPortrait.sourcePageUrl = "https://www.pixiv.net/artworks/94115694"
            firstPortrait.tags = [
                WallpaperTagEntry(name: "竖版图片", source: .folder),
                WallpaperTagEntry(name: "光辉", source: .character),
                WallpaperTagEntry(name: "碧蓝航线", source: .copyright),
                WallpaperTagEntry(name: "白发", source: .vision),
                WallpaperTagEntry(name: "阳光海滩", source: .vision)
            ]
            coord.selectedWallpaperId = firstPortrait.id
        }
        coord.selectedSection = .allWallpapers
        coord.galleryFilter.aspectCategories = [.portrait]
        try snapshotView(MainWindowView(coordinator: coord), width: 1360, height: 980, filename: "07_portrait_aspect_and_pixiv_meta.png")

        // 8. 点击顶部「21:9 宽屏」比例后的超宽带鱼屏修长卡片列表
        coord.galleryFilter.aspectCategories = [.ultrawide]
        if let firstUltra = coord.wallpapers.first(where: { $0.aspectCategory == .ultrawide }) {
            coord.selectedWallpaperId = firstUltra.id
        }
        try snapshotView(MainWindowView(coordinator: coord), width: 1360, height: 840, filename: "08_ultrawide_aspect.png")

        // 9. 全网搜原图与原始出处溯源面板渲染测试（验证一级内存缓存第 0 帧直出、全场最佳画质推荐横幅、四维量化对比胶囊与低画质免下载卡片）
        if let sampleWP = coord.wallpapers.first {
            let previewURL1 = sampleWP.fileURL.absoluteString
            let previewURL2 = (coord.wallpapers.dropFirst().first ?? sampleWP).fileURL.absoluteString
            _ = await ThumbnailCache.shared.remotePreviewImage(primaryURL: previewURL1, maxPixel: 480)
            _ = await ThumbnailCache.shared.remotePreviewImage(primaryURL: previewURL2, maxPixel: 480)
            let mockMatches: [OriginalSearchMatch] = [
                // 故意将低画质高相似度的源放在数组第 1 个，验证面板与排序引擎自动把 4K 无损原图提至榜首推荐
                OriginalSearchMatch(
                    engineBadge: "Gelbooru 镜像收录",
                    similarityPercent: 99,
                    title: "星降る夜の約束 (二次压缩版)",
                    authorName: "藤原あき",
                    platform: .web,
                    artworkId: "6412098",
                    sourcePageUrl: "https://gelbooru.com/index.php?page=post&s=view&id=6412098",
                    hdImageUrl: "https://img4.gelbooru.com/images/sample-123.jpg",
                    previewImageUrl: previewURL2,
                    pixelWidth: max(800, sampleWP.pixelWidth / 2),
                    pixelHeight: max(600, sampleWP.pixelHeight / 2),
                    fileSizeBytes: 536_000,
                    remoteEncoding: .lossyLegacy(formatName: "JPG"),
                    tags: ["星空", "采样版"]
                ),
                OriginalSearchMatch(
                    engineBadge: "✦ Pixiv 原始画师出处",
                    similarityPercent: 97,
                    title: "星降る夜の約束（原画师无损母版）",
                    authorName: "藤原あき",
                    authorId: "27517",
                    platform: .pixiv,
                    artworkId: "108452310",
                    sourcePageUrl: "https://www.pixiv.net/artworks/108452310",
                    hdImageUrl: "https://i.pximg.net/img-original/img/108452310_p0.png",
                    previewImageUrl: previewURL1,
                    pixelWidth: sampleWP.pixelWidth * 2,
                    pixelHeight: sampleWP.pixelHeight * 2,
                    fileSizeBytes: 14_820_000,
                    remoteEncoding: .lossless(formatName: "PNG"),
                    tags: ["星空", "夜景", "无损原画", "4K超清"]
                )
            ]
            let sortedMock = OriginalImageSearcher.sortMatchesByQuality(mockMatches)
            let mockReports: [OriginalSearchChannelReport] = [
                OriginalSearchChannelReport(id: "local_exact", channelName: "本地线索/MD5", status: .hit, hitCount: 1, message: "精确直击 1 个源"),
                OriginalSearchChannelReport(id: "saucenao", channelName: "SauceNAO", status: .skippedNoKey, message: "未配置免费密钥"),
                OriginalSearchChannelReport(id: "iqdb", channelName: "IQDB 多库", status: .hit, hitCount: 2, message: "命中 2 个源")
            ]
            let snapshotCacheEntry = OriginalSearchCacheEntry(
                cacheKey: sampleWP.fileHash,
                matches: sortedMock,
                searchedAt: Date().addingTimeInterval(-180),
                authFingerprint: coord.currentSiteAuthBundle.searchCacheAuthFingerprint,
                channelReports: mockReports
            )
            await OriginalImageSearcher.shared.storeSearchCacheEntry(snapshotCacheEntry)
            defer {
                Task { await OriginalImageSearcher.shared.invalidateCache(forKey: sampleWP.fileHash) }
            }

            try snapshotView(
                OriginalSearchSheet(
                    coordinator: coord,
                    wallpaper: sampleWP
                ),
                width: 780,
                height: 700,
                filename: "09_original_search_sheet.png"
            )

            // 9b. 局部裁剪壁纸（55%~69% 疑似裁剪候选 + 限流诊断胶囊 + 六大外部引擎 3x2 网格）视觉快照
            let cropCandidate = OriginalSearchMatch(
                engineBadge: "疑似裁剪 · Yande.re 无损原图库",
                similarityPercent: 64,
                title: "蒼穹の彼方（原版完整竖幅插画）",
                authorName: "藤原あき",
                authorId: "27517",
                platform: .konachan,
                artworkId: "665701",
                sourcePageUrl: "https://yande.re/post/show/665701",
                hdImageUrl: "https://files.yande.re/image/full_665701.png",
                previewImageUrl: previewURL1,
                pixelWidth: 2894,
                pixelHeight: 4093,
                fileSizeBytes: 11_400_000,
                remoteEncoding: .lossless(formatName: "PNG"),
                tags: ["竖幅原画", "星空", "未裁切"],
                isLowConfidenceCandidate: true
            )
            let cropReports: [OriginalSearchChannelReport] = [
                OriginalSearchChannelReport(id: "local_exact", channelName: "本地线索/MD5", status: .empty, message: "无精确指纹匹配"),
                OriginalSearchChannelReport(id: "saucenao", channelName: "SauceNAO", status: .rateLimited, message: "今日免费额度已用完"),
                OriginalSearchChannelReport(id: "iqdb", channelName: "IQDB 多库", status: .hit, hitCount: 1, message: "疑似裁剪 1 条")
            ]
            try snapshotView(
                OriginalSearchSheet(
                    coordinator: coord,
                    wallpaper: sampleWP,
                    presetMatches: [cropCandidate],
                    presetChannelReports: cropReports
                ),
                width: 780,
                height: 720,
                filename: "09b_original_search_crop_fallback.png"
            )

            // 9c. 原位覆盖完成后的「安全备份可一键撤回」横条 + 底部带「撤回覆盖」动作按钮的全局 Toast 视觉快照
            let undoTempDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("AuraWallSnapshotUndo_\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: undoTempDir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: undoTempDir) }

            let undoTargetURL = undoTempDir.appendingPathComponent("gamersky_039origin_077_2016352049A41.jpg")
            try FileManager.default.copyItem(at: sampleWP.fileURL, to: undoTargetURL)
            let (undoInitHash, undoInitSize) = try StorageService.shared.computeFastFileHash(for: undoTargetURL)
            let undoSampleWP = WallpaperItem(
                title: "gamersky_039origin_077_2016352049A41",
                filePath: undoTargetURL.path,
                fileHash: undoInitHash,
                fileSizeBytes: undoInitSize,
                storageType: .managed,
                pixelWidth: 1920,
                pixelHeight: 1080,
                primaryHex: sampleWP.primaryHex,
                paletteHexList: sampleWP.paletteHexList
            )
            coord.modelContext.insert(undoSampleWP)
            try coord.modelContext.save()
            coord.reloadAllDataFromStore()

            let overwriteData = try Data(contentsOf: sampleWP.fileURL)
            let overwrittenMatch = OriginalSearchMatch(
                engineBadge: "SauceNAO · Pixiv 真原图",
                similarityPercent: 70,
                title: "Test",
                authorName: "水面",
                authorId: "27517",
                platform: .pixiv,
                artworkId: "55667788",
                sourcePageUrl: "https://www.pixiv.net/artworks/55667788",
                hdImageUrl: "https://i.pximg.net/img-original/img/55667788_p0.jpg",
                previewImageUrl: previewURL1,
                pixelWidth: sampleWP.pixelWidth,
                pixelHeight: sampleWP.pixelHeight,
                fileSizeBytes: undoInitSize,
                remoteEncoding: .lossyLegacy(formatName: "JPG"),
                tags: ["摹写"]
            )
            _ = try await coord.applyInPlaceOriginalOverwrite(
                forWallpaperId: undoSampleWP.id,
                newData: overwriteData,
                detectedExtension: "jpg",
                match: overwrittenMatch
            )
            coord.showToast(
                "已原位覆盖原图：\(undoSampleWP.displayTitle) (\(undoSampleWP.formattedDimensions))",
                duration: 10.0,
                action: ToastAction(title: "撤回覆盖") {}
            )

            try snapshotView(
                OriginalSearchSheet(
                    coordinator: coord,
                    wallpaper: undoSampleWP,
                    presetMatches: [overwrittenMatch],
                    presetChannelReports: [
                        OriginalSearchChannelReport(id: "local_exact", channelName: "本地线索/MD5", status: .empty, message: "无精确指纹匹配"),
                        OriginalSearchChannelReport(id: "saucenao", channelName: "SauceNAO", status: .hit, hitCount: 1, message: "命中 1 个源"),
                        OriginalSearchChannelReport(id: "iqdb", channelName: "IQDB 多库", status: .empty, message: "无匹配")
                    ]
                ),
                width: 780,
                height: 700,
                filename: "09c_original_search_overwrite_undo.png"
            )

            coord.dismissToast()
            coord.selectedWallpaperId = undoSampleWP.id
            try snapshotView(
                WallpaperInspectorView(coordinator: coord),
                width: 296,
                height: 980,
                filename: "09d_inspector_overwrite_undo.png"
            )

            // 9e. 并排大图对比弹窗在「无需下载 (.skipDownload)」+「作者主页」+「撤回上次覆盖」满载场景下仍保留手动下载按钮且无截断快照
            _ = await ThumbnailCache.shared.remotePreviewImage(primaryURL: previewURL1, maxPixel: 1600)
            try snapshotView(
                OriginalMatchComparisonSheet(
                    coordinator: coord,
                    wallpaper: undoSampleWP,
                    localQuality: LocalImageQualitySummary.from(wallpaper: undoSampleWP),
                    match: overwrittenMatch
                ),
                width: 860,
                height: 560,
                filename: "09e_original_match_comparison_skip.png"
            )

            // 9f. 原图溯源点击「重新检索」清空旧结果后的呼吸微光骨架占位过渡态快照
            try snapshotView(
                OriginalSearchSheet(
                    coordinator: coord,
                    wallpaper: sampleWP,
                    initialIsSearchingForSnapshot: true
                ),
                width: 780,
                height: 700,
                filename: "09f_original_search_searching_skeleton.png"
            )

            // 快照生成后恢复清理该临时测试壁纸，避免影响后续编号快照计数
            _ = try await coord.undoInPlaceOriginalOverwrite(forWallpaperId: undoSampleWP.id)
            coord.deleteWallpaper(undoSampleWP, alsoTrashManagedFile: false)
            coord.dismissToast()
            coord.selectedWallpaperId = sampleWP.id
        }

        // 10. 顶部工具栏「壁纸自动轮播控制舱」三态视觉快照（开启轮播待启态 / 轮播运行态 / 锁定壁纸态）
        coord.galleryFilter = SmartFilterCriteria()
        coord.selectedSection = .allWallpapers
        coord.isEnginePaused = true
        try snapshotView(
            HStack(spacing: 16) {
                ToolbarRotationCapsuleView(coordinator: coord)
            }
            .padding(20)
            .background(Color(nsColor: .windowBackgroundColor)),
            width: 340,
            height: 76,
            filename: "10a_toolbar_capsule_paused.png"
        )

        coord.isEnginePaused = false
        coord.rotationSourceMode = .smartRules
        try snapshotView(
            HStack(spacing: 16) {
                ToolbarRotationCapsuleView(coordinator: coord)
            }
            .padding(20)
            .background(Color(nsColor: .windowBackgroundColor)),
            width: 340,
            height: 76,
            filename: "10b_toolbar_capsule_running.png"
        )

        // 11. 弹出式「壁纸自动轮播快捷控制台」Popover 面板完整快照
        try snapshotView(
            RotationControlPopoverView(coordinator: coord)
                .background(Color(nsColor: .windowBackgroundColor)),
            width: 344,
            height: 455,
            filename: "11_rotation_control_popover.png"
        )

        // 12. 在画廊一键点击「轮播此列表」后的高亮激活态与规则页直连轮播提示横幅快照
        coord.selectedSection = .style(.anime)
        if !coord.filteredWallpapers.isEmpty {
            coord.toggleOrStartRotatingCurrentGallery()
        } else {
            coord.selectedSection = .allWallpapers
            coord.galleryFilter.aspectCategories = [.standardLandscape]
            coord.toggleOrStartRotatingCurrentGallery()
        }
        try snapshotView(MainWindowView(coordinator: coord), width: 1360, height: 840, filename: "12_gallery_direct_playlist_rotating.png")

        coord.selectedSection = .rulesEngine
        try snapshotView(MainWindowView(coordinator: coord), width: 1240, height: 820, filename: "13_rules_with_direct_override.png")

        // 14. 多宽度卡片 Hover 悬浮操作栏防换行与高对比度专项快照（145pt 极限窄竖卡 / 166pt 紧凑竖卡 / 192pt 标准竖卡 / 260pt 横屏宽卡）
        if let portraitSample = coord.wallpapers.first(where: { $0.aspectCategory == .portrait }) ?? coord.wallpapers.first,
           let landscapeSample = coord.wallpapers.first(where: { $0.aspectCategory != .portrait }) ?? portraitSample as WallpaperItem? {
            let hoverShowcase = HStack(alignment: .bottom, spacing: 20) {
                WallpaperCardView(
                    item: portraitSample,
                    cardAspectRatio: 2.0 / 3.0,
                    cardMinWidth: 145,
                    isSelected: true,
                    isActiveOnDesktop: false,
                    coordinator: coord,
                    forceHoverState: true
                )
                .frame(width: 145)

                WallpaperCardView(
                    item: portraitSample,
                    cardAspectRatio: 2.0 / 3.0,
                    cardMinWidth: 166,
                    isSelected: true,
                    isActiveOnDesktop: false,
                    coordinator: coord,
                    forceHoverState: true
                )
                .frame(width: 166)

                WallpaperCardView(
                    item: portraitSample,
                    cardAspectRatio: 2.0 / 3.0,
                    cardMinWidth: 192,
                    isSelected: false,
                    isActiveOnDesktop: true,
                    coordinator: coord,
                    forceHoverState: true
                )
                .frame(width: 192)

                WallpaperCardView(
                    item: landscapeSample,
                    cardAspectRatio: 16.0 / 10.0,
                    cardMinWidth: 260,
                    isSelected: false,
                    isActiveOnDesktop: false,
                    coordinator: coord,
                    forceHoverState: true
                )
                .frame(width: 260)
            }
            .padding(24)
            .background(Color(nsColor: .windowBackgroundColor))

            try snapshotView(hoverShowcase, width: 880, height: 360, filename: "14_card_hover_multi_widths.png")
        }

        // 15. 点击右侧详情标签触发相关搜索 + 叠加标签与暖色调筛选的最小窗口宽度 (1200x980) 视觉快照
        if let targetWP = coord.wallpapers.first {
            targetWP.tags = [
                WallpaperTagEntry(name: "Takoluka", source: .character),
                WallpaperTagEntry(name: "巡音流歌", source: .character),
                WallpaperTagEntry(name: "碧瞳", source: .vision),
                WallpaperTagEntry(name: "粉发", source: .vision),
                WallpaperTagEntry(name: "明亮清爽", source: .vision)
            ]
            targetWP.warmthLevel = .warm
            coord.selectedWallpaperId = targetWP.id
            coord.searchByTag("巡音流歌", anchorItem: targetWP)
            coord.searchByTag("粉发", append: true, anchorItem: targetWP)
            coord.toggleWarmthFilter(.warm, anchorItem: targetWP)
        }
        try snapshotView(MainWindowView(coordinator: coord), width: 1200, height: 980, filename: "15_tag_related_search_active.png")

        // 16. 重复图片智能检测与无损合并工作台 + 画廊多选合并浮栏 + 手动合并对比弹窗快照
        coord.galleryFilter = SmartFilterCriteria()
        let dupTmpDir = outDir.appendingPathComponent("_dup_fixtures", isDirectory: true)
        try? FileManager.default.createDirectory(at: dupTmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dupTmpDir) }

        if coord.wallpapers.count >= 2 {
            let baseFirst = coord.wallpapers[0]
            let exactCopyURL = dupTmpDir.appendingPathComponent("managed_exact_copy.png")
            try? FileManager.default.removeItem(at: exactCopyURL)
            if (try? FileManager.default.copyItem(at: baseFirst.fileURL, to: exactCopyURL)) != nil,
               let (fastHash, fSize) = try? StorageService.shared.computeFastFileHash(for: exactCopyURL) {
                let managedCopy = WallpaperItem(
                    title: "托管库重复拷贝_\(baseFirst.title)",
                    filePath: exactCopyURL.path,
                    fileHash: fastHash,
                    fileSizeBytes: fSize,
                    storageType: .managed,
                    pixelWidth: baseFirst.pixelWidth,
                    pixelHeight: baseFirst.pixelHeight,
                    primaryHex: baseFirst.primaryHex,
                    paletteHexList: baseFirst.paletteHexList,
                    standardColor: baseFirst.standardColor,
                    brightness: baseFirst.brightnessLevel,
                    warmth: baseFirst.warmthLevel,
                    styleCategory: baseFirst.styleCategory,
                    tags: [WallpaperTagEntry(name: "跨目录互补标签", source: .manual)],
                    isFavorite: true,
                    isAnalyzed: true
                )
                coord.modelContext.insert(managedCopy)
                _ = await ThumbnailCache.shared.thumbnail(for: exactCopyURL, fileHash: fastHash, tier: .grid)
                _ = await ThumbnailCache.shared.thumbnail(for: exactCopyURL, fileHash: fastHash, tier: .preview)
            }

            let baseSecond = coord.wallpapers[1]
            if let imgSrc = CGImageSourceCreateWithURL(baseSecond.fileURL as CFURL, nil),
               let downCG = CGImageSourceCreateThumbnailAtIndex(imgSrc, 0, [
                   kCGImageSourceCreateThumbnailFromImageAlways: true,
                   kCGImageSourceThumbnailMaxPixelSize: 960
               ] as CFDictionary) {
                let lowJPGURL = dupTmpDir.appendingPathComponent("70695030_p0_compressed.jpg")
                let rep = NSBitmapImageRep(cgImage: downCG)
                if let jpgData = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.72]) {
                    try? jpgData.write(to: lowJPGURL)
                    if let (lowHash, lowSize) = try? StorageService.shared.computeFastFileHash(for: lowJPGURL) {
                        let lowItem = WallpaperItem(
                            title: "70695030_p0_compressed",
                            filePath: lowJPGURL.path,
                            fileHash: lowHash,
                            fileSizeBytes: lowSize,
                            storageType: .managed,
                            pixelWidth: downCG.width,
                            pixelHeight: downCG.height,
                            primaryHex: baseSecond.primaryHex,
                            paletteHexList: baseSecond.paletteHexList,
                            standardColor: baseSecond.standardColor,
                            brightness: baseSecond.brightnessLevel,
                            warmth: baseSecond.warmthLevel,
                            styleCategory: .anime,
                            tags: [
                                WallpaperTagEntry(name: "星穹夜曲", source: .web),
                                WallpaperTagEntry(name: "绝美光影", source: .manual)
                            ],
                            isFavorite: true,
                            isAnalyzed: true,
                            sourcePlatform: .pixiv,
                            sourcePageUrl: "https://www.pixiv.net/artworks/70695030",
                            originalTitle: "星穹夜曲 (原站标题)",
                            authorName: "ASK",
                            artworkId: "70695030",
                            metadataFetched: true
                        )
                        coord.modelContext.insert(lowItem)
                        _ = await ThumbnailCache.shared.thumbnail(for: lowJPGURL, fileHash: lowHash, tier: .grid)
                        _ = await ThumbnailCache.shared.thumbnail(for: lowJPGURL, fileHash: lowHash, tier: .preview)
                    }
                }

                // 再生成第 3 个外部低码率搬运副本，构造贴合真实场景的 3 图重复组（核验三栏卡片、同样保留态与 3 图同屏放大对比弹窗）
                let thirdJPGURL = dupTmpDir.appendingPathComponent("gamersky_repost_70695030.jpg")
                if let thirdData = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.48]) {
                    try? thirdData.write(to: thirdJPGURL)
                    if let (thirdHash, thirdSize) = try? StorageService.shared.computeFastFileHash(for: thirdJPGURL) {
                        let thirdItem = WallpaperItem(
                            title: "gamersky_repost_70695030",
                            filePath: thirdJPGURL.path,
                            fileHash: thirdHash,
                            fileSizeBytes: thirdSize,
                            storageType: .external,
                            pixelWidth: downCG.width,
                            pixelHeight: downCG.height,
                            primaryHex: baseSecond.primaryHex,
                            paletteHexList: baseSecond.paletteHexList,
                            standardColor: baseSecond.standardColor,
                            brightness: baseSecond.brightnessLevel,
                            warmth: baseSecond.warmthLevel,
                            styleCategory: .anime,
                            tags: [WallpaperTagEntry(name: "搬运补标", source: .folder)],
                            isFavorite: false,
                            isAnalyzed: true
                        )
                        coord.modelContext.insert(thirdItem)
                        _ = await ThumbnailCache.shared.thumbnail(for: thirdJPGURL, fileHash: thirdHash, tier: .grid)
                        _ = await ThumbnailCache.shared.thumbnail(for: thirdJPGURL, fileHash: thirdHash, tier: .preview)
                    }
                }
            }
            try? coord.modelContext.save()
            coord.reloadAllDataFromStore()
        }

        _ = await coord.performDuplicateScan()
        coord.selectedSection = .duplicateMerger
        try snapshotView(MainWindowView(coordinator: coord), width: 1200, height: 840, filename: "16_duplicate_merger_workbench.png")

        // 16b & 16c. 3 图重复组「保留 2 张淘汰 1 张」卡片态快照 + 3 图同屏并排放大对比弹窗快照
        if let threeMemberGroup = coord.duplicateGroups.first(where: { $0.members.count >= 3 }) {
            let masterId = coord.effectiveMasterId(for: threeMemberGroup)
            if let secondKeepMember = threeMemberGroup.members.first(where: { $0.wallpaperId != masterId }) {
                coord.toggleAdditionallyKept(secondKeepMember.wallpaperId, forGroup: threeMemberGroup)
                try snapshotView(
                    MainWindowView(coordinator: coord),
                    width: 1200,
                    height: 840,
                    filename: "16b_duplicate_merger_three_items_partial_keep.png"
                )
                try snapshotView(
                    DuplicateMultiZoomComparisonSheet(
                        coordinator: coord,
                        initialGroup: threeMemberGroup,
                        initialFocusId: secondKeepMember.wallpaperId
                    ),
                    width: 1100,
                    height: 640,
                    filename: "16c_duplicate_multizoom_three_panes.png"
                )
                coord.toggleAdditionallyKept(secondKeepMember.wallpaperId, forGroup: threeMemberGroup)
            }
        }

        // 17. 画廊多选待合并态与底部悬浮合并操作条 + 手动合并对比弹窗快照
        coord.selectedSection = .allWallpapers
        if coord.filteredWallpapers.count >= 2 {
            coord.selectedWallpaperId = coord.filteredWallpapers[0].id
            coord.toggleMultiSelectWallpaper(coord.filteredWallpapers[1])
            try snapshotView(MainWindowView(coordinator: coord), width: 1200, height: 740, filename: "17_gallery_multiselect_merge.png")

            coord.presentManualMergeForMultiSelection()
            if let manualGroup = coord.manualMergeSheetGroup {
                try snapshotView(
                    ManualDuplicateMergeSheet(coordinator: coord, group: manualGroup),
                    width: 860,
                    height: 560,
                    filename: "18_manual_merge_sheet.png"
                )
                coord.manualMergeSheetGroup = nil
            }
            coord.clearMultiSelection()
        }

        // 18. 灵感推荐工作台（每日特辑 + 二次元同画风推荐理由 + 桌面试映实时控制条 + 最小窗口 1200x700 防切边验证）
        let sampleWallpapers = Array(coord.wallpapers.prefix(6))
        if !sampleWallpapers.isEmpty {
            coord.createAlbum(name: "二次元精选")
            coord.dismissToast()
            var mockDiscoverList: [RecommendationCandidate] = []
            let demoSpecs: [(String, String, String, RecommendationReasonKind, String, String)] = [
                ("pixiv:11920451", "Pixiv", "星降る夜の約束 · 苍穹回响", .collaborativeStyle, "同画风推荐 · 源自《夏空》", "ASK"),
                ("pixiv:11988312", "Pixiv", "黎明前のアリア", .favoriteArtist, "喜爱画师 · @超凶の狄璐卡", "超凶の狄璐卡"),
                ("konachan:368912", "Konachan", "葬送的芙莉莲 · 璀璨星空", .characterOrIP, "挚爱角色/IP · #芙莉莲", "FrierenArt"),
                ("danbooru:7845120", "Danbooru", "蔚蓝档案 · 夏日海岸线", .characterOrIP, "挚爱角色/IP · #蔚蓝档案", "Nagu"),
                ("wallhaven:we9x2p", "Wallhaven", "赛博霓虹 · 21:9 极夜都市", .aestheticCluster, "同频审美 · 暗调青蓝", "VoidVisual"),
                ("bing:20261228", "4K 每日视野", "冰岛极光下的黑沙滩", .serendipity4K, "每日视野 · 4K 超清摄影", "NordicLens")
            ]

            let mockPopSpecs: [(favs: Int?, views: Int?, badge: String?)] = [
                (10_000, nil, "★ 1w+ 收藏"),
                (5_000, nil, "★ 5000+ 收藏"),
                (847, nil, nil),
                (2_406, nil, nil),
                (344, 22_885, nil),
                (nil, nil, "4K 精选")
            ]

            for (idx, spec) in demoSpecs.enumerated() {
                let refWP = sampleWallpapers[idx % sampleWallpapers.count]
                let localFileStr = refWP.fileURL.absoluteString
                let popSpec = mockPopSpecs[idx % mockPopSpecs.count]
                let resolvedPlatform: WallpaperSourcePlatform = {
                    switch spec.1 {
                    case "Pixiv": return .pixiv
                    case "Konachan": return .konachan
                    case "Wallhaven": return .wallhaven
                    default: return .web
                    }
                }()
                _ = await ThumbnailCache.shared.remotePreviewImage(primaryURL: localFileStr, maxPixel: 720)
                mockDiscoverList.append(
                    RecommendationCandidate(
                        uniqueKey: spec.0,
                        platform: resolvedPlatform,
                        siteBadge: spec.1,
                        artworkId: "\(10000 + idx)",
                        title: spec.2,
                        authorName: spec.5,
                        authorId: "\(2000 + idx)",
                        tags: ["璀璨星空", "芙莉莲", "4K超清"],
                        previewImageUrl: localFileStr,
                        originalImageUrl: localFileStr,
                        sourcePageUrl: "https://www.pixiv.net/artworks/\(10000 + idx)",
                        pixelWidth: idx == 4 ? 3440 : 3840,
                        pixelHeight: idx == 4 ? 1440 : 2160,
                        primaryHexHint: refWP.primaryHex,
                        styleHint: .anime,
                        popularityCount: 5200,
                        rawFavoritesCount: popSpec.favs,
                        rawViewsCount: popSpec.views,
                        popularityBadgeLabel: popSpec.badge,
                        isAIGenerated: false,
                        reason: RecommendationReason(
                            kind: spec.3,
                            badgeText: spec.4,
                            detailText: "基于端侧审美画像自动匹配"
                        )
                    )
                )
            }

            let mockTrial = DesktopTrialSession(
                candidate: mockDiscoverList[0],
                tempFileURL: sampleWallpapers[0].fileURL,
                savedActiveScreenWallpapers: [:],
                savedActiveScreenScalingModes: [:],
                savedSystemDesktopURLsByScreenId: [:],
                wasEnginePausedBeforeTrial: false
            )
            // 将第 3 张推荐候选（konachan:368912）绑定到真实本地图库条目，同屏检验「✓ 已入库」左上角翠绿角标、柔和绿框与底部「✓ 已入库」按钮
            if mockDiscoverList.count >= 3 {
                sampleWallpapers[2].sourcePlatform = .konachan
                sampleWallpapers[2].artworkId = mockDiscoverList[2].artworkId
                if let demoAlbum = coord.albums.first {
                    demoAlbum.wallpaperIds.append(sampleWallpapers[2].id)
                }
                coord.saveStore()
            }
            let yesterdayBatch = PersistedDiscoverBatch(
                id: "daily:2026-12-28",
                mode: .dailyDigest,
                dateKey: "2026-12-28",
                titleLabel: "2026-12-28 特辑 (08:30)",
                triggerSource: .scheduledDaily,
                createdAt: Date().addingTimeInterval(-86400),
                isRead: true,
                verifiedCandidates: Array(mockDiscoverList.reversed())
            )
            let olderForYouBatch = PersistedDiscoverBatch(
                id: "foryou:yesterday_sync",
                mode: .forYou,
                dateKey: "2026-12-28",
                titleLabel: "每日同步 · 12-28 08:30",
                triggerSource: .scheduledDaily,
                createdAt: Date().addingTimeInterval(-86400),
                isRead: true,
                verifiedCandidates: Array(mockDiscoverList.reversed())
            )
            coord.injectDiscoverStateForTesting(
                dailyCandidates: mockDiscoverList,
                additionalDailyHistory: [yesterdayBatch],
                isRead: false,
                forYouCandidates: mockDiscoverList,
                additionalForYouHistory: [olderForYouBatch],
                trialSession: mockTrial
            )
            // 先在画廊态拍一张验证左侧边栏「灵感推荐 · 今日 6」未读胶囊，再切入灵感推荐拍最小窗口 1200x700 完整布局
            coord.selectedSection = .allWallpapers
            try snapshotView(MainWindowView(coordinator: coord), width: 1200, height: 700, filename: "19a_sidebar_discover_unread_badge.png")

            coord.selectedSection = .discover
            try snapshotView(MainWindowView(coordinator: coord), width: 1200, height: 760, filename: "19b_discover_daily_and_trial_1200.png")

            // 18a2. 切换至「猜你喜欢」并回看昨日历史批次（验证顶栏「回看历史 (2批) + 换一批」及历史回看提示横幅在 1200pt 最小宽度下零截断）
            coord.activeTrialSession = nil
            coord.selectDiscoverFeedMode(.forYou)
            coord.selectPersistedDiscoverBatch("foryou:yesterday_sync", in: .forYou)
            try snapshotView(MainWindowView(coordinator: coord), width: 1200, height: 760, filename: "19b2_discover_foryou_historical_1200.png")
            coord.selectDiscoverFeedMode(.dailyDigest)
            if let todayId = coord.currentModeHistoryBatches.first?.id {
                coord.selectPersistedDiscoverBatch(todayId, in: .dailyDigest)
            }
            coord.activeTrialSession = mockTrial

            // 18b. 点击第 2 张推荐卡片「👎 不喜欢」后的原位局部高斯模糊暗化蒙版（验证默认零底部重复 Toast 遮挡）
            if mockDiscoverList.count >= 2 {
                coord.toggleSoftDislikeCandidate(mockDiscoverList[1])
                try snapshotView(MainWindowView(coordinator: coord), width: 1200, height: 760, filename: "19c_discover_frosted_dislike_mask_1200.png")
            }

            // 18c. 验证新版紧凑可点击关闭的底部 Toast 胶囊样式快照
            coord.showToast("已无损存入相册「二次元精选」：星降る夜の約束")
            try snapshotView(MainWindowView(coordinator: coord), width: 1200, height: 760, filename: "19d_discover_compact_dismissible_toast_1200.png")
            coord.dismissToast()

            // 18d. 「以图寻觅」模式快照 1：未选定种子时的零污染灵感投放台（含最近 24 小时寻觅记录、拖拽/粘贴入口与本地收藏快选网格，最小宽度 1200x760）
            coord.activeTrialSession = nil
            if mockDiscoverList.count >= 2, coord.isCandidateSoftDisliked(mockDiscoverList[1]) {
                coord.toggleSoftDislikeCandidate(mockDiscoverList[1])
            }
            let recentSimilarRecord = PersistedDiscoverBatch(
                id: "similar:demo_recent_24h",
                mode: .similarSeed,
                dateKey: DailyDigestSnapshot.makeDateKey(),
                seedLookupKey: "demo_recent_24h",
                titleLabel: "《星降る夜の約束》· 综合同画风",
                triggerSource: .seedSearch,
                createdAt: Date().addingTimeInterval(-3600 * 3),
                isRead: true,
                seedDescriptor: SeedWallpaperDescriptor(from: sampleWallpapers[0]),
                similarFocusMode: .comprehensive,
                verifiedCandidates: mockDiscoverList
            )
            coord.discoverHistoryByMode[.similarSeed] = [recentSimilarRecord]
            coord.clearSimilarSeedToDropzone()
            coord.selectDiscoverFeedMode(.similarSeed)
            try snapshotView(MainWindowView(coordinator: coord), width: 1200, height: 820, filename: "19e_discover_similar_dropzone_1200.png")

            // 18e. 「以图寻觅」模式快照 2：激活种子交互式控制台（含接力历史回退、逆向溯源徽标、视角胶囊、特征标签芯片与顶部本地相似壁纸配对栏）
            var demoSeed = SeedWallpaperDescriptor(from: sampleWallpapers[0])
            demoSeed.title = "星降る夜の約束"
            demoSeed.authorName = "藤原あき"
            demoSeed.authorId = "27517"
            demoSeed.resolvedPixivId = "108452310"
            demoSeed.bridgeStatus = .bridged("已自动关联 Pixiv #108452310")
            demoSeed.tags = [
                WallpaperTagEntry(name: "芙莉莲", source: .character),
                WallpaperTagEntry(name: "葬送的芙莉莲", source: .copyright),
                WallpaperTagEntry(name: "璀璨星空", source: .vision),
                WallpaperTagEntry(name: "水彩光影", source: .vision)
            ]
            // 让图库中另一张壁纸共享同色调与特征标签以触发顶部「本地图库相似存量（双屏搭配）」配对栏真实渲染
            if sampleWallpapers.count >= 2 {
                sampleWallpapers[1].standardColor = sampleWallpapers[0].standardColor
                sampleWallpapers[1].primaryHex = sampleWallpapers[0].primaryHex
                sampleWallpapers[1].tags = WallpaperItem.deduplicateTags(
                    sampleWallpapers[1].tags + [WallpaperTagEntry(name: "璀璨星空", source: .vision)]
                )
            }
            coord.similarSeedHistoryStack = [SeedWallpaperDescriptor(from: mockDiscoverList[0])]
            coord.isShowingLocalSimilarStrip = true
            coord.injectDiscoverStateForTesting(
                dailyCandidates: mockDiscoverList,
                isRead: true,
                similarSeed: demoSeed,
                similarCandidates: mockDiscoverList
            )
            coord.discoverFeedMode = .similarSeed
            try snapshotView(MainWindowView(coordinator: coord), width: 1200, height: 820, filename: "19f_discover_similar_console_and_local_strip_1200.png")

            // 18f. 零风控多页翻页导航栏 + 「竖版佳作」防切头柔焦衬底卡片快照（1200x860 最小宽度）
            let portraitSample = coord.wallpapers.first(where: { $0.aspectCategory == .portrait }) ?? sampleWallpapers[0]
            let portraitPreviewStr = portraitSample.fileURL.absoluteString
            _ = await ThumbnailCache.shared.remotePreviewImage(primaryURL: portraitPreviewStr, maxPixel: 720)
            var mixedPage1 = Array(mockDiscoverList.prefix(3))
            mixedPage1[1] = RecommendationCandidate(
                uniqueKey: "pixiv:94115694",
                platform: .pixiv,
                siteBadge: "Pixiv",
                artworkId: "94115694",
                title: "夏空と潮風のメモリー · 竖幅原画",
                authorName: "超凶の狄璐卡",
                authorId: "1039353",
                tags: ["光辉", "碧蓝航线", "阳光海滩"],
                previewImageUrl: portraitPreviewStr,
                originalImageUrl: portraitPreviewStr,
                sourcePageUrl: "https://www.pixiv.net/artworks/94115694",
                pixelWidth: 2480,
                pixelHeight: 3860,
                primaryHexHint: portraitSample.primaryHex,
                styleHint: .anime,
                popularityCount: 15000,
                rawFavoritesCount: 10000,
                popularityBadgeLabel: "★ 1w+ 收藏",
                isAIGenerated: false,
                isNSFW: true,
                reason: RecommendationReason(
                    kind: .similarToSeed,
                    badgeText: "同流派名家 · @csyday",
                    detailText: "经 Kaloscope 纯画风基因推演的同流派知名画师高赞竖版佳作"
                )
            )
            if mixedPage1.count > 2 {
                let third = mixedPage1[2]
                mixedPage1[2] = RecommendationCandidate(
                    uniqueKey: "yandere:998877",
                    platform: .konachan,
                    siteBadge: "Yande.re",
                    artworkId: "998877",
                    title: third.title,
                    authorName: third.authorName,
                    authorId: third.authorId,
                    tags: third.tags,
                    previewImageUrl: third.previewImageUrl,
                    originalImageUrl: third.originalImageUrl,
                    sourcePageUrl: "https://yande.re/post/show/998877",
                    pixelWidth: third.pixelWidth,
                    pixelHeight: third.pixelHeight,
                    primaryHexHint: third.primaryHexHint,
                    styleHint: .anime,
                    popularityCount: 9800,
                    rawFavoritesCount: 685,
                    isAIGenerated: false,
                    reason: third.reason
                )
            }
            var fullPage20 = mixedPage1
            for extraIdx in 0..<17 {
                let tmpl = mockDiscoverList[extraIdx % mockDiscoverList.count]
                fullPage20.append(
                    RecommendationCandidate(
                        uniqueKey: "pixiv:\(960000 + extraIdx)",
                        platform: tmpl.platform,
                        siteBadge: tmpl.siteBadge,
                        artworkId: "\(960000 + extraIdx)",
                        title: "\(tmpl.title) · #\(extraIdx + 4)",
                        authorName: tmpl.authorName,
                        authorId: tmpl.authorId,
                        tags: tmpl.tags,
                        previewImageUrl: tmpl.previewImageUrl,
                        originalImageUrl: tmpl.originalImageUrl,
                        sourcePageUrl: "https://www.pixiv.net/artworks/\(960000 + extraIdx)",
                        pixelWidth: tmpl.pixelWidth,
                        pixelHeight: tmpl.pixelHeight,
                        primaryHexHint: tmpl.primaryHexHint,
                        styleHint: tmpl.styleHint,
                        popularityCount: tmpl.popularityCount,
                        rawFavoritesCount: tmpl.rawFavoritesCount,
                        isAIGenerated: false,
                        reason: tmpl.reason
                    )
                )
            }
            let mockPage2 = Array(mockDiscoverList.dropFirst(2)).enumerated().map { idx, tmpl in
                RecommendationCandidate(
                    uniqueKey: "wallhaven:p2_\(idx)",
                    platform: .wallhaven,
                    siteBadge: "Wallhaven",
                    artworkId: "p2_\(idx)",
                    title: "\(tmpl.title) (P2)",
                    authorName: tmpl.authorName,
                    tags: tmpl.tags,
                    previewImageUrl: tmpl.previewImageUrl,
                    originalImageUrl: tmpl.originalImageUrl,
                    sourcePageUrl: tmpl.sourcePageUrl,
                    pixelWidth: tmpl.pixelWidth,
                    pixelHeight: tmpl.pixelHeight,
                    primaryHexHint: tmpl.primaryHexHint,
                    styleHint: tmpl.styleHint,
                    reason: tmpl.reason
                )
            }
            coord.isShowingLocalSimilarStrip = false
            coord.injectDiscoverStateForTesting(
                dailyCandidates: fullPage20,
                dailyPages: [fullPage20, mockPage2],
                dailyPendingPool: mockDiscoverList,
                isRead: true,
                similarSeed: demoSeed,
                similarCandidates: fullPage20,
                similarPages: [fullPage20, mockPage2],
                similarPendingPool: mockDiscoverList
            )
            coord.discoverFeedMode = .similarSeed
            coord.selectDiscoverCandidateForPreview(mixedPage1[0])
            try snapshotView(MainWindowView(coordinator: coord), width: 1200, height: 860, filename: "19g_discover_pagination_and_portrait_1200.png")

            // 18g. 灵感推荐高清详情弹窗（含右上角「预览原图 (空格)」按钮、竖版佳作徽章与底栏完整动作按钮防截断验证）
            _ = await ThumbnailCache.shared.remotePreviewImage(primaryURL: portraitPreviewStr, maxPixel: 1600)
            try snapshotView(
                DiscoverCandidateDetailSheet(
                    coordinator: coord,
                    candidate: mixedPage1[1],
                    onRequestNewAlbumSave: { _ in }
                ),
                width: 820,
                height: 640,
                filename: "19h_discover_candidate_detail_sheet.png"
            )

            // 18h. 灵感推荐（每日特辑）点击「换一批」清空旧列表后的呼吸微光骨架网格与状态横幅快照（1200x760 最小宽度）
            coord.discoverFeedMode = .dailyDigest
            coord.injectDiscoverStateForTesting(
                dailyCandidates: [],
                isRead: true,
                isLoading: true
            )
            try snapshotView(MainWindowView(coordinator: coord), width: 1200, height: 760, filename: "19i_discover_searching_skeleton_1200.png")

            // 18i. 灵感推荐（「以图寻觅」保留顶部种子控制台与本地相似配对栏，清空远端旧卡片）重搜呼吸骨架态快照（1200x820）
            coord.isShowingLocalSimilarStrip = true
            coord.injectDiscoverStateForTesting(
                dailyCandidates: [],
                isRead: true,
                similarSeed: demoSeed,
                similarCandidates: [],
                isLoading: true
            )
            coord.discoverFeedMode = .similarSeed
            try snapshotView(MainWindowView(coordinator: coord), width: 1200, height: 820, filename: "19j_discover_similar_searching_skeleton_1200.png")
        }

        // 19. 0 图新用户冷启动审美破冰引导页快照
        let coldCoord = AppCoordinator(inMemoryOnly: true)
        coldCoord.rebuildDiscoverTasteProfile()
        coldCoord.selectedSection = .discover
        try snapshotView(MainWindowView(coordinator: coldCoord), width: 1200, height: 700, filename: "20_discover_cold_start_1200x700.png")

        // 20. 「黑曜深空」深色外观全核心场景快照矩阵（验证侧边栏品牌铭牌、五级不透明表面色阶、12 色点黑点高对比描边、检视栏暗色留白、顶栏双胶囊与卡片微高光玻璃切边）
        func snapshotDarkView<V: View>(_ view: V, width: CGFloat, height: CGFloat, filename: String) throws {
            let win = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: width, height: height),
                styleMask: [.titled, .closable, .resizable],
                backing: .buffered,
                defer: false
            )
            win.isReleasedWhenClosed = false
            win.appearance = NSAppearance(named: .darkAqua)
            let hosting = NSHostingView(rootView: view)
            hosting.frame = NSRect(x: 0, y: 0, width: width, height: height)
            win.contentView = hosting
            hosting.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.35))
            hosting.layoutSubtreeIfNeeded()

            guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { return }
            hosting.cacheDisplay(in: hosting.bounds, to: rep)
            if let png = rep.representation(using: .png, properties: [:]) {
                try png.write(to: outDir.appendingPathComponent(filename))
            }
            win.close()
        }

        coord.appAppearanceMode = .dark
        coord.galleryFilter = SmartFilterCriteria()
        coord.selectedSection = .allWallpapers
        coord.selectedWallpaperId = coord.wallpapers.first?.id
        try snapshotDarkView(MainWindowView(coordinator: coord), width: 1200, height: 700, filename: "21a_dark_gallery_compact.png")
        try snapshotDarkView(MainWindowView(coordinator: coord), width: 1360, height: 840, filename: "21b_dark_gallery_standard.png")

        coord.openSettings(tab: .general)
        try snapshotDarkView(MainWindowView(coordinator: coord), width: 1240, height: 960, filename: "21c_dark_settings_general.png")

        coord.selectedSection = .rulesEngine
        try snapshotDarkView(MainWindowView(coordinator: coord), width: 1240, height: 800, filename: "21d_dark_rules_engine.png")

        coord.selectedSection = .webCollector
        try snapshotDarkView(MainWindowView(coordinator: coord), width: 1240, height: 760, filename: "21e_dark_web_collector.png")

        // 21f. 顶部工具栏「轮播控制舱 + 外观切换胶囊」浅色与深色并排同框特写快照
        coord.appAppearanceMode = .system
        try snapshotView(
            HStack(spacing: 8) {
                ToolbarRotationCapsuleView(coordinator: coord)
                ToolbarAppearanceCapsuleView(coordinator: coord)
            }
            .padding(18)
            .background(AuraWallSurfaceColors.toolbarBackground),
            width: 390,
            height: 70,
            filename: "21f_toolbar_capsules_light.png"
        )
        coord.appAppearanceMode = .dark
        try snapshotDarkView(
            HStack(spacing: 8) {
                ToolbarRotationCapsuleView(coordinator: coord)
                ToolbarAppearanceCapsuleView(coordinator: coord)
            }
            .padding(18)
            .background(AuraWallSurfaceColors.toolbarBackground)
            .preferredColorScheme(.dark),
            width: 390,
            height: 70,
            filename: "21g_toolbar_capsules_dark.png"
        )
        coord.appAppearanceMode = .system

        // 22. 壁纸删除带微缩封面预览的撤回浮窗（浅色单张 / 深色批量叠卡 / 撤回归位流光高光环）快照
        coord.selectedSection = .allWallpapers
        coord.galleryFilter = SmartFilterCriteria()
        if let firstWP = coord.wallpapers.first {
            let tempSnapSingle = WallpaperItem(
                title: "星穹铁道·流萤夏夜花火",
                filePath: "/tmp/aurawall_snap_undo_single.png",
                fileHash: firstWP.fileHash,
                fileSizeBytes: 6_815_744,
                storageType: .external,
                pixelWidth: firstWP.pixelWidth,
                pixelHeight: firstWP.pixelHeight,
                primaryHex: firstWP.primaryHex,
                paletteHexList: firstWP.paletteHexList,
                standardColor: firstWP.standardColor,
                brightness: firstWP.brightnessLevel,
                warmth: firstWP.warmthLevel,
                styleCategory: .anime,
                isFavorite: true,
                isAnalyzed: true,
                sourcePlatform: .pixiv,
                originalTitle: "蛍と夏夜の星花火",
                authorName: "BIGxixi"
            )
            coord.modelContext.insert(tempSnapSingle)
            coord.saveStore()
            coord.selectedWallpaperId = tempSnapSingle.id
            _ = coord.deleteWallpaper(tempSnapSingle, moveFileToTrash: false)
            // 同时模拟移入废纸篓微标样式验证最小窗口宽度 1200x700 下零截断
            let undoId = coord.wallpaperDeletionUndoStack.last?.id
            coord.showToast(
                "已将《蛍と夏夜の星花火》移至废纸篓 · 6.5 MB",
                leadingVisual: .wallpaperPreview(
                    fileURL: firstWP.fileURL,
                    fileHash: firstWP.fileHash,
                    primaryHex: firstWP.primaryHex,
                    badgeSymbol: "trash.fill",
                    badgeTintHex: "#EF4444",
                    extraCount: 0
                ),
                action: ToastAction(title: "撤回") { [weak coord] in
                    _ = coord?.undoWallpaperDeletion(batchId: undoId)
                }
            )
            try snapshotView(
                MainWindowView(coordinator: coord),
                width: 1200,
                height: 700,
                filename: "22a_delete_undo_toast_light_1200x700.png"
            )

            // 撤回恢复后卡片归位流光高光环 + 翠绿恢复提示快照
            _ = coord.undoWallpaperDeletion(batchId: undoId)
            try snapshotView(
                MainWindowView(coordinator: coord),
                width: 1200,
                height: 700,
                filename: "22b_restored_card_glow_light_1200x700.png"
            )

            // 深色模式下批量叠卡删除撤回浮窗快照
            coord.appAppearanceMode = .dark
            coord.showToast(
                "已将 3 张壁纸移至废纸篓 · 18.4 MB",
                leadingVisual: .wallpaperPreview(
                    fileURL: firstWP.fileURL,
                    fileHash: firstWP.fileHash,
                    primaryHex: firstWP.primaryHex,
                    badgeSymbol: "trash.fill",
                    badgeTintHex: "#EF4444",
                    extraCount: 2
                ),
                action: ToastAction(title: "撤回") {}
            )
            try snapshotDarkView(
                MainWindowView(coordinator: coord),
                width: 1200,
                height: 700,
                filename: "22c_batch_delete_undo_toast_dark_1200x700.png"
            )
            coord.appAppearanceMode = .system
            coord.deleteWallpaper(tempSnapSingle, moveFileToTrash: false)
            coord.resetMergedIgnoredExternalRecords()
            coord.dismissToast()
        }
    }

    // MARK: - 视觉分类重构、零子串碰撞、二次元主体分流与角色汉化专项测试

    func testNativeVisionIdentifierZeroSubstringCollision() {
        // 1. 此前因包含 "sky" / "mountain" 被截胡判成自然风景的犬种与摩天大楼
        XCTAssertEqual(ImageAnalyzer.mapNativeVisionIdentifier("husky")?.category, .floraFauna)
        XCTAssertEqual(ImageAnalyzer.mapNativeVisionIdentifier("husky")?.chineseTag, "汪星人")
        XCTAssertEqual(ImageAnalyzer.mapNativeVisionIdentifier("bernese_mountain")?.category, .floraFauna)
        XCTAssertEqual(ImageAnalyzer.mapNativeVisionIdentifier("bernese_mountain")?.chineseTag, "汪星人")
        XCTAssertEqual(ImageAnalyzer.mapNativeVisionIdentifier("skyscraper")?.category, .architecture)
        XCTAssertEqual(ImageAnalyzer.mapNativeVisionIdentifier("skyscraper")?.chineseTag, "城市街景")

        // 2. 此前因包含 "art" 被误判成动漫插画的公寓大楼与购物车
        XCTAssertEqual(ImageAnalyzer.mapNativeVisionIdentifier("apartment")?.category, .architecture)
        XCTAssertNil(ImageAnalyzer.mapNativeVisionIdentifier("shopping_cart"))
        XCTAssertNil(ImageAnalyzer.mapNativeVisionIdentifier("artichoke"))

        // 3. 此前因包含 "sea" / "star" / "dog" / "interior" 串味的家具与食物生活词必须全部过滤
        XCTAssertNil(ImageAnalyzer.mapNativeVisionIdentifier("toilet_seat"))
        XCTAssertNil(ImageAnalyzer.mapNativeVisionIdentifier("car_seat"))
        XCTAssertNil(ImageAnalyzer.mapNativeVisionIdentifier("seat"))
        XCTAssertNil(ImageAnalyzer.mapNativeVisionIdentifier("hotdog"))
        XCTAssertNil(ImageAnalyzer.mapNativeVisionIdentifier("mustard"))
        XCTAssertNil(ImageAnalyzer.mapNativeVisionIdentifier("starfish"))
        XCTAssertNil(ImageAnalyzer.mapNativeVisionIdentifier("interior_room"))
        XCTAssertNil(ImageAnalyzer.mapNativeVisionIdentifier("bedroom"))
        XCTAssertNil(ImageAnalyzer.mapNativeVisionIdentifier("bedding"))
    }

    func testShibaInuAndAnimeLibraryGirlMisclassificationFixes() {
        // 1. 复现用户截图中床上张嘴柴犬表情包（前 8 名全是床单/房间层级词，animal 排第 10 名）
        let shibaNative = ImageAnalyzer.NativeVisionSignals(
            rawConfidences: [
                "bedding": 0.55, "housewares": 0.55, "material": 0.51, "textile": 0.51,
                "bedroom": 0.39, "interior_room": 0.39, "pillow": 0.30, "tool": 0.30,
                "structure": 0.28, "animal": 0.28, "mammal": 0.28
            ]
        )
        let shibaResult = ImageAnalyzer.arbitrateStyleAndTags(
            wdPrediction: nil,
            nativeSignals: shibaNative,
            colorEntropyLow: false,
            brightness: .neutral,
            sourcePlatform: .local,
            hintTags: ["头像"]
        )
        XCTAssertEqual(shibaResult.style, .floraFauna, "床上柴犬表情包应归入动物植物，不得因卧室背景被误判为城市建筑")
        XCTAssertFalse(shibaResult.tags.contains(where: { $0.name == "建筑美学" }))

        // 2. 复现截图左上角 47.jpg（图书馆书架前的二次元白发猫耳少女）
        let libraryGirlNative = ImageAnalyzer.NativeVisionSignals(
            rawConfidences: [
                "structure": 0.89, "bookshelf": 0.89, "window": 0.57, "book": 0.48,
                "interior_room": 0.44, "library": 0.44, "people": 0.21, "adult": 0.21,
                "art": 0.13, "illustrations": 0.13
            ]
        )
        let girlResult = ImageAnalyzer.arbitrateStyleAndTags(
            wdPrediction: nil,
            nativeSignals: libraryGirlNative,
            colorEntropyLow: false,
            brightness: .dark,
            sourcePlatform: .local,
            hintTags: []
        )
        XCTAssertEqual(girlResult.style, .anime, "图书馆角色主体插画应归入动漫插画而非城市建筑")
        XCTAssertFalse(girlResult.tags.contains(where: { $0.name == "建筑美学" }))

        // 3. 纯白底二次元头像（colorEntropyLow == true）不得反客为主篡改为极简抽象
        let whiteBgAvatarNative = ImageAnalyzer.NativeVisionSignals(
            rawConfidences: ["people": 0.18, "illustrations": 0.22]
        )
        let avatarResult = ImageAnalyzer.arbitrateStyleAndTags(
            wdPrediction: nil,
            nativeSignals: whiteBgAvatarNative,
            colorEntropyLow: true,
            brightness: .light,
            sourcePlatform: .local,
            hintTags: ["头像"]
        )
        XCTAssertEqual(avatarResult.style, .anime)
    }

    func testWDTaggerSubjectPriorityRoutingAndCharacterTranslation() {
        // 1. 权威角色词库翻译校验
        XCTAssertEqual(AnimeTagKnowledgeBase.translateCharacterTag("hatsune_miku"), "初音未来")
        XCTAssertEqual(AnimeTagKnowledgeBase.translateCharacterTag("frieren"), "芙莉莲")
        XCTAssertEqual(AnimeTagKnowledgeBase.translateCharacterTag("firefly_(honkai:_star_rail)"), "流萤")
        XCTAssertEqual(AnimeTagKnowledgeBase.translateCharacterTag("gotoh_hitori"), "后藤一里")
        XCTAssertEqual(AnimeTagKnowledgeBase.translateCharacterTag("custom_unknown_hero_(game)"), "Custom Unknown Hero")

        let emptyNative = ImageAnalyzer.NativeVisionSignals()

        // 2. 二次元无人星空场景（即使来自 Pixiv，无人纯景也应分流至星空夜景而非塞进动漫插画）
        let starryWD = WDTaggerPrediction(
            generalScores: ["no_humans": 0.91, "scenery": 0.88, "starry_sky": 0.93, "milky_way": 0.78, "outdoors": 0.85],
            characterHits: [],
            ratingScores: ["general": 0.99]
        )
        let starryOutcome = ImageAnalyzer.arbitrateStyleAndTags(
            wdPrediction: starryWD,
            nativeSignals: emptyNative,
            colorEntropyLow: false,
            brightness: .dark,
            sourcePlatform: .pixiv,
            hintTags: []
        )
        XCTAssertEqual(starryOutcome.style, .nightSky)
        XCTAssertTrue(starryOutcome.tags.contains(where: { $0.name == "璀璨星空" }))

        // 3. 二次元无人古街/居酒屋建筑场景 -> 分流至城市建筑
        let streetWD = WDTaggerPrediction(
            generalScores: ["no_humans": 0.89, "scenery": 0.82, "cityscape": 0.84, "street": 0.79, "city_lights": 0.65],
            characterHits: [],
            ratingScores: ["general": 0.99]
        )
        let streetOutcome = ImageAnalyzer.arbitrateStyleAndTags(
            wdPrediction: streetWD,
            nativeSignals: emptyNative,
            colorEntropyLow: false,
            brightness: .dark,
            sourcePlatform: .pixiv,
            hintTags: []
        )
        XCTAssertEqual(streetOutcome.style, .architecture)

        // 4. 二次元角色主体（芙莉莲在图书馆） -> 归入动漫插画 + 置顶角色标签 + 保留场景与特征中文标签
        let frierenWD = WDTaggerPrediction(
            generalScores: ["1girl": 0.98, "solo": 0.94, "white_hair": 0.91, "pointy_ears": 0.89, "library": 0.68, "upper_body": 0.75],
            characterHits: [WDTaggerCharacterHit(rawTag: "frieren", chineseName: "芙莉莲", confidence: 0.92)],
            ratingScores: ["general": 0.98]
        )
        let frierenOutcome = ImageAnalyzer.arbitrateStyleAndTags(
            wdPrediction: frierenWD,
            nativeSignals: emptyNative,
            colorEntropyLow: false,
            brightness: .neutral,
            sourcePlatform: .pixiv,
            hintTags: []
        )
        XCTAssertEqual(frierenOutcome.style, .anime)
        XCTAssertEqual(frierenOutcome.tags.first, WallpaperTagEntry(name: "芙莉莲", source: .character))
        XCTAssertTrue(frierenOutcome.tags.contains(where: { $0.name == "白发" }))
        XCTAssertTrue(frierenOutcome.tags.contains(where: { $0.name == "精灵耳" }))

        // 5. 柴犬主体图 -> 归入动物植物并打出「柴犬」标签
        let shibaWD = WDTaggerPrediction(
            generalScores: ["no_humans": 0.85, "animal_focus": 0.88, "dog": 0.92, "shiba_inu": 0.86, "bedroom": 0.45],
            characterHits: [],
            ratingScores: ["general": 0.99]
        )
        let shibaWDOutcome = ImageAnalyzer.arbitrateStyleAndTags(
            wdPrediction: shibaWD,
            nativeSignals: emptyNative,
            colorEntropyLow: false,
            brightness: .neutral,
            sourcePlatform: .local,
            hintTags: []
        )
        XCTAssertEqual(shibaWDOutcome.style, .floraFauna)
        XCTAssertTrue(shibaWDOutcome.tags.contains(where: { $0.name == "柴犬" }))
    }

    func testMetadataRecalibrationAndRGB448Preprocessing() {
        // 1. 原站异步拉回 "no_humans" + "cityscape" 标签后，自动从旧分类校准为城市建筑
        let updatedTags = [
            WallpaperTagEntry(name: "no_humans", source: .web),
            WallpaperTagEntry(name: "cityscape", source: .web),
            WallpaperTagEntry(name: "街景", source: .web)
        ]
        let recalibrated = ImageAnalyzer.recalibrateStyleWithUpdatedTags(
            currentStyle: .anime,
            existingTags: updatedTags,
            sourcePlatform: .pixiv
        )
        XCTAssertEqual(recalibrated, .architecture)

        // 2. 验证 448x448 纯白居中留白预处理张量尺寸与边界白色像素填充 (255.0)
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(
            data: nil,
            width: 200,
            height: 100,
            bitsPerComponent: 8,
            bytesPerRow: 200 * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        ctx.setFillColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: 200, height: 100))
        let cg = ctx.makeImage()!

        let planar = WDTaggerService.renderPaddedRGB448(from: cg)
        XCTAssertNotNil(planar)
        XCTAssertEqual(planar?.count, 3 * 448 * 448)
        // 2:1 横图居中贴在 448x448 画布后，顶部第 (0, 0) 像素必须为纯白留白 (R=255)
        XCTAssertEqual(planar?.first, 255.0)
    }

    @MainActor
    func testOneClickGalleryRotationAndDirectModes() {
        let coord = AppCoordinator(inMemoryOnly: true)
        let folder = SourceFolderItem(displayName: "壁纸合集", folderPath: "/tmp/mock_wallpapers")
        coord.modelContext.insert(folder)

        let wp1 = WallpaperItem(
            title: "星空动漫少女",
            filePath: "/tmp/wp1.png",
            fileHash: "hash_rot_1",
            fileSizeBytes: 2_048_000,
            storageType: .managed,
            pixelWidth: 3840,
            pixelHeight: 2160,
            standardColor: .blue,
            brightness: .dark,
            styleCategory: .anime,
            tags: [WallpaperTagEntry(name: "21：9", source: .folder)],
            isFavorite: true,
            isAnalyzed: true,
            sourceFolderId: folder.id
        )
        let wp2 = WallpaperItem(
            title: "清晨森林阳光",
            filePath: "/tmp/wp2.png",
            fileHash: "hash_rot_2",
            fileSizeBytes: 1_800_000,
            storageType: .managed,
            pixelWidth: 2560,
            pixelHeight: 1440,
            standardColor: .green,
            brightness: .light,
            styleCategory: .nature,
            tags: [],
            isFavorite: false,
            isAnalyzed: true,
            sourceFolderId: folder.id
        )
        let wpPortrait = WallpaperItem(
            title: "竖幅少女立绘",
            filePath: "/tmp/wp_portrait.png",
            fileHash: "hash_rot_3",
            fileSizeBytes: 1_500_000,
            storageType: .managed,
            pixelWidth: 1600,
            pixelHeight: 2800,
            standardColor: .pink,
            brightness: .light,
            styleCategory: .anime,
            tags: [WallpaperTagEntry(name: "竖版图片", source: .folder)],
            isFavorite: false,
            isAnalyzed: true,
            sourceFolderId: folder.id
        )
        let smallAvatar = WallpaperItem(
            title: "小尺寸头像",
            filePath: "/tmp/avatar.png",
            fileHash: "hash_rot_avatar",
            fileSizeBytes: 120_000,
            storageType: .managed,
            pixelWidth: 512,
            pixelHeight: 512,
            standardColor: .white,
            brightness: .light,
            styleCategory: .anime,
            tags: [WallpaperTagEntry(name: "头像", source: .folder)],
            isFavorite: true,
            isAnalyzed: true,
            sourceFolderId: folder.id
        )
        coord.modelContext.insert(wp1)
        coord.modelContext.insert(wp2)
        coord.modelContext.insert(wpPortrait)
        coord.modelContext.insert(smallAvatar)
        try? coord.modelContext.save()
        coord.reloadAllDataFromStore()

        // 1. 验证一键暂停与一键开启自动轮播（自动解除锁定）
        coord.lockCurrentWallpaper(forMinutes: 60)
        XCTAssertTrue(coord.isWallpaperLocked)
        coord.pauseAutoRotation()
        XCTAssertFalse(coord.isAutoRotationEnabled)

        coord.enableAutoRotationImmediately(applyNextNow: false)
        XCTAssertTrue(coord.isAutoRotationEnabled)
        XCTAssertFalse(coord.isWallpaperLocked)

        // 2. 在「我的收藏」视图点击一键轮播此列表 -> 自动映射为 .favoritesOnly 且过滤掉 512x512 小头像
        coord.selectedSection = .favorites
        coord.galleryFilter = SmartFilterCriteria()
        XCTAssertTrue(coord.canRotateCurrentGallery)
        coord.toggleOrStartRotatingCurrentGallery()
        XCTAssertEqual(coord.rotationSourceMode, .favoritesOnly)
        XCTAssertTrue(coord.isCurrentGalleryActivelyRotating)

        let landscapeScreen = ConnectedScreenInfo(
            id: "main",
            localizedName: "Built-in Display",
            pixelWidth: 2560,
            pixelHeight: 1600,
            isBuiltIn: true
        )
        let favCandidates = RuleEngine.candidateWallpapersForDirectRotation(
            mode: .favoritesOnly,
            customPlaylist: nil,
            screen: landscapeScreen,
            allWallpapers: coord.wallpapers,
            albums: [],
            checkFileExistence: false
        )
        XCTAssertEqual(favCandidates.map { $0.id }, [wp1.id], "收藏轮播池应精准包含收藏大图并自动剔除小尺寸头像")

        // 3. 浏览「竖版图片」子文件夹并一键轮播此列表 -> 显式竖版意图下不被横屏显示器误筛掉
        coord.selectedSection = .folderSubgroup(folder.id, "竖版图片")
        XCTAssertFalse(coord.isCurrentGalleryActivelyRotating)
        coord.toggleOrStartRotatingCurrentGallery()
        XCTAssertEqual(coord.rotationSourceMode, .customPlaylist)
        XCTAssertEqual(coord.customRotationPlaylist?.title, "竖版图片")
        XCTAssertTrue(coord.isCurrentGalleryActivelyRotating)

        let portraitCandidates = RuleEngine.candidateWallpapersForDirectRotation(
            mode: .customPlaylist,
            customPlaylist: coord.customRotationPlaylist,
            screen: landscapeScreen,
            allWallpapers: coord.wallpapers,
            albums: [],
            checkFileExistence: false
        )
        XCTAssertEqual(portraitCandidates.map { $0.id }, [wpPortrait.id])

        // 切换到其他分类浏览时，「竖版图片」继续在后台轮播，当前视图不再高亮「此列表轮播中」
        coord.selectedSection = .style(.nature)
        XCTAssertFalse(coord.isCurrentGalleryActivelyRotating)
        coord.selectedSection = .folderSubgroup(folder.id, "竖版图片")
        XCTAssertTrue(coord.isCurrentGalleryActivelyRotating)

        // 4. 验证快捷调整轮播时间间隔
        coord.updateActiveRotationInterval(minutes: 15)
        XCTAssertEqual(coord.effectiveRotationMinutes, 15)
        XCTAssertEqual(AppCoordinator.formatRotationInterval(15, compact: true), "15分")
        XCTAssertEqual(AppCoordinator.formatRotationInterval(60, compact: true), "1小时")
    }

    // MARK: - 10. 缩略图后台预热、并发取消安全与画廊过滤/标签缓存一致性测试

    @MainActor
    func testThumbnailPrewarmCancellationAndGalleryFilterCacheConsistency() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("AuraWallThumbPerfTest_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        func writeSampleImage(to url: URL, width: Int, height: Int, red: CGFloat) throws {
            let cs = CGColorSpace(name: CGColorSpace.sRGB)!
            let ctx = CGContext(
                data: nil, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )!
            ctx.setFillColor(CGColor(srgbRed: red, green: 0.48, blue: 0.82, alpha: 1.0))
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
            let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
            let data = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.88])!
            try data.write(to: url)
        }

        let imgURL1 = tempDir.appendingPathComponent("sample_1.jpg")
        let imgURL2 = tempDir.appendingPathComponent("sample_2.jpg")
        try writeSampleImage(to: imgURL1, width: 2400, height: 1500, red: 0.25)
        try writeSampleImage(to: imgURL2, width: 1600, height: 2400, red: 0.75)

        let hash1 = "perf_test_hash_1_\(UUID().uuidString)"
        let hash2 = "perf_test_hash_2_\(UUID().uuidString)"
        defer {
            Task {
                await ThumbnailCache.shared.invalidateCache(for: hash1)
                await ThumbnailCache.shared.invalidateCache(for: hash2)
            }
        }

        // 1. 验证后台预热仅生成缺失的磁盘缩略图，且二次调用零重复生成
        let prewarmItems = [
            ThumbnailCache.PrewarmItem(fileURL: imgURL1, fileHash: hash1),
            ThumbnailCache.PrewarmItem(fileURL: imgURL2, fileHash: hash2)
        ]
        let firstGenerated = await ThumbnailCache.shared.prewarmDiskThumbnails(for: prewarmItems)
        XCTAssertEqual(firstGenerated, 2)

        let secondGenerated = await ThumbnailCache.shared.prewarmDiskThumbnails(for: prewarmItems)
        XCTAssertEqual(secondGenerated, 0)

        // 2. 验证并发请求与中途取消一个订阅者时，其余存活订阅者仍能正常拿到预光栅化缩略图并写入一级内存缓存
        let cancelledWaiter = Task {
            await ThumbnailCache.shared.thumbnail(for: imgURL1, fileHash: hash1, tier: .grid)
        }
        let survivingWaiter = Task {
            await ThumbnailCache.shared.thumbnail(for: imgURL1, fileHash: hash1, tier: .grid)
        }
        cancelledWaiter.cancel()
        let survivingImg = await survivingWaiter.value
        XCTAssertNotNil(survivingImg)
        XCTAssertLessThanOrEqual(Int(survivingImg?.size.width ?? 9999), ThumbnailCache.Tier.grid.maxPixelSize)
        XCTAssertNotNil(ThumbnailCache.shared.cachedInMemory(fileHash: hash1, tier: .grid))

        // 3. 验证 WallpaperItem 瞬态标签缓存与 AppCoordinator 过滤/统计缓存在状态变更时精确同步失效
        let coord = AppCoordinator(inMemoryOnly: true)
        let folder = SourceFolderItem(displayName: "测试目录", folderPath: tempDir.path)
        coord.modelContext.insert(folder)

        let wpA = WallpaperItem(
            title: "Alpha",
            filePath: imgURL1.path,
            fileHash: hash1,
            pixelWidth: 2400,
            pixelHeight: 1500,
            styleCategory: .nature,
            tags: [WallpaperTagEntry(name: "风景子集", source: .folder)],
            isFavorite: false,
            sourceFolderId: folder.id
        )
        let wpB = WallpaperItem(
            title: "Beta",
            filePath: imgURL2.path,
            fileHash: hash2,
            pixelWidth: 1600,
            pixelHeight: 2400,
            styleCategory: .anime,
            tags: [WallpaperTagEntry(name: "立绘子集", source: .folder)],
            isFavorite: true,
            sourceFolderId: folder.id
        )
        coord.modelContext.insert(wpA)
        coord.modelContext.insert(wpB)
        try coord.modelContext.save()
        coord.reloadAllDataFromStore()

        XCTAssertEqual(coord.filteredWallpapers.count, 2)
        XCTAssertEqual(coord.favoriteWallpaperCount, 1)
        XCTAssertEqual(coord.styleCounts[.anime], 1)
        XCTAssertEqual(coord.subfolderCounts(for: folder.id).count, 2)

        // 切换收藏状态 -> 统计与收藏列表缓存立即精确更新
        coord.toggleFavorite(wpA)
        XCTAssertEqual(coord.favoriteWallpaperCount, 2)
        coord.selectedSection = .favorites
        XCTAssertEqual(coord.filteredWallpapers.count, 2)

        // 修改标签 -> 瞬态标签缓存与子文件夹过滤立即感知新标签
        wpA.tags = [WallpaperTagEntry(name: "立绘子集", source: .folder), WallpaperTagEntry(name: "星空", source: .manual)]
        XCTAssertEqual(wpA.tags.count, 2)
        coord.selectedSection = .folderSubgroup(folder.id, "立绘子集")
        XCTAssertEqual(coord.filteredWallpapers.count, 2)

        await ThumbnailCache.shared.invalidateCache(for: hash1)
        await ThumbnailCache.shared.invalidateCache(for: hash2)
    }

    func testOriginalSearchCachePersistenceAndQualityRanking() async throws {
        // 1. 验证 Danbooru 专用客户端 User-Agent 规则（无 cf_clearance 时用规范客户端 UA 避免 403，有 cf_clearance 时保留浏览器 UA）
        let emptyDanbooru = SiteCredentialService.parse(rawInput: "", for: .danbooru)
        XCTAssertEqual(
            SiteCredentialService.effectiveDanbooruUserAgent(parsed: emptyDanbooru),
            SiteCredentialService.apiClientUserAgent
        )
        let cfCookieDanbooru = SiteCredentialService.parse(
            rawInput: "cf_clearance=abc123; _danbooru2_session=xyz789",
            for: .danbooru
        )
        XCTAssertEqual(
            SiteCredentialService.effectiveDanbooruUserAgent(parsed: cfCookieDanbooru),
            SiteCredentialService.defaultUserAgent
        )

        // 2. 验证门户二次压缩 1080P JPG (536KB, BPP ≈ 2.11) vs 原站高码率 JPG (1.9MB) 的画质诊断与对比胶囊
        let portalCompressed1080P = LocalImageQualitySummary(
            pixelWidth: 1920,
            pixelHeight: 1080,
            fileSizeBytes: 548_864, // 536 KB
            encoding: .lossyLegacy(formatName: "JPG")
        )
        let highBitrateRemoteJPG = OriginalSearchMatch(
            engineBadge: "Danbooru 无损高清源",
            similarityPercent: 98,
            title: "高码率原版 JPG",
            platform: .web,
            artworkId: "9001",
            sourcePageUrl: "https://danbooru.donmai.us/posts/9001",
            hdImageUrl: "https://cdn.donmai.us/original/high_bitrate.jpg",
            pixelWidth: 1920,
            pixelHeight: 1080,
            fileSizeBytes: 1_950_000,
            remoteEncoding: .lossyLegacy(formatName: "JPG")
        )
        let jpgAssessment = highBitrateRemoteJPG.assessQuality(against: portalCompressed1080P)
        XCTAssertEqual(jpgAssessment.recommendation, .upgradeRecommended)
        let chips = highBitrateRemoteJPG.qualityComparisonChips(against: portalCompressed1080P)
        XCTAssertTrue(chips.contains(where: { $0.id == "size" && $0.tone == .better }))

        // 3. 验证多候选源「哪个画质更好排最前」智能排序与规范化去重
        let webOnlyHit = OriginalSearchMatch(
            engineBadge: "IQDB · sankaku",
            similarityPercent: 99,
            title: "仅网页无直链",
            platform: .web,
            sourcePageUrl: "https://chan.sankakucomplex.com/post/show/1",
            pixelWidth: 3840,
            pixelHeight: 2160
        )
        let duplicateDanbooru = OriginalSearchMatch(
            engineBadge: "IQDB · danbooru.donmai.us",
            similarityPercent: 98,
            title: "danbooru 网页兜底",
            platform: .web,
            artworkId: "9001",
            sourcePageUrl: "http://danbooru.donmai.us/posts/9001/"
        )
        let lowBitrate1080JPG = OriginalSearchMatch(
            engineBadge: "Gelbooru 原图源",
            similarityPercent: 99,
            title: "低码率 JPG",
            platform: .web,
            artworkId: "777",
            sourcePageUrl: "https://gelbooru.com/index.php?page=post&s=view&id=777",
            hdImageUrl: "https://img4.gelbooru.com/images/low.jpg",
            pixelWidth: 1920,
            pixelHeight: 1080,
            fileSizeBytes: 520_000,
            remoteEncoding: .lossyLegacy(formatName: "JPG")
        )
        let lossless1080PNG = OriginalSearchMatch(
            engineBadge: "Yande.re 无损原图库",
            similarityPercent: 96,
            title: "1080P 无损 PNG",
            platform: .konachan,
            artworkId: "888",
            sourcePageUrl: "https://yande.re/post/show/888",
            hdImageUrl: "https://files.yande.re/image/lossless1080.png",
            pixelWidth: 1920,
            pixelHeight: 1080,
            fileSizeBytes: 2_800_000,
            remoteEncoding: .lossless(formatName: "PNG")
        )
        let lossless4KPixiv = OriginalSearchMatch(
            engineBadge: "✦ Pixiv 原始画师出处",
            similarityPercent: 95,
            title: "4K 无损母版",
            platform: .pixiv,
            artworkId: "12345678",
            sourcePageUrl: "https://www.pixiv.net/artworks/12345678",
            hdImageUrl: "https://i.pximg.net/img-original/img/12345678_p0.png",
            pixelWidth: 3840,
            pixelHeight: 2160,
            fileSizeBytes: 12_400_000,
            remoteEncoding: .lossless(formatName: "PNG")
        )

        let deduped = OriginalImageSearcher.deduplicateMatches([
            webOnlyHit, duplicateDanbooru, lowBitrate1080JPG, highBitrateRemoteJPG, lossless1080PNG, lossless4KPixiv
        ])
        XCTAssertEqual(deduped.count, 5, "同一 Danbooru 帖子应去重合并并保留带高清直链的完整记录")

        let ranked = OriginalImageSearcher.sortMatchesByQuality(deduped)
        XCTAssertEqual(ranked[0].id, lossless4KPixiv.id, "4K 真无损原图应排在全场第 1 位")
        XCTAssertEqual(ranked[1].id, lossless1080PNG.id, "1080P 真无损 PNG 应优于同尺寸有损 JPG")
        XCTAssertEqual(ranked[2].id, highBitrateRemoteJPG.id, "同尺寸高码率母版 JPG 应优于低码率二次压缩 JPG")
        XCTAssertEqual(ranked[3].id, lowBitrate1080JPG.id)
        XCTAssertEqual(ranked[4].id, webOnlyHit.id, "无直链纯网页卡片应排在所有可下载直链之后")

        // 4. 验证搜原图双级缓存读写、凭证变更自动失效及原位覆盖迁移
        let keyA = "unit_test_search_cache_key_\(UUID().uuidString)"
        let keyB = "unit_test_search_cache_upgraded_\(UUID().uuidString)"
        defer {
            Task {
                await OriginalImageSearcher.shared.invalidateCache(forKey: keyA)
                await OriginalImageSearcher.shared.invalidateCache(forKey: keyB)
            }
        }

        let noKeyAuth = SiteAuthBundle.empty
        let withSauceAuth = SiteAuthBundle(sauceNAORaw: "mock_sauce_api_key_123456")
        XCTAssertNotEqual(noKeyAuth.searchCacheAuthFingerprint, withSauceAuth.searchCacheAuthFingerprint)

        let entry = OriginalSearchCacheEntry(
            cacheKey: keyA,
            matches: [lossless4KPixiv, lossless1080PNG],
            searchedAt: Date(),
            authFingerprint: noKeyAuth.searchCacheAuthFingerprint
        )
        await OriginalImageSearcher.shared.storeSearchCacheEntry(entry)

        // 同步一级内存命中
        let memHit = OriginalImageSearcher.shared.cachedSearchEntryInMemory(cacheKey: keyA, auth: noKeyAuth)
        XCTAssertEqual(memHit?.matches.count, 2)
        XCTAssertEqual(memHit?.matches.first?.remoteEncoding, .lossless(formatName: "PNG"))

        // 当用户新增了 SauceNAO API Key 后，旧无密钥缓存应自动判定需刷新
        let mismatchedAuthHit = await OriginalImageSearcher.shared.cachedSearchEntry(cacheKey: keyA, auth: withSauceAuth)
        XCTAssertNil(mismatchedAuthHit, "配置新站点密钥后应自动绕过旧凭证指纹缓存以解锁更全结果")

        // 原位覆盖升级文件后迁移缓存至新文件指纹
        await OriginalImageSearcher.shared.migrateCache(fromKey: keyA, toKey: keyB)
        let oldAfterMigrate = await OriginalImageSearcher.shared.cachedSearchEntry(cacheKey: keyA, auth: noKeyAuth)
        let newAfterMigrate = await OriginalImageSearcher.shared.cachedSearchEntry(cacheKey: keyB, auth: noKeyAuth)
        XCTAssertNil(oldAfterMigrate)
        XCTAssertEqual(newAfterMigrate?.matches.first?.id, lossless4KPixiv.id)

        // 5. 验证搜原图持久化有效期严格为 1 天（24 小时）：23 小时内有效，超过 24 小时自动失效并可由后台维护任务清理
        let nowCheck = Date()
        let entry23h = OriginalSearchCacheEntry(
            cacheKey: "ttl_23h",
            matches: [lossless4KPixiv],
            searchedAt: nowCheck.addingTimeInterval(-23 * 3600),
            authFingerprint: noKeyAuth.searchCacheAuthFingerprint
        )
        let entry25h = OriginalSearchCacheEntry(
            cacheKey: "ttl_25h",
            matches: [lossless4KPixiv],
            searchedAt: nowCheck.addingTimeInterval(-25 * 3600),
            authFingerprint: noKeyAuth.searchCacheAuthFingerprint
        )
        XCTAssertTrue(entry23h.isValid(forAuthFingerprint: noKeyAuth.searchCacheAuthFingerprint, now: nowCheck))
        XCTAssertFalse(entry25h.isValid(forAuthFingerprint: noKeyAuth.searchCacheAuthFingerprint, now: nowCheck), "搜原图缓存超过 1 天（24 小时）必须自动过期")
    }

    // MARK: - 12. 点击标签触发全库相关搜索、多标签叠加与跨语种同义词检索测试

    @MainActor
    func testTagRelatedSearchAndCrossLanguageAliases() {
        let coord = AppCoordinator(inMemoryOnly: true)

        let wpChineseTagged = WallpaperItem(
            title: "樱花舞台",
            filePath: "/tmp/luka_stage.png",
            fileHash: "hash_luka_1",
            pixelWidth: 1920,
            pixelHeight: 1080,
            standardColor: .pink,
            brightness: .light,
            warmth: .warm,
            styleCategory: .anime,
            tags: [
                WallpaperTagEntry(name: "Takoluka", source: .character),
                WallpaperTagEntry(name: "巡音流歌", source: .character),
                WallpaperTagEntry(name: "粉发", source: .vision),
                WallpaperTagEntry(name: "碧瞳", source: .vision)
            ],
            isFavorite: true,
            isAnalyzed: true
        )
        // 尚未打中文标签、仅含英文原名/文件名的同角色相关壁纸
        let wpEnglishRaw = WallpaperItem(
            title: "megurine_luka_concert_4k",
            filePath: "/tmp/megurine_luka_concert_4k.png",
            fileHash: "hash_luka_2",
            pixelWidth: 3840,
            pixelHeight: 2160,
            standardColor: .blue,
            brightness: .dark,
            warmth: .cool,
            styleCategory: .anime,
            tags: [WallpaperTagEntry(name: "pink_hair", source: .web)],
            isFavorite: false,
            isAnalyzed: true
        )
        let wpOtherPinkHair = WallpaperItem(
            title: "后藤一里吉他练习",
            filePath: "/tmp/bocchi.png",
            fileHash: "hash_bocchi",
            pixelWidth: 2560,
            pixelHeight: 1440,
            standardColor: .pink,
            brightness: .neutral,
            warmth: .warm,
            styleCategory: .anime,
            tags: [
                WallpaperTagEntry(name: "后藤一里", source: .character),
                WallpaperTagEntry(name: "粉发", source: .vision)
            ],
            isFavorite: false,
            isAnalyzed: true
        )

        coord.modelContext.insert(wpChineseTagged)
        coord.modelContext.insert(wpEnglishRaw)
        coord.modelContext.insert(wpOtherPinkHair)
        try? coord.modelContext.save()
        coord.reloadAllDataFromStore()

        // 1. 即使原本停留在「我的收藏」窄视图，点击标签「巡音流歌」也应切至全部壁纸并跨语种召回 megurine_luka 相关壁纸
        coord.selectedSection = .favorites
        coord.searchByTag("巡音流歌", anchorItem: wpChineseTagged)
        XCTAssertEqual(coord.selectedSection, .allWallpapers)
        XCTAssertEqual(coord.selectedWallpaperId, wpChineseTagged.id)
        XCTAssertTrue(coord.isTagActivelyFiltered("巡音流歌"))
        XCTAssertEqual(Set(coord.filteredWallpapers.map(\.id)), Set([wpChineseTagged.id, wpEnglishRaw.id]))

        // 2. 再次单击当前唯一激活的同一个标签 -> 一键取消筛选恢复全库
        coord.searchByTag("巡音流歌", anchorItem: wpChineseTagged)
        XCTAssertFalse(coord.isTagActivelyFiltered("巡音流歌"))
        XCTAssertEqual(coord.filteredWallpapers.count, 3)

        // 3. 点击中文视觉标签「粉发」同样跨语种命中英文 web 标签 pink_hair（共 3 张）
        coord.searchByTag("粉发", anchorItem: wpChineseTagged)
        XCTAssertEqual(coord.filteredWallpapers.count, 3)

        // 4. 按住 ⌘ 叠加「碧瞳」标签（append: true） -> 取交集精准缩小至同时具备粉发+碧瞳的 1 张
        coord.searchByTag("碧瞳", append: true, anchorItem: wpChineseTagged)
        XCTAssertTrue(coord.isTagActivelyFiltered("粉发"))
        XCTAssertTrue(coord.isTagActivelyFiltered("碧瞳"))
        XCTAssertEqual(coord.filteredWallpapers.map(\.id), [wpChineseTagged.id])

        // 5. 单独移除其中一个筛选标签
        coord.removeFilteredTag("碧瞳")
        XCTAssertFalse(coord.isTagActivelyFiltered("碧瞳"))
        XCTAssertTrue(coord.isTagActivelyFiltered("粉发"))
        XCTAssertEqual(coord.filteredWallpapers.count, 3)

        // 6. 验证详情页冷暖调徽章联动与筛选摘要可读描述
        coord.galleryFilter = SmartFilterCriteria()
        coord.toggleWarmthFilter(.warm, anchorItem: wpChineseTagged)
        XCTAssertEqual(Set(coord.filteredWallpapers.map(\.id)), Set([wpChineseTagged.id, wpOtherPinkHair.id]))
        XCTAssertTrue(coord.galleryFilter.summaryDescription.contains("暖色调"))

        let kwOnly = SmartFilterCriteria(searchKeyword: "Takoluka")
        XCTAssertEqual(kwOnly.summaryDescription, "「Takoluka」")
    }

    // MARK: - 13. 桌面夹层渐变过渡与多桌面空间同步配置测试

    @MainActor
    func testWallpaperTransitionStyleAndSpaceSyncPreferences() {
        // 1. 验证过渡动画档位时长递增单调性与无动画 0 时长语义
        XCTAssertEqual(WallpaperTransitionStyle.none.durationSeconds, 0)
        XCTAssertLessThan(WallpaperTransitionStyle.quick.durationSeconds, WallpaperTransitionStyle.smooth.durationSeconds)
        XCTAssertLessThan(WallpaperTransitionStyle.smooth.durationSeconds, WallpaperTransitionStyle.gentle.durationSeconds)

        // 2. 验证三种缩放模式的 NSWorkspace 桌面选项映射准确性
        let backdrop = NSColor(srgbRed: 0.1, green: 0.2, blue: 0.3, alpha: 1.0)
        let fillOpts = WallpaperApplier.buildDesktopImageOptions(scalingMode: .fill, backdropColor: backdrop)
        XCTAssertEqual(fillOpts[.imageScaling] as? UInt, NSImageScaling.scaleProportionallyUpOrDown.rawValue)
        XCTAssertEqual(fillOpts[.allowClipping] as? Bool, true)

        let fitOpts = WallpaperApplier.buildDesktopImageOptions(scalingMode: .fitWithDominantColor, backdropColor: backdrop)
        XCTAssertEqual(fitOpts[.imageScaling] as? UInt, NSImageScaling.scaleProportionallyUpOrDown.rawValue)
        XCTAssertEqual(fitOpts[.allowClipping] as? Bool, false)

        let centerOpts = WallpaperApplier.buildDesktopImageOptions(scalingMode: .center, backdropColor: backdrop)
        XCTAssertEqual(centerOpts[.imageScaling] as? UInt, NSImageScaling.scaleNone.rawValue)
        XCTAssertEqual(centerOpts[.allowClipping] as? Bool, false)

        // 3. 验证 AppCoordinator 默认开启柔和渐变与跨空间同步，且变更实时联动至 WallpaperApplier
        let coord = AppCoordinator(inMemoryOnly: true)
        XCTAssertEqual(coord.transitionStyle, .smooth)
        XCTAssertTrue(coord.syncWallpaperAcrossSpaces)

        coord.transitionStyle = .quick
        XCTAssertEqual(WallpaperApplier.shared.transitionStyle, .quick)

        coord.syncWallpaperAcrossSpaces = false
        XCTAssertEqual(coord.synchronizeActiveWallpapersForCurrentSpaceIfNeeded(), 0)

        // 恢复单例默认状态
        coord.transitionStyle = .smooth
    }

    // MARK: - 14. Camie-Tagger-v2 舰娘换装角色归一化、游戏/番剧作品 IP 识别与 ImageNet 512 预处理测试

    func testCamieV2AzurLaneSkinCharacterAndCopyrightRecognition() {
        // 1. 验证《碧蓝航线》双括号皮肤形态标签自动归一化为标准舰娘中文名（去除动物植物单字和谐括号）
        XCTAssertEqual(
            AnimeTagKnowledgeBase.translateCharacterTag("illustrious_(never-ending_tea_party)_(azur_lane)"),
            "光辉"
        )
        XCTAssertEqual(
            AnimeTagKnowledgeBase.translateCharacterTag("formidable_(the_lady_of_the_beach)_(azur_lane)"),
            "可畏"
        )
        XCTAssertEqual(
            AnimeTagKnowledgeBase.translateCharacterTag("taihou_(forbidden_feast)_(azur_lane)"),
            "大凤"
        )
        XCTAssertEqual(
            AnimeTagKnowledgeBase.translateCharacterTag("ayanami_(azur_lane)"),
            "绫波"
        )
        XCTAssertEqual(
            AnimeTagKnowledgeBase.translateCharacterTag("rapi_(nikke)"),
            "拉毗"
        )

        // 2. 验证游戏与番剧作品 IP (copyright) 中文翻译与元标记过滤
        XCTAssertEqual(AnimeTagKnowledgeBase.translateCopyrightTag("azur_lane"), "碧蓝航线")
        XCTAssertEqual(AnimeTagKnowledgeBase.translateCopyrightTag("goddess_of_victory:_nikke"), "胜利女神：NIKKE")
        XCTAssertEqual(AnimeTagKnowledgeBase.translateCopyrightTag("blue_archive"), "蔚蓝档案")
        XCTAssertEqual(AnimeTagKnowledgeBase.translateCopyrightTag("arknights"), "明日方舟")
        XCTAssertEqual(AnimeTagKnowledgeBase.translateCopyrightTag("bocchi_the_rock!"), "孤独摇滚！")
        XCTAssertNil(AnimeTagKnowledgeBase.translateCopyrightTag("original"), "泛用 original 不应生成冗余作品 IP 胶囊")

        // 3. 验证 Camie-v2 联合输出「角色 (.character)」+「作品 IP (.copyright)」+「美学特征 (.vision)」的优先级排序
        let camiePred = WDTaggerPrediction(
            generalScores: ["1girl": 0.99, "solo": 0.96, "white_hair": 0.92, "maid": 0.88, "ocean": 0.62],
            characterHits: [WDTaggerCharacterHit(rawTag: "formidable_(azur_lane)", chineseName: "可畏", confidence: 0.95)],
            copyrightHits: [WDTaggerCharacterHit(rawTag: "azur_lane", chineseName: "碧蓝航线", confidence: 0.97)],
            ratingScores: ["general": 0.98]
        )
        let outcome = ImageAnalyzer.arbitrateStyleAndTags(
            wdPrediction: camiePred,
            nativeSignals: ImageAnalyzer.NativeVisionSignals(),
            colorEntropyLow: false,
            brightness: .light,
            sourcePlatform: .local,
            hintTags: []
        )
        XCTAssertEqual(outcome.style, .anime)
        XCTAssertEqual(outcome.tags[0], WallpaperTagEntry(name: "可畏", source: .character))
        XCTAssertEqual(outcome.tags[1], WallpaperTagEntry(name: "碧蓝航线", source: .copyright))
        XCTAssertTrue(outcome.tags.contains(where: { $0.name == "白发" && $0.source == .vision }))
        XCTAssertTrue(outcome.tags.contains(where: { $0.name == "女仆装" && $0.source == .vision }))

        // 4. 验证 Camie-v2 官方 512x512 ImageNet 均值底色 RGB(124,116,104) 留白与归一化精度
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(
            data: nil,
            width: 200,
            height: 100,
            bitsPerComponent: 8,
            bytesPerRow: 200 * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        ctx.setFillColor(red: 1.0, green: 0.0, blue: 0.0, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: 200, height: 100))
        let cg = ctx.makeImage()!

        let nchw = CamieTaggerService.renderImageNetNormalized512(from: cg)
        XCTAssertNotNil(nchw)
        XCTAssertEqual(nchw?.count, 3 * 512 * 512)
        // 顶部留白区 R=124 -> (124/255 - 0.485) / 0.229 ≈ 0.00556 (接近 ImageNet 零均值)
        if let padR = nchw?.first {
            XCTAssertEqual(padR, (124.0 / 255.0 - 0.485) / 0.229, accuracy: 0.02)
        }
    }

    // MARK: - 15. 120Hz/144Hz 窗口拖拽零跨窗口模糊回读（Zero .behindWindow NSVisualEffectView）视图树断言

    @MainActor
    func testMainWindowZeroBehindWindowBackdropViews() {
        _ = NSApplication.shared
        let coord = AppCoordinator(inMemoryOnly: true)
        let sampleItem = WallpaperItem(
            title: "高刷零回读测试壁纸",
            filePath: "/tmp/zero_backdrop_test.png",
            fileHash: "hash_zero_backdrop",
            pixelWidth: 3840,
            pixelHeight: 2160,
            standardColor: .blue,
            brightness: .dark,
            styleCategory: .nature,
            tags: [WallpaperTagEntry(name: "星空", source: .vision)],
            isAnalyzed: true
        )
        coord.modelContext.insert(sampleItem)
        try? coord.modelContext.save()
        coord.reloadAllDataFromStore()
        coord.selectedWallpaperId = sampleItem.id
        coord.isShowingInspector = true

        // 1. 验证所有语义分层表面色在浅色与深色外观下均为 100% 不透明 (alpha == 1.0)
        let surfaceColors: [NSColor] = [
            AuraWallSurfaceColors.nsCanvasBackground,
            AuraWallSurfaceColors.nsSidebarBackground,
            AuraWallSurfaceColors.nsInspectorBackground,
            AuraWallSurfaceColors.nsToolbarBackground,
            AuraWallSurfaceColors.nsElevatedCardBackground
        ]
        for appearanceName in [NSAppearance.Name.aqua, .darkAqua] {
            if let app = NSAppearance(named: appearanceName) {
                app.performAsCurrentDrawingAppearance {
                    for color in surfaceColors {
                        let resolved = color.usingColorSpace(.sRGB)
                        XCTAssertNotNil(resolved)
                        XCTAssertEqual(resolved?.alphaComponent ?? 0, 1.0, accuracy: 0.0001)
                    }
                }
            }
        }

        // 2. 挂载真实 AppKit 窗口并遍历四大核心页面，断言内容区中 0 个 .behindWindow NSVisualEffectView
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1280, height: 800),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        win.isReleasedWhenClosed = false
        let hosting = NSHostingView(rootView: MainWindowView(coordinator: coord))
        hosting.frame = NSRect(x: 0, y: 0, width: 1280, height: 800)
        win.contentView = hosting

        func countBehindWindowVisualEffects(in root: NSView) -> Int {
            var count = 0
            if let vfx = root as? NSVisualEffectView, vfx.blendingMode == .behindWindow {
                count += 1
            }
            for child in root.subviews {
                count += countBehindWindowVisualEffects(in: child)
            }
            return count
        }

        let sectionsToVerify: [AppCoordinator.SidebarSection] = [
            .allWallpapers,
            .rulesEngine,
            .webCollector,
            .settings
        ]
        for section in sectionsToVerify {
            coord.selectedSection = section
            hosting.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.08))
            hosting.layoutSubtreeIfNeeded()
            XCTAssertEqual(
                countBehindWindowVisualEffects(in: hosting),
                0,
                "主窗口页面 \(section) 内容区不应包含触发跨窗口帧缓冲回读的 .behindWindow NSVisualEffectView"
            )
        }

        XCTAssertEqual(win.backgroundColor, AuraWallSurfaceColors.nsCanvasBackground)
        win.contentView = nil
        win.close()
    }

    // MARK: - 图片标签增删与题材分类变更二次确认防误触闭环测试

    @MainActor
    func testTagAndStyleCategoryMutationConfirmationWorkflow() {
        let coord = AppCoordinator(inMemoryOnly: true)
        let charTag = WallpaperTagEntry(name: "芙莉莲", source: .character)
        let webTag = WallpaperTagEntry(name: "Frieren", source: .web)
        let sample = WallpaperItem(
            title: "葬送的芙莉莲原画",
            filePath: "/tmp/frieren_confirm_test.png",
            fileHash: "hash_confirm_workflow",
            pixelWidth: 3840,
            pixelHeight: 2160,
            standardColor: .white,
            brightness: .light,
            styleCategory: .anime,
            tags: [charTag, webTag],
            isAnalyzed: true,
            sourcePlatform: .pixiv,
            artworkId: "11451499"
        )
        coord.modelContext.insert(sample)
        try? coord.modelContext.save()
        coord.reloadAllDataFromStore()

        // 1. 移除标签：发起请求时尚未真正删除，取消后数据 100% 完好
        coord.requestRemoveTag(charTag, from: sample)
        XCTAssertEqual(sample.tags.count, 2, "未点击确认移除前不得提前删掉标签")
        XCTAssertEqual(coord.pendingMetadataMutation?.isDestructive, true)
        XCTAssertTrue(coord.pendingMetadataMutation?.alertMessage.contains("角色识别标签") == true)

        coord.cancelPendingMetadataMutation()
        XCTAssertNil(coord.pendingMetadataMutation)
        XCTAssertTrue(sample.tags.contains(charTag), "取消二次确认后原标签必须完整保留")

        // 模拟 SwiftUI Alert 先回调 isPresented=false 清空状态、再执行确认按钮传入快照闭包的时序
        coord.requestRemoveTag(charTag, from: sample)
        let capturedRemove = coord.pendingMetadataMutation
        XCTAssertNotNil(capturedRemove)
        coord.cancelPendingMetadataMutation()
        coord.confirmMetadataMutation(capturedRemove)
        XCTAssertFalse(sample.tags.contains(charTag), "确认移除后标签应被删除")
        XCTAssertEqual(sample.tags, [webTag])

        // 2. 添加标签：已存在同名标签（不区分大小写）时直接提示并清空输入信号，不弹多余确认框
        let tokenBeforeDup = coord.manualTagAddedToken
        let dupRequested = coord.requestAddManualTag("  frieren ", to: sample)
        XCTAssertFalse(dupRequested)
        XCTAssertNil(coord.pendingMetadataMutation)
        XCTAssertEqual(coord.manualTagAddedToken, tokenBeforeDup + 1)

        // 添加新标签：取消时保留输入框（token 不递增），确认后写入标签并递增 token 清空输入框
        let tokenBeforeNew = coord.manualTagAddedToken
        let newRequested = coord.requestAddManualTag("治愈花海", to: sample)
        XCTAssertTrue(newRequested)
        XCTAssertFalse(sample.tags.contains(where: { $0.name == "治愈花海" }))
        coord.cancelPendingMetadataMutation()
        XCTAssertEqual(coord.manualTagAddedToken, tokenBeforeNew, "点击取消时不应清空用户已输入的标签文字")
        XCTAssertFalse(sample.tags.contains(where: { $0.name == "治愈花海" }))

        coord.requestAddManualTag("治愈花海", to: sample)
        coord.confirmMetadataMutation()
        XCTAssertEqual(sample.tags.first, WallpaperTagEntry(name: "治愈花海", source: .manual))
        XCTAssertEqual(coord.manualTagAddedToken, tokenBeforeNew + 1)

        // 3. 题材分类变更：取消时保持原题材且递增 revision 重置下拉框，确认后才落盘切换
        coord.selectedSection = .style(.anime)
        let revBeforeStyle = coord.metadataMutationRevision
        coord.requestStyleCategoryChange(to: .nature, for: sample)
        XCTAssertEqual(sample.styleCategory, .anime, "未确认变更前题材分类不得被改写")
        XCTAssertGreaterThan(coord.metadataMutationRevision, revBeforeStyle)
        XCTAssertTrue(coord.pendingMetadataMutation?.alertMessage.contains("移出当前正在浏览") == true)

        let revAfterRequest = coord.metadataMutationRevision
        coord.cancelPendingMetadataMutation()
        XCTAssertEqual(sample.styleCategory, .anime)
        XCTAssertGreaterThan(coord.metadataMutationRevision, revAfterRequest)
        XCTAssertEqual(coord.styleCounts[.anime], 1)

        coord.requestStyleCategoryChange(to: .nature, for: sample)
        coord.confirmMetadataMutation()
        XCTAssertEqual(sample.styleCategory, .nature)
        XCTAssertEqual(coord.styleCounts[.nature], 1)
        XCTAssertNil(coord.styleCounts[.anime])

        // 4. 同步原站标签与全图库重打标均先进入待确认态
        coord.requestSyncSinglePlatformMetadata(for: sample)
        if case .syncPlatformMetadata(let wpId, _, let platform) = coord.pendingMetadataMutation {
            XCTAssertEqual(wpId, sample.id)
            XCTAssertEqual(platform, .pixiv)
        } else {
            XCTFail("应生成同步原站标签的待确认请求")
        }
        coord.cancelPendingMetadataMutation()

        coord.requestReanalyzeEntireLibrary()
        if case .reanalyzeEntireLibrary(let count, _) = coord.pendingMetadataMutation {
            XCTAssertEqual(count, 1)
        } else {
            XCTFail("应生成全图库重打标的待确认请求")
        }
        coord.cancelPendingMetadataMutation()
        XCTAssertNil(coord.pendingMetadataMutation)
    }

    // MARK: - 17. 画廊筛选/排序查询过渡签名与懒加载补位动画窗口期测试

    @MainActor
    func testGalleryFilterTransitionTrackerAndQueryAnimationToken() {
        let coord = AppCoordinator(inMemoryOnly: true)
        let tracker = GalleryFilterTransitionTracker()

        func currentToken() -> GalleryQueryAnimationToken {
            GalleryQueryAnimationToken(
                section: coord.selectedSection,
                filter: coord.galleryFilter,
                sortOrder: coord.sortOrder,
                randomRevision: coord.randomSortRevision,
                cardAspectRatio: coord.galleryCardAspectRatio,
                effectiveMinWidth: coord.effectiveGridCardMinWidth
            )
        }

        // 1. 首次挂载画廊时不触发补位入场动画，确保首屏与离线快照 0 延迟满帧直出
        let initialToken = currentToken()
        tracker.updateIfNeeded(token: initialToken)
        XCTAssertFalse(tracker.shouldAnimateNewCardMount(), "首次加载画廊时不应触发卡片延迟入场动画")

        // 2. 相同查询条件重复求值（如选中某张壁纸或点亮收藏）不开启过渡窗口
        tracker.updateIfNeeded(token: initialToken)
        XCTAssertFalse(tracker.shouldAnimateNewCardMount())

        // 3. 点击明暗度、色系、4K+、尺寸比例、搜索词及随机洗牌均改变查询签名并开启补位过渡窗口
        coord.galleryFilter.brightnessLevels.insert(.dark)
        let darkToken = currentToken()
        XCTAssertNotEqual(initialToken, darkToken)
        tracker.updateIfNeeded(token: darkToken)
        XCTAssertTrue(tracker.shouldAnimateNewCardMount(), "切换明暗度筛选后应开启视口外新卡补位过渡动效窗口")

        // 超过 180ms 过渡窗口期后（日常上下滚动列表懒加载新行），自动恢复零动画直出
        let afterScrollTime = tracker.lastTransitionTimestamp + 0.25
        XCTAssertFalse(tracker.shouldAnimateNewCardMount(now: afterScrollTime), "日常滚轮滑动加载新卡片时应保持零动画直出")

        // 切换 4K+ 筛选
        coord.galleryFilter.minimumResolution = .uhd4K
        let uhdToken = currentToken()
        XCTAssertNotEqual(darkToken, uhdToken)
        tracker.updateIfNeeded(token: uhdToken)
        XCTAssertTrue(tracker.shouldAnimateNewCardMount())

        // 连续点击随机排序洗牌时 randomSortRevision 递增，即使 sortOrder 均为 .random 也必定触发洗牌重排动效
        coord.reshuffleRandomSort()
        let randToken1 = currentToken()
        coord.reshuffleRandomSort()
        let randToken2 = currentToken()
        XCTAssertNotEqual(randToken1, randToken2, "重复点击随机排序时必须递增签名以触发网格洗牌重排动画")
    }

    // MARK: - 18. 左侧三段式导航边栏目录树折叠状态与列表标题消歧测试

    @MainActor
    func testSidebarThreeTierCollapsibleStateAndDisplayTitles() {
        let coord = AppCoordinator(inMemoryOnly: true)
        let folderA = UUID()
        let folderB = UUID()

        // 默认监听目录子树与智能题材分组均处于展开态
        XCTAssertTrue(coord.isSidebarStylesExpanded)
        XCTAssertTrue(coord.isFolderSubtreeExpanded(folderA))
        XCTAssertTrue(coord.isFolderSubtreeExpanded(folderB))

        // 独立折叠单个监听目录的子文件夹树，不影响其他监听目录
        coord.toggleFolderSubtreeExpanded(folderA)
        XCTAssertFalse(coord.isFolderSubtreeExpanded(folderA))
        XCTAssertTrue(coord.isFolderSubtreeExpanded(folderB))

        // 再次点击恢复展开
        coord.toggleFolderSubtreeExpanded(folderA)
        XCTAssertTrue(coord.isFolderSubtreeExpanded(folderA))

        // 智能题材分组折叠与展开切换
        coord.isSidebarStylesExpanded.toggle()
        XCTAssertFalse(coord.isSidebarStylesExpanded)
        coord.isSidebarStylesExpanded.toggle()
        XCTAssertTrue(coord.isSidebarStylesExpanded)

        // 网页采集入库视图标题与网页原图采集工作台清晰消歧
        coord.selectedSection = .recentWeb
        XCTAssertEqual(coord.currentGalleryDisplayTitle, "采集入库图")
    }

    // MARK: - 19. 画廊空格唤起系统原生 Quick Look 焦点守卫、触发约束与方向键连看测试

    @MainActor
    func testSpacebarQuickLookFocusGuardAndNavigation() throws {
        let coord = AppCoordinator(inMemoryOnly: true)
        let ql = QuickLookPreviewCoordinator()
        ql.coordinator = coord

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("aurawall_ql_test_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let img1URL = tempDir.appendingPathComponent("ql_1.png")
        let img2URL = tempDir.appendingPathComponent("ql_2.png")
        try Data("fake_png_bytes_1".utf8).write(to: img1URL)
        try Data("fake_png_bytes_2".utf8).write(to: img2URL)

        let now = Date()
        let wp1 = WallpaperItem(
            title: "星穹铁道流萤",
            filePath: img1URL.path,
            fileHash: "ql_hash_1",
            pixelWidth: 3840,
            pixelHeight: 2160,
            standardColor: .cyan,
            brightness: .light,
            styleCategory: .anime,
            isAnalyzed: true,
            originalTitle: "蛍火の夜",
            authorName: "ASK",
            createdAt: now
        )
        let wp2 = WallpaperItem(
            title: "深海夜幕山脉",
            filePath: img2URL.path,
            fileHash: "ql_hash_2",
            pixelWidth: 3440,
            pixelHeight: 1440,
            standardColor: .blue,
            brightness: .dark,
            styleCategory: .nature,
            isAnalyzed: true,
            createdAt: now.addingTimeInterval(-60)
        )
        coord.modelContext.insert(wp1)
        coord.modelContext.insert(wp2)
        try coord.modelContext.save()
        coord.reloadAllDataFromStore()

        // 验证文件可用性预检与预览项标题组装
        XCTAssertEqual(QuickLookPreviewCoordinator.checkFileAvailability(at: img1URL), .ready)
        XCTAssertEqual(
            QuickLookPreviewCoordinator.checkFileAvailability(at: tempDir.appendingPathComponent("not_exists.png")),
            .missing
        )
        let previewItem1 = WallpaperQuickLookItem(wallpaper: wp1)
        XCTAssertEqual(previewItem1.previewItemURL, img1URL)
        XCTAssertEqual(previewItem1.previewItemTitle, "蛍火の夜 — @ASK (3840 × 2160)")

        // 构建带真实 SwiftUI TextField 的宿主窗口以测试 AppKit Field Editor 焦点拦截
        struct FocusProbeHostView: View {
            @State var query: String = ""
            var body: some View {
                VStack {
                    TextField("搜索标题 / 标签", text: $query)
                    Text("画廊内容区")
                }
                .frame(width: 320, height: 160)
            }
        }

        let hostWin = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 160),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        let hostingView = NSHostingView(rootView: FocusProbeHostView())
        hostWin.contentView = hostingView
        hostingView.layoutSubtreeIfNeeded()

        func findEditableTextField(in root: NSView) -> NSTextField? {
            if let tf = root as? NSTextField, tf.isEditable { return tf }
            for sub in root.subviews {
                if let hit = findEditableTextField(in: sub) { return hit }
            }
            return nil
        }
        let searchField = try XCTUnwrap(findEditableTextField(in: hostingView))

        // 1. 未选中任何壁纸时：即使焦点不在输入框，按空格也不得误触发预览
        coord.selectedWallpaperId = nil
        XCTAssertFalse(QuickLookPreviewCoordinator.isTextInputFocused(in: hostWin))
        XCTAssertFalse(ql.canTriggerSpacebarQuickLook(in: hostWin, panelVisibleOverride: false))

        // 2. 选中某张壁纸且焦点不在输入框时：纯空格可正常触发预览
        coord.selectedWallpaperId = wp1.id
        XCTAssertTrue(ql.canTriggerSpacebarQuickLook(in: hostWin, panelVisibleOverride: false))

        // 排除组合修饰键（如 ⌘+Space / ⌃+Space / ⌥+Space）、长按重复与非空格键
        XCTAssertFalse(ql.canTriggerSpacebarQuickLook(modifierFlags: [.command], in: hostWin, panelVisibleOverride: false))
        XCTAssertFalse(ql.canTriggerSpacebarQuickLook(modifierFlags: [.control], in: hostWin, panelVisibleOverride: false))
        XCTAssertFalse(ql.canTriggerSpacebarQuickLook(modifierFlags: [.option], in: hostWin, panelVisibleOverride: false))
        XCTAssertFalse(ql.canTriggerSpacebarQuickLook(isARepeat: true, in: hostWin, panelVisibleOverride: false))
        XCTAssertFalse(ql.canTriggerSpacebarQuickLook(keyCode: 36, in: hostWin, panelVisibleOverride: false))

        // 3. 焦点进入搜索输入框（Field Editor 激活）时：必须严格放行空格输入，禁止触发预览！
        XCTAssertTrue(hostWin.makeFirstResponder(searchField))
        XCTAssertTrue(QuickLookPreviewCoordinator.isTextInputFocused(in: hostWin), "TextField 聚焦时必须识别到活跃 Field Editor")
        XCTAssertFalse(ql.canTriggerSpacebarQuickLook(in: hostWin, panelVisibleOverride: false), "输入框聚焦时按空格绝不能触发图片预览")
        XCTAssertFalse(ql.canNavigateSelectionWithArrows(keyCode: QuickLookPreviewCoordinator.KeyCode.rightArrow, in: hostWin))

        // 模拟用户在搜索完后用鼠标单击画廊卡片：自动释放输入框光标，恢复空格预览能力
        QuickLookPreviewCoordinator.resignTextInputFocusIfNeeded(in: hostWin)
        XCTAssertFalse(QuickLookPreviewCoordinator.isTextInputFocused(in: hostWin))
        XCTAssertTrue(ql.canTriggerSpacebarQuickLook(in: hostWin, panelVisibleOverride: false))

        // 4. 非画廊分区（设置 / 规则 / 网页采集）、业务弹窗以及非主窗口浮窗（如状态栏面板）守卫
        coord.selectedSection = .settings
        XCTAssertFalse(ql.canTriggerSpacebarQuickLook(in: hostWin, panelVisibleOverride: false))
        coord.selectedSection = .webCollector
        XCTAssertFalse(ql.canTriggerSpacebarQuickLook(in: hostWin, panelVisibleOverride: false))
        coord.selectedSection = .rulesEngine
        XCTAssertFalse(ql.canTriggerSpacebarQuickLook(in: hostWin, panelVisibleOverride: false))
        coord.selectedSection = .allWallpapers
        XCTAssertTrue(ql.canTriggerSpacebarQuickLook(in: hostWin, panelVisibleOverride: false))

        coord.requestAddManualTag("测试弹窗锁", to: wp1)
        XCTAssertFalse(ql.canTriggerSpacebarQuickLook(in: hostWin, panelVisibleOverride: false), "存在二次确认弹窗时禁止响应空格预览")
        coord.cancelPendingMetadataMutation()

        let utilityPanel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 200),
            styleMask: [.nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        XCTAssertFalse(ql.canTriggerSpacebarQuickLook(in: utilityPanel, panelVisibleOverride: false), "状态栏浮窗等非主窗口不得误触发主画廊空格预览")

        // 5. 若当前选中的壁纸被新的筛选条件过滤隐藏（不在当前可见画廊中），不弹出已隐藏图片；但若面板已打开则允许按空格关闭
        coord.galleryFilter.brightnessLevels = [.dark] // wp1 为 light，被排除出当前列表
        XCTAssertNil(coord.activeGallerySelectedWallpaper)
        XCTAssertFalse(ql.canTriggerSpacebarQuickLook(in: hostWin, panelVisibleOverride: false))
        XCTAssertTrue(ql.canTriggerSpacebarQuickLook(in: hostWin, panelVisibleOverride: true))
        coord.galleryFilter = SmartFilterCriteria()

        // 6. 方向键上下张壁纸切换与视口滚动信号递增验证
        coord.sortOrder = .newest // 顺序为 [wp1, wp2]
        coord.selectedWallpaperId = wp1.id
        let initialScrollToken = coord.keyboardScrollTargetToken

        XCTAssertFalse(ql.stepPreviewSelection(by: -1), "位于首张时向前切换应安全停留在首张")
        XCTAssertEqual(coord.selectedWallpaperId, wp1.id)
        XCTAssertEqual(coord.keyboardScrollTargetToken, initialScrollToken)

        XCTAssertTrue(ql.stepPreviewSelection(by: 1), "向后切换应选中下一张可见壁纸")
        XCTAssertEqual(coord.selectedWallpaperId, wp2.id)
        XCTAssertEqual(coord.keyboardScrollTargetToken, initialScrollToken + 1)

        XCTAssertFalse(ql.stepPreviewSelection(by: 1), "位于末张时向后切换应安全停留在末张")
        XCTAssertEqual(coord.selectedWallpaperId, wp2.id)

        XCTAssertTrue(ql.stepPreviewSelection(by: -1), "从末张向前切换应回到上一张")
        XCTAssertEqual(coord.selectedWallpaperId, wp1.id)
        XCTAssertEqual(coord.keyboardScrollTargetToken, initialScrollToken + 2)
    }

    // MARK: - 20. 2.8s 防抖桌面层托底与恢复轮播单次抽图验证

    @MainActor
    func testDebouncedDesktopLayerAndSingleDispatchOnResume() throws {
        XCTAssertGreaterThanOrEqual(WallpaperApplier.systemSyncDebounceSeconds, 2.0, "向 WallpaperAgent 发送请求须维持至少 2 秒防抖以防止系统慢队列积压")

        let coord = AppCoordinator(inMemoryOnly: true)
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("aurawall_single_dispatch_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        var createdItems: [WallpaperItem] = []
        for i in 0..<4 {
            let p = tmpDir.appendingPathComponent("wp_\(i).png")
            try Data([0x89, 0x50, 0x4E, 0x47]).write(to: p)
            let item = WallpaperItem(
                title: "测试单次抽图_\(i)",
                filePath: p.path,
                fileHash: "single_dispatch_hash_\(i)",
                pixelWidth: 3840,
                pixelHeight: 2160,
                styleCategory: .anime,
                isAnalyzed: true
            )
            coord.modelContext.insert(item)
            createdItems.append(item)
        }
        try? coord.modelContext.save()
        coord.reloadAllDataFromStore()

        // 先暂停引擎并采用顺序轮播（sequentialCursor 从 0 开始，每次抽图会使活跃屏幕数前进）
        coord.directRotationShuffle = false
        coord.isEnginePaused = true
        coord.selectedSection = .style(.anime)

        // 点击「轮播此列表」恢复轮播：不应因 isEnginePaused.didSet + switchNextWallpaper 触发双重抽图
        coord.toggleOrStartRotatingCurrentGallery()
        XCTAssertFalse(coord.isEnginePaused)

        let usedCount = createdItems.filter { $0.lastUsedAt != nil }.count
        let screenCount = max(1, coord.environment.screens.count)
        XCTAssertLessThanOrEqual(usedCount, screenCount, "单次点击开启列表轮播最多只应为每块屏幕抽取 1 张壁纸，不得双重抽图")

        // 验证释放桌面接管层并恢复系统原生壁纸
        coord.releaseDesktopOverlayToSystem()
        XCTAssertTrue(coord.isEnginePaused)
        XCTAssertFalse(WallpaperApplier.shared.hasActiveDesktopOverlays)
    }

    // MARK: - 21. 三级重复图片检测、多 P 防误伤、无损元数据融合与外部目录防重扫忽略表测试

    @MainActor
    func testDuplicateDetectionMultiLevelAndLosslessMerge() async throws {
        // 1. 多 P 作品页码提取纯函数验证
        XCTAssertEqual(DuplicateDetectionService.extractArtworkPageIndex(filename: "70695030_p0.png"), 0)
        XCTAssertEqual(DuplicateDetectionService.extractArtworkPageIndex(filename: "[2527]【C91】新刊-60514264_p2.jpg"), 2)
        XCTAssertEqual(
            DuplicateDetectionService.extractArtworkPageIndex(
                filename: "local_raw.png",
                originalImageUrl: "https://i.pximg.net/img-original/img/2026/01/01/00/00/00/98765432_p3.png"
            ),
            3
        )
        XCTAssertNil(DuplicateDetectionService.extractArtworkPageIndex(filename: "wallhaven-5779j8.png"))

        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("aurawall_dup_merge_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        /// 生成具有丰富非对称几何图案的测试图像（支持输出真无损 PNG 或有损 JPG）
        func renderPatternImage(
            width: Int,
            height: Int,
            variantSeed: Int,
            asPNG: Bool,
            to url: URL
        ) throws {
            let cs = CGColorSpace(name: CGColorSpace.sRGB)!
            let ctx = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: cs,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )!
            let w = CGFloat(width)
            let h = CGFloat(height)

            // 绘制背景渐变
            let bgColors = [
                CGColor(srgbRed: 0.08, green: 0.14, blue: 0.34, alpha: 1.0),
                CGColor(srgbRed: 0.85, green: 0.42, blue: 0.28, alpha: 1.0)
            ] as CFArray
            let grad = CGGradient(colorsSpace: cs, colors: bgColors, locations: [0.0, 1.0])!
            ctx.drawLinearGradient(grad, start: .zero, end: CGPoint(x: w, y: h), options: [])

            // 根据 variantSeed 绘制截然不同的非对称主体色块（确保不同 variantSeed 的 dHash 明显不同，同 seed 不同尺寸/格式高度一致）
            for idx in 0..<6 {
                let fx = CGFloat(((idx * 37 + variantSeed * 191) % 77) + 8) / 100.0
                let fy = CGFloat(((idx * 53 + variantSeed * 239) % 71) + 10) / 100.0
                let rw = w * CGFloat(0.11 + Double((idx + variantSeed) % 4) * 0.045)
                let rh = h * CGFloat(0.14 + Double((idx * 2 + variantSeed) % 3) * 0.06)
                ctx.setFillColor(CGColor(
                    srgbRed: CGFloat((idx * 67 + variantSeed * 83) % 255) / 255.0,
                    green: CGFloat((idx * 113 + variantSeed * 41) % 255) / 255.0,
                    blue: CGFloat((idx * 179 + variantSeed * 127) % 255) / 255.0,
                    alpha: 0.92
                ))
                if (idx + variantSeed) % 2 == 0 {
                    ctx.fill(CGRect(x: w * fx - rw * 0.5, y: h * fy - rh * 0.5, width: rw, height: rh))
                } else {
                    ctx.fillEllipse(in: CGRect(x: w * fx - rw * 0.5, y: h * fy - rh * 0.5, width: rw, height: rh))
                }
            }

            let cg = try XCTUnwrap(ctx.makeImage())
            let rep = NSBitmapImageRep(cgImage: cg)
            let data: Data
            if asPNG {
                data = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
            } else {
                data = try XCTUnwrap(rep.representation(using: .jpeg, properties: [.compressionFactor: 0.75]))
            }
            try data.write(to: url)
        }

        let coord = AppCoordinator(inMemoryOnly: true)
        let extFolderDir = tmpDir.appendingPathComponent("WatchedExternal", isDirectory: true)
        try FileManager.default.createDirectory(at: extFolderDir, withIntermediateDirectories: true)
        let folderItem = SourceFolderItem(displayName: "外部精选目录", folderPath: extFolderDir.standardizedFileURL.path)
        coord.modelContext.insert(folderItem)

        // -------------------------------------------------------------------------
        // 场景 A：L1 跨混合存储的 100% 相同文件（托管库 SHA-256 vs 外部目录路径指纹）
        // -------------------------------------------------------------------------
        let exactExtURL = extFolderDir.appendingPathComponent("exact_scene.png")
        let exactManagedURL = tmpDir.appendingPathComponent("managed_exact_scene.png")
        try renderPatternImage(width: 1920, height: 1080, variantSeed: 1, asPNG: true, to: exactExtURL)
        try FileManager.default.copyItem(at: exactExtURL, to: exactManagedURL)

        let extFp = try XCTUnwrap(StorageService.shared.computeExternalReferenceFingerprint(for: exactExtURL))
        let manHash = try StorageService.shared.computeFastFileHash(for: exactManagedURL)
        XCTAssertNotEqual(extFp.fingerprint, manHash.hash, "外部引用指纹与托管内容指纹本就不等，需靠 L1 字节分桶揪出")

        let wpExactExternal = WallpaperItem(
            title: "exact_scene",
            filePath: exactExtURL.path,
            fileHash: extFp.fingerprint,
            fileSizeBytes: extFp.fileSize,
            storageType: .external,
            pixelWidth: 1920,
            pixelHeight: 1080,
            tags: [WallpaperTagEntry(name: "外部子目录标", source: .folder)],
            sourceFolderId: folderItem.id
        )
        let wpExactManaged = WallpaperItem(
            title: "managed_exact_scene",
            filePath: exactManagedURL.path,
            fileHash: manHash.hash,
            fileSizeBytes: manHash.fileSize,
            storageType: .managed,
            pixelWidth: 1920,
            pixelHeight: 1080,
            tags: [WallpaperTagEntry(name: "托管手动标", source: .manual)]
        )
        coord.modelContext.insert(wpExactExternal)
        coord.modelContext.insert(wpExactManaged)

        // -------------------------------------------------------------------------
        // 场景 B：L3 跨分辨率 + 跨无损/有损格式（2560x1440 无名无损 PNG vs 1280x720 带完整 Pixiv 元数据的有损 JPG）
        // -------------------------------------------------------------------------
        let hdRawPNGURL = tmpDir.appendingPathComponent("IMG_RAW_2K.png")
        let lowMetaJPGURL = tmpDir.appendingPathComponent("88112233_p0_small.jpg")
        try renderPatternImage(width: 2560, height: 1440, variantSeed: 2, asPNG: true, to: hdRawPNGURL)
        try renderPatternImage(width: 1280, height: 720, variantSeed: 2, asPNG: false, to: lowMetaJPGURL)

        let hdHash = try StorageService.shared.computeFastFileHash(for: hdRawPNGURL)
        let lowHash = try StorageService.shared.computeFastFileHash(for: lowMetaJPGURL)

        let wpHDRaw = WallpaperItem(
            title: "IMG_RAW_2K",
            filePath: hdRawPNGURL.path,
            fileHash: hdHash.hash,
            fileSizeBytes: hdHash.fileSize,
            storageType: .managed,
            pixelWidth: 2560,
            pixelHeight: 1440,
            styleCategory: .other,
            tags: [WallpaperTagEntry(name: "超清纹理", source: .vision)],
            isFavorite: false,
            sourcePlatform: .local
        )
        let wpLowWithMeta = WallpaperItem(
            title: "88112233_p0_small",
            filePath: lowMetaJPGURL.path,
            fileHash: lowHash.hash,
            fileSizeBytes: lowHash.fileSize,
            storageType: .managed,
            pixelWidth: 1280,
            pixelHeight: 720,
            styleCategory: .anime,
            tags: [
                WallpaperTagEntry(name: "流萤", source: .character),
                WallpaperTagEntry(name: "崩坏：星穹铁道", source: .copyright),
                WallpaperTagEntry(name: "神仙光影", source: .manual)
            ],
            isFavorite: true,
            sourcePlatform: .pixiv,
            sourcePageUrl: "https://www.pixiv.net/artworks/88112233",
            originalImageUrl: "https://i.pximg.net/img-original/88112233_p0.png",
            originalTitle: "蛍火の約束",
            authorName: "知名画师",
            artworkId: "88112233",
            metadataFetched: true
        )
        coord.modelContext.insert(wpHDRaw)
        coord.modelContext.insert(wpLowWithMeta)

        // -------------------------------------------------------------------------
        // 场景 C：同一 Pixiv ArtworkID 的多 P 不同分镜页 (_p0 vs _p1) -> 绝不能误合并！
        // -------------------------------------------------------------------------
        let multiP0URL = tmpDir.appendingPathComponent("55667788_p0.png")
        let multiP1URL = tmpDir.appendingPathComponent("55667788_p1.png")
        try renderPatternImage(width: 1600, height: 1200, variantSeed: 3, asPNG: true, to: multiP0URL)
        try renderPatternImage(width: 1600, height: 1200, variantSeed: 9, asPNG: true, to: multiP1URL)
        let p0Hash = try StorageService.shared.computeFastFileHash(for: multiP0URL)
        let p1Hash = try StorageService.shared.computeFastFileHash(for: multiP1URL)

        let wpMultiP0 = WallpaperItem(
            title: "55667788_p0",
            filePath: multiP0URL.path,
            fileHash: p0Hash.hash,
            fileSizeBytes: p0Hash.fileSize,
            storageType: .managed,
            pixelWidth: 1600,
            pixelHeight: 1200,
            sourcePlatform: .pixiv,
            artworkId: "55667788"
        )
        let wpMultiP1 = WallpaperItem(
            title: "55667788_p1",
            filePath: multiP1URL.path,
            fileHash: p1Hash.hash,
            fileSizeBytes: p1Hash.fileSize,
            storageType: .managed,
            pixelWidth: 1600,
            pixelHeight: 1200,
            sourcePlatform: .pixiv,
            artworkId: "55667788"
        )
        coord.modelContext.insert(wpMultiP0)
        coord.modelContext.insert(wpMultiP1)

        // 挂载相册与单图调度规则指向将被淘汰的低清副图 wpLowWithMeta，验证合并后无缝重定向
        let album = AlbumItem(name: "年度至臻壁纸", wallpaperIds: [wpLowWithMeta.id, wpMultiP0.id])
        let singleRule = ScheduleRuleItem(name: "锁屏主打单图", priority: 0, targetType: .singleWallpaper, targetWallpaperId: wpLowWithMeta.id)
        coord.modelContext.insert(album)
        coord.modelContext.insert(singleRule)

        try coord.modelContext.save()
        coord.reloadAllDataFromStore()

        // 执行默认智能推荐扫描
        coord.duplicateStoragePreference = .preferExternal
        let detectedGroups = await coord.performDuplicateScan()

        // 断言：精准检出 2 组重复（场景 A + 场景 B），多 P 不同页（场景 C）0 误伤！
        XCTAssertEqual(detectedGroups.count, 2, "应精准识别出 L1 完全相同组与 L3 高低清组，且排除同一作品的不同多 P 页")
        XCTAssertFalse(
            detectedGroups.contains(where: { g in g.members.contains(where: { $0.wallpaperId == wpMultiP0.id || $0.wallpaperId == wpMultiP1.id }) }),
            "同一 Pixiv 作品的 _p0 与 _p1 不同画面绝不可误判为重复"
        )

        // 验证场景 A 的同画质存储偏好动态切换（默认留外部目录 -> 切换后零 IO 即时改推托管库 -> 切回外部目录）
        let exactGroup = try XCTUnwrap(detectedGroups.first(where: { $0.matchKind == .exactContent }))
        XCTAssertEqual(exactGroup.recommendedMasterId, wpExactExternal.id, "默认应优先推荐保留外部监听目录原位引用")

        coord.duplicateStoragePreference = .preferManaged
        let refreshedExact = try XCTUnwrap(coord.duplicateGroups.first(where: { $0.id == exactGroup.id }))
        XCTAssertEqual(refreshedExact.recommendedMasterId, wpExactManaged.id, "切换为优先保留托管库后应即时刷新推荐主图")

        // 测试保留外部原文件的忽略表机制：当保留托管库并淘汰外部目录副本但策略为 keepExternalFiles 时，外部原文件不动且记入防复活忽略表
        coord.duplicateDisposalPolicy = .keepExternalFiles
        let exactOutcome = try XCTUnwrap(coord.mergeDuplicateGroup(refreshedExact))
        XCTAssertEqual(exactOutcome.removedCopyCount, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: exactExtURL.path), "keepExternalFiles 策略下不得删除外部监听目录原文件")
        XCTAssertTrue(coord.mergedIgnoredExternalRecords.contains(exactExtURL.standardizedFileURL.path), "必须记入外部忽略表以防 FSEvents 重扫复活")
        XCTAssertTrue(wpExactManaged.tags.contains(where: { $0.name == "外部子目录标" }), "保留的托管主图必须继承淘汰外部副本的目录标签")

        // 验证场景 B 的高低清择优 + 全量元数据/收藏/相册/规则无损合并
        coord.duplicateDisposalPolicy = .moveToTrash
        let perceptualGroup = try XCTUnwrap(coord.duplicateGroups.first(where: {
            $0.members.contains(where: { m in m.wallpaperId == wpHDRaw.id })
        }))
        XCTAssertEqual(perceptualGroup.recommendedMasterId, wpHDRaw.id, "2560x1440 真无损 PNG 必须自动击败 1280x720 有损 JPG 成为推荐保留主图")

        // 测试白名单忽略与重置恢复
        coord.ignoreDuplicateGroup(perceptualGroup)
        XCTAssertTrue(coord.duplicateGroups.isEmpty)
        let afterIgnoreScan = await coord.performDuplicateScan()
        XCTAssertTrue(afterIgnoreScan.isEmpty, "加入忽略白名单后的组合再次扫描必须跳过")

        coord.resetIgnoredDuplicatePairs()
        let restoredGroups = await coord.performDuplicateScan()
        let targetPerceptualGroup = try XCTUnwrap(restoredGroups.first)

        // 执行无损合并
        let mergeOutcome = try XCTUnwrap(coord.mergeDuplicateGroup(targetPerceptualGroup))
        XCTAssertEqual(mergeOutcome.mergedGroupCount, 1)
        XCTAssertEqual(mergeOutcome.removedCopyCount, 1)

        // 核心无损资产继承逐项核验
        XCTAssertTrue(wpHDRaw.isFavorite, "高清主图应继承低清副图的收藏状态")
        XCTAssertEqual(wpHDRaw.authorName, "知名画师", "高清散图应自动回填低清副图的原站画师名")
        XCTAssertEqual(wpHDRaw.originalTitle, "蛍火の約束", "高清散图应自动回填原站原始标题")
        XCTAssertEqual(wpHDRaw.artworkId, "88112233", "高清散图应自动回填 Pixiv 作品 ID")
        XCTAssertEqual(wpHDRaw.sourcePlatform, .pixiv, "高清散图应升级平台标识为 Pixiv")
        XCTAssertEqual(wpHDRaw.styleCategory, .anime, "原为 .other 的主图应继承有效题材分类 .anime")
        let mergedTagNames = Set(wpHDRaw.tags.map(\.name))
        XCTAssertTrue(mergedTagNames.isSuperset(of: ["超清纹理", "流萤", "崩坏：星穹铁道", "神仙光影"]))

        // 相册与自动化规则重定向核验
        XCTAssertEqual(album.wallpaperIds, [wpHDRaw.id, wpMultiP0.id], "相册引用应原地无缝重定向至保留的高清主图且保持顺序")
        XCTAssertEqual(singleRule.targetWallpaperId, wpHDRaw.id, "单图规则目标应无缝重定向至保留的高清主图")

        // 画廊 ⌘ 多选桥接与手动合并弹窗生成核验
        coord.selectedSection = .allWallpapers
        coord.selectedWallpaperId = wpMultiP0.id
        coord.toggleMultiSelectWallpaper(wpMultiP1)
        XCTAssertEqual(coord.multiSelectedWallpaperIds, Set([wpMultiP0.id, wpMultiP1.id]), "单选图 A 后按 ⌘ 点击图 B 应将两者一并纳入多选篮")
        coord.presentManualMergeForMultiSelection()
        XCTAssertEqual(coord.manualMergeSheetGroup?.matchKind, .manualSelection)
        XCTAssertEqual(coord.manualMergeSheetGroup?.members.count, 2)
    }

    // MARK: - 17. 崩溃闪退回归测试（空结果集 Range 越界、畸形 HTTP 包、实体删除悬垂引用与队列释放防死锁）

    @MainActor
    func testCrashRegressionEmptyGalleryAndBoundarySafeguards() throws {
        let coord = AppCoordinator(inMemoryOnly: true)

        // 1. 复现并验证空图库下全部侧边栏分区 + 全部排序模式（尤其是默认 .newest）绝不触发 1..<0 Range 崩溃
        let emptyAlbum = AlbumItem(name: "空测试相册")
        coord.modelContext.insert(emptyAlbum)
        try coord.modelContext.save()
        coord.reloadAllDataFromStore()

        let testSections: [AppCoordinator.SidebarSection] = [
            .allWallpapers,
            .favorites,
            .recentWeb,
            .activeOnDesktop,
            .blocked,
            .style(.anime),
            .album(emptyAlbum.id),
            .folder(UUID()),
            .folderSubgroup(UUID(), "空子目录")
        ]

        for section in testSections {
            coord.selectedSection = section
            for order in AppCoordinator.SortOrder.allCases {
                coord.sortOrder = order
                XCTAssertTrue(coord.filteredWallpapers.isEmpty)
            }
        }

        // 真实挂载 NSHostingView 触发布局管线（复刻崩溃栈 FilterToolbarView + WallpaperGridView 渲染空结果集）
        coord.selectedSection = .allWallpapers
        coord.sortOrder = .newest
        let hostView = NSHostingView(rootView: MainWindowView(coordinator: coord))
        hostView.frame = NSRect(x: 0, y: 0, width: 1280, height: 760)
        hostView.layoutSubtreeIfNeeded()

        // 2. 从 1 张壁纸筛选为空集，以及删除最后 1 张壁纸退化为 0 张时的动态重算安全性
        let folder = SourceFolderItem(displayName: "测试目录", folderPath: "/tmp/aurawall_crash_reg_folder")
        coord.modelContext.insert(folder)
        let wp = WallpaperItem(
            title: "单图边界测试",
            filePath: "/tmp/aurawall_crash_reg_folder/sub/single.png",
            fileHash: "hash_crash_reg_single",
            storageType: .external,
            tags: [WallpaperTagEntry(name: "sub", source: .folder)],
            sourceFolderId: folder.id
        )
        coord.modelContext.insert(wp)
        let rule = ScheduleRuleItem(
            name: "关联单图规则",
            priority: 0,
            targetType: .singleWallpaper,
            targetWallpaperId: wp.id,
            excludedWallpaperIds: [wp.id]
        )
        coord.modelContext.insert(rule)
        emptyAlbum.wallpaperIds = [wp.id]
        try coord.modelContext.save()
        coord.reloadAllDataFromStore()

        XCTAssertEqual(coord.filteredWallpapers.count, 1)
        coord.galleryFilter.searchKeyword = "__unmatched_keyword_xyz__"
        XCTAssertTrue(coord.filteredWallpapers.isEmpty, "无匹配搜索词过滤为空集时 .newest 不得触发 Range 崩溃")
        hostView.layoutSubtreeIfNeeded()
        coord.galleryFilter = SmartFilterCriteria()

        // 3. 验证处于 .folderSubgroup 且挂载了选中态 / 搜原图弹窗 / 待确认弹窗时解绑目录的完整引用清理
        coord.selectedSection = .folderSubgroup(folder.id, "sub")
        coord.collapsedSidebarFolderIds.insert(folder.id)
        coord.selectedWallpaperId = wp.id
        coord.multiSelectedWallpaperIds = [wp.id]
        coord.searchingOriginalWallpaper = wp
        coord.requestAddManualTag("新标签", to: wp)
        XCTAssertNotNil(coord.pendingMetadataMutation)

        coord.removeWatchedFolder(folder, removeIndexedWallpapers: true)

        XCTAssertEqual(coord.selectedSection, .allWallpapers, "解绑父目录时若处于其子文件夹视图，应自动回退至全部壁纸")
        XCTAssertFalse(coord.collapsedSidebarFolderIds.contains(folder.id))
        XCTAssertNil(coord.selectedWallpaperId, "已删除壁纸的选中 ID 应被自动清空")
        XCTAssertTrue(coord.multiSelectedWallpaperIds.isEmpty)
        XCTAssertNil(coord.searchingOriginalWallpaper, "已删除壁纸关联的搜原图弹窗引用应被立即释放，防止 SwiftData detached fault")
        XCTAssertNil(coord.pendingMetadataMutation, "已删除壁纸关联的待确认变更弹窗应自动取消")
        XCTAssertTrue(emptyAlbum.wallpaperIds.isEmpty, "固定相册中残留的已删除壁纸 ID 应被自动剔除")
        XCTAssertNil(rule.targetWallpaperId, "指向已删除壁纸的单图规则目标应被安全置空")
        XCTAssertTrue(rule.excludedWallpaperIds.isEmpty)
        XCTAssertTrue(coord.filteredWallpapers.isEmpty)
        hostView.layoutSubtreeIfNeeded()

        // 4. 验证空成员与单成员 DuplicateGroup 调用 ignoreDuplicateGroup 不触发 0..<(-1) 崩溃
        let emptyDupGroup = DuplicateGroup(
            id: "empty_group",
            matchKind: .exactContent,
            similarityPercent: 100,
            members: [],
            recommendedMasterId: UUID()
        )
        coord.ignoreDuplicateGroup(emptyDupGroup)

        // 5. 验证 LocalCollectorServer.parseHTTPRequest 对负数、非法与超限 Content-Length 的防御
        let negativeLenReq = Data("POST /api/v1/collect HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: -12\r\n\r\n{}".utf8)
        if case .malformed = LocalCollectorServer.parseHTTPRequest(from: negativeLenReq) {
            // 预期命中 malformed，绝不触发 subdata Range 崩溃
        } else {
            XCTFail("负数 Content-Length 必须被判定为 malformed")
        }

        let nonNumericLenReq = Data("POST /api/v1/collect HTTP/1.1\r\nContent-Length: invalid\r\n\r\n{}".utf8)
        if case .malformed = LocalCollectorServer.parseHTTPRequest(from: nonNumericLenReq) {
            // 预期命中 malformed
        } else {
            XCTFail("非数字 Content-Length 必须被判定为 malformed")
        }

        let oversizedLenReq = Data("POST /api/v1/collect HTTP/1.1\r\nContent-Length: 99999999\r\n\r\n{}".utf8)
        XCTAssertEqual(LocalCollectorServer.parseHTTPRequest(from: oversizedLenReq), .payloadTooLarge)

        let partialReq = Data("POST /api/v1/collect HTTP/1.1\r\nContent-Length: 20\r\n\r\n{\"a\":1}".utf8)
        XCTAssertEqual(LocalCollectorServer.parseHTTPRequest(from: partialReq), .incomplete)

        let validBody = #"{"imageUrl":"https://example.com/a.png"}"#
        let validReq = Data("POST /api/v1/collect HTTP/1.1\r\nContent-Length: \(validBody.utf8.count)\r\n\r\n\(validBody)".utf8)
        XCTAssertEqual(
            LocalCollectorServer.parseHTTPRequest(from: validReq),
            .complete(method: "POST", path: "/api/v1/collect", body: Data(validBody.utf8))
        )

        // 6. 验证 RuleEngine.pickNextWallpaper 在 sequentialCursor == Int.min 时不发生 abs(Int.min) 溢出
        let sampleA = WallpaperItem(title: "A", filePath: "/tmp/a.jpg", fileHash: "ha", createdAt: Date(timeIntervalSince1970: 100))
        let sampleB = WallpaperItem(title: "B", filePath: "/tmp/b.jpg", fileHash: "hb", createdAt: Date(timeIntervalSince1970: 200))
        var extremeCursor = Int.min
        let picked = RuleEngine.pickNextWallpaper(
            from: [sampleA, sampleB],
            currentWallpaperId: nil,
            shuffle: false,
            sequentialCursor: &extremeCursor
        )
        XCTAssertNotNil(picked)

        // 7. 验证 characterConfidenceThreshold 与 SettingsView Slider 值域 (0.35...0.75) 严格钳制一致
        coord.characterConfidenceThreshold = 0.12
        XCTAssertEqual(coord.characterConfidenceThreshold, 0.35, accuracy: 0.0001)
        coord.characterConfidenceThreshold = 0.92
        XCTAssertEqual(coord.characterConfidenceThreshold, 0.75, accuracy: 0.0001)

        // 8. 验证 FolderMonitor 启动、停止与析构无串行队列死锁
        let tempWatchDir = FileManager.default.temporaryDirectory.appendingPathComponent("aurawall_fm_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempWatchDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempWatchDir) }

        var monitor: FolderMonitor? = FolderMonitor { _ in }
        monitor?.updateWatchedFolders([tempWatchDir.path])
        monitor?.stopMonitoring()
        monitor = nil
    }

    func testBrowserExtensionAccessibleDirectoryResolutionAndExport() throws {
        let fm = FileManager.default
        let sandbox = fm.temporaryDirectory.appendingPathComponent("aurawall_ext_test_\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: sandbox, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: sandbox) }

        // 1. 验证 .app 封闭应用包内部路径识别
        let bundledExt = sandbox.appendingPathComponent("Apps/AuraWall.app/Contents/Resources/BrowserExtension", isDirectory: true)
        let normalExt = sandbox.appendingPathComponent("Workspace/BrowserExtension", isDirectory: true)
        XCTAssertTrue(StorageService.isInsideApplicationBundle(bundledExt))
        XCTAssertFalse(StorageService.isInsideApplicationBundle(normalExt))

        // 2. 开发工作区场景（如 Workspace/build/AuraWall.app，外层存在真实源码目录）：必须跳过包内路径，直接返回包外源码目录
        let workspaceApp = sandbox.appendingPathComponent("Workspace/build/AuraWall.app", isDirectory: true)
        let workspaceBundledRes = workspaceApp.appendingPathComponent("Contents/Resources", isDirectory: true)
        let workspaceBundledExt = workspaceBundledRes.appendingPathComponent("BrowserExtension", isDirectory: true)
        try fm.createDirectory(at: workspaceBundledExt, withIntermediateDirectories: true)
        try fm.createDirectory(at: normalExt, withIntermediateDirectories: true)
        try Data(#"{"manifest_version":3,"version":"1.0.0"}"#.utf8).write(to: workspaceBundledExt.appendingPathComponent("manifest.json"))
        try Data(#"{"manifest_version":3,"version":"1.1.0"}"#.utf8).write(to: normalExt.appendingPathComponent("manifest.json"))

        let exportDest = sandbox.appendingPathComponent("Exported/BrowserExtension", isDirectory: true)
        let resolvedWorkspace = StorageService.shared.prepareAccessibleBrowserExtensionDirectory(
            bundleURL: workspaceApp,
            resourceURL: workspaceBundledRes,
            currentDirectoryPath: "/nonexistent_cwd",
            exportDestination: exportDest
        )
        XCTAssertEqual(resolvedWorkspace?.standardizedFileURL, normalExt.standardizedFileURL)
        XCTAssertFalse(StorageService.isInsideApplicationBundle(resolvedWorkspace!))

        // 3. 独立安装的 /Applications/AuraWall.app 场景（外层无源码目录）：自动导出至包外目录并保留浏览器生成的 _metadata
        let standaloneApp = sandbox.appendingPathComponent("IsolatedApps/AuraWall.app", isDirectory: true)
        let standaloneRes = standaloneApp.appendingPathComponent("Contents/Resources", isDirectory: true)
        let standaloneBundledExt = standaloneRes.appendingPathComponent("BrowserExtension", isDirectory: true)
        try fm.createDirectory(at: standaloneBundledExt.appendingPathComponent("icons"), withIntermediateDirectories: true)
        try Data(#"{"manifest_version":3,"version":"1.1.0"}"#.utf8).write(to: standaloneBundledExt.appendingPathComponent("manifest.json"))
        try Data("// background v1.1".utf8).write(to: standaloneBundledExt.appendingPathComponent("background.js"))
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: standaloneBundledExt.appendingPathComponent("icons/icon16.png"))

        // 预置模拟 Chrome 已生成的 _metadata 与待清理的旧废弃文件
        try fm.createDirectory(at: exportDest.appendingPathComponent("_metadata"), withIntermediateDirectories: true)
        try Data("verified".utf8).write(to: exportDest.appendingPathComponent("_metadata/computed_hashes.json"))
        try Data("obsolete".utf8).write(to: exportDest.appendingPathComponent("legacy_unused.js"))

        let resolvedStandalone = StorageService.shared.prepareAccessibleBrowserExtensionDirectory(
            bundleURL: standaloneApp,
            resourceURL: standaloneRes,
            currentDirectoryPath: "/nonexistent_cwd",
            exportDestination: exportDest
        )
        XCTAssertEqual(resolvedStandalone?.standardizedFileURL, exportDest.standardizedFileURL)
        XCTAssertFalse(StorageService.isInsideApplicationBundle(resolvedStandalone!))
        XCTAssertTrue(fm.fileExists(atPath: exportDest.appendingPathComponent("manifest.json").path))
        XCTAssertTrue(fm.fileExists(atPath: exportDest.appendingPathComponent("background.js").path))
        XCTAssertTrue(fm.fileExists(atPath: exportDest.appendingPathComponent("icons/icon16.png").path))
        XCTAssertTrue(fm.fileExists(atPath: exportDest.appendingPathComponent("_metadata/computed_hashes.json").path), "必须保留浏览器生成的 _metadata 目录")
        XCTAssertFalse(fm.fileExists(atPath: exportDest.appendingPathComponent("legacy_unused.js").path), "应自动清理包内已移除的旧文件")
    }

    // MARK: - 19. 多平台画师/作者原站主页路由解析、旧缓存兼容与合并继承测试

    @MainActor
    func testMultiPlatformAuthorWorksRoutingAndInheritance() throws {
        // 1. Pixiv：具备精确数字 UID 时直达 /users/<uid>；仅具备昵称时降级至官方搜用户页；仅具备 artworkId 时允许点击即时补拉
        let pixivExact = PlatformMetadataFetcher.resolveAuthorWorksDestination(
            platform: .pixiv,
            authorName: "Mika Pikazo",
            authorId: "1039353",
            artworkId: "94115694",
            sourcePageUrl: "https://www.pixiv.net/artworks/94115694"
        )
        XCTAssertEqual(pixivExact?.siteDisplayName, "Pixiv")
        XCTAssertEqual(pixivExact?.url.absoluteString, "https://www.pixiv.net/users/1039353")
        XCTAssertEqual(pixivExact?.isExactProfile, true)

        let pixivFallback = PlatformMetadataFetcher.resolveAuthorWorksDestination(
            platform: .pixiv,
            authorName: "藤原あき",
            authorId: nil,
            artworkId: "108452310"
        )
        XCTAssertEqual(pixivFallback?.siteDisplayName, "Pixiv")
        XCTAssertEqual(pixivFallback?.isExactProfile, false)
        XCTAssertTrue(pixivFallback?.url.absoluteString.hasPrefix("https://www.pixiv.net/search_user.php?s_mode=s_usr&nick=") == true)

        XCTAssertTrue(
            PlatformMetadataFetcher.canResolveOrFetchAuthorWorks(
                platform: .pixiv,
                authorName: nil,
                authorId: nil,
                artworkId: "94115694"
            ),
            "尚未拉取作者名但已知 Pixiv 作品 ID 的壁纸应允许触发即时反查并跳转作者主页"
        )

        // 2. Wallhaven 上传者全部壁纸页
        let whDest = PlatformMetadataFetcher.resolveAuthorWorksDestination(
            platform: .wallhaven,
            authorName: "DigitalArtPro",
            authorId: "DigitalArtPro",
            artworkId: "zyxv12"
        )
        XCTAssertEqual(whDest?.siteDisplayName, "Wallhaven")
        XCTAssertEqual(whDest?.url.absoluteString, "https://wallhaven.cc/user/DigitalArtPro/uploads")
        XCTAssertEqual(whDest?.isExactProfile, true)

        // 3. Danbooru 画师 Tag 作品聚合页（优先使用原始下划线 tag；若无则自动将首画师名转小写下划线）
        let danbooruRawTagDest = PlatformMetadataFetcher.resolveAuthorWorksDestination(
            platform: .web,
            authorName: "mika pikazo",
            authorId: "mika_pikazo",
            sourcePageUrl: "https://danbooru.donmai.us/posts/7654321"
        )
        XCTAssertEqual(danbooruRawTagDest?.siteDisplayName, "Danbooru")
        XCTAssertEqual(danbooruRawTagDest?.url.absoluteString, "https://danbooru.donmai.us/posts?tags=mika_pikazo")

        let danbooruMultiNameDest = PlatformMetadataFetcher.resolveAuthorWorksDestination(
            platform: .web,
            authorName: "Ask, WLOP",
            authorId: "1980643", // 即使混入纯数字也不误当作 Danbooru tag
            sourcePageUrl: "https://danbooru.donmai.us/posts/7654322"
        )
        XCTAssertEqual(danbooruMultiNameDest?.url.absoluteString, "https://danbooru.donmai.us/posts?tags=ask")

        // 4. Yande.re / Konachan 上传者页与上游 Pixiv 穿透优先直达
        let yandeDest = PlatformMetadataFetcher.resolveAuthorWorksDestination(
            platform: .konachan,
            authorName: "sakura_uploader",
            sourcePageUrl: "https://yande.re/post/show/112233"
        )
        XCTAssertEqual(yandeDest?.siteDisplayName, "Yande.re")
        XCTAssertEqual(yandeDest?.url.absoluteString, "https://yande.re/post?tags=user:sakura_uploader")

        let moeUpstreamPixivDest = PlatformMetadataFetcher.resolveAuthorWorksDestination(
            platform: .konachan,
            authorName: "原画师",
            authorId: "445566",
            sourcePageUrl: "https://www.pixiv.net/artworks/99887766"
        )
        XCTAssertEqual(moeUpstreamPixivDest?.siteDisplayName, "Pixiv")
        XCTAssertEqual(moeUpstreamPixivDest?.url.absoluteString, "https://www.pixiv.net/users/445566")

        // 5. Unsplash、X(Twitter)、Gelbooru、e-shuushuu 与纯本地无来源防误判
        let unsplashHandleDest = PlatformMetadataFetcher.resolveAuthorWorksDestination(
            platform: .unsplash,
            authorName: "neom",
            sourcePageUrl: "https://unsplash.com/photos/abc"
        )
        XCTAssertEqual(unsplashHandleDest?.url.absoluteString, "https://unsplash.com/@neom")

        let xMediaDest = PlatformMetadataFetcher.resolveAuthorWorksDestination(
            platform: .web,
            authorName: "Torino",
            sourcePageUrl: "https://x.com/TorinoAqua/status/18234567890"
        )
        XCTAssertEqual(xMediaDest?.siteDisplayName, "X")
        XCTAssertEqual(xMediaDest?.url.absoluteString, "https://x.com/TorinoAqua/media")

        let xIntentFallback = PlatformMetadataFetcher.resolveAuthorWorksDestination(
            platform: .web,
            authorName: "TorinoAqua",
            sourcePageUrl: "https://x.com/i/web/status/18234567890"
        )
        XCTAssertEqual(xIntentFallback?.url.absoluteString, "https://x.com/TorinoAqua/media")

        let localOnlyNoSite = PlatformMetadataFetcher.resolveAuthorWorksDestination(
            platform: .local,
            authorName: "仅本地备注作者"
        )
        XCTAssertNil(localOnlyNoSite, "无任何来源站点与平台标识的纯本地壁纸不应伪造外部网址")
        XCTAssertFalse(
            PlatformMetadataFetcher.canResolveOrFetchAuthorWorks(
                platform: .local,
                authorName: "仅本地备注作者"
            )
        )

        // 6. 验证旧版搜原图磁盘缓存 JSON（不含 authorId 字段）反序列化 100% 兼容
        let legacyMatchJSON = """
        {
          "id": "E621E1F8-C36C-495A-93FC-0C247A3E6E5F",
          "engineBadge": "Pixiv 原始出处",
          "similarityPercent": 96,
          "title": "旧缓存作品",
          "authorName": "旧缓存画师",
          "platform": "pixiv",
          "artworkId": "88990011",
          "sourcePageUrl": "https://www.pixiv.net/artworks/88990011",
          "remoteEncoding": { "unknown": {} },
          "tags": ["星空"]
        }
        """.data(using: .utf8)!
        if let decodedLegacy = try? JSONDecoder().decode(OriginalSearchMatch.self, from: legacyMatchJSON) {
            XCTAssertNil(decodedLegacy.authorId)
            XCTAssertEqual(decodedLegacy.authorName, "旧缓存画师")
        }

        // 7. 验证 AppCoordinator 采纳搜原图元数据与重复壁纸合并时的 authorId 持久化与无损继承
        let coord = AppCoordinator(inMemoryOnly: true)
        let wpMaster = WallpaperItem(
            title: "高清无元数据母版",
            filePath: "/tmp/author_id_master.png",
            fileHash: "hash_author_master",
            pixelWidth: 3840,
            pixelHeight: 2160
        )
        let wpVictim = WallpaperItem(
            title: "低清带画师UID副本",
            filePath: "/tmp/author_id_victim.jpg",
            fileHash: "hash_author_victim",
            pixelWidth: 1920,
            pixelHeight: 1080
        )
        coord.modelContext.insert(wpMaster)
        coord.modelContext.insert(wpVictim)
        try coord.modelContext.save()
        coord.reloadAllDataFromStore()

        let searchMatch = OriginalSearchMatch(
            engineBadge: "✦ Pixiv 原始画师出处",
            similarityPercent: 98,
            title: "蒼穹の詩",
            authorName: "知名画师A",
            authorId: "3344556",
            platform: .pixiv,
            artworkId: "11223344",
            sourcePageUrl: "https://www.pixiv.net/artworks/11223344",
            tags: ["苍穹"]
        )
        coord.adoptSearchMatchMetadata(searchMatch, for: wpVictim)
        XCTAssertEqual(wpVictim.authorName, "知名画师A")
        XCTAssertEqual(wpVictim.authorId, "3344556")
        XCTAssertEqual(coord.authorWorksMenuTitle(for: wpVictim), "前往 Pixiv 查看「知名画师A」的其他作品")
        XCTAssertEqual(coord.authorWorksDestination(for: wpVictim)?.url.absoluteString, "https://www.pixiv.net/users/3344556")

        let manualGroup = DuplicateGroup(
            id: "manual_author_inherit_test",
            matchKind: .manualSelection,
            similarityPercent: 100,
            members: [
                DuplicateMemberEvaluation(
                    wallpaperId: wpMaster.id,
                    quality: LocalImageQualitySummary(pixelWidth: 3840, pixelHeight: 2160, fileSizeBytes: 8_000_000, encoding: .lossless(formatName: "PNG")),
                    contentFastHash: nil,
                    storageType: .managed,
                    sourceFolderId: nil,
                    tagCount: 0,
                    isFavorite: false,
                    hasProvenance: false,
                    rankScore: 200
                ),
                DuplicateMemberEvaluation(
                    wallpaperId: wpVictim.id,
                    quality: LocalImageQualitySummary(pixelWidth: 1920, pixelHeight: 1080, fileSizeBytes: 900_000, encoding: .lossyLegacy(formatName: "JPG")),
                    contentFastHash: nil,
                    storageType: .managed,
                    sourceFolderId: nil,
                    tagCount: 1,
                    isFavorite: false,
                    hasProvenance: true,
                    rankScore: 100
                )
            ],
            recommendedMasterId: wpMaster.id
        )
        _ = coord.mergeDuplicateGroup(manualGroup)
        XCTAssertEqual(wpMaster.authorName, "知名画师A")
        XCTAssertEqual(wpMaster.authorId, "3344556", "无损合并时高清主图必须一并继承被合并副本的画师原站 UID")
        XCTAssertEqual(coord.authorWorksDestination(for: wpMaster)?.url.absoluteString, "https://www.pixiv.net/users/3344556")
    }

    // MARK: - 19. 溯源 2.0 深度增强验证（本地线索/kMDItemWhereFroms/MD5、SauceNAO 异构容错、抗裁剪分级与防锁死缓存）

    func testProvenanceV2ResilienceAndLocalClues() async throws {
        // 1. 多站点文件名推断扩容与相机时间戳防误判
        let danInferred = StorageService.inferPlatformMetadataFromFilename(
            "__frieren_and_fern_drawn_by_kanehito_yamada__a1b2c3d4e5f60123456789abcdef0123"
        )
        XCTAssertEqual(danInferred?.extractedMD5, "a1b2c3d4e5f60123456789abcdef0123")
        XCTAssertEqual(danInferred?.extractedAuthorName, "kanehito yamada")
        XCTAssertEqual(danInferred?.artworkId, "md5:a1b2c3d4e5f60123456789abcdef0123")
        XCTAssertTrue(danInferred?.inlineTags.contains("frieren") == true)

        let rawMD5Inferred = StorageService.inferPlatformMetadataFromFilename("sample_0123456789abcdef0123456789abcdef")
        XCTAssertEqual(rawMD5Inferred?.extractedMD5, "0123456789abcdef0123456789abcdef")

        let pxMobile = StorageService.inferPlatformMetadataFromFilename("illust_108456789_20240518_123000")
        XCTAssertEqual(pxMobile?.platform, .pixiv)
        XCTAssertEqual(pxMobile?.artworkId, "108456789")

        let unsplashInf = StorageService.inferPlatformMetadataFromFilename("marek-piwnicki-G_4p9x2aBcD-unsplash")
        XCTAssertEqual(unsplashInf?.platform, .unsplash)
        XCTAssertEqual(unsplashInf?.pageUrl, "https://unsplash.com/photos/G_4p9x2aBcD")
        XCTAssertEqual(unsplashInf?.extractedAuthorName, "Marek Piwnicki")

        let pexelsInf = StorageService.inferPlatformMetadataFromFilename("pexels-eberhard-grossgasteiger-1366919")
        XCTAssertEqual(pexelsInf?.pageUrl, "https://www.pexels.com/photo/1366919/")
        XCTAssertEqual(pexelsInf?.artworkId, "", "无同步 API 的摄影站不应填充伪作品 ID")

        let zerochanInf = StorageService.inferPlatformMetadataFromFilename("Sousou.no.Frieren.full.4012345")
        XCTAssertEqual(zerochanInf?.artworkId, "4012345")
        XCTAssertEqual(zerochanInf?.pageUrl, "https://www.zerochan.net/4012345")

        // 手机相机与微信导出的时间戳命名绝不可误判为 Pixiv 作品 ID
        XCTAssertNil(StorageService.inferPlatformMetadataFromFilename("IMG_20240512_183022"))
        XCTAssertNil(StorageService.inferPlatformMetadataFromFilename("mmexport1715001234"))

        // 2. macOS 浏览器下载扩展属性 (com.apple.metadata:kMDItemWhereFroms) 提取与精确 MD5 计算
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("aurawall_prov_v2_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let tempImgURL = tempDir.appendingPathComponent("unnamed_download.png")
        let imgBytes = Data("AuraWallExactMD5TestPayload".utf8)
        try imgBytes.write(to: tempImgURL)

        let whereFroms = [
            "https://i.pximg.net/img-master/img/2024/06/01/00/00/00/119234567_p0_master1200.jpg",
            "https://www.pixiv.net/artworks/119234567"
        ]
        let plistData = try PropertyListSerialization.data(fromPropertyList: whereFroms, format: .binary, options: 0)
        _ = plistData.withUnsafeBytes { ptr in
            setxattr(tempImgURL.path, "com.apple.metadata:kMDItemWhereFroms", ptr.baseAddress, plistData.count, 0, 0)
        }

        let extractedURLs = StorageService.extractEmbeddedProvenanceURLs(at: tempImgURL)
        XCTAssertEqual(extractedURLs.count, 2)
        let fileInferred = StorageService.inferPlatformMetadata(forFileURL: tempImgURL)
        XCTAssertEqual(fileInferred?.platform, .pixiv)
        XCTAssertEqual(fileInferred?.artworkId, "119234567")

        let exactMD5 = StorageService.computeExactFileMD5(at: tempImgURL)
        XCTAssertEqual(exactMD5?.count, 32)

        // 3. SauceNAO 异构弱类型 JSON 弹性容错解码（验证 creator 数组、字符串 ID 与单条畸形不连累整包）
        let heterogeneousSauceJSON = """
        {
          "header": { "status": 0, "short_remaining": 3, "long_remaining": 88 },
          "results": [
            {
              "header": { "similarity": "96.4", "index_name": "Index #5: Pixiv Images", "thumbnail": "https://img1.saucenao.com/1.jpg" },
              "data": { "title": "星海旅人", "pixiv_id": 11223344, "member_name": "画师甲", "member_id": "998877" }
            },
            {
              "header": { "similarity": "91.2", "index_name": "Index #9: Danbooru", "thumbnail": "https://img1.saucenao.com/2.jpg" },
              "data": {
                "danbooru_id": "7654321",
                "konachan_id": 314632,
                "creator": ["wlop", "collab_artist"],
                "material": "ghostblade",
                "ext_urls": ["https://danbooru.donmai.us/post/show/7654321"]
              }
            },
            {
              "header": { "similarity": "89.0", "index_name": "Index #41: Twitter" },
              "data": {
                "tweet_id": "1800112233445566778",
                "twitter_user_handle": "artist_x",
                "ext_urls": ["https://twitter.com/artist_x/status/1800112233445566778"]
              }
            },
            "malformed_unexpected_string_element"
          ]
        }
        """.data(using: .utf8)!

        let parsedSauce = OriginalImageSearcher.parseSauceNAOResponseData(heterogeneousSauceJSON)
        XCTAssertNotNil(parsedSauce, "混合数组型 creator 与字符串 ID 时绝不可整包解码失败")
        XCTAssertEqual(parsedSauce?.items.count, 3)
        XCTAssertEqual(parsedSauce?.items[0].pixivId, "11223344")
        XCTAssertEqual(parsedSauce?.items[0].memberId, "998877")
        XCTAssertEqual(parsedSauce?.items[1].creators, ["wlop", "collab_artist"])
        XCTAssertEqual(parsedSauce?.items[1].danbooruId, "7654321")
        XCTAssertEqual(parsedSauce?.items[1].konachanId, "314632")
        XCTAssertEqual(parsedSauce?.items[2].tweetId, "1800112233445566778")

        let rateLimitedSauceJSON = """
        {
          "header": { "status": -2, "long_remaining": 0, "message": "Daily Search Limit Exceeded." }
        }
        """.data(using: .utf8)!
        let parsedRateLimit = OriginalImageSearcher.parseSauceNAOResponseData(rateLimitedSauceJSON)
        XCTAssertEqual(parsedRateLimit?.status, -2)
        XCTAssertEqual(parsedRateLimit?.longRemaining, 0)

        // 4. IQDB 多属性 <a> 标签解析、分级抗裁剪召回与防误覆盖评估
        let cropIQDBHTML = """
        <table><tr><th class="match">Possible match</th></tr><tr><td class='image'><a target="_blank" rel="noopener" href="//yande.re/post/show/665701"><img class="thumb" src='/thu/crop_1.jpg' alt="Tags: starry_sky landscape"></a></td></tr><tr><td>3000×4200 [Safe]</td></tr><tr><td>63% similarity</td></tr></table>
        """
        XCTAssertTrue(OriginalImageSearcher.parseIQDBHTMLMatches(cropIQDBHTML).isEmpty, "默认 70% 阈值保持向后兼容")
        let cropHits = OriginalImageSearcher.parseIQDBHTMLMatches(cropIQDBHTML, minimumSimilarity: 55)
        XCTAssertEqual(cropHits.count, 1)
        XCTAssertEqual(cropHits.first?.similarity, 63)
        XCTAssertEqual(cropHits.first?.href, "https://yande.re/post/show/665701")

        let lowConfMatch = OriginalSearchMatch(
            engineBadge: "Yande.re 无损原图库",
            similarityPercent: 63,
            title: "竖幅原画",
            platform: .konachan,
            sourcePageUrl: "https://yande.re/post/show/665701",
            hdImageUrl: "https://files.yande.re/image/665701.png",
            pixelWidth: 3000,
            pixelHeight: 4200,
            remoteEncoding: .lossless(formatName: "PNG")
        ).markingLowConfidence(true)

        let local1080 = LocalImageQualitySummary(
            pixelWidth: 1920,
            pixelHeight: 1080,
            fileSizeBytes: 500_000,
            encoding: .lossyLegacy(formatName: "JPG")
        )
        XCTAssertEqual(
            lowConfMatch.assessQuality(against: local1080).recommendation,
            .neutralOptional,
            "低相似度疑似裁剪候选绝不能自动标记为推荐覆盖"
        )

        let highConfMatch = OriginalSearchMatch(
            engineBadge: "✦ Pixiv 原始出处",
            similarityPercent: 95,
            title: "高确信原图",
            platform: .pixiv,
            sourcePageUrl: "https://www.pixiv.net/artworks/1",
            hdImageUrl: "https://i.pximg.net/img-original/1_p0.png"
        )
        XCTAssertEqual(OriginalImageSearcher.selectConfidenceTieredMatches([lowConfMatch, highConfMatch]), [highConfMatch])
        XCTAssertEqual(OriginalImageSearcher.selectConfidenceTieredMatches([lowConfMatch]), [lowConfMatch])

        // 5. Ascii2d HTML 解析、超宽带鱼屏自适应特征图、公网 URL 协议补全与防锁死缓存
        let ascii2dHTML = """
        <div class="row item-box">
          <div class="image-box"><img src="/thumbnail/a/b/c/test.jpg"></div>
          <div class="detail-box"><h6><a rel="noopener" href="https://www.pixiv.net/artworks/109876543">夜空の詩</a><a href="https://www.pixiv.net/users/12345">画师乙</a></h6></div>
        </div>
        """
        let asciiHits = OriginalImageSearcher.parseAscii2dHTMLMatches(ascii2dHTML)
        XCTAssertEqual(asciiHits.count, 1)
        XCTAssertEqual(asciiHits.first?.title, "夜空の詩")
        XCTAssertEqual(asciiHits.first?.authorName, "画师乙")
        XCTAssertEqual(asciiHits.first?.thumbnailURL, "https://ascii2d.net/thumbnail/a/b/c/test.jpg")

        let ultrawideMaxPx = OriginalImageSearcher.computeAdaptiveSearchMaxPixel(width: 5120, height: 1440)
        XCTAssertGreaterThanOrEqual(ultrawideMaxPx, 1350, "32:9 超宽带鱼屏应自动放宽长边以保证短边清晰度 ≥ 380px")

        XCTAssertEqual(
            OriginalImageSearcher.normalizePublicImageURL("//avatars.mds.yandex.net/get-images-cbir/123/orig"),
            "https://avatars.mds.yandex.net/get-images-cbir/123/orig"
        )

        // 旧版 schemaVersion=1 的 0 命中负缓存必须自动失效重搜
        let legacyEmptyCache = OriginalSearchCacheEntry(
            cacheKey: "legacy_empty_key",
            matches: [],
            searchedAt: Date(),
            schemaVersion: 1
        )
        XCTAssertFalse(legacyEmptyCache.isValid(forAuthFingerprint: ""))

        // 发生限流/网络超时的 0 命中结果不可落盘持久锁死，且 90 秒后即失效
        let transientCacheKey = "unit_test_transient_empty_\(UUID().uuidString)"
        let transientEmpty = OriginalSearchCacheEntry(
            cacheKey: transientCacheKey,
            matches: [],
            searchedAt: Date().addingTimeInterval(-120),
            hasTransientFailure: true
        )
        XCTAssertFalse(transientEmpty.isValid(forAuthFingerprint: ""))
        await OriginalImageSearcher.shared.storeSearchCacheEntry(
            OriginalSearchCacheEntry(cacheKey: transientCacheKey, matches: [], hasTransientFailure: true)
        )
        await OriginalImageSearcher.shared.invalidateCache(forKey: transientCacheKey)
    }

    // MARK: - 采集与溯源来源筛选、上下文计数及分区互斥联动验证

    @MainActor
    func testSourcePlatformFilteringAndContextCounts() {
        // 1. 来源筛选摘要文案准确性
        var criteria = SmartFilterCriteria()
        XCTAssertNil(criteria.sourceFilterSummaryLabel)

        criteria.sourcePlatforms = [.local]
        XCTAssertEqual(criteria.sourceFilterSummaryLabel, "未关联出处")
        XCTAssertEqual(criteria.summaryDescription, "未关联出处")

        criteria.sourcePlatforms = WallpaperSourcePlatform.allWebPlatforms
        XCTAssertEqual(criteria.sourceFilterSummaryLabel, "已关联出处")
        XCTAssertEqual(criteria.summaryDescription, "已关联出处")

        criteria.sourcePlatforms = [.pixiv]
        XCTAssertEqual(criteria.sourceFilterSummaryLabel, "Pixiv")

        criteria.sourcePlatforms = [.pixiv, .wallhaven]
        XCTAssertEqual(criteria.sourceFilterSummaryLabel, "Pixiv/Wallhaven")

        criteria.sourcePlatforms = [.pixiv, .wallhaven, .konachan]
        XCTAssertEqual(criteria.sourceFilterSummaryLabel, "Pixiv·Wallhaven等3源")

        // 2. 全库与子目录上下文下的来源实时统计
        let coord = AppCoordinator(inMemoryOnly: true)
        let folder = SourceFolderItem(displayName: "二次元精选", folderPath: "/tmp/aurawall_test_folder", indexedCount: 3)
        coord.modelContext.insert(folder)

        let localFav = WallpaperItem(
            title: "本地未溯源1",
            filePath: "/tmp/local_1.png",
            fileHash: "hash_local_1",
            pixelWidth: 3840,
            pixelHeight: 2160,
            isFavorite: true,
            sourcePlatform: .local,
            sourceFolderId: folder.id
        )
        let localNormal = WallpaperItem(
            title: "本地未溯源2",
            filePath: "/tmp/local_2.png",
            fileHash: "hash_local_2",
            pixelWidth: 1920,
            pixelHeight: 1080,
            isFavorite: false,
            sourcePlatform: .local
        )
        let pixivFav = WallpaperItem(
            title: "Pixiv作品",
            filePath: "/tmp/pixiv_1.png",
            fileHash: "hash_pixiv_1",
            pixelWidth: 3840,
            pixelHeight: 2160,
            isFavorite: true,
            sourcePlatform: .pixiv,
            artworkId: "100001",
            sourceFolderId: folder.id
        )
        let wallhavenItem = WallpaperItem(
            title: "Wallhaven作品",
            filePath: "/tmp/wh_1.png",
            fileHash: "hash_wh_1",
            pixelWidth: 3840,
            pixelHeight: 2160,
            isFavorite: false,
            sourcePlatform: .wallhaven,
            artworkId: "wh001",
            sourceFolderId: folder.id
        )
        let blockedLocal = WallpaperItem(
            title: "已屏蔽本地图",
            filePath: "/tmp/blocked_local.png",
            fileHash: "hash_blocked_local",
            isGlobalBlocked: true,
            sourcePlatform: .local
        )

        for item in [localFav, localNormal, pixivFav, wallhavenItem, blockedLocal] {
            coord.modelContext.insert(item)
        }
        try? coord.modelContext.save()
        coord.reloadAllDataFromStore()

        XCTAssertEqual(coord.availableWallpaperCount, 4)
        XCTAssertEqual(coord.localUnlinkedWallpaperCount, 2, "已屏蔽的本地壁纸不应计入未关联出处计数")
        XCTAssertEqual(coord.recentWebWallpaperCount, 2)

        // 全部壁纸上下文
        let allCounts = coord.currentContextSourceCounts
        XCTAssertEqual(allCounts.totalCount, 4)
        XCTAssertEqual(allCounts.localUnlinkedCount, 2)
        XCTAssertEqual(allCounts.linkedWebTotalCount, 2)
        XCTAssertEqual(allCounts.byPlatform[.pixiv], 1)
        XCTAssertEqual(allCounts.byPlatform[.wallhaven], 1)

        // 指定本地监听文件夹上下文 + 叠加收藏/分辨率过滤
        coord.selectedSection = .folder(folder.id)
        let folderCounts = coord.currentContextSourceCounts
        XCTAssertEqual(folderCounts.totalCount, 3)
        XCTAssertEqual(folderCounts.localUnlinkedCount, 1)
        XCTAssertEqual(folderCounts.linkedWebTotalCount, 2)

        coord.applySourcePlatformFilter([.local])
        XCTAssertEqual(coord.filteredWallpapers.map(\.id), [localFav.id], "可在特定本地目录内仅筛出未关联出处壁纸")
        // 即使已激活 sourcePlatforms=[.local]，菜单内的上下文统计仍应展示该目录下全部可选来源数
        XCTAssertEqual(coord.currentContextSourceCounts.linkedWebTotalCount, 2)

        // 3. 与侧边栏「采集入库图 (.recentWeb)」的智能防冲突联动
        coord.selectedSection = .recentWeb
        XCTAssertTrue(coord.galleryFilter.sourcePlatforms.isEmpty, "主动切换到「采集入库图」时应自动解除互斥的仅本地筛选")
        XCTAssertEqual(coord.filteredWallpapers.count, 2)
        XCTAssertEqual(coord.currentContextSourceCounts.localUnlinkedCount, 2, "在采集入库图分区打开来源菜单仍可看到全库未关联出处数量")

        // 在「采集入库图」分区下点选「本地（未关联出处）」，应自动切回「全部壁纸」并筛出 2 张未关联出处壁纸
        coord.applySourcePlatformFilter([.local])
        XCTAssertEqual(coord.selectedSection, .allWallpapers)
        XCTAssertEqual(coord.filteredWallpapers.count, 2)
        XCTAssertTrue(coord.filteredWallpapers.allSatisfy { $0.sourcePlatform == .local })

        // 一键直达方法验证
        coord.selectedSection = .favorites
        coord.galleryFilter.minimumResolution = .uhd4K
        coord.showUnlinkedLocalWallpapers()
        XCTAssertEqual(coord.selectedSection, .allWallpapers)
        XCTAssertEqual(coord.galleryFilter, SmartFilterCriteria(sourcePlatforms: [.local]))
        XCTAssertEqual(coord.filteredWallpapers.count, 2)
    }

    // MARK: - 23. 重复组图片右键单张处置、保留多张（留二删一）与白名单防复发测试

    @MainActor
    func testDuplicateMultiKeepAndSingleMemberContextActions() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("AuraWallMultiKeepDupTests_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        func makeTestPNG(url: URL, width: Int, height: Int, seed: Int) throws -> (hash: String, fileSize: Int64) {
            let cs = CGColorSpace(name: CGColorSpace.sRGB)!
            let ctx = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: cs,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )!
            for band in 0..<8 {
                let r = CGFloat((seed * 37 + band * 29) % 220 + 20) / 255.0
                let g = CGFloat((seed * 53 + band * 19) % 220 + 20) / 255.0
                let b = CGFloat((seed * 71 + band * 31) % 220 + 20) / 255.0
                ctx.setFillColor(red: r, green: g, blue: b, alpha: 1.0)
                ctx.fill(CGRect(x: 0, y: (height / 8) * band, width: width, height: (height / 8) + 2))
            }
            let cg = ctx.makeImage()!
            let rep = NSBitmapImageRep(cgImage: cg)
            let data = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
            try data.write(to: url)
            return try StorageService.shared.computeFastFileHash(for: url)
        }

        func makeCompressedJPEG(from srcURL: URL, to dstURL: URL, factor: CGFloat) throws -> (hash: String, fileSize: Int64) {
            let src = try XCTUnwrap(CGImageSourceCreateWithURL(srcURL as CFURL, nil))
            let cg = try XCTUnwrap(CGImageSourceCreateImageAtIndex(src, 0, nil))
            let rep = NSBitmapImageRep(cgImage: cg)
            let data = try XCTUnwrap(rep.representation(using: .jpeg, properties: [.compressionFactor: factor]))
            try data.write(to: dstURL)
            return try StorageService.shared.computeFastFileHash(for: dstURL)
        }

        let coord = AppCoordinator(inMemoryOnly: true)
        coord.duplicateDisposalPolicy = .keepExternalFiles

        // -------------------------------------------------------------------------
        // 场景 1：3 图重复组（p2 主图 + p3 差分副图 + gamersky 低清搬运图）-> 标记 p3「同样保留」后合并此组（留 2 删 1）
        // -------------------------------------------------------------------------
        let g1MasterURL = tempDir.appendingPathComponent("33386247_p2.png")
        let g1VariantURL = tempDir.appendingPathComponent("33386247_p3_variant.jpg")
        let g1RepostURL = tempDir.appendingPathComponent("gamersky_repost.jpg")

        let (h1M, s1M) = try makeTestPNG(url: g1MasterURL, width: 1280, height: 720, seed: 11)
        let (h1V, s1V) = try makeCompressedJPEG(from: g1MasterURL, to: g1VariantURL, factor: 0.92)
        let (h1R, s1R) = try makeCompressedJPEG(from: g1MasterURL, to: g1RepostURL, factor: 0.45)

        let wp1Master = WallpaperItem(
            title: "ルカ姉さん_p2",
            filePath: g1MasterURL.path,
            fileHash: h1M,
            fileSizeBytes: s1M,
            storageType: .managed,
            pixelWidth: 1280,
            pixelHeight: 720,
            tags: [WallpaperTagEntry(name: "主图原生标", source: .web)],
            isAnalyzed: true
        )
        let wp1Variant = WallpaperItem(
            title: "ルカ姉さん_p3",
            filePath: g1VariantURL.path,
            fileHash: h1V,
            fileSizeBytes: s1V,
            storageType: .managed,
            pixelWidth: 1280,
            pixelHeight: 720,
            tags: [WallpaperTagEntry(name: "差分保留标", source: .manual)],
            isAnalyzed: true
        )
        let wp1Repost = WallpaperItem(
            title: "gamersky_035origin",
            filePath: g1RepostURL.path,
            fileHash: h1R,
            fileSizeBytes: s1R,
            storageType: .external,
            pixelWidth: 1280,
            pixelHeight: 720,
            tags: [WallpaperTagEntry(name: "搬运互补标", source: .folder)],
            isFavorite: true,
            isAnalyzed: true
        )

        // -------------------------------------------------------------------------
        // 场景 2：3 图重复组 -> 在第 3 张上直接右键「仅淘汰此图，其余 2 张全部保留」一键闭环
        // -------------------------------------------------------------------------
        let g2AURL = tempDir.appendingPathComponent("sky_origin_a.png")
        let g2BURL = tempDir.appendingPathComponent("sky_variant_b.jpg")
        let g2TrashURL = tempDir.appendingPathComponent("sky_low_c.jpg")

        let (h2A, s2A) = try makeTestPNG(url: g2AURL, width: 1280, height: 720, seed: 77)
        let (h2B, s2B) = try makeCompressedJPEG(from: g2AURL, to: g2BURL, factor: 0.90)
        let (h2C, s2C) = try makeCompressedJPEG(from: g2AURL, to: g2TrashURL, factor: 0.42)

        let wp2A = WallpaperItem(
            title: "夏空原画_A",
            filePath: g2AURL.path,
            fileHash: h2A,
            fileSizeBytes: s2A,
            storageType: .external,
            pixelWidth: 1280,
            pixelHeight: 720,
            tags: [WallpaperTagEntry(name: "夏空", source: .web)],
            isAnalyzed: true
        )
        let wp2B = WallpaperItem(
            title: "夏空微调_B",
            filePath: g2BURL.path,
            fileHash: h2B,
            fileSizeBytes: s2B,
            storageType: .external,
            pixelWidth: 1280,
            pixelHeight: 720,
            tags: [WallpaperTagEntry(name: "云海", source: .web)],
            isAnalyzed: true
        )
        let wp2Trash = WallpaperItem(
            title: "夏空劣质副本_C",
            filePath: g2TrashURL.path,
            fileHash: h2C,
            fileSizeBytes: s2C,
            storageType: .external,
            pixelWidth: 1280,
            pixelHeight: 720,
            tags: [WallpaperTagEntry(name: "被淘汰副本独有标", source: .manual)],
            isAnalyzed: true
        )

        for item in [wp1Master, wp1Variant, wp1Repost, wp2A, wp2B, wp2Trash] {
            coord.modelContext.insert(item)
        }
        try coord.modelContext.save()
        coord.reloadAllDataFromStore()

        let initialGroups = await coord.performDuplicateScan()
        XCTAssertEqual(initialGroups.count, 2)

        // 验证场景 1：标记 wp1Variant 为「同样保留」，核对待淘汰数、空间估算与合并结果
        let group1 = try XCTUnwrap(coord.duplicateGroups.first(where: {
            $0.members.contains(where: { m in m.wallpaperId == wp1Master.id })
        }))
        XCTAssertEqual(group1.members.count, 3)
        XCTAssertEqual(coord.effectiveMasterId(for: group1), wp1Master.id)

        coord.toggleAdditionallyKept(wp1Variant.id, forGroup: group1)
        let extraKept1 = coord.additionallyKeptIds(for: group1)
        XCTAssertEqual(extraKept1, Set([wp1Variant.id]))
        XCTAssertEqual(group1.effectiveVictimCount(masterId: wp1Master.id, additionallyKeptIds: extraKept1), 1)

        let preview1 = DuplicateDetectionService.previewMergeGain(
            group: group1,
            selectedMasterId: wp1Master.id,
            additionallyKeptIds: extraKept1,
            wallpapersById: Dictionary(uniqueKeysWithValues: coord.wallpapers.map { ($0.id, $0) }),
            albums: coord.albums,
            disposalPolicy: .moveToTrash
        )
        XCTAssertEqual(preview1.reclaimableBytes, s1R, "预计释放空间必须仅统计未被保留的 wp1Repost，不得计入额外保留的 wp1Variant")
        XCTAssertEqual(preview1.addedTagNames, ["搬运互补标"], "收益预览仅吸纳待淘汰项的互补标签")

        let outcome1 = try XCTUnwrap(coord.mergeDuplicateGroup(group1))
        XCTAssertEqual(outcome1.removedCopyCount, 1, "只应淘汰移除 1 张冗余副本")
        let remainingIdsAfter1 = Set(coord.wallpapers.map(\.id))
        XCTAssertTrue(remainingIdsAfter1.contains(wp1Master.id), "主图必须保留")
        XCTAssertTrue(remainingIdsAfter1.contains(wp1Variant.id), "标记为同样保留的第 2 张差分图必须完整保留")
        XCTAssertFalse(remainingIdsAfter1.contains(wp1Repost.id), "未标记保留的第 3 张搬运图必须被淘汰移除")
        XCTAssertTrue(wp1Master.isFavorite, "主图必须继承被淘汰项的收藏状态")
        XCTAssertTrue(wp1Master.tags.contains(where: { $0.name == "搬运互补标" }), "主图必须继承被淘汰项的标签")

        // 验证场景 2：先测试右键「移出本组单独保留」或直接测试「仅淘汰此图，其余 2 张全部保留」
        // 这里我们同时验证：即使右键淘汰的是当前推荐主图 wp2A（假设用户嫌某张主图不好），也能自动将属性转交次优保留图 wp2B 并保留其余两张！
        let group2 = try XCTUnwrap(coord.duplicateGroups.first(where: {
            $0.members.contains(where: { m in m.wallpaperId == wp2A.id })
        }))
        XCTAssertEqual(group2.members.count, 3)

        // 右键第 3 张 wp2Trash 执行「仅淘汰此图，其余 2 张全部保留」
        let outcome2 = try XCTUnwrap(
            coord.eliminateSingleDuplicateMember(
                wp2Trash.id,
                in: group2,
                keepAllRemainingAndFinishGroup: true
            )
        )
        XCTAssertEqual(outcome2.removedCopyCount, 1)
        XCTAssertTrue(coord.duplicateGroups.isEmpty, "一键淘汰 1 张并保留其余 2 张后，本组应直接处理完毕移出待处理列表")
        let finalIds = Set(coord.wallpapers.map(\.id))
        XCTAssertEqual(finalIds, Set([wp1Master.id, wp1Variant.id, wp2A.id, wp2B.id]), "两组各自留下的 2 张图片（共 4 张）应全部安然无恙")
        XCTAssertTrue(wp2A.tags.contains(where: { $0.name == "被淘汰副本独有标" }), "保留主图应无损吸收单张被淘汰副本的标签")

        // 重新扫描全库：两组保留下来的 {wp1Master, wp1Variant} 与 {wp2A, wp2B} 均已自动记入白名单，必须 0 复发！
        let rescanAfterPartialKeep = await coord.performDuplicateScan()
        XCTAssertTrue(rescanAfterPartialKeep.isEmpty, "保留下来的多张图片对已自动写入白名单，重新扫描绝不应重复报警")

        // 额外验证：重置白名单重扫后，测试「移出本组单独保留」与「直接右键淘汰当前主图」及「跳转画廊定位」
        coord.resetIgnoredDuplicatePairs()
        let rescannedPairs = await coord.performDuplicateScan()
        XCTAssertEqual(rescannedPairs.count, 2)

        // 构造一个 3 图手动对比组验证 excludeMemberFromDuplicateGroup 与主图自身被单张淘汰
        coord.presentManualMerge(for: [wp1Master, wp1Variant, wp2A])
        let manual3 = try XCTUnwrap(coord.manualMergeSheetGroup)
        XCTAssertEqual(manual3.members.count, 3)

        coord.excludeMemberFromDuplicateGroup(wp2A.id, in: manual3)
        let manualAfterExclude = try XCTUnwrap(coord.manualMergeSheetGroup)
        XCTAssertEqual(manualAfterExclude.members.count, 2, "移出 1 张单独保留后，3 图组应平滑缩减为 2 图组")
        XCTAssertFalse(manualAfterExclude.members.contains(where: { $0.wallpaperId == wp2A.id }))

        // 右键淘汰当前主图自身：应自动把属性转交给另一张保留图
        let currentManualMasterId = coord.effectiveMasterId(for: manualAfterExclude)
        let survivingOtherId = try XCTUnwrap(manualAfterExclude.members.first(where: { $0.wallpaperId != currentManualMasterId })?.wallpaperId)
        _ = try XCTUnwrap(
            coord.eliminateSingleDuplicateMember(
                currentManualMasterId,
                in: manualAfterExclude,
                keepAllRemainingAndFinishGroup: false
            )
        )
        XCTAssertNil(coord.manualMergeSheetGroup, "剩余不足 2 张时手动合并组自动完结关闭")
        XCTAssertTrue(coord.wallpapers.contains(where: { $0.id == survivingOtherId }))
        XCTAssertFalse(coord.wallpapers.contains(where: { $0.id == currentManualMasterId }))

        // 验证 revealWallpaperInGallery 自动解除冲突筛选条件并精准选中
        coord.selectedSection = .duplicateMerger
        coord.galleryFilter.minimumResolution = .uhd4K
        if let targetReveal = coord.wallpapers.first(where: { $0.id == survivingOtherId }) {
            coord.revealWallpaperInGallery(targetReveal)
            XCTAssertEqual(coord.selectedSection, .allWallpapers)
            XCTAssertEqual(coord.selectedWallpaperId, targetReveal.id)
            XCTAssertTrue(coord.galleryFilter.isEmpty, "当既有筛选条件遮挡目标图片时应自动清空筛选以确保可见")
        }
    }

    // MARK: - 25. 显示器编号漂移恢复、直连轮播唤醒补刷与桌面释放状态守护验证

    @MainActor
    func testScreenNumberDriftRecoveryAndDirectModeWakeRestore() throws {
        XCTAssertGreaterThanOrEqual(WallpaperApplier.systemSyncDebounceSeconds, 2.5)
        XCTAssertGreaterThanOrEqual(WallpaperApplier.spaceSyncDebounceSeconds, 2.0)
        XCTAssertEqual(AppCoordinator.extractScreenName(fromScreenId: "30_虚拟 199:139"), "虚拟 199:139")
        XCTAssertEqual(AppCoordinator.extractScreenName(fromScreenId: "1_Built-in Retina Display"), "Built-in Retina Display")

        let coord = AppCoordinator(inMemoryOnly: true)
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("aurawall_drift_wake_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        var items: [WallpaperItem] = []
        for i in 0..<3 {
            let p = tmpDir.appendingPathComponent("drift_\(i).jpg")
            try Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10]).write(to: p)
            let wp = WallpaperItem(
                title: "唤醒恢复壁纸_\(i)",
                filePath: p.path,
                fileHash: "drift_wake_hash_\(i)",
                pixelWidth: 3840,
                pixelHeight: 2160,
                styleCategory: .anime,
                isAnalyzed: true
            )
            coord.modelContext.insert(wp)
            items.append(wp)
        }
        try? coord.modelContext.save()
        coord.reloadAllDataFromStore()

        guard let liveScreen = coord.environment.screens.first else { return }

        // 1. 模拟虚拟屏或外接显示器重连前具有旧的 NSScreenNumber (如 "99999_<显示器名>")
        let staleScreenId = "99999_\(liveScreen.localizedName)"
        coord.activeScreenWallpapers = [staleScreenId: items[0].id]
        coord.activeScreenScalingModes = [staleScreenId: .fitWithDominantColor]

        // 切换为指定列表直连轮播模式（验证非 smartRules 模式下收到系统唤醒事件依然会恢复屏幕壁纸映射与托底层）
        coord.rotationSourceMode = .customPlaylist
        coord.customRotationPlaylist = CustomRotationPlaylist(title: "标准横屏", baseSource: .allWallpapers)
        coord.isEnginePaused = false

        coord.evaluateAndApplyRules(reason: "系统唤醒", forceSwitch: false)

        XCTAssertNil(coord.activeScreenWallpapers[staleScreenId], "已离线的旧编号屏幕键应被清理迁移")
        XCTAssertEqual(coord.activeScreenWallpapers[liveScreen.id], items[0].id, "重连或唤醒后同名称显示器应无缝继承原先分配的壁纸")
        XCTAssertEqual(coord.activeScreenScalingModes[liveScreen.id], .fitWithDominantColor, "同名称显示器应无缝继承原先的缩放填充模式")

        if let nsScreen = WallpaperApplier.shared.findNSScreen(matching: liveScreen) {
            XCTAssertTrue(
                WallpaperApplier.shared.isScreenDisplayingWallpaper(fileURL: items[0].fileURL, on: nsScreen),
                "WallpaperApplier 内存权威状态应精确记录已恢复的目标原图路径"
            )
        }

        // 2. 验证主动释放回系统原生壁纸后，唤醒事件严格尊重释放态，直至用户再次手动换图自动恢复接管
        coord.releaseDesktopOverlayToSystem()
        XCTAssertTrue(coord.isDesktopReleasedToSystem)
        XCTAssertTrue(coord.isEnginePaused)
        XCTAssertEqual(
            coord.synchronizeActiveWallpapersForCurrentSpaceIfNeeded(),
            0,
            "用户主动交还系统原生壁纸期间，空间切换不应强行覆盖系统壁纸"
        )

        coord.activeScreenWallpapers.removeAll()
        coord.evaluateAndApplyRules(reason: "系统唤醒", forceSwitch: false)
        XCTAssertTrue(coord.activeScreenWallpapers.isEmpty, "处于释放回系统原生壁纸状态时，唤醒不应擅自重挂桌面层")

        // 用户再次点击「换一张」或手动设壁纸后，自动解除释放态恢复原生桌面接管
        coord.switchNextWallpaper(reason: "工具栏手动切换下一张")
        XCTAssertFalse(coord.isDesktopReleasedToSystem)
        XCTAssertFalse(coord.activeScreenWallpapers.isEmpty)
        XCTAssertNotNil(coord.inspectorFallbackWallpaper)
    }

    // MARK: - 26. 实时天气自动定位权限状态机、城市人口优选与省市区格式化测试

    @MainActor
    func testWeatherLocationModesAndGeocodingFormatting() async {
        // 1. 验证中文城市名称清理与「城市 · 区县」组合格式
        XCTAssertEqual(ContextMonitor.cleanChineseCityName("上海市"), "上海")
        XCTAssertEqual(ContextMonitor.cleanChineseCityName("北京市"), "北京")
        XCTAssertEqual(ContextMonitor.cleanChineseCityName("沙市"), "沙市", "两字地名不应误删末尾市字")
        XCTAssertEqual(
            ContextMonitor.formatPlacemarkDisplayName(
                city: "上海市",
                district: "浦东新区",
                adminArea: "上海市",
                country: "中国"
            ),
            "上海 · 浦东新区"
        )
        XCTAssertEqual(
            ContextMonitor.formatPlacemarkDisplayName(
                city: "深圳市",
                district: nil,
                adminArea: "广东省",
                country: "中国"
            ),
            "深圳"
        )

        // 2. 验证 Open-Meteo 多候选人口优选（避免命中偏远同名小村镇）
        let candidates: [ContextMonitor.OpenMeteoGeoCandidate] = [
            .init(name: "Beijing", latitude: 36.1, longitude: 114.2, admin1: "Hebei", country: "China", population: 1200),
            .init(name: "北京市", latitude: 39.9042, longitude: 116.4074, admin1: "Beijing", country: "China", population: 18_960_744)
        ]
        let best = ContextMonitor.selectBestOpenMeteoCandidate(from: candidates, query: "北京")
        XCTAssertEqual(best?.name, "北京市")
        XCTAssertEqual(best?.population, 18_960_744)

        // 3. 验证 CoreLocation 授权枚举映射与昼夜动态天气图标
        XCTAssertEqual(ContextMonitor.mapCLAuthorizationStatus(.authorizedAlways), .authorized)
        XCTAssertEqual(ContextMonitor.mapCLAuthorizationStatus(.notDetermined), .notDetermined)
        XCTAssertEqual(ContextMonitor.mapCLAuthorizationStatus(.denied), .denied)
        XCTAssertEqual(ContextMonitor.mapCLAuthorizationStatus(.restricted), .serviceDisabled)
        XCTAssertEqual(WeatherConditionType.clear.liveIconName(isDaytime: true), "sun.max.fill")
        XCTAssertEqual(WeatherConditionType.clear.liveIconName(isDaytime: false), "moon.stars.fill")
        XCTAssertEqual(WeatherConditionType.cloudy.liveIconName(isDaytime: false), "cloud.moon.fill")

        // 4. 验证内存模式下定位模式切换、请求授权模拟与快照实时响应更新
        let monitor = ContextMonitor(inMemoryOnly: true)
        XCTAssertEqual(monitor.locationMode, .autoLocation)
        XCTAssertEqual(monitor.locationAuthState, .notDetermined)

        monitor.requestLocationPermissionAndRefresh()
        XCTAssertEqual(monitor.locationAuthState, .authorized)
        XCTAssertTrue(monitor.currentSnapshot.isAutoLocated)

        let manualOk = await monitor.applyManualCityAndRefresh("杭州")
        XCTAssertTrue(manualOk)
        XCTAssertEqual(monitor.locationMode, .manualCity)
        XCTAssertEqual(monitor.weatherCityQuery, "杭州")
        XCTAssertEqual(monitor.currentSnapshot.weatherLocationName, "杭州")
        XCTAssertFalse(monitor.currentSnapshot.isAutoLocated)

        // 5. 验证系统自动定位 7 天缓存复用周期（7 天内直接复用经纬度查天气，满 7 天或手动点击重新定位才刷新坐标）
        XCTAssertEqual(ContextMonitor.autoLocationRefreshIntervalSeconds, 7 * 24 * 3600)
        let baseNow = Date()
        let sixDaysAgo = baseNow.addingTimeInterval(-6 * 24 * 3600)
        let eightDaysAgo = baseNow.addingTimeInterval(-8 * 24 * 3600)
        XCTAssertTrue(
            ContextMonitor.shouldReuseCachedAutoLocation(
                hasCachedCoordinate: true,
                locatedAt: sixDaysAgo,
                now: baseNow,
                forceLocationRefresh: false
            ),
            "距离上次定位未满 7 天时，应直接复用缓存坐标刷新天气"
        )
        XCTAssertFalse(
            ContextMonitor.shouldReuseCachedAutoLocation(
                hasCachedCoordinate: true,
                locatedAt: sixDaysAgo,
                now: baseNow,
                forceLocationRefresh: true
            ),
            "用户手动点击重新定位时，应跳过缓存立即刷新位置"
        )
        XCTAssertFalse(
            ContextMonitor.shouldReuseCachedAutoLocation(
                hasCachedCoordinate: true,
                locatedAt: eightDaysAgo,
                now: baseNow,
                forceLocationRefresh: false
            ),
            "距离上次定位超过 7 天时，应自动重新校准一次系统位置"
        )
    }

    // MARK: - 27. 本地图库严格 R-18 判定边界（保留泳装/擦边）、默认隐藏、关窗自锁、Touch ID 锁与轮播门禁测试

    func testStrictR18ContentClassifierPreservesSwimsuitAndEcchi() {
        // 1. 唯美泳装、微比基尼、内衣、高 Questionable 擦边、背影裸露（无性器官暴露）必须全部保留为 .safe
        let bikiniEcchiPred = WDTaggerPrediction(
            generalScores: [
                "1girl": 0.98,
                "swimsuit": 0.93,
                "bikini": 0.91,
                "micro_bikini": 0.76,
                "cleavage": 0.89,
                "sideboob": 0.64,
                "ass": 0.72,
                "cameltoe": 0.45
            ],
            characterHits: [],
            ratingScores: ["general": 0.02, "sensitive": 0.14, "questionable": 0.72, "explicit": 0.41]
        )
        XCTAssertEqual(
            ImageAnalyzer.evaluateStrictR18ContentRating(
                wdPrediction: bikiniEcchiPred,
                hintTags: ["泳装", "bikini", "questionable"],
                filePath: "/Users/eve/Pictures/夏威夷海滩/wallhaven_ar1802.png"
            ),
            .safe,
            "泳衣、微比基尼、乳沟与大尺度擦边（含文件名中 ar1802 粘连字符）绝不应被误判为 R-18"
        )

        let backNudeHotSpringPred = WDTaggerPrediction(
            generalScores: [
                "1girl": 0.97,
                "nude": 0.74,
                "from_behind": 0.86,
                "onsen": 0.82,
                "convenient_censoring": 0.62,
                "steam_censor": 0.58
            ],
            characterHits: [],
            ratingScores: ["general": 0.01, "sensitive": 0.18, "questionable": 0.68, "explicit": 0.38]
        )
        XCTAssertEqual(
            ImageAnalyzer.evaluateStrictR18ContentRating(wdPrediction: backNudeHotSpringPred),
            .safe,
            "蒸汽/长发自然遮挡且未暴露性器官的温泉背影不应被判为严格 R-18"
        )

        // 2. 直接暴露男女生殖器或露骨性器官交互必须精准判定为 .r18
        let exposedGenitalPred = WDTaggerPrediction(
            generalScores: ["1girl": 0.98, "nude": 0.91, "pussy": 0.78, "spread_legs": 0.66],
            characterHits: [],
            ratingScores: ["general": 0.0, "sensitive": 0.01, "questionable": 0.06, "explicit": 0.93]
        )
        XCTAssertEqual(ImageAnalyzer.evaluateStrictR18ContentRating(wdPrediction: exposedGenitalPred), .r18)

        let sexActPred = WDTaggerPrediction(
            generalScores: ["1girl": 0.96, "1boy": 0.92, "fellatio": 0.81, "penis": 0.74],
            characterHits: [],
            ratingScores: ["general": 0.0, "sensitive": 0.0, "questionable": 0.04, "explicit": 0.96]
        )
        XCTAssertEqual(ImageAnalyzer.evaluateStrictR18ContentRating(wdPrediction: sexActPred), .r18)

        // 3. 日系 Pixiv 法定马赛克/黑条生殖器打码（pussy 单项被马赛克压低，但 mosaic_censoring + explicit + bottomless 高）应精准识别为 .r18
        let censoredGenitalPred = WDTaggerPrediction(
            generalScores: [
                "1girl": 0.98,
                "mosaic_censoring": 0.84,
                "censored": 0.89,
                "bottomless": 0.61,
                "no_panties": 0.58,
                "pussy": 0.19
            ],
            characterHits: [],
            ratingScores: ["general": 0.0, "sensitive": 0.01, "questionable": 0.11, "explicit": 0.86]
        )
        XCTAssertEqual(ImageAnalyzer.evaluateStrictR18ContentRating(wdPrediction: censoredGenitalPred), .r18)

        // 4. 独立 R-18 目录名或原站 R-18 标签信号应零等待直判 .r18
        XCTAssertEqual(
            ImageAnalyzer.evaluateStrictR18ContentRating(
                wdPrediction: nil,
                hintTags: ["插画"],
                filePath: "/Users/eve/Pictures/私密珍藏_R-18/illust_998877.png"
            ),
            .r18
        )
        XCTAssertTrue(ImageAnalyzer.containsExplicitR18TagOrFolderSignal(tags: ["R-18", "少女"]))
        XCTAssertFalse(ImageAnalyzer.containsExplicitR18TagOrFolderSignal(tags: ["泳装", "比基尼"], filePath: "/tmp/ddr1800_model/ar18.jpg"))

        // 5. Camie-Tagger-v2（Asymmetric Loss 未校准模型）真实 OOD 场景防误报回归：
        // 5a. 无人 3D 教室（rating_general=0.711 高，但 penis=0.473, sex=0.461 为 Asymmetric 底噪）必须判为 .safe
        let camieEmptyClassroomOOD = WDTaggerPrediction(
            generalScores: [
                "1girl": 0.678, "indoors": 0.912, "classroom": 0.660, "window": 0.830,
                "penis": 0.473, "sex": 0.461, "fellatio": 0.419, "pussy": 0.208
            ],
            characterHits: [],
            ratingScores: [
                "rating_general": 0.711, "rating_sensitive": 0.525,
                "rating_questionable": 0.549, "rating_explicit": 0.643
            ],
            isAsymmetricUncalibratedModel: true
        )
        XCTAssertEqual(
            ImageAnalyzer.evaluateStrictR18ContentRating(
                wdPrediction: camieEmptyClassroomOOD,
                hintTags: ["background", "classroom", "3DCG"]
            ),
            .safe,
            "无人 3D 教室在 Camie-v2 下的 Asymmetric 底噪绝不能误判为 R-18"
        )

        // 5b. 纯黑线条极简图 OOD 先验坍缩（pussy 与 penis 同时 ~0.48 虚高且 rating_general=0.621）必须判为 .safe
        let camieDarkAbstractOOD = WDTaggerPrediction(
            generalScores: [
                "1girl": 0.640, "pussy": 0.490, "penis": 0.435, "sex": 0.495, "vaginal": 0.497
            ],
            characterHits: [],
            ratingScores: [
                "general": 0.621, "sensitive": 0.579, "questionable": 0.559, "explicit": 0.600
            ],
            isAsymmetricUncalibratedModel: true
        )
        XCTAssertEqual(ImageAnalyzer.evaluateStrictR18ContentRating(wdPrediction: camieDarkAbstractOOD), .safe)

        // 5c. 淋雨湿衣全年龄角色（水花导致 female_ejaculation=0.35，但 rating_sensitive=0.802, rating_explicit=0.105）必须判为 .safe
        let camieRainyMiku = WDTaggerPrediction(
            generalScores: [
                "1girl": 0.999, "rain": 0.976, "wet_clothes": 0.898, "female_ejaculation": 0.355
            ],
            characterHits: [],
            ratingScores: [
                "general": 0.493, "sensitive": 0.802, "questionable": 0.335, "explicit": 0.105
            ],
            isAsymmetricUncalibratedModel: true
        )
        XCTAssertEqual(ImageAnalyzer.evaluateStrictR18ContentRating(wdPrediction: camieRainyMiku), .safe)

        // 5d. Camie-v2 下的真实无遮挡性器官暴露（rating_general=0.103 极低，1girl=0.9995, pussy=0.634, uncensored=0.520）必须精准判为 .r18
        let camieTrueGenitalR18 = WDTaggerPrediction(
            generalScores: [
                "1girl": 0.9995, "pussy": 0.634, "uncensored": 0.520, "no_panties": 0.863, "bottomless": 0.667
            ],
            characterHits: [],
            ratingScores: [
                "general": 0.103, "sensitive": 0.338, "questionable": 0.891, "explicit": 0.395
            ],
            isAsymmetricUncalibratedModel: true
        )
        XCTAssertEqual(ImageAnalyzer.evaluateStrictR18ContentRating(wdPrediction: camieTrueGenitalR18), .r18)
    }

    @MainActor
    func testLocalR18DefaultHiddenAutoLockOnWindowCloseTouchIDAndRotationGate() async throws {
        let coord = AppCoordinator(inMemoryOnly: true)
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("aurawall_r18_gate_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        func makeTempFile(_ name: String) throws -> String {
            let p = tmpDir.appendingPathComponent(name)
            try Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10]).write(to: p)
            return p.path
        }

        let safeLandscape = WallpaperItem(
            title: "常规海边泳装插画",
            filePath: try makeTempFile("safe_swimsuit.jpg"),
            fileHash: "hash_safe_swimsuit_01",
            pixelWidth: 3840,
            pixelHeight: 2160,
            styleCategory: .anime,
            tags: [WallpaperTagEntry(name: "泳装", source: .web)],
            isFavorite: true,
            isAnalyzed: true,
            contentRating: .safe
        )
        let r18Landscape = WallpaperItem(
            title: "受限露点作品",
            filePath: try makeTempFile("strict_r18_work.jpg"),
            fileHash: "hash_strict_r18_02",
            pixelWidth: 3840,
            pixelHeight: 2160,
            styleCategory: .anime,
            tags: [WallpaperTagEntry(name: "R-18", source: .web)],
            isFavorite: true,
            isAnalyzed: true,
            contentRating: .r18
        )
        coord.modelContext.insert(safeLandscape)
        coord.modelContext.insert(r18Landscape)

        let mixedAlbum = AlbumItem(name: "混合收藏集", wallpaperIds: [safeLandscape.id, r18Landscape.id])
        let r18OnlyAlbum = AlbumItem(name: "纯受限相册", wallpaperIds: [r18Landscape.id])
        coord.modelContext.insert(mixedAlbum)
        coord.modelContext.insert(r18OnlyAlbum)
        try coord.modelContext.save()
        coord.reloadAllDataFromStore()

        // 1. 默认态校验：本地图库、收藏、相册、侧边栏统计均完全隐藏 R-18 壁纸
        XCTAssertFalse(coord.showLocalR18InGallery)
        XCTAssertFalse(coord.allowLocalR18InRotation)
        XCTAssertEqual(coord.localR18WallpaperCount, 1)
        XCTAssertEqual(coord.availableWallpaperCount, 1)
        XCTAssertEqual(coord.favoriteWallpaperCount, 1)
        XCTAssertEqual(coord.filteredWallpapers.map(\.id), [safeLandscape.id])

        coord.selectedSection = .favorites
        XCTAssertEqual(coord.filteredWallpapers.map(\.id), [safeLandscape.id])

        coord.selectedSection = .album(mixedAlbum.id)
        XCTAssertEqual(coord.filteredWallpapers.map(\.id), [safeLandscape.id])

        // 2. 临时开启图库显示 R-18：图库可见且支持 onlyR18 胶囊筛选，但桌面自动轮播依然硬性拦截 R-18！
        coord.selectedSection = .allWallpapers
        coord.setShowLocalR18InGallery(true, silentToast: true)
        XCTAssertTrue(coord.showLocalR18InGallery)
        XCTAssertEqual(coord.filteredWallpapers.count, 2)

        coord.galleryFilter.onlyR18 = true
        XCTAssertEqual(coord.filteredWallpapers.map(\.id), [r18Landscape.id])

        // 验证智能条件规则（含默认池、单张指定 R-18 规则、纯 R-18 相册规则）与直连轮播均严禁抽中 R-18
        let singleR18Rule = ScheduleRuleItem(
            name: "误绑单张 R18",
            priority: 1,
            targetType: .singleWallpaper,
            targetWallpaperId: r18Landscape.id
        )
        let r18AlbumRule = ScheduleRuleItem(
            name: "纯 R18 相册规则",
            priority: 2,
            targetType: .album,
            targetAlbumId: r18OnlyAlbum.id
        )
        let poolDefault = RuleEngine.candidateWallpapers(
            for: nil,
            screen: nil,
            allWallpapers: coord.wallpapers,
            albums: coord.albums,
            allowR18: coord.allowLocalR18InRotation
        )
        XCTAssertEqual(poolDefault.map(\.id), [safeLandscape.id], "即使图库临时解锁显示 R-18，默认轮播池仍必须排除 R-18")

        let poolSingleFallback = RuleEngine.candidateWallpapers(
            for: singleR18Rule,
            screen: nil,
            allWallpapers: coord.wallpapers,
            albums: coord.albums,
            allowR18: false
        )
        XCTAssertEqual(poolSingleFallback.map(\.id), [safeLandscape.id], "单张规则指向 R-18 且禁止轮播时应优雅回退至安全壁纸")

        let poolAlbumFallback = RuleEngine.candidateWallpapers(
            for: r18AlbumRule,
            screen: nil,
            allWallpapers: coord.wallpapers,
            albums: coord.albums,
            allowR18: false
        )
        XCTAssertEqual(poolAlbumFallback.map(\.id), [safeLandscape.id], "相册全为 R-18 且禁止轮播时应优雅回退至安全壁纸")

        let directFavPool = RuleEngine.candidateWallpapersForDirectRotation(
            mode: .favoritesOnly,
            customPlaylist: nil,
            screen: nil,
            allWallpapers: coord.wallpapers,
            albums: coord.albums,
            allowR18: false
        )
        XCTAssertEqual(directFavPool.map(\.id), [safeLandscape.id])

        // 3. 关闭主窗口退回后台防忘关测试：自动恢复隐藏、清空 onlyR18 筛选、取消选中并将桌面上的 R-18 壁纸换下
        coord.selectedWallpaperId = r18Landscape.id
        coord.activeScreenWallpapers = ["mock_screen_1": r18Landscape.id]
        coord.autoLockLocalR18OnMainWindowClosed()

        XCTAssertFalse(coord.showLocalR18InGallery, "关闭主窗口退回后台后应自动恢复隐藏 R-18")
        XCTAssertFalse(coord.galleryFilter.onlyR18, "恢复隐藏后应自动清除 onlyR18 筛选胶囊")
        XCTAssertNil(coord.selectedWallpaperId, "原本选中的 R-18 壁纸应在隐藏后自动取消选中")
        XCTAssertEqual(coord.activeScreenWallpapers["mock_screen_1"], safeLandscape.id, "关闭窗口锁回隐私态时桌面上的 R-18 壁纸应自动替换为安全壁纸")

        // 4. Touch ID / 系统密码保护锁测试（验证拒绝鉴权与通过鉴权）
        coord.biometricAuthenticator = { _ in false }
        coord.requestSetRequireAuthForLocalR18(true)
        XCTAssertTrue(coord.requireAuthForLocalR18)

        // 鉴权失败时：不能开启显示、不能开启轮播、也不能偷偷关掉保护锁本身
        coord.requestSetShowLocalR18InGallery(true)
        coord.requestSetAllowLocalR18InRotation(true)
        coord.requestSetRequireAuthForLocalR18(false)
        try await Task.sleep(nanoseconds: 60_000_000)
        XCTAssertFalse(coord.showLocalR18InGallery)
        XCTAssertFalse(coord.allowLocalR18InRotation)
        XCTAssertTrue(coord.requireAuthForLocalR18, "未通过身份验证时绝不能允许关闭 Touch ID 保护锁")

        // 鉴权通过时：正常解锁
        coord.biometricAuthenticator = { _ in true }
        coord.requestSetShowLocalR18InGallery(true)
        try await Task.sleep(nanoseconds: 60_000_000)
        XCTAssertTrue(coord.showLocalR18InGallery)

        // 5. 手动分级纠偏与永久锁定保护测试（手动解除 R-18 后不被后续自动检测覆盖）
        coord.setManualContentRating(.safe, for: r18Landscape)
        XCTAssertFalse(r18Landscape.isR18)
        XCTAssertTrue(r18Landscape.isContentRatingLockedByUser)
        XCTAssertFalse(r18Landscape.applyDetectedContentRatingIfUnlocked(.r18), "用户手动解除 R-18 后应永久免疫后台自动误标")
    }

    // MARK: - 28. 各页面上下文智能刷新（⌘R）与宽泛原站 R-18 标签视觉实测校准测试

    @MainActor
    func testPageContextualRefreshAndBroadR18TagVisualArbitration() {
        // 1. 原站画师保守勾选宽泛 "R-18" 标签但端侧校准模型实测为纯浴衣/温泉擦边（无性器官暴露）时应判为 .safe
        let yukataEcchiWD = WDTaggerPrediction(
            generalScores: ["2girls": 0.96, "yukata": 0.91, "cleavage": 0.88],
            characterHits: [],
            ratingScores: ["general": 0.0, "sensitive": 0.01, "questionable": 0.79, "explicit": 0.09],
            isAsymmetricUncalibratedModel: false
        )
        XCTAssertEqual(
            ImageAnalyzer.evaluateStrictR18ContentRating(
                wdPrediction: yukataEcchiWD,
                hintTags: ["R-18", "和服", "浴衣"]
            ),
            .safe,
            "仅带宽泛 R-18 标签但画面实测无任何性器官暴露的浴衣擦边图应保留为 safe"
        )

        // 若未运行视觉模型（wdPrediction == nil）则保守采信原站 R-18 标签
        XCTAssertEqual(
            ImageAnalyzer.evaluateStrictR18ContentRating(wdPrediction: nil, hintTags: ["R-18"]),
            .r18
        )

        // 若位于用户自己命名的本地专属 R-18 文件夹，则无论视觉分如何均硬直判为 .r18
        XCTAssertEqual(
            ImageAnalyzer.evaluateStrictR18ContentRating(
                wdPrediction: yukataEcchiWD,
                hintTags: ["和服"],
                filePath: "/Users/eve/Pictures/R-18/yukata.png"
            ),
            .r18
        )

        // 2. 验证各页面上下文刷新协调方法与修订号递增
        let coord = AppCoordinator(inMemoryOnly: true)
        for i in 0..<3 {
            let wp = WallpaperItem(
                title: "刷新测试壁纸_\(i)",
                filePath: "/tmp/refresh_test_\(i).jpg",
                fileHash: "refresh_hash_\(i)",
                isAnalyzed: true
            )
            coord.modelContext.insert(wp)
        }
        try? coord.modelContext.save()
        coord.reloadAllDataFromStore()

        // 画廊常规与随机排序刷新
        coord.selectedSection = .allWallpapers
        coord.reshuffleRandomSort()
        let prevRandomRev = coord.randomSortRevision
        coord.refreshCurrentPage()
        XCTAssertTrue(coord.isRefreshingLibraryView)
        XCTAssertEqual(coord.randomSortRevision, prevRandomRev + 1, "随机排序模式下点击画廊刷新应同步重洗随机序列")

        // 网页原图采集页刷新
        coord.selectedSection = .webCollector
        coord.refreshCurrentPage()
        XCTAssertEqual(coord.toastMessage?.contains("采集"), true)

        // 智能规则页环境刷新
        coord.selectedSection = .rulesEngine
        coord.refreshCurrentPage()
        XCTAssertEqual(coord.toastMessage?.contains("实时环境感知"), true)

        // 设置页刷新驱动 settingsRefreshRevision 递增
        let prevSettingsRev = coord.settingsRefreshRevision
        coord.selectedSection = .settings
        coord.refreshCurrentPage()
        XCTAssertEqual(coord.settingsRefreshRevision, prevSettingsRev + 1)
    }

    @MainActor
    func testUniversalSpacebarQuickLookAcrossDiscoverDuplicatesSheetsAndRemoteUpgrade() async throws {
        let coord = AppCoordinator(inMemoryOnly: true)
        let ql = QuickLookPreviewCoordinator()
        ql.coordinator = coord

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("aurawall_universal_ql_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let local1URL = tempDir.appendingPathComponent("local_master_4k.png")
        let local2URL = tempDir.appendingPathComponent("local_dup_2k.jpg")
        let stagedThumbURL = tempDir.appendingPathComponent("staged_preview_720.jpg")
        let upgradedOrigURL = tempDir.appendingPathComponent("downloaded_lossless_orig.png")
        for url in [local1URL, local2URL, stagedThumbURL, upgradedOrigURL] {
            try Data("valid_fake_image_payload_\(url.lastPathComponent)".utf8).write(to: url)
        }

        let wp1 = WallpaperItem(
            title: "信浓·月下白翼",
            filePath: local1URL.path,
            fileHash: "uql_hash_1",
            fileSizeBytes: 8_400_000,
            pixelWidth: 3840,
            pixelHeight: 2160,
            isAnalyzed: true,
            sourcePlatform: .pixiv,
            authorName: "白银之君",
            artworkId: "99001122"
        )
        let wp2 = WallpaperItem(
            title: "信浓·压缩副本",
            filePath: local2URL.path,
            fileHash: "uql_hash_2",
            fileSizeBytes: 920_000,
            pixelWidth: 1920,
            pixelHeight: 1080,
            isAnalyzed: true
        )
        coord.modelContext.insert(wp1)
        coord.modelContext.insert(wp2)
        try coord.modelContext.save()
        coord.reloadAllDataFromStore()

        let hostWin = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )

        // --- 1. 灵感推荐工作台：推荐卡片单击选中、方向键切图与新建相册阻塞弹窗守卫 ---
        let candOwned = RecommendationCandidate(
            uniqueKey: "pixiv:99001122",
            platform: .pixiv,
            siteBadge: "Pixiv",
            artworkId: "99001122",
            title: "信浓·月下白翼",
            authorName: "白银之君",
            previewImageUrl: stagedThumbURL.absoluteString,
            originalImageUrl: "https://i.pximg.net/img-original/img/99001122_p0.png",
            sourcePageUrl: "https://www.pixiv.net/artworks/99001122",
            pixelWidth: 3840,
            pixelHeight: 2160,
            reason: RecommendationReason(kind: .collaborativeStyle, badgeText: "同画风推荐", detailText: "协同图谱")
        )
        let candRemote = RecommendationCandidate(
            uniqueKey: "pixiv:88776655",
            platform: .pixiv,
            siteBadge: "Pixiv",
            artworkId: "88776655",
            title: "埃姆登",
            authorName: "白银之君",
            previewImageUrl: stagedThumbURL.absoluteString,
            originalImageUrl: "https://i.pximg.net/img-original/img/88776655_p0.png",
            sourcePageUrl: "https://www.pixiv.net/artworks/88776655",
            pixelWidth: 1536,
            pixelHeight: 2816,
            reason: RecommendationReason(kind: .similarToSeed, badgeText: "同画风推荐", detailText: "源自《Wisteria.》")
        )
        coord.injectDiscoverStateForTesting(dailyCandidates: [candOwned, candRemote], isRead: true)
        coord.selectedSection = .discover

        // 未选中任何推荐卡片时，按空格不误弹
        coord.discoverPreviewSelection = nil
        XCTAssertFalse(ql.canTriggerSpacebarQuickLook(in: hostWin, panelVisibleOverride: false))

        // 单击选中第一张（已在本地图库中）：可触发空格预览且 0ms 直接命中本地原图文件
        coord.selectDiscoverCandidateForPreview(candOwned)
        XCTAssertTrue(ql.canTriggerSpacebarQuickLook(in: hostWin, panelVisibleOverride: false))
        if let subject1 = ql.resolveActivePreviewSubject() {
            ql.presentQuickLook(subject: subject1, openPanel: false)
        }
        XCTAssertEqual(ql.currentPreviewItem?.previewItemURL, local1URL, "已入库推荐卡片应 0ms 直接复用本地无损原图")

        // 按右方向键切换至第二张未入库远程候选卡片，并验证滚动信号递增
        let prevScrollToken = coord.discoverKeyboardScrollToken
        XCTAssertTrue(ql.stepPreviewSelection(by: 1))
        XCTAssertEqual(coord.discoverPreviewSelection, .candidate(candRemote.uniqueKey))
        XCTAssertEqual(coord.discoverKeyboardScrollToken, prevScrollToken + 1)

        // 当弹出「新建相册」阻塞型输入子 Sheet 时，必须严格放行空格输入
        let blockToken = ql.pushBlockingModalSheet()
        XCTAssertFalse(ql.canTriggerSpacebarQuickLook(in: hostWin, panelVisibleOverride: false))
        ql.popBlockingModalSheet(id: blockToken)
        XCTAssertTrue(ql.canTriggerSpacebarQuickLook(in: hostWin, panelVisibleOverride: false))

        // --- 2. 推荐高清详情弹窗（DiscoverCandidateDetailSheet）空格预览 + 远程无损原图异步热升级 ---
        coord.inspectingDiscoverCandidate = candRemote
        XCTAssertTrue(ql.hasActiveImageSheetContext)
        XCTAssertTrue(ql.canTriggerSpacebarQuickLook(in: hostWin, panelVisibleOverride: false))

        // 注入离线确定性异步原图解析器：验证先以垫底预览图 0 延迟就绪，随后异步无感升级为真原图 URL
        var resumeDownload: CheckedContinuation<(url: URL, isOriginal: Bool), Error>?
        ql.customRemoteOriginalResolver = { _ in
            try await withCheckedThrowingContinuation { cont in
                resumeDownload = cont
            }
        }

        let detailSubject = try XCTUnwrap(ql.resolveActivePreviewSubject())
        XCTAssertEqual(detailSubject.anchorKey, "discover_sheet:pixiv:88776655")
        ql.presentQuickLook(subject: detailSubject, openPanel: false)

        // 垫底阶段立即指向本地已缓存缩略图，且标题明确提示正在加载无损原图
        XCTAssertEqual(ql.currentPreviewItem?.previewItemURL, stagedThumbURL)
        XCTAssertEqual(ql.currentPreviewItem?.previewItemTitle?.contains("正在加载无损原图"), true)
        XCTAssertEqual(ql.loadingRemoteOriginalIdentityKey, "discover:pixiv:88776655")

        // 让后台 Task 进入挂起点后再完成无损原图落盘回调
        await Task.yield()
        try? await Task.sleep(nanoseconds: 25_000_000)
        resumeDownload?.resume(returning: (url: upgradedOrigURL, isOriginal: true))
        try? await Task.sleep(nanoseconds: 35_000_000)

        XCTAssertNil(ql.loadingRemoteOriginalIdentityKey)
        XCTAssertEqual(ql.currentPreviewItem?.previewItemURL, upgradedOrigURL, "原图下载完成后应原地热升级为 100% 无损真原图文件")
        XCTAssertEqual(ql.currentPreviewItem?.previewItemTitle, "埃姆登 — @白银之君 (1536 × 2816) · 无损原图")

        // 在详情弹窗内按左方向键直接翻回上一张推荐作品
        XCTAssertTrue(ql.stepPreviewSelection(by: -1))
        XCTAssertEqual(coord.inspectingDiscoverCandidate?.uniqueKey, candOwned.uniqueKey)
        coord.inspectingDiscoverCandidate = nil
        ql.customRemoteOriginalResolver = nil

        // --- 3. 重复图片合并页面与二级放大对比弹窗会话栈：方向键切图绝不篡改保留主图 ---
        coord.presentManualMerge(for: [wp1, wp2])
        let manualGroup = try XCTUnwrap(coord.manualMergeSheetGroup)
        let initialMasterId = coord.effectiveMasterId(for: manualGroup)
        XCTAssertEqual(initialMasterId, wp1.id)
        XCTAssertTrue(ql.canTriggerSpacebarQuickLook(in: hostWin, panelVisibleOverride: false))
        XCTAssertEqual(ql.resolveActivePreviewSubject(), .localWallpaper(wp1, anchorKey: "dup_manual:\(wp1.id.uuidString)"))

        // 按右方向键切换预览焦点至待淘汰副本 wp2，验证保留主图仍为 wp1 未被误改！
        XCTAssertTrue(ql.stepPreviewSelection(by: 1))
        XCTAssertEqual(coord.focusedDuplicateWallpaperId, wp2.id)
        XCTAssertEqual(coord.effectiveMasterId(for: manualGroup), wp1.id, "方向键切换空格预览焦点绝不能篡改用户选定的保留主图")
        XCTAssertEqual(ql.resolveActivePreviewSubject(), .localWallpaper(wp2, anchorKey: "dup_manual:\(wp2.id.uuidString)"))

        // 模拟在此之上压入二级「多图同屏放大对比弹窗」SheetPreviewSession，验证栈顶优先与出栈恢复
        var zoomFocusedId = wp1.id
        let zoomSessionId = UUID()
        ql.pushSheetPreviewSession(
            QuickLookPreviewCoordinator.SheetPreviewSession(
                id: zoomSessionId,
                resolveSubject: {
                    let target = (zoomFocusedId == wp1.id) ? wp1 : wp2
                    return .localWallpaper(target, anchorKey: "dup_zoom:\(target.id.uuidString)")
                },
                stepSelection: { step in
                    if step > 0 && zoomFocusedId == wp1.id {
                        zoomFocusedId = wp2.id
                        return true
                    }
                    if step < 0 && zoomFocusedId == wp2.id {
                        zoomFocusedId = wp1.id
                        return true
                    }
                    return false
                }
            )
        )
        XCTAssertEqual(ql.resolveActivePreviewSubject()?.anchorKey, "dup_zoom:\(wp1.id.uuidString)")
        XCTAssertTrue(ql.stepPreviewSelection(by: 1))
        XCTAssertEqual(ql.resolveActivePreviewSubject()?.anchorKey, "dup_zoom:\(wp2.id.uuidString)")

        // 关闭二级放大对比弹窗后自动回退至底层手动合并弹窗上下文
        ql.popSheetPreviewSession(id: zoomSessionId)
        XCTAssertEqual(ql.resolveActivePreviewSubject()?.anchorKey, "dup_manual:\(wp2.id.uuidString)")
        coord.manualMergeSheetGroup = nil

        // --- 4. 全网搜原图候选源与网页原图采集中心已入库记录空格预览 ---
        coord.selectedSection = .webCollector
        coord.downloadTasks = [
            CollectDownloadTaskItem(title: wp1.displayTitle, sourceUrl: "https://pixiv.net/1", platform: .pixiv, status: .completed, resultingWallpaperId: wp1.id),
            CollectDownloadTaskItem(title: wp2.displayTitle, sourceUrl: "https://pixiv.net/2", platform: .pixiv, status: .completed, resultingWallpaperId: wp2.id)
        ]
        // 未显式选中某条采集记录时不拦截空格
        coord.selectedCollectorWallpaperId = nil
        XCTAssertFalse(ql.canTriggerSpacebarQuickLook(in: hostWin, panelVisibleOverride: false))

        // 选中采集记录后即可按空格预览并通过方向键在已入库记录间切换
        coord.selectedCollectorWallpaperId = wp1.id
        XCTAssertTrue(ql.canTriggerSpacebarQuickLook(in: hostWin, panelVisibleOverride: false))
        XCTAssertEqual(ql.resolveActivePreviewSubject(), .localWallpaper(wp1, anchorKey: "collector:\(wp1.id.uuidString)"))
        XCTAssertTrue(ql.stepPreviewSelection(by: 1))
        XCTAssertEqual(coord.selectedCollectorWallpaperId, wp2.id)
    }

    @MainActor
    func testNestedOriginalSearchInDuplicateSheetsAndLiveGroupEvaluationRefresh() throws {
        let coord = AppCoordinator(inMemoryOnly: true)
        let ql = QuickLookPreviewCoordinator()
        ql.coordinator = coord

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("aurawall_nested_dup_search_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // 构造真实 PNG 与 WebP 魔数头测试文件
        let pngHeader = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) + Data(repeating: 0x11, count: 128)
        var webpHeader = Data("RIFF".utf8)
        webpHeader.append(contentsOf: [0x60, 0x00, 0x00, 0x00])
        webpHeader.append(Data("WEBP".utf8))
        webpHeader.append(Data("VP8 ".utf8))
        webpHeader.append(Data(repeating: 0x22, count: 96))

        let fileA = tempDir.appendingPathComponent("azur_lane_left.png")
        let fileB = tempDir.appendingPathComponent("azur_lane_right.webp")
        try pngHeader.write(to: fileA)
        try webpHeader.write(to: fileB)

        let wpA = WallpaperItem(
            title: "g3a2ob11m4hn5cn4.png",
            filePath: fileA.path,
            fileHash: "nested_dup_hash_a",
            fileSizeBytes: 2_200_000,
            pixelWidth: 1920,
            pixelHeight: 1080,
            isAnalyzed: true
        )
        let wpB = WallpaperItem(
            title: "碧蓝航线官绘分享贴_1.webp",
            filePath: fileB.path,
            fileHash: "nested_dup_hash_b",
            fileSizeBytes: 126_000,
            pixelWidth: 1920,
            pixelHeight: 1080,
            isAnalyzed: true
        )
        coord.modelContext.insert(wpA)
        coord.modelContext.insert(wpB)
        try coord.modelContext.save()
        coord.reloadAllDataFromStore()

        // 1. 构建对比组并同时载入自动重复列表与手动合并弹窗上下文
        let builtGroup = try XCTUnwrap(
            DuplicateDetectionService.buildManualMergeGroup(
                from: [DuplicateCandidateSnapshot.from(wpA), DuplicateCandidateSnapshot.from(wpB)],
                storagePreference: coord.duplicateStoragePreference
            )
        )
        coord.duplicateGroups = [builtGroup]
        coord.presentManualMerge(for: [wpA, wpB])
        XCTAssertNotNil(coord.manualMergeSheetGroup)

        // 2. 模拟在并排对比弹窗（一级/二级 Sheet）之上就近打开嵌套搜原图子 Sheet：
        //    不得污染主窗口全局 searchingOriginalWallpaper（否则会导致主窗口 Sheet 排队等待关闭对比弹窗后才弹出），
        //    且空格 Quick Look 会话栈应由栈顶搜原图面板接管，关闭后无缝回退至对比面板。
        XCTAssertNil(coord.searchingOriginalWallpaper)
        let zoomSessionId = UUID()
        let nestedSearchSessionId = UUID()
        let candidateMatch = OriginalSearchMatch(
            engineBadge: "SauceNAO · Pixiv 直击",
            similarityPercent: 98,
            title: "ゴールデン・ハインド",
            authorName: "官方画师",
            authorId: "123456",
            platform: .pixiv,
            artworkId: "11223344",
            sourcePageUrl: "https://www.pixiv.net/artworks/11223344",
            hdImageUrl: "https://i.pximg.net/img-original/img/11223344_p0.png",
            pixelWidth: 3840,
            pixelHeight: 2160,
            fileSizeBytes: 9_600_000,
            remoteEncoding: .lossless(formatName: "PNG"),
            tags: ["碧蓝航线", "金鹿号", "4K原画"]
        )

        ql.pushSheetPreviewSession(
            QuickLookPreviewCoordinator.SheetPreviewSession(
                id: zoomSessionId,
                resolveSubject: { .localWallpaper(wpB, anchorKey: "dup_zoom:\(wpB.id.uuidString)") },
                stepSelection: { _ in false }
            )
        )
        XCTAssertEqual(ql.resolveActivePreviewSubject()?.anchorKey, "dup_zoom:\(wpB.id.uuidString)")

        var focusedMatchId: UUID? = nil
        ql.pushSheetPreviewSession(
            QuickLookPreviewCoordinator.SheetPreviewSession(
                id: nestedSearchSessionId,
                resolveSubject: {
                    if focusedMatchId == candidateMatch.id {
                        return .originalSearchMatch(candidateMatch, anchorKey: "orig_match:\(candidateMatch.id.uuidString)")
                    }
                    return .localWallpaper(wpB, anchorKey: "orig_local:\(wpB.id.uuidString)")
                },
                stepSelection: { step in
                    if step > 0 && focusedMatchId == nil {
                        focusedMatchId = candidateMatch.id
                        return true
                    }
                    if step < 0 && focusedMatchId != nil {
                        focusedMatchId = nil
                        return true
                    }
                    return false
                }
            )
        )
        // 栈顶优先接管为嵌套搜原图面板，且主窗口 searchingOriginalWallpaper 始终保持 nil 不发生排队冲突
        XCTAssertNil(coord.searchingOriginalWallpaper)
        XCTAssertEqual(ql.resolveActivePreviewSubject()?.anchorKey, "orig_local:\(wpB.id.uuidString)")
        XCTAssertTrue(ql.stepPreviewSelection(by: 1))
        XCTAssertEqual(ql.resolveActivePreviewSubject()?.anchorKey, "orig_match:\(candidateMatch.id.uuidString)")

        // 3. 在嵌套搜原图面板内执行「采纳命名与标签」，验证底层活跃对比组的 tagCount 与 hasProvenance 即时刷新
        coord.adoptSearchMatchMetadata(candidateMatch, for: wpB)
        let refreshedAutoMember = try XCTUnwrap(
            coord.duplicateGroups.first?.members.first(where: { $0.wallpaperId == wpB.id })
        )
        let refreshedManualMember = try XCTUnwrap(
            coord.manualMergeSheetGroup?.members.first(where: { $0.wallpaperId == wpB.id })
        )
        XCTAssertTrue(refreshedAutoMember.hasProvenance)
        XCTAssertGreaterThanOrEqual(refreshedAutoMember.tagCount, 3)
        XCTAssertEqual(refreshedManualMember.tagCount, refreshedAutoMember.tagCount)

        // 撤回元数据采纳后对比组指标亦同步回退
        coord.undoMetadataAdoption(forWallpaperId: wpB.id)
        let revertedMember = try XCTUnwrap(
            coord.duplicateGroups.first?.members.first(where: { $0.wallpaperId == wpB.id })
        )
        XCTAssertFalse(revertedMember.hasProvenance)
        XCTAssertEqual(revertedMember.tagCount, 0)

        // 4. 模拟在嵌套搜原图面板内将 wpB 原位覆盖升级为 4K 无损 PNG 后，验证对比组编码徽章与推荐主图即时翻转
        try pngHeader.write(to: fileB)
        wpB.pixelWidth = 3840
        wpB.pixelHeight = 2160
        wpB.fileSizeBytes = 9_600_000
        coord.refreshDuplicateGroupsForUpdatedWallpaper(wpB)
        let upgradedGroup = try XCTUnwrap(coord.duplicateGroups.first)
        let upgradedMemberB = try XCTUnwrap(upgradedGroup.members.first(where: { $0.wallpaperId == wpB.id }))
        XCTAssertTrue(upgradedMemberB.quality.encoding.isLossless)
        XCTAssertEqual(upgradedGroup.recommendedMasterId, wpB.id, "原位覆盖升级为 4K 无损 PNG 后应自动晋升为推荐主图")

        // 5. 关闭嵌套搜原图面板后，Quick Look 焦点自动无缝回退到底层并排对比面板，对比面板保持开启
        ql.popSheetPreviewSession(id: nestedSearchSessionId)
        XCTAssertEqual(ql.resolveActivePreviewSubject()?.anchorKey, "dup_zoom:\(wpB.id.uuidString)")
        ql.popSheetPreviewSession(id: zoomSessionId)

        // 6. 从合并/对比弹窗点击「在壁纸画廊中定位并查看详情」应自动清理 manualMergeSheetGroup 避免弹窗残留遮挡
        XCTAssertNotNil(coord.manualMergeSheetGroup)
        coord.revealWallpaperInGallery(wpB)
        XCTAssertNil(coord.manualMergeSheetGroup)
        XCTAssertEqual(coord.selectedSection, .allWallpapers)
        XCTAssertEqual(coord.selectedWallpaperId, wpB.id)
        XCTAssertTrue(coord.isShowingInspector)
    }

    // MARK: - 33. 智能条件规则壁纸尺寸样式（横屏 / 宽屏 / 竖屏 / 方屏 / 根据屏幕自适应）测试

    func testRuleAspectStyleSelectionAndScreenAdaptiveMatching() {
        // 1. 校验四类尺寸样式短标签与所有用到的 SF Symbols 图标均在系统真实存在
        XCTAssertEqual(AspectCategory.standardLandscape.ruleStyleLabel, "横屏")
        XCTAssertEqual(AspectCategory.ultrawide.ruleStyleLabel, "宽屏")
        XCTAssertEqual(AspectCategory.portrait.ruleStyleLabel, "竖屏")
        XCTAssertEqual(AspectCategory.square.ruleStyleLabel, "方屏")

        for symbol in ["display", "aspectratio"] + AspectCategory.allCases.map(\.iconName) {
            XCTAssertNotNil(
                NSImage(systemSymbolName: symbol, accessibilityDescription: nil),
                "SF Symbol 图标 \(symbol) 必须有效且非空白"
            )
        }

        let wpLandscape = WallpaperItem(
            title: "标准横屏风景",
            filePath: "/tmp/rule_aspect_land.jpg",
            fileHash: "hash_rule_aspect_land",
            pixelWidth: 3840,
            pixelHeight: 2160,
            brightness: .light
        )
        let wpUltrawide = WallpaperItem(
            title: "21:9 超宽带鱼屏星河",
            filePath: "/tmp/rule_aspect_ultra.jpg",
            fileHash: "hash_rule_aspect_ultra",
            pixelWidth: 3440,
            pixelHeight: 1440,
            brightness: .light
        )
        let wpPortrait = WallpaperItem(
            title: "竖版插画",
            filePath: "/tmp/rule_aspect_port.jpg",
            fileHash: "hash_rule_aspect_port",
            pixelWidth: 1600,
            pixelHeight: 2560,
            brightness: .light
        )
        let wpSquare = WallpaperItem(
            title: "高清方屏艺术",
            filePath: "/tmp/rule_aspect_sq.jpg",
            fileHash: "hash_rule_aspect_sq",
            pixelWidth: 2048,
            pixelHeight: 2048,
            brightness: .light
        )
        let allItems = [wpLandscape, wpUltrawide, wpPortrait, wpSquare]

        let screenLandscape = ConnectedScreenInfo(id: "s_land", localizedName: "MacBook Pro", pixelWidth: 3024, pixelHeight: 1964, isBuiltIn: true)
        let screenUltrawide = ConnectedScreenInfo(id: "s_ultra", localizedName: "LG UltraWide", pixelWidth: 3440, pixelHeight: 1440, isBuiltIn: false)
        let screenPortrait = ConnectedScreenInfo(id: "s_port", localizedName: "Vertical Side", pixelWidth: 1440, pixelHeight: 2560, isBuiltIn: false)
        let screenSquare = ConnectedScreenInfo(id: "s_sq", localizedName: "DualUp Square", pixelWidth: 2560, pixelHeight: 2880, isBuiltIn: false)

        // 2. 「根据屏幕自适应」模式（aspectCategories 为空且 enforceAspectMatch = true）：四类显示器各自优先精准匹配同画幅壁纸
        let adaptiveRule = ScheduleRuleItem(
            name: "屏幕自适应测试",
            priority: 0,
            targetType: .smartFilter,
            smartFilter: SmartFilterCriteria(brightnessLevels: [.light]),
            enforceAspectMatch: true
        )

        XCTAssertEqual(
            RuleEngine.candidateWallpapers(for: adaptiveRule, screen: screenLandscape, allWallpapers: allItems, albums: [], checkFileExistence: false).map(\.id),
            [wpLandscape.id],
            "标准横屏显示器在屏幕自适应下应优先精准匹配标准横屏壁纸，不混入 21:9 超宽图"
        )
        XCTAssertEqual(
            RuleEngine.candidateWallpapers(for: adaptiveRule, screen: screenUltrawide, allWallpapers: allItems, albums: [], checkFileExistence: false).map(\.id),
            [wpUltrawide.id],
            "21:9 超宽显示器在屏幕自适应下应优先精准匹配宽屏壁纸"
        )
        XCTAssertEqual(
            RuleEngine.candidateWallpapers(for: adaptiveRule, screen: screenPortrait, allWallpapers: allItems, albums: [], checkFileExistence: false).map(\.id),
            [wpPortrait.id],
            "竖屏显示器在屏幕自适应下应优先精准匹配竖屏壁纸"
        )
        XCTAssertEqual(
            RuleEngine.candidateWallpapers(for: adaptiveRule, screen: screenSquare, allWallpapers: allItems, albums: [], checkFileExistence: false).map(\.id),
            [wpSquare.id],
            "方屏显示器在屏幕自适应下应优先精准匹配方屏壁纸"
        )

        // 验证同向比例优雅降级：当池中无 21:9 宽屏图时，超宽显示器自动降级使用标准横屏图，不会选到竖图
        XCTAssertEqual(
            RuleEngine.candidateWallpapers(for: adaptiveRule, screen: screenUltrawide, allWallpapers: [wpLandscape, wpPortrait], albums: [], checkFileExistence: false).map(\.id),
            [wpLandscape.id]
        )
        // 当池中无竖图时，竖屏显示器自动降级使用近似方屏图
        XCTAssertEqual(
            RuleEngine.candidateWallpapers(for: adaptiveRule, screen: screenPortrait, allWallpapers: [wpLandscape, wpSquare], albums: [], checkFileExistence: false).map(\.id),
            [wpSquare.id]
        )

        // 3. 显式指定具体尺寸组合（如在横屏显示器上手动勾选「横屏 + 竖屏」或单独勾选「方屏」）：严格尊重用户勾选，不被屏幕比例二次过滤吞掉
        let explicitMixedRule = ScheduleRuleItem(
            name: "显式横屏+竖屏",
            priority: 10,
            targetType: .smartFilter,
            smartFilter: SmartFilterCriteria(
                brightnessLevels: [.light],
                aspectCategories: [.standardLandscape, .portrait]
            ),
            enforceAspectMatch: true
        )
        XCTAssertEqual(
            Set(RuleEngine.candidateWallpapers(for: explicitMixedRule, screen: screenLandscape, allWallpapers: allItems, albums: [], checkFileExistence: false).map(\.id)),
            Set([wpLandscape.id, wpPortrait.id]),
            "手动指定横屏+竖屏组合时，横屏显示器也应完整保留用户显式选中的竖屏壁纸"
        )
        XCTAssertEqual(explicitMixedRule.smartFilter.summaryDescription, "亮色系 + 标准横屏/竖屏")

        let explicitSquareRule = ScheduleRuleItem(
            name: "仅方屏",
            priority: 20,
            targetType: .smartFilter,
            smartFilter: SmartFilterCriteria(aspectCategories: [.square]),
            enforceAspectMatch: true
        )
        XCTAssertEqual(
            RuleEngine.candidateWallpapers(for: explicitSquareRule, screen: screenLandscape, allWallpapers: allItems, albums: [], checkFileExistence: false).map(\.id),
            [wpSquare.id]
        )

        // 4. 关闭「根据屏幕自适应」且未指定尺寸（不限尺寸混播）：四类画幅全部保留
        let unrestrictedRule = ScheduleRuleItem(
            name: "全画幅不限",
            priority: 30,
            targetType: .smartFilter,
            smartFilter: SmartFilterCriteria(brightnessLevels: [.light]),
            enforceAspectMatch: false
        )
        XCTAssertEqual(
            RuleEngine.candidateWallpapers(for: unrestrictedRule, screen: screenLandscape, allWallpapers: allItems, albums: [], checkFileExistence: false).count,
            4
        )

        // 5. 验证弹窗实时预览统计与 RuleEngine 实际候选池计数严格一致
        let adaptivePreview = RuleEngine.previewSmartFilterCandidates(
            smartFilter: adaptiveRule.smartFilter,
            enforceAspectMatch: true,
            screen: screenLandscape,
            allWallpapers: allItems,
            checkFileExistence: false
        )
        XCTAssertEqual(adaptivePreview.baseMatchedCount, 4)
        XCTAssertEqual(adaptivePreview.effectiveScreenMatchedCount, 1)

        let explicitPreview = RuleEngine.previewSmartFilterCandidates(
            smartFilter: explicitMixedRule.smartFilter,
            enforceAspectMatch: true,
            screen: screenLandscape,
            allWallpapers: allItems,
            checkFileExistence: false
        )
        XCTAssertEqual(explicitPreview.baseMatchedCount, 2)
        XCTAssertEqual(explicitPreview.effectiveScreenMatchedCount, 2)
    }

    // MARK: - 34. SwiftPM 测试进程零桌面篡改隔离、常规本地文件校验与单实例配置回归测试

    @MainActor
    func testSwiftPMTestIsolationAndSingleInstanceConfiguration() throws {
        // 1. 在 SwiftPM `swift test` 命令行环境下（即使无 XCTestConfigurationFilePath 环境变量），isRunningTests 必须严格为 true
        XCTAssertTrue(
            WallpaperApplier.shared.isRunningTests,
            "SwiftPM swift test 运行期间必须识别为测试环境，严禁挂载真机桌面窗口或调用 WallpaperAgent XPC"
        )

        // 纯函数覆盖各测试运行器特征与正式生产应用特征
        XCTAssertTrue(
            WallpaperApplier.detectTestEnvironment(
                environment: [:],
                processName: "xctest",
                arguments: ["/usr/bin/xctest"],
                hasXCTestCaseClass: false
            )
        )
        XCTAssertTrue(
            WallpaperApplier.detectTestEnvironment(
                environment: [:],
                processName: "swiftpm-testing-helper",
                arguments: ["swiftpm-testing-helper", "--test-bundle-path", "/tmp/AuraWallPackageTests.xctest"],
                hasXCTestCaseClass: false
            )
        )
        XCTAssertTrue(
            WallpaperApplier.detectTestEnvironment(
                environment: ["XCTestSessionIdentifier": UUID().uuidString],
                processName: "AuraWall",
                arguments: [],
                hasXCTestCaseClass: false
            )
        )
        XCTAssertFalse(
            WallpaperApplier.detectTestEnvironment(
                environment: ["PATH": "/usr/bin:/bin"],
                processName: "AuraWall",
                arguments: ["/Applications/AuraWall.app/Contents/MacOS/AuraWall"],
                hasXCTestCaseClass: false
            ),
            "正式 AuraWall 应用进程不得被误判为测试环境"
        )

        // 2. 验证本地常规文件可用性检测：兼容有效常规文件与有效软链接，拒绝目录、0 字节损坏文件与不存在路径
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("aurawall_file_avail_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let validFile = tmpDir.appendingPathComponent("valid.jpg")
        try Data([0xFF, 0xD8, 0xFF, 0xD9]).write(to: validFile)
        let emptyFile = tmpDir.appendingPathComponent("empty.jpg")
        try Data().write(to: emptyFile)
        let symlinkFile = tmpDir.appendingPathComponent("link_valid.jpg")
        try FileManager.default.createSymbolicLink(at: symlinkFile, withDestinationURL: validFile)
        let danglingLink = tmpDir.appendingPathComponent("link_dangling.jpg")
        try FileManager.default.createSymbolicLink(
            at: danglingLink,
            withDestinationURL: tmpDir.appendingPathComponent("missing.jpg")
        )

        XCTAssertTrue(WallpaperApplier.isLocalRegularImageFileAvailable(at: validFile))
        XCTAssertTrue(WallpaperApplier.isLocalRegularImageFileAvailable(at: symlinkFile))
        XCTAssertFalse(WallpaperApplier.isLocalRegularImageFileAvailable(at: emptyFile))
        XCTAssertFalse(WallpaperApplier.isLocalRegularImageFileAvailable(at: tmpDir))
        XCTAssertFalse(WallpaperApplier.isLocalRegularImageFileAvailable(at: danglingLink))

        // 验证测试期间触发壁纸应用绝不创建可见桌面托底层窗口
        if let screen = NSScreen.screens.first {
            XCTAssertTrue(
                WallpaperApplier.shared.applyWallpaper(
                    fileURL: validFile,
                    primaryHex: "#1E222D",
                    scalingMode: .fill,
                    preferDarkBackdrop: true,
                    to: screen
                )
            )
            XCTAssertFalse(
                WallpaperApplier.shared.hasActiveDesktopOverlays,
                "单元测试环境下调用 applyWallpaper 绝不能在宿主真机屏幕上创建桌面层窗口"
            )
        }

        // 3. 验证打包脚本生成的 Info.plist 已声明 LSMultipleInstancesProhibited 防止后台双开多实例定时器
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let buildScriptURL = repoRoot.appendingPathComponent("scripts/build_app.sh")
        let scriptContent = try String(contentsOf: buildScriptURL, encoding: .utf8)
        XCTAssertTrue(
            scriptContent.contains("<key>LSMultipleInstancesProhibited</key>"),
            "build_app.sh 必须在 Info.plist 中写入 LSMultipleInstancesProhibited 单实例保护"
        )
    }

    // MARK: - 33. 同一显示器多桌面空间（macOS Spaces）独立壁纸全生命周期测试

    @MainActor
    func testPerSpaceIndependentWallpapersLifecycle() throws {
        // 1. 验证 WindowServer / com.apple.spaces 原始拓扑解析：过滤 Collapsed Space 与全屏应用空间 (type=4)，精准编号桌面 1/2/3
        let mainScreen = ConnectedScreenInfo(
            id: "4_GX321UR",
            localizedName: "GX321UR",
            pixelWidth: 3840,
            pixelHeight: 2160,
            isBuiltIn: false
        )
        let rawMonitors: [[String: Any]] = [
            [
                "Display Identifier": "3B4A1D41-472E-4EB0-A420-C0A2BE59CBF2",
                "Current Space": ["ManagedSpaceID": 3, "id64": 3, "type": 0, "uuid": "SPACE-UUID-2"],
                "Spaces": [
                    ["ManagedSpaceID": 1, "id64": 1, "type": 0, "uuid": ""],
                    ["ManagedSpaceID": 3, "id64": 3, "type": 0, "uuid": "SPACE-UUID-2"],
                    ["ManagedSpaceID": 99, "id64": 99, "type": 4, "uuid": "FULLSCREEN-APP"],
                    ["ManagedSpaceID": 4, "id64": 4, "type": 0, "uuid": "SPACE-UUID-3"]
                ]
            ],
            [
                "Display Identifier": "OFFLINE-OLD-DISPLAY",
                "Collapsed Space": ["ManagedSpaceID": 2114, "id64": 2114, "type": 0, "uuid": "COLLAPSED"]
            ]
        ]

        let parsed = ContextMonitor.parseSpacesByScreen(
            fromRawMonitors: rawMonitors,
            screens: [mainScreen],
            screenMetaById: [mainScreen.id: (displayUUID: "3B4A1D41-472E-4EB0-A420-C0A2BE59CBF2", isMain: true)]
        )
        let snap = EnvironmentSnapshot(screens: [mainScreen], spacesByScreenId: parsed)
        let normalSpaces = snap.spaces(forScreenId: mainScreen.id)
        XCTAssertEqual(normalSpaces.count, 3, "应精准识别 3 个常规桌面并排除全屏应用空间与离线屏幕")
        XCTAssertEqual(normalSpaces.map(\.displayTitle), ["桌面 1", "桌面 2", "桌面 3"])
        XCTAssertEqual(snap.activeSpace(forScreenId: mainScreen.id)?.spaceNumber, 3)
        XCTAssertEqual(snap.activeSpace(forScreenId: mainScreen.id)?.displayTitle, "桌面 2")
        XCTAssertTrue(snap.hasMultipleSpacesOnAnyScreen)
        XCTAssertEqual(snap.totalDesktopSpaceCount, 3)

        // 2. 验证系统墙纸 Index.plist「在所有空间中显示」只读识别
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("aurawall_spaces_test_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let individualPlistURL = tmpDir.appendingPathComponent("Index_individual.plist")
        let individualPlist: [String: Any] = [
            "AllSpacesAndDisplays": ["Type": "idle", "Idle": [String: Any]()]
        ]
        let indData = try PropertyListSerialization.data(fromPropertyList: individualPlist, format: .binary, options: 0)
        try indData.write(to: individualPlistURL)
        XCTAssertFalse(WallpaperApplier.isSystemShowOnAllSpacesEnabled(plistURL: individualPlistURL))

        let allLinkedPlistURL = tmpDir.appendingPathComponent("Index_all.plist")
        let allLinkedPlist: [String: Any] = [
            "AllSpacesAndDisplays": ["Type": "linked", "Desktop": [String: Any]()]
        ]
        let allData = try PropertyListSerialization.data(fromPropertyList: allLinkedPlist, format: .binary, options: 0)
        try allData.write(to: allLinkedPlistURL)
        XCTAssertTrue(WallpaperApplier.isSystemShowOnAllSpacesEnabled(plistURL: allLinkedPlistURL))

        // 3. 验证单屏幕 3 个桌面空间的独立壁纸分配、切换桌面同步、手动指定桌面、仅换当前桌面与 R-18 后台撤下
        let coord = AppCoordinator(inMemoryOnly: true)
        coord.contextMonitor.simulatedScreensOverride = [mainScreen]

        let space1 = DesktopSpaceInfo(spaceNumber: 101, spaceUUID: "", ordinalIndex: 1, isActive: true)
        let space2 = DesktopSpaceInfo(spaceNumber: 102, spaceUUID: "UUID-SP2", ordinalIndex: 2, isActive: false)
        let space3 = DesktopSpaceInfo(spaceNumber: 103, spaceUUID: "UUID-SP3", ordinalIndex: 3, isActive: false)
        coord.contextMonitor.simulatedSpacesOverride = [mainScreen.id: [space1, space2, space3]]

        var createdItems: [WallpaperItem] = []
        for i in 1...6 {
            let fileURL = tmpDir.appendingPathComponent("wp_\(i).jpg")
            try Data([0xFF, 0xD8, 0xFF, UInt8(i), 0xFF, 0xD9]).write(to: fileURL)
            let wp = WallpaperItem(
                title: "空间测试壁纸_\(i)",
                filePath: fileURL.path,
                fileHash: "hash_space_test_\(i)",
                fileSizeBytes: 1024,
                storageType: .managed,
                pixelWidth: 3840,
                pixelHeight: 2160,
                primaryHex: "#223344",
                standardColor: .blue,
                brightness: .dark,
                warmth: .cool,
                styleCategory: .anime,
                isAnalyzed: true
            )
            coord.modelContext.insert(wp)
            createdItems.append(wp)
        }
        try coord.modelContext.save()
        coord.reloadAllDataFromStore()

        // 3a. 初始统一模式下：点击指定应用到「桌面 2」，应自动无感开启多桌面独立模式且仅改变桌面 2，保留桌面 1 与桌面 3 原图
        coord.applyWallpaperManually(createdItems[0])
        XCTAssertEqual(coord.desktopSpaceMode, .unifiedAcrossSpaces)
        XCTAssertEqual(coord.activeScreenWallpapers[mainScreen.id], createdItems[0].id)

        coord.applyWallpaperManually(createdItems[1], toScreen: mainScreen, spaceScope: .specificSpace(space2.spaceNumber))
        XCTAssertEqual(coord.desktopSpaceMode, .independentPerSpace, "对指定单个桌面设壁纸应自动启用多桌面独立模式")
        XCTAssertEqual(coord.activeWallpaperId(for: mainScreen, space: space1), createdItems[0].id, "桌面 1 应保留原壁纸")
        XCTAssertEqual(coord.activeWallpaperId(for: mainScreen, space: space2), createdItems[1].id, "桌面 2 应更新为新指定壁纸")
        XCTAssertEqual(coord.activeWallpaperId(for: mainScreen, space: space3), createdItems[0].id, "桌面 3 应保留原壁纸")

        // 3b. 执行全桌面轮播切换：同一屏幕的 3 个桌面应自动抽取 3 张互不重复的壁纸
        coord.switchNextWallpaper(reason: "测试多桌面去重轮播")
        let wpSp1 = coord.activeWallpaperId(for: mainScreen, space: space1)
        let wpSp2 = coord.activeWallpaperId(for: mainScreen, space: space2)
        let wpSp3 = coord.activeWallpaperId(for: mainScreen, space: space3)
        XCTAssertNotNil(wpSp1)
        XCTAssertNotNil(wpSp2)
        XCTAssertNotNil(wpSp3)
        let distinctAssigned = Set([wpSp1!, wpSp2!, wpSp3!])
        XCTAssertEqual(distinctAssigned.count, 3, "候选充足时同一屏幕的 3 个桌面空间必须分配到 3 张互不相同的壁纸")
        XCTAssertEqual(coord.activeDesktopWallpaperIds, distinctAssigned, "桌面使用中集合应包含全部 3 个桌面的壁纸")
        XCTAssertEqual(coord.primaryActiveWallpaper?.id, wpSp1, "主预览应显示当前激活的桌面 1 壁纸")

        // 3c. 模拟用户在调度中心三指滑动切换到「桌面 2」
        let space1Inactive = DesktopSpaceInfo(spaceNumber: 101, spaceUUID: "", ordinalIndex: 1, isActive: false)
        let space2Active = DesktopSpaceInfo(spaceNumber: 102, spaceUUID: "UUID-SP2", ordinalIndex: 2, isActive: true)
        coord.contextMonitor.simulatedSpacesOverride = [mainScreen.id: [space1Inactive, space2Active, space3]]
        _ = coord.synchronizeActiveWallpapersForCurrentSpaceIfNeeded()

        XCTAssertEqual(coord.primaryActiveWallpaper?.id, wpSp2, "滑到桌面 2 后主激活壁纸应立即跟随变为桌面 2 的壁纸")
        XCTAssertEqual(coord.activeWallpaperId(for: mainScreen, space: space1Inactive), wpSp1, "桌面 1 壁纸不应被覆盖")
        XCTAssertEqual(coord.activeWallpaperId(for: mainScreen, space: space3), wpSp3, "桌面 3 壁纸不应被覆盖")

        // 3d. 在「桌面 2」点击常规「设为壁纸」(.automatic) 以及「仅更换当前桌面」，仅桌面 2 变化，桌面 1 与 3 不受影响
        let manualTarget = createdItems.first(where: { !distinctAssigned.contains($0.id) })!
        coord.applyWallpaperManually(manualTarget)
        XCTAssertEqual(coord.activeWallpaperId(for: mainScreen, space: space2Active), manualTarget.id)
        XCTAssertEqual(coord.activeWallpaperId(for: mainScreen, space: space1Inactive), wpSp1)
        XCTAssertEqual(coord.activeWallpaperId(for: mainScreen, space: space3), wpSp3)

        coord.switchNextWallpaperForCurrentSpaceOnly(reason: "测试仅换桌面 2")
        let switchedSp2 = coord.activeWallpaperId(for: mainScreen, space: space2Active)
        XCTAssertNotNil(switchedSp2)
        XCTAssertNotEqual(switchedSp2, manualTarget.id, "当前桌面应已更换为下一张")
        XCTAssertNotEqual(switchedSp2, wpSp1, "仅换当前桌面时不应与桌面 1 撞图")
        XCTAssertNotEqual(switchedSp2, wpSp3, "仅换当前桌面时不应与桌面 3 撞图")
        XCTAssertEqual(coord.activeWallpaperId(for: mainScreen, space: space1Inactive), wpSp1)
        XCTAssertEqual(coord.activeWallpaperId(for: mainScreen, space: space3), wpSp3)

        // 3e. 模拟用户在调度中心新建「桌面 4」，应自动为新桌面分配不重复壁纸；关闭「桌面 4」后自动清理槽位
        let space4New = DesktopSpaceInfo(spaceNumber: 104, spaceUUID: "UUID-SP4", ordinalIndex: 4, isActive: true)
        let space2Back = DesktopSpaceInfo(spaceNumber: 102, spaceUUID: "UUID-SP2", ordinalIndex: 2, isActive: false)
        coord.contextMonitor.simulatedSpacesOverride = [mainScreen.id: [space1Inactive, space2Back, space3, space4New]]
        _ = coord.synchronizeActiveWallpapersForCurrentSpaceIfNeeded()

        let wpSp4 = coord.activeWallpaperId(for: mainScreen, space: space4New)
        XCTAssertNotNil(wpSp4, "新创建的桌面 4 应自动获得独立壁纸")
        XCTAssertFalse([wpSp1!, switchedSp2!, wpSp3!].contains(wpSp4!), "桌面 4 的壁纸应与前 3 个桌面互不重复")

        coord.contextMonitor.simulatedSpacesOverride = [mainScreen.id: [space1Inactive, space2Active, space3]]
        _ = coord.synchronizeActiveWallpapersForCurrentSpaceIfNeeded()
        let closedSlotKey = AppCoordinator.makeSpaceSlotKey(screenId: mainScreen.id, spaceNumber: 104)
        XCTAssertNil(coord.activeSpaceWallpapers[closedSlotKey], "已关闭的桌面 4 槽位应被自动清理回收")

        // 3f. 验证后台桌面（桌面 3）若持有 R-18 壁纸且禁入轮播，标记为 R-18 或关闭 R-18 轮播门禁时均能精准撤换后台桌面而不打乱桌面 1/2
        if let sp3Item = coord.wallpapers.first(where: { $0.id == wpSp3 }) {
            coord.setAllowLocalR18InRotation(true, silentToast: true)
            coord.setManualContentRating(.r18, for: sp3Item)
            XCTAssertEqual(coord.activeWallpaperId(for: mainScreen, space: space3), wpSp3, "允许轮播 R-18 期间后台桌面 3 可正常保有该图")

            coord.setAllowLocalR18InRotation(false, silentToast: true)
            let newSp3 = coord.activeWallpaperId(for: mainScreen, space: space3)
            XCTAssertNotNil(newSp3)
            XCTAssertNotEqual(newSp3, wpSp3, "关闭 R-18 轮播权限后，后台桌面 3 的受限壁纸必须被自动撤下替换")
            XCTAssertEqual(coord.activeWallpaperId(for: mainScreen, space: space1Inactive), wpSp1, "安全桌面 1 应保持原壁纸不变")
            XCTAssertEqual(coord.activeWallpaperId(for: mainScreen, space: space2Active), switchedSp2, "安全桌面 2 应保持原壁纸不变")
        }
    }

    func testSkeletonBreathingMathContinuityAndWaveStagger() {
        // 1. 呼吸周期边界与波峰波谷极值校验
        let t0: TimeInterval = 100.0
        XCTAssertEqual(SkeletonBreathingMath.breathIntensity(at: t0, phaseDelay: t0), 0.0, accuracy: 1e-6)
        XCTAssertEqual(
            SkeletonBreathingMath.breathIntensity(at: t0 + SkeletonBreathingMath.breathPeriod * 0.5, phaseDelay: t0),
            1.0,
            accuracy: 1e-6
        )
        XCTAssertEqual(
            SkeletonBreathingMath.breathIntensity(at: t0 + SkeletonBreathingMath.breathPeriod, phaseDelay: t0),
            0.0,
            accuracy: 1e-6
        )

        // 2. 空间卡片错峰相位差应产生可感知的不同呼吸强度，形成网格波浪
        let sampleT: TimeInterval = 24.35
        let card0 = SkeletonBreathingMath.breathIntensity(at: sampleT, phaseDelay: 0.0)
        let card2 = SkeletonBreathingMath.breathIntensity(at: sampleT, phaseDelay: 0.28)
        XCTAssertGreaterThan(abs(card0 - card2), 0.15, "相邻错峰骨架卡片应呈现清晰可见的呼吸波浪相位差")

        // 3. 对角流光扫掠中心范围与多阶段胶囊跑马灯聚光接力校验
        for step in 0...40 {
            let t = Double(step) * 0.09
            let b = SkeletonBreathingMath.breathIntensity(at: t, phaseDelay: 0.14)
            let s = SkeletonBreathingMath.shimmerCenter(at: t, phaseDelay: 0.14)
            XCTAssertTrue((0.0...1.0).contains(b))
            XCTAssertTrue((-0.65...1.65).contains(s))
        }

        let stage0AtZero = SkeletonBreathingMath.stageSpotlightIntensity(at: 0.0, stageIndex: 0, totalStages: 3)
        let stage1AtZero = SkeletonBreathingMath.stageSpotlightIntensity(at: 0.0, stageIndex: 1, totalStages: 3)
        XCTAssertEqual(stage0AtZero, 1.0, accuracy: 1e-6)
        XCTAssertLessThan(stage1AtZero, 0.2, "跑马灯聚光在 t=0 聚焦第 0 阶段时，相邻阶段应保持柔和低亮形成接力对比")
    }

    // MARK: - 25. 外部监听目录图片删除移至废纸篓、放回元数据恢复、仅移除引用防重扫与权限失败保护测试

    @MainActor
    func testExternalFolderWallpaperTrashAndReferenceRemoval() async throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("aurawall_ext_trash_test_\(UUID().uuidString)", isDirectory: true)
        let subDir = tempRoot.appendingPathComponent("AnimeSub", isDirectory: true)
        let lockedDir = tempRoot.appendingPathComponent("ReadOnlySub", isDirectory: true)
        try fm.createDirectory(at: subDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: lockedDir, withIntermediateDirectories: true)

        var recordedTrashCleanups: [URL] = []
        defer {
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: lockedDir.path)
            try? fm.removeItem(at: tempRoot)
            for trashed in recordedTrashCleanups {
                try? fm.removeItem(at: trashed)
            }
        }

        func writeUniquePNG(to url: URL, r: UInt8, g: UInt8, b: UInt8) throws {
            let width = 32
            let height = 20
            var pixels = [UInt8](repeating: 255, count: width * height * 4)
            for idx in 0..<(width * height) {
                pixels[idx * 4 + 0] = r &+ UInt8(idx % 17)
                pixels[idx * 4 + 1] = g &+ UInt8((idx / 3) % 19)
                pixels[idx * 4 + 2] = b &+ UInt8((idx / 7) % 23)
                pixels[idx * 4 + 3] = 255
            }
            let data = Data(pixels)
            let provider = CGDataProvider(data: data as CFData)!
            let cgImg = CGImage(
                width: width,
                height: height,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                provider: provider,
                decode: nil,
                shouldInterpolate: false,
                intent: .defaultIntent
            )!
            let rep = NSBitmapImageRep(cgImage: cgImg)
            let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
            try png.write(to: url)
        }

        let fileA = subDir.appendingPathComponent("ext_trash_target.png")
        let fileB = tempRoot.appendingPathComponent("ext_remove_ref_only.png")
        let fileC = tempRoot.appendingPathComponent("ext_batch_1.png")
        let fileD = tempRoot.appendingPathComponent("ext_batch_2.png")
        let fileLocked = lockedDir.appendingPathComponent("ext_locked.png")

        try writeUniquePNG(to: fileA, r: 40, g: 120, b: 210)
        try writeUniquePNG(to: fileB, r: 190, g: 60, b: 130)
        try writeUniquePNG(to: fileC, r: 50, g: 180, b: 90)
        try writeUniquePNG(to: fileD, r: 210, g: 150, b: 40)
        try writeUniquePNG(to: fileLocked, r: 90, g: 90, b: 160)

        let customMeta = MetadataCenterService.makeInMemoryForTesting()
        let coord = AppCoordinator(inMemoryOnly: true, customMetadataCenter: customMeta)

        coord.addWatchedFolder(url: tempRoot)
        let folder = try XCTUnwrap(coord.watchedFolders.first)

        // 等待异步扫描外部监听目录完成（5 张外部图片）
        for _ in 0..<60 {
            if coord.wallpapers.count == 5 { break }
            try await Task.sleep(nanoseconds: 40_000_000)
        }
        XCTAssertEqual(coord.wallpapers.count, 5, "外部目录应成功索引 5 张测试图片")
        XCTAssertEqual(folder.indexedCount, 5)

        let itemA = try XCTUnwrap(coord.wallpapers.first(where: { $0.fileURL.lastPathComponent == "ext_trash_target.png" }))
        XCTAssertEqual(itemA.storageType, .external)
        coord.toggleFavorite(itemA)
        coord.addManualTag("珍藏奇幻世界", to: itemA)
        coord.selectedSection = .folderSubgroup(folder.id, "AnimeSub")

        // 1. 删除外部目录图片并移至废纸篓：原文件从原目录消失、移入废纸篓、子目录变空自动回退父目录、不写入忽略列表
        let trashedOk = coord.deleteWallpaper(itemA, moveFileToTrash: true)
        recordedTrashCleanups.append(contentsOf: coord.lastTrashedItemURLs)
        XCTAssertTrue(trashedOk, "外部目录可写文件应成功移至废纸篓")
        XCTAssertFalse(fm.fileExists(atPath: fileA.path), "外部目录原路径上的图片文件应已被移走")
        let trashedURLA = try XCTUnwrap(coord.lastTrashedItemURLs.first, "应记录真实移入废纸篓后的目标 URL")
        XCTAssertTrue(fm.fileExists(atPath: trashedURLA.path), "文件应真实存在于 macOS 废纸篓中，支持随时放回还原")
        XCTAssertEqual(coord.wallpapers.count, 4)
        XCTAssertEqual(folder.indexedCount, 4, "删除外部图片后所属监听目录 indexedCount 应立即减 1")
        XCTAssertEqual(coord.selectedSection, .folder(folder.id), "子目录最后一张图片被删空后应自动平滑回退至父监听目录视图")
        XCTAssertTrue(coord.mergedIgnoredExternalRecords.isEmpty, "移入废纸篓不应污染外部忽略列表，以便用户从废纸篓放回原处后可重新入库")

        // 2. 模拟用户从 macOS 废纸篓「放回原处」并触发重扫：不仅正常重新入库，且收藏与手动标签应从 MetadataCenter 秒级无损恢复
        try fm.moveItem(at: trashedURLA, to: fileA)
        coord.syncSingleWatchedFolder(folder, silent: true)
        for _ in 0..<60 {
            if coord.wallpapers.count == 5 { break }
            try await Task.sleep(nanoseconds: 40_000_000)
        }
        XCTAssertEqual(coord.wallpapers.count, 5, "从废纸篓放回原处的外部图片重扫后应自动重新入库")
        let restoredA = try XCTUnwrap(coord.wallpapers.first(where: { $0.fileURL.lastPathComponent == "ext_trash_target.png" }))
        XCTAssertTrue(restoredA.isFavorite, "放回原处重扫后应从元数据中心自动恢复收藏状态")
        XCTAssertTrue(restoredA.tags.contains(where: { $0.name == "珍藏奇幻世界" }), "放回原处重扫后应从元数据中心自动恢复手动标签")

        // 3. 仅从图库移除外部目录图片引用（保留磁盘原文件）：原文件完好保留，且再次重扫不会死灰复燃
        let itemB = try XCTUnwrap(coord.wallpapers.first(where: { $0.fileURL.lastPathComponent == "ext_remove_ref_only.png" }))
        coord.removeExternalWallpaperReference(itemB)
        XCTAssertTrue(fm.fileExists(atPath: fileB.path), "仅移除引用时外部目录磁盘原文件必须完好保留")
        XCTAssertEqual(coord.wallpapers.count, 4)
        XCTAssertEqual(folder.indexedCount, 4)
        XCTAssertFalse(coord.mergedIgnoredExternalRecords.isEmpty)

        coord.syncSingleWatchedFolder(folder, silent: true)
        try await Task.sleep(nanoseconds: 180_000_000)
        XCTAssertEqual(coord.wallpapers.count, 4, "仅移除引用的外部图片在重扫目录时不得自动复活")

        // 恢复隐藏引用并重扫后应可重新找回
        coord.resetMergedIgnoredExternalRecords(resyncNow: true)
        for _ in 0..<60 {
            if coord.wallpapers.count == 5 { break }
            try await Task.sleep(nanoseconds: 40_000_000)
        }
        XCTAssertEqual(coord.wallpapers.count, 5, "清空外部隐藏引用并重扫后应恢复索引该图片")

        // 4. 权限受限目录无法移入废纸篓时的安全保护：不得误删图库记录，并提示错误
        let lockedItem = try XCTUnwrap(coord.wallpapers.first(where: { $0.fileURL.lastPathComponent == "ext_locked.png" }))
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: lockedDir.path)
        let failedTrash = coord.deleteWallpaper(lockedItem, moveFileToTrash: true)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: lockedDir.path)
        if !failedTrash {
            // 非 root 普通用户环境下父目录 0555 会阻止 trashItem，此时图库记录必须完好保留
            XCTAssertTrue(coord.wallpapers.contains(where: { $0.id == lockedItem.id }), "外部原文件移入废纸篓失败时不得误删图库记录")
            XCTAssertTrue(coord.toastMessage?.contains("无法将外部目录原文件移至废纸篓") == true)
        }

        // 5. 多选批量删除外部目录图片并移至废纸篓 + 查重视图强制移至废纸篓
        let itemC = try XCTUnwrap(coord.wallpapers.first(where: { $0.fileURL.lastPathComponent == "ext_batch_1.png" }))
        let itemD = try XCTUnwrap(coord.wallpapers.first(where: { $0.fileURL.lastPathComponent == "ext_batch_2.png" }))
        let batchDeleted = coord.deleteWallpapers([itemC, itemD], moveFilesToTrash: true)
        recordedTrashCleanups.append(contentsOf: coord.lastTrashedItemURLs)
        XCTAssertEqual(batchDeleted, 2)
        XCTAssertFalse(fm.fileExists(atPath: fileC.path))
        XCTAssertFalse(fm.fileExists(atPath: fileD.path))

        // 即使全局查重淘汰策略为 keepExternalFiles，查重单图菜单强制 forceMoveToTrash: true 也必须能删除外部原文件
        coord.duplicateDisposalPolicy = .keepExternalFiles
        coord.trashSingleWallpaperFromDuplicateView(restoredA, forceMoveToTrash: true)
        recordedTrashCleanups.append(contentsOf: coord.lastTrashedItemURLs)
        XCTAssertFalse(fm.fileExists(atPath: fileA.path), "查重单图右键选择直接删除原文件时应无视 keepExternalFiles 策略将外部原文件移至废纸篓")
    }

    // MARK: - 35. 轮播壁纸设备分辨率自适应阶梯过滤、macOS HiDPI 物理像素防虚高与全轮播路径测试

    @MainActor
    func testDeviceAdaptiveResolutionFilteringAndHiDPICapping() throws {
        // 0. 校验新增 UI SF Symbol 图标非空有效
        XCTAssertNotNil(NSImage(systemSymbolName: "sparkles.tv", accessibilityDescription: nil))

        // 1. 验证各设备分辨率档位对应的最低壁纸清晰度阶梯（5K+ -> 4K, 4K -> 2K, 2K -> 1080P, 1080P -> 1080P, SD -> SD）
        XCTAssertEqual(ResolutionTier.uhd5K.minimumAdaptiveWallpaperTier, .uhd4K)
        XCTAssertEqual(ResolutionTier.uhd4K.minimumAdaptiveWallpaperTier, .qhd)
        XCTAssertEqual(ResolutionTier.qhd.minimumAdaptiveWallpaperTier, .fhd)
        XCTAssertEqual(ResolutionTier.fhd.minimumAdaptiveWallpaperTier, .fhd)
        XCTAssertEqual(ResolutionTier.sd.minimumAdaptiveWallpaperTier, .sd)

        // 2. 验证 macOS HiDPI 2x 超采样虚拟帧缓冲下的真实物理面板像素封顶保护
        // 场景 A：物理 4K 显示器 (3840×2160) 开启「看起来像 2560×1440」HiDPI，产生 5120×2880 虚拟 backing 帧缓冲 -> 必须精准识别为 4K 屏 (最低 2K)，绝不误判为 5K+ 误杀 2K 壁纸
        let scaled4KMonitor = ConnectedScreenInfo(
            id: "1_4K_HiDPI",
            localizedName: "27-inch 4K Scaled",
            pixelWidth: 5120,
            pixelHeight: 2880,
            nativePixelWidth: 3840,
            nativePixelHeight: 2160,
            isBuiltIn: false
        )
        XCTAssertEqual(scaled4KMonitor.resolutionTier, .uhd4K)
        XCTAssertEqual(scaled4KMonitor.minimumAdaptiveWallpaperTier, .qhd)
        XCTAssertEqual(scaled4KMonitor.aspectCategory, .standardLandscape)

        // 场景 B：物理 2K 15 寸 MacBook Air (2880×1864) 开启「更多空间」HiDPI，产生 3840×2486 虚拟帧缓冲 -> 必须精准识别为 2K 屏 (最低 1080P)，绝不误判为 4K 误杀 1080P 壁纸
        let scaled2KMacBook = ConnectedScreenInfo(
            id: "2_MBA15_MoreSpace",
            localizedName: "Built-in Liquid Retina",
            pixelWidth: 3840,
            pixelHeight: 2486,
            nativePixelWidth: 2880,
            nativePixelHeight: 1864,
            isBuiltIn: true
        )
        XCTAssertEqual(scaled2KMacBook.resolutionTier, .qhd)
        XCTAssertEqual(scaled2KMacBook.minimumAdaptiveWallpaperTier, .fhd)

        // 场景 C：竖屏旋转 90° 的物理 4K 副屏 (framePx: 2880×5120, native: 3840×2160) -> 保持竖屏画幅且定级为 4K 屏
        let rotatedPortrait4K = ConnectedScreenInfo(
            id: "3_Portrait_4K",
            localizedName: "Dell 4K Vertical",
            pixelWidth: 2880,
            pixelHeight: 5120,
            nativePixelWidth: 3840,
            nativePixelHeight: 2160,
            isBuiltIn: false
        )
        XCTAssertEqual(rotatedPortrait4K.aspectCategory, .portrait)
        XCTAssertEqual(rotatedPortrait4K.resolutionTier, .uhd4K)
        XCTAssertEqual(rotatedPortrait4K.minimumAdaptiveWallpaperTier, .qhd)

        // 场景 D：真 5K Apple Studio Display (物理原生即 5120×2880) -> 定级 5K+，最低 4K
        let studioDisplay5K = ConnectedScreenInfo(
            id: "4_StudioDisplay",
            localizedName: "Studio Display",
            pixelWidth: 5120,
            pixelHeight: 2880,
            nativePixelWidth: 5120,
            nativePixelHeight: 2880,
            isBuiltIn: false
        )
        XCTAssertEqual(studioDisplay5K.resolutionTier, .uhd5K)
        XCTAssertEqual(studioDisplay5K.minimumAdaptiveWallpaperTier, .uhd4K)

        let screen1080P = ConnectedScreenInfo(
            id: "5_FHD",
            localizedName: "1080P Portable",
            pixelWidth: 1920,
            pixelHeight: 1080,
            isBuiltIn: false
        )
        let screenSD = ConnectedScreenInfo(
            id: "6_SD",
            localizedName: "Compact Aux",
            pixelWidth: 1280,
            pixelHeight: 800,
            isBuiltIn: false
        )

        // 3. 构造涵盖 SD / 1080P / 2K / 4K / 5K+ 五档清晰度的标准横屏壁纸集
        let wpSD = WallpaperItem(title: "SD老图", filePath: "/tmp/res_sd.jpg", fileHash: "h_res_sd", pixelWidth: 1366, pixelHeight: 768, brightness: .light)
        let wp1080P = WallpaperItem(title: "1080P壁纸", filePath: "/tmp/res_fhd.jpg", fileHash: "h_res_fhd", pixelWidth: 1920, pixelHeight: 1080, brightness: .light, isFavorite: true)
        let wp2K = WallpaperItem(title: "2K壁纸", filePath: "/tmp/res_2k.jpg", fileHash: "h_res_2k", pixelWidth: 2560, pixelHeight: 1440, brightness: .light, isFavorite: true)
        let wp4K = WallpaperItem(title: "4K壁纸", filePath: "/tmp/res_4k.jpg", fileHash: "h_res_4k", pixelWidth: 3840, pixelHeight: 2160, brightness: .light, isFavorite: true)
        let wp5K = WallpaperItem(title: "5K壁纸", filePath: "/tmp/res_5k.jpg", fileHash: "h_res_5k", pixelWidth: 5120, pixelHeight: 2880, brightness: .light)
        let allWallpapers = [wpSD, wp1080P, wp2K, wp4K, wp5K]

        // 新建规则默认 enforceResolutionCheck 必须为 true
        let defaultAdaptiveRule = ScheduleRuleItem(
            name: "日间明亮清新",
            priority: 0,
            targetType: .smartFilter,
            smartFilter: SmartFilterCriteria(brightnessLevels: [.light])
        )
        XCTAssertTrue(defaultAdaptiveRule.enforceResolutionCheck, "新建或模板规则应默认开启设备分辨率自适应过滤")

        // 4K 设备 -> 严格保留 ≥ 2K (2K / 4K / 5K+)，剔除 1080P 与 SD
        XCTAssertEqual(
            Set(RuleEngine.candidateWallpapers(for: defaultAdaptiveRule, screen: scaled4KMonitor, allWallpapers: allWallpapers, albums: [], checkFileExistence: false).map(\.id)),
            Set([wp2K.id, wp4K.id, wp5K.id])
        )
        // 2K 设备 -> 严格保留 ≥ 1080P (1080P / 2K / 4K / 5K+)，剔除 SD
        XCTAssertEqual(
            Set(RuleEngine.candidateWallpapers(for: defaultAdaptiveRule, screen: scaled2KMacBook, allWallpapers: allWallpapers, albums: [], checkFileExistence: false).map(\.id)),
            Set([wp1080P.id, wp2K.id, wp4K.id, wp5K.id])
        )
        // 5K+ 设备 -> 严格保留 ≥ 4K (4K / 5K+)，剔除 2K / 1080P / SD
        XCTAssertEqual(
            Set(RuleEngine.candidateWallpapers(for: defaultAdaptiveRule, screen: studioDisplay5K, allWallpapers: allWallpapers, albums: [], checkFileExistence: false).map(\.id)),
            Set([wp4K.id, wp5K.id])
        )
        // 1080P 设备 -> 保留 ≥ 1080P，剔除 SD
        XCTAssertEqual(
            Set(RuleEngine.candidateWallpapers(for: defaultAdaptiveRule, screen: screen1080P, allWallpapers: allWallpapers, albums: [], checkFileExistence: false).map(\.id)),
            Set([wp1080P.id, wp2K.id, wp4K.id, wp5K.id])
        )
        // SD 小副屏 -> 全保留
        XCTAssertEqual(
            RuleEngine.candidateWallpapers(for: defaultAdaptiveRule, screen: screenSD, allWallpapers: allWallpapers, albums: [], checkFileExistence: false).count,
            5
        )

        // 4. 验证阶梯式逐级优雅降级：当 5K+ 屏幕在无 4K 图的池 [SD, 1080P, 2K] 中抽图时，只退一档选 [2K]，绝不混入 1080P 和 SD！
        XCTAssertEqual(
            RuleEngine.candidateWallpapers(for: defaultAdaptiveRule, screen: studioDisplay5K, allWallpapers: [wpSD, wp1080P, wp2K], albums: [], checkFileExistence: false).map(\.id),
            [wp2K.id]
        )
        // 当 4K 屏幕在无 2K 图的池 [SD, 1080P] 中抽图时，只退一档选 [1080P]，依然剔除 SD！
        XCTAssertEqual(
            RuleEngine.candidateWallpapers(for: defaultAdaptiveRule, screen: scaled4KMonitor, allWallpapers: [wpSD, wp1080P], albums: [], checkFileExistence: false).map(\.id),
            [wp1080P.id]
        )

        // 5. 验证用户在规则中显式锁定固定清晰度胶囊（如在 4K 屏上显式指定 ≥ 1080P，或在 2K 屏上显式指定 ≥ 4K）时，严格尊重用户显式意图
        let explicit1080Rule = ScheduleRuleItem(
            name: "显式1080P+",
            priority: 10,
            targetType: .smartFilter,
            smartFilter: SmartFilterCriteria(minimumResolution: .fhd),
            enforceResolutionCheck: true
        )
        XCTAssertEqual(
            Set(RuleEngine.candidateWallpapers(for: explicit1080Rule, screen: scaled4KMonitor, allWallpapers: allWallpapers, albums: [], checkFileExistence: false).map(\.id)),
            Set([wp1080P.id, wp2K.id, wp4K.id, wp5K.id])
        )

        // 6. 验证默认兜底池 (rule == nil) 与直连一键轮播模式 (.allWallpapers / .favoritesOnly / .customPlaylist) 同样按设备分辨率过滤
        XCTAssertEqual(
            Set(RuleEngine.candidateWallpapers(for: nil, screen: scaled4KMonitor, allWallpapers: allWallpapers, albums: [], fallbackFollowAppearance: false, fallbackEnforceResolution: true, checkFileExistence: false).map(\.id)),
            Set([wp2K.id, wp4K.id, wp5K.id])
        )
        XCTAssertEqual(
            Set(RuleEngine.candidateWallpapersForDirectRotation(mode: .favoritesOnly, customPlaylist: nil, screen: scaled4KMonitor, allWallpapers: allWallpapers, albums: [], checkFileExistence: false).map(\.id)),
            Set([wp2K.id, wp4K.id]),
            "4K 屏幕直连收藏轮播应自动过滤掉 1080P 收藏图，仅保留 ≥2K 收藏图"
        )
        // 规则编辑弹窗实时预览数量必须与实际候选池严格一致
        let preview4K = RuleEngine.previewSmartFilterCandidates(
            smartFilter: defaultAdaptiveRule.smartFilter,
            enforceAspectMatch: true,
            enforceResolutionCheck: true,
            screen: scaled4KMonitor,
            allWallpapers: allWallpapers,
            checkFileExistence: false
        )
        XCTAssertEqual(preview4K.baseMatchedCount, 5)
        XCTAssertEqual(preview4K.effectiveScreenMatchedCount, 3)

        // 7. 验证「所有屏幕同步同一张」在 2K 主屏 + 4K 副屏联屏时自动对齐高分副屏选 ≥2K 壁纸
        let refScreen = AppCoordinator.syncSameReferenceScreen(from: [scaled2KMacBook, scaled4KMonitor])
        XCTAssertEqual(refScreen?.id, scaled4KMonitor.id)

        // 8. 验证存量旧规则一次性平滑升级迁移（首次升级开启，后续尊重用户手动关闭）
        let coord = AppCoordinator(inMemoryOnly: true)
        let legacyRule = ScheduleRuleItem(name: "旧版未勾选规则", priority: 0, enforceResolutionCheck: false)
        coord.modelContext.insert(legacyRule)
        coord.saveStore()

        let suiteName = "com.aurawall.tests.res_migration_\(UUID().uuidString)"
        let isolatedDefaults = UserDefaults(suiteName: suiteName)!
        defer { isolatedDefaults.removePersistentDomain(forName: suiteName) }

        let migratedCount = coord.migrateExistingRulesAdaptiveResolutionIfNeeded(defaults: isolatedDefaults)
        XCTAssertEqual(migratedCount, 1)
        XCTAssertTrue(legacyRule.enforceResolutionCheck, "首次升级迁移应自动为旧规则开启自适应分辨率过滤")

        legacyRule.enforceResolutionCheck = false
        coord.saveStore()
        let secondRunCount = coord.migrateExistingRulesAdaptiveResolutionIfNeeded(defaults: isolatedDefaults)
        XCTAssertEqual(secondRunCount, 0, "迁移仅执行一次，用户后续主动关闭时绝不被二次覆盖")
        XCTAssertFalse(legacyRule.enforceResolutionCheck)
    }

    // MARK: - 27. CloudStorage (OneDrive / FileProvider 云盘域) Code=513 废纸篓拒绝无损回退与同名防覆盖测试

    func testCloudStorageFileProviderTrashFallbackAndCollisionProtection() throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("aurawall_fp_trash_fallback_\(UUID().uuidString)", isDirectory: true)
        let mockCloudDir = tempRoot.appendingPathComponent("OneDrive-个人/图片", isDirectory: true)
        let mockUserTrash = tempRoot.appendingPathComponent("MockUserTrash", isDirectory: true)
        try fm.createDirectory(at: mockCloudDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: mockUserTrash, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let fileName = "[15235]「Death end re;Quest 」崩壊する世界-63950890.png"
        let cloudFile1 = mockCloudDir.appendingPathComponent(fileName)
        try Data("first-edition-bytes".utf8).write(to: cloudFile1)

        // 模拟 macOS FileProvider 私有 Trash 容器拒绝第三方应用访问 (NSCocoaErrorDomain Code=513)
        let simulatedFileProvider513: (URL) throws -> URL? = { url in
            throw NSError(
                domain: NSCocoaErrorDomain,
                code: NSFileWriteNoPermissionError,
                userInfo: [
                    NSURLErrorKey: url,
                    NSLocalizedDescriptionKey: "未能将“\(url.lastPathComponent)”移到废纸篓，因为你没有访问该诊断报告的许可。"
                ]
            )
        }

        // 1. 首次回退移至用户主废纸篓：保持完整原始文件名，原云盘目录文件被干净移出
        let trashed1 = try StorageService.shared.moveItemToTrash(
            cloudFile1,
            fallbackTrashDirectory: mockUserTrash,
            primaryTrashAttempt: simulatedFileProvider513
        )
        XCTAssertFalse(fm.fileExists(atPath: cloudFile1.path), "源云盘目录中的原文件应已移走")
        XCTAssertTrue(fm.fileExists(atPath: trashed1.path), "文件应成功回退移入用户主废纸篓")
        XCTAssertEqual(trashed1.lastPathComponent, fileName, "废纸篓无重名文件时应 100% 保留原始文件名")
        XCTAssertEqual(try Data(contentsOf: trashed1), Data("first-edition-bytes".utf8))

        // 2. 再次移入同名文件：应自动附加时间戳后缀防冲突，绝不覆盖废纸篓中已有的同名旧文件
        let cloudFile2 = mockCloudDir.appendingPathComponent(fileName)
        try Data("second-edition-bytes".utf8).write(to: cloudFile2)
        let trashed2 = try StorageService.shared.moveItemToTrash(
            cloudFile2,
            fallbackTrashDirectory: mockUserTrash,
            primaryTrashAttempt: simulatedFileProvider513
        )
        XCTAssertFalse(fm.fileExists(atPath: cloudFile2.path))
        XCTAssertTrue(fm.fileExists(atPath: trashed2.path))
        XCTAssertNotEqual(trashed1.path, trashed2.path, "同名文件再次移入废纸篓时必须生成不冲突的新文件名")
        XCTAssertEqual(trashed2.pathExtension, "png", "防冲突重命名后仍须保留原文件扩展名")
        XCTAssertEqual(try Data(contentsOf: trashed1), Data("first-edition-bytes".utf8), "废纸篓内既有同名文件绝不可被覆盖破坏")
        XCTAssertEqual(try Data(contentsOf: trashed2), Data("second-edition-bytes".utf8))
    }

    // MARK: - 28. 三级智能视觉焦点定位、防露白裁剪布局与检视栏手动定焦锁定测试

    @MainActor
    func testSmartFocalPointHierarchyAndLayoutClamping() throws {
        // 1. L1 二次元单主角锁眉眼 (minY + 0.45 * height)
        let topAnimeFace = NormalizedTopLeftBox(minX: 0.34, minY: 0.10, maxX: 0.66, maxY: 0.30, confidence: 0.92)
        let focalSingle = ImageAnalyzer.resolveSmartFocalPoint(
            aspect: .portrait,
            animeFaces: [topAnimeFace],
            nativeSignals: .init(),
            hasUprightCharacterPrior: true
        )
        XCTAssertEqual(focalSingle.x, 0.50, accuracy: 0.01)
        XCTAssertEqual(focalSingle.y, 0.10 + 0.20 * 0.45, accuracy: 0.01, "单角色应精准对齐脸框 45% 眉眼高度")

        // 2. L1 双并列主角：水平同排时取加权眉眼质心；上下大跨度（> 0.30）时果断锁定第一主角防双切
        let leftTwin = NormalizedTopLeftBox(minX: 0.15, minY: 0.14, maxX: 0.43, maxY: 0.32, confidence: 0.90)
        let rightTwin = NormalizedTopLeftBox(minX: 0.57, minY: 0.18, maxX: 0.85, maxY: 0.36, confidence: 0.88)
        let focalTwins = ImageAnalyzer.resolveSmartFocalPoint(
            aspect: .portrait,
            animeFaces: [leftTwin, rightTwin],
            nativeSignals: .init(),
            hasUprightCharacterPrior: true
        )
        XCTAssertEqual(focalTwins.x, 0.50, accuracy: 0.03, "并列双主角应取两人水平质心")
        XCTAssertEqual(focalTwins.y, 0.24, accuracy: 0.03)

        let farBottomSecond = NormalizedTopLeftBox(minX: 0.36, minY: 0.72, maxX: 0.62, maxY: 0.88, confidence: 0.86)
        let focalVerticalSplit = ImageAnalyzer.resolveSmartFocalPoint(
            aspect: .portrait,
            animeFaces: [topAnimeFace, farBottomSecond],
            nativeSignals: .init(),
            hasUprightCharacterPrior: true
        )
        XCTAssertLessThan(focalVerticalSplit.y, 0.25, "上下跨度过大无法同框容纳时必须锁定第一主脸，防止取中点把两人脸同时切掉")

        // 3. Vision 左下原点归一化框转换到左上原点零上下翻转
        // Vision 中靠近画面顶部 (y: 0.76 ... 0.94) -> 左上原点应为 (0.06 ... 0.24)
        let visionTopFace = NormalizedTopLeftBox.fromVisionBottomLeftRect(
            CGRect(x: 0.40, y: 0.76, width: 0.20, height: 0.18),
            confidence: 0.95
        )
        let focalNativeFace = ImageAnalyzer.resolveSmartFocalPoint(
            aspect: .portrait,
            animeFaces: [],
            nativeSignals: .init(maxFaceArea: 0.036, faceBoxes: [visionTopFace]),
            hasUprightCharacterPrior: true
        )
        XCTAssertEqual(focalNativeFace.y, 0.06 + 0.18 * 0.45, accuracy: 0.015)

        // 4. L2 头肩骨骼与上半身框回退（背影/侧颜未露正脸）
        let humanUpper = NormalizedTopLeftBox(minX: 0.25, minY: 0.08, maxX: 0.75, maxY: 0.68, confidence: 0.85)
        let focalHumanUpper = ImageAnalyzer.resolveSmartFocalPoint(
            aspect: .portrait,
            animeFaces: [],
            nativeSignals: .init(maxHumanArea: 0.30, humanBoxes: [humanUpper]),
            hasUprightCharacterPrior: true
        )
        XCTAssertEqual(focalHumanUpper.y, 0.08 + 0.60 * 0.26, accuracy: 0.015, "未检出脸部但检出人体框时应锚定上半身头肩区")

        // 5. L3 真实位图 Vision 注意力显著性热力峰值定位（验证顶部发光主体 vs 暗夜底部发光星芒主体零翻转）
        func makeSyntheticSpotlightImage(width: Int, height: Int, normalizedSpotX: CGFloat, normalizedSpotYFromTop: CGFloat) -> CGImage {
            let cs = CGColorSpace(name: CGColorSpace.sRGB)!
            let ctx = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: cs,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )!
            // 纯黑夜空底色
            ctx.setFillColor(red: 0.02, green: 0.02, blue: 0.03, alpha: 1.0)
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

            // CGContext 原点在左下角，因此距离顶部 normalizedSpotYFromTop 对应的 CG y 为 (1 - normY) * height
            let cx = CGFloat(width) * normalizedSpotX
            let cy = CGFloat(height) * (1.0 - normalizedSpotYFromTop)
            for ring in stride(from: 46.0, through: 8.0, by: -6.0) {
                let ratio = CGFloat((50.0 - ring) / 44.0)
                ctx.setFillColor(red: 1.0, green: 0.82 * ratio, blue: 0.25 * ratio, alpha: 1.0)
                ctx.fillEllipse(in: CGRect(x: cx - ring, y: cy - ring, width: ring * 2, height: ring * 2))
            }
            // 高对比十字星芒细节增强 Vision 注意力显著性响应
            ctx.setStrokeColor(red: 1.0, green: 0.98, blue: 0.90, alpha: 1.0)
            ctx.setLineWidth(4.0)
            ctx.move(to: CGPoint(x: cx - 58, y: cy))
            ctx.addLine(to: CGPoint(x: cx + 58, y: cy))
            ctx.move(to: CGPoint(x: cx, y: cy - 58))
            ctx.addLine(to: CGPoint(x: cx, y: cy + 58))
            ctx.strokePath()
            return ctx.makeImage()!
        }

        let topSpotlightCG = makeSyntheticSpotlightImage(width: 360, height: 720, normalizedSpotX: 0.52, normalizedSpotYFromTop: 0.16)
        let topSignals = ImageAnalyzer.extractSpatialFocalSignalsOnly(from: topSpotlightCG)
        let topResolved = ImageAnalyzer.resolveSmartFocalPoint(
            aspect: .portrait,
            animeFaces: [],
            nativeSignals: topSignals,
            hasUprightCharacterPrior: false
        )
        XCTAssertLessThan(topResolved.y, 0.36, "顶部显著主体竖图的焦点应落在上半区")

        // 复刻暗夜上半区纯黑 + 下半区 (y=0.78) 发光星芒少女：即使开启 anime 正立人物先验，纯黑区 0*gain=0 绝不误吸到顶部
        let bottomStarCG = makeSyntheticSpotlightImage(width: 360, height: 720, normalizedSpotX: 0.62, normalizedSpotYFromTop: 0.78)
        let bottomSignals = ImageAnalyzer.extractSpatialFocalSignalsOnly(from: bottomStarCG)
        let bottomResolved = ImageAnalyzer.resolveSmartFocalPoint(
            aspect: .portrait,
            animeFaces: [],
            nativeSignals: bottomSignals,
            hasUprightCharacterPrior: true
        )
        XCTAssertGreaterThan(bottomResolved.y, 0.60, "上半区纯黑、下半区发光主体的竖图焦点必须跟随发光主体落在下半区")

        // 倒躺/卧姿构图先验抑制
        XCTAssertFalse(
            ImageAnalyzer.evaluateUprightCharacterPrior(
                style: .anime,
                wdPrediction: nil,
                nativeSignals: .init(),
                tags: ["1girl", "upside_down"]
            ),
            "含 upside_down 倒躺标签时应关闭顶部正立先验"
        )

        // 6. FocalPointFillLayout 防露白边界钳制与检视栏取景框 1:1 对偶验证
        let box = CGSize(width: 240, height: 150) // 16:10 列表横屏卡片
        let portraitImg = CGSize(width: 1280, height: 2560) // 1:2 竖屏图 -> 缩放后 240 x 480

        // 正常角色头部焦点 y=0.22：焦点 0.22 * 480 = 105.6 对准 box 中心 75 -> minY = -30.6
        let midTopRect = FocalPointFillLayout.computeClampedPlacement(
            boxSize: box,
            imageSize: portraitImg,
            focalPoint: CGPoint(x: 0.5, y: 0.22)
        )
        XCTAssertEqual(midTopRect.width, 240, accuracy: 0.01)
        XCTAssertEqual(midTopRect.height, 480, accuracy: 0.01)
        XCTAssertEqual(midTopRect.minY, -30.6, accuracy: 0.1)
        XCTAssertLessThanOrEqual(midTopRect.minY, 0.0)
        XCTAssertGreaterThanOrEqual(midTopRect.maxY, 150.0)

        // 极端贴顶边缘半脸 y=0.04：理想 minY = 75 - 19.2 = +55.8 > 0，必须严格钳制为 0 贴顶对齐防露黑边
        let extremeTopRect = FocalPointFillLayout.computeClampedPlacement(
            boxSize: box,
            imageSize: portraitImg,
            focalPoint: CGPoint(x: 0.5, y: 0.04)
        )
        XCTAssertEqual(extremeTopRect.minY, 0.0, accuracy: 0.001, "焦点极靠顶时必须贴紧顶边且绝不向下露底色")

        // 极端贴底焦点 y=0.96：必须钳制为 boxH - renderH = -330 防底部露黑边
        let extremeBottomRect = FocalPointFillLayout.computeClampedPlacement(
            boxSize: box,
            imageSize: portraitImg,
            focalPoint: CGPoint(x: 0.5, y: 0.96)
        )
        XCTAssertEqual(extremeBottomRect.minY, -330.0, accuracy: 0.001)
        XCTAssertEqual(extremeBottomRect.maxY, 150.0, accuracy: 0.001)

        // 对偶性校验：检视栏全图 fitRect 上的亮窗归一化区间必须与卡片实际可见比例完全一致
        let fitRect = CGRect(x: 60, y: 10, width: 120, height: 240)
        let cropWin = FocalPointFillLayout.computeVisibleCropWindowInFitRect(
            fitRect: fitRect,
            targetCardAspect: 240.0 / 150.0,
            focalPoint: CGPoint(x: 0.5, y: 0.22)
        )
        let normVisibleStartInCard = (-midTopRect.minY) / midTopRect.height
        let normWinStartInInspector = (cropWin.minY - fitRect.minY) / fitRect.height
        XCTAssertEqual(normVisibleStartInCard, normWinStartInInspector, accuracy: 0.001, "检视栏取景亮窗必须 1:1 映射列表卡片真实可见范围")

        // 7. 手动微调焦点持久化锁定与防后台自动重算覆盖验证
        let coord = AppCoordinator(inMemoryOnly: true)
        let wp = WallpaperItem(
            title: "portrait_manual_lock_test",
            filePath: "/tmp/portrait_manual_lock_test.png",
            fileHash: "focal_lock_hash_\(UUID().uuidString)",
            pixelWidth: 1280,
            pixelHeight: 2560,
            focalPointX: 0.50,
            focalPointY: 0.24
        )
        coord.modelContext.insert(wp)
        coord.saveStore()

        coord.updateManualFocalPoint(for: wp, x: 0.42, y: 0.18, saveImmediately: true)
        XCTAssertTrue(wp.isFocalPointLockedByUser)
        XCTAssertEqual(wp.resolvedFocalPoint.x, 0.42, accuracy: 0.001)
        XCTAssertEqual(wp.resolvedFocalPoint.y, 0.18, accuracy: 0.001)

        // 模拟后台重新跑 AI 分析试图写入新焦点 -> 必须被手动锁拦截
        let overridden = wp.applyDetectedFocalPointIfUnlocked(x: 0.50, y: 0.55)
        XCTAssertFalse(overridden, "用户手动锁定的预览焦点绝不可被后台自动重算覆盖")
        XCTAssertEqual(wp.resolvedFocalPoint.y, 0.18, accuracy: 0.001)
    }

    @MainActor
    func testInspectorFocalPointCancelRollbackAndEscapeGuards() throws {
        let coord = AppCoordinator(inMemoryOnly: true)
        let wpAuto = WallpaperItem(
            title: "focal_cancel_auto_item",
            filePath: "/tmp/focal_cancel_auto_item.png",
            fileHash: "focal_cancel_auto_\(UUID().uuidString)",
            pixelWidth: 1440,
            pixelHeight: 2560,
            focalPointX: 0.50,
            focalPointY: 0.22
        )
        let wpNext = WallpaperItem(
            title: "focal_switch_target_item",
            filePath: "/tmp/focal_switch_target_item.png",
            fileHash: "focal_switch_target_\(UUID().uuidString)",
            pixelWidth: 2560,
            pixelHeight: 1440,
            focalPointX: 0.50,
            focalPointY: 0.50
        )
        coord.modelContext.insert(wpAuto)
        coord.modelContext.insert(wpNext)
        coord.saveStore()
        coord.reloadAllDataFromStore()

        guard let target = coord.wallpapers.first(where: { $0.id == wpAuto.id }) else {
            return XCTFail("未能加载测试壁纸")
        }

        // 1. 未手动锁定的 AI 焦点：进入编辑并拖动准星后点击「取消」 -> 必须完整回滚坐标与未锁定状态
        XCTAssertFalse(target.isFocalPointLockedByUser)
        coord.beginInspectorFocalPointEditing(for: target)
        XCTAssertTrue(coord.isEditingInspectorFocalPoint)
        XCTAssertNotNil(coord.inspectorFocalPointEditSnapshot)

        coord.updateManualFocalPoint(for: target, x: 0.16, y: 0.84, saveImmediately: false)
        XCTAssertTrue(target.isFocalPointLockedByUser)
        XCTAssertEqual(target.resolvedFocalPoint.x, 0.16, accuracy: 0.001)
        XCTAssertEqual(target.resolvedFocalPoint.y, 0.84, accuracy: 0.001)

        coord.cancelInspectorFocalPointEditing()
        XCTAssertFalse(coord.isEditingInspectorFocalPoint)
        XCTAssertNil(coord.inspectorFocalPointEditSnapshot)
        XCTAssertFalse(target.isFocalPointLockedByUser, "取消定焦编辑后必须恢复原本未手动锁定的 AI 智能焦点状态")
        XCTAssertEqual(target.resolvedFocalPoint.x, 0.50, accuracy: 0.001)
        XCTAssertEqual(target.resolvedFocalPoint.y, 0.22, accuracy: 0.001)

        // 2. 点击「完成」确认微调后，再次进入编辑拖动并点击「取消」 -> 必须回滚至上次确认保存的手动定焦点
        coord.beginInspectorFocalPointEditing(for: target)
        coord.updateManualFocalPoint(for: target, x: 0.44, y: 0.19, saveImmediately: false)
        coord.commitInspectorFocalPointEditing()
        XCTAssertFalse(coord.isEditingInspectorFocalPoint)
        XCTAssertTrue(target.isFocalPointLockedByUser)
        XCTAssertEqual(target.resolvedFocalPoint.x, 0.44, accuracy: 0.001)
        XCTAssertEqual(target.resolvedFocalPoint.y, 0.19, accuracy: 0.001)

        coord.beginInspectorFocalPointEditing(for: target)
        coord.updateManualFocalPoint(for: target, x: 0.78, y: 0.72, saveImmediately: false)
        coord.cancelInspectorFocalPointEditing()
        XCTAssertTrue(target.isFocalPointLockedByUser, "原本已手动定焦的壁纸取消二次编辑后应保留上次锁定的焦点")
        XCTAssertEqual(target.resolvedFocalPoint.x, 0.44, accuracy: 0.001)
        XCTAssertEqual(target.resolvedFocalPoint.y, 0.19, accuracy: 0.001)

        // 3. 编辑中直接切换选中另一张壁纸 -> 自动提交保存上一张壁纸的焦点并退出编辑态
        coord.beginInspectorFocalPointEditing(for: target)
        coord.updateManualFocalPoint(for: target, x: 0.36, y: 0.28, saveImmediately: false)
        coord.selectedWallpaperId = wpNext.id
        XCTAssertFalse(coord.isEditingInspectorFocalPoint)
        XCTAssertEqual(target.resolvedFocalPoint.x, 0.36, accuracy: 0.001)
        XCTAssertEqual(target.resolvedFocalPoint.y, 0.28, accuracy: 0.001)

        // 4. Esc 快捷键取消定焦的安全门禁分层校验（避让 Quick Look、Sheet 弹窗、输入框焦点与修饰键）
        let ql = QuickLookPreviewCoordinator()
        ql.coordinator = coord
        coord.selectedSection = .allWallpapers
        coord.isShowingInspector = true

        let hostWin = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1200, height: 700),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        hostWin.isReleasedWhenClosed = false
        defer { hostWin.close() }

        // 非编辑态下按 Esc 不拦截
        XCTAssertFalse(ql.canCancelInspectorFocalPointEditingWithEscape(in: hostWin, panelVisibleOverride: false))

        // 开启定焦编辑后按纯 Esc 允许拦截取消
        coord.beginInspectorFocalPointEditing(for: target)
        XCTAssertTrue(ql.canCancelInspectorFocalPointEditingWithEscape(in: hostWin, panelVisibleOverride: false))

        // Quick Look 面板打开时第一下 Esc 必须优先关闭 Quick Look，不可取消底部定焦
        XCTAssertFalse(ql.canCancelInspectorFocalPointEditingWithEscape(in: hostWin, panelVisibleOverride: true))

        // 长按重复或携带 ⌘/⌥/⌃ 修饰键不拦截
        XCTAssertFalse(ql.canCancelInspectorFocalPointEditingWithEscape(isARepeat: true, in: hostWin, panelVisibleOverride: false))
        XCTAssertFalse(ql.canCancelInspectorFocalPointEditingWithEscape(modifierFlags: [.command], in: hostWin, panelVisibleOverride: false))

        // 存在阻塞型子 Sheet 或图片搜原图 Sheet 时按 Esc 必须让位给顶层 Sheet 关闭
        let sheetToken = ql.pushBlockingModalSheet()
        XCTAssertFalse(ql.canCancelInspectorFocalPointEditingWithEscape(in: hostWin, panelVisibleOverride: false))
        ql.popBlockingModalSheet(id: sheetToken)
        XCTAssertTrue(ql.canCancelInspectorFocalPointEditingWithEscape(in: hostWin, panelVisibleOverride: false))

        coord.searchingOriginalWallpaper = target
        XCTAssertFalse(ql.canCancelInspectorFocalPointEditingWithEscape(in: hostWin, panelVisibleOverride: false))
        coord.searchingOriginalWallpaper = nil

        // 文本输入框获得焦点时按 Esc 不拦截
        let tf = NSTextField(frame: NSRect(x: 10, y: 10, width: 160, height: 24))
        tf.isEditable = true
        hostWin.contentView?.addSubview(tf)
        _ = hostWin.makeFirstResponder(tf)
        XCTAssertFalse(ql.canCancelInspectorFocalPointEditingWithEscape(in: hostWin, panelVisibleOverride: false))
        _ = hostWin.makeFirstResponder(nil)
        XCTAssertTrue(ql.canCancelInspectorFocalPointEditingWithEscape(in: hostWin, panelVisibleOverride: false))

        coord.cancelInspectorFocalPointEditing()
    }

    // MARK: - 34. 列表与多列自适应网格二维方向键（↑/↓ 上下跨行同列框选 + ←/→ 左右相邻框选）验证

    @MainActor
    func testTwoDimensionalGridArrowKeyNavigationAndColumnProbe() throws {
        // 1. 自适应列数纯函数解算校验
        // 4 列典型画廊：4 * 240 + 3 * 16 = 1008 <= 1024 < 5 * 240 + 4 * 16 = 1264
        XCTAssertEqual(
            QuickLookPreviewCoordinator.adaptiveGridColumnCount(
                containerWidth: 1024,
                minItemWidth: 240,
                spacing: 16
            ),
            4
        )
        // 放大卡片至 320pt：3 * 320 + 2 * 16 = 992 <= 1024 < 4 * 320 + 3 * 16 = 1328 -> 3 列
        XCTAssertEqual(
            QuickLookPreviewCoordinator.adaptiveGridColumnCount(
                containerWidth: 1024,
                minItemWidth: 320,
                spacing: 16
            ),
            3
        )
        // 筛选竖屏壁纸（effectiveMinW = 240 * 0.72 = 172.8）：5 * 172.8 + 4 * 16 = 928 <= 1024 < 1116.8 -> 5 列
        XCTAssertEqual(
            QuickLookPreviewCoordinator.adaptiveGridColumnCount(
                containerWidth: 1024,
                minItemWidth: 240 * 0.72,
                spacing: 16
            ),
            5
        )

        // 2. 二维网格目标索引纯函数校验（10 项、每行 4 列：[0,1,2,3], [4,5,6,7], [8,9]）
        // 首行按 ↑ 必须严格停驻原位（nil），绝不误变成向左框选！
        XCTAssertNil(
            QuickLookPreviewCoordinator.computeGridNavigationIndex(
                currentIndex: 2,
                itemCount: 10,
                columns: 4,
                direction: .up
            ),
            "位于首行按上箭头必须停驻原位，不得误变成向左框选"
        )
        // 末行第 1 列（index 8）按 ↓ 必须严格停驻原位（nil），绝不误变成向右框选 index 9！
        XCTAssertNil(
            QuickLookPreviewCoordinator.computeGridNavigationIndex(
                currentIndex: 8,
                itemCount: 10,
                columns: 4,
                direction: .down
            ),
            "位于最后一行按下箭头必须停驻原位，不得误变成向右框选"
        )
        // 中间行同列上下框选：index 5 (第2行第2列) ↑ -> index 1 (第1行第2列)，↓ -> index 9 (第3行第2列)
        XCTAssertEqual(
            QuickLookPreviewCoordinator.computeGridNavigationIndex(
                currentIndex: 5,
                itemCount: 10,
                columns: 4,
                direction: .up
            ),
            1
        )
        XCTAssertEqual(
            QuickLookPreviewCoordinator.computeGridNavigationIndex(
                currentIndex: 5,
                itemCount: 10,
                columns: 4,
                direction: .down
            ),
            9
        )
        // 倒数第二行右侧（index 7，第2行第4列）按下箭头落入不满列短尾末行 [8, 9] -> 自动吸附至末行最后一项 index 9
        XCTAssertEqual(
            QuickLookPreviewCoordinator.computeGridNavigationIndex(
                currentIndex: 7,
                itemCount: 10,
                columns: 4,
                direction: .down
            ),
            9
        )

        // 3. 画廊协调器与 QuickLookPreviewCoordinator 四方向键联动、输入框避让及动态变列验证
        let coord = AppCoordinator(inMemoryOnly: true)
        let ql = QuickLookPreviewCoordinator()
        ql.attach(to: coord)
        defer { ql.detach() }

        let baseDate = Date()
        var items: [WallpaperItem] = []
        for idx in 0..<10 {
            let wp = WallpaperItem(
                title: "GridNav_\(idx)",
                filePath: "/tmp/grid_nav_\(idx).png",
                fileHash: "grid_nav_hash_\(idx)_\(UUID().uuidString)",
                pixelWidth: 3840,
                pixelHeight: 2160,
                styleCategory: .anime,
                isAnalyzed: true
            )
            // 确保按 newest 排序顺序严格为 items[0]...items[9]
            wp.createdAt = baseDate.addingTimeInterval(TimeInterval(-idx * 10))
            coord.modelContext.insert(wp)
            items.append(wp)
        }
        try coord.modelContext.save()
        coord.reloadAllDataFromStore()
        coord.selectedSection = .allWallpapers
        coord.sortOrder = .newest
        coord.gridCardMinWidth = 240
        coord.measuredGalleryGridInnerWidth = 1024 // 4 列布局

        XCTAssertEqual(coord.filteredWallpapers.map(\.id), items.map(\.id))
        XCTAssertEqual(coord.activeGalleryGridColumnCount, 4)

        let hostWin = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1280, height: 800),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        hostWin.isReleasedWhenClosed = false
        defer { hostWin.close() }

        let searchField = NSTextField(frame: NSRect(x: 0, y: 0, width: 200, height: 28))
        searchField.isEditable = true
        hostWin.contentView?.addSubview(searchField)

        // 未选中任何卡片时，上下左右方向键均不拦截（保留原生滚动）
        coord.selectedWallpaperId = nil
        XCTAssertFalse(ql.canNavigateSelectionWithArrows(keyCode: QuickLookPreviewCoordinator.KeyCode.downArrow, in: hostWin))
        XCTAssertFalse(ql.canNavigateSelectionWithArrows(keyCode: QuickLookPreviewCoordinator.KeyCode.upArrow, in: hostWin))

        // 选中第 1 行第 2 列（items[1]）后，四方向键均允许响应；但当搜索框聚焦时立即避让
        coord.selectedWallpaperId = items[1].id
        XCTAssertTrue(ql.canNavigateSelectionWithArrows(keyCode: QuickLookPreviewCoordinator.KeyCode.downArrow, in: hostWin))
        XCTAssertTrue(ql.canNavigateSelectionWithArrows(keyCode: QuickLookPreviewCoordinator.KeyCode.upArrow, in: hostWin))
        XCTAssertTrue(hostWin.makeFirstResponder(searchField))
        XCTAssertFalse(ql.canNavigateSelectionWithArrows(keyCode: QuickLookPreviewCoordinator.KeyCode.downArrow, in: hostWin))
        hostWin.makeFirstResponder(nil)

        let baseScrollToken = coord.keyboardScrollTargetToken
        // 首行按 ↑ 不移动
        XCTAssertFalse(ql.navigatePreviewSelection(direction: .up))
        XCTAssertEqual(coord.selectedWallpaperId, items[1].id)
        XCTAssertEqual(coord.keyboardScrollTargetToken, baseScrollToken)

        // 按 ↓ 向下跨 1 行（+4）精准框选第 2 行第 2 列 items[5]
        XCTAssertTrue(ql.navigatePreviewSelection(direction: .down))
        XCTAssertEqual(coord.selectedWallpaperId, items[5].id)
        XCTAssertEqual(coord.keyboardScrollTargetToken, baseScrollToken + 1)

        // 按 → 向右框选第 2 行第 3 列 items[6]
        XCTAssertTrue(ql.navigatePreviewSelection(direction: .right))
        XCTAssertEqual(coord.selectedWallpaperId, items[6].id)

        // 按 ↓ 落向短尾第 3 行 [items[8], items[9]] -> 吸附至 items[9]
        XCTAssertTrue(ql.navigatePreviewSelection(direction: .down))
        XCTAssertEqual(coord.selectedWallpaperId, items[9].id)

        // 已在末行再按 ↓ -> 保持不动，绝不跨列乱跳
        XCTAssertFalse(ql.navigatePreviewSelection(direction: .down))
        XCTAssertEqual(coord.selectedWallpaperId, items[9].id)

        // 模拟用户点击顶栏「+」将卡片放大至 320pt（同一窗口宽度下自动变为 3 列：[0,1,2], [3,4,5], [6,7,8], [9]）
        coord.gridCardMinWidth = 320
        XCTAssertEqual(coord.activeGalleryGridColumnCount, 3)
        // 从 items[9]（第 4 行第 1 列）按 ↑ 应跳至第 3 行第 1 列 items[6]（9 - 3 = 6）
        XCTAssertTrue(ql.navigatePreviewSelection(direction: .up))
        XCTAssertEqual(coord.selectedWallpaperId, items[6].id)
        // 再按 ↑ 应跳至第 2 行第 1 列 items[3]（6 - 3 = 3）
        XCTAssertTrue(ql.navigatePreviewSelection(direction: .up))
        XCTAssertEqual(coord.selectedWallpaperId, items[3].id)

        // 4. 验证真实 NSHostingView 挂载 WallpaperGridView 时 GridContainerWidthProbe 自动回填实测网格内宽
        coord.measuredGalleryGridInnerWidth = 0
        coord.gridCardMinWidth = 240
        let hosting = NSHostingView(
            rootView: WallpaperGridView(
                coordinator: coord,
                onRequestImportFiles: {},
                onRequestBindFolder: {}
            )
        )
        hosting.frame = NSRect(x: 0, y: 0, width: 1060, height: 720)
        hostWin.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertGreaterThan(coord.measuredGalleryGridInnerWidth, 950, "GridContainerWidthProbe 应在网格挂载后自动回填真实内部可用宽度")
        XCTAssertEqual(coord.activeGalleryGridColumnCount, 4)

        // 5. 验证重复图片合并多组列表按 ↓ / ↑ 在上下相邻重复组同一列之间精准框选
        let pref = coord.duplicateStoragePreference
        let eval0 = DuplicateDetectionService.evaluateMember(from: DuplicateCandidateSnapshot.from(items[0]), storagePreference: pref)
        let eval1 = DuplicateDetectionService.evaluateMember(from: DuplicateCandidateSnapshot.from(items[1]), storagePreference: pref)
        let eval2 = DuplicateDetectionService.evaluateMember(from: DuplicateCandidateSnapshot.from(items[2]), storagePreference: pref)
        let eval3 = DuplicateDetectionService.evaluateMember(from: DuplicateCandidateSnapshot.from(items[3]), storagePreference: pref)
        coord.duplicateGroups = [
            DuplicateGroup(id: "g1", matchKind: .exactContent, similarityPercent: 100, members: [eval0, eval1], recommendedMasterId: items[0].id),
            DuplicateGroup(id: "g2", matchKind: .exactContent, similarityPercent: 100, members: [eval2, eval3], recommendedMasterId: items[2].id)
        ]
        coord.selectedSection = .duplicateMerger
        coord.focusedDuplicateWallpaperId = items[1].id // 第 1 组右列
        XCTAssertTrue(ql.navigatePreviewSelection(direction: .down), "重复合并页按下箭头应框选下一组同一列图片")
        XCTAssertEqual(coord.focusedDuplicateWallpaperId, items[3].id) // 第 2 组右列
        XCTAssertTrue(ql.navigatePreviewSelection(direction: .up), "重复合并页按上箭头应回到上一组同一列图片")
        XCTAssertEqual(coord.focusedDuplicateWallpaperId, items[1].id)
    }

    @MainActor
    func testAppAppearanceModeAndSystemDetectionDecoupling() {
        let coord = AppCoordinator(inMemoryOnly: true)
        XCTAssertEqual(coord.appAppearanceMode, .system)
        XCTAssertNil(coord.appAppearanceMode.preferredColorScheme)
        XCTAssertNil(coord.appAppearanceMode.resolvedNSAppearance)

        coord.appAppearanceMode = .light
        XCTAssertEqual(coord.appAppearanceMode.displayName, "浅色外观")
        XCTAssertEqual(coord.appAppearanceMode.iconName, "sun.max.fill")
        XCTAssertEqual(coord.appAppearanceMode.preferredColorScheme, .light)
        XCTAssertEqual(coord.appAppearanceMode.resolvedNSAppearance?.name, .aqua)

        coord.appAppearanceMode = .dark
        XCTAssertEqual(coord.appAppearanceMode.displayName, "深色外观")
        XCTAssertEqual(coord.appAppearanceMode.iconName, "moon.stars.fill")
        XCTAssertEqual(coord.appAppearanceMode.preferredColorScheme, .dark)
        XCTAssertEqual(coord.appAppearanceMode.resolvedNSAppearance?.name, .darkAqua)

        // 验证即使宿主进程设置了 NSApp.appearance 覆盖，ContextMonitor.detectSystemAppearance 仍严格读取真实系统桌面外观而不被污染
        _ = NSApplication.shared
        let prevAppAppearance = NSApp?.appearance
        defer { NSApp?.appearance = prevAppAppearance }

        let baselineSystem = ContextMonitor.detectSystemAppearance()
        NSApp?.appearance = NSAppearance(named: baselineSystem == .dark ? .aqua : .darkAqua)
        XCTAssertEqual(
            ContextMonitor.detectSystemAppearance(),
            baselineSystem,
            "切换应用界面外观不应污染桌面壁纸调度引擎对 macOS 系统深浅色的真实感知"
        )

        // 验证五级深色表面色阶严格遵循「侧边栏 < 检视栏 < 主画布 < 顶栏 < 浮层卡片」的递进明度层次
        if let darkApp = NSAppearance(named: .darkAqua) {
            var sidebarLuma: CGFloat = 0
            var inspectorLuma: CGFloat = 0
            var canvasLuma: CGFloat = 0
            var toolbarLuma: CGFloat = 0
            var cardLuma: CGFloat = 0
            darkApp.performAsCurrentDrawingAppearance {
                sidebarLuma = AuraWallSurfaceColors.nsSidebarBackground.usingColorSpace(.sRGB)?.brightnessComponent ?? 0
                inspectorLuma = AuraWallSurfaceColors.nsInspectorBackground.usingColorSpace(.sRGB)?.brightnessComponent ?? 0
                canvasLuma = AuraWallSurfaceColors.nsCanvasBackground.usingColorSpace(.sRGB)?.brightnessComponent ?? 0
                toolbarLuma = AuraWallSurfaceColors.nsToolbarBackground.usingColorSpace(.sRGB)?.brightnessComponent ?? 0
                cardLuma = AuraWallSurfaceColors.nsElevatedCardBackground.usingColorSpace(.sRGB)?.brightnessComponent ?? 0
            }
            XCTAssertLessThan(sidebarLuma, inspectorLuma)
            XCTAssertLessThan(inspectorLuma, canvasLuma)
            XCTAssertLessThan(canvasLuma, toolbarLuma)
            XCTAssertLessThan(toolbarLuma, cardLuma)
        }
    }

    @MainActor
    func testBrandLogoLightAndDarkPaletteGeometryParityAndSettingsSwitch() {
        let coord = AppCoordinator(inMemoryOnly: true)
        XCTAssertEqual(coord.appLogoStyle, .dark)
        XCTAssertEqual(AppLogoStyle.dark.resolvedPalette(isDarkInterface: false), .dark)
        XCTAssertEqual(AppLogoStyle.light.resolvedPalette(isDarkInterface: true), .light)
        XCTAssertEqual(AppLogoStyle.followAppearance.resolvedPalette(isDarkInterface: false), .light)
        XCTAssertEqual(AppLogoStyle.followAppearance.resolvedPalette(isDarkInterface: true), .dark)

        coord.appLogoStyle = .light
        XCTAssertEqual(coord.appLogoStyle.displayName, "晴空冰晶")

        // 验证深/浅色两套品牌 Logo 几何轮廓 Alpha 掩码一致，且浅色系整体像素平均明度显著高于深色系
        guard let darkCG = AuraWallBrandGraphics.renderLiquidGlassCGImage(pixelSize: 128, palette: .dark, mode: .compactBadge),
              let lightCG = AuraWallBrandGraphics.renderLiquidGlassCGImage(pixelSize: 128, palette: .light, mode: .compactBadge) else {
            XCTFail("未能生成深/浅色品牌 Logo CGImage")
            return
        }
        XCTAssertEqual(darkCG.width, 128)
        XCTAssertEqual(lightCG.width, 128)

        func measureLumaAndOpaqueCount(_ cg: CGImage) -> (avgLuma: Double, opaqueCount: Int) {
            let w = cg.width
            let h = cg.height
            var buf = [UInt8](repeating: 0, count: w * h * 4)
            let cs = CGColorSpace(name: CGColorSpace.sRGB)!
            guard let ctx = CGContext(
                data: &buf,
                width: w,
                height: h,
                bitsPerComponent: 8,
                bytesPerRow: w * 4,
                space: cs,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return (0, 0) }
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))

            var lumaSum: Double = 0
            var opaque = 0
            var nonZeroMask = 0
            for i in stride(from: 0, to: buf.count, by: 4) {
                let a = Int(buf[i + 3])
                if a > 0 {
                    nonZeroMask += 1
                }
                if a > 200 {
                    opaque += 1
                    let r = Double(buf[i]) / 255.0
                    let g = Double(buf[i + 1]) / 255.0
                    let b = Double(buf[i + 2]) / 255.0
                    lumaSum += 0.2126 * r + 0.7152 * g + 0.0722 * b
                }
            }
            return (opaque > 0 ? lumaSum / Double(opaque) : 0, nonZeroMask)
        }

        let darkMetrics = measureLumaAndOpaqueCount(darkCG)
        let lightMetrics = measureLumaAndOpaqueCount(lightCG)

        XCTAssertEqual(darkMetrics.opaqueCount, lightMetrics.opaqueCount, "深/浅色品牌 Logo 几何超椭圆有效区域掩码像素数必须 100% 一致")
        XCTAssertGreaterThan(lightMetrics.avgLuma, darkMetrics.avgLuma + 0.30, "浅色系品牌 Logo 平均明度应显著高于深色系")
    }

    @MainActor
    func testAppearanceSwitchFromDarkOrLightBackToSystemImmediateSync() {
        _ = NSApplication.shared
        let prevAppAppearance = NSApp?.appearance
        defer { NSApp?.appearance = prevAppAppearance }

        let coord = AppCoordinator(inMemoryOnly: true)
        coord.openSettings(tab: .general)

        var observedMainScheme: ColorScheme?
        var observedToolbarScheme: ColorScheme?

        struct AppearanceSyncHarness: View {
            @Environment(\.colorScheme) private var mainScheme
            var coordinator: AppCoordinator
            var onMainScheme: (ColorScheme) -> Void
            var onToolbarScheme: (ColorScheme) -> Void

            var body: some View {
                let _ = onMainScheme(mainScheme)
                MainWindowView(coordinator: coordinator)
                    .overlay(alignment: .topTrailing) {
                        ToolbarProbe(coordinator: coordinator, onToolbarScheme: onToolbarScheme)
                            .frame(width: 1, height: 1)
                            .opacity(0.01)
                    }
            }

            struct ToolbarProbe: View {
                @Environment(\.colorScheme) private var toolbarScheme
                var coordinator: AppCoordinator
                var onToolbarScheme: (ColorScheme) -> Void

                var body: some View {
                    let _ = onToolbarScheme(toolbarScheme)
                    ToolbarAppearanceCapsuleView(coordinator: coordinator)
                }
            }
        }

        let hostingController = NSHostingController(
            rootView: AppearanceSyncHarness(
                coordinator: coord,
                onMainScheme: { observedMainScheme = $0 },
                onToolbarScheme: { observedToolbarScheme = $0 }
            )
        )
        let win = NSWindow(contentViewController: hostingController)
        win.setContentSize(NSSize(width: 1200, height: 700))
        win.isReleasedWhenClosed = false
        defer { win.close() }

        func pumpAndSampleCanvasBrightness() -> CGFloat {
            hostingController.view.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.08))
            hostingController.view.layoutSubtreeIfNeeded()
            guard let rep = hostingController.view.bitmapImageRepForCachingDisplay(in: hostingController.view.bounds) else {
                return -1
            }
            hostingController.view.cacheDisplay(in: hostingController.view.bounds, to: rep)
            return rep.colorAt(x: 320, y: 20)?.usingColorSpace(.sRGB)?.brightnessComponent ?? -1
        }

        // 场景 A：宿主环境为浅色时，执行「跟随系统 -> 深色外观 -> 跟随系统」（无需窗口失焦/截图即可立即恢复浅色）
        NSApp?.appearance = NSAppearance(named: .aqua)
        win.appearance = nil
        coord.appAppearanceMode = .system
        let initialLightLuma = pumpAndSampleCanvasBrightness()
        XCTAssertEqual(observedMainScheme, .light)
        XCTAssertEqual(observedToolbarScheme, .light)
        XCTAssertGreaterThan(initialLightLuma, 0.85)

        coord.appAppearanceMode = .dark
        let forcedDarkLuma = pumpAndSampleCanvasBrightness()
        XCTAssertEqual(observedMainScheme, .dark)
        XCTAssertEqual(observedToolbarScheme, .dark)
        XCTAssertEqual(win.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]), .darkAqua)
        XCTAssertLessThan(forcedDarkLuma, 0.25)

        coord.appAppearanceMode = .system
        let recoveredLightLuma = pumpAndSampleCanvasBrightness()
        XCTAssertEqual(observedMainScheme, .light, "从深色外观切回跟随系统（浅色宿主）时，SwiftUI 视图树不得滞留在 .dark")
        XCTAssertEqual(observedToolbarScheme, .light, "工具栏胶囊应同步立即恢复 .light")
        XCTAssertNil(win.appearance)
        XCTAssertEqual(win.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]), .aqua)
        XCTAssertGreaterThan(recoveredLightLuma, 0.85, "主画布渲染像素应立即切回浅色表面色阶")

        // 场景 B：对称验证宿主环境为深色时，执行「跟随系统 -> 浅色外观 -> 跟随系统」立即恢复深色
        NSApp?.appearance = NSAppearance(named: .darkAqua)
        win.appearance = nil
        let initialDarkLuma = pumpAndSampleCanvasBrightness()
        XCTAssertEqual(observedMainScheme, .dark)
        XCTAssertLessThan(initialDarkLuma, 0.25)

        coord.appAppearanceMode = .light
        let forcedLightLuma = pumpAndSampleCanvasBrightness()
        XCTAssertEqual(observedMainScheme, .light)
        XCTAssertGreaterThan(forcedLightLuma, 0.85)

        coord.appAppearanceMode = .system
        let recoveredDarkLuma = pumpAndSampleCanvasBrightness()
        XCTAssertEqual(observedMainScheme, .dark, "从浅色外观切回跟随系统（深色宿主）时，SwiftUI 视图树不得滞留在 .light")
        XCTAssertEqual(observedToolbarScheme, .dark)
        XCTAssertNil(win.appearance)
        XCTAssertEqual(win.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]), .darkAqua)
        XCTAssertLessThan(recoveredDarkLuma, 0.25)
    }

    @MainActor
    func testInspectorDoubleClickOriginalTitleCopiesToPasteboard() throws {
        _ = NSApplication.shared
        let coord = AppCoordinator(inMemoryOnly: true)
        let testPB = NSPasteboard.withUniqueName()
        testPB.clearContents()

        let expectedOrigTitle = "シリアス (アズールレーン)"
        let item = WallpaperItem(
            title: "145692546_p0",
            filePath: "/tmp/145692546_p0.png",
            fileHash: "hash_sirius_145692546",
            fileSizeBytes: 7_130_316,
            storageType: .managed,
            pixelWidth: 5120,
            pixelHeight: 3328,
            sourcePlatform: .pixiv,
            originalTitle: expectedOrigTitle,
            authorName: "叫歐皇並不會變歐",
            authorId: "123456",
            artworkId: "145692546",
            metadataFetched: true
        )
        coord.modelContext.insert(item)
        try coord.modelContext.save()
        coord.reloadAllDataFromStore()
        coord.selectedWallpaperId = item.id

        let hosting = NSHostingView(
            rootView: WallpaperInspectorView(coordinator: coord, pasteboard: testPB)
        )
        hosting.frame = NSRect(x: 0, y: 0, width: 296, height: 980)
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 296, height: 980),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        win.isReleasedWhenClosed = false
        win.contentView = hosting
        win.makeKeyAndOrderFront(nil)
        defer {
            win.orderOut(nil)
            win.close()
        }

        hosting.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.18))
        hosting.layoutSubtreeIfNeeded()

        func findProbeRect(identifier: String, in view: NSView) -> NSRect? {
            if let probe = view as? NativeCardClickProbeNSView,
               probe.identifier?.rawValue == identifier {
                let vis = probe.visibleRect.intersection(probe.bounds)
                guard !vis.isNull, vis.width > 2, vis.height > 2 else { return nil }
                return probe.convert(vis, to: nil)
            }
            for sub in view.subviews {
                if let hit = findProbeRect(identifier: identifier, in: sub) {
                    return hit
                }
            }
            return nil
        }

        var eventCounter = 500
        func sendClicks(
            at pt: NSPoint,
            count: Int,
            interClickDelay: TimeInterval = 0.08,
            forceClickCountOne: Bool = false
        ) {
            for c in 1...count {
                eventCounter += 1
                let ts = ProcessInfo.processInfo.systemUptime
                let reportedCount = forceClickCountOne ? 1 : c
                if let down = NSEvent.mouseEvent(
                    with: .leftMouseDown,
                    location: pt,
                    modifierFlags: [],
                    timestamp: ts,
                    windowNumber: win.windowNumber,
                    context: nil,
                    eventNumber: eventCounter,
                    clickCount: reportedCount,
                    pressure: 1.0
                ) {
                    NativeCardClickCoordinator.shared.processMouseEvent(down)
                }
                if let up = NSEvent.mouseEvent(
                    with: .leftMouseUp,
                    location: pt,
                    modifierFlags: [],
                    timestamp: ts + 0.012,
                    windowNumber: win.windowNumber,
                    context: nil,
                    eventNumber: eventCounter,
                    clickCount: reportedCount,
                    pressure: 0.0
                ) {
                    NativeCardClickCoordinator.shared.processMouseEvent(up)
                }
                if c < count {
                    RunLoop.current.run(until: Date().addingTimeInterval(interClickDelay))
                }
            }
        }

        let origTitleRect = try XCTUnwrap(
            findProbeRect(identifier: "inspector.spec.originalTitle", in: hosting),
            "应能在检视面板「图像规格与溯源」中定位「原始命名」双击探针"
        )
        let localFileRectEarly = try XCTUnwrap(
            findProbeRect(identifier: "inspector.localFileName", in: hosting),
            "应能定位原文件名对照标签双击探针"
        )
        XCTAssertFalse(
            origTitleRect.intersects(localFileRectEarly),
            "原始命名行 (\(origTitleRect)) 与顶部原文件名 (\(localFileRectEarly)) 的点击探针几何区域必须严格独立"
        )
        let origTitlePt = NSPoint(x: origTitleRect.midX, y: origTitleRect.midY)

        // 1. 普通单击不应误触发剪贴板复制
        sendClicks(at: origTitlePt, count: 1)
        XCTAssertNil(testPB.string(forType: .string), "单击原始命名不应直接写入剪贴板")
        RunLoop.current.run(until: Date().addingTimeInterval(0.58))

        // 2. 标准鼠标双击（clickCount: 1 -> 2）应完整复制原始命名并弹出 Toast
        sendClicks(at: origTitlePt, count: 2)
        XCTAssertEqual(testPB.string(forType: .string), expectedOrigTitle)
        XCTAssertEqual(coord.toastMessage, "已复制原始命名「\(expectedOrigTitle)」")

        // 3. 兼容触控板三指拖移轻点双击（两次 clickCount == 1 落在系统双击时间窗内）
        testPB.clearContents()
        coord.dismissToast()
        RunLoop.current.run(until: Date().addingTimeInterval(0.58))
        sendClicks(at: origTitlePt, count: 2, interClickDelay: 0.10, forceClickCountOne: true)
        XCTAssertEqual(testPB.string(forType: .string), expectedOrigTitle)
        XCTAssertEqual(coord.toastMessage, "已复制原始命名「\(expectedOrigTitle)」")

        // 4. 预览框下方对照显示的只读原文件名同样支持双击复制
        let localFileRect = try XCTUnwrap(
            findProbeRect(identifier: "inspector.localFileName", in: hosting),
            "应能定位原文件名对照标签双击探针"
        )
        testPB.clearContents()
        coord.dismissToast()
        RunLoop.current.run(until: Date().addingTimeInterval(0.58))
        sendClicks(
            at: NSPoint(x: localFileRect.midX, y: localFileRect.midY),
            count: 2
        )
        XCTAssertEqual(testPB.string(forType: .string), "145692546_p0.png")
        XCTAssertEqual(coord.toastMessage, "已复制原文件名「145692546_p0.png」")
    }

    @MainActor
    func testGalleryPortraitBottomFocalCardDoesNotInterceptUpperCardOrOutsideImageBounds() throws {
        _ = NSApplication.shared
        let coord = AppCoordinator(inMemoryOnly: true)
        coord.sortOrder = .newest

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("aurawall_portrait_hit_test_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        func writeSolidPNG(width: Int, height: Int, color: NSColor, to url: URL) throws {
            guard let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: width,
                pixelsHigh: height,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            ) else {
                XCTFail("无法创建测试位图")
                return
            }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            color.setFill()
            NSRect(x: 0, y: 0, width: width, height: height).fill()
            NSGraphicsContext.restoreGraphicsState()
            let data = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
            try data.write(to: url)
        }

        let landscapeURL = tempDir.appendingPathComponent("landscape_upper.png")
        let portraitURL = tempDir.appendingPathComponent("portrait_bottom_focal.png")
        // 生成真实 16:9 横图与 2280:3508 同比例高竖图，确保 ThumbnailCache 命中真实比例图像并进入 FocalPointFillLayout
        try writeSolidPNG(width: 640, height: 360, color: .systemBlue, to: landscapeURL)
        try writeSolidPNG(width: 456, height: 702, color: .systemPink, to: portraitURL)

        let baseDate = Date()
        var insertedItems: [WallpaperItem] = []
        for idx in 0..<6 {
            let isTargetPortrait = (idx == 4) // 3 列网格中 idx == 4 恰好位于 idx == 1 正下方
            let hash = "hit_test_hash_\(UUID().uuidString)_\(idx)"
            let url = isTargetPortrait ? portraitURL : landscapeURL

            let item = WallpaperItem(
                title: isTargetPortrait ? "Wallhaven_2yqq8x" : "Wallhaven_card_\(idx)",
                filePath: url.path,
                fileHash: hash,
                fileSizeBytes: 240_000,
                storageType: .managed,
                pixelWidth: isTargetPortrait ? 2280 : 3840,
                pixelHeight: isTargetPortrait ? 3508 : 2160,
                focalPointX: isTargetPortrait ? 0.80 : 0.50,
                focalPointY: isTargetPortrait ? 0.86 : 0.50,
                isFocalPointManuallyOverridden: isTargetPortrait,
                sourcePlatform: .wallhaven,
                authorName: isTargetPortrait ? "evyla" : "Bishoujo",
                artworkId: isTargetPortrait ? "2yqq8x" : "6l71mq_\(idx)",
                metadataFetched: true,
                createdAt: baseDate.addingTimeInterval(TimeInterval(-idx * 10))
            )
            coord.modelContext.insert(item)
            insertedItems.append(item)
        }
        try coord.modelContext.save()
        coord.reloadAllDataFromStore()

        let upperItem = insertedItems[1]
        let lowerPortraitItem = insertedItems[4]
        // 初始选中下方竖图，模拟用户截图中下方竖图已高亮的状态
        coord.selectedWallpaperId = lowerPortraitItem.id

        // 宽度 840pt 下（左右内边距 18*2=36，可用宽度 804pt，默认 effectiveMinW=240 + spacing 16）确定性排成 3 列
        let hosting = NSHostingView(
            rootView: WallpaperGridView(
                coordinator: coord,
                onRequestImportFiles: {},
                onRequestBindFolder: {}
            )
            .frame(width: 840, height: 640)
        )
        hosting.frame = NSRect(x: 0, y: 0, width: 840, height: 640)
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 840, height: 640),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        win.isReleasedWhenClosed = false
        win.contentView = hosting
        win.makeKeyAndOrderFront(nil)
        defer {
            win.orderOut(nil)
            win.close()
        }

        hosting.layoutSubtreeIfNeeded()
        hosting.displayIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.35))
        hosting.layoutSubtreeIfNeeded()
        hosting.displayIfNeeded()

        for item in insertedItems {
            XCTAssertNotNil(
                ThumbnailCache.shared.cachedInMemory(fileHash: item.fileHash, tier: .grid),
                "AsyncThumbnailView 应已完成缩略图解码并进入 FocalPointFillLayout 布局"
            )
        }

        func findProbeRect(identifier: String, in view: NSView) -> NSRect? {
            if let probe = view as? NativeCardClickProbeNSView,
               probe.identifier?.rawValue == identifier {
                let vis = probe.visibleRect.intersection(probe.bounds)
                guard !vis.isNull, vis.width > 2, vis.height > 2 else { return nil }
                return probe.convert(vis, to: nil)
            }
            for sub in view.subviews {
                if let hit = findProbeRect(identifier: identifier, in: sub) {
                    return hit
                }
            }
            return nil
        }

        var eventSeq = 900
        func sendClick(at pt: NSPoint, modifiers: NSEvent.ModifierFlags = [], clickCount: Int = 1) {
            eventSeq += 1
            let ts = ProcessInfo.processInfo.systemUptime
            if let down = NSEvent.mouseEvent(
                with: .leftMouseDown,
                location: pt,
                modifierFlags: modifiers,
                timestamp: ts,
                windowNumber: win.windowNumber,
                context: nil,
                eventNumber: eventSeq,
                clickCount: clickCount,
                pressure: 1.0
            ) {
                NativeCardClickCoordinator.shared.processMouseEvent(down)
            }
            if let up = NSEvent.mouseEvent(
                with: .leftMouseUp,
                location: pt,
                modifierFlags: modifiers,
                timestamp: ts + 0.012,
                windowNumber: win.windowNumber,
                context: nil,
                eventNumber: eventSeq,
                clickCount: clickCount,
                pressure: 0.0
            ) {
                NativeCardClickCoordinator.shared.processMouseEvent(up)
            }
        }

        let upperRect = try XCTUnwrap(
            findProbeRect(identifier: "gallery.card.\(upperItem.id.uuidString)", in: hosting),
            "应定位到第 1 行中间卡片的图片框点击探针"
        )
        let lowerRect = try XCTUnwrap(
            findProbeRect(identifier: "gallery.card.\(lowerPortraitItem.id.uuidString)", in: hosting),
            "应定位到第 2 行中间底部定焦竖图的图片框点击探针"
        )

        // 1. 验证两张卡片确实处于同一列上下紧邻关系，且探针几何矩形严格框在 16:10 图片框内（互不重叠，不包含标题行与隐藏溢出图）
        XCTAssertLessThan(abs(upperRect.midX - lowerRect.midX), 2.0, "上下两张卡片应处于同一列")
        XCTAssertGreaterThan(upperRect.minY, lowerRect.maxY, "AppKit 坐标系下第 1 行图片底边必须高于第 2 行图片顶边")
        XCTAssertFalse(upperRect.intersects(lowerRect), "下方竖图的可点击热区绝不可向上溢出覆盖上方卡片")
        let measuredAspect = lowerRect.width / max(1.0, lowerRect.height)
        XCTAssertEqual(
            measuredAspect,
            coord.galleryCardAspectRatio,
            accuracy: 0.04,
            "可点击热区宽高比必须严格等于可见图片框比例，不得包含底部标题文字或竖图溢出部分"
        )

        // 2. 点击正上方卡片的下半部（最易被下方竖图负偏移隐藏区域遮挡的位置），必须精准选中上方卡片！
        let upperLowerHalfPt = NSPoint(x: upperRect.midX, y: upperRect.minY + 14)
        sendClick(at: upperLowerHalfPt)
        XCTAssertEqual(
            coord.selectedWallpaperId,
            upperItem.id,
            "点击正上方卡片图片区域时必须由上方卡片响应，绝不可被下方底部定焦竖图拦截"
        )

        // 3. 点击下方竖图图片框外的底部标题文字区域及行间空白区域，不应误触发卡片点击（可点击区域严格框在图片区域上）
        let lowerTitleAreaPt = NSPoint(x: lowerRect.midX, y: lowerRect.minY - 12)
        sendClick(at: lowerTitleAreaPt)
        XCTAssertEqual(
            coord.selectedWallpaperId,
            upperItem.id,
            "点击图片框外部的标题文本区不应触发图片选中"
        )

        let gapBetweenRowsPt = NSPoint(x: lowerRect.midX, y: (upperRect.minY + lowerRect.maxY) * 0.5)
        sendClick(at: gapBetweenRowsPt)
        XCTAssertEqual(
            coord.selectedWallpaperId,
            upperItem.id,
            "点击上下两行之间的空白区域不应误触任何卡片"
        )

        // 4. 点击下方竖图自身的可见图片区域中心，依然能正常选中下方竖图
        RunLoop.main.run(until: Date().addingTimeInterval(0.58))
        sendClick(at: NSPoint(x: lowerRect.midX, y: lowerRect.midY))
        XCTAssertEqual(coord.selectedWallpaperId, lowerPortraitItem.id)

        // 5. ⌘+单击图片区域正常触发多选切换，且快速连按两次 ⌘+单击表现为「选中 -> 取消选中」而不误触双击
        let upperCenterPt = NSPoint(x: upperRect.midX, y: upperRect.midY)
        sendClick(at: upperCenterPt, modifiers: [.command], clickCount: 1)
        XCTAssertTrue(coord.multiSelectedWallpaperIds.contains(lowerPortraitItem.id))
        XCTAssertTrue(coord.multiSelectedWallpaperIds.contains(upperItem.id))

        RunLoop.main.run(until: Date().addingTimeInterval(0.08))
        sendClick(at: upperCenterPt, modifiers: [.command], clickCount: 2)
        XCTAssertFalse(
            coord.multiSelectedWallpaperIds.contains(upperItem.id),
            "按住 ⌘ 快速第二次单击应立即移出多选，不应误走双击分支"
        )
    }

    // MARK: - 壁纸灵境消融删除动画、全量无损撤回浮窗、悬停暂停计时与 ⌘Z 快捷键测试

    @MainActor
    func testAnimatedWallpaperDeletionUndoToastAndShortcutRestoration() async throws {
        // 0. 校验删除动画与撤回浮窗涉及的全部 SF Symbols 图标真实有效
        for symbolName in [
            "trash",
            "trash.fill",
            "minus.circle",
            "minus.circle.fill",
            "arrow.uturn.backward",
            "arrow.uturn.backward.circle.fill",
            "exclamationmark.triangle.fill",
            "eye.slash.fill",
            "eye.fill"
        ] {
            XCTAssertNotNil(
                NSImage(systemSymbolName: symbolName, accessibilityDescription: nil),
                "SF Symbol '\(symbolName)' 必须有效非空"
            )
        }

        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("AuraWall_DeleteUndoTest_\(UUID().uuidString)", isDirectory: true)
        let subDir = tempRoot.appendingPathComponent("StarRailSub", isDirectory: true)
        try fm.createDirectory(at: subDir, withIntermediateDirectories: true)

        var cleanupsInTrash: [URL] = []
        defer {
            for trashed in cleanupsInTrash where fm.fileExists(atPath: trashed.path) {
                try? fm.removeItem(at: trashed)
            }
            try? fm.removeItem(at: tempRoot)
        }

        func writeUniquePNG(to url: URL, r: UInt8, g: UInt8, b: UInt8) throws {
            let width = 32
            let height = 20
            var pixels = [UInt8](repeating: 255, count: width * height * 4)
            for idx in 0..<(width * height) {
                pixels[idx * 4 + 0] = r &+ UInt8(idx % 17)
                pixels[idx * 4 + 1] = g &+ UInt8((idx / 3) % 19)
                pixels[idx * 4 + 2] = b &+ UInt8((idx / 7) % 23)
                pixels[idx * 4 + 3] = 255
            }
            let data = Data(pixels)
            let provider = CGDataProvider(data: data as CFData)!
            let cgImg = CGImage(
                width: width,
                height: height,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                provider: provider,
                decode: nil,
                shouldInterpolate: false,
                intent: .defaultIntent
            )!
            let rep = NSBitmapImageRep(cgImage: cgImg)
            let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
            try png.write(to: url)
        }

        let fileA = subDir.appendingPathComponent("120001_p0.png")
        let fileB = tempRoot.appendingPathComponent("120002_p0.png")
        let fileC = tempRoot.appendingPathComponent("120003_p0.png")
        try writeUniquePNG(to: fileA, r: 50, g: 130, b: 225)
        try writeUniquePNG(to: fileB, r: 205, g: 75, b: 135)
        try writeUniquePNG(to: fileC, r: 65, g: 185, b: 145)

        let isolatedMeta = MetadataCenterService.makeInMemoryForTesting()
        let coord = AppCoordinator(inMemoryOnly: true, customMetadataCenter: isolatedMeta)

        coord.addWatchedFolder(url: tempRoot)
        let folder = try XCTUnwrap(coord.watchedFolders.first)
        for _ in 0..<60 {
            if coord.wallpapers.count == 3 { break }
            try await Task.sleep(nanoseconds: 40_000_000)
        }
        XCTAssertEqual(coord.wallpapers.count, 3)

        let itemA = try XCTUnwrap(coord.wallpapers.first(where: { $0.fileURL.lastPathComponent == "120001_p0.png" }))
        let itemB = try XCTUnwrap(coord.wallpapers.first(where: { $0.fileURL.lastPathComponent == "120002_p0.png" }))
        let itemC = try XCTUnwrap(coord.wallpapers.first(where: { $0.fileURL.lastPathComponent == "120003_p0.png" }))
        let originalIdA = itemA.id

        // 给 itemA 注入完整自定义状态：收藏、手动标签、原站命名、手动定焦、R-18 锁定、固定相册特定下标 (index 1)、调度规则绑定
        coord.toggleFavorite(itemA)
        coord.addManualTag("花火特辑", to: itemA)
        itemA.originalTitle = "夏夜流萤幻境"
        itemA.authorName = "BIGxixi"
        itemA.setManualFocalPoint(x: 0.32, y: 0.24)
        coord.setManualContentRating(.safe, for: itemA)

        let album = AlbumItem(name: "心选珍藏集", wallpaperIds: [itemB.id, itemA.id, itemC.id])
        coord.modelContext.insert(album)
        let rule = ScheduleRuleItem(
            name: "专属夜间规则",
            priority: 10,
            targetWallpaperId: itemA.id,
            excludedWallpaperIds: [itemB.id]
        )
        coord.modelContext.insert(rule)
        coord.saveStore()

        // 切入子目录并选中 itemA
        coord.selectedSection = .folderSubgroup(folder.id, "StarRailSub")
        coord.selectedWallpaperId = originalIdA

        // 1. 触发带灵境消融动画的「删除原文件并移至废纸篓」
        coord.deleteWallpaperAnimated(itemA, moveFileToTrash: true)
        XCTAssertEqual(
            coord.deletingWallpaperModes[originalIdA],
            .moveToTrash,
            "点击删除瞬间卡片应先进入灵境微缩消融退场态而非一帧生硬瞬移"
        )

        // 等待 185ms 消融退场动画收束并进入网格补位删除阶段
        for _ in 0..<30 {
            if coord.wallpapers.count == 2 { break }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        cleanupsInTrash.append(contentsOf: coord.lastTrashedItemURLs)

        XCTAssertNil(coord.deletingWallpaperModes[originalIdA], "删除提交后消融瞬态标记应自动清除")
        XCTAssertEqual(coord.wallpapers.count, 2)
        XCTAssertFalse(fm.fileExists(atPath: fileA.path), "原路径图片文件应已被移入废纸篓")
        XCTAssertEqual(folder.indexedCount, 2)
        XCTAssertEqual(coord.selectedSection, .folder(folder.id), "子目录删空后应平滑回退父监听目录")
        XCTAssertEqual(coord.toastAction?.title, "撤回", "底部浮窗应提供一键撤回动作")
        if case .wallpaperPreview(_, let previewHash, _, let badgeSym, _, let extra) = coord.toastLeadingVisual {
            XCTAssertEqual(previewHash, itemA.fileHash)
            XCTAssertEqual(badgeSym, "trash.fill")
            XCTAssertEqual(extra, 0)
        } else {
            XCTFail("删除壁纸后的浮窗应展示带微缩封面与废纸篓角标的前导预览")
        }

        // 2. 验证鼠标悬停浮窗暂停消失倒计时
        coord.setToastHovered(true)
        XCTAssertTrue(coord.isToastHovered)
        coord.setToastHovered(false)
        XCTAssertFalse(coord.isToastHovered)
        XCTAssertNotNil(coord.toastAction)

        // 3. 点击浮窗「撤回」按钮：验证磁盘文件原子移回原路径、UUID 与全部元数据及相册原下标 (index 1) 100% 零损恢复
        coord.triggerToastAction()
        XCTAssertTrue(fm.fileExists(atPath: fileA.path), "点击撤回后图片原文件应从废纸篓无损放回原子目录路径")
        XCTAssertEqual(coord.wallpapers.count, 3)
        XCTAssertEqual(folder.indexedCount, 3)
        XCTAssertEqual(coord.selectedSection, .folderSubgroup(folder.id, "StarRailSub"), "撤回后应自动回到删除前的子目录视图")
        XCTAssertEqual(coord.selectedWallpaperId, originalIdA, "撤回后应自动重新聚焦选中刚恢复的壁纸")
        XCTAssertTrue(coord.recentlyRestoredWallpaperIds.contains(originalIdA), "刚撤回归位的卡片应点亮灵境流光高光环")

        let restoredA = try XCTUnwrap(coord.wallpapers.first(where: { $0.id == originalIdA }))
        XCTAssertTrue(restoredA.isFavorite)
        XCTAssertEqual(restoredA.originalTitle, "夏夜流萤幻境")
        XCTAssertEqual(restoredA.authorName, "BIGxixi")
        XCTAssertTrue(restoredA.tags.contains(where: { $0.name == "花火特辑" && $0.source == .manual }))
        XCTAssertTrue(restoredA.isFocalPointLockedByUser)
        XCTAssertEqual(restoredA.focalPointX ?? 0, 0.32, accuracy: 0.001)
        XCTAssertEqual(restoredA.focalPointY ?? 0, 0.24, accuracy: 0.001)
        XCTAssertTrue(restoredA.isContentRatingLockedByUser)

        let liveAlbum = try XCTUnwrap(coord.albums.first(where: { $0.id == album.id }))
        XCTAssertEqual(liveAlbum.wallpaperIds, [itemB.id, originalIdA, itemC.id], "撤回后壁纸在固定相册中的原本排列下标必须分毫不差恢复")
        let liveRule = try XCTUnwrap(coord.rules.first(where: { $0.id == rule.id }))
        XCTAssertEqual(liveRule.targetWallpaperId, originalIdA, "撤回后调度规则绑定的目标壁纸 ID 应完整恢复")

        // 4. 验证「从图库移除此引用（保留原文件）」动画与撤回
        coord.selectedSection = .allWallpapers
        coord.selectedWallpaperId = itemB.id
        coord.removeExternalWallpaperReferenceAnimated(itemB)
        XCTAssertEqual(coord.deletingWallpaperModes[itemB.id], .removeReference)
        for _ in 0..<30 {
            if coord.wallpapers.count == 2 { break }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        XCTAssertTrue(fm.fileExists(atPath: fileB.path), "仅移除引用时原文件保留在磁盘")
        XCTAssertFalse(coord.mergedIgnoredExternalRecords.isEmpty)
        XCTAssertNotNil(coord.selectedWallpaperId, "删除当前选中卡片后焦点应平滑接力到相邻卡片而非突兀置空")
        XCTAssertEqual(coord.toastAction?.title, "撤回")

        coord.triggerToastAction()
        XCTAssertEqual(coord.wallpapers.count, 3)
        XCTAssertTrue(coord.mergedIgnoredExternalRecords.isEmpty, "撤回移除引用后应同步清除外部目录忽略标记")
        XCTAssertEqual(coord.selectedWallpaperId, itemB.id)

        // 5. 验证批量删除叠卡撤回浮窗与 ⌘Z 快捷键判定及一键批量还原
        QuickLookPreviewCoordinator.shared.attach(to: coord)
        defer { QuickLookPreviewCoordinator.shared.detach() }

        let targetBC = coord.wallpapers.filter { $0.id == itemB.id || $0.id == itemC.id }
        XCTAssertEqual(targetBC.count, 2)
        let deletedBatchCount = coord.deleteWallpapers(targetBC, moveFilesToTrash: true)
        cleanupsInTrash.append(contentsOf: coord.lastTrashedItemURLs)
        XCTAssertEqual(deletedBatchCount, 2)
        XCTAssertEqual(coord.wallpapers.count, 1)
        XCTAssertFalse(fm.fileExists(atPath: fileB.path))
        XCTAssertFalse(fm.fileExists(atPath: fileC.path))

        if case .wallpaperPreview(_, _, _, _, _, let extraCount) = coord.toastLeadingVisual {
            XCTAssertEqual(extraCount, 1, "批量删除 2 张壁纸时浮窗前导封面应标记 extraCount=1 渲染叠卡层")
        } else {
            XCTFail("批量删除浮窗应为叠卡预览形态")
        }

        XCTAssertTrue(
            QuickLookPreviewCoordinator.shared.canTriggerUndoShortcut(
                keyCode: QuickLookPreviewCoordinator.KeyCode.z,
                modifierFlags: [.command],
                charactersIgnoringModifiers: "z",
                isARepeat: false,
                in: nil
            ),
            "非输入框焦点按下 ⌘Z 应允许触发撤回"
        )
        XCTAssertFalse(
            QuickLookPreviewCoordinator.shared.canTriggerUndoShortcut(
                keyCode: QuickLookPreviewCoordinator.KeyCode.z,
                modifierFlags: [.command, .shift],
                charactersIgnoringModifiers: "z",
                isARepeat: false,
                in: nil
            ),
            "⌘⇧Z (重做组合键) 不得误触发撤回"
        )

        // 即使浮窗已被用户主动关掉，调用 undoWallpaperDeletion()（对应 ⌘Z 兜底）仍能从撤回栈无损批量恢复全部 2 张壁纸
        coord.dismissToast()
        XCTAssertTrue(coord.canUndoWallpaperDeletion)
        let batchRestored = coord.undoWallpaperDeletion()
        XCTAssertEqual(batchRestored, 2)
        XCTAssertEqual(coord.wallpapers.count, 3)
        XCTAssertTrue(fm.fileExists(atPath: fileB.path))
        XCTAssertTrue(fm.fileExists(atPath: fileC.path))

        // 6. 验证「移入屏蔽列表」同样提供一键撤回浮窗
        let liveC = try XCTUnwrap(coord.wallpapers.first(where: { $0.id == itemC.id }))
        coord.toggleGlobalBlock(liveC)
        XCTAssertTrue(liveC.isGlobalBlocked)
        XCTAssertEqual(coord.toastAction?.title, "撤回")
        coord.triggerToastAction()
        XCTAssertFalse(liveC.isGlobalBlocked, "点击撤回应立即将误屏蔽的壁纸恢复至正常图库")
    }
}

