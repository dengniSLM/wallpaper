import SwiftUI
import AppKit

// MARK: - 统一应用设置中心（通用调度 · 多站点 Cookie 解析与鉴权验证 · 图库目录 · 采集服务与缓存）

public struct SettingsView: View {
    @Bindable var coordinator: AppCoordinator
    public var onRequestBindFolder: () -> Void

    @State private var managedPathDisplay: String = StorageService.shared.managedLibraryDirectory.path
    @State private var weatherCityInput: String = ""
    @State private var collectorPortInput: String = ""
    @State private var cacheBytes: Int64 = 0
    @State private var cachedThumbCount: Int = 0
    @State private var launchAtLogin: Bool = false
    /// 控制各站点凭证卡片是否展开明文多行编辑框（默认在已填写后采用脱敏折叠防窥屏）
    @State private var revealedSites: Set<CredentialSite> = []
    @State private var isRevealingMetadataToken: Bool = false

    public init(coordinator: AppCoordinator, onRequestBindFolder: @escaping () -> Void) {
        self.coordinator = coordinator
        self.onRequestBindFolder = onRequestBindFolder
    }

    public var body: some View {
        VStack(spacing: 0) {
            topTabHeaderBar
            Divider().opacity(0.6)

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    switch coordinator.selectedSettingsTab {
                    case .general:
                        generalAndPowerSection
                        defaultScheduleAndFallbackSection
                        privacyAndContentRatingSection
                        discoverAutoScheduleSection
                    case .aiEngine:
                        aiModelEngineCard
                        libraryBatchReanalyzeCard
                    case .credentials:
                        credentialsOverviewBanner
                        ForEach(CredentialSite.allCases) { site in
                            siteCredentialCard(for: site)
                        }
                        globalUserAgentCard
                    case .storage:
                        storageAndFoldersSection
                        metadataCenterAndSyncSection
                        duplicateMergeQuickCard
                        builtInDemoPackSection
                    case .services:
                        liveWeatherAndLocationSection
                        collectorServerConfigSection
                        metadataBatchSyncConfigSection
                        thumbnailPerformanceCacheSection
                    }
                }
                .padding(22)
            }
        }
        .onAppear {
            weatherCityInput = coordinator.contextMonitor.weatherCityQuery
            collectorPortInput = String(coordinator.collectorServerPort)
            launchAtLogin = coordinator.launchAtLoginEnabled
            coordinator.refreshMetadataCenterObservableStats()
            refreshCacheSize()
        }
        .onChange(of: coordinator.contextMonitor.weatherCityQuery) { _, newCity in
            if weatherCityInput != newCity {
                weatherCityInput = newCity
            }
        }
        .onChange(of: coordinator.settingsRefreshRevision) { _, _ in
            launchAtLogin = coordinator.launchAtLoginEnabled
            refreshCacheSize()
        }
    }

    // MARK: - 顶部标题与四大分区胶囊导航栏

    private var topTabHeaderBar: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("应用设置中心")
                        .font(.system(size: 20, weight: .bold))
                    Text("统一管理全局交互偏好、默认壁纸轮换策略、多站点完整 Cookie 自动解析与鉴权验证、混合图库目录及本地服务。")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }

                Spacer()

                HStack(spacing: 8) {
                    let validCount = CredentialSite.allCases.filter {
                        coordinator.validationStatus(for: $0).state == .valid
                    }.count
                    let configuredCount = coordinator.configuredCredentialSitesCount

                    HStack(spacing: 5) {
                        Image(systemName: validCount > 0 ? "checkmark.shield.fill" : "key.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(validCount > 0 ? .green : .secondary)
                        Text(configuredCount > 0 ? "已配置 \(configuredCount) 站 (\(validCount) 已验证)" : "站点凭证未配置")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(validCount > 0 ? .green : .secondary)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Capsule().fill((validCount > 0 ? Color.green : Color.primary).opacity(0.09)))

                    Button {
                        coordinator.refreshSettingsContext()
                    } label: {
                        Label("刷新", systemImage: "arrow.clockwise")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .controlSize(.small)
                    .disabled(coordinator.isRefreshingLibraryView)
                    .help("刷新当前设置分区的实时统计、目录对账或服务与缓存状态 (⌘R)")
                }
            }

            HStack(spacing: 8) {
                ForEach(AppCoordinator.SettingsTab.allCases) { tab in
                    let isSelected = (coordinator.selectedSettingsTab == tab)
                    Button {
                        withAnimation(.spring(response: 0.24, dampingFraction: 0.84)) {
                            coordinator.selectedSettingsTab = tab
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: tab.iconName)
                                .font(.system(size: 12, weight: .semibold))
                            Text(tab.rawValue)
                                .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                            if tab == .aiEngine && coordinator.hasActiveExtensionAIModel {
                                Text("Pro")
                                    .font(.system(size: 9.5, weight: .bold, design: .rounded))
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(
                                        Capsule().fill(isSelected ? Color.white.opacity(0.24) : Color.pink.opacity(0.18))
                                    )
                                    .foregroundStyle(isSelected ? .white : .pink)
                            }
                            if tab == .credentials && coordinator.configuredCredentialSitesCount > 0 {
                                Text("\(coordinator.configuredCredentialSitesCount)")
                                    .font(.system(size: 10, weight: .bold, design: .rounded))
                                    .padding(.horizontal, 5.5)
                                    .padding(.vertical, 1)
                                    .background(
                                        Capsule().fill(isSelected ? Color.white.opacity(0.24) : Color.accentColor.opacity(0.16))
                                    )
                                    .foregroundStyle(isSelected ? .white : Color.accentColor)
                            }
                        }
                        .padding(.horizontal, 13)
                        .padding(.vertical, 7)
                        .background(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(isSelected ? Color.accentColor : Color.primary.opacity(0.05))
                        )
                        .foregroundStyle(isSelected ? .white : .primary)
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
            }
        }
        .padding(.horizontal, 22)
        .padding(.top, 18)
        .padding(.bottom, 14)
        .background(AuraWallSurfaceColors.toolbarBackground)
    }

    // MARK: - Tab 1: 通用启动、续航与默认调度策略

    private var generalAndPowerSection: some View {
        VStack(alignment: .leading, spacing: 13) {
            Label("常规启动、界面外观与续航策略", systemImage: "gearshape.2.fill")
                .font(.system(size: 14, weight: .semibold))

            HStack(spacing: 10) {
                Text("界面外观主题")
                    .font(.system(size: 13))
                Spacer()
                HStack(spacing: 6) {
                    ForEach(AppAppearanceMode.allCases) { mode in
                        let selected = (coordinator.appAppearanceMode == mode)
                        FilterPillButton(
                            title: mode.displayName,
                            icon: mode.iconName,
                            isSelected: selected
                        ) {
                            withAnimation(AuraWallAnimation.pillMicro) {
                                coordinator.appAppearanceMode = mode
                            }
                        }
                    }
                }
            }

            Divider().opacity(0.45)

            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    Text("应用品牌图标（Logo）配色")
                        .font(.system(size: 13))
                    Spacer()
                    Text("保持灵境玻璃视窗构图不变，同步更换应用内徽标与程序坞图标")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 10) {
                    ForEach(AppLogoStyle.allCases) { style in
                        logoStyleOptionCard(style)
                    }
                }
            }

            Divider().opacity(0.45)

            Toggle("登录 macOS 时自动启动并驻留顶部菜单栏", isOn: Binding(
                get: { launchAtLogin },
                set: { val in
                    launchAtLogin = val
                    coordinator.setLaunchAtLogin(val)
                }
            ))
            .font(.system(size: 13))

            Toggle("使用电池供电时智能延长 2 倍自动轮换间隔（降低笔记本后台能耗）", isOn: $coordinator.batteryPowerSaverEnabled)
                .font(.system(size: 13))

            Divider().opacity(0.45)

            Toggle("打开采集中心或菜单栏面板时，自动识别剪贴板中的壁纸网站链接", isOn: $coordinator.autoDetectClipboardLinks)
                .font(.system(size: 13))

            Toggle("在图库中选中平台壁纸时，自动向原站静默补全缺失的原始标题与中文标签", isOn: $coordinator.autoFetchMetadataOnSelect)
                .font(.system(size: 13))
        }
        .padding(16)
        .glassCard(cornerRadius: 14)
    }

    @ViewBuilder
    private func logoStyleOptionCard(_ style: AppLogoStyle) -> some View {
        let isSelected = (coordinator.appLogoStyle == style)
        Button {
            withAnimation(AuraWallAnimation.pillMicro) {
                coordinator.appLogoStyle = style
            }
        } label: {
            HStack(spacing: 10) {
                Group {
                    switch style {
                    case .dark:
                        AuraWallLogoView(size: 36, paletteOverride: .dark)
                    case .light:
                        AuraWallLogoView(size: 36, paletteOverride: .light)
                    case .followAppearance:
                        ZStack {
                            AuraWallLogoView(size: 25, paletteOverride: .dark)
                                .offset(x: -5, y: -4)
                            AuraWallLogoView(size: 26, paletteOverride: .light)
                                .offset(x: 5, y: 4)
                                .shadow(color: .black.opacity(0.16), radius: 2, x: -1, y: 1)
                        }
                        .frame(width: 36, height: 36)
                    }
                }
                .shadow(color: .black.opacity(0.12), radius: 2.5, x: 0, y: 1)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(style.displayName)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
                            .lineLimit(1)
                        Image(systemName: style.iconName)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                    }
                    Text(style.subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary.opacity(0.42))
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(isSelected ? Color.accentColor.opacity(0.11) : Color.primary.opacity(0.035))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(
                        isSelected ? Color.accentColor.opacity(0.72) : Color.primary.opacity(0.09),
                        lineWidth: isSelected ? 1.4 : 1
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(PressablePillButtonStyle())
    }

    private var defaultScheduleAndFallbackSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("桌面壁纸默认渲染与兜底调度策略", systemImage: "desktopcomputer")
                    .font(.system(size: 14, weight: .semibold))
                Spacer()
                Button {
                    coordinator.selectedSection = .rulesEngine
                } label: {
                    Label("前往编排优先级条件规则", systemImage: "bolt.badge.clock.fill")
                }
                .controlSize(.small)
            }

            Text("当未命中特定优先级条件规则（或手动点击应用壁纸）时，系统将采用以下全局默认渲染与轮换参数。")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)

            Toggle("启用桌面壁纸自动轮播与条件调度（关闭后仅响应手动换壁纸）", isOn: $coordinator.isAutoRotationEnabled)
                .font(.system(size: 13))

            Toggle("默认兜底池自动优先抽取与当前 macOS 浅色 / 深色外观相匹配的壁纸", isOn: $coordinator.fallbackFollowAppearance)
                .font(.system(size: 13))

            Toggle("轮播时根据当前设备分辨率自动过滤低清壁纸（如 4K 屏最低 2K、2K 屏最低 1080P、5K+ 屏最低 4K）", isOn: $coordinator.enforceAdaptiveResolutionInRotation)
                .font(.system(size: 13))

            desktopSpaceStrategyControlBox

            if !coordinator.isIndependentSpaceWallpaperMode {
                Toggle("切换 macOS 桌面空间（Spaces）时自动同步当前壁纸（防止未开「在所有空间中显示」时残留旧壁纸或系统轮播）", isOn: $coordinator.syncWallpaperAcrossSpaces)
                    .font(.system(size: 13))
            }

            Divider().opacity(0.45)

            HStack(spacing: 18) {
                HStack(spacing: 6) {
                    Text("默认轮换间隔：")
                        .font(.system(size: 12.5))
                    Picker("", selection: $coordinator.fallbackRotationMinutes) {
                        Text("不定时轮换").tag(0)
                        Text("5 分钟").tag(5)
                        Text("15 分钟").tag(15)
                        Text("30 分钟").tag(30)
                        Text("45 分钟").tag(45)
                        Text("1 小时").tag(60)
                        Text("2 小时").tag(120)
                        Text("4 小时").tag(240)
                    }
                    .labelsHidden()
                    .frame(width: 112)
                    .controlSize(.small)
                }

                HStack(spacing: 6) {
                    Text("默认填充模式：")
                        .font(.system(size: 12.5))
                    Picker("", selection: $coordinator.fallbackScalingMode) {
                        ForEach(WallpaperScalingMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 210)
                    .controlSize(.small)
                }

                HStack(spacing: 6) {
                    Text("切换过渡动画：")
                        .font(.system(size: 12.5))
                    Picker("", selection: $coordinator.transitionStyle) {
                        ForEach(WallpaperTransitionStyle.allCases) { style in
                            Text(style.displayName).tag(style)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 168)
                    .controlSize(.small)
                }

                Spacer(minLength: 0)
            }

            HStack(spacing: 8) {
                Image(systemName: coordinator.isIndependentSpaceWallpaperMode ? "squares.leading.rectangle" : "sparkles.rectangle.stack")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Text(
                    coordinator.isIndependentSpaceWallpaperMode
                    ? "多桌面独立模式下，各桌面空间拥有专属原生桌面层并在切换空间时自动更新调度中心缩略图；请保持系统墙纸设置中关闭「在所有空间中显示」。"
                    : "原生桌面层永驻桌面图标下方零闪烁托底，并在后台防抖通知系统同步锁屏与空间缩略图。建议在系统墙纸设置中开启「在所有空间中显示」以停用系统残留的旧文件夹轮播。"
                )
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Button {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.Wallpaper-Settings.extension") {
                        NSWorkspace.shared.open(url)
                    }
                } label: {
                    Text("系统墙纸设置")
                        .font(.system(size: 11))
                }
                .controlSize(.mini)
                .help("打开 macOS「系统设置 -> 墙纸」配置「在所有空间中显示」开关")

                Button {
                    coordinator.releaseDesktopOverlayToSystem()
                } label: {
                    Text("恢复系统原生壁纸")
                        .font(.system(size: 11))
                }
                .controlSize(.mini)
                .help("暂停 AuraWall 自动轮播并隐藏桌面接管层，以查看 macOS 系统设置中的动态视频壁纸")
            }
        }
        .padding(16)
        .glassCard(cornerRadius: 14)
    }

    @ViewBuilder
    private var desktopSpaceStrategyControlBox: some View {
        let screenCount = coordinator.environment.screens.count
        let primarySpaceCount = max(1, coordinator.primaryScreenSpaces.count)
        let totalSpaces = coordinator.environment.totalDesktopSpaceCount
        let summaryBadgeText = screenCount >= 2
            ? "主屏 \(primarySpaceCount) 个桌面 · 全屏共 \(totalSpaces) 个"
            : "当前共 \(primarySpaceCount) 个桌面"

        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 10) {
                Label("同一屏幕多桌面（Spaces）：", systemImage: "squares.leading.rectangle")
                    .font(.system(size: 12.5, weight: .medium))

                HStack(spacing: 4) {
                    ForEach(DesktopSpaceWallpaperMode.allCases) { mode in
                        let selected = (coordinator.desktopSpaceMode == mode)
                        Button {
                            withAnimation(.easeInOut(duration: 0.16)) {
                                coordinator.desktopSpaceMode = mode
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: mode.iconName)
                                    .font(.system(size: 10.5, weight: .semibold))
                                Text(mode.displayName)
                                    .font(.system(size: 11.5, weight: selected ? .semibold : .regular))
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4.5)
                            .background(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(selected ? Color.accentColor : Color.clear)
                            )
                            .foregroundStyle(selected ? .white : .primary)
                            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(3)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Color.primary.opacity(0.055))
                )

                Text(summaryBadgeText)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color.primary.opacity(0.05)))

                Spacer(minLength: 4)

                if coordinator.isIndependentSpaceWallpaperMode {
                    Button {
                        coordinator.switchNextWallpaper(reason: "为各桌面空间重新分配不同壁纸")
                    } label: {
                        Label("各桌面重抽壁纸", systemImage: "arrow.triangle.2.circlepath")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .controlSize(.small)
                    .help("立即为每个桌面空间重新抽取互不重复的壁纸")
                }
            }

            if coordinator.isIndependentSpaceWallpaperMode {
                let multiScreens = coordinator.environment.screens.count >= 2
                FlowTagLayout(spacing: 6) {
                    ForEach(coordinator.environment.screens) { sc in
                        let screenSpaces = coordinator.spaces(for: sc)
                        ForEach(screenSpaces) { sp in
                            let boundItem = coordinator.activeWallpaper(for: sc, space: sp)
                            let spacePrefix = multiScreens ? "\(sc.localizedName) · \(sp.displayTitle)" : sp.displayTitle
                            Button {
                                if let wp = boundItem {
                                    coordinator.selectedWallpaperId = wp.id
                                    coordinator.selectedSection = .allWallpapers
                                }
                            } label: {
                                HStack(spacing: 5) {
                                    Circle()
                                        .fill(sp.isActive ? Color.green : Color.secondary.opacity(0.45))
                                        .frame(width: 6, height: 6)
                                    Text(sp.isActive ? "\(spacePrefix) (当前)" : spacePrefix)
                                        .font(.system(size: 11, weight: sp.isActive ? .semibold : .medium))
                                    if let wp = boundItem {
                                        Text("· \( String(wp.displayTitle.prefix(12)) )")
                                            .font(.system(size: 10.5))
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .padding(.horizontal, 8.5)
                                .padding(.vertical, 3.5)
                                .background(
                                    Capsule()
                                        .fill(sp.isActive ? Color.accentColor.opacity(0.13) : Color.primary.opacity(0.045))
                                )
                                .overlay(
                                    Capsule()
                                        .strokeBorder(sp.isActive ? Color.accentColor.opacity(0.42) : Color.primary.opacity(0.08), lineWidth: 0.8)
                                )
                            }
                            .buttonStyle(.plain)
                            .help(boundItem.map { "\(spacePrefix) 当前壁纸：\($0.displayTitle)（点击前往图库定位）" } ?? spacePrefix)
                        }
                    }
                }

                if coordinator.isMacOSSystemShowOnAllSpacesEnabled {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(.orange)
                        Text("检测到 macOS 系统墙纸开启了「在所有空间中显示」，建议在系统墙纸设置中将其关闭，以便调度中心（Mission Control）顶部缩略图也能独立展示各桌面壁纸。")
                            .font(.system(size: 11))
                            .foregroundStyle(.orange)
                    }
                }
            }
        }
        .padding(11)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(0.03))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.8)
        )
    }

    private var privacyAndContentRatingSection: some View {
        let r18Count = coordinator.localR18WallpaperCount
        let pendingRatingCount = coordinator.unevaluatedContentRatingCount

        return VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 10) {
                Label("隐私与内容分级", systemImage: "lock.shield.fill")
                    .font(.system(size: 14, weight: .semibold))

                HStack(spacing: 4) {
                    Image(systemName: coordinator.showLocalR18InGallery ? "eye.fill" : "eye.slash.fill")
                        .font(.system(size: 10, weight: .semibold))
                    Text(coordinator.showLocalR18InGallery ? "本地 R-18 临时显示中 (\(r18Count))" : "本地 R-18 已无痕隐藏")
                        .font(.system(size: 10.5, weight: .semibold))
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(
                    Capsule().fill(
                        coordinator.showLocalR18InGallery
                        ? Color(hex: "#E11D48").opacity(0.15)
                        : Color.green.opacity(0.13)
                    )
                )
                .foregroundStyle(coordinator.showLocalR18InGallery ? Color(hex: "#E11D48") : .green)

                Spacer()

                if coordinator.ratingCalibrationRemainingCount > 0 {
                    HStack(spacing: 5) {
                        ProgressView()
                            .controlSize(.small)
                        Text("正在校准分级 (剩余 \(coordinator.ratingCalibrationRemainingCount))")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                } else {
                    if pendingRatingCount > 0 {
                        Button {
                            coordinator.scanUnevaluatedContentRatings()
                        } label: {
                            Label("补检未分级 (\(pendingRatingCount))", systemImage: "sparkle.magnifyingglass")
                        }
                        .controlSize(.small)
                        .disabled(coordinator.analyzingCount > 0)
                        .help("调用端侧 AI 模型对尚未检测过内容分级的存量本地壁纸执行后台极速分级检测")
                    }

                    Button {
                        coordinator.recalibrateAllLibraryContentRatings()
                    } label: {
                        Label("重新校准分级", systemImage: "arrow.triangle.2.circlepath")
                    }
                    .controlSize(.small)
                    .disabled(coordinator.analyzingCount > 0 || coordinator.wallpapers.isEmpty)
                    .help("使用校准后的精准标准重新扫描全库壁纸的 R-18 分级（保留您手动标记或解除过的锁定结果，不改动既有标签）")
                }
            }

            Text("本地图库默认无痕隐藏严格 R-18（暴露性器官）壁纸并禁止进入桌面自动轮播；唯美泳装、礼服与常规大尺度擦边均视为常规可见，也可在画廊右键一键手动纠偏。")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)

            Toggle(
                "在本地图库中临时显示 R-18 壁纸（关闭主窗口退回后台或退出应用后自动恢复隐藏）",
                isOn: Binding(
                    get: { coordinator.showLocalR18InGallery },
                    set: { coordinator.requestSetShowLocalR18InGallery($0) }
                )
            )
            .font(.system(size: 13))

            Toggle(
                "允许本地 R-18 壁纸参与桌面自动轮播（默认关闭；与图库临时查看相互独立）",
                isOn: Binding(
                    get: { coordinator.allowLocalR18InRotation },
                    set: { coordinator.requestSetAllowLocalR18InRotation($0) }
                )
            )
            .font(.system(size: 13))

            Toggle(
                "启用 Touch ID / 系统密码保护（开启本地 R-18 显示、R-18 轮播或关闭此锁时需验证身份）",
                isOn: Binding(
                    get: { coordinator.requireAuthForLocalR18 },
                    set: { coordinator.requestSetRequireAuthForLocalR18($0) }
                )
            )
            .font(.system(size: 13))

            Divider().opacity(0.45)

            Toggle(
                "「灵感推荐」允许召回性感擦边与 R-18 分级作品（独立控制；永久拦截猎奇重口与夸张畸形比例）",
                isOn: $coordinator.discoverAllowNSFW
            )
            .font(.system(size: 13))
        }
        .padding(16)
        .glassCard(cornerRadius: 14)
    }

    private var discoverAutoScheduleSection: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                Label("「灵感推荐」每日后台自动准备", systemImage: "sparkles")
                    .font(.system(size: 14, weight: .semibold))
                Spacer()
                Button {
                    coordinator.selectedSection = .discover
                } label: {
                    Label("打开灵感推荐", systemImage: "arrow.right.circle")
                }
                .controlSize(.small)
            }

            Text("每天固定时刻后台自动生成 1 期「每日特辑」（保留 30 天，当天锁定）并串行同步更新 1 批「猜你喜欢」（保留 7 天）；「以图寻觅」与「全网搜原图」结果持久化保留 1 天。若设定时刻 Mac 处于合盖睡眠，唤醒后自动幂等补跑。")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)

            Toggle("启用每日定时后台自动生成「每日特辑」并同步更新「猜你喜欢」", isOn: $coordinator.discoverAutoRefreshEnabled)
                .font(.system(size: 13))

            Toggle("后台生成推荐时同步预缓存预览缩略图（打开页面 0 毫秒直接出图）", isOn: $coordinator.discoverPrewarmThumbnails)
                .font(.system(size: 13))

            Divider().opacity(0.45)

            HStack(spacing: 16) {
                HStack(spacing: 6) {
                    Text("每日自动更新时间：")
                        .font(.system(size: 12.5))
                    DatePicker(
                        "",
                        selection: Binding(
                            get: { coordinator.discoverAutoRefreshTimeBindingDate },
                            set: { coordinator.discoverAutoRefreshTimeBindingDate = $0 }
                        ),
                        displayedComponents: .hourAndMinute
                    )
                    .labelsHidden()
                    .controlSize(.small)
                    .disabled(!coordinator.discoverAutoRefreshEnabled)
                }

                // 常用时间一键快选胶囊
                HStack(spacing: 5) {
                    ForEach([(480, "08:00"), (540, "09:00"), (750, "12:30"), (1200, "20:00")], id: \.0) { mins, label in
                        let selected = coordinator.discoverAutoRefreshEnabled && coordinator.discoverAutoRefreshMinuteOfDay == mins
                        Button {
                            coordinator.discoverAutoRefreshEnabled = true
                            coordinator.discoverAutoRefreshMinuteOfDay = mins
                        } label: {
                            Text(label)
                                .font(.system(size: 11, weight: selected ? .semibold : .regular, design: .rounded))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(
                                    Capsule().fill(selected ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.05))
                                )
                                .foregroundStyle(selected ? Color.accentColor : .secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }

                Spacer(minLength: 8)

                Text("每页固定 20 张 · 不足自动补齐")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
            }

            let dailyCount = (coordinator.discoverHistoryByMode[.dailyDigest] ?? []).count
            let fyCount = (coordinator.discoverHistoryByMode[.forYou] ?? []).count
            let simCount = (coordinator.discoverHistoryByMode[.similarSeed] ?? []).count

            HStack(spacing: 10) {
                Image(systemName: "clock.badge.checkmark")
                    .font(.system(size: 11))
                    .foregroundStyle(coordinator.discoverAutoRefreshEnabled ? .green : .secondary)

                Text("已持久化：特辑 \(dailyCount) 期(30天) · 猜你喜欢 \(fyCount) 批(7天) · 寻觅 \(simCount) 条(1天)")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                if coordinator.discoverAutoRefreshEnabled, let nextDate = coordinator.discoverNextScheduledDate {
                    Text("· 下次计划：\(nextDate.formatted(date: .abbreviated, time: .shortened))")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                Button {
                    coordinator.triggerBackgroundDailyDigestPrewarm(manual: true)
                } label: {
                    HStack(spacing: 4) {
                        if coordinator.isDiscoverLoading {
                            ProgressView().controlSize(.mini).scaleEffect(0.75)
                        } else {
                            Image(systemName: coordinator.hasLockedTodayDailyDigest ? "checkmark.seal.fill" : "arrow.clockwise")
                                .font(.system(size: 10.5, weight: .semibold))
                        }
                        Text(
                            coordinator.isDiscoverLoading
                                ? "正在生成..."
                                : (coordinator.hasLockedTodayDailyDigest ? "今日特辑已锁定" : "立即准备今日特辑")
                        )
                        .font(.system(size: 11, weight: .medium))
                    }
                }
                .controlSize(.small)
                .disabled(coordinator.isDiscoverLoading || coordinator.hasLockedTodayDailyDigest)
            }
        }
        .padding(16)
        .glassCard(cornerRadius: 14)
    }

    // MARK: - Tab 2: 本地多档位 AI 视觉引擎（Camie-Tagger-v2 旗舰全能王 + WD-SwinV2 轻量均衡档）

    private var aiModelEngineCard: some View {
        let camieStatus = coordinator.camieTaggerStatus
        let wdStatus = coordinator.wdTaggerStatus
        let isCamieSelected = (coordinator.preferredAIModelTier == .camieV2)
        let isWDSelected = (coordinator.preferredAIModelTier == .wdSwinV2)

        return VStack(alignment: .leading, spacing: 15) {
            // 1. 顶部当前生效引擎与档位调度栏
            HStack(alignment: .center, spacing: 12) {
                Label("本地离线 AI 视觉、游戏/番剧 IP 与角色识别引擎", systemImage: "sparkles")
                    .font(.system(size: 14.5, weight: .bold))

                Text("当前生效：\(coordinator.activeRunningAIModelName)")
                    .font(.system(size: 11, weight: .semibold))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color.pink.opacity(0.13)))
                    .foregroundStyle(.pink)

                Spacer()

                HStack(spacing: 6) {
                    Text("优先档位：")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    Picker("", selection: $coordinator.preferredAIModelTier) {
                        ForEach(LocalAIModelTier.allCases) { tier in
                            Text(tier.displayName).tag(tier)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 215)
                    .controlSize(.small)
                }
            }

            // 2. 旗舰全能档卡片：Camie-Tagger-v2（主推，含《碧蓝航线》等海量手游/番剧作品与角色）
            VStack(alignment: .leading, spacing: 11) {
                HStack(alignment: .center, spacing: 11) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color.pink.opacity(0.15))
                            .frame(width: 40, height: 40)
                        Image(systemName: "sparkles.tv.fill")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(.pink)
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 7) {
                            Text("Camie-Tagger-v2 旗舰全能引擎")
                                .font(.system(size: 13.5, weight: .bold))
                            Text("旗舰推荐")
                                .font(.system(size: 10, weight: .bold))
                                .padding(.horizontal, 6.5)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(Color.pink))
                                .foregroundStyle(.white)
                            aiModelStatusBadge(camieStatus, isPreferred: isCamieSelected)
                        }
                        Text("70,527 维次世代词表：覆盖 26,968 个角色与 5,364 部游戏/番剧作品 IP（仅《碧蓝航线》即含 682 个舰娘与换装形态，同时完整覆盖明日方舟、蔚蓝档案、原神、星穹铁道、NIKKE、FGO 等）。")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }

                FlowTagLayout(spacing: 6) {
                    aiSpecPill(icon: "person.fill", text: "26,968 角色（较 WD-v3 提升 9.8 倍）", tint: .pink)
                    aiSpecPill(icon: "sparkles.tv.fill", text: "5,364 部游戏/番剧作品 IP 独立识别", tint: .teal)
                    aiSpecPill(icon: "memorychip", text: "空闲常驻内存：0 MB（15s 自动卸载）", tint: .green)
                    aiSpecPill(icon: "checkmark.shield.fill", text: "SHA-256 校验 · 双源镜像自动容灾", tint: .indigo)
                }

                modelActionRow(
                    status: camieStatus,
                    isPreferred: isCamieSelected,
                    downloadTitle: "下载并启用 Camie-v2 旗舰引擎 (~797 MB)",
                    tintColor: .pink,
                    onDownload: { coordinator.startCamieModelDownload() },
                    onCancel: { coordinator.cancelCamieModelDownload() },
                    onActivate: { coordinator.preferredAIModelTier = .camieV2 },
                    onUninstall: { coordinator.uninstallCamieModel() }
                )
            }
            .padding(13)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(isCamieSelected ? Color.pink.opacity(0.05) : Color.primary.opacity(0.035))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(isCamieSelected ? Color.pink.opacity(0.32) : Color.primary.opacity(0.08), lineWidth: 1)
            )

            // 3. 轻量均衡档卡片：WD-SwinV2-Tagger-v3（可选小体积备选）
            VStack(alignment: .leading, spacing: 9) {
                HStack(alignment: .center, spacing: 11) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color.indigo.opacity(0.14))
                            .frame(width: 36, height: 36)
                        Image(systemName: "cpu.fill")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(.indigo)
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 7) {
                            Text("WD-SwinV2-Tagger-v3 轻量均衡引擎")
                                .font(.system(size: 13, weight: .semibold))
                            aiModelStatusBadge(wdStatus, isPreferred: isWDSelected)
                        }
                        Text("273 MB 原生 CoreML 模型（Batch=8 GPU 加速），支持 2,751 个经典热门角色与 8,106 维场景特征，适合磁盘空间紧凑时选用。")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }

                modelActionRow(
                    status: wdStatus,
                    isPreferred: isWDSelected,
                    downloadTitle: "下载轻量版 WD-SwinV2 (~273 MB)",
                    tintColor: .indigo,
                    onDownload: { coordinator.startWDTaggerModelDownload() },
                    onCancel: { coordinator.cancelWDTaggerModelDownload() },
                    onActivate: { coordinator.preferredAIModelTier = .wdSwinV2 },
                    onUninstall: { coordinator.uninstallWDTaggerModel() }
                )
            }
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(isWDSelected ? Color.indigo.opacity(0.05) : Color.primary.opacity(0.03))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(isWDSelected ? Color.indigo.opacity(0.30) : Color.primary.opacity(0.07), lineWidth: 1)
            )

            // 4. 灵感推荐专属：二次元抠脸神态专审 + CaFormer-S36 七档美学 + Kaloscope 3.0 纯画风/名家引擎
            VStack(alignment: .leading, spacing: 9) {
                HStack(alignment: .center, spacing: 11) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color.teal.opacity(0.15))
                            .frame(width: 36, height: 36)
                        Image(systemName: "paintbrush.pointed.fill")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(.teal)
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 7) {
                            Text("推荐专属 · 二次元抠脸神态专审 & Kaloscope 3.0 纯画风引擎")
                                .font(.system(size: 13, weight: .semibold))
                            aiModelStatusBadge(coordinator.aestheticStyleStatus, isPreferred: coordinator.aestheticStyleStatus.isReady)
                        }
                        Text("融合二次元人脸检测 1.35x 头肩抠图放大专审、CaFormer-S36 七档画功评估与 Kaloscope 3.0 纯画风/4.4万名家流派推演：全模式拦截五官崩坏、稚嫩草稿与畸形比例，直连同流派大师水准。")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }

                FlowTagLayout(spacing: 6) {
                    aiSpecPill(icon: "face.smiling", text: "1.35x 二次元抠脸放大专审 · 拒绝面部崩坏", tint: .teal)
                    aiSpecPill(icon: "swatchpalette.fill", text: "Kaloscope 4.4万画师流派推演 + 256维纯画风", tint: .orange)
                    aiSpecPill(icon: "memorychip", text: "空闲常驻内存：0 MB（15s 自动释放）", tint: .green)
                }

                modelActionRow(
                    status: coordinator.aestheticStyleStatus,
                    isPreferred: true,
                    downloadTitle: "下载抠脸专审与纯画风引擎套件 (~316 MB)",
                    tintColor: .teal,
                    onDownload: { coordinator.startAestheticStyleModelDownload() },
                    onCancel: { coordinator.cancelAestheticStyleModelDownload() },
                    onActivate: {},
                    onUninstall: { coordinator.uninstallAestheticStyleModel() }
                )
            }
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(coordinator.aestheticStyleStatus.isReady ? Color.teal.opacity(0.05) : Color.primary.opacity(0.03))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(coordinator.aestheticStyleStatus.isReady ? Color.teal.opacity(0.28) : Color.primary.opacity(0.07), lineWidth: 1)
            )

            Divider().opacity(0.45)

            // 4. 角色/作品置信度阈值与首次安装自动刷新设置
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 12) {
                    Text("角色与作品识别阈值：")
                        .font(.system(size: 12, weight: .medium))
                    Slider(value: $coordinator.characterConfidenceThreshold, in: 0.35...0.75, step: 0.01)
                        .frame(width: 190)
                    Text(String(format: "%.0f%%", coordinator.characterConfidenceThreshold * 100))
                        .font(.system(size: 12, weight: .bold, design: .monospaced))
                        .foregroundStyle(.pink)
                        .frame(width: 40, alignment: .leading)

                    Text(
                        coordinator.characterConfidenceThreshold < 0.44 ? "广度优先（能认出更多冷门换装与同人画风）" :
                        coordinator.characterConfidenceThreshold > 0.61 ? "严格防误报（仅高把握角色与作品才打标）" :
                        "官方 Macro 推荐平衡值（50% 左右兼顾高召回与精准度）"
                    )
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)

                    Spacer()
                }

                Toggle("模型下载安装完成后，自动在后台为全图库升级一次角色、游戏/番剧 IP 与题材分类标签", isOn: $coordinator.autoReanalyzeAfterModelReady)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .glassCard(cornerRadius: 14, isHighlighted: coordinator.hasActiveExtensionAIModel)
    }

    @ViewBuilder
    private func modelActionRow(
        status: WDTaggerModelStatus,
        isPreferred: Bool,
        downloadTitle: String,
        tintColor: Color,
        onDownload: @escaping () -> Void,
        onCancel: @escaping () -> Void,
        onActivate: @escaping () -> Void,
        onUninstall: @escaping () -> Void
    ) -> some View {
        switch status {
        case .notInstalled:
            HStack {
                Text("状态：尚未下载至本地（按需安装，不占用基础应用包体积）")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Spacer()
                Button(action: onDownload) {
                    Label(downloadTitle, systemImage: "arrow.down.circle.fill")
                }
                .buttonStyle(.borderedProminent)
                .tint(tintColor)
                .controlSize(.small)
            }

        case .downloading(let progress, let downloadedMB, let totalMB, let stageText):
            let clampedProgress = progress.isFinite ? min(1.0, max(0.0, progress)) : 0.0
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(stageText)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(tintColor)
                    Spacer()
                    Text(String(format: "%.1f / %.1f MB (%.0f%%)", downloadedMB, totalMB, clampedProgress * 100))
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundStyle(.secondary)
                    Button("取消下载", action: onCancel)
                        .controlSize(.mini)
                }
                ProgressView(value: clampedProgress, total: 1.0)
                    .tint(tintColor)
            }

        case .ready(let diskBytes, let isLoaded):
            HStack(spacing: 10) {
                Text("磁盘占用：\(ByteCountFormatter.string(fromByteCount: diskBytes, countStyle: .file)) · \(isLoaded ? "硬件推理热加载中" : "空闲已卸载 (0 MB 内存)")")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Spacer()
                if !isPreferred {
                    Button("设为当前首选引擎", action: onActivate)
                        .buttonStyle(.borderedProminent)
                        .tint(tintColor)
                        .controlSize(.small)
                }
                Button(role: .destructive, action: onUninstall) {
                    Label("清理释放空间", systemImage: "trash")
                }
                .controlSize(.small)
            }

        case .failed(let message):
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                Text("安装未完成：\(message)")
                    .font(.system(size: 11))
                    .foregroundStyle(.red)
                    .lineLimit(1)
                Spacer()
                Button(action: onDownload) {
                    Label("重试下载", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.borderedProminent)
                .tint(tintColor)
                .controlSize(.small)
            }
        }
    }

    private var libraryBatchReanalyzeCard: some View {
        let activeWallpapers = coordinator.wallpapers.filter { !$0.isGlobalBlocked }
        let totalCount = activeWallpapers.count
        let charTaggedCount = coordinator.characterTaggedWallpaperCount
        let copTaggedCount = coordinator.copyrightTaggedWallpaperCount
        let isRunning = coordinator.analyzingCount > 0
        let batchTotal = max(coordinator.batchReanalyzeTotalCount, coordinator.analyzingCount)
        let finishedInBatch = max(0, batchTotal - coordinator.analyzingCount)
        let progress = batchTotal > 0 ? Double(finishedInBatch) / Double(batchTotal) : 0

        return VStack(alignment: .leading, spacing: 13) {
            HStack {
                Label("全图库智能重打标与「按画面主体分流」校准", systemImage: "wand.and.stars")
                    .font(.system(size: 14, weight: .semibold))
                Spacer()
                Text("可用壁纸 \(totalCount) 张 · 角色图 \(charTaggedCount) 张 · 游戏/番剧 IP \(copTaggedCount) 张")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color.primary.opacity(0.06)))
            }

            Text("按「画面主体内容」重新校准分类与标签：二次元无人风景/建筑/星空/萌宠自动归入对应题材分类，「动漫插画」聚焦于角色主体图并同步提取角色名与游戏/番剧作品名。重打标将 100% 保留手动标签、文件夹标签与原站标签。")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)

            // 当前 9 大分类实时分布胶囊流
            if totalCount > 0 {
                let counts = coordinator.styleCounts
                FlowTagLayout(spacing: 6) {
                    ForEach(WallpaperStyleCategory.allCases) { cat in
                        let c = counts[cat] ?? 0
                        HStack(spacing: 4) {
                            Image(systemName: cat.iconName)
                                .font(.system(size: 9.5))
                            Text("\(cat.rawValue) \(c)")
                                .font(.system(size: 10.5, weight: .medium))
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .background(Capsule().fill(Color.primary.opacity(0.055)))
                        .foregroundStyle(c > 0 ? .primary : .tertiary)
                    }
                }
            }

            if isRunning {
                VStack(alignment: .leading, spacing: 7) {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text(batchTotal > 0
                             ? "正在使用 \(coordinator.activeRunningAIModelName) 批量识别：已完成 \(finishedInBatch) / \(batchTotal) 张（剩余 \(coordinator.analyzingCount) 张）..."
                             : "正在后台智能识别（剩余 \(coordinator.analyzingCount) 张）...")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                        Spacer()
                        Button("停止任务") {
                            coordinator.cancelBatchAnalysis()
                        }
                        .controlSize(.small)
                    }
                    if batchTotal > 0 {
                        ProgressView(value: min(1.0, max(0.01, progress)), total: 1.0)
                    }
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 9).fill(Color.accentColor.opacity(0.07)))
            } else {
                HStack(spacing: 10) {
                    Button {
                        coordinator.requestReanalyzeEntireLibrary()
                    } label: {
                        Label("使用「\(coordinator.activeRunningAIModelName)」重打标全库 (\(totalCount) 张)", systemImage: "sparkles")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(totalCount == 0)

                    if !coordinator.camieTaggerStatus.isReady && !coordinator.camieTaggerStatus.isDownloading {
                        Text("提示：先下载上方 Camie-Tagger-v2 旗舰引擎，可一步识别《碧蓝航线》等 5,364 部作品 IP 与 2.7 万角色。")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
            }
        }
        .padding(16)
        .glassCard(cornerRadius: 14)
    }

    @ViewBuilder
    private func aiModelStatusBadge(_ status: WDTaggerModelStatus, isPreferred: Bool) -> some View {
        let (text, color, icon): (String, Color, String) = {
            switch status {
            case .notInstalled:
                return ("未下载", .secondary, "circle.dashed")
            case .downloading:
                return ("正在下载安装...", .pink, "arrow.down.circle")
            case .ready(_, let isLoaded):
                if !isPreferred {
                    return ("已安装 · 待命备选", .teal, "checkmark.circle")
                }
                return isLoaded
                    ? ("当前激活 · 推理中", .indigo, "bolt.circle.fill")
                    : ("当前激活 · 空闲 0 MB", .green, "checkmark.circle.fill")
            case .failed:
                return ("下载异常", .red, "exclamationmark.circle.fill")
            }
        }()

        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 10, weight: .bold))
            Text(text)
                .font(.system(size: 10.5, weight: .semibold))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 2.5)
        .background(Capsule().fill(color.opacity(0.14)))
        .foregroundStyle(color)
    }

    private func aiSpecPill(icon: String, text: String, tint: Color) -> some View {
        HStack(spacing: 4.5) {
            Image(systemName: icon)
                .font(.system(size: 10, weight: .semibold))
            Text(text)
                .font(.system(size: 10.5, weight: .medium))
        }
        .padding(.horizontal, 8.5)
        .padding(.vertical, 3.5)
        .background(Capsule().fill(tint.opacity(0.12)))
        .foregroundStyle(tint)
    }

    // MARK: - Tab 3: 多站点完整 Cookie 智能解析与在线可用性验证

    private var credentialsOverviewBanner: some View {
        HStack(alignment: .center, spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(Color.accentColor.opacity(0.14))
                    .frame(width: 44, height: 44)
                Image(systemName: "checkmark.shield.fill")
                    .font(.system(size: 21))
                    .foregroundStyle(Color.accentColor)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text("整段 Cookie / 请求头自动解析与真实可用性校验")
                    .font(.system(size: 14, weight: .semibold))
                Text("直接粘贴浏览器开发者工具（Network 请求头 Cookie 行 / Copy as cURL）或 Cookie 插件导出的 JSON，软件会自动提取 PHPSESSID 等关键字段并在线检测会话是否有效。所有凭证仅存储于本机。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button {
                coordinator.validateAllConfiguredCredentials()
            } label: {
                Label("一键验证全部已填站点", systemImage: "bolt.horizontal.circle.fill")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .disabled(coordinator.configuredCredentialSitesCount == 0)
        }
        .padding(14)
        .glassCard(cornerRadius: 14)
    }

    private func siteCredentialCard(for site: CredentialSite) -> some View {
        let rawText = coordinator.rawCredential(for: site)
        let parsed = coordinator.parsedCredential(for: site)
        let status = coordinator.validationStatus(for: site)
        let isRevealed = revealedSites.contains(site)
        let siteColor = Color(hex: site.accentColorHex)

        return VStack(alignment: .leading, spacing: 11) {
            // 1. 站点标题行 + 状态胶囊 + 快捷操作按钮
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(siteColor.opacity(0.16))
                        .frame(width: 30, height: 30)
                    Image(systemName: site.iconName)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(siteColor)
                }

                Text(site.displayName)
                    .font(.system(size: 14, weight: .bold))

                credentialStatusBadge(status)

                Spacer()

                Button {
                    NSWorkspace.shared.open(site.portalURL)
                } label: {
                    Label(site.portalButtonLabel, systemImage: "safari")
                }
                .controlSize(.small)

                if !parsed.isEmpty {
                    Button {
                        if isRevealed {
                            revealedSites.remove(site)
                        } else {
                            revealedSites.insert(site)
                        }
                    } label: {
                        Label(isRevealed ? "隐藏原文" : "查看/编辑", systemImage: isRevealed ? "eye.slash" : "eye")
                    }
                    .controlSize(.small)
                }

                Button {
                    coordinator.pasteAndValidateCredential(for: site)
                } label: {
                    Label("粘贴并验证", systemImage: "doc.on.clipboard")
                }
                .controlSize(.small)

                Button {
                    coordinator.validateSiteCredential(site)
                } label: {
                    if status.state == .checking {
                        HStack(spacing: 4) {
                            ProgressView().controlSize(.mini)
                            Text("检测中")
                        }
                    } else {
                        Label("验证可用性", systemImage: "checkmark.circle")
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(parsed.isEmpty || status.state == .checking)

                if !parsed.isEmpty {
                    Button(role: .destructive) {
                        revealedSites.remove(site)
                        coordinator.clearCredential(for: site)
                    } label: {
                        Image(systemName: "trash")
                    }
                    .controlSize(.small)
                    .help("清空该站点已保存的凭证")
                }
            }

            Text(site.capabilitySubtitle)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)

            // 2. 输入框（空状态或点击“查看/编辑”时展示支持多行粘贴的文本框；已配置默认展示安全脱敏折叠框防窥屏）
            if parsed.isEmpty || isRevealed {
                TextField(
                    site.inputPlaceholder,
                    text: Binding(
                        get: { rawText },
                        set: { coordinator.setRawCredential($0, for: site) }
                    ),
                    axis: .vertical
                )
                .lineLimit(2...5)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 11.5, design: .monospaced))
            } else {
                HStack(spacing: 8) {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Text("已安全保存 (\(parsed.detectedFormat))：\(parsed.maskedPreview)")
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer()
                    Button("展开修改") {
                        revealedSites.insert(site)
                    }
                    .buttonStyle(.link)
                    .font(.system(size: 11))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.primary.opacity(0.045))
                )
            }

            // 3. 本地自动解析字段徽章流（使用 FlowTagLayout 自适应换行防切边）
            if !parsed.isEmpty {
                FlowTagLayout(spacing: 6) {
                    Text("识别格式：\(parsed.detectedFormat)")
                        .font(.system(size: 10.5, weight: .semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Color.primary.opacity(0.07)))
                        .foregroundStyle(.secondary)

                    ForEach(parsed.recognizedBadges, id: \.self) { badge in
                        Text(badge)
                            .font(.system(size: 10.5, weight: .semibold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(siteColor.opacity(0.14)))
                            .foregroundStyle(siteColor)
                    }

                    if site == .pixiv && status.isPremiumAccount == true {
                        HStack(spacing: 3.5) {
                            Image(systemName: "crown.fill")
                                .font(.system(size: 9.5, weight: .bold))
                            Text("Pixiv Premium 高级会员 ✓")
                                .font(.system(size: 10.5, weight: .bold))
                        }
                        .padding(.horizontal, 8.5)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Color.orange.opacity(0.18)))
                        .foregroundStyle(Color.orange)
                    }

                    if site == .danbooru, let tier = status.accountTier, !tier.isEmpty {
                        Text("账号等级：\(tier)")
                            .font(.system(size: 10.5, weight: .semibold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(Color.green.opacity(0.14)))
                            .foregroundStyle(.green)
                    }

                    if site == .wallhaven && !coordinator.wallhavenDiscoveredApiKey.isEmpty {
                        Text("已自动关联官方 API Key ✓")
                            .font(.system(size: 10.5, weight: .semibold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(Color.green.opacity(0.15)))
                            .foregroundStyle(.green)
                    }
                }
            }

            // 4. 本地静态诊断提醒或在线可用性实测反馈横幅
            if let localWarn = parsed.localWarning, status.state == .parsedPending {
                validationFeedbackBanner(
                    icon: "exclamationmark.triangle.fill",
                    color: .orange,
                    title: "本地解析提示：缺少关键字段",
                    detail: localWarn,
                    checkedAt: nil
                )
            } else if status.state == .valid || status.state == .invalid || status.state == .networkError {
                let color: Color = (status.state == .valid) ? .green : (status.state == .invalid ? .red : .orange)
                let icon: String = (status.state == .valid)
                    ? "checkmark.seal.fill"
                    : (status.state == .invalid ? "xmark.octagon.fill" : "wifi.exclamationmark")
                validationFeedbackBanner(
                    icon: icon,
                    color: color,
                    title: status.summary,
                    detail: status.detail,
                    checkedAt: status.checkedAt
                )
            }

            // 5. Pixiv 专属附加配置项（多图作品下载页数策略）
            if site == .pixiv {
                Divider().opacity(0.45)
                HStack(spacing: 10) {
                    Image(systemName: "square.stack.3d.up.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(siteColor)
                    Text("Pixiv 多图作品（多 P 插画集）直链下载策略：")
                        .font(.system(size: 12, weight: .medium))
                    Picker("", selection: $coordinator.pixivMultiPagePolicy) {
                        ForEach(PixivMultiPagePolicy.allCases) { policy in
                            Text(policy.displayName).tag(policy)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 240)
                    .controlSize(.small)
                    Spacer()
                }
            }
        }
        .padding(15)
        .glassCard(cornerRadius: 14, isHighlighted: status.state == .valid)
    }

    @ViewBuilder
    private func credentialStatusBadge(_ status: CredentialValidationResult) -> some View {
        let (label, color, icon): (String, Color, String) = {
            switch status.state {
            case .notConfigured:
                return ("未配置", .secondary, "circle.dashed")
            case .parsedPending:
                return ("已解析 · 待验证", .blue, "wand.and.rays")
            case .checking:
                return ("正在在线验证...", .accentColor, "hourglass")
            case .valid:
                return ("验证可用", .green, "checkmark.circle.fill")
            case .invalid:
                return ("不可用 / 已过期", .red, "exclamationmark.circle.fill")
            case .networkError:
                return ("网络受阻", .orange, "wifi.exclamationmark")
            }
        }()

        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 10, weight: .bold))
            Text(label)
                .font(.system(size: 10.5, weight: .semibold))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 2.5)
        .background(Capsule().fill(color.opacity(0.14)))
        .foregroundStyle(color)
    }

    private func validationFeedbackBanner(
        icon: String,
        color: Color,
        title: String,
        detail: String?,
        checkedAt: Date?
    ) -> some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(color)
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(title)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(color)
                    Spacer()
                    if let date = checkedAt {
                        Text("检测于 \(Self.formatCheckTime(date))")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    }
                }
                if let detail = detail, !detail.isEmpty {
                    Text(detail)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(color.opacity(0.08))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(color.opacity(0.24), lineWidth: 1)
        )
    }

    private var globalUserAgentCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("全局采集请求浏览器标识 (User-Agent)", systemImage: "network")
                    .font(.system(size: 13.5, weight: .semibold))
                Spacer()
                if !coordinator.customBrowserUserAgent.isEmpty {
                    Button("恢复默认 macOS Safari UA") {
                        coordinator.customBrowserUserAgent = ""
                        coordinator.showToast("已恢复默认内置 Safari User-Agent")
                    }
                    .controlSize(.mini)
                }
            }

            Text("留空则使用内置 macOS Safari 标准标识。当粘贴含 Cloudflare 防护凭证（cf_clearance）的 cURL 或请求头时，软件会自动提取匹配的浏览器 User-Agent 填入此处以避免指纹不一致。")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)

            TextField(SiteCredentialService.defaultUserAgent, text: $coordinator.customBrowserUserAgent)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 11.5, design: .monospaced))
        }
        .padding(15)
        .glassCard(cornerRadius: 14)
    }

    // MARK: - Tab 3: 混合存储目录管理与演示包

    private var storageAndFoldersSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("混合图库目录管理", systemImage: "externaldrive.fill.badge.checkmark")
                .font(.system(size: 14, weight: .semibold))

            // 托管目录
            VStack(alignment: .leading, spacing: 6) {
                Text("托管图库目录（存放拖拽导入与网页原图采集下载的文件）：")
                    .font(.system(size: 12, weight: .medium))
                HStack(spacing: 8) {
                    Text(managedPathDisplay)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.05)))

                    Button("在 Finder 打开") {
                        NSWorkspace.shared.open(StorageService.shared.managedLibraryDirectory)
                    }
                    .controlSize(.small)

                    Button("更改目录...") {
                        chooseCustomManagedDirectory()
                    }
                    .controlSize(.small)
                }
            }

            Divider().opacity(0.5)

            // 外部绑定监听目录（支持精细配置每个文件夹的子选项）
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("外部实时监听壁纸文件夹（FSEvents 零空间占用原位引用）")
                            .font(.system(size: 12, weight: .medium))
                        Text("文件夹内新增或删除图片时自动增量同步至图库，不复制文件且智能跳过仅在线云盘占位项。")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        coordinator.syncAllWatchedFolders(silent: false)
                    } label: {
                        Label("立即全量同步", systemImage: "arrow.clockwise")
                    }
                    .controlSize(.small)

                    Button {
                        onRequestBindFolder()
                    } label: {
                        Label("添加监听目录", systemImage: "folder.badge.plus")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }

                if coordinator.watchedFolders.isEmpty {
                    Text("暂未绑定外部壁纸文件夹")
                        .font(.system(size: 12))
                        .foregroundStyle(.tertiary)
                        .padding(.vertical, 8)
                } else {
                    ForEach(coordinator.watchedFolders, id: \.id) { folder in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 10) {
                                Image(systemName: folder.isEnabled ? "folder.fill" : "folder")
                                    .foregroundStyle(folder.isEnabled ? Color.accentColor : .secondary)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(folder.displayName)
                                        .font(.system(size: 12.5, weight: .semibold))
                                    Text(folder.folderPath)
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer()
                                Text("已索引 \(folder.indexedCount) 张")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(.secondary)

                                Button("重扫") {
                                    coordinator.syncSingleWatchedFolder(folder, silent: false)
                                }
                                .controlSize(.mini)

                                Button("打开") {
                                    NSWorkspace.shared.open(URL(fileURLWithPath: folder.folderPath))
                                }
                                .controlSize(.mini)

                                Button("解绑", role: .destructive) {
                                    coordinator.removeWatchedFolder(folder)
                                }
                                .controlSize(.mini)
                            }

                            HStack(spacing: 18) {
                                Toggle("启用实时监听", isOn: Binding(
                                    get: { folder.isEnabled },
                                    set: { coordinator.updateWatchedFolderOptions(folder, isEnabled: $0) }
                                ))
                                Toggle("包含子文件夹", isOn: Binding(
                                    get: { folder.includeSubfolders },
                                    set: { coordinator.updateWatchedFolderOptions(folder, includeSubfolders: $0) }
                                ))
                                Toggle("将子目录名映射为分类标签", isOn: Binding(
                                    get: { folder.mapSubfolderToTag },
                                    set: { coordinator.updateWatchedFolderOptions(folder, mapSubfolderToTag: $0) }
                                ))
                                Spacer()
                            }
                            .font(.system(size: 11))
                            .controlSize(.small)
                            .foregroundStyle(.secondary)
                        }
                        .padding(11)
                        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.04)))
                    }
                }

                if !coordinator.mergedIgnoredExternalRecords.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: "eye.slash")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        Text("已隐藏 \(max(1, coordinator.mergedIgnoredExternalRecords.count / 2)) 项从图库移除引用的外部目录图片（磁盘原文件未改动）")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer(minLength: 8)
                        Button("恢复引用并重扫") {
                            coordinator.resetMergedIgnoredExternalRecords(resyncNow: true)
                        }
                        .controlSize(.mini)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.035)))
                }
            }
        }
        .padding(16)
        .glassCard(cornerRadius: 14)
    }

    private var metadataCenterAndSyncSection: some View {
        let syncState = coordinator.metadataCenterSyncState
        let (badgeColor, badgeIcon): (Color, String) = {
            switch syncState {
            case .localOnly:
                return (.teal, "internaldrive.fill")
            case .idle:
                return (.green, "checkmark.circle.fill")
            case .testing, .syncing:
                return (.accentColor, "arrow.triangle.2.circlepath")
            case .authFailed:
                return (.red, "key.slash.fill")
            case .offline:
                return (.orange, "wifi.exclamationmark")
            }
        }()

        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center) {
                Label("图片元数据中心与跨设备复用", systemImage: "cylinder.split.1x2.fill")
                    .font(.system(size: 14, weight: .semibold))

                Spacer()

                HStack(spacing: 5) {
                    if syncState.isBusy {
                        ProgressView()
                            .controlSize(.mini)
                    } else {
                        Image(systemName: badgeIcon)
                            .font(.system(size: 10, weight: .bold))
                    }
                    Text(syncState.badgeTitle)
                        .font(.system(size: 10.5, weight: .semibold))
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 3)
                .background(Capsule().fill(badgeColor.opacity(0.14)))
                .foregroundStyle(badgeColor)
            }

            Text("基于文件纯内容指纹自动记忆标签、题材、色彩、原站信息与收藏状态。更换图库目录、批量修改文件名或跨电脑重新导入图片时，无需重新识别即可直接关联（不改动原图字节，也不在壁纸文件夹生成伴生文件）。")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)

            // 1. 本地记忆库统计与离线单文件导出/导入
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text("本地记忆库已沉淀：\(coordinator.metadataCenterMemorizedCount) 张图片指纹")
                            .font(.system(size: 12.5, weight: .semibold))
                        if coordinator.externalMetadataCenterEnabled && coordinator.metadataCenterPendingOutboxCount > 0 {
                            Text("待推送 \(coordinator.metadataCenterPendingOutboxCount) 条")
                                .font(.system(size: 10.5, weight: .medium))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(Color.orange.opacity(0.15)))
                                .foregroundStyle(.orange)
                        }
                    }
                    Text("可随时导出纯数据备份文件（不含原图），在新电脑先导入数据或先导入图片均可自动关联；文件夹标签按新目录结构动态生成。")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 8)

                Button {
                    coordinator.presentImportMetadataPanel()
                } label: {
                    Label("导入元数据...", systemImage: "square.and.arrow.down")
                }
                .controlSize(.small)

                Button {
                    coordinator.presentExportMetadataPanel()
                } label: {
                    Label("导出元数据...", systemImage: "square.and.arrow.up")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.04)))

            Divider().opacity(0.5)

            // 2. 可选外部自部署 PostgreSQL 数据中心同步
            VStack(alignment: .leading, spacing: 11) {
                HStack {
                    Toggle("启用外部自部署数据中心双向增量同步（可选 · PostgreSQL 同步服务）", isOn: $coordinator.externalMetadataCenterEnabled)
                        .font(.system(size: 12.5, weight: .medium))
                        .controlSize(.small)

                    Spacer()

                    if let lastSync = coordinator.metadataCenterLastSyncDate {
                        Text("上次同步：\(Self.formatCheckTime(lastSync)) · 远端 \(coordinator.metadataCenterRemoteTotalCount) 条")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    } else if coordinator.metadataCenterRemoteTotalCount > 0 {
                        Text("远端已存 \(coordinator.metadataCenterRemoteTotalCount) 条")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }

                if coordinator.externalMetadataCenterEnabled {
                    VStack(alignment: .leading, spacing: 9) {
                        HStack(spacing: 8) {
                            Text("服务端地址：")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                                .frame(width: 74, alignment: .trailing)

                            TextField("例如 https://wall-sync.example.com 或 http://192.168.1.10:27185", text: $coordinator.externalMetadataServerURL)
                                .textFieldStyle(.roundedBorder)
                                .controlSize(.small)
                                .font(.system(size: 11.5, design: .monospaced))
                        }

                        HStack(spacing: 8) {
                            Text("API Token：")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                                .frame(width: 74, alignment: .trailing)

                            Group {
                                if isRevealingMetadataToken {
                                    TextField("填写服务端环境变量配置的 API_TOKEN", text: $coordinator.externalMetadataAPIToken)
                                } else {
                                    SecureField("填写服务端环境变量配置的 API_TOKEN", text: $coordinator.externalMetadataAPIToken)
                                }
                            }
                            .textFieldStyle(.roundedBorder)
                            .controlSize(.small)
                            .font(.system(size: 11.5, design: .monospaced))

                            Button {
                                isRevealingMetadataToken.toggle()
                            } label: {
                                Image(systemName: isRevealingMetadataToken ? "eye.slash" : "eye")
                                    .font(.system(size: 11.5))
                            }
                            .controlSize(.small)
                            .help(isRevealingMetadataToken ? "隐藏 API Token" : "显示 API Token")
                        }

                        HStack(spacing: 9) {
                            Spacer().frame(width: 74)

                            Button {
                                Task { await coordinator.testExternalMetadataCenterConnection() }
                            } label: {
                                Label("测试连接", systemImage: "network")
                            }
                            .controlSize(.small)
                            .disabled(syncState.isBusy)

                            Button {
                                Task { await coordinator.syncWithExternalMetadataCenter(forceFullPush: false) }
                            } label: {
                                Label("立即双向同步", systemImage: "arrow.triangle.2.circlepath")
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .disabled(syncState.isBusy)

                            Button {
                                Task { await coordinator.syncWithExternalMetadataCenter(forceFullPush: true) }
                            } label: {
                                Label("全量推送本机记忆", systemImage: "icloud.and.arrow.up")
                            }
                            .controlSize(.small)
                            .disabled(syncState.isBusy)

                            Spacer()
                        }

                        if let msg = coordinator.metadataCenterFeedbackMessage, !msg.isEmpty {
                            let (fbIcon, fbColor, fbTitle): (String, Color, String) = {
                                switch syncState {
                                case .authFailed:
                                    return ("exclamationmark.circle.fill", .red, "数据中心鉴权失败")
                                case .offline:
                                    return ("wifi.exclamationmark", .orange, "数据中心暂不可达")
                                default:
                                    return ("checkmark.circle.fill", .green, "数据中心状态")
                                }
                            }()
                            validationFeedbackBanner(
                                icon: fbIcon,
                                color: fbColor,
                                title: fbTitle,
                                detail: msg,
                                checkedAt: coordinator.metadataCenterLastSyncDate
                            )
                        }
                    }
                    .padding(.top, 4)
                }
            }
        }
        .padding(16)
        .glassCard(cornerRadius: 14)
    }

    private var duplicateMergeQuickCard: some View {
        HStack(alignment: .center, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Label("重复图片智能检测与无损合并", systemImage: "square.on.square")
                    .font(.system(size: 13.5, weight: .semibold))
                Text("跨「托管图库 + 外部监听文件夹」扫描完全相同文件、同源多版本与高低清重复图，择优保留无损最高清版本并合并全部收藏、标签与相册引用。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 8)

            Button {
                coordinator.duplicateFocusWallpaperId = nil
                coordinator.selectedSection = .duplicateMerger
                coordinator.startDuplicateScan(focusWallpaperId: nil)
            } label: {
                Label("打开重复合并工作台", systemImage: "arrow.triangle.merge")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
        .padding(16)
        .glassCard(cornerRadius: 14)
    }

    private var builtInDemoPackSection: some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Label("内置精选 4K 艺术演示壁纸集", systemImage: "wand.and.stars")
                    .font(.system(size: 13.5, weight: .semibold))
                Text("当图库为空或希望体验多色系、超宽屏及竖屏规则联动时，可一键补充内置高分辨率渐变艺术演示图。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                coordinator.importBuiltInDemoWallpapers(applyFirstToDesktop: false)
            } label: {
                Label("生成/导入精选 4K 演示集", systemImage: "sparkles")
            }
            .controlSize(.small)
        }
        .padding(16)
        .glassCard(cornerRadius: 14)
    }

    // MARK: - Tab 4: 本地采集接收服务、原站元数据管理、实时天气与性能缓存

    private var collectorServerConfigSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("本地浏览器原图采集 HTTP 接收服务", systemImage: "antenna.radiowaves.left.and.right")
                    .font(.system(size: 14, weight: .semibold))
                Spacer()
                HStack(spacing: 6) {
                    PulseDotView(color: coordinator.isCollectorServerOnline ? .green : .red)
                    Text(coordinator.isCollectorServerOnline ? "运行中 (127.0.0.1:\(String(coordinator.collectorServerPort)))" : "未启动")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(coordinator.isCollectorServerOnline ? .green : .red)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 3)
                .background(Capsule().fill((coordinator.isCollectorServerOnline ? Color.green : Color.red).opacity(0.13)))
            }

            Text("仅绑定本机回环接口 127.0.0.1 接收配套 Chromium 浏览器扩展直传的无损原图（默认端口 27182）。")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)

            HStack(spacing: 10) {
                Text("监听端口：")
                    .font(.system(size: 12))
                TextField("27182", text: $collectorPortInput)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 86)
                    .controlSize(.small)
                    .font(.system(size: 12, design: .monospaced))

                Button("应用端口并重启服务") {
                    if let port = Int(collectorPortInput.trimmingCharacters(in: .whitespaces)),
                       (1024...65535).contains(port) {
                        coordinator.restartCollectorServer(newPort: port)
                    } else {
                        collectorPortInput = String(coordinator.collectorServerPort)
                        coordinator.showToast("请输入 1024 ~ 65535 之间的有效端口号")
                    }
                }
                .controlSize(.small)

                if coordinator.collectorServerPort != Int(LocalCollectorServer.defaultPort) {
                    Button("恢复默认 27182") {
                        collectorPortInput = String(LocalCollectorServer.defaultPort)
                        coordinator.restartCollectorServer(newPort: Int(LocalCollectorServer.defaultPort))
                    }
                    .controlSize(.small)
                }

                Spacer()

                Button {
                    coordinator.revealBrowserExtensionInFinder()
                } label: {
                    Label("在 Finder 定位浏览器插件目录", systemImage: "puzzlepiece.extension.fill")
                }
                .controlSize(.small)
            }
        }
        .padding(16)
        .glassCard(cornerRadius: 14)
    }

    private var metadataBatchSyncConfigSection: some View {
        let platformItems = coordinator.wallpapers.filter { $0.artworkId != nil }
        let fetchedCount = platformItems.filter(\.isMetadataFetched).count
        let pendingCount = max(0, platformItems.count - fetchedCount)

        return VStack(alignment: .leading, spacing: 11) {
            Label("多平台作品原始命名、画师与中文标签同步维护", systemImage: "tag.circle.fill")
                .font(.system(size: 14, weight: .semibold))

            Text("已识别平台作品共 \(platformItems.count) 张（已完成元数据补全 \(fetchedCount) 张，待补全 \(pendingCount) 张）。配置好 Pixiv / Wallhaven Cookie 后，可对先前因权限受限未能获取标签的作品执行重刷。")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)

            HStack(spacing: 10) {
                if coordinator.metadataSyncRemainingCount > 0 {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("正在后台礼貌限流同步中（剩余 \(coordinator.metadataSyncRemainingCount) 张）...")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.indigo)
                    }
                } else {
                    Button {
                        coordinator.upgradeExistingLibraryPlatformInferences()
                        coordinator.startBackgroundPlatformMetadataSync(forceRetryAll: false)
                        coordinator.showToast("已启动未补全作品的原站元数据后台同步")
                    } label: {
                        Label("同步未补全作品 (\(pendingCount))", systemImage: "arrow.triangle.2.circlepath")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)

                    Button {
                        coordinator.upgradeExistingLibraryPlatformInferences()
                        coordinator.startBackgroundPlatformMetadataSync(forceRetryAll: true)
                        coordinator.showToast("已启动全量平台作品标题与中文标签重新拉取")
                    } label: {
                        Label("强制重新拉取全部平台标签", systemImage: "arrow.clockwise.circle")
                    }
                    .controlSize(.small)
                    .disabled(platformItems.isEmpty)
                }
                Spacer()
            }
        }
        .padding(16)
        .glassCard(cornerRadius: 14)
    }

    // MARK: - 实时天气与地理位置感知独立卡片 + 缩略图性能缓存独立卡片

    private var liveWeatherAndLocationSection: some View {
        let monitor = coordinator.contextMonitor
        let env = coordinator.environment
        let isSimulated = (monitor.simulatedWeatherOverride != nil)
        let weatherTint = Color(hex: env.weather.accentHex(isDaytime: env.isDaytime))
        let heroIcon = env.weather.liveIconName(isDaytime: env.isDaytime)

        return VStack(alignment: .leading, spacing: 14) {
            // 1. 顶部标题栏 + 定位模式胶囊切换器 + 立即刷新按钮
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Label("实时天气与地理位置感知", systemImage: "cloud.sun.fill")
                        .font(.system(size: 14, weight: .semibold))
                    Text("为条件规则引擎提供晴、阴、雨、雪、雾实时感知，支持 macOS 系统自动定位跟随或中英文城市指定。")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 8)

                // 双模式分段胶囊切换器（自动定位 vs 手动指定城市）
                HStack(spacing: 3) {
                    ForEach(WeatherLocationMode.allCases) { mode in
                        let selected = (monitor.locationMode == mode)
                        Button {
                            withAnimation(.easeInOut(duration: 0.18)) {
                                if mode == .manualCity {
                                    weatherCityInput = monitor.weatherCityQuery
                                }
                                monitor.setLocationMode(mode, requestPermissionIfNeeded: true)
                            }
                        } label: {
                            HStack(spacing: 4.5) {
                                Image(systemName: mode.iconName)
                                    .font(.system(size: 10.5, weight: .semibold))
                                Text(mode.displayName)
                                    .font(.system(size: 11.5, weight: selected ? .semibold : .medium))
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(selected ? Color.accentColor : Color.clear)
                            )
                            .foregroundStyle(selected ? .white : .primary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(3)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Color.primary.opacity(0.06))
                )

                Button {
                    refreshLiveWeatherManually()
                } label: {
                    HStack(spacing: 4) {
                        if monitor.weatherFetchStatus.isBusy {
                            ProgressView().controlSize(.mini).scaleEffect(0.75)
                        } else {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        Text(monitor.weatherFetchStatus.isBusy ? "更新中" : "刷新")
                            .font(.system(size: 11.5, weight: .medium))
                    }
                }
                .controlSize(.small)
                .disabled(monitor.weatherFetchStatus.isBusy)
            }

            // 2. 实况气象看板（Live Weather Hero Banner）
            HStack(alignment: .center, spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(weatherTint.opacity(0.15))
                        .frame(width: 48, height: 48)
                    Image(systemName: heroIcon)
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(weatherTint)
                }

                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        HStack(spacing: 4) {
                            Image(systemName: env.isAutoLocated ? "location.fill" : "mappin.and.ellipse")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(env.isAutoLocated ? Color.accentColor : .secondary)
                            Text(env.weatherLocationName)
                                .font(.system(size: 15, weight: .bold))
                        }

                        Text(env.isAutoLocated ? "系统定位" : "指定城市")
                            .font(.system(size: 10, weight: .semibold))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(
                                Capsule().fill((env.isAutoLocated ? Color.accentColor : Color.secondary).opacity(0.13))
                            )
                            .foregroundStyle(env.isAutoLocated ? Color.accentColor : .secondary)

                        if let temp = env.temperatureCelsius {
                            Text(String(format: "%.0f°C · %@", temp, env.weather.displayName))
                                .font(.system(size: 15, weight: .bold, design: .rounded))
                                .foregroundStyle(weatherTint)
                        } else {
                            Text(env.weather.displayName)
                                .font(.system(size: 14, weight: .bold))
                                .foregroundStyle(weatherTint)
                        }

                        if isSimulated {
                            Button {
                                monitor.simulatedWeatherOverride = nil
                                coordinator.showToast("已退出天气模拟，恢复真实实时天气")
                            } label: {
                                Label("退出模拟恢复实况", systemImage: "xmark.circle.fill")
                                    .font(.system(size: 10.5, weight: .semibold))
                            }
                            .buttonStyle(.plain)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2.5)
                            .background(Capsule().fill(Color.orange.opacity(0.16)))
                            .foregroundStyle(.orange)
                        }
                    }

                    FlowTagLayout(spacing: 6) {
                        if let apparent = env.apparentTemperatureCelsius {
                            weatherMetricPill(
                                icon: "thermometer.medium",
                                text: String(format: "体感 %.0f°C", apparent)
                            )
                        }
                        if let humidity = env.humidityPercent {
                            weatherMetricPill(
                                icon: "humidity.fill",
                                text: "相对湿度 \(humidity)%"
                            )
                        }
                        weatherMetricPill(
                            icon: "sparkles",
                            text: "命中规则条件：\(env.weather.displayName)"
                        )
                        if let updated = env.weatherUpdatedAt {
                            weatherMetricPill(
                                icon: "clock",
                                text: "更新于 \(Self.formatCheckTime(updated))"
                            )
                        }
                    }
                }

                Spacer(minLength: 8)

                Button {
                    coordinator.selectedSection = .rulesEngine
                } label: {
                    Label("编排天气壁纸规则", systemImage: "bolt.badge.clock.fill")
                }
                .controlSize(.small)
            }
            .padding(13)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(weatherTint.opacity(0.06))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(weatherTint.opacity(0.20), lineWidth: 1)
            )

            // 3. 地理位置配置与权限交互面板（随定位模式动态切换）
            if monitor.locationMode == .autoLocation {
                autoLocationPermissionPanel(monitor: monitor)
            } else {
                manualCityConfigurationPanel(monitor: monitor)
            }

            // 4. 异常或降级提示反馈条
            if case .failed(let errMsg) = monitor.weatherFetchStatus {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.red)
                    Text(errMsg)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.red)
                    Spacer()
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.red.opacity(0.08))
                )
            } else if case .fallbackWithNotice(let notice) = monitor.weatherFetchStatus,
                      monitor.locationMode == .manualCity || monitor.locationAuthState == .authorized {
                HStack(spacing: 7) {
                    Image(systemName: "info.circle.fill")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.orange)
                    Text(notice)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Spacer()
                }
            }
        }
        .padding(16)
        .glassCard(cornerRadius: 14)
    }

    @ViewBuilder
    private func autoLocationPermissionPanel(monitor: ContextMonitor) -> some View {
        switch monitor.locationAuthState {
        case .authorized:
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 15))
                    .foregroundStyle(.green)
                VStack(alignment: .leading, spacing: 2) {
                    Text("已开启 macOS 系统位置自动跟随（每 7 天更新一次位置）")
                        .font(.system(size: 12.5, weight: .semibold))
                    Text("日常每 30 分钟直接复用缓存位置更新实时天气（零后台定位耗电），系统位置每 7 天自动校准一次；跨城出行也可点击右侧按钮立即重新定位。")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Button {
                    refreshLiveWeatherManually(forceRelocate: true)
                } label: {
                    Label("重新定位", systemImage: "location.fill")
                }
                .controlSize(.small)
                .disabled(monitor.weatherFetchStatus.isBusy)
            }
            .padding(11)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color.green.opacity(0.07))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(Color.green.opacity(0.20), lineWidth: 1)
            )

        case .notDetermined:
            HStack(alignment: .center, spacing: 11) {
                Image(systemName: "location.circle.fill")
                    .font(.system(size: 18))
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text("授权系统定位权限，自动感知当前所在城市")
                        .font(.system(size: 12.5, weight: .semibold))
                    Text("允许访问位置后即可全自动识别所在城市与区县（位置仅用于天气查询；未授权前暂按备用城市「\(monitor.weatherCityQuery)」兜底）。")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Button {
                    monitor.requestLocationPermissionAndRefresh()
                } label: {
                    Label("请求权限并自动定位", systemImage: "location.fill")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(monitor.weatherFetchStatus.isBusy)
            }
            .padding(11)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color.accentColor.opacity(0.07))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(Color.accentColor.opacity(0.22), lineWidth: 1)
            )

        case .denied, .serviceDisabled:
            HStack(alignment: .center, spacing: 11) {
                Image(systemName: "location.slash.fill")
                    .font(.system(size: 16))
                    .foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text(monitor.locationAuthState == .denied ? "当前未开启 AuraWall 定位访问权限" : "macOS 定位服务未开启或当前进程未签名授权")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.orange)
                    Text("当前暂以备用城市「\(monitor.weatherCityQuery)」维持天气感知。您可在系统隐私设置中开启 AuraWall 定位权限，或切换为手动指定城市。")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Button {
                    monitor.openSystemLocationPrivacySettings()
                } label: {
                    Label("打开系统定位设置", systemImage: "gearshape.fill")
                }
                .buttonStyle(.borderedProminent)
                .tint(.orange)
                .controlSize(.small)

                Button("改用手动城市") {
                    weatherCityInput = monitor.weatherCityQuery
                    monitor.setLocationMode(.manualCity, requestPermissionIfNeeded: false)
                }
                .controlSize(.small)
            }
            .padding(11)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color.orange.opacity(0.08))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(Color.orange.opacity(0.24), lineWidth: 1)
            )
        }
    }

    private func manualCityConfigurationPanel(monitor: ContextMonitor) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 9) {
                Text("指定城市：")
                    .font(.system(size: 12.5, weight: .medium))

                TextField("支持中文、拼音或英文（如 北京 / 深圳南山 / Tokyo）", text: $weatherCityInput)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 300)
                    .controlSize(.small)
                    .onSubmit {
                        saveWeatherCity()
                    }

                Button {
                    saveWeatherCity()
                } label: {
                    Label("查询并应用城市", systemImage: "magnifyingglass")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(
                    weatherCityInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                    monitor.weatherFetchStatus.isBusy
                )

                Spacer()
            }

            FlowTagLayout(spacing: 6) {
                Text("常用城市快选：")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 3)

                ForEach(ContextMonitor.popularCities, id: \.label) { item in
                    let normalizedCurrent = ContextMonitor.cleanChineseCityName(monitor.weatherCityQuery).lowercased()
                    let isCurrent = normalizedCurrent == item.label.lowercased() || normalizedCurrent == item.query.lowercased()
                    Button {
                        weatherCityInput = item.query
                        applyQuickCity(item.query, displayLabel: item.label)
                    } label: {
                        Text(item.label)
                            .font(.system(size: 11, weight: isCurrent ? .semibold : .regular))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 3.5)
                            .background(
                                Capsule().fill(isCurrent ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.055))
                            )
                            .foregroundStyle(isCurrent ? Color.accentColor : .primary)
                    }
                    .buttonStyle(.plain)
                    .disabled(monitor.weatherFetchStatus.isBusy)
                }
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(0.035))
        )
    }

    private func weatherMetricPill(icon: String, text: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
            Text(text)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Capsule().fill(Color.primary.opacity(0.06)))
    }

    private var thumbnailPerformanceCacheSection: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                Label("缩略图与全网搜原图磁盘缓存", systemImage: "internaldrive.fill")
                    .font(.system(size: 14, weight: .semibold))
                Spacer()
                Text("当前占用：\(ByteCountFormatter.string(fromByteCount: cacheBytes, countStyle: .file))")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color.primary.opacity(0.06)))
            }

            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    if coordinator.thumbnailPrewarmRemainingCount > 0 {
                        Text("正在后台静默补齐磁盘缩略图（剩余 \(coordinator.thumbnailPrewarmRemainingCount) 张）...")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Color.accentColor)
                    } else {
                        Text("已缓存 \(cachedThumbCount) 张极速降采样小图与全网搜原图历史记录（启动与新图入库后自动静默补齐，严禁直接解码 4K/8K 原图）。")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 8)
                if coordinator.thumbnailPrewarmRemainingCount > 0 {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Button("预生成全库缩略图") {
                        coordinator.startBackgroundThumbnailPrewarm(force: true)
                        coordinator.showToast("已在后台启动全库缩略图静默补齐")
                        Task {
                            try? await Task.sleep(nanoseconds: 800_000_000)
                            refreshCacheSize()
                        }
                    }
                    .controlSize(.small)
                    .disabled(coordinator.availableWallpaperCount == 0)
                }
                Button("清理本地缓存") {
                    Task {
                        await ThumbnailCache.shared.clearAllCaches()
                        await OriginalImageSearcher.shared.clearAllCaches()
                        refreshCacheSize()
                        await MainActor.run {
                            coordinator.showToast("已清理缩略图与搜原图本地缓存")
                        }
                    }
                }
                .controlSize(.small)
            }
        }
        .padding(16)
        .glassCard(cornerRadius: 14)
    }

    // MARK: - 内部辅助方法

    private func refreshLiveWeatherManually(forceRelocate: Bool = false) {
        Task {
            let ok = await coordinator.contextMonitor.fetchLiveWeather(
                force: true,
                forceLocationRefresh: forceRelocate
            )
            let loc = coordinator.environment.weatherLocationName
            if ok {
                coordinator.showToast(forceRelocate ? "已重新定位至「\(loc)」并更新实时天气" : "已更新「\(loc)」实时天气")
            } else {
                coordinator.showToast("未能刷新实时天气，请查看卡片提示")
            }
        }
    }

    private func saveWeatherCity() {
        let trimmed = weatherCityInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        applyQuickCity(trimmed, displayLabel: trimmed)
    }

    private func applyQuickCity(_ query: String, displayLabel: String) {
        Task {
            let ok = await coordinator.contextMonitor.applyManualCityAndRefresh(query)
            if ok {
                let resolved = coordinator.environment.weatherLocationName
                coordinator.showToast("已切换至「\(resolved)」实时天气")
            } else {
                coordinator.showToast("未找到城市「\(displayLabel)」，请检查拼写")
            }
        }
    }

    private func refreshCacheSize() {
        Task {
            let thumbBytes = await ThumbnailCache.shared.diskCacheSizeBytes()
            let searchBytes = await OriginalImageSearcher.shared.diskCacheSizeBytes()
            let count = await ThumbnailCache.shared.cachedGridThumbnailCount()
            await MainActor.run {
                cacheBytes = thumbBytes + searchBytes
                cachedThumbCount = count
            }
        }
    }

    private func chooseCustomManagedDirectory() {
        let panel = NSOpenPanel()
        panel.title = "选择托管壁纸图库存储文件夹"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            StorageService.shared.setCustomManagedLibraryDirectory(url)
            managedPathDisplay = StorageService.shared.managedLibraryDirectory.path
            coordinator.showToast("已更新托管图库目录")
        }
    }

    private static func formatCheckTime(_ date: Date) -> String {
        let fmt = DateFormatter()
        fmt.dateFormat = "HH:mm:ss"
        return fmt.string(from: date)
    }
}
