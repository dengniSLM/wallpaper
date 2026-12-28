import Foundation
import CoreGraphics
import ImageIO
import CryptoKit
import Accelerate
import CONNXRuntimeBridge

// MARK: - 单图端侧画功美学质检、像素构图适格性与 256 维纯画风特征记录

public struct VisualQualityAndStyleRecord: Codable, Equatable, Sendable {
    /// 综合画功与美学完成度得分 (0.0 ... 1.0；< 0.48 代表笔触稚嫩、涂鸦草稿或质感粗糙，>= 0.65 代表商业插画级精细质感)
    public let aestheticScore: Float
    /// 是否由专精 ConvNeXt-V2 美学模型 (`skytnt/anime-aesthetic`) 推理产出（用于模型安装后自动升级旧启发式缓存）
    public let hasDedicatedAestheticModel: Bool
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
        updatedAt: Date = Date()
    ) {
        self.aestheticScore = max(0.0, min(1.0, aestheticScore))
        self.hasDedicatedAestheticModel = hasDedicatedAestheticModel
        self.amateurOrStandeeRisk = max(0.0, min(1.0, amateurOrStandeeRisk))
        self.extremeProportionRisk = max(0.0, min(1.0, extremeProportionRisk))
        self.styleVector256 = styleVector256
        self.sparseArtistStyle = sparseArtistStyle
        self.updatedAt = updatedAt
    }

    /// 综合考量画功低分与草稿/立绘风险后的有效作品工艺水准 (0.0 ... 1.0)
    public var effectiveCraftQuality: Double {
        let base = Double(aestheticScore)
        let penalty = Double(amateurOrStandeeRisk) * (hasDedicatedAestheticModel ? 0.22 : 0.38)
        return max(0.0, min(1.0, base - penalty))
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
    public let sampledCount: Int

    public init(
        animeCraftHardFloor: Double = 0.50,
        libraryMedianAesthetic: Double = 0.68,
        styleCentroids256: [[Float]] = [],
        sparseArtistCentroids: [[Int: Float]] = [],
        sampledCount: Int = 0
    ) {
        self.animeCraftHardFloor = animeCraftHardFloor
        self.libraryMedianAesthetic = libraryMedianAesthetic
        self.styleCentroids256 = styleCentroids256
        self.sparseArtistCentroids = sparseArtistCentroids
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

// MARK: - 端侧二次元画功美学质检 (ConvNeXt-V2) 与纯画风解耦编码 (Kaloscope 3.0 DINOv3) 核心服务

public actor AnimeQualityAndStyleService {
    public static let shared = AnimeQualityAndStyleService()

    public static let aestheticInputDim: Int32 = 768
    public static let kaloscopeInputDim: Int32 = 512
    public static let styleEmbeddingDim: Int = 256
    public static let estimatedTotalMB: Double = 268.2

    // 微软官方 ONNX Runtime v1.32.0 macOS arm64 签名动态库（优先零拷贝共享 CamieV2 已安装的 dylib）
    private static let ortReleaseArchiveURL = "https://github.com/microsoft/onnxruntime/releases/download/v1.32.0/onnxruntime-osx-arm64-1.32.0.tgz"
    private static let ortReleaseSHA256 = "8ddca23f532b9d4fbb279ba9b08dab6c0ac94fdc9aec2eb44a1db7049216c043"
    private static let ortArchiveApproxBytes: Int64 = 38_721_388

    // 1. skytnt/anime-aesthetic (ConvNeXt-V2 768px 连续画功美学评分模型，107.0 MB)
    private static let aestheticLocalFilename = "anime-aesthetic.onnx"
    private static let aestheticRemoteURLs: [String] = [
        "https://huggingface.co/skytnt/anime-aesthetic/resolve/main/model.onnx",
        "https://hf-mirror.com/skytnt/anime-aesthetic/resolve/main/model.onnx"
    ]
    private static let aestheticSHA256 = "2ba57a7a71f57d453133e77059183cf4266aa28bce8c034f65cc658118371fef"
    private static let aestheticApproxBytes: Int64 = 112_193_244

    // 2. Kaloscope 3.0 (DINOv3 ViT-B/16 256-D L2 纯画风嵌入模型，161.2 MB)
    private static let kaloscopeLocalFilename = "kaloscope3-style.onnx"
    private static let kaloscopeRemoteURLs: [String] = [
        "https://huggingface.co/Mooshie/kaloscope-web/resolve/main/kaloscope3_v1_artist_web.onnx",
        "https://hf-mirror.com/Mooshie/kaloscope-web/resolve/main/kaloscope3_v1_artist_web.onnx"
    ]
    private static let kaloscopeSHA256 = "6085bde6d76d241e4ff288efd0d02e3e80d526228d3222d457d9997a79955c85"
    private static let kaloscopeApproxBytes: Int64 = 169_079_820

    private static let imageNetMean: (Float, Float, Float) = (0.485, 0.456, 0.406)
    private static let imageNetStd: (Float, Float, Float) = (0.229, 0.224, 0.225)

    private struct SendableRunnerHandle: @unchecked Sendable {
        let ptr: OpaquePointer
    }

    // MARK: - 运行时会话与持久化特征缓存状态

    private var aestheticRunner: SendableRunnerHandle?
    private var kaloscopeRunner: SendableRunnerHandle?
    private var activeInferenceCount: Int = 0
    private var idleUnloadTask: Task<Void, Never>?
    private var activeDownloadTask: Task<Void, Never>?
    private let idleUnloadNanoseconds: UInt64 = 15_000_000_000

    private var statusListeners: [UUID: @Sendable (WDTaggerModelStatus) -> Void] = [:]
    private var currentStatus: WDTaggerModelStatus = .notInstalled
    private var hasTriggeredAutoSilentDownload: Bool = false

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

    private nonisolated static var aestheticModelURL: URL {
        modelStorageDirectory.appendingPathComponent(aestheticLocalFilename)
    }

    private nonisolated static var kaloscopeModelURL: URL {
        modelStorageDirectory.appendingPathComponent(kaloscopeLocalFilename)
    }

    public nonisolated static var isAestheticModelInstalled: Bool {
        resolvedDylibURL != nil && FileManager.default.fileExists(atPath: aestheticModelURL.path)
    }

    public nonisolated static var isKaloscopeModelInstalled: Bool {
        resolvedDylibURL != nil && FileManager.default.fileExists(atPath: kaloscopeModelURL.path)
    }

    public nonisolated static var isSuiteInstalledOnDisk: Bool {
        isAestheticModelInstalled && isKaloscopeModelInstalled
    }

    private var cacheFileURL: URL {
        StorageService.shared.recommendationsDirectory.appendingPathComponent("visual_quality_style_cache_v1.json")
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

    private func refreshReadyDiskStatusIfNeeded() {
        if case .downloading = currentStatus { return }
        if Self.isSuiteInstalledOnDisk {
            let size = Self.directorySizeBytes(at: Self.modelStorageDirectory)
            let loaded = (aestheticRunner != nil || kaloscopeRunner != nil)
            currentStatus = .ready(diskSizeBytes: size, isLoadedInMemory: loaded)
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
            updateStatus(.ready(diskSizeBytes: size, isLoadedInMemory: aestheticRunner != nil || kaloscopeRunner != nil))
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
        updateStatus(.notInstalled)
    }

    private func performDownloadFlow() async {
        let baseDir = Self.modelStorageDirectory
        let stagingDir = baseDir.appendingPathComponent("staging", isDirectory: true)
        try? FileManager.default.removeItem(at: stagingDir)
        try? FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)

        // 若 CamieV2 已安装过 libonnxruntime.dylib，直接本地链接/复制共享，免去 38MB 重复下载
        if !FileManager.default.fileExists(atPath: Self.localDylibURL.path),
           FileManager.default.fileExists(atPath: CamieTaggerService.sharedDylibFileURL.path) {
            try? FileManager.default.linkItem(at: CamieTaggerService.sharedDylibFileURL, to: Self.localDylibURL)
            if !FileManager.default.fileExists(atPath: Self.localDylibURL.path) {
                try? FileManager.default.copyItem(at: CamieTaggerService.sharedDylibFileURL, to: Self.localDylibURL)
            }
        }

        let needOrt = (Self.resolvedDylibURL == nil)
        let needAesthetic = !FileManager.default.fileExists(atPath: Self.aestheticModelURL.path)
        let needKaloscope = !FileManager.default.fileExists(atPath: Self.kaloscopeModelURL.path)

        let totalExpectedBytes =
            (needOrt ? Self.ortArchiveApproxBytes : 0) +
            (needAesthetic ? Self.aestheticApproxBytes : 0) +
            (needKaloscope ? Self.kaloscopeApproxBytes : 0)
        let totalMB = max(1.0, Double(totalExpectedBytes) / (1024.0 * 1024.0))
        var completedBytes: Int64 = 0

        updateStatus(.downloading(
            progress: 0.01,
            downloadedMB: 0,
            totalMB: totalMB,
            stageText: "正在准备画功美学质检与 Kaloscope 纯画风引擎..."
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

            if needAesthetic {
                try Task.checkCancellation()
                let stagedAesthetic = stagingDir.appendingPathComponent(Self.aestheticLocalFilename)
                let baseBefore = completedBytes
                try await downloadWithMirrorFallback(
                    urls: Self.aestheticRemoteURLs,
                    expectedSHA256: Self.aestheticSHA256,
                    destination: stagedAesthetic
                ) { [weak self] written in
                    let cur = baseBefore + written
                    let mb = Double(cur) / (1024.0 * 1024.0)
                    let pct = min(0.96, max(0.02, Double(cur) / Double(max(1, totalExpectedBytes)) * 0.96))
                    Task {
                        await self?.updateStatus(.downloading(
                            progress: pct,
                            downloadedMB: min(mb, totalMB),
                            totalMB: totalMB,
                            stageText: "正在下载 (1/2) ConvNeXt-V2 二次元画功美学质检模型..."
                        ))
                    }
                }
                try? FileManager.default.removeItem(at: Self.aestheticModelURL)
                try FileManager.default.moveItem(at: stagedAesthetic, to: Self.aestheticModelURL)
                completedBytes += Self.aestheticApproxBytes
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
                            stageText: "正在下载 (2/2) Kaloscope 3.0 纯画风 256 维嵌入引擎..."
                        ))
                    }
                }
                try? FileManager.default.removeItem(at: Self.kaloscopeModelURL)
                try FileManager.default.moveItem(at: stagedKaloscope, to: Self.kaloscopeModelURL)
                completedBytes += Self.kaloscopeApproxBytes
            }

            try? FileManager.default.removeItem(at: stagingDir)
            cachedBaseline = nil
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

    private func ensureAestheticRunnerLoaded() -> SendableRunnerHandle? {
        if let existing = aestheticRunner { return existing }
        guard let dylib = Self.resolvedDylibURL,
              FileManager.default.fileExists(atPath: Self.aestheticModelURL.path) else {
            return nil
        }
        var errBuf = [CChar](repeating: 0, count: 512)
        let threads = max(2, min(4, ProcessInfo.processInfo.activeProcessorCount / 2))
        guard let ptr = aura_ort_create_named_runner(
            dylib.path,
            Self.aestheticModelURL.path,
            "score",
            Int32(threads),
            &errBuf,
            errBuf.count
        ) else {
            return nil
        }
        let handle = SendableRunnerHandle(ptr: ptr)
        self.aestheticRunner = handle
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
        // 显式指定仅计算 "style" (256 维画风向量)，使 ORT 自动剪枝 44,129 维画师分类大矩阵提升吞吐率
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

    private func scheduleIdleUnloadTimer() {
        idleUnloadTask?.cancel()
        guard (aestheticRunner != nil || kaloscopeRunner != nil), activeInferenceCount == 0 else { return }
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
        if let a = aestheticRunner {
            aestheticRunner = nil
            aura_ort_destroy_runner(a.ptr)
            releasedAny = true
        }
        if let k = kaloscopeRunner {
            kaloscopeRunner = nil
            aura_ort_destroy_runner(k.ptr)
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
        // 若此前仅缓存了无专精模型的启发式分数，而此刻专精模型已安装就绪，则触发重评升级
        if !hit.hasDedicatedAestheticModel && Self.isAestheticModelInstalled {
            return nil
        }
        if hit.styleVector256 == nil && Self.isKaloscopeModelInstalled {
            return nil
        }
        return hit
    }

    // MARK: - 单图端侧全维画功、构图、比例与纯画风评估主入口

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
        let aesHandle = ensureAestheticRunnerLoaded()
        let kaloHandle = ensureKaloscopeRunnerLoaded()

        if aesHandle != nil || kaloHandle != nil {
            idleUnloadTask?.cancel()
            activeInferenceCount += 1
        }
        defer {
            if aesHandle != nil || kaloHandle != nil {
                activeInferenceCount = max(0, activeInferenceCount - 1)
                if activeInferenceCount == 0 {
                    scheduleIdleUnloadTimer()
                }
            }
        }

        let dedicatedPair: (aesthetic: Float?, style256: [Float]?) = await Task.detached(priority: .utility) {
            var aesScore: Float? = nil
            if let aRunner = aesHandle,
               let nchw768 = Self.renderAestheticPad768(from: cgImage) {
                var outVal: Float = 0.0
                var errBuf = [CChar](repeating: 0, count: 256)
                let rc = nchw768.withUnsafeBufferPointer { inBuf -> Int32 in
                    guard let base = inBuf.baseAddress else { return -1 }
                    return aura_ort_run_square_nchw(aRunner.ptr, Self.aestheticInputDim, base, &outVal, 1, &errBuf, errBuf.count)
                }
                if rc == 0 && outVal.isFinite {
                    aesScore = max(0.0, min(1.0, outVal))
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

            return (aesScore, styleVec)
        }.value

        // 当专精美学模型尚未就绪，或需要对无标签二次元候选执行视觉级畸形身体比例复核时，按需调用本机已安装的 Camie-Tagger-v2
        var camieSignals: CamieCraftAndProportionSignals? = nil
        let shouldConsultCamie = CamieTaggerService.isModelInstalledOnDisk && (
            runCamieProportionCheck || dedicatedPair.aesthetic == nil || dedicatedPair.style256 == nil
        )
        if shouldConsultCamie {
            camieSignals = await CamieTaggerService.shared.predict(
                cgImage: cgImage,
                characterThreshold: 0.55,
                copyrightThreshold: 0.52
            )?.camieCraftSignals
        }

        let resolvedAesthetic: Float
        let usedDedicatedAesthetic: Bool
        if let dedicated = dedicatedPair.aesthetic {
            usedDedicatedAesthetic = true
            // 若 Camie 同时发现了明显未完成草稿信号，做轻度协同修正
            if let cs = camieSignals, cs.amateurSketchRisk >= 0.55 {
                resolvedAesthetic = max(0.0, dedicated - Float(cs.amateurSketchRisk) * 0.16)
            } else {
                resolvedAesthetic = dedicated
            }
        } else if let cs = camieSignals {
            usedDedicatedAesthetic = false
            let combined =
                cs.craftsmanshipScore * 0.44 +
                cs.proArtistAffinity * 0.24 +
                cs.modernEraScore * 0.16 +
                pixelCraft.pixelRichnessScore * 0.16 -
                cs.amateurSketchRisk * 0.34
            resolvedAesthetic = Float(max(0.05, min(0.96, combined)))
        } else {
            usedDedicatedAesthetic = false
            let fallback = pixelCraft.pixelRichnessScore * 0.82 + (1.0 - pixelCraft.standeeMonotoneRisk) * 0.18
            resolvedAesthetic = Float(max(0.08, min(0.92, fallback)))
        }

        let combinedAmateurStandeeRisk = Float(max(
            pixelCraft.standeeMonotoneRisk,
            camieSignals?.amateurSketchRisk ?? 0.0
        ))
        let proportionRisk = Float(camieSignals?.extremeProportionRisk ?? 0.0)

        let record = VisualQualityAndStyleRecord(
            aestheticScore: resolvedAesthetic,
            hasDedicatedAestheticModel: usedDedicatedAesthetic,
            amateurOrStandeeRisk: combinedAmateurStandeeRisk,
            extremeProportionRisk: proportionRisk,
            styleVector256: dedicatedPair.style256,
            sparseArtistStyle: camieSignals?.sparseArtistStyleWeights,
            updatedAt: Date()
        )

        if let key = cacheKey?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty {
            recordCache[key] = record
            scheduleCachePersistence()
        }
        return record
    }

    /// 从本地文件 URL 一步硬件降采样至 768px 并执行全维画功与纯画风评估（严守 SF_DATALESS 云盘安全与零原图全量解码红线）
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

        let downsampled: CGImage? = await Task.detached(priority: .utility) {
            let sourceOpts: [CFString: Any] = [kCGImageSourceShouldCache: false]
            guard let src = CGImageSourceCreateWithURL(url as CFURL, sourceOpts as CFDictionary) else {
                return nil
            }
            let thumbOpts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: 768
            ]
            return CGImageSourceCreateThumbnailAtIndex(src, 0, thumbOpts as CFDictionary)
        }.value

        guard let cg = downsampled else { return nil }
        return await evaluateImage(cgImage: cg, cacheKey: cacheKey, runCamieProportionCheck: runCamieProportionCheck)
    }

    // MARK: - 构建用户本地收藏图库「自体审美高地锚点」（画功底线 + 多中心 256-D 纯画风流形）

    public func buildOrRefreshPersonalBaseline(
        from anchorRefs: [LocalAestheticAnchorRef],
        maxSampleCount: Int = 20
    ) async -> PersonalAestheticBaseline {
        guard !anchorRefs.isEmpty else {
            return PersonalAestheticBaseline()
        }

        let sampleSlice = Array(anchorRefs.prefix(max(4, maxSampleCount)))
        let fingerprint = sampleSlice.map(\.contentKey).joined(separator: "|")
            + "::aes=\(Self.isAestheticModelInstalled)::kalo=\(Self.isKaloscopeModelInstalled)"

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

        // 画功硬底线：既吸收用户个人收藏高标准（P25 微留 0.03 容差），又坚守绝对反稚嫩红线 (>= 0.50)
        let absoluteMinFloor = Self.isAestheticModelInstalled ? 0.51 : 0.46
        let calibratedFloor = max(absoluteMinFloor, min(0.64, p25 - 0.03))

        let denseVectors = records.compactMap(\.styleVector256).filter { $0.count == Self.styleEmbeddingDim }
        let styleCentroids = Self.selectDiverseStyleCentroids(from: denseVectors, maxCentroids: 6)

        let sparseVectors = records.compactMap(\.sparseArtistStyle).filter { !$0.isEmpty }
        let sparseCentroids = Array(sparseVectors.prefix(8))

        let baseline = PersonalAestheticBaseline(
            animeCraftHardFloor: calibratedFloor,
            libraryMedianAesthetic: median,
            styleCentroids256: styleCentroids,
            sparseArtistCentroids: sparseCentroids,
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

        // 记录每个点到已选中心集合的「最大余弦相似度」，每次挑出与已选中心最不重复的新画风代表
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
            // 若剩余样本与现有某中心的画风余弦相似度全部 >= 0.88，说明流形已充分覆盖，无需冗余中心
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

    // MARK: - 硬件加速向量相似度与图像张量预处理纯函数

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

    /// 严格对齐 `skytnt/anime-aesthetic` 官方预处理：等比缩放长边至 768，居中黑边 (0,0,0) 填充，RGB 除以 255 转为 [0, 1] NCHW
    public nonisolated static func renderAestheticPad768(from cgImage: CGImage) -> [Float]? {
        let dim = Int(aestheticInputDim)
        let srcW = Double(cgImage.width)
        let srcH = Double(cgImage.height)
        guard srcW > 0, srcH > 0 else { return nil }

        let newW: Int
        let newH: Int
        if srcH > srcW {
            newH = dim
            newW = max(1, Int(Double(dim) * srcW / srcH))
        } else {
            newW = dim
            newH = max(1, Int(Double(dim) * srcH / srcW))
        }
        let padW = (dim - newW) / 2
        let padH = (dim - newH) / 2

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

        ctx.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: dim, height: dim))
        ctx.interpolationQuality = .high
        let cgPasteY = dim - padH - newH
        ctx.draw(cgImage, in: CGRect(x: padW, y: cgPasteY, width: newW, height: newH))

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
        return planar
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
        var totalPairs = 0

        for y in 0..<(dim - 1) {
            for x in 0..<(dim - 1) {
                let p = pixelAt(x, y)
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
