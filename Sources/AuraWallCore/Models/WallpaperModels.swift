import Foundation
import SwiftData

// MARK: - 壁纸核心持久化模型

@Model
public final class WallpaperItem {
    @Attribute(.unique) public var id: UUID
    public var title: String
    public var filePath: String
    @Attribute(.unique) public var fileHash: String
    /// 与文件路径、文件名、修改时间彻底解耦的纯内容快速哈希（computeFastFileHash，供跨目录与跨设备复用附属信息）
    public var contentHash: String?
    public var fileSizeBytes: Int64
    public var storageTypeRaw: String

    // 尺寸与比例元数据
    public var pixelWidth: Int
    public var pixelHeight: Int
    public var aspectCategoryRaw: String
    public var resolutionTierRaw: String

    // 色彩与光影元数据
    public var primaryHex: String
    public var paletteHexList: [String]
    public var standardColorRaw: String
    public var brightnessRaw: String
    public var warmthRaw: String

    // 题材样式与内聚标签（避免跨表 N+1 查询，万级瀑布流零延迟过滤）
    public var styleCategoryRaw: String
    public var tagsData: Data?
    public var searchableText: String

    // 瞬态内存标签解码缓存（消除子目录过滤与检视面板高频重复 JSONDecoder 反序列化开销）
    @Transient private var cachedDecodedTags: [WallpaperTagEntry]? = nil
    @Transient private var cachedTagsDataSnapshot: Data? = nil

    /// 全局轻量修订序列号（任意壁纸计算属性写入时 O(1) 递增，供画廊过滤缓存瞬时感知失效）
    public nonisolated(unsafe) static var globalMutationSequence: UInt64 = 0

    // 用户偏好反馈与内容分级（nil 表示尚未完成分级评估，默认按 safe 展示；手动覆盖后永久锁定）
    public var isFavorite: Bool
    public var isGlobalBlocked: Bool
    public var isAnalyzed: Bool
    public var contentRatingRaw: String?
    public var isRatingManuallyOverridden: Bool?
    /// 图像左上原点归一化视觉焦点坐标 (0.0 ... 1.0；nil 表示尚未执行智能定焦)
    public var focalPointX: Double?
    public var focalPointY: Double?
    /// 是否由用户在检视栏手动微调锁定焦点（锁定后后台自动定焦与重新分析不覆盖用户设定）
    public var isFocalPointManuallyOverridden: Bool?

    // 网页采集与原站原始元数据
    public var sourcePlatformRaw: String
    public var sourcePageUrl: String?
    public var originalImageUrl: String?
    public var originalTitle: String?
    public var authorName: String?
    public var authorId: String?
    public var artworkId: String?
    public var metadataFetched: Bool?

    // 外部监听文件夹关联 ID（如果是外部引用模式）
    public var sourceFolderId: UUID?

    public var createdAt: Date
    public var lastUsedAt: Date?

