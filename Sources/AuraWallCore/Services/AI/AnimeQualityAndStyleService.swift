import Foundation
import CoreGraphics
import ImageIO
import CryptoKit
import Accelerate
import CONNXRuntimeBridge

// MARK: - 二次元人脸检测框与单图端侧画功美学、抠脸神态专审、256 维纯画风特征记录

public struct DetectedAnimeFaceBox: Codable, Equatable, Sendable {
    public let minX: Double
    public let minY: Double
    public let maxX: Double
    public let maxY: Double
    public let confidence: Float

    public init(minX: Double, minY: Double, maxX: Double, maxY: Double, confidence: Float) {
        self.minX = minX
        self.minY = minY
        self.maxX = max(minX + 1.0, maxX)
        self.maxY = max(minY + 1.0, maxY)
        self.confidence = confidence
    }

    public var width: Double { maxX - minX }
    public var height: Double { maxY - minY }
    public var area: Double { width * height }
    public var centerX: Double { (minX + maxX) * 0.5 }
    public var centerY: Double { (minY + maxY) * 0.5 }
}

public struct VisualQualityAndStyleRecord: Codable, Equatable, Sendable {
    /// 归一化综合画功与美学完成度得分 (0.0 ... 1.0；由 CaFormer-S36 七档分类加权期望 fullTierScore / 6.0 映射)
    public let aestheticScore: Float
    /// 是否由专精 CaFormer-S36 七档美学分类模型 (`deepghs/anime_aesthetic`) 推理产出
    public let hasDedicatedAestheticModel: Bool
    /// CaFormer-S36 全图七档加权连续分 (0.0 ... 6.0；masterpiece=6, best=5, great=4, good=3, normal=2, low=1, worst=0)
    public let fullTierScore: Float
    /// 检出二次元人脸时，前 2 张主脸以 1.35x 头肩半径抠图放大复审后的最低神态画功档位分 (0.0 ... 6.0；无人脸时为 nil)
    public let minFaceTierScore: Float?
    /// 画面中检出的二次元人脸数量
    public let detectedFaceCount: Int
    /// 全图或主脸落入 low + worst 劣质崩坏档位的最大概率和 (0.0 ... 1.0)
    public let worstLowProbability: Float
    /// 是否已完成二次元人脸检测与抠脸放大神态专审（用于缓存自动升级）
    public let hasFaceAuditCompleted: Bool
    /// 简陋纯白/纯灰单调背景单人立绘或草稿风险 (0.0 ... 1.0)
    public let amateurOrStandeeRisk: Float
    /// 极端畸形夸张身体比例（超巨乳/巨臀/人体结构崩坏）视觉风险 (0.0 ... 1.0)
    public let extremeProportionRisk: Float
    /// Kaloscope 3.0 (DINOv3) 输出的 256 维 L2-归一化内容解耦纯画风嵌入向量
    public let styleVector256: [Float]?
    /// Camie-Tagger-v2 派生的 Top-20 画师流派稀疏风格权重（当 Kaloscope 尚未安装时提供零等待纯画风匹配保底）
    public let sparseArtistStyle: [Int: Float]?
    public let updatedAt: Date

    public init(
        aestheticScore: Float,
        hasDedicatedAestheticModel: Bool,
        amateurOrStandeeRisk: Float,
        extremeProportionRisk: Float,
        styleVector256: [Float]? = nil,
        sparseArtistStyle: [Int: Float]? = nil,
        fullTierScore: Float? = nil,
        minFaceTierScore: Float? = nil,
        detectedFaceCount: Int = 0,
        worstLowProbability: Float = 0.0,
        hasFaceAuditCompleted: Bool = false,
        updatedAt: Date = Date()
    ) {
        let clampedAes = max(0.0, min(1.0, aestheticScore))
        self.aestheticScore = clampedAes
        self.hasDedicatedAestheticModel = hasDedicatedAestheticModel
        self.fullTierScore = max(0.0, min(6.0, fullTierScore ?? (clampedAes * 6.0)))
        self.minFaceTierScore = minFaceTierScore.map { max(0.0, min(6.0, $0)) }
        self.detectedFaceCount = max(0, detectedFaceCount)
        self.worstLowProbability = max(0.0, min(1.0, worstLowProbability))
        self.hasFaceAuditCompleted = hasFaceAuditCompleted
        self.amateurOrStandeeRisk = max(0.0, min(1.0, amateurOrStandeeRisk))
        self.extremeProportionRisk = max(0.0, min(1.0, extremeProportionRisk))
        self.styleVector256 = styleVector256
        self.sparseArtistStyle = sparseArtistStyle
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case aestheticScore
        case hasDedicatedAestheticModel
        case fullTierScore
        case minFaceTierScore
        case detectedFaceCount
        case worstLowProbability
        case hasFaceAuditCompleted
        case amateurOrStandeeRisk
        case extremeProportionRisk
        case styleVector256
        case sparseArtistStyle
        case updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let aes = try c.decode(Float.self, forKey: .aestheticScore)
        let hasDed = try c.decode(Bool.self, forKey: .hasDedicatedAestheticModel)
        let fullTier = try c.decodeIfPresent(Float.self, forKey: .fullTierScore)
        let minFace = try c.decodeIfPresent(Float.self, forKey: .minFaceTierScore)
        let faceCnt = try c.decodeIfPresent(Int.self, forKey: .detectedFaceCount) ?? 0
        let worstProb = try c.decodeIfPresent(Float.self, forKey: .worstLowProbability) ?? 0.0
        let faceDone = try c.decodeIfPresent(Bool.self, forKey: .hasFaceAuditCompleted) ?? false
        let standee = try c.decode(Float.self, forKey: .amateurOrStandeeRisk)
        let prop = try c.decode(Float.self, forKey: .extremeProportionRisk)
        let vec = try c.decodeIfPresent([Float].self, forKey: .styleVector256)
        let sparse = try c.decodeIfPresent([Int: Float].self, forKey: .sparseArtistStyle)
        let updated = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()

        self.init(
            aestheticScore: aes,
            hasDedicatedAestheticModel: hasDed,
            amateurOrStandeeRisk: standee,
            extremeProportionRisk: prop,
            styleVector256: vec,
            sparseArtistStyle: sparse,
            fullTierScore: fullTier,
            minFaceTierScore: minFace,
            detectedFaceCount: faceCnt,
            worstLowProbability: worstProb,
            hasFaceAuditCompleted: faceDone,
            updatedAt: updated
        )
    }

    /// 综合考量画功低分与草稿/立绘风险后的有效作品工艺水准 (0.0 ... 1.0)
    public var effectiveCraftQuality: Double {
        let core01: Double
        if hasDedicatedAestheticModel, detectedFaceCount > 0, let ft = minFaceTierScore {
            // 若有人物面部，将抠脸神态得分以 55% 权重纳入有效工艺分，彻底防止背景花哨特效掩盖五官崩坏
            core01 = Double(fullTierScore * 0.45 + ft * 0.55) / 6.0
        } else {
            core01 = Double(aestheticScore)
        }
        let penalty = Double(amateurOrStandeeRisk) * (hasDedicatedAestheticModel ? 0.22 : 0.38)
        return max(0.0, min(1.0, core01 - penalty))
    }

    /// 铁血画功与人物抠脸神态双层准入门控（彻底拦截“唐脸”、特效诈骗脸、稚嫩草稿，并对竖屏候选施加更高精品标准）
    public func passesStrictFaceAndCraftGate(
        isPortrait: Bool,
        isAnime: Bool,
        hardFloor01: Double? = nil
    ) -> Bool {
        if isAnime && hasDedicatedAestheticModel {
            let minFullTier: Float = isPortrait ? 3.60 : 3.45
            if fullTierScore < minFullTier {
                return false
            }
            if worstLowProbability > 0.22 {
                return false
            }
            if detectedFaceCount > 0 {
                guard let faceTier = minFaceTierScore else { return false }
                let minFaceTier: Float = isPortrait ? 3.48 : 3.40
                if faceTier < minFaceTier {
                    return false
                }
                // 拦截全图靠高饱和光效拿高分但人物面部崩坏的「特效诈骗图」
                if (fullTierScore - faceTier) > 1.50 {
                    return false
                }
            }
            if let floor = hardFloor01, effectiveCraftQuality < min(0.56, floor) {
                return false
            }
            return true
        }

        let fallbackFloor = hardFloor01 ?? (isAnime ? (isPortrait ? 0.52 : 0.46) : 0.30)
        if !isAnime && hasDedicatedAestheticModel && fullTierScore < 3.10 {
            return false
        }
        return effectiveCraftQuality >= fallbackFloor
    }

    /// 计算注入推荐精排的画功与面部神态质量加减分（奖励神颜精绘，压制 4 人以上拥挤缩脸群像）
    public func faceAwareQualityBonus(isAnime: Bool) -> Double {
        if isAnime && hasDedicatedAestheticModel {
            let coreTier: Double
            if detectedFaceCount > 0, let ft = minFaceTierScore {
                coreTier = Double(fullTierScore) * 0.42 + Double(ft) * 0.58
            } else {
                coreTier = Double(fullTierScore)
            }
            var bonus = (coreTier - 3.45) * 14.5 - Double(amateurOrStandeeRisk) * 10.0
            if detectedFaceCount >= 4 {
                bonus -= 7.0
            }
            return max(-18.0, min(28.0, bonus))
        }
        return (effectiveCraftQuality - 0.48) * 18.0
    }
}

// MARK: - 用户本地收藏图库「自体审美高地锚点」（驱动全模式画功底线门控与纯画风流形对齐）

public struct LocalAestheticAnchorRef: Sendable, Equatable {
    public let fileURL: URL
    public let contentKey: String
    public let isFavorite: Bool
    public let styleCategory: WallpaperStyleCategory
    public let pixelArea: Int
    public let lastUsedTimestamp: TimeInterval

    public init(
        fileURL: URL,
        contentKey: String,
        isFavorite: Bool,
        styleCategory: WallpaperStyleCategory,
        pixelArea: Int,
        lastUsedTimestamp: TimeInterval
    ) {
        self.fileURL = fileURL
        self.contentKey = contentKey
        self.isFavorite = isFavorite
        self.styleCategory = styleCategory
        self.pixelArea = pixelArea
        self.lastUsedTimestamp = lastUsedTimestamp
    }

    public static func makeRefs(from wallpapers: [WallpaperItem], limit: Int = 36) -> [LocalAestheticAnchorRef] {
        let validAnimeAndArt = wallpapers.filter { !$0.isGlobalBlocked && ($0.styleCategory == .anime || $0.isFavorite) }
        let pool = validAnimeAndArt.isEmpty ? wallpapers.filter { !$0.isGlobalBlocked } : validAnimeAndArt
        guard !pool.isEmpty else { return [] }

        let prioritized = pool.sorted { a, b in
            if a.isFavorite != b.isFavorite { return a.isFavorite && !b.isFavorite }
            let tA = a.lastUsedAt?.timeIntervalSince1970 ?? 0
            let tB = b.lastUsedAt?.timeIntervalSince1970 ?? 0
            if abs(tA - tB) > 3600 { return tA > tB }
            return (a.pixelWidth * a.pixelHeight) > (b.pixelWidth * b.pixelHeight)
        }

        return prioritized.prefix(max(4, limit)).map { wp in
            LocalAestheticAnchorRef(
                fileURL: wp.fileURL,
                contentKey: wp.resolvedContentHash ?? wp.fileHash,
                isFavorite: wp.isFavorite,
                styleCategory: wp.styleCategory,
                pixelArea: wp.pixelWidth * wp.pixelHeight,
                lastUsedTimestamp: wp.lastUsedAt?.timeIntervalSince1970 ?? 0
            )
        }
    }
}

public struct PersonalAestheticBaseline: Sendable, Equatable {
    /// 二次元/插画候选的硬性画功准入底线（低于此分数的稚嫩笔触/粗糙图在每日特辑、猜你喜欢、以图寻觅中一律一票否决）
    public let animeCraftHardFloor: Double
    /// 本地图库核心收藏壁纸的画功中位基准分
    public let libraryMedianAesthetic: Double
    /// 从本地收藏壁纸提取的多中心 256 维纯画风原型簇（最多 6 个代表性画风中心，L2 单位向量）
    public let styleCentroids256: [[Float]]
    /// 从本地收藏壁纸提取的 Camie 稀疏画师流派中心（供 Kaloscope 未就绪时保底对齐）
    public let sparseArtistCentroids: [[Int: Float]]
    /// 由 Kaloscope 3.0 (4.4万画师分类头) × 高产知名画师词表从本地收藏代表作推演出的同流派大师名单（驱动全模式名家直连召回）
    public let inferredMasterArtists: [String]
    public let sampledCount: Int

