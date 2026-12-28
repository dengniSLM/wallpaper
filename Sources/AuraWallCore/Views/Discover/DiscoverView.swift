import SwiftUI
import AppKit
import CoreImage

// MARK: - 灵感推荐工作台主视图（每日特辑 · 二次元同画风探索 · 零污染桌面试映 · 直存指定相册）

public struct DiscoverView: View {
    @Bindable var coordinator: AppCoordinator

    @State private var showingTasteDNAPopover: Bool = false
    @State private var showingSchedulePopover: Bool = false
    @State private var pendingAlbumSaveCandidate: RecommendationCandidate? = nil
    @State private var newAlbumNameForSave: String = ""
    @State private var coldStartSelectedStyles: Set<WallpaperStyleCategory> = [.anime, .nightSky]
    @State private var coldStartBrightness: BrightnessLevel = .dark

    public init(coordinator: AppCoordinator) {
        self.coordinator = coordinator
    }

    private var visibleCandidates: [RecommendationCandidate] {
        coordinator.activeDiscoverCandidates
    }

    private var hasConfiguredPixiv: Bool {
        !coordinator.parsedCredential(for: .pixiv).isEmpty
    }

    public var body: some View {
        VStack(spacing: 0) {
            topHeaderBar
            Divider().opacity(0.6)

            if let trial = coordinator.activeTrialSession {
                activeTrialControlBanner(session: trial)
                Divider().opacity(0.55)
            }

            mainCanvasContent
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(AuraWallSurfaceColors.canvasBackground)
        .onAppear {
            if coordinator.discoverTasteProfile == nil {
                coordinator.onEnterDiscoverSection()
            }
        }
        .sheet(item: $coordinator.inspectingDiscoverCandidate) { candidate in
            DiscoverCandidateDetailSheet(
                coordinator: coordinator,
                candidate: candidate,
                onRequestNewAlbumSave: { target in
                    coordinator.inspectingDiscoverCandidate = nil
                    newAlbumNameForSave = ""
                    pendingAlbumSaveCandidate = target
                }
            )
        }
        .sheet(item: $pendingAlbumSaveCandidate) { candidate in
            newAlbumAndSaveSheet(for: candidate)
        }
    }

    // MARK: - 1. 顶部控制栏与流式审美兴趣簇胶囊栏

    private var topHeaderBar: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                // 左侧模式分段切换器（锁定单行水平测量，严防最小窗口宽度下文字折行）
                HStack(spacing: 4) {
                    let modes: [DiscoverFeedMode] = coordinator.similarSeedDescriptor != nil
                        ? [.dailyDigest, .forYou, .similarSeed]
                        : [.dailyDigest, .forYou]

                    ForEach(modes) { mode in
                        let isSelected = (coordinator.discoverFeedMode == mode)
                        Button {
                            withAnimation(AuraWallAnimation.pillMicro) {
                                coordinator.selectDiscoverFeedMode(mode)
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: mode.iconName)
                                    .font(.system(size: 11, weight: .semibold))
                                Text(mode.displayName)
                                    .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 10.5)
                            .padding(.vertical, 5.5)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(isSelected ? Color.accentColor : Color.clear)
                            )
                            .foregroundStyle(isSelected ? .white : .primary)
                        }
                        .buttonStyle(.plain)
                        .fixedSize()
                    }
                }
                .padding(3)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.primary.opacity(0.055))
                )
                .fixedSize()

                if coordinator.discoverFeedMode == .dailyDigest,
                   coordinator.dailyDigestSnapshot != nil {
                    Text("今日 \(visibleCandidates.count) 张")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize()
                }

                Spacer(minLength: 6)

                // 右侧筛选与审美画像工具栏
                FilterPillButton(
                    title: "适配屏幕",
                    icon: "display",
                    isSelected: coordinator.discoverMatchScreenAspect
                ) {
                    withAnimation(AuraWallAnimation.pillMicro) {
                        coordinator.discoverMatchScreenAspect.toggle()
                    }
                }
                .help("开启后优先推荐符合当前显示器长宽比（如 16:9 横屏或 21:9 带鱼屏）的桌面壁纸")

                FilterPillButton(
                    title: "过滤 AI",
                    icon: "sparkles.rectangle.stack",
                    isSelected: coordinator.discoverFilterAI
                ) {
                    withAnimation(AuraWallAnimation.pillMicro) {
                        coordinator.discoverFilterAI.toggle()
                    }
                }
                .help("自动识别并过滤标记为 AI 量产的作品，优先呈现画师手绘佳作")

                popularityStrategyMenu

                Button {
                    showingSchedulePopover.toggle()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: coordinator.discoverAutoRefreshEnabled ? "clock.badge.checkmark" : "clock")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(coordinator.discoverAutoRefreshEnabled ? Color.accentColor : .secondary)
                        Text(coordinator.discoverAutoRefreshEnabled ? "每日 \(coordinator.formattedDiscoverAutoRefreshTime)" : "定时已关")
                            .font(.system(size: 11.5, weight: .medium, design: .rounded))
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 9.5)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(Color.primary.opacity(0.055)))
                    .overlay(Capsule().strokeBorder(Color.primary.opacity(0.1), lineWidth: 1))
                }
                .buttonStyle(.plain)
                .fixedSize()
                .popover(isPresented: $showingSchedulePopover, arrowEdge: .bottom) {
                    DiscoverSchedulePopoverView(coordinator: coordinator)
                }
                .help("配置每天几点在后台自动跑一批新推荐并预缓存缩略图")

                Button {
                    coordinator.rebuildDiscoverTasteProfile()
                    showingTasteDNAPopover.toggle()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "waveform.path.ecg")
                            .font(.system(size: 11, weight: .semibold))
                        Text("审美基因")
                            .font(.system(size: 12, weight: .medium))
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(Color.primary.opacity(0.055)))
                    .overlay(Capsule().strokeBorder(Color.primary.opacity(0.1), lineWidth: 1))
                }
                .buttonStyle(.plain)
                .fixedSize()
                .popover(isPresented: $showingTasteDNAPopover, arrowEdge: .bottom) {
                    TasteDNAPopoverView(coordinator: coordinator)
                }
                .help("查看本地图库提炼出的题材、画师、角色偏好权重并管理屏蔽词")

                Button {
                    coordinator.refreshCurrentDiscoverFeed(forceNextBatch: true)
                } label: {
                    HStack(spacing: 5) {
                        if coordinator.isDiscoverLoading {
                            ProgressView()
                                .controlSize(.small)
                                .scaleEffect(0.72)
                                .frame(width: 12, height: 12)
                        } else {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        Text("换一批")
                            .font(.system(size: 12, weight: .semibold))
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 10.5)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(Color.accentColor.opacity(0.15)))
                    .foregroundStyle(Color.accentColor)
                }
                .buttonStyle(.plain)
                .fixedSize()
                .disabled(coordinator.isDiscoverLoading)
            }

            // 第二行：单图种子溯源提示条 或 动态兴趣簇流式换行胶囊栏
            if coordinator.discoverFeedMode == .similarSeed,
               let seed = coordinator.similarSeedDescriptor {
                similarSeedContextBar(seed: seed)
            } else if let profile = coordinator.discoverTasteProfile, !profile.isColdStart {
                clusterFilterFlowRow(profile: profile)
            }

            // 温和的未配置 Pixiv 凭证提示胶囊（可一键关闭，绝不强制打扰）
            if !hasConfiguredPixiv,
               !coordinator.isDismissedPixivRecommendTip,
               (coordinator.discoverTasteProfile?.prefersAnimeFocus ?? true) {
                pixivAuthUnlockHintBar
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 11)
        .background(AuraWallSurfaceColors.toolbarBackground)
    }

    private func similarSeedContextBar(seed: SeedWallpaperDescriptor) -> some View {
        HStack(spacing: 8) {
            Circle()
                .fill(Color(hex: seed.primaryHex))
                .frame(width: 10, height: 10)
                .overlay(Circle().strokeBorder(Color.primary.opacity(0.2), lineWidth: 0.8))

            Text("正在以《\(seed.title)》为灵感锚点，探索同画风、同画师与相近元素的壁纸")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)

            Spacer()

            Button {
                withAnimation(AuraWallAnimation.pillMicro) {
                    coordinator.selectDiscoverFeedMode(.dailyDigest)
                }
            } label: {
                Label("返回每日特辑", systemImage: "chevron.left")
                    .font(.system(size: 11, weight: .medium))
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color.accentColor)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.accentColor.opacity(0.08))
        )
    }

    private func clusterFilterFlowRow(profile: UserTasteProfile) -> some View {
        FlowTagLayout(spacing: 6) {
            FilterPillButton(
                title: "全部灵感",
                icon: "sparkles",
                isSelected: coordinator.discoverFocusedClusterId == nil
            ) {
                selectClusterFilter(nil)
            }

            if !profile.seedAnchors.isEmpty {
                FilterPillButton(
                    title: "同画风协同",
                    icon: "point.3.connected.trianglepath.dotted",
                    isSelected: coordinator.discoverFocusedClusterId == "collab_style"
                ) {
                    selectClusterFilter("collab_style")
                }
            }

            if !profile.topArtists.isEmpty {
                FilterPillButton(
                    title: "喜爱画师",
                    icon: "paintbrush.pointed.fill",
                    isSelected: coordinator.discoverFocusedClusterId == "fav_artists"
                ) {
                    selectClusterFilter("fav_artists")
                }
            }

            ForEach(profile.clusters.prefix(5)) { cluster in
                FilterPillButton(
                    title: cluster.title,
                    icon: cluster.iconName,
                    isSelected: coordinator.discoverFocusedClusterId == cluster.id
                ) {
                    selectClusterFilter(cluster.id)
                }
            }
        }
    }

    private func selectClusterFilter(_ clusterId: String?) {
        withAnimation(AuraWallAnimation.pillMicro) {
            if coordinator.discoverFocusedClusterId == clusterId {
                coordinator.discoverFocusedClusterId = nil
            } else {
                coordinator.discoverFocusedClusterId = clusterId
            }
            if coordinator.discoverFeedMode == .forYou && !coordinator.isInMemoryOnly {
                coordinator.refreshCurrentDiscoverFeed(forceNextBatch: false)
            }
        }
    }

    private var popularityStrategyMenu: some View {
        Menu {
            Section("推荐热度与品质偏好") {
                ForEach(DiscoverPopularityStrategy.allCases) { strategy in
                    Button {
                        withAnimation(AuraWallAnimation.pillMicro) {
                            coordinator.discoverPopularityStrategy = strategy
                        }
                    } label: {
                        Label(
                            coordinator.discoverPopularityStrategy == strategy
                                ? "✓ \(strategy.displayName) — \(strategy.subtitle)"
                                : "\(strategy.displayName) — \(strategy.subtitle)",
                            systemImage: strategy.iconName
                        )
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: coordinator.discoverPopularityStrategy.iconName)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(coordinator.discoverPopularityStrategy == .hallOfFame ? Color.orange : Color.accentColor)
                Text(coordinator.discoverPopularityStrategy.displayName)
                    .font(.system(size: 11.5, weight: .medium))
                Image(systemName: "chevron.down")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 9.5)
            .padding(.vertical, 5)
            .background(Capsule().fill(Color.primary.opacity(0.055)))
            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.1), lineWidth: 1))
        }
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .fixedSize()
        .help("切换原站高收藏/高浏览筛选倾向：\(coordinator.discoverPopularityStrategy.subtitle)")
    }

    private var pixivAuthUnlockHintBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "paintbrush.pointed.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Color(hex: "#0096FA"))

            Text("提示：当前已启用 Pixiv 高收藏标签直搜；配置 Pixiv 登录 Cookie 后可进一步解锁无损原图直拉、单图协同推荐与喜爱画师新作直连")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)

            Spacer(minLength: 6)

            Button("去配置") {
                coordinator.openSettings(tab: .credentials)
            }
            .controlSize(.mini)
            .buttonStyle(.bordered)

            Button {
                withAnimation(AuraWallAnimation.pillMicro) {
                    coordinator.isDismissedPixivRecommendTip = true
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("关闭此提示")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5.5)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color(hex: "#0096FA").opacity(0.08))
        )
    }

    // MARK: - 2. 顶部零污染「桌面试映实时控制条」

    private func activeTrialControlBanner(session: DesktopTrialSession) -> some View {
        let candidate = session.candidate
        let isSaved = coordinator.existingLibraryWallpaperId(for: candidate) != nil
        let isSaving = coordinator.collectingCandidateKeys.contains(candidate.uniqueKey)

        return HStack(spacing: 12) {
            PulseDotView(color: .green)

            VStack(alignment: .leading, spacing: 1.5) {
                HStack(spacing: 6) {
                    Text("正在真机桌面试映：《\(candidate.title)》")
                        .font(.system(size: 12.5, weight: .semibold))
                        .lineLimit(1)
                    Text(candidate.formattedDimensions)
                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                Text("临时预览不占图库，满意可一键存入图册")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            // 存入图库 / 指定相册复合组
            HStack(spacing: 4) {
                Button {
                    coordinator.saveRecommendationCandidate(
                        candidate,
                        markFavorite: false,
                        applyToDesktop: true
                    )
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: isSaved ? "checkmark.circle.fill" : "arrow.down.circle.fill")
                            .font(.system(size: 11))
                        Text(isSaved ? "已正式入库" : (isSaving ? "下载原图中..." : "存入图库"))
                            .font(.system(size: 11.5, weight: .semibold))
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(isSaved ? Color.green : Color.accentColor)
                    )
                    .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
                .disabled(isSaving)

                albumDestinationMenu(for: candidate, applyToDesktop: true)
            }

            Button {
                withAnimation(AuraWallAnimation.pillMicro) {
                    coordinator.dislikeCurrentTrialAndSwitchNext()
                }
            } label: {
                Label("不合适换图", systemImage: "hand.thumbsdown")
                    .font(.system(size: 11.5, weight: .medium))
            }
            .controlSize(.small)
            .buttonStyle(.bordered)
            .help("标记当前试映壁纸为不喜欢（自动采集画风与影调负样本）并立即试映下一张")

            Button {
                coordinator.trialNextDiscoverCandidate()
            } label: {
                Label("下一张", systemImage: "arrow.right.circle")
                    .font(.system(size: 11.5, weight: .medium))
            }
            .controlSize(.small)
            .buttonStyle(.bordered)

            Button {
                coordinator.restoreDesktopFromTrial()
            } label: {
                Label("恢复桌面", systemImage: "arrow.uturn.backward")
                    .font(.system(size: 11.5, weight: .medium))
            }
            .controlSize(.small)
            .buttonStyle(.bordered)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 9)
        .background(Color.green.opacity(0.08))
    }

    // MARK: - 3. 主内容画布（冷启动引导 / 加载态 / 高刷推荐卡片网格）

    @ViewBuilder
    private var mainCanvasContent: some View {
        if let profile = coordinator.discoverTasteProfile,
           profile.isColdStart,
           visibleCandidates.isEmpty,
           !coordinator.isDiscoverLoading {
            coldStartOnboardingView
        } else if coordinator.isDiscoverLoading && visibleCandidates.isEmpty {
            VStack(spacing: 12) {
                ProgressView()
                    .controlSize(.regular)
                Text("正在结合你的本地标签、色彩基因与喜爱画师寻觅同画风壁纸...")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if visibleCandidates.isEmpty {
            emptyOrErrorView
        } else {
            ScrollView(.vertical) {
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 274, maximum: 380), spacing: 14)],
                    spacing: 14
                ) {
                    ForEach(visibleCandidates) { candidate in
                        DiscoverCandidateCardView(
                            coordinator: coordinator,
                            candidate: candidate,
                            onRequestNewAlbumSave: { target in
                                newAlbumNameForSave = ""
                                pendingAlbumSaveCandidate = target
                            }
                        )
                    }
                }
                .padding(18)
            }
        }
    }

    private var coldStartOnboardingView: some View {
        VStack(spacing: 18) {
            AuraWallLogoView(size: 54)

            VStack(spacing: 6) {
                Text("定制你的第一份桌面灵感特辑")
                    .font(.system(size: 18, weight: .bold))
                Text("本地图库壁纸较少，先点选几个你偏爱的视觉流派，导入或收藏壁纸后将自动进化为专属同画风推荐。")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 520)
            }

            VStack(alignment: .leading, spacing: 12) {
                Text("1. 选择感兴趣的壁纸题材（可多选）")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)

                FlowTagLayout(spacing: 8) {
                    ForEach(WallpaperStyleCategory.allCases.filter { $0 != .other }) { style in
                        let selected = coldStartSelectedStyles.contains(style)
                        FilterPillButton(
                            title: style.rawValue,
                            icon: style.iconName,
                            isSelected: selected
                        ) {
                            if selected && coldStartSelectedStyles.count > 1 {
                                coldStartSelectedStyles.remove(style)
                            } else {
                                coldStartSelectedStyles.insert(style)
                            }
                        }
                    }
                }

                Divider().opacity(0.5)

                HStack {
                    Text("2. 偏好的画面明暗氛围")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    ForEach(BrightnessLevel.allCases) { level in
                        FilterPillButton(
                            title: level.displayName,
                            icon: level.iconName,
                            isSelected: coldStartBrightness == level
                        ) {
                            coldStartBrightness = level
                        }
                    }
                }
            }
            .padding(18)
            .frame(maxWidth: 520)
            .glassCard(cornerRadius: 14)

            Button {
                coordinator.applyColdStartPreferences(
                    styles: coldStartSelectedStyles,
                    brightness: coldStartBrightness
                )
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 13, weight: .semibold))
                    Text("立即生成今日灵感推荐")
                        .font(.system(size: 13.5, weight: .semibold))
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 9)
                .background(
                    Capsule().fill(Color.accentColor)
                )
                .foregroundStyle(.white)
            }
            .buttonStyle(PressablePillButtonStyle())
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyOrErrorView: some View {
        VStack(spacing: 12) {
            Image(systemName: "sparkles.rectangle.stack")
                .font(.system(size: 30, weight: .light))
                .foregroundStyle(.tertiary)

            Text(coordinator.discoverErrorMessage ?? "当前兴趣分组下暂无更多未入库的新壁纸")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 460)

            HStack(spacing: 10) {
                if coordinator.discoverFocusedClusterId != nil {
                    Button("查看全部灵感分组") {
                        coordinator.discoverFocusedClusterId = nil
                    }
                    .buttonStyle(.bordered)
                }
                if coordinator.discoverMatchScreenAspect {
                    Button("放宽屏幕比例限制") {
                        coordinator.discoverMatchScreenAspect = false
                    }
                    .buttonStyle(.bordered)
                }
                Button {
                    coordinator.refreshCurrentDiscoverFeed(forceNextBatch: false)
                } label: {
                    Label("重新获取推荐", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - 存入指定相册复用菜单与新建相册弹窗（Menu 显式附加 .fixedSize() 严防拉伸）

    @ViewBuilder
    private func albumDestinationMenu(for candidate: RecommendationCandidate, applyToDesktop: Bool) -> some View {
        Menu {
            Button {
                coordinator.saveRecommendationCandidate(
                    candidate,
                    markFavorite: true,
                    applyToDesktop: applyToDesktop
                )
            } label: {
                Label("入库并加入「我的收藏」", systemImage: "heart.fill")
            }

            if !applyToDesktop {
                Button {
                    coordinator.saveRecommendationCandidate(
                        candidate,
                        markFavorite: false,
                        applyToDesktop: true
                    )
                } label: {
                    Label("入库并立即设为桌面壁纸", systemImage: "desktopcomputer")
                }
            }

            Divider()

            if !coordinator.albums.isEmpty {
                let savedId = coordinator.existingLibraryWallpaperId(for: candidate)
                Section("直接存入我的相册") {
                    ForEach(coordinator.albums, id: \.id) { album in
                        let inThisAlbum = savedId.map { album.wallpaperIds.contains($0) } ?? false
                        Button {
                            coordinator.saveRecommendationCandidate(
                                candidate,
                                targetAlbum: album,
                                markFavorite: false,
                                applyToDesktop: applyToDesktop
                            )
                        } label: {
                            Label(
                                inThisAlbum ? "\(album.name)（已在相册）" : album.name,
                                systemImage: inThisAlbum ? "checkmark.circle.fill" : album.iconName
                            )
                        }
                    }
                }
            }

            Button {
                newAlbumNameForSave = ""
                pendingAlbumSaveCandidate = candidate
            } label: {
                Label("新建相册并存入...", systemImage: "plus.rectangle.on.folder")
            }
        } label: {
            Image(systemName: "folder.badge.plus")
                .font(.system(size: 11, weight: .semibold))
        }
        .controlSize(.small)
        .fixedSize()
        .help("选择将此壁纸直接下载存入指定的「我的相册」或加入收藏")
    }

    private func newAlbumAndSaveSheet(for candidate: RecommendationCandidate) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("新建相册并存入《\(candidate.title)》")
                .font(.system(size: 14.5, weight: .bold))
                .lineLimit(1)

            TextField("输入新相册名称，例如：同画风插画精选 / 芙莉莲", text: $newAlbumNameForSave)
                .textFieldStyle(.roundedBorder)
                .onSubmit {
                    let trimmed = newAlbumNameForSave.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return }
                    coordinator.createAlbumAndSaveCandidate(candidate, albumName: trimmed)
                    pendingAlbumSaveCandidate = nil
                }

            HStack {
                Spacer()
                Button("取消") {
                    pendingAlbumSaveCandidate = nil
                }
                Button("创建并下载存入") {
                    coordinator.createAlbumAndSaveCandidate(candidate, albumName: newAlbumNameForSave)
                    pendingAlbumSaveCandidate = nil
                }
                .buttonStyle(.borderedProminent)
                .disabled(newAlbumNameForSave.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 380)
        .dismissSheetOnOutsideClick {
            pendingAlbumSaveCandidate = nil
        }
    }
}

// MARK: - 单张灵感推荐高刷卡片（严格防溢出容器 + 可解释推荐理由 + 试映/直存图册/负反馈）

private struct DiscoverCandidateCardView: View {
    @Bindable var coordinator: AppCoordinator
    let candidate: RecommendationCandidate
    let onRequestNewAlbumSave: (RecommendationCandidate) -> Void

    @State private var isHovering: Bool = false

    private var savedWallpaperId: UUID? {
        coordinator.existingLibraryWallpaperId(for: candidate)
    }

    private var savedAlbumNames: [String] {
        guard let wpId = savedWallpaperId else { return [] }
        return coordinator.containingAlbumNames(for: wpId)
    }

    private var savedTooltipText: String {
        if savedAlbumNames.isEmpty {
            return "已在本地图库中，点击前往画廊定位查看"
        }
        return "已在本地图库（已归入相册：\(savedAlbumNames.joined(separator: "、"))），点击前往画廊定位查看"
    }

    private var isCollecting: Bool {
        coordinator.collectingCandidateKeys.contains(candidate.uniqueKey)
    }

    private var isCurrentlyTrialing: Bool {
        coordinator.activeTrialSession?.candidate.uniqueKey == candidate.uniqueKey
    }

    private var isPreparingTrial: Bool {
        coordinator.isPreparingTrialKey == candidate.uniqueKey
    }

    private var isSoftDisliked: Bool {
        coordinator.isCandidateSoftDisliked(candidate)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // 1. 严格锁定边界的远程硬件降采样预览框（标记不喜欢时原位叠加局部缩略图高斯模糊暗化蒙版，防手抖可一键点回恢复）
            Color.clear
                .frame(height: 172)
                .overlay {
                    RemoteDiscoverThumbnailView(
                        primaryURL: candidate.previewImageUrl,
                        fallbackURL: candidate.fallbackPreviewUrl,
                        referer: candidate.refererUrl,
                        primaryHex: candidate.primaryHexHint,
                        maxPixel: 720,
                        isFrostedBlur: isSoftDisliked,
                        contentMode: .fill
                    )
                }
                .clipped()
                .overlay {
                    if isSoftDisliked {
                        ZStack {
                            Color.black.opacity(0.46)

                            VStack(spacing: 7) {
                                HStack(spacing: 5) {
                                    Image(systemName: "hand.thumbsdown.fill")
                                        .font(.system(size: 11, weight: .semibold))
                                    Text("已标记不喜欢")
                                        .font(.system(size: 12, weight: .bold))
                                }
                                .foregroundStyle(.white)

                                Text("后续将自动减少相似画风与方向")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.white.opacity(0.82))

                                HStack(spacing: 4) {
                                    Image(systemName: "arrow.uturn.backward")
                                        .font(.system(size: 9.5, weight: .bold))
                                    Text("点击恢复")
                                        .font(.system(size: 10.5, weight: .semibold))
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(Capsule().fill(Color.white.opacity(0.22)))
                                .overlay(Capsule().strokeBorder(Color.white.opacity(0.35), lineWidth: 0.8))
                                .foregroundStyle(.white)
                                .padding(.top, 2)
                            }
                            .padding(.horizontal, 12)
                        }
                        .contentShape(Rectangle())
                        .onTapGesture {
                            withAnimation(AuraWallAnimation.pillMicro) {
                                coordinator.toggleSoftDislikeCandidate(candidate)
                            }
                        }
                        .transition(.opacity)
                    }
                }
                .overlay(alignment: .topLeading) {
                    if !isSoftDisliked {
                        HStack(spacing: 5) {
                            if savedWallpaperId != nil {
                                HStack(spacing: 3.5) {
                                    Image(systemName: "checkmark.circle.fill")
                                        .font(.system(size: 9.5, weight: .bold))
                                    Text("已入库")
                                        .font(.system(size: 10, weight: .bold))
                                }
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(
                                    Capsule()
                                        .fill(Color(red: 0.10, green: 0.65, blue: 0.33).opacity(0.94))
                                )
                                .foregroundStyle(.white)
                                .shadow(color: .black.opacity(0.22), radius: 3, y: 1)
                            }

                            if isCurrentlyTrialing {
                                HStack(spacing: 4) {
                                    Circle().fill(.green).frame(width: 6, height: 6)
                                    Text("桌面试映中")
                                        .font(.system(size: 10, weight: .bold))
                                }
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(Capsule().fill(.black.opacity(0.68)))
                                .foregroundStyle(.white)
                            } else {
                                Text(candidate.siteBadge)
                                    .font(.system(size: 10, weight: .semibold))
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3)
                                    .background(Capsule().fill(.black.opacity(0.58)))
                                    .foregroundStyle(.white)
                            }

                            if !(isCurrentlyTrialing && savedWallpaperId != nil) {
                                Text(candidate.resolutionTier.rawValue)
                                    .font(.system(size: 9.5, weight: .bold, design: .rounded))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2.5)
                                    .background(Capsule().fill(.black.opacity(0.48)))
                                    .foregroundStyle(.white.opacity(0.92))
                            }
                        }
                        .padding(8)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    // 右上角保留进阶更多菜单（显式附加 .fixedSize()）
                    Menu {
                        Button {
                            withAnimation(AuraWallAnimation.pillMicro) {
                                coordinator.toggleSoftDislikeCandidate(candidate)
                            }
                        } label: {
                            Label(
                                isSoftDisliked ? "取消「不喜欢」标记" : "标记为不喜欢（自动调优画风方向）",
                                systemImage: isSoftDisliked ? "arrow.uturn.backward" : "hand.thumbsdown"
                            )
                        }

                        Button {
                            withAnimation(AuraWallAnimation.pillMicro) {
                                coordinator.dismissRecommendationCandidate(candidate)
                            }
                        } label: {
                            Label("仅隐藏此单图（不影响审美偏好）", systemImage: "eye.slash")
                        }

                        let actionableTags = candidate.meaningfulDislikeMenuTags(maxCount: 3)
                        if !actionableTags.isEmpty {
                            Divider()
                            ForEach(actionableTags, id: \.self) { tag in
                                Button {
                                    withAnimation(AuraWallAnimation.pillMicro) {
                                        coordinator.dislikeRecommendationTag(tag, from: candidate)
                                    }
                                } label: {
                                    Label("减少「#\(tag)」相关推荐", systemImage: "tag.slash")
                                }
                            }
                        }

                        if let author = candidate.authorName, !author.isEmpty {
                            Divider()
                            Button(role: .destructive) {
                                withAnimation(AuraWallAnimation.pillMicro) {
                                    coordinator.blockRecommendationArtist(from: candidate)
                                }
                            } label: {
                                Label("永久屏蔽画师「\(author)」", systemImage: "person.crop.circle.badge.xmark")
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 22, height: 22)
                    }
                    .menuIndicator(.hidden)
                    .buttonStyle(.plain)
                    .fixedSize()
                    .background(Circle().fill(.black.opacity(isHovering ? 0.68 : 0.45)))
                    .padding(8)
                    .help("更多反馈与画师屏蔽选项")
                }
                .contentShape(Rectangle())
                .onTapGesture(count: 2) {
                    if !isSoftDisliked {
                        coordinator.inspectingDiscoverCandidate = candidate
                    }
                }
                .help(isSoftDisliked ? "单击可取消「不喜欢」并恢复原图" : "双击可查看高清预览大图、完整标签与原站出处")

            // 2. 卡片底部信息与操作底座
            VStack(alignment: .leading, spacing: 8) {
                // 可解释推荐理由徽章 + 右侧原站高收藏/高浏览热度简标
                HStack(spacing: 6) {
                    HStack(spacing: 4.5) {
                        Image(systemName: candidate.reason.iconName)
                            .font(.system(size: 10, weight: .semibold))
                        Text(candidate.reason.badgeText)
                            .font(.system(size: 10.5, weight: .semibold))
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 7.5)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color.accentColor.opacity(0.12)))
                    .foregroundStyle(Color.accentColor)
                    .help(candidate.reason.detailText)

                    Spacer(minLength: 4)

                    if let popLabel = candidate.compactPopularityLabel {
                        Text(popLabel)
                            .font(.system(size: 10, weight: .semibold, design: .rounded))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background(Capsule().fill(Color.orange.opacity(0.13)))
                            .foregroundStyle(Color.orange)
                            .help(candidate.detailedPopularityLabel ?? popLabel)
                    }
                }

                // 作品标题与画师/尺寸副标题
                VStack(alignment: .leading, spacing: 2.5) {
                    Text(candidate.title)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    HStack(spacing: 5) {
                        if let author = candidate.authorName, !author.isEmpty {
                            Text("@\(author)")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            Text("·")
                                .font(.system(size: 11))
                                .foregroundStyle(.tertiary)
                        }
                        Text("\(candidate.formattedDimensions) · \(candidate.aspectCategory.shortLabel)")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                // 底部快捷动作栏：左侧「桌面试映」 + 右侧「👎 不喜欢切换 + 入库 | ▾ 直存相册」
                HStack(spacing: 6) {
                    Button {
                        if isCurrentlyTrialing {
                            coordinator.restoreDesktopFromTrial()
                        } else {
                            coordinator.startDesktopTrial(for: candidate)
                        }
                    } label: {
                        HStack(spacing: 4) {
                            if isPreparingTrial {
                                ProgressView()
                                    .controlSize(.mini)
                                    .scaleEffect(0.75)
                            } else {
                                Image(systemName: isCurrentlyTrialing ? "arrow.uturn.backward" : "desktopcomputer")
                                    .font(.system(size: 10.5, weight: .medium))
                            }
                            Text(isCurrentlyTrialing ? "退出试映" : "桌面试映")
                                .font(.system(size: 11, weight: .medium))
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(isCurrentlyTrialing ? Color.orange.opacity(0.16) : Color.primary.opacity(0.055))
                        )
                        .foregroundStyle(isCurrentlyTrialing ? Color.orange : Color.primary)
                    }
                    .buttonStyle(.plain)
                    .disabled(isPreparingTrial || isSoftDisliked)
                    .opacity(isSoftDisliked ? 0.45 : 1.0)
                    .help("不污染本地图库，先临时铺上桌面预览真实视觉效果")

                    Spacer(minLength: 4)

                    // 一键「👎 不喜欢 / 点回恢复」开关按钮
                    Button {
                        withAnimation(AuraWallAnimation.pillMicro) {
                            coordinator.toggleSoftDislikeCandidate(candidate)
                        }
                    } label: {
                        HStack(spacing: 3.5) {
                            Image(systemName: isSoftDisliked ? "hand.thumbsdown.fill" : "hand.thumbsdown")
                                .font(.system(size: 10.5, weight: .semibold))
                            if isSoftDisliked {
                                Text("恢复")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .lineLimit(1)
                            }
                        }
                        .padding(.horizontal, isSoftDisliked ? 8 : 7.5)
                        .frame(height: 24)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(isSoftDisliked ? Color.orange.opacity(0.18) : Color.primary.opacity(0.055))
                        )
                        .foregroundStyle(isSoftDisliked ? Color.orange : Color.secondary)
                    }
                    .buttonStyle(.plain)
                    .help(isSoftDisliked ? "点击恢复此推荐卡片并撤销刚记录的负向权重" : "不喜欢此画风或内容（原位添加模糊蒙版，自动调优后续推荐方向，可随时点回）")

                    // 主归档按钮 + 指定相册下拉菜单
                    HStack(spacing: 3) {
                        if let wpId = savedWallpaperId {
                            Button {
                                coordinator.selectedWallpaperId = wpId
                                coordinator.selectedSection = .allWallpapers
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: "checkmark.circle.fill")
                                        .font(.system(size: 11))
                                    Text("已入库")
                                        .font(.system(size: 11, weight: .semibold))
                                        .lineLimit(1)
                                }
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5)
                                .background(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .fill(Color.green.opacity(0.17))
                                )
                                .foregroundStyle(Color(red: 0.08, green: 0.60, blue: 0.30))
                            }
                            .buttonStyle(.plain)
                            .help(savedTooltipText)
                        } else {
                            Button {
                                coordinator.saveRecommendationCandidate(candidate)
                            } label: {
                                HStack(spacing: 4) {
                                    if isCollecting {
                                        ProgressView()
                                            .controlSize(.mini)
                                            .scaleEffect(0.75)
                                    } else {
                                        Image(systemName: "arrow.down.circle.fill")
                                            .font(.system(size: 11))
                                    }
                                    Text(isCollecting ? "入库中" : "入库")
                                        .font(.system(size: 11, weight: .semibold))
                                        .lineLimit(1)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .fill(Color.accentColor)
                                )
                                .foregroundStyle(.white)
                            }
                            .buttonStyle(.plain)
                            .disabled(isCollecting)
                            .help("下载无损原图存入本地托管图库")
                        }

                        Menu {
                            if let wpId = savedWallpaperId {
                                Button {
                                    coordinator.selectedWallpaperId = wpId
                                    coordinator.selectedSection = .allWallpapers
                                } label: {
                                    Label("在图库中定位查看", systemImage: "photo.on.rectangle.angled")
                                }
                                Divider()
                            }

                            Button {
                                coordinator.saveRecommendationCandidate(candidate, markFavorite: true)
                            } label: {
                                Label(
                                    savedWallpaperId != nil ? "点亮「我的收藏」" : "入库并点亮「我的收藏」",
                                    systemImage: "heart.fill"
                                )
                            }

                            Button {
                                coordinator.saveRecommendationCandidate(candidate, applyToDesktop: true)
                            } label: {
                                Label(
                                    savedWallpaperId != nil ? "立即设为桌面壁纸" : "入库并立即设为桌面壁纸",
                                    systemImage: "desktopcomputer"
                                )
                            }

                            Divider()

                            if !coordinator.albums.isEmpty {
                                Section("直接存入我的相册") {
                                    ForEach(coordinator.albums, id: \.id) { album in
                                        let inThisAlbum = savedWallpaperId.map { album.wallpaperIds.contains($0) } ?? false
                                        Button {
                                            coordinator.saveRecommendationCandidate(candidate, targetAlbum: album)
                                        } label: {
                                            Label(
                                                inThisAlbum ? "\(album.name)（已在相册）" : album.name,
                                                systemImage: inThisAlbum ? "checkmark.circle.fill" : album.iconName
                                            )
                                        }
                                    }
                                }
                            }

                            Button {
                                onRequestNewAlbumSave(candidate)
                            } label: {
                                Label("新建相册并存入...", systemImage: "plus.rectangle.on.folder")
                            }

                            Divider()

                            Button {
                                coordinator.inspectingDiscoverCandidate = candidate
                            } label: {
                                Label("查看高清预览与完整标签...", systemImage: "magnifyingglass")
                            }

                            if let pageURL = URL(string: candidate.sourcePageUrl) {
                                Button {
                                    NSWorkspace.shared.open(pageURL)
                                } label: {
                                    Label("在浏览器打开原站页面", systemImage: "safari")
                                }
                            }
                        } label: {
                            Image(systemName: "chevron.down")
                                .font(.system(size: 9.5, weight: .bold))
                                .foregroundStyle(Color.accentColor)
                                .frame(width: 24, height: 24)
                        }
                        .menuIndicator(.hidden)
                        .buttonStyle(.plain)
                        .fixedSize()
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(Color.accentColor.opacity(0.14))
                        )
                        .help("选择直接存入指定的「我的相册」或加入收藏")
                    }
                }
                .padding(.top, 2)
            }
            .padding(11)
        }
        .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
        .glassCard(cornerRadius: 13, isHighlighted: isCurrentlyTrialing)
        .overlay {
            if savedWallpaperId != nil && !isCurrentlyTrialing && !isSoftDisliked {
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .strokeBorder(Color.green.opacity(0.45), lineWidth: 1.25)
                    .allowsHitTesting(false)
            }
        }
        .onHover { isHovering = $0 }
    }
}

