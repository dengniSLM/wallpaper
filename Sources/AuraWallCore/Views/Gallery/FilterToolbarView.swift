import SwiftUI

// MARK: - 画廊顶部多维智能筛选栏（12 色卡圆点 + 明暗 + 比例 + 搜索缩放）

public struct FilterToolbarView: View {
    @Bindable var coordinator: AppCoordinator

    public init(coordinator: AppCoordinator) {
        self.coordinator = coordinator
    }

    public var body: some View {
        VStack(spacing: 10) {
            // 第一行：12 标准色系圆点矩阵 + 搜索框 + 排序 + 卡片缩放 + 检视器开关
            HStack(spacing: 12) {
                // 12 色卡选择区
                HStack(spacing: 4) {
                    Image(systemName: "paintpalette.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .padding(.trailing, 2)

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
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(
                    Capsule()
                        .fill(Color.primary.opacity(0.04))
                )

                if !coordinator.galleryFilter.isEmpty {
                    Button {
                        withAnimation(.spring(response: 0.25, dampingFraction: 0.82)) {
                            coordinator.galleryFilter = SmartFilterCriteria()
                        }
                    } label: {
                        Label("重置筛选", systemImage: "xmark.circle.fill")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("清空所有颜色、明暗、比例与搜索过滤条件")
                }

                Spacer(minLength: 8)

                // 即时关键词检索框
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    TextField("搜索标题、标签、画师、Pixiv...", text: $coordinator.galleryFilter.searchKeyword)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                        .frame(minWidth: 140, maxWidth: 210)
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
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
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
                            .font(.system(size: 11))
                        Text(coordinator.sortOrder.rawValue)
                            .font(.system(size: 12, weight: .medium))
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(Color.primary.opacity(0.05))
                    )
                }
                .menuStyle(.borderlessButton)
                .fixedSize()

                // 缩略图尺寸滑块
                HStack(spacing: 5) {
                    Image(systemName: "square.grid.3x3")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                    Slider(value: $coordinator.gridCardMinWidth, in: 170...380)
                        .frame(width: 72)
                    Image(systemName: "square.grid.2x2")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }

                // 右侧详情检视器显隐开关
                Button {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
                        coordinator.isShowingInspector.toggle()
                    }
                } label: {
                    Image(systemName: "sidebar.trailing")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(coordinator.isShowingInspector ? Color.accentColor : .secondary)
                        .padding(6)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(coordinator.isShowingInspector ? Color.accentColor.opacity(0.14) : Color.clear)
                        )
                }
                .buttonStyle(.plain)
                .help("显示/隐藏右侧壁纸详情检视面板")
            }

            // 第二行：明暗调胶囊 + 画幅比例胶囊 + 4K超清过滤 + 后台识别状态
            HStack(spacing: 8) {
                // 明暗度多选胶囊
                HStack(spacing: 5) {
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
                }

                Divider().frame(height: 14)

                // 画幅比例胶囊
                HStack(spacing: 5) {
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
                }

                Divider().frame(height: 14)

                // 4K+ 高清快捷过滤
                let is4KOnly = (coordinator.galleryFilter.minimumResolution == .uhd4K)
                FilterPillButton(title: "4K+ 超清", icon: "sparkles.rectangle.stack", isSelected: is4KOnly) {
                    coordinator.galleryFilter.minimumResolution = is4KOnly ? nil : .uhd4K
                }

                Spacer()

                // 后台智能提色与 Vision 分析进度提示
                if coordinator.analyzingCount > 0 {
                    HStack(spacing: 6) {
                        ProgressView()
                            .controlSize(.small)
                        Text("离线识别中 (\(coordinator.analyzingCount))")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Text("共 \(coordinator.filteredWallpapers.count) 张壁纸")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 11)
        .background(.ultraThinMaterial)
        .overlay(alignment: .bottom) {
            Divider().opacity(0.6)
        }
    }
}
