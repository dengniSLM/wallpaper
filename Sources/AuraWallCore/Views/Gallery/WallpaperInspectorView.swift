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
        .background(.ultraThinMaterial)
        .overlay(alignment: .leading) {
            Divider().opacity(0.6)
        }
    }

    // MARK: - 1. 屏幕填充实时预览框（支持超宽带鱼屏与超长竖图严丝合缝裁剪/留白）

    private func previewBoxHeight(for item: WallpaperItem) -> CGFloat {
        switch item.aspectCategory {
        case .portrait: return 224
        case .ultrawide: return 134
        case .square: return 190
        case .standardLandscape: return 166
        }
    }

    private func previewSection(for item: WallpaperItem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            GeometryReader { geo in
                let backdropNS = (NSColor(hexString: item.primaryHex) ?? .darkGray)
                    .ambientBackdropColor(preferDark: coordinator.environment.appearance == .dark)
                ZStack {
                    Color(nsColor: backdropNS)

                    AsyncThumbnailView(
                        fileURL: item.fileURL,
                        fileHash: item.fileHash,
                        primaryHex: item.primaryHex,
                        tier: .preview,
                        contentMode: previewScaling == .fill ? .fill : .fit
                    )
                    .padding(previewScaling == .fitWithDominantColor ? 10 : (previewScaling == .center ? 22 : 0))
                    .frame(width: geo.size.width, height: geo.size.height)
                }
            }
            .frame(height: previewBoxHeight(for: item))
            .animation(.spring(response: 0.3, dampingFraction: 0.85), value: item.aspectCategory)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
            )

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
                        Label(author, systemImage: "paintbrush.pointed.fill")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Color.accentColor)
                            .lineLimit(1)
                    }
                    if item.originalTitle != nil && item.originalTitle != item.title {
                        Text("· 原文件: \(item.localFileName)")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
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
                    Label("设为壁纸", systemImage: "desktopcomputer")
                        .font(.system(size: 12, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 3)
                }
                .buttonStyle(.borderedProminent)

                if coordinator.environment.screens.count >= 2 {
                    Menu {
                        ForEach(Array(coordinator.environment.screens.enumerated()), id: \.element.id) { idx, sc in
                            Button("屏幕 \(idx + 1): \(sc.localizedName) (\(sc.pixelWidth)×\(sc.pixelHeight))") {
                                coordinator.applyWallpaperManually(item, toScreen: sc, scalingMode: previewScaling)
                            }
                        }
                    } label: {
                        Label("单屏", systemImage: "display.2")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .fixedSize()
                    .help("单独指定应用到某一台连接的显示器")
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
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(hex, forType: .string)
                        coordinator.showToast("已复制色号 \(hex)")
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
                if let origTitle = item.originalTitle, !origTitle.isEmpty {
                    specRow(key: "原始命名", value: origTitle)
                }
                if let author = item.authorName, !author.isEmpty {
                    specRow(key: "画师/作者", value: author)
                }
                if let artId = item.artworkId, !artId.isEmpty {
                    specRow(key: "作品 ID", value: artId)
                }
            }

            // 全网搜原图与同步原站标签快捷栏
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

                if item.artworkId != nil {
                    Button {
                        coordinator.syncSinglePlatformMetadata(for: item, silent: false)
                    } label: {
                        Label("同步原站标签", systemImage: "arrow.triangle.2.circlepath")
                            .font(.system(size: 11))
                            .frame(maxWidth: .infinity)
                    }
                    .controlSize(.small)
                    .help("从 Pixiv / Wallhaven / Konachan 拉取作品原始命名、画师名与官方中文标签")
                }
            }
            .padding(.top, 4)

            HStack(spacing: 6) {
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
        }
        .padding(12)
        .glassCard(cornerRadius: 12)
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
                    coordinator.reanalyzeWallpaper(item)
                } label: {
                    Image(systemName: "wand.and.stars")
                        .font(.system(size: 11, weight: .semibold))
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.pink)
                .help("重新执行本地 AI 题材分类与角色/美学标签识别（保留手动与原站标签）")

                Spacer(minLength: 4)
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
                .frame(width: 106)
            }

            // 标签流展示
            let tags = item.tags
            if !tags.isEmpty {
                FlowTagLayout(spacing: 6) {
                    ForEach(tags) { entry in
                        HStack(spacing: 4) {
                            if entry.source == .character {
                                Image(systemName: "person.fill")
                                    .font(.system(size: 8.5, weight: .bold))
                            } else if entry.source == .vision {
                                Image(systemName: "sparkles")
                                    .font(.system(size: 8))
                            } else if entry.source == .web {
                                Image(systemName: "globe")
                                    .font(.system(size: 8))
                            }
                            Text(entry.name)
                                .font(.system(size: 11, weight: entry.source == .character ? .semibold : .regular))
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
                                .fill(tagColor(for: entry.source).opacity(entry.source == .character ? 0.17 : 0.14))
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
        case .character: return .pink
        case .vision: return .purple
        case .web: return .blue
        case .folder: return .orange
        case .manual: return .accentColor
        }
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
