import Foundation
import SQLite3

// MARK: - 灵感推荐三模式独立后台 SQLite 持久化引擎（每日特辑 30天 · 猜你喜欢 7天 · 以图寻觅 1天）

public actor DiscoverPersistenceService {
    public static let shared = DiscoverPersistenceService()

    /// 持久化库健康与分类数量快照
    public struct PersistenceStats: Equatable, Sendable {
        public let dailyBatchCount: Int
        public let forYouBatchCount: Int
        public let similarBatchCount: Int
        public let totalPersistedCandidates: Int

        public init(
            dailyBatchCount: Int = 0,
            forYouBatchCount: Int = 0,
            similarBatchCount: Int = 0,
            totalPersistedCandidates: Int = 0
        ) {
            self.dailyBatchCount = dailyBatchCount
            self.forYouBatchCount = forYouBatchCount
            self.similarBatchCount = similarBatchCount
            self.totalPersistedCandidates = totalPersistedCandidates
        }
    }

    /// 后台过期清理结果摘要
    public struct MaintenanceReport: Equatable, Sendable {
        public let expiredBatchesRemoved: Int
        public let orphanSeedFilesRemoved: Int
        public let orphanRemoteThumbnailsRemoved: Int

        public init(
            expiredBatchesRemoved: Int = 0,
            orphanSeedFilesRemoved: Int = 0,
            orphanRemoteThumbnailsRemoved: Int = 0
        ) {
            self.expiredBatchesRemoved = expiredBatchesRemoved
            self.orphanSeedFilesRemoved = orphanSeedFilesRemoved
            self.orphanRemoteThumbnailsRemoved = orphanRemoteThumbnailsRemoved
        }
    }

    private let databasePath: String
    private let legacyRecommendationsDirectory: URL?
    private let isInMemory: Bool
    private var db: OpaquePointer? = nil
    private var hasMigratedLegacyDailyFiles: Bool = false

    /// 猜你喜欢 7 天窗口内的安全软上限（防止极端高频连点几百次「换一批」无界膨胀）
    private let maxForYouBatchesWithinWindow: Int = 60
    /// 以图寻觅 24 小时窗口内的安全软上限
    private let maxSimilarBatchesWithinWindow: Int = 40

    private static let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    public init(
        databaseURL: URL? = nil,
        legacyRecommendationsDirectory: URL? = nil,
        inMemory: Bool = false
    ) {
        self.isInMemory = inMemory
        if inMemory {
            self.databasePath = ":memory:"
            self.legacyRecommendationsDirectory = nil
        } else {
            let resolvedURL = databaseURL
                ?? StorageService.shared.recommendationsDirectory.appendingPathComponent("DiscoverHistory.sqlite")
            try? FileManager.default.createDirectory(
                at: resolvedURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            self.databasePath = resolvedURL.path
            self.legacyRecommendationsDirectory = legacyRecommendationsDirectory
                ?? StorageService.shared.recommendationsDirectory
        }
    }

    public static func makeInMemoryForTesting() -> DiscoverPersistenceService {
        DiscoverPersistenceService(inMemory: true)
    }

    deinit {
        if let handle = db {
            sqlite3_close_v2(handle)
        }
    }

    // MARK: - 数据库初始化与旧版 daily_*.json 无损自动迁移

    private func ensureOpen() {
        guard db == nil else { return }
        var handle: OpaquePointer? = nil
        let flags = SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX
        if sqlite3_open_v2(databasePath, &handle, flags, nil) == SQLITE_OK, let handle {
            self.db = handle
            if !isInMemory {
                executeRawSQL("PRAGMA journal_mode = WAL;")
                executeRawSQL("PRAGMA synchronous = NORMAL;")
            }
            executeRawSQL("PRAGMA busy_timeout = 3000;")
            executeRawSQL("""
            CREATE TABLE IF NOT EXISTS discover_batches (
                id TEXT PRIMARY KEY NOT NULL,
                mode TEXT NOT NULL,
                date_key TEXT NOT NULL,
                seed_lookup_key TEXT,
                title_label TEXT NOT NULL,
                trigger_source TEXT NOT NULL,
                created_at REAL NOT NULL,
                updated_at REAL NOT NULL,
                expires_at REAL NOT NULL,
                is_read INTEGER NOT NULL DEFAULT 0,
                candidate_count INTEGER NOT NULL DEFAULT 0,
                payload_json BLOB NOT NULL
            );
            CREATE INDEX IF NOT EXISTS idx_discover_mode_created ON discover_batches(mode, created_at DESC);
            CREATE INDEX IF NOT EXISTS idx_discover_expires ON discover_batches(expires_at);
            CREATE INDEX IF NOT EXISTS idx_discover_seed_lookup ON discover_batches(mode, seed_lookup_key, expires_at);
            """)
        } else if let handle {
            sqlite3_close_v2(handle)
        }
    }

    private func executeRawSQL(_ sql: String) {
        guard let db else { return }
        sqlite3_exec(db, sql, nil, nil, nil)
    }

    /// 首次启动时将旧版磁盘散落的 `daily_YYYY-MM-DD.json` 平滑导入 SQLite 库（30 天有效期内无损保留）
    public func migrateLegacyDailyFilesIfNeeded(
        feedback: RecommendationFeedbackStore,
        now: Date = Date()
    ) {
        ensureOpen()
        guard !hasMigratedLegacyDailyFiles else { return }
        hasMigratedLegacyDailyFiles = true
        guard let legacyDir = legacyRecommendationsDirectory,
              let files = try? FileManager.default.contentsOfDirectory(
                  at: legacyDir,
                  includingPropertiesForKeys: nil,
                  options: [.skipsHiddenFiles]
              ) else {
            return
        }

        let decoder = JSONDecoder()
        for file in files {
            let name = file.lastPathComponent
            guard name.hasPrefix("daily_"), name.hasSuffix(".json") else { continue }
            guard let data = try? Data(contentsOf: file),
                  let snap = try? decoder.decode(DailyDigestSnapshot.self, from: data),
                  snap.schemaVersion >= DailyDigestSnapshot.currentSchemaVersion else {
                try? FileManager.default.removeItem(at: file)
                continue
            }

            let expiresAt = snap.generatedAt.addingTimeInterval(DiscoverFeedMode.dailyDigest.persistenceTTLSeconds)
            guard expiresAt > now else {
                try? FileManager.default.removeItem(at: file)
                continue
            }

            let batchId = PersistedDiscoverBatch.makeDailyBatchId(for: snap.dateKey)
            if loadBatch(id: batchId, now: now) == nil {
                let flatCandidates: [RecommendationCandidate]
                if let pages = snap.pages, !pages.isEmpty {
                    flatCandidates = pages.flatMap { $0 }
                } else {
                    flatCandidates = snap.candidates
                }
                let migrated = PersistedDiscoverBatch(
                    id: batchId,
                    mode: .dailyDigest,
                    dateKey: snap.dateKey,
                    titleLabel: "\(snap.dateKey) 每日特辑",
                    triggerSource: .legacyMigrated,
                    createdAt: snap.generatedAt,
                    updatedAt: snap.generatedAt,
                    expiresAt: expiresAt,
                    isRead: snap.isRead,
                    verifiedCandidates: flatCandidates,
                    pendingUnverifiedPool: []
                )
                upsertBatch(migrated, feedback: feedback, now: now)
            }
            try? FileManager.default.removeItem(at: file)
        }
    }

    // MARK: - 增删改查核心接口（落盘前强制剔除「不喜欢」图片）

    /// 保存或更新单个推荐批次（自动剔除所有标记为不喜欢、已隐藏或已屏蔽画师的图片；若剔除后无有效图片则自动从库中移除）
    @discardableResult
    public func upsertBatch(
        _ batch: PersistedDiscoverBatch,
        feedback: RecommendationFeedbackStore,
        now: Date = Date()
    ) -> PersistedDiscoverBatch? {
        ensureOpen()
        guard let db else { return nil }
        guard !batch.isExpired(at: now) else {
            deleteBatch(id: batch.id)
            return nil
        }

        let sanitized = batch.sanitizedForPersistence(using: feedback)
        guard !sanitized.verifiedCandidates.isEmpty || !sanitized.pendingUnverifiedPool.isEmpty else {
            deleteBatch(id: sanitized.id)
            return nil
        }

        guard let payloadData = try? JSONEncoder().encode(sanitized) else { return nil }

        let sql = """
        INSERT INTO discover_batches (
            id, mode, date_key, seed_lookup_key, title_label, trigger_source,
            created_at, updated_at, expires_at, is_read, candidate_count, payload_json
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(id) DO UPDATE SET
            date_key = excluded.date_key,
            seed_lookup_key = excluded.seed_lookup_key,
            title_label = excluded.title_label,
            trigger_source = excluded.trigger_source,
            updated_at = excluded.updated_at,
            expires_at = excluded.expires_at,
            is_read = excluded.is_read,
            candidate_count = excluded.candidate_count,
            payload_json = excluded.payload_json;
        """

        var stmt: OpaquePointer? = nil
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return nil
        }
        defer { sqlite3_finalize(stmt) }

        bindText(stmt, index: 1, value: sanitized.id)
        bindText(stmt, index: 2, value: sanitized.mode.rawValue)
        bindText(stmt, index: 3, value: sanitized.dateKey)
        bindOptionalText(stmt, index: 4, value: sanitized.seedLookupKey)
        bindText(stmt, index: 5, value: sanitized.titleLabel)
        bindText(stmt, index: 6, value: sanitized.triggerSource.rawValue)
        sqlite3_bind_double(stmt, 7, sanitized.createdAt.timeIntervalSince1970)
        sqlite3_bind_double(stmt, 8, sanitized.updatedAt.timeIntervalSince1970)
        sqlite3_bind_double(stmt, 9, sanitized.expiresAt.timeIntervalSince1970)
        sqlite3_bind_int(stmt, 10, sanitized.isRead ? 1 : 0)
        sqlite3_bind_int(stmt, 11, Int32(sanitized.verifiedCandidates.count))
        payloadData.withUnsafeBytes { rawBuf in
            if let base = rawBuf.baseAddress {
                _ = sqlite3_bind_blob(stmt, 12, base, Int32(payloadData.count), Self.sqliteTransient)
            } else {
                _ = sqlite3_bind_zeroblob(stmt, 12, 0)
            }
        }
        _ = sqlite3_step(stmt)

        enforceWindowBatchCapIfNeeded(for: sanitized.mode)
        return sanitized
    }

    /// 读取单个未过期的推荐批次
    public func loadBatch(id: String, now: Date = Date()) -> PersistedDiscoverBatch? {
        ensureOpen()
        guard let db else { return nil }
        let sql = "SELECT payload_json FROM discover_batches WHERE id = ? AND expires_at > ? LIMIT 1;"
        var stmt: OpaquePointer? = nil
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
        defer { sqlite3_finalize(stmt) }

        bindText(stmt, index: 1, value: id)
        sqlite3_bind_double(stmt, 2, now.timeIntervalSince1970)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return decodeBatchPayload(from: stmt, column: 0)
    }

    /// 按「以图寻觅」种子查找键查询 24 小时内未过期的持久化结果
    public func findValidSimilarBatch(
        seedLookupKey: String,
        now: Date = Date()
    ) -> PersistedDiscoverBatch? {
        ensureOpen()
        guard let db, !seedLookupKey.isEmpty else { return nil }
        let sql = """
        SELECT payload_json FROM discover_batches
        WHERE mode = ? AND seed_lookup_key = ? AND expires_at > ?
        ORDER BY updated_at DESC LIMIT 1;
        """
        var stmt: OpaquePointer? = nil
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
        defer { sqlite3_finalize(stmt) }

        bindText(stmt, index: 1, value: DiscoverFeedMode.similarSeed.rawValue)
        bindText(stmt, index: 2, value: seedLookupKey)
        sqlite3_bind_double(stmt, 3, now.timeIntervalSince1970)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return decodeBatchPayload(from: stmt, column: 0)
    }

    /// 加载指定推荐模式下全部未过期的历史批次（按时间倒序：最新在前）
    public func loadValidBatches(
        for mode: DiscoverFeedMode,
        now: Date = Date()
    ) -> [PersistedDiscoverBatch] {
        ensureOpen()
        guard let db else { return [] }
        let orderColumn = (mode == .similarSeed) ? "updated_at" : "created_at"
        let sql = """
        SELECT payload_json FROM discover_batches
        WHERE mode = ? AND expires_at > ?
        ORDER BY \(orderColumn) DESC;
        """
        var stmt: OpaquePointer? = nil
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [] }
        defer { sqlite3_finalize(stmt) }

        bindText(stmt, index: 1, value: mode.rawValue)
        sqlite3_bind_double(stmt, 2, now.timeIntervalSince1970)

        var result: [PersistedDiscoverBatch] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let decoded = decodeBatchPayload(from: stmt, column: 0) {
                result.append(decoded)
            }
        }
        return result
    }

    /// 一次性加载三大模式的全部未过期历史批次
    public func loadAllValidBatchesByMode(
        now: Date = Date()
    ) -> [DiscoverFeedMode: [PersistedDiscoverBatch]] {
        ensureOpen()
        return [
            .dailyDigest: loadValidBatches(for: .dailyDigest, now: now),
            .forYou: loadValidBatches(for: .forYou, now: now),
            .similarSeed: loadValidBatches(for: .similarSeed, now: now)
        ]
    }

    /// 更新指定批次的已读状态
    public func markBatchRead(id: String, isRead: Bool = true, now: Date = Date()) {
        ensureOpen()
        guard var existing = loadBatch(id: id, now: now), existing.isRead != isRead else { return }
        existing.isRead = isRead
        guard let db, let payloadData = try? JSONEncoder().encode(existing) else { return }
        let sql = "UPDATE discover_batches SET is_read = ?, payload_json = ? WHERE id = ?;"
        var stmt: OpaquePointer? = nil
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int(stmt, 1, isRead ? 1 : 0)
        payloadData.withUnsafeBytes { rawBuf in
            if let base = rawBuf.baseAddress {
                _ = sqlite3_bind_blob(stmt, 2, base, Int32(payloadData.count), Self.sqliteTransient)
            }
        }
        bindText(stmt, index: 3, value: id)
        _ = sqlite3_step(stmt)
    }

    /// 从全库（或指定批次）持久化记录中彻底移除被标记为不喜欢或被用户删除的候选图片；返回因删空而被连带移除的批次 ID 集合
    @discardableResult
    public func removeCandidatesFromPersistence(
        candidateKeys: Set<String>,
        blockedArtists: Set<String> = [],
        targetBatchId: String? = nil,
        now: Date = Date()
    ) -> Set<String> {
        ensureOpen()
        guard !candidateKeys.isEmpty || !blockedArtists.isEmpty else { return [] }

        let targetBatches: [PersistedDiscoverBatch]
        if let bid = targetBatchId {
            targetBatches = loadBatch(id: bid, now: now).map { [$0] } ?? []
        } else {
            targetBatches = DiscoverFeedMode.allCases.flatMap { loadValidBatches(for: $0, now: now) }
        }

        var tempFeedback = RecommendationFeedbackStore()
        tempFeedback.dismissedCandidateKeys = candidateKeys
        tempFeedback.blockedArtists = blockedArtists

        var removedEmptyBatchIds = Set<String>()
        for batch in targetBatches {
            let beforeVerified = batch.verifiedCandidates.count
            let beforePending = batch.pendingUnverifiedPool.count
            let cleaned = batch.sanitizedForPersistence(using: tempFeedback)
            if cleaned.verifiedCandidates.count != beforeVerified ||
               cleaned.pendingUnverifiedPool.count != beforePending {
                if cleaned.verifiedCandidates.isEmpty && cleaned.pendingUnverifiedPool.isEmpty {
                    deleteBatch(id: batch.id)
                    removedEmptyBatchIds.insert(batch.id)
                } else {
                    _ = upsertBatch(cleaned, feedback: tempFeedback, now: now)
                }
            }
        }
        return removedEmptyBatchIds
    }

    /// 删除单条历史推荐批次（若为以图寻觅外部临时种子且无其他批次引用，同步清理临时种子文件）
    public func deleteBatch(id: String) {
        ensureOpen()
        guard let db else { return }
        let existing = loadBatchIgnoringExpiry(id: id)

        let sql = "DELETE FROM discover_batches WHERE id = ?;"
        var stmt: OpaquePointer? = nil
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt {
            bindText(stmt, index: 1, value: id)
            _ = sqlite3_step(stmt)
            sqlite3_finalize(stmt)
        }

        if let seedURL = existing?.seedDescriptor?.localFileURL {
            cleanupTemporarySeedFileIfUnreferenced(seedURL)
        }
    }

    /// 清空指定模式的历史记录（可选保留某一个批次，如保留今日最新一期每日特辑）
    public func clearHistory(for mode: DiscoverFeedMode, keepingBatchId: String? = nil) {
        ensureOpen()
        guard let db else { return }
        let existingBatches = loadBatchesForModeIgnoringExpiry(mode: mode)

        if let keepId = keepingBatchId, !keepId.isEmpty {
            let sql = "DELETE FROM discover_batches WHERE mode = ? AND id != ?;"
            var stmt: OpaquePointer? = nil
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt {
                bindText(stmt, index: 1, value: mode.rawValue)
                bindText(stmt, index: 2, value: keepId)
                _ = sqlite3_step(stmt)
                sqlite3_finalize(stmt)
            }
        } else {
            let sql = "DELETE FROM discover_batches WHERE mode = ?;"
            var stmt: OpaquePointer? = nil
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt {
                bindText(stmt, index: 1, value: mode.rawValue)
                _ = sqlite3_step(stmt)
                sqlite3_finalize(stmt)
            }
        }

        if mode == .similarSeed {
            for b in existingBatches where b.id != keepingBatchId {
                if let seedURL = b.seedDescriptor?.localFileURL {
                    cleanupTemporarySeedFileIfUnreferenced(seedURL)
                }
            }
        }
    }

    // MARK: - 跨期全局防重与后台过期清理 GC

    /// 提取当前持久化库中全部未过期批次内候选壁纸的同源标识键集合（确保有效期内跨每日特辑 / 猜你喜欢 / 换一批零重复推荐）
    public func collectAllActivePersistedIdentityKeys(now: Date = Date()) -> Set<String> {
        ensureOpen()
        var keys = Set<String>()
        for mode in DiscoverFeedMode.allCases {
            let batches = loadValidBatches(for: mode, now: now)
            for batch in batches {
                for cand in batch.verifiedCandidates {
                    keys.insert(cand.uniqueKey)
                    keys.formUnion(cand.allDeduplicationIdentityKeys)
                }
            }
        }
        return keys
    }

    /// 统计当前各模式未过期持久化批次与候选总数
    public func currentStats(now: Date = Date()) -> PersistenceStats {
        let all = loadAllValidBatchesByMode(now: now)
        let daily = all[.dailyDigest] ?? []
        let fy = all[.forYou] ?? []
        let sim = all[.similarSeed] ?? []
        let totalCands = (daily + fy + sim).reduce(0) { $0 + $1.verifiedCandidates.count }
        return PersistenceStats(
            dailyBatchCount: daily.count,
            forYouBatchCount: fy.count,
            similarBatchCount: sim.count,
            totalPersistedCandidates: totalCands
        )
    }

    /// 后台维护任务：清理所有已过期的持久化记录（每日特辑>30天、猜你喜欢>7天、以图寻觅>1天），并联动回收孤儿临时种子图片与孤儿远程缩略图缓存
    @discardableResult
    public func pruneExpiredAndOrphanCaches(
        activeTrialTempURL: URL? = nil,
        activeLiveSeedURL: URL? = nil,
        now: Date = Date()
    ) async -> MaintenanceReport {
        ensureOpen()
        guard let db else { return MaintenanceReport() }

        // 1. 删除数据库中的所有到期批次
        var removedBatches = 0
        let delSQL = "DELETE FROM discover_batches WHERE expires_at <= ?;"
        var stmt: OpaquePointer? = nil
        if sqlite3_prepare_v2(db, delSQL, -1, &stmt, nil) == SQLITE_OK, let stmt {
            sqlite3_bind_double(stmt, 1, now.timeIntervalSince1970)
            if sqlite3_step(stmt) == SQLITE_DONE {
                removedBatches = Int(sqlite3_changes(db))
            }
            sqlite3_finalize(stmt)
        }

        // 2. 收集所有仍在有效期内的外部种子文件路径与远程缩略图缓存文件名
        let activeByMode = loadAllValidBatchesByMode(now: now)
        var protectedSeedPaths = Set<String>()
        if let trialPath = activeTrialTempURL?.standardizedFileURL.path {
            protectedSeedPaths.insert(trialPath)
        }
        if let liveSeedPath = activeLiveSeedURL?.standardizedFileURL.path {
            protectedSeedPaths.insert(liveSeedPath)
        }

        var referencedRemoteThumbs = Set<String>()
        for batches in activeByMode.values {
            for batch in batches {
                if let seed = batch.seedDescriptor {
                    if let localURL = seed.localFileURL {
                        protectedSeedPaths.insert(localURL.standardizedFileURL.path)
                    }
                    referencedRemoteThumbs.formUnion(
                        ThumbnailCache.expectedRemoteDiskFilenames(
                            primaryURL: seed.remotePreviewURL,
                            fallbackURL: seed.remoteFallbackPreviewURL
                        )
                    )
                }
                for cand in batch.verifiedCandidates {
                    referencedRemoteThumbs.formUnion(
                        ThumbnailCache.expectedRemoteDiskFilenames(
                            primaryURL: cand.previewImageUrl,
                            fallbackURL: cand.fallbackPreviewUrl
                        )
                    )
                }
                for cand in batch.pendingUnverifiedPool.prefix(40) {
                    referencedRemoteThumbs.formUnion(
                        ThumbnailCache.expectedRemoteDiskFilenames(
                            primaryURL: cand.previewImageUrl,
                            fallbackURL: cand.fallbackPreviewUrl
                        )
                    )
                }
            }
        }

        guard !isInMemory else {
            return MaintenanceReport(expiredBatchesRemoved: removedBatches)
        }

        // 3. 联动清理 trialPreviewCacheDirectory 中超过 24 小时且未被活跃种子或试映引用的临时文件（含搜原图 ql_match_* 与外部种子 ext_seed_*/clip_seed_*）
        var removedSeeds = 0
        let trialDir = StorageService.shared.trialPreviewCacheDirectory
        if let files = try? FileManager.default.contentsOfDirectory(
            at: trialDir,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) {
            let cutoff24h = now.addingTimeInterval(-24 * 3600)
            for file in files {
                let stdPath = file.standardizedFileURL.path
                guard !protectedSeedPaths.contains(stdPath) else { continue }
                let mod = (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                if mod < cutoff24h {
                    try? FileManager.default.removeItem(at: file)
                    removedSeeds += 1
                }
            }
        }

        // 4. 联动清理不再被引用的孤儿远程推荐缩略图缓存
        let removedThumbs = await ThumbnailCache.shared.pruneOrphanRemotePreviewDiskCache(
            referencedFilenames: referencedRemoteThumbs,
            orphanGraceHours: 24,
            maxAbsoluteAgeDays: 32,
            now: now
        )

        return MaintenanceReport(
            expiredBatchesRemoved: removedBatches,
            orphanSeedFilesRemoved: removedSeeds,
            orphanRemoteThumbnailsRemoved: removedThumbs
        )
    }

    // MARK: - 内部 SQLite 辅助函数

    private func enforceWindowBatchCapIfNeeded(for mode: DiscoverFeedMode) {
        let cap: Int
        switch mode {
        case .dailyDigest:
            cap = 35
        case .forYou:
            cap = maxForYouBatchesWithinWindow
        case .similarSeed:
            cap = maxSimilarBatchesWithinWindow
        }
        guard let db else { return }
        let orderColumn = (mode == .similarSeed) ? "updated_at" : "created_at"
        let sql = """
        DELETE FROM discover_batches
        WHERE mode = ? AND id NOT IN (
            SELECT id FROM discover_batches
            WHERE mode = ?
            ORDER BY \(orderColumn) DESC
            LIMIT ?
        );
        """
        var stmt: OpaquePointer? = nil
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: mode.rawValue)
        bindText(stmt, index: 2, value: mode.rawValue)
        sqlite3_bind_int(stmt, 3, Int32(cap))
        _ = sqlite3_step(stmt)
    }

    private func loadBatchIgnoringExpiry(id: String) -> PersistedDiscoverBatch? {
        guard let db else { return nil }
        let sql = "SELECT payload_json FROM discover_batches WHERE id = ? LIMIT 1;"
        var stmt: OpaquePointer? = nil
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: id)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return decodeBatchPayload(from: stmt, column: 0)
    }

    private func loadBatchesForModeIgnoringExpiry(mode: DiscoverFeedMode) -> [PersistedDiscoverBatch] {
        guard let db else { return [] }
        let sql = "SELECT payload_json FROM discover_batches WHERE mode = ?;"
        var stmt: OpaquePointer? = nil
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [] }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: mode.rawValue)
        var out: [PersistedDiscoverBatch] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let b = decodeBatchPayload(from: stmt, column: 0) {
                out.append(b)
            }
        }
        return out
    }

    private func cleanupTemporarySeedFileIfUnreferenced(_ url: URL) {
        guard !isInMemory else { return }
        let stdPath = url.standardizedFileURL.path
        let trialRoot = StorageService.shared.trialPreviewCacheDirectory.standardizedFileURL.path
        // 仅允许自动清理位于零污染临时目录（ext_seed_* / clip_seed_* / drop_seed_*）下的副本，绝不触碰用户原始文件！
        guard stdPath.hasPrefix(trialRoot) else { return }

        let remainingSimilar = loadBatchesForModeIgnoringExpiry(mode: .similarSeed)
        let stillReferenced = remainingSimilar.contains {
            $0.seedDescriptor?.localFileURL?.standardizedFileURL.path == stdPath
        }
        if !stillReferenced {
            try? FileManager.default.removeItem(at: url)
        }
    }

    private func decodeBatchPayload(from stmt: OpaquePointer, column: Int32) -> PersistedDiscoverBatch? {
        guard let rawPtr = sqlite3_column_blob(stmt, column) else { return nil }
        let byteCount = Int(sqlite3_column_bytes(stmt, column))
        guard byteCount > 0 else { return nil }
        let data = Data(bytes: rawPtr, count: byteCount)
        return try? JSONDecoder().decode(PersistedDiscoverBatch.self, from: data)
    }

    private func bindText(_ stmt: OpaquePointer, index: Int32, value: String) {
        value.withCString { cStr in
            _ = sqlite3_bind_text(stmt, index, cStr, -1, Self.sqliteTransient)
        }
    }

    private func bindOptionalText(_ stmt: OpaquePointer, index: Int32, value: String?) {
        if let value {
            bindText(stmt, index: index, value: value)
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }
}
