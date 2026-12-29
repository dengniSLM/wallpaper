import Foundation

// MARK: - 优先级规则冲突裁决与多屏幕智能选图引擎

public enum RuleEngine {

    /// 从所有规则中按优先级自顶向下评估，返回第一条完全命中的规则；若均未命中返回 nil（回退至默认兜底池）
    public static func evaluateWinningRule(
        rules: [ScheduleRuleItem],
        snapshot: EnvironmentSnapshot,
        calendar: Calendar = .current
    ) -> ScheduleRuleItem? {
        let sortedActiveRules = rules
            .filter(\.isEnabled)
            .sorted { lhs, rhs in
                if lhs.priority != rhs.priority {
                    return lhs.priority < rhs.priority
                }
                return lhs.createdAt < rhs.createdAt
            }

        for rule in sortedActiveRules {
            if matches(conditions: rule.conditions, snapshot: snapshot, calendar: calendar) {
                return rule
            }
        }
        return nil
    }

    /// 判定单套条件集是否在当前系统环境快照下全部满足（AND 语义）
    public static func matches(
        conditions: RuleConditionSet,
        snapshot: EnvironmentSnapshot,
        calendar: Calendar = .current
    ) -> Bool {
        // 1. 时间段区间
        if let tw = conditions.timeWindow {
            if !tw.matches(date: snapshot.timestamp, calendar: calendar) {
                return false
            }
        }

        // 2. 系统浅色 / 深色外观
        if let expectedAppearance = conditions.appearanceMode {
            if snapshot.appearance != expectedAppearance {
                return false
            }
        }

        // 3. 显示器连接拓扑（满足勾选的任意一种拓扑场景即通过）
        if !conditions.displayTopologies.isEmpty {
            if conditions.displayTopologies.isDisjoint(with: snapshot.activeTopologies) {
                return false
            }
        }

        // 4. 特定纪念日/日期（格式 "MM-dd"）
        if let specificMD = conditions.specificMonthDay?.trimmingCharacters(in: .whitespacesAndNewlines),
           !specificMD.isEmpty {
            let comps = calendar.dateComponents([.month, .day], from: snapshot.timestamp)
            let todayMD = String(format: "%02d-%02d", comps.month ?? 1, comps.day ?? 1)
            if todayMD != specificMD {
                return false
            }
        }

        // 5. 星期限制（1=周日 ... 7=周六）
        if !conditions.allowedWeekdays.isEmpty {
            let weekday = calendar.component(.weekday, from: snapshot.timestamp)
            if !conditions.allowedWeekdays.contains(weekday) {
                return false
            }
        }

        // 6. 前台应用或运行中应用联动
        let validTargets = conditions.targetApps
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
        if !validTargets.isEmpty {
            switch conditions.appMatchMode {
            case .frontmostActive:
                let activeName = snapshot.frontmostAppName.lowercased()
                let activeBundle = snapshot.frontmostBundleId.lowercased()
                let hit = validTargets.contains { target in
                    (!activeName.isEmpty && activeName.contains(target)) ||
                    (!activeBundle.isEmpty && activeBundle.contains(target))
                }
                if !hit { return false }

            case .runningInBackground:
                let lowerNames = snapshot.runningAppNames.map { $0.lowercased() }
                let lowerBundles = snapshot.runningBundleIds.map { $0.lowercased() }
                let hit = validTargets.contains { target in
                    lowerNames.contains(where: { $0.contains(target) }) ||
                    lowerBundles.contains(where: { $0.contains(target) })
                }
                if !hit { return false }
            }
        }

        // 7. 天气状态限制
        if !conditions.weatherConditions.isEmpty {
            if !conditions.weatherConditions.contains(snapshot.weather) {
                return false
            }
        }

        // 8. 电源状态限制
        if let expectedPower = conditions.powerMode {
            if snapshot.powerMode != expectedPower {
                return false
            }
        }

        return true
    }

    // MARK: - 候选壁纸池构建与多屏比例/分辨率智能过滤

