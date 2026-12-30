import Foundation
import SwiftUI
import AppKit

// MARK: - 12 标准色系枚举

/// 12 标准色系，用于壁纸主色调归类与顶部色卡圆点极速筛选
public enum StandardColorCategory: String, Codable, CaseIterable, Identifiable, Sendable {
    case red = "red"
    case orange = "orange"
    case yellow = "yellow"
    case green = "green"
    case cyan = "cyan"
    case blue = "blue"
    case purple = "purple"
    case pink = "pink"
    case brown = "brown"
    case white = "white"
    case gray = "gray"
    case black = "black"

    public var id: String { rawValue }

    /// 中文显示名称
    public var displayName: String {
        switch self {
        case .red: return "红色"
        case .orange: return "橙色"
        case .yellow: return "黄色"
        case .green: return "绿色"
        case .cyan: return "青色"
        case .blue: return "蓝色"
        case .purple: return "紫色"
        case .pink: return "粉色"
        case .brown: return "棕色"
        case .white: return "白色"
        case .gray: return "灰色"
        case .black: return "黑色"
        }
    }

    /// UI 渲染标准色卡颜色
    public var swatchColor: Color {
        switch self {
        case .red: return Color(red: 0.94, green: 0.27, blue: 0.27)
        case .orange: return Color(red: 0.98, green: 0.55, blue: 0.16)
        case .yellow: return Color(red: 0.96, green: 0.80, blue: 0.18)
        case .green: return Color(red: 0.20, green: 0.78, blue: 0.45)
        case .cyan: return Color(red: 0.15, green: 0.78, blue: 0.85)
        case .blue: return Color(red: 0.23, green: 0.51, blue: 0.96)
        case .purple: return Color(red: 0.62, green: 0.35, blue: 0.95)
        case .pink: return Color(red: 0.95, green: 0.40, blue: 0.68)
        case .brown: return Color(red: 0.63, green: 0.42, blue: 0.25)
        case .white: return Color(red: 0.96, green: 0.96, blue: 0.97)
        case .gray: return Color(red: 0.56, green: 0.58, blue: 0.62)
        case .black: return Color(red: 0.12, green: 0.13, blue: 0.16)
        }
    }
}

// MARK: - 明暗度与冷暖调

/// 画面整体明暗分级（用于联动 macOS 浅色/深色外观）
public enum BrightnessLevel: String, Codable, CaseIterable, Identifiable, Sendable {
    case light = "light"
    case neutral = "neutral"
    case dark = "dark"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .light: return "亮色系"
        case .neutral: return "中性调"
        case .dark: return "暗色系"
        }
    }

    public var iconName: String {
        switch self {
        case .light: return "sun.max.fill"
        case .neutral: return "circle.lefthalf.filled"
        case .dark: return "moon.stars.fill"
        }
    }
}

/// 画面色彩冷暖倾向
public enum WarmthLevel: String, Codable, CaseIterable, Identifiable, Sendable {
    case warm = "warm"
    case neutral = "neutral"
    case cool = "cool"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .warm: return "暖色调"
        case .neutral: return "中性温"
        case .cool: return "冷色调"
        }
    }
}

// MARK: - 尺寸比例与清晰度等级