// MARK: - 远程防盗链缩略图异步硬件降采样组件（一级 NSCache 零闪烁直出 + CoreImage 预光栅化柔焦高斯毛玻璃缓存）

public struct RemoteDiscoverThumbnailView: View {
    private nonisolated(unsafe) static let frostedBlurCache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 96
        return cache
    }()
    private static let sharedCIContext = CIContext(options: [.useSoftwareRenderer: false])

    public let primaryURL: String
    public let fallbackURL: String?
    public let referer: String?
    public let primaryHex: String
    public var maxPixel: Int = 720
    public var isFrostedBlur: Bool = false
    public var contentMode: ContentMode = .fill

    @State private var loadedKey: String = ""
    @State private var loadedImage: NSImage? = nil

    public init(
        primaryURL: String,
        fallbackURL: String? = nil,
        referer: String? = nil,
        primaryHex: String = "#273147",
        maxPixel: Int = 720,
        isFrostedBlur: Bool = false,
        contentMode: ContentMode = .fill
    ) {
        self.primaryURL = primaryURL
        self.fallbackURL = fallbackURL
        self.referer = referer
        self.primaryHex = primaryHex
        self.maxPixel = maxPixel
        self.isFrostedBlur = isFrostedBlur
        self.contentMode = contentMode
    }

    public var body: some View {
        let taskKey = "\(maxPixel)_\(primaryURL)"
        let stateHit = (loadedKey == taskKey) ? loadedImage : nil
        let baseImg = stateHit ?? ThumbnailCache.shared.cachedRemotePreview(url: primaryURL, maxPixel: maxPixel)
        let displayImg = baseImg.map { isFrostedBlur ? Self.frostedImage(from: $0, cacheKey: taskKey) : $0 }

        Group {
            if let img = displayImg {
                Image(nsImage: img)
                    .resizable()
                    .interpolation(maxPixel <= 800 ? .medium : .high)
                    .aspectRatio(contentMode: contentMode)
                    .background(Color(hex: primaryHex).opacity(0.24))
            } else {
                ZStack {
                    LinearGradient(
                        colors: [
                            Color(hex: primaryHex).opacity(0.62),
                            Color(hex: primaryHex).opacity(0.25)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    Image(systemName: "sparkles")
                        .font(.system(size: 18, weight: .light))
                        .foregroundStyle(.white.opacity(0.38))
                }
            }
        }
        .task(id: taskKey) {
            if ThumbnailCache.shared.cachedRemotePreview(url: primaryURL, maxPixel: maxPixel) != nil {
                return
            }
            let fetched = await ThumbnailCache.shared.remotePreviewImage(
                primaryURL: primaryURL,
                fallbackURL: fallbackURL,
                referer: referer,
                maxPixel: maxPixel
            )
            if !Task.isCancelled, let fetched {
                loadedKey = taskKey
                loadedImage = fetched
            }
        }
    }

    /// 采用 CIAffineClamp 边缘延展 + CIGaussianBlur 生成零黑边预光栅化高斯柔焦图像（滚动期间零实时 Shader 开销）
    private static func frostedImage(from source: NSImage, cacheKey: String) -> NSImage {
        let nsKey = "frosted_\(cacheKey)" as NSString
        if let cached = frostedBlurCache.object(forKey: nsKey) {
            return cached
        }
        guard let cgImg = source.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return source
        }
        let extent = CGRect(x: 0, y: 0, width: cgImg.width, height: cgImg.height)
        let ciInput = CIImage(cgImage: cgImg)
        let blurredCI = ciInput
            .clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: 16.0])
            .cropped(to: extent)

        guard let outCG = sharedCIContext.createCGImage(blurredCI, from: extent) else {
            return source
        }
        let outImg = NSImage(cgImage: outCG, size: source.size)
        frostedBlurCache.setObject(outImg, forKey: nsKey)
        return outImg
    }
}

