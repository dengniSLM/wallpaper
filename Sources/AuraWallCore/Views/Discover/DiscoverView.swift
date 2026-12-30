import SwiftUI
import AppKit
import CoreImage
import UniformTypeIdentifiers

// MARK: - 灵感推荐工作台主视图（每日特辑 · 二次元同画风探索 · 零污染桌面试映 · 直存指定相册）

public struct DiscoverView: View {
    @Bindable var coordinator: AppCoordinator

    @State private var showingTasteDNAPopover: Bool = false
    @State private var showingSchedulePopover: Bool = false
    @State private var pendingAlbumSaveCandidate: RecommendationCandidate? = nil
    @State private var newAlbumNameForSave: String = ""
    @State private var coldStartSelectedStyles: Set<WallpaperStyleCategory> = [.anime, .nightSky]
    @State private var coldStartBrightness: BrightnessLevel = .dark
    @State private var isSeedDropTargeted: Bool = false
    @State private var blockingAlbumSheetToken: UUID? = nil

    public init(coordinator: AppCoordinator) {
        self.coordinator = coordinator
    }

    private var visibleCandidates: [RecommendationCandidate] {
        coordinator.activeDiscoverCandidates
    }

    private var hasConfiguredPixiv: Bool {
        !coordinator.parsedCredential(for: .pixiv).isEmpty
    }

