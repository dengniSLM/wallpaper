import Foundation
import CoreGraphics
import ImageIO
import Vision
import AppKit

// MARK: - 重复图片检测配置枚举

/// 重复图片扫描严格度档位
public enum DuplicateScanStrictness: String, CaseIterable, Identifiable, Codable, Sendable {
    case exactOnly = "仅完全相同"
    case smartRecommended = "智能推荐"
    case includeVariants = "包含近似与差分"

    public var id: String { rawValue }

    public var subtitle: String {
        switch self {
        case .exactOnly:
            return "仅匹配字节内容 100% 一致的文件（零误判，适合一键清理跨目录拷贝）"
        case .smartRecommended:
            return "匹配完全相同文件、同源作品多版本及同图高低清/跨格式重压缩副本"
        case .includeVariants:
            return "额外纳入局部裁切版、表情/配色微差分及近似构图（默认不勾选，供人工甄别）"
        }
    }

    public var iconName: String {
        switch self {
        case .exactOnly: return "equal.circle.fill"
        case .smartRecommended: return "sparkles"
        case .includeVariants: return "square.on.square.dashed"
        }
    }
}

/// 当两张壁纸画质完全相同时的存储位置保留偏好
public enum DuplicateStoragePreference: String, CaseIterable, Identifiable, Codable, Sendable {
    case preferExternal = "优先保留外部监听目录"
    case preferManaged = "优先保留托管图库"

    public var id: String { rawValue }

    public var shortLabel: String {
        switch self {
        case .preferExternal: return "同画质留外部目录"
        case .preferManaged: return "同画质留托管库"
        }
    }
}

/// 被合并淘汰的冗余副本物理文件处理策略
public enum DuplicateDisposalPolicy: String, CaseIterable, Identifiable, Codable, Sendable {
    case moveToTrash = "移入系统废纸篓"
    case keepExternalFiles = "保留外部原文件"

    public var id: String { rawValue }

    public var detailDescription: String {
        switch self {
        case .moveToTrash:
            return "将淘汰副本移入 macOS 废纸篓（释放磁盘空间，误操作可随时在废纸篓放回原处）"
        case .keepExternalFiles:
            return "仅清理托管库冗余拷贝，不动外部监听目录磁盘文件（自动记入忽略表防止重扫复活）"
        }
    }
}

// MARK: - 重复图片匹配类型与分组评估模型

/// 重复组匹配成因分类
public enum DuplicateMatchKind: String, Codable, Equatable, Sendable {
    case exactContent = "100% 内容相同"
    case sameArtworkVersion = "同源作品多版本"
    case perceptualHighConfidence = "同图高低清 / 异格式"
    case nearVariantOrCrop = "疑似差分或局部裁切"
    case manualSelection = "手动多选合并"

    /// 是否在批量合并时默认自动勾选（高把握重复默认勾选，疑似差分/裁切默认不勾选防误伤）
    public var defaultCheckedForBatch: Bool {
        switch self {
        case .exactContent, .sameArtworkVersion, .perceptualHighConfidence, .manualSelection:
            return true
        case .nearVariantOrCrop:
            return false
        }
    }

    public var iconName: String {
        switch self {
        case .exactContent: return "checkmark.seal.fill"
        case .sameArtworkVersion: return "link.circle.fill"
        case .perceptualHighConfidence: return "arrow.up.left.and.arrow.down.right.circle.fill"
        case .nearVariantOrCrop: return "exclamationmark.triangle.fill"
        case .manualSelection: return "hand.tap.fill"
        }
    }

    /// 匹配等级权重（用于多成因并查集归组时取最强成因）
    public var strengthRank: Int {
        switch self {
        case .exactContent: return 4
        case .sameArtworkVersion: return 3
        case .perceptualHighConfidence: return 2
        case .nearVariantOrCrop: return 1
        case .manualSelection: return 5
        }
    }
}

/// 跨线程安全的轻量壁纸快照（脱离 SwiftData 主线程约束供后台高速比对）
public struct DuplicateCandidateSnapshot: Sendable, Equatable {
    public let id: UUID
    public let title: String
    public let displayTitle: String
    public let localFileName: String
    public let filePath: String
    public let fileHash: String
    public let fileSizeBytes: Int64
    public let storageType: WallpaperStorageType
    public let sourceFolderId: UUID?
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let primaryHex: String
    public let standardColor: StandardColorCategory
    public let styleCategory: WallpaperStyleCategory
    public let sourcePlatform: WallpaperSourcePlatform
    public let artworkId: String?
    public let sourcePageUrl: String?
    public let originalImageUrl: String?
    public let originalTitle: String?
    public let authorName: String?
    public let authorId: String?
    public let tags: [WallpaperTagEntry]
    public let isFavorite: Bool
    public let createdAt: Date

    public var fileURL: URL {
        URL(fileURLWithPath: filePath)
    }

    public init(
        id: UUID,
        title: String,
        displayTitle: String,
        localFileName: String,
        filePath: String,
        fileHash: String,
        fileSizeBytes: Int64,
        storageType: WallpaperStorageType,
        sourceFolderId: UUID?,
        pixelWidth: Int,
        pixelHeight: Int,
        primaryHex: String,
        standardColor: StandardColorCategory,
        styleCategory: WallpaperStyleCategory,
        sourcePlatform: WallpaperSourcePlatform,
        artworkId: String?,
        sourcePageUrl: String?,
        originalImageUrl: String?,
        originalTitle: String?,
        authorName: String?,
        authorId: String? = nil,
        tags: [WallpaperTagEntry],
        isFavorite: Bool,
        createdAt: Date
    ) {
        self.id = id
        self.title = title
        self.displayTitle = displayTitle
        self.localFileName = localFileName
        self.filePath = filePath
        self.fileHash = fileHash
        self.fileSizeBytes = fileSizeBytes
        self.storageType = storageType
        self.sourceFolderId = sourceFolderId
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.primaryHex = primaryHex
        self.standardColor = standardColor
        self.styleCategory = styleCategory
        self.sourcePlatform = sourcePlatform
        self.artworkId = artworkId
        self.sourcePageUrl = sourcePageUrl
        self.originalImageUrl = originalImageUrl
        self.originalTitle = originalTitle
        self.authorName = authorName
        self.authorId = authorId
        self.tags = tags
        self.isFavorite = isFavorite
        self.createdAt = createdAt
    }

    @MainActor
    public static func from(_ item: WallpaperItem) -> DuplicateCandidateSnapshot {
        DuplicateCandidateSnapshot(
            id: item.id,
            title: item.title,
            displayTitle: item.displayTitle,
            localFileName: item.localFileName,
            filePath: item.filePath,
            fileHash: item.fileHash,
            fileSizeBytes: item.fileSizeBytes,
            storageType: item.storageType,
            sourceFolderId: item.sourceFolderId,
            pixelWidth: item.pixelWidth,
            pixelHeight: item.pixelHeight,
            primaryHex: item.primaryHex,
            standardColor: item.standardColor,
            styleCategory: item.styleCategory,
            sourcePlatform: item.sourcePlatform,
            artworkId: item.artworkId,
            sourcePageUrl: item.sourcePageUrl,
            originalImageUrl: item.originalImageUrl,
            originalTitle: item.originalTitle,
            authorName: item.authorName,
            authorId: item.authorId,
            tags: item.tags,
            isFavorite: item.isFavorite,
            createdAt: item.createdAt
        )
    }
}

