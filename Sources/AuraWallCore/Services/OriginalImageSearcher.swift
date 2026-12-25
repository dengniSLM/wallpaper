import Foundation
import AppKit
import ImageIO

// MARK: - 本地图片真实画质摘要与下载前多维画质对比模型

public struct LocalImageQualitySummary: Equatable, Sendable {
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let fileSizeBytes: Int64
    public let encoding: ImageEncodingQuality

    public init(
        pixelWidth: Int,
        pixelHeight: Int,
        fileSizeBytes: Int64,
        encoding: ImageEncodingQuality
    ) {
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.fileSizeBytes = fileSizeBytes
        self.encoding = encoding
    }

    public static func from(wallpaper: WallpaperItem) -> LocalImageQualitySummary {
        let detected = StorageService.inspectLocalImageEncoding(at: wallpaper.fileURL)
        return LocalImageQualitySummary(
            pixelWidth: wallpaper.pixelWidth,
            pixelHeight: wallpaper.pixelHeight,
            fileSizeBytes: wallpaper.fileSizeBytes,
            encoding: detected
        )
    }

    public var totalPixels: Int {
        max(1, pixelWidth * pixelHeight)
    }

    /// 每像素比特密度 (Bits Per Pixel)，用于辅助识别同尺寸有损图像是否经历过社交平台重度二次有损压缩
    public var bitsPerPixel: Double {
        guard fileSizeBytes > 0 else { return 0 }
        return Double(fileSizeBytes * 8) / Double(totalPixels)
    }
}

public struct MatchQualityAssessment: Equatable, Sendable {
    public enum Recommendation: Equatable, Sendable {
        /// 来源图画质显著高于本地（分辨率更高 / 未裁切完整画幅 / 原站无损编码取代本地有损压缩 / 首发高保真母版取代二次高损糊图）
        case upgradeRecommended
        /// 来源图画质不如本地或与本地已达同等最高画质 -> 明确提示无需下载
        case skipDownload
        /// 远端无直链或暂未公开规格信息 -> 中性可选
        case neutralOptional
    }

    public let recommendation: Recommendation
    public let badgeText: String
    public let reasonDetail: String

    public init(recommendation: Recommendation, badgeText: String, reasonDetail: String) {
        self.recommendation = recommendation
        self.badgeText = badgeText
        self.reasonDetail = reasonDetail
    }
}

// MARK: - 全网逆向「搜原图」匹配结果模型

