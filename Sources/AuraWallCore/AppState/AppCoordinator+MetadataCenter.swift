import Foundation
import AppKit
import UniformTypeIdentifiers

// MARK: - AppCoordinator 元数据中心、跨目录/重命名自动关联与外部自建服务同步扩展

extension AppCoordinator {

    // MARK: - 状态刷新与启动静默引导

    /// 刷新元数据中心的可观测统计字段（供设置面板实时展示本地记忆数、Outbox 待推数与远端总数）
    public func refreshMetadataCenterObservableStats() {
        let snap = metadataCenter.syncMetadataSnapshot
        metadataCenterMemorizedCount = snap.localCount
        metadataCenterPendingOutboxCount = snap.outboxCount
        metadataCenterRemoteTotalCount = snap.remoteTotal
        metadataCenterLastSyncDate = snap.lastSyncDate

        if !externalMetadataCenterEnabled {
            metadataCenterSyncState = .localOnly
        } else if metadataCenterSyncState == .localOnly {
            metadataCenterSyncState = .idle
        }
    }

    /// 应用启动后静默建立存量图库与元数据中心的双向对齐，并按需开启外部数据中心定时增量同步
    internal func bootstrapMetadataCenterIntegration() {
        refreshMetadataCenterObservableStats()

        // 1. 优先同步已有 contentHash 的存量壁纸：已分析的沉淀入记忆库，未分析且记忆库已有的反向恢复
        var initialRecords: [WallpaperMetadataRecord] = []
        var restoredInMemory = false
        for wp in wallpapers {
            if let ch = wp.resolvedContentHash {
                if !wp.isAnalyzed, let remembered = metadataCenter.record(forContentHash: ch) {
                    if remembered.apply(to: wp, additiveMergeWithLocal: true) {
                        restoredInMemory = true
                    }
                } else if WallpaperMetadataRecord.hasValuableMetadata(wp) {
                    initialRecords.append(WallpaperMetadataRecord.from(
                        item: wp,
                        contentHash: ch,
                        deviceId: metadataCenter.deviceId
                    ))
                }
            }
        }
        if restoredInMemory {
            try? modelContext.save()
            bumpLibraryContentRevision()
        }
        if !initialRecords.isEmpty {
            _ = metadataCenter.upsertRecords(initialRecords, enqueueForRemotePush: externalMetadataCenterEnabled)
            refreshMetadataCenterObservableStats()
        }

        // 2. 后台分批为存量外部监听壁纸补齐纯内容指纹 contentHash（每 24 张落盘一次，零主线程卡顿）
        backfillMissingContentHashesInBackground()

        // 3. 配置外部自部署数据中心周期同步
        configureExternalMetadataPeriodicTimer()
        if externalMetadataCenterEnabled && canPerformExternalMetadataSync {
            Task { @MainActor [weak self] in
                await self?.syncWithExternalMetadataCenter(forceFullPush: false, silent: true)
            }
        }
    }

    internal var canPerformExternalMetadataSync: Bool {
        !externalMetadataServerURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !externalMetadataAPIToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    internal func handleExternalMetadataConfigChanged() {
        guard !isLoadingPreferences else { return }
        refreshMetadataCenterObservableStats()
        configureExternalMetadataPeriodicTimer()

        if externalMetadataCenterEnabled {
            if !externalMetadataServerURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                metadataCenter.alignCursorForServerOrigin(externalMetadataServerURL)
                refreshMetadataCenterObservableStats()
            }
            if canPerformExternalMetadataSync && !isInMemoryOnly {
                scheduleDebouncedRemoteMetadataPush()
            }
        } else {
            metadataRemotePushDebounceTask?.cancel()
            metadataCenterSyncState = .localOnly
        }
    }