/// 壁纸长宽比例分类
public enum AspectCategory: String, Codable, CaseIterable, Identifiable, Sendable {
    case standardLandscape = "standardLandscape" // 16:9 / 16:10 / 3:2 / 4:3 标准横屏
    case ultrawide = "ultrawide"                 // 21:9 / 32:9 超宽带鱼屏
    case portrait = "portrait"                   // 9:16 / 2:3 / 3:4 竖屏
    case square = "square"                       // 1:1 近似方图

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .standardLandscape: return "标准横屏"
        case .ultrawide: return "超宽带鱼屏"
        case .portrait: return "竖屏构图"
        case .square: return "方形构图"
        }
    }

    public var shortLabel: String {
        switch self {
        case .standardLandscape: return "标准横屏"
        case .ultrawide: return "21:9 宽屏"
        case .portrait: return "竖屏"
        case .square: return "方图"
        }
    }

    /// 面向智能条件规则「尺寸」胶囊栏的精炼样式名称
    public var ruleStyleLabel: String {
        switch self {
        case .standardLandscape: return "横屏"
        case .ultrawide: return "宽屏"
        case .portrait: return "竖屏"
        case .square: return "方屏"
        }
    }

    /// 面向智能条件规则「尺寸」胶囊栏的悬停比例说明
    public var ruleStyleTooltip: String {
        switch self {
        case .standardLandscape: return "标准横屏壁纸（16:9 / 16:10 / 3:2 / 4:3）"
        case .ultrawide: return "超宽带鱼屏壁纸（21:9 / 32:9）"
        case .portrait: return "竖屏构图壁纸（9:16 / 2:3 / 3:4）"
        case .square: return "方形构图壁纸（1:1）"
        }
    }

    public var iconName: String {
        switch self {
        case .standardLandscape: return "rectangle"
        case .ultrawide: return "rectangle.ratio.16.to.9"
        case .portrait: return "rectangle.portrait"
        case .square: return "square"
        }
    }

    /// 根据像素宽高自动判定比例分类（≥ 2.02 涵盖 2218×1080、2560×1080、3440×1440 等全部 21:9 宽幅壁纸）
    public static func classify(width: Int, height: Int) -> AspectCategory {
        guard width > 0, height > 0 else { return .standardLandscape }
        let ratio = Double(width) / Double(height)
        if ratio >= 2.02 {
            return .ultrawide
        } else if ratio >= 1.18 {
            return .standardLandscape
        } else if ratio <= 0.85 {
            return .portrait
        } else {
            return .square
        }
    }
}

/// 分辨率清晰度分级
public enum ResolutionTier: String, Codable, CaseIterable, Identifiable, Comparable, Sendable {
    case sd = "SD"
    case fhd = "1080P"
    case qhd = "2K"
    case uhd4K = "4K"
    case uhd5K = "5K+"

    public var id: String { rawValue }

    /// 清晰度阶梯序数（用于跨档位比较与逐级优雅降级）
    public var rank: Int {
        switch self {
        case .sd: return 0
        case .fhd: return 1
        case .qhd: return 2
        case .uhd4K: return 3
        case .uhd5K: return 4
        }
    }

    public static func < (lhs: ResolutionTier, rhs: ResolutionTier) -> Bool {
        lhs.rank < rhs.rank
    }

    /// 供规则编辑器显式指定最低清晰度的可选档位列表
    public static let selectableMinimumTiers: [ResolutionTier] = [.fhd, .qhd, .uhd4K, .uhd5K]

    /// 面向智能条件规则「清晰度」胶囊栏的精炼名称
    public var ruleMinimumLabel: String {
        switch self {
        case .sd: return "不限"
        case .fhd, .qhd, .uhd4K, .uhd5K: return "≥ \(rawValue)"
        }
    }

    /// 面向智能条件规则「清晰度」胶囊栏的悬停说明
    public var ruleMinimumTooltip: String {
        switch self {
        case .sd: return "不限制最低分辨率"
        case .fhd: return "仅轮播 1080P 及以上清晰度壁纸（长边 ≥ 1800 或短边 ≥ 1000）"
        case .qhd: return "仅轮播 2K 及以上清晰度壁纸（长边 ≥ 2400 或短边 ≥ 1400）"
        case .uhd4K: return "仅轮播 4K 及以上超高清壁纸（长边 ≥ 3600 或短边 ≥ 2000）"
        case .uhd5K: return "仅轮播 5K+ 极致超高清壁纸（长边 ≥ 5000 或短边 ≥ 2800）"
        }
    }

