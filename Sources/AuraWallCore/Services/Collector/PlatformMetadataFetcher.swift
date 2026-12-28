import Foundation

// MARK: - 原站完整元数据拉取结果（原始命名、画师、中文/原站标签、原图直链）

public struct FetchedPlatformMetadata: Sendable {
    public let platform: WallpaperSourcePlatform
    public let artworkId: String
    public let originalTitle: String?
    public let authorName: String?
    public let authorId: String?
    public let tags: [String]
    public let sourcePageUrl: String
    public let originalImageUrl: String?
    public let previewImageUrl: String?
    public let pixelWidth: Int?
    public let pixelHeight: Int?
    /// 原站权威判定是否属于暴露性器官的严格 R-18 作品（nil 表示原站未给出明确结论，交由本地 AI 裁决）
    public let isStrictR18: Bool?

    public init(
        platform: WallpaperSourcePlatform,
        artworkId: String,
        originalTitle: String?,
        authorName: String?,
        authorId: String? = nil,
        tags: [String],
        sourcePageUrl: String,
        originalImageUrl: String?,
        previewImageUrl: String? = nil,
        pixelWidth: Int?,
        pixelHeight: Int?,
        isStrictR18: Bool? = nil
    ) {
        self.platform = platform
        self.artworkId = artworkId
        self.originalTitle = originalTitle
        self.authorName = authorName
        self.authorId = authorId
        self.tags = tags
        self.sourcePageUrl = sourcePageUrl
        self.originalImageUrl = originalImageUrl
        self.previewImageUrl = previewImageUrl
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.isStrictR18 = isStrictR18
    }
}

/// 画师 / 作者在原站的主页或作品集跳转目标
public struct AuthorWorksDestination: Equatable, Sendable {
    /// 目标站点友好名称（如 "Pixiv"、"Wallhaven"、"Danbooru"、"Yande.re"）
    public let siteDisplayName: String
    /// 作者在原站的主页或作品集直达 URL
    public let url: URL
    /// 是否为精确主页直达（false 表示当前缺少数字 UID 等唯一标识，暂以该站官方作者搜索页兜底）
    public let isExactProfile: Bool

    public init(siteDisplayName: String, url: URL, isExactProfile: Bool) {
        self.siteDisplayName = siteDisplayName
        self.url = url
        self.isExactProfile = isExactProfile
    }
}

// MARK: - 多平台（Pixiv / Wallhaven / Konachan / Yande.re）原始标题与标签自动拉取器

