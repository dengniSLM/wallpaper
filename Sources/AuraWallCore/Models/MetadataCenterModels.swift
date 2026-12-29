import Foundation

// MARK: - 跨设备与跨目录复用的单张壁纸附属元数据记录

/// 以纯内容指纹 `contentHash` 为唯一主键的单图附属元数据载体（与文件路径、文件名、修改时间完全解耦）
public struct WallpaperMetadataRecord: Codable, Equatable, Sendable {
    public var contentHash: String
    public var fileSizeBytes: Int64
    public var pixelWidth: Int
    public var pixelHeight: Int
    public var primaryHex: String
    public var paletteHexList: [String]
    public var standardColor: String
    public var brightness: String
    public var warmth: String
    public var styleCategory: String
    /// 剥离了本地路径耦合 `.folder` 标签后的持久标签列表（包含 manual / character / copyright / web / vision）
    public var tags: [WallpaperTagEntry]
    public var isAnalyzed: Bool
    public var isFavorite: Bool
    public var isGlobalBlocked: Bool
    public var contentRating: String?
    public var isRatingManuallyOverridden: Bool?
    public var focalPointX: Double?
    public var focalPointY: Double?
    public var isFocalPointManuallyOverridden: Bool?
    public var sourcePlatform: String
    public var sourcePageUrl: String?
    public var originalImageUrl: String?
    public var originalTitle: String?
    public var authorName: String?
    public var authorId: String?
    public var artworkId: String?
    public var metadataFetched: Bool
    public var clientUpdatedAt: Int64
    public var originDeviceId: String?
    public var serverSeq: Int64?

    public init(
        contentHash: String,
        fileSizeBytes: Int64 = 0,
        pixelWidth: Int = 1920,
        pixelHeight: Int = 1080,
        primaryHex: String = "#2B303C",
        paletteHexList: [String] = ["#2B303C"],
        standardColor: String = StandardColorCategory.gray.rawValue,
        brightness: String = BrightnessLevel.neutral.rawValue,
        warmth: String = WarmthLevel.neutral.rawValue,
        styleCategory: String = WallpaperStyleCategory.other.rawValue,
        tags: [WallpaperTagEntry] = [],
        isAnalyzed: Bool = false,
        isFavorite: Bool = false,
        isGlobalBlocked: Bool = false,
        contentRating: String? = nil,
        isRatingManuallyOverridden: Bool? = nil,
        focalPointX: Double? = nil,
        focalPointY: Double? = nil,
        isFocalPointManuallyOverridden: Bool? = nil,
        sourcePlatform: String = WallpaperSourcePlatform.local.rawValue,
        sourcePageUrl: String? = nil,
        originalImageUrl: String? = nil,
        originalTitle: String? = nil,
        authorName: String? = nil,
        authorId: String? = nil,
        artworkId: String? = nil,
        metadataFetched: Bool = false,
        clientUpdatedAt: Int64 = Self.nowMilliseconds(),
        originDeviceId: String? = nil,
        serverSeq: Int64? = nil
    ) {
        self.contentHash = contentHash.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self.fileSizeBytes = fileSizeBytes
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.primaryHex = primaryHex
        self.paletteHexList = paletteHexList
        self.standardColor = standardColor
        self.brightness = brightness
        self.warmth = warmth
        self.styleCategory = styleCategory
        self.tags = Self.sanitizePortableTags(tags)
        self.isAnalyzed = isAnalyzed
        self.isFavorite = isFavorite
        self.isGlobalBlocked = isGlobalBlocked
        self.contentRating = contentRating
        self.isRatingManuallyOverridden = (isRatingManuallyOverridden == true) ? true : nil
        self.focalPointX = focalPointX.map { max(0.0, min(1.0, $0)) }
        self.focalPointY = focalPointY.map { max(0.0, min(1.0, $0)) }
        self.isFocalPointManuallyOverridden = (isFocalPointManuallyOverridden == true) ? true : nil
        self.sourcePlatform = sourcePlatform
        self.sourcePageUrl = sourcePageUrl
        self.originalImageUrl = originalImageUrl
        self.originalTitle = originalTitle
        self.authorName = authorName
        self.authorId = authorId
        self.artworkId = artworkId
        self.metadataFetched = metadataFetched
        self.clientUpdatedAt = clientUpdatedAt
        self.originDeviceId = originDeviceId
        self.serverSeq = serverSeq
    }