    /// 获取某条规则（或默认兜底池 rule == nil）针对特定显示器的合格候选壁纸列表
    public static func candidateWallpapers(
        for rule: ScheduleRuleItem?,
        screen: ConnectedScreenInfo?,
        allWallpapers: [WallpaperItem],
        albums: [AlbumItem],
        fallbackFollowAppearance: Bool = true,
        fallbackEnforceResolution: Bool = true,
        currentAppearance: SystemAppearanceMode = .dark,
        allowR18: Bool = false,
        checkFileExistence: Bool = true
    ) -> [WallpaperItem] {
        let excludedIds = Set(rule?.excludedWallpaperIds ?? [])

        // 1. 过滤全局黑名单、规则级黑名单、默认禁入轮播的 R-18 壁纸、小尺寸社交头像以及已丢失的原文件
        let isExplicitSingleTarget = (rule?.targetType == .singleWallpaper)
        let available = allWallpapers.filter { item in
            guard !item.isGlobalBlocked else { return false }
            guard !excludedIds.contains(item.id) else { return false }
            if !allowR18 && item.isR18 {
                return false
            }
            if !isExplicitSingleTarget {
                // 自动壁纸轮换默认跳过小尺寸头像（如 "头像" 子目录或长边 < 1000px 的正方形小头像），防止糊满 4K 桌面
                let maxEdge = max(item.pixelWidth, item.pixelHeight)
                if maxEdge < 960 && item.aspectCategory == .square {
                    return false
                }
                if item.tags.contains(where: { $0.source == .folder && $0.name == "头像" }) {
                    return false
                }
            }
            if checkFileExistence {
                return WallpaperApplier.isLocalRegularImageFileAvailable(at: item.fileURL)
            }
            return true
        }

        guard !available.isEmpty else { return [] }

        // 2. 按规则目标源提取基础候选池
        var basePool: [WallpaperItem]
        var hasExplicitAspectIntent = false
        var hasExplicitResolutionIntent = false
        if let rule = rule {
            switch rule.targetType {
            case .singleWallpaper:
                if let targetId = rule.targetWallpaperId,
                   let found = available.first(where: { $0.id == targetId }) {
                    return [found]
                }
                basePool = available

            case .album:
                if let albumId = rule.targetAlbumId,
                   let album = albums.first(where: { $0.id == albumId }) {
                    let idSet = Set(album.wallpaperIds)
                    let albumItems = available.filter { idSet.contains($0.id) }
                    basePool = albumItems.isEmpty ? available : albumItems
                } else {
                    basePool = available
                }

            case .smartFilter:
                let filter = rule.smartFilter
                if !filter.aspectCategories.isEmpty {
                    hasExplicitAspectIntent = true
                }
                if filter.minimumResolution != nil {
                    hasExplicitResolutionIntent = true
                }
                let matched = available.filter { $0.matches(criteria: filter) }
                basePool = matched
            }
        } else {
            // 默认兜底壁纸池：若开启外观智能跟随，优先挑选契合当前深浅色的壁纸；若无匹配则回退全量可用图库
            if fallbackFollowAppearance {
                let preferred = available.filter { item in
                    switch currentAppearance {
                    case .dark: return item.brightnessLevel == .dark || item.brightnessLevel == .neutral
                    case .light: return item.brightnessLevel == .light || item.brightnessLevel == .neutral
                    }
                }
                basePool = preferred.isEmpty ? available : preferred
            } else {
                basePool = available
            }
        }

        guard !basePool.isEmpty, let screen = screen else {
            return basePool
        }

        // 3. 屏幕尺寸自适应优选（仅当未手动锁定具体画幅尺寸且开启屏幕比例匹配时生效，带同向比例优雅降级）
        let enforceAspect = rule?.enforceAspectMatch ?? true
        let scalingMode = rule?.scalingMode ?? .fill

        if !hasExplicitAspectIntent && enforceAspect {
            basePool = filterWallpapersAdaptiveToScreen(
                basePool,
                screen: screen,
                scalingMode: scalingMode
            )
        }

        // 4. 设备屏幕分辨率自适应阶梯过滤（5K+ 屏最低 4K、4K 屏最低 2K、2K/1080P 屏最低 1080P；若无满足则按档位逐级优雅降级）
        let enforceResolution = rule?.enforceResolutionCheck ?? fallbackEnforceResolution
        if !hasExplicitResolutionIntent && enforceResolution {
            basePool = filterWallpapersAdaptiveToScreenResolution(basePool, screen: screen)
        }

        return basePool
    }

