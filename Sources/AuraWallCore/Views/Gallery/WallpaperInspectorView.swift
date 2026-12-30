import SwiftUI
import AppKit

// MARK: - 右侧壁纸详情检视面板（预览模拟、色板复制、标签编辑、网页溯源、多屏精准应用）

public struct WallpaperInspectorView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Bindable var coordinator: AppCoordinator
    private let forceHoverFocalButtonForPreview: Bool
    private let forceHoverFinderButtonForPreview: Bool
    private let forceHoverContentRatingForPreview: Bool
    private let pasteboard: NSPasteboard
    @State private var previewScaling: WallpaperScalingMode = .fill
    @State private var newTagInput: String = ""
    @State private var isHoveringFocalButton: Bool = false
    @State private var isHoveringFinderButton: Bool = false
    @State private var isHoveringContentRatingRow: Bool = false
    @State private var isHoveringOriginalTitleRow: Bool = false
    @State private var isHoveringAuthorLink: Bool = false
    @State private var isHoveringArtworkLink: Bool = false

    private var isEditingFocalPoint: Bool {
        coordinator.isEditingInspectorFocalPoint
    }

    private var effectiveFocalButtonHovered: Bool {
        isHoveringFocalButton || forceHoverFocalButtonForPreview
    }

    private var effectiveFinderButtonHovered: Bool {
        isHoveringFinderButton || forceHoverFinderButtonForPreview
    }

    private var effectiveContentRatingHovered: Bool {
        isHoveringContentRatingRow || forceHoverContentRatingForPreview
    }

    public init(
        coordinator: AppCoordinator,
        forceHoverFocalButtonForPreview: Bool = false,
        forceHoverFinderButtonForPreview: Bool = false,
        forceHoverContentRatingForPreview: Bool = false,
        pasteboard: NSPasteboard = .general
    ) {
        self.coordinator = coordinator
        self.forceHoverFocalButtonForPreview = forceHoverFocalButtonForPreview
        self.forceHoverFinderButtonForPreview = forceHoverFinderButtonForPreview
        self.forceHoverContentRatingForPreview = forceHoverContentRatingForPreview
        self.pasteboard = pasteboard
    }

    public var body: some View {
        Group {
                if let item = coordinator.selectedWallpaper ?? coordinator.inspectorFallbackWallpaper {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 14) {
                        previewSection(for: item)
                        quickApplySection(for: item)
                        colorDNAInfoSection(for: item)
                        specsAndSourceSection(for: item)
                        styleAndTagsSection(for: item)
                        albumsMembershipSection(for: item)
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "sidebar.right")
                        .font(.system(size: 28, weight: .light))
                        .foregroundStyle(.tertiary)
                    Text("点击任意壁纸查看色彩与元数据详情")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(width: 296)
        .clipped()
        .background(AuraWallSurfaceColors.inspectorBackground)
        .overlay(alignment: .leading) {
            Divider().opacity(0.6)
        }
        .onChange(of: coordinator.manualTagAddedToken) { _, _ in
            newTagInput = ""
        }
        .onChange(of: coordinator.selectedWallpaperId) { _, _ in
            if isHoveringFocalButton {
                isHoveringFocalButton = false
            }
            if isHoveringFinderButton {
                isHoveringFinderButton = false
            }
            if isHoveringContentRatingRow {
                isHoveringContentRatingRow = false
            }
            if isHoveringOriginalTitleRow {
                isHoveringOriginalTitleRow = false
            }
            if isHoveringAuthorLink {
                isHoveringAuthorLink = false
            }
            if isHoveringArtworkLink {
                isHoveringArtworkLink = false
            }
        }
        .onDisappear {
            isHoveringFocalButton = false
            isHoveringFinderButton = false
            isHoveringContentRatingRow = false
            isHoveringOriginalTitleRow = false
            isHoveringAuthorLink = false
            isHoveringArtworkLink = false
            if coordinator.isEditingInspectorFocalPoint {
                coordinator.commitInspectorFocalPointEditing()
            }
        }
    }

    // MARK: - 1. 屏幕填充实时预览框（支持超宽带鱼屏与超长竖图严丝合缝裁剪/留白 + 可视化预览焦点微调）

    private func previewBoxHeight(for item: WallpaperItem) -> CGFloat {
        if isEditingFocalPoint && item.aspectCategory == .portrait {
            return 268
        }
        switch item.aspectCategory {
        case .portrait: return 224
        case .ultrawide: return 134
        case .square: return 190
        case .standardLandscape: return 166
        }
    }

    /// 计算全图 `.fit` 在给定容器尺寸中的精确图像矩形（带内边距）
    private func computeFitImageRect(in containerSize: CGSize, for item: WallpaperItem, inset: CGFloat = 10) -> CGRect {
        let availW = max(16.0, containerSize.width - inset * 2.0)
        let availH = max(16.0, containerSize.height - inset * 2.0)
        let imgW = CGFloat(max(1, item.pixelWidth))
        let imgH = CGFloat(max(1, item.pixelHeight))
        let scale = min(availW / imgW, availH / imgH)
        let fitW = imgW * scale
        let fitH = imgH * scale
        let minX = (containerSize.width - fitW) * 0.5
        let minY = (containerSize.height - fitH) * 0.5
        return CGRect(x: minX, y: minY, width: fitW, height: fitH)
    }

    private func previewSection(for item: WallpaperItem) -> some View {
        let currentFocal = item.resolvedFocalPoint
        let rawCardAspect = coordinator.galleryCardAspectRatio
        let previewWindowAspect: CGFloat = (item.aspectCategory == .portrait && rawCardAspect <= 1.05) ? 1.6 : rawCardAspect

        return VStack(alignment: .leading, spacing: 8) {
            GeometryReader { geo in
                let backdropNS = (NSColor(hexString: item.primaryHex) ?? .darkGray)
                    .ambientBackdropColor(preferDark: colorScheme == .dark)
                ZStack {
                    Color(nsColor: backdropNS)

                    if isEditingFocalPoint {
                        let fitRect = computeFitImageRect(in: geo.size, for: item, inset: 8)
                        let cropWin = FocalPointFillLayout.computeVisibleCropWindowInFitRect(
                            fitRect: fitRect,
                            targetCardAspect: previewWindowAspect,
                            focalPoint: currentFocal
                        )
                        let crosshairX = fitRect.minX + currentFocal.x * fitRect.width
                        let crosshairY = fitRect.minY + currentFocal.y * fitRect.height

                        AsyncThumbnailView(
                            fileURL: item.fileURL,
                            fileHash: item.fileHash,
                            primaryHex: item.primaryHex,
                            tier: .preview,
                            contentMode: .fit
                        )
                        .padding(8)
                        .frame(width: geo.size.width, height: geo.size.height)

                        // 压暗可见横向卡片取景窗以外的溢出区域，1:1 映射列表预览实际可见范围
                        Canvas { ctx, canvasSize in
                            var outer = Path(CGRect(origin: .zero, size: canvasSize))
                            let winRounded = Path(roundedRect: cropWin, cornerRadius: 5)
                            outer.addPath(winRounded)
                            ctx.fill(
                                outer,
                                with: .color(.black.opacity(0.50)),
                                style: FillStyle(eoFill: true)
                            )
                            ctx.stroke(
                                winRounded,
                                with: .color(.white.opacity(0.88)),
                                lineWidth: 1.4
                            )
                        }
                        .allowsHitTesting(false)

                        // 发光十字焦点准星
                        ZStack {
                            Circle()
                                .fill(Color.black.opacity(0.38))
                                .frame(width: 24, height: 24)
                            Circle()
                                .strokeBorder(Color.white, lineWidth: 1.6)
                                .frame(width: 20, height: 20)
                            Circle()
                                .fill(Color.accentColor)
                                .frame(width: 6, height: 6)
                        }
                        .shadow(color: .black.opacity(0.45), radius: 3, y: 1)
                        .position(x: crosshairX, y: crosshairY)
                        .allowsHitTesting(false)

                        // 全画布点击与拖拽手势层（帧内零磁盘 I/O 实时联动左侧列表卡片，点击「完成」提交持久化，「取消」或按 Esc 无损回滚）
                        Color.clear
                            .contentShape(Rectangle())
                            .gesture(
                                DragGesture(minimumDistance: 0)
                                    .onChanged { value in
                                        let nx = Double((value.location.x - fitRect.minX) / max(1.0, fitRect.width))
                                        let ny = Double((value.location.y - fitRect.minY) / max(1.0, fitRect.height))
                                        coordinator.updateManualFocalPoint(
                                            for: item,
                                            x: min(1.0, max(0.0, nx)),
                                            y: min(1.0, max(0.0, ny)),
                                            saveImmediately: false
                                        )
                                    }
                                    .onEnded { value in
                                        let nx = Double((value.location.x - fitRect.minX) / max(1.0, fitRect.width))
                                        let ny = Double((value.location.y - fitRect.minY) / max(1.0, fitRect.height))
                                        coordinator.updateManualFocalPoint(
                                            for: item,
                                            x: min(1.0, max(0.0, nx)),
                                            y: min(1.0, max(0.0, ny)),
                                            saveImmediately: false
                                        )
                                    }
                            )
                    } else {
                        AsyncThumbnailView(
                            fileURL: item.fileURL,
                            fileHash: item.fileHash,
                            primaryHex: item.primaryHex,
                            tier: .preview,
                            contentMode: previewScaling == .fill ? .fill : .fit,
                            focalPoint: currentFocal
                        )
                        .padding(previewScaling == .fitWithDominantColor ? 10 : (previewScaling == .center ? 22 : 0))
                        .frame(width: geo.size.width, height: geo.size.height)
                        .allowsHitTesting(false)
                    }
                }
                .overlay(alignment: .topLeading) {
                    if !isEditingFocalPoint {
                        let hovered = effectiveFinderButtonHovered
                        Button {
                            isHoveringFinderButton = false
                            NSWorkspace.shared.activateFileViewerSelecting([item.fileURL])
                        } label: {
                            HStack(spacing: hovered ? 4 : 0) {
                                Image(systemName: "folder")
                                    .font(.system(size: 11, weight: hovered ? .bold : .semibold))
                                    .shadow(color: .black.opacity(hovered ? 0.15 : 0.30), radius: 1, y: 0.5)
                                if hovered {
                                    Text("在 Finder 显示")
                                        .font(.system(size: 10.5, weight: .semibold))
                                        .lineLimit(1)
                                        .fixedSize()
                                        .transition(.opacity.combined(with: .scale(scale: 0.92, anchor: .leading)))
                                }
                            }
                            .padding(.horizontal, hovered ? 8.5 : 0)
                            .frame(minWidth: 24, minHeight: 24)
                            .frame(height: 24)
                            .background {
                                Capsule()
                                    .fill(.ultraThinMaterial)
                                    .overlay(
                                        Capsule().fill(
                                            Color.black.opacity(hovered ? 0.58 : 0.18)
                                        )
                                    )
                            }
                            .overlay(
                                Capsule()
                                    .strokeBorder(
                                        Color.white.opacity(hovered ? 0.28 : 0.20),
                                        lineWidth: hovered ? 0.75 : 0.6
                                    )
                            )
                            .foregroundStyle(.white)
                            .opacity(hovered ? 1.0 : 0.46)
                            .shadow(
                                color: .black.opacity(hovered ? 0.22 : 0.08),
                                radius: hovered ? 4 : 1.5,
                                y: hovered ? 1.5 : 0.5
                            )
                        }
                        .buttonStyle(.plain)
                        .onHover { inside in
                            withAnimation(.spring(response: 0.22, dampingFraction: 0.84)) {
                                isHoveringFinderButton = inside
                            }
                        }
                        .padding(8)
                        .help("在 Finder 中定位并高亮显示本地原图文件")
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if !isEditingFocalPoint {
                        let hovered = effectiveFocalButtonHovered
                        let locked = item.isFocalPointLockedByUser
                        Button {
                            isHoveringFocalButton = false
                            QuickLookPreviewCoordinator.resignTextInputFocusIfNeeded()
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
                                coordinator.beginInspectorFocalPointEditing(for: item)
                            }
                        } label: {
                            HStack(spacing: hovered ? 4 : 0) {
                                Image(systemName: "scope")
                                    .font(.system(size: 11, weight: hovered ? .bold : .semibold))
                                    .shadow(color: .black.opacity(hovered ? 0.15 : 0.30), radius: 1, y: 0.5)
                                if hovered {
                                    Text(locked ? "已定焦" : "定焦")
                                        .font(.system(size: 10.5, weight: .semibold))
                                        .lineLimit(1)
                                        .fixedSize()
                                        .transition(.opacity.combined(with: .scale(scale: 0.92, anchor: .trailing)))
                                }
                            }
                            .padding(.horizontal, hovered ? 8.5 : 0)
                            .frame(minWidth: 24, minHeight: 24)
                            .frame(height: 24)
                            .background {
                                Capsule()
                                    .fill(.ultraThinMaterial)
                                    .overlay(
                                        Capsule().fill(
                                            locked
                                                ? Color.accentColor.opacity(hovered ? 0.88 : 0.38)
                                                : Color.black.opacity(hovered ? 0.58 : 0.18)
                                        )
                                    )
                            }
                            .overlay(
                                Capsule()
                                    .strokeBorder(
                                        Color.white.opacity(hovered ? 0.28 : 0.20),
                                        lineWidth: hovered ? 0.75 : 0.6
                                    )
                            )
                            .foregroundStyle(.white)
                            .opacity(hovered ? 1.0 : (locked ? 0.62 : 0.46))
                            .shadow(
                                color: .black.opacity(hovered ? 0.22 : 0.08),
                                radius: hovered ? 4 : 1.5,
                                y: hovered ? 1.5 : 0.5
                            )
                        }
                        .buttonStyle(.plain)
                        .onHover { inside in
                            withAnimation(.spring(response: 0.22, dampingFraction: 0.84)) {
                                isHoveringFocalButton = inside
                            }
                        }
                        .padding(8)
                        .help(
                            locked
                            ? "已手动锁定预览焦点，点击可重新微调或恢复 AI 智能焦点"
                            : "手动微调列表横屏卡片的视觉预览焦点"
                        )
                    }
                }
            }
            .frame(height: previewBoxHeight(for: item))
            .animation(.spring(response: 0.3, dampingFraction: 0.85), value: item.aspectCategory)
            .animation(.spring(response: 0.28, dampingFraction: 0.84), value: isEditingFocalPoint)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(
                        isEditingFocalPoint ? Color.accentColor.opacity(0.85) : Color.primary.opacity(0.12),
                        lineWidth: isEditingFocalPoint ? 1.6 : 1
                    )
            )
            .onTapGesture(count: 2) {
                guard !isEditingFocalPoint else { return }
                QuickLookPreviewCoordinator.resignTextInputFocusIfNeeded()
                QuickLookPreviewCoordinator.shared.presentQuickLook(for: item)
            }
            .help(isEditingFocalPoint ? "点击或拖动亮框与准星调整列表预览中心（按 Esc 取消）" : "按空格键或双击预览框可唤起系统快速查看高清原图")

            if isEditingFocalPoint {
                HStack(spacing: 5) {
                    HStack(spacing: 4) {
                        Image(systemName: "hand.draw")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                        Text("拖动准星微调")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 4)

                    if item.isFocalPointLockedByUser {
                        Button {
                            coordinator.resetToAutoFocalPoint(for: item)
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "sparkles")
                                    .font(.system(size: 9.5, weight: .semibold))
                                Text("自动")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 7.5)
                            .padding(.vertical, 3.5)
                            .background(
                                Capsule().fill(Color.primary.opacity(0.07))
                            )
                            .foregroundStyle(.primary)
                        }
                        .buttonStyle(.plain)
                        .fixedSize()
                        .help("解除手动锁定，恢复 AI 模型计算的智能视觉焦点")
                    }

                    Button {
                        withAnimation(.spring(response: 0.26, dampingFraction: 0.85)) {
                            coordinator.cancelInspectorFocalPointEditing()
                        }
                    } label: {
                        Text("取消")
                            .font(.system(size: 10.5, weight: .medium))
                            .lineLimit(1)
                            .padding(.horizontal, 8.5)
                            .padding(.vertical, 3.5)
                            .background(
                                Capsule()
                                    .fill(Color.primary.opacity(0.07))
                                    .overlay(
                                        Capsule().strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.6)
                                    )
                            )
                            .foregroundStyle(.primary.opacity(0.88))
                    }
                    .buttonStyle(.plain)
                    .fixedSize()
                    .help("取消本次焦点调整并退出编辑 (Esc)")

                    Button {
                        withAnimation(.spring(response: 0.26, dampingFraction: 0.85)) {
                            coordinator.commitInspectorFocalPointEditing()
                        }
                    } label: {
                        Text("完成")
                            .font(.system(size: 10.5, weight: .semibold))
                            .lineLimit(1)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 3.5)
                            .background(
                                Capsule().fill(Color.accentColor)
                            )
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                    .fixedSize()
                    .help("保存当前预览焦点并退出编辑")
                }
                .padding(.horizontal, 2)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }

            // 优先展示原站原始作品命名（若存在原名则同时对照显示本地文件名与画师）
            TextField("作品名称", text: Binding(
                get: { item.originalTitle ?? item.title },
                set: { newVal in
                    if item.originalTitle != nil {
                        item.originalTitle = newVal
                    } else {
                        item.title = newVal
                    }
                    item.rebuildSearchableText()
                    try? coordinator.modelContext.save()
                }
            ))
            .textFieldStyle(.plain)
            .font(.system(size: 14, weight: .bold))

            if item.originalTitle != nil || item.authorName != nil {
                HStack(spacing: 6) {
                    if let author = item.authorName, !author.isEmpty {
                        let authorActive = coordinator.isTagActivelyFiltered(author)
                        Button {
                            let isCmd = NSEvent.modifierFlags.contains(.command)
                            withAnimation(AuraWallAnimation.galleryFilter) {
                                coordinator.searchByTag(author, append: isCmd, anchorItem: item)
                            }
                        } label: {
                            Label(author, systemImage: "paintbrush.pointed.fill")
                                .font(.system(size: 11, weight: authorActive ? .bold : .medium))
                                .foregroundStyle(Color.accentColor)
                                .underline(authorActive)
                                .lineLimit(1)
                        }
                        .buttonStyle(.plain)
                        .help(authorActive ? "正在筛选画师「\(author)」，再次点击取消" : "点击在本地图库筛选画师「\(author)」的相关作品（按住 ⌘ 可叠加）")
                        .contextMenu {
                            Button {
                                withAnimation(AuraWallAnimation.galleryFilter) {
                                    coordinator.searchByTag(author, append: false, anchorItem: item)
                                }
                            } label: {
                                Label(
                                    authorActive ? "取消筛选画师「\(author)」" : "在图库中筛选画师「\(author)」",
                                    systemImage: authorActive ? "xmark.circle" : "magnifyingglass"
                                )
                            }
                            if coordinator.canOpenAuthorWorks(for: item) {
                                Button {
                                    coordinator.openAuthorWorksInBrowser(for: item)
                                } label: {
                                    Label(coordinator.authorWorksMenuTitle(for: item), systemImage: "arrow.up.right.square")
                                }
                            }
                            Button {
                                copyToClipboard(author, toast: "已复制画师名「\(author)」")
                            } label: {
                                Label("复制画师名称", systemImage: "doc.on.doc")
                            }
                        }
                    }
                    if item.originalTitle != nil && item.originalTitle != item.title {
                        Text("· 原文件: \(item.localFileName)")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .contentShape(Rectangle())
                            .nativeCardClick(
                                identifier: "inspector.localFileName",
                                onDoubleClick: {
                                    copyToClipboard(item.localFileName, toast: "已复制原文件名「\(item.localFileName)」")
                                }
                            )
                            .help("双击复制原文件名「\(item.localFileName)」")
                            .contextMenu {
                                Button {
                                    copyToClipboard(item.localFileName, toast: "已复制原文件名「\(item.localFileName)」")
                                } label: {
                                    Label("复制原文件名", systemImage: "doc.on.doc")
                                }
                            }
                    }
                }
            }
        }
    }

    // MARK: - 2. 屏幕缩放选择与一键应用（紧凑三等分切换，零超宽裁切）

    private func quickApplySection(for item: WallpaperItem) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            // 自定义自适应三等分缩放模式分段条
            HStack(spacing: 4) {
                ForEach(WallpaperScalingMode.allCases) { mode in
                    let selected = (previewScaling == mode)
                    Button {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            previewScaling = mode
                        }
                    } label: {
                        Text(compactScalingLabel(mode))
                            .font(.system(size: 11, weight: selected ? .semibold : .regular))
                            .lineLimit(1)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 5)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(selected ? Color.accentColor : Color.primary.opacity(0.05))
                            )
                            .foregroundStyle(selected ? .white : .primary)
                    }
                    .buttonStyle(.plain)
                }
            }

            HStack(spacing: 6) {
                Button {
                    coordinator.applyWallpaperManually(item, scalingMode: previewScaling)
                } label: {
                    Label(
                        coordinator.isIndependentSpaceWallpaperMode ? "当前桌面" : "设为壁纸",
                        systemImage: "desktopcomputer"
                    )
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 3)
                }
                .buttonStyle(.borderedProminent)
                .help(
                    coordinator.isIndependentSpaceWallpaperMode
                    ? "仅设为当前正在查看的桌面空间壁纸（不覆盖其他桌面）"
                    : "设为桌面壁纸"
                )

                let hasMultiScreens = coordinator.environment.screens.count >= 2
                let hasMultiSpaces = coordinator.environment.hasMultipleSpacesOnAnyScreen || coordinator.isIndependentSpaceWallpaperMode

                if hasMultiScreens || hasMultiSpaces {
                    Menu {
                        if hasMultiScreens {
                            Section("指定显示器（当前激活桌面）") {
                                ForEach(Array(coordinator.environment.screens.enumerated()), id: \.element.id) { idx, sc in
                                    Button("屏幕 \(idx + 1): \(sc.localizedName) (\(sc.pixelWidth)×\(sc.pixelHeight))") {
                                        coordinator.applyWallpaperManually(item, toScreen: sc, scalingMode: previewScaling)
                                    }
                                }
                            }
                            if coordinator.environment.hasMultipleSpacesOnAnyScreen {
                                Divider()
                                ForEach(coordinator.environment.screens) { sc in
                                    let scSpaces = coordinator.spaces(for: sc)
                                    if scSpaces.count >= 2 {
                                        Menu("\(sc.localizedName) 的各个桌面空间") {
                                            ForEach(scSpaces) { sp in
                                                Button(sp.isActive ? "\(sp.displayTitle) (当前)" : sp.displayTitle) {
                                                    coordinator.applyWallpaperManually(
                                                        item,
                                                        toScreen: sc,
                                                        spaceScope: .specificSpace(sp.spaceNumber),
                                                        scalingMode: previewScaling
                                                    )
                                                }
                                            }
                                            Divider()
                                            Button("该屏幕全部 \(scSpaces.count) 个桌面") {
                                                coordinator.applyWallpaperManually(
                                                    item,
                                                    toScreen: sc,
                                                    spaceScope: .allSpacesOnScreen,
                                                    scalingMode: previewScaling
                                                )
                                            }
                                        }
                                    }
                                }
                            }
                        } else if let primarySc = coordinator.environment.screens.first {
                            let scSpaces = coordinator.spaces(for: primarySc)
                            Section("应用到指定桌面空间") {
                                ForEach(scSpaces) { sp in
                                    Button(sp.isActive ? "\(sp.displayTitle) (当前)" : sp.displayTitle) {
                                        coordinator.applyWallpaperManually(
                                            item,
                                            toScreen: primarySc,
                                            spaceScope: .specificSpace(sp.spaceNumber),
                                            scalingMode: previewScaling
                                        )
                                    }
                                }
                            }
                            if scSpaces.count >= 2 {
                                Divider()
                                Button("同时应用到全部 \(scSpaces.count) 个桌面") {
                                    coordinator.applyWallpaperManually(
                                        item,
                                        toScreen: primarySc,
                                        spaceScope: .allSpacesOnScreen,
                                        scalingMode: previewScaling
                                    )
                                }
                            }
                        }
                    } label: {
                        Label(
                            hasMultiScreens ? "单屏" : "桌面",
                            systemImage: hasMultiScreens ? "display.2" : "squares.leading.rectangle"
                        )
                            .font(.system(size: 11, weight: .medium))
                    }
                    .fixedSize()
                    .help("单独指定应用到某一个桌面空间（Space）或连接的显示器")
                }

                Button {
                    coordinator.toggleFavorite(item)
                } label: {
                    Image(systemName: item.isFavorite ? "heart.fill" : "heart")
                        .foregroundStyle(item.isFavorite ? .pink : .primary)
                }
                .help(item.isFavorite ? "取消收藏" : "加入收藏")
            }
        }
        .padding(11)
        .glassCard(cornerRadius: 12)
    }

    private func compactScalingLabel(_ mode: WallpaperScalingMode) -> String {
        switch mode {
        case .fill: return "充满裁剪"
        case .fitWithDominantColor: return "适应留白"
        case .center: return "原寸居中"
        }
    }

    // MARK: - 3. 色彩基因色板卡片（点击一键复制 HEX）

    private func colorDNAInfoSection(for item: WallpaperItem) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("色彩与光影特征", systemImage: "swatchpalette.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("点击色块复制")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
            }

            // 调色板条（严格等分宽度，不溢出右侧边框）
            HStack(spacing: 5) {
                ForEach(Array(item.paletteHexList.prefix(4).enumerated()), id: \.offset) { _, hex in
                    Button {
                        copyToClipboard(hex, toast: "已复制色号 \(hex)")
                    } label: {
                        VStack(spacing: 3) {
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(Color(hex: hex))
                                .frame(maxWidth: .infinity)
                                .frame(height: 26)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .strokeBorder(Color.primary.opacity(0.15), lineWidth: 0.8)
                                )
                            Text(hex)
                                .font(.system(size: 8.5, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.plain)
                }
            }

            Divider().opacity(0.5)

            HStack(spacing: 6) {
                let colorActive = coordinator.galleryFilter.colorCategories.contains(item.standardColor)
                infoBadge(
                    icon: "circle.fill",
                    iconColor: item.standardColor.swatchColor,
                    text: "\(item.standardColor.displayName)系",
                    isSelected: colorActive,
                    helpText: "点击按「\(item.standardColor.displayName)系」筛选相关壁纸"
                ) {
                    withAnimation(AuraWallAnimation.galleryFilter) {
                        coordinator.toggleColorCategoryFilter(item.standardColor, anchorItem: item)
                    }
                }

                let brightnessActive = coordinator.galleryFilter.brightnessLevels.contains(item.brightnessLevel)
                infoBadge(
                    icon: item.brightnessLevel.iconName,
                    iconColor: brightnessActive ? Color.accentColor : .secondary,
                    text: item.brightnessLevel.displayName,
                    isSelected: brightnessActive,
                    helpText: "点击按「\(item.brightnessLevel.displayName)」筛选相关壁纸"
                ) {
                    withAnimation(AuraWallAnimation.galleryFilter) {
                        coordinator.toggleBrightnessFilter(item.brightnessLevel, anchorItem: item)
                    }
                }

                let warmthActive = coordinator.galleryFilter.warmthLevels.contains(item.warmthLevel)
                infoBadge(
                    icon: "thermometer.medium",
                    iconColor: warmthActive ? Color.accentColor : .secondary,
                    text: item.warmthLevel.displayName,
                    isSelected: warmthActive,
                    helpText: "点击按「\(item.warmthLevel.displayName)」筛选相关壁纸"
                ) {
                    withAnimation(AuraWallAnimation.galleryFilter) {
                        coordinator.toggleWarmthFilter(item.warmthLevel, anchorItem: item)
                    }
                }
            }
        }
        .padding(12)
        .glassCard(cornerRadius: 12)
    }

    // MARK: - 4. 规格与网页溯源信息

    private func specsAndSourceSection(for item: WallpaperItem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("图像规格与溯源", systemImage: "info.circle.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)

            specRow(key: "像素尺寸", value: "\(item.formattedDimensions) (\(item.resolutionTier.rawValue))")
            specRow(key: "画幅比例", value: item.aspectCategory.displayName)
            specRow(key: "文件大小", value: item.formattedFileSize)
            specRow(key: "存储方式", value: item.storageType.displayName)

            HStack(spacing: 6) {
                Text("内容分级")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize()
                Spacer(minLength: 4)
                Text(item.isR18 ? (item.isContentRatingLockedByUser ? "R-18 · 手动" : "R-18") : (item.isContentRatingLockedByUser ? "常规 · 手动" : "常规可见"))
                    .font(.system(size: 11, weight: item.isR18 ? .semibold : .medium))
                    .foregroundStyle(item.isR18 ? Color(hex: "#E11D48") : (effectiveContentRatingHovered ? .secondary : .primary))
                    .lineLimit(1)
                if effectiveContentRatingHovered {
                    Button {
                        coordinator.toggleManualR18Rating(for: item)
                    } label: {
                        Text(item.isR18 ? "解除 R-18" : "标为 R-18")
                            .font(.system(size: 10, weight: .semibold))
                            .lineLimit(1)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(
                                Capsule().fill(
                                    item.isR18
                                    ? Color.green.opacity(0.15)
                                    : Color.primary.opacity(0.08)
                                )
                            )
                            .foregroundStyle(item.isR18 ? .green : .primary)
                    }
                    .buttonStyle(.plain)
                    .fixedSize()
                    .transition(.opacity.combined(with: .scale(scale: 0.94, anchor: .trailing)))
                    .help(item.isR18 ? "解除 R-18 标记，恢复常规展示与自动轮播" : "手动标记为 R-18（默认无痕隐藏且不进入桌面自动轮播）")
                }
            }
            .frame(minHeight: 18)
            .contentShape(Rectangle())
            .onHover { inside in
                withAnimation(.easeOut(duration: 0.14)) {
                    isHoveringContentRatingRow = inside
                }
            }

            let resolvedPageURL = resolvedArtworkPageURL(for: item)
            if item.sourcePlatform != .local || item.authorName != nil || resolvedPageURL != nil {
                Divider().opacity(0.5)
                specRow(key: "采集来源", value: item.sourcePlatform.displayName)
                if let origTitle = item.originalTitle, !origTitle.isEmpty {
                    HStack(spacing: 8) {
                        Text("原始命名")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .fixedSize()
                        Spacer(minLength: 4)
                        Text(origTitle)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(isHoveringOriginalTitleRow ? Color.accentColor : Color.primary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .multilineTextAlignment(.trailing)
                    }
                    .contentShape(Rectangle())
                    .onHover { isHoveringOriginalTitleRow = $0 }
                    .nativeCardClick(
                        identifier: "inspector.spec.originalTitle",
                        onDoubleClick: {
                            copyToClipboard(origTitle, toast: "已复制原始命名「\(origTitle)」")
                        }
                    )
                    .help("双击复制原始命名「\(origTitle)」")
                    .contextMenu {
                        Button {
                            copyToClipboard(origTitle, toast: "已复制原始命名「\(origTitle)」")
                        } label: {
                            Label("复制原始命名", systemImage: "doc.on.doc")
                        }
                    }
                }
                let canJumpAuthor = coordinator.canOpenAuthorWorks(for: item)
                let cleanAuthorName = item.authorName?.trimmingCharacters(in: .whitespacesAndNewlines)
                if (cleanAuthorName?.isEmpty == false) || canJumpAuthor {
                    let displayAuthor = (cleanAuthorName?.isEmpty == false) ? cleanAuthorName! : (item.authorId ?? "原站作者主页")
                    HStack(spacing: 8) {
                        Text("画师/作者")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .fixedSize()
                        Spacer(minLength: 4)
                        if canJumpAuthor {
                            Button {
                                coordinator.openAuthorWorksInBrowser(for: item)
                            } label: {
                                HStack(spacing: 2.5) {
                                    Text(displayAuthor)
                                        .font(.system(size: 11, weight: .medium))
                                        .underline(isHoveringAuthorLink)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    Image(systemName: "arrow.up.right")
                                        .font(.system(size: 9, weight: .bold))
                                }
                                .foregroundStyle(Color.accentColor)
                            }
                            .buttonStyle(.plain)
                            .onHover { isHoveringAuthorLink = $0 }
                            .help(coordinator.authorWorksMenuTitle(for: item))
                            .contextMenu {
                                Button {
                                    coordinator.openAuthorWorksInBrowser(for: item)
                                } label: {
                                    Label(coordinator.authorWorksMenuTitle(for: item), systemImage: "arrow.up.right.square")
                                }
                                if let author = cleanAuthorName, !author.isEmpty {
                                    Button {
                                        copyToClipboard(author, toast: "已复制画师名「\(author)」")
                                    } label: {
                                        Label("复制画师名称", systemImage: "doc.on.doc")
                                    }
                                }
                            }
                        } else {
                            Text(displayAuthor)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(isHoveringAuthorLink ? Color.accentColor : Color.primary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .contentShape(Rectangle())
                                .onHover { isHoveringAuthorLink = $0 }
                                .nativeCardClick(
                                    identifier: "inspector.spec.authorPlain",
                                    onDoubleClick: {
                                        copyToClipboard(displayAuthor, toast: "已复制画师名「\(displayAuthor)」")
                                    }
                                )
                                .help("双击复制画师名「\(displayAuthor)」")
                                .contextMenu {
                                    Button {
                                        copyToClipboard(displayAuthor, toast: "已复制画师名「\(displayAuthor)」")
                                    } label: {
                                        Label("复制画师名称", systemImage: "doc.on.doc")
                                    }
                                }
                        }
                    }
                }
                if let artId = item.artworkId, !artId.isEmpty {
                    HStack(spacing: 8) {
                        Text("作品 ID")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .fixedSize()
                        Spacer(minLength: 4)
                        if let pageURL = resolvedPageURL {
                            Button {
                                NSWorkspace.shared.open(pageURL)
                            } label: {
                                HStack(spacing: 2.5) {
                                    Text(artId)
                                        .font(.system(size: 11, weight: .medium))
                                        .underline(isHoveringArtworkLink)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    Image(systemName: "arrow.up.right")
                                        .font(.system(size: 9, weight: .bold))
                                }
                                .foregroundStyle(Color.accentColor)
                            }
                            .buttonStyle(.plain)
                            .onHover { isHoveringArtworkLink = $0 }
                            .help("在浏览器中打开原站作品详情页 (\(pageURL.absoluteString))")
                            .contextMenu {
                                Button {
                                    NSWorkspace.shared.open(pageURL)
                                } label: {
                                    Label("在浏览器打开原网页", systemImage: "arrow.up.right.square")
                                }
                                Button {
                                    copyToClipboard(artId, toast: "已复制作品 ID「\(artId)」")
                                } label: {
                                    Label("复制作品 ID", systemImage: "doc.on.doc")
                                }
                                Button {
                                    copyToClipboard(pageURL.absoluteString, toast: "已复制原网页链接")
                                } label: {
                                    Label("复制原网页链接", systemImage: "link")
                                }
                            }
                        } else {
                            Text(artId)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(isHoveringArtworkLink ? Color.accentColor : Color.primary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .contentShape(Rectangle())
                                .onHover { isHoveringArtworkLink = $0 }
                                .nativeCardClick(
                                    identifier: "inspector.spec.artworkIdPlain",
                                    onDoubleClick: {
                                        copyToClipboard(artId, toast: "已复制作品 ID「\(artId)」")
                                    }
                                )
                                .help("双击复制作品 ID「\(artId)」")
                                .contextMenu {
                                    Button {
                                        copyToClipboard(artId, toast: "已复制作品 ID「\(artId)」")
                                    } label: {
                                        Label("复制作品 ID", systemImage: "doc.on.doc")
                                    }
                                }
                        }
                    }
                } else if let pageURL = resolvedPageURL {
                    let hostLabel = pageURL.host ?? "打开原网页"
                    HStack(spacing: 8) {
                        Text("原站页面")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .fixedSize()
                        Spacer(minLength: 4)
                        Button {
                            NSWorkspace.shared.open(pageURL)
                        } label: {
                            HStack(spacing: 2.5) {
                                Text(hostLabel)
                                    .font(.system(size: 11, weight: .medium))
                                    .underline(isHoveringArtworkLink)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Image(systemName: "arrow.up.right")
                                    .font(.system(size: 9, weight: .bold))
                            }
                            .foregroundStyle(Color.accentColor)
                        }
                        .buttonStyle(.plain)
                        .onHover { isHoveringArtworkLink = $0 }
                        .help("在浏览器中打开原网页 (\(pageURL.absoluteString))")
                    }
                }
            }

            // 全网搜原图、探索相似画风、查重合并与同步原站标签快捷栏
            HStack(spacing: 6) {
                Button {
                    coordinator.searchingOriginalWallpaper = item
                } label: {
                    Label("全网搜原图", systemImage: "sparkle.magnifyingglass")
                        .font(.system(size: 11, weight: .semibold))
                        .frame(maxWidth: .infinity)
                }
                .controlSize(.small)
                .buttonStyle(.borderedProminent)
                .tint(.indigo)

                Button {
                    withAnimation(AuraWallAnimation.pillMicro) {
                        coordinator.exploreSimilarStyle(for: item)
                    }
                } label: {
                    Label("相似画风推荐", systemImage: "wand.and.stars")
                        .font(.system(size: 11, weight: .semibold))
                        .frame(maxWidth: .infinity)
                }
                .controlSize(.small)
                .buttonStyle(.bordered)
                .help("以此壁纸的画风、画师与角色/美学标签为灵感锚点，去网上寻找更多同风格新壁纸")
            }
            .padding(.top, 4)

            if let undoSnap = coordinator.latestOverwriteUndoSnapshot(for: item.id) {
                let isRestoringThis = coordinator.restoringOverwriteWallpaperIds.contains(item.id)
                let isBusyThis = coordinator.upgradingWallpaperIds.contains(item.id)
                Button {
                    coordinator.undoOriginalOverwrite(forWallpaperId: item.id)
                } label: {
                    Label(
                        isRestoringThis
                            ? "正在还原覆盖前原图..."
                            : "撤回原图覆盖 (\(undoSnap.previousPixelWidth)×\(undoSnap.previousPixelHeight))",
                        systemImage: "arrow.uturn.backward.circle.fill"
                    )
                    .font(.system(size: 11, weight: .semibold))
                    .frame(maxWidth: .infinity)
                }
                .controlSize(.small)
                .buttonStyle(.bordered)
                .tint(.orange)
                .disabled(isBusyThis)
                .help("无损撤回上次原位覆盖，还原为《\(undoSnap.previousDisplayFileName)》(\(undoSnap.previousPixelWidth)×\(undoSnap.previousPixelHeight) · \(undoSnap.previousEncodingBadge)) 与原有标签")
            }

            HStack(spacing: 6) {
                if item.artworkId != nil {
                    Button {
                        coordinator.requestSyncSinglePlatformMetadata(for: item)
                    } label: {
                        Label("同步原站标签", systemImage: "arrow.triangle.2.circlepath")
                            .font(.system(size: 11))
                            .frame(maxWidth: .infinity)
                    }
                    .controlSize(.small)
                    .help("从 Pixiv / Wallhaven / Konachan 拉取作品原始命名、画师名与官方中文标签（需二次确认）")
                }

                Button {
                    coordinator.findDuplicatesForWallpaper(item)
                } label: {
                    Label("查找重复项", systemImage: "square.on.square")
                        .font(.system(size: 11))
                        .frame(maxWidth: .infinity)
                }
                .controlSize(.small)
                .help("扫描图库中与当前壁纸完全相同或视觉相似的其他版本并无损合并")
            }
        }
        .padding(12)
        .glassCard(cornerRadius: 12)
    }

    /// 解析壁纸对应的原站作品详情页链接（优先使用已持久化的 sourcePageUrl，缺失时按平台与作品 ID 兜底合成）
    private func resolvedArtworkPageURL(for item: WallpaperItem) -> URL? {
        if let raw = item.sourcePageUrl?.trimmingCharacters(in: .whitespacesAndNewlines),
           !raw.isEmpty,
           let url = URL(string: raw) {
            return url
        }
        guard let artId = item.artworkId?.trimmingCharacters(in: .whitespacesAndNewlines),
              !artId.isEmpty else {
            return nil
        }
        switch item.sourcePlatform {
        case .pixiv:
            return URL(string: "https://www.pixiv.net/artworks/\(artId)")
        case .wallhaven:
            return URL(string: "https://wallhaven.cc/w/\(artId)")
        case .konachan:
            return URL(string: "https://konachan.com/post/show/\(artId)")
        case .unsplash:
            return URL(string: "https://unsplash.com/photos/\(artId)")
        case .web, .local:
            return nil
        }
    }

    // MARK: - 5. 题材样式切换与多源标签编辑

    private func styleAndTagsSection(for item: WallpaperItem) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Label("题材与标签", systemImage: "tag.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize()

                Button {
                    coordinator.requestReanalyzeWallpaper(item)
                } label: {
                    Image(systemName: "wand.and.stars")
                        .font(.system(size: 11, weight: .semibold))
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.pink)
                .help("重新执行本地 AI 题材分类与角色/美学标签识别（保留手动与原站标签，需二次确认）")

                Spacer(minLength: 4)
                Picker("", selection: Binding(
                    get: { item.styleCategory },
                    set: { newCat in
                        guard newCat != item.styleCategory else { return }
                        coordinator.requestStyleCategoryChange(to: newCat, for: item)
                    }
                )) {
                    ForEach(WallpaperStyleCategory.allCases) { cat in
                        Text(cat.rawValue).tag(cat)
                    }
                }
                .labelsHidden()
                .controlSize(.small)
                .frame(width: 106)
                .id("\(item.id.uuidString)-\(item.styleCategoryRaw)-\(coordinator.metadataMutationRevision)")
            }

            // 标签流展示（点击标签一键相关搜索，右侧独立 × 移除标签并弹出二次确认）
            let tags = item.tags
            if !tags.isEmpty {
                FlowTagLayout(spacing: 6) {
                    ForEach(tags) { entry in
                        InspectorInteractiveTagChip(
                            entry: entry,
                            baseColor: tagColor(for: entry.source),
                            isActive: coordinator.isTagActivelyFiltered(entry.name),
                            onSearch: { appendMode in
                                withAnimation(AuraWallAnimation.galleryFilter) {
                                    coordinator.searchByTag(entry.name, append: appendMode, anchorItem: item)
                                }
                            },
                            onCopy: {
                                copyToClipboard(entry.name, toast: "已复制标签「\(entry.name)」")
                            },
                            onRemove: {
                                coordinator.requestRemoveTag(entry, from: item)
                            }
                        )
                    }
                }
            }

            // 添加自定义标签输入框
            HStack(spacing: 6) {
                TextField("输入新标签按回车添加...", text: $newTagInput)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
                    .font(.system(size: 11))
                    .onSubmit {
                        submitNewTag(for: item)
                    }
                Button("添加") {
                    submitNewTag(for: item)
                }
                .controlSize(.small)
                .disabled(newTagInput.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(12)
        .glassCard(cornerRadius: 12)
    }

    // MARK: - 6. 所属相册快速归类

    @ViewBuilder
    private func albumsMembershipSection(for item: WallpaperItem) -> some View {
        if !coordinator.albums.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Label("归属固定相册", systemImage: "rectangle.stack.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)

                FlowTagLayout(spacing: 6) {
                    ForEach(coordinator.albums, id: \.id) { album in
                        let joined = album.wallpaperIds.contains(item.id)
                        FilterPillButton(
                            title: album.name,
                            icon: joined ? "checkmark.circle.fill" : "plus.circle",
                            isSelected: joined
                        ) {
                            coordinator.toggleWallpaper(item, inAlbum: album)
                        }
                    }
                }
            }
            .padding(12)
            .glassCard(cornerRadius: 12)
        }
    }

    private func submitNewTag(for item: WallpaperItem) {
        let trimmed = newTagInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        coordinator.requestAddManualTag(trimmed, to: item)
    }

    private func tagColor(for source: TagSourceType) -> Color {
        switch source {
        case .character: return .pink
        case .copyright: return .teal
        case .vision: return .purple
        case .web: return .blue
        case .folder: return .orange
        case .manual: return .accentColor
        }
    }

    private func copyToClipboard(_ text: String, toast: String) {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        coordinator.showToast(toast)
    }

    private func specRow(key: String, value: String) -> some View {
        HStack(spacing: 8) {
            Text(key)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize()
            Spacer(minLength: 4)
            Text(value)
                .font(.system(size: 11, weight: .medium))
                .lineLimit(1)
                .truncationMode(.middle)
                .multilineTextAlignment(.trailing)
        }
    }

    private func infoBadge(
        icon: String,
        iconColor: Color,
        text: String,
        isSelected: Bool = false,
        helpText: String = "",
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 9))
                    .foregroundStyle(iconColor)
                Text(text)
                    .font(.system(size: 10, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? Color.accentColor : .primary)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 3.5)
            .background(
                Capsule()
                    .fill(isSelected ? Color.accentColor.opacity(0.15) : Color.primary.opacity(0.06))
            )
            .overlay(
                Capsule()
                    .strokeBorder(isSelected ? Color.accentColor.opacity(0.6) : Color.clear, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .help(helpText)
    }
}

// MARK: - 详情检视器可交互标签胶囊（左区点击相关搜索 / ⌘ 叠加筛选，右区独立删除）

private struct InspectorInteractiveTagChip: View {
    let entry: WallpaperTagEntry
    let baseColor: Color
    let isActive: Bool
    let onSearch: (_ appendMode: Bool) -> Void
    let onCopy: () -> Void
    let onRemove: () -> Void

    @State private var isHoveringSearch: Bool = false
    @State private var isHoveringRemove: Bool = false

    private var isProminentTag: Bool {
        entry.source == .character || entry.source == .copyright
    }

    private var sourceIconName: String? {
        switch entry.source {
        case .character: return "person.fill"
        case .copyright: return "sparkles.tv.fill"
        case .vision: return "sparkles"
        case .web: return "globe"
        case .folder: return "folder.fill"
        case .manual: return nil
        }
    }

    var body: some View {
        let restingFillOpacity: Double = isProminentTag ? 0.17 : 0.14
        let bgFill: Color = isActive
            ? baseColor
            : baseColor.opacity(isHoveringSearch ? restingFillOpacity + 0.09 : restingFillOpacity)
        let fgColor: Color = isActive ? .white : baseColor

        HStack(spacing: 0) {
            Button {
                let isCmdPressed = NSEvent.modifierFlags.contains(.command)
                onSearch(isCmdPressed)
            } label: {
                HStack(spacing: 4) {
                    if let icon = sourceIconName {
                        Image(systemName: icon)
                            .font(.system(size: isProminentTag ? 8.5 : 8, weight: isProminentTag ? .bold : .medium))
                    }
                    Text(entry.name)
                        .font(.system(size: 11, weight: (isActive || isProminentTag) ? .semibold : .regular))
                        .lineLimit(1)
                }
                .padding(.leading, 8)
                .padding(.trailing, 3.5)
                .padding(.vertical, 3.5)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { isHoveringSearch = $0 }
            .help(
                isActive
                ? "正在按「\(entry.name)」筛选图库，再次点击取消筛选"
                : "点击搜索「\(entry.name)」相关壁纸（按住 ⌘ 点击可叠加多标签筛选）"
            )

            Button(action: onRemove) {
                Image(systemName: "xmark")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(
                        isHoveringRemove
                        ? (isActive ? Color.white : Color.red)
                        : (isActive ? Color.white.opacity(0.76) : Color.secondary)
                    )
                    .padding(3)
                    .background(
                        Circle()
                            .fill(
                                isHoveringRemove
                                ? (isActive ? Color.black.opacity(0.26) : Color.red.opacity(0.15))
                                : Color.clear
                            )
                    )
                    .padding(.leading, 1)
                    .padding(.trailing, 5.5)
                    .padding(.vertical, 2)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { isHoveringRemove = $0 }
            .help("移除标签「\(entry.name)」（将弹出确认提示）")
        }
        .foregroundStyle(fgColor)
        .background(
            Capsule()
                .fill(bgFill)
        )
        .overlay(
            Capsule()
                .strokeBorder(
                    isActive
                    ? baseColor.opacity(0.9)
                    : (isHoveringSearch ? baseColor.opacity(0.38) : Color.clear),
                    lineWidth: 1
                )
        )
        .contextMenu {
            Button {
                onSearch(false)
            } label: {
                Label(
                    isActive ? "取消「\(entry.name)」标签筛选" : "搜索「\(entry.name)」相关壁纸",
                    systemImage: isActive ? "xmark.circle" : "magnifyingglass"
                )
            }

            if !isActive {
                Button {
                    onSearch(true)
                } label: {
                    Label("在当前列表中叠加「\(entry.name)」筛选", systemImage: "plus.magnifyingglass")
                }
            }

            Button(action: onCopy) {
                Label("复制标签名称", systemImage: "doc.on.doc")
            }

            Divider()

            Button(role: .destructive, action: onRemove) {
                Label("移除此标签", systemImage: "trash")
            }
        }
    }
}

// MARK: - 原生自适应流式标签换行布局 (macOS 14 Layout 协议)

public struct FlowTagLayout: Layout {
    public var spacing: CGFloat = 6

    public init(spacing: CGFloat = 6) {
        self.spacing = spacing
    }

    public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let proposedW = proposal.width ?? 240
        let maxWidth = proposedW.isFinite ? max(80, proposedW) : 240
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var usedWidth: CGFloat = 0

        for sub in subviews {
            let rawSize = sub.sizeThatFits(ProposedViewSize(width: maxWidth, height: nil))
            let width = min(rawSize.width, maxWidth)
            if x + width > maxWidth && x > 0 {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            usedWidth = max(usedWidth, x + width)
            x += width + spacing
            rowHeight = max(rowHeight, rawSize.height)
        }
        let finalW = proposal.width != nil && proposedW.isFinite ? maxWidth : usedWidth
        return CGSize(width: finalW, height: y + rowHeight)
    }

    public func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0

        for sub in subviews {
            let rawSize = sub.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
            let clampedSize = CGSize(width: min(rawSize.width, bounds.width), height: rawSize.height)
            if x + clampedSize.width > bounds.maxX && x > bounds.minX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            sub.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(clampedSize))
            x += clampedSize.width + spacing
            rowHeight = max(rowHeight, clampedSize.height)
        }
    }
}
