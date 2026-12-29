import Foundation

// MARK: - 壁纸内聚标签条目

/// 单条壁纸标签（携带标签名与生成来源）
public struct WallpaperTagEntry: Codable, Hashable, Identifiable, Sendable {
    public var name: String
    public var source: TagSourceType

    public var id: String { "\(source.rawValue):\(name)" }

    public init(name: String, source: TagSourceType) {
        self.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        self.source = source
    }
}

// MARK: - 全局壁纸自动轮播来源模式与动态播放列表快照

/// 全局自动轮播图库来源模式（融合「直觉一键指定列表轮播」与「高阶智能条件规则调度」）
public enum RotationSourceMode: String, Codable, CaseIterable, Identifiable, Sendable {
    /// 智能条件规则自动调度（按时间段、深浅色外观、显示器、应用焦点与天气匹配优先级规则，未命中回退默认兜底池）
    case smartRules = "smartRules"
    /// 全部可用壁纸直连轮播（忽略条件规则，直接从全库可用壁纸中按屏幕比例匹配轮播）
    case allWallpapers = "allWallpapers"
    /// 仅我的收藏直连轮播（仅轮播点亮红心的收藏壁纸）
    case favoritesOnly = "favoritesOnly"
    /// 指定画廊列表 / 筛选条件直连轮播（在任意分类、相册、监听目录或筛选结果下一键锁定该列表轮播）
    case customPlaylist = "customPlaylist"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .smartRules: return "智能条件规则调度"
        case .allWallpapers: return "全部可用壁纸"
        case .favoritesOnly: return "仅我的收藏"
        case .customPlaylist: return "指定图库列表"
        }
    }

    public var shortName: String {
        switch self {
        case .smartRules: return "智能规则"
        case .allWallpapers: return "全部壁纸"
        case .favoritesOnly: return "我的收藏"
        case .customPlaylist: return "指定列表"
        }
    }

    public var iconName: String {
        switch self {
        case .smartRules: return "bolt.badge.clock.fill"
        case .allWallpapers: return "photo.on.rectangle.angled"
        case .favoritesOnly: return "heart.fill"
        case .customPlaylist: return "play.square.stack.fill"
        }
    }
}

/// 动态活水画廊轮播列表快照（当用户点击「轮播此列表」时保存所选分类/目录与筛选条件，新增匹配图片自动纳入）
public struct CustomRotationPlaylist: Codable, Equatable, Sendable {
    public enum BaseSource: Codable, Equatable, Sendable {
        case allWallpapers
        case favorites
        case recentWeb
        case style(WallpaperStyleCategory)
        case album(UUID)
        case folder(UUID)
        case folderSubgroup(UUID, String)
    }

    public var title: String
    public var baseSource: BaseSource
    public var filter: SmartFilterCriteria

    public init(
        title: String,
        baseSource: BaseSource,
        filter: SmartFilterCriteria = SmartFilterCriteria()
    ) {
        self.title = title
        self.baseSource = baseSource
        self.filter = filter
    }
}

// MARK: - 动态智能筛选池条件

/// 动态壁纸筛选条件（既可用于主界面画廊过滤，也可直接绑定到自动化规则）
public struct SmartFilterCriteria: Codable, Equatable, Sendable {
    public var colorCategories: Set<StandardColorCategory>
    public var brightnessLevels: Set<BrightnessLevel>
    public var warmthLevels: Set<WarmthLevel>
    public var styleCategories: Set<WallpaperStyleCategory>
    public var aspectCategories: Set<AspectCategory>
    public var minimumResolution: ResolutionTier?
    public var onlyFavorites: Bool
    public var onlyR18: Bool
    public var requiredTags: [String]
    public var sourcePlatforms: Set<WallpaperSourcePlatform>
    public var searchKeyword: String

    private enum CodingKeys: String, CodingKey {
        case colorCategories
        case brightnessLevels
        case warmthLevels
        case styleCategories
        case aspectCategories
        case minimumResolution
        case onlyFavorites
        case onlyR18
        case requiredTags
        case sourcePlatforms
        case searchKeyword
    }