    /// 根据目标显示器的真实分辨率档位执行自适应阶梯过滤（如 4K 屏最低要求 2K 图、2K 屏最低要求 1080P 图；若特定池内暂无达标图，则逐级退一档保住次高清子集，绝不一步滑落混入 SD 低清小图）
    public static func filterWallpapersAdaptiveToScreenResolution(
        _ pool: [WallpaperItem],
        screen: ConnectedScreenInfo
    ) -> [WallpaperItem] {
        guard !pool.isEmpty else { return [] }
        let requiredMinTier = screen.minimumAdaptiveWallpaperTier
        guard requiredMinTier > .sd else { return pool }

        let descendingFallbackTiers = ResolutionTier.allCases
            .filter { $0 <= requiredMinTier && $0 > .sd }
            .sorted(by: >)

        for tier in descendingFallbackTiers {
            let qualified = pool.filter { $0.resolutionTier >= tier }
            if !qualified.isEmpty {
                return qualified
            }
        }
        return pool
    }

    /// 根据目标显示器的真实画幅比例自适应优选候选壁纸（优先精准同画幅，无匹配时同方向近似画幅优雅降级，保底不空）
    public static func filterWallpapersAdaptiveToScreen(
        _ pool: [WallpaperItem],
        screen: ConnectedScreenInfo,
        scalingMode: WallpaperScalingMode = .fill
    ) -> [WallpaperItem] {
        guard !pool.isEmpty else { return [] }
        let screenCat = screen.aspectCategory

        // 1. 优先精准匹配与当前显示器画幅一致的壁纸（横屏对横屏、21:9 宽屏对宽屏、竖屏对竖屏、方屏对方屏）
        let exactMatches = pool.filter { $0.aspectCategory == screenCat }
        if !exactMatches.isEmpty {
            return exactMatches
        }

        // 2. 当前筛选池无精准同画幅壁纸时，按同方向相近比例优雅降级
        let compatibleFallback: [WallpaperItem]
        switch screenCat {
        case .standardLandscape:
            if scalingMode == .fitWithDominantColor {
                compatibleFallback = pool
            } else {
                compatibleFallback = pool.filter { $0.aspectCategory == .ultrawide }
            }
        case .ultrawide:
            if scalingMode == .fitWithDominantColor {
                compatibleFallback = pool.filter { $0.aspectCategory != .portrait }
            } else {
                compatibleFallback = pool.filter { $0.aspectCategory == .standardLandscape }
            }
        case .portrait:
            compatibleFallback = pool.filter { $0.aspectCategory == .square }
        case .square:
            compatibleFallback = pool
        }

        return compatibleFallback.isEmpty ? pool : compatibleFallback
    }

