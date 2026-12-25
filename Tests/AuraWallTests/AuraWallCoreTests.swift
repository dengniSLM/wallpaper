import XCTest
import CoreGraphics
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
}

