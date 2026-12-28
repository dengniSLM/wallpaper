import Foundation
import CoreGraphics
import CoreML
import CryptoKit

// MARK: - WD-SwinV2-Tagger-v3 模型状态与推理输出结构

public enum WDTaggerModelStatus: Sendable, Equatable {
    case notInstalled
    case downloading(progress: Double, downloadedMB: Double, totalMB: Double, stageText: String)
    case ready(diskSizeBytes: Int64, isLoadedInMemory: Bool)
    case failed(message: String)

    public var isReady: Bool {
        if case .ready = self { return true }
        return false
    }

    public var isDownloading: Bool {
        if case .downloading = self { return true }
        return false
    }
}

public struct WDTaggerCharacterHit: Sendable, Equatable {
    public let rawTag: String
    public let chineseName: String
    public let confidence: Double

    public init(rawTag: String, chineseName: String, confidence: Double) {
        self.rawTag = rawTag
        self.chineseName = chineseName
        self.confidence = confidence
    }
}

/// Camie-Tagger-v2 零额外耗时派生的画功完成度、年代精致度、画师流派指纹与畸形身体比例风险信号
public struct CamieCraftAndProportionSignals: Sendable, Equatable, Codable {
    /// 现代商业渲染年代倾向 (0.0 ... 1.0，偏好 2020-2024 细腻光影，压制古早生硬画风)
    public let modernEraScore: Double
    /// 在 7,007 位知名画师分类器上的成熟流派响应强度 (0.0 ... 1.0，稚嫩新手涂鸦响应极低)
    public let proArtistAffinity: Double
    /// 商业成图、精细场景与光影层次正向得分 (0.0 ... 1.0)
    public let craftsmanshipScore: Double
    /// 稚嫩草稿、未完成速涂、简陋白底立绘风险 (0.0 ... 1.0)
    public let amateurSketchRisk: Double
    /// 极端畸形夸张身体比例与人体结构崩坏风险 (0.0 ... 1.0，靶向超巨乳/巨臀/bad_proportions，不误伤正常协调丰满比例)
    public let extremeProportionRisk: Double
    /// L2 归一化的 Top-20 画师流派稀疏向量（供 Kaloscope 未就绪时零等待计算纯画风余弦相似度）
    public let sparseArtistStyleWeights: [Int: Float]

    public init(
        modernEraScore: Double = 0.65,
        proArtistAffinity: Double = 0.50,
        craftsmanshipScore: Double = 0.55,
        amateurSketchRisk: Double = 0.0,
        extremeProportionRisk: Double = 0.0,
        sparseArtistStyleWeights: [Int: Float] = [:]
    ) {
        self.modernEraScore = max(0.0, min(1.0, modernEraScore))
        self.proArtistAffinity = max(0.0, min(1.0, proArtistAffinity))
        self.craftsmanshipScore = max(0.0, min(1.0, craftsmanshipScore))
        self.amateurSketchRisk = max(0.0, min(1.0, amateurSketchRisk))
        self.extremeProportionRisk = max(0.0, min(1.0, extremeProportionRisk))
        self.sparseArtistStyleWeights = sparseArtistStyleWeights
    }
}

public struct WDTaggerPrediction: Sendable {
    /// 所有概率 >= 0.08 的通用标签得分（key 为原始小写 snake_case 标签名）
    public let generalScores: [String: Double]
    /// 命中的角色识别结果（已按置信度从高到低排序）
    public let characterHits: [WDTaggerCharacterHit]
    /// 命中的原作游戏/番剧 IP 作品识别结果（Camie-Tagger-v2 原生支持 5,364 部作品）
    public let copyrightHits: [WDTaggerCharacterHit]
    /// 分级得分（general / sensitive / questionable / explicit）
    public let ratingScores: [String: Double]
    /// Camie-Tagger-v2 顺带提取的画功精细度、画师风格指纹与畸形比例检测信号（不影响可见壁纸标签）
    public let camieCraftSignals: CamieCraftAndProportionSignals?
    /// 是否来自采用 Asymmetric Loss 训练的未校准长尾多标签模型（Camie-v2 为 true，其背景底噪显著高于 BCE 校准的 WD-SwinV2）
    public let isAsymmetricUncalibratedModel: Bool

