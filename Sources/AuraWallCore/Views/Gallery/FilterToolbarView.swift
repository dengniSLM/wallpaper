import SwiftUI

// MARK: - 画廊顶部多维智能筛选栏（12 色卡圆点 + 明暗 + 比例 + 搜索缩放）

public struct FilterToolbarView: View {
    @Bindable var coordinator: AppCoordinator

    public init(coordinator: AppCoordinator) {
        self.coordinator = coordinator
    }

    public var body: some View {
        VStack(spacing: 8) {
            // 第一行：弹性色卡滚动带 + 搜索框 + 排序 + 卡片缩放 + 检视器开关（零横向溢出）
            HStack(spacing: 10) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 3) {
                        Image(systemName: "paintpalette.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .padding(.trailing, 3)

                        ForEach(StandardColorCategory.allCases) { colorCat in
                            let selected = coordinator.galleryFilter.colorCategories.contains(colorCat)
                            ColorDotButton(category: colorCat, isSelected: selected) {
                                withAnimation(.spring(response: 0.24, dampingFraction: 0.8)) {
                                    if selected {
                                        coordinator.galleryFilter.colorCategories.remove(colorCat)
                                    } else {
                                        coordinator.galleryFilter.colorCategories.insert(colorCat)
                                    }
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3.5)
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 325)
                .background(
                    Capsule()
                        .fill(Color.primary.opacity(0.045))
                )

                if !coordinator.galleryFilter.isEmpty {
                    Button {
                        withAnimation(.spring(response: 0.25, dampingFraction: 0.82)) {
                            coordinator.galleryFilter = SmartFilterCriteria()
                        }
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "xmark.circle.fill")
                            Text("重置")
                        }
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(Color.accentColor.opacity(0.12)))
                    }
                    .buttonStyle(.plain)
                    .fixedSize()
                    .help("清空所有颜色、明暗、比例与搜索过滤条件")
                }

                Spacer(minLength: 4)

                // 弹性即时关键词检索框
                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    TextField("搜索标题、标签、Pixiv...", text: $coordinator.galleryFilter.searchKeyword)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                    if !coordinator.galleryFilter.searchKeyword.isEmpty {
                        Button {
                            coordinator.galleryFilter.searchKeyword = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .frame(minWidth: 115, idealWidth: 175, maxWidth: 220)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.primary.opacity(0.05))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                )

                // 排序方式菜单
                Menu {
                    ForEach(AppCoordinator.SortOrder.allCases) { order in
                        Button {
                            if order == .random {
                                coordinator.reshuffleRandomSort()
                            } else {
                                coordinator.sortOrder = order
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
                            .font(.system(size: 10))
                        Text(coordinator.sortOrder.rawValue)
                            .font(.system(size: 11, weight: .medium))
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(Color.primary.opacity(0.05))
                    )
                }
                .menuStyle(.borderlessButton)
                .fixedSize()

                // 缩略图尺寸滑块
                HStack(spacing: 4) {
                    Image(systemName: "square.grid.3x3")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                    Slider(value: $coordinator.gridCardMinWidth, in: 165...360)
                        .frame(width: 58)
                    Image(systemName: "square.grid.2x2")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
                .fixedSize()

                // 右侧详情检视器显隐开关
                Button {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
                        coordinator.isShowingInspector.toggle()
                    }
                } label: {
                    Image(systemName: "sidebar.trailing")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(coordinator.isShowingInspector ? Color.accentColor : .secondary)
                        .padding(5.5)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(coordinator.isShowingInspector ? Color.accentColor.opacity(0.14) : Color.clear)
                        )
                }
                .buttonStyle(.plain)
                .fixedSize()
                .help("显示/隐藏右侧壁纸详情检视面板")
            }

            // 第二行：横向可滑动胶囊带（窄窗永不撑破边界） + 右侧固定计数/进度区
            HStack(spacing: 10) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(BrightnessLevel.allCases) { level in
                            let active = coordinator.galleryFilter.brightnessLevels.contains(level)
                            FilterPillButton(title: level.displayName, icon: level.iconName, isSelected: active) {
                                if active {
                                    coordinator.galleryFilter.brightnessLevels.remove(level)
                                } else {
                                    coordinator.galleryFilter.brightnessLevels.insert(level)
                                }
                            }
                        }

                        Divider().frame(height: 13).padding(.horizontal, 2)

                        ForEach(AspectCategory.allCases) { aspect in
                            let active = coordinator.galleryFilter.aspectCategories.contains(aspect)
                            FilterPillButton(title: aspect.displayName, icon: aspect.iconName, isSelected: active) {
                                if active {
                                    coordinator.galleryFilter.aspectCategories.remove(aspect)
                                } else {
                                    coordinator.galleryFilter.aspectCategories.insert(aspect)
                                }
                            }
                        }

                        Divider().frame(height: 13).padding(.horizontal, 2)

                        let is4KOnly = (coordinator.galleryFilter.minimumResolution == .uhd4K)
                        FilterPillButton(title: "4K+ 超清", icon: "sparkles.rectangle.stack", isSelected: is4KOnly) {
                            coordinator.galleryFilter.minimumResolution = is4KOnly ? nil : .uhd4K
                        }
                    }
                    .padding(.vertical, 1)
                }

                // 右侧固定统计与分析进度
                HStack(spacing: 6) {
                    if coordinator.analyzingCount > 0 {
                        ProgressView()
                            .controlSize(.mini)
                        Text("智能分析剩余 \(coordinator.analyzingCount) 张 ·")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Color.accentColor)
                    }
                    Text("共 \(coordinator.filteredWallpapers.count) 张")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .fixedSize()
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(.ultraThinMaterial)
        .overlay(alignment: .bottom) {
            Divider().opacity(0.6)
        }
    }
}
