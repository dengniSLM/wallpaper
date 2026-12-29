import Foundation
import AppKit
import ImageIO
import CryptoKit
@preconcurrency import Vision

// MARK: - 本地图库已拥有壁纸 O(1) 去重指纹快照

public struct LocalLibraryOwnershipIndex: Sendable {
    public let ownedPlatformArtworkKeys: Set<String>
    public let ownedPixivIds: Set<String>
    public let ownedWallhavenIds: Set<String>
    public let ownedOriginalURLs: Set<String>
    public let ownedMD5Set: Set<String>
    public let ownedCanonicalSources: Set<String>
    public let localFileRefsForVisualCheck: [(fileURL: URL, fileHash: String, aspectRatio: Double)]

    public init(wallpapers: [WallpaperItem]) {
        var platformKeys = Set<String>()
        var pixivIds = Set<String>()
        var wallhavenIds = Set<String>()
        var urls = Set<String>()
        var md5s = Set<String>()
        var canonicalSources = Set<String>()
        var visualRefs: [(fileURL: URL, fileHash: String, aspectRatio: Double)] = []
        visualRefs.reserveCapacity(wallpapers.count)

        func registerPlatformId(platform: WallpaperSourcePlatform, rawId: String, hintURL: String? = nil) {
            let cleanId = rawId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !cleanId.isEmpty else { return }
            if cleanId.hasPrefix("md5:"), cleanId.count == 36 {
                md5s.insert(String(cleanId.dropFirst(4)))
                return
            }
            let lowerHint = (hintURL ?? "").lowercased()
            if lowerHint.contains("yande.re") {
                platformKeys.insert("yandere:\(cleanId)")
            } else {
                platformKeys.insert("\(platform.rawValue):\(cleanId)")
            }
            if platform == .pixiv || lowerHint.contains("pixiv.net") || lowerHint.contains("pximg.net") {
                pixivIds.insert(cleanId)
                platformKeys.insert("pixiv:\(cleanId)")
                canonicalSources.insert("pixiv:\(cleanId)")
            }
            if platform == .wallhaven || lowerHint.contains("wallhaven.cc") {
                wallhavenIds.insert(cleanId)
                platformKeys.insert("wallhaven:\(cleanId)")
            }
            if !lowerHint.contains("yande.re") && (platform == .konachan || lowerHint.contains("konachan.")) {
                platformKeys.insert("konachan:\(cleanId)")
            }
            if lowerHint.contains("donmai.us") || (platform == .web && cleanId.allSatisfy(\.isNumber)) {
                platformKeys.insert("danbooru:\(cleanId)")
                platformKeys.insert("web:\(cleanId)")
            }
        }

        for wp in wallpapers {
            visualRefs.append((wp.fileURL, wp.fileHash, wp.aspectRatioValue))

            if let artId = wp.artworkId {
                registerPlatformId(platform: wp.sourcePlatform, rawId: artId, hintURL: wp.sourcePageUrl ?? wp.originalImageUrl)
            }

            // 从本地原始文件名与标题中纯内存全平台推断（覆盖未同步过元数据的本地 Pixiv / Konachan / Wallhaven / Danbooru 图片）
            let stem = wp.fileURL.deletingPathExtension().lastPathComponent
            for nameCandidate in [stem, wp.title] {
                if let inferred = StorageService.inferPlatformMetadataFromFilename(nameCandidate) {
                    registerPlatformId(platform: inferred.platform, rawId: inferred.artworkId, hintURL: inferred.pageUrl)
                }
                if let fileMD5 = RecommendationService.extract32HexMD5(from: nameCandidate) {
                    md5s.insert(fileMD5)
                }
            }

            for urlText in [wp.sourcePageUrl, wp.originalImageUrl].compactMap({ $0 }) {
                let lowerURL = urlText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                guard !lowerURL.isEmpty else { continue }
                urls.insert(lowerURL)
                if let pxId = PlatformMetadataFetcher.extractPixivIdFromSourceURL(urlText) {
                    registerPlatformId(platform: .pixiv, rawId: pxId, hintURL: urlText)
                }
                if let urlObj = URL(string: urlText),
                   let byURL = StorageService.inferPlatformMetadata(fromURL: urlObj) {
                    registerPlatformId(platform: byURL.platform, rawId: byURL.artworkId, hintURL: byURL.pageUrl)
                }
                if let urlMD5 = RecommendationService.extract32HexMD5(from: urlText) {
                    md5s.insert(urlMD5)
                }
                if let srcKey = RecommendationService.normalizeCanonicalSourceKey(urlText) {
                    canonicalSources.insert(srcKey)
                }
            }
        }

        self.ownedPlatformArtworkKeys = platformKeys
        self.ownedPixivIds = pixivIds
        self.ownedWallhavenIds = wallhavenIds
        self.ownedOriginalURLs = urls
        self.ownedMD5Set = md5s
        self.ownedCanonicalSources = canonicalSources
        self.localFileRefsForVisualCheck = visualRefs
    }

    public func alreadyOwns(_ candidate: RecommendationCandidate) -> Bool {
        let lowerKey = candidate.uniqueKey.lowercased()
        if ownedPlatformArtworkKeys.contains(lowerKey) {
            return true
        }
        let cleanArt = candidate.artworkId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if candidate.platform == .pixiv && ownedPixivIds.contains(cleanArt) {
            return true
        }
        if candidate.platform == .wallhaven && ownedWallhavenIds.contains(cleanArt) {
            return true
        }
        if let upPx = candidate.upstreamPixivId?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !upPx.isEmpty,
           ownedPixivIds.contains(upPx) {
            return true
        }
        if let md5 = candidate.remoteMD5?.lowercased(), !md5.isEmpty, ownedMD5Set.contains(md5) {
            return true
        }
        if let src = candidate.canonicalSourceKey?.lowercased(), !src.isEmpty, ownedCanonicalSources.contains(src) {
            return true
        }
        let origLower = candidate.originalImageUrl.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !origLower.isEmpty && ownedOriginalURLs.contains(origLower) {
            return true
        }
        return false
    }

    /// 构建本地可用图库的跨平台同源指纹 -> `WallpaperItem.id` O(1) 反向查找字典（支持重启后持久识别推荐卡片「已入库」状态）
    public static func buildOwnedWallpaperIdLookup(wallpapers: [WallpaperItem]) -> [String: UUID] {
        var lookup: [String: UUID] = [:]
        lookup.reserveCapacity(wallpapers.count * 4)

        func insertIfAbsent(_ key: String, id: UUID) {
            if lookup[key] == nil {
                lookup[key] = id
            }
        }

        func registerPlatformId(platform: WallpaperSourcePlatform, rawId: String, hintURL: String? = nil, wallpaperId: UUID) {
            let cleanId = rawId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !cleanId.isEmpty else { return }
            if cleanId.hasPrefix("md5:"), cleanId.count == 36 {
                insertIfAbsent("md5:\(cleanId.dropFirst(4))", id: wallpaperId)
                return
            }
            let lowerHint = (hintURL ?? "").lowercased()
            if lowerHint.contains("yande.re") {
                insertIfAbsent("yandere:\(cleanId)", id: wallpaperId)
            } else {
                insertIfAbsent("\(platform.rawValue):\(cleanId)", id: wallpaperId)
            }
            if platform == .pixiv || lowerHint.contains("pixiv.net") || lowerHint.contains("pximg.net") {
                insertIfAbsent("pixiv:\(cleanId)", id: wallpaperId)
                insertIfAbsent("src:pixiv:\(cleanId)", id: wallpaperId)
            }
            if platform == .wallhaven || lowerHint.contains("wallhaven.cc") {
                insertIfAbsent("wallhaven:\(cleanId)", id: wallpaperId)
            }
            if !lowerHint.contains("yande.re") && (platform == .konachan || lowerHint.contains("konachan.")) {
                insertIfAbsent("konachan:\(cleanId)", id: wallpaperId)
            }
            if lowerHint.contains("donmai.us") || (platform == .web && cleanId.allSatisfy(\.isNumber)) {
                insertIfAbsent("danbooru:\(cleanId)", id: wallpaperId)
                insertIfAbsent("web:\(cleanId)", id: wallpaperId)
            }
        }

        for wp in wallpapers where !wp.isGlobalBlocked {
            let wpId = wp.id
            if let artId = wp.artworkId {
                registerPlatformId(
                    platform: wp.sourcePlatform,
                    rawId: artId,
                    hintURL: wp.sourcePageUrl ?? wp.originalImageUrl,
                    wallpaperId: wpId
                )
            }

            let stem = wp.fileURL.deletingPathExtension().lastPathComponent
            for nameCandidate in [stem, wp.title] {
                if let inferred = StorageService.inferPlatformMetadataFromFilename(nameCandidate) {
                    registerPlatformId(
                        platform: inferred.platform,
                        rawId: inferred.artworkId,
                        hintURL: inferred.pageUrl,
                        wallpaperId: wpId
                    )
                }
                if let fileMD5 = RecommendationService.extract32HexMD5(from: nameCandidate) {
                    insertIfAbsent("md5:\(fileMD5)", id: wpId)
                }
            }

            for urlText in [wp.sourcePageUrl, wp.originalImageUrl].compactMap({ $0 }) {
                let lowerURL = urlText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                guard !lowerURL.isEmpty else { continue }
                insertIfAbsent("url:\(lowerURL)", id: wpId)
                if let pxId = PlatformMetadataFetcher.extractPixivIdFromSourceURL(urlText) {
                    registerPlatformId(platform: .pixiv, rawId: pxId, hintURL: urlText, wallpaperId: wpId)
                }
                if let urlObj = URL(string: urlText),
                   let byURL = StorageService.inferPlatformMetadata(fromURL: urlObj) {
                    registerPlatformId(
                        platform: byURL.platform,
                        rawId: byURL.artworkId,
                        hintURL: byURL.pageUrl,
                        wallpaperId: wpId
                    )
                }
                if let urlMD5 = RecommendationService.extract32HexMD5(from: urlText) {
                    insertIfAbsent("md5:\(urlMD5)", id: wpId)
                }
                if let srcKey = RecommendationService.normalizeCanonicalSourceKey(urlText) {
                    insertIfAbsent("src:\(srcKey.lowercased())", id: wpId)
                }
            }
        }

        return lookup
    }

    /// 在反向查找字典中 O(1) 匹配推荐候选对应的本地已入库 `WallpaperItem.id`
    public static func matchExistingWallpaperId(
        for candidate: RecommendationCandidate,
        in lookup: [String: UUID]
    ) -> UUID? {
        if lookup.isEmpty { return nil }

        let lowerKey = candidate.uniqueKey.lowercased()
        if let hit = lookup[lowerKey] {
            return hit
        }

        let cleanArt = candidate.artworkId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !cleanArt.isEmpty {
            if candidate.siteBadge.lowercased() == "yande.re" {
                if let hit = lookup["yandere:\(cleanArt)"] {
                    return hit
                }
            } else if let hit = lookup["\(candidate.platform.rawValue):\(cleanArt)"] {
                return hit
            }
            if candidate.siteBadge.lowercased() == "danbooru",
               let hit = lookup["danbooru:\(cleanArt)"] ?? lookup["web:\(cleanArt)"] {
                return hit
            }
        }

        if let upPx = candidate.upstreamPixivId?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !upPx.isEmpty,
           let hit = lookup["pixiv:\(upPx)"] {
            return hit
        }

        if let md5 = candidate.remoteMD5?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !md5.isEmpty,
           let hit = lookup["md5:\(md5)"] {
            return hit
        }

        if let src = candidate.canonicalSourceKey?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !src.isEmpty {
            if let hit = lookup["src:\(src)"] ?? lookup[src] {
                return hit
            }
        }

        let origLower = candidate.originalImageUrl.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !origLower.isEmpty, let hit = lookup["url:\(origLower)"] {
            return hit
        }

        let pageLower = candidate.sourcePageUrl.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !pageLower.isEmpty, let hit = lookup["url:\(pageLower)"] {
            return hit
        }

        return nil
    }
}

// MARK: - 全源种子壁纸快照（兼容本地图库、推荐卡片接力、搜原图结果衍生与外部拖拽/剪贴板图片）