    public init(
        id: UUID = UUID(),
        title: String,
        filePath: String,
        fileHash: String,
        contentHash: String? = nil,
        fileSizeBytes: Int64 = 0,
        storageType: WallpaperStorageType = .managed,
        pixelWidth: Int = 1920,
        pixelHeight: Int = 1080,
        primaryHex: String = "#2B303C",
        paletteHexList: [String] = ["#2B303C"],
        standardColor: StandardColorCategory = .gray,
        brightness: BrightnessLevel = .neutral,
        warmth: WarmthLevel = .neutral,
        styleCategory: WallpaperStyleCategory = .other,
        tags: [WallpaperTagEntry] = [],
        isFavorite: Bool = false,
        isGlobalBlocked: Bool = false,
        isAnalyzed: Bool = false,
        contentRating: WallpaperContentRating? = nil,
        isRatingManuallyOverridden: Bool = false,
        focalPointX: Double? = nil,
        focalPointY: Double? = nil,
        isFocalPointManuallyOverridden: Bool = false,
        sourcePlatform: WallpaperSourcePlatform = .local,
        sourcePageUrl: String? = nil,
        originalImageUrl: String? = nil,
        originalTitle: String? = nil,
        authorName: String? = nil,
        authorId: String? = nil,
        artworkId: String? = nil,
        metadataFetched: Bool = false,
        sourceFolderId: UUID? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.filePath = filePath
        self.fileHash = fileHash
        if let explicitContentHash = contentHash?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !explicitContentHash.isEmpty {
            self.contentHash = explicitContentHash
        } else if storageType == .managed && !fileHash.hasPrefix("ext:") {
            self.contentHash = fileHash.lowercased()
        } else {
            self.contentHash = nil
        }
        self.fileSizeBytes = fileSizeBytes
        self.storageTypeRaw = storageType.rawValue
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.aspectCategoryRaw = AspectCategory.classify(width: pixelWidth, height: pixelHeight).rawValue
        self.resolutionTierRaw = ResolutionTier.classify(width: pixelWidth, height: pixelHeight).rawValue
        self.primaryHex = primaryHex
        self.paletteHexList = paletteHexList
        self.standardColorRaw = standardColor.rawValue
        self.brightnessRaw = brightness.rawValue
        self.warmthRaw = warmth.rawValue
        self.styleCategoryRaw = styleCategory.rawValue
        let deduplicatedTags = Self.deduplicateTags(tags)
        let encodedTags = try? JSONEncoder().encode(deduplicatedTags)
        self.tagsData = encodedTags
        self.cachedDecodedTags = deduplicatedTags
        self.cachedTagsDataSnapshot = encodedTags
        self.isFavorite = isFavorite
        self.isGlobalBlocked = isGlobalBlocked
        self.isAnalyzed = isAnalyzed
        self.contentRatingRaw = contentRating?.rawValue
        self.isRatingManuallyOverridden = isRatingManuallyOverridden ? true : nil
        self.focalPointX = focalPointX.map { max(0.0, min(1.0, $0)) }
        self.focalPointY = focalPointY.map { max(0.0, min(1.0, $0)) }
        self.isFocalPointManuallyOverridden = isFocalPointManuallyOverridden ? true : nil
        self.sourcePlatformRaw = sourcePlatform.rawValue
        self.sourcePageUrl = sourcePageUrl
        self.originalImageUrl = originalImageUrl
        self.originalTitle = originalTitle
        self.authorName = authorName
        self.authorId = authorId
        self.artworkId = artworkId
        self.metadataFetched = metadataFetched
        self.sourceFolderId = sourceFolderId
        self.createdAt = createdAt
        self.searchableText = ""
        self.rebuildSearchableText(tags: deduplicatedTags)
        Self.globalMutationSequence &+= 1
    }

    public static func deduplicateTags(_ raw: [WallpaperTagEntry]) -> [WallpaperTagEntry] {
        var seen = Set<String>()
        var unique: [WallpaperTagEntry] = []
        for entry in raw where !entry.name.isEmpty {
            let key = entry.name.lowercased()
            if !seen.contains(key) {
                seen.insert(key)
                unique.append(entry)
            }
        }
        return unique
    }

    // MARK: - 类型安全计算属性

    public var fileURL: URL {
        URL(fileURLWithPath: filePath)
    }

    /// 返回当前已确立的纯内容指纹（托管壁纸自动回退至 fileHash，外部引用壁纸返回已计算的 contentHash）
    public var resolvedContentHash: String? {
        if let ch = contentHash?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !ch.isEmpty {
            return ch
        }
        if storageType == .managed && !fileHash.hasPrefix("ext:") && fileHash.count >= 16 {
            return fileHash.lowercased()
        }
        return nil
    }

    public var storageType: WallpaperStorageType {
        get { WallpaperStorageType(rawValue: storageTypeRaw) ?? .managed }
        set { storageTypeRaw = newValue.rawValue }
    }

    public var aspectCategory: AspectCategory {
        get { AspectCategory(rawValue: aspectCategoryRaw) ?? AspectCategory.classify(width: pixelWidth, height: pixelHeight) }
        set {
            aspectCategoryRaw = newValue.rawValue
            Self.globalMutationSequence &+= 1
        }
    }