    /// 根据当前设备显示器的分辨率档位，返回自动轮播所需的最低壁纸清晰度档位（向下兼容一档，保底 1080P，SD 屏保底 SD）：
    /// - 5K+ 设备屏幕 -> 最低要求 4K 壁纸
    /// - 4K  设备屏幕 -> 最低要求 2K 壁纸
    /// - 2K  设备屏幕 -> 最低要求 1080P 壁纸
    /// - 1080P 设备屏幕 -> 最低要求 1080P 壁纸
    /// - SD  设备屏幕 -> 最低要求 SD 壁纸
    public var minimumAdaptiveWallpaperTier: ResolutionTier {
        switch self {
        case .uhd5K: return .uhd4K
        case .uhd4K: return .qhd
        case .qhd: return .fhd
        case .fhd: return .fhd
        case .sd: return .sd
        }
    }

    public static func classify(width: Int, height: Int) -> ResolutionTier {
        let maxEdge = max(width, height)
        let minEdge = min(width, height)
        if maxEdge >= 5000 || minEdge >= 2800 {
            return .uhd5K
        } else if maxEdge >= 3600 || minEdge >= 2000 {
            return .uhd4K
        } else if maxEdge >= 2400 || minEdge >= 1400 {
            return .qhd
        } else if maxEdge >= 1800 || minEdge >= 1000 {
            return .fhd
        } else {
            return .sd
        }
    }
}

// MARK: - 预设题材样式分类（Vision 离线映射 + 用户筛选）

/// 核心壁纸题材样式预设
public enum WallpaperStyleCategory: String, Codable, CaseIterable, Identifiable, Sendable {
    case nature = "自然风景"
    case anime = "动漫插画"
    case architecture = "城市建筑"
    case nightSky = "星空夜景"
    case minimalist = "极简抽象"
    case portraitArt = "人物肖像"
    case floraFauna = "动物植物"
    case sciFi = "科幻赛博"
    case other = "其他创意"

    public var id: String { rawValue }

    public var iconName: String {
        switch self {
        case .nature: return "mountain.2.fill"
        case .anime: return "sparkles.tv.fill"
        case .architecture: return "building.2.fill"
        case .nightSky: return "moon.stars.fill"
        case .minimalist: return "circle.grid.2x2.fill"
        case .portraitArt: return "person.crop.square.fill"
        case .floraFauna: return "leaf.fill"
        case .sciFi: return "cpu.fill"
        case .other: return "photo.artframe"
        }
    }
}

// MARK: - 存储方式、来源平台与标签来源

/// 壁纸文件存储模式
public enum WallpaperStorageType: String, Codable, Sendable {
    case managed = "managed"     // 托管在应用专属图库目录
    case external = "external"   // 绑定外部监听文件夹原位引用

    public var displayName: String {
        switch self {
        case .managed: return "托管图库"
        case .external: return "外部目录引用"
        }
    }
}

/// 壁纸采集来源平台
public enum WallpaperSourcePlatform: String, Codable, CaseIterable, Identifiable, Sendable {
    case local = "local"
    case pixiv = "pixiv"
    case wallhaven = "wallhaven"
    case unsplash = "unsplash"
    case konachan = "konachan"
    case web = "web"

    public var id: String { rawValue }

    /// 所有已关联外部原站/网页出处的来源集合（排除纯本地未溯源项）
    public static let allWebPlatforms: Set<WallpaperSourcePlatform> = Set(
        Self.allCases.filter { $0 != .local }
    )

    public var displayName: String {
        switch self {
        case .local: return "本地导入"
        case .pixiv: return "Pixiv"
        case .wallhaven: return "Wallhaven"
        case .unsplash: return "Unsplash"
        case .konachan: return "Konachan"
        case .web: return "网页采集"
        }
    }

    /// 面向画廊「来源」筛选下拉菜单的温和清晰文案
    public var filterMenuTitle: String {
        switch self {
        case .local: return "本地（未关联出处）"
        case .pixiv, .wallhaven, .unsplash, .konachan, .web:
            return displayName
        }
    }

    /// 面向已激活筛选胶囊与规则摘要的精炼短文案
    public var filterPillTitle: String {
        switch self {
        case .local: return "未关联出处"
        case .pixiv, .wallhaven, .unsplash, .konachan, .web:
            return displayName
        }
    }

