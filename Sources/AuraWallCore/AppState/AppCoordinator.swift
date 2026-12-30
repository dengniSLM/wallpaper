import Foundation
import SwiftUI
import SwiftData
import AppKit
import LocalAuthentication
import ServiceManagement
import UniformTypeIdentifiers

// MARK: - 全局核心状态协调器（串联图库、离线分析、目录监听、规则引擎与网页采集）

/// 全局悬浮轻提示内联快捷动作（如「撤回覆盖」、「撤回」）
public struct ToastAction: Identifiable {
    public let id: UUID = UUID()
    public let title: String
    public let iconName: String?
    public let handler: @MainActor () -> Void

    public init(
        title: String,
        iconName: String? = "arrow.uturn.backward",
        handler: @escaping @MainActor () -> Void
    ) {
        self.title = title
        self.iconName = iconName
        self.handler = handler
    }
}

/// 全局悬浮轻提示前导视觉样式（默认星光、语义 SF Symbol 或带圆角微缩封面与角标的壁纸预览徽章）
public enum ToastLeadingVisual: Equatable, Sendable {
    case sparkle
    case symbol(name: String, tintHex: String)
    case wallpaperPreview(
        fileURL: URL,
        fileHash: String,
        primaryHex: String,
        badgeSymbol: String,
        badgeTintHex: String,
        extraCount: Int
    )
}

/// 壁纸卡片执行删除退场时的灵境消融视觉语义模式
public enum DeletingWallpaperVisualMode: String, Equatable, Sendable {
    case moveToTrash
    case removeReference
}

/// 被删壁纸原本在固定相册中的归属位置快照
public struct DeletedWallpaperAlbumPlacement: Equatable, Sendable {
    public let albumId: UUID
    public let index: Int

    public init(albumId: UUID, index: Int) {
        self.albumId = albumId
        self.index = index
    }
}

/// 单张被删壁纸的全量持久化属性与关联引用无损回滚快照
public struct DeletedWallpaperEntrySnapshot: Equatable, Sendable {
    public let id: UUID
    public let title: String
    public let originalFilePath: String
    public let trashedFileURL: URL?
    public let wasExternalIgnoredOnly: Bool
    public let fileHash: String
    public let contentHash: String?
    public let fileSizeBytes: Int64
    public let storageTypeRaw: String

    public let pixelWidth: Int
    public let pixelHeight: Int
    public let aspectCategoryRaw: String
    public let resolutionTierRaw: String

    public let primaryHex: String
    public let paletteHexList: [String]
    public let standardColorRaw: String
    public let brightnessRaw: String
    public let warmthRaw: String

    public let styleCategoryRaw: String
    public let tags: [WallpaperTagEntry]

    public let isFavorite: Bool
    public let isGlobalBlocked: Bool
    public let isAnalyzed: Bool
    public let contentRatingRaw: String?
    public let isRatingManuallyOverridden: Bool?
    public let focalPointX: Double?
    public let focalPointY: Double?
    public let isFocalPointManuallyOverridden: Bool?

    public let sourcePlatformRaw: String
    public let sourcePageUrl: String?
    public let originalImageUrl: String?
    public let originalTitle: String?
    public let authorName: String?
    public let authorId: String?
    public let artworkId: String?
    public let metadataFetched: Bool?

    public let sourceFolderId: UUID?
    public let createdAt: Date
    public let lastUsedAt: Date?

    public let albumPlacements: [DeletedWallpaperAlbumPlacement]
    public let targetedRuleIds: [UUID]
    public let excludedInRuleIds: [UUID]

    @MainActor
    public static func capture(
        from item: WallpaperItem,
        trashedFileURL: URL?,
        wasExternalIgnoredOnly: Bool,
        albums: [AlbumItem],
        rules: [ScheduleRuleItem]
    ) -> DeletedWallpaperEntrySnapshot {
        var placements: [DeletedWallpaperAlbumPlacement] = []
        for album in albums {
            if let idx = album.wallpaperIds.firstIndex(of: item.id) {
                placements.append(DeletedWallpaperAlbumPlacement(albumId: album.id, index: idx))
            }
        }
        let targetedRules = rules.filter { $0.targetWallpaperId == item.id }.map(\.id)
        let excludedRules = rules.filter { $0.excludedWallpaperIds.contains(item.id) }.map(\.id)

        return DeletedWallpaperEntrySnapshot(
            id: item.id,
            title: item.title,
            originalFilePath: item.filePath,
            trashedFileURL: trashedFileURL,
            wasExternalIgnoredOnly: wasExternalIgnoredOnly,
            fileHash: item.fileHash,
            contentHash: item.contentHash,
            fileSizeBytes: item.fileSizeBytes,
            storageTypeRaw: item.storageTypeRaw,
            pixelWidth: item.pixelWidth,
            pixelHeight: item.pixelHeight,
            aspectCategoryRaw: item.aspectCategoryRaw,
            resolutionTierRaw: item.resolutionTierRaw,
            primaryHex: item.primaryHex,
            paletteHexList: item.paletteHexList,
            standardColorRaw: item.standardColorRaw,
            brightnessRaw: item.brightnessRaw,
            warmthRaw: item.warmthRaw,
            styleCategoryRaw: item.styleCategoryRaw,
            tags: item.tags,
            isFavorite: item.isFavorite,
            isGlobalBlocked: item.isGlobalBlocked,
            isAnalyzed: item.isAnalyzed,
            contentRatingRaw: item.contentRatingRaw,
            isRatingManuallyOverridden: item.isRatingManuallyOverridden,
            focalPointX: item.focalPointX,
            focalPointY: item.focalPointY,
            isFocalPointManuallyOverridden: item.isFocalPointManuallyOverridden,
            sourcePlatformRaw: item.sourcePlatformRaw,
            sourcePageUrl: item.sourcePageUrl,
            originalImageUrl: item.originalImageUrl,
            originalTitle: item.originalTitle,
            authorName: item.authorName,
            authorId: item.authorId,
            artworkId: item.artworkId,
            metadataFetched: item.metadataFetched,
            sourceFolderId: item.sourceFolderId,
            createdAt: item.createdAt,
            lastUsedAt: item.lastUsedAt,
            albumPlacements: placements,
            targetedRuleIds: targetedRules,
            excludedInRuleIds: excludedRules
        )
    }

    public var displayTitle: String {
        if let orig = originalTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !orig.isEmpty {
            let stripped = orig
                .replacingOccurrences(of: "-", with: "")
                .replacingOccurrences(of: "_", with: "")
                .trimmingCharacters(in: .whitespaces)
            if stripped.isEmpty, let author = authorName, !author.isEmpty {
                return "\(orig) (\(author))"
            }
            return orig
        }
        return title
    }

    public func makeRestoredWallpaperItem(
        resolvedFilePath: String,
        resolvedFileHash: String,
        resolvedFileSizeBytes: Int64
    ) -> WallpaperItem {
        let restored = WallpaperItem(
            id: id,
            title: URL(fileURLWithPath: resolvedFilePath).deletingPathExtension().lastPathComponent.isEmpty
                ? title
                : (resolvedFilePath == originalFilePath ? title : URL(fileURLWithPath: resolvedFilePath).deletingPathExtension().lastPathComponent),
            filePath: resolvedFilePath,
            fileHash: resolvedFileHash,
            contentHash: contentHash,
            fileSizeBytes: resolvedFileSizeBytes,
            storageType: WallpaperStorageType(rawValue: storageTypeRaw) ?? .managed,
            pixelWidth: pixelWidth,
            pixelHeight: pixelHeight,
            primaryHex: primaryHex,
            paletteHexList: paletteHexList,
            standardColor: StandardColorCategory(rawValue: standardColorRaw) ?? .gray,
            brightness: BrightnessLevel(rawValue: brightnessRaw) ?? .neutral,
            warmth: WarmthLevel(rawValue: warmthRaw) ?? .neutral,
            styleCategory: WallpaperStyleCategory(rawValue: styleCategoryRaw) ?? .other,
            tags: tags,
            isFavorite: isFavorite,
            isGlobalBlocked: isGlobalBlocked,
            isAnalyzed: isAnalyzed,
            contentRating: contentRatingRaw.flatMap { WallpaperContentRating(rawValue: $0) },
            isRatingManuallyOverridden: isRatingManuallyOverridden ?? false,
            focalPointX: focalPointX,
            focalPointY: focalPointY,
            isFocalPointManuallyOverridden: isFocalPointManuallyOverridden ?? false,
            sourcePlatform: WallpaperSourcePlatform(rawValue: sourcePlatformRaw) ?? .local,
            sourcePageUrl: sourcePageUrl,
            originalImageUrl: originalImageUrl,
            originalTitle: originalTitle,
            authorName: authorName,
            authorId: authorId,
            artworkId: artworkId,
            metadataFetched: metadataFetched ?? false,
            sourceFolderId: sourceFolderId,
            createdAt: createdAt
        )
        restored.aspectCategoryRaw = aspectCategoryRaw
        restored.resolutionTierRaw = resolutionTierRaw
        restored.contentRatingRaw = contentRatingRaw
        restored.isRatingManuallyOverridden = isRatingManuallyOverridden
        restored.focalPointX = focalPointX
        restored.focalPointY = focalPointY
        restored.isFocalPointManuallyOverridden = isFocalPointManuallyOverridden
        restored.metadataFetched = metadataFetched
        restored.lastUsedAt = lastUsedAt
        restored.rebuildSearchableText()
        return restored
    }
}

/// 单次壁纸删除（单张或批量、移入废纸篓或仅移除引用）的完整撤回事务批次
public struct WallpaperDeletionUndoBatch: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let entries: [DeletedWallpaperEntrySnapshot]
    public let moveFilesToTrash: Bool
    public let previousSelectedWallpaperId: UUID?
    public let previousSelectedSection: AppCoordinator.SidebarSection
    public let affectedDuplicateGroups: [DuplicateGroup]
    public let previousManualMergeSheetGroup: DuplicateGroup?
    public let createdAt: Date

    public init(
        id: UUID = UUID(),
        entries: [DeletedWallpaperEntrySnapshot],
        moveFilesToTrash: Bool,
        previousSelectedWallpaperId: UUID?,
        previousSelectedSection: AppCoordinator.SidebarSection,
        affectedDuplicateGroups: [DuplicateGroup] = [],
        previousManualMergeSheetGroup: DuplicateGroup? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.entries = entries
        self.moveFilesToTrash = moveFilesToTrash
        self.previousSelectedWallpaperId = previousSelectedWallpaperId
        self.previousSelectedSection = previousSelectedSection
        self.affectedDuplicateGroups = affectedDuplicateGroups
        self.previousManualMergeSheetGroup = previousManualMergeSheetGroup
        self.createdAt = createdAt
    }
}

/// 「全网搜原图」仅采纳原始命名与标签前的内存轻量回滚快照
public struct MetadataAdoptionUndoSnapshot: Equatable, Sendable {
    public let wallpaperId: UUID
    public let adoptedTitle: String
    public let previousOriginalTitle: String?
    public let previousAuthorName: String?
    public let previousAuthorId: String?
    public let previousSourcePlatformRaw: String
    public let previousArtworkId: String?
    public let previousSourcePageUrl: String?
    public let previousOriginalImageUrl: String?
    public let previousStyleCategoryRaw: String
    public let previousTags: [WallpaperTagEntry]
    public let previousMetadataFetched: Bool
}

/// 右侧检视栏「预览焦点可视化微调」开启前的初始焦点回滚快照
public struct InspectorFocalPointEditSnapshot: Equatable, Sendable {
    public let wallpaperId: UUID
    public let focalPointX: Double?
    public let focalPointY: Double?
    public let isManuallyOverridden: Bool?

    public init(
        wallpaperId: UUID,
        focalPointX: Double?,
        focalPointY: Double?,
        isManuallyOverridden: Bool?
    ) {
        self.wallpaperId = wallpaperId
        self.focalPointX = focalPointX
        self.focalPointY = focalPointY
        self.isManuallyOverridden = isManuallyOverridden
    }
}

@MainActor
@Observable
public final class AppCoordinator {
    // MARK: - 持久化容器与核心数据集
    public let modelContainer: ModelContainer
    public var modelContext: ModelContext { modelContainer.mainContext }

    public private(set) var wallpapers: [WallpaperItem] = []
    public private(set) var albums: [AlbumItem] = []
    public private(set) var watchedFolders: [SourceFolderItem] = []
    public private(set) var rules: [ScheduleRuleItem] = []

    // MARK: - 画廊筛选与导航状态
    public enum SidebarSection: Hashable, Sendable {
        case discover
        case allWallpapers
        case favorites
        case recentWeb
        case activeOnDesktop
        case blocked
        case style(WallpaperStyleCategory)
        case album(UUID)
        case folder(UUID)
        case folderSubgroup(UUID, String)
        case rulesEngine
        case webCollector
        case duplicateMerger
        case settings
    }

    public enum SortOrder: String, CaseIterable, Identifiable {
        case newest = "最新入库"
        case highestRes = "最高分辨率"
        case titleAZ = "名称 A-Z"
        case random = "随机探索"

        public var id: String { rawValue }
    }

    /// 统一设置中心分区标签页
    public enum SettingsTab: String, CaseIterable, Identifiable {
        case general = "通用与调度"
        case aiEngine = "AI 视觉与角色"
        case credentials = "站点凭证与鉴权"
        case storage = "图库与存储目录"
        case services = "服务、天气与缓存"

        public var id: String { rawValue }

        public var iconName: String {
            switch self {
            case .general: return "slider.horizontal.3"
            case .aiEngine: return "sparkles"
            case .credentials: return "key.fill"
            case .storage: return "externaldrive.fill.badge.checkmark"
            case .services: return "bolt.shield.fill"
            }
        }
    }

    public var selectedSection: SidebarSection = .allWallpapers {
        didSet {
            if !isInGallerySection && isEditingInspectorFocalPoint {
                commitInspectorFocalPointEditing()
            }
            // 当用户主动点击左侧边栏「采集入库图」时，若顶部残留与之互斥的「仅本地未关联出处」过滤，自动清除以避免空白结果
            if selectedSection == .recentWeb && galleryFilter.sourcePlatforms == [.local] {
                galleryFilter.sourcePlatforms.removeAll()
            }
            if oldValue == .discover && selectedSection != .discover {
                purgeSoftDislikedDiscoverCandidatesOnLeave()
            }
            if selectedSection == .discover && oldValue != .discover {
                onEnterDiscoverSection()
            }
        }
    }
    public var selectedSettingsTab: SettingsTab = .general
    public var galleryFilter = SmartFilterCriteria()
    public var sortOrder: SortOrder = .newest
    public var gridCardMinWidth: Double = 240
    public var selectedWallpaperId: UUID? {
        didSet {
            if oldValue != selectedWallpaperId && isEditingInspectorFocalPoint {
                commitInspectorFocalPointEditing()
            }
            if autoFetchMetadataOnSelect,
               let id = selectedWallpaperId,
               let wp = wallpapers.first(where: { $0.id == id }),
               !wp.isMetadataFetched,
               wp.artworkId != nil {
                syncSinglePlatformMetadata(for: wp, silent: true)
            }
        }
    }
    public var isShowingInspector: Bool = true {
        didSet {
            if oldValue && !isShowingInspector && isEditingInspectorFocalPoint {
                commitInspectorFocalPointEditing()
            }
        }
    }
    /// 右侧详情检视栏进入「预览焦点可视化微调」前记录的初始状态快照（供点击「取消」或按 Esc 键时精确回滚）
    public private(set) var inspectorFocalPointEditSnapshot: InspectorFocalPointEditSnapshot? = nil
    /// 右侧详情检视栏是否正处于「预览焦点可视化微调」模式
    public var isEditingInspectorFocalPoint: Bool = false {
        didSet {
            if !oldValue && isEditingInspectorFocalPoint {
                if inspectorFocalPointEditSnapshot == nil,
                   let active = selectedWallpaper ?? inspectorFallbackWallpaper {
                    inspectorFocalPointEditSnapshot = InspectorFocalPointEditSnapshot(
                        wallpaperId: active.id,
                        focalPointX: active.focalPointX,
                        focalPointY: active.focalPointY,
                        isManuallyOverridden: active.isFocalPointManuallyOverridden
                    )
                }
            } else if oldValue && !isEditingInspectorFocalPoint {
                inspectorFocalPointEditSnapshot = nil
            }
        }
    }
    /// 应用主界面与弹窗的外观主题模式（跟随系统 / 浅色外观 / 深色外观）
    public var appAppearanceMode: AppAppearanceMode = .system {
        didSet {
            savePreference(appAppearanceMode.rawValue, forKey: "AuraWall.AppAppearanceMode")
            if !isLoadingPreferences && !isInMemoryOnly {
                applyAppAppearanceToRuntime()
            }
        }
    }
    /// 应用品牌徽标与 macOS Dock 图标配色模式（深邃极光 / 晴空冰晶 / 跟随外观）
    public var appLogoStyle: AppLogoStyle = .dark {
        didSet {
            savePreference(appLogoStyle.rawValue, forKey: "AuraWall.AppLogoStyle")
            if !isLoadingPreferences && !isInMemoryOnly {
                applyAppLogoToRuntime()
            }
        }
    }
    /// 左侧边栏「智能题材」分组展开状态（支持一键折叠降噪）
    public var isSidebarStylesExpanded: Bool = true {
        didSet { savePreference(isSidebarStylesExpanded, forKey: "AuraWall.SidebarStylesExpanded") }
    }
    /// 左侧边栏已手动收起子目录树的监听文件夹 ID 集合
    public var collapsedSidebarFolderIds: Set<UUID> = [] {
        didSet {
            let rawIds = collapsedSidebarFolderIds.map(\.uuidString).sorted()
            savePreference(rawIds, forKey: "AuraWall.CollapsedSidebarFolderIds")
        }
    }

    public func isFolderSubtreeExpanded(_ folderId: UUID) -> Bool {
        !collapsedSidebarFolderIds.contains(folderId)
    }

    public func toggleFolderSubtreeExpanded(_ folderId: UUID) {
        if collapsedSidebarFolderIds.contains(folderId) {
            collapsedSidebarFolderIds.remove(folderId)
        } else {
            collapsedSidebarFolderIds.insert(folderId)
        }
    }
    /// 当前正在执行「全网搜原图」弹窗的目标壁纸
    public var searchingOriginalWallpaper: WallpaperItem? = nil
    /// 画廊多选手动合并弹窗承载的临时对比组
    public var manualMergeSheetGroup: DuplicateGroup? = nil
    /// 画廊中通过 ⌘+单击 或右键菜单选入待合并篮的壁纸 ID 集合
    public var multiSelectedWallpaperIds: Set<UUID> = []
    /// 当前等待用户二次确认的标签或题材分类变更请求（防误删/误改）
    public var pendingMetadataMutation: PendingMetadataMutation? = nil

    // MARK: - 重复图片检测、对比与无损合并状态
    public var duplicateScanStrictness: DuplicateScanStrictness = .smartRecommended {
        didSet {
            savePreference(duplicateScanStrictness.rawValue, forKey: "AuraWall.DuplicateScanStrictness")
            if !isLoadingPreferences && hasCompletedDuplicateScan {
                startDuplicateScan(focusWallpaperId: duplicateFocusWallpaperId)
            }
        }
    }
    public var duplicateStoragePreference: DuplicateStoragePreference = .preferExternal {
        didSet {
            savePreference(duplicateStoragePreference.rawValue, forKey: "AuraWall.DuplicateStoragePreference")
            if !isLoadingPreferences && !duplicateGroups.isEmpty {
                recalculateDuplicateRecommendationsInMemory()
            }
        }
    }
    public var duplicateDisposalPolicy: DuplicateDisposalPolicy = .moveToTrash {
        didSet { savePreference(duplicateDisposalPolicy.rawValue, forKey: "AuraWall.DuplicateDisposalPolicy") }
    }
    /// 用户点击「忽略此组（均保留）」存入的白名单图片对键集合
    public private(set) var ignoredDuplicatePairKeys: Set<String> = [] {
        didSet {
            savePreference(Array(ignoredDuplicatePairKeys).sorted(), forKey: "AuraWall.IgnoredDuplicatePairKeys")
        }
    }
    /// 外部监听目录中已被合并移除但保留原文件的规范路径/指纹忽略集合（防止 FSEvents 增量重扫复活）
    public private(set) var mergedIgnoredExternalRecords: Set<String> = [] {
        didSet {
            savePreference(Array(mergedIgnoredExternalRecords).sorted(), forKey: "AuraWall.MergedIgnoredExternalRecords")
        }
    }
    public internal(set) var duplicateGroups: [DuplicateGroup] = []
    public private(set) var isScanningDuplicates: Bool = false
    public private(set) var duplicateScanProgress: (processed: Int, total: Int) = (0, 0)
    public private(set) var hasCompletedDuplicateScan: Bool = false
    public var duplicateFocusWallpaperId: UUID? = nil
    public var checkedDuplicateGroupIds: Set<String> = []
    public private(set) var customMasterByGroupId: [String: UUID] = [:]
    /// 用户在某重复组内除主图外显式标记为「同样保留（合并时不淘汰）」的成员 ID 集合
    public private(set) var additionallyKeptByGroupId: [String: Set<UUID>] = [:]
    /// 重复图片合并页面（或手动多选合并弹窗）内当前用于空格键 Quick Look 预览聚焦的壁纸 ID（方向键切图仅移动此焦点而不篡改保留主图）
    public var focusedDuplicateWallpaperId: UUID? = nil
    /// 重复图片合并页面方向键切换预览焦点时递增的视口跟随滚动信号
    public internal(set) var duplicateKeyboardScrollToken: UInt64 = 0
    /// 网页原图采集中心「采集与原图下载记录」中用户单击选中的已入库壁纸 ID（支持空格键快速预览刚入库原图）
    public var selectedCollectorWallpaperId: UUID? = nil
    /// 网页采集中心键盘方向键切换选中记录时递增的视口跟随滚动信号
    public internal(set) var collectorKeyboardScrollToken: UInt64 = 0
    private var duplicateScanTask: Task<Void, Never>? = nil
    /// 题材与标签变更控件同步序列号（用于取消变更时强制回滚 NSPopUpButton 选中项）
    public private(set) var metadataMutationRevision: UInt64 = 0
    /// 手动添加标签确认完成信号（仅在确认添加或提示已存在时通知检视器清空输入框，点击取消时保留已输入文本）
    public private(set) var manualTagAddedToken: UInt64 = 0
    /// 键盘方向键切换画廊选中项时递增的滚动定位信号（仅在键盘导航切换时通知画廊按需滚入可见视口，不影响鼠标点击）
    public private(set) var keyboardScrollTargetToken: UInt64 = 0
    /// 各自适应网格视图实测内部可用宽度（`@ObservationIgnored` 仅在按键时读取以实时解算列数，零额外视图重绘开销）
    @ObservationIgnored public var measuredGalleryGridInnerWidth: CGFloat = 0
    @ObservationIgnored public var measuredDiscoverGridInnerWidth: CGFloat = 0
    @ObservationIgnored public var measuredDiscoverLocalSimilarGridWidth: CGFloat = 0
    @ObservationIgnored public var measuredDiscoverQuickSeedGridWidth: CGFloat = 0
    @ObservationIgnored public var measuredDuplicateGroupGridInnerWidth: CGFloat = 0
    private var inFlightAnalysisIds = Set<UUID>()
    private var inFlightMetadataIds = Set<UUID>()
    private var batchMetadataSyncTask: Task<Void, Never>?

    // MARK: - 环境感知与规则调度实时状态
    public let contextMonitor: ContextMonitor
    public var environment: EnvironmentSnapshot { contextMonitor.currentSnapshot }
    private var isSuppressingEnginePauseObserver: Bool = false

    public var isEnginePaused: Bool = false {
        didSet {
            savePreference(isEnginePaused, forKey: "AuraWall.EnginePaused")
            if !isLoadingPreferences && !isSuppressingEnginePauseObserver {
                if !isEnginePaused {
                    isDesktopReleasedToSystem = false
                    if rotationSourceMode == .smartRules {
                        evaluateAndApplyRules(reason: "恢复自动轮播引擎", forceSwitch: false)
                    } else {
                        if activeScreenWallpapers.isEmpty {
                            dispatchCurrentRotationPool()
                        } else {
                            _ = reconcileConnectedScreensAndRestoreOverlays(allowDispatchForUncoveredScreens: true)
                        }
                        scheduleRotationTimer()
                    }
                } else {
                    stopRotationTimer()
                }
            }
        }
    }

    /// 正向直觉的自动轮播开关绑定属性（true = 已启用自动轮播，false = 已暂停）
    public var isAutoRotationEnabled: Bool {
        get { !isEnginePaused }
        set {
            if newValue {
                enableAutoRotationImmediately(applyNextNow: activeScreenWallpapers.isEmpty)
            } else {
                pauseAutoRotation()
            }
        }
    }

    /// 全局自动轮播图库来源模式（支持一键切换智能规则调度 vs 直连全部/收藏/指定画廊列表）
    public var rotationSourceMode: RotationSourceMode = .smartRules {
        didSet {
            savePreference(rotationSourceMode.rawValue, forKey: "AuraWall.RotationSourceMode")
            syncServerStatusSnapshot()
            if !isLoadingPreferences && !isEnginePaused {
                scheduleRotationTimer()
            }
        }
    }

    /// 用户点击「轮播此列表」时锁定的动态画廊列表快照
    public var customRotationPlaylist: CustomRotationPlaylist? = nil {
        didSet {
            if !isInMemoryOnly && !isLoadingPreferences {
                if let pl = customRotationPlaylist, let data = try? JSONEncoder().encode(pl) {
                    UserDefaults.standard.set(data, forKey: "AuraWall.CustomRotationPlaylistJSON")
                } else {
                    UserDefaults.standard.removeObject(forKey: "AuraWall.CustomRotationPlaylistJSON")
                }
            }
            syncServerStatusSnapshot()
        }
    }

    /// 直连轮播模式（全部壁纸 / 我的收藏 / 指定画廊列表）下的自动更换间隔分钟数
    public var directRotationMinutes: Int = 30 {
        didSet {
            savePreference(directRotationMinutes, forKey: "AuraWall.DirectRotationMinutes")
            if !isLoadingPreferences && rotationSourceMode != .smartRules {
                scheduleRotationTimer()
            }
        }
    }

    /// 直连轮播模式下是否采用随机不重复抽图（false 则按最新入库顺序轮播）
    public var directRotationShuffle: Bool = true {
        didSet {
            savePreference(directRotationShuffle, forKey: "AuraWall.DirectRotationShuffle")
        }
    }

    /// 临时锁定状态（支持限时锁定或持续锁定直到手动解锁）
    public var isIndefinitelyLocked: Bool = false
    public var lockUntilDate: Date? = nil

    public var isWallpaperLocked: Bool {
        if isIndefinitelyLocked { return true }
        if let until = lockUntilDate {
            if Date() < until { return true }
        }
        return false
    }

    public var lockStatusDescription: String? {
        if isIndefinitelyLocked {
            return "已锁定当前壁纸（暂停自动更换）"
        }
        if let until = lockUntilDate, Date() < until {
            let mins = max(1, Int(ceil(until.timeIntervalSinceNow / 60.0)))
            if mins >= 60 {
                return String(format: "已临时锁定（剩余约 %.1f 小时）", Double(mins) / 60.0)
            }
            return "已临时锁定（剩余 \(mins) 分钟）"
        }
        return nil
    }

    public private(set) var activeRuleId: UUID? = nil
    public private(set) var activeTriggerReason: String = "初始化就绪"
    public private(set) var nextRotationDate: Date? = nil
    /// 每块屏幕 ID -> 当前应用的 WallpaperItem ID（统一模式下为全屏壁纸；多桌面独立模式下实时映射该屏幕当前激活桌面的壁纸）
    public internal(set) var activeScreenWallpapers: [String: UUID] = [:] {
        didSet { persistActiveScreenDesktopState() }
    }
    /// 每块屏幕 ID -> 最近一次应用的缩放填充模式（用于跨桌面空间及唤醒补刷时保持一致）
    public internal(set) var activeScreenScalingModes: [String: WallpaperScalingMode] = [:] {
        didSet { persistActiveScreenDesktopState() }
    }
    /// 多桌面空间独立模式下："<screenId>::<spaceNumber>" -> 当前分配给该桌面空间的 WallpaperItem ID
    public internal(set) var activeSpaceWallpapers: [String: UUID] = [:] {
        didSet { persistActiveScreenDesktopState() }
    }
    /// 多桌面空间独立模式下："<screenId>::<spaceNumber>" -> 该桌面空间的缩放填充模式
    public internal(set) var activeSpaceScalingModes: [String: WallpaperScalingMode] = [:] {
        didSet { persistActiveScreenDesktopState() }
    }
    /// 按显示器可读名称归档的最近壁纸与缩放模式（应对外接显示器/虚拟屏重启或重连后 NSScreenNumber 漂移）
    @ObservationIgnored internal var persistedWallpapersByScreenName: [String: UUID] = [:]
    @ObservationIgnored internal var persistedScalingByScreenName: [String: WallpaperScalingMode] = [:]
    /// 按 "<screenName>::<spaceStableKey>" 归档的多桌面空间独立壁纸映射（跨应用重启与显示器编号漂移稳定恢复）
    @ObservationIgnored internal var persistedSpaceWallpapersBySlot: [String: UUID] = [:]
    @ObservationIgnored internal var persistedSpaceScalingBySlot: [String: WallpaperScalingMode] = [:]
    @ObservationIgnored private var isBatchUpdatingDesktopState: Bool = false
    /// 用户是否主动点击了「恢复系统原生壁纸」（为 true 时启动与唤醒不自动挂载 AuraWall 桌面托底层，直至用户再次切图或开启轮播）
    public internal(set) var isDesktopReleasedToSystem: Bool = false {
        didSet { savePreference(isDesktopReleasedToSystem, forKey: "AuraWall.DesktopReleasedToSystem") }
    }

    /// 默认兜底池与全局交互偏好配置
    public var fallbackFollowAppearance: Bool = true {
        didSet { savePreference(fallbackFollowAppearance, forKey: "AuraWall.FallbackFollowAppearance") }
    }
    /// 默认兜底池与直连轮播模式下是否根据当前设备显示器分辨率自动过滤低清壁纸（4K 屏最低 2K、2K/1080P 屏最低 1080P、5K+ 屏最低 4K）
    public var enforceAdaptiveResolutionInRotation: Bool = true {
        didSet { savePreference(enforceAdaptiveResolutionInRotation, forKey: "AuraWall.EnforceAdaptiveResolutionInRotation") }
    }
    public var fallbackRotationMinutes: Int = 45 {
        didSet {
            savePreference(fallbackRotationMinutes, forKey: "AuraWall.FallbackRotationMinutes")
            if activeRuleId == nil { scheduleRotationTimer() }
        }
    }
    public var fallbackScalingMode: WallpaperScalingMode = .fill {
        didSet { savePreference(fallbackScalingMode.rawValue, forKey: "AuraWall.FallbackScalingMode") }
    }
    /// 桌面壁纸切换时的柔和渐变过渡动画档位（默认 0.45 秒柔和交叉渐变）
    public var transitionStyle: WallpaperTransitionStyle = .smooth {
        didSet {
            savePreference(transitionStyle.rawValue, forKey: "AuraWall.TransitionStyle")
            WallpaperApplier.shared.transitionStyle = transitionStyle
        }
    }
    /// 同一显示器下多个 macOS 桌面空间（Spaces）的壁纸管理策略（默认全空间统一，可开启每个桌面独立不同壁纸）
    public var desktopSpaceMode: DesktopSpaceWallpaperMode = .unifiedAcrossSpaces {
        didSet {
            guard desktopSpaceMode != oldValue else { return }
            savePreference(desktopSpaceMode.rawValue, forKey: "AuraWall.DesktopSpaceWallpaperMode")
            if !isLoadingPreferences {
                handleDesktopSpaceModeChanged(from: oldValue, to: desktopSpaceMode)
            }
        }
    }
    public var isIndependentSpaceWallpaperMode: Bool {
        desktopSpaceMode == .independentPerSpace
    }
    /// 切换 macOS 多桌面空间（Spaces）时自动检测并同步当前壁纸（统一模式下防止残留旧壁纸；独立模式下用于补刷各桌面调度中心缩略图）
    public var syncWallpaperAcrossSpaces: Bool = true {
        didSet {
            savePreference(syncWallpaperAcrossSpaces, forKey: "AuraWall.SyncWallpaperAcrossSpaces")
        }
    }
    public var batteryPowerSaverEnabled: Bool = true {
        didSet { savePreference(batteryPowerSaverEnabled, forKey: "AuraWall.BatteryPowerSaver") }
    }
    public var autoDetectClipboardLinks: Bool = true {
        didSet {
            savePreference(autoDetectClipboardLinks, forKey: "AuraWall.AutoDetectClipboard")
            if !isLoadingPreferences && !isInMemoryOnly {
                refreshClipboardDetection()
            }
        }
    }
    public var autoFetchMetadataOnSelect: Bool = true {
        didSet { savePreference(autoFetchMetadataOnSelect, forKey: "AuraWall.AutoFetchMetadataOnSelect") }
    }
    public var collectorServerPort: Int = Int(LocalCollectorServer.defaultPort) {
        didSet { savePreference(collectorServerPort, forKey: "AuraWall.CollectorServerPort") }
    }

    // MARK: - 本地 AI 视觉与二次元角色/作品 IP 识别多档位模型偏好与状态
    public var preferredAIModelTier: LocalAIModelTier = .camieV2 {
        didSet { savePreference(preferredAIModelTier.rawValue, forKey: "AuraWall.PreferredAIModelTier") }
    }
    public var characterConfidenceThreshold: Double = 0.50 {
        didSet {
            let clamped = min(0.75, max(0.35, characterConfidenceThreshold))
            if characterConfidenceThreshold != clamped {
                characterConfidenceThreshold = clamped
                return
            }
            savePreference(clamped, forKey: "AuraWall.CharacterConfidenceThreshold")
        }
    }
    public var autoReanalyzeAfterModelReady: Bool = true {
        didSet { savePreference(autoReanalyzeAfterModelReady, forKey: "AuraWall.AutoReanalyzeAfterModelReady") }
    }
    public private(set) var camieTaggerStatus: WDTaggerModelStatus = .notInstalled
    public private(set) var wdTaggerStatus: WDTaggerModelStatus = .notInstalled
    public private(set) var aestheticStyleStatus: WDTaggerModelStatus = .notInstalled
    public private(set) var batchReanalyzeTotalCount: Int = 0
    private var batchAnalysisTask: Task<Void, Never>?
    private var pendingAutoReanalyzeOnCamieInstall: Bool = false
    private var pendingAutoReanalyzeOnWDInstall: Bool = false

    // MARK: - 多站点原始凭证、多 P 采集策略与验证状态管理
    internal let isInMemoryOnly: Bool
    internal var isLoadingPreferences: Bool = false

    // MARK: - 图片元数据中心（默认本地记忆库 + 可选外部自部署 PostgreSQL 数据中心同步）
    public let metadataCenter: MetadataCenterService

    public var externalMetadataCenterEnabled: Bool = false {
        didSet {
            savePreference(externalMetadataCenterEnabled, forKey: "AuraWall.ExternalMetadataCenterEnabled")
            handleExternalMetadataConfigChanged()
        }
    }
    public var externalMetadataServerURL: String = "" {
        didSet {
            savePreference(externalMetadataServerURL, forKey: "AuraWall.ExternalMetadataServerURL")
            handleExternalMetadataConfigChanged()
        }
    }
    public var externalMetadataAPIToken: String = "" {
        didSet {
            savePreference(externalMetadataAPIToken, forKey: "AuraWall.ExternalMetadataAPIToken")
            handleExternalMetadataConfigChanged()
        }
    }
    public internal(set) var metadataCenterSyncState: MetadataCenterSyncState = .localOnly
    public internal(set) var metadataCenterFeedbackMessage: String? = nil
    public internal(set) var metadataCenterMemorizedCount: Int = 0
    public internal(set) var metadataCenterPendingOutboxCount: Int = 0
    public internal(set) var metadataCenterRemoteTotalCount: Int64 = 0
    public internal(set) var metadataCenterLastSyncDate: Date? = nil
    internal var metadataRemotePushDebounceTask: Task<Void, Never>? = nil
    internal var metadataPeriodicSyncTimer: Timer? = nil

    internal func savePreference(_ value: Any?, forKey key: String) {
        guard !isInMemoryOnly, !isLoadingPreferences else { return }
        UserDefaults.standard.set(value, forKey: key)
    }

    /// 将当前用户选择的界面外观主题同步应用到 NSApp 与所有活动管理窗口（不干扰桌面底层壁纸过渡层窗口与系统环境探测）
    public func applyAppAppearanceToRuntime() {
        guard !isInMemoryOnly else { return }
        let targetAppearance = appAppearanceMode.resolvedNSAppearance
        NSApp?.appearance = targetAppearance
        for win in NSApp?.windows ?? [] {
            guard win.level.rawValue >= NSWindow.Level.normal.rawValue || win.sheetParent != nil else {
                continue
            }
            if win.appearance?.name != targetAppearance?.name {
                win.appearance = targetAppearance
            }
            if win.canBecomeMain && win.sheetParent == nil && win.level == .normal {
                win.backgroundColor = AuraWallSurfaceColors.nsCanvasBackground
            }
            win.contentView?.needsDisplay = true
        }
        applyAppLogoToRuntime()
    }

    /// 将当前用户选择的品牌 Logo 配色实时同步到 macOS 程序坞（Dock）与应用切换器图标（纯内存 API 零破坏代码签名与 TCC）
    public func applyAppLogoToRuntime() {
        guard !isInMemoryOnly else { return }
        let isDarkInterface: Bool = {
            switch appAppearanceMode {
            case .dark:
                return true
            case .light:
                return false
            case .system:
                if let match = NSApp?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) {
                    return match == .darkAqua
                }
                return ContextMonitor.detectSystemAppearance() == .dark
            }
        }()
        let targetPalette = appLogoStyle.resolvedPalette(isDarkInterface: isDarkInterface)
        NSApp?.applicationIconImage = AuraWallBrandGraphics.appIconImage(palette: targetPalette)
    }

    public var pixivCookie: String = "" {
        didSet {
            savePreference(pixivCookie, forKey: "AuraWall.PixivCookie")
            handleCredentialInputMutated(for: .pixiv, rawValue: pixivCookie)
        }
    }
    public var pixivMultiPagePolicy: PixivMultiPagePolicy = .firstPageOnly {
        didSet { savePreference(pixivMultiPagePolicy.rawValue, forKey: "AuraWall.PixivMultiPagePolicy") }
    }
    public var wallhavenCredential: String = "" {
        didSet {
            savePreference(wallhavenCredential, forKey: "AuraWall.WallhavenCredential")
            if !isLoadingPreferences {
                wallhavenDiscoveredApiKey = ""
            }
            handleCredentialInputMutated(for: .wallhaven, rawValue: wallhavenCredential)
        }
    }
    public var wallhavenDiscoveredApiKey: String = "" {
        didSet { savePreference(wallhavenDiscoveredApiKey, forKey: "AuraWall.WallhavenDiscoveredApiKey") }
    }
    public var sauceNAOApiKey: String = "" {
        didSet {
            savePreference(sauceNAOApiKey, forKey: "AuraWall.SauceNAOApiKey")
            handleCredentialInputMutated(for: .sauceNAO, rawValue: sauceNAOApiKey)
        }
    }
    public var danbooruCredential: String = "" {
        didSet {
            savePreference(danbooruCredential, forKey: "AuraWall.DanbooruCredential")
            handleCredentialInputMutated(for: .danbooru, rawValue: danbooruCredential)
        }
    }
    public var moebooruCredential: String = "" {
        didSet {
            savePreference(moebooruCredential, forKey: "AuraWall.MoebooruCredential")
            handleCredentialInputMutated(for: .moebooru, rawValue: moebooruCredential)
        }
    }
    public var customBrowserUserAgent: String = "" {
        didSet { savePreference(customBrowserUserAgent, forKey: "AuraWall.CustomUserAgent") }
    }
    public private(set) var credentialValidations: [CredentialSite: CredentialValidationResult] = [:]

    /// 当前所有第三方站点鉴权与采集策略的线程安全快照
    public var currentSiteAuthBundle: SiteAuthBundle {
        SiteAuthBundle(
            pixivRaw: pixivCookie,
            pixivMultiPagePolicy: pixivMultiPagePolicy,
            isPixivPremium: credentialValidations[.pixiv]?.isPremiumAccount,
            wallhavenRaw: wallhavenCredential,
            wallhavenDiscoveredApiKey: wallhavenDiscoveredApiKey.isEmpty ? nil : wallhavenDiscoveredApiKey,
            sauceNAORaw: sauceNAOApiKey,
            danbooruRaw: danbooruCredential,
            danbooruAccountTier: credentialValidations[.danbooru]?.accountTier,
            moebooruRaw: moebooruCredential,
            customUserAgent: customBrowserUserAgent.isEmpty ? nil : customBrowserUserAgent
        )
    }

    // MARK: - 后台分析进度、缩略图预热进度、原站标签同步进度、网页采集服务与轻提示
    public private(set) var analyzingCount: Int = 0
    public private(set) var thumbnailPrewarmRemainingCount: Int = 0
    public private(set) var thumbnailPrewarmTotalCount: Int = 0
    public private(set) var metadataSyncRemainingCount: Int = 0
    public private(set) var isCollectorServerOnline: Bool = false
    public internal(set) var downloadTasks: [CollectDownloadTaskItem] = []
    public private(set) var upgradingWallpaperIds: Set<UUID> = []
    public private(set) var upgradingOriginalMatchIds: Set<UUID> = []
    public private(set) var restoringOverwriteWallpaperIds: Set<UUID> = []
    public private(set) var overwriteUndoStacksByWallpaperId: [UUID: [OriginalOverwriteUndoSnapshot]] = [:]
    public private(set) var metadataAdoptionUndoByWallpaperId: [UUID: MetadataAdoptionUndoSnapshot] = [:]
    public private(set) var detectedClipboardURL: URL? = nil
    public private(set) var toastMessage: String? = nil
    public private(set) var toastAction: ToastAction? = nil
    public private(set) var toastLeadingVisual: ToastLeadingVisual = .sparkle
    public private(set) var isToastHovered: Bool = false
    public private(set) var deletingWallpaperModes: [UUID: DeletingWallpaperVisualMode] = [:]
    public private(set) var recentlyRestoredWallpaperIds: Set<UUID> = []
    public private(set) var galleryLayoutAnimationRevision: UInt64 = 0
    public private(set) var wallpaperDeletionUndoStack: [WallpaperDeletionUndoBatch] = []
    @ObservationIgnored internal private(set) var lastTrashedItemURLs: [URL] = []
    @ObservationIgnored private var restoredHighlightClearTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var inFlightAnimatedDeletionTasks: [UUID: Task<Void, Never>] = [:]

    /// 当前是否存在可一键撤回的最近删除壁纸记录
    public var canUndoWallpaperDeletion: Bool {
        !wallpaperDeletionUndoStack.isEmpty
    }

    /// 单推荐模式的固定 20 张自动向前补齐分页与未审大容量储备池会话（翻回已审页 0ms 秒切、不足 20 张自动向前递补与懒审）
    public struct DiscoverFeedPaginationSession: Sendable {
        public static let fixedPageSize: Int = PersistedDiscoverBatch.fixedPageSize

        public var batchId: String?
        public var verifiedFlatCandidates: [RecommendationCandidate]
        public var currentPageIndex: Int = 0
        public var pendingUnverifiedPool: [RecommendationCandidate] = []
        public var auditContext: RecommendationService.PageVisualAuditContext? = nil
        public var accumulatedAnchors: [DuplicateDetectionService.VisualDedupAnchor] = []

        /// 按每页固定 20 张切片的已审页数组（任何删除或剔除后后续元素自动向前补齐）
        public var verifiedPages: [[RecommendationCandidate]] {
            get {
                PersistedDiscoverBatch.sliceIntoFixedPages(verifiedFlatCandidates, pageSize: Self.fixedPageSize)
            }
            set {
                verifiedFlatCandidates = PersistedDiscoverBatch.deduplicateOrderedCandidates(newValue.flatMap { $0 })
            }
        }

        public init(
            batchId: String? = nil,
            verifiedFlatCandidates: [RecommendationCandidate],
            currentPageIndex: Int = 0,
            pendingUnverifiedPool: [RecommendationCandidate] = [],
            auditContext: RecommendationService.PageVisualAuditContext? = nil,
            accumulatedAnchors: [DuplicateDetectionService.VisualDedupAnchor] = []
        ) {
            self.batchId = batchId
            self.verifiedFlatCandidates = PersistedDiscoverBatch.deduplicateOrderedCandidates(verifiedFlatCandidates)
            self.currentPageIndex = max(0, currentPageIndex)
            let verifiedKeys = Set(self.verifiedFlatCandidates.map(\.uniqueKey))
            self.pendingUnverifiedPool = PersistedDiscoverBatch.deduplicateOrderedCandidates(
                pendingUnverifiedPool.filter { !verifiedKeys.contains($0.uniqueKey) }
            )
            self.auditContext = auditContext
            self.accumulatedAnchors = accumulatedAnchors
        }

        public init(
            batchId: String? = nil,
            verifiedPages: [[RecommendationCandidate]] = [],
            currentPageIndex: Int = 0,
            pendingUnverifiedPool: [RecommendationCandidate] = [],
            auditContext: RecommendationService.PageVisualAuditContext? = nil,
            accumulatedAnchors: [DuplicateDetectionService.VisualDedupAnchor] = []
        ) {
            self.init(
                batchId: batchId,
                verifiedFlatCandidates: verifiedPages.flatMap { $0 },
                currentPageIndex: currentPageIndex,
                pendingUnverifiedPool: pendingUnverifiedPool,
                auditContext: auditContext,
                accumulatedAnchors: accumulatedAnchors
            )
        }
    }

    // MARK: - 灵感推荐（每日特辑 30天锁定、猜你喜欢 7天、以图寻觅 1天持久化与固定 20 张分页）状态
    public let discoverPersistence: DiscoverPersistenceService
    public var discoverFeedMode: DiscoverFeedMode = .dailyDigest
    public var discoverFilterAI: Bool = true {
        didSet {
            savePreference(discoverFilterAI, forKey: "AuraWall.DiscoverFilterAI")
            if !isLoadingPreferences {
                handleLocalDiscoverFilterChanged()
            }
        }
    }
    /// 是否仅限横屏/适配显示器画幅（默认 false：允许高质量竖版佳作入场并醒目标注；开启 true 时本地即时重排分页仅展示横屏桌面壁纸）
    public var discoverMatchScreenAspect: Bool = false {
        didSet {
            savePreference(discoverMatchScreenAspect, forKey: "AuraWall.DiscoverLandscapeOnlyV2")
            if !isLoadingPreferences {
                handleLocalDiscoverFilterChanged()
            }
        }
    }
    /// 是否允许召回并展示性感擦边 / R-18 分级佳作（位于应用设置中心，默认 true 平时开启；关闭时本地 0ms 即时隐藏受限卡片并自动向前补齐分页，绝不破坏已持久化特辑）
    public var discoverAllowNSFW: Bool = true {
        didSet {
            savePreference(discoverAllowNSFW, forKey: "AuraWall.DiscoverAllowNSFWV1")
            if !isLoadingPreferences {
                handleLocalDiscoverFilterChanged()
            }
        }
    }

    // MARK: - 本地图库 R-18 隐私隐藏、关窗自锁、Touch ID 保护与轮播独立门禁

    /// 当前会话是否在本地图库中临时显示 R-18 壁纸（纯内存会话态：冷启动与关闭主管理窗口退回菜单栏后台时自动恢复 false，防止忘关）
    public private(set) var showLocalR18InGallery: Bool = false
    /// 是否允许本地 R-18 壁纸参与桌面自动轮播（默认 false，与图库临时显示彻底解耦）
    public private(set) var allowLocalR18InRotation: Bool = false {
        didSet {
            savePreference(allowLocalR18InRotation, forKey: "AuraWall.AllowLocalR18InRotationV1")
        }
    }
    /// 解锁本地 R-18 显示、开启 R-18 轮播或关闭保护锁本身时是否要求 macOS Touch ID / 系统密码验证（默认 false）
    public private(set) var requireAuthForLocalR18: Bool = false {
        didSet {
            savePreference(requireAuthForLocalR18, forKey: "AuraWall.RequireAuthForLocalR18V1")
        }
    }
    /// 可注入的系统身份鉴权器（默认调用 macOS LocalAuthentication Touch ID / 系统密码；供离线单元测试确定性模拟鉴权通过或拒绝）
    @ObservationIgnored public var biometricAuthenticator: (@Sendable (String) async -> Bool)? = nil
    @ObservationIgnored private var privacyWindowCloseObserver: NSObjectProtocol? = nil
    /// 后台轻量内容分级校准剩余待处理张数
    public private(set) var ratingCalibrationRemainingCount: Int = 0
    @ObservationIgnored private var inFlightRatingCalibrationIds = Set<UUID>()
    @ObservationIgnored private var ratingCalibrationTask: Task<Void, Never>? = nil
    /// 后台轻量视觉焦点静默校准剩余待处理张数
    public private(set) var focalCalibrationRemainingCount: Int = 0
    @ObservationIgnored private var inFlightFocalCalibrationIds = Set<UUID>()
    @ObservationIgnored private var focalCalibrationTask: Task<Void, Never>? = nil
    @ObservationIgnored private var focalPointResetGeneration: UInt64 = 0
    /// 画廊或当前页面正在执行手动刷新时的短暂视觉反馈标志
    public private(set) var isRefreshingLibraryView: Bool = false
    /// 设置中心手动点击刷新时递增的修订号（驱动缓存大小等局部统计同步更新）
    public private(set) var settingsRefreshRevision: UInt64 = 0
    @ObservationIgnored private var refreshResetTask: Task<Void, Never>? = nil
    public var discoverPopularityStrategy: DiscoverPopularityStrategy = .hallOfFame {
        didSet {
            savePreference(discoverPopularityStrategy.rawValue, forKey: "AuraWall.DiscoverPopularityStrategy")
            // 仅作用于下一次新生成批次（如「猜你喜欢」换一批或次日新特辑），绝不重刷破坏已持久化的当前批次
        }
    }
    public var isDismissedPixivRecommendTip: Bool = false {
        didSet { savePreference(isDismissedPixivRecommendTip, forKey: "AuraWall.DismissedPixivRecommendTip") }
    }
    /// 是否启用每日定时在后台静默生成新一期「灵感推荐」并预缓存缩略图（点开即有完整数据）
    public var discoverAutoRefreshEnabled: Bool = true {
        didSet {
            savePreference(discoverAutoRefreshEnabled, forKey: "AuraWall.DiscoverAutoRefreshEnabled")
            if !isLoadingPreferences && !isInMemoryOnly {
                scheduleDiscoverAutoRefreshTimer()
            }
        }
    }
    /// 每日定时后台更新时刻（一天内的分钟数 0...1439，默认 08:30 = 510）
    public var discoverAutoRefreshMinuteOfDay: Int = 510 {
        didSet {
            let clamped = max(0, min(1439, discoverAutoRefreshMinuteOfDay))
            if discoverAutoRefreshMinuteOfDay != clamped {
                discoverAutoRefreshMinuteOfDay = clamped
                return
            }
            savePreference(clamped, forKey: "AuraWall.DiscoverAutoRefreshMinuteOfDay")
            if !isLoadingPreferences && !isInMemoryOnly {
                scheduleDiscoverAutoRefreshTimer()
            }
        }
    }
    /// 推荐列表每页固定容量（统一锁定为 20 张，不足 20 张自动向前补齐）
    public var discoverDailyTargetCount: Int = PersistedDiscoverBatch.fixedPageSize {
        didSet {
            if discoverDailyTargetCount != PersistedDiscoverBatch.fixedPageSize {
                discoverDailyTargetCount = PersistedDiscoverBatch.fixedPageSize
                return
            }
            savePreference(PersistedDiscoverBatch.fixedPageSize, forKey: "AuraWall.DiscoverDailyTargetCount")
        }
    }
    /// 后台生成推荐时是否同步静默预缓存网格缩略图（默认开启，实现打开瞬间零骨架屏秒出图）
    public var discoverPrewarmThumbnails: Bool = true {
        didSet { savePreference(discoverPrewarmThumbnails, forKey: "AuraWall.DiscoverPrewarmThumbnails") }
    }
    public internal(set) var discoverNextScheduledDate: Date? = nil
    public var discoverFocusedClusterId: String? = nil {
        didSet {
            if oldValue != discoverFocusedClusterId && !isLoadingPreferences {
                handleLocalDiscoverFilterChanged()
            }
        }
    }
    /// 三大推荐模式在有效期内的历史持久化批次列表（按时间倒序：最新在前）
    public internal(set) var discoverHistoryByMode: [DiscoverFeedMode: [PersistedDiscoverBatch]] = [:]
    /// 各推荐模式当前正在查看的历史批次 ID
    public internal(set) var activeBatchIdByMode: [DiscoverFeedMode: String] = [:]
    public internal(set) var isDiscoverHistoryLoaded: Bool = false
    public internal(set) var isAutoToppingUpDiscoverPage: Bool = false
    public internal(set) var dailyDigestSnapshot: DailyDigestSnapshot? = nil
    public internal(set) var forYouCandidates: [RecommendationCandidate] = []
    public internal(set) var similarSeedDescriptor: SeedWallpaperDescriptor? = nil
    public internal(set) var similarSeedCandidates: [RecommendationCandidate] = []
    public var similarSeedHistoryStack: [SeedWallpaperDescriptor] = []
    public var similarExploreFocusMode: SimilarExploreFocusMode = .comprehensive
    public var similarActiveAnchorTags: Set<String>? = nil
    public var isShowingLocalSimilarStrip: Bool = true
    @ObservationIgnored internal var hasExplicitlyEnteredSimilarDropzone: Bool = false
    public internal(set) var isAnalyzingExternalSeed: Bool = false
    public internal(set) var discoverTasteProfile: UserTasteProfile? = nil
    public internal(set) var recommendationFeedback: RecommendationFeedbackStore = RecommendationFeedbackStore()
    public internal(set) var discoverPaginationByMode: [DiscoverFeedMode: DiscoverFeedPaginationSession] = [:]
    public internal(set) var isAuditingNextDiscoverPage: Bool = false
    public internal(set) var isDiscoverLoading: Bool = false
    /// 标识当前加载是否仅为后台每日定时静默预热（已有可读快照时不清空当前视图，主动检索则为 false 并立即清空旧列表）
    public internal(set) var isSilentDiscoverPrewarming: Bool = false
    public internal(set) var discoverErrorMessage: String? = nil
    @ObservationIgnored internal var discoverActiveRequestToken: UUID = UUID()
    /// 可注入的推荐召回测试钩子（仅供离线单元测试确定性模拟网络检索过程与结果）
    @ObservationIgnored public var discoverRecallOverrideForTesting: (@MainActor (DiscoverFeedMode) async -> RecommendationService.FinalizedRecommendationBatch)? = nil
    public internal(set) var collectingCandidateKeys: Set<String> = []
    public internal(set) var collectedWallpaperIdByCandidateKey: [String: UUID] = [:]
    /// 灵感推荐工作台内当前聚焦的图片预览目标（支持推荐卡片网格、以图寻觅本地相似存量栏、当前灵感种子与投放台快选种子）
    public enum DiscoverPreviewSelection: Equatable, Sendable {
        case candidate(String)       // 推荐候选 uniqueKey
        case localSimilar(UUID)      // 以图寻觅：顶部本地图库相似存量壁纸 ID
        case currentSeed             // 以图寻觅：顶部当前灵感种子缩略图
        case dropzoneQuickSeed(UUID) // 以图寻觅：投放台底部本地图库快选种子壁纸 ID
    }

    public internal(set) var activeTrialSession: DesktopTrialSession? = nil
    public internal(set) var isPreparingTrialKey: String? = nil
    public var inspectingDiscoverCandidate: RecommendationCandidate? = nil
    public var discoverPreviewSelection: DiscoverPreviewSelection? = nil
    public internal(set) var discoverKeyboardScrollToken: UInt64 = 0
    @ObservationIgnored internal var discoverFetchTask: Task<Void, Never>? = nil
    @ObservationIgnored internal var discoverTopUpTask: Task<Void, Never>? = nil
    @ObservationIgnored internal var discoverAutoRefreshTimer: Timer? = nil
    @ObservationIgnored internal var discoverMaintenanceTimer: Timer? = nil
    @ObservationIgnored internal var discoverWakeObserver: NSObjectProtocol? = nil
    @ObservationIgnored internal var dailyRefreshPageCursor: Int = 0
    @ObservationIgnored internal var forYouPageCursor: Int = 1
    @ObservationIgnored internal var similarSeedPageCursor: Int = 0
    @ObservationIgnored internal var similarSeedBridgeTask: Task<Void, Never>? = nil

    // 画廊过滤、排序与侧边栏聚合统计的高速内存缓存（消除主线程近两千张壁纸的重复过滤重排）
    internal var libraryContentRevision: UInt64 = 0
    private(set) var randomSortRevision: UInt64 = 0

    private struct FilteredGalleryCacheKey: Equatable {
        let contentRevision: UInt64
        let modelMutationSeq: UInt64
        let totalCount: Int
        let section: SidebarSection
        let filter: SmartFilterCriteria
        let sortOrder: SortOrder
        let randomRevision: UInt64
        let activeDesktopIds: Set<UUID>
        let albumEntryCount: Int
        let showLocalR18: Bool
    }

    /// 当前画廊上下文下的采集/溯源来源分布统计快照（供顶部「来源」筛选菜单实时展示张数）
    public struct SourceFilterContextCounts: Equatable {
        public let totalCount: Int
        public let localUnlinkedCount: Int
        public let linkedWebTotalCount: Int
        public let byPlatform: [WallpaperSourcePlatform: Int]
    }

    private struct SourceContextCacheKey: Equatable {
        let contentRevision: UInt64
        let modelMutationSeq: UInt64
        let totalCount: Int
        let section: SidebarSection
        let filterWithoutSource: SmartFilterCriteria
        let activeDesktopIds: Set<UUID>
        let albumEntryCount: Int
        let showLocalR18: Bool
    }

    private struct LibraryStatsSnapshot {
        let key: (UInt64, UInt64, Int, Bool)
        let availableCount: Int
        let favoritesCount: Int
        let recentWebCount: Int
        let blockedCount: Int
        let sourceCounts: [WallpaperSourcePlatform: Int]
        let styleCounts: [WallpaperStyleCategory: Int]
        let subfolderCountsByFolder: [UUID: [(name: String, count: Int)]]
    }

    @ObservationIgnored private var cachedFilteredKey: FilteredGalleryCacheKey?
    @ObservationIgnored private var cachedFilteredResult: [WallpaperItem] = []
    @ObservationIgnored private var cachedStatsSnapshot: LibraryStatsSnapshot?
    @ObservationIgnored private var cachedSourceContextKey: SourceContextCacheKey?
    @ObservationIgnored private var cachedSourceContextCounts: SourceFilterContextCounts?
    @ObservationIgnored internal var cachedDiscoverOwnedLookup: (revision: UInt64, count: Int, map: [String: UUID], validIds: Set<UUID>)?
    @ObservationIgnored private var backgroundThumbnailPrewarmTask: Task<Void, Never>?

    private var folderMonitor: FolderMonitor?
    private var collectorServer: LocalCollectorServer?
    private var rotationTimer: Timer?
    private var sequentialCursor: Int = 0
    private var randomSeedMap: [UUID: Int] = [:]
    private var toastDismissTask: Task<Void, Never>?
    private var appActiveObserver: NSObjectProtocol?
    @ObservationIgnored internal let overwriteBackupRootURL: URL
    @ObservationIgnored private let shouldPersistOverwriteManifest: Bool

    // MARK: - 初始化与引导

    public init(
        inMemoryOnly: Bool = false,
        customMetadataCenter: MetadataCenterService? = nil,
        customDiscoverPersistence: DiscoverPersistenceService? = nil,
        customOverwriteBackupDirectory: URL? = nil
    ) {
        self.isInMemoryOnly = inMemoryOnly
        if let customOverwriteBackupDirectory {
            self.overwriteBackupRootURL = customOverwriteBackupDirectory
            self.shouldPersistOverwriteManifest = true
        } else if inMemoryOnly {
            self.overwriteBackupRootURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("AuraWall_InMemoryOverwriteBackups_\(UUID().uuidString)", isDirectory: true)
            self.shouldPersistOverwriteManifest = false
        } else {
            self.overwriteBackupRootURL = StorageService.shared.overwriteBackupDirectory
            self.shouldPersistOverwriteManifest = true
        }
        self.contextMonitor = ContextMonitor(inMemoryOnly: inMemoryOnly)
        if let customMetadataCenter {
            self.metadataCenter = customMetadataCenter
        } else if inMemoryOnly {
            self.metadataCenter = MetadataCenterService.makeInMemoryForTesting()
        } else {
            self.metadataCenter = MetadataCenterService.shared
        }
        if let customDiscoverPersistence {
            self.discoverPersistence = customDiscoverPersistence
        } else if inMemoryOnly {
            self.discoverPersistence = DiscoverPersistenceService.makeInMemoryForTesting()
        } else {
            self.discoverPersistence = DiscoverPersistenceService.shared
        }
        let schema = Schema([
            WallpaperItem.self,
            AlbumItem.self,
            SourceFolderItem.self,
            ScheduleRuleItem.self
        ])
        let config: ModelConfiguration
        if inMemoryOnly {
            config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        } else {
            let dbURL = StorageService.shared.appSupportDirectory.appendingPathComponent("AuraWallStore.sqlite")
            config = ModelConfiguration(schema: schema, url: dbURL)
        }

        do {
            self.modelContainer = try ModelContainer(for: schema, configurations: [config])
        } catch {
            // 数据库结构变更兜底内存容器防止启动崩溃
            self.modelContainer = try! ModelContainer(
                for: schema,
                configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)]
            )
        }

        if !inMemoryOnly {
            self.loadUserPreferences()
            self.applyAppAppearanceToRuntime()
        }
        self.reloadAllDataFromStore()
        if self.shouldPersistOverwriteManifest {
            self.loadAndPruneOverwriteUndoManifest()
        }

        if !inMemoryOnly {
            self.bootstrapFirstLaunchExperienceIfNeeded()
            self.upgradeExistingLibraryPlatformInferences()
            self.upgradeExistingLibraryContentRatings()
            self.bootstrapMetadataCenterIntegration()
            self.migrateAndRecalibrateV1ContentRatingsIfNeeded()
            self.bootstrapDiscoverRecommendations()
            self.setupAIModelsStatusSubscription()
            self.setupFolderMonitoring()
            self.setupPrivacyWindowLifecycleObserver()
            self.setupEnvironmentAndRuleEngine()
            self.setupLocalCollectorServer()
            self.resumePendingImageAnalyses()
            self.startBackgroundThumbnailPrewarm()
            self.startBackgroundPlatformMetadataSync()
            self.scheduleSilentFocalPointCalibrationIfNeeded()
            self.refreshClipboardDetection()
        } else {
            self.refreshMetadataCenterObservableStats()
            self.camieTaggerStatus = CamieTaggerService.isModelInstalledOnDisk
                ? .ready(diskSizeBytes: 835_000_000, isLoadedInMemory: false)
                : .notInstalled
            self.wdTaggerStatus = WDTaggerService.isModelInstalledOnDisk
                ? .ready(diskSizeBytes: 286_600_000, isLoadedInMemory: false)
                : .notInstalled
            self.aestheticStyleStatus = AnimeQualityAndStyleService.isSuiteInstalledOnDisk
                ? .ready(diskSizeBytes: 331_432_000, isLoadedInMemory: false)
                : .notInstalled
        }
    }

    private func loadUserPreferences() {
        isLoadingPreferences = true
        defer { isLoadingPreferences = false }

        let defaults = UserDefaults.standard
        if let rawAppearance = defaults.string(forKey: "AuraWall.AppAppearanceMode"),
           let parsedAppearance = AppAppearanceMode(rawValue: rawAppearance) {
            appAppearanceMode = parsedAppearance
        }
        if let rawLogoStyle = defaults.string(forKey: "AuraWall.AppLogoStyle"),
           let parsedLogoStyle = AppLogoStyle(rawValue: rawLogoStyle) {
            appLogoStyle = parsedLogoStyle
        }
        if defaults.object(forKey: "AuraWall.FallbackFollowAppearance") != nil {
            fallbackFollowAppearance = defaults.bool(forKey: "AuraWall.FallbackFollowAppearance")
        }
        if defaults.object(forKey: "AuraWall.EnforceAdaptiveResolutionInRotation") != nil {
            enforceAdaptiveResolutionInRotation = defaults.bool(forKey: "AuraWall.EnforceAdaptiveResolutionInRotation")
        }
        if let mins = defaults.object(forKey: "AuraWall.FallbackRotationMinutes") as? Int {
            fallbackRotationMinutes = mins
        }
        if let rawScale = defaults.string(forKey: "AuraWall.FallbackScalingMode"),
           let mode = WallpaperScalingMode(rawValue: rawScale) {
            fallbackScalingMode = mode
        }
        if let rawTransition = defaults.string(forKey: "AuraWall.TransitionStyle"),
           let style = WallpaperTransitionStyle(rawValue: rawTransition) {
            transitionStyle = style
        }
        WallpaperApplier.shared.transitionStyle = transitionStyle
        if let rawSpaceMode = defaults.string(forKey: "AuraWall.DesktopSpaceWallpaperMode"),
           let parsedSpaceMode = DesktopSpaceWallpaperMode(rawValue: rawSpaceMode) {
            desktopSpaceMode = parsedSpaceMode
        }
        if defaults.object(forKey: "AuraWall.SyncWallpaperAcrossSpaces") != nil {
            syncWallpaperAcrossSpaces = defaults.bool(forKey: "AuraWall.SyncWallpaperAcrossSpaces")
        }
        if defaults.object(forKey: "AuraWall.BatteryPowerSaver") != nil {
            batteryPowerSaverEnabled = defaults.bool(forKey: "AuraWall.BatteryPowerSaver")
        }
        if defaults.object(forKey: "AuraWall.AutoDetectClipboard") != nil {
            autoDetectClipboardLinks = defaults.bool(forKey: "AuraWall.AutoDetectClipboard")
        }
        if defaults.object(forKey: "AuraWall.AutoFetchMetadataOnSelect") != nil {
            autoFetchMetadataOnSelect = defaults.bool(forKey: "AuraWall.AutoFetchMetadataOnSelect")
        }
        if let savedPort = defaults.object(forKey: "AuraWall.CollectorServerPort") as? Int,
           (1024...65535).contains(savedPort) {
            collectorServerPort = savedPort
        }
        if let rawTier = defaults.string(forKey: "AuraWall.PreferredAIModelTier"),
           let tier = LocalAIModelTier(rawValue: rawTier) {
            preferredAIModelTier = tier
        } else if defaults.object(forKey: "AuraWall.PreferCoreMLModel") != nil {
            let legacyPrefer = defaults.bool(forKey: "AuraWall.PreferCoreMLModel")
            preferredAIModelTier = legacyPrefer ? .camieV2 : .nativeVisionOnly
        }
        if let savedThresh = defaults.object(forKey: "AuraWall.CharacterConfidenceThreshold") as? Double,
           savedThresh.isFinite {
            characterConfidenceThreshold = min(0.75, max(0.35, savedThresh))
        }
        if defaults.object(forKey: "AuraWall.AutoReanalyzeAfterModelReady") != nil {
            autoReanalyzeAfterModelReady = defaults.bool(forKey: "AuraWall.AutoReanalyzeAfterModelReady")
        }
        if defaults.object(forKey: "AuraWall.SidebarStylesExpanded") != nil {
            isSidebarStylesExpanded = defaults.bool(forKey: "AuraWall.SidebarStylesExpanded")
        }
        if let savedCollapsedIds = defaults.stringArray(forKey: "AuraWall.CollapsedSidebarFolderIds") {
            collapsedSidebarFolderIds = Set(savedCollapsedIds.compactMap(UUID.init(uuidString:)))
        }
        if let rawStrict = defaults.string(forKey: "AuraWall.DuplicateScanStrictness"),
           let strict = DuplicateScanStrictness(rawValue: rawStrict) {
            duplicateScanStrictness = strict
        }
        if let rawPref = defaults.string(forKey: "AuraWall.DuplicateStoragePreference"),
           let pref = DuplicateStoragePreference(rawValue: rawPref) {
            duplicateStoragePreference = pref
        }
        if let rawDisp = defaults.string(forKey: "AuraWall.DuplicateDisposalPolicy"),
           let disp = DuplicateDisposalPolicy(rawValue: rawDisp) {
            duplicateDisposalPolicy = disp
        }
        if let savedIgnoredPairs = defaults.stringArray(forKey: "AuraWall.IgnoredDuplicatePairKeys") {
            ignoredDuplicatePairKeys = Set(savedIgnoredPairs)
        }
        if let savedIgnoredExt = defaults.stringArray(forKey: "AuraWall.MergedIgnoredExternalRecords") {
            mergedIgnoredExternalRecords = Set(savedIgnoredExt)
        }
        if defaults.object(forKey: "AuraWall.DiscoverFilterAI") != nil {
            discoverFilterAI = defaults.bool(forKey: "AuraWall.DiscoverFilterAI")
        }
        if defaults.object(forKey: "AuraWall.DiscoverLandscapeOnlyV2") != nil {
            discoverMatchScreenAspect = defaults.bool(forKey: "AuraWall.DiscoverLandscapeOnlyV2")
        }
        if defaults.object(forKey: "AuraWall.DiscoverAllowNSFWV1") != nil {
            discoverAllowNSFW = defaults.bool(forKey: "AuraWall.DiscoverAllowNSFWV1")
        }
        if defaults.object(forKey: "AuraWall.AllowLocalR18InRotationV1") != nil {
            allowLocalR18InRotation = defaults.bool(forKey: "AuraWall.AllowLocalR18InRotationV1")
        }
        if defaults.object(forKey: "AuraWall.RequireAuthForLocalR18V1") != nil {
            requireAuthForLocalR18 = defaults.bool(forKey: "AuraWall.RequireAuthForLocalR18V1")
        }
        if let savedPopRaw = defaults.string(forKey: "AuraWall.DiscoverPopularityStrategy"),
           let parsedStrategy = DiscoverPopularityStrategy(rawValue: savedPopRaw) {
            discoverPopularityStrategy = parsedStrategy
        }
        if defaults.object(forKey: "AuraWall.DismissedPixivRecommendTip") != nil {
            isDismissedPixivRecommendTip = defaults.bool(forKey: "AuraWall.DismissedPixivRecommendTip")
        }
        if defaults.object(forKey: "AuraWall.DiscoverAutoRefreshEnabled") != nil {
            discoverAutoRefreshEnabled = defaults.bool(forKey: "AuraWall.DiscoverAutoRefreshEnabled")
        }
        if let savedMinute = defaults.object(forKey: "AuraWall.DiscoverAutoRefreshMinuteOfDay") as? Int {
            discoverAutoRefreshMinuteOfDay = max(0, min(1439, savedMinute))
        }
        discoverDailyTargetCount = PersistedDiscoverBatch.fixedPageSize
        if defaults.object(forKey: "AuraWall.DiscoverPrewarmThumbnails") != nil {
            discoverPrewarmThumbnails = defaults.bool(forKey: "AuraWall.DiscoverPrewarmThumbnails")
        }

        isEnginePaused = defaults.bool(forKey: "AuraWall.EnginePaused")
        isDesktopReleasedToSystem = defaults.bool(forKey: "AuraWall.DesktopReleasedToSystem")
        if let wpMapData = defaults.data(forKey: "AuraWall.ActiveScreenWallpapersJSON"),
           let rawMap = try? JSONDecoder().decode([String: String].self, from: wpMapData) {
            var restored: [String: UUID] = [:]
            for (k, v) in rawMap {
                if let id = UUID(uuidString: v) { restored[k] = id }
            }
            activeScreenWallpapers = restored
        }
        if let wpNameData = defaults.data(forKey: "AuraWall.ActiveScreenWallpapersByNameJSON"),
           let rawNameMap = try? JSONDecoder().decode([String: String].self, from: wpNameData) {
            var restoredByName: [String: UUID] = [:]
            for (k, v) in rawNameMap {
                if let id = UUID(uuidString: v) { restoredByName[k] = id }
            }
            persistedWallpapersByScreenName = restoredByName
        }
        if let scaleMapData = defaults.data(forKey: "AuraWall.ActiveScreenScalingModesJSON"),
           let rawScaleMap = try? JSONDecoder().decode([String: String].self, from: scaleMapData) {
            var restoredScales: [String: WallpaperScalingMode] = [:]
            for (k, v) in rawScaleMap {
                if let mode = WallpaperScalingMode(rawValue: v) { restoredScales[k] = mode }
            }
            activeScreenScalingModes = restoredScales
        }
        if let scaleNameData = defaults.data(forKey: "AuraWall.ActiveScreenScalingByNameJSON"),
           let rawScaleNameMap = try? JSONDecoder().decode([String: String].self, from: scaleNameData) {
            var restoredScalesByName: [String: WallpaperScalingMode] = [:]
            for (k, v) in rawScaleNameMap {
                if let mode = WallpaperScalingMode(rawValue: v) { restoredScalesByName[k] = mode }
            }
            persistedScalingByScreenName = restoredScalesByName
        }
        if let spaceWpData = defaults.data(forKey: "AuraWall.ActiveSpaceWallpapersBySlotJSON"),
           let rawSpaceWpMap = try? JSONDecoder().decode([String: String].self, from: spaceWpData) {
            var restoredSpaceWps: [String: UUID] = [:]
            for (k, v) in rawSpaceWpMap {
                if let id = UUID(uuidString: v) { restoredSpaceWps[k] = id }
            }
            persistedSpaceWallpapersBySlot = restoredSpaceWps
        }
        if let spaceScaleData = defaults.data(forKey: "AuraWall.ActiveSpaceScalingBySlotJSON"),
           let rawSpaceScaleMap = try? JSONDecoder().decode([String: String].self, from: spaceScaleData) {
            var restoredSpaceScales: [String: WallpaperScalingMode] = [:]
            for (k, v) in rawSpaceScaleMap {
                if let mode = WallpaperScalingMode(rawValue: v) { restoredSpaceScales[k] = mode }
            }
            persistedSpaceScalingBySlot = restoredSpaceScales
        }
        if let rawRotMode = defaults.string(forKey: "AuraWall.RotationSourceMode"),
           let rotMode = RotationSourceMode(rawValue: rawRotMode) {
            rotationSourceMode = rotMode
        }
        if let plData = defaults.data(forKey: "AuraWall.CustomRotationPlaylistJSON"),
           let savedPl = try? JSONDecoder().decode(CustomRotationPlaylist.self, from: plData) {
            customRotationPlaylist = savedPl
        }
        if let directMins = defaults.object(forKey: "AuraWall.DirectRotationMinutes") as? Int,
           directMins > 0 {
            directRotationMinutes = directMins
        }
        if defaults.object(forKey: "AuraWall.DirectRotationShuffle") != nil {
            directRotationShuffle = defaults.bool(forKey: "AuraWall.DirectRotationShuffle")
        }
        pixivCookie = defaults.string(forKey: "AuraWall.PixivCookie") ?? ""
        if let rawPolicy = defaults.string(forKey: "AuraWall.PixivMultiPagePolicy"),
           let policy = PixivMultiPagePolicy(rawValue: rawPolicy) {
            pixivMultiPagePolicy = policy
        }
        wallhavenCredential = defaults.string(forKey: "AuraWall.WallhavenCredential") ?? ""
        wallhavenDiscoveredApiKey = defaults.string(forKey: "AuraWall.WallhavenDiscoveredApiKey") ?? ""
        sauceNAOApiKey = defaults.string(forKey: "AuraWall.SauceNAOApiKey") ?? ""
        danbooruCredential = defaults.string(forKey: "AuraWall.DanbooruCredential") ?? ""
        moebooruCredential = defaults.string(forKey: "AuraWall.MoebooruCredential") ?? ""
        customBrowserUserAgent = defaults.string(forKey: "AuraWall.CustomUserAgent") ?? ""
        externalMetadataCenterEnabled = defaults.bool(forKey: "AuraWall.ExternalMetadataCenterEnabled")
        externalMetadataServerURL = defaults.string(forKey: "AuraWall.ExternalMetadataServerURL") ?? ""
        externalMetadataAPIToken = defaults.string(forKey: "AuraWall.ExternalMetadataAPIToken") ?? ""

        if let valData = defaults.data(forKey: "AuraWall.CredentialValidationsJSON"),
           let savedMap = try? JSONDecoder().decode([String: CredentialValidationResult].self, from: valData) {
            var restored: [CredentialSite: CredentialValidationResult] = [:]
            for (k, v) in savedMap {
                if let site = CredentialSite(rawValue: k) {
                    restored[site] = v
                }
            }
            credentialValidations = restored
        }

        // 确保已有输入但尚无验证缓存的站点具有初始本地解析状态
        for site in CredentialSite.allCases {
            let raw = rawCredential(for: site)
            if raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                credentialValidations[site] = .unconfigured
            } else if credentialValidations[site] == nil || credentialValidations[site]?.state == .checking {
                credentialValidations[site] = buildLocalPendingStatus(for: site, rawValue: raw)
            }
        }

        // 对旧版已验证通过但尚未探测 Pixiv Premium 会员标识或 Danbooru 账号等级的历史凭证，后台静默无感升级补齐
        if !isInMemoryOnly {
            let needsPixivTierRefresh = !pixivCookie.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && credentialValidations[.pixiv]?.state == .valid
                && credentialValidations[.pixiv]?.isPremiumAccount == nil
            let needsDanbooruTierRefresh = !danbooruCredential.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && credentialValidations[.danbooru]?.state == .valid
                && credentialValidations[.danbooru]?.accountTier == nil
            if needsPixivTierRefresh || needsDanbooruTierRefresh {
                Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 800_000_000)
                    guard let self = self, !self.isInMemoryOnly else { return }
                    if needsPixivTierRefresh {
                        self.validateSiteCredential(.pixiv, silentToast: true)
                    }
                    if needsDanbooruTierRefresh {
                        self.validateSiteCredential(.danbooru, silentToast: true)
                    }
                }
            }
        }
    }

    public func reloadAllDataFromStore() {
        let wpDesc = FetchDescriptor<WallpaperItem>(sortBy: [SortDescriptor(\.createdAt, order: .reverse)])
        self.wallpapers = (try? modelContext.fetch(wpDesc)) ?? []

        let albumDesc = FetchDescriptor<AlbumItem>(sortBy: [SortDescriptor(\.sortOrder), SortDescriptor(\.createdAt)])
        self.albums = (try? modelContext.fetch(albumDesc)) ?? []

        let folderDesc = FetchDescriptor<SourceFolderItem>(sortBy: [SortDescriptor(\.displayName)])
        self.watchedFolders = (try? modelContext.fetch(folderDesc)) ?? []

        let ruleDesc = FetchDescriptor<ScheduleRuleItem>(sortBy: [SortDescriptor(\.priority), SortDescriptor(\.createdAt)])
        self.rules = (try? modelContext.fetch(ruleDesc)) ?? []
        bumpLibraryContentRevision()
        syncServerStatusSnapshot()
    }

    internal func bumpLibraryContentRevision() {
        libraryContentRevision &+= 1
        cachedFilteredKey = nil
        cachedStatsSnapshot = nil
        cachedDiscoverOwnedLookup = nil
    }

    /// 后台静默补齐图库中所有缺失的磁盘网格缩略图（前景滚动时自动让路，完成后任意位置滚动均 100% 命中本地小图）
    public func startBackgroundThumbnailPrewarm(force: Bool = false) {
        guard force || !isInMemoryOnly else { return }
        let items = wallpapers
            .filter { !$0.isGlobalBlocked }
            .map { ThumbnailCache.PrewarmItem(fileURL: $0.fileURL, fileHash: $0.fileHash) }
        guard !items.isEmpty else {
            thumbnailPrewarmRemainingCount = 0
            thumbnailPrewarmTotalCount = 0
            return
        }

        backgroundThumbnailPrewarmTask?.cancel()
        backgroundThumbnailPrewarmTask = Task { @MainActor [weak self] in
            _ = await ThumbnailCache.shared.prewarmDiskThumbnails(for: items) { [weak self] remaining, totalMissing in
                Task { @MainActor [weak self] in
                    guard let self = self else { return }
                    self.thumbnailPrewarmRemainingCount = remaining
                    self.thumbnailPrewarmTotalCount = remaining == 0 ? 0 : totalMissing
                }
            }
        }
    }

    private func syncServerStatusSnapshot() {
        collectorServer?.updateStatusSnapshot(
            wallpaperCount: availableWallpaperCount,
            activeRuleName: activeRotationSourceTitle
        )
    }

    internal func saveStore() {
        try? modelContext.save()
        reloadAllDataFromStore()
    }

    /// 首次启动与真实图库自动接入引导：移除早期程序化演示假图，自动绑定用户本地真实壁纸目录并预置规则
    private func bootstrapFirstLaunchExperienceIfNeeded() {
        let realLibraryPath = "/Users/eve/Library/CloudStorage/OneDrive-个人/图片"
        let migrationKey = "AuraWall.HasMigratedRealLibraryV2"

        if !UserDefaults.standard.bool(forKey: migrationKey) {
            UserDefaults.standard.set(true, forKey: migrationKey)

            // 清理早期生成的 8 张程序化圆球演示假图，避免污染用户真实壁纸库
            let demoItems = wallpapers.filter { $0.filePath.contains("精选艺术演示集") }
            if !demoItems.isEmpty {
                for demo in demoItems {
                    modelContext.delete(demo)
                }
                let demoDir = StorageService.shared.managedLibraryDirectory.appendingPathComponent("精选艺术演示集")
                try? FileManager.default.removeItem(at: demoDir)
                saveStore()
            }

            // 若用户的本地 OneDrive 图片库存在且尚未绑定，自动绑定为实时监听目录
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: realLibraryPath, isDirectory: &isDir), isDir.boolValue {
                let stdPath = URL(fileURLWithPath: realLibraryPath).standardizedFileURL.path
                if !watchedFolders.contains(where: { $0.folderPath == stdPath }) {
                    let folder = SourceFolderItem(
                        displayName: "OneDrive · 图片库",
                        folderPath: stdPath,
                        isEnabled: true,
                        includeSubfolders: true,
                        mapSubfolderToTag: true
                    )
                    modelContext.insert(folder)
                    saveStore()
                }
            }
        }

        let ruleInitKey = "AuraWall.HasBootstrappedRulesV2"
        if !UserDefaults.standard.bool(forKey: ruleInitKey) {
            UserDefaults.standard.set(true, forKey: ruleInitKey)
            if rules.isEmpty {
                let templates = RuleEngine.builtInRuleTemplates()
                let selectedIndices = [2, 0, 1]
                for (rank, tplIdx) in selectedIndices.enumerated() where tplIdx < templates.count {
                    let rule = templates[tplIdx].builder(rank * 10)
                    if tplIdx == 2 {
                        rule.isEnabled = false
                    }
                    modelContext.insert(rule)
                }
                saveStore()
            }
        }

        _ = migrateExistingRulesAdaptiveResolutionIfNeeded()
    }

    /// 一次性平滑升级迁移：将早期版本默认创建时 `enforceResolutionCheck == false` 的存量规则升级为默认开启设备分辨率自适应过滤（仅执行一次，后续尊重用户手动关闭选择）
    @discardableResult
    public func migrateExistingRulesAdaptiveResolutionIfNeeded(
        defaults: UserDefaults = .standard
    ) -> Int {
        let migrationKey = "AuraWall.HasMigratedAdaptiveResolutionFilterV1"
        guard !defaults.bool(forKey: migrationKey) else { return 0 }
        defaults.set(true, forKey: migrationKey)

        var updatedCount = 0
        for rule in rules where !rule.enforceResolutionCheck {
            rule.enforceResolutionCheck = true
            updatedCount += 1
        }
        if updatedCount > 0 {
            saveStore()
        }
        return updatedCount
    }

    // MARK: - 画廊动态过滤计算

    public var activeRule: ScheduleRuleItem? {
        guard let id = activeRuleId else { return nil }
        return rules.first(where: { $0.id == id })
    }

    public var activeDesktopWallpaperIds: Set<UUID> {
        if isIndependentSpaceWallpaperMode {
            return Set(activeScreenWallpapers.values).union(activeSpaceWallpapers.values)
        }
        return Set(activeScreenWallpapers.values)
    }

    /// 当前正在主屏幕或第一块屏幕上使用的壁纸对象（未解锁显示本地 R-18 且未允许轮播 R-18 时自动回避受限壁纸）
    public var primaryActiveWallpaper: WallpaperItem? {
        if let firstScreen = environment.screens.first,
           let wpId = activeScreenWallpapers[firstScreen.id],
           let found = wallpapers.first(where: { $0.id == wpId }),
           (isWallpaperVisibleInLocalLibrary(found) || allowLocalR18InRotation) {
            return found
        }
        if let anyId = activeScreenWallpapers.values.first,
           let found = wallpapers.first(where: { $0.id == anyId }),
           (isWallpaperVisibleInLocalLibrary(found) || allowLocalR18InRotation) {
            return found
        }
        return wallpapers.first(where: { !$0.isGlobalBlocked && isWallpaperVisibleInLocalLibrary($0) })
    }

    /// 供右侧详情检视面板在未显式点选画廊卡片时回退展示的壁纸（多屏环境下优先匹配 AuraWall 主管理窗口当前所在显示器的壁纸，避免内外屏图片不一致）
    public var inspectorFallbackWallpaper: WallpaperItem? {
        if let app = NSApp {
            let hostWindow = app.mainWindow
                ?? app.keyWindow
                ?? app.windows.first(where: { $0.isVisible && $0.canBecomeMain && $0.level == .normal })
            if let winScreen = hostWindow?.screen {
                let num = (winScreen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
                let matchedInfo = environment.screens.first { info in
                    if let n = num, info.id == "\(n)_\(winScreen.localizedName)" { return true }
                    return info.localizedName == winScreen.localizedName
                }
                if let scInfo = matchedInfo,
                   let wpId = activeScreenWallpapers[scInfo.id],
                   let found = wallpapers.first(where: { $0.id == wpId && !$0.isGlobalBlocked && isWallpaperVisibleInLocalLibrary($0) }) {
                    return found
                }
            }
        }
        if let primary = primaryActiveWallpaper, isWallpaperVisibleInLocalLibrary(primary) {
            return primary
        }
        return wallpapers.first(where: { !$0.isGlobalBlocked && isWallpaperVisibleInLocalLibrary($0) })
    }

    public var selectedWallpaper: WallpaperItem? {
        guard let id = selectedWallpaperId else { return nil }
        guard let found = wallpapers.first(where: { $0.id == id }) else { return nil }
        return isWallpaperVisibleInLocalLibrary(found) ? found : nil
    }

    /// 当前左侧导航是否处于画廊网格浏览分区（排除灵感推荐、智能规则、网页采集、重复图片合并与设置中心）
    public var isInGallerySection: Bool {
        switch selectedSection {
        case .discover, .rulesEngine, .webCollector, .duplicateMerger, .settings:
            return false
        default:
            return true
        }
    }

    /// 当前画廊可见列表中处于显式选中状态的壁纸（若未选中任何卡片或选中项已被当前筛选排除则返回 nil）
    public var activeGallerySelectedWallpaper: WallpaperItem? {
        guard isInGallerySection, let selectedId = selectedWallpaperId else { return nil }
        return filteredWallpapers.first(where: { $0.id == selectedId })
    }

    /// 当前画廊 `LazyVGrid` 实时生效的每行列数（随窗口宽度、检视栏显隐、`− / +` 卡片缩放与画幅筛选即时同步）
    public var activeGalleryGridColumnCount: Int {
        let width = measuredGalleryGridInnerWidth > 1 ? measuredGalleryGridInnerWidth : 1024
        return QuickLookPreviewCoordinator.adaptiveGridColumnCount(
            containerWidth: width,
            minItemWidth: CGFloat(effectiveGridCardMinWidth),
            spacing: 16
        )
    }

    /// 在当前画廊可见网格中按二维方向（↑ 上一行同列 / ↓ 下一行同列 / ← 左一张 / → 右一张）框选壁纸并触发视口跟随滚动
    @discardableResult
    public func navigateGallerySelection(
        direction: QuickLookPreviewCoordinator.ArrowNavigationDirection
    ) -> WallpaperItem? {
        guard isInGallerySection else { return nil }
        let list = filteredWallpapers
        guard !list.isEmpty,
              let currentId = selectedWallpaperId,
              let currentIndex = list.firstIndex(where: { $0.id == currentId }),
              let targetIndex = QuickLookPreviewCoordinator.computeGridNavigationIndex(
                  currentIndex: currentIndex,
                  itemCount: list.count,
                  columns: activeGalleryGridColumnCount,
                  direction: direction
              ) else {
            return nil
        }
        let nextItem = list[targetIndex]
        selectedWallpaperId = nextItem.id
        keyboardScrollTargetToken &+= 1
        return nextItem
    }

    /// 在当前画廊可见列表中按步长（-1 上一张 / +1 下一张）移动选中壁纸并触发视口跟随信号
    @discardableResult
    public func selectAdjacentWallpaperInGallery(step: Int) -> WallpaperItem? {
        guard isInGallerySection, step != 0 else { return nil }
        let list = filteredWallpapers
        guard !list.isEmpty,
              let currentId = selectedWallpaperId,
              let currentIndex = list.firstIndex(where: { $0.id == currentId }) else {
            return nil
        }
        let targetIndex = currentIndex + step
        guard list.indices.contains(targetIndex) else { return nil }
        let nextItem = list[targetIndex]
        selectedWallpaperId = nextItem.id
        keyboardScrollTargetToken &+= 1
        return nextItem
    }

    // MARK: - 画廊卡片比例与列宽动态联动（跟随顶部尺寸比例筛选与左侧子目录画幅）

    /// 当前画廊应当呈现的目标单一画幅比例模式（nil 表示多比例混合模式）
    public var activeGalleryAspectMode: AspectCategory? {
        if galleryFilter.aspectCategories.count == 1,
           let single = galleryFilter.aspectCategories.first {
            return single
        }
        if galleryFilter.aspectCategories.isEmpty,
           case .folderSubgroup(_, let subName) = selectedSection {
            let lower = subName.lowercased()
            if lower.contains("21") || lower.contains("宽") || lower.contains("ultrawide") {
                return .ultrawide
            }
            if lower.contains("竖") || lower.contains("portrait") {
                return .portrait
            }
            if lower.contains("头像") || lower.contains("avatar") || lower.contains("square") {
                return .square
            }
        }
        return nil
    }

    /// 画廊卡片实时宽高比（点击 21:9 变修长带鱼屏、点击竖屏变 2:3 完整立绘、点击方图变 1:1）
    public var galleryCardAspectRatio: CGFloat {
        switch activeGalleryAspectMode {
        case .standardLandscape:
            return 16.0 / 9.0
        case .ultrawide:
            return 21.0 / 9.0
        case .portrait:
            return 2.0 / 3.0
        case .square:
            return 1.0
        case nil:
            return 16.0 / 10.0
        }
    }

    /// 根据当前卡片宽高比智能调节网格单列基准宽度（超宽屏卡片自动加宽，竖屏/方图自动紧凑）
    public var effectiveGridCardMinWidth: Double {
        switch activeGalleryAspectMode {
        case .ultrawide:
            return min(520, gridCardMinWidth * 1.32)
        case .portrait:
            return max(145, gridCardMinWidth * 0.78)
        case .square:
            return max(150, gridCardMinWidth * 0.84)
        case .standardLandscape, nil:
            return gridCardMinWidth
        }
    }

    /// 根据左侧边栏分区与顶部多维筛选栏实时计算可见壁纸列表（带响应式依赖感知与结果缓存，避免无关状态刷新时主线程重排全库）
    public var filteredWallpapers: [WallpaperItem] {
        let section = selectedSection
        let filter = galleryFilter
        let order = sortOrder
        let rev = libraryContentRevision
        let randRev = randomSortRevision
        let allItems = wallpapers
        let relevantActiveIds: Set<UUID> = (section == .activeOnDesktop) ? activeDesktopWallpaperIds : []
        let albumCount: Int = {
            if case .album(let albumId) = section {
                return albums.first(where: { $0.id == albumId })?.wallpaperIds.count ?? 0
            }
            return 0
        }()

        let cacheKey = FilteredGalleryCacheKey(
            contentRevision: rev,
            modelMutationSeq: WallpaperItem.globalMutationSequence,
            totalCount: allItems.count,
            section: section,
            filter: filter,
            sortOrder: order,
            randomRevision: randRev,
            activeDesktopIds: relevantActiveIds,
            albumEntryCount: albumCount,
            showLocalR18: showLocalR18InGallery
        )
        if let existingKey = cachedFilteredKey, existingKey == cacheKey {
            return cachedFilteredResult
        }

        var base = baseWallpapers(for: section, from: allItems, activeDesktopIds: relevantActiveIds)

        if !filter.isEmpty {
            base = base.filter { $0.matches(criteria: filter) }
        }

        let sortedResult: [WallpaperItem]
        switch order {
        case .newest:
            // reloadAllDataFromStore 默认已按 createdAt 降序取出，若元素 <= 1 或已有序则直接免排（避免空集合触发 1..<0 Range 越界）
            var alreadyOrdered = true
            if base.count > 1 {
                for i in 1..<base.count where base[i - 1].createdAt < base[i].createdAt {
                    alreadyOrdered = false
                    break
                }
            }
            sortedResult = alreadyOrdered ? base : base.sorted { $0.createdAt > $1.createdAt }
        case .highestRes:
            sortedResult = base.sorted {
                (Int64($0.pixelWidth) * Int64($0.pixelHeight)) > (Int64($1.pixelWidth) * Int64($1.pixelHeight))
            }
        case .titleAZ:
            sortedResult = base.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case .random:
            sortedResult = base.sorted { (randomSeedMap[$0.id] ?? $0.id.hashValue) < (randomSeedMap[$1.id] ?? $1.id.hashValue) }
        }

        cachedFilteredKey = cacheKey
        cachedFilteredResult = sortedResult
        return sortedResult
    }

    public func reshuffleRandomSort() {
        var map: [UUID: Int] = [:]
        for wp in wallpapers {
            map[wp.id] = Int.random(in: Int.min...Int.max)
        }
        randomSeedMap = map
        randomSortRevision &+= 1
        sortOrder = .random
    }

    /// 单趟计算并缓存全库侧边栏徽章与子文件夹统计，避免侧边栏重绘时对全库重复遍历 7~8 遍
    private var currentStatsSnapshot: LibraryStatsSnapshot {
        let rev = libraryContentRevision
        let allItems = wallpapers
        let showR18 = showLocalR18InGallery
        let key = (rev, WallpaperItem.globalMutationSequence, allItems.count, showR18)
        if let cached = cachedStatsSnapshot, cached.key == key {
            return cached
        }

        var available = 0
        var favs = 0
        var web = 0
        var blocked = 0
        var sources: [WallpaperSourcePlatform: Int] = [:]
        var styles: [WallpaperStyleCategory: Int] = [:]
        var folderSubRaw: [UUID: [String: Int]] = [:]

        for wp in allItems {
            if !showR18 && wp.isR18 {
                continue
            }
            if wp.isGlobalBlocked {
                blocked += 1
                continue
            }
            available += 1
            if wp.isFavorite { favs += 1 }
            if wp.sourcePlatform != .local { web += 1 }
            sources[wp.sourcePlatform, default: 0] += 1
            styles[wp.styleCategory, default: 0] += 1

            if let fId = wp.sourceFolderId {
                for tag in wp.tags where tag.source == .folder {
                    folderSubRaw[fId, default: [:]][tag.name, default: 0] += 1
                }
            }
        }

        var sortedSubfolders: [UUID: [(name: String, count: Int)]] = [:]
        for (fId, counts) in folderSubRaw {
            sortedSubfolders[fId] = counts
                .map { (name: $0.key, count: $0.value) }
                .sorted { lhs, rhs in
                    if lhs.count != rhs.count { return lhs.count > rhs.count }
                    return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
                }
        }

        let snap = LibraryStatsSnapshot(
            key: key,
            availableCount: available,
            favoritesCount: favs,
            recentWebCount: web,
            blockedCount: blocked,
            sourceCounts: sources,
            styleCounts: styles,
            subfolderCountsByFolder: sortedSubfolders
        )
        cachedStatsSnapshot = snap
        return snap
    }

    public var availableWallpaperCount: Int { currentStatsSnapshot.availableCount }
    public var favoriteWallpaperCount: Int { currentStatsSnapshot.favoritesCount }
    public var recentWebWallpaperCount: Int { currentStatsSnapshot.recentWebCount }
    public var localUnlinkedWallpaperCount: Int { currentStatsSnapshot.sourceCounts[.local] ?? 0 }
    public var blockedWallpaperCount: Int { currentStatsSnapshot.blockedCount }
    public var platformWallpaperCounts: [WallpaperSourcePlatform: Int] { currentStatsSnapshot.sourceCounts }

    /// 判断指定壁纸在当前本地图库隐私设置下是否允许展示
    public func isWallpaperVisibleInLocalLibrary(_ item: WallpaperItem) -> Bool {
        showLocalR18InGallery || !item.isR18
    }

    private func baseWallpapers(
        for section: SidebarSection,
        from allItems: [WallpaperItem],
        activeDesktopIds: Set<UUID>
    ) -> [WallpaperItem] {
        let showR18 = showLocalR18InGallery
        func visible(_ wp: WallpaperItem) -> Bool {
            showR18 || !wp.isR18
        }

        switch section {
        case .discover, .allWallpapers, .rulesEngine, .webCollector, .duplicateMerger, .settings:
            return allItems.filter { !$0.isGlobalBlocked && visible($0) }
        case .favorites:
            return allItems.filter { $0.isFavorite && !$0.isGlobalBlocked && visible($0) }
        case .recentWeb:
            return allItems.filter { $0.sourcePlatform != .local && !$0.isGlobalBlocked && visible($0) }
        case .activeOnDesktop:
            return allItems.filter { activeDesktopIds.contains($0.id) && visible($0) }
        case .blocked:
            return allItems.filter { $0.isGlobalBlocked && visible($0) }
        case .style(let styleCat):
            return allItems.filter { $0.styleCategory == styleCat && !$0.isGlobalBlocked && visible($0) }
        case .album(let albumId):
            if let album = albums.first(where: { $0.id == albumId }) {
                let set = Set(album.wallpaperIds)
                return allItems.filter { set.contains($0.id) && !$0.isGlobalBlocked && visible($0) }
            }
            return []
        case .folder(let folderId):
            return allItems.filter { $0.sourceFolderId == folderId && !$0.isGlobalBlocked && visible($0) }
        case .folderSubgroup(let folderId, let subName):
            return allItems.filter { wp in
                wp.sourceFolderId == folderId &&
                !wp.isGlobalBlocked &&
                visible(wp) &&
                wp.tags.contains(where: { $0.source == .folder && $0.name == subName })
            }
        }
    }

    /// 统计当前分区与其余筛选条件下的各采集来源壁纸数（忽略 sourcePlatforms 自身过滤，供顶部「来源」菜单展示）
    public var currentContextSourceCounts: SourceFilterContextCounts {
        let section = selectedSection
        var filterWithoutSource = galleryFilter
        filterWithoutSource.sourcePlatforms.removeAll()

        // 快速通路：全部壁纸分区且无其他筛选约束时，直接 O(1) 复用全库聚合快照
        if section == .allWallpapers && filterWithoutSource.isEmpty {
            let snap = currentStatsSnapshot
            return SourceFilterContextCounts(
                totalCount: snap.availableCount,
                localUnlinkedCount: snap.sourceCounts[.local] ?? 0,
                linkedWebTotalCount: snap.recentWebCount,
                byPlatform: snap.sourceCounts
            )
        }

        let allItems = wallpapers
        let relevantActiveIds: Set<UUID> = (section == .activeOnDesktop) ? activeDesktopWallpaperIds : []
        let albumCount: Int = {
            if case .album(let albumId) = section {
                return albums.first(where: { $0.id == albumId })?.wallpaperIds.count ?? 0
            }
            return 0
        }()
        let cacheKey = SourceContextCacheKey(
            contentRevision: libraryContentRevision,
            modelMutationSeq: WallpaperItem.globalMutationSequence,
            totalCount: allItems.count,
            section: section,
            filterWithoutSource: filterWithoutSource,
            activeDesktopIds: relevantActiveIds,
            albumEntryCount: albumCount,
            showLocalR18: showLocalR18InGallery
        )
        if let existingKey = cachedSourceContextKey,
           existingKey == cacheKey,
           let cached = cachedSourceContextCounts {
            return cached
        }

        var candidates = baseWallpapers(for: section, from: allItems, activeDesktopIds: relevantActiveIds)
        if !filterWithoutSource.isEmpty {
            candidates = candidates.filter { $0.matches(criteria: filterWithoutSource) }
        }

        var byPlatform: [WallpaperSourcePlatform: Int] = [:]
        var webTotal = 0
        for wp in candidates {
            byPlatform[wp.sourcePlatform, default: 0] += 1
            if wp.sourcePlatform != .local {
                webTotal += 1
            }
        }

        // 若当前停留在「采集入库图」，菜单中的「本地（未关联出处）」点击后会自动切回全部壁纸并保留其余条件，因此按切回后的真实匹配数提示
        let localCount: Int
        if section == .recentWeb {
            if filterWithoutSource.isEmpty {
                localCount = localUnlinkedWallpaperCount
            } else {
                localCount = allItems.filter {
                    !$0.isGlobalBlocked &&
                    isWallpaperVisibleInLocalLibrary($0) &&
                    $0.sourcePlatform == .local &&
                    $0.matches(criteria: filterWithoutSource)
                }.count
            }
        } else {
            localCount = byPlatform[.local] ?? 0
        }

        let result = SourceFilterContextCounts(
            totalCount: candidates.count,
            localUnlinkedCount: localCount,
            linkedWebTotalCount: webTotal,
            byPlatform: byPlatform
        )
        cachedSourceContextKey = cacheKey
        cachedSourceContextCounts = result
        return result
    }

    /// 设置或切换画廊的采集来源筛选（若在「采集入库图」分区下点选「本地（未关联出处）」，自动平滑切回「全部壁纸」分区）
    public func applySourcePlatformFilter(_ platforms: Set<WallpaperSourcePlatform>) {
        if platforms == [.local] && selectedSection == .recentWeb {
            selectedSection = .allWallpapers
        }
        galleryFilter.sourcePlatforms = platforms
    }

    /// 一键跳转到全部壁纸并筛选所有尚未关联原站出处的本地壁纸
    public func showUnlinkedLocalWallpapers() {
        selectedSection = .allWallpapers
        var filter = SmartFilterCriteria()
        filter.sourcePlatforms = [.local]
        galleryFilter = filter
    }

    /// 统计每个监听目录下的子文件夹分类及图片数量（供左侧边栏展开直达）
    public func subfolderCounts(for folderId: UUID) -> [(name: String, count: Int)] {
        currentStatsSnapshot.subfolderCountsByFolder[folderId] ?? []
    }

    /// 统计各样式分类下的可用壁纸数量（供左侧导航边栏徽章显示）
    public var styleCounts: [WallpaperStyleCategory: Int] {
        currentStatsSnapshot.styleCounts
    }

    // MARK: - 图库导入、生成演示集与异步分析

    /// 一键生成并导入内置 8 张多色系 4K/超宽/竖屏演示壁纸
    public func importBuiltInDemoWallpapers(applyFirstToDesktop: Bool = false, silent: Bool = false) {
        let generated = DemoWallpaperGenerator.generateDemoWallpapers()
        var newlyAdded = 0
        let existingHashes = Set(wallpapers.map(\.fileHash))

        for (url, spec) in generated {
            guard let (hash, size) = try? StorageService.shared.computeFastFileHash(for: url),
                  !existingHashes.contains(hash) else { continue }

            let analysis = ImageAnalyzer.performSyncAnalysis(
                at: url,
                sourcePlatform: .local,
                hintTags: spec.presetTags
            )
            var tags = spec.presetTags.map { WallpaperTagEntry(name: $0, source: .manual) }
            if let vTags = analysis?.visionTags {
                tags.append(contentsOf: vTags)
            }

            let item = WallpaperItem(
                title: spec.title,
                filePath: url.path,
                fileHash: hash,
                fileSizeBytes: size,
                storageType: .managed,
                pixelWidth: analysis?.pixelWidth ?? spec.width,
                pixelHeight: analysis?.pixelHeight ?? spec.height,
                primaryHex: analysis?.primaryHex ?? "#2B303C",
                paletteHexList: analysis?.paletteHexList ?? ["#2B303C"],
                standardColor: analysis?.standardColor ?? .blue,
                brightness: analysis?.brightness ?? .neutral,
                warmth: analysis?.warmth ?? .neutral,
                styleCategory: spec.presetStyle,
                tags: tags,
                isAnalyzed: true,
                focalPointX: analysis?.focalPointX,
                focalPointY: analysis?.focalPointY,
                sourcePlatform: .local
            )
            modelContext.insert(item)
            newlyAdded += 1
        }

        if newlyAdded > 0 {
            saveStore()
            memorizeWallpapersMetadata(wallpapers)
            if !silent {
                showToast("已生成并导入 \(newlyAdded) 张精选 4K 演示壁纸")
            }
            if applyFirstToDesktop, let first = wallpapers.first {
                applyWallpaperManually(first)
            }
        } else if !silent {
            showToast("演示壁纸集已在图库中")
        }
    }

    /// 导入拖拽或文件选择器选中的散图/文件夹至托管图库
    public func importURLsToManagedLibrary(_ urls: [URL]) {
        Task { @MainActor in
            var imageURLs: [URL] = []
            for url in urls {
                var isDir: ObjCBool = false
                if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) {
                    if isDir.boolValue {
                        imageURLs.append(contentsOf: StorageService.shared.scanImageFiles(in: url, includeSubfolders: true))
                    } else if StorageService.shared.isSupportedImageFile(url) {
                        imageURLs.append(url)
                    }
                }
            }

            guard !imageURLs.isEmpty else {
                showToast("未发现支持的图片文件")
                return
            }

            var existingHashes = Set(wallpapers.map(\.fileHash))
            var newlyInserted: [WallpaperItem] = []
            var reusedMetadataCount = 0

            for srcURL in imageURLs {
                guard let (hash, size) = try? StorageService.shared.computeFastFileHash(for: srcURL) else { continue }
                if existingHashes.contains(hash) { continue }

                // 如果文件已经在托管目录下则原位纳管，否则复制到托管目录
                let managedRoot = StorageService.shared.managedLibraryDirectory.standardizedFileURL.path
                let finalURL: URL
                if srcURL.standardizedFileURL.path.hasPrefix(managedRoot) {
                    finalURL = srcURL
                } else {
                    guard let copied = try? StorageService.shared.copyToManagedLibrary(from: srcURL) else { continue }
                    finalURL = copied
                }

                let dims = StorageService.shared.readImageDimensions(at: finalURL) ?? (1920, 1080)
                let title = srcURL.deletingPathExtension().lastPathComponent
                let inferred = StorageService.inferPlatformMetadata(forFileURL: srcURL)
                var initialTags: [WallpaperTagEntry] = []
                if let inlineTags = inferred?.inlineTags {
                    initialTags.append(contentsOf: inlineTags.map { WallpaperTagEntry(name: $0, source: .web) })
                }
                let cleanArtworkId = (inferred?.artworkId.isEmpty == false) ? inferred?.artworkId : nil
                let initialRating: WallpaperContentRating? = ImageAnalyzer.containsExplicitR18TagOrFolderSignal(
                    tags: initialTags.map(\.name),
                    filePath: srcURL.path
                ) ? .r18 : nil

                let item = WallpaperItem(
                    title: title,
                    filePath: finalURL.path,
                    fileHash: hash,
                    contentHash: hash,
                    fileSizeBytes: size,
                    storageType: .managed,
                    pixelWidth: dims.width,
                    pixelHeight: dims.height,
                    styleCategory: (inferred?.platform == .pixiv || inferred?.platform == .konachan) ? .anime : .other,
                    tags: initialTags,
                    isAnalyzed: false,
                    contentRating: initialRating,
                    sourcePlatform: inferred?.platform ?? .local,
                    sourcePageUrl: inferred?.pageUrl,
                    originalTitle: inferred?.extractedOriginalTitle,
                    authorName: inferred?.extractedAuthorName,
                    artworkId: cleanArtworkId
                )

                // 按纯内容指纹查询元数据中心：即使更改了目录或文件名，命中即秒级恢复全套附属信息
                if let remembered = metadataCenter.record(forContentHash: hash) {
                    remembered.apply(to: item, additiveMergeWithLocal: false)
                    reusedMetadataCount += 1
                } else if WallpaperMetadataRecord.hasValuableMetadata(item) {
                    memorizeWallpaperMetadata(item)
                }

                modelContext.insert(item)
                existingHashes.insert(hash)
                newlyInserted.append(item)
            }

            if !newlyInserted.isEmpty {
                saveStore()
                let pendingAnalysis = newlyInserted.filter { !$0.isAnalyzed }
                if !pendingAnalysis.isEmpty {
                    enqueueAnalysis(for: pendingAnalysis)
                }
                if newlyInserted.contains(where: { $0.artworkId != nil && !$0.isMetadataFetched }) {
                    startBackgroundPlatformMetadataSync()
                }
                startBackgroundThumbnailPrewarm()

                if reusedMetadataCount == newlyInserted.count {
                    showToast("已导入 \(newlyInserted.count) 张壁纸（全部直接关联已有附属信息，免重复识别）")
                } else if reusedMetadataCount > 0 {
                    showToast("已导入 \(newlyInserted.count) 张壁纸（已直接关联 \(reusedMetadataCount) 张，其余后台识别中...）")
                } else {
                    showToast("已导入 \(newlyInserted.count) 张壁纸，后台智能识别中...")
                }
            } else {
                showToast("所选图片已存在于图库中（已自动跳过重复项）")
            }
        }
    }

    private func resumePendingImageAnalyses() {
        let pendingFullAnalysis = wallpapers.filter { !$0.isAnalyzed }
        if !pendingFullAnalysis.isEmpty {
            enqueueAnalysis(for: pendingFullAnalysis)
        }

        let hasCapableR18Model = CamieTaggerService.isModelInstalledOnDisk || WDTaggerService.isModelInstalledOnDisk
        if hasCapableR18Model {
            let pendingRatingOnly = wallpapers.filter {
                $0.isAnalyzed && !$0.hasEvaluatedContentRating && !$0.isGlobalBlocked
            }
            if !pendingRatingOnly.isEmpty {
                enqueueFastContentRatingEvaluation(for: pendingRatingOnly)
            }
        }
    }

    private func enqueueAnalysis(for items: [WallpaperItem], isFullLibraryReanalyze: Bool = false) {
        let candidates = items.filter { !inFlightAnalysisIds.contains($0.id) }
        guard !candidates.isEmpty else { return }

        struct AnalysisJob: Sendable {
            let id: UUID
            let fileURL: URL
            let platform: WallpaperSourcePlatform
            let hintTags: [String]
        }

        var jobs: [AnalysisJob] = []
        for item in candidates {
            inFlightAnalysisIds.insert(item.id)
            // 仅把非 AI 视觉标签（手动、目录、原站标签）作为辅助提示词，防止历史旧视觉标签自我强化污染
            let cleanHints = item.tags
                .filter { $0.source == .manual || $0.source == .folder || $0.source == .web }
                .map(\.name)
            jobs.append(AnalysisJob(
                id: item.id,
                fileURL: item.fileURL,
                platform: item.sourcePlatform,
                hintTags: cleanHints
            ))
        }
        analyzingCount += jobs.count
        if isFullLibraryReanalyze {
            batchReanalyzeTotalCount = analyzingCount
        }

        let selectedTier = preferredAIModelTier
        let charThresh = characterConfidenceThreshold

        // 后台流式批量执行色彩、角色/作品 IP 识别与场景分流，每满 24 张批量写库一次，彻底消除主线程高频 save 卡顿
        let workerTask = Task.detached(priority: .utility) { [weak self] in
            let batchSize = 24
            var cursor = 0

            while cursor < jobs.count {
                if Task.isCancelled {
                    let remainingSlice = Array(jobs[cursor..<jobs.count])
                    await MainActor.run { [weak self] in
                        guard let self = self else { return }
                        for job in remainingSlice {
                            self.inFlightAnalysisIds.remove(job.id)
                        }
                        self.analyzingCount = max(0, self.analyzingCount - remainingSlice.count)
                        if self.analyzingCount == 0 {
                            self.batchReanalyzeTotalCount = 0
                        }
                    }
                    break
                }

                let end = min(cursor + batchSize, jobs.count)
                let slice = Array(jobs[cursor..<end])
                cursor = end

                var batchResults: [(UUID, ImageAnalysisResult?)] = []
                batchResults.reserveCapacity(slice.count)

                await withTaskGroup(of: (UUID, ImageAnalysisResult?).self) { group in
                    for job in slice {
                        group.addTask {
                            let res = await ImageAnalyzer.shared.analyzeImage(
                                at: job.fileURL,
                                sourcePlatform: job.platform,
                                hintTags: job.hintTags,
                                preferredTier: selectedTier,
                                characterThreshold: charThresh
                            )
                            return (job.id, res)
                        }
                    }
                    for await pair in group {
                        batchResults.append(pair)
                    }
                }

                let finalBatch = batchResults
                await MainActor.run { [weak self] in
                    guard let self = self else { return }
                    let lookup = Dictionary(self.wallpapers.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

                    var analyzedItems: [WallpaperItem] = []
                    var newlyFlaggedR18 = false
                    for (itemId, maybeRes) in finalBatch {
                        self.inFlightAnalysisIds.remove(itemId)
                        self.analyzingCount = max(0, self.analyzingCount - 1)
                        guard let res = maybeRes, let target = lookup[itemId] else { continue }

                        let wasR18 = target.isR18
                        Self.applyAnalysisResult(res, to: target)
                        if !wasR18 && target.isR18 {
                            newlyFlaggedR18 = true
                        }
                        analyzedItems.append(target)
                    }
                    if self.analyzingCount == 0 {
                        self.batchReanalyzeTotalCount = 0
                    }
                    self.bumpLibraryContentRevision()
                    try? self.modelContext.save()
                    if !analyzedItems.isEmpty {
                        self.memorizeWallpapersMetadata(analyzedItems)
                    }
                    if newlyFlaggedR18 {
                        self.sanitizeSelectionAndDesktopForHiddenR18()
                    }
                }
            }
        }

        if isFullLibraryReanalyze {
            batchAnalysisTask = workerTask
        }
    }

    private static func applyAnalysisResult(_ res: ImageAnalysisResult, to target: WallpaperItem) {
        target.pixelWidth = res.pixelWidth
        target.pixelHeight = res.pixelHeight
        target.aspectCategory = res.aspectCategory
        target.resolutionTier = res.resolutionTier
        target.primaryHex = res.primaryHex
        target.paletteHexList = res.paletteHexList
        target.standardColor = res.standardColor
        target.brightnessLevel = res.brightness
        target.warmthLevel = res.warmth
        target.styleCategory = res.styleCategory

        // 清理旧的自动识别标签（.vision / .character / .copyright），100% 保留手动、目录与原站标签，并将角色与作品 IP 标签排在醒目位置
        let preservedUserAndWeb = target.tags.filter {
            $0.source == .manual || $0.source == .folder || $0.source == .web
        }
        let newCharacters = res.visionTags.filter { $0.source == .character }
        let newCopyrights = res.visionTags.filter { $0.source == .copyright }
        let newVisions = res.visionTags.filter { $0.source != .character && $0.source != .copyright }
        let manualAndFolder = preservedUserAndWeb.filter { $0.source == .manual || $0.source == .folder }
        let webOnly = preservedUserAndWeb.filter { $0.source == .web }

        target.tags = manualAndFolder + newCharacters + newCopyrights + webOnly + newVisions
        if let rating = res.detectedContentRating {
            // 若原站已明确标记为 R-18，防止因局部打码等降低视觉分而回退为 safe
            let protectUpstreamR18 = target.isR18 && target.isMetadataFetched
            target.applyDetectedContentRatingIfUnlocked(rating, onlyPromoteToR18: protectUpstreamR18)
        } else if ImageAnalyzer.containsExplicitR18TagOrFolderSignal(
            tags: target.tags.map(\.name),
            filePath: target.filePath
        ) {
            target.applyDetectedContentRatingIfUnlocked(.r18)
        }
        target.applyDetectedFocalPointIfUnlocked(x: res.focalPointX, y: res.focalPointY)
        target.isAnalyzed = true
    }

    // MARK: - 外部文件夹绑定与 FSEvents 实时增量同步

    private func setupFolderMonitoring() {
        folderMonitor = FolderMonitor { [weak self] changedRoots in
            Task { @MainActor in
                self?.syncWatchedFolders(matchingPaths: changedRoots)
            }
        }
        refreshWatchedFolderStream()
        // 启动时做一次静默增量对账
        syncAllWatchedFolders(silent: true)

        // 当用户在系统文件权限弹窗点击“允许”回到窗口时，自动对尚未完成首次索引的目录立即重试同步
        appActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self = self else { return }
                for folder in self.watchedFolders where folder.isEnabled && folder.indexedCount == 0 {
                    self.syncSingleWatchedFolder(folder, silent: true)
                }
            }
        }
    }

    private func refreshWatchedFolderStream() {
        let activePaths = watchedFolders.filter(\.isEnabled).map(\.folderPath)
        folderMonitor?.updateWatchedFolders(activePaths)
    }

    /// 通过原生 NSOpenPanel 重新确认目录授权并立即同步（适用于 CloudStorage / OneDrive 首次权限授予）
    public func authorizeAndSyncFolder(_ folder: SourceFolderItem) {
        let panel = NSOpenPanel()
        panel.title = "确认授权访问壁纸目录：\(folder.displayName)"
        panel.prompt = "授权并立即同步"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: folder.folderPath, isDirectory: true)
        if panel.runModal() == .OK, let selectedURL = panel.url {
            folder.folderPath = selectedURL.standardizedFileURL.path
            saveStore()
            refreshWatchedFolderStream()
            syncSingleWatchedFolder(folder, silent: false)
        }
    }

    public func addWatchedFolder(url: URL) {
        let standardizedPath = url.standardizedFileURL.path
        if watchedFolders.contains(where: { $0.folderPath == standardizedPath }) {
            showToast("该文件夹已在监听列表中")
            return
        }

        let folder = SourceFolderItem(
            displayName: url.lastPathComponent,
            folderPath: standardizedPath,
            isEnabled: true,
            includeSubfolders: true,
            mapSubfolderToTag: true
        )
        modelContext.insert(folder)
        saveStore()
        refreshWatchedFolderStream()
        syncSingleWatchedFolder(folder, silent: false)
    }

    public func removeWatchedFolder(_ folder: SourceFolderItem, removeIndexedWallpapers: Bool = true) {
        let folderId = folder.id
        var removedIds = Set<UUID>()
        var removedHashes: [String] = []
        if removeIndexedWallpapers {
            let folderItems = wallpapers.filter { $0.sourceFolderId == folderId }
            preserveMetadataBeforeRemoval(folderItems)
            for wp in folderItems {
                removedIds.insert(wp.id)
                removedHashes.append(wp.fileHash)
                modelContext.delete(wp)
            }
        }
        switch selectedSection {
        case .folder(let selectedId) where selectedId == folderId,
             .folderSubgroup(let selectedId, _) where selectedId == folderId:
            selectedSection = .allWallpapers
        default:
            break
        }
        collapsedSidebarFolderIds.remove(folderId)
        if !removedIds.isEmpty {
            cleanupReferencesForDeletedWallpapers(removedIds)
        }
        modelContext.delete(folder)
        saveStore()
        refreshWatchedFolderStream()
        if !removedHashes.isEmpty {
            Task {
                for h in removedHashes {
                    await ThumbnailCache.shared.invalidateCache(for: h)
                    await OriginalImageSearcher.shared.invalidateCache(forKey: h)
                    await DuplicateDetectionService.shared.invalidateCachedSignature(for: h)
                }
            }
        }
        showToast("已解绑监听目录")
    }

    /// 在设置中心精细调整某个外部监听文件夹的启用状态、子文件夹递归与目录转标签选项
    public func updateWatchedFolderOptions(
        _ folder: SourceFolderItem,
        isEnabled: Bool? = nil,
        includeSubfolders: Bool? = nil,
        mapSubfolderToTag: Bool? = nil
    ) {
        if let v = isEnabled { folder.isEnabled = v }
        if let v = includeSubfolders { folder.includeSubfolders = v }
        if let v = mapSubfolderToTag { folder.mapSubfolderToTag = v }
        saveStore()
        refreshWatchedFolderStream()
        if folder.isEnabled {
            syncSingleWatchedFolder(folder, silent: true)
        }
    }

    public func syncAllWatchedFolders(silent: Bool = false) {
        for folder in watchedFolders where folder.isEnabled {
            syncSingleWatchedFolder(folder, silent: silent)
        }
    }

    private func syncWatchedFolders(matchingPaths paths: [String]) {
        let pathSet = Set(paths)
        for folder in watchedFolders where folder.isEnabled && pathSet.contains(folder.folderPath) {
            syncSingleWatchedFolder(folder, silent: true)
        }
    }

    public func syncSingleWatchedFolder(_ folder: SourceFolderItem, silent: Bool) {
        let folderId = folder.id
        let folderName = folder.displayName
        let folderPath = folder.folderPath
        let includeSubfolders = folder.includeSubfolders
        let mapSubfolderToTag = folder.mapSubfolderToTag

        let rootURL = URL(fileURLWithPath: folderPath, isDirectory: true)
        guard FileManager.default.fileExists(atPath: rootURL.path) else { return }

        let existingPathSnapshot = Set(wallpapers.map { URL(fileURLWithPath: $0.filePath).standardizedFileURL.path })
        let existingHashSnapshot = Set(wallpapers.map(\.fileHash))
        let ignoredExternalSnapshot = mergedIgnoredExternalRecords

        struct DiscoveredMeta: Sendable {
            let title: String
            let stdPath: String
            let hash: String
            let contentHash: String?
            let size: Int64
            let width: Int
            let height: Int
            let tags: [WallpaperTagEntry]
            let platform: WallpaperSourcePlatform
            let artworkId: String?
            let pageUrl: String?
            let extractedOriginalTitle: String?
            let extractedAuthorName: String?
            let initialStyle: WallpaperStyleCategory
        }

        // 在后台线程执行数千张文件的快速扫描、尺寸解析、内容指纹提取与 Pixiv 溯源推断，绝不阻塞主界面 UI
        Task.detached(priority: .userInitiated) { [weak self] in
            let scannedURLs = StorageService.shared.scanImageFiles(in: rootURL, includeSubfolders: includeSubfolders)
            let scannedPathSet = Set(scannedURLs.map { $0.standardizedFileURL.path })

            var localSeenHashes = existingHashSnapshot
            var discovered: [DiscoveredMeta] = []
            let rootLastComp = rootURL.lastPathComponent

            for fileURL in scannedURLs {
                let stdPath = fileURL.standardizedFileURL.path
                if existingPathSnapshot.contains(stdPath) || ignoredExternalSnapshot.contains(stdPath) { continue }
                guard let (fp, size) = StorageService.shared.computeExternalReferenceFingerprint(for: fileURL) else { continue }
                if localSeenHashes.contains(fp) || ignoredExternalSnapshot.contains(fp) { continue }
                localSeenHashes.insert(fp)

                let contentHash = (try? StorageService.shared.computeFastFileHash(for: fileURL))?.hash.lowercased()

                var initialTags: [WallpaperTagEntry] = []
                if mapSubfolderToTag {
                    let parentName = fileURL.deletingLastPathComponent().lastPathComponent
                    if !parentName.isEmpty && parentName != rootLastComp {
                        initialTags.append(WallpaperTagEntry(name: parentName, source: .folder))
                    }
                }

                let dims = StorageService.shared.readImageDimensions(at: fileURL) ?? (1920, 1080)
                let title = fileURL.deletingPathExtension().lastPathComponent
                let inferred = StorageService.inferPlatformMetadata(forFileURL: fileURL)
                if let inlineTags = inferred?.inlineTags {
                    for t in inlineTags {
                        initialTags.append(WallpaperTagEntry(name: t, source: .web))
                    }
                }
                let platform: WallpaperSourcePlatform = inferred?.platform ?? .local
                let initStyle: WallpaperStyleCategory = (platform == .pixiv || platform == .konachan) ? .anime : .other
                let cleanArtworkId = (inferred?.artworkId.isEmpty == false) ? inferred?.artworkId : nil

                discovered.append(DiscoveredMeta(
                    title: title,
                    stdPath: stdPath,
                    hash: fp,
                    contentHash: contentHash,
                    size: size,
                    width: dims.width,
                    height: dims.height,
                    tags: initialTags,
                    platform: platform,
                    artworkId: cleanArtworkId,
                    pageUrl: inferred?.pageUrl,
                    extractedOriginalTitle: inferred?.extractedOriginalTitle,
                    extractedAuthorName: inferred?.extractedAuthorName,
                    initialStyle: initStyle
                ))
            }

            let finalDiscovered = discovered
            await MainActor.run { [weak self] in
                guard let self = self,
                      let targetFolder = self.watchedFolders.first(where: { $0.id == folderId }) else { return }

                // 1. 收集本目录下已不在原路径的失联项（供重命名/子目录移动原位无感认领，避免误删重算）
                var missingItems: [WallpaperItem] = []
                var missingPoolsByContentHash: [String: [WallpaperItem]] = [:]
                for wp in self.wallpapers where wp.sourceFolderId == folderId {
                    let stdPath = URL(fileURLWithPath: wp.filePath).standardizedFileURL.path
                    if !scannedPathSet.contains(stdPath) && !FileManager.default.fileExists(atPath: wp.filePath) {
                        missingItems.append(wp)
                        if let ch = wp.resolvedContentHash {
                            missingPoolsByContentHash[ch, default: []].append(wp)
                        }
                    }
                }

                // 2. 一次性批量认领改名文件或入库新发现图片（自动查询元数据中心直接关联已有附属信息）
                var currentPaths = Set(self.wallpapers.map { URL(fileURLWithPath: $0.filePath).standardizedFileURL.path })
                var currentHashes = Set(self.wallpapers.map(\.fileHash))
                var reclaimedIds = Set<UUID>()
                var newlyIndexed: [WallpaperItem] = []
                var reusedMetadataCount = 0
                var relocatedCount = 0

                for meta in finalDiscovered {
                    if currentPaths.contains(meta.stdPath) ||
                       currentHashes.contains(meta.hash) ||
                       self.mergedIgnoredExternalRecords.contains(meta.stdPath) ||
                       self.mergedIgnoredExternalRecords.contains(meta.hash) { continue }
                    if let ch = meta.contentHash, self.mergedIgnoredExternalRecords.contains(ch) { continue }

                    // 2a. 本目录内重命名或移动子目录：按 contentHash 直接原位认领原记录（相册/规则引用与附属信息 100% 保留，仅动态刷新 .folder 标签）
                    if let ch = meta.contentHash,
                       var candidates = missingPoolsByContentHash[ch],
                       !candidates.isEmpty {
                        let claimed = candidates.removeFirst()
                        missingPoolsByContentHash[ch] = candidates
                        reclaimedIds.insert(claimed.id)

                        let oldHash = claimed.fileHash
                        currentHashes.remove(oldHash)
                        claimed.title = meta.title
                        claimed.filePath = meta.stdPath
                        claimed.fileHash = meta.hash
                        claimed.contentHash = ch
                        claimed.fileSizeBytes = meta.size

                        // 保留非文件夹标签，按新所在子目录动态刷新 .folder 标签
                        let newFolderTags = meta.tags.filter { $0.source == .folder }
                        let portableTags = claimed.tags.filter { $0.source != .folder }
                        let manualOnly = portableTags.filter { $0.source == .manual }
                        let restPortable = portableTags.filter { $0.source != .manual }
                        claimed.tags = manualOnly + newFolderTags + restPortable
                        if ImageAnalyzer.containsExplicitR18TagOrFolderSignal(
                            tags: claimed.tags.map(\.name),
                            filePath: meta.stdPath
                        ) {
                            claimed.applyDetectedContentRatingIfUnlocked(.r18)
                        }

                        currentPaths.insert(meta.stdPath)
                        currentHashes.insert(meta.hash)
                        relocatedCount += 1
                        continue
                    }

                    // 2b. 新目录导入或跨设备导入：创建条目并按 contentHash 从元数据中心秒级恢复附属信息
                    let initialFolderRating: WallpaperContentRating? = ImageAnalyzer.containsExplicitR18TagOrFolderSignal(
                        tags: meta.tags.map(\.name),
                        filePath: meta.stdPath
                    ) ? .r18 : nil
                    let wp = WallpaperItem(
                        title: meta.title,
                        filePath: meta.stdPath,
                        fileHash: meta.hash,
                        contentHash: meta.contentHash,
                        fileSizeBytes: meta.size,
                        storageType: .external,
                        pixelWidth: meta.width,
                        pixelHeight: meta.height,
                        styleCategory: meta.initialStyle,
                        tags: meta.tags,
                        isAnalyzed: false,
                        contentRating: initialFolderRating,
                        sourcePlatform: meta.platform,
                        sourcePageUrl: meta.pageUrl,
                        originalTitle: meta.extractedOriginalTitle,
                        authorName: meta.extractedAuthorName,
                        artworkId: meta.artworkId,
                        sourceFolderId: folderId
                    )

                    if let ch = meta.contentHash,
                       let remembered = self.metadataCenter.record(forContentHash: ch) {
                        remembered.apply(to: wp, additiveMergeWithLocal: false)
                        reusedMetadataCount += 1
                    } else if WallpaperMetadataRecord.hasValuableMetadata(wp) {
                        self.memorizeWallpaperMetadata(wp)
                    }

                    self.modelContext.insert(wp)
                    currentPaths.insert(meta.stdPath)
                    currentHashes.insert(meta.hash)
                    newlyIndexed.append(wp)
                }

                // 3. 清理真正已被删除（未被重命名认领）的外部文件记录，并在删除前将其附属信息保全至记忆库
                let trulyDeletedItems = missingItems.filter { !reclaimedIds.contains($0.id) }
                if !trulyDeletedItems.isEmpty {
                    self.preserveMetadataBeforeRemoval(trulyDeletedItems)
                    let deletedIds = Set(trulyDeletedItems.map(\.id))
                    for victim in trulyDeletedItems {
                        self.modelContext.delete(victim)
                    }
                    self.cleanupReferencesForDeletedWallpapers(deletedIds)
                }

                targetFolder.lastSyncedAt = Date()
                self.saveStore()
                targetFolder.indexedCount = self.wallpapers.filter { $0.sourceFolderId == folderId }.count
                try? self.modelContext.save()

                if !newlyIndexed.isEmpty {
                    let pendingAnalysis = newlyIndexed.filter { !$0.isAnalyzed }
                    if !pendingAnalysis.isEmpty {
                        self.enqueueAnalysis(for: pendingAnalysis)
                    }
                    self.startBackgroundThumbnailPrewarm()
                    if newlyIndexed.contains(where: { $0.artworkId != nil && !$0.isMetadataFetched }) {
                        self.startBackgroundPlatformMetadataSync()
                    }
                    if !silent {
                        if reusedMetadataCount > 0 {
                            self.showToast("已从「\(folderName)」索引 \(newlyIndexed.count) 张壁纸（直接关联已有元数据 \(reusedMetadataCount) 张）")
                        } else {
                            self.showToast("已从「\(folderName)」高速索引 \(newlyIndexed.count) 张壁纸")
                        }
                    }
                } else if relocatedCount > 0 {
                    self.startBackgroundThumbnailPrewarm()
                    if !silent {
                        self.showToast("已自动认领「\(folderName)」内 \(relocatedCount) 张重命名或移动的壁纸")
                    }
                } else if !silent {
                    self.showToast("目录「\(folderName)」已是最新状态（共 \(targetFolder.indexedCount) 张）")
                }
            }
        }
    }

    // MARK: - 壁纸与相册增删改管理

    public func toggleFavorite(_ item: WallpaperItem) {
        item.isFavorite.toggle()
        saveStore()
        memorizeWallpaperMetadata(item)
        showToast(item.isFavorite ? "已加入收藏 ❤️" : "已取消收藏")
    }

    public func toggleGlobalBlock(_ item: WallpaperItem) {
        let targetId = item.id
        let previousBlocked = item.isGlobalBlocked
        let previousSelectedId = selectedWallpaperId
        let nextFallbackId = !previousBlocked
            ? computeAdjacentFallbackSelectionBeforeRemoval(removingIds: [targetId])
            : nil

        item.isGlobalBlocked.toggle()
        let nowBlocked = item.isGlobalBlocked
        if nowBlocked && selectedWallpaperId == targetId {
            selectedWallpaperId = nextFallbackId
        }
        galleryLayoutAnimationRevision &+= 1
        saveStore()
        memorizeWallpaperMetadata(item)
        QuickLookPreviewCoordinator.shared.syncWithCoordinatorState()

        if nowBlocked && activeDesktopWallpaperIds.contains(targetId) {
            switchNextWallpaper(reason: "当前壁纸被移入屏蔽列表")
        }

        let shortName = Self.conciseToastTitle(for: item.displayTitle)
        let msg = nowBlocked ? "已将《\(shortName)》移入屏蔽列表" : "已将《\(shortName)》恢复至正常图库"
        showToast(
            msg,
            leadingVisual: .wallpaperPreview(
                fileURL: item.fileURL,
                fileHash: item.fileHash,
                primaryHex: item.primaryHex,
                badgeSymbol: nowBlocked ? "eye.slash.fill" : "eye.fill",
                badgeTintHex: nowBlocked ? "#F59E0B" : "#10B981",
                extraCount: 0
            ),
            action: ToastAction(title: "撤回") { [weak self] in
                guard let self = self,
                      let target = self.wallpapers.first(where: { $0.id == targetId }) else { return }
                withAnimation(AuraWallAnimation.cardRestoreSpring) {
                    target.isGlobalBlocked = previousBlocked
                    self.galleryLayoutAnimationRevision &+= 1
                    self.saveStore()
                    self.memorizeWallpaperMetadata(target)
                    if previousBlocked == false {
                        self.selectedWallpaperId = previousSelectedId ?? targetId
                        self.markWallpapersRecentlyRestored([targetId])
                    }
                }
                QuickLookPreviewCoordinator.shared.syncWithCoordinatorState()
                self.showToast(
                    previousBlocked ? "已撤回恢复，重新移入屏蔽列表" : "已撤回屏蔽，恢复《\(shortName)》",
                    leadingVisual: .symbol(name: "arrow.uturn.backward.circle.fill", tintHex: "#10B981")
                )
            }
        )
    }

    /// 供测试或离屏视觉快照定格卡片灵境消融退场态
    internal func setDeletingVisualModeForTesting(_ mode: DeletingWallpaperVisualMode?, for wallpaperId: UUID) {
        if let mode {
            deletingWallpaperModes[wallpaperId] = mode
        } else {
            deletingWallpaperModes.removeValue(forKey: wallpaperId)
        }
    }

    /// 预检单张壁纸移入废纸篓是否可直接启动灵境退场动画（避免云盘仅在线占位文件或只读锁定目录先播消融动画后报错）
    private func canProceedWithAnimatedTrashPreflight(for item: WallpaperItem) -> Bool {
        guard item.storageType == .external else { return true }
        let path = item.fileURL.path
        let fm = FileManager.default
        guard fm.fileExists(atPath: path) else { return true }
        var st = stat()
        if lstat(path, &st) == 0 && (st.st_flags & 0x40000000) != 0 {
            return false
        }
        let parentPath = item.fileURL.deletingLastPathComponent().path
        if !fm.isWritableFile(atPath: parentPath) {
            return false
        }
        return true
    }

    /// 在删除当前选中的画廊壁纸前，计算紧邻的下一张（末尾则取前一张）可见壁纸用于平滑焦点接力
    private func computeAdjacentFallbackSelectionBeforeRemoval(removingIds: Set<UUID>) -> UUID? {
        guard let currentSelectedId = selectedWallpaperId,
              removingIds.contains(currentSelectedId) else {
            return selectedWallpaperId
        }
        let visible = filteredWallpapers
        guard let currentIndex = visible.firstIndex(where: { $0.id == currentSelectedId }) else {
            return nil
        }
        if currentIndex + 1 < visible.count {
            for idx in (currentIndex + 1)..<visible.count where !removingIds.contains(visible[idx].id) {
                return visible[idx].id
            }
        }
        if currentIndex > 0 {
            for idx in stride(from: currentIndex - 1, through: 0, by: -1) where !removingIds.contains(visible[idx].id) {
                return visible[idx].id
            }
        }
        return nil
    }

    private static func conciseToastTitle(for rawTitle: String, maxLength: Int = 20) -> String {
        let trimmed = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "未命名壁纸" }
        if trimmed.count <= maxLength {
            return trimmed
        }
        return String(trimmed.prefix(maxLength)) + "…"
    }

    /// 推入最近删除撤回批次（最多保留最近 10 批；被挤出栈的旧批次自动在后台释放孤立缩略图与特征缓存）
    private func pushWallpaperDeletionUndoBatch(_ batch: WallpaperDeletionUndoBatch) {
        guard !batch.entries.isEmpty else { return }
        wallpaperDeletionUndoStack.append(batch)
        let maxStackDepth = 10
        if wallpaperDeletionUndoStack.count > maxStackDepth {
            let overflowCount = wallpaperDeletionUndoStack.count - maxStackDepth
            let evictedBatches = Array(wallpaperDeletionUndoStack.prefix(overflowCount))
            wallpaperDeletionUndoStack.removeFirst(overflowCount)
            let activeHashes = Set(wallpapers.map(\.fileHash))
            let remainingUndoHashes = Set(wallpaperDeletionUndoStack.flatMap { $0.entries.map(\.fileHash) })
            let hashesToClean = Set(evictedBatches.flatMap { $0.entries.map(\.fileHash) })
                .subtracting(activeHashes)
                .subtracting(remainingUndoHashes)
            if !hashesToClean.isEmpty {
                Task {
                    for h in hashesToClean {
                        await ThumbnailCache.shared.invalidateCache(for: h)
                        await OriginalImageSearcher.shared.invalidateCache(forKey: h)
                        await DuplicateDetectionService.shared.invalidateCachedSignature(for: h)
                    }
                }
            }
        }
    }

    /// 点亮刚刚撤回恢复的壁纸卡片灵境流光高光描边，并在 0.95 秒后柔和消退
    private func markWallpapersRecentlyRestored(_ restoredIds: Set<UUID>) {
        guard !restoredIds.isEmpty else { return }
        recentlyRestoredWallpaperIds.formUnion(restoredIds)
        for id in restoredIds {
            restoredHighlightClearTasks[id]?.cancel()
            restoredHighlightClearTasks[id] = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 950_000_000)
                guard !Task.isCancelled, let self = self else { return }
                withAnimation(.easeOut(duration: 0.32)) {
                    _ = self.recentlyRestoredWallpaperIds.remove(id)
                }
                self.restoredHighlightClearTasks.removeValue(forKey: id)
            }
        }
    }

    /// 面向 UI 交互的单张壁纸灵境消融删除入口（先执行卡片向内微缩雾化消融，再触发网格弹性滑移补位与撤回浮窗）
    public func deleteWallpaperAnimated(_ item: WallpaperItem, moveFileToTrash: Bool = true) {
        let targetId = item.id
        guard deletingWallpaperModes[targetId] == nil else { return }

        if moveFileToTrash && !canProceedWithAnimatedTrashPreflight(for: item) {
            _ = deleteWallpaper(item, moveFileToTrash: true)
            return
        }

        let visualMode: DeletingWallpaperVisualMode = moveFileToTrash ? .moveToTrash : .removeReference
        withAnimation(AuraWallAnimation.cardDissolveOut) {
            deletingWallpaperModes[targetId] = visualMode
        }

        let taskKey = UUID()
        inFlightAnimatedDeletionTasks[taskKey] = Task { @MainActor [weak self] in
            defer { self?.inFlightAnimatedDeletionTasks.removeValue(forKey: taskKey) }
            try? await Task.sleep(nanoseconds: 185_000_000)
            guard !Task.isCancelled, let self = self else { return }
            guard let liveItem = self.wallpapers.first(where: { $0.id == targetId }) else {
                self.deletingWallpaperModes.removeValue(forKey: targetId)
                return
            }
            var deletionSucceeded = false
            withAnimation(AuraWallAnimation.cardDeletionReflow) {
                self.deletingWallpaperModes.removeValue(forKey: targetId)
                deletionSucceeded = self.deleteWallpaper(liveItem, moveFileToTrash: moveFileToTrash)
            }
            if !deletionSucceeded {
                withAnimation(AuraWallAnimation.pillMicro) {
                    _ = self.deletingWallpaperModes.removeValue(forKey: targetId)
                }
            }
        }
    }

    /// 面向 UI 交互的外部目录壁纸仅移除引用灵境动画入口
    public func removeExternalWallpaperReferenceAnimated(_ item: WallpaperItem) {
        deleteWallpaperAnimated(item, moveFileToTrash: false)
    }

    /// 面向 UI 交互的多选批量壁纸灵境消融删除入口
    public func deleteWallpapersAnimated(_ items: [WallpaperItem], moveFilesToTrash: Bool = true) {
        let candidates = items.filter { deletingWallpaperModes[$0.id] == nil }
        guard !candidates.isEmpty else { return }
        if candidates.count == 1, let single = candidates.first {
            deleteWallpaperAnimated(single, moveFileToTrash: moveFilesToTrash)
            return
        }

        let visualMode: DeletingWallpaperVisualMode = moveFilesToTrash ? .moveToTrash : .removeReference
        let targetIds = Set(candidates.map(\.id))
        withAnimation(AuraWallAnimation.cardDissolveOut) {
            for id in targetIds {
                deletingWallpaperModes[id] = visualMode
            }
        }

        let taskKey = UUID()
        inFlightAnimatedDeletionTasks[taskKey] = Task { @MainActor [weak self] in
            defer { self?.inFlightAnimatedDeletionTasks.removeValue(forKey: taskKey) }
            try? await Task.sleep(nanoseconds: 185_000_000)
            guard !Task.isCancelled, let self = self else { return }
            let liveTargets = self.wallpapers.filter { targetIds.contains($0.id) }
            withAnimation(AuraWallAnimation.cardDeletionReflow) {
                for id in targetIds {
                    self.deletingWallpaperModes.removeValue(forKey: id)
                }
                if !liveTargets.isEmpty {
                    _ = self.deleteWallpapers(liveTargets, moveFilesToTrash: moveFilesToTrash)
                }
            }
        }
    }

    /// 面向查重对比界面单张壁纸的灵境消融直接删除入口
    public func trashSingleWallpaperFromDuplicateViewAnimated(
        _ item: WallpaperItem,
        forceMoveToTrash: Bool? = nil
    ) {
        let shouldMoveExternalToTrash = forceMoveToTrash ?? (duplicateDisposalPolicy == .moveToTrash)
        if item.storageType == .external && shouldMoveExternalToTrash && forceMoveToTrash == true {
            deleteWallpaperAnimated(item, moveFileToTrash: true)
            return
        }
        let targetId = item.id
        guard deletingWallpaperModes[targetId] == nil else { return }

        let visualMode: DeletingWallpaperVisualMode = (item.storageType == .managed || shouldMoveExternalToTrash)
            ? .moveToTrash
            : .removeReference
        withAnimation(AuraWallAnimation.cardDissolveOut) {
            deletingWallpaperModes[targetId] = visualMode
        }

        let taskKey = UUID()
        inFlightAnimatedDeletionTasks[taskKey] = Task { @MainActor [weak self] in
            defer { self?.inFlightAnimatedDeletionTasks.removeValue(forKey: taskKey) }
            try? await Task.sleep(nanoseconds: 185_000_000)
            guard !Task.isCancelled, let self = self else { return }
            guard let liveItem = self.wallpapers.first(where: { $0.id == targetId }) else {
                self.deletingWallpaperModes.removeValue(forKey: targetId)
                return
            }
            withAnimation(AuraWallAnimation.cardDeletionReflow) {
                self.deletingWallpaperModes.removeValue(forKey: targetId)
                self.trashSingleWallpaperFromDuplicateView(liveItem, forceMoveToTrash: forceMoveToTrash)
            }
        }
    }

    /// 撤回指定（或最近一次）壁纸删除批次，将废纸篓原文件原子放回原路径并 100% 还原全部属性、固定相册下标、规则关联与选中焦点
    @discardableResult
    public func undoWallpaperDeletion(batchId: UUID? = nil) -> Int {
        let targetIndex: Int? = {
            if let batchId {
                return wallpaperDeletionUndoStack.lastIndex(where: { $0.id == batchId })
            }
            return wallpaperDeletionUndoStack.indices.last
        }()
        guard let idx = targetIndex else { return 0 }
        let batch = wallpaperDeletionUndoStack.remove(at: idx)
        let fm = FileManager.default

        struct RestoredPayload {
            let entry: DeletedWallpaperEntrySnapshot
            let resolvedPath: String
            let resolvedHash: String
            let resolvedSize: Int64
        }

        var payloads: [RestoredPayload] = []
        var missingInTrashCount = 0
        var updatedIgnored = mergedIgnoredExternalRecords

        for entry in batch.entries {
            let originalURL = URL(fileURLWithPath: entry.originalFilePath)
            let originalStdPath = originalURL.standardizedFileURL.path
            let storageType = WallpaperStorageType(rawValue: entry.storageTypeRaw) ?? .managed

            if entry.wasExternalIgnoredOnly {
                updatedIgnored.remove(originalStdPath)
                updatedIgnored.remove(entry.fileHash)
                if let ch = entry.contentHash {
                    updatedIgnored.remove(ch)
                }
                if fm.fileExists(atPath: originalURL.path) {
                    let actualInfo = StorageService.shared.computeExternalReferenceFingerprint(for: originalURL)
                    payloads.append(
                        RestoredPayload(
                            entry: entry,
                            resolvedPath: originalURL.path,
                            resolvedHash: actualInfo?.fingerprint ?? entry.fileHash,
                            resolvedSize: actualInfo?.fileSize ?? entry.fileSizeBytes
                        )
                    )
                } else if entry.originalFilePath.hasPrefix("/tmp/") || isInMemoryOnly {
                    // 内存测试/快照虚拟外部引用项支持无物理文件直接还原图库引用
                    payloads.append(
                        RestoredPayload(
                            entry: entry,
                            resolvedPath: entry.originalFilePath,
                            resolvedHash: entry.fileHash,
                            resolvedSize: entry.fileSizeBytes
                        )
                    )
                } else {
                    missingInTrashCount += 1
                }
                continue
            }

            if batch.moveFilesToTrash {
                if let trashedURL = entry.trashedFileURL, fm.fileExists(atPath: trashedURL.path) {
                    let parentDir = originalURL.deletingLastPathComponent()
                    if !fm.fileExists(atPath: parentDir.path) {
                        try? fm.createDirectory(at: parentDir, withIntermediateDirectories: true)
                    }
                    var destinationURL = originalURL
                    if fm.fileExists(atPath: destinationURL.path) {
                        let ext = originalURL.pathExtension
                        let stem = ext.isEmpty
                            ? originalURL.lastPathComponent
                            : originalURL.deletingPathExtension().lastPathComponent
                        for suffixIdx in 1...64 {
                            let tag = suffixIdx == 1 ? "恢复" : "恢复-\(suffixIdx)"
                            let candidateName = ext.isEmpty ? "\(stem) (\(tag))" : "\(stem) (\(tag)).\(ext)"
                            let candidateURL = parentDir.appendingPathComponent(candidateName, isDirectory: false)
                            if !fm.fileExists(atPath: candidateURL.path) {
                                destinationURL = candidateURL
                                break
                            }
                        }
                    }

                    do {
                        try fm.moveItem(at: trashedURL, to: destinationURL)
                        lastTrashedItemURLs.removeAll { $0.standardizedFileURL == trashedURL.standardizedFileURL }
                        let finalPath = destinationURL.path
                        let finalHash: String
                        let finalSize: Int64
                        if storageType == .external, finalPath != entry.originalFilePath,
                           let extFp = StorageService.shared.computeExternalReferenceFingerprint(for: destinationURL) {
                            finalHash = extFp.fingerprint
                            finalSize = extFp.fileSize
                        } else {
                            let attrs = try? fm.attributesOfItem(atPath: finalPath)
                            finalHash = entry.fileHash
                            finalSize = (attrs?[.size] as? Int64) ?? entry.fileSizeBytes
                        }
                        payloads.append(
                            RestoredPayload(
                                entry: entry,
                                resolvedPath: finalPath,
                                resolvedHash: finalHash,
                                resolvedSize: finalSize
                            )
                        )
                    } catch {
                        missingInTrashCount += 1
                    }
                } else if fm.fileExists(atPath: originalURL.path) {
                    // 用户已先行从访达废纸篓手动「放回原处」
                    payloads.append(
                        RestoredPayload(
                            entry: entry,
                            resolvedPath: originalURL.path,
                            resolvedHash: entry.fileHash,
                            resolvedSize: entry.fileSizeBytes
                        )
                    )
                } else if entry.trashedFileURL == nil && (entry.originalFilePath.hasPrefix("/tmp/") || isInMemoryOnly) {
                    payloads.append(
                        RestoredPayload(
                            entry: entry,
                            resolvedPath: entry.originalFilePath,
                            resolvedHash: entry.fileHash,
                            resolvedSize: entry.fileSizeBytes
                        )
                    )
                } else {
                    missingInTrashCount += 1
                }
            } else {
                payloads.append(
                    RestoredPayload(
                        entry: entry,
                        resolvedPath: entry.originalFilePath,
                        resolvedHash: entry.fileHash,
                        resolvedSize: entry.fileSizeBytes
                    )
                )
            }
        }

        if updatedIgnored != mergedIgnoredExternalRecords {
            mergedIgnoredExternalRecords = updatedIgnored
        }

        guard !payloads.isEmpty else {
            showToast(
                "废纸篓中的原文件已被清理，无法撤回恢复",
                leadingVisual: .symbol(name: "exclamationmark.triangle.fill", tintHex: "#F59E0B")
            )
            return 0
        }

        var restoredIds = Set<UUID>()
        var affectedFolderIds = Set<UUID>()
        var restoredTitles: [String] = []

        withAnimation(AuraWallAnimation.cardRestoreSpring) {
            let existingById = Dictionary(wallpapers.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let existingByHash = Dictionary(wallpapers.map { ($0.fileHash, $0) }, uniquingKeysWith: { first, _ in first })
            let existingByPath = Dictionary(
                wallpapers.map { (URL(fileURLWithPath: $0.filePath).standardizedFileURL.path, $0) },
                uniquingKeysWith: { first, _ in first }
            )

            for payload in payloads {
                let entry = payload.entry
                let stdPath = URL(fileURLWithPath: payload.resolvedPath).standardizedFileURL.path
                let targetItem: WallpaperItem
                if let already = existingById[entry.id] ?? existingByHash[payload.resolvedHash] ?? existingByPath[stdPath] {
                    targetItem = already
                } else {
                    let created = entry.makeRestoredWallpaperItem(
                        resolvedFilePath: payload.resolvedPath,
                        resolvedFileHash: payload.resolvedHash,
                        resolvedFileSizeBytes: payload.resolvedSize
                    )
                    modelContext.insert(created)
                    targetItem = created
                }

                restoredIds.insert(targetItem.id)
                restoredTitles.append(targetItem.displayTitle)
                if let fid = targetItem.sourceFolderId {
                    affectedFolderIds.insert(fid)
                }

                // 恢复固定相册原下标归属
                for placement in entry.albumPlacements {
                    if let album = albums.first(where: { $0.id == placement.albumId }),
                       !album.wallpaperIds.contains(targetItem.id) {
                        var list = album.wallpaperIds
                        let insertIndex = min(max(0, placement.index), list.count)
                        list.insert(targetItem.id, at: insertIndex)
                        album.wallpaperIds = list
                    }
                }

                // 恢复调度规则绑定与排除项
                for ruleId in entry.targetedRuleIds {
                    if let rule = rules.first(where: { $0.id == ruleId }), rule.targetWallpaperId == nil {
                        rule.targetWallpaperId = targetItem.id
                    }
                }
                for ruleId in entry.excludedInRuleIds {
                    if let rule = rules.first(where: { $0.id == ruleId }),
                       !rule.excludedWallpaperIds.contains(targetItem.id) {
                        rule.excludedWallpaperIds.append(targetItem.id)
                    }
                }
            }

            galleryLayoutAnimationRevision &+= 1
            saveStore()

            // 同步更新外部监听目录 indexedCount
            if !affectedFolderIds.isEmpty {
                var folderChanged = false
                for fid in affectedFolderIds {
                    if let folder = watchedFolders.first(where: { $0.id == fid }) {
                        let count = wallpapers.filter { $0.sourceFolderId == fid }.count
                        if folder.indexedCount != count {
                            folder.indexedCount = count
                            folderChanged = true
                        }
                    }
                }
                if folderChanged {
                    try? modelContext.save()
                }
            }

            // 若删除子目录最后一张壁纸时自动退回了父监听目录，撤回后平滑回到原子目录视图
            if case .folderSubgroup(let prevFolderId, _) = batch.previousSelectedSection,
               watchedFolders.contains(where: { $0.id == prevFolderId }),
               selectedSection == .folder(prevFolderId) {
                selectedSection = batch.previousSelectedSection
            }

            // 恢复查重对比组与手动对比弹窗（若其余成员均仍在库中）
            let currentWallpaperIds = Set(wallpapers.map(\.id))
            if !batch.affectedDuplicateGroups.isEmpty {
                var updatedGroups = duplicateGroups
                for snapGroup in batch.affectedDuplicateGroups {
                    let validMembers = snapGroup.members.filter { currentWallpaperIds.contains($0.wallpaperId) }
                    guard validMembers.count >= 2 else { continue }
                    let restoredGroup = DuplicateGroup(
                        id: snapGroup.id,
                        matchKind: snapGroup.matchKind,
                        similarityPercent: snapGroup.similarityPercent,
                        members: validMembers,
                        recommendedMasterId: currentWallpaperIds.contains(snapGroup.recommendedMasterId)
                            ? snapGroup.recommendedMasterId
                            : validMembers[0].wallpaperId
                    )
                    if let existingIdx = updatedGroups.firstIndex(where: { $0.id == snapGroup.id }) {
                        updatedGroups[existingIdx] = restoredGroup
                    } else {
                        updatedGroups.insert(restoredGroup, at: 0)
                    }
                }
                duplicateGroups = updatedGroups
            }
            if let prevManual = batch.previousManualMergeSheetGroup {
                let validMembers = prevManual.members.filter { currentWallpaperIds.contains($0.wallpaperId) }
                if validMembers.count >= 2 {
                    manualMergeSheetGroup = DuplicateGroup(
                        id: prevManual.id,
                        matchKind: prevManual.matchKind,
                        similarityPercent: prevManual.similarityPercent,
                        members: validMembers,
                        recommendedMasterId: currentWallpaperIds.contains(prevManual.recommendedMasterId)
                            ? prevManual.recommendedMasterId
                            : validMembers[0].wallpaperId
                    )
                }
            }

            if let prevSel = batch.previousSelectedWallpaperId, restoredIds.contains(prevSel) {
                selectedWallpaperId = prevSel
            } else if let firstRestored = payloads.first?.entry.id, restoredIds.contains(firstRestored) {
                selectedWallpaperId = firstRestored
            }

            markWallpapersRecentlyRestored(restoredIds)
        }

        QuickLookPreviewCoordinator.shared.syncWithCoordinatorState()

        let restoredCount = restoredIds.count
        let partialNote = missingInTrashCount > 0 ? "（另有 \(missingInTrashCount) 张废纸篓文件已清理）" : ""
        if restoredCount == 1, let firstTitle = restoredTitles.first {
            let shortName = Self.conciseToastTitle(for: firstTitle)
            showToast(
                "已撤回删除，恢复《\(shortName)》\(partialNote)",
                leadingVisual: .symbol(name: "arrow.uturn.backward.circle.fill", tintHex: "#10B981")
            )
        } else {
            showToast(
                "已撤回删除，恢复 \(restoredCount) 张壁纸\(partialNote)",
                leadingVisual: .symbol(name: "arrow.uturn.backward.circle.fill", tintHex: "#10B981")
            )
        }
        return restoredCount
    }

    /// 删除单张壁纸（支持托管图库与外部监听目录图片统一移入 macOS 废纸篓；外部目录亦支持 `moveFileToTrash: false` 仅移除图库引用并防重扫复活，同时自动入栈支持一键无损撤回）
    @discardableResult
    public func deleteWallpaper(_ item: WallpaperItem, moveFileToTrash: Bool = true) -> Bool {
        let storageType = item.storageType
        let fileURL = item.fileURL
        let stdPath = fileURL.standardizedFileURL.path
        let fileSize = max(0, item.fileSizeBytes)
        var reclaimedBytes: Int64 = 0
        var resolvedTrashedURL: URL? = nil

        if moveFileToTrash {
            if FileManager.default.fileExists(atPath: fileURL.path) {
                switch storageType {
                case .managed:
                    if let trashedURL = try? StorageService.shared.moveItemToTrash(fileURL) {
                        lastTrashedItemURLs = [trashedURL]
                        resolvedTrashedURL = trashedURL
                        reclaimedBytes = fileSize
                    } else if (try? FileManager.default.removeItem(at: fileURL)) != nil {
                        lastTrashedItemURLs = []
                        reclaimedBytes = fileSize
                    }
                case .external:
                    do {
                        let trashedURL = try StorageService.shared.moveItemToTrash(fileURL)
                        lastTrashedItemURLs = [trashedURL]
                        resolvedTrashedURL = trashedURL
                        reclaimedBytes = fileSize
                    } catch {
                        showToast(
                            "无法将外部目录原文件移至废纸篓：\(error.localizedDescription)",
                            leadingVisual: .symbol(name: "exclamationmark.triangle.fill", tintHex: "#EF4444")
                        )
                        return false
                    }
                }
            }
        }

        preserveMetadataBeforeRemoval([item])

        let deletedId = item.id
        let deletedHash = item.fileHash
        let primaryHex = item.primaryHex
        let rawDisplayTitle = item.displayTitle
        let affectedFolderId = item.sourceFolderId
        let wasActiveOnDesktop = activeDesktopWallpaperIds.contains(deletedId)
        let wasExternalIgnoredOnly = (!moveFileToTrash && storageType == .external)
        let previousSelectedId = selectedWallpaperId
        let previousSection = selectedSection
        let fallbackSelectionId = computeAdjacentFallbackSelectionBeforeRemoval(removingIds: [deletedId])
        let affectedDupGroups = duplicateGroups.filter { grp in
            grp.members.contains(where: { $0.wallpaperId == deletedId })
        }
        let previousManualGroup = manualMergeSheetGroup

        let entrySnapshot = DeletedWallpaperEntrySnapshot.capture(
            from: item,
            trashedFileURL: resolvedTrashedURL,
            wasExternalIgnoredOnly: wasExternalIgnoredOnly,
            albums: albums,
            rules: rules
        )
        let undoBatch = WallpaperDeletionUndoBatch(
            entries: [entrySnapshot],
            moveFilesToTrash: moveFileToTrash,
            previousSelectedWallpaperId: previousSelectedId,
            previousSelectedSection: previousSection,
            affectedDuplicateGroups: affectedDupGroups,
            previousManualMergeSheetGroup: previousManualGroup
        )
        pushWallpaperDeletionUndoBatch(undoBatch)

        if wasExternalIgnoredOnly {
            var updatedIgnored = mergedIgnoredExternalRecords
            updatedIgnored.insert(stdPath)
            updatedIgnored.insert(deletedHash)
            if updatedIgnored != mergedIgnoredExternalRecords {
                mergedIgnoredExternalRecords = updatedIgnored
            }
        }

        deletingWallpaperModes.removeValue(forKey: deletedId)
        cleanupReferencesForDeletedWallpapers([deletedId])
        if selectedWallpaperId == nil, let fallbackSelectionId {
            selectedWallpaperId = fallbackSelectionId
        }
        modelContext.delete(item)
        galleryLayoutAnimationRevision &+= 1
        saveStore()
        refreshAffectedWatchedFoldersAfterDeletion(affectedFolderIds: affectedFolderId.map { [$0] } ?? [])
        QuickLookPreviewCoordinator.shared.syncWithCoordinatorState()

        // 保留 ThumbnailCache 内存/磁盘缩略图至撤回栈淘汰后再释放，确保点击「撤回」瞬间 0ms 直出高清缩略图不闪烁
        Task {
            await OriginalImageSearcher.shared.invalidateCache(forKey: deletedHash)
            await DuplicateDetectionService.shared.invalidateCachedSignature(for: deletedHash)
        }

        if !isInMemoryOnly && wasActiveOnDesktop && wallpapers.contains(where: { !$0.isGlobalBlocked }) {
            switchNextWallpaper(reason: "当前桌面壁纸已被删除")
        }

        let shortTitle = Self.conciseToastTitle(for: rawDisplayTitle)
        let batchId = undoBatch.id
        let previewVisual = ToastLeadingVisual.wallpaperPreview(
            fileURL: resolvedTrashedURL ?? fileURL,
            fileHash: deletedHash,
            primaryHex: primaryHex,
            badgeSymbol: moveFileToTrash ? "trash.fill" : "minus.circle.fill",
            badgeTintHex: moveFileToTrash ? "#EF4444" : "#6366F1",
            extraCount: 0
        )
        let undoAction = ToastAction(title: "撤回") { [weak self] in
            self?.undoWallpaperDeletion(batchId: batchId)
        }

        if moveFileToTrash {
            if reclaimedBytes > 0 {
                let sizeText = ByteCountFormatter.string(fromByteCount: reclaimedBytes, countStyle: .file)
                showToast(
                    "已将《\(shortTitle)》移至废纸篓 · \(sizeText)",
                    leadingVisual: previewVisual,
                    action: undoAction
                )
            } else {
                showToast(
                    "已将《\(shortTitle)》移至废纸篓",
                    leadingVisual: previewVisual,
                    action: undoAction
                )
            }
        } else if storageType == .external {
            showToast(
                "已从图库移除《\(shortTitle)》引用（原文件已保留）",
                leadingVisual: previewVisual,
                action: undoAction
            )
        } else {
            showToast(
                "已删除《\(shortTitle)》",
                leadingVisual: previewVisual,
                action: undoAction
            )
        }
        return true
    }

    /// 兼容旧参数签名的单张壁纸删除入口
    @discardableResult
    public func deleteWallpaper(_ item: WallpaperItem, alsoTrashManagedFile: Bool) -> Bool {
        deleteWallpaper(item, moveFileToTrash: alsoTrashManagedFile)
    }

    /// 仅从图库移除外部监听目录图片引用（磁盘原文件保留不变，并记入忽略列表防止后续目录重扫自动复活）
    public func removeExternalWallpaperReference(_ item: WallpaperItem) {
        _ = deleteWallpaper(item, moveFileToTrash: false)
    }

    /// 批量删除多张壁纸（支持托管壁纸与外部目录原文件一并移入 macOS 废纸篓，或仅批量移除外部目录引用，同时入栈支持一键无损批量撤回）
    @discardableResult
    public func deleteWallpapers(_ items: [WallpaperItem], moveFilesToTrash: Bool = true) -> Int {
        guard !items.isEmpty else { return 0 }
        if items.count == 1, let single = items.first {
            return deleteWallpaper(single, moveFileToTrash: moveFilesToTrash) ? 1 : 0
        }

        var succeededItems: [WallpaperItem] = []
        var trashedURLByItemId: [UUID: URL] = [:]
        var failedTrashCount = 0
        var reclaimedBytes: Int64 = 0
        var updatedIgnored = mergedIgnoredExternalRecords
        var batchTrashedURLs: [URL] = []

        for item in items {
            let fileURL = item.fileURL
            let stdPath = fileURL.standardizedFileURL.path
            let fileSize = max(0, item.fileSizeBytes)

            if moveFilesToTrash {
                if FileManager.default.fileExists(atPath: fileURL.path) {
                    switch item.storageType {
                    case .managed:
                        if let trashedURL = try? StorageService.shared.moveItemToTrash(fileURL) {
                            batchTrashedURLs.append(trashedURL)
                            trashedURLByItemId[item.id] = trashedURL
                            reclaimedBytes += fileSize
                        } else if (try? FileManager.default.removeItem(at: fileURL)) != nil {
                            reclaimedBytes += fileSize
                        }
                    case .external:
                        do {
                            let trashedURL = try StorageService.shared.moveItemToTrash(fileURL)
                            batchTrashedURLs.append(trashedURL)
                            trashedURLByItemId[item.id] = trashedURL
                            reclaimedBytes += fileSize
                        } catch {
                            failedTrashCount += 1
                            continue
                        }
                    }
                }
            } else if item.storageType == .external {
                updatedIgnored.insert(stdPath)
                updatedIgnored.insert(item.fileHash)
            }

            succeededItems.append(item)
        }
        if !batchTrashedURLs.isEmpty {
            lastTrashedItemURLs = batchTrashedURLs
        }

        guard !succeededItems.isEmpty else {
            if failedTrashCount > 0 {
                showToast(
                    "所选 \(failedTrashCount) 张外部目录图片无法移至废纸篓，请检查目录写入权限",
                    leadingVisual: .symbol(name: "exclamationmark.triangle.fill", tintHex: "#EF4444")
                )
            }
            return 0
        }

        preserveMetadataBeforeRemoval(succeededItems)
        if updatedIgnored != mergedIgnoredExternalRecords {
            mergedIgnoredExternalRecords = updatedIgnored
        }

        let deletedIds = Set(succeededItems.map(\.id))
        let deletedHashes = succeededItems.map(\.fileHash)
        let affectedFolderIds = Set(succeededItems.compactMap(\.sourceFolderId))
        let wasActiveOnDesktop = !activeDesktopWallpaperIds.isDisjoint(with: deletedIds)
        let previousSelectedId = selectedWallpaperId
        let previousSection = selectedSection
        let fallbackSelectionId = computeAdjacentFallbackSelectionBeforeRemoval(removingIds: deletedIds)
        let affectedDupGroups = duplicateGroups.filter { grp in
            grp.members.contains(where: { deletedIds.contains($0.wallpaperId) })
        }
        let previousManualGroup = manualMergeSheetGroup

        let leadItem = succeededItems[0]
        let leadFileURL = trashedURLByItemId[leadItem.id] ?? leadItem.fileURL
        let leadFileHash = leadItem.fileHash
        let leadPrimaryHex = leadItem.primaryHex

        let entrySnapshots = succeededItems.map { victim in
            DeletedWallpaperEntrySnapshot.capture(
                from: victim,
                trashedFileURL: trashedURLByItemId[victim.id],
                wasExternalIgnoredOnly: (!moveFilesToTrash && victim.storageType == .external),
                albums: albums,
                rules: rules
            )
        }
        let undoBatch = WallpaperDeletionUndoBatch(
            entries: entrySnapshots,
            moveFilesToTrash: moveFilesToTrash,
            previousSelectedWallpaperId: previousSelectedId,
            previousSelectedSection: previousSection,
            affectedDuplicateGroups: affectedDupGroups,
            previousManualMergeSheetGroup: previousManualGroup
        )
        pushWallpaperDeletionUndoBatch(undoBatch)

        for id in deletedIds {
            deletingWallpaperModes.removeValue(forKey: id)
        }
        cleanupReferencesForDeletedWallpapers(deletedIds)
        if selectedWallpaperId == nil, let fallbackSelectionId {
            selectedWallpaperId = fallbackSelectionId
        }
        for victim in succeededItems {
            modelContext.delete(victim)
        }
        galleryLayoutAnimationRevision &+= 1
        saveStore()
        refreshAffectedWatchedFoldersAfterDeletion(affectedFolderIds: affectedFolderIds)
        QuickLookPreviewCoordinator.shared.syncWithCoordinatorState()

        Task {
            for h in deletedHashes {
                await OriginalImageSearcher.shared.invalidateCache(forKey: h)
                await DuplicateDetectionService.shared.invalidateCachedSignature(for: h)
            }
        }

        if !isInMemoryOnly && wasActiveOnDesktop && wallpapers.contains(where: { !$0.isGlobalBlocked }) {
            switchNextWallpaper(reason: "当前桌面壁纸已被删除")
        }

        let count = succeededItems.count
        let batchId = undoBatch.id
        let previewVisual = ToastLeadingVisual.wallpaperPreview(
            fileURL: leadFileURL,
            fileHash: leadFileHash,
            primaryHex: leadPrimaryHex,
            badgeSymbol: moveFilesToTrash ? "trash.fill" : "minus.circle.fill",
            badgeTintHex: moveFilesToTrash ? "#EF4444" : "#6366F1",
            extraCount: max(0, count - 1)
        )
        let undoAction = ToastAction(title: "撤回") { [weak self] in
            self?.undoWallpaperDeletion(batchId: batchId)
        }

        if moveFilesToTrash {
            let sizeSuffix: String = reclaimedBytes > 0
                ? " · \(ByteCountFormatter.string(fromByteCount: reclaimedBytes, countStyle: .file))"
                : ""
            if failedTrashCount > 0 {
                showToast(
                    "已将 \(count) 张壁纸移至废纸篓\(sizeSuffix)（\(failedTrashCount) 张权限受限跳过）",
                    leadingVisual: previewVisual,
                    action: undoAction
                )
            } else {
                showToast(
                    "已将 \(count) 张壁纸移至废纸篓\(sizeSuffix)",
                    leadingVisual: previewVisual,
                    action: undoAction
                )
            }
        } else {
            showToast(
                "已从图库移除 \(count) 张壁纸引用（原文件已保留）",
                leadingVisual: previewVisual,
                action: undoAction
            )
        }
        return count
    }

    /// 删除外部监听目录图片后即时校准对应目录 `indexedCount`，并在当前子目录被删空时平滑回退至父目录视图
    private func refreshAffectedWatchedFoldersAfterDeletion(affectedFolderIds: Set<UUID>) {
        guard !affectedFolderIds.isEmpty else { return }
        var changed = false
        for fid in affectedFolderIds {
            if let folder = watchedFolders.first(where: { $0.id == fid }) {
                let updatedCount = wallpapers.filter { $0.sourceFolderId == fid }.count
                if folder.indexedCount != updatedCount {
                    folder.indexedCount = updatedCount
                    changed = true
                }
            }
        }
        if case .folderSubgroup(let curFolderId, let subName) = selectedSection,
           affectedFolderIds.contains(curFolderId) {
            let hasRemainingInSubgroup = wallpapers.contains { wp in
                wp.sourceFolderId == curFolderId &&
                wp.tags.contains(where: { $0.source == .folder && $0.name == subName })
            }
            if !hasRemainingInSubgroup {
                selectedSection = watchedFolders.contains(where: { $0.id == curFolderId })
                    ? .folder(curFolderId)
                    : .allWallpapers
            }
        }
        if changed {
            try? modelContext.save()
        }
    }

    /// 统一清理即将从 SwiftData 删除的壁纸在选中态、打开弹窗、相册、规则与重复组中的所有引用（杜绝已删除 @Model 悬垂访问）
    private func cleanupReferencesForDeletedWallpapers(
        _ deletedIds: Set<UUID>,
        replacementByVictimId: [UUID: WallpaperItem] = [:]
    ) {
        guard !deletedIds.isEmpty else { return }

        removeOverwriteUndoBackups(forWallpaperIds: deletedIds)
        for deletedId in deletedIds {
            metadataAdoptionUndoByWallpaperId.removeValue(forKey: deletedId)
        }

        if let curSelected = selectedWallpaperId, deletedIds.contains(curSelected) {
            selectedWallpaperId = replacementByVictimId[curSelected]?.id
        }

        multiSelectedWallpaperIds.subtract(deletedIds)
        if multiSelectedWallpaperIds.count == 1 && manualMergeSheetGroup != nil {
            multiSelectedWallpaperIds.removeAll()
        }

        if let searching = searchingOriginalWallpaper, deletedIds.contains(searching.id) {
            searchingOriginalWallpaper = replacementByVictimId[searching.id]
        }

        if let manualGroup = manualMergeSheetGroup {
            let kept = manualGroup.members.filter { !deletedIds.contains($0.wallpaperId) }
            if kept.count < 2 {
                manualMergeSheetGroup = nil
            } else if kept.count != manualGroup.members.count {
                let rec = kept.first?.wallpaperId ?? manualGroup.recommendedMasterId
                manualMergeSheetGroup = DuplicateGroup(
                    id: manualGroup.id,
                    matchKind: manualGroup.matchKind,
                    similarityPercent: manualGroup.similarityPercent,
                    members: kept,
                    recommendedMasterId: rec
                )
            }
        }

        if let pending = pendingMetadataMutation {
            let targetWpId: UUID? = {
                switch pending {
                case .removeTag(let wpId, _, _),
                     .addManualTag(let wpId, _, _),
                     .changeStyleCategory(let wpId, _, _, _, _),
                     .reanalyzeSingleWallpaper(let wpId, _, _, _),
                     .syncPlatformMetadata(let wpId, _, _):
                    return wpId
                case .reanalyzeEntireLibrary:
                    return nil
                }
            }()
            if let wpId = targetWpId, deletedIds.contains(wpId) {
                pendingMetadataMutation = nil
            }
        }

        for album in albums where album.wallpaperIds.contains(where: { deletedIds.contains($0) }) {
            var updated: [UUID] = []
            var seen = Set<UUID>()
            for rawId in album.wallpaperIds {
                if deletedIds.contains(rawId) {
                    if let replacement = replacementByVictimId[rawId], !seen.contains(replacement.id) {
                        seen.insert(replacement.id)
                        updated.append(replacement.id)
                    }
                } else if !seen.contains(rawId) {
                    seen.insert(rawId)
                    updated.append(rawId)
                }
            }
            album.wallpaperIds = updated
        }

        for rule in rules {
            if let targetWpId = rule.targetWallpaperId, deletedIds.contains(targetWpId) {
                rule.targetWallpaperId = replacementByVictimId[targetWpId]?.id
            }
            if rule.excludedWallpaperIds.contains(where: { deletedIds.contains($0) }) {
                rule.excludedWallpaperIds.removeAll { deletedIds.contains($0) }
            }
        }

        for (screenId, activeId) in activeScreenWallpapers where deletedIds.contains(activeId) {
            if let replacement = replacementByVictimId[activeId] {
                activeScreenWallpapers[screenId] = replacement.id
            } else {
                activeScreenWallpapers.removeValue(forKey: screenId)
                activeScreenScalingModes.removeValue(forKey: screenId)
            }
        }
        for (slotKey, activeId) in activeSpaceWallpapers where deletedIds.contains(activeId) {
            if let replacement = replacementByVictimId[activeId] {
                activeSpaceWallpapers[slotKey] = replacement.id
            } else {
                activeSpaceWallpapers.removeValue(forKey: slotKey)
                activeSpaceScalingModes.removeValue(forKey: slotKey)
            }
        }
        for (persistKey, activeId) in persistedSpaceWallpapersBySlot where deletedIds.contains(activeId) {
            if let replacement = replacementByVictimId[activeId] {
                persistedSpaceWallpapersBySlot[persistKey] = replacement.id
            } else {
                persistedSpaceWallpapersBySlot.removeValue(forKey: persistKey)
                persistedSpaceScalingBySlot.removeValue(forKey: persistKey)
            }
        }

        pruneDuplicateGroupsContainingDeletedIds(deletedIds)
    }

    public func addManualTag(_ tagName: String, to item: WallpaperItem) {
        let trimmed = tagName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var list = item.tags
        list.insert(WallpaperTagEntry(name: trimmed, source: .manual), at: 0)
        item.tags = list
        saveStore()
        memorizeWallpaperMetadata(item)
    }

    public func removeTag(_ entry: WallpaperTagEntry, from item: WallpaperItem) {
        item.tags = item.tags.filter { $0.id != entry.id }
        saveStore()
        memorizeWallpaperMetadata(item)
    }

    public func updateStyleCategory(_ newCategory: WallpaperStyleCategory, for item: WallpaperItem) {
        guard item.styleCategory != newCategory else { return }
        item.styleCategory = newCategory
        saveStore()
        memorizeWallpaperMetadata(item)
        metadataMutationRevision &+= 1
    }

    // MARK: - 图片标签增删与题材分类变更二次确认工作流（防误触/误删保护）

    /// 图片标签或题材变更的待确认请求描述
    public enum PendingMetadataMutation: Identifiable, Equatable, Sendable {
        case removeTag(wallpaperId: UUID, wallpaperTitle: String, entry: WallpaperTagEntry)
        case addManualTag(wallpaperId: UUID, wallpaperTitle: String, tagName: String)
        case changeStyleCategory(
            wallpaperId: UUID,
            wallpaperTitle: String,
            oldCategory: WallpaperStyleCategory,
            newCategory: WallpaperStyleCategory,
            willLeaveCurrentStyleView: Bool
        )
        case reanalyzeSingleWallpaper(
            wallpaperId: UUID,
            wallpaperTitle: String,
            currentCategory: WallpaperStyleCategory,
            modelName: String
        )
        case syncPlatformMetadata(
            wallpaperId: UUID,
            wallpaperTitle: String,
            platform: WallpaperSourcePlatform
        )
        case reanalyzeEntireLibrary(totalCount: Int, modelName: String)

        public var id: String {
            switch self {
            case .removeTag(let wpId, _, let entry):
                return "removeTag-\(wpId.uuidString)-\(entry.id)"
            case .addManualTag(let wpId, _, let tagName):
                return "addTag-\(wpId.uuidString)-\(tagName)"
            case .changeStyleCategory(let wpId, _, let oldCat, let newCat, _):
                return "changeStyle-\(wpId.uuidString)-\(oldCat.rawValue)-\(newCat.rawValue)"
            case .reanalyzeSingleWallpaper(let wpId, _, _, _):
                return "reanalyzeSingle-\(wpId.uuidString)"
            case .syncPlatformMetadata(let wpId, _, let platform):
                return "syncMeta-\(wpId.uuidString)-\(platform.rawValue)"
            case .reanalyzeEntireLibrary(let count, _):
                return "reanalyzeAll-\(count)"
            }
        }

        public var alertTitle: String {
            switch self {
            case .removeTag(_, _, let entry):
                return "确认移除标签「\(entry.name)」？"
            case .addManualTag(_, _, let tagName):
                return "确认添加标签「\(tagName)」？"
            case .changeStyleCategory(_, _, _, let newCat, _):
                return "确认将题材变更为「\(newCat.rawValue)」？"
            case .reanalyzeSingleWallpaper:
                return "确认重新智能识别题材与标签？"
            case .syncPlatformMetadata(_, _, let platform):
                return "确认同步 \(platform.displayName) 原站标签？"
            case .reanalyzeEntireLibrary(let totalCount, _):
                return "确认重新打标全部 \(totalCount) 张壁纸？"
            }
        }

        public var alertMessage: String {
            switch self {
            case .removeTag(_, let title, let entry):
                return "将从壁纸《\(title)》中移除\(entry.source.displayName)「\(entry.name)」。移除后无法自动恢复，是否继续？"
            case .addManualTag(_, let title, let tagName):
                return "将为壁纸《\(title)》添加手动自定义标签「\(tagName)」。"
            case .changeStyleCategory(_, let title, let oldCat, let newCat, let willLeave):
                let leaveHint = willLeave ? "\n变更后该壁纸将移出当前正在浏览的「\(oldCat.rawValue)」分类列表。" : ""
                return "将壁纸《\(title)》的题材分类由「\(oldCat.rawValue)」变更为「\(newCat.rawValue)」。\(leaveHint)"
            case .reanalyzeSingleWallpaper(_, let title, let currentCat, let modelName):
                return "将使用「\(modelName)」重新分析《\(title)》，这可能会更新当前题材分类（\(currentCat.rawValue)）并刷新 AI 识别标签。手动添加、文件夹与原站标签将予以保留。"
            case .syncPlatformMetadata(_, let title, let platform):
                return "将从 \(platform.displayName) 重新拉取《\(title)》的官方标签与原始命名，并可能根据原站标签自动校准题材分类（手动与文件夹标签将予以保留）。"
            case .reanalyzeEntireLibrary(let totalCount, let modelName):
                return "将使用「\(modelName)」在后台重新校准全图库 \(totalCount) 张壁纸的题材分类与 AI 识别标签。手动、文件夹与原站标签将 100% 保留，但此前手动修改过的单图题材可能会被重新归类。"
            }
        }

        public var confirmButtonTitle: String {
            switch self {
            case .removeTag:
                return "确认移除"
            case .addManualTag:
                return "确认添加"
            case .changeStyleCategory:
                return "确认变更"
            case .reanalyzeSingleWallpaper:
                return "重新识别"
            case .syncPlatformMetadata:
                return "确认同步"
            case .reanalyzeEntireLibrary:
                return "开始重打标"
            }
        }

        public var isDestructive: Bool {
            if case .removeTag = self {
                return true
            }
            return false
        }
    }

    /// 请求移除单条图片标签（弹出二次确认对话框，防止点击标签搜索时误触删除）
    public func requestRemoveTag(_ entry: WallpaperTagEntry, from item: WallpaperItem) {
        pendingMetadataMutation = .removeTag(
            wallpaperId: item.id,
            wallpaperTitle: item.displayTitle,
            entry: entry
        )
    }

    /// 请求添加手动自定义标签（若已存在同名标签则直接轻提示，否则弹出二次确认）
    @discardableResult
    public func requestAddManualTag(_ tagName: String, to item: WallpaperItem) -> Bool {
        let trimmed = tagName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if item.tags.contains(where: { $0.name.lowercased() == trimmed.lowercased() }) {
            manualTagAddedToken &+= 1
            showToast("该壁纸已包含标签「\(trimmed)」")
            return false
        }
        pendingMetadataMutation = .addManualTag(
            wallpaperId: item.id,
            wallpaperTitle: item.displayTitle,
            tagName: trimmed
        )
        return true
    }

    /// 请求手动变更壁纸题材分类（未确认前不改写底层数据，并同步重置下拉框选中态）
    public func requestStyleCategoryChange(to newCategory: WallpaperStyleCategory, for item: WallpaperItem) {
        guard newCategory != item.styleCategory else { return }
        let willLeave = (selectedSection == .style(item.styleCategory))
        metadataMutationRevision &+= 1
        pendingMetadataMutation = .changeStyleCategory(
            wallpaperId: item.id,
            wallpaperTitle: item.displayTitle,
            oldCategory: item.styleCategory,
            newCategory: newCategory,
            willLeaveCurrentStyleView: willLeave
        )
    }

    /// 请求对单张壁纸重新运行本地 AI 题材分类与标签识别（弹出二次确认）
    public func requestReanalyzeWallpaper(_ item: WallpaperItem) {
        guard !inFlightAnalysisIds.contains(item.id) else {
            showToast("该壁纸正在后台识别中...")
            return
        }
        guard StorageService.shared.isSupportedImageFile(item.fileURL) else {
            showToast("文件未下载至本地或不存在，已跳过云端占位项")
            return
        }
        pendingMetadataMutation = .reanalyzeSingleWallpaper(
            wallpaperId: item.id,
            wallpaperTitle: item.displayTitle,
            currentCategory: item.styleCategory,
            modelName: activeRunningAIModelName
        )
    }

    /// 请求从原站重新同步官方标签与题材校准（弹出二次确认）
    public func requestSyncSinglePlatformMetadata(for item: WallpaperItem) {
        guard item.artworkId != nil else { return }
        guard !inFlightMetadataIds.contains(item.id) else {
            showToast("正在同步该壁纸原站信息...")
            return
        }
        pendingMetadataMutation = .syncPlatformMetadata(
            wallpaperId: item.id,
            wallpaperTitle: item.displayTitle,
            platform: item.sourcePlatform
        )
    }

    /// 请求对全图库执行批量智能重打标与题材校准（弹出二次确认）
    public func requestReanalyzeEntireLibrary() {
        let validCount = wallpapers.filter { !$0.isGlobalBlocked }.count
        guard validCount > 0 else {
            showToast("当前图库中没有可分析的壁纸")
            return
        }
        pendingMetadataMutation = .reanalyzeEntireLibrary(
            totalCount: validCount,
            modelName: activeRunningAIModelName
        )
    }

    /// 用户确认执行标签或题材变更（支持传入 Alert 闭包捕获的快照，免疫 SwiftUI 弹窗关闭时序差异）
    public func confirmMetadataMutation(_ explicitMutation: PendingMetadataMutation? = nil) {
        guard let mutation = explicitMutation ?? pendingMetadataMutation else { return }
        pendingMetadataMutation = nil
        metadataMutationRevision &+= 1

        switch mutation {
        case .removeTag(let wpId, _, let entry):
            guard let target = wallpapers.first(where: { $0.id == wpId }) else { return }
            removeTag(entry, from: target)
            showToast("已移除标签「\(entry.name)」")

        case .addManualTag(let wpId, _, let tagName):
            guard let target = wallpapers.first(where: { $0.id == wpId }) else { return }
            addManualTag(tagName, to: target)
            manualTagAddedToken &+= 1
            showToast("已添加标签「\(tagName)」")

        case .changeStyleCategory(let wpId, _, _, let newCat, _):
            guard let target = wallpapers.first(where: { $0.id == wpId }) else { return }
            updateStyleCategory(newCat, for: target)
            showToast("已将题材变更为「\(newCat.rawValue)」")

        case .reanalyzeSingleWallpaper(let wpId, _, _, _):
            guard let target = wallpapers.first(where: { $0.id == wpId }) else { return }
            reanalyzeWallpaper(target)

        case .syncPlatformMetadata(let wpId, _, _):
            guard let target = wallpapers.first(where: { $0.id == wpId }) else { return }
            syncSinglePlatformMetadata(for: target, silent: false)

        case .reanalyzeEntireLibrary:
            reanalyzeEntireLibrary()
        }
    }

    /// 用户取消待确认的标签或题材变更（保持原有数据与控件状态零篡改）
    public func cancelPendingMetadataMutation() {
        pendingMetadataMutation = nil
        metadataMutationRevision &+= 1
    }

    // MARK: - 点击标签与属性特征一键触发相关搜索联动

    /// 判断指定标签当前是否处于画廊筛选激活态（不区分大小写，兼容标签胶囊与搜索框词元）
    public func isTagActivelyFiltered(_ tagName: String) -> Bool {
        let normalized = tagName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty else { return false }
        if galleryFilter.requiredTags.contains(where: {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == normalized
        }) {
            return true
        }
        let kwTokens = galleryFilter.searchKeyword
            .lowercased()
            .split(separator: " ")
            .map(String.init)
        return kwTokens.contains(normalized)
    }

    /// 从当前画廊筛选条件中移除指定标签
    public func removeFilteredTag(_ tagName: String) {
        let normalized = tagName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty else { return }

        galleryFilter.requiredTags.removeAll {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == normalized
        }

        let rawTokens = galleryFilter.searchKeyword.split(separator: " ").map(String.init)
        if rawTokens.contains(where: { $0.lowercased() == normalized }) {
            galleryFilter.searchKeyword = rawTokens
                .filter { $0.lowercased() != normalized }
                .joined(separator: " ")
        }
    }

    /// 点击标签一键触发相关搜索（默认全图库相关检索，再次点击已激活标签可取消；append=true 时在当前列表原地叠加多标签交集筛选）
    public func searchByTag(_ tagName: String, append: Bool = false, anchorItem: WallpaperItem? = nil) {
        let trimmed = tagName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        if let anchor = anchorItem, selectedWallpaperId == nil {
            selectedWallpaperId = anchor.id
        }

        if append {
            ensureGalleryBrowsingContext()
            if isTagActivelyFiltered(trimmed) {
                removeFilteredTag(trimmed)
            } else {
                galleryFilter.requiredTags.append(trimmed)
                showToast("已叠加筛选 #\(trimmed)（共 \(filteredWallpapers.count) 张）")
            }
            return
        }

        // 单击唯一已激活的同一个标签 -> 一键取消该标签搜索
        let onlyThisTagActive = isTagActivelyFiltered(trimmed) && galleryFilter.requiredTags.count <= 1
        if onlyThisTagActive {
            removeFilteredTag(trimmed)
            return
        }

        // 切换至全图库视野（除非用户当前专门在「已屏蔽列表」内排查），确保跨文件夹与跨题材搜出全部相关壁纸
        if selectedSection != .allWallpapers && selectedSection != .blocked {
            selectedSection = .allWallpapers
        }
        galleryFilter = SmartFilterCriteria(requiredTags: [trimmed])
        showToast("找到 \(filteredWallpapers.count) 张「\(trimmed)」相关壁纸")
    }

    private func ensureGalleryBrowsingContext(anchorItem: WallpaperItem? = nil) {
        if let anchor = anchorItem, selectedWallpaperId == nil {
            selectedWallpaperId = anchor.id
        }
        switch selectedSection {
        case .discover, .rulesEngine, .webCollector, .duplicateMerger, .settings, .activeOnDesktop:
            selectedSection = .allWallpapers
        default:
            break
        }
    }

    /// 详情检视器点击色系徽章联动筛选
    public func toggleColorCategoryFilter(_ category: StandardColorCategory, anchorItem: WallpaperItem? = nil) {
        ensureGalleryBrowsingContext(anchorItem: anchorItem)
        if galleryFilter.colorCategories.contains(category) {
            galleryFilter.colorCategories.remove(category)
        } else {
            galleryFilter.colorCategories.insert(category)
        }
    }

    /// 详情检视器点击明暗度徽章联动筛选
    public func toggleBrightnessFilter(_ level: BrightnessLevel, anchorItem: WallpaperItem? = nil) {
        ensureGalleryBrowsingContext(anchorItem: anchorItem)
        if galleryFilter.brightnessLevels.contains(level) {
            galleryFilter.brightnessLevels.remove(level)
        } else {
            galleryFilter.brightnessLevels.insert(level)
        }
    }

    /// 详情检视器点击冷暖调徽章联动筛选
    public func toggleWarmthFilter(_ level: WarmthLevel, anchorItem: WallpaperItem? = nil) {
        ensureGalleryBrowsingContext(anchorItem: anchorItem)
        if galleryFilter.warmthLevels.contains(level) {
            galleryFilter.warmthLevels.remove(level)
        } else {
            galleryFilter.warmthLevels.insert(level)
        }
    }

    public func createAlbum(name: String, iconName: String = "photo.stack.fill") {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let album = AlbumItem(name: trimmed, iconName: iconName, sortOrder: albums.count)
        modelContext.insert(album)
        saveStore()
        showToast("已创建相册「\(trimmed)」")
    }

    public func deleteAlbum(_ album: AlbumItem) {
        if case .album(let id) = selectedSection, id == album.id {
            selectedSection = .allWallpapers
        }
        modelContext.delete(album)
        saveStore()
        showToast("已删除相册")
    }

    public func toggleWallpaper(_ item: WallpaperItem, inAlbum album: AlbumItem) {
        if let idx = album.wallpaperIds.firstIndex(of: item.id) {
            album.wallpaperIds.remove(at: idx)
            showToast("已从「\(album.name)」移除")
        } else {
            album.wallpaperIds.append(item.id)
            showToast("已添加至相册「\(album.name)」")
        }
        saveStore()
    }

    // MARK: - 自动化规则引擎编排与桌面壁纸应用

    private func setupEnvironmentAndRuleEngine() {
        WallpaperApplier.shared.transitionStyle = transitionStyle
        contextMonitor.onEnvironmentChanged = { [weak self] _, reason in
            guard let self = self else { return }
            self.applyAppLogoToRuntime()
            self.evaluateAndApplyRules(reason: reason, forceSwitch: false)
        }
        contextMonitor.onActiveSpaceChanged = { [weak self] in
            guard let self = self else { return }
            self.synchronizeActiveWallpapersForCurrentSpaceIfNeeded()
        }
        contextMonitor.startMonitoring()

        // 1. 启动时恢复持久化的各屏幕壁纸映射，并对尚无记录的屏幕比对认领当前系统壁纸
        reconcileInitialDesktopWallpapers()
        // 2. 初始化读取当前环境并评估获胜规则快照
        evaluateCurrentWinningRuleOnly()
        // 3. 启动第 0 秒即刻静默挂载原生桌面托底层（消除启动后首个轮播周期内裸露系统文件夹轮播壁纸的真空期）
        mountInitialDesktopOverlaysIfNeeded()
        scheduleRotationTimer()
    }

    /// 从屏幕 ID（形如 "30_虚拟 199:139"）提取显示器可读名称，供 NSScreenNumber 漂移时无缝继承壁纸
    internal static func extractScreenName(fromScreenId screenId: String) -> String {
        if let idx = screenId.firstIndex(of: "_") {
            let sub = String(screenId[screenId.index(after: idx)...])
            if !sub.isEmpty { return sub }
        }
        return screenId
    }

    /// 构造运行时屏幕 + 桌面空间复合槽位键（形如 "4_GX321UR::3"）
    public static func makeSpaceSlotKey(screenId: String, spaceNumber: UInt64) -> String {
        "\(screenId)::\(spaceNumber)"
    }

    internal static func parseSpaceSlotKey(_ slotKey: String) -> (screenId: String, spaceNumber: UInt64)? {
        guard let range = slotKey.range(of: "::", options: .backwards) else { return nil }
        let screenId = String(slotKey[..<range.lowerBound])
        let numStr = String(slotKey[range.upperBound...])
        guard !screenId.isEmpty, let spNum = UInt64(numStr) else { return nil }
        return (screenId, spNum)
    }

    internal static func makePersistentSpaceSlotKey(screenName: String, spaceStableKey: String) -> String {
        "\(screenName)::\(spaceStableKey)"
    }

    internal static func makePersistentSpaceOrdinalKey(screenName: String, ordinalIndex: Int) -> String {
        "\(screenName)::ordinal_\(ordinalIndex)"
    }

    /// 获取指定显示器下的常规桌面空间列表（按桌面 1、桌面 2… 顺序排列，保底至少 1 个桌面）
    public func spaces(for screen: ConnectedScreenInfo) -> [DesktopSpaceInfo] {
        let detected = environment.spaces(forScreenId: screen.id)
        if !detected.isEmpty {
            return detected
        }
        return [DesktopSpaceInfo(spaceNumber: 1, spaceUUID: "", ordinalIndex: 1, isActive: true)]
    }

    /// 获取指定显示器当前正处于激活态的常规桌面空间
    public func activeSpace(for screen: ConnectedScreenInfo) -> DesktopSpaceInfo {
        let list = spaces(for: screen)
        return list.first(where: \.isActive) ?? list[0]
    }

    /// 主显示器下的所有常规桌面空间列表
    public var primaryScreenSpaces: [DesktopSpaceInfo] {
        guard let first = environment.screens.first else { return [] }
        return spaces(for: first)
    }

    /// 主显示器当前激活的常规桌面空间
    public var primaryActiveSpace: DesktopSpaceInfo? {
        guard let first = environment.screens.first else { return nil }
        return activeSpace(for: first)
    }

    /// 查询指定显示器与特定桌面空间当前分配的壁纸 ID
    public func activeWallpaperId(for screen: ConnectedScreenInfo, space: DesktopSpaceInfo) -> UUID? {
        if isIndependentSpaceWallpaperMode {
            let slotKey = Self.makeSpaceSlotKey(screenId: screen.id, spaceNumber: space.spaceNumber)
            if let spWp = activeSpaceWallpapers[slotKey] {
                return spWp
            }
            if space.isActive {
                return activeScreenWallpapers[screen.id]
            }
            return nil
        }
        return activeScreenWallpapers[screen.id]
    }

    /// 查询指定显示器与特定桌面空间当前分配的壁纸实体
    public func activeWallpaper(for screen: ConnectedScreenInfo, space: DesktopSpaceInfo) -> WallpaperItem? {
        guard let wpId = activeWallpaperId(for: screen, space: space) else { return nil }
        return wallpapers.first(where: { $0.id == wpId && !$0.isGlobalBlocked })
    }

    /// 当前 macOS「系统设置 -> 墙纸」是否开启了「在所有空间中显示」
    public var isMacOSSystemShowOnAllSpacesEnabled: Bool {
        guard !isInMemoryOnly else { return false }
        return WallpaperApplier.isSystemShowOnAllSpacesEnabled()
    }

    @ObservationIgnored private var isSuppressingSpaceModeSideEffects: Bool = false

    private func persistActiveScreenDesktopState() {
        guard !isBatchUpdatingDesktopState else { return }
        for (screenId, wpId) in activeScreenWallpapers {
            let name = Self.extractScreenName(fromScreenId: screenId)
            persistedWallpapersByScreenName[name] = wpId
        }
        for (screenId, mode) in activeScreenScalingModes {
            let name = Self.extractScreenName(fromScreenId: screenId)
            persistedScalingByScreenName[name] = mode
        }

        // 将当前各桌面空间壁纸同步归档至按屏幕名 + 稳定空间键 / 桌面序号索引的持久化映射
        let screensById = Dictionary(environment.screens.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for (slotKey, wpId) in activeSpaceWallpapers {
            guard let parsed = Self.parseSpaceSlotKey(slotKey) else { continue }
            let screenName = screensById[parsed.screenId]?.localizedName ?? Self.extractScreenName(fromScreenId: parsed.screenId)
            if let scInfo = screensById[parsed.screenId],
               let spInfo = spaces(for: scInfo).first(where: { $0.spaceNumber == parsed.spaceNumber }) {
                persistedSpaceWallpapersBySlot[Self.makePersistentSpaceSlotKey(screenName: screenName, spaceStableKey: spInfo.stableSlotKey)] = wpId
                persistedSpaceWallpapersBySlot[Self.makePersistentSpaceOrdinalKey(screenName: screenName, ordinalIndex: spInfo.ordinalIndex)] = wpId
            } else {
                persistedSpaceWallpapersBySlot["\(screenName)::space_\(parsed.spaceNumber)"] = wpId
            }
        }
        for (slotKey, mode) in activeSpaceScalingModes {
            guard let parsed = Self.parseSpaceSlotKey(slotKey) else { continue }
            let screenName = screensById[parsed.screenId]?.localizedName ?? Self.extractScreenName(fromScreenId: parsed.screenId)
            if let scInfo = screensById[parsed.screenId],
               let spInfo = spaces(for: scInfo).first(where: { $0.spaceNumber == parsed.spaceNumber }) {
                persistedSpaceScalingBySlot[Self.makePersistentSpaceSlotKey(screenName: screenName, spaceStableKey: spInfo.stableSlotKey)] = mode
                persistedSpaceScalingBySlot[Self.makePersistentSpaceOrdinalKey(screenName: screenName, ordinalIndex: spInfo.ordinalIndex)] = mode
            } else {
                persistedSpaceScalingBySlot["\(screenName)::space_\(parsed.spaceNumber)"] = mode
            }
        }

        guard !isInMemoryOnly, !isLoadingPreferences else { return }
        let defaults = UserDefaults.standard

        let rawWpMap = activeScreenWallpapers.mapValues(\.uuidString)
        if let data = try? JSONEncoder().encode(rawWpMap) {
            defaults.set(data, forKey: "AuraWall.ActiveScreenWallpapersJSON")
        }
        let rawNameMap = persistedWallpapersByScreenName.mapValues(\.uuidString)
        if let data = try? JSONEncoder().encode(rawNameMap) {
            defaults.set(data, forKey: "AuraWall.ActiveScreenWallpapersByNameJSON")
        }
        let rawScaleMap = activeScreenScalingModes.mapValues(\.rawValue)
        if let data = try? JSONEncoder().encode(rawScaleMap) {
            defaults.set(data, forKey: "AuraWall.ActiveScreenScalingModesJSON")
        }
        let rawScaleNameMap = persistedScalingByScreenName.mapValues(\.rawValue)
        if let data = try? JSONEncoder().encode(rawScaleNameMap) {
            defaults.set(data, forKey: "AuraWall.ActiveScreenScalingByNameJSON")
        }
        let rawSpaceWpMap = persistedSpaceWallpapersBySlot.mapValues(\.uuidString)
        if let data = try? JSONEncoder().encode(rawSpaceWpMap) {
            defaults.set(data, forKey: "AuraWall.ActiveSpaceWallpapersBySlotJSON")
        }
        let rawSpaceScaleMap = persistedSpaceScalingBySlot.mapValues(\.rawValue)
        if let data = try? JSONEncoder().encode(rawSpaceScaleMap) {
            defaults.set(data, forKey: "AuraWall.ActiveSpaceScalingBySlotJSON")
        }
    }

    /// 内部统一桌面渲染派发器：对真实物理 NSScreen 调用 WallpaperApplier，在模拟屏幕/无头测试环境下校验文件可用性后落状态
    @discardableResult
    private func applyWallpaperToDesktopSurface(
        item: WallpaperItem,
        screen: ConnectedScreenInfo,
        space: DesktopSpaceInfo?,
        allScreenSpaces: [DesktopSpaceInfo] = [],
        scalingMode: WallpaperScalingMode,
        preferDark: Bool,
        transition: WallpaperTransitionStyle? = nil,
        syncToSystem: Bool = true
    ) -> Bool {
        if let nsScreen = WallpaperApplier.shared.findNSScreen(matching: screen) {
            return WallpaperApplier.shared.applyWallpaper(
                fileURL: item.fileURL,
                primaryHex: item.primaryHex,
                scalingMode: scalingMode,
                preferDarkBackdrop: preferDark,
                to: nsScreen,
                targetSpaceNumber: space?.spaceNumber,
                isTargetSpaceCurrentlyActive: space?.isActive ?? true,
                siblingSpaceNumbersOnScreen: allScreenSpaces.map(\.spaceNumber),
                transition: transition,
                syncToSystem: syncToSystem
            )
        }
        if isInMemoryOnly || WallpaperApplier.shared.isRunningTests {
            if FileManager.default.fileExists(atPath: item.filePath) {
                return WallpaperApplier.isLocalRegularImageFileAvailable(at: item.fileURL)
            }
            return isInMemoryOnly
        }
        return false
    }

    /// 从持久化槽位中查找某屏幕特定桌面空间上次记忆的壁纸与缩放模式
    private func lookupPersistedSpaceAssignment(
        screenName: String,
        space: DesktopSpaceInfo
    ) -> (wallpaperId: UUID?, scalingMode: WallpaperScalingMode?) {
        let stableKey = Self.makePersistentSpaceSlotKey(screenName: screenName, spaceStableKey: space.stableSlotKey)
        let ordinalKey = Self.makePersistentSpaceOrdinalKey(screenName: screenName, ordinalIndex: space.ordinalIndex)
        let wpId = persistedSpaceWallpapersBySlot[stableKey] ?? persistedSpaceWallpapersBySlot[ordinalKey]
        let scale = persistedSpaceScalingBySlot[stableKey] ?? persistedSpaceScalingBySlot[ordinalKey]
        return (wpId, scale)
    }

    /// 构建指定屏幕当前生效模式下的可用候选壁纸池
    private func currentCandidatesForScreen(_ sc: ConnectedScreenInfo) -> [WallpaperItem] {
        let checkFiles = !isInMemoryOnly
        if rotationSourceMode == .smartRules {
            return RuleEngine.candidateWallpapers(
                for: activeRule,
                screen: sc,
                allWallpapers: wallpapers,
                albums: albums,
                fallbackFollowAppearance: fallbackFollowAppearance,
                fallbackEnforceResolution: enforceAdaptiveResolutionInRotation,
                currentAppearance: environment.appearance,
                allowR18: allowLocalR18InRotation,
                checkFileExistence: checkFiles
            )
        } else {
            let scale = fallbackScalingMode
            return RuleEngine.candidateWallpapersForDirectRotation(
                mode: rotationSourceMode,
                customPlaylist: customRotationPlaylist,
                screen: sc,
                allWallpapers: wallpapers,
                albums: albums,
                scalingMode: scale,
                followAppearance: fallbackFollowAppearance,
                enforceResolutionCheck: enforceAdaptiveResolutionInRotation,
                currentAppearance: environment.appearance,
                allowR18: allowLocalR18InRotation,
                checkFileExistence: checkFiles
            )
        }
    }

    /// 在「所有屏幕同步同一张」策略下，挑选与主屏幕同画幅中分辨率档位最高的显示器作为选图基准（避免 2K 主屏 + 4K 副屏同步同一张时抽到 1080P 壁纸导致 4K 副屏模糊）
    internal static func syncSameReferenceScreen(from screens: [ConnectedScreenInfo]) -> ConnectedScreenInfo? {
        guard let primary = screens.first else { return nil }
        let sameAspectHighestRes = screens
            .filter { $0.aspectCategory == primary.aspectCategory }
            .max { $0.resolutionTier < $1.resolutionTier }
        return sameAspectHighestRes ?? primary
    }

    /// 响应用户在 UI 中切换「所有桌面统一壁纸」与「每个桌面独立壁纸」模式
    private func handleDesktopSpaceModeChanged(
        from oldMode: DesktopSpaceWallpaperMode,
        to newMode: DesktopSpaceWallpaperMode
    ) {
        guard !isSuppressingSpaceModeSideEffects else { return }
        contextMonitor.refreshSpacesTopologyOnly()

        guard !environment.screens.isEmpty, !wallpapers.isEmpty else { return }

        switch newMode {
        case .independentPerSpace:
            isDesktopReleasedToSystem = false
            // 当前激活桌面优先继承当前屏幕正在显示的壁纸以保持眼前画面平稳，其他尚未拥有独立不重复壁纸的桌面自动抽取不同壁纸
            for sc in environment.screens {
                let curActSpace = activeSpace(for: sc)
                let curSlot = Self.makeSpaceSlotKey(screenId: sc.id, spaceNumber: curActSpace.spaceNumber)
                if activeSpaceWallpapers[curSlot] == nil, let curScreenWp = activeScreenWallpapers[sc.id] {
                    activeSpaceWallpapers[curSlot] = curScreenWp
                    if let curScale = activeScreenScalingModes[sc.id] {
                        activeSpaceScalingModes[curSlot] = curScale
                    }
                }
            }
            _ = reconcileConnectedScreensAndRestoreOverlays(allowDispatchForUncoveredScreens: true)
            let totalSpaces = environment.totalDesktopSpaceCount
            if totalSpaces >= 2 {
                showToast("已开启多桌面独立壁纸（已为 \(totalSpaces) 个桌面空间分配不同壁纸）")
            } else {
                showToast("已开启多桌面独立壁纸（新增桌面空间后将自动分配不同壁纸）")
            }

        case .unifiedAcrossSpaces:
            guard !isDesktopReleasedToSystem, activeTrialSession == nil else {
                showToast("已恢复所有桌面空间统一壁纸")
                return
            }
            let preferDark = (environment.appearance == .dark)
            for sc in environment.screens {
                let curAct = activeSpace(for: sc)
                let curSlot = Self.makeSpaceSlotKey(screenId: sc.id, spaceNumber: curAct.spaceNumber)
                let targetId = activeSpaceWallpapers[curSlot] ?? activeScreenWallpapers[sc.id]
                let scale = activeSpaceScalingModes[curSlot] ?? activeScreenScalingModes[sc.id] ?? activeRule?.scalingMode ?? fallbackScalingMode
                if let wpId = targetId,
                   let item = wallpapers.first(where: { $0.id == wpId && !$0.isGlobalBlocked }) {
                    if applyWallpaperToDesktopSurface(
                        item: item,
                        screen: sc,
                        space: nil,
                        scalingMode: scale,
                        preferDark: preferDark,
                        transition: WallpaperTransitionStyle.none,
                        syncToSystem: true
                    ) {
                        activeScreenWallpapers[sc.id] = item.id
                        activeScreenScalingModes[sc.id] = scale
                    }
                }
            }
            showToast("已恢复所有桌面空间统一壁纸")
        }
    }

    /// 启动时恢复持久化的显示器壁纸映射（兼容 NSScreenNumber 漂移）或认领当前系统正在展示的图库壁纸
    private func reconcileInitialDesktopWallpapers() {
        guard !wallpapers.isEmpty else { return }
        var validItemsById: [UUID: WallpaperItem] = [:]
        var pathIndex: [String: UUID] = [:]
        for wp in wallpapers where !wp.isGlobalBlocked {
            validItemsById[wp.id] = wp
            let stdPath = wp.fileURL.resolvingSymlinksInPath().standardizedFileURL.path
            pathIndex[stdPath] = wp.id
        }

        // 剔除已失效或被全局屏蔽的旧持久化记录
        for (screenId, wpId) in activeScreenWallpapers {
            if let item = validItemsById[wpId], FileManager.default.fileExists(atPath: item.filePath) {
                continue
            }
            activeScreenWallpapers.removeValue(forKey: screenId)
        }

        for sc in environment.screens where activeScreenWallpapers[sc.id] == nil {
            // 优先按显示器名称继承上次持久化分配的图库壁纸（解决重启或虚拟屏重连后 NSScreenNumber 变动）
            if let byNameId = persistedWallpapersByScreenName[sc.localizedName],
               let item = validItemsById[byNameId],
               FileManager.default.fileExists(atPath: item.filePath) {
                activeScreenWallpapers[sc.id] = byNameId
                if activeScreenScalingModes[sc.id] == nil,
                   let savedScale = persistedScalingByScreenName[sc.localizedName] {
                    activeScreenScalingModes[sc.id] = savedScale
                }
                continue
            }

            // 其次尝试比对当前系统壁纸原文件路径进行无感认领
            guard let nsScreen = WallpaperApplier.shared.findNSScreen(matching: sc),
                  let currentURL = NSWorkspace.shared.desktopImageURL(for: nsScreen) else {
                continue
            }
            let currentStd = currentURL.resolvingSymlinksInPath().standardizedFileURL.path
            if let matchedId = pathIndex[currentStd] {
                activeScreenWallpapers[sc.id] = matchedId
            }
        }

        // 恢复各桌面空间的持久化独立壁纸映射
        for (slotKey, wpId) in activeSpaceWallpapers {
            if let item = validItemsById[wpId], FileManager.default.fileExists(atPath: item.filePath) {
                continue
            }
            activeSpaceWallpapers.removeValue(forKey: slotKey)
        }
        for sc in environment.screens {
            for sp in spaces(for: sc) {
                let slotKey = Self.makeSpaceSlotKey(screenId: sc.id, spaceNumber: sp.spaceNumber)
                guard activeSpaceWallpapers[slotKey] == nil else { continue }
                let persisted = lookupPersistedSpaceAssignment(screenName: sc.localizedName, space: sp)
                if let savedId = persisted.wallpaperId,
                   let item = validItemsById[savedId],
                   FileManager.default.fileExists(atPath: item.filePath) {
                    activeSpaceWallpapers[slotKey] = savedId
                    if let savedScale = persisted.scalingMode {
                        activeSpaceScalingModes[slotKey] = savedScale
                    }
                }
            }
        }
    }

    /// 启动时立即为所有在线显示器挂载原生桌面托底层（并在未暂停时为尚无壁纸的屏幕派发首张壁纸）
    private func mountInitialDesktopOverlaysIfNeeded() {
        guard !isDesktopReleasedToSystem, !wallpapers.isEmpty else { return }
        reconcileConnectedScreensAndRestoreOverlays(
            allowDispatchForUncoveredScreens: !isEnginePaused && !isWallpaperLocked
        )
    }

    /// 对齐所有当前在线显示器的壁纸映射与原生桌面托底层（全模式通用：覆盖启动、多桌面空间增删、显示器热插拔、虚拟屏重连与合盖休眠唤醒）
    @discardableResult
    public func reconcileConnectedScreensAndRestoreOverlays(allowDispatchForUncoveredScreens: Bool) -> Int {
        guard !isDesktopReleasedToSystem, activeTrialSession == nil else { return 0 }
        let screens = environment.screens
        guard !screens.isEmpty else { return 0 }

        let liveIds = Set(screens.map(\.id))
        let staleIds = activeScreenWallpapers.keys.filter { !liveIds.contains($0) }
        for oldId in staleIds {
            if let wpId = activeScreenWallpapers.removeValue(forKey: oldId) {
                let oldName = Self.extractScreenName(fromScreenId: oldId)
                persistedWallpapersByScreenName[oldName] = wpId
            }
            if let oldScale = activeScreenScalingModes.removeValue(forKey: oldId) {
                let oldName = Self.extractScreenName(fromScreenId: oldId)
                persistedScalingByScreenName[oldName] = oldScale
            }
        }

        if isIndependentSpaceWallpaperMode {
            return reconcileIndependentSpaceOverlays(
                screens: screens,
                allowDispatchForUncoveredSpaces: allowDispatchForUncoveredScreens
            )
        }

        let preferDark = (environment.appearance == .dark)
        var restoredOrDispatchedCount = 0
        var usedIds = Set(activeScreenWallpapers.values)

        for sc in screens {
            if activeScreenWallpapers[sc.id] == nil,
               let byNameId = persistedWallpapersByScreenName[sc.localizedName],
               let item = wallpapers.first(where: { $0.id == byNameId && !$0.isGlobalBlocked && (allowLocalR18InRotation || !$0.isR18) }),
               (isInMemoryOnly || FileManager.default.fileExists(atPath: item.filePath)) {
                activeScreenWallpapers[sc.id] = byNameId
                if activeScreenScalingModes[sc.id] == nil,
                   let savedScale = persistedScalingByScreenName[sc.localizedName] {
                    activeScreenScalingModes[sc.id] = savedScale
                }
                usedIds.insert(byNameId)
            }

            let liveNSScreen = WallpaperApplier.shared.findNSScreen(matching: sc)
            guard liveNSScreen != nil || isInMemoryOnly || WallpaperApplier.shared.isRunningTests else { continue }

            // 1. 该显示器已有目标壁纸：若已被禁止轮播 R-18 且该图属于 R-18，清除残留映射以便下方安全重抽；否则零动画补挂
            if let targetId = activeScreenWallpapers[sc.id],
               let item = wallpapers.first(where: { $0.id == targetId && !$0.isGlobalBlocked }) {
                if item.isR18 && !allowLocalR18InRotation && !showLocalR18InGallery {
                    activeScreenWallpapers.removeValue(forKey: sc.id)
                    usedIds.remove(targetId)
                } else if isInMemoryOnly || FileManager.default.fileExists(atPath: item.filePath) {
                    let alreadyVisible = liveNSScreen.map { WallpaperApplier.shared.hasVisibleOverlay(for: $0) } ?? false
                    if !alreadyVisible {
                        let scaling = activeScreenScalingModes[sc.id] ?? activeRule?.scalingMode ?? fallbackScalingMode
                        if applyWallpaperToDesktopSurface(
                            item: item,
                            screen: sc,
                            space: nil,
                            scalingMode: scaling,
                            preferDark: preferDark,
                            transition: WallpaperTransitionStyle.none,
                            syncToSystem: true
                        ) {
                            restoredOrDispatchedCount += 1
                        }
                    }
                    continue
                }
            }

            // 2. 全新接入且尚无壁纸记录的显示器：若允许自动派发，按当前生效轮播模式为其抽取一张匹配壁纸
            guard allowDispatchForUncoveredScreens else { continue }
            let rule = activeRule
            let scalingMode = (rotationSourceMode == .smartRules ? rule?.scalingMode : nil) ?? fallbackScalingMode
            let shuffle = rotationSourceMode == .smartRules ? (rule?.shuffleOrder ?? true) : directRotationShuffle

            var candidates = currentCandidatesForScreen(sc)
            let nonDup = candidates.filter { !usedIds.contains($0.id) }
            if !nonDup.isEmpty { candidates = nonDup }

            guard let chosen = RuleEngine.pickNextWallpaper(
                from: candidates,
                currentWallpaperId: nil,
                shuffle: shuffle,
                sequentialCursor: &sequentialCursor
            ) else { continue }

            if applyWallpaperToDesktopSurface(
                item: chosen,
                screen: sc,
                space: nil,
                scalingMode: scalingMode,
                preferDark: preferDark,
                transition: WallpaperTransitionStyle.none,
                syncToSystem: true
            ) {
                activeScreenWallpapers[sc.id] = chosen.id
                activeScreenScalingModes[sc.id] = scalingMode
                usedIds.insert(chosen.id)
                chosen.lastUsedAt = Date()
                restoredOrDispatchedCount += 1
            }
        }

        if restoredOrDispatchedCount > 0 {
            try? modelContext.save()
        }
        return restoredOrDispatchedCount
    }

    /// 多桌面空间独立模式下：对齐每块屏幕下每个常规桌面空间的独立壁纸映射、清理已关闭空间并为未覆盖桌面自动抽取不重复壁纸
    private func reconcileIndependentSpaceOverlays(
        screens: [ConnectedScreenInfo],
        allowDispatchForUncoveredSpaces: Bool
    ) -> Int {
        var validSlotKeys = Set<String>()
        var validSpacesForApplier: [(screen: NSScreen, spaceNumbers: Set<UInt64>)] = []

        for sc in screens {
            let scSpaces = spaces(for: sc)
            for sp in scSpaces {
                validSlotKeys.insert(Self.makeSpaceSlotKey(screenId: sc.id, spaceNumber: sp.spaceNumber))
            }
            if let nsScreen = WallpaperApplier.shared.findNSScreen(matching: sc) {
                validSpacesForApplier.append((nsScreen, Set(scSpaces.map(\.spaceNumber))))
            }
        }

        // 清理已关闭空间与离线屏幕的陈旧运行时槽位及原生窗口
        for staleSlot in activeSpaceWallpapers.keys where !validSlotKeys.contains(staleSlot) {
            activeSpaceWallpapers.removeValue(forKey: staleSlot)
            activeSpaceScalingModes.removeValue(forKey: staleSlot)
        }
        if !validSpacesForApplier.isEmpty {
            WallpaperApplier.shared.pruneStaleSpaceOverlays(validSpacesByScreen: validSpacesForApplier)
        }

        let preferDark = (environment.appearance == .dark)
        let rule = activeRule
        let defaultScaling = (rotationSourceMode == .smartRules ? rule?.scalingMode : nil) ?? fallbackScalingMode
        let shuffle = rotationSourceMode == .smartRules ? (rule?.shuffleOrder ?? true) : directRotationShuffle
        var restoredOrDispatchedCount = 0
        var usedIds = Set<UUID>()

        // 第一遍：先恢复各屏幕各桌面空间已有的有效壁纸（优先处理当前激活桌面，保证当前所见画面稳固）
        for sc in screens {
            let scSpaces = spaces(for: sc)
            let orderedSpaces = scSpaces.sorted { lhs, rhs in
                if lhs.isActive != rhs.isActive { return lhs.isActive }
                return lhs.ordinalIndex < rhs.ordinalIndex
            }
            let liveNSScreen = WallpaperApplier.shared.findNSScreen(matching: sc)
            guard liveNSScreen != nil || isInMemoryOnly || WallpaperApplier.shared.isRunningTests else { continue }

            for sp in orderedSpaces {
                let slotKey = Self.makeSpaceSlotKey(screenId: sc.id, spaceNumber: sp.spaceNumber)
                if activeSpaceWallpapers[slotKey] == nil {
                    let persisted = lookupPersistedSpaceAssignment(screenName: sc.localizedName, space: sp)
                    if let savedId = persisted.wallpaperId,
                       let item = wallpapers.first(where: { $0.id == savedId && !$0.isGlobalBlocked && (allowLocalR18InRotation || !$0.isR18) }),
                       (isInMemoryOnly || FileManager.default.fileExists(atPath: item.filePath)) {
                        // 若该持久化壁纸与同一屏幕已占用的其他桌面重复且允许自动重抽，则留给第二遍抽取不重复的新壁纸
                        if !usedIds.contains(savedId) || !allowDispatchForUncoveredSpaces {
                            activeSpaceWallpapers[slotKey] = savedId
                            if activeSpaceScalingModes[slotKey] == nil, let savedScale = persisted.scalingMode {
                                activeSpaceScalingModes[slotKey] = savedScale
                            }
                        }
                    }
                }

                if let targetId = activeSpaceWallpapers[slotKey],
                   let item = wallpapers.first(where: { $0.id == targetId && !$0.isGlobalBlocked }) {
                    if item.isR18 && !allowLocalR18InRotation && !showLocalR18InGallery {
                        activeSpaceWallpapers.removeValue(forKey: slotKey)
                    } else if isInMemoryOnly || FileManager.default.fileExists(atPath: item.filePath) {
                        usedIds.insert(targetId)
                        let alreadyVisible = liveNSScreen.map {
                            WallpaperApplier.shared.hasVisibleOverlay(for: $0, spaceNumber: sp.spaceNumber)
                        } ?? false
                        let scaling = activeSpaceScalingModes[slotKey] ?? defaultScaling
                        if !alreadyVisible {
                            if applyWallpaperToDesktopSurface(
                                item: item,
                                screen: sc,
                                space: sp,
                                allScreenSpaces: scSpaces,
                                scalingMode: scaling,
                                preferDark: preferDark,
                                transition: WallpaperTransitionStyle.none,
                                syncToSystem: sp.isActive
                            ) {
                                restoredOrDispatchedCount += 1
                            }
                        }
                        if sp.isActive {
                            activeScreenWallpapers[sc.id] = item.id
                            activeScreenScalingModes[sc.id] = scaling
                        }
                    } else {
                        activeSpaceWallpapers.removeValue(forKey: slotKey)
                    }
                }
            }
        }

        // 第二遍：为所有尚未分配壁纸的桌面空间（如桌面 2、桌面 3 或新创建的桌面 4）自动抽取互不重复的匹配壁纸
        if allowDispatchForUncoveredSpaces {
            for sc in screens {
                let scSpaces = spaces(for: sc)
                let liveNSScreen = WallpaperApplier.shared.findNSScreen(matching: sc)
                guard liveNSScreen != nil || isInMemoryOnly || WallpaperApplier.shared.isRunningTests else { continue }
                let baseCandidates = currentCandidatesForScreen(sc)
                guard !baseCandidates.isEmpty else { continue }

                var lastNeighborId = activeScreenWallpapers[sc.id]
                for sp in scSpaces {
                    let slotKey = Self.makeSpaceSlotKey(screenId: sc.id, spaceNumber: sp.spaceNumber)
                    if let existingId = activeSpaceWallpapers[slotKey] {
                        lastNeighborId = existingId
                        continue
                    }

                    var pool = baseCandidates.filter { !usedIds.contains($0.id) }
                    if pool.isEmpty {
                        pool = baseCandidates
                    }
                    guard let chosen = RuleEngine.pickNextWallpaper(
                        from: pool,
                        currentWallpaperId: lastNeighborId,
                        shuffle: shuffle,
                        sequentialCursor: &sequentialCursor
                    ) else { continue }
                    lastNeighborId = chosen.id

                    if applyWallpaperToDesktopSurface(
                        item: chosen,
                        screen: sc,
                        space: sp,
                        allScreenSpaces: scSpaces,
                        scalingMode: defaultScaling,
                        preferDark: preferDark,
                        transition: WallpaperTransitionStyle.none,
                        syncToSystem: sp.isActive
                    ) {
                        activeSpaceWallpapers[slotKey] = chosen.id
                        activeSpaceScalingModes[slotKey] = defaultScaling
                        if sp.isActive {
                            activeScreenWallpapers[sc.id] = chosen.id
                            activeScreenScalingModes[sc.id] = defaultScaling
                        }
                        usedIds.insert(chosen.id)
                        chosen.lastUsedAt = Date()
                        restoredOrDispatchedCount += 1
                    }
                }
            }
        }

        if restoredOrDispatchedCount > 0 {
            try? modelContext.save()
        }
        return restoredOrDispatchedCount
    }

    /// 当用户切换 macOS 桌面空间（Spaces）时：
    /// 1. 第 0ms 零闪烁守护原生桌面层可见性；
    /// 2. 在多桌面独立模式下：同步更新当前激活桌面壁纸摘要、为新增桌面空间自动补齐独立壁纸、清理已关闭空间，并按需补刷该空间的调度中心缩略图；
    /// 3. 在全空间统一模式下：后台防抖通知系统将新空间的系统壁纸同步为当前统一壁纸。
    @discardableResult
    public func synchronizeActiveWallpapersForCurrentSpaceIfNeeded() -> Int {
        guard !isDesktopReleasedToSystem, activeTrialSession == nil else { return 0 }
        contextMonitor.refreshSpacesTopologyOnly()
        WallpaperApplier.shared.ensureDesktopOverlaysVisible()

        let preferDark = (environment.appearance == .dark)

        if isIndependentSpaceWallpaperMode {
            // 对齐可能刚刚新增或关闭的桌面空间，并将各屏幕 activeScreenWallpapers 对齐到此刻激活的桌面空间
            _ = reconcileIndependentSpaceOverlays(
                screens: environment.screens,
                allowDispatchForUncoveredSpaces: !wallpapers.isEmpty
            )
            var perSpaceTargets: [(screen: NSScreen, spaceNumber: UInt64?, fileURL: URL, primaryHex: String, scalingMode: WallpaperScalingMode)] = []
            var matchedCount = 0

            for sc in environment.screens {
                let curSpace = activeSpace(for: sc)
                let slotKey = Self.makeSpaceSlotKey(screenId: sc.id, spaceNumber: curSpace.spaceNumber)
                guard let targetId = activeSpaceWallpapers[slotKey],
                      let item = wallpapers.first(where: { $0.id == targetId && !$0.isGlobalBlocked }) else {
                    continue
                }
                let scaling = activeSpaceScalingModes[slotKey] ?? activeScreenScalingModes[sc.id] ?? activeRule?.scalingMode ?? fallbackScalingMode
                if activeScreenWallpapers[sc.id] != item.id {
                    activeScreenWallpapers[sc.id] = item.id
                }
                if activeScreenScalingModes[sc.id] != scaling {
                    activeScreenScalingModes[sc.id] = scaling
                }
                matchedCount += 1

                if let nsScreen = WallpaperApplier.shared.findNSScreen(matching: sc) {
                    perSpaceTargets.append((
                        screen: nsScreen,
                        spaceNumber: curSpace.spaceNumber,
                        fileURL: item.fileURL,
                        primaryHex: item.primaryHex,
                        scalingMode: scaling
                    ))
                }
            }

            if !perSpaceTargets.isEmpty {
                WallpaperApplier.shared.scheduleCurrentSpaceSystemSync(
                    targets: perSpaceTargets,
                    preferDarkBackdrop: preferDark
                )
            }
            return matchedCount
        }

        guard syncWallpaperAcrossSpaces, !activeScreenWallpapers.isEmpty else { return 0 }
        var targets: [(screen: NSScreen, fileURL: URL, primaryHex: String, scalingMode: WallpaperScalingMode)] = []

        for sc in environment.screens {
            guard let targetId = activeScreenWallpapers[sc.id],
                  let item = wallpapers.first(where: { $0.id == targetId }),
                  !item.isGlobalBlocked,
                  let nsScreen = WallpaperApplier.shared.findNSScreen(matching: sc) else {
                continue
            }
            let scaling = activeScreenScalingModes[sc.id] ?? activeRule?.scalingMode ?? fallbackScalingMode
            targets.append((
                screen: nsScreen,
                fileURL: item.fileURL,
                primaryHex: item.primaryHex,
                scalingMode: scaling
            ))
        }

        guard !targets.isEmpty else { return 0 }
        WallpaperApplier.shared.scheduleCurrentSpaceSystemSync(
            targets: targets,
            preferDarkBackdrop: preferDark
        )
        return targets.count
    }

    private func evaluateCurrentWinningRuleOnly() {
        let winner = RuleEngine.evaluateWinningRule(rules: rules, snapshot: environment)
        activeRuleId = winner?.id
        activeTriggerReason = winner.map { "命中规则：\($0.name)" } ?? "默认兜底壁纸池"
        syncServerStatusSnapshot()
    }

    /// 评估所有规则优先级并在规则发生变化或主动触发时应用壁纸
    public func evaluateAndApplyRules(reason: String, forceSwitch: Bool) {
        let previousRuleId = activeRuleId
        let winner = RuleEngine.evaluateWinningRule(rules: rules, snapshot: environment)
        activeRuleId = winner?.id
        activeTriggerReason = reason
        syncServerStatusSnapshot()

        // 显示器热插拔 / 分辨率变化 / 系统休眠唤醒时：无论当前处于直连列表轮播、智能规则还是暂停状态，均自动恢复缺失显示器的桌面托底层
        let isTopologyOrWakeEvent = reason.contains("显示器") || reason.contains("唤醒")
        if isTopologyOrWakeEvent && !forceSwitch && !isDesktopReleasedToSystem {
            _ = reconcileConnectedScreensAndRestoreOverlays(
                allowDispatchForUncoveredScreens: !isEnginePaused && !isWallpaperLocked
            )
        }

        // 当用户主动选择直连列表轮播模式时，后台环境传感器仅刷新规则评估快照与屏幕恢复，不抢占用户的直连列表轮播
        if rotationSourceMode != .smartRules && !forceSwitch {
            return
        }

        if isEnginePaused || isWallpaperLocked {
            if !forceSwitch {
                return
            }
        }

        let ruleChanged = (previousRuleId != winner?.id)
        if forceSwitch || ruleChanged || activeScreenWallpapers.isEmpty {
            isDesktopReleasedToSystem = false
            if rotationSourceMode == .smartRules {
                dispatchWallpapers(for: winner)
            } else {
                dispatchCurrentRotationPool()
            }
            scheduleRotationTimer()
        }
    }

    /// 一键在当前生效轮播源（直连列表或智能规则）下立即换下一张壁纸
    public func switchNextWallpaper(reason: String = "手动切换下一张") {
        contextMonitor.refreshSpacesTopologyOnly()
        isDesktopReleasedToSystem = false
        let winner = RuleEngine.evaluateWinningRule(rules: rules, snapshot: environment)
        activeRuleId = winner?.id
        activeTriggerReason = reason
        if rotationSourceMode == .smartRules {
            dispatchWallpapers(for: winner)
        } else {
            dispatchCurrentRotationPool()
        }
        scheduleRotationTimer()
    }

    /// 仅更换当前正在查看的激活桌面空间（Space）的壁纸，保留同一屏幕其他桌面空间的既有壁纸不变
    public func switchNextWallpaperForCurrentSpaceOnly(reason: String = "仅更换当前桌面壁纸") {
        contextMonitor.refreshSpacesTopologyOnly()
        let screens = environment.screens
        guard !screens.isEmpty else { return }

        ensureIndependentSpaceModeSeededFromCurrentIfNeeded()
        isDesktopReleasedToSystem = false

        let winner = RuleEngine.evaluateWinningRule(rules: rules, snapshot: environment)
        activeRuleId = winner?.id
        activeTriggerReason = reason

        let rule = (rotationSourceMode == .smartRules) ? winner : nil
        let scalingMode = (rotationSourceMode == .smartRules ? rule?.scalingMode : nil) ?? fallbackScalingMode
        let shuffle = (rotationSourceMode == .smartRules) ? (rule?.shuffleOrder ?? true) : directRotationShuffle
        let preferDark = (environment.appearance == .dark)

        // 收集所有非当前激活空间已占用的壁纸 ID，确保当前桌面换出的新壁纸不与其他桌面撞车
        var occupiedByOtherSpaces = Set<UUID>()
        for sc in screens {
            let curAct = activeSpace(for: sc)
            for sp in spaces(for: sc) where sp.spaceNumber != curAct.spaceNumber {
                let key = Self.makeSpaceSlotKey(screenId: sc.id, spaceNumber: sp.spaceNumber)
                if let existing = activeSpaceWallpapers[key] {
                    occupiedByOtherSpaces.insert(existing)
                }
            }
        }

        var switchedSpaceTitle: String? = nil
        for sc in screens {
            let scSpaces = spaces(for: sc)
            let curAct = activeSpace(for: sc)
            let slotKey = Self.makeSpaceSlotKey(screenId: sc.id, spaceNumber: curAct.spaceNumber)
            let currentWpId = activeSpaceWallpapers[slotKey] ?? activeScreenWallpapers[sc.id]

            var candidates = currentCandidatesForScreen(sc)
            let nonDup = candidates.filter { !occupiedByOtherSpaces.contains($0.id) && $0.id != currentWpId }
            if !nonDup.isEmpty {
                candidates = nonDup
            }

            guard let chosen = RuleEngine.pickNextWallpaper(
                from: candidates,
                currentWallpaperId: currentWpId,
                shuffle: shuffle,
                sequentialCursor: &sequentialCursor
            ) else { continue }

            if applyWallpaperToDesktopSurface(
                item: chosen,
                screen: sc,
                space: curAct,
                allScreenSpaces: scSpaces,
                scalingMode: scalingMode,
                preferDark: preferDark
            ) {
                activeSpaceWallpapers[slotKey] = chosen.id
                activeSpaceScalingModes[slotKey] = scalingMode
                activeScreenWallpapers[sc.id] = chosen.id
                activeScreenScalingModes[sc.id] = scalingMode
                occupiedByOtherSpaces.insert(chosen.id)
                chosen.lastUsedAt = Date()
                if switchedSpaceTitle == nil {
                    switchedSpaceTitle = curAct.displayTitle
                }
            }
        }
        try? modelContext.save()
        if let title = switchedSpaceTitle {
            showToast("已更换「\(title)」壁纸")
        }
    }

    /// 若当前尚处于统一模式，在执行单桌面精细操作前自动将各桌面空间以当前壁纸打底并无感切换至多桌面独立模式
    private func ensureIndependentSpaceModeSeededFromCurrentIfNeeded() {
        guard !isIndependentSpaceWallpaperMode else { return }
        let preferDark = (environment.appearance == .dark)
        for sc in environment.screens {
            guard let curWpId = activeScreenWallpapers[sc.id],
                  let curItem = wallpapers.first(where: { $0.id == curWpId && !$0.isGlobalBlocked }) else {
                continue
            }
            let curScale = activeScreenScalingModes[sc.id] ?? activeRule?.scalingMode ?? fallbackScalingMode
            let scSpaces = spaces(for: sc)
            for sp in scSpaces {
                let slotKey = Self.makeSpaceSlotKey(screenId: sc.id, spaceNumber: sp.spaceNumber)
                if activeSpaceWallpapers[slotKey] == nil {
                    activeSpaceWallpapers[slotKey] = curWpId
                    activeSpaceScalingModes[slotKey] = curScale
                    _ = applyWallpaperToDesktopSurface(
                        item: curItem,
                        screen: sc,
                        space: sp,
                        allScreenSpaces: scSpaces,
                        scalingMode: curScale,
                        preferDark: preferDark,
                        transition: WallpaperTransitionStyle.none,
                        syncToSystem: sp.isActive
                    )
                }
            }
        }
        isSuppressingSpaceModeSideEffects = true
        desktopSpaceMode = .independentPerSpace
        isSuppressingSpaceModeSideEffects = false
    }

    // MARK: - 一键启用轮播、画廊指定列表轮播与快捷间隔调节

    /// 当前实际生效的轮播时间间隔（分钟）
    public var effectiveRotationMinutes: Int {
        switch rotationSourceMode {
        case .smartRules:
            return activeRule?.rotationIntervalMinutes ?? fallbackRotationMinutes
        case .allWallpapers, .favoritesOnly, .customPlaylist:
            return directRotationMinutes
        }
    }

    /// 格式化轮播间隔短文案（例如 "30分钟" / "1小时"）
    public static func formatRotationInterval(_ minutes: Int, compact: Bool = false) -> String {
        guard minutes > 0 else { return compact ? "单次" : "不定时" }
        if minutes % 60 == 0 {
            let hours = minutes / 60
            return "\(hours)小时"
        }
        return compact ? "\(minutes)分" : "\(minutes)分钟"
    }

    /// 当前生效轮播源的完整可读名称
    public var activeRotationSourceTitle: String {
        switch rotationSourceMode {
        case .smartRules:
            return activeRule.map { "智能规则 · \($0.name)" } ?? "智能默认池"
        case .allWallpapers:
            return "全部可用壁纸"
        case .favoritesOnly:
            return "我的收藏"
        case .customPlaylist:
            return customRotationPlaylist?.title ?? "指定图库列表"
        }
    }

    /// 供顶部工具栏轮播胶囊展示的精炼标题（保持胶囊紧凑优雅不撑宽）
    public var activeRotationToolbarSummary: String {
        let intervalText = Self.formatRotationInterval(effectiveRotationMinutes, compact: true)
        switch rotationSourceMode {
        case .smartRules:
            return "智能轮播 · \(intervalText)"
        case .allWallpapers:
            return "轮播中 · \(intervalText)"
        case .favoritesOnly:
            return "收藏轮播 · \(intervalText)"
        case .customPlaylist:
            let raw = customRotationPlaylist?.title ?? "指定列表"
            let clipped = raw.count > 7 ? String(raw.prefix(6)) + "…" : raw
            return "\(clipped) · \(intervalText)"
        }
    }

    /// 当前生效轮播池在主显示器下的可用候选壁纸总数
    public var activeRotationCandidateCount: Int {
        let primaryScreen = environment.screens.first
        switch rotationSourceMode {
        case .smartRules:
            return RuleEngine.candidateWallpapers(
                for: activeRule,
                screen: primaryScreen,
                allWallpapers: wallpapers,
                albums: albums,
                fallbackFollowAppearance: fallbackFollowAppearance,
                fallbackEnforceResolution: enforceAdaptiveResolutionInRotation,
                currentAppearance: environment.appearance,
                allowR18: allowLocalR18InRotation,
                checkFileExistence: false
            ).count
        case .allWallpapers, .favoritesOnly, .customPlaylist:
            return RuleEngine.candidateWallpapersForDirectRotation(
                mode: rotationSourceMode,
                customPlaylist: customRotationPlaylist,
                screen: primaryScreen,
                allWallpapers: wallpapers,
                albums: albums,
                scalingMode: fallbackScalingMode,
                followAppearance: fallbackFollowAppearance,
                enforceResolutionCheck: enforceAdaptiveResolutionInRotation,
                currentAppearance: environment.appearance,
                allowR18: allowLocalR18InRotation,
                checkFileExistence: false
            ).count
        }
    }

    /// 当前左侧导航分区与筛选条件所对应的可读列表名称
    public var currentGalleryDisplayTitle: String {
        var baseName: String
        switch selectedSection {
        case .discover, .allWallpapers, .rulesEngine, .webCollector, .duplicateMerger, .settings:
            baseName = "全部壁纸"
        case .favorites:
            baseName = "我的收藏"
        case .recentWeb:
            baseName = "采集入库图"
        case .activeOnDesktop:
            baseName = "桌面使用中"
        case .blocked:
            baseName = "已屏蔽列表"
        case .style(let cat):
            baseName = cat.rawValue
        case .album(let id):
            baseName = albums.first(where: { $0.id == id })?.name ?? "固定相册"
        case .folder(let id):
            baseName = watchedFolders.first(where: { $0.id == id })?.displayName ?? "监听目录"
        case .folderSubgroup(_, let subName):
            baseName = subName
        }

        if !galleryFilter.isEmpty {
            let filterText = galleryFilter.summaryDescription
            if baseName == "全部壁纸" {
                return filterText
            }
            return "\(baseName) · \(filterText)"
        }
        return baseName
    }

    /// 根据当前画廊视图生成 CustomRotationPlaylist 快照（不支持的特殊视图返回 nil）
    public func buildPlaylistFromCurrentGallery() -> CustomRotationPlaylist? {
        let baseSource: CustomRotationPlaylist.BaseSource
        switch selectedSection {
        case .allWallpapers:
            baseSource = .allWallpapers
        case .favorites:
            baseSource = .favorites
        case .recentWeb:
            baseSource = .recentWeb
        case .style(let cat):
            baseSource = .style(cat)
        case .album(let id):
            baseSource = .album(id)
        case .folder(let id):
            baseSource = .folder(id)
        case .folderSubgroup(let folderId, let subName):
            baseSource = .folderSubgroup(folderId, subName)
        case .discover, .activeOnDesktop, .blocked, .rulesEngine, .webCollector, .duplicateMerger, .settings:
            return nil
        }
        return CustomRotationPlaylist(
            title: currentGalleryDisplayTitle,
            baseSource: baseSource,
            filter: galleryFilter
        )
    }

    /// 当前画廊列表是否允许一键设为轮播池
    public var canRotateCurrentGallery: Bool {
        guard buildPlaylistFromCurrentGallery() != nil else { return false }
        return !filteredWallpapers.isEmpty
    }

    /// 判断当前正在浏览的画廊列表（含筛选条件）是否正好处于活跃直连轮播状态
    public var isCurrentGalleryActivelyRotating: Bool {
        guard !isEnginePaused, !isWallpaperLocked else { return false }
        guard let currentPl = buildPlaylistFromCurrentGallery() else { return false }

        switch rotationSourceMode {
        case .smartRules:
            return false
        case .allWallpapers:
            return currentPl.baseSource == .allWallpapers && currentPl.filter.isEmpty
        case .favoritesOnly:
            return currentPl.baseSource == .favorites && currentPl.filter.isEmpty
        case .customPlaylist:
            guard let activePl = customRotationPlaylist else { return false }
            return activePl.baseSource == currentPl.baseSource && activePl.filter == currentPl.filter
        }
    }

    /// 一键开启壁纸自动轮播（自动解除暂停与壁纸锁定、确保有效定时间隔并按需立即应用首张壁纸）
    public func enableAutoRotationImmediately(applyNextNow: Bool = true) {
        isDesktopReleasedToSystem = false
        if isWallpaperLocked {
            isIndefinitelyLocked = false
            lockUntilDate = nil
        }
        if rotationSourceMode != .smartRules && directRotationMinutes <= 0 {
            directRotationMinutes = 30
        } else if rotationSourceMode == .smartRules && fallbackRotationMinutes <= 0 {
            fallbackRotationMinutes = 30
        }

        if isEnginePaused {
            isSuppressingEnginePauseObserver = true
            isEnginePaused = false
            isSuppressingEnginePauseObserver = false
        }

        if applyNextNow || activeScreenWallpapers.isEmpty {
            switchNextWallpaper(reason: "一键开启自动轮播")
        } else {
            _ = reconcileConnectedScreensAndRestoreOverlays(allowDispatchForUncoveredScreens: true)
            scheduleRotationTimer()
        }

        let intervalDesc = Self.formatRotationInterval(effectiveRotationMinutes)
        showToast("已开启自动轮播 · \(activeRotationSourceTitle)（每 \(intervalDesc)）")
    }

    /// 一键暂停壁纸自动轮播
    public func pauseAutoRotation() {
        guard !isEnginePaused else { return }
        isEnginePaused = true
        showToast("已暂停壁纸自动轮播")
    }

    /// 暂停自动轮播并释放 AuraWall 原生桌面接管层（恢复展示 macOS 系统设置中的原生动态视频壁纸）
    public func releaseDesktopOverlayToSystem() {
        isDesktopReleasedToSystem = true
        if !isEnginePaused {
            isEnginePaused = true
        }
        WallpaperApplier.shared.releaseDesktopOverlays()
        showToast("已暂停轮播并恢复展示 macOS 系统原生壁纸")
    }

    /// 在画廊筛选栏一键将「当前所选分类 / 子文件夹 / 筛选结果」设为自动轮播池并立即启动
    public func toggleOrStartRotatingCurrentGallery() {
        if isCurrentGalleryActivelyRotating {
            pauseAutoRotation()
            return
        }
        guard let playlist = buildPlaylistFromCurrentGallery() else { return }
        let count = filteredWallpapers.count
        guard count > 0 else {
            showToast("当前列表没有可用壁纸，无法开启轮播")
            return
        }

        if isWallpaperLocked {
            isIndefinitelyLocked = false
            lockUntilDate = nil
        }
        if directRotationMinutes <= 0 {
            directRotationMinutes = 30
        }

        isSuppressingEnginePauseObserver = true
        if playlist.baseSource == .allWallpapers && playlist.filter.isEmpty {
            rotationSourceMode = .allWallpapers
        } else if playlist.baseSource == .favorites && playlist.filter.isEmpty {
            rotationSourceMode = .favoritesOnly
        } else {
            customRotationPlaylist = playlist
            rotationSourceMode = .customPlaylist
        }
        isEnginePaused = false
        isSuppressingEnginePauseObserver = false

        switchNextWallpaper(reason: "一键轮播「\(playlist.title)」")
        let intervalDesc = Self.formatRotationInterval(directRotationMinutes)
        showToast("已开启「\(playlist.title)」自动轮播（共 \(count) 张 · 每 \(intervalDesc)）")
    }

    /// 在顶部轮播控制面板中快捷切换轮播图库来源模式
    public func selectRotationSourceMode(_ mode: RotationSourceMode) {
        if mode == .favoritesOnly {
            let favCount = wallpapers.filter { $0.isFavorite && !$0.isGlobalBlocked }.count
            if favCount == 0 {
                showToast("图库中暂无收藏壁纸，请先为喜欢的壁纸点亮 ❤️")
                return
            }
        }
        if mode == .customPlaylist && customRotationPlaylist == nil {
            if let currentPl = buildPlaylistFromCurrentGallery() {
                customRotationPlaylist = currentPl
            } else {
                customRotationPlaylist = CustomRotationPlaylist(
                    title: "全部壁纸",
                    baseSource: .allWallpapers
                )
            }
        }

        isSuppressingEnginePauseObserver = true
        rotationSourceMode = mode
        if isWallpaperLocked {
            isIndefinitelyLocked = false
            lockUntilDate = nil
        }
        if isEnginePaused {
            isEnginePaused = false
        }
        isSuppressingEnginePauseObserver = false

        switchNextWallpaper(reason: "切换轮播来源至「\(activeRotationSourceTitle)」")
        showToast("已切换至「\(activeRotationSourceTitle)」轮播")
    }

    /// 在顶部轮播控制面板中一键点选轮播时间间隔（分钟）
    public func updateActiveRotationInterval(minutes: Int) {
        guard minutes > 0 else { return }
        switch rotationSourceMode {
        case .smartRules:
            fallbackRotationMinutes = minutes
            if let rule = activeRule, rule.targetType != .singleWallpaper {
                rule.rotationIntervalMinutes = minutes
                try? modelContext.save()
            }
        case .allWallpapers, .favoritesOnly, .customPlaylist:
            directRotationMinutes = minutes
        }
        if !isEnginePaused {
            scheduleRotationTimer()
        }
        showToast("轮播间隔已设为每 \(Self.formatRotationInterval(minutes))")
    }

    /// 手动设置桌面壁纸时的目标桌面空间作用范围
    public enum ManualWallpaperSpaceScope: Equatable, Sendable {
        case automatic                // 跟随当前模式：统一模式作用于全空间；多桌面独立模式仅作用于当前激活桌面
        case currentActiveSpace       // 显式仅作用于当前激活桌面（必要时自动开启多桌面独立模式并保留其他桌面既有壁纸）
        case specificSpace(UInt64)    // 显式作用于指定 spaceNumber 的桌面空间（必要时自动开启多桌面独立模式）
        case allSpacesOnScreen        // 作用于目标显示器（或所有显示器）下的全部桌面空间
    }

    /// 手动在画廊或详情页将指定壁纸应用到桌面（支持按显示器及具体桌面空间精细投递）
    public func applyWallpaperManually(
        _ item: WallpaperItem,
        toScreen targetScreenInfo: ConnectedScreenInfo? = nil,
        spaceScope: ManualWallpaperSpaceScope = .automatic,
        scalingMode overrideScaling: WallpaperScalingMode? = nil
    ) {
        contextMonitor.refreshSpacesTopologyOnly()
        isDesktopReleasedToSystem = false
        let scaling = overrideScaling ?? activeRule?.scalingMode ?? fallbackScalingMode
        let preferDark = (environment.appearance == .dark)

        // 当用户显式点选了「仅设为当前桌面」或「设为桌面 N」时，若尚未开启多桌面独立模式，自动打底开启
        switch spaceScope {
        case .currentActiveSpace, .specificSpace:
            ensureIndependentSpaceModeSeededFromCurrentIfNeeded()
        case .automatic, .allSpacesOnScreen:
            break
        }

        if isIndependentSpaceWallpaperMode {
            let candidateScreens: [ConnectedScreenInfo]
            if let explicitScreen = targetScreenInfo {
                candidateScreens = [explicitScreen]
            } else if case .specificSpace(let spNum) = spaceScope,
                      let matchedScreen = environment.screens.first(where: { sc in
                          spaces(for: sc).contains(where: { $0.spaceNumber == spNum })
                      }) {
                candidateScreens = [matchedScreen]
            } else {
                candidateScreens = environment.screens
            }

            var appliedCount = 0
            var lastSpaceLabel: String? = nil

            for sc in candidateScreens {
                let scSpaces = spaces(for: sc)
                let targetSpaces: [DesktopSpaceInfo]
                switch spaceScope {
                case .automatic, .currentActiveSpace:
                    targetSpaces = [activeSpace(for: sc)]
                case .specificSpace(let spNum):
                    targetSpaces = scSpaces.filter { $0.spaceNumber == spNum }
                case .allSpacesOnScreen:
                    targetSpaces = scSpaces
                }

                for sp in targetSpaces {
                    let ok = applyWallpaperToDesktopSurface(
                        item: item,
                        screen: sc,
                        space: sp,
                        allScreenSpaces: scSpaces,
                        scalingMode: scaling,
                        preferDark: preferDark
                    )
                    if ok {
                        let slotKey = Self.makeSpaceSlotKey(screenId: sc.id, spaceNumber: sp.spaceNumber)
                        activeSpaceWallpapers[slotKey] = item.id
                        activeSpaceScalingModes[slotKey] = scaling
                        if sp.isActive {
                            activeScreenWallpapers[sc.id] = item.id
                            activeScreenScalingModes[sc.id] = scaling
                        }
                        appliedCount += 1
                        lastSpaceLabel = sp.displayTitle
                    }
                }
            }

            if appliedCount > 0 {
                item.lastUsedAt = Date()
                try? modelContext.save()
                if spaceScope == .allSpacesOnScreen && appliedCount > 1 {
                    showToast("已设为全部 \(appliedCount) 个桌面空间壁纸 (\(scaling.shortName))")
                } else if let spLabel = lastSpaceLabel {
                    if let screenInfo = targetScreenInfo, environment.screens.count >= 2 {
                        showToast("已设为「\(screenInfo.localizedName) · \(spLabel)」壁纸")
                    } else {
                        showToast("已设为「\(spLabel)」壁纸 (\(scaling.shortName))")
                    }
                } else {
                    showToast("已设为桌面壁纸 (\(scaling.shortName))")
                }
            }
            return
        }

        if let screenInfo = targetScreenInfo {
            let ok = applyWallpaperToDesktopSurface(
                item: item,
                screen: screenInfo,
                space: nil,
                scalingMode: scaling,
                preferDark: preferDark
            )
            if ok {
                activeScreenWallpapers[screenInfo.id] = item.id
                activeScreenScalingModes[screenInfo.id] = scaling
                item.lastUsedAt = Date()
                try? modelContext.save()
                showToast("已应用至「\(screenInfo.localizedName)」")
            }
        } else {
            var anyOk = false
            for sc in environment.screens {
                if applyWallpaperToDesktopSurface(
                    item: item,
                    screen: sc,
                    space: nil,
                    scalingMode: scaling,
                    preferDark: preferDark
                ) {
                    activeScreenWallpapers[sc.id] = item.id
                    activeScreenScalingModes[sc.id] = scaling
                    anyOk = true
                }
            }
            if !anyOk && WallpaperApplier.shared.applyWallpaperToAllScreens(
                fileURL: item.fileURL,
                primaryHex: item.primaryHex,
                scalingMode: scaling,
                preferDarkBackdrop: preferDark
            ) {
                anyOk = true
            }
            if anyOk {
                item.lastUsedAt = Date()
                try? modelContext.save()
                showToast("已设为桌面壁纸 (\(scaling.shortName))")
            }
        }
    }

    /// 根据某条规则（或默认兜底池 nil）向各连接的显示器（及多桌面空间）分发并渲染壁纸
    private func dispatchWallpapers(for rule: ScheduleRuleItem?) {
        let screens = environment.screens
        guard !screens.isEmpty else { return }

        let dispatchMode = rule?.multiScreenMode ?? .independentMatch
        let scalingMode = rule?.scalingMode ?? fallbackScalingMode
        let shuffle = rule?.shuffleOrder ?? true
        let preferDark = (environment.appearance == .dark)
        let checkFiles = !isInMemoryOnly

        if isIndependentSpaceWallpaperMode {
            var usedInThisRound = Set<UUID>()

            if dispatchMode == .syncSame {
                // 所有显示器按桌面空间序号（桌面 1、桌面 2、桌面 3）同步，但同一屏幕的不同桌面空间之间各自拥有不同壁纸
                let primaryScreen = screens.first
                let referenceScreen = Self.syncSameReferenceScreen(from: screens)
                let baseCandidates = RuleEngine.candidateWallpapers(
                    for: rule,
                    screen: referenceScreen,
                    allWallpapers: wallpapers,
                    albums: albums,
                    fallbackFollowAppearance: fallbackFollowAppearance,
                    fallbackEnforceResolution: enforceAdaptiveResolutionInRotation,
                    currentAppearance: environment.appearance,
                    allowR18: allowLocalR18InRotation,
                    checkFileExistence: checkFiles
                )
                guard !baseCandidates.isEmpty else { return }
                let maxSpaces = screens.map { spaces(for: $0).count }.max() ?? 1
                var chosenByOrdinal: [Int: WallpaperItem] = [:]

                for ord in 1...max(1, maxSpaces) {
                    var pool = baseCandidates.filter { !usedInThisRound.contains($0.id) }
                    if pool.isEmpty { pool = baseCandidates }
                    let currentOrdinalWpId: UUID? = primaryScreen.flatMap { pSc in
                        spaces(for: pSc).first(where: { $0.ordinalIndex == ord }).flatMap { sp in
                            activeSpaceWallpapers[Self.makeSpaceSlotKey(screenId: pSc.id, spaceNumber: sp.spaceNumber)]
                        }
                    }
                    if let picked = RuleEngine.pickNextWallpaper(
                        from: pool,
                        currentWallpaperId: currentOrdinalWpId,
                        shuffle: shuffle,
                        sequentialCursor: &sequentialCursor
                    ) {
                        chosenByOrdinal[ord] = picked
                        usedInThisRound.insert(picked.id)
                    }
                }

                for sc in screens {
                    let scSpaces = spaces(for: sc)
                    for sp in scSpaces {
                        guard let chosen = chosenByOrdinal[sp.ordinalIndex] ?? chosenByOrdinal[1] else { continue }
                        if applyWallpaperToDesktopSurface(
                            item: chosen,
                            screen: sc,
                            space: sp,
                            allScreenSpaces: scSpaces,
                            scalingMode: scalingMode,
                            preferDark: preferDark
                        ) {
                            let slotKey = Self.makeSpaceSlotKey(screenId: sc.id, spaceNumber: sp.spaceNumber)
                            activeSpaceWallpapers[slotKey] = chosen.id
                            activeSpaceScalingModes[slotKey] = scalingMode
                            if sp.isActive {
                                activeScreenWallpapers[sc.id] = chosen.id
                                activeScreenScalingModes[sc.id] = scalingMode
                            }
                            chosen.lastUsedAt = Date()
                        }
                    }
                }
                try? modelContext.save()
                return
            }

            // independentMatch / specificScreen：每块显示器的每个桌面空间各自独立抽取互不重复的匹配壁纸
            for sc in screens {
                if dispatchMode == .specificScreen,
                   let targetName = rule?.targetScreenName,
                   !targetName.isEmpty,
                   !sc.localizedName.localizedCaseInsensitiveContains(targetName) {
                    continue
                }

                let baseCandidates = RuleEngine.candidateWallpapers(
                    for: rule,
                    screen: sc,
                    allWallpapers: wallpapers,
                    albums: albums,
                    fallbackFollowAppearance: fallbackFollowAppearance,
                    fallbackEnforceResolution: enforceAdaptiveResolutionInRotation,
                    currentAppearance: environment.appearance,
                    allowR18: allowLocalR18InRotation,
                    checkFileExistence: checkFiles
                )
                guard !baseCandidates.isEmpty else { continue }

                let scSpaces = spaces(for: sc)
                for sp in scSpaces {
                    let slotKey = Self.makeSpaceSlotKey(screenId: sc.id, spaceNumber: sp.spaceNumber)
                    let currentId = activeSpaceWallpapers[slotKey]
                    var candidates = baseCandidates.filter { !usedInThisRound.contains($0.id) }
                    if candidates.isEmpty {
                        candidates = baseCandidates
                    }

                    guard let chosen = RuleEngine.pickNextWallpaper(
                        from: candidates,
                        currentWallpaperId: currentId,
                        shuffle: shuffle,
                        sequentialCursor: &sequentialCursor
                    ) else { continue }

                    if applyWallpaperToDesktopSurface(
                        item: chosen,
                        screen: sc,
                        space: sp,
                        allScreenSpaces: scSpaces,
                        scalingMode: scalingMode,
                        preferDark: preferDark
                    ) {
                        activeSpaceWallpapers[slotKey] = chosen.id
                        activeSpaceScalingModes[slotKey] = scalingMode
                        if sp.isActive {
                            activeScreenWallpapers[sc.id] = chosen.id
                            activeScreenScalingModes[sc.id] = scalingMode
                        }
                        usedInThisRound.insert(chosen.id)
                        chosen.lastUsedAt = Date()
                    }
                }
            }
            try? modelContext.save()
            return
        }

        switch dispatchMode {
        case .syncSame:
            let primaryScreen = screens.first
            let referenceScreen = Self.syncSameReferenceScreen(from: screens)
            let candidates = RuleEngine.candidateWallpapers(
                for: rule,
                screen: referenceScreen,
                allWallpapers: wallpapers,
                albums: albums,
                fallbackFollowAppearance: fallbackFollowAppearance,
                fallbackEnforceResolution: enforceAdaptiveResolutionInRotation,
                currentAppearance: environment.appearance,
                allowR18: allowLocalR18InRotation,
                checkFileExistence: checkFiles
            )
            let currentId = primaryScreen.flatMap { activeScreenWallpapers[$0.id] }
            guard let chosen = RuleEngine.pickNextWallpaper(
                from: candidates,
                currentWallpaperId: currentId,
                shuffle: shuffle,
                sequentialCursor: &sequentialCursor
            ) else { return }

            var appliedAny = false
            for sc in screens {
                if applyWallpaperToDesktopSurface(
                    item: chosen,
                    screen: sc,
                    space: nil,
                    scalingMode: scalingMode,
                    preferDark: preferDark
                ) {
                    activeScreenWallpapers[sc.id] = chosen.id
                    activeScreenScalingModes[sc.id] = scalingMode
                    appliedAny = true
                }
            }
            if appliedAny {
                chosen.lastUsedAt = Date()
                try? modelContext.save()
            }

        case .independentMatch, .specificScreen:
            var usedInThisRound = Set<UUID>()
            for sc in screens {
                if dispatchMode == .specificScreen,
                   let targetName = rule?.targetScreenName,
                   !targetName.isEmpty,
                   !sc.localizedName.localizedCaseInsensitiveContains(targetName) {
                    continue
                }

                var candidates = RuleEngine.candidateWallpapers(
                    for: rule,
                    screen: sc,
                    allWallpapers: wallpapers,
                    albums: albums,
                    fallbackFollowAppearance: fallbackFollowAppearance,
                    fallbackEnforceResolution: enforceAdaptiveResolutionInRotation,
                    currentAppearance: environment.appearance,
                    allowR18: allowLocalR18InRotation,
                    checkFileExistence: checkFiles
                )
                // 多屏同时独立抽图时，若候选充足，尽量让左右两块屏幕抽到不同壁纸更具层次感
                let nonDuplicate = candidates.filter { !usedInThisRound.contains($0.id) }
                if !nonDuplicate.isEmpty {
                    candidates = nonDuplicate
                }

                let currentId = activeScreenWallpapers[sc.id]
                guard let chosen = RuleEngine.pickNextWallpaper(
                    from: candidates,
                    currentWallpaperId: currentId,
                    shuffle: shuffle,
                    sequentialCursor: &sequentialCursor
                ) else { continue }

                if applyWallpaperToDesktopSurface(
                    item: chosen,
                    screen: sc,
                    space: nil,
                    scalingMode: scalingMode,
                    preferDark: preferDark
                ) {
                    activeScreenWallpapers[sc.id] = chosen.id
                    activeScreenScalingModes[sc.id] = scalingMode
                    usedInThisRound.insert(chosen.id)
                    chosen.lastUsedAt = Date()
                }
            }
            try? modelContext.save()
        }
    }

    /// 直连轮播模式下向所有连接的显示器（及多桌面独立模式下的各个桌面空间）独立匹配并分发不重复壁纸
    private func dispatchCurrentRotationPool() {
        let screens = environment.screens
        guard !screens.isEmpty else { return }

        let scalingMode = fallbackScalingMode
        let shuffle = directRotationShuffle
        let preferDark = (environment.appearance == .dark)
        let checkFiles = !isInMemoryOnly

        var usedInThisRound = Set<UUID>()

        if isIndependentSpaceWallpaperMode {
            for sc in screens {
                let baseCandidates = RuleEngine.candidateWallpapersForDirectRotation(
                    mode: rotationSourceMode,
                    customPlaylist: customRotationPlaylist,
                    screen: sc,
                    allWallpapers: wallpapers,
                    albums: albums,
                    scalingMode: scalingMode,
                    followAppearance: fallbackFollowAppearance,
                    enforceResolutionCheck: enforceAdaptiveResolutionInRotation,
                    currentAppearance: environment.appearance,
                    allowR18: allowLocalR18InRotation,
                    checkFileExistence: checkFiles
                )
                guard !baseCandidates.isEmpty else { continue }

                let scSpaces = spaces(for: sc)
                for sp in scSpaces {
                    let slotKey = Self.makeSpaceSlotKey(screenId: sc.id, spaceNumber: sp.spaceNumber)
                    let currentId = activeSpaceWallpapers[slotKey]

                    var candidates = baseCandidates.filter { !usedInThisRound.contains($0.id) }
                    if candidates.isEmpty {
                        candidates = baseCandidates
                    }

                    guard let chosen = RuleEngine.pickNextWallpaper(
                        from: candidates,
                        currentWallpaperId: currentId,
                        shuffle: shuffle,
                        sequentialCursor: &sequentialCursor
                    ) else { continue }

                    if applyWallpaperToDesktopSurface(
                        item: chosen,
                        screen: sc,
                        space: sp,
                        allScreenSpaces: scSpaces,
                        scalingMode: scalingMode,
                        preferDark: preferDark
                    ) {
                        activeSpaceWallpapers[slotKey] = chosen.id
                        activeSpaceScalingModes[slotKey] = scalingMode
                        if sp.isActive {
                            activeScreenWallpapers[sc.id] = chosen.id
                            activeScreenScalingModes[sc.id] = scalingMode
                        }
                        usedInThisRound.insert(chosen.id)
                        chosen.lastUsedAt = Date()
                    }
                }
            }
            try? modelContext.save()
            return
        }

        for sc in screens {
            var candidates = RuleEngine.candidateWallpapersForDirectRotation(
                mode: rotationSourceMode,
                customPlaylist: customRotationPlaylist,
                screen: sc,
                allWallpapers: wallpapers,
                albums: albums,
                scalingMode: scalingMode,
                followAppearance: fallbackFollowAppearance,
                enforceResolutionCheck: enforceAdaptiveResolutionInRotation,
                currentAppearance: environment.appearance,
                allowR18: allowLocalR18InRotation,
                checkFileExistence: checkFiles
            )
            let nonDuplicate = candidates.filter { !usedInThisRound.contains($0.id) }
            if !nonDuplicate.isEmpty {
                candidates = nonDuplicate
            }

            let currentId = activeScreenWallpapers[sc.id]
            guard let chosen = RuleEngine.pickNextWallpaper(
                from: candidates,
                currentWallpaperId: currentId,
                shuffle: shuffle,
                sequentialCursor: &sequentialCursor
            ) else { continue }

            if applyWallpaperToDesktopSurface(
                item: chosen,
                screen: sc,
                space: nil,
                scalingMode: scalingMode,
                preferDark: preferDark
            ) {
                activeScreenWallpapers[sc.id] = chosen.id
                activeScreenScalingModes[sc.id] = scalingMode
                usedInThisRound.insert(chosen.id)
                chosen.lastUsedAt = Date()
            }
        }
        try? modelContext.save()
    }

    // MARK: - 定时轮换计时器与锁定/屏蔽控制

    internal func scheduleRotationTimer() {
        stopRotationTimer()
        guard !isEnginePaused else { return }

        var baseMinutes = effectiveRotationMinutes
        guard baseMinutes > 0 else {
            nextRotationDate = nil
            return
        }

        // 电池供电省电策略：自动延长 2 倍轮换间隔
        if batteryPowerSaverEnabled && environment.powerMode == .battery {
            baseMinutes *= 2
        }

        let interval = TimeInterval(baseMinutes * 60)
        nextRotationDate = Date().addingTimeInterval(interval)

        rotationTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self = self else { return }
                if !self.isEnginePaused && !self.isWallpaperLocked {
                    self.switchNextWallpaper(reason: "定时轮换触发")
                } else {
                    self.nextRotationDate = Date().addingTimeInterval(interval)
                }
            }
        }
    }

    internal func stopRotationTimer() {
        rotationTimer?.invalidate()
        rotationTimer = nil
        nextRotationDate = nil
    }

    /// 锁定当前桌面壁纸（minutes == nil 表示持续锁定直到手动解锁）
    public func lockCurrentWallpaper(forMinutes minutes: Int?) {
        if let mins = minutes {
            isIndefinitelyLocked = false
            lockUntilDate = Date().addingTimeInterval(TimeInterval(mins * 60))
            showToast("已临时锁定当前壁纸 \(mins >= 60 ? "\(mins / 60) 小时" : "\(mins) 分钟") 🔒")
        } else {
            isIndefinitelyLocked = true
            lockUntilDate = nil
            showToast("已持续锁定当前壁纸 🔒")
        }
    }

    public func unlockWallpaper() {
        isIndefinitelyLocked = false
        lockUntilDate = nil
        showToast("已解除壁纸锁定 🔓")
        scheduleRotationTimer()
    }

    /// 菜单栏快捷负反馈：在当前生效规则或全局池中屏蔽当前壁纸并立即换下一张
    public func blockCurrentWallpaperInActiveRule() {
        guard let current = primaryActiveWallpaper else { return }
        if rotationSourceMode == .smartRules, let rule = activeRule {
            if !rule.excludedWallpaperIds.contains(current.id) {
                rule.excludedWallpaperIds.append(current.id)
            }
            saveStore()
            showToast("已从规则「\(rule.name)」中屏蔽此图")
        } else {
            current.isGlobalBlocked = true
            saveStore()
            showToast("已将此图移入屏蔽列表")
        }
        if isWallpaperLocked {
            isIndefinitelyLocked = false
            lockUntilDate = nil
        }
        switchNextWallpaper(reason: "屏蔽当前图片后自动切换")
    }

    // MARK: - 规则增删改与优先级排序

    public func addOrUpdateRule(_ rule: ScheduleRuleItem, isNew: Bool) {
        if isNew {
            modelContext.insert(rule)
        }
        normalizeRulePriorities()
        saveStore()
        evaluateAndApplyRules(reason: "更新自动化规则「\(rule.name)」", forceSwitch: false)
        showToast(isNew ? "已添加规则「\(rule.name)」" : "已保存规则「\(rule.name)」")
    }

    public func deleteRule(_ rule: ScheduleRuleItem) {
        let name = rule.name
        modelContext.delete(rule)
        saveStore()
        normalizeRulePriorities()
        saveStore()
        evaluateAndApplyRules(reason: "删除规则「\(name)」", forceSwitch: false)
        showToast("已删除规则「\(name)」")
    }

    public func moveRule(_ rule: ScheduleRuleItem, direction: Int) {
        var ordered = rules.sorted { $0.priority < $1.priority }
        guard let idx = ordered.firstIndex(where: { $0.id == rule.id }) else { return }
        let targetIdx = idx + direction
        guard targetIdx >= 0 && targetIdx < ordered.count else { return }
        ordered.swapAt(idx, targetIdx)
        for (i, item) in ordered.enumerated() {
            item.priority = i * 10
        }
        saveStore()
        evaluateAndApplyRules(reason: "调整规则优先级", forceSwitch: false)
    }

    private func normalizeRulePriorities() {
        let ordered = rules.sorted { $0.priority < $1.priority }
        for (i, item) in ordered.enumerated() {
            item.priority = i * 10
        }
    }

    // MARK: - 网页原图采集服务（本地 127.0.0.1 API + 剪贴板 URL 解析）

    private func setupLocalCollectorServer() {
        collectorServer?.stop()
        let port = UInt16(clamping: max(1024, min(65535, collectorServerPort)))
        let server = LocalCollectorServer(
            onCollectPayloads: { [weak self] payloads in
                Task { @MainActor in
                    self?.enqueueWebCollectPayloads(payloads)
                }
            }
        )
        server.start(port: port)
        self.collectorServer = server
        self.isCollectorServerOnline = true
        syncServerStatusSnapshot()
    }

    /// 重启本地网页原图采集 HTTP 接收服务（支持更改端口后即时生效）
    public func restartCollectorServer(newPort: Int? = nil) {
        if let p = newPort, (1024...65535).contains(p) {
            collectorServerPort = p
        }
        setupLocalCollectorServer()
        showToast("已重启本地原图接收服务 (127.0.0.1:\(collectorServerPort))")
    }

    /// 检测剪贴板中是否含有 Pixiv / Wallhaven / Unsplash / Konachan / Danbooru 等可采集链接
    public func refreshClipboardDetection() {
        guard autoDetectClipboardLinks else {
            detectedClipboardURL = nil
            return
        }
        if let str = NSPasteboard.general.string(forType: .string),
           let url = SiteURLParser.extractCandidateURL(from: str) {
            detectedClipboardURL = url
        } else {
            detectedClipboardURL = nil
        }
    }

    /// 从任意作品页网址或图片 URL 解析并下载高清原图入库
    public func collectFromWebURLString(_ rawString: String) {
        let trimmed = rawString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = SiteURLParser.extractCandidateURL(from: trimmed) ?? URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              (scheme == "http" || scheme == "https") else {
            showToast("请输入有效的 http/https 作品页或图片网址")
            return
        }

        let host = (url.host ?? "").lowercased()
        let platform: WallpaperSourcePlatform =
            host.contains("pixiv") || host.contains("pximg") ? .pixiv :
            host.contains("wallhaven") ? .wallhaven :
            host.contains("unsplash") ? .unsplash :
            host.contains("konachan") || host.contains("yande.re") ? .konachan : .web

        let placeholderTask = CollectDownloadTaskItem(
            title: url.lastPathComponent.isEmpty ? (url.host ?? "网页原图") : url.lastPathComponent,
            sourceUrl: url.absoluteString,
            platform: platform,
            status: .resolving
        )
        downloadTasks.insert(placeholderTask, at: 0)
        let placeholderId = placeholderTask.id
        let authSnapshot = self.currentSiteAuthBundle

        Task { @MainActor [weak self] in
            guard let self = self else { return }
            do {
                let payloads = try await SiteURLParser.shared.resolveOriginalPayloads(from: url, auth: authSnapshot)
                self.downloadTasks.removeAll { $0.id == placeholderId }
                self.enqueueWebCollectPayloads(payloads)
            } catch {
                if let idx = self.downloadTasks.firstIndex(where: { $0.id == placeholderId }) {
                    self.downloadTasks[idx].status = .failed
                    self.downloadTasks[idx].errorMessage = error.localizedDescription
                }
                self.showToast("解析失败：\(error.localizedDescription)")
            }
        }
    }

    /// 执行原图下载、哈希去重、落盘托管与离线提色/Vision 打标
    public func enqueueWebCollectPayloads(_ payloads: [WebCollectRequestPayload]) {
        let authSnapshot = self.currentSiteAuthBundle
        for payload in payloads {
            let platform = WallpaperSourcePlatform(rawValue: payload.platform ?? "") ?? (
                payload.imageUrl.contains("pximg") ? .pixiv :
                payload.imageUrl.contains("wallhaven") ? .wallhaven :
                payload.imageUrl.contains("unsplash") ? .unsplash :
                payload.imageUrl.contains("konachan") ? .konachan : .web
            )
            let displayTitle: String
            if let rawTitle = payload.title, !rawTitle.isEmpty {
                displayTitle = rawTitle
            } else {
                displayTitle = URL(string: payload.imageUrl)?.deletingPathExtension().lastPathComponent ?? "采集原图"
            }

            let taskItem = CollectDownloadTaskItem(
                title: displayTitle,
                sourceUrl: payload.pageUrl ?? payload.imageUrl,
                platform: platform,
                status: .downloading
            )
            downloadTasks.insert(taskItem, at: 0)
            let taskId = taskItem.id

            Task { @MainActor [weak self] in
                guard let self = self else { return }
                do {
                    let (data, ext) = try await LocalCollectorServer.downloadOriginalImageData(
                        for: payload,
                        auth: authSnapshot
                    )

                    let savedURL = try StorageService.shared.saveDownloadedDataToManagedLibrary(
                        data: data,
                        suggestedName: displayTitle,
                        fileExtension: ext,
                        platform: platform
                    )

                    let (hash, size) = try StorageService.shared.computeFastFileHash(for: savedURL)
                    if let existing = self.wallpapers.first(where: { $0.fileHash == hash }) {
                        // 已存在相同原图，删除刚写入的冗余文件并标记去重跳过
                        try? FileManager.default.removeItem(at: savedURL)
                        self.updateDownloadTask(id: taskId, status: .duplicate, resultingWallpaperId: existing.id)
                        self.showToast("图库已存在该原图，已自动去重")
                        return
                    }

                    self.updateDownloadTask(id: taskId, status: .analyzing)
                    let webTagNames = payload.tags ?? []
                    let analysis = await ImageAnalyzer.shared.analyzeImage(
                        at: savedURL,
                        sourcePlatform: platform,
                        hintTags: webTagNames,
                        preferredTier: self.preferredAIModelTier,
                        characterThreshold: self.characterConfidenceThreshold
                    )

                    let charAndCopTags = (analysis?.visionTags ?? []).filter { $0.source == .character || $0.source == .copyright }
                    let visTags = (analysis?.visionTags ?? []).filter { $0.source != .character && $0.source != .copyright }
                    let webTags = webTagNames.map { WallpaperTagEntry(name: $0, source: .web) }
                    let combinedTags = charAndCopTags + webTags + visTags

                    let dims = (analysis?.pixelWidth ?? 1920, analysis?.pixelHeight ?? 1080)
                    let detectedRating: WallpaperContentRating? = {
                        if analysis?.detectedContentRating == .r18 { return .r18 }
                        if ImageAnalyzer.containsExplicitR18TagOrFolderSignal(tags: webTagNames) { return .r18 }
                        return analysis?.detectedContentRating
                    }()
                    let wp = WallpaperItem(
                        title: displayTitle,
                        filePath: savedURL.path,
                        fileHash: hash,
                        fileSizeBytes: size,
                        storageType: .managed,
                        pixelWidth: dims.0,
                        pixelHeight: dims.1,
                        primaryHex: analysis?.primaryHex ?? "#2B303C",
                        paletteHexList: analysis?.paletteHexList ?? ["#2B303C"],
                        standardColor: analysis?.standardColor ?? .blue,
                        brightness: analysis?.brightness ?? .neutral,
                        warmth: analysis?.warmth ?? .neutral,
                        styleCategory: analysis?.styleCategory ?? (platform == .pixiv ? .anime : .other),
                        tags: combinedTags,
                        isAnalyzed: true,
                        contentRating: detectedRating,
                        focalPointX: analysis?.focalPointX,
                        focalPointY: analysis?.focalPointY,
                        sourcePlatform: platform,
                        sourcePageUrl: payload.pageUrl,
                        originalImageUrl: payload.imageUrl,
                        originalTitle: payload.title,
                        authorName: payload.author,
                        authorId: payload.authorId,
                        artworkId: payload.artworkId,
                        metadataFetched: !webTagNames.isEmpty
                    )
                    if let remembered = self.metadataCenter.record(forContentHash: hash) {
                        remembered.apply(to: wp, additiveMergeWithLocal: true)
                    }
                    self.modelContext.insert(wp)
                    self.saveStore()
                    self.memorizeWallpaperMetadata(wp)

                    self.updateDownloadTask(id: taskId, status: .completed, resultingWallpaperId: wp.id)
                    self.showToast("已采集原图入库：\(displayTitle)")
                } catch {
                    self.updateDownloadTask(id: taskId, status: .failed, error: error.localizedDescription)
                    self.showToast("原图下载失败：\(error.localizedDescription)")
                }
            }
        }
    }

    internal func updateDownloadTask(
        id: UUID,
        status: CollectDownloadTaskItem.Status,
        error: String? = nil,
        resultingWallpaperId: UUID? = nil
    ) {
        guard let idx = downloadTasks.firstIndex(where: { $0.id == id }) else { return }
        downloadTasks[idx].status = status
        if let err = error { downloadTasks[idx].errorMessage = err }
        if let wpId = resultingWallpaperId { downloadTasks[idx].resultingWallpaperId = wpId }
    }

    public func clearFinishedDownloadTasks() {
        downloadTasks.removeAll {
            $0.status == .completed || $0.status == .duplicate || $0.status == .failed
        }
    }

    /// 准备包外可用的浏览器插件目录，在 Finder 中高亮选中并将路径复制到剪贴板
    public func revealBrowserExtensionInFinder() {
        if let extDir = StorageService.shared.prepareAccessibleBrowserExtensionDirectory() {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(extDir.path, forType: .string)
            NSWorkspace.shared.activateFileViewerSelecting([extDir])
            showToast("已在 Finder 定位插件目录（路径已复制，可直接拖入 chrome://extensions）")
        } else {
            showToast("未找到内置浏览器插件目录，请检查应用资源完整性")
        }
    }

    // MARK: - 登录开机自启控制 (SMAppService)

    public var launchAtLoginEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    public func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
                showToast("已开启登录时自动启动")
            } else {
                try SMAppService.mainApp.unregister()
                showToast("已关闭登录时自动启动")
            }
        } catch {
            showToast("开机自启需要在打包为 .app 应用后生效")
        }
    }

    // MARK: - 多平台（Pixiv / Wallhaven / Konachan）原始命名与原站标签自动同步 + 全网搜原图升级

    /// 对已有图库中按本地文件名或系统下载扩展属性 (kMDItemWhereFroms) 可识别出处的壁纸自动升级补标
    public func upgradeExistingLibraryPlatformInferences() {
        var changed = false
        for wp in wallpapers {
            guard let inferred = StorageService.inferPlatformMetadata(forFileURL: wp.fileURL) else { continue }
            let cleanArtId = inferred.artworkId.isEmpty ? nil : inferred.artworkId

            if wp.sourcePlatform == .local || (wp.artworkId == nil && cleanArtId != nil) || wp.sourcePageUrl == nil {
                if wp.sourcePlatform == .local {
                    wp.sourcePlatform = inferred.platform
                }
                if wp.artworkId == nil, let cleanArtId {
                    wp.artworkId = cleanArtId
                }
                if wp.sourcePageUrl == nil {
                    wp.sourcePageUrl = inferred.pageUrl
                }
                changed = true
            }
            if wp.originalTitle == nil, let extractedTitle = inferred.extractedOriginalTitle {
                wp.originalTitle = extractedTitle
                changed = true
            }
            if wp.authorName == nil, let extractedAuthor = inferred.extractedAuthorName {
                wp.authorName = extractedAuthor
                changed = true
            }
            if !inferred.inlineTags.isEmpty {
                var merged = wp.tags
                for t in inferred.inlineTags {
                    merged.append(WallpaperTagEntry(name: t, source: .web))
                }
                wp.tags = merged
                changed = true
            }
            wp.rebuildSearchableText()
        }
        if changed {
            saveStore()
        }
    }

    /// 立即为单张壁纸向原站（Pixiv / Wallhaven / Konachan）拉取原始作品命名、画师与原站标签
    public func syncSinglePlatformMetadata(for item: WallpaperItem, silent: Bool = false) {
        guard let artId = item.artworkId, !artId.isEmpty else {
            if !silent { showToast("该壁纸暂无作品 ID，可使用「全网搜原图」查找原始出处") }
            return
        }
        guard !inFlightMetadataIds.contains(item.id) else { return }
        inFlightMetadataIds.insert(item.id)

        let itemId = item.id
        let platform = item.sourcePlatform
        let pageUrl = item.sourcePageUrl
        let authSnapshot = currentSiteAuthBundle

        Task { @MainActor [weak self] in
            defer { self?.inFlightMetadataIds.remove(itemId) }
            do {
                let meta = try await PlatformMetadataFetcher.shared.fetchMetadata(
                    platform: platform,
                    artworkId: artId,
                    sourcePageUrl: pageUrl,
                    auth: authSnapshot
                )
                guard let self = self,
                      let target = self.wallpapers.first(where: { $0.id == itemId }) else { return }

                self.applyFetchedMetadata(meta, to: target)
                self.bumpLibraryContentRevision()
                try? self.modelContext.save()
                self.memorizeWallpaperMetadata(target)
                if !silent {
                    self.showToast("已同步原站标题与 \(meta.tags.count) 个标签")
                }
            } catch {
                if let self = self,
                   let target = self.wallpapers.first(where: { $0.id == itemId }) {
                    // 标记已尝试，避免对已删除的远端老作品无限重复请求（用户仍可手动点刷新）
                    target.isMetadataFetched = true
                    try? self.modelContext.save()
                    if !silent {
                        self.showToast("同步失败：\(error.localizedDescription)")
                    }
                }
            }
        }
    }

    /// 后台温和限流自动拉取全图库所有未同步原站标签与原始命名的 Pixiv / Wallhaven / Konachan 壁纸
    public func startBackgroundPlatformMetadataSync(forceRetryAll: Bool = false) {
        batchMetadataSyncTask?.cancel()

        if forceRetryAll {
            for wp in wallpapers where wp.artworkId != nil {
                wp.isMetadataFetched = false
            }
            try? modelContext.save()
        }

        let pendingItems = wallpapers.filter { wp in
            guard let artId = wp.artworkId, !artId.isEmpty else { return false }
            guard !wp.isMetadataFetched else { return false }
            return wp.sourcePlatform == .pixiv || wp.sourcePlatform == .wallhaven || wp.sourcePlatform == .konachan
        }

        guard !pendingItems.isEmpty else {
            metadataSyncRemainingCount = 0
            return
        }

        struct MetaJob: Sendable {
            let id: UUID
            let platform: WallpaperSourcePlatform
            let artworkId: String
            let pageUrl: String?
        }

        let jobs = pendingItems.compactMap { wp -> MetaJob? in
            guard let artId = wp.artworkId else { return nil }
            return MetaJob(id: wp.id, platform: wp.sourcePlatform, artworkId: artId, pageUrl: wp.sourcePageUrl)
        }
        metadataSyncRemainingCount = jobs.count
        let authSnapshot = currentSiteAuthBundle

        batchMetadataSyncTask = Task { @MainActor [weak self] in
            var unsavedCounter = 0
            for job in jobs {
                if Task.isCancelled { break }
                guard let self = self else { break }

                // 如果该图刚刚已被用户点击单张即时拉取完成，直接跳过
                if let current = self.wallpapers.first(where: { $0.id == job.id }), current.isMetadataFetched {
                    self.metadataSyncRemainingCount = max(0, self.metadataSyncRemainingCount - 1)
                    continue
                }

                if let meta = try? await PlatformMetadataFetcher.shared.fetchMetadata(
                    platform: job.platform,
                    artworkId: job.artworkId,
                    sourcePageUrl: job.pageUrl,
                    auth: authSnapshot
                ) {
                    if let target = self.wallpapers.first(where: { $0.id == job.id }) {
                        self.applyFetchedMetadata(meta, to: target)
                        self.memorizeWallpaperMetadata(target)
                        unsavedCounter += 1
                    }
                } else if let target = self.wallpapers.first(where: { $0.id == job.id }) {
                    target.isMetadataFetched = true
                    unsavedCounter += 1
                }

                self.metadataSyncRemainingCount = max(0, self.metadataSyncRemainingCount - 1)
                if unsavedCounter >= 10 {
                    self.bumpLibraryContentRevision()
                    try? self.modelContext.save()
                    unsavedCounter = 0
                }

                // 礼貌间隔 380ms，防止触发 Pixiv / Wallhaven 频率风控并保持网络零压力
                try? await Task.sleep(nanoseconds: 380_000_000)
            }
            self?.bumpLibraryContentRevision()
            try? self?.modelContext.save()
            self?.metadataSyncRemainingCount = 0
        }
    }

    private func applyFetchedMetadata(_ meta: FetchedPlatformMetadata, to target: WallpaperItem) {
        if let origTitle = meta.originalTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !origTitle.isEmpty {
            target.originalTitle = origTitle
        }
        if let author = meta.authorName?.trimmingCharacters(in: .whitespacesAndNewlines), !author.isEmpty {
            target.authorName = author
        }
        if let authorId = meta.authorId?.trimmingCharacters(in: .whitespacesAndNewlines), !authorId.isEmpty {
            target.authorId = authorId
        }
        target.sourcePageUrl = meta.sourcePageUrl
        if let origImg = meta.originalImageUrl {
            target.originalImageUrl = origImg
        }

        // 将拉取到的原站标签置顶插入标签列表前排（保留手动标签、文件夹标签与已识别的角色标签）
        let webEntries = meta.tags.map { WallpaperTagEntry(name: $0, source: .web) }
        let manualAndFolder = target.tags.filter { $0.source == .manual || $0.source == .folder }
        var characterEntries = target.tags.filter { $0.source == .character }
        var copyrightEntries = target.tags.filter { $0.source == .copyright }
        var visionOnly = target.tags.filter { $0.source == .vision }

        // 从新拉取的原站标签中提取潜在角色/作品 IP 并校准分类
        let extSig = AnimeTagKnowledgeBase.evaluateExternalTagSignals(meta.tags, sourcePlatform: target.sourcePlatform)
        for charName in extSig.detectedCharacters where !characterEntries.contains(where: { $0.name == charName }) {
            characterEntries.append(WallpaperTagEntry(name: charName, source: .character))
        }
        for copName in extSig.detectedCopyrights.prefix(2) where !copyrightEntries.contains(where: { $0.name == copName }) {
            copyrightEntries.append(WallpaperTagEntry(name: copName, source: .copyright))
        }

        let mergedCandidate = manualAndFolder + characterEntries + copyrightEntries + webEntries + visionOnly
        let recalibrated = ImageAnalyzer.recalibrateStyleWithUpdatedTags(
            currentStyle: target.styleCategory,
            existingTags: mergedCandidate,
            sourcePlatform: target.sourcePlatform
        )
        if recalibrated != target.styleCategory {
            target.styleCategory = recalibrated
            if recalibrated != .architecture {
                visionOnly.removeAll { $0.name == "建筑美学" || $0.name == "城市街景" }
            }
        }

        target.tags = manualAndFolder + characterEntries + copyrightEntries + webEntries + visionOnly
        let wasR18 = target.isR18
        if meta.isStrictR18 == true || ImageAnalyzer.containsExplicitR18TagOrFolderSignal(
            tags: target.tags.map(\.name),
            filePath: target.filePath
        ) {
            target.applyDetectedContentRatingIfUnlocked(.r18)
        } else if meta.isStrictR18 == false && !target.hasEvaluatedContentRating {
            target.applyDetectedContentRatingIfUnlocked(.safe)
        }
        target.isMetadataFetched = true
        target.rebuildSearchableText()
        if !wasR18 && target.isR18 {
            sanitizeSelectionAndDesktopForHiddenR18()
        }
    }

    /// 将「全网搜原图」匹配到的原始标题、画师、平台与原站标签一键写入当前本地图片（自动记录前态，支持一键撤回）
    public func adoptSearchMatchMetadata(_ match: OriginalSearchMatch, for item: WallpaperItem) {
        let preAdoptionSnapshot = MetadataAdoptionUndoSnapshot(
            wallpaperId: item.id,
            adoptedTitle: match.title,
            previousOriginalTitle: item.originalTitle,
            previousAuthorName: item.authorName,
            previousAuthorId: item.authorId,
            previousSourcePlatformRaw: item.sourcePlatformRaw,
            previousArtworkId: item.artworkId,
            previousSourcePageUrl: item.sourcePageUrl,
            previousOriginalImageUrl: item.originalImageUrl,
            previousStyleCategoryRaw: item.styleCategoryRaw,
            previousTags: item.tags,
            previousMetadataFetched: item.isMetadataFetched
        )

        item.originalTitle = match.title
        if let author = match.authorName, !author.isEmpty {
            item.authorName = author
        }
        if let authorId = match.authorId, !authorId.isEmpty {
            item.authorId = authorId
        }
        item.sourcePlatform = match.platform
        if let artId = match.artworkId {
            item.artworkId = artId
        }
        item.sourcePageUrl = match.sourcePageUrl
        if let hd = match.hdImageUrl {
            item.originalImageUrl = hd
        }

        if !match.tags.isEmpty {
            let webEntries = match.tags.map { WallpaperTagEntry(name: $0, source: .web) }
            let manualAndFolder = item.tags.filter { $0.source == .manual || $0.source == .folder }
            var characterEntries = item.tags.filter { $0.source == .character }
            var copyrightEntries = item.tags.filter { $0.source == .copyright }
            let visionOnly = item.tags.filter { $0.source == .vision }
            let extSig = AnimeTagKnowledgeBase.evaluateExternalTagSignals(match.tags, sourcePlatform: match.platform)
            for charName in extSig.detectedCharacters where !characterEntries.contains(where: { $0.name == charName }) {
                characterEntries.append(WallpaperTagEntry(name: charName, source: .character))
            }
            for copName in extSig.detectedCopyrights.prefix(2) where !copyrightEntries.contains(where: { $0.name == copName }) {
                copyrightEntries.append(WallpaperTagEntry(name: copName, source: .copyright))
            }
            item.tags = manualAndFolder + characterEntries + copyrightEntries + webEntries + visionOnly
            item.styleCategory = ImageAnalyzer.recalibrateStyleWithUpdatedTags(
                currentStyle: item.styleCategory,
                existingTags: item.tags,
                sourcePlatform: item.sourcePlatform
            )
            if ImageAnalyzer.containsExplicitR18TagOrFolderSignal(tags: match.tags, filePath: item.filePath) {
                item.applyDetectedContentRatingIfUnlocked(.r18)
            }
        }
        item.isMetadataFetched = true
        item.rebuildSearchableText()
        metadataAdoptionUndoByWallpaperId[item.id] = preAdoptionSnapshot
        metadataMutationRevision &+= 1
        bumpLibraryContentRevision()
        saveStore()
        memorizeWallpaperMetadata(item)
        refreshDuplicateGroupsForUpdatedWallpaper(item)
        let targetId = item.id
        showToast(
            "已补全原始命名「\(match.title)」与原站标签",
            action: ToastAction(title: "撤回") { [weak self] in
                self?.undoMetadataAdoption(forWallpaperId: targetId)
            }
        )
    }

    /// 撤回最近一次「采纳原始命名与标签」操作，无损恢复采纳前的标题、画师、题材与标签
    public func undoMetadataAdoption(forWallpaperId targetId: UUID) {
        guard let snap = metadataAdoptionUndoByWallpaperId.removeValue(forKey: targetId),
              let item = wallpapers.first(where: { $0.id == targetId }) else {
            return
        }
        item.originalTitle = snap.previousOriginalTitle
        item.authorName = snap.previousAuthorName
        item.authorId = snap.previousAuthorId
        item.sourcePlatformRaw = snap.previousSourcePlatformRaw
        item.artworkId = snap.previousArtworkId
        item.sourcePageUrl = snap.previousSourcePageUrl
        item.originalImageUrl = snap.previousOriginalImageUrl
        item.styleCategoryRaw = snap.previousStyleCategoryRaw
        item.tags = snap.previousTags
        item.isMetadataFetched = snap.previousMetadataFetched
        item.rebuildSearchableText()
        metadataMutationRevision &+= 1
        bumpLibraryContentRevision()
        saveStore()
        if WallpaperMetadataRecord.hasValuableMetadata(item) {
            memorizeWallpaperMetadata(item)
        }
        refreshDuplicateGroupsForUpdatedWallpaper(item)
        showToast("已撤回命名与标签变更，恢复为「\(item.displayTitle)」")
    }

    // MARK: - 画师 / 作者原站其他作品主页智能跳转（支持存量旧图即时补拉 UID 后精准直达）

    public func authorWorksDestination(for item: WallpaperItem) -> AuthorWorksDestination? {
        PlatformMetadataFetcher.resolveAuthorWorksDestination(
            platform: item.sourcePlatform,
            authorName: item.authorName,
            authorId: item.authorId,
            artworkId: item.artworkId,
            sourcePageUrl: item.sourcePageUrl
        )
    }

    public func authorWorksDestination(for match: OriginalSearchMatch) -> AuthorWorksDestination? {
        PlatformMetadataFetcher.resolveAuthorWorksDestination(
            platform: match.platform,
            authorName: match.authorName,
            authorId: match.authorId,
            artworkId: match.artworkId,
            sourcePageUrl: match.sourcePageUrl
        )
    }

    public func canOpenAuthorWorks(for item: WallpaperItem) -> Bool {
        PlatformMetadataFetcher.canResolveOrFetchAuthorWorks(
            platform: item.sourcePlatform,
            authorName: item.authorName,
            authorId: item.authorId,
            artworkId: item.artworkId,
            sourcePageUrl: item.sourcePageUrl
        )
    }

    public func canOpenAuthorWorks(for match: OriginalSearchMatch) -> Bool {
        PlatformMetadataFetcher.canResolveOrFetchAuthorWorks(
            platform: match.platform,
            authorName: match.authorName,
            authorId: match.authorId,
            artworkId: match.artworkId,
            sourcePageUrl: match.sourcePageUrl
        )
    }

    public func authorWorksSiteName(for item: WallpaperItem) -> String {
        if let dest = authorWorksDestination(for: item) {
            return dest.siteDisplayName
        }
        return PlatformMetadataFetcher.inferredAuthorSiteName(
            platform: item.sourcePlatform,
            sourcePageUrl: item.sourcePageUrl
        )
    }

    public func authorWorksMenuTitle(for item: WallpaperItem) -> String {
        let siteName = authorWorksSiteName(for: item)
        if let author = item.authorName?.trimmingCharacters(in: .whitespacesAndNewlines), !author.isEmpty {
            return "前往 \(siteName) 查看「\(author)」的其他作品"
        }
        return "前往 \(siteName) 查看该作者的其他作品"
    }

    public func authorWorksMenuTitle(for match: OriginalSearchMatch) -> String {
        let siteName = authorWorksDestination(for: match)?.siteDisplayName
            ?? PlatformMetadataFetcher.inferredAuthorSiteName(
                platform: match.platform,
                sourcePageUrl: match.sourcePageUrl
            )
        if let author = match.authorName?.trimmingCharacters(in: .whitespacesAndNewlines), !author.isEmpty {
            return "前往 \(siteName) 查看「\(author)」的其他作品"
        }
        return "前往 \(siteName) 查看该作者的其他作品"
    }

    /// 在默认浏览器中打开该壁纸作者在来源网站的主页 / 作品集（若存量壁纸尚无作者 UID 但具备平台作品 ID，自动瞬时拉取回填后精准打开）
    public func openAuthorWorksInBrowser(for item: WallpaperItem) {
        let currentDest = authorWorksDestination(for: item)
        if let dest = currentDest, dest.isExactProfile {
            NSWorkspace.shared.open(dest.url)
            return
        }

        let resolvedPixivId = (item.sourcePlatform == .pixiv ? item.artworkId : nil)
            ?? item.sourcePageUrl.flatMap { PlatformMetadataFetcher.extractPixivIdFromSourceURL($0) }
        let fetchTarget: (platform: WallpaperSourcePlatform, artId: String)? = {
            if let pxId = resolvedPixivId?.trimmingCharacters(in: .whitespacesAndNewlines), !pxId.isEmpty {
                return (.pixiv, pxId)
            }
            if let artId = item.artworkId?.trimmingCharacters(in: .whitespacesAndNewlines), !artId.isEmpty,
               (item.sourcePlatform == .wallhaven || item.sourcePlatform == .konachan) {
                return (item.sourcePlatform, artId)
            }
            return nil
        }()

        guard let targetInfo = fetchTarget else {
            if let fallback = currentDest {
                NSWorkspace.shared.open(fallback.url)
            } else {
                showToast("该壁纸暂无可用的原站作者主页信息")
            }
            return
        }

        let itemId = item.id
        let pageUrl = item.sourcePageUrl
        let authSnapshot = currentSiteAuthBundle

        Task { @MainActor [weak self] in
            guard let self = self else { return }
            if let meta = try? await PlatformMetadataFetcher.shared.fetchMetadata(
                platform: targetInfo.platform,
                artworkId: targetInfo.artId,
                sourcePageUrl: pageUrl,
                auth: authSnapshot
            ) {
                if let liveItem = self.wallpapers.first(where: { $0.id == itemId }) {
                    self.applyFetchedMetadata(meta, to: liveItem)
                    self.bumpLibraryContentRevision()
                    try? self.modelContext.save()
                    if let exactDest = self.authorWorksDestination(for: liveItem) {
                        NSWorkspace.shared.open(exactDest.url)
                        return
                    }
                }
                if let metaDest = PlatformMetadataFetcher.resolveAuthorWorksDestination(
                    platform: meta.platform,
                    authorName: meta.authorName,
                    authorId: meta.authorId,
                    artworkId: meta.artworkId,
                    sourcePageUrl: meta.sourcePageUrl
                ) {
                    NSWorkspace.shared.open(metaDest.url)
                    return
                }
            }

            if let fallback = currentDest {
                NSWorkspace.shared.open(fallback.url)
            } else if let rawPage = pageUrl, let url = URL(string: rawPage) {
                NSWorkspace.shared.open(url)
                self.showToast("未能直接获取作者主页，已为您打开作品原网页")
            } else {
                self.showToast("未能获取该作品的原站作者信息")
            }
        }
    }

    /// 在默认浏览器中打开「全网搜原图」匹配条目的作者主页 / 其他作品列表
    public func openAuthorWorksInBrowser(for match: OriginalSearchMatch) {
        let currentDest = authorWorksDestination(for: match)
        if let dest = currentDest, dest.isExactProfile {
            NSWorkspace.shared.open(dest.url)
            return
        }

        let pxId = (match.platform == .pixiv ? match.artworkId : nil)
            ?? PlatformMetadataFetcher.extractPixivIdFromSourceURL(match.sourcePageUrl)
        guard let cleanPxId = pxId?.trimmingCharacters(in: .whitespacesAndNewlines), !cleanPxId.isEmpty else {
            if let fallback = currentDest {
                NSWorkspace.shared.open(fallback.url)
            } else if let url = URL(string: match.sourcePageUrl) {
                NSWorkspace.shared.open(url)
            }
            return
        }

        let authSnapshot = currentSiteAuthBundle
        Task { @MainActor [weak self] in
            if let meta = try? await PlatformMetadataFetcher.shared.fetchPixivMetadata(
                illustId: cleanPxId,
                auth: authSnapshot
            ),
               let exactDest = PlatformMetadataFetcher.resolveAuthorWorksDestination(
                   platform: .pixiv,
                   authorName: meta.authorName ?? match.authorName,
                   authorId: meta.authorId,
                   artworkId: cleanPxId,
                   sourcePageUrl: meta.sourcePageUrl
               ) {
                NSWorkspace.shared.open(exactDest.url)
                return
            }
            if let fallback = currentDest {
                NSWorkspace.shared.open(fallback.url)
            } else if let url = URL(string: match.sourcePageUrl) {
                NSWorkspace.shared.open(url)
            } else {
                self?.showToast("未能获取该作品的原站作者信息")
            }
        }
    }

    /// 从「全网搜原图」结果一键下载高清无损原图，并直接原位覆盖当前本地原图（不留多余重复条目）
    public func downloadHDOriginalFromMatch(_ match: OriginalSearchMatch, replaceItem: WallpaperItem?) {
        guard let hdUrl = match.hdImageUrl, !hdUrl.isEmpty else {
            if let url = URL(string: match.sourcePageUrl) {
                NSWorkspace.shared.open(url)
            }
            return
        }

        let payload = WebCollectRequestPayload(
            imageUrl: hdUrl,
            pageUrl: match.sourcePageUrl,
            referer: match.referer,
            title: match.title,
            author: match.authorName,
            authorId: match.authorId,
            artworkId: match.artworkId,
            platform: match.platform.rawValue,
            tags: match.tags
        )

        guard let targetItem = replaceItem else {
            enqueueWebCollectPayloads([payload])
            showToast("已加入高清无损原图下载队列：\(match.title)")
            return
        }

        let targetId = targetItem.id
        let matchId = match.id
        guard !upgradingWallpaperIds.contains(targetId) else {
            showToast("正在下载并覆盖该壁纸原图，请稍候...")
            return
        }

        upgradingWallpaperIds.insert(targetId)
        upgradingOriginalMatchIds.insert(matchId)

        let taskItem = CollectDownloadTaskItem(
            title: "覆盖原图：\(match.title)",
            sourceUrl: match.sourcePageUrl,
            platform: match.platform,
            status: .downloading
        )
        downloadTasks.insert(taskItem, at: 0)
        let taskId = taskItem.id
        let authSnapshot = currentSiteAuthBundle

        Task { @MainActor [weak self] in
            guard let self = self else { return }
            defer {
                self.upgradingWallpaperIds.remove(targetId)
                self.upgradingOriginalMatchIds.remove(matchId)
            }
            do {
                let (data, ext) = try await LocalCollectorServer.downloadOriginalImageData(for: payload, auth: authSnapshot)
                self.updateDownloadTask(id: taskId, status: .analyzing)

                let upgraded = try await self.applyInPlaceOriginalOverwrite(
                    forWallpaperId: targetId,
                    newData: data,
                    detectedExtension: ext,
                    match: match
                )
                self.updateDownloadTask(id: taskId, status: .completed, resultingWallpaperId: upgraded.id)
                self.showToast(
                    "已原位覆盖原图：\(upgraded.displayTitle) (\(upgraded.formattedDimensions))",
                    action: ToastAction(title: "撤回覆盖") { [weak self] in
                        self?.undoOriginalOverwrite(forWallpaperId: targetId)
                    }
                )
            } catch {
                self.updateDownloadTask(id: taskId, status: .failed, error: error.localizedDescription)
                self.showToast("覆盖原图失败：\(error.localizedDescription)")
            }
        }
    }

    /// 核心原位覆盖原图执行器：自动无损备份覆盖前原图与全量元数据、替换本地文件（自动修正如 .jpg -> .png 后缀并清理旧文件）、保留相册/收藏/自定义标签、刷新缩略图缓存及桌面壁纸
    @discardableResult
    public func applyInPlaceOriginalOverwrite(
        forWallpaperId targetId: UUID,
        newData: Data,
        detectedExtension: String,
        match: OriginalSearchMatch
    ) async throws -> WallpaperItem {
        guard let currentTarget = wallpapers.first(where: { $0.id == targetId }) else {
            throw NSError(domain: "AppCoordinator", code: 404, userInfo: [
                NSLocalizedDescriptionKey: "目标本地壁纸已不存在"
            ])
        }

        let oldHash = currentTarget.fileHash
        let oldURL = currentTarget.fileURL

        // 1. 覆盖前强制建立本地原图无损备份与全量属性快照（若备份创建失败则立即中止覆盖，绝不损坏用户原图）
        let backupId = UUID()
        let prevEncoding = StorageService.inspectLocalImageEncoding(at: oldURL)
        let prevEncodingBadge = prevEncoding == .unknown
            ? (oldURL.pathExtension.isEmpty ? "原图" : oldURL.pathExtension.uppercased())
            : prevEncoding.badgeLabel
        let backupFileName = try StorageService.shared.backupWallpaperBeforeOverwrite(
            existingURL: oldURL,
            backupId: backupId,
            backupRootDirectory: overwriteBackupRootURL
        )
        let backupFileURL = overwriteBackupRootURL.appendingPathComponent(backupFileName)

        let preTitle = currentTarget.title
        let preFilePath = oldURL.standardizedFileURL.path
        let preContentHash = currentTarget.resolvedContentHash
        let preFileSizeBytes = currentTarget.fileSizeBytes
        let preStorageTypeRaw = currentTarget.storageTypeRaw
        let preSourceFolderId = currentTarget.sourceFolderId
        let prePixelWidth = currentTarget.pixelWidth
        let prePixelHeight = currentTarget.pixelHeight
        let preAspectCategoryRaw = currentTarget.aspectCategoryRaw
        let preResolutionTierRaw = currentTarget.resolutionTierRaw
        let prePrimaryHex = currentTarget.primaryHex
        let prePaletteHexList = currentTarget.paletteHexList
        let preStandardColorRaw = currentTarget.standardColorRaw
        let preBrightnessRaw = currentTarget.brightnessRaw
        let preWarmthRaw = currentTarget.warmthRaw
        let preStyleCategoryRaw = currentTarget.styleCategoryRaw
        let preTags = currentTarget.tags
        let preIsAnalyzed = currentTarget.isAnalyzed
        let preSourcePlatformRaw = currentTarget.sourcePlatformRaw
        let preSourcePageUrl = currentTarget.sourcePageUrl
        let preOriginalImageUrl = currentTarget.originalImageUrl
        let preOriginalTitle = currentTarget.originalTitle
        let preAuthorName = currentTarget.authorName
        let preAuthorId = currentTarget.authorId
        let preArtworkId = currentTarget.artworkId
        let preMetadataFetched = currentTarget.isMetadataFetched

        let finalURL: URL
        let switchedToManaged: Bool
        do {
            (finalURL, switchedToManaged) = try StorageService.shared.overwriteWallpaperFile(
                existingURL: oldURL,
                newData: newData,
                detectedExtension: detectedExtension,
                fallbackTitle: match.title,
                fallbackPlatform: match.platform
            )
        } catch {
            try? FileManager.default.removeItem(at: backupFileURL)
            throw error
        }

        let finalStorageType: WallpaperStorageType = switchedToManaged ? .managed : currentTarget.storageType
        let newHash: String
        let newContentHash: String
        let newSize: Int64
        let fast = try StorageService.shared.computeFastFileHash(for: finalURL)
        newContentHash = fast.hash.lowercased()

        if finalStorageType == .external,
           let extFp = StorageService.shared.computeExternalReferenceFingerprint(for: finalURL) {
            newHash = extFp.fingerprint
            newSize = extFp.fileSize
        } else {
            newHash = fast.hash
            newSize = fast.fileSize
        }

        // 若图库中碰巧已存在另一条拥有相同新哈希的冗余副本，自动合并其收藏/相册关系并清理冗余项，防止唯一索引冲突
        if let duplicateOther = wallpapers.first(where: { $0.id != targetId && $0.fileHash == newHash }) {
            if duplicateOther.isFavorite {
                currentTarget.isFavorite = true
            }
            cleanupReferencesForDeletedWallpapers(
                [duplicateOther.id],
                replacementByVictimId: [duplicateOther.id: currentTarget]
            )
            if duplicateOther.storageType == .managed &&
               duplicateOther.fileURL.standardizedFileURL != finalURL.standardizedFileURL {
                try? FileManager.default.removeItem(at: duplicateOther.fileURL)
            }
            modelContext.delete(duplicateOther)
            try? modelContext.save()
        }

        // 优先更新路径与指纹并存盘，确保外部目录 FSEvents 监听回调零误删、零重复入库
        currentTarget.filePath = finalURL.standardizedFileURL.path
        currentTarget.fileHash = newHash
        currentTarget.contentHash = newContentHash
        currentTarget.fileSizeBytes = newSize
        currentTarget.storageType = finalStorageType
        saveStore()

        // 将本次覆盖备份压入该壁纸的无损撤回栈，并持久化索引
        let undoSnapshot = OriginalOverwriteUndoSnapshot(
            id: backupId,
            wallpaperId: targetId,
            createdAt: Date(),
            overwrittenByTitle: match.title,
            backupFileName: backupFileName,
            replacedFilePath: finalURL.standardizedFileURL.path,
            previousTitle: preTitle,
            previousFilePath: preFilePath,
            previousFileHash: oldHash,
            previousContentHash: preContentHash,
            previousFileSizeBytes: preFileSizeBytes,
            previousStorageTypeRaw: preStorageTypeRaw,
            previousSourceFolderId: preSourceFolderId,
            previousEncodingBadge: prevEncodingBadge,
            previousPixelWidth: prePixelWidth,
            previousPixelHeight: prePixelHeight,
            previousAspectCategoryRaw: preAspectCategoryRaw,
            previousResolutionTierRaw: preResolutionTierRaw,
            previousPrimaryHex: prePrimaryHex,
            previousPaletteHexList: prePaletteHexList,
            previousStandardColorRaw: preStandardColorRaw,
            previousBrightnessRaw: preBrightnessRaw,
            previousWarmthRaw: preWarmthRaw,
            previousStyleCategoryRaw: preStyleCategoryRaw,
            previousTags: preTags,
            previousIsAnalyzed: preIsAnalyzed,
            previousSourcePlatformRaw: preSourcePlatformRaw,
            previousSourcePageUrl: preSourcePageUrl,
            previousOriginalImageUrl: preOriginalImageUrl,
            previousOriginalTitle: preOriginalTitle,
            previousAuthorName: preAuthorName,
            previousAuthorId: preAuthorId,
            previousArtworkId: preArtworkId,
            previousMetadataFetched: preMetadataFetched
        )
        pushOverwriteUndoSnapshot(undoSnapshot)
        metadataAdoptionUndoByWallpaperId.removeValue(forKey: targetId)

        // 失效旧/新缩略图双级缓存与重复检测缓存，并将搜原图历史缓存平滑迁移至新文件指纹（关闭再打开无需重复联网检索）
        await ThumbnailCache.shared.invalidateCache(for: oldHash)
        await DuplicateDetectionService.shared.invalidateCachedSignature(for: oldHash)
        if newHash != oldHash {
            await ThumbnailCache.shared.invalidateCache(for: newHash)
            await DuplicateDetectionService.shared.invalidateCachedSignature(for: newHash)
            await OriginalImageSearcher.shared.migrateCache(fromKey: oldHash, toKey: newHash)
        }

        // 重新分析高清原图的精确像素分辨率、色彩基因与题材/角色/作品 IP 标签
        let analysis = await ImageAnalyzer.shared.analyzeImage(
            at: finalURL,
            sourcePlatform: match.platform,
            hintTags: match.tags,
            preferredTier: self.preferredAIModelTier,
            characterThreshold: self.characterConfidenceThreshold
        )
        let dims = StorageService.shared.readImageDimensions(at: finalURL)
            ?? (analysis.map { ($0.pixelWidth, $0.pixelHeight) })
            ?? (match.pixelWidth ?? currentTarget.pixelWidth, match.pixelHeight ?? currentTarget.pixelHeight)

        currentTarget.pixelWidth = dims.0
        currentTarget.pixelHeight = dims.1
        currentTarget.aspectCategory = AspectCategory.classify(width: dims.0, height: dims.1)
        currentTarget.resolutionTier = ResolutionTier.classify(width: dims.0, height: dims.1)

        if let res = analysis {
            currentTarget.primaryHex = res.primaryHex
            currentTarget.paletteHexList = res.paletteHexList
            currentTarget.standardColor = res.standardColor
            currentTarget.brightnessLevel = res.brightness
            currentTarget.warmthLevel = res.warmth
            currentTarget.styleCategory = res.styleCategory
            currentTarget.applyDetectedFocalPointIfUnlocked(x: res.focalPointX, y: res.focalPointY)
        }

        // 写入原站原始命名、画师、平台与标签（完整保留原有的手动标签与文件夹分类标签）
        currentTarget.originalTitle = match.title
        if let author = match.authorName, !author.isEmpty {
            currentTarget.authorName = author
        }
        if let authorId = match.authorId, !authorId.isEmpty {
            currentTarget.authorId = authorId
        }
        currentTarget.sourcePlatform = match.platform
        if let artId = match.artworkId {
            currentTarget.artworkId = artId
        }
        currentTarget.sourcePageUrl = match.sourcePageUrl
        if let hd = match.hdImageUrl {
            currentTarget.originalImageUrl = hd
        }

        let manualAndFolder = currentTarget.tags.filter { $0.source == .manual || $0.source == .folder }
        let webEntries = match.tags.map { WallpaperTagEntry(name: $0, source: .web) }
        let visionEntries = analysis?.visionTags ?? currentTarget.tags.filter { $0.source == .vision }
        currentTarget.tags = manualAndFolder + webEntries + visionEntries
        if let rating = analysis?.detectedContentRating {
            currentTarget.applyDetectedContentRatingIfUnlocked(rating)
        } else if ImageAnalyzer.containsExplicitR18TagOrFolderSignal(tags: match.tags, filePath: currentTarget.filePath) {
            currentTarget.applyDetectedContentRatingIfUnlocked(.r18)
        }
        currentTarget.isAnalyzed = true
        currentTarget.isMetadataFetched = true
        currentTarget.rebuildSearchableText()
        metadataMutationRevision &+= 1
        bumpLibraryContentRevision()
        saveStore()
        memorizeWallpaperMetadata(currentTarget)
        refreshDuplicateGroupsForUpdatedWallpaper(currentTarget)

        // 预热高清新缩略图缓存
        _ = await ThumbnailCache.shared.thumbnail(for: finalURL, fileHash: newHash, tier: .grid)
        _ = await ThumbnailCache.shared.thumbnail(for: finalURL, fileHash: newHash, tier: .preview)

        // 若该壁纸当前正显示在任意显示器桌面上，立即热刷新桌面渲染为新覆盖的高清原图
        let activeScale = activeRule?.scalingMode ?? fallbackScalingMode
        let preferDark = environment.appearance == .dark
        for (screenId, activeWpId) in activeScreenWallpapers where activeWpId == targetId {
            if let scInfo = environment.screens.first(where: { $0.id == screenId }),
               let nsScreen = WallpaperApplier.shared.findNSScreen(matching: scInfo) {
                WallpaperApplier.shared.applyWallpaper(
                    fileURL: finalURL,
                    primaryHex: currentTarget.primaryHex,
                    scalingMode: activeScale,
                    preferDarkBackdrop: preferDark,
                    to: nsScreen
                )
            }
        }
        QuickLookPreviewCoordinator.shared.syncWithCoordinatorState()

        return currentTarget
    }

    // MARK: - 原位覆盖原图无损撤回（Undo Stack · 持久化备份 · 桌面与缓存全链路回滚）

    private static let overwriteUndoMaxStepsPerWallpaper = 3
    private static let overwriteUndoMaxGlobalEntries = 30
    private static let overwriteUndoRetentionSeconds: TimeInterval = 7 * 86_400

    private var overwriteUndoManifestURL: URL {
        overwriteBackupRootURL.appendingPathComponent("manifest.json")
    }

    /// 获取指定壁纸最近一次可撤回的原位覆盖备份快照
    public func latestOverwriteUndoSnapshot(for wallpaperId: UUID) -> OriginalOverwriteUndoSnapshot? {
        overwriteUndoStacksByWallpaperId[wallpaperId]?.last
    }

    /// 获取指定壁纸当前可连续撤回的覆盖步数
    public func overwriteUndoCount(for wallpaperId: UUID) -> Int {
        overwriteUndoStacksByWallpaperId[wallpaperId]?.count ?? 0
    }

    /// 指定壁纸是否存在可撤回的原位覆盖备份
    public func canUndoOriginalOverwrite(for wallpaperId: UUID) -> Bool {
        latestOverwriteUndoSnapshot(for: wallpaperId) != nil
    }

    /// 获取指定壁纸最近一次可撤回的「仅采纳命名与标签」快照
    public func latestMetadataAdoptionUndo(for wallpaperId: UUID) -> MetadataAdoptionUndoSnapshot? {
        metadataAdoptionUndoByWallpaperId[wallpaperId]
    }

    /// UI 一键触发原位覆盖撤回（自动防重入并提示还原结果）
    public func undoOriginalOverwrite(forWallpaperId targetId: UUID) {
        guard !upgradingWallpaperIds.contains(targetId),
              !restoringOverwriteWallpaperIds.contains(targetId) else {
            showToast("正在处理该壁纸的原图文件，请稍候...")
            return
        }
        guard canUndoOriginalOverwrite(for: targetId) else {
            showToast("该壁纸暂无可撤回的覆盖记录")
            return
        }

        upgradingWallpaperIds.insert(targetId)
        restoringOverwriteWallpaperIds.insert(targetId)

        Task { @MainActor [weak self] in
            guard let self = self else { return }
            defer {
                self.upgradingWallpaperIds.remove(targetId)
                self.restoringOverwriteWallpaperIds.remove(targetId)
            }
            do {
                let restored = try await self.undoInPlaceOriginalOverwrite(forWallpaperId: targetId)
                let remainingSteps = self.overwriteUndoCount(for: targetId)
                if remainingSteps > 0 {
                    self.showToast(
                        "已撤回覆盖，恢复为：\(restored.displayTitle) (\(restored.formattedDimensions))",
                        action: ToastAction(title: "继续撤回") { [weak self] in
                            self?.undoOriginalOverwrite(forWallpaperId: targetId)
                        }
                    )
                } else {
                    self.showToast("已撤回覆盖，无损恢复原图：\(restored.displayTitle) (\(restored.formattedDimensions))")
                }
            } catch {
                self.showToast("撤回覆盖失败：\(error.localizedDescription)")
            }
        }
    }

    /// 核心原位覆盖无损撤回执行器：从备份还原原路径图片、清理覆盖产生的新后缀文件、100% 恢复覆盖前元数据及桌面壁纸
    @discardableResult
    public func undoInPlaceOriginalOverwrite(forWallpaperId targetId: UUID) async throws -> WallpaperItem {
        guard let currentTarget = wallpapers.first(where: { $0.id == targetId }) else {
            removeOverwriteUndoBackups(forWallpaperIds: [targetId])
            throw NSError(domain: "AppCoordinator", code: 404, userInfo: [
                NSLocalizedDescriptionKey: "目标壁纸已不在图库中"
            ])
        }
        guard var stack = overwriteUndoStacksByWallpaperId[targetId],
              let snapshot = stack.last else {
            throw NSError(domain: "AppCoordinator", code: 409, userInfo: [
                NSLocalizedDescriptionKey: "没有可撤回的原图覆盖备份"
            ])
        }

        let backupFileURL = overwriteBackupRootURL.appendingPathComponent(snapshot.backupFileName)
        guard FileManager.default.fileExists(atPath: backupFileURL.path) else {
            stack.removeLast()
            if stack.isEmpty {
                overwriteUndoStacksByWallpaperId.removeValue(forKey: targetId)
            } else {
                overwriteUndoStacksByWallpaperId[targetId] = stack
            }
            persistOverwriteUndoManifestIfNeeded()
            throw NSError(domain: "AppCoordinator", code: 410, userInfo: [
                NSLocalizedDescriptionKey: "覆盖前的原图备份文件已丢失，无法撤回"
            ])
        }

        let overwrittenHash = currentTarget.fileHash
        let currentURL = currentTarget.fileURL
        let targetRestoreURL = URL(fileURLWithPath: snapshot.previousFilePath)
        let otherReferencesCurrentURL = wallpapers.contains {
            $0.id != targetId && $0.fileURL.standardizedFileURL == currentURL.standardizedFileURL
        }
        let prevPlatform = WallpaperSourcePlatform(rawValue: snapshot.previousSourcePlatformRaw) ?? .local

        let (finalRestoredURL, switchedToManaged) = try StorageService.shared.restoreWallpaperFileFromBackup(
            backupURL: backupFileURL,
            targetRestoreURL: targetRestoreURL,
            currentOverwrittenURL: currentURL,
            shouldRemoveOverwrittenFileIfDifferent: !otherReferencesCurrentURL,
            fallbackTitle: snapshot.previousTitle,
            fallbackPlatform: prevPlatform
        )

        let intendedStorageType = WallpaperStorageType(rawValue: snapshot.previousStorageTypeRaw) ?? .managed
        let restoredStorageType: WallpaperStorageType = switchedToManaged ? .managed : intendedStorageType

        let fast = try StorageService.shared.computeFastFileHash(for: finalRestoredURL)
        let restoredContentHash = fast.hash.lowercased()
        let restoredFileHash: String
        let restoredFileSize: Int64

        if restoredStorageType == .external,
           let extFp = StorageService.shared.computeExternalReferenceFingerprint(for: finalRestoredURL) {
            restoredFileHash = extFp.fingerprint
            restoredFileSize = extFp.fileSize
        } else {
            restoredFileHash = fast.hash
            restoredFileSize = fast.fileSize
        }

        // 若还原后的哈希在图库中碰巧与另一条冗余项冲突，自动吸收合并以保护唯一约束
        if let duplicateOther = wallpapers.first(where: { $0.id != targetId && $0.fileHash == restoredFileHash }) {
            if duplicateOther.isFavorite {
                currentTarget.isFavorite = true
            }
            cleanupReferencesForDeletedWallpapers(
                [duplicateOther.id],
                replacementByVictimId: [duplicateOther.id: currentTarget]
            )
            if duplicateOther.storageType == .managed &&
               duplicateOther.fileURL.standardizedFileURL != finalRestoredURL.standardizedFileURL {
                try? FileManager.default.removeItem(at: duplicateOther.fileURL)
            }
            modelContext.delete(duplicateOther)
            try? modelContext.save()
        }

        // 完整恢复覆盖前的全部文件信息、尺寸、色彩特征与多源标签元数据
        currentTarget.title = snapshot.previousTitle
        currentTarget.filePath = finalRestoredURL.standardizedFileURL.path
        currentTarget.fileHash = restoredFileHash
        currentTarget.contentHash = snapshot.previousContentHash ?? restoredContentHash
        currentTarget.fileSizeBytes = restoredFileSize
        currentTarget.storageType = restoredStorageType
        currentTarget.sourceFolderId = restoredStorageType == .external ? snapshot.previousSourceFolderId : nil

        currentTarget.pixelWidth = snapshot.previousPixelWidth
        currentTarget.pixelHeight = snapshot.previousPixelHeight
        currentTarget.aspectCategoryRaw = snapshot.previousAspectCategoryRaw
        currentTarget.resolutionTierRaw = snapshot.previousResolutionTierRaw
        currentTarget.primaryHex = snapshot.previousPrimaryHex
        currentTarget.paletteHexList = snapshot.previousPaletteHexList
        currentTarget.standardColorRaw = snapshot.previousStandardColorRaw
        currentTarget.brightnessRaw = snapshot.previousBrightnessRaw
        currentTarget.warmthRaw = snapshot.previousWarmthRaw

        currentTarget.styleCategoryRaw = snapshot.previousStyleCategoryRaw
        currentTarget.tags = snapshot.previousTags
        currentTarget.isAnalyzed = snapshot.previousIsAnalyzed
        currentTarget.sourcePlatformRaw = snapshot.previousSourcePlatformRaw
        currentTarget.sourcePageUrl = snapshot.previousSourcePageUrl
        currentTarget.originalImageUrl = snapshot.previousOriginalImageUrl
        currentTarget.originalTitle = snapshot.previousOriginalTitle
        currentTarget.authorName = snapshot.previousAuthorName
        currentTarget.authorId = snapshot.previousAuthorId
        currentTarget.artworkId = snapshot.previousArtworkId
        currentTarget.isMetadataFetched = snapshot.previousMetadataFetched
        currentTarget.rebuildSearchableText()

        metadataMutationRevision &+= 1
        bumpLibraryContentRevision()
        saveStore()
        if WallpaperMetadataRecord.hasValuableMetadata(currentTarget) {
            memorizeWallpaperMetadata(currentTarget)
        }

        // 弹出已消费的撤回快照并删除对应备份文件
        stack.removeLast()
        if stack.isEmpty {
            overwriteUndoStacksByWallpaperId.removeValue(forKey: targetId)
        } else {
            overwriteUndoStacksByWallpaperId[targetId] = stack
        }
        metadataAdoptionUndoByWallpaperId.removeValue(forKey: targetId)
        try? FileManager.default.removeItem(at: backupFileURL)
        persistOverwriteUndoManifestIfNeeded()

        // 失效双级缩略图与重复检测签名，并将搜原图缓存逆向迁回还原后的原图指纹（面板无需重新联网检索）
        await ThumbnailCache.shared.invalidateCache(for: overwrittenHash)
        await DuplicateDetectionService.shared.invalidateCachedSignature(for: overwrittenHash)
        if restoredFileHash != overwrittenHash {
            await ThumbnailCache.shared.invalidateCache(for: restoredFileHash)
            await DuplicateDetectionService.shared.invalidateCachedSignature(for: restoredFileHash)
            await OriginalImageSearcher.shared.migrateCache(fromKey: overwrittenHash, toKey: restoredFileHash)
        }

        _ = await ThumbnailCache.shared.thumbnail(for: finalRestoredURL, fileHash: restoredFileHash, tier: .grid)
        _ = await ThumbnailCache.shared.thumbnail(for: finalRestoredURL, fileHash: restoredFileHash, tier: .preview)

        // 若该壁纸当前正显示在任意显示器桌面上，立即热回滚桌面壁纸为覆盖前的原图
        let activeScale = activeRule?.scalingMode ?? fallbackScalingMode
        let preferDark = environment.appearance == .dark
        for (screenId, activeWpId) in activeScreenWallpapers where activeWpId == targetId {
            if let scInfo = environment.screens.first(where: { $0.id == screenId }),
               let nsScreen = WallpaperApplier.shared.findNSScreen(matching: scInfo) {
                WallpaperApplier.shared.applyWallpaper(
                    fileURL: finalRestoredURL,
                    primaryHex: currentTarget.primaryHex,
                    scalingMode: activeScale,
                    preferDarkBackdrop: preferDark,
                    to: nsScreen
                )
            }
        }
        QuickLookPreviewCoordinator.shared.syncWithCoordinatorState()
        refreshDuplicateGroupsForUpdatedWallpaper(currentTarget)

        return currentTarget
    }

    private func pushOverwriteUndoSnapshot(_ snapshot: OriginalOverwriteUndoSnapshot) {
        var perItemStack = overwriteUndoStacksByWallpaperId[snapshot.wallpaperId] ?? []
        perItemStack.append(snapshot)
        while perItemStack.count > Self.overwriteUndoMaxStepsPerWallpaper {
            let evicted = perItemStack.removeFirst()
            let evictedURL = overwriteBackupRootURL.appendingPathComponent(evicted.backupFileName)
            try? FileManager.default.removeItem(at: evictedURL)
        }
        overwriteUndoStacksByWallpaperId[snapshot.wallpaperId] = perItemStack
        enforceGlobalOverwriteUndoQuota()
        persistOverwriteUndoManifestIfNeeded()
    }

    private func enforceGlobalOverwriteUndoQuota() {
        var allEntries = overwriteUndoStacksByWallpaperId.values.flatMap { $0 }
        guard allEntries.count > Self.overwriteUndoMaxGlobalEntries else { return }
        allEntries.sort { $0.createdAt < $1.createdAt }
        let overflowCount = allEntries.count - Self.overwriteUndoMaxGlobalEntries
        let evictedIds = Set(allEntries.prefix(overflowCount).map(\.id))

        for (wpId, stack) in overwriteUndoStacksByWallpaperId {
            var remaining: [OriginalOverwriteUndoSnapshot] = []
            for entry in stack {
                if evictedIds.contains(entry.id) {
                    let url = overwriteBackupRootURL.appendingPathComponent(entry.backupFileName)
                    try? FileManager.default.removeItem(at: url)
                } else {
                    remaining.append(entry)
                }
            }
            if remaining.isEmpty {
                overwriteUndoStacksByWallpaperId.removeValue(forKey: wpId)
            } else {
                overwriteUndoStacksByWallpaperId[wpId] = remaining
            }
        }
    }

    private func removeOverwriteUndoBackups(forWallpaperIds ids: Set<UUID>) {
        var mutated = false
        for wpId in ids {
            if let removedStack = overwriteUndoStacksByWallpaperId.removeValue(forKey: wpId) {
                mutated = true
                for snap in removedStack {
                    let url = overwriteBackupRootURL.appendingPathComponent(snap.backupFileName)
                    try? FileManager.default.removeItem(at: url)
                }
            }
        }
        if mutated {
            persistOverwriteUndoManifestIfNeeded()
        }
    }

    private func persistOverwriteUndoManifestIfNeeded() {
        guard shouldPersistOverwriteManifest else { return }
        let fm = FileManager.default
        let flattened = overwriteUndoStacksByWallpaperId.values
            .flatMap { $0 }
            .sorted { $0.createdAt < $1.createdAt }

        if flattened.isEmpty {
            try? fm.removeItem(at: overwriteUndoManifestURL)
            return
        }

        do {
            try fm.createDirectory(at: overwriteBackupRootURL, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(flattened)
            try data.write(to: overwriteUndoManifestURL, options: .atomic)
        } catch {
            // 备份索引落盘异常不阻断主流程，内存撤回栈仍完好可用
        }
    }

    internal func loadAndPruneOverwriteUndoManifest() {
        let fm = FileManager.default
        guard fm.fileExists(atPath: overwriteBackupRootURL.path) else { return }

        let liveIds = Set(wallpapers.map(\.id))
        let cutoff = Date().addingTimeInterval(-Self.overwriteUndoRetentionSeconds)
        var validByWallpaper: [UUID: [OriginalOverwriteUndoSnapshot]] = [:]
        var referencedBackupFiles = Set<String>(["manifest.json"])

        if let data = try? Data(contentsOf: overwriteUndoManifestURL) {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            if let decoded = try? decoder.decode([OriginalOverwriteUndoSnapshot].self, from: data) {
                for snap in decoded.sorted(by: { $0.createdAt < $1.createdAt }) {
                    let backupURL = overwriteBackupRootURL.appendingPathComponent(snap.backupFileName)
                    if snap.createdAt >= cutoff,
                       liveIds.contains(snap.wallpaperId),
                       fm.fileExists(atPath: backupURL.path) {
                        validByWallpaper[snap.wallpaperId, default: []].append(snap)
                        referencedBackupFiles.insert(snap.backupFileName)
                    } else {
                        try? fm.removeItem(at: backupURL)
                    }
                }
            }
        }

        // 清理备份目录内任何无索引引用的孤儿备份文件
        if let files = try? fm.contentsOfDirectory(at: overwriteBackupRootURL, includingPropertiesForKeys: nil) {
            for file in files where !referencedBackupFiles.contains(file.lastPathComponent) {
                try? fm.removeItem(at: file)
            }
        }

        overwriteUndoStacksByWallpaperId = validByWallpaper
        enforceGlobalOverwriteUndoQuota()
        persistOverwriteUndoManifestIfNeeded()
    }

    // MARK: - 统一设置中心导航与多站点凭证解析/在线校验编排

    public func openSettings(tab: SettingsTab = .general) {
        selectedSettingsTab = tab
        selectedSection = .settings
    }

    /// 弹出系统面板选择图片或文件夹复制导入至托管图库
    public func presentImportImagesPanel() {
        let panel = NSOpenPanel()
        panel.title = "选择要导入托管图库的图片或壁纸文件夹"
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.image, .folder]
        if panel.runModal() == .OK, !panel.urls.isEmpty {
            importURLsToManagedLibrary(panel.urls)
        }
    }

    /// 弹出系统面板绑定本地实时监听壁纸文件夹（原位引用不复制文件）
    public func presentBindFolderPanel() {
        let panel = NSOpenPanel()
        panel.title = "选择需要实时监听绑定的本地壁纸目录（不复制原图）"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            addWatchedFolder(url: url)
        }
    }

    public func rawCredential(for site: CredentialSite) -> String {
        switch site {
        case .pixiv: return pixivCookie
        case .wallhaven: return wallhavenCredential
        case .sauceNAO: return sauceNAOApiKey
        case .danbooru: return danbooruCredential
        case .moebooru: return moebooruCredential
        }
    }

    public func setRawCredential(_ value: String, for site: CredentialSite) {
        switch site {
        case .pixiv: pixivCookie = value
        case .wallhaven: wallhavenCredential = value
        case .sauceNAO: sauceNAOApiKey = value
        case .danbooru: danbooruCredential = value
        case .moebooru: moebooruCredential = value
        }
    }

    public func parsedCredential(for site: CredentialSite) -> ParsedSiteCredential {
        SiteCredentialService.parse(rawInput: rawCredential(for: site), for: site)
    }

    public func validationStatus(for site: CredentialSite) -> CredentialValidationResult {
        if let existing = credentialValidations[site] {
            return existing
        }
        let raw = rawCredential(for: site)
        if raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .unconfigured
        }
        return buildLocalPendingStatus(for: site, rawValue: raw)
    }

    internal func setValidationResultForTesting(_ result: CredentialValidationResult, for site: CredentialSite) {
        credentialValidations[site] = result
    }

    /// 已填写凭证的站点总数
    public var configuredCredentialSitesCount: Int {
        CredentialSite.allCases.filter {
            !rawCredential(for: $0).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }.count
    }

    private func handleCredentialInputMutated(for site: CredentialSite, rawValue: String) {
        guard !isLoadingPreferences else { return }
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            credentialValidations[site] = .unconfigured
        } else {
            let parsed = SiteCredentialService.parse(rawInput: trimmed, for: site)
            // 若用户粘贴了含 User-Agent 的 cURL / 请求头且当前未设置自定义 UA，自动贴心带入
            if let ua = parsed.extractedUserAgent, !ua.isEmpty, customBrowserUserAgent.trimmingCharacters(in: .whitespaces).isEmpty {
                customBrowserUserAgent = ua
            }
            credentialValidations[site] = buildLocalPendingStatus(for: site, rawValue: trimmed)
        }
        persistCredentialValidations()
    }

    private func buildLocalPendingStatus(for site: CredentialSite, rawValue: String) -> CredentialValidationResult {
        let parsed = SiteCredentialService.parse(rawInput: rawValue, for: site)
        if let warn = parsed.localWarning {
            return CredentialValidationResult(
                state: .parsedPending,
                summary: "已识别为\(parsed.detectedFormat) · 待检查字段",
                detail: warn
            )
        }
        let badgeSummary = parsed.recognizedBadges.isEmpty ? "" : "（\(parsed.recognizedBadges.joined(separator: " · "))）"
        return CredentialValidationResult(
            state: .parsedPending,
            summary: "已自动解析\(parsed.detectedFormat)\(badgeSummary) · 点击验证可用性",
            detail: "脱敏摘要：\(parsed.maskedPreview)"
        )
    }

    private func persistCredentialValidations() {
        guard !isInMemoryOnly, !isLoadingPreferences else { return }
        var rawDict: [String: CredentialValidationResult] = [:]
        for (site, res) in credentialValidations where res.state != .checking {
            rawDict[site.rawValue] = res
        }
        if let encoded = try? JSONEncoder().encode(rawDict) {
            UserDefaults.standard.set(encoded, forKey: "AuraWall.CredentialValidationsJSON")
        }
    }

    /// 从剪贴板一键粘贴完整 Cookie / API Key，自动解析并立即执行在线可用性检测
    public func pasteAndValidateCredential(for site: CredentialSite) {
        guard let str = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !str.isEmpty else {
            showToast("剪贴板中没有可粘贴的文本内容")
            return
        }
        setRawCredential(str, for: site)
        validateSiteCredential(site)
    }

    public func clearCredential(for site: CredentialSite) {
        setRawCredential("", for: site)
        if site == .wallhaven {
            wallhavenDiscoveredApiKey = ""
        }
        credentialValidations[site] = .unconfigured
        persistCredentialValidations()
        showToast("已清空 \(site.shortName) 凭证")
    }

    /// 对单个站点执行在线可用性验证并更新反馈状态
    public func validateSiteCredential(_ site: CredentialSite, silentToast: Bool = false) {
        let raw = rawCredential(for: site).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else {
            credentialValidations[site] = .unconfigured
            persistCredentialValidations()
            if !silentToast {
                showToast("请先粘贴 \(site.shortName) 的 Cookie 或密钥")
            }
            return
        }

        let parsed = SiteCredentialService.parse(rawInput: raw, for: site)
        if let ua = parsed.extractedUserAgent, !ua.isEmpty, customBrowserUserAgent.trimmingCharacters(in: .whitespaces).isEmpty {
            customBrowserUserAgent = ua
        }

        credentialValidations[site] = CredentialValidationResult(
            state: .checking,
            summary: "正在连接 \(site.shortName) 验证凭证可用性...",
            detail: "已本地提取：\(parsed.maskedPreview)"
        )

        let uaSnapshot = customBrowserUserAgent.isEmpty ? nil : customBrowserUserAgent
        Task { @MainActor [weak self] in
            let result = await SiteCredentialService.shared.validateCredential(
                for: site,
                rawInput: raw,
                customUserAgent: uaSnapshot
            )
            guard let self = self else { return }
            // 若校验期间用户尚未清空或改成别的文本，应用校验结果
            guard self.rawCredential(for: site).trimmingCharacters(in: .whitespacesAndNewlines) == raw else {
                return
            }
            if site == .wallhaven, let autoKey = result.discoveredApiKey, !autoKey.isEmpty {
                self.wallhavenDiscoveredApiKey = autoKey
            }
            self.credentialValidations[site] = result
            self.persistCredentialValidations()

            if !silentToast {
                switch result.state {
                case .valid:
                    self.showToast("✓ \(result.summary)")
                case .invalid:
                    self.showToast("✗ \(result.summary)")
                case .networkError:
                    self.showToast("⚠️ \(result.summary)")
                default:
                    break
                }
            }
        }
    }

    /// 一键并发校验所有已填写凭证的第三方站点
    public func validateAllConfiguredCredentials() {
        let targets = CredentialSite.allCases.filter {
            !rawCredential(for: $0).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        guard !targets.isEmpty else {
            showToast("当前尚未填写任何站点的 Cookie 或密钥")
            return
        }
        showToast("正在并发验证 \(targets.count) 个已配置站点凭证...")
        for site in targets {
            validateSiteCredential(site, silentToast: true)
        }
    }

    // MARK: - 本地 AI 角色、作品 IP 与场景识别多模型引擎管理 + 单张/全库重新智能分析

    public var hasActiveExtensionAIModel: Bool {
        switch preferredAIModelTier {
        case .camieV2:
            return camieTaggerStatus.isReady || wdTaggerStatus.isReady
        case .wdSwinV2:
            return wdTaggerStatus.isReady || camieTaggerStatus.isReady
        case .nativeVisionOnly:
            return false
        }
    }

    public var activeRunningAIModelName: String {
        switch preferredAIModelTier {
        case .camieV2:
            if camieTaggerStatus.isReady { return "Camie-Tagger-v2 旗舰引擎" }
            if wdTaggerStatus.isReady { return "WD-SwinV2-v3 均衡引擎" }
            return "重构版原生视觉引擎"
        case .wdSwinV2:
            if wdTaggerStatus.isReady { return "WD-SwinV2-v3 均衡引擎" }
            if camieTaggerStatus.isReady { return "Camie-Tagger-v2 旗舰引擎" }
            return "重构版原生视觉引擎"
        case .nativeVisionOnly:
            return "重构版原生视觉引擎"
        }
    }

    private func setupAIModelsStatusSubscription() {
        Task { [weak self] in
            await CamieTaggerService.shared.addStatusListener { [weak self] newStatus in
                Task { @MainActor [weak self] in
                    guard let self = self else { return }
                    let wasInstalling = self.pendingAutoReanalyzeOnCamieInstall
                    self.camieTaggerStatus = newStatus

                    if wasInstalling, case .ready = newStatus {
                        self.pendingAutoReanalyzeOnCamieInstall = false
                        if self.autoReanalyzeAfterModelReady && !self.wallpapers.isEmpty {
                            self.showToast("Camie-Tagger-v2 旗舰模型已就绪，正在自动升级全库角色与作品标签...")
                            self.reanalyzeEntireLibrary(silentStartToast: true)
                        } else {
                            self.showToast("✓ Camie-Tagger-v2 旗舰角色与作品 IP 引擎已就绪")
                        }
                    } else if wasInstalling, case .failed(let msg) = newStatus {
                        self.pendingAutoReanalyzeOnCamieInstall = false
                        self.showToast("Camie 模型安装失败：\(msg)")
                    }
                }
            }

            await WDTaggerService.shared.addStatusListener { [weak self] newStatus in
                Task { @MainActor [weak self] in
                    guard let self = self else { return }
                    let wasInstalling = self.pendingAutoReanalyzeOnWDInstall
                    self.wdTaggerStatus = newStatus

                    if wasInstalling, case .ready = newStatus {
                        self.pendingAutoReanalyzeOnWDInstall = false
                        if self.autoReanalyzeAfterModelReady && !self.wallpapers.isEmpty {
                            self.showToast("WD-SwinV2 角色模型已就绪，正在自动升级全库壁纸标签...")
                            self.reanalyzeEntireLibrary(silentStartToast: true)
                        } else {
                            self.showToast("✓ WD-SwinV2-v3 轻量角色与场景模型已编译就绪")
                        }
                    } else if wasInstalling, case .failed(let msg) = newStatus {
                        self.pendingAutoReanalyzeOnWDInstall = false
                        self.showToast("WD 模型安装失败：\(msg)")
                    }
                }
            }

            await AnimeQualityAndStyleService.shared.addStatusListener { [weak self] newStatus in
                Task { @MainActor [weak self] in
                    self?.aestheticStyleStatus = newStatus
                }
            }
        }
    }

    public func startAestheticStyleModelDownload() {
        Task {
            await AnimeQualityAndStyleService.shared.startDownloadAndInstall()
        }
    }

    public func cancelAestheticStyleModelDownload() {
        Task {
            await AnimeQualityAndStyleService.shared.cancelDownload()
        }
        showToast("已取消画功质检与纯画风引擎下载")
    }

    public func uninstallAestheticStyleModel() {
        Task {
            await AnimeQualityAndStyleService.shared.uninstallModel()
        }
        showToast("已清理推荐画功质检与纯画风引擎模型")
    }

    public func startCamieModelDownload() {
        pendingAutoReanalyzeOnCamieInstall = true
        preferredAIModelTier = .camieV2
        Task {
            await CamieTaggerService.shared.startDownloadAndInstall()
        }
    }

    public func cancelCamieModelDownload() {
        pendingAutoReanalyzeOnCamieInstall = false
        Task {
            await CamieTaggerService.shared.cancelDownload()
        }
        showToast("已取消 Camie-Tagger-v2 下载")
    }

    public func uninstallCamieModel() {
        pendingAutoReanalyzeOnCamieInstall = false
        Task {
            await CamieTaggerService.shared.uninstallModel()
        }
        if preferredAIModelTier == .camieV2 && wdTaggerStatus.isReady {
            preferredAIModelTier = .wdSwinV2
        }
        showToast("已清理 Camie-Tagger-v2 模型并释放磁盘空间")
    }

    public func startWDTaggerModelDownload() {
        pendingAutoReanalyzeOnWDInstall = true
        preferredAIModelTier = .wdSwinV2
        Task {
            await WDTaggerService.shared.startDownloadAndCompile()
        }
    }

    public func cancelWDTaggerModelDownload() {
        pendingAutoReanalyzeOnWDInstall = false
        Task {
            await WDTaggerService.shared.cancelDownload()
        }
        showToast("已取消 WD-SwinV2 模型下载")
    }

    public func uninstallWDTaggerModel() {
        pendingAutoReanalyzeOnWDInstall = false
        Task {
            await WDTaggerService.shared.uninstallModel()
        }
        if preferredAIModelTier == .wdSwinV2 && camieTaggerStatus.isReady {
            preferredAIModelTier = .camieV2
        }
        showToast("已移除 WD-SwinV2 模型并释放磁盘空间")
    }

    /// 已识别包含二次元角色标签的壁纸数量
    public var characterTaggedWallpaperCount: Int {
        wallpapers.filter { !$0.isGlobalBlocked && $0.tags.contains(where: { $0.source == .character }) }.count
    }

    /// 已识别包含游戏/番剧作品 IP 标签的壁纸数量
    public var copyrightTaggedWallpaperCount: Int {
        wallpapers.filter { !$0.isGlobalBlocked && $0.tags.contains(where: { $0.source == .copyright }) }.count
    }

    /// 对单张壁纸立即重新执行本地 AI 题材分类与角色/作品/美学标签识别
    public func reanalyzeWallpaper(_ item: WallpaperItem) {
        guard !inFlightAnalysisIds.contains(item.id) else {
            showToast("该壁纸正在后台识别中...")
            return
        }
        guard StorageService.shared.isSupportedImageFile(item.fileURL) else {
            showToast("文件未下载至本地或不存在，已跳过云端占位项")
            return
        }

        let itemId = item.id
        let fileURL = item.fileURL
        let platform = item.sourcePlatform
        let cleanHints = item.tags
            .filter { $0.source == .manual || $0.source == .folder || $0.source == .web }
            .map(\.name)
        let selectedTier = preferredAIModelTier
        let charThresh = characterConfidenceThreshold

        inFlightAnalysisIds.insert(itemId)
        analyzingCount += 1

        Task { @MainActor [weak self] in
            let res = await ImageAnalyzer.shared.analyzeImage(
                at: fileURL,
                sourcePlatform: platform,
                hintTags: cleanHints,
                preferredTier: selectedTier,
                characterThreshold: charThresh
            )
            guard let self = self else { return }
            self.inFlightAnalysisIds.remove(itemId)
            self.analyzingCount = max(0, self.analyzingCount - 1)

            guard let res = res,
                  let target = self.wallpapers.first(where: { $0.id == itemId }) else {
                self.showToast("重新识别失败：无法读取本地图像")
                return
            }

            Self.applyAnalysisResult(res, to: target)
            self.bumpLibraryContentRevision()
            self.saveStore()
            self.memorizeWallpaperMetadata(target)
            if target.isR18 {
                self.sanitizeSelectionAndDesktopForHiddenR18()
            }

            let roles = res.visionTags.filter { $0.source == .character }.map(\.name)
            let ips = res.visionTags.filter { $0.source == .copyright }.map(\.name)
            if !roles.isEmpty || !ips.isEmpty {
                let detail = (roles + ips).joined(separator: " · ")
                self.showToast("已归类「\(res.styleCategory.rawValue)」· \(detail)")
            } else {
                self.showToast("已刷新分类为「\(res.styleCategory.rawValue)」与智能标签")
            }
        }
    }

    /// 对全图库执行一键重新智能分析（100% 保留手动、文件夹与原站标签，仅升级题材分类、角色、作品 IP 与 AI 视觉标签）
    public func reanalyzeEntireLibrary(silentStartToast: Bool = false) {
        let validTargets = wallpapers.filter { !$0.isGlobalBlocked }
        guard !validTargets.isEmpty else {
            showToast("当前图库中没有可分析的壁纸")
            return
        }

        batchAnalysisTask?.cancel()
        enqueueAnalysis(for: validTargets, isFullLibraryReanalyze: true)
        if !silentStartToast {
            showToast("已启动全库重新智能打标（\(activeRunningAIModelName)，共 \(validTargets.count) 张）")
        }
    }

    public func cancelBatchAnalysis() {
        batchAnalysisTask?.cancel()
        batchAnalysisTask = nil
        showToast("已停止后台批量重打标任务")
    }

    // MARK: - 重复图片检测、画质择优与无损合并编排

    public struct DuplicateMergeOutcome: Equatable, Sendable {
        public let mergedGroupCount: Int
        public let removedCopyCount: Int
        public let reclaimedBytes: Int64
        public let inheritedTagCount: Int
    }

    /// 获取某组当前生效的保留主图 ID（优先尊重用户的手动改选，否则使用算法推荐主图）
    public func effectiveMasterId(for group: DuplicateGroup) -> UUID {
        if let customId = customMasterByGroupId[group.id],
           group.members.contains(where: { $0.wallpaperId == customId }) {
            return customId
        }
        return group.recommendedMasterId
    }

    /// 获取某组内除当前主图外被显式标记为「同样保留（合并时不淘汰）」的有效成员 ID 集合
    public func additionallyKeptIds(for group: DuplicateGroup) -> Set<UUID> {
        guard let rawSet = additionallyKeptByGroupId[group.id], !rawSet.isEmpty else {
            return []
        }
        let masterId = effectiveMasterId(for: group)
        let validMemberIds = Set(group.members.map(\.wallpaperId))
        return rawSet.intersection(validMemberIds).subtracting([masterId])
    }

    /// 判断组内某成员是否处于「额外保留（不参与淘汰）」状态
    public func isAdditionallyKept(_ wallpaperId: UUID, in group: DuplicateGroup) -> Bool {
        additionallyKeptIds(for: group).contains(wallpaperId)
    }

    /// 用户在重复组卡片上点击任意缩略图或右键菜单手动指定保留主图
    public func selectCustomMaster(_ wallpaperId: UUID, forGroup groupId: String) {
        focusedDuplicateWallpaperId = wallpaperId
        customMasterByGroupId[groupId] = wallpaperId
        if var extra = additionallyKeptByGroupId[groupId] {
            extra.remove(wallpaperId)
            if extra.isEmpty {
                additionallyKeptByGroupId.removeValue(forKey: groupId)
            } else {
                additionallyKeptByGroupId[groupId] = extra
            }
        }
    }

    /// 按视觉展示顺序提取重复图片合并页面（或指定手动合并组）中所有存活壁纸实体序列
    public func orderedDuplicatePreviewWallpapers(in groupOverride: DuplicateGroup? = nil) -> [WallpaperItem] {
        let groups: [DuplicateGroup]
        if let groupOverride {
            groups = [groupOverride]
        } else {
            guard !isScanningDuplicates, !duplicateGroups.isEmpty else { return [] }
            groups = duplicateGroups
        }
        let lookup = Dictionary(wallpapers.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var ordered: [WallpaperItem] = []
        var seen = Set<UUID>()
        for group in groups {
            for member in group.members {
                if let wp = lookup[member.wallpaperId], seen.insert(wp.id).inserted {
                    ordered.append(wp)
                }
            }
        }
        return ordered
    }

    /// 获取重复图片合并页面（或手动合并弹窗）当前生效的空格键预览壁纸（优先取用户聚焦项，默认回退至首组生效主图）
    public func activeDuplicatePreviewWallpaper(in groupOverride: DuplicateGroup? = nil) -> WallpaperItem? {
        let ordered = orderedDuplicatePreviewWallpapers(in: groupOverride)
        guard !ordered.isEmpty else { return nil }
        if let focusedId = focusedDuplicateWallpaperId,
           let matched = ordered.first(where: { $0.id == focusedId }) {
            return matched
        }
        let targetGroup = groupOverride ?? duplicateGroups.first
        if let targetGroup {
            let masterId = effectiveMasterId(for: targetGroup)
            if let masterWP = ordered.first(where: { $0.id == masterId }) {
                return masterWP
            }
        }
        return ordered.first
    }

    /// 按视觉网格行结构提取重复图片合并页面（或指定手动合并组）的二维行序列，供上下方向键跨行/跨组同列框选
    private func visualDuplicatePreviewRows(in groupOverride: DuplicateGroup? = nil) -> [[WallpaperItem]] {
        let groups: [DuplicateGroup]
        if let groupOverride {
            groups = [groupOverride]
        } else {
            guard !isScanningDuplicates, !duplicateGroups.isEmpty else { return [] }
            groups = duplicateGroups
        }
        let lookup = Dictionary(wallpapers.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let multiGroupWidth = measuredDuplicateGroupGridInnerWidth > 1 ? measuredDuplicateGroupGridInnerWidth : 860
        let multiCols = QuickLookPreviewCoordinator.adaptiveGridColumnCount(
            containerWidth: multiGroupWidth,
            minItemWidth: 256,
            spacing: 12
        )

        var rows: [[WallpaperItem]] = []
        var seen = Set<UUID>()
        for group in groups {
            var groupItems: [WallpaperItem] = []
            for member in group.members {
                if let wp = lookup[member.wallpaperId], seen.insert(wp.id).inserted {
                    groupItems.append(wp)
                }
            }
            guard !groupItems.isEmpty else { continue }
            let cols = group.members.count == 2 ? 2 : max(1, multiCols)
            var offset = 0
            while offset < groupItems.count {
                let end = min(offset + cols, groupItems.count)
                rows.append(Array(groupItems[offset..<end]))
                offset = end
            }
        }
        return rows
    }

    /// 在重复图片合并列表（或手动合并弹窗）中按二维方向移动预览焦点（←/→ 前后相邻切换，↑/↓ 在组内多行或上下相邻重复组同列之间框选）
    @discardableResult
    public func navigateDuplicatePreviewFocus(
        direction: QuickLookPreviewCoordinator.ArrowNavigationDirection,
        in groupOverride: DuplicateGroup? = nil
    ) -> WallpaperItem? {
        switch direction {
        case .left:
            return stepDuplicatePreviewFocus(by: -1, in: groupOverride)
        case .right:
            return stepDuplicatePreviewFocus(by: 1, in: groupOverride)
        case .up, .down:
            let rows = visualDuplicatePreviewRows(in: groupOverride)
            guard !rows.isEmpty else { return nil }
            let currentId = activeDuplicatePreviewWallpaper(in: groupOverride)?.id

            var foundRow = 0
            var foundCol = 0
            if let currentId {
                outer: for (rIdx, row) in rows.enumerated() {
                    if let cIdx = row.firstIndex(where: { $0.id == currentId }) {
                        foundRow = rIdx
                        foundCol = cIdx
                        break outer
                    }
                }
            }

            let targetRow = (direction == .up) ? (foundRow - 1) : (foundRow + 1)
            guard rows.indices.contains(targetRow), !rows[targetRow].isEmpty else {
                return nil
            }
            let targetCol = min(foundCol, rows[targetRow].count - 1)
            let target = rows[targetRow][targetCol]
            focusedDuplicateWallpaperId = target.id
            if groupOverride == nil {
                duplicateKeyboardScrollToken &+= 1
            }
            return target
        }
    }

    /// 在重复图片合并列表（或手动合并组）中按步长（-1 上一张 / +1 下一张）移动空格预览焦点（绝不篡改每组已选定的保留主图）
    @discardableResult
    public func stepDuplicatePreviewFocus(by step: Int, in groupOverride: DuplicateGroup? = nil) -> WallpaperItem? {
        guard step != 0 else { return nil }
        let ordered = orderedDuplicatePreviewWallpapers(in: groupOverride)
        guard !ordered.isEmpty else { return nil }

        let currentId = activeDuplicatePreviewWallpaper(in: groupOverride)?.id
        let currentIdx = currentId.flatMap { id in ordered.firstIndex(where: { $0.id == id }) } ?? 0
        let nextIdx = currentIdx + step
        guard ordered.indices.contains(nextIdx) else { return nil }

        let target = ordered[nextIdx]
        focusedDuplicateWallpaperId = target.id
        if groupOverride == nil {
            duplicateKeyboardScrollToken &+= 1
        }
        return target
    }

    /// 网页原图采集中心「采集与原图下载记录」中所有关联了有效本地壁纸的列表（按队列展示顺序去重）
    public var orderedCollectorResultWallpapers: [WallpaperItem] {
        guard !downloadTasks.isEmpty else { return [] }
        let lookup = Dictionary(wallpapers.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var list: [WallpaperItem] = []
        var seen = Set<UUID>()
        for task in downloadTasks {
            if let wpId = task.resultingWallpaperId,
               let wp = lookup[wpId],
               !wp.isGlobalBlocked,
               seen.insert(wp.id).inserted {
                list.append(wp)
            }
        }
        return list
    }

    /// 网页采集中心当前被用户显式点选用于空格预览的入库壁纸（未点选时为 nil，避免误触发）
    public var activeCollectorPreviewWallpaper: WallpaperItem? {
        guard let selectedId = selectedCollectorWallpaperId else { return nil }
        return orderedCollectorResultWallpapers.first(where: { $0.id == selectedId })
    }

    /// 在网页采集中心单列垂直记录列表中按二维方向键（↑/← 上一条、↓/→ 下一条）框选已入库壁纸并触发滚动跟随
    @discardableResult
    public func navigateCollectorPreviewSelection(
        direction: QuickLookPreviewCoordinator.ArrowNavigationDirection
    ) -> WallpaperItem? {
        guard let next = stepCollectorPreviewSelection(by: direction.linearStep) else {
            return nil
        }
        collectorKeyboardScrollToken &+= 1
        return next
    }

    /// 在网页采集中心已入库记录之间通过左右/上下方向键切换选中预览壁纸
    @discardableResult
    public func stepCollectorPreviewSelection(by step: Int) -> WallpaperItem? {
        guard step != 0, let current = activeCollectorPreviewWallpaper else { return nil }
        let list = orderedCollectorResultWallpapers
        guard let idx = list.firstIndex(where: { $0.id == current.id }) else { return nil }
        let targetIdx = idx + step
        guard list.indices.contains(targetIdx) else { return nil }
        let next = list[targetIdx]
        selectedCollectorWallpaperId = next.id
        return next
    }

    /// 切换组内某张副图的「同样保留（合并时不淘汰）」状态
    public func toggleAdditionallyKept(_ wallpaperId: UUID, forGroup group: DuplicateGroup) {
        let masterId = effectiveMasterId(for: group)
        guard wallpaperId != masterId,
              group.members.contains(where: { $0.wallpaperId == wallpaperId }) else {
            return
        }
        var current = additionallyKeptIds(for: group)
        if current.contains(wallpaperId) {
            current.remove(wallpaperId)
        } else {
            current.insert(wallpaperId)
        }
        if current.isEmpty {
            additionallyKeptByGroupId.removeValue(forKey: group.id)
        } else {
            additionallyKeptByGroupId[group.id] = current
        }
    }

    public func toggleDuplicateGroupChecked(_ groupId: String) {
        if checkedDuplicateGroupIds.contains(groupId) {
            checkedDuplicateGroupIds.remove(groupId)
        } else {
            checkedDuplicateGroupIds.insert(groupId)
        }
    }

    public func setAllDuplicateGroupsChecked(_ checked: Bool, includeNearVariants: Bool = false) {
        if checked {
            let eligible = duplicateGroups.filter { includeNearVariants || $0.matchKind != .nearVariantOrCrop }
            checkedDuplicateGroupIds = Set(eligible.map(\.id))
        } else {
            checkedDuplicateGroupIds.removeAll()
        }
    }

    /// 当前所有已勾选重复组预计可清理的冗余副本张数与可释放总字节数
    public var checkedDuplicatesSummary: (groupCount: Int, victimCount: Int, reclaimableBytes: Int64) {
        var gCount = 0
        var vCount = 0
        var bytes: Int64 = 0
        for group in duplicateGroups where checkedDuplicateGroupIds.contains(group.id) {
            let masterId = effectiveMasterId(for: group)
            let extraKept = additionallyKeptIds(for: group)
            let groupVictims = group.effectiveVictimCount(masterId: masterId, additionallyKeptIds: extraKept)
            guard groupVictims > 0 else { continue }
            gCount += 1
            vCount += groupVictims
            bytes += group.estimatedReclaimableBytes(
                masterId: masterId,
                additionallyKeptIds: extraKept,
                disposalPolicy: duplicateDisposalPolicy
            )
        }
        return (gCount, vCount, bytes)
    }

    /// 零磁盘 IO 在内存中刷新所有重复组的存储位置偏好推荐主图
    private func recalculateDuplicateRecommendationsInMemory() {
        let snapMap = Dictionary(
            wallpapers.map { ($0.id, DuplicateCandidateSnapshot.from($0)) },
            uniquingKeysWith: { first, _ in first }
        )
        duplicateGroups = duplicateGroups.map {
            $0.recalculated(using: snapMap, storagePreference: duplicateStoragePreference)
        }
    }

    private func pruneDuplicateGroupsContainingDeletedIds(_ deletedIds: Set<UUID>) {
        guard !duplicateGroups.isEmpty else { return }
        var remainingGroups: [DuplicateGroup] = []
        for g in duplicateGroups {
            let keptMembers = g.members.filter { !deletedIds.contains($0.wallpaperId) }
            if keptMembers.count >= 2 {
                let newRec = keptMembers.first?.wallpaperId ?? g.recommendedMasterId
                remainingGroups.append(DuplicateGroup(
                    id: g.id,
                    matchKind: g.matchKind,
                    similarityPercent: g.similarityPercent,
                    members: keptMembers,
                    recommendedMasterId: newRec
                ))
                if let customMaster = customMasterByGroupId[g.id], deletedIds.contains(customMaster) {
                    customMasterByGroupId.removeValue(forKey: g.id)
                }
                if var extraKept = additionallyKeptByGroupId[g.id] {
                    extraKept.subtract(deletedIds)
                    if extraKept.isEmpty {
                        additionallyKeptByGroupId.removeValue(forKey: g.id)
                    } else {
                        additionallyKeptByGroupId[g.id] = extraKept
                    }
                }
            } else {
                checkedDuplicateGroupIds.remove(g.id)
                customMasterByGroupId.removeValue(forKey: g.id)
                additionallyKeptByGroupId.removeValue(forKey: g.id)
            }
        }
        duplicateGroups = remainingGroups
    }

    /// 启动异步全图库（或单图定向）重复壁纸扫描
    public func startDuplicateScan(
        focusWallpaperId: UUID? = nil,
        strictnessOverride: DuplicateScanStrictness? = nil
    ) {
        duplicateScanTask?.cancel()
        duplicateFocusWallpaperId = focusWallpaperId
        duplicateScanTask = Task { @MainActor [weak self] in
            guard let self = self else { return }
            _ = await self.performDuplicateScan(
                focusWallpaperId: focusWallpaperId,
                strictnessOverride: strictnessOverride
            )
        }
    }

    public func cancelDuplicateScan() {
        duplicateScanTask?.cancel()
        duplicateScanTask = nil
        isScanningDuplicates = false
    }

    /// 可直接 await 的完整重复检测方法（同时供后台 UI 任务与单元测试确定性验证）
    @discardableResult
    public func performDuplicateScan(
        focusWallpaperId: UUID? = nil,
        strictnessOverride: DuplicateScanStrictness? = nil
    ) async -> [DuplicateGroup] {
        let candidates = wallpapers
            .filter { !$0.isGlobalBlocked && isWallpaperVisibleInLocalLibrary($0) }
            .map { DuplicateCandidateSnapshot.from($0) }

        isScanningDuplicates = true
        duplicateFocusWallpaperId = focusWallpaperId
        duplicateScanProgress = (0, candidates.count)

        let activeStrictness = strictnessOverride ?? duplicateScanStrictness
        let storagePref = duplicateStoragePreference
        let ignoredSnapshot = ignoredDuplicatePairKeys

        var found = await DuplicateDetectionService.shared.scanDuplicates(
            candidates: candidates,
            strictness: activeStrictness,
            storagePreference: storagePref,
            ignoredPairKeys: ignoredSnapshot,
            focusWallpaperId: focusWallpaperId
        ) { [weak self] done, total in
            Task { @MainActor [weak self] in
                guard let self = self, self.isScanningDuplicates else { return }
                self.duplicateScanProgress = (done, total)
            }
        }

        // 若是用户针对某张特定图片右键点击「查找重复/相似项」，在默认档位未找到时自动放宽至「包含近似与差分」再深扫一次
        if focusWallpaperId != nil && found.isEmpty && strictnessOverride == nil && activeStrictness != .includeVariants {
            found = await DuplicateDetectionService.shared.scanDuplicates(
                candidates: candidates,
                strictness: .includeVariants,
                storagePreference: storagePref,
                ignoredPairKeys: ignoredSnapshot,
                focusWallpaperId: focusWallpaperId
            )
        }

        guard !Task.isCancelled else {
            isScanningDuplicates = false
            return []
        }

        duplicateGroups = found
        hasCompletedDuplicateScan = true
        isScanningDuplicates = false
        duplicateScanProgress = (candidates.count, candidates.count)

        // 保留既有手动改选过的主图与额外保留映射，并为新组按安全策略默认勾选高置信度重复项
        let validGroupIds = Set(found.map(\.id))
        customMasterByGroupId = customMasterByGroupId.filter { validGroupIds.contains($0.key) }
        additionallyKeptByGroupId = additionallyKeptByGroupId.filter { validGroupIds.contains($0.key) }
        checkedDuplicateGroupIds = Set(
            found.filter(\.matchKind.defaultCheckedForBatch).map(\.id)
        )
        return found
    }

    /// 从画廊卡片或详情检视面板一键定位并扫描指定壁纸的重复/相似项
    public func findDuplicatesForWallpaper(_ item: WallpaperItem) {
        selectedSection = .duplicateMerger
        startDuplicateScan(focusWallpaperId: item.id)
    }

    /// 从重复合并页一键跳转回壁纸画廊定位指定壁纸并展开右侧详情检视面板
    public func revealWallpaperInGallery(_ item: WallpaperItem) {
        if manualMergeSheetGroup != nil {
            manualMergeSheetGroup = nil
        }
        selectedSection = .allWallpapers
        if !galleryFilter.isEmpty && !filteredWallpapers.contains(where: { $0.id == item.id }) {
            galleryFilter = SmartFilterCriteria()
        }
        selectedWallpaperId = item.id
        isShowingInspector = true
        keyboardScrollTargetToken &+= 1
    }

    /// 当某张壁纸通过「搜原图」完成原位覆盖、撤回覆盖或元数据采纳/撤回后，即时刷新活跃重复组与手动合并弹窗内的画质编码评估
    internal func refreshDuplicateGroupsForUpdatedWallpaper(_ item: WallpaperItem) {
        let hasInAutoGroups = duplicateGroups.contains { group in
            group.members.contains { $0.wallpaperId == item.id }
        }
        let hasInManualSheet = manualMergeSheetGroup?.members.contains { $0.wallpaperId == item.id } ?? false
        guard hasInAutoGroups || hasInManualSheet else { return }

        let updatedEval = DuplicateDetectionService.evaluateMember(
            from: DuplicateCandidateSnapshot.from(item),
            storagePreference: duplicateStoragePreference
        )

        if hasInAutoGroups {
            duplicateGroups = duplicateGroups.map { group in
                group.members.contains(where: { $0.wallpaperId == item.id })
                    ? group.updatingMember(updatedEval)
                    : group
            }
        }
        if hasInManualSheet, let manual = manualMergeSheetGroup {
            manualMergeSheetGroup = manual.updatingMember(updatedEval)
        }
    }

    /// 退出单图定向过滤，恢复全图库重复组扫描视野
    public func clearDuplicateFocusFilter() {
        guard duplicateFocusWallpaperId != nil else { return }
        duplicateFocusWallpaperId = nil
        startDuplicateScan(focusWallpaperId: nil)
    }

    /// 将两张候选成员之间的稳定忽略键（UUID 对 / 文件指纹对 / 内容快速哈希对）写入白名单集合
    private static func insertIgnoredPairKeys(
        between evalA: DuplicateMemberEvaluation,
        and evalB: DuplicateMemberEvaluation,
        lookup: [UUID: WallpaperItem],
        into targetSet: inout Set<String>
    ) {
        guard evalA.wallpaperId != evalB.wallpaperId else { return }
        targetSet.insert(DuplicateDetectionService.makeNormalizedPairKey(
            evalA.wallpaperId.uuidString,
            evalB.wallpaperId.uuidString
        ))
        if let wpA = lookup[evalA.wallpaperId], let wpB = lookup[evalB.wallpaperId] {
            targetSet.insert(DuplicateDetectionService.makeNormalizedPairKey(wpA.fileHash, wpB.fileHash))
        }
        if let chA = evalA.contentFastHash, let chB = evalB.contentFastHash {
            targetSet.insert(DuplicateDetectionService.makeNormalizedPairKey(chA, chB))
        }
    }

    /// 将一组同时保留的成员（≥ 2 张）两两配对记入忽略白名单，防止后续扫描重复提示
    private static func insertAllPairwiseIgnoredKeys(
        among evals: [DuplicateMemberEvaluation],
        lookup: [UUID: WallpaperItem],
        into targetSet: inout Set<String>
    ) {
        guard evals.count >= 2 else { return }
        for a in 0..<evals.count {
            for b in (a + 1)..<evals.count {
                insertIgnoredPairKeys(between: evals[a], and: evals[b], lookup: lookup, into: &targetSet)
            }
        }
    }

    /// 将某组标记为「非重复 / 均保留（如画师表情差分套图）」，记入白名单后续扫描不再打扰
    public func ignoreDuplicateGroup(_ group: DuplicateGroup) {
        let lookup = Dictionary(wallpapers.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var updatedIgnored = ignoredDuplicatePairKeys
        Self.insertAllPairwiseIgnoredKeys(among: group.members, lookup: lookup, into: &updatedIgnored)
        ignoredDuplicatePairKeys = updatedIgnored
        duplicateGroups.removeAll { $0.id == group.id }
        checkedDuplicateGroupIds.remove(group.id)
        customMasterByGroupId.removeValue(forKey: group.id)
        additionallyKeptByGroupId.removeValue(forKey: group.id)
        if manualMergeSheetGroup?.id == group.id {
            manualMergeSheetGroup = nil
        }
        showToast("已将该组加入保留白名单，后续扫描不再提示")
    }

    /// 将组内某张特定图片移出当前重复组（单独保留不删除，并忽略其与本组其余图片的重复提示）
    public func excludeMemberFromDuplicateGroup(_ memberId: UUID, in group: DuplicateGroup) {
        guard let targetEval = group.members.first(where: { $0.wallpaperId == memberId }) else { return }
        let remainingMembers = group.members.filter { $0.wallpaperId != memberId }
        let lookup = Dictionary(wallpapers.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        var updatedIgnored = ignoredDuplicatePairKeys
        for other in remainingMembers {
            Self.insertIgnoredPairKeys(between: targetEval, and: other, lookup: lookup, into: &updatedIgnored)
        }
        if updatedIgnored != ignoredDuplicatePairKeys {
            ignoredDuplicatePairKeys = updatedIgnored
        }

        if remainingMembers.count >= 2 {
            let updatedGroup = DuplicateGroup(
                id: group.id,
                matchKind: group.matchKind,
                similarityPercent: group.similarityPercent,
                members: remainingMembers,
                recommendedMasterId: remainingMembers[0].wallpaperId
            )
            if let idx = duplicateGroups.firstIndex(where: { $0.id == group.id }) {
                duplicateGroups[idx] = updatedGroup
            }
            if manualMergeSheetGroup?.id == group.id {
                manualMergeSheetGroup = updatedGroup
            }
            if customMasterByGroupId[group.id] == memberId {
                customMasterByGroupId.removeValue(forKey: group.id)
            }
            if var extra = additionallyKeptByGroupId[group.id] {
                extra.remove(memberId)
                if extra.isEmpty {
                    additionallyKeptByGroupId.removeValue(forKey: group.id)
                } else {
                    additionallyKeptByGroupId[group.id] = extra
                }
            }
            showToast("已将该图片移出本组单独保留（本组剩余 \(remainingMembers.count) 张）")
        } else {
            duplicateGroups.removeAll { $0.id == group.id }
            checkedDuplicateGroupIds.remove(group.id)
            customMasterByGroupId.removeValue(forKey: group.id)
            additionallyKeptByGroupId.removeValue(forKey: group.id)
            if manualMergeSheetGroup?.id == group.id {
                manualMergeSheetGroup = nil
            }
            showToast("已将该组加入保留白名单，后续扫描不再提示")
        }
    }

    /// 仅针对重复组内的单张图片执行无损合并淘汰（将其标签/收藏/相册归入保留主图并移除此图；可选一键将组内其余全部图片保留并完成本组）
    @discardableResult
    public func eliminateSingleDuplicateMember(
        _ victimId: UUID,
        in group: DuplicateGroup,
        preferredMasterId: UUID? = nil,
        keepAllRemainingAndFinishGroup: Bool = false,
        silent: Bool = false
    ) -> DuplicateMergeOutcome? {
        guard let victimEval = group.members.first(where: { $0.wallpaperId == victimId }) else { return nil }
        let remainingMembers = group.members.filter { $0.wallpaperId != victimId }
        guard !remainingMembers.isEmpty else { return nil }

        let candidateMaster = preferredMasterId ?? effectiveMasterId(for: group)
        let extraKept = additionallyKeptIds(for: group)
        let receiverMasterId: UUID = {
            if candidateMaster != victimId,
               remainingMembers.contains(where: { $0.wallpaperId == candidateMaster }) {
                return candidateMaster
            }
            // 若用户直接右键淘汰当前主图，优先升格已标记为额外保留的最高分图，否则取剩余成员中画质评分第一者
            if let preferredKept = remainingMembers.first(where: { extraKept.contains($0.wallpaperId) }) {
                return preferredKept.wallpaperId
            }
            return remainingMembers[0].wallpaperId
        }()

        guard let receiverEval = remainingMembers.first(where: { $0.wallpaperId == receiverMasterId }) else {
            return nil
        }

        if candidateMaster == victimId && remainingMembers.count >= 2 && !keepAllRemainingAndFinishGroup {
            customMasterByGroupId[group.id] = receiverMasterId
        }

        let singlePairGroup = DuplicateGroup(
            id: "\(group.id)::single::\(victimId.uuidString)",
            matchKind: group.matchKind,
            similarityPercent: group.similarityPercent,
            members: [receiverEval, victimEval],
            recommendedMasterId: receiverMasterId
        )

        let outcome = executeLosslessMergeBatch(
            groupsWithDecisions: [(group: singlePairGroup, masterId: receiverMasterId, additionallyKeptIds: [])],
            removeCompletedGroupsFromList: false
        )
        guard outcome.removedCopyCount > 0 else { return nil }

        // 若要求一键保留其余所有成员（或原组仅 2 张已自然完成），将剩余 ≥2 张成员写入白名单并结束本组
        if keepAllRemainingAndFinishGroup || remainingMembers.count < 2 {
            if remainingMembers.count >= 2 {
                let lookup = Dictionary(wallpapers.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                var updatedIgnored = ignoredDuplicatePairKeys
                Self.insertAllPairwiseIgnoredKeys(among: remainingMembers, lookup: lookup, into: &updatedIgnored)
                if updatedIgnored != ignoredDuplicatePairKeys {
                    ignoredDuplicatePairKeys = updatedIgnored
                }
            }
            duplicateGroups.removeAll { $0.id == group.id }
            checkedDuplicateGroupIds.remove(group.id)
            customMasterByGroupId.removeValue(forKey: group.id)
            additionallyKeptByGroupId.removeValue(forKey: group.id)
            if manualMergeSheetGroup?.id == group.id {
                manualMergeSheetGroup = nil
            }
            if !silent {
                let sizeText = ByteCountFormatter.string(fromByteCount: outcome.reclaimedBytes, countStyle: .file)
                let sizeNote = outcome.reclaimedBytes > 0 ? "（释放 \(sizeText)）" : ""
                if remainingMembers.count >= 2 {
                    showToast("已无损淘汰 1 张冗余副本\(sizeNote)，其余 \(remainingMembers.count) 张已全部保留")
                } else {
                    showToast("已无损合并并淘汰冗余副本\(sizeNote)")
                }
            }
        } else {
            if !silent {
                let sizeText = ByteCountFormatter.string(fromByteCount: outcome.reclaimedBytes, countStyle: .file)
                let sizeNote = outcome.reclaimedBytes > 0 ? " · 释放 \(sizeText)" : ""
                showToast("已淘汰该副本并汇总标签至主图（本组剩余 \(remainingMembers.count) 张\(sizeNote)）")
            }
        }

        return outcome
    }

    /// 在重复合并界面直接删除单张壁纸（不将其标签/收藏属性合并至其他图片；支持显式指定强制移入废纸篓或仅隐藏外部引用，并支持一键撤回还原）
    public func trashSingleWallpaperFromDuplicateView(
        _ item: WallpaperItem,
        forceMoveToTrash: Bool? = nil
    ) {
        let shouldMoveExternalToTrash = forceMoveToTrash ?? (duplicateDisposalPolicy == .moveToTrash)
        if item.storageType == .external && shouldMoveExternalToTrash && forceMoveToTrash == true {
            // 用户在右键菜单明确要求将外部原文件删除移至废纸篓：直接走统一删除管线（失败时安全中止并提示原因）
            _ = deleteWallpaper(item, moveFileToTrash: true)
            return
        }

        preserveMetadataBeforeRemoval([item])
        let deletedId = item.id
        let deletedHash = item.fileHash
        let primaryHex = item.primaryHex
        let rawDisplayTitle = item.displayTitle
        let origFileURL = item.fileURL
        let affectedFolderId = item.sourceFolderId
        let stdPath = origFileURL.standardizedFileURL.path
        var reclaimedBytes: Int64 = 0
        var resolvedTrashedURL: URL? = nil
        var wasExternalIgnoredOnly = false
        var updatedIgnoredExternal = mergedIgnoredExternalRecords

        switch item.storageType {
        case .managed:
            if FileManager.default.fileExists(atPath: origFileURL.path) {
                if let trashedURL = try? StorageService.shared.moveItemToTrash(origFileURL) {
                    lastTrashedItemURLs = [trashedURL]
                    resolvedTrashedURL = trashedURL
                    reclaimedBytes = max(0, item.fileSizeBytes)
                } else if (try? FileManager.default.removeItem(at: origFileURL)) != nil {
                    reclaimedBytes = max(0, item.fileSizeBytes)
                }
            }
        case .external:
            if shouldMoveExternalToTrash &&
               FileManager.default.fileExists(atPath: origFileURL.path) {
                if let trashedURL = try? StorageService.shared.moveItemToTrash(origFileURL) {
                    lastTrashedItemURLs = [trashedURL]
                    resolvedTrashedURL = trashedURL
                    reclaimedBytes = max(0, item.fileSizeBytes)
                } else {
                    updatedIgnoredExternal.insert(stdPath)
                    updatedIgnoredExternal.insert(deletedHash)
                    wasExternalIgnoredOnly = true
                }
            } else {
                updatedIgnoredExternal.insert(stdPath)
                updatedIgnoredExternal.insert(deletedHash)
                wasExternalIgnoredOnly = true
            }
        }

        if updatedIgnoredExternal != mergedIgnoredExternalRecords {
            mergedIgnoredExternalRecords = updatedIgnoredExternal
        }

        let affectedDupGroups = duplicateGroups.filter { grp in
            grp.members.contains(where: { $0.wallpaperId == deletedId })
        }
        let entrySnapshot = DeletedWallpaperEntrySnapshot.capture(
            from: item,
            trashedFileURL: resolvedTrashedURL,
            wasExternalIgnoredOnly: wasExternalIgnoredOnly,
            albums: albums,
            rules: rules
        )
        let movedToTrashEffective = !wasExternalIgnoredOnly && (item.storageType == .managed || resolvedTrashedURL != nil)
        let undoBatch = WallpaperDeletionUndoBatch(
            entries: [entrySnapshot],
            moveFilesToTrash: movedToTrashEffective,
            previousSelectedWallpaperId: selectedWallpaperId,
            previousSelectedSection: selectedSection,
            affectedDuplicateGroups: affectedDupGroups,
            previousManualMergeSheetGroup: manualMergeSheetGroup
        )
        pushWallpaperDeletionUndoBatch(undoBatch)

        deletingWallpaperModes.removeValue(forKey: deletedId)
        cleanupReferencesForDeletedWallpapers([deletedId])
        modelContext.delete(item)
        galleryLayoutAnimationRevision &+= 1
        saveStore()
        refreshAffectedWatchedFoldersAfterDeletion(affectedFolderIds: affectedFolderId.map { [$0] } ?? [])
        QuickLookPreviewCoordinator.shared.syncWithCoordinatorState()

        Task {
            await OriginalImageSearcher.shared.invalidateCache(forKey: deletedHash)
            await DuplicateDetectionService.shared.invalidateCachedSignature(for: deletedHash)
        }

        let shortTitle = Self.conciseToastTitle(for: rawDisplayTitle)
        let batchId = undoBatch.id
        let previewVisual = ToastLeadingVisual.wallpaperPreview(
            fileURL: resolvedTrashedURL ?? origFileURL,
            fileHash: deletedHash,
            primaryHex: primaryHex,
            badgeSymbol: movedToTrashEffective ? "trash.fill" : "minus.circle.fill",
            badgeTintHex: movedToTrashEffective ? "#EF4444" : "#6366F1",
            extraCount: 0
        )
        let undoAction = ToastAction(title: "撤回") { [weak self] in
            self?.undoWallpaperDeletion(batchId: batchId)
        }

        if reclaimedBytes > 0 {
            let sizeText = ByteCountFormatter.string(fromByteCount: reclaimedBytes, countStyle: .file)
            showToast(
                "已将《\(shortTitle)》移至废纸篓 · \(sizeText)",
                leadingVisual: previewVisual,
                action: undoAction
            )
        } else {
            showToast(
                "已从图库移除《\(shortTitle)》引用",
                leadingVisual: previewVisual,
                action: undoAction
            )
        }
    }

    /// 清空用户忽略过的重复对比白名单并重新扫描
    public func resetIgnoredDuplicatePairs() {
        let count = ignoredDuplicatePairKeys.count
        guard count > 0 else { return }
        ignoredDuplicatePairKeys = []
        showToast("已重置保留白名单，正在重新扫描...")
        startDuplicateScan(focusWallpaperId: duplicateFocusWallpaperId)
    }

    /// 清空外部目录已移除/已合并保留原文件的忽略记录（允许重新同步扫入此前隐藏的外部图片）
    public func resetMergedIgnoredExternalRecords(resyncNow: Bool = false) {
        guard !mergedIgnoredExternalRecords.isEmpty else { return }
        mergedIgnoredExternalRecords = []
        if resyncNow && watchedFolders.contains(where: \.isEnabled) {
            syncAllWatchedFolders(silent: false)
        } else {
            showToast("已清空外部目录已隐藏引用记录，可点击同步重新索引")
        }
    }

    /// 执行单组重复壁纸的无损合并（保留主图及额外标记保留的图片 + 全量融合待淘汰副本的收藏/多源标签/原站溯源/相册/规则 + 安全处置淘汰副本）
    @discardableResult
    public func mergeDuplicateGroup(
        _ group: DuplicateGroup,
        masterId explicitMasterId: UUID? = nil,
        additionallyKeptIds explicitKeptIds: Set<UUID>? = nil,
        silent: Bool = false
    ) -> DuplicateMergeOutcome? {
        let chosenMasterId = explicitMasterId ?? effectiveMasterId(for: group)
        let validMemberIds = Set(group.members.map(\.wallpaperId))
        let chosenKeptIds = (explicitKeptIds ?? additionallyKeptIds(for: group))
            .intersection(validMemberIds)
            .subtracting([chosenMasterId])

        if group.effectiveVictimCount(masterId: chosenMasterId, additionallyKeptIds: chosenKeptIds) == 0 {
            ignoreDuplicateGroup(group)
            return nil
        }

        let outcome = executeLosslessMergeBatch(
            groupsWithDecisions: [(group: group, masterId: chosenMasterId, additionallyKeptIds: chosenKeptIds)]
        )
        guard outcome.mergedGroupCount > 0 else { return nil }
        if !silent {
            let keptTotal = 1 + chosenKeptIds.count
            let sizeText = ByteCountFormatter.string(fromByteCount: outcome.reclaimedBytes, countStyle: .file)
            if keptTotal >= 2 {
                let reclaimSuffix = outcome.reclaimedBytes > 0 ? " · 释放 \(sizeText)" : ""
                showToast("已保留 \(keptTotal) 张壁纸并无损清理 \(outcome.removedCopyCount) 张冗余副本\(reclaimSuffix)")
            } else if outcome.reclaimedBytes > 0 {
                showToast("已无损合并保留最优画质（清理 \(outcome.removedCopyCount) 张副本 · 释放 \(sizeText)）")
            } else {
                showToast("已无损合并图库记录（聚合标签与收藏，清理 \(outcome.removedCopyCount) 条冗余项）")
            }
        }
        return outcome
    }

    /// 一键批量无损合并当前所有已勾选的重复组（单次事务批量落盘，尊重各组内主图与额外保留标记，零主线程卡顿）
    @discardableResult
    public func mergeCheckedDuplicateGroups() -> DuplicateMergeOutcome {
        var targets: [(group: DuplicateGroup, masterId: UUID, additionallyKeptIds: Set<UUID>)] = []
        var allKeptGroups: [DuplicateGroup] = []

        for group in duplicateGroups where checkedDuplicateGroupIds.contains(group.id) {
            let masterId = effectiveMasterId(for: group)
            let extraKept = additionallyKeptIds(for: group)
            if group.effectiveVictimCount(masterId: masterId, additionallyKeptIds: extraKept) > 0 {
                targets.append((group: group, masterId: masterId, additionallyKeptIds: extraKept))
            } else {
                allKeptGroups.append(group)
            }
        }

        for keptOnlyGroup in allKeptGroups {
            ignoreDuplicateGroup(keptOnlyGroup)
        }

        let outcome = executeLosslessMergeBatch(groupsWithDecisions: targets)
        if outcome.mergedGroupCount > 0 {
            let sizeText = ByteCountFormatter.string(fromByteCount: outcome.reclaimedBytes, countStyle: .file)
            if outcome.reclaimedBytes > 0 {
                showToast("已批量合并 \(outcome.mergedGroupCount) 组重复壁纸（清理 \(outcome.removedCopyCount) 张副本 · 释放 \(sizeText)）")
            } else {
                showToast("已批量合并 \(outcome.mergedGroupCount) 组重复壁纸（清理 \(outcome.removedCopyCount) 条冗余引用）")
            }
        }
        return outcome
    }

    private func executeLosslessMergeBatch(
        groupsWithDecisions: [(group: DuplicateGroup, masterId: UUID, additionallyKeptIds: Set<UUID>)],
        removeCompletedGroupsFromList: Bool = true
    ) -> DuplicateMergeOutcome {
        guard !groupsWithDecisions.isEmpty else {
            return DuplicateMergeOutcome(mergedGroupCount: 0, removedCopyCount: 0, reclaimedBytes: 0, inheritedTagCount: 0)
        }

        let lookup = Dictionary(wallpapers.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var mergedGroups = 0
        var totalRemovedCopies = 0
        var totalReclaimedBytes: Int64 = 0
        var totalInheritedTags = 0
        var allVictimIds = Set<UUID>()
        var replacementByVictimId: [UUID: WallpaperItem] = [:]
        var invalidatedHashes: [String] = []
        var updatedIgnoredExternal = mergedIgnoredExternalRecords
        var updatedIgnoredPairs = ignoredDuplicatePairKeys
        var affectedFolderIds = Set<UUID>()
        var desktopRefreshMasters: [String: WallpaperItem] = [:]
        var updatedMastersForMemory: [WallpaperItem] = []

        for (group, masterId, keptIds) in groupsWithDecisions {
            guard let master = lookup[masterId], !allVictimIds.contains(masterId) else { continue }
            let victims = group.members
                .map(\.wallpaperId)
                .filter { $0 != masterId && !keptIds.contains($0) && !allVictimIds.contains($0) }
                .compactMap { lookup[$0] }

            guard !victims.isEmpty else { continue }
            mergedGroups += 1
            updatedMastersForMemory.append(master)

            // 若该组同时保留了 ≥ 2 张壁纸（主图 + 额外保留的差分图），自动将保留成员两两写入白名单防重扫打扰
            let keptEvaluations = group.members.filter {
                ($0.wallpaperId == masterId || keptIds.contains($0.wallpaperId)) && !allVictimIds.contains($0.wallpaperId)
            }
            if keptEvaluations.count >= 2 {
                Self.insertAllPairwiseIgnoredKeys(among: keptEvaluations, lookup: lookup, into: &updatedIgnoredPairs)
            }

            // 1. 收藏状态与最近使用时间无损继承
            if victims.contains(where: \.isFavorite) {
                master.isFavorite = true
            }
            let latestUsed = ([master.lastUsedAt] + victims.map(\.lastUsedAt)).compactMap { $0 }.max()
            if let latestUsed {
                master.lastUsedAt = latestUsed
            }

            // 2. 原站溯源元数据互补回填（画师、原始标题、平台作品 ID 与网页链接）
            for victim in victims {
                if (master.originalTitle == nil || master.originalTitle?.isEmpty == true),
                   let vOrigTitle = victim.originalTitle, !vOrigTitle.isEmpty {
                    master.originalTitle = vOrigTitle
                }
                if (master.authorName == nil || master.authorName?.isEmpty == true),
                   let vAuthor = victim.authorName, !vAuthor.isEmpty {
                    master.authorName = vAuthor
                }
                if (master.authorId == nil || master.authorId?.isEmpty == true),
                   let vAuthorId = victim.authorId, !vAuthorId.isEmpty {
                    master.authorId = vAuthorId
                }
                if (master.artworkId == nil || master.artworkId?.isEmpty == true),
                   let vArtId = victim.artworkId, !vArtId.isEmpty {
                    master.artworkId = vArtId
                    if master.sourcePlatform == .local && victim.sourcePlatform != .local {
                        master.sourcePlatform = victim.sourcePlatform
                    }
                    if victim.isMetadataFetched {
                        master.isMetadataFetched = true
                    }
                }
                if (master.sourcePageUrl == nil || master.sourcePageUrl?.isEmpty == true),
                   let vPage = victim.sourcePageUrl, !vPage.isEmpty {
                    master.sourcePageUrl = vPage
                }
                if (master.originalImageUrl == nil || master.originalImageUrl?.isEmpty == true),
                   let vImg = victim.originalImageUrl, !vImg.isEmpty {
                    master.originalImageUrl = vImg
                }
                if master.styleCategory == .other && victim.styleCategory != .other {
                    master.styleCategory = victim.styleCategory
                }
                if !master.isFocalPointLockedByUser && victim.isFocalPointLockedByUser,
                   let vfx = victim.focalPointX, let vfy = victim.focalPointY {
                    master.setManualFocalPoint(x: vfx, y: vfy)
                } else if !master.hasEvaluatedFocalPoint && victim.hasEvaluatedFocalPoint,
                          let vfx = victim.focalPointX, let vfy = victim.focalPointY {
                    master.applyDetectedFocalPointIfUnlocked(x: vfx, y: vfy)
                }
            }

            // 3. 多源标签分层合并去重（保留手动、文件夹、角色、作品 IP、原站与视觉标签的优先级次序）
            let beforeTagCount = master.tags.count
            let allGroupItems = [master] + victims
            let manualTags = allGroupItems.flatMap { $0.tags.filter { $0.source == .manual } }
            let folderTags = allGroupItems.flatMap { $0.tags.filter { $0.source == .folder } }
            let charTags = allGroupItems.flatMap { $0.tags.filter { $0.source == .character } }
            let copTags = allGroupItems.flatMap { $0.tags.filter { $0.source == .copyright } }
            let webTags = allGroupItems.flatMap { $0.tags.filter { $0.source == .web } }
            let visionTags = allGroupItems.flatMap { $0.tags.filter { $0.source == .vision } }
            master.tags = manualTags + folderTags + charTags + copTags + webTags + visionTags
            totalInheritedTags += max(0, master.tags.count - beforeTagCount)

            let groupVictimIds = Set(victims.map(\.id))

            // 4. 固定相册原地替换并保序去重
            for album in albums where album.wallpaperIds.contains(where: { groupVictimIds.contains($0) }) {
                var deduped: [UUID] = []
                var seen = Set<UUID>()
                for rawId in album.wallpaperIds {
                    let mappedId = groupVictimIds.contains(rawId) ? master.id : rawId
                    if !seen.contains(mappedId) {
                        seen.insert(mappedId)
                        deduped.append(mappedId)
                    }
                }
                album.wallpaperIds = deduped
            }

            // 5. 自动化调度规则引用平滑重定向
            for rule in rules {
                if let targetWpId = rule.targetWallpaperId, groupVictimIds.contains(targetWpId) {
                    rule.targetWallpaperId = master.id
                }
                if rule.excludedWallpaperIds.contains(where: { groupVictimIds.contains($0) }) {
                    rule.excludedWallpaperIds.removeAll { groupVictimIds.contains($0) }
                }
            }

            // 6. 当前桌面壁纸与当前选中项无缝切换至高画质主图
            for (screenId, activeWpId) in activeScreenWallpapers where groupVictimIds.contains(activeWpId) {
                activeScreenWallpapers[screenId] = master.id
                desktopRefreshMasters[screenId] = master
            }
            if let curSel = selectedWallpaperId, groupVictimIds.contains(curSel) {
                selectedWallpaperId = master.id
            }

            // 7. 物理文件处置与外部目录 FSEvents 防复活保护
            let masterStdPath = master.fileURL.standardizedFileURL.path
            for victim in victims {
                allVictimIds.insert(victim.id)
                replacementByVictimId[victim.id] = master
                totalRemovedCopies += 1
                invalidatedHashes.append(victim.fileHash)
                if let fId = victim.sourceFolderId {
                    affectedFolderIds.insert(fId)
                }

                let victimStdPath = victim.fileURL.standardizedFileURL.path
                if victimStdPath != masterStdPath {
                    switch victim.storageType {
                    case .managed:
                        if FileManager.default.fileExists(atPath: victim.fileURL.path) {
                            if (try? StorageService.shared.moveItemToTrash(victim.fileURL)) != nil {
                                totalReclaimedBytes += max(0, victim.fileSizeBytes)
                            } else if (try? FileManager.default.removeItem(at: victim.fileURL)) != nil {
                                totalReclaimedBytes += max(0, victim.fileSizeBytes)
                            }
                        }
                    case .external:
                        if duplicateDisposalPolicy == .moveToTrash &&
                           FileManager.default.fileExists(atPath: victim.fileURL.path) {
                            if (try? StorageService.shared.moveItemToTrash(victim.fileURL)) != nil {
                                totalReclaimedBytes += max(0, victim.fileSizeBytes)
                            } else {
                                // 只读目录无写入废纸篓权限时自动降级写入忽略表，杜绝重复扫入
                                updatedIgnoredExternal.insert(victimStdPath)
                                updatedIgnoredExternal.insert(victim.fileHash)
                            }
                        } else {
                            updatedIgnoredExternal.insert(victimStdPath)
                            updatedIgnoredExternal.insert(victim.fileHash)
                        }
                    }
                }
                modelContext.delete(victim)
            }

            if removeCompletedGroupsFromList {
                duplicateGroups.removeAll { $0.id == group.id }
                checkedDuplicateGroupIds.remove(group.id)
                customMasterByGroupId.removeValue(forKey: group.id)
                additionallyKeptByGroupId.removeValue(forKey: group.id)
                if manualMergeSheetGroup?.id == group.id {
                    manualMergeSheetGroup = nil
                }
            }
        }

        if updatedIgnoredPairs != ignoredDuplicatePairKeys {
            ignoredDuplicatePairKeys = updatedIgnoredPairs
        }
        if updatedIgnoredExternal != mergedIgnoredExternalRecords {
            mergedIgnoredExternalRecords = updatedIgnoredExternal
        }

        cleanupReferencesForDeletedWallpapers(
            allVictimIds,
            replacementByVictimId: replacementByVictimId
        )
        if multiSelectedWallpaperIds.count <= 1 {
            multiSelectedWallpaperIds.removeAll()
        }

        // 单次批量提交 SwiftData 并刷新外部监听目录计数
        saveStore()
        if !updatedMastersForMemory.isEmpty {
            memorizeWallpapersMetadata(updatedMastersForMemory)
        }
        QuickLookPreviewCoordinator.shared.syncWithCoordinatorState()
        if !affectedFolderIds.isEmpty {
            for folder in watchedFolders where affectedFolderIds.contains(folder.id) {
                folder.indexedCount = wallpapers.filter { $0.sourceFolderId == folder.id }.count
            }
            try? modelContext.save()
        }

        // 若当前桌面曾显示被淘汰的低清副本，热刷新渲染为保留的高清主图
        if !isInMemoryOnly && !desktopRefreshMasters.isEmpty {
            let preferDark = (environment.appearance == .dark)
            for (screenId, masterItem) in desktopRefreshMasters {
                if let scInfo = environment.screens.first(where: { $0.id == screenId }),
                   let nsScreen = WallpaperApplier.shared.findNSScreen(matching: scInfo) {
                    let scale = activeScreenScalingModes[screenId] ?? activeRule?.scalingMode ?? fallbackScalingMode
                    _ = WallpaperApplier.shared.applyWallpaper(
                        fileURL: masterItem.fileURL,
                        primaryHex: masterItem.primaryHex,
                        scalingMode: scale,
                        preferDarkBackdrop: preferDark,
                        to: nsScreen
                    )
                }
            }
        }

        if !invalidatedHashes.isEmpty {
            Task {
                for h in invalidatedHashes {
                    await ThumbnailCache.shared.invalidateCache(for: h)
                    await OriginalImageSearcher.shared.invalidateCache(forKey: h)
                    await DuplicateDetectionService.shared.invalidateCachedSignature(for: h)
                }
            }
        }

        return DuplicateMergeOutcome(
            mergedGroupCount: mergedGroups,
            removedCopyCount: totalRemovedCopies,
            reclaimedBytes: totalReclaimedBytes,
            inheritedTagCount: totalInheritedTags
        )
    }

    // MARK: - 画廊手动多选对比合并交互

    /// 在画廊中通过 ⌘+单击 或右键菜单切换壁纸的多选待合并状态
    public func toggleMultiSelectWallpaper(_ item: WallpaperItem) {
        if multiSelectedWallpaperIds.contains(item.id) {
            multiSelectedWallpaperIds.remove(item.id)
            if selectedWallpaperId == item.id {
                selectedWallpaperId = multiSelectedWallpaperIds.first
            }
        } else {
            // 贴合 Finder 直觉：若当前尚未开启多选但已单选了另一张图 A，按 ⌘ 点击图 B 时自动把 {A, B} 一并纳入多选篮
            if multiSelectedWallpaperIds.isEmpty,
               let prevSelectedId = selectedWallpaperId,
               prevSelectedId != item.id,
               filteredWallpapers.contains(where: { $0.id == prevSelectedId }) {
                multiSelectedWallpaperIds.insert(prevSelectedId)
            }
            multiSelectedWallpaperIds.insert(item.id)
            selectedWallpaperId = item.id
        }
    }

    public func clearMultiSelection() {
        guard !multiSelectedWallpaperIds.isEmpty else { return }
        multiSelectedWallpaperIds.removeAll()
    }

    /// 打开手动多选壁纸的画质对比与无损合并确认面板
    public func presentManualMergeForMultiSelection() {
        let selectedItems = wallpapers.filter { multiSelectedWallpaperIds.contains($0.id) && !$0.isGlobalBlocked }
        presentManualMerge(for: selectedItems)
    }

    public func presentManualMerge(for items: [WallpaperItem]) {
        guard items.count >= 2 else {
            showToast("请至少选择 2 张壁纸以进行对比合并（可按住 ⌘ 点击多张卡片）")
            return
        }
        let snapshots = items.map { DuplicateCandidateSnapshot.from($0) }
        guard let group = DuplicateDetectionService.buildManualMergeGroup(
            from: snapshots,
            storagePreference: duplicateStoragePreference
        ) else { return }
        manualMergeSheetGroup = group
    }

    // MARK: - 全局丝滑轻提示 Toast（分级停留 + 可选内联撤回/操作按钮 + 单击收起）

    public func dismissToast() {
        toastDismissTask?.cancel()
        toastDismissTask = nil
        isToastHovered = false
        withAnimation(.easeOut(duration: 0.16)) {
            toastMessage = nil
            toastAction = nil
            toastLeadingVisual = .sparkle
        }
    }

    public func triggerToastAction() {
        let pending = toastAction
        dismissToast()
        pending?.handler()
    }

    /// 鼠标移入或移出全局轻提示浮窗时动态暂停/恢复自动消失倒计时（防止用户移动光标准备点击「撤回」时浮窗突然消失）
    public func setToastHovered(_ hovering: Bool) {
        guard isToastHovered != hovering else { return }
        isToastHovered = hovering
        if hovering {
            toastDismissTask?.cancel()
            toastDismissTask = nil
        } else if toastMessage != nil {
            let graceSeconds: TimeInterval = (toastAction != nil) ? 2.60 : 1.05
            scheduleToastAutoDismiss(after: graceSeconds)
        }
    }

    private func scheduleToastAutoDismiss(after seconds: TimeInterval) {
        toastDismissTask?.cancel()
        let sleepNs = UInt64(max(0.4, seconds) * 1_000_000_000)
        toastDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: sleepNs)
            guard !Task.isCancelled, let self = self else { return }
            if self.isToastHovered { return }
            withAnimation(.easeOut(duration: 0.20)) {
                self.toastMessage = nil
                self.toastAction = nil
                self.toastLeadingVisual = .sparkle
            }
        }
    }

    public func showToast(
        _ message: String,
        duration: TimeInterval? = nil,
        leadingVisual: ToastLeadingVisual = .sparkle,
        action: ToastAction? = nil
    ) {
        toastDismissTask?.cancel()
        withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
            toastMessage = message
            toastLeadingVisual = leadingVisual
            toastAction = action
        }
        let resolvedSeconds: TimeInterval = {
            if let duration { return max(0.4, duration) }
            if action != nil { return 6.00 }
            let isWarningOrError = message.contains("失败")
                || message.contains("错误")
                || message.contains("无法")
                || message.contains("不可用")
                || message.contains("不存在")
            return isWarningOrError ? 2.30 : 1.45
        }()
        if !isToastHovered {
            scheduleToastAutoDismiss(after: resolvedSeconds)
        }
    }

    // MARK: - 本地图库 R-18 隐私保护、关窗自锁、Touch ID 验证与手动纠偏

    /// 当前未屏蔽图库中已识别为严格 R-18 的壁纸总数
    public var localR18WallpaperCount: Int {
        wallpapers.filter { !$0.isGlobalBlocked && $0.isR18 }.count
    }

    /// 当前未屏蔽图库中尚未执行过 R-18 内容分级评估的存量壁纸数
    public var unevaluatedContentRatingCount: Int {
        wallpapers.filter { !$0.isGlobalBlocked && !$0.hasEvaluatedContentRating }.count
    }

    /// 启动时基于既有标签与子目录命名毫秒级同步标记显式 R-18 存量壁纸
    public func upgradeExistingLibraryContentRatings() {
        var mutatedItems: [WallpaperItem] = []
        for wp in wallpapers where !wp.isContentRatingLockedByUser && !wp.isR18 {
            if ImageAnalyzer.containsExplicitR18TagOrFolderSignal(
                tags: wp.tags.map(\.name),
                filePath: wp.filePath
            ) {
                if wp.applyDetectedContentRatingIfUnlocked(.r18) {
                    mutatedItems.append(wp)
                }
            }
        }
        if !mutatedItems.isEmpty {
            bumpLibraryContentRevision()
            saveStore()
            memorizeWallpapersMetadata(mutatedItems)
            sanitizeSelectionAndDesktopForHiddenR18()
        }
    }

    /// 监听主管理窗口关闭事件：当所有普通管理窗口关闭退回菜单栏后台时自动恢复隐藏本地 R-18 壁纸（防忘关）
    private func setupPrivacyWindowLifecycleObserver() {
        privacyWindowCloseObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) {
                Task { @MainActor [weak self] in
                    guard let self = self else { return }
                    let hasVisibleMainWin = NSApp?.windows.contains { win in
                        win.isVisible && win.canBecomeMain && win.level == .normal
                    } ?? false
                    if !hasVisibleMainWin {
                        self.autoLockLocalR18OnMainWindowClosed()
                    }
                }
            }
        }
    }

    /// 当主管理窗口关闭退回菜单栏后台时自动重置会话级 R-18 显示状态、清理未持久化的不喜欢模糊卡片并执行桌面避险检查
    public func autoLockLocalR18OnMainWindowClosed() {
        purgeSoftDislikedDiscoverCandidatesOnLeave()
        if showLocalR18InGallery {
            setShowLocalR18InGallery(false, silentToast: true)
        } else if !allowLocalR18InRotation {
            evictDisallowedR18FromActiveDesktopIfNeeded(silentToast: true)
        }
    }

    /// 直接设置本地图库是否临时显示 R-18 壁纸（内部状态切换与清理）
    public func setShowLocalR18InGallery(_ enabled: Bool, silentToast: Bool = false) {
        guard showLocalR18InGallery != enabled else { return }
        withAnimation(AuraWallAnimation.galleryFilter) {
            showLocalR18InGallery = enabled
            if !enabled && galleryFilter.onlyR18 {
                galleryFilter.onlyR18 = false
            }
        }
        if !enabled {
            sanitizeSelectionAndDesktopForHiddenR18()
            QuickLookPreviewCoordinator.shared.syncWithCoordinatorState()
            if !silentToast {
                showToast("已恢复隐藏本地 R-18 壁纸")
            }
        } else if !silentToast {
            showToast("已临时显示本地 R-18 壁纸（关闭主窗口或退出后自动恢复隐藏）")
        }
    }

    /// 直接设置是否允许本地 R-18 壁纸参与桌面自动轮播
    public func setAllowLocalR18InRotation(_ enabled: Bool, silentToast: Bool = false) {
        guard allowLocalR18InRotation != enabled else { return }
        allowLocalR18InRotation = enabled
        syncServerStatusSnapshot()
        if !enabled {
            evictDisallowedR18FromActiveDesktopIfNeeded(silentToast: silentToast)
            if !silentToast {
                showToast("已禁止 R-18 壁纸进入桌面轮播")
            }
        } else if !silentToast {
            showToast("已允许 R-18 壁纸参与桌面自动轮播")
        }
    }

    /// 直接设置是否开启 Touch ID / 系统密码隐私锁（供测试与鉴权通过后落库）
    public func setRequireAuthForLocalR18(_ enabled: Bool, silentToast: Bool = false) {
        guard requireAuthForLocalR18 != enabled else { return }
        requireAuthForLocalR18 = enabled
        if !silentToast {
            showToast(enabled ? "已开启 Touch ID / 系统密码分级解锁保护" : "已关闭分级解锁密码验证")
        }
    }

    /// 请求切换「在本地图库中临时显示 R-18 壁纸」（开启时若已启用 Touch ID 锁则先执行系统鉴权）
    public func requestSetShowLocalR18InGallery(_ enabled: Bool) {
        if !enabled {
            setShowLocalR18InGallery(false)
            return
        }
        guard requireAuthForLocalR18 else {
            setShowLocalR18InGallery(true)
            return
        }
        Task { @MainActor [weak self] in
            guard let self = self else { return }
            let passed = await self.authenticateOwnerForR18Privacy(reason: "验证身份以在本地图库中临时显示 R-18 壁纸")
            if passed {
                self.setShowLocalR18InGallery(true)
            } else {
                self.showToast("身份验证未通过，保持隐藏本地 R-18 壁纸")
            }
        }
    }

    /// 请求切换「允许 R-18 壁纸参与桌面自动轮播」（开启时若已启用 Touch ID 锁则先执行系统鉴权）
    public func requestSetAllowLocalR18InRotation(_ enabled: Bool) {
        if !enabled {
            setAllowLocalR18InRotation(false)
            return
        }
        guard requireAuthForLocalR18 else {
            setAllowLocalR18InRotation(true)
            return
        }
        Task { @MainActor [weak self] in
            guard let self = self else { return }
            let passed = await self.authenticateOwnerForR18Privacy(reason: "验证身份以允许 R-18 壁纸参与桌面自动轮播")
            if passed {
                self.setAllowLocalR18InRotation(true)
            } else {
                self.showToast("身份验证未通过，保持禁止 R-18 桌面轮播")
            }
        }
    }

    /// 请求切换「需要 Touch ID / 系统密码验证」（关闭该保护锁时必须先通过一次系统鉴权，防止旁人直接关锁）
    public func requestSetRequireAuthForLocalR18(_ enabled: Bool) {
        if enabled {
            if biometricAuthenticator == nil {
                let context = LAContext()
                var authError: NSError?
                if !context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &authError) {
                    showToast("当前 Mac 未配置系统登录密码或 Touch ID，无法开启验证保护")
                    return
                }
            }
            setRequireAuthForLocalR18(true)
            return
        }

        Task { @MainActor [weak self] in
            guard let self = self else { return }
            let passed = await self.authenticateOwnerForR18Privacy(reason: "验证身份以关闭本地 R-18 分级保护锁")
            if passed {
                self.setRequireAuthForLocalR18(false)
            } else {
                self.showToast("身份验证未通过，分级保护锁保持开启")
            }
        }
    }

    /// 调用 macOS LocalAuthentication（优先 Touch ID / Apple Watch，自动回退系统登录密码）完成机主鉴权
    public func authenticateOwnerForR18Privacy(reason: String) async -> Bool {
        if let customAuth = biometricAuthenticator {
            return await customAuth(reason)
        }
        return await Task.detached(priority: .userInitiated) {
            let context = LAContext()
            var error: NSError?
            guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
                return false
            }
            return await withCheckedContinuation { continuation in
                context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { success, _ in
                    continuation.resume(returning: success)
                }
            }
        }.value
    }

    /// 手动指定单张壁纸的内容分级（标记为 R-18 或解除 R-18 恢复常规），永久锁定免疫后续 AI 覆盖并支持一键撤回
    public func setManualContentRating(_ rating: WallpaperContentRating, for item: WallpaperItem) {
        let targetId = item.id
        let previousRaw = item.contentRatingRaw
        let previousLocked = item.isRatingManuallyOverridden

        item.contentRating = rating
        item.isContentRatingLockedByUser = true
        metadataMutationRevision &+= 1
        bumpLibraryContentRevision()
        saveStore()
        memorizeWallpaperMetadata(item)

        if rating == .r18 {
            sanitizeSelectionAndDesktopForHiddenR18(forceEvictDesktopIfRotationDisallowed: true)
            QuickLookPreviewCoordinator.shared.syncWithCoordinatorState()
        }

        let msg = (rating == .r18)
            ? (showLocalR18InGallery ? "已标记为 R-18（不参与桌面自动轮播）" : "已标记为 R-18（已隐藏并移出桌面轮播）")
            : "已解除 R-18 标记，恢复常规展示与轮播"

        showToast(
            msg,
            action: ToastAction(title: "撤回") { [weak self] in
                guard let self = self,
                      let target = self.wallpapers.first(where: { $0.id == targetId }) else { return }
                target.contentRatingRaw = previousRaw
                target.isRatingManuallyOverridden = previousLocked
                WallpaperItem.globalMutationSequence &+= 1
                self.metadataMutationRevision &+= 1
                self.bumpLibraryContentRevision()
                self.saveStore()
                self.memorizeWallpaperMetadata(target)
                self.showToast("已撤回分级变更")
            }
        )
    }

    /// 一键在「标记为 R-18」与「解除 R-18（恢复常规）」之间切换
    public func toggleManualR18Rating(for item: WallpaperItem) {
        setManualContentRating(item.isR18 ? .safe : .r18, for: item)
    }

    /// 启动时自动清洗 v1 未校准 Camie 底噪导致的误标 R-18 记录，并立即触发 CoreML 校准引擎高速重审（保留用户手动锁定项）
    public func migrateAndRecalibrateV1ContentRatingsIfNeeded() {
        let migrationKey = "AuraWall.ContentRatingCalibratedV3"
        guard isInMemoryOnly || !UserDefaults.standard.bool(forKey: migrationKey) else {
            return
        }
        if !isInMemoryOnly {
            UserDefaults.standard.set(true, forKey: migrationKey)
        }

        var resetItems: [WallpaperItem] = []
        var recalibrateTargets: [WallpaperItem] = []

        for wp in wallpapers where !wp.isContentRatingLockedByUser {
            if wp.isR18 {
                let hasHardSignal = ImageAnalyzer.containsHardAnatomicalOrFolderR18Signal(
                    tags: wp.tags.map(\.name),
                    filePath: wp.filePath
                )
                if !hasHardSignal {
                    wp.contentRating = .safe
                    resetItems.append(wp)
                    if !wp.isGlobalBlocked {
                        recalibrateTargets.append(wp)
                    }
                }
            }
        }

        if !resetItems.isEmpty {
            bumpLibraryContentRevision()
            saveStore()
            memorizeWallpapersMetadata(resetItems)
        }

        if !recalibrateTargets.isEmpty &&
           (WDTaggerService.isModelInstalledOnDisk || CamieTaggerService.isModelInstalledOnDisk) {
            enqueueFastContentRatingEvaluation(for: recalibrateTargets)
        }
    }

    /// 一键扫描并补齐存量图库中尚未评估过内容分级（`contentRatingRaw == nil`）的壁纸
    public func scanUnevaluatedContentRatings() {
        upgradeExistingLibraryContentRatings()

        let pending = wallpapers.filter { !$0.isGlobalBlocked && !$0.hasEvaluatedContentRating }
        guard !pending.isEmpty else {
            showToast("当前图库所有壁纸均已完成内容分级检测")
            return
        }

        let hasTaggerModel = CamieTaggerService.isModelInstalledOnDisk || WDTaggerService.isModelInstalledOnDisk
        if !hasTaggerModel {
            showToast("请先在「AI 视觉与角色」设置页下载 WD-SwinV2 或 Camie-v2 模型以启用离线分级检测")
            return
        }

        enqueueFastContentRatingEvaluation(for: pending)
        showToast("已启动 \(pending.count) 张未分级壁纸后台极速检测")
    }

    /// 对全图库所有未被用户手动锁定的壁纸重新执行一次轻量精准内容分级校准（不改动既有角色、IP 与美学标签）
    public func recalibrateAllLibraryContentRatings() {
        let hasTaggerModel = CamieTaggerService.isModelInstalledOnDisk || WDTaggerService.isModelInstalledOnDisk
        guard hasTaggerModel else {
            showToast("请先在「AI 视觉与角色」设置页下载 WD-SwinV2 或 Camie-v2 模型")
            return
        }

        let targets = wallpapers.filter { !$0.isGlobalBlocked && !$0.isContentRatingLockedByUser }
        guard !targets.isEmpty else {
            showToast("当前没有需要重新校准分级的壁纸")
            return
        }

        ratingCalibrationTask?.cancel()
        inFlightRatingCalibrationIds.removeAll()
        ratingCalibrationRemainingCount = 0

        enqueueFastContentRatingEvaluation(for: targets, replaceExistingQueue: true)
        showToast("已启动全库 \(targets.count) 张壁纸内容分级校准（保留手动标记项）")
    }

    /// 后台微批高速执行轻量内容分级评估（优先走 CoreML BCE 校准模型，每 24 张分批写库一次）
    private func enqueueFastContentRatingEvaluation(
        for items: [WallpaperItem],
        replaceExistingQueue: Bool = false
    ) {
        let candidates = items.filter {
            !$0.isContentRatingLockedByUser && !inFlightRatingCalibrationIds.contains($0.id)
        }
        guard !candidates.isEmpty else { return }

        struct RatingJob: Sendable {
            let id: UUID
            let fileURL: URL
            let hintTags: [String]
        }

        var jobs: [RatingJob] = []
        jobs.reserveCapacity(candidates.count)
        for item in candidates {
            inFlightRatingCalibrationIds.insert(item.id)
            let cleanHints = item.tags
                .filter { $0.source == .manual || $0.source == .folder || $0.source == .web }
                .map(\.name)
            jobs.append(RatingJob(id: item.id, fileURL: item.fileURL, hintTags: cleanHints))
        }
        ratingCalibrationRemainingCount += jobs.count

        let worker = Task.detached(priority: .utility) { [weak self] in
            let batchSize = 24
            var cursor = 0

            while cursor < jobs.count {
                if Task.isCancelled {
                    let remaining = Array(jobs[cursor..<jobs.count])
                    await MainActor.run { [weak self] in
                        guard let self = self else { return }
                        for r in remaining {
                            self.inFlightRatingCalibrationIds.remove(r.id)
                        }
                        self.ratingCalibrationRemainingCount = max(0, self.ratingCalibrationRemainingCount - remaining.count)
                    }
                    break
                }

                let end = min(cursor + batchSize, jobs.count)
                let slice = Array(jobs[cursor..<end])
                cursor = end

                var batchOutcomes: [(UUID, WallpaperContentRating?)] = []
                batchOutcomes.reserveCapacity(slice.count)

                await withTaskGroup(of: (UUID, WallpaperContentRating?).self) { group in
                    for job in slice {
                        group.addTask {
                            let rating = await ImageAnalyzer.shared.evaluateContentRatingOnly(
                                at: job.fileURL,
                                hintTags: job.hintTags
                            )
                            return (job.id, rating)
                        }
                    }
                    for await pair in group {
                        batchOutcomes.append(pair)
                    }
                }

                let finalBatch = batchOutcomes
                await MainActor.run { [weak self] in
                    guard let self = self else { return }
                    let lookup = Dictionary(self.wallpapers.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                    var mutated: [WallpaperItem] = []
                    var newlyFlaggedR18 = false

                    for (itemId, maybeRating) in finalBatch {
                        self.inFlightRatingCalibrationIds.remove(itemId)
                        self.ratingCalibrationRemainingCount = max(0, self.ratingCalibrationRemainingCount - 1)
                        guard let rating = maybeRating, let target = lookup[itemId] else { continue }

                        let wasR18 = target.isR18
                        if target.applyDetectedContentRatingIfUnlocked(rating) {
                            mutated.append(target)
                            if !wasR18 && target.isR18 {
                                newlyFlaggedR18 = true
                            }
                        }
                    }

                    if !mutated.isEmpty {
                        self.bumpLibraryContentRevision()
                        try? self.modelContext.save()
                        self.memorizeWallpapersMetadata(mutated)
                    }
                    if newlyFlaggedR18 {
                        self.sanitizeSelectionAndDesktopForHiddenR18()
                    }
                }
            }
        }

        if replaceExistingQueue || ratingCalibrationTask == nil {
            ratingCalibrationTask = worker
        }
    }

    // MARK: - 视觉焦点智能补算与检视栏手动定焦控制

    /// 开启右侧详情检视栏「预览焦点可视化微调」模式并记录初始焦点快照（支持后续点击「取消」或按 Esc 键无损回滚）
    public func beginInspectorFocalPointEditing(for item: WallpaperItem? = nil) {
        if let item, selectedWallpaperId != item.id {
            selectedWallpaperId = item.id
        }
        guard let target = item ?? selectedWallpaper ?? inspectorFallbackWallpaper else { return }
        inspectorFocalPointEditSnapshot = InspectorFocalPointEditSnapshot(
            wallpaperId: target.id,
            focalPointX: target.focalPointX,
            focalPointY: target.focalPointY,
            isManuallyOverridden: target.isFocalPointManuallyOverridden
        )
        if !isShowingInspector {
            isShowingInspector = true
        }
        isEditingInspectorFocalPoint = true
    }

    /// 确认提交右侧详情检视栏的预览焦点微调结果并退出编辑模式
    public func commitInspectorFocalPointEditing() {
        guard isEditingInspectorFocalPoint else { return }
        let snap = inspectorFocalPointEditSnapshot
        isEditingInspectorFocalPoint = false
        let target: WallpaperItem? = {
            if let snapId = snap?.wallpaperId {
                return wallpapers.first(where: { $0.id == snapId })
            }
            return selectedWallpaper ?? inspectorFallbackWallpaper
        }()
        guard let target else { return }
        let hasChanged: Bool = {
            guard let snap, snap.wallpaperId == target.id else { return true }
            return target.focalPointX != snap.focalPointX ||
                target.focalPointY != snap.focalPointY ||
                target.isFocalPointManuallyOverridden != snap.isManuallyOverridden
        }()
        if hasChanged {
            saveStore()
            memorizeWallpaperMetadata(target)
        }
    }

    /// 取消右侧详情检视栏的预览焦点微调，回滚还原至进入编辑模式前的初始焦点与锁定状态
    public func cancelInspectorFocalPointEditing() {
        guard isEditingInspectorFocalPoint else { return }
        focalPointResetGeneration &+= 1
        let snap = inspectorFocalPointEditSnapshot
        isEditingInspectorFocalPoint = false
        guard let snap else { return }
        let target = wallpapers.first(where: { $0.id == snap.wallpaperId })
            ?? [selectedWallpaper, inspectorFallbackWallpaper].compactMap({ $0 }).first(where: { $0.id == snap.wallpaperId })
        guard let target else { return }
        let needsRollback = target.focalPointX != snap.focalPointX ||
            target.focalPointY != snap.focalPointY ||
            target.isFocalPointManuallyOverridden != snap.isManuallyOverridden
        if needsRollback {
            target.focalPointX = snap.focalPointX
            target.focalPointY = snap.focalPointY
            target.isFocalPointManuallyOverridden = snap.isManuallyOverridden
            WallpaperItem.globalMutationSequence &+= 1
            bumpLibraryContentRevision()
            saveStore()
            memorizeWallpaperMetadata(target)
        }
    }

    /// 用户在右侧详情检视栏拖拽或点击微调预览焦点（拖拽帧内 saveImmediately=false 实现 120Hz 零磁盘阻塞实时联动）
    public func updateManualFocalPoint(
        for item: WallpaperItem,
        x: Double,
        y: Double,
        saveImmediately: Bool = true
    ) {
        focalPointResetGeneration &+= 1
        item.setManualFocalPoint(x: x, y: y)
        bumpLibraryContentRevision()
        if saveImmediately {
            saveStore()
            memorizeWallpaperMetadata(item)
        }
    }

    /// 解除用户手动焦点锁定并重新运行端侧三级 AI 焦点引擎恢复智能焦点
    public func resetToAutoFocalPoint(for item: WallpaperItem) {
        let itemId = item.id
        let fileURL = item.fileURL
        let style = item.styleCategory
        let hints = item.tags.map(\.name)
        let inMem = isInMemoryOnly
        focalPointResetGeneration &+= 1
        let expectedGeneration = focalPointResetGeneration

        item.isFocalPointLockedByUser = false
        bumpLibraryContentRevision()

        Task { @MainActor [weak self] in
            if !inMem {
                _ = await AnimeQualityAndStyleService.shared.ensureFaceDetectorInstalledIfNeeded(isInMemoryOnly: false)
            }
            let detected = await ImageAnalyzer.shared.evaluateFocalPointOnly(
                at: fileURL,
                styleCategory: style,
                hintTags: hints
            )
            guard let self = self,
                  self.focalPointResetGeneration == expectedGeneration,
                  let target = self.wallpapers.first(where: { $0.id == itemId }) else {
                return
            }
            guard !target.isFocalPointLockedByUser else { return }
            let fx = detected?.x ?? 0.5
            let fy = detected?.y ?? 0.5
            target.focalPointX = fx
            target.focalPointY = fy
            WallpaperItem.globalMutationSequence &+= 1
            self.bumpLibraryContentRevision()
            if !(self.isEditingInspectorFocalPoint && self.inspectorFocalPointEditSnapshot?.wallpaperId == itemId) {
                self.saveStore()
                self.memorizeWallpaperMetadata(target)
            }
            self.showToast("已恢复 AI 智能预览焦点")
        }
    }

    /// 启动时自动将存量未定焦壁纸（优先竖屏与 21:9 超宽屏）送入后台极速轻量定焦队列（每 24 张分批静默落盘）
    public func scheduleSilentFocalPointCalibrationIfNeeded() {
        let unevaluated = wallpapers.filter {
            !$0.isGlobalBlocked &&
            !$0.isFocalPointLockedByUser &&
            !$0.hasEvaluatedFocalPoint &&
            !inFlightFocalCalibrationIds.contains($0.id)
        }
        guard !unevaluated.isEmpty else { return }

        // 优先排列竖屏 (.portrait) 与 21:9 超宽屏 (.ultrawide)，确保画廊内受裁剪影响最大的壁纸在启动 2~3 秒内率先完成锁脸对齐
        let prioritized = unevaluated.sorted { a, b in
            let pA = Self.focalCalibrationPriority(for: a.aspectCategory)
            let pB = Self.focalCalibrationPriority(for: b.aspectCategory)
            if pA != pB { return pA > pB }
            return a.createdAt > b.createdAt
        }

        struct FocalJob: Sendable {
            let id: UUID
            let fileURL: URL
            let style: WallpaperStyleCategory
            let hints: [String]
        }

        var jobs: [FocalJob] = []
        jobs.reserveCapacity(prioritized.count)
        for item in prioritized {
            inFlightFocalCalibrationIds.insert(item.id)
            jobs.append(FocalJob(
                id: item.id,
                fileURL: item.fileURL,
                style: item.styleCategory,
                hints: item.tags.map(\.name)
            ))
        }
        focalCalibrationRemainingCount += jobs.count
        let inMem = isInMemoryOnly

        let worker = Task.detached(priority: .utility) { [weak self] in
            if !inMem {
                _ = await AnimeQualityAndStyleService.shared.ensureFaceDetectorInstalledIfNeeded(isInMemoryOnly: false)
            }

            let batchSize = 24
            var cursor = 0
            while cursor < jobs.count {
                if Task.isCancelled {
                    let remaining = Array(jobs[cursor..<jobs.count])
                    await MainActor.run { [weak self] in
                        guard let self = self else { return }
                        for r in remaining {
                            self.inFlightFocalCalibrationIds.remove(r.id)
                        }
                        self.focalCalibrationRemainingCount = max(0, self.focalCalibrationRemainingCount - remaining.count)
                    }
                    break
                }

                let end = min(cursor + batchSize, jobs.count)
                let slice = Array(jobs[cursor..<end])
                cursor = end

                var batchResults: [(UUID, (x: Double, y: Double)?)] = []
                batchResults.reserveCapacity(slice.count)

                await withTaskGroup(of: (UUID, (x: Double, y: Double)?).self) { group in
                    for job in slice {
                        group.addTask {
                            let pt = await ImageAnalyzer.shared.evaluateFocalPointOnly(
                                at: job.fileURL,
                                styleCategory: job.style,
                                hintTags: job.hints
                            )
                            return (job.id, pt)
                        }
                    }
                    for await pair in group {
                        batchResults.append(pair)
                    }
                }

                let finalBatch = batchResults
                await MainActor.run { [weak self] in
                    guard let self = self else { return }
                    let lookup = Dictionary(self.wallpapers.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                    var mutated: [WallpaperItem] = []

                    for (itemId, maybePt) in finalBatch {
                        self.inFlightFocalCalibrationIds.remove(itemId)
                        self.focalCalibrationRemainingCount = max(0, self.focalCalibrationRemainingCount - 1)
                        guard let pt = maybePt, let target = lookup[itemId] else { continue }
                        if target.applyDetectedFocalPointIfUnlocked(x: pt.x, y: pt.y) {
                            mutated.append(target)
                        }
                    }

                    if !mutated.isEmpty {
                        self.bumpLibraryContentRevision()
                        try? self.modelContext.save()
                        self.memorizeWallpapersMetadata(mutated)
                    }
                }
            }
        }

        if focalCalibrationTask == nil {
            focalCalibrationTask = worker
        }
    }

    private static func focalCalibrationPriority(for aspect: AspectCategory) -> Int {
        switch aspect {
        case .portrait: return 3
        case .ultrawide: return 2
        case .square: return 1
        case .standardLandscape: return 0
        }
    }

    /// 当本地 R-18 处于隐藏态或某张图刚被标为 R-18 时，清理选中状态、多选篮、搜原图弹窗、重复组与受限桌面壁纸
    internal func sanitizeSelectionAndDesktopForHiddenR18(forceEvictDesktopIfRotationDisallowed: Bool = false) {
        if !showLocalR18InGallery {
            let r18Ids = Set(wallpapers.filter(\.isR18).map(\.id))
            if !r18Ids.isEmpty {
                if let sel = selectedWallpaperId, r18Ids.contains(sel) {
                    selectedWallpaperId = nil
                }
                if !multiSelectedWallpaperIds.isDisjoint(with: r18Ids) {
                    multiSelectedWallpaperIds.subtract(r18Ids)
                }
                if let searching = searchingOriginalWallpaper, r18Ids.contains(searching.id) {
                    searchingOriginalWallpaper = nil
                }
                if let manualGroup = manualMergeSheetGroup {
                    let safeManualMembers = manualGroup.members.filter { !r18Ids.contains($0.wallpaperId) }
                    if safeManualMembers.count < 2 {
                        manualMergeSheetGroup = nil
                    } else if safeManualMembers.count != manualGroup.members.count {
                        let newMaster = safeManualMembers.contains(where: { $0.wallpaperId == manualGroup.recommendedMasterId })
                            ? manualGroup.recommendedMasterId
                            : safeManualMembers[0].wallpaperId
                        manualMergeSheetGroup = DuplicateGroup(
                            id: manualGroup.id,
                            matchKind: manualGroup.matchKind,
                            similarityPercent: manualGroup.similarityPercent,
                            members: safeManualMembers,
                            recommendedMasterId: newMaster
                        )
                    }
                }
                if !duplicateGroups.isEmpty {
                    var prunedGroups: [DuplicateGroup] = []
                    for group in duplicateGroups {
                        let safeMembers = group.members.filter { !r18Ids.contains($0.wallpaperId) }
                        if safeMembers.count >= 2 {
                            let newMaster = safeMembers.contains(where: { $0.wallpaperId == group.recommendedMasterId })
                                ? group.recommendedMasterId
                                : safeMembers[0].wallpaperId
                            prunedGroups.append(DuplicateGroup(
                                id: group.id,
                                matchKind: group.matchKind,
                                similarityPercent: group.similarityPercent,
                                members: safeMembers,
                                recommendedMasterId: newMaster
                            ))
                        }
                    }
                    if prunedGroups.count != duplicateGroups.count {
                        duplicateGroups = prunedGroups
                    }
                }
            }
        }

        if !allowLocalR18InRotation && (!showLocalR18InGallery || forceEvictDesktopIfRotationDisallowed) {
            evictDisallowedR18FromActiveDesktopIfNeeded(silentToast: true)
        }
    }

    /// 若当前不允许 R-18 壁纸进入桌面轮播，且任一屏幕或任一桌面空间（含后台空间）正在展示 R-18 壁纸，立即将其替换为常规安全壁纸
    @discardableResult
    public func evictDisallowedR18FromActiveDesktopIfNeeded(silentToast: Bool = true) -> Bool {
        guard !allowLocalR18InRotation else { return false }
        let lookup = Dictionary(wallpapers.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        let affectedScreenIds = activeScreenWallpapers.compactMap { screenId, wpId -> String? in
            guard let wp = lookup[wpId], wp.isR18 else { return nil }
            return screenId
        }
        let affectedSpaceSlots = activeSpaceWallpapers.compactMap { slotKey, wpId -> String? in
            guard let wp = lookup[wpId], wp.isR18 else { return nil }
            return slotKey
        }
        for (name, wpId) in persistedWallpapersByScreenName where lookup[wpId]?.isR18 == true {
            persistedWallpapersByScreenName.removeValue(forKey: name)
        }
        for (slot, wpId) in persistedSpaceWallpapersBySlot where lookup[wpId]?.isR18 == true {
            persistedSpaceWallpapersBySlot.removeValue(forKey: slot)
        }

        guard !affectedScreenIds.isEmpty || !affectedSpaceSlots.isEmpty else { return false }

        for screenId in affectedScreenIds {
            activeScreenWallpapers.removeValue(forKey: screenId)
        }
        for slotKey in affectedSpaceSlots {
            activeSpaceWallpapers.removeValue(forKey: slotKey)
        }

        let screensById = Dictionary(environment.screens.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        // 若处于多桌面独立壁纸模式且有受影响的桌面空间槽位，仅精准为受影响的桌面空间补抽不重复的常规安全壁纸（保留其他安全桌面不变）
        if isIndependentSpaceWallpaperMode && !affectedSpaceSlots.isEmpty {
            var usedSafeIds = Set(activeSpaceWallpapers.values)
            let preferDark = (environment.appearance == .dark)
            let defaultScale = (rotationSourceMode == .smartRules ? activeRule?.scalingMode : nil) ?? fallbackScalingMode

            for slotKey in affectedSpaceSlots {
                guard let parsed = Self.parseSpaceSlotKey(slotKey) else { continue }
                let scInfo = screensById[parsed.screenId]
                let safePool: [WallpaperItem]
                if rotationSourceMode == .smartRules {
                    safePool = RuleEngine.candidateWallpapers(
                        for: activeRule,
                        screen: scInfo,
                        allWallpapers: wallpapers,
                        albums: albums,
                        fallbackFollowAppearance: fallbackFollowAppearance,
                        fallbackEnforceResolution: enforceAdaptiveResolutionInRotation,
                        currentAppearance: environment.appearance,
                        allowR18: false,
                        checkFileExistence: !isInMemoryOnly
                    )
                } else {
                    safePool = RuleEngine.candidateWallpapersForDirectRotation(
                        mode: rotationSourceMode,
                        customPlaylist: customRotationPlaylist,
                        screen: scInfo,
                        allWallpapers: wallpapers,
                        albums: albums,
                        scalingMode: fallbackScalingMode,
                        followAppearance: fallbackFollowAppearance,
                        enforceResolutionCheck: enforceAdaptiveResolutionInRotation,
                        currentAppearance: environment.appearance,
                        allowR18: false,
                        checkFileExistence: !isInMemoryOnly
                    )
                }
                var candidates = safePool.filter { !usedSafeIds.contains($0.id) }
                if candidates.isEmpty { candidates = safePool }

                guard let replacement = RuleEngine.pickNextWallpaper(
                    from: candidates,
                    currentWallpaperId: nil,
                    shuffle: true,
                    sequentialCursor: &sequentialCursor
                ) else { continue }

                activeSpaceWallpapers[slotKey] = replacement.id
                usedSafeIds.insert(replacement.id)

                if let sc = scInfo {
                    let scSpaces = spaces(for: sc)
                    let matchedSp = scSpaces.first(where: { $0.spaceNumber == parsed.spaceNumber })
                    let scale = activeSpaceScalingModes[slotKey] ?? defaultScale
                    if matchedSp?.isActive == true {
                        activeScreenWallpapers[sc.id] = replacement.id
                    }
                    if !isDesktopReleasedToSystem, let sp = matchedSp {
                        _ = applyWallpaperToDesktopSurface(
                            item: replacement,
                            screen: sc,
                            space: sp,
                            allScreenSpaces: scSpaces,
                            scalingMode: scale,
                            preferDark: preferDark
                        )
                    }
                }
            }
            if !silentToast && !isDesktopReleasedToSystem {
                showToast("已将受限桌面空间切换为常规安全壁纸")
            }
            return true
        }

        // 在内存测试或未连接物理 NSScreen 映射时，直接从安全候选池为受影响屏幕重抽替补壁纸
        if isInMemoryOnly || environment.screens.isEmpty {
            for screenId in affectedScreenIds {
                let scInfo = screensById[screenId]
                let safePool: [WallpaperItem]
                if rotationSourceMode == .smartRules {
                    safePool = RuleEngine.candidateWallpapers(
                        for: activeRule,
                        screen: scInfo,
                        allWallpapers: wallpapers,
                        albums: albums,
                        fallbackFollowAppearance: fallbackFollowAppearance,
                        fallbackEnforceResolution: enforceAdaptiveResolutionInRotation,
                        currentAppearance: environment.appearance,
                        allowR18: false,
                        checkFileExistence: false
                    )
                } else {
                    safePool = RuleEngine.candidateWallpapersForDirectRotation(
                        mode: rotationSourceMode,
                        customPlaylist: customRotationPlaylist,
                        screen: scInfo,
                        allWallpapers: wallpapers,
                        albums: albums,
                        scalingMode: fallbackScalingMode,
                        followAppearance: fallbackFollowAppearance,
                        enforceResolutionCheck: enforceAdaptiveResolutionInRotation,
                        currentAppearance: environment.appearance,
                        allowR18: false,
                        checkFileExistence: false
                    )
                }
                if let replacement = RuleEngine.pickNextWallpaper(
                    from: safePool,
                    currentWallpaperId: nil,
                    shuffle: true,
                    sequentialCursor: &sequentialCursor
                ) {
                    activeScreenWallpapers[screenId] = replacement.id
                }
            }
            return true
        }

        if !isDesktopReleasedToSystem {
            switchNextWallpaper(reason: "隐私保护：自动替换受限 R-18 桌面壁纸")
            if !silentToast {
                showToast("已将桌面切换为常规安全壁纸")
            }
        }
        return true
    }

    // MARK: - 全局上下文智能刷新（各页面刷新按钮与 ⌘R 快捷键统一调度）

    /// 根据当前所在的主界面分区执行针对性的刷新同步操作（绑定菜单栏 ⌘R 快捷键）
    public func refreshCurrentPage() {
        switch selectedSection {
        case .discover:
            refreshCurrentDiscoverFeed(forceNextBatch: true)
        case .duplicateMerger:
            if !isScanningDuplicates {
                startDuplicateScan(focusWallpaperId: duplicateFocusWallpaperId)
            }
        case .webCollector:
            refreshWebCollectorPage()
        case .rulesEngine:
            refreshRulesEnvironmentState()
        case .settings:
            refreshSettingsContext()
        default:
            refreshCurrentGalleryView()
        }
    }

    /// 刷新当前画廊视图：重读数据库最新状态、按需增量同步当前或全部本地监听目录、唤醒待处理离线识别队列
    public func refreshCurrentGalleryView() {
        triggerBriefRefreshIndicator()
        reloadAllDataFromStore()
        bumpLibraryContentRevision()

        // 若当前处于随机排序模式，点击刷新顺带重新洗牌呈现新排列
        if sortOrder == .random {
            reshuffleRandomSort()
        }

        switch selectedSection {
        case .folder(let folderId), .folderSubgroup(let folderId, _):
            if let targetFolder = watchedFolders.first(where: { $0.id == folderId }) {
                syncSingleWatchedFolder(targetFolder, silent: false)
                if !isInMemoryOnly {
                    resumePendingImageAnalyses()
                }
                return
            }
        default:
            break
        }

        if !isInMemoryOnly {
            syncAllWatchedFolders(silent: true)
            resumePendingImageAnalyses()
            if externalMetadataCenterEnabled && canPerformExternalMetadataSync && !metadataCenterSyncState.isBusy {
                Task { @MainActor [weak self] in
                    await self?.syncWithExternalMetadataCenter(forceFullPush: false, silent: true)
                }
            }
        }

        let count = filteredWallpapers.count
        showToast("已刷新「\(currentGalleryDisplayTitle)」（共 \(count) 张）")
    }

    /// 刷新网页原图采集中心：重检剪贴板链接、自愈本地接收服务状态并扫描未关联出处的平台作品信息
    public func refreshWebCollectorPage() {
        triggerBriefRefreshIndicator()
        refreshClipboardDetection()
        if !isInMemoryOnly && !isCollectorServerOnline {
            setupLocalCollectorServer()
        }
        syncServerStatusSnapshot()
        upgradeExistingLibraryPlatformInferences()
        if let clip = detectedClipboardURL {
            showToast("已刷新采集状态（检测到剪贴板链接：\(clip.host ?? "网页作品")）")
        } else {
            showToast("已刷新采集服务状态（127.0.0.1:\(collectorServerPort) \(isCollectorServerOnline ? "在线" : "未启动")）")
        }
    }

    /// 刷新智能条件规则环境感知看板（更新传感器、实时天气与规则命中高亮，不强制打断当前桌面壁纸）
    public func refreshRulesEnvironmentState() {
        triggerBriefRefreshIndicator()
        contextMonitor.forceRefresh()
        evaluateCurrentWinningRuleOnly()
        if !isInMemoryOnly {
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                _ = await self.contextMonitor.fetchLiveWeather(force: true)
                self.evaluateCurrentWinningRuleOnly()
            }
        }
        showToast("已刷新实时环境感知与规则命中状态")
    }

    /// 刷新应用设置中心当前标签页的实时统计、模型磁盘状态、目录对账与缓存信息
    public func refreshSettingsContext() {
        triggerBriefRefreshIndicator()
        refreshMetadataCenterObservableStats()
        settingsRefreshRevision &+= 1

        switch selectedSettingsTab {
        case .aiEngine:
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                self.camieTaggerStatus = await CamieTaggerService.shared.status()
                self.wdTaggerStatus = await WDTaggerService.shared.status()
                self.aestheticStyleStatus = await AnimeQualityAndStyleService.shared.status()
            }
        case .storage:
            reloadAllDataFromStore()
            if !isInMemoryOnly {
                syncAllWatchedFolders(silent: true)
            }
        case .services:
            if !isInMemoryOnly {
                if !isCollectorServerOnline {
                    setupLocalCollectorServer()
                }
                Task { @MainActor [weak self] in
                    _ = await self?.contextMonitor.fetchLiveWeather(force: true)
                }
            }
        case .general, .credentials:
            reloadAllDataFromStore()
        }

        showToast("已刷新「\(selectedSettingsTab.rawValue)」状态")
    }

    private func triggerBriefRefreshIndicator() {
        refreshResetTask?.cancel()
        isRefreshingLibraryView = true
        refreshResetTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 520_000_000)
            guard !Task.isCancelled else { return }
            self?.isRefreshingLibraryView = false
        }
    }
}
