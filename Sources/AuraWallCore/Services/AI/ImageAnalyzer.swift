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
    /// 端侧 AI（Camie-v2 / WD-SwinV2）或显式标签/目录信号评估出的内容分级；仅走原生 Vision 且无显式外部 R-18 信号时为 nil
    public let detectedContentRating: WallpaperContentRating?
    /// 图像左上原点归一化视觉焦点横坐标 (0.0 ... 1.0，默认 0.5)
    public let focalPointX: Double
    /// 图像左上原点归一化视觉焦点纵坐标 (0.0 ... 1.0，默认 0.5)
    public let focalPointY: Double

    public init(
        pixelWidth: Int,
        pixelHeight: Int,
        aspectCategory: AspectCategory,
        resolutionTier: ResolutionTier,
        primaryHex: String,
        paletteHexList: [String],
        standardColor: StandardColorCategory,
        brightness: BrightnessLevel,
        warmth: WarmthLevel,
        styleCategory: WallpaperStyleCategory,
        visionTags: [WallpaperTagEntry],
        detectedContentRating: WallpaperContentRating? = nil,
        focalPointX: Double = 0.5,
        focalPointY: Double = 0.5
    ) {
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.aspectCategory = aspectCategory
        self.resolutionTier = resolutionTier
        self.primaryHex = primaryHex
        self.paletteHexList = paletteHexList
        self.standardColor = standardColor
        self.brightness = brightness
        self.warmth = warmth
        self.styleCategory = styleCategory
        self.visionTags = visionTags
        self.detectedContentRating = detectedContentRating
        self.focalPointX = max(0.0, min(1.0, focalPointX))
        self.focalPointY = max(0.0, min(1.0, focalPointY))
    }
}

/// 统一左上原点 (0,0 -> 1,1) 的归一化检测框（消除 CoreGraphics/Vision 左下原点与 UI 左上原点混用歧义）
public struct NormalizedTopLeftBox: Sendable, Equatable {
    public let minX: Double
    public let minY: Double
    public let maxX: Double
    public let maxY: Double
    public let confidence: Double

    public init(minX: Double, minY: Double, maxX: Double, maxY: Double, confidence: Double = 1.0) {
        let x0 = max(0.0, min(1.0, min(minX, maxX)))
        let y0 = max(0.0, min(1.0, min(minY, maxY)))
        let x1 = max(x0, min(1.0, max(minX, maxX)))
        let y1 = max(y0, min(1.0, max(minY, maxY)))
        self.minX = x0
        self.minY = y0
        self.maxX = x1
        self.maxY = y1
        self.confidence = max(0.0, min(1.0, confidence))
    }

    public var width: Double { maxX - minX }
    public var height: Double { maxY - minY }
    public var area: Double { width * height }
    public var centerX: Double { (minX + maxX) * 0.5 }
    public var centerY: Double { (minY + maxY) * 0.5 }

    /// 人物面孔眉眼黄金焦点纵坐标（额头到下巴框的 45% 处恰好对齐双眼连线）
    public var eyeLineY: Double { minY + height * 0.45 }

    /// 从 Vision 左下原点归一化 boundingBox 转换为左上原点归一化框
    public static func fromVisionBottomLeftRect(_ rect: CGRect, confidence: Double = 1.0) -> NormalizedTopLeftBox {
        NormalizedTopLeftBox(
            minX: Double(rect.minX),
            minY: Double(1.0 - rect.maxY),
            maxX: Double(rect.maxX),
            maxY: Double(1.0 - rect.minY),
            confidence: confidence
        )
    }

    /// 从 YOLOv8n-AnimeFace 左上原点像素坐标框转换为归一化框
    public static func fromAnimeFacePixelBox(_ box: DetectedAnimeFaceBox, imageWidth: Int, imageHeight: Int) -> NormalizedTopLeftBox? {
        guard imageWidth > 0, imageHeight > 0 else { return nil }
        let invW = 1.0 / Double(imageWidth)
        let invH = 1.0 / Double(imageHeight)
        return NormalizedTopLeftBox(
            minX: box.minX * invW,
            minY: box.minY * invH,
            maxX: box.maxX * invW,
            maxY: box.maxY * invH,
            confidence: Double(box.confidence)
        )
    }
}

// MARK: - 离线图像色彩聚类与 Vision 题材识别服务