    /// 来源筛选菜单与胶囊配套 SF Symbol 图标
    public var iconName: String {
        switch self {
        case .local: return "folder"
        case .pixiv: return "paintbrush.pointed.fill"
        case .wallhaven: return "sparkles.rectangle.stack"
        case .unsplash: return "camera.fill"
        case .konachan: return "sparkles.tv.fill"
        case .web: return "globe"
        }
    }
}

/// 标签生成来源
public enum TagSourceType: String, Codable, Sendable {
    case character = "character" // 二次元动漫/游戏角色识别标签
    case copyright = "copyright" // 二次元游戏/动画/漫画原作 IP 识别标签
    case vision = "vision"       // 本地 AI 视觉引擎（Camie-v2 / WD-SwinV2 / macOS Vision）自动识别
    case web = "web"             // 原网页（如 Pixiv / Wallhaven）采集带入
    case folder = "folder"       // 外部监听文件夹名称自动映射
    case manual = "manual"       // 用户手动添加

    /// 面向 UI 提示的标签来源中文名称
    public var displayName: String {
        switch self {
        case .character: return "角色识别标签"
        case .copyright: return "作品 IP 标签"
        case .vision: return "AI 视觉标签"
        case .web: return "原站采集标签"
        case .folder: return "文件夹映射标签"
        case .manual: return "手动自定义标签"
        }
    }
}

/// 本地图库壁纸内容分级（严格界定：仅暴露性器官与露骨性器官交互归为 R-18；泳装、礼服及常规大尺度擦边均为 safe）
public enum WallpaperContentRating: String, Codable, CaseIterable, Identifiable, Sendable {
    case safe = "safe"
    case r18 = "r18"

    public var id: String { rawValue }

    public var isR18: Bool { self == .r18 }

    public var displayName: String {
        switch self {
        case .safe: return "常规可见"
        case .r18: return "R-18 限制级"
        }
    }

    public var shortBadge: String {
        switch self {
        case .safe: return "常规"
        case .r18: return "R-18"
        }
    }
}

/// 本地端侧 AI 视觉与角色识别模型档位
public enum LocalAIModelTier: String, Codable, CaseIterable, Identifiable, Sendable {
    case camieV2 = "camieV2"                   // 旗舰全能档：Camie-Tagger-v2 (26,968 角色 + 5,364 作品 IP + 70,527 标签)
    case wdSwinV2 = "wdSwinV2"                 // 轻量均衡档：WD-SwinV2-Tagger-v3 (2,751 角色 + 8,106 标签)
    case nativeVisionOnly = "nativeVisionOnly" // 基础零体积档：macOS 原生多信号 Vision (0 MB)

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .camieV2: return "Camie-Tagger-v2 旗舰全能引擎"
        case .wdSwinV2: return "WD-SwinV2-v3 轻量均衡引擎"
        case .nativeVisionOnly: return "macOS 原生多信号基础引擎"
        }
    }

    public var shortBadge: String {
        switch self {
        case .camieV2: return "旗舰推荐 · 2.7万角色 + 游戏/番剧 IP"
        case .wdSwinV2: return "轻量极速 · 2,751 角色 (CoreML)"
        case .nativeVisionOnly: return "系统内置 · 0 MB 空间占用"
        }
    }
}

// MARK: - 屏幕渲染与多屏适配模式

/// 壁纸应用到屏幕时的缩放与填充策略
public enum WallpaperScalingMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case fill = "fill"                                 // 充满屏幕裁剪
    case fitWithDominantColor = "fitWithDominantColor" // 完整适应留白 + 自动提取主色调填充背景
    case center = "center"                             // 原始尺寸居中 + 主色调填充背景

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .fill: return "充满屏幕 (智能裁剪)"
        case .fitWithDominantColor: return "完整适应 (主色调氛围留白)"
        case .center: return "居中原尺寸 (主色调背景)"
        }
    }

    public var shortName: String {
        switch self {
        case .fill: return "充满裁剪"
        case .fitWithDominantColor: return "适应+主色留白"
        case .center: return "原尺寸居中"
        }
    }
}