    public var resolutionTier: ResolutionTier {
        get { ResolutionTier(rawValue: resolutionTierRaw) ?? ResolutionTier.classify(width: pixelWidth, height: pixelHeight) }
        set {
            resolutionTierRaw = newValue.rawValue
            Self.globalMutationSequence &+= 1
        }
    }

    public var standardColor: StandardColorCategory {
        get { StandardColorCategory(rawValue: standardColorRaw) ?? .gray }
        set {
            standardColorRaw = newValue.rawValue
            Self.globalMutationSequence &+= 1
        }
    }

    public var brightnessLevel: BrightnessLevel {
        get { BrightnessLevel(rawValue: brightnessRaw) ?? .neutral }
        set {
            brightnessRaw = newValue.rawValue
            Self.globalMutationSequence &+= 1
        }
    }

    public var warmthLevel: WarmthLevel {
        get { WarmthLevel(rawValue: warmthRaw) ?? .neutral }
        set {
            warmthRaw = newValue.rawValue
            Self.globalMutationSequence &+= 1
        }
    }

    public var styleCategory: WallpaperStyleCategory {
        get { WallpaperStyleCategory(rawValue: styleCategoryRaw) ?? .other }
        set {
            styleCategoryRaw = newValue.rawValue
            rebuildSearchableText()
            Self.globalMutationSequence &+= 1
        }
    }

    public var sourcePlatform: WallpaperSourcePlatform {
        get { WallpaperSourcePlatform(rawValue: sourcePlatformRaw) ?? .local }
        set {
            sourcePlatformRaw = newValue.rawValue
            rebuildSearchableText()
            Self.globalMutationSequence &+= 1
        }
    }

    public var tags: [WallpaperTagEntry] {
        get {
            guard let data = tagsData else { return [] }
            if let cached = cachedDecodedTags, cachedTagsDataSnapshot == data {
                return cached
            }
            let decoded = (try? JSONDecoder().decode([WallpaperTagEntry].self, from: data)) ?? []
            cachedDecodedTags = decoded
            cachedTagsDataSnapshot = data
            return decoded
        }
        set {
            let unique = Self.deduplicateTags(newValue)
            let encoded = try? JSONEncoder().encode(unique)
            tagsData = encoded
            cachedDecodedTags = unique
            cachedTagsDataSnapshot = encoded
            rebuildSearchableText(tags: unique)
            Self.globalMutationSequence &+= 1
        }
    }

    public var aspectRatioValue: Double {
        guard pixelHeight > 0 else { return 1.777 }
        return Double(pixelWidth) / Double(pixelHeight)
    }

    public var formattedDimensions: String {
        "\(pixelWidth) × \(pixelHeight)"
    }

    public var formattedFileSize: String {
        ByteCountFormatter.string(fromByteCount: fileSizeBytes, countStyle: .file)
    }

    /// 面向 UI 展示的优先标题：若已拉取到原站原始作品名则优先展示原始命名，否则回退至本地标题
    public var displayTitle: String {
        if let orig = originalTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !orig.isEmpty {
            // 若画师起的标题仅是无意义短符号（如 "- -"），附带画师名使其更具辨识度
            let stripped = orig.replacingOccurrences(of: "-", with: "").replacingOccurrences(of: "_", with: "").trimmingCharacters(in: .whitespaces)
            if stripped.isEmpty, let author = authorName, !author.isEmpty {
                return "\(orig) (\(author))"
            }
            return orig
        }
        return title
    }

    /// 本地原始文件名（含扩展名）
    public var localFileName: String {
        fileURL.lastPathComponent
    }

    public var isMetadataFetched: Bool {
        get { metadataFetched ?? false }
        set { metadataFetched = newValue }
    }

    /// 壁纸内容分级（未评估时安全回退至 `.safe`）
    public var contentRating: WallpaperContentRating {
        get {
            guard let raw = contentRatingRaw else { return .safe }
            return WallpaperContentRating(rawValue: raw) ?? .safe
        }
        set {
            contentRatingRaw = newValue.rawValue
            Self.globalMutationSequence &+= 1
        }
    }

