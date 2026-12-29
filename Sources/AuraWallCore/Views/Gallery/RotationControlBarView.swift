import SwiftUI
import AppKit

// MARK: - 主窗口顶部常驻「壁纸自动轮播控制舱」与弹出式快捷控制面板

public struct ToolbarRotationCapsuleView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Bindable var coordinator: AppCoordinator
    @State private var isShowingPopover: Bool = false
    @State private var isHoveringToggle: Bool = false
    @State private var isHoveringConfig: Bool = false
    @State private var isHoveringNext: Bool = false
    @State private var refreshSpinDegrees: Double = 0

    public init(coordinator: AppCoordinator) {
        self.coordinator = coordinator
    }

    public var body: some View {
        HStack(spacing: 0) {
            if coordinator.isWallpaperLocked {
                lockedStatusButton
            } else if coordinator.isEnginePaused {
                pausedQuickStartGroup
            } else {
                activeRunningGroup
            }

            Divider()
                .frame(height: 13)
                .opacity(0.45)

            // 右侧常驻高频单击「换一张」按钮（点击时仅双箭头图标做一次克制顺滑的 180° 阻尼旋转）
            Button {
                refreshSpinDegrees += 180
                coordinator.switchNextWallpaper(reason: "工具栏手动切换下一张")
            } label: {
                HStack(spacing: 4.5) {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.system(size: 11, weight: .medium))
                        .rotationEffect(.degrees(refreshSpinDegrees))
                        .animation(.spring(response: 0.42, dampingFraction: 0.86), value: refreshSpinDegrees)
                    Text("换一张")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .foregroundStyle(.primary.opacity(0.86))
                .padding(.horizontal, 9)
                .frame(height: 24)
                .background(
                    Capsule()
                        .fill(isHoveringNext ? Color.primary.opacity(0.07) : Color.clear)
                )
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 3)
            .frame(height: 30)
            .onHover { isHoveringNext = $0 }
            .animation(.easeOut(duration: 0.14), value: isHoveringNext)
            .help("立即在当前轮播图库中切换下一张桌面壁纸")
        }
        .background(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .fill(AuraWallSurfaceColors.elevatedCardBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .strokeBorder(
                    coordinator.isWallpaperLocked
                    ? Color.orange.opacity(colorScheme == .dark ? 0.42 : 0.32)
                    : Color.primary.opacity(colorScheme == .dark ? 0.145 : 0.11),
                    lineWidth: 1
                )
        )
        .fixedSize()
        .popover(isPresented: $isShowingPopover, arrowEdge: .bottom) {
            RotationControlPopoverView(
                coordinator: coordinator,
                onDismiss: { isShowingPopover = false }
            )
        }
    }

    // MARK: - 状态 A：未启用/已暂停 -> 醒目的「▶ 开启轮播」一键直启 + 间隔下拉

    private var pausedQuickStartGroup: some View {
        HStack(spacing: 0) {
            Button {
                coordinator.enableAutoRotationImmediately(applyNextNow: true)
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "play.fill")
                        .font(.system(size: 9, weight: .bold))
                    Text("开启轮播")
                        .font(.system(size: 11.5, weight: .semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .frame(height: 24)
                .background(
                    Capsule()
                        .fill(Color.accentColor.opacity(isHoveringToggle ? 0.88 : 1.0))
                )
            }
            .buttonStyle(.plain)
            .padding(.leading, 3)
            .padding(.trailing, 2)
            .frame(height: 30)
            .onHover { isHoveringToggle = $0 }
            .animation(.easeOut(duration: 0.14), value: isHoveringToggle)
            .help("一键开启桌面壁纸自动轮播并立即应用")

            Button {
                isShowingPopover.toggle()
            } label: {
                HStack(spacing: 3) {
                    Text(AppCoordinator.formatRotationInterval(
                        max(5, coordinator.effectiveRotationMinutes),
                        compact: true
                    ))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 7)
                .frame(height: 24)
                .background(
                    Capsule()
                        .fill(isHoveringConfig ? Color.primary.opacity(0.07) : Color.clear)
                )
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .padding(.trailing, 2)
            .frame(height: 30)
            .onHover { isHoveringConfig = $0 }
            .animation(.easeOut(duration: 0.14), value: isHoveringConfig)
            .help("选择轮播图库范围与时间间隔")
        }
    }

    // MARK: - 状态 B：自动轮播运行中 -> 静谧微光绿点 + 当前模式与间隔 + 轻盈暂停键

    private var activeRunningGroup: some View {
        HStack(spacing: 0) {
            Button {
                isShowingPopover.toggle()
            } label: {
                HStack(spacing: 6) {
                    PulseDotView(color: .green)
                    Text(coordinator.activeRotationToolbarSummary)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.primary.opacity(0.9))
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding(.leading, 9)
                .padding(.trailing, 7)
                .frame(height: 24)
                .background(
                    Capsule()
                        .fill(isHoveringConfig ? Color.primary.opacity(0.07) : Color.clear)
                )
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .padding(.leading, 3)
            .frame(height: 30)
            .onHover { isHoveringConfig = $0 }
            .animation(.easeOut(duration: 0.14), value: isHoveringConfig)
            .help("查看轮播倒计时、切换轮播图库范围或更改更换间隔")

            Button {
                coordinator.pauseAutoRotation()
            } label: {
                Image(systemName: "pause.fill")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(isHoveringToggle ? .primary : .secondary)
                    .frame(width: 24, height: 24)
                    .background(
                        Circle()
                            .fill(isHoveringToggle ? Color.primary.opacity(0.09) : Color.clear)
                    )
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .padding(.trailing, 3)
            .frame(height: 30)
            .onHover { isHoveringToggle = $0 }
            .animation(.easeOut(duration: 0.14), value: isHoveringToggle)
            .help("暂停自动轮播")
        }
    }

    // MARK: - 状态 C：当前壁纸临时锁定中

    private var lockedStatusButton: some View {
        Button {
            isShowingPopover.toggle()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "lock.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.orange)
                Text("已锁定壁纸")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.orange)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(.orange.opacity(0.8))
            }
            .padding(.horizontal, 10)
            .frame(height: 24)
            .background(
                Capsule()
                    .fill(isHoveringConfig ? Color.orange.opacity(0.09) : Color.clear)
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 3)
        .frame(height: 30)
        .onHover { isHoveringConfig = $0 }
        .animation(.easeOut(duration: 0.14), value: isHoveringConfig)
        .help("当前壁纸已锁定暂停自动更换，点击解除锁定或调整设置")
    }
}

// MARK: - 弹出式「壁纸自动轮播快捷控制台」面板

public struct RotationControlPopoverView: View {
    @Bindable var coordinator: AppCoordinator
    public var onDismiss: (() -> Void)?

    private let presetIntervals: [Int] = [5, 15, 30, 45, 60, 120]

    public init(coordinator: AppCoordinator, onDismiss: (() -> Void)? = nil) {
        self.coordinator = coordinator
        self.onDismiss = onDismiss
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            masterSwitchBanner
            Divider().opacity(0.55)
            sourceModeSelectorSection
            intervalGridSection
            perSpaceQuickToggleSection
            Divider().opacity(0.55)
            bottomQuickActionsRow
        }
        .padding(15)
        .frame(width: 344)
    }

    // MARK: - 1. 顶部自动轮播总开关与倒计时状态卡片

    private var masterSwitchBanner: some View {
        HStack(spacing: 10) {
            if let current = coordinator.primaryActiveWallpaper {
                Color.clear
                    .frame(width: 50, height: 34)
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
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
                    )
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color.accentColor.opacity(0.13))
                        .frame(width: 38, height: 34)
                    Image(systemName: "sparkles.rectangle.stack.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                }
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("自动轮播桌面壁纸")
                        .font(.system(size: 13.5, weight: .bold))
                    if !coordinator.isEnginePaused && !coordinator.isWallpaperLocked {
                        Circle()
                            .fill(Color.green)
                            .frame(width: 6, height: 6)
                    }
                }
                Text(statusSubtitleText)
                    .font(.system(size: 11))
                    .foregroundStyle(coordinator.isWallpaperLocked ? .orange : .secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            if coordinator.isWallpaperLocked {
                Button("解锁") {
                    coordinator.unlockWallpaper()
                }
                .controlSize(.small)
                .buttonStyle(.borderedProminent)
                .tint(.orange)
            } else {
                Toggle("自动轮播", isOn: $coordinator.isAutoRotationEnabled)
                    .toggleStyle(.switch)
                    .labelsHidden()
            }
        }
    }

    private var statusSubtitleText: String {
        if let lockDesc = coordinator.lockStatusDescription {
            return lockDesc
        }
        if coordinator.isEnginePaused {
            return "当前已暂停，打开右侧开关立即启动轮播"
        }
        if let nextDate = coordinator.nextRotationDate {
            let secs = max(0, Int(nextDate.timeIntervalSinceNow))
            let mins = max(1, Int(ceil(Double(secs) / 60.0)))
            return "距下次更换约 \(mins) 分钟 · 候选 \(coordinator.activeRotationCandidateCount) 张"
        }
        return "按条件触发更换 · 候选 \(coordinator.activeRotationCandidateCount) 张"
    }

    // MARK: - 2. 轮播图库来源选择（直连图库 vs 智能条件规则）

    private var sourceModeSelectorSection: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text("轮播图库来源")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if coordinator.rotationSourceMode == .smartRules {
                    Button {
                        coordinator.selectedSection = .rulesEngine
                        onDismiss?()
                    } label: {
                        HStack(spacing: 2) {
                            Text("编排规则")
                            Image(systemName: "chevron.right")
                                .font(.system(size: 9, weight: .bold))
                        }
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                    }
                    .buttonStyle(.plain)
                } else {
                    Text("匹配 \(coordinator.activeRotationCandidateCount) 张")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                }
            }

            VStack(spacing: 5) {
                sourceOptionRow(
                    mode: .allWallpapers,
                    title: "全部可用壁纸",
                    subtitle: "从全库 \(coordinator.wallpapers.filter { !$0.isGlobalBlocked }.count) 张壁纸中智能适配屏幕比例轮播",
                    iconColor: .blue
                )

                let favCount = coordinator.wallpapers.filter { $0.isFavorite && !$0.isGlobalBlocked }.count
                sourceOptionRow(
                    mode: .favoritesOnly,
                    title: "仅我的收藏",
                    subtitle: favCount > 0 ? "仅轮播已点亮红心的 \(favCount) 张精选壁纸" : "暂无收藏壁纸（请先在图库点亮 ❤️）",
                    iconColor: .pink
                )

                customGalleryPlaylistRow

                sourceOptionRow(
                    mode: .smartRules,
                    title: "智能条件规则自动调度",
                    subtitle: coordinator.activeRule.map { "当前命中：\($0.name)" } ?? "按日夜/深浅色/专注应用自动切换（当前默认池）",
                    iconColor: .orange
                )
            }
        }
    }

    @ViewBuilder
    private var customGalleryPlaylistRow: some View {
        let isSelected = (coordinator.rotationSourceMode == .customPlaylist)
        let currentPl = coordinator.buildPlaylistFromCurrentGallery()
        let savedPl = coordinator.customRotationPlaylist

        let isCurrentSpecificGallery: Bool = {
            guard let cur = currentPl else { return false }
            if cur.baseSource == .allWallpapers && cur.filter.isEmpty { return false }
            if cur.baseSource == .favorites && cur.filter.isEmpty { return false }
            return true
        }()

        let displayTitle: String = {
            if let saved = savedPl {
                return "指定列表：\(saved.title)"
            }
            if isCurrentSpecificGallery, let cur = currentPl {
                return "锁定当前列表：\(cur.title)"
            }
            return "指定分类 / 目录或筛选列表"
        }()

        let canUpdateToCurrent: Bool = {
            guard isCurrentSpecificGallery, let cur = currentPl else { return false }
            guard let saved = savedPl else { return false }
            return saved.baseSource != cur.baseSource || saved.filter != cur.filter
        }()

        HStack(spacing: 9) {
            Button {
                if savedPl != nil {
                    coordinator.selectRotationSourceMode(.customPlaylist)
                } else if coordinator.canRotateCurrentGallery {
                    coordinator.toggleOrStartRotatingCurrentGallery()
                } else {
                    coordinator.selectRotationSourceMode(.customPlaylist)
                }
            } label: {
                HStack(spacing: 9) {
                    Image(systemName: RotationSourceMode.customPlaylist.iconName)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(isSelected ? .white : .purple)
                        .frame(width: 24, height: 24)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(isSelected ? Color.accentColor : Color.purple.opacity(0.13))
                        )

                    VStack(alignment: .leading, spacing: 1.5) {
                        Text(displayTitle)
                            .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text("也可在任意画廊分类或筛选栏点击「轮播此列表」锁定")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 4)

                    if isSelected && !canUpdateToCurrent {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(Color.accentColor)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if canUpdateToCurrent, let cur = currentPl {
                Button("用当前列表") {
                    coordinator.customRotationPlaylist = cur
                    coordinator.selectRotationSourceMode(.customPlaylist)
                }
                .controlSize(.mini)
                .buttonStyle(.bordered)
                .help("将指定轮播池更新为当前正在浏览的「\(cur.title)」")
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6.5)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(isSelected ? Color.accentColor.opacity(0.11) : Color.primary.opacity(0.035))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(isSelected ? Color.accentColor.opacity(0.55) : Color.primary.opacity(0.06), lineWidth: 1)
        )
    }

    private func sourceOptionRow(
        mode: RotationSourceMode,
        title: String,
        subtitle: String,
        iconColor: Color
    ) -> some View {
        let isSelected = (coordinator.rotationSourceMode == mode)
        return Button {
            coordinator.selectRotationSourceMode(mode)
        } label: {
            HStack(spacing: 9) {
                Image(systemName: mode.iconName)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(isSelected ? .white : iconColor)
                    .frame(width: 24, height: 24)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(isSelected ? Color.accentColor : iconColor.opacity(0.13))
                    )

                VStack(alignment: .leading, spacing: 1.5) {
                    Text(title)
                        .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(subtitle)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(Color.accentColor)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6.5)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(isSelected ? Color.accentColor.opacity(0.11) : Color.primary.opacity(0.035))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(isSelected ? Color.accentColor.opacity(0.55) : Color.primary.opacity(0.06), lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - 3. 轮播时间间隔六档一键点选矩阵

    private var intervalGridSection: some View {
        let activeMins = coordinator.effectiveRotationMinutes
        return VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text("自动更换间隔")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if !presetIntervals.contains(activeMins) && activeMins > 0 {
                    Text("当前：每 \(AppCoordinator.formatRotationInterval(activeMins))")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                }
            }

            HStack(spacing: 5) {
                ForEach(presetIntervals, id: \.self) { mins in
                    let isCurrent = (activeMins == mins)
                    Button {
                        coordinator.updateActiveRotationInterval(minutes: mins)
                    } label: {
                        Text(AppCoordinator.formatRotationInterval(mins, compact: true))
                            .font(.system(size: 11, weight: isCurrent ? .bold : .medium))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 5.5)
                            .background(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(isCurrent ? Color.accentColor : Color.primary.opacity(0.05))
                            )
                            .foregroundStyle(isCurrent ? .white : .primary)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: - 3.5 同一屏幕多桌面空间独立壁纸快捷开关

    private var perSpaceQuickToggleSection: some View {
        let primaryCount = max(1, coordinator.primaryScreenSpaces.count)
        let hasMulti = coordinator.environment.hasMultipleSpacesOnAnyScreen
        return HStack(spacing: 8) {
            Image(systemName: "squares.leading.rectangle")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(coordinator.isIndependentSpaceWallpaperMode ? Color.accentColor : .secondary)

            VStack(alignment: .leading, spacing: 1.5) {
                Text("每个桌面空间独立壁纸")
                    .font(.system(size: 11.5, weight: .semibold))
                Text(
                    coordinator.isIndependentSpaceWallpaperMode
                    ? "主屏 \(primaryCount) 个桌面各自独立"
                    : "同一屏幕各桌面使用不同壁纸"
                )
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            if coordinator.isIndependentSpaceWallpaperMode && hasMulti {
                Button {
                    coordinator.switchNextWallpaperForCurrentSpaceOnly(reason: "轮播面板仅更换当前桌面壁纸")
                } label: {
                    Text("仅换当前")
                        .font(.system(size: 10.5, weight: .medium))
                }
                .controlSize(.mini)
                .help("仅更换当前激活桌面的壁纸，保留其他桌面不变")
            }

            Toggle(
                "多桌面独立壁纸",
                isOn: Binding(
                    get: { coordinator.isIndependentSpaceWallpaperMode },
                    set: { enabled in
                        coordinator.desktopSpaceMode = enabled ? .independentPerSpace : .unifiedAcrossSpaces
                    }
                )
            )
            .toggleStyle(.switch)
            .controlSize(.small)
            .labelsHidden()
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(coordinator.isIndependentSpaceWallpaperMode ? Color.accentColor.opacity(0.08) : Color.primary.opacity(0.035))
        )
    }

    // MARK: - 4. 底部抽图顺序、锁定与立即换图控制栏

    private var bottomQuickActionsRow: some View {
        HStack(spacing: 8) {
            if coordinator.rotationSourceMode != .smartRules {
                Button {
                    coordinator.directRotationShuffle.toggle()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: coordinator.directRotationShuffle ? "shuffle" : "arrow.right")
                            .font(.system(size: 10.5, weight: .semibold))
                        Text(coordinator.directRotationShuffle ? "随机轮播" : "顺序轮播")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(Color.primary.opacity(0.055))
                    )
                }
                .buttonStyle(.plain)
                .help("点击在随机不重复抽图与按最新入库顺序轮播之间切换")
            } else {
                HStack(spacing: 4) {
                    Image(systemName: coordinator.environment.appearance == .dark ? "moon.stars.fill" : "sun.max.fill")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                    Text("环境感知实时联动")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            if !coordinator.isWallpaperLocked {
                Menu {
                    Button("锁定 30 分钟") { coordinator.lockCurrentWallpaper(forMinutes: 30) }
                    Button("锁定 1 小时") { coordinator.lockCurrentWallpaper(forMinutes: 60) }
                    Button("锁定 4 小时") { coordinator.lockCurrentWallpaper(forMinutes: 240) }
                    Divider()
                    Button("持续锁定直到手动解锁") { coordinator.lockCurrentWallpaper(forMinutes: nil) }
                } label: {
                    Label("锁定", systemImage: "lock")
                        .font(.system(size: 11, weight: .medium))
                }
                .controlSize(.small)
                .fixedSize()
            }

            Button {
                coordinator.switchNextWallpaper(reason: "轮播面板手动切换下一张")
            } label: {
                Label("立即换一张", systemImage: "arrow.triangle.2.circlepath")
                    .font(.system(size: 11.5, weight: .semibold))
            }
            .controlSize(.small)
            .buttonStyle(.borderedProminent)
        }
    }
}

// MARK: - 主窗口顶部工具栏「界面外观主题切换胶囊」（跟随系统 / 浅色外观 / 深色外观）

public struct ToolbarAppearanceCapsuleView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Bindable var coordinator: AppCoordinator
    @State private var isHovering: Bool = false
    @State private var anchorHolder = AppearanceMenuAnchorHolder()

    public init(coordinator: AppCoordinator) {
        self.coordinator = coordinator
    }

    public var body: some View {
        let isDark = (colorScheme == .dark)
        Button {
            anchorHolder.presentMenu(currentMode: coordinator.appAppearanceMode) { selected in
                withAnimation(AuraWallAnimation.pillMicro) {
                    coordinator.appAppearanceMode = selected
                }
            }
        } label: {
            HStack(spacing: 5.5) {
                Image(systemName: coordinator.appAppearanceMode.iconName)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary.opacity(0.88))

                Image(systemName: "chevron.down")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(AuraWallSurfaceColors.elevatedCardBackground)
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color.primary.opacity(isHovering ? (isDark ? 0.08 : 0.05) : 0.0))
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(
                        Color.primary.opacity(isDark ? 0.145 : 0.11),
                        lineWidth: 1
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .fixedSize()
        .background(
            AppearanceMenuAnchorRepresentable(holder: anchorHolder)
                .allowsHitTesting(false)
        )
        .onHover { isHovering = $0 }
        .animation(.easeOut(duration: 0.14), value: isHovering)
        .help("切换界面外观主题（当前：\(coordinator.appAppearanceMode.displayName)）")
    }
}

@MainActor
private final class AppearanceMenuAnchorHolder {
    weak var anchorView: NSView?
    private var activeTarget: AppearanceMenuActionTarget?

    func presentMenu(
        currentMode: AppAppearanceMode,
        onSelect: @escaping @MainActor (AppAppearanceMode) -> Void
    ) {
        guard let view = anchorView else { return }
        let target = AppearanceMenuActionTarget(onSelect: onSelect)
        self.activeTarget = target

        let menu = NSMenu(title: "界面外观")
        menu.showsStateColumn = false
        menu.autoenablesItems = false
        menu.appearance = view.effectiveAppearance

        let symbolConfig = NSImage.SymbolConfiguration(pointSize: 12.5, weight: .medium)
        for mode in AppAppearanceMode.allCases {
            let item = NSMenuItem(
                title: mode.displayName,
                action: #selector(AppearanceMenuActionTarget.selectMode(_:)),
                keyEquivalent: ""
            )
            item.target = target
            item.representedObject = mode.rawValue
            item.isEnabled = true
            item.image = NSImage(
                systemSymbolName: mode.iconName,
                accessibilityDescription: mode.displayName
            )?.withSymbolConfiguration(symbolConfig)

            let font = NSFont.systemFont(
                ofSize: 13,
                weight: mode == currentMode ? .semibold : .regular
            )
            item.attributedTitle = NSAttributedString(
                string: mode.displayName,
                attributes: [.font: font]
            )
            menu.addItem(item)
        }

        let origin = NSPoint(x: 0, y: view.bounds.height + 5)
        menu.popUp(positioning: nil, at: origin, in: view)
    }
}

@MainActor
private final class AppearanceMenuActionTarget: NSObject {
    let onSelect: @MainActor (AppAppearanceMode) -> Void

    init(onSelect: @escaping @MainActor (AppAppearanceMode) -> Void) {
        self.onSelect = onSelect
    }

    @objc func selectMode(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let mode = AppAppearanceMode(rawValue: raw) else { return }
        onSelect(mode)
    }
}

private struct AppearanceMenuAnchorRepresentable: NSViewRepresentable {
    let holder: AppearanceMenuAnchorHolder

    func makeNSView(context: Context) -> AppearanceMenuAnchorNSView {
        let view = AppearanceMenuAnchorNSView()
        holder.anchorView = view
        return view
    }

    func updateNSView(_ nsView: AppearanceMenuAnchorNSView, context: Context) {
        holder.anchorView = nsView
    }
}

private final class AppearanceMenuAnchorNSView: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