/// 多显示器壁纸分配策略
public enum MultiScreenDispatchMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case independentMatch = "independentMatch" // 各显示器按各自分辨率与横竖比例独立智能抽取
    case syncSame = "syncSame"                 // 所有连接的显示器同步展示同一张壁纸
    case specificScreen = "specificScreen"     // 仅针对特定名称/ID 的显示器生效

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .independentMatch: return "多屏独立适配 (横竖屏各抽匹配图)"
        case .syncSame: return "所有屏幕同步同一张"
        case .specificScreen: return "仅作用于指定显示器"
        }
    }
}

/// 同一显示器下多桌面空间（macOS Spaces）壁纸策略
public enum DesktopSpaceWallpaperMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case unifiedAcrossSpaces = "unifiedAcrossSpaces" // 同一屏幕的所有桌面空间统一展示同一张壁纸
    case independentPerSpace = "independentPerSpace" // 同一屏幕的每个桌面空间（桌面 1 / 2 / 3…）拥有独立壁纸

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .unifiedAcrossSpaces: return "所有桌面统一壁纸"
        case .independentPerSpace: return "每个桌面独立壁纸"
        }
    }

    public var shortName: String {
        switch self {
        case .unifiedAcrossSpaces: return "全桌面统一"
        case .independentPerSpace: return "多桌面独立"
        }
    }

    public var subtitle: String {
        switch self {
        case .unifiedAcrossSpaces:
            return "同一显示器的多个桌面空间保持相同壁纸"
        case .independentPerSpace:
            return "同一显示器的桌面 1、桌面 2、桌面 3 等各自设置与轮换不同壁纸"
        }
    }

    public var iconName: String {
        switch self {
        case .unifiedAcrossSpaces: return "rectangle.fill.on.rectangle.fill"
        case .independentPerSpace: return "squares.leading.rectangle"
        }
    }
}

/// 桌面壁纸切换视觉过渡动画档位
public enum WallpaperTransitionStyle: String, Codable, CaseIterable, Identifiable, Sendable {
    case none = "none"       // 无过渡动画（立即切换）
    case quick = "quick"     // 轻快柔和渐变 (0.30 秒)
    case smooth = "smooth"   // 标准柔和渐变 (0.45 秒，默认推荐)
    case gentle = "gentle"   // 舒缓呼吸渐变 (0.75 秒)

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .none: return "无动画 (立即硬切)"
        case .quick: return "轻快渐变 (0.30 秒)"
        case .smooth: return "柔和渐变 (0.45 秒)"
        case .gentle: return "舒缓渐变 (0.75 秒)"
        }
    }

    public var shortName: String {
        switch self {
        case .none: return "无动画"
        case .quick: return "0.30s"
        case .smooth: return "0.45s"
        case .gentle: return "0.75s"
        }
    }

    /// 过渡淡出持续时长（秒）
    public var durationSeconds: TimeInterval {
        switch self {
        case .none: return 0
        case .quick: return 0.30
        case .smooth: return 0.45
        case .gentle: return 0.75
        }
    }
}

// MARK: - 应用界面外观与环境感知状态枚举

/// AuraWall 应用界面自身的外观主题偏好（与系统桌面环境感知解耦）
public enum AppAppearanceMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case system = "system"
    case light = "light"
    case dark = "dark"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .system: return "跟随系统"
        case .light: return "浅色外观"
        case .dark: return "深色外观"
        }
    }

    public var iconName: String {
        switch self {
        case .system: return "circle.lefthalf.filled"
        case .light: return "sun.max.fill"
        case .dark: return "moon.stars.fill"
        }
    }

    /// 对应的可选 SwiftUI `ColorScheme`（注意：macOS 宿主窗口与菜单栏面板应统一通过 AppKit `NSApp.appearance` / `NSWindow.appearance` 驱动，避免 SwiftUI `.preferredColorScheme(nil)` 从深/浅色退回跟随系统时的状态残留）
    public var preferredColorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }

    public var resolvedNSAppearance: NSAppearance? {
        switch self {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }
}

/// 品牌 Logo 矢量渲染底层色系调色板（几何样式 100% 一致，仅切换深/浅光学色盘）
public enum BrandLogoPalette: String, Codable, CaseIterable, Identifiable, Sendable, Hashable {
    case dark = "dark"
    case light = "light"

