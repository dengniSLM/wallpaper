import SwiftUI
import AppKit

// MARK: - 高性能虚拟化壁纸画廊网格视图

public struct WallpaperGridView: View {
    @Bindable var coordinator: AppCoordinator
    public var onRequestImportFiles: () -> Void
    public var onRequestBindFolder: () -> Void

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
        if items.isEmpty {
            emptyStateView
        } else {
            ScrollView {
                let effectiveMinW = coordinator.effectiveGridCardMinWidth
                let cardAspect = coordinator.galleryCardAspectRatio
                let columns = [
                    GridItem(.adaptive(minimum: effectiveMinW, maximum: effectiveMinW * 1.48), spacing: 16)
                ]
                LazyVGrid(columns: columns, spacing: 18) {
                    ForEach(items, id: \.id) { item in
                        WallpaperCardView(
                            item: item,
                            cardAspectRatio: cardAspect,
                            isSelected: coordinator.selectedWallpaperId == item.id,
                            isActiveOnDesktop: coordinator.activeDesktopWallpaperIds.contains(item.id),
                            coordinator: coordinator
                        )
                        .onTapGesture {
                            withAnimation(.spring(response: 0.24, dampingFraction: 0.85)) {
                                coordinator.selectedWallpaperId = item.id
                                if !coordinator.isShowingInspector {
                                    coordinator.isShowingInspector = true
                                }
                            }
                        }
                        .onTapGesture(count: 2) {
                            coordinator.applyWallpaperManually(item)
                        }
                    }
                }
                .padding(18)
            }
        }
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
                    coordinator.galleryFilter = SmartFilterCriteria()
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

// MARK: - 单张壁纸高质感微交互卡片

struct WallpaperCardView: View {
    let item: WallpaperItem
    let cardAspectRatio: CGFloat
    let isSelected: Bool
    let isActiveOnDesktop: Bool
    let coordinator: AppCoordinator

    @State private var isHovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // 16:10 预览画幅框
            GeometryReader { geo in
                ZStack {
                    AsyncThumbnailView(
                        fileURL: item.fileURL,
                        fileHash: item.fileHash,
                        primaryHex: item.primaryHex,
                        tier: .grid,
                        contentMode: .fill
                    )
                    .frame(width: geo.size.width, height: geo.size.height)
                    .scaleEffect(isHovering ? 1.04 : 1.0)
                    .animation(.spring(response: 0.32, dampingFraction: 0.82), value: isHovering)

                    // 顶部状态角标层
                    VStack {
                        HStack(spacing: 6) {
                            if isActiveOnDesktop {
                                HStack(spacing: 4) {
                                    Circle()
                                        .fill(.green)
                                        .frame(width: 6, height: 6)
                                    Text("桌面使用中")
                                        .font(.system(size: 10, weight: .bold))
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Capsule().fill(.ultraThinMaterial))
                                .foregroundStyle(.primary)
                            } else if item.sourcePlatform != .local {
                                Text(item.sourcePlatform.displayName)
                                    .font(.system(size: 10, weight: .semibold))
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3)
                                    .background(Capsule().fill(.black.opacity(0.55)))
                                    .foregroundStyle(.white)
                            }

                            Spacer()

                            if item.isFavorite || isHovering {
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
                        .padding(8)

                        Spacer()

                        // 底部悬浮操作栏 vs 常驻色卡分辨率微标
                        if isHovering {
                            HStack(spacing: 8) {
                                Button {
                                    coordinator.applyWallpaperManually(item, scalingMode: .fill)
                                } label: {
                                    Label("设为壁纸", systemImage: "desktopcomputer")
                                        .font(.system(size: 11, weight: .semibold))
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 5)
                                        .background(Capsule().fill(Color.accentColor))
                                        .foregroundStyle(.white)
                                }
                                .buttonStyle(.plain)

                                Button {
                                    coordinator.applyWallpaperManually(item, scalingMode: .fitWithDominantColor)
                                } label: {
                                    Text("适应留白")
                                        .font(.system(size: 11, weight: .medium))
                                        .padding(.horizontal, 9)
                                        .padding(.vertical, 5)
                                        .background(Capsule().fill(.ultraThinMaterial))
                                        .foregroundStyle(.primary)
                                }
                                .buttonStyle(.plain)
                                .help("不裁剪原图，自动提取主色调填充屏幕留白区域")

                                Spacer()
                            }
                            .padding(8)
                            .background(
                                LinearGradient(
                                    colors: [.clear, .black.opacity(0.62)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                            .transition(.opacity)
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

                                Spacer()

                                if item.aspectCategory == .ultrawide || item.aspectCategory == .portrait {
                                    Text(item.aspectCategory.shortLabel)
                                        .font(.system(size: 9, weight: .semibold))
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 2)
                                        .background(RoundedRectangle(cornerRadius: 4).fill(.black.opacity(0.55)))
                                        .foregroundStyle(.white.opacity(0.92))
                                }

                                Text(item.resolutionTier.rawValue)
                                    .font(.system(size: 9, weight: .bold))
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 2)
                                    .background(RoundedRectangle(cornerRadius: 4).fill(.black.opacity(0.58)))
                                    .foregroundStyle(.white)
                            }
                            .padding(8)
                        }
                    }
                }
            }
            .aspectRatio(cardAspectRatio, contentMode: .fit)
            .animation(.spring(response: 0.34, dampingFraction: 0.84), value: cardAspectRatio)
            .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(
                        isSelected ? Color.accentColor : (isActiveOnDesktop ? Color.green.opacity(0.75) : Color.primary.opacity(0.08)),
                        lineWidth: isSelected ? 2.5 : (isActiveOnDesktop ? 1.8 : 1)
                    )
            )
            .shadow(color: .black.opacity(isHovering ? 0.16 : 0.06), radius: isHovering ? 10 : 5, x: 0, y: 3)

