import XCTest
import CoreGraphics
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

        // 3. 智能条件规则引擎页
        coord.selectedSection = .rulesEngine
        try snapshotView(MainWindowView(coordinator: coord), width: 1240, height: 800, filename: "03_rules_engine.png")

        // 4. 网页原图采集页
        coord.selectedSection = .webCollector
        try snapshotView(MainWindowView(coordinator: coord), width: 1240, height: 760, filename: "04_web_collector.png")

        // 5. 应用设置中心 — Tab 1: 通用与调度
        coord.openSettings(tab: .general)
        try snapshotView(MainWindowView(coordinator: coord), width: 1240, height: 800, filename: "05_settings.png")

        // 5b. 应用设置中心 — Tab 2: 站点凭证与鉴权（展示自动解析徽章、在线可用绿色反馈与缺少字段静态提醒）
        coord.setRawCredential(
            "Cookie: first_visit_datetime_pc=2025-05-01; PHPSESSID=28491023_demoSessionTokenForSnapshot; cf_clearance=cf_ok_token; device_token=dev_ok",
            for: .pixiv
        )
        coord.setValidationResultForTesting(
            CredentialValidationResult(
                state: .valid,
                summary: "Pixiv Cookie 验证可用 · 灵境画师 (UID: 28491023)",
                detail: "已成功解析 4 项 Cookie 并通过在线登录态校验，支持直链下载无损原图、多 P 图集与受限作品中文标签。",
                accountLabel: "灵境画师 (UID: 28491023)",
                checkedAt: Date()
            ),
            for: .pixiv
        )
        coord.setRawCredential("AbCdEfGhIjKlMnOpQrStUvWxYz123456", for: .wallhaven)
        coord.openSettings(tab: .credentials)
        try snapshotView(MainWindowView(coordinator: coord), width: 1260, height: 960, filename: "05b_settings_credentials.png")

        // 5c. 应用设置中心 — Tab 3 & Tab 4: 图库存储目录 & 采集服务与缓存
        coord.openSettings(tab: .storage)
        try snapshotView(MainWindowView(coordinator: coord), width: 1240, height: 780, filename: "05c_settings_storage.png")
        coord.openSettings(tab: .services)
        try snapshotView(MainWindowView(coordinator: coord), width: 1240, height: 780, filename: "05d_settings_services.png")

        // 6. 顶部菜单栏快捷面板 (356 x 460)
        try snapshotView(MenuBarPopoverView(coordinator: coord, onOpenMainWindow: {}), width: 356, height: 460, filename: "06_menubar_popover.png")

        // 7. 模拟已同步 Pixiv 原始命名、画师与官方中文标签 + 点击顶部「竖屏」比例后的修长立绘卡片列表
        if let firstPortrait = coord.wallpapers.first(where: { $0.aspectCategory == .portrait }) {
            firstPortrait.originalTitle = "夏空と潮風のメモリー"
            firstPortrait.authorName = "超凶の狄璐卡"
            firstPortrait.sourcePlatform = .pixiv
            firstPortrait.artworkId = "94115694"
            firstPortrait.sourcePageUrl = "https://www.pixiv.net/artworks/94115694"
            firstPortrait.tags = [
                WallpaperTagEntry(name: "竖版图片", source: .folder),
                WallpaperTagEntry(name: "碧蓝航线", source: .web),
                WallpaperTagEntry(name: "光辉(碧蓝航线)", source: .web),
                WallpaperTagEntry(name: "夏日少女", source: .web),
                WallpaperTagEntry(name: "插画艺术", source: .vision)
            ]
            coord.selectedWallpaperId = firstPortrait.id
        }
        coord.selectedSection = .allWallpapers
        coord.galleryFilter.aspectCategories = [.portrait]
        try snapshotView(MainWindowView(coordinator: coord), width: 1360, height: 840, filename: "07_portrait_aspect_and_pixiv_meta.png")

        // 8. 点击顶部「21:9 宽屏」比例后的超宽带鱼屏修长卡片列表
        coord.galleryFilter.aspectCategories = [.ultrawide]
        if let firstUltra = coord.wallpapers.first(where: { $0.aspectCategory == .ultrawide }) {
            coord.selectedWallpaperId = firstUltra.id
        }
        try snapshotView(MainWindowView(coordinator: coord), width: 1360, height: 840, filename: "08_ultrawide_aspect.png")

        // 9. 全网搜原图与原始出处溯源面板渲染测试（含左侧预览图、画质高于本地推荐覆盖卡片、画质不如本地免下载卡片及 SauceNAO 获取链接）
        if let sampleWP = coord.wallpapers.first {
            let previewURL1 = sampleWP.fileURL.absoluteString
            let previewURL2 = (coord.wallpapers.dropFirst().first ?? sampleWP).fileURL.absoluteString
            _ = await ThumbnailCache.shared.remotePreviewImage(primaryURL: previewURL1, maxPixel: 480)
            _ = await ThumbnailCache.shared.remotePreviewImage(primaryURL: previewURL2, maxPixel: 480)
            let mockMatches: [OriginalSearchMatch] = [
                OriginalSearchMatch(
                    engineBadge: "✦ Pixiv 原始画师出处",
                    similarityPercent: 98,
                    title: "星降る夜の約束（原画师无损母版）",
                    authorName: "藤原あき",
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
                ),
                OriginalSearchMatch(
                    engineBadge: "Danbooru 镜像收录",
                    similarityPercent: 95,
                    title: "星降る夜の約束 (采样预览版)",
                    authorName: "藤原あき",
                    platform: .web,
                    artworkId: "6412098",
                    sourcePageUrl: "https://danbooru.donmai.us/posts/6412098",
                    hdImageUrl: "https://cdn.donmai.us/sample/sample-123.jpg",
                    previewImageUrl: previewURL2,
                    pixelWidth: max(800, sampleWP.pixelWidth / 2),
                    pixelHeight: max(600, sampleWP.pixelHeight / 2),
                    fileSizeBytes: 640_000,
                    remoteEncoding: .lossyLegacy(formatName: "JPG"),
                    tags: ["星空", "采样版"]
                )
            ]
            try snapshotView(
                OriginalSearchSheet(
                    coordinator: coord,
                    wallpaper: sampleWP,
                    presetMatches: mockMatches,
                    initialShowApiKeyConfig: true
                ),
                width: 760,
                height: 680,
                filename: "09_original_search_sheet.png"
            )
        }
    }
}

