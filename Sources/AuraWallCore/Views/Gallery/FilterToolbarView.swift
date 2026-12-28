import SwiftUI

// MARK: - 画廊顶部多维智能筛选栏（12 色卡圆点 + 明暗 + 比例 + 搜索缩放）

public struct FilterToolbarView: View {
    @Bindable var coordinator: AppCoordinator

    public init(coordinator: AppCoordinator) {
        self.coordinator = coordinator
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // 第一行：12 颗完整标准色卡圆点 + 即时搜索框 + 排序下拉胶囊 + 卡片尺寸缩放胶囊 + 刷新胶囊
            HStack(spacing: 6) {
                HStack(spacing: 2.5) {
                    Image(systemName: "paintpalette.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .padding(.trailing, 2)

                    ForEach(StandardColorCategory.allCases) { colorCat in
                        let selected = coordinator.galleryFilter.colorCategories.contains(colorCat)
                        ColorDotButton(category: colorCat, isSelected: selected) {
                            withAnimation(AuraWallAnimation.galleryFilter) {
                                if selected {
                                    coordinator.galleryFilter.colorCategories.remove(colorCat)
                                } else {
                                    coordinator.galleryFilter.colorCategories.insert(colorCat)
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 8.5)
                .padding(.vertical, 4)
                .background(
                    Capsule()
                        .fill(Color.primary.opacity(0.045))
                )
                .fixedSize()

                Spacer(minLength: 4)

                // 即时关键词搜索框
                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    TextField(
                        coordinator.galleryFilter.requiredTags.isEmpty ? "搜索壁纸" : "再搜索",
                        text: $coordinator.galleryFilter.searchKeyword
                    )
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                    if !coordinator.galleryFilter.searchKeyword.isEmpty {
                        Button {
                            withAnimation(AuraWallAnimation.galleryFilter) {
                                coordinator.galleryFilter.searchKeyword = ""
                            }
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .transition(.opacity.combined(with: .scale(scale: 0.8)))
                    }
                }
                .animation(AuraWallAnimation.pillMicro, value: coordinator.galleryFilter.searchKeyword.isEmpty)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .frame(minWidth: 94, idealWidth: 176, maxWidth: 235)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.primary.opacity(0.05))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                )

                // 图库排序胶囊（下沉归位至画廊栏并完整展示当前排序名称）
                sortOrderMenuCapsule

                // 卡片列宽缩放控制胶囊（紧凑等高，彻底替代顶栏突兀原生粗大 Slider）
                cardZoomStepperCapsule

                // 画廊与当前目录一键刷新胶囊（紧凑等高，支持 ⌘R 快捷键）
                refreshGalleryCapsule
            }

            // 第二行：FlowTagLayout 流式筛选胶囊 + 右侧总数徽章与「一键轮播此列表」快捷触发
            HStack(alignment: .center, spacing: 6) {
                FlowTagLayout(spacing: 5) {
                    ForEach(BrightnessLevel.allCases) { level in
                        let active = coordinator.galleryFilter.brightnessLevels.contains(level)
                        FilterPillButton(title: level.displayName, icon: level.iconName, isSelected: active) {
                            withAnimation(AuraWallAnimation.galleryFilter) {
                                if active {
                                    coordinator.galleryFilter.brightnessLevels.remove(level)
                                } else {
                                    coordinator.galleryFilter.brightnessLevels.insert(level)
                                }
                            }
                        }
                    }

                    // 尺寸比例胶囊：点击单选切换（再次点击已选中项恢复全部），同步联动下方画廊卡片画幅比例变形
                    ForEach(AspectCategory.allCases) { aspect in
                        let active = coordinator.galleryFilter.aspectCategories.contains(aspect)
                        FilterPillButton(title: aspect.shortLabel, icon: aspect.iconName, isSelected: active) {
                            withAnimation(AuraWallAnimation.galleryFilter) {
                                if active && coordinator.galleryFilter.aspectCategories.count == 1 {
                                    coordinator.galleryFilter.aspectCategories.removeAll()
                                } else {
                                    coordinator.galleryFilter.aspectCategories = [aspect]
                                }
                            }
                        }
                    }

                    let is4KOnly = (coordinator.galleryFilter.minimumResolution == .uhd4K)
                    FilterPillButton(title: "4K+", icon: "sparkles.rectangle.stack", isSelected: is4KOnly) {
                        withAnimation(AuraWallAnimation.galleryFilter) {
                            coordinator.galleryFilter.minimumResolution = is4KOnly ? nil : .uhd4K
                        }
                    }

                    // 采集与溯源来源下拉筛选胶囊（默认低调仅显「来源」，可一键查找未关联出处的本地壁纸或按具体站点细分）
                    sourcePlatformMenuCapsule

                    // 仅在临时开启「显示本地 R-18 壁纸」期间动态浮现 R-18 专项筛选胶囊与一键恢复隐藏锁（平时彻底无痕）
                    if coordinator.showLocalR18InGallery {
                        let onlyR18Active = coordinator.galleryFilter.onlyR18
                        Button {
                            withAnimation(AuraWallAnimation.galleryFilter) {
                                coordinator.galleryFilter.onlyR18.toggle()
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: onlyR18Active ? "checkmark.circle.fill" : "flame.fill")
                                    .font(.system(size: 10, weight: .semibold))
                                Text("R-18 (\(coordinator.localR18WallpaperCount))")
                                    .font(.system(size: 11.5, weight: .semibold))
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(
                                Capsule().fill(
                                    onlyR18Active
                                    ? Color(hex: "#E11D48")
                                    : Color(hex: "#E11D48").opacity(0.13)
                                )
                            )
                            .overlay(
                                Capsule().strokeBorder(Color(hex: "#E11D48").opacity(onlyR18Active ? 0.9 : 0.42), lineWidth: 1)
                            )
                            .foregroundStyle(onlyR18Active ? .white : Color(hex: "#E11D48"))
                        }
                        .buttonStyle(PressablePillButtonStyle())
                        .fixedSize()
                        .help(onlyR18Active ? "正在仅查看本地 R-18 壁纸，再次点击显示全部" : "筛选仅查看本地 R-18 壁纸")

                        Button {
                            coordinator.setShowLocalR18InGallery(false)
                        } label: {
                            HStack(spacing: 3.5) {
                                Image(systemName: "eye.slash.fill")
                                    .font(.system(size: 10, weight: .semibold))
                                Text("隐藏 R-18")
                                    .font(.system(size: 11, weight: .semibold))
                            }
                            .padding(.horizontal, 8.5)
                            .padding(.vertical, 5)
                            .background(Capsule().fill(Color.primary.opacity(0.06)))
                            .foregroundStyle(.secondary)
                        }
                        .buttonStyle(PressablePillButtonStyle())
                        .fixedSize()
                        .help("立即恢复无痕隐藏本地 R-18 壁纸（关闭主窗口时也会自动隐藏）")
                    }

                    // 已激活的冷暖调筛选胶囊（由详情检视器点击冷暖徽章联动触发）
                    ForEach(Array(coordinator.galleryFilter.warmthLevels).sorted(by: { $0.rawValue < $1.rawValue })) { warmth in
                        Button {
                            withAnimation(AuraWallAnimation.galleryFilter) {
                                _ = coordinator.galleryFilter.warmthLevels.remove(warmth)
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "thermometer.medium")
                                    .font(.system(size: 10, weight: .semibold))
                                Text(warmth.displayName)
                                    .font(.system(size: 11.5, weight: .semibold))
                                Image(systemName: "xmark")
                                    .font(.system(size: 8.5, weight: .bold))
                                    .opacity(0.75)
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(Capsule().fill(Color.accentColor.opacity(0.16)))
                            .overlay(Capsule().strokeBorder(Color.accentColor.opacity(0.55), lineWidth: 1))
                            .foregroundStyle(Color.accentColor)
                        }
                        .buttonStyle(PressablePillButtonStyle())
                        .fixedSize()
                        .transition(.opacity.combined(with: .scale(scale: 0.88)))
                        .help("点击移除「\(warmth.displayName)」筛选")
                    }

                    // 已激活的标签相关搜索胶囊（点击可单独移除该标签筛选）
                    ForEach(coordinator.galleryFilter.requiredTags, id: \.self) { activeTag in
                        Button {
                            withAnimation(AuraWallAnimation.galleryFilter) {
                                coordinator.removeFilteredTag(activeTag)
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "tag.fill")
                                    .font(.system(size: 9.5, weight: .semibold))
                                Text(activeTag)
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .lineLimit(1)
                                Image(systemName: "xmark")
                                    .font(.system(size: 8.5, weight: .bold))
                                    .opacity(0.78)
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(Capsule().fill(Color.pink.opacity(0.15)))
                            .overlay(Capsule().strokeBorder(Color.pink.opacity(0.55), lineWidth: 1))
                            .foregroundStyle(Color.pink)
                        }
                        .buttonStyle(PressablePillButtonStyle())
                        .fixedSize()
                        .transition(.opacity.combined(with: .scale(scale: 0.88)))
                        .help("正在筛选标签「\(activeTag)」，点击移除此标签")
                    }

                    if !coordinator.galleryFilter.isEmpty {
                        Button {
                            withAnimation(AuraWallAnimation.galleryFilter) {
                                coordinator.galleryFilter = SmartFilterCriteria()
                            }
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "xmark.circle.fill")
                                Text("重置")
                            }
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(Capsule().fill(Color.accentColor.opacity(0.13)))
                        }
                        .buttonStyle(PressablePillButtonStyle())
                        .fixedSize()
                        .transition(.opacity.combined(with: .scale(scale: 0.88)))
                    }
                }
                .animation(AuraWallAnimation.pillMicro, value: coordinator.galleryFilter)

                Spacer(minLength: 4)

                // 壁纸数量进度徽章 + 一键轮播当前画廊列表按钮
                HStack(spacing: 6) {
                    countAndProgressBadge
                    rotateCurrentListButton
                }
                .fixedSize()
                .animation(AuraWallAnimation.pillMicro, value: coordinator.canRotateCurrentGallery)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .background(AuraWallSurfaceColors.toolbarBackground)
        .overlay(alignment: .bottom) {
            Divider().opacity(0.6)
        }
    }

    // MARK: - 画廊专属来源、排序与卡片尺寸缩放胶囊

    private var sourcePlatformMenuCapsule: some View {
        let activePlatforms = coordinator.galleryFilter.sourcePlatforms
        let isActive = !activePlatforms.isEmpty
        let pillLabel = coordinator.galleryFilter.sourceFilterSummaryLabel ?? "来源"
        let pillIcon: String = {
            if activePlatforms == [.local] {
                return WallpaperSourcePlatform.local.iconName
            }
            if activePlatforms.count == 1, let single = activePlatforms.first {
                return single.iconName
            }
            return "globe"
        }()

        return HStack(spacing: 4) {
            Menu {
                let counts = coordinator.currentContextSourceCounts

                Button {
                    withAnimation(AuraWallAnimation.galleryFilter) {
                        coordinator.applySourcePlatformFilter([])
                    }
                } label: {
                    HStack {
                        Text("全部来源 (\(counts.totalCount))")
                        if activePlatforms.isEmpty {
                            Image(systemName: "checkmark")
                        }
                    }
                }

                Divider()

                Button {
                    withAnimation(AuraWallAnimation.galleryFilter) {
                        coordinator.applySourcePlatformFilter([.local])
                    }
                } label: {
                    HStack {
                        Text("本地（未关联出处） (\(counts.localUnlinkedCount))")
                        if activePlatforms == [.local] {
                            Image(systemName: "checkmark")
                        }
                    }
                }

                Button {
                    withAnimation(AuraWallAnimation.galleryFilter) {
                        coordinator.applySourcePlatformFilter(WallpaperSourcePlatform.allWebPlatforms)
                    }
                } label: {
                    HStack {
                        Text("已关联采集出处 (\(counts.linkedWebTotalCount))")
                        if activePlatforms == WallpaperSourcePlatform.allWebPlatforms {
                            Image(systemName: "checkmark")
                        }
                    }
                }

                let visibleWebPlatforms = WallpaperSourcePlatform.allCases.filter { plat in
                    plat != .local && (
                        (counts.byPlatform[plat] ?? 0) > 0 ||
                        (coordinator.platformWallpaperCounts[plat] ?? 0) > 0 ||
                        (activePlatforms.count == 1 && activePlatforms.contains(plat))
                    )
                }

                if !visibleWebPlatforms.isEmpty {
                    Divider()

                    ForEach(visibleWebPlatforms) { plat in
                        let platCount = counts.byPlatform[plat] ?? 0
                        let isSingleSelected = (activePlatforms == [plat])
                        Button {
                            withAnimation(AuraWallAnimation.galleryFilter) {
                                coordinator.applySourcePlatformFilter([plat])
                            }
                        } label: {
                            HStack {
                                Text("\(plat.filterMenuTitle) (\(platCount))")
                                if isSingleSelected {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                }
            } label: {
                HStack(spacing: 3.5) {
                    Image(systemName: pillIcon)
                        .font(.system(size: 11, weight: .medium))
                    Text(pillLabel)
                        .font(.system(size: 12, weight: isActive ? .semibold : .regular))
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8.5, weight: .bold))
                        .opacity(0.75)
                }
                .foregroundStyle(isActive ? Color.accentColor : Color.primary.opacity(0.82))
            }
            .menuIndicator(.hidden)
            .buttonStyle(.plain)
            .fixedSize()

            if isActive {
                Button {
                    withAnimation(AuraWallAnimation.galleryFilter) {
                        coordinator.applySourcePlatformFilter([])
                    }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(Color.accentColor.opacity(0.85))
                        .padding(.leading, 2)
                        .padding(.vertical, 2)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("清除「\(pillLabel)」来源筛选")
            }
        }
        .padding(.horizontal, 8.5)
        .padding(.vertical, 5)
        .background(
            Capsule()
                .fill(isActive ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.04))
        )
        .overlay(
            Capsule()
                .strokeBorder(
                    isActive ? Color.accentColor.opacity(0.65) : Color.primary.opacity(0.08),
                    lineWidth: 1
                )
        )
        .fixedSize()
        .animation(AuraWallAnimation.pillMicro, value: isActive)
        .help(isActive ? "正在按「\(pillLabel)」筛选，点击切换来源或点 × 清除" : "按采集与溯源来源筛选（可查找未关联出处的本地壁纸或指定站点作品）")
    }

    private var sortOrderMenuCapsule: some View {
        Menu {
            ForEach(AppCoordinator.SortOrder.allCases) { order in
                Button {
                    withAnimation(AuraWallAnimation.galleryFilter) {
                        if order == .random {
                            coordinator.reshuffleRandomSort()
                        } else {
                            coordinator.sortOrder = order
                        }
                    }
                } label: {
                    HStack {
                        Text(order.rawValue)
                        if coordinator.sortOrder == order {
                            Image(systemName: "checkmark")
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "arrow.up.arrow.down")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                Text(coordinator.sortOrder.rawValue)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.primary.opacity(0.86))
            }
        }
        .menuStyle(.borderlessButton)
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(
            Capsule()
                .fill(Color.primary.opacity(0.05))
        )
        .overlay(
            Capsule()
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
        .fixedSize()
        .help("切换图库排序方式")
    }

    private var cardZoomStepperCapsule: some View {
        let canShrink = coordinator.gridCardMinWidth > 172
        let canEnlarge = coordinator.gridCardMinWidth < 358

        return HStack(spacing: 2) {
            Button {
                withAnimation(AuraWallAnimation.galleryFilter) {
                    coordinator.gridCardMinWidth = max(170, coordinator.gridCardMinWidth - 35)
                }
            } label: {
                Image(systemName: "minus")
                    .font(.system(size: 10, weight: .bold))
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!canShrink)
            .opacity(canShrink ? 0.85 : 0.32)
            .help("缩小预览卡片（展示更多列）")

            Button {
                withAnimation(AuraWallAnimation.galleryFilter) {
                    coordinator.gridCardMinWidth = 240
                }
            } label: {
                Image(systemName: coordinator.gridCardMinWidth >= 285 ? "square.grid.2x2" : "square.grid.3x3")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("点击重置为标准卡片大小")

            Button {
                withAnimation(AuraWallAnimation.galleryFilter) {
                    coordinator.gridCardMinWidth = min(360, coordinator.gridCardMinWidth + 35)
                }
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 10, weight: .bold))
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!canEnlarge)
            .opacity(canEnlarge ? 0.85 : 0.32)
            .help("放大预览卡片（查看细节）")
        }
        .padding(.horizontal, 5)
        .padding(.vertical, 3.5)
        .background(
            Capsule()
                .fill(Color.primary.opacity(0.05))
        )
        .overlay(
            Capsule()
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
        .fixedSize()
    }

    private var refreshGalleryCapsule: some View {
        let isBusy = coordinator.isRefreshingLibraryView
        return Button {
            coordinator.refreshCurrentGalleryView()
        } label: {
            Group {
                if isBusy {
                    ProgressView()
                        .controlSize(.mini)
                } else {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: 22, height: 20)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 4)
        .padding(.vertical, 3.5)
        .background(
            Capsule()
                .fill(Color.primary.opacity(0.05))
        )
        .overlay(
            Capsule()
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
        .fixedSize()
        .disabled(isBusy)
        .help(
            coordinator.sortOrder == .random
            ? "刷新图库同步状态并重新随机排列 (⌘R)"
            : "刷新当前图库与本地监听目录 (⌘R)"
        )
    }

    private var countAndProgressBadge: some View {
        let filteredCount = coordinator.filteredWallpapers.count
        return HStack(spacing: 5) {
            if coordinator.analyzingCount > 0 {
                ProgressView()
                    .controlSize(.mini)
                Text("分析中 \(coordinator.analyzingCount)")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                    .contentTransition(.numericText())
            } else if coordinator.metadataSyncRemainingCount > 0 {
                ProgressView()
                    .controlSize(.mini)
                Text("同步 \(coordinator.metadataSyncRemainingCount) · 共 \(filteredCount) 张")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                    .contentTransition(.numericText())
            } else {
                Text("共 \(filteredCount) 张")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .contentTransition(.numericText())
            }
        }
        .animation(AuraWallAnimation.pillMicro, value: filteredCount)
    }

    @ViewBuilder
    private var rotateCurrentListButton: some View {
        if coordinator.canRotateCurrentGallery {
            let isRotatingThis = coordinator.isCurrentGalleryActivelyRotating
            Button {
                withAnimation(.spring(response: 0.26, dampingFraction: 0.84)) {
                    coordinator.toggleOrStartRotatingCurrentGallery()
                }
            } label: {
                HStack(spacing: 4.5) {
                    if isRotatingThis {
                        Circle()
                            .fill(Color.green)
                            .frame(width: 6.5, height: 6.5)
                        Text("此列表轮播中")
                            .font(.system(size: 11.5, weight: .semibold))
                    } else {
                        Image(systemName: "play.fill")
                            .font(.system(size: 9.5, weight: .bold))
                        Text("轮播此列表")
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(
                    Capsule()
                        .fill(isRotatingThis ? Color.green.opacity(0.15) : Color.accentColor.opacity(0.12))
                )
                .overlay(
                    Capsule()
                        .strokeBorder(
                            isRotatingThis ? Color.green.opacity(0.55) : Color.accentColor.opacity(0.42),
                            lineWidth: 1
                        )
                )
                .foregroundStyle(isRotatingThis ? Color.green : Color.accentColor)
            }
            .buttonStyle(PressablePillButtonStyle())
            .transition(.opacity.combined(with: .scale(scale: 0.92)))
            .help(
                isRotatingThis
                ? "当前正在自动轮播「\(coordinator.currentGalleryDisplayTitle)」，点击可暂停轮播"
                : "一键将「\(coordinator.currentGalleryDisplayTitle)」设为自动轮播壁纸池并立即开始轮播"
            )
        }
    }
}