            // 卡片底部标题（优先展示原站原始命名）与画师/题材分类
            HStack(spacing: 6) {
                Text(item.displayTitle)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                    .foregroundStyle(.primary)

                Spacer(minLength: 4)

                if let author = item.authorName, !author.isEmpty {
                    Text("@\(author)")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .frame(maxWidth: 80, alignment: .trailing)
                }

                Text(item.styleCategory.rawValue)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(Capsule().fill(Color.primary.opacity(0.05)))
                    .fixedSize()
            }
            .padding(.horizontal, 2)
        }
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.16)) {
                isHovering = hovering
            }
        }
        .contextMenu {
            cardContextMenu
        }
    }

    // MARK: - 右键快捷上下文菜单

    @ViewBuilder
    private var cardContextMenu: some View {
        Button {
            coordinator.applyWallpaperManually(item, scalingMode: .fill)
        } label: {
            Label("设为全部屏幕壁纸 (充满裁剪)", systemImage: "desktopcomputer")
        }

        Button {
            coordinator.applyWallpaperManually(item, scalingMode: .fitWithDominantColor)
        } label: {
            Label("设为全部屏幕壁纸 (适应+主色留白)", systemImage: "aspectratio")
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

        if item.artworkId != nil {
            Button {
                coordinator.syncSinglePlatformMetadata(for: item, silent: false)
            } label: {
                Label("同步原站原始命名与标签", systemImage: "arrow.triangle.2.circlepath")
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

        Divider()

        Button {
            coordinator.toggleGlobalBlock(item)
        } label: {
            Label(item.isGlobalBlocked ? "从屏蔽列表恢复" : "移入屏蔽列表", systemImage: "eye.slash")
        }

        Button(role: .destructive) {
            coordinator.deleteWallpaper(item)
        } label: {
            Label(item.storageType == .managed ? "删除壁纸并移至废纸篓" : "从图库移除此引用", systemImage: "trash")
        }
    }
}