    public init(
        animeCraftHardFloor: Double = 0.50,
        libraryMedianAesthetic: Double = 0.68,
        styleCentroids256: [[Float]] = [],
        sparseArtistCentroids: [[Int: Float]] = [],
        inferredMasterArtists: [String] = [],
        sampledCount: Int = 0
    ) {
        self.animeCraftHardFloor = animeCraftHardFloor
        self.libraryMedianAesthetic = libraryMedianAesthetic
        self.styleCentroids256 = styleCentroids256
        self.sparseArtistCentroids = sparseArtistCentroids
        self.inferredMasterArtists = inferredMasterArtists
        self.sampledCount = sampledCount
    }

    /// 计算候选壁纸与用户本地收藏画风流形的最佳纯画风余弦契合度 (0.0 ... 1.0)
    public func bestStyleAlignment(with record: VisualQualityAndStyleRecord) -> Double? {
        if let vec = record.styleVector256, vec.count == 256, !styleCentroids256.isEmpty {
            var bestCos: Double = -1.0
            for centroid in styleCentroids256 where centroid.count == 256 {
                let cos = AnimeQualityAndStyleService.cosineSimilarity256(vec, centroid)
                if cos > bestCos { bestCos = cos }
            }
            if bestCos > -0.99 {
                return max(0.0, min(1.0, (bestCos + 0.15) / 0.95))
            }
        }
        if let sp = record.sparseArtistStyle, !sp.isEmpty, !sparseArtistCentroids.isEmpty {
            var bestSim: Double = 0.0
            for c in sparseArtistCentroids {
                let sim = AnimeQualityAndStyleService.sparseCosineSimilarity(sp, c)
                if sim > bestSim { bestSim = sim }
            }
            return max(0.0, min(1.0, bestSim))
        }
        return nil
    }
}

// MARK: - 像素级几何构图与笔触层次离线分析指标（0ms 纯位图算法，拦截白底简陋立绘与死板涂鸦）

public struct PixelCraftMetrics: Sendable, Equatable {
    /// 四周背景扇区纯白/纯灰单调立绘风险 (0.0 ... 1.0)
    public let standeeMonotoneRisk: Double
    /// 画面光影微梯度过渡细腻度与色彩层次得分 (0.0 ... 1.0；越高越接近细腻厚涂/丰富场景，越低越偏死板简笔画或脏灰草稿)
    public let pixelRichnessScore: Double
    /// 是否属于极简抽象渐变桌面壁纸（内外均平滑和谐，区分于「四周死白 + 中间站桩立绘」）
    public let isHarmoniousMinimalistWallpaper: Bool

    public init(
        standeeMonotoneRisk: Double,
        pixelRichnessScore: Double,
        isHarmoniousMinimalistWallpaper: Bool
    ) {
        self.standeeMonotoneRisk = max(0.0, min(1.0, standeeMonotoneRisk))
        self.pixelRichnessScore = max(0.0, min(1.0, pixelRichnessScore))
        self.isHarmoniousMinimalistWallpaper = isHarmoniousMinimalistWallpaper
    }
}

// MARK: - 端侧二次元抠脸神态专审 (Face-Detect + CaFormer-S36 七档美学) 与 Kaloscope 3.0 纯画风/名家基因推演核心服务

