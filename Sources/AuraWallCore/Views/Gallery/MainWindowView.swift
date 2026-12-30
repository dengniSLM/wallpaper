import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: - 主管理窗口视图（现代分组导航边栏 + 画廊/规则/采集/设置 + 全局拖拽导入）

public struct MainWindowView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Bindable var coordinator: AppCoordinator

    @State private var isDropTargeted: Bool = false
    @State private var isShowingSidebar: Bool = true
    @State private var showingNewAlbumSheet: Bool = false
    @State private var newAlbumName: String = ""
    @State private var blockingNewAlbumToken: UUID? = nil

    public init(coordinator: AppCoordinator) {
        self.coordinator = coordinator
    }

    private var isGalleryMode: Bool {
        coordinator.isInGallerySection
    }

    public var body: some View {
        VStack(spacing: 0) {
            // 顶部贯穿全窗口的平整分隔线，与下方左右分栏垂直分割线严丝合缝直角正交，彻底消除 NavigationSplitView 左上角怪异半圆弧与点击热区错位
            Divider().opacity(colorScheme == .dark ? 0.88 : 0.65)

            HStack(spacing: 0) {
                if isShowingSidebar {
                    sidebarContent
                        .frame(width: 236)
                        .background(AuraWallSurfaceColors.sidebarBackground)

                    Divider().opacity(colorScheme == .dark ? 0.88 : 0.65)
                }

                detailContent
                    .frame(minWidth: 610, maxWidth: .infinity, maxHeight: .infinity)
                    .background(AuraWallSurfaceColors.canvasBackground)
            }
        }
        .background(AuraWallSurfaceColors.canvasBackground)
        .background(
            HighRefreshWindowConfigurator(
                appearanceMode: coordinator.appAppearanceMode,
                isRuntimeManaged: !coordinator.isInMemoryOnly
            )
            .frame(width: 0, height: 0)
        )
        .environment(\.appLogoStyle, coordinator.appLogoStyle)
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button {
                    withAnimation(.spring(response: 0.26, dampingFraction: 0.85)) {
                        isShowingSidebar.toggle()
                    }
                } label: {
                    Label("侧边栏", systemImage: "sidebar.leading")
                }
                .help("显示或隐藏左侧分类导航栏")
            }

            if #available(macOS 26.0, *) {
                ToolbarItem(placement: .primaryAction) {
                    ToolbarRotationCapsuleView(coordinator: coordinator)
                }
                .sharedBackgroundVisibility(.hidden)

                ToolbarSpacer(.fixed, placement: .primaryAction)

                ToolbarItem(placement: .primaryAction) {
                    ToolbarAppearanceCapsuleView(coordinator: coordinator)
                }
                .sharedBackgroundVisibility(.hidden)

                if isGalleryMode {
                    ToolbarSpacer(.fixed, placement: .primaryAction)

                    ToolbarItem(placement: .primaryAction) {
                        inspectorToggleToolbarButton
                    }
                }
            } else {
                ToolbarItem(placement: .primaryAction) {
                    ToolbarRotationCapsuleView(coordinator: coordinator)
                }

                ToolbarItem(placement: .primaryAction) {
                    ToolbarAppearanceCapsuleView(coordinator: coordinator)
                }

                if isGalleryMode {
                    ToolbarItem(placement: .primaryAction) {
                        inspectorToggleToolbarButton
                    }
                }
            }
        }
        // 设定黄金最小窗口尺寸 (236 左栏 + 668 画廊 + 296 检视器 = 1200)，配合流式换行从物理上杜绝任何边缘裁切
        .frame(minWidth: 1200, minHeight: 700)
        .overlay {
            // 全局拖拽导入高亮蒙层（零跨窗口 CABackdropLayer 阻塞）
            if isDropTargeted {
                ZStack {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(AuraWallSurfaceColors.canvasBackground.opacity(0.94))
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(style: StrokeStyle(lineWidth: 2.5, dash: [10, 6]))
                        .foregroundStyle(Color.accentColor)
                        .padding(16)

                    VStack(spacing: 12) {
                        AuraWallLogoView(size: 56)
                        Text("松开鼠标将壁纸或文件夹导入 AuraWall 图库")
                            .font(.system(size: 16, weight: .bold))
                        Text("将自动执行指纹去重、12 色系提取与离线 Vision 题材识别")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                }
                .ignoresSafeArea()
                .transition(.opacity)
            }
        }
        .overlay(alignment: .bottom) {
            // 底部全局轻提示胶囊（支持微缩封面预览、悬停暂停消失、内联撤回操作与单击关闭；当画廊底部存在多选合并浮栏时自动上移避让）
            if let message = coordinator.toastMessage {
                let hasBottomSelectionBar = isGalleryMode && coordinator.multiSelectedWallpaperIds.count >= 2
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
                .padding(.bottom, hasBottomSelectionBar ? 68 : 18)
                .animation(AuraWallAnimation.pillMicro, value: hasBottomSelectionBar)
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
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDroppedFileProviders(providers)
        }
        .onAppear {
            QuickLookPreviewCoordinator.shared.attach(to: coordinator)
            coordinator.applyAppLogoToRuntime()
        }
        .onChange(of: colorScheme) { _, _ in
            if coordinator.appLogoStyle == .followAppearance {
                coordinator.applyAppLogoToRuntime()
            }
        }
        .onDisappear {
            QuickLookPreviewCoordinator.shared.detach()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                let hasVisibleMainWin = NSApp?.windows.contains { win in
                    win.isVisible && win.canBecomeMain && win.level == .normal
                } ?? false
                if !hasVisibleMainWin {
                    coordinator.autoLockLocalR18OnMainWindowClosed()
                }
            }
        }
        .onChange(of: coordinator.selectedWallpaperId) { _, _ in
            QuickLookPreviewCoordinator.shared.syncWithCoordinatorState()
        }
        .onChange(of: coordinator.selectedSection) { _, _ in
            QuickLookPreviewCoordinator.shared.syncWithCoordinatorState()
        }
        .onChange(of: coordinator.galleryFilter) { _, _ in
            QuickLookPreviewCoordinator.shared.syncWithCoordinatorState()
        }
        .onChange(of: coordinator.showLocalR18InGallery) { _, _ in
            QuickLookPreviewCoordinator.shared.syncWithCoordinatorState()
        }
        .onChange(of: coordinator.discoverPreviewSelection) { _, _ in
            QuickLookPreviewCoordinator.shared.syncWithCoordinatorState()
        }
        .onChange(of: coordinator.inspectingDiscoverCandidate?.uniqueKey) { _, _ in
            QuickLookPreviewCoordinator.shared.syncWithCoordinatorState()
        }
        .onChange(of: coordinator.focusedDuplicateWallpaperId) { _, _ in
            QuickLookPreviewCoordinator.shared.syncWithCoordinatorState()
        }
        .onChange(of: coordinator.selectedCollectorWallpaperId) { _, _ in
            QuickLookPreviewCoordinator.shared.syncWithCoordinatorState()
        }
        .onChange(of: coordinator.manualMergeSheetGroup?.id) { _, _ in
            QuickLookPreviewCoordinator.shared.syncWithCoordinatorState()
        }
        .onChange(of: coordinator.searchingOriginalWallpaper?.id) { _, _ in
            QuickLookPreviewCoordinator.shared.syncWithCoordinatorState()
        }
        .sheet(isPresented: $showingNewAlbumSheet) {
            newAlbumDialog
                .onAppear {
                    blockingNewAlbumToken = QuickLookPreviewCoordinator.shared.pushBlockingModalSheet()
                }
                .onDisappear {
                    if let token = blockingNewAlbumToken {
                        QuickLookPreviewCoordinator.shared.popBlockingModalSheet(id: token)
                        blockingNewAlbumToken = nil
                    }
                }
        }
        .sheet(item: $coordinator.searchingOriginalWallpaper) { targetWP in
            OriginalSearchSheet(coordinator: coordinator, wallpaper: targetWP)
                .dismissSheetOnOutsideClick {
                    coordinator.searchingOriginalWallpaper = nil
                }
        }
        .sheet(item: $coordinator.manualMergeSheetGroup) { manualGroup in
            ManualDuplicateMergeSheet(coordinator: coordinator, group: manualGroup)
                .dismissSheetOnOutsideClick {
                    coordinator.manualMergeSheetGroup = nil
                }
        }
        .alert(
            coordinator.pendingMetadataMutation?.alertTitle ?? "确认变更",
            isPresented: Binding(
                get: { coordinator.pendingMetadataMutation != nil },
                set: { isPresented in
                    if !isPresented && coordinator.pendingMetadataMutation != nil {
                        coordinator.cancelPendingMetadataMutation()
                    }
                }
            ),
            presenting: coordinator.pendingMetadataMutation
        ) { mutation in
            Button(
                mutation.confirmButtonTitle,
                role: mutation.isDestructive ? .destructive : nil
            ) {
                coordinator.confirmMetadataMutation(mutation)
            }
            Button("取消", role: .cancel) {
                coordinator.cancelPendingMetadataMutation()
            }
        } message: { mutation in
            Text(mutation.alertMessage)
        }
    }

    private var inspectorToggleToolbarButton: some View {
        Button {
            withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
                coordinator.isShowingInspector.toggle()
            }
        } label: {
            Label("详情检视", systemImage: "sidebar.trailing")
                .foregroundStyle(coordinator.isShowingInspector ? Color.accentColor : Color.primary)
        }
        .help(coordinator.isShowingInspector ? "收起右侧壁纸详情检视面板" : "展开右侧壁纸详情检视面板")
    }

    private func selectSidebarSection(_ tag: AppCoordinator.SidebarSection) {
        let targetIsNonGallery: Bool = {
            switch tag {
            case .discover, .rulesEngine, .webCollector, .duplicateMerger, .settings:
                return true
            default:
                return false
            }
        }()
        withAnimation(targetIsNonGallery ? AuraWallAnimation.pillMicro : AuraWallAnimation.galleryFilter) {
            if tag == .duplicateMerger && coordinator.selectedSection != .duplicateMerger {
                coordinator.duplicateFocusWallpaperId = nil
            }
            coordinator.selectedSection = tag
        }
    }

    // MARK: - 左侧三段式智能导航边栏（顶部品牌铭牌 + 中部纯净图库滚动树 + 底部常驻工作台底座）

    private var sidebarBrandHeader: some View {
        HStack(spacing: 10) {
            AuraWallLogoView(size: 38)
                .shadow(
                    color: .black.opacity(colorScheme == .dark ? 0.38 : 0.14),
                    radius: colorScheme == .dark ? 4 : 3,
                    x: 0,
                    y: 1.5
                )

            VStack(alignment: .leading, spacing: 2) {
                Text("AuraWall")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Text("灵境壁纸管理与智能调度")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.top, 12)
        .padding(.bottom, 11)
    }

    private var sidebarContent: some View {
        VStack(spacing: 0) {
            // 顶部：常驻固定的灵境家族品牌徽标与定位副标题铭牌
            sidebarBrandHeader
            Divider().opacity(colorScheme == .dark ? 0.85 : 0.6)

            // 中部：专注图库浏览与目录/相册/题材分类的可滚动区
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    // 1. 图库核心概览与每日灵感推荐
                    VStack(alignment: .leading, spacing: 2) {
                        sidebarGroupHeader("图库")

                        sidebarCustomRow(
                            title: "灵感推荐",
                            icon: "sparkles",
                            color: Color.accentColor,
                            tag: .discover
                        ) {
                            let unread = coordinator.unreadDailyDiscoverBadgeCount
                            if unread > 0 {
                                let isSelected = (coordinator.selectedSection == .discover)
                                Text("今日 \(unread)")
                                    .font(.system(size: 9.5, weight: .bold, design: .rounded))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1)
                                    .background(
                                        Capsule().fill(isSelected ? Color.white.opacity(0.24) : Color.accentColor.opacity(0.16))
                                    )
                                    .foregroundStyle(isSelected ? .white : Color.accentColor)
                            }
                        }

                        sidebarRow(
                            title: "全部壁纸",
                            icon: "photo.on.rectangle.angled",
                            color: .secondary,
                            badge: coordinator.availableWallpaperCount,
                            tag: .allWallpapers
                        )
                        sidebarRow(
                            title: "我的收藏",
                            icon: "heart.fill",
                            color: coordinator.favoriteWallpaperCount > 0 ? .pink.opacity(0.85) : .secondary,
                            badge: coordinator.favoriteWallpaperCount,
                            tag: .favorites
                        )
                        sidebarRow(
                            title: "当前桌面使用中",
                            icon: "desktopcomputer",
                            color: coordinator.activeDesktopWallpaperIds.isEmpty ? .secondary : .green.opacity(0.85),
                            badge: coordinator.activeDesktopWallpaperIds.count,
                            tag: .activeOnDesktop
                        )
                        sidebarRow(
                            title: "采集入库图",
                            icon: "globe.asia.australia.fill",
                            color: .secondary,
                            badge: coordinator.recentWebWallpaperCount,
                            tag: .recentWeb
                        )
                        .contextMenu {
                            Button {
                                withAnimation(AuraWallAnimation.galleryFilter) {
                                    coordinator.showUnlinkedLocalWallpapers()
                                }
                            } label: {
                                Label("查看未关联出处壁纸 (\(coordinator.localUnlinkedWallpaperCount))", systemImage: "folder")
                            }

                            Button {
                                selectSidebarSection(.recentWeb)
                            } label: {
                                Label("查看采集入库图 (\(coordinator.recentWebWallpaperCount))", systemImage: "globe.asia.australia.fill")
                            }

                            Divider()

                            Button {
                                selectSidebarSection(.webCollector)
                            } label: {
                                Label("打开网页原图采集中心", systemImage: "arrow.down.circle")
                            }
                        }
                    }

                    // 2. 本地实时监听目录（提权上移 + 非空时标题内联刷新与添加 + 子目录树独立折叠）
                    VStack(alignment: .leading, spacing: 2) {
                        sidebarGroupHeader(
                            "本地目录",
                            secondaryActionIcon: coordinator.watchedFolders.isEmpty ? nil : "arrow.clockwise",
                            secondaryActionHelp: "立即扫描同步所有已启用的本地监听目录",
                            secondaryAction: coordinator.watchedFolders.isEmpty ? nil : {
                                coordinator.syncAllWatchedFolders(silent: false)
                            },
                            actionIcon: coordinator.watchedFolders.isEmpty ? nil : "folder.badge.plus",
                            actionHelp: "绑定本地实时监听文件夹（原位引用不占双倍空间）",
                            action: coordinator.watchedFolders.isEmpty ? nil : { openBindFolderPanel() }
                        )

                        if coordinator.watchedFolders.isEmpty {
                            SidebarEmptyHintButton(
                                icon: "folder.badge.plus",
                                title: "绑定监听文件夹..."
                            ) {
                                openBindFolderPanel()
                            }
                        } else {
                            ForEach(coordinator.watchedFolders, id: \.id) { folder in
                                watchedFolderTreeBlock(folder)
                            }
                        }
                    }

                    // 3. 我的相册（非空时标题内联新建 + 空状态单入口极简收纳）
                    VStack(alignment: .leading, spacing: 2) {
                        sidebarGroupHeader(
                            "我的相册",
                            actionIcon: coordinator.albums.isEmpty ? nil : "plus",
                            actionHelp: "新建固定壁纸相册",
                            action: coordinator.albums.isEmpty ? nil : {
                                newAlbumName = ""
                                showingNewAlbumSheet = true
                            }
                        )

                        if coordinator.albums.isEmpty {
                            SidebarEmptyHintButton(
                                icon: "plus.rectangle.on.rectangle",
                                title: "新建精选相册..."
                            ) {
                                newAlbumName = ""
                                showingNewAlbumSheet = true
                            }
                        } else {
                            ForEach(coordinator.albums, id: \.id) { album in
                                sidebarRow(
                                    title: album.name,
                                    icon: album.iconName,
                                    color: .secondary,
                                    badge: album.wallpaperIds.count,
                                    tag: .album(album.id)
                                )
                                .contextMenu {
                                    Button("删除相册", role: .destructive) {
                                        coordinator.deleteAlbum(album)
                                    }
                                }
                            }
                        }
                    }

                    // 4. 智能题材（移至滚动区末尾 + 自动隐藏 0 张空项 + 支持一键折叠降噪）
                    let counts = coordinator.styleCounts
                    let visibleStyles = WallpaperStyleCategory.allCases.filter { style in
                        (counts[style] ?? 0) > 0 || coordinator.selectedSection == .style(style)
                    }
                    if !visibleStyles.isEmpty {
                        VStack(alignment: .leading, spacing: 2) {
                            SidebarCollapsibleHeader(
                                title: "智能题材",
                                isExpanded: coordinator.isSidebarStylesExpanded,
                                collapsedSummary: "\(visibleStyles.count) 类"
                            ) {
                                withAnimation(.spring(response: 0.24, dampingFraction: 0.85)) {
                                    coordinator.isSidebarStylesExpanded.toggle()
                                }
                            }

                            if coordinator.isSidebarStylesExpanded {
                                ForEach(visibleStyles) { style in
                                    sidebarRow(
                                        title: style.rawValue,
                                        icon: style.iconName,
                                        color: .secondary,
                                        badge: counts[style] ?? 0,
                                        tag: .style(style)
                                    )
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.top, 10)
                .padding(.bottom, 12)
            }

            // 下部：常驻固定工作台与系统底座（不随上方图库目录滚动消失）
            sidebarPinnedFooter
        }
    }

    @ViewBuilder
    private func watchedFolderTreeBlock(_ folder: SourceFolderItem) -> some View {
        let subs = coordinator.subfolderCounts(for: folder.id)
        let hasSubs = !subs.isEmpty
        let isExpanded = coordinator.isFolderSubtreeExpanded(folder.id)

        SidebarFolderParentRow(
            title: folder.displayName,
            badge: folder.indexedCount,
            isSelected: coordinator.selectedSection == .folder(folder.id),
            hasSubfolders: hasSubs,
            isExpanded: isExpanded,
            onSelect: {
                selectSidebarSection(.folder(folder.id))
            },
            onToggleExpand: {
                withAnimation(.spring(response: 0.24, dampingFraction: 0.85)) {
                    coordinator.toggleFolderSubtreeExpanded(folder.id)
                }
            }
        )
        .contextMenu {
            Button("筛选此目录未关联出处壁纸") {
                withAnimation(AuraWallAnimation.galleryFilter) {
                    coordinator.selectedSection = .folder(folder.id)
                    coordinator.applySourcePlatformFilter([.local])
                }
            }
            Divider()
            Button("立即重新扫描同步") {
                coordinator.syncSingleWatchedFolder(folder, silent: false)
            }
            Button("在 Finder 中打开") {
                NSWorkspace.shared.open(URL(fileURLWithPath: folder.folderPath))
            }
            if hasSubs {
                Button(isExpanded ? "收起子文件夹" : "展开子文件夹") {
                    withAnimation(.spring(response: 0.24, dampingFraction: 0.85)) {
                        coordinator.toggleFolderSubtreeExpanded(folder.id)
                    }
                }
            }
            Divider()
            Button("解除监听绑定", role: .destructive) {
                coordinator.removeWatchedFolder(folder)
            }
        }

        if hasSubs && isExpanded {
            HStack(alignment: .top, spacing: 0) {
                // 垂直树状缩进导引细线，替代笨重占宽的转弯箭头图标
                Rectangle()
                    .fill(Color.primary.opacity(0.11))
                    .frame(width: 1)
                    .padding(.leading, 15)
                    .padding(.trailing, 5)
                    .padding(.vertical, 3)

                VStack(alignment: .leading, spacing: 1.5) {
                    ForEach(subs, id: \.name) { sub in
                        let subTag = AppCoordinator.SidebarSection.folderSubgroup(folder.id, sub.name)
                        SidebarNavRowButton(
                            title: sub.name,
                            icon: "folder",
                            iconColor: .secondary,
                            isSelected: coordinator.selectedSection == subTag,
                            compact: true,
                            action: { selectSidebarSection(subTag) }
                        ) {
                            sidebarCountPill(sub.count, isSelected: coordinator.selectedSection == subTag)
                        }
                        .contextMenu {
                            Button("筛选此子目录未关联出处壁纸") {
                                withAnimation(AuraWallAnimation.galleryFilter) {
                                    coordinator.selectedSection = subTag
                                    coordinator.applySourcePlatformFilter([.local])
                                }
                            }
                            Divider()
                            Button("立即重新扫描同步目录") {
                                coordinator.syncSingleWatchedFolder(folder, silent: false)
                            }
                        }
                    }
                }
            }
        }
    }

    private var sidebarPinnedFooter: some View {
        VStack(alignment: .leading, spacing: 6) {
            Divider().opacity(0.6)

            VStack(alignment: .leading, spacing: 2) {
                sidebarCustomRow(
                    title: "智能条件规则",
                    icon: "bolt.badge.clock.fill",
                    color: .secondary,
                    tag: .rulesEngine
                ) {
                    let isSmartActive = !coordinator.isEnginePaused && coordinator.rotationSourceMode == .smartRules
                    Circle()
                        .fill(
                            coordinator.isEnginePaused
                            ? Color.orange
                            : (isSmartActive ? Color.green : Color.secondary.opacity(0.38))
                        )
                        .frame(width: 7, height: 7)
                        .help(
                            coordinator.isEnginePaused
                            ? "自动轮播已暂停"
                            : (isSmartActive ? "智能条件规则引擎运行中" : "当前处于直连列表轮播模式")
                        )
                }

                sidebarCustomRow(
                    title: "网页原图采集",
                    icon: "arrow.down.circle.fill",
                    color: .secondary,
                    tag: .webCollector
                ) {
                    let activeJobs = coordinator.downloadTasks.filter {
                        $0.status == .resolving || $0.status == .downloading || $0.status == .analyzing
                    }.count
                    if activeJobs > 0 {
                        let isSelected = (coordinator.selectedSection == .webCollector)
                        Text("\(activeJobs)")
                            .font(.system(size: 10, weight: .bold, design: .rounded))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(
                                Capsule().fill(isSelected ? Color.white.opacity(0.24) : Color.accentColor)
                            )
                            .foregroundStyle(.white)
                    }
                }

                sidebarCustomRow(
                    title: "重复图片合并",
                    icon: "square.on.square",
                    color: .secondary,
                    tag: .duplicateMerger
                ) {
                    let dupCount = coordinator.duplicateGroups.count
                    if dupCount > 0 {
                        let isSelected = (coordinator.selectedSection == .duplicateMerger)
                        Text("\(dupCount)")
                            .font(.system(size: 10, weight: .bold, design: .rounded))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(
                                Capsule().fill(isSelected ? Color.white.opacity(0.24) : Color.orange.opacity(0.88))
                            )
                            .foregroundStyle(.white)
                    }
                }
            }
            .padding(.horizontal, 8)

            // 底部双胶囊系统栏：左侧「应用设置」（去除误导数字徽章）+ 右侧「已屏蔽」
            HStack(spacing: 6) {
                SidebarFooterPillButton(
                    title: "应用设置",
                    icon: "gearshape.fill",
                    badge: nil,
                    isSelected: coordinator.selectedSection == .settings,
                    expandsHorizontally: true
                ) {
                    selectSidebarSection(.settings)
                }

                SidebarFooterPillButton(
                    title: "已屏蔽",
                    icon: "eye.slash.fill",
                    badge: coordinator.blockedWallpaperCount > 0 ? coordinator.blockedWallpaperCount : nil,
                    isSelected: coordinator.selectedSection == .blocked,
                    expandsHorizontally: false
                ) {
                    selectSidebarSection(.blocked)
                }
                .help("查看已屏蔽不再参与轮播的壁纸")
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 9)
        }
        .background(Color.primary.opacity(0.016))
    }

    // MARK: - 右侧主内容动态分发

    @ViewBuilder
    private var detailContent: some View {
        switch coordinator.selectedSection {
        case .discover:
            DiscoverView(coordinator: coordinator)
        case .rulesEngine:
            RulesManagerView(coordinator: coordinator)
        case .webCollector:
            WebCollectorView(coordinator: coordinator)
        case .duplicateMerger:
            DuplicateMergeView(coordinator: coordinator)
        case .settings:
            SettingsView(coordinator: coordinator, onRequestBindFolder: openBindFolderPanel)
        default:
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    FilterToolbarView(coordinator: coordinator)
                    WallpaperGridView(
                        coordinator: coordinator,
                        onRequestImportFiles: openImportImagesPanel,
                        onRequestBindFolder: openBindFolderPanel
                    )
                }
                .frame(minWidth: 560, maxWidth: .infinity, maxHeight: .infinity)
                .clipped()

                if coordinator.isShowingInspector {
                    WallpaperInspectorView(coordinator: coordinator)
                }
            }
        }
    }

    private func sidebarGroupHeader(
        _ title: String,
        secondaryActionIcon: String? = nil,
        secondaryActionHelp: String? = nil,
        secondaryAction: (() -> Void)? = nil,
        actionIcon: String? = nil,
        actionHelp: String? = nil,
        action: (() -> Void)? = nil
    ) -> some View {
        HStack(spacing: 4) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)

            Spacer(minLength: 4)

            if let secondaryActionIcon, let secondaryAction {
                SidebarHeaderIconButton(
                    icon: secondaryActionIcon,
                    helpText: secondaryActionHelp ?? title,
                    action: secondaryAction
                )
            }

            if let actionIcon, let action {
                SidebarHeaderIconButton(icon: actionIcon, helpText: actionHelp ?? title, action: action)
            }
        }
        .padding(.horizontal, 8)
        .padding(.bottom, 2)
    }

    private func sidebarCountPill(_ count: Int, isSelected: Bool) -> some View {
        Text("\(count)")
            .font(.system(size: 10, weight: .medium, design: .rounded))
            .foregroundStyle(isSelected ? .white : .secondary)
            .padding(.horizontal, 5.5)
            .padding(.vertical, 1)
            .background(
                Capsule()
                    .fill(isSelected ? Color.white.opacity(0.22) : Color.primary.opacity(0.065))
            )
    }

    private func sidebarRow(
        title: String,
        icon: String,
        color: Color,
        badge: Int,
        tag: AppCoordinator.SidebarSection
    ) -> some View {
        sidebarCustomRow(title: title, icon: icon, color: color, tag: tag) {
            if badge > 0 {
                sidebarCountPill(badge, isSelected: coordinator.selectedSection == tag)
            }
        }
    }

    private func sidebarCustomRow<Trailing: View>(
        title: String,
        icon: String,
        color: Color,
        tag: AppCoordinator.SidebarSection,
        @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        SidebarNavRowButton(
            title: title,
            icon: icon,
            iconColor: color,
            isSelected: coordinator.selectedSection == tag,
            compact: false,
            action: { selectSidebarSection(tag) },
            trailing: trailing
        )
    }

    // MARK: - 新建相册弹窗与文件选择面板

    private var newAlbumDialog: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("新建固定壁纸相册")
                .font(.system(size: 15, weight: .bold))
            TextField("输入相册名称，例如：深夜工作精选 / 最爱动漫插画", text: $newAlbumName)
                .textFieldStyle(.roundedBorder)
                .onSubmit {
                    if !newAlbumName.trimmingCharacters(in: .whitespaces).isEmpty {
                        coordinator.createAlbum(name: newAlbumName)
                        showingNewAlbumSheet = false
                    }
                }
            HStack {
                Spacer()
                Button("取消") { showingNewAlbumSheet = false }
                Button("创建") {
                    coordinator.createAlbum(name: newAlbumName)
                    showingNewAlbumSheet = false
                }
                .buttonStyle(.borderedProminent)
                .disabled(newAlbumName.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 360)
        .dismissSheetOnOutsideClick {
            showingNewAlbumSheet = false
        }
    }

    public func openImportImagesPanel() {
        coordinator.presentImportImagesPanel()
    }

    public func openBindFolderPanel() {
        coordinator.presentBindFolderPanel()
    }

    private func handleDroppedFileProviders(_ providers: [NSItemProvider]) -> Bool {
        guard !providers.isEmpty else { return false }
        for provider in providers {
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                if let data = item as? Data,
                   let url = URL(dataRepresentation: data, relativeTo: nil) {
                    Task { @MainActor in
                        coordinator.importURLsToManagedLibrary([url])
                    }
                }
            }
        }
        return true
    }
}