    public static func nowMilliseconds() -> Int64 {
        Int64(Date().timeIntervalSince1970 * 1000.0)
    }

    /// 过滤本地目录耦合的 `.folder` 标签并按名称去重（确保更换目录结构后 `.folder` 标签跟随新子目录动态刷新）
    public static func sanitizePortableTags(_ raw: [WallpaperTagEntry]) -> [WallpaperTagEntry] {
        let nonFolder = raw.filter { $0.source != .folder && !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        return WallpaperItem.deduplicateTags(nonFolder)
    }

    /// 判断某张壁纸是否已拥有值得沉淀/同步的有效附属信息（避免刚扫入未分析的白板记录污染记忆库）
    public static func hasValuableMetadata(_ item: WallpaperItem) -> Bool {
        if item.isAnalyzed || item.isMetadataFetched || item.isFavorite || item.isGlobalBlocked || item.isContentRatingLockedByUser || item.hasEvaluatedContentRating || item.isFocalPointLockedByUser || item.hasEvaluatedFocalPoint {
            return true
        }
        if let artId = item.artworkId, !artId.isEmpty {
            return true
        }
        if item.tags.contains(where: { $0.source != .folder }) {
            return true
        }
        return false
    }

    /// 从当前在库 `WallpaperItem` 提取可跨设备复用的元数据快照
    public static func from(
        item: WallpaperItem,
        contentHash: String,
        deviceId: String,
        updatedAtMs: Int64 = Self.nowMilliseconds()
    ) -> WallpaperMetadataRecord {
        WallpaperMetadataRecord(
            contentHash: contentHash,
            fileSizeBytes: item.fileSizeBytes,
            pixelWidth: item.pixelWidth,
            pixelHeight: item.pixelHeight,
            primaryHex: item.primaryHex,
            paletteHexList: item.paletteHexList,
            standardColor: item.standardColorRaw,
            brightness: item.brightnessRaw,
            warmth: item.warmthRaw,
            styleCategory: item.styleCategoryRaw,
            tags: item.tags,
            isAnalyzed: item.isAnalyzed,
            isFavorite: item.isFavorite,
            isGlobalBlocked: item.isGlobalBlocked,
            contentRating: item.contentRatingRaw,
            isRatingManuallyOverridden: item.isContentRatingLockedByUser ? true : nil,
            focalPointX: item.focalPointX,
            focalPointY: item.focalPointY,
            isFocalPointManuallyOverridden: item.isFocalPointLockedByUser ? true : nil,
            sourcePlatform: item.sourcePlatformRaw,
            sourcePageUrl: item.sourcePageUrl,
            originalImageUrl: item.originalImageUrl,
            originalTitle: item.originalTitle,
            authorName: item.authorName,
            authorId: item.authorId,
            artworkId: item.artworkId,
            metadataFetched: item.isMetadataFetched,
            clientUpdatedAt: updatedAtMs,
            originDeviceId: deviceId
        )
    }

    /// 与服务端严格对称的智能合并规则：最新时间戳优先 (LWW) + 已完成 AI 分析/原站元数据防冲刷保护
    public static func merge(existing: WallpaperMetadataRecord, incoming: WallpaperMetadataRecord) -> WallpaperMetadataRecord {
        var newer: WallpaperMetadataRecord
        let older: WallpaperMetadataRecord

        if incoming.clientUpdatedAt >= existing.clientUpdatedAt {
            newer = incoming
            older = existing
        } else {
            newer = existing
            older = incoming
        }

        newer.tags = sanitizePortableTags(newer.tags)
        let olderTags = sanitizePortableTags(older.tags)

        // 若较新时间戳的记录尚未跑完离线视觉分析，但旧记录已完成分析，无损补齐旧记录的色彩与视觉标签
        if !newer.isAnalyzed && older.isAnalyzed {
            newer.isAnalyzed = true
            newer.pixelWidth = older.pixelWidth
            newer.pixelHeight = older.pixelHeight
            newer.primaryHex = older.primaryHex
            newer.paletteHexList = older.paletteHexList
            newer.standardColor = older.standardColor
            newer.brightness = older.brightness
            newer.warmth = older.warmth
            if newer.styleCategory.isEmpty || newer.styleCategory == WallpaperStyleCategory.other.rawValue {
                newer.styleCategory = older.styleCategory
            }
            newer.tags = orderAndDeduplicatePortableTags(newer.tags + olderTags)
        }

        // 若较新时间戳的记录尚未拉取原站信息，但旧记录已拉取，无损补齐原站作品信息
        if !newer.metadataFetched && older.metadataFetched {
            newer.metadataFetched = true
            if newer.sourcePlatform.isEmpty || newer.sourcePlatform == WallpaperSourcePlatform.local.rawValue {
                newer.sourcePlatform = older.sourcePlatform
            }
            if newer.artworkId == nil { newer.artworkId = older.artworkId }
            if newer.originalTitle == nil { newer.originalTitle = older.originalTitle }
            if newer.authorName == nil { newer.authorName = older.authorName }
            if newer.authorId == nil { newer.authorId = older.authorId }
            if newer.sourcePageUrl == nil { newer.sourcePageUrl = older.sourcePageUrl }
            if newer.originalImageUrl == nil { newer.originalImageUrl = older.originalImageUrl }
            newer.tags = orderAndDeduplicatePortableTags(newer.tags + olderTags)
        } else if let oldArt = older.artworkId, newer.artworkId == nil {
            newer.artworkId = oldArt
            if newer.sourcePlatform == WallpaperSourcePlatform.local.rawValue {
                newer.sourcePlatform = older.sourcePlatform
            }
            if newer.sourcePageUrl == nil { newer.sourcePageUrl = older.sourcePageUrl }
        }

        if let inSeq = incoming.serverSeq, let exSeq = existing.serverSeq {
            newer.serverSeq = max(inSeq, exSeq)
        } else {
            newer.serverSeq = incoming.serverSeq ?? existing.serverSeq
        }

        // 内容分级防冲刷合并：用户手动覆盖优先于自动检测；若新记录尚未评估分级则无损继承旧记录的分级结果
        if newer.isRatingManuallyOverridden != true && older.isRatingManuallyOverridden == true {
            newer.isRatingManuallyOverridden = true
            newer.contentRating = older.contentRating
        } else if (newer.contentRating == nil || newer.contentRating?.isEmpty == true),
                  let oldRating = older.contentRating, !oldRating.isEmpty {
            newer.contentRating = oldRating
        }

        // 视觉焦点防冲刷合并：手动微调锁定的焦点绝对优先；若新记录尚未定焦则无损继承旧记录焦点
        if newer.isFocalPointManuallyOverridden != true && older.isFocalPointManuallyOverridden == true,
           let ox = older.focalPointX, let oy = older.focalPointY {
            newer.isFocalPointManuallyOverridden = true
            newer.focalPointX = ox
            newer.focalPointY = oy
        } else if (newer.focalPointX == nil || newer.focalPointY == nil),
                  let ox = older.focalPointX, let oy = older.focalPointY {
            newer.focalPointX = ox
            newer.focalPointY = oy
        }

        return newer
    }

    /// 将当前元数据记录复原应用到在库 `WallpaperItem`（保留本机当前目录动态生成的 `.folder` 标签）
    /// - Parameter additiveMergeWithLocal: 为 `true` 时对本地已有的手动标签与收藏做并集保护（适用于向已有图库导入外部数据包）
    @discardableResult
    public func apply(to item: WallpaperItem, additiveMergeWithLocal: Bool = false) -> Bool {
        var mutated = false

        if item.contentHash != contentHash {
            item.contentHash = contentHash
            mutated = true
        }

        if isAnalyzed {
            if item.pixelWidth <= 0 || item.pixelHeight <= 0 || !item.isAnalyzed {
                if pixelWidth > 0 && pixelHeight > 0 && (item.pixelWidth != pixelWidth || item.pixelHeight != pixelHeight) {
                    item.pixelWidth = pixelWidth
                    item.pixelHeight = pixelHeight
                    item.aspectCategory = AspectCategory.classify(width: pixelWidth, height: pixelHeight)
                    item.resolutionTier = ResolutionTier.classify(width: pixelWidth, height: pixelHeight)
                    mutated = true
                }
            }
            if item.primaryHex != primaryHex {
                item.primaryHex = primaryHex
                mutated = true
            }
            if !paletteHexList.isEmpty && item.paletteHexList != paletteHexList {
                item.paletteHexList = paletteHexList
                mutated = true
            }
            if let stdColor = StandardColorCategory(rawValue: standardColor), item.standardColor != stdColor {
                item.standardColor = stdColor
                mutated = true
            }
            if let bright = BrightnessLevel(rawValue: brightness), item.brightnessLevel != bright {
                item.brightnessLevel = bright
                mutated = true
            }
            if let warm = WarmthLevel(rawValue: warmth), item.warmthLevel != warm {
                item.warmthLevel = warm
                mutated = true
            }
            if let style = WallpaperStyleCategory(rawValue: styleCategory) {
                if !additiveMergeWithLocal || !item.isAnalyzed || item.styleCategory == .other {
                    if item.styleCategory != style {
                        item.styleCategory = style
                        mutated = true
                    }
                } else if item.styleCategory != style && style != .other {
                    item.styleCategory = style
                    mutated = true
                }
            }
            if !item.isAnalyzed {
                item.isAnalyzed = true
                mutated = true
            }
        } else if let style = WallpaperStyleCategory(rawValue: styleCategory),
                  style != .other,
                  item.styleCategory == .other {
            item.styleCategory = style
            mutated = true
        }

        let targetFav = additiveMergeWithLocal ? (item.isFavorite || isFavorite) : isFavorite
        if item.isFavorite != targetFav {
            item.isFavorite = targetFav
            mutated = true
        }

        let targetBlocked = additiveMergeWithLocal ? (item.isGlobalBlocked || isGlobalBlocked) : isGlobalBlocked
        if item.isGlobalBlocked != targetBlocked {
            item.isGlobalBlocked = targetBlocked
            mutated = true
        }

        // 内容分级复原：保护本地手动覆盖不被外部自动记录冲刷；若记录携带手动覆盖或本地尚未锁定则同步分级
        if let incomingRatingRaw = contentRating,
           let parsedRating = WallpaperContentRating(rawValue: incomingRatingRaw) {
            if isRatingManuallyOverridden == true {
                if !additiveMergeWithLocal || !item.isContentRatingLockedByUser {
                    if item.contentRatingRaw != parsedRating.rawValue || !item.isContentRatingLockedByUser {
                        item.contentRating = parsedRating
                        item.isContentRatingLockedByUser = true
                        mutated = true
                    }
                }
            } else if !item.isContentRatingLockedByUser {
                if additiveMergeWithLocal {
                    if item.contentRatingRaw == nil || (parsedRating == .r18 && item.contentRating != .r18) {
                        item.contentRating = parsedRating
                        mutated = true
                    }
                } else if item.contentRatingRaw != parsedRating.rawValue {
                    item.contentRating = parsedRating
                    mutated = true
                }
            }
        }

        // 视觉焦点复原：保护本地手动锁定不被外部自动焦点覆盖；记录携带手动锁定或本地未锁定时同步焦点
        if let fx = focalPointX, let fy = focalPointY {
            if isFocalPointManuallyOverridden == true {
                if !additiveMergeWithLocal || !item.isFocalPointLockedByUser {
                    let prevPt = item.resolvedFocalPoint
                    let changed = !item.hasEvaluatedFocalPoint ||
                        !item.isFocalPointLockedByUser ||
                        abs(Double(prevPt.x) - fx) >= 0.0005 ||
                        abs(Double(prevPt.y) - fy) >= 0.0005
                    if changed {
                        item.setManualFocalPoint(x: fx, y: fy)
                        mutated = true
                    }
                }
            } else if !item.isFocalPointLockedByUser {
                if !additiveMergeWithLocal || !item.hasEvaluatedFocalPoint {
                    if item.applyDetectedFocalPointIfUnlocked(x: fx, y: fy) {
                        mutated = true
                    }
                }
            }
        }

        if let plat = WallpaperSourcePlatform(rawValue: sourcePlatform),
           plat != .local,
           (item.sourcePlatform == .local || !additiveMergeWithLocal) {
            if item.sourcePlatform != plat {
                item.sourcePlatform = plat
                mutated = true
            }
        }
        if let artId = artworkId, !artId.isEmpty, (item.artworkId == nil || !additiveMergeWithLocal) {
            if item.artworkId != artId {
                item.artworkId = artId
                mutated = true
            }
        }
        if let origTitle = originalTitle, !origTitle.isEmpty, (item.originalTitle == nil || !additiveMergeWithLocal) {
            if item.originalTitle != origTitle {
                item.originalTitle = origTitle
                mutated = true
            }
        }
        if let author = authorName, !author.isEmpty, (item.authorName == nil || !additiveMergeWithLocal) {
            if item.authorName != author {
                item.authorName = author
                mutated = true
            }
        }
        if let uid = authorId, !uid.isEmpty, (item.authorId == nil || !additiveMergeWithLocal) {
            if item.authorId != uid {
                item.authorId = uid
                mutated = true
            }
        }
        if let page = sourcePageUrl, !page.isEmpty, (item.sourcePageUrl == nil || !additiveMergeWithLocal) {
            if item.sourcePageUrl != page {
                item.sourcePageUrl = page
                mutated = true
            }
        }
        if let origImg = originalImageUrl, !origImg.isEmpty, (item.originalImageUrl == nil || !additiveMergeWithLocal) {
            if item.originalImageUrl != origImg {
                item.originalImageUrl = origImg
                mutated = true
            }
        }
        if metadataFetched && !item.isMetadataFetched {
            item.isMetadataFetched = true
            mutated = true
        }

        // 标签合成：100% 保留当前图片所在新目录实时生成的 .folder 标签，融合可移植标签
        let currentFolderTags = item.tags.filter { $0.source == .folder }
        let incomingPortable = Self.sanitizePortableTags(tags)
        let combinedPortable: [WallpaperTagEntry]
        if additiveMergeWithLocal {
            let localPortable = Self.sanitizePortableTags(item.tags)
            combinedPortable = Self.orderAndDeduplicatePortableTags(incomingPortable + localPortable)
        } else {
            combinedPortable = Self.orderAndDeduplicatePortableTags(incomingPortable)
        }

        let manualOnly = combinedPortable.filter { $0.source == .manual }
        let restPortable = combinedPortable.filter { $0.source != .manual }
        let finalTags = WallpaperItem.deduplicateTags(manualOnly + currentFolderTags + restPortable)

        if item.tags != finalTags {
            item.tags = finalTags
            mutated = true
        } else if mutated {
            item.rebuildSearchableText()
        }

        return mutated
    }

    public static func orderAndDeduplicatePortableTags(_ raw: [WallpaperTagEntry]) -> [WallpaperTagEntry] {
        let manuals = raw.filter { $0.source == .manual }
        let chars = raw.filter { $0.source == .character }
        let cops = raw.filter { $0.source == .copyright }
        let webs = raw.filter { $0.source == .web }
        let visions = raw.filter { $0.source == .vision }
        return WallpaperItem.deduplicateTags(manuals + chars + cops + webs + visions)
    }
}

// MARK: - 离线元数据导出包与数据中心 HTTP 同步协议模型

/// 单文件离线导出/导入包结构（`.aurawallmeta.json`，不含任何图片像素数据）
public struct MetadataSnapshotArchive: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var exportedAtMs: Int64
    public var exportedFromDevice: String
    public var recordCount: Int
    public var records: [WallpaperMetadataRecord]