    /// 是否属于严格 R-18（暴露性器官）壁纸
    public var isR18: Bool {
        contentRating == .r18
    }

    /// 是否已完成过 R-18 内容分级评估
    public var hasEvaluatedContentRating: Bool {
        contentRatingRaw != nil
    }

    /// 是否已由用户手动锁定分级（锁定后后台重跑 AI 或刷新原站标签绝不覆盖用户判断）
    public var isContentRatingLockedByUser: Bool {
        get { isRatingManuallyOverridden ?? false }
        set {
            isRatingManuallyOverridden = newValue ? true : nil
            Self.globalMutationSequence &+= 1
        }
    }

    /// 在未被用户手动锁定分级的前提下写入自动检测到的内容分级（返回是否发生了变更）
    @discardableResult
    public func applyDetectedContentRatingIfUnlocked(_ rating: WallpaperContentRating, onlyPromoteToR18: Bool = false) -> Bool {
        guard !isContentRatingLockedByUser else { return false }
        if onlyPromoteToR18 && rating != .r18 {
            return false
        }
        if contentRatingRaw != rating.rawValue {
            contentRating = rating
            return true
        }
        return false
    }

    /// 是否已完成过视觉焦点评估
    public var hasEvaluatedFocalPoint: Bool {
        focalPointX != nil && focalPointY != nil
    }

    /// 面向预览裁剪的归一化焦点（左上原点 0...1，未评估时安全居中 0.5, 0.5）
    public var resolvedFocalPoint: CGPoint {
        let fx = max(0.0, min(1.0, focalPointX ?? 0.5))
        let fy = max(0.0, min(1.0, focalPointY ?? 0.5))
        return CGPoint(x: fx, y: fy)
    }

    /// 是否已由用户手动微调锁定预览焦点
    public var isFocalPointLockedByUser: Bool {
        get { isFocalPointManuallyOverridden ?? false }
        set {
            isFocalPointManuallyOverridden = newValue ? true : nil
            Self.globalMutationSequence &+= 1
        }
    }

    /// 在未被用户手动锁定焦点的前提下写入 AI 检测到的焦点（返回是否发生了实质变更）
    @discardableResult
    public func applyDetectedFocalPointIfUnlocked(x: Double, y: Double) -> Bool {
        guard !isFocalPointLockedByUser else { return false }
        let clampedX = max(0.0, min(1.0, x))
        let clampedY = max(0.0, min(1.0, y))
        let prevX = focalPointX
        let prevY = focalPointY
        if let px = prevX, let py = prevY,
           abs(px - clampedX) < 0.0005 && abs(py - clampedY) < 0.0005 {
            return false
        }
        focalPointX = clampedX
        focalPointY = clampedY
        Self.globalMutationSequence &+= 1
        return true
    }

    /// 由用户在检视栏手动设定并锁定预览焦点
    public func setManualFocalPoint(x: Double, y: Double) {
        focalPointX = max(0.0, min(1.0, x))
        focalPointY = max(0.0, min(1.0, y))
        isFocalPointManuallyOverridden = true
        Self.globalMutationSequence &+= 1
    }

    public func rebuildSearchableText(tags customTags: [WallpaperTagEntry]? = nil) {
        let activeTags = customTags ?? self.tags
        let tagNames = activeTags.map(\.name).joined(separator: " ")
        let parts = [
            title,
            originalTitle ?? "",
            styleCategoryRaw,
            standardColor.displayName,
            authorName ?? "",
            authorId ?? "",
            artworkId ?? "",
            sourcePlatform.displayName,
            tagNames
        ]
        self.searchableText = parts.joined(separator: " ").lowercased()
    }