    public var id: String { rawValue }
}

/// AuraWall 应用品牌徽标与 macOS Dock 图标配色偏好
public enum AppLogoStyle: String, Codable, CaseIterable, Identifiable, Sendable {
    case dark = "dark"
    case light = "light"
    case followAppearance = "followAppearance"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .dark: return "深邃极光"
        case .light: return "晴空冰晶"
        case .followAppearance: return "跟随外观"
        }
    }

    public var subtitle: String {
        switch self {
        case .dark: return "经典黑曜午夜深色系"
        case .light: return "清透珠光晨曦浅色系"
        case .followAppearance: return "随浅色/深色界面自动切换"
        }
    }

    public var iconName: String {
        switch self {
        case .dark: return "moon.stars.fill"
        case .light: return "sun.max.fill"
        case .followAppearance: return "circle.lefthalf.filled"
        }
    }

    /// 根据当前界面是否处于深色模式解析最终应渲染的品牌 Logo 调色板
    public func resolvedPalette(isDarkInterface: Bool) -> BrandLogoPalette {
        switch self {
        case .dark:
            return .dark
        case .light:
            return .light
        case .followAppearance:
            return isDarkInterface ? .dark : .light
        }
    }
}

/// 系统外观深浅色状态
public enum SystemAppearanceMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case light = "light"
    case dark = "dark"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .light: return "浅色模式"
        case .dark: return "深色模式"
        }
    }
}

/// 显示器拓扑场景状态
public enum DisplayTopologyMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case builtInOnly = "builtInOnly"           // 仅内置屏幕（移动办公）
    case externalConnected = "externalConnected" // 已连接外接显示器
    case ultrawideConnected = "ultrawideConnected" // 已连接超宽带鱼屏 (≥21:9)
    case multiDisplay = "multiDisplay"         // 双屏及以上多显示器同时激活

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .builtInOnly: return "仅内置屏幕"
        case .externalConnected: return "外接显示器"
        case .ultrawideConnected: return "超宽带鱼屏"
        case .multiDisplay: return "多屏联屏"
        }
    }
}

/// 实时天气状况分类
public enum WeatherConditionType: String, Codable, CaseIterable, Identifiable, Sendable {
    case clear = "clear"       // 晴朗
    case cloudy = "cloudy"     // 多云 / 阴天
    case rainy = "rainy"       // 下雨 / 雷阵雨
    case snowy = "snowy"       // 下雪
    case foggy = "foggy"       // 雾霾

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .clear: return "晴朗"
        case .cloudy: return "多云/阴"
        case .rainy: return "雨天"
        case .snowy: return "雪天"
        case .foggy: return "雾天"
        }
    }

    public var iconName: String {
        switch self {
        case .clear: return "sun.max.fill"
        case .cloudy: return "cloud.fill"
        case .rainy: return "cloud.rain.fill"
        case .snowy: return "snowflake"
        case .foggy: return "cloud.fog.fill"
        }
    }

    /// 结合当地昼夜状态返回更具实况氛围的 SF Symbol 图标（夜间晴朗自动切换星月图标）
    public func liveIconName(isDaytime: Bool?) -> String {
        switch self {
        case .clear:
            return (isDaytime == false) ? "moon.stars.fill" : "sun.max.fill"
        case .cloudy:
            return (isDaytime == false) ? "cloud.moon.fill" : "cloud.sun.fill"
        case .rainy:
            return "cloud.rain.fill"
        case .snowy:
            return "snowflake"
        case .foggy:
            return "cloud.fog.fill"
        }
    }

    /// 各天气实况对应的主题强调色 Hex
    public func accentHex(isDaytime: Bool? = true) -> String {
        switch self {
        case .clear:
            return (isDaytime == false) ? "#6366F1" : "#F59E0B"
        case .cloudy:
            return "#0EA5E9"
        case .rainy:
            return "#0284C7"
        case .snowy:
            return "#38BDF8"
        case .foggy:
            return "#14B8A6"
        }
    }
}