/// 组内单张候选壁纸的画质与元数据综合评估结果
public struct DuplicateMemberEvaluation: Identifiable, Equatable, Sendable {
    public var id: UUID { wallpaperId }
    public let wallpaperId: UUID
    public let quality: LocalImageQualitySummary
    public let contentFastHash: String?
    public let storageType: WallpaperStorageType
    public let sourceFolderId: UUID?
    public let tagCount: Int
    public let isFavorite: Bool
    public let hasProvenance: Bool
    public let rankScore: Double

    public init(
        wallpaperId: UUID,
        quality: LocalImageQualitySummary,
        contentFastHash: String?,
        storageType: WallpaperStorageType,
        sourceFolderId: UUID?,
        tagCount: Int,
        isFavorite: Bool,
        hasProvenance: Bool,
        rankScore: Double
    ) {
        self.wallpaperId = wallpaperId
        self.quality = quality
        self.contentFastHash = contentFastHash
        self.storageType = storageType
        self.sourceFolderId = sourceFolderId
        self.tagCount = tagCount
        self.isFavorite = isFavorite
        self.hasProvenance = hasProvenance
        self.rankScore = rankScore
    }
}

/// 单组重复壁纸聚合模型
public struct DuplicateGroup: Identifiable, Equatable, Sendable {
    public let id: String
    public let matchKind: DuplicateMatchKind
    public let similarityPercent: Int
    public let members: [DuplicateMemberEvaluation]
    public let recommendedMasterId: UUID

    public init(
        id: String,
        matchKind: DuplicateMatchKind,
        similarityPercent: Int,
        members: [DuplicateMemberEvaluation],
        recommendedMasterId: UUID
    ) {
        self.id = id
        self.matchKind = matchKind
        self.similarityPercent = similarityPercent
        self.members = members
        self.recommendedMasterId = recommendedMasterId
    }

    /// 计算在指定主图与额外保留集合下，实际待淘汰移除的冗余副本张数
    public func effectiveVictimCount(
        masterId: UUID,
        additionallyKeptIds: Set<UUID> = []
    ) -> Int {
        members.reduce(0) { count, member in
            if member.wallpaperId != masterId && !additionallyKeptIds.contains(member.wallpaperId) {
                return count + 1
            }
            return count
        }
    }

    /// 计算在指定保留主图、额外保留副本与文件处置策略下，合并此组预计可释放的磁盘空间字节数
    public func estimatedReclaimableBytes(
        masterId: UUID,
        additionallyKeptIds: Set<UUID> = [],
        disposalPolicy: DuplicateDisposalPolicy
    ) -> Int64 {
        var bytes: Int64 = 0
        for member in members where member.wallpaperId != masterId && !additionallyKeptIds.contains(member.wallpaperId) {
            switch disposalPolicy {
            case .moveToTrash:
                bytes += max(0, member.quality.fileSizeBytes)
            case .keepExternalFiles:
                if member.storageType == .managed {
                    bytes += max(0, member.quality.fileSizeBytes)
                }
            }
        }
        return bytes
    }

    /// 当用户切换「同画质存储位置偏好」时，零磁盘 IO 即时重算组内成员推荐排序与默认主图
    public func recalculated(
        using snapshotsById: [UUID: DuplicateCandidateSnapshot],
        storagePreference: DuplicateStoragePreference
    ) -> DuplicateGroup {
        var updatedMembers: [DuplicateMemberEvaluation] = members.map { member in
            guard let snap = snapshotsById[member.wallpaperId] else { return member }
            let newScore = DuplicateDetectionService.computeMasterRankScore(
                snapshot: snap,
                quality: member.quality,
                storagePreference: storagePreference
            )
            return DuplicateMemberEvaluation(
                wallpaperId: member.wallpaperId,
                quality: member.quality,
                contentFastHash: member.contentFastHash,
                storageType: member.storageType,
                sourceFolderId: member.sourceFolderId,
                tagCount: member.tagCount,
                isFavorite: member.isFavorite,
                hasProvenance: member.hasProvenance,
                rankScore: newScore
            )
        }
        updatedMembers.sort { lhs, rhs in
            if abs(lhs.rankScore - rhs.rankScore) > 0.001 {
                return lhs.rankScore > rhs.rankScore
            }
            return lhs.wallpaperId.uuidString < rhs.wallpaperId.uuidString
        }
        return DuplicateGroup(
            id: id,
            matchKind: matchKind,
            similarityPercent: similarityPercent,
            members: updatedMembers,
            recommendedMasterId: updatedMembers.first?.wallpaperId ?? recommendedMasterId
        )
    }

    /// 当组内某张壁纸通过「搜原图」完成原位覆盖或元数据补全后，原位刷新该成员的画质评估与推荐主图排序
    public func updatingMember(_ updatedMember: DuplicateMemberEvaluation) -> DuplicateGroup {
        guard members.contains(where: { $0.wallpaperId == updatedMember.wallpaperId }) else {
            return self
        }
        var updatedMembers = members.map { existing in
            existing.wallpaperId == updatedMember.wallpaperId ? updatedMember : existing
        }
        updatedMembers.sort { lhs, rhs in
            if abs(lhs.rankScore - rhs.rankScore) > 0.001 {
                return lhs.rankScore > rhs.rankScore
            }
            return lhs.wallpaperId.uuidString < rhs.wallpaperId.uuidString
        }
        return DuplicateGroup(
            id: id,
            matchKind: matchKind,
            similarityPercent: similarityPercent,
            members: updatedMembers,
            recommendedMasterId: updatedMembers.first?.wallpaperId ?? recommendedMasterId
        )
    }
}

/// 合并操作前向用户展示的无损资产继承收益预览
public struct DuplicateMergePreviewSummary: Equatable, Sendable {
    public let willInheritFavorite: Bool
    public let addedTagNames: [String]
    public let backfilledAuthor: String?
    public let backfilledOriginalTitle: String?
    public let backfilledArtworkId: String?
    public let migratedAlbumNames: [String]
    public let reclaimableBytes: Int64

    public var hasMetadataGain: Bool {
        willInheritFavorite ||
        !addedTagNames.isEmpty ||
        backfilledAuthor != nil ||
        backfilledOriginalTitle != nil ||
        backfilledArtworkId != nil ||
        !migratedAlbumNames.isEmpty
    }
}

// MARK: - 128-bit 双向梯度感知哈希与色彩特征缓存条目

public struct PerceptualImageSignature: Codable, Equatable, Sendable {
    /// 9×8 水平相邻亮度梯度位 (64-bit)
    public let dHashH: UInt64
    /// 8×9 垂直相邻亮度梯度位 (64-bit)
    public let dHashV: UInt64
    /// 采样图平均 RGB 分量 (0...255)
    public let avgR: UInt8
    public let avgG: UInt8
    public let avgB: UInt8
    /// 灰度对比度标准差 (0...128，用于识别极简纯色/低熵平滑渐变，防止低纹理背景误碰)
    public let lumaStdDev: UInt8

    public init(
        dHashH: UInt64,
        dHashV: UInt64,
        avgR: UInt8,
        avgG: UInt8,
        avgB: UInt8,
        lumaStdDev: UInt8
    ) {
        self.dHashH = dHashH
        self.dHashV = dHashV
        self.avgR = avgR
        self.avgG = avgG
        self.avgB = avgB
        self.lumaStdDev = lumaStdDev
    }

