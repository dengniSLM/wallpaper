import SwiftUI

// MARK: - 画廊顶部多维智能筛选栏（12 色卡圆点 + 明暗 + 比例 + 搜索缩放）

public struct FilterToolbarView: View {
    @Bindable var coordinator: AppCoordinator

    public init(coordinator: AppCoordinator) {
        self.coordinator = coordinator
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // 第一行：12 颗完整标准色卡圆点（固定完整展示，永不横向滚动切半颗） + 搜索框 + 数量统计
            HStack(spacing: 10) {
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
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(
                    Capsule()
                        .fill(Color.primary.opacity(0.045))
                )
                .fixedSize()

                Spacer(minLength: 8)

                // 即时关键词搜索框
                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    TextField("搜索标题、标签、画师、Pixiv...", text: $coordinator.galleryFilter.searchKeyword)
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
                .frame(minWidth: 150, idealWidth: 210, maxWidth: 260)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.primary.opacity(0.05))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                )

                // 壁纸总数与后台分析进度徽章
                HStack(spacing: 5) {
                    if coordinator.analyzingCount > 0 {
                        ProgressView()
                            .controlSize(.mini)
                        Text("分析中 \(coordinator.analyzingCount)")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Color.accentColor)
                    } else {
                        Text("共 \(coordinator.filteredWallpapers.count) 张")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                }
                .fixedSize()
            }

            // 第二行：使用 FlowTagLayout 流式自适应布局，空间充裕时单行舒展，窄空间自动优雅折行，永不左右切边
            HStack(alignment: .center, spacing: 8) {
                FlowTagLayout(spacing: 6) {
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

                    ForEach(AspectCategory.allCases) { aspect in
                        let active = coordinator.galleryFilter.aspectCategories.contains(aspect)
                        FilterPillButton(title: aspect.shortLabel, icon: aspect.iconName, isSelected: active) {
                            if active {
                                coordinator.galleryFilter.aspectCategories.remove(aspect)
                            } else {
                                coordinator.galleryFilter.aspectCategories.insert(aspect)
                            }
                        }
                    }

                    let is4KOnly = (coordinator.galleryFilter.minimumResolution == .uhd4K)
                    FilterPillButton(title: "4K+", icon: "sparkles.rectangle.stack", isSelected: is4KOnly) {
                        coordinator.galleryFilter.minimumResolution = is4KOnly ? nil : .uhd4K
                    }
                }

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
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(Color.accentColor.opacity(0.13)))
                    }
                    .buttonStyle(.plain)
                    .fixedSize()
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .background(.ultraThinMaterial)
        .overlay(alignment: .bottom) {
            Divider().opacity(0.6)
        }
    }
}