public actor PlatformMetadataFetcher {
    public static let shared = PlatformMetadataFetcher()

    private static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 14_5) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Safari/605.1.15"

    private init() {}

    /// 根据平台与作品 ID 拉取原始命名、作者及原站标签
    public func fetchMetadata(
        platform: WallpaperSourcePlatform,
        artworkId: String,
        sourcePageUrl: String? = nil,
        pixivCookie: String? = nil,
        auth: SiteAuthBundle? = nil
    ) async throws -> FetchedPlatformMetadata {
        let resolvedAuth = auth ?? SiteAuthBundle(pixivRaw: pixivCookie ?? "")
        switch platform {
        case .pixiv:
            return try await fetchPixivMetadata(illustId: artworkId, cookie: pixivCookie, auth: resolvedAuth)
        case .wallhaven:
            return try await fetchWallhavenMetadata(wallhavenId: artworkId, auth: resolvedAuth)
        case .konachan:
            let host = (sourcePageUrl?.contains("yande.re") == true) ? "yande.re" : "konachan.com"
            return try await fetchMoebooruMetadata(host: host, postId: artworkId, pixivCookie: pixivCookie, auth: resolvedAuth)
        default:
            let lowerPage = (sourcePageUrl ?? "").lowercased()
            let cleanArt = artworkId.trimmingCharacters(in: .whitespacesAndNewlines)
            if cleanArt.lowercased().hasPrefix("md5:") || lowerPage.contains("donmai.us") {
                return try await fetchDanbooruMetadata(identifier: cleanArt, auth: resolvedAuth)
            }
            if lowerPage.contains("zerochan.net") && cleanArt.allSatisfy(\.isNumber) && !cleanArt.isEmpty {
                return try await fetchZerochanMetadata(postId: cleanArt)
            }
            throw URLError(.unsupportedURL)
        }
    }

    /// Danbooru 元数据与上游 Pixiv 源头穿透拉取（支持数字 Post ID 或 "md5:<32位hex>"）
    public func fetchDanbooruMetadata(
        identifier: String,
        auth: SiteAuthBundle = .empty
    ) async throws -> FetchedPlatformMetadata {
        let trimmed = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        struct DanbooruPost: Decodable {
            let id: Int
            let rating: String?
            let image_width: Int?
            let image_height: Int?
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

        let post: DanbooruPost
        if trimmed.lowercased().hasPrefix("md5:") {
            let md5 = String(trimmed.dropFirst(4)).lowercased()
            guard let listURL = URL(string: "https://danbooru.donmai.us/posts.json?tags=md5:\(md5)&limit=1") else {
                throw URLError(.badURL)
            }
            var req = URLRequest(url: listURL)
            req.timeoutInterval = 12.0
            auth.applyDanbooruHeaders(to: &req)
            let (data, _) = try await URLSession.shared.data(for: req)
            guard let found = try JSONDecoder().decode([DanbooruPost].self, from: data).first else {
                throw URLError(.resourceUnavailable)
            }
            post = found
        } else {
            guard let postURL = URL(string: "https://danbooru.donmai.us/posts/\(trimmed).json") else {
                throw URLError(.badURL)
            }
            var req = URLRequest(url: postURL)
            req.timeoutInterval = 12.0
            auth.applyDanbooruHeaders(to: &req)
            let (data, _) = try await URLSession.shared.data(for: req)
            post = try JSONDecoder().decode(DanbooruPost.self, from: data)
        }

        let postIdStr = String(post.id)
        let rawFirstArtist = post.tag_string_artist?.split(separator: " ").first.map(String.init)
        let artistName = post.tag_string_artist?.replacingOccurrences(of: "_", with: " ").trimmingCharacters(in: .whitespaces)
        var booruTags: [String] = []
        for group in [post.tag_string_copyright, post.tag_string_character, post.tag_string_general] {
            if let g = group {
                for tok in g.split(separator: " ").prefix(5) {
                    let clean = String(tok).replacingOccurrences(of: "_", with: " ")
                    if !clean.isEmpty && !booruTags.contains(clean) { booruTags.append(clean) }
                }
            }
        }

        let allGeneralTokens = (post.tag_string_general ?? "").split(separator: " ").map(String.init)
        let danbooruStrictR18: Bool? = {
            let r = (post.rating ?? "").lowercased()
            if r == "g" || r == "s" || r == "q" {
                // 全年龄与泳装/擦边 (Questionable) 明确不属于严格 R-18
                return ImageAnalyzer.containsStrictGenitalOrSexBooruTokens(allGeneralTokens) ? true : false
            }
            if r == "e" {
                return ImageAnalyzer.containsStrictGenitalOrSexBooruTokens(allGeneralTokens) ? true : nil
            }
            return ImageAnalyzer.containsStrictGenitalOrSexBooruTokens(allGeneralTokens) ? true : nil
        }()

        // 若记录了上游 Pixiv 作品 ID，优先追回 Pixiv 原始标题与官方中文标签
        let pxIdCandidate = post.pixiv_id.map(String.init) ?? post.source.flatMap { Self.extractPixivIdFromSourceURL($0) }
        if let pxId = pxIdCandidate,
           let pxMeta = try? await fetchPixivMetadata(illustId: pxId, auth: auth) {
            var mergedTags = pxMeta.tags
            for bt in booruTags where !mergedTags.contains(bt) && mergedTags.count < 16 {
                mergedTags.append(bt)
            }
            return FetchedPlatformMetadata(
                platform: .pixiv,
                artworkId: pxId,
                originalTitle: pxMeta.originalTitle,
                authorName: pxMeta.authorName ?? artistName?.nonEmpty,
                authorId: pxMeta.authorId,
                tags: mergedTags,
                sourcePageUrl: pxMeta.sourcePageUrl,
                originalImageUrl: post.file_url ?? pxMeta.originalImageUrl,
                previewImageUrl: post.large_file_url ?? pxMeta.previewImageUrl,
                pixelWidth: post.image_width ?? pxMeta.pixelWidth,
                pixelHeight: post.image_height ?? pxMeta.pixelHeight,
                isStrictR18: (pxMeta.isStrictR18 == true || danbooruStrictR18 == true) ? true : pxMeta.isStrictR18
            )
        }

        let charPart = post.tag_string_character?.split(separator: " ").first.map { String($0).replacingOccurrences(of: "_", with: " ") }
        let copyPart = post.tag_string_copyright?.split(separator: " ").first.map { String($0).replacingOccurrences(of: "_", with: " ") }
        let titleParts = [charPart, copyPart].compactMap { $0 }.filter { !$0.isEmpty }
        let readableTitle = titleParts.isEmpty ? "Danbooru #\(postIdStr)" : titleParts.joined(separator: " · ").capitalized

        return FetchedPlatformMetadata(
            platform: .web,
            artworkId: postIdStr,
            originalTitle: readableTitle,
            authorName: artistName?.nonEmpty,
            authorId: rawFirstArtist,
            tags: booruTags,
            sourcePageUrl: "https://danbooru.donmai.us/posts/\(postIdStr)",
            originalImageUrl: post.file_url ?? post.large_file_url,
            previewImageUrl: post.large_file_url ?? post.preview_file_url,
            pixelWidth: post.image_width,
            pixelHeight: post.image_height,
            isStrictR18: danbooruStrictR18
        )
    }

    /// Zerochan 公开 JSON 元数据拉取
    public func fetchZerochanMetadata(postId: String) async throws -> FetchedPlatformMetadata {
        let cleanId = postId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: "https://www.zerochan.net/\(cleanId)?json") else {
            throw URLError(.badURL)
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 12.0
        req.setValue(SiteCredentialService.apiClientUserAgent, forHTTPHeaderField: "User-Agent")

        struct ZerochanPost: Decodable {
            let id: Int
            let small: String?
            let large: String?
            let full: String?
            let width: Int?
            let height: Int?
            let primary: String?
            let tags: [String]?
        }
        let (data, _) = try await URLSession.shared.data(for: req)
        let post = try JSONDecoder().decode(ZerochanPost.self, from: data)
        let tags = Array((post.tags ?? []).prefix(12))
        let title = post.primary?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty ?? "Zerochan #\(cleanId)"

        return FetchedPlatformMetadata(
            platform: .web,
            artworkId: cleanId,
            originalTitle: title,
            authorName: nil,
            authorId: nil,
            tags: tags,
            sourcePageUrl: "https://www.zerochan.net/\(cleanId)",
            originalImageUrl: post.full,
            previewImageUrl: post.large ?? post.small,
            pixelWidth: post.width,
            pixelHeight: post.height
        )
    }

    // MARK: - 1. Pixiv 专项元数据拉取（带 ?lang=zh 官方中文标签翻译 + 原始作品命名 + 多 P 原图列表）

    public func fetchPixivMetadata(
        illustId: String,
        cookie: String? = nil,
        auth: SiteAuthBundle? = nil
    ) async throws -> FetchedPlatformMetadata {
        let cleanId = illustId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: "https://www.pixiv.net/ajax/illust/\(cleanId)?lang=zh") else {
            throw URLError(.badURL)
        }

        let resolvedAuth = auth ?? SiteAuthBundle(pixivRaw: cookie ?? "")
        var req = URLRequest(url: url)
        req.timeoutInterval = 12.0
        resolvedAuth.applyPixivHeaders(to: &req, referer: "https://www.pixiv.net/artworks/\(cleanId)")
        req.setValue("zh-CN,zh;q=0.9,ja;q=0.8,en;q=0.7", forHTTPHeaderField: "Accept-Language")
        req.setValue("application/json", forHTTPHeaderField: "Accept")

        let (data, resp) = try await URLSession.shared.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw NSError(domain: "PlatformMetadataFetcher", code: http.statusCode, userInfo: [
                NSLocalizedDescriptionKey: "Pixiv 接口返回 HTTP \(http.statusCode)（可能作品已删除或受限）"
            ])
        }

        struct FlexibleUserId: Decodable {
            let value: String
            init(from decoder: Decoder) throws {
                let container = try decoder.singleValueContainer()
                if let str = try? container.decode(String.self) {
                    self.value = str
                } else if let num = try? container.decode(Int64.self) {
                    self.value = String(num)
                } else {
                    self.value = ""
                }
            }
        }

        struct PixivResp: Decodable {
            struct Body: Decodable {
                struct Urls: Decodable {
                    let original: String?
                    let regular: String?
                    let small: String?
                    let thumb_mini: String?
                }
                struct TagsWrap: Decodable {
                    struct TagNode: Decodable {
                        let tag: String
                        let translation: [String: String]?
                    }
                    let tags: [TagNode]?
                }
                let illustTitle: String?
                let userId: FlexibleUserId?
                let userName: String?
                let width: Int?
                let height: Int?
                let xRestrict: Int?
                let urls: Urls?
                let tags: TagsWrap?
            }
            let error: Bool
            let body: Body?
        }

        let decoded = try JSONDecoder().decode(PixivResp.self, from: data)
        guard !decoded.error, let body = decoded.body else {
            throw NSError(domain: "PlatformMetadataFetcher", code: 404, userInfo: [
                NSLocalizedDescriptionKey: "未能读取该 Pixiv 作品信息"
            ])
        }

        // 提取高质量标签：优先采用官方中文翻译（?lang=zh 时存放在 translation["en"]），过滤纯收藏数统计后缀如 "10000users入り"
        var extractedTags: [String] = []
        var seenLower = Set<String>()
        var hasPixivR18Tag = false

        for node in (body.tags?.tags ?? []) {
            let rawTag = node.tag.trimmingCharacters(in: .whitespacesAndNewlines)
            let lowerRaw = rawTag.lowercased()
            if lowerRaw == "r-18" || lowerRaw == "r-18g" || lowerRaw == "r18" {
                hasPixivR18Tag = true
            }
            if rawTag.range(of: #"\d+users入り$"#, options: .regularExpression) != nil {
                continue
            }

            let translated = node.translation?["en"]?.trimmingCharacters(in: .whitespacesAndNewlines)
            let chosen = (translated?.isEmpty == false) ? translated! : rawTag
            guard !chosen.isEmpty else { continue }

            let key = chosen.lowercased()
            if !seenLower.contains(key) {
                seenLower.insert(key)
                extractedTags.append(chosen)
            }
            if extractedTags.count >= 14 { break }
        }

        let isPixivR18 = ((body.xRestrict ?? 0) >= 1) || hasPixivR18Tag
        let resolvedUserId = body.userId?.value.trimmingCharacters(in: .whitespacesAndNewlines)
        return FetchedPlatformMetadata(
            platform: .pixiv,
            artworkId: cleanId,
            originalTitle: body.illustTitle,
            authorName: body.userName,
            authorId: (resolvedUserId?.isEmpty == false) ? resolvedUserId : nil,
            tags: extractedTags,
            sourcePageUrl: "https://www.pixiv.net/artworks/\(cleanId)",
            originalImageUrl: body.urls?.original ?? body.urls?.regular,
            previewImageUrl: body.urls?.regular ?? body.urls?.small ?? body.urls?.thumb_mini ?? body.urls?.original,
            pixelWidth: body.width,
            pixelHeight: body.height,
            isStrictR18: isPixivR18
        )
    }

    /// 拉取 Pixiv 多 P 作品的所有高清原图直链列表（配合登录 Cookie 支持多图作品批量采集）
    public func fetchPixivOriginalPageURLs(
        illustId: String,
        maxPages: Int,
        auth: SiteAuthBundle
    ) async -> [String] {
        guard maxPages > 1 else { return [] }
        let cleanId = illustId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: "https://www.pixiv.net/ajax/illust/\(cleanId)/pages?lang=zh") else {
            return []
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 12.0
        auth.applyPixivHeaders(to: &req, referer: "https://www.pixiv.net/artworks/\(cleanId)")
        req.setValue("application/json", forHTTPHeaderField: "Accept")

        struct PagesResp: Decodable {
            struct PageNode: Decodable {
                struct Urls: Decodable {
                    let original: String?
                    let regular: String?
                }
                let urls: Urls?
            }
            let error: Bool
            let body: [PageNode]?
        }

        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let decoded = try? JSONDecoder().decode(PagesResp.self, from: data),
              !decoded.error,
              let pages = decoded.body else {
            return []
        }

        return pages
            .compactMap { $0.urls?.original ?? $0.urls?.regular }
            .prefix(maxPages)
            .map { $0 }
    }

    // MARK: - 2. Wallhaven 专项元数据与标签拉取（支持 API Key 与登录 Cookie 网页回退）

    public func fetchWallhavenMetadata(
        wallhavenId: String,
        auth: SiteAuthBundle = .empty
    ) async throws -> FetchedPlatformMetadata {
        let cleanId = wallhavenId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let url = URL(string: "https://wallhaven.cc/api/v1/w/\(cleanId)") else {
            throw URLError(.badURL)
        }

        var req = URLRequest(url: url)
        req.timeoutInterval = 12.0
        auth.applyWallhavenHeaders(to: &req)

        let (data, resp) = try await URLSession.shared.data(for: req)
        let statusCode = (resp as? HTTPURLResponse)?.statusCode ?? 200

        // 若该壁纸为受限分级（API 要求 API Key 返回 401），但用户配置了有效的浏览器登录 Cookie，自动回退抓取详情页 HTML 原图！
        if statusCode == 401,
           auth.effectiveWallhavenApiKey == nil,
           !auth.wallhavenParsed.normalizedCookieHeader.isEmpty {
            return try await fetchWallhavenWebPageFallback(wallhavenId: cleanId, auth: auth)
        }
        if statusCode == 401 {
            throw NSError(domain: "PlatformMetadataFetcher", code: 401, userInfo: [
                NSLocalizedDescriptionKey: "该 Wallhaven 壁纸属于受限分级 (HTTP 401)，请在「设置 -> 站点凭证」中配置 Wallhaven API Key 或登录 Cookie"
            ])
        }

        struct WHResp: Decodable {
            struct DataBody: Decodable {
                struct Uploader: Decodable { let username: String? }
                struct TagNode: Decodable { let name: String }
                struct Thumbs: Decodable {
                    let large: String?
                    let original: String?
                    let small: String?
                }
                let id: String
                let purity: String?
                let path: String?
                let url: String?
                let dimension_x: Int?
                let dimension_y: Int?
                let uploader: Uploader?
                let tags: [TagNode]?
                let thumbs: Thumbs?
            }
            let data: DataBody
        }

        let decoded = try JSONDecoder().decode(WHResp.self, from: data)
        let fullRawTags = (decoded.data.tags ?? []).map(\.name).filter { !$0.isEmpty }
        let tagList = fullRawTags.prefix(12).map { String($0) }
        let whStrictR18: Bool? = {
            let purity = (decoded.data.purity ?? "").lowercased()
            if purity == "sfw" || purity == "sketchy" {
                return ImageAnalyzer.containsStrictGenitalOrSexBooruTokens(fullRawTags) ? true : false
            }
            if purity == "nsfw" {
                return ImageAnalyzer.containsStrictGenitalOrSexBooruTokens(fullRawTags) ? true : nil
            }
            return ImageAnalyzer.containsStrictGenitalOrSexBooruTokens(fullRawTags) ? true : nil
        }()

        // Wallhaven 本身无独立作品标题，以前 3 个核心主题标签优雅生成可读命名
        let readableTitle: String?
        if !tagList.isEmpty {
            let top = tagList.prefix(3).map { $0.capitalized }.joined(separator: " · ")
            readableTitle = "\(top) (#\(cleanId))"
        } else {
            readableTitle = nil
        }

        let uploaderName = decoded.data.uploader?.username?.trimmingCharacters(in: .whitespacesAndNewlines)
        return FetchedPlatformMetadata(
            platform: .wallhaven,
            artworkId: cleanId,
            originalTitle: readableTitle,
            authorName: uploaderName,
            authorId: (uploaderName?.isEmpty == false) ? uploaderName : nil,
            tags: tagList,
            sourcePageUrl: decoded.data.url ?? "https://wallhaven.cc/w/\(cleanId)",
            originalImageUrl: decoded.data.path,
            previewImageUrl: decoded.data.thumbs?.large ?? decoded.data.thumbs?.original ?? decoded.data.thumbs?.small ?? decoded.data.path,
            pixelWidth: decoded.data.dimension_x,
            pixelHeight: decoded.data.dimension_y,
            isStrictR18: whStrictR18
        )
    }

    private func fetchWallhavenWebPageFallback(
        wallhavenId: String,
        auth: SiteAuthBundle
    ) async throws -> FetchedPlatformMetadata {
        let pageURLString = "https://wallhaven.cc/w/\(wallhavenId)"
        guard let pageURL = URL(string: pageURLString) else { throw URLError(.badURL) }

        var req = URLRequest(url: pageURL)
        req.timeoutInterval = 12.0
        auth.applyWallhavenHeaders(to: &req)

        let (data, _) = try await URLSession.shared.data(for: req)
        guard let html = String(data: data, encoding: .utf8) else {
            throw URLError(.cannotDecodeContentData)
        }

        let imgPattern = #"<img[^>]+id=["']wallpaper["'][^>]+src=["']([^"']+)["']"#
        guard let regex = try? NSRegularExpression(pattern: imgPattern, options: .caseInsensitive),
              let match = regex.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
              let range = Range(match.range(at: 1), in: html) else {
            throw NSError(domain: "PlatformMetadataFetcher", code: 403, userInfo: [
                NSLocalizedDescriptionKey: "未能通过当前 Cookie 读取该 Wallhaven 受限壁纸，请确认设置中的登录 Cookie 是否有效或改用 API Key"
            ])
        }
        var fullImg = String(html[range])
        if fullImg.hasPrefix("//") { fullImg = "https:" + fullImg }

        // 提取标签与上传者
        var extractedTags: [String] = []
        if let tagRegex = try? NSRegularExpression(pattern: #"class=["']tagname["'][^>]*>([^<]+)<"#, options: .caseInsensitive) {
            let matches = tagRegex.matches(in: html, range: NSRange(html.startIndex..., in: html))
            for m in matches.prefix(12) {
                if let r = Range(m.range(at: 1), in: html) {
                    let t = String(html[r]).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !t.isEmpty && !extractedTags.contains(t) {
                        extractedTags.append(t)
                    }
                }
            }
        }

        var extractedUploader: String? = nil
        if let userRegex = try? NSRegularExpression(pattern: #"class=["'][^"']*username[^"']*["'][^>]*>([^<]+)<"#, options: .caseInsensitive),
           let um = userRegex.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
           let ur = Range(um.range(at: 1), in: html) {
            let candidate = String(html[ur]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !candidate.isEmpty {
                extractedUploader = candidate
            }
        }

        let title: String? = extractedTags.isEmpty
            ? "Wallhaven_\(wallhavenId)"
            : "\(extractedTags.prefix(3).map(\.capitalized).joined(separator: " · ")) (#\(wallhavenId))"

        return FetchedPlatformMetadata(
            platform: .wallhaven,
            artworkId: wallhavenId,
            originalTitle: title,
            authorName: extractedUploader,
            authorId: extractedUploader,
            tags: extractedTags,
            sourcePageUrl: pageURLString,
            originalImageUrl: fullImg,
            previewImageUrl: fullImg,
            pixelWidth: nil,
            pixelHeight: nil
        )
    }

    // MARK: - 3. Konachan / Yande.re (Moebooru) 元数据与上游 Pixiv 源头穿透拉取

    public func fetchMoebooruMetadata(
        host: String,
        postId: String,
        pixivCookie: String? = nil,
        auth: SiteAuthBundle? = nil
    ) async throws -> FetchedPlatformMetadata {
        let cleanId = postId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: "https://\(host)/post.json?tags=id:\(cleanId)") else {
            throw URLError(.badURL)
        }

        let resolvedAuth = auth ?? SiteAuthBundle(pixivRaw: pixivCookie ?? "")
        var req = URLRequest(url: url)
        req.timeoutInterval = 12.0
        resolvedAuth.applyMoebooruHeaders(to: &req, host: host)

        let (data, _) = try await URLSession.shared.data(for: req)

        struct MoePost: Decodable {
            let id: Int
            let rating: String?
            let author: String?
            let source: String?
            let file_url: String?
            let sample_url: String?
            let preview_url: String?
            let width: Int?
            let height: Int?
            let tags: String?
        }

        let posts = try JSONDecoder().decode([MoePost].self, from: data)
        guard let post = posts.first else {
            throw URLError(.resourceUnavailable)
        }

        let rawMoeTokens = (post.tags ?? "").split(separator: " ").map(String.init)
        let moeStrictR18: Bool? = {
            let r = (post.rating ?? "").lowercased()
            if r == "s" || r == "q" {
                return ImageAnalyzer.containsStrictGenitalOrSexBooruTokens(rawMoeTokens) ? true : false
            }
            if r == "e" {
                return ImageAnalyzer.containsStrictGenitalOrSexBooruTokens(rawMoeTokens) ? true : nil
            }
            return ImageAnalyzer.containsStrictGenitalOrSexBooruTokens(rawMoeTokens) ? true : nil
        }()

        // 若该图站帖子的 source 记录了上游 Pixiv 作品 ID，尝试直接向上游追回 Pixiv 原始画师命名与中文标签！
        if let src = post.source,
           let pxId = Self.extractPixivIdFromSourceURL(src),
           let pxMeta = try? await fetchPixivMetadata(illustId: pxId, auth: resolvedAuth) {
            var combinedTags = pxMeta.tags
            let booruTags = (post.tags ?? "")
                .split(separator: " ")
                .prefix(8)
                .map { String($0).replacingOccurrences(of: "_", with: " ") }
            for bt in booruTags where !combinedTags.contains(bt) && combinedTags.count < 16 {
                combinedTags.append(bt)
            }
            return FetchedPlatformMetadata(
                platform: .konachan,
                artworkId: cleanId,
                originalTitle: pxMeta.originalTitle,
                authorName: pxMeta.authorName ?? post.author,
                authorId: pxMeta.authorId,
                tags: combinedTags,
                sourcePageUrl: pxMeta.sourcePageUrl,
                originalImageUrl: post.file_url ?? pxMeta.originalImageUrl,
                previewImageUrl: post.sample_url ?? post.preview_url ?? pxMeta.previewImageUrl ?? post.file_url,
                pixelWidth: post.width ?? pxMeta.pixelWidth,
                pixelHeight: post.height ?? pxMeta.pixelHeight,
                isStrictR18: (pxMeta.isStrictR18 == true || moeStrictR18 == true) ? true : pxMeta.isStrictR18
            )
        }

        let tagList = (post.tags ?? "")
            .split(separator: " ")
            .prefix(12)
            .map { String($0).replacingOccurrences(of: "_", with: " ") }

        let readableTitle = tagList.prefix(3).map { $0.capitalized }.joined(separator: " · ")

        return FetchedPlatformMetadata(
            platform: .konachan,
            artworkId: cleanId,
            originalTitle: readableTitle.isEmpty ? nil : readableTitle,
            authorName: post.author,
            authorId: post.author,
            tags: tagList,
            sourcePageUrl: (post.source?.hasPrefix("http") == true) ? post.source! : "https://\(host)/post/show/\(cleanId)",
            originalImageUrl: post.file_url,
            previewImageUrl: post.sample_url ?? post.preview_url ?? post.file_url,
            pixelWidth: post.width,
            pixelHeight: post.height,
            isStrictR18: moeStrictR18
        )
    }

    public static func extractPixivIdFromSourceURL(_ src: String) -> String? {
        guard src.contains("pixiv.net") || src.contains("pximg.net") else { return nil }
        let patterns = [#"artworks/(\d+)"#, #"illust_id=(\d+)"#, #"/(\d+)_p\d+"#]
        for pat in patterns {
            if let regex = try? NSRegularExpression(pattern: pat),
               let m = regex.firstMatch(in: src, range: NSRange(src.startIndex..., in: src)),
               let r = Range(m.range(at: 1), in: src) {
                return String(src[r])
            }
        }
        return nil
    }

    // MARK: - 4. 多平台画师主页 / 其他作品页智能路由解析器

    /// 根据平台、作者名称、作者唯一标识与来源网页，构造前往原站查看该作者其他作品的目标 URL
    public static func resolveAuthorWorksDestination(
        platform: WallpaperSourcePlatform,
        authorName: String?,
        authorId: String? = nil,
        artworkId: String? = nil,
        sourcePageUrl: String? = nil
    ) -> AuthorWorksDestination? {
        let cleanAuthor = authorName?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
        let cleanAuthorId = authorId?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
        let cleanPageUrl = sourcePageUrl?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
        let host = cleanPageUrl.flatMap { URL(string: $0)?.host?.lowercased() } ?? ""

        let pathAllowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/?#"))
        let queryAllowed = CharacterSet.urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&+=?#"))

        func encodePath(_ text: String) -> String {
            text.addingPercentEncoding(withAllowedCharacters: pathAllowed) ?? text
        }
        func encodeQuery(_ text: String) -> String {
            text.addingPercentEncoding(withAllowedCharacters: queryAllowed) ?? text
        }

        // 1. Pixiv（含上游穿透后 sourcePageUrl 已指向 pixiv.net 的图站条目）
        if platform == .pixiv || host.contains("pixiv.net") || host.contains("pximg.net") {
            if let uid = cleanAuthorId, uid.allSatisfy(\.isNumber),
               let url = URL(string: "https://www.pixiv.net/users/\(uid)") {
                return AuthorWorksDestination(siteDisplayName: "Pixiv", url: url, isExactProfile: true)
            }
            if let name = cleanAuthor,
               let url = URL(string: "https://www.pixiv.net/search_user.php?s_mode=s_usr&nick=\(encodeQuery(name))") {
                return AuthorWorksDestination(siteDisplayName: "Pixiv", url: url, isExactProfile: false)
            }
            return nil
        }

        // 2. Wallhaven 上传者全部作品页
        if platform == .wallhaven || host.contains("wallhaven.cc") {
            if let username = cleanAuthorId ?? cleanAuthor,
               let url = URL(string: "https://wallhaven.cc/user/\(encodePath(username))/uploads") {
                return AuthorWorksDestination(siteDisplayName: "Wallhaven", url: url, isExactProfile: true)
            }
            return nil
        }

        // 3. Danbooru 画师标签作品聚合页
        if host.contains("donmai.us") {
            let resolvedArtistTag: String? = {
                if let rawId = cleanAuthorId, !rawId.allSatisfy(\.isNumber) {
                    return rawId.split(separator: " ").first.map(String.init) ?? rawId
                }
                if let name = cleanAuthor {
                    let first = name.components(separatedBy: ",").first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? name
                    return first.lowercased().replacingOccurrences(of: " ", with: "_")
                }
                return nil
            }()
            if let tag = resolvedArtistTag, !tag.isEmpty,
               let url = URL(string: "https://danbooru.donmai.us/posts?tags=\(encodeQuery(tag))") {
                return AuthorWorksDestination(siteDisplayName: "Danbooru", url: url, isExactProfile: true)
            }
            return nil
        }

        // 4. Konachan / Yande.re (Moebooru)
        if platform == .konachan || host.contains("konachan.") || host.contains("yande.re") {
            if let uid = cleanAuthorId, uid.allSatisfy(\.isNumber), cleanAuthor != uid,
               let pxUrl = URL(string: "https://www.pixiv.net/users/\(uid)") {
                return AuthorWorksDestination(siteDisplayName: "Pixiv", url: pxUrl, isExactProfile: true)
            }
            let (moeHost, siteName): (String, String) = {
                if host.contains("yande.re") { return ("yande.re", "Yande.re") }
                if host.contains("konachan.net") { return ("konachan.net", "Konachan") }
                return ("konachan.com", "Konachan")
            }()
            if let uploader = (cleanAuthorId ?? cleanAuthor)?.replacingOccurrences(of: " ", with: "_"),
               !uploader.isEmpty,
               let url = URL(string: "https://\(moeHost)/post?tags=\(encodeQuery("user:\(uploader)"))") {
                return AuthorWorksDestination(siteDisplayName: siteName, url: url, isExactProfile: true)
            }
            return nil
        }

        // 5. Unsplash 摄影师作品主页
        if platform == .unsplash || host.contains("unsplash.com") {
            if let rawHandle = cleanAuthorId?.trimmingCharacters(in: CharacterSet(charactersIn: "@")),
               !rawHandle.isEmpty, !rawHandle.contains(" "),
               let url = URL(string: "https://unsplash.com/@\(encodePath(rawHandle))") {
                return AuthorWorksDestination(siteDisplayName: "Unsplash", url: url, isExactProfile: true)
            }
            if let name = cleanAuthor {
                let stripped = name.trimmingCharacters(in: CharacterSet(charactersIn: "@"))
                if !stripped.isEmpty, !stripped.contains(" "), stripped.unicodeScalars.allSatisfy(\.isASCII),
                   let url = URL(string: "https://unsplash.com/@\(encodePath(stripped))") {
                    return AuthorWorksDestination(siteDisplayName: "Unsplash", url: url, isExactProfile: true)
                }
                if let url = URL(string: "https://unsplash.com/s/users/\(encodePath(name))") {
                    return AuthorWorksDestination(siteDisplayName: "Unsplash", url: url, isExactProfile: false)
                }
            }
            return nil
        }

        // 6. X / Twitter 推主媒体作品页
        if host == "x.com" || host.hasSuffix(".x.com") || host == "twitter.com" || host.hasSuffix(".twitter.com") || host.contains("twimg.com") {
            let reservedHandles: Set<String> = [
                "i", "intent", "home", "explore", "search", "hashtag",
                "notifications", "messages", "settings", "compose", "media"
            ]
            var extractedHandle: String? = nil
            if let pageUrl = cleanPageUrl, let parsed = URL(string: pageUrl) {
                let comps = parsed.pathComponents.filter { $0 != "/" && !$0.isEmpty }
                if let first = comps.first, !reservedHandles.contains(first.lowercased()) {
                    extractedHandle = first
                }
            }
            if extractedHandle == nil, let raw = cleanAuthorId ?? cleanAuthor {
                let candidate = raw.trimmingCharacters(in: CharacterSet(charactersIn: "@"))
                if !candidate.isEmpty, !candidate.contains(" "),
                   candidate.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) || $0 == "_" }),
                   !reservedHandles.contains(candidate.lowercased()) {
                    extractedHandle = candidate
                }
            }
            if let handle = extractedHandle,
               let url = URL(string: "https://x.com/\(encodePath(handle))/media") {
                return AuthorWorksDestination(siteDisplayName: "X", url: url, isExactProfile: true)
            }
            if let name = cleanAuthor,
               let url = URL(string: "https://x.com/search?q=\(encodeQuery(name))&f=user") {
                return AuthorWorksDestination(siteDisplayName: "X", url: url, isExactProfile: false)
            }
            return nil
        }

        // 7. Gelbooru / Zerochan / e-shuushuu / Nico Seiga / ArtStation / DeviantArt
        if host.contains("gelbooru.com") {
            let tag: String? = {
                if let rawId = cleanAuthorId, !rawId.allSatisfy(\.isNumber) { return rawId }
                return cleanAuthor?.components(separatedBy: ",").first?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .lowercased()
                    .replacingOccurrences(of: " ", with: "_")
            }()
            if let tag, !tag.isEmpty,
               let url = URL(string: "https://gelbooru.com/index.php?page=post&s=list&tags=\(encodeQuery(tag))") {
                return AuthorWorksDestination(siteDisplayName: "Gelbooru", url: url, isExactProfile: true)
            }
            return nil
        }

        if host.contains("zerochan.net") {
            if let name = cleanAuthor ?? cleanAuthorId,
               let url = URL(string: "https://www.zerochan.net/search?q=\(encodeQuery(name))") {
                return AuthorWorksDestination(siteDisplayName: "Zerochan", url: url, isExactProfile: false)
            }
            return nil
        }

        if host.contains("e-shuushuu.net") {
            if let name = cleanAuthor ?? cleanAuthorId,
               let url = URL(string: "https://e-shuushuu.net/search/process/?artist=\(encodeQuery(name))") {
                return AuthorWorksDestination(siteDisplayName: "e-shuushuu", url: url, isExactProfile: true)
            }
            return nil
        }

        if host.contains("nicovideo.jp") {
            if let uid = cleanAuthorId, uid.allSatisfy(\.isNumber),
               let url = URL(string: "https://seiga.nicovideo.jp/user/illust/\(uid)") {
                return AuthorWorksDestination(siteDisplayName: "Nico Seiga", url: url, isExactProfile: true)
            }
        }

        if host.contains("artstation.com"), let name = cleanAuthor ?? cleanAuthorId,
           let url = URL(string: "https://www.artstation.com/search?sort_by=relevance&query=\(encodeQuery(name))") {
            return AuthorWorksDestination(siteDisplayName: "ArtStation", url: url, isExactProfile: false)
        }

        if host.contains("deviantart.com"), let name = cleanAuthor ?? cleanAuthorId,
           let url = URL(string: "https://www.deviantart.com/search?q=\(encodeQuery(name))") {
            return AuthorWorksDestination(siteDisplayName: "DeviantArt", url: url, isExactProfile: false)
        }

        return nil
    }

    /// 推断目标来源站点的友好展示名称（即使尚未拉取到作者名也可用于在按钮/菜单中展示）
    public static func inferredAuthorSiteName(
        platform: WallpaperSourcePlatform,
        sourcePageUrl: String?
    ) -> String {
        let host = sourcePageUrl.flatMap { URL(string: $0)?.host?.lowercased() } ?? ""
        if platform == .pixiv || host.contains("pixiv.net") || host.contains("pximg.net") { return "Pixiv" }
        if platform == .wallhaven || host.contains("wallhaven.cc") { return "Wallhaven" }
        if host.contains("donmai.us") { return "Danbooru" }
        if host.contains("yande.re") { return "Yande.re" }
        if platform == .konachan || host.contains("konachan.") { return "Konachan" }
        if platform == .unsplash || host.contains("unsplash.com") { return "Unsplash" }
        if host == "x.com" || host.hasSuffix(".x.com") || host == "twitter.com" || host.hasSuffix(".twitter.com") { return "X" }
        if host.contains("gelbooru.com") { return "Gelbooru" }
        if host.contains("zerochan.net") { return "Zerochan" }
        if host.contains("e-shuushuu.net") { return "e-shuushuu" }
        if host.contains("nicovideo.jp") { return "Nico Seiga" }
        if host.contains("artstation.com") { return "ArtStation" }
        if host.contains("deviantart.com") { return "DeviantArt" }
        return platform.displayName
    }

    /// 判断给定条目是否可直接跳转或通过原站作品 ID 即时反查作者主页
    public static func canResolveOrFetchAuthorWorks(
        platform: WallpaperSourcePlatform,
        authorName: String?,
        authorId: String? = nil,
        artworkId: String? = nil,
        sourcePageUrl: String? = nil
    ) -> Bool {
        if resolveAuthorWorksDestination(
            platform: platform,
            authorName: authorName,
            authorId: authorId,
            artworkId: artworkId,
            sourcePageUrl: sourcePageUrl
        ) != nil {
            return true
        }
        let cleanArtId = artworkId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let host = sourcePageUrl.flatMap { URL(string: $0)?.host?.lowercased() } ?? ""
        if !cleanArtId.isEmpty && (
            platform == .pixiv ||
            platform == .wallhaven ||
            platform == .konachan ||
            host.contains("pixiv.net") ||
            host.contains("wallhaven.cc") ||
            host.contains("konachan.") ||
            host.contains("yande.re")
        ) {
            return true
        }
        if let src = sourcePageUrl, extractPixivIdFromSourceURL(src) != nil {
            return true
        }
        return false
    }
}

private extension String {
    var nonEmpty: String? {
        isEmpty ? nil : self
    }
}
