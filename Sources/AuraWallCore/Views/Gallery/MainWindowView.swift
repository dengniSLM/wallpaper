import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: - 主管理窗口视图（现代分组导航边栏 + 画廊/规则/采集/设置 + 全局拖拽导入）

public struct MainWindowView: View {
    @Bindable var coordinator: AppCoordinator

    @State private var isDropTargeted: Bool = false
    @State private var isShowingSidebar: Bool = true
    @State private var showingNewAlbumSheet: Bool = false
    @State private var newAlbumName: String = ""

    public init(coordinator: AppCoordinator) {
        self.coordinator = coordinator
    }

    private var isGalleryMode: Bool {
        switch coordinator.selectedSection {
        case .rulesEngine, .webCollector, .settings:
            return false
        default:
            return true
        }
    }

    public var body: some View {
        VStack(spacing: 0) {
            // 顶部贯穿全窗口的平整分隔线，与下方左右分栏垂直分割线严丝合缝直角正交，彻底消除 NavigationSplitView 左上角怪异半圆弧与点击热区错位
            Divider().opacity(0.65)

            HStack(spacing: 0) {
                if isShowingSidebar {
                    sidebarContent
                        .frame(width: 220)
                        .background(Color(nsColor: .underPageBackgroundColor).opacity(0.45))

                    Divider().opacity(0.65)
                }

                detailContent
                    .frame(minWidth: 610, maxWidth: .infinity, maxHeight: .infinity)
            }
        }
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

            if isGalleryMode {
                ToolbarItemGroup(placement: .automatic) {
                    HStack(spacing: 5) {
                        Image(systemName: "square.grid.3x3")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        Slider(value: $coordinator.gridCardMinWidth, in: 170...360)
                            .frame(width: 72)
                        Image(systemName: "square.grid.2x2")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    .help("调整壁纸预览卡片大小")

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
                        Label(coordinator.sortOrder.rawValue, systemImage: "arrow.up.arrow.down")
                    }
                    .fixedSize()
                    .help("切换图库排序方式")
                }
            }

            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    openImportImagesPanel()
                } label: {
                    Label("导入壁纸", systemImage: "plus.rectangle.on.folder")
                }
                .help("导入本地图片或文件夹到托管图库")

                Button {
                    coordinator.switchNextWallpaper(reason: "工具栏手动切换下一张")
                } label: {
                    Label("换下一张", systemImage: "shuffle")
                }
                .help("在当前生效规则下立即切换下一张壁纸")