    public init(
        colorCategories: Set<StandardColorCategory> = [],
        brightnessLevels: Set<BrightnessLevel> = [],
        warmthLevels: Set<WarmthLevel> = [],
        styleCategories: Set<WallpaperStyleCategory> = [],
        aspectCategories: Set<AspectCategory> = [],
        minimumResolution: ResolutionTier? = nil,
        onlyFavorites: Bool = false,
        onlyR18: Bool = false,
        requiredTags: [String] = [],
        sourcePlatforms: Set<WallpaperSourcePlatform> = [],
        searchKeyword: String = ""
    ) {
        self.colorCategories = colorCategories
        self.brightnessLevels = brightnessLevels
        self.warmthLevels = warmthLevels
        self.styleCategories = styleCategories
        self.aspectCategories = aspectCategories
        self.minimumResolution = minimumResolution
        self.onlyFavorites = onlyFavorites
        self.onlyR18 = onlyR18
        self.requiredTags = requiredTags
        self.sourcePlatforms = sourcePlatforms
        self.searchKeyword = searchKeyword
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.colorCategories = try container.decodeIfPresent(Set<StandardColorCategory>.self, forKey: .colorCategories) ?? []
        self.brightnessLevels = try container.decodeIfPresent(Set<BrightnessLevel>.self, forKey: .brightnessLevels) ?? []
        self.warmthLevels = try container.decodeIfPresent(Set<WarmthLevel>.self, forKey: .warmthLevels) ?? []
        self.styleCategories = try container.decodeIfPresent(Set<WallpaperStyleCategory>.self, forKey: .styleCategories) ?? []
        self.aspectCategories = try container.decodeIfPresent(Set<AspectCategory>.self, forKey: .aspectCategories) ?? []
        self.minimumResolution = try container.decodeIfPresent(ResolutionTier.self, forKey: .minimumResolution)
        self.onlyFavorites = try container.decodeIfPresent(Bool.self, forKey: .onlyFavorites) ?? false
        self.onlyR18 = try container.decodeIfPresent(Bool.self, forKey: .onlyR18) ?? false
        self.requiredTags = try container.decodeIfPresent([String].self, forKey: .requiredTags) ?? []
        self.sourcePlatforms = try container.decodeIfPresent(Set<WallpaperSourcePlatform>.self, forKey: .sourcePlatforms) ?? []
        self.searchKeyword = try container.decodeIfPresent(String.self, forKey: .searchKeyword) ?? ""
    }