// MARK: - 「我的审美基因（Taste DNA）」可视化洞察与负反馈管理面板

private struct TasteDNAPopoverView: View {
    @Bindable var coordinator: AppCoordinator

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Label("端侧审美基因画像", systemImage: "waveform.path.ecg")
                        .font(.system(size: 13.5, weight: .bold))
                    Spacer()
                    Text("100% 本地计算")
                        .font(.system(size: 10, weight: .semibold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.green.opacity(0.14)))
                        .foregroundStyle(.green)
                }

                if let profile = coordinator.discoverTasteProfile, profile.totalLibraryCount > 0 {
                    Text("已从本地 \(profile.totalLibraryCount) 张壁纸（含 \(profile.favoriteCount) 张红心收藏）自动提炼偏好权重：")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)

                    // 1. 主导题材比例条
                    VStack(alignment: .leading, spacing: 6) {
                        Text("偏好题材构成")
                            .font(.system(size: 11.5, weight: .semibold))
                        ForEach(profile.styleShares.prefix(4)) { item in
                            HStack(spacing: 8) {
                                Image(systemName: item.style.iconName)
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 14)
                                Text(item.style.rawValue)
                                    .font(.system(size: 11))
                                    .frame(width: 62, alignment: .leading)
                                GeometryReader { geo in
                                    ZStack(alignment: .leading) {
                                        Capsule().fill(Color.primary.opacity(0.07))
                                        Capsule()
                                            .fill(Color.accentColor)
                                            .frame(width: max(6, geo.size.width * item.share))
                                    }
                                }
                                .frame(height: 6)
                                Text("\(Int(round(item.share * 100)))%")
                                    .font(.system(size: 10.5, weight: .medium, design: .rounded))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 32, alignment: .trailing)
                            }
                        }
                    }

                    // 2. 挚爱画师与高频角色/标签
                    if !profile.topArtists.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("喜爱画师锚点")
                                .font(.system(size: 11.5, weight: .semibold))
                            FlowTagLayout(spacing: 5) {
                                ForEach(profile.topArtists.prefix(6)) { artist in
                                    Text("@\(artist.authorName) (\(artist.wallpaperCount))")
                                        .font(.system(size: 10.5, weight: .medium))
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 3)
                                        .background(Capsule().fill(Color.accentColor.opacity(0.12)))
                                        .foregroundStyle(Color.accentColor)
                                }
                            }
                        }
                    }

                    let combinedTags = Array((profile.topCharactersAndIPs.prefix(4) + profile.topAestheticTags.prefix(6)).prefix(8))
                    if !combinedTags.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("高权重角色与视觉标签")
                                .font(.system(size: 11.5, weight: .semibold))
                            FlowTagLayout(spacing: 5) {
                                ForEach(combinedTags) { tag in
                                    Text("#\(tag.displayName)")
                                        .font(.system(size: 10.5))
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 3)
                                        .background(Capsule().fill(Color.primary.opacity(0.06)))
                                }
                            }
                        }
                    }
                } else {
                    Text("当前本地图库壁纸较少，收藏或导入心仪壁纸后将在此实时呈现你的专属审美基因。")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }

                // 3. 画风与搜索方向负反馈自学习状态摘要 + 已屏蔽项恢复管理
                let hasSoftLearning = coordinator.recommendationFeedback.hasActiveSoftDislikeLearning
                let steeredList: [SoftDislikeConceptEntry] = {
                    guard let profile = coordinator.discoverTasteProfile else { return [] }
                    return DislikeSteeringEngine.activeSteeredConcepts(
                        profile: profile,
                        feedback: coordinator.recommendationFeedback
                    )
                    .prefix(6)
                    .map(\.entry)
                }()
                let disliked = Array(coordinator.recommendationFeedback.dislikedTags).sorted()
                let blocked = Array(coordinator.recommendationFeedback.blockedArtists).sorted()

                if hasSoftLearning || !disliked.isEmpty || !blocked.isEmpty {
                    Divider()
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("画风与搜索方向动态调优")
                                .font(.system(size: 11.5, weight: .semibold))
                            Spacer()
                            if hasSoftLearning {
                                Button("重置学习记忆") {
                                    coordinator.resetDiscoverSoftDislikeLearning()
                                }
                                .controlSize(.mini)
                                .buttonStyle(.bordered)
                            }
                        }

                        if hasSoftLearning {
                            let protoCount = coordinator.recommendationFeedback.negativeVisualPrototypes.count
                            let seedTunedCount = coordinator.recommendationFeedback.seedBanditStats.values.filter { $0.betaDislike > 0 }.count
                            Text("已融合 \(protoCount) 组视觉画风排斥特征与 \(seedTunedCount) 项协同种子信誉调优，自动在后台引导后续搜索方向（21 天自然衰减自愈）。")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        if !steeredList.isEmpty || !disliked.isEmpty || !blocked.isEmpty {
                            FlowTagLayout(spacing: 5) {
                                ForEach(steeredList) { entry in
                                    Button {
                                        coordinator.removeSoftDislikedConcept(entry.conceptKey)
                                    } label: {
                                        HStack(spacing: 3) {
                                            Text("绕行:\(entry.displayName)")
                                            Image(systemName: "arrow.uturn.backward")
                                        }
                                        .font(.system(size: 10))
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 3)
                                        .background(Capsule().fill(Color.orange.opacity(0.14)))
                                        .foregroundStyle(.orange)
                                    }
                                    .buttonStyle(.plain)
                                    .help("点击可移除对该方向的主动搜索绕行")
                                }

                                ForEach(disliked, id: \.self) { tag in
                                    Button {
                                        coordinator.removeDislikedRecommendationTag(tag)
                                    } label: {
                                        HStack(spacing: 3) {
                                            Text("#\(tag)")
                                            Image(systemName: "arrow.uturn.backward")
                                        }
                                        .font(.system(size: 10))
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 3)
                                        .background(Capsule().fill(Color.orange.opacity(0.14)))
                                        .foregroundStyle(.orange)
                                    }
                                    .buttonStyle(.plain)
                                }

                                ForEach(blocked, id: \.self) { artist in
                                    Button {
                                        coordinator.unblockRecommendationArtist(artist)
                                    } label: {
                                        HStack(spacing: 3) {
                                            Text("画师:\(artist)")
                                            Image(systemName: "arrow.uturn.backward")
                                        }
                                        .font(.system(size: 10))
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 3)
                                        .background(Capsule().fill(Color.red.opacity(0.13)))
                                        .foregroundStyle(.red)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }
            }
            .padding(16)
        }
        .frame(width: 356)
        .frame(maxHeight: 440)
    }
}

