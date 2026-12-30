import SwiftUI
import AppKit

// MARK: - 全网逆向「搜原图」与原始出处高清升级面板

public struct OriginalSearchSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var coordinator: AppCoordinator
    private let targetWallpaperId: UUID
    let wallpaper: WallpaperItem
    private let hasPresetMatches: Bool
    private let isStaticSearchingSnapshot: Bool
    private let onNavigateToMainSection: (() -> Void)?

    @State private var isSearchingInternal: Bool = false
    @State private var matches: [OriginalSearchMatch]
    @State private var channelReports: [OriginalSearchChannelReport]
    @State private var cachedSearchedAt: Date?
    @State private var hasImmediateMemoryCache: Bool
    @State private var searchError: String? = nil
    @State private var launchingEngine: ExternalVisualSearchEngine? = nil
    @State private var showApiKeyConfig: Bool
    @State private var comparingMatch: OriginalSearchMatch? = nil
    @State private var pendingAdoptMatch: OriginalSearchMatch? = nil
    @State private var focusedSearchMatchId: UUID? = nil
    @State private var keyboardScrollToken: UInt64 = 0 // nil 表示聚焦顶部当前本地图片，非 nil 表示聚焦指定远端匹配卡片
    @State private var quickLookSessionId: UUID = UUID()

    public init(
        coordinator: AppCoordinator,
        wallpaper: WallpaperItem,
        presetMatches: [OriginalSearchMatch]? = nil,
        presetChannelReports: [OriginalSearchChannelReport]? = nil,
        initialShowApiKeyConfig: Bool = false,
        initialIsSearchingForSnapshot: Bool = false,
        onNavigateToMainSection: (() -> Void)? = nil
    ) {
        self.coordinator = coordinator
        self.targetWallpaperId = wallpaper.id
        self.wallpaper = wallpaper
        self.hasPresetMatches = (presetMatches != nil)
        self.isStaticSearchingSnapshot = initialIsSearchingForSnapshot
        self.onNavigateToMainSection = onNavigateToMainSection
        if initialIsSearchingForSnapshot {
            self._isSearchingInternal = State(initialValue: true)
            self._matches = State(initialValue: [])
            self._channelReports = State(initialValue: [])
            self._cachedSearchedAt = State(initialValue: nil)
            self._hasImmediateMemoryCache = State(initialValue: false)
        } else if let preset = presetMatches {
            self._matches = State(initialValue: OriginalImageSearcher.sortMatchesByQuality(preset))
            self._channelReports = State(initialValue: presetChannelReports ?? [])
            self._cachedSearchedAt = State(initialValue: nil)
            self._hasImmediateMemoryCache = State(initialValue: false)
        } else if let memCached = OriginalImageSearcher.shared.cachedSearchEntryInMemory(
            cacheKey: wallpaper.fileHash,
            auth: coordinator.currentSiteAuthBundle
        ) {
            self._matches = State(initialValue: memCached.matches)
            self._channelReports = State(initialValue: presetChannelReports ?? memCached.channelReports)
            self._cachedSearchedAt = State(initialValue: memCached.searchedAt)
            self._hasImmediateMemoryCache = State(initialValue: true)
        } else {
            self._matches = State(initialValue: [])
            self._channelReports = State(initialValue: presetChannelReports ?? [])
            self._cachedSearchedAt = State(initialValue: nil)
            self._hasImmediateMemoryCache = State(initialValue: false)
        }
        self._showApiKeyConfig = State(initialValue: initialShowApiKeyConfig)
    }

    /// 优先从协调器存活列表中读取实体（若为未入库的独立预览实例则回退初始引用；若在图库中已被后台移除或因 R-18 隐藏锁定则安全关闭）
    private var liveWallpaper: WallpaperItem? {
        if let found = coordinator.wallpapers.first(where: { $0.id == targetWallpaperId }) {
            if !coordinator.showLocalR18InGallery && found.isR18 {
                return nil
            }
            return found
        }
        return wallpaper.modelContext == nil ? wallpaper : nil
    }

    public var body: some View {
        Group {
            if let activeWallpaper = liveWallpaper {
                let localQuality = LocalImageQualitySummary.from(wallpaper: activeWallpaper)

                VStack(spacing: 0) {
                    topHeaderBar
                    Divider()

                    ScrollViewReader { scrollProxy in
                        ScrollView {
                            VStack(alignment: .leading, spacing: 16) {
                                currentLocalImageSummaryCard(activeWallpaper: activeWallpaper, localQuality: localQuality)
                                    .id("orig_search_top_local")
                                inAppAutomatedMatchesSection(activeWallpaper: activeWallpaper, localQuality: localQuality)
                                externalVisualEnginesSection
                            }
                            .padding(18)
                        }
                        .onChange(of: keyboardScrollToken) { _, _ in
                            withAnimation(AuraWallAnimation.pillMicro) {
                                if let matchId = focusedSearchMatchId {
                                    scrollProxy.scrollTo("orig_search_match_\(matchId.uuidString)")
                                } else {
                                    scrollProxy.scrollTo("orig_search_top_local")
                                }
                            }
                        }
                    }
                }
                .overlay(alignment: .bottom) {
                    if let message = coordinator.toastMessage {
                        ToastBannerView(
                            message: message,
                            leadingVisual: coordinator.toastLeadingVisual,
                            actionTitle: coordinator.toastAction?.title,
                            actionIcon: coordinator.toastAction?.iconName,
                            onAction: coordinator.toastAction != nil ? {
                                coordinator.triggerToastAction()
                            } : nil,
                            onDismiss: {
                                coordinator.dismissToast()
                            },
                            onHoverChanged: { hovering in
                                coordinator.setToastHovered(hovering)
                            }
                        )
                        .padding(.bottom, 14)
                        .transition(
                            .asymmetric(
                                insertion: .move(edge: .bottom)
                                    .combined(with: .scale(scale: 0.92, anchor: .bottom))
                                    .combined(with: .opacity),
                                removal: .move(edge: .bottom)
                                    .combined(with: .scale(scale: 0.95, anchor: .bottom))
                                    .combined(with: .opacity)
                            )
                        )
                    }
                }
                .sheet(item: $comparingMatch) { selectedMatch in
                    OriginalMatchComparisonSheet(
                        coordinator: coordinator,
                        wallpaper: activeWallpaper,
                        localQuality: localQuality,
                        match: selectedMatch
                    )
                }
                .alert(
                    "确认采纳该来源的命名与标签？",
                    isPresented: Binding(
                        get: { pendingAdoptMatch != nil },
                        set: { if !$0 { pendingAdoptMatch = nil } }
                    ),
                    presenting: pendingAdoptMatch
                ) { match in
                    Button("确认采纳") {
                        pendingAdoptMatch = nil
                        coordinator.adoptSearchMatchMetadata(match, for: activeWallpaper)
                    }
                    Button("取消", role: .cancel) {
                        pendingAdoptMatch = nil
                    }
                } message: { match in
                    Text("将把《\(activeWallpaper.displayTitle)》的原始命名更新为「\(match.title)」，并合并 \(match.tags.count) 个原站标签（同时自动校准题材分类，保留手动与文件夹标签）。")
                }
                .task {
                    if !isStaticSearchingSnapshot && !hasPresetMatches && !hasImmediateMemoryCache {
                        await performInAppDeepSearch(forceRefresh: false)
                    }
                }
            } else {
                Color.clear.onAppear { dismiss() }
            }
        }
        .frame(width: 780, height: 700)
        .dismissSheetOnOutsideClick()
        .onAppear {
            registerOriginalSearchQuickLookSession()
        }
        .onDisappear {
            QuickLookPreviewCoordinator.shared.popSheetPreviewSession(id: quickLookSessionId)
        }
        .onChange(of: focusedSearchMatchId) { _, _ in
            QuickLookPreviewCoordinator.shared.syncWithCoordinatorState()
        }
    }

    private func registerOriginalSearchQuickLookSession() {
        let sid = quickLookSessionId
        QuickLookPreviewCoordinator.shared.pushSheetPreviewSession(
            QuickLookPreviewCoordinator.SheetPreviewSession(
                id: sid,
                resolveSubject: {
                    if let matchId = focusedSearchMatchId,
                       let match = matches.first(where: { $0.id == matchId }) {
                        return .originalSearchMatch(match, anchorKey: "orig_match:\(match.id.uuidString)")
                    }
                    guard let wp = liveWallpaper else { return nil }
                    return .localWallpaper(wp, anchorKey: "orig_local:\(wp.id.uuidString)")
                },
                navigateSelection: { direction in
                    // 顺序：[nil (顶部本地待查原图)] + matches.map(\.id)，单列垂直排列（columns = 1）
                    let sequence: [UUID?] = [nil] + matches.map { Optional($0.id) }
                    let curIdx = sequence.firstIndex(where: { $0 == focusedSearchMatchId }) ?? 0
                    guard let nextIdx = QuickLookPreviewCoordinator.computeGridNavigationIndex(
                        currentIndex: curIdx,
                        itemCount: sequence.count,
                        columns: 1,
                        direction: direction
                    ) else {
                        return false
                    }
                    focusedSearchMatchId = sequence[nextIdx]
                    keyboardScrollToken &+= 1
                    return true
                }
            )
        )
    }

    // MARK: - 1. 顶部标题栏

    private var topHeaderBar: some View {
        HStack {
            HStack(spacing: 8) {
                Image(systemName: "sparkle.magnifyingglass")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                Text("全网搜高清原图与原始出处溯源")
                    .font(.system(size: 16, weight: .bold))
            }

            Spacer()

            let hasSauceKey = !coordinator.parsedCredential(for: .sauceNAO).isEmpty
            Button {
                withAnimation(.easeInOut(duration: 0.18)) { showApiKeyConfig.toggle() }
            } label: {
                Label(
                    hasSauceKey ? "SauceNAO 已就绪" : "SauceNAO 密钥",
                    systemImage: hasSauceKey ? "checkmark.seal.fill" : "key.fill"
                )
                .font(.system(size: 11))
            }
            .controlSize(.small)

            Button {
                Task { await performInAppDeepSearch(forceRefresh: true) }
            } label: {
                Label(isSearchingInternal ? "检索中..." : "重新检索", systemImage: "arrow.clockwise")
                    .font(.system(size: 11))
            }
            .controlSize(.small)
            .disabled(isSearchingInternal)
            .help("立即清空当前旧结果并重新向各大无损图站发起实时检索")

            Button("关闭") { dismiss() }
                .keyboardShortcut(.cancelAction)
        }
        .padding(15)
        .background(AuraWallSurfaceColors.toolbarBackground)
    }

    // MARK: - 2. 当前本地图片信息对照卡片（含覆盖前原图安全备份一键撤回栏）

    private func currentLocalImageSummaryCard(
        activeWallpaper: WallpaperItem,
        localQuality: LocalImageQualitySummary
    ) -> some View {
        let isUpgradingThis = coordinator.upgradingWallpaperIds.contains(activeWallpaper.id)
        let isRestoringThis = coordinator.restoringOverwriteWallpaperIds.contains(activeWallpaper.id)
        let undoSnapshot = coordinator.latestOverwriteUndoSnapshot(for: activeWallpaper.id)
        let undoStepCount = coordinator.overwriteUndoCount(for: activeWallpaper.id)
        let metaAdoptionUndo = coordinator.latestMetadataAdoptionUndo(for: activeWallpaper.id)

        return VStack(alignment: .leading, spacing: 10) {
            let isLocalFocused = (focusedSearchMatchId == nil)
            HStack(spacing: 14) {
                Color.clear
                    .frame(width: 104, height: 68)
                    .overlay {
                        AsyncThumbnailView(
                            fileURL: activeWallpaper.fileURL,
                            fileHash: activeWallpaper.fileHash,
                            primaryHex: activeWallpaper.primaryHex,
                            tier: .grid,
                            contentMode: .fill,
                            focalPoint: activeWallpaper.resolvedFocalPoint
                        )
                    }
                    .clipped()
                    .background {
                        if isLocalFocused {
                            QuickLookSelectedCardAnchor(
                                anchorKey: "orig_local:\(activeWallpaper.id.uuidString)",
                                layout: .aspectFill(topCornerRadius: 8, bottomCornerRadius: 8)
                            )
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(
                                isLocalFocused ? Color.accentColor : Color.primary.opacity(0.12),
                                lineWidth: isLocalFocused ? 1.8 : 1
                            )
                    )
                    .contentShape(Rectangle())
                    .onTapGesture {
                        QuickLookPreviewCoordinator.resignTextInputFocusIfNeeded()
                        focusedSearchMatchId = nil
                    }
                    .onTapGesture(count: 2) {
                        QuickLookPreviewCoordinator.resignTextInputFocusIfNeeded()
                        focusedSearchMatchId = nil
                        QuickLookPreviewCoordinator.shared.presentQuickLook(
                            for: activeWallpaper,
                            anchorKey: "orig_local:\(activeWallpaper.id.uuidString)"
                        )
                    }
                    .help("单击聚焦后按空格键（或直接双击）预览当前本地原图")

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text("当前本地图片：\(activeWallpaper.displayTitle)")
                            .font(.system(size: 13, weight: .bold))
                            .lineLimit(1)

                        if localQuality.encoding != .unknown {
                            Text(localQuality.encoding.badgeLabel)
                                .font(.system(size: 10, weight: .semibold))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(
                                    Capsule().fill(
                                        localQuality.encoding.isLossless
                                        ? Color.green.opacity(0.15)
                                        : Color.orange.opacity(0.15)
                                    )
                                )
                                .foregroundStyle(localQuality.encoding.isLossless ? .green : .orange)
                        }
                    }

                    Text("本地文件：\(activeWallpaper.localFileName)（原位覆盖自动备份原图，支持一键撤回）")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    HStack(spacing: 10) {
                        Label("当前分辨率 \(activeWallpaper.formattedDimensions) (\(activeWallpaper.resolutionTier.rawValue))", systemImage: "aspectratio")
                        Text("•")
                        Text("文件体积 \(activeWallpaper.formattedFileSize)")
                    }
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                }

                Spacer()

                if isUpgradingThis {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text(isRestoringThis ? "正在还原原图..." : "正在下载并覆盖...")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                    }
                    .fixedSize()
                }
            }

            if let undoSnapshot {
                HStack(spacing: 10) {
                    ZStack {
                        Circle()
                            .fill(Color.orange.opacity(0.16))
                            .frame(width: 28, height: 28)
                        Image(systemName: "arrow.uturn.backward.circle.fill")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.orange)
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text("已备份覆盖前原图：\(undoSnapshot.previousDisplayFileName)")
                                .font(.system(size: 11.5, weight: .bold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)

                            if undoStepCount > 1 {
                                Text("可连撤 \(undoStepCount) 步")
                                    .font(.system(size: 9.5, weight: .bold))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1.5)
                                    .background(Capsule().fill(Color.orange.opacity(0.16)))
                                    .foregroundStyle(.orange)
                                    .fixedSize()
                            }
                        }

                        Text("覆盖前规格 \(undoSnapshot.previousPixelWidth)×\(undoSnapshot.previousPixelHeight) · \(undoSnapshot.previousEncodingBadge) · \(undoSnapshot.formattedPreviousFileSize)（若覆盖有误或更喜欢原版，可随时无损还原）")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 8)

                    Button {
                        coordinator.undoOriginalOverwrite(forWallpaperId: activeWallpaper.id)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.uturn.backward")
                                .font(.system(size: 10.5, weight: .bold))
                            Text(isRestoringThis ? "正在还原..." : "撤回覆盖")
                                .font(.system(size: 11, weight: .bold))
                        }
                        .padding(.horizontal, 11)
                        .padding(.vertical, 5.5)
                        .background(
                            Capsule()
                                .fill(Color.orange.opacity(isUpgradingThis ? 0.45 : 0.92))
                        )
                        .foregroundStyle(.white)
                    }
                    .buttonStyle(PressablePillButtonStyle())
                    .fixedSize()
                    .disabled(isUpgradingThis)
                    .help("无损还原为覆盖前的本地原图文件与原有标题、标签")
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Color.orange.opacity(0.08))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(Color.orange.opacity(0.32), lineWidth: 1)
                )
            } else if let metaAdoptionUndo {
                HStack(spacing: 8) {
                    Image(systemName: "tag.circle.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                    Text("刚采纳原站命名「\(metaAdoptionUndo.adoptedTitle)」与标签")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    Spacer(minLength: 8)

                    Button {
                        coordinator.undoMetadataAdoption(forWallpaperId: activeWallpaper.id)
                    } label: {
                        Label("撤回命名与标签", systemImage: "arrow.uturn.backward")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .fixedSize()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Color.accentColor.opacity(0.07))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(Color.accentColor.opacity(0.24), lineWidth: 1)
                )
            }

            if showApiKeyConfig {
                Divider().opacity(0.5)
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 8) {
                        Image(systemName: "key.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(Color.accentColor)
                        Text("可选配置 SauceNAO API Key（激活亿级 Pixiv / 插画原图库直搜）：")
                            .font(.system(size: 11, weight: .semibold))

                        Spacer()

                        Button {
                            NSWorkspace.shared.open(OriginalImageSearcher.sauceNAOApiKeyObtainURL)
                        } label: {
                            Label("免费获取 API Key ↗", systemImage: "arrow.up.right.square")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .tint(.accentColor)

                        Button {
                            dismiss()
                            coordinator.openSettings(tab: .credentials)
                        } label: {
                            Label("多站点凭证中心", systemImage: "gearshape")
                                .font(.system(size: 11))
                        }
                        .controlSize(.small)
                    }

                    HStack(spacing: 8) {
                        SecureField("粘贴 SauceNAO 免费 api_key（或包含 api_key=... 的链接）...", text: $coordinator.sauceNAOApiKey)
                            .textFieldStyle(.roundedBorder)
                            .controlSize(.small)

                        Button("保存并重新检索") {
                            Task { await performInAppDeepSearch(forceRefresh: true) }
                        }
                        .controlSize(.small)
                        .disabled(isSearchingInternal)
                    }

                    Text("获取方式：点击右上角「免费获取 API Key ↗」打开 saucenao.com/user.php?page=search-api，注册/登录账号后在 Account → api 页面即可直接复制 api_key。")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(12)
        .glassCard(cornerRadius: 12)
    }

    // MARK: - 3. App 内置自动化无损原图直搜结果区（含全场最佳画质对比推荐横幅）

    private func inAppAutomatedMatchesSection(
        activeWallpaper: WallpaperItem,
        localQuality: LocalImageQualitySummary
    ) -> some View {
        let missingSauceKey = coordinator.sauceNAOApiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let allAreLowConfidence = !matches.isEmpty && matches.allSatisfy(\.isLowConfidenceCandidate)
        let bestUpgradeMatch = matches.first {
            !$0.isLowConfidenceCandidate
                && $0.hasDownloadableOriginal
                && $0.assessQuality(against: localQuality).recommendation == .upgradeRecommended
        }
        let hasDownloadableMatches = matches.contains { !$0.isLowConfidenceCandidate && $0.hasDownloadableOriginal }

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Label("多源画质对比与无损图站穿透（自动按画质从高到低排序）", systemImage: "bolt.badge.clock.fill")
                    .font(.system(size: 13, weight: .bold))

                Spacer(minLength: 4)

                if isSearchingInternal {
                    HStack(spacing: 5) {
                        PulseDotView(color: .accentColor)
                        Text("实时穿透中")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2.5)
                    .background(Capsule().fill(Color.accentColor.opacity(0.10)))
                } else if let cachedDate = cachedSearchedAt {
                    HStack(spacing: 5) {
                        HStack(spacing: 4) {
                            Image(systemName: "clock.arrow.circlepath")
                                .font(.system(size: 10, weight: .semibold))
                            Text("已缓存 · \(Self.formatCacheAge(cachedDate)) (1天有效)")
                                .font(.system(size: 10.5, weight: .medium))
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Color.primary.opacity(0.06)))
                        .foregroundStyle(.secondary)
                        .help("搜原图结果本地持久化保留 1 天（24 小时），点击右上角「重新检索」可立即刷新")

                        Button {
                            let cacheKey = activeWallpaper.fileHash
                            Task {
                                await OriginalImageSearcher.shared.invalidateCache(forKey: cacheKey)
                            }
                            withAnimation(AuraWallAnimation.pillMicro) {
                                cachedSearchedAt = nil
                                matches = []
                                channelReports = []
                                searchError = "已删除该壁纸的搜原图持久化缓存，点击右上角「重新检索」可随时再次查找"
                            }
                            coordinator.showToast("已删除该壁纸的搜原图持久化记录")
                        } label: {
                            Image(systemName: "trash")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 6.5)
                                .padding(.vertical, 3.5)
                                .background(Capsule().fill(Color.primary.opacity(0.055)))
                        }
                        .buttonStyle(.plain)
                        .fixedSize()
                        .help("删除此图的搜原图本地持久化缓存")
                    }
                }
            }

            if !channelReports.isEmpty && !isSearchingInternal {
                channelDiagnosticsBar
            }

            if isSearchingInternal {
                originalSearchSkeletonSection
            } else if matches.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "magnifyingglass.circle")
                        .font(.system(size: 24, weight: .light))
                        .foregroundStyle(.secondary)
                    Text(searchError ?? "内置插画与精确指纹库未命中直接无损源（若为三次元摄影、自然风景、游戏壁纸或重度裁剪图，请点击下方 Yandex / Google Lens / Ascii2d 一键直达结果页）")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 16)

                    if missingSauceKey {
                        HStack(spacing: 8) {
                            Button {
                                withAnimation(.easeInOut(duration: 0.18)) { showApiKeyConfig = true }
                            } label: {
                                Label("填入 SauceNAO 密钥解锁亿级 Pixiv 库", systemImage: "key.fill")
                                    .font(.system(size: 11))
                            }
                            .controlSize(.small)

                            Button {
                                NSWorkspace.shared.open(OriginalImageSearcher.sauceNAOApiKeyObtainURL)
                            } label: {
                                Label("免费获取 SauceNAO Key ↗", systemImage: "arrow.up.right.square")
                                    .font(.system(size: 11))
                            }
                            .controlSize(.small)
                        }
                        .padding(.top, 2)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(20)
                .glassCard(cornerRadius: 12)
            } else {
                // 全场画质 PK 选优结论横幅（或疑似局部裁剪核验提示横幅）
                if allAreLowConfidence {
                    lowConfidenceCropFallbackBanner
                } else if let best = bestUpgradeMatch {
                    bestUpgradeRecommendationBanner(activeWallpaper: activeWallpaper, best: best, localQuality: localQuality)
                } else if hasDownloadableMatches {
                    alreadyOptimalQualityBanner(activeWallpaper: activeWallpaper, localQuality: localQuality)
                }

                ForEach(matches) { match in
                    matchResultCard(
                        match,
                        activeWallpaper: activeWallpaper,
                        localQuality: localQuality,
                        isTopRecommended: (match.id == bestUpgradeMatch?.id)
                    )
                    .id("orig_search_match_\(match.id.uuidString)")
                }
            }
        }
    }

    // MARK: - 3B. 原图溯源重新检索呼吸微光骨架占位区（彻底清空旧结果横幅与旧卡片，撑住版面高度）

    private var originalSearchSkeletonSection: some View {
        let scanningChannels = ["本地线索 / MD5", "SauceNAO 亿级库", "IQDB 多源", "Danbooru / Moebooru", "Ascii2d 特征"]

        return BreathingClockScope {
            BreathingTimeReader { timestamp, _ in
                let bannerBreath = SkeletonBreathingMath.breathIntensity(at: timestamp)

                VStack(alignment: .leading, spacing: 10) {
                    VStack(alignment: .leading, spacing: 9) {
                        HStack(spacing: 11) {
                            BreathingSpinnerBadge(size: 34, controlSize: .small)

                            VStack(alignment: .leading, spacing: 2.5) {
                                Text("正在跨库并发穿透无损原图源并对比远端画质…")
                                    .font(.system(size: 12.5, weight: .bold))
                                    .foregroundStyle(.primary)
                                Text("已清空上一轮旧匹配信息 · 正在提取精确 MD5 与高清自适应特征图实时检索各大无损插画库")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }

                            Spacer(minLength: 0)
                        }

                        FlowTagLayout(spacing: 6) {
                            ForEach(Array(scanningChannels.enumerated()), id: \.offset) { idx, channel in
                                BreathingStagePill(
                                    title: "\(channel)：检索中",
                                    stageIndex: idx,
                                    totalStages: scanningChannels.count,
                                    fontSize: 10,
                                    horizontalPadding: 8,
                                    verticalPadding: 3
                                )
                            }
                        }
                    }
                    .padding(12)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(AuraWallSurfaceColors.elevatedCardBackground)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(Color.accentColor.opacity(0.18 + 0.24 * bannerBreath), lineWidth: 1.05)
                    )

                    ForEach(0..<3, id: \.self) { idx in
                        OriginalMatchSkeletonCardView(rowIndex: idx)
                    }
                }
                .allowsHitTesting(false)
            }
        }
    }

    /// 多通道检索执行状态与限流/未配密钥透明诊断胶囊栏
    private var channelDiagnosticsBar: some View {
        FlowTagLayout(spacing: 6) {
            ForEach(channelReports) { report in
                let style = channelChipStyle(for: report.status)
                let labelText: String = {
                    if let msg = report.message, !msg.isEmpty {
                        return "\(report.channelName)：\(msg)"
                    }
                    return report.channelName
                }()
                let isActionableSauce = report.id == "saucenao" && (report.status == .skippedNoKey || report.status == .authError)

                if isActionableSauce {
                    Button {
                        withAnimation(.easeInOut(duration: 0.18)) { showApiKeyConfig = true }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: style.icon)
                                .font(.system(size: 9.5, weight: .semibold))
                            Text("\(labelText) (点击配置)")
                                .font(.system(size: 10, weight: .semibold))
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(style.bg))
                        .foregroundStyle(style.fg)
                    }
                    .buttonStyle(.plain)
                } else {
                    HStack(spacing: 4) {
                        Image(systemName: style.icon)
                            .font(.system(size: 9.5, weight: .semibold))
                        Text(labelText)
                            .font(.system(size: 10, weight: report.status == .hit ? .semibold : .medium))
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(style.bg))
                    .foregroundStyle(style.fg)
                }
            }
        }
    }

    private func channelChipStyle(for status: OriginalSearchChannelReport.Status) -> (icon: String, fg: Color, bg: Color) {
        switch status {
        case .hit:
            return ("checkmark.circle.fill", .green, Color.green.opacity(0.13))
        case .empty:
            return ("minus.circle", .secondary, Color.primary.opacity(0.05))
        case .skippedNoKey:
            return ("key.fill", Color.accentColor, Color.accentColor.opacity(0.12))
        case .rateLimited:
            return ("clock.badge.exclamationmark", .orange, Color.orange.opacity(0.14))
        case .authError:
            return ("exclamationmark.triangle.fill", .red, Color.red.opacity(0.13))
        case .unavailable:
            return ("wifi.exclamationmark", .orange, Color.orange.opacity(0.12))
        }
    }

    /// 当无 ≥70% 高确信匹配、自动降级展示 55%~69% 疑似局部裁剪/近似构图候选时的核验提示横幅
    private var lowConfidenceCropFallbackBanner: some View {
        HStack(spacing: 10) {
            ZStack {
                Circle()
                    .fill(Color.orange.opacity(0.16))
                    .frame(width: 32, height: 32)
                Image(systemName: "crop")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.orange)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text("未命中完全一致的全幅原图，已为您召回 \(matches.count) 条「疑似局部裁剪 / 近似构图」出处候选")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.primary)
                Text("壁纸经裁切后全局相似度通常会降至 55%~69%。为避免误覆盖，请先点击卡片左侧「对比预览」核实确属同一作品后再手动采用。")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(11)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(Color.orange.opacity(0.08))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.35), lineWidth: 1)
        )
    }

    /// 顶部「全场最佳画质源」对比选优横幅
    private func bestUpgradeRecommendationBanner(
        activeWallpaper: WallpaperItem,
        best: OriginalSearchMatch,
        localQuality: LocalImageQualitySummary
    ) -> some View {
        let assessment = best.assessQuality(against: localQuality)
        let isDownloadingBest = coordinator.upgradingOriginalMatchIds.contains(best.id)
        let isUpgradingAny = coordinator.upgradingWallpaperIds.contains(activeWallpaper.id)
        let localFmt = localQuality.encoding != .unknown ? " · \(localQuality.encoding.badgeLabel)" : ""
        let localSpecText = "\(activeWallpaper.pixelWidth)×\(activeWallpaper.pixelHeight)\(localFmt) · \(activeWallpaper.formattedFileSize)"
        let remoteSpecText = best.formattedDimensions ?? "高清无损源"

        return HStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(Color.green.opacity(0.16))
                    .frame(width: 36, height: 36)
                Image(systemName: "crown.fill")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.green)
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text("智能选优结论：推荐下载「\(best.engineBadge)」")
                        .font(.system(size: 12.5, weight: .bold))
                        .foregroundStyle(.primary)
                    if matches.count > 1 {
                        Text("共对比 \(matches.count) 个候选源")
                            .font(.system(size: 10, weight: .semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(Capsule().fill(Color.green.opacity(0.14)))
                            .foregroundStyle(.green)
                    }
                }

                HStack(spacing: 6) {
                    Text("本地 \(localSpecText)")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                    Image(systemName: "arrow.right")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.green)
                    Text("最佳源 \(remoteSpecText)")
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundStyle(.green)
                }
                .lineLimit(1)

                Text(assessment.reasonDetail)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 6)

            if isDownloadingBest {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("正在覆盖...")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                }
            } else {
                Button {
                    coordinator.downloadHDOriginalFromMatch(best, replaceItem: activeWallpaper)
                } label: {
                    Label("一键下载最佳原图", systemImage: "arrow.down.circle.fill")
                        .font(.system(size: 11.5, weight: .semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(.green)
                .controlSize(.regular)
                .disabled(isUpgradingAny)
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.green.opacity(0.08))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.green.opacity(0.38), lineWidth: 1)
        )
    }

    /// 当本地图片已达到或超越所有候选源时的清爽确认横幅
    private func alreadyOptimalQualityBanner(
        activeWallpaper: WallpaperItem,
        localQuality: LocalImageQualitySummary
    ) -> some View {
        let localFmt = localQuality.encoding != .unknown ? " · \(localQuality.encoding.badgeLabel)" : ""
        return HStack(spacing: 10) {
            Image(systemName: "checkmark.seal.fill")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.green)
            Text("画质对比结论：当前本地图片（\(activeWallpaper.pixelWidth)×\(activeWallpaper.pixelHeight)\(localFmt)）规格已达到或优于全部候选源，通常无需重复下载；若肉眼对比发现细节或差分不同，仍可点击下方「下载覆盖原图」手动替换。")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(11)
        .glassCard(cornerRadius: 11)
    }

    private func matchResultCard(
        _ match: OriginalSearchMatch,
        activeWallpaper: WallpaperItem,
        localQuality: LocalImageQualitySummary,
        isTopRecommended: Bool = false
    ) -> some View {
        let assessment = match.assessQuality(against: localQuality)
        let comparisonChips = match.qualityComparisonChips(against: localQuality)
        let isUpgrade = (assessment.recommendation == .upgradeRecommended)
        let shouldSkip = (assessment.recommendation == .skipDownload)
        let isDownloadingThisMatch = coordinator.upgradingOriginalMatchIds.contains(match.id)
        let isUpgradingAnyForThisWP = coordinator.upgradingWallpaperIds.contains(activeWallpaper.id)

        return HStack(alignment: .top, spacing: 14) {
            // 左侧：来源图可视化缩略预览（点击可弹出大图并排对比）
            Button {
                comparingMatch = match
            } label: {
                ZStack(alignment: .bottomTrailing) {
                    Color.clear
                        .frame(width: 124, height: 88)
                        .overlay {
                            RemoteMatchPreviewView(
                                primaryURL: match.previewImageUrl ?? match.hdImageUrl,
                                fallbackURL: match.fallbackPreviewUrl,
                                referer: match.referer,
                                maxPixel: 480
                            )
                            .allowsHitTesting(false)
                        }
                        .clipped()
                        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .background {
                            if focusedSearchMatchId == match.id {
                                QuickLookSelectedCardAnchor(
                                    anchorKey: "orig_match:\(match.id.uuidString)",
                                    layout: .aspectFill(topCornerRadius: 9, bottomCornerRadius: 9)
                                )
                            }
                        }
                        .overlay(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .strokeBorder(
                                    isTopRecommended
                                    ? Color.green.opacity(0.75)
                                    : (isUpgrade ? Color.green.opacity(0.45) : Color.primary.opacity(0.12)),
                                    lineWidth: isTopRecommended ? 2 : (isUpgrade ? 1.5 : 1)
                                )
                        )

                    HStack(spacing: 3) {
                        Image(systemName: "plus.magnifyingglass")
                            .font(.system(size: 9, weight: .bold))
                        Text("对比预览")
                            .font(.system(size: 9, weight: .semibold))
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2.5)
                    .background(
                        Capsule()
                            .fill(Color.black.opacity(0.62))
                            .overlay(Capsule().strokeBorder(Color.white.opacity(0.24), lineWidth: 0.6))
                    )
                    .foregroundStyle(.white)
                    .padding(5)
                }
            }
            .buttonStyle(.plain)
            .help("点击放大并与本地原图并排对比画幅与细节")

            // 右侧：来源元数据、多维量化画质对比与智能操作栏
            VStack(alignment: .leading, spacing: 7) {
                FlowTagLayout(spacing: 6) {
                    if isTopRecommended {
                        HStack(spacing: 3) {
                            Image(systemName: "crown.fill")
                                .font(.system(size: 9, weight: .bold))
                            Text("最佳画质首选")
                                .font(.system(size: 10, weight: .bold))
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Color.green))
                        .foregroundStyle(.white)
                    }

                    Text(match.engineBadge)
                        .font(.system(size: 10, weight: .bold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Color.accentColor.opacity(0.15)))
                        .foregroundStyle(Color.accentColor)

                    Text("相似度 \(match.similarityPercent)%")
                        .font(.system(size: 10, weight: .semibold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(Capsule().fill(Color.primary.opacity(0.06)))
                        .foregroundStyle(.secondary)

                    Text(assessment.badgeText)
                        .font(.system(size: 10, weight: .bold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2.5)
                        .background(
                            Capsule().fill(
                                match.isLowConfidenceCandidate
                                ? Color.orange.opacity(0.16)
                                : (isUpgrade
                                   ? Color.green.opacity(0.17)
                                   : (shouldSkip ? Color.secondary.opacity(0.12) : Color.blue.opacity(0.12)))
                            )
                        )
                        .foregroundStyle(
                            match.isLowConfidenceCandidate
                            ? .orange
                            : (isUpgrade ? .green : (shouldSkip ? .secondary : .blue))
                        )
                }

                HStack(alignment: .center, spacing: 8) {
                    Text(match.title)
                        .font(.system(size: 13.5, weight: .bold))
                        .lineLimit(1)

                    if let author = match.authorName, !author.isEmpty {
                        if coordinator.canOpenAuthorWorks(for: match) {
                            Button {
                                coordinator.openAuthorWorksInBrowser(for: match)
                            } label: {
                                HStack(spacing: 3.5) {
                                    Image(systemName: "paintbrush.pointed.fill")
                                        .font(.system(size: 9, weight: .semibold))
                                    Text(author)
                                        .font(.system(size: 11, weight: .semibold))
                                        .lineLimit(1)
                                    Image(systemName: "arrow.up.right")
                                        .font(.system(size: 8.5, weight: .bold))
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 2.5)
                                .background(Capsule().fill(Color.accentColor.opacity(0.13)))
                                .foregroundStyle(Color.accentColor)
                            }
                            .buttonStyle(.plain)
                            .fixedSize()
                            .help(coordinator.authorWorksMenuTitle(for: match))
                        } else {
                            Text("画师 / 作者：\(author)")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }

                // 本地 vs 候选源 量化画质对比胶囊栏（分辨率 / 编码无损度 / 文件体积与码率）
                if !comparisonChips.isEmpty {
                    FlowTagLayout(spacing: 6) {
                        ForEach(comparisonChips) { chip in
                            metricComparisonChipView(chip)
                        }
                    }
                }

                // 画质评估具体依据提示行
                HStack(spacing: 5) {
                    Image(systemName: match.isLowConfidenceCandidate ? "crop" : (isUpgrade ? "sparkles" : (shouldSkip ? "checkmark.circle.fill" : "info.circle")))
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(match.isLowConfidenceCandidate ? .orange : (isUpgrade ? .green : .secondary))
                    Text(assessment.reasonDetail)
                        .font(.system(size: 11, weight: (isUpgrade || match.isLowConfidenceCandidate) ? .medium : .regular))
                        .foregroundStyle(match.isLowConfidenceCandidate ? .orange : (isUpgrade ? .green : .secondary))
                        .fixedSize(horizontal: false, vertical: true)
                }

                if !match.tags.isEmpty {
                    FlowTagLayout(spacing: 5) {
                        ForEach(Array(match.tags.prefix(9)), id: \.self) { tag in
                            Button {
                                dismiss()
                                onNavigateToMainSection?()
                                coordinator.searchByTag(tag, anchorItem: activeWallpaper)
                            } label: {
                                Text("#\(tag)")
                                    .font(.system(size: 10))
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(Capsule().fill(Color.blue.opacity(0.10)))
                                    .foregroundStyle(.blue)
                            }
                            .buttonStyle(.plain)
                            .help("点击在本地图库中搜索「\(tag)」相关壁纸")
                        }
                    }
                }

                FlowTagLayout(spacing: 6) {
                    // 只要候选源携带有效原图直链即始终提供下载按钮：系统推荐升级时高亮显示，系统判定无需下载时降为次级按钮供肉眼细节/差分裁决
                    if match.hasDownloadableOriginal {
                        if isDownloadingThisMatch {
                            HStack(spacing: 6) {
                                ProgressView().controlSize(.small)
                                Text("正在下载并覆盖原图...")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(Color.accentColor)
                            }
                            .padding(.trailing, 4)
                            .fixedSize()
                        } else if isUpgrade {
                            Button {
                                coordinator.downloadHDOriginalFromMatch(match, replaceItem: activeWallpaper)
                            } label: {
                                Label(
                                    isTopRecommended ? "下载最佳原图覆盖" : "下载覆盖原图",
                                    systemImage: "arrow.down.circle.fill"
                                )
                                .font(.system(size: 11, weight: .semibold))
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .fixedSize()
                            .disabled(isUpgradingAnyForThisWP)
                            .help("下载该高清候选源原图并原位覆盖本地图片（自动无损备份当前原图，支持一键撤回）")
                        } else {
                            Button {
                                coordinator.downloadHDOriginalFromMatch(match, replaceItem: activeWallpaper)
                            } label: {
                                Label("下载覆盖原图", systemImage: "arrow.down.circle")
                                    .font(.system(size: 11, weight: .medium))
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .fixedSize()
                            .disabled(isUpgradingAnyForThisWP)
                            .help(
                                shouldSkip
                                    ? "即使系统判定规格无需升级，若肉眼对比发现细节或差分不同，仍可手动下载覆盖（自动无损备份当前原图，支持一键撤回）"
                                    : "下载该候选源原图并原位覆盖当前本地图片（自动无损备份当前原图，支持一键撤回）"
                            )
                        }
                    }

                    Button {
                        pendingAdoptMatch = match
                    } label: {
                        Label("采纳命名与标签", systemImage: "tag.fill")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .fixedSize()

                    Button {
                        dismiss()
                        onNavigateToMainSection?()
                        withAnimation(AuraWallAnimation.pillMicro) {
                            coordinator.exploreSimilarStyle(from: match, fallbackWallpaper: activeWallpaper)
                        }
                    } label: {
                        Label("相似推荐", systemImage: "point.3.connected.trianglepath.dotted")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .fixedSize()
                    .help("以此原站作品的协同图谱、画师与标签为种子，寻觅更多同画风壁纸")

                    Button {
                        comparingMatch = match
                    } label: {
                        Label("大图对比", systemImage: "eye")
                            .font(.system(size: 11))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .fixedSize()

                    Button {
                        QuickLookPreviewCoordinator.resignTextInputFocusIfNeeded()
                        focusedSearchMatchId = match.id
                        QuickLookPreviewCoordinator.shared.presentQuickLook(
                            for: match,
                            anchorKey: "orig_match:\(match.id.uuidString)"
                        )
                    } label: {
                        Label("原图速览 (空格)", systemImage: "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: 11))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .fixedSize()
                    .help("零污染拉取该候选源原图并用系统 Quick Look 100% 放大查验细节")

                    if let pageURL = URL(string: match.sourcePageUrl) {
                        Button {
                            NSWorkspace.shared.open(pageURL)
                        } label: {
                            Label("原网页", systemImage: "safari")
                                .font(.system(size: 11))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .fixedSize()
                    }

                    if coordinator.canOpenAuthorWorks(for: match) {
                        Button {
                            coordinator.openAuthorWorksInBrowser(for: match)
                        } label: {
                            Label("作者主页", systemImage: "arrow.up.right.square")
                                .font(.system(size: 11))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .fixedSize()
                        .help(coordinator.authorWorksMenuTitle(for: match))
                    }
                }
                .padding(.top, 2)
            }
        }
        .padding(13)
        .nativeCardClick(
            onSingleClick: {
                QuickLookPreviewCoordinator.resignTextInputFocusIfNeeded()
                withAnimation(AuraWallAnimation.pillMicro) {
                    focusedSearchMatchId = match.id
                }
            },
            onDoubleClick: {
                QuickLookPreviewCoordinator.resignTextInputFocusIfNeeded()
                focusedSearchMatchId = match.id
                QuickLookPreviewCoordinator.shared.presentQuickLook(
                    for: match,
                    anchorKey: "orig_match:\(match.id.uuidString)"
                )
            }
        )
        .glassCard(cornerRadius: 12, isHighlighted: focusedSearchMatchId == match.id || isTopRecommended || isUpgrade)
        .overlay {
            if focusedSearchMatchId == match.id {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.accentColor.opacity(0.88), lineWidth: 1.8)
                    .allowsHitTesting(false)
            }
        }
        .help("单击选中按空格预览原图 · 双击直接快速查看原图细节")
    }

    private func metricComparisonChipView(_ chip: QualityMetricChip) -> some View {
        let fgColor: Color = {
            switch chip.tone {
            case .better: return .green
            case .equal: return .primary.opacity(0.78)
            case .worse: return .secondary
            case .neutral: return .secondary
            }
        }()
        let bgColor: Color = {
            switch chip.tone {
            case .better: return Color.green.opacity(0.13)
            case .equal: return Color.primary.opacity(0.07)
            case .worse: return Color.orange.opacity(0.10)
            case .neutral: return Color.primary.opacity(0.05)
            }
        }()

        return HStack(spacing: 4) {
            Image(systemName: chip.iconName)
                .font(.system(size: 9.5, weight: .semibold))
            Text(chip.text)
                .font(.system(size: 10.5, weight: chip.tone == .better ? .semibold : .medium, design: .monospaced))
        }
        .padding(.horizontal, 7.5)
        .padding(.vertical, 2.5)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(bgColor))
        .foregroundStyle(fgColor)
    }

    // MARK: - 4. 五大全球视觉搜索引擎一键浏览器直达区

    private var externalVisualEnginesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Label("全网通用视觉引擎一键搜大图（无需手动上传选图，自动直达浏览器结果页）", systemImage: "globe.americas.fill")
                    .font(.system(size: 13, weight: .bold))
                Text("非常适合自然风景、摄影照片、游戏壁纸或被裁剪壁纸。在网页中找到 4K/8K 原图后，悬停点击 AuraWall 浏览器插件按钮即可一键收进图库。")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                ForEach(ExternalVisualSearchEngine.allCases) { engine in
                    let isLaunching = (launchingEngine == engine)
                    Button {
                        launchExternalEngine(engine)
                    } label: {
                        HStack(spacing: 10) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(Color.accentColor.opacity(0.13))
                                    .frame(width: 34, height: 34)
                                if isLaunching {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Image(systemName: engine.iconName)
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundStyle(Color.accentColor)
                                }
                            }

                            VStack(alignment: .leading, spacing: 2) {
                                Text(engine.rawValue)
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(.primary)
                                Text(engine.subtitle)
                                    .font(.system(size: 10))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Image(systemName: "arrow.up.right")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .padding(10)
                        .glassCard(cornerRadius: 11)
                    }
                    .buttonStyle(.plain)
                    .disabled(launchingEngine != nil)
                }
            }
        }
    }

    // MARK: - 搜索执行动作（优先命中双级本地缓存，重新检索时第 0 毫秒立即清空旧列表）

    /// 发起实时检索前同步清空所有上一轮结果卡片、选优结论横幅、通道诊断与焦点状态
    private func resetResultsForActiveSearch() {
        matches = []
        channelReports = []
        cachedSearchedAt = nil
        searchError = nil
        focusedSearchMatchId = nil
        comparingMatch = nil
        pendingAdoptMatch = nil
    }

    private func performInAppDeepSearch(forceRefresh: Bool) async {
        searchError = nil
        let authSnapshot = coordinator.currentSiteAuthBundle
        let localHints = OriginalSearchLocalHints(
            knownPlatform: wallpaper.sourcePlatform,
            knownArtworkId: wallpaper.artworkId,
            knownSourcePageUrl: wallpaper.sourcePageUrl,
            styleCategory: wallpaper.styleCategory
        )

        if forceRefresh {
            resetResultsForActiveSearch()
            isSearchingInternal = true
        } else if let diskOrMemCached = await OriginalImageSearcher.shared.cachedSearchEntry(
            for: wallpaper.fileURL,
            cacheKey: wallpaper.fileHash,
            auth: authSnapshot
        ) {
            matches = diskOrMemCached.matches
            channelReports = diskOrMemCached.channelReports
            cachedSearchedAt = diskOrMemCached.searchedAt
            return
        } else {
            resetResultsForActiveSearch()
            isSearchingInternal = true
        }

        do {
            let result = try await OriginalImageSearcher.shared.searchOriginalSourcesWithCache(
                for: wallpaper.fileURL,
                cacheKey: wallpaper.fileHash,
                forceRefresh: forceRefresh,
                auth: authSnapshot,
                hints: localHints
            )
            matches = result.entry.matches
            channelReports = result.entry.channelReports
            cachedSearchedAt = result.entry.searchedAt
        } catch {
            searchError = "检索异常：\(error.localizedDescription)"
        }
        isSearchingInternal = false
    }

    private func launchExternalEngine(_ engine: ExternalVisualSearchEngine) {
        launchingEngine = engine
        let fileURL = wallpaper.fileURL
        let fileHash = wallpaper.fileHash
        Task { @MainActor in
            defer { launchingEngine = nil }
            do {
                let targetURL = try await OriginalImageSearcher.shared.buildExternalEngineSearchURL(
                    engine: engine,
                    for: fileURL,
                    cacheKey: fileHash
                )
                NSWorkspace.shared.open(targetURL)
                coordinator.showToast("已在浏览器打开 \(engine.rawValue)")
            } catch {
                coordinator.showToast("启动外部搜图失败：\(error.localizedDescription)")
            }
        }
    }

    private static func formatCacheAge(_ date: Date) -> String {
        let elapsed = max(0, Int(Date().timeIntervalSince(date)))
        if elapsed < 45 {
            return "刚刚"
        } else if elapsed < 3600 {
            return "\(elapsed / 60) 分钟前"
        } else if elapsed < 86400 {
            return "\(elapsed / 3600) 小时前"
        } else {
            return "\(elapsed / 86400) 天前"
        }
    }
}

// MARK: - 原图溯源横向候选源呼吸微光骨架占位卡（与真实 matchResultCard 等比例）

private struct OriginalMatchSkeletonCardView: View {
    let rowIndex: Int

    private var baseDelay: Double {
        Double(rowIndex) * 0.16
    }

    private var titleWidth: CGFloat {
        let widths: [CGFloat] = [230, 186, 208]
        return widths[rowIndex % widths.count]
    }

    var body: some View {
        BreathingTimeReader { timestamp, reduceMotion in
            let cardBreath = SkeletonBreathingMath.breathIntensity(at: timestamp, phaseDelay: baseDelay)

            HStack(alignment: .top, spacing: 14) {
                // 左侧 124x88 缩略图呼吸流光骨架占位框
                ZStack(alignment: .bottomTrailing) {
                    BreathingSkeletonBlock(
                        cornerRadius: 9,
                        tone: .cover,
                        phaseDelay: baseDelay
                    )
                    .frame(width: 124, height: 88)
                    .overlay {
                        Image(systemName: "photo")
                            .font(.system(size: 18.5, weight: .light))
                            .foregroundStyle(Color.accentColor.opacity(0.22 + 0.34 * cardBreath))
                            .scaleEffect(reduceMotion ? 1.0 : (0.89 + 0.16 * cardBreath))
                    }

                    Capsule()
                        .fill(AuraWallSurfaceColors.elevatedCardBackground.opacity(0.84))
                        .frame(width: 54, height: 17)
                        .overlay {
                            BreathingSkeletonBlock(isCapsule: true, tone: .neutral, phaseDelay: baseDelay + 0.06)
                        }
                        .padding(5)
                }

                // 右侧多维画质对比与操作行空白骨架
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 6) {
                        if rowIndex == 0 {
                            BreathingSkeletonBlock(isCapsule: true, tone: .accent, phaseDelay: baseDelay + 0.03)
                                .frame(width: 84, height: 19)
                        }
                        BreathingSkeletonBlock(isCapsule: true, tone: .accent, phaseDelay: baseDelay + 0.06)
                            .frame(width: 96, height: 19)
                        BreathingSkeletonBlock(isCapsule: true, tone: .subtle, phaseDelay: baseDelay + 0.09)
                            .frame(width: 68, height: 18)
                        BreathingSkeletonBlock(isCapsule: true, tone: .subtle, phaseDelay: baseDelay + 0.12)
                            .frame(width: 78, height: 18)
                    }

                    HStack(spacing: 8) {
                        BreathingSkeletonBlock(cornerRadius: 4.5, tone: .neutral, phaseDelay: baseDelay + 0.07)
                            .frame(width: titleWidth, height: 15)
                        BreathingSkeletonBlock(isCapsule: true, tone: .subtle, phaseDelay: baseDelay + 0.11)
                            .frame(width: 76, height: 17)
                    }

                    HStack(spacing: 6) {
                        BreathingSkeletonBlock(cornerRadius: 6, tone: .subtle, phaseDelay: baseDelay + 0.09)
                            .frame(width: 112, height: 19)
                        BreathingSkeletonBlock(cornerRadius: 6, tone: .subtle, phaseDelay: baseDelay + 0.12)
                            .frame(width: 86, height: 19)
                        BreathingSkeletonBlock(cornerRadius: 6, tone: .subtle, phaseDelay: baseDelay + 0.14)
                            .frame(width: 94, height: 19)
                    }

                    HStack(spacing: 6) {
                        BreathingSkeletonBlock(cornerRadius: 6, tone: .accent, phaseDelay: baseDelay + 0.11)
                            .frame(width: 108, height: 22)
                        BreathingSkeletonBlock(cornerRadius: 6, tone: .subtle, phaseDelay: baseDelay + 0.13)
                            .frame(width: 98, height: 22)
                        BreathingSkeletonBlock(cornerRadius: 6, tone: .subtle, phaseDelay: baseDelay + 0.15)
                            .frame(width: 76, height: 22)
                        BreathingSkeletonBlock(cornerRadius: 6, tone: .subtle, phaseDelay: baseDelay + 0.17)
                            .frame(width: 72, height: 22)
                    }
                    .padding(.top, 2)
                }

                Spacer(minLength: 0)
            }
            .padding(13)
            .glassCard(cornerRadius: 12)
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(
                        Color.accentColor.opacity(0.04 + 0.22 * cardBreath),
                        lineWidth: 1.05
                    )
            }
        }
    }
}

// MARK: - 携带防盗链 Referer 且硬件降采样的远程匹配预览图组件

public struct RemoteMatchPreviewView: View {
    public let primaryURL: String?
    public var fallbackURL: String? = nil
    public var referer: String? = nil
    public var maxPixel: Int = 720
    public var contentMode: ContentMode = .fill

    @State private var loadedImage: NSImage? = nil
    @State private var isLoading: Bool = false

    public init(
        primaryURL: String?,
        fallbackURL: String? = nil,
        referer: String? = nil,
        maxPixel: Int = 720,
        contentMode: ContentMode = .fill
    ) {
        self.primaryURL = primaryURL
        self.fallbackURL = fallbackURL
        self.referer = referer
        self.maxPixel = maxPixel
        self.contentMode = contentMode
    }

    public var body: some View {
        let effectiveURL = primaryURL ?? fallbackURL
        // 支持本地 file:// 路径（便于离线测试与视觉快照核验）或远程缓存命中直出
        let cached: NSImage? = loadedImage ?? effectiveURL.flatMap { ThumbnailCache.shared.cachedRemotePreview(url: $0, maxPixel: maxPixel) }

        ZStack {
            LinearGradient(
                colors: [
                    Color.primary.opacity(0.08),
                    Color.primary.opacity(0.03)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            if let img = cached {
                Image(nsImage: img)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
            } else if isLoading {
                ZStack {
                    BreathingSkeletonBlock(cornerRadius: 0, tone: .cover)
                    ProgressView()
                        .controlSize(.small)
                }
            } else {
                VStack(spacing: 3) {
                    Image(systemName: "photo")
                        .font(.system(size: 16, weight: .light))
                    Text("无预览图")
                        .font(.system(size: 9))
                }
                .foregroundStyle(.secondary.opacity(0.7))
            }
        }
        .clipped()
        .contentShape(Rectangle())
        .task(id: "\(effectiveURL ?? "none")_\(maxPixel)") {
            guard let urlStr = effectiveURL, !urlStr.isEmpty else { return }
            if ThumbnailCache.shared.cachedRemotePreview(url: urlStr, maxPixel: maxPixel) != nil {
                return
            }

            isLoading = true
            let fetched = await ThumbnailCache.shared.remotePreviewImage(
                primaryURL: primaryURL,
                fallbackURL: fallbackURL,
                referer: referer,
                maxPixel: maxPixel
            )
            if !Task.isCancelled {
                loadedImage = fetched
                isLoading = false
            }
        }
    }
}

// MARK: - 本地图 vs 搜出原图 并排大图预览对比弹窗（支持多倍率细节纹理检视）

struct OriginalMatchComparisonSheet: View {
    private enum ZoomScaleOption: CGFloat, CaseIterable, Identifiable {
        case fit = 1.0
        case zoom15x = 1.75
        case zoom25x = 2.5

        var id: CGFloat { rawValue }
        var label: String {
            switch self {
            case .fit: return "适应窗口"
            case .zoom15x: return "1.75× 细节"
            case .zoom25x: return "2.5× 纹理"
            }
        }
    }

    @Environment(\.dismiss) private var dismiss
    @Bindable var coordinator: AppCoordinator
    let wallpaper: WallpaperItem
    let localQuality: LocalImageQualitySummary
    let match: OriginalSearchMatch
    @State private var zoomOption: ZoomScaleOption = .fit
    @State private var showAdoptConfirmation: Bool = false
    @State private var isRightMatchFocused: Bool = true
    @State private var compareQuickLookSessionId: UUID = UUID()

    var body: some View {
        let assessment = match.assessQuality(against: localQuality)
        let isUpgrade = (assessment.recommendation == .upgradeRecommended)
        let shouldSkip = (assessment.recommendation == .skipDownload)
        let isUpgrading = coordinator.upgradingWallpaperIds.contains(wallpaper.id)

        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Label("本地图片 vs 候选源画质细节并排对比", systemImage: "rectangle.split.2x1.fill")
                    .font(.system(size: 14, weight: .bold))

                Spacer()

                Picker("缩放比例", selection: $zoomOption) {
                    ForEach(ZoomScaleOption.allCases) { opt in
                        Text(opt.label).tag(opt)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 220)
                .controlSize(.small)

                Text(assessment.badgeText)
                    .font(.system(size: 11, weight: .bold))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(isUpgrade ? Color.green.opacity(0.17) : Color.secondary.opacity(0.13)))
                    .foregroundStyle(isUpgrade ? .green : .secondary)

                Button {
                    QuickLookPreviewCoordinator.resignTextInputFocusIfNeeded()
                    if isRightMatchFocused {
                        QuickLookPreviewCoordinator.shared.presentQuickLook(
                            for: match,
                            anchorKey: "orig_cmp_match:\(match.id.uuidString)"
                        )
                    } else {
                        QuickLookPreviewCoordinator.shared.presentQuickLook(
                            for: wallpaper,
                            anchorKey: "orig_cmp_local:\(wallpaper.id.uuidString)"
                        )
                    }
                } label: {
                    Label("预览原图 (空格)", systemImage: "eye")
                        .font(.system(size: 11.5))
                }
                .controlSize(.small)
                .help("按空格键预览当前高亮侧原图，按 ← / → 在本地图与候选源原图之间一键秒切")

                Button("关闭") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(14)
            .background(AuraWallSurfaceColors.toolbarBackground)

            Divider()

            HStack(spacing: 14) {
                // 左栏：当前本地图片
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("当前本地图片")
                            .font(.system(size: 12, weight: .bold))
                        Spacer()
                        Text("\(wallpaper.formattedDimensions) · \(localQuality.encoding.badgeLabel) · \(wallpaper.formattedFileSize)")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }

                    GeometryReader { geo in
                        if zoomOption == .fit {
                            Color.clear
                                .frame(width: geo.size.width, height: geo.size.height)
                                .overlay {
                                    AsyncThumbnailView(
                                        fileURL: wallpaper.fileURL,
                                        fileHash: wallpaper.fileHash,
                                        primaryHex: wallpaper.primaryHex,
                                        tier: .preview,
                                        contentMode: .fit
                                    )
                                    .padding(8)
                                }
                        } else {
                            ScrollView([.horizontal, .vertical]) {
                                Color.clear
                                    .frame(
                                        width: geo.size.width * zoomOption.rawValue,
                                        height: geo.size.height * zoomOption.rawValue
                                    )
                                    .overlay {
                                        AsyncThumbnailView(
                                            fileURL: wallpaper.fileURL,
                                            fileHash: wallpaper.fileHash,
                                            primaryHex: wallpaper.primaryHex,
                                            tier: .preview,
                                            contentMode: .fit
                                        )
                                    }
                            }
                        }
                    }
                    .background {
                        if !isRightMatchFocused {
                            QuickLookSelectedCardAnchor(
                                anchorKey: "orig_cmp_local:\(wallpaper.id.uuidString)",
                                layout: zoomOption == .fit
                                    ? .aspectFit(horizontalInset: 8, verticalInset: 8, cornerRadius: 0)
                                    : .aspectFill(topCornerRadius: 10, bottomCornerRadius: 10)
                            )
                        }
                    }
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color.black.opacity(0.18)))
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(
                                !isRightMatchFocused ? Color.accentColor.opacity(0.88) : Color.primary.opacity(0.12),
                                lineWidth: !isRightMatchFocused ? 1.8 : 1.0
                            )
                    )
                    .contentShape(Rectangle())
                    .onTapGesture {
                        QuickLookPreviewCoordinator.resignTextInputFocusIfNeeded()
                        isRightMatchFocused = false
                    }
                    .onTapGesture(count: 2) {
                        QuickLookPreviewCoordinator.resignTextInputFocusIfNeeded()
                        isRightMatchFocused = false
                        QuickLookPreviewCoordinator.shared.presentQuickLook(
                            for: wallpaper,
                            anchorKey: "orig_cmp_local:\(wallpaper.id.uuidString)"
                        )
                    }
                }

                // 右栏：搜出的远端来源图
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(match.engineBadge)
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(Color.accentColor)
                        Spacer()
                        Text(match.formattedDimensions ?? "尺寸待定")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(isUpgrade ? .green : .secondary)
                    }

                    GeometryReader { geo in
                        if zoomOption == .fit {
                            Color.clear
                                .frame(width: geo.size.width, height: geo.size.height)
                                .overlay {
                                    RemoteMatchPreviewView(
                                        primaryURL: match.previewImageUrl ?? match.hdImageUrl,
                                        fallbackURL: match.fallbackPreviewUrl,
                                        referer: match.referer,
                                        maxPixel: 1600,
                                        contentMode: .fit
                                    )
                                    .padding(8)
                                }
                        } else {
                            ScrollView([.horizontal, .vertical]) {
                                Color.clear
                                    .frame(
                                        width: geo.size.width * zoomOption.rawValue,
                                        height: geo.size.height * zoomOption.rawValue
                                    )
                                    .overlay {
                                        RemoteMatchPreviewView(
                                            primaryURL: match.previewImageUrl ?? match.hdImageUrl,
                                            fallbackURL: match.fallbackPreviewUrl,
                                            referer: match.referer,
                                            maxPixel: 1600,
                                            contentMode: .fit
                                        )
                                    }
                            }
                        }
                    }
                    .background {
                        if isRightMatchFocused {
                            QuickLookSelectedCardAnchor(
                                anchorKey: "orig_cmp_match:\(match.id.uuidString)",
                                layout: zoomOption == .fit
                                    ? .aspectFit(horizontalInset: 8, verticalInset: 8, cornerRadius: 0)
                                    : .aspectFill(topCornerRadius: 10, bottomCornerRadius: 10)
                            )
                        }
                    }
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color.black.opacity(0.18)))
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(
                                isRightMatchFocused ? Color.accentColor.opacity(0.88) : Color.primary.opacity(0.12),
                                lineWidth: isRightMatchFocused ? 1.8 : 1.0
                            )
                    )
                    .contentShape(Rectangle())
                    .onTapGesture {
                        QuickLookPreviewCoordinator.resignTextInputFocusIfNeeded()
                        isRightMatchFocused = true
                    }
                    .onTapGesture(count: 2) {
                        QuickLookPreviewCoordinator.resignTextInputFocusIfNeeded()
                        isRightMatchFocused = true
                        QuickLookPreviewCoordinator.shared.presentQuickLook(
                            for: match,
                            anchorKey: "orig_cmp_match:\(match.id.uuidString)"
                        )
                    }
                }
            }
            .padding(16)

            Divider()

            HStack(spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: isUpgrade ? "sparkles" : "checkmark.circle.fill")
                        .foregroundStyle(isUpgrade ? .green : .secondary)
                    Text(assessment.reasonDetail)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(isUpgrade ? .green : .secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 8)

                if coordinator.canOpenAuthorWorks(for: match) {
                    Button {
                        coordinator.openAuthorWorksInBrowser(for: match)
                    } label: {
                        Label("作者主页", systemImage: "arrow.up.right.square")
                    }
                    .controlSize(.small)
                    .fixedSize()
                    .help(coordinator.authorWorksMenuTitle(for: match))
                }

                if coordinator.canUndoOriginalOverwrite(for: wallpaper.id) {
                    Button {
                        coordinator.undoOriginalOverwrite(forWallpaperId: wallpaper.id)
                    } label: {
                        Label("撤回上次覆盖", systemImage: "arrow.uturn.backward")
                    }
                    .controlSize(.small)
                    .tint(.orange)
                    .fixedSize()
                    .disabled(isUpgrading)
                }

                Button("仅采纳标题与标签") {
                    showAdoptConfirmation = true
                }
                .controlSize(.small)
                .fixedSize()

                if match.hasDownloadableOriginal {
                    if isUpgrade {
                        Button {
                            coordinator.downloadHDOriginalFromMatch(match, replaceItem: wallpaper)
                            dismiss()
                        } label: {
                            Label(
                                isUpgrading ? "正在覆盖..." : "下载并覆盖本地原图",
                                systemImage: "arrow.down.circle.fill"
                            )
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .fixedSize()
                        .disabled(isUpgrading)
                    } else {
                        Button {
                            coordinator.downloadHDOriginalFromMatch(match, replaceItem: wallpaper)
                            dismiss()
                        } label: {
                            Label(
                                isUpgrading ? "正在覆盖..." : "下载并覆盖本地原图",
                                systemImage: "arrow.down.circle"
                            )
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .fixedSize()
                        .disabled(isUpgrading)
                        .help(
                            shouldSkip
                                ? "即使系统判定规格无需升级，若放大对比发现细节或差分不同，仍可手动下载覆盖（自动无损备份当前原图，支持一键撤回）"
                                : "下载该候选源原图并原位覆盖本地图片（自动无损备份当前原图，支持一键撤回）"
                        )
                    }
                }
            }
            .padding(14)
            .background(AuraWallSurfaceColors.toolbarBackground)
        }
        .frame(width: 860, height: 560)
        .dismissSheetOnOutsideClick()
        .onAppear {
            let sid = compareQuickLookSessionId
            QuickLookPreviewCoordinator.shared.pushSheetPreviewSession(
                QuickLookPreviewCoordinator.SheetPreviewSession(
                    id: sid,
                    resolveSubject: {
                        if isRightMatchFocused {
                            return .originalSearchMatch(match, anchorKey: "orig_cmp_match:\(match.id.uuidString)")
                        } else {
                            return .localWallpaper(wallpaper, anchorKey: "orig_cmp_local:\(wallpaper.id.uuidString)")
                        }
                    },
                    navigateSelection: { direction in
                        // 左右并排双栏对比（1 行 2 列）：仅左右方向键在左/右栏间切换，上下方向键不误触发左右跳选
                        let curIdx = isRightMatchFocused ? 1 : 0
                        guard let nextIdx = QuickLookPreviewCoordinator.computeGridNavigationIndex(
                            currentIndex: curIdx,
                            itemCount: 2,
                            columns: 2,
                            direction: direction
                        ) else {
                            return false
                        }
                        isRightMatchFocused = (nextIdx == 1)
                        return true
                    }
                )
            )
        }
        .onDisappear {
            QuickLookPreviewCoordinator.shared.popSheetPreviewSession(id: compareQuickLookSessionId)
        }
        .onChange(of: isRightMatchFocused) { _, _ in
            QuickLookPreviewCoordinator.shared.syncWithCoordinatorState()
        }
        .alert("确认采纳该来源的命名与标签？", isPresented: $showAdoptConfirmation) {
            Button("确认采纳") {
                coordinator.adoptSearchMatchMetadata(match, for: wallpaper)
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将把《\(wallpaper.displayTitle)》的原始命名更新为「\(match.title)」，并合并 \(match.tags.count) 个原站标签（同时自动校准题材分类，保留手动与文件夹标签）。")
        }
    }
}
