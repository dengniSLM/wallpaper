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

    private func dailyDigestFileURL(for dateKey: String) -> URL {
        StorageService.shared.recommendationsDirectory.appendingPathComponent("daily_\(dateKey).json")
    }

    /// 应用启动时加载历史负反馈与当日已缓存的每日灵感特辑，并启动每日定时后台静默预热调度器
    internal func bootstrapDiscoverRecommendations() {
        StorageService.shared.cleanupStaleTrialPreviewFiles(maxAgeHours: 36)
        loadRecommendationFeedbackFromDisk()
        loadTodayDailyDigestFromDiskIfAvailable()
        rebuildDiscoverTasteProfile()

        if !isInMemoryOnly {
            setupDiscoverBackgroundScheduler()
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

    /// 判定启动或从睡眠唤醒时是否应当立即在后台补跑今日推荐特辑（纯函数）
    public nonisolated static func shouldCatchUpScheduledDailyDigest(
        autoRefreshEnabled: Bool,
        scheduledMinuteOfDay: Int,
        existingSnapshot: DailyDigestSnapshot?,
        isColdStart: Bool,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> Bool {
        guard autoRefreshEnabled, !isColdStart else { return false }

        // 1. 本地尚无任何有效快照：立即在后台预热首期数据，确保用户首次点开即有完整数据秒出
        guard let snap = existingSnapshot, !snap.candidates.isEmpty else {
            return true
        }

        let todayKey = DailyDigestSnapshot.makeDateKey(for: now, calendar: calendar)
        var todayComps = calendar.dateComponents([.year, .month, .day], from: now)
        todayComps.hour = max(0, min(23, scheduledMinuteOfDay / 60))
        todayComps.minute = max(0, min(59, scheduledMinuteOfDay % 60))
        todayComps.second = 0
        let todayScheduledTime = calendar.date(from: todayComps) ?? now

        // 2. 当前已到达或超过今日设定时刻（如设定 08:30，用户在 09:20 开机或唤醒 Mac）：
        //    若快照仍停留在昨天，或是在今日设定时刻之前生成的旧快照 -> 自动后台补跑！
        if now >= todayScheduledTime {
            if snap.dateKey != todayKey || snap.generatedAt < todayScheduledTime {
                return true
            }
        }
        return false
    }

    internal func setupDiscoverBackgroundScheduler() {
        scheduleDiscoverAutoRefreshTimer()

        if discoverWakeObserver == nil {
            discoverWakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didWakeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self = self else { return }
                    self.scheduleDiscoverAutoRefreshTimer()
                    // 睡眠唤醒后等待 3 秒待 Wi-Fi 网络恢复，按需静默补跑错过的每日特辑
                    try? await Task.sleep(nanoseconds: 3_000_000_000)
                    self.checkAndCatchUpDailyDigestIfNeeded()
                }
            }
        }

        // 启动后延迟 2 秒静默检查是否需要后台预热首期或补跑今日特辑（不抢占主窗口首帧启动资源）
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            self?.checkAndCatchUpDailyDigestIfNeeded()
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
        guard !isInMemoryOnly, !isDiscoverLoading else { return }
        rebuildDiscoverTasteProfile()
        let isCold = discoverTasteProfile?.isColdStart ?? true
        if Self.shouldCatchUpScheduledDailyDigest(
            autoRefreshEnabled: discoverAutoRefreshEnabled,
            scheduledMinuteOfDay: discoverAutoRefreshMinuteOfDay,
            existingSnapshot: dailyDigestSnapshot,
            isColdStart: isCold
        ) {
            triggerBackgroundDailyDigestPrewarm(manual: false)
        }
    }

    /// 主动触发重新检索时立即清空指定模式的旧候选列表、旧分页会话与旧卡片焦点（彻底不保留上一轮旧图文信息）
    public func resetDiscoverFeedForActiveSearch(mode: DiscoverFeedMode) {
        discoverErrorMessage = nil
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

    /// 在后台静默（或从设置页手动触发）跑完一批最新「每日特辑」并预缓存全部预览缩略图
    public func triggerBackgroundDailyDigestPrewarm(manual: Bool = false) {
        if isDiscoverLoading && !manual { return }
        rebuildDiscoverTasteProfile()
        guard let profile = discoverTasteProfile else { return }

        if manual {
            dailyRefreshPageCursor += 1
        }
        let hasReadableSnapshot = !(dailyDigestSnapshot?.candidates.isEmpty ?? true)
        discoverFetchTask?.cancel()
        let requestToken = UUID()
        discoverActiveRequestToken = requestToken
        isAuditingNextDiscoverPage = false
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
        var feedbackSnap = recommendationFeedback
        feedbackSnap.pruneExpiredExposures()
        let authSnap = currentSiteAuthBundle
        let filterAI = discoverFilterAI
        let strictAspect = discoverMatchScreenAspect
        let allowNSFW = discoverAllowNSFW
        let popStrategy = discoverPopularityStrategy
        let prewarm = discoverPrewarmThumbnails
        let targetCount = discoverDailyTargetCount
        let pageCursor = dailyRefreshPageCursor
        let testOverride = discoverRecallOverrideForTesting

        discoverFetchTask = Task { @MainActor [weak self] in
            guard let self = self else { return }
            let batch: RecommendationService.FinalizedRecommendationBatch
            if let testOverride {
                batch = await testOverride(.dailyDigest)
            } else {
                await AnimeQualityAndStyleService.shared.ensureAutoSilentInstallIfNeeded(isInMemoryOnly: isMemOnly)
                let baseline = prewarm
                    ? await AnimeQualityAndStyleService.shared.buildOrRefreshPersonalBaseline(from: anchorRefs)
                    : nil
                batch = await RecommendationService.shared.generateDailyDigest(
                    profile: profile,
                    ownership: ownership,
                    feedback: feedbackSnap,
                    auth: authSnap,
                    filterAI: filterAI,
                    strictScreenAspect: strictAspect,
                    allowNSFW: allowNSFW,
                    popularityStrategy: popStrategy,
                    prewarmThumbnails: prewarm,
                    targetCount: targetCount,
                    pageOffset: pageCursor,
                    personalBaseline: baseline
                )
            }
            guard !Task.isCancelled, self.discoverActiveRequestToken == requestToken else { return }
            self.isDiscoverLoading = false
            self.isSilentDiscoverPrewarming = false

            guard !batch.candidates.isEmpty else {
                if manual {
                    self.discoverErrorMessage = "当前网络下暂未获取到新推荐，请稍后重试"
                    self.showToast("当前网络下暂未获取到新推荐，请稍后重试")
                }
                return
            }

            let now = Date()
            let todayKey = DailyDigestSnapshot.makeDateKey(for: now)
            let snap = DailyDigestSnapshot(
                dateKey: todayKey,
                generatedAt: now,
                isRead: self.selectedSection == .discover,
                candidates: batch.candidates,
                pages: [batch.candidates]
            )
            self.dailyDigestSnapshot = snap
            self.discoverPaginationByMode[.dailyDigest] = DiscoverFeedPaginationSession(
                verifiedPages: [batch.candidates],
                currentPageIndex: 0,
                pendingUnverifiedPool: batch.remainingUnverifiedPool,
                auditContext: batch.auditContext,
                accumulatedAnchors: Array(batch.visualAnchorsByKey.values)
            )
            self.saveDailyDigestToDisk(snap)
            self.recommendationFeedback.recordExposedBatch(
                batch.candidates,
                visualAnchorsByKey: batch.visualAnchorsByKey,
                now: now
            )
            self.recommendationFeedback.pruneExpiredExposures(now: now)
            self.saveRecommendationFeedbackToDisk()

            if manual {
                self.showToast("已更新今日灵感特辑（共 \(batch.candidates.count) 张，缩略图已就绪）")
            }
        }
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
        guard let snap = dailyDigestSnapshot,
              snap.dateKey == DailyDigestSnapshot.makeDateKey(),
              !snap.isRead else {
            return 0
        }
        return snap.candidates.count
    }

    /// 当前激活浏览模式下经过局部兴趣簇、横竖屏与 AI 开关过滤后的可见推荐候选列表
    public var activeDiscoverCandidates: [RecommendationCandidate] {
        let rawList: [RecommendationCandidate]
        if let session = discoverPaginationByMode[discoverFeedMode],
           session.verifiedPages.indices.contains(session.currentPageIndex) {
            rawList = session.verifiedPages[session.currentPageIndex]
        } else {
            switch discoverFeedMode {
            case .dailyDigest:
                rawList = dailyDigestSnapshot?.candidates ?? []
            case .forYou:
                rawList = forYouCandidates
            case .similarSeed:
                rawList = similarSeedCandidates
            }
        }

        let prefersPortraitMonitor = (discoverTasteProfile?.targetAspectCategories.isEmpty == false)
            && (discoverTasteProfile?.targetAspectCategories.isSubset(of: [.portrait]) == true)

        return rawList.filter { item in
            if discoverFilterAI && item.isAIGenerated {
                return false
            }
            if !discoverAllowNSFW && item.isRestrictedNSFW {
                return false
            }
            if discoverMatchScreenAspect && !prefersPortraitMonitor && item.aspectCategory == .portrait {
                return false
            }
            if recommendationFeedback.dismissedCandidateKeys.contains(item.uniqueKey) {
                return false
            }
            if let ak = item.normalizedArtistKey, recommendationFeedback.blockedArtists.contains(ak) {
                return false
            }
            if let focusCluster = discoverFocusedClusterId, discoverFeedMode != .similarSeed {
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
    }

    // MARK: - 灵感推荐零风控多页浏览控制器（翻回已审页 0ms 瞬时直出 · 翻新页从大容量储备池按需抠脸懒审）

    public var currentDiscoverPaginationSession: DiscoverFeedPaginationSession? {
        discoverPaginationByMode[discoverFeedMode]
    }

    public var currentDiscoverPageIndex: Int {
        guard let session = currentDiscoverPaginationSession, !session.verifiedPages.isEmpty else {
            return 0
        }
        return max(0, min(session.verifiedPages.count - 1, session.currentPageIndex))
    }

    public var currentDiscoverPageNumber: Int {
        currentDiscoverPageIndex + 1
    }

    public var verifiedDiscoverPageCount: Int {
        max(1, currentDiscoverPaginationSession?.verifiedPages.count ?? 1)
    }

    public var pendingUnverifiedDiscoverCount: Int {
        currentDiscoverPaginationSession?.pendingUnverifiedPool.count ?? 0
    }

    public var estimatedTotalDiscoverPages: Int {
        let verified = verifiedDiscoverPageCount
        let pending = pendingUnverifiedDiscoverCount
        guard pending > 0 else { return verified }
        let pageUnit = (discoverFeedMode == .dailyDigest) ? max(12, discoverDailyTargetCount) : 20
        // 考量端侧抠脸与视觉去重约淘汰 35%~45%，按保守系数估算剩余储备可产出的精品页数
        let extraPages = max(1, (pending + pageUnit) / max(18, Int(Double(pageUnit) * 1.55)))
        return verified + extraPages
    }

    public var shouldShowDiscoverPaginationControls: Bool {
        verifiedDiscoverPageCount > 1 || pendingUnverifiedDiscoverCount > 0 || isAuditingNextDiscoverPage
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

    /// 同步当前分页会话激活页至各模式主候选数组与快照
    private func syncActivePageSlice(for mode: DiscoverFeedMode) {
        guard let session = discoverPaginationByMode[mode],
              session.verifiedPages.indices.contains(session.currentPageIndex) else {
            return
        }
        let slice = session.verifiedPages[session.currentPageIndex]
        switch mode {
        case .dailyDigest:
            if var snap = dailyDigestSnapshot {
                snap.candidates = slice
                snap.pages = session.verifiedPages
                dailyDigestSnapshot = snap
                saveDailyDigestToDisk(snap)
            }
        case .forYou:
            forYouCandidates = slice
        case .similarSeed:
            similarSeedCandidates = slice
        }
    }

    public func previousDiscoverPage() {
        guard canGoPreviousDiscoverPage else { return }
        goToDiscoverPage(currentDiscoverPageIndex - 1)
    }

    public func goToDiscoverPage(_ targetIndex: Int) {
        let mode = discoverFeedMode
        guard var session = discoverPaginationByMode[mode], !session.verifiedPages.isEmpty else {
            return
        }
        if session.verifiedPages.indices.contains(targetIndex) {
            session.currentPageIndex = targetIndex
            discoverPaginationByMode[mode] = session
            syncActivePageSlice(for: mode)
            return
        }
        if targetIndex == session.verifiedPages.count && !session.pendingUnverifiedPool.isEmpty {
            nextDiscoverPage()
        }
    }

    public func nextDiscoverPage() {
        let mode = discoverFeedMode
        guard var session = discoverPaginationByMode[mode], !session.verifiedPages.isEmpty else {
            return
        }
        let nextIdx = session.currentPageIndex + 1
        // 1. 目标页已通过抠脸质检 -> 0ms 纯内存瞬时切页
        if session.verifiedPages.indices.contains(nextIdx) {
            session.currentPageIndex = nextIdx
            discoverPaginationByMode[mode] = session
            syncActivePageSlice(for: mode)
            return
        }

        // 2. 从单次召回的大容量未审储备池中按需懒执行端侧抠脸精审（无需重发 Pixiv 搜索，零风控）
        guard !session.pendingUnverifiedPool.isEmpty,
              !isAuditingNextDiscoverPage,
              !isDiscoverLoading else {
            return
        }

        isAuditingNextDiscoverPage = true
        if case .candidate = discoverPreviewSelection {
            discoverPreviewSelection = nil
        }
        let unverifiedSnap = session.pendingUnverifiedPool
        let alreadyAccepted = session.verifiedPages.flatMap { $0 }
        let alreadyAnchors = session.accumulatedAnchors
        let ownership = LocalLibraryOwnershipIndex(wallpapers: wallpapers)
        var feedbackSnap = recommendationFeedback
        feedbackSnap.pruneExpiredExposures()
        let pageSize = (mode == .dailyDigest) ? discoverDailyTargetCount : 20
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
                targetPageSize: pageSize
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
                self.showToast("当前储备池剩余候选均未通过抠脸画功质检，可点击「换一批」拉取全新作品池")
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

            latestSession.verifiedPages.append(nextBatch.candidates)
            latestSession.currentPageIndex = latestSession.verifiedPages.count - 1
            latestSession.accumulatedAnchors.append(contentsOf: nextBatch.visualAnchorsByKey.values)
            self.discoverPaginationByMode[mode] = latestSession
            self.syncActivePageSlice(for: mode)
        }
    }

    /// 当用户进入左侧边栏「灵感推荐」工作台时触发
    public func onEnterDiscoverSection() {
        rebuildDiscoverTasteProfile()
        let todayKey = DailyDigestSnapshot.makeDateKey()

        if var snap = dailyDigestSnapshot, snap.dateKey == todayKey {
            if !snap.isRead {
                snap.isRead = true
                dailyDigestSnapshot = snap
                saveDailyDigestToDisk(snap)
            }
            if snap.candidates.isEmpty && !isDiscoverLoading && !isInMemoryOnly {
                refreshCurrentDiscoverFeed(forceNextBatch: false)
            }
            return
        }

        if !(discoverTasteProfile?.isColdStart ?? false) && !isInMemoryOnly {
            refreshCurrentDiscoverFeed(forceNextBatch: false)
        }
    }

    /// 切换推荐浏览模式（每日特辑 / 猜你喜欢 / 相似画风）
    public func selectDiscoverFeedMode(_ mode: DiscoverFeedMode) {
        guard discoverFeedMode != mode else { return }
        discoverFeedMode = mode
        discoverErrorMessage = nil

        switch mode {
        case .dailyDigest:
            if (dailyDigestSnapshot?.candidates.isEmpty ?? true) && !isDiscoverLoading && !isInMemoryOnly {
                refreshCurrentDiscoverFeed(forceNextBatch: false)
            }
        case .forYou:
            if forYouCandidates.isEmpty && !isDiscoverLoading && !isInMemoryOnly {
                refreshCurrentDiscoverFeed(forceNextBatch: false)
            }
        case .similarSeed:
            if similarSeedCandidates.isEmpty, similarSeedDescriptor != nil, !isDiscoverLoading, !isInMemoryOnly {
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

    /// 统一激活「以图寻觅」种子，自动维护接力历史栈、端侧 Vision 视觉特征提取与无 ID 静默逆向识图桥接
    public func activateSimilarSeed(_ newSeed: SeedWallpaperDescriptor, pushCurrentToHistory: Bool = true) {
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

        var initialSeed = newSeed
        if !initialSeed.hasUpstreamPlatformIdentity,
           initialSeed.localFileURL != nil,
           !isInMemoryOnly {
            initialSeed.bridgeStatus = .bridging
        }

        self.similarSeedDescriptor = initialSeed
        self.similarSeedCandidates = []
        self.discoverPaginationByMode[.similarSeed] = nil
        self.similarSeedPageCursor = 0
        self.similarExploreFocusMode = .comprehensive
        self.similarActiveAnchorTags = nil
        self.discoverFocusedClusterId = nil
        self.discoverFeedMode = .similarSeed
        if selectedSection != .discover {
            selectedSection = .discover
        }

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

    /// 清空当前选定种子，回到「以图寻觅」灵感投放台以便重新拖图、粘贴或挑选新种子
    public func clearSimilarSeedToDropzone() {
        similarSeedBridgeTask?.cancel()
        similarSeedBridgeTask = nil
        discoverFetchTask?.cancel()
        isDiscoverLoading = false
        discoverErrorMessage = nil
        similarSeedDescriptor = nil
        similarSeedCandidates = []
        discoverPaginationByMode[.similarSeed] = nil
        similarSeedPageCursor = 0
        similarActiveAnchorTags = nil
    }

    /// 切换「以图寻觅」探索维度（综合同画风 / 同画师佳作 / 同色调搭子）
    public func setSimilarExploreFocusMode(_ mode: SimilarExploreFocusMode) {
        guard similarExploreFocusMode != mode else { return }
        similarExploreFocusMode = mode
        similarSeedPageCursor = 0
        if !isInMemoryOnly, similarSeedDescriptor != nil {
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
                self.refreshCurrentDiscoverFeed(forceNextBatch: false)
            }
        }
    }

    /// 刷新当前激活的推荐流（forceNextBatch == true 表示用户主动点击「换一批」向后翻页，100% 排除已推荐过的壁纸；主动刷新立即清空旧列表不留残影）
    public func refreshCurrentDiscoverFeed(forceNextBatch: Bool) {
        rebuildDiscoverTasteProfile()
        guard let profile = discoverTasteProfile else { return }

        let mode = discoverFeedMode
        discoverFetchTask?.cancel()
        let requestToken = UUID()
        discoverActiveRequestToken = requestToken
        isAuditingNextDiscoverPage = false
        isSilentDiscoverPrewarming = false
        resetDiscoverFeedForActiveSearch(mode: mode)
        isDiscoverLoading = true

        let ownership = LocalLibraryOwnershipIndex(wallpapers: wallpapers)
        var feedbackSnap = recommendationFeedback
        feedbackSnap.pruneExpiredExposures()
        let authSnap = currentSiteAuthBundle
        let filterAI = discoverFilterAI
        let strictAspect = discoverMatchScreenAspect
        let allowNSFW = discoverAllowNSFW
        let popStrategy = discoverPopularityStrategy
        let prewarm = discoverPrewarmThumbnails
        let dailyTarget = discoverDailyTargetCount
        let focusCluster = discoverFocusedClusterId
        let seedSnap = similarSeedDescriptor
        let simFocusMode = similarExploreFocusMode
        let simActiveTags = similarActiveAnchorTags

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
            var batch: RecommendationService.FinalizedRecommendationBatch
            if let testOverride {
                batch = await testOverride(mode)
            } else {
                await AnimeQualityAndStyleService.shared.ensureAutoSilentInstallIfNeeded(isInMemoryOnly: isMemOnly)
                let baseline = prewarm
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
                    dailyTarget: dailyTarget,
                    focusCluster: focusCluster,
                    seedSnap: seedSnap,
                    simFocusMode: simFocusMode,
                    simActiveTags: simActiveTags,
                    dailyPage: dailyPage,
                    fyPage: fyPage,
                    simPage: simPage,
                    personalBaseline: baseline
                )

                // 若用户连续多次点击「换一批」已耗尽某细分方向近期未见库存，自动清理最早一半曝光历史并回绕页码重新洗牌，避免空屏死锁
                if batch.candidates.isEmpty && forceNextBatch && !feedbackSnap.recentDailyExposedAt.isEmpty {
                    let sortedKeys = feedbackSnap.recentDailyExposedAt.sorted { $0.value < $1.value }.map(\.key)
                    let dropCount = max(1, sortedKeys.count / 2)
                    for k in sortedKeys.prefix(dropCount) {
                        feedbackSnap.recentDailyExposedAt.removeValue(forKey: k)
                        self.recommendationFeedback.recentDailyExposedAt.removeValue(forKey: k)
                    }
                    if feedbackSnap.recentExposedVisualRecords.count > 1 {
                        let vDrop = max(1, feedbackSnap.recentExposedVisualRecords.count / 2)
                        feedbackSnap.recentExposedVisualRecords.removeFirst(vDrop)
                        self.recommendationFeedback.recentExposedVisualRecords = feedbackSnap.recentExposedVisualRecords
                    }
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
                        dailyTarget: dailyTarget,
                        focusCluster: focusCluster,
                        seedSnap: seedSnap,
                        simFocusMode: simFocusMode,
                        simActiveTags: simActiveTags,
                        dailyPage: 0,
                        fyPage: 1,
                        simPage: 0,
                        personalBaseline: baseline
                    )
                }
            }

            guard !Task.isCancelled, self.discoverActiveRequestToken == requestToken else { return }
            self.isDiscoverLoading = false
            self.isSilentDiscoverPrewarming = false

            if batch.candidates.isEmpty {
                self.discoverErrorMessage = "暂未找到符合当前筛选与网络环境的新壁纸，可尝试关闭严格比例限制或点击重试"
                return
            }

            let now = Date()
            // 全量记录本批展示的每一张壁纸同源 ID、MD5 与 128-bit 视觉感知签名，杜绝下一次「换一批」再次出现
            self.recommendationFeedback.recordExposedBatch(
                batch.candidates,
                visualAnchorsByKey: batch.visualAnchorsByKey,
                now: now
            )
            self.recommendationFeedback.pruneExpiredExposures(now: now)
            self.saveRecommendationFeedbackToDisk()

            self.discoverPaginationByMode[mode] = DiscoverFeedPaginationSession(
                verifiedPages: [batch.candidates],
                currentPageIndex: 0,
                pendingUnverifiedPool: batch.remainingUnverifiedPool,
                auditContext: batch.auditContext,
                accumulatedAnchors: Array(batch.visualAnchorsByKey.values)
            )

            switch mode {
            case .dailyDigest:
                let todayKey = DailyDigestSnapshot.makeDateKey(for: now)
                let snap = DailyDigestSnapshot(
                    dateKey: todayKey,
                    generatedAt: now,
                    isRead: self.selectedSection == .discover,
                    candidates: batch.candidates,
                    pages: [batch.candidates]
                )
                self.dailyDigestSnapshot = snap
                self.saveDailyDigestToDisk(snap)

            case .forYou:
                self.forYouCandidates = batch.candidates

            case .similarSeed:
                self.similarSeedCandidates = batch.candidates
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
            if !silentToast {
                showToast("已恢复《\(candidate.title)》，刚记录的负向权重已无损撤销")
            }
            return
        }

        if discoverTasteProfile == nil {
            rebuildDiscoverTasteProfile()
        }
        guard let profile = discoverTasteProfile else { return }

        // 第 0ms 先同步完成轻量元数据贝叶斯归因与老虎机种子降权，确保 UI 蒙版零延迟响应且立即支持点回撤销
        let tx = DislikeSteeringEngine.recordDislike(
            into: &recommendationFeedback,
            candidate: candidate,
            profile: profile,
            thumbnailCGImage: nil
        )
        saveRecommendationFeedbackToDisk()
        rebuildDiscoverTasteProfile()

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

    // MARK: - 显式隐藏单图与审美基因黑名单恢复

    public func dismissRecommendationCandidate(_ candidate: RecommendationCandidate) {
        recommendationFeedback.dismissedCandidateKeys.insert(candidate.uniqueKey)
        saveRecommendationFeedbackToDisk()
        showToast("已隐藏该推荐壁纸")
    }

    public func dislikeRecommendationTag(_ tag: String, from candidate: RecommendationCandidate? = nil) {
        let cleaned = tag.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !cleaned.isEmpty else { return }
        recommendationFeedback.dislikedTags.insert(cleaned)
        if let c = candidate {
            recommendationFeedback.dismissedCandidateKeys.insert(c.uniqueKey)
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
        if let ak = candidate.normalizedArtistKey {
            recommendationFeedback.blockedArtists.insert(ak)
        }
        if let name = candidate.authorName?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !name.isEmpty {
            recommendationFeedback.blockedArtists.insert(name)
        }
        recommendationFeedback.dismissedCandidateKeys.insert(candidate.uniqueKey)
        saveRecommendationFeedbackToDisk()
        rebuildDiscoverTasteProfile()
        let label = candidate.authorName ?? "该作者"
        showToast("已不再推荐画师「\(label)」的作品")
    }

    public func unblockRecommendationArtist(_ artistKey: String) {
        recommendationFeedback.blockedArtists.remove(artistKey)
        saveRecommendationFeedbackToDisk()
        rebuildDiscoverTasteProfile()
    }

    // MARK: - 磁盘持久化读写与单元测试/快照注入支持

    private func loadRecommendationFeedbackFromDisk() {
        guard !isInMemoryOnly,
              FileManager.default.fileExists(atPath: discoverFeedbackFileURL.path),
              let data = try? Data(contentsOf: discoverFeedbackFileURL),
              var decoded = try? JSONDecoder().decode(RecommendationFeedbackStore.self, from: data) else {
            return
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

    private func loadTodayDailyDigestFromDiskIfAvailable() {
        guard !isInMemoryOnly else { return }
        let todayKey = DailyDigestSnapshot.makeDateKey()
        let url = dailyDigestFileURL(for: todayKey)
        if FileManager.default.fileExists(atPath: url.path),
           let data = try? Data(contentsOf: url),
           let snap = try? JSONDecoder().decode(DailyDigestSnapshot.self, from: data) {
            if snap.schemaVersion >= DailyDigestSnapshot.currentSchemaVersion {
                self.dailyDigestSnapshot = snap
                let savedPages = (snap.pages?.isEmpty == false) ? (snap.pages ?? [snap.candidates]) : [snap.candidates]
                self.discoverPaginationByMode[.dailyDigest] = DiscoverFeedPaginationSession(
                    verifiedPages: savedPages,
                    currentPageIndex: 0
                )
            } else {
                // 旧版未经过四重视觉去重与 1080P+ 清晰度升级的缓存自动失效重建
                try? FileManager.default.removeItem(at: url)
            }
        }

        // 顺手清理超过 10 天的过期每日快照文件
        let dir = StorageService.shared.recommendationsDirectory
        if let files = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) {
            let cutoff = Date().addingTimeInterval(-10 * 86400)
            for f in files where f.lastPathComponent.hasPrefix("daily_") {
                let mod = (try? f.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                if mod < cutoff {
                    try? FileManager.default.removeItem(at: f)
                }
            }
        }
    }

    private func saveDailyDigestToDisk(_ snapshot: DailyDigestSnapshot) {
        guard !isInMemoryOnly else { return }
        let url = dailyDigestFileURL(for: snapshot.dateKey)
        if let data = try? JSONEncoder().encode(snapshot) {
            try? data.write(to: url, options: .atomic)
        }
    }

    /// 供自动化单元测试与离屏 UI 视觉快照生成器注入确定性的推荐列表、多页分页与桌面试映状态
    public func injectDiscoverStateForTesting(
        dailyCandidates: [RecommendationCandidate],
        dailyPages: [[RecommendationCandidate]]? = nil,
        dailyPendingPool: [RecommendationCandidate] = [],
        isRead: Bool = false,
        forYouCandidates: [RecommendationCandidate] = [],
        similarSeed: SeedWallpaperDescriptor? = nil,
        similarCandidates: [RecommendationCandidate] = [],
        similarPages: [[RecommendationCandidate]]? = nil,
        similarPendingPool: [RecommendationCandidate] = [],
        trialSession: DesktopTrialSession? = nil,
        isLoading: Bool = false,
        isAuditingNextPage: Bool = false
    ) {
        rebuildDiscoverTasteProfile()
        let resolvedDailyPages = dailyPages ?? (dailyCandidates.isEmpty ? [] : [dailyCandidates])
        self.dailyDigestSnapshot = DailyDigestSnapshot(
            dateKey: DailyDigestSnapshot.makeDateKey(),
            generatedAt: Date(),
            isRead: isRead,
            candidates: resolvedDailyPages.first ?? dailyCandidates,
            pages: resolvedDailyPages.isEmpty ? nil : resolvedDailyPages
        )
        if !resolvedDailyPages.isEmpty {
            self.discoverPaginationByMode[.dailyDigest] = DiscoverFeedPaginationSession(
                verifiedPages: resolvedDailyPages,
                currentPageIndex: 0,
                pendingUnverifiedPool: dailyPendingPool,
                auditContext: RecommendationService.PageVisualAuditContext(prewarmThumbnails: false)
            )
        }
        if !forYouCandidates.isEmpty {
            self.forYouCandidates = forYouCandidates
            self.discoverPaginationByMode[.forYou] = DiscoverFeedPaginationSession(
                verifiedPages: [forYouCandidates],
                currentPageIndex: 0,
                auditContext: RecommendationService.PageVisualAuditContext(prewarmThumbnails: false)
            )
        }
        if let seed = similarSeed {
            self.similarSeedDescriptor = seed
        }
        let resolvedSimPages = similarPages ?? (similarCandidates.isEmpty ? [] : [similarCandidates])
        if !resolvedSimPages.isEmpty {
            self.similarSeedCandidates = resolvedSimPages[0]
            self.discoverPaginationByMode[.similarSeed] = DiscoverFeedPaginationSession(
                verifiedPages: resolvedSimPages,
                currentPageIndex: 0,
                pendingUnverifiedPool: similarPendingPool,
                auditContext: RecommendationService.PageVisualAuditContext(
                    seedForVisualRerank: similarSeed,
                    prewarmThumbnails: false
                )
            )
        }
        self.activeTrialSession = trialSession
        self.isAuditingNextDiscoverPage = isAuditingNextPage
        self.isSilentDiscoverPrewarming = false
        self.isDiscoverLoading = isLoading
        self.discoverErrorMessage = nil
    }
}
