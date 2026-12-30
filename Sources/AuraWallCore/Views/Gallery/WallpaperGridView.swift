import SwiftUI
import AppKit

// MARK: - 画廊主动筛选/排序查询过渡签名与懒加载补位追踪器

struct GalleryQueryAnimationToken: Equatable {
    let section: AppCoordinator.SidebarSection
    let filter: SmartFilterCriteria
    let sortOrder: AppCoordinator.SortOrder
    let randomRevision: UInt64
    let cardAspectRatio: CGFloat
    let effectiveMinWidth: Double
}

@MainActor
final class GalleryFilterTransitionTracker {
    private var lastToken: GalleryQueryAnimationToken?
    private(set) var lastTransitionTimestamp: CFAbsoluteTime = 0

    /// 同步比对画廊查询签名；首次挂载仅记录基准不触发入场动画，后续主动筛选/排序切换时开启短暂补位过渡窗口
    func updateIfNeeded(token: GalleryQueryAnimationToken) {
        guard let previous = lastToken else {
            lastToken = token
            return
        }
        if previous != token {
            lastToken = token
            lastTransitionTimestamp = CFAbsoluteTimeGetCurrent()
        }
    }

    /// 当前是否正处于筛选/排序切换引发的新卡片补位挂载窗口期内（180ms 内按需实例化的新卡片执行柔和微上浮缩放，日常滚轮滑动恒为 false 零动画直出）
    func shouldAnimateNewCardMount(now: CFAbsoluteTime = CFAbsoluteTimeGetCurrent()) -> Bool {
        guard lastTransitionTimestamp > 0 else { return false }
        return (now - lastTransitionTimestamp) < 0.18
    }
}

// MARK: - 高性能虚拟化壁纸画廊网格视图

public struct WallpaperGridView: View {
    @Bindable var coordinator: AppCoordinator
    public var onRequestImportFiles: () -> Void
    public var onRequestBindFolder: () -> Void

    @State private var transitionTracker = GalleryFilterTransitionTracker()
    @State private var showingBatchDeleteConfirm = false

    public init(
        coordinator: AppCoordinator,
        onRequestImportFiles: @escaping () -> Void,
        onRequestBindFolder: @escaping () -> Void
    ) {
        self.coordinator = coordinator
        self.onRequestImportFiles = onRequestImportFiles
        self.onRequestBindFolder = onRequestBindFolder
    }