    /// 供规则编辑弹窗实时统计动态智能筛选池匹配数量（纯值计算，避免在 SwiftUI 渲染中临时实例化 SwiftData @Model）
    public static func previewSmartFilterCandidates(
        smartFilter: SmartFilterCriteria,
        excludedWallpaperIds: Set<UUID> = [],
        enforceAspectMatch: Bool = true,
        enforceResolutionCheck: Bool = true,
        scalingMode: WallpaperScalingMode = .fill,
        screen: ConnectedScreenInfo?,
        allWallpapers: [WallpaperItem],
        allowR18: Bool = false,
        checkFileExistence: Bool = false
    ) -> (baseMatchedCount: Int, effectiveScreenMatchedCount: Int) {
        let available = allWallpapers.filter { item in
            guard !item.isGlobalBlocked else { return false }
            guard !excludedWallpaperIds.contains(item.id) else { return false }
            if !allowR18 && item.isR18 {
                return false
            }
            let maxEdge = max(item.pixelWidth, item.pixelHeight)
            if maxEdge < 960 && item.aspectCategory == .square {
                return false
            }
            if item.tags.contains(where: { $0.source == .folder && $0.name == "头像" }) {
                return false
            }
            if checkFileExistence {
                return WallpaperApplier.isLocalRegularImageFileAvailable(at: item.fileURL)
            }
            return true
        }

        let basePool = available.filter { $0.matches(criteria: smartFilter) }
        guard !basePool.isEmpty, let screen = screen else {
            return (basePool.count, basePool.count)
        }

        var effectivePool = basePool
        if smartFilter.aspectCategories.isEmpty && enforceAspectMatch {
            effectivePool = filterWallpapersAdaptiveToScreen(
                effectivePool,
                screen: screen,
                scalingMode: scalingMode
            )
        }

        if smartFilter.minimumResolution == nil && enforceResolutionCheck {
            effectivePool = filterWallpapersAdaptiveToScreenResolution(
                effectivePool,
                screen: screen
            )
        }

        return (basePool.count, effectivePool.count)
    }