    /// 是否没有任何过滤约束
    public var isEmpty: Bool {
        colorCategories.isEmpty &&
        brightnessLevels.isEmpty &&
        warmthLevels.isEmpty &&
        styleCategories.isEmpty &&
        aspectCategories.isEmpty &&
        minimumResolution == nil &&
        !onlyFavorites &&
        !onlyR18 &&
        requiredTags.isEmpty &&
        sourcePlatforms.isEmpty &&
        searchKeyword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// 生成来源筛选条件的精炼人类可读标签（未启用来源过滤时返回 nil）
    public var sourceFilterSummaryLabel: String? {
        guard !sourcePlatforms.isEmpty else { return nil }
        if sourcePlatforms == [.local] {
            return "未关联出处"
        }
        if sourcePlatforms == WallpaperSourcePlatform.allWebPlatforms {
            return "已关联出处"
        }
        let orderedTitles = WallpaperSourcePlatform.allCases
            .filter { sourcePlatforms.contains($0) }
            .map(\.filterPillTitle)
        if orderedTitles.count <= 2 {
            return orderedTitles.joined(separator: "/")
        }
        return "\(orderedTitles.prefix(2).joined(separator: "·"))等\(orderedTitles.count)源"
    }

    /// 生成人类可读的简短筛选摘要
    public var summaryDescription: String {
        var parts: [String] = []
        if onlyFavorites { parts.append("仅收藏") }
        if onlyR18 { parts.append("仅 R-18") }
        if let sourceLabel = sourceFilterSummaryLabel {
            parts.append(sourceLabel)
        }
        if !brightnessLevels.isEmpty {
            parts.append(brightnessLevels.map(\.displayName).sorted().joined(separator: "/"))
        }
        if !warmthLevels.isEmpty {
            parts.append(warmthLevels.map(\.displayName).sorted().joined(separator: "/"))
        }
        if !colorCategories.isEmpty {
            let names = colorCategories.map(\.displayName).sorted()
            parts.append(names.count <= 3 ? names.joined(separator: "·") : "\(names.prefix(2).joined(separator: "·"))等\(names.count)色")
        }
        if !styleCategories.isEmpty {
            parts.append(styleCategories.map(\.rawValue).sorted().joined(separator: "/"))
        }
        if !aspectCategories.isEmpty {
            let orderedLabels = AspectCategory.allCases
                .filter { aspectCategories.contains($0) }
                .map(\.shortLabel)
            parts.append(orderedLabels.joined(separator: "/"))
        }
        if let minRes = minimumResolution {
            parts.append("≥\(minRes.rawValue)")
        }
        if !requiredTags.isEmpty {
            parts.append("#" + requiredTags.joined(separator: " #"))
        }
        let trimmedKeyword = searchKeyword.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedKeyword.isEmpty {
            parts.append("「\(trimmedKeyword)」")
        }
        return parts.isEmpty ? "全部可用壁纸" : parts.joined(separator: " + ")
    }
}

// MARK: - 模块化规则触发条件集

/// 时间段区间（以一天内的分钟数 0...1439 表示，支持跨午夜区间如 22:00 - 07:00）
public struct TimeWindowCondition: Codable, Equatable, Sendable {
    public var startMinuteOfDay: Int // 例如 20:00 = 1200
    public var endMinuteOfDay: Int   // 例如 07:00 = 420

    public init(startHour: Int, startMinute: Int = 0, endHour: Int, endMinute: Int = 0) {
        self.startMinuteOfDay = max(0, min(1439, startHour * 60 + startMinute))
        self.endMinuteOfDay = max(0, min(1439, endHour * 60 + endMinute))
    }

    public init(startMinuteOfDay: Int, endMinuteOfDay: Int) {
        self.startMinuteOfDay = max(0, min(1439, startMinuteOfDay))
        self.endMinuteOfDay = max(0, min(1439, endMinuteOfDay))
    }

    /// 判断给定时间（或分钟数）是否落在该时间窗口内
    public func matches(minuteOfDay: Int) -> Bool {
        if startMinuteOfDay == endMinuteOfDay {
            return true
        } else if startMinuteOfDay < endMinuteOfDay {
            // 同一天内区间，例如 08:00 (480) ~ 18:00 (1080)
            return minuteOfDay >= startMinuteOfDay && minuteOfDay < endMinuteOfDay
        } else {
            // 跨午夜区间，例如 21:00 (1260) ~ 次日 07:00 (420)
            return minuteOfDay >= startMinuteOfDay || minuteOfDay < endMinuteOfDay
        }
    }

    public func matches(date: Date, calendar: Calendar = .current) -> Bool {
        let comps = calendar.dateComponents([.hour, .minute], from: date)
        let minute = (comps.hour ?? 0) * 60 + (comps.minute ?? 0)
        return matches(minuteOfDay: minute)
    }

    public var formattedRange: String {
        String(
            format: "%02d:%02d - %02d:%02d",
            startMinuteOfDay / 60, startMinuteOfDay % 60,
            endMinuteOfDay / 60, endMinuteOfDay % 60
        )
    }
}

/// 应用焦点或运行状态联动模式
public enum AppTriggerMatchMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case frontmostActive = "frontmostActive" // 目标应用处于前台激活（带防抖）
    case runningInBackground = "running"     // 目标应用正在运行即生效

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .frontmostActive: return "处于前台专注使用"
        case .runningInBackground: return "正在运行期间"
        }
    }
}