    private func configureExternalMetadataPeriodicTimer() {
        metadataPeriodicSyncTimer?.invalidate()
        metadataPeriodicSyncTimer = nil
        guard !isInMemoryOnly, externalMetadataCenterEnabled else { return }

        metadataPeriodicSyncTimer = Timer.scheduledTimer(withTimeInterval: 180.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self = self,
                      self.externalMetadataCenterEnabled,
                      self.canPerformExternalMetadataSync,
                      !self.metadataCenterSyncState.isBusy else { return }
                await self.syncWithExternalMetadataCenter(forceFullPush: false, silent: true)
            }
        }
    }

    /// 后台分批为尚未计算 `contentHash` 的外部监听壁纸补齐内容哈希并同步沉淀至记忆库
    private func backfillMissingContentHashesInBackground() {
        struct BackfillTarget: Sendable {
            let id: UUID
            let fileURL: URL
        }

        let missing: [BackfillTarget] = wallpapers.compactMap { wp in
            guard wp.resolvedContentHash == nil else { return nil }
            return BackfillTarget(id: wp.id, fileURL: wp.fileURL)
        }
        guard !missing.isEmpty else { return }

        Task.detached(priority: .utility) { [weak self] in
            let batchSize = 24
            var cursor = 0

            while cursor < missing.count {
                if Task.isCancelled { break }
                let end = min(cursor + batchSize, missing.count)
                let slice = Array(missing[cursor..<end])
                cursor = end

                var computed: [(UUID, String)] = []
                computed.reserveCapacity(slice.count)
                for item in slice {
                    guard StorageService.shared.isSupportedImageFile(item.fileURL),
                          let (hash, _) = try? StorageService.shared.computeFastFileHash(for: item.fileURL) else {
                        continue
                    }
                    computed.append((item.id, hash.lowercased()))
                }

                guard !computed.isEmpty else { continue }
                let finalBatch = computed
                await MainActor.run { [weak self] in
                    guard let self = self else { return }
                    let lookup = Dictionary(self.wallpapers.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                    var toMemorize: [WallpaperMetadataRecord] = []
                    var anyMutated = false

                    for (id, ch) in finalBatch {
                        guard let wp = lookup[id] else { continue }
                        if wp.contentHash != ch {
                            wp.contentHash = ch
                            anyMutated = true
                        }
                        if !wp.isAnalyzed, let remembered = self.metadataCenter.record(forContentHash: ch) {
                            if remembered.apply(to: wp, additiveMergeWithLocal: true) {
                                anyMutated = true
                            }
                        } else if WallpaperMetadataRecord.hasValuableMetadata(wp) {
                            toMemorize.append(WallpaperMetadataRecord.from(
                                item: wp,
                                contentHash: ch,
                                deviceId: self.metadataCenter.deviceId
                            ))
                        }
                    }

                    if anyMutated {
                        try? self.modelContext.save()
                        self.bumpLibraryContentRevision()
                    }
                    if !toMemorize.isEmpty {
                        let changed = self.metadataCenter.upsertRecords(
                            toMemorize,
                            enqueueForRemotePush: true
                        )
                        self.refreshMetadataCenterObservableStats()
                        if changed > 0 && self.externalMetadataCenterEnabled && self.canPerformExternalMetadataSync {
                            self.scheduleDebouncedRemoteMetadataPush()
                        }
                    }
                }
            }
        }
    }

    // MARK: - 元数据产生、编辑与删除前的记忆沉淀钩子

    /// 记录单张壁纸的附属信息变更（自动更新本地记忆库，并在开启外部数据中心时防抖推送）
    public func memorizeWallpaperMetadata(_ item: WallpaperItem) {
        memorizeWallpapersMetadata([item])
    }

    /// 批量记录多张壁纸的附属信息变更
    public func memorizeWallpapersMetadata(_ items: [WallpaperItem]) {
        guard !items.isEmpty else { return }
        let nowMs = WallpaperMetadataRecord.nowMilliseconds()
        var readyRecords: [WallpaperMetadataRecord] = []
        var missingHashItems: [(id: UUID, url: URL)] = []

        for item in items where WallpaperMetadataRecord.hasValuableMetadata(item) {
            if let ch = item.resolvedContentHash {
                if item.contentHash != ch {
                    item.contentHash = ch
                }
                readyRecords.append(WallpaperMetadataRecord.from(
                    item: item,
                    contentHash: ch,
                    deviceId: metadataCenter.deviceId,
                    updatedAtMs: nowMs
                ))
            } else {
                missingHashItems.append((item.id, item.fileURL))
            }
        }

        if !readyRecords.isEmpty {
            let changed = metadataCenter.upsertRecords(readyRecords, enqueueForRemotePush: true)
            refreshMetadataCenterObservableStats()
            if changed > 0 && externalMetadataCenterEnabled && canPerformExternalMetadataSync {
                scheduleDebouncedRemoteMetadataPush()
            }
        }

        if !missingHashItems.isEmpty {
            Task.detached(priority: .userInitiated) { [weak self] in
                var computed: [(UUID, String)] = []
                for entry in missingHashItems {
                    if StorageService.shared.isSupportedImageFile(entry.url),
                       let (h, _) = try? StorageService.shared.computeFastFileHash(for: entry.url) {
                        computed.append((entry.id, h.lowercased()))
                    }
                }
                guard !computed.isEmpty else { return }
                let resolved = computed
                await MainActor.run { [weak self] in
                    guard let self = self else { return }
                    let lookup = Dictionary(self.wallpapers.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                    var delayedRecords: [WallpaperMetadataRecord] = []
                    for (id, ch) in resolved {
                        guard let wp = lookup[id] else { continue }
                        wp.contentHash = ch
                        if WallpaperMetadataRecord.hasValuableMetadata(wp) {
                            delayedRecords.append(WallpaperMetadataRecord.from(
                                item: wp,
                                contentHash: ch,
                                deviceId: self.metadataCenter.deviceId,
                                updatedAtMs: nowMs
                            ))
                        }
                    }
                    try? self.modelContext.save()
                    if !delayedRecords.isEmpty {
                        let changed = self.metadataCenter.upsertRecords(delayedRecords, enqueueForRemotePush: true)
                        self.refreshMetadataCenterObservableStats()
                        if changed > 0 && self.externalMetadataCenterEnabled && self.canPerformExternalMetadataSync {
                            self.scheduleDebouncedRemoteMetadataPush()
                        }
                    }
                }
            }
        }
    }

    /// 在壁纸或监听目录即将被移除前，同步保全其已有的附属元数据至本地记忆库（以便日后换目录重新导入时直接关联）
    internal func preserveMetadataBeforeRemoval(_ items: [WallpaperItem]) {
        guard !items.isEmpty else { return }
        let nowMs = WallpaperMetadataRecord.nowMilliseconds()
        var records: [WallpaperMetadataRecord] = []

        for wp in items where WallpaperMetadataRecord.hasValuableMetadata(wp) {
            if let ch = wp.resolvedContentHash {
                records.append(WallpaperMetadataRecord.from(
                    item: wp,
                    contentHash: ch,
                    deviceId: metadataCenter.deviceId,
                    updatedAtMs: nowMs
                ))
            } else if StorageService.shared.isSupportedImageFile(wp.fileURL),
                      let (computed, _) = try? StorageService.shared.computeFastFileHash(for: wp.fileURL) {
                records.append(WallpaperMetadataRecord.from(
                    item: wp,
                    contentHash: computed.lowercased(),
                    deviceId: metadataCenter.deviceId,
                    updatedAtMs: nowMs
                ))
            }
        }

        if !records.isEmpty {
            _ = metadataCenter.upsertRecords(records, enqueueForRemotePush: true)
            refreshMetadataCenterObservableStats()
            if externalMetadataCenterEnabled && canPerformExternalMetadataSync {
                scheduleDebouncedRemoteMetadataPush()
            }
        }
    }

    /// 确保当前在库全部有附属信息的壁纸均已完成 `contentHash` 计算并完整写入记忆库（供手动导出或全量推送前调用）
    @discardableResult
    public func captureAllLibraryMetadataToCenter() async -> Int {
        struct PendingHashJob: Sendable {
            let id: UUID
            let url: URL
        }

        let pendingJobs: [PendingHashJob] = wallpapers.compactMap { wp in
            guard wp.resolvedContentHash == nil, WallpaperMetadataRecord.hasValuableMetadata(wp) else {
                return nil
            }
            return PendingHashJob(id: wp.id, url: wp.fileURL)
        }

        if !pendingJobs.isEmpty {
            let resolvedPairs: [(UUID, String)] = await Task.detached(priority: .userInitiated) {
                var pairs: [(UUID, String)] = []
                for job in pendingJobs {
                    if StorageService.shared.isSupportedImageFile(job.url),
                       let (h, _) = try? StorageService.shared.computeFastFileHash(for: job.url) {
                        pairs.append((job.id, h.lowercased()))
                    }
                }
                return pairs
            }.value

            if !resolvedPairs.isEmpty {
                let lookup = Dictionary(wallpapers.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                for (id, ch) in resolvedPairs {
                    lookup[id]?.contentHash = ch
                }
                try? modelContext.save()
            }
        }

        let nowMs = WallpaperMetadataRecord.nowMilliseconds()
        var allLibraryRecords: [WallpaperMetadataRecord] = []
        for wp in wallpapers where WallpaperMetadataRecord.hasValuableMetadata(wp) {
            if let ch = wp.resolvedContentHash {
                allLibraryRecords.append(WallpaperMetadataRecord.from(
                    item: wp,
                    contentHash: ch,
                    deviceId: metadataCenter.deviceId,
                    updatedAtMs: nowMs
                ))
            }
        }

        if !allLibraryRecords.isEmpty {
            _ = metadataCenter.upsertRecords(
                allLibraryRecords,
                enqueueForRemotePush: true,
                flushImmediately: true
            )
        }
        refreshMetadataCenterObservableStats()
        return metadataCenter.localRecordCount
    }

    // MARK: - 将外部导入或服务端拉取的元数据批量反哺关联至当前在库壁纸

    /// 将一批元数据记录按 `contentHash` 匹配并无损应用到当前图库中已存在的图片上
    /// - Returns: 实际在当前图库中匹配并更新成功的壁纸数量
    @discardableResult
    public func applyIncomingMetadataRecordsToLibrary(
        _ incomingRecords: [WallpaperMetadataRecord],
        additiveMerge: Bool
    ) -> Int {
        guard !incomingRecords.isEmpty, !wallpapers.isEmpty else { return 0 }

        var recordByHash: [String: WallpaperMetadataRecord] = [:]
        var candidateSizes = Set<Int64>()
        for rec in incomingRecords {
            let key = rec.contentHash.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !key.isEmpty else { continue }
            recordByHash[key] = rec
            if rec.fileSizeBytes > 0 {
                candidateSizes.insert(rec.fileSizeBytes)
            }
        }
        guard !recordByHash.isEmpty else { return 0 }

        var appliedCount = 0
        var didSaveHash = false

        for wp in wallpapers {
            var ch = wp.resolvedContentHash
            // 若该在库外部壁纸刚扫入尚未跑完后台哈希补齐，仅在文件大小吻合或候选较小时即时补算一次（<0.3ms）
            if ch == nil {
                let sizeMayMatch = candidateSizes.isEmpty ||
                    candidateSizes.contains(wp.fileSizeBytes) ||
                    wp.fileSizeBytes == 0
                if sizeMayMatch,
                   StorageService.shared.isSupportedImageFile(wp.fileURL),
                   let (computed, _) = try? StorageService.shared.computeFastFileHash(for: wp.fileURL) {
                    let lower = computed.lowercased()
                    wp.contentHash = lower
                    ch = lower
                    didSaveHash = true
                }
            }

            guard let validHash = ch, let matchedRecord = recordByHash[validHash] else {
                continue
            }

            if matchedRecord.apply(to: wp, additiveMergeWithLocal: additiveMerge) {
                appliedCount += 1
            }
        }

        if appliedCount > 0 || didSaveHash {
            saveStore()
        }
        return appliedCount
    }

    // MARK: - 离线元数据单文件导出与导入 (.aurawallmeta.json)

    /// 导出本地全部记忆的图片附属信息至指定 JSON 文件（不含任何原图）
    @discardableResult
    public func exportMetadataArchive(to destinationURL: URL) async throws -> Int {
        _ = await captureAllLibraryMetadataToCenter()
        let count = try metadataCenter.exportSnapshotFile(to: destinationURL)
        refreshMetadataCenterObservableStats()
        return count
    }

    /// 从指定的元数据备份 JSON 文件导入至本地记忆库，并立即自动关联当前在库壁纸
    @discardableResult
    public func importMetadataArchive(from sourceURL: URL) async throws -> MetadataImportSummary {
        let result = try metadataCenter.importSnapshotFile(
            from: sourceURL,
            enqueueForRemotePush: true
        )
        let appliedCount = applyIncomingMetadataRecordsToLibrary(
            result.importedRecords,
            additiveMerge: true
        )
        refreshMetadataCenterObservableStats()

        if externalMetadataCenterEnabled && canPerformExternalMetadataSync {
            scheduleDebouncedRemoteMetadataPush()
        }

        return MetadataImportSummary(
            totalRecordsInSource: result.totalInFile,
            memorizedOrUpdatedCount: result.updatedInStore,
            appliedToLibraryCount: appliedCount
        )
    }

    /// 弹出系统保存面板导出图片元数据快照文件
    public func presentExportMetadataPanel() {
        Task { @MainActor [weak self] in
            guard let self = self else { return }
            _ = await self.captureAllLibraryMetadataToCenter()
            guard self.metadataCenter.localRecordCount > 0 else {
                self.showToast("当前尚无已识别的图片附属信息可供导出")
                return
            }

            let panel = NSSavePanel()
            panel.title = "导出图片附属元数据备份（不含原图文件）"
            panel.prompt = "导出元数据"
            panel.canCreateDirectories = true
            panel.allowedContentTypes = [.json]

            let fmt = DateFormatter()
            fmt.dateFormat = "yyyyMMdd"
            panel.nameFieldStringValue = "AuraWall-Metadata-\(fmt.string(from: Date())).aurawallmeta.json"

            guard panel.runModal() == .OK, let targetURL = panel.url else { return }
            do {
                let count = try self.metadataCenter.exportSnapshotFile(to: targetURL)
                self.refreshMetadataCenterObservableStats()
                self.showToast("已成功导出 \(count) 张图片的附属元数据（不含原图）")
            } catch {
                self.showToast("导出失败：\(error.localizedDescription)")
            }
        }
    }

    /// 弹出系统文件选择面板导入图片元数据快照文件
    public func presentImportMetadataPanel() {
        let panel = NSOpenPanel()
        panel.title = "选择要导入的 AuraWall 图片元数据文件 (.json)"
        panel.prompt = "导入并关联"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.json]

        guard panel.runModal() == .OK, let srcURL = panel.url else { return }
        Task { @MainActor [weak self] in
            guard let self = self else { return }
            do {
                let summary = try await self.importMetadataArchive(from: srcURL)
                if summary.appliedToLibraryCount > 0 {
                    self.showToast("已导入 \(summary.totalRecordsInSource) 条记录，当场关联在库壁纸 \(summary.appliedToLibraryCount) 张")
                } else {
                    self.showToast("已预载 \(summary.totalRecordsInSource) 条图片元数据至记忆库，后续导入对应图片将自动关联")
                }
            } catch {
                self.showToast("导入失败：\(error.localizedDescription)")
            }
        }
    }

    // MARK: - 外部自部署 PostgreSQL 数据中心连接检测与增量同步调度

    internal func scheduleDebouncedRemoteMetadataPush() {
        guard externalMetadataCenterEnabled, canPerformExternalMetadataSync else { return }
        metadataRemotePushDebounceTask?.cancel()
        metadataRemotePushDebounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard !Task.isCancelled, let self = self else { return }
            await self.syncWithExternalMetadataCenter(forceFullPush: false, silent: true)
        }
    }

    /// 测试外部自部署数据中心服务连通性与 API Token 鉴权
    @discardableResult
    public func testExternalMetadataCenterConnection(silentToast: Bool = false) async -> Bool {
        let serverURL = externalMetadataServerURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let token = externalMetadataAPIToken.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !serverURL.isEmpty else {
            metadataCenterFeedbackMessage = "请先填写自建数据中心服务端地址"
            if !silentToast { showToast("请先填写服务端地址") }
            return false
        }
        guard !token.isEmpty else {
            metadataCenterFeedbackMessage = "请先填写 API Token"
            if !silentToast { showToast("请先填写 API Token") }
            return false
        }

        metadataCenterSyncState = .testing
        do {
            let status = try await metadataCenter.testConnection(serverURL: serverURL, apiToken: token)
            metadataCenterRemoteTotalCount = status.totalRecords
            metadataCenterSyncState = externalMetadataCenterEnabled ? .idle : .localOnly
            metadataCenterFeedbackMessage = "连接正常（服务端 v\(status.version) · 已存储 \(status.totalRecords) 张图片元数据）"
            if !silentToast {
                showToast("✓ 数据中心连接验证成功（远端共 \(status.totalRecords) 条记录）")
            }
            return true
        } catch let err as MetadataCenterError {
            switch err {
            case .unauthorized(let msg):
                metadataCenterSyncState = .authFailed(msg)
            default:
                metadataCenterSyncState = .offline(err.localizedDescription)
            }
            metadataCenterFeedbackMessage = err.localizedDescription
            if !silentToast {
                showToast("连接测试未通过：\(err.localizedDescription)")
            }
            return false
        } catch {
            metadataCenterSyncState = .offline(error.localizedDescription)
            metadataCenterFeedbackMessage = "无法连接到服务端：\(error.localizedDescription)"
            if !silentToast {
                showToast("无法连接到服务端：\(error.localizedDescription)")
            }
            return false
        }
    }

    /// 立即与外部自部署数据中心执行一轮双向增量（或全量推送）同步，并将拉回的新记录自动关联至当前图库
    @discardableResult
    public func syncWithExternalMetadataCenter(
        forceFullPush: Bool = false,
        silent: Bool = false
    ) async -> Bool {
        let serverURL = externalMetadataServerURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let token = externalMetadataAPIToken.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !serverURL.isEmpty, !token.isEmpty else {
            if !silent {
                showToast("请先填写完整的服务端地址与 API Token")
            }
            return false
        }
        guard !metadataCenterSyncState.isBusy else { return false }

        metadataRemotePushDebounceTask?.cancel()
        metadataCenterSyncState = .syncing

        if forceFullPush {
            _ = await captureAllLibraryMetadataToCenter()
        }

        do {
            let report = try await metadataCenter.performSyncCycle(
                serverURL: serverURL,
                apiToken: token,
                forceFullPush: forceFullPush
            )
            let remoteUpdates = report.pulledRecords + report.conflictResolvedRecords
            let appliedToLibrary = applyIncomingMetadataRecordsToLibrary(
                remoteUpdates,
                additiveMerge: false
            )

            metadataCenterSyncState = externalMetadataCenterEnabled ? .idle : .localOnly
            refreshMetadataCenterObservableStats()
            metadataCenterFeedbackMessage = "同步完成 · 拉取 \(report.pulledRecords.count) 条，推送 \(report.pushedCount) 条（远端共 \(report.remoteTotalRecords) 条）"

            if !silent {
                if appliedToLibrary > 0 {
                    showToast("同步完成：已关联更新本机壁纸 \(appliedToLibrary) 张，推送 \(report.pushedCount) 条")
                } else {
                    showToast("数据中心同步完成（拉取 \(report.pulledRecords.count) 条 · 推送 \(report.pushedCount) 条）")
                }
            }
            return true
        } catch let err as MetadataCenterError {
            switch err {
            case .unauthorized(let msg):
                metadataCenterSyncState = .authFailed(msg)
            default:
                metadataCenterSyncState = .offline(err.localizedDescription)
            }
            refreshMetadataCenterObservableStats()
            metadataCenterFeedbackMessage = err.localizedDescription
            if !silent {
                showToast("同步失败：\(err.localizedDescription)")
            }
            return false
        } catch {
            metadataCenterSyncState = .offline(error.localizedDescription)
            refreshMetadataCenterObservableStats()
            metadataCenterFeedbackMessage = "网络离线或服务端未响应，本地变更已存入待推队列"
            if !silent {
                showToast("同步暂不可用：\(error.localizedDescription)")
            }
            return false
        }
    }
}