public struct OriginalSearchMatch: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let engineBadge: String          // 例如 "Pixiv 原始出处" / "Danbooru 无损源" / "Yande.re 高清源" / "Trace.moe 动漫溯源"
    public let similarityPercent: Int       // 相似度百分比 (0...100)
    public let title: String                // 作品原始标题
    public let authorName: String?          // 画师 / 作者
    public let platform: WallpaperSourcePlatform
    public let artworkId: String?
    public let sourcePageUrl: String        // 原始出处网页
    public let hdImageUrl: String?          // 可直接一键下载的无损高清原图直链
    public let previewImageUrl: String?     // 卡片可视化预览缩略图地址
    public let fallbackPreviewUrl: String?  // 备选免防盗链预览缩略图地址（如 IQDB / SauceNAO 缓存缩略图）
    public let referer: String?             // 防盗链 Referer
    public let pixelWidth: Int?
    public let pixelHeight: Int?
    public let fileSizeBytes: Int64?
    public let remoteEncoding: ImageEncodingQuality
    public let tags: [String]               // 原站标签

    public init(
        id: UUID = UUID(),
        engineBadge: String,
        similarityPercent: Int,
        title: String,
        authorName: String? = nil,
        platform: WallpaperSourcePlatform,
        artworkId: String? = nil,
        sourcePageUrl: String,
        hdImageUrl: String? = nil,
        previewImageUrl: String? = nil,
        fallbackPreviewUrl: String? = nil,
        referer: String? = nil,
        pixelWidth: Int? = nil,
        pixelHeight: Int? = nil,
        fileSizeBytes: Int64? = nil,
        remoteEncoding: ImageEncodingQuality? = nil,
        tags: [String] = []
    ) {
        self.id = id
        self.engineBadge = engineBadge
        self.similarityPercent = similarityPercent
        self.title = title
        self.authorName = authorName
        self.platform = platform
        self.artworkId = artworkId
        self.sourcePageUrl = sourcePageUrl
        self.hdImageUrl = hdImageUrl
        self.previewImageUrl = previewImageUrl ?? fallbackPreviewUrl
        self.fallbackPreviewUrl = fallbackPreviewUrl
        self.referer = referer
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.fileSizeBytes = fileSizeBytes
        if let explicitEncoding = remoteEncoding, explicitEncoding != .unknown {
            self.remoteEncoding = explicitEncoding
        } else {
            let urlExt = hdImageUrl.flatMap { URL(string: $0)?.pathExtension }
            self.remoteEncoding = StorageService.detectImageEncodingQuality(from: Data(), fallbackExtension: urlExt)
        }
        self.tags = tags
    }

    public var formattedDimensions: String? {
        guard let w = pixelWidth, let h = pixelHeight, w > 0, h > 0 else {
            if remoteEncoding != .unknown {
                return remoteEncoding.badgeLabel
            }
            return nil
        }
        let fmtPart = remoteEncoding != .unknown ? " · \(remoteEncoding.badgeLabel)" : ""
        let sizePart = fileSizeBytes.map { " · " + ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? ""
        return "\(w)×\(h)\(fmtPart)\(sizePart)"
    }

    /// 判断找到的原图分辨率是否显著高于当前本地壁纸
    public func isHigherResolution(than localWidth: Int, localHeight: Int) -> Bool {
        guard let w = pixelWidth, let h = pixelHeight else { return false }
        return (w * h) > Int(Double(localWidth * localHeight) * 1.06)
    }

    /// 下载前多维画质对比评估（综合像素分辨率、未裁切完整度、无损 vs 有损编码格式及抗二次高损重压缩指标，绝非盲目比较文件体积大小）
    public func assessQuality(against local: LocalImageQualitySummary) -> MatchQualityAssessment {
        guard let hd = hdImageUrl, !hd.isEmpty else {
            return MatchQualityAssessment(
                recommendation: .neutralOptional,
                badgeText: "网页溯源匹配",
                reasonDetail: "该条目仅提供出处页面链接，可一键采纳原站标题标签或打开网页查看"
            )
        }

        let lw = max(1, local.pixelWidth)
        let lh = max(1, local.pixelHeight)

        guard let rw = pixelWidth, let rh = pixelHeight, rw > 0, rh > 0 else {
            if local.encoding.isLossy && remoteEncoding.isLossless {
                return MatchQualityAssessment(
                    recommendation: .upgradeRecommended,
                    badgeText: "✦ 原站\(remoteEncoding.badgeLabel)源 · 建议覆盖",
                    reasonDetail: "来源为\(remoteEncoding.badgeLabel)母版（本地为\(local.encoding.badgeLabel)），可消除有损压缩损耗"
                )
            }
            return MatchQualityAssessment(
                recommendation: .neutralOptional,
                badgeText: "可下载原图直链",
                reasonDetail: "远端未公开精确像素尺寸，可按需下载覆盖本地图片"
            )
        }

        let localPixels = Double(lw * lh)
        let remotePixels = Double(rw * rh)
        let pixelRatio = remotePixels / localPixels
        let widthRatio = Double(rw) / Double(lw)
        let heightRatio = Double(rh) / Double(lh)
        let fmtSuffix = remoteEncoding != .unknown ? " \(remoteEncoding.badgeLabel)" : ""

        // 1. 来源分辨率显著低于本地（如图站仅收录了缩略采样版，或本地已是更高清版本）-> 无需下载
        if pixelRatio < 0.94 || (widthRatio < 0.94 && heightRatio <= 1.02) || (heightRatio < 0.94 && widthRatio <= 1.02) {
            return MatchQualityAssessment(
                recommendation: .skipDownload,
                badgeText: "画质不如本地 · 无需下载",
                reasonDetail: "该源分辨率 (\(rw)×\(rh)) 低于当前本地图片 (\(lw)×\(lh))，无需下载替换"
            )
        }

        // 2. 来源分辨率全面更高，或属于未被二次裁切的完整原画 -> 强烈建议下载覆盖
        if pixelRatio >= 1.06 && widthRatio >= 0.96 && heightRatio >= 0.96 {
            let isUncropped = (widthRatio >= 1.06 && heightRatio < 1.04) || (heightRatio >= 1.06 && widthRatio < 1.04)
            if isUncropped {
                return MatchQualityAssessment(
                    recommendation: .upgradeRecommended,
                    badgeText: "✦ 未裁切原画 · 建议覆盖",
                    reasonDetail: "来源保留了更完整的未裁切画幅 (\(rw)×\(rh)\(fmtSuffix) vs 本地 \(lw)×\(lh))"
                )
            }
            let multText = String(format: "%.1f×", pixelRatio)
            return MatchQualityAssessment(
                recommendation: .upgradeRecommended,
                badgeText: "✦ 画质更高 · 建议覆盖",
                reasonDetail: "像素清晰度提升 \(multText)（来源 \(rw)×\(rh)\(fmtSuffix) > 本地 \(lw)×\(lh)）"
            )
        }

        if pixelRatio >= 1.18 {
            return MatchQualityAssessment(
                recommendation: .upgradeRecommended,
                badgeText: "✦ 画质更高 · 建议覆盖",
                reasonDetail: "来源总像素清晰度显著高于本地（\(rw)×\(rh)\(fmtSuffix) vs 本地 \(lw)×\(lh)）"
            )
        }

        // 3. 分辨率处于同一量级（0.94x ~ 1.06x），比拼无损编码世代与二次重压缩损耗（而非盲比文件 MB 大小）
        // 3a. 本地为有损压缩（如 JPG），来源为原站真无损编码（如 PNG / 无损 WebP）-> 画质升级！
        if local.encoding.isLossy && remoteEncoding.isLossless {
            return MatchQualityAssessment(
                recommendation: .upgradeRecommended,
                badgeText: "✦ 无损原画 · 建议覆盖",
                reasonDetail: "同分辨率下来源为\(remoteEncoding.badgeLabel)，可消除本地\(local.encoding.badgeLabel)的块效应与色度抽样噪点"
            )
        }

        // 3b. 本地已经是真无损编码（如 PNG），而该镜像源是有损压缩版（如 JPG）-> 本地画质更优，无需下载！
        if local.encoding.isLossless && remoteEncoding.isLossy {
            return MatchQualityAssessment(
                recommendation: .skipDownload,
                badgeText: "本地画质更优 · 无需下载",
                reasonDetail: "本地已是\(local.encoding.badgeLabel) (\(lw)×\(lh))，该源为\(remoteEncoding.badgeLabel)，无需降级下载"
            )
        }

        // 3c. 双方同尺寸且均为真无损编码（如双方都是 3840×2160 无损 PNG，像素 100% 无损等价，无视压缩率导致的体积微差）-> 无需下载！
        if local.encoding.isLossless && remoteEncoding.isLossless {
            return MatchQualityAssessment(
                recommendation: .skipDownload,
                badgeText: "✓ 已是最高画质 · 无需下载",
                reasonDetail: "本地已是同等尺寸的\(local.encoding.badgeLabel)原图，画质已达最优，仅同步标签即可"
            )
        }

        // 3d. 双方同尺寸且均为有损编码（如均为 JPG）：仅当本地存在明显二次重度高损压缩（低 BPP 糊图）且原站保留高码率细节时才提示升级
        if local.encoding.isLossy, let remoteBytes = fileSizeBytes, remoteBytes > 0 {
            let localBPP = local.bitsPerPixel
            let remoteBPP = Double(remoteBytes * 8) / remotePixels
            if localBPP > 0 && localBPP < 0.95 && remoteBPP >= max(0.90, localBPP * 1.45) {
                return MatchQualityAssessment(
                    recommendation: .upgradeRecommended,
                    badgeText: "✦ 高保真母版 · 建议覆盖",
                    reasonDetail: "同尺寸下本地图片疑似经历过社交/网页二次高损压缩，原站母版保留了更丰富的高频纹理细节"
                )
            }
        }

        return MatchQualityAssessment(
            recommendation: .skipDownload,
            badgeText: "✓ 画质已持平 · 无需下载",
            reasonDetail: "来源分辨率与编码品质 (\(rw)×\(rh)\(fmtSuffix)) 与本地图片相当，无需重复下载"
        )
    }
}