public actor AnimeQualityAndStyleService {
    public static let shared = AnimeQualityAndStyleService()

    public static let caformerInputDim: Int32 = 384
    public static let faceDetectInputDim: Int32 = 640
    public static let faceDetectAnchorsCount: Int = 8400
    public static let kaloscopeInputDim: Int32 = 512
    public static let kaloscopeArtistCount: Int = 44_129
    public static let styleEmbeddingDim: Int = 256
    public static let estimatedTotalMB: Double = 316.1

    // 微软官方 ONNX Runtime v1.32.0 macOS arm64 签名动态库（优先零拷贝共享 CamieV2 已安装的 dylib）
    private static let ortReleaseArchiveURL = "https://github.com/microsoft/onnxruntime/releases/download/v1.32.0/onnxruntime-osx-arm64-1.32.0.tgz"
    private static let ortReleaseSHA256 = "8ddca23f532b9d4fbb279ba9b08dab6c0ac94fdc9aec2eb44a1db7049216c043"
    private static let ortArchiveApproxBytes: Int64 = 38_721_388

    // 1. deepghs/anime_aesthetic (CaFormer-S36 384px 七档美学分类模型：masterpiece..worst，142.7 MB)
    private static let caformerLocalFilename = "dghs-caformer-s36.onnx"
    private static let caformerRemoteURLs: [String] = [
        "https://huggingface.co/deepghs/anime_aesthetic/resolve/main/caformer_s36_v0_ls0.2/model.onnx",
        "https://hf-mirror.com/deepghs/anime_aesthetic/resolve/main/caformer_s36_v0_ls0.2/model.onnx"
    ]
    private static let caformerSHA256 = "40a3605d20ec71b22799304008d89b9c1f64574c6ea873a8751f7c281b5951ea"
    private static let caformerApproxBytes: Int64 = 149_615_684

    // 2. deepghs/anime_face_detection (YOLOv8 二次元人脸检测模型 v1.4n，640px，11.5 MB)
    private static let faceDetectLocalFilename = "anime-face-detect-v1.4n.onnx"
    private static let faceDetectRemoteURLs: [String] = [
        "https://huggingface.co/deepghs/anime_face_detection/resolve/main/face_detect_v1.4_n/model.onnx",
        "https://hf-mirror.com/deepghs/anime_face_detection/resolve/main/face_detect_v1.4_n/model.onnx"
    ]
    private static let faceDetectSHA256 = "fd860b650a4377046842c3cd80d01b0b408bdfbdb4acee5759630f82c6ef04a9"
    private static let faceDetectApproxBytes: Int64 = 12_102_558

    // 3. Kaloscope 3.0 (DINOv3 ViT-B/16 44,129 画师分类头 + 256-D L2 纯画风嵌入模型，161.2 MB)
    private static let kaloscopeLocalFilename = "kaloscope3-style.onnx"
    private static let kaloscopeRemoteURLs: [String] = [
        "https://huggingface.co/Mooshie/kaloscope-web/resolve/main/kaloscope3_v1_artist_web.onnx",
        "https://hf-mirror.com/Mooshie/kaloscope-web/resolve/main/kaloscope3_v1_artist_web.onnx"
    ]
    private static let kaloscopeSHA256 = "6085bde6d76d241e4ff288efd0d02e3e80d526228d3222d457d9997a79955c85"
    private static let kaloscopeApproxBytes: Int64 = 169_079_820

    // 4. Kaloscope 3.0 44,129 画师标签词表 (0.6 MB)
    private static let kaloscopeLabelsLocalFilename = "kaloscope3-labels.json"
    private static let kaloscopeLabelsRemoteURLs: [String] = [
        "https://huggingface.co/Mooshie/kaloscope-web/resolve/main/labels.json",
        "https://hf-mirror.com/Mooshie/kaloscope-web/resolve/main/labels.json"
    ]
    private static let kaloscopeLabelsSHA256 = "197a6d5ea42d0f72a73d52079864891868e7c1d66ba80bc9b1f45cfcacd71635"
    private static let kaloscopeLabelsApproxBytes: Int64 = 634_396

    private static let imageNetMean: (Float, Float, Float) = (0.485, 0.456, 0.406)
    private static let imageNetStd: (Float, Float, Float) = (0.229, 0.224, 0.225)

    /// 内置核心商业级高产二次元名家保底词表（与 Camie 7,007 高产画师词表求并集，覆盖未装 Camie 环境及特殊大师 ID）
    public static let builtInCuratedMasterArtists: Set<String> = [
        "sheya", "csyday", "zhibuji_loom", "tianqing_mw", "anmi", "loundraw", "miv4t",
        "ask_(askzy)", "wlop", "torino_aqua", "void_0", "swd3e2", "fuzichoco", "morikura_en",
        "mika_pikazo", "rei_(sanbonzakura)", "ciloranko", "dino_(dinoartforame)", "yoneyama_mai",
        "kuroduki_(pieat)", "tidsean", "houkisei", "momoko_(momopoco)", "gomzi", "pottsness",
        "matcha_(matchach)", "rurudo", "chyan", "namie", "ttosom", "hiten_(hitenkei)", "atdan-",
        "dishwasher1910", "neco", "liduke", "kincora", "ohisashiburi", "starshadowmagician",
        "quasarcake", "saberiii", "nixeu", "guweiz", "raikoart", "sakimichan", "rossdraws",
        "maccha_(mochancc)", "kogecha", "lack", "redjuice", "vofan", "kantoku", "huke",
        "ke-ta", "tony_taka", "Tiv", "tiv", "sayori_(neko_works)", "pillo", "yun_216",
        "binggong_asylum", "novelance", "alchemaniac", "infukun", "lm7_(op-center)", "miwabe_sakura",
        "yasumo", "ogipote", "tokkyu", "DSmile", "dsmile", "u35", "mocha_(cotton)", "arsenixc"
    ]

    private struct SendableRunnerHandle: @unchecked Sendable {
        let ptr: OpaquePointer
    }

    // MARK: - 运行时会话与持久化特征缓存状态

    private var caformerRunner: SendableRunnerHandle?
    private var faceDetectRunner: SendableRunnerHandle?
    private var kaloscopeRunner: SendableRunnerHandle?
    private var kaloscopeDualRunner: SendableRunnerHandle?
    private var kaloscopeLabelsCache: [String]?
    private var prolificArtistsCache: Set<String>?
    private var activeInferenceCount: Int = 0
    private var idleUnloadTask: Task<Void, Never>?
    private var activeDownloadTask: Task<Void, Never>?
    private let idleUnloadNanoseconds: UInt64 = 15_000_000_000

    private var statusListeners: [UUID: @Sendable (WDTaggerModelStatus) -> Void] = [:]
    private var currentStatus: WDTaggerModelStatus = .notInstalled
    private var hasTriggeredAutoSilentDownload: Bool = false
    private var activeFaceOnlyDownloadTask: Task<Bool, Never>? = nil

    private var recordCache: [String: VisualQualityAndStyleRecord] = [:]
    private var hasLoadedCacheFromDisk: Bool = false
    private var cachePersistTask: Task<Void, Never>?

    private var cachedBaseline: PersonalAestheticBaseline?
    private var cachedBaselineLibraryFingerprint: String = ""

    private init() {
        if Self.isSuiteInstalledOnDisk {
            let size = Self.directorySizeBytes(at: Self.modelStorageDirectory)
            self.currentStatus = .ready(diskSizeBytes: size, isLoadedInMemory: false)
        } else {
            self.currentStatus = .notInstalled
        }
    }

    // MARK: - 磁盘路径与安装状态探测

    public nonisolated static var modelStorageDirectory: URL {
        let dir = StorageService.shared.appSupportDirectory
            .appendingPathComponent("Models", isDirectory: true)
            .appendingPathComponent("AestheticStyle", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private nonisolated static var localDylibURL: URL {
        modelStorageDirectory.appendingPathComponent("libonnxruntime.dylib")
    }

    /// 优先使用本目录动态库；若不存在则自动共享 CamieV2 已下载校验过的 libonnxruntime.dylib
    private nonisolated static var resolvedDylibURL: URL? {
        let fm = FileManager.default
        if fm.fileExists(atPath: localDylibURL.path) {
            return localDylibURL
        }
        let camieDylib = CamieTaggerService.sharedDylibFileURL
        if fm.fileExists(atPath: camieDylib.path) {
            return camieDylib
        }
        return nil
    }

    private nonisolated static var caformerModelURL: URL {
        modelStorageDirectory.appendingPathComponent(caformerLocalFilename)
    }

    private nonisolated static var faceDetectModelURL: URL {
        modelStorageDirectory.appendingPathComponent(faceDetectLocalFilename)
    }

    private nonisolated static var kaloscopeModelURL: URL {
        modelStorageDirectory.appendingPathComponent(kaloscopeLocalFilename)
    }

    private nonisolated static var kaloscopeLabelsURL: URL {
        modelStorageDirectory.appendingPathComponent(kaloscopeLabelsLocalFilename)
    }

    public nonisolated static var isAestheticModelInstalled: Bool {
        resolvedDylibURL != nil && FileManager.default.fileExists(atPath: caformerModelURL.path)
    }

    public nonisolated static var isFaceDetectModelInstalled: Bool {
        resolvedDylibURL != nil && FileManager.default.fileExists(atPath: faceDetectModelURL.path)
    }

    public nonisolated static var isKaloscopeModelInstalled: Bool {
        resolvedDylibURL != nil && FileManager.default.fileExists(atPath: kaloscopeModelURL.path)
    }

    public nonisolated static var isKaloscopeLabelsInstalled: Bool {
        FileManager.default.fileExists(atPath: kaloscopeLabelsURL.path)
    }

    public nonisolated static var isSuiteInstalledOnDisk: Bool {
        isAestheticModelInstalled && isFaceDetectModelInstalled && isKaloscopeModelInstalled && isKaloscopeLabelsInstalled
    }

    private var cacheFileURL: URL {
        StorageService.shared.recommendationsDirectory.appendingPathComponent("visual_quality_style_cache_v2.json")
    }

    public func status() -> WDTaggerModelStatus {
        refreshReadyDiskStatusIfNeeded()
        return currentStatus
    }

    @discardableResult
    public func addStatusListener(_ listener: @escaping @Sendable (WDTaggerModelStatus) -> Void) -> UUID {
        let id = UUID()
        statusListeners[id] = listener
        refreshReadyDiskStatusIfNeeded()
        listener(currentStatus)
        return id
    }

    public func removeStatusListener(_ id: UUID) {
        statusListeners.removeValue(forKey: id)
    }

    private func updateStatus(_ newStatus: WDTaggerModelStatus) {
        currentStatus = newStatus
        for listener in statusListeners.values {
            listener(newStatus)
        }
    }

    private var hasAnyRunnerLoaded: Bool {
        caformerRunner != nil || faceDetectRunner != nil || kaloscopeRunner != nil || kaloscopeDualRunner != nil
    }

    private func refreshReadyDiskStatusIfNeeded() {
        if case .downloading = currentStatus { return }
        if Self.isSuiteInstalledOnDisk {
            let size = Self.directorySizeBytes(at: Self.modelStorageDirectory)
            currentStatus = .ready(diskSizeBytes: size, isLoadedInMemory: hasAnyRunnerLoaded)
        } else if case .ready = currentStatus {
            destroyLoadedRunnersIfIdle()
            currentStatus = .notInstalled
        }
    }

    /// 首次进入推荐工作台或启动后台特辑时温和触发静默预装（仅正式运行环境调用，不在内存单测中联网下载）
    public func ensureAutoSilentInstallIfNeeded(isInMemoryOnly: Bool) {
        guard !isInMemoryOnly,
              !Self.isSuiteInstalledOnDisk,
              !hasTriggeredAutoSilentDownload else {
            return
        }
        if case .downloading = currentStatus { return }
        hasTriggeredAutoSilentDownload = true
        startDownloadAndInstall()
    }

    /// 轻量独立预装 11.5MB 二次元人脸检测器（供画廊智能视觉焦点定位按需秒级就绪，无需等待 316MB 全套画风模型）
    @discardableResult
    public func ensureFaceDetectorInstalledIfNeeded(isInMemoryOnly: Bool) async -> Bool {
        if Self.isFaceDetectModelInstalled {
            return true
        }
        guard !isInMemoryOnly else {
            return false
        }
        if case .downloading = currentStatus {
            return Self.isFaceDetectModelInstalled
        }
        if let existingTask = activeFaceOnlyDownloadTask {
            return await existingTask.value
        }

        let task = Task<Bool, Never> {
            defer { self.activeFaceOnlyDownloadTask = nil }
            let baseDir = Self.modelStorageDirectory
            let stagingDir = baseDir.appendingPathComponent("staging_face_only", isDirectory: true)
            try? FileManager.default.removeItem(at: stagingDir)
            try? FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: stagingDir) }

            if !FileManager.default.fileExists(atPath: Self.localDylibURL.path),
               FileManager.default.fileExists(atPath: CamieTaggerService.sharedDylibFileURL.path) {
                try? FileManager.default.linkItem(at: CamieTaggerService.sharedDylibFileURL, to: Self.localDylibURL)
                if !FileManager.default.fileExists(atPath: Self.localDylibURL.path) {
                    try? FileManager.default.copyItem(at: CamieTaggerService.sharedDylibFileURL, to: Self.localDylibURL)
                }
            }

            do {
                if Self.resolvedDylibURL == nil {
                    guard let ortURL = URL(string: Self.ortReleaseArchiveURL) else { return false }
                    let archiveURL = stagingDir.appendingPathComponent("ort.tgz")
                    try await QualityModelDownloader.download(from: ortURL, to: archiveURL) { _ in }
                    let actualSHA = try Self.computeSHA256(for: archiveURL)
                    guard actualSHA.lowercased() == Self.ortReleaseSHA256 else { return false }
                    try Self.extractDylibFromArchive(
                        archiveURL: archiveURL,
                        stagingDir: stagingDir,
                        destinationDylibURL: Self.localDylibURL
                    )
                    try? FileManager.default.removeItem(at: archiveURL)
                }

                if !FileManager.default.fileExists(atPath: Self.faceDetectModelURL.path) {
                    let stagedFace = stagingDir.appendingPathComponent(Self.faceDetectLocalFilename)
                    try await self.downloadWithMirrorFallback(
                        urls: Self.faceDetectRemoteURLs,
                        expectedSHA256: Self.faceDetectSHA256,
                        destination: stagedFace
                    ) { _ in }
                    try? FileManager.default.removeItem(at: Self.faceDetectModelURL)
                    try FileManager.default.moveItem(at: stagedFace, to: Self.faceDetectModelURL)
                }

                self.refreshReadyDiskStatusIfNeeded()
                return Self.isFaceDetectModelInstalled
            } catch {
                return Self.isFaceDetectModelInstalled
            }
        }
        activeFaceOnlyDownloadTask = task
        return await task.value
    }

    /// 轻量独立二次元人脸/头部检测通道（仅加载 11.5MB YOLOv8n-AnimeFace 引擎，免加载 CaFormer/Kaloscope 大模型）
    /// 返回原图左上原点像素坐标的人脸框列表（已按「面积 × 置信度」降序排列）
    public func detectAnimeFacesOnly(
        in cgImage: CGImage,
        confThreshold: Float = 0.33
    ) async -> [DetectedAnimeFaceBox] {
        guard let fRunner = ensureFaceDetectRunnerLoaded() else {
            return []
        }

        idleUnloadTask?.cancel()
        activeInferenceCount += 1
        defer {
            activeInferenceCount = max(0, activeInferenceCount - 1)
            if activeInferenceCount == 0 {
                scheduleIdleUnloadTimer()
            }
        }

        let imgW = cgImage.width
        let imgH = cgImage.height
        return await Task.detached(priority: .utility) {
            guard let letterbox = Self.renderFaceDetectLetterbox640(from: cgImage) else {
                return []
            }
            let rawCap = 5 * Self.faceDetectAnchorsCount
            var rawDet = [Float](repeating: 0, count: rawCap)
            var fErr = [CChar](repeating: 0, count: 256)
            let frc = letterbox.tensor.withUnsafeBufferPointer { inBuf -> Int32 in
                rawDet.withUnsafeMutableBufferPointer { outBuf -> Int32 in
                    guard let inBase = inBuf.baseAddress, let outBase = outBuf.baseAddress else { return -1 }
                    return aura_ort_run_square_nchw(
                        fRunner.ptr,
                        Self.faceDetectInputDim,
                        inBase,
                        outBase,
                        rawCap,
                        &fErr,
                        fErr.count
                    )
                }
            }
            guard frc == 0 else { return [] }
            return Self.decodeAndNMSAnimeFaces(
                rawOutput: rawDet,
                anchorsCount: Self.faceDetectAnchorsCount,
                scale: letterbox.scale,
                padX: letterbox.padX,
                padY: letterbox.padY,
                imageWidth: imgW,
                imageHeight: imgH,
                confThreshold: confThreshold
            )
        }.value
    }

    // MARK: - 一键下载、双源容灾、SHA-256 严格校验与卸载

    public func startDownloadAndInstall() {
        if case .downloading = currentStatus { return }
        activeDownloadTask?.cancel()
        activeDownloadTask = Task {
            await performDownloadFlow()
        }
    }

    public func cancelDownload() {
        activeDownloadTask?.cancel()
        activeDownloadTask = nil
        let stagingDir = Self.modelStorageDirectory.appendingPathComponent("staging", isDirectory: true)
        try? FileManager.default.removeItem(at: stagingDir)
        if Self.isSuiteInstalledOnDisk {
            let size = Self.directorySizeBytes(at: Self.modelStorageDirectory)
            updateStatus(.ready(diskSizeBytes: size, isLoadedInMemory: hasAnyRunnerLoaded))
        } else {
            updateStatus(.notInstalled)
        }
    }

    public func uninstallModel() {
        activeDownloadTask?.cancel()
        activeDownloadTask = nil
        idleUnloadTask?.cancel()
        destroyLoadedRunnersIfIdle()
        try? FileManager.default.removeItem(at: Self.modelStorageDirectory)
        _ = Self.modelStorageDirectory
        cachedBaseline = nil
        kaloscopeLabelsCache = nil
        updateStatus(.notInstalled)
    }

    private func performDownloadFlow() async {
        let baseDir = Self.modelStorageDirectory
        let stagingDir = baseDir.appendingPathComponent("staging", isDirectory: true)
        try? FileManager.default.removeItem(at: stagingDir)
        try? FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)

        // 自动清理早期废弃的旧版单分模型文件释放空间
        let legacyOldModel = baseDir.appendingPathComponent("anime-aesthetic.onnx")
        if FileManager.default.fileExists(atPath: legacyOldModel.path) {
            try? FileManager.default.removeItem(at: legacyOldModel)
        }

        // 若 CamieV2 已安装过 libonnxruntime.dylib，直接本地链接/复制共享，免去 38MB 重复下载
        if !FileManager.default.fileExists(atPath: Self.localDylibURL.path),
           FileManager.default.fileExists(atPath: CamieTaggerService.sharedDylibFileURL.path) {
            try? FileManager.default.linkItem(at: CamieTaggerService.sharedDylibFileURL, to: Self.localDylibURL)
            if !FileManager.default.fileExists(atPath: Self.localDylibURL.path) {
                try? FileManager.default.copyItem(at: CamieTaggerService.sharedDylibFileURL, to: Self.localDylibURL)
            }
        }

        let needOrt = (Self.resolvedDylibURL == nil)
        let needFaceDetect = !FileManager.default.fileExists(atPath: Self.faceDetectModelURL.path)
        let needCaformer = !FileManager.default.fileExists(atPath: Self.caformerModelURL.path)
        let needKaloscope = !FileManager.default.fileExists(atPath: Self.kaloscopeModelURL.path)
        let needLabels = !FileManager.default.fileExists(atPath: Self.kaloscopeLabelsURL.path)

        let totalExpectedBytes =
            (needOrt ? Self.ortArchiveApproxBytes : 0) +
            (needFaceDetect ? Self.faceDetectApproxBytes : 0) +
            (needCaformer ? Self.caformerApproxBytes : 0) +
            (needKaloscope ? Self.kaloscopeApproxBytes : 0) +
            (needLabels ? Self.kaloscopeLabelsApproxBytes : 0)
        let totalMB = max(1.0, Double(totalExpectedBytes) / (1024.0 * 1024.0))
        var completedBytes: Int64 = 0

        updateStatus(.downloading(
            progress: 0.01,
            downloadedMB: 0,
            totalMB: totalMB,
            stageText: "正在准备二次元抠脸专审、CaFormer 七档美学与 Kaloscope 纯画风引擎..."
        ))

        do {
            if needOrt {
                try Task.checkCancellation()
                let archiveURL = stagingDir.appendingPathComponent("ort.tgz")
                guard let ortURL = URL(string: Self.ortReleaseArchiveURL) else {
                    throw NSError(domain: "AnimeQualityAndStyleService", code: -10, userInfo: [NSLocalizedDescriptionKey: "ONNX Runtime 下载地址无效"])
                }
                let baseBefore = completedBytes
                try await QualityModelDownloader.download(from: ortURL, to: archiveURL) { [weak self] written in
                    let cur = baseBefore + written
                    let mb = Double(cur) / (1024.0 * 1024.0)
                    let pct = min(0.95, max(0.01, Double(cur) / Double(max(1, totalExpectedBytes)) * 0.96))
                    Task {
                        await self?.updateStatus(.downloading(
                            progress: pct,
                            downloadedMB: min(mb, totalMB),
                            totalMB: totalMB,
                            stageText: "正在下载 ONNX Runtime 硬件推理运行时..."
                        ))
                    }
                }
                let actualSHA = try Self.computeSHA256(for: archiveURL)
                guard actualSHA.lowercased() == Self.ortReleaseSHA256 else {
                    throw NSError(domain: "AnimeQualityAndStyleService", code: -11, userInfo: [NSLocalizedDescriptionKey: "ONNX Runtime SHA-256 校验未通过"])
                }
                try Self.extractDylibFromArchive(archiveURL: archiveURL, stagingDir: stagingDir, destinationDylibURL: Self.localDylibURL)
                try? FileManager.default.removeItem(at: archiveURL)
                completedBytes += Self.ortArchiveApproxBytes
            }

            if needFaceDetect {
                try Task.checkCancellation()
                let stagedFace = stagingDir.appendingPathComponent(Self.faceDetectLocalFilename)
                let baseBefore = completedBytes
                try await downloadWithMirrorFallback(
                    urls: Self.faceDetectRemoteURLs,
                    expectedSHA256: Self.faceDetectSHA256,
                    destination: stagedFace
                ) { [weak self] written in
                    let cur = baseBefore + written
                    let mb = Double(cur) / (1024.0 * 1024.0)
                    let pct = min(0.96, max(0.02, Double(cur) / Double(max(1, totalExpectedBytes)) * 0.96))
                    Task {
                        await self?.updateStatus(.downloading(
                            progress: pct,
                            downloadedMB: min(mb, totalMB),
                            totalMB: totalMB,
                            stageText: "正在下载 (1/4) 二次元人脸定位检测引擎..."
                        ))
                    }
                }
                try? FileManager.default.removeItem(at: Self.faceDetectModelURL)
                try FileManager.default.moveItem(at: stagedFace, to: Self.faceDetectModelURL)
                completedBytes += Self.faceDetectApproxBytes
            }

            if needCaformer {
                try Task.checkCancellation()
                let stagedCaformer = stagingDir.appendingPathComponent(Self.caformerLocalFilename)
                let baseBefore = completedBytes
                try await downloadWithMirrorFallback(
                    urls: Self.caformerRemoteURLs,
                    expectedSHA256: Self.caformerSHA256,
                    destination: stagedCaformer
                ) { [weak self] written in
                    let cur = baseBefore + written
                    let mb = Double(cur) / (1024.0 * 1024.0)
                    let pct = min(0.97, max(0.03, Double(cur) / Double(max(1, totalExpectedBytes)) * 0.97))
                    Task {
                        await self?.updateStatus(.downloading(
                            progress: pct,
                            downloadedMB: min(mb, totalMB),
                            totalMB: totalMB,
                            stageText: "正在下载 (2/4) CaFormer-S36 七档画功与神态质检模型..."
                        ))
                    }
                }
                try? FileManager.default.removeItem(at: Self.caformerModelURL)
                try FileManager.default.moveItem(at: stagedCaformer, to: Self.caformerModelURL)
                completedBytes += Self.caformerApproxBytes
            }

            if needKaloscope {
                try Task.checkCancellation()
                let stagedKaloscope = stagingDir.appendingPathComponent(Self.kaloscopeLocalFilename)
                let baseBefore = completedBytes
                try await downloadWithMirrorFallback(
                    urls: Self.kaloscopeRemoteURLs,
                    expectedSHA256: Self.kaloscopeSHA256,
                    destination: stagedKaloscope
                ) { [weak self] written in
                    let cur = baseBefore + written
                    let mb = Double(cur) / (1024.0 * 1024.0)
                    let pct = min(0.98, max(0.04, Double(cur) / Double(max(1, totalExpectedBytes)) * 0.98))
                    Task {
                        await self?.updateStatus(.downloading(
                            progress: pct,
                            downloadedMB: min(mb, totalMB),
                            totalMB: totalMB,
                            stageText: "正在下载 (3/4) Kaloscope 3.0 纯画风与名家基因引擎..."
                        ))
                    }
                }
                try? FileManager.default.removeItem(at: Self.kaloscopeModelURL)
                try FileManager.default.moveItem(at: stagedKaloscope, to: Self.kaloscopeModelURL)
                completedBytes += Self.kaloscopeApproxBytes
            }

            if needLabels {
                try Task.checkCancellation()
                let stagedLabels = stagingDir.appendingPathComponent(Self.kaloscopeLabelsLocalFilename)
                let baseBefore = completedBytes
                try await downloadWithMirrorFallback(
                    urls: Self.kaloscopeLabelsRemoteURLs,
                    expectedSHA256: Self.kaloscopeLabelsSHA256,
                    destination: stagedLabels
                ) { [weak self] written in
                    let cur = baseBefore + written
                    let mb = Double(cur) / (1024.0 * 1024.0)
                    let pct = min(0.99, max(0.05, Double(cur) / Double(max(1, totalExpectedBytes)) * 0.99))
                    Task {
                        await self?.updateStatus(.downloading(
                            progress: pct,
                            downloadedMB: min(mb, totalMB),
                            totalMB: totalMB,
                            stageText: "正在下载 (4/4) 44,129 维画师流派标签词表..."
                        ))
                    }
                }
                try? FileManager.default.removeItem(at: Self.kaloscopeLabelsURL)
                try FileManager.default.moveItem(at: stagedLabels, to: Self.kaloscopeLabelsURL)
                completedBytes += Self.kaloscopeLabelsApproxBytes
            }

            try? FileManager.default.removeItem(at: stagingDir)
            cachedBaseline = nil
            kaloscopeLabelsCache = nil
            let finalBytes = Self.directorySizeBytes(at: baseDir)
            updateStatus(.ready(diskSizeBytes: finalBytes, isLoadedInMemory: false))
        } catch is CancellationError {
            try? FileManager.default.removeItem(at: stagingDir)
            refreshReadyDiskStatusIfNeeded()
        } catch {
            try? FileManager.default.removeItem(at: stagingDir)
            updateStatus(.failed(message: error.localizedDescription))
        }
    }

    private func downloadWithMirrorFallback(
        urls: [String],
        expectedSHA256: String,
        destination: URL,
        onProgress: @escaping @Sendable (Int64) -> Void
    ) async throws {
        var lastError: Error?
        for rawURL in urls {
            try Task.checkCancellation()
            guard let url = URL(string: rawURL) else { continue }
            do {
                try await QualityModelDownloader.download(from: url, to: destination, onProgress: onProgress)
                let actual = try Self.computeSHA256(for: destination)
                guard actual.lowercased() == expectedSHA256.lowercased() else {
                    try? FileManager.default.removeItem(at: destination)
                    throw NSError(
                        domain: "AnimeQualityAndStyleService",
                        code: -12,
                        userInfo: [NSLocalizedDescriptionKey: "模型 SHA-256 校验未通过 (\(destination.lastPathComponent))"]
                    )
                }
                return
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                lastError = error
                try? FileManager.default.removeItem(at: destination)
            }
        }
        throw lastError ?? NSError(
            domain: "AnimeQualityAndStyleService",
            code: -13,
            userInfo: [NSLocalizedDescriptionKey: "模型下载失败，请检查网络连接后重试"]
        )
    }

    // MARK: - 按需加载 ONNX 会话与 15 秒空闲零内存卸载

    private func ensureCaFormerRunnerLoaded() -> SendableRunnerHandle? {
        if let existing = caformerRunner { return existing }
        guard let dylib = Self.resolvedDylibURL,
              FileManager.default.fileExists(atPath: Self.caformerModelURL.path) else {
            return nil
        }
        var errBuf = [CChar](repeating: 0, count: 512)
        let threads = max(2, min(4, ProcessInfo.processInfo.activeProcessorCount / 2))
        guard let ptr = aura_ort_create_named_runner(
            dylib.path,
            Self.caformerModelURL.path,
            "output",
            Int32(threads),
            &errBuf,
            errBuf.count
        ) else {
            return nil
        }
        let handle = SendableRunnerHandle(ptr: ptr)
        self.caformerRunner = handle
        refreshReadyDiskStatusIfNeeded()
        return handle
    }

    private func ensureFaceDetectRunnerLoaded() -> SendableRunnerHandle? {
        if let existing = faceDetectRunner { return existing }
        guard let dylib = Self.resolvedDylibURL,
              FileManager.default.fileExists(atPath: Self.faceDetectModelURL.path) else {
            return nil
        }
        var errBuf = [CChar](repeating: 0, count: 512)
        let threads = max(2, min(4, ProcessInfo.processInfo.activeProcessorCount / 2))
        guard let ptr = aura_ort_create_named_runner(
            dylib.path,
            Self.faceDetectModelURL.path,
            "output0",
            Int32(threads),
            &errBuf,
            errBuf.count
        ) else {
            return nil
        }
        let handle = SendableRunnerHandle(ptr: ptr)
        self.faceDetectRunner = handle
        refreshReadyDiskStatusIfNeeded()
        return handle
    }

    private func ensureKaloscopeRunnerLoaded() -> SendableRunnerHandle? {
        if let existing = kaloscopeRunner { return existing }
        guard let dylib = Self.resolvedDylibURL,
              FileManager.default.fileExists(atPath: Self.kaloscopeModelURL.path) else {
            return nil
        }
        var errBuf = [CChar](repeating: 0, count: 512)
        let threads = max(2, min(4, ProcessInfo.processInfo.activeProcessorCount / 2))
        // 批量候选评估时显式指定仅计算 "style" (256 维画风向量)，ORT 自动剪枝 44,129 维画师分类大矩阵提升吞吐率
        guard let ptr = aura_ort_create_named_runner(
            dylib.path,
            Self.kaloscopeModelURL.path,
            "style",
            Int32(threads),
            &errBuf,
            errBuf.count
        ) else {
            return nil
        }
        let handle = SendableRunnerHandle(ptr: ptr)
        self.kaloscopeRunner = handle
        refreshReadyDiskStatusIfNeeded()
        return handle
    }

    private func ensureKaloscopeDualRunnerLoaded() -> SendableRunnerHandle? {
        if let existing = kaloscopeDualRunner { return existing }
        guard let dylib = Self.resolvedDylibURL,
              FileManager.default.fileExists(atPath: Self.kaloscopeModelURL.path) else {
            return nil
        }
        var errBuf = [CChar](repeating: 0, count: 512)
        let threads = max(2, min(4, ProcessInfo.processInfo.activeProcessorCount / 2))
        guard let ptr = aura_ort_create_dual_runner(
            dylib.path,
            Self.kaloscopeModelURL.path,
            "logits",
            "style",
            Int32(threads),
            &errBuf,
            errBuf.count
        ) else {
            return nil
        }
        let handle = SendableRunnerHandle(ptr: ptr)
        self.kaloscopeDualRunner = handle
        refreshReadyDiskStatusIfNeeded()
        return handle
    }

    private func ensureKaloscopeLabelsLoaded() -> [String] {
        if let cached = kaloscopeLabelsCache, !cached.isEmpty {
            return cached
        }
        guard FileManager.default.fileExists(atPath: Self.kaloscopeLabelsURL.path),
              let data = try? Data(contentsOf: Self.kaloscopeLabelsURL, options: .mappedIfSafe),
              let rawList = try? JSONDecoder().decode([String].self, from: data),
              !rawList.isEmpty else {
            return []
        }
        let cleaned = rawList.map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
              .lowercased()
              .replacingOccurrences(of: " ", with: "_")
        }
        kaloscopeLabelsCache = cleaned
        return cleaned
    }

    private func ensureProlificMasterArtistSetLoaded() -> Set<String> {
        if let cached = prolificArtistsCache, cached.count > Self.builtInCuratedMasterArtists.count {
            return cached
        }
        var merged = Set(Self.builtInCuratedMasterArtists.map { $0.lowercased() })
        let camieMetaURL = CamieTaggerService.sharedMetadataFileURL
        if FileManager.default.fileExists(atPath: camieMetaURL.path),
           let data = try? Data(contentsOf: camieMetaURL, options: .mappedIfSafe),
           let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let ds = root["dataset_info"] as? [String: Any],
           let tm = ds["tag_mapping"] as? [String: Any],
           let tagToCat = tm["tag_to_category"] as? [String: String] {
            for (tag, cat) in tagToCat where cat == "artist" {
                let normalized = tag
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .lowercased()
                    .replacingOccurrences(of: " ", with: "_")
                if !normalized.isEmpty {
                    merged.insert(normalized)
                }
            }
        }
        if merged.count > Self.builtInCuratedMasterArtists.count || prolificArtistsCache == nil {
            prolificArtistsCache = merged
        }
        return merged
    }

    private func scheduleIdleUnloadTimer() {
        idleUnloadTask?.cancel()
        guard hasAnyRunnerLoaded, activeInferenceCount == 0 else { return }
        let delay = idleUnloadNanoseconds
        idleUnloadTask = Task {
            try? await Task.sleep(nanoseconds: delay)
            guard !Task.isCancelled else { return }
            if self.activeInferenceCount == 0 {
                self.destroyLoadedRunnersIfIdle()
            }
        }
    }

    private func destroyLoadedRunnersIfIdle() {
        guard activeInferenceCount == 0 else { return }
        var releasedAny = false
        if let c = caformerRunner {
            caformerRunner = nil
            aura_ort_destroy_runner(c.ptr)
            releasedAny = true
        }
        if let f = faceDetectRunner {
            faceDetectRunner = nil
            aura_ort_destroy_runner(f.ptr)
            releasedAny = true
        }
        if let k = kaloscopeRunner {
            kaloscopeRunner = nil
            aura_ort_destroy_runner(k.ptr)
            releasedAny = true
        }
        if let kd = kaloscopeDualRunner {
            kaloscopeDualRunner = nil
            aura_ort_destroy_runner(kd.ptr)
            releasedAny = true
        }
        if releasedAny && Self.isSuiteInstalledOnDisk {
            let size = Self.directorySizeBytes(at: Self.modelStorageDirectory)
            updateStatus(.ready(diskSizeBytes: size, isLoadedInMemory: false))
        }
    }

    // MARK: - 持久化缓存管理

    private func ensureCacheLoaded() {
        guard !hasLoadedCacheFromDisk else { return }
        hasLoadedCacheFromDisk = true
        guard FileManager.default.fileExists(atPath: cacheFileURL.path),
              let data = try? Data(contentsOf: cacheFileURL),
              let decoded = try? JSONDecoder().decode([String: VisualQualityAndStyleRecord].self, from: data) else {
            return
        }
        recordCache = decoded
    }

    private func scheduleCachePersistence() {
        cachePersistTask?.cancel()
        cachePersistTask = Task {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled else { return }
            self.flushCacheToDiskNow()
        }
    }

    private func flushCacheToDiskNow() {
        if recordCache.count > 4200 {
            let sorted = recordCache.sorted { $0.value.updatedAt > $1.value.updatedAt }
            recordCache = Dictionary(uniqueKeysWithValues: sorted.prefix(3400).map { ($0.key, $0.value) })
        }
        guard let data = try? JSONEncoder().encode(recordCache) else { return }
        try? data.write(to: cacheFileURL, options: .atomic)
    }

    public func cachedRecord(forKey key: String) -> VisualQualityAndStyleRecord? {
        ensureCacheLoaded()
        guard let hit = recordCache[key] else { return nil }
        if !hit.hasDedicatedAestheticModel && Self.isAestheticModelInstalled {
            return nil
        }
        if !hit.hasFaceAuditCompleted && Self.isFaceDetectModelInstalled && Self.isAestheticModelInstalled {
            return nil
        }
        if hit.styleVector256 == nil && Self.isKaloscopeModelInstalled {
            return nil
        }
        return hit
    }

    // MARK: - 单图端侧全维画功、二次元抠脸放大专审、比例与纯画风评估主入口

    public func evaluateImage(
        cgImage: CGImage,
        cacheKey: String? = nil,
        runCamieProportionCheck: Bool = false
    ) async -> VisualQualityAndStyleRecord {
        ensureCacheLoaded()
        if let key = cacheKey?.trimmingCharacters(in: .whitespacesAndNewlines),
           !key.isEmpty,
           let cached = cachedRecord(forKey: key) {
            return cached
        }

        let pixelCraft = Self.analyzePixelCraftAndStandee(from: cgImage)
        let cafHandle = ensureCaFormerRunnerLoaded()
        let faceHandle = ensureFaceDetectRunnerLoaded()
        let kaloHandle = ensureKaloscopeRunnerLoaded()
        let usedAnyRunner = (cafHandle != nil || faceHandle != nil || kaloHandle != nil)

        if usedAnyRunner {
            idleUnloadTask?.cancel()
            activeInferenceCount += 1
        }
        defer {
            if usedAnyRunner {
                activeInferenceCount = max(0, activeInferenceCount - 1)
                if activeInferenceCount == 0 {
                    scheduleIdleUnloadTimer()
                }
            }
        }

        struct DedicatedEvalOutcome: Sendable {
            let fullTier: Float?
            let minFaceTier: Float?
            let faceCount: Int
            let worstLowProb: Float
            let faceAuditDone: Bool
            let style256: [Float]?
        }

        let dedicated = await Task.detached(priority: .utility) { () -> DedicatedEvalOutcome in
            var fullTierVal: Float? = nil
            var maxWorstLowProb: Float = 0.0
            var minFaceVal: Float? = nil
            var detectedCount: Int = 0
            var faceAuditCompleted = false

            if let cRunner = cafHandle,
               let nchw384 = Self.renderCaFormer384(from: cgImage) {
                var logits = [Float](repeating: 0, count: 7)
                var errBuf = [CChar](repeating: 0, count: 256)
                let rc = nchw384.withUnsafeBufferPointer { inBuf -> Int32 in
                    logits.withUnsafeMutableBufferPointer { outBuf -> Int32 in
                        guard let inBase = inBuf.baseAddress, let outBase = outBuf.baseAddress else { return -1 }
                        return aura_ort_run_square_nchw(cRunner.ptr, Self.caformerInputDim, inBase, outBase, 7, &errBuf, errBuf.count)
                    }
                }
                if rc == 0 {
                    let parsed = Self.computeCaFormerTierScore(fromLogits: logits)
                    fullTierVal = parsed.tierScore
                    maxWorstLowProb = max(maxWorstLowProb, parsed.lowWorstProb)
                }

                // 二次元人脸定位与 1.35x 头肩特写抠图放大专审（彻底终结占画面 2% 的五官崩坏“唐脸”）
                if let fRunner = faceHandle,
                   let letterbox = Self.renderFaceDetectLetterbox640(from: cgImage) {
                    let rawCap = 5 * Self.faceDetectAnchorsCount
                    var rawDet = [Float](repeating: 0, count: rawCap)
                    var fErr = [CChar](repeating: 0, count: 256)
                    let frc = letterbox.tensor.withUnsafeBufferPointer { inBuf -> Int32 in
                        rawDet.withUnsafeMutableBufferPointer { outBuf -> Int32 in
                            guard let inBase = inBuf.baseAddress, let outBase = outBuf.baseAddress else { return -1 }
                            return aura_ort_run_square_nchw(
                                fRunner.ptr,
                                Self.faceDetectInputDim,
                                inBase,
                                outBase,
                                rawCap,
                                &fErr,
                                fErr.count
                            )
                        }
                    }
                    if frc == 0 {
                        faceAuditCompleted = true
                        let faces = Self.decodeAndNMSAnimeFaces(
                            rawOutput: rawDet,
                            anchorsCount: Self.faceDetectAnchorsCount,
                            scale: letterbox.scale,
                            padX: letterbox.padX,
                            padY: letterbox.padY,
                            imageWidth: cgImage.width,
                            imageHeight: cgImage.height
                        )
                        detectedCount = faces.count
                        // 对主画面前 2 张面积最大的核心人物面部逐张抠出 1.35x 头肩特写单独过 CaFormer 显微镜
                        for faceBox in faces.prefix(2) {
                            guard let faceCrop = Self.cropExpandedFacePatch(from: cgImage, box: faceBox, radiusMultiplier: 1.35),
                                  let faceNCHW = Self.renderCaFormer384(from: faceCrop) else {
                                continue
                            }
                            var faceLogits = [Float](repeating: 0, count: 7)
                            var fcErr = [CChar](repeating: 0, count: 256)
                            let fcRc = faceNCHW.withUnsafeBufferPointer { inBuf -> Int32 in
                                faceLogits.withUnsafeMutableBufferPointer { outBuf -> Int32 in
                                    guard let inBase = inBuf.baseAddress, let outBase = outBuf.baseAddress else { return -1 }
                                    return aura_ort_run_square_nchw(cRunner.ptr, Self.caformerInputDim, inBase, outBase, 7, &fcErr, fcErr.count)
                                }
                            }
                            if fcRc == 0 {
                                let faceParsed = Self.computeCaFormerTierScore(fromLogits: faceLogits)
                                if let curMin = minFaceVal {
                                    minFaceVal = min(curMin, faceParsed.tierScore)
                                } else {
                                    minFaceVal = faceParsed.tierScore
                                }
                                maxWorstLowProb = max(maxWorstLowProb, faceParsed.lowWorstProb)
                            }
                        }
                    }
                }
            }

            var styleVec: [Float]? = nil
            if let kRunner = kaloHandle,
               let nchw512 = Self.renderKaloscopeCenterCrop512(from: cgImage) {
                var rawVec = [Float](repeating: 0, count: Self.styleEmbeddingDim)
                var errBuf = [CChar](repeating: 0, count: 256)
                let rc = nchw512.withUnsafeBufferPointer { inBuf -> Int32 in
                    rawVec.withUnsafeMutableBufferPointer { outBuf -> Int32 in
                        guard let inBase = inBuf.baseAddress, let outBase = outBuf.baseAddress else { return -1 }
                        return aura_ort_run_square_nchw(
                            kRunner.ptr,
                            Self.kaloscopeInputDim,
                            inBase,
                            outBase,
                            Self.styleEmbeddingDim,
                            &errBuf,
                            errBuf.count
                        )
                    }
                }
                if rc == 0, let normalized = Self.l2Normalize(rawVec) {
                    styleVec = normalized
                }
            }

            return DedicatedEvalOutcome(
                fullTier: fullTierVal,
                minFaceTier: minFaceVal,
                faceCount: detectedCount,
                worstLowProb: maxWorstLowProb,
                faceAuditDone: faceAuditCompleted,
                style256: styleVec
            )
        }.value

        // 当专精美学模型尚未就绪，或需要对无标签二次元候选执行视觉级畸形身体比例复核时，按需调用本机已安装的 Camie-Tagger-v2
        var camieSignals: CamieCraftAndProportionSignals? = nil
        let shouldConsultCamie = CamieTaggerService.isModelInstalledOnDisk && (
            runCamieProportionCheck || dedicated.fullTier == nil || dedicated.style256 == nil
        )
        if shouldConsultCamie {
            camieSignals = await CamieTaggerService.shared.predict(
                cgImage: cgImage,
                characterThreshold: 0.55,
                copyrightThreshold: 0.52
            )?.camieCraftSignals
        }

        let resolvedAesthetic01: Float
        let resolvedFullTier: Float
        let usedDedicatedAesthetic: Bool

        if let ft = dedicated.fullTier {
            usedDedicatedAesthetic = true
            if let cs = camieSignals, cs.amateurSketchRisk >= 0.55 {
                resolvedFullTier = max(0.0, ft - Float(cs.amateurSketchRisk) * 0.95)
            } else {
                resolvedFullTier = ft
            }
            resolvedAesthetic01 = max(0.0, min(1.0, resolvedFullTier / 6.0))
        } else if let cs = camieSignals {
            usedDedicatedAesthetic = false
            let combined =
                cs.craftsmanshipScore * 0.44 +
                cs.proArtistAffinity * 0.24 +
                cs.modernEraScore * 0.16 +
                pixelCraft.pixelRichnessScore * 0.16 -
                cs.amateurSketchRisk * 0.34
            resolvedAesthetic01 = Float(max(0.05, min(0.96, combined)))
            resolvedFullTier = resolvedAesthetic01 * 6.0
        } else {
            usedDedicatedAesthetic = false
            let fallback = pixelCraft.pixelRichnessScore * 0.82 + (1.0 - pixelCraft.standeeMonotoneRisk) * 0.18
            resolvedAesthetic01 = Float(max(0.08, min(0.92, fallback)))
            resolvedFullTier = resolvedAesthetic01 * 6.0
        }

        let combinedAmateurStandeeRisk = Float(max(
            pixelCraft.standeeMonotoneRisk,
            camieSignals?.amateurSketchRisk ?? 0.0
        ))
        let proportionRisk = Float(camieSignals?.extremeProportionRisk ?? 0.0)

        let record = VisualQualityAndStyleRecord(
            aestheticScore: resolvedAesthetic01,
            hasDedicatedAestheticModel: usedDedicatedAesthetic,
            amateurOrStandeeRisk: combinedAmateurStandeeRisk,
            extremeProportionRisk: proportionRisk,
            styleVector256: dedicated.style256,
            sparseArtistStyle: camieSignals?.sparseArtistStyleWeights,
            fullTierScore: resolvedFullTier,
            minFaceTierScore: dedicated.minFaceTier,
            detectedFaceCount: dedicated.faceCount,
            worstLowProbability: dedicated.worstLowProb,
            hasFaceAuditCompleted: dedicated.faceAuditDone,
            updatedAt: Date()
        )

        if let key = cacheKey?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty {
            recordCache[key] = record
            scheduleCachePersistence()
        }
        return record
    }

    // MARK: - Kaloscope 3.0 (44,129 画师分类头 × 高产名家词表) 同流派大师直连推演引擎

    /// 从任意图像（种子图或本地收藏代表作）单次推理 Kaloscope 3.0，推演出画风血统最接近的高产知名二次元大师 Danbooru 标签列表
    public func inferStyleMatchedMasterArtists(
        from cgImage: CGImage,
        excludedArtists: Set<String> = [],
        maxCount: Int = 14
    ) async -> [String] {
        guard maxCount > 0 else { return [] }
        let labels = ensureKaloscopeLabelsLoaded()
        guard labels.count >= 1000,
              let dualHandle = ensureKaloscopeDualRunnerLoaded() else {
            return []
        }
        let prolificSet = ensureProlificMasterArtistSetLoaded()

        idleUnloadTask?.cancel()
        activeInferenceCount += 1
        defer {
            activeInferenceCount = max(0, activeInferenceCount - 1)
            if activeInferenceCount == 0 {
                scheduleIdleUnloadTimer()
            }
        }

        return await Task.detached(priority: .utility) {
            guard let nchw512 = Self.renderKaloscopeCenterCrop512(from: cgImage) else {
                return []
            }
            let logitsCap = max(Self.kaloscopeArtistCount, labels.count)
            var logits = [Float](repeating: -20.0, count: logitsCap)
            var styleDummy = [Float](repeating: 0.0, count: Self.styleEmbeddingDim)
            var errBuf = [CChar](repeating: 0, count: 256)

            let rc = nchw512.withUnsafeBufferPointer { inBuf -> Int32 in
                logits.withUnsafeMutableBufferPointer { logBuf -> Int32 in
                    styleDummy.withUnsafeMutableBufferPointer { styBuf -> Int32 in
                        guard let inBase = inBuf.baseAddress,
                              let logBase = logBuf.baseAddress,
                              let styBase = styBuf.baseAddress else { return -1 }
                        return aura_ort_run_dual_square_nchw(
                            dualHandle.ptr,
                            Self.kaloscopeInputDim,
                            inBase,
                            logBase,
                            logitsCap,
                            styBase,
                            Self.styleEmbeddingDim,
                            &errBuf,
                            errBuf.count
                        )
                    }
                }
            }
            guard rc == 0 else { return [] }
            return Self.selectMasterArtistsFromKaloscopeLogits(
                logits: logits,
                labels: labels,
                prolificSet: prolificSet,
                excludedArtists: excludedArtists,
                maxCount: maxCount
            )
        }.value
    }

    /// 纯函数：从 Kaloscope 44,129 维画师分类 logits 中遴选「Top 4 直出高置信画师 + Top 350 内与高产名家交集画师」
    public nonisolated static func selectMasterArtistsFromKaloscopeLogits(
        logits: [Float],
        labels: [String],
        prolificSet: Set<String>,
        excludedArtists: Set<String> = [],
        topWindow: Int = 350,
        directTopCount: Int = 4,
        maxCount: Int = 14
    ) -> [String] {
        let n = min(logits.count, labels.count)
        guard n > 0, maxCount > 0 else { return [] }

        // 先线性扫描滤掉绝大多数负值/低分画师，避免对全部 44,129 元素全排序
        var activePairs: [(idx: Int, val: Float)] = []
        activePairs.reserveCapacity(1024)
        for i in 0..<n {
            let v = logits[i]
            if v.isFinite && v > 0.5 {
                activePairs.append((i, v))
            }
        }
        if activePairs.count < min(topWindow, n) {
            activePairs.removeAll(keepingCapacity: true)
            for i in 0..<n where logits[i].isFinite {
                activePairs.append((i, logits[i]))
            }
        }
        activePairs.sort { $0.val > $1.val }
        let windowSlice = activePairs.prefix(max(directTopCount, topWindow))

        let lowerExcluded = Set(excludedArtists.map { $0.lowercased().replacingOccurrences(of: " ", with: "_") })
        var selected: [String] = []
        var seen = Set<String>()

        func isUsableTag(_ raw: String) -> String? {
            let t = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard t.count >= 2, !t.contains(" "), !lowerExcluded.contains(t) else { return nil }
            return t
        }

        // 1. 保留绝对排名前 directTopCount 位的高置信有效直出画师（被屏蔽画师不占用直出配额）
        var directPickedCount = 0
        for pair in windowSlice {
            if directPickedCount >= directTopCount { break }
            guard pair.val >= 2.2, let tag = isUsableTag(labels[pair.idx]) else { continue }
            directPickedCount += 1
            if seen.insert(tag).inserted {
                selected.append(tag)
                if selected.count >= maxCount { return selected }
            }
        }

        // 2. 在 Top 350 流派近邻窗口内取命中高产知名画师词表（Camie 7,007 + 精选商业名家）的代表画师
        for pair in windowSlice {
            guard let tag = isUsableTag(labels[pair.idx]), prolificSet.contains(tag) else { continue }
            if seen.insert(tag).inserted {
                selected.append(tag)
                if selected.count >= maxCount { break }
            }
        }

        return selected
    }

    /// 从本地文件 URL 一步硬件降采样至 768px 并执行全维画功、抠脸与纯画风评估（严守 SF_DATALESS 云盘安全与零原图全量解码红线）
    public func evaluateLocalFile(
        at url: URL,
        cacheKey: String?,
        runCamieProportionCheck: Bool = false
    ) async -> VisualQualityAndStyleRecord? {
        ensureCacheLoaded()
        if let key = cacheKey?.trimmingCharacters(in: .whitespacesAndNewlines),
           !key.isEmpty,
           let hit = cachedRecord(forKey: key) {
            return hit
        }
        guard StorageService.shared.isSupportedImageFile(url) else { return nil }

        guard let cg = await Self.downsampleLocalCGImage(at: url, maxPixel: 768) else { return nil }
        return await evaluateImage(cgImage: cg, cacheKey: cacheKey, runCamieProportionCheck: runCamieProportionCheck)
    }

    private nonisolated static func downsampleLocalCGImage(at url: URL, maxPixel: Int = 768) async -> CGImage? {
        await Task.detached(priority: .utility) {
            let sourceOpts: [CFString: Any] = [kCGImageSourceShouldCache: false]
            guard let src = CGImageSourceCreateWithURL(url as CFURL, sourceOpts as CFDictionary) else {
                return nil
            }
            let thumbOpts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixel
            ]
            return CGImageSourceCreateThumbnailAtIndex(src, 0, thumbOpts as CFDictionary)
        }.value
    }

    // MARK: - 构建用户本地收藏图库「自体审美高地锚点」（画功底线 + 多中心 256-D 纯画风流形 + 同流派名家基因库）

    public func buildOrRefreshPersonalBaseline(
        from anchorRefs: [LocalAestheticAnchorRef],
        maxSampleCount: Int = 20
    ) async -> PersonalAestheticBaseline {
        guard !anchorRefs.isEmpty else {
            return PersonalAestheticBaseline()
        }

        let sampleSlice = Array(anchorRefs.prefix(max(4, maxSampleCount)))
        let fingerprint = sampleSlice.map(\.contentKey).joined(separator: "|")
            + "::caf=\(Self.isAestheticModelInstalled)::face=\(Self.isFaceDetectModelInstalled)::kalo=\(Self.isKaloscopeModelInstalled)::lbl=\(Self.isKaloscopeLabelsInstalled)"

        if let existing = cachedBaseline, cachedBaselineLibraryFingerprint == fingerprint {
            return existing
        }

        var records: [VisualQualityAndStyleRecord] = []
        records.reserveCapacity(sampleSlice.count)

        for ref in sampleSlice {
            if Task.isCancelled { break }
            let key = "lib:\(ref.contentKey)"
            if let rec = await evaluateLocalFile(at: ref.fileURL, cacheKey: key, runCamieProportionCheck: false) {
                records.append(rec)
            }
        }

        guard !records.isEmpty else {
            return PersonalAestheticBaseline()
        }

        let sortedScores = records.map { Double($0.aestheticScore) }.sorted()
        let median = sortedScores[sortedScores.count / 2]
        let p25 = sortedScores[max(0, Int(Double(sortedScores.count - 1) * 0.25))]

        let absoluteMinFloor = Self.isAestheticModelInstalled ? 0.54 : 0.46
        let calibratedFloor = max(absoluteMinFloor, min(0.66, p25 - 0.03))

        let denseVectors = records.compactMap(\.styleVector256).filter { $0.count == Self.styleEmbeddingDim }
        let styleCentroids = Self.selectDiverseStyleCentroids(from: denseVectors, maxCentroids: 6)

        let sparseVectors = records.compactMap(\.sparseArtistStyle).filter { !$0.isEmpty }
        let sparseCentroids = Array(sparseVectors.prefix(8))

        // 从前 6 张用户最偏爱的核心二次元收藏锚点推演同流派知名大师，供「每日特辑」与「猜你喜欢」源头直召
        var artistVotes: [String: Double] = [:]
        if Self.isKaloscopeModelInstalled && Self.isKaloscopeLabelsInstalled {
            let animeAnchors = sampleSlice.filter { $0.styleCategory == .anime || $0.isFavorite }.prefix(6)
            for (anchorRank, ref) in animeAnchors.enumerated() {
                if Task.isCancelled { break }
                guard StorageService.shared.isSupportedImageFile(ref.fileURL),
                      let cg = await Self.downsampleLocalCGImage(at: ref.fileURL, maxPixel: 640) else {
                    continue
                }
                let anchorWeight = (ref.isFavorite ? 1.35 : 1.0) * max(0.6, 1.0 - Double(anchorRank) * 0.08)
                let inferred = await inferStyleMatchedMasterArtists(from: cg, maxCount: 10)
                for (idx, artistTag) in inferred.enumerated() {
                    let rankScore = max(0.25, 1.0 - Double(idx) * 0.075) * anchorWeight
                    artistVotes[artistTag, default: 0.0] += rankScore
                }
            }
        }
        let rankedMasterArtists = artistVotes
            .sorted { a, b in
                if abs(a.value - b.value) > 0.001 { return a.value > b.value }
                return a.key < b.key
            }
            .prefix(16)
            .map(\.key)

        let baseline = PersonalAestheticBaseline(
            animeCraftHardFloor: calibratedFloor,
            libraryMedianAesthetic: median,
            styleCentroids256: styleCentroids,
            sparseArtistCentroids: sparseCentroids,
            inferredMasterArtists: rankedMasterArtists,
            sampledCount: records.count
        )
        self.cachedBaseline = baseline
        self.cachedBaselineLibraryFingerprint = fingerprint
        return baseline
    }

    /// 最远点多样性中心遴选（K-Center Greedy）：覆盖用户收藏中多种不同但同样精致的画风流派（如清透水彩柔光、细腻商业半厚涂等）
    public nonisolated static func selectDiverseStyleCentroids(
        from vectors: [[Float]],
        maxCentroids: Int = 6
    ) -> [[Float]] {
        guard !vectors.isEmpty, maxCentroids > 0 else { return [] }
        if vectors.count <= maxCentroids { return vectors }

        var chosen: [[Float]] = [vectors[0]]
        var minSimToChosen = [Double](repeating: -1.0, count: vectors.count)

        for i in 0..<vectors.count {
            minSimToChosen[i] = cosineSimilarity256(vectors[i], chosen[0])
        }

        while chosen.count < maxCentroids {
            var farthestIdx: Int? = nil
            var smallestMaxSim: Double = 2.0
            for i in 0..<vectors.count {
                if minSimToChosen[i] < smallestMaxSim {
                    smallestMaxSim = minSimToChosen[i]
                    farthestIdx = i
                }
            }
            guard let nextIdx = farthestIdx, smallestMaxSim < 0.88 else {
                break
            }
            let newCenter = vectors[nextIdx]
            chosen.append(newCenter)
            for i in 0..<vectors.count {
                let sim = cosineSimilarity256(vectors[i], newCenter)
                if sim > minSimToChosen[i] {
                    minSimToChosen[i] = sim
                }
            }
        }
        return chosen
    }

    // MARK: - 硬件加速向量相似度、二次元人脸检测 NMS、1.35x 头肩裁切与张量预处理纯函数

    /// 计算两个 L2-归一化 256 维纯画风向量的余弦相似度 (-1.0 ... 1.0，基于 Accelerate vDSP SIMD 点积)
    public nonisolated static func cosineSimilarity256(_ a: [Float], _ b: [Float]) -> Double {
        let n = min(a.count, b.count)
        guard n > 0 else { return 0.0 }
        var dot: Float = 0.0
        vDSP_dotpr(a, 1, b, 1, &dot, vDSP_Length(n))
        return max(-1.0, min(1.0, Double(dot)))
    }

    public nonisolated static func sparseCosineSimilarity(_ a: [Int: Float], _ b: [Int: Float]) -> Double {
        guard !a.isEmpty, !b.isEmpty else { return 0.0 }
        let (smaller, larger) = a.count <= b.count ? (a, b) : (b, a)
        var dot: Double = 0.0
        for (k, vA) in smaller {
            if let vB = larger[k] {
                dot += Double(vA * vB)
            }
        }
        return max(0.0, min(1.0, dot))
    }

    public nonisolated static func l2Normalize(_ vec: [Float]) -> [Float]? {
        guard !vec.isEmpty else { return nil }
        var sumSq: Float = 0.0
        vDSP_svesq(vec, 1, &sumSq, vDSP_Length(vec.count))
        guard sumSq.isFinite, sumSq > 1e-10 else { return nil }
        var scale = 1.0 / sqrt(sumSq)
        var out = [Float](repeating: 0, count: vec.count)
        vDSP_vsmul(vec, 1, &scale, &out, 1, vDSP_Length(vec.count))
        return out
    }

    /// 将 CaFormer-S36 输出的 7 维张量 (masterpiece, best, great, good, normal, low, worst) 转换为连续加权档位分 (0.0 ... 6.0) 与劣质概率
    /// 自动识别 ONNX 图末尾已内置 Softmax 概率输出（和为 1.0）与原始未归一化 logits 两种形态，杜绝二次 Softmax 失真
    public nonisolated static func computeCaFormerTierScore(fromLogits logits: [Float]) -> (tierScore: Float, lowWorstProb: Float) {
        guard logits.count >= 7 else { return (3.0, 0.0) }

        var probs = [Float](repeating: 0, count: 7)
        var rawSum: Float = 0.0
        var allProbLike = true
        for i in 0..<7 {
            let v = logits[i]
            if !v.isFinite || v < -0.01 || v > 1.01 {
                allProbLike = false
                break
            }
            rawSum += v
        }

        if allProbLike && abs(rawSum - 1.0) < 0.05 {
            let invSum: Float = 1.0 / max(1e-6, rawSum)
            for i in 0..<7 {
                probs[i] = max(0.0, logits[i]) * invSum
            }
        } else {
            var maxLogit: Float = -Float.greatestFiniteMagnitude
            for i in 0..<7 where logits[i].isFinite {
                if logits[i] > maxLogit { maxLogit = logits[i] }
            }
            guard maxLogit.isFinite else { return (3.0, 0.0) }

            var expSum: Float = 0.0
            for i in 0..<7 {
                let e = exp(max(-40.0, logits[i] - maxLogit))
                probs[i] = e
                expSum += e
            }
            guard expSum > 1e-9 else { return (3.0, 0.0) }
            for i in 0..<7 {
                probs[i] /= expSum
            }
        }

        let tierWeights: [Float] = [6.0, 5.0, 4.0, 3.0, 2.0, 1.0, 0.0]
        var weightedTier: Float = 0.0
        for i in 0..<7 {
            weightedTier += probs[i] * tierWeights[i]
        }
        let lowWorst = max(0.0, min(1.0, probs[5] + probs[6]))
        return (max(0.0, min(6.0, weightedTier)), lowWorst)
    }

    /// 严格对齐 `deepghs/imgutils ClassifyModel._img_encode` 官方预处理：白底合成缩放至 384×384，mean=0.5, std=0.5 归一化至 [-1, 1] NCHW
    public nonisolated static func renderCaFormer384(from cgImage: CGImage) -> [Float]? {
        let dim = Int(caformerInputDim)
        guard cgImage.width > 0, cgImage.height > 0,
              let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else {
            return nil
        }
        var rgba = [UInt8](repeating: 255, count: dim * dim * 4)
        guard let ctx = CGContext(
            data: &rgba,
            width: dim,
            height: dim,
            bitsPerComponent: 8,
            bytesPerRow: dim * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }

        ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: dim, height: dim))
        ctx.interpolationQuality = .high
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: dim, height: dim))

        let pixelCount = dim * dim
        var planar = [Float](repeating: 0, count: 3 * pixelCount)
        let gOffset = pixelCount
        let bOffset = pixelCount * 2
        let scaleTwo255: Float = 2.0 / 255.0

        for i in 0..<pixelCount {
            let base = i * 4
            planar[i] = Float(rgba[base]) * scaleTwo255 - 1.0
            planar[gOffset + i] = Float(rgba[base + 1]) * scaleTwo255 - 1.0
            planar[bOffset + i] = Float(rgba[base + 2]) * scaleTwo255 - 1.0
        }
        return planar
    }

    /// 严格对齐 `deepghs/anime_face_detection (YOLOv8 v1.4n)` 官方预处理：等比缩放长边至 640，居中填充 RGB(114,114,114)，归一化至 [0, 1] NCHW
    public nonisolated static func renderFaceDetectLetterbox640(
        from cgImage: CGImage
    ) -> (tensor: [Float], scale: Double, padX: Double, padY: Double)? {
        let dim = Int(faceDetectInputDim)
        let srcW = Double(cgImage.width)
        let srcH = Double(cgImage.height)
        guard srcW > 0, srcH > 0,
              let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else {
            return nil
        }

        let scale = Double(dim) / max(srcW, srcH)
        let newW = max(1, min(dim, Int(round(srcW * scale))))
        let newH = max(1, min(dim, Int(round(srcH * scale))))
        let padX = (dim - newW) / 2
        let padY = (dim - newH) / 2

        var rgba = [UInt8](repeating: 114, count: dim * dim * 4)
        guard let ctx = CGContext(
            data: &rgba,
            width: dim,
            height: dim,
            bitsPerComponent: 8,
            bytesPerRow: dim * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }

        let padGray = CGFloat(114.0 / 255.0)
        ctx.setFillColor(red: padGray, green: padGray, blue: padGray, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: dim, height: dim))
        ctx.interpolationQuality = .high
        // CGContext 坐标系原点在左下，使图像顶部严格落在内存第 padY 行（与 YOLOv8 左上原点一致）
        let cgPasteY = dim - padY - newH
        ctx.draw(cgImage, in: CGRect(x: padX, y: cgPasteY, width: newW, height: newH))

        let pixelCount = dim * dim
        var planar = [Float](repeating: 0, count: 3 * pixelCount)
        let gOffset = pixelCount
        let bOffset = pixelCount * 2
        let inv255: Float = 1.0 / 255.0

        for i in 0..<pixelCount {
            let base = i * 4
            planar[i] = Float(rgba[base]) * inv255
            planar[gOffset + i] = Float(rgba[base + 1]) * inv255
            planar[bOffset + i] = Float(rgba[base + 2]) * inv255
        }
        return (planar, scale, Double(padX), Double(padY))
    }

    /// 解码 YOLOv8 `[1, 5, 8400]` 二次元人脸输出并执行 NMS 去重，按「人脸面积 × 置信度」降序返回主人物脸框（原图左上原点像素坐标）
    public nonisolated static func decodeAndNMSAnimeFaces(
        rawOutput: [Float],
        anchorsCount: Int = 8400,
        scale: Double,
        padX: Double,
        padY: Double,
        imageWidth: Int,
        imageHeight: Int,
        confThreshold: Float = 0.38,
        iouThreshold: Double = 0.35
    ) -> [DetectedAnimeFaceBox] {
        guard anchorsCount > 0,
              rawOutput.count >= 5 * anchorsCount,
              scale > 1e-6,
              imageWidth > 8,
              imageHeight > 8 else {
            return []
        }

        let imgW = Double(imageWidth)
        let imgH = Double(imageHeight)
        let cyOff = anchorsCount
        let wOff = anchorsCount * 2
        let hOff = anchorsCount * 3
        let confOff = anchorsCount * 4

        var proposals: [DetectedAnimeFaceBox] = []
        for i in 0..<anchorsCount {
            let conf = rawOutput[confOff + i]
            guard conf.isFinite, conf >= confThreshold else { continue }

            let cx640 = Double(rawOutput[i])
            let cy640 = Double(rawOutput[cyOff + i])
            let bw640 = Double(rawOutput[wOff + i])
            let bh640 = Double(rawOutput[hOff + i])
            guard bw640 > 2.0, bh640 > 2.0 else { continue }

            let x1 = max(0.0, min(imgW, (cx640 - bw640 * 0.5 - padX) / scale))
            let y1 = max(0.0, min(imgH, (cy640 - bh640 * 0.5 - padY) / scale))
            let x2 = max(0.0, min(imgW, (cx640 + bw640 * 0.5 - padX) / scale))
            let y2 = max(0.0, min(imgH, (cy640 + bh640 * 0.5 - padY) / scale))
            guard (x2 - x1) >= 14.0, (y2 - y1) >= 14.0 else { continue }

            proposals.append(DetectedAnimeFaceBox(minX: x1, minY: y1, maxX: x2, maxY: y2, confidence: conf))
        }

        guard !proposals.isEmpty else { return [] }
        proposals.sort { $0.confidence > $1.confidence }

        var kept: [DetectedAnimeFaceBox] = []
        for cand in proposals {
            var suppressed = false
            for existing in kept {
                let interMinX = max(cand.minX, existing.minX)
                let interMinY = max(cand.minY, existing.minY)
                let interMaxX = min(cand.maxX, existing.maxX)
                let interMaxY = min(cand.maxY, existing.maxY)
                let interW = max(0.0, interMaxX - interMinX)
                let interH = max(0.0, interMaxY - interMinY)
                let interArea = interW * interH
                if interArea > 0 {
                    let unionArea = max(1.0, cand.area + existing.area - interArea)
                    if (interArea / unionArea) > iouThreshold {
                        suppressed = true
                        break
                    }
                }
            }
            if !suppressed {
                kept.append(cand)
            }
        }

        // 按「主脸面积 × 置信度」降序排列，确保画面核心主角优先送审，不被远处路人微缩脸干扰
        kept.sort { ($0.area * Double($0.confidence)) > ($1.area * Double($1.confidence)) }
        return kept
    }

    /// 以人脸框中心按 `radiusMultiplier` (默认 1.35x 头肩半径，总边长 2.7x 脸宽) 裁切正方形头肩特写供 CaFormer 显微镜复审
    public nonisolated static func cropExpandedFacePatch(
        from cgImage: CGImage,
        box: DetectedAnimeFaceBox,
        radiusMultiplier: Double = 1.35
    ) -> CGImage? {
        let imgW = Double(cgImage.width)
        let imgH = Double(cgImage.height)
        guard imgW >= 16, imgH >= 16 else { return nil }

        let baseSpan = max(box.width, box.height)
        let side = min(min(imgW, imgH), max(24.0, baseSpan * radiusMultiplier * 2.0))
        let half = side * 0.5

        var x0 = box.centerX - half
        var y0 = box.centerY - half
        if x0 < 0 { x0 = 0 }
        if y0 < 0 { y0 = 0 }
        if x0 + side > imgW { x0 = max(0.0, imgW - side) }
        if y0 + side > imgH { y0 = max(0.0, imgH - side) }

        let cropRect = CGRect(
            x: floor(x0),
            y: floor(y0),
            width: min(imgW - floor(x0), ceil(side)),
            height: min(imgH - floor(y0), ceil(side))
        )
        guard cropRect.width >= 16, cropRect.height >= 16 else { return nil }
        return cgImage.cropping(to: cropRect)
    }

    /// 严格对齐 `Kaloscope 3.0` 官方预处理：短边等比缩放至 512，居中裁切 512×512，ImageNet mean/std 归一化为 NCHW
    public nonisolated static func renderKaloscopeCenterCrop512(from cgImage: CGImage) -> [Float]? {
        let dim = Int(kaloscopeInputDim)
        let srcW = Double(cgImage.width)
        let srcH = Double(cgImage.height)
        guard srcW > 0, srcH > 0 else { return nil }

        let scale = Double(dim) / min(srcW, srcH)
        let scaledW = max(dim, Int(round(srcW * scale)))
        let scaledH = max(dim, Int(round(srcH * scale)))
        let offsetX = (dim - scaledW) / 2
        let offsetY = (dim - scaledH) / 2

        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        var rgba = [UInt8](repeating: 0, count: dim * dim * 4)
        guard let ctx = CGContext(
            data: &rgba,
            width: dim,
            height: dim,
            bitsPerComponent: 8,
            bytesPerRow: dim * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }

        ctx.interpolationQuality = .high
        ctx.draw(cgImage, in: CGRect(x: offsetX, y: offsetY, width: scaledW, height: scaledH))

        let pixelCount = dim * dim
        var planar = [Float](repeating: 0, count: 3 * pixelCount)
        let gOffset = pixelCount
        let bOffset = pixelCount * 2
        let inv255: Float = 1.0 / 255.0
        let invStdR: Float = 1.0 / imageNetStd.0
        let invStdG: Float = 1.0 / imageNetStd.1
        let invStdB: Float = 1.0 / imageNetStd.2

        for i in 0..<pixelCount {
            let base = i * 4
            planar[i] = (Float(rgba[base]) * inv255 - imageNetMean.0) * invStdR
            planar[gOffset + i] = (Float(rgba[base + 1]) * inv255 - imageNetMean.1) * invStdG
            planar[bOffset + i] = (Float(rgba[base + 2]) * inv255 - imageNetMean.2) * invStdB
        }
        return planar
    }

    // MARK: - 像素级几何构图、单调白底立绘与光影笔触细腻度纯函数检测器

    public nonisolated static func analyzePixelCraftAndStandee(from cgImage: CGImage) -> PixelCraftMetrics {
        let dim = 96
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else {
            return PixelCraftMetrics(standeeMonotoneRisk: 0, pixelRichnessScore: 0.60, isHarmoniousMinimalistWallpaper: false)
        }
        var rgba = [UInt8](repeating: 0, count: dim * dim * 4)
        guard let ctx = CGContext(
            data: &rgba,
            width: dim,
            height: dim,
            bitsPerComponent: 8,
            bytesPerRow: dim * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return PixelCraftMetrics(standeeMonotoneRisk: 0, pixelRichnessScore: 0.60, isHarmoniousMinimalistWallpaper: false)
        }
        ctx.interpolationQuality = .medium
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: dim, height: dim))

        func pixelAt(_ x: Int, _ y: Int) -> (r: Double, g: Double, b: Double, lum: Double, sat: Double) {
            let off = (y * dim + x) * 4
            let r = Double(rgba[off]) / 255.0
            let g = Double(rgba[off + 1]) / 255.0
            let b = Double(rgba[off + 2]) / 255.0
            let lum = 0.2126 * r + 0.7152 * g + 0.0722 * b
            let maxC = max(r, max(g, b))
            let minC = min(r, min(g, b))
            let sat = maxC > 0.001 ? (maxC - minC) / maxC : 0.0
            return (r, g, b, lum, sat)
        }

        // 1. 检测外围 5 个背景扇区（顶带、左上、右上、左中侧、右中侧）是否为死白/死灰单调空白底
        let borderRegions: [(Range<Int>, Range<Int>)] = [
            (16..<80, 0..<9),   // 顶部横带
            (0..<16, 0..<24),   // 左上角
            (80..<96, 0..<24),  // 右上角
            (0..<10, 24..<70),  // 左侧腰带
            (86..<96, 24..<70)  // 右侧腰带
        ]

        var monotoneSectorCount = 0
        var starkWhiteGreySectorCount = 0
        var borderSectorColors: [(r: Double, g: Double, b: Double)] = []

        for (xRange, yRange) in borderRegions {
            var count = 0.0
            var rSum = 0.0, gSum = 0.0, bSum = 0.0, lumSum = 0.0, satSum = 0.0
            var lumSqSum = 0.0
            for y in yRange {
                for x in xRange {
                    let p = pixelAt(x, y)
                    rSum += p.r; gSum += p.g; bSum += p.b
                    lumSum += p.lum; satSum += p.sat
                    lumSqSum += p.lum * p.lum
                    count += 1.0
                }
            }
            guard count > 0 else { continue }
            let meanLum = lumSum / count
            let meanSat = satSum / count
            let variance = max(0.0, lumSqSum / count - meanLum * meanLum)
            let stdLum = sqrt(variance)
            borderSectorColors.append((rSum / count, gSum / count, bSum / count))

            if stdLum < 0.024 {
                monotoneSectorCount += 1
                if (meanLum >= 0.87 && meanSat <= 0.07) || (meanSat <= 0.045 && meanLum >= 0.42) {
                    starkWhiteGreySectorCount += 1
                }
            }
        }

        // 检查各背景扇区本身是否几乎完全同色（单色纯白/纯灰画布背景）
        var uniformBackdropCanvas = false
        if borderSectorColors.count >= 4 {
            let ref = borderSectorColors[0]
            let matchingSectors = borderSectorColors.filter { c in
                abs(c.r - ref.r) + abs(c.g - ref.g) + abs(c.b - ref.b) < 0.075
            }.count
            uniformBackdropCanvas = (matchingSectors >= 4)
        }

        // 2. 统计中心主体区方差以及全图微梯度光影平滑度 vs 生硬粗糙跳跃
        var centerLumSum = 0.0, centerLumSqSum = 0.0, centerCount = 0.0
        for y in 20..<78 {
            for x in 22..<74 {
                let p = pixelAt(x, y)
                centerLumSum += p.lum
                centerLumSqSum += p.lum * p.lum
                centerCount += 1.0
            }
        }
        let centerMean = centerLumSum / max(1.0, centerCount)
        let centerStd = sqrt(max(0.0, centerLumSqSum / max(1.0, centerCount) - centerMean * centerMean))

        var colorBuckets = Set<Int>()
        colorBuckets.reserveCapacity(512)
        var smoothShadingPairs = 0
        var harshJaggedPairs = 0
        var flatIdenticalPairs = 0
        var starkWhitePixelCount = 0
        var outerRingWhiteCount = 0
        var outerRingTotalCount = 0
        var totalPairs = 0

        for y in 0..<(dim - 1) {
            for x in 0..<(dim - 1) {
                let p = pixelAt(x, y)
                let isStarkWhite = (p.lum >= 0.94 && p.sat <= 0.04)
                if isStarkWhite {
                    starkWhitePixelCount += 1
                }
                if x < 16 || x >= 79 || y < 14 || y >= 81 {
                    outerRingTotalCount += 1
                    if isStarkWhite {
                        outerRingWhiteCount += 1
                    }
                }
                let qx = pixelAt(x + 1, y)
                let qy = pixelAt(x, y + 1)

                let bucketKey = (min(15, Int(p.r * 16.0)) << 8) | (min(15, Int(p.g * 16.0)) << 4) | min(15, Int(p.b * 16.0))
                colorBuckets.insert(bucketKey)

                for q in [qx, qy] {
                    totalPairs += 1
                    let diff = (abs(p.r - q.r) + abs(p.g - q.g) + abs(p.b - q.b)) / 3.0
                    if diff < 0.0045 {
                        flatIdenticalPairs += 1
                    } else if diff <= 0.085 {
                        smoothShadingPairs += 1
                    } else if diff >= 0.30 {
                        harshJaggedPairs += 1
                    }
                }
            }
        }

        let invPairs = 1.0 / Double(max(1, totalPairs))
        let smoothRatio = Double(smoothShadingPairs) * invPairs
        let flatRatio = Double(flatIdenticalPairs) * invPairs
        let harshRatio = Double(harshJaggedPairs) * invPairs
        let paletteRichness = min(1.0, Double(colorBuckets.count) / 340.0)

        let isMinimalist = (monotoneSectorCount >= 4 && centerStd < 0.055 && harshRatio < 0.012)

        // 立绘风险判定：四周背景全是同一纯白/纯灰单色画布，而中间孤立站着高反差主体（典型未画背景立绘/草稿）
        var standeeRisk = 0.0
        if !isMinimalist && centerStd >= 0.09 {
            if monotoneSectorCount >= 4 && uniformBackdropCanvas {
                standeeRisk = 0.58 + Double(starkWhiteGreySectorCount) * 0.09
            } else if starkWhiteGreySectorCount >= 3 && uniformBackdropCanvas {
                standeeRisk = 0.54
            }
            // 若同时超过 52% 的相邻像素完全死平无任何光影过渡，立绘/简笔画风险进一步放大
            if flatRatio > 0.52 && standeeRisk > 0.35 {
                standeeRisk += (flatRatio - 0.52) * 0.65
            }
            // 拦截外圈加了细黑框伪装、实则画面大面积或外围环带留死白的单调立绘与大白框图
            let starkWhiteRatio = Double(starkWhitePixelCount) / Double(max(1, (dim - 1) * (dim - 1)))
            let outerWhiteRatio = Double(outerRingWhiteCount) / Double(max(1, outerRingTotalCount))
            if starkWhiteRatio >= 0.28 || outerWhiteRatio >= 0.40 {
                standeeRisk = max(standeeRisk, 0.62 + min(0.25, max(starkWhiteRatio - 0.28, outerWhiteRatio - 0.40) * 0.8))
            }
        }

        // 光影笔触细腻度：奖励平滑中间调光影过渡与丰富和谐色阶，惩罚死平大色块 + 突兀粗糙硬锯齿线
        let shadingQuality = min(1.0, smoothRatio / 0.52)
        let flatPenalty = max(0.0, (flatRatio - 0.50) * 0.85)
        let harshPenalty = max(0.0, (harshRatio - 0.035) * 2.2)
        let richness = max(0.05, min(1.0, shadingQuality * 0.55 + paletteRichness * 0.45 - flatPenalty - harshPenalty))

        return PixelCraftMetrics(
            standeeMonotoneRisk: min(1.0, standeeRisk),
            pixelRichnessScore: isMinimalist ? max(richness, 0.62) : richness,
            isHarmoniousMinimalistWallpaper: isMinimalist
        )
    }

    // MARK: - 归档解压与校验辅助工具

    private nonisolated static func extractDylibFromArchive(
        archiveURL: URL,
        stagingDir: URL,
        destinationDylibURL: URL
    ) throws {
        let extractDir = stagingDir.appendingPathComponent("ort_extracted", isDirectory: true)
        try? FileManager.default.removeItem(at: extractDir)
        try FileManager.default.createDirectory(at: extractDir, withIntermediateDirectories: true)

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        proc.arguments = ["-xzf", archiveURL.path, "-C", extractDir.path]
        try proc.run()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0,
              let enumerator = FileManager.default.enumerator(
                  at: extractDir,
                  includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey]
              ) else {
            throw NSError(domain: "AnimeQualityAndStyleService", code: -14, userInfo: [NSLocalizedDescriptionKey: "解压 ONNX Runtime 失败"])
        }

        var foundDylib: URL?
        for case let fileURL as URL in enumerator {
            let name = fileURL.lastPathComponent
            if name.hasPrefix("libonnxruntime.") && name.hasSuffix(".dylib"),
               let vals = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
               vals.isRegularFile == true && vals.isSymbolicLink != true {
                foundDylib = fileURL
                break
            }
        }
        guard let sourceDylib = foundDylib else {
            throw NSError(domain: "AnimeQualityAndStyleService", code: -15, userInfo: [NSLocalizedDescriptionKey: "归档内未找到 libonnxruntime 动态库"])
        }

        try? FileManager.default.removeItem(at: destinationDylibURL)
        try FileManager.default.moveItem(at: sourceDylib, to: destinationDylibURL)
        try? FileManager.default.removeItem(at: extractDir)
    }

    private nonisolated static func computeSHA256(for fileURL: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        var hasher = SHA256()
        while autoreleasepool(invoking: {
            let chunk = try? handle.read(upToCount: 1024 * 1024)
            if let data = chunk, !data.isEmpty {
                hasher.update(data: data)
                return true
            }
            return false
        }) {}
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private nonisolated static func directorySizeBytes(at url: URL) -> Int64 {
        guard let enumerator = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]
        ) else { return 0 }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            if let vals = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
               vals.isRegularFile == true,
               let s = vals.fileSize {
                total += Int64(s)
            }
        }
        return total
    }
}