    public var body: some View {
        let items = coordinator.filteredWallpapers
        let effectiveMinW = coordinator.effectiveGridCardMinWidth
        let cardAspect = coordinator.galleryCardAspectRatio
        let queryToken = GalleryQueryAnimationToken(
            section: coordinator.selectedSection,
            filter: coordinator.galleryFilter,
            sortOrder: coordinator.sortOrder,
            randomRevision: coordinator.randomSortRevision,
            cardAspectRatio: cardAspect,
            effectiveMinWidth: effectiveMinW
        )
        let _ = transitionTracker.updateIfNeeded(token: queryToken)

        ZStack {
            if items.isEmpty {
                emptyStateView
                    .transition(.opacity.combined(with: .scale(scale: 0.97)))
            } else {
                ScrollViewReader { scrollProxy in
                    ScrollView {
                        let selectedId = coordinator.selectedWallpaperId
                        let multiSelectedIds = coordinator.multiSelectedWallpaperIds
                        let activeDesktopIds = coordinator.activeDesktopWallpaperIds
                        let deletingModes = coordinator.deletingWallpaperModes
                        let restoredIds = coordinator.recentlyRestoredWallpaperIds
                        let columns = [
                            GridItem(.adaptive(minimum: effectiveMinW, maximum: effectiveMinW * 1.48), spacing: 16)
                        ]
                        LazyVGrid(columns: columns, spacing: 18) {
                            ForEach(items, id: \.id) { item in
                                WallpaperCardView(
                                    item: item,
                                    cardAspectRatio: cardAspect,
                                    cardMinWidth: effectiveMinW,
                                    isSelected: selectedId == item.id,
                                    isMultiSelected: multiSelectedIds.contains(item.id),
                                    isActiveOnDesktop: activeDesktopIds.contains(item.id),
                                    deletingMode: deletingModes[item.id],
                                    isRecentlyRestored: restoredIds.contains(item.id),
                                    coordinator: coordinator,
                                    transitionTracker: transitionTracker,
                                    onRequestBatchDelete: {
                                        showingBatchDeleteConfirm = true
                                    }
                                )
                                .equatable()
                                .id(item.id)
                                .transition(
                                    .asymmetric(
                                        insertion: .opacity.combined(with: .scale(scale: 0.88)),
                                        removal: .opacity.combined(with: .scale(scale: 0.86))
                                    )
                                )
                            }
                        }
                        .background {
                            GridContainerWidthProbe { width in
                                coordinator.measuredGalleryGridInnerWidth = width
                            }
                        }
                        .padding(.horizontal, 18)
                        .padding(.top, 18)
                        .padding(.bottom, multiSelectedIds.count >= 2 ? 76 : 18)
                        .animation(AuraWallAnimation.galleryFilter, value: queryToken)
                        .animation(AuraWallAnimation.cardDeletionReflow, value: coordinator.galleryLayoutAnimationRevision)
                    }
                    .onChange(of: coordinator.keyboardScrollTargetToken) { _, _ in
                        if let targetId = coordinator.selectedWallpaperId {
                            withAnimation(AuraWallAnimation.pillMicro) {
                                scrollProxy.scrollTo(targetId)
                            }
                        }
                    }
                }
                .transition(.opacity)
            }
        }
        .overlay(alignment: .bottom) {
            if coordinator.multiSelectedWallpaperIds.count >= 2 {
                multiSelectMergeFloatingBar
                    .padding(.bottom, 16)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(AuraWallAnimation.galleryFilter, value: items.isEmpty)
        .animation(AuraWallAnimation.pillMicro, value: coordinator.multiSelectedWallpaperIds.count >= 2)
        .alert(
            "确认将所选 \(multiSelectedWallpapers.count) 张壁纸移至废纸篓？",
            isPresented: $showingBatchDeleteConfirm
        ) {
            let targets = multiSelectedWallpapers
            Button("删除并移至废纸篓", role: .destructive) {
                coordinator.deleteWallpapersAnimated(targets, moveFilesToTrash: true)
            }
            if !targets.isEmpty && targets.allSatisfy({ $0.storageType == .external }) {
                Button("仅从图库移除引用（保留原文件）") {
                    coordinator.deleteWallpapersAnimated(targets, moveFilesToTrash: false)
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            let targets = multiSelectedWallpapers
            let externalCount = targets.filter { $0.storageType == .external }.count
            let totalBytes = targets.reduce(Int64(0)) { $0 + max(0, $1.fileSizeBytes) }
            let sizeStr = ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)
            if externalCount > 0 {
                Text("所选壁纸中包含 \(externalCount) 张外部监听目录的原文件，删除后原图片文件将一并移入 macOS 废纸篓（预计释放 \(sizeStr)，随时可从废纸篓放回还原，已有收藏与标签记忆将自动保全）。")
            } else {
                Text("所选 \(targets.count) 张壁纸文件将安全移入 macOS 废纸篓（预计释放 \(sizeStr)）。")
            }
        }
    }

    private var multiSelectedWallpapers: [WallpaperItem] {
        let ids = coordinator.multiSelectedWallpaperIds
        guard !ids.isEmpty else { return [] }
        return coordinator.wallpapers.filter { ids.contains($0.id) }
    }

    private var multiSelectMergeFloatingBar: some View {
        let count = coordinator.multiSelectedWallpaperIds.count
        return HStack(spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(Color.accentColor)
                Text("已多选 \(count) 张壁纸")
                    .font(.system(size: 12.5, weight: .bold))
            }

            Divider()
                .frame(height: 16)

            Button {
                coordinator.presentManualMergeForMultiSelection()
            } label: {
                Label("对比并无损合并", systemImage: "arrow.triangle.merge")
                    .font(.system(size: 12, weight: .semibold))
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)

            Button(role: .destructive) {
                showingBatchDeleteConfirm = true
            } label: {
                Label("移至废纸篓", systemImage: "trash")
                    .font(.system(size: 12, weight: .medium))
            }
            .buttonStyle(.bordered)
            .tint(.red)
            .controlSize(.small)

            Button {
                withAnimation(AuraWallAnimation.pillMicro) {
                    coordinator.clearMultiSelection()
                }
            } label: {
                Text("取消多选")
                    .font(.system(size: 12))
            }
            .controlSize(.small)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .background(
            Capsule()
                .fill(AuraWallSurfaceColors.elevatedCardBackground)
        )
        .overlay(
            Capsule()
                .strokeBorder(Color.accentColor.opacity(0.45), lineWidth: 1.3)
        )
    }

    // MARK: - 精美空状态引导页

    private var emptyStateView: some View {
        VStack(spacing: 18) {
            Spacer()
            ZStack {
                Circle()
                    .fill(Color.accentColor.opacity(0.12))
                    .frame(width: 84, height: 84)
                Image(systemName: coordinator.galleryFilter.isEmpty ? "photo.on.rectangle.angled" : "line.3.horizontal.decrease.circle")
                    .font(.system(size: 36, weight: .light))
                    .foregroundStyle(Color.accentColor)
            }

            if !coordinator.galleryFilter.isEmpty {
                Text("没有匹配当前筛选条件的壁纸")
                    .font(.system(size: 17, weight: .semibold))
                Text("当前已启用：\(coordinator.galleryFilter.summaryDescription)")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                Button("清空所有筛选条件") {
                    withAnimation(AuraWallAnimation.galleryFilter) {
                        coordinator.galleryFilter = SmartFilterCriteria()
                    }
                }
                .buttonStyle(.borderedProminent)
            } else if let pendingFolder = coordinator.watchedFolders.first(where: { $0.isEnabled && $0.indexedCount == 0 }) {
                Text("等待访问本地图片库「\(pendingFolder.displayName)」")
                    .font(.system(size: 18, weight: .semibold))
                Text("路径：\(pendingFolder.folderPath)\n若 macOS 弹出“访问 OneDrive/文件夹权限”提示框请点击「允许」，或点击下方按钮在访达面板中一键确认授权并同步。")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 500)

                HStack(spacing: 12) {
                    Button {
                        coordinator.authorizeAndSyncFolder(pendingFolder)
                    } label: {
                        Label("一键确认授权并同步图库", systemImage: "checkmark.shield.fill")
                    }
                    .buttonStyle(.borderedProminent)

                    Button {
                        coordinator.syncSingleWatchedFolder(pendingFolder, silent: false)
                    } label: {
                        Label("已点允许，立即重新扫描", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(.bordered)
                }
                .padding(.top, 4)
            } else {
                Text("开始构建你的专属灵感壁纸图库")
                    .font(.system(size: 18, weight: .semibold))
                Text("可直接将本地图片或文件夹拖拽至窗口内，绑定已有壁纸目录实时监听，或一键生成内置 4K 演示壁纸集")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 460)

                HStack(spacing: 12) {
                    Button {
                        onRequestBindFolder()
                    } label: {
                        Label("绑定本地监听文件夹", systemImage: "folder.badge.gearshape")
                    }
                    .buttonStyle(.borderedProminent)

                    Button {
                        onRequestImportFiles()
                    } label: {
                        Label("导入图片文件", systemImage: "square.and.arrow.down")
                    }
                    .buttonStyle(.bordered)

                    Button {
                        coordinator.importBuiltInDemoWallpapers(applyFirstToDesktop: false)
                    } label: {
                        Label("生成精选 4K 演示集", systemImage: "wand.and.stars")
                    }
                    .buttonStyle(.bordered)
                }
                .padding(.top, 4)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - 单张壁纸高质感微交互卡片（零 GeometryReader 单次布局 + 滚动悬停防抖 + Equatable 差量跳过）

struct WallpaperCardView: View, Equatable {
    let item: WallpaperItem
    let cardAspectRatio: CGFloat
    var cardMinWidth: CGFloat
    let isSelected: Bool
    var isMultiSelected: Bool
    let isActiveOnDesktop: Bool
    var deletingMode: DeletingWallpaperVisualMode?
    var isRecentlyRestored: Bool
    let coordinator: AppCoordinator
    var forceHoverState: Bool
    var transitionTracker: GalleryFilterTransitionTracker?
    var onRequestBatchDelete: (() -> Void)?

    @State private var isHovering = false
    @State private var hoverDebounceTask: Task<Void, Never>? = nil
    @State private var hasEntered: Bool

    @MainActor
    init(
        item: WallpaperItem,
        cardAspectRatio: CGFloat,
        cardMinWidth: CGFloat = 240,
        isSelected: Bool,
        isMultiSelected: Bool = false,
        isActiveOnDesktop: Bool,
        deletingMode: DeletingWallpaperVisualMode? = nil,
        isRecentlyRestored: Bool = false,
        coordinator: AppCoordinator,
        forceHoverState: Bool = false,
        transitionTracker: GalleryFilterTransitionTracker? = nil,
        onRequestBatchDelete: (() -> Void)? = nil
    ) {
        self.item = item
        self.cardAspectRatio = cardAspectRatio
        self.cardMinWidth = cardMinWidth
        self.isSelected = isSelected
        self.isMultiSelected = isMultiSelected
        self.isActiveOnDesktop = isActiveOnDesktop
        self.deletingMode = deletingMode
        self.isRecentlyRestored = isRecentlyRestored
        self.coordinator = coordinator
        self.forceHoverState = forceHoverState
        self.transitionTracker = transitionTracker
        self.onRequestBatchDelete = onRequestBatchDelete
        let animateMount = transitionTracker?.shouldAnimateNewCardMount() ?? false
        self._hasEntered = State(initialValue: !animateMount)
    }

    static func == (lhs: WallpaperCardView, rhs: WallpaperCardView) -> Bool {
        lhs.item.id == rhs.item.id &&
        lhs.isSelected == rhs.isSelected &&
        lhs.isMultiSelected == rhs.isMultiSelected &&
        lhs.isActiveOnDesktop == rhs.isActiveOnDesktop &&
        lhs.deletingMode == rhs.deletingMode &&
        lhs.isRecentlyRestored == rhs.isRecentlyRestored &&
        lhs.cardAspectRatio == rhs.cardAspectRatio &&
        lhs.cardMinWidth == rhs.cardMinWidth &&
        lhs.forceHoverState == rhs.forceHoverState &&
        lhs.item.fileHash == rhs.item.fileHash &&
        lhs.item.isFavorite == rhs.item.isFavorite &&
        lhs.item.primaryHex == rhs.item.primaryHex &&
        lhs.item.paletteHexList == rhs.item.paletteHexList &&
        lhs.item.displayTitle == rhs.item.displayTitle &&
        lhs.item.authorName == rhs.item.authorName &&
        lhs.item.authorId == rhs.item.authorId &&
        lhs.item.styleCategoryRaw == rhs.item.styleCategoryRaw &&
        lhs.item.sourcePlatformRaw == rhs.item.sourcePlatformRaw &&
        lhs.item.aspectCategoryRaw == rhs.item.aspectCategoryRaw &&
        lhs.item.resolutionTierRaw == rhs.item.resolutionTierRaw &&
        lhs.item.contentRatingRaw == rhs.item.contentRatingRaw &&
        lhs.item.isRatingManuallyOverridden == rhs.item.isRatingManuallyOverridden &&
        lhs.item.focalPointX == rhs.item.focalPointX &&
        lhs.item.focalPointY == rhs.item.focalPointY &&
        lhs.item.isFocalPointManuallyOverridden == rhs.item.isFocalPointManuallyOverridden
    }

    private var effectiveHovering: Bool {
        (isHovering || forceHoverState) && deletingMode == nil
    }

    private var isDeleting: Bool {
        deletingMode != nil
    }

    @ViewBuilder
    private func cardDissolveOverlay(for mode: DeletingWallpaperVisualMode) -> some View {
        let tintColor: Color = (mode == .moveToTrash)
            ? Color(hex: "#EF4444")
            : Color(hex: "#6366F1")
        let iconName: String = (mode == .moveToTrash) ? "trash.fill" : "minus.circle.fill"

        ZStack {
            LinearGradient(
                colors: [
                    tintColor.opacity(0.24),
                    Color.black.opacity(0.32)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            ZStack {
                Circle()
                    .fill(.ultraThinMaterial)
                    .frame(width: 40, height: 40)
                    .overlay(
                        Circle()
                            .fill(tintColor.opacity(0.82))
                    )
                    .overlay(
                        Circle()
                            .strokeBorder(Color.white.opacity(0.34), lineWidth: 1)
                    )
                Image(systemName: iconName)
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.white)
            }
            .shadow(color: tintColor.opacity(0.36), radius: 10, x: 0, y: 3)
        }
        .transition(.opacity)
    }

    private func handleImageAreaSingleClick() {
        // 单击图片时若此前焦点停留在搜索框或检视器输入框，自动释放光标以便紧接着按空格直接预览
        QuickLookPreviewCoordinator.resignTextInputFocusIfNeeded()
        let isCommandDown = NativeCardClickCoordinator.shared.activeEventModifierFlags
            .union(NSEvent.modifierFlags)
            .contains(.command)
        withAnimation(.spring(response: 0.24, dampingFraction: 0.85)) {
            if isCommandDown {
                coordinator.toggleMultiSelectWallpaper(item)
            } else {
                if !coordinator.multiSelectedWallpaperIds.isEmpty {
                    coordinator.clearMultiSelection()
                }
                coordinator.selectedWallpaperId = item.id
            }
            if !coordinator.isShowingInspector {
                coordinator.isShowingInspector = true
            }
        }
    }

    private func handleImageAreaDoubleClick() {
        QuickLookPreviewCoordinator.resignTextInputFocusIfNeeded()
        coordinator.applyWallpaperManually(item)
    }

    private var cardBorderColor: Color {
        if let deletingMode {
            return deletingMode == .moveToTrash
                ? Color(hex: "#EF4444").opacity(0.65)
                : Color(hex: "#6366F1").opacity(0.65)
        }
        if isRecentlyRestored || isSelected || isMultiSelected {
            return Color.accentColor
        }
        if isActiveOnDesktop {
            return Color.green.opacity(0.75)
        }
        return effectiveHovering ? Color.primary.opacity(0.22) : Color.primary.opacity(0.09)
    }

    private var cardBorderLineWidth: CGFloat {
        if isDeleting || isRecentlyRestored || isSelected || isMultiSelected {
            return 2.5
        }
        return isActiveOnDesktop ? 1.8 : 1.0
    }

    private var cardPreviewBox: some View {
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        let clippedThumb = Color.clear
            .aspectRatio(cardAspectRatio, contentMode: .fit)
            .overlay {
                AsyncThumbnailView(
                    fileURL: item.fileURL,
                    fileHash: item.fileHash,
                    primaryHex: item.primaryHex,
                    tier: .grid,
                    contentMode: .fill,
                    focalPoint: item.resolvedFocalPoint
                )
                .scaleEffect(isDeleting ? 0.94 : (effectiveHovering ? 1.035 : 1.0))
                .saturation(isDeleting ? 0.35 : 1.0)
                .blur(radius: isDeleting ? 4.5 : 0)
                .allowsHitTesting(false)
            }
            .overlay {
                if let deletingMode {
                    cardDissolveOverlay(for: deletingMode)
                        .allowsHitTesting(false)
                } else {
                    cardBadgeAndHoverOverlay
                }
            }
            .clipped()
            .clipShape(shape)
            .contentShape(shape)

        return clippedThumb
            .background {
                if isSelected {
                    QuickLookSelectedCardAnchor(wallpaperId: item.id)
                }
            }
            .nativeCardClick(
                identifier: "gallery.card.\(item.id.uuidString)",
                onSingleClick: {
                    handleImageAreaSingleClick()
                },
                onDoubleClick: {
                    handleImageAreaDoubleClick()
                }
            )
            .overlay(
                shape
                    .strokeBorder(cardBorderColor, lineWidth: cardBorderLineWidth)
                    .allowsHitTesting(false)
            )
            .shadow(
                color: isRecentlyRestored ? Color.accentColor.opacity(0.38) : .clear,
                radius: isRecentlyRestored ? 10 : 0,
                x: 0,
                y: 2
            )
            .onHover { hovering in
                hoverDebounceTask?.cancel()
                if hovering {
                    // 65ms 悬停驻留防抖：快速滚轮滑动掠过鼠标指针时零毛玻璃重建与零缩放抖动，停稳瞬间丝滑浮现
                    hoverDebounceTask = Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 65_000_000)
                        guard !Task.isCancelled else { return }
                        withAnimation(.easeOut(duration: 0.15)) {
                            isHovering = true
                        }
                    }
                } else {
                    hoverDebounceTask = nil
                    if isHovering {
                        withAnimation(.easeOut(duration: 0.12)) {
                            isHovering = false
                        }
                    }
                }
            }
            .contextMenu {
                cardContextMenu
            }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // 确定性比例预览画幅框：视觉绘制与点击/悬停/右键热区均严格框在裁剪后的可见图片区域内，杜绝竖图或超宽图隐藏溢出区越界遮挡相邻卡片
            cardPreviewBox

            // 卡片底部标题（优先展示原站原始命名）与画师/题材分类（零 GeometryReader，窄卡自动收起残缺画师名以保障标题可读性）
            HStack(spacing: 6) {
                Text(item.displayTitle)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                    .foregroundStyle(.primary)

                Spacer(minLength: 4)

                if cardMinWidth >= 215,
                   let author = item.authorName, !author.isEmpty {
                    Text("@\(author)")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .frame(maxWidth: 84, alignment: .trailing)
                }

                Text(item.styleCategory.rawValue)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(Capsule().fill(Color.primary.opacity(0.05)))
                    .fixedSize()
            }
            .padding(.horizontal, 2)
        }
        .opacity(isDeleting ? 0.06 : (hasEntered ? 1.0 : 0.0))
        .scaleEffect(isDeleting ? 0.85 : (hasEntered ? 1.0 : 0.94))
        .offset(y: isDeleting ? 7 : (hasEntered ? 0 : 6))
        .allowsHitTesting(!isDeleting)
        .onAppear {
            if !hasEntered {
                if transitionTracker?.shouldAnimateNewCardMount() == true {
                    withAnimation(AuraWallAnimation.galleryFilter) {
                        hasEntered = true
                    }
                } else {
                    hasEntered = true
                }
            }
        }
        .onDisappear {
            hoverDebounceTask?.cancel()
            hoverDebounceTask = nil
            if isHovering {
                isHovering = false
            }
        }
    }

    @ViewBuilder
    private var cardBadgeAndHoverOverlay: some View {
        let edgePadding: CGFloat = cardMinWidth < 162 ? 6 : 8

        VStack {
            HStack(spacing: 6) {
                if isMultiSelected {
                    HStack(spacing: 4) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 10.5, weight: .bold))
                        Text("待合并")
                            .font(.system(size: 10, weight: .bold))
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .fixedSize(horizontal: true, vertical: false)
                    .background(Capsule().fill(Color.accentColor))
                    .foregroundStyle(.white)
                } else if isActiveOnDesktop {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(.green)
                            .frame(width: 6, height: 6)
                        Text("桌面使用中")
                            .font(.system(size: 10, weight: .bold))
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .fixedSize(horizontal: true, vertical: false)
                    .background(
                        Capsule()
                            .fill(Color.black.opacity(0.62))
                            .overlay(Capsule().strokeBorder(Color.white.opacity(0.24), lineWidth: 0.6))
                    )
                    .foregroundStyle(.white)
                } else if item.sourcePlatform != .local {
                    Text(item.sourcePlatform.displayName)
                        .font(.system(size: 10, weight: .semibold))
                        .lineLimit(1)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .fixedSize(horizontal: true, vertical: false)
                        .background(Capsule().fill(.black.opacity(0.55)))
                        .foregroundStyle(.white)
                }

                if item.isR18 {
                    Text("R-18")
                        .font(.system(size: 9.5, weight: .bold, design: .rounded))
                        .lineLimit(1)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2.5)
                        .fixedSize(horizontal: true, vertical: false)
                        .background(Capsule().fill(Color(hex: "#E11D48").opacity(0.90)))
                        .foregroundStyle(.white)
                }

                Spacer(minLength: 4)

                if item.isFavorite || effectiveHovering {
                    Button {
                        coordinator.toggleFavorite(item)
                    } label: {
                        Image(systemName: item.isFavorite ? "heart.fill" : "heart")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(item.isFavorite ? .pink : .white)
                            .padding(6)
                            .background(Circle().fill(.black.opacity(0.45)))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(edgePadding)

            Spacer()

            // 底部悬浮操作栏 vs 常驻色卡分辨率微标
            if effectiveHovering {
                hoverActionOverlay
            } else {
                HStack(spacing: 5) {
                    // 提取出的调色板迷你圆点
                    HStack(spacing: -3) {
                        ForEach(Array(item.paletteHexList.prefix(3).enumerated()), id: \.offset) { _, hex in
                            Circle()
                                .fill(Color(hex: hex))
                                .frame(width: 11, height: 11)
                                .overlay(Circle().strokeBorder(.white.opacity(0.75), lineWidth: 0.8))
                        }
                    }

                    Spacer(minLength: 4)

                    if item.aspectCategory == .ultrawide || item.aspectCategory == .portrait {
                        Text(item.aspectCategory.shortLabel)
                            .font(.system(size: 9, weight: .semibold))
                            .lineLimit(1)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .fixedSize(horizontal: true, vertical: false)
                            .background(RoundedRectangle(cornerRadius: 4).fill(.black.opacity(0.55)))
                            .foregroundStyle(.white.opacity(0.92))
                    }

                    Text(item.resolutionTier.rawValue)
                        .font(.system(size: 9, weight: .bold))
                        .lineLimit(1)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .fixedSize(horizontal: true, vertical: false)
                        .background(RoundedRectangle(cornerRadius: 4).fill(.black.opacity(0.58)))
                        .foregroundStyle(.white)
                }
                .padding(edgePadding)
            }
        }
    }

    // MARK: - 底部悬浮快捷操作栏（零 GeometryReader 全宽度单行自适应防换行 + 高对比深色磨砂胶囊）

    @ViewBuilder
    private var hoverActionOverlay: some View {
        let isUltraNarrow = cardMinWidth < 162
        let outerInset: CGFloat = isUltraNarrow ? 6 : 8
        let pillHeight: CGFloat = isUltraNarrow ? 24 : 26
        let fontSize: CGFloat = isUltraNarrow ? 10 : 11
        let iconSize: CGFloat = isUltraNarrow ? 9.5 : 10.5

        HStack(spacing: 0) {
            Button {
                coordinator.applyWallpaperManually(item, scalingMode: .fill)
            } label: {
                HStack(spacing: isUltraNarrow ? 3 : 4) {
                    Image(systemName: "desktopcomputer")
                        .font(.system(size: iconSize, weight: .semibold))
                    Text("设为壁纸")
                        .font(.system(size: fontSize, weight: .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.88)
                }
                .padding(.horizontal, isUltraNarrow ? 8.5 : 10)
                .frame(maxWidth: isUltraNarrow ? .infinity : nil)
                .frame(height: pillHeight)
                .background(
                    Capsule()
                        .fill(Color.accentColor)
                        .overlay(
                            Capsule()
                                .strokeBorder(Color.white.opacity(0.22), lineWidth: 0.6)
                        )
                )
                .foregroundStyle(.white)
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .help("充满屏幕设为桌面壁纸")

            if !isUltraNarrow {
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, outerInset)
        .padding(.bottom, outerInset)
        .padding(.top, 12)
        .background(
            LinearGradient(
                colors: [.clear, .black.opacity(0.10), .black.opacity(0.28)],
                startPoint: .top,
                endPoint: .bottom
            )
        )
        .transition(.opacity)
    }

    // MARK: - 右键快捷上下文菜单

    @ViewBuilder
    private var cardContextMenu: some View {
        Button {
            QuickLookPreviewCoordinator.resignTextInputFocusIfNeeded()
            coordinator.selectedWallpaperId = item.id
            QuickLookPreviewCoordinator.shared.presentQuickLook(for: item)
        } label: {
            Label("快速查看放大预览 (空格)", systemImage: "eye")
        }

        Button {
            QuickLookPreviewCoordinator.resignTextInputFocusIfNeeded()
            withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
                coordinator.beginInspectorFocalPointEditing(for: item)
            }
        } label: {
            Label(item.isFocalPointLockedByUser ? "微调列表预览焦点 (已手动定焦)..." : "微调列表预览焦点...", systemImage: "scope")
        }

        if item.isFocalPointLockedByUser {
            Button {
                coordinator.resetToAutoFocalPoint(for: item)
            } label: {
                Label("恢复 AI 智能预览焦点", systemImage: "sparkles")
            }
        }

        Divider()

        Button {
            coordinator.applyWallpaperManually(item, scalingMode: .fill)
        } label: {
            Label(
                coordinator.isIndependentSpaceWallpaperMode ? "设为当前桌面壁纸 (充满裁剪)" : "设为全部屏幕壁纸 (充满裁剪)",
                systemImage: "desktopcomputer"
            )
        }

        Button {
            coordinator.applyWallpaperManually(item, scalingMode: .fitWithDominantColor)
        } label: {
            Label(
                coordinator.isIndependentSpaceWallpaperMode ? "设为当前桌面壁纸 (适应+主色留白)" : "设为全部屏幕壁纸 (适应+主色留白)",
                systemImage: "aspectratio"
            )
        }

        if coordinator.environment.hasMultipleSpacesOnAnyScreen || coordinator.isIndependentSpaceWallpaperMode {
            Menu("单独应用到指定桌面空间") {
                if coordinator.environment.screens.count >= 2 {
                    ForEach(coordinator.environment.screens) { sc in
                        let scSpaces = coordinator.spaces(for: sc)
                        Section(sc.localizedName) {
                            ForEach(scSpaces) { sp in
                                Button(sp.isActive ? "\(sp.displayTitle) (当前)" : sp.displayTitle) {
                                    coordinator.applyWallpaperManually(
                                        item,
                                        toScreen: sc,
                                        spaceScope: .specificSpace(sp.spaceNumber)
                                    )
                                }
                            }
                        }
                    }
                } else if let primarySc = coordinator.environment.screens.first {
                    let scSpaces = coordinator.spaces(for: primarySc)
                    ForEach(scSpaces) { sp in
                        Button(sp.isActive ? "\(sp.displayTitle) (当前)" : sp.displayTitle) {
                            coordinator.applyWallpaperManually(
                                item,
                                toScreen: primarySc,
                                spaceScope: .specificSpace(sp.spaceNumber)
                            )
                        }
                    }
                }
                Divider()
                Button("同时应用到全部桌面空间") {
                    coordinator.applyWallpaperManually(item, spaceScope: .allSpacesOnScreen)
                }
            }
        }

        if coordinator.environment.screens.count >= 2 {
            Menu("单独应用到指定显示器") {
                ForEach(coordinator.environment.screens) { sc in
                    Button("\(sc.localizedName) (\(sc.pixelWidth)×\(sc.pixelHeight))") {
                        coordinator.applyWallpaperManually(item, toScreen: sc)
                    }
                }
            }
        }

        Divider()

        Button {
            coordinator.toggleFavorite(item)
        } label: {
            Label(item.isFavorite ? "取消收藏" : "加入收藏", systemImage: item.isFavorite ? "heart.slash" : "heart")
        }

        if !coordinator.albums.isEmpty {
            Menu("添加到固定相册") {
                ForEach(coordinator.albums, id: \.id) { album in
                    let inAlbum = album.wallpaperIds.contains(item.id)
                    Button {
                        coordinator.toggleWallpaper(item, inAlbum: album)
                    } label: {
                        Label(album.name, systemImage: inAlbum ? "checkmark.circle.fill" : "plus.circle")
                    }
                }
            }
        }

        if let author = item.authorName, !author.isEmpty {
            let authorActive = coordinator.isTagActivelyFiltered(author)
            Button {
                withAnimation(AuraWallAnimation.galleryFilter) {
                    coordinator.searchByTag(author, anchorItem: item)
                }
            } label: {
                Label(
                    authorActive ? "取消筛选画师「\(author)」" : "在图库中筛选画师「\(author)」",
                    systemImage: authorActive ? "xmark.circle" : "paintbrush.pointed"
                )
            }
        }

        if !item.tags.isEmpty {
            Menu("按标签搜索相关壁纸") {
                ForEach(item.tags.prefix(12)) { entry in
                    let active = coordinator.isTagActivelyFiltered(entry.name)
                    Button {
                        withAnimation(AuraWallAnimation.galleryFilter) {
                            coordinator.searchByTag(entry.name, anchorItem: item)
                        }
                    } label: {
                        Label(
                            entry.name,
                            systemImage: active ? "checkmark.circle.fill" : "magnifyingglass"
                        )
                    }
                }
            }
        }

        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(item.primaryHex, forType: .string)
            coordinator.showToast("已复制主色色号 \(item.primaryHex)")
        } label: {
            Label("复制主色调 HEX (\(item.primaryHex))", systemImage: "eyedropper")
        }

        Divider()

        Button {
            coordinator.searchingOriginalWallpaper = item
        } label: {
            Label("全网搜高清原图与原始出处...", systemImage: "sparkle.magnifyingglass")
        }

        if let undoSnap = coordinator.latestOverwriteUndoSnapshot(for: item.id) {
            Button {
                coordinator.undoOriginalOverwrite(forWallpaperId: item.id)
            } label: {
                Label(
                    "撤回原图覆盖（还原 \(undoSnap.previousPixelWidth)×\(undoSnap.previousPixelHeight) 旧版）",
                    systemImage: "arrow.uturn.backward"
                )
            }
            .disabled(coordinator.upgradingWallpaperIds.contains(item.id))
        }

        Button {
            withAnimation(AuraWallAnimation.pillMicro) {
                coordinator.exploreSimilarStyle(for: item)
            }
        } label: {
            Label("探索相似风格壁纸...", systemImage: "wand.and.stars")
        }

        Button {
            coordinator.findDuplicatesForWallpaper(item)
        } label: {
            Label("查找此图的重复 / 相似壁纸...", systemImage: "square.on.square")
        }

        Button {
            coordinator.toggleMultiSelectWallpaper(item)
        } label: {
            Label(
                isMultiSelected ? "移出多选待合并篮" : "加入多选待合并篮 (⌘+单击)",
                systemImage: isMultiSelected ? "minus.circle" : "checkmark.circle"
            )
        }

        if coordinator.multiSelectedWallpaperIds.count >= 2 {
            Button {
                if !isMultiSelected {
                    coordinator.toggleMultiSelectWallpaper(item)
                }
                coordinator.presentManualMergeForMultiSelection()
            } label: {
                let targetCount = isMultiSelected
                    ? coordinator.multiSelectedWallpaperIds.count
                    : (coordinator.multiSelectedWallpaperIds.count + 1)
                Label("对比并无损合并所选 \(targetCount) 张壁纸...", systemImage: "arrow.triangle.merge")
            }
        }

        if item.artworkId != nil {
            Button {
                coordinator.requestSyncSinglePlatformMetadata(for: item)
            } label: {
                Label("同步原站原始命名与标签...", systemImage: "arrow.triangle.2.circlepath")
            }
        }

        Divider()

        Button {
            NSWorkspace.shared.activateFileViewerSelecting([item.fileURL])
        } label: {
            Label("在 Finder 中显示原文件", systemImage: "folder")
        }

        if let pageUrl = item.sourcePageUrl, let url = URL(string: pageUrl) {
            Button {
                NSWorkspace.shared.open(url)
            } label: {
                Label("在浏览器打开来源网页", systemImage: "safari")
            }
        }

        if coordinator.canOpenAuthorWorks(for: item) {
            Button {
                coordinator.openAuthorWorksInBrowser(for: item)
            } label: {
                Label(
                    coordinator.authorWorksMenuTitle(for: item),
                    systemImage: "arrow.up.right.square"
                )
            }
        }

        Divider()

        Button {
            coordinator.toggleManualR18Rating(for: item)
        } label: {
            Label(
                item.isR18 ? "解除 R-18 标记（恢复常规展示与轮播）" : "标记为 R-18（默认隐藏且禁入轮播）",
                systemImage: item.isR18 ? "checkmark.shield" : "eye.slash.circle"
            )
        }

        Button {
            withAnimation(AuraWallAnimation.cardDeletionReflow) {
                coordinator.toggleGlobalBlock(item)
            }
        } label: {
            Label(item.isGlobalBlocked ? "从屏蔽列表恢复" : "移入屏蔽列表", systemImage: "eye.slash")
        }

        if item.storageType == .external {
            Button {
                coordinator.removeExternalWallpaperReferenceAnimated(item)
            } label: {
                Label("从图库移除此引用（保留原文件）", systemImage: "minus.circle")
            }

            Button(role: .destructive) {
                coordinator.deleteWallpaperAnimated(item, moveFileToTrash: true)
            } label: {
                Label("删除原文件并移至废纸篓", systemImage: "trash")
            }
        } else {
            Button(role: .destructive) {
                coordinator.deleteWallpaperAnimated(item, moveFileToTrash: true)
            } label: {
                Label("删除壁纸并移至废纸篓", systemImage: "trash")
            }
        }

        if isMultiSelected && coordinator.multiSelectedWallpaperIds.count >= 2,
           let onRequestBatchDelete {
            Button(role: .destructive) {
                onRequestBatchDelete()
            } label: {
                Label("批量删除所选 \(coordinator.multiSelectedWallpaperIds.count) 张壁纸...", systemImage: "trash.fill")
            }
        }
    }
}