// MARK: - 推荐候选高清大图速览弹窗

private struct DiscoverCandidateDetailSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var coordinator: AppCoordinator
    let candidate: RecommendationCandidate
    let onRequestNewAlbumSave: (RecommendationCandidate) -> Void

    private var savedWallpaperId: UUID? {
        coordinator.existingLibraryWallpaperId(for: candidate)
    }

    private var savedAlbumNames: [String] {
        guard let wpId = savedWallpaperId else { return [] }
        return coordinator.containingAlbumNames(for: wpId)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text(candidate.title)
                            .font(.system(size: 15, weight: .bold))
                            .lineLimit(1)

                        if savedWallpaperId != nil {
                            HStack(spacing: 4) {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.system(size: 10.5, weight: .bold))
                                Text(
                                    savedAlbumNames.isEmpty
                                        ? "已在本地图库"
                                        : "已入库 · \(savedAlbumNames.prefix(2).joined(separator: " / "))"
                                )
                                .font(.system(size: 11, weight: .semibold))
                                .lineLimit(1)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2.5)
                            .background(Capsule().fill(Color.green.opacity(0.16)))
                            .foregroundStyle(Color(red: 0.08, green: 0.60, blue: 0.30))
                        }
                    }
                    HStack(spacing: 8) {
                        Text("\(candidate.siteBadge) · \(candidate.formattedDimensions) (\(candidate.resolutionTier.rawValue))")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                        if let detailPop = candidate.detailedPopularityLabel {
                            Text(detailPop)
                                .font(.system(size: 11, weight: .semibold, design: .rounded))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 1.5)
                                .background(Capsule().fill(Color.orange.opacity(0.13)))
                                .foregroundStyle(Color.orange)
                        }
                        if let author = candidate.authorName, !author.isEmpty {
                            Text("画师: @\(author)")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(Color.accentColor)
                        }
                    }
                }
                Spacer()
                Button("关闭") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(14)
            .background(AuraWallSurfaceColors.toolbarBackground)

            Divider()

            Color.clear
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay {
                    RemoteDiscoverThumbnailView(
                        primaryURL: candidate.previewImageUrl,
                        fallbackURL: candidate.fallbackPreviewUrl,
                        referer: candidate.refererUrl,
                        primaryHex: candidate.primaryHexHint,
                        maxPixel: 1600,
                        contentMode: .fit
                    )
                    .padding(14)
                }
                .background(Color(hex: candidate.primaryHexHint).opacity(0.14))
                .clipped()

            Divider()

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: candidate.reason.iconName)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                    Text(candidate.reason.detailText)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                if !candidate.tags.isEmpty {
                    FlowTagLayout(spacing: 6) {
                        ForEach(candidate.tags, id: \.self) { tag in
                            Text("#\(tag)")
                                .font(.system(size: 11))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Capsule().fill(Color.primary.opacity(0.06)))
                        }
                    }
                }

                HStack(spacing: 10) {
                    if let pageURL = URL(string: candidate.sourcePageUrl) {
                        Button {
                            NSWorkspace.shared.open(pageURL)
                        } label: {
                            Label("打开原站作品页", systemImage: "safari")
                        }
                    }

                    if let dest = PlatformMetadataFetcher.resolveAuthorWorksDestination(
                        platform: candidate.platform,
                        authorName: candidate.authorName,
                        authorId: candidate.authorId,
                        artworkId: candidate.artworkId,
                        sourcePageUrl: candidate.sourcePageUrl
                    ) {
                        Button {
                            NSWorkspace.shared.open(dest.url)
                        } label: {
                            Label("查看作者主页 (\(dest.siteDisplayName))", systemImage: "arrow.up.right.square")
                        }
                    }

                    Spacer()

                    Button {
                        coordinator.startDesktopTrial(for: candidate)
                    } label: {
                        Label("桌面试映", systemImage: "desktopcomputer")
                    }

                    Menu {
                        ForEach(coordinator.albums, id: \.id) { album in
                            let inThisAlbum = savedWallpaperId.map { album.wallpaperIds.contains($0) } ?? false
                            Button {
                                coordinator.saveRecommendationCandidate(candidate, targetAlbum: album)
                                dismiss()
                            } label: {
                                Label(
                                    inThisAlbum ? "已在「\(album.name)」" : "存入「\(album.name)」",
                                    systemImage: inThisAlbum ? "checkmark.circle.fill" : album.iconName
                                )
                            }
                        }
                        Button {
                            onRequestNewAlbumSave(candidate)
                        } label: {
                            Label("新建相册并存入...", systemImage: "plus.rectangle.on.folder")
                        }
                    } label: {
                        Label("存入相册", systemImage: "folder.badge.plus")
                    }
                    .fixedSize()

                    if let wpId = savedWallpaperId {
                        Button {
                            coordinator.selectedWallpaperId = wpId
                            coordinator.selectedSection = .allWallpapers
                            coordinator.inspectingDiscoverCandidate = nil
                            dismiss()
                        } label: {
                            Label("已在图库（前往查看）", systemImage: "checkmark.circle.fill")
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(Color(red: 0.10, green: 0.65, blue: 0.33))
                    } else {
                        Button {
                            coordinator.saveRecommendationCandidate(candidate, markFavorite: false)
                            dismiss()
                        } label: {
                            Label("无损下载入库", systemImage: "arrow.down.circle.fill")
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
            }
            .padding(14)
            .background(AuraWallSurfaceColors.toolbarBackground)
        }
        .frame(width: 820, height: 640)
        .dismissSheetOnOutsideClick {
            coordinator.inspectingDiscoverCandidate = nil
            dismiss()
        }
    }
}

