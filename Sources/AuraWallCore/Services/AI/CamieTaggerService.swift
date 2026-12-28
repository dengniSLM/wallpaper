import Foundation
import CoreGraphics
import CryptoKit
import CONNXRuntimeBridge

// MARK: - Camie-Tagger-v2 旗舰二次元角色（26,968）与游戏/番剧 IP（5,364）识别引擎

public actor CamieTaggerService {
    public static let shared = CamieTaggerService()

    public static let inputDimension = 512
    public static let totalClasses = 70_527
    public static let estimatedTotalMB: Double = 796.8

    /// ImageNet 归一化均值与标准差（严格对齐 Camie-Tagger-v2 官方 onnx_inference.py）
    private static let imageNetMean: (Float, Float, Float) = (0.485, 0.456, 0.406)
    private static let imageNetStd: (Float, Float, Float) = (0.229, 0.224, 0.225)
    /// 官方指定留白填充色 RGB(124, 116, 104)
    private static let padColorRGB: (UInt8, UInt8, UInt8) = (124, 116, 104)

    /// 微软官方 ONNX Runtime macOS arm64 签名动态库发布源与固定 SHA-256
    private static let ortReleaseArchiveURL = "https://github.com/microsoft/onnxruntime/releases/download/v1.32.0/onnxruntime-osx-arm64-1.32.0.tgz"
    private static let ortReleaseSHA256 = "8ddca23f532b9d4fbb279ba9b08dab6c0ac94fdc9aec2eb44a1db7049216c043"
    private static let ortArchiveApproxBytes: Int64 = 38_721_388

    /// HuggingFace 主源与国内镜像双源自动容灾
    private static let camieMirrorBaseURLs: [String] = [
        "https://huggingface.co/Camais03/camie-tagger-v2/resolve/main",
        "https://hf-mirror.com/Camais03/camie-tagger-v2/resolve/main"
    ]

    private static let metadataRelativePath = "camie-tagger-v2-metadata.json"
    private static let metadataSHA256 = "de9f962eb0fd86b7e30d0af4e8c7990205200d70e955d8ecae60f87d14eae66b"
    private static let metadataApproxBytes: Int64 = 7_771_946

    private static let onnxRelativePath = "camie-tagger-v2.onnx"
    private static let onnxSHA256 = "ab0aaf253e3d546090001bec9bebc776c354ab6800f442ab9167af87b4a953ac"
    private static let onnxApproxBytes: Int64 = 788_983_561

    private enum LabelCategory: UInt8, Sendable {
        case general = 0
        case character = 1
        case copyright = 2
        case rating = 3
        case artist = 4
        case meta = 5
        case year = 6
        case ignored = 7
    }

    private struct LabelSlot: Sendable {
        let name: String
        let category: LabelCategory
    }

    /// 包装 C 层不透明句柄以安全跨分离任务传递（生命周期由 Actor 的 activeInferenceCount 严格引用计数保护）
    private struct SendableRunnerHandle: @unchecked Sendable {
        let ptr: OpaquePointer
    }

    // MARK: - 内部运行时状态

    private var runnerHandle: SendableRunnerHandle?
    private var labelSlots: [LabelSlot] = []
    private var activeInferenceCount: Int = 0
    private var idleUnloadTask: Task<Void, Never>?
    private var activeDownloadTask: Task<Void, Never>?

    /// 队列空闲 15 秒后自动销毁 OrtSession 并卸载动态库，归零后台常驻内存
    private let idleUnloadNanoseconds: UInt64 = 15_000_000_000

    private var statusListeners: [UUID: @Sendable (WDTaggerModelStatus) -> Void] = [:]
    private var currentStatus: WDTaggerModelStatus = .notInstalled

    private init() {
        if Self.isModelInstalledOnDisk {
            let size = Self.directorySizeBytes(at: Self.modelStorageDirectory)
            self.currentStatus = .ready(diskSizeBytes: size, isLoadedInMemory: false)
        } else {
            self.currentStatus = .notInstalled
        }
    }

    // MARK: - 路径与状态管理

    public nonisolated static var modelStorageDirectory: URL {
        let dir = StorageService.shared.appSupportDirectory
            .appendingPathComponent("Models", isDirectory: true)
            .appendingPathComponent("CamieV2", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    public nonisolated static var sharedDylibFileURL: URL {
        dylibFileURL
    }

    public nonisolated static var sharedMetadataFileURL: URL {
        metadataFileURL
    }

    private nonisolated static var dylibFileURL: URL {
        modelStorageDirectory.appendingPathComponent("libonnxruntime.dylib")
    }

    private nonisolated static var metadataFileURL: URL {
        modelStorageDirectory.appendingPathComponent(metadataRelativePath)
    }

    private nonisolated static var onnxFileURL: URL {
        modelStorageDirectory.appendingPathComponent(onnxRelativePath)
    }

    public nonisolated static var isModelInstalledOnDisk: Bool {
        let fm = FileManager.default
        return fm.fileExists(atPath: dylibFileURL.path) &&
               fm.fileExists(atPath: metadataFileURL.path) &&
               fm.fileExists(atPath: onnxFileURL.path)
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
            currentStatus = .ready(diskSizeBytes: size, isLoadedInMemory: runnerHandle != nil)
        } else if case .ready = currentStatus {
            destroyLoadedRunnerIfIdle()
            currentStatus = .notInstalled
        }
    }

    // MARK: - 一键下载、SHA-256 校验与清理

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
        if Self.isModelInstalledOnDisk {
            let size = Self.directorySizeBytes(at: Self.modelStorageDirectory)
            updateStatus(.ready(diskSizeBytes: size, isLoadedInMemory: runnerHandle != nil))
        } else {
            updateStatus(.notInstalled)
        }
    }

    public func uninstallModel() {
        activeDownloadTask?.cancel()
        activeDownloadTask = nil
        idleUnloadTask?.cancel()
        destroyLoadedRunnerIfIdle()
        labelSlots.removeAll()
        try? FileManager.default.removeItem(at: Self.modelStorageDirectory)
        _ = Self.modelStorageDirectory
        updateStatus(.notInstalled)
    }

    private func performDownloadFlow() async {
        let baseDir = Self.modelStorageDirectory
        let stagingDir = baseDir.appendingPathComponent("staging", isDirectory: true)
        try? FileManager.default.removeItem(at: stagingDir)
        try? FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)

        let needOrt = !FileManager.default.fileExists(atPath: Self.dylibFileURL.path)
        let totalExpectedBytes = (needOrt ? Self.ortArchiveApproxBytes : 0) + Self.metadataApproxBytes + Self.onnxApproxBytes
        let totalMB = Double(totalExpectedBytes) / (1024.0 * 1024.0)
        var completedBytes: Int64 = 0

        updateStatus(.downloading(progress: 0.01, downloadedMB: 0, totalMB: totalMB, stageText: "正在准备 Camie-Tagger-v2 旗舰引擎下载..."))

        do {
            // 1. 按需下载并解压微软官方 ONNX Runtime 原生动态库
            if needOrt {
                try Task.checkCancellation()
                let archiveURL = stagingDir.appendingPathComponent("ort.tgz")
                guard let ortURL = URL(string: Self.ortReleaseArchiveURL) else {
                    throw NSError(domain: "CamieTaggerService", code: -10, userInfo: [NSLocalizedDescriptionKey: "运行时下载地址无效"])
                }

                let baseBeforeOrt = completedBytes
                try await CamieStreamingDownloader.download(from: ortURL, to: archiveURL) { [weak self] written in
                    let cur = baseBeforeOrt + written
                    let mb = Double(cur) / (1024.0 * 1024.0)
                    let pct = min(0.95, max(0.01, Double(cur) / Double(max(1, totalExpectedBytes)) * 0.96))
                    Task {
                        await self?.updateStatus(.downloading(
                            progress: pct,
                            downloadedMB: min(mb, totalMB),
                            totalMB: totalMB,
                            stageText: "正在下载 (1/3) ONNX Runtime Apple Silicon 加速引擎..."
                        ))
                    }
                }

                let actualOrtSHA = try Self.computeSHA256(for: archiveURL)
                guard actualOrtSHA.lowercased() == Self.ortReleaseSHA256 else {
                    throw NSError(domain: "CamieTaggerService", code: -11, userInfo: [NSLocalizedDescriptionKey: "ONNX Runtime SHA-256 校验未通过"])
                }

                try Self.extractDylibFromArchive(archiveURL: archiveURL, stagingDir: stagingDir, destinationDylibURL: Self.dylibFileURL)
                try? FileManager.default.removeItem(at: archiveURL)
                completedBytes += Self.ortArchiveApproxBytes
            }

            // 2. 下载并校验 camie-tagger-v2-metadata.json (70,527 维标签词表)
            try Task.checkCancellation()
            let stagedMetaURL = stagingDir.appendingPathComponent(Self.metadataRelativePath)
            let baseBeforeMeta = completedBytes
            try await downloadFromMirrorWithSHA256(
                relativePath: Self.metadataRelativePath,
                expectedSHA256: Self.metadataSHA256,
                destination: stagedMetaURL
            ) { [weak self] written in
                let cur = baseBeforeMeta + written
                let mb = Double(cur) / (1024.0 * 1024.0)
                let pct = min(0.96, max(0.02, Double(cur) / Double(max(1, totalExpectedBytes)) * 0.96))
                Task {
                    await self?.updateStatus(.downloading(
                        progress: pct,
                        downloadedMB: min(mb, totalMB),
                        totalMB: totalMB,
                        stageText: "正在下载 (2/3) 70,527 维角色与作品词表..."
                    ))
                }
            }
            completedBytes += Self.metadataApproxBytes

            // 3. 下载并校验 camie-tagger-v2.onnx (旗舰 ViT + Cross-Attention 精炼权重)
            try Task.checkCancellation()
            let stagedOnnxURL = stagingDir.appendingPathComponent(Self.onnxRelativePath)
            let baseBeforeOnnx = completedBytes
            try await downloadFromMirrorWithSHA256(
                relativePath: Self.onnxRelativePath,
                expectedSHA256: Self.onnxSHA256,
                destination: stagedOnnxURL
            ) { [weak self] written in
                let cur = baseBeforeOnnx + written
                let mb = Double(cur) / (1024.0 * 1024.0)
                let pct = min(0.97, max(0.05, Double(cur) / Double(max(1, totalExpectedBytes)) * 0.97))
                Task {
                    await self?.updateStatus(.downloading(
                        progress: pct,
                        downloadedMB: min(mb, totalMB),
                        totalMB: totalMB,
                        stageText: "正在下载 (3/3) Camie-Tagger-v2 旗舰模型权重..."
                    ))
                }
            }

            try Task.checkCancellation()
            updateStatus(.downloading(
                progress: 0.99,
                downloadedMB: totalMB,
                totalMB: totalMB,
                stageText: "SHA-256 完整性校验全部通过，正在建立标签索引..."
            ))

            try? FileManager.default.removeItem(at: Self.metadataFileURL)
            try? FileManager.default.removeItem(at: Self.onnxFileURL)
            try FileManager.default.moveItem(at: stagedMetaURL, to: Self.metadataFileURL)
            try FileManager.default.moveItem(at: stagedOnnxURL, to: Self.onnxFileURL)
            try? FileManager.default.removeItem(at: stagingDir)

            self.labelSlots = try Self.parseMetadataSlots(at: Self.metadataFileURL)
            let finalSize = Self.directorySizeBytes(at: baseDir)
            updateStatus(.ready(diskSizeBytes: finalSize, isLoadedInMemory: false))
        } catch is CancellationError {
            try? FileManager.default.removeItem(at: stagingDir)
            refreshReadyDiskStatusIfNeeded()
        } catch {
            try? FileManager.default.removeItem(at: stagingDir)
            updateStatus(.failed(message: error.localizedDescription))
        }
    }

    private func downloadFromMirrorWithSHA256(
        relativePath: String,
        expectedSHA256: String,
        destination: URL,
        onProgress: @escaping @Sendable (Int64) -> Void
    ) async throws {
        var lastError: Error?
        for base in Self.camieMirrorBaseURLs {
            try Task.checkCancellation()
            guard let url = URL(string: "\(base)/\(relativePath)") else { continue }
            do {
                try await CamieStreamingDownloader.download(from: url, to: destination, onProgress: onProgress)
                let actual = try Self.computeSHA256(for: destination)
                guard actual.lowercased() == expectedSHA256.lowercased() else {
                    try? FileManager.default.removeItem(at: destination)
                    throw NSError(
                        domain: "CamieTaggerService",
                        code: -12,
                        userInfo: [NSLocalizedDescriptionKey: "SHA-256 校验未通过 (\(relativePath))"]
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
            domain: "CamieTaggerService",
            code: -13,
            userInfo: [NSLocalizedDescriptionKey: "下载失败，请检查网络连接后重试"]
        )
    }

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
        guard proc.terminationStatus == 0 else {
            throw NSError(domain: "CamieTaggerService", code: -14, userInfo: [NSLocalizedDescriptionKey: "解压 ONNX Runtime 归档失败"])
        }

        // 查找解压出的 libonnxruntime.<ver>.dylib 实体文件
        guard let enumerator = FileManager.default.enumerator(
            at: extractDir,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey]
        ) else {
            throw NSError(domain: "CamieTaggerService", code: -15, userInfo: [NSLocalizedDescriptionKey: "未能枚举解压目录"])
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
            throw NSError(domain: "CamieTaggerService", code: -16, userInfo: [NSLocalizedDescriptionKey: "归档中未找到 libonnxruntime 动态库"])
        }

        try? FileManager.default.removeItem(at: destinationDylibURL)
        try FileManager.default.moveItem(at: sourceDylib, to: destinationDylibURL)
        try? FileManager.default.removeItem(at: extractDir)
    }

    // MARK: - 按需加载、推理与 15 秒静默卸载零常驻内存

    public func predict(
        cgImage: CGImage,
        characterThreshold: Double = 0.50,
        copyrightThreshold: Double = 0.49
    ) async -> WDTaggerPrediction? {
        guard Self.isModelInstalledOnDisk else { return nil }
        guard let handle = ensureRunnerLoaded() else { return nil }
        let slotsSnapshot = self.labelSlots
        guard !slotsSnapshot.isEmpty else { return nil }

        idleUnloadTask?.cancel()
        activeInferenceCount += 1
        defer {
            activeInferenceCount = max(0, activeInferenceCount - 1)
            if activeInferenceCount == 0 {
                scheduleIdleUnloadTimer()
            }
        }

        return await Task.detached(priority: .utility) {
            guard let nchw = Self.renderImageNetNormalized512(from: cgImage) else {
                return nil
            }
            return Self.executeInference(
                handle: handle,
                slots: slotsSnapshot,
                inputNCHW: nchw,
                characterThreshold: characterThreshold,
                copyrightThreshold: copyrightThreshold
            )
        }.value
    }

    private func ensureRunnerLoaded() -> SendableRunnerHandle? {
        if let existing = runnerHandle, !labelSlots.isEmpty {
            return existing
        }
        guard Self.isModelInstalledOnDisk else { return nil }

        do {
            if labelSlots.isEmpty {
                labelSlots = try Self.parseMetadataSlots(at: Self.metadataFileURL)
            }
            var errBuf = [CChar](repeating: 0, count: 512)
            // 为每个并发推理分配适度算子内线程（配合 ImageAnalyzer 并发队列，4 线程可吃满 Apple Silicon 性能核且避免过度竞争）
            let threads = max(2, min(4, ProcessInfo.processInfo.activeProcessorCount / 2))
            guard let rawPtr = aura_ort_create_runner(
                Self.dylibFileURL.path,
                Self.onnxFileURL.path,
                Int32(threads),
                &errBuf,
                errBuf.count
            ) else {
                return nil
            }

            let wrapped = SendableRunnerHandle(ptr: rawPtr)
            self.runnerHandle = wrapped
            let size = Self.directorySizeBytes(at: Self.modelStorageDirectory)
            updateStatus(.ready(diskSizeBytes: size, isLoadedInMemory: true))
            return wrapped
        } catch {
            return nil
        }
    }

    private func scheduleIdleUnloadTimer() {
        idleUnloadTask?.cancel()
        guard runnerHandle != nil, activeInferenceCount == 0 else { return }

        let delay = idleUnloadNanoseconds
        idleUnloadTask = Task {
            try? await Task.sleep(nanoseconds: delay)
            guard !Task.isCancelled else { return }
            if self.activeInferenceCount == 0 {
                self.destroyLoadedRunnerIfIdle()
            }
        }
    }

    private func destroyLoadedRunnerIfIdle() {
        guard activeInferenceCount == 0, let handle = runnerHandle else { return }
        runnerHandle = nil
        aura_ort_destroy_runner(handle.ptr)
        if Self.isModelInstalledOnDisk {
            let size = Self.directorySizeBytes(at: Self.modelStorageDirectory)
            updateStatus(.ready(diskSizeBytes: size, isLoadedInMemory: false))
        }
    }

    // MARK: - 底层预处理、C 桥接调用与 70,527 维极速 Sigmoid 后处理

    private nonisolated static func executeInference(
        handle: SendableRunnerHandle,
        slots: [LabelSlot],
        inputNCHW: [Float],
        characterThreshold: Double,
        copyrightThreshold: Double
    ) -> WDTaggerPrediction? {
        let outDim = max(totalClasses, Int(aura_ort_output_dimension(handle.ptr)))
        var logits = [Float](repeating: -20.0, count: outDim)
        var errBuf = [CChar](repeating: 0, count: 512)

        let rc = inputNCHW.withUnsafeBufferPointer { inBuf -> Int32 in
            logits.withUnsafeMutableBufferPointer { outBuf -> Int32 in
                guard let inBase = inBuf.baseAddress, let outBase = outBuf.baseAddress else { return -1 }
                return aura_ort_run_camie_512(
                    handle.ptr,
                    inBase,
                    outBase,
                    outDim,
                    &errBuf,
                    errBuf.count
                )
            }
        }
        guard rc == 0 else { return nil }

        let limit = min(slots.count, logits.count)
        // Sigmoid(x) >= 0.08 等价于 x >= ln(0.08 / 0.92) = -2.442347，零 exp 开销跳过绝大部分低分维度
        let minLogitGate: Float = -2.44235
        // 画师流派风格与年代响应采样门控（Sigmoid(-3.35) ≈ 0.034，用于提取跨画师流派软分布与年代期望）
        let styleLogitGate: Float = -3.35

        var generalScores: [String: Double] = [:]
        var bestCharByChinese: [String: WDTaggerCharacterHit] = [:]
        var bestCopByChinese: [String: WDTaggerCharacterHit] = [:]
        var ratingScores: [String: Double] = [:]

        var topArtists: [(idx: Int, prob: Float)] = []
        topArtists.reserveCapacity(24)
        var yearWeightedSum: Double = 0.0
        var yearProbSum: Double = 0.0
        var metaScores: [String: Double] = [:]

        for idx in 0..<limit {
            let logit = logits[idx]
            guard logit >= styleLogitGate else { continue }
            let slot = slots[idx]
            if slot.category == .ignored { continue }

            if slot.category == .artist {
                let prob = Float(1.0 / (1.0 + exp(-Double(logit))))
                if topArtists.count < 20 {
                    topArtists.append((idx, prob))
                    if topArtists.count == 20 {
                        topArtists.sort { $0.prob > $1.prob }
                    }
                } else if let last = topArtists.last, prob > last.prob {
                    topArtists[topArtists.count - 1] = (idx, prob)
                    topArtists.sort { $0.prob > $1.prob }
                }
                continue
            }

            if slot.category == .year {
                let prob = 1.0 / (1.0 + exp(-Double(logit)))
                if slot.name.hasPrefix("year_"), let yr = Int(slot.name.dropFirst(5)), yr >= 2000 && yr <= 2030 {
                    yearWeightedSum += Double(yr) * prob
                    yearProbSum += prob
                }
                continue
            }

            guard logit >= minLogitGate else { continue }
            let prob = 1.0 / (1.0 + exp(-Double(logit)))
            switch slot.category {
            case .general:
                generalScores[slot.name] = prob
            case .character:
                if prob >= characterThreshold {
                    let zhName = AnimeTagKnowledgeBase.translateCharacterTag(slot.name)
                    // 合并同一角色的原皮与换装形态（如 illustrious_(azur_lane) 与茶会皮肤均译为“光辉”，取最高置信度）
                    if let prev = bestCharByChinese[zhName] {
                        if prob > prev.confidence {
                            bestCharByChinese[zhName] = WDTaggerCharacterHit(rawTag: slot.name, chineseName: zhName, confidence: prob)
                        }
                    } else {
                        bestCharByChinese[zhName] = WDTaggerCharacterHit(rawTag: slot.name, chineseName: zhName, confidence: prob)
                    }
                }
            case .copyright:
                if prob >= copyrightThreshold,
                   let zhCop = AnimeTagKnowledgeBase.translateCopyrightTag(slot.name) {
                    if let prev = bestCopByChinese[zhCop] {
                        if prob > prev.confidence {
                            bestCopByChinese[zhCop] = WDTaggerCharacterHit(rawTag: slot.name, chineseName: zhCop, confidence: prob)
                        }
                    } else {
                        bestCopByChinese[zhCop] = WDTaggerCharacterHit(rawTag: slot.name, chineseName: zhCop, confidence: prob)
                    }
                }
            case .rating:
                let normalizedKey = slot.name.hasPrefix("rating_") ? String(slot.name.dropFirst(7)) : slot.name
                ratingScores[normalizedKey] = prob
                ratingScores[slot.name] = prob
            case .meta:
                metaScores[slot.name] = prob
            case .artist, .year, .ignored:
                break
            }
        }

        let craftSignals = deriveCraftAndProportionSignals(
            generalScores: generalScores,
            metaScores: metaScores,
            topArtists: topArtists,
            yearWeightedSum: yearWeightedSum,
            yearProbSum: yearProbSum
        )

        let sortedChars = bestCharByChinese.values.sorted { $0.confidence > $1.confidence }
        let sortedCops = bestCopByChinese.values.sorted { $0.confidence > $1.confidence }

        return WDTaggerPrediction(
            generalScores: generalScores,
            characterHits: Array(sortedChars.prefix(4)),
            copyrightHits: Array(sortedCops.prefix(2)),
            ratingScores: ratingScores,
            camieCraftSignals: craftSignals,
            isAsymmetricUncalibratedModel: true
        )
    }

    /// 从 Camie-Tagger-v2 原始激活中综合评估画功成熟度、现代商业光影质感及极端畸形比例风险
    private nonisolated static func deriveCraftAndProportionSignals(
        generalScores: [String: Double],
        metaScores: [String: Double],
        topArtists: [(idx: Int, prob: Float)],
        yearWeightedSum: Double,
        yearProbSum: Double
    ) -> CamieCraftAndProportionSignals {
        // 1. 画风年代精致度：2021~2024 现代清透光影得高分，2005~2013 古早生硬涂色降分
        let modernEraScore: Double = {
            guard yearProbSum >= 0.08 else { return 0.66 }
            let expectedYear = yearWeightedSum / yearProbSum
            let normalized = (expectedYear - 2011.0) / (2023.5 - 2011.0)
            return max(0.12, min(1.0, normalized))
        }()

        // 2. 知名画师流派契合度与 L2 稀疏画风指纹（新手两月稚嫩练习稿往往无法激活任何成熟商业画师流派）
        let sortedTop = topArtists.sorted { $0.prob > $1.prob }
        let peakArtist = Double(sortedTop.first?.prob ?? 0)
        let top5Sum = Double(sortedTop.prefix(5).reduce(Float(0)) { $0 + $1.prob })
        let proArtistAffinity = max(0.0, min(1.0, peakArtist * 1.15 + top5Sum * 0.42))

        var sparseStyle: [Int: Float] = [:]
        var normSq: Float = 0
        for item in sortedTop {
            let w = sqrt(max(0, item.prob))
            normSq += w * w
            sparseStyle[item.idx] = w
        }
        if normSq > 1e-6 {
            let invNorm = 1.0 / sqrt(normSq)
            for k in sparseStyle.keys {
                sparseStyle[k, default: 0] *= invNorm
            }
        }

        // 3. 商业插画级完成度正向信号
        func score(_ key: String) -> Double {
            max(generalScores[key] ?? 0, metaScores[key] ?? 0)
        }
        let proPositive = max(
            score("official_art"),
            score("official_wallpaper"),
            score("key_visual"),
            score("game_cg"),
            score("promotional_art")
        )
        let lightingAndScene = min(
            1.0,
            score("scenery") * 0.45 +
            score("depth_of_field") * 0.42 +
            score("backlighting") * 0.36 +
            score("dappled_sunlight") * 0.35 +
            score("chromatic_aberration") * 0.25 +
            score("lens_flare") * 0.25 +
            score("no_lineart") * 0.28 +
            score("watercolor_(medium)") * 0.26 +
            score("painting_(medium)") * 0.28 +
            score("incredibly_absurdres") * 0.30 +
            score("absurdres") * 0.18
        )
        let craftsmanship = max(0.0, min(1.0, 0.28 + proPositive * 0.45 + lightingAndScene * 0.42 + proArtistAffinity * 0.24 + (modernEraScore - 0.5) * 0.25))

        // 4. 稚嫩草稿、速涂、简陋白底立绘风险
        let hardSketch = max(
            score("sketch"),
            score("unfinished"),
            score("doodles"),
            score("doodle_inset"),
            score("lineart") * 0.90,
            score("speech_bubble") * 1.15,
            score("thought_bubble") * 1.15,
            score("comic") * 1.15,
            score("4koma") * 1.25,
            score("white_border") * 1.05,
            score("microsoft_paint_(medium)"),
            score("tegaki_draw_and_tweet")
        )
        let monochromeFlat = max(score("monochrome"), score("greyscale")) * 0.85
        let plainStandee = max(
            score("simple_background") * 0.82,
            score("white_background") * 0.92,
            score("transparent_background") * 0.85
        )
        let lowTechQuality = max(score("lowres"), score("jpeg_artifacts") * 0.75)
        // 若是官方原画立绘则适度宽容背景简约，若是低成熟度同人摸鱼 + 白底/草稿则严厉拉高风险
        let standeeMitigation = proPositive >= 0.55 ? 0.65 : 1.0
        let rawAmateur = max(hardSketch, monochromeFlat, plainStandee * standeeMitigation, lowTechQuality)
        let lowMaturityPenalty = (proArtistAffinity < 0.10 && modernEraScore < 0.45 && lightingAndScene < 0.12) ? 0.26 : 0.0
        let amateurRisk = max(0.0, min(1.0, rawAmateur + lowMaturityPenalty))

        // 5. 极端畸形夸张身体比例与人体崩坏风险（精准狙击 gigantic_breasts / 超夸张巨臀 / bad_proportions，绝不误伤正常协调性感身材！）
        let giganticBreasts = score("gigantic_breasts")
        let extremeHugeBreasts = score("huge_breasts") >= 0.66 ? (score("huge_breasts") - 0.40) * 1.35 : 0.0
        let extremeHugeAss = score("huge_ass") >= 0.46 ? (score("huge_ass") - 0.22) * 1.48 : 0.0
        let headlessOrganCloseup = (max(score("ass_focus"), score("butt_focus")) >= 0.58 && score("close-up") >= 0.35) ? 0.72 : 0.0
        let anatomyCollapse = max(score("bad_anatomy"), score("bad_proportions"), score("absurdly_fat_mons")) * 1.25

        let proportionRisk = max(
            0.0,
            min(1.0, max(giganticBreasts * 1.45, extremeHugeBreasts, extremeHugeAss, headlessOrganCloseup, anatomyCollapse))
        )

        return CamieCraftAndProportionSignals(
            modernEraScore: modernEraScore,
            proArtistAffinity: proArtistAffinity,
            craftsmanshipScore: craftsmanship,
            amateurSketchRisk: amateurRisk,
            extremeProportionRisk: proportionRisk,
            sparseArtistStyleWeights: sparseStyle
        )
    }

    /// 严格对齐 Camie-Tagger-v2 官方预处理：保持长宽比缩放至 512x512，ImageNet 均值色 RGB(124,116,104) 居中填充，再执行 ImageNet 均值方差归一化
    public nonisolated static func renderImageNetNormalized512(from cgImage: CGImage) -> [Float]? {
        let dim = inputDimension
        let srcW = Double(cgImage.width)
        let srcH = Double(cgImage.height)
        guard srcW > 0, srcH > 0 else { return nil }

        let aspect = srcW / srcH
        let newW: Int
        let newH: Int
        if aspect > 1.0 {
            newW = dim
            newH = max(1, Int(Double(newW) / aspect))
        } else {
            newH = dim
            newW = max(1, Int(Double(newH) * aspect))
        }
        let pasteX = (dim - newW) / 2
        let pasteY = (dim - newH) / 2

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

        ctx.setFillColor(
            red: CGFloat(padColorRGB.0) / 255.0,
            green: CGFloat(padColorRGB.1) / 255.0,
            blue: CGFloat(padColorRGB.2) / 255.0,
            alpha: 1.0
        )
        ctx.fill(CGRect(x: 0, y: 0, width: dim, height: dim))
        ctx.interpolationQuality = .high
        // CoreGraphics 坐标系原点在左下，调整 Y 使粘贴位置与 PIL (左上原点) 严格等价
        let cgPasteY = dim - pasteY - newH
        ctx.draw(cgImage, in: CGRect(x: pasteX, y: cgPasteY, width: newW, height: newH))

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
            let rNorm = (Float(rgba[base]) * inv255 - imageNetMean.0) * invStdR
            let gNorm = (Float(rgba[base + 1]) * inv255 - imageNetMean.1) * invStdG
            let bNorm = (Float(rgba[base + 2]) * inv255 - imageNetMean.2) * invStdB
            planar[i] = rNorm
            planar[gOffset + i] = gNorm
            planar[bOffset + i] = bNorm
        }

        return planar
    }

    // MARK: - 元数据 JSON 解析与磁盘校验工具

    private nonisolated static func parseMetadataSlots(at url: URL) throws -> [LabelSlot] {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let datasetInfo = root["dataset_info"] as? [String: Any],
              let tagMapping = datasetInfo["tag_mapping"] as? [String: Any],
              let idxToTag = tagMapping["idx_to_tag"] as? [String: String],
              let tagToCat = tagMapping["tag_to_category"] as? [String: String] else {
            throw NSError(domain: "CamieTaggerService", code: -20, userInfo: [NSLocalizedDescriptionKey: "Camie 元数据 JSON 格式无法解析"])
        }

        let maxIdx = idxToTag.keys.compactMap(Int.init).max() ?? (totalClasses - 1)
        let count = max(idxToTag.count, maxIdx + 1)
        var slots = Array(repeating: LabelSlot(name: "", category: .ignored), count: count)

        for (idxStr, rawName) in idxToTag {
            guard let idx = Int(idxStr), idx >= 0 && idx < count else { continue }
            let catStr = tagToCat[rawName] ?? "general"
            let cat: LabelCategory
            switch catStr {
            case "general": cat = .general
            case "character": cat = .character
            case "copyright": cat = .copyright
            case "rating": cat = .rating
            case "artist": cat = .artist
            case "meta": cat = .meta
            case "year": cat = .year
            default: cat = .ignored
            }
            slots[idx] = LabelSlot(name: rawName.lowercased(), category: cat)
        }
        return slots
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

// MARK: - 实时进度流式下载器

private final class CamieStreamingDownloader: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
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
        let delegate = CamieStreamingDownloader(destination: destination, onProgress: onProgress)
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 40
        config.timeoutIntervalForResource = 3600
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        var request = URLRequest(url: url)
        request.setValue("AuraWall/1.0 (macOS; CamieTagger Fetcher)", forHTTPHeaderField: "User-Agent")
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
                domain: "CamieStreamingDownloader",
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
