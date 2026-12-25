import Foundation
import CoreGraphics
import ImageIO
import AppKit
import Vision

// MARK: - 单张壁纸离线分析输出结构

public struct ImageAnalysisResult: Sendable, Equatable {
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let aspectCategory: AspectCategory
    public let resolutionTier: ResolutionTier
    public let primaryHex: String
    public let paletteHexList: [String]
    public let standardColor: StandardColorCategory
    public let brightness: BrightnessLevel
    public let warmth: WarmthLevel
    public let styleCategory: WallpaperStyleCategory
    public let visionTags: [WallpaperTagEntry]
}

// MARK: - 离线图像色彩聚类与 Vision 题材识别服务

public actor ImageAnalyzer {
    public static let shared = ImageAnalyzer()

    /// 限制后台同时分析的并发任务数，充分利用 Apple Silicon 多核性能并保持主线程流畅
    private let maxConcurrentTasks = 6
    private var activeCount = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    private init() {}

    private func acquireSlot() async {
        if activeCount < maxConcurrentTasks {
            activeCount += 1
            return
        }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    private func releaseSlot() {
        if !waiters.isEmpty {
            let next = waiters.removeFirst()
            next.resume()
        } else {
            activeCount = max(0, activeCount - 1)
        }
    }

    /// 对本地图片执行完整离线解析（尺寸 + 12色系聚类 + 明暗冷暖 + Vision 离线题材打标）
    public func analyzeImage(
        at url: URL,
        sourcePlatform: WallpaperSourcePlatform = .local,
        hintTags: [String] = []
    ) async -> ImageAnalysisResult? {
        await acquireSlot()
        defer { releaseSlot() }

        return await Task.detached(priority: .utility) {
            Self.performSyncAnalysis(at: url, sourcePlatform: sourcePlatform, hintTags: hintTags)
        }.value
    }

    // MARK: - 同步底层分析实现

    public static func performSyncAnalysis(
        at url: URL,
        sourcePlatform: WallpaperSourcePlatform = .local,
        hintTags: [String] = []
    ) -> ImageAnalysisResult? {
        let dims = StorageService.shared.readImageDimensions(at: url)
        let sourceOpts: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let imgSource = CGImageSourceCreateWithURL(url as CFURL, sourceOpts as CFDictionary) else {
            return nil
        }

        // 生成 320px 降采样图同时供色彩采样与 Vision 神经网络推理使用（极低开销）
        let thumbOpts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: 320
        ]
        guard let sampleCG = CGImageSourceCreateThumbnailAtIndex(imgSource, 0, thumbOpts as CFDictionary) else {
            return nil
        }

        let width = dims?.width ?? sampleCG.width
        let height = dims?.height ?? sampleCG.height
        let aspect = AspectCategory.classify(width: width, height: height)
        let resTier = ResolutionTier.classify(width: width, height: height)

        // 1. 色彩空间聚类、明暗与冷暖计算
        let colorMetrics = extractColorMetrics(from: sampleCG)

        // 2. macOS Vision 离线分类与题材映射
        let visionOutcome = classifyStyleWithVision(
            cgImage: sampleCG,
            colorEntropyLow: colorMetrics.isLowComplexity,
            brightness: colorMetrics.brightness,
            sourcePlatform: sourcePlatform,
            hintTags: hintTags
        )

        return ImageAnalysisResult(
            pixelWidth: width,
            pixelHeight: height,
            aspectCategory: aspect,
            resolutionTier: resTier,
            primaryHex: colorMetrics.primaryHex,
            paletteHexList: colorMetrics.paletteHex,
            standardColor: colorMetrics.standardColor,
            brightness: colorMetrics.brightness,
            warmth: colorMetrics.warmth,
            styleCategory: visionOutcome.style,
            visionTags: visionOutcome.tags
        )
    }

    // MARK: - 色彩聚类与 12 标准色系精确分类算法

    public struct ColorMetricsResult: Sendable {
        public let primaryHex: String
        public let paletteHex: [String]
        public let standardColor: StandardColorCategory
        public let brightness: BrightnessLevel
        public let warmth: WarmthLevel
        public let isLowComplexity: Bool
    }

    private struct ColorBucket {
        var rSum: Double = 0
        var gSum: Double = 0
        var bSum: Double = 0
        var count: Int = 0
        var weight: Double = 0

        var avgRGB: (r: Double, g: Double, b: Double) {
            guard count > 0 else { return (0.2, 0.2, 0.25) }
            let c = Double(count)
            return (rSum / c, gSum / c, bSum / c)
        }
    }

    public static func extractColorMetrics(from cgImage: CGImage) -> ColorMetricsResult {
        let sampleW = 64
        let sampleH = max(1, Int(round(Double(sampleW) * Double(cgImage.height) / Double(max(1, cgImage.width)))))
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        var rawBytes = [UInt8](repeating: 0, count: sampleW * sampleH * 4)

        guard let ctx = CGContext(
            data: &rawBytes,
            width: sampleW,
            height: sampleH,
            bitsPerComponent: 8,
            bytesPerRow: sampleW * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return ColorMetricsResult(
                primaryHex: "#2B303C",
                paletteHex: ["#2B303C"],
                standardColor: .gray,
                brightness: .neutral,
                warmth: .neutral,
                isLowComplexity: true
            )
        }

        ctx.interpolationQuality = .medium
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: sampleW, height: sampleH))

        let totalPixels = sampleW * sampleH
        var totalLum: Double = 0
        var totalWarmth: Double = 0
        var achromaticCount = 0

        // 12x12x12 量化 RGB 色彩桶（用于提取丰富调色板）
        let grid = 12
        var buckets: [Int: ColorBucket] = [:]

        // 12 标准色系宏观汇聚桶（解决渐变天空分散在多个桶中拼不过底部单一纯黑剪影桶的经典问题）
        var categoryWeights: [StandardColorCategory: Double] = [:]
        var categoryBestBucket: [StandardColorCategory: (weight: Double, r: Double, g: Double, b: Double)] = [:]

        for i in 0..<totalPixels {
            let offset = i * 4
            let r = Double(rawBytes[offset]) / 255.0
            let g = Double(rawBytes[offset + 1]) / 255.0
            let b = Double(rawBytes[offset + 2]) / 255.0

            // Rec.709 感知亮度
            let lum = 0.2126 * r + 0.7152 * g + 0.0722 * b
            totalLum += lum

            // 冷暖分量：红橙暖色减去蓝青冷色
            let warmDelta = (r * 0.65 + g * 0.15) - (b * 0.80)
            totalWarmth += warmDelta

            let (_, sat, val) = rgbToHSB(r: r, g: g, b: b)
            let isAchromaticPixel = (sat < 0.13 || val < 0.11)
            if isAchromaticPixel {
                achromaticCount += 1
            }

            let pixelCat = classifyStandardColor(r: r, g: g, b: b)

            // 宏观色系权重：有饱和度与适中明度的主题色彩获得视觉显著性加成；极端暗部死黑/过曝死白在非黑白图中降权
            let chromaVividness: Double
            if pixelCat == .black || pixelCat == .white || pixelCat == .gray {
                chromaVividness = 0.28
            } else {
                chromaVividness = 1.0 + sat * 1.45 + (1.0 - abs(val - 0.58)) * 0.35
            }
            categoryWeights[pixelCat, default: 0] += chromaVividness

            let ri = min(grid - 1, Int(r * Double(grid)))
            let gi = min(grid - 1, Int(g * Double(grid)))
            let bi = min(grid - 1, Int(b * Double(grid)))
            let key = (ri << 8) | (gi << 4) | bi

            var bucket = buckets[key, default: ColorBucket()]
            bucket.rSum += r
            bucket.gSum += g
            bucket.bSum += b
            bucket.count += 1
            bucket.weight += chromaVividness
            buckets[key] = bucket
        }

        let avgLum = totalLum / Double(max(1, totalPixels))
        let avgWarmth = totalWarmth / Double(max(1, totalPixels))

        let brightness: BrightnessLevel
        if avgLum >= 0.60 {
            brightness = .light
        } else if avgLum <= 0.34 {
            brightness = .dark
        } else {
            brightness = .neutral
        }

        let warmth: WarmthLevel
        if avgWarmth >= 0.055 {
            warmth = .warm
        } else if avgWarmth <= -0.055 {
            warmth = .cool
        } else {
            warmth = .neutral
        }

        let achromaticRatio = Double(achromaticCount) / Double(max(1, totalPixels))
        let isMostlyAchromatic = achromaticRatio >= 0.78

        // 确定宏观主导标准色系
        let standardColor: StandardColorCategory
        if isMostlyAchromatic {
            let bwCandidates: [StandardColorCategory] = [.black, .white, .gray]
            standardColor = bwCandidates.max(by: { (categoryWeights[$0] ?? 0) < (categoryWeights[$1] ?? 0) }) ?? .gray
        } else {
            let chromaticCandidates = StandardColorCategory.allCases.filter {
                $0 != .black && $0 != .white && $0 != .gray
            }
            if let bestChromatic = chromaticCandidates.max(by: { (categoryWeights[$0] ?? 0) < (categoryWeights[$1] ?? 0) }),
               (categoryWeights[bestChromatic] ?? 0) > 0 {
                standardColor = bestChromatic
            } else {
                standardColor = categoryWeights.max(by: { $0.value < $1.value })?.key ?? .gray
            }
        }

        // 在细粒度桶中统计每个标准色系的最佳代表色块
        for bucket in buckets.values {
            let rgb = bucket.avgRGB
            let cat = classifyStandardColor(r: rgb.r, g: rgb.g, b: rgb.b)
            let score = isMostlyAchromatic ? Double(bucket.count) : bucket.weight
            if let currentBest = categoryBestBucket[cat] {
                if score > currentBest.weight {
                    categoryBestBucket[cat] = (score, rgb.r, rgb.g, rgb.b)
                }
            } else {
                categoryBestBucket[cat] = (score, rgb.r, rgb.g, rgb.b)
            }
        }

        let sortedBuckets = buckets.values.sorted {
            isMostlyAchromatic ? ($0.count > $1.count) : ($0.weight > $1.weight)
        }

        var representativeRGBs: [(r: Double, g: Double, b: Double)] = []
        // 确保调色板第 1 主色严格属于宏观胜出的主导色系（例如翠绿森林图第 1 主色必为翡翠绿而非山脚死黑）
        if let winningBest = categoryBestBucket[standardColor] {
            representativeRGBs.append((winningBest.r, winningBest.g, winningBest.b))
        }

        // 合并距离过近的调色板色块，补充其余最多 3 个辅助对比色
        for candidate in sortedBuckets {
            if representativeRGBs.count >= 4 { break }
            let rgb = candidate.avgRGB
            let tooClose = representativeRGBs.contains { existing in
                let dr = existing.r - rgb.r
                let dg = existing.g - rgb.g
                let db = existing.b - rgb.b
                return (dr * dr + dg * dg + db * db) < 0.032
            }
            if !tooClose {
                representativeRGBs.append(rgb)
            }
        }

        if representativeRGBs.isEmpty, let first = sortedBuckets.first {
            representativeRGBs.append(first.avgRGB)
        }

        let primaryRGB = representativeRGBs.first ?? (0.18, 0.20, 0.24)
        let primaryHex = rgbToHex(r: primaryRGB.r, g: primaryRGB.g, b: primaryRGB.b)
        let paletteHex = representativeRGBs.map { rgbToHex(r: $0.r, g: $0.g, b: $0.b) }

        // 若有效色彩桶很少，说明画面属于极简纯色或平滑渐变
        let significantBucketCount = sortedBuckets.filter { Double($0.count) / Double(totalPixels) > 0.02 }.count
        let isLowComplexity = significantBucketCount <= 5

        return ColorMetricsResult(
            primaryHex: primaryHex,
            paletteHex: paletteHex,
            standardColor: standardColor,
            brightness: brightness,
            warmth: warmth,
            isLowComplexity: isLowComplexity
        )
    }

    /// 将 RGB (0...1) 精确映射到 12 标准色系
    public static func classifyStandardColor(
        r: Double,
        g: Double,
        b: Double,
        forceAchromaticCheck: Bool = false,
        globalLum: Double? = nil
    ) -> StandardColorCategory {
        let (hueDeg, sat, val) = rgbToHSB(r: r, g: g, b: b)
        let lum = 0.2126 * r + 0.7152 * g + 0.0722 * b

        // 1. 无彩色判定（黑 / 白 / 灰）
        if val <= 0.16 || (lum <= 0.13 && sat < 0.35) {
            return .black
        }
        if (sat <= 0.11 && val >= 0.80) || (forceAchromaticCheck && (globalLum ?? lum) >= 0.76 && sat <= 0.16) {
            return .white
        }
        if sat <= 0.14 || (forceAchromaticCheck && sat <= 0.20) {
            if val <= 0.22 { return .black }
            if val >= 0.82 { return .white }
            return .gray
        }

        // 2. 棕色专项判定（橙黄暖色相 + 中低明度）
        if hueDeg >= 14 && hueDeg <= 44 && val >= 0.16 && val <= 0.64 && sat >= 0.22 && sat <= 0.82 {
            return .brown
        }

        // 3. 粉色专项判定（高明度中低饱和红/品红，或品红偏粉区间）
        if (hueDeg >= 312 && hueDeg < 346 && val >= 0.45) ||
           ((hueDeg >= 346 || hueDeg < 14) && val >= 0.72 && sat < 0.58) {
            return .pink
        }

        // 4. 按标准色轮角度映射彩色系
        switch hueDeg {
        case 0..<15, 345...360:
            return .red
        case 15..<44:
            return .orange
        case 44..<70:
            return .yellow
        case 70..<162:
            return .green
        case 162..<198:
            return .cyan
        case 198..<256:
            return .blue
        case 256..<312:
            return .purple
        default:
            return .pink
        }
    }

    public static func rgbToHSB(r: Double, g: Double, b: Double) -> (hueDegrees: Double, saturation: Double, brightness: Double) {
        let maxC = max(r, max(g, b))
        let minC = min(r, min(g, b))
        let delta = maxC - minC

        var hue: Double = 0
        if delta > 0.00001 {
            if maxC == r {
                hue = 60.0 * (((g - b) / delta).truncatingRemainder(dividingBy: 6.0))
            } else if maxC == g {
                hue = 60.0 * (((b - r) / delta) + 2.0)
            } else {
                hue = 60.0 * (((r - g) / delta) + 4.0)
            }
        }
        if hue < 0 { hue += 360.0 }
        let sat = maxC == 0 ? 0 : (delta / maxC)
        return (hue, sat, maxC)
    }

    private static func rgbToHex(r: Double, g: Double, b: Double) -> String {
        let ri = max(0, min(255, Int(round(r * 255.0))))
        let gi = max(0, min(255, Int(round(g * 255.0))))
        let bi = max(0, min(255, Int(round(b * 255.0))))
        return String(format: "#%02X%02X%02X", ri, gi, bi)
    }

    // MARK: - macOS Vision 框架离线视觉分类与中文标签映射

    private static func classifyStyleWithVision(
        cgImage: CGImage,
        colorEntropyLow: Bool,
        brightness: BrightnessLevel,
        sourcePlatform: WallpaperSourcePlatform,
        hintTags: [String]
    ) -> (style: WallpaperStyleCategory, tags: [WallpaperTagEntry]) {
        var scores: [WallpaperStyleCategory: Double] = [:]
        var extractedTags: [WallpaperTagEntry] = []

        // 根据来源平台与外部提示词注入先验权重
        if sourcePlatform == .pixiv || sourcePlatform == .konachan {
            scores[.anime, default: 0] += 0.45
        }
        let joinedHints = hintTags.joined(separator: " ").lowercased()
        if joinedHints.contains("anime") || joinedHints.contains("插画") || joinedHints.contains("二次元") {
            scores[.anime, default: 0] += 0.6
        }
        if joinedHints.contains("极简") || joinedHints.contains("minimal") {
            scores[.minimalist, default: 0] += 0.6
        }
        if joinedHints.contains("赛博") || joinedHints.contains("cyber") || joinedHints.contains("科幻") {
            scores[.sciFi, default: 0] += 0.6
        }
        if joinedHints.contains("星空") || joinedHints.contains("极光") || joinedHints.contains("night") {
            scores[.nightSky, default: 0] += 0.6
        }

        // 执行 Apple Vision 端侧图像分类请求
        let request = VNClassifyImageRequest()
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        do {
            try handler.perform([request])
            if let observations = request.results {
                let topObservations = observations.filter { $0.confidence >= 0.16 }.prefix(8)
                for obs in topObservations {
                    let id = obs.identifier.lowercased()
                    let conf = Double(obs.confidence)
                    if let mapped = mapVisionIdentifier(id) {
                        scores[mapped.category, default: 0] += conf
                        extractedTags.append(WallpaperTagEntry(name: mapped.chineseTag, source: .vision))
                    }
                }
            }
        } catch {
            // 某些无纹理纯色几何图或沙盒受限环境下 Vision 无法提取时自动走启发式兜底
        }

        if colorEntropyLow && scores.values.max() ?? 0 < 0.35 {
            scores[.minimalist, default: 0] += 0.55
            extractedTags.append(WallpaperTagEntry(name: "极简光影", source: .vision))
        }

        if brightness == .dark {
            extractedTags.append(WallpaperTagEntry(name: "暗色护眼", source: .vision))
        } else if brightness == .light {
            extractedTags.append(WallpaperTagEntry(name: "明亮清爽", source: .vision))
        }

        let bestStyle = scores.max(by: { $0.value < $1.value })?.key ?? (colorEntropyLow ? .minimalist : .nature)
        return (bestStyle, Array(extractedTags.prefix(6)))
    }

    private static func mapVisionIdentifier(_ id: String) -> (category: WallpaperStyleCategory, chineseTag: String)? {
        // 星空夜景
        if id.contains("night_sky") || id.contains("astronomy") || id.contains("aurora") || id.contains("star") || id.contains("galaxy") || id.contains("moon") {
            return (.nightSky, "星空夜景")
        }
        // 自然风景
        if id.contains("mountain") || id.contains("valley") || id.contains("cliff") || id.contains("glacier") {
            return (.nature, "山川奇景")
        }
        if id.contains("ocean") || id.contains("sea") || id.contains("beach") || id.contains("coast") || id.contains("lake") || id.contains("water") {
            return (.nature, "海洋湖泊")
        }
        if id.contains("sunset") || id.contains("sunrise") || id.contains("dusk") || id.contains("dawn") {
            return (.nature, "日落晚霞")
        }
        if id.contains("sky") || id.contains("cloud") || id.contains("landscape") || id.contains("outdoor") || id.contains("snow") || id.contains("desert") {
            return (.nature, "自然风光")
        }
        // 城市建筑
        if id.contains("skyscraper") || id.contains("city") || id.contains("urban") || id.contains("street") {
            return (.architecture, "城市街景")
        }
        if id.contains("building") || id.contains("architecture") || id.contains("bridge") || id.contains("tower") || id.contains("castle") || id.contains("interior") {
            return (.architecture, "建筑美学")
        }
        // 动漫插画
        if id.contains("illustration") || id.contains("cartoon") || id.contains("comic") || id.contains("anime") || id.contains("drawing") || id.contains("painting") || id.contains("art") {
            return (.anime, "插画艺术")
        }
        // 动植物
        if id.contains("flower") || id.contains("blossom") || id.contains("flora") {
            return (.floraFauna, "花卉植物")
        }
        if id.contains("forest") || id.contains("tree") || id.contains("jungle") || id.contains("leaf") || id.contains("plant") {
            return (.floraFauna, "森林绿植")
        }
        if id.contains("cat") || id.contains("dog") || id.contains("bird") || id.contains("animal") || id.contains("wildlife") {
            return (.floraFauna, "萌宠生灵")
        }
        // 人物肖像
        if id.contains("portrait") || id.contains("person") || id.contains("people") || id.contains("face") {
            return (.portraitArt, "人物写真")
        }
        // 科幻赛博
        if id.contains("neon") || id.contains("cyber") || id.contains("robot") || id.contains("spacecraft") || id.contains("electronics") || id.contains("computer") {
            return (.sciFi, "科技霓虹")
        }
        // 极简抽象
        if id.contains("pattern") || id.contains("texture") || id.contains("geometric") || id.contains("minimal") || id.contains("abstract") {
            return (.minimalist, "几何纹理")
        }
        return nil
    }
}