    public init(
        schemaVersion: Int = Self.currentSchemaVersion,
        exportedAtMs: Int64 = WallpaperMetadataRecord.nowMilliseconds(),
        exportedFromDevice: String,
        records: [WallpaperMetadataRecord]
    ) {
        self.schemaVersion = schemaVersion
        self.exportedAtMs = exportedAtMs
        self.exportedFromDevice = exportedFromDevice
        self.recordCount = records.count
        self.records = records
    }
}

/// 面向设置界面的元数据中心运行与同步状态
public enum MetadataCenterSyncState: Equatable, Sendable {
    case localOnly
    case idle
    case testing
    case syncing
    case authFailed(String)
    case offline(String)

    public var badgeTitle: String {
        switch self {
        case .localOnly: return "本地记忆库模式"
        case .idle: return "外部数据中心 · 已同步"
        case .testing: return "正在检测连接..."
        case .syncing: return "正在同步元数据..."
        case .authFailed: return "API Token 鉴权失败"
        case .offline: return "服务端离线 · 本地暂存中"
        }
    }

    public var isBusy: Bool {
        switch self {
        case .testing, .syncing: return true
        default: return false
        }
    }
}

/// 导入快照或远端同步后的汇总统计
public struct MetadataImportSummary: Equatable, Sendable {
    public let totalRecordsInSource: Int
    public let memorizedOrUpdatedCount: Int
    public let appliedToLibraryCount: Int