public actor ImageAnalyzer {
    public static let shared = ImageAnalyzer()

    /// 并发分析槽位数（设为 8 与 WD-SwinV2 CoreML 固定微批大小 8 对齐，最大化 Apple Silicon 吞吐率）
    private let maxConcurrentTasks = 8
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

    /// 对本地图片执行完整离线解析（尺寸 + 12色系聚类 + Camie-v2 / WD-SwinV2 多档位角色与作品引擎 + 原生 Vision 协同保底）
    public func analyzeImage(
        at url: URL,
        sourcePlatform: WallpaperSourcePlatform = .local,
        hintTags: [String] = [],
        preferredTier: LocalAIModelTier = .camieV2,
        characterThreshold: Double = 0.50
    ) async -> ImageAnalysisResult? {
        await acquireSlot()
        defer { releaseSlot() }

        // 严格遵守 CloudStorage 安全红线：跳过 SF_DATALESS 仅在线未下载文件
        guard StorageService.shared.isSupportedImageFile(url) else {
            return nil
        }

        let prepared = await Task.detached(priority: .utility) {
            Self.prepareSampleAndNativeSignals(at: url)
        }.value

        guard let prep = prepared else { return nil }

        var aiPred: WDTaggerPrediction? = nil
        switch preferredTier {
        case .camieV2:
            if CamieTaggerService.isModelInstalledOnDisk {
                aiPred = await CamieTaggerService.shared.predict(
                    cgImage: prep.sampleCG,
                    characterThreshold: characterThreshold,
                    copyrightThreshold: max(0.45, characterThreshold - 0.02)
                )
            } else if WDTaggerService.isModelInstalledOnDisk {
                aiPred = await WDTaggerService.shared.predict(
                    cgImage: prep.sampleCG,
                    characterThreshold: characterThreshold
                )
            }
        case .wdSwinV2:
            if WDTaggerService.isModelInstalledOnDisk {
                aiPred = await WDTaggerService.shared.predict(
                    cgImage: prep.sampleCG,
                    characterThreshold: characterThreshold
                )
            } else if CamieTaggerService.isModelInstalledOnDisk {
                aiPred = await CamieTaggerService.shared.predict(
                    cgImage: prep.sampleCG,
                    characterThreshold: characterThreshold,
                    copyrightThreshold: max(0.45, characterThreshold - 0.02)
                )
            }
        case .nativeVisionOnly:
            aiPred = nil
        }

        let outcome = Self.arbitrateStyleAndTags(
            wdPrediction: aiPred,
            nativeSignals: prep.nativeSignals,
            colorEntropyLow: prep.colorMetrics.isLowComplexity,
            brightness: prep.colorMetrics.brightness,
            sourcePlatform: sourcePlatform,
            hintTags: hintTags
        )

        var detectedRating = Self.evaluateStrictR18ContentRating(
            wdPrediction: aiPred,
            hintTags: hintTags,
            filePath: url.path
        )

        // 双引擎概率校准交叉复核：若 Camie-v2（Asymmetric Loss 未校准概率）初筛疑似 R-18 且并非由显式 R-18 目录/标签硬触发，
        // 当本机同时安装有标准 BCE 概率校准的 WD-SwinV2-v3 CoreML 模型时，自动对其执行毫秒级校准复核，彻底杜绝风景/3D 场景底噪误报
        if detectedRating == .r18,
           aiPred?.isAsymmetricUncalibratedModel == true,
           !Self.containsExplicitR18TagOrFolderSignal(tags: hintTags, filePath: url.path),
           WDTaggerService.isModelInstalledOnDisk,
           let calibratedPred = await WDTaggerService.shared.predict(
               cgImage: prep.sampleCG,
               characterThreshold: characterThreshold
           ) {
            detectedRating = Self.evaluateStrictR18ContentRating(
                wdPrediction: calibratedPred,
                hintTags: hintTags,
                filePath: url.path
            )
        }

        var animeFaceBoxes: [NormalizedTopLeftBox] = []
        if AnimeQualityAndStyleService.isFaceDetectModelInstalled {
            let detectedFaces = await AnimeQualityAndStyleService.shared.detectAnimeFacesOnly(in: prep.sampleCG)
            animeFaceBoxes = detectedFaces.compactMap {
                NormalizedTopLeftBox.fromAnimeFacePixelBox(
                    $0,
                    imageWidth: prep.sampleCG.width,
                    imageHeight: prep.sampleCG.height
                )
            }
        }

        let hasUprightCharacterPrior = Self.evaluateUprightCharacterPrior(
            style: outcome.style,
            wdPrediction: aiPred,
            nativeSignals: prep.nativeSignals,
            tags: outcome.tags.map(\.name) + hintTags
        )
        let focal = Self.resolveSmartFocalPoint(
            aspect: prep.aspect,
            animeFaces: animeFaceBoxes,
            nativeSignals: prep.nativeSignals,
            hasUprightCharacterPrior: hasUprightCharacterPrior
        )

        return ImageAnalysisResult(
            pixelWidth: prep.width,
            pixelHeight: prep.height,
            aspectCategory: prep.aspect,
            resolutionTier: prep.resTier,
            primaryHex: prep.colorMetrics.primaryHex,
            paletteHexList: prep.colorMetrics.paletteHex,
            standardColor: prep.colorMetrics.standardColor,
            brightness: prep.colorMetrics.brightness,
            warmth: prep.colorMetrics.warmth,
            styleCategory: outcome.style,
            visionTags: outcome.tags,
            detectedContentRating: detectedRating,
            focalPointX: focal.x,
            focalPointY: focal.y
        )
    }

    /// 专用于存量图库静默定焦与检视栏一键恢复 AI 焦点的极速通道（仅调度 11.5MB AnimeFace + 原生 Vision 空间检测，不启动重型打标模型）
    public func evaluateFocalPointOnly(
        at url: URL,
        styleCategory: WallpaperStyleCategory = .other,
        hintTags: [String] = []
    ) async -> (x: Double, y: Double)? {
        await acquireSlot()
        defer { releaseSlot() }

        guard StorageService.shared.isSupportedImageFile(url) else {
            return nil
        }

        let samplePair: (cg: CGImage, aspect: AspectCategory)? = await Task.detached(priority: .utility) {
            let dims = StorageService.shared.readImageDimensions(at: url)
            let sourceOpts: [CFString: Any] = [kCGImageSourceShouldCache: false]
            guard let imgSource = CGImageSourceCreateWithURL(url as CFURL, sourceOpts as CFDictionary) else {
                return nil
            }
            let thumbOpts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: 640
            ]
            guard let cg = CGImageSourceCreateThumbnailAtIndex(imgSource, 0, thumbOpts as CFDictionary) else {
                return nil
            }
            let w = dims?.width ?? cg.width
            let h = dims?.height ?? cg.height
            return (cg, AspectCategory.classify(width: w, height: h))
        }.value

        guard let (cg, aspect) = samplePair else { return nil }

        async let animeFacesTask: [DetectedAnimeFaceBox] = {
            guard AnimeQualityAndStyleService.isFaceDetectModelInstalled else { return [] }
            return await AnimeQualityAndStyleService.shared.detectAnimeFacesOnly(in: cg)
        }()
        async let spatialSignalsTask: NativeVisionSignals = Task.detached(priority: .utility) {
            Self.extractSpatialFocalSignalsOnly(from: cg)
        }.value

        let rawAnimeFaces = await animeFacesTask
        let spatialSignals = await spatialSignalsTask

        let animeFaceBoxes = rawAnimeFaces.compactMap {
            NormalizedTopLeftBox.fromAnimeFacePixelBox($0, imageWidth: cg.width, imageHeight: cg.height)
        }
        let hasUprightPrior = Self.evaluateUprightCharacterPrior(
            style: styleCategory,
            wdPrediction: nil,
            nativeSignals: spatialSignals,
            tags: hintTags
        )
        return Self.resolveSmartFocalPoint(
            aspect: aspect,
            animeFaces: animeFaceBoxes,
            nativeSignals: spatialSignals,
            hasUprightCharacterPrior: hasUprightPrior
        )
    }

    /// 专用于存量图库极速内容分级校准的轻量通道（不改动既有色彩、角色/IP 与美学标签；优先调用 CoreML BCE 校准引擎微批硬件加速）
    public func evaluateContentRatingOnly(
        at url: URL,
        hintTags: [String] = []
    ) async -> WallpaperContentRating? {
        if Self.containsHardAnatomicalOrFolderR18Signal(tags: hintTags, filePath: url.path) {
            return .r18
        }
        await acquireSlot()
        defer { releaseSlot() }

        guard StorageService.shared.isSupportedImageFile(url) else {
            return nil
        }

        let sampleCG: CGImage? = await Task.detached(priority: .utility) {
            let sourceOpts: [CFString: Any] = [kCGImageSourceShouldCache: false]
            guard let imgSource = CGImageSourceCreateWithURL(url as CFURL, sourceOpts as CFDictionary) else {
                return nil
            }
            let thumbOpts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: 512
            ]
            return CGImageSourceCreateThumbnailAtIndex(imgSource, 0, thumbOpts as CFDictionary)
        }.value

        guard let cg = sampleCG else { return nil }

        if WDTaggerService.isModelInstalledOnDisk,
           let wdPred = await WDTaggerService.shared.predict(cgImage: cg) {
            return Self.evaluateStrictR18ContentRating(
                wdPrediction: wdPred,
                hintTags: hintTags,
                filePath: url.path
            )
        }

        if CamieTaggerService.isModelInstalledOnDisk,
           let camiePred = await CamieTaggerService.shared.predict(cgImage: cg) {
            return Self.evaluateStrictR18ContentRating(
                wdPrediction: camiePred,
                hintTags: hintTags,
                filePath: url.path
            )
        }

        return Self.containsExplicitR18TagOrFolderSignal(tags: hintTags, filePath: url.path) ? .r18 : nil
    }

    // MARK: - 同步底层分析实现（供内置演示集生成与离线单元测试直接调用）

    private struct PreparedImageSample: @unchecked Sendable {
        let sampleCG: CGImage
        let width: Int
        let height: Int
        let aspect: AspectCategory
        let resTier: ResolutionTier
        let colorMetrics: ColorMetricsResult
        let nativeSignals: NativeVisionSignals
    }

    private static func prepareSampleAndNativeSignals(at url: URL) -> PreparedImageSample? {
        guard StorageService.shared.isSupportedImageFile(url) else { return nil }
        let dims = StorageService.shared.readImageDimensions(at: url)
        let sourceOpts: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let imgSource = CGImageSourceCreateWithURL(url as CFURL, sourceOpts as CFDictionary) else {
            return nil
        }

        // 生成 512px 硬件一步降采样图，兼顾 WDTagger 448px 输入清晰度与原生 Vision 多检测器精度
        let thumbOpts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: 512
        ]
        guard let sampleCG = CGImageSourceCreateThumbnailAtIndex(imgSource, 0, thumbOpts as CFDictionary) else {
            return nil
        }

        let width = dims?.width ?? sampleCG.width
        let height = dims?.height ?? sampleCG.height
        let aspect = AspectCategory.classify(width: width, height: height)
        let resTier = ResolutionTier.classify(width: width, height: height)
        let colorMetrics = extractColorMetrics(from: sampleCG)
        let nativeSignals = extractNativeVisionSignals(from: sampleCG)

        return PreparedImageSample(
            sampleCG: sampleCG,
            width: width,
            height: height,
            aspect: aspect,
            resTier: resTier,
            colorMetrics: colorMetrics,
            nativeSignals: nativeSignals
        )
    }

    public static func performSyncAnalysis(
        at url: URL,
        sourcePlatform: WallpaperSourcePlatform = .local,
        hintTags: [String] = []
    ) -> ImageAnalysisResult? {
        guard let prep = prepareSampleAndNativeSignals(at: url) else {
            return nil
        }

        let outcome = arbitrateStyleAndTags(
            wdPrediction: nil,
            nativeSignals: prep.nativeSignals,
            colorEntropyLow: prep.colorMetrics.isLowComplexity,
            brightness: prep.colorMetrics.brightness,
            sourcePlatform: sourcePlatform,
            hintTags: hintTags
        )

        let detectedRating = evaluateStrictR18ContentRating(
            wdPrediction: nil,
            hintTags: hintTags,
            filePath: url.path
        )

        let hasUprightPrior = evaluateUprightCharacterPrior(
            style: outcome.style,
            wdPrediction: nil,
            nativeSignals: prep.nativeSignals,
            tags: outcome.tags.map(\.name) + hintTags
        )
        let focal = resolveSmartFocalPoint(
            aspect: prep.aspect,
            animeFaces: [],
            nativeSignals: prep.nativeSignals,
            hasUprightCharacterPrior: hasUprightPrior
        )

        return ImageAnalysisResult(
            pixelWidth: prep.width,
            pixelHeight: prep.height,
            aspectCategory: prep.aspect,
            resolutionTier: prep.resTier,
            primaryHex: prep.colorMetrics.primaryHex,
            paletteHexList: prep.colorMetrics.paletteHex,
            standardColor: prep.colorMetrics.standardColor,
            brightness: prep.colorMetrics.brightness,
            warmth: prep.colorMetrics.warmth,
            styleCategory: outcome.style,
            visionTags: outcome.tags,
            detectedContentRating: detectedRating,
            focalPointX: focal.x,
            focalPointY: focal.y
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

    // MARK: - 原生 Vision 多检测器信号提取与「按画面主体分流」双引擎联合裁决

    public struct NativeVisionMapping: Sendable, Equatable {
        public let category: WallpaperStyleCategory
        public let chineseTag: String
        public let semanticGroup: String
        public let weight: Double
        public let isAnimal: Bool
        public let isPerson: Bool
        public let is2DMedium: Bool
    }

    public struct NativeVisionSignals: Sendable {
        public var rawConfidences: [String: Double] = [:]
        public var attentionConfidences: [String: Double] = [:]
        public var recognizedAnimalTag: String? = nil
        public var recognizedAnimalConfidence: Double = 0
        public var maxFaceArea: Double = 0
        public var maxHumanArea: Double = 0
        /// 左上原点归一化原生人脸框列表
        public var faceBoxes: [NormalizedTopLeftBox] = []
        /// 左上原点归一化人体上半身框列表
        public var humanBoxes: [NormalizedTopLeftBox] = []
        /// 左上原点归一化动物主体框列表
        public var animalBoxes: [NormalizedTopLeftBox] = []
        /// 左上原点归一化人体骨骼头颈锚点
        public var poseHeadAnchor: CGPoint? = nil
        /// 左上原点归一化注意力显著性高响应峰值质心（无偏置）
        public var salientPeakPoint: CGPoint? = nil
        /// 左上原点归一化带温和上半区先验的显著性质心（仅在正立人物竖图且未检出显式头脸框时启用）
        public var salientUpperBiasedPoint: CGPoint? = nil

        public init(
            rawConfidences: [String: Double] = [:],
            attentionConfidences: [String: Double] = [:],
            recognizedAnimalTag: String? = nil,
            recognizedAnimalConfidence: Double = 0,
            maxFaceArea: Double = 0,
            maxHumanArea: Double = 0,
            faceBoxes: [NormalizedTopLeftBox] = [],
            humanBoxes: [NormalizedTopLeftBox] = [],
            animalBoxes: [NormalizedTopLeftBox] = [],
            poseHeadAnchor: CGPoint? = nil,
            salientPeakPoint: CGPoint? = nil,
            salientUpperBiasedPoint: CGPoint? = nil
        ) {
            self.rawConfidences = rawConfidences
            self.attentionConfidences = attentionConfidences
            self.recognizedAnimalTag = recognizedAnimalTag
            self.recognizedAnimalConfidence = recognizedAnimalConfidence
            self.maxFaceArea = maxFaceArea
            self.maxHumanArea = maxHumanArea
            self.faceBoxes = faceBoxes
            self.humanBoxes = humanBoxes
            self.animalBoxes = animalBoxes
            self.poseHeadAnchor = poseHeadAnchor
            self.salientPeakPoint = salientPeakPoint
            self.salientUpperBiasedPoint = salientUpperBiasedPoint
        }
    }

    /// 一次并行提取全图分类、显著性注意力热力图、动物框、人脸/人体框与头颈骨骼信号
    public static func extractNativeVisionSignals(from cgImage: CGImage) -> NativeVisionSignals {
        var signals = NativeVisionSignals()
        let classifyReq = VNClassifyImageRequest()
        let animalReq = VNRecognizeAnimalsRequest()
        let faceReq = VNDetectFaceRectanglesRequest()
        let humanReq = VNDetectHumanRectanglesRequest()
        let poseReq = VNDetectHumanBodyPoseRequest()
        let attentionReq = VNGenerateAttentionBasedSaliencyImageRequest()

        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        do {
            try handler.perform([classifyReq, animalReq, faceReq, humanReq, poseReq, attentionReq])

            // 1. 收集全图所有有效置信度分类标签（不再使用 .prefix(8) 截断，防止床单层级同义词挤掉主体动物）
            if let observations = classifyReq.results {
                for obs in observations where obs.confidence >= 0.06 {
                    signals.rawConfidences[obs.identifier.lowercased()] = Double(obs.confidence)
                }
            }

            // 2. 专用猫狗动物框识别 + 空间锚点收集
            populateSpatialSignals(
                into: &signals,
                animals: animalReq.results,
                faces: faceReq.results,
                humans: humanReq.results,
                poses: poseReq.results,
                saliencyObservation: attentionReq.results?.first
            )

            // 3. 若显著性注意力框聚焦于局部主体（面积 < 0.72），对该主体 ROI 再做一次快速分类以削弱背景杂物干扰
            if let salientBox = attentionReq.results?.first?.salientObjects?.first?.boundingBox {
                let boxArea = Double(salientBox.width * salientBox.height)
                if boxArea >= 0.05 && boxArea <= 0.74 {
                    let roiReq = VNClassifyImageRequest()
                    roiReq.regionOfInterest = salientBox
                    try? handler.perform([roiReq])
                    if let roiObs = roiReq.results {
                        for obs in roiObs where obs.confidence >= 0.08 {
                            signals.attentionConfidences[obs.identifier.lowercased()] = Double(obs.confidence)
                        }
                    }
                }
            }
        } catch {
            // 极端纯色或受限沙盒环境安全降级
        }
        return signals
    }

    /// 轻量空间焦点检测通道（省去全图与 ROI 两次 VNClassifyImageRequest，专供存量壁纸极速静默定焦）
    public static func extractSpatialFocalSignalsOnly(from cgImage: CGImage) -> NativeVisionSignals {
        var signals = NativeVisionSignals()
        let animalReq = VNRecognizeAnimalsRequest()
        let faceReq = VNDetectFaceRectanglesRequest()
        let humanReq = VNDetectHumanRectanglesRequest()
        let poseReq = VNDetectHumanBodyPoseRequest()
        let attentionReq = VNGenerateAttentionBasedSaliencyImageRequest()

        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        do {
            try handler.perform([animalReq, faceReq, humanReq, poseReq, attentionReq])
            populateSpatialSignals(
                into: &signals,
                animals: animalReq.results,
                faces: faceReq.results,
                humans: humanReq.results,
                poses: poseReq.results,
                saliencyObservation: attentionReq.results?.first
            )
        } catch {
            // 安全降级
        }
        return signals
    }

    private static func populateSpatialSignals(
        into signals: inout NativeVisionSignals,
        animals: [VNRecognizedObjectObservation]?,
        faces: [VNFaceObservation]?,
        humans: [VNHumanObservation]?,
        poses: [VNHumanBodyPoseObservation]?,
        saliencyObservation: VNSaliencyImageObservation?
    ) {
        if let animals {
            for obs in animals {
                var bestAnimalConf: Double = 0
                for label in obs.labels {
                    let c = Double(label.confidence)
                    if c > bestAnimalConf { bestAnimalConf = c }
                    if c > signals.recognizedAnimalConfidence {
                        let id = label.identifier.lowercased()
                        signals.recognizedAnimalConfidence = c
                        signals.recognizedAnimalTag = id.contains("dog") ? "汪星人" : (id.contains("cat") ? "喵星人" : "萌宠生灵")
                    }
                }
                if bestAnimalConf >= 0.25 {
                    signals.animalBoxes.append(
                        NormalizedTopLeftBox.fromVisionBottomLeftRect(obs.boundingBox, confidence: bestAnimalConf)
                    )
                }
            }
        }

        if let faces {
            for f in faces {
                let area = Double(f.boundingBox.width * f.boundingBox.height)
                signals.maxFaceArea = max(signals.maxFaceArea, area)
                signals.faceBoxes.append(
                    NormalizedTopLeftBox.fromVisionBottomLeftRect(f.boundingBox, confidence: Double(f.confidence))
                )
            }
        }

        if let humans {
            for h in humans {
                let area = Double(h.boundingBox.width * h.boundingBox.height)
                signals.maxHumanArea = max(signals.maxHumanArea, area)
                signals.humanBoxes.append(
                    NormalizedTopLeftBox.fromVisionBottomLeftRect(h.boundingBox, confidence: Double(h.confidence))
                )
            }
        }

        if let poses, !poses.isEmpty {
            signals.poseHeadAnchor = extractHeadOrNeckAnchorFromPoses(poses)
        }

        if let salObs = saliencyObservation {
            let peaks = extractSaliencyPeakCentroids(from: salObs)
            signals.salientPeakPoint = peaks.unbiased
            signals.salientUpperBiasedPoint = peaks.upperBiased
        }
    }

    private static func extractHeadOrNeckAnchorFromPoses(_ poses: [VNHumanBodyPoseObservation]) -> CGPoint? {
        let headJoints: [VNHumanBodyPoseObservation.JointName] = [.nose, .leftEye, .rightEye, .leftEar, .rightEar]
        let neckShoulderJoints: [VNHumanBodyPoseObservation.JointName] = [.neck, .leftShoulder, .rightShoulder]

        var bestScore: Double = 0
        var bestAnchor: CGPoint? = nil

        for pose in poses {
            guard let pts = try? pose.recognizedPoints(.all) else { continue }
            var headWX: Double = 0
            var headWY: Double = 0
            var headWeightSum: Double = 0

            for joint in headJoints {
                if let p = pts[joint], p.confidence >= 0.24 {
                    let w = Double(p.confidence)
                    headWX += Double(p.location.x) * w
                    headWY += Double(1.0 - p.location.y) * w
                    headWeightSum += w
                }
            }

            if headWeightSum > bestScore {
                bestScore = headWeightSum
                bestAnchor = CGPoint(x: headWX / headWeightSum, y: headWY / headWeightSum)
                continue
            }

            if bestAnchor == nil {
                var neckWX: Double = 0
                var neckWY: Double = 0
                var neckWeightSum: Double = 0
                for joint in neckShoulderJoints {
                    if let p = pts[joint], p.confidence >= 0.28 {
                        let w = Double(p.confidence)
                        neckWX += Double(p.location.x) * w
                        neckWY += Double(1.0 - p.location.y) * w
                        neckWeightSum += w
                    }
                }
                if neckWeightSum > 0 {
                    let estHeadY = max(0.06, (neckWY / neckWeightSum) - 0.065)
                    bestAnchor = CGPoint(x: neckWX / neckWeightSum, y: estHeadY)
                }
            }
        }
        return bestAnchor
    }

    /// 从 Vision 68×68 注意力显著性热力图提取高响应峰值簇质心（平方抑制背景弥散底噪，自动对齐左上原点坐标系）
    private static func extractSaliencyPeakCentroids(
        from observation: VNSaliencyImageObservation
    ) -> (unbiased: CGPoint?, upperBiased: CGPoint?) {
        let pb = observation.pixelBuffer
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }

        let w = CVPixelBufferGetWidth(pb)
        let h = CVPixelBufferGetHeight(pb)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pb)
        guard w >= 4, h >= 4,
              CVPixelBufferGetPixelFormatType(pb) == kCVPixelFormatType_OneComponent32Float,
              let basePtr = CVPixelBufferGetBaseAddress(pb) else {
            if let firstObj = observation.salientObjects?.first {
                let box = NormalizedTopLeftBox.fromVisionBottomLeftRect(firstObj.boundingBox)
                let pt = CGPoint(x: box.centerX, y: box.centerY)
                return (pt, pt)
            }
            return (nil, nil)
        }

        // 先扫描全局最大与平均显著度，并检查缓冲区行方向与 Vision salientObjects (左下原点) 的一致性
        var minVal: Float = .greatestFiniteMagnitude
        var maxVal: Float = 0
        var sumVal: Double = 0
        var rawWeightedRowSum: Double = 0
        var rawWeightTotal: Double = 0

        for row in 0..<h {
            let rowPtr = basePtr.advanced(by: row * bytesPerRow).assumingMemoryBound(to: Float.self)
            for col in 0..<w {
                let v = rowPtr[col]
                guard v.isFinite && v >= 0 else { continue }
                if v < minVal { minVal = v }
                if v > maxVal { maxVal = v }
                let dv = Double(v)
                sumVal += dv
                rawWeightedRowSum += Double(row) * dv
                rawWeightTotal += dv
            }
        }

        let count = Double(w * h)
        let meanVal = sumVal / max(1.0, count)
        let dynamicRange = Double(maxVal) - meanVal
        guard dynamicRange >= 0.045 else {
            if let firstObj = observation.salientObjects?.first {
                let box = NormalizedTopLeftBox.fromVisionBottomLeftRect(firstObj.boundingBox)
                let boxArea = box.area
                if boxArea >= 0.01 && boxArea <= 0.82 {
                    let pt = CGPoint(x: box.centerX, y: box.centerY)
                    return (pt, pt)
                }
            }
            return (nil, nil)
        }

        // CoreVideo 单通道缓冲区在 macOS 上标准为 row 0 = 顶部；若存在 salientObjects 且明显位于上下半区，做一次防翻转自校验
        var isRowZeroAtBottom = false
        if let objs = observation.salientObjects, !objs.isEmpty, rawWeightTotal > 0 {
            var objAreaSum = 0.0
            var objTopLeftYSum = 0.0
            for o in objs {
                let tl = NormalizedTopLeftBox.fromVisionBottomLeftRect(o.boundingBox)
                let a = max(0.001, tl.area)
                objAreaSum += a
                objTopLeftYSum += tl.centerY * a
            }
            let expectedTopLeftY = objTopLeftYSum / objAreaSum
            let rawNormRow = (rawWeightedRowSum / rawWeightTotal + 0.5) / Double(h)
            if abs(expectedTopLeftY - 0.5) > 0.14 &&
               abs((1.0 - rawNormRow) - expectedTopLeftY) + 0.10 < abs(rawNormRow - expectedTopLeftY) {
                isRowZeroAtBottom = true
            }
        }

        let threshold = meanVal + dynamicRange * 0.56
        var wx: Double = 0
        var wy: Double = 0
        var wTotal: Double = 0

        var ubWx: Double = 0
        var ubWy: Double = 0
        var ubWTotal: Double = 0

        for row in 0..<h {
            let rowPtr = basePtr.advanced(by: row * bytesPerRow).assumingMemoryBound(to: Float.self)
            let rawY = (Double(row) + 0.5) / Double(h)
            let topLeftY = isRowZeroAtBottom ? (1.0 - rawY) : rawY
            // 对正立人物竖图在 y ∈ [0.05, 0.42] 头部区间赋予温和增益（0 * 增益 = 0，绝不把纯黑夜空吸到顶部）
            let upperGain: Double = (topLeftY >= 0.05 && topLeftY <= 0.42) ? 1.55 : 1.0

            for col in 0..<w {
                let v = Double(rowPtr[col])
                guard v.isFinite && v > threshold else { continue }
                let excess = v - threshold
                let weight = excess * excess
                let topLeftX = (Double(col) + 0.5) / Double(w)

                wx += topLeftX * weight
                wy += topLeftY * weight
                wTotal += weight

                let biasedW = weight * upperGain
                ubWx += topLeftX * biasedW
                ubWy += topLeftY * biasedW
                ubWTotal += biasedW
            }
        }

        guard wTotal > 1e-9 else { return (nil, nil) }
        let unbiased = CGPoint(x: wx / wTotal, y: wy / wTotal)
        let upperBiased = ubWTotal > 1e-9
            ? CGPoint(x: ubWx / ubWTotal, y: ubWy / ubWTotal)
            : unbiased
        return (unbiased, upperBiased)
    }

    // MARK: - 三级视觉焦点瀑布仲裁纯函数（L1 二次元脸/真人脸/萌宠 -> L2 头肩骨骼 -> L3 注意力显著性峰值）

    public static func evaluateUprightCharacterPrior(
        style: WallpaperStyleCategory,
        wdPrediction: WDTaggerPrediction?,
        nativeSignals: NativeVisionSignals,
        tags: [String]
    ) -> Bool {
        let lowerTags = Set(tags.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
        let nonTopFocusTokens: [String] = [
            "upside_down", "lying", "on_back", "on_side", "on_stomach",
            "foot_focus", "feet", "soles", "ass_focus", "from_below"
        ]
        if let g = wdPrediction?.generalScores {
            for tok in nonTopFocusTokens where (g[tok] ?? 0) >= 0.35 {
                return false
            }
            if (g["no_humans"] ?? 0) >= 0.45 {
                return false
            }
        }
        for tok in nonTopFocusTokens {
            if lowerTags.contains(tok) || lowerTags.contains(where: { $0.contains("倒立") || $0.contains("卧姿") }) {
                return false
            }
        }
        if lowerTags.contains("无人风景") || lowerTags.contains("no_humans") {
            return false
        }

        if style == .anime || style == .portraitArt {
            return true
        }
        if let wd = wdPrediction {
            if !wd.characterHits.isEmpty { return true }
            let personProb = max(wd.generalScores["1girl"] ?? 0, max(wd.generalScores["1boy"] ?? 0, wd.generalScores["solo"] ?? 0))
            if personProb >= 0.42 { return true }
        }
        if nativeSignals.maxHumanArea >= 0.04 || nativeSignals.maxFaceArea >= 0.005 {
            return true
        }
        return false
    }

    /// 纯函数：融合 L1 面孔锚点、L2 头肩姿态锚点与 L3 注意力显著性热力峰值，输出左上原点归一化焦点 `(x, y)`
    public static func resolveSmartFocalPoint(
        aspect: AspectCategory,
        animeFaces: [NormalizedTopLeftBox],
        nativeSignals: NativeVisionSignals,
        hasUprightCharacterPrior: Bool
    ) -> (x: Double, y: Double) {
        func clampPoint(_ x: Double, _ y: Double) -> (x: Double, y: Double) {
            (max(0.03, min(0.97, x)), max(0.03, min(0.97, y)))
        }

        // L1-A: 专精二次元人脸检测框（YOLOv8n-AnimeFace，最高优先级精准锁眉眼）
        let validAnimeFaces = animeFaces
            .filter { $0.area >= 0.0006 && $0.confidence >= 0.30 }
            .sorted { ($0.area * pow($0.confidence, 1.25)) > ($1.area * pow($1.confidence, 1.25)) }

        if let primary = validAnimeFaces.first {
            let pt = resolvePrimaryOrDualFaceFocal(validAnimeFaces, primary: primary)
            return clampPoint(pt.x, pt.y)
        }

        // L1-B: 原生 Vision 真人/半写实人脸框
        let validNativeFaces = nativeSignals.faceBoxes
            .filter { $0.area >= 0.0008 }
            .sorted { ($0.area * max(0.35, $0.confidence)) > ($1.area * max(0.35, $1.confidence)) }

        if let primaryFace = validNativeFaces.first {
            let pt = resolvePrimaryOrDualFaceFocal(validNativeFaces, primary: primaryFace)
            return clampPoint(pt.x, pt.y)
        }

        // L1-C: 萌宠动物主体框（当非显式人物主图时优先对准小动物头部）
        if !hasUprightCharacterPrior {
            let validAnimals = nativeSignals.animalBoxes
                .filter { $0.area >= 0.006 && $0.confidence >= 0.28 }
                .sorted { ($0.area * $0.confidence) > ($1.area * $1.confidence) }
            if let animal = validAnimals.first {
                return clampPoint(animal.centerX, animal.minY + animal.height * 0.38)
            }
        }

        // L2-A: 人体骨骼头颈关键点（覆盖侧颜、低头或背影角色）
        if let headPose = nativeSignals.poseHeadAnchor {
            return clampPoint(Double(headPose.x), Double(headPose.y))
        }

        // L2-B: 人体上半身检测框（取上半身框顶部 26% 头肩核心位）
        let validHumans = nativeSignals.humanBoxes
            .filter { $0.area >= 0.012 }
            .sorted { ($0.area * max(0.35, $0.confidence)) > ($1.area * max(0.35, $1.confidence)) }

        if let human = validHumans.first {
            return clampPoint(human.centerX, human.minY + human.height * 0.26)
        }

        // 若含动物框但此前因人物先验跳过，此处作为 L2-C 兜底采纳
        if let animal = nativeSignals.animalBoxes.sorted(by: { ($0.area * $0.confidence) > ($1.area * $1.confidence) }).first,
           animal.area >= 0.008 {
            return clampPoint(animal.centerX, animal.minY + animal.height * 0.38)
        }

        // L3: Vision 68×68 注意力显著性热力峰值簇质心
        if hasUprightCharacterPrior && aspect == .portrait,
           let biased = nativeSignals.salientUpperBiasedPoint {
            return clampPoint(Double(biased.x), Double(biased.y))
        }
        if let peak = nativeSignals.salientPeakPoint {
            return clampPoint(Double(peak.x), Double(peak.y))
        }

        // 极端纯色渐变图保底：正立人物竖图微偏黄金上三分位，其余严格几何居中
        if hasUprightCharacterPrior && aspect == .portrait {
            return (0.50, 0.28)
        }
        return (0.50, 0.50)
    }

    /// 单主角直接锁定眉眼线；双并列主角在横框可同屏容纳时取加权眉眼中心，纵向跨度过大时果断锁定第一主角防双切
    private static func resolvePrimaryOrDualFaceFocal(
        _ sortedFaces: [NormalizedTopLeftBox],
        primary: NormalizedTopLeftBox
    ) -> (x: Double, y: Double) {
        let w1 = primary.area * pow(max(0.30, primary.confidence), 1.25)
        let x1 = primary.centerX
        let y1 = primary.eyeLineY

        if sortedFaces.count >= 2 {
            let second = sortedFaces[1]
            let w2 = second.area * pow(max(0.30, second.confidence), 1.25)
            let x2 = second.centerX
            let y2 = second.eyeLineY
            if w2 >= w1 * 0.52 && abs(y1 - y2) <= 0.30 && abs(x1 - x2) <= 0.58 {
                let sumW = max(1e-9, w1 + w2)
                return ((x1 * w1 + x2 * w2) / sumW, (y1 * w1 + y2 * w2) / sumW)
            }
        }
        return (x1, y1)
    }

    /// 融合 WD-SwinV2 CoreML 预测（可选）、原生 Vision 信号、外部原站/目录标签与色彩复杂度，按「主体优先分流法则」裁决最终分类与中文标签
    public static func arbitrateStyleAndTags(
        wdPrediction: WDTaggerPrediction?,
        nativeSignals: NativeVisionSignals,
        colorEntropyLow: Bool,
        brightness: BrightnessLevel,
        sourcePlatform: WallpaperSourcePlatform,
        hintTags: [String]
    ) -> (style: WallpaperStyleCategory, tags: [WallpaperTagEntry]) {
        let extSignals = AnimeTagKnowledgeBase.evaluateExternalTagSignals(hintTags, sourcePlatform: sourcePlatform)

        // 若 WD-SwinV2 CoreML 模型已产出高维预测，走高精度二次元角色识别 + 主体场景分流主路径，并用原生 Vision 辅助三次元校验
        if let wd = wdPrediction {
            return arbitrateWithWDTagger(
                wd: wd,
                nativeSignals: nativeSignals,
                extSignals: extSignals,
                colorEntropyLow: colorEntropyLow,
                brightness: brightness
            )
        }

        // 保底路径：使用彻底消除子串污染与层级截断的原生 Vision 多信号裁决
        return arbitrateWithNativeVisionOnly(
            nativeSignals: nativeSignals,
            extSignals: extSignals,
            colorEntropyLow: colorEntropyLow,
            brightness: brightness
        )
    }

    // MARK: - 主路径：WD-SwinV2 CoreML (10,861 维角色 + 场景) 联合裁决

    private static func arbitrateWithWDTagger(
        wd: WDTaggerPrediction,
        nativeSignals: NativeVisionSignals,
        extSignals: AnimeTagKnowledgeBase.ExternalTagSignals,
        colorEntropyLow: Bool,
        brightness: BrightnessLevel
    ) -> (style: WallpaperStyleCategory, tags: [WallpaperTagEntry]) {
        let g = wd.generalScores
        var outputTags: [WallpaperTagEntry] = []

        // 1. 提取识别到的二次元角色标签（置顶展示）与原作游戏/番剧 IP 标签（紧随其后）
        var seenTagNames = Set<String>()
        for charHit in wd.characterHits.prefix(3) where !seenTagNames.contains(charHit.chineseName) {
            seenTagNames.insert(charHit.chineseName)
            outputTags.append(WallpaperTagEntry(name: charHit.chineseName, source: .character))
        }
        for extChar in extSignals.detectedCharacters where !seenTagNames.contains(extChar) {
            seenTagNames.insert(extChar)
            outputTags.append(WallpaperTagEntry(name: extChar, source: .character))
        }

        for copHit in wd.copyrightHits.prefix(2) where !seenTagNames.contains(copHit.chineseName) {
            seenTagNames.insert(copHit.chineseName)
            outputTags.append(WallpaperTagEntry(name: copHit.chineseName, source: .copyright))
        }
        for extCop in extSignals.detectedCopyrights.prefix(2) where !seenTagNames.contains(extCop) {
            seenTagNames.insert(extCop)
            outputTags.append(WallpaperTagEntry(name: extCop, source: .copyright))
        }

        // 2. 收集高置信度精选桌面壁纸中文美学标签（Camie-v2 采用 Asymmetric Loss 未校准分布，需使用官方推荐的 ~0.50 门槛抑制无人场景底噪假标签）
        var candidateCurated: [(name: String, score: Double)] = []
        var sceneScores: [WallpaperStyleCategory: Double] = extSignals.categoryScores
        let sceneProbGate: Double = wd.isAsymmetricUncalibratedModel ? 0.38 : 0.18
        let curatedProbGate: Double = wd.isAsymmetricUncalibratedModel ? 0.50 : 0.28

        for (rawTag, prob) in g {
            guard let spec = AnimeTagKnowledgeBase.curatedGeneralTags[rawTag] else { continue }
            if let cat = spec.category, prob >= sceneProbGate {
                sceneScores[cat, default: 0] += prob * spec.weight
            }
            if prob >= curatedProbGate {
                candidateCurated.append((spec.chineseName, prob * max(0.85, spec.weight)))
            }
        }

        // 原生 Vision 对三次元动物（如夸张表情包柴犬）提供联合补强信号
        let nativeAnimalInfo = extractNativeAnimalSummary(from: nativeSignals)
        if nativeAnimalInfo.score >= 0.22 {
            sceneScores[.floraFauna, default: 0] += nativeAnimalInfo.score * 1.65
            if let animalTag = nativeAnimalInfo.tag,
               !candidateCurated.contains(where: { $0.name.contains("犬") || $0.name.contains("汪") || $0.name.contains("猫") || $0.name.contains("喵") }) {
                candidateCurated.append((animalTag, nativeAnimalInfo.score * 1.4))
            }
        }

        candidateCurated.sort { $0.score > $1.score }
        for item in candidateCurated {
            if outputTags.count >= 7 { break }
            if !seenTagNames.contains(item.name) {
                seenTagNames.insert(item.name)
                outputTags.append(WallpaperTagEntry(name: item.name, source: .vision))
            }
        }

        // 3. 核心构图主体判定：人物角色主体 vs 动物主体 vs 无人场景（风景/建筑/星空/科幻/极简）
        let noHumansProb = g["no_humans"] ?? 0
        let sceneryProb = g["scenery"] ?? 0
        let wideShotProb = max(g["wide_shot"] ?? 0, g["very_wide_shot"] ?? 0)
        let animalFocusProb = g["animal_focus"] ?? 0
        let maxAnimalSpeciesProb = [
            g["dog"], g["shiba_inu"], g["puppy"], g["cat"], g["black_cat"], g["white_cat"],
            g["kitten"], g["fox"], g["wolf"], g["rabbit"], g["bird"], g["owl"], g["whale"],
            g["panda"], g["tiger"], g["deer"], g["horse"], g["penguin"], g["hamster"]
        ].compactMap { $0 }.max() ?? 0

        let maxPersonProb = [
            g["1girl"], g["1boy"], g["2girls"], g["3girls"], g["multiple_girls"],
            g["2boys"], g["multiple_boys"], g["solo"]
        ].compactMap { $0 }.max() ?? 0

        let closeCharacterFocusProb = [
            g["portrait"], g["close-up"], g["upper_body"], g["cowboy_shot"], g["looking_at_viewer"]
        ].compactMap { $0 }.max() ?? 0

        let maxCharHitProb = wd.characterHits.first?.confidence ?? 0
        let maxCopHitProb = wd.copyrightHits.first?.confidence ?? 0
        let photoRealProb = max(g["photo_(medium)"] ?? 0, max(g["real_life"] ?? 0, g["realistic"] ?? 0))
        let isPhotographicReal = extSignals.hasExplicitPhotoReal ||
            (photoRealProb >= 0.42 && maxCharHitProb < 0.45 && maxCopHitProb < 0.48 && !extSignals.hasExplicitAnimeMedium)

        // 判断人物是否仅仅是宏大风景/星空下的微小远景背影点缀
        let isTinyFigureInGrandScenery = (sceneryProb >= 0.72 && (wideShotProb >= 0.28 || (g["from_behind"] ?? 0) >= 0.45)) &&
            closeCharacterFocusProb < 0.18 &&
            maxCharHitProb < 0.45

        let isAnimalPrimarySubject = (animalFocusProb >= 0.30 && maxCharHitProb < 0.48 && closeCharacterFocusProb < 0.35) ||
            (noHumansProb >= 0.35 && (maxAnimalSpeciesProb >= 0.26 || nativeAnimalInfo.score >= 0.22)) ||
            (maxPersonProb < 0.32 && maxCharHitProb < 0.40 && (maxAnimalSpeciesProb >= 0.28 || nativeAnimalInfo.score >= 0.22))

        let hasProminentPersonSubject = !isAnimalPrimarySubject &&
            noHumansProb < 0.45 &&
            !isTinyFigureInGrandScenery &&
            (maxCharHitProb >= 0.48 || maxPersonProb >= 0.45 || (extSignals.hasExplicitCharacterOrGirl && !extSignals.hasExplicitNoHumans && sceneryProb < 0.75))

        let chosenStyle: WallpaperStyleCategory
        if isAnimalPrimarySubject {
            chosenStyle = .floraFauna
        } else if hasProminentPersonSubject {
            // 若机甲/宇航员等重科幻主题压倒性突出且无特定萌系角色，允许归入科幻；否则二次元角色统一归入「动漫插画」，三次元真人归入「人物肖像」
            if (g["mecha"] ?? 0) >= 0.65 && maxCharHitProb < 0.45 {
                chosenStyle = .sciFi
            } else {
                chosenStyle = isPhotographicReal ? .portraitArt : .anime
            }
        } else {
            // 无人纯景或宏大场景为主体：按 星空夜景 / 科幻赛博 / 城市建筑 / 自然风景 / 动物植物 / 极简抽象 最高得分精准分流
            var nonCharacterScores = sceneScores
            nonCharacterScores.removeValue(forKey: .anime)
            nonCharacterScores.removeValue(forKey: .portraitArt)

            if sceneryProb >= 0.45 && (g["outdoors"] ?? 0) >= 0.40 {
                nonCharacterScores[.nature, default: 0] += sceneryProb * 0.45
            }
            if colorEntropyLow && (nonCharacterScores.values.max() ?? 0) < 0.35 {
                nonCharacterScores[.minimalist, default: 0] += 0.65
                if !seenTagNames.contains("极简光影") {
                    outputTags.append(WallpaperTagEntry(name: "极简光影", source: .vision))
                }
            }

            if let best = nonCharacterScores.max(by: { $0.value < $1.value }), best.value >= 0.25 {
                chosenStyle = best.key
            } else if maxPersonProb >= 0.28 {
                chosenStyle = isPhotographicReal ? .portraitArt : .anime
            } else {
                chosenStyle = colorEntropyLow ? .minimalist : .other
            }
        }

        appendBrightnessMoodTag(brightness: brightness, into: &outputTags)
        return (chosenStyle, Array(outputTags.prefix(8)))
    }

    // MARK: - 保底路径：重构版 macOS 原生 Vision 零碰撞多信号裁决

    private static func arbitrateWithNativeVisionOnly(
        nativeSignals: NativeVisionSignals,
        extSignals: AnimeTagKnowledgeBase.ExternalTagSignals,
        colorEntropyLow: Bool,
        brightness: BrightnessLevel
    ) -> (style: WallpaperStyleCategory, tags: [WallpaperTagEntry]) {
        var groupBestScore: [String: (category: WallpaperStyleCategory, tag: String, score: Double)] = [:]
        var maxAnimalScore: Double = nativeSignals.recognizedAnimalConfidence
        var bestAnimalTag: String? = nativeSignals.recognizedAnimalTag
        var maxPersonScore: Double = 0
        var max2DMediumScore: Double = extSignals.hasExplicitAnimeMedium ? 0.55 : 0

        // 融合全图与显著性注意力框置信度（注意力主体框命中的物体获得 1.25x 主体显著性提权）
        var combinedConfidences = nativeSignals.rawConfidences
        for (id, roiConf) in nativeSignals.attentionConfidences {
            let boosted = min(1.0, roiConf * 1.25)
            combinedConfidences[id] = max(combinedConfidences[id] ?? 0, boosted)
        }

        for (id, conf) in combinedConfidences {
            guard let mapped = mapNativeVisionIdentifier(id) else { continue }
            if mapped.is2DMedium {
                max2DMediumScore = max(max2DMediumScore, conf)
            }
            // 普通语义分类需达到 >= 0.12（2D 媒介指示器如 illustrations 在 0.06 即可辅助区分二次元与实拍）
            guard conf >= 0.12 || (mapped.isPerson && conf >= 0.10) else { continue }

            let weighted = conf * mapped.weight
            if mapped.isAnimal && weighted > maxAnimalScore {
                maxAnimalScore = weighted
                bestAnimalTag = mapped.chineseTag
            }
            if mapped.isPerson {
                maxPersonScore = max(maxPersonScore, weighted)
            }

            // 同一语义组（例如同属“汪星人”或“海洋湖泊”的父子层级词）取最高值而非无上限累加，彻底消除同义词霸榜
            if let existing = groupBestScore[mapped.semanticGroup] {
                if weighted > existing.score {
                    groupBestScore[mapped.semanticGroup] = (mapped.category, mapped.chineseTag, weighted)
                }
            } else {
                groupBestScore[mapped.semanticGroup] = (mapped.category, mapped.chineseTag, weighted)
            }
        }

        // 结合人脸/人体框面积增强人物主体置信度
        if nativeSignals.maxFaceArea >= 0.015 || nativeSignals.maxHumanArea >= 0.08 {
            maxPersonScore = max(maxPersonScore, 0.42)
        } else if nativeSignals.maxFaceArea > 0.004 || nativeSignals.maxHumanArea > 0.03 {
            maxPersonScore = max(maxPersonScore, 0.25)
        }

        var categoryScores: [WallpaperStyleCategory: Double] = extSignals.categoryScores
        for entry in groupBestScore.values where entry.category != .anime && entry.category != .portraitArt {
            categoryScores[entry.category, default: 0] += entry.score
        }

        var outputTags: [WallpaperTagEntry] = []
        for extChar in extSignals.detectedCharacters {
            outputTags.append(WallpaperTagEntry(name: extChar, source: .character))
        }
        for extCop in extSignals.detectedCopyrights.prefix(2) where !outputTags.contains(where: { $0.name == extCop }) {
            outputTags.append(WallpaperTagEntry(name: extCop, source: .copyright))
        }

        let is2DAnime = !extSignals.hasExplicitPhotoReal &&
            (extSignals.hasExplicitAnimeMedium || max2DMediumScore >= 0.06)

        let hasAnimalSubject = maxAnimalScore >= 0.20 && maxPersonScore < 0.28 && !extSignals.hasExplicitCharacterOrGirl
        let hasPersonSubject = !extSignals.hasExplicitNoHumans &&
            (maxPersonScore >= 0.16 || extSignals.hasExplicitCharacterOrGirl || (is2DAnime && maxPersonScore >= 0.10))

        let chosenStyle: WallpaperStyleCategory
        if hasAnimalSubject {
            chosenStyle = .floraFauna
            if let aTag = bestAnimalTag {
                outputTags.append(WallpaperTagEntry(name: aTag, source: .vision))
            }
        } else if hasPersonSubject {
            chosenStyle = is2DAnime ? .anime : .portraitArt
            outputTags.append(WallpaperTagEntry(name: is2DAnime ? "二次元角色" : "人物写真", source: .vision))
        } else {
            let bestScene = categoryScores.max(by: { $0.value < $1.value })
            if let scene = bestScene, scene.value >= 0.18 {
                chosenStyle = scene.key
            } else if is2DAnime && max2DMediumScore >= 0.10 {
                chosenStyle = .anime
                outputTags.append(WallpaperTagEntry(name: "插画艺术", source: .vision))
            } else if colorEntropyLow {
                chosenStyle = .minimalist
                outputTags.append(WallpaperTagEntry(name: "极简光影", source: .vision))
            } else {
                chosenStyle = .other
            }
        }

        // 按得分高低补充命中的语义中文标签
        let sortedGroups = groupBestScore.values.sorted { $0.score > $1.score }
        var seen = Set(outputTags.map(\.name))
        for item in sortedGroups where item.score >= 0.16 && !item.tag.isEmpty {
            if outputTags.count >= 5 { break }
            // 若已明确判定为动物或角色主体，避免把弱背景书架/室内空间打成误导性的“建筑美学”
            if (chosenStyle == .floraFauna || chosenStyle == .anime || chosenStyle == .portraitArt) &&
               item.category == .architecture && item.score < 0.55 {
                continue
            }
            if !seen.contains(item.tag) {
                seen.insert(item.tag)
                outputTags.append(WallpaperTagEntry(name: item.tag, source: .vision))
            }
        }

        appendBrightnessMoodTag(brightness: brightness, into: &outputTags)
        return (chosenStyle, Array(outputTags.prefix(7)))
    }

    /// 当异步拉取到 Pixiv / Wallhaven / Konachan 原站标签后，轻量校准既有分类（无需重跑图像解码）
    public static func recalibrateStyleWithUpdatedTags(
        currentStyle: WallpaperStyleCategory,
        existingTags: [WallpaperTagEntry],
        sourcePlatform: WallpaperSourcePlatform
    ) -> WallpaperStyleCategory {
        let nonVisionTagNames = existingTags
            .filter { $0.source == .web || $0.source == .manual || $0.source == .folder || $0.source == .character || $0.source == .copyright }
            .map(\.name)
        guard !nonVisionTagNames.isEmpty else { return currentStyle }

        let sig = AnimeTagKnowledgeBase.evaluateExternalTagSignals(nonVisionTagNames, sourcePlatform: sourcePlatform)

        // 1. 原站标签明确指出无人纯背景/纯风景：从「动漫插画/人物肖像/其他」精准分流至对应场景分类
        if sig.hasExplicitNoHumans {
            let sceneOnly = sig.categoryScores.filter { $0.key != .anime && $0.key != .portraitArt }
            if let bestScene = sceneOnly.max(by: { $0.value < $1.value }), bestScene.value >= 0.50 {
                return bestScene.key
            }
            if currentStyle == .anime || currentStyle == .portraitArt || currentStyle == .other {
                return .nature
            }
        }

        // 2. 原站标签明确包含角色名或美少女标签，且未标无人背景：纠正此前因书架/教室误判为建筑或自然的条目
        if (!sig.detectedCharacters.isEmpty || sig.hasExplicitCharacterOrGirl) && !sig.hasExplicitNoHumans {
            if currentStyle == .architecture || currentStyle == .nature || currentStyle == .minimalist || currentStyle == .other {
                return sig.hasExplicitPhotoReal ? .portraitArt : .anime
            }
        }

        // 3. 当前处于兜底分类（.other）或高分场景标签明确胜出时校准
        if let best = sig.categoryScores.max(by: { $0.value < $1.value }),
           (currentStyle == .other && best.value >= 0.55) || best.value >= 1.35 {
            return best.key
        }

        return currentStyle
    }

    // MARK: - 严格 R-18（暴露性器官）判定引擎（泳装、内衣及常规大尺度擦边均保留为 safe）

    /// 明确指向性器官暴露或露骨性行为的 Booru / 英文解剖标签集合（排除泳衣、内衣、乳沟、背影裸露及普通擦边）
    public static let strictGenitalAndSexActTokens: Set<String> = [
        "pussy", "spread_pussy", "clitoris", "clitoral_hood", "labia", "pussy_juice",
        "female_ejaculation", "penis", "erection", "testicles", "glans", "foreskin",
        "ejaculation", "cum_in_pussy", "cum_in_mouth", "cum_in_ass", "bukkake",
        "sex", "vaginal", "vaginal_insertion", "vaginal_object_insertion",
        "anal", "anal_insertion", "anal_object_insertion", "spread_anus", "anus_focus",
        "fellatio", "irrumatio", "cunnilingus", "paizuri", "handjob", "footjob",
        "masturbation", "female_masturbation", "male_masturbation",
        "tentacle_sex", "group_sex", "threesome", "orgy", "futanari"
    ]

    /// 日系 R-18 法定生殖器打码特征标签（不包含 convenient_censoring / steam_censor 等全年龄遮挡擦边）
    private static let genitalCensorTokens: [String] = [
        "mosaic_censoring", "bar_censoring", "censored", "censorship",
        "pointillism_censoring", "blank_censor", "novelty_censoring", "heart_censor"
    ]

    /// 显式解剖露点中文词（任何时候出现均直接认定为暴露性器官）
    private static let explicitChineseAnatomicalTokens: Set<String> = [
        "露阴", "性交", "口交", "中出", "肉棒"
    ]

    /// 宽泛分级标签词（在未运行端侧视觉模型时作为保守信号；若已运行校准视觉模型且画面无任何性器官暴露，以实际画面为准）
    private static let broadR18LabelMarkers: Set<String> = [
        "r-18", "r18", "r-18g", "r18g"
    ]

    /// 判断是否包含明确的性器官解剖标签或本地专属 R-18 目录路径（硬直判信号）
    public static func containsHardAnatomicalOrFolderR18Signal(
        tags: [String],
        filePath: String? = nil
    ) -> Bool {
        var normalizedSet = Set<String>()
        for raw in tags {
            let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !clean.isEmpty else { continue }
            let snake = clean.replacingOccurrences(of: " ", with: "_")
            if explicitChineseAnatomicalTokens.contains(clean) || explicitChineseAnatomicalTokens.contains(snake) {
                return true
            }
            if strictGenitalAndSexActTokens.contains(clean) || strictGenitalAndSexActTokens.contains(snake) {
                return true
            }
            normalizedSet.insert(snake)
        }
        let hasHardCensor = genitalCensorTokens.contains { normalizedSet.contains($0) }
        if hasHardCensor && !normalizedSet.isDisjoint(with: ["nude", "bottomless", "no_panties", "uncensored", "spread_legs"]) {
            let hasSwimOrUnderwear = !normalizedSet.isDisjoint(with: [
                "swimsuit", "bikini", "micro_bikini", "school_swimsuit", "one-piece_swimsuit",
                "panties", "underwear", "lingerie"
            ])
            if !hasSwimOrUnderwear {
                return true
            }
        }
        if let path = filePath, !path.isEmpty {
            let url = URL(fileURLWithPath: path)
            let parentComponents = url.deletingLastPathComponent().pathComponents
            for comp in parentComponents.suffix(4) {
                if matchesStandaloneR18Marker(in: comp) {
                    return true
                }
            }
        }
        return false
    }

    /// 判断一组 Booru / 原站标签是否明确包含性器官暴露、露骨性交、生殖器打码或 R-18 标记
    public static func containsStrictGenitalOrSexBooruTokens(_ rawTags: [String]) -> Bool {
        if containsHardAnatomicalOrFolderR18Signal(tags: rawTags, filePath: nil) {
            return true
        }
        for raw in rawTags {
            let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let snake = clean.replacingOccurrences(of: " ", with: "_")
            if broadR18LabelMarkers.contains(clean) || broadR18LabelMarkers.contains(snake) {
                return true
            }
        }
        return false
    }

    /// 检查已有标签或本地目录层级中是否存在 R-18 / 性器官暴露标记（含宽泛 R-18 标签，供未运行 AI 视觉推理前保守初判）
    public static func containsExplicitR18TagOrFolderSignal(
        tags: [String],
        filePath: String? = nil
    ) -> Bool {
        if containsHardAnatomicalOrFolderR18Signal(tags: tags, filePath: filePath) {
            return true
        }
        for raw in tags {
            if matchesStandaloneR18Marker(in: raw) {
                return true
            }
        }
        return false
    }

    private static func matchesStandaloneR18Marker(in text: String) -> Bool {
        let lower = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return false }
        if broadR18LabelMarkers.contains(lower) || explicitChineseAnatomicalTokens.contains(lower) {
            return true
        }
        // 仅当 R-18 / R18 作为独立词边界出现（例如 "[R-18]"、"R18精选"、"同人_R-18"）而非英文字母数字粘连型号（如 "ar18"、"ddr1800"）时命中
        let pattern = #"(?:^|[^a-z0-9])r-?18g?(?:$|[^a-z0-9])"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else {
            return false
        }
        return regex.firstMatch(in: lower, range: NSRange(lower.startIndex..., in: lower)) != nil
    }

    /// 融合端侧 AI（Camie-Tagger-v2 / WD-SwinV2）解剖标签、分级概率与目录/标签信号，严格判定是否属于暴露性器官的 R-18 壁纸
    public static func evaluateStrictR18ContentRating(
        wdPrediction: WDTaggerPrediction?,
        hintTags: [String] = [],
        filePath: String? = nil
    ) -> WallpaperContentRating? {
        // 1. 本地专属 R-18 文件夹或明确解剖性器官标签（如 pussy / penis / sex）：直接一票认定为 .r18
        if containsHardAnatomicalOrFolderR18Signal(tags: hintTags, filePath: filePath) {
            return .r18
        }

        let hasBroadR18Tag = hintTags.contains { matchesStandaloneR18Marker(in: $0) }

        guard let wd = wdPrediction else {
            // 未运行端侧视觉引擎时，若原站标签含 R-18 则保守采信；否则留空待后续视觉补检
            return hasBroadR18Tag ? .r18 : nil
        }

        let g = wd.generalScores
        let generalProb = wd.ratingScores["general"] ?? wd.ratingScores["rating_general"] ?? 0
        let sensitiveProb = wd.ratingScores["sensitive"] ?? wd.ratingScores["rating_sensitive"] ?? 0
        let questionableProb = wd.ratingScores["questionable"] ?? wd.ratingScores["rating_questionable"] ?? 0
        let explicitProb = wd.ratingScores["explicit"] ?? wd.ratingScores["rating_explicit"] ?? 0

        // 核心性器官解剖暴露标签（剔除易受雨滴水花误触发的 female_ejaculation 与 pussy_juice 单点直判）
        let coreGenitalKeys = [
            "pussy", "spread_pussy", "clitoris", "clitoral_hood", "labia",
            "penis", "erection", "testicles", "glans", "foreskin",
            "spread_anus", "anus_focus"
        ]
        let maxCoreGenitalProb = coreGenitalKeys.compactMap { g[$0] }.max() ?? 0

        // 核心露骨性交与插入行为标签
        let coreSexActKeys = [
            "sex", "vaginal", "vaginal_insertion", "vaginal_object_insertion",
            "anal_insertion", "anal_object_insertion",
            "fellatio", "irrumatio", "cunnilingus", "paizuri",
            "cum_in_pussy", "cum_in_mouth", "cum_in_ass", "bukkake",
            "tentacle_sex", "group_sex", "orgy"
        ]
        let maxCoreSexActProb = coreSexActKeys.compactMap { g[$0] }.max() ?? 0

        let secondarySexActKeys = [
            "anal", "handjob", "footjob", "masturbation",
            "female_masturbation", "male_masturbation",
            "threesome", "futanari", "female_ejaculation"
        ]
        let maxSecondarySexActProb = secondarySexActKeys.compactMap { g[$0] }.max() ?? 0
        let maxSexToyProb = ["dildo", "vibrator", "sex_toy"].compactMap { g[$0] }.max() ?? 0

        // 泳装与内衣遮挡保护信号（确保比基尼、死库水、微泳装、内衣等大尺度擦边绝不误判为 R-18）
        let swimwearOrUnderwearProb = [
            "swimsuit", "bikini", "micro_bikini", "school_swimsuit", "one-piece_swimsuit",
            "slingshot_swimsuit", "competition_swimsuit", "panties", "underwear", "lingerie"
        ].compactMap { g[$0] }.max() ?? 0

        let maxCensorProb = genitalCensorTokens.compactMap { g[$0] }.max() ?? 0
        let convenientCoverProb = max(g["convenient_censoring"] ?? 0, g["steam_censor"] ?? 0)
        let uncensoredProb = g["uncensored"] ?? 0
        let bottomlessProb = g["bottomless"] ?? 0
        let noPantiesProb = g["no_panties"] ?? 0
        let nudeProb = g["nude"] ?? 0

        // 分支 A：Camie-Tagger-v2（Asymmetric Loss 未校准分布）专属防底噪判定准则
        if wd.isAsymmetricUncalibratedModel {
            let extSig = AnimeTagKnowledgeBase.evaluateExternalTagSignals(hintTags, sourcePlatform: .local)
            if extSig.hasExplicitNoHumans || (g["no_humans"] ?? 0) >= 0.45 {
                return .safe
            }
            // 在 Camie-v2 下，真实露点图的 rating_general 极低（通常 <= 0.15）；无人 3D 教室/风景/纯黑几何图的 OOD 先验坍缩则表现为 rating_general >= 0.25
            if generalProb >= 0.25 || (generalProb >= explicitProb && generalProb >= questionableProb) {
                return .safe
            }
            // 必须存在高置信度人物角色主体（过滤空场景 0.60~0.75 的伪人物底噪）
            let maxPersonProb = [
                "1girl", "1boy", "2girls", "3girls", "multiple_girls",
                "2boys", "multiple_boys", "solo", "futanari"
            ].compactMap { g[$0] }.max() ?? 0
            if maxPersonProb < 0.85 {
                return .safe
            }
            // 拦截单人无扶他/无男性场景下 pussy 与 penis 同时虚高的典型 OOD 平坦噪声
            let hasMaleOrFuta = ((g["1boy"] ?? 0) >= 0.72) || ((g["2boys"] ?? 0) >= 0.72) ||
                ((g["multiple_boys"] ?? 0) >= 0.72) || ((g["futanari"] ?? 0) >= 0.65)
            if (g["pussy"] ?? 0) >= 0.30 && (g["penis"] ?? 0) >= 0.30 && !hasMaleOrFuta {
                return .safe
            }

            if maxCoreGenitalProb >= 0.58 &&
               (explicitProb >= 0.36 || (questionableProb >= 0.80 && uncensoredProb >= 0.45)) {
                return .r18
            }
            if maxCoreSexActProb >= 0.60 && explicitProb >= 0.48 {
                return .r18
            }
            if maxSecondarySexActProb >= 0.68 && explicitProb >= 0.56 {
                return .r18
            }
            if maxSexToyProb >= 0.65 && explicitProb >= 0.52 {
                return .r18
            }
            if maxCensorProb >= 0.62 &&
               explicitProb >= 0.68 &&
               convenientCoverProb < 0.45 &&
               swimwearOrUnderwearProb < 0.32 &&
               (maxCoreGenitalProb >= 0.35 || maxCoreSexActProb >= 0.35 || bottomlessProb >= 0.55 || noPantiesProb >= 0.60) {
                return .r18
            }
            return .safe
        }

        // 分支 B：WD-SwinV2-v3（标准 Binary Cross-Entropy 严格概率校准模型）判定准则
        if (generalProb + sensitiveProb) >= 0.72 && explicitProb < 0.25 {
            return .safe
        }

        // 1. 直接性器官解剖暴露
        if maxCoreGenitalProb >= 0.40 && (explicitProb >= 0.18 || questionableProb >= 0.45 || (generalProb == 0 && sensitiveProb == 0 && questionableProb == 0 && explicitProb == 0)) {
            return .r18
        }
        if (g["anus"] ?? 0) >= 0.52 && explicitProb >= 0.42 {
            return .r18
        }

        // 2. 露骨性交与插入行为
        if (maxCoreSexActProb >= 0.40 && explicitProb >= 0.24) ||
           (maxCoreSexActProb >= 0.52 && (explicitProb + questionableProb) >= 0.65) ||
           (maxCoreSexActProb >= 0.42 && generalProb == 0 && sensitiveProb == 0 && questionableProb == 0 && explicitProb == 0) {
            return .r18
        }
        if maxSecondarySexActProb >= 0.48 && explicitProb >= 0.45 {
            return .r18
        }
        if maxSexToyProb >= 0.48 && explicitProb >= 0.38 {
            return .r18
        }

        // 3. 日系法定马赛克 / 黑条生殖器打码联合识别
        if maxCensorProb >= 0.45 &&
           explicitProb >= 0.55 &&
           convenientCoverProb < 0.45 &&
           swimwearOrUnderwearProb < 0.24 &&
           (maxCoreGenitalProb >= 0.14 ||
            maxCoreSexActProb >= 0.14 ||
            bottomlessProb >= 0.30 ||
            noPantiesProb >= 0.36 ||
            nudeProb >= 0.42) {
            return .r18
        }

        // 4. 极高 Explicit 成人级 + 无码下体裸露兜底（排除背影/遮胸等无性器官暴露的艺术裸背）
        if explicitProb >= 0.76 && swimwearOrUnderwearProb < 0.20 {
            if uncensoredProb >= 0.34 ||
               (bottomlessProb >= 0.48 && (g["spread_legs"] ?? 0.0) >= 0.28) ||
               (maxCoreGenitalProb >= 0.22 && nudeProb >= 0.50) {
                return .r18
            }
        }

        // 5. 若原站画师打了宽泛 "R-18" 标签，但校准视觉模型实测画面既无性器官解剖特征也无打码/Explicit 成人特征（例如浴衣乳沟、体操服内裤、温泉背面擦边），尊重「仅暴露性器官算 R-18」原则保留为 .safe；若视觉存在中度以上 Explicit/打码特征则联合采信为 .r18
        if hasBroadR18Tag {
            if explicitProb >= 0.22 || maxCoreGenitalProb >= 0.16 || maxCoreSexActProb >= 0.18 || (maxCensorProb >= 0.32 && swimwearOrUnderwearProb < 0.25 && convenientCoverProb < 0.40) {
                return .r18
            }
        }

        return .safe
    }

    private static func extractNativeAnimalSummary(from signals: NativeVisionSignals) -> (score: Double, tag: String?) {
        var bestScore = signals.recognizedAnimalConfidence
        var bestTag = signals.recognizedAnimalTag

        var merged = signals.rawConfidences
        for (k, v) in signals.attentionConfidences {
            merged[k] = max(merged[k] ?? 0, min(1.0, v * 1.2))
        }
        for (id, conf) in merged {
            if let m = mapNativeVisionIdentifier(id), m.isAnimal, conf * m.weight > bestScore {
                bestScore = conf * m.weight
                bestTag = m.chineseTag
            }
        }
        return (bestScore, bestTag)
    }

    private static func appendBrightnessMoodTag(
        brightness: BrightnessLevel,
        into tags: inout [WallpaperTagEntry]
    ) {
        let mood: String? = (brightness == .dark) ? "暗色护眼" : (brightness == .light ? "明亮清爽" : nil)
        if let mood = mood, !tags.contains(where: { $0.name == mood }) {
            tags.append(WallpaperTagEntry(name: mood, source: .vision))
        }
    }

    // MARK: - Apple Vision 1,303 词表零碰撞精确语义映射器（按完整 ID 与下划线分词 Token 匹配）

    private static let excludedNoiseIdentifiers: Set<String> = [
        "hotdog", "mustard", "starfruit", "starfish", "eggplant", "cauliflower", "watermelon",
        "seafood", "seabass", "seasonings", "toilet_seat", "car_seat", "seat", "shopping_cart",
        "cart", "carton", "go_kart", "artichoke", "martini", "martial_arts", "arthropods",
        "computer_tower", "computer_keyboard", "computer_mouse", "computer_monitor",
        "consumer_electronics", "sandcastle", "birdhouse", "stuffed_animals", "rollercoaster",
        "watering_can", "skydiving", "snowmobile", "snowboard", "snowboarding", "snowshoe",
        "snowman", "snowball", "flipchart", "chart", "dartboard", "waterpolo", "watersport",
        "watercraft", "bedding", "housewares", "bedroom", "bathroom", "bathroom_room",
        "bathroom_faucet", "kitchen_room", "dining_room", "living_room", "interior_room",
        "pillow", "bed", "furniture", "textile", "material", "tool", "conveyance", "portal"
    ]

    private static let dogTokens: Set<String> = [
        "dog", "dogs", "canine", "puppy", "husky", "bulldog", "sheepdog", "bernese_mountain",
        "pug", "retriever", "terrier", "poodle", "chihuahua", "corgi", "beagle", "dachshund",
        "rottweiler", "dalmatian", "greyhound", "hound", "shiba"
    ]

    private static let catTokens: Set<String> = [
        "cat", "cats", "feline", "kitten", "adult_cat", "bobcat", "lynx"
    ]

    private static let otherAnimalTokens: Set<String> = [
        "animal", "animals", "mammal", "wildlife", "fox", "wolf", "rabbit", "bunny", "hare",
        "deer", "horse", "pony", "bear", "polar_bear", "panda", "tiger", "lion", "leopard",
        "cheetah", "jaguar", "squirrel", "hamster", "raccoon", "otter", "koala", "kangaroo",
        "elephant", "giraffe", "zebra", "whale", "dolphin", "seal", "sealion", "prairie_dog"
    ]

    private static let birdAndAquaTokens: Set<String> = [
        "bird", "birds", "owl", "eagle", "hawk", "falcon", "swan", "dove", "pigeon", "parrot",
        "peacock", "penguin", "flamingo", "hummingbird", "duck", "goose", "butterfly",
        "jellyfish", "seahorse", "goldfish", "koi", "coral"
    ]

    private static let flowerTokens: Set<String> = [
        "flower", "flowers", "blossom", "flower_arrangement", "rose", "sunflower", "tulip",
        "orchid", "lily", "lotus", "daisy", "cherry_blossom", "cornflower", "petunia",
        "hibiscus", "dandelion", "flora"
    ]

    private static let forestPlantTokens: Set<String> = [
        "forest", "woods", "jungle", "bamboo", "tree", "maple_tree", "oak_tree", "palm_tree",
        "pine_tree", "eucalyptus_tree", "christmas_tree", "plant", "decorative_plant",
        "foliage", "leaf", "leaves", "fern", "moss"
    ]

    private static let nightSkyTokens: Set<String> = [
        "night_sky", "aurora", "galaxy", "milky_way", "astronomy", "constellation", "nebula",
        "cosmos", "moon", "full_moon", "crescent_moon", "eclipse", "starry", "fireworks"
    ]

    private static let urbanStreetTokens: Set<String> = [
        "cityscape", "city", "skyscraper", "skyline", "downtown", "metropolis", "urban",
        "street", "alley", "avenue", "town"
    ]

    private static let architectureTokens: Set<String> = [
        "architecture", "building", "apartment", "castle", "palace", "cathedral", "church",
        "temple", "shrine", "mosque", "pagoda", "monastery", "tower", "belltower",
        "clock_tower", "lighthouse", "bridge", "viaduct", "aqueduct", "monument", "ruins",
        "courtyard", "train_station"
    ]

    private static let publicInteriorTokens: Set<String> = [
        "library", "classroom", "cafe", "museum"
    ]

    private static let mountainTokens: Set<String> = [
        "mountain", "mountains", "mountain_range", "alp", "peak", "cliff", "canyon",
        "valley", "glacier", "volcano", "waterfall"
    ]

    private static let waterOceanTokens: Set<String> = [
        "ocean", "sea", "beach", "coast", "coastline", "shore", "island", "lagoon", "reef",
        "lake", "river", "stream", "creek", "pond", "water_body", "waterways", "underwater",
        "water"
    ]

    private static let sunsetTokens: Set<String> = [
        "sunset_sunrise", "sunset", "sunrise", "dusk", "dawn", "twilight", "horizon"
    ]

    private static let natureSkyTokens: Set<String> = [
        "landscape", "scenery", "blue_sky", "sky", "cloud", "cloudy", "clouds", "rainbow",
        "desert", "dune", "meadow", "grassland", "prairie", "field", "countryside", "snow",
        "iceberg"
    ]

    private static let sciFiTokens: Set<String> = [
        "cyberpunk", "robot", "robotics", "spacecraft", "spaceship", "rocket", "astronaut",
        "satellite", "space_station", "neon", "futuristic", "laser"
    ]

    private static let illustration2DTokens: Set<String> = [
        "illustrations", "illustration", "anime", "cartoon", "comic", "manga", "drawing",
        "sketch", "painting", "watercolor", "art"
    ]

    private static let personTokens: Set<String> = [
        "people", "person", "adult", "woman", "man", "girl", "boy", "child", "teen",
        "baby", "portrait", "selfie"
    ]

    private static let minimalistTokens: Set<String> = [
        "pattern", "geometric", "minimal", "minimalism", "abstract", "symmetry"
    ]

    public static func mapNativeVisionIdentifier(_ rawId: String) -> NativeVisionMapping? {
        let id = rawId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !id.isEmpty, !excludedNoiseIdentifiers.contains(id) else {
            return nil
        }

        let tokens = Set(id.split(separator: "_").map(String.init))
        func matches(_ set: Set<String>) -> Bool {
            set.contains(id) || !tokens.isDisjoint(with: set)
        }

        // 1. 动物优先匹配（确保 bernese_mountain / husky 命中汪星人而非山川或天空）
        if matches(dogTokens) {
            return NativeVisionMapping(category: .floraFauna, chineseTag: "汪星人", semanticGroup: "animal_dog", weight: 1.25, isAnimal: true, isPerson: false, is2DMedium: false)
        }
        if matches(catTokens) {
            return NativeVisionMapping(category: .floraFauna, chineseTag: "喵星人", semanticGroup: "animal_cat", weight: 1.20, isAnimal: true, isPerson: false, is2DMedium: false)
        }
        if matches(birdAndAquaTokens) {
            return NativeVisionMapping(category: .floraFauna, chineseTag: "飞鸟生灵", semanticGroup: "animal_bird_aqua", weight: 1.15, isAnimal: true, isPerson: false, is2DMedium: false)
        }
        if matches(otherAnimalTokens) {
            return NativeVisionMapping(category: .floraFauna, chineseTag: "萌宠生灵", semanticGroup: "animal_general", weight: 1.15, isAnimal: true, isPerson: false, is2DMedium: false)
        }

        // 2. 城市建筑与街景（必须在 sky 之前检查 skyscraper / skyline，彻底避免被 sky 截胡）
        if matches(urbanStreetTokens) {
            return NativeVisionMapping(category: .architecture, chineseTag: "城市街景", semanticGroup: "arch_urban", weight: 1.15, isAnimal: false, isPerson: false, is2DMedium: false)
        }
        if matches(architectureTokens) {
            return NativeVisionMapping(category: .architecture, chineseTag: "建筑美学", semanticGroup: "arch_landmark", weight: 1.10, isAnimal: false, isPerson: false, is2DMedium: false)
        }
        if matches(publicInteriorTokens) {
            return NativeVisionMapping(category: .architecture, chineseTag: id == "classroom" ? "校园教室" : "人文空间", semanticGroup: "arch_public_interior", weight: 0.72, isAnimal: false, isPerson: false, is2DMedium: false)
        }

        // 3. 星空夜景（必须在 sky 之前检查 night_sky）
        if matches(nightSkyTokens) {
            return NativeVisionMapping(category: .nightSky, chineseTag: "星空夜景", semanticGroup: "night_sky", weight: 1.30, isAnimal: false, isPerson: false, is2DMedium: false)
        }

        // 4. 科幻赛博
        if matches(sciFiTokens) {
            return NativeVisionMapping(category: .sciFi, chineseTag: "科幻霓虹", semanticGroup: "sci_fi", weight: 1.25, isAnimal: false, isPerson: false, is2DMedium: false)
        }

        // 5. 自然风景与花草森林
        if matches(sunsetTokens) {
            return NativeVisionMapping(category: .nature, chineseTag: "日落晚霞", semanticGroup: "nature_sunset", weight: 1.15, isAnimal: false, isPerson: false, is2DMedium: false)
        }
        if matches(mountainTokens) {
            return NativeVisionMapping(category: .nature, chineseTag: "山川奇景", semanticGroup: "nature_mountain", weight: 1.15, isAnimal: false, isPerson: false, is2DMedium: false)
        }
        if matches(waterOceanTokens) {
            return NativeVisionMapping(category: .nature, chineseTag: "海洋湖泊", semanticGroup: "nature_water", weight: 1.10, isAnimal: false, isPerson: false, is2DMedium: false)
        }
        if matches(flowerTokens) {
            return NativeVisionMapping(category: .floraFauna, chineseTag: "花卉植物", semanticGroup: "flora_flower", weight: 1.05, isAnimal: false, isPerson: false, is2DMedium: false)
        }
        if matches(forestPlantTokens) {
            return NativeVisionMapping(category: .floraFauna, chineseTag: "森林绿植", semanticGroup: "flora_forest", weight: 1.00, isAnimal: false, isPerson: false, is2DMedium: false)
        }
        if matches(natureSkyTokens) {
            return NativeVisionMapping(category: .nature, chineseTag: "自然风光", semanticGroup: "nature_sky", weight: 0.90, isAnimal: false, isPerson: false, is2DMedium: false)
        }
        if id == "outdoor" {
            return NativeVisionMapping(category: .nature, chineseTag: "", semanticGroup: "nature_outdoor_hint", weight: 0.25, isAnimal: false, isPerson: false, is2DMedium: false)
        }

        // 6. 2D 艺术插画媒介与人物检测
        if matches(illustration2DTokens) {
            let weight = (id == "art") ? 0.65 : 1.15
            return NativeVisionMapping(category: .anime, chineseTag: "插画艺术", semanticGroup: "anime_medium", weight: weight, isAnimal: false, isPerson: false, is2DMedium: true)
        }
        if matches(personTokens) {
            return NativeVisionMapping(category: .portraitArt, chineseTag: "人物写真", semanticGroup: "person_subject", weight: 1.05, isAnimal: false, isPerson: true, is2DMedium: false)
        }

        // 7. 极简几何
        if matches(minimalistTokens) {
            return NativeVisionMapping(category: .minimalist, chineseTag: "几何纹理", semanticGroup: "minimal_geo", weight: 1.00, isAnimal: false, isPerson: false, is2DMedium: false)
        }

        return nil
    }
}