/// 实时天气地理位置获取模式
public enum WeatherLocationMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case autoLocation = "autoLocation"   // 自动定位（macOS CoreLocation 系统位置跟随）
    case manualCity = "manualCity"       // 手动指定城市（支持中文、拼音与英文）

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .autoLocation: return "自动定位"
        case .manualCity: return "手动指定城市"
        }
    }

    public var iconName: String {
        switch self {
        case .autoLocation: return "location.fill"
        case .manualCity: return "mappin.and.ellipse"
        }
    }
}

/// macOS 系统定位服务授权与可用状态
public enum WeatherLocationAuthState: String, Equatable, Sendable {
    case notDetermined = "notDetermined"         // 尚未请求系统定位权限
    case authorized = "authorized"               // 已授予位置访问权限
    case denied = "denied"                       // 用户已拒绝或已在系统隐私设置中关闭
    case serviceDisabled = "serviceDisabled"     // 系统定位总开关未开启或当前非标准签名应用包环境

    public var isAuthorized: Bool { self == .authorized }

    public var badgeText: String {
        switch self {
        case .notDetermined: return "待授权定位"
        case .authorized: return "系统定位已授权"
        case .denied: return "定位权限未开启"
        case .serviceDisabled: return "定位服务不可用"
        }
    }
}

/// 实时天气与地理位置拉取运行态
public enum WeatherFetchStatus: Equatable, Sendable {
    case idle
    case locating
    case fetchingWeather(String)
    case succeeded(Date)
    case fallbackWithNotice(String)
    case failed(String)

    public var isBusy: Bool {
        switch self {
        case .locating, .fetchingWeather:
            return true
        default:
            return false
        }
    }
}

/// 电源供电模式
public enum PowerSourceMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case acPower = "acPower"   // 外接电源
    case battery = "battery"   // 电池供电

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .acPower: return "外接电源"
        case .battery: return "电池供电"
        }
    }
}

// MARK: - 颜色 HEX 工具扩展

public extension NSColor {
    /// 从 HEX 字符串（如 "#3B82F6" 或 "3B82F6"）构造 NSColor
    convenience init?(hexString: String) {
        var cleaned = hexString.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if cleaned.hasPrefix("#") {
            cleaned.removeFirst()
        }
        guard cleaned.count == 6, let rgbValue = UInt64(cleaned, radix: 16) else {
            return nil
        }
        let r = CGFloat((rgbValue & 0xFF0000) >> 16) / 255.0
        let g = CGFloat((rgbValue & 0x00FF00) >> 8) / 255.0
        let b = CGFloat(rgbValue & 0x0000FF) / 255.0
        self.init(srgbRed: r, green: g, blue: b, alpha: 1.0)
    }

    /// 转换为标准 #RRGGBB 字符串
    var hexString: String {
        guard let rgb = usingColorSpace(.sRGB) else { return "#1E2028" }
        let r = Int(round(rgb.redComponent * 255))
        let g = Int(round(rgb.greenComponent * 255))
        let b = Int(round(rgb.blueComponent * 255))
        return String(format: "#%02X%02X%02X", max(0, min(255, r)), max(0, min(255, g)), max(0, min(255, b)))
    }

    /// 生成适合作为「适应留白模式」桌面背景的柔和暗化/氛围同色系背景色
    func ambientBackdropColor(preferDark: Bool = true) -> NSColor {
        guard let rgb = usingColorSpace(.sRGB) else { return .black }
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        rgb.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        let targetSaturation = min(s * 0.65, 0.55)
        let targetBrightness = preferDark ? min(max(b * 0.35, 0.08), 0.28) : min(max(b * 0.85, 0.72), 0.94)
        return NSColor(hue: h, saturation: targetSaturation, brightness: targetBrightness, alpha: 1.0)
    }
}

public extension Color {
    init(hex: String) {
        if let nsColor = NSColor(hexString: hex) {
            self.init(nsColor: nsColor)
        } else {
            self.init(red: 0.15, green: 0.16, blue: 0.20)
        }
    }
}