    /// 128-bit 双向梯度总汉明距离 (0...128，越小越相似)
    public func hammingDistance128(to other: PerceptualImageSignature) -> Int {
        (dHashH ^ other.dHashH).nonzeroBitCount + (dHashV ^ other.dHashV).nonzeroBitCount
    }

    /// 最大单通道平均色彩偏移 (0...255)
    public func maxChannelColorDelta(to other: PerceptualImageSignature) -> Int {
        let dr = abs(Int(avgR) - Int(other.avgR))
        let dg = abs(Int(avgG) - Int(other.avgG))
        let db = abs(Int(avgB) - Int(other.avgB))
        return max(dr, max(dg, db))
    }

    /// 是否属于超低纹理纯色或极简平滑渐变图
    public var isLowTextureGradient: Bool {
        lumaStdDev < 14 || (dHashH.nonzeroBitCount + dHashV.nonzeroBitCount) < 10
    }
}

// MARK: - 三级漏斗式重复图片检测与评分服务

public actor DuplicateDetectionService {
    public static let shared = DuplicateDetectionService()

    private var signatureCache: [String: PerceptualImageSignature] = [:]
    private var hasLoadedDiskCache: Bool = false

    private var cacheFileURL: URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        let dir = caches.appendingPathComponent("AuraWall", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("PerceptualSignatures_v1.json")
    }

    private init() {}

    // MARK: - 公开工具方法（静态纯函数，便于离线单测直接验证）

    /// 生成顺序无关的稳定图片对忽略键（用于「忽略此组 / 均保留」白名单）
    public static func makeNormalizedPairKey(_ hashOrIdA: String, _ hashOrIdB: String) -> String {
        if hashOrIdA <= hashOrIdB {
            return "\(hashOrIdA)|\(hashOrIdB)"
        } else {
            return "\(hashOrIdB)|\(hashOrIdA)"
        }
    }

    /// 从本地文件名或原图直链中提取多 P 插画集的分页序号（例如 `70695030_p0` -> 0，`70695030_p1` -> 1；单图无分页返回 nil）
    public static func extractArtworkPageIndex(filename: String, originalImageUrl: String? = nil) -> Int? {
        let sources: [String] = [
            (filename as NSString).deletingPathExtension,
            originalImageUrl.flatMap { URL(string: $0)?.deletingPathExtension().lastPathComponent }
        ].compactMap { $0 }

        // 匹配常见多 P 命名规范：_p0, -p1, _p0_master1200, (p2)
        let patterns = [
            #"(?:[_-]p|\(p)(\d{1,3})(?:\)|[_.-]|$)"#
        ]
        for text in sources {
            for pat in patterns {
                if let regex = try? NSRegularExpression(pattern: pat, options: .caseInsensitive),
                   let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                   let r = Range(match.range(at: 1), in: text),
                   let idx = Int(text[r]) {
                    return idx
                }
            }
        }
        return nil
    }

    /// 从 CGImage 提取 128-bit 双向梯度感知签名与色彩统计（耗时 < 0.08ms）
    public static func computePerceptualSignature(from cgImage: CGImage) -> PerceptualImageSignature? {
        // 绘制到 9×9 标准 sRGB 缓冲区，一次性提取 9×8 横向梯度、8×9 纵向梯度、平均 RGB 与亮度标准差
        let gridSize = 9
        let totalCount = gridSize * gridSize
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        var rgba = [UInt8](repeating: 0, count: totalCount * 4)

        guard let ctx = CGContext(
            data: &rgba,
            width: gridSize,
            height: gridSize,
            bitsPerComponent: 8,
            bytesPerRow: gridSize * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }

        ctx.interpolationQuality = .medium
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: gridSize, height: gridSize))

        var luma = [Double](repeating: 0, count: totalCount)
        var rSum = 0
        var gSum = 0
        var bSum = 0
        var lumaSum = 0.0

        for i in 0..<totalCount {
            let offset = i * 4
            let r = Int(rgba[offset])
            let g = Int(rgba[offset + 1])
            let b = Int(rgba[offset + 2])
            rSum += r
            gSum += g
            bSum += b
            // Rec.709 亮度 (0...255)
            let y = 0.2126 * Double(r) + 0.7152 * Double(g) + 0.0722 * Double(b)
            luma[i] = y
            lumaSum += y
        }

        let meanY = lumaSum / Double(totalCount)
        var varianceSum = 0.0
        for y in luma {
            let diff = y - meanY
            varianceSum += diff * diff
        }
        let stdDev = sqrt(varianceSum / Double(totalCount))

        // 1. 9×8 水平相邻亮度比较 (前 8 行，每行 8 对相邻像素 = 64 bits)
        var hashH: UInt64 = 0
        var bitH: UInt64 = 0
        for row in 0..<8 {
            let rowBase = row * gridSize
            for col in 0..<8 {
                if luma[rowBase + col] > luma[rowBase + col + 1] {
                    hashH |= (1 << bitH)
                }
                bitH += 1
            }
        }

        // 2. 8×9 垂直相邻亮度比较 (前 8 列，每列 8 对上下相邻像素 = 64 bits)
        var hashV: UInt64 = 0
        var bitV: UInt64 = 0
        for row in 0..<8 {
            let rowBase = row * gridSize
            let nextRowBase = (row + 1) * gridSize
            for col in 0..<8 {
                if luma[rowBase + col] > luma[nextRowBase + col] {
                    hashV |= (1 << bitV)
                }
                bitV += 1
            }
        }

        let avgR = UInt8(clamping: rSum / totalCount)
        let avgG = UInt8(clamping: gSum / totalCount)
        let avgB = UInt8(clamping: bSum / totalCount)
        let clampedStd = UInt8(clamping: Int(round(min(128.0, stdDev))))

        return PerceptualImageSignature(
            dHashH: hashH,
            dHashV: hashV,
            avgR: avgR,
            avgG: avgG,
            avgB: avgB,
            lumaStdDev: clampedStd
        )
    }

    /// 计算候选壁纸作为「推荐保留主图（Master）」的综合质量与资产评分
    /// 优先级：像素面积（分辨率） >> 64字节魔数真实无损编码 >> 每像素码率 >> 同画质存储位置偏好 >> 收藏与元数据完整度
    public static func computeMasterRankScore(
        snapshot: DuplicateCandidateSnapshot,
        quality: LocalImageQualitySummary,
        storagePreference: DuplicateStoragePreference
    ) -> Double {
        // 1. 像素面积权重（以百万像素为单位，例如 4K = 8.29MP -> 82,944 分；1080P = 2.07MP -> 20,736 分）
        let megapixels = Double(quality.totalPixels) / 1_000_000.0
        let pixelScore = megapixels * 10_000.0

        // 2. 真实编码无损度权重（无损 PNG/VP8L = 3000 分 > HEIC/WebP = 2000 分 > 有损 JPG = 1000 分）
        // 在相同分辨率下，无损编码的 +2000 分绝对碾压任何虚胖有损 JPG 的码率分
        let encodingScore = Double(quality.encoding.qualityRankWeight) * 1_000.0

        // 3. 码率保真度微调分（限制在 0...450 分以内，仅在同分辨率且同编码世代内部区分首发高保真母版 vs 二次高损糊图）
        // 注意：当两张图同为真无损编码（如 PNG vs PNG）且分辨率一致时，压缩率差异不代表画质差异，码率分归零以交由存储位置偏好裁决！
        let bitrateScore: Double
        if quality.encoding.isLossless {
            bitrateScore = 0
        } else {
            bitrateScore = min(450.0, quality.bitsPerPixel * 28.0)
        }

        // 4. 存储位置偏好（+80 分，在同画质或 100% 字节相同时精准决定保留外部目录原位引用还是托管库）
        let matchesPreferredStorage: Bool = {
            switch storagePreference {
            case .preferExternal: return snapshot.storageType == .external
            case .preferManaged: return snapshot.storageType == .managed
            }
        }()
        let storageScore: Double = matchesPreferredStorage ? 80.0 : 0.0

        // 5. 收藏与原站元数据微调兜底（0...35 分，不影响存储位置偏好，但在同存储类型下优先留已收藏或带作品信息的条目）
        var assetBonus: Double = 0
        if snapshot.isFavorite { assetBonus += 15.0 }
        if snapshot.artworkId != nil { assetBonus += 10.0 }
        if snapshot.authorName != nil { assetBonus += 5.0 }
        assetBonus += min(5.0, Double(snapshot.tags.count) * 0.4)

        return pixelScore + encodingScore + bitrateScore + storageScore + assetBonus
    }

    /// 对单张候选壁纸快照即时评估 64 字节魔数真实编码、像素规格与主图推荐分
    public static func evaluateMember(
        from snap: DuplicateCandidateSnapshot,
        storagePreference: DuplicateStoragePreference
    ) -> DuplicateMemberEvaluation {
        let encoding = StorageService.inspectLocalImageEncoding(at: snap.fileURL)
        let quality = LocalImageQualitySummary(
            pixelWidth: snap.pixelWidth,
            pixelHeight: snap.pixelHeight,
            fileSizeBytes: snap.fileSizeBytes,
            encoding: encoding
        )
        let fastHash = (try? StorageService.shared.computeFastFileHash(for: snap.fileURL))?.hash
        let score = computeMasterRankScore(
            snapshot: snap,
            quality: quality,
            storagePreference: storagePreference
        )
        let hasProv = (snap.artworkId != nil || snap.authorName != nil || snap.originalTitle != nil)
        return DuplicateMemberEvaluation(
            wallpaperId: snap.id,
            quality: quality,
            contentFastHash: fastHash,
            storageType: snap.storageType,
            sourceFolderId: snap.sourceFolderId,
            tagCount: snap.tags.count,
            isFavorite: snap.isFavorite,
            hasProvenance: hasProv,
            rankScore: score
        )
    }

    /// 根据给定的多张候选快照（如画廊手动多选），构建单个对比合并组
    public static func buildManualMergeGroup(
        from snapshots: [DuplicateCandidateSnapshot],
        storagePreference: DuplicateStoragePreference
    ) -> DuplicateGroup? {
        guard snapshots.count >= 2 else { return nil }
        var evals: [DuplicateMemberEvaluation] = snapshots.map { snap in
            evaluateMember(from: snap, storagePreference: storagePreference)
        }
        evals.sort { lhs, rhs in
            if abs(lhs.rankScore - rhs.rankScore) > 0.001 {
                return lhs.rankScore > rhs.rankScore
            }
            return lhs.wallpaperId.uuidString < rhs.wallpaperId.uuidString
        }
        let groupId = "manual-" + evals.map(\.wallpaperId.uuidString).sorted().joined(separator: "_")
        return DuplicateGroup(
            id: groupId,
            matchKind: .manualSelection,
            similarityPercent: 100,
            members: evals,
            recommendedMasterId: evals[0].wallpaperId
        )
    }

    // MARK: - 主流程：三级漏斗式全库扫描

    public func scanDuplicates(
        candidates: [DuplicateCandidateSnapshot],
        strictness: DuplicateScanStrictness,
        storagePreference: DuplicateStoragePreference,
        ignoredPairKeys: Set<String>,
        focusWallpaperId: UUID? = nil,
        onProgress: (@Sendable (Int, Int) -> Void)? = nil
    ) async -> [DuplicateGroup] {
        loadDiskSignatureCacheIfNeeded()

        // 0. 严格遵守 CloudStorage 安全红线：仅纳入本地已就绪文件，跳过 SF_DATALESS 仅在线未下载占位项
        let readyItems = candidates.filter { StorageService.shared.isSupportedImageFile($0.fileURL) }
        guard readyItems.count >= 2 else { return [] }

        let count = readyItems.count
        var uf = UnionFind(count: count)
        var pairEdges: [Int64: (kind: DuplicateMatchKind, similarity: Int)] = [:]

        func edgeKey(_ i: Int, _ j: Int) -> Int64 {
            let a = Int64(min(i, j))
            let b = Int64(max(i, j))
            return (a << 32) | b
        }

        func isPairIgnored(_ i: Int, _ j: Int, contentHashes: [String?]) -> Bool {
            let a = readyItems[i]
            let b = readyItems[j]
            if ignoredPairKeys.contains(Self.makeNormalizedPairKey(a.fileHash, b.fileHash)) {
                return true
            }
            if ignoredPairKeys.contains(Self.makeNormalizedPairKey(a.id.uuidString, b.id.uuidString)) {
                return true
            }
            if let chA = contentHashes[i], let chB = contentHashes[j],
               ignoredPairKeys.contains(Self.makeNormalizedPairKey(chA, chB)) {
                return true
            }
            return false
        }

        func linkPair(_ i: Int, _ j: Int, kind: DuplicateMatchKind, similarity: Int, contentHashes: [String?]) {
            guard i != j else { return }
            guard !isPairIgnored(i, j, contentHashes: contentHashes) else { return }
            uf.union(i, j)
            let key = edgeKey(i, j)
            if let existing = pairEdges[key] {
                if kind.strengthRank > existing.kind.strengthRank ||
                   (kind.strengthRank == existing.kind.strengthRank && similarity > existing.similarity) {
                    pairEdges[key] = (kind, similarity)
                }
            } else {
                pairEdges[key] = (kind, similarity)
            }
        }

        // =========================================================================
        // Level 1: 精确内容一致检测（按 fileSizeBytes O(1) 分桶剪枝 -> 仅等大小文件计算快速内容哈希）
        // =========================================================================
        var contentHashes = [String?](repeating: nil, count: count)
        var indicesBySize: [Int64: [Int]] = [:]
        indicesBySize.reserveCapacity(count)

        for (idx, item) in readyItems.enumerated() {
            // 托管图库自身的 fileHash 本身就是 computeFastFileHash
            if item.storageType == .managed && !item.fileHash.hasPrefix("ext:") {
                contentHashes[idx] = item.fileHash
            }
            indicesBySize[item.fileSizeBytes, default: []].append(idx)
        }

        var hashBuckets: [String: [Int]] = [:]
        for (_, bucket) in indicesBySize where bucket.count >= 2 {
            for idx in bucket {
                if contentHashes[idx] == nil {
                    contentHashes[idx] = (try? StorageService.shared.computeFastFileHash(for: readyItems[idx].fileURL))?.hash
                }
                if let h = contentHashes[idx] {
                    hashBuckets[h, default: []].append(idx)
                }
            }
        }

        for (_, sameHashIndices) in hashBuckets where sameHashIndices.count >= 2 {
            let anchor = sameHashIndices[0]
            for other in sameHashIndices.dropFirst() {
                linkPair(anchor, other, kind: .exactContent, similarity: 100, contentHashes: contentHashes)
            }
        }

        // 若用户仅要求「100% 完全相同」档位，无需执行视觉感知哈希，直接极速组装返回！
        if strictness == .exactOnly {
            onProgress?(count, count)
            return assembleGroups(
                readyItems: readyItems,
                contentHashes: contentHashes,
                uf: &uf,
                pairEdges: pairEdges,
                storagePreference: storagePreference,
                focusWallpaperId: focusWallpaperId
            )
        }

        // =========================================================================
        // Level 2: 同源作品匹配（平台 + Artwork ID + 多 P 分页序号与画幅长宽比双重防误伤）
        // =========================================================================
        var artworkBuckets: [String: [Int]] = [:]
        for (idx, item) in readyItems.enumerated() {
            guard item.sourcePlatform != .local,
                  let rawArtId = item.artworkId?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !rawArtId.isEmpty else {
                continue
            }
            let key = "\(item.sourcePlatform.rawValue):\(rawArtId.lowercased())"
            artworkBuckets[key, default: []].append(idx)
        }

        let pageIndices: [Int?] = readyItems.map {
            Self.extractArtworkPageIndex(filename: $0.localFileName, originalImageUrl: $0.originalImageUrl)
        }

        for (_, indices) in artworkBuckets where indices.count >= 2 {
            for aPos in 0..<indices.count {
                for bPos in (aPos + 1)..<indices.count {
                    let i = indices[aPos]
                    let j = indices[bPos]
                    if uf.connected(i, j) { continue }

                    // 多 P 护栏 1：若两张图明确带有不同页码（如 _p0 vs _p1），属于同作品集的不同插画页，跳过！
                    if let pA = pageIndices[i], let pB = pageIndices[j], pA != pB {
                        continue
                    }

                    // 多 P 护栏 2：若其中一张缺失页码标记，用长宽比一致性防止把同作品横图 p0 与竖图 p1 误绑
                    let ratioA = Double(readyItems[i].pixelWidth) / Double(max(1, readyItems[i].pixelHeight))
                    let ratioB = Double(readyItems[j].pixelWidth) / Double(max(1, readyItems[j].pixelHeight))
                    let relativeRatioDiff = abs(ratioA - ratioB) / max(0.1, min(ratioA, ratioB))

                    if let pA = pageIndices[i], let pB = pageIndices[j], pA == pB, relativeRatioDiff <= 0.06 {
                        linkPair(i, j, kind: .sameArtworkVersion, similarity: 99, contentHashes: contentHashes)
                    } else if pageIndices[i] == nil && pageIndices[j] == nil && relativeRatioDiff <= 0.045 {
                        // 对于无页码后缀的同 ArtworkID（如 Wallhaven / Konachan 单图作品，或未标 p 的 Pixiv 图），稍后也会结合感知签名核验
                        let sigA = await signature(for: readyItems[i])
                        let sigB = await signature(for: readyItems[j])
                        if let sA = sigA, let sB = sigB {
                            let dist = sA.hammingDistance128(to: sB)
                            if dist <= 22 {
                                linkPair(i, j, kind: .sameArtworkVersion, similarity: max(92, 100 - dist / 2), contentHashes: contentHashes)
                            }
                        } else {
                            linkPair(i, j, kind: .sameArtworkVersion, similarity: 98, contentHashes: contentHashes)
                        }
                    }
                }
            }
        }

        // =========================================================================
        // Level 3: 128-bit 双向梯度感知签名 + Apple Vision 特征向量二次精校
        // =========================================================================
        var signatures = [PerceptualImageSignature?](repeating: nil, count: count)
        var cacheDirty = false

        // 批量并发提取未命中的感知签名（优先读已预热的几 KB 缩略图，零原图解码）
        let uncachedIndices = readyItems.indices.filter { signatureCache[readyItems[$0].fileHash] == nil }
        for idx in readyItems.indices {
            if let cached = signatureCache[readyItems[idx].fileHash] {
                signatures[idx] = cached
            }
        }

        if !uncachedIndices.isEmpty {
            let chunkSize = 32
            var processed = count - uncachedIndices.count
            onProgress?(processed, count)

            var cursor = 0
            while cursor < uncachedIndices.count {
                if Task.isCancelled { return [] }
                let end = min(cursor + chunkSize, uncachedIndices.count)
                let slice = Array(uncachedIndices[cursor..<end])
                cursor = end

                let computedSlice: [(Int, PerceptualImageSignature?)] = await withTaskGroup(
                    of: (Int, PerceptualImageSignature?).self
                ) { group in
                    for idx in slice {
                        let snap = readyItems[idx]
                        group.addTask {
                            let sig = Self.loadOrComputeSignatureOffActor(for: snap)
                            return (idx, sig)
                        }
                    }
                    var local: [(Int, PerceptualImageSignature?)] = []
                    local.reserveCapacity(slice.count)
                    for await pair in group {
                        local.append(pair)
                    }
                    return local
                }

                for (idx, maybeSig) in computedSlice {
                    if let sig = maybeSig {
                        signatures[idx] = sig
                        signatureCache[readyItems[idx].fileHash] = sig
                        cacheDirty = true
                    }
                }
                processed += slice.count
                onProgress?(min(count, processed), count)
            }
        } else {
            onProgress?(count, count)
        }

        if cacheDirty {
            persistDiskSignatureCache()
        }

        // 两两快速位运算初筛 + 边界候选对收集
        struct VisionVerifyCandidate {
            let i: Int
            let j: Int
            let hamming128: Int
            let ratioDiff: Double
        }
        var visionCandidates: [VisionVerifyCandidate] = []

        let aspectRatios: [Double] = readyItems.map {
            Double($0.pixelWidth) / Double(max(1, $0.pixelHeight))
        }

        for i in 0..<count {
            guard let sigA = signatures[i] else { continue }
            let ratioA = aspectRatios[i]
            let lowTexA = sigA.isLowTextureGradient

            for j in (i + 1)..<count {
                if uf.connected(i, j) { continue }
                // 若明确属于同一作品的不同分页（_p0 vs _p1），尊重画师分集，除非字节 100% 相同否则不强行合并
                if readyItems[i].artworkId != nil,
                   readyItems[i].artworkId == readyItems[j].artworkId,
                   readyItems[i].sourcePlatform == readyItems[j].sourcePlatform,
                   let pA = pageIndices[i], let pB = pageIndices[j], pA != pB {
                    continue
                }

                guard let sigB = signatures[j] else { continue }
                let ratioB = aspectRatios[j]
                let relRatioDiff = abs(ratioA - ratioB) / max(0.1, min(ratioA, ratioB))

                // 比例预筛：智能推荐档仅比对画幅比例一致（容差 ≤ 4.5%，兼容四舍五入缩放如 1920x1080 vs 3840x2160 / 1366x768）；
                // 包含近似与差分档放宽至 32% 以捕捉局部裁切版（如 16:9 裁切自 16:10 / 4:3）
                let maxAllowedRatioDiff = (strictness == .includeVariants) ? 0.32 : 0.045
                if relRatioDiff > maxAllowedRatioDiff {
                    continue
                }

                let hamming = sigA.hammingDistance128(to: sigB)
                let colorDelta = sigA.maxChannelColorDelta(to: sigB)
                let eitherLowTex = (lowTexA || sigB.isLowTextureGradient)

                if relRatioDiff <= 0.045 {
                    if !eitherLowTex && hamming <= 6 && colorDelta <= 14 {
                        // 极高把握：同构图缩放或 PNG vs 有损 JPG 重压缩，无需耗费 Vision 推理直接确认
                        let sim = max(95, 100 - (hamming / 2))
                        linkPair(i, j, kind: .perceptualHighConfidence, similarity: sim, contentHashes: contentHashes)
                    } else if hamming <= (eitherLowTex ? 6 : 14) && colorDelta <= (eitherLowTex ? 8 : 24) {
                        // 边界高相似候选：交给 Apple Vision FeaturePrint 深度特征距离做零误报二次核验
                        visionCandidates.append(VisionVerifyCandidate(i: i, j: j, hamming128: hamming, ratioDiff: relRatioDiff))
                    } else if strictness == .includeVariants && !eitherLowTex && hamming <= 24 && colorDelta <= 42 {
                        // 近似/表情或配色微差分候选
                        visionCandidates.append(VisionVerifyCandidate(i: i, j: j, hamming128: hamming, ratioDiff: relRatioDiff))
                    }
                } else if strictness == .includeVariants && !eitherLowTex {
                    // 跨比例局部裁切候选（优先在色彩相近或同画师/同色系内交由 Vision CNN 特征核验）
                    let sameAuthor = (readyItems[i].authorName != nil && readyItems[i].authorName == readyItems[j].authorName)
                    let maxCropHamming = sameAuthor ? 38 : 24
                    if hamming <= maxCropHamming && colorDelta <= 36 {
                        visionCandidates.append(VisionVerifyCandidate(i: i, j: j, hamming128: hamming, ratioDiff: relRatioDiff))
                    }
                }
            }
        }

        // 对筛选出的少量边界对按需提取 Vision FeaturePrint 精校（封顶最多校验最接近的前 240 对，保障大库秒级响应）
        if !visionCandidates.isEmpty {
            visionCandidates.sort { $0.hamming128 < $1.hamming128 }
            let cappedCandidates = Array(visionCandidates.prefix(240))
            var neededFeatureIndices = Set<Int>()
            for c in cappedCandidates {
                neededFeatureIndices.insert(c.i)
                neededFeatureIndices.insert(c.j)
            }

            var featurePrints: [Int: VNFeaturePrintObservation] = [:]
            for idx in neededFeatureIndices {
                if Task.isCancelled { return [] }
                if let fp = Self.computeVisionFeaturePrint(for: readyItems[idx]) {
                    featurePrints[idx] = fp
                }
            }

            for cand in cappedCandidates {
                if uf.connected(cand.i, cand.j) { continue }
                if let fpA = featurePrints[cand.i], let fpB = featurePrints[cand.j] {
                    var distance: Float = 999
                    if (try? fpA.computeDistance(&distance, to: fpB)) != nil {
                        // macOS 14+ VNFeaturePrintObservation 归一化欧氏距离参考：
                        // 同一张图不同压缩/分辨率通常 distance <= 0.16（旧版非归一化范围约 <= 5.5，此处按小距离阈值与相对汉明联合判定）
                        // 我们通过自身范数自适应兼容不同 macOS 修订版的 FeaturePrint 量纲
                        let isHighConfidenceSameImage = Self.isFeaturePrintSameImage(
                            distance: distance,
                            hamming128: cand.hamming128,
                            ratioDiff: cand.ratioDiff
                        )
                        let isNearVariant = (strictness == .includeVariants) && Self.isFeaturePrintNearVariant(
                            distance: distance,
                            hamming128: cand.hamming128
                        )

                        if isHighConfidenceSameImage {
                            let sim = max(92, min(99, 100 - cand.hamming128 / 2))
                            linkPair(cand.i, cand.j, kind: .perceptualHighConfidence, similarity: sim, contentHashes: contentHashes)
                        } else if isNearVariant {
                            let sim = max(82, min(94, 96 - cand.hamming128 / 2))
                            linkPair(cand.i, cand.j, kind: .nearVariantOrCrop, similarity: sim, contentHashes: contentHashes)
                        }
                    }
                } else if cand.ratioDiff <= 0.03 && cand.hamming128 <= 8 {
                    // Vision 在极端沙盒不可用时的安全降级
                    linkPair(cand.i, cand.j, kind: .perceptualHighConfidence, similarity: 95, contentHashes: contentHashes)
                }
            }
        }

        return assembleGroups(
            readyItems: readyItems,
            contentHashes: contentHashes,
            uf: &uf,
            pairEdges: pairEdges,
            storagePreference: storagePreference,
            focusWallpaperId: focusWallpaperId
        )
    }

    // MARK: - 合并收益预览纯函数（供工作台卡片与多选合并弹窗实时渲染）

    @MainActor
    public static func previewMergeGain(
        group: DuplicateGroup,
        selectedMasterId: UUID,
        additionallyKeptIds: Set<UUID> = [],
        wallpapersById: [UUID: WallpaperItem],
        albums: [AlbumItem],
        disposalPolicy: DuplicateDisposalPolicy
    ) -> DuplicateMergePreviewSummary {
        guard let master = wallpapersById[selectedMasterId] else {
            return DuplicateMergePreviewSummary(
                willInheritFavorite: false,
                addedTagNames: [],
                backfilledAuthor: nil,
                backfilledOriginalTitle: nil,
                backfilledArtworkId: nil,
                migratedAlbumNames: [],
                reclaimableBytes: 0
            )
        }

        let victims = group.members
            .map(\.wallpaperId)
            .filter { $0 != selectedMasterId && !additionallyKeptIds.contains($0) }
            .compactMap { wallpapersById[$0] }

        let willInheritFav = !master.isFavorite && victims.contains(where: \.isFavorite)

        let existingLowerTags = Set(master.tags.map { $0.name.lowercased() })
        var newTags: [String] = []
        var seenNew = Set<String>()
        for v in victims {
            for t in v.tags where !t.name.isEmpty {
                let lower = t.name.lowercased()
                if !existingLowerTags.contains(lower) && !seenNew.contains(lower) {
                    seenNew.insert(lower)
                    newTags.append(t.name)
                }
            }
        }

        let backfilledAuthor: String? = {
            if let cur = master.authorName, !cur.isEmpty { return nil }
            return victims.compactMap(\.authorName).first(where: { !$0.isEmpty })
        }()

        let backfilledOrigTitle: String? = {
            if let cur = master.originalTitle, !cur.isEmpty { return nil }
            return victims.compactMap(\.originalTitle).first(where: { !$0.isEmpty })
        }()

        let backfilledArtId: String? = {
            if let cur = master.artworkId, !cur.isEmpty { return nil }
            return victims.compactMap(\.artworkId).first(where: { !$0.isEmpty })
        }()

        let victimIdSet = Set(victims.map(\.id))
        var migratedAlbums: [String] = []
        for album in albums {
            let hasMaster = album.wallpaperIds.contains(master.id)
            let hasVictim = album.wallpaperIds.contains(where: { victimIdSet.contains($0) })
            if !hasMaster && hasVictim {
                migratedAlbums.append(album.name)
            }
        }

        let reclaimBytes = group.estimatedReclaimableBytes(
            masterId: selectedMasterId,
            additionallyKeptIds: additionallyKeptIds,
            disposalPolicy: disposalPolicy
        )

        return DuplicateMergePreviewSummary(
            willInheritFavorite: willInheritFav,
            addedTagNames: newTags,
            backfilledAuthor: backfilledAuthor,
            backfilledOriginalTitle: backfilledOrigTitle,
            backfilledArtworkId: backfilledArtId,
            migratedAlbumNames: migratedAlbums,
            reclaimableBytes: reclaimBytes
        )
    }

    // MARK: - 内部辅助实现

    private func signature(for snap: DuplicateCandidateSnapshot) async -> PerceptualImageSignature? {
        if let cached = signatureCache[snap.fileHash] {
            return cached
        }
        if let computed = Self.loadOrComputeSignatureOffActor(for: snap) {
            signatureCache[snap.fileHash] = computed
            return computed
        }
        return nil
    }

    private nonisolated static func loadOrComputeSignatureOffActor(
        for snap: DuplicateCandidateSnapshot
    ) -> PerceptualImageSignature? {
        if let cg = loadFastSampleCGImage(for: snap, maxPixelSize: 64) {
            return computePerceptualSignature(from: cg)
        }
        return nil
    }

    /// 优先从已预热的磁盘缩略图缓存读取小图，未命中时使用 ImageIO 硬件一步降采样（零 4K/8K 原图解码）
    private nonisolated static func loadFastSampleCGImage(
        for snap: DuplicateCandidateSnapshot,
        maxPixelSize: Int
    ) -> CGImage? {
        let thumbDiskURL = StorageService.shared.thumbnailCacheDirectory
            .appendingPathComponent("\(snap.fileHash)_grid.jpg")
        let targetURL = FileManager.default.fileExists(atPath: thumbDiskURL.path) ? thumbDiskURL : snap.fileURL

        let srcOpts: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let src = CGImageSourceCreateWithURL(targetURL as CFURL, srcOpts as CFDictionary) else {
            return nil
        }
        let thumbOpts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, thumbOpts as CFDictionary)
    }

    private nonisolated static func computeVisionFeaturePrint(
        for snap: DuplicateCandidateSnapshot
    ) -> VNFeaturePrintObservation? {
        guard let cg = loadFastSampleCGImage(for: snap, maxPixelSize: 299) else { return nil }
        let req = VNGenerateImageFeaturePrintRequest()
        let handler = VNImageRequestHandler(cgImage: cg, options: [:])
        do {
            try handler.perform([req])
            return req.results?.first as? VNFeaturePrintObservation
        } catch {
            return nil
        }
    }

    /// 自适应兼容 macOS 14+ 归一化特征距离 (0...2) 与旧修订版欧氏距离 (0...30) 的高把握同图判定
    private nonisolated static func isFeaturePrintSameImage(
        distance: Float,
        hamming128: Int,
        ratioDiff: Double
    ) -> Bool {
        guard ratioDiff <= 0.045 else { return false }
        // macOS Sonoma / Sequoia Revision 2 特征向量已做 L2 归一化，同图距离一般在 0.0 ~ 0.24 之间，不同图 > 0.42
        if distance <= 0.23 && hamming128 <= 14 {
            return true
        }
        // 兼容若系统退回 Revision 1（未归一化范围约 0 ~ 25，同图 < 5.2）且 dHash 极近的情况
        if distance > 1.5 && distance <= 4.8 && hamming128 <= 9 {
            return true
        }
        return false
    }

    /// 疑似差分图或局部裁切版判定
    private nonisolated static func isFeaturePrintNearVariant(
        distance: Float,
        hamming128: Int
    ) -> Bool {
        if distance <= 0.36 && hamming128 <= 38 {
            return true
        }
        if distance > 1.5 && distance <= 8.2 && hamming128 <= 22 {
            return true
        }
        return false
    }

    private func assembleGroups(
        readyItems: [DuplicateCandidateSnapshot],
        contentHashes: [String?],
        uf: inout UnionFind,
        pairEdges: [Int64: (kind: DuplicateMatchKind, similarity: Int)],
        storagePreference: DuplicateStoragePreference,
        focusWallpaperId: UUID?
    ) -> [DuplicateGroup] {
        var componentIndices: [Int: [Int]] = [:]
        for idx in readyItems.indices {
            let root = uf.find(idx)
            componentIndices[root, default: []].append(idx)
        }

        var groups: [DuplicateGroup] = []
        for (_, memberIdxList) in componentIndices where memberIdxList.count >= 2 {
            if let focusId = focusWallpaperId,
               !memberIdxList.contains(where: { readyItems[$0].id == focusId }) {
                continue
            }

            // 统计该连通组内的主导匹配类型与最高/平均相似度
            var bestKind: DuplicateMatchKind = .nearVariantOrCrop
            var bestSimilarity: Int = 85
            var foundEdge = false

            for a in 0..<memberIdxList.count {
                for b in (a + 1)..<memberIdxList.count {
                    let i = min(memberIdxList[a], memberIdxList[b])
                    let j = max(memberIdxList[a], memberIdxList[b])
                    let key = (Int64(i) << 32) | Int64(j)
                    if let edge = pairEdges[key] {
                        if !foundEdge || edge.kind.strengthRank < bestKind.strengthRank {
                            // 若组内包含了一条较弱的近似边，按保守原则提示最需要注意的等级；若全为 exact 则为 exact
                            bestKind = edge.kind
                            bestSimilarity = edge.similarity
                            foundEdge = true
                        } else if edge.kind.strengthRank == bestKind.strengthRank {
                            bestSimilarity = min(bestSimilarity, edge.similarity)
                        }
                    }
                }
            }

            var evals: [DuplicateMemberEvaluation] = []
            evals.reserveCapacity(memberIdxList.count)

            for idx in memberIdxList {
                let snap = readyItems[idx]
                let encoding = StorageService.inspectLocalImageEncoding(at: snap.fileURL)
                let quality = LocalImageQualitySummary(
                    pixelWidth: snap.pixelWidth,
                    pixelHeight: snap.pixelHeight,
                    fileSizeBytes: snap.fileSizeBytes,
                    encoding: encoding
                )
                let score = Self.computeMasterRankScore(
                    snapshot: snap,
                    quality: quality,
                    storagePreference: storagePreference
                )
                let hasProv = (snap.artworkId != nil || snap.authorName != nil || snap.originalTitle != nil)
                evals.append(DuplicateMemberEvaluation(
                    wallpaperId: snap.id,
                    quality: quality,
                    contentFastHash: contentHashes[idx],
                    storageType: snap.storageType,
                    sourceFolderId: snap.sourceFolderId,
                    tagCount: snap.tags.count,
                    isFavorite: snap.isFavorite,
                    hasProvenance: hasProv,
                    rankScore: score
                ))
            }

            evals.sort { lhs, rhs in
                if abs(lhs.rankScore - rhs.rankScore) > 0.001 {
                    return lhs.rankScore > rhs.rankScore
                }
                return lhs.wallpaperId.uuidString < rhs.wallpaperId.uuidString
            }

            let stableGroupId = evals.map(\.wallpaperId.uuidString).sorted().joined(separator: "_")
            groups.append(DuplicateGroup(
                id: stableGroupId,
                matchKind: bestKind,
                similarityPercent: bestSimilarity,
                members: evals,
                recommendedMasterId: evals[0].wallpaperId
            ))
        }

        // 排序规则：高把握精确重复排最前 -> 可释放空间更大者排前 -> 组 ID 稳定兜底
        groups.sort { lhs, rhs in
            if lhs.matchKind.strengthRank != rhs.matchKind.strengthRank {
                return lhs.matchKind.strengthRank > rhs.matchKind.strengthRank
            }
            let lhsBytes = lhs.estimatedReclaimableBytes(masterId: lhs.recommendedMasterId, disposalPolicy: .moveToTrash)
            let rhsBytes = rhs.estimatedReclaimableBytes(masterId: rhs.recommendedMasterId, disposalPolicy: .moveToTrash)
            if lhsBytes != rhsBytes {
                return lhsBytes > rhsBytes
            }
            return lhs.id < rhs.id
        }

        return groups
    }

    private func loadDiskSignatureCacheIfNeeded() {
        guard !hasLoadedDiskCache else { return }
        hasLoadedDiskCache = true
        guard let data = try? Data(contentsOf: cacheFileURL),
              let decoded = try? JSONDecoder().decode([String: PerceptualImageSignature].self, from: data) else {
            return
        }
        signatureCache = decoded
    }

    private func persistDiskSignatureCache() {
        guard let data = try? JSONEncoder().encode(signatureCache) else { return }
        try? data.write(to: cacheFileURL, options: .atomic)
    }

    public func invalidateCachedSignature(for fileHash: String) {
        loadDiskSignatureCacheIfNeeded()
        if signatureCache.removeValue(forKey: fileHash) != nil {
            persistDiskSignatureCache()
        }
    }

    public func clearAllCachedSignatures() {
        signatureCache.removeAll()
        hasLoadedDiskCache = true
        try? FileManager.default.removeItem(at: cacheFileURL)
    }

    // MARK: - 面向灵感推荐系统的本地图库视觉感知签名快照与同图判定接口

    public struct VisualDedupAnchor: Codable, Equatable, Sendable {
        public let signature: PerceptualImageSignature
        public let aspectRatio: Double

        public init(signature: PerceptualImageSignature, aspectRatio: Double) {
            self.signature = signature
            self.aspectRatio = aspectRatio
        }
    }

    /// 判定两张图片的 128-bit 感知签名与长宽比是否属于同一张原画（涵盖跨图站重发、不同上传者超分放大、重压缩及轻度桌面比例裁边副本）
    public nonisolated static func isVisuallyDuplicateImage(
        _ sigA: PerceptualImageSignature,
        aspectRatioA: Double,
        _ sigB: PerceptualImageSignature,
        aspectRatioB: Double
    ) -> Bool {
        let minRatio = max(0.1, min(aspectRatioA, aspectRatioB))
        let ratioDiff = abs(aspectRatioA - aspectRatioB) / minRatio
        guard ratioDiff <= 0.30 else { return false }

        let hamming = sigA.hammingDistance128(to: sigB)
        let colorDelta = sigA.maxChannelColorDelta(to: sigB)

        if sigA.isLowTextureGradient || sigB.isLowTextureGradient {
            return ratioDiff <= 0.09 && hamming <= 6 && colorDelta <= 12
        }
        // 标准同画幅（含超分放大与轻微去黑边）
        if ratioDiff <= 0.12 {
            return hamming <= 20 && colorDelta <= 28
        }
        // 轻度桌面比例裁边（如 3:2 / 4:3 原画与本地已存的 16:9 桌面裁切版，要求更高梯度吻合度防误伤）
        return hamming <= 13 && colorDelta <= 20
    }

    /// 快速收集本地图库已拥有壁纸的视觉感知签名集合（优先直读内存/磁盘签名缓存与已预热小缩略图，跳过云盘未下载文件）
    public func collectLibraryVisualAnchors(
        for items: [(fileURL: URL, fileHash: String, aspectRatio: Double)]
    ) async -> [VisualDedupAnchor] {
        loadDiskSignatureCacheIfNeeded()
        guard !items.isEmpty else { return [] }

        var anchors: [VisualDedupAnchor] = []
        anchors.reserveCapacity(items.count)
        var uncached: [(fileURL: URL, fileHash: String, aspectRatio: Double)] = []

        for entry in items {
            if let hit = signatureCache[entry.fileHash] {
                anchors.append(VisualDedupAnchor(signature: hit, aspectRatio: entry.aspectRatio))
            } else {
                uncached.append(entry)
            }
        }

        if !uncached.isEmpty {
            var dirty = false
            // 全量分批（每批 64 张控制峰值内存）覆盖整个本地图库（无数量截断，算完一次持久化至磁盘缓存，后续全库毫秒级直出）
            let chunkSize = 64
            var cursor = 0
            while cursor < uncached.count {
                if Task.isCancelled { break }
                let end = min(cursor + chunkSize, uncached.count)
                let batchSlice = Array(uncached[cursor..<end])
                cursor = end

                let computed: [(String, Double, PerceptualImageSignature?)] = await withTaskGroup(
                    of: (String, Double, PerceptualImageSignature?).self
                ) { group in
                    for item in batchSlice {
                        group.addTask {
                            let thumbDiskURL = StorageService.shared.thumbnailCacheDirectory
                                .appendingPathComponent("\(item.fileHash)_grid.jpg")
                            let sourceURL: URL? = {
                                if FileManager.default.fileExists(atPath: thumbDiskURL.path) {
                                    return thumbDiskURL
                                }
                                if StorageService.shared.isSupportedImageFile(item.fileURL) {
                                    return item.fileURL
                                }
                                return nil
                            }()
                            guard let validURL = sourceURL else {
                                return (item.fileHash, item.aspectRatio, nil)
                            }
                            let srcOpts: [CFString: Any] = [kCGImageSourceShouldCache: false]
                            guard let src = CGImageSourceCreateWithURL(validURL as CFURL, srcOpts as CFDictionary),
                                  let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                                      kCGImageSourceCreateThumbnailFromImageAlways: true,
                                      kCGImageSourceCreateThumbnailWithTransform: true,
                                      kCGImageSourceShouldCacheImmediately: true,
                                      kCGImageSourceThumbnailMaxPixelSize: 64
                                  ] as CFDictionary) else {
                                return (item.fileHash, item.aspectRatio, nil)
                            }
                            let sig = Self.computePerceptualSignature(from: cg)
                            return (item.fileHash, item.aspectRatio, sig)
                        }
                    }
                    var list: [(String, Double, PerceptualImageSignature?)] = []
                    list.reserveCapacity(batchSlice.count)
                    for await res in group {
                        list.append(res)
                    }
                    return list
                }

                for (fHash, ratio, maybeSig) in computed {
                    if let sig = maybeSig {
                        signatureCache[fHash] = sig
                        anchors.append(VisualDedupAnchor(signature: sig, aspectRatio: ratio))
                        dirty = true
                    }
                }
            }
            if dirty {
                persistDiskSignatureCache()
            }
        }

        return anchors
    }
}

// MARK: - 轻量路径压缩并查集

private struct UnionFind {
    private var parent: [Int]
    private var rank: [Int]

    init(count: Int) {
        let safeCount = max(0, count)
        self.parent = Array(0..<safeCount)
        self.rank = [Int](repeating: 0, count: safeCount)
    }

    mutating func find(_ x: Int) -> Int {
        if parent[x] != x {
            parent[x] = find(parent[x])
        }
        return parent[x]
    }

    mutating func connected(_ x: Int, _ y: Int) -> Bool {
        find(x) == find(y)
    }

    mutating func union(_ x: Int, _ y: Int) {
        let rx = find(x)
        let ry = find(y)
        guard rx != ry else { return }
        if rank[rx] < rank[ry] {
            parent[rx] = ry
        } else if rank[rx] > rank[ry] {
            parent[ry] = rx
        } else {
            parent[ry] = rx
            rank[rx] += 1
        }
    }
}