    public init(
        generalScores: [String: Double],
        characterHits: [WDTaggerCharacterHit],
        copyrightHits: [WDTaggerCharacterHit] = [],
        ratingScores: [String: Double],
        camieCraftSignals: CamieCraftAndProportionSignals? = nil,
        isAsymmetricUncalibratedModel: Bool = false
    ) {
        self.generalScores = generalScores
        self.characterHits = characterHits
        self.copyrightHits = copyrightHits
        self.ratingScores = ratingScores
        self.camieCraftSignals = camieCraftSignals
        self.isAsymmetricUncalibratedModel = isAsymmetricUncalibratedModel
    }
}

// MARK: - WD-SwinV2-Tagger-v3 原生 CoreML 按需加载、微批推理与空闲零内存驻留服务

public actor WDTaggerService {
    public static let shared = WDTaggerService()

    /// 模型固定批次与输入分辨率（严格对齐 alastorid/WD-SwinV2-Tagger-v3-CoreML 融合图签名）
    public static let fixedBatchSize = 8
    public static let inputDimension = 448
    public static let estimatedTotalMB: Double = 273.4

    private struct PinnedRemoteFile: Sendable {
        let relativePath: String
        let sha256: String
        let approxBytes: Int64
    }

    /// 官方 manifest.json 固定的 SHA-256 清单
    private static let pinnedFiles: [PinnedRemoteFile] = [
        PinnedRemoteFile(
            relativePath: "wd-tagger-labels.csv",
            sha256: "298633d94d0031d2081c0893f29c82eab7f0df00b08483ba8f29d1e979441217",
            approxBytes: 304_000
        ),
        PinnedRemoteFile(
            relativePath: "WDTagger.mlpackage/Manifest.json",
            sha256: "c6813a53b4d39c37de9dda503c54ca7c4a844cd2aa766ad39a9d46acabfaa4e6",
            approxBytes: 620
        ),
        PinnedRemoteFile(
            relativePath: "WDTagger.mlpackage/executorch_debug_handle_mapping.json",
            sha256: "0b6f3bb32290dd58dc755aa3513f6b2902338ddfe3fc580345afd39a29ea4c32",
            approxBytes: 120
        ),
        PinnedRemoteFile(
            relativePath: "WDTagger.mlpackage/Data/com.apple.CoreML/model.mlmodel",
            sha256: "a5751b6514a0b9fa484d21c3fa9fd9a51b7b1f48bd07f9568a9e3f5338237841",
            approxBytes: 98_000
        ),
        PinnedRemoteFile(
            relativePath: "WDTagger.mlpackage/Data/com.apple.CoreML/weights/weight.bin",
            sha256: "c54ce7a321be9403ab45bc9891350c6dcd4d616a9bc67ef2475fb8e0a770f6c9",
            approxBytes: 286_314_000
        )
    ]

    /// HuggingFace 主源与国内高速镜像自动容灾源
    private static let mirrorBaseURLs: [String] = [
        "https://huggingface.co/alastorid/WD-SwinV2-Tagger-v3-CoreML/resolve/main",
        "https://hf-mirror.com/alastorid/WD-SwinV2-Tagger-v3-CoreML/resolve/main"
    ]

    private struct LabelMeta: Sendable {
        let name: String
        let category: Int // 0 = general, 4 = character, 9 = rating
    }

    private struct PendingInferenceItem {
        let planarRGB: [Float]
        let characterThreshold: Double
        let continuation: CheckedContinuation<WDTaggerPrediction?, Never>
    }

    // MARK: - 内部运行时状态

    private var loadedModel: MLModel?
    private var loadedLabels: [LabelMeta] = []
    private var inputFeatureName: String = "input"
    private var outputFeatureName: String = "output"

    private var pendingQueue: [PendingInferenceItem] = []
    private var batchFlushTask: Task<Void, Never>?
    private var isExecutingBatch: Bool = false
    private var idleUnloadTask: Task<Void, Never>?
    private var activeDownloadTask: Task<Void, Never>?

    /// 空闲自动释放模型的静默时长（默认 15 秒无新推理任务即释放 MLModel 归零常驻内存）
    private let idleUnloadNanoseconds: UInt64 = 15_000_000_000

    private var statusListeners: [UUID: @Sendable (WDTaggerModelStatus) -> Void] = [:]
    private var currentStatus: WDTaggerModelStatus = .notInstalled

    private init() {
        let dir = Self.modelStorageDirectory
        let compiledURL = dir.appendingPathComponent("WDTagger.mlmodelc", isDirectory: true)
        let labelsURL = dir.appendingPathComponent("wd-tagger-labels.csv")
        if FileManager.default.fileExists(atPath: compiledURL.path),
           FileManager.default.fileExists(atPath: labelsURL.path) {
            let size = Self.directorySizeBytes(at: dir)
            self.currentStatus = .ready(diskSizeBytes: size, isLoadedInMemory: false)
        } else {
            self.currentStatus = .notInstalled
        }
    }

    // MARK: - 路径与状态订阅

    public static var modelStorageDirectory: URL {
        let dir = StorageService.shared.appSupportDirectory
            .appendingPathComponent("Models", isDirectory: true)
            .appendingPathComponent("WDTaggerV3", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private var compiledModelURL: URL {
        Self.modelStorageDirectory.appendingPathComponent("WDTagger.mlmodelc", isDirectory: true)
    }

    private var labelsCSVURL: URL {
        Self.modelStorageDirectory.appendingPathComponent("wd-tagger-labels.csv")
    }

    /// 同步快速检查本地编译好的模型文件是否已存在（供非异步热路径判断是否走 CoreML 管线）
    public nonisolated static var isModelInstalledOnDisk: Bool {
        let dir = modelStorageDirectory
        let compiled = dir.appendingPathComponent("WDTagger.mlmodelc").path
        let labels = dir.appendingPathComponent("wd-tagger-labels.csv").path
        return FileManager.default.fileExists(atPath: compiled) && FileManager.default.fileExists(atPath: labels)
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
        if Self.isModelInstalledOnDisk {
            let size = Self.directorySizeBytes(at: Self.modelStorageDirectory)
            currentStatus = .ready(diskSizeBytes: size, isLoadedInMemory: loadedModel != nil)
        } else if case .ready = currentStatus {
            loadedModel = nil
            currentStatus = .notInstalled
        }
    }

    // MARK: - 按需一键下载、SHA-256 校验与本机 CoreML 编译

    public func startDownloadAndCompile() {
        if case .downloading = currentStatus { return }

        activeDownloadTask?.cancel()
        activeDownloadTask = Task {
            await performDownloadAndCompileFlow()
        }
    }

    public func cancelDownload() {
        activeDownloadTask?.cancel()
        activeDownloadTask = nil
        let stagingDir = Self.modelStorageDirectory.appendingPathComponent("staging", isDirectory: true)
        try? FileManager.default.removeItem(at: stagingDir)
        if Self.isModelInstalledOnDisk {
            let size = Self.directorySizeBytes(at: Self.modelStorageDirectory)
            updateStatus(.ready(diskSizeBytes: size, isLoadedInMemory: loadedModel != nil))
        } else {
            updateStatus(.notInstalled)
        }
    }

    /// 卸载内存中的模型并删除磁盘上的模型文件，立即释放 ~273 MB 磁盘空间
    public func uninstallModel() {
        activeDownloadTask?.cancel()
        activeDownloadTask = nil
        idleUnloadTask?.cancel()
        loadedModel = nil
        loadedLabels.removeAll()
        try? FileManager.default.removeItem(at: Self.modelStorageDirectory)
        _ = Self.modelStorageDirectory
        updateStatus(.notInstalled)
    }

    /// 立即手动释放内存中的 MLModel（保留磁盘已编译缓存）
    public func unloadModelFromMemoryNow() {
        idleUnloadTask?.cancel()
        idleUnloadTask = nil
        if loadedModel != nil {
            loadedModel = nil
            if Self.isModelInstalledOnDisk {
                let size = Self.directorySizeBytes(at: Self.modelStorageDirectory)
                updateStatus(.ready(diskSizeBytes: size, isLoadedInMemory: false))
            }
        }
    }

    private func performDownloadAndCompileFlow() async {
        let baseDir = Self.modelStorageDirectory
        let stagingDir = baseDir.appendingPathComponent("staging", isDirectory: true)
        try? FileManager.default.removeItem(at: stagingDir)
        try? FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)

        let totalExpectedBytes = Self.pinnedFiles.reduce(Int64(0)) { $0 + $1.approxBytes }
        let totalMB = Double(totalExpectedBytes) / (1024.0 * 1024.0)
        var completedBytes: Int64 = 0

        updateStatus(.downloading(progress: 0.01, downloadedMB: 0, totalMB: totalMB, stageText: "正在连接模型源..."))

        do {
            for (index, item) in Self.pinnedFiles.enumerated() {
                try Task.checkCancellation()

                // executorch_debug_handle_mapping.json 仅是导出元数据附属小文件，非编译必需
                let isOptionalDebugFile = item.relativePath.contains("executorch_debug_handle_mapping")
                let targetFileURL = stagingDir.appendingPathComponent(item.relativePath)
                try FileManager.default.createDirectory(
                    at: targetFileURL.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )

                let fileLabel = URL(fileURLWithPath: item.relativePath).lastPathComponent
                let baseCompleted = completedBytes

                do {
                    try await downloadFileWithFallback(
                        relativePath: item.relativePath,
                        expectedSHA256: isOptionalDebugFile ? nil : item.sha256,
                        destination: targetFileURL
                    ) { [weak self] currentFileBytes in
                        let currentTotal = baseCompleted + currentFileBytes
                        let mb = Double(currentTotal) / (1024.0 * 1024.0)
                        let pct = min(0.90, max(0.01, Double(currentTotal) / Double(max(1, totalExpectedBytes)) * 0.90))
                        let stage = "正在下载 (\(index + 1)/\(Self.pinnedFiles.count)) \(fileLabel)..."
                        Task {
                            await self?.updateStatus(.downloading(
                                progress: pct,
                                downloadedMB: min(mb, totalMB),
                                totalMB: totalMB,
                                stageText: stage
                            ))
                        }
                    }
                } catch {
                    if isOptionalDebugFile {
                        // 可选调试映射文件若远端省略则跳过，不影响 CoreML 编译
                        continue
                    } else {
                        throw error
                    }
                }

                completedBytes += item.approxBytes
            }

            try Task.checkCancellation()
            updateStatus(.downloading(
                progress: 0.93,
                downloadedMB: totalMB,
                totalMB: totalMB,
                stageText: "SHA-256 校验通过，正在为本机 Apple Silicon 编译硬件加速模型..."
            ))

            let stagedPackageURL = stagingDir.appendingPathComponent("WDTagger.mlpackage", isDirectory: true)
            let stagedLabelsURL = stagingDir.appendingPathComponent("wd-tagger-labels.csv")

            let tempCompiledURL = try await MLModel.compileModel(at: stagedPackageURL)

            let finalCompiledURL = self.compiledModelURL
            let finalLabelsURL = self.labelsCSVURL
            try? FileManager.default.removeItem(at: finalCompiledURL)
            try? FileManager.default.removeItem(at: finalLabelsURL)

            try FileManager.default.moveItem(at: tempCompiledURL, to: finalCompiledURL)
            try FileManager.default.moveItem(at: stagedLabelsURL, to: finalLabelsURL)
            try? FileManager.default.removeItem(at: stagingDir)

            // 预解析一次标签表确认格式有效
            self.loadedLabels = try Self.parseLabelsCSV(at: finalLabelsURL)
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

    private func downloadFileWithFallback(
        relativePath: String,
        expectedSHA256: String?,
        destination: URL,
        onProgress: @escaping @Sendable (Int64) -> Void
    ) async throws {
        var lastError: Error?

        for base in Self.mirrorBaseURLs {
            try Task.checkCancellation()
            guard let url = URL(string: "\(base)/\(relativePath)") else { continue }
            do {
                try await StreamingFileDownloader.download(from: url, to: destination, onProgress: onProgress)
                if let expected = expectedSHA256 {
                    let actual = try Self.computeSHA256(for: destination)
                    guard actual.lowercased() == expected.lowercased() else {
                        try? FileManager.default.removeItem(at: destination)
                        throw NSError(
                            domain: "WDTaggerService",
                            code: -2,
                            userInfo: [NSLocalizedDescriptionKey: "文件 SHA-256 完整性校验未通过 (\(URL(fileURLWithPath: relativePath).lastPathComponent))"]
                        )
                    }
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
            domain: "WDTaggerService",
            code: -1,
            userInfo: [NSLocalizedDescriptionKey: "模型下载失败，请检查网络连接后重试"]
        )
    }

    // MARK: - 按需加载、Batch=8 微批聚合推理与 15 秒空闲自动释放

    /// 对输入 CGImage 执行端侧 WD-SwinV2-v3 推理（若模型未安装则返回 nil，调用方自动回退至原生 Vision）
    public func predict(
        cgImage: CGImage,
        characterThreshold: Double = 0.52
    ) async -> WDTaggerPrediction? {
        guard Self.isModelInstalledOnDisk else { return nil }
        guard let planar = Self.renderPaddedRGB448(from: cgImage) else { return nil }

        return await withCheckedContinuation { continuation in
            let item = PendingInferenceItem(
                planarRGB: planar,
                characterThreshold: characterThreshold,
                continuation: continuation
            )
            pendingQueue.append(item)
            scheduleOrTriggerBatch()
        }
    }

    private func scheduleOrTriggerBatch() {
        idleUnloadTask?.cancel()

        if pendingQueue.count >= Self.fixedBatchSize && !isExecutingBatch {
            batchFlushTask?.cancel()
            batchFlushTask = nil
            Task { await drainBatches() }
            return
        }

        if batchFlushTask == nil && !isExecutingBatch {
            batchFlushTask = Task {
                // 等待 20ms 微窗口，将并发到达的多张图片自动凑成 1 个 Batch=8 一次性跑完 GPU
                try? await Task.sleep(nanoseconds: 20_000_000)
                guard !Task.isCancelled else { return }
                await self.drainBatches()
            }
        }
    }

    private func drainBatches() async {
        batchFlushTask = nil
        guard !isExecutingBatch else { return }
        isExecutingBatch = true
        defer {
            isExecutingBatch = false
            scheduleIdleUnloadTimer()
        }

        while !pendingQueue.isEmpty {
            let count = min(Self.fixedBatchSize, pendingQueue.count)
            let batchItems = Array(pendingQueue.prefix(count))
            pendingQueue.removeFirst(count)

            guard let (model, labels, inName, outName) = ensureModelLoaded() else {
                for item in batchItems {
                    item.continuation.resume(returning: nil)
                }
                continue
            }

            let frames = batchItems.map(\.planarRGB)
            let thresholds = batchItems.map(\.characterThreshold)

            // 在后台脱离 Actor 锁执行重算力 MLModel 推理，随后回到 Actor 分发结果
            let predictions = await Task.detached(priority: .utility) {
                Self.runCoreMLFixedBatch(
                    model: model,
                    labels: labels,
                    inputName: inName,
                    outputName: outName,
                    frames: frames,
                    characterThresholds: thresholds
                )
            }.value

            for (idx, item) in batchItems.enumerated() {
                let pred = idx < predictions.count ? predictions[idx] : nil
                item.continuation.resume(returning: pred)
            }
        }
    }

    private func ensureModelLoaded() -> (MLModel, [LabelMeta], String, String)? {
        if let existing = loadedModel, !loadedLabels.isEmpty {
            return (existing, loadedLabels, inputFeatureName, outputFeatureName)
        }
        guard Self.isModelInstalledOnDisk else { return nil }

        do {
            if loadedLabels.isEmpty {
                loadedLabels = try Self.parseLabelsCSV(at: labelsCSVURL)
            }
            let config = MLModelConfiguration()
            // 遵循 WD-SwinV2-Tagger-v3-CoreML 官方要求使用 CPU + GPU (MPSGraph 原生 4 维 SDPA 硬件加速)
            config.computeUnits = .cpuAndGPU
            let model = try MLModel(contentsOf: compiledModelURL, configuration: config)

            if let firstIn = model.modelDescription.inputDescriptionsByName.keys.first {
                inputFeatureName = firstIn
            }
            if let firstOut = model.modelDescription.outputDescriptionsByName.keys.first {
                outputFeatureName = firstOut
            }

            loadedModel = model
            let size = Self.directorySizeBytes(at: Self.modelStorageDirectory)
            updateStatus(.ready(diskSizeBytes: size, isLoadedInMemory: true))
            return (model, loadedLabels, inputFeatureName, outputFeatureName)
        } catch {
            return nil
        }
    }

    private func scheduleIdleUnloadTimer() {
        idleUnloadTask?.cancel()
        guard loadedModel != nil, pendingQueue.isEmpty, !isExecutingBatch else { return }

        let delay = idleUnloadNanoseconds
        idleUnloadTask = Task {
            try? await Task.sleep(nanoseconds: delay)
            guard !Task.isCancelled else { return }
            if self.pendingQueue.isEmpty && !self.isExecutingBatch && self.loadedModel != nil {
                self.loadedModel = nil
                if Self.isModelInstalledOnDisk {
                    let size = Self.directorySizeBytes(at: Self.modelStorageDirectory)
                    self.updateStatus(.ready(diskSizeBytes: size, isLoadedInMemory: false))
                }
            }
        }
    }

    // MARK: - 底层张量构造、推理与输出解码

    private nonisolated static func runCoreMLFixedBatch(
        model: MLModel,
        labels: [LabelMeta],
        inputName: String,
        outputName: String,
        frames: [[Float]],
        characterThresholds: [Double]
    ) -> [WDTaggerPrediction?] {
        guard !frames.isEmpty else { return [] }
        let dim = inputDimension
        let planeCount = 3 * dim * dim
        let shape: [NSNumber] = [
            NSNumber(value: fixedBatchSize),
            NSNumber(value: 3),
            NSNumber(value: dim),
            NSNumber(value: dim)
        ]

        guard let inputArray = try? MLMultiArray(shape: shape, dataType: .float32) else {
            return Array(repeating: nil, count: frames.count)
        }

        // 填充 [8, 3, 448, 448] 输入张量（不足 8 帧的尾批按模型规范复制最后一帧补齐）
        let dstPtr = inputArray.dataPointer.assumingMemoryBound(to: Float.self)
        let batchStride = inputArray.strides[0].intValue
        for b in 0..<fixedBatchSize {
            let srcFrame = frames[min(b, frames.count - 1)]
            guard srcFrame.count == planeCount else { continue }
            srcFrame.withUnsafeBufferPointer { srcBuf in
                guard let base = srcBuf.baseAddress else { return }
                dstPtr.advanced(by: b * batchStride).update(from: base, count: planeCount)
            }
        }

        guard let provider = try? MLDictionaryFeatureProvider(dictionary: [
            inputName: MLFeatureValue(multiArray: inputArray)
        ]),
        let outFeatures = try? model.prediction(from: provider),
        let outArray = outFeatures.featureValue(for: outputName)?.multiArrayValue else {
            return Array(repeating: nil, count: frames.count)
        }

        let labelCount = min(labels.count, outArray.shape.count >= 2 ? outArray.shape[1].intValue : labels.count)
        let strideB = outArray.strides.count >= 2 ? outArray.strides[0].intValue : labelCount
        let strideC = outArray.strides.count >= 2 ? outArray.strides[1].intValue : 1

        var results: [WDTaggerPrediction?] = []
        results.reserveCapacity(frames.count)

        for b in 0..<frames.count {
            let charThreshold = characterThresholds[b]
            var generalScores: [String: Double] = [:]
            var charHits: [WDTaggerCharacterHit] = []
            var ratingScores: [String: Double] = [:]

            for c in 0..<labelCount {
                let linearIdx = b * strideB + c * strideC
                let prob = readProbability(from: outArray, at: linearIdx)
                guard prob >= 0.08 else { continue }

                let meta = labels[c]
                switch meta.category {
                case 0:
                    generalScores[meta.name] = prob
                case 4:
                    if prob >= charThreshold {
                        let zhName = AnimeTagKnowledgeBase.translateCharacterTag(meta.name)
                        charHits.append(WDTaggerCharacterHit(
                            rawTag: meta.name,
                            chineseName: zhName,
                            confidence: prob
                        ))
                    }
                case 9:
                    ratingScores[meta.name] = prob
                default:
                    break
                }
            }

            charHits.sort { $0.confidence > $1.confidence }
            results.append(WDTaggerPrediction(
                generalScores: generalScores,
                characterHits: Array(charHits.prefix(4)),
                ratingScores: ratingScores
            ))
        }

        return results
    }

    private nonisolated static func readProbability(from array: MLMultiArray, at offset: Int) -> Double {
        switch array.dataType {
        case .float32:
            let ptr = array.dataPointer.assumingMemoryBound(to: Float.self)
            return Double(ptr[offset])
        case .float16:
            let ptr = array.dataPointer.assumingMemoryBound(to: UInt16.self)
            return Double(float16BitsToFloat(ptr[offset]))
        case .double:
            let ptr = array.dataPointer.assumingMemoryBound(to: Double.self)
            return ptr[offset]
        default:
            return array[offset].doubleValue
        }
    }

    private nonisolated static func float16BitsToFloat(_ bits: UInt16) -> Float {
        #if arch(arm64)
        return Float(Float16(bitPattern: bits))
        #else
        let sign = UInt32(bits & 0x8000) << 16
        let exp = Int((bits >> 10) & 0x1F)
        let mant = UInt32(bits & 0x03FF)
        if exp == 0 {
            if mant == 0 { return Float(bitPattern: sign) }
            var m = mant
            var e = -14
            while (m & 0x0400) == 0 {
                m <<= 1
                e -= 1
            }
            m &= 0x03FF
            let fExp = UInt32(e + 127) << 23
            return Float(bitPattern: sign | fExp | (m << 13))
        } else if exp == 31 {
            return Float(bitPattern: sign | 0x7F80_0000 | (mant << 13))
        } else {
            let fExp = UInt32(exp - 15 + 127) << 23
            return Float(bitPattern: sign | fExp | (mant << 13))
        }
        #endif
    }

    /// 按 WD-SwinV2 官方预处理规范：保持原图宽高比缩放到最大边 448，居中贴在纯白正方形画布，输出 NCHW 单帧 [3, 448, 448] RGB (0...255)
    public nonisolated static func renderPaddedRGB448(from cgImage: CGImage) -> [Float]? {
        let dim = inputDimension
        let srcW = Double(cgImage.width)
        let srcH = Double(cgImage.height)
        guard srcW > 0, srcH > 0 else { return nil }

        let scale = Double(dim) / max(srcW, srcH)
        let drawW = max(1.0, round(srcW * scale))
        let drawH = max(1.0, round(srcH * scale))
        let offsetX = floor((Double(dim) - drawW) * 0.5)
        let offsetY = floor((Double(dim) - drawH) * 0.5)

        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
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

        // 填充纯白底色（与 WD-Tagger 训练时透明/留白填充 pure white 一致）
        ctx.setFillColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: dim, height: dim))
        ctx.interpolationQuality = .high
        ctx.draw(cgImage, in: CGRect(x: offsetX, y: offsetY, width: drawW, height: drawH))

        let pixelCount = dim * dim
        var planar = [Float](repeating: 0, count: 3 * pixelCount)
        let gOffset = pixelCount
        let bOffset = pixelCount * 2

        for i in 0..<pixelCount {
            let base = i * 4
            planar[i] = Float(rgba[base])
            planar[gOffset + i] = Float(rgba[base + 1])
            planar[bOffset + i] = Float(rgba[base + 2])
        }
        return planar
    }

    // MARK: - CSV 解析与文件哈希工具

    private nonisolated static func parseLabelsCSV(at url: URL) throws -> [LabelMeta] {
        let content = try String(contentsOf: url, encoding: .utf8)
        let lines = content.split(whereSeparator: \.isNewline)
        guard lines.count > 1 else {
            throw NSError(domain: "WDTaggerService", code: -3, userInfo: [NSLocalizedDescriptionKey: "标签词表文件为空"])
        }

        var result: [LabelMeta] = []
        result.reserveCapacity(lines.count - 1)

        for line in lines.dropFirst() {
            let cols = line.split(separator: ",", omittingEmptySubsequences: false)
            guard cols.count >= 3 else { continue }
            let name = String(cols[1]).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let cat = Int(cols[2].trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
            result.append(LabelMeta(name: name, category: cat))
        }
        return result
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

// MARK: - 支持实时字节级进度回调的流式下载器

private final class StreamingFileDownloader: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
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
        let delegate = StreamingFileDownloader(destination: destination, onProgress: onProgress)
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 35
        config.timeoutIntervalForResource = 1800
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        var request = URLRequest(url: url)
        request.setValue("AuraWall/1.0 (macOS; CoreML Model Fetcher)", forHTTPHeaderField: "User-Agent")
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
        case .success:
            cont?.resume()
        case .failure(let err):
            cont?.resume(throwing: err)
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
                domain: "StreamingFileDownloader",
                code: httpResp.statusCode,
                userInfo: [NSLocalizedDescriptionKey: "HTTP \(httpResp.statusCode) (\(downloadTask.originalRequest?.url?.host ?? ""))"]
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