    public init(totalRecordsInSource: Int, memorizedOrUpdatedCount: Int, appliedToLibraryCount: Int) {
        self.totalRecordsInSource = totalRecordsInSource
        self.memorizedOrUpdatedCount = memorizedOrUpdatedCount
        self.appliedToLibraryCount = appliedToLibraryCount
    }
}

/// 外部自部署服务端 `/api/v1/status` 响应 DTO
public struct MetadataServerStatusDTO: Codable, Equatable, Sendable {
    public let status: String
    public let service: String
    public let version: String
    public let totalRecords: Int64
    public let highSeq: Int64
    public let serverTimeMs: Int64
}

/// 外部自部署服务端 `/api/v1/sync/push` 请求 DTO
public struct MetadataPushRequestDTO: Codable, Sendable {
    public let deviceId: String
    public let deviceName: String
    public let items: [WallpaperMetadataRecord]

    public init(deviceId: String, deviceName: String, items: [WallpaperMetadataRecord]) {
        self.deviceId = deviceId
        self.deviceName = deviceName
        self.items = items
    }
}

/// 外部自部署服务端 `/api/v1/sync/push` 响应 DTO
public struct MetadataPushResponseDTO: Codable, Sendable {
    public let accepted: Int
    public let maxSeq: Int64
    public let totalRecords: Int64
    public let conflicts: [WallpaperMetadataRecord]?
}

