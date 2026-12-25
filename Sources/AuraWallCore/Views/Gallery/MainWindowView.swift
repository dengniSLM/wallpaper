import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: - 主管理窗口视图（现代分组导航边栏 + 画廊/规则/采集/设置 + 全局拖拽导入）

public struct MainWindowView: View {
    @Bindable var coordinator: AppCoordinator

    @State private var isDropTargeted: Bool = false
    @State private var showingNewAlbumSheet: Bool = false
    @State private var newAlbumName: String = ""

    public init(coordinator: AppCoordinator) {
        self.coordinator = coordinator
    }

    public var body: some View {
        ZStack(alignment: .bottom) {
            NavigationSplitView {
                sidebarContent
                    .navigationSplitViewColumnWidth(min: 215, ideal: 235, max: 280)
            } detail: {
                detailContent
            }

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
                        Image(systemName: "square.and.arrow.down.on.square.fill")
                            .font(.system(size: 44))
                            .foregroundStyle(Color.accentColor)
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

            // 底部全局轻提示胶囊
            if let message = coordinator.toastMessage {
                ToastBannerView(message: message)
                    .padding(.bottom, 22)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .zIndex(100)
            }
        }
        .frame(minWidth: 1040, minHeight: 680)
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDroppedFileProviders(providers)
        }
        .sheet(isPresented: $showingNewAlbumSheet) {
            newAlbumDialog
        }
    }

    // MARK: - 左侧智能分组导航边栏

    private var sidebarContent: some View {
        List(selection: $coordinator.selectedSection) {
            Section("图库与探索") {
                sidebarRow(
                    title: "全部壁纸",
                    icon: "photo.on.rectangle.angled",
                    color: .accentColor,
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

            Section("自动化与原图采集") {
                NavigationLink(value: AppCoordinator.SidebarSection.rulesEngine) {
                    HStack(spacing: 8) {
                        Image(systemName: "bolt.badge.clock.fill")
                            .foregroundStyle(.orange)
                            .frame(width: 18)
                        Text("智能条件规则")
                        Spacer()
                        Circle()
                            .fill(coordinator.isEnginePaused ? Color.orange : Color.green)
                            .frame(width: 7, height: 7)
                    }
                }

                NavigationLink(value: AppCoordinator.SidebarSection.webCollector) {
                    HStack(spacing: 8) {
                        Image(systemName: "arrow.down.circle.fill")
                            .foregroundStyle(.blue)
                            .frame(width: 18)
                        Text("网页原图采集")
                        Spacer()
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
                }

                NavigationLink(value: AppCoordinator.SidebarSection.settings) {
                    HStack(spacing: 8) {
                        Image(systemName: "gearshape.fill")
                            .foregroundStyle(.secondary)
                            .frame(width: 18)
                        Text("偏好与目录设置")
                    }
                }
            }

            Section("智能题材样式") {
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

            Section {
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
                    Label("新建固定相册...", systemImage: "plus.circle")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .padding(.vertical, 2)
            } header: {
                Text("我的固定相册")
            }

            Section {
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
                }

                Button {
                    openBindFolderPanel()
                } label: {
                    Label("绑定监听文件夹...", systemImage: "folder.badge.plus")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .padding(.vertical, 2)
            } header: {
                Text("本地实时监听目录")
            }

            Section {
                sidebarRow(
                    title: "已屏蔽列表",
                    icon: "eye.slash.fill",
                    color: .secondary,
                    badge: coordinator.wallpapers.filter(\.isGlobalBlocked).count,
                    tag: .blocked
                )
            }
        }
        .listStyle(.sidebar)
        .toolbar {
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
            }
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

                if coordinator.isShowingInspector {
                    WallpaperInspectorView(coordinator: coordinator)
                        .transition(.move(edge: .trailing))
                }
            }
        }
    }

    private func sidebarRow(
        title: String,
        icon: String,
        color: Color,
        badge: Int,
        tag: AppCoordinator.SidebarSection
    ) -> some View {
        NavigationLink(value: tag) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .foregroundStyle(color)
                    .frame(width: 18)
                Text(title)
                    .lineLimit(1)
                Spacer()
                if badge > 0 {
                    Text("\(badge)")
                        .font(.system(size: 10, weight: .medium, design: .rounded))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(Color.primary.opacity(0.06)))
                }
            }
        }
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