/// 五大全球外部视觉搜索引擎（支持自动上传搜图特征并在浏览器一键直达结果页，无需手动选文件）
public enum ExternalVisualSearchEngine: String, CaseIterable, Identifiable, Sendable {
    case yandexMaxRes = "Yandex 搜全网最大尺寸"
    case googleLens = "Google Lens 找原始出处"
    case sauceNAOWeb = "SauceNAO 网页搜源"
    case bingVisual = "Bing 视觉搜高清大图"
    case tinEye = "TinEye 查最早发布源"

    public var id: String { rawValue }

    public var iconName: String {
        switch self {
        case .yandexMaxRes: return "arrow.up.left.and.arrow.down.right.circle.fill"
        case .googleLens: return "camera.viewfinder"
        case .sauceNAOWeb: return "sparkle.magnifyingglass"
        case .bingVisual: return "globe"
        case .tinEye: return "clock.arrow.circlepath"
        }
    }

    public var subtitle: String {
        switch self {
        case .yandexMaxRes: return "寻找 4K/8K 无水印最高分辨率版本极强"
        case .googleLens: return "摄影、自然风景、设计作品与网页溯源首选"
        case .sauceNAOWeb: return "亿级 Pixiv / Twitter / ArtStation 插画数据库"
        case .bingVisual: return "综合壁纸站与高清多尺寸聚合检索"
        case .tinEye: return "精确追溯该图在互联网最早出现的原始页面"
        }
    }
}

// MARK: - 全网多引擎逆向搜原图核心服务

