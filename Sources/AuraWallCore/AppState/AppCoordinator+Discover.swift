import Foundation
import SwiftUI
import AppKit
import ImageIO
import CryptoKit

// MARK: - AppCoordinator 灵感推荐、二次元同画风探索、零污染「桌面一键试映」与「直存指定图册」扩展

extension AppCoordinator {

    // MARK: - 持久化文件路径与启动静默恢复

    private var discoverFeedbackFileURL: URL {
        StorageService.shared.recommendationsDirectory.appendingPathComponent("feedback_store.json")
    }

    /// 应用启动时加载历史负反馈，并在后台独立 SQLite 库中迁移/清理过期记录、恢复三大模式历史推荐与启动每日定时调度器
    internal func bootstrapDiscoverRecommendations() {
        loadRecommendationFeedbackFromDisk()
        rebuildDiscoverTasteProfile()

        if !isInMemoryOnly {
            setupDiscoverBackgroundScheduler()
            bootstrapPersistedDiscoverHistoryInBackground()
        } else {
            isDiscoverHistoryLoaded = true
        }
    }

    /// 后台异步恢复三大模式未过期的持久化记录，并联动执行过期批次、1天搜原图缓存、临时种子与孤儿缩略图清理
    public func bootstrapPersistedDiscoverHistoryInBackground(now: Date = Date()) {
        let feedbackSnap = recommendationFeedback
        let persistence = discoverPersistence
        let isMemOnly = isInMemoryOnly

        Task { @MainActor [weak self] in
            await persistence.migrateLegacyDailyFilesIfNeeded(feedback: feedbackSnap, now: now)
            _ = await persistence.pruneExpiredAndOrphanCaches(
                activeTrialTempURL: self?.activeTrialSession?.tempFileURL,
                activeLiveSeedURL: self?.similarSeedDescriptor?.localFileURL,
                now: now
            )
            if !isMemOnly {
                _ = await OriginalImageSearcher.shared.pruneExpiredDiskCaches(now: now)
            }
            let loadedByMode = await persistence.loadAllValidBatchesByMode(now: now)
            guard let self = self else { return }

            self.applyLoadedPersistedHistory(loadedByMode, preserveCurrentActiveIfPresent: true)
            self.isDiscoverHistoryLoaded = true

            if !self.isInMemoryOnly {
                self.checkAndCatchUpDailyDigestIfNeeded()
            }
        }
    }

    /// 将后台读取的未过期持久化批次同步至内存观察态，默认定位各模式最新一期
    internal func applyLoadedPersistedHistory(
        _ loadedByMode: [DiscoverFeedMode: [PersistedDiscoverBatch]],
        preserveCurrentActiveIfPresent: Bool = true
    ) {
        for mode in DiscoverFeedMode.allCases {
            let batches = loadedByMode[mode] ?? []
            discoverHistoryByMode[mode] = batches

            if batches.isEmpty {
                activeBatchIdByMode[mode] = nil
                continue
            }

            if preserveCurrentActiveIfPresent,
               let currentId = activeBatchIdByMode[mode],
               let existing = batches.first(where: { $0.id == currentId }) {
                if discoverPaginationByMode[mode] == nil {
                    restoreBatchIntoModeSession(existing, updateSeedState: mode == .similarSeed && similarSeedDescriptor == nil)
                }
            } else if let latest = batches.first {
                restoreBatchIntoModeSession(latest, updateSeedState: mode == .similarSeed && similarSeedDescriptor == nil)
            }
        }
    }

    /// 格式化显示每日自动更新时间（如 "08:30"）
    public var formattedDiscoverAutoRefreshTime: String {
        let h = max(0, min(23, discoverAutoRefreshMinuteOfDay / 60))
        let m = max(0, min(59, discoverAutoRefreshMinuteOfDay % 60))
        return String(format: "%02d:%02d", h, m)
    }

    /// 桥接 SwiftUI DatePicker (hourAndMinute) 的双向时间绑定
    public var discoverAutoRefreshTimeBindingDate: Date {
        get {
            let cal = Calendar.current
            var comps = cal.dateComponents([.year, .month, .day], from: Date())
            comps.hour = discoverAutoRefreshMinuteOfDay / 60
            comps.minute = discoverAutoRefreshMinuteOfDay % 60
            comps.second = 0
            return cal.date(from: comps) ?? Date()
        }
        set {
            let comps = Calendar.current.dateComponents([.hour, .minute], from: newValue)
            let minuteOfDay = (comps.hour ?? 8) * 60 + (comps.minute ?? 30)
            discoverAutoRefreshMinuteOfDay = max(0, min(1439, minuteOfDay))
        }
    }

    // MARK: - 每日定时后台静默预热调度引擎（含睡眠唤醒智能补跑）