// MARK: - 灵感推荐顶栏「每日后台自动更新时间」快捷设置浮窗

private struct DiscoverSchedulePopoverView: View {
    @Bindable var coordinator: AppCoordinator

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("每日后台自动预热设置", systemImage: "clock.badge.checkmark")
                    .font(.system(size: 13.5, weight: .bold))
                Spacer()
                Button("更多设置") {
                    coordinator.openSettings(tab: .general)
                }
                .controlSize(.mini)
            }

            Text("每天到点在后台自动为你跑好一批无重复新推荐并预缓存缩略图（若合盖睡眠则唤醒后自动补跑），点开即刻秒出。")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Toggle("启用每日定时后台自动更新", isOn: $coordinator.discoverAutoRefreshEnabled)
                .font(.system(size: 12.5, weight: .medium))

            HStack {
                Text("每天执行时间")
                    .font(.system(size: 12))
                Spacer()
                DatePicker(
                    "",
                    selection: Binding(
                        get: { coordinator.discoverAutoRefreshTimeBindingDate },
                        set: { coordinator.discoverAutoRefreshTimeBindingDate = $0 }
                    ),
                    displayedComponents: .hourAndMinute
                )
                .labelsHidden()
                .controlSize(.small)
                .disabled(!coordinator.discoverAutoRefreshEnabled)
            }

            HStack(spacing: 6) {
                ForEach([(480, "08:00"), (540, "09:00"), (750, "12:30"), (1200, "20:00")], id: \.0) { mins, label in
                    let active = coordinator.discoverAutoRefreshEnabled && coordinator.discoverAutoRefreshMinuteOfDay == mins
                    Button {
                        coordinator.discoverAutoRefreshEnabled = true
                        coordinator.discoverAutoRefreshMinuteOfDay = mins
                    } label: {
                        Text(label)
                            .font(.system(size: 11, weight: active ? .semibold : .regular, design: .rounded))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 4)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(active ? Color.accentColor : Color.primary.opacity(0.06))
                            )
                            .foregroundStyle(active ? .white : .primary)
                    }
                    .buttonStyle(.plain)
                }
            }

            HStack {
                Text("每期推荐数量")
                    .font(.system(size: 12))
                Spacer()
                Picker("", selection: $coordinator.discoverDailyTargetCount) {
                    Text("12 张").tag(12)
                    Text("18 张").tag(18)
                    Text("24 张").tag(24)
                    Text("30 张").tag(30)
                }
                .labelsHidden()
                .frame(width: 92)
                .controlSize(.small)
            }

            Toggle("同步预缓存缩略图（点开零等待）", isOn: $coordinator.discoverPrewarmThumbnails)
                .font(.system(size: 12))
        }
        .padding(16)
        .frame(width: 316)
    }
}