public actor OriginalImageSearcher {
    public static let shared = OriginalImageSearcher()

    /// SauceNAO 官方免费注册/登录并获取 api_key 的直达页面
    public static let sauceNAOApiKeyObtainURL = URL(string: "https://saucenao.com/user.php?page=search-api")!

    private static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 14_5) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Safari/605.1.15"

    private init() {}

    /// 在 App 内并发执行多通道原图搜索（IQDB 八大图站聚合 -> Danbooru/Yande.re/Konachan -> Pixiv 四级穿透 + 可选 SauceNAO API + Trace.moe 番剧识别）
    public func searchOriginalSources(
        for localFileURL: URL,
        sauceNAOApiKey: String? = nil,
        pixivCookie: String? = nil,
        auth: SiteAuthBundle? = nil
    ) async throws -> [OriginalSearchMatch] {
        guard let queryJPEG = Self.makeSearchThumbnailJPEG(at: localFileURL, maxPixel: 400, quality: 0.85) else {
            throw NSError(domain: "OriginalImageSearcher", code: -1, userInfo: [
                NSLocalizedDescriptionKey: "无法读取本地图片生成搜索指纹"
            ])
        }

        let resolvedAuth = auth ?? SiteAuthBundle(
            pixivRaw: pixivCookie ?? "",
            sauceNAORaw: sauceNAOApiKey ?? ""
        )

        async let iqdbTask = searchViaIQDBAndDeepResolve(jpegData: queryJPEG, auth: resolvedAuth)
        async let sauceTask = searchViaSauceNAOAPI(jpegData: queryJPEG, auth: resolvedAuth)
        async let traceTask = searchViaTraceMoe(jpegData: queryJPEG)

        let iqdbResults = (try? await iqdbTask) ?? []
        let sauceResults = (try? await sauceTask) ?? []
        let traceResults = (try? await traceTask) ?? []

        // 合并去重并按「有直链高清原图优先 + 相似度与分辨率从高到低」排序
        var merged: [OriginalSearchMatch] = []
        var seenURLs = Set<String>()

        for item in (sauceResults + iqdbResults + traceResults) {
            let dedupKey = (item.hdImageUrl ?? item.sourcePageUrl).lowercased()
            if !seenURLs.contains(dedupKey) {
                seenURLs.insert(dedupKey)
                merged.append(item)
            }
        }

        merged.sort { lhs, rhs in
            // 优先将穿透找到的 Pixiv 原始画师出处排在第一位
            let lhsPixiv = (lhs.platform == .pixiv && lhs.hdImageUrl != nil) ? 1 : 0
            let rhsPixiv = (rhs.platform == .pixiv && rhs.hdImageUrl != nil) ? 1 : 0
            if lhsPixiv != rhsPixiv { return lhsPixiv > rhsPixiv }

            if lhs.similarityPercent != rhs.similarityPercent {
                return lhs.similarityPercent > rhs.similarityPercent
            }
            let lhsPixels = (lhs.pixelWidth ?? 0) * (lhs.pixelHeight ?? 0)
            let rhsPixels = (rhs.pixelWidth ?? 0) * (rhs.pixelHeight ?? 0)
            if lhsPixels != rhsPixels {
                return lhsPixels > rhsPixels
            }
            if lhs.remoteEncoding.isLossless != rhs.remoteEncoding.isLossless {
                return lhs.remoteEncoding.isLossless
            }
            return false
        }

        // 在返回结果前并发执行超轻量 32KB 文件头预检，无需下载整图即可精确补全远端真实无损编码、像素尺寸与字节密度
        let enriched = await enrichMatchesWithRemoteSpecs(merged, auth: resolvedAuth)
        return enriched
    }

    /// 并发对前 5 条含有原图直链的候选结果做 32KB 头部流式嗅探（不跑整图流量，3.2s 超时静默兜底）
    private func enrichMatchesWithRemoteSpecs(_ matches: [OriginalSearchMatch], auth: SiteAuthBundle) async -> [OriginalSearchMatch] {
        guard !matches.isEmpty else { return [] }
        var output = matches
        let probeIndices = matches.indices.filter { matches[$0].hdImageUrl != nil }.prefix(5)
        guard !probeIndices.isEmpty else { return output }

        await withTaskGroup(of: (Int, OriginalSearchMatch).self) { group in
            for idx in probeIndices {
                let item = matches[idx]
                group.addTask {
                    let probed = await Self.probeSingleMatchRemoteHeader(item, auth: auth)
                    return (idx, probed)
                }
            }
            for await (idx, updated) in group {
                output[idx] = updated
            }
        }
        return output
    }

    private static func probeSingleMatchRemoteHeader(_ match: OriginalSearchMatch, auth: SiteAuthBundle) async -> OriginalSearchMatch {
        guard let hdStr = match.hdImageUrl, let url = URL(string: hdStr) else {
            return match
        }
        // 若已知精确宽高、真实编码且已知文件字节数，则无需额外网络请求
        if match.pixelWidth != nil, match.pixelHeight != nil,
           match.fileSizeBytes != nil, match.remoteEncoding != .unknown {
            return match
        }

        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 3.2
        auth.applyScopedDownloadAuth(to: &req, targetURL: url)
        req.setValue("bytes=0-32767", forHTTPHeaderField: "Range")
        if let ref = match.referer, !ref.isEmpty {
            req.setValue(ref, forHTTPHeaderField: "Referer")
        } else if hdStr.contains("pximg.net") {
            req.setValue("https://www.pixiv.net/", forHTTPHeaderField: "Referer")
        }

        do {
            let (asyncBytes, resp) = try await URLSession.shared.bytes(for: req)
            guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                return match
            }

            var headerBuffer = Data()
            headerBuffer.reserveCapacity(32768)
            for try await byte in asyncBytes {
                headerBuffer.append(byte)
                if headerBuffer.count >= 32768 {
                    break
                }
            }

            var detectedTotalBytes = match.fileSizeBytes
            if detectedTotalBytes == nil {
                if let contentRange = http.value(forHTTPHeaderField: "Content-Range"),
                   let totalStr = contentRange.split(separator: "/").last,
                   let totalVal = Int64(totalStr.trimmingCharacters(in: .whitespaces)),
                   totalVal > 0 {
                    detectedTotalBytes = totalVal
                } else if http.statusCode == 200 && http.expectedContentLength > 0 {
                    detectedTotalBytes = http.expectedContentLength
                }
            }

            let detectedEncoding = StorageService.detectImageEncodingQuality(
                from: headerBuffer,
                fallbackExtension: url.pathExtension
            )

            var detectedW = match.pixelWidth
            var detectedH = match.pixelHeight
            if (detectedW == nil || detectedH == nil) && !headerBuffer.isEmpty {
                let incSrc = CGImageSourceCreateIncremental(nil)
                CGImageSourceUpdateData(incSrc, headerBuffer as CFData, false)
                if let props = CGImageSourceCopyPropertiesAtIndex(incSrc, 0, nil) as? [CFString: Any],
                   let w = props[kCGImagePropertyPixelWidth] as? Int,
                   let h = props[kCGImagePropertyPixelHeight] as? Int,
                   w > 0, h > 0 {
                    detectedW = w
                    detectedH = h
                }
            }

            return OriginalSearchMatch(
                id: match.id,
                engineBadge: match.engineBadge,
                similarityPercent: match.similarityPercent,
                title: match.title,
                authorName: match.authorName,
                platform: match.platform,
                artworkId: match.artworkId,
                sourcePageUrl: match.sourcePageUrl,
                hdImageUrl: match.hdImageUrl,
                previewImageUrl: match.previewImageUrl,
                fallbackPreviewUrl: match.fallbackPreviewUrl,
                referer: match.referer,
                pixelWidth: detectedW,
                pixelHeight: detectedH,
                fileSizeBytes: detectedTotalBytes,
                remoteEncoding: detectedEncoding != .unknown ? detectedEncoding : match.remoteEncoding,
                tags: match.tags
            )
        } catch {
            return match
        }
    }

    // MARK: - 浏览器五大视觉引擎一键免选文件直达（基于 Yandex 官方 CBIR 通道）

    public func buildExternalEngineSearchURL(
        engine: ExternalVisualSearchEngine,
        for localFileURL: URL
    ) async throws -> URL {
        guard let uploadJPEG = Self.makeSearchThumbnailJPEG(at: localFileURL, maxPixel: 1080, quality: 0.88) else {
            throw URLError(.cannotDecodeContentData)
        }

        let endpoint = URL(string: "https://yandex.com/images-apphost/image-download?cbird=111&images_avatars_size=preview&images_avatars_namespace=images-cbir")!
        var req = URLRequest(url: endpoint)
        req.httpMethod = "POST"
        req.timeoutInterval = 15.0
        req.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("image/jpeg", forHTTPHeaderField: "Content-Type")
        req.httpBody = uploadJPEG

        let (data, _) = try await URLSession.shared.data(for: req)

        struct YandexCBIRResp: Decodable {
            struct Sizes: Decodable {
                struct Node: Decodable { let path: String? }
                let orig: Node?
            }
            let cbir_id: String?
            let url: String?
            let sizes: Sizes?
        }

        let parsed = try JSONDecoder().decode(YandexCBIRResp.self, from: data)
        if engine == .yandexMaxRes, let cbirId = parsed.cbir_id,
           let directYandex = URL(string: "https://yandex.com/images/search?rpt=imageview&cbir_id=\(cbirId)") {
            return directYandex
        }

        guard let publicImgPath = parsed.sizes?.orig?.path ?? parsed.url,
              let encoded = publicImgPath.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)?.replacingOccurrences(of: "&", with: "%26") else {
            throw URLError(.badServerResponse)
        }

        let urlStr: String
        switch engine {
        case .yandexMaxRes:
            urlStr = "https://yandex.com/images/search?rpt=imageview&url=\(encoded)"
        case .googleLens:
            urlStr = "https://lens.google.com/uploadbyurl?url=\(encoded)"
        case .sauceNAOWeb:
            urlStr = "https://saucenao.com/search.php?url=\(encoded)"
        case .bingVisual:
            urlStr = "https://www.bing.com/images/search?view=detailv2&iss=sbi&q=imgurl:\(encoded)"
        case .tinEye:
            urlStr = "https://tineye.com/search?url=\(encoded)"
        }

        guard let finalURL = URL(string: urlStr) else {
            throw URLError(.badURL)
        }
        return finalURL
    }

    // MARK: - 通道 1：IQDB 多图站聚合 + Danbooru / Yande.re / Konachan / Pixiv 四级穿透

    private func searchViaIQDBAndDeepResolve(jpegData: Data, auth: SiteAuthBundle) async throws -> [OriginalSearchMatch] {
        let boundary = "----AuraWallIQDBBoundary\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))"
        var body = Data()
        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"file\"; filename=\"query.jpg\"\r\n".data(using: .utf8)!)
        body.append("Content-Type: image/jpeg\r\n\r\n".data(using: .utf8)!)
        body.append(jpegData)
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)

        var req = URLRequest(url: URL(string: "https://iqdb.org/")!)
        req.httpMethod = "POST"
        req.timeoutInterval = 18.0
        req.setValue(auth.effectiveUserAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        req.httpBody = body

        let (data, _) = try await URLSession.shared.data(for: req)
        guard let html = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .ascii) else {
            return []
        }

        let rawHits = Self.parseIQDBHTMLMatches(html)
        guard !rawHits.isEmpty else { return [] }

        var results: [OriginalSearchMatch] = []
        var resolvedPixivIds = Set<String>()

        for hit in rawHits.prefix(5) {
            // 1a. 深度解析 Danbooru 帖子无损原图与上游 Pixiv ID
            if hit.href.contains("danbooru.donmai.us/posts/"),
               let postId = Self.firstRegexCapture(#"posts/(\d+)"#, in: hit.href),
               let resolved = await resolveDanbooruPost(
                   postId: postId,
                   similarity: hit.similarity,
                   fallbackThumb: hit.thumbnailUrl,
                   auth: auth
               ) {
                if let pxMatch = resolved.upstreamPixiv, !resolvedPixivIds.contains(pxMatch.artworkId ?? "") {
                    resolvedPixivIds.insert(pxMatch.artworkId ?? "")
                    results.append(pxMatch)
                }
                results.append(resolved.booruMatch)
                continue
            }

            // 1b. 深度解析 Yande.re / Konachan 帖子无损原图与上游 Pixiv/Twitter 出处
            if (hit.href.contains("yande.re/post/show/") || hit.href.contains("konachan.com/post/show/") || hit.href.contains("konachan.net/post/show/")),
               let postId = Self.firstRegexCapture(#"/post/show/(\d+)"#, in: hit.href) {
                let host = hit.href.contains("yande.re") ? "yande.re" : "konachan.com"
                if let resolved = await resolveMoebooruPost(
                    host: host,
                    postId: postId,
                    similarity: hit.similarity,
                    fallbackThumb: hit.thumbnailUrl,
                    auth: auth
                ) {
                    if let pxMatch = resolved.upstreamPixiv, !resolvedPixivIds.contains(pxMatch.artworkId ?? "") {
                        resolvedPixivIds.insert(pxMatch.artworkId ?? "")
                        results.append(pxMatch)
                    }
                    results.append(resolved.booruMatch)
                    continue
                }
            }

            // 1c. 其他图站（Zerochan / e-shuushuu / Gelbooru / Anime-Pictures 等）保留原始匹配卡片供跳转或网页插件采集
            results.append(OriginalSearchMatch(
                engineBadge: "IQDB · \(hit.siteName)",
                similarityPercent: hit.similarity,
                title: "\(hit.siteName) 匹配原帖",
                platform: .web,
                sourcePageUrl: hit.href,
                previewImageUrl: hit.thumbnailUrl,
                fallbackPreviewUrl: hit.thumbnailUrl,
                pixelWidth: hit.width,
                pixelHeight: hit.height,
                tags: hit.altTags
            ))
        }

        return results
    }

    public struct IQDBRawHit: Sendable {
        public let href: String
        public let siteName: String
        public let similarity: Int
        public let width: Int?
        public let height: Int?
        public let thumbnailUrl: String?
        public let altTags: [String]
    }

    public static func parseIQDBHTMLMatches(_ html: String) -> [IQDBRawHit] {
        let tablePattern = #"<th>(?:Best match|Additional match|Possible match)</th>.*?</table>"#
        guard let tableRegex = try? NSRegularExpression(pattern: tablePattern, options: [.dotMatchesLineSeparators]) else {
            return []
        }

        let nsRange = NSRange(html.startIndex..., in: html)
        let matches = tableRegex.matches(in: html, range: nsRange)
        var hits: [IQDBRawHit] = []

        for m in matches {
            guard let r = Range(m.range, in: html) else { continue }
            let block = String(html[r])

            guard let simStr = firstRegexCapture(#"(\d+)%\s*similarity"#, in: block),
                  let sim = Int(simStr), sim >= 70 else { continue }

            guard var href = firstRegexCapture(#"<a\s+href=["']([^"']+)["']"#, in: block) else { continue }
            if href.hasPrefix("//") { href = "https:" + href }

            var width: Int? = nil
            var height: Int? = nil
            if let regex = try? NSRegularExpression(pattern: #"(\d+)\s*[×x]\s*(\d+)"#),
               let dm = regex.firstMatch(in: block, range: NSRange(block.startIndex..., in: block)),
               let wr = Range(dm.range(at: 1), in: block),
               let hr = Range(dm.range(at: 2), in: block) {
                width = Int(block[wr])
                height = Int(block[hr])
            }

            let host = URL(string: href)?.host?.replacingOccurrences(of: "www.", with: "") ?? "ImageBoard"
            var thumbUrl: String? = nil
            if var rawSrc = firstRegexCapture(#"<img[^>]+src=["']([^"']+)["']"#, in: block) {
                if rawSrc.hasPrefix("//") {
                    rawSrc = "https:" + rawSrc
                } else if rawSrc.hasPrefix("/") {
                    rawSrc = "https://iqdb.org" + rawSrc
                }
                thumbUrl = rawSrc
            }

            var altTags: [String] = []
            if let tagsPart = firstRegexCapture(#"Tags:\s*([^"']+)"#, in: block) {
                altTags = tagsPart.split(separator: " ").prefix(10).map { String($0).replacingOccurrences(of: "_", with: " ") }
            }

            hits.append(IQDBRawHit(
                href: href,
                siteName: host,
                similarity: sim,
                width: width,
                height: height,
                thumbnailUrl: thumbUrl,
                altTags: altTags
            ))
        }
        return hits
    }

    private func resolveDanbooruPost(
        postId: String,
        similarity: Int,
        fallbackThumb: String?,
        auth: SiteAuthBundle
    ) async -> (booruMatch: OriginalSearchMatch, upstreamPixiv: OriginalSearchMatch?)? {
        guard let url = URL(string: "https://danbooru.donmai.us/posts/\(postId).json") else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = 10.0
        auth.applyDanbooruHeaders(to: &req)

        guard let (data, _) = try? await URLSession.shared.data(for: req) else { return nil }

        struct DanbooruPost: Decodable {
            let id: Int
            let image_width: Int?
            let image_height: Int?
            let file_size: Int64?
            let file_ext: String?
            let file_url: String?
            let large_file_url: String?
            let preview_file_url: String?
            let pixiv_id: Int?
            let source: String?
            let tag_string_artist: String?
            let tag_string_character: String?
            let tag_string_copyright: String?
            let tag_string_general: String?
        }

        guard let post = try? JSONDecoder().decode(DanbooruPost.self, from: data) else { return nil }

        let artist = post.tag_string_artist?.replacingOccurrences(of: "_", with: " ")
        let charTag = post.tag_string_character?.split(separator: " ").first.map { String($0).replacingOccurrences(of: "_", with: " ") }
        let copyTag = post.tag_string_copyright?.split(separator: " ").first.map { String($0).replacingOccurrences(of: "_", with: " ") }

        var tags: [String] = []
        for rawGroup in [post.tag_string_copyright, post.tag_string_character, post.tag_string_general] {
            if let g = rawGroup {
                for tok in g.split(separator: " ").prefix(5) {
                    let clean = String(tok).replacingOccurrences(of: "_", with: " ")
                    if !clean.isEmpty && !tags.contains(clean) { tags.append(clean) }
                }
            }
        }

        let titleParts = [charTag, copyTag].compactMap { $0 }.filter { !$0.isEmpty }
        let booruTitle = titleParts.isEmpty ? "Danbooru #\(postId)" : titleParts.joined(separator: " · ").capitalized

        // 若存在上游 Pixiv ID，自动追查 Pixiv 原始画师命名、无损 img-original 直链与官方中文标签！
        let booruPreview = post.large_file_url ?? post.preview_file_url ?? fallbackThumb ?? post.file_url
        let booruFallback = post.preview_file_url ?? fallbackThumb
        var upstreamPixiv: OriginalSearchMatch? = nil
        let pxIdStr = post.pixiv_id.map(String.init) ?? post.source.flatMap { PlatformMetadataFetcher.extractPixivIdFromSourceURL($0) }
        if let pxId = pxIdStr,
           let pxMeta = try? await PlatformMetadataFetcher.shared.fetchPixivMetadata(illustId: pxId, auth: auth) {
            upstreamPixiv = OriginalSearchMatch(
                engineBadge: "✦ Pixiv 原始画师出处",
                similarityPercent: similarity,
                title: pxMeta.originalTitle ?? booruTitle,
                authorName: pxMeta.authorName ?? artist,
                platform: .pixiv,
                artworkId: pxId,
                sourcePageUrl: pxMeta.sourcePageUrl,
                hdImageUrl: pxMeta.originalImageUrl,
                previewImageUrl: pxMeta.previewImageUrl ?? booruPreview,
                fallbackPreviewUrl: booruFallback,
                referer: "https://www.pixiv.net/",
                pixelWidth: pxMeta.pixelWidth,
                pixelHeight: pxMeta.pixelHeight,
                tags: pxMeta.tags
            )
        }

        let booruEncoding = StorageService.detectImageEncodingQuality(
            from: Data(),
            fallbackExtension: post.file_ext ?? (post.file_url as NSString?)?.pathExtension
        )
        let booruMatch = OriginalSearchMatch(
            engineBadge: "Danbooru 无损高清源",
            similarityPercent: similarity,
            title: upstreamPixiv?.title ?? booruTitle,
            authorName: upstreamPixiv?.authorName ?? artist,
            platform: .web,
            artworkId: postId,
            sourcePageUrl: "https://danbooru.donmai.us/posts/\(postId)",
            hdImageUrl: post.file_url ?? post.large_file_url,
            previewImageUrl: booruPreview,
            fallbackPreviewUrl: booruFallback,
            referer: "https://danbooru.donmai.us/",
            pixelWidth: post.image_width,
            pixelHeight: post.image_height,
            fileSizeBytes: post.file_size,
            remoteEncoding: booruEncoding,
            tags: upstreamPixiv?.tags.isEmpty == false ? upstreamPixiv!.tags : tags
        )
        return (booruMatch, upstreamPixiv)
    }

    private func resolveMoebooruPost(
        host: String,
        postId: String,
        similarity: Int,
        fallbackThumb: String?,
        auth: SiteAuthBundle
    ) async -> (booruMatch: OriginalSearchMatch, upstreamPixiv: OriginalSearchMatch?)? {
        guard let url = URL(string: "https://\(host)/post.json?tags=id:\(postId)") else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = 10.0
        auth.applyMoebooruHeaders(to: &req, host: host)

        guard let (data, _) = try? await URLSession.shared.data(for: req) else { return nil }

        struct MoePost: Decodable {
            let id: Int
            let width: Int?
            let height: Int?
            let file_size: Int64?
            let file_ext: String?
            let file_url: String?
            let sample_url: String?
            let preview_url: String?
            let source: String?
            let author: String?
            let tags: String?
        }

        guard let post = (try? JSONDecoder().decode([MoePost].self, from: data))?.first else { return nil }
        let tags = (post.tags ?? "").split(separator: " ").prefix(12).map { String($0).replacingOccurrences(of: "_", with: " ") }
        let defaultTitle = tags.prefix(3).map(\.capitalized).joined(separator: " · ")

        let moePreview = post.sample_url ?? post.preview_url ?? fallbackThumb ?? post.file_url
        let moeFallback = post.preview_url ?? fallbackThumb

        var upstreamPixiv: OriginalSearchMatch? = nil
        if let src = post.source,
           let pxId = PlatformMetadataFetcher.extractPixivIdFromSourceURL(src),
           let pxMeta = try? await PlatformMetadataFetcher.shared.fetchPixivMetadata(illustId: pxId, auth: auth) {
            upstreamPixiv = OriginalSearchMatch(
                engineBadge: "✦ Pixiv 原始画师出处",
                similarityPercent: similarity,
                title: pxMeta.originalTitle ?? defaultTitle,
                authorName: pxMeta.authorName,
                platform: .pixiv,
                artworkId: pxId,
                sourcePageUrl: pxMeta.sourcePageUrl,
                hdImageUrl: pxMeta.originalImageUrl,
                previewImageUrl: pxMeta.previewImageUrl ?? moePreview,
                fallbackPreviewUrl: moeFallback,
                referer: "https://www.pixiv.net/",
                pixelWidth: pxMeta.pixelWidth,
                pixelHeight: pxMeta.pixelHeight,
                tags: pxMeta.tags
            )
        }

        let sourceLink = (post.source?.hasPrefix("http") == true) ? post.source! : "https://\(host)/post/show/\(postId)"
        let label = host.contains("yande") ? "Yande.re 无损原图库" : "Konachan 无损原图库"
        let moeEncoding = StorageService.detectImageEncodingQuality(
            from: Data(),
            fallbackExtension: post.file_ext ?? (post.file_url as NSString?)?.pathExtension
        )

        let booruMatch = OriginalSearchMatch(
            engineBadge: label,
            similarityPercent: similarity,
            title: upstreamPixiv?.title ?? (defaultTitle.isEmpty ? "\(host) #\(postId)" : defaultTitle),
            authorName: upstreamPixiv?.authorName ?? post.author,
            platform: .konachan,
            artworkId: postId,
            sourcePageUrl: sourceLink,
            hdImageUrl: post.file_url,
            previewImageUrl: moePreview,
            fallbackPreviewUrl: moeFallback,
            referer: "https://\(host)/",
            pixelWidth: post.width,
            pixelHeight: post.height,
            fileSizeBytes: post.file_size,
            remoteEncoding: moeEncoding,
            tags: upstreamPixiv?.tags.isEmpty == false ? upstreamPixiv!.tags : tags
        )
        return (booruMatch, upstreamPixiv)
    }

    // MARK: - 通道 2：SauceNAO 官方 JSON API（填入免费 API Key 后激活亿级 Pixiv 直搜）

    private func searchViaSauceNAOAPI(jpegData: Data, auth: SiteAuthBundle) async throws -> [OriginalSearchMatch] {
        guard let key = auth.effectiveSauceNAOApiKey?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else {
            return []
        }

        let boundary = "----AuraWallSauceBoundary\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))"
        var body = Data()
        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"file\"; filename=\"query.jpg\"\r\n".data(using: .utf8)!)
        body.append("Content-Type: image/jpeg\r\n\r\n".data(using: .utf8)!)
        body.append(jpegData)
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)

        let encodedKey = key.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? key
        guard let url = URL(string: "https://saucenao.com/search.php?output_type=2&numres=5&api_key=\(encodedKey)") else {
            return []
        }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 15.0
        req.setValue(auth.effectiveUserAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        req.httpBody = body

        let (data, _) = try await URLSession.shared.data(for: req)

        struct SauceResp: Decodable {
            struct ResultItem: Decodable {
                struct Header: Decodable {
                    let similarity: String?
                    let index_name: String?
                    let thumbnail: String?
                }
                struct DataNode: Decodable {
                    let title: String?
                    let pixiv_id: Int?
                    let danbooru_id: Int?
                    let yandere_id: Int?
                    let konachan_id: Int?
                    let member_name: String?
                    let creator: String?
                    let ext_urls: [String]?
                }
                let header: Header
                let data: DataNode
            }
            let results: [ResultItem]?
        }

        guard let parsed = try? JSONDecoder().decode(SauceResp.self, from: data),
              let list = parsed.results else { return [] }

        var matches: [OriginalSearchMatch] = []
        for item in list {
            let simDouble = Double(item.header.similarity ?? "0") ?? 0
            let sim = Int(round(simDouble))
            guard sim >= 68 else { continue }
            let sauceThumb = item.header.thumbnail

            if let pxId = item.data.pixiv_id {
                let pxIdStr = String(pxId)
                if let pxMeta = try? await PlatformMetadataFetcher.shared.fetchPixivMetadata(illustId: pxIdStr, auth: auth) {
                    matches.append(OriginalSearchMatch(
                        engineBadge: "SauceNAO · Pixiv 真原图",
                        similarityPercent: sim,
                        title: pxMeta.originalTitle ?? item.data.title ?? "Pixiv #\(pxIdStr)",
                        authorName: pxMeta.authorName ?? item.data.member_name,
                        platform: .pixiv,
                        artworkId: pxIdStr,
                        sourcePageUrl: pxMeta.sourcePageUrl,
                        hdImageUrl: pxMeta.originalImageUrl,
                        previewImageUrl: pxMeta.previewImageUrl ?? sauceThumb,
                        fallbackPreviewUrl: sauceThumb,
                        referer: "https://www.pixiv.net/",
                        pixelWidth: pxMeta.pixelWidth,
                        pixelHeight: pxMeta.pixelHeight,
                        tags: pxMeta.tags
                    ))
                    continue
                }
            }

            if let danId = item.data.danbooru_id,
               let resolved = await resolveDanbooruPost(postId: String(danId), similarity: sim, fallbackThumb: sauceThumb, auth: auth) {
                if let px = resolved.upstreamPixiv { matches.append(px) }
                matches.append(resolved.booruMatch)
                continue
            }

            if let yanId = item.data.yandere_id,
               let resolved = await resolveMoebooruPost(host: "yande.re", postId: String(yanId), similarity: sim, fallbackThumb: sauceThumb, auth: auth) {
                if let px = resolved.upstreamPixiv { matches.append(px) }
                matches.append(resolved.booruMatch)
                continue
            }

            if let firstUrl = item.data.ext_urls?.first {
                matches.append(OriginalSearchMatch(
                    engineBadge: "SauceNAO 溯源",
                    similarityPercent: sim,
                    title: item.data.title ?? "原始画作匹配",
                    authorName: item.data.member_name ?? item.data.creator,
                    platform: firstUrl.contains("pixiv") ? .pixiv : .web,
                    sourcePageUrl: firstUrl,
                    previewImageUrl: sauceThumb,
                    fallbackPreviewUrl: sauceThumb
                ))
            }
        }
        return matches
    }

    // MARK: - 通道 3：Trace.moe 动漫番剧截图溯源（免 API Key）

    private func searchViaTraceMoe(jpegData: Data) async throws -> [OriginalSearchMatch] {
        guard let url = URL(string: "https://api.trace.moe/search?anilistInfo") else { return [] }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 10.0
        req.setValue("AuraWall/1.0", forHTTPHeaderField: "User-Agent")
        req.setValue("image/jpeg", forHTTPHeaderField: "Content-Type")
        req.httpBody = jpegData

        let (data, _) = try await URLSession.shared.data(for: req)

        struct TraceResp: Decodable {
            struct Doc: Decodable {
                struct Anilist: Decodable {
                    struct TitleNode: Decodable {
                        let native: String?
                        let romaji: String?
                    }
                    let id: Int?
                    let title: TitleNode?
                    let synonyms: [String]?
                }
                let anilist: Anilist?
                let episode: Int?
                let from: Double?
                let similarity: Double?
                let image: String?
            }
            let result: [Doc]?
        }

        guard let parsed = try? JSONDecoder().decode(TraceResp.self, from: data),
              let best = parsed.result?.first,
              let simVal = best.similarity,
              simVal >= 0.89 else {
            return []
        }

        let simPct = Int(round(simVal * 100))
        let aniTitle = best.anilist?.title?.native ?? best.anilist?.title?.romaji ?? "动漫番剧画面"
        let epText = best.episode.map { "第 \($0) 话" } ?? "剧场版/OVA"
        let sec = Int(best.from ?? 0)
        let timeText = String(format: "%02d:%02d", sec / 60, sec % 60)
        let aniId = best.anilist?.id ?? 0
        let pageLink = aniId > 0 ? "https://anilist.co/anime/\(aniId)" : "https://trace.moe/"

        return [OriginalSearchMatch(
            engineBadge: "Trace.moe 动画番剧帧",
            similarityPercent: simPct,
            title: "\(aniTitle) (\(epText) \(timeText))",
            platform: .web,
            sourcePageUrl: pageLink,
            previewImageUrl: best.image,
            fallbackPreviewUrl: best.image,
            tags: [aniTitle, "动漫截图"]
        )]
    }

    // MARK: - 辅助：生成轻量 JPEG 搜索特征图

    private static func makeSearchThumbnailJPEG(at url: URL, maxPixel: Int, quality: CGFloat) -> Data? {
        let opts: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let src = CGImageSourceCreateWithURL(url as CFURL, opts as CFDictionary) else { return nil }
        let thumbOpts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, thumbOpts as CFDictionary) else { return nil }
        let rep = NSBitmapImageRep(cgImage: cg)
        return rep.representation(using: .jpeg, properties: [.compressionFactor: quality])
    }

    private static func firstRegexCapture(_ pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let m = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              m.numberOfRanges >= 2,
              let r = Range(m.range(at: 1), in: text) else {
            return nil
        }
        return String(text[r])
    }
}
