import SwiftUI

// MARK: - 可视化自动化规则创建与编辑面板

public struct RuleEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var coordinator: AppCoordinator
    let existingRule: ScheduleRuleItem?

    // 基础信息
    @State private var name: String = ""

    // 触发条件开关与值
    @State private var enableTimeWindow: Bool = false
    @State private var startHour: Int = 20
    @State private var startMinute: Int = 0
    @State private var endHour: Int = 7
    @State private var endMinute: Int = 0

    @State private var enableAppearance: Bool = false
    @State private var appearanceMode: SystemAppearanceMode = .dark

    @State private var selectedTopologies: Set<DisplayTopologyMode> = []
    @State private var selectedWeekdays: Set<Int> = []
    @State private var specificMonthDay: String = ""

    @State private var targetAppsInput: String = ""
    @State private var appMatchMode: AppTriggerMatchMode = .frontmostActive

    @State private var selectedWeathers: Set<WeatherConditionType> = []
    @State private var enablePowerMode: Bool = false
    @State private var powerMode: PowerSourceMode = .battery

    // 目标壁纸与显示策略
    @State private var targetType: RuleTargetType = .smartFilter
    @State private var smartFilter = SmartFilterCriteria()
    @State private var selectedAlbumId: UUID? = nil
    @State private var selectedWallpaperId: UUID? = nil
    @State private var rulePreviewSessionId: UUID = UUID()

    @State private var rotationMinutes: Int = 30
    @State private var shuffleOrder: Bool = true
    @State private var multiScreenMode: MultiScreenDispatchMode = .independentMatch
    @State private var targetScreenName: String = ""
    @State private var scalingMode: WallpaperScalingMode = .fill
    @State private var enforceAspectMatch: Bool = true
    @State private var enforceResolutionCheck: Bool = true

    /// 当前动态智能筛选池是否处于「根据屏幕自适应」尺寸模式
    private var isScreenAdaptiveAspect: Bool {
        smartFilter.aspectCategories.isEmpty && enforceAspectMatch
    }

    /// 当前动态智能筛选池是否处于「根据屏幕自适应」清晰度模式
    private var isScreenAdaptiveResolution: Bool {
        smartFilter.minimumResolution == nil && enforceResolutionCheck
    }

    public init(coordinator: AppCoordinator, existingRule: ScheduleRuleItem?) {
        self.coordinator = coordinator
        self.existingRule = existingRule
    }

    public var body: some View {
        VStack(spacing: 0) {
            // 顶部栏
            HStack {
                Text(existingRule == nil ? "新建智能切换规则" : "编辑规则：\(existingRule?.name ?? "")")
                    .font(.system(size: 16, weight: .bold))
                Spacer()
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(existingRule == nil ? "创建规则" : "保存更改") {
                    saveRule()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(16)
            .background(AuraWallSurfaceColors.toolbarBackground)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    // 1. 规则名称
                    VStack(alignment: .leading, spacing: 6) {
                        Text("1. 规则名称")
                            .font(.system(size: 13, weight: .bold))
                        TextField("例如：深夜极简护眼 / 外接带鱼屏画廊 / 雨天静谧氛围", text: $name)
                            .textFieldStyle(.roundedBorder)
                    }
                    .padding(14)
                    .glassCard(cornerRadius: 12)

                    // 2. 触发条件组合 (AND 交集)
                    triggerConditionsCard

                    // 3. 目标展示壁纸绑定
                    targetWallpapersCard

                    // 4. 轮换频率与多屏渲染策略
                    dispatchAndScalingCard
                }
                .padding(18)
            }
        }
        .frame(width: 660, height: 680)
        .onAppear {
            loadExistingValues()
            syncRuleSingleWallpaperPreviewSession()
        }
        .onDisappear {
            QuickLookPreviewCoordinator.shared.popSheetPreviewSession(id: rulePreviewSessionId)
        }
        .onChange(of: targetType) { _, _ in
            syncRuleSingleWallpaperPreviewSession()
        }
        .onChange(of: selectedWallpaperId) { _, _ in
            syncRuleSingleWallpaperPreviewSession()
            QuickLookPreviewCoordinator.shared.syncWithCoordinatorState()
        }
        .dismissSheetOnOutsideClick()
    }

    private func syncRuleSingleWallpaperPreviewSession() {
        let sid = rulePreviewSessionId
        guard targetType == .singleWallpaper, selectedWallpaperId != nil else {
            QuickLookPreviewCoordinator.shared.popSheetPreviewSession(id: sid)
            return
        }
        QuickLookPreviewCoordinator.shared.pushSheetPreviewSession(
            QuickLookPreviewCoordinator.SheetPreviewSession(
                id: sid,
                resolveSubject: {
                    guard targetType == .singleWallpaper,
                          let wpId = selectedWallpaperId,
                          let wp = coordinator.wallpapers.first(where: { $0.id == wpId && !$0.isGlobalBlocked }) else {
                        return nil
                    }
                    return .localWallpaper(wp, anchorKey: "rule_single:\(wp.id.uuidString)")
                },
                stepSelection: { step in
                    guard targetType == .singleWallpaper, step != 0 else { return false }
                    let pool = coordinator.wallpapers.filter { !$0.isGlobalBlocked }
                    guard let curId = selectedWallpaperId,
                          let curIdx = pool.firstIndex(where: { $0.id == curId }) else {
                        return false
                    }
                    let nextIdx = curIdx + step
                    guard pool.indices.contains(nextIdx) else { return false }
                    selectedWallpaperId = pool[nextIdx].id
                    return true
                }
            )
        )
    }

    // MARK: - 触发条件配置卡片

    private var triggerConditionsCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("2. 触发条件配置（所有勾选启用的条件同时满足时触发）")
                    .font(.system(size: 13, weight: .bold))
                Spacer()
            }

            // 时间段
            VStack(alignment: .leading, spacing: 8) {
                Toggle("限定时间段（支持跨午夜，如 20:00 至次日 07:00）", isOn: $enableTimeWindow)
                    .font(.system(size: 12, weight: .medium))
                if enableTimeWindow {
                    HStack(spacing: 8) {
                        Text("从").font(.system(size: 12)).foregroundStyle(.secondary)
                        Picker("", selection: $startHour) {
                            ForEach(0..<24, id: \.self) { h in Text(String(format: "%02d", h)).tag(h) }
                        }.frame(width: 64).labelsHidden()
                        Text(":")
                        Picker("", selection: $startMinute) {
                            ForEach([0, 15, 30, 45], id: \.self) { m in Text(String(format: "%02d", m)).tag(m) }
                        }.frame(width: 64).labelsHidden()

                        Text("至").font(.system(size: 12)).foregroundStyle(.secondary).padding(.horizontal, 4)

                        Picker("", selection: $endHour) {
                            ForEach(0..<24, id: \.self) { h in Text(String(format: "%02d", h)).tag(h) }
                        }.frame(width: 64).labelsHidden()
                        Text(":")
                        Picker("", selection: $endMinute) {
                            ForEach([0, 15, 30, 45], id: \.self) { m in Text(String(format: "%02d", m)).tag(m) }
                        }.frame(width: 64).labelsHidden()
                    }
                    .padding(.leading, 20)
                }
            }

            Divider().opacity(0.4)

            // 系统深浅色外观
            HStack {
                Toggle("限定 macOS 系统深浅色外观", isOn: $enableAppearance)
                    .font(.system(size: 12, weight: .medium))
                Spacer()
                if enableAppearance {
                    Picker("", selection: $appearanceMode) {
                        ForEach(SystemAppearanceMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 180)
                    .labelsHidden()
                }
            }

            Divider().opacity(0.4)

            // 显示器连接拓扑
            VStack(alignment: .leading, spacing: 6) {
                Text("显示器连接场景（不选表示不限屏幕环境）")
                    .font(.system(size: 12, weight: .medium))
                FlowTagLayout(spacing: 6) {
                    ForEach(DisplayTopologyMode.allCases) { topo in
                        let active = selectedTopologies.contains(topo)
                        FilterPillButton(title: topo.displayName, icon: "display", isSelected: active) {
                            if active { selectedTopologies.remove(topo) } else { selectedTopologies.insert(topo) }
                        }
                    }
                }
            }

            Divider().opacity(0.4)

            // 星期与纪念日
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("星期或特定日期（不选表示每天生效）")
                        .font(.system(size: 12, weight: .medium))
                    Spacer()
                    Button("工作日") { selectedWeekdays = [2, 3, 4, 5, 6] }.controlSize(.mini)
                    Button("周末") { selectedWeekdays = [1, 7] }.controlSize(.mini)
                    Button("清空") { selectedWeekdays = [] }.controlSize(.mini)
                }
                HStack(spacing: 6) {
                    let days: [(Int, String)] = [(2, "周一"), (3, "周二"), (4, "周三"), (5, "周四"), (6, "周五"), (7, "周六"), (1, "周日")]
                    ForEach(days, id: \.0) { code, label in
                        let on = selectedWeekdays.contains(code)
                        FilterPillButton(title: label, isSelected: on) {
                            if on { selectedWeekdays.remove(code) } else { selectedWeekdays.insert(code) }
                        }
                    }
                    Spacer()
                    TextField("指定月-日 如 12-25", text: $specificMonthDay)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 130)
                        .font(.system(size: 11))
                }
            }

            Divider().opacity(0.4)

            // 前台软件 / 工作专注联动
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("应用/工作状态联动（填入应用名称，多个用逗号分隔，留空不限）")
                        .font(.system(size: 12, weight: .medium))
                    Spacer()
                    Picker("", selection: $appMatchMode) {
                        ForEach(AppTriggerMatchMode.allCases) { m in
                            Text(m.displayName).tag(m)
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(width: 150)
                }
                TextField("例如：Xcode, Cursor, Final Cut Pro, Zoom", text: $targetAppsInput)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12))
            }

            Divider().opacity(0.4)

            // 天气与电源联动
            HStack(alignment: .top, spacing: 20) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("实时天气条件（不选不限）")
                        .font(.system(size: 12, weight: .medium))
                    FlowTagLayout(spacing: 6) {
                        ForEach(WeatherConditionType.allCases) { w in
                            let on = selectedWeathers.contains(w)
                            FilterPillButton(title: w.displayName, icon: w.iconName, isSelected: on) {
                                if on { selectedWeathers.remove(w) } else { selectedWeathers.insert(w) }
                            }
                        }
                    }
                }

                Divider()

                VStack(alignment: .leading, spacing: 6) {
                    Toggle("限定电源状态", isOn: $enablePowerMode)
                        .font(.system(size: 12, weight: .medium))
                    if enablePowerMode {
                        Picker("", selection: $powerMode) {
                            ForEach(PowerSourceMode.allCases) { pm in
                                Text(pm.displayName).tag(pm)
                            }
                        }
                        .labelsHidden()
                        .controlSize(.small)
                    }
                }
                .frame(width: 165)
            }
        }
        .padding(14)
        .glassCard(cornerRadius: 12)
    }

    // MARK: - 目标壁纸池配置卡片

    private var targetWallpapersCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("3. 触发后展示哪些壁纸")
                    .font(.system(size: 13, weight: .bold))
                Spacer()
                Picker("", selection: $targetType) {
                    ForEach(RuleTargetType.allCases) { t in
                        Text(t.displayName).tag(t)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 320)
                .labelsHidden()
            }

            switch targetType {
            case .smartFilter:
                VStack(alignment: .leading, spacing: 10) {
                    Text("勾选动态过滤条件（后续新导入或网页采集的匹配壁纸会自动纳入此规则轮换）：")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)

                    // 12 色系
                    HStack(spacing: 5) {
                        Text("主题色:").font(.system(size: 11)).foregroundStyle(.secondary).frame(width: 48, alignment: .leading)
                        ForEach(StandardColorCategory.allCases) { c in
                            let on = smartFilter.colorCategories.contains(c)
                            ColorDotButton(category: c, isSelected: on) {
                                if on { smartFilter.colorCategories.remove(c) } else { smartFilter.colorCategories.insert(c) }
                            }
                        }
                    }

                    // 明暗调
                    HStack(spacing: 6) {
                        Text("明暗度:").font(.system(size: 11)).foregroundStyle(.secondary).frame(width: 48, alignment: .leading)
                        ForEach(BrightnessLevel.allCases) { b in
                            let on = smartFilter.brightnessLevels.contains(b)
                            FilterPillButton(title: b.displayName, icon: b.iconName, isSelected: on) {
                                if on { smartFilter.brightnessLevels.remove(b) } else { smartFilter.brightnessLevels.insert(b) }
                            }
                        }
                        Divider().frame(height: 14)
                        Toggle("仅收藏壁纸", isOn: $smartFilter.onlyFavorites)
                            .font(.system(size: 11))
                    }

                    // 壁纸尺寸样式（根据屏幕自适应 / 横屏 / 宽屏 / 竖屏 / 方屏）
                    HStack(alignment: .top, spacing: 6) {
                        Text("尺寸:").font(.system(size: 11)).foregroundStyle(.secondary).frame(width: 48, alignment: .leading).padding(.top, 5)
                        FlowTagLayout(spacing: 6) {
                            FilterPillButton(
                                title: "根据屏幕自适应",
                                icon: "display",
                                isSelected: isScreenAdaptiveAspect
                            ) {
                                if isScreenAdaptiveAspect {
                                    enforceAspectMatch = false
                                } else {
                                    smartFilter.aspectCategories.removeAll()
                                    enforceAspectMatch = true
                                }
                            }
                            .help("根据当前连接的每块显示器屏幕比例（横屏 / 宽屏 / 竖屏 / 方屏）自动匹配对应尺寸壁纸")

                            ForEach(AspectCategory.allCases) { aspect in
                                let on = smartFilter.aspectCategories.contains(aspect)
                                FilterPillButton(
                                    title: aspect.ruleStyleLabel,
                                    icon: aspect.iconName,
                                    isSelected: on
                                ) {
                                    if on {
                                        smartFilter.aspectCategories.remove(aspect)
                                        if smartFilter.aspectCategories.isEmpty {
                                            enforceAspectMatch = true
                                        }
                                    } else {
                                        smartFilter.aspectCategories.insert(aspect)
                                    }
                                }
                                .help(aspect.ruleStyleTooltip)
                            }
                        }
                    }

                    // 壁纸清晰度门槛（根据屏幕自适应：4K屏≥2K / 2K屏≥1080P，或手动锁定固定最低清晰度）
                    HStack(alignment: .top, spacing: 6) {
                        Text("清晰度:").font(.system(size: 11)).foregroundStyle(.secondary).frame(width: 48, alignment: .leading).padding(.top, 5)
                        FlowTagLayout(spacing: 6) {
                            FilterPillButton(
                                title: "根据屏幕自适应",
                                icon: "sparkles.tv",
                                isSelected: isScreenAdaptiveResolution
                            ) {
                                if isScreenAdaptiveResolution {
                                    enforceResolutionCheck = false
                                } else {
                                    smartFilter.minimumResolution = nil
                                    enforceResolutionCheck = true
                                }
                            }
                            .help("根据当前连接的每块显示器分辨率自动过滤低清壁纸（5K+ 屏最低 4K、4K 屏最低 2K、2K/1080P 屏最低 1080P）")

                            ForEach(ResolutionTier.selectableMinimumTiers) { tier in
                                let on = (smartFilter.minimumResolution == tier)
                                FilterPillButton(
                                    title: tier.ruleMinimumLabel,
                                    isSelected: on
                                ) {
                                    if on {
                                        smartFilter.minimumResolution = nil
                                        enforceResolutionCheck = true
                                    } else {
                                        smartFilter.minimumResolution = tier
                                    }
                                }
                                .help(tier.ruleMinimumTooltip)
                            }
                        }
                    }

                    // 样式题材
                    HStack(alignment: .top, spacing: 6) {
                        Text("样式:").font(.system(size: 11)).foregroundStyle(.secondary).frame(width: 48, alignment: .leading).padding(.top, 4)
                        FlowTagLayout(spacing: 6) {
                            ForEach(WallpaperStyleCategory.allCases) { sc in
                                let on = smartFilter.styleCategories.contains(sc)
                                FilterPillButton(title: sc.rawValue, isSelected: on) {
                                    if on { smartFilter.styleCategories.remove(sc) } else { smartFilter.styleCategories.insert(sc) }
                                }
                            }
                        }
                    }

                    // 采集来源
                    HStack(alignment: .top, spacing: 6) {
                        Text("来源:").font(.system(size: 11)).foregroundStyle(.secondary).frame(width: 48, alignment: .leading).padding(.top, 4)
                        FlowTagLayout(spacing: 6) {
                            ForEach(WallpaperSourcePlatform.allCases) { plat in
                                let on = smartFilter.sourcePlatforms.contains(plat)
                                FilterPillButton(title: plat.filterPillTitle, icon: plat.iconName, isSelected: on) {
                                    if on { smartFilter.sourcePlatforms.remove(plat) } else { smartFilter.sourcePlatforms.insert(plat) }
                                }
                            }
                        }
                    }

                    let previewInfo = smartFilterPreviewSummary
                    Text(previewInfo.text)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(previewInfo.effectiveCount > 0 ? Color.accentColor : Color.orange)
                }

            case .album:
                if coordinator.albums.isEmpty {
                    Text("当前尚未创建固定相册，请先在主界面左侧栏新建相册并添加壁纸。")
                        .font(.system(size: 12))
                        .foregroundStyle(.orange)
                } else {
                    Picker("选择固定相册：", selection: $selectedAlbumId) {
                        Text("请选择相册").tag(UUID?.none)
                        ForEach(coordinator.albums, id: \.id) { album in
                            Text("\(album.name) (\(album.wallpaperIds.count) 张)").tag(UUID?.some(album.id))
                        }
                    }
                }

            case .singleWallpaper:
                VStack(alignment: .leading, spacing: 10) {
                    Picker("选择指定单张壁纸：", selection: $selectedWallpaperId) {
                        Text("请选择壁纸").tag(UUID?.none)
                        ForEach(coordinator.wallpapers.filter { !$0.isGlobalBlocked }, id: \.id) { wp in
                            Text("\(wp.displayTitle) (\(wp.formattedDimensions))").tag(UUID?.some(wp.id))
                        }
                    }

                    if let wpId = selectedWallpaperId,
                       let wp = coordinator.wallpapers.first(where: { $0.id == wpId && !$0.isGlobalBlocked }) {
                        HStack(spacing: 12) {
                            Color.clear
                                .frame(width: 96, height: 60)
                                .overlay {
                                    AsyncThumbnailView(
                                        fileURL: wp.fileURL,
                                        fileHash: wp.fileHash,
                                        primaryHex: wp.primaryHex,
                                        tier: .grid,
                                        contentMode: .fill,
                                        focalPoint: wp.resolvedFocalPoint
                                    )
                                }
                                .clipped()
                                .background {
                                    QuickLookSelectedCardAnchor(
                                        anchorKey: "rule_single:\(wp.id.uuidString)",
                                        layout: .aspectFill(topCornerRadius: 8, bottomCornerRadius: 8)
                                    )
                                }
                                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .strokeBorder(Color.accentColor.opacity(0.65), lineWidth: 1.2)
                                )
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    QuickLookPreviewCoordinator.resignTextInputFocusIfNeeded()
                                }
                                .onTapGesture(count: 2) {
                                    QuickLookPreviewCoordinator.resignTextInputFocusIfNeeded()
                                    QuickLookPreviewCoordinator.shared.presentQuickLook(
                                        for: wp,
                                        anchorKey: "rule_single:\(wp.id.uuidString)"
                                    )
                                }

                            VStack(alignment: .leading, spacing: 3) {
                                Text(wp.displayTitle)
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .lineLimit(1)
                                Text("\(wp.formattedDimensions) · \(wp.resolutionTier.rawValue) · \(wp.formattedFileSize)")
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }

                            Spacer()

                            Button {
                                QuickLookPreviewCoordinator.resignTextInputFocusIfNeeded()
                                QuickLookPreviewCoordinator.shared.presentQuickLook(
                                    for: wp,
                                    anchorKey: "rule_single:\(wp.id.uuidString)"
                                )
                            } label: {
                                Label("预览原图 (空格)", systemImage: "eye")
                                    .font(.system(size: 11.5))
                            }
                            .controlSize(.small)
                        }
                        .padding(10)
                        .background(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(Color.primary.opacity(0.04))
                        )
                    }
                }
            }
        }
        .padding(14)
        .glassCard(cornerRadius: 12)
    }

    // MARK: - 轮换与多显示器策略卡片

    private var dispatchAndScalingCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("4. 轮换周期与多屏幕适配")
                .font(.system(size: 13, weight: .bold))

            HStack(spacing: 18) {
                HStack(spacing: 6) {
                    Text("自动轮换:")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    Picker("", selection: $rotationMinutes) {
                        Text("命中时切一次 (不定时轮换)").tag(0)
                        Text("每 5 分钟").tag(5)
                        Text("每 15 分钟").tag(15)
                        Text("每 30 分钟").tag(30)
                        Text("每 45 分钟").tag(45)
                        Text("每 1 小时").tag(60)
                        Text("每 2 小时").tag(120)
                    }
                    .labelsHidden()
                    .frame(width: 170)
                }

                Toggle("随机抽取顺序", isOn: $shuffleOrder)
                    .font(.system(size: 12))
            }

            HStack(spacing: 18) {
                HStack(spacing: 6) {
                    Text("多屏策略:")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    Picker("", selection: $multiScreenMode) {
                        ForEach(MultiScreenDispatchMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 230)
                }

                HStack(spacing: 6) {
                    Text("画面缩放:")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    Picker("", selection: $scalingMode) {
                        ForEach(WallpaperScalingMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 195)
                }
            }

            if multiScreenMode == .specificScreen {
                TextField("输入目标显示器名称关键词（如 LG UltraWide 或 Built-in）", text: $targetScreenName)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12))
            }

            VStack(alignment: .leading, spacing: 7) {
                if targetType == .smartFilter && !smartFilter.aspectCategories.isEmpty {
                    let selectedNames = AspectCategory.allCases
                        .filter { smartFilter.aspectCategories.contains($0) }
                        .map(\.ruleStyleLabel)
                        .joined(separator: " / ")
                    Label("已按上方指定尺寸（\(selectedNames)）筛选画幅", systemImage: "aspectratio")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.accentColor.opacity(0.9))
                } else {
                    Toggle("自动过滤与当前屏幕横竖比例严重不符的图片", isOn: $enforceAspectMatch)
                        .font(.system(size: 11))
                }

                if targetType == .smartFilter, let minRes = smartFilter.minimumResolution {
                    Label("已按上方指定清晰度（\(minRes.ruleMinimumLabel)）筛选壁纸", systemImage: "sparkles.tv")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.accentColor.opacity(0.9))
                } else {
                    Toggle("根据当前设备分辨率自动过滤低清图片（如 4K 屏最低 2K、2K 屏最低 1080P）", isOn: $enforceResolutionCheck)
                        .font(.system(size: 11))
                }
            }
            .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .glassCard(cornerRadius: 12)
    }

    private var smartFilterPreviewSummary: (text: String, effectiveCount: Int) {
        let excludedIds = Set(existingRule?.excludedWallpaperIds ?? [])
        let primaryScreen = coordinator.environment.screens.first
        let stats = RuleEngine.previewSmartFilterCandidates(
            smartFilter: smartFilter,
            excludedWallpaperIds: excludedIds,
            enforceAspectMatch: enforceAspectMatch,
            enforceResolutionCheck: enforceResolutionCheck,
            scalingMode: scalingMode,
            screen: primaryScreen,
            allWallpapers: coordinator.wallpapers,
            allowR18: coordinator.allowLocalR18InRotation,
            checkFileExistence: false
        )

        if (isScreenAdaptiveAspect || isScreenAdaptiveResolution), let screen = primaryScreen {
            var adaptiveParts: [String] = []
            if isScreenAdaptiveAspect {
                adaptiveParts.append(screen.aspectCategory.ruleStyleLabel)
            }
            if isScreenAdaptiveResolution {
                let minTier = screen.minimumAdaptiveWallpaperTier
                if minTier > .sd {
                    adaptiveParts.append("\(screen.resolutionTier.rawValue) 屏最低 \(minTier.rawValue)")
                }
            }

            if !adaptiveParts.isEmpty {
                let adaptiveSummary = adaptiveParts.joined(separator: " · ")
                let distinctScreenProfiles = Set(coordinator.environment.screens.map {
                    "\(isScreenAdaptiveAspect ? $0.aspectCategory.rawValue : "*")_\(isScreenAdaptiveResolution ? $0.minimumAdaptiveWallpaperTier.rawValue : "*")"
                })
                if distinctScreenProfiles.count > 1 && multiScreenMode == .independentMatch {
                    return (
                        "实时预览：多屏自适应已开启，动态池共 \(stats.baseMatchedCount) 张可用壁纸（主屏「\(adaptiveSummary)」匹配 \(stats.effectiveScreenMatchedCount) 张）",
                        stats.effectiveScreenMatchedCount
                    )
                }
                if stats.baseMatchedCount != stats.effectiveScreenMatchedCount {
                    return (
                        "实时预览：按当前屏幕自适应（\(adaptiveSummary)）共匹配 \(stats.effectiveScreenMatchedCount) 张壁纸（未按屏幕过滤前共 \(stats.baseMatchedCount) 张）",
                        stats.effectiveScreenMatchedCount
                    )
                }
                return (
                    "实时预览：按当前屏幕自适应（\(adaptiveSummary)）共匹配 \(stats.effectiveScreenMatchedCount) 张壁纸",
                    stats.effectiveScreenMatchedCount
                )
            }
        }

        return (
            "实时预览：当前图库共有 \(stats.effectiveScreenMatchedCount) 张壁纸符合此动态筛选池",
            stats.effectiveScreenMatchedCount
        )
    }

    // MARK: - 加载与保存逻辑

    private func loadExistingValues() {
        guard let rule = existingRule else {
            name = "自定义场景规则"
            selectedAlbumId = coordinator.albums.first?.id
            selectedWallpaperId = coordinator.wallpapers.first?.id
            return
        }

        name = rule.name
        let cond = rule.conditions
        if let tw = cond.timeWindow {
            enableTimeWindow = true
            startHour = tw.startMinuteOfDay / 60
            startMinute = tw.startMinuteOfDay % 60
            endHour = tw.endMinuteOfDay / 60
            endMinute = tw.endMinuteOfDay % 60
        }
        if let app = cond.appearanceMode {
            enableAppearance = true
            appearanceMode = app
        }
        selectedTopologies = cond.displayTopologies
        selectedWeekdays = cond.allowedWeekdays
        specificMonthDay = cond.specificMonthDay ?? ""
        targetAppsInput = cond.targetApps.joined(separator: ", ")
        appMatchMode = cond.appMatchMode
        selectedWeathers = cond.weatherConditions
        if let pm = cond.powerMode {
            enablePowerMode = true
            powerMode = pm
        }

        targetType = rule.targetType
        smartFilter = rule.smartFilter
        selectedAlbumId = rule.targetAlbumId
        selectedWallpaperId = rule.targetWallpaperId
        rotationMinutes = rule.rotationIntervalMinutes
        shuffleOrder = rule.shuffleOrder
        multiScreenMode = rule.multiScreenMode
        targetScreenName = rule.targetScreenName ?? ""
        scalingMode = rule.scalingMode
        enforceAspectMatch = rule.enforceAspectMatch
        enforceResolutionCheck = rule.enforceResolutionCheck
    }

    private func saveRule() {
        let parsedApps = targetAppsInput
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        let cond = RuleConditionSet(
            timeWindow: enableTimeWindow ? TimeWindowCondition(startHour: startHour, startMinute: startMinute, endHour: endHour, endMinute: endMinute) : nil,
            appearanceMode: enableAppearance ? appearanceMode : nil,
            displayTopologies: selectedTopologies,
            allowedWeekdays: selectedWeekdays,
            specificMonthDay: specificMonthDay.trimmingCharacters(in: .whitespaces).isEmpty ? nil : specificMonthDay.trimmingCharacters(in: .whitespaces),
            targetApps: parsedApps,
            appMatchMode: appMatchMode,
            weatherConditions: selectedWeathers,
            powerMode: enablePowerMode ? powerMode : nil
        )

        if let rule = existingRule {
            rule.name = name.trimmingCharacters(in: .whitespaces)
            rule.conditions = cond
            rule.targetType = targetType
            rule.smartFilter = smartFilter
            rule.targetAlbumId = selectedAlbumId
            rule.targetWallpaperId = selectedWallpaperId
            rule.rotationIntervalMinutes = rotationMinutes
            rule.shuffleOrder = shuffleOrder
            rule.multiScreenMode = multiScreenMode
            rule.targetScreenName = targetScreenName.isEmpty ? nil : targetScreenName
            rule.scalingMode = scalingMode
            rule.enforceAspectMatch = enforceAspectMatch
            rule.enforceResolutionCheck = enforceResolutionCheck
            coordinator.addOrUpdateRule(rule, isNew: false)
        } else {
            let nextPriority = (coordinator.rules.map(\.priority).max() ?? -10) + 10
            let newRule = ScheduleRuleItem(
                name: name.trimmingCharacters(in: .whitespaces),
                priority: nextPriority,
                conditions: cond,
                targetType: targetType,
                smartFilter: smartFilter,
                targetAlbumId: selectedAlbumId,
                targetWallpaperId: selectedWallpaperId,
                rotationIntervalMinutes: rotationMinutes,
                shuffleOrder: shuffleOrder,
                multiScreenMode: multiScreenMode,
                targetScreenName: targetScreenName.isEmpty ? nil : targetScreenName,
                scalingMode: scalingMode,
                enforceAspectMatch: enforceAspectMatch,
                enforceResolutionCheck: enforceResolutionCheck
            )
            coordinator.addOrUpdateRule(newRule, isNew: true)
        }
        dismiss()
    }
}