    /// 判断当前壁纸是否满足给定的动态筛选池条件
    public func matches(criteria: SmartFilterCriteria) -> Bool {
        if criteria.onlyFavorites && !isFavorite {
            return false
        }
        if criteria.onlyR18 && !isR18 {
            return false
        }
        if !criteria.colorCategories.isEmpty && !criteria.colorCategories.contains(standardColor) {
            return false
        }
        if !criteria.brightnessLevels.isEmpty && !criteria.brightnessLevels.contains(brightnessLevel) {
            return false
        }
        if !criteria.warmthLevels.isEmpty && !criteria.warmthLevels.contains(warmthLevel) {
            return false
        }
        if !criteria.styleCategories.isEmpty && !criteria.styleCategories.contains(styleCategory) {
            return false
        }
        if !criteria.aspectCategories.isEmpty && !criteria.aspectCategories.contains(aspectCategory) {
            return false
        }
        if !criteria.sourcePlatforms.isEmpty && !criteria.sourcePlatforms.contains(sourcePlatform) {
            return false
        }
        if let minRes = criteria.minimumResolution {
            if resolutionTier < minRes { return false }
        }
        let lowerTagSet: Set<String> = (!criteria.requiredTags.isEmpty || !criteria.searchKeyword.isEmpty)
            ? Set(tags.map { $0.name.lowercased() })
            : []

        if !criteria.requiredTags.isEmpty {
            for req in criteria.requiredTags {
                if !matchesRelatedTerm(req, lowerTagSet: lowerTagSet) {
                    return false
                }
            }
        }
        let kw = criteria.searchKeyword.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !kw.isEmpty {
            let tokens = kw.split(separator: " ")
            for token in tokens where !matchesRelatedTerm(String(token), lowerTagSet: lowerTagSet) {
                return false
            }
        }
        return true
    }

    /// 支持跨中英角色名与视觉标签双向同义词的相关匹配（带短 ASCII 词子串防误碰撞保护）
    private func matchesRelatedTerm(_ rawTerm: String, lowerTagSet: Set<String>) -> Bool {
        let needle = rawTerm.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return true }

        if lowerTagSet.contains(needle) || searchableText.contains(needle) {
            return true
        }

        for alias in AnimeTagKnowledgeBase.relatedSearchAliases(for: needle) where alias != needle {
            if lowerTagSet.contains(alias) {
                return true
            }
            let isASCIIOnly = alias.unicodeScalars.allSatisfy(\.isASCII)
            let minSubstringLength = isASCIIOnly ? 4 : 2
            if alias.count >= minSubstringLength && searchableText.contains(alias) {
                return true
            }
        }
        return false
    }
}

// MARK: - 手动固定相册模型

@Model
public final class AlbumItem {
    @Attribute(.unique) public var id: UUID
    public var name: String
    public var iconName: String
    public var wallpaperIds: [UUID]
    public var sortOrder: Int
    public var createdAt: Date

    public init(
        id: UUID = UUID(),
        name: String,
        iconName: String = "photo.on.rectangle.angled",
        wallpaperIds: [UUID] = [],
        sortOrder: Int = 0,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.iconName = iconName
        self.wallpaperIds = wallpaperIds
        self.sortOrder = sortOrder
        self.createdAt = createdAt
    }
}

// MARK: - 外部绑定监听文件夹模型

@Model
public final class SourceFolderItem {
    @Attribute(.unique) public var id: UUID
    public var displayName: String
    @Attribute(.unique) public var folderPath: String
    public var isEnabled: Bool
    public var includeSubfolders: Bool
    public var mapSubfolderToTag: Bool
    public var lastSyncedAt: Date?
    public var indexedCount: Int

    public init(
        id: UUID = UUID(),
        displayName: String,
        folderPath: String,
        isEnabled: Bool = true,
        includeSubfolders: Bool = true,
        mapSubfolderToTag: Bool = true,
        lastSyncedAt: Date? = nil,
        indexedCount: Int = 0
    ) {
        self.id = id
        self.displayName = displayName
        self.folderPath = folderPath
        self.isEnabled = isEnabled
        self.includeSubfolders = includeSubfolders
        self.mapSubfolderToTag = mapSubfolderToTag
        self.lastSyncedAt = lastSyncedAt
        self.indexedCount = indexedCount
    }
}

// MARK: - 自动化条件调度规则模型