    /// 计算给定基准时间之后的下一次每日定时刷新目标时间（纯函数，供调度与单测复用）
    public nonisolated static func nextScheduledDiscoverRefreshDate(
        minuteOfDay: Int,
        after now: Date = Date(),
        calendar: Calendar = .current
    ) -> Date {
        let clamped = max(0, min(1439, minuteOfDay))
        let targetHour = clamped / 60
        let targetMinute = clamped % 60

        var todayComps = calendar.dateComponents([.year, .month, .day], from: now)
        todayComps.hour = targetHour
        todayComps.minute = targetMinute
        todayComps.second = 0

        if let todayTarget = calendar.date(from: todayComps),
           todayTarget.timeIntervalSince(now) > 2.0 {
            return todayTarget
        }
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: now) ?? now.addingTimeInterval(86400)
        var tomorrowComps = calendar.dateComponents([.year, .month, .day], from: tomorrow)
        tomorrowComps.hour = targetHour
        tomorrowComps.minute = targetMinute
        tomorrowComps.second = 0
        return calendar.date(from: tomorrowComps) ?? now.addingTimeInterval(86400)
    }

    /// 判定启动或从睡眠唤醒时是否应当立即在后台生成/补跑今日推荐特辑（纯函数）
    /// - 严格保证「一天固定时间一次，推荐完存下来下次不用刷新」：
    ///   1. 若今日特辑已存在（`snap.dateKey == todayKey`），当天彻底锁定，绝不重复刷新；
    ///   2. 若尚未到达今日设定时刻且本地已有近期历史特辑（如昨日特辑），直接展示上一期，严格不抢跑；
    ///   3. 若已到达或超过今日设定时刻且今日尚未生成（或全新首次启动本地无任何历史特辑），立即后台补跑！
    public nonisolated static func shouldCatchUpScheduledDailyDigest(
        autoRefreshEnabled: Bool,
        scheduledMinuteOfDay: Int,
        existingSnapshot: DailyDigestSnapshot?,
        isColdStart: Bool,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> Bool {
        guard autoRefreshEnabled, !isColdStart else { return false }

        // 1. 本地尚无任何一期有效历史特辑（全新首次使用或超过 30 天均已过期）：立即在后台预热首期数据
        guard let snap = existingSnapshot, !snap.candidates.isEmpty else {
            return true
        }

        let todayKey = DailyDigestSnapshot.makeDateKey(for: now, calendar: calendar)
        // 2. 今日特辑已生成并持久化：一天固定只跑一次，当天彻底锁定不再刷新
        if snap.dateKey == todayKey {
            return false
        }

        var todayComps = calendar.dateComponents([.year, .month, .day], from: now)
        todayComps.hour = max(0, min(23, scheduledMinuteOfDay / 60))
        todayComps.minute = max(0, min(59, scheduledMinuteOfDay % 60))
        todayComps.second = 0
        let todayScheduledTime = calendar.date(from: todayComps) ?? now

        // 3. 早于今日设定时刻打开时保留展示昨日特辑不抢跑；已到或超过设定时刻（含睡眠唤醒）则立即补跑今日特辑
        return now >= todayScheduledTime
    }

    /// 判定今日固定时间更新后是否还需补跑与之同步的「猜你喜欢」每日批次
    public nonisolated static func shouldCatchUpDailySyncedForYou(
        autoRefreshEnabled: Bool,
        hasTodayDailyDigest: Bool,
        existingForYouBatches: [PersistedDiscoverBatch],
        isColdStart: Bool,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> Bool {
        guard autoRefreshEnabled, !isColdStart, hasTodayDailyDigest else { return false }
        let todayKey = DailyDigestSnapshot.makeDateKey(for: now, calendar: calendar)
        let hasTodayScheduledForYou = existingForYouBatches.contains {
            !$0.isExpired(at: now) && $0.dateKey == todayKey && $0.triggerSource == .scheduledDaily
        }
        return !hasTodayScheduledForYou
    }

    internal func setupDiscoverBackgroundScheduler() {
        scheduleDiscoverAutoRefreshTimer()
        scheduleDiscoverBackgroundMaintenanceTimer()

        if discoverWakeObserver == nil {
            discoverWakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didWakeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self = self else { return }
                    self.scheduleDiscoverAutoRefreshTimer()
                    // 睡眠唤醒后等待 3 秒待 Wi-Fi 网络恢复，按需清理过期记录并静默补跑错过的每日特辑与同步猜你喜欢
                    try? await Task.sleep(nanoseconds: 3_000_000_000)
                    await self.runBackgroundPersistenceMaintenance()
                    self.checkAndCatchUpDailyDigestIfNeeded()
                }
            }
        }
    }

    private func scheduleDiscoverBackgroundMaintenanceTimer() {
        discoverMaintenanceTimer?.invalidate()
        discoverMaintenanceTimer = Timer.scheduledTimer(withTimeInterval: 1800, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.runBackgroundPersistenceMaintenance()
            }
        }
    }

    /// 后台静默清理超过有效期的三模式推荐记录（30天/7天/1天）及超过 1 天的全网搜原图缓存，并同步刷新内存历史列表
    public func runBackgroundPersistenceMaintenance(now: Date = Date()) async {
        let trialURL = activeTrialSession?.tempFileURL
        let seedURL = similarSeedDescriptor?.localFileURL
        _ = await discoverPersistence.pruneExpiredAndOrphanCaches(
            activeTrialTempURL: trialURL,
            activeLiveSeedURL: seedURL,
            now: now
        )
        if !isInMemoryOnly {
            _ = await OriginalImageSearcher.shared.pruneExpiredDiskCaches(now: now)
        }
        let refreshed = await discoverPersistence.loadAllValidBatchesByMode(now: now)
        for mode in DiscoverFeedMode.allCases {
            let validList = refreshed[mode] ?? []
            discoverHistoryByMode[mode] = validList
            if let activeId = activeBatchIdByMode[mode],
               !validList.contains(where: { $0.id == activeId }) {
                if let nextLatest = validList.first {
                    restoreBatchIntoModeSession(nextLatest, updateSeedState: mode == .similarSeed)
                } else {
                    activeBatchIdByMode[mode] = nil
                    clearActiveModeSessionState(mode)
                }
            }
        }
    }

    public func scheduleDiscoverAutoRefreshTimer() {
        discoverAutoRefreshTimer?.invalidate()
        discoverAutoRefreshTimer = nil

        guard discoverAutoRefreshEnabled else {
            discoverNextScheduledDate = nil
            return
        }

        let now = Date()
        let nextDate = Self.nextScheduledDiscoverRefreshDate(
            minuteOfDay: discoverAutoRefreshMinuteOfDay,
            after: now
        )
        discoverNextScheduledDate = nextDate
        let delay = max(5.0, nextDate.timeIntervalSince(now))

        discoverAutoRefreshTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                self.triggerBackgroundDailyDigestPrewarm(manual: false)
                self.scheduleDiscoverAutoRefreshTimer()
            }
        }
    }

    private func checkAndCatchUpDailyDigestIfNeeded() {
        guard !isInMemoryOnly, isDiscoverHistoryLoaded, !isDiscoverLoading else { return }
        rebuildDiscoverTasteProfile()
        let isCold = discoverTasteProfile?.isColdStart ?? true
        let latestDailySnap = (discoverHistoryByMode[.dailyDigest]?.first)?.toDailyDigestSnapshot() ?? dailyDigestSnapshot

        if Self.shouldCatchUpScheduledDailyDigest(
            autoRefreshEnabled: discoverAutoRefreshEnabled,
            scheduledMinuteOfDay: discoverAutoRefreshMinuteOfDay,
            existingSnapshot: latestDailySnap,
            isColdStart: isCold
        ) {
            triggerBackgroundDailyDigestPrewarm(manual: false)
        } else if Self.shouldCatchUpDailySyncedForYou(
            autoRefreshEnabled: discoverAutoRefreshEnabled,
            hasTodayDailyDigest: hasLockedTodayDailyDigest,
            existingForYouBatches: discoverHistoryByMode[.forYou] ?? [],
            isColdStart: isCold
        ) {
            triggerBackgroundSyncedForYouOnly()
        }
    }

    /// 主动触发重新检索时立即清空指定模式的当前显示列表、旧分页会话与旧卡片焦点（历史记录完好保留在持久化库中可随时回看）
    public func resetDiscoverFeedForActiveSearch(mode: DiscoverFeedMode) {
        discoverErrorMessage = nil
        discoverTopUpTask?.cancel()
        isAutoToppingUpDiscoverPage = false
        discoverPaginationByMode[mode] = nil
        switch mode {
        case .dailyDigest:
            dailyDigestSnapshot = nil
        case .forYou:
            forYouCandidates = []
        case .similarSeed:
            similarSeedCandidates = []
        }
        if discoverFeedMode == mode {
            if case .candidate = discoverPreviewSelection {
                discoverPreviewSelection = nil
            }
            inspectingDiscoverCandidate = nil
        }
    }

    /// 今日「每日特辑」是否已生成并锁定（一天固定一次，当天不再重复刷新）
    public var hasLockedTodayDailyDigest: Bool {
        let todayKey = DailyDigestSnapshot.makeDateKey()
        if let hit = discoverHistoryByMode[.dailyDigest]?.first(where: { $0.dateKey == todayKey }),
           !hit.verifiedCandidates.isEmpty {
            return true
        }
        if let snap = dailyDigestSnapshot, snap.dateKey == todayKey, !snap.candidates.isEmpty {
            return true
        }
        return false
    }

    /// 在后台静默跑完今日「每日特辑（保留30天）」并串行接力同步更新一批「猜你喜欢（保留7天）」
    public func triggerBackgroundDailyDigestPrewarm(
        manual: Bool = false,
        alsoSyncForYou: Bool = true
    ) {
        // 当天已生成每日特辑时严格锁定：不再重刷覆盖今日每日特辑（若同步猜你喜欢尚未生成则仅后台补齐猜你喜欢）
        if hasLockedTodayDailyDigest && discoverRecallOverrideForTesting == nil {
            if manual {
                showToast("今日每日特辑已生成并锁定（一天固定一次），可在「猜你喜欢」点击换一批探索更多")
            } else if alsoSyncForYou && Self.shouldCatchUpDailySyncedForYou(
                autoRefreshEnabled: true,
                hasTodayDailyDigest: true,
                existingForYouBatches: discoverHistoryByMode[.forYou] ?? [],
                isColdStart: discoverTasteProfile?.isColdStart ?? true
            ) {
                triggerBackgroundSyncedForYouOnly()
            }
            return
        }

        if isDiscoverLoading && !manual { return }
        rebuildDiscoverTasteProfile()
        guard let profile = discoverTasteProfile else { return }

        let hasReadableSnapshot = !(dailyDigestSnapshot?.candidates.isEmpty ?? true)
        discoverFetchTask?.cancel()
        discoverTopUpTask?.cancel()
        let requestToken = UUID()
        discoverActiveRequestToken = requestToken
        isAuditingNextDiscoverPage = false
        isAutoToppingUpDiscoverPage = false
        if manual {
            isSilentDiscoverPrewarming = false
            resetDiscoverFeedForActiveSearch(mode: .dailyDigest)
        } else {
            isSilentDiscoverPrewarming = hasReadableSnapshot
            discoverErrorMessage = nil
        }
        isDiscoverLoading = true

        let ownership = LocalLibraryOwnershipIndex(wallpapers: wallpapers)
        let anchorRefs = LocalAestheticAnchorRef.makeRefs(from: wallpapers)
        let isMemOnly = isInMemoryOnly
        var baseFeedbackSnap = recommendationFeedback
        baseFeedbackSnap.pruneExpiredExposures()
        let authSnap = currentSiteAuthBundle
        let filterAI = discoverFilterAI
        let strictAspect = discoverMatchScreenAspect
        let allowNSFW = discoverAllowNSFW
        let popStrategy = discoverPopularityStrategy
        let prewarm = discoverPrewarmThumbnails
        let fixedTargetCount = PersistedDiscoverBatch.fixedPageSize
        let pageCursor = dailyRefreshPageCursor
        let testOverride = discoverRecallOverrideForTesting
        let persistence = discoverPersistence

        discoverFetchTask = Task { @MainActor [weak self] in
            guard let self = self else { return }
            let persistedKeys = await persistence.collectAllActivePersistedIdentityKeys()
            let feedbackForDaily = baseFeedbackSnap.mergingActivePersistedIdentityKeys(persistedKeys)

            let dailyBatchResult: RecommendationService.FinalizedRecommendationBatch
            var resolvedBaseline: PersonalAestheticBaseline? = nil
            if let testOverride {
                dailyBatchResult = await testOverride(.dailyDigest)
            } else {
                await AnimeQualityAndStyleService.shared.ensureAutoSilentInstallIfNeeded(isInMemoryOnly: isMemOnly)
                resolvedBaseline = prewarm
                    ? await AnimeQualityAndStyleService.shared.buildOrRefreshPersonalBaseline(from: anchorRefs)
                    : nil
                dailyBatchResult = await RecommendationService.shared.generateDailyDigest(
                    profile: profile,
                    ownership: ownership,
                    feedback: feedbackForDaily,
                    auth: authSnap,
                    filterAI: filterAI,
                    strictScreenAspect: strictAspect,
                    allowNSFW: allowNSFW,
                    popularityStrategy: popStrategy,
                    prewarmThumbnails: prewarm,
                    targetCount: fixedTargetCount,
                    pageOffset: pageCursor,
                    personalBaseline: resolvedBaseline
                )
            }
            guard !Task.isCancelled, self.discoverActiveRequestToken == requestToken else { return }

            if dailyBatchResult.candidates.isEmpty {
                self.isDiscoverLoading = false
                self.isSilentDiscoverPrewarming = false
                if manual {
                    self.discoverErrorMessage = "当前网络下暂未获取到今日推荐，请稍后重试"
                    self.showToast("当前网络下暂未获取到今日推荐，请稍后重试")
                }
                return
            }

            let now = Date()
            let todayKey = DailyDigestSnapshot.makeDateKey(for: now)
            let dailyPersisted = PersistedDiscoverBatch(
                id: PersistedDiscoverBatch.makeDailyBatchId(for: todayKey),
                mode: .dailyDigest,
                dateKey: todayKey,
                titleLabel: Self.formatDailyBatchTitle(dateKey: todayKey, generatedAt: now),
                triggerSource: .scheduledDaily,
                createdAt: now,
                updatedAt: now,
                expiresAt: now.addingTimeInterval(DiscoverFeedMode.dailyDigest.persistenceTTLSeconds),
                isRead: self.selectedSection == .discover && self.discoverFeedMode == .dailyDigest,
                verifiedCandidates: dailyBatchResult.candidates,
                pendingUnverifiedPool: dailyBatchResult.remainingUnverifiedPool
            )

            self.recommendationFeedback.recordExposedBatch(
                dailyBatchResult.candidates,
                visualAnchorsByKey: dailyBatchResult.visualAnchorsByKey,
                now: now
            )
            self.recommendationFeedback.pruneExpiredExposures(now: now)
            self.saveRecommendationFeedbackToDisk()

            self.registerAndActivatePersistedBatch(
                dailyPersisted,
                auditContext: dailyBatchResult.auditContext,
                visualAnchors: Array(dailyBatchResult.visualAnchorsByKey.values),
                makeActiveInUI: true
            )

            // 每日特辑就绪后立即解除主界面 Loading，使每日特辑 0 等待可浏览；随后在后台串行接力同步更新「猜你喜欢」
            self.isDiscoverLoading = false
            self.isSilentDiscoverPrewarming = false

            if manual {
                self.showToast("已生成今日灵感特辑（保留 30 天），正在后台同步更新猜你喜欢")
            }

            guard alsoSyncForYou, !Task.isCancelled else { return }
            // 若为真实网络环境，礼貌间隔 380ms 后串行生成「猜你喜欢」每日同步批次（携带最新今日特辑防重键，确保双流 100% 零重复）
            if testOverride == nil && !isMemOnly {
                try? await Task.sleep(nanoseconds: 380_000_000)
            }
            guard !Task.isCancelled else { return }

            await self.performBackgroundSyncedForYouGeneration(
                profile: profile,
                ownership: ownership,
                auth: authSnap,
                filterAI: filterAI,
                strictAspect: strictAspect,
                allowNSFW: allowNSFW,
                popularityStrategy: popStrategy,
                prewarm: prewarm,
                personalBaseline: resolvedBaseline,
                testOverride: testOverride
            )
            await self.runBackgroundPersistenceMaintenance()
        }
    }

    /// 单独补跑今日与每日特辑同步的「猜你喜欢」后台批次
    private func triggerBackgroundSyncedForYouOnly() {
        guard !isDiscoverLoading else { return }
        rebuildDiscoverTasteProfile()
        guard let profile = discoverTasteProfile else { return }
        let ownership = LocalLibraryOwnershipIndex(wallpapers: wallpapers)
        let anchorRefs = LocalAestheticAnchorRef.makeRefs(from: wallpapers)
        let isMemOnly = isInMemoryOnly
        let authSnap = currentSiteAuthBundle
        let filterAI = discoverFilterAI
        let strictAspect = discoverMatchScreenAspect
        let allowNSFW = discoverAllowNSFW
        let popStrategy = discoverPopularityStrategy
        let prewarm = discoverPrewarmThumbnails
        let testOverride = discoverRecallOverrideForTesting

        Task { @MainActor [weak self] in
            guard let self = self else { return }
            var baseline: PersonalAestheticBaseline? = nil
            if testOverride == nil {
                await AnimeQualityAndStyleService.shared.ensureAutoSilentInstallIfNeeded(isInMemoryOnly: isMemOnly)
                baseline = prewarm
                    ? await AnimeQualityAndStyleService.shared.buildOrRefreshPersonalBaseline(from: anchorRefs)
                    : nil
            }
            await self.performBackgroundSyncedForYouGeneration(
                profile: profile,
                ownership: ownership,
                auth: authSnap,
                filterAI: filterAI,
                strictAspect: strictAspect,
                allowNSFW: allowNSFW,
                popularityStrategy: popStrategy,
                prewarm: prewarm,
                personalBaseline: baseline,
                testOverride: testOverride
            )
        }
    }

    private func performBackgroundSyncedForYouGeneration(
        profile: UserTasteProfile,
        ownership: LocalLibraryOwnershipIndex,
        auth: SiteAuthBundle,
        filterAI: Bool,
        strictAspect: Bool,
        allowNSFW: Bool,
        popularityStrategy: DiscoverPopularityStrategy,
        prewarm: Bool,
        personalBaseline: PersonalAestheticBaseline?,
        testOverride: (@MainActor (DiscoverFeedMode) async -> RecommendationService.FinalizedRecommendationBatch)?
    ) async {
        let persistedKeys = await discoverPersistence.collectAllActivePersistedIdentityKeys()
        var latestFeedback = recommendationFeedback
        latestFeedback.pruneExpiredExposures()
        let mergedFeedback = latestFeedback.mergingActivePersistedIdentityKeys(persistedKeys)

        let fyBatchResult: RecommendationService.FinalizedRecommendationBatch
        if let testOverride {
            fyBatchResult = await testOverride(.forYou)
        } else {
            self.forYouPageCursor += 1
            fyBatchResult = await RecommendationService.shared.fetchForYouRecommendations(
                profile: profile,
                ownership: ownership,
                feedback: mergedFeedback,
                auth: auth,
                focusedClusterId: nil,
                filterAI: filterAI,
                strictScreenAspect: strictAspect,
                allowNSFW: allowNSFW,
                popularityStrategy: popularityStrategy,
                prewarmThumbnails: prewarm,
                page: self.forYouPageCursor,
                targetCount: PersistedDiscoverBatch.fixedPageSize,
                personalBaseline: personalBaseline
            )
        }
        guard !Task.isCancelled, !fyBatchResult.candidates.isEmpty else { return }

        let fyNow = Date()
        let todayKey = DailyDigestSnapshot.makeDateKey(for: fyNow)
        let fyPersisted = PersistedDiscoverBatch(
            id: PersistedDiscoverBatch.makeForYouBatchId(at: fyNow),
            mode: .forYou,
            dateKey: todayKey,
            titleLabel: Self.formatForYouBatchTitle(date: fyNow, source: .scheduledDaily),
            triggerSource: .scheduledDaily,
            createdAt: fyNow,
            updatedAt: fyNow,
            expiresAt: fyNow.addingTimeInterval(DiscoverFeedMode.forYou.persistenceTTLSeconds),
            isRead: true,
            verifiedCandidates: fyBatchResult.candidates,
            pendingUnverifiedPool: fyBatchResult.remainingUnverifiedPool
        )

        self.recommendationFeedback.recordExposedBatch(
            fyBatchResult.candidates,
            visualAnchorsByKey: fyBatchResult.visualAnchorsByKey,
            now: fyNow
        )
        self.recommendationFeedback.pruneExpiredExposures(now: fyNow)
        self.saveRecommendationFeedbackToDisk()

        // 若用户此时并未停留在旧的猜你喜欢历史批次上，自动将最新同步批次置为猜你喜欢默认批次
        let shouldActivate = !(self.selectedSection == .discover && self.discoverFeedMode == .forYou && self.isViewingHistoricalBatch)
        self.registerAndActivatePersistedBatch(
            fyPersisted,
            auditContext: fyBatchResult.auditContext,
            visualAnchors: Array(fyBatchResult.visualAnchorsByKey.values),
            makeActiveInUI: shouldActivate
        )
    }

    public func rebuildDiscoverTasteProfile() {
        let profile = UserTasteProfileBuilder.buildProfile(
            wallpapers: wallpapers,
            albums: albums,
            activeDesktopIds: activeDesktopWallpaperIds,
            environment: environment,
            feedback: recommendationFeedback
        )
        self.discoverTasteProfile = profile
    }

    /// 左侧边栏「灵感推荐」未读数量徽章（仅当今日特辑已生成且尚未点开浏览时显示）
    public var unreadDailyDiscoverBadgeCount: Int {
        let todayKey = DailyDigestSnapshot.makeDateKey()
        if let todayBatch = discoverHistoryByMode[.dailyDigest]?.first(where: { $0.dateKey == todayKey }) {
            return todayBatch.isRead ? 0 : todayBatch.verifiedCandidates.count
        }
        guard let snap = dailyDigestSnapshot,
              snap.dateKey == todayKey,
              !snap.isRead else {
            return 0
        }
        return snap.candidates.count
    }

    // MARK: - 历史批次状态查询与固定 20 张自动向前补齐动态分页引擎

    /// 当前推荐模式下的全部未过期历史批次（按时间倒序：最新在前）
    public var currentModeHistoryBatches: [PersistedDiscoverBatch] {
        discoverHistoryByMode[discoverFeedMode] ?? []
    }

    /// 当前推荐模式正在查看的持久化批次实体
    public var currentActivePersistedBatch: PersistedDiscoverBatch? {
        let list = currentModeHistoryBatches
        if let activeId = activeBatchIdByMode[discoverFeedMode],
           let hit = list.first(where: { $0.id == activeId }) {
            return hit
        }
        return list.first
    }

    /// 当前是否正在回看非最新一期的往期历史推荐
    public var isViewingHistoricalBatch: Bool {
        let list = currentModeHistoryBatches
        guard list.count > 1,
              let currentId = activeBatchIdByMode[discoverFeedMode],
              let firstId = list.first?.id else {
            return false
        }
        return currentId != firstId
    }

    /// 判断单张候选是否通过当前视图筛选开关（当次会话未离开的 softDisliked 卡片保留原位展示模糊蒙版，离开后再剔除）
    private func matchesActiveDiscoverDisplayFilters(
        _ item: RecommendationCandidate,
        in mode: DiscoverFeedMode
    ) -> Bool {
        if discoverFilterAI && item.isAIGenerated {
            return false
        }
        if !discoverAllowNSFW && item.isRestrictedNSFW {
            return false
        }
        let prefersPortraitMonitor = (discoverTasteProfile?.targetAspectCategories.isEmpty == false)
            && (discoverTasteProfile?.targetAspectCategories.isSubset(of: [.portrait]) == true)
        if discoverMatchScreenAspect && !prefersPortraitMonitor && item.aspectCategory == .portrait {
            return false
        }
        if recommendationFeedback.dismissedCandidateKeys.contains(item.uniqueKey) {
            return false
        }
        if let ak = item.normalizedArtistKey, recommendationFeedback.blockedArtists.contains(ak) {
            return false
        }
        if let aname = item.authorName?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !aname.isEmpty,
           recommendationFeedback.blockedArtists.contains(aname) {
            return false
        }
        if let focusCluster = discoverFocusedClusterId, mode != .similarSeed {
            if focusCluster == "collab_style" {
                return item.reason.kind == .collaborativeStyle || item.matchedClusterId == "collab_style"
            }
            if focusCluster == "fav_artists" {
                return item.reason.kind == .favoriteArtist || item.matchedClusterId == "fav_artists"
            }
            return item.matchedClusterId == focusCluster
        }
        return true
    }

    /// 对指定模式的全部已审候选先执行展示过滤，再按固定每页 20 张动态切片（确保任意删除、剔除或筛选后后续图片自动向前补齐满 20 张）
    public func effectiveFilteredDiscoverPages(for mode: DiscoverFeedMode) -> [[RecommendationCandidate]] {
        let rawFlat: [RecommendationCandidate]
        if let session = discoverPaginationByMode[mode] {
            rawFlat = session.verifiedFlatCandidates
        } else {
            switch mode {
            case .dailyDigest:
                rawFlat = dailyDigestSnapshot?.pages?.flatMap { $0 } ?? dailyDigestSnapshot?.candidates ?? []
            case .forYou:
                rawFlat = forYouCandidates
            case .similarSeed:
                rawFlat = similarSeedCandidates
            }
        }
        let filtered = rawFlat.filter { matchesActiveDiscoverDisplayFilters($0, in: mode) }
        return PersistedDiscoverBatch.sliceIntoFixedPages(
            filtered,
            pageSize: PersistedDiscoverBatch.fixedPageSize
        )
    }

    /// 当前激活浏览模式下经过局部兴趣簇、横竖屏与 AI 开关过滤且按每页固定 20 张自动向前补齐后的可见推荐候选列表
    public var activeDiscoverCandidates: [RecommendationCandidate] {
        let pages = effectiveFilteredDiscoverPages(for: discoverFeedMode)
        guard !pages.isEmpty else { return [] }
        let idx = max(0, min(pages.count - 1, discoverPaginationByMode[discoverFeedMode]?.currentPageIndex ?? 0))
        return pages[idx]
    }

    /// 本地筛选条件切换时的响应（0ms 本地重排分页不破坏持久化快照；若当前页不足 20 张且储备池有余量则后台自动精审补齐）
    internal func handleLocalDiscoverFilterChanged() {
        let mode = discoverFeedMode
        let pages = effectiveFilteredDiscoverPages(for: mode)
        if var session = discoverPaginationByMode[mode] {
            let maxValidIdx = max(0, pages.count - 1)
            if session.currentPageIndex > maxValidIdx {
                session.currentPageIndex = maxValidIdx
                discoverPaginationByMode[mode] = session
            }
        }
        syncActivePageSlice(for: mode, persistToDatabase: false)
        scheduleAutoTopUpIfCurrentPageUnderfilled(for: mode)
    }

    // MARK: - 灵感推荐零风控多页浏览控制器（每页固定 20 张 · 不足 20 自动向前补齐 · 翻新页懒审增量持久化）

    public var currentDiscoverPaginationSession: DiscoverFeedPaginationSession? {
        discoverPaginationByMode[discoverFeedMode]
    }

    public var currentDiscoverPageIndex: Int {
        let pages = effectiveFilteredDiscoverPages(for: discoverFeedMode)
        guard !pages.isEmpty else { return 0 }
        let rawIdx = currentDiscoverPaginationSession?.currentPageIndex ?? 0
        return max(0, min(pages.count - 1, rawIdx))
    }

    public var currentDiscoverPageNumber: Int {
        currentDiscoverPageIndex + 1
    }

    public var verifiedDiscoverPageCount: Int {
        max(1, effectiveFilteredDiscoverPages(for: discoverFeedMode).count)
    }

    public var pendingUnverifiedDiscoverCount: Int {
        currentDiscoverPaginationSession?.pendingUnverifiedPool.count ?? 0
    }

    public var estimatedTotalDiscoverPages: Int {
        let pages = effectiveFilteredDiscoverPages(for: discoverFeedMode)
        let verifiedCount = max(1, pages.count)
        let pending = pendingUnverifiedDiscoverCount
        guard pending > 0 else { return verifiedCount }
        let pageUnit = PersistedDiscoverBatch.fixedPageSize
        let lastPageDeficit = max(0, pageUnit - (pages.last?.count ?? 0))
        let remainingAfterFillingCurrent = max(0, pending - Int(Double(lastPageDeficit) * 1.45))
        guard remainingAfterFillingCurrent > 0 else { return verifiedCount }
        let extraPages = max(1, (remainingAfterFillingCurrent + pageUnit) / max(18, Int(Double(pageUnit) * 1.55)))
        return verifiedCount + extraPages
    }

    public var shouldShowDiscoverPaginationControls: Bool {
        verifiedDiscoverPageCount > 1 || pendingUnverifiedDiscoverCount > 0 || isAuditingNextDiscoverPage || isAutoToppingUpDiscoverPage
    }

    public var canGoPreviousDiscoverPage: Bool {
        !isDiscoverLoading && !isAuditingNextDiscoverPage && currentDiscoverPageIndex > 0
    }

    public var canGoNextDiscoverPage: Bool {
        guard !isDiscoverLoading && !isAuditingNextDiscoverPage else { return false }
        if currentDiscoverPageIndex + 1 < verifiedDiscoverPageCount {
            return true
        }
        return pendingUnverifiedDiscoverCount > 0
    }

    /// 同步当前分页会话激活页至各模式主候选数组与后台 SQLite 持久化记录
    internal func syncActivePageSlice(for mode: DiscoverFeedMode, persistToDatabase: Bool = true) {
        let filteredPages = effectiveFilteredDiscoverPages(for: mode)
        guard var session = discoverPaginationByMode[mode] else { return }
        if !filteredPages.isEmpty && session.currentPageIndex >= filteredPages.count {
            session.currentPageIndex = max(0, filteredPages.count - 1)
            discoverPaginationByMode[mode] = session
        }
        let slice: [RecommendationCandidate] = {
            if filteredPages.indices.contains(session.currentPageIndex) {
                return filteredPages[session.currentPageIndex]
            }
            return session.verifiedPages.first ?? []
        }()

        switch mode {
        case .dailyDigest:
            if var snap = dailyDigestSnapshot {
                snap.candidates = slice
                snap.pages = session.verifiedPages
                dailyDigestSnapshot = snap
            }
        case .forYou:
            forYouCandidates = slice
        case .similarSeed:
            similarSeedCandidates = slice
        }

        if persistToDatabase {
            syncActiveSessionToPersistence(for: mode)
        }
    }

    public func previousDiscoverPage() {
        guard canGoPreviousDiscoverPage else { return }
        goToDiscoverPage(currentDiscoverPageIndex - 1)
    }

    public func goToDiscoverPage(_ targetIndex: Int) {
        let mode = discoverFeedMode
        let pages = effectiveFilteredDiscoverPages(for: mode)
        guard var session = discoverPaginationByMode[mode], !pages.isEmpty else {
            return
        }
        if pages.indices.contains(targetIndex) {
            session.currentPageIndex = targetIndex
            discoverPaginationByMode[mode] = session
            syncActivePageSlice(for: mode, persistToDatabase: false)
            scheduleAutoTopUpIfCurrentPageUnderfilled(for: mode)
            return
        }
        if targetIndex == pages.count && !session.pendingUnverifiedPool.isEmpty {
            nextDiscoverPage()
        }
    }

    public func nextDiscoverPage() {
        let mode = discoverFeedMode
        let pages = effectiveFilteredDiscoverPages(for: mode)
        guard var session = discoverPaginationByMode[mode], !session.verifiedFlatCandidates.isEmpty else {
            return
        }
        let curIdx = currentDiscoverPageIndex
        let nextIdx = curIdx + 1
        // 1. 目标页已存在 -> 0ms 纯内存瞬时切页；若目标尾页不足 20 张且储备池仍有候选，自动后台补齐满 20 张
        if pages.indices.contains(nextIdx) {
            session.currentPageIndex = nextIdx
            discoverPaginationByMode[mode] = session
            syncActivePageSlice(for: mode, persistToDatabase: false)
            scheduleAutoTopUpIfCurrentPageUnderfilled(for: mode)
            return
        }

        // 2. 从大容量未审储备池中按需懒执行端侧抠脸精审（若当前页本身尚未满 20 张则连同缺口一并补齐 + 精审新页 20 张）
        guard !session.pendingUnverifiedPool.isEmpty,
              !isAuditingNextDiscoverPage,
              !isDiscoverLoading else {
            return
        }

        discoverTopUpTask?.cancel()
        isAutoToppingUpDiscoverPage = false
        isAuditingNextDiscoverPage = true
        if case .candidate = discoverPreviewSelection {
            discoverPreviewSelection = nil
        }
        let unverifiedSnap = session.pendingUnverifiedPool
        let alreadyAccepted = session.verifiedFlatCandidates
        let alreadyAnchors = session.accumulatedAnchors
        let ownership = LocalLibraryOwnershipIndex(wallpapers: wallpapers)
        var feedbackSnap = recommendationFeedback
        feedbackSnap.pruneExpiredExposures()
        let currentPageCount = pages.last?.count ?? PersistedDiscoverBatch.fixedPageSize
        let deficitOnCurrentLastPage = max(0, PersistedDiscoverBatch.fixedPageSize - currentPageCount)
        let auditTargetCount = PersistedDiscoverBatch.fixedPageSize + deficitOnCurrentLastPage
        let fallbackContext = RecommendationService.PageVisualAuditContext(
            seedForVisualRerank: mode == .similarSeed ? similarSeedDescriptor : nil,
            focusMode: similarExploreFocusMode,
            personalBaseline: nil,
            maxPerArtistPerPage: (mode == .similarSeed && similarExploreFocusMode == .sameArtist) ? 0 : 3,
            maxPerTagPerPage: 2,
            prewarmThumbnails: discoverPrewarmThumbnails,
            allowNSFW: discoverAllowNSFW,
            auth: currentSiteAuthBundle
        )
        let auditCtx = session.auditContext ?? fallbackContext

        discoverFetchTask?.cancel()
        let requestToken = UUID()
        discoverActiveRequestToken = requestToken
        discoverFetchTask = Task { @MainActor [weak self] in
            guard let self = self else { return }
            let nextBatch = await RecommendationService.shared.auditNextRecommendationPage(
                unverifiedPool: unverifiedSnap,
                alreadyAcceptedAcrossPages: alreadyAccepted,
                alreadyAcceptedAnchors: alreadyAnchors,
                ownership: ownership,
                feedback: feedbackSnap,
                context: auditCtx,
                targetPageSize: auditTargetCount
            )
            guard !Task.isCancelled, self.discoverActiveRequestToken == requestToken else {
                if self.discoverActiveRequestToken == requestToken {
                    self.isAuditingNextDiscoverPage = false
                }
                return
            }
            self.isAuditingNextDiscoverPage = false

            guard var latestSession = self.discoverPaginationByMode[mode] else { return }
            latestSession.pendingUnverifiedPool = nextBatch.remainingUnverifiedPool

            if nextBatch.candidates.isEmpty {
                self.discoverPaginationByMode[mode] = latestSession
                self.syncActiveSessionToPersistence(for: mode)
                let tip = (mode == .dailyDigest)
                    ? "今日特辑储备池已全部质检完毕"
                    : "当前储备池剩余候选均未通过画质与面部细节筛查，可点击「换一批」拉取全新作品池"
                self.showToast(tip)
                return
            }

            let now = Date()
            self.recommendationFeedback.recordExposedBatch(
                nextBatch.candidates,
                visualAnchorsByKey: nextBatch.visualAnchorsByKey,
                now: now
            )
            self.recommendationFeedback.pruneExpiredExposures(now: now)
            self.saveRecommendationFeedbackToDisk()

            latestSession.verifiedFlatCandidates = PersistedDiscoverBatch.deduplicateOrderedCandidates(
                latestSession.verifiedFlatCandidates + nextBatch.candidates
            )
            latestSession.accumulatedAnchors.append(contentsOf: nextBatch.visualAnchorsByKey.values)
            self.discoverPaginationByMode[mode] = latestSession

            let newFilteredPages = self.effectiveFilteredDiscoverPages(for: mode)
            let targetPageIdx = min(nextIdx, max(0, newFilteredPages.count - 1))
            self.discoverPaginationByMode[mode]?.currentPageIndex = targetPageIdx
            self.syncActivePageSlice(for: mode, persistToDatabase: true)
        }
    }

    /// 当当前页因删除单图、离开剔除不喜欢项或切换筛选开关导致不足 20 张且储备池仍有候选时，后台无感静默精审向前补齐至 20 张
    internal func scheduleAutoTopUpIfCurrentPageUnderfilled(for mode: DiscoverFeedMode) {
        guard !isInMemoryOnly,
              !isDiscoverLoading,
              !isAuditingNextDiscoverPage,
              !isAutoToppingUpDiscoverPage,
              let session = discoverPaginationByMode[mode],
              !session.pendingUnverifiedPool.isEmpty else {
            return
        }
        let pages = effectiveFilteredDiscoverPages(for: mode)
        let curIdx = max(0, min(max(0, pages.count - 1), session.currentPageIndex))
        let currentVisibleCount = pages.indices.contains(curIdx) ? pages[curIdx].count : 0
        let deficit = PersistedDiscoverBatch.fixedPageSize - currentVisibleCount
        guard deficit > 0 else { return }

        let targetBatchId = session.batchId
        let unverifiedSnap = session.pendingUnverifiedPool
        let alreadyAccepted = session.verifiedFlatCandidates
        let alreadyAnchors = session.accumulatedAnchors
        let ownership = LocalLibraryOwnershipIndex(wallpapers: wallpapers)
        var feedbackSnap = recommendationFeedback
        feedbackSnap.pruneExpiredExposures()
        let fallbackContext = RecommendationService.PageVisualAuditContext(
            seedForVisualRerank: mode == .similarSeed ? similarSeedDescriptor : nil,
            focusMode: similarExploreFocusMode,
            personalBaseline: nil,
            maxPerArtistPerPage: (mode == .similarSeed && similarExploreFocusMode == .sameArtist) ? 0 : 3,
            maxPerTagPerPage: 2,
            prewarmThumbnails: discoverPrewarmThumbnails,
            allowNSFW: discoverAllowNSFW,
            auth: currentSiteAuthBundle
        )
        let auditCtx = session.auditContext ?? fallbackContext

        isAutoToppingUpDiscoverPage = true
        discoverTopUpTask?.cancel()
        discoverTopUpTask = Task { @MainActor [weak self] in
            guard let self = self else { return }
            let topUpBatch = await RecommendationService.shared.auditNextRecommendationPage(
                unverifiedPool: unverifiedSnap,
                alreadyAcceptedAcrossPages: alreadyAccepted,
                alreadyAcceptedAnchors: alreadyAnchors,
                ownership: ownership,
                feedback: feedbackSnap,
                context: auditCtx,
                targetPageSize: max(deficit, 4)
            )
            self.isAutoToppingUpDiscoverPage = false
            guard !Task.isCancelled,
                  var latestSession = self.discoverPaginationByMode[mode],
                  latestSession.batchId == targetBatchId else {
                return
            }

            latestSession.pendingUnverifiedPool = topUpBatch.remainingUnverifiedPool
            if !topUpBatch.candidates.isEmpty {
                let now = Date()
                self.recommendationFeedback.recordExposedBatch(
                    topUpBatch.candidates,
                    visualAnchorsByKey: topUpBatch.visualAnchorsByKey,
                    now: now
                )
                self.recommendationFeedback.pruneExpiredExposures(now: now)
                self.saveRecommendationFeedbackToDisk()

                latestSession.verifiedFlatCandidates = PersistedDiscoverBatch.deduplicateOrderedCandidates(
                    latestSession.verifiedFlatCandidates + topUpBatch.candidates
                )
                latestSession.accumulatedAnchors.append(contentsOf: topUpBatch.visualAnchorsByKey.values)
            }
            self.discoverPaginationByMode[mode] = latestSession
            self.syncActivePageSlice(for: mode, persistToDatabase: true)
        }
    }

    /// 当用户进入左侧边栏「灵感推荐」工作台时触发
    public func onEnterDiscoverSection() {
        rebuildDiscoverTasteProfile()
        let todayKey = DailyDigestSnapshot.makeDateKey()

        // 若存在未读的今日特辑，进入时自动标记已读并同步持久化
        if let todayIdx = discoverHistoryByMode[.dailyDigest]?.firstIndex(where: { $0.dateKey == todayKey }) {
            if discoverHistoryByMode[.dailyDigest]?[todayIdx].isRead == false {
                discoverHistoryByMode[.dailyDigest]?[todayIdx].isRead = true
                let batchId = discoverHistoryByMode[.dailyDigest]![todayIdx].id
                if dailyDigestSnapshot?.dateKey == todayKey {
                    dailyDigestSnapshot?.isRead = true
                }
                Task { await discoverPersistence.markBatchRead(id: batchId, isRead: true) }
            }
            return
        }

        if var snap = dailyDigestSnapshot, snap.dateKey == todayKey {
            if !snap.isRead {
                snap.isRead = true
                dailyDigestSnapshot = snap
            }
            return
        }

        // 若本地已有近期未过期的历史特辑（如今天尚未到达每日固定更新时间），直接展示该历史期，绝不抢跑刷新！
        if !(discoverHistoryByMode[.dailyDigest]?.isEmpty ?? true) {
            checkAndCatchUpDailyDigestIfNeeded()
            return
        }

        if isDiscoverHistoryLoaded && !(discoverTasteProfile?.isColdStart ?? false) && !isInMemoryOnly && !isDiscoverLoading {
            checkAndCatchUpDailyDigestIfNeeded()
            if !isDiscoverLoading && (discoverHistoryByMode[.dailyDigest]?.isEmpty ?? true) {
                triggerBackgroundDailyDigestPrewarm(manual: false)
            }
        }
    }

    /// 切换推荐浏览模式（每日特辑 / 猜你喜欢 / 以图寻觅）：切换前自动清理当前页不持久化的不喜欢模糊卡片
    public func selectDiscoverFeedMode(_ mode: DiscoverFeedMode) {
        guard discoverFeedMode != mode else { return }
        purgeSoftDislikedDiscoverCandidatesOnLeave()
        discoverFeedMode = mode
        discoverErrorMessage = nil

        switch mode {
        case .dailyDigest:
            if let activeBatch = currentActivePersistedBatch, discoverPaginationByMode[.dailyDigest] == nil {
                restoreBatchIntoModeSession(activeBatch, updateSeedState: false)
            } else if (discoverHistoryByMode[.dailyDigest]?.isEmpty ?? true)
                        && (dailyDigestSnapshot?.candidates.isEmpty ?? true)
                        && !isDiscoverLoading
                        && !isInMemoryOnly
                        && !(discoverTasteProfile?.isColdStart ?? false) {
                triggerBackgroundDailyDigestPrewarm(manual: false)
            }
        case .forYou:
            if let activeBatch = currentActivePersistedBatch, discoverPaginationByMode[.forYou] == nil {
                restoreBatchIntoModeSession(activeBatch, updateSeedState: false)
            } else if (discoverHistoryByMode[.forYou]?.isEmpty ?? true)
                        && forYouCandidates.isEmpty
                        && !isDiscoverLoading
                        && !isInMemoryOnly {
                refreshCurrentDiscoverFeed(forceNextBatch: false)
            }
        case .similarSeed:
            if similarSeedDescriptor == nil,
               !hasExplicitlyEnteredSimilarDropzone,
               let activeBatch = currentActivePersistedBatch {
                restoreBatchIntoModeSession(activeBatch, updateSeedState: true)
            } else if similarSeedCandidates.isEmpty,
                      similarSeedDescriptor != nil,
                      !isDiscoverLoading,
                      !isInMemoryOnly {
                refreshCurrentDiscoverFeed(forceNextBatch: false)
            }
        }
    }

    /// 从画廊右键菜单或右侧检视面板对任意本地壁纸触发「探索相似风格壁纸」
    public func exploreSimilarStyle(for item: WallpaperItem) {
        let seed = SeedWallpaperDescriptor(from: item)
        activateSimilarSeed(seed, pushCurrentToHistory: discoverFeedMode == .similarSeed)
    }

    /// 从灵感推荐卡片或高清详情弹窗一键接力触发「以此图找相似」（无需先下载入库）
    public func exploreSimilarStyle(for candidate: RecommendationCandidate) {
        if inspectingDiscoverCandidate != nil {
            inspectingDiscoverCandidate = nil
        }
        let seed = SeedWallpaperDescriptor(from: candidate)
        activateSimilarSeed(seed, pushCurrentToHistory: true)
    }

    /// 从「全网搜原图」命中记录一键顺延探索相似壁纸
    public func exploreSimilarStyle(from match: OriginalSearchMatch, fallbackWallpaper: WallpaperItem? = nil) {
        if searchingOriginalWallpaper != nil {
            searchingOriginalWallpaper = nil
        }
        let seed = SeedWallpaperDescriptor(from: match, fallbackItem: fallbackWallpaper)
        activateSimilarSeed(seed, pushCurrentToHistory: discoverFeedMode == .similarSeed)
    }

    /// 统一激活「以图寻觅」种子，自动维护接力历史栈、24 小时持久化秒恢复、端侧 Vision 视觉特征提取与无 ID 静默逆向识图桥接
    public func activateSimilarSeed(_ newSeed: SeedWallpaperDescriptor, pushCurrentToHistory: Bool = true) {
        purgeSoftDislikedDiscoverCandidatesOnLeave()
        similarSeedBridgeTask?.cancel()
        similarSeedBridgeTask = nil

        if pushCurrentToHistory,
           let current = similarSeedDescriptor,
           current.seedKey != newSeed.seedKey {
            similarSeedHistoryStack.removeAll { $0.seedKey == newSeed.seedKey }
            similarSeedHistoryStack.append(current)
            if similarSeedHistoryStack.count > 12 {
                similarSeedHistoryStack.removeFirst(similarSeedHistoryStack.count - 12)
            }
        }

        self.hasExplicitlyEnteredSimilarDropzone = false
        self.similarSeedPageCursor = 0
        self.similarExploreFocusMode = .comprehensive
        self.similarActiveAnchorTags = nil
        self.discoverFocusedClusterId = nil
        self.discoverFeedMode = .similarSeed
        if selectedSection != .discover {
            selectedSection = .discover
        }

        // 若 24 小时持久化记录中已存在该种子的有效检索结果，0ms 直接恢复免重发网络请求
        let lookupKey = newSeed.persistenceLookupKey(focusMode: .comprehensive, activeAnchorTags: nil)
        if let cachedBatch = (discoverHistoryByMode[.similarSeed] ?? []).first(where: {
            !$0.isExpired() && $0.seedLookupKey == lookupKey && !$0.verifiedCandidates.isEmpty
        }) {
            let mergedSeed = cachedBatch.seedDescriptor ?? newSeed
            self.similarSeedDescriptor = mergedSeed
            restoreBatchIntoModeSession(cachedBatch, updateSeedState: false)
            prepareSeedFeaturesAndBridgeIfNeeded(for: mergedSeed)
            return
        }

        var initialSeed = newSeed
        if !initialSeed.hasUpstreamPlatformIdentity,
           initialSeed.localFileURL != nil,
           !isInMemoryOnly {
            initialSeed.bridgeStatus = .bridging
        }

        self.similarSeedDescriptor = initialSeed
        self.similarSeedCandidates = []
        self.discoverPaginationByMode[.similarSeed] = nil
        self.activeBatchIdByMode[.similarSeed] = nil

        prepareSeedFeaturesAndBridgeIfNeeded(for: initialSeed)
        if !isInMemoryOnly {
            refreshCurrentDiscoverFeed(forceNextBatch: false)
        }
    }

    public var canGoBackSimilarSeedHistory: Bool {
        !similarSeedHistoryStack.isEmpty
    }

    /// 回退至上一张接力探索的种子图片
    public func popPreviousSimilarSeed() {
        guard let previous = similarSeedHistoryStack.popLast() else { return }
        activateSimilarSeed(previous, pushCurrentToHistory: false)
    }

    /// 清空当前选定种子，回到「以图寻觅」灵感投放台（24 小时内的寻觅历史记录仍保留在投放台供随时一键切回）
    public func clearSimilarSeedToDropzone() {
        purgeSoftDislikedDiscoverCandidatesOnLeave()
        hasExplicitlyEnteredSimilarDropzone = true
        similarSeedBridgeTask?.cancel()
        similarSeedBridgeTask = nil
        discoverFetchTask?.cancel()
        discoverTopUpTask?.cancel()
        isDiscoverLoading = false
        isAutoToppingUpDiscoverPage = false
        discoverErrorMessage = nil
        similarSeedDescriptor = nil
        similarSeedCandidates = []
        discoverPaginationByMode[.similarSeed] = nil
        activeBatchIdByMode[.similarSeed] = nil
        similarSeedPageCursor = 0
        similarActiveAnchorTags = nil
    }

    /// 切换「以图寻觅」探索维度（综合同画风 / 同画师佳作 / 同色调搭子）：若 24h 内已有该维度持久化记录则秒切恢复
    public func setSimilarExploreFocusMode(_ mode: SimilarExploreFocusMode) {
        guard similarExploreFocusMode != mode else { return }
        purgeSoftDislikedDiscoverCandidatesOnLeave()
        similarExploreFocusMode = mode
        similarSeedPageCursor = 0
        guard let seed = similarSeedDescriptor else { return }
        let lookupKey = seed.persistenceLookupKey(focusMode: mode, activeAnchorTags: similarActiveAnchorTags)
        if let cachedBatch = (discoverHistoryByMode[.similarSeed] ?? []).first(where: {
            !$0.isExpired() && $0.seedLookupKey == lookupKey && !$0.verifiedCandidates.isEmpty
        }) {
            restoreBatchIntoModeSession(cachedBatch, updateSeedState: false)
            return
        }
        if !isInMemoryOnly {
            refreshCurrentDiscoverFeed(forceNextBatch: false)
        }
    }

    /// 判断某个种子特征标签胶囊当前是否处于参与召回的激活态
    public func isSeedAnchorTagActive(_ tagName: String) -> Bool {
        guard let explicit = similarActiveAnchorTags else {
            return true
        }
        let lower = tagName.lowercased()
        return explicit.contains(where: { $0.lowercased() == lower })
    }

    /// 点击切换种子控制台上的单个特征标签胶囊开关，并实时重搜相似推荐
    public func toggleSeedAnchorTag(_ tagName: String) {
        guard let seed = similarSeedDescriptor else { return }
        let selectableNames = seed.selectableAnchorTags(maxCount: 6).map(\.name)
        guard !selectableNames.isEmpty else { return }

        var currentSet: Set<String> = similarActiveAnchorTags ?? Set(selectableNames)
        if let hit = currentSet.first(where: { $0.lowercased() == tagName.lowercased() }) {
            currentSet.remove(hit)
        } else {
            currentSet.insert(tagName)
        }

        if currentSet.count == selectableNames.count {
            similarActiveAnchorTags = nil
        } else {
            similarActiveAnchorTags = currentSet
        }

        similarSeedPageCursor = 0
        if !isInMemoryOnly {
            refreshCurrentDiscoverFeed(forceNextBatch: false)
        }
    }

    /// 重置恢复当前种子的全部核心特征标签胶囊为全选激活态
    public func resetSeedAnchorTagsToAll() {
        guard similarActiveAnchorTags != nil else { return }
        similarActiveAnchorTags = nil
        similarSeedPageCursor = 0
        if !isInMemoryOnly, similarSeedDescriptor != nil {
            refreshCurrentDiscoverFeed(forceNextBatch: false)
        }
    }

    /// 当前种子在本地图库中匹配到的高契合度存量壁纸列表（供顶部可折叠「本地相似壁纸」双屏配对栏实时展示）
    public var localSimilarMatchesForCurrentSeed: [(item: WallpaperItem, reasonBadge: String)] {
        guard let seed = similarSeedDescriptor else { return [] }
        let visiblePool = wallpapers.filter { isWallpaperVisibleInLocalLibrary($0) }
        let targetAspects = discoverTasteProfile?.targetAspectCategories ?? []
        let matches = RecommendationService.findLocalSimilarWallpapers(
            for: seed,
            in: visiblePool,
            focusMode: similarExploreFocusMode,
            activeAnchorTags: similarActiveAnchorTags,
            targetAspectCategories: targetAspects,
            maxCount: 6
        )
        guard !matches.isEmpty else { return [] }
        let byId = Dictionary(uniqueKeysWithValues: visiblePool.map { ($0.id, $0) })
        return matches.compactMap { m in
            guard let wp = byId[m.wallpaperId] else { return nil }
            return (wp, m.reasonBadge)
        }
    }

    // MARK: - 外部拖拽图片文件与 `⌘V` 剪贴板粘贴截图零污染种子解析

    /// 从外部拖入或访达选择的任意图片文件创建零污染临时种子（若该文件已在本地图库中则直接命中原壁纸种子）
    public func exploreSimilarFromExternalFile(url: URL) {
        let standardized = url.standardizedFileURL
        if let existing = wallpapers.first(where: { !$0.isGlobalBlocked && $0.fileURL.standardizedFileURL == standardized }) {
            exploreSimilarStyle(for: existing)
            return
        }

        guard StorageService.shared.isSupportedImageFile(standardized) else {
            showToast("所选文件不是受支持的图片格式（支持 PNG / JPG / WebP / HEIC）")
            return
        }

        if similarSeedDescriptor != nil {
            discoverFetchTask?.cancel()
            discoverActiveRequestToken = UUID()
            isDiscoverLoading = false
            isAuditingNextDiscoverPage = false
            resetDiscoverFeedForActiveSearch(mode: .similarSeed)
        }
        isAnalyzingExternalSeed = true
        let stemTitle = standardized.deletingPathExtension().lastPathComponent
        let inferredPlatform = StorageService.inferPlatformMetadataFromFilename(stemTitle)
        let preferredTier = self.preferredAIModelTier
        let charThresh = self.characterConfidenceThreshold

        Task { @MainActor [weak self] in
            guard let self = self else { return }
            defer { self.isAnalyzingExternalSeed = false }

            let prepared: (tempURL: URL, hash: String, analysis: ImageAnalysisResult, fpArchive: Data?)? = await Task.detached(priority: .userInitiated) {
                let dir = StorageService.shared.trialPreviewCacheDirectory
                let fastHash = (try? StorageService.shared.computeFastFileHash(for: standardized).hash)
                    ?? UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
                let shortHash = String(fastHash.prefix(20))
                let ext = standardized.pathExtension.lowercased().isEmpty ? "png" : standardized.pathExtension.lowercased()
                let dst = dir.appendingPathComponent("ext_seed_\(shortHash).\(ext)")
                if !FileManager.default.fileExists(atPath: dst.path) {
                    try? FileManager.default.copyItem(at: standardized, to: dst)
                }
                let targetURL = FileManager.default.fileExists(atPath: dst.path) ? dst : standardized
                guard let analysis = await ImageAnalyzer.shared.analyzeImage(
                    at: targetURL,
                    sourcePlatform: inferredPlatform?.platform ?? .local,
                    preferredTier: preferredTier,
                    characterThreshold: charThresh
                ) else {
                    return nil
                }
                let fpData = await Self.extractHardwareDownsampledFeaturePrint(at: targetURL)
                return (targetURL, fastHash, analysis, fpData)
            }.value

            guard let prep = prepared else {
                self.showToast("无法读取或解析该外部图片")
                return
            }

            let seed = SeedWallpaperDescriptor.fromExternalImage(
                tempURL: prep.tempURL,
                fileHash: prep.hash,
                displayTitle: stemTitle.isEmpty ? "外部选定图片" : stemTitle,
                analysis: prep.analysis,
                inferredPlatform: inferredPlatform,
                featurePrintArchive: prep.fpArchive
            )
            self.activateSimilarSeed(seed, pushCurrentToHistory: self.similarSeedDescriptor != nil)
        }
    }

    /// 从系统剪贴板（`⌘V` 粘贴截图、浏览器右键复制图片或复制的本地图片文件）创建零污染种子并立即寻觅相似推荐
    @discardableResult
    public func exploreSimilarFromPasteboard(_ pasteboard: NSPasteboard = .general) -> Bool {
        // 1. 优先检查剪贴板中是否为访达复制的本地图片文件 URL
        if let fileURLs = pasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL],
           let firstImageURL = fileURLs.first(where: { StorageService.shared.isSupportedImageFile($0) }) {
            exploreSimilarFromExternalFile(url: firstImageURL)
            return true
        }

        // 2. 检查剪贴板中是否包含截图或网页复制的图像位图数据
        let rawImageData: Data? = {
            if let png = pasteboard.data(forType: .png), !png.isEmpty {
                return png
            }
            if let tiff = pasteboard.data(forType: .tiff),
               let rep = NSBitmapImageRep(data: tiff),
               let jpeg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.92]) {
                return jpeg
            }
            if let images = pasteboard.readObjects(forClasses: [NSImage.self], options: nil) as? [NSImage],
               let firstImg = images.first,
               let tiff = firstImg.tiffRepresentation,
               let rep = NSBitmapImageRep(data: tiff),
               let jpeg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.92]) {
                return jpeg
            }
            return nil
        }()

        guard let imgData = rawImageData else {
            showToast("剪贴板中未检测到图片，可先截图或复制任意图片再按 ⌘V")
            return false
        }

        if similarSeedDescriptor != nil {
            discoverFetchTask?.cancel()
            discoverActiveRequestToken = UUID()
            isDiscoverLoading = false
            isAuditingNextDiscoverPage = false
            resetDiscoverFeedForActiveSearch(mode: .similarSeed)
        }
        isAnalyzingExternalSeed = true
        let preferredTier = self.preferredAIModelTier
        let charThresh = self.characterConfidenceThreshold

        Task { @MainActor [weak self] in
            guard let self = self else { return }
            defer { self.isAnalyzingExternalSeed = false }

            let prepared: (tempURL: URL, hash: String, analysis: ImageAnalysisResult, fpArchive: Data?)? = await Task.detached(priority: .userInitiated) {
                let digest = SHA256.hash(data: imgData)
                let hex = digest.map { String(format: "%02x", $0) }.joined()
                let shortHash = String(hex.prefix(20))
                let isPNG = imgData.starts(with: [0x89, 0x50, 0x4E, 0x47])
                let ext = isPNG ? "png" : "jpg"
                let dst = StorageService.shared.trialPreviewCacheDirectory
                    .appendingPathComponent("clip_seed_\(shortHash).\(ext)")
                if !FileManager.default.fileExists(atPath: dst.path) {
                    try? imgData.write(to: dst, options: .atomic)
                }
                guard FileManager.default.fileExists(atPath: dst.path),
                      let analysis = await ImageAnalyzer.shared.analyzeImage(
                          at: dst,
                          sourcePlatform: .local,
                          preferredTier: preferredTier,
                          characterThreshold: charThresh
                      ) else {
                    return nil
                }
                let fpData = await Self.extractHardwareDownsampledFeaturePrint(at: dst)
                return (dst, hex, analysis, fpData)
            }.value

            guard let prep = prepared else {
                self.showToast("无法解析剪贴板图片内容")
                return
            }

            let timeFormatter = DateFormatter()
            timeFormatter.dateFormat = "HH:mm:ss"
            let clipTitle = "剪贴板图片 (\(timeFormatter.string(from: Date())))"

            let seed = SeedWallpaperDescriptor.fromExternalImage(
                tempURL: prep.tempURL,
                fileHash: prep.hash,
                displayTitle: clipTitle,
                analysis: prep.analysis,
                inferredPlatform: nil,
                featurePrintArchive: prep.fpArchive
            )
            self.activateSimilarSeed(seed, pushCurrentToHistory: self.similarSeedDescriptor != nil)
        }
        return true
    }

    // MARK: - 种子端侧 Vision 特征补齐与无 ID 图片后台自动逆向识图桥接（Auto Source-Bridge）

    private nonisolated static func extractHardwareDownsampledFeaturePrint(at url: URL) async -> Data? {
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
        guard let cg = CGImageSourceCreateThumbnailAtIndex(imgSource, 0, thumbOpts as CFDictionary) else {
            return nil
        }
        return await DislikeSteeringEngine.computeArchivedFeaturePrintAsync(from: cg)
    }

    private func prepareSeedFeaturesAndBridgeIfNeeded(for seed: SeedWallpaperDescriptor) {
        let targetSeedKey = seed.seedKey
        let authSnap = currentSiteAuthBundle
        let shouldNetworkBridge = !isInMemoryOnly && !seed.hasUpstreamPlatformIdentity && seed.localFileURL != nil

        similarSeedBridgeTask = Task { @MainActor [weak self] in
            guard let self = self else { return }

            // 1. 补齐种子的端侧 Vision VNFeaturePrintObservation 归档（供候选 720px 缩略图精排比对）
            if seed.featurePrintArchive == nil {
                var extractedArchive: Data? = nil
                if let localURL = seed.localFileURL {
                    extractedArchive = await Self.extractHardwareDownsampledFeaturePrint(at: localURL)
                } else if let remotePrev = seed.remotePreviewURL, !self.isInMemoryOnly {
                    if let nsImg = await ThumbnailCache.shared.remotePreviewImage(
                        primaryURL: remotePrev,
                        fallbackURL: seed.remoteFallbackPreviewURL,
                        referer: seed.remoteRefererURL,
                        maxPixel: 720
                    ), let cg = nsImg.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                        extractedArchive = await DislikeSteeringEngine.computeArchivedFeaturePrintAsync(from: cg)
                    }
                }

                guard !Task.isCancelled, self.similarSeedDescriptor?.seedKey == targetSeedKey else { return }
                if let fp = extractedArchive {
                    self.similarSeedDescriptor = self.similarSeedDescriptor?.withFeaturePrintArchive(fp)
                }
            }

            // 2. 若种子为无平台 ID 的纯本地图片或外部拖图/截图，自动静默执行逆向识图桥接原站 Pixiv/Booru 协同血统
            guard shouldNetworkBridge,
                  let localURL = seed.localFileURL,
                  !Task.isCancelled else {
                return
            }

            let hints = OriginalSearchLocalHints(
                knownPlatform: seed.platform == .local ? nil : seed.platform,
                knownArtworkId: seed.artworkId,
                styleCategory: seed.styleCategory
            )

            let matches = (try? await OriginalImageSearcher.shared.searchOriginalSources(
                for: localURL,
                cacheKey: seed.localFileHash,
                forceRefresh: false,
                auth: authSnap,
                hints: hints
            )) ?? []

            guard !Task.isCancelled,
                  let currentSeed = self.similarSeedDescriptor,
                  currentSeed.seedKey == targetSeedKey else {
                return
            }

            let highConfMatches = matches.filter { !$0.isLowConfidenceCandidate && $0.similarityPercent >= 80 }
            let bestMatch: OriginalSearchMatch? = highConfMatches.first(where: {
                $0.platform == .pixiv || PlatformMetadataFetcher.extractPixivIdFromSourceURL($0.sourcePageUrl) != nil
            }) ?? highConfMatches.first(where: {
                $0.platform == .wallhaven
            }) ?? highConfMatches.first

            guard let match = bestMatch else {
                self.similarSeedDescriptor = currentSeed.withBridgeStatus(.localFeaturesOnly)
                return
            }

            // 若反查出 Pixiv ID，尝试通过公开接口顺手拉取官方中文标签与数字画师 UID，使协同与同画师通道完整解锁
            var extraTags: [String] = []
            var fetchedTitle: String? = nil
            var fetchedAuthorName: String? = nil
            var fetchedAuthorId: String? = nil

            let resolvedPxId: String? = {
                if match.platform == .pixiv, let aid = match.artworkId, aid.allSatisfy(\.isNumber), !aid.isEmpty {
                    return aid
                }
                return PlatformMetadataFetcher.extractPixivIdFromSourceURL(match.sourcePageUrl)
            }()

            if let pxId = resolvedPxId,
               let pxMeta = try? await PlatformMetadataFetcher.shared.fetchPixivMetadata(illustId: pxId, auth: authSnap) {
                extraTags = pxMeta.tags
                fetchedTitle = pxMeta.originalTitle
                fetchedAuthorName = pxMeta.authorName
                fetchedAuthorId = pxMeta.authorId
            }

            guard !Task.isCancelled,
                  let latestSeed = self.similarSeedDescriptor,
                  latestSeed.seedKey == targetSeedKey else {
                return
            }

            let enriched = latestSeed.mergingBridgedProvenance(
                from: match,
                extraTags: extraTags,
                bridgedTitle: fetchedTitle,
                bridgedAuthorName: fetchedAuthorName,
                bridgedAuthorId: fetchedAuthorId
            )

            let unlockedNewIdentity = (latestSeed.resolvedPixivId == nil && enriched.resolvedPixivId != nil)
                || (latestSeed.resolvedWallhavenId == nil && enriched.resolvedWallhavenId != nil)
                || (latestSeed.authorId == nil && enriched.authorId != nil)
                || (enriched.selectableAnchorTags().count > latestSeed.selectableAnchorTags().count)

            self.similarSeedDescriptor = enriched

            // 若用户在桥接完成前尚未手动自定义标签过滤，保持全选最新融合标签并无感触发一次协同增强重召回
            if unlockedNewIdentity && self.discoverFeedMode == .similarSeed {
                self.similarSeedPageCursor = 0
                self.refreshCurrentDiscoverFeed(forceNextBatch: true)
            }
        }
    }

    /// 刷新当前激活的推荐流（每日特辑当天生成后严格锁定不再重刷；猜你喜欢「换一批」追加新 7 天持久化批次；以图寻觅持久化 1 天）
    public func refreshCurrentDiscoverFeed(forceNextBatch: Bool) {
        purgeSoftDislikedDiscoverCandidatesOnLeave()
        rebuildDiscoverTasteProfile()
        guard let profile = discoverTasteProfile else { return }

        let mode = discoverFeedMode

        // 1. 每日特辑一天固定一次：若今日特辑已持久化锁定，直接切换到今日特辑展示，绝不重复请求覆盖
        if mode == .dailyDigest && hasLockedTodayDailyDigest && discoverRecallOverrideForTesting == nil {
            let todayKey = DailyDigestSnapshot.makeDateKey()
            if let todayBatch = discoverHistoryByMode[.dailyDigest]?.first(where: { $0.dateKey == todayKey }) {
                selectPersistedDiscoverBatch(todayBatch.id, in: .dailyDigest)
            }
            return
        }

        // 2. 非强制换一批时，若对应模式已有未过期的持久化记录，0ms 直接复用无需请求远端
        if !forceNextBatch && discoverRecallOverrideForTesting == nil {
            switch mode {
            case .dailyDigest:
                if let latest = discoverHistoryByMode[.dailyDigest]?.first, !latest.isExpired() {
                    restoreBatchIntoModeSession(latest, updateSeedState: false)
                    return
                }
            case .forYou:
                if let latest = discoverHistoryByMode[.forYou]?.first, !latest.isExpired() {
                    restoreBatchIntoModeSession(latest, updateSeedState: false)
                    return
                }
            case .similarSeed:
                if let seed = similarSeedDescriptor {
                    let lookupKey = seed.persistenceLookupKey(
                        focusMode: similarExploreFocusMode,
                        activeAnchorTags: similarActiveAnchorTags
                    )
                    if let hit = (discoverHistoryByMode[.similarSeed] ?? []).first(where: {
                        !$0.isExpired() && $0.seedLookupKey == lookupKey && !$0.verifiedCandidates.isEmpty
                    }) {
                        restoreBatchIntoModeSession(hit, updateSeedState: false)
                        return
                    }
                }
            }
        }

        discoverFetchTask?.cancel()
        discoverTopUpTask?.cancel()
        let requestToken = UUID()
        discoverActiveRequestToken = requestToken
        isAuditingNextDiscoverPage = false
        isAutoToppingUpDiscoverPage = false
        isSilentDiscoverPrewarming = false
        resetDiscoverFeedForActiveSearch(mode: mode)
        isDiscoverLoading = true

        let ownership = LocalLibraryOwnershipIndex(wallpapers: wallpapers)
        var baseFeedbackSnap = recommendationFeedback
        baseFeedbackSnap.pruneExpiredExposures()
        let authSnap = currentSiteAuthBundle
        let filterAI = discoverFilterAI
        let strictAspect = discoverMatchScreenAspect
        let allowNSFW = discoverAllowNSFW
        let popStrategy = discoverPopularityStrategy
        let prewarm = discoverPrewarmThumbnails
        let fixedTarget = PersistedDiscoverBatch.fixedPageSize
        let focusCluster = discoverFocusedClusterId
        let seedSnap = similarSeedDescriptor
        let simFocusMode = similarExploreFocusMode
        let simActiveTags = similarActiveAnchorTags
        let persistence = discoverPersistence

        if forceNextBatch {
            switch mode {
            case .dailyDigest:
                dailyRefreshPageCursor += 1
            case .forYou:
                forYouPageCursor += 1
            case .similarSeed:
                similarSeedPageCursor += 1
            }
        }
        let dailyPage = dailyRefreshPageCursor
        let fyPage = forYouPageCursor
        let simPage = similarSeedPageCursor
        let anchorRefs = LocalAestheticAnchorRef.makeRefs(from: wallpapers)
        let isMemOnly = isInMemoryOnly
        let testOverride = discoverRecallOverrideForTesting

        discoverFetchTask = Task { @MainActor [weak self] in
            guard let self = self else { return }
            let persistedKeys = await persistence.collectAllActivePersistedIdentityKeys()
            var feedbackSnap = baseFeedbackSnap.mergingActivePersistedIdentityKeys(persistedKeys)

            var batch: RecommendationService.FinalizedRecommendationBatch
            var resolvedBaseline: PersonalAestheticBaseline? = nil
            if let testOverride {
                batch = await testOverride(mode)
            } else {
                await AnimeQualityAndStyleService.shared.ensureAutoSilentInstallIfNeeded(isInMemoryOnly: isMemOnly)
                resolvedBaseline = prewarm
                    ? await AnimeQualityAndStyleService.shared.buildOrRefreshPersonalBaseline(from: anchorRefs)
                    : nil

                batch = await Self.executeDiscoverRecall(
                    mode: mode,
                    profile: profile,
                    ownership: ownership,
                    feedback: feedbackSnap,
                    auth: authSnap,
                    filterAI: filterAI,
                    strictAspect: strictAspect,
                    allowNSFW: allowNSFW,
                    popularityStrategy: popStrategy,
                    prewarm: prewarm,
                    dailyTarget: fixedTarget,
                    focusCluster: focusCluster,
                    seedSnap: seedSnap,
                    simFocusMode: simFocusMode,
                    simActiveTags: simActiveTags,
                    dailyPage: dailyPage,
                    fyPage: fyPage,
                    simPage: simPage,
                    personalBaseline: resolvedBaseline
                )

                // 若连续多次「换一批」耗尽细分方向未见库存，保留当前仍在持久化有效期内的图片不重推，仅释放更早的旧曝光历史并回绕页码
                if batch.candidates.isEmpty && forceNextBatch && !feedbackSnap.recentDailyExposedAt.isEmpty {
                    let sortedKeys = self.recommendationFeedback.recentDailyExposedAt
                        .filter { !persistedKeys.contains($0.key) }
                        .sorted { $0.value < $1.value }
                        .map(\.key)
                    if !sortedKeys.isEmpty {
                        let dropCount = max(1, sortedKeys.count / 2)
                        for k in sortedKeys.prefix(dropCount) {
                            self.recommendationFeedback.recentDailyExposedAt.removeValue(forKey: k)
                        }
                    }
                    if self.recommendationFeedback.recentExposedVisualRecords.count > 1 {
                        let vDrop = max(1, self.recommendationFeedback.recentExposedVisualRecords.count / 2)
                        self.recommendationFeedback.recentExposedVisualRecords.removeFirst(vDrop)
                    }
                    feedbackSnap = self.recommendationFeedback.mergingActivePersistedIdentityKeys(persistedKeys)
                    self.dailyRefreshPageCursor = 0
                    self.forYouPageCursor = 1
                    self.similarSeedPageCursor = 0
                    batch = await Self.executeDiscoverRecall(
                        mode: mode,
                        profile: profile,
                        ownership: ownership,
                        feedback: feedbackSnap,
                        auth: authSnap,
                        filterAI: filterAI,
                        strictAspect: strictAspect,
                        allowNSFW: allowNSFW,
                        popularityStrategy: popStrategy,
                        prewarm: prewarm,
                        dailyTarget: fixedTarget,
                        focusCluster: focusCluster,
                        seedSnap: seedSnap,
                        simFocusMode: simFocusMode,
                        simActiveTags: simActiveTags,
                        dailyPage: 0,
                        fyPage: 1,
                        simPage: 0,
                        personalBaseline: resolvedBaseline
                    )
                }
            }

            guard !Task.isCancelled, self.discoverActiveRequestToken == requestToken else { return }
            self.isDiscoverLoading = false
            self.isSilentDiscoverPrewarming = false

            if batch.candidates.isEmpty {
                self.discoverErrorMessage = "暂未找到符合当前筛选与网络环境的新壁纸，可尝试放宽比例限制或点击重试"
                return
            }

            let now = Date()
            let todayKey = DailyDigestSnapshot.makeDateKey(for: now)
            self.recommendationFeedback.recordExposedBatch(
                batch.candidates,
                visualAnchorsByKey: batch.visualAnchorsByKey,
                now: now
            )
            self.recommendationFeedback.pruneExpiredExposures(now: now)
            self.saveRecommendationFeedbackToDisk()

            let persistedBatch: PersistedDiscoverBatch
            switch mode {
            case .dailyDigest:
                persistedBatch = PersistedDiscoverBatch(
                    id: PersistedDiscoverBatch.makeDailyBatchId(for: todayKey),
                    mode: .dailyDigest,
                    dateKey: todayKey,
                    titleLabel: Self.formatDailyBatchTitle(dateKey: todayKey, generatedAt: now),
                    triggerSource: .scheduledDaily,
                    createdAt: now,
                    updatedAt: now,
                    expiresAt: now.addingTimeInterval(DiscoverFeedMode.dailyDigest.persistenceTTLSeconds),
                    isRead: self.selectedSection == .discover,
                    verifiedCandidates: batch.candidates,
                    pendingUnverifiedPool: batch.remainingUnverifiedPool
                )

            case .forYou:
                persistedBatch = PersistedDiscoverBatch(
                    id: PersistedDiscoverBatch.makeForYouBatchId(at: now),
                    mode: .forYou,
                    dateKey: todayKey,
                    titleLabel: Self.formatForYouBatchTitle(date: now, source: .manualRefresh),
                    triggerSource: .manualRefresh,
                    createdAt: now,
                    updatedAt: now,
                    expiresAt: now.addingTimeInterval(DiscoverFeedMode.forYou.persistenceTTLSeconds),
                    isRead: true,
                    focusedClusterId: focusCluster,
                    verifiedCandidates: batch.candidates,
                    pendingUnverifiedPool: batch.remainingUnverifiedPool
                )

            case .similarSeed:
                let lookupKey = seedSnap?.persistenceLookupKey(
                    focusMode: simFocusMode,
                    activeAnchorTags: simActiveTags
                ) ?? UUID().uuidString.lowercased()
                persistedBatch = PersistedDiscoverBatch(
                    id: PersistedDiscoverBatch.makeSimilarBatchId(lookupKey: lookupKey),
                    mode: .similarSeed,
                    dateKey: todayKey,
                    seedLookupKey: lookupKey,
                    titleLabel: Self.formatSimilarBatchTitle(seed: seedSnap, focusMode: simFocusMode, date: now),
                    triggerSource: .seedSearch,
                    createdAt: now,
                    updatedAt: now,
                    expiresAt: now.addingTimeInterval(DiscoverFeedMode.similarSeed.persistenceTTLSeconds),
                    isRead: true,
                    seedDescriptor: seedSnap,
                    similarFocusMode: simFocusMode,
                    activeAnchorTags: simActiveTags.map { Array($0).sorted() },
                    verifiedCandidates: batch.candidates,
                    pendingUnverifiedPool: batch.remainingUnverifiedPool
                )
            }

            self.registerAndActivatePersistedBatch(
                persistedBatch,
                auditContext: batch.auditContext,
                visualAnchors: Array(batch.visualAnchorsByKey.values),
                makeActiveInUI: true
            )
            self.scheduleAutoTopUpIfCurrentPageUnderfilled(for: mode)

            // 若本次是在首次冷启动/首进时生成了今日每日特辑，且尚无今日同步的猜你喜欢，后台自动串行同步生成一批猜你喜欢
            if mode == .dailyDigest && testOverride == nil && !isMemOnly {
                if Self.shouldCatchUpDailySyncedForYou(
                    autoRefreshEnabled: true,
                    hasTodayDailyDigest: true,
                    existingForYouBatches: self.discoverHistoryByMode[.forYou] ?? [],
                    isColdStart: false,
                    now: now
                ) {
                    try? await Task.sleep(nanoseconds: 380_000_000)
                    guard !Task.isCancelled else { return }
                    await self.performBackgroundSyncedForYouGeneration(
                        profile: profile,
                        ownership: ownership,
                        auth: authSnap,
                        filterAI: filterAI,
                        strictAspect: strictAspect,
                        allowNSFW: allowNSFW,
                        popularityStrategy: popStrategy,
                        prewarm: prewarm,
                        personalBaseline: resolvedBaseline,
                        testOverride: nil
                    )
                }
            }
        }
    }

    private static func executeDiscoverRecall(
        mode: DiscoverFeedMode,
        profile: UserTasteProfile,
        ownership: LocalLibraryOwnershipIndex,
        feedback: RecommendationFeedbackStore,
        auth: SiteAuthBundle,
        filterAI: Bool,
        strictAspect: Bool,
        allowNSFW: Bool,
        popularityStrategy: DiscoverPopularityStrategy,
        prewarm: Bool,
        dailyTarget: Int,
        focusCluster: String?,
        seedSnap: SeedWallpaperDescriptor?,
        simFocusMode: SimilarExploreFocusMode = .comprehensive,
        simActiveTags: Set<String>? = nil,
        dailyPage: Int,
        fyPage: Int,
        simPage: Int,
        personalBaseline: PersonalAestheticBaseline? = nil
    ) async -> RecommendationService.FinalizedRecommendationBatch {
        switch mode {
        case .dailyDigest:
            return await RecommendationService.shared.generateDailyDigest(
                profile: profile,
                ownership: ownership,
                feedback: feedback,
                auth: auth,
                filterAI: filterAI,
                strictScreenAspect: strictAspect,
                allowNSFW: allowNSFW,
                popularityStrategy: popularityStrategy,
                prewarmThumbnails: prewarm,
                targetCount: dailyTarget,
                pageOffset: dailyPage,
                personalBaseline: personalBaseline
            )
        case .forYou:
            return await RecommendationService.shared.fetchForYouRecommendations(
                profile: profile,
                ownership: ownership,
                feedback: feedback,
                auth: auth,
                focusedClusterId: focusCluster,
                filterAI: filterAI,
                strictScreenAspect: strictAspect,
                allowNSFW: allowNSFW,
                popularityStrategy: popularityStrategy,
                prewarmThumbnails: prewarm,
                page: fyPage,
                targetCount: 20,
                personalBaseline: personalBaseline
            )
        case .similarSeed:
            guard let seed = seedSnap else {
                return RecommendationService.FinalizedRecommendationBatch(candidates: [], visualAnchorsByKey: [:])
            }
            return await RecommendationService.shared.fetchSimilarStyleRecommendations(
                for: seed,
                profile: profile,
                ownership: ownership,
                feedback: feedback,
                auth: auth,
                focusMode: simFocusMode,
                activeAnchorTags: simActiveTags,
                filterAI: filterAI,
                strictScreenAspect: strictAspect,
                allowNSFW: allowNSFW,
                popularityStrategy: popularityStrategy,
                pageOffset: simPage,
                prewarmThumbnails: prewarm,
                targetCount: targetCountFallback(20),
                personalBaseline: personalBaseline
            )
        }
    }

    private static func targetCountFallback(_ value: Int) -> Int { value }

    // MARK: - 0 图冷启动审美破冰配置

    public func applyColdStartPreferences(
        styles: Set<WallpaperStyleCategory>,
        brightness: BrightnessLevel?
    ) {
        let effectiveStyles = styles.isEmpty ? Set([WallpaperStyleCategory.anime, .nightSky]) : styles
        recommendationFeedback.coldStartPreferredStyles = effectiveStyles
        recommendationFeedback.coldStartBrightness = brightness
        saveRecommendationFeedbackToDisk()
        rebuildDiscoverTasteProfile()
        if !isInMemoryOnly {
            refreshCurrentDiscoverFeed(forceNextBatch: false)
        }
    }

    // MARK: - 零污染「桌面一键试映」（Live Desktop Trial）

    /// 将推荐壁纸下载至临时缓存目录并直接铺上真机桌面试映（不写入 SwiftData 图库）
    public func startDesktopTrial(for candidate: RecommendationCandidate) {
        guard isPreparingTrialKey != candidate.uniqueKey else { return }
        isPreparingTrialKey = candidate.uniqueKey
        let authSnap = currentSiteAuthBundle

        // 若当前已在试映另一张图，继承最初进入试映前备份的原桌面快照（确保连续试映多张后仍能一键恢复原桌面与各桌面空间）
        let preservedActiveWPs = activeTrialSession?.savedActiveScreenWallpapers ?? activeScreenWallpapers
        let preservedScalingModes = activeTrialSession?.savedActiveScreenScalingModes ?? activeScreenScalingModes
        let preservedSpaceWPs = activeTrialSession?.savedActiveSpaceWallpapers ?? activeSpaceWallpapers
        let preservedSpaceScaling = activeTrialSession?.savedActiveSpaceScalingModes ?? activeSpaceScalingModes
        let preservedWasPaused = activeTrialSession?.wasEnginePausedBeforeTrial ?? isEnginePaused
        var preservedSystemURLs = activeTrialSession?.savedSystemDesktopURLsByScreenId ?? [:]
        if activeTrialSession == nil {
            for sc in environment.screens {
                if let nsScreen = WallpaperApplier.shared.findNSScreen(matching: sc),
                   let currentURL = NSWorkspace.shared.desktopImageURL(for: nsScreen) {
                    preservedSystemURLs[sc.id] = currentURL
                }
            }
        }

        Task { @MainActor [weak self] in
            guard let self = self else { return }
            defer {
                if self.isPreparingTrialKey == candidate.uniqueKey {
                    self.isPreparingTrialKey = nil
                }
            }

            do {
                let tempURL = try await Self.prepareTrialImageFile(for: candidate, auth: authSnap)
                // 暂停后台自动轮播计时器，避免试映期间被自动切图打断
                self.stopRotationTimer()

                let scaling = self.activeRule?.scalingMode ?? self.fallbackScalingMode
                let preferDark = (self.environment.appearance == .dark)
                _ = WallpaperApplier.shared.applyWallpaperToAllScreens(
                    fileURL: tempURL,
                    primaryHex: candidate.primaryHexHint,
                    scalingMode: scaling,
                    preferDarkBackdrop: preferDark
                )

                self.activeTrialSession = DesktopTrialSession(
                    candidate: candidate,
                    tempFileURL: tempURL,
                    savedActiveScreenWallpapers: preservedActiveWPs,
                    savedActiveScreenScalingModes: preservedScalingModes,
                    savedActiveSpaceWallpapers: preservedSpaceWPs,
                    savedActiveSpaceScalingModes: preservedSpaceScaling,
                    savedSystemDesktopURLsByScreenId: preservedSystemURLs,
                    wasEnginePausedBeforeTrial: preservedWasPaused
                )
                self.showToast("正在桌面试映《\(candidate.title)》，满意可一键存入图册")
            } catch {
                self.showToast("试映加载失败：\(error.localizedDescription)")
            }
        }
    }

    /// 在当前可见推荐列表中顺次试映下一张候选壁纸
    public func trialNextDiscoverCandidate() {
        let visible = activeDiscoverCandidates.filter { !isCandidateSoftDisliked($0) }
        let pool = visible.isEmpty ? activeDiscoverCandidates : visible
        guard !pool.isEmpty else { return }
        if let currentKey = activeTrialSession?.candidate.uniqueKey,
           let idx = pool.firstIndex(where: { $0.uniqueKey == currentKey }) {
            let nextIdx = (idx + 1) % pool.count
            startDesktopTrial(for: pool[nextIdx])
        } else if let first = pool.first {
            startDesktopTrial(for: first)
        }
    }

    /// 桌面试映横幅快捷动作：标记当前试映壁纸为「不喜欢」（原卡片覆上高斯模糊蒙版并采集画风/影调负样本），同时无缝切至下一张健康候选继续试映
    public func dislikeCurrentTrialAndSwitchNext() {
        guard let current = activeTrialSession?.candidate else { return }
        if !isCandidateSoftDisliked(current) {
            toggleSoftDislikeCandidate(current, silentToast: true)
        }
        let healthyRemaining = activeDiscoverCandidates.filter {
            !isCandidateSoftDisliked($0) && $0.uniqueKey != current.uniqueKey
        }
        if let next = healthyRemaining.first {
            // 按原列表顺序寻找排在当前试映图之后的下一张健康候选
            let allList = activeDiscoverCandidates
            if let curIdx = allList.firstIndex(where: { $0.uniqueKey == current.uniqueKey }) {
                let orderedAfter = (Array(allList.dropFirst(curIdx + 1)) + Array(allList.prefix(curIdx)))
                    .first(where: { !isCandidateSoftDisliked($0) })
                startDesktopTrial(for: orderedAfter ?? next)
            } else {
                startDesktopTrial(for: next)
            }
            showToast("已记录画风偏好并切换试映下一张（下方原卡片可随时点击恢复）")
        } else {
            restoreDesktopFromTrial()
            showToast("当前页已无更多未标记壁纸，已恢复原桌面")
        }
    }

    /// 退出桌面试映并一键恢复试映前的原始桌面壁纸与轮播状态
    public func restoreDesktopFromTrial() {
        guard let session = activeTrialSession else { return }
        activeTrialSession = nil

        let preferDark = (environment.appearance == .dark)
        var restoredFromLibrary = false

        if isIndependentSpaceWallpaperMode && !session.savedActiveSpaceWallpapers.isEmpty {
            for sc in environment.screens {
                guard let nsScreen = WallpaperApplier.shared.findNSScreen(matching: sc) else { continue }
                let scSpaces = spaces(for: sc)
                let siblingNums = scSpaces.map(\.spaceNumber)
                for sp in scSpaces {
                    let slotKey = Self.makeSpaceSlotKey(screenId: sc.id, spaceNumber: sp.spaceNumber)
                    if let wpId = session.savedActiveSpaceWallpapers[slotKey],
                       let wp = wallpapers.first(where: { $0.id == wpId }) {
                        let scale = session.savedActiveSpaceScalingModes[slotKey] ?? fallbackScalingMode
                        _ = WallpaperApplier.shared.applyWallpaper(
                            fileURL: wp.fileURL,
                            primaryHex: wp.primaryHex,
                            scalingMode: scale,
                            preferDarkBackdrop: preferDark,
                            to: nsScreen,
                            targetSpaceNumber: sp.spaceNumber,
                            isTargetSpaceCurrentlyActive: sp.isActive,
                            siblingSpaceNumbersOnScreen: siblingNums,
                            syncToSystem: sp.isActive
                        )
                        restoredFromLibrary = true
                    }
                }
            }
        } else {
            for sc in environment.screens {
                guard let nsScreen = WallpaperApplier.shared.findNSScreen(matching: sc) else { continue }
                if let wpId = session.savedActiveScreenWallpapers[sc.id],
                   let wp = wallpapers.first(where: { $0.id == wpId }) {
                    let scale = session.savedActiveScreenScalingModes[sc.id] ?? fallbackScalingMode
                    _ = WallpaperApplier.shared.applyWallpaper(
                        fileURL: wp.fileURL,
                        primaryHex: wp.primaryHex,
                        scalingMode: scale,
                        preferDarkBackdrop: preferDark,
                        to: nsScreen
                    )
                    restoredFromLibrary = true
                } else if let origSysURL = session.savedSystemDesktopURLsByScreenId[sc.id] {
                    _ = WallpaperApplier.shared.applyWallpaper(
                        fileURL: origSysURL,
                        primaryHex: "#1E222D",
                        scalingMode: fallbackScalingMode,
                        preferDarkBackdrop: preferDark,
                        to: nsScreen
                    )
                }
            }
        }

        if !restoredFromLibrary && session.savedSystemDesktopURLsByScreenId.isEmpty {
            WallpaperApplier.shared.releaseDesktopOverlays()
        }

        activeSpaceWallpapers = session.savedActiveSpaceWallpapers
        activeSpaceScalingModes = session.savedActiveSpaceScalingModes
        activeScreenWallpapers = session.savedActiveScreenWallpapers
        activeScreenScalingModes = session.savedActiveScreenScalingModes
        if !session.wasEnginePausedBeforeTrial && !isEnginePaused {
            scheduleRotationTimer()
        }
        showToast("已退出试映并恢复原桌面壁纸")
    }

    private nonisolated static func safeCandidateCacheToken(for uniqueKey: String) -> String {
        uniqueKey
            .replacingOccurrences(of: ":", with: "_")
            .replacingOccurrences(of: "/", with: "_")
    }

    /// O(1) 检查零污染临时缓存目录中是否已经存在指定推荐候选的无损真原图文件（排除 `_prev` 降级预览图）
    public nonisolated static func existingCachedLosslessOriginalURL(for candidate: RecommendationCandidate) -> URL? {
        // 若 originalImageUrl 本身是本地有效文件（如离线测试环境），直接原位命中
        if let directURL = URL(string: candidate.originalImageUrl), directURL.isFileURL,
           QuickLookPreviewCoordinator.checkFileAvailability(at: directURL) == .ready {
            return directURL
        }
        let safeKey = safeCandidateCacheToken(for: candidate.uniqueKey)
        let dir = StorageService.shared.trialPreviewCacheDirectory
        for ext in ["png", "jpg", "jpeg", "webp", "heic"] {
            let existing = dir.appendingPathComponent("trial_\(safeKey).\(ext)")
            if QuickLookPreviewCoordinator.checkFileAvailability(at: existing) == .ready {
                return existing
            }
        }
        return nil
    }

    /// 查询或下载推荐候选的最佳原图文件至零污染临时缓存目录（与「桌面试映」和「空格 Quick Look 预览」共享同一缓存，避免重复消耗流量）
    public static func resolveOrDownloadOriginalPreviewFile(
        for candidate: RecommendationCandidate,
        auth: SiteAuthBundle
    ) async throws -> (fileURL: URL, isLosslessOriginal: Bool) {
        if let cachedOriginal = existingCachedLosslessOriginalURL(for: candidate) {
            return (cachedOriginal, true)
        }

        let safeKey = safeCandidateCacheToken(for: candidate.uniqueKey)
        let dir = StorageService.shared.trialPreviewCacheDirectory

        // 解析最佳下载直链（对 Pixiv 作品优先查询 img-original 真原图直链，若未配 Cookie 或受限则回退使用 1200px 完整画幅预览图）
        var resolvedCandidate = candidate
        var usedFallbackPreviewLink = false
        if candidate.platform == .pixiv {
            if let pxMeta = try? await PlatformMetadataFetcher.shared.fetchPixivMetadata(
                illustId: candidate.artworkId,
                auth: auth
            ), let orig = pxMeta.originalImageUrl, !orig.isEmpty {
                resolvedCandidate.originalImageUrl = orig
            } else {
                resolvedCandidate.originalImageUrl = candidate.previewImageUrl
                usedFallbackPreviewLink = true
            }
        }

        let payload = resolvedCandidate.toWebCollectPayload()
        do {
            let (data, ext) = try await LocalCollectorServer.downloadOriginalImageData(for: payload, auth: auth)
            let suffix = usedFallbackPreviewLink ? "_prev" : ""
            let dst = dir.appendingPathComponent("trial_\(safeKey)\(suffix).\(ext)")
            try data.write(to: dst, options: .atomic)
            return (dst, !usedFallbackPreviewLink)
        } catch {
            // 若原图直链拉取受限（如未登录 Pixiv），回退拉取高清预览图
            for ext in ["jpg", "png", "webp"] {
                let existingPrev = dir.appendingPathComponent("trial_\(safeKey)_prev.\(ext)")
                if QuickLookPreviewCoordinator.checkFileAvailability(at: existingPrev) == .ready {
                    return (existingPrev, false)
                }
            }
            var fallbackPayload = payload
            fallbackPayload.imageUrl = candidate.previewImageUrl
            let (data, ext) = try await LocalCollectorServer.downloadOriginalImageData(for: fallbackPayload, auth: auth)
            let dst = dir.appendingPathComponent("trial_\(safeKey)_prev.\(ext)")
            try data.write(to: dst, options: .atomic)
            return (dst, false)
        }
    }

    private nonisolated static func safeMatchCacheToken(for matchId: UUID) -> String {
        let digest = SHA256.hash(data: Data(matchId.uuidString.utf8))
        return digest.prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    /// 检查零污染临时缓存目录中是否已存在「全网搜原图」某候选源的高清真原图文件
    public nonisolated static func existingCachedLosslessOriginalURL(for match: OriginalSearchMatch) -> URL? {
        if let hdStr = match.hdImageUrl,
           let directURL = URL(string: hdStr), directURL.isFileURL,
           QuickLookPreviewCoordinator.checkFileAvailability(at: directURL) == .ready {
            return directURL
        }
        let token = safeMatchCacheToken(for: match.id)
        let dir = StorageService.shared.trialPreviewCacheDirectory
        for ext in ["png", "jpg", "jpeg", "webp", "heic"] {
            let existing = dir.appendingPathComponent("ql_match_\(token).\(ext)")
            if QuickLookPreviewCoordinator.checkFileAvailability(at: existing) == .ready {
                return existing
            }
        }
        return nil
    }

    /// 查询或下载「全网搜原图」远端命中候选源的高清原图至零污染临时缓存目录（供空格 Quick Look 像素级验真）
    public static func resolveOrDownloadOriginalPreviewFile(
        for match: OriginalSearchMatch,
        auth: SiteAuthBundle
    ) async throws -> (fileURL: URL, isLosslessOriginal: Bool) {
        if let cached = existingCachedLosslessOriginalURL(for: match) {
            return (cached, true)
        }

        let token = safeMatchCacheToken(for: match.id)
        let dir = StorageService.shared.trialPreviewCacheDirectory

        var targetHDURL = match.hdImageUrl?.trimmingCharacters(in: .whitespacesAndNewlines)
        var isLossless = (targetHDURL != nil && !(targetHDURL?.isEmpty ?? true))

        // 若来自 Pixiv 且尚未解析出 img-original 原图直链，尝试通过作品 ID 自动补齐真原图直链
        if (targetHDURL == nil || targetHDURL?.contains("img-master") == true),
           let pxId = (match.platform == .pixiv ? match.artworkId : nil) ?? PlatformMetadataFetcher.extractPixivIdFromSourceURL(match.sourcePageUrl),
           pxId.allSatisfy(\.isNumber), !pxId.isEmpty,
           let pxMeta = try? await PlatformMetadataFetcher.shared.fetchPixivMetadata(illustId: pxId, auth: auth),
           let orig = pxMeta.originalImageUrl, !orig.isEmpty {
            targetHDURL = orig
            isLossless = true
        }

        let primaryDownloadURL = (targetHDURL?.isEmpty == false ? targetHDURL : nil)
            ?? match.previewImageUrl
            ?? match.fallbackPreviewUrl
        guard let urlToFetch = primaryDownloadURL, !urlToFetch.isEmpty else {
            throw URLError(.badURL)
        }
        if targetHDURL == nil || targetHDURL?.isEmpty == true {
            isLossless = false
        }

        if let localURL = URL(string: urlToFetch), localURL.isFileURL,
           QuickLookPreviewCoordinator.checkFileAvailability(at: localURL) == .ready {
            return (localURL, isLossless)
        }

        let payload = WebCollectRequestPayload(
            imageUrl: urlToFetch,
            pageUrl: match.sourcePageUrl,
            referer: match.referer,
            title: match.title,
            author: match.authorName,
            authorId: match.authorId,
            artworkId: match.artworkId,
            platform: match.platform.rawValue,
            tags: match.tags
        )

        do {
            let (data, ext) = try await LocalCollectorServer.downloadOriginalImageData(for: payload, auth: auth)
            let suffix = isLossless ? "" : "_prev"
            let dst = dir.appendingPathComponent("ql_match_\(token)\(suffix).\(ext)")
            try data.write(to: dst, options: .atomic)
            return (dst, isLossless)
        } catch {
            if let fallbackURL = match.previewImageUrl ?? match.fallbackPreviewUrl,
               fallbackURL != urlToFetch {
                var fallbackPayload = payload
                fallbackPayload.imageUrl = fallbackURL
                let (data, ext) = try await LocalCollectorServer.downloadOriginalImageData(for: fallbackPayload, auth: auth)
                let dst = dir.appendingPathComponent("ql_match_\(token)_prev.\(ext)")
                try data.write(to: dst, options: .atomic)
                return (dst, false)
            }
            throw error
        }
    }

    private static func prepareTrialImageFile(
        for candidate: RecommendationCandidate,
        auth: SiteAuthBundle
    ) async throws -> URL {
        let resolved = try await resolveOrDownloadOriginalPreviewFile(for: candidate, auth: auth)
        return resolved.fileURL
    }

    // MARK: - 灵感推荐工作台空格键原生 Quick Look 原图预览与方向键切图协调

    /// 单击或交互选中某张推荐候选卡片作为当前空格预览焦点
    public func selectDiscoverCandidateForPreview(_ candidate: RecommendationCandidate) {
        discoverPreviewSelection = .candidate(candidate.uniqueKey)
    }

    ///「以图寻觅」未选种子时的投放台本地图库快选壁纸列表
    public var quickPickDiscoverSeedWallpapers: [WallpaperItem] {
        let active = wallpapers.filter { !$0.isGlobalBlocked }
        let favs = active.filter(\.isFavorite)
        let others = active.filter { !$0.isFavorite }
        return Array((favs + others).prefix(8))
    }

    /// 解析当前灵感推荐上下文（含详情弹窗 `inspectingDiscoverCandidate` 或主工作台选中项）对应的统一 Quick Look 预览目标
    public var activeDiscoverQuickLookSubject: QuickLookPreviewSubject? {
        // 1. 若推荐高清详情弹窗正处于打开状态，优先预览该弹窗正在检视的作品
        if let inspecting = inspectingDiscoverCandidate {
            return .discoverCandidate(inspecting, anchorKey: "discover_sheet:\(inspecting.uniqueKey)")
        }

        guard selectedSection == .discover, let selection = discoverPreviewSelection else {
            return nil
        }

        switch selection {
        case .candidate(let key):
            guard let hit = activeDiscoverCandidates.first(where: { $0.uniqueKey == key }) else {
                return nil
            }
            return .discoverCandidate(hit, anchorKey: "discover:\(hit.uniqueKey)")

        case .localSimilar(let wpId):
            guard discoverFeedMode == .similarSeed,
                  isShowingLocalSimilarStrip,
                  let hit = localSimilarMatchesForCurrentSeed.first(where: { $0.item.id == wpId })?.item else {
                return nil
            }
            return .localWallpaper(hit, anchorKey: "discover_local:\(hit.id.uuidString)")

        case .currentSeed:
            guard discoverFeedMode == .similarSeed,
                  let seed = similarSeedDescriptor else {
                return nil
            }
            return quickLookSubject(for: seed)

        case .dropzoneQuickSeed(let wpId):
            guard discoverFeedMode == .similarSeed,
                  similarSeedDescriptor == nil,
                  let hit = quickPickDiscoverSeedWallpapers.first(where: { $0.id == wpId }) else {
                return nil
            }
            return .localWallpaper(hit, anchorKey: "discover_quickseed:\(hit.id.uuidString)")
        }
    }

    /// 将任意来源的「以图寻觅」种子描述符转换为可预览的原图目标
    public func quickLookSubject(for seed: SeedWallpaperDescriptor, anchorKeyOverride: String? = nil) -> QuickLookPreviewSubject? {
        let anchor = anchorKeyOverride ?? "discover_seed:\(seed.seedKey)"
        if case .libraryWallpaper(let wpId) = seed.originKind,
           let wp = wallpapers.first(where: { $0.id == wpId }) {
            return .localWallpaper(wp, anchorKey: anchor)
        }
        if let localURL = seed.localFileURL,
           QuickLookPreviewCoordinator.checkFileAvailability(at: localURL) == .ready {
            let titleText: String = {
                if let author = seed.authorName, !author.isEmpty {
                    return "\(seed.title) — @\(author)"
                }
                return seed.title
            }()
            return .localImageFile(url: localURL, titleText: titleText, anchorKey: anchor)
        }
        if let remotePrev = seed.remotePreviewURL, !remotePrev.isEmpty {
            // 远程接力种子（来自推荐卡片或搜原图命中）：构造等效候选以走无损原图拉取与缓存管线
            let resolvedArtworkId = seed.resolvedPixivId ?? seed.resolvedWallhavenId ?? seed.artworkId ?? seed.seedKey
            let resolvedPlatform: WallpaperSourcePlatform = {
                if seed.resolvedPixivId != nil { return .pixiv }
                if seed.resolvedWallhavenId != nil { return .wallhaven }
                return seed.platform == .local ? .web : seed.platform
            }()
            let fallbackPageURL: String = {
                if let px = seed.resolvedPixivId { return "https://www.pixiv.net/artworks/\(px)" }
                if let wh = seed.resolvedWallhavenId { return "https://wallhaven.cc/w/\(wh)" }
                return seed.remoteRefererURL ?? remotePrev
            }()
            let synthetic = RecommendationCandidate(
                uniqueKey: seed.seedKey,
                platform: resolvedPlatform,
                siteBadge: resolvedPlatform.displayName,
                artworkId: resolvedArtworkId,
                title: seed.title,
                authorName: seed.authorName,
                authorId: seed.authorId,
                tags: seed.tags.map(\.name),
                previewImageUrl: remotePrev,
                fallbackPreviewUrl: seed.remoteFallbackPreviewURL,
                originalImageUrl: remotePrev,
                sourcePageUrl: fallbackPageURL,
                refererUrl: seed.remoteRefererURL,
                pixelWidth: 1920,
                pixelHeight: 1080,
                primaryHexHint: seed.primaryHex,
                styleHint: seed.styleCategory,
                reason: RecommendationReason(kind: .similarToSeed, badgeText: "灵感种子", detailText: "当前选定的灵感种子")
            )
            return .discoverCandidate(synthetic, anchorKey: anchor)
        }
        return nil
    }

    /// 灵感推荐主候选网格实时列数（对应 `GridItem(.adaptive(minimum: 274, maximum: 380), spacing: 14)`）
    public var activeDiscoverCandidateGridColumnCount: Int {
        let width = measuredDiscoverGridInnerWidth > 1 ? measuredDiscoverGridInnerWidth : 920
        return QuickLookPreviewCoordinator.adaptiveGridColumnCount(
            containerWidth: width,
            minItemWidth: 274,
            spacing: 14
        )
    }

    /// 灵感推荐顶栏「本地图库相似存量」网格实时列数（对应 `GridItem(.adaptive(minimum: 182, maximum: 256), spacing: 10)`）
    public var activeDiscoverLocalSimilarGridColumnCount: Int {
        let width = measuredDiscoverLocalSimilarGridWidth > 1 ? measuredDiscoverLocalSimilarGridWidth : 896
        return QuickLookPreviewCoordinator.adaptiveGridColumnCount(
            containerWidth: width,
            minItemWidth: 182,
            spacing: 10
        )
    }

    /// 灵感推荐「从本地图库一键点选灵感种子」网格实时列数（对应 `GridItem(.adaptive(minimum: 170, maximum: 230), spacing: 12)`）
    public var activeDiscoverQuickSeedGridColumnCount: Int {
        let width = measuredDiscoverQuickSeedGridWidth > 1 ? measuredDiscoverQuickSeedGridWidth : 880
        return QuickLookPreviewCoordinator.adaptiveGridColumnCount(
            containerWidth: width,
            minItemWidth: 170,
            spacing: 12
        )
    }

    /// 在灵感推荐工作台（或推荐详情弹窗）中按二维方向键（↑ 上一行同列 / ↓ 下一行同列 / ← 左一张 / → 右一张）框选切换
    @discardableResult
    public func navigateDiscoverPreviewSelection(
        direction: QuickLookPreviewCoordinator.ArrowNavigationDirection
    ) -> Bool {
        if let currentInspecting = inspectingDiscoverCandidate {
            let list = activeDiscoverCandidates
            guard let curIdx = list.firstIndex(where: { $0.uniqueKey == currentInspecting.uniqueKey }),
                  let targetIdx = QuickLookPreviewCoordinator.computeGridNavigationIndex(
                      currentIndex: curIdx,
                      itemCount: list.count,
                      columns: activeDiscoverCandidateGridColumnCount,
                      direction: direction
                  ) else {
                return false
            }
            let nextCandidate = list[targetIdx]
            inspectingDiscoverCandidate = nextCandidate
            discoverPreviewSelection = .candidate(nextCandidate.uniqueKey)
            discoverKeyboardScrollToken &+= 1
            return true
        }

        guard selectedSection == .discover, let selection = discoverPreviewSelection else {
            return false
        }

        switch selection {
        case .candidate(let key):
            let list = activeDiscoverCandidates
            guard let curIdx = list.firstIndex(where: { $0.uniqueKey == key }),
                  let targetIdx = QuickLookPreviewCoordinator.computeGridNavigationIndex(
                      currentIndex: curIdx,
                      itemCount: list.count,
                      columns: activeDiscoverCandidateGridColumnCount,
                      direction: direction
                  ) else {
                return false
            }
            discoverPreviewSelection = .candidate(list[targetIdx].uniqueKey)
            discoverKeyboardScrollToken &+= 1
            return true

        case .localSimilar(let wpId):
            let matches = localSimilarMatchesForCurrentSeed
            guard let curIdx = matches.firstIndex(where: { $0.item.id == wpId }),
                  let targetIdx = QuickLookPreviewCoordinator.computeGridNavigationIndex(
                      currentIndex: curIdx,
                      itemCount: matches.count,
                      columns: activeDiscoverLocalSimilarGridColumnCount,
                      direction: direction
                  ) else {
                return false
            }
            discoverPreviewSelection = .localSimilar(matches[targetIdx].item.id)
            discoverKeyboardScrollToken &+= 1
            return true

        case .dropzoneQuickSeed(let wpId):
            let seeds = quickPickDiscoverSeedWallpapers
            guard let curIdx = seeds.firstIndex(where: { $0.id == wpId }),
                  let targetIdx = QuickLookPreviewCoordinator.computeGridNavigationIndex(
                      currentIndex: curIdx,
                      itemCount: seeds.count,
                      columns: activeDiscoverQuickSeedGridColumnCount,
                      direction: direction
                  ) else {
                return false
            }
            discoverPreviewSelection = .dropzoneQuickSeed(seeds[targetIdx].id)
            discoverKeyboardScrollToken &+= 1
            return true

        case .currentSeed:
            return false
        }
    }

    /// 在灵感推荐工作台（或推荐详情弹窗）中通过左右方向键切换相邻图片焦点
    @discardableResult
    public func stepDiscoverPreviewSelection(by step: Int) -> Bool {
        guard step != 0 else { return false }

        // 1. 若推荐高清详情弹窗处于打开状态，左右方向键直接翻看上一张/下一张推荐作品并同步更新网格焦点
        if let currentInspecting = inspectingDiscoverCandidate {
            let list = activeDiscoverCandidates
            guard let curIdx = list.firstIndex(where: { $0.uniqueKey == currentInspecting.uniqueKey }) else {
                return false
            }
            let targetIdx = curIdx + step
            guard list.indices.contains(targetIdx) else { return false }
            let nextCandidate = list[targetIdx]
            inspectingDiscoverCandidate = nextCandidate
            discoverPreviewSelection = .candidate(nextCandidate.uniqueKey)
            discoverKeyboardScrollToken &+= 1
            return true
        }

        guard selectedSection == .discover, let selection = discoverPreviewSelection else {
            return false
        }

        switch selection {
        case .candidate(let key):
            let list = activeDiscoverCandidates
            guard let curIdx = list.firstIndex(where: { $0.uniqueKey == key }) else { return false }
            let targetIdx = curIdx + step
            guard list.indices.contains(targetIdx) else { return false }
            discoverPreviewSelection = .candidate(list[targetIdx].uniqueKey)
            discoverKeyboardScrollToken &+= 1
            return true

        case .localSimilar(let wpId):
            let matches = localSimilarMatchesForCurrentSeed
            guard let curIdx = matches.firstIndex(where: { $0.item.id == wpId }) else { return false }
            let targetIdx = curIdx + step
            guard matches.indices.contains(targetIdx) else { return false }
            discoverPreviewSelection = .localSimilar(matches[targetIdx].item.id)
            return true

        case .dropzoneQuickSeed(let wpId):
            let seeds = quickPickDiscoverSeedWallpapers
            guard let curIdx = seeds.firstIndex(where: { $0.id == wpId }) else { return false }
            let targetIdx = curIdx + step
            guard seeds.indices.contains(targetIdx) else { return false }
            discoverPreviewSelection = .dropzoneQuickSeed(seeds[targetIdx].id)
            return true

        case .currentSeed:
            return false
        }
    }

    // MARK: - 「一键无损入库 / 直存指定我的相册（图册）」与跨重启已入库状态实时匹配

    /// O(1) 查询推荐候选是否已在本地可用图库中（跨页面切换、跨应用重启及浏览器插件采集入库均实时持久命中；若壁纸从图库删除则自动解除标记）
    public func existingLibraryWallpaperId(for candidate: RecommendationCandidate) -> UUID? {
        // 显式读取 @Observable 属性，确保图库增删或下载完成时 SwiftUI 卡片立即自动刷新状态
        let rev = libraryContentRevision
        let currentWallpapers = wallpapers
        let sessionRecordedId = collectedWallpaperIdByCandidateKey[candidate.uniqueKey]

        let lookupSnapshot: (revision: UInt64, count: Int, map: [String: UUID], validIds: Set<UUID>)
        if let cached = cachedDiscoverOwnedLookup,
           cached.revision == rev,
           cached.count == currentWallpapers.count {
            lookupSnapshot = cached
        } else {
            let builtMap = LocalLibraryOwnershipIndex.buildOwnedWallpaperIdLookup(wallpapers: currentWallpapers)
            let activeIds = Set(currentWallpapers.lazy.filter { !$0.isGlobalBlocked }.map(\.id))
            let fresh = (revision: rev, count: currentWallpapers.count, map: builtMap, validIds: activeIds)
            cachedDiscoverOwnedLookup = fresh
            lookupSnapshot = fresh
        }

        if let matchedId = LocalLibraryOwnershipIndex.matchExistingWallpaperId(for: candidate, in: lookupSnapshot.map) {
            return matchedId
        }
        if let sessionId = sessionRecordedId, lookupSnapshot.validIds.contains(sessionId) {
            return sessionId
        }
        return nil
    }

    /// 查询推荐候选对应的本地已入库 `WallpaperItem` 实体
    public func existingLibraryWallpaper(for candidate: RecommendationCandidate) -> WallpaperItem? {
        guard let wpId = existingLibraryWallpaperId(for: candidate) else { return nil }
        return wallpapers.first(where: { $0.id == wpId && !$0.isGlobalBlocked })
    }

    /// 查询指定已入库壁纸当前已归入的所有「我的相册」名称列表
    public func containingAlbumNames(for wallpaperId: UUID) -> [String] {
        albums.compactMap { album in
            album.wallpaperIds.contains(wallpaperId) ? album.name : nil
        }
    }

    /// 新建固定相册并将指定推荐壁纸无损下载直接归入该新相册
    public func createAlbumAndSaveCandidate(
        _ candidate: RecommendationCandidate,
        albumName: String,
        markFavorite: Bool = false
    ) {
        let trimmed = albumName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let album = AlbumItem(name: trimmed, iconName: "sparkles.rectangle.stack.fill", sortOrder: albums.count)
        modelContext.insert(album)
        saveStore()
        saveRecommendationCandidate(
            candidate,
            targetAlbum: album,
            markFavorite: markFavorite,
            applyToDesktop: activeTrialSession?.candidate.uniqueKey == candidate.uniqueKey
        )
    }

    /// 将推荐候选无损下载存入本地托管图库，并按需一步归入指定的「我的相册」或点亮红心收藏
    public func saveRecommendationCandidate(
        _ candidate: RecommendationCandidate,
        targetAlbum: AlbumItem? = nil,
        markFavorite: Bool = false,
        applyToDesktop: Bool = false
    ) {
        // 若本地图库中已存在该壁纸（无论本次会话下载还是过往已入库），直接执行相册挂载或设为壁纸，绝不重复消耗流量
        if let existingWP = existingLibraryWallpaper(for: candidate) {
            attachSavedWallpaperToDestination(
                existingWP,
                candidateKey: candidate.uniqueKey,
                targetAlbum: targetAlbum,
                markFavorite: markFavorite,
                applyToDesktop: applyToDesktop
            )
            return
        }

        guard !collectingCandidateKeys.contains(candidate.uniqueKey) else { return }
        collectingCandidateKeys.insert(candidate.uniqueKey)

        let authSnap = currentSiteAuthBundle
        let targetAlbumId = targetAlbum?.id
        let isCurrentlyTrialingThis = (activeTrialSession?.candidate.uniqueKey == candidate.uniqueKey)
        let shouldApply = applyToDesktop || isCurrentlyTrialingThis

        let taskItem = CollectDownloadTaskItem(
            title: candidate.title,
            sourceUrl: candidate.sourcePageUrl,
            platform: candidate.platform,
            status: .downloading
        )
        downloadTasks.insert(taskItem, at: 0)
        let taskId = taskItem.id

        Task { @MainActor [weak self] in
            guard let self = self else { return }
            defer {
                self.collectingCandidateKeys.remove(candidate.uniqueKey)
            }

            do {
                var enriched = candidate
                var upstreamPixivStrictR18: Bool? = nil
                // 对 Pixiv（或含上游 Pixiv ID 的作品）自动补齐 img-original 无损原图直链与 ?lang=zh 官方中文标签
                let lookupPxId = (candidate.platform == .pixiv) ? candidate.artworkId : candidate.upstreamPixivId
                if let pxId = lookupPxId,
                   let pxMeta = try? await PlatformMetadataFetcher.shared.fetchPixivMetadata(
                       illustId: pxId,
                       auth: authSnap
                   ) {
                    upstreamPixivStrictR18 = pxMeta.isStrictR18
                    if let origTitle = pxMeta.originalTitle, !origTitle.isEmpty {
                        enriched.title = origTitle
                    }
                    if let author = pxMeta.authorName, !author.isEmpty {
                        enriched.authorName = author
                    }
                    if let aid = pxMeta.authorId, !aid.isEmpty {
                        enriched.authorId = aid
                    }
                    if candidate.platform == .pixiv, let origURL = pxMeta.originalImageUrl {
                        enriched.originalImageUrl = origURL
                    }
                    var mergedTags = pxMeta.tags
                    for t in enriched.tags where !mergedTags.contains(t) && mergedTags.count < 16 {
                        mergedTags.append(t)
                    }
                    enriched.tags = mergedTags
                }

                let payload = enriched.toWebCollectPayload()
                let (data, ext) = try await LocalCollectorServer.downloadOriginalImageData(
                    for: payload,
                    auth: authSnap
                )

                let savedURL = try StorageService.shared.saveDownloadedDataToManagedLibrary(
                    data: data,
                    suggestedName: enriched.title,
                    fileExtension: ext,
                    platform: enriched.platform
                )

                let (hash, size) = try StorageService.shared.computeFastFileHash(for: savedURL)
                if let duplicateWP = self.wallpapers.first(where: { $0.fileHash == hash }) {
                    try? FileManager.default.removeItem(at: savedURL)
                    self.updateDownloadTask(id: taskId, status: .duplicate, resultingWallpaperId: duplicateWP.id)
                    let resolvedAlbum = targetAlbumId.flatMap { id in self.albums.first(where: { $0.id == id }) }
                    self.attachSavedWallpaperToDestination(
                        duplicateWP,
                        candidateKey: candidate.uniqueKey,
                        targetAlbum: resolvedAlbum,
                        markFavorite: markFavorite,
                        applyToDesktop: shouldApply
                    )
                    return
                }

                self.updateDownloadTask(id: taskId, status: .analyzing)
                let analysis = await ImageAnalyzer.shared.analyzeImage(
                    at: savedURL,
                    sourcePlatform: enriched.platform,
                    hintTags: enriched.tags,
                    preferredTier: self.preferredAIModelTier,
                    characterThreshold: self.characterConfidenceThreshold
                )

                let charAndCopTags = (analysis?.visionTags ?? []).filter { $0.source == .character || $0.source == .copyright }
                let visTags = (analysis?.visionTags ?? []).filter { $0.source != .character && $0.source != .copyright }
                let webTags = enriched.tags.map { WallpaperTagEntry(name: $0, source: .web) }
                let combinedTags = charAndCopTags + webTags + visTags

                let resolvedPlatform: WallpaperSourcePlatform =
                    (enriched.upstreamPixivId != nil && enriched.platform == .web) ? .pixiv : enriched.platform
                let dims = (analysis?.pixelWidth ?? enriched.pixelWidth, analysis?.pixelHeight ?? enriched.pixelHeight)
                let resolvedRating: WallpaperContentRating = {
                    if upstreamPixivStrictR18 == true || analysis?.detectedContentRating == .r18 {
                        return .r18
                    }
                    if enriched.isRestrictedNSFW && (resolvedPlatform == .pixiv || ImageAnalyzer.containsStrictGenitalOrSexBooruTokens(enriched.tags)) {
                        return .r18
                    }
                    return analysis?.detectedContentRating ?? .safe
                }()

                let wp = WallpaperItem(
                    title: enriched.title,
                    filePath: savedURL.path,
                    fileHash: hash,
                    fileSizeBytes: size,
                    storageType: .managed,
                    pixelWidth: dims.0,
                    pixelHeight: dims.1,
                    primaryHex: analysis?.primaryHex ?? enriched.primaryHexHint,
                    paletteHexList: analysis?.paletteHexList ?? [enriched.primaryHexHint],
                    standardColor: analysis?.standardColor ?? .blue,
                    brightness: analysis?.brightness ?? .neutral,
                    warmth: analysis?.warmth ?? .neutral,
                    styleCategory: analysis?.styleCategory ?? enriched.styleHint,
                    tags: combinedTags,
                    isFavorite: markFavorite,
                    isAnalyzed: true,
                    contentRating: resolvedRating,
                    focalPointX: analysis?.focalPointX,
                    focalPointY: analysis?.focalPointY,
                    sourcePlatform: resolvedPlatform,
                    sourcePageUrl: enriched.sourcePageUrl,
                    originalImageUrl: enriched.originalImageUrl,
                    originalTitle: enriched.title,
                    authorName: enriched.authorName,
                    authorId: enriched.authorId,
                    artworkId: enriched.upstreamPixivId ?? enriched.artworkId,
                    metadataFetched: !enriched.tags.isEmpty
                )

                if let remembered = self.metadataCenter.record(forContentHash: hash) {
                    remembered.apply(to: wp, additiveMergeWithLocal: true)
                }
                if markFavorite {
                    wp.isFavorite = true
                }
                self.modelContext.insert(wp)

                let resolvedAlbum = targetAlbumId.flatMap { id in self.albums.first(where: { $0.id == id }) }
                if let album = resolvedAlbum, !album.wallpaperIds.contains(wp.id) {
                    album.wallpaperIds.append(wp.id)
                }
                self.saveStore()
                self.memorizeWallpaperMetadata(wp)
                self.collectedWallpaperIdByCandidateKey[candidate.uniqueKey] = wp.id
                self.updateDownloadTask(id: taskId, status: .completed, resultingWallpaperId: wp.id)
                DislikeSteeringEngine.recordPositiveSaveAndSelfHeal(
                    in: &self.recommendationFeedback,
                    candidate: enriched,
                    isFavorite: markFavorite
                )
                self.saveRecommendationFeedbackToDisk()
                self.rebuildDiscoverTasteProfile()

                if shouldApply {
                    let wasPaused = self.activeTrialSession?.wasEnginePausedBeforeTrial ?? self.isEnginePaused
                    self.activeTrialSession = nil
                    self.applyWallpaperManually(wp)
                    if !wasPaused && !self.isEnginePaused {
                        self.scheduleRotationTimer()
                    }
                }

                if let album = resolvedAlbum {
                    self.showToast("已无损存入相册「\(album.name)」：\(wp.displayTitle)")
                } else if markFavorite {
                    self.showToast("已入库并加入我的收藏：\(wp.displayTitle)")
                } else {
                    self.showToast("已无损存入本地图库：\(wp.displayTitle)")
                }
            } catch {
                self.updateDownloadTask(id: taskId, status: .failed, error: error.localizedDescription)
                self.showToast("保存失败：\(error.localizedDescription)")
            }
        }
    }

    private func attachSavedWallpaperToDestination(
        _ wp: WallpaperItem,
        candidateKey: String,
        targetAlbum: AlbumItem?,
        markFavorite: Bool,
        applyToDesktop: Bool
    ) {
        var mutated = false
        if markFavorite && !wp.isFavorite {
            wp.isFavorite = true
            mutated = true
        }
        if let album = targetAlbum, !album.wallpaperIds.contains(wp.id) {
            album.wallpaperIds.append(wp.id)
            mutated = true
        }
        if mutated {
            saveStore()
            memorizeWallpaperMetadata(wp)
        }
        collectedWallpaperIdByCandidateKey[candidateKey] = wp.id
        if let matchedCand = activeDiscoverCandidates.first(where: { $0.uniqueKey == candidateKey }) {
            DislikeSteeringEngine.recordPositiveSaveAndSelfHeal(
                in: &recommendationFeedback,
                candidate: matchedCand,
                isFavorite: markFavorite
            )
            saveRecommendationFeedbackToDisk()
            rebuildDiscoverTasteProfile()
        }

        if applyToDesktop {
            let wasPaused = activeTrialSession?.wasEnginePausedBeforeTrial ?? isEnginePaused
            activeTrialSession = nil
            applyWallpaperManually(wp)
            if !wasPaused && !isEnginePaused {
                scheduleRotationTimer()
            }
        }

        if let album = targetAlbum {
            showToast("已归入相册「\(album.name)」：\(wp.displayTitle)")
        } else if markFavorite {
            showToast("已加入我的收藏：\(wp.displayTitle)")
        } else {
            showToast("该壁纸已在本地图库中")
        }
    }

    // MARK: - 「不喜欢」原位高斯模糊蒙版切换、三维画风异步指纹采样与无损点回撤销

    /// 判断候选卡片当前是否处于「已标记不喜欢（覆盖高斯模糊蒙版，保留原位防手抖可点回）」状态
    public func isCandidateSoftDisliked(_ candidate: RecommendationCandidate) -> Bool {
        recommendationFeedback.softDislikedCandidateKeys.contains(candidate.uniqueKey)
    }

    /// 一键切换候选壁纸的「不喜欢」状态：
    /// - 首次点击：原卡片保留在网格原位并叠加高斯模糊蒙版（原位自带清晰状态文案，默认不重复弹底部 Toast 遮挡连点），第 0ms 同步记入贝叶斯数量护盾分流权重，后台异步提取缩略图 Vision 画风特征向量；
    /// - 再次点击（点回来）：揭开高斯模糊蒙版，按事务快照 100% 逆向零误差扣回本次产生的全部负权重与画风原型！
    public func toggleSoftDislikeCandidate(
        _ candidate: RecommendationCandidate,
        silentToast: Bool = true
    ) {
        if isCandidateSoftDisliked(candidate) {
            _ = DislikeSteeringEngine.revertDislike(
                in: &recommendationFeedback,
                candidateKey: candidate.uniqueKey
            )
            saveRecommendationFeedbackToDisk()
            rebuildDiscoverTasteProfile()
            // 用户在未离开页面前点击恢复：将恢复的卡片重新写回当前持久化批次
            syncActiveSessionToPersistence(for: discoverFeedMode)
            if !silentToast {
                showToast("已恢复《\(candidate.title)》，刚记录的负向权重已无损撤销")
            }
            return
        }

        if discoverTasteProfile == nil {
            rebuildDiscoverTasteProfile()
        }
        guard let profile = discoverTasteProfile else { return }

        // 第 0ms 先同步完成轻量元数据贝叶斯归因与老虎机种子降权，保留当前页模糊蒙版防手抖点回；同时立即从后台持久化数据库剔除该图（不喜欢的绝不持久化）
        let tx = DislikeSteeringEngine.recordDislike(
            into: &recommendationFeedback,
            candidate: candidate,
            profile: profile,
            thumbnailCGImage: nil
        )
        saveRecommendationFeedbackToDisk()
        rebuildDiscoverTasteProfile()
        syncActiveSessionToPersistence(for: discoverFeedMode)

        if !silentToast {
            showToast("已标记不喜欢，后续推荐将自动调整画风与搜索方向（再次点击可恢复）")
        }

        // 后台异步提取已缓存缩略图的 macOS Vision 神经视觉 FeaturePrint 画风原型（零阻塞主线程 120Hz 动画）
        let candKey = candidate.uniqueKey
        let previewURL = candidate.previewImageUrl
        let fallbackURL = candidate.fallbackPreviewUrl
        let referer = candidate.refererUrl
        let hexHint = candidate.primaryHexHint
        let styleAmp = recommendationFeedback.negativeVisualPrototypes
            .last(where: { $0.candidateKey == candKey })?.styleAmplification ?? 1.0
        let initialProtoId = tx?.visualPrototypeId

        Task.detached(priority: .utility) { [weak self] in
            let cachedNSImg = ThumbnailCache.shared.cachedRemotePreview(url: previewURL, maxPixel: 720)
            let resolvedNSImg: NSImage?
            if let cachedNSImg {
                resolvedNSImg = cachedNSImg
            } else {
                resolvedNSImg = await ThumbnailCache.shared.remotePreviewImage(
                    primaryURL: previewURL,
                    fallbackURL: fallbackURL,
                    referer: referer,
                    maxPixel: 720
                )
            }
            guard let cgImg = resolvedNSImg?.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                return
            }
            let enrichedProto = DislikeSteeringEngine.extractVisualStylePrototype(
                candidateKey: candKey,
                cgImage: cgImg,
                fallbackHex: hexHint,
                styleAmplification: styleAmp
            )

            await MainActor.run { [weak self] in
                guard let self = self else { return }
                // 若用户在后台提取的十几毫秒内已经点击恢复取消了不喜欢，则安全丢弃，绝不残留！
                guard self.recommendationFeedback.softDislikedCandidateKeys.contains(candKey) else {
                    return
                }
                if let oldId = initialProtoId {
                    self.recommendationFeedback.negativeVisualPrototypes.removeAll { $0.id == oldId }
                }
                self.recommendationFeedback.negativeVisualPrototypes.removeAll { $0.candidateKey == candKey }
                self.recommendationFeedback.negativeVisualPrototypes.append(enrichedProto)
                if self.recommendationFeedback.negativeVisualPrototypes.count > 32 {
                    self.recommendationFeedback.negativeVisualPrototypes = Array(
                        self.recommendationFeedback.negativeVisualPrototypes.suffix(32)
                    )
                }
                self.recommendationFeedback.reversalTransactions[candKey]?.visualPrototypeId = enrichedProto.id
                self.saveRecommendationFeedbackToDisk()
            }
        }
    }

    /// 一键清空所有通过「不喜欢」累积的软负反馈、种子降权与排斥画风视觉原型记忆
    public func resetDiscoverSoftDislikeLearning() {
        recommendationFeedback.resetSoftDislikeLearning()
        saveRecommendationFeedbackToDisk()
        rebuildDiscoverTasteProfile()
        showToast("已重置「不喜欢」画风与搜索方向学习记录")
    }

    public func removeSoftDislikedConcept(_ conceptKey: String) {
        recommendationFeedback.softDislikedConcepts.removeValue(forKey: conceptKey)
        saveRecommendationFeedbackToDisk()
        rebuildDiscoverTasteProfile()
    }

    // MARK: - 离开页面时自动剔除未持久化的「不喜欢」卡片、单图/单批删除与历史回看管理

    /// 当用户切换模式、切换历史批次、离开灵感推荐页或关闭窗口时，将当次标记为「不喜欢」的模糊卡片从内存与持久化库中彻底清理，并使后续卡片自动向前补齐满 20 张
    public func purgeSoftDislikedDiscoverCandidatesOnLeave() {
        let dislikedKeys = recommendationFeedback.softDislikedCandidateKeys
        guard !dislikedKeys.isEmpty else { return }

        recommendationFeedback.dismissedCandidateKeys.formUnion(dislikedKeys)
        recommendationFeedback.softDislikedCandidateKeys.removeAll()
        for key in dislikedKeys {
            recommendationFeedback.reversalTransactions.removeValue(forKey: key)
        }
        saveRecommendationFeedbackToDisk()
        removeCandidatesAcrossMemoryAndPersistence(candidateKeys: dislikedKeys)
    }

    /// 纯删除单张持久化推荐图片（立即从列表与 SQLite 持久化记录移除，后续卡片自动向前补齐 20 张，记入不再重复推荐但不扣画风偏好分）
    public func deletePersistedDiscoverCandidate(_ candidate: RecommendationCandidate) {
        if isCandidateSoftDisliked(candidate) {
            _ = DislikeSteeringEngine.revertDislike(
                in: &recommendationFeedback,
                candidateKey: candidate.uniqueKey
            )
        }
        recommendationFeedback.dismissedCandidateKeys.insert(candidate.uniqueKey)
        saveRecommendationFeedbackToDisk()
        if case .candidate(let key) = discoverPreviewSelection, key == candidate.uniqueKey {
            discoverPreviewSelection = nil
        }
        if inspectingDiscoverCandidate?.uniqueKey == candidate.uniqueKey {
            inspectingDiscoverCandidate = nil
        }
        removeCandidatesAcrossMemoryAndPersistence(candidateKeys: [candidate.uniqueKey])
        showToast("已从推荐记录中删除《\(candidate.title)》")
    }

    /// 切换回看指定的某期/某批持久化历史推荐（每日特辑近 30 天 / 猜你喜欢近 7 天 / 以图寻觅近 1 天）
    public func selectPersistedDiscoverBatch(_ batchId: String, in explicitMode: DiscoverFeedMode? = nil) {
        purgeSoftDislikedDiscoverCandidatesOnLeave()
        let targetMode = explicitMode ?? discoverFeedMode
        if discoverFeedMode != targetMode {
            discoverFeedMode = targetMode
        }
        guard let targetBatch = (discoverHistoryByMode[targetMode] ?? []).first(where: { $0.id == batchId && !$0.isExpired() }) else {
            return
        }
        discoverErrorMessage = nil
        restoreBatchIntoModeSession(targetBatch, updateSeedState: targetMode == .similarSeed)
        if targetMode == .dailyDigest && !targetBatch.isRead {
            if let idx = discoverHistoryByMode[.dailyDigest]?.firstIndex(where: { $0.id == batchId }) {
                discoverHistoryByMode[.dailyDigest]?[idx].isRead = true
            }
            dailyDigestSnapshot?.isRead = true
            Task { await discoverPersistence.markBatchRead(id: batchId, isRead: true) }
        }
        scheduleAutoTopUpIfCurrentPageUnderfilled(for: targetMode)
    }

    /// 删除指定的单期/单批历史推荐记录（若删除的是当前正在查看的批次，自动切换到剩余最新批次）
    public func deletePersistedDiscoverBatch(id: String, mode explicitMode: DiscoverFeedMode? = nil) {
        let targetMode = explicitMode ?? discoverFeedMode
        var list = discoverHistoryByMode[targetMode] ?? []
        let deletedTitle = list.first(where: { $0.id == id })?.titleLabel ?? "该历史批次"
        list.removeAll { $0.id == id }
        discoverHistoryByMode[targetMode] = list

        let persistence = discoverPersistence
        Task { await persistence.deleteBatch(id: id) }

        if activeBatchIdByMode[targetMode] == id {
            if let nextLatest = list.first {
                restoreBatchIntoModeSession(nextLatest, updateSeedState: targetMode == .similarSeed)
            } else {
                activeBatchIdByMode[targetMode] = nil
                clearActiveModeSessionState(targetMode)
            }
        }
        showToast("已删除推荐记录：\(deletedTitle)")
    }

    /// 一键清空指定模式的历史持久化记录（`keepLatest == true` 时保留最新一期，如保留今日每日特辑而清理全部往期）
    public func clearDiscoverModeHistory(_ mode: DiscoverFeedMode, keepLatest: Bool = false) {
        purgeSoftDislikedDiscoverCandidatesOnLeave()
        let list = discoverHistoryByMode[mode] ?? []
        guard !list.isEmpty else { return }

        let keptBatch: PersistedDiscoverBatch? = keepLatest ? list.first : nil
        if let kept = keptBatch {
            discoverHistoryByMode[mode] = [kept]
            restoreBatchIntoModeSession(kept, updateSeedState: mode == .similarSeed)
        } else {
            discoverHistoryByMode[mode] = []
            activeBatchIdByMode[mode] = nil
            clearActiveModeSessionState(mode)
        }

        let keepId = keptBatch?.id
        let persistence = discoverPersistence
        Task { await persistence.clearHistory(for: mode, keepingBatchId: keepId) }

        if keepLatest {
            showToast("已清空「\(mode.displayName)」往期历史记录（已保留最新一期）")
        } else {
            showToast("已清空「\(mode.displayName)」全部持久化记录")
        }
    }

    // MARK: - 显式隐藏单图与审美基因黑名单恢复

    public func dismissRecommendationCandidate(_ candidate: RecommendationCandidate) {
        deletePersistedDiscoverCandidate(candidate)
    }

    public func dislikeRecommendationTag(_ tag: String, from candidate: RecommendationCandidate? = nil) {
        let cleaned = tag.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !cleaned.isEmpty else { return }
        recommendationFeedback.dislikedTags.insert(cleaned)
        if let c = candidate {
            recommendationFeedback.dismissedCandidateKeys.insert(c.uniqueKey)
            removeCandidatesAcrossMemoryAndPersistence(candidateKeys: [c.uniqueKey])
        }
        saveRecommendationFeedbackToDisk()
        rebuildDiscoverTasteProfile()
        showToast("已减少「#\(tag)」相关推荐")
    }

    public func removeDislikedRecommendationTag(_ tag: String) {
        recommendationFeedback.dislikedTags.remove(tag.lowercased())
        saveRecommendationFeedbackToDisk()
        rebuildDiscoverTasteProfile()
    }

    public func blockRecommendationArtist(from candidate: RecommendationCandidate) {
        var blockedSet = Set<String>()
        if let ak = candidate.normalizedArtistKey {
            recommendationFeedback.blockedArtists.insert(ak)
            blockedSet.insert(ak)
        }
        if let name = candidate.authorName?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !name.isEmpty {
            recommendationFeedback.blockedArtists.insert(name)
            blockedSet.insert(name)
        }
        recommendationFeedback.dismissedCandidateKeys.insert(candidate.uniqueKey)
        saveRecommendationFeedbackToDisk()
        rebuildDiscoverTasteProfile()
        removeCandidatesAcrossMemoryAndPersistence(
            candidateKeys: [candidate.uniqueKey],
            blockedArtists: blockedSet
        )
        let label = candidate.authorName ?? "该作者"
        showToast("已不再推荐画师「\(label)」的作品")
    }

    public func unblockRecommendationArtist(_ artistKey: String) {
        recommendationFeedback.blockedArtists.remove(artistKey)
        saveRecommendationFeedbackToDisk()
        rebuildDiscoverTasteProfile()
    }

    // MARK: - 持久化批次与内存分页会话同步协调器

    internal nonisolated static func formatDailyBatchTitle(dateKey: String, generatedAt: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return "\(dateKey) 特辑 (\(formatter.string(from: generatedAt)))"
    }

    internal nonisolated static func formatForYouBatchTitle(
        date: Date,
        source: DiscoverBatchTriggerSource
    ) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm"
        let prefix = (source == .scheduledDaily) ? "每日同步" : "换一批"
        return "\(prefix) · \(formatter.string(from: date))"
    }

    internal nonisolated static func formatSimilarBatchTitle(
        seed: SeedWallpaperDescriptor?,
        focusMode: SimilarExploreFocusMode,
        date: Date
    ) -> String {
        let rawTitle = seed?.title.trimmingCharacters(in: .whitespacesAndNewlines) ?? "选定图片"
        let clippedTitle = rawTitle.count > 16 ? String(rawTitle.prefix(16)) + "…" : rawTitle
        return "《\(clippedTitle)》· \(focusMode.displayName)"
    }

    /// 将新生成的持久化批次注册进内存历史列表头部，同步激活视图并后台异步落盘至 SQLite
    internal func registerAndActivatePersistedBatch(
        _ batch: PersistedDiscoverBatch,
        auditContext: RecommendationService.PageVisualAuditContext?,
        visualAnchors: [DuplicateDetectionService.VisualDedupAnchor] = [],
        makeActiveInUI: Bool
    ) {
        let sanitized = batch.sanitizedForPersistence(using: recommendationFeedback)
        var list = discoverHistoryByMode[batch.mode] ?? []
        list.removeAll { $0.id == batch.id }
        if !sanitized.verifiedCandidates.isEmpty || !sanitized.pendingUnverifiedPool.isEmpty {
            list.insert(sanitized, at: 0)
        }
        discoverHistoryByMode[batch.mode] = list

        if makeActiveInUI {
            activeBatchIdByMode[batch.mode] = batch.id
            discoverPaginationByMode[batch.mode] = DiscoverFeedPaginationSession(
                batchId: batch.id,
                verifiedFlatCandidates: batch.verifiedCandidates,
                currentPageIndex: 0,
                pendingUnverifiedPool: batch.pendingUnverifiedPool,
                auditContext: auditContext ?? defaultAuditContext(for: batch.mode, seed: batch.seedDescriptor, focusMode: batch.similarFocusMode),
                accumulatedAnchors: visualAnchors
            )
            if batch.mode == .dailyDigest {
                dailyDigestSnapshot = batch.toDailyDigestSnapshot()
            }
            syncActivePageSlice(for: batch.mode, persistToDatabase: false)
        }

        let feedbackSnap = recommendationFeedback
        let persistence = discoverPersistence
        Task {
            await persistence.upsertBatch(batch, feedback: feedbackSnap)
        }
    }

    /// 将某条已持久化的历史批次恢复加载为指定模式的当前激活会话
    internal func restoreBatchIntoModeSession(
        _ batch: PersistedDiscoverBatch,
        updateSeedState: Bool
    ) {
        activeBatchIdByMode[batch.mode] = batch.id
        if updateSeedState && batch.mode == .similarSeed {
            hasExplicitlyEnteredSimilarDropzone = false
            if let savedSeed = batch.seedDescriptor {
                similarSeedDescriptor = savedSeed
            }
            if let savedFocus = batch.similarFocusMode {
                similarExploreFocusMode = savedFocus
            }
            if let savedTags = batch.activeAnchorTags {
                similarActiveAnchorTags = Set(savedTags)
            } else {
                similarActiveAnchorTags = nil
            }
        }

        discoverPaginationByMode[batch.mode] = DiscoverFeedPaginationSession(
            batchId: batch.id,
            verifiedFlatCandidates: batch.verifiedCandidates,
            currentPageIndex: 0,
            pendingUnverifiedPool: batch.pendingUnverifiedPool,
            auditContext: defaultAuditContext(
                for: batch.mode,
                seed: batch.seedDescriptor ?? (batch.mode == .similarSeed ? similarSeedDescriptor : nil),
                focusMode: batch.similarFocusMode ?? similarExploreFocusMode
            )
        )
        switch batch.mode {
        case .dailyDigest:
            dailyDigestSnapshot = batch.toDailyDigestSnapshot()
        case .forYou:
            forYouCandidates = Array(batch.verifiedCandidates.prefix(PersistedDiscoverBatch.fixedPageSize))
        case .similarSeed:
            similarSeedCandidates = Array(batch.verifiedCandidates.prefix(PersistedDiscoverBatch.fixedPageSize))
        }
        syncActivePageSlice(for: batch.mode, persistToDatabase: false)
    }

    private func clearActiveModeSessionState(_ mode: DiscoverFeedMode) {
        discoverPaginationByMode[mode] = nil
        switch mode {
        case .dailyDigest:
            dailyDigestSnapshot = nil
        case .forYou:
            forYouCandidates = []
        case .similarSeed:
            similarSeedDescriptor = nil
            similarSeedCandidates = []
            similarActiveAnchorTags = nil
        }
    }

    private func defaultAuditContext(
        for mode: DiscoverFeedMode,
        seed: SeedWallpaperDescriptor?,
        focusMode: SimilarExploreFocusMode?
    ) -> RecommendationService.PageVisualAuditContext {
        let resolvedFocus = focusMode ?? similarExploreFocusMode
        return RecommendationService.PageVisualAuditContext(
            seedForVisualRerank: mode == .similarSeed ? seed : nil,
            focusMode: resolvedFocus,
            personalBaseline: nil,
            maxPerArtistPerPage: (mode == .similarSeed && resolvedFocus == .sameArtist) ? 0 : (mode == .dailyDigest ? 2 : 3),
            maxPerTagPerPage: 2,
            prewarmThumbnails: discoverPrewarmThumbnails,
            allowNSFW: discoverAllowNSFW,
            auth: currentSiteAuthBundle
        )
    }

    /// 将当前内存分页会话（如翻页新增的已审候选或点不喜欢后的净化结果）同步写回内存历史表与后台 SQLite 数据库
    internal func syncActiveSessionToPersistence(for mode: DiscoverFeedMode) {
        guard let session = discoverPaginationByMode[mode],
              let batchId = session.batchId ?? activeBatchIdByMode[mode] else {
            return
        }
        var list = discoverHistoryByMode[mode] ?? []
        guard let idx = list.firstIndex(where: { $0.id == batchId }) else { return }

        var updated = list[idx]
        updated.verifiedCandidates = session.verifiedFlatCandidates
        updated.pendingUnverifiedPool = session.pendingUnverifiedPool
        updated.updatedAt = Date()
        if mode == .similarSeed, let currentSeed = similarSeedDescriptor {
            updated.seedDescriptor = currentSeed
        }

        let sanitized = updated.sanitizedForPersistence(using: recommendationFeedback)
        if sanitized.verifiedCandidates.isEmpty && sanitized.pendingUnverifiedPool.isEmpty {
            // 注意：若当次会话中用户只是临时把批次内全部图片标了 softDisliked（尚未离开页面），内存保留会话允许点回，仅在后台库中移除持久化项
            let persistence = discoverPersistence
            Task { await persistence.deleteBatch(id: batchId) }
            return
        }

        list[idx] = sanitized
        discoverHistoryByMode[mode] = list
        if mode == .dailyDigest && activeBatchIdByMode[.dailyDigest] == batchId {
            var snap = sanitized.toDailyDigestSnapshot()
            let curPages = effectiveFilteredDiscoverPages(for: .dailyDigest)
            let pIdx = max(0, min(max(0, curPages.count - 1), session.currentPageIndex))
            if curPages.indices.contains(pIdx) {
                snap.candidates = curPages[pIdx]
            }
            dailyDigestSnapshot = snap
        }

        let feedbackSnap = recommendationFeedback
        let persistence = discoverPersistence
        Task {
            await persistence.upsertBatch(sanitized, feedback: feedbackSnap)
        }
    }

    /// 从所有内存分页会话、历史批次镜像与后台 SQLite 数据库中永久移除指定候选（触发后续图片自动向前补齐满 20 张）
    private func removeCandidatesAcrossMemoryAndPersistence(
        candidateKeys: Set<String>,
        blockedArtists: Set<String> = []
    ) {
        let shouldRemove: (RecommendationCandidate) -> Bool = { item in
            if candidateKeys.contains(item.uniqueKey) { return true }
            if let ak = item.normalizedArtistKey, blockedArtists.contains(ak) { return true }
            if let name = item.authorName?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
               !name.isEmpty,
               blockedArtists.contains(name) {
                return true
            }
            return false
        }

        for mode in DiscoverFeedMode.allCases {
            // 1. 更新当前激活分页会话（扁平列表移除后自动按每页 20 张向前紧密递补）
            if var session = discoverPaginationByMode[mode] {
                session.verifiedFlatCandidates.removeAll(where: shouldRemove)
                session.pendingUnverifiedPool.removeAll(where: shouldRemove)
                let pagesAfter = effectiveFilteredDiscoverPages(for: mode)
                if !pagesAfter.isEmpty && session.currentPageIndex >= pagesAfter.count {
                    session.currentPageIndex = max(0, pagesAfter.count - 1)
                }
                discoverPaginationByMode[mode] = session
            }

            // 2. 更新内存中的历史批次列表，若某批次已无任何有效卡片则自动清理该空批次
            let history = discoverHistoryByMode[mode] ?? []
            var mutatedHistory: [PersistedDiscoverBatch] = []
            for var b in history {
                b.verifiedCandidates.removeAll(where: shouldRemove)
                b.pendingUnverifiedPool.removeAll(where: shouldRemove)
                if !b.verifiedCandidates.isEmpty || !b.pendingUnverifiedPool.isEmpty {
                    mutatedHistory.append(b)
                }
            }
            discoverHistoryByMode[mode] = mutatedHistory

            if let activeId = activeBatchIdByMode[mode],
               !mutatedHistory.contains(where: { $0.id == activeId }) {
                if let nextBatch = mutatedHistory.first {
                    restoreBatchIntoModeSession(nextBatch, updateSeedState: mode == .similarSeed)
                } else {
                    activeBatchIdByMode[mode] = nil
                    clearActiveModeSessionState(mode)
                }
            } else {
                syncActivePageSlice(for: mode, persistToDatabase: false)
            }
        }

        let persistence = discoverPersistence
        Task {
            await persistence.removeCandidatesFromPersistence(
                candidateKeys: candidateKeys,
                blockedArtists: blockedArtists
            )
        }

        scheduleAutoTopUpIfCurrentPageUnderfilled(for: discoverFeedMode)
    }

    // MARK: - 磁盘持久化读写与单元测试/快照注入支持

    private func loadRecommendationFeedbackFromDisk() {
        guard !isInMemoryOnly,
              FileManager.default.fileExists(atPath: discoverFeedbackFileURL.path),
              let data = try? Data(contentsOf: discoverFeedbackFileURL),
              var decoded = try? JSONDecoder().decode(RecommendationFeedbackStore.self, from: data) else {
            return
        }
        // 若上次进程关闭前残留了未清理的当次「不喜欢」模糊卡片，重启时统一归档为已排除项，确保重启后列表绝不残留不喜欢项
        if !decoded.softDislikedCandidateKeys.isEmpty {
            decoded.dismissedCandidateKeys.formUnion(decoded.softDislikedCandidateKeys)
            decoded.softDislikedCandidateKeys.removeAll()
            decoded.reversalTransactions.removeAll()
        }
        decoded.pruneExpiredExposures()
        self.recommendationFeedback = decoded
    }

    private func saveRecommendationFeedbackToDisk() {
        guard !isInMemoryOnly else { return }
        if let data = try? JSONEncoder().encode(recommendationFeedback) {
            try? data.write(to: discoverFeedbackFileURL, options: .atomic)
        }
    }

    /// 供自动化单元测试与离屏 UI 视觉快照生成器注入确定性的推荐列表、历史批次、固定 20 张多页分页与桌面试映状态
    public func injectDiscoverStateForTesting(
        dailyCandidates: [RecommendationCandidate],
        dailyPages: [[RecommendationCandidate]]? = nil,
        dailyPendingPool: [RecommendationCandidate] = [],
        additionalDailyHistory: [PersistedDiscoverBatch] = [],
        isRead: Bool = false,
        forYouCandidates: [RecommendationCandidate] = [],
        additionalForYouHistory: [PersistedDiscoverBatch] = [],
        similarSeed: SeedWallpaperDescriptor? = nil,
        similarCandidates: [RecommendationCandidate] = [],
        similarPages: [[RecommendationCandidate]]? = nil,
        similarPendingPool: [RecommendationCandidate] = [],
        additionalSimilarHistory: [PersistedDiscoverBatch] = [],
        trialSession: DesktopTrialSession? = nil,
        isLoading: Bool = false,
        isAuditingNextPage: Bool = false
    ) {
        rebuildDiscoverTasteProfile()
        isDiscoverHistoryLoaded = true
        let now = Date()
        let todayKey = DailyDigestSnapshot.makeDateKey(for: now)

        let resolvedDailyFlat = dailyPages.map { $0.flatMap { $0 } } ?? dailyCandidates
        let dailyId = PersistedDiscoverBatch.makeDailyBatchId(for: todayKey)
        let slicedDaily = PersistedDiscoverBatch.sliceIntoFixedPages(resolvedDailyFlat)
        self.dailyDigestSnapshot = DailyDigestSnapshot(
            dateKey: todayKey,
            generatedAt: now,
            isRead: isRead,
            candidates: slicedDaily.first ?? [],
            pages: slicedDaily.isEmpty ? nil : slicedDaily
        )
        if !resolvedDailyFlat.isEmpty || !dailyPendingPool.isEmpty {
            let dailyBatch = PersistedDiscoverBatch(
                id: dailyId,
                mode: .dailyDigest,
                dateKey: todayKey,
                titleLabel: Self.formatDailyBatchTitle(dateKey: todayKey, generatedAt: now),
                triggerSource: .scheduledDaily,
                createdAt: now,
                isRead: isRead,
                verifiedCandidates: resolvedDailyFlat,
                pendingUnverifiedPool: dailyPendingPool
            )
            self.discoverHistoryByMode[.dailyDigest] = [dailyBatch] + additionalDailyHistory
            self.activeBatchIdByMode[.dailyDigest] = dailyId
            self.discoverPaginationByMode[.dailyDigest] = DiscoverFeedPaginationSession(
                batchId: dailyId,
                verifiedFlatCandidates: resolvedDailyFlat,
                currentPageIndex: 0,
                pendingUnverifiedPool: dailyPendingPool,
                auditContext: RecommendationService.PageVisualAuditContext(prewarmThumbnails: false)
            )
        } else {
            self.discoverHistoryByMode[.dailyDigest] = additionalDailyHistory
            self.activeBatchIdByMode[.dailyDigest] = additionalDailyHistory.first?.id
            self.discoverPaginationByMode[.dailyDigest] = nil
        }

        if !forYouCandidates.isEmpty {
            let fyId = PersistedDiscoverBatch.makeForYouBatchId(at: now)
            let fyBatch = PersistedDiscoverBatch(
                id: fyId,
                mode: .forYou,
                dateKey: todayKey,
                titleLabel: Self.formatForYouBatchTitle(date: now, source: .scheduledDaily),
                triggerSource: .scheduledDaily,
                createdAt: now,
                isRead: true,
                verifiedCandidates: forYouCandidates
            )
            self.forYouCandidates = Array(forYouCandidates.prefix(PersistedDiscoverBatch.fixedPageSize))
            self.discoverHistoryByMode[.forYou] = [fyBatch] + additionalForYouHistory
            self.activeBatchIdByMode[.forYou] = fyId
            self.discoverPaginationByMode[.forYou] = DiscoverFeedPaginationSession(
                batchId: fyId,
                verifiedFlatCandidates: forYouCandidates,
                currentPageIndex: 0,
                auditContext: RecommendationService.PageVisualAuditContext(prewarmThumbnails: false)
            )
        } else {
            self.forYouCandidates = []
            self.discoverHistoryByMode[.forYou] = additionalForYouHistory
            self.activeBatchIdByMode[.forYou] = additionalForYouHistory.first?.id
            self.discoverPaginationByMode[.forYou] = nil
        }

        self.similarSeedDescriptor = similarSeed
        self.hasExplicitlyEnteredSimilarDropzone = (similarSeed == nil)
        let resolvedSimFlat = similarPages.map { $0.flatMap { $0 } } ?? similarCandidates
        if !resolvedSimFlat.isEmpty || !similarPendingPool.isEmpty {
            let lookupKey = similarSeed?.persistenceLookupKey(
                focusMode: similarExploreFocusMode,
                activeAnchorTags: similarActiveAnchorTags
            ) ?? "test_seed"
            let simId = PersistedDiscoverBatch.makeSimilarBatchId(lookupKey: lookupKey)
            let simBatch = PersistedDiscoverBatch(
                id: simId,
                mode: .similarSeed,
                dateKey: todayKey,
                seedLookupKey: lookupKey,
                titleLabel: Self.formatSimilarBatchTitle(seed: similarSeed, focusMode: similarExploreFocusMode, date: now),
                triggerSource: .seedSearch,
                createdAt: now,
                isRead: true,
                seedDescriptor: similarSeed,
                similarFocusMode: similarExploreFocusMode,
                verifiedCandidates: resolvedSimFlat,
                pendingUnverifiedPool: similarPendingPool
            )
            self.similarSeedCandidates = Array(resolvedSimFlat.prefix(PersistedDiscoverBatch.fixedPageSize))
            self.discoverHistoryByMode[.similarSeed] = [simBatch] + additionalSimilarHistory
            self.activeBatchIdByMode[.similarSeed] = simId
            self.discoverPaginationByMode[.similarSeed] = DiscoverFeedPaginationSession(
                batchId: simId,
                verifiedFlatCandidates: resolvedSimFlat,
                currentPageIndex: 0,
                pendingUnverifiedPool: similarPendingPool,
                auditContext: RecommendationService.PageVisualAuditContext(
                    seedForVisualRerank: similarSeed,
                    prewarmThumbnails: false
                )
            )
        } else {
            self.similarSeedCandidates = []
            self.discoverHistoryByMode[.similarSeed] = additionalSimilarHistory
            self.activeBatchIdByMode[.similarSeed] = additionalSimilarHistory.first?.id
            self.discoverPaginationByMode[.similarSeed] = nil
        }

        self.activeTrialSession = trialSession
        self.isAuditingNextDiscoverPage = isAuditingNextPage
        self.isAutoToppingUpDiscoverPage = false
        self.isSilentDiscoverPrewarming = false
        self.isDiscoverLoading = isLoading
        self.discoverErrorMessage = nil
    }
}
