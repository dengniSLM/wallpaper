import SwiftUI

// MARK: - 自动化条件规则管理中心（实时环境仪表盘 + 优先级规则列表 + 默认兜底池）

public struct RulesManagerView: View {
    @Bindable var coordinator: AppCoordinator
    @State private var editingRule: ScheduleRuleItem? = nil
    @State private var isCreatingNewRule: Bool = false

    public init(coordinator: AppCoordinator) {
        self.coordinator = coordinator
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                headerBar
                if coordinator.rotationSourceMode != .smartRules {
                    directRotationOverrideNotice
                }
                liveEnvironmentDashboard
                priorityRulesListSection
                fallbackPoolSection
            }
            .padding(22)
        }
        .sheet(isPresented: $isCreatingNewRule) {
            RuleEditorSheet(
                coordinator: coordinator,
                existingRule: nil
            )
        }
        .sheet(item: $editingRule) { rule in
            RuleEditorSheet(
                coordinator: coordinator,
                existingRule: rule
            )
        }
    }

    // MARK: - 1. 顶部标题与快捷新建操作栏

    private var headerBar: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 10) {
                    Text("智能条件调度引擎")
                        .font(.system(size: 20, weight: .bold))

                    HStack(spacing: 6) {
                        PulseDotView(color: coordinator.isEnginePaused ? .orange : .green)
                        Text(coordinator.isEnginePaused ? "已暂停自动切换" : "实时感知运行中")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(coordinator.isEnginePaused ? .orange : .green)
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3.5)
                    .background(Capsule().fill((coordinator.isEnginePaused ? Color.orange : Color.green).opacity(0.13)))
                }

                Text("规则按从上到下的优先级顺序评估，命中第一条满足全部条件的规则即生效；临时条件结束后自动无缝回退。")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Toggle("自动轮播", isOn: $coordinator.isAutoRotationEnabled)
                .toggleStyle(.switch)
                .controlSize(.small)
                .padding(.trailing, 8)

            // 一键添加预设规则模板菜单
            Menu {
                ForEach(Array(RuleEngine.builtInRuleTemplates().enumerated()), id: \.offset) { _, tpl in
                    Button {
                        let nextPriority = (coordinator.rules.map(\.priority).max() ?? -10) + 10
                        let newRule = tpl.builder(nextPriority)
                        coordinator.addOrUpdateRule(newRule, isNew: true)
                    } label: {
                        Label("\(tpl.title) — \(tpl.subtitle)", systemImage: tpl.icon)
                    }
                }
            } label: {
                Label("从场景模板添加", systemImage: "sparkles")
            }
            .fixedSize()

            Button {
                isCreatingNewRule = true
            } label: {
                Label("新建自定义规则", systemImage: "plus")
            }
            .buttonStyle(.borderedProminent)
        }
    }

    private var directRotationOverrideNotice: some View {
        HStack(spacing: 12) {
            Image(systemName: coordinator.rotationSourceMode.iconName)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Color.accentColor)
                .frame(width: 34, height: 34)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Color.accentColor.opacity(0.14))
                )

            VStack(alignment: .leading, spacing: 2) {
                Text("当前正使用「\(coordinator.activeRotationSourceTitle)」直连轮播模式")
                    .font(.system(size: 13, weight: .semibold))
                Text("自动更换间隔：每 \(AppCoordinator.formatRotationInterval(coordinator.directRotationMinutes)) · 如需恢复按时间/深浅色/专注应用自动切换，可一键切回智能条件规则。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button("切回智能条件规则调度") {
                coordinator.selectRotationSourceMode(.smartRules)
            }
            .controlSize(.small)
            .buttonStyle(.borderedProminent)
        }
        .padding(13)
        .glassCard(cornerRadius: 12, isHighlighted: true)
    }

    // MARK: - 2. 实时系统多维环境感知仪表盘

    private var liveEnvironmentDashboard: some View {
        let env = coordinator.environment
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("当前系统实时环境快照", systemImage: "sensor.tag.radiowaves.forward.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.secondary)

                Spacer()

                // 天气位置快捷联动与模拟测试菜单（方便无需等下雨直接测试天气规则，或一键开启自动定位）
                Menu {
                    Button {
                        coordinator.contextMonitor.simulatedWeatherOverride = nil
                    } label: {
                        Label("使用真实实时天气", systemImage: coordinator.contextMonitor.simulatedWeatherOverride == nil ? "checkmark" : "cloud.sun.fill")
                    }
                    Button {
                        Task {
                            let ok = await coordinator.contextMonitor.fetchLiveWeather(force: true)
                            if ok {
                                coordinator.showToast("已刷新「\(coordinator.environment.weatherLocationName)」实时天气")
                            }
                        }
                    } label: {
                        Label("立即刷新实时天气", systemImage: "arrow.clockwise")
                    }
                    Button {
                        coordinator.contextMonitor.requestLocationPermissionAndRefresh()
                        coordinator.showToast("已切换为自动定位模式")
                    } label: {
                        Label("自动定位当前所在城市", systemImage: "location.fill")
                    }
                    Button {
                        coordinator.openSettings(tab: .services)
                    } label: {
                        Label("天气与地理位置设置...", systemImage: "gearshape")
                    }
                    Divider()
                    ForEach(WeatherConditionType.allCases) { w in
                        Button {
                            coordinator.contextMonitor.simulatedWeatherOverride = w
                        } label: {
                            Label("模拟测试：\(w.displayName)", systemImage: w.iconName)
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: coordinator.contextMonitor.simulatedWeatherOverride == nil ? "cloud.sun.fill" : "wand.and.rays")
                        Text(coordinator.contextMonitor.simulatedWeatherOverride == nil ? "实时天气与模拟" : "模拟天气中 (点击恢复)")
                    }
                    .font(.system(size: 11))
                }
                .controlSize(.small)
                .fixedSize()

                Button {
                    coordinator.refreshRulesEnvironmentState()
                } label: {
                    Label("刷新环境", systemImage: "arrow.clockwise")
                        .font(.system(size: 11, weight: .medium))
                }
                .controlSize(.small)
                .disabled(coordinator.isRefreshingLibraryView)
                .help("立即刷新时间、屏幕、前台应用与实时天气传感器状态并重评命中规则，不强制切换当前壁纸 (⌘R)")

                Button {
                    coordinator.contextMonitor.forceRefresh()
                    coordinator.evaluateAndApplyRules(reason: "手动重新评估并应用规则", forceSwitch: true)
                } label: {
                    Label("立即重算并切换", systemImage: "bolt.horizontal.fill")
                        .font(.system(size: 11, weight: .medium))
                }
                .controlSize(.small)
            }

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 155), spacing: 10)], spacing: 10) {
                envMetricTile(
                    icon: "clock.fill",
                    color: .blue,
                    title: "当前时间与日期",
                    value: Self.formatClockAndWeekday(env.timestamp)
                )
                envMetricTile(
                    icon: env.appearance == .dark ? "moon.stars.fill" : "sun.max.fill",
                    color: env.appearance == .dark ? .indigo : .orange,
                    title: "系统外观模式",
                    value: env.appearance.displayName
                )
                let primaryScreenTierLabel = env.screens.first.map { " · \($0.resolutionTier.rawValue)" } ?? ""
                envMetricTile(
                    icon: "display.2",
                    color: .cyan,
                    title: "显示器拓扑 (\(env.screens.count)屏)",
                    value: (env.activeTopologies.map(\.displayName).sorted().first ?? "内置屏幕") + primaryScreenTierLabel
                )
                envMetricTile(
                    icon: "app.badge.checkmark.fill",
                    color: .purple,
                    title: "前台工作焦点",
                    value: env.frontmostAppName.isEmpty ? "桌面 / Finder" : env.frontmostAppName
                )
                envMetricTile(
                    icon: env.weather.liveIconName(isDaytime: env.isDaytime),
                    color: .teal,
                    title: "天气 (\(env.weatherLocationName))",
                    value: env.temperatureCelsius.map { String(format: "%@ · %.0f°C", env.weather.displayName, $0) } ?? env.weather.displayName
                )
                envMetricTile(
                    icon: env.powerMode == .battery ? "battery.75percent" : "bolt.fill",
                    color: env.powerMode == .battery ? .yellow : .green,
                    title: "供电状态",
                    value: env.batteryPercentage.map { "\(env.powerMode.displayName) (\($0)%)" } ?? env.powerMode.displayName
                )
            }
        }
        .padding(14)
        .glassCard(cornerRadius: 14)
    }

    // MARK: - 3. 优先级规则排序列表

    private var priorityRulesListSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("优先级规则路由表（自上而下匹配）")
                    .font(.system(size: 14, weight: .semibold))
                Spacer()
                if let lockDesc = coordinator.lockStatusDescription {
                    HStack(spacing: 6) {
                        Image(systemName: "lock.fill")
                        Text(lockDesc)
                        Button("解锁") {
                            coordinator.unlockWallpaper()
                        }
                        .buttonStyle(.link)
                    }
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.orange)
                }
            }

            if coordinator.rules.isEmpty {
                VStack(spacing: 10) {
                    Text("尚未配置条件规则，当前全天由下方「默认兜底壁纸池」驱动")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(24)
                .glassCard(cornerRadius: 12)
            } else {
                ForEach(Array(coordinator.rules.enumerated()), id: \.element.id) { index, rule in
                    let isWinning = (coordinator.rotationSourceMode == .smartRules && coordinator.activeRuleId == rule.id)
                    ruleRowCard(rule: rule, index: index, totalCount: coordinator.rules.count, isWinning: isWinning)
                }
            }
        }
    }

    private func ruleRowCard(rule: ScheduleRuleItem, index: Int, totalCount: Int, isWinning: Bool) -> some View {
        let matchedPoolCount = RuleEngine.candidateWallpapers(
            for: rule,
            screen: coordinator.environment.screens.first,
            allWallpapers: coordinator.wallpapers,
            albums: coordinator.albums,
            fallbackFollowAppearance: coordinator.fallbackFollowAppearance,
            fallbackEnforceResolution: coordinator.enforceAdaptiveResolutionInRotation,
            currentAppearance: coordinator.environment.appearance,
            allowR18: coordinator.allowLocalR18InRotation,
            checkFileExistence: false
        ).count

        return HStack(alignment: .center, spacing: 14) {
            // 优先级排序控制列
            VStack(spacing: 4) {
                Button {
                    coordinator.moveRule(rule, direction: -1)
                } label: {
                    Image(systemName: "chevron.up")
                        .font(.system(size: 10, weight: .bold))
                }
                .buttonStyle(.plain)
                .disabled(index == 0)
                .opacity(index == 0 ? 0.25 : 0.8)

                Text("P\(index + 1)")
                    .font(.system(size: 11, weight: .bold, design: .rounded))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(
                        Capsule()
                            .fill(isWinning ? Color.accentColor : Color.primary.opacity(0.08))
                    )
                    .foregroundStyle(isWinning ? .white : .secondary)

                Button {
                    coordinator.moveRule(rule, direction: 1)
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .bold))
                }
                .buttonStyle(.plain)
                .disabled(index == totalCount - 1)
                .opacity(index == totalCount - 1 ? 0.25 : 0.8)
            }

            // 规则主体信息
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text(rule.name)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(rule.isEnabled ? .primary : .secondary)

                    if isWinning {
                        HStack(spacing: 5) {
                            PulseDotView(color: .green)
                            Text("当前命中生效中")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(.green)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2.5)
                        .background(Capsule().fill(Color.green.opacity(0.14)))
                    } else if !rule.isEnabled {
                        Text("已停用")
                            .font(.system(size: 10, weight: .medium))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color.primary.opacity(0.07)))
                            .foregroundStyle(.secondary)
                    }
                }

                // 触发条件胶囊流
                FlowTagLayout(spacing: 6) {
                    ForEach(Array(rule.conditions.conditionBadges.enumerated()), id: \.offset) { _, badge in
                        HStack(spacing: 4) {
                            Image(systemName: badge.icon)
                                .font(.system(size: 10))
                            Text(badge.text)
                                .font(.system(size: 11, weight: .medium))
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .background(Capsule().fill(Color.accentColor.opacity(0.11)))
                        .foregroundStyle(Color.accentColor)
                    }
                }

                // 目标壁纸池与轮换摘要（自适应防超宽挤压）
                HStack(spacing: 8) {
                    Label(targetSummaryText(for: rule), systemImage: "photo.stack")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    Text("•").foregroundStyle(.tertiary)

                    Text(matchedPoolCount > 0 ? "匹配 \(matchedPoolCount) 张" : "⚠️ 匹配 0 张")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(matchedPoolCount > 0 ? Color.secondary : Color.orange)
                        .fixedSize()

                    Text("•").foregroundStyle(.tertiary)

                    Text(rule.rotationIntervalMinutes > 0 ? "每 \(rule.rotationIntervalMinutes) 分钟" : "单次触发")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize()

                    Text("•").foregroundStyle(.tertiary)

                    Text(rule.scalingMode.shortName)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }
            }

            Spacer()

            // 右侧操作按钮组
            HStack(spacing: 10) {
                Button {
                    editingRule = rule
                } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 13))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("编辑规则条件与壁纸池")

                Button(role: .destructive) {
                    coordinator.deleteRule(rule)
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 12))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("删除此规则")

                Toggle("", isOn: Binding(
                    get: { rule.isEnabled },
                    set: { newVal in
                        rule.isEnabled = newVal
                        coordinator.addOrUpdateRule(rule, isNew: false)
                    }
                ))
                .toggleStyle(.switch)
                .labelsHidden()
                .controlSize(.small)
            }
        }
        .padding(14)
        .glassCard(cornerRadius: 14, isHighlighted: isWinning)
        .opacity(rule.isEnabled ? 1.0 : 0.68)
    }

    // MARK: - 4. 默认兜底壁纸池卡片

    private var fallbackPoolSection: some View {
        let isFallbackWinning = (coordinator.rotationSourceMode == .smartRules && coordinator.activeRuleId == nil)
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                HStack(spacing: 8) {
                    Image(systemName: "shield.lefthalf.filled")
                        .foregroundStyle(Color.accentColor)
                    Text("默认兜底壁纸池（Fallback）")
                        .font(.system(size: 14, weight: .semibold))
                    if isFallbackWinning {
                        HStack(spacing: 5) {
                            PulseDotView(color: .green)
                            Text("当前兜底生效中")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(.green)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2.5)
                        .background(Capsule().fill(Color.green.opacity(0.14)))
                    }
                }
                Spacer()
                Text("当上方所有优先级规则均未命中时自动接管")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }

            Divider().opacity(0.5)

            HStack(spacing: 18) {
                Toggle("自动优先匹配当前系统深浅色壁纸", isOn: $coordinator.fallbackFollowAppearance)
                    .font(.system(size: 12))

                Toggle("按设备分辨率过滤低清图", isOn: $coordinator.enforceAdaptiveResolutionInRotation)
                    .font(.system(size: 12))
                    .help("自动根据每块显示器真实分辨率过滤低清壁纸（5K+ 屏最低 4K、4K 屏最低 2K、2K/1080P 屏最低 1080P）")

                HStack(spacing: 6) {
                    Text("轮换间隔:")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    Picker("", selection: $coordinator.fallbackRotationMinutes) {
                        Text("不定时轮换").tag(0)
                        Text("5 分钟").tag(5)
                        Text("15 分钟").tag(15)
                        Text("30 分钟").tag(30)
                        Text("45 分钟").tag(45)
                        Text("1 小时").tag(60)
                        Text("2 小时").tag(120)
                    }
                    .labelsHidden()
                    .frame(width: 105)
                    .controlSize(.small)
                }

                HStack(spacing: 6) {
                    Text("显示方式:")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    Picker("", selection: $coordinator.fallbackScalingMode) {
                        ForEach(WallpaperScalingMode.allCases) { mode in
                            Text(mode.shortName).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 125)
                    .controlSize(.small)
                }

                Spacer()
            }
        }
        .padding(14)
        .glassCard(cornerRadius: 14, isHighlighted: isFallbackWinning)
    }

    private func targetSummaryText(for rule: ScheduleRuleItem) -> String {
        switch rule.targetType {
        case .smartFilter:
            let baseSummary = rule.smartFilter.summaryDescription
            let adaptiveAspect = rule.smartFilter.aspectCategories.isEmpty && rule.enforceAspectMatch
            let adaptiveRes = rule.smartFilter.minimumResolution == nil && rule.enforceResolutionCheck
            if adaptiveAspect && adaptiveRes {
                return "智能池：\(baseSummary) · 屏幕比例/清晰度自适应"
            } else if adaptiveAspect {
                return "智能池：\(baseSummary) · 屏幕比例自适应"
            } else if adaptiveRes {
                return "智能池：\(baseSummary) · 屏幕清晰度自适应"
            }
            return "智能池：\(baseSummary)"
        case .album:
            let name = coordinator.albums.first(where: { $0.id == rule.targetAlbumId })?.name ?? "未指定相册"
            return "固定相册：\(name)"
        case .singleWallpaper:
            let title = coordinator.wallpapers.first(where: { $0.id == rule.targetWallpaperId })?.title ?? "未指定单图"
            return "单张壁纸：\(title)"
        }
    }

    private func envMetricTile(icon: String, color: Color, title: String, value: String) -> some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(color.opacity(0.15))
                    .frame(width: 32, height: 32)
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(color)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                Text(value)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(9)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(0.035))
        )
    }

    private static func formatClockAndWeekday(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "HH:mm · EEE"
        return formatter.string(from: date)
    }
}