/// 单条调度规则的完整触发条件集合（所有已启用的维度采用 AND 交集判定）
public struct RuleConditionSet: Codable, Equatable, Sendable {
    /// 1. 时间段限制（nil 表示全天任意时间）
    public var timeWindow: TimeWindowCondition?

    /// 2. 系统深浅色外观限制（nil 表示不限深浅色）
    public var appearanceMode: SystemAppearanceMode?

    /// 3. 显示器连接拓扑限制（空集合表示不限显示器状态）
    public var displayTopologies: Set<DisplayTopologyMode>

    /// 4. 星期限制（1=周日, 2=周一 ... 7=周六；空集合表示每天生效）
    public var allowedWeekdays: Set<Int>

    /// 5. 特定月-日纪念日/节假日限制（格式 "MM-dd"，如 "12-25"；nil 或空表示不限特定日期）
    public var specificMonthDay: String?

    /// 6. 前台或运行中应用联动（匹配应用名称或 Bundle ID 关键词，如 ["Xcode", "Cursor", "Terminal"]）
    public var targetApps: [String]
    public var appMatchMode: AppTriggerMatchMode

    /// 7. 实时天气状态限制（空集合表示不限天气）
    public var weatherConditions: Set<WeatherConditionType>

    /// 8. 电源供电模式限制（nil 表示不限电源）
    public var powerMode: PowerSourceMode?

    public init(
        timeWindow: TimeWindowCondition? = nil,
        appearanceMode: SystemAppearanceMode? = nil,
        displayTopologies: Set<DisplayTopologyMode> = [],
        allowedWeekdays: Set<Int> = [],
        specificMonthDay: String? = nil,
        targetApps: [String] = [],
        appMatchMode: AppTriggerMatchMode = .frontmostActive,
        weatherConditions: Set<WeatherConditionType> = [],
        powerMode: PowerSourceMode? = nil
    ) {
        self.timeWindow = timeWindow
        self.appearanceMode = appearanceMode
        self.displayTopologies = displayTopologies
        self.allowedWeekdays = allowedWeekdays
        self.specificMonthDay = specificMonthDay
        self.targetApps = targetApps
        self.appMatchMode = appMatchMode
        self.weatherConditions = weatherConditions
        self.powerMode = powerMode
    }

    /// 是否未设置任何条件（无条件恒真规则）
    public var isUnconditional: Bool {
        timeWindow == nil &&
        appearanceMode == nil &&
        displayTopologies.isEmpty &&
        allowedWeekdays.isEmpty &&
        (specificMonthDay == nil || specificMonthDay?.isEmpty == true) &&
        targetApps.isEmpty &&
        weatherConditions.isEmpty &&
        powerMode == nil
    }

    /// 生成条件徽章列表供 UI 卡片直观展示
    public var conditionBadges: [(icon: String, text: String)] {
        var badges: [(String, String)] = []
        if let tw = timeWindow {
            badges.append(("clock.fill", tw.formattedRange))
        }
        if let appMode = appearanceMode {
            badges.append((appMode == .dark ? "moon.fill" : "sun.max.fill", appMode.displayName))
        }
        if !displayTopologies.isEmpty {
            badges.append(("display.2", displayTopologies.map(\.displayName).sorted().joined(separator: "/")))
        }
        if let md = specificMonthDay, !md.isEmpty {
            badges.append(("calendar.badge.exclamationmark", "日期 \(md)"))
        } else if !allowedWeekdays.isEmpty {
            badges.append(("calendar", Self.formatWeekdays(allowedWeekdays)))
        }
        if !targetApps.isEmpty {
            badges.append(("app.badge.checkmark.fill", "\(appMatchMode == .frontmostActive ? "前台" : "运行"): \(targetApps.joined(separator: ", "))"))
        }
        if !weatherConditions.isEmpty {
            let firstIcon = weatherConditions.first?.iconName ?? "cloud.sun.fill"
            badges.append((firstIcon, weatherConditions.map(\.displayName).sorted().joined(separator: "/")))
        }
        if let pm = powerMode {
            badges.append((pm == .battery ? "battery.75percent" : "bolt.fill", pm.displayName))
        }
        if badges.isEmpty {
            badges.append(("checkmark.seal.fill", "全天候无条件生效"))
        }
        return badges
    }