/// 外部自部署服务端 `/api/v1/sync/changes` 响应 DTO
public struct MetadataPullResponseDTO: Codable, Sendable {
    public let items: [WallpaperMetadataRecord]
    public let nextSeq: Int64
    public let hasMore: Bool
    public let highSeq: Int64
    public let totalRecords: Int64
}

/// 外部自部署服务端错误响应 DTO
public struct MetadataServerErrorDTO: Codable, Sendable {
    public let code: String
    public let message: String
}

/// 单轮双向增量同步周期报告
public struct MetadataSyncCycleReport: Sendable {
    public let pulledRecords: [WallpaperMetadataRecord]
    public let pushedCount: Int
    public let conflictResolvedRecords: [WallpaperMetadataRecord]
    public let remoteTotalRecords: Int64
    public let latestSeq: Int64
}

/// 元数据中心网络与解析错误
public enum MetadataCenterError: LocalizedError, Equatable, Sendable {
    case invalidServerURL(String)
    case emptyAPIToken
    case unauthorized(String)
    case badRequest(String)
    case serverError(Int, String)
    case invalidArchiveFormat(String)

    public var errorDescription: String? {
        switch self {
        case .invalidServerURL(let raw):
            return "服务端地址格式无效：\(raw)（示例：https://sync.example.com 或 http://192.168.1.10:27185）"
        case .emptyAPIToken:
            return "请先填写自建数据中心的 API Token"
        case .unauthorized(let msg):
            return "鉴权未通过：\(msg)"
        case .badRequest(let msg):
            return "请求参数有误：\(msg)"
        case .serverError(let code, let msg):
            return "服务端响应异常 (HTTP \(code))：\(msg)"
        case .invalidArchiveFormat(let detail):
            return "元数据文件解析失败：\(detail)"
        }
    }
}
