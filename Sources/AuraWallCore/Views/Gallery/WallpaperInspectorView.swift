import SwiftUI
import AppKit

// MARK: - 右侧壁纸详情检视面板（预览模拟、色板复制、标签编辑、网页溯源、多屏精准应用）

public struct WallpaperInspectorView: View {
    @Bindable var coordinator: AppCoordinator
    @State private var previewScaling: WallpaperScalingMode = .fill
    @State private var newTagInput: String = ""

    public init(coordinator: AppCoordinator) {
        self.coordinator = coordinator
    }

    public var body: some View {
        Group {
            if let item = coordinator.selectedWallpaper ?? coordinator.primaryActiveWallpaper {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        previewSection(for: item)
                        quickApplySection(for: item)
                        colorDNAInfoSection(for: item)
                        specsAndSourceSection(for: item)
                        styleAndTagsSection(for: item)
                        albumsMembershipSection(for: item)
                    }
                    .padding(16)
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
        .frame(width: 315)
        .background(.ultraThinMaterial)
        .overlay(alignment: .leading) {
            Divider().opacity(0.6)
        }
    }

    // MARK: - 1. 屏幕填充实时预览框

    private func previewSection(for item: WallpaperItem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack {
                // 模拟屏幕适应留白时的主色调氛围背景色
                let backdropNS = (NSColor(hexString: item.primaryHex) ?? .darkGray)
                    .ambientBackdropColor(preferDark: coordinator.environment.appearance == .dark)
                Color(nsColor: backdropNS)

                AsyncThumbnailView(
                    fileURL: item.fileURL,
                    fileHash: item.fileHash,
                    primaryHex: item.primaryHex,
                    tier: .preview,
                    contentMode: previewScaling == .fill ? .fill : .fit
                )
                .padding(previewScaling == .fitWithDominantColor ? 10 : (previewScaling == .center ? 22 : 0))
            }
            .frame(height: 176)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
            )

            TextField("壁纸名称", text: Binding(
                get: { item.title },
                set: { newVal in
                    item.title = newVal
                    item.rebuildSearchableText()
                    try? coordinator.modelContext.save()
                }
            ))
            .textFieldStyle(.plain)
            .font(.system(size: 14, weight: .semibold))
        }
    }

    // MARK: - 2. 屏幕缩放选择与一键应用

    private func quickApplySection(for item: WallpaperItem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("填充模式", selection: $previewScaling) {
                ForEach(WallpaperScalingMode.allCases) { mode in
                    Text(mode.shortName).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            HStack(spacing: 8) {
                Button {
                    coordinator.applyWallpaperManually(item, scalingMode: previewScaling)
                } label: {
                    Label("应用到桌面", systemImage: "desktopcomputer")
                        .font(.system(size: 12, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                }
                .buttonStyle(.borderedProminent)

                if coordinator.environment.screens.count >= 2 {
                    Menu {
                        ForEach(coordinator.environment.screens) { sc in
                            Button("应用至 \(sc.localizedName)") {
                                coordinator.applyWallpaperManually(item, toScreen: sc, scalingMode: previewScaling)
                            }
                        }
                    } label: {
                        Image(systemName: "display.2")
                            .padding(.vertical, 4)
                    }
                    .frame(width: 36)
                }

                Button {
                    coordinator.toggleFavorite(item)
                } label: {
                    Image(systemName: item.isFavorite ? "heart.fill" : "heart")
                        .foregroundStyle(item.isFavorite ? .pink : .primary)
                        .padding(.vertical, 4)
                }
                .help(item.isFavorite ? "取消收藏" : "加入收藏")
            }
        }
        .padding(12)
        .glassCard(cornerRadius: 12)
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

            // 调色板条
            HStack(spacing: 6) {
                ForEach(Array(item.paletteHexList.enumerated()), id: \.offset) { _, hex in
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(hex, forType: .string)
                        coordinator.showToast("已复制色号 \(hex)")
                    } label: {
                        VStack(spacing: 4) {
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(Color(hex: hex))
                                .frame(height: 28)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .strokeBorder(Color.primary.opacity(0.15), lineWidth: 0.8)
                                )
                            Text(hex)
                                .font(.system(size: 9, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }

            Divider().opacity(0.5)

            HStack(spacing: 6) {
                infoBadge(icon: "circle.fill", iconColor: item.standardColor.swatchColor, text: "\(item.standardColor.displayName)系")
                infoBadge(icon: item.brightnessLevel.iconName, iconColor: .secondary, text: item.brightnessLevel.displayName)
                infoBadge(icon: "thermometer.medium", iconColor: .secondary, text: item.warmthLevel.displayName)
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

            if item.sourcePlatform != .local || item.authorName != nil {
                Divider().opacity(0.5)
                specRow(key: "采集来源", value: item.sourcePlatform.displayName)
                if let author = item.authorName, !author.isEmpty {
                    specRow(key: "画师/作者", value: author)
                }
                if let artId = item.artworkId, !artId.isEmpty {
                    specRow(key: "作品 ID", value: artId)
                }
            }

            HStack(spacing: 8) {
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([item.fileURL])
                } label: {
                    Label("在 Finder 显示", systemImage: "folder")
                        .font(.system(size: 11))
                        .frame(maxWidth: .infinity)
                }
                .controlSize(.small)

                if let urlStr = item.sourcePageUrl, let url = URL(string: urlStr) {
                    Button {
                        NSWorkspace.shared.open(url)
                    } label: {
                        Label("打开原网页", systemImage: "arrow.up.right.square")
                            .font(.system(size: 11))
                            .frame(maxWidth: .infinity)
                    }
                    .controlSize(.small)
                }
            }
            .padding(.top, 4)
        }
        .padding(12)
        .glassCard(cornerRadius: 12)
    }

    // MARK: - 5. 题材样式切换与多源标签编辑

    private func styleAndTagsSection(for item: WallpaperItem) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("题材样式与标签", systemImage: "tag.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Picker("", selection: Binding(
                    get: { item.styleCategory },
                    set: { newCat in
                        item.styleCategory = newCat
                        try? coordinator.modelContext.save()
                        coordinator.reloadAllDataFromStore()
                    }
                )) {
                    ForEach(WallpaperStyleCategory.allCases) { cat in
                        Text(cat.rawValue).tag(cat)
                    }
                }
                .labelsHidden()
                .controlSize(.small)
                .frame(width: 115)
            }

            // 标签流展示
            let tags = item.tags
            if !tags.isEmpty {
                FlowTagLayout(spacing: 6) {
                    ForEach(tags) { entry in
                        HStack(spacing: 4) {
                            if entry.source == .vision {
                                Image(systemName: "sparkles")
                                    .font(.system(size: 8))
                            } else if entry.source == .web {
                                Image(systemName: "globe")
                                    .font(.system(size: 8))
                            }
                            Text(entry.name)
                                .font(.system(size: 11))
                            Button {
                                coordinator.removeTag(entry, from: item)
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 8, weight: .bold))
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .background(
                            Capsule()
                                .fill(tagColor(for: entry.source).opacity(0.14))
                        )
                        .foregroundStyle(tagColor(for: entry.source))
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
        guard !newTagInput.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        coordinator.addManualTag(newTagInput, to: item)
        newTagInput = ""
    }

    private func tagColor(for source: TagSourceType) -> Color {
        switch source {
        case .vision: return .purple
        case .web: return .blue
        case .folder: return .orange
        case .manual: return .accentColor
        }
    }

    private func specRow(key: String, value: String) -> some View {
        HStack {
            Text(key)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .font(.system(size: 11, weight: .medium))
                .lineLimit(1)
        }
    }

    private func infoBadge(icon: String, iconColor: Color, text: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 9))
                .foregroundStyle(iconColor)
            Text(text)
                .font(.system(size: 10, weight: .medium))
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3.5)
        .background(Capsule().fill(Color.primary.opacity(0.06)))
    }
}

// MARK: - 原生自适应流式标签换行布局 (macOS 14 Layout 协议)

public struct FlowTagLayout: Layout {
    public var spacing: CGFloat = 6

    public init(spacing: CGFloat = 6) {
        self.spacing = spacing
    }

    public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? 280
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0

        for sub in subviews {
            let size = sub.sizeThatFits(.unspecified)
            if x + size.width > maxWidth && x > 0 {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: maxWidth, height: y + rowHeight)
    }

    public func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0

        for sub in subviews {
            let size = sub.sizeThatFits(.unspecified)
            if x + size.width > bounds.maxX && x > bounds.minX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            sub.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}