// MARK: - 独立流式进度下载器

private final class QualityModelDownloader: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let destination: URL
    private let onProgress: @Sendable (Int64) -> Void
    private var continuation: CheckedContinuation<Void, Error>?
    private let lock = NSLock()
    private var moveError: Error?

    private init(destination: URL, onProgress: @escaping @Sendable (Int64) -> Void) {
        self.destination = destination
        self.onProgress = onProgress
    }

    static func download(
        from url: URL,
        to destination: URL,
        onProgress: @escaping @Sendable (Int64) -> Void
    ) async throws {
        let delegate = QualityModelDownloader(destination: destination, onProgress: onProgress)
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 40
        config.timeoutIntervalForResource = 3600
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        var request = URLRequest(url: url)
        request.setValue("AuraWall/1.0 (macOS; AestheticStyle Fetcher)", forHTTPHeaderField: "User-Agent")
        let task = session.downloadTask(with: request)

        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                delegate.setContinuation(cont)
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    private func setContinuation(_ cont: CheckedContinuation<Void, Error>) {
        lock.lock()
        self.continuation = cont
        lock.unlock()
    }

    private func finish(with result: Result<Void, Error>) {
        lock.lock()
        let cont = self.continuation
        self.continuation = nil
        lock.unlock()
        switch result {
        case .success: cont?.resume()
        case .failure(let err): cont?.resume(throwing: err)
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        onProgress(totalBytesWritten)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        if let httpResp = downloadTask.response as? HTTPURLResponse,
           !(200...299).contains(httpResp.statusCode) {
            lock.lock()
            moveError = NSError(
                domain: "QualityModelDownloader",
                code: httpResp.statusCode,
                userInfo: [NSLocalizedDescriptionKey: "HTTP \(httpResp.statusCode)"]
            )
            lock.unlock()
            return
        }
        do {
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: location, to: destination)
        } catch {
            lock.lock()
            moveError = error
            lock.unlock()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let err = error {
            finish(with: .failure(err))
            return
        }
        lock.lock()
        let mErr = moveError
        lock.unlock()
        if let mErr = mErr {
            finish(with: .failure(mErr))
        } else {
            finish(with: .success(()))
        }
    }
}
