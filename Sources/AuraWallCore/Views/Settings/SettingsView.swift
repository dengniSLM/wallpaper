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
                        builtInDemoPackSection
                    case .services:
                        collectorServerConfigSection
                        metadataBatchSyncConfigSection
                        weatherAndPerformanceSection
                    }
                }
                .padding(22)
            }
        }
        .onAppear {
            weatherCityInput = coordinator.contextMonitor.weatherCityQuery
            collectorPortInput = String(coordinator.collectorServerPort)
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
                            if tab == .aiEngine && coordinator.wdTaggerStatus.isReady && coordinator.preferCoreMLModel {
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
        .background(Color(nsColor: .windowBackgroundColor).opacity(0.4))
    }

    // MARK: - Tab 1: 通用启动、续航与默认调度策略

    private var generalAndPowerSection: some View {
        VStack(alignment: .leading, spacing: 13) {
            Label("常规启动、剪贴板与续航策略", systemImage: "gearshape.2.fill")
                .font(.system(size: 14, weight: .semibold))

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

            Toggle("切换 macOS 桌面空间（Spaces）时自动同步当前壁纸（防止未开「在所有空间中显示」时残留旧壁纸或系统轮播）", isOn: $coordinator.syncWallpaperAcrossSpaces)
                .font(.system(size: 13))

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

            HStack(spacing: 6) {
                Image(systemName: "sparkles.rectangle.stack")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Text("柔和渐变夹层位于桌面图标与窗口下方且鼠标完全穿透，动画完毕自动释放零常驻内存；系统开启「减弱动态效果」时自动跳过。")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .glassCard(cornerRadius: 14)
    }

    // MARK: - Tab 2: 本地 AI 视觉与二次元角色识别模型 (WD-SwinV2-Tagger-v3 CoreML)

    private var aiModelEngineCard: some View {
        let status = coordinator.wdTaggerStatus
        let isActivePro = status.isReady && coordinator.preferCoreMLModel

        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill((isActivePro ? Color.pink : Color.accentColor).opacity(0.14))
                        .frame(width: 44, height: 44)
                    Image(systemName: isActivePro ? "sparkles" : "cpu.fill")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(isActivePro ? .pink : Color.accentColor)
                }

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text("WD-SwinV2-Tagger-v3 端侧角色与场景引擎")
                            .font(.system(size: 14.5, weight: .bold))
                        aiModelStatusBadge(status)
                    }
                    Text("专为二次元与混合图库定制的原生 CoreML 视觉小模型：支持离线识别 2,751 个动漫/游戏角色，精准分流二次元无人风景、城市建筑、星空、萌宠动物与角色主体。")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }

                Spacer()
            }

            // 资源占用与能力特性胶囊说明（FlowTagLayout 防裁切）
            FlowTagLayout(spacing: 6) {
                aiSpecPill(icon: "memorychip", text: "空闲常驻内存：0 MB（15s 自动卸载）", tint: .green)
                aiSpecPill(icon: "bolt.fill", text: "Batch=8 Apple Silicon GPU 融合加速", tint: .indigo)
                aiSpecPill(icon: "person.fill", text: "2,751 热门角色直出中文名", tint: .pink)
                aiSpecPill(icon: "checkmark.shield.fill", text: "100% 本地离线 · SHA-256 校验", tint: .teal)
            }

            Divider().opacity(0.45)

            // 模型安装/下载进度/卸载操作区
            switch status {
            case .notInstalled:
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("当前正在使用：macOS 原生多信号 Vision 保底引擎（0 MB 磁盘占用）")
                            .font(.system(size: 12, weight: .semibold))
                        Text("点击右侧按钮按需下载增强模型（约 273 MB，内置 HuggingFace 与国内镜像自动容灾，可随时一键清理）。")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        coordinator.startWDTaggerModelDownload()
                    } label: {
                        Label("下载并启用角色识别模型 (~273 MB)", systemImage: "arrow.down.circle.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.pink)
                    .controlSize(.small)
                }

            case .downloading(let progress, let downloadedMB, let totalMB, let stageText):
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(stageText)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.pink)
                        Spacer()
                        Text(String(format: "%.1f / %.1f MB (%.0f%%)", downloadedMB, totalMB, progress * 100))
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundStyle(.secondary)
                        Button("取消下载") {
                            coordinator.cancelWDTaggerModelDownload()
                        }
                        .controlSize(.mini)
                    }
                    ProgressView(value: progress, total: 1.0)
                        .tint(.pink)
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 9).fill(Color.pink.opacity(0.06)))

            case .ready(let diskBytes, let isLoaded):
                VStack(alignment: .leading, spacing: 11) {
                    HStack {
                        Toggle("优先使用 WD-SwinV2 CoreML 深度角色与题材分析引擎", isOn: $coordinator.preferCoreMLModel)
                            .font(.system(size: 12.5, weight: .medium))
                        Spacer()
                        Text("磁盘占用：\(ByteCountFormatter.string(fromByteCount: diskBytes, countStyle: .file)) · \(isLoaded ? "推理热加载中" : "已卸载 (0 MB 内存)")")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)

                        Button(role: .destructive) {
                            coordinator.uninstallWDTaggerModel()
                        } label: {
                            Label("清理模型释放空间", systemImage: "trash")
                        }
                        .controlSize(.small)
                    }
                }

            case .failed(let message):
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("模型下载或本机编译失败")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.red)
                        Text(message)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        coordinator.startWDTaggerModelDownload()
                    } label: {
                        Label("重新下载安装", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 9).fill(Color.red.opacity(0.08)))
            }

            Divider().opacity(0.45)

            // 角色置信度阈值与自动重跑设置
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    Text("角色识别置信度阈值：")
                        .font(.system(size: 12, weight: .medium))
                    Slider(value: $coordinator.characterConfidenceThreshold, in: 0.35...0.75, step: 0.01)
                        .frame(width: 200)
                    Text(String(format: "%.0f%%", coordinator.characterConfidenceThreshold * 100))
                        .font(.system(size: 12, weight: .bold, design: .monospaced))
                        .foregroundStyle(.pink)
                        .frame(width: 40, alignment: .leading)

                    Text(
                        coordinator.characterConfidenceThreshold < 0.45 ? "广度优先（能认出更多同人画风，偶有近似角色）" :
                        coordinator.characterConfidenceThreshold > 0.62 ? "严格防误报（仅高把握角色才打标）" :
                        "推荐平衡值（兼顾同人画风召回率与零误报）"
                    )
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)

                    Spacer()
                }

                Toggle("首次下载安装好角色模型后，自动在后台为全图库升级一次角色与题材分类标签", isOn: $coordinator.autoReanalyzeAfterModelReady)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .glassCard(cornerRadius: 14, isHighlighted: isActivePro)
    }

    private var libraryBatchReanalyzeCard: some View {
        let activeWallpapers = coordinator.wallpapers.filter { !$0.isGlobalBlocked }
        let totalCount = activeWallpapers.count
        let charTaggedCount = coordinator.characterTaggedWallpaperCount
        let isRunning = coordinator.analyzingCount > 0
        let batchTotal = max(coordinator.batchReanalyzeTotalCount, coordinator.analyzingCount)
        let finishedInBatch = max(0, batchTotal - coordinator.analyzingCount)
        let progress = batchTotal > 0 ? Double(finishedInBatch) / Double(batchTotal) : 0

        return VStack(alignment: .leading, spacing: 13) {
            HStack {
                Label("全图库智能重打标与「按画面主体分流」校准", systemImage: "wand.and.stars")
                    .font(.system(size: 14, weight: .semibold))
                Spacer()
                Text("可用壁纸 \(totalCount) 张 · 已识别角色图 \(charTaggedCount) 张")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color.primary.opacity(0.06)))
            }

            Text("按「画面主体内容」重新校准分类与视觉标签：二次元无人风景/建筑/星空/萌宠自动归入对应题材分类，「动漫插画」聚焦于二次元角色主体图。重打标将 100% 保留你的手动标签、文件夹标签与 Pixiv/Wallhaven 原站标签。")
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
                             ? "正在后台批量智能识别中：已完成 \(finishedInBatch) / \(batchTotal) 张（剩余 \(coordinator.analyzingCount) 张）..."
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
                        coordinator.reanalyzeEntireLibrary()
                    } label: {
                        Label(
                            coordinator.wdTaggerStatus.isReady && coordinator.preferCoreMLModel
                                ? "使用 WD-SwinV2 引擎重打标全库 (\(totalCount) 张)"
                                : "使用重构版原生引擎重打标全库 (\(totalCount) 张)",
                            systemImage: "sparkles"
                        )
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(totalCount == 0)

                    if !coordinator.wdTaggerStatus.isReady && !coordinator.wdTaggerStatus.isDownloading {
                        Text("提示：先下载上方 WD-SwinV2 角色模型再重打标，可同步识别 2,751 个二次元角色名。")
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
    private func aiModelStatusBadge(_ status: WDTaggerModelStatus) -> some View {
        let (text, color, icon): (String, Color, String) = {
            switch status {
            case .notInstalled:
                return ("未安装扩展模型 · 原生引擎保底", .secondary, "circle.dashed")
            case .downloading:
                return ("正在安装编译...", .pink, "arrow.down.circle")
            case .ready(_, let isLoaded):
                if !coordinator.preferCoreMLModel {
                    return ("已安装 (当前已暂停启用)", .orange, "pause.circle.fill")
                }
                return isLoaded
                    ? ("角色模型推理中 (GPU 加速)", .indigo, "bolt.circle.fill")
                    : ("角色模型就绪 · 空闲 0 MB 内存", .green, "checkmark.circle.fill")
            case .failed:
                return ("安装异常", .red, "exclamationmark.circle.fill")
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
            }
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
                    Text(coordinator.isCollectorServerOnline ? "运行中 (127.0.0.1:\(coordinator.collectorServerPort))" : "未启动")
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
                    revealBrowserExtensionFolder()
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

    private var weatherAndPerformanceSection: some View {
        let env = coordinator.environment
        let currentWeatherDesc = env.temperatureCelsius.map {
            String(format: "%@ · %@ %.0f°C", env.weatherLocationName, env.weather.displayName, $0)
        } ?? "\(env.weatherLocationName) · \(env.weather.displayName)"

        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("实时天气感知地区与缩略图性能缓存", systemImage: "bolt.shield.fill")
                    .font(.system(size: 14, weight: .semibold))
                Spacer()
                Label("当前天气快照：\(currentWeatherDesc)", systemImage: env.weather.iconName)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.teal)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color.teal.opacity(0.12)))
            }

            HStack(spacing: 10) {
                Text("天气感知城市（英文或拼音，如 Shanghai / Beijing / Shenzhen / Tokyo）：")
                    .font(.system(size: 12))
                TextField("城市名", text: $weatherCityInput)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 150)
                    .controlSize(.small)
                    .onSubmit {
                        saveWeatherCity()
                    }
                Button("更新并刷新天气") {
                    saveWeatherCity()
                }
                .controlSize(.small)
                Spacer()
            }

            Divider().opacity(0.5)

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("缩略图与全网搜原图磁盘缓存")
                        .font(.system(size: 12, weight: .medium))
                    if coordinator.thumbnailPrewarmRemainingCount > 0 {
                        Text("正在后台静默补齐磁盘缩略图（剩余 \(coordinator.thumbnailPrewarmRemainingCount) 张）· 当前占用 \(ByteCountFormatter.string(fromByteCount: cacheBytes, countStyle: .file))")
                            .font(.system(size: 11))
                            .foregroundStyle(Color.accentColor)
                    } else {
                        Text("当前占用：\(ByteCountFormatter.string(fromByteCount: cacheBytes, countStyle: .file))（已缓存 \(cachedThumbCount) 张极速小图及搜原图历史记录，启动与入库后自动补齐）")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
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

    private func saveWeatherCity() {
        let trimmed = weatherCityInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        coordinator.contextMonitor.weatherCityQuery = trimmed
        coordinator.showToast("正在刷新「\(trimmed)」实时天气...")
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

    private func revealBrowserExtensionFolder() {
        let candidates: [URL] = [
            Bundle.main.resourceURL?.appendingPathComponent("BrowserExtension"),
            URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("BrowserExtension"),
            Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("BrowserExtension")
        ].compactMap { $0 }

        if let found = candidates.first(where: { FileManager.default.fileExists(atPath: $0.path) }) {
            NSWorkspace.shared.activateFileViewerSelecting([found])
        } else {
            coordinator.showToast("插件目录位于工程根目录 BrowserExtension/")
        }
    }

    private static func formatCheckTime(_ date: Date) -> String {
        let fmt = DateFormatter()
        fmt.dateFormat = "HH:mm:ss"
        return fmt.string(from: date)
    }
}