    public static func formatWeekdays(_ days: Set<Int>) -> String {
        if days == [2, 3, 4, 5, 6] { return "工作日" }
        if days == [1, 7] { return "周末" }
        if days.count == 7 { return "每天" }
        let map: [Int: String] = [2: "一", 3: "二", 4: "三", 5: "四", 6: "五", 7: "六", 1: "日"]
        let ordered = [2, 3, 4, 5, 6, 7, 1].filter { days.contains($0) }.compactMap { map[$0] }
        return "周" + ordered.joined(separator: "/")
    }
}

// MARK: - 规则目标壁纸源类型

public enum RuleTargetType: String, Codable, CaseIterable, Identifiable, Sendable {
    case smartFilter = "smartFilter"   // 动态智能筛选池
    case album = "album"               // 绑定固定相册
    case singleWallpaper = "single"    // 指定单张壁纸

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .smartFilter: return "动态智能筛选池"
        case .album: return "手动固定相册"
        case .singleWallpaper: return "指定单张壁纸"
        }
    }
}

// MARK: - 实时系统环境快照

/// 某一时刻的单个显示器特征信息
public struct ConnectedScreenInfo: Equatable, Identifiable, Sendable {
    public let id: String             // 唯一屏幕标识
    public let localizedName: String  // 显示器名称，如 "Built-in Retina Display" / "LG UltraWide"
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let nativePixelWidth: Int  // 硬件物理面板原生像素宽（用于规避 macOS HiDPI 2x 超采样帧缓冲虚高）
    public let nativePixelHeight: Int // 硬件物理面板原生像素高
    public let isBuiltIn: Bool

    public var aspectRatio: Double {
        guard pixelHeight > 0 else { return 1.777 }
        return Double(pixelWidth) / Double(pixelHeight)
    }

    public var aspectCategory: AspectCategory {
        AspectCategory.classify(width: pixelWidth, height: pixelHeight)
    }

    /// 排除 macOS HiDPI 2x 超采样虚拟帧缓冲膨胀后的真实有效设备像素宽高：
    /// 例如 4K 物理屏开启「看起来像 2560×1440」产生 5120×2880 虚拟帧缓冲，或 2K 内置视网膜屏开启「更多空间」产生 3840+ 帧缓冲时，自动以物理面板真实像素封顶定级。
    public var effectiveDevicePixels: (width: Int, height: Int) {
        let frameMax = max(pixelWidth, pixelHeight)
        let nativeMax = max(nativePixelWidth, nativePixelHeight)
        if nativeMax > 0 && frameMax > nativeMax {
            let isPortraitFrame = pixelHeight > pixelWidth
            let longEdge = max(nativePixelWidth, nativePixelHeight)
            let shortEdge = min(nativePixelWidth, nativePixelHeight)
            return isPortraitFrame ? (shortEdge, longEdge) : (longEdge, shortEdge)
        }
        return (pixelWidth, pixelHeight)
    }

    /// 当前显示器的真实清晰度档位（SD / 1080P / 2K / 4K / 5K+）
    public var resolutionTier: ResolutionTier {
        let px = effectiveDevicePixels
        return ResolutionTier.classify(width: px.width, height: px.height)
    }

    /// 当前显示器在轮播壁纸时自适应要求的最低图片清晰度档位（4K 屏 -> 2K，2K 屏 -> 1080P，5K+ 屏 -> 4K）
    public var minimumAdaptiveWallpaperTier: ResolutionTier {
        resolutionTier.minimumAdaptiveWallpaperTier
    }

    public init(
        id: String,
        localizedName: String,
        pixelWidth: Int,
        pixelHeight: Int,
        nativePixelWidth: Int? = nil,
        nativePixelHeight: Int? = nil,
        isBuiltIn: Bool
    ) {
        self.id = id
        self.localizedName = localizedName
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.nativePixelWidth = nativePixelWidth ?? pixelWidth
        self.nativePixelHeight = nativePixelHeight ?? pixelHeight
        self.isBuiltIn = isBuiltIn
    }
}

