import SwiftUI
import AppKit

// MARK: - 顶部菜单栏常驻快捷微交互面板

public struct MenuBarPopoverView: View {
    @Bindable var coordinator: AppCoordinator
    public var onOpenMainWindow: () -> Void
    public var onOpenSettings: (() -> Void)?

    @State private var showQuickURLInput: Bool = false
    @State private var quickURLText: String = ""

    public init(
        coordinator: AppCoordinator,
        onOpenMainWindow: @escaping () -> Void,
        onOpenSettings: (() -> Void)? = nil
    ) {
        self.coordinator = coordinator
        self.onOpenMainWindow = onOpenMainWindow
        self.onOpenSettings = onOpenSettings
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            topHeaderBar
            activeScreensPreviewCard
            ruleHitAndCountdownBanner
            quickActionsGrid
            clipboardCollectorBanner
            Divider().opacity(0.6)
            bottomFooterBar
        }
        .padding(14)
        .frame(width: 356)
        .background(
            HighRefreshWindowConfigurator(
                appearanceMode: coordinator.appAppearanceMode,
                isRuntimeManaged: !coordinator.isInMemoryOnly,
                syncCanvasBackground: false
            )
            .frame(width: 0, height: 0)
        )
        .onAppear {
            coordinator.refreshClipboardDetection()
        }
    }

    // MARK: - 1. 顶部品牌与引擎状态栏

    private var topHeaderBar: some View {
        HStack {
            HStack(spacing: 8) {
                AuraWallLogoView(size: 22)
                Text("AuraWall")
                    .font(.system(size: 14, weight: .bold))
            }

            Spacer()

            Button {
                if coordinator.isEnginePaused {
                    coordinator.enableAutoRotationImmediately(applyNextNow: true)
                } else {
                    coordinator.pauseAutoRotation()
                }
            } label: {
                HStack(spacing: 5) {
                    if coordinator.isEnginePaused {
                        Image(systemName: "play.fill")
                            .font(.system(size: 8.5, weight: .bold))
                        Text("开启轮播")
                            .font(.system(size: 10.5, weight: .semibold))
                    } else {
                        Circle()
                            .fill(Color.green)
                            .frame(width: 6, height: 6)
                        Text("自动轮播中")
                            .font(.system(size: 10, weight: .semibold))
                    }
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(
                    Capsule()
                        .fill(coordinator.isEnginePaused ? Color.accentColor : Color.primary.opacity(0.06))
                )
                .foregroundStyle(coordinator.isEnginePaused ? Color.white : Color.primary)
            }
            .buttonStyle(.plain)
            .help(coordinator.isEnginePaused ? "点击一键开启壁纸自动轮播" : "点击暂停自动壁纸轮播")
        }
    }

    // MARK: - 2. 当前屏幕壁纸微缩卡片

    private var activeScreensPreviewCard: some View {
        Group {
            if let current = coordinator.primaryActiveWallpaper {
                Color.clear
                    .frame(height: 142)
                    .overlay {
                        AsyncThumbnailView(
                            fileURL: current.fileURL,
                            fileHash: current.fileHash,
                            primaryHex: current.primaryHex,
                            tier: .grid,
                            contentMode: .fill,
                            focalPoint: current.resolvedFocalPoint
                        )
                    }
                    .clipped()
                    .overlay {
                        LinearGradient(
                            colors: [.clear, .black.opacity(0.76)],
                            startPoint: .center,
                            endPoint: .bottom
                        )
                    }
                    .overlay(alignment: .bottomLeading) {
                        HStack(alignment: .bottom) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(current.displayTitle)
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                Text(previewSubtitle(for: current))
                                    .font(.system(size: 10))
                                    .foregroundStyle(.white.opacity(0.84))
                                    .lineLimit(1)
                            }
                            Spacer()
                            if let badgeText = activePreviewBadgeText {
                                Text(badgeText)
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2.5)
                                    .background(Capsule().fill(.black.opacity(0.52)))
                            }
                        }
                        .padding(10)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.1), lineWidth: 1)
                    )
                    .contextMenu {
                        if coordinator.canOpenAuthorWorks(for: current) {
                            Button {
                                coordinator.openAuthorWorksInBrowser(for: current)
                            } label: {
                                Label(
                                    coordinator.authorWorksMenuTitle(for: current),
                                    systemImage: "arrow.up.right.square"
                                )
                            }
                        }

                        if let pageUrl = current.sourcePageUrl, let url = URL(string: pageUrl) {
                            Button {
                                NSWorkspace.shared.open(url)
                            } label: {
                                Label("在浏览器打开来源网页", systemImage: "safari")
                            }
                        }

                        if coordinator.canOpenAuthorWorks(for: current) || current.sourcePageUrl != nil {
                            Divider()
                        }

                        Button {
                            coordinator.selectedWallpaperId = current.id
                            coordinator.selectedSection = .allWallpapers
                            if !coordinator.isShowingInspector {
                                coordinator.isShowingInspector = true
                            }
                            onOpenMainWindow()
                        } label: {
                            Label("在主窗口图库中定位此图", systemImage: "macwindow")
                        }

                        Button {
                            NSWorkspace.shared.activateFileViewerSelecting([current.fileURL])
                        } label: {
                            Label("在 Finder 中显示原文件", systemImage: "folder")
                        }
                    }
            }
        }
    }

    // MARK: - 3. 当前轮播源、下次轮换倒计时与快捷间隔切换

    private var ruleHitAndCountdownBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: coordinator.isWallpaperLocked ? "lock.fill" : coordinator.rotationSourceMode.iconName)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(coordinator.isWallpaperLocked ? .orange : Color.accentColor)

            VStack(alignment: .leading, spacing: 2) {
                if let lockText = coordinator.lockStatusDescription {
                    Text(lockText)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.orange)
                } else if coordinator.rotationSourceMode == .smartRules {
                    let ruleLabel = coordinator.activeRule.map { "智能规则【\($0.name)】生效中" } ?? "智能调度【默认兜底池】"
                    Text(ruleLabel)
                        .font(.system(size: 11, weight: .semibold))
                        .lineLimit(1)
                } else {
                    Text("直连轮播【\(coordinator.activeRotationSourceTitle)】")
                        .font(.system(size: 11, weight: .semibold))
                        .lineLimit(1)
                }

                Text(countdownSubtitle)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            Menu {
                Section("轮播图库来源") {
                    ForEach([RotationSourceMode.allWallpapers, .favoritesOnly, .smartRules]) { mode in
                        Button {
                            coordinator.selectRotationSourceMode(mode)
                        } label: {
                            HStack {
                                Text(mode.displayName)
                                if coordinator.rotationSourceMode == mode {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                    if let pl = coordinator.customRotationPlaylist {
                        Button {
                            coordinator.selectRotationSourceMode(.customPlaylist)
                        } label: {
                            HStack {
                                Text("指定列表：\(pl.title)")
                                if coordinator.rotationSourceMode == .customPlaylist {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                }
                Divider()
                Section("自动更换间隔") {
                    ForEach([5, 15, 30, 45, 60, 120], id: \.self) { mins in
                        Button {
                            coordinator.updateActiveRotationInterval(minutes: mins)
                        } label: {
                            HStack {
                                Text("每 \(AppCoordinator.formatRotationInterval(mins))")
                                if coordinator.effectiveRotationMinutes == mins {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                }
                Divider()
                Section("多桌面空间 (Spaces)") {
                    ForEach(DesktopSpaceWallpaperMode.allCases) { spaceMode in
                        Button {
                            coordinator.desktopSpaceMode = spaceMode
                        } label: {
                            HStack {
                                Text(spaceMode.displayName)
                                if coordinator.desktopSpaceMode == spaceMode {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                    if coordinator.isIndependentSpaceWallpaperMode && coordinator.environment.hasMultipleSpacesOnAnyScreen {
                        Button("仅更换当前桌面壁纸") {
                            coordinator.switchNextWallpaperForCurrentSpaceOnly(reason: "菜单栏仅更换当前桌面壁纸")
                        }
                    }
                }
            } label: {
                Text(AppCoordinator.formatRotationInterval(max(5, coordinator.effectiveRotationMinutes), compact: true))
                    .font(.system(size: 10.5, weight: .semibold))
            }
            .controlSize(.small)
            .fixedSize()
            .help("快捷切换轮播图库来源与自动更换间隔")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color.primary.opacity(0.045))
        )
    }

    private var activePreviewBadgeText: String? {
        let screenCount = coordinator.environment.screens.count
        let primarySpaces = coordinator.primaryScreenSpaces
        if coordinator.isIndependentSpaceWallpaperMode,
           primarySpaces.count >= 2,
           let actSpace = coordinator.primaryActiveSpace {
            if screenCount > 1 {
                return "\(screenCount) 屏 · \(actSpace.displayTitle)/\(primarySpaces.count)"
            }
            return "\(actSpace.displayTitle) / 共 \(primarySpaces.count) 桌面"
        }
        if screenCount > 1 {
            return "\(screenCount) 台显示器"
        }
        return nil
    }

    private func previewSubtitle(for item: WallpaperItem) -> String {
        if let author = item.authorName?.trimmingCharacters(in: .whitespacesAndNewlines), !author.isEmpty {
            return "@\(author) · \(item.formattedDimensions) · \(item.styleCategory.rawValue)"
        }
        return "\(item.formattedDimensions) · \(item.styleCategory.rawValue) · \(item.standardColor.displayName)系"
    }

    private var countdownSubtitle: String {
        if coordinator.isEnginePaused {
            return "自动轮播已暂停，点击右上角可一键开启"
        }
        if coordinator.isWallpaperLocked {
            return "解锁后将自动恢复定时轮播"
        }
        if let nextDate = coordinator.nextRotationDate {
            let remainingSeconds = max(0, Int(nextDate.timeIntervalSinceNow))
            let mins = max(1, Int(ceil(Double(remainingSeconds) / 60.0)))
            return "距下次更换约 \(mins) 分钟 · 候选 \(coordinator.activeRotationCandidateCount) 张"
        }
        return "随环境变化时自动切换 · 外观：\(coordinator.environment.appearance.displayName)"
    }

    // MARK: - 4. 四大日常高频快捷微交互

    private var quickActionsGrid: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                // 一键换下一张
                Button {
                    coordinator.switchNextWallpaper(reason: "菜单栏手动换下一张")
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "shuffle")
                        Text("换下一张")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 24)
                }
                .buttonStyle(.borderedProminent)

                // 临时锁定当前壁纸 / 一键解锁
                if coordinator.isWallpaperLocked {
                    Button {
                        coordinator.unlockWallpaper()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "lock.open.fill")
                            Text("解除锁定")
                                .font(.system(size: 12, weight: .medium))
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 24)
                    }
                    .buttonStyle(.bordered)
                    .tint(.orange)
                } else {
                    Menu {
                        Button("锁定 30 分钟") { coordinator.lockCurrentWallpaper(forMinutes: 30) }
                        Button("锁定 1 小时") { coordinator.lockCurrentWallpaper(forMinutes: 60) }
                        Button("锁定 4 小时") { coordinator.lockCurrentWallpaper(forMinutes: 240) }
                        Divider()
                        Button("持续锁定直到手动解锁") { coordinator.lockCurrentWallpaper(forMinutes: nil) }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "lock")
                            Text("锁定此图")
                                .font(.system(size: 12, weight: .medium))
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 24)
                    }
                    .frame(width: 118)
                }
            }

            // 快捷正负反馈：收藏 & 在当前规则屏蔽
            if let current = coordinator.primaryActiveWallpaper {
                HStack(spacing: 8) {
                    Button {
                        coordinator.toggleFavorite(current)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: current.isFavorite ? "heart.fill" : "heart")
                                .foregroundStyle(current.isFavorite ? .pink : .primary)
                            Text(current.isFavorite ? "已收藏" : "收藏此图")
                                .font(.system(size: 11, weight: .medium))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5)
                    }
                    .buttonStyle(.bordered)

                    Button {
                        coordinator.blockCurrentWallpaperInActiveRule()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "eye.slash")
                            Text("在当前规则屏蔽")
                                .font(.system(size: 11, weight: .medium))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5)
                    }
                    .buttonStyle(.bordered)
                    .help("将此图从当前生效规则池中剔除，并立即换下一张")
                }
            }
        }
    }

    // MARK: - 5. 剪贴板网页壁纸链接智能嗅探与快速下载

    @ViewBuilder
    private var clipboardCollectorBanner: some View {
        if let detectedURL = coordinator.detectedClipboardURL {
            HStack(spacing: 8) {
                Image(systemName: "arrow.down.circle.fill")
                    .foregroundStyle(Color.accentColor)
                    .font(.system(size: 15))
                VStack(alignment: .leading, spacing: 1) {
                    Text("检测到剪贴板壁纸链接")
                        .font(.system(size: 11, weight: .semibold))
                    Text(detectedURL.host ?? detectedURL.absoluteString)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                Button("下载原图") {
                    coordinator.collectFromWebURLString(detectedURL.absoluteString)
                }
                .controlSize(.small)
                .buttonStyle(.borderedProminent)
            }
            .padding(9)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color.accentColor.opacity(0.11))
            )
        } else if showQuickURLInput {
            HStack(spacing: 6) {
                TextField("粘贴 Pixiv / Wallhaven 等链接...", text: $quickURLText)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
                    .font(.system(size: 11))
                    .onSubmit {
                        if !quickURLText.isEmpty {
                            coordinator.collectFromWebURLString(quickURLText)
                            quickURLText = ""
                            showQuickURLInput = false
                        }
                    }
                Button("下载") {
                    coordinator.collectFromWebURLString(quickURLText)
                    quickURLText = ""
                    showQuickURLInput = false
                }
                .controlSize(.small)
                .disabled(quickURLText.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
    }

    // MARK: - 6. 底部主窗口唤起与退出控制

    private var bottomFooterBar: some View {
        HStack {
            Button {
                onOpenMainWindow()
            } label: {
                Label("打开图库与规则主窗口", systemImage: "macwindow")
                    .font(.system(size: 12, weight: .medium))
            }
            .buttonStyle(.plain)

            Spacer()

            Button {
                withAnimation { showQuickURLInput.toggle() }
            } label: {
                Image(systemName: "link.badge.plus")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("手动粘贴网页链接下载原图")
            .padding(.trailing, 6)

            Button {
                if let onOpenSettings {
                    onOpenSettings()
                } else {
                    coordinator.openSettings()
                    onOpenMainWindow()
                }
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("打开应用设置与站点 Cookie 鉴权中心")
            .padding(.trailing, 6)

            Button {
                NSApplication.shared.terminate(nil)
            } label: {
                Text("退出")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
    }
}