    /// 构建直连一键轮播模式（全部壁纸 / 仅收藏 / 指定画廊列表或筛选池）针对特定显示器的候选壁纸列表
    public static func candidateWallpapersForDirectRotation(
        mode: RotationSourceMode,
        customPlaylist: CustomRotationPlaylist?,
        screen: ConnectedScreenInfo?,
        allWallpapers: [WallpaperItem],
        albums: [AlbumItem],
        scalingMode: WallpaperScalingMode = .fill,
        followAppearance: Bool = false,
        enforceResolutionCheck: Bool = true,
        currentAppearance: SystemAppearanceMode = .dark,
        allowR18: Bool = false,
        checkFileExistence: Bool = true
    ) -> [WallpaperItem] {
        // 1. 过滤全局黑名单、默认禁入轮播的 R-18 壁纸、小尺寸社交头像与丢失原文件
        let available = allWallpapers.filter { item in
            guard !item.isGlobalBlocked else { return false }
            if !allowR18 && item.isR18 {
                return false
            }
            let maxEdge = max(item.pixelWidth, item.pixelHeight)
            if maxEdge < 960 && item.aspectCategory == .square {
                return false
            }
            if item.tags.contains(where: { $0.source == .folder && $0.name == "头像" }) {
                return false
            }
            if checkFileExistence {
                return WallpaperApplier.isLocalRegularImageFileAvailable(at: item.fileURL)
            }
            return true
        }

        guard !available.isEmpty else { return [] }

        // 2. 按直连轮播模式提取目标壁纸池
        var basePool: [WallpaperItem]
        var hasExplicitAspectIntent = false
        var hasExplicitResolutionIntent = false

        switch mode {
        case .smartRules:
            basePool = available

        case .allWallpapers:
            if followAppearance {
                let preferred = available.filter { item in
                    switch currentAppearance {
                    case .dark: return item.brightnessLevel == .dark || item.brightnessLevel == .neutral
                    case .light: return item.brightnessLevel == .light || item.brightnessLevel == .neutral
                    }
                }
                basePool = preferred.isEmpty ? available : preferred
            } else {
                basePool = available
            }

        case .favoritesOnly:
            basePool = available.filter(\.isFavorite)

        case .customPlaylist:
            guard let playlist = customPlaylist else {
                basePool = available
                break
            }
            switch playlist.baseSource {
            case .allWallpapers:
                basePool = available
            case .favorites:
                basePool = available.filter(\.isFavorite)
            case .recentWeb:
                basePool = available.filter { $0.sourcePlatform != .local }
            case .style(let styleCat):
                basePool = available.filter { $0.styleCategory == styleCat }
            case .album(let albumId):
                if let album = albums.first(where: { $0.id == albumId }) {
                    let idSet = Set(album.wallpaperIds)
                    basePool = available.filter { idSet.contains($0.id) }
                } else {
                    basePool = []
                }
            case .folder(let folderId):
                basePool = available.filter { $0.sourceFolderId == folderId }
            case .folderSubgroup(let folderId, let subName):
                let lower = subName.lowercased()
                if lower.contains("竖") || lower.contains("portrait") || lower.contains("21") || lower.contains("宽") {
                    hasExplicitAspectIntent = true
                }
                basePool = available.filter { wp in
                    wp.sourceFolderId == folderId &&
                    wp.tags.contains(where: { $0.source == .folder && $0.name == subName })
                }
            }

            if !playlist.filter.isEmpty {
                if !playlist.filter.aspectCategories.isEmpty {
                    hasExplicitAspectIntent = true
                }
                if playlist.filter.minimumResolution != nil {
                    hasExplicitResolutionIntent = true
                }
                basePool = basePool.filter { $0.matches(criteria: playlist.filter) }
            }
        }

        guard !basePool.isEmpty, let screen = screen else {
            return basePool
        }

        // 3. 若用户未显式锁定特定画幅比例（如专门点选竖版子目录或比例胶囊），自动按屏幕横竖比例优选，空则优雅保留原池
        if !hasExplicitAspectIntent {
            let screenCat = screen.aspectCategory
            let aspectFiltered = basePool.filter { item in
                switch screenCat {
                case .portrait:
                    return item.aspectCategory == .portrait || item.aspectCategory == .square
                case .ultrawide:
                    if scalingMode == .fitWithDominantColor {
                        return item.aspectCategory != .portrait
                    }
                    return item.aspectCategory == .ultrawide || item.aspectCategory == .standardLandscape
                case .standardLandscape:
                    if scalingMode == .fitWithDominantColor {
                        return true
                    }
                    return item.aspectCategory == .standardLandscape || item.aspectCategory == .ultrawide
                case .square:
                    return true
                }
            }
            if !aspectFiltered.isEmpty {
                basePool = aspectFiltered
            }
        }

        // 4. 若用户未显式锁定最低清晰度筛选胶囊，按当前连接显示器的真实分辨率执行自适应阶梯过滤（4K 屏最低 2K、2K 屏最低 1080P、5K+ 屏最低 4K）
        if !hasExplicitResolutionIntent && enforceResolutionCheck {
            basePool = filterWallpapersAdaptiveToScreenResolution(basePool, screen: screen)
        }

        return basePool
    }

    /// 从候选池中抽取下一张壁纸（支持随机不重复或按时间顺序轮换）
    public static func pickNextWallpaper(
        from candidates: [WallpaperItem],
        currentWallpaperId: UUID?,
        shuffle: Bool,
        sequentialCursor: inout Int
    ) -> WallpaperItem? {
        guard !candidates.isEmpty else { return nil }
        if candidates.count == 1 { return candidates[0] }

        if shuffle {
            let nonCurrent = candidates.filter { $0.id != currentWallpaperId }
            return (nonCurrent.isEmpty ? candidates : nonCurrent).randomElement()
        } else {
            let sorted = candidates.sorted { $0.createdAt > $1.createdAt }
            if let curId = currentWallpaperId,
               let curIdx = sorted.firstIndex(where: { $0.id == curId }) {
                let nextIdx = (curIdx + 1) % sorted.count
                sequentialCursor = nextIdx
                return sorted[nextIdx]
            } else {
                let nonNegativeCursor = sequentialCursor & Int.max
                let idx = nonNegativeCursor % sorted.count
                sequentialCursor = (idx + 1) % sorted.count
                return sorted[idx]
            }
        }
    }