// MARK: - 侧边栏高质感微交互子组件（悬停高亮、折叠目录树与底部固定底座胶囊）

private struct SidebarNavRowButton<Trailing: View>: View {
    let title: String
    let icon: String
    let iconColor: Color
    let isSelected: Bool
    let compact: Bool
    let action: () -> Void
    let trailing: Trailing

    @State private var isHovering: Bool = false

    init(
        title: String,
        icon: String,
        iconColor: Color,
        isSelected: Bool,
        compact: Bool,
        action: @escaping () -> Void,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.title = title
        self.icon = icon
        self.iconColor = iconColor
        self.isSelected = isSelected
        self.compact = compact
        self.action = action
        self.trailing = trailing()
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: compact ? 6.5 : 7.5) {
                Image(systemName: icon)
                    .font(.system(size: compact ? 11 : 12, weight: .medium))
                    .foregroundStyle(isSelected ? .white : iconColor)
                    .frame(width: compact ? 15 : 17)

                Text(title)
                    .font(.system(size: compact ? 12 : 12.5, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? .white : .primary)
                    .lineLimit(1)

                Spacer(minLength: 4)

                trailing
            }
            .padding(.horizontal, 8)
            .padding(.vertical, compact ? 4.5 : 5.5)
            .background(
                RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                    .fill(
                        isSelected
                        ? Color.accentColor
                        : (isHovering ? Color.primary.opacity(0.055) : Color.clear)
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
    }
}

private struct SidebarFolderParentRow: View {
    let title: String
    let badge: Int
    let isSelected: Bool
    let hasSubfolders: Bool
    let isExpanded: Bool
    let onSelect: () -> Void
    let onToggleExpand: () -> Void

    @State private var isHoveringRow: Bool = false
    @State private var isHoveringChevron: Bool = false

    var body: some View {
        HStack(spacing: 1.5) {
            if hasSubfolders {
                Button(action: onToggleExpand) {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(isSelected ? .white.opacity(0.9) : .secondary)
                        .frame(width: 14, height: 22)
                        .background(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(
                                    isHoveringChevron
                                    ? (isSelected ? Color.white.opacity(0.18) : Color.primary.opacity(0.08))
                                    : Color.clear
                                )
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { isHoveringChevron = $0 }
                .help(isExpanded ? "收起子文件夹" : "展开子文件夹")
            }

            Button(action: onSelect) {
                HStack(spacing: 5.5) {
                    Image(systemName: "folder.fill")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(isSelected ? .white : Color.accentColor.opacity(0.82))
                        .frame(width: 15)

                    Text(title)
                        .font(.system(size: 12.5, weight: isSelected ? .semibold : .regular))
                        .foregroundStyle(isSelected ? .white : .primary)
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    if badge > 0 {
                        Text("\(badge)")
                            .font(.system(size: 10, weight: .medium, design: .rounded))
                            .foregroundStyle(isSelected ? .white : .secondary)
                            .padding(.horizontal, 5.5)
                            .padding(.vertical, 1)
                            .background(
                                Capsule()
                                    .fill(isSelected ? Color.white.opacity(0.22) : Color.primary.opacity(0.065))
                            )
                    }
                }
                .padding(.vertical, 5.5)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.leading, hasSubfolders ? 3 : 8)
        .padding(.trailing, 8)
        .background(
            RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                .fill(
                    isSelected
                    ? Color.accentColor
                    : (isHoveringRow ? Color.primary.opacity(0.055) : Color.clear)
                )
        )
        .onHover { isHoveringRow = $0 }
    }
}

private struct SidebarHeaderIconButton: View {
    let icon: String
    let helpText: String
    let action: () -> Void

    @State private var isHovering: Bool = false

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(isHovering ? Color.primary : Color.secondary)
                .frame(width: 20, height: 18)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(isHovering ? Color.primary.opacity(0.09) : Color.clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .help(helpText)
    }
}

private struct SidebarCollapsibleHeader: View {
    let title: String
    let isExpanded: Bool
    let collapsedSummary: String
    let onToggle: () -> Void

    @State private var isHovering: Bool = false

    var body: some View {
        Button(action: onToggle) {
            HStack(spacing: 4) {
                Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 11)

                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(isHovering ? .primary : .secondary)

                Spacer(minLength: 4)

                if !isExpanded {
                    Text(collapsedSummary)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(
                RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                    .fill(isHovering ? Color.primary.opacity(0.05) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .help(isExpanded ? "点击收起「\(title)」分组" : "点击展开「\(title)」分组")
    }
}

private struct SidebarEmptyHintButton: View {
    let icon: String
    let title: String
    let action: () -> Void

    @State private var isHovering: Bool = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 11))
                Text(title)
                    .font(.system(size: 11.5))
                Spacer(minLength: 2)
            }
            .foregroundStyle(isHovering ? .primary : .secondary)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isHovering ? Color.primary.opacity(0.05) : Color.primary.opacity(0.024))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(style: StrokeStyle(lineWidth: 0.8, dash: [4, 3]))
                    .foregroundStyle(Color.primary.opacity(0.14))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
    }
}

private struct SidebarFooterPillButton: View {
    let title: String
    let icon: String
    let badge: Int?
    let isSelected: Bool
    let expandsHorizontally: Bool
    let action: () -> Void

    @State private var isHovering: Bool = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(isSelected ? .white : .secondary)

                Text(title)
                    .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? .white : .primary.opacity(0.88))
                    .lineLimit(1)

                if let badge, badge > 0 {
                    Text("\(badge)")
                        .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(isSelected ? .white : .secondary)
                        .padding(.horizontal, 4.5)
                        .padding(.vertical, 0.5)
                        .background(
                            Capsule()
                                .fill(isSelected ? Color.white.opacity(0.22) : Color.primary.opacity(0.08))
                        )
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .frame(maxWidth: expandsHorizontally ? .infinity : nil, alignment: .center)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(
                        isSelected
                        ? Color.accentColor
                        : (isHovering ? Color.primary.opacity(0.085) : Color.primary.opacity(0.045))
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(
                        isSelected ? Color.clear : Color.primary.opacity(0.07),
                        lineWidth: 1
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize(horizontal: !expandsHorizontally, vertical: false)
        .onHover { isHovering = $0 }
    }
}