                if isGalleryMode {
                    Button {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
                            coordinator.isShowingInspector.toggle()
                        }
                    } label: {
                        Label("详情检视", systemImage: "sidebar.trailing")
                    }
                    .help("显示或隐藏右侧壁纸详情检视面板")
                }

                Button {
                    coordinator.selectedSection = .settings
                } label: {
                    Label("设置中心", systemImage: "gearshape")
                }
                .help("打开应用设置与站点 Cookie 鉴权中心 (⌘,)")
            }
        }
        // 设定黄金最小窗口尺寸 (220 左栏 + 684 画廊 + 296 检视器 = 1200)，配合流式换行从物理上杜绝任何边缘裁切
        .frame(minWidth: 1200, minHeight: 700)
        .overlay {
            // 全局拖拽导入毛玻璃高亮蒙层
            if isDropTargeted {
                ZStack {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(.ultraThinMaterial)
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(style: StrokeStyle(lineWidth: 2.5, dash: [10, 6]))
                        .foregroundStyle(Color.accentColor)
                        .padding(16)

                    VStack(spacing: 12) {
                        AuraWallLogoView(size: 56)
                            .shadow(color: Color.accentColor.opacity(0.28), radius: 12, x: 0, y: 6)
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
            // 底部全局轻提示胶囊
            if let message = coordinator.toastMessage {
                ToastBannerView(message: message)
                    .padding(.bottom, 22)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDroppedFileProviders(providers)
        }
        .sheet(isPresented: $showingNewAlbumSheet) {
            newAlbumDialog
        }
        .sheet(item: $coordinator.searchingOriginalWallpaper) { targetWP in
            OriginalSearchSheet(coordinator: coordinator, wallpaper: targetWP)
        }
    }

    // MARK: - 左侧智能分组导航边栏（高对比度现代玻璃胶囊导航，聚焦与后台状态均 100% 清晰）

    private var sidebarContent: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 10) {
                    AuraWallLogoView(size: 30)
                        .shadow(color: .black.opacity(0.18), radius: 4, x: 0, y: 2)

                    VStack(alignment: .leading, spacing: 1.5) {
                        Text("AuraWall")
                            .font(.system(size: 13.5, weight: .bold))
                        Text("灵境壁纸 · 智能调度")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.secondary)
                    }

                    Spacer(minLength: 4)

                    PulseDotView(color: coordinator.isEnginePaused ? .orange : .green)
                        .help(coordinator.isEnginePaused ? "规则调度引擎已暂停" : "规则调度引擎运行中")
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.primary.opacity(0.035))
                )

                sidebarGroup("图库与探索") {
                    sidebarRow(
                        title: "全部壁纸",
                        icon: "photo.on.rectangle.angled",
                        color: .blue,
                        badge: coordinator.wallpapers.filter { !$0.isGlobalBlocked }.count,
                        tag: .allWallpapers
                    )
                    sidebarRow(
                        title: "我的收藏",
                        icon: "heart.fill",
                        color: .pink,
                        badge: coordinator.wallpapers.filter { $0.isFavorite && !$0.isGlobalBlocked }.count,
                        tag: .favorites
                    )
                    sidebarRow(
                        title: "网页原图入库",
                        icon: "globe.asia.australia.fill",
                        color: .cyan,
                        badge: coordinator.wallpapers.filter { $0.sourcePlatform != .local && !$0.isGlobalBlocked }.count,
                        tag: .recentWeb
                    )
                    sidebarRow(
                        title: "当前桌面使用中",
                        icon: "desktopcomputer",
                        color: .green,
                        badge: coordinator.activeDesktopWallpaperIds.count,
                        tag: .activeOnDesktop
                    )
                }

                sidebarGroup("自动化与原图采集") {
                    sidebarCustomRow(
                        title: "智能条件规则",
                        icon: "bolt.badge.clock.fill",
                        color: .orange,
                        tag: .rulesEngine
                    ) {
                        Circle()
                            .fill(coordinator.isEnginePaused ? Color.orange : Color.green)
                            .frame(width: 7, height: 7)
                    }

                    sidebarCustomRow(
                        title: "网页原图采集",
                        icon: "arrow.down.circle.fill",
                        color: .blue,
                        tag: .webCollector
                    ) {
                        let activeJobs = coordinator.downloadTasks.filter {
                            $0.status == .resolving || $0.status == .downloading || $0.status == .analyzing
                        }.count
                        if activeJobs > 0 {
                            Text("\(activeJobs)")
                                .font(.system(size: 10, weight: .bold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(Capsule().fill(Color.accentColor))
                                .foregroundStyle(.white)
                        }
                    }

                    sidebarRow(
                        title: "应用设置中心",
                        icon: "gearshape.fill",
                        color: .gray,
                        badge: coordinator.configuredCredentialSitesCount,
                        tag: .settings
                    )
                }

                sidebarGroup("智能题材样式") {
                    let counts = coordinator.styleCounts
                    ForEach(WallpaperStyleCategory.allCases) { style in
                        let count = counts[style] ?? 0
                        sidebarRow(
                            title: style.rawValue,
                            icon: style.iconName,
                            color: .indigo,
                            badge: count,
                            tag: .style(style)
                        )
                    }
                }

                sidebarGroup("我的固定相册") {
                    ForEach(coordinator.albums, id: \.id) { album in
                        sidebarRow(
                            title: album.name,
                            icon: album.iconName,
                            color: .purple,
                            badge: album.wallpaperIds.count,
                            tag: .album(album.id)
                        )
                        .contextMenu {
                            Button("删除相册", role: .destructive) {
                                coordinator.deleteAlbum(album)
                            }
                        }
                    }

                    Button {
                        newAlbumName = ""
                        showingNewAlbumSheet = true
                    } label: {
                        HStack(spacing: 7) {
                            Image(systemName: "plus.circle")
                                .font(.system(size: 12))
                            Text("新建固定相册...")
                                .font(.system(size: 12))
                            Spacer()
                        }
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                    }
                    .buttonStyle(.plain)
                }

                sidebarGroup("本地实时监听目录") {
                    ForEach(coordinator.watchedFolders, id: \.id) { folder in
                        sidebarRow(
                            title: folder.displayName,
                            icon: "folder.fill",
                            color: .teal,
                            badge: folder.indexedCount,
                            tag: .folder(folder.id)
                        )
                        .contextMenu {
                            Button("立即重新扫描同步") {
                                coordinator.syncSingleWatchedFolder(folder, silent: false)
                            }
                            Button("在 Finder 中打开") {
                                NSWorkspace.shared.open(URL(fileURLWithPath: folder.folderPath))
                            }
                            Divider()
                            Button("解除监听绑定", role: .destructive) {
                                coordinator.removeWatchedFolder(folder)
                            }
                        }

                        // 自动列出该监听目录下的子文件夹分类（例如：图片、21：9、竖版图片、头像）
                        let subs = coordinator.subfolderCounts(for: folder.id)
                        ForEach(subs, id: \.name) { sub in
                            let subTag = AppCoordinator.SidebarSection.folderSubgroup(folder.id, sub.name)
                            let isSelected = (coordinator.selectedSection == subTag)
                            Button {
                                coordinator.selectedSection = subTag
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "arrow.turn.down.right")
                                        .font(.system(size: 10))
                                        .foregroundStyle(isSelected ? .white.opacity(0.85) : .secondary)
                                        .padding(.leading, 12)
                                    Image(systemName: "folder")
                                        .font(.system(size: 11))
                                        .foregroundStyle(isSelected ? .white : .teal)
                                    Text(sub.name)
                                        .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                                        .foregroundStyle(isSelected ? .white : .primary)
                                        .lineLimit(1)
                                    Spacer(minLength: 4)
                                    Text("\(sub.count)")
                                        .font(.system(size: 10, weight: .medium, design: .rounded))
                                        .foregroundStyle(isSelected ? .white : .secondary)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 1)
                                        .background(
                                            Capsule()
                                                .fill(isSelected ? Color.white.opacity(0.22) : Color.primary.opacity(0.06))
                                        )
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(isSelected ? Color.accentColor : Color.clear)
                                )
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    Button {
                        openBindFolderPanel()
                    } label: {
                        HStack(spacing: 7) {
                            Image(systemName: "folder.badge.plus")
                                .font(.system(size: 12))
                            Text("绑定监听文件夹...")
                                .font(.system(size: 12))
                            Spacer()
                        }
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                    }
                    .buttonStyle(.plain)
                }

                Divider().opacity(0.5)

                sidebarRow(
                    title: "已屏蔽列表",
                    icon: "eye.slash.fill",
                    color: .secondary,
                    badge: coordinator.wallpapers.filter(\.isGlobalBlocked).count,
                    tag: .blocked
                )
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 12)
        }
    }

    // MARK: - 右侧主内容动态分发

    @ViewBuilder
    private var detailContent: some View {
        switch coordinator.selectedSection {
        case .rulesEngine:
            RulesManagerView(coordinator: coordinator)
        case .webCollector:
            WebCollectorView(coordinator: coordinator)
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

    private func sidebarGroup<Content: View>(_ header: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(header)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .padding(.bottom, 3)
            content()
        }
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
                let isSelected = (coordinator.selectedSection == tag)
                Text("\(badge)")
                    .font(.system(size: 10, weight: .medium, design: .rounded))
                    .foregroundStyle(isSelected ? .white : .secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(
                        Capsule()
                            .fill(isSelected ? Color.white.opacity(0.22) : Color.primary.opacity(0.07))
                    )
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
        let isSelected = (coordinator.selectedSection == tag)
        return Button {
            coordinator.selectedSection = tag
        } label: {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(isSelected ? .white : color)
                    .frame(width: 18)
                Text(title)
                    .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? .white : .primary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                trailing()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isSelected ? Color.accentColor : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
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
    }

    public func openImportImagesPanel() {
        let panel = NSOpenPanel()
        panel.title = "选择要导入托管图库的图片或壁纸文件夹"
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.image, .folder]
        if panel.runModal() == .OK, !panel.urls.isEmpty {
            coordinator.importURLsToManagedLibrary(panel.urls)
        }
    }

    public func openBindFolderPanel() {
        let panel = NSOpenPanel()
        panel.title = "选择需要实时监听绑定的本地壁纸目录（不复制原图）"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            coordinator.addWatchedFolder(url: url)
        }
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