    /// 预设常用自动化规则模板（供用户一键添加开箱即用）
    public static func builtInRuleTemplates() -> [(title: String, subtitle: String, icon: String, builder: (Int) -> ScheduleRuleItem)] {
        return [
            (
                title: "夜间深色护眼模式",
                subtitle: "20:00 至次日 07:00 或系统深色模式时，自动轮换暗色系壁纸",
                icon: "moon.stars.fill",
                builder: { priority in
                    ScheduleRuleItem(
                        name: "夜间深色护眼",
                        priority: priority,
                        conditions: RuleConditionSet(
                            timeWindow: TimeWindowCondition(startHour: 20, endHour: 7),
                            appearanceMode: .dark
                        ),
                        targetType: .smartFilter,
                        smartFilter: SmartFilterCriteria(brightnessLevels: [.dark]),
                        rotationIntervalMinutes: 30,
                        scalingMode: .fill
                    )
                }
            ),
            (
                title: "日间清爽亮色模式",
                subtitle: "07:00 至 19:00 且系统处于浅色外观时，自动轮换亮色/自然壁纸",
                icon: "sun.max.fill",
                builder: { priority in
                    ScheduleRuleItem(
                        name: "日间明亮清新",
                        priority: priority,
                        conditions: RuleConditionSet(
                            timeWindow: TimeWindowCondition(startHour: 7, endHour: 19),
                            appearanceMode: .light
                        ),
                        targetType: .smartFilter,
                        smartFilter: SmartFilterCriteria(brightnessLevels: [.light, .neutral]),
                        rotationIntervalMinutes: 45,
                        scalingMode: .fill
                    )
                }
            ),
            (
                title: "专注编码低干扰模式",
                subtitle: "前台使用 Xcode / Cursor / VS Code / Terminal 时切换暗调极简壁纸",
                icon: "chevron.left.forwardslash.chevron.right",
                builder: { priority in
                    ScheduleRuleItem(
                        name: "专注编码沉浸空间",
                        priority: priority,
                        conditions: RuleConditionSet(
                            targetApps: ["Xcode", "Cursor", "Code", "Terminal", "iTerm"],
                            appMatchMode: .frontmostActive
                        ),
                        targetType: .smartFilter,
                        smartFilter: SmartFilterCriteria(
                            brightnessLevels: [.dark],
                            styleCategories: [.minimalist, .nightSky]
                        ),
                        rotationIntervalMinutes: 0,
                        scalingMode: .fill
                    )
                }
            ),
            (
                title: "外接带鱼屏专属宽幅方案",
                subtitle: "检测到接入 21:9 超宽显示器时，优先匹配超宽带鱼屏高清壁纸",
                icon: "display.2",
                builder: { priority in
                    ScheduleRuleItem(
                        name: "超宽带鱼屏专属画廊",
                        priority: priority,
                        conditions: RuleConditionSet(
                            displayTopologies: [.ultrawideConnected]
                        ),
                        targetType: .smartFilter,
                        smartFilter: SmartFilterCriteria(
                            aspectCategories: [.ultrawide, .standardLandscape],
                            minimumResolution: .qhd
                        ),
                        rotationIntervalMinutes: 30,
                        multiScreenMode: .independentMatch,
                        scalingMode: .fill
                    )
                }
            ),
            (
                title: "雨天静谧氛围联动",
                subtitle: "当实时天气为下雨时，自动切换蓝/青/灰冷色调氛围壁纸",
                icon: "cloud.rain.fill",
                builder: { priority in
                    ScheduleRuleItem(
                        name: "雨天静谧冷调氛围",
                        priority: priority,
                        conditions: RuleConditionSet(
                            weatherConditions: [.rainy]
                        ),
                        targetType: .smartFilter,
                        smartFilter: SmartFilterCriteria(
                            colorCategories: [.blue, .cyan, .gray],
                            warmthLevels: [.cool, .neutral]
                        ),
                        rotationIntervalMinutes: 60,
                        scalingMode: .fill
                    )
                }
            )
        ]
    }
}