public struct SeedWallpaperDescriptor: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public let seedKey: String
    public let originKind: SeedOriginKind
    public var title: String
    public var localFileURL: URL?
    public var localFileHash: String?
    public var remotePreviewURL: String?
    public var remoteFallbackPreviewURL: String?
    public var remoteRefererURL: String?

    public var platform: WallpaperSourcePlatform
    public var artworkId: String?
    public var resolvedPixivId: String?
    public var resolvedWallhavenId: String?
    public var resolvedDanbooruId: String?
    public var authorName: String?
    public var authorId: String?

    public var styleCategory: WallpaperStyleCategory
    public var standardColor: StandardColorCategory
    public var brightnessLevel: BrightnessLevel
    public var warmthLevel: WarmthLevel
    public var primaryHex: String
    public var paletteHexList: [String]
    public var aspectRatioValue: Double
    public var tags: [WallpaperTagEntry]
    public var featurePrintArchive: Data?
    public var bridgeStatus: SeedSourceBridgeStatus

    public init(
        id: UUID = UUID(),
        seedKey: String,
        originKind: SeedOriginKind,
        title: String,
        localFileURL: URL? = nil,
        localFileHash: String? = nil,
        remotePreviewURL: String? = nil,
        remoteFallbackPreviewURL: String? = nil,
        remoteRefererURL: String? = nil,
        platform: WallpaperSourcePlatform,
        artworkId: String? = nil,
        resolvedPixivId: String? = nil,
        resolvedWallhavenId: String? = nil,
        resolvedDanbooruId: String? = nil,
        authorName: String? = nil,
        authorId: String? = nil,
        styleCategory: WallpaperStyleCategory,
        standardColor: StandardColorCategory,
        brightnessLevel: BrightnessLevel = .neutral,
        warmthLevel: WarmthLevel = .neutral,
        primaryHex: String,
        paletteHexList: [String] = [],
        aspectRatioValue: Double = 16.0 / 9.0,
        tags: [WallpaperTagEntry] = [],
        featurePrintArchive: Data? = nil,
        bridgeStatus: SeedSourceBridgeStatus = .notNeeded
    ) {
        self.id = id
        self.seedKey = seedKey
        self.originKind = originKind
        self.title = title
        self.localFileURL = localFileURL
        self.localFileHash = localFileHash
        self.remotePreviewURL = remotePreviewURL
        self.remoteFallbackPreviewURL = remoteFallbackPreviewURL
        self.remoteRefererURL = remoteRefererURL
        self.platform = platform
        self.artworkId = artworkId
        self.resolvedPixivId = resolvedPixivId
        self.resolvedWallhavenId = resolvedWallhavenId
        self.resolvedDanbooruId = resolvedDanbooruId
        self.authorName = authorName
        self.authorId = authorId
        self.styleCategory = styleCategory
        self.standardColor = standardColor
        self.brightnessLevel = brightnessLevel
        self.warmthLevel = warmthLevel
        self.primaryHex = primaryHex
        self.paletteHexList = paletteHexList.isEmpty ? [primaryHex] : paletteHexList
        self.aspectRatioValue = aspectRatioValue
        self.tags = WallpaperItem.deduplicateTags(tags)
        self.featurePrintArchive = featurePrintArchive
        self.bridgeStatus = bridgeStatus
    }

    public init(from item: WallpaperItem) {
        let pxId: String? = {
            if item.sourcePlatform == .pixiv, let aid = item.artworkId, aid.allSatisfy(\.isNumber), !aid.isEmpty {
                return aid
            }
            if let page = item.sourcePageUrl, let px = PlatformMetadataFetcher.extractPixivIdFromSourceURL(page) {
                return px
            }
            if let orig = item.originalImageUrl, let px = PlatformMetadataFetcher.extractPixivIdFromSourceURL(orig) {
                return px
            }
            if let inferred = StorageService.inferPixivMetadataFromFilename(item.localFileName) {
                return inferred.artworkId
            }
            return nil
        }()

        let whId: String? = {
            if item.sourcePlatform == .wallhaven,
               let aid = item.artworkId?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
               !aid.isEmpty {
                return aid
            }
            if let inferred = StorageService.inferPlatformMetadataFromFilename(item.localFileName),
               inferred.platform == .wallhaven {
                return inferred.artworkId.lowercased()
            }
            return nil
        }()

        let danId: String? = {
            if let page = item.sourcePageUrl?.lowercased(), page.contains("donmai.us"),
               let aid = item.artworkId, aid.allSatisfy(\.isNumber), !aid.isEmpty {
                return aid
            }
            if let inferred = StorageService.inferPlatformMetadataFromFilename(item.localFileName),
               inferred.pageUrl.lowercased().contains("donmai.us") {
                return inferred.artworkId
            }
            return nil
        }()

        let hasPlatformId = (pxId != nil || whId != nil || danId != nil)
        self.init(
            id: item.id,
            seedKey: "library:\(item.id.uuidString)",
            originKind: .libraryWallpaper(item.id),
            title: item.displayTitle,
            localFileURL: item.fileURL,
            localFileHash: item.fileHash,
            platform: item.sourcePlatform,
            artworkId: item.artworkId,
            resolvedPixivId: pxId,
            resolvedWallhavenId: whId,
            resolvedDanbooruId: danId,
            authorName: item.authorName,
            authorId: item.authorId,
            styleCategory: item.styleCategory,
            standardColor: item.standardColor,
            brightnessLevel: item.brightnessLevel,
            warmthLevel: item.warmthLevel,
            primaryHex: item.primaryHex,
            paletteHexList: item.paletteHexList,
            aspectRatioValue: item.aspectRatioValue,
            tags: item.tags,
            featurePrintArchive: nil,
            bridgeStatus: hasPlatformId ? .notNeeded : .localFeaturesOnly
        )
    }

    /// 从线上灵感推荐候选卡片直接构建接力种子（无需下载入库即可「顺藤摸瓜」继续找相似）
    public init(from candidate: RecommendationCandidate) {
        let inferredColor = DislikeSteeringEngine.inferColorAndBrightness(fromHex: candidate.primaryHexHint)
        let pxId: String? = {
            if let up = candidate.upstreamPixivId?.trimmingCharacters(in: .whitespacesAndNewlines),
               up.allSatisfy(\.isNumber), !up.isEmpty {
                return up
            }
            if candidate.platform == .pixiv,
               candidate.artworkId.allSatisfy(\.isNumber), !candidate.artworkId.isEmpty {
                return candidate.artworkId
            }
            return PlatformMetadataFetcher.extractPixivIdFromSourceURL(candidate.sourcePageUrl)
        }()
        let whId: String? = (candidate.platform == .wallhaven && !candidate.artworkId.isEmpty)
            ? candidate.artworkId.lowercased()
            : nil
        let danId: String? = (candidate.siteBadge.lowercased() == "danbooru" && candidate.artworkId.allSatisfy(\.isNumber))
            ? candidate.artworkId
            : nil

        let tagEntries = Self.classifyRawTagEntries(candidate.tags)
        self.init(
            id: UUID(),
            seedKey: "candidate:\(candidate.uniqueKey)",
            originKind: .discoverCandidate(candidate.uniqueKey),
            title: candidate.title,
            remotePreviewURL: candidate.previewImageUrl,
            remoteFallbackPreviewURL: candidate.fallbackPreviewUrl,
            remoteRefererURL: candidate.refererUrl,
            platform: candidate.platform,
            artworkId: candidate.artworkId,
            resolvedPixivId: pxId,
            resolvedWallhavenId: whId,
            resolvedDanbooruId: danId,
            authorName: candidate.authorName,
            authorId: candidate.authorId,
            styleCategory: candidate.styleHint,
            standardColor: inferredColor.color,
            brightnessLevel: inferredColor.brightness,
            warmthLevel: .neutral,
            primaryHex: candidate.primaryHexHint,
            paletteHexList: [candidate.primaryHexHint],
            aspectRatioValue: candidate.aspectRatioValue,
            tags: tagEntries,
            featurePrintArchive: nil,
            bridgeStatus: .notNeeded
        )
    }

    /// 从「全网搜原图」命中记录直接构建种子（融合本地壁纸色板与原站精准 ID/画师/标签）
    public init(from match: OriginalSearchMatch, fallbackItem: WallpaperItem? = nil) {
        let pxId: String? = {
            if match.platform == .pixiv, let aid = match.artworkId, aid.allSatisfy(\.isNumber), !aid.isEmpty {
                return aid
            }
            return PlatformMetadataFetcher.extractPixivIdFromSourceURL(match.sourcePageUrl)
        }()
        let whId: String? = (match.platform == .wallhaven) ? match.artworkId?.lowercased() : nil
        let danId: String? = (match.sourcePageUrl.lowercased().contains("donmai.us")) ? match.artworkId : nil

        let primaryHex = fallbackItem?.primaryHex ?? "#2B354F"
        let inferred = DislikeSteeringEngine.inferColorAndBrightness(fromHex: primaryHex)
        let mergedTags = WallpaperItem.deduplicateTags(
            Self.classifyRawTagEntries(match.tags) + (fallbackItem?.tags ?? [])
        )
        let ratio: Double = {
            if let w = match.pixelWidth, let h = match.pixelHeight, w > 0, h > 0 {
                return Double(w) / Double(h)
            }
            return fallbackItem?.aspectRatioValue ?? (16.0 / 9.0)
        }()

        self.init(
            id: fallbackItem?.id ?? match.id,
            seedKey: "match:\(match.platform.rawValue):\(match.artworkId ?? match.id.uuidString)",
            originKind: .originalSearchMatch,
            title: match.title.isEmpty ? (fallbackItem?.displayTitle ?? "原图种子") : match.title,
            localFileURL: fallbackItem?.fileURL,
            localFileHash: fallbackItem?.fileHash,
            remotePreviewURL: match.previewImageUrl,
            remoteFallbackPreviewURL: match.fallbackPreviewUrl,
            remoteRefererURL: match.referer,
            platform: match.platform,
            artworkId: match.artworkId,
            resolvedPixivId: pxId,
            resolvedWallhavenId: whId,
            resolvedDanbooruId: danId,
            authorName: match.authorName ?? fallbackItem?.authorName,
            authorId: match.authorId ?? fallbackItem?.authorId,
            styleCategory: fallbackItem?.styleCategory ?? .anime,
            standardColor: fallbackItem?.standardColor ?? inferred.color,
            brightnessLevel: fallbackItem?.brightnessLevel ?? inferred.brightness,
            warmthLevel: fallbackItem?.warmthLevel ?? .neutral,
            primaryHex: primaryHex,
            paletteHexList: fallbackItem?.paletteHexList ?? [primaryHex],
            aspectRatioValue: ratio,
            tags: mergedTags,
            featurePrintArchive: nil,
            bridgeStatus: .notNeeded
        )
    }

    /// 从外部拖入图片或 `⌘V` 剪贴板粘贴截图构建零污染临时种子
    public static func fromExternalImage(
        tempURL: URL,
        fileHash: String,
        displayTitle: String,
        analysis: ImageAnalysisResult,
        inferredPlatform: StorageService.InferredPlatformMeta? = nil,
        featurePrintArchive: Data? = nil
    ) -> SeedWallpaperDescriptor {
        let pxId: String? = {
            if inferredPlatform?.platform == .pixiv,
               let aid = inferredPlatform?.artworkId, aid.allSatisfy(\.isNumber) {
                return aid
            }
            if let page = inferredPlatform?.pageUrl {
                return PlatformMetadataFetcher.extractPixivIdFromSourceURL(page)
            }
            return nil
        }()
        let whId: String? = (inferredPlatform?.platform == .wallhaven)
            ? inferredPlatform?.artworkId.lowercased()
            : nil
        let danId: String? = (inferredPlatform?.pageUrl.lowercased().contains("donmai.us") == true)
            ? inferredPlatform?.artworkId
            : nil

        let inlineEntries = classifyRawTagEntries(inferredPlatform?.inlineTags ?? [])
        let mergedTags = WallpaperItem.deduplicateTags(inlineEntries + analysis.visionTags)
        let resolvedTitle = inferredPlatform?.extractedOriginalTitle ?? displayTitle
        let ratio = Double(max(1, analysis.pixelWidth)) / Double(max(1, analysis.pixelHeight))
        return SeedWallpaperDescriptor(
            id: UUID(),
            seedKey: "external:\(fileHash)",
            originKind: .externalImage,
            title: resolvedTitle,
            localFileURL: tempURL,
            localFileHash: fileHash,
            platform: inferredPlatform?.platform ?? .local,
            artworkId: inferredPlatform?.artworkId,
            resolvedPixivId: pxId,
            resolvedWallhavenId: whId,
            resolvedDanbooruId: danId,
            authorName: inferredPlatform?.extractedAuthorName,
            authorId: nil,
            styleCategory: analysis.styleCategory,
            standardColor: analysis.standardColor,
            brightnessLevel: analysis.brightness,
            warmthLevel: analysis.warmth,
            primaryHex: analysis.primaryHex,
            paletteHexList: analysis.paletteHexList,
            aspectRatioValue: ratio,
            tags: mergedTags,
            featurePrintArchive: featurePrintArchive,
            bridgeStatus: (pxId != nil || whId != nil || danId != nil) ? .notNeeded : .localFeaturesOnly
        )
    }

    public var hasUpstreamPlatformIdentity: Bool {
        resolvedPixivId != nil || resolvedWallhavenId != nil || resolvedDanbooruId != nil
    }

    public var hasArtistIdentity: Bool {
        let hasId = !(authorId?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        let hasName = !(authorName?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        return hasId || hasName
    }

    /// 生成「以图寻觅」24 小时持久化记录的确定性查找键（同种子 + 同探索视角 + 同特征标签开关组合在 1 天有效期内直接复用）
    public func persistenceLookupKey(
        focusMode: SimilarExploreFocusMode,
        activeAnchorTags: Set<String>?
    ) -> String {
        let tagPart: String
        if let active = activeAnchorTags {
            tagPart = active.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .sorted()
                .joined(separator: ",")
        } else {
            tagPart = "*"
        }
        let raw = "\(seedKey.lowercased())|\(focusMode.rawValue)|\(tagPart)"
        let digest = SHA256.hash(data: Data(raw.utf8))
        return digest.prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    /// 提取供「以图寻觅」交互式控制台展示并允许用户点选开关的核心特征标签芯片（剔除分辨率/大类泛词与跨语种重复词）
    public func selectableAnchorTags(maxCount: Int = 6) -> [WallpaperTagEntry] {
        guard maxCount > 0 else { return [] }
        var ignoredLower: Set<String> = [
            "sd", "hd", "fhd", "qhd", "uhd", "720p", "1080p", "2k", "4k", "5k", "5k+", "8k",
            "wallpaper", "wallpapers", "highres", "absurdres", "original", "オリジナル", "插画", "壁纸"
        ]
        for tier in ResolutionTier.allCases {
            ignoredLower.insert(tier.rawValue.lowercased())
        }
        for style in WallpaperStyleCategory.allCases {
            ignoredLower.insert(style.rawValue.lowercased())
        }

        let sorted = tags
            .filter { entry in
                let cleaned = entry.name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard cleaned.count >= 2, !ignoredLower.contains(cleaned.lowercased()) else { return false }
                return AnimeTagKnowledgeBase.structuralGenericPenaltyFactor(for: cleaned) > 0.30
            }
            .sorted { a, b in
                let wA = UserTasteProfileBuilder.sourceConfidenceWeight(for: a.source)
                let wB = UserTasteProfileBuilder.sourceConfidenceWeight(for: b.source)
                return wA > wB
            }

        var seenQuotaKeys = Set<String>()
        var result: [WallpaperTagEntry] = []
        for entry in sorted {
            let qKey = AnimeTagKnowledgeBase.canonicalRecommendationQuotaTagKey(for: entry.name, isExplicitAnchor: true)
                ?? entry.name.lowercased()
            guard seenQuotaKeys.insert(qKey).inserted else { continue }
            result.append(entry)
            if result.count >= maxCount { break }
        }
        return result
    }

    /// 将后台静默逆向识图命中的高置信原站元数据无损融入当前种子
    public func mergingBridgedProvenance(
        from match: OriginalSearchMatch,
        extraTags: [String] = [],
        bridgedTitle: String? = nil,
        bridgedAuthorName: String? = nil,
        bridgedAuthorId: String? = nil
    ) -> SeedWallpaperDescriptor {
        var copy = self
        let pxId: String? = {
            if let existing = copy.resolvedPixivId { return existing }
            if match.platform == .pixiv, let aid = match.artworkId, aid.allSatisfy(\.isNumber), !aid.isEmpty {
                return aid
            }
            return PlatformMetadataFetcher.extractPixivIdFromSourceURL(match.sourcePageUrl)
        }()
        if let px = pxId {
            copy.resolvedPixivId = px
            if copy.platform == .local {
                copy.platform = .pixiv
                copy.artworkId = px
            }
        }
        if copy.resolvedWallhavenId == nil, match.platform == .wallhaven,
           let wh = match.artworkId?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !wh.isEmpty {
            copy.resolvedWallhavenId = wh
            if copy.platform == .local {
                copy.platform = .wallhaven
                copy.artworkId = wh
            }
        }
        if copy.resolvedDanbooruId == nil,
           match.sourcePageUrl.lowercased().contains("donmai.us"),
           let dan = match.artworkId, !dan.isEmpty {
            copy.resolvedDanbooruId = dan
        }
        if copy.artworkId == nil, let aid = match.artworkId, !aid.isEmpty {
            copy.artworkId = aid
            if copy.platform == .local {
                copy.platform = match.platform
            }
        }

        if let resolvedAuthor = (bridgedAuthorName ?? match.authorName)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !resolvedAuthor.isEmpty,
           (copy.authorName?.isEmpty ?? true) {
            copy.authorName = resolvedAuthor
        }
        if let resolvedUid = (bridgedAuthorId ?? match.authorId)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !resolvedUid.isEmpty,
           (copy.authorId?.isEmpty ?? true) {
            copy.authorId = resolvedUid
        }
        if let bestTitle = (bridgedTitle ?? (match.title.isEmpty ? nil : match.title))?.trimmingCharacters(in: .whitespacesAndNewlines),
           !bestTitle.isEmpty,
           (copy.originKind == .externalImage || copy.title.lowercased().hasPrefix("img_") || copy.title.lowercased().hasPrefix("clipboard")) {
            copy.title = bestTitle
        }

        let newTagEntries = Self.classifyRawTagEntries(extraTags + match.tags)
        copy.tags = WallpaperItem.deduplicateTags(newTagEntries + copy.tags)

        let badgeSummary: String = {
            if let px = copy.resolvedPixivId {
                return "已自动关联 Pixiv #\(px)"
            }
            if let wh = copy.resolvedWallhavenId {
                return "已自动关联 Wallhaven #\(wh)"
            }
            if let dan = copy.resolvedDanbooruId {
                return "已自动关联 Danbooru #\(dan)"
            }
            return "已自动关联 \(match.platform.displayName) 原作"
        }()
        copy.bridgeStatus = .bridged(badgeSummary)
        return copy
    }

    public func withFeaturePrintArchive(_ archive: Data?) -> SeedWallpaperDescriptor {
        var copy = self
        copy.featurePrintArchive = archive
        return copy
    }

    public func withBridgeStatus(_ status: SeedSourceBridgeStatus) -> SeedWallpaperDescriptor {
        var copy = self
        copy.bridgeStatus = status
        return copy
    }

    public static func classifyRawTagEntries(_ rawTags: [String]) -> [WallpaperTagEntry] {
        var entries: [WallpaperTagEntry] = []
        entries.reserveCapacity(rawTags.count)
        for raw in rawTags {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let lower = trimmed.lowercased().replacingOccurrences(of: " ", with: "_")
            let source: TagSourceType
            let translated: String
            if let charZh = AnimeTagCompressedLexicon.characters[lower] ?? AnimeTagKnowledgeBase.characterTranslations[lower] {
                source = .character
                translated = charZh
            } else if let copyZh = AnimeTagKnowledgeBase.translateCopyrightTag(lower) {
                source = .copyright
                translated = copyZh
            } else if let genZh = AnimeTagKnowledgeBase.curatedGeneralTags[lower]?.chineseName {
                source = .web
                translated = genZh
            } else {
                source = .web
                translated = trimmed
            }
            entries.append(WallpaperTagEntry(name: translated, source: source))
        }
        return WallpaperItem.deduplicateTags(entries)
    }
}

// MARK: - 本地图库相似存量壁纸快速配对结果（双屏搭配与本地同画风检索）

public struct LocalSimilarWallpaperMatch: Identifiable, Equatable, Sendable {
    public let wallpaperId: UUID
    public let score: Double
    public let reasonBadge: String

    public var id: UUID { wallpaperId }

    public init(wallpaperId: UUID, score: Double, reasonBadge: String) {
        self.wallpaperId = wallpaperId
        self.score = score
        self.reasonBadge = reasonBadge
    }
}

// MARK: - 单图种子中心化打分上下文

public struct SeedScoringContext: Sendable {
    public let focusMode: SimilarExploreFocusMode
    public let seedColor: StandardColorCategory
    public let seedPrimaryHex: String
    public let seedStyle: WallpaperStyleCategory
    public let seedAuthorIdLower: String?
    public let seedAuthorNameLower: String?
    public let activeTagQuotaKeys: Set<String>
    public let activeTagLowerNames: Set<String>

    public init(
        seed: SeedWallpaperDescriptor,
        focusMode: SimilarExploreFocusMode,
        activeAnchorTags: Set<String>?
    ) {
        self.focusMode = focusMode
        self.seedColor = seed.standardColor
        self.seedPrimaryHex = seed.primaryHex
        self.seedStyle = seed.styleCategory
        self.seedAuthorIdLower = seed.authorId?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().nonEmpty
        self.seedAuthorNameLower = seed.authorName?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().nonEmpty

        let selectable = seed.selectableAnchorTags(maxCount: 8)
        let chosenEntries: [WallpaperTagEntry]
        if let explicit = activeAnchorTags {
            let lowerExplicit = Set(explicit.map { $0.lowercased() })
            chosenEntries = selectable.filter { lowerExplicit.contains($0.name.lowercased()) }
        } else {
            chosenEntries = selectable
        }

        var qKeys = Set<String>()
        var lowerNames = Set<String>()
        for entry in chosenEntries {
            lowerNames.insert(entry.name.lowercased())
            if let b = AnimeTagKnowledgeBase.reverseCanonicalBooruTag(for: entry.name) {
                lowerNames.insert(b.lowercased())
            }
            if let qk = AnimeTagKnowledgeBase.canonicalRecommendationQuotaTagKey(for: entry.name, isExplicitAnchor: true) {
                qKeys.insert(qk)
            }
        }
        self.activeTagQuotaKeys = qKeys
        self.activeTagLowerNames = lowerNames
    }
}

// MARK: - 多源同画风联邦召回、端侧去重与 MMR 多样性重排核心服务

public actor RecommendationService {
    public static let shared = RecommendationService()

    /// 单站点最小礼貌请求间隔（400ms，严防触发 429 Too Many Requests）
    private let minDomainIntervalNanoseconds: UInt64 = 400_000_000
    private var lastRequestTimeByDomain: [String: UInt64] = [:]

    /// 长尾角色/作品 Danbooru Wiki `other_names` -> Pixiv 官方日文标签动态桥接持久缓存
    private var dynamicPixivTagBridgeCache: [String: String] = [:]
    private var hasLoadedPixivTagBridgeCache: Bool = false
    /// 进程级 Pixiv UID -> Premium 高级会员实时探测缓存（当 SiteAuthBundle 尚未落盘会员布尔值时零配置兜底识别）
    private var detectedPixivPremiumByUID: [String: Bool] = [:]
    /// 进程级 Pixiv 作品详情真实互动数据缓存（供协同推荐池陌生画师高收藏抽检与徽章补全复用）
    private var pixivArtworkMetricsCache: [String: (bookmarks: Int, views: Int)] = [:]

    private init() {}

    private var pixivTagBridgeCacheFileURL: URL {
        StorageService.shared.recommendationsDirectory.appendingPathComponent("pixiv_tag_bridge_cache.json")
    }

    private func ensurePixivTagBridgeCacheLoaded() {
        guard !hasLoadedPixivTagBridgeCache else { return }
        hasLoadedPixivTagBridgeCache = true
        if let data = try? Data(contentsOf: pixivTagBridgeCacheFileURL),
           let decoded = try? JSONDecoder().decode([String: String].self, from: data) {
            dynamicPixivTagBridgeCache = decoded
        }
    }

    private func persistPixivTagBridgeCache() {
        guard let data = try? JSONEncoder().encode(dynamicPixivTagBridgeCache) else { return }
        try? data.write(to: pixivTagBridgeCacheFileURL, options: .atomic)
    }

    /// 从 Danbooru Wiki `other_names` 多语种别名列表中智能遴选最适合 Pixiv 搜索的纯净日文主标签（纯函数，可供单测检验）
    public static func selectBestPixivJapaneseTag(fromOtherNames otherNames: [String]) -> String? {
        let noisySubstrings = [
            "60分一本勝負", "イラコン", "誕生祭", "生誕祭", "周年記念",
            "フリー立ち絵", "MMD", "うごイラ", "4コマ", "漫画", "ヤンデレ", "夢女", "腐"
        ]

        func containsHangulOrExoticScript(_ text: String) -> Bool {
            text.unicodeScalars.contains { s in
                (0xAC00...0xD7A3).contains(s.value) ||
                (0x3130...0x318F).contains(s.value) ||
                (0x1100...0x11FF).contains(s.value) ||
                (0x0E00...0x0EFF).contains(s.value)
            }
        }

        func containsCJKIdeograph(_ text: String) -> Bool {
            text.unicodeScalars.contains { s in
                (0x4E00...0x9FFF).contains(s.value)
            }
        }

        var kanaCandidates: [String] = []
        var kanjiCandidates: [String] = []

        for raw in otherNames {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.count >= 2, trimmed.count <= 24 else { continue }
            guard !trimmed.contains(" "), !trimmed.contains("\t") else { continue }
            guard !containsHangulOrExoticScript(trimmed) else { continue }
            if noisySubstrings.contains(where: { trimmed.contains($0) }) { continue }
            if trimmed.uppercased().hasSuffix("FA") && trimmed.count > 3 { continue }

            if AnimeTagKnowledgeBase.containsJapaneseKana(trimmed) {
                kanaCandidates.append(trimmed)
            } else if containsCJKIdeograph(trimmed) {
                kanjiCandidates.append(trimmed)
            }
        }

        // 优先选择不含「イラスト」泛后缀的日文假名官方原名；若同时存在超短缩略词与完整正式名（如 ブルアカ vs ブルーアーカイブ），优选完整主标签
        let cleanKana = kanaCandidates.filter { !$0.contains("イラスト") }
        if !cleanKana.isEmpty {
            if cleanKana.count >= 2,
               cleanKana[0].count <= 4,
               cleanKana[1].count >= 5,
               cleanKana[1].count <= 14,
               !cleanKana[1].contains("(") {
                return cleanKana[1]
            }
            return cleanKana[0]
        }
        if let firstKana = kanaCandidates.first {
            return firstKana
        }
        if let firstKanji = kanjiCandidates.first {
            return firstKanji
        }
        return nil
    }

    /// 双层解析最佳 Pixiv 检索标签：第 1 层 0ms 内置高频词表 -> 第 2 层 Danbooru Wiki `other_names` 动态反查并持久缓存 -> 第 3 层中文汉字词直通
    private func resolveBestPixivSearchTag(
        displayName: String,
        booruTag: String?,
        staticPixivTag: String?,
        auth: SiteAuthBundle
    ) async -> String? {
        if let staticTag = staticPixivTag?.trimmingCharacters(in: .whitespacesAndNewlines), !staticTag.isEmpty {
            return staticTag
        }
        if let directHit = AnimeTagKnowledgeBase.reversePixivQueryTag(for: displayName, booruTag: booruTag) {
            return directHit
        }

        ensurePixivTagBridgeCacheLoaded()
        if let bt = booruTag?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !bt.isEmpty {
            if let cached = dynamicPixivTagBridgeCache[bt] {
                return cached.isEmpty ? nil : cached
            }

            // 向 Danbooru Wiki 查询一次该长尾角色/作品的官方日文原名并永久缓存
            var comps = URLComponents(string: "https://danbooru.donmai.us/wiki_pages.json")
            comps?.queryItems = [
                URLQueryItem(name: "search[title]", value: bt),
                URLQueryItem(name: "only", value: "title,other_names")
            ]
            if let wikiURL = comps?.url {
                await waitPoliteSlot(forDomain: "donmai.us")
                var req = URLRequest(url: wikiURL)
                req.timeoutInterval = 6.0
                auth.applyDanbooruHeaders(to: &req)

                struct WikiEntry: Decodable {
                    let title: String?
                    let other_names: [String]?
                }

                if let (data, resp) = try? await URLSession.shared.data(for: req),
                   let http = resp as? HTTPURLResponse,
                   (200...299).contains(http.statusCode),
                   let entries = try? JSONDecoder().decode([WikiEntry].self, from: data),
                   let otherNames = entries.first?.other_names,
                   let selectedJP = Self.selectBestPixivJapaneseTag(fromOtherNames: otherNames) {
                    dynamicPixivTagBridgeCache[bt] = selectedJP
                    persistPixivTagBridgeCache()
                    return selectedJP
                }
            }
        }

        // 兜底：若显示名本身是简练的中文/日文汉字名称（非泛化大类词），可直接在 Pixiv 检索
        let cleanDisplay = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let genericCategoryNames = Set(WallpaperStyleCategory.allCases.map(\.rawValue))
        if cleanDisplay.count >= 2, cleanDisplay.count <= 16,
           !genericCategoryNames.contains(cleanDisplay),
           cleanDisplay.unicodeScalars.contains(where: { (0x4E00...0x9FFF).contains($0.value) }) {
            return cleanDisplay
        }
        return nil
    }

    // MARK: - 礼貌限流门控与 Pixiv 会员/作品真实收藏探测

    private func waitPoliteSlot(forDomain domain: String) async {
        let now = DispatchTime.now().uptimeNanoseconds
        let scheduled: UInt64
        if let last = lastRequestTimeByDomain[domain], last + minDomainIntervalNanoseconds > now {
            scheduled = last + minDomainIntervalNanoseconds
        } else {
            scheduled = now
        }
        lastRequestTimeByDomain[domain] = scheduled
        if scheduled > now {
            try? await Task.sleep(nanoseconds: scheduled - now)
        }
    }

    /// 识别当前 Pixiv 会话是否具备 Pixiv Premium 高级会员权限（优先读取凭证校验结果，未探测时实时查一次 `/ajax/user/{uid}?full=1` 并缓存）
    private func resolveIsPixivPremium(auth: SiteAuthBundle) async -> Bool {
        guard auth.pixivCookieHeader != nil else { return false }
        if let explicit = auth.isPixivPremium {
            return explicit
        }
        guard let uid = auth.pixivParsed.extractedUserId?.trimmingCharacters(in: .whitespacesAndNewlines),
              uid.allSatisfy(\.isNumber), !uid.isEmpty else {
            return false
        }
        if let cached = detectedPixivPremiumByUID[uid] {
            return cached
        }
        guard let url = URL(string: "https://www.pixiv.net/ajax/user/\(uid)?full=1&lang=zh") else {
            return false
        }
        await waitPoliteSlot(forDomain: "pixiv.net")
        var req = URLRequest(url: url)
        req.timeoutInterval = 8.0
        auth.applyPixivHeaders(to: &req, referer: "https://www.pixiv.net/")
        req.setValue("application/json", forHTTPHeaderField: "Accept")

        struct UserPremiumResp: Decodable {
            struct Body: Decodable { let premium: Bool? }
            let error: Bool
            let body: Body?
        }
        if let (data, resp) = try? await URLSession.shared.data(for: req),
           let http = resp as? HTTPURLResponse,
           (200...299).contains(http.statusCode),
           let parsed = try? JSONDecoder().decode(UserPremiumResp.self, from: data),
           !parsed.error,
           let isPrem = parsed.body?.premium {
            detectedPixivPremiumByUID[uid] = isPrem
            return isPrem
        }
        return false
    }

    /// 轻量查询单张 Pixiv 作品的真实 `bookmarkCount` 与 `viewCount`（带进程级缓存，专用于过滤协同推荐池中的陌生低赞练手作）
    private func fetchPixivArtworkMetricsIfNeeded(illustId: String, auth: SiteAuthBundle) async -> (bookmarks: Int, views: Int)? {
        let cleanId = illustId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleanId.allSatisfy(\.isNumber), !cleanId.isEmpty else { return nil }
        if let cached = pixivArtworkMetricsCache[cleanId] {
            return cached
        }
        guard let url = URL(string: "https://www.pixiv.net/ajax/illust/\(cleanId)?lang=zh") else {
            return nil
        }
        await waitPoliteSlot(forDomain: "pixiv.net")
        var req = URLRequest(url: url)
        req.timeoutInterval = 8.0
        auth.applyPixivHeaders(to: &req, referer: "https://www.pixiv.net/artworks/\(cleanId)")
        req.setValue("application/json", forHTTPHeaderField: "Accept")

        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (root["error"] as? Bool) == false,
              let body = root["body"] as? [String: Any],
              let bCount = Self.flexibleInt(body["bookmarkCount"]) else {
            return nil
        }
        let vCount = Self.flexibleInt(body["viewCount"]) ?? 0
        let pair = (bookmarks: max(0, bCount), views: max(0, vCount))
        pixivArtworkMetricsCache[cleanId] = pair
        return pair
    }

    /// 构建免受陌生画师高赞抽检拦截的认证画师标识白名单（本地喜爱画师 + Kaloscope 推演名家 + 内置精选大师 + 当前种子画师）
    private static func buildTrustedArtistKeys(
        profile: UserTasteProfile,
        personalBaseline: PersonalAestheticBaseline?,
        seed: SeedWallpaperDescriptor? = nil
    ) -> Set<String> {
        var keys = Set<String>()
        for fav in profile.topArtists {
            keys.insert(fav.artistKey.lowercased())
            keys.insert(fav.authorName.lowercased())
            keys.insert(fav.authorName.lowercased().replacingOccurrences(of: " ", with: "_"))
            if let aid = fav.authorId?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !aid.isEmpty {
                keys.insert(aid)
                keys.insert("\(fav.platform.rawValue):\(aid)")
            }
        }
        for master in AnimeQualityAndStyleService.builtInCuratedMasterArtists {
            let low = master.lowercased()
            keys.insert(low)
            keys.insert(low.replacingOccurrences(of: "_", with: " "))
        }
        if let inferred = personalBaseline?.inferredMasterArtists {
            for m in inferred {
                let low = m.lowercased()
                keys.insert(low)
                keys.insert(low.replacingOccurrences(of: "_", with: " "))
            }
        }
        if let s = seed {
            if let aid = s.authorId?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !aid.isEmpty {
                keys.insert(aid)
                keys.insert("\(s.platform.rawValue):\(aid)")
            }
            if let aname = s.authorName?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !aname.isEmpty {
                keys.insert(aname)
                keys.insert(aname.replacingOccurrences(of: " ", with: "_"))
            }
        }
        return keys
    }

    // MARK: - 1. 生成「每日灵感特辑」（60% 核心审美 + 25% 同画风/喜爱画师/同流派名家 + 15% 破茧奇遇）

    public struct PageVisualAuditContext: Sendable {
        public let seedForVisualRerank: SeedWallpaperDescriptor?
        public let focusMode: SimilarExploreFocusMode
        public let exemptQuotaTagKeys: Set<String>
        public let personalBaseline: PersonalAestheticBaseline?
        public let maxPerArtistPerPage: Int
        public let maxPerTagPerPage: Int
        public let prewarmThumbnails: Bool
        public let allowNSFW: Bool
        public let auth: SiteAuthBundle
        public let trustedArtistKeys: Set<String>

        public init(
            seedForVisualRerank: SeedWallpaperDescriptor? = nil,
            focusMode: SimilarExploreFocusMode = .comprehensive,
            exemptQuotaTagKeys: Set<String> = [],
            personalBaseline: PersonalAestheticBaseline? = nil,
            maxPerArtistPerPage: Int = 2,
            maxPerTagPerPage: Int = 2,
            prewarmThumbnails: Bool = true,
            allowNSFW: Bool = true,
            auth: SiteAuthBundle = .empty,
            trustedArtistKeys: Set<String> = []
        ) {
            self.seedForVisualRerank = seedForVisualRerank
            self.focusMode = focusMode
            self.exemptQuotaTagKeys = exemptQuotaTagKeys
            self.personalBaseline = personalBaseline
            self.maxPerArtistPerPage = maxPerArtistPerPage
            self.maxPerTagPerPage = maxPerTagPerPage
            self.prewarmThumbnails = prewarmThumbnails
            self.allowNSFW = allowNSFW
            self.auth = auth
            self.trustedArtistKeys = trustedArtistKeys
        }
    }

    public struct FinalizedRecommendationBatch: Sendable {
        public let candidates: [RecommendationCandidate]
        public let visualAnchorsByKey: [String: DuplicateDetectionService.VisualDedupAnchor]
        /// 单次大容量礼貌召回中尚未消耗的排好序高分候选储备池（供后续翻页按需零风控懒执行端侧抠脸审查）
        public let remainingUnverifiedPool: [RecommendationCandidate]
        /// 供后续翻页懒审复用的视觉与配额上下文
        public let auditContext: PageVisualAuditContext?

        public init(
            candidates: [RecommendationCandidate],
            visualAnchorsByKey: [String: DuplicateDetectionService.VisualDedupAnchor],
            remainingUnverifiedPool: [RecommendationCandidate] = [],
            auditContext: PageVisualAuditContext? = nil
        ) {
            self.candidates = candidates
            self.visualAnchorsByKey = visualAnchorsByKey
            self.remainingUnverifiedPool = remainingUnverifiedPool
            self.auditContext = auditContext
        }
    }

    public func generateDailyDigest(
        profile: UserTasteProfile,
        ownership: LocalLibraryOwnershipIndex,
        feedback: RecommendationFeedbackStore,
        auth: SiteAuthBundle,
        filterAI: Bool,
        strictScreenAspect: Bool,
        allowNSFW: Bool = true,
        popularityStrategy: DiscoverPopularityStrategy = .hallOfFame,
        prewarmThumbnails: Bool = true,
        targetCount: Int = 20,
        pageOffset: Int = 0,
        personalBaseline: PersonalAestheticBaseline? = nil
    ) async -> FinalizedRecommendationBatch {
        let rawPool = await recallMultiChannelCandidates(
            profile: profile,
            ownership: ownership,
            feedback: feedback,
            auth: auth,
            filterAI: filterAI,
            strictScreenAspect: strictScreenAspect,
            allowNSFW: allowNSFW,
            popularityStrategy: popularityStrategy,
            pageOffset: pageOffset,
            includeSerendipity: true,
            personalBaseline: personalBaseline
        )

        // 构建大容量多页储备池（最高 120 张高分多样化候选），首屏仅懒审第 1 页 targetCount 张，剩余留供用户零风控丝滑翻页
        let overfetched = Self.filterScoreAndDiversify(
            candidates: rawPool,
            profile: profile,
            ownership: ownership,
            feedback: feedback,
            filterAI: filterAI,
            strictScreenAspect: strictScreenAspect,
            allowNSFW: allowNSFW,
            popularityStrategy: popularityStrategy,
            excludeRecentDailyExposures: true,
            maxPerArtist: 6,
            maxPerTag: 6,
            maxResults: max(targetCount * 5, 110)
        )
        let trustedArtists = Self.buildTrustedArtistKeys(profile: profile, personalBaseline: personalBaseline)

        return await finalizeWithVisualDedupAndPrewarm(
            rankedCandidates: overfetched,
            ownership: ownership,
            feedback: feedback,
            prewarmThumbnails: prewarmThumbnails,
            allowNSFW: allowNSFW,
            auth: auth,
            trustedArtistKeys: trustedArtists,
            maxPerArtist: 2,
            maxPerTag: 2,
            targetCount: targetCount,
            personalBaseline: personalBaseline
        )
    }

    // MARK: - 2. 生成「猜你喜欢」分簇探索流

    public func fetchForYouRecommendations(
        profile: UserTasteProfile,
        ownership: LocalLibraryOwnershipIndex,
        feedback: RecommendationFeedbackStore,
        auth: SiteAuthBundle,
        focusedClusterId: String? = nil,
        filterAI: Bool,
        strictScreenAspect: Bool,
        allowNSFW: Bool = true,
        popularityStrategy: DiscoverPopularityStrategy = .hallOfFame,
        prewarmThumbnails: Bool = true,
        page: Int = 1,
        targetCount: Int = 20,
        personalBaseline: PersonalAestheticBaseline? = nil
    ) async -> FinalizedRecommendationBatch {
        let rawPool = await recallMultiChannelCandidates(
            profile: profile,
            ownership: ownership,
            feedback: feedback,
            auth: auth,
            focusedClusterId: focusedClusterId,
            filterAI: filterAI,
            strictScreenAspect: strictScreenAspect,
            allowNSFW: allowNSFW,
            popularityStrategy: popularityStrategy,
            pageOffset: max(0, page - 1),
            includeSerendipity: focusedClusterId == nil,
            personalBaseline: personalBaseline
        )

        let overfetched = Self.filterScoreAndDiversify(
            candidates: rawPool,
            profile: profile,
            ownership: ownership,
            feedback: feedback,
            filterAI: filterAI,
            strictScreenAspect: strictScreenAspect,
            allowNSFW: allowNSFW,
            popularityStrategy: popularityStrategy,
            excludeRecentDailyExposures: true,
            maxPerArtist: 6,
            maxPerTag: 6,
            maxResults: max(targetCount * 5, 120)
        )
        let trustedArtists = Self.buildTrustedArtistKeys(profile: profile, personalBaseline: personalBaseline)

        return await finalizeWithVisualDedupAndPrewarm(
            rankedCandidates: overfetched,
            ownership: ownership,
            feedback: feedback,
            prewarmThumbnails: prewarmThumbnails,
            allowNSFW: allowNSFW,
            auth: auth,
            trustedArtistKeys: trustedArtists,
            maxPerArtist: 3,
            maxPerTag: 2,
            targetCount: targetCount,
            personalBaseline: personalBaseline
        )
    }

    // MARK: - 3. 单图种子「以图寻觅」多视角裂变召回与端侧视觉精排

    /// 在本地图库中毫秒级检索与当前种子风格、画师或色调最契合的存量壁纸（供顶部双屏搭配/本地相似快捷栏使用）
    public static func findLocalSimilarWallpapers(
        for seed: SeedWallpaperDescriptor,
        in wallpapers: [WallpaperItem],
        focusMode: SimilarExploreFocusMode = .comprehensive,
        activeAnchorTags: Set<String>? = nil,
        targetAspectCategories: Set<AspectCategory> = [],
        maxCount: Int = 6
    ) -> [LocalSimilarWallpaperMatch] {
        guard maxCount > 0, !wallpapers.isEmpty else { return [] }

        let selectable = seed.selectableAnchorTags(maxCount: 6)
        let activeEntries: [WallpaperTagEntry] = {
            if let explicit = activeAnchorTags {
                let lowerSet = Set(explicit.map { $0.lowercased() })
                return selectable.filter { lowerSet.contains($0.name.lowercased()) }
            }
            return selectable
        }()

        var activeTagByQuotaKey: [String: String] = [:]
        for entry in activeEntries {
            if focusMode == .colorAndMood && (entry.source == .character || entry.source == .copyright) {
                continue
            }
            let qk = AnimeTagKnowledgeBase.canonicalRecommendationQuotaTagKey(for: entry.name, isExplicitAnchor: true)
                ?? entry.name.lowercased()
            if activeTagByQuotaKey[qk] == nil {
                activeTagByQuotaKey[qk] = entry.name
            }
        }

        let seedAuthorId = seed.authorId?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().nonEmpty
        let seedAuthorName = seed.authorName?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().nonEmpty
        let seedPx = seed.resolvedPixivId?.lowercased()
        let seedWh = seed.resolvedWallhavenId?.lowercased()

        var scored: [LocalSimilarWallpaperMatch] = []
        scored.reserveCapacity(min(64, wallpapers.count))

        for wp in wallpapers where !wp.isGlobalBlocked {
            // 排除种子自身与完全同源副本（避免把同一张图当成相似搭配推荐）
            if wp.id == seed.id { continue }
            if let sHash = seed.localFileHash, !sHash.isEmpty, wp.fileHash == sHash { continue }
            if let px = seedPx, !px.isEmpty {
                if wp.sourcePlatform == .pixiv && wp.artworkId?.lowercased() == px { continue }
                if let page = wp.sourcePageUrl, PlatformMetadataFetcher.extractPixivIdFromSourceURL(page)?.lowercased() == px { continue }
            }
            if let wh = seedWh, !wh.isEmpty, wp.sourcePlatform == .wallhaven, wp.artworkId?.lowercased() == wh {
                continue
            }

            let wpAuthorId = wp.authorId?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().nonEmpty
            let wpAuthorName = wp.authorName?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().nonEmpty
            let isSameArtist: Bool = {
                if let sId = seedAuthorId, let wId = wpAuthorId, sId == wId, wp.sourcePlatform == seed.platform {
                    return true
                }
                if let sName = seedAuthorName, let wName = wpAuthorName, sName == wName {
                    return true
                }
                return false
            }()

            if focusMode == .sameArtist && seed.hasArtistIdentity && !isSameArtist {
                continue
            }

            var matchedTagNames: [String] = []
            if !activeTagByQuotaKey.isEmpty {
                var seenHitKeys = Set<String>()
                for t in wp.tags {
                    let qk = AnimeTagKnowledgeBase.canonicalRecommendationQuotaTagKey(for: t.name, isExplicitAnchor: true)
                        ?? t.name.lowercased()
                    if let display = activeTagByQuotaKey[qk], seenHitKeys.insert(qk).inserted {
                        matchedTagNames.append(display)
                    }
                }
            }

            let hexSim = DislikeSteeringEngine.computeHexColorSimilarity(wp.primaryHex, seed.primaryHex)
            let sameColorCat = (wp.standardColor == seed.standardColor)
            let sameBrightness = (wp.brightnessLevel == seed.brightnessLevel)
            let sameWarmth = (wp.warmthLevel == seed.warmthLevel)
            let sameStyle = (wp.styleCategory == seed.styleCategory)

            var totalScore: Double = 0.0
            switch focusMode {
            case .comprehensive:
                if isSameArtist { totalScore += 34.0 }
                totalScore += min(36.0, Double(matchedTagNames.count) * 16.5)
                if sameStyle { totalScore += 11.0 }
                if sameColorCat { totalScore += 10.0 }
                totalScore += hexSim * 10.0
                if sameBrightness { totalScore += 4.5 }
                if sameWarmth { totalScore += 3.5 }

            case .sameArtist:
                if isSameArtist { totalScore += 55.0 }
                totalScore += min(24.0, Double(matchedTagNames.count) * 12.0)
                if sameColorCat { totalScore += 8.0 }
                totalScore += hexSim * 8.0
                if sameStyle { totalScore += 6.0 }

            case .colorAndMood:
                if sameColorCat { totalScore += 28.0 }
                totalScore += hexSim * 26.0
                if sameBrightness { totalScore += 14.0 }
                if sameWarmth { totalScore += 10.0 }
                if sameStyle { totalScore += 12.0 }
                totalScore += min(16.0, Double(matchedTagNames.count) * 8.0)
                if isSameArtist { totalScore += 8.0 }
            }

            if !targetAspectCategories.isEmpty && targetAspectCategories.contains(wp.aspectCategory) {
                totalScore += 5.0
            } else if abs(wp.aspectRatioValue - seed.aspectRatioValue) < 0.25 {
                totalScore += 3.5
            }
            if wp.isFavorite {
                totalScore += 2.5
            }

            // 最低相关性门控（防止毫不相干的壁纸硬凑数）
            let minThreshold: Double = (focusMode == .colorAndMood) ? 38.0 : 24.0
            guard totalScore >= minThreshold else { continue }

            let badge: String = {
                if isSameArtist, let author = wp.authorName ?? seed.authorName, !author.isEmpty {
                    return "同画师 · @\(author)"
                }
                if focusMode == .colorAndMood, sameColorCat {
                    return "同色调 · \(wp.standardColor.displayName)系"
                }
                if let firstTag = matchedTagNames.first {
                    return "共鸣特征 · #\(firstTag)"
                }
                if sameColorCat && sameStyle {
                    return "\(wp.standardColor.displayName)调 · \(wp.styleCategory.rawValue)"
                }
                return "相近视觉氛围"
            }()

            scored.append(LocalSimilarWallpaperMatch(wallpaperId: wp.id, score: totalScore, reasonBadge: badge))
        }

        scored.sort { $0.score > $1.score }
        return Array(scored.prefix(maxCount))
    }

    public func fetchSimilarStyleRecommendations(
        for seed: SeedWallpaperDescriptor,
        profile: UserTasteProfile,
        ownership: LocalLibraryOwnershipIndex,
        feedback: RecommendationFeedbackStore,
        auth: SiteAuthBundle,
        focusMode: SimilarExploreFocusMode = .comprehensive,
        activeAnchorTags: Set<String>? = nil,
        filterAI: Bool,
        strictScreenAspect: Bool,
        allowNSFW: Bool = true,
        popularityStrategy: DiscoverPopularityStrategy = .hallOfFame,
        pageOffset: Int = 0,
        prewarmThumbnails: Bool = true,
        targetCount: Int = 24,
        personalBaseline: PersonalAestheticBaseline? = nil
    ) async -> FinalizedRecommendationBatch {
        var gathered: [RecommendationCandidate] = []
        let page = pageOffset + 1

        let allSelectable = seed.selectableAnchorTags(maxCount: 6)
        let chosenTagEntries: [WallpaperTagEntry] = {
            if let explicit = activeAnchorTags {
                let lowerExplicit = Set(explicit.map { $0.lowercased() })
                return allSelectable.filter { lowerExplicit.contains($0.name.lowercased()) }
            }
            return allSelectable
        }()

        // 若用户在控制台主动取消了部分标签、仅显式锁定少数特定标签芯片时，豁免该显式锁定主词自身的 2 张上限，其余伴随标签仍严格限流 2 张
        let exemptQuotaTagKeys: Set<String> = {
            guard focusMode != .colorAndMood,
                  let explicit = activeAnchorTags,
                  !explicit.isEmpty,
                  !allSelectable.isEmpty,
                  chosenTagEntries.count < allSelectable.count else {
                return []
            }
            var keys = Set<String>()
            for entry in chosenTagEntries {
                if let qk = AnimeTagKnowledgeBase.canonicalRecommendationQuotaTagKey(for: entry.name, isExplicitAnchor: true) {
                    keys.insert(qk)
                }
            }
            return keys
        }()

        // 1. 原站协同相似与同画师通道（单次请求零风控拉满 limit=160 原站协同池，充当高质量多页翻页主力）
        var collabRecalledCount = 0
        if let pxId = seed.resolvedPixivId, auth.pixivCookieHeader != nil {
            if focusMode != .sameArtist {
                let pxCollab = await fetchPixivCollaborativeSimilar(
                    seedIllustId: pxId,
                    seedTitle: seed.title,
                    seedHex: seed.primaryHex,
                    auth: auth,
                    allowNSFW: allowNSFW,
                    limit: 160,
                    pageOffset: pageOffset,
                    isDirectSeedMode: true
                )
                collabRecalledCount += pxCollab.count
                gathered.append(contentsOf: pxCollab)
            }

            if focusMode != .colorAndMood,
               let uid = seed.authorId, uid.allSatisfy(\.isNumber), !uid.isEmpty {
                let artistLimit = (focusMode == .sameArtist) ? 24 : 10
                let artistWorks = await fetchPixivArtistWorks(
                    authorId: uid,
                    authorName: seed.authorName ?? "同画师",
                    ownership: ownership,
                    feedback: feedback,
                    allowNSFW: allowNSFW,
                    pageOffset: pageOffset,
                    auth: auth,
                    limit: artistLimit
                )
                gathered.append(contentsOf: artistWorks)
            }
        }

        // 1A-Plus. Kaloscope 3.0 (4.4万画师分类头 × 高产名家交集) 同流派大师直连召回（从源头补充商业插画级神作，消灭业余同人凑数）
        if seed.styleCategory == .anime && focusMode != .sameArtist && prewarmThumbnails {
            let masterWorks = await recallStyleMatchedMasterArtistsForSeed(
                seed: seed,
                profile: profile,
                feedback: feedback,
                filterAI: filterAI,
                strictScreenAspect: strictScreenAspect,
                allowNSFW: allowNSFW,
                pageOffset: pageOffset,
                auth: auth
            )
            gathered.append(contentsOf: masterWorks)
        }

        // 1B. 「同画师佳作」专项多站补召回（支持免 Pixiv Cookie 检索画师名及 Danbooru/Yande.re/Konachan 画师作品）
        if focusMode == .sameArtist {
            if let authorName = seed.authorName?.trimmingCharacters(in: .whitespacesAndNewlines), !authorName.isEmpty {
                let artistReason = RecommendationReason(
                    kind: .favoriteArtist,
                    badgeText: "同画师佳作 · @\(authorName)",
                    detailText: "与《\(seed.title)》出自同一画师 @\(authorName) 的高赞作品",
                    anchorArtist: authorName
                )
                if auth.pixivCookieHeader == nil || seed.authorId == nil {
                    let pxByArtist = await fetchPixivByTag(
                        displayName: authorName,
                        booruTag: seed.authorId,
                        staticPixivTag: authorName,
                        styleHint: seed.styleCategory,
                        profile: profile,
                        reason: artistReason,
                        primaryHexHint: seed.primaryHex,
                        clusterId: "fav_artists",
                        filterAI: filterAI,
                        strictScreenAspect: strictScreenAspect,
                        allowNSFW: allowNSFW,
                        popularityStrategy: popularityStrategy,
                        page: page,
                        auth: auth
                    )
                    gathered.append(contentsOf: pxByArtist)
                }

                let booruArtistCandidate = seed.authorId?.trimmingCharacters(in: .whitespacesAndNewlines)
                    .nonEmpty
                    .flatMap { $0.allSatisfy(\.isNumber) ? nil : $0 }
                    ?? AnimeTagKnowledgeBase.reverseCanonicalBooruTag(for: authorName)
                if let bArtist = booruArtistCandidate {
                    let danArtist = await fetchDanbooruByTag(
                        booruTag: bArtist,
                        displayTag: authorName,
                        profile: profile,
                        feedback: feedback,
                        reason: artistReason,
                        primaryHexHint: seed.primaryHex,
                        clusterId: "fav_artists",
                        filterAI: filterAI,
                        strictScreenAspect: strictScreenAspect,
                        allowNSFW: allowNSFW,
                        popularityStrategy: popularityStrategy,
                        customMinFavThreshold: 25,
                        page: page,
                        auth: auth
                    )
                    gathered.append(contentsOf: danArtist)

                    let yanArtist = await fetchYandereByTag(
                        booruTag: bArtist,
                        displayTag: authorName,
                        profile: profile,
                        feedback: feedback,
                        reason: artistReason,
                        primaryHexHint: seed.primaryHex,
                        clusterId: "fav_artists",
                        strictScreenAspect: strictScreenAspect,
                        allowNSFW: allowNSFW,
                        popularityStrategy: popularityStrategy,
                        customMinScoreThreshold: 25,
                        page: page,
                        auth: auth
                    )
                    gathered.append(contentsOf: yanArtist)

                    let konaArtist = await fetchKonachanByTag(
                        booruTag: bArtist,
                        displayTag: authorName,
                        profile: profile,
                        feedback: feedback,
                        reason: artistReason,
                        primaryHexHint: seed.primaryHex,
                        clusterId: "fav_artists",
                        strictScreenAspect: strictScreenAspect,
                        allowNSFW: allowNSFW,
                        popularityStrategy: popularityStrategy,
                        customMinScoreThreshold: 18,
                        page: page,
                        auth: auth
                    )
                    gathered.append(contentsOf: konaArtist)
                }
            }
        }

        // 2. Wallhaven 官方 like:<id> 视觉风格相似搜索（支持翻页）
        let whSeedId: String? = seed.resolvedWallhavenId ?? (
            seed.platform == .wallhaven
                ? seed.artworkId?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                : nil
        )
        if focusMode != .sameArtist, let whId = whSeedId, !whId.isEmpty {
            let whSimilar = await fetchWallhavenSimilar(
                wallhavenId: whId,
                seedTitle: seed.title,
                styleHint: seed.styleCategory,
                filterAI: filterAI,
                allowNSFW: allowNSFW,
                page: page,
                auth: auth
            )
            gathered.append(contentsOf: whSimilar)
        }

        // 3. 按当前探索维度提取参与检索的核心标签，跨源向 Pixiv (支持 Premium 全站高赞) + Danbooru + Yande.re + Konachan 扇出
        if focusMode != .sameArtist || gathered.count < 6 {
            let effectiveTagsForRecall: [WallpaperTagEntry] = {
                if focusMode == .colorAndMood {
                    let moodOnly = chosenTagEntries.filter { $0.source != .character && $0.source != .copyright }
                    return moodOnly
                }
                return chosenTagEntries
            }()

            var seenSeedQuotaKeys = Set<String>()
            var topSeedTagTriples: [(display: String, booru: String?, pixiv: String?)] = []
            // 当原站协同图谱已召回充足同画风候选时，收缩泛标签直搜扇出至最多 2 个核心特征，杜绝泛 IP 杂图反客为主
            let maxTagFanout = (collabRecalledCount >= 8 && focusMode == .comprehensive) ? 2 : 4
            for entry in effectiveTagsForRecall {
                let qKey = AnimeTagKnowledgeBase.canonicalRecommendationQuotaTagKey(for: entry.name, isExplicitAnchor: true)
                    ?? entry.name.lowercased()
                guard seenSeedQuotaKeys.insert(qKey).inserted else { continue }
                let b = AnimeTagKnowledgeBase.reverseCanonicalBooruTag(for: entry.name)
                let px = AnimeTagKnowledgeBase.reversePixivQueryTag(for: entry.name, booruTag: b)
                topSeedTagTriples.append((entry.name, b, px))
                if topSeedTagTriples.count >= maxTagFanout { break }
            }

            for (tagIdx, triple) in topSeedTagTriples.enumerated() {
                let isPrimarySeedTag = (tagIdx < 2)
                let badgePrefix = (focusMode == .colorAndMood) ? "同氛围特征" : "相似元素"
                let reason = RecommendationReason(
                    kind: .similarToSeed,
                    badgeText: "\(badgePrefix) · #\(triple.display)",
                    detailText: "与《\(seed.title)》共享核心特征 #\(triple.display)",
                    anchorTag: triple.display
                )

                if seed.styleCategory != .minimalist && (isPrimarySeedTag || tagIdx % 2 == 0) {
                    let pxByTag = await fetchPixivByTag(
                        displayName: triple.display,
                        booruTag: triple.booru,
                        staticPixivTag: triple.pixiv,
                        styleHint: seed.styleCategory,
                        profile: profile,
                        reason: reason,
                        primaryHexHint: seed.primaryHex,
                        clusterId: nil,
                        filterAI: filterAI,
                        strictScreenAspect: strictScreenAspect,
                        allowNSFW: allowNSFW,
                        popularityStrategy: popularityStrategy,
                        page: page,
                        auth: auth
                    )
                    gathered.append(contentsOf: pxByTag)
                }

                if (seed.styleCategory == .anime || triple.booru != nil), let bt = triple.booru {
                    let dan = await fetchDanbooruByTag(
                        booruTag: bt,
                        displayTag: triple.display,
                        profile: profile,
                        feedback: feedback,
                        reason: reason,
                        primaryHexHint: seed.primaryHex,
                        clusterId: nil,
                        filterAI: filterAI,
                        strictScreenAspect: strictScreenAspect,
                        allowNSFW: allowNSFW,
                        popularityStrategy: popularityStrategy,
                        page: page,
                        auth: auth
                    )
                    gathered.append(contentsOf: dan)

                    if isPrimarySeedTag {
                        let yan = await fetchYandereByTag(
                            booruTag: bt,
                            displayTag: triple.display,
                            profile: profile,
                            feedback: feedback,
                            reason: reason,
                            primaryHexHint: seed.primaryHex,
                            clusterId: nil,
                            strictScreenAspect: strictScreenAspect,
                            allowNSFW: allowNSFW,
                            popularityStrategy: popularityStrategy,
                            page: page,
                            auth: auth
                        )
                        gathered.append(contentsOf: yan)

                        if tagIdx == 0 {
                            let kona = await fetchKonachanByTag(
                                booruTag: bt,
                                displayTag: triple.display,
                                profile: profile,
                                feedback: feedback,
                                reason: reason,
                                primaryHexHint: seed.primaryHex,
                                clusterId: nil,
                                strictScreenAspect: strictScreenAspect,
                                allowNSFW: allowNSFW,
                                popularityStrategy: popularityStrategy,
                                page: page,
                                auth: auth
                            )
                            gathered.append(contentsOf: kona)
                        }
                    }
                }
            }
        }

        // 4. Wallhaven 同题材与色调氛围检索（对二次元非色调模式严格要求具备明确关键词，禁止无关键词按色号盲搜引发写实怪图乱入）
        if focusMode != .sameArtist || gathered.isEmpty {
            let moodTags = (focusMode == .colorAndMood)
                ? chosenTagEntries.filter { $0.source != .character && $0.source != .copyright }
                : chosenTagEntries
            let whKeyword = moodTags.compactMap { AnimeTagKnowledgeBase.reverseWallhavenQueryTerm(for: $0.name) }.first
            let allowWallhavenQuery = (focusMode == .colorAndMood) || (seed.styleCategory != .anime) || (whKeyword != nil)

            if allowWallhavenQuery {
                let shouldUseColorHex = (focusMode == .colorAndMood)
                    || (whKeyword == nil && !DislikeSteeringEngine.isColorSoftPenalized(seed.standardColor, in: feedback))
                let whColor = shouldUseColorHex ? Self.closestWallhavenColorHex(to: seed.standardColor) : nil

                let whFallbackReason = RecommendationReason(
                    kind: .similarToSeed,
                    badgeText: "同氛围色调 · \(seed.standardColor.displayName)系",
                    detailText: "与《\(seed.title)》拥有相近的\(seed.standardColor.displayName)调与\(seed.styleCategory.rawValue)质感",
                    anchorTag: whKeyword
                )
                let whMood = await fetchWallhavenByQuery(
                    keyword: (focusMode == .colorAndMood) ? nil : whKeyword,
                    style: seed.styleCategory,
                    colorHexParam: whColor,
                    targetAspects: profile.targetAspectCategories,
                    profile: profile,
                    feedback: feedback,
                    reason: whFallbackReason,
                    clusterId: nil,
                    filterAI: filterAI,
                    strictScreenAspect: strictScreenAspect,
                    allowNSFW: allowNSFW,
                    popularityStrategy: popularityStrategy,
                    page: page,
                    auth: auth
                )
                gathered.append(contentsOf: whMood)
            }
        }

        let seedScoringContext = SeedScoringContext(
            seed: seed,
            focusMode: focusMode,
            activeAnchorTags: activeAnchorTags
        )
        let poolMaxPerArtist = (focusMode == .sameArtist) ? 0 : 6
        let pageMaxPerArtist = (focusMode == .sameArtist) ? 0 : 3

        var overfetched = Self.filterScoreAndDiversify(
            candidates: gathered,
            profile: profile,
            ownership: ownership,
            feedback: feedback,
            filterAI: filterAI,
            strictScreenAspect: strictScreenAspect,
            allowNSFW: allowNSFW,
            popularityStrategy: popularityStrategy,
            excludeRecentDailyExposures: true,
            maxPerArtist: poolMaxPerArtist,
            maxPerTag: 6,
            maxResults: max(targetCount * 5, 120),
            seedContext: seedScoringContext,
            exemptQuotaTagKeys: exemptQuotaTagKeys
        )
        // 若冷门种子在排除近期已展示记录后候选不足一页，仅在首轮检索时优雅补入未入库且未点不喜欢的匹配项避免空屏
        if pageOffset == 0 && overfetched.count < max(12, targetCount) {
            let relaxed = Self.filterScoreAndDiversify(
                candidates: gathered,
                profile: profile,
                ownership: ownership,
                feedback: feedback,
                filterAI: filterAI,
                strictScreenAspect: strictScreenAspect,
                allowNSFW: allowNSFW,
                popularityStrategy: popularityStrategy,
                excludeRecentDailyExposures: false,
                maxPerArtist: poolMaxPerArtist,
                maxPerTag: 6,
                maxResults: max(targetCount * 5, 120),
                seedContext: seedScoringContext,
                exemptQuotaTagKeys: exemptQuotaTagKeys
            )
            var existingKeys = Set(overfetched.map(\.uniqueKey))
            for item in relaxed where existingKeys.insert(item.uniqueKey).inserted {
                overfetched.append(item)
                if overfetched.count >= max(targetCount * 3, 60) { break }
            }
        }
        let trustedArtists = Self.buildTrustedArtistKeys(
            profile: profile,
            personalBaseline: personalBaseline,
            seed: seed
        )

        return await finalizeWithVisualDedupAndPrewarm(
            rankedCandidates: overfetched,
            ownership: ownership,
            feedback: feedback,
            prewarmThumbnails: prewarmThumbnails,
            allowNSFW: allowNSFW,
            auth: auth,
            trustedArtistKeys: trustedArtists,
            maxPerArtist: pageMaxPerArtist,
            maxPerTag: 2,
            targetCount: targetCount,
            seedForVisualRerank: seed,
            focusMode: focusMode,
            exemptQuotaTagKeys: exemptQuotaTagKeys,
            personalBaseline: personalBaseline
        )
    }

    // MARK: - 多通道并发联邦召回调度器

    private struct TagRecallPlanSlot: Sendable {
        let tag: TagAffinity?
        let styleCategory: WallpaperStyleCategory
        let dominantColor: StandardColorCategory
        let dominantHex: String
        let clusterId: String
        let clusterTitle: String
        let tagPage: Int
        let slotIndex: Int
    }

    private func recallMultiChannelCandidates(
        profile: UserTasteProfile,
        ownership: LocalLibraryOwnershipIndex,
        feedback: RecommendationFeedbackStore,
        auth: SiteAuthBundle,
        focusedClusterId: String? = nil,
        filterAI: Bool = true,
        strictScreenAspect: Bool = true,
        allowNSFW: Bool = true,
        popularityStrategy: DiscoverPopularityStrategy = .hallOfFame,
        pageOffset: Int = 0,
        includeSerendipity: Bool = true,
        personalBaseline: PersonalAestheticBaseline? = nil
    ) async -> [RecommendationCandidate] {
        let activeClusters: [TasteInterestCluster] = {
            if let focusId = focusedClusterId,
               let matched = profile.clusters.first(where: { $0.id == focusId }) {
                return [matched]
            }
            return Array(profile.clusters.prefix(5))
        }()

        // 构建去重后的多标签轮换扇出槽位（确保单标签限制最多 2 张后，单次召回拥有最多 8 个互不冲突的多元喜爱标签）
        let tagRecallSlots: [TagRecallPlanSlot] = {
            if focusedClusterId == "collab_style" || focusedClusterId == "fav_artists" {
                return []
            }
            let steeredKeys = Set(
                DislikeSteeringEngine.activeSteeredConcepts(profile: profile, feedback: feedback)
                    .map(\.entry.conceptKey)
            )
            var slots: [TagRecallPlanSlot] = []
            var usedQuotaKeys = Set<String>()

            func quotaKey(for affinity: TagAffinity) -> String {
                AnimeTagKnowledgeBase.canonicalRecommendationQuotaTagKey(
                    for: affinity.displayName,
                    isExplicitAnchor: true
                ) ?? (affinity.booruQueryTag ?? affinity.displayName).lowercased()
            }

            func isHealthy(_ affinity: TagAffinity) -> Bool {
                let ck = (affinity.booruQueryTag ?? affinity.displayName).lowercased()
                return !steeredKeys.contains(ck)
            }

            if let focusId = focusedClusterId,
               let focusCluster = activeClusters.first(where: { $0.id == focusId }) {
                // 单兴趣簇聚焦模式：优先铺开该子簇内全部健康核心标签，并补充同题材审美标签至最多 5 个不同标签槽位
                let healthyCore = focusCluster.coreTags.filter(isHealthy)
                let basePool = healthyCore.isEmpty ? focusCluster.coreTags : healthyCore
                let supplemental = (profile.topAestheticTags + profile.topCharactersAndIPs).filter(isHealthy)
                let mergedPool = basePool + supplemental

                if mergedPool.isEmpty {
                    slots.append(
                        TagRecallPlanSlot(
                            tag: nil,
                            styleCategory: focusCluster.styleCategory,
                            dominantColor: focusCluster.dominantColor,
                            dominantHex: focusCluster.dominantHex,
                            clusterId: focusCluster.id,
                            clusterTitle: focusCluster.title,
                            tagPage: pageOffset + 1,
                            slotIndex: 0
                        )
                    )
                } else {
                    let start = (pageOffset * 2) % max(1, basePool.count)
                    let rotatedBase = Array((basePool + basePool).dropFirst(start).prefix(basePool.count))
                    for candTag in (rotatedBase + supplemental) {
                        let qk = quotaKey(for: candTag)
                        guard usedQuotaKeys.insert(qk).inserted else { continue }
                        let effectivePage = (pageOffset / max(1, min(3, basePool.count))) + 1
                        slots.append(
                            TagRecallPlanSlot(
                                tag: candTag,
                                styleCategory: focusCluster.styleCategory,
                                dominantColor: focusCluster.dominantColor,
                                dominantHex: focusCluster.dominantHex,
                                clusterId: focusCluster.id,
                                clusterTitle: focusCluster.title,
                                tagPage: effectivePage,
                                slotIndex: slots.count
                            )
                        )
                        if slots.count >= 5 { break }
                    }
                }
                return slots
            }

            // 全局多元推荐模式：1) 先为每个活跃兴趣子簇选出互不重复的代表标签
            for cluster in activeClusters {
                let primaryChoice = DislikeSteeringEngine.selectSteeredPositiveTag(
                    for: cluster,
                    profile: profile,
                    feedback: feedback,
                    pageOffset: pageOffset
                )
                let candidatesInCluster: [TagAffinity] = {
                    var arr: [TagAffinity] = []
                    if let p = primaryChoice { arr.append(p) }
                    for t in cluster.coreTags where isHealthy(t) && !arr.contains(t) {
                        arr.append(t)
                    }
                    for t in cluster.coreTags where !arr.contains(t) {
                        arr.append(t)
                    }
                    return arr
                }()

                var pickedTag: TagAffinity? = nil
                for t in candidatesInCluster {
                    let qk = quotaKey(for: t)
                    if usedQuotaKeys.insert(qk).inserted {
                        pickedTag = t
                        break
                    }
                }
                if pickedTag == nil && !cluster.coreTags.isEmpty {
                    continue
                }

                let tPage = (cluster.coreTags.count > 1 && pageOffset > 0)
                    ? ((pageOffset / min(3, cluster.coreTags.count)) + 1)
                    : (pageOffset + 1)
                slots.append(
                    TagRecallPlanSlot(
                        tag: pickedTag,
                        styleCategory: cluster.styleCategory,
                        dominantColor: cluster.dominantColor,
                        dominantHex: cluster.dominantHex,
                        clusterId: cluster.id,
                        clusterTitle: cluster.title,
                        tagPage: tPage,
                        slotIndex: slots.count
                    )
                )
            }

            // 2) 再从全局喜爱角色/IP 与高分审美标签池中按翻页轮换补充其他未出场标签，凑齐最多 8 个不同标签槽位
            let fallbackColor = profile.preferredColors.first ?? .blue
            let fallbackStyle: WallpaperStyleCategory = profile.prefersAnimeFocus ? .anime : (profile.styleShares.first?.style ?? .nature)
            let extraCandidates = (profile.topCharactersAndIPs + profile.topAestheticTags + profile.clusters.flatMap(\.coreTags))
                .filter { isHealthy($0) && ($0.booruQueryTag != nil || $0.pixivQueryTag != nil || $0.wallhavenQueryTerm != nil) }

            if !extraCandidates.isEmpty && slots.count < 8 {
                let shift = (pageOffset * 3) % extraCandidates.count
                let rotatedExtras = Array((extraCandidates + extraCandidates).dropFirst(shift).prefix(extraCandidates.count))
                for extraTag in rotatedExtras {
                    let qk = quotaKey(for: extraTag)
                    guard usedQuotaKeys.insert(qk).inserted else { continue }
                    let isChar = (extraTag.dominantSource == .character || extraTag.dominantSource == .copyright)
                    let resolvedStyle: WallpaperStyleCategory = isChar ? .anime : fallbackStyle
                    let matchedCluster = profile.clusters.first(where: { $0.coreTags.contains(where: { $0.id == extraTag.id }) })
                        ?? profile.clusters.first(where: { $0.styleCategory == resolvedStyle })
                    let extraPage = (pageOffset / max(1, min(4, extraCandidates.count))) + 1
                    slots.append(
                        TagRecallPlanSlot(
                            tag: extraTag,
                            styleCategory: matchedCluster?.styleCategory ?? resolvedStyle,
                            dominantColor: matchedCluster?.dominantColor ?? fallbackColor,
                            dominantHex: matchedCluster?.dominantHex ?? "#2F3E63",
                            clusterId: matchedCluster?.id ?? "style_\(resolvedStyle.rawValue)",
                            clusterTitle: matchedCluster?.title ?? "\(resolvedStyle.rawValue) · \(extraTag.displayName)",
                            tagPage: extraPage,
                            slotIndex: slots.count
                        )
                    )
                    if slots.count >= 8 { break }
                }
            }

            return slots
        }()

        let hasPixivAuth = (auth.pixivCookieHeader != nil)
        let page = pageOffset + 1

        return await withTaskGroup(of: [RecommendationCandidate].self) { group in
            // 通道 A：单图协同过滤同画风裂变（Pixiv Recommend 支持 nextIds 深层切片 / Wallhaven like:）
            if focusedClusterId == nil || focusedClusterId == "collab_style" {
                let pixivSeeds = profile.seedAnchors.filter { $0.platform == .pixiv }
                if hasPixivAuth, !pixivSeeds.isEmpty {
                    let seedCycle = max(1, pixivSeeds.count)
                    let startIdx = (pageOffset * 2) % seedCycle
                    let deepBatchIndex = (pageOffset * 2) / seedCycle
                    let rotatedSeeds = Array((pixivSeeds + pixivSeeds).dropFirst(startIdx).prefix(2))
                    for seed in rotatedSeeds {
                        group.addTask {
                            await self.fetchPixivCollaborativeSimilar(
                                seedIllustId: seed.artworkId,
                                seedTitle: seed.title,
                                seedHex: seed.primaryHex,
                                auth: auth,
                                allowNSFW: allowNSFW,
                                limit: 80,
                                pageOffset: deepBatchIndex,
                                isDirectSeedMode: false
                            )
                        }
                    }
                }

                // 通道 A2：从用户本地收藏推演出的 Kaloscope 同流派知名大师直连召回（全模式对齐收藏级商业画功）
                if let masterPool = personalBaseline?.inferredMasterArtists, !masterPool.isEmpty {
                    let blockedLower = feedback.blockedArtists
                    let healthyMasters = masterPool.filter { tag in
                        !blockedLower.contains(tag) && !blockedLower.contains("web:\(tag)") && !blockedLower.contains("name:\(tag)")
                    }
                    if !healthyMasters.isEmpty {
                        let pickCount = min(4, healthyMasters.count)
                        let mStart = (pageOffset * pickCount) % healthyMasters.count
                        let mDeepPage = ((pageOffset * pickCount) / healthyMasters.count) + 1
                        let selectedMasters = Array((healthyMasters + healthyMasters).dropFirst(mStart).prefix(pickCount))
                        for artistTag in selectedMasters {
                            group.addTask {
                                await self.fetchMasterArtistWorksFromDanbooru(
                                    artistTag: artistTag,
                                    seedTitle: nil,
                                    primaryHexHint: "#2C3A57",
                                    sourceSeedId: nil,
                                    filterAI: filterAI,
                                    strictScreenAspect: strictScreenAspect,
                                    allowNSFW: allowNSFW,
                                    profile: profile,
                                    page: mDeepPage,
                                    auth: auth
                                )
                            }
                        }
                    }
                }

                let whSeeds = profile.seedAnchors.filter { $0.platform == .wallhaven }
                if !whSeeds.isEmpty {
                    let whIdx = pageOffset % whSeeds.count
                    let whPage = (pageOffset / whSeeds.count) + 1
                    let whSeed = whSeeds[whIdx]
                    group.addTask {
                        await self.fetchWallhavenSimilar(
                            wallhavenId: whSeed.artworkId,
                            seedTitle: whSeed.title,
                            styleHint: whSeed.styleCategory,
                            filterAI: filterAI,
                            allowNSFW: allowNSFW,
                            page: whPage,
                            auth: auth
                        )
                    }
                }
            }

            // 通道 B：喜爱画师未入库新作追踪（自动跳过已入库与已曝光 ID，随「换一批」向画师作品集深处轮换）
            if focusedClusterId == nil || focusedClusterId == "fav_artists" {
                let allArtists = profile.topArtists
                if !allArtists.isEmpty {
                    let artistStart = (pageOffset * 2) % allArtists.count
                    let artistDeepOffset = (pageOffset * 2) / allArtists.count
                    let rotatedArtists = Array((allArtists + allArtists).dropFirst(artistStart).prefix(min(2, allArtists.count)))
                    for artist in rotatedArtists {
                        if hasPixivAuth, artist.platform == .pixiv,
                           let uid = artist.authorId, uid.allSatisfy(\.isNumber), !uid.isEmpty {
                            group.addTask {
                                await self.fetchPixivArtistWorks(
                                    authorId: uid,
                                    authorName: artist.authorName,
                                    ownership: ownership,
                                    feedback: feedback,
                                    allowNSFW: allowNSFW,
                                    pageOffset: artistDeepOffset,
                                    auth: auth,
                                    limit: 10
                                )
                            }
                        } else if let booruArtist = AnimeTagKnowledgeBase.reverseCanonicalBooruTag(for: artist.authorId ?? artist.authorName) {
                            let reason = RecommendationReason(
                                kind: .favoriteArtist,
                                badgeText: "喜爱画师 · @\(artist.authorName)",
                                detailText: "你在本地图库收藏或收录了 \(artist.wallpaperCount) 张 @\(artist.authorName) 的作品",
                                anchorArtist: artist.authorName
                            )
                            group.addTask {
                                await self.fetchDanbooruByTag(
                                    booruTag: booruArtist,
                                    displayTag: artist.authorName,
                                    profile: profile,
                                    feedback: feedback,
                                    reason: reason,
                                    primaryHexHint: "#313D5A",
                                    clusterId: "fav_artists",
                                    filterAI: filterAI,
                                    strictScreenAspect: strictScreenAspect,
                                    allowNSFW: allowNSFW,
                                    popularityStrategy: popularityStrategy,
                                    customMinFavThreshold: 25,
                                    page: artistDeepOffset + 1,
                                    auth: auth
                                )
                            }
                        }
                    }
                }
            }

            // 通道 C & D：按去重后的多元标签槽位跨站礼貌扇出（Pixiv Premium 全站高赞 + Danbooru + Yande.re 画集源 + Konachan + Wallhaven）
            for slot in tagRecallSlots {
                let chosenTag = slot.tag
                let tagPage = slot.tagPage
                let booruTag = chosenTag?.booruQueryTag
                let whTerm = chosenTag?.wallhavenQueryTerm
                let staticPixivTag = chosenTag?.pixivQueryTag
                let tagLabel = chosenTag?.displayName ?? slot.styleCategory.rawValue

                let isCharacterOrIP = (chosenTag?.dominantSource == .character || chosenTag?.dominantSource == .copyright)
                let aestheticBadgeTitle = chosenTag != nil
                    ? "同频审美 · #\(tagLabel)"
                    : "同频审美 · \(slot.clusterTitle)"
                let clusterReason = RecommendationReason(
                    kind: isCharacterOrIP ? .characterOrIP : .aestheticCluster,
                    badgeText: isCharacterOrIP ? "挚爱角色/IP · #\(tagLabel)" : aestheticBadgeTitle,
                    detailText: "契合你偏好的「\(slot.clusterTitle)」与\(slot.dominantColor.displayName)调特征",
                    anchorTag: chosenTag?.displayName
                )

                let isPrimarySlot = (slot.slotIndex < 3)
                let usePixivForSlot = slot.styleCategory != .minimalist && (isPrimarySlot || slot.slotIndex % 2 == 1)
                let useDanbooruForSlot = (slot.styleCategory == .anime || isCharacterOrIP) && (isPrimarySlot || slot.slotIndex % 2 == 0)
                let useYandereForSlot = (slot.styleCategory == .anime || isCharacterOrIP) && (isPrimarySlot || slot.slotIndex == 3 || slot.slotIndex == 5)
                let useKonachanForSlot = (slot.styleCategory == .anime || isCharacterOrIP) && (slot.slotIndex == 0 || slot.slotIndex == 4)
                // 二次元方向严格要求有明确英文检索词才查 Wallhaven，杜绝无词色号盲搜混入写实杂图
                let useWallhavenForSlot = (slot.styleCategory != .anime && isPrimarySlot) || (!isCharacterOrIP && whTerm != nil)

                // Pixiv 高收藏（Premium 账号走 order=popular_d + blt；普通账号走高阶 users入り + popular 殿堂榜）标签直搜主力通道
                if usePixivForSlot {
                    group.addTask {
                        await self.fetchPixivByTag(
                            displayName: tagLabel,
                            booruTag: booruTag,
                            staticPixivTag: staticPixivTag,
                            styleHint: slot.styleCategory,
                            profile: profile,
                            reason: clusterReason,
                            primaryHexHint: slot.dominantHex,
                            clusterId: slot.clusterId,
                            filterAI: filterAI,
                            strictScreenAspect: strictScreenAspect,
                            allowNSFW: allowNSFW,
                            popularityStrategy: popularityStrategy,
                            page: tagPage,
                            auth: auth
                        )
                    }
                }

                if let bt = booruTag {
                    if useDanbooruForSlot {
                        group.addTask {
                            await self.fetchDanbooruByTag(
                                booruTag: bt,
                                displayTag: tagLabel,
                                profile: profile,
                                feedback: feedback,
                                reason: clusterReason,
                                primaryHexHint: slot.dominantHex,
                                clusterId: slot.clusterId,
                                filterAI: filterAI,
                                strictScreenAspect: strictScreenAspect,
                                allowNSFW: allowNSFW,
                                popularityStrategy: popularityStrategy,
                                page: tagPage,
                                auth: auth
                            )
                        }
                    }
                    if useYandereForSlot {
                        group.addTask {
                            await self.fetchYandereByTag(
                                booruTag: bt,
                                displayTag: tagLabel,
                                profile: profile,
                                feedback: feedback,
                                reason: clusterReason,
                                primaryHexHint: slot.dominantHex,
                                clusterId: slot.clusterId,
                                strictScreenAspect: strictScreenAspect,
                                allowNSFW: allowNSFW,
                                popularityStrategy: popularityStrategy,
                                page: tagPage,
                                auth: auth
                            )
                        }
                    }
                    if useKonachanForSlot {
                        group.addTask {
                            await self.fetchKonachanByTag(
                                booruTag: bt,
                                displayTag: tagLabel,
                                profile: profile,
                                feedback: feedback,
                                reason: clusterReason,
                                primaryHexHint: slot.dominantHex,
                                clusterId: slot.clusterId,
                                strictScreenAspect: strictScreenAspect,
                                allowNSFW: allowNSFW,
                                popularityStrategy: popularityStrategy,
                                page: tagPage,
                                auth: auth
                            )
                        }
                    }
                }

                // Wallhaven 高清宽屏检索（仅当无具体关键词时才可选注入主色调，彻底避免 colors 硬锁筛空高收藏佳作）
                if useWallhavenForSlot {
                    let colorParam = (whTerm == nil && pageOffset % 2 == 1 && !DislikeSteeringEngine.isColorSoftPenalized(slot.dominantColor, in: feedback))
                        ? Self.closestWallhavenColorHex(to: slot.dominantColor)
                        : nil
                    group.addTask {
                        await self.fetchWallhavenByQuery(
                            keyword: whTerm,
                            style: slot.styleCategory,
                            colorHexParam: colorParam,
                            targetAspects: profile.targetAspectCategories,
                            profile: profile,
                            feedback: feedback,
                            reason: clusterReason,
                            clusterId: slot.clusterId,
                            filterAI: filterAI,
                            strictScreenAspect: strictScreenAspect,
                            allowNSFW: allowNSFW,
                            popularityStrategy: popularityStrategy,
                            page: tagPage,
                            auth: auth
                        )
                    }
                }
            }

            // 通道 E：15% 破茧奇遇与冷启动 4K 精选（二次元重度用户不混入 Bing 写实新闻摄影，保持纯粹插画画风）
            if includeSerendipity {
                group.addTask {
                    await self.fetchSerendipityCandidates(
                        profile: profile,
                        filterAI: filterAI,
                        allowNSFW: allowNSFW,
                        page: page,
                        auth: auth
                    )
                }
                let animeDominantShare = profile.styleShares.first(where: { $0.style == .anime })?.share ?? 0.0
                if page == 1 && !(profile.prefersAnimeFocus && animeDominantShare >= 0.55) {
                    group.addTask {
                        await self.fetchBingDaily4KCandidates()
                    }
                }
            }

            var combined: [RecommendationCandidate] = []
            for await partial in group {
                combined.append(contentsOf: partial)
            }
            return combined
        }
    }

    // MARK: - 各站点具体协议实现

    /// 1A. Pixiv 官方单图协同相似推荐接口 (/ajax/illust/{id}/recommend/init + nextIds 深翻页支持)
    private func fetchPixivCollaborativeSimilar(
        seedIllustId: String,
        seedTitle: String,
        seedHex: String,
        auth: SiteAuthBundle,
        allowNSFW: Bool = true,
        limit: Int,
        pageOffset: Int = 0,
        isDirectSeedMode: Bool
    ) async -> [RecommendationCandidate] {
        let cleanId = seedIllustId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanId.isEmpty,
              let url = URL(string: "https://www.pixiv.net/ajax/illust/\(cleanId)/recommend/init?limit=\(limit)&lang=zh") else {
            return []
        }

        await waitPoliteSlot(forDomain: "pixiv.net")

        var req = URLRequest(url: url)
        req.timeoutInterval = 12.0
        auth.applyPixivHeaders(to: &req, referer: "https://www.pixiv.net/artworks/\(cleanId)")
        req.setValue("zh-CN,zh;q=0.9,ja;q=0.8,en;q=0.7", forHTTPHeaderField: "Accept-Language")
        req.setValue("application/json", forHTTPHeaderField: "Accept")

        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse,
              (200...299).contains(http.statusCode) else {
            return []
        }

        let shortSeedTitle = seedTitle.count > 12 ? String(seedTitle.prefix(12)) + "…" : seedTitle
        let reason = RecommendationReason(
            kind: isDirectSeedMode ? .similarToSeed : .collaborativeStyle,
            badgeText: "同画风推荐 · 源自《\(shortSeedTitle)》",
            detailText: "基于你在图库中喜爱的《\(seedTitle)》经协同审美图谱发现的同画风佳作"
        )

        let seedKey = "pixiv:\(cleanId)"

        // 当处于深翻页（pageOffset > 0）时，从 nextIds 后续协同相似池中按偏移拉取全新批次
        if pageOffset > 0,
           let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let body = root["body"] as? [String: Any],
           let nextIds = (body["nextIds"] as? [Any])?.compactMap({ Self.flexibleString($0) }),
           !nextIds.isEmpty {
            let chunk = max(12, min(20, limit))
            let start = ((pageOffset - 1) * chunk) % nextIds.count
            let selectedIds = Array((nextIds + nextIds).dropFirst(start).prefix(chunk))
            var comps = URLComponents(string: "https://www.pixiv.net/ajax/illust/recommend/illusts")
            var qItems = selectedIds.map { URLQueryItem(name: "illust_ids[]", value: $0) }
            qItems.append(URLQueryItem(name: "lang", value: "zh"))
            comps?.queryItems = qItems
            if let moreURL = comps?.url {
                await waitPoliteSlot(forDomain: "pixiv.net")
                var moreReq = URLRequest(url: moreURL)
                moreReq.timeoutInterval = 12.0
                auth.applyPixivHeaders(to: &moreReq, referer: "https://www.pixiv.net/artworks/\(cleanId)")
                moreReq.setValue("application/json", forHTTPHeaderField: "Accept")
                if let (moreData, moreResp) = try? await URLSession.shared.data(for: moreReq),
                   let moreHttp = moreResp as? HTTPURLResponse,
                   (200...299).contains(moreHttp.statusCode) {
                    let deepParsed = Self.parsePixivIllustSummaries(
                        fromRecommendJSON: moreData,
                        allowNSFW: allowNSFW,
                        reason: reason,
                        primaryHexHint: seedHex,
                        clusterId: "collab_style",
                        sourceSeedId: seedKey
                    )
                    if !deepParsed.isEmpty {
                        return deepParsed
                    }
                }
            }
        }

        return Self.parsePixivIllustSummaries(
            fromRecommendJSON: data,
            allowNSFW: allowNSFW,
            reason: reason,
            primaryHexHint: seedHex,
            clusterId: "collab_style",
            sourceSeedId: seedKey
        )
    }

    /// 1B. Pixiv 喜爱画师未入库作品直拉（自动排除本地已拥有与近期已曝光 ID，随翻页深入挖掘画师作品集）
    private func fetchPixivArtistWorks(
        authorId: String,
        authorName: String,
        ownership: LocalLibraryOwnershipIndex,
        feedback: RecommendationFeedbackStore,
        allowNSFW: Bool = true,
        pageOffset: Int = 0,
        auth: SiteAuthBundle,
        limit: Int
    ) async -> [RecommendationCandidate] {
        let cleanUid = authorId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleanUid.allSatisfy(\.isNumber), !cleanUid.isEmpty,
              let allURL = URL(string: "https://www.pixiv.net/ajax/user/\(cleanUid)/profile/all?lang=zh") else {
            return []
        }

        await waitPoliteSlot(forDomain: "pixiv.net")
        var allReq = URLRequest(url: allURL)
        allReq.timeoutInterval = 12.0
        auth.applyPixivHeaders(to: &allReq, referer: "https://www.pixiv.net/users/\(cleanUid)")
        allReq.setValue("application/json", forHTTPHeaderField: "Accept")

        guard let (allData, allResp) = try? await URLSession.shared.data(for: allReq),
              let http = allResp as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: allData) as? [String: Any],
              (json["error"] as? Bool) == false,
              let body = json["body"] as? [String: Any],
              let illustDict = body["illusts"] as? [String: Any] else {
            return []
        }

        // 先剔除本地已拥有及之前批次已推荐展示过的 Pixiv ID，确保每次「换一批」都拉取全新作品
        let unownedUnseenIds = illustDict.keys
            .filter { id in
                guard id.allSatisfy(\.isNumber) else { return false }
                if ownership.ownedPixivIds.contains(id) { return false }
                if feedback.recentDailyExposedAt["pixiv:\(id)"] != nil { return false }
                if feedback.dismissedCandidateKeys.contains("pixiv:\(id)") { return false }
                if feedback.softDislikedCandidateKeys.contains("pixiv:\(id)") { return false }
                return true
            }
            .sorted { (Int64($0) ?? 0) > (Int64($1) ?? 0) }

        guard !unownedUnseenIds.isEmpty else { return [] }
        let chunk = max(4, min(14, limit))
        let sliceStart = (pageOffset * chunk) % unownedUnseenIds.count
        let sortedIds = Array((unownedUnseenIds + unownedUnseenIds).dropFirst(sliceStart).prefix(min(chunk, unownedUnseenIds.count)))

        guard !sortedIds.isEmpty else { return [] }

        var comps = URLComponents(string: "https://www.pixiv.net/ajax/user/\(cleanUid)/profile/illusts")
        var queryItems = sortedIds.map { URLQueryItem(name: "ids[]", value: $0) }
        queryItems.append(URLQueryItem(name: "work_category", value: "illust"))
        queryItems.append(URLQueryItem(name: "is_first_page", value: "1"))
        queryItems.append(URLQueryItem(name: "lang", value: "zh"))
        comps?.queryItems = queryItems
        guard let worksURL = comps?.url else { return [] }

        await waitPoliteSlot(forDomain: "pixiv.net")
        var worksReq = URLRequest(url: worksURL)
        worksReq.timeoutInterval = 12.0
        auth.applyPixivHeaders(to: &worksReq, referer: "https://www.pixiv.net/users/\(cleanUid)/illustrations")
        worksReq.setValue("application/json", forHTTPHeaderField: "Accept")

        guard let (wData, wResp) = try? await URLSession.shared.data(for: worksReq),
              let wHttp = wResp as? HTTPURLResponse,
              (200...299).contains(wHttp.statusCode) else {
            return []
        }

        let reason = RecommendationReason(
            kind: .favoriteArtist,
            badgeText: "喜爱画师 · @\(authorName)",
            detailText: "来自你喜爱的 Pixiv 画师 @\(authorName) 的高分辨率插画作品",
            anchorArtist: authorName
        )

        return Self.parsePixivProfileWorks(
            fromJSON: wData,
            fallbackAuthorName: authorName,
            fallbackAuthorId: cleanUid,
            allowNSFW: allowNSFW,
            reason: reason
        )
    }

    /// 1C. Pixiv 标签高收藏直搜通道
    /// - Premium 会员账号：自动启用 `order=popular_d` 全站热度降序 + `blt` 真实收藏数下限服务端直搜（不锁死年份，完整保留十年经典与近期神作）
    /// - 普通账号：抬高 `users入り` 高收藏阶梯 + `body.popular` 殿堂榜 + `-漫画 -4コマ -落書き` 服务端排杂
    private func fetchPixivByTag(
        displayName: String,
        booruTag: String?,
        staticPixivTag: String?,
        styleHint: WallpaperStyleCategory,
        profile: UserTasteProfile,
        reason: RecommendationReason,
        primaryHexHint: String,
        clusterId: String?,
        filterAI: Bool,
        strictScreenAspect: Bool,
        allowNSFW: Bool = true,
        popularityStrategy: DiscoverPopularityStrategy,
        page: Int,
        auth: SiteAuthBundle
    ) async -> [RecommendationCandidate] {
        guard let jpTag = await resolveBestPixivSearchTag(
            displayName: displayName,
            booruTag: booruTag,
            staticPixivTag: staticPixivTag,
            auth: auth
        ) else {
            return []
        }

        let isPremium = await resolveIsPixivPremium(auth: auth)
        let prefersPortraitOnly = !profile.targetAspectCategories.isEmpty
            && profile.targetAspectCategories.isSubset(of: [.portrait])
        let isArtistSearch = (clusterId == "fav_artists")

        var accumulated: [RecommendationCandidate] = []
        var seenIds = Set<String>()

        if isPremium {
            // Pixiv Premium 高级会员专属管线：按全站真实收藏热度降序 (order=popular_d) + 服务端真实收藏下限 (blt)
            let bltLadder: [Int] = {
                if isArtistSearch { return [500, 150] }
                switch popularityStrategy {
                case .hallOfFame:
                    return [3000, 1200, 500]
                case .risingPopular:
                    return [1800, 700]
                case .balanced:
                    return [1500, 600]
                }
            }()

            for (stepIdx, bltVal) in bltLadder.enumerated() {
                let queryWord = (stepIdx == 0 && !isArtistSearch)
                    ? "\(jpTag) -漫画 -4コマ -落書き -ラフ"
                    : jpTag
                let stepCandidates = await executePixivSearchQuery(
                    queryWord: queryWord,
                    milestoneHint: bltVal,
                    isPremiumPopularOrder: true,
                    minBookmarkBlt: bltVal,
                    styleHint: styleHint,
                    prefersPortraitOnly: prefersPortraitOnly,
                    filterAI: filterAI,
                    strictScreenAspect: strictScreenAspect,
                    allowNSFW: allowNSFW,
                    reason: reason,
                    primaryHexHint: primaryHexHint,
                    clusterId: clusterId,
                    page: max(1, page),
                    auth: auth
                )
                for item in stepCandidates where seenIds.insert(item.artworkId).inserted {
                    accumulated.append(item)
                }
                if accumulated.count >= 10 || stepIdx >= 1 {
                    break
                }
            }
            return accumulated
        }

        // 普通免费账号高收藏提纯阶梯（彻底剔除无门槛 0 赞最新池，保底亦携带排杂负词）
        let milestoneLadder: [Int?] = {
            if isArtistSearch { return [1000, nil] }
            switch popularityStrategy {
            case .hallOfFame:
                return [10000, 5000, 1000]
            case .risingPopular:
                return [5000, 1000]
            case .balanced:
                return [5000, 1000]
            }
        }()

        for (stepIdx, milestone) in milestoneLadder.enumerated() {
            let queryWord: String
            if let m = milestone {
                queryWord = "\(jpTag) \(m)users入り -漫画 -4コマ -落書き"
            } else {
                queryWord = "\(jpTag) -漫画 -4コマ -落書き -ラフ"
            }

            let stepCandidates = await executePixivSearchQuery(
                queryWord: queryWord,
                milestoneHint: milestone,
                isPremiumPopularOrder: false,
                minBookmarkBlt: nil,
                styleHint: styleHint,
                prefersPortraitOnly: prefersPortraitOnly,
                filterAI: filterAI,
                strictScreenAspect: strictScreenAspect,
                allowNSFW: allowNSFW,
                reason: reason,
                primaryHexHint: primaryHexHint,
                clusterId: clusterId,
                page: max(1, page),
                auth: auth
            )

            for item in stepCandidates where seenIds.insert(item.artworkId).inserted {
                accumulated.append(item)
            }

            if accumulated.count >= 8 || stepIdx >= 1 {
                break
            }
        }

        return accumulated
    }

    private func executePixivSearchQuery(
        queryWord: String,
        milestoneHint: Int?,
        isPremiumPopularOrder: Bool = false,
        minBookmarkBlt: Int? = nil,
        styleHint: WallpaperStyleCategory,
        prefersPortraitOnly: Bool,
        filterAI: Bool,
        strictScreenAspect: Bool,
        allowNSFW: Bool = true,
        reason: RecommendationReason,
        primaryHexHint: String,
        clusterId: String?,
        page: Int,
        auth: SiteAuthBundle
    ) async -> [RecommendationCandidate] {
        var allowedPathChars = CharacterSet.urlPathAllowed
        allowedPathChars.remove(charactersIn: "/?#[]@!$&'()*+,;=")
        let primaryPathWord = queryWord.split(separator: " ").first.map(String.init) ?? queryWord
        guard let encodedPathWord = primaryPathWord.addingPercentEncoding(withAllowedCharacters: allowedPathChars),
              let encodedFullWord = queryWord.addingPercentEncoding(withAllowedCharacters: allowedPathChars),
              var comps = URLComponents(string: "https://www.pixiv.net/ajax/search/illustrations/\(encodedFullWord)") else {
            return []
        }

        let sMode = (milestoneHint == nil && !queryWord.contains(" ")) ? "s_tag_full" : "s_tag"
        let minWidthParam: String = {
            if !strictScreenAspect { return "1200" }
            return prefersPortraitOnly ? "1080" : "1920"
        }()
        let minHeightParam: String = {
            if !strictScreenAspect { return "1200" }
            return prefersPortraitOnly ? "1920" : "1080"
        }()
        let effectiveMode = (allowNSFW && auth.pixivCookieHeader != nil) ? "all" : "safe"
        var qItems: [URLQueryItem] = [
            URLQueryItem(name: "word", value: queryWord),
            URLQueryItem(name: "order", value: isPremiumPopularOrder ? "popular_d" : "date_d"),
            URLQueryItem(name: "mode", value: effectiveMode),
            URLQueryItem(name: "p", value: String(max(1, page))),
            URLQueryItem(name: "s_mode", value: sMode),
            URLQueryItem(name: "type", value: "illust"),
            URLQueryItem(name: "wlt", value: minWidthParam),
            URLQueryItem(name: "hlt", value: minHeightParam),
            URLQueryItem(name: "lang", value: "zh")
        ]
        if isPremiumPopularOrder, let blt = minBookmarkBlt, blt > 0 {
            qItems.append(URLQueryItem(name: "blt", value: String(blt)))
        }
        if strictScreenAspect {
            qItems.append(URLQueryItem(name: "ratio", value: prefersPortraitOnly ? "-0.5" : "0.5"))
        }
        if filterAI {
            // Pixiv 官方服务端原生过滤 AI 生成作品参数 (ai_type=1 表示仅显示非 AI 作品)
            qItems.append(URLQueryItem(name: "ai_type", value: "1"))
        }
        comps.queryItems = qItems
        guard let url = comps.url else { return [] }

        await waitPoliteSlot(forDomain: "pixiv.net")
        var req = URLRequest(url: url)
        req.timeoutInterval = 12.0
        auth.applyPixivHeaders(to: &req, referer: "https://www.pixiv.net/tags/\(encodedPathWord)/illustrations")
        req.setValue("zh-CN,zh;q=0.9,ja;q=0.8,en;q=0.7", forHTTPHeaderField: "Accept-Language")
        req.setValue("application/json", forHTTPHeaderField: "Accept")

        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse,
              (200...299).contains(http.statusCode) else {
            return []
        }

        return Self.parsePixivSearchResponse(
            fromJSON: data,
            milestoneHint: milestoneHint,
            allowNSFW: allowNSFW,
            styleHint: styleHint,
            reason: reason,
            primaryHexHint: primaryHexHint,
            clusterId: clusterId
        )
    }

    /// 2A. Kaloscope 同流派知名大师代表作直连召回（围绕单图种子推演 12 位同流派大师并轮换并发拉取高赞作品）
    private func recallStyleMatchedMasterArtistsForSeed(
        seed: SeedWallpaperDescriptor,
        profile: UserTasteProfile,
        feedback: RecommendationFeedbackStore,
        filterAI: Bool = true,
        strictScreenAspect: Bool,
        allowNSFW: Bool = true,
        pageOffset: Int,
        auth: SiteAuthBundle
    ) async -> [RecommendationCandidate] {
        guard AnimeQualityAndStyleService.isKaloscopeModelInstalled,
              AnimeQualityAndStyleService.isKaloscopeLabelsInstalled else {
            return []
        }

        var seedCG: CGImage? = nil
        if let localURL = seed.localFileURL {
            seedCG = await Task.detached(priority: .userInitiated) {
                Self.downsampleLocalSeedCGImage(at: localURL, maxPixel: 640)
            }.value
        } else if let remotePrev = seed.remotePreviewURL {
            if let nsImg = await ThumbnailCache.shared.remotePreviewImage(
                primaryURL: remotePrev,
                fallbackURL: seed.remoteFallbackPreviewURL,
                referer: seed.remoteRefererURL,
                maxPixel: 640
            ) {
                seedCG = nsImg.cgImage(forProposedRect: nil, context: nil, hints: nil)
            }
        }
        guard let cg = seedCG else { return [] }

        var excluded = feedback.blockedArtists
        let inferred = await AnimeQualityAndStyleService.shared.inferStyleMatchedMasterArtists(
            from: cg,
            excludedArtists: excluded,
            maxCount: 12
        )
        guard !inferred.isEmpty else { return [] }
        excluded.removeAll()

        let pickCount = min(6, inferred.count)
        let start = (pageOffset * pickCount) % inferred.count
        let deepPage = ((pageOffset * pickCount) / inferred.count) + 1
        let chosenMasters = Array((inferred + inferred).dropFirst(start).prefix(pickCount))

        return await withTaskGroup(of: [RecommendationCandidate].self) { group in
            for artistTag in chosenMasters {
                group.addTask {
                    await self.fetchMasterArtistWorksFromDanbooru(
                        artistTag: artistTag,
                        seedTitle: seed.title,
                        primaryHexHint: seed.primaryHex,
                        sourceSeedId: seed.seedKey,
                        filterAI: filterAI,
                        strictScreenAspect: strictScreenAspect,
                        allowNSFW: allowNSFW,
                        profile: profile,
                        page: deepPage,
                        auth: auth
                    )
                }
            }
            var merged: [RecommendationCandidate] = []
            for await part in group {
                merged.append(contentsOf: part)
            }
            return merged
        }
    }

    private func fetchMasterArtistWorksFromDanbooru(
        artistTag: String,
        seedTitle: String?,
        primaryHexHint: String,
        sourceSeedId: String?,
        filterAI: Bool = true,
        strictScreenAspect: Bool,
        allowNSFW: Bool = true,
        profile: UserTasteProfile,
        page: Int,
        auth: SiteAuthBundle
    ) async -> [RecommendationCandidate] {
        let cleanArtist = artistTag.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !cleanArtist.isEmpty, !cleanArtist.contains(" ") else { return [] }

        let readableArtist = cleanArtist.replacingOccurrences(of: "_", with: " ")
        let reason: RecommendationReason
        if let st = seedTitle, !st.isEmpty {
            let shortSeed = st.count > 12 ? String(st.prefix(12)) + "…" : st
            reason = RecommendationReason(
                kind: .similarToSeed,
                badgeText: "同流派名家 · @\(readableArtist)",
                detailText: "经 Kaloscope 纯画风基因识别与《\(shortSeed)》同流派的知名画师 @\(readableArtist) 代表作",
                anchorArtist: readableArtist
            )
        } else {
            reason = RecommendationReason(
                kind: .collaborativeStyle,
                badgeText: "同流派名家 · @\(readableArtist)",
                detailText: "与你本地收藏壁纸的画风笔触基因高度契合的知名画师 @\(readableArtist) 代表作",
                anchorArtist: readableArtist
            )
        }

        let hasAuth = auth.danbooruParsed.hasUsablePayload
        let prefersLandscape = !profile.targetAspectCategories.isSubset(of: [.portrait])
        var metaTokens: [String] = [
            "order:favcount",
            "favcount:>=25",
            "filetype:jpg,png,webp"
        ]
        if strictScreenAspect && prefersLandscape {
            metaTokens.append(contentsOf: ["width:>=1920", "height:>=1080", "ratio:>=1.25"])
        } else {
            metaTokens.append(contentsOf: ["width:>=1200", "height:>=1200"])
        }
        if hasAuth && !allowNSFW {
            metaTokens.append("rating:g,s")
        }
        let regularNeg: [String] = filterAI ? ["-ai-generated"] : ["-comic"]
        let query = ([cleanArtist] + regularNeg + metaTokens).joined(separator: " ")

        let rawResults = await executeDanbooruPostsQuery(
            rawTags: query,
            useSafebooruMirror: !hasAuth,
            allowNSFW: allowNSFW && hasAuth,
            popularityStrategy: .hallOfFame,
            customMinFavThreshold: 25,
            limitCount: 28,
            displayTag: readableArtist,
            reason: reason,
            primaryHexHint: primaryHexHint,
            clusterId: "collab_style",
            sourceSeedId: sourceSeedId,
            extraCraftBonus: 5.5,
            page: page,
            auth: auth
        )
        return rawResults
    }

    /// 2. Danbooru / Safebooru 角色 / 作品 IP / 视觉标签高收藏直搜
    /// - 严格遵循账号等级普通标签配额（Member/访客 2 词、Gold 6 词、Platinum 12 词），彻底杜绝 HTTP 422 超限报错
    /// - 全量白嫖 0 配额消耗的原生 Metatag（`favcount:>=`、`width:>=`、`height:>=`、`ratio:>=1.25`、`filetype:jpg,png,webp`）
    private func fetchDanbooruByTag(
        booruTag: String,
        displayTag: String,
        profile: UserTasteProfile,
        feedback: RecommendationFeedbackStore,
        reason: RecommendationReason,
        primaryHexHint: String,
        clusterId: String?,
        filterAI: Bool = true,
        strictScreenAspect: Bool = false,
        allowNSFW: Bool = true,
        popularityStrategy: DiscoverPopularityStrategy = .hallOfFame,
        customMinFavThreshold: Int? = nil,
        page: Int,
        auth: SiteAuthBundle
    ) async -> [RecommendationCandidate] {
        let cleanTag = booruTag.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTag.isEmpty, !cleanTag.contains(" ") else { return [] }

        let hasAuth = auth.danbooruParsed.hasUsablePayload
        let maxRegularBudget = hasAuth ? max(2, auth.danbooruMaxRegularTags) : 2
        let remainingRegularBudget = max(0, maxRegularBudget - 1)

        var regularNegTokens = DislikeSteeringEngine.buildDanbooruNegativeTokens(
            positiveBooruTag: cleanTag,
            profile: profile,
            feedback: feedback,
            auth: auth,
            maxTokensWhenAuthenticated: remainingRegularBudget
        )
        if regularNegTokens.isEmpty && remainingRegularBudget >= 1 {
            regularNegTokens = filterAI ? ["-ai-generated"] : ["-comic"]
        } else if regularNegTokens.count > remainingRegularBudget {
            regularNegTokens = Array(regularNegTokens.prefix(remainingRegularBudget))
        }

        let minFavFloor: Int = customMinFavThreshold ?? {
            switch popularityStrategy {
            case .hallOfFame: return 350
            case .risingPopular: return 140
            case .balanced: return 200
            }
        }()

        let sortToken: String = {
            switch popularityStrategy {
            case .hallOfFame:
                return "order:favcount"
            case .risingPopular:
                return (page == 1) ? "order:rank" : "order:favcount"
            case .balanced:
                return (page % 2 == 1) ? "order:favcount" : "order:score"
            }
        }()

        let prefersLandscape = !profile.targetAspectCategories.isSubset(of: [.portrait])
        var metaTokens: [String] = [
            sortToken,
            "favcount:>=\(minFavFloor)",
            "filetype:jpg,png,webp"
        ]
        if strictScreenAspect && prefersLandscape {
            metaTokens.append(contentsOf: ["width:>=1920", "height:>=1080", "ratio:>=1.25"])
        } else {
            metaTokens.append(contentsOf: ["width:>=1200", "height:>=1200"])
        }
        if hasAuth && !allowNSFW {
            metaTokens.append("rating:g,s")
        }

        let effectiveAllowNSFW = allowNSFW && hasAuth
        let primaryQuery = ([cleanTag] + regularNegTokens + metaTokens).joined(separator: " ")
        let primaryResults = await executeDanbooruPostsQuery(
            rawTags: primaryQuery,
            useSafebooruMirror: !hasAuth,
            allowNSFW: effectiveAllowNSFW,
            popularityStrategy: popularityStrategy,
            customMinFavThreshold: minFavFloor,
            displayTag: displayTag,
            reason: reason,
            primaryHexHint: primaryHexHint,
            clusterId: clusterId,
            page: page,
            auth: auth
        )

        // 防搜空自动降级熔断：若小众标签在 350 赞门槛下结果过窄 (< 3 条)，自动放宽收藏下限回退检索
        if primaryResults.count < 3 {
            let relaxedFav = max(25, minFavFloor / 3)
            var fallbackMeta: [String] = [
                "order:favcount",
                "favcount:>=\(relaxedFav)",
                "filetype:jpg,png,webp",
                "width:>=1200",
                "height:>=1000"
            ]
            if strictScreenAspect && prefersLandscape {
                fallbackMeta.append("ratio:>=1.25")
            }
            if hasAuth && !allowNSFW {
                fallbackMeta.append("rating:g,s")
            }
            let fallbackQuery = ([cleanTag] + fallbackMeta).joined(separator: " ")
            return await executeDanbooruPostsQuery(
                rawTags: fallbackQuery,
                useSafebooruMirror: !hasAuth,
                allowNSFW: effectiveAllowNSFW,
                popularityStrategy: popularityStrategy,
                customMinFavThreshold: relaxedFav,
                displayTag: displayTag,
                reason: reason,
                primaryHexHint: primaryHexHint,
                clusterId: clusterId,
                page: page,
                auth: auth
            )
        }
        return primaryResults
    }

    private func executeDanbooruPostsQuery(
        rawTags: String,
        useSafebooruMirror: Bool,
        allowNSFW: Bool = false,
        popularityStrategy: DiscoverPopularityStrategy,
        customMinFavThreshold: Int? = nil,
        limitCount: Int = 60,
        displayTag: String,
        reason: RecommendationReason,
        primaryHexHint: String,
        clusterId: String?,
        sourceSeedId: String? = nil,
        extraCraftBonus: Double = 0.0,
        page: Int,
        auth: SiteAuthBundle
    ) async -> [RecommendationCandidate] {
        let hostBase = useSafebooruMirror ? "https://safebooru.donmai.us/posts.json" : "https://danbooru.donmai.us/posts.json"
        var comps = URLComponents(string: hostBase)
        comps?.queryItems = [
            URLQueryItem(name: "tags", value: rawTags),
            URLQueryItem(name: "limit", value: String(max(10, min(100, limitCount)))),
            URLQueryItem(name: "page", value: String(max(1, page)))
        ]
        guard let url = comps?.url else { return [] }

        await waitPoliteSlot(forDomain: "donmai.us")
        var req = URLRequest(url: url)
        req.timeoutInterval = 12.0
        auth.applyDanbooruHeaders(to: &req)

        struct DanPost: Decodable {
            let id: Int
            let md5: String?
            let image_width: Int?
            let image_height: Int?
            let file_url: String?
            let large_file_url: String?
            let preview_file_url: String?
            let file_ext: String?
            let rating: String?
            let fav_count: Int?
            let score: Int?
            let pixiv_id: Int?
            let source: String?
            let tag_string_artist: String?
            let tag_string_character: String?
            let tag_string_copyright: String?
            let tag_string_general: String?
            let tag_string_meta: String?
        }

        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let posts = try? JSONDecoder().decode([DanPost].self, from: data) else {
            return []
        }

        let minFavThreshold: Int = customMinFavThreshold ?? {
            switch popularityStrategy {
            case .hallOfFame: return 350
            case .risingPopular: return 140
            case .balanced: return 200
            }
        }()

        var qualifiedResults: [RecommendationCandidate] = []
        let allowedExts: Set<String> = ["jpg", "jpeg", "png", "webp"]

        for post in posts {
            let rating = (post.rating ?? "").lowercased()
            if !allowNSFW {
                guard rating == "g" || rating == "s" else { continue }
            } else {
                guard rating == "g" || rating == "s" || rating == "q" || rating == "e" else { continue }
            }
            if let ext = post.file_ext?.lowercased(), !allowedExts.contains(ext) {
                continue
            }
            // 桌面高清门槛：横图 >= 1800x1000（兼容 1080P 壁纸），竖版作品门槛更高 >= 1440x2048（淘汰 1414x2000 等低清小竖图）
            guard let w = post.image_width, let h = post.image_height,
                  Self.meetsWallpaperResolutionGate(width: w, height: h) else {
                continue
            }
            guard let origURL = post.file_url ?? post.large_file_url,
                  let prevURL = post.large_file_url ?? post.preview_file_url ?? post.file_url else {
                continue
            }

            let generalTokens = Set((post.tag_string_general ?? "").split(separator: " ").map { String($0).lowercased() })
            let metaTokens = Set((post.tag_string_meta ?? "").split(separator: " ").map { String($0).lowercased() })

            // 永远铁血封禁血腥猎奇 R-18G 与违规标签
            if !generalTokens.isDisjoint(with: Self.hardBannedGoreAndAbuseTokens) ||
               !metaTokens.isDisjoint(with: Self.hardBannedGoreAndAbuseTokens) {
                continue
            }
            // 硬性拦截草稿、速涂、单调白底立绘、条漫与畸形夸张身体比例（不误伤正常协调性感画作）
            if Self.isAmateurSketchOrNonWallpaperDraft(
                title: "",
                tags: [],
                rawGeneralTokens: generalTokens,
                rawMetaTokens: metaTokens
            ) {
                continue
            }
            if Self.containsDiscomfortingExtremeProportion(
                title: "",
                tags: [],
                rawGeneralTokens: generalTokens,
                rawMetaTokens: metaTokens
            ) {
                continue
            }
            let isAI = metaTokens.contains("ai-generated") || generalTokens.contains("ai-generated")

            // 翻译角色、作品与精选视觉标签为友好中文
            var friendlyTags: [String] = []
            if let chars = post.tag_string_character {
                for tok in chars.split(separator: " ").prefix(2) {
                    let zh = AnimeTagKnowledgeBase.translateCharacterTag(String(tok))
                    if !zh.isEmpty && !friendlyTags.contains(zh) { friendlyTags.append(zh) }
                }
            }
            if let cops = post.tag_string_copyright {
                for tok in cops.split(separator: " ").prefix(2) {
                    if let zh = AnimeTagKnowledgeBase.translateCopyrightTag(String(tok)),
                       !zh.isEmpty, !friendlyTags.contains(zh) {
                        friendlyTags.append(zh)
                    }
                }
            }
            for tok in (post.tag_string_general ?? "").split(separator: " ") {
                let key = String(tok).lowercased()
                if let spec = AnimeTagKnowledgeBase.curatedGeneralTags[key],
                   !friendlyTags.contains(spec.chineseName) {
                    friendlyTags.append(spec.chineseName)
                }
                if friendlyTags.count >= 8 { break }
            }

            let rawArtist = post.tag_string_artist?.split(separator: " ").first.map(String.init)
            let cleanArtist = rawArtist?.replacingOccurrences(of: "_", with: " ")

            let titleParts = friendlyTags.prefix(2)
            let readableTitle: String
            if !titleParts.isEmpty {
                readableTitle = titleParts.joined(separator: " · ")
            } else {
                readableTitle = "\(displayTag) (#\(post.id))"
            }

            let upstreamPx = post.pixiv_id.map(String.init)
                ?? post.source.flatMap { PlatformMetadataFetcher.extractPixivIdFromSourceURL($0) }
            let resolvedMD5 = post.md5 ?? Self.extract32HexMD5(from: origURL)
            let canonicalSrc = upstreamPx.map { "pixiv:\($0)" }
                ?? post.source.flatMap { Self.normalizeCanonicalSourceKey($0) }

            let favs = post.fav_count ?? 0
            let sc = post.score ?? 0
            let craftBonus = min(11.5, Self.computeBooruCraftsmanshipBonus(generalTokens: generalTokens, metaTokens: metaTokens) + extraCraftBonus)
            let postIdStr = String(post.id)
            let candidate = RecommendationCandidate(
                uniqueKey: "danbooru:\(postIdStr)",
                platform: .web,
                siteBadge: "Danbooru",
                artworkId: postIdStr,
                upstreamPixivId: upstreamPx,
                remoteMD5: resolvedMD5,
                canonicalSourceKey: canonicalSrc,
                title: readableTitle,
                authorName: cleanArtist,
                authorId: rawArtist,
                tags: friendlyTags,
                previewImageUrl: prevURL,
                fallbackPreviewUrl: post.preview_file_url,
                originalImageUrl: origURL,
                sourcePageUrl: "https://danbooru.donmai.us/posts/\(postIdStr)",
                refererUrl: "https://danbooru.donmai.us/",
                pixelWidth: w,
                pixelHeight: h,
                primaryHexHint: primaryHexHint,
                styleHint: .anime,
                popularityCount: max(favs * 3, sc * 4),
                rawFavoritesCount: favs > 0 ? favs : (sc > 0 ? sc : nil),
                isAIGenerated: isAI,
                isNSFW: (rating == "e") ? true : nil,
                reason: reason,
                matchedClusterId: clusterId,
                sourceSeedId: sourceSeedId,
                craftBonusHint: craftBonus > 0 ? craftBonus : nil
            )

            if favs >= minFavThreshold || sc >= max(customMinFavThreshold != nil ? 25 : 80, minFavThreshold * 2 / 3) {
                qualifiedResults.append(candidate)
            }
        }
        return qualifiedResults
    }

    /// 3A. Yande.re 商业画集无损扫图与官方超清插画直搜（复用 Moebooru 凭证，高分准入 score >= 95/55）
    private func fetchYandereByTag(
        booruTag: String,
        displayTag: String,
        profile: UserTasteProfile,
        feedback: RecommendationFeedbackStore,
        reason: RecommendationReason,
        primaryHexHint: String,
        clusterId: String?,
        strictScreenAspect: Bool = false,
        allowNSFW: Bool = true,
        popularityStrategy: DiscoverPopularityStrategy = .hallOfFame,
        customMinScoreThreshold: Int? = nil,
        page: Int,
        auth: SiteAuthBundle
    ) async -> [RecommendationCandidate] {
        let minFloor = customMinScoreThreshold ?? {
            switch popularityStrategy {
            case .hallOfFame: return 95
            case .risingPopular: return 55
            case .balanced: return 65
            }
        }()
        return await fetchMoebooruSiteByTag(
            host: "yande.re",
            siteBadge: "Yande.re",
            uniquePrefix: "yandere",
            booruTag: booruTag,
            displayTag: displayTag,
            profile: profile,
            feedback: feedback,
            reason: reason,
            primaryHexHint: primaryHexHint,
            clusterId: clusterId,
            strictScreenAspect: strictScreenAspect,
            allowNSFW: allowNSFW,
            popularityStrategy: popularityStrategy,
            minScoreThreshold: minFloor,
            page: page,
            auth: auth
        )
    }

    /// 3B. Konachan 宽屏二次元桌面壁纸直搜（在 Moebooru 6 词元预算内注入高分排序、分辨率门槛与负向排杂）
    private func fetchKonachanByTag(
        booruTag: String,
        displayTag: String,
        profile: UserTasteProfile,
        feedback: RecommendationFeedbackStore,
        reason: RecommendationReason,
        primaryHexHint: String,
        clusterId: String?,
        strictScreenAspect: Bool = false,
        allowNSFW: Bool = true,
        popularityStrategy: DiscoverPopularityStrategy = .hallOfFame,
        customMinScoreThreshold: Int? = nil,
        page: Int,
        auth: SiteAuthBundle
    ) async -> [RecommendationCandidate] {
        let minFloor = customMinScoreThreshold ?? {
            switch popularityStrategy {
            case .hallOfFame: return 45
            case .risingPopular: return 28
            case .balanced: return 28
            }
        }()
        return await fetchMoebooruSiteByTag(
            host: "konachan.com",
            siteBadge: "Konachan",
            uniquePrefix: "konachan",
            booruTag: booruTag,
            displayTag: displayTag,
            profile: profile,
            feedback: feedback,
            reason: reason,
            primaryHexHint: primaryHexHint,
            clusterId: clusterId,
            strictScreenAspect: strictScreenAspect,
            allowNSFW: allowNSFW,
            popularityStrategy: popularityStrategy,
            minScoreThreshold: minFloor,
            page: page,
            auth: auth
        )
    }

    private func fetchMoebooruSiteByTag(
        host: String,
        siteBadge: String,
        uniquePrefix: String,
        booruTag: String,
        displayTag: String,
        profile: UserTasteProfile,
        feedback: RecommendationFeedbackStore,
        reason: RecommendationReason,
        primaryHexHint: String,
        clusterId: String?,
        strictScreenAspect: Bool,
        allowNSFW: Bool,
        popularityStrategy: DiscoverPopularityStrategy,
        minScoreThreshold: Int,
        page: Int,
        auth: SiteAuthBundle
    ) async -> [RecommendationCandidate] {
        let cleanTag = booruTag.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTag.isEmpty else { return [] }

        let negTokens = DislikeSteeringEngine.buildKonachanNegativeTokens(
            positiveBooruTag: cleanTag,
            profile: profile,
            feedback: feedback,
            maxTokens: 2
        )
        let orderToken: String = {
            switch popularityStrategy {
            case .hallOfFame:
                return "order:score"
            case .risingPopular:
                return "order:fav"
            case .balanced:
                return (page % 2 == 1) ? "order:score" : "order:fav"
            }
        }()
        let prefersLandscape = !profile.targetAspectCategories.isSubset(of: [.portrait])
        var baseTokens = [orderToken]
        if !allowNSFW {
            baseTokens.append("rating:safe")
        }
        if strictScreenAspect && prefersLandscape {
            baseTokens.append("width:>=1920")
        } else {
            baseTokens.append("width:>=1200")
        }
        baseTokens.append(cleanTag)

        var extraNegs = negTokens
        if allowNSFW && !extraNegs.contains("-comic") {
            extraNegs.insert("-comic", at: 0)
        }
        // 严守 Moebooru 6 词元硬上限
        let steeredQuery = (baseTokens + extraNegs.prefix(max(0, 6 - baseTokens.count))).joined(separator: " ")
        let primaryResults = await executeMoebooruPostsQuery(
            host: host,
            siteBadge: siteBadge,
            uniquePrefix: uniquePrefix,
            tagsQuery: steeredQuery,
            allowNSFW: allowNSFW,
            minScoreThreshold: minScoreThreshold,
            displayTag: displayTag,
            reason: reason,
            primaryHexHint: primaryHexHint,
            clusterId: clusterId,
            page: page,
            auth: auth
        )
        if primaryResults.count < 3 {
            var fallbackTokens = ["order:score"]
            if !allowNSFW { fallbackTokens.append("rating:safe") }
            fallbackTokens.append(strictScreenAspect && prefersLandscape ? "width:>=1920" : "width:>=1200")
            fallbackTokens.append(cleanTag)
            return await executeMoebooruPostsQuery(
                host: host,
                siteBadge: siteBadge,
                uniquePrefix: uniquePrefix,
                tagsQuery: fallbackTokens.joined(separator: " "),
                allowNSFW: allowNSFW,
                minScoreThreshold: max(18, minScoreThreshold / 2),
                displayTag: displayTag,
                reason: reason,
                primaryHexHint: primaryHexHint,
                clusterId: clusterId,
                page: page,
                auth: auth
            )
        }
        return primaryResults
    }

    private func executeMoebooruPostsQuery(
        host: String,
        siteBadge: String,
        uniquePrefix: String,
        tagsQuery: String,
        allowNSFW: Bool,
        minScoreThreshold: Int,
        displayTag: String,
        reason: RecommendationReason,
        primaryHexHint: String,
        clusterId: String?,
        page: Int,
        auth: SiteAuthBundle
    ) async -> [RecommendationCandidate] {
        var comps = URLComponents(string: "https://\(host)/post.json")
        comps?.queryItems = [
            URLQueryItem(name: "limit", value: "35"),
            URLQueryItem(name: "page", value: String(max(1, page))),
            URLQueryItem(name: "tags", value: tagsQuery)
        ]
        guard let url = comps?.url else { return [] }

        await waitPoliteSlot(forDomain: host)
        var req = URLRequest(url: url)
        req.timeoutInterval = 12.0
        auth.applyMoebooruHeaders(to: &req, host: host)

        struct MoePost: Decodable {
            let id: Int
            let md5: String?
            let author: String?
            let source: String?
            let file_url: String?
            let sample_url: String?
            let preview_url: String?
            let width: Int?
            let height: Int?
            let score: Int?
            let rating: String?
            let tags: String?
        }

        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let posts = try? JSONDecoder().decode([MoePost].self, from: data) else {
            return []
        }

        var qualified: [RecommendationCandidate] = []

        for post in posts {
            let rating = (post.rating ?? "s").lowercased()
            if !allowNSFW {
                guard rating == "s" else { continue }
            }
            guard let w = post.width, let h = post.height,
                  Self.meetsWallpaperResolutionGate(width: w, height: h) else { continue }
            guard let origURL = post.file_url,
                  let prevURL = post.sample_url ?? post.preview_url ?? post.file_url else {
                continue
            }

            let rawTokens = (post.tags ?? "").split(separator: " ").map(String.init)
            let lowerSet = Set(rawTokens.map { $0.lowercased() })
            if !lowerSet.isDisjoint(with: Self.hardBannedGoreAndAbuseTokens) {
                continue
            }
            if Self.isAmateurSketchOrNonWallpaperDraft(title: "", tags: [], rawGeneralTokens: lowerSet) {
                continue
            }
            if Self.containsDiscomfortingExtremeProportion(title: "", tags: [], rawGeneralTokens: lowerSet) {
                continue
            }
            let isAI = lowerSet.contains("ai-generated") || lowerSet.contains("ai_generated")

            var friendlyTags: [String] = []
            for tok in rawTokens {
                let lower = tok.lowercased()
                if let cop = AnimeTagKnowledgeBase.CompressedCopyrightTranslationIfExact(lower),
                   !friendlyTags.contains(cop) {
                    friendlyTags.append(cop)
                } else if let charZh = AnimeTagKnowledgeBase.CompressedCharacterTranslationIfExact(lower),
                          !friendlyTags.contains(charZh) {
                    friendlyTags.append(charZh)
                }
                if friendlyTags.count >= 2 { break }
            }
            for tok in rawTokens {
                let lower = tok.lowercased()
                if let spec = AnimeTagKnowledgeBase.curatedGeneralTags[lower],
                   !friendlyTags.contains(spec.chineseName) {
                    friendlyTags.append(spec.chineseName)
                }
                if friendlyTags.count >= 7 { break }
            }
            if friendlyTags.isEmpty {
                friendlyTags = rawTokens.prefix(5).map { $0.replacingOccurrences(of: "_", with: " ") }
            }

            let postIdStr = String(post.id)
            let baseTitle = friendlyTags.prefix(2).joined(separator: " · ")
            let readableTitle = baseTitle.isEmpty ? "\(displayTag) (#\(postIdStr))" : "\(baseTitle) (#\(postIdStr))"
            let upstreamPx = post.source.flatMap { PlatformMetadataFetcher.extractPixivIdFromSourceURL($0) }
            let resolvedMD5 = post.md5 ?? Self.extract32HexMD5(from: origURL)
            let canonicalSrc = upstreamPx.map { "pixiv:\($0)" }
                ?? post.source.flatMap { Self.normalizeCanonicalSourceKey($0) }
            let sc = post.score ?? 0
            let craftBonus = Self.computeBooruCraftsmanshipBonus(generalTokens: lowerSet, metaTokens: [])
            let popScale = (host == "yande.re") ? 12 : 18

            let candidate = RecommendationCandidate(
                uniqueKey: "\(uniquePrefix):\(postIdStr)",
                platform: .konachan,
                siteBadge: siteBadge,
                artworkId: postIdStr,
                upstreamPixivId: upstreamPx,
                remoteMD5: resolvedMD5,
                canonicalSourceKey: canonicalSrc,
                title: readableTitle,
                authorName: post.author,
                authorId: post.author,
                tags: friendlyTags,
                previewImageUrl: prevURL,
                fallbackPreviewUrl: post.preview_url,
                originalImageUrl: origURL,
                sourcePageUrl: "https://\(host)/post/show/\(postIdStr)",
                refererUrl: "https://\(host)/",
                pixelWidth: w,
                pixelHeight: h,
                primaryHexHint: primaryHexHint,
                styleHint: .anime,
                popularityCount: max(0, sc) * popScale,
                rawFavoritesCount: sc > 0 ? sc : nil,
                isAIGenerated: isAI,
                isNSFW: (rating == "e") ? true : nil,
                reason: reason,
                matchedClusterId: clusterId,
                craftBonusHint: craftBonus > 0 ? craftBonus : nil
            )

            if sc >= minScoreThreshold {
                qualified.append(candidate)
            }
        }
        return qualified
    }

    /// 4A. Wallhaven `like:<id>` 官方视觉风格相似检索
    private func fetchWallhavenSimilar(
        wallhavenId: String,
        seedTitle: String,
        styleHint: WallpaperStyleCategory,
        filterAI: Bool = true,
        allowNSFW: Bool = true,
        page: Int = 1,
        auth: SiteAuthBundle
    ) async -> [RecommendationCandidate] {
        let purityBits: String = {
            guard allowNSFW else { return "100" }
            return auth.effectiveWallhavenApiKey != nil ? "111" : "110"
        }()
        var comps = URLComponents(string: "https://wallhaven.cc/api/v1/search")
        comps?.queryItems = [
            URLQueryItem(name: "q", value: "like:\(wallhavenId)"),
            URLQueryItem(name: "purity", value: purityBits),
            URLQueryItem(name: "ai_art_filter", value: filterAI ? "1" : "0"),
            URLQueryItem(name: "atleast", value: "1920x1080"),
            URLQueryItem(name: "page", value: String(max(1, page)))
        ]
        guard let url = comps?.url else { return [] }

        let shortSeed = seedTitle.count > 12 ? String(seedTitle.prefix(12)) + "…" : seedTitle
        let reason = RecommendationReason(
            kind: .collaborativeStyle,
            badgeText: "相似视觉风格 · 源自《\(shortSeed)》",
            detailText: "基于《\(seedTitle)》的构图与色彩特征检索的同风格高清壁纸"
        )
        return await executeWallhavenSearch(
            url: url,
            styleHint: styleHint,
            reason: reason,
            clusterId: "collab_style",
            sourceSeedId: "wallhaven:\(wallhavenId.lowercased())",
            popularityStrategy: .balanced,
            enforcePopularityFloor: false,
            auth: auth
        )
    }

    /// 4B. Wallhaven 主题 + 屏幕比例高收藏/高浏览精准检索（支持官方 `ai_art_filter=1` 与分级映射）
    private func fetchWallhavenByQuery(
        keyword: String?,
        style: WallpaperStyleCategory,
        colorHexParam: String?,
        targetAspects: Set<AspectCategory>,
        profile: UserTasteProfile,
        feedback: RecommendationFeedbackStore,
        reason: RecommendationReason,
        clusterId: String?,
        filterAI: Bool = true,
        strictScreenAspect: Bool = true,
        allowNSFW: Bool = true,
        popularityStrategy: DiscoverPopularityStrategy = .hallOfFame,
        page: Int,
        auth: SiteAuthBundle
    ) async -> [RecommendationCandidate] {
        let categoryBits = (style == .anime) ? "010" : "100"
        let purityBits: String = {
            guard allowNSFW else { return "100" }
            return auth.effectiveWallhavenApiKey != nil ? "111" : "110"
        }()
        let ratioParam: String = {
            if !strictScreenAspect { return "16x9,16x10,21x9,9x16,10x16" }
            if targetAspects == [.ultrawide] { return "21x9,32x9" }
            if targetAspects == [.portrait] { return "9x16,10x16" }
            if targetAspects.contains(.ultrawide) { return "16x9,16x10,21x9" }
            return "16x9,16x10"
        }()

        let negTokens = DislikeSteeringEngine.buildWallhavenNegativeTokens(
            positiveKeyword: keyword,
            profile: profile,
            feedback: feedback,
            maxTokens: 3
        )

        let cleanKeyword = keyword?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasKeyword = (cleanKeyword?.isEmpty == false)

        let (primarySorting, primaryTopRange): (String, String?) = {
            switch popularityStrategy {
            case .hallOfFame:
                return ("favorites", nil)
            case .risingPopular:
                return ("toplist", hasKeyword ? "6M" : "1M")
            case .balanced:
                return (page % 2 == 1) ? ("favorites", nil) : ("views", nil)
            }
        }()

        func buildURL(sorting: String, topRange: String?, includeNegatives: Bool) -> URL? {
            var comps = URLComponents(string: "https://wallhaven.cc/api/v1/search")
            var items: [URLQueryItem] = [
                URLQueryItem(name: "categories", value: categoryBits),
                URLQueryItem(name: "purity", value: purityBits),
                URLQueryItem(name: "ai_art_filter", value: filterAI ? "1" : "0"),
                URLQueryItem(name: "ratios", value: ratioParam),
                URLQueryItem(name: "atleast", value: "1920x1080"),
                URLQueryItem(name: "sorting", value: sorting),
                URLQueryItem(name: "page", value: String(max(1, page)))
            ]
            if sorting == "toplist", let tr = topRange {
                items.append(URLQueryItem(name: "topRange", value: tr))
            }
            var qParts: [String] = []
            if let kw = cleanKeyword, !kw.isEmpty {
                qParts.append(kw)
            }
            if includeNegatives && !negTokens.isEmpty {
                qParts.append(contentsOf: negTokens)
            }
            if !qParts.isEmpty {
                items.append(URLQueryItem(name: "q", value: qParts.joined(separator: " ")))
            }
            if let c = colorHexParam, !c.isEmpty {
                items.append(URLQueryItem(name: "colors", value: c))
            }
            comps?.queryItems = items
            return comps?.url
        }

        guard let primaryURL = buildURL(sorting: primarySorting, topRange: primaryTopRange, includeNegatives: true) else {
            return []
        }
        let primaryResults = await executeWallhavenSearch(
            url: primaryURL,
            styleHint: style,
            reason: reason,
            clusterId: clusterId,
            popularityStrategy: popularityStrategy,
            enforcePopularityFloor: true,
            auth: auth
        )
        if primaryResults.count < 3 && (!negTokens.isEmpty || primarySorting != "favorites"),
           let fallbackURL = buildURL(sorting: "favorites", topRange: nil, includeNegatives: false) {
            return await executeWallhavenSearch(
                url: fallbackURL,
                styleHint: style,
                reason: reason,
                clusterId: clusterId,
                popularityStrategy: popularityStrategy,
                enforcePopularityFloor: true,
                auth: auth
            )
        }
        return primaryResults
    }

    /// 5A. 破茧奇遇高赞 4K 视野通道
    private func fetchSerendipityCandidates(
        profile: UserTasteProfile,
        filterAI: Bool = true,
        allowNSFW: Bool = true,
        page: Int,
        auth: SiteAuthBundle
    ) async -> [RecommendationCandidate] {
        let purityBits: String = {
            guard allowNSFW else { return "100" }
            return auth.effectiveWallhavenApiKey != nil ? "111" : "110"
        }()
        var comps = URLComponents(string: "https://wallhaven.cc/api/v1/search")
        let categories = profile.prefersAnimeFocus ? "110" : "100"
        let ratioParam = profile.targetAspectCategories.contains(.ultrawide) ? "21x9,16x9" : "16x9,16x10"
        comps?.queryItems = [
            URLQueryItem(name: "categories", value: categories),
            URLQueryItem(name: "purity", value: purityBits),
            URLQueryItem(name: "ai_art_filter", value: filterAI ? "1" : "0"),
            URLQueryItem(name: "atleast", value: "2560x1440"),
            URLQueryItem(name: "ratios", value: ratioParam),
            URLQueryItem(name: "sorting", value: "toplist"),
            URLQueryItem(name: "topRange", value: "1M"),
            URLQueryItem(name: "page", value: String(max(1, page)))
        ]
        guard let url = comps?.url else { return [] }

        let reason = RecommendationReason(
            kind: .serendipity4K,
            badgeText: "破茧探索 · 月度高赞精选",
            detailText: "跳出日常标签舒适区，契合你显示器比例的当月社区高赞壁纸"
        )
        let list = await executeWallhavenSearch(
            url: url,
            styleHint: profile.prefersAnimeFocus ? .anime : .nature,
            reason: reason,
            clusterId: "serendipity",
            popularityStrategy: .risingPopular,
            enforcePopularityFloor: false,
            auth: auth
        )
        return Array(list.prefix(6))
    }

    private func executeWallhavenSearch(
        url: URL,
        styleHint: WallpaperStyleCategory,
        reason: RecommendationReason,
        clusterId: String?,
        sourceSeedId: String? = nil,
        popularityStrategy: DiscoverPopularityStrategy = .hallOfFame,
        enforcePopularityFloor: Bool = true,
        auth: SiteAuthBundle
    ) async -> [RecommendationCandidate] {
        await waitPoliteSlot(forDomain: "wallhaven.cc")
        var req = URLRequest(url: url)
        req.timeoutInterval = 12.0
        auth.applyWallhavenHeaders(to: &req)

        struct WHSearchResp: Decodable {
            struct Item: Decodable {
                struct Thumbs: Decodable {
                    let large: String?
                    let original: String?
                    let small: String?
                }
                let id: String
                let url: String?
                let path: String?
                let purity: String?
                let category: String?
                let dimension_x: Int?
                let dimension_y: Int?
                let views: Int?
                let favorites: Int?
                let colors: [String]?
                let thumbs: Thumbs?
            }
            let data: [Item]?
        }

        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let decoded = try? JSONDecoder().decode(WHSearchResp.self, from: data),
              let items = decoded.data else {
            return []
        }

        let (minFavsFloor, minViewsFloor): (Int, Int) = {
            guard enforcePopularityFloor else { return (0, 0) }
            switch popularityStrategy {
            case .hallOfFame: return (65, 7500)
            case .risingPopular: return (28, 3200)
            case .balanced: return (24, 2800)
            }
        }()

        var qualified: [RecommendationCandidate] = []
        var fallback: [RecommendationCandidate] = []

        for item in items {
            guard let origURL = item.path,
                  let w = item.dimension_x,
                  let h = item.dimension_y else { continue }
            let prev = item.thumbs?.large ?? item.thumbs?.original ?? item.thumbs?.small ?? origURL
            let hexHint = item.colors?.first ?? "#273347"
            let resolvedStyle: WallpaperStyleCategory = (item.category?.lowercased() == "anime") ? .anime : styleHint
            let resLabel = ResolutionTier.classify(width: w, height: h).rawValue
            let favs = item.favorites ?? 0
            let views = item.views ?? 0
            let isWallhavenNSFW = (item.purity?.lowercased() == "nsfw")
            // 综合考量收藏数与浏览量（避免冷门搬运低质图混入）
            let combinedPopularity = max(favs * 14, views / 8)

            let candidate = RecommendationCandidate(
                uniqueKey: "wallhaven:\(item.id.lowercased())",
                platform: .wallhaven,
                siteBadge: "Wallhaven",
                artworkId: item.id.lowercased(),
                title: "\(resolvedStyle.rawValue) · \(resLabel) (#\(item.id))",
                tags: [resolvedStyle.rawValue, resLabel],
                previewImageUrl: prev,
                fallbackPreviewUrl: item.thumbs?.small,
                originalImageUrl: origURL,
                sourcePageUrl: item.url ?? "https://wallhaven.cc/w/\(item.id)",
                refererUrl: "https://wallhaven.cc/",
                pixelWidth: w,
                pixelHeight: h,
                primaryHexHint: hexHint,
                styleHint: resolvedStyle,
                popularityCount: combinedPopularity,
                rawFavoritesCount: favs > 0 ? favs : nil,
                rawViewsCount: views > 0 ? views : nil,
                isAIGenerated: false,
                isNSFW: isWallhavenNSFW ? true : nil,
                reason: reason,
                matchedClusterId: clusterId,
                sourceSeedId: sourceSeedId
            )

            if favs >= minFavsFloor || views >= minViewsFloor {
                qualified.append(candidate)
            } else if favs >= 12 || views >= 1500 {
                fallback.append(candidate)
            }
        }
        return qualified.count >= 4 ? qualified : (qualified + fallback.prefix(4))
    }

    /// 5B. Bing 官方零鉴权每日 4K UHD 精选归档
    private func fetchBingDaily4KCandidates() async -> [RecommendationCandidate] {
        guard let url = URL(string: "https://www.bing.com/HPImageArchive.aspx?format=js&idx=0&n=4&mkt=zh-CN") else {
            return []
        }
        await waitPoliteSlot(forDomain: "bing.com")
        var req = URLRequest(url: url)
        req.timeoutInterval = 10.0

        struct BingResp: Decodable {
            struct ImageNode: Decodable {
                let startdate: String?
                let urlbase: String?
                let title: String?
                let copyright: String?
                let copyrightlink: String?
            }
            let images: [ImageNode]?
        }

        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let decoded = try? JSONDecoder().decode(BingResp.self, from: data),
              let images = decoded.images else {
            return []
        }

        var list: [RecommendationCandidate] = []
        for node in images {
            guard let base = node.urlbase, !base.isEmpty else { continue }
            let artId = node.startdate ?? UUID().uuidString
            let uhdURL = "https://www.bing.com\(base)_UHD.jpg"
            let prevURL = "https://www.bing.com\(base)_1920x1080.jpg"
            let title = node.title?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty ?? "每日 4K 视野"

            // 提取括号内摄影师署名
            var photographer: String? = nil
            if let cp = node.copyright,
               let lParen = cp.range(of: "(©"),
               let rParen = cp.range(of: ")", options: .backwards),
               lParen.upperBound < rParen.lowerBound {
                photographer = String(cp[lParen.upperBound..<rParen.lowerBound]).trimmingCharacters(in: .whitespaces)
            }

            let reason = RecommendationReason(
                kind: .serendipity4K,
                badgeText: "每日视野 · 4K 超清摄影",
                detailText: node.copyright ?? "全球自然与人文 4K 超高清精选壁纸"
            )

            list.append(
                RecommendationCandidate(
                    uniqueKey: "bing:\(artId)",
                    platform: .web,
                    siteBadge: "4K 每日视野",
                    artworkId: artId,
                    title: title,
                    authorName: photographer,
                    tags: ["4K", "自然风景", "每日精选"],
                    previewImageUrl: prevURL,
                    fallbackPreviewUrl: uhdURL,
                    originalImageUrl: uhdURL,
                    sourcePageUrl: node.copyrightlink ?? "https://www.bing.com",
                    pixelWidth: 3840,
                    pixelHeight: 2160,
                    primaryHexHint: "#1E334A",
                    styleHint: .nature,
                    popularityCount: 800,
                    isAIGenerated: false,
                    reason: reason,
                    matchedClusterId: "serendipity"
                )
            )
        }
        return list
    }

    // MARK: - Pixiv 摘要 JSON 解析与完整画幅 1200px 预览图 URL 升级器

    /// 将 Pixiv 方形裁切小缩略图 URL 升级为保持原始宽高比的 1200px 高清预览图 URL（原方形 URL 保留作 fallback）
    public static func upgradePixivMasterPreviewURL(from rawThumbURL: String) -> String {
        guard rawThumbURL.contains("pximg.net") else { return rawThumbURL }
        var upgraded = rawThumbURL
        // 移除 /c/250x250_80_a2/ 或 /c/360x360_70/ 等裁切指令段
        if let regex = try? NSRegularExpression(pattern: #"/c/[0-9x_a-zA-Z]+/"#) {
            upgraded = regex.stringByReplacingMatches(
                in: upgraded,
                range: NSRange(upgraded.startIndex..., in: upgraded),
                withTemplate: "/"
            )
        }
        upgraded = upgraded
            .replacingOccurrences(of: "/custom-thumb/", with: "/img-master/")
            .replacingOccurrences(of: "_square1200.", with: "_master1200.")
            .replacingOccurrences(of: "_custom1200.", with: "_master1200.")
        return upgraded
    }

    public static func parsePixivIllustSummaries(
        fromRecommendJSON data: Data,
        allowNSFW: Bool = true,
        reason: RecommendationReason,
        primaryHexHint: String,
        clusterId: String?,
        sourceSeedId: String? = nil
    ) -> [RecommendationCandidate] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (root["error"] as? Bool) == false,
              let body = root["body"] as? [String: Any] else {
            return []
        }
        let illusts = (body["illusts"] as? [[String: Any]]) ?? (root["body"] as? [[String: Any]]) ?? []
        guard !illusts.isEmpty else { return [] }

        // 提取 Pixiv 官方协同图谱为每张关联作品计算的亲和强度 body.details[illustId].score
        var collabScoresById: [String: Double] = [:]
        if let details = body["details"] as? [String: [String: Any]] {
            for (k, info) in details {
                if let sc = info["score"] as? Double, sc.isFinite {
                    collabScoresById[k] = sc
                } else if let num = info["score"] as? NSNumber {
                    collabScoresById[k] = num.doubleValue
                } else if let str = info["score"] as? String, let sc = Double(str) {
                    collabScoresById[k] = sc
                }
            }
        }

        return extractPixivCandidatesFromDicts(
            illusts,
            fallbackAuthorName: nil,
            fallbackAuthorId: nil,
            allowNSFW: allowNSFW,
            reason: reason,
            primaryHexHint: primaryHexHint,
            clusterId: clusterId,
            sourceSeedId: sourceSeedId,
            collaborativeScoresById: collabScoresById
        )
    }

    public static func parsePixivProfileWorks(
        fromJSON data: Data,
        fallbackAuthorName: String,
        fallbackAuthorId: String,
        allowNSFW: Bool = true,
        reason: RecommendationReason
    ) -> [RecommendationCandidate] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (root["error"] as? Bool) == false,
              let body = root["body"] as? [String: Any],
              let worksMap = body["works"] as? [String: [String: Any]] else {
            return []
        }
        let sortedDicts = worksMap.values.sorted { a, b in
            let idA = Int64(flexibleString(a["id"]) ?? "0") ?? 0
            let idB = Int64(flexibleString(b["id"]) ?? "0") ?? 0
            return idA > idB
        }
        return extractPixivCandidatesFromDicts(
            sortedDicts,
            fallbackAuthorName: fallbackAuthorName,
            fallbackAuthorId: fallbackAuthorId,
            allowNSFW: allowNSFW,
            reason: reason,
            primaryHexHint: "#2C3B59",
            clusterId: "fav_artists"
        )
    }

    /// 解析 Pixiv `/ajax/search/illustrations/{word}` 搜索响应（融合 `body.popular` 免费热门池与 `body.illust.data` 高收藏列表）
    public static func parsePixivSearchResponse(
        fromJSON data: Data,
        milestoneHint: Int?,
        allowNSFW: Bool = true,
        styleHint: WallpaperStyleCategory = .anime,
        reason: RecommendationReason,
        primaryHexHint: String,
        clusterId: String?
    ) -> [RecommendationCandidate] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (root["error"] as? Bool) == false,
              let body = root["body"] as? [String: Any] else {
            return []
        }

        var combined: [RecommendationCandidate] = []
        var seenIds = Set<String>()

        // 1. 优先提取 Pixiv 官方赠送的高赞热门池 (body.popular.permanent + recent)
        if let popularObj = body["popular"] as? [String: Any] {
            let perm = (popularObj["permanent"] as? [[String: Any]]) ?? []
            let rec = (popularObj["recent"] as? [[String: Any]]) ?? []
            let popCandidates = extractPixivCandidatesFromDicts(
                perm + rec,
                fallbackAuthorName: nil,
                fallbackAuthorId: nil,
                milestoneHint: max(milestoneHint ?? 0, 5000),
                isOfficialPopularPick: true,
                allowNSFW: allowNSFW,
                styleHint: styleHint,
                reason: reason,
                primaryHexHint: primaryHexHint,
                clusterId: clusterId
            )
            for c in popCandidates where seenIds.insert(c.artworkId).inserted {
                combined.append(c)
            }
        }

        // 2. 提取主搜索列表 (body.illust.data 或 body.illustManga.data)
        let illustContainer = (body["illust"] as? [String: Any]) ?? (body["illustManga"] as? [String: Any])
        let dataList = (illustContainer?["data"] as? [[String: Any]]) ?? []
        if !dataList.isEmpty {
            let listCandidates = extractPixivCandidatesFromDicts(
                dataList,
                fallbackAuthorName: nil,
                fallbackAuthorId: nil,
                milestoneHint: milestoneHint,
                isOfficialPopularPick: false,
                allowNSFW: allowNSFW,
                styleHint: styleHint,
                reason: reason,
                primaryHexHint: primaryHexHint,
                clusterId: clusterId
            )
            for c in listCandidates where seenIds.insert(c.artworkId).inserted {
                combined.append(c)
            }
        }

        return combined
    }

    /// 从作品标签列表中提取 Pixiv `(\d+)users入り` 收藏里程碑数值（如 "10000users入り" -> 10000）
    public static func extractPixivUsersIriMilestone(from tags: [String], fallbackMilestone: Int? = nil) -> Int? {
        var best: Int = fallbackMilestone ?? 0
        let pattern = #"(\d+)users入り$"#
        let regex = try? NSRegularExpression(pattern: pattern)

        for tag in tags {
            guard let regex,
                  let match = regex.firstMatch(in: tag, range: NSRange(tag.startIndex..., in: tag)),
                  let numRange = Range(match.range(at: 1), in: tag),
                  let val = Int(tag[numRange]) else {
                continue
            }
            if val > best {
                best = val
            }
        }
        return best > 0 ? best : nil
    }

    private static func extractPixivCandidatesFromDicts(
        _ dicts: [[String: Any]],
        fallbackAuthorName: String?,
        fallbackAuthorId: String?,
        milestoneHint: Int? = nil,
        isOfficialPopularPick: Bool = false,
        allowNSFW: Bool = true,
        styleHint: WallpaperStyleCategory = .anime,
        reason: RecommendationReason,
        primaryHexHint: String,
        clusterId: String?,
        sourceSeedId: String? = nil,
        collaborativeScoresById: [String: Double] = [:]
    ) -> [RecommendationCandidate] {
        var output: [RecommendationCandidate] = []
        let isArtistProfileMode = (clusterId == "fav_artists")

        for dict in dicts {
            if (dict["isAdContainer"] as? Bool) == true { continue }
            guard let illustId = flexibleString(dict["id"]),
                  illustId.allSatisfy(\.isNumber),
                  !illustId.isEmpty else { continue }

            // 仅保留纯静态插画 (illustType == 0)，永远封禁 xRestrict >= 2 (猎奇血腥 R-18G)
            let illustType = flexibleInt(dict["illustType"]) ?? 0
            let xRestrict = flexibleInt(dict["xRestrict"]) ?? 0
            guard illustType == 0, xRestrict <= 1 else { continue }
            if !allowNSFW && xRestrict != 0 {
                continue
            }

            // 桌面高清门槛：横图 >= 1800x1000，竖版佳作要求 >= 1440x2048
            guard let w = flexibleInt(dict["width"]),
                  let h = flexibleInt(dict["height"]),
                  meetsWallpaperResolutionGate(width: w, height: h) else { continue }

            let rawTitle = (dict["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "Pixiv #\(illustId)"
            let rawTags = (dict["tags"] as? [String]) ?? []

            // 永远封禁猎奇重口标签
            let lowerRawTagSet = Set(rawTags.map { $0.lowercased() })
            if !lowerRawTagSet.isDisjoint(with: hardBannedGoreAndAbuseTokens) {
                continue
            }

            // 全面拦截速涂摸鱼（落書き / rkgk / ワンドロ / ラフ）、单调白底立绘及生理不适的超巨乳/巨臀畸形比例作品
            if isAmateurSketchOrNonWallpaperDraft(title: rawTitle, tags: rawTags) {
                continue
            }
            if containsDiscomfortingExtremeProportion(title: rawTitle, tags: rawTags) {
                continue
            }

            // 若接口显式返回了真实 bookmarkCount / viewCount，过滤收藏极低或高浏览极低收藏率的新手粗糙练手作
            let explicitBookmarks = flexibleInt(dict["bookmarkCount"])
            let explicitViews = flexibleInt(dict["viewCount"])
            if let bCount = explicitBookmarks {
                let minRequired = isArtistProfileMode ? 65 : 160
                if bCount < minRequired && !isOfficialPopularPick {
                    continue
                }
                if let vCount = explicitViews, vCount >= 6000 {
                    let bookmarkRate = Double(bCount) / Double(vCount)
                    if bookmarkRate < 0.012 && bCount < 1500 {
                        continue
                    }
                }
            }

            guard let thumbURL = (dict["url"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !thumbURL.isEmpty else { continue }

            let upgradedPreview = upgradePixivMasterPreviewURL(from: thumbURL)
            let authorName = ((dict["userName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? fallbackAuthorName
            let authorId = flexibleString(dict["userId"]) ?? fallbackAuthorId
            let aiType = flexibleInt(dict["aiType"]) ?? 0
            let isAI = (aiType == 2) || rawTags.contains(where: { $0.lowercased().contains("ai生成") || $0.lowercased() == "aiイラスト" })

            let detectedMilestone = extractPixivUsersIriMilestone(from: rawTags, fallbackMilestone: milestoneHint)
            let effectiveFavCount: Int? = {
                switch (detectedMilestone, explicitBookmarks) {
                case let (m?, b?): return max(m, b)
                case let (m?, nil): return m
                case let (nil, b?): return b > 0 ? b : nil
                case (nil, nil): return nil
                }
            }()

            let resolvedPopCount: Int = {
                if let favs = effectiveFavCount {
                    return max(2200, favs * 3)
                }
                if isOfficialPopularPick {
                    return 16_000
                }
                return sourceSeedId != nil ? 4_800 : 2_200
            }()
            let resolvedPopBadge: String? = {
                if let m = detectedMilestone {
                    if m >= 10_000 {
                        return "★ \(m / 10_000)w+ 收藏"
                    }
                    return "★ \(m)+ 收藏"
                }
                if let b = explicitBookmarks, b >= 500 {
                    if b >= 10_000 {
                        return "★ \(RecommendationCandidate.formatCompactMetric(b)) 收藏"
                    }
                    return "♥ \(RecommendationCandidate.formatCompactMetric(b))"
                }
                if isOfficialPopularPick {
                    return "🔥 热门殿堂"
                }
                return nil
            }()

            let cleanTags = rawTags
                .filter { $0.range(of: #"\d+users入り$"#, options: .regularExpression) == nil && $0 != "R-18" && $0 != "R-18G" }
                .prefix(8)
                .map { $0 }

            // 美化无意义扩展名占位标题（如画师随便填写的 "png" / "jpg" / "無題"）
            let meaninglessTitles: Set<String> = ["png", "jpg", "jpeg", "illust", "untitled", "無題", "无题"]
            let title: String
            if meaninglessTitles.contains(rawTitle.lowercased()) {
                if let firstTag = cleanTags.first, let author = authorName {
                    title = "\(firstTag) · \(author)"
                } else if let author = authorName {
                    title = "无题插画 (\(author))"
                } else {
                    title = "Pixiv #\(illustId)"
                }
            } else {
                title = rawTitle
            }

            let isPixivR18 = (xRestrict == 1) || lowerRawTagSet.contains("r-18")
            let pageUrl = "https://www.pixiv.net/artworks/\(illustId)"
            output.append(
                RecommendationCandidate(
                    uniqueKey: "pixiv:\(illustId)",
                    platform: .pixiv,
                    siteBadge: "Pixiv",
                    artworkId: illustId,
                    upstreamPixivId: illustId,
                    canonicalSourceKey: "pixiv:\(illustId)",
                    title: title,
                    authorName: authorName,
                    authorId: authorId,
                    tags: cleanTags,
                    previewImageUrl: upgradedPreview,
                    fallbackPreviewUrl: thumbURL,
                    // 入库或试映时将通过 PlatformMetadataFetcher 解析出 img-original 真无损原图直链
                    originalImageUrl: pageUrl,
                    sourcePageUrl: pageUrl,
                    refererUrl: "https://www.pixiv.net/",
                    pixelWidth: w,
                    pixelHeight: h,
                    primaryHexHint: primaryHexHint,
                    styleHint: styleHint,
                    popularityCount: resolvedPopCount,
                    rawFavoritesCount: effectiveFavCount,
                    rawViewsCount: explicitViews,
                    popularityBadgeLabel: resolvedPopBadge,
                    isAIGenerated: isAI,
                    isNSFW: isPixivR18 ? true : nil,
                    reason: reason,
                    matchedClusterId: clusterId,
                    sourceSeedId: sourceSeedId,
                    collaborativeAffinityScore: collaborativeScoresById[illustId]
                )
            )
        }
        return output
    }

    private static func flexibleString(_ anyVal: Any?) -> String? {
        if let s = anyVal as? String, !s.isEmpty { return s }
        if let n = anyVal as? Int { return String(n) }
        if let n64 = anyVal as? Int64 { return String(n64) }
        if let num = anyVal as? NSNumber { return num.stringValue }
        return nil
    }

    private static func flexibleInt(_ anyVal: Any?) -> Int? {
        if let i = anyVal as? Int { return i }
        if let n = anyVal as? NSNumber { return n.intValue }
        if let s = anyVal as? String { return Int(s) }
        return nil
    }

    /// 将 AuraWall 12 标准色系映射至 Wallhaven API 支持的官方 6 位十六进制颜色参数
    public static func closestWallhavenColorHex(to category: StandardColorCategory) -> String {
        switch category {
        case .red: return "990000"
        case .orange: return "cc6633"
        case .yellow: return "ffcc33"
        case .green: return "77cc33"
        case .cyan: return "0099cc"
        case .blue: return "0066cc"
        case .purple: return "663399"
        case .pink: return "ea4c88"
        case .brown: return "663300"
        case .white: return "cccccc"
        case .gray: return "666666"
        case .black: return "000000"
        }
    }

    // MARK: - 4. 纯函数：画功草稿/畸形人体比例精准门控、三重去重、多目标融合打分与 MMR 多样性打散

    /// 统一桌面壁纸分辨率硬门槛：横屏/方图兼容标准 1080P (>= 1800×1000)，竖版作品严卡高精细度 (>= 1440×2048)
    private static func meetsWallpaperResolutionGate(width: Int, height: Int) -> Bool {
        if height > width {
            return width >= 1440 && height >= 2048
        }
        return max(width, height) >= 1800 && min(width, height) >= 1000
    }

    private static let draftAndStandeeSubstrings: [String] = [
        "落書き", "らくがき", "ラクガキ", "落書", "rkgk",
        "ラフ画", "下書き", "線画", "ワンドロ", "1ドロ", "60分一本勝負",
        "塗りの練習", "習作", "模写", "デッサン",
        "立ち絵", "フリー立ち絵", "表情差分", "三面図", "設定画", "キャラシート",
        "漫画", "4コマ", "四格", "ログ", "まとめ", "講座", "メイキング", "ドット絵", "セリフ", "台詞",
        "限时一天", "一日一绘", "每日一涂", "摸鱼", "速涂", "练习作"
    ]

    private static let draftExactWords: Set<String> = [
        "ラフ", "練習", "まとめ", "sketch", "doodle", "doodles", "doodle_inset",
        "unfinished", "rough", "lineart", "outline", "monochrome", "greyscale", "spot_color",
        "simple_background", "white_background", "grey_background", "transparent_background",
        "monochrome_background", "sketch_background", "character_sheet", "reference_sheet",
        "multiple_views", "turnaround", "concept_art", "comic", "4koma", "manga", "silent_comic",
        "speech_bubble", "thought_bubble", "spoken_question_mark", "spoken_ellipsis", "dialogue",
        "white_border", "framed", "photo_inset",
        "3d", "3dcg", "realistic", "photorealistic", "semi-realistic", "mikumikudance", "mmd",
        "koikatsu", "custom_cast", "honey_select", "daz_studio", "source_filmmaker", "vroid",
        "animated", "lowres", "jpeg_artifacts", "corrupted_file", "scan_artifacts",
        "microsoft_paint_(medium)", "tegaki_draw_and_tweet", "picrew_(medium)", "kisekae",
        "草稿", "线稿", "涂鸦", "摸鱼", "速涂", "黑白线稿", "简单背景", "白底立绘", "设定图"
    ]

    private static let extremeProportionSubstrings: [String] = [
        "超乳", "爆乳", "魔乳", "奇乳", "膨乳", "複乳", "超巨乳", "ガキ巨乳", "ロリ巨乳",
        "巨尻", "爆尻", "超尻", "デカ尻すぎ",
        "膨腹", "ボテ腹", "肥満", "肉塊",
        "アヘ顔", "イキ顔", "ふたなり", "触手", "中出し", "フェラ", "パイズリ", "セックス", "オナニー", "レイプ"
    ]

    private static let extremeProportionExactTokens: Set<String> = [
        "gigantic_breasts", "hyper_breasts", "absurdly_large_breasts", "oversized_breasts",
        "enormous_breasts", "colossal_breasts", "oppai_loli", "loli_big_breasts",
        "huge_ass", "gigantic_ass", "hyper_ass", "oversized_ass", "enormous_ass",
        "fat_ass", "giant_ass", "extreme_proportions", "absurdly_wide_hips",
        "absurdly_fat_mons", "fat_mons", "inflation", "body_inflation", "belly_inflation",
        "stomach_bulge", "cum_inflation", "pregnant", "hyper", "hyper_muscle", "macrophilia",
        "bad_anatomy", "bad_proportions", "bad_hands", "anatomical_nonsense", "disembodied_limb",
        "ahegao", "torogao", "rolled_eyes", "cross-eyed", "futanari",
        "sex", "vaginal", "anal", "fellatio", "irrumatio", "paizuri", "masturbation",
        "sex_toy", "dildo", "vibrator", "insertion", "vaginal_insertion", "anal_insertion",
        "penis", "erection", "testicles", "cum_in_pussy", "facial", "bukkake",
        "tentacles", "tentacle_sex", "rape", "spread_anus", "anus_focus"
    ]

    /// 任何分级开关下均永久铁血拦截的猎奇血腥（R-18G）与违规不适标签集合
    private static let hardBannedGoreAndAbuseTokens: Set<String> = [
        "r-18g", "guro", "gore", "scat", "feces", "coprophagia", "ryona",
        "bestiality", "necrophilia", "amputee", "quad_amputee", "decapitation",
        "disembowelment", "cannibalism", "torture", "snuff", "mutilation",
        "loli", "shota", "toddlercon", "グロ", "リョナ", "スカトロ", "切断", "欠損"
    ]

    /// 识别稚嫩速涂、草稿、1小时限时涂鸦、纯白/单色立绘、设定三视图与漫画日志（全推荐模式统一绝对禁止）
    public static func isAmateurSketchOrNonWallpaperDraft(
        title: String,
        tags: [String],
        rawGeneralTokens: Set<String> = [],
        rawMetaTokens: Set<String> = []
    ) -> Bool {
        if !rawGeneralTokens.isDisjoint(with: draftExactWords) || !rawMetaTokens.isDisjoint(with: draftExactWords) {
            return true
        }
        let lowerTitle = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !lowerTitle.isEmpty {
            if draftExactWords.contains(lowerTitle) { return true }
            if draftAndStandeeSubstrings.contains(where: { lowerTitle.contains($0) }) { return true }
        }
        for rawTag in tags {
            let clean = rawTag.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty else { continue }
            let lower = clean.lowercased()
            let snake = lower.replacingOccurrences(of: " ", with: "_")
            if draftExactWords.contains(lower) || draftExactWords.contains(snake) {
                return true
            }
            if draftAndStandeeSubstrings.contains(where: { lower.contains($0) }) {
                return true
            }
        }
        return false
    }

    /// 精准识别引发视觉与生理不适的极端畸形夸张身体比例及人体结构崩坏（保留协调唯美的原生性感比例，不误伤正常泳装/丰满身材）
    public static func containsDiscomfortingExtremeProportion(
        title: String,
        tags: [String],
        rawGeneralTokens: Set<String> = [],
        rawMetaTokens: Set<String> = []
    ) -> Bool {
        if !rawGeneralTokens.isDisjoint(with: extremeProportionExactTokens) ||
           !rawMetaTokens.isDisjoint(with: extremeProportionExactTokens) {
            return true
        }

        // 拦截无人物神态的纯胸臀怼镜头特写（如左下角无头臀部特写）
        let isOrganFocus = rawGeneralTokens.contains("ass_focus") ||
            rawGeneralTokens.contains("butt_focus") ||
            rawGeneralTokens.contains("breasts_focus") ||
            rawGeneralTokens.contains("pectoral_focus")
        if isOrganFocus {
            let isHeadlessCrop = rawGeneralTokens.contains("cropped_head") ||
                rawGeneralTokens.contains("out_of_frame") ||
                (rawGeneralTokens.contains("close-up") &&
                 !rawGeneralTokens.contains("looking_at_viewer") &&
                 !rawGeneralTokens.contains("smile") &&
                 !rawGeneralTokens.contains("blush"))
            if isHeadlessCrop {
                return true
            }
        }

        let lowerTitle = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !lowerTitle.isEmpty && extremeProportionSubstrings.contains(where: { lowerTitle.contains($0) }) {
            return true
        }
        for rawTag in tags {
            let lower = rawTag.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let snake = lower.replacingOccurrences(of: " ", with: "_")
            if extremeProportionExactTokens.contains(lower) || extremeProportionExactTokens.contains(snake) {
                return true
            }
            if extremeProportionSubstrings.contains(where: { lower.contains($0) }) {
                return true
            }
        }
        return false
    }

    /// 从 Booru 精细光影、景深与官方原画元标签评估商业壁纸级画功先验加分 (0.0 ... 11.5)
    public static func computeBooruCraftsmanshipBonus(
        generalTokens: Set<String>,
        metaTokens: Set<String>
    ) -> Double {
        var bonus = 0.0
        if !metaTokens.isDisjoint(with: ["official_art", "official_wallpaper", "key_visual", "game_cg", "promotional_art"]) ||
           !generalTokens.isDisjoint(with: ["official_art", "official_wallpaper"]) {
            bonus += 4.5
        }
        if !generalTokens.isDisjoint(with: ["scenery", "detailed_background", "wallpaper"]) {
            bonus += 3.5
        }
        let lightingHits = generalTokens.intersection([
            "depth_of_field", "backlighting", "dappled_sunlight", "tyndall_effect",
            "chromatic_aberration", "lens_flare", "starry_sky", "reflection", "sunset"
        ]).count
        if lightingHits > 0 {
            bonus += min(3.5, Double(lightingHits) * 1.4)
        }
        return min(11.5, bonus)
    }

    /// 提取单张候选壁纸用于「同一标签单次最多推荐 N 张」配额统计的跨语种规范化标签键集合
    public static func extractQuotaTagKeys(for candidate: RecommendationCandidate) -> Set<String> {
        var keys = Set<String>()
        if let anchor = candidate.reason.anchorTag,
           let anchorKey = AnimeTagKnowledgeBase.canonicalRecommendationQuotaTagKey(for: anchor, isExplicitAnchor: true) {
            keys.insert(anchorKey)
        }
        for rawTag in candidate.tags {
            if let tagKey = AnimeTagKnowledgeBase.canonicalRecommendationQuotaTagKey(for: rawTag, isExplicitAnchor: false) {
                keys.insert(tagKey)
            }
        }
        return keys
    }

    public static func filterScoreAndDiversify(
        candidates: [RecommendationCandidate],
        profile: UserTasteProfile,
        ownership: LocalLibraryOwnershipIndex,
        feedback: RecommendationFeedbackStore,
        filterAI: Bool,
        strictScreenAspect: Bool,
        allowNSFW: Bool = true,
        popularityStrategy: DiscoverPopularityStrategy = .hallOfFame,
        excludeRecentDailyExposures: Bool,
        maxPerArtist: Int = 2,
        maxPerTag: Int = 2,
        maxResults: Int = 18,
        seedContext: SeedScoringContext? = nil,
        exemptQuotaTagKeys: Set<String> = []
    ) -> [RecommendationCandidate] {
        var seenIdentityKeys = Set<String>()
        var dedupedPool: [RecommendationCandidate] = []
        var poolIndexByIdentityKey: [String: Int] = [:]

        let preferredTagWeights: [String: Double] = {
            var dict: [String: Double] = [:]
            for t in (profile.topCharactersAndIPs + profile.topAestheticTags) {
                dict[t.displayName.lowercased()] = t.weight
                if let b = t.booruQueryTag { dict[b.lowercased()] = t.weight }
                if let w = t.wallhavenQueryTerm { dict[w.lowercased()] = t.weight }
                if let px = t.pixivQueryTag { dict[px.lowercased()] = t.weight }
            }
            return dict
        }()
        let maxTagRefWeight = max(1.0, preferredTagWeights.values.max() ?? 5.0)
        let favArtistKeys = Set(profile.topArtists.map { $0.artistKey.lowercased() })
        let favArtistNames = Set(profile.topArtists.map { $0.authorName.lowercased() })

        for var item in candidates {
            // 1. AI 量产图与全年龄安全模式过滤门控
            if filterAI && item.isAIGenerated {
                continue
            }
            if !allowNSFW && item.isRestrictedNSFW {
                continue
            }

            // 1B. 全模式硬性封杀稚嫩草稿、1小时速涂、白底立绘与极端畸形夸张身体比例
            if isAmateurSketchOrNonWallpaperDraft(title: item.title, tags: item.tags) {
                continue
            }
            if containsDiscomfortingExtremeProportion(title: item.title, tags: item.tags) {
                continue
            }

            // 2. 极端异常长宽比与 SD 低清门控
            let ratio = item.aspectRatioValue
            if ratio < 0.48 || ratio > 3.80 {
                continue
            }
            if item.resolutionTier == .sd {
                continue
            }

            // 3. 严格屏幕比例适配开关
            if strictScreenAspect && !profile.targetAspectCategories.isEmpty {
                let matchesTarget: Bool = {
                    if profile.targetAspectCategories.contains(item.aspectCategory) {
                        return true
                    }
                    if !profile.targetAspectCategories.contains(.portrait) && item.aspectCategory == .portrait {
                        return false
                    }
                    return profile.targetAspectCategories.contains(item.aspectCategory)
                }()
                if !matchesTarget { continue }
            }

            // 4. 本地图库已拥有壁纸去重（涵盖 uniqueKey / Pixiv ID / MD5 / 规范化 Source）
            if ownership.alreadyOwns(item) {
                continue
            }

            // 5. 负反馈与历史已推荐曝光硬屏蔽（确保点击「换一批」绝不出现上一批已推过或已点不喜欢的壁纸）
            if feedback.dismissedCandidateKeys.contains(item.uniqueKey) ||
               feedback.softDislikedCandidateKeys.contains(item.uniqueKey) {
                continue
            }
            if excludeRecentDailyExposures && feedback.hasRecentlyExposed(item) {
                continue
            }
            if let ak = item.normalizedArtistKey, feedback.blockedArtists.contains(ak) {
                continue
            }
            if let aname = item.authorName?.lowercased(), feedback.blockedArtists.contains(aname) {
                continue
            }

            // 6. 多维融合打分 (0...100) + Rocchio 贝叶斯数量惯性负向惩罚
            let semanticScore: Double
            var artistCollabScore: Double = 0
            let styleMatchBonus: Double

            if let seedCtx = seedContext {
                // 单图「以图寻觅」种子中心化打分：防止全局旧画像压制当前种子图的独特画风、角色或色调
                var seedTagHits = 0
                for rawTag in item.tags {
                    let lower = rawTag.lowercased()
                    if seedCtx.activeTagLowerNames.contains(lower) {
                        seedTagHits += 1
                    } else if let qk = AnimeTagKnowledgeBase.canonicalRecommendationQuotaTagKey(for: rawTag, isExplicitAnchor: true),
                              seedCtx.activeTagQuotaKeys.contains(qk) {
                        seedTagHits += 1
                    }
                }
                if let anchor = item.reason.anchorTag?.lowercased(), seedCtx.activeTagLowerNames.contains(anchor) {
                    seedTagHits = max(seedTagHits, 1)
                }

                let matchesSeedArtist: Bool = {
                    if let sId = seedCtx.seedAuthorIdLower, let iId = item.authorId?.lowercased(), sId == iId {
                        return true
                    }
                    if let sName = seedCtx.seedAuthorNameLower, let iName = item.authorName?.lowercased(), sName == iName {
                        return true
                    }
                    return false
                }()

                let hintColorSim = DislikeSteeringEngine.computeHexColorSimilarity(item.primaryHexHint, seedCtx.seedPrimaryHex)
                let isCollabSource = (item.sourceSeedId != nil || item.reason.kind == .collaborativeStyle)

                switch seedCtx.focusMode {
                case .comprehensive:
                    let base = isCollabSource ? 25.0 : 15.0
                    semanticScore = min(36.0, base + Double(seedTagHits) * 8.5)
                    artistCollabScore = matchesSeedArtist ? 23.0 : (isCollabSource ? 20.0 : 14.0)
                    styleMatchBonus = (item.styleHint == seedCtx.seedStyle ? 6.0 : 2.5) + hintColorSim * 4.0

                case .sameArtist:
                    semanticScore = min(30.0, 14.0 + Double(seedTagHits) * 7.0)
                    artistCollabScore = matchesSeedArtist ? 32.0 : 8.0
                    styleMatchBonus = (item.styleHint == seedCtx.seedStyle ? 6.0 : 3.0)

                case .colorAndMood:
                    let candColor = DislikeSteeringEngine.inferColorAndBrightness(fromHex: item.primaryHexHint).color
                    let colorBase = (candColor == seedCtx.seedColor ? 14.0 : 6.0) + hintColorSim * 14.0
                    semanticScore = min(36.0, colorBase + Double(seedTagHits) * 6.0)
                    artistCollabScore = isCollabSource ? 19.0 : (matchesSeedArtist ? 16.0 : 12.0)
                    styleMatchBonus = (item.styleHint == seedCtx.seedStyle ? 8.0 : 3.5)
                }
            } else {
                var matchedTagWeightSum: Double = 0
                for rawTag in item.tags {
                    let lower = rawTag.lowercased()
                    if let w = preferredTagWeights[lower] {
                        matchedTagWeightSum += w
                    } else if let booru = AnimeTagKnowledgeBase.reverseCanonicalBooruTag(for: lower),
                              let w = preferredTagWeights[booru] {
                        matchedTagWeightSum += w * 0.9
                    }
                }

                let semanticBase: Double = (item.reason.kind == .collaborativeStyle || item.reason.kind == .similarToSeed) ? 24.0 : 14.0
                semanticScore = min(35.0, semanticBase + (matchedTagWeightSum / maxTagRefWeight) * 21.0)

                if item.reason.kind == .collaborativeStyle || item.reason.kind == .similarToSeed {
                    artistCollabScore += 19.0
                } else if item.reason.kind == .favoriteArtist {
                    artistCollabScore += 22.0
                } else if item.reason.kind == .characterOrIP {
                    artistCollabScore += 16.0
                } else if item.reason.kind == .aestheticCluster {
                    artistCollabScore += 12.0
                } else {
                    artistCollabScore += 8.0
                }
                if let ak = item.normalizedArtistKey, favArtistKeys.contains(ak) {
                    artistCollabScore = min(24.0, artistCollabScore + 6.0)
                } else if let aname = item.authorName?.lowercased(), favArtistNames.contains(aname) {
                    artistCollabScore = min(24.0, artistCollabScore + 5.0)
                }
                styleMatchBonus = (profile.prefersAnimeFocus && item.styleHint == .anime) ? 7.0 : 4.5
            }

            var screenFitScore: Double = 0
            if profile.targetAspectCategories.contains(item.aspectCategory) {
                screenFitScore += 13.0
            } else if item.aspectCategory == .standardLandscape || item.aspectCategory == .ultrawide {
                screenFitScore += 9.5
            } else if !strictScreenAspect && item.aspectCategory == .portrait {
                // 未开启「仅限横屏」时允许高画功竖版作品与横屏自然混排，交由卡片醒目标注「竖版佳作」
                screenFitScore += 8.5
            } else {
                screenFitScore += 2.0
            }
            switch item.resolutionTier {
            case .uhd5K: screenFitScore += 9.0
            case .uhd4K: screenFitScore += 8.0
            case .qhd: screenFitScore += 6.5
            case .fhd: screenFitScore += 4.5
            case .sd: screenFitScore += 0.0
            }

            let popCap: Double
            let popMultiplier: Double
            switch popularityStrategy {
            case .hallOfFame:
                popCap = 23.0
                popMultiplier = 5.4
            case .risingPopular:
                popCap = 18.0
                popMultiplier = 4.3
            case .balanced:
                popCap = 15.0
                popMultiplier = 3.6
            }
            let popScore = min(popCap, log10(Double(max(10, item.popularityCount))) * popMultiplier)
            let collabBonus: Double = {
                guard let aff = item.collaborativeAffinityScore, aff > 0 else { return 0.0 }
                return min(8.5, log10(1.0 + aff) * 4.5)
            }()
            let craftHintBonus = min(10.0, max(0.0, item.craftBonusHint ?? 0.0))

            let dislikePenalty = DislikeSteeringEngine.computeMetadataRocchioDislikePenalty(
                for: item,
                profile: profile,
                feedback: feedback
            )
            // 若单张候选累积负向斥力已超过重度雷区阈值 (>= 48)，直接从召回池淘汰
            if dislikePenalty >= 48.0 {
                continue
            }

            item.score = max(
                1.0,
                min(99.5, semanticScore + artistCollabScore + screenFitScore + popScore + styleMatchBonus + collabBonus + craftHintBonus - dislikePenalty)
            )

            // 同批次同源元数据合并择优（若两个通道返回了相同 Pixiv ID / MD5 / Source 的作品，保留分辨率更高者）
            let itemIdentityKeys = item.allDeduplicationIdentityKeys
            if let existingKey = itemIdentityKeys.first(where: { seenIdentityKeys.contains($0) }) {
                if let existingIdx = poolIndexByIdentityKey[existingKey] {
                    let oldPixels = dedupedPool[existingIdx].pixelWidth * dedupedPool[existingIdx].pixelHeight
                    let newPixels = item.pixelWidth * item.pixelHeight
                    if newPixels > oldPixels {
                        dedupedPool[existingIdx] = item
                        for k in itemIdentityKeys {
                            seenIdentityKeys.insert(k)
                            poolIndexByIdentityKey[k] = existingIdx
                        }
                    }
                }
                continue
            }

            let insertedIdx = dedupedPool.count
            dedupedPool.append(item)
            for k in itemIdentityKeys {
                seenIdentityKeys.insert(k)
                poolIndexByIdentityKey[k] = insertedIdx
            }
        }

        let scoredPool = dedupedPool.sorted { $0.score > $1.score }
        guard !scoredPool.isEmpty else { return [] }

        // 7. MMR (Maximal Marginal Relevance) 贪心多样性打散重排（严格限制同画师 <= maxPerArtist 且同一标签 <= maxPerTag）
        let lambda = 0.74
        var selected: [RecommendationCandidate] = []
        var remaining = scoredPool
        var countByArtist: [String: Int] = [:]
        var countByTag: [String: Int] = [:]

        var quotaTagKeysByUniqueKey: [String: Set<String>] = [:]
        quotaTagKeysByUniqueKey.reserveCapacity(scoredPool.count)
        var collabTagFreq: [String: Int] = [:]
        for cand in scoredPool {
            let qks = extractQuotaTagKeys(for: cand)
            quotaTagKeysByUniqueKey[cand.uniqueKey] = qks
            if seedContext != nil && cand.sourceSeedId != nil {
                for tk in qks {
                    collabTagFreq[tk, default: 0] += 1
                }
            }
        }
        // 单图「以图寻觅」模式下：自动从原站协同池高频共现词中识别本命主题与伴随外貌词予以协同豁免，防止同角色好图被伴随标签误截断为单页 2~4 张
        let inferredSeedCollabExemptKeys: Set<String> = {
            guard seedContext != nil, !collabTagFreq.isEmpty else { return [] }
            let dominant = collabTagFreq
                .filter { $0.value >= 3 }
                .sorted { $0.value > $1.value }
                .prefix(6)
                .map(\.key)
            return Set(dominant)
        }()

        while selected.count < maxResults && !remaining.isEmpty {
            var bestIndex: Int? = nil
            var bestMMRScore: Double = -.infinity

            for (idx, cand) in remaining.enumerated() {
                if maxPerArtist > 0,
                   let ak = cand.normalizedArtistKey,
                   (countByArtist[ak] ?? 0) >= maxPerArtist {
                    continue
                }

                // 在单图「以图寻觅」模式下，原站协同图谱直接衍生出的同画风作品豁免种子自身激活标签的 2 张截断，防止同画风主力被泛标签挤出
                let effectiveExemptForCand: Set<String> = {
                    if let seedCtx = seedContext, cand.sourceSeedId != nil {
                        return exemptQuotaTagKeys
                            .union(seedCtx.activeTagQuotaKeys)
                            .union(inferredSeedCollabExemptKeys)
                    }
                    return exemptQuotaTagKeys
                }()

                let candTagKeys = (quotaTagKeysByUniqueKey[cand.uniqueKey] ?? []).subtracting(effectiveExemptForCand)
                if maxPerTag > 0,
                   candTagKeys.contains(where: { (countByTag[$0] ?? 0) >= maxPerTag }) {
                    continue
                }

                // 计算与已入选集合的最大相似度惩罚（同画师、同规范标签/锚点、同平台连续扎堆）
                var maxSimilarity: Double = 0.0
                for picked in selected {
                    var sim: Double = 0.0
                    if maxPerArtist > 0,
                       let ak1 = cand.normalizedArtistKey, let ak2 = picked.normalizedArtistKey, ak1 == ak2 {
                        sim += 0.65
                    }
                    let pickedTagKeys = (quotaTagKeysByUniqueKey[picked.uniqueKey] ?? []).subtracting(exemptQuotaTagKeys)
                    if (cand.reason.anchorTag != nil && cand.reason.anchorTag == picked.reason.anchorTag)
                        || (!candTagKeys.isEmpty && !candTagKeys.isDisjoint(with: pickedTagKeys)) {
                        sim += 0.45
                    }
                    if cand.matchedClusterId != nil && cand.matchedClusterId == picked.matchedClusterId {
                        sim += 0.25
                    }
                    if cand.siteBadge == picked.siteBadge {
                        sim += 0.12
                    }
                    maxSimilarity = max(maxSimilarity, min(1.0, sim))
                }

                let mmr = lambda * (cand.score / 100.0) - (1.0 - lambda) * maxSimilarity
                if mmr > bestMMRScore {
                    bestMMRScore = mmr
                    bestIndex = idx
                }
            }

            guard let chosenIdx = bestIndex else { break }
            let winner = remaining.remove(at: chosenIdx)
            if let ak = winner.normalizedArtistKey {
                countByArtist[ak, default: 0] += 1
            }
            if let winnerTags = quotaTagKeysByUniqueKey[winner.uniqueKey] {
                let winnerExempt: Set<String> = {
                    if let seedCtx = seedContext, winner.sourceSeedId != nil {
                        return exemptQuotaTagKeys
                            .union(seedCtx.activeTagQuotaKeys)
                            .union(inferredSeedCollabExemptKeys)
                    }
                    return exemptQuotaTagKeys
                }()
                for tk in winnerTags where !winnerExempt.contains(tk) {
                    countByTag[tk, default: 0] += 1
                }
            }
            selected.append(winner)
        }

        return selected
    }

    // MARK: - 5. 端侧画功美学质检硬门控、Kaloscope 256 维纯画风精排与 128-bit 视觉感知哈希终极去重

    private nonisolated static func downsampleLocalSeedCGImage(at url: URL, maxPixel: Int = 768) -> CGImage? {
        guard StorageService.shared.isSupportedImageFile(url) else { return nil }
        let sourceOpts: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let src = CGImageSourceCreateWithURL(url as CFURL, sourceOpts as CFDictionary) else {
            return nil
        }
        let thumbOpts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, thumbOpts as CFDictionary)
    }

    private func finalizeWithVisualDedupAndPrewarm(
        rankedCandidates: [RecommendationCandidate],
        ownership: LocalLibraryOwnershipIndex,
        feedback: RecommendationFeedbackStore,
        prewarmThumbnails: Bool,
        allowNSFW: Bool = true,
        auth: SiteAuthBundle = .empty,
        trustedArtistKeys: Set<String> = [],
        maxPerArtist: Int = 2,
        maxPerTag: Int = 2,
        targetCount: Int,
        seedForVisualRerank: SeedWallpaperDescriptor? = nil,
        focusMode: SimilarExploreFocusMode = .comprehensive,
        exemptQuotaTagKeys: Set<String> = [],
        personalBaseline: PersonalAestheticBaseline? = nil
    ) async -> FinalizedRecommendationBatch {
        let context = PageVisualAuditContext(
            seedForVisualRerank: seedForVisualRerank,
            focusMode: focusMode,
            exemptQuotaTagKeys: exemptQuotaTagKeys,
            personalBaseline: personalBaseline,
            maxPerArtistPerPage: maxPerArtist,
            maxPerTagPerPage: maxPerTag,
            prewarmThumbnails: prewarmThumbnails,
            allowNSFW: allowNSFW,
            auth: auth,
            trustedArtistKeys: trustedArtistKeys
        )
        return await auditNextRecommendationPage(
            unverifiedPool: rankedCandidates,
            alreadyAcceptedAcrossPages: [],
            alreadyAcceptedAnchors: [],
            ownership: ownership,
            feedback: feedback,
            context: context,
            targetPageSize: targetCount
        )
    }

    /// 按需从大容量未审储备池中流式抠脸精审出单页（默认 20 张）无唐脸、无重复精品，并将剩余未审池原样交回供零风控翻页复用
    public func auditNextRecommendationPage(
        unverifiedPool: [RecommendationCandidate],
        alreadyAcceptedAcrossPages: [RecommendationCandidate] = [],
        alreadyAcceptedAnchors: [DuplicateDetectionService.VisualDedupAnchor] = [],
        ownership: LocalLibraryOwnershipIndex,
        feedback: RecommendationFeedbackStore,
        context: PageVisualAuditContext,
        targetPageSize: Int = 20
    ) async -> FinalizedRecommendationBatch {
        guard !unverifiedPool.isEmpty, targetPageSize > 0 else {
            return FinalizedRecommendationBatch(
                candidates: [],
                visualAnchorsByKey: [:],
                remainingUnverifiedPool: [],
                auditContext: context
            )
        }

        let seedForVisualRerank = context.seedForVisualRerank
        let focusMode = context.focusMode
        let exemptQuotaTagKeys = context.exemptQuotaTagKeys
        let personalBaseline = context.personalBaseline
        let prewarmThumbnails = context.prewarmThumbnails
        let maxPerTag = context.maxPerTagPerPage
        let maxPerArtist = context.maxPerArtistPerPage

        // 1. 加载本地图库、历史曝光与当前多页会话前序页面的视觉签名集合（确保跨页 100% 零重复）
        let libraryAnchors = await DuplicateDetectionService.shared.collectLibraryVisualAnchors(
            for: ownership.localFileRefsForVisualCheck
        )
        let exposedAnchors = feedback.recentExposedVisualRecords.map(\.anchor) + alreadyAcceptedAnchors
        var alreadyShownIdentityKeys = Set<String>()
        for prev in alreadyAcceptedAcrossPages {
            alreadyShownIdentityKeys.formUnion(prev.allDeduplicationIdentityKeys)
        }

        // 2. 准备种子图的 Vision FeaturePrint 与 CaFormer/Kaloscope 质量风格基准
        let now = Date()
        let activeVisualPrototypes: [DislikeSteeringEngine.ResolvedVisualPrototype] = feedback.negativeVisualPrototypes.compactMap { proto in
            let strength = proto.effectiveStrength(at: now)
            guard strength >= 0.08 else { return nil }
            let printObs = proto.featurePrintArchive.flatMap { DislikeSteeringEngine.unarchiveFeaturePrint(from: $0) }
            return DislikeSteeringEngine.ResolvedVisualPrototype(proto: proto, print: printObs, strength: strength)
        }

        var resolvedSeedCGImage: CGImage? = nil
        var resolvedSeedPrint: VNFeaturePrintObservation? = seedForVisualRerank?.featurePrintArchive.flatMap {
            DislikeSteeringEngine.unarchiveFeaturePrint(from: $0)
        }
        var resolvedSeedQualityRecord: VisualQualityAndStyleRecord? = nil

        if let seed = seedForVisualRerank, prewarmThumbnails {
            if let localURL = seed.localFileURL {
                resolvedSeedCGImage = await Task.detached(priority: .userInitiated) {
                    Self.downsampleLocalSeedCGImage(at: localURL, maxPixel: 768)
                }.value
            } else if let remotePrev = seed.remotePreviewURL {
                if let nsImg = await ThumbnailCache.shared.remotePreviewImage(
                    primaryURL: remotePrev,
                    fallbackURL: seed.remoteFallbackPreviewURL,
                    referer: seed.remoteRefererURL,
                    maxPixel: 768
                ) {
                    resolvedSeedCGImage = nsImg.cgImage(forProposedRect: nil, context: nil, hints: nil)
                }
            }

            if let seedCG = resolvedSeedCGImage {
                if resolvedSeedPrint == nil,
                   let fpArchive = await DislikeSteeringEngine.computeArchivedFeaturePrintAsync(from: seedCG) {
                    resolvedSeedPrint = DislikeSteeringEngine.unarchiveFeaturePrint(from: fpArchive)
                }
                resolvedSeedQualityRecord = await AnimeQualityAndStyleService.shared.evaluateImage(
                    cgImage: seedCG,
                    cacheKey: "seed:\(seed.localFileHash ?? seed.seedKey)",
                    runCamieProportionCheck: false
                )
            }
        }

        let seedActiveQuotaKeys: Set<String> = {
            guard let seed = seedForVisualRerank else { return [] }
            var base = SeedScoringContext(seed: seed, focusMode: focusMode, activeAnchorTags: nil).activeTagQuotaKeys
            var collabFreq: [String: Int] = [:]
            for cand in unverifiedPool where cand.sourceSeedId != nil {
                for tk in Self.extractQuotaTagKeys(for: cand) {
                    collabFreq[tk, default: 0] += 1
                }
            }
            for (tk, cnt) in collabFreq.sorted(by: { $0.value > $1.value }).prefix(6) where cnt >= 3 {
                base.insert(tk)
            }
            return base
        }()
        let seedLocalSignature: PerceptualImageSignature? = {
            guard seedForVisualRerank?.originKind == .externalImage,
                  let cg = resolvedSeedCGImage else {
                return nil
            }
            return DuplicateDetectionService.computePerceptualSignature(from: cg)
        }()
        let seedAllowsProportion = Double(resolvedSeedQualityRecord?.extremeProportionRisk ?? 0) >= 0.38
        let isMinimalistSeed = (seedForVisualRerank?.styleCategory == .minimalist)

        struct CandidateInspectedBundle: Sendable {
            let uniqueKey: String
            let anchor: DuplicateDetectionService.VisualDedupAnchor?
            let visionEval: DislikeSteeringEngine.CandidateVisualEvaluation
            let qualityStyle: VisualQualityAndStyleRecord?
        }

        func effectiveExemptKeys(for candidate: RecommendationCandidate) -> Set<String> {
            if seedForVisualRerank != nil && candidate.sourceSeedId != nil {
                return exemptQuotaTagKeys.union(seedActiveQuotaKeys)
            }
            return exemptQuotaTagKeys
        }

        var accepted: [RecommendationCandidate] = []
        var acceptedAnchors: [DuplicateDetectionService.VisualDedupAnchor?] = []
        var acceptedTagCounts: [String: Int] = [:]
        var acceptedArtistCounts: [String: Int] = [:]
        var finalAnchorsMap: [String: DuplicateDetectionService.VisualDedupAnchor] = [:]
        // 本页因单页单标签/单画师配额暂满但自身已通过抠脸质检的好图，自动顺延留入下一页储备池头部，绝不白白丢弃！
        var deferredQualifiedForNextPages: [RecommendationCandidate] = []

        func wouldExceedTagQuota(_ tagKeys: Set<String>, exempt: Set<String>, subtracting removedKeys: Set<String> = []) -> Bool {
            guard maxPerTag > 0 else { return false }
            for tk in tagKeys where !exempt.contains(tk) {
                let base = acceptedTagCounts[tk] ?? 0
                let effective = removedKeys.contains(tk) ? max(0, base - 1) : base
                if effective >= maxPerTag {
                    return true
                }
            }
            return false
        }

        func wouldExceedArtistQuota(_ candidate: RecommendationCandidate, replacing oldCandidate: RecommendationCandidate? = nil) -> Bool {
            guard maxPerArtist > 0, let ak = candidate.normalizedArtistKey else { return false }
            var cur = acceptedArtistCounts[ak] ?? 0
            if let oldAk = oldCandidate?.normalizedArtistKey, oldAk == ak {
                cur = max(0, cur - 1)
            }
            return cur >= maxPerArtist
        }

        let chunkSize = max(targetPageSize + 10, 30)
        let maxVisualConcurrency = 6
        var poolCursor = 0

        while accepted.count < targetPageSize && poolCursor < unverifiedPool.count {
            if Task.isCancelled { break }
            let endIdx = min(unverifiedPool.count, poolCursor + chunkSize)
            let rawChunk = unverifiedPool[poolCursor..<endIdx].filter { cand in
                cand.allDeduplicationIdentityKeys.isDisjoint(with: alreadyShownIdentityKeys)
            }
            poolCursor = endIdx
            if rawChunk.isEmpty { continue }

            let inspectSlice = Array(rawChunk)
            let seedPrintSnap = resolvedSeedPrint

            let computedVisuals: [CandidateInspectedBundle] = await withTaskGroup(
                of: CandidateInspectedBundle.self
            ) { group in
                var nextIndex = 0
                let initialBatch = min(maxVisualConcurrency, inspectSlice.count)

                func enqueueCandidate(_ cand: RecommendationCandidate) {
                    group.addTask {
                        guard prewarmThumbnails, !Task.isCancelled else {
                            return CandidateInspectedBundle(
                                uniqueKey: cand.uniqueKey,
                                anchor: nil,
                                visionEval: DislikeSteeringEngine.CandidateVisualEvaluation(),
                                qualityStyle: nil
                            )
                        }
                        guard let nsImg = await ThumbnailCache.shared.remotePreviewImage(
                            primaryURL: cand.previewImageUrl,
                            fallbackURL: cand.fallbackPreviewUrl,
                            referer: cand.refererUrl,
                            maxPixel: 768
                        ), let cgImg = nsImg.cgImage(forProposedRect: nil, context: nil, hints: nil),
                           let sig = DuplicateDetectionService.computePerceptualSignature(from: cgImg) else {
                            return CandidateInspectedBundle(
                                uniqueKey: cand.uniqueKey,
                                anchor: nil,
                                visionEval: DislikeSteeringEngine.CandidateVisualEvaluation(),
                                qualityStyle: nil
                            )
                        }
                        let decodedRatio = Double(cgImg.width) / Double(max(1, cgImg.height))
                        let needsVisionEval = !activeVisualPrototypes.isEmpty || seedForVisualRerank != nil
                        let evalResult = needsVisionEval
                            ? await DislikeSteeringEngine.evaluateCandidateVisualsAsync(
                                for: cgImg,
                                resolvedPrototypes: activeVisualPrototypes,
                                seedPrint: seedPrintSnap,
                                seedColor: seedForVisualRerank?.standardColor,
                                seedBrightness: seedForVisualRerank?.brightnessLevel,
                                seedWarmth: seedForVisualRerank?.warmthLevel,
                                seedPrimaryHex: seedForVisualRerank?.primaryHex
                            )
                            : DislikeSteeringEngine.CandidateVisualEvaluation()

                        let isAnimeCandidate = (cand.styleHint == .anime || cand.platform == .pixiv || cand.platform == .konachan || cand.siteBadge == "Danbooru")
                        let qualityRec = await AnimeQualityAndStyleService.shared.evaluateImage(
                            cgImage: cgImg,
                            cacheKey: "cand:\(cand.uniqueKey)",
                            runCamieProportionCheck: isAnimeCandidate
                        )

                        return CandidateInspectedBundle(
                            uniqueKey: cand.uniqueKey,
                            anchor: DuplicateDetectionService.VisualDedupAnchor(signature: sig, aspectRatio: decodedRatio),
                            visionEval: evalResult,
                            qualityStyle: qualityRec
                        )
                    }
                }

                while nextIndex < initialBatch {
                    enqueueCandidate(inspectSlice[nextIndex])
                    nextIndex += 1
                }

                var dictList: [CandidateInspectedBundle] = []
                dictList.reserveCapacity(inspectSlice.count)
                for await bundle in group {
                    dictList.append(bundle)
                    if nextIndex < inspectSlice.count {
                        enqueueCandidate(inspectSlice[nextIndex])
                        nextIndex += 1
                    }
                }
                return dictList
            }

            let candByKey = Dictionary(uniqueKeysWithValues: inspectSlice.map { ($0.uniqueKey, $0) })
            var chunkAnchors: [String: DuplicateDetectionService.VisualDedupAnchor] = [:]
            var scoreDeltaByKey: [String: Double] = [:]
            var hardRejectedKeys = Set<String>()

            for bundle in computedVisuals {
                let k = bundle.uniqueKey
                if let anchor = bundle.anchor {
                    chunkAnchors[k] = anchor
                }
                guard let cand = candByKey[k] else { continue }

                let isAnimeCand = (cand.styleHint == .anime || cand.platform == .pixiv || cand.platform == .konachan || cand.siteBadge == "Danbooru")
                // 对启用视觉预热的二次元候选，若远程缩略图无法拉取（404 死链）导致无法完成抠脸审查，直接拒之门外不放盲盒入场
                if prewarmThumbnails && isAnimeCand && bundle.qualityStyle == nil {
                    hardRejectedKeys.insert(k)
                    continue
                }

                var delta = -bundle.visionEval.dislikePenalty

                if let qr = bundle.qualityStyle {
                    // 铁血门控 A：视觉级极端畸形夸张身体比例（超巨乳/巨臀/人体比例崩坏）一票否决
                    if !seedAllowsProportion && qr.extremeProportionRisk >= 0.40 {
                        hardRejectedKeys.insert(k)
                        continue
                    }

                    // 铁血门控 B：纯白/纯灰无背景单人站桩立绘、多立绘并排换装设定图与涂鸦草稿一票否决
                    if cand.styleHint != .minimalist && !isMinimalistSeed {
                        if qr.amateurOrStandeeRisk >= 0.56 {
                            hardRejectedKeys.insert(k)
                            continue
                        }
                        if qr.detectedFaceCount >= 4 && qr.amateurOrStandeeRisk >= 0.34 {
                            hardRejectedKeys.insert(k)
                            continue
                        }
                    }

                    // 铁血门控 C：二次元人脸 1.35x 头肩抠图神态专审 + CaFormer 七档美学硬底线（竖屏候选门槛更严）
                    let isPortraitCand = (cand.aspectCategory == .portrait)
                    let baseFloor = personalBaseline?.animeCraftHardFloor
                    let calibratedFloor: Double? = {
                        guard isAnimeCand else { return 0.30 }
                        if let sq = resolvedSeedQualityRecord, sq.hasDedicatedAestheticModel == qr.hasDedicatedAestheticModel {
                            return max(baseFloor ?? 0.52, min(0.64, Double(sq.aestheticScore) - 0.12))
                        }
                        return baseFloor
                    }()
                    if !qr.passesStrictFaceAndCraftGate(
                        isPortrait: isPortraitCand,
                        isAnime: isAnimeCand,
                        hardFloor01: calibratedFloor
                    ) {
                        hardRejectedKeys.insert(k)
                        continue
                    }
                    delta += qr.faceAwareQualityBonus(isAnime: isAnimeCand)

                    // 纯画风解耦向量（Kaloscope 3.0 256-D / Camie 画师流派指纹）精排与异画风熔断
                    if seedForVisualRerank != nil, let seedQR = resolvedSeedQualityRecord {
                        var pureStyleSim: Double? = nil
                        if let cVec = qr.styleVector256, let sVec = seedQR.styleVector256, cVec.count == 256, sVec.count == 256 {
                            let rawCos = AnimeQualityAndStyleService.cosineSimilarity256(cVec, sVec)
                            let isPureTagFallback = (cand.sourceSeedId == nil && cand.reason.kind == .similarToSeed)
                            if isPureTagFallback && focusMode == .comprehensive && rawCos < 0.24 {
                                hardRejectedKeys.insert(k)
                                continue
                            }
                            pureStyleSim = max(0.0, min(1.0, (rawCos + 0.10) / 0.90))
                        } else if let cSp = qr.sparseArtistStyle, let sSp = seedQR.sparseArtistStyle, !cSp.isEmpty, !sSp.isEmpty {
                            pureStyleSim = AnimeQualityAndStyleService.sparseCosineSimilarity(cSp, sSp)
                        }

                        if let pSim = pureStyleSim {
                            switch focusMode {
                            case .comprehensive: delta += pSim * 34.0
                            case .colorAndMood: delta += pSim * 22.0
                            case .sameArtist: delta += pSim * 18.0
                            }
                        }
                    } else if let baseline = personalBaseline,
                              let manifoldSim = baseline.bestStyleAlignment(with: qr) {
                        // 人物画风严重偏离用户本地日系收藏流形（如欧美油画写实鼻嘴比例 / 异类美漫风，bestCos < 0.19）时直接熔断，无脸纯风景不受影响
                        if isAnimeCand && qr.detectedFaceCount >= 1 && manifoldSim < 0.36 {
                            hardRejectedKeys.insert(k)
                            continue
                        }
                        if manifoldSim < 0.43 && isAnimeCand {
                            delta -= 16.0
                        } else {
                            delta += manifoldSim * 24.0
                        }
                    }
                }

                if seedForVisualRerank != nil {
                    switch focusMode {
                    case .comprehensive:
                        delta += bundle.visionEval.seedVisualSimilarity * 12.0 + bundle.visionEval.colorMoodSimilarity * 9.0
                    case .colorAndMood:
                        delta += bundle.visionEval.colorMoodSimilarity * 26.0 + bundle.visionEval.seedVisualSimilarity * 14.0
                    case .sameArtist:
                        delta += bundle.visionEval.seedVisualSimilarity * 10.0 + bundle.visionEval.colorMoodSimilarity * 8.0
                    }
                }
                if abs(delta) > 0.05 {
                    scoreDeltaByKey[k] = delta
                }
            }

            let survivingChunk = inspectSlice
                .filter { !hardRejectedKeys.contains($0.uniqueKey) }
                .map { item -> RecommendationCandidate in
                    var copy = item
                    if let d = scoreDeltaByKey[copy.uniqueKey] {
                        copy.score = max(1.0, min(175.0, copy.score + d))
                    }
                    return copy
                }
                .sorted { $0.score > $1.score }

            for cand in survivingChunk {
                let candExempt = effectiveExemptKeys(for: cand)
                let candTagKeys = Self.extractQuotaTagKeys(for: cand).subtracting(candExempt)

                if let anchor = chunkAnchors[cand.uniqueKey] {
                    if let extSig = seedLocalSignature,
                       let seedRatio = seedForVisualRerank?.aspectRatioValue,
                       DuplicateDetectionService.isVisuallyDuplicateImage(
                           anchor.signature, aspectRatioA: anchor.aspectRatio,
                           extSig, aspectRatioB: seedRatio
                       ) {
                        continue
                    }

                    let matchesOwnedLocal = libraryAnchors.contains { lib in
                        DuplicateDetectionService.isVisuallyDuplicateImage(
                            anchor.signature, aspectRatioA: anchor.aspectRatio,
                            lib.signature, aspectRatioB: lib.aspectRatio
                        )
                    }
                    if matchesOwnedLocal { continue }

                    let matchesExposedHistory = exposedAnchors.contains { hist in
                        DuplicateDetectionService.isVisuallyDuplicateImage(
                            anchor.signature, aspectRatioA: anchor.aspectRatio,
                            hist.signature, aspectRatioB: hist.aspectRatio
                        )
                    }
                    if matchesExposedHistory { continue }

                    if let dupIdx = acceptedAnchors.firstIndex(where: { existing in
                        guard let existing else { return false }
                        return DuplicateDetectionService.isVisuallyDuplicateImage(
                            anchor.signature, aspectRatioA: anchor.aspectRatio,
                            existing.signature, aspectRatioB: existing.aspectRatio
                        )
                    }) {
                        let oldCand = accepted[dupIdx]
                        let oldPixels = oldCand.pixelWidth * oldCand.pixelHeight
                        let newPixels = cand.pixelWidth * cand.pixelHeight
                        let oldExempt = effectiveExemptKeys(for: oldCand)
                        let oldTagKeys = Self.extractQuotaTagKeys(for: oldCand).subtracting(oldExempt)
                        if newPixels > oldPixels,
                           !wouldExceedTagQuota(candTagKeys, exempt: candExempt, subtracting: oldTagKeys),
                           !wouldExceedArtistQuota(cand, replacing: oldCand) {
                            for tk in oldTagKeys {
                                acceptedTagCounts[tk] = max(0, (acceptedTagCounts[tk] ?? 1) - 1)
                            }
                            if let oldAk = oldCand.normalizedArtistKey {
                                acceptedArtistCounts[oldAk] = max(0, (acceptedArtistCounts[oldAk] ?? 1) - 1)
                            }
                            finalAnchorsMap.removeValue(forKey: oldCand.uniqueKey)
                            for tk in candTagKeys {
                                acceptedTagCounts[tk, default: 0] += 1
                            }
                            if let newAk = cand.normalizedArtistKey {
                                acceptedArtistCounts[newAk, default: 0] += 1
                            }
                            accepted[dupIdx] = cand
                            acceptedAnchors[dupIdx] = anchor
                            finalAnchorsMap[cand.uniqueKey] = anchor
                        }
                        continue
                    }

                    if accepted.count < targetPageSize {
                        if wouldExceedTagQuota(candTagKeys, exempt: candExempt) || wouldExceedArtistQuota(cand) {
                            deferredQualifiedForNextPages.append(cand)
                        } else {
                            // 陌生画师 Pixiv 协同候选真实高收藏抽检护栏（排除无收藏背书的低赞新手同人，认证名家/喜爱画师豁免）
                            var finalizedCand = cand
                            if prewarmThumbnails,
                               finalizedCand.platform == .pixiv,
                               finalizedCand.rawFavoritesCount == nil,
                               context.auth.pixivCookieHeader != nil {
                                let isTrusted: Bool = {
                                    if finalizedCand.reason.kind == .favoriteArtist { return true }
                                    if let ak = finalizedCand.normalizedArtistKey?.lowercased(), context.trustedArtistKeys.contains(ak) { return true }
                                    if let aid = finalizedCand.authorId?.lowercased(), context.trustedArtistKeys.contains(aid) { return true }
                                    if let aname = finalizedCand.authorName?.lowercased() {
                                        if context.trustedArtistKeys.contains(aname) ||
                                           context.trustedArtistKeys.contains(aname.replacingOccurrences(of: " ", with: "_")) {
                                            return true
                                        }
                                    }
                                    return false
                                }()
                                if !isTrusted,
                                   let metrics = await fetchPixivArtworkMetricsIfNeeded(illustId: finalizedCand.artworkId, auth: context.auth) {
                                    let bCount = metrics.bookmarks
                                    let vCount = metrics.views
                                    let favRate = vCount > 0 ? (Double(bCount) / Double(vCount)) : 0.0
                                    let passesStrangerBookmarkFloor = (bCount >= 1200) || (bCount >= 850 && favRate >= 0.05)
                                    if !passesStrangerBookmarkFloor {
                                        continue
                                    }
                                    finalizedCand.rawFavoritesCount = bCount
                                    if vCount > 0 { finalizedCand.rawViewsCount = vCount }
                                    finalizedCand.popularityBadgeLabel = "★ \(RecommendationCandidate.formatCompactMetric(bCount)) 收藏"
                                }
                            }

                            accepted.append(finalizedCand)
                            acceptedAnchors.append(anchor)
                            finalAnchorsMap[finalizedCand.uniqueKey] = anchor
                            alreadyShownIdentityKeys.formUnion(finalizedCand.allDeduplicationIdentityKeys)
                            for tk in candTagKeys {
                                acceptedTagCounts[tk, default: 0] += 1
                            }
                            if let ak = finalizedCand.normalizedArtistKey {
                                acceptedArtistCounts[ak, default: 0] += 1
                            }
                        }
                    } else {
                        deferredQualifiedForNextPages.append(cand)
                    }
                } else if !prewarmThumbnails {
                    // 仅离线单元测试（prewarmThumbnails == false）保留无图像解码直通路径
                    if accepted.count < targetPageSize {
                        if wouldExceedTagQuota(candTagKeys, exempt: candExempt) || wouldExceedArtistQuota(cand) {
                            deferredQualifiedForNextPages.append(cand)
                        } else {
                            accepted.append(cand)
                            acceptedAnchors.append(nil)
                            alreadyShownIdentityKeys.formUnion(cand.allDeduplicationIdentityKeys)
                            for tk in candTagKeys {
                                acceptedTagCounts[tk, default: 0] += 1
                            }
                            if let ak = cand.normalizedArtistKey {
                                acceptedArtistCounts[ak, default: 0] += 1
                            }
                        }
                    } else {
                        deferredQualifiedForNextPages.append(cand)
                    }
                }
            }
        }

        let untouchedTail = poolCursor < unverifiedPool.count
            ? Array(unverifiedPool[poolCursor...])
            : []
        let nextRemainingPool = (deferredQualifiedForNextPages + untouchedTail).filter { cand in
            cand.allDeduplicationIdentityKeys.isDisjoint(with: alreadyShownIdentityKeys)
        }

        return FinalizedRecommendationBatch(
            candidates: accepted,
            visualAnchorsByKey: finalAnchorsMap,
            remainingUnverifiedPool: nextRemainingPool,
            auditContext: context
        )
    }

    // MARK: - 同源 URL 与 MD5 规范化提取纯函数

    public static func extract32HexMD5(from rawText: String) -> String? {
        let pattern = #"(?:^|[^0-9a-fA-F])([0-9a-fA-F]{32})(?:[^0-9a-fA-F]|$)"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: rawText, range: NSRange(rawText.startIndex..., in: rawText)),
              let range = Range(match.range(at: 1), in: rawText) else {
            return nil
        }
        return String(rawText[range]).lowercased()
    }

    public static func normalizeCanonicalSourceKey(_ rawSource: String) -> String? {
        let trimmed = rawSource.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if let pxId = PlatformMetadataFetcher.extractPixivIdFromSourceURL(trimmed) {
            return "pixiv:\(pxId)"
        }
        // X / Twitter 推文 ID 归一
        if (trimmed.contains("twitter.com") || trimmed.contains("x.com")),
           let regex = try? NSRegularExpression(pattern: #"status/(\d{8,24})"#, options: .caseInsensitive),
           let m = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
           let r = Range(m.range(at: 1), in: trimmed) {
            return "twitter_status:\(trimmed[r])"
        }
        // Nico Seiga 静画 ID 归一
        if trimmed.contains("nicovideo.jp"),
           let regex = try? NSRegularExpression(pattern: #"(im\d{5,14})"#, options: .caseInsensitive),
           let m = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
           let r = Range(m.range(at: 1), in: trimmed) {
            return "seiga:\(trimmed[r].lowercased())"
        }
        if var comps = URLComponents(string: trimmed),
           let host = comps.host?.lowercased() {
            comps.scheme = "https"
            comps.query = nil
            comps.fragment = nil
            let cleanPath = comps.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
            if !cleanPath.isEmpty {
                return "\(host)/\(cleanPath)"
            }
        }
        return nil
    }
}

// MARK: - 辅助扩展

private extension String {
    var nonEmpty: String? {
        isEmpty ? nil : self
    }
}

private extension AnimeTagKnowledgeBase {
    static func CompressedCopyrightTranslationIfExact(_ normalizedKey: String) -> String? {
        AnimeTagCompressedLexicon.copyrights[normalizedKey]
    }

    static func CompressedCharacterTranslationIfExact(_ normalizedKey: String) -> String? {
        AnimeTagCompressedLexicon.characters[normalizedKey]
    }
}