/// 单个 macOS 桌面空间（Space）结构化快照
public struct DesktopSpaceInfo: Codable, Equatable, Hashable, Identifiable, Sendable {
    public let spaceNumber: UInt64   // WindowServer ManagedSpaceID（如 1, 3, 4）
    public let spaceUUID: String     // 系统空间持久化 UUID（默认首桌面可能为空字符串）
    public let ordinalIndex: Int     // 在所属显示器常规桌面中的 1-based 序号（1 -> 桌面 1）
    public let isActive: Bool        // 是否为所属显示器当前激活的桌面空间
    public let isFullScreenApp: Bool // 是否为全屏应用独立空间

    public var id: String {
        "\(spaceNumber)_\(stableSlotKey)"
    }

    /// 跨重启与进程生命周期稳定的空间槽位标识（优先取系统非空 UUID，首桌面回退序号标识）
    public var stableSlotKey: String {
        let trimmed = spaceUUID.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            return trimmed
        }
        return "primary_ordinal_\(ordinalIndex)"
    }

    /// 面向 UI 展示的中文桌面名称（如 "桌面 1"、"桌面 2"）
    public var displayTitle: String {
        isFullScreenApp ? "全屏空间" : "桌面 \(ordinalIndex)"
    }

    public init(
        spaceNumber: UInt64,
        spaceUUID: String = "",
        ordinalIndex: Int,
        isActive: Bool,
        isFullScreenApp: Bool = false
    ) {
        self.spaceNumber = spaceNumber
        self.spaceUUID = spaceUUID
        self.ordinalIndex = max(1, ordinalIndex)
        self.isActive = isActive
        self.isFullScreenApp = isFullScreenApp
    }
}

/// 当前系统的完整多维环境感知快照（供规则引擎纯函数裁决与 UI 仪表盘展示）
public struct EnvironmentSnapshot: Equatable, Sendable {
    public var timestamp: Date
    public var appearance: SystemAppearanceMode
    public var screens: [ConnectedScreenInfo]
    public var spacesByScreenId: [String: [DesktopSpaceInfo]]
    public var activeTopologies: Set<DisplayTopologyMode>
    public var frontmostAppName: String
    public var frontmostBundleId: String
    public var runningAppNames: Set<String>
    public var runningBundleIds: Set<String>
    public var weather: WeatherConditionType
    public var temperatureCelsius: Double?
    public var apparentTemperatureCelsius: Double?
    public var humidityPercent: Int?
    public var isDaytime: Bool?
    public var isAutoLocated: Bool
    public var weatherUpdatedAt: Date?
    public var weatherLocationName: String
    public var powerMode: PowerSourceMode
    public var batteryPercentage: Int?

    public init(
        timestamp: Date = Date(),
        appearance: SystemAppearanceMode = .dark,
        screens: [ConnectedScreenInfo] = [],
        spacesByScreenId: [String: [DesktopSpaceInfo]] = [:],
        activeTopologies: Set<DisplayTopologyMode> = [.builtInOnly],
        frontmostAppName: String = "",
        frontmostBundleId: String = "",
        runningAppNames: Set<String> = [],
        runningBundleIds: Set<String> = [],
        weather: WeatherConditionType = .clear,
        temperatureCelsius: Double? = nil,
        apparentTemperatureCelsius: Double? = nil,
        humidityPercent: Int? = nil,
        isDaytime: Bool? = nil,
        isAutoLocated: Bool = false,
        weatherUpdatedAt: Date? = nil,
        weatherLocationName: String = "本地",
        powerMode: PowerSourceMode = .acPower,
        batteryPercentage: Int? = nil
    ) {
        self.timestamp = timestamp
        self.appearance = appearance
        self.screens = screens
        self.spacesByScreenId = spacesByScreenId
        self.activeTopologies = activeTopologies
        self.frontmostAppName = frontmostAppName
        self.frontmostBundleId = frontmostBundleId
        self.runningAppNames = runningAppNames
        self.runningBundleIds = runningBundleIds
        self.weather = weather
        self.temperatureCelsius = temperatureCelsius
        self.apparentTemperatureCelsius = apparentTemperatureCelsius
        self.humidityPercent = humidityPercent
        self.isDaytime = isDaytime
        self.isAutoLocated = isAutoLocated
        self.weatherUpdatedAt = weatherUpdatedAt
        self.weatherLocationName = weatherLocationName
        self.powerMode = powerMode
        self.batteryPercentage = batteryPercentage
    }