    /// 当前是否应清空/隐藏推荐列表内容并展示呼吸微光骨架占位态（主动重新检索、解析新种子、或从储备池抠脸精审下一页）
    private var isShowingDiscoverSkeleton: Bool {
        if coordinator.isAuditingNextDiscoverPage {
            return true
        }
        if coordinator.discoverFeedMode == .similarSeed,
           coordinator.similarSeedDescriptor != nil,
           coordinator.isAnalyzingExternalSeed {
            return true
        }
        if coordinator.isDiscoverLoading {
            if coordinator.isSilentDiscoverPrewarming && !visibleCandidates.isEmpty {
                return false
            }
            return true
        }
        return false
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
        .overlay {
            if isSeedDropTargeted {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2.5, dash: [8, 5]))
                    .background(Color.accentColor.opacity(0.08).clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous)))
                    .padding(8)
                    .allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL, .image], isTargeted: $isSeedDropTargeted) { providers in
            handleDroppedSeedProviders(providers)
        }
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
                .onAppear {
                    blockingAlbumSheetToken = QuickLookPreviewCoordinator.shared.pushBlockingModalSheet()
                }
                .onDisappear {
                    if let token = blockingAlbumSheetToken {
                        QuickLookPreviewCoordinator.shared.popBlockingModalSheet(id: token)
                        blockingAlbumSheetToken = nil
                    }
                }
        }
    }

    // MARK: - 1. 顶部控制栏与流式审美兴趣簇胶囊栏

    private var topHeaderBar: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 5.5) {
                // 左侧模式分段切换器（常驻开放「每日特辑 / 猜你喜欢 / 以图寻觅」，锁定单行水平测量严防折行）
                HStack(spacing: 2.5) {
                    ForEach(DiscoverFeedMode.allCases) { mode in
                        let isSelected = (coordinator.discoverFeedMode == mode)
                        Button {
                            withAnimation(AuraWallAnimation.pillMicro) {
                                coordinator.selectDiscoverFeedMode(mode)
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: mode.iconName)
                                    .font(.system(size: 11, weight: .semibold))
                                Text(mode.displayName)
                                    .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 8.5)
                            .padding(.vertical, 5)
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

                if !isShowingDiscoverSkeleton && !coordinator.currentModeHistoryBatches.isEmpty {
                    discoverHistoryMenu
                } else if coordinator.discoverFeedMode == .dailyDigest,
                          coordinator.dailyDigestSnapshot != nil,
                          !isShowingDiscoverSkeleton,
                          !coordinator.shouldShowDiscoverPaginationControls {
                    Text("今日 \(visibleCandidates.count) 张")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize()
                }

                Spacer(minLength: 4)

                // 右侧筛选与审美画像工具栏
                FilterPillButton(
                    title: "仅限横屏",
                    icon: "display",
                    isSelected: coordinator.discoverMatchScreenAspect
                ) {
                    withAnimation(AuraWallAnimation.pillMicro) {
                        coordinator.discoverMatchScreenAspect.toggle()
                    }
                }
                .help("未开启时同时收录高画功竖版插画并醒目标注「竖版佳作」；开启后本地即时重排仅展示横屏桌面壁纸（不足 20 张自动向前补齐）")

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
                    HStack(spacing: 3.5) {
                        Image(systemName: coordinator.discoverAutoRefreshEnabled ? "clock.badge.checkmark" : "clock")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(coordinator.discoverAutoRefreshEnabled ? Color.accentColor : .secondary)
                        Text(coordinator.discoverAutoRefreshEnabled ? coordinator.formattedDiscoverAutoRefreshTime : "定时关")
                            .font(.system(size: 11.5, weight: .medium, design: .rounded))
                            .monospacedDigit()
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(Color.primary.opacity(0.055)))
                    .overlay(Capsule().strokeBorder(Color.primary.opacity(0.1), lineWidth: 1))
                }
                .buttonStyle(.plain)
                .fixedSize()
                .popover(isPresented: $showingSchedulePopover, arrowEdge: .bottom) {
                    DiscoverSchedulePopoverView(coordinator: coordinator)
                }
                .help("每日定时更新时间：\(coordinator.formattedDiscoverAutoRefreshTime)（后台自动生成每日特辑并同步更新猜你喜欢）")

                Button {
                    coordinator.rebuildDiscoverTasteProfile()
                    showingTasteDNAPopover.toggle()
                } label: {
                    HStack(spacing: 3.5) {
                        Image(systemName: "waveform.path.ecg")
                            .font(.system(size: 10.5, weight: .semibold))
                        Text("审美基因")
                            .font(.system(size: 11.5, weight: .medium))
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 8)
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

                if !isShowingDiscoverSkeleton && coordinator.shouldShowDiscoverPaginationControls && !visibleCandidates.isEmpty {
                    compactHeaderPager
                }

                // 每日特辑生成后当天彻底锁定并隐藏「换一批」，换一批仅在「猜你喜欢」与「以图寻觅」开放
                if coordinator.discoverFeedMode != .dailyDigest {
                    Button {
                        coordinator.refreshCurrentDiscoverFeed(forceNextBatch: true)
                    } label: {
                        HStack(spacing: 4) {
                            if isShowingDiscoverSkeleton {
                                ProgressView()
                                    .controlSize(.small)
                                    .scaleEffect(0.72)
                                    .frame(width: 12, height: 12)
                            } else {
                                Image(systemName: "arrow.clockwise")
                                    .font(.system(size: 10.5, weight: .semibold))
                            }
                            Text(isShowingDiscoverSkeleton ? "检索中" : "换一批")
                                .font(.system(size: 11.5, weight: .semibold))
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 8.5)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(Color.accentColor.opacity(0.15)))
                        .foregroundStyle(Color.accentColor)
                    }
                    .buttonStyle(.plain)
                    .fixedSize()
                    .disabled(
                        isShowingDiscoverSkeleton ||
                        (coordinator.discoverFeedMode == .similarSeed && coordinator.similarSeedDescriptor == nil)
                    )
                }
            }

            // 第二行：单图种子交互控制台 或 动态兴趣簇流式换行胶囊栏
            if coordinator.discoverFeedMode == .similarSeed {
                if let seed = coordinator.similarSeedDescriptor {
                    similarSeedConsoleCard(seed: seed)
                }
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
        .padding(.horizontal, 13)
        .padding(.vertical, 11)
        .background(AuraWallSurfaceColors.toolbarBackground)
    }

    // MARK: - 1B. 「以图寻觅」交互式种子控制台（支持历史接力回退、探索视角切换与特征标签芯片开关）

    private func similarSeedConsoleCard(seed: SeedWallpaperDescriptor) -> some View {
        let selectableTags = seed.selectableAnchorTags(maxCount: 6)

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                if coordinator.canGoBackSimilarSeedHistory {
                    Button {
                        withAnimation(AuraWallAnimation.pillMicro) {
                            coordinator.popPreviousSimilarSeed()
                        }
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 10, weight: .bold))
                            Text("上一张")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(Color.primary.opacity(0.07)))
                    }
                    .buttonStyle(.plain)
                    .fixedSize()
                    .help("回退至上一张接力探索的种子图片")
                }

                // 严格锁定边界的种子缩略图微缩预览框（支持单击聚焦按空格或直接双击预览原图）
                let isSeedSelected = (coordinator.discoverPreviewSelection == .currentSeed)
                Color.clear
                    .frame(width: 66, height: 42)
                    .overlay {
                        seedMiniaturePreview(for: seed)
                    }
                    .clipped()
                    .background {
                        if isSeedSelected {
                            QuickLookSelectedCardAnchor(
                                anchorKey: "discover_seed:\(seed.seedKey)",
                                layout: .aspectFill(topCornerRadius: 7, bottomCornerRadius: 7)
                            )
                        }
                    }
                    .nativeCardClick(
                        onSingleClick: {
                            QuickLookPreviewCoordinator.resignTextInputFocusIfNeeded()
                            withAnimation(AuraWallAnimation.pillMicro) {
                                coordinator.discoverPreviewSelection = .currentSeed
                            }
                        },
                        onDoubleClick: {
                            QuickLookPreviewCoordinator.resignTextInputFocusIfNeeded()
                            coordinator.discoverPreviewSelection = .currentSeed
                            if let subject = coordinator.quickLookSubject(for: seed) {
                                QuickLookPreviewCoordinator.shared.presentQuickLook(subject: subject)
                            }
                        }
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(
                                isSeedSelected ? Color.accentColor : Color.primary.opacity(0.14),
                                lineWidth: isSeedSelected ? 1.8 : 0.8
                            )
                            .allowsHitTesting(false)
                    )
                    .help("单击选中后按空格键（或直接双击）预览当前种子原图")

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(Color(hex: seed.primaryHex))
                            .frame(width: 8.5, height: 8.5)
                            .overlay(Circle().strokeBorder(Color.primary.opacity(0.22), lineWidth: 0.6))

                        Text("《\(seed.title)》")
                            .font(.system(size: 12.5, weight: .semibold))
                            .lineLimit(1)

                        Text(seed.originKind.badgeLabel)
                            .font(.system(size: 9.5, weight: .semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(Capsule().fill(Color.accentColor.opacity(0.13)))
                            .foregroundStyle(Color.accentColor)
                            .fixedSize()

                        if let author = seed.authorName, !author.isEmpty {
                            Text("@\(author)")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }

                    seedBridgeStatusLine(for: seed)
                }

                Spacer(minLength: 8)

                HStack(spacing: 6) {
                    pasteSeedToolbarButton(compact: true)

                    Button {
                        openExternalSeedFilePicker()
                    } label: {
                        Label("选图", systemImage: "folder")
                            .font(.system(size: 11, weight: .medium))
                            .padding(.horizontal, 8.5)
                            .padding(.vertical, 4.5)
                            .background(Capsule().fill(Color.primary.opacity(0.06)))
                    }
                    .buttonStyle(.plain)
                    .fixedSize()
                    .help("从访达选择任意外部图片文件作为种子（零污染本地图库）")

                    Button {
                        withAnimation(AuraWallAnimation.pillMicro) {
                            coordinator.clearSimilarSeedToDropzone()
                        }
                    } label: {
                        Label("换种子", systemImage: "photo.on.rectangle.angled")
                            .font(.system(size: 11, weight: .medium))
                            .padding(.horizontal, 8.5)
                            .padding(.vertical, 4.5)
                            .background(Capsule().fill(Color.primary.opacity(0.06)))
                    }
                    .buttonStyle(.plain)
                    .fixedSize()
                    .help("返回种子投放台，重新拖拽图片或从本地收藏挑选新种子")
                }
            }

            // 第二排：流式探索视角胶囊 + 可开关特征标签芯片（严守 FlowTagLayout 自动换行防裁切）
            FlowTagLayout(spacing: 6) {
                ForEach(SimilarExploreFocusMode.allCases) { focus in
                    let isSelected = (coordinator.similarExploreFocusMode == focus)
                    let isDisabled = (focus == .sameArtist && !seed.hasArtistIdentity)
                    Button {
                        withAnimation(AuraWallAnimation.pillMicro) {
                            coordinator.setSimilarExploreFocusMode(focus)
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: focus.iconName)
                                .font(.system(size: 10, weight: .semibold))
                            Text(focus.displayName)
                                .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(
                            Capsule().fill(
                                isSelected
                                    ? Color.accentColor
                                    : Color.primary.opacity(isDisabled ? 0.03 : 0.065)
                            )
                        )
                        .foregroundStyle(
                            isSelected
                                ? Color.white
                                : (isDisabled ? Color.secondary.opacity(0.45) : Color.primary)
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(isDisabled)
                    .help(isDisabled ? "当前种子暂未识别出画师信息（若后台逆向识图关联原作成功将自动解锁）" : focus.subtitle)
                }

                if !selectableTags.isEmpty && coordinator.similarExploreFocusMode != .sameArtist {
                    ForEach(selectableTags) { entry in
                        let isActive = coordinator.isSeedAnchorTagActive(entry.name)
                        let isMoodFiltered = (coordinator.similarExploreFocusMode == .colorAndMood)
                            && (entry.source == .character || entry.source == .copyright)
                        Button {
                            withAnimation(AuraWallAnimation.pillMicro) {
                                coordinator.toggleSeedAnchorTag(entry.name)
                            }
                        } label: {
                            HStack(spacing: 3.5) {
                                Image(systemName: (isActive && !isMoodFiltered) ? "checkmark.circle.fill" : "circle")
                                    .font(.system(size: 9.5, weight: .semibold))
                                Text("#\(entry.name)")
                                    .font(.system(size: 11, weight: (isActive && !isMoodFiltered) ? .medium : .regular))
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3.5)
                            .background(
                                Capsule().fill(
                                    (isActive && !isMoodFiltered)
                                        ? Color.indigo.opacity(0.14)
                                        : Color.primary.opacity(0.04)
                                )
                            )
                            .overlay(
                                Capsule().strokeBorder(
                                    (isActive && !isMoodFiltered)
                                        ? Color.indigo.opacity(0.32)
                                        : Color.primary.opacity(0.08),
                                    lineWidth: 0.8
                                )
                            )
                            .foregroundStyle((isActive && !isMoodFiltered) ? Color.indigo : Color.secondary)
                        }
                        .buttonStyle(.plain)
                        .disabled(isMoodFiltered)
                        .help(
                            isMoodFiltered
                                ? "「同色调搭子」模式下已自动豁免具体角色/IP 绑定以拓宽同色系搭配"
                                : (isActive ? "点击排除特征 #\(entry.name)" : "点击启用特征 #\(entry.name) 参与相似寻觅")
                        )
                    }

                    if coordinator.similarActiveAnchorTags != nil {
                        Button {
                            withAnimation(AuraWallAnimation.pillMicro) {
                                coordinator.resetSeedAnchorTagsToAll()
                            }
                        } label: {
                            Text("恢复全选")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(Color.accentColor)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3.5)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8.5)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.accentColor.opacity(0.065))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.accentColor.opacity(0.16), lineWidth: 0.8)
        )
    }

    @ViewBuilder
    private func seedMiniaturePreview(for seed: SeedWallpaperDescriptor) -> some View {
        if let localURL = seed.localFileURL {
            AsyncThumbnailView(
                fileURL: localURL,
                fileHash: seed.localFileHash ?? seed.seedKey,
                primaryHex: seed.primaryHex,
                tier: .grid,
                contentMode: .fill
            )
        } else if let remoteURL = seed.remotePreviewURL {
            RemoteDiscoverThumbnailView(
                primaryURL: remoteURL,
                fallbackURL: seed.remoteFallbackPreviewURL,
                referer: seed.remoteRefererURL,
                primaryHex: seed.primaryHex,
                maxPixel: 360,
                contentMode: .fill
            )
        } else {
            Color(hex: seed.primaryHex)
        }
    }

    @ViewBuilder
    private func seedBridgeStatusLine(for seed: SeedWallpaperDescriptor) -> some View {
        switch seed.bridgeStatus {
        case .bridging:
            HStack(spacing: 5) {
                ProgressView()
                    .controlSize(.mini)
                    .scaleEffect(0.68)
                    .frame(width: 11, height: 11)
                Text("正在静默逆向识别原站画师与 Pixiv/Booru 协同图谱...")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        case .bridged(let summary):
            HStack(spacing: 4) {
                Image(systemName: "sparkles")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                Text("\(summary) · 已融合原站协同推荐与端侧视觉精排")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                    .lineLimit(1)
            }
        case .notNeeded:
            let originNote: String = {
                if let px = seed.resolvedPixivId {
                    return "Pixiv #\(px) 原站协同图谱 + 端侧画功质检与纯画风精排"
                }
                if let wh = seed.resolvedWallhavenId {
                    return "Wallhaven #\(wh) 视觉相似图谱 + 端侧画功与色调精排"
                }
                return "已绑定原站元数据 + 端侧画功质检与纯画风精排"
            }()
            Text(originNote)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        case .localFeaturesOnly:
            Text("端侧 \(seed.standardColor.displayName)调色板 + 画功美学质检 + 纯画风向量精排")
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    @ViewBuilder
    private func pasteSeedToolbarButton(compact: Bool) -> some View {
        let canBindShortcut = (coordinator.discoverFeedMode == .similarSeed)
            && (pendingAlbumSaveCandidate == nil)
            && (coordinator.inspectingDiscoverCandidate == nil)

        if canBindShortcut {
            Button {
                coordinator.exploreSimilarFromPasteboard()
            } label: {
                Label(compact ? "粘贴 ⌘V" : "粘贴剪贴板图片 (⌘V)", systemImage: "doc.on.clipboard")
                    .font(.system(size: compact ? 11 : 12.5, weight: compact ? .medium : .semibold))
                    .padding(.horizontal, compact ? 8.5 : 14)
                    .padding(.vertical, compact ? 4.5 : 8)
                    .background(Capsule().fill(compact ? Color.primary.opacity(0.06) : Color.accentColor.opacity(0.14)))
                    .foregroundStyle(compact ? Color.primary : Color.accentColor)
            }
            .buttonStyle(.plain)
            .fixedSize()
            .keyboardShortcut("v", modifiers: [.command])
            .help("直接粘贴剪贴板中的截图、网页复制图片或本地图片文件作为种子 (⌘V)")
        } else {
            Button {
                coordinator.exploreSimilarFromPasteboard()
            } label: {
                Label(compact ? "粘贴 ⌘V" : "粘贴剪贴板图片 (⌘V)", systemImage: "doc.on.clipboard")
                    .font(.system(size: compact ? 11 : 12.5, weight: compact ? .medium : .semibold))
                    .padding(.horizontal, compact ? 8.5 : 14)
                    .padding(.vertical, compact ? 4.5 : 8)
                    .background(Capsule().fill(compact ? Color.primary.opacity(0.06) : Color.accentColor.opacity(0.14)))
                    .foregroundStyle(compact ? Color.primary : Color.accentColor)
            }
            .buttonStyle(.plain)
            .fixedSize()
        }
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
        }
    }

    /// 顶栏紧凑历史推荐切换与清理下拉菜单（显式附加 .fixedSize() 严防拉伸）
    private var discoverHistoryMenu: some View {
        let mode = coordinator.discoverFeedMode
        let batches = coordinator.currentModeHistoryBatches
        let activeBatch = coordinator.currentActivePersistedBatch
        let isHistorical = coordinator.isViewingHistoricalBatch

        let pillTitle: String = {
            switch mode {
            case .dailyDigest:
                if isHistorical, let b = activeBatch {
                    return "往期 \(String(b.dateKey.suffix(5)))"
                }
                return batches.count > 1 ? "历史 (\(batches.count))" : "今日 \(visibleCandidates.count)张"
            case .forYou:
                if isHistorical {
                    return "往期 (\(batches.count))"
                }
                return "历史 (\(batches.count))"
            case .similarSeed:
                return "记录 (\(batches.count))"
            }
        }()

        let sectionHeader: String = {
            switch mode {
            case .dailyDigest:
                return "每日特辑历史记录（保留 30 天）"
            case .forYou:
                return "猜你喜欢批次历史（保留 7 天）"
            case .similarSeed:
                return "以图寻觅近期记录（保留 1 天）"
            }
        }()

        return Menu {
            Section(sectionHeader) {
                ForEach(batches.prefix(20)) { batch in
                    let isCurrent = (batch.id == activeBatch?.id)
                    Button {
                        withAnimation(AuraWallAnimation.pillMicro) {
                            coordinator.selectPersistedDiscoverBatch(batch.id, in: mode)
                        }
                    } label: {
                        Label(
                            "\(isCurrent ? "✓ " : "")\(batch.titleLabel) · \(batch.verifiedCandidates.count)张 (\(batch.remainingValidityLabel()))",
                            systemImage: isCurrent ? "checkmark.circle.fill" : "clock"
                        )
                    }
                }
            }

            Divider()

            if let current = activeBatch {
                Button(role: .destructive) {
                    withAnimation(AuraWallAnimation.pillMicro) {
                        coordinator.deletePersistedDiscoverBatch(id: current.id, mode: mode)
                    }
                } label: {
                    Label("删除当前选中记录", systemImage: "trash")
                }
            }

            if batches.count > 1 {
                Button(role: .destructive) {
                    withAnimation(AuraWallAnimation.pillMicro) {
                        coordinator.clearDiscoverModeHistory(mode, keepLatest: true)
                    }
                } label: {
                    Label("清空往期历史（保留最新一条）", systemImage: "clock.badge.xmark")
                }
            }

            if mode != .dailyDigest && !batches.isEmpty {
                Button(role: .destructive) {
                    withAnimation(AuraWallAnimation.pillMicro) {
                        coordinator.clearDiscoverModeHistory(mode, keepLatest: false)
                    }
                } label: {
                    Label("清空全部「\(mode.displayName)」记录", systemImage: "trash.slash")
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: isHistorical ? "clock.arrow.circlepath" : "archivebox")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(isHistorical ? Color.orange : Color.accentColor)
                Text(pillTitle)
                    .font(.system(size: 11.5, weight: isHistorical ? .semibold : .medium, design: .rounded))
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 7.5)
            .padding(.vertical, 5)
            .background(
                Capsule().fill(
                    isHistorical ? Color.orange.opacity(0.14) : Color.primary.opacity(0.055)
                )
            )
            .overlay(
                Capsule().strokeBorder(
                    isHistorical ? Color.orange.opacity(0.32) : Color.primary.opacity(0.1),
                    lineWidth: 1
                )
            )
            .foregroundStyle(isHistorical ? Color.orange : Color.primary)
        }
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .fixedSize()
        .help("切换回看已持久化的历史推荐或删除历史记录（\(sectionHeader)）")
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

    // MARK: - 3. 主内容画布（以图寻觅投放台 / 冷启动引导 / 加载态 / 本地相似栏 + 高刷推荐卡片网格）

    @ViewBuilder
    private var mainCanvasContent: some View {
        if coordinator.discoverFeedMode == .similarSeed && coordinator.similarSeedDescriptor == nil {
            similarSeedDropzoneView
        } else if isShowingDiscoverSkeleton {
            discoverSearchingSkeletonCanvas
        } else if coordinator.discoverFeedMode != .similarSeed,
                  let profile = coordinator.discoverTasteProfile,
                  profile.isColdStart,
                  visibleCandidates.isEmpty {
            coldStartOnboardingView
        } else if visibleCandidates.isEmpty {
            let localSimilar = (coordinator.discoverFeedMode == .similarSeed)
                ? coordinator.localSimilarMatchesForCurrentSeed
                : []
            VStack(spacing: 0) {
                if !localSimilar.isEmpty {
                    localSimilarMatchesSection(matches: localSimilar)
                        .padding(.horizontal, 18)
                        .padding(.top, 14)
                }
                emptyOrErrorView
            }
        } else {
            let localSimilar = (coordinator.discoverFeedMode == .similarSeed)
                ? coordinator.localSimilarMatchesForCurrentSeed
                : []
            ScrollViewReader { scrollProxy in
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 14) {
                        Color.clear
                            .frame(height: 0.5)
                            .id("discover_grid_top")

                        if coordinator.isViewingHistoricalBatch,
                           let histBatch = coordinator.currentActivePersistedBatch {
                            historicalBatchViewingBanner(batch: histBatch)
                        }

                        if !localSimilar.isEmpty {
                            localSimilarMatchesSection(matches: localSimilar)
                        }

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
                                .id("discover_card_\(candidate.uniqueKey)")
                            }
                        }
                        .background {
                            GridContainerWidthProbe { width in
                                coordinator.measuredDiscoverGridInnerWidth = width
                            }
                        }

                        if coordinator.shouldShowDiscoverPaginationControls {
                            discoverPaginationFooterBar
                        }
                    }
                    .padding(18)
                }
                .onChange(of: coordinator.currentDiscoverPageIndex) { _, _ in
                    withAnimation(.easeOut(duration: 0.2)) {
                        scrollProxy.scrollTo("discover_grid_top", anchor: .top)
                    }
                }
                .onChange(of: coordinator.discoverKeyboardScrollToken) { _, _ in
                    switch coordinator.discoverPreviewSelection {
                    case .candidate(let key):
                        withAnimation(AuraWallAnimation.pillMicro) {
                            scrollProxy.scrollTo("discover_card_\(key)")
                        }
                    case .localSimilar(let wpId):
                        withAnimation(AuraWallAnimation.pillMicro) {
                            scrollProxy.scrollTo("discover_local_sim_\(wpId.uuidString)")
                        }
                    default:
                        break
                    }
                }
            }
        }
    }

    // MARK: - 3A. 顶栏紧凑快捷翻页胶囊组与网格底部毛玻璃完整分页导航栏

    private var compactHeaderPager: some View {
        HStack(spacing: 1) {
            Button {
                withAnimation(AuraWallAnimation.pillMicro) {
                    coordinator.previousDiscoverPage()
                }
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 9.5, weight: .bold))
                    .frame(width: 19, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!coordinator.canGoPreviousDiscoverPage)
            .opacity(coordinator.canGoPreviousDiscoverPage ? 1.0 : 0.35)
            .help("上一页")

            if coordinator.isAuditingNextDiscoverPage {
                ProgressView()
                    .controlSize(.mini)
                    .scaleEffect(0.68)
                    .frame(width: 30, height: 16)
            } else {
                Text("\(coordinator.currentDiscoverPageNumber)/\(coordinator.estimatedTotalDiscoverPages)")
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 2)
            }

            Button {
                withAnimation(AuraWallAnimation.pillMicro) {
                    coordinator.nextDiscoverPage()
                }
            } label: {
                Image(systemName: "chevron.right")
                    .font(.system(size: 9.5, weight: .bold))
                    .frame(width: 19, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!coordinator.canGoNextDiscoverPage)
            .opacity(coordinator.canGoNextDiscoverPage ? 1.0 : 0.35)
            .help(
                coordinator.currentDiscoverPageIndex + 1 < coordinator.verifiedDiscoverPageCount
                    ? "下一页（已审缓存秒切）"
                    : "从储备池精审下一页（免重发搜索请求）"
            )
        }
        .padding(.horizontal, 2.5)
        .padding(.vertical, 2)
        .background(Capsule().fill(Color.primary.opacity(0.055)))
        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.1), lineWidth: 1))
        .fixedSize()
    }

    private func historicalBatchViewingBanner(batch: PersistedDiscoverBatch) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "clock.arrow.circlepath")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.orange)

            Text("正在回看历史记录：\(batch.titleLabel)")
                .font(.system(size: 12, weight: .semibold))
                .lineLimit(1)

            Text("共 \(batch.verifiedCandidates.count) 张 · \(batch.remainingValidityLabel())")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)

            Spacer(minLength: 8)

            Button(role: .destructive) {
                withAnimation(AuraWallAnimation.pillMicro) {
                    coordinator.deletePersistedDiscoverBatch(id: batch.id)
                }
            } label: {
                Label("删除此记录", systemImage: "trash")
                    .font(.system(size: 11, weight: .medium))
            }
            .controlSize(.small)
            .buttonStyle(.bordered)

            if let latest = coordinator.currentModeHistoryBatches.first {
                Button {
                    withAnimation(AuraWallAnimation.pillMicro) {
                        coordinator.selectPersistedDiscoverBatch(latest.id)
                    }
                } label: {
                    Label("返回最新一期", systemImage: "arrow.uturn.forward")
                        .font(.system(size: 11, weight: .semibold))
                }
                .controlSize(.small)
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(Color.orange.opacity(0.08))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.26), lineWidth: 0.9)
        )
    }

    private var discoverPaginationFooterBar: some View {
        let curIdx = coordinator.currentDiscoverPageIndex
        let verifiedCount = coordinator.verifiedDiscoverPageCount
        let estTotal = coordinator.estimatedTotalDiscoverPages
        let hasPending = coordinator.pendingUnverifiedDiscoverCount > 0
        let portraitCount = visibleCandidates.filter { $0.aspectCategory == .portrait }.count

        return HStack(spacing: 12) {
            HStack(spacing: 8) {
                Label(
                    "第 \(curIdx + 1) / \(estTotal) 页 · 本页 \(visibleCandidates.count) 张（每页固定 20 张）",
                    systemImage: "square.grid.2x2"
                )
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundStyle(.primary)

                if coordinator.isAutoToppingUpDiscoverPage {
                    HStack(spacing: 4) {
                        ProgressView()
                            .controlSize(.mini)
                            .scaleEffect(0.68)
                        Text("自动向前补齐中…")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(Color.accentColor)
                    }
                }

                if portraitCount > 0 {
                    HStack(spacing: 3.5) {
                        Image(systemName: "rectangle.portrait.fill")
                            .font(.system(size: 9, weight: .bold))
                        Text("含 \(portraitCount) 张竖版佳作")
                            .font(.system(size: 10.5, weight: .semibold))
                    }
                    .padding(.horizontal, 7.5)
                    .padding(.vertical, 2.5)
                    .background(Capsule().fill(Color(hex: "#7C3AED").opacity(0.14)))
                    .foregroundStyle(Color(hex: "#7C3AED"))
                }

                if hasPending {
                    Text("储备池余 \(coordinator.pendingUnverifiedDiscoverCount) 张 · 翻页免请求零风控")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 8)

            HStack(spacing: 6) {
                Button {
                    withAnimation(AuraWallAnimation.pillMicro) {
                        coordinator.previousDiscoverPage()
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 10.5, weight: .bold))
                        Text("上一页")
                            .font(.system(size: 12, weight: .medium))
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(Color.primary.opacity(0.06)))
                }
                .buttonStyle(.plain)
                .disabled(!coordinator.canGoPreviousDiscoverPage)
                .opacity(coordinator.canGoPreviousDiscoverPage ? 1.0 : 0.4)

                // 已审页码直跳按钮（0ms 瞬时切换）
                ForEach(0..<min(verifiedCount, 8), id: \.self) { pageIdx in
                    let isCurrent = (pageIdx == curIdx)
                    Button {
                        withAnimation(AuraWallAnimation.pillMicro) {
                            coordinator.goToDiscoverPage(pageIdx)
                        }
                    } label: {
                        Text("\(pageIdx + 1)")
                            .font(.system(size: 12, weight: isCurrent ? .bold : .medium, design: .rounded))
                            .monospacedDigit()
                            .frame(minWidth: 28, minHeight: 28)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(isCurrent ? Color.accentColor : Color.primary.opacity(0.055))
                            )
                            .foregroundStyle(isCurrent ? .white : .primary)
                    }
                    .buttonStyle(.plain)
                    .disabled(coordinator.isAuditingNextDiscoverPage)
                }

                // 若仍有未审储备池，展示待解锁的下一页页码入口
                if hasPending && verifiedCount < 8 {
                    Button {
                        withAnimation(AuraWallAnimation.pillMicro) {
                            coordinator.nextDiscoverPage()
                        }
                    } label: {
                        Text("\(verifiedCount + 1)")
                            .font(.system(size: 12, weight: .medium, design: .rounded))
                            .monospacedDigit()
                            .frame(minWidth: 28, minHeight: 28)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(Color.accentColor.opacity(0.08))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(Color.accentColor.opacity(0.28), style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
                            )
                            .foregroundStyle(Color.accentColor)
                    }
                    .buttonStyle(.plain)
                    .disabled(!coordinator.canGoNextDiscoverPage)
                    .help("点击从储备池精审第 \(verifiedCount + 1) 页候选壁纸")
                }

                if coordinator.canGoNextDiscoverPage || coordinator.isAuditingNextDiscoverPage {
                    Button {
                        withAnimation(AuraWallAnimation.pillMicro) {
                            coordinator.nextDiscoverPage()
                        }
                    } label: {
                        HStack(spacing: 5) {
                            if coordinator.isAuditingNextDiscoverPage {
                                ProgressView()
                                    .controlSize(.mini)
                                    .scaleEffect(0.75)
                                Text("精审下一页...")
                                    .font(.system(size: 12, weight: .semibold))
                            } else {
                                Text("下一页")
                                    .font(.system(size: 12, weight: .semibold))
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 10.5, weight: .bold))
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(Color.accentColor))
                        .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                    .disabled(!coordinator.canGoNextDiscoverPage)
                } else if coordinator.discoverFeedMode == .dailyDigest {
                    HStack(spacing: 4) {
                        Image(systemName: "checkmark.seal.fill")
                            .font(.system(size: 10.5, weight: .semibold))
                        Text("当期已锁定 · 存 30 天")
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(Color.primary.opacity(0.055)))
                    .foregroundStyle(.secondary)
                } else {
                    Button {
                        coordinator.refreshCurrentDiscoverFeed(forceNextBatch: true)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 10.5, weight: .semibold))
                            Text("换一批")
                                .font(.system(size: 12, weight: .semibold))
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(Color.accentColor.opacity(0.15)))
                        .foregroundStyle(Color.accentColor)
                    }
                    .buttonStyle(.plain)
                    .disabled(coordinator.isDiscoverLoading)
                }
            }
            .fixedSize()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .glassCard(cornerRadius: 12)
    }

    // MARK: - 3B. 「以图寻觅」未选图时的零污染灵感种子投放台 + 本地图库快选网格

    private var quickPickLibrarySeeds: [WallpaperItem] {
        let active = coordinator.wallpapers.filter { !$0.isGlobalBlocked }
        let favs = active.filter(\.isFavorite)
        let others = active.filter { !$0.isFavorite }
        return Array((favs + others).prefix(8))
    }

    private var similarSeedDropzoneView: some View {
        ScrollViewReader { scrollProxy in
            ScrollView(.vertical) {
            VStack(spacing: 22) {
                // 1. 拖拽 / 粘贴 / 访达选图投放框
                VStack(spacing: 14) {
                    if coordinator.isAnalyzingExternalSeed {
                        BreathingSpinnerBadge(size: 62, controlSize: .regular)
                    } else {
                        ZStack {
                            Circle()
                                .fill(Color.accentColor.opacity(0.12))
                                .frame(width: 62, height: 62)
                            Image(systemName: "point.3.connected.trianglepath.dotted")
                                .font(.system(size: 26, weight: .semibold))
                                .foregroundStyle(Color.accentColor)
                        }
                    }

                    VStack(spacing: 5) {
                        Text(coordinator.isAnalyzingExternalSeed ? "正在端侧提取图像色彩、标签与视觉特征..." : "拖入任意图片，或粘贴截图寻觅相似壁纸")
                            .font(.system(size: 16.5, weight: .bold))

                        Text("支持外部图片文件与 ⌘V 剪贴板截图（零污染本地图库） · 自动静默反查 Pixiv/Booru 原站协同图谱与端侧视觉精排")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 580)
                    }

                    HStack(spacing: 10) {
                        Button {
                            openExternalSeedFilePicker()
                        } label: {
                            Label("选择外部图片文件...", systemImage: "folder.badge.plus")
                                .font(.system(size: 12.5, weight: .semibold))
                                .padding(.horizontal, 16)
                                .padding(.vertical, 8)
                                .background(Capsule().fill(Color.accentColor))
                                .foregroundStyle(.white)
                        }
                        .buttonStyle(.plain)

                        pasteSeedToolbarButton(compact: false)

                        if coordinator.canGoBackSimilarSeedHistory {
                            Button {
                                withAnimation(AuraWallAnimation.pillMicro) {
                                    coordinator.popPreviousSimilarSeed()
                                }
                            } label: {
                                Label("恢复上一张种子", systemImage: "clock.arrow.circlepath")
                                    .font(.system(size: 12.5, weight: .medium))
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 8)
                                    .background(Capsule().fill(Color.primary.opacity(0.06)))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.top, 2)
                }
                .padding(.vertical, 28)
                .padding(.horizontal, 24)
                .frame(maxWidth: 760)
                .background(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(Color.primary.opacity(0.025))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(
                            isSeedDropTargeted ? Color.accentColor : Color.primary.opacity(0.14),
                            style: StrokeStyle(lineWidth: isSeedDropTargeted ? 2.0 : 1.2, dash: [7, 5])
                        )
                )

                // 1B. 最近 24 小时已持久化的以图寻觅记录（1 天有效，秒开回看，支持单条删除）
                let recentSimilarBatches = (coordinator.discoverHistoryByMode[.similarSeed] ?? []).filter { !$0.isExpired() }
                if !recentSimilarBatches.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Label("最近 24 小时寻觅记录（保留 1 天 · 点击秒开）", systemImage: "clock.arrow.circlepath")
                                .font(.system(size: 13, weight: .semibold))
                            Spacer()
                            Button(role: .destructive) {
                                withAnimation(AuraWallAnimation.pillMicro) {
                                    coordinator.clearDiscoverModeHistory(.similarSeed, keepLatest: false)
                                }
                            } label: {
                                Label("清空记录", systemImage: "trash")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }

                        LazyVGrid(
                            columns: [GridItem(.adaptive(minimum: 195, maximum: 256), spacing: 12)],
                            spacing: 12
                        ) {
                            ForEach(recentSimilarBatches.prefix(8)) { batch in
                                VStack(alignment: .leading, spacing: 6) {
                                    Color.clear
                                        .frame(height: 96)
                                        .overlay {
                                            Group {
                                                if let seed = batch.seedDescriptor {
                                                    seedMiniaturePreview(for: seed)
                                                } else {
                                                    Color.accentColor.opacity(0.16)
                                                }
                                            }
                                            .allowsHitTesting(false)
                                        }
                                        .clipped()
                                        .overlay(alignment: .topLeading) {
                                            Text("\(batch.verifiedCandidates.count) 张 · \(batch.remainingValidityLabel())")
                                                .font(.system(size: 9.5, weight: .semibold))
                                                .padding(.horizontal, 6.5)
                                                .padding(.vertical, 2.5)
                                                .background(Capsule().fill(.black.opacity(0.62)))
                                                .foregroundStyle(.white)
                                                .padding(6)
                                                .allowsHitTesting(false)
                                        }
                                        .overlay(alignment: .topTrailing) {
                                            Button {
                                                withAnimation(AuraWallAnimation.pillMicro) {
                                                    coordinator.deletePersistedDiscoverBatch(id: batch.id, mode: .similarSeed)
                                                }
                                            } label: {
                                                Image(systemName: "trash")
                                                    .font(.system(size: 9.5, weight: .bold))
                                                    .foregroundStyle(.white)
                                                    .padding(5)
                                                    .background(Circle().fill(.black.opacity(0.56)))
                                            }
                                            .buttonStyle(.plain)
                                            .padding(6)
                                            .help("删除此条寻觅持久化记录")
                                        }
                                        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))

                                    Text(batch.titleLabel)
                                        .font(.system(size: 11.5, weight: .medium))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                        .padding(.horizontal, 2)
                                        .allowsHitTesting(false)
                                }
                                .padding(7)
                                .nativeCardClick(
                                    onSingleClick: {
                                        withAnimation(AuraWallAnimation.pillMicro) {
                                            coordinator.selectPersistedDiscoverBatch(batch.id, in: .similarSeed)
                                        }
                                    }
                                )
                                .glassCard(cornerRadius: 11)
                                .help("点击秒开回看该条寻觅记录")
                            }
                        }
                    }
                    .frame(maxWidth: 920)
                }

                // 2. 从本地图库（优先红心收藏）一键点选灵感种子
                let quickSeeds = quickPickLibrarySeeds
                if !quickSeeds.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Label("或从本地图库一键点选灵感种子", systemImage: "heart.text.square.fill")
                                .font(.system(size: 13, weight: .semibold))
                            Spacer()
                            Text("也可在画廊任意壁纸右键或灵感推荐卡片上点击「以此图找相似」")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }

                        LazyVGrid(
                            columns: [GridItem(.adaptive(minimum: 170, maximum: 230), spacing: 12)],
                            spacing: 12
                        ) {
                            ForEach(quickSeeds, id: \.id) { item in
                                let isQuickSeedFocused = (coordinator.discoverPreviewSelection == .dropzoneQuickSeed(item.id))
                                VStack(alignment: .leading, spacing: 6) {
                                    Color.clear
                                        .frame(height: 104)
                                        .overlay {
                                            AsyncThumbnailView(
                                                fileURL: item.fileURL,
                                                fileHash: item.fileHash,
                                                primaryHex: item.primaryHex,
                                                tier: .grid,
                                                contentMode: .fill
                                            )
                                            .allowsHitTesting(false)
                                        }
                                        .clipped()
                                        .overlay(alignment: .topLeading) {
                                            Button {
                                                QuickLookPreviewCoordinator.resignTextInputFocusIfNeeded()
                                                coordinator.discoverPreviewSelection = .dropzoneQuickSeed(item.id)
                                                QuickLookPreviewCoordinator.shared.presentQuickLook(
                                                    for: item,
                                                    anchorKey: "discover_quickseed:\(item.id.uuidString)"
                                                )
                                            } label: {
                                                Image(systemName: "eye.fill")
                                                    .font(.system(size: 10, weight: .semibold))
                                                    .foregroundStyle(.white)
                                                    .padding(5)
                                                    .background(Circle().fill(.black.opacity(0.52)))
                                            }
                                            .buttonStyle(.plain)
                                            .padding(6)
                                            .help("快速查看原图预览 (空格)")
                                        }
                                        .overlay(alignment: .topTrailing) {
                                            if item.isFavorite {
                                                Image(systemName: "heart.fill")
                                                    .font(.system(size: 10))
                                                    .foregroundStyle(.pink)
                                                    .padding(5)
                                                    .background(Circle().fill(.black.opacity(0.5)))
                                                    .padding(6)
                                                    .allowsHitTesting(false)
                                            }
                                        }
                                        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                                        .background {
                                            if isQuickSeedFocused {
                                                QuickLookSelectedCardAnchor(
                                                    anchorKey: "discover_quickseed:\(item.id.uuidString)",
                                                    layout: .aspectFill(topCornerRadius: 9, bottomCornerRadius: 9)
                                                )
                                            }
                                        }

                                    HStack(spacing: 4) {
                                        Circle()
                                            .fill(Color(hex: item.primaryHex))
                                            .frame(width: 7.5, height: 7.5)
                                        Text(item.displayTitle)
                                            .font(.system(size: 11.5, weight: .medium))
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                    }
                                    .padding(.horizontal, 2)
                                    .allowsHitTesting(false)
                                }
                                .padding(7)
                                .nativeCardClick(
                                    onSingleClick: {
                                        QuickLookPreviewCoordinator.resignTextInputFocusIfNeeded()
                                        withAnimation(AuraWallAnimation.pillMicro) {
                                            coordinator.discoverPreviewSelection = .dropzoneQuickSeed(item.id)
                                        }
                                    },
                                    onDoubleClick: {
                                        QuickLookPreviewCoordinator.resignTextInputFocusIfNeeded()
                                        withAnimation(AuraWallAnimation.pillMicro) {
                                            coordinator.exploreSimilarStyle(for: item)
                                        }
                                    }
                                )
                                .glassCard(cornerRadius: 11, isHighlighted: isQuickSeedFocused)
                                .help("单击选中按空格预览原图 · 双击以此图寻觅相似壁纸")
                                .contextMenu {
                                    Button {
                                        withAnimation(AuraWallAnimation.pillMicro) {
                                            coordinator.exploreSimilarStyle(for: item)
                                        }
                                    } label: {
                                        Label("以此图寻觅相似壁纸", systemImage: "point.3.connected.trianglepath.dotted")
                                    }

                                    Button {
                                        QuickLookPreviewCoordinator.resignTextInputFocusIfNeeded()
                                        coordinator.discoverPreviewSelection = .dropzoneQuickSeed(item.id)
                                        QuickLookPreviewCoordinator.shared.presentQuickLook(
                                            for: item,
                                            anchorKey: "discover_quickseed:\(item.id.uuidString)"
                                        )
                                    } label: {
                                        Label("快速查看原图预览 (空格)", systemImage: "eye")
                                    }
                                }
                                .id("discover_quick_seed_\(item.id.uuidString)")
                            }
                        }
                        .background {
                            GridContainerWidthProbe { width in
                                coordinator.measuredDiscoverQuickSeedGridWidth = width
                            }
                        }
                    }
                    .frame(maxWidth: 920)
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity)
            }
            .onChange(of: coordinator.discoverKeyboardScrollToken) { _, _ in
                if case .dropzoneQuickSeed(let wpId) = coordinator.discoverPreviewSelection {
                    withAnimation(AuraWallAnimation.pillMicro) {
                        scrollProxy.scrollTo("discover_quick_seed_\(wpId.uuidString)")
                    }
                }
            }
        }
    }

    // MARK: - 3C. 顶部可折叠/可切换「本地图库相似存量壁纸（双屏配对）」快捷栏

    private func localSimilarMatchesSection(matches: [(item: WallpaperItem, reasonBadge: String)]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "display.2")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.accentColor)

                Text("本地图库相似存量（\(matches.count) 张 · 适合双屏画风/色调搭配）")
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)

                Spacer()

                Button {
                    withAnimation(AuraWallAnimation.pillMicro) {
                        coordinator.isShowingLocalSimilarStrip.toggle()
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(coordinator.isShowingLocalSimilarStrip ? "收起本地相似" : "展开查看")
                            .font(.system(size: 11, weight: .medium))
                        Image(systemName: coordinator.isShowingLocalSimilarStrip ? "chevron.up" : "chevron.down")
                            .font(.system(size: 9.5, weight: .bold))
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3.5)
                    .background(Capsule().fill(Color.primary.opacity(0.06)))
                    .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .fixedSize()
            }

            if coordinator.isShowingLocalSimilarStrip {
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 182, maximum: 256), spacing: 10)],
                    spacing: 10
                ) {
                    ForEach(matches, id: \.item.id) { pair in
                        let wp = pair.item
                        let isLocalSimilarSelected = (coordinator.discoverPreviewSelection == .localSimilar(wp.id))
                        VStack(alignment: .leading, spacing: 6) {
                            Color.clear
                                .frame(height: 96)
                                .overlay {
                                    AsyncThumbnailView(
                                        fileURL: wp.fileURL,
                                        fileHash: wp.fileHash,
                                        primaryHex: wp.primaryHex,
                                        tier: .grid,
                                        contentMode: .fill,
                                        focalPoint: wp.resolvedFocalPoint
                                    )
                                    .allowsHitTesting(false)
                                }
                                .clipped()
                                .overlay(alignment: .topLeading) {
                                    Text(pair.reasonBadge)
                                        .font(.system(size: 9.5, weight: .semibold))
                                        .lineLimit(1)
                                        .padding(.horizontal, 6.5)
                                        .padding(.vertical, 2.5)
                                        .background(Capsule().fill(.black.opacity(0.62)))
                                        .foregroundStyle(.white)
                                        .padding(6)
                                        .allowsHitTesting(false)
                                }
                                .overlay(alignment: .topTrailing) {
                                    Text(wp.resolutionTier.rawValue)
                                        .font(.system(size: 9, weight: .bold, design: .rounded))
                                        .padding(.horizontal, 5.5)
                                        .padding(.vertical, 2)
                                        .background(Capsule().fill(.black.opacity(0.5)))
                                        .foregroundStyle(.white.opacity(0.92))
                                        .padding(6)
                                        .allowsHitTesting(false)
                                }
                                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .background {
                                    if isLocalSimilarSelected {
                                        QuickLookSelectedCardAnchor(
                                            anchorKey: "discover_local:\(wp.id.uuidString)",
                                            layout: .aspectFill(topCornerRadius: 8, bottomCornerRadius: 8)
                                        )
                                    }
                                }

                            HStack(spacing: 5) {
                                Text(wp.displayTitle)
                                    .font(.system(size: 11, weight: .medium))
                                    .lineLimit(1)
                                    .allowsHitTesting(false)

                                Spacer(minLength: 3)

                                // 一键以此本地图继续接力找相似
                                Button {
                                    withAnimation(AuraWallAnimation.pillMicro) {
                                        coordinator.exploreSimilarStyle(for: wp)
                                    }
                                } label: {
                                    Image(systemName: "point.3.connected.trianglepath.dotted")
                                        .font(.system(size: 10, weight: .semibold))
                                        .frame(width: 22, height: 20)
                                        .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.06)))
                                }
                                .buttonStyle(.plain)
                                .help("切换以此图为新种子继续寻觅相似推荐")

                                // 多显示器支持单屏精准配对，单显示器一键设为桌面
                                if coordinator.environment.screens.count >= 2 {
                                    Menu {
                                        ForEach(Array(coordinator.environment.screens.enumerated()), id: \.element.id) { idx, sc in
                                            Button("应用到屏幕 \(idx + 1): \(sc.localizedName)") {
                                                coordinator.applyWallpaperManually(wp, toScreen: sc)
                                            }
                                        }
                                        Divider()
                                        Button("应用到全部显示器") {
                                            coordinator.applyWallpaperManually(wp)
                                        }
                                        Button("在画廊中定位查看") {
                                            coordinator.selectedWallpaperId = wp.id
                                            coordinator.selectedSection = .allWallpapers
                                        }
                                    } label: {
                                        HStack(spacing: 2.5) {
                                            Image(systemName: "display.2")
                                                .font(.system(size: 9.5, weight: .semibold))
                                            Text("配屏")
                                                .font(.system(size: 10, weight: .semibold))
                                        }
                                        .padding(.horizontal, 6.5)
                                        .frame(height: 20)
                                        .background(RoundedRectangle(cornerRadius: 5).fill(Color.accentColor.opacity(0.14)))
                                        .foregroundStyle(Color.accentColor)
                                    }
                                    .menuIndicator(.hidden)
                                    .buttonStyle(.plain)
                                    .fixedSize()
                                } else {
                                    Button {
                                        coordinator.applyWallpaperManually(wp)
                                    } label: {
                                        Text("设壁纸")
                                            .font(.system(size: 10, weight: .semibold))
                                            .padding(.horizontal, 6.5)
                                            .frame(height: 20)
                                            .background(RoundedRectangle(cornerRadius: 5).fill(Color.accentColor.opacity(0.14)))
                                            .foregroundStyle(Color.accentColor)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                        .padding(7)
                        .nativeCardClick(
                            onSingleClick: {
                                QuickLookPreviewCoordinator.resignTextInputFocusIfNeeded()
                                withAnimation(AuraWallAnimation.pillMicro) {
                                    coordinator.discoverPreviewSelection = .localSimilar(wp.id)
                                }
                            },
                            onDoubleClick: {
                                QuickLookPreviewCoordinator.resignTextInputFocusIfNeeded()
                                coordinator.selectedWallpaperId = wp.id
                                coordinator.selectedSection = .allWallpapers
                            }
                        )
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(AuraWallSurfaceColors.elevatedCardBackground)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(
                                    isLocalSimilarSelected ? Color.accentColor : Color.primary.opacity(0.08),
                                    lineWidth: isLocalSimilarSelected ? 1.8 : 0.8
                                )
                                .allowsHitTesting(false)
                        )
                        .help("单击选中按空格预览原图 · 双击前往画廊定位查看《\(wp.displayTitle)》")
                        .contextMenu {
                            Button {
                                QuickLookPreviewCoordinator.resignTextInputFocusIfNeeded()
                                coordinator.discoverPreviewSelection = .localSimilar(wp.id)
                                QuickLookPreviewCoordinator.shared.presentQuickLook(
                                    for: wp,
                                    anchorKey: "discover_local:\(wp.id.uuidString)"
                                )
                            } label: {
                                Label("快速查看原图预览 (空格)", systemImage: "eye")
                            }

                            Button {
                                withAnimation(AuraWallAnimation.pillMicro) {
                                    coordinator.exploreSimilarStyle(for: wp)
                                }
                            } label: {
                                Label("切换以此图为新种子寻觅相似", systemImage: "point.3.connected.trianglepath.dotted")
                            }

                            Button {
                                coordinator.selectedWallpaperId = wp.id
                                coordinator.selectedSection = .allWallpapers
                            } label: {
                                Label("在壁纸画廊中定位查看", systemImage: "photo.on.rectangle.angled")
                            }
                        }
                        .id("discover_local_sim_\(wp.id.uuidString)")
                    }
                }
                .background {
                    GridContainerWidthProbe { width in
                        coordinator.measuredDiscoverLocalSimilarGridWidth = width
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9.5)
        .glassCard(cornerRadius: 12)
    }

    private func openExternalSeedFilePicker() {
        let panel = NSOpenPanel()
        panel.title = "选择作为推荐种子的图片"
        panel.message = "所选图片仅用于提取视觉风格与协同推荐特征，不会自动导入或污染你的本地壁纸库"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.image]
        if panel.runModal() == .OK, let url = panel.url {
            coordinator.exploreSimilarFromExternalFile(url: url)
        }
    }

    private func handleDroppedSeedProviders(_ providers: [NSItemProvider]) -> Bool {
        if let fileProvider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }) {
            fileProvider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                let resolvedURL: URL? = {
                    if let data = item as? Data {
                        return URL(dataRepresentation: data, relativeTo: nil)
                    }
                    return item as? URL
                }()
                if let url = resolvedURL {
                    Task { @MainActor in
                        coordinator.exploreSimilarFromExternalFile(url: url)
                    }
                }
            }
            return true
        }

        if let imgProvider = providers.first(where: { $0.canLoadObject(ofClass: NSImage.self) }) {
            imgProvider.loadObject(ofClass: NSImage.self) { object, _ in
                guard let nsImg = object as? NSImage,
                      let tiff = nsImg.tiffRepresentation,
                      let rep = NSBitmapImageRep(data: tiff),
                      let jpeg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.92]) else {
                    return
                }
                let tempURL = StorageService.shared.trialPreviewCacheDirectory
                    .appendingPathComponent("drop_seed_\(UUID().uuidString.prefix(12)).jpg")
                try? jpeg.write(to: tempURL, options: .atomic)
                Task { @MainActor in
                    coordinator.exploreSimilarFromExternalFile(url: tempURL)
                }
            }
            return true
        }
        return false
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

    // MARK: - 3D. 重新检索清空过渡态（检索状态提示横幅 + 等比例毛玻璃呼吸微光骨架网格）

    private var discoverSearchingSkeletonCanvas: some View {
        let localSimilar: [(item: WallpaperItem, reasonBadge: String)] = {
            guard coordinator.discoverFeedMode == .similarSeed,
                  !coordinator.isAnalyzingExternalSeed else {
                return []
            }
            return coordinator.localSimilarMatchesForCurrentSeed
        }()

        return BreathingClockScope {
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 14) {
                    if !localSimilar.isEmpty {
                        localSimilarMatchesSection(matches: localSimilar)
                    }

                    discoverSearchingStatusBanner

                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 274, maximum: 380), spacing: 14)],
                        spacing: 14
                    ) {
                        ForEach(0..<8, id: \.self) { idx in
                            DiscoverSkeletonCardView(cardIndex: idx)
                        }
                    }
                }
                .padding(18)
            }
            .allowsHitTesting(!localSimilar.isEmpty)
        }
    }

    private var discoverSearchingStatusCopy: (title: String, subtitle: String, stages: [String]) {
        if coordinator.isAuditingNextDiscoverPage {
            let targetPage = coordinator.verifiedDiscoverPageCount + 1
            return (
                title: "正在从储备池精审第 \(targetPage) 页候选壁纸…",
                subtitle: "已隐藏上一页内容 · 正在执行端侧面部细节与画功质检、人体比例筛查及跨页视觉去重",
                stages: ["零请求免风控", "画功质检", "视觉去重"]
            )
        }
        if coordinator.discoverFeedMode == .similarSeed && coordinator.isAnalyzingExternalSeed {
            return (
                title: "正在端侧提取新种子的色彩、标签与视觉特征…",
                subtitle: "已清空上一轮旧推荐 · 正在完成 12 色系聚类与视觉打标以切换相似推荐流",
                stages: ["12 色提色", "视觉打标", "特征向量"]
            )
        }
        switch coordinator.discoverFeedMode {
        case .similarSeed:
            let seedTitle = coordinator.similarSeedDescriptor?.title ?? "当前种子"
            return (
                title: "正在围绕《\(seedTitle)》的画风、核心元素与画师重新寻觅…",
                subtitle: "已清空上一轮旧结果 · 并发穿透原站协同图谱与端侧纯画风向量精排",
                stages: ["协同图谱", "画风精排", "高清预热"]
            )
        case .forYou:
            return (
                title: "正在结合你的审美基因重新寻觅同画风壁纸…",
                subtitle: "已清空上一轮旧结果 · 并发召回多源高收藏佳作并执行端侧画功质检与多样性重排",
                stages: ["多源召回", "画功质检", "多样性重排"]
            )
        case .dailyDigest:
            return (
                title: "正在为你重新甄选全新灵感特辑…",
                subtitle: "已清空上一轮旧结果 · 跨图站召回高赞插画、过滤同源重复并预缓存网格缩略图",
                stages: ["高赞召回", "画功质检", "缩略图预热"]
            )
        }
    }

    private var discoverSearchingStatusBanner: some View {
        let copy = discoverSearchingStatusCopy

        return BreathingTimeReader { timestamp, _ in
            let bannerBreath = SkeletonBreathingMath.breathIntensity(at: timestamp)

            HStack(spacing: 12) {
                BreathingSpinnerBadge(size: 36, controlSize: .small)

                VStack(alignment: .leading, spacing: 3) {
                    Text(copy.title)
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    Text(copy.subtitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                HStack(spacing: 6) {
                    ForEach(Array(copy.stages.enumerated()), id: \.offset) { idx, stage in
                        BreathingStagePill(
                            title: stage,
                            stageIndex: idx,
                            totalStages: copy.stages.count,
                            fontSize: 10.5
                        )
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(AuraWallSurfaceColors.elevatedCardBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.accentColor.opacity(0.18 + 0.24 * bannerBreath), lineWidth: 1.05)
            )
        }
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

// MARK: - 灵感推荐重新检索呼吸微光骨架占位卡（与真实卡片 1:1 等比例撑住网格版面）

private struct DiscoverSkeletonCardView: View {
    let cardIndex: Int

    private var baseDelay: Double {
        Double(cardIndex % 8) * 0.14
    }

    private var titleWidthRatio: CGFloat {
        let presets: [CGFloat] = [0.78, 0.66, 0.84, 0.72, 0.69, 0.81]
        return presets[cardIndex % presets.count]
    }

    private var metaWidthRatio: CGFloat {
        let presets: [CGFloat] = [0.54, 0.62, 0.48, 0.58, 0.51, 0.60]
        return presets[cardIndex % presets.count]
    }

    var body: some View {
        BreathingTimeReader { timestamp, reduceMotion in
            let cardBreath = SkeletonBreathingMath.breathIntensity(at: timestamp, phaseDelay: baseDelay)

            VStack(alignment: .leading, spacing: 0) {
                // 1. 172pt 等高封面呼吸流光骨架框（星芒图标联动呼吸缩放，左上角徽章加衬底清晰分离）
                ZStack {
                    BreathingSkeletonBlock(
                        cornerRadius: 0,
                        tone: .cover,
                        phaseDelay: baseDelay
                    )

                    Image(systemName: "sparkles")
                        .font(.system(size: 21, weight: .light))
                        .foregroundStyle(
                            Color.accentColor.opacity(0.22 + 0.34 * cardBreath)
                        )
                        .scaleEffect(reduceMotion ? 1.0 : (0.88 + 0.18 * cardBreath))
                }
                .frame(height: 172)
                .overlay(alignment: .topLeading) {
                    HStack(spacing: 5) {
                        Capsule()
                            .fill(AuraWallSurfaceColors.elevatedCardBackground.opacity(0.84))
                            .frame(width: 44, height: 18)
                            .overlay {
                                BreathingSkeletonBlock(isCapsule: true, tone: .neutral, phaseDelay: baseDelay + 0.05)
                            }
                        Capsule()
                            .fill(AuraWallSurfaceColors.elevatedCardBackground.opacity(0.84))
                            .frame(width: 30, height: 18)
                            .overlay {
                                BreathingSkeletonBlock(isCapsule: true, tone: .subtle, phaseDelay: baseDelay + 0.09)
                            }
                    }
                    .padding(8)
                }

                // 2. 卡片底部信息与操作栏等比例空白骨架（完全零旧文字残留）
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        BreathingSkeletonBlock(isCapsule: true, tone: .accent, phaseDelay: baseDelay + 0.06)
                            .frame(width: 124, height: 19)
                        Spacer(minLength: 4)
                        BreathingSkeletonBlock(isCapsule: true, tone: .subtle, phaseDelay: baseDelay + 0.11)
                            .frame(width: 62, height: 18)
                    }

                    GeometryReader { geo in
                        VStack(alignment: .leading, spacing: 5) {
                            BreathingSkeletonBlock(cornerRadius: 4.5, tone: .neutral, phaseDelay: baseDelay + 0.08)
                                .frame(width: max(80, geo.size.width * titleWidthRatio), height: 13)
                            BreathingSkeletonBlock(cornerRadius: 4, tone: .subtle, phaseDelay: baseDelay + 0.14)
                                .frame(width: max(64, geo.size.width * metaWidthRatio), height: 10.5)
                        }
                    }
                    .frame(height: 29)

                    HStack(spacing: 6) {
                        BreathingSkeletonBlock(cornerRadius: 7, tone: .subtle, phaseDelay: baseDelay + 0.10)
                            .frame(width: 74, height: 24)
                        BreathingSkeletonBlock(cornerRadius: 7, tone: .subtle, phaseDelay: baseDelay + 0.12)
                            .frame(width: 25, height: 24)

                        Spacer(minLength: 4)

                        BreathingSkeletonBlock(cornerRadius: 7, tone: .subtle, phaseDelay: baseDelay + 0.14)
                            .frame(width: 28, height: 24)
                        BreathingSkeletonBlock(cornerRadius: 7, tone: .accent, phaseDelay: baseDelay + 0.16)
                            .frame(width: 82, height: 24)
                    }
                    .padding(.top, 2)
                }
                .padding(11)
            }
            .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
            .glassCard(cornerRadius: 13)
            .overlay {
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .strokeBorder(
                        Color.accentColor.opacity(0.04 + 0.22 * cardBreath),
                        lineWidth: 1.05
                    )
            }
            .allowsHitTesting(false)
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

    private var isPortraitArtwork: Bool {
        candidate.aspectCategory == .portrait
    }

    private var isQuickLookSelected: Bool {
        coordinator.discoverPreviewSelection == .candidate(candidate.uniqueKey)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // 1. 严格锁定边界的远程硬件降采样预览框（竖版佳作采用柔焦氛围衬底 + .fit 完整竖幅画框防切头）
            Color.clear
                .frame(height: 172)
                .overlay {
                    Group {
                        if isPortraitArtwork {
                            GeometryReader { geo in
                                ZStack {
                                    RemoteDiscoverThumbnailView(
                                        primaryURL: candidate.previewImageUrl,
                                        fallbackURL: candidate.fallbackPreviewUrl,
                                        referer: candidate.refererUrl,
                                        primaryHex: candidate.primaryHexHint,
                                        maxPixel: 720,
                                        isFrostedBlur: true,
                                        contentMode: .fill
                                    )
                                    .frame(width: geo.size.width, height: geo.size.height)
                                    .clipped()

                                    Color.black.opacity(0.22)

                                    RemoteDiscoverThumbnailView(
                                        primaryURL: candidate.previewImageUrl,
                                        fallbackURL: candidate.fallbackPreviewUrl,
                                        referer: candidate.refererUrl,
                                        primaryHex: candidate.primaryHexHint,
                                        maxPixel: 720,
                                        isFrostedBlur: isSoftDisliked,
                                        contentMode: .fit
                                    )
                                    .frame(maxWidth: max(40, geo.size.width - 16), maxHeight: max(40, geo.size.height - 10))
                                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                    .shadow(color: .black.opacity(0.38), radius: 6, y: 2)
                                }
                                .frame(width: geo.size.width, height: geo.size.height)
                            }
                        } else {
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
                    }
                    .allowsHitTesting(false)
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

                            if isPortraitArtwork {
                                HStack(spacing: 3) {
                                    Image(systemName: "rectangle.portrait.fill")
                                        .font(.system(size: 8.5, weight: .bold))
                                    Text("竖版佳作")
                                        .font(.system(size: 10, weight: .bold))
                                }
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(
                                    Capsule().fill(
                                        LinearGradient(
                                            colors: [Color(hex: "#7C3AED"), Color(hex: "#DB2777")],
                                            startPoint: .leading,
                                            endPoint: .trailing
                                        )
                                    )
                                )
                                .foregroundStyle(.white)
                                .shadow(color: .black.opacity(0.26), radius: 3, y: 1)
                            }

                            if candidate.isRestrictedNSFW {
                                Text("R-18")
                                    .font(.system(size: 9.5, weight: .bold, design: .rounded))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2.5)
                                    .background(Capsule().fill(Color(hex: "#E11D48").opacity(0.88)))
                                    .foregroundStyle(.white)
                                    .shadow(color: .black.opacity(0.24), radius: 2, y: 1)
                            }
                        }
                        .padding(8)
                        .allowsHitTesting(false)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    // 右上角保留进阶更多菜单（显式附加 .fixedSize()）
                    Menu {
                        Button {
                            withAnimation(AuraWallAnimation.pillMicro) {
                                coordinator.exploreSimilarStyle(for: candidate)
                            }
                        } label: {
                            Label("以此图找相似推荐", systemImage: "point.3.connected.trianglepath.dotted")
                        }

                        Divider()

                        Button {
                            withAnimation(AuraWallAnimation.pillMicro) {
                                coordinator.toggleSoftDislikeCandidate(candidate)
                            }
                        } label: {
                            Label(
                                isSoftDisliked ? "取消「不喜欢」标记" : "标记为不喜欢（离开自动剔除不持久化）",
                                systemImage: isSoftDisliked ? "arrow.uturn.backward" : "hand.thumbsdown"
                            )
                        }

                        Button(role: .destructive) {
                            withAnimation(AuraWallAnimation.pillMicro) {
                                coordinator.deletePersistedDiscoverCandidate(candidate)
                            }
                        } label: {
                            Label("从推荐记录中删除（不扣画风分）", systemImage: "trash")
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
                .background {
                    if isQuickLookSelected && !isSoftDisliked {
                        QuickLookSelectedCardAnchor(
                            anchorKey: "discover:\(candidate.uniqueKey)",
                            layout: isPortraitArtwork
                                ? .aspectFit(horizontalInset: 8, verticalInset: 5, cornerRadius: 6)
                                : .aspectFill(topCornerRadius: 13, bottomCornerRadius: 0)
                        )
                    }
                }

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
                        if isPortraitArtwork {
                            Text("\(candidate.formattedDimensions) ·")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            Text("竖版佳作")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(Color(hex: "#7C3AED"))
                                .lineLimit(1)
                        } else {
                            Text("\(candidate.formattedDimensions) · \(candidate.aspectCategory.shortLabel)")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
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

                    // 一键接力「以此图找相似」快捷按钮
                    Button {
                        withAnimation(AuraWallAnimation.pillMicro) {
                            coordinator.exploreSimilarStyle(for: candidate)
                        }
                    } label: {
                        Image(systemName: "point.3.connected.trianglepath.dotted")
                            .font(.system(size: 10.5, weight: .semibold))
                            .frame(width: 25, height: 24)
                            .background(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(Color.primary.opacity(0.055))
                            )
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .disabled(isSoftDisliked)
                    .opacity(isSoftDisliked ? 0.45 : 1.0)
                    .help("以此图为新灵感种子，顺藤摸瓜继续寻觅相似画风壁纸")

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
                                withAnimation(AuraWallAnimation.pillMicro) {
                                    coordinator.exploreSimilarStyle(for: candidate)
                                }
                            } label: {
                                Label("以此图找相似推荐", systemImage: "point.3.connected.trianglepath.dotted")
                            }

                            Button {
                                QuickLookPreviewCoordinator.resignTextInputFocusIfNeeded()
                                coordinator.selectDiscoverCandidateForPreview(candidate)
                                QuickLookPreviewCoordinator.shared.presentQuickLook(
                                    for: candidate,
                                    anchorKey: "discover:\(candidate.uniqueKey)"
                                )
                            } label: {
                                Label("快速预览无损原图 (空格)", systemImage: "eye")
                            }

                            Button {
                                coordinator.selectDiscoverCandidateForPreview(candidate)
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
        .nativeCardClick(
            isEnabled: !isSoftDisliked,
            onSingleClick: {
                guard !isSoftDisliked else { return }
                QuickLookPreviewCoordinator.resignTextInputFocusIfNeeded()
                withAnimation(AuraWallAnimation.pillMicro) {
                    coordinator.selectDiscoverCandidateForPreview(candidate)
                }
            },
            onDoubleClick: {
                guard !isSoftDisliked else { return }
                QuickLookPreviewCoordinator.resignTextInputFocusIfNeeded()
                coordinator.selectDiscoverCandidateForPreview(candidate)
                coordinator.inspectingDiscoverCandidate = candidate
            }
        )
        .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
        .glassCard(cornerRadius: 13, isHighlighted: isCurrentlyTrialing || (isQuickLookSelected && !isSoftDisliked))
        .overlay {
            if isQuickLookSelected && !isSoftDisliked {
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .strokeBorder(Color.accentColor.opacity(0.88), lineWidth: 2.0)
                    .allowsHitTesting(false)
            } else if savedWallpaperId != nil && !isCurrentlyTrialing && !isSoftDisliked {
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .strokeBorder(Color.green.opacity(0.45), lineWidth: 1.25)
                    .allowsHitTesting(false)
            } else if isPortraitArtwork && !isCurrentlyTrialing && !isSoftDisliked {
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .strokeBorder(Color(hex: "#7C3AED").opacity(0.28), lineWidth: 1.1)
                    .allowsHitTesting(false)
            }
        }
        .help(
            isSoftDisliked
                ? "单击图片可取消「不喜欢」并恢复原图"
                : "单击选中后按空格可预览无损原图 · 双击查看详情、完整标签与原站出处"
        )
        .onHover { isHovering = $0 }
        .contextMenu {
            Button {
                QuickLookPreviewCoordinator.resignTextInputFocusIfNeeded()
                coordinator.selectDiscoverCandidateForPreview(candidate)
                QuickLookPreviewCoordinator.shared.presentQuickLook(
                    for: candidate,
                    anchorKey: "discover:\(candidate.uniqueKey)"
                )
            } label: {
                Label("快速预览无损原图 (空格)", systemImage: "eye")
            }

            Button {
                withAnimation(AuraWallAnimation.pillMicro) {
                    coordinator.exploreSimilarStyle(for: candidate)
                }
            } label: {
                Label("以此图找相似推荐", systemImage: "point.3.connected.trianglepath.dotted")
            }

            Button {
                coordinator.selectDiscoverCandidateForPreview(candidate)
                coordinator.inspectingDiscoverCandidate = candidate
            } label: {
                Label("查看高清详情与完整标签", systemImage: "magnifyingglass")
            }

            Button {
                coordinator.startDesktopTrial(for: candidate)
            } label: {
                Label("桌面一键试映", systemImage: "desktopcomputer")
            }

            Divider()

            Button {
                coordinator.saveRecommendationCandidate(candidate, markFavorite: false)
            } label: {
                Label("下载无损原图入库", systemImage: "arrow.down.circle")
            }

            Button {
                coordinator.saveRecommendationCandidate(candidate, markFavorite: true)
            } label: {
                Label("入库并加入「我的收藏」", systemImage: "heart")
            }

            Divider()

            Button(role: .destructive) {
                withAnimation(AuraWallAnimation.pillMicro) {
                    coordinator.deletePersistedDiscoverCandidate(candidate)
                }
            } label: {
                Label("从推荐记录中删除", systemImage: "trash")
            }
        }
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
                BreathingTintPlaceholderView(
                    primaryHex: primaryHex,
                    systemIcon: "sparkles",
                    iconSize: 18
                )
            }
        }
        .clipped()
        .contentShape(Rectangle())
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

struct DiscoverCandidateDetailSheet: View {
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

                        if candidate.aspectCategory == .portrait {
                            HStack(spacing: 3.5) {
                                Image(systemName: "rectangle.portrait.fill")
                                    .font(.system(size: 9.5, weight: .bold))
                                Text("竖版佳作")
                                    .font(.system(size: 10.5, weight: .bold))
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2.5)
                            .background(
                                Capsule().fill(
                                    LinearGradient(
                                        colors: [Color(hex: "#7C3AED"), Color(hex: "#DB2777")],
                                        startPoint: .leading,
                                        endPoint: .trailing
                                    )
                                )
                            )
                            .foregroundStyle(.white)
                        }

                        if candidate.isRestrictedNSFW {
                            Text("R-18")
                                .font(.system(size: 10, weight: .bold, design: .rounded))
                                .padding(.horizontal, 7.5)
                                .padding(.vertical, 2.5)
                                .background(Capsule().fill(Color(hex: "#E11D48").opacity(0.88)))
                                .foregroundStyle(.white)
                        }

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

                let isFetchingOriginal = (QuickLookPreviewCoordinator.shared.loadingRemoteOriginalIdentityKey == "discover:\(candidate.uniqueKey)")
                Button {
                    QuickLookPreviewCoordinator.resignTextInputFocusIfNeeded()
                    QuickLookPreviewCoordinator.shared.presentQuickLook(
                        for: candidate,
                        anchorKey: "discover_sheet:\(candidate.uniqueKey)"
                    )
                } label: {
                    HStack(spacing: 4.5) {
                        if isFetchingOriginal {
                            ProgressView()
                                .controlSize(.mini)
                                .scaleEffect(0.75)
                        } else {
                            Image(systemName: "eye")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        Text(isFetchingOriginal ? "加载原图中..." : "预览原图 (空格)")
                            .font(.system(size: 11.5, weight: .medium))
                            .lineLimit(1)
                    }
                }
                .controlSize(.regular)
                .help("按空格键或双击图片唤起 macOS 原生快速查看预览 100% 无损原图（← / → 可切换上下张）")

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
                .background {
                    QuickLookSelectedCardAnchor(
                        anchorKey: "discover_sheet:\(candidate.uniqueKey)",
                        layout: .aspectFit(horizontalInset: 14, verticalInset: 14, cornerRadius: 0)
                    )
                }
                .nativeCardClick(
                    onSingleClick: {
                        QuickLookPreviewCoordinator.resignTextInputFocusIfNeeded()
                    },
                    onDoubleClick: {
                        QuickLookPreviewCoordinator.resignTextInputFocusIfNeeded()
                        QuickLookPreviewCoordinator.shared.presentQuickLook(
                            for: candidate,
                            anchorKey: "discover_sheet:\(candidate.uniqueKey)"
                        )
                    }
                )
                .background(Color(hex: candidate.primaryHexHint).opacity(0.14))
                .clipped()
                .help("按空格键或双击唤起系统快速查看无损原图（支持双指缩放与 ← / → 切换）")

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

                HStack(spacing: 8) {
                    if let pageURL = URL(string: candidate.sourcePageUrl) {
                        Button {
                            NSWorkspace.shared.open(pageURL)
                        } label: {
                            Label("原站作品页", systemImage: "safari")
                        }
                        .fixedSize()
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
                            Label("作者主页 (\(dest.siteDisplayName))", systemImage: "arrow.up.right.square")
                        }
                        .fixedSize()
                    }

                    Spacer(minLength: 6)

                    Button {
                        withAnimation(AuraWallAnimation.pillMicro) {
                            coordinator.exploreSimilarStyle(for: candidate)
                        }
                        dismiss()
                    } label: {
                        Label("以此图找相似", systemImage: "point.3.connected.trianglepath.dotted")
                    }
                    .fixedSize()

                    Button {
                        coordinator.startDesktopTrial(for: candidate)
                    } label: {
                        Label("桌面试映", systemImage: "desktopcomputer")
                    }
                    .fixedSize()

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
                            Label("在图库查看", systemImage: "checkmark.circle.fill")
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(Color(red: 0.10, green: 0.65, blue: 0.33))
                        .fixedSize()
                    } else {
                        Button {
                            coordinator.saveRecommendationCandidate(candidate, markFavorite: false)
                            dismiss()
                        } label: {
                            Label("无损下载入库", systemImage: "arrow.down.circle.fill")
                        }
                        .buttonStyle(.borderedProminent)
                        .fixedSize()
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

            Text("每天固定时刻在后台自动生成 1 期每日特辑（保留 30 天，当天锁定）并串行同步更新 1 批猜你喜欢（保留 7 天）；若合盖睡眠则唤醒后自动补齐更新。")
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

            VStack(alignment: .leading, spacing: 4) {
                Text("每页固定 20 张（不足 20 张自动向前补齐）")
                    .font(.system(size: 11.5, weight: .medium))
                Text("持久化有效期：每日特辑 30 天 · 猜你喜欢 7 天 · 以图寻觅与搜原图 1 天")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.045)))

            Toggle("同步预缓存缩略图（点开零等待）", isOn: $coordinator.discoverPrewarmThumbnails)
                .font(.system(size: 12))
        }
        .padding(16)
        .frame(width: 326)
    }
}