@Model
public final class ScheduleRuleItem {
    @Attribute(.unique) public var id: UUID
    public var name: String
    public var priority: Int // 数字越小优先级越高（从上到下排序）
    public var isEnabled: Bool

    // 模块化触发条件 JSON
    public var conditionsData: Data?

    // 目标壁纸配置
    public var targetTypeRaw: String
    public var smartFilterData: Data?
    public var targetAlbumId: UUID?
    public var targetWallpaperId: UUID?

    // 规则级屏蔽列表（点击“在当前规则中屏蔽此图”写入此处）
    public var excludedWallpaperIds: [UUID]

    // 轮换与多屏显示策略
    public var rotationIntervalMinutes: Int // 0 表示不定时轮换（仅命中时切换一次）
    public var shuffleOrder: Bool
    public var multiScreenModeRaw: String
    public var targetScreenName: String?
    public var scalingModeRaw: String
    public var enforceAspectMatch: Bool
    public var enforceResolutionCheck: Bool

    public var createdAt: Date

    public init(
        id: UUID = UUID(),
        name: String,
        priority: Int,
        isEnabled: Bool = true,
        conditions: RuleConditionSet = RuleConditionSet(),
        targetType: RuleTargetType = .smartFilter,
        smartFilter: SmartFilterCriteria = SmartFilterCriteria(),
        targetAlbumId: UUID? = nil,
        targetWallpaperId: UUID? = nil,
        excludedWallpaperIds: [UUID] = [],
        rotationIntervalMinutes: Int = 30,
        shuffleOrder: Bool = true,
        multiScreenMode: MultiScreenDispatchMode = .independentMatch,
        targetScreenName: String? = nil,
        scalingMode: WallpaperScalingMode = .fill,
        enforceAspectMatch: Bool = true,
        enforceResolutionCheck: Bool = true,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.priority = priority
        self.isEnabled = isEnabled
        self.conditionsData = try? JSONEncoder().encode(conditions)
        self.targetTypeRaw = targetType.rawValue
        self.smartFilterData = try? JSONEncoder().encode(smartFilter)
        self.targetAlbumId = targetAlbumId
        self.targetWallpaperId = targetWallpaperId
        self.excludedWallpaperIds = excludedWallpaperIds
        self.rotationIntervalMinutes = rotationIntervalMinutes
        self.shuffleOrder = shuffleOrder
        self.multiScreenModeRaw = multiScreenMode.rawValue
        self.targetScreenName = targetScreenName
        self.scalingModeRaw = scalingMode.rawValue
        self.enforceAspectMatch = enforceAspectMatch
        self.enforceResolutionCheck = enforceResolutionCheck
        self.createdAt = createdAt
    }

    public var conditions: RuleConditionSet {
        get {
            guard let data = conditionsData,
                  let decoded = try? JSONDecoder().decode(RuleConditionSet.self, from: data) else {
                return RuleConditionSet()
            }
            return decoded
        }
        set {
            conditionsData = try? JSONEncoder().encode(newValue)
        }
    }

    public var targetType: RuleTargetType {
        get { RuleTargetType(rawValue: targetTypeRaw) ?? .smartFilter }
        set { targetTypeRaw = newValue.rawValue }
    }

    public var smartFilter: SmartFilterCriteria {
        get {
            guard let data = smartFilterData,
                  let decoded = try? JSONDecoder().decode(SmartFilterCriteria.self, from: data) else {
                return SmartFilterCriteria()
            }
            return decoded
        }
        set {
            smartFilterData = try? JSONEncoder().encode(newValue)
        }
    }

    public var multiScreenMode: MultiScreenDispatchMode {
        get { MultiScreenDispatchMode(rawValue: multiScreenModeRaw) ?? .independentMatch }
        set { multiScreenModeRaw = newValue.rawValue }
    }

    public var scalingMode: WallpaperScalingMode {
        get { WallpaperScalingMode(rawValue: scalingModeRaw) ?? .fill }
        set { scalingModeRaw = newValue.rawValue }
    }
}