    /// 获取指定显示器下的常规桌面空间列表（按桌面 1、桌面 2… 顺序排列）
    public func spaces(forScreenId screenId: String) -> [DesktopSpaceInfo] {
        spacesByScreenId[screenId]?.filter { !$0.isFullScreenApp } ?? []
    }

    /// 获取指定显示器当前激活的常规桌面空间（若正处于全屏应用空间则返回首个桌面作为关联兜底）
    public func activeSpace(forScreenId screenId: String) -> DesktopSpaceInfo? {
        let normalSpaces = spaces(forScreenId: screenId)
        return normalSpaces.first(where: \.isActive) ?? normalSpaces.first
    }

    /// 所有在线显示器包含的常规桌面空间总数
    public var totalDesktopSpaceCount: Int {
        screens.reduce(0) { acc, sc in
            acc + max(1, spaces(forScreenId: sc.id).count)
        }
    }

    /// 是否存在任一显示器拥有 2 个或以上的常规桌面空间
    public var hasMultipleSpacesOnAnyScreen: Bool {
        screens.contains { spaces(forScreenId: $0.id).count >= 2 }
    }
}

// MARK: - 网页原图采集通信协议模型

/// 浏览器插件或剪贴板解析提交的单次原图采集请求载荷
public struct WebCollectRequestPayload: Codable, Sendable {
    public var imageUrl: String
    public var pageUrl: String?
    public var referer: String?
    public var title: String?
    public var author: String?
    public var authorId: String?
    public var artworkId: String?
    public var platform: String?
    public var tags: [String]?
    public var imageBase64: String? // 可选：由浏览器端直接拉取的二进制 Base64 兜底

    public init(
        imageUrl: String,
        pageUrl: String? = nil,
        referer: String? = nil,
        title: String? = nil,
        author: String? = nil,
        authorId: String? = nil,
        artworkId: String? = nil,
        platform: String? = nil,
        tags: [String]? = nil,
        imageBase64: String? = nil
    ) {
        self.imageUrl = imageUrl
        self.pageUrl = pageUrl
        self.referer = referer
        self.title = title
        self.author = author
        self.authorId = authorId
        self.artworkId = artworkId
        self.platform = platform
        self.tags = tags
        self.imageBase64 = imageBase64
    }
}

/// 下载采集任务实时状态条目
public struct CollectDownloadTaskItem: Identifiable, Equatable, Sendable {
    public enum Status: String, Equatable, Sendable {
        case resolving = "解析原图地址..."
        case downloading = "正在下载原图..."
        case analyzing = "离线提色与识别..."
        case completed = "已入库"
        case duplicate = "图库已存在 (跳过)"
        case failed = "下载失败"
    }

    public let id: UUID
    public var title: String
    public var sourceUrl: String
    public var platform: WallpaperSourcePlatform
    public var status: Status
    public var errorMessage: String?
    public var createdAt: Date
    public var resultingWallpaperId: UUID?

    public init(
        id: UUID = UUID(),
        title: String,
        sourceUrl: String,
        platform: WallpaperSourcePlatform,
        status: Status = .resolving,
        errorMessage: String? = nil,
        createdAt: Date = Date(),
        resultingWallpaperId: UUID? = nil
    ) {
        self.id = id
        self.title = title
        self.sourceUrl = sourceUrl
        self.platform = platform
        self.status = status
        self.errorMessage = errorMessage
        self.createdAt = createdAt
        self.resultingWallpaperId = resultingWallpaperId
    }
}
